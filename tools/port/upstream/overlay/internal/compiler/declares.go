package compiler

import (
	"slices"

	"github.com/microsoft/TypeScript/tsc/internal/ast"
	"github.com/microsoft/TypeScript/tsc/internal/checker"
	"github.com/microsoft/TypeScript/tsc/internal/goosert/context"
)

// With declaration or composite, a program without other errors can have some about what its declaration files would
// contain. A warm image knows for each file whether there are any, and what its declarations name in other files. After an
// edit it looks again at each file that was reached, and at those that name something from a statement that is not there
// any more, or through a module that exports it in another way. If one of them has such an error, the image without a
// checker does the work, because the text of these errors can depend on the order of checks.

// declares returns what the declarations of a file name, or nil if they have errors.
func (p *Program) declares(c *checker.Checker, file *ast.SourceFile) *checker.Named {
	named := c.NoteNamed(true)
	defer c.NoteNamed(false)
	host, done := newEmitHost(context.Background(), p, file)
	defer done()
	if len(getDeclarationDiagnostics(host, file)) > 0 {
		return nil
	}
	return named
}

// declares reports whether it is certain that no file has an error in its declarations. files has the reached ones.
func (r *recheck) declares(files []int32) bool {
	p := r.program
	var gone []*ast.Node
	for _, f := range r.files {
		leads := false // whether the module exports what other statements or modules declare in another way
		for j, statement := range f.before.Statements.Nodes {
			if f.before != f.after && !slices.Contains(f.pairs, j) {
				gone = append(gone, statement)
				leads = leads || leadsOn(statement)
			}
		}
		for i, statement := range f.after.Statements.Nodes {
			leads = leads || f.pairs[i] < 0 && leadsOn(statement)
		}
		if leads {
			gone = append(gone, f.before.AsNode())
		}
	}
	r.checker.ForgetNamed()
	for i, file := range p.files {
		index := int32(i)
		if file.IsDeclarationFile || r.dropped[index] {
			continue
		}
		if !slices.Contains(files, index) {
			named := warm.named[file]
			if named == nil {
				return false
			}
			if !(r.isLed && named.Specifies) && !slices.ContainsFunc(gone, func(node *ast.Node) bool { return named.Nodes[node] }) {
				continue
			}
		}
		if p.declares(r.checker, file) == nil {
			return false
		}
	}
	return true
}

// leadsOn reports whether a statement is an import, or an export of what another one declares.
func leadsOn(statement *ast.Node) bool {
	switch statement.Kind {
	case ast.KindImportDeclaration, ast.KindImportEqualsDeclaration, ast.KindExportDeclaration, ast.KindExportAssignment:
		return true
	}
	return false
}
