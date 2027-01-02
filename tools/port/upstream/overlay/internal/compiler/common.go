package compiler

import (
	"slices"
	"strconv"
	"strings"

	"github.com/microsoft/TypeScript/tsc/internal/ast"
	"github.com/microsoft/TypeScript/tsc/internal/checker"
	"github.com/microsoft/TypeScript/tsc/internal/core"
	"github.com/microsoft/TypeScript/tsc/internal/goosert/context"
	"github.com/microsoft/TypeScript/tsc/internal/goosert/host"
	"github.com/microsoft/TypeScript/tsc/internal/goosert/sync"
	"github.com/microsoft/TypeScript/tsc/internal/goosert/words"
)

// A check with several processes starts with one checker that they all use, see checker/common.go. What it finds can
// depend on which process comes to a type first, so only its answer that a file has no errors counts. Each file with
// errors is checked again by a checker of the process that owns it, which works as upstream's do.

const (
	maxCommonWorkers = 8
	// What all processes together make while they check, in words for each unit of getCheckerAssociationBaseWeight. The
	// T3 projects take 57, and a process that checks files again can need as much once more. It must fit into the lanes,
	// which are equal parts of 2^31 words. Without the common checker, each process has nearly all of its own memory.
	commonWordsPerWeight = 150
	// Smaller programs do not have enough work for more processes than upstream has checkers.
	minHelpedWeight = 200000
)

// laneCount is the number of lanes, or 0 if they are not open.
var laneCount int

// openLanes prepares memory for the parsers and the common checker. It reports whether that is possible.
func openLanes(options *core.CompilerOptions) bool {
	laneCount = checker.CommonLane + processesFor(options)
	if !host.OpenLanes(laneCount) {
		laneCount = 0
	}
	return laneCount != 0
}

// processesFor returns how many processes can use the common checker. Upstream has four checkers on every machine, and what
// they report can depend on which files each one has. Here there are four as well, so the output is the same everywhere,
// but the other processors help to find the files without errors.
func processesFor(options *core.CompilerOptions) int {
	if options.Checkers != nil {
		return max(1, min(*options.Checkers, maxCommonWorkers))
	}
	return max(4, min(host.Processors(), maxCommonWorkers))
}

// lanesInImage is set in the memory of an image that was made when the lanes were open.
var lanesInImage bool

// reopenLanes prepares memory for the common checker again, in a program that started from such an image. The trees that
// the original's parsers made stay in the lanes before.
func reopenLanes() bool {
	lanesInImage = false
	checker.SharedWordStart = ^uint32(0)
	if !host.RenewLanes(checker.CommonLane) {
		laneCount = 0
	}
	return laneCount != 0
}

// treesShared is set while the trees from the parsers are in memory that all processes write to.
var treesShared bool

// ownTrees gives this process its own copy of the trees from the parsers. The common checker works with the shared ones,
// because each page that a process writes to would be copied otherwise. All that a checker writes there is a position that
// words.Publish or a link store has chosen, or a value that is the same in every process.
func ownTrees() {
	if treesShared {
		treesShared = false
		checker.SharedWordStart = ^uint32(0)
		host.SettleLanes(parserCount)
	}
}

// fitsInCommon reports whether so many processes can keep what they make for the program in their lanes.
func (p *checkerPool) fitsInCommon(count int) bool {
	weight := 0
	for _, file := range p.program.files {
		weight += getCheckerAssociationBaseWeight(file.NodeCount, len(file.Text()))
	}
	return checker.CommonLane+count <= laneCount && weight/count*commonWordsPerWeight < 1<<31/laneCount
}

// prepareCommon makes the common checker if this check can start with one. It returns how many processes are to check: one
// for each active checker, and with the common checker maybe more.
func (p *checkerPool) prepareCommon(activeCount int, weight int) int {
	defer func() {
		if !checker.InCommon {
			ownTrees()
		}
	}()
	options := p.program.Options()
	if activeCount < 2 || weight < minForkWeight ||
		!options.NoEmit.IsTrue() || p.statements != nil || p.tookOver {
		return activeCount
	}
	if laneCount == 0 {
		openLanes(options)
	}
	processes := activeCount
	if all := laneCount - checker.CommonLane; options.Checkers == nil && all > activeCount && weight >= minHelpedWeight && p.fitsInCommon(all) {
		processes = all
	}
	checker.InCommon = p.fitsInCommon(processes) && (!lanesInImage || reopenLanes())
	if !checker.InCommon {
		return activeCount
	}
	p.stopDeclaring = host.ShareWords(1)
	p.badOwner = host.ShareWords(maxCommonWorkers * badOwnerStride)
	p.activeFiles = host.ShareWords(maxCommonWorkers * activeStride)
	p.sched = p.newCommonSchedule()
	p.common, p.commonLock = checker.NewChecker(p.program)
	p.common.PrepareCommon(weight)
	return processes
}

const (
	badOwnerStride   = 16
	activeStride     = 16
	schedLock        uint32 = 0
	schedLeftWeight  uint32 = 1
	schedByWeightPos uint32 = 2
	schedInOrderPos  uint32 = 3
	schedReadyLen    uint32 = 4
	schedStop        uint32 = 5
	schedLeafHead    uint32 = 6
	schedLeafTail    uint32 = 7
	schedPops        uint32 = 8
	schedDeepPos     uint32 = 9
	schedHeaderWords uint32 = 10
	// The share of the work that is left, in percent, when no file that nobody imports waits for its imports any more.
	schedDeepShare = 30
)

// commonSchedule orders files bottom-up by project imports (heaviest ready file first) with
// tail-guard promotion so heavy files start early and concurrent workers rarely duplicate module types.
// Ready non-declaration leaf files (no importers) are also interleaved periodically so errors in
// entry/script files surface mid-run and their private early recheck overlaps with the other workers.
//
// A file at the top of a long chain of imports would be ready at the end only, and it is the one that takes longest to
// check again if it has errors, because a private checker then needs the types of the whole chain. Nobody else would have
// work meanwhile. So all files that nobody imports start before the last part of the work, and that part has files below
// them, which take little time to check again.
type commonSchedule struct {
	base      uint32 // shared words: header + state[n] + open[n] + heap[n] + leaf[n]
	n         int
	weights   []int
	priority  []int
	byWeight  []int
	inOrder   []int
	importers [][]int
	isLeaf    []bool
	deep      []int // the files that nobody imports
	total     int   // weight
}

func (p *checkerPool) newCommonSchedule() *commonSchedule {
	n := len(p.program.files)
	if n == 0 {
		return nil
	}
	base := host.ShareWords(int(schedHeaderWords) + 4*n)
	if base == 0 {
		return nil
	}
	weights := make([]int, n)
	byWeight := make([]int, 0, n)
	inOrder := make([]int, 0, n)
	leftWeight := 0
	for i := range n {
		if !p.skipped[i] {
			w := int(p.program.note(i).weight)
			if w < 1 {
				w = 1
			}
			if !p.program.files[i].IsDeclarationFile {
				w *= 4
			}
			weights[i] = w
			leftWeight += w
			byWeight = append(byWeight, i)
			inOrder = append(inOrder, i)
		}
	}
	if len(byWeight) == 0 {
		return nil
	}
	edges := p.program.importEdges()
	initOpen := make([]int, n)
	impCounts := make([]int, n)
	seen := make(map[uint64]struct{}, len(edges)/2)
	dedup := make([]int32, 0, len(edges))
	for k := 0; k < len(edges); k += 2 {
		from, to := int(edges[k]), int(edges[k+1])
		if from < 0 || to < 0 || from == to || p.skipped[from] || p.skipped[to] {
			continue
		}
		// Never block user source files behind declaration files: source files run first
		// so any early private recheck overlaps with the declaration-file checking pool.
		if !p.program.files[from].IsDeclarationFile && p.program.files[to].IsDeclarationFile {
			continue
		}
		ek := uint64(uint32(from))<<32 | uint64(uint32(to))
		if _, dup := seen[ek]; dup {
			continue
		}
		seen[ek] = struct{}{}
		initOpen[from]++
		impCounts[to]++
		dedup = append(dedup, int32(from), int32(to))
	}
	allImps := make([]int, len(dedup)/2)
	importers := make([][]int, n)
	pos := 0
	for i, cnt := range impCounts {
		if cnt > 0 {
			importers[i] = allImps[pos : pos : pos+cnt]
			pos += cnt
		}
	}
	for k := 0; k < len(dedup); k += 2 {
		from, to := int(dedup[k]), int(dedup[k+1])
		importers[to] = append(importers[to], from)
	}
	slices.SortFunc(byWeight, func(a, b int) int {
		if weights[a] != weights[b] {
			return weights[b] - weights[a]
		}
		return a - b
	})
	slices.SortFunc(inOrder, func(a, b int) int {
		if initOpen[a] != initOpen[b] {
			return initOpen[a] - initOpen[b]
		}
		if weights[a] != weights[b] {
			return weights[b] - weights[a]
		}
		return a - b
	})
	priority := make([]int, n)
	for i := range n {
		priority[i] = weights[i]
		// Schedule non-declaration source files ahead of declaration files so heavy project
		// files finish early and any error-triggered early recheck overlaps with declaration checking.
		if !p.skipped[i] && !p.program.files[i].IsDeclarationFile {
			priority[i] += 1_000_000
			// Prioritize high-fan-in leaf source files (entry points, tests, scripts) and their
			// dependency chains so any error-triggered private early recheck starts in the first half
			// of the run and overlaps completely with the checking pool.
			if fan := initOpen[i]; fan >= 4 {
				if len(importers[i]) == 0 {
					priority[i] += 400_000 + min(fan, 200)*150
				} else {
					priority[i] += min(fan, 200) * 150
				}
			}
		}
	}
	// Critical-path propagation: boost dependencies of the heaviest files so giant files unlock early.
	for range 6 {
		for i := range n {
			best := 0
			for _, imp := range importers[i] {
				if priority[imp] > best {
					best = priority[imp]
				}
			}
			if w := weights[i] + best; w > priority[i] {
				priority[i] = w
			}
		}
	}
	isLeaf := make([]bool, n)
	var deep []int
	for i := range n {
		if !p.skipped[i] && len(importers[i]) == 0 && !p.program.files[i].IsDeclarationFile {
			isLeaf[i] = true
			deep = append(deep, i)
		}
	}
	slices.SortFunc(deep, func(a, b int) int {
		if priority[a] != priority[b] {
			return priority[b] - priority[a]
		}
		return a - b
	})
	s := &commonSchedule{
		base:      base,
		n:         n,
		weights:   weights,
		priority:  priority,
		byWeight:  byWeight,
		inOrder:   inOrder,
		importers: importers,
		isLeaf:    isLeaf,
		deep:      deep,
		total:     leftWeight,
	}
	*words.At[uint32](base + schedLeftWeight) = uint32(leftWeight)
	for _, i := range byWeight {
		if initOpen[i] == 0 {
			s.pushReady(i)
			if isLeaf[i] {
				s.pushLeaf(i)
			}
		} else {
			*words.At[uint32](base + schedHeaderWords + uint32(n+i)) = uint32(initOpen[i])
		}
	}
	return s
}

func (s *commonSchedule) lock() {
	for *words.At[uint32](s.base+schedLock) != 0 || host.CompareAndSwap(s.base+schedLock, 0, 1) != 0 {
	}
}

func (s *commonSchedule) unlock() {
	*words.At[uint32](s.base + schedLock) = 0
}

func (s *commonSchedule) statePtr(i int) *uint32 {
	return words.At[uint32](s.base + schedHeaderWords + uint32(i))
}

func (s *commonSchedule) openPtr(i int) *uint32 {
	return words.At[uint32](s.base + schedHeaderWords + uint32(s.n+i))
}

func (s *commonSchedule) heapPtr(k int) *uint32 {
	return words.At[uint32](s.base + schedHeaderWords + uint32(2*s.n+k))
}

func (s *commonSchedule) leafPtr(k int) *uint32 {
	return words.At[uint32](s.base + schedHeaderWords + uint32(3*s.n+k))
}

func (s *commonSchedule) pushLeaf(f int) {
	tailPtr := words.At[uint32](s.base + schedLeafTail)
	t := int(*tailPtr)
	if t < s.n {
		*s.leafPtr(t) = uint32(f)
		*tailPtr = uint32(t + 1)
	}
}

func (s *commonSchedule) better(a, b int) bool {
	pa, pb := s.priority[a], s.priority[b]
	return pa > pb || pa == pb && a < b
}

func (s *commonSchedule) pushReady(f int) {
	lenPtr := words.At[uint32](s.base + schedReadyLen)
	k := int(*lenPtr)
	*lenPtr = uint32(k + 1)
	*s.heapPtr(k) = uint32(f)
	for k > 0 {
		p := (k - 1) >> 1
		pf := int(*s.heapPtr(p))
		if !s.better(f, pf) {
			break
		}
		*s.heapPtr(k) = uint32(pf)
		*s.heapPtr(p) = uint32(f)
		k = p
	}
}

func (s *commonSchedule) popReady() int {
	lenPtr := words.At[uint32](s.base + schedReadyLen)
	n := int(*lenPtr) - 1
	top := int(*s.heapPtr(0))
	*lenPtr = uint32(n)
	if n > 0 {
		last := int(*s.heapPtr(n))
		k := 0
		for {
			l := k*2 + 1
			if l >= n {
				break
			}
			best := l
			bestF := int(*s.heapPtr(l))
			if r := l + 1; r < n {
				rf := int(*s.heapPtr(r))
				if s.better(rf, bestF) {
					best = r
					bestF = rf
				}
			}
			if !s.better(bestF, last) {
				break
			}
			*s.heapPtr(k) = uint32(bestF)
			k = best
		}
		*s.heapPtr(k) = uint32(last)
	}
	return top
}

func (s *commonSchedule) next(workers int) int {
	s.lock()
	if *words.At[uint32](s.base+schedStop) != 0 {
		s.unlock()
		return -1
	}
	bwPtr := words.At[uint32](s.base + schedByWeightPos)
	bw := int(*bwPtr)
	for bw < len(s.byWeight) && *s.statePtr(s.byWeight[bw]) != 0 {
		bw++
	}
	*bwPtr = uint32(bw)
	leftPtr := words.At[uint32](s.base + schedLeftWeight)
	left := int(*leftPtr)
	if bw < len(s.byWeight) {
		heavy := s.byWeight[bw]
		if w := s.weights[heavy]; w*workers*3 >= left {
			*s.statePtr(heavy) = 1
			*bwPtr = uint32(bw + 1)
			if left >= w {
				*leftPtr = uint32(left - w)
			} else {
				*leftPtr = 0
			}
			s.unlock()
			return heavy
		}
	}
	if left*100 <= s.total*schedDeepShare {
		deepPtr := words.At[uint32](s.base + schedDeepPos)
		for at := int(*deepPtr); at < len(s.deep); at++ {
			if f := s.deep[at]; *s.statePtr(f) == 0 {
				*deepPtr = uint32(at + 1)
				*s.statePtr(f) = 1
				*leftPtr = uint32(max(0, left-s.weights[f]))
				s.unlock()
				return f
			}
		}
		*deepPtr = uint32(len(s.deep))
	}
	popsPtr := words.At[uint32](s.base + schedPops)
	pops := *popsPtr + 1
	*popsPtr = pops
	if pops&1 == 0 {
		tailPtr := words.At[uint32](s.base + schedLeafTail)
		t := *tailPtr
		for t > 0 {
			t--
			f := int(*s.leafPtr(int(t)))
			if *s.statePtr(f) == 0 {
				*tailPtr = t
				*s.statePtr(f) = 1
				if w := s.weights[f]; left >= w {
					*leftPtr = uint32(left - w)
				} else {
					*leftPtr = 0
				}
				s.unlock()
				return f
			}
		}
		*tailPtr = 0
	}
	lenPtr := words.At[uint32](s.base + schedReadyLen)
	for *lenPtr > 0 {
		f := s.popReady()
		if *s.statePtr(f) == 0 {
			*s.statePtr(f) = 1
			if w := s.weights[f]; left >= w {
				*leftPtr = uint32(left - w)
			} else {
				*leftPtr = 0
			}
			s.unlock()
			return f
		}
	}
	ioPtr := words.At[uint32](s.base + schedInOrderPos)
	io := int(*ioPtr)
	for io < len(s.inOrder) && *s.statePtr(s.inOrder[io]) != 0 {
		io++
	}
	*ioPtr = uint32(io)
	if io < len(s.inOrder) {
		f := s.inOrder[io]
		*s.statePtr(f) = 1
		*ioPtr = uint32(io + 1)
		if w := s.weights[f]; left >= w {
			*leftPtr = uint32(left - w)
		} else {
			*leftPtr = 0
		}
		s.unlock()
		return f
	}
	s.unlock()
	return -1
}

func (s *commonSchedule) finish(i int) {
	s.lock()
	*s.statePtr(i) = 2
	for _, imp := range s.importers[i] {
		op := s.openPtr(imp)
		if v := *op; v > 0 {
			v--
			*op = v
			if v == 0 && *s.statePtr(imp) == 0 {
				s.pushReady(imp)
				if s.isLeaf[imp] {
					s.pushLeaf(imp)
				}
			}
		}
	}
	s.unlock()
}

func (s *commonSchedule) stop() {
	s.lock()
	*words.At[uint32](s.base + schedStop) = 1
	s.unlock()
}

// enterCommon goes on after the fork.
func (p *checkerPool) enterCommon(processes int) {
	if checker.InCommon && p.workers.count == processes {
		p.common.EnterCommon(p.workers.rank, p.workers.count)
	} else {
		p.leaveCommon()
	}
}

// leaveCommon lets the processes go on with checkers of their own. Those can use the shared trees, as the checkers of
// upstream's threads do.
func (p *checkerPool) leaveCommon() {
	checker.InCommon = false
	host.EndCommon()
	for i, c := range p.checkers {
		if c != nil && c == p.common {
			p.checkers[i], p.locks[i] = nil, nil
		}
	}
	p.common = nil
}

// collectInCommon sets the diagnostics of every file of the program.
func (p *checkerPool) collectInCommon(results [][]*ast.Diagnostic, collect func(c *checker.Checker, file *ast.SourceFile) []*ast.Diagnostic) {
	files, w := p.program.files, p.workers
	c := p.common
	p.declarer = &declarer{checker: c, stop: p.stopDeclaring}
	lists := make([][]int, len(p.checkers))
	for i, file := range files {
		if !p.skipped[i] {
			owner := p.fileAssociations[file]
			lists[owner] = append(lists[owner], i)
		} else if w.rank == 0 && !p.program.skipsFile(i) {
			// The callback does not use a checker for these.
			results[i] = collect(nil, file)
		}
	}
	ownIdx := p.ownIndex()
	var own []int // stays empty in a process that only helps the others
	if ownIdx >= 0 {
		own = lists[ownIdx]
	}
	bad := make([]bool, len(files))
	// Errors that a comment hides count as much as finding none in other files, unless they depend on the order. Files with
	// such ones are checked again too, but most often have no other errors then. That can be known while other processes
	// still check files.
	clean := make([]bool, len(files))
	var second *checker.Checker
	checkHidden := true
	var early *checker.Checker
	var earlyLock *sync.Mutex
	earlyFile := -1
	var earlyRes []*ast.Diagnostic
	reaches := false // whether an error can be the reason that another file has none
	nested := 0      // checks begun and not ended: one that waits for another process goes on with other files
	declares := p.program.Options().GetEmitDeclarations() && p.declarer.stop != 0
	for i := range files {
		// No checker looks at these.
		if p.skipped[i] && i%w.count == w.rank {
			p.declarer.files = append(p.declarer.files, i)
		}
	}
	check := func(i int) {
		p.declarer.files = append(p.declarer.files, i)
		var activeSlot uint32
		if nested == 0 && p.activeFiles != 0 && w.rank < maxCommonWorkers && !files[i].IsDeclarationFile &&
			len(files[i].Statements.Nodes) >= 6 && len(files[i].Text()) >= 4096 {
			activeSlot = p.activeFiles + uint32(w.rank)*activeStride
			gen := *words.At[uint32](activeSlot+3) + 1
			*words.At[uint32](activeSlot + 3) = gen
			*words.At[uint32](activeSlot + 1) = 0
			*words.At[uint32](activeSlot + 2) = uint32(len(files[i].Statements.Nodes))
			c.ActiveStmtPtr = words.At[uint32](activeSlot + 1)
			*words.At[uint32](activeSlot) = uint32(i + 1)
		}
		nested++
		errors := collect(c, files[i])
		nested--
		if activeSlot != 0 {
			*words.At[uint32](activeSlot) = 0
			c.ActiveStmtPtr = nil
		}
		if p.sched != nil {
			p.sched.finish(i)
		}
		bad[i] = len(errors) > 0
		for _, d := range errors {
			text := d.String()
			for _, m := range d.MessageChain() {
				text += " | " + m.String()
				for _, k := range m.MessageChain() {
					text += " || " + k.String()
					for _, j := range k.MessageChain() {
						text += " ||| " + j.String()
					}
				}
			}
			host.WriteStderr("BAD " + strconv.Itoa(w.rank) + " TS" + strconv.Itoa(int(d.Code())) + " " + string(files[i].FileName()) + ":" + strconv.Itoa(d.Pos()) + " " + text + "\n")
		}
		if declares && bad[i] {
			p.declarer.giveUp()
		}
		if bad[i] && !reaches && p.badOwner != 0 && !slices.ContainsFunc(errors, checker.ReachesOtherFiles) {
			if owner := p.fileAssociations[files[i]]; owner >= 0 && owner < maxCommonWorkers {
				host.CompareAndSwap(p.badOwner+uint32(owner)*badOwnerStride, 0, uint32(i+1))
			}
		}
		if !bad[i] && p.hasErrors(c, files[i]) && !c.HasErrorsWith(files[i], checker.DependsOnOrder) {
			clean[i] = true
		} else if checkHidden && !reaches && !bad[i] && p.hasErrors(c, files[i]) {
			checker.InCommon = false
			saved := host.PauseCommon()
			if second == nil {
				second, _ = checker.NewChecker(p.program)
			}
			clean[i] = len(collect(second, files[i])) == 0
			// The owners check all files that do have errors, in their order.
			checkHidden = clean[i]
			host.ResumeCommon(saved)
			checker.InCommon = true
		}
		if !reaches && slices.ContainsFunc(errors, checker.ReachesOtherFiles) {
			reaches = true
			for _, d := range errors {
				if checker.ReachesOtherFiles(d) {
					host.WriteStderr("REACHES " + strconv.Itoa(w.rank) + " TS" + strconv.Itoa(int(d.Code())) + " " + string(files[i].FileName()) + ":" + strconv.Itoa(d.Pos()) + "\n")
				}
			}
			// All files will be checked again, so no process has to begin with another one.
			if p.sched != nil {
				p.sched.stop()
			} else {
				for file := range files {
					checker.TakeFile(file, true)
				}
			}
		}
	}
	begun := 0 // of its own files
	checkNext := func() bool {
		if declares && nested == 0 {
			// Not after all files, because others can take those that are left, so that all processes end at about the same time.
			p.declarer.declare(p)
		}
		if nested == 0 && ownIdx >= 0 && ownIdx < maxCommonWorkers && early == nil && !reaches && p.badOwner != 0 {
			if v := *words.At[uint32](p.badOwner + uint32(ownIdx)*badOwnerStride); v != 0 {
				earlyFile = int(v - 1)
				checker.InCommon = false
				saved := host.PauseCommon()
				early, earlyLock = checker.NewChecker(p.program)
				earlyRes = collect(early, files[earlyFile])
				host.ResumeCommon(saved)
				checker.InCommon = true
			}
		}
		if p.sched != nil {
			if i := p.sched.next(w.count); i >= 0 {
				check(i)
				return true
			}
			return false
		}
		for begun < len(own) {
			i := own[begun]
			begun++
			if checker.TakeFile(i, true) {
				check(i)
				return true
			}
		}
		for i := p.nextOfOthers(lists); i >= 0; i = p.nextOfOthers(lists) {
			if checker.TakeFile(i, false) {
				check(i)
				return true
			}
		}
		return false
	}
	c.CheckOther = checkNext
	for checkNext() {
	}
	c.CheckOther = nil

	// While waiting for remaining giant files in other workers, check for ready early rechecks
	// and warm unchecked trailing statements of active large files into the shared common store.
	if !reaches && p.activeFiles != 0 {
		var badSlot uint32
		if ownIdx >= 0 && ownIdx < maxCommonWorkers && p.badOwner != 0 {
			badSlot = p.badOwner + uint32(ownIdx)*badOwnerStride
		}
		for !reaches {
			if badSlot != 0 && early == nil {
				if v := *words.At[uint32](badSlot); v != 0 {
					earlyFile = int(v - 1)
					checker.InCommon = false
					saved := host.PauseCommon()
					early, earlyLock = checker.NewChecker(p.program)
					earlyRes = collect(early, files[earlyFile])
					host.ResumeCommon(saved)
					checker.InCommon = true
					continue
				}
			}
			bestR, bestF, bestMid, bestEnd := -1, -1, 0, 0
			var bestGen uint32
			bestLeft := 3
			for r := 0; r < w.count && r < maxCommonWorkers; r++ {
				if r == w.rank {
					continue
				}
				slot := p.activeFiles + uint32(r)*activeStride
				fv := *words.At[uint32](slot)
				if fv == 0 {
					continue
				}
				gen := *words.At[uint32](slot + 3)
				cur := int(*words.At[uint32](slot + 1))
				end := int(*words.At[uint32](slot + 2))
				if left := end - cur; left > bestLeft {
					bestLeft = left
					bestR, bestF, bestEnd, bestGen = r, int(fv-1), end, gen
					bestMid = cur + (left+1)/2
				}
			}
			if bestR < 0 {
				break
			}
			slot := p.activeFiles + uint32(bestR)*activeStride
			if host.CompareAndSwap(slot+2, uint32(bestEnd), uint32(bestMid)) != uint32(bestEnd) {
				continue
			}
			if *words.At[uint32](slot) != uint32(bestF+1) || *words.At[uint32](slot+3) != bestGen {
				continue
			}
			var watchBad uint32
			if early == nil {
				watchBad = badSlot
			}
			c.WarmSourceElements(files[bestF], bestMid, bestEnd, slot, uint32(bestF+1), slot+3, bestGen, watchBad)
		}
	}

	e := &ast.Encoder{}
	isBad := reaches || slices.Contains(bad, true)
	e.Bool(reaches || len(c.GetGlobalDiagnostics()) > 0)
	withErrors := c.FilesWithErrors()
	for i, file := range files {
		if bad[i] || !clean[i] && withErrors[file] && p.hasErrors(c, file) && !p.skipped[i] {
			e.Int(i)
		}
	}
	if declares {
		if isBad {
			p.declarer.giveUp()
		}
		p.declarer.declare(p)
	}
	for _, d := range c.GetGlobalDiagnostics() {
		host.WriteStderr("GLOBAL TS" + strconv.Itoa(int(d.Code())) + " " + d.String() + "\n")
	}
	all := false
	again := make([]bool, len(files))
	for _, part := range w.exchange(e.String()) {
		d := ast.NewDecoder(part)
		all = d.Bool() || all
		for !d.Done() {
			again[d.Int()] = true
		}
	}

	if w.rank == 0 {
		count, names := 0, ""
		for i, v := range again {
			if v {
				count++
				if count < 6 {
					names += " " + string(files[i].FileName())
				}
			}
		}
		for i, file := range files {
			if strings.HasSuffix(string(file.FileName()), "/mcp/McpHttpServer.ts") {
				host.WriteStderr("DUMP " + strconv.Itoa(i) + "\n")
				c.DumpTraced(file)
			}
		}
		if all || count > 1 {
			host.WriteStderr("AGAIN " + strconv.Itoa(count) + names + "\n")
		}
	}
	p.leaveCommon()
	p.noGlobals = !all
	reusedEarly := false
	if early != nil && !all && ownIdx >= 0 {
		for _, i := range own {
			if again[i] {
				if i == earlyFile {
					results[i] = earlyRes
					p.checkers[ownIdx], p.locks[ownIdx] = early, earlyLock
					reusedEarly = true
				}
				break
			}
		}
	}
	for _, i := range own {
		if all || again[i] {
			if reusedEarly && i == earlyFile {
				continue
			}
			results[i] = collect(p.checker(ownIdx), files[i])
		}
	}
	p.program.shareDiagnostics(w, results)
}

// hasErrors reports whether the checker has found errors in the file, except those that nobody looks at in JavaScript.
func (p *checkerPool) hasErrors(c *checker.Checker, file *ast.SourceFile) bool {
	if ast.IsPlainJSFile(file, p.program.Options().CheckJs) {
		return c.HasErrorsWith(file, func(d *ast.Diagnostic) bool { return plainJSErrors.Has(d.Code()) })
	}
	return c.HasErrors(file)
}

// declarer has what a process needs to look for errors in declarations.
type declarer struct {
	checker *checker.Checker // the common one
	files   []int            // those that this process has to look at
	stop    uint32           // a word that all processes have, which is set if there is an error of any kind.
}

// declare looks for errors in the declarations of the files that this process checked since the last time. It does not
// take those of others, because a checker keeps for itself what it found out about a node.
func (d *declarer) declare(p *checkerPool) {
	p.declaring = d.checker
	for _, i := range d.files {
		d.declareFile(p, i)
	}
	d.files = d.files[:0]
	p.declaring = nil
}

func (d *declarer) declareFile(p *checkerPool, i int) {
	file := p.program.files[i]
	if !file.IsDeclarationFile && *words.At[uint32](d.stop) == 0 {
		emitHost, done := newEmitHost(context.Background(), p.program, file)
		if len(getDeclarationDiagnostics(emitHost, file)) > 0 {
			d.giveUp()
		}
		done()
	}
}

// giveUp makes that no process looks for more.
func (d *declarer) giveUp() { *words.At[uint32](d.stop) = 1 }

// declaresInCommon reports whether the common checker finds no errors in the declarations of the program. As for the other
// errors, only that answer counts. If there are errors, or the processes had checkers of their own from the start, it
// returns false, and upstream's way is next: it needs checkers that checked the same files as upstream's.
func (p *checkerPool) declaresInCommon(ctx context.Context) bool {
	d := p.declarer
	if d == nil || d.stop == 0 {
		return false
	}
	p.declarer = nil
	files := p.program.files
	// All processes have been here, because they told each other their other errors after that.
	if *words.At[uint32](d.stop) == 0 {
		return true
	}
	if own := p.ownIndex(); own >= 0 {
		p.checkers[own], p.locks[own] = nil, nil
		for _, file := range files {
			if p.fileAssociations[file] == own {
				p.program.getSemanticDiagnosticsWithChecker(ctx, p.checker(own), file)
			}
		}
	}
	return false
}
