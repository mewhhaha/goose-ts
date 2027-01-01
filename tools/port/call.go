package main

import (
	"fmt"
	"go/ast"
	"go/token"
	"go/types"
	"os"
	"path/filepath"
	"slices"
	"strings"
)

// static returns the function a call names, or nil when the callee is a value.
func (f *function) static(fun ast.Expr) *types.Func {
	switch x := ast.Unparen(fun).(type) {
	case *ast.Ident:
		fn, _ := f.info.Uses[x].(*types.Func)
		return fn
	case *ast.SelectorExpr:
		if f.info.Selections[x] != nil {
			return nil
		}
		fn, _ := f.info.Uses[x.Sel].(*types.Func)
		return fn
	case *ast.IndexExpr:
		return f.static(x.X)
	case *ast.IndexListExpr:
		return f.static(x.X)
	}
	return nil
}

func calledName(fun ast.Expr) *ast.Ident {
	switch x := ast.Unparen(fun).(type) {
	case *ast.Ident:
		return x
	case *ast.SelectorExpr:
		return x.Sel
	case *ast.IndexExpr:
		return calledName(x.X)
	case *ast.IndexListExpr:
		return calledName(x.X)
	}
	return nil
}

func (f *function) call(x *ast.CallExpr) string {
	outer := f.spread
	f.spread = ""
	text := f.plainCall(x)
	if f.spread != "" {
		// A block, so that this runs when and as often as the call.
		text = "({ " + f.spread + text + " })"
	}
	f.spread = outer
	return text
}

func (f *function) plainCall(x *ast.CallExpr) string {
	fun := ast.Unparen(x.Fun)
	tv := f.info.Types[fun]
	if tv.IsType() {
		return f.conversion(x.Args[0], f.typ(fun))
	}
	if tv.IsBuiltin() {
		return f.builtin(x, calledName(fun).Name)
	}
	sig := signatureOf(f.typ(fun))
	if fn := f.static(fun); fn != nil {
		if fn.Origin().FullName() == "github.com/microsoft/TypeScript/tsc/internal/goosert/words.OrByte" {
			u, ok := ast.Unparen(x.Args[0]).(*ast.UnaryExpr)
			if !ok || u.Op != token.AND {
				return f.errorf(x, "words.OrByte requires &s.field")
			}
			sel, ok := ast.Unparen(u.X).(*ast.SelectorExpr)
			if !ok {
				return f.errorf(x, "words.OrByte requires &s.field")
			}
			base, _, index := f.selection(sel)
			for _, i := range index {
				base = f.field(base, i)
			}
			if base.id == "" || f.t.goose(base.typ) != "u8" {
				return f.errorf(x, "words.OrByte requires u8 field in MEM")
			}
			bits := f.convert(x.Args[1], types.Typ[types.Uint8])
			wordAddr := plus(base.id, base.offset/4, "")
			shift := (base.offset % 4) * 8
			return fmt.Sprintf("or_word(%s, (%s as u32) << %d)", wordAddr, bits, shift)
		}
		known := f.direct(x, fn)
		args := f.arguments(x, sig)
		if known = settle(known); known != nil {
			return f.invoke(f.t.wantKnown(fn.Origin(), f.typeArgs(calledName(x.Fun)), nil, known), args)
		}
		return f.callFunction(x, fn, args)
	}
	if v := f.variableOf(fun); v != nil {
		if k := f.knownVar(v); k != nil {
			return f.callKnown(k, v, f.arguments(x, sig))
		}
	}
	sel, ok := fun.(*ast.SelectorExpr)
	if !ok {
		if ix, isIndex := fun.(*ast.IndexExpr); isIndex {
			sel, ok = ix.X.(*ast.SelectorExpr)
			ok = ok && f.info.Selections[sel] != nil && f.info.Selections[sel].Kind() == types.MethodVal
		}
	}
	if ok && f.info.Selections[sel] != nil && f.info.Selections[sel].Kind() == types.MethodVal {
		if len(x.Args) == 0 && len(f.typeArgs(sel.Sel)) == 0 && len(f.info.Selections[sel].Index()) == 1 {
			if id, isId := ast.Unparen(sel.X).(*ast.Ident); isId {
				if v, isVar := f.info.Uses[id].(*types.Var); isVar && !f.t.boxed[v] && f.recv != v {
					if ks := f.knownKinds[v]; len(ks) > 0 {
						if m, isFn := f.info.Selections[sel].Obj().(*types.Func); isFn &&
							types.Identical(f.typ(sel.X), m.Origin().Signature().Recv().Type()) {
							if om, okOm := f.t.offsetMethodOf(m.Origin()); okOm {
								wordOff := uint8(0)
								uniform := true
								for i, k := range ks {
									if k < 0 || int(k) >= len(om.table) || om.table[k] == 0 {
										uniform = false
										break
									}
									if i == 0 {
										wordOff = om.table[k]
									} else if om.table[k] != wordOff {
										uniform = false
										break
									}
								}
								if uniform && wordOff != 0 {
									if name, okLoc := f.local(v); okLoc {
										addr := plus(name, int(wordOff), "")
										if om.loadMode {
											return "MEM[" + addr + "]"
										}
										return addr
									}
								}
							}
						}
					}
				}
			}
		}
		base, obj, _ := f.selection(sel)
		var known map[int]*knownFunc
		if m, ok := obj.(*types.Func); ok && !f.t.isIface(m.Signature().Recv().Type()) {
			known = f.direct(x, m)
		}
		args := f.arguments(x, sig)
		return f.callMethodKnown(f.typeArgs(sel.Sel), base, f.pkg, sel.Sel.Name, args, settle(known))
	}
	if sig == nil {
		return f.errorf(x, "call of %s", f.typ(fun))
	}
	args := append([]string{f.expr(fun)}, f.arguments(x, sig)...)
	return f.invoke(f.t.caller(sig), args)
}

func (f *function) callFunction(x *ast.CallExpr, fn *types.Func, args []string) string {
	targs := f.typeArgs(calledName(x.Fun))
	if native := intrinsics[fn.Origin().FullName()]; native != nil {
		return native(f, x, args, targs)
	}
	if fn.Pkg().Name() == "host" && strings.HasSuffix(fn.Pkg().Path(), "/host") {
		return "host_" + fn.Name() + "(" + strings.Join(args, ", ") + ")"
	}
	if fn.Name() == "Lookup" && strings.HasSuffix(fn.Pkg().Path(), "/goosert/libs") {
		f.t.library(fn.Pkg())
		return "libs_Lookup(" + args[0] + ")"
	}
	return f.invoke(f.t.want(fn.Origin(), targs, nil), args)
}

// library writes the function that returns an embedded declaration file. A file's text joins HEAP when it is first
// looked up.
func (t *translator) library(pkg *types.Package) {
	if t.helper("libs_Lookup") {
		return
	}
	dir := ""
	for _, p := range t.pkgs {
		if p.Types == pkg {
			dir = filepath.Join(filepath.Dir(p.GoFiles[0]), "data")
		}
	}
	entries, err := os.ReadDir(dir)
	if err != nil {
		t.errorf(nil, "%v", err)
		return
	}
	var b strings.Builder
	b.WriteString("fn libs_add(text: const u8[:]) -> Str, bool {\n    let p = HEAP.len;\n    HEAP.append(text);\n    return text_since(p), true;\n}\n\n")
	b.WriteString("fn libs_Lookup(name: Str) -> Str, bool {\n    let text = bytes_in(name);\n")
	for _, e := range entries {
		data, err := os.ReadFile(filepath.Join(dir, e.Name()))
		if err != nil {
			t.errorf(nil, "%v", err)
		}
		t.embedded["libs/"+e.Name()] = string(data)
		fmt.Fprintf(&b, "    if text == \"%s\" { return libs_add(embed_file(\"libs/%s\")); }\n", e.Name(), e.Name())
	}
	b.WriteString("    return Str {}, false;\n}\n")
	t.helpers = append(t.helpers, b.String())
}

func (f *function) invoke(name string, args []string) string {
	early, args := f.sequence(args)
	call := f.callee(name) + "(" + strings.Join(args, ", ") + ")"
	if early != "" {
		return "({ " + early + call + " })"
	}
	return call
}

// sequence keeps Go's order for a list of expressions: calls run first, from left to right, and variables are read after
// them. It returns the statements that must come first.
func (f *function) sequence(list []string) (string, []string) {
	last := 0
	for i, s := range list {
		if changes(s) {
			last = i
		}
	}
	read := false
	for _, s := range list[:last] {
		read = read || strings.Contains(s, "[") && !changes(s)
	}
	if !read {
		return "", list
	}
	f.t.sequenced++
	var early strings.Builder
	list = slices.Clone(list)
	for i, s := range list {
		if changes(s) {
			n := f.temp("a")
			fmt.Fprintf(&early, "let %s = %s; ", n, s)
			list[i] = n
		}
	}
	return early.String(), list
}

// arguments converts call arguments to parameter types and packs variadic ones.
func (f *function) arguments(x *ast.CallExpr, sig *types.Signature) []string {
	params := sig.Params()
	if len(x.Args) == 1 && params.Len() > 0 {
		if tuple, ok := f.typ(x.Args[0]).(*types.Tuple); ok {
			// f(g()) with several results.
			var names, args, rest []string
			for i := range tuple.Len() {
				n := f.temp("r")
				names = append(names, n)
				r := result{tuple.At(i).Type(), n}
				if sig.Variadic() && i >= params.Len()-1 {
					elem := params.At(params.Len() - 1).Type().Underlying().(*types.Slice).Elem()
					rest = append(rest, f.typed(elem, r.as(f, elem)))
				} else {
					args = append(args, r.as(f, params.At(i).Type()))
				}
			}
			f.spread = fmt.Sprintf("let %s = %s; ", strings.Join(names, ", "), f.expr(x.Args[0]))
			if len(rest) > 0 {
				elem := params.At(params.Len() - 1).Type().Underlying().(*types.Slice).Elem()
				args = append(args, "slice_of("+f.t.arena(elem)+", ["+strings.Join(rest, ", ")+"])")
			} else if sig.Variadic() {
				args = append(args, "Slice {}")
			}
			return args
		}
	}
	var args []string
	fixed := params.Len()
	if sig.Variadic() && !x.Ellipsis.IsValid() {
		fixed--
	}
	for i := 0; i < fixed && i < len(x.Args); i++ {
		args = append(args, f.convert(x.Args[i], params.At(i).Type()))
	}
	if fixed < params.Len() {
		if len(x.Args) == fixed {
			args = append(args, "Slice {}")
		} else {
			elem := params.At(fixed).Type().Underlying().(*types.Slice).Elem()
			var list []string
			for _, a := range x.Args[fixed:] {
				list = append(list, f.typedExpr(a, elem))
			}
			args = append(args, "slice_of("+f.t.arena(elem)+", ["+strings.Join(list, ", ")+"])")
		}
	}
	return args
}

// callMethod calls a method on a value, finding it through embedded fields.
func (f *function) callMethod(targs []types.Type, base place, pkg *types.Package, name string, args []string) string {
	return f.callMethodKnown(targs, base, pkg, name, args, nil)
}

func (f *function) callMethodKnown(targs []types.Type, base place, pkg *types.Package, name string, args []string, known map[int]*knownFunc) string {
	obj, index := f.t.lookup(base.typ, pkg, name)
	m, ok := obj.(*types.Func)
	if !ok {
		return f.errorf(nil, "no method %s in %s", name, base.typ)
	}
	for _, i := range index[:len(index)-1] {
		base = f.field(base, i)
	}
	if f.t.isIface(base.typ) {
		return f.invoke(f.t.method(base.typ, m), append([]string{f.load(base)}, args...))
	}
	origin := m.Origin()
	recv := base.typ
	ptr, isPtr := types.Unalias(recv).(*types.Pointer)
	if isPtr {
		recv = ptr.Elem()
	}
	var list []types.Type
	if n, ok := types.Unalias(recv).(*types.Named); ok && n.TypeArgs() != nil {
		for i := range n.TypeArgs().Len() {
			list = append(list, n.TypeArgs().At(i))
		}
	}
	list = append(list, targs...)
	if native := intrinsics[origin.FullName()]; native != nil {
		self := ""
		if isPtr {
			self = f.load(base)
		} else if _, p := types.Unalias(origin.Signature().Recv().Type()).(*types.Pointer); p {
			self = f.address(nil, base)
		} else {
			self = f.load(base)
		}
		return native(f, nil, append([]string{self}, args...), list)
	}
	self := ""
	var path *receiverPath
	if _, wantsPtr := types.Unalias(origin.Signature().Recv().Type()).(*types.Pointer); wantsPtr {
		switch {
		case isPtr:
			self = f.load(base)
		case base.id != "" && len(base.path) > 0 && f.t.small(base.typ) && !f.t.unpathable[origin] && fieldsOnly(base.path):
			self = base.idWrite
			path = &receiverPath{root: base.root, path: base.path, suffix: base.suffix}
		default:
			self = f.address(nil, base)
		}
	} else if isPtr {
		self = f.load(f.deref(recv, f.load(base)))
	} else {
		self = f.load(base)
	}
	return f.invoke(f.t.wantKnown(origin, list, path, known), append([]string{self}, args...))
}

func fieldsOnly(path []*types.Var) bool {
	for _, v := range path {
		if v == nil {
			return false
		}
	}
	return true
}

func (f *function) conversion(e ast.Expr, to types.Type) string {
	from := f.typ(e)
	tv := f.info.Types[e]
	if tv.IsNil() {
		return f.t.zero(to)
	}
	if f.t.isIface(to) {
		return f.convert(e, to)
	}
	a, b := types.Unalias(from).Underlying(), types.Unalias(to).Underlying()
	ab, aBasic := a.(*types.Basic)
	bb, bBasic := b.(*types.Basic)
	if bBasic && bb.Kind() == types.UnsafePointer || aBasic && ab.Kind() == types.UnsafePointer {
		return f.unsafeConversion(e, to)
	}
	if tv.Value != nil && bBasic && aBasic && bb.Info()&types.IsString == 0 {
		return f.typed(to, f.constant(e, to, tv.Value))
	}
	value := f.expr(e)
	switch {
	case aBasic && bBasic:
		if bb.Info()&types.IsString != 0 {
			if ab.Info()&types.IsString != 0 {
				return value
			}
			return "text_of_rune((" + value + ") as! i64)"
		}
		x, y := f.t.goose(from), f.t.goose(to)
		if x == y {
			return value
		}
		if y[0] == 'f' {
			return "(" + f.typed(from, value) + " as " + y + ")"
		}
		return "(" + f.typed(from, value) + " as! " + y + ")"
	case aBasic && ab.Info()&types.IsString != 0:
		if s, ok := b.(*types.Slice); ok {
			if f.t.goose(s.Elem()) == "u8" {
				return "bytes_of_text(" + value + ")"
			}
			return "runes_of_text(" + f.t.arena(s.Elem()) + ", " + value + ")"
		}
	case bBasic && bb.Info()&types.IsString != 0:
		if s, ok := a.(*types.Slice); ok {
			if f.t.goose(s.Elem()) == "u8" {
				return "text_of_bytes(" + value + ")"
			}
			return "text_of_runes(" + f.t.arena(s.Elem()) + ", " + value + ")"
		}
	}
	if arr, ok := b.(*types.Array); ok {
		if _, ok := a.(*types.Slice); ok {
			return f.t.unpack(to, fmt.Sprintf("slice_part(%s, 0, %d).p", value, arr.Len()))
		}
	}
	if f.t.goose(from) == f.t.goose(to) {
		return value
	}
	return f.errorf(e, "conversion from %s to %s", from, to)
}

// unsafeConversion handles pointer identity and casts between a struct and the value embedded at its start.
func (f *function) unsafeConversion(e ast.Expr, to types.Type) string {
	inner := ast.Unparen(e)
	if ptr, ok := types.Unalias(to).Underlying().(*types.Pointer); ok {
		call, ok := inner.(*ast.CallExpr)
		if !ok || !f.info.Types[call.Fun].IsType() {
			return f.errorf(e, "cast from unsafe.Pointer")
		}
		source, ok := types.Unalias(f.typ(call.Args[0])).Underlying().(*types.Pointer)
		if !ok {
			return f.errorf(e, "cast from unsafe.Pointer")
		}
		value := f.expr(call.Args[0])
		if types.Identical(source.Elem(), ptr.Elem()) {
			return value
		}
		if f.castPointer(e, source.Elem(), ptr.Elem()) {
			return value
		}
		return f.errorf(e, "cast from %s to %s", source, ptr)
	}
	value := f.expr(e)
	if f.t.goose(to) == "u32" {
		return value
	}
	return "(" + value + " as! " + f.t.goose(to) + ")"
}

// fresh gives the last n elements of a slice their own copies of the fields that are stored separately.
func (f *function) fresh(elem types.Type) string {
	g := f.t.goose(elem)
	name := "fresh_" + g
	if !f.t.helper(name) {
		a := f.t.arena(elem)
		f.t.helpers = append(f.t.helpers, fmt.Sprintf(
			"fn %s(s: Slice, n: i64) -> Slice {\n    for i in s.n - n..s.n { %s[s.p + %s] = %s(%s[s.p + %s]); }\n    return s;\n}\n",
			name, a, f.t.times(elem, "i"), f.t.clone(elem), a, f.t.times(elem, "i")))
	}
	return name
}

func (f *function) builtin(x *ast.CallExpr, name string) string {
	arg := func(i int) types.Type { return types.Unalias(f.typ(x.Args[i])).Underlying() }
	switch name {
	case "len":
		switch u := arg(0).(type) {
		case *types.Map:
			return "map_size(" + f.expr(x.Args[0]) + ")"
		case *types.Array:
			return fmt.Sprint(u.Len())
		}
		return "len_of(" + f.expr(x.Args[0]) + ")"
	case "cap":
		return "cap_of(" + f.expr(x.Args[0]) + ")"
	case "append":
		u, ok := f.typ(x).Underlying().(*types.Slice)
		if !ok {
			break
		}
		s, a := f.convert(x.Args[0], f.typ(x)), f.t.arena(u.Elem())
		if len(x.Args) == 1 {
			return s
		}
		if x.Ellipsis.IsValid() {
			rest := f.expr(x.Args[1])
			if f.t.needsClone(u.Elem()) {
				l, r := f.temp("s"), f.temp("s")
				return fmt.Sprintf("({ let %s = %s; let %s = %s; %s(append_all(%s, %s, %s), len_of(%s)) })", l, s, r, rest, f.fresh(u.Elem()), a, l, r, r)
			}
			if b, ok := arg(1).(*types.Basic); ok && b.Info()&types.IsString != 0 {
				rest = "slice_of_text(" + rest + ")"
			}
			return "append_all(" + a + ", " + s + ", " + rest + ")"
		}
		for _, e := range x.Args[1:] {
			s = "append_one(" + a + ", " + s + ", " + f.typedExpr(e, u.Elem()) + ")"
		}
		return s
	case "copy":
		u, ok := arg(0).(*types.Slice)
		if !ok {
			break
		}
		if f.t.needsClone(u.Elem()) {
			d, n := f.temp("s"), f.temp("n")
			return fmt.Sprintf("({ let %s = %s; let %s = copy_into(%s, %s, %s); let _ = %s(Slice { p: %s.p, n: %s as! u32 }, %s); %s })",
				d, f.expr(x.Args[0]), n, f.t.arena(u.Elem()), d, f.expr(x.Args[1]), f.fresh(u.Elem()), d, n, n, n)
		}
		from := f.expr(x.Args[1])
		if b, ok := arg(1).(*types.Basic); ok && b.Info()&types.IsString != 0 {
			from = "slice_of_text(" + from + ")"
		}
		return "copy_into(" + f.t.arena(u.Elem()) + ", " + f.expr(x.Args[0]) + ", " + from + ")"
	case "clear":
		switch u := arg(0).(type) {
		case *types.Map:
			return "map_clear(" + f.t.entries(u) + ", " + f.expr(x.Args[0]) + ")"
		case *types.Slice:
			return "clear_all(" + f.t.arena(u.Elem()) + ", " + f.expr(x.Args[0]) + ")"
		}
	case "delete":
		if u, ok := arg(0).(*types.Map); ok {
			return "map_delete(" + f.t.entries(u) + ", " + f.expr(x.Args[0]) + ", " + f.key(x.Args[1], u) + ")"
		}
	case "make":
		switch u := types.Unalias(f.typ(x)).Underlying().(type) {
		case *types.Slice:
			n := f.integer(x.Args[1])
			c := n
			if len(x.Args) > 2 {
				c = f.integer(x.Args[2])
			}
			if n == c && impure(n) {
				return "({ let made = " + n + "; slice_new(" + f.t.arena(u.Elem()) + ", made, made) })"
			}
			return "slice_new(" + f.t.arena(u.Elem()) + ", " + n + ", " + c + ")"
		case *types.Map:
			n := "0"
			if len(x.Args) > 1 {
				n = f.integer(x.Args[1])
			}
			return "map_new(" + n + ")"
		}
	case "new":
		typ := types.Unalias(f.typ(x)).Underlying().(*types.Pointer).Elem()
		value := f.t.zero(typ)
		if !f.info.Types[x.Args[0]].IsType() {
			value = f.convert(x.Args[0], typ) // new(value)
		}
		return f.t.create(typ, f.typed(typ, value))
	case "min", "max":
		typ := f.typ(x)
		s := f.typedExpr(x.Args[0], typ)
		for _, e := range x.Args[1:] {
			s = name + "_of(" + s + ", " + f.typedExpr(e, typ) + ")"
		}
		return s
	case "panic":
		return "go_panic(" + f.panicText(x.Args[0]) + ")"
	case "recover":
		return "Iface {}"
	case "print", "println":
		return f.printCall(x, name == "println")
	case "Sizeof":
		return fmt.Sprint(types.SizesFor("gc", "amd64").Sizeof(f.typ(x.Args[0])))
	case "String":
		return f.unsafeText(x)
	case "StringData":
		return "(" + f.expr(x.Args[0]) + ").p"
	case "SliceData":
		return "(" + f.expr(x.Args[0]) + ").p"
	case "Slice":
		n := f.integer(x.Args[1])
		return "slice_at(" + f.expr(x.Args[0]) + ", " + n + ")"
	}
	return f.errorf(x, "builtin %s", name)
}

// printCall writes the arguments of the print and println builtins to stderr.
func (f *function) printCall(x *ast.CallExpr, line bool) string {
	out := "({ "
	for i, e := range x.Args {
		if line && i > 0 {
			out += `write_stderr(" "); `
		}
		b, ok := types.Default(types.Unalias(f.typ(e)).Underlying()).(*types.Basic)
		switch {
		case ok && b.Info()&types.IsString != 0:
			out += "write_stderr(bytes_in(" + f.convert(e, types.Typ[types.String]) + ")); "
		case ok && b.Info()&types.IsBoolean != 0:
			out += "write_stderr(if " + f.expr(e) + ` { "true" } else { "false" }); `
		case ok && b.Info()&types.IsUnsigned != 0:
			out += "print_integer((" + f.typedExpr(e, b) + ") as u64, false); "
		case ok && b.Info()&types.IsInteger != 0:
			out += "print_integer(((" + f.typedExpr(e, b) + ") as i64) as! u64, true); "
		default:
			return f.errorf(e, "print of %s", f.typ(e))
		}
	}
	if line {
		out += `write_stderr("\n"); `
	}
	return out + "})"
}

func (f *function) unsafeText(x *ast.CallExpr) string {
	return "text_at(" + f.expr(x.Args[0]) + ", " + f.integer(x.Args[1]) + ")"
}

// panicText keeps the message of a panic when it is a string.
func (f *function) panicText(e ast.Expr) string {
	typ := f.typ(e)
	if b, ok := types.Unalias(typ).Underlying().(*types.Basic); ok && b.Info()&types.IsString != 0 {
		return f.convert(e, types.Typ[types.String])
	}
	return "({ let _ = " + f.expr(e) + "; " + f.t.literal("panic at "+panicLocation(f.pkg, f.t.fset.Position(e.Pos()))) + " })"
}

// Keep the build directory out of the literal pool. Its length used to move
// the strings after a panic even for two builds of the same program.
func panicLocation(pkg *types.Package, pos token.Position) string {
	if filepath.IsAbs(pos.Filename) && pkg != nil && pkg.Path() != "" {
		pos.Filename = pkg.Path() + "/" + filepath.Base(pos.Filename)
	}
	return pos.String()
}
