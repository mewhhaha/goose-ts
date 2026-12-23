// Command check_imports fails if code reachable from cmd/goosetsc in a derived tree needs something the translator does not support.
// Usage: go run . /home/user/port-src
package main

import (
	"fmt"
	"go/ast"
	"go/token"
	"go/types"
	"os"
	"sort"
	"strings"

	"golang.org/x/tools/go/callgraph/rta"
	"golang.org/x/tools/go/packages"
	"golang.org/x/tools/go/ssa"
	"golang.org/x/tools/go/ssa/ssautil"
)

const module = "github.com/microsoft/TypeScript/tsc/"

var allowed = map[string]bool{
	"strings": true, "strconv": true, "slices": true, "maps": true, "sort": true, "cmp": true, "unicode": true,
	"unicode/utf8": true, "unicode/utf16": true, "errors": true, "math": true, "math/bits": true, "iter": true,
}

// The translator supplies these bodies by name, so only their Go versions touch the outside world.
var native = map[string]bool{module + "internal/goosert/host": true, module + "internal/goosert/libs": true}

func main() {
	dir := os.Args[1]
	env := append(os.Environ(), "GOWORK=off", "GOFLAGS=-mod=mod", "CGO_ENABLED=0")
	loaded, err := packages.Load(&packages.Config{Mode: packages.LoadAllSyntax, Dir: dir, Env: env}, "./cmd/goosetsc")
	if err != nil {
		panic(err)
	}
	if packages.PrintErrors(loaded) > 0 {
		os.Exit(1)
	}
	program, roots := ssautil.AllPackages(loaded, ssa.InstantiateGenerics)
	program.Build()
	result := rta.Analyze([]*ssa.Function{roots[0].Func("main"), roots[0].Func("init")}, false)
	info := map[*types.Package]*types.Info{}
	files := map[*types.Package][]*ast.File{}
	packages.Visit(loaded, nil, func(p *packages.Package) { info[p.Types], files[p.Types] = p.TypesInfo, p.Syntax })

	problems := map[string][]string{}
	report := func(kind string, n ast.Node) {
		position := strings.TrimPrefix(program.Fset.Position(n.Pos()).String(), dir+"/")
		problems[kind] = append(problems[kind], position)
	}
	check := func(root ast.Node, in *types.Info) {
		fine := map[ast.Node]bool{}
		ast.Inspect(root, func(n ast.Node) bool {
			switch n := n.(type) {
			case *ast.GoStmt:
				report("go statement", n)
			case *ast.SelectStmt:
				report("select", n)
			case *ast.SendStmt:
				report("channel send", n)
			case *ast.ChanType:
				report("channel type", n)
			case *ast.UnaryExpr:
				if n.Op == token.ARROW {
					report("channel receive", n)
				}
			case *ast.CallExpr:
				if pointer := reinterpreted(n, in); pointer != nil {
					fine[pointer] = true
				}
				for _, argument := range unprintable(n, in) {
					report("value that goosert/fmt cannot print", argument)
				}
				if id, ok := ast.Unparen(n.Fun).(*ast.Ident); ok {
					if b, ok := in.Uses[id].(*types.Builtin); ok && b.Name() == "recover" {
						report("recover", n)
					}
				}
			case *ast.Ident:
				if fine[n] {
					break
				}
				object := in.Uses[n]
				if object == nil || object.Pkg() == nil {
					break
				}
				if _, ok := object.(*types.PkgName); ok {
					break
				}
				path := object.Pkg().Path()
				if !allowed[path] && !strings.HasPrefix(path, module) {
					report(path+"."+object.Name(), n)
				}
			}
			return true
		})
	}
	for f := range result.Reachable {
		if o := f.Origin(); o != nil {
			parameters := o.TypeParams()
			for i := range parameters.Len() {
				instances[parameters.At(i)] = append(instances[parameters.At(i)], f.TypeArgs()[i])
			}
		}
	}
	seen := map[ast.Node]bool{}
	reachable := map[*types.Package]bool{}
	count := 0
	for f := range result.Reachable {
		if o := f.Origin(); o != nil {
			f = o
		}
		if f.Pkg != nil {
			reachable[f.Pkg.Pkg] = true
		}
		s := f.Syntax()
		if s == nil || f.Parent() != nil || seen[s] || f.Pkg == nil {
			continue
		}
		seen[s] = true
		path := f.Pkg.Pkg.Path()
		if !strings.HasPrefix(path, module) {
			if strings.Contains(strings.Split(path, "/")[0], ".") {
				report("third-party "+path, s)
			}
			continue
		}
		if !native[path] {
			count++
			check(s, info[f.Pkg.Pkg])
		}
	}
	// Package initializers and type declarations are translated too, though no reachable function holds their syntax.
	for p := range reachable {
		if !strings.HasPrefix(p.Path(), module) || native[p.Path()] {
			continue
		}
		for _, file := range files[p] {
			for _, d := range file.Decls {
				if d, ok := d.(*ast.GenDecl); ok && d.Tok != token.IMPORT {
					check(d, info[p])
				}
			}
		}
	}
	kinds := make([]string, 0, len(problems))
	for kind := range problems {
		kinds = append(kinds, kind)
	}
	sort.Strings(kinds)
	for _, kind := range kinds {
		sort.Strings(problems[kind])
		shown := problems[kind]
		if len(shown) > 30 && len(os.Args) < 3 {
			shown = append(shown[:30:30], "...")
		}
		fmt.Printf("%d %s\n    %s\n", len(problems[kind]), kind, strings.Join(shown, "\n    "))
	}
	fmt.Printf("%d reachable functions, %d kinds of problem\n", count, len(kinds))
	if len(kinds) > 0 {
		os.Exit(1)
	}
}

// unprintable returns the arguments of a ...any parameter that goosert/fmt would print wrong: named types without a String
// or Error method, and named integers that have one but are formatted with %d.
func unprintable(call *ast.CallExpr, in *types.Info) (found []ast.Node) {
	signature, ok := in.TypeOf(call.Fun).(*types.Signature)
	if !ok || !signature.Variadic() || call.Ellipsis.IsValid() {
		return nil
	}
	first := signature.Params().Len() - 1
	list, ok := signature.Params().At(first).Type().(*types.Slice)
	if !ok {
		return nil
	}
	if element, ok := list.Elem().Underlying().(*types.Interface); !ok || !element.Empty() {
		return nil
	}
	if _, ok := list.Elem().(*types.TypeParam); ok {
		return nil
	}
	decimal := false
	if first > 0 {
		if format := in.Types[call.Args[first-1]].Value; format != nil {
			decimal = strings.Contains(format.ExactString(), "%d")
		}
	}
	for _, argument := range call.Args[min(first, len(call.Args)):] {
		t := in.TypeOf(argument)
		switch t.Underlying().(type) {
		case *types.Interface:
			continue
		}
		if basic, ok := t.(*types.Basic); ok {
			switch basic.Kind() {
			case types.String, types.Bool, types.Int, types.Int32, types.Int64, types.Uint8, types.Uint32, types.Uint64,
				types.Float64, types.UntypedNil, types.UntypedRune:
				continue
			}
			found = append(found, argument)
			continue
		}
		_, text := t.Underlying().(*types.Basic)
		methods := types.NewMethodSet(t)
		if methods.Lookup(nil, "String") == nil && methods.Lookup(nil, "Error") == nil || decimal && text {
			found = append(found, argument)
		}
	}
	return found
}

// reinterpreted returns the Pointer identifier of (*T)(unsafe.Pointer(p)) when one of *p and T starts with the other, so
// that the conversion only moves between an object and its embedded first field.
func reinterpreted(call *ast.CallExpr, in *types.Info) *ast.Ident {
	if len(call.Args) != 1 || !in.Types[call.Fun].IsType() {
		return nil
	}
	inner, ok := ast.Unparen(call.Args[0]).(*ast.CallExpr)
	if !ok || len(inner.Args) != 1 {
		return nil
	}
	selector, ok := ast.Unparen(inner.Fun).(*ast.SelectorExpr)
	if !ok || in.Uses[selector.Sel] != types.Unsafe.Scope().Lookup("Pointer") {
		return nil
	}
	target, ok := in.TypeOf(call.Fun).Underlying().(*types.Pointer)
	source, ok2 := in.TypeOf(inner.Args[0]).Underlying().(*types.Pointer)
	if !ok || !ok2 {
		return nil
	}
	if starts(target.Elem(), source.Elem()) || starts(source.Elem(), target.Elem()) {
		return selector.Sel
	}
	return nil
}

// instances lists the types that reachable code gives each type parameter.
var instances = map[*types.TypeParam][]types.Type{}

// starts reports whether a value of type outer has an inner at offset zero, after any fields without size.
func starts(outer, inner types.Type) bool {
	if types.Identical(outer, inner) {
		return true
	}
	if _, ok := outer.Underlying().(*types.Struct); ok && types.Identical(outer.Underlying(), inner.Underlying()) {
		return true // MutableNode is another name for Node.
	}
	if parameter, ok := outer.(*types.TypeParam); ok {
		known := instances[parameter]
		for _, t := range known {
			if !starts(t, inner) {
				return false
			}
		}
		return len(known) > 0
	}
	fields, ok := outer.Underlying().(*types.Struct)
	if !ok {
		return false
	}
	sizes := types.SizesFor("gc", "amd64")
	for i := range fields.NumFields() {
		field := fields.Field(i).Type()
		if starts(field, inner) {
			return true
		}
		if sizes.Sizeof(field) != 0 {
			return false
		}
	}
	return false
}
