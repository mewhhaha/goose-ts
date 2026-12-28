package compiler

import (
	"slices"

	"github.com/microsoft/TypeScript/tsc/internal/ast"
	"github.com/microsoft/TypeScript/tsc/internal/checker"
	"github.com/microsoft/TypeScript/tsc/internal/goosert/context"
	"github.com/microsoft/TypeScript/tsc/internal/goosert/host"
	"github.com/microsoft/TypeScript/tsc/internal/symlinks"
	"github.com/microsoft/TypeScript/tsc/internal/tspath"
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
	emitHost, done := newEmitHost(context.Background(), p, file)
	defer done()
	if len(getDeclarationDiagnostics(emitHost, file)) > 0 {
		return nil
	}
	return named
}

// toDeclare returns the files whose declarations could have errors now. files has the reached ones. It reports whether
// the others are known to have none.
func (r *recheck) toDeclare(files []int32) ([]int32, bool) {
	p := r.program
	if !p.Options().GetEmitDeclarations() {
		return nil, true
	}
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
	specify := r.hasPackages || r.isLed && !p.keepsLinks()
	var result []int32
	for i, file := range p.files {
		index := int32(i)
		if file.IsDeclarationFile || r.dropped[index] {
			continue
		}
		if !slices.Contains(files, index) {
			named := warm.named[file]
			if named == nil {
				return nil, false
			}
			if !(specify && named.Specifies) && !slices.ContainsFunc(gone, func(node *ast.Node) bool { return named.Nodes[node] }) {
				continue
			}
		}
		result = append(result, index)
	}
	return result, true
}

// takeDeclared looks for errors in the declarations of files that no other process has taken. The word at next says how
// many are taken. The one at stop is set if there is an error, and then there is no need to go on.
func (r *recheck) takeDeclared(files []int32, next, stop uint32) {
	for taken := uint32(0); int(taken) < len(files) && host.CompareAndSwap(stop, 0, 0) == 0; {
		if now := host.CompareAndSwap(next, taken, taken+1); now != taken {
			taken = now
			continue
		}
		if r.program.declares(r.checker, r.program.files[files[taken]]) == nil {
			host.CompareAndSwap(stop, 0, 1)
		}
		taken++
	}
}

// keepsLinks finds out again which directories of packages are links to others, which decides how a declaration can name
// something in them. It reports whether these are the same as before.
func (p *Program) keepsLinks() bool {
	before := p.GetSymlinkCache().Directories()
	p.knownSymlinks = lazyValue[symlinks.KnownSymlinks]{}
	now := p.GetSymlinkCache().Directories()
	if before.Size() != now.Size() {
		return false
	}
	same := true
	now.Range(func(path tspath.PathKey, link *symlinks.KnownDirectoryLink) bool {
		old, ok := before.Load(path)
		same = ok && (old == nil) == (link == nil) && (old == nil || *old == *link)
		return same
	})
	return same
}

// leadsOn reports whether a statement is an import, or an export of what another one declares.
func leadsOn(statement *ast.Node) bool {
	switch statement.Kind {
	case ast.KindImportDeclaration, ast.KindImportEqualsDeclaration, ast.KindExportDeclaration, ast.KindExportAssignment:
		return true
	}
	return false
}
