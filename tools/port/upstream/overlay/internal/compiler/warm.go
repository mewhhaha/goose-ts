package compiler

import (
	"slices"

	"github.com/microsoft/TypeScript/tsc/internal/ast"
	"github.com/microsoft/TypeScript/tsc/internal/checker"
	"github.com/microsoft/TypeScript/tsc/internal/goosert/context"
)

// A warm image also has a checker that has checked the whole program, and repeats what a change reaches: see recheck.go.
// No image is made from a warm one, so a run never has to undo anything. Whenever it is not certain of an answer, it gives
// up, and the image without a checker does the work.

var warm struct {
	checker *checker.Checker
	names   *nameIndex
}

// IsWarm reports whether this executable has a checker that knows the program.
func IsWarm() bool { return warm.checker != nil }

// Warm checks the program of this process with one checker, and keeps that. It reports whether it found the same errors
// as the run whose output it gets. superseded is asked from time to time whether to stop.
func Warm(superseded func() bool) bool {
	p := baseline.program
	options := p.Options()
	if options.NoUnusedLocals.IsTrue() || options.NoUnusedParameters.IsTrue() {
		// What a body uses then matters outside of it.
		return false
	}
	if options.ImportHelpers.IsTrue() {
		// Only the first syntax that needs a helper has the error.
		return false
	}
	p.initCheckerPool(nil, func(files []*ast.SourceFile) []int { return make([]int, len(files)) })
	pool := p.compilerCheckerPool
	pool.createCheckers()
	c := pool.checker(0)
	if slices.ContainsFunc(c.GetAllErrors(), func(d *ast.Diagnostic) bool { return d.File() == nil || !p.SkipTypeChecking(d.File(), false) }) {
		// These are from merging declarations of several files, which is only done here.
		return false
	}
	index := func(file *ast.SourceFile) int { return p.fileIndex(file) }
	found, expected := &ast.Encoder{}, &ast.Encoder{}
	for i, file := range p.files {
		if i%64 == 0 && superseded() || slices.ContainsFunc(baseline.errors[file], checker.ReportedOnce) {
			return false
		}
		found.Diagnostics(p.getSemanticDiagnosticsWithChecker(context.Background(), c, file), index)
		expected.Diagnostics(baseline.errors[file], index)
	}
	if found.String() != expected.String() {
		return false
	}
	warm.checker = c
	warm.names = newNameIndex(p, c)
	return true
}

// BaselineErrors returns all errors of the baseline, as a run prints them.
func BaselineErrors() []*ast.Diagnostic {
	var all []*ast.Diagnostic
	for _, errors := range baseline.errors {
		all = append(all, errors...)
	}
	return SortAndDeduplicateDiagnostics(all)
}
