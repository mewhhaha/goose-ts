package main

import (
	"go/ast"
	"go/types"
	"sort"
	"strconv"
	"strings"
)

// A call through a function value goes through a function that finds the callee by its tag. When a function literal or a
// declared function is an argument, the callee is translated once more for it, so that calls of the parameter are direct.

// knownFunc is the function that a parameter or variable always holds.
type knownFunc struct {
	key   string
	name  string
	param bool // the tag is not valid, because the parameter never leaves the function
	depth int
	call  func(f *function, env string, args []string) string
}

// directTag is the tag of a function value that nothing looks at.
const directTag = 1 << 30

// Larger functions are not worth a copy for each argument.
const maxDirectSize = 350

func (p *program) sizeOf(fn *types.Func) int {
	n, ok := p.lengths[fn]
	if !ok {
		if decl := p.decls[fn]; decl != nil && decl.Body != nil {
			ast.Inspect(decl.Body, func(ast.Node) bool { n++; return true })
		}
		p.lengths[fn] = n
	}
	return n
}

// knownVar returns what is known about a variable that holds a function.
func (f *function) knownVar(v *types.Var) *knownFunc {
	for g := f; g != nil; g = g.outer {
		if k := g.known[v]; k != nil {
			return k
		}
	}
	return nil
}

func (f *function) variableOf(e ast.Expr) *types.Var {
	if id, ok := ast.Unparen(e).(*ast.Ident); ok {
		v, _ := f.info.Uses[id].(*types.Var)
		return v
	}
	return nil
}

// leaves records that a parameter is used as a value, so callers must pass a valid tag.
func (f *function) leaves(v *types.Var) {
	if k := f.knownVar(v); k != nil && k.param && !f.t.escapes[v] {
		f.t.escapes[v] = true
		f.t.dirty = true
	}
}

// direct finds the arguments of a call for which the callee can have its own copy.
func (f *function) direct(x *ast.CallExpr, fn *types.Func) map[int]*knownFunc {
	origin := fn.Origin()
	size := f.t.sizeOf(origin)
	if size == 0 || size > maxDirectSize || intrinsics[origin.FullName()] != nil {
		return nil
	}
	params := origin.Signature().Params()
	var found map[int]*knownFunc
	for i, e := range x.Args {
		if i >= params.Len() || i == params.Len()-1 && origin.Signature().Variadic() || len(x.Args) != params.Len() {
			break
		}
		v := params.At(i)
		if signatureOf(v.Type()) == nil || v.Name() == "" || v.Name() == "_" || f.t.escapes[v] || f.t.facts(v).assigned > 0 || f.t.boxed[v] || isTypeParam(v.Type()) {
			continue
		}
		e = ast.Unparen(e)
		k := &knownFunc{}
		switch y := e.(type) {
		case *ast.FuncLit:
		case *ast.Ident, *ast.SelectorExpr, *ast.IndexExpr, *ast.IndexListExpr:
			if u := f.variableOf(e); u != nil {
				if f.knownVar(u) == nil {
					continue
				}
			} else if called := f.static(e); called != nil {
				if intrinsics[called.Origin().FullName()] != nil {
					continue
				}
			} else if s, ok := y.(*ast.SelectorExpr); !ok || f.info.Selections[s] == nil ||
				(f.info.Selections[s].Kind() != types.MethodVal && f.info.Selections[s].Kind() != types.MethodExpr) ||
				(f.info.Selections[s].Kind() == types.MethodVal && f.isPathReceiver(s.X)) {
				continue
			}
		default:
			continue
		}
		depth := 0
		for g := f; g != nil; g = g.outer {
			for _, k := range g.known {
				depth = max(depth, k.depth)
			}
		}
		if depth >= 3 {
			continue
		}
		k.depth = depth + 1
		if found == nil {
			found = map[int]*knownFunc{}
		}
		found[i] = k
		if f.directs == nil {
			f.directs = map[ast.Node]*knownFunc{}
		}
		f.directs[e] = k
	}
	return found
}

// settle returns the arguments that turned out to be functions.
func settle(known map[int]*knownFunc) map[int]*knownFunc {
	for i, k := range known {
		if k.param = true; k.call == nil {
			delete(known, i)
		}
	}
	if len(known) == 0 {
		return nil
	}
	return known
}

// register returns the tag of a function value, or notes the function when only a direct callee gets it.
func (f *function) register(node ast.Node, s *types.Signature, key, name string, call func(*function, string, []string) string) int {
	if k := f.directs[node]; k != nil {
		k.key, k.name, k.call = key, name, call
		return directTag
	}
	return f.t.value(s, key, name, call)
}

// holding notes that the next function value is the only one a variable gets.
func (f *function) holding(l, e ast.Expr) {
	id, ok := ast.Unparen(l).(*ast.Ident)
	if !ok {
		return
	}
	if _, ok := ast.Unparen(e).(*ast.FuncLit); !ok {
		return
	}
	if v, ok := f.info.Defs[id].(*types.Var); ok && f.t.facts(v).assigned == 0 {
		f.holder = v
	} else if v, ok := f.info.Uses[id].(*types.Var); ok && f.t.facts(v).late && f.t.facts(v).assigned == 1 {
		f.holder = v
	}
}

// callKnown calls a function that a variable is known to hold.
func (f *function) callKnown(k *knownFunc, v *types.Var, args []string) string {
	n, _ := f.local(v)
	if f.t.boxed[v] {
		n = f.t.at(f.t.apply(f.m, v.Type()), n)
	}
	early, args := f.sequence(args)
	call := k.call(f, n+".env", args)
	if early != "" {
		return "({ " + early + call + " })"
	}
	return call
}

func knownKey(known map[int]*knownFunc) (key, name string) {
	var order []int
	for i := range known {
		order = append(order, i)
	}
	sort.Ints(order)
	for _, i := range order {
		key += "^" + strconv.Itoa(i) + ":" + known[i].key
		name += "_" + known[i].name
	}
	return key, strings.Map(func(r rune) rune {
		if r < 128 && isWord(byte(r)) {
			return r
		}
		return -1
	}, name)
}
