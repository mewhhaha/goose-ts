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
	ordered map[*ast.SourceFile]bool
	decided map[*ast.Node]bool // where only the order of checks decided the result of a comparison
	touchy  map[*ast.SourceFile]*touchy
	full    bool
	named   map[*ast.SourceFile]*checker.Named // what the declarations of each file name, or nil if they have errors
}

// touchy is about a file that was being checked when only the order of checks decided the result of a comparison.
type touchy struct {
	origins map[checker.RecursionId]bool // of the nested types
	nodes   []*ast.Node                  // of the file, that compared other types like these
}

// IsWarm reports whether this executable has a checker that knows the program.
func IsWarm() bool { return warm.checker != nil }

// NeedsFullCheck says that the parsed image could also skip a comparison.
func NeedsFullCheck() bool { return warm.full }

// Warm checks the program of this process with one checker, and keeps that. It returns an empty string on success
// or the reason the image cannot be kept. superseded is asked from time to time whether to stop.
func Warm(superseded func() bool) string {
	p := baseline.program
	options := p.Options()
	if options.NoUnusedLocals.IsTrue() || options.NoUnusedParameters.IsTrue() {
		// What a body uses then matters outside of it.
		return "unused checks"
	}
	if options.ImportHelpers.IsTrue() {
		// Only the first syntax that needs a helper has the error.
		return "importHelpers"
	}
	p.initCheckerPool(nil, func(files []*ast.SourceFile) []int { return make([]int, len(files)) })
	pool := p.compilerCheckerPool
	pool.createCheckers()
	c := pool.checker(0)
	if slices.ContainsFunc(c.GetAllErrors(), func(d *ast.Diagnostic) bool { return d.File() == nil || !p.SkipTypeChecking(d.File(), false) }) {
		// These are from merging declarations of several files, which is only done here.
		return "merged diagnostics"
	}
	index := func(file *ast.SourceFile) int { return p.fileIndex(file) }
	warm.ordered = make(map[*ast.SourceFile]bool)
	warm.decided = make(map[*ast.Node]bool)
	warm.touchy = make(map[*ast.SourceFile]*touchy)
	c.Trace()
	c.TakeAssumptions()
	c.TakeDecided()
	found, expected := &ast.Encoder{}, &ast.Encoder{}
	for i, file := range p.files {
		if i%64 == 0 && superseded() {
			return "superseded"
		}
		if slices.ContainsFunc(baseline.errors[file], checker.ReportedOnce) {
			return "reported once"
		}
		found.Diagnostics(p.getSemanticDiagnosticsWithChecker(context.Background(), c, file), index)
		expected.Diagnostics(baseline.errors[file], index)
		// A later comparison can settle a recursive assumption differently.
		// Deeply expanding types can even hide an error in a clean file.
		recursive, expanded := c.TakeAssumptions()
		decided, origins := c.TakeDecided()
		for _, node := range decided {
			warm.decided[node] = true
		}
		compared := c.TakeCompared()
		if len(decided) > 0 && len(origins) > 0 {
			t := &touchy{origins: origins}
			for _, d := range compared {
				if d.Meets(origins) && d.Node != nil && ast.GetSourceFileOfNode(d.Node) == file {
					t.nodes = append(t.nodes, d.Node)
				}
			}
			warm.touchy[file] = t
		}
		_, marked := baseline.errors[file]
		clean := len(baseline.errors[file]) == 0
		if expanded || marked && (recursive || clean) && !(clean && baseline.decided[file]) {
			warm.ordered[file] = true
		}
	}
	if found.String() != expected.String() {
		return "different diagnostics"
	}
	if c.Discards() {
		return "discarded errors"
	}
	if options.GetEmitDeclarations() {
		warm.named = make(map[*ast.SourceFile]*checker.Named)
		for i, file := range p.files {
			if i%64 == 0 && superseded() {
				return "superseded"
			}
			if !file.IsDeclarationFile {
				warm.named[file] = p.declares(c, file)
			}
		}
		c.TakeAssumptions()
		c.TakeDecided()
		c.TakeCompared()
	}
	warm.checker = c
	warm.names = newNameIndex(p, c)
	return ""
}

// BaselineErrors returns all errors of the baseline, as a run prints them.
func BaselineErrors() []*ast.Diagnostic {
	var all []*ast.Diagnostic
	for _, errors := range baseline.errors {
		all = append(all, errors...)
	}
	return SortAndDeduplicateDiagnostics(all)
}
