package compiler

import (
	"github.com/microsoft/TypeScript/tsc/internal/ast"
	"github.com/microsoft/TypeScript/tsc/internal/checkcache"
	"github.com/microsoft/TypeScript/tsc/internal/checker"
	"github.com/microsoft/TypeScript/tsc/internal/goosert/host"
	"github.com/microsoft/TypeScript/tsc/internal/tspath"
)

// Upstream runs its checkers on threads. A translated program has one thread, so it forks instead when the checkers
// have enough to do: after parsing and binding, every process continues the same program on its own copy of memory and
// uses only the checkers it owns. Wherever upstream waits for all checkers, the processes exchange their results, so
// each of them takes the same decisions from the same data as the threads would. Only the first process prints.
type workers struct {
	rank     int
	count    int
	children []int // handles, in the first process
	// Files where a partial check could miss an error even if they are clean. The value is false if only the order of
	// checks decided the result of a comparison.
	expanded map[*ast.SourceFile]bool
}

const (
	// Below this estimate of the nodes to check, starting processes costs more than it saves.
	minForkWeight = 4000
	maxWorkers    = 16
)

// workerRank is this process's number.
var workerRank int

// IsWorker reports whether this process was forked by another one, which prints for both.
func IsWorker() bool { return workerRank != 0 }

var children []int

// JoinWorkers collects what the other processes added to the cache at their end. It reports whether they ended normally.
func JoinWorkers(cache *checkcache.Cache) bool {
	for _, child := range children {
		added, ok := host.Receive(child)
		if !ok || host.Wait(child) != 0 {
			return false
		}
		cache.Merge(added)
	}
	return true
}

func startWorkers(count int, weight int, files int) *workers {
	if lastBoard != nil {
		lastBoard.swap(boardChecking, 0, 1)
		lastBoard = nil
	}
	w := &workers{count: 1}
	if count < 2 || weight < minForkWeight {
		return w
	}
	checkcache.Forked()
	checker.PrepareSharing(count, files)
	// In V8 a child comes from a copy that was made at the first fork, and repeats what follows up to its own. With the
	// common checker that memory is shared by now, so nothing else may change between the forks.
	children = make([]int, 0, maxWorkers)
	for rank := 1; rank < min(count, maxWorkers); rank++ {
		handle := host.Fork()
		if handle == 0 {
			if checker.InCommon {
				host.EnterLane(checker.CommonLane + rank)
				w = &workers{} // not the one of all processes
			}
			// The count is not known yet: a later fork can fail.
			workerRank = rank
			w.rank = rank
			children = nil
			parts := w.receive(0)
			w.count = ast.NewDecoder(parts).Int()
			checker.StartSharing(rank, w.count)
			return w
		}
		if handle < 0 {
			break
		}
		children = append(children, handle)
	}
	w.children = children
	w.count += len(children)
	checker.StartSharing(0, w.count)
	for _, child := range w.children {
		e := &ast.Encoder{}
		e.Int(w.count)
		w.send(child, e.String())
	}
	return w
}

// exchange returns what every process passed, by rank. All processes call it at the same point.
func (w *workers) exchange(part string) []string {
	if w.count == 1 {
		return []string{part}
	}
	if w.rank != 0 {
		w.send(0, part)
		d := ast.NewDecoder(w.receive(0))
		parts := make([]string, w.count)
		for i := range parts {
			parts[i] = d.Text()
		}
		return parts
	}
	parts := []string{part}
	for _, child := range w.children {
		parts = append(parts, w.receive(child))
	}
	e := &ast.Encoder{}
	for _, p := range parts {
		e.Text(p)
	}
	for _, child := range w.children {
		w.send(child, e.String())
	}
	return parts
}

func (w *workers) send(handle int, data string) {
	if !host.Send(handle, data) {
		w.fail(handle)
	}
}

func (w *workers) receive(handle int) string {
	data, ok := host.Receive(handle)
	if !ok {
		w.fail(handle)
	}
	return data
}

// fail ends this process because the one behind handle has ended, after reporting why.
func (w *workers) fail(handle int) {
	code := 1
	if handle != 0 {
		host.WriteStderr("a checker process ended early\n")
		code = max(host.Wait(handle), 1)
	}
	host.Exit(min(code, 255))
}

func (w *workers) markExpanded(file *ast.SourceFile, expanded bool) {
	if w.expanded == nil {
		w.expanded = make(map[*ast.SourceFile]bool)
	}
	w.expanded[file] = w.expanded[file] || expanded
}

// marks reports whether a file has a mark of either kind.
func (w *workers) marks(file *ast.SourceFile) bool {
	_, ok := w.expanded[file]
	return ok
}

// mark is a number for a file and one of the two reasons to check it as a whole. See workers.expanded.
func (p *Program) mark(file *ast.SourceFile, expanded bool) int {
	if expanded {
		return 2 * p.fileIndex(file)
	}
	return 2*p.fileIndex(file) + 1
}

func (p *Program) marked(mark int) (*ast.SourceFile, bool) { return p.files[mark/2], mark%2 == 0 }

// shareDiagnostics completes the diagnostics of each file with those that other processes found. Exactly one process
// has a file's diagnostics.
func (p *Program) shareDiagnostics(w *workers, list [][]*ast.Diagnostic) {
	if w.count == 1 {
		return
	}
	e := &ast.Encoder{}
	for i, diags := range list {
		if len(diags) > 0 {
			e.Int(i)
			e.Diagnostics(diags, p.fileIndex)
		}
	}
	// Include expansion marks in the same exchange, separately from errors.
	// A worker can discover one even if another worker owns the diagnostics.
	for file, expanded := range w.expanded {
		e.Int(-1 - p.mark(file, expanded))
	}
	for rank, part := range w.exchange(e.String()) {
		if rank == w.rank {
			continue
		}
		for d := ast.NewDecoder(part); !d.Done(); {
			i := d.Int()
			if i < 0 {
				file, expanded := p.marked(-1 - i)
				w.markExpanded(file, expanded)
				continue
			}
			list[i] = d.Diagnostics(p.files)
		}
	}
}

// canTakeOver reports whether collectTakingOver can check the files. Emit and declarations need the checker that has
// checked a file, so they rule it out.
func (p *checkerPool) canTakeOver(files []*ast.SourceFile) bool {
	p.createCheckers()
	options := p.program.Options()
	if p.workers.count == 1 || p.tookOver || p.statements != nil || len(files) != len(p.program.files) ||
		!options.NoEmit.IsTrue() || options.GetEmitDeclarations() && !checker.InCommon {
		return false
	}
	active := 0
	for _, a := range p.active {
		if a {
			active++
		}
	}
	if checker.InCommon {
		// Processes without a checker of their own can help with this one.
		return p.checker(max(p.ownIndex(), 0)).Shares()
	}
	return active == p.workers.count && p.checker(p.ownIndex()).Shares()
}

// ownIndex returns the index of this process's checker, or -1 if it has none.
func (p *checkerPool) ownIndex() int {
	for i, active := range p.active {
		if active && p.owners[i] == p.workers.rank {
			return i
		}
	}
	return -1
}

// collectTakingOver sets the diagnostics of every file of the program. Each checker starts with the files that upstream
// gives it, in upstream's order. One that is done takes files over from the one that has most left, from the end of its
// list, so that the order does not change for that one either.
//
// Upstream's errors can depend on what a checker did before, for instance on where it entered a circle. So a file that
// was taken over only counts as checked if it has no errors and both checkers have met the same circles. Its
// owner checks it otherwise, as upstream does, and also if the owner has found an error in it from another file.
func (p *checkerPool) collectTakingOver(results [][]*ast.Diagnostic, collect func(c *checker.Checker, file *ast.SourceFile) []*ast.Diagnostic) {
	p.tookOver = true
	if checker.InCommon {
		p.collectInCommon(results, collect)
		return
	}
	files, w := p.program.files, p.workers
	own := p.ownIndex()
	c := p.checker(own)
	lists := make([][]int, len(p.checkers))
	for i, file := range files {
		if !p.skips(file) {
			owner := p.fileAssociations[file]
			lists[owner] = append(lists[owner], i)
		} else if w.rank == 0 {
			// The callback does not use a checker for these.
			results[i] = collect(nil, file)
		}
	}

	checked := make([]bool, len(files))
	for _, i := range lists[own] {
		if !checker.TakeFile(i, true) {
			// The later ones are taken too, or returned.
			break
		}
		results[i] = collect(c, files[i])
		checked[i] = true
	}
	for {
		if _, ok := c.Circles(); !ok {
			break
		}
		i := p.nextOfOthers(lists)
		if i < 0 {
			break
		}
		if !checker.TakeFile(i, false) {
			continue
		}
		c.Visit(files[i])
		if errors := collect(c, files[i]); len(errors) > 0 {
			checker.ReturnFile(i)
		} else {
			checked[i] = true
		}
	}
	c.Visit(nil)

	e := &ast.Encoder{}
	circles, ok := c.Circles()
	e.Int(own)
	e.Bool(ok)
	e.Text(circles)
	for i, done := range checked {
		if done {
			e.Int(i)
		}
	}
	somewhere := make([]bool, len(files))
	for _, part := range w.exchange(e.String()) {
		d := ast.NewDecoder(part)
		owner := d.Int()
		agrees := d.Bool() && ok
		agrees = d.Text() == circles && agrees
		for !d.Done() {
			if i := d.Int(); agrees || owner == own {
				somewhere[i] = true
			}
		}
	}
	for _, i := range lists[own] {
		if !somewhere[i] || !checked[i] && c.HasErrors(files[i]) {
			results[i] = collect(c, files[i])
		}
	}
	p.program.shareDiagnostics(w, results)
}

// nextOfOthers returns a free file for a process that is done with its own, or -1: the last one of the checker that has
// most left, or near the end the largest one of all, so that the others do not have to wait for it later. The weight tells
// little about the time, so this begins well before the rest is too little to keep all processes busy as long as that file.
func (p *checkerPool) nextOfOthers(lists [][]int) int {
	found, most := -1, 0
	largest, size, total := -1, 0, 0
	for _, list := range lists {
		last, sum := -1, 0
		for _, i := range list {
			if checker.IsFree(i) {
				weight := int(p.program.note(i).weight)
				if weight > size {
					largest, size = i, weight
				}
				last = i
				sum += weight
			}
		}
		if sum > most {
			found, most = last, sum
		}
		total += sum
	}
	if 4*size*p.workers.count >= total {
		return largest
	}
	return found
}

func (p *Program) shareEmitResults(w *workers, emitters []*emitter) {
	if w.count == 1 {
		return
	}
	e := &ast.Encoder{}
	for i, emitter := range emitters {
		result := &emitter.emitResult
		if result.EmitSkipped || len(result.Diagnostics) > 0 || len(result.EmittedFiles) > 0 {
			e.Int(i)
			e.Bool(result.EmitSkipped)
			e.Diagnostics(result.Diagnostics, p.fileIndex)
			e.Int(len(result.EmittedFiles))
			for _, file := range result.EmittedFiles {
				e.Text(file.AsString())
			}
		}
	}
	for rank, part := range w.exchange(e.String()) {
		if rank == w.rank {
			continue
		}
		for d := ast.NewDecoder(part); !d.Done(); {
			result := &emitters[d.Int()].emitResult
			result.EmitSkipped = d.Bool()
			result.Diagnostics = d.Diagnostics(p.files)
			for range d.Int() {
				result.EmittedFiles = append(result.EmittedFiles, tspath.RootedFilePathFromAbsolute(d.Text()))
			}
		}
	}
}

func (p *Program) fileIndex(file *ast.SourceFile) int {
	if p.fileIndices == nil {
		p.fileIndices = make(map[*ast.SourceFile]int, len(p.files))
		for i, f := range p.files {
			p.fileIndices[f] = i
		}
	}
	index, ok := p.fileIndices[file]
	if !ok {
		panic("diagnostic in a file outside the program: " + file.FileName().AsString())
	}
	return index
}
