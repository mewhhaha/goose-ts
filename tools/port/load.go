// Command port translates a closed Go program to Goose.
//
// Every function reachable from main is monomorphized and written as Goose
// source, one file per Go package. See README.md for the memory model.
package main

import (
	"flag"
	"fmt"
	"go/ast"
	"go/token"
	"go/types"
	"io/fs"
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"sort"
	"strings"

	"golang.org/x/tools/go/packages"
)

// program holds the type-checked input.
type program struct {
	fset  *token.FileSet
	pkgs  []*packages.Package // dependencies first
	info  map[*types.Package]*types.Info
	decls map[*types.Func]*ast.FuncDecl
	inits map[*types.Package][]*ast.FuncDecl
	std   map[*types.Package]bool
	vars  map[*types.Var]*varFacts // locals and parameters
	entry *types.Func
	// resume is the entry package's Resume function, or nil. A program image made by host.Snapshot starts there.
	resume *types.Func
	// Function sizes in syntax nodes.
	lengths map[*types.Func]int
}

// varFacts says how a function uses one of its variables.
type varFacts struct {
	assigned int  // assignments after the declaration
	captured bool // used inside a nested function literal
	late     bool // declared without a value
	loop     bool // declared by a three-clause for statement
	settled  bool // captured only by functions that are made after the last assignment
}

func addOverlay(config *packages.Config) error {
	root, err := exec.Command("go", "env", "GOROOT").Output()
	if err != nil {
		return err
	}
	config.Overlay = map[string][]byte{}
	return fs.WalkDir(overlayFiles, "overlay", func(path string, d fs.DirEntry, err error) error {
		if err != nil || d.IsDir() {
			return err
		}
		text, err := overlayFiles.ReadFile(path)
		name := strings.TrimSuffix(strings.TrimPrefix(path, "overlay/"), ".txt")
		config.Overlay[filepath.Join(strings.TrimSpace(string(root)), "src", name)] = text
		return err
	})
}

func load(dir, pattern string) (*program, error) {
	config := &packages.Config{
		Mode: packages.LoadAllSyntax | packages.NeedModule, Dir: dir,
		// This architecture has the fewest assembly bodies, and matches the 64-bit target.
		Env: append(os.Environ(), "GOWORK=off", "GOFLAGS=-mod=mod", "CGO_ENABLED=0", "GOOS=linux", "GOARCH=mips64le"),
	}
	if err := addOverlay(config); err != nil {
		return nil, err
	}
	roots, err := packages.Load(config, pattern)
	if err != nil {
		return nil, err
	}
	if len(roots) != 1 {
		return nil, fmt.Errorf("%s matches %d packages", pattern, len(roots))
	}
	p := &program{
		info: map[*types.Package]*types.Info{}, decls: map[*types.Func]*ast.FuncDecl{},
		inits: map[*types.Package][]*ast.FuncDecl{}, std: map[*types.Package]bool{}, vars: map[*types.Var]*varFacts{}, lengths: map[*types.Func]int{},
	}
	var failures []string
	packages.Visit(roots, nil, func(pkg *packages.Package) {
		for _, e := range pkg.Errors {
			failures = append(failures, e.Error())
		}
		p.fset = pkg.Fset
		p.pkgs = append(p.pkgs, pkg)
		p.info[pkg.Types] = pkg.TypesInfo
		p.std[pkg.Types] = pkg.Module == nil && pkg.PkgPath != "command-line-arguments"
		for _, file := range pkg.Syntax {
			for _, decl := range file.Decls {
				fn, ok := decl.(*ast.FuncDecl)
				if !ok {
					continue
				}
				if obj, ok := pkg.TypesInfo.Defs[fn.Name].(*types.Func); ok {
					p.decls[obj] = fn
					if fn.Recv == nil && fn.Name.Name == "init" {
						p.inits[pkg.Types] = append(p.inits[pkg.Types], fn)
					}
				}
			}
		}
	})
	if len(failures) > 0 {
		return nil, fmt.Errorf("the input does not type-check:\n%s", strings.Join(failures, "\n"))
	}
	main, _ := roots[0].Types.Scope().Lookup("main").(*types.Func)
	if main == nil {
		return nil, fmt.Errorf("%s has no main function", pattern)
	}
	p.entry = main
	p.resume, _ = main.Pkg().Scope().Lookup("Resume").(*types.Func)
	for _, pkg := range p.pkgs {
		for _, file := range pkg.Syntax {
			p.collect(pkg.TypesInfo, file)
		}
	}
	return p, nil
}

// collect records how each local variable is declared, captured and assigned.
func (p *program) collect(info *types.Info, file *ast.File) {
	facts := func(v *types.Var) *varFacts {
		f := p.vars[v]
		if f == nil {
			f = &varFacts{}
			p.vars[v] = f
		}
		return f
	}
	object := func(e ast.Expr) *types.Var {
		id, ok := ast.Unparen(e).(*ast.Ident)
		if !ok {
			return nil
		}
		v, _ := info.Uses[id].(*types.Var)
		return v
	}
	type span struct{ start, end token.Pos }
	writes := map[*types.Var][]span{}
	made := map[*types.Var][]token.Pos{} // where the functions that capture a variable begin
	var loops []span
	assign := func(e ast.Expr, by ast.Node) {
		// A write to an element of an array or a field of a struct changes the variable too.
		for {
			switch x := ast.Unparen(e).(type) {
			case *ast.SelectorExpr:
				if t := info.TypeOf(x.X); t != nil {
					if _, ok := t.Underlying().(*types.Struct); ok {
						e = x.X
						continue
					}
				}
				return
			case *ast.IndexExpr:
				if t := info.TypeOf(x.X); t != nil {
					if _, ok := t.Underlying().(*types.Array); ok {
						e = x.X
						continue
					}
				}
				return
			case *ast.Ident:
				if v := object(x); v != nil {
					facts(v).assigned++
					writes[v] = append(writes[v], span{by.Pos(), by.End()})
				}
				return
			default:
				return
			}
		}
	}
	// A range over a function turns its body into a nested function.
	type scope struct{ start, end token.Pos }
	var nests []scope
	ast.Inspect(file, func(n ast.Node) bool {
		switch n := n.(type) {
		case *ast.FuncLit:
			nests = append(nests, scope{n.Pos(), n.End()})
		case *ast.RangeStmt:
			if t := info.TypeOf(n.X); t != nil && !isTypeParam(t) {
				if _, ok := t.Underlying().(*types.Signature); ok {
					nests = append(nests, scope{n.Body.Pos(), n.Body.End()})
				}
			}
		}
		return true
	})
	sort.Slice(nests, func(i, j int) bool { return nests[i].start < nests[j].start })
	// inner returns where the outermost nested function around a use of a variable begins, if there is one.
	inner := func(pos token.Pos, v *types.Var) token.Pos {
		for _, s := range nests {
			if s.start > pos {
				break
			}
			if pos < s.end && !(s.start <= v.Pos() && v.Pos() < s.end) {
				return s.start
			}
		}
		return token.NoPos
	}
	var visit func(ast.Node) bool
	visit = func(n ast.Node) bool {
		switch n := n.(type) {
		case *ast.AssignStmt:
			for _, lhs := range n.Lhs {
				assign(lhs, n)
			}
		case *ast.IncDecStmt:
			assign(n.X, n)
		case *ast.RangeStmt:
			loops = append(loops, span{n.Pos(), n.End()})
			if n.Tok == token.ASSIGN {
				if n.Key != nil {
					assign(n.Key, n)
				}
				if n.Value != nil {
					assign(n.Value, n)
				}
			}
		case *ast.ForStmt:
			loops = append(loops, span{n.Pos(), n.End()})
			if init, ok := n.Init.(*ast.AssignStmt); ok && init.Tok == token.DEFINE {
				for _, lhs := range init.Lhs {
					if id, ok := lhs.(*ast.Ident); ok {
						if v, ok := info.Defs[id].(*types.Var); ok {
							facts(v).loop = true
						}
					}
				}
			}
		case *ast.ValueSpec:
			if len(n.Values) == 0 {
				for _, id := range n.Names {
					if v, ok := info.Defs[id].(*types.Var); ok {
						facts(v).late = true
					}
				}
			}
		case *ast.Ident:
			if v, ok := info.Uses[n].(*types.Var); ok && !v.IsField() && v.Pkg() != nil && v.Parent() != v.Pkg().Scope() {
				if at := inner(n.Pos(), v); at != token.NoPos {
					facts(v).captured = true
					made[v] = append(made[v], at)
				}
			}
		}
		return true
	}
	ast.Inspect(file, visit)
	for v, starts := range made {
		first := slices.Min(starts)
		settled := !facts(v).loop
		for _, w := range writes[v] {
			if w.end > first {
				settled = false
			}
			for _, l := range loops {
				// The function can be made in one round and the variable assigned in the next.
				if v.Pos() < l.start && l.start <= w.start && w.end <= l.end && first < l.end {
					settled = false
				}
			}
		}
		facts(v).settled = settled
	}
}

func isTypeParam(t types.Type) bool {
	_, ok := types.Unalias(t).(*types.TypeParam)
	return ok
}

func main() {
	dir := flag.String("C", ".", "directory of the Go module")
	out := flag.String("o", "", "output directory")
	checked := flag.Bool("check", false, "abort when the program reads through a nil pointer")
	noFork := flag.Bool("no-fork", false, "target a host without fork or shared memory")
	wordSamples := flag.Bool("profile-words", false, "sample allocations in MEM (requires -no-fork)")
	flag.Parse()
	if flag.NArg() != 1 || *out == "" || *wordSamples && !*noFork {
		fmt.Fprintln(os.Stderr, "usage: port [-C module] [-check] [-no-fork [-profile-words]] -o directory package")
		os.Exit(2)
	}
	p, err := load(*dir, flag.Arg(0))
	if err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(1)
	}
	t := newTranslator(p)
	t.checked = *checked
	t.noFork = *noFork
	t.wordSamples = *wordSamples
	files := t.translate()
	if os.Getenv("PORT_STATS") != "" {
		fmt.Fprintln(os.Stderr, "sequenced", t.sequenced)
	}
	if len(t.errors) > 0 {
		sort.Strings(t.errors)
		for _, e := range t.errors {
			fmt.Fprintln(os.Stderr, e)
		}
		fmt.Fprintf(os.Stderr, "%d unsupported constructs\n", len(t.errors))
	}
	for name, text := range files {
		path := filepath.Join(*out, name)
		err := os.MkdirAll(filepath.Dir(path), 0o755)
		if err == nil {
			err = os.WriteFile(path, []byte(text), 0o644)
		}
		if err != nil {
			fmt.Fprintln(os.Stderr, err)
			os.Exit(1)
		}
	}
	if len(t.errors) > 0 {
		os.Exit(1)
	}
}
