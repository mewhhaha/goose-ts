package compiler

import (
	"slices"

	"github.com/microsoft/TypeScript/tsc/internal/ast"
	"github.com/microsoft/TypeScript/tsc/internal/checker"
	"github.com/microsoft/TypeScript/tsc/internal/core"
	"github.com/microsoft/TypeScript/tsc/internal/goosert/context"
	"github.com/microsoft/TypeScript/tsc/internal/goosert/host"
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
	p.common, p.commonLock = checker.NewChecker(p.program)
	p.common.PrepareCommon(weight)
	return processes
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
	var own []int // stays empty in a process that only helps the others
	if index := p.ownIndex(); index >= 0 {
		own = lists[index]
	}
	bad := make([]bool, len(files))
	// Errors that a comment hides count as much as finding none in other files, unless they depend on the order. Files with
	// such ones are checked again too, but most often have no other errors then. That can be known while other processes
	// still check files.
	clean := make([]bool, len(files))
	var second *checker.Checker
	checkHidden := true
	reaches := false // whether an error can be the reason that another file has none
	nested := 0 // checks begun and not ended: one that waits for another process goes on with other files
	declares := p.program.Options().GetEmitDeclarations() && p.declarer.stop != 0
	for i := range files {
		// No checker looks at these.
		if p.skipped[i] && i%w.count == w.rank {
			p.declarer.files = append(p.declarer.files, i)
		}
	}
	check := func(i int) {
		p.declarer.files = append(p.declarer.files, i)
		nested++
		errors := collect(c, files[i])
		nested--
		bad[i] = len(errors) > 0
		if declares && bad[i] {
			p.declarer.giveUp()
		}
		if !bad[i] && p.hasErrors(c, files[i]) && !c.HasErrorsWith(files[i], checker.DependsOnOrder) {
			clean[i] = true
		} else if checkHidden && !reaches && !bad[i] && p.hasErrors(c, files[i]) {
			checker.InCommon = false
			if second == nil {
				second, _ = checker.NewChecker(p.program)
			}
			clean[i] = len(collect(second, files[i])) == 0
			// The owners check all files that do have errors, in their order.
			checkHidden = clean[i]
			checker.InCommon = true
		}
		if !reaches && slices.ContainsFunc(errors, checker.ReachesOtherFiles) {
			reaches = true
			// All files will be checked again, so no process has to begin with another one.
			for file := range files {
				checker.TakeFile(file, true)
			}
		}
	}
	begun := 0 // of its own files
	checkNext := func() bool {
		if declares && nested == 0 {
			// Not after all files, because others can take those that are left, so that all processes end at about the same time.
			p.declarer.declare(p)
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
	all := false
	again := make([]bool, len(files))
	for _, part := range w.exchange(e.String()) {
		d := ast.NewDecoder(part)
		all = d.Bool() || all
		for !d.Done() {
			again[d.Int()] = true
		}
	}

	p.leaveCommon()
	p.noGlobals = !all
	for _, i := range own {
		if all || again[i] {
			results[i] = collect(p.checker(p.ownIndex()), files[i])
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
	if !file.IsDeclarationFile && host.CompareAndSwap(d.stop, 0, 0) == 0 {
		emitHost, done := newEmitHost(context.Background(), p.program, file)
		if len(getDeclarationDiagnostics(emitHost, file)) > 0 {
			d.giveUp()
		}
		done()
	}
}

// giveUp makes that no process looks for more.
func (d *declarer) giveUp() { host.CompareAndSwap(d.stop, 0, 1) }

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
	if host.CompareAndSwap(d.stop, 0, 0) == 0 {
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
