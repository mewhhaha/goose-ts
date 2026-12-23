package compiler

import (
	"github.com/microsoft/TypeScript/tsc/internal/ast"
	"github.com/microsoft/TypeScript/tsc/internal/checkcache"
	"github.com/microsoft/TypeScript/tsc/internal/goosert/host"
)

// Upstream runs its checkers on threads. A translated program has one thread, so it forks instead when the checkers
// have enough to do: after parsing and binding, every process continues the same program on its own copy of memory and
// uses only the checkers it owns. Wherever upstream waits for all checkers, the processes exchange their results, so
// each of them takes the same decisions from the same data as the threads would. Only the first process prints.
type workers struct {
	rank     int
	count    int
	children []int // handles, in the first process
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

// WorkerFoundInput is the exit code of a worker whose inputs the first process does not know.
const WorkerFoundInput = 3

var children []int

// WaitWorkers ends all other processes of this program and reports whether each of them ended normally.
func WaitWorkers() bool {
	ok := true
	for _, child := range children {
		ok = host.Wait(child) == 0 && ok
	}
	children = nil
	return ok
}

func startWorkers(count int, weight int) *workers {
	w := &workers{count: 1}
	if count < 2 || weight < minForkWeight {
		return w
	}
	checkcache.Forked()
	for rank := 1; rank < min(count, maxWorkers); rank++ {
		handle := host.Fork()
		if handle == 0 {
			// The count is not known yet: a later fork can fail.
			workerRank = rank
			w.rank = rank
			w.children = nil
			parts := w.receive(0)
			w.count = ast.NewDecoder(parts).Int()
			return w
		}
		if handle < 0 {
			break
		}
		w.children = append(w.children, handle)
		w.count++
	}
	children = w.children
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
	for rank, part := range w.exchange(e.String()) {
		if rank == w.rank {
			continue
		}
		for d := ast.NewDecoder(part); !d.Done(); {
			i := d.Int()
			list[i] = d.Diagnostics(p.files)
		}
	}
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
