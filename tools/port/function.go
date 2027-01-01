package main

import (
	"fmt"
	"go/ast"
	"go/constant"
	"go/token"
	"go/types"
	"regexp"
	"slices"
	"strconv"
	"strings"
)

// function translates one function body.
type function struct {
	t          *translator
	name       string
	pkg        *types.Package
	info       *types.Info
	m          subst
	sig        *types.Signature
	body       strings.Builder
	depth      int
	temps      int
	spread     string     // "let a, b = g(); " for a call f(g()), until that call is complete
	recv       *types.Var // receiver translated as a path into an enclosing struct
	recvFn     *types.Func
	path       *receiverPath
	names      map[*types.Var]string
	outer      *function
	lits       *int
	captures   []capture
	held       map[string]bool
	frames     []*frame
	defers     []*deferred
	named      []*types.Var // named results
	ranged     *rangedBody  // set for the body of a range over a function
	rangeLabel string
	known       map[*types.Var]*knownFunc
	knownKinds  map[*types.Var][]int64
	kindAliases map[*types.Var]*types.Var
	directs     map[ast.Node]*knownFunc // arguments whose callee is translated for them
	holder     *types.Var              // variable that gets the next function literal
	loose      []*function             // finished function literals, written after this function
}

// capture is a value a function literal takes from the function around it.
type capture struct{ name, typ string }

// frame is a Go statement that break or continue can target.
type frame struct {
	label string
	loop  bool   // accepts continue
	goose bool   // translated as a Goose loop
	jump  bool   // only a goto leaves it
	next  string // statements a continue must run first
	flag  string
	state map[int]bool // 1 break, 2 continue, requested from inside a nested Goose loop
}

type deferred struct {
	flag   string
	call   string
	direct bool
	decls  []string
}

// rangedBody describes how the body of a range over a function leaves the loop.
type rangedBody struct {
	state   string
	results []string
	parent  *function
	exits   map[int]*ast.BranchStmt
	returns bool
	bare    bool
	depth   int
}

func (t *translator) newFunction(name string, pkg *types.Package, m subst, sig *types.Signature) *function {
	t.recursion.node(name)
	return &function{known: map[*types.Var]*knownFunc{}, knownKinds: map[*types.Var][]int64{}, kindAliases: map[*types.Var]*types.Var{}, t: t, name: name, pkg: pkg, info: t.info[pkg], m: m, sig: sig,
		names: map[*types.Var]string{}, lits: new(int), held: map[string]bool{}}
}

func (f *function) line(format string, args ...any) {
	text := format
	if len(args) > 0 {
		text = fmt.Sprintf(format, args...)
	}
	f.body.WriteString(strings.Repeat("    ", f.depth+1))
	f.body.WriteString(text)
	f.body.WriteByte('\n')
}

func (f *function) temp(prefix string) string {
	root := f
	for root.outer != nil {
		root = root.outer
	}
	root.temps++
	return prefix + "_" + strconv.Itoa(root.temps)
}

func (f *function) errorf(n ast.Node, format string, args ...any) string {
	f.t.errorf(n, format, args...)
	return "0"
}

func (f *function) callee(name string) string {
	f.t.recursion.edge(f.name, name)
	return name
}

func (f *function) typ(e ast.Expr) types.Type {
	return f.t.apply(f.m, f.info.TypeOf(e))
}

// function translates a queued instance.
func (t *translator) function(i *instance) {
	fn := i.fn.Origin()
	decl := t.decls[fn]
	if decl == nil || decl.Body == nil {
		t.errorf(decl, "no Go body for %s", fn.FullName())
		return
	}
	sig := fn.Signature()
	m := subst{}
	n := 0
	for _, list := range []*types.TypeParamList{sig.RecvTypeParams(), sig.TypeParams()} {
		if list == nil {
			continue
		}
		for j := range list.Len() {
			if n >= len(i.args) {
				t.errorf(decl, "missing type arguments for %s", fn.FullName())
				return
			}
			m[list.At(j)] = i.args[n]
			n++
		}
	}
	params, results := t.applyTuple(m, sig.Params()), t.applyTuple(m, sig.Results())
	f := t.newFunction(i.name, fn.Pkg(), m, types.NewSignatureType(nil, nil, nil, params, results, sig.Variadic()))
	var list []string
	if recv := sig.Recv(); recv != nil {
		if i.path != nil {
			f.recv, f.recvFn, f.path = recv, fn, i.path
			f.names[recv] = "receiver"
			list = append(list, "receiver: u32")
			if decl.Recv.List[0].Names != nil && decl.Recv.List[0].Names[0].Name != "_" {
				// The name stays the same as in Go.
				f.names[recv] = safeName(recv.Name())
				list[0] = f.names[recv] + ": u32"
			}
		} else {
			list = append(list, f.parameter(recv, "receiver"))
		}
	}
	for j := range sig.Params().Len() {
		list = append(list, f.parameter(sig.Params().At(j), fmt.Sprintf("unused%d", j+1)))
		if k := i.known[j]; k != nil {
			f.known[sig.Params().At(j)] = k
		}
	}
	f.results(sig)
	f.block(decl.Body.List)
	f.finish(strings.Join(list, ", "), decl.Body)
	doc := ""
	if decl.Doc != nil {
		doc = decl.Doc.Text()
	}
	t.file(t.fileOf(fn.Pkg())).WriteString(f.text(doc))
}

// parameter declares a parameter and copies it when the body needs to change it or take its address.
func (f *function) parameter(v *types.Var, blank string) string {
	g := f.t.goose(f.t.apply(f.m, v.Type()))
	if v.Name() == "" || v.Name() == "_" {
		return blank + ": " + g
	}
	n := safeName(v.Name())
	f.names[v] = n
	facts := f.t.facts(v)
	if facts.captured && facts.assigned > 0 && !facts.settled {
		f.t.box(v)
	}
	if f.t.backed[v] {
		a := f.t.apply(f.m, v.Type()).Underlying().(*types.Array)
		f.line("let %s: u32 = slice_of(%s, %s).p;", n, f.t.arena(a.Elem()), n)
	} else if f.t.boxed[v] {
		typ := f.t.apply(f.m, v.Type())
		f.line("let %s: u32 = %s;", n, f.t.create(typ, n))
	} else if facts.assigned > 0 {
		f.line("var %s = %s;", n, n)
	}
	return n + ": " + g
}

func (t *translator) facts(v *types.Var) *varFacts {
	if x := t.vars[v]; x != nil {
		return x
	}
	return &varFacts{}
}

func (f *function) results(sig *types.Signature) {
	for i := range sig.Results().Len() {
		v := sig.Results().At(i)
		if v.Name() == "" {
			return
		}
		f.named = append(f.named, v)
		if v.Name() == "_" {
			f.names[v] = fmt.Sprintf("result%d", i+1)
			f.line("let result%d: %s = %s;", i+1, f.t.goose(f.t.apply(f.m, v.Type())), f.t.zero(f.t.apply(f.m, v.Type())))
			continue
		}
		if x := f.t.facts(v); x.captured {
			f.t.box(v)
		}
		f.declareNew(v, "", true)
	}
}

// declare introduces a local variable with a value, or the zero value when value is empty.
func (f *function) declare(v *types.Var, value string) {
	f.declareNew(v, value, false)
}

func (f *function) declareNew(v *types.Var, value string, mutable bool) {
	typ := f.t.apply(f.m, v.Type())
	n := safeName(v.Name())
	facts := f.t.facts(v)
	if facts.captured && facts.assigned > 0 && !facts.settled {
		f.t.box(v)
	}
	if value == "" {
		value = f.t.zero(typ)
	}
	g := f.t.goose(typ)
	switch {
	case f.t.backed[v]:
		a := typ.Underlying().(*types.Array)
		elem := f.t.arena(a.Elem())
		if facts.late || value == f.t.zero(typ) {
			f.line("let %s: u32 = array_new(%s, %d);", n, elem, a.Len())
		} else {
			f.line("let %s: u32 = slice_of(%s, %s).p;", n, elem, value)
		}
	case f.t.boxed[v]:
		f.line("let %s: u32 = %s;", n, f.t.create(typ, f.typed(typ, value)))
	case mutable || facts.assigned > 0:
		f.line("var %s: %s = %s;", n, g, value)
	default:
		f.line("let %s: %s = %s;", n, g, value)
	}
	f.names[v] = n
}

// finish completes the body: results that fall off the end and calls to deferred functions.
func (f *function) finish(params string, body *ast.BlockStmt) {
	text := f.body.String()
	f.body.Reset()
	f.t.sizes[f.name] = weight(text)
	header := recursiveMark(f.name) + "fn " + f.name + "(" + params + ")" + f.t.results(f.sig) + " {\n"
	var defers strings.Builder
	for i := len(f.defers) - 1; i >= 0; i-- {
		d := f.defers[i]
		header += "    var " + d.flag + ": bool = false;\n"
		if d.direct {
			for _, decl := range d.decls {
				header += "    " + decl + "\n"
			}
		} else {
			header += "    var " + d.flag + "_call: Func = Func {};\n"
		}
		fmt.Fprintf(&defers, "if %s { %s = false; %s; } ", d.flag, d.flag, d.call)
	}
	text = strings.ReplaceAll(text, "\x02", defers.String())
	f.body.WriteString(header)
	f.body.WriteString(text)
	if body == nil {
		f.body.WriteString("}\n\n")
		return
	}
	returned := false
	if n := len(body.List); n > 0 {
		_, returned = body.List[n-1].(*ast.ReturnStmt)
	}
	if !returned {
		if f.sig.Results().Len() == 0 {
			if defers.Len() > 0 {
				f.body.WriteString("    " + defers.String() + "\n")
			}
		} else {
			f.body.WriteString(f.fallback())
		}
	}
	f.body.WriteString("}\n\n")
}

// fallback ends a function whose results are all returned earlier.
func (f *function) fallback() string {
	if f.sig.Results().Len() == 0 {
		return ""
	}
	var zeros []string
	for i := range f.sig.Results().Len() {
		zeros = append(zeros, f.t.zero(f.sig.Results().At(i).Type()))
	}
	return "    return " + strings.Join(zeros, ", ") + ";\n"
}

func (f *function) text(doc string) string {
	var b strings.Builder
	if doc = strings.TrimSpace(doc); doc != "" {
		lines := strings.Split(doc, "\n")
		for _, l := range lines[:min(len(lines), 4)] {
			b.WriteString(strings.TrimRight("// "+l, " ") + "\n")
		}
	}
	b.WriteString(f.body.String())
	for _, l := range f.loose {
		b.WriteString(l.text(""))
	}
	return b.String()
}

// local returns the name of a local variable, capturing it when it belongs to an enclosing function.
func (f *function) local(v *types.Var) (string, bool) {
	if n, ok := f.names[v]; ok {
		return n, true
	}
	if f.outer == nil {
		return "", false
	}
	n, ok := f.outer.local(v)
	if !ok {
		return "", false
	}
	typ := "u32"
	if !f.t.boxed[v] && !f.t.backed[v] && !(f.recv == v) {
		typ = f.t.goose(f.t.apply(f.m, v.Type()))
	}
	f.capture(n, typ)
	f.names[v] = n
	return n, true
}

func (f *function) capture(name, typ string) {
	if !f.held[name] {
		f.held[name] = true
		f.captures = append(f.captures, capture{name, typ})
	}
}

// synthetic makes a generated name of an enclosing function visible here.
func (f *function) synthetic(name, typ string, owner *function) {
	if f == owner || f.outer == nil {
		return
	}
	f.outer.synthetic(name, typ, owner)
	f.capture(name, typ)
}

func (f *function) variablePlace(v *types.Var) place {
	typ := f.t.apply(f.m, v.Type())
	n, ok := f.local(v)
	if !ok {
		n = f.t.variable(v)
	}
	if f.t.backed[v] {
		return place{typ: typ, base: n, baseWrite: n, variable: v, addressable: true}
	}
	if f.t.boxed[v] {
		p := f.deref(typ, n)
		p.variable = v
		return p
	}
	return place{typ: typ, read: n, write: n, variable: v, addressable: true}
}

func (f *function) deref(typ types.Type, id string) place {
	at := id
	if f.t.checked {
		at = "not_nil(" + id + ")"
	}
	at = f.t.at(typ, at)
	return place{typ: typ, read: at, write: at, id: id, idWrite: id, root: typ, addressable: true}
}

// at reads or writes an element of an arena. Goose reads the length of an array before it evaluates an index, so an
// index that can add elements goes through a function.
func (t *translator) at(typ types.Type, id string) string {
	if t.small(typ) && impure(id) {
		return "at_in(" + t.arena(typ) + ", " + id + ")"
	}
	return t.arena(typ) + "[" + id + "]"
}

var calls = regexp.MustCompile(`([A-Za-z_][A-Za-z_0-9]*)\(`)

var pure = map[string]bool{
	"elem_at": true, "len_of": true, "cap_of": true, "in_range": true, "array_at": true, "not_nil": true, "at_in": true,
	"same_value": true, "same_text": true, "compare_text": true, "map_find": true, "map_size": true, "hash_value": true, "shift_left": true,
	"shift_right": true, "rem_of": true, "min_of": true, "max_of": true, "slice_part": true, "slice_from": true, "slice_limit": true,
	"words_slice_part": true, "words_slice_from": true, "words_slice_limit": true,
	"text_part": true, "text_from": true, "slice_at": true,
}

// impure says whether an expression can call a function with side effects.
func impure(text string) bool {
	if !strings.Contains(text, "(") {
		return false
	}
	for _, m := range calls.FindAllStringSubmatch(text, -1) {
		if !pure[m[1]] {
			return true
		}
	}
	return false
}

// changes says whether an expression can call a function that writes to variables.
func changes(text string) bool {
	for _, m := range calls.FindAllStringSubmatch(text, -1) {
		if !pure[m[1]] && m[1] != "join_text" && !strings.HasPrefix(m[1], "text_") && m[1] != "slice_of" {
			return true
		}
	}
	return false
}

func (f *function) valuePlace(typ types.Type, value string) place {
	return place{typ: typ, read: value}
}

// load reads a place as a value.
func (f *function) load(p place) string {
	if p.base != "" {
		return f.t.unpack(p.typ, p.base)
	}
	if p.addressable && f.t.needsClone(p.typ) {
		return f.t.clone(p.typ) + "(" + p.read + ")"
	}
	return p.read
}

// address returns a pointer to a place.
func (f *function) address(n ast.Node, p place) string {
	if p.base != "" {
		return f.errorf(n, "address of an array that is also sliced")
	}
	if p.id != "" && (len(p.path) == 0 || !f.t.small(p.typ)) {
		return plus(p.idWrite, p.offset/4, p.index)
	}
	if len(p.path) > 0 && f.t.small(p.typ) {
		last := p.path[len(p.path)-1]
		if last == nil {
			if len(p.path) > 1 && p.path[len(p.path)-2] != nil {
				f.t.back(p.path[len(p.path)-2])
				return "0"
			}
			if len(p.path) == 1 && p.variable != nil {
				f.t.back(p.variable)
				return "0"
			}
			return f.errorf(n, "address of an array element")
		}
		f.t.box(last)
		return "0"
	}
	if p.variable != nil {
		f.t.taken[p.variable] = true
		f.t.box(p.variable)
		return "0"
	}
	if !p.addressable && p.read != "" {
		return f.t.create(p.typ, p.read)
	}
	return f.errorf(n, "address of this expression")
}

// field selects a field of a struct or of a pointer to one.
func (f *function) field(p place, i int) place {
	if ptr, ok := types.Unalias(p.typ).Underlying().(*types.Pointer); ok {
		p = f.deref(ptr.Elem(), f.load(p))
	}
	s := types.Unalias(p.typ).Underlying().(*types.Struct)
	v := s.Field(i)
	name := f.t.fieldName(s, i)
	if f.t.backedField(v) {
		a := v.Type().Underlying().(*types.Array)
		r := place{typ: v.Type(), base: p.read + "." + name, addressable: p.addressable}
		if p.write != "" {
			r.baseWrite = fmt.Sprintf("array_in(%s, %s.%s, %d)", f.t.arena(a.Elem()), p.write, name, a.Len())
		}
		return r
	}
	if f.t.boxedField(v) {
		slot := p.write
		if slot == "" {
			slot = p.read
		}
		r := f.deref(v.Type(), p.read+"."+name)
		r.id = p.read + "." + name
		if !p.addressable {
			r.addressable = false
			return r
		}
		r.idWrite = fmt.Sprintf("box_in(%s, %s.%s, %s)", f.t.arena(v.Type()), slot, name, f.typed(v.Type(), f.t.zero(v.Type())))
		r.write = f.t.at(v.Type(), r.idWrite)
		return r
	}
	r := p
	r.typ = v.Type()
	r.offset += f.t.fieldOffset(p.typ, i)
	r.read = p.read + "." + name
	if p.write != "" {
		r.write = p.write + "." + name
	}
	r.path = append(append([]*types.Var{}, p.path...), v)
	r.suffix = p.suffix + "." + name
	return r
}

// receiver returns the struct a path receiver stands for.
func (f *function) receiver() place {
	n, _ := f.local(f.recv)
	p := f.deref(f.path.root, n)
	p.typ = f.t.apply(f.m, f.recv.Type()).Underlying().(*types.Pointer).Elem()
	p.read += f.path.suffix
	p.write += f.path.suffix
	p.path = f.path.path
	p.suffix = f.path.suffix
	return p
}

func (f *function) isPathReceiver(e ast.Expr) bool {
	id, ok := ast.Unparen(e).(*ast.Ident)
	return ok && f.recv != nil && f.info.Uses[id] == f.recv
}

func (f *function) place(e ast.Expr) place {
	switch x := e.(type) {
	case *ast.ParenExpr:
		return f.place(x.X)
	case *ast.Ident:
		if v, ok := f.info.Uses[x].(*types.Var); ok && !f.isPathReceiver(x) {
			f.leaves(v)
			return f.variablePlace(v)
		}
	case *ast.StarExpr:
		if f.isPathReceiver(x.X) {
			return f.receiver()
		}
		return f.deref(f.typ(x), f.expr(x.X))
	case *ast.SelectorExpr:
		if id, ok := x.X.(*ast.Ident); ok {
			if _, ok := f.info.Uses[id].(*types.PkgName); ok {
				if v, ok := f.info.Uses[x.Sel].(*types.Var); ok {
					return f.variablePlace(v)
				}
				break
			}
		}
		base, obj, index := f.selection(x)
		if v, ok := obj.(*types.Var); ok {
			for _, i := range index {
				base = f.field(base, i)
			}
			base.typ = f.t.apply(f.m, v.Type())
			return base
		}
	case *ast.IndexExpr:
		typ := f.typ(x.X)
		if ptr, ok := types.Unalias(typ).Underlying().(*types.Pointer); ok {
			p := f.deref(ptr.Elem(), f.expr(x.X))
			return f.element(p, f.index(x.Index))
		}
		switch u := types.Unalias(typ).Underlying().(type) {
		case *types.Slice:
			at := "elem_at(" + f.expr(x.X) + ", " + f.index(x.Index) + f.t.step(u.Elem()) + ")"
			p := f.deref(u.Elem(), at)
			p.read = f.t.at(u.Elem(), at)
			p.write = p.read
			return p
		case *types.Array:
			return f.element(f.place(x.X), f.index(x.Index))
		}
	}
	return f.valuePlace(f.typ(e), f.value(e))
}

func (f *function) element(p place, index string) place {
	a := types.Unalias(p.typ).Underlying().(*types.Array)
	if p.base != "" {
		n := strconv.FormatInt(a.Len(), 10)
		r := f.deref(a.Elem(), "array_at("+p.base+", "+index+", "+n+")")
		r.idWrite = "array_at(" + p.baseWrite + ", " + index + ", " + n + ")"
		w := f.deref(a.Elem(), r.idWrite)
		r.write = w.write
		return r
	}
	r := p
	if n := f.t.byteSize(f.t.goose(a.Elem())); n%4 == 0 {
		at := "in_range(" + index + ", " + strconv.FormatInt(a.Len(), 10) + ")"
		if index != "" && strings.Trim(index, "0123456789") == "" {
			at = index
		}
		r.index += " + (" + at + " as! u32) * " + strconv.Itoa(n/4)
	}
	r.typ = a.Elem()
	r.read = p.read + "[" + index + "]"
	if p.write != "" {
		r.write = p.write + "[" + index + "]"
	}
	r.path = append(append([]*types.Var{}, p.path...), nil)
	r.suffix = ""
	if p.variable != nil && len(p.path) == 0 {
		r.variable = p.variable
	}
	return r
}

// index translates an index or a length as i64.
func (f *function) index(e ast.Expr) string { return f.integer(e) }

func (f *function) integer(e ast.Expr) string {
	s := f.expr(e)
	if tv := f.info.Types[e]; tv.Value != nil {
		return s
	}
	switch f.t.goose(f.typ(e)) {
	case "i64":
		return s
	case "u64":
		return "(" + s + " as! i64)"
	}
	return "(" + s + " as i64)"
}

// selection resolves a selector against the substituted type of its operand.
func (f *function) selection(x *ast.SelectorExpr) (place, types.Object, []int) {
	var base place
	if f.isPathReceiver(x.X) {
		base = f.receiver()
	} else if tv := f.info.Types[x.X]; tv.IsType() {
		base = place{typ: f.typ(x.X)}
	} else {
		base = f.place(x.X)
		base.typ = f.typ(x.X)
	}
	obj, index := f.t.lookup(base.typ, f.pkg, x.Sel.Name)
	if obj == nil {
		if ptr, ok := types.Unalias(base.typ).Underlying().(*types.Pointer); ok {
			obj, index = f.t.lookup(ptr.Elem(), f.pkg, x.Sel.Name)
		}
	}
	if obj == nil {
		f.errorf(x, "no field or method %s in %s", x.Sel.Name, base.typ)
	}
	return base, obj, index
}

// typed gives an integer literal the exact type that a generic function needs.
func (f *function) typed(typ types.Type, value string) string {
	g := f.t.goose(typ)
	switch g {
	case "i64", "bool", "Str", "f64", "Slice", "Iface", "Func":
		return value
	}
	if value != "" && (value[0] >= '0' && value[0] <= '9' || strings.HasPrefix(value, "(-")) && !strings.ContainsAny(value, " ") {
		return "(" + value + " as " + g + ")"
	}
	return value
}

func (t *translator) constantText(typ types.Type, v constant.Value) string {
	g := t.goose(typ)
	switch g {
	case "bool":
		return strconv.FormatBool(constant.BoolVal(v))
	case "Str":
		return t.literal(constant.StringVal(v))
	case "f64", "f32":
		x, _ := constant.Float64Val(constant.ToFloat(v))
		s := strconv.FormatFloat(x, 'g', -1, 64)
		if !strings.ContainsAny(s, ".e") {
			s += ".0"
		}
		if x < 0 {
			return "(" + s + ")"
		}
		return s
	}
	i := constant.ToInt(v)
	s := i.ExactString()
	if constant.Sign(i) < 0 {
		return "(" + s + ")"
	}
	return s
}

// convert translates an expression assigned to a variable of the target type.
func (f *function) convert(e ast.Expr, target types.Type) string {
	tv := f.info.Types[e]
	if tv.IsNil() {
		return f.t.zero(target)
	}
	from := f.typ(e)
	if tv.Value != nil {
		if f.t.isIface(target) {
			if f.t.isIface(from) {
				from = types.Default(f.info.TypeOf(e))
			}
			from = types.Default(from)
			return f.t.toIface(from, f.typed(from, f.constant(e, from, tv.Value)))
		}
		return f.constant(e, target, tv.Value)
	}
	if lit, ok := ast.Unparen(e).(*ast.CompositeLit); ok && !f.t.isIface(target) {
		return f.composite(lit, target)
	}
	value := f.expr(e)
	if f.t.isIface(target) && !f.t.isIface(from) {
		return f.t.toIface(types.Default(from), value)
	}
	return value
}

// constant writes a constant, by name when the source names one.
func (f *function) constant(e ast.Expr, typ types.Type, v constant.Value) string {
	var id *ast.Ident
	switch x := ast.Unparen(e).(type) {
	case *ast.Ident:
		id = x
	case *ast.SelectorExpr:
		id = x.Sel
	}
	if id != nil {
		if c, ok := f.info.Uses[id].(*types.Const); ok && c.Pkg() != nil && c.Parent() == c.Pkg().Scope() {
			if g := f.t.goose(typ); g != "Str" && types.Identical(c.Type(), typ) {
				return f.t.constant(c)
			}
		}
	}
	return f.t.constantText(typ, v)
}

// expr translates an expression as a value of its own type.
func (f *function) expr(e ast.Expr) string {
	tv := f.info.Types[e]
	if tv.Value != nil {
		return f.constant(e, f.typ(e), tv.Value)
	}
	switch x := e.(type) {
	case *ast.ParenExpr:
		return f.expr(x.X)
	case *ast.Ident:
		if f.isPathReceiver(x) {
			if !f.t.unpathable[f.recvFn] {
				f.t.unpathable[f.recvFn] = true
				f.t.dirty = true
			}
			return "0"
		}
		if v, ok := f.info.Uses[x].(*types.Var); ok {
			if to := f.directs[x]; to != nil {
				from := f.knownVar(v)
				to.key, to.name, to.call = from.key, from.name, from.call
				return f.load(f.variablePlace(v))
			}
			return f.load(f.place(x))
		}
	case *ast.StarExpr, *ast.IndexExpr:
		if ix, ok := x.(*ast.IndexExpr); ok {
			typ := f.typ(ix.X)
			if typ == nil || signatureOf(typ) != nil || types.Identical(typ, types.Typ[types.Invalid]) {
				break
			}
			switch types.Unalias(typ).Underlying().(type) {
			case *types.Map, *types.Basic:
				return f.value(e)
			}
		}
		return f.load(f.place(e))
	case *ast.SelectorExpr:
		if id, ok := x.X.(*ast.Ident); ok {
			if _, ok := f.info.Uses[id].(*types.PkgName); ok {
				if _, ok := f.info.Uses[x.Sel].(*types.Var); ok {
					return f.load(f.place(e))
				}
				break
			}
		}
		if s := f.info.Selections[x]; s != nil && s.Kind() == types.FieldVal {
			return f.load(f.place(e))
		}
	}
	return f.value(e)
}

// value translates an expression that is not a storage location.
func (f *function) value(e ast.Expr) string {
	if tv := f.info.Types[e]; tv.Value != nil {
		return f.constant(e, f.typ(e), tv.Value)
	}
	switch x := e.(type) {
	case *ast.ParenExpr:
		return f.value(x.X)
	case *ast.Ident:
		if _, ok := f.info.Uses[x].(*types.Nil); ok {
			return "0"
		}
		if fn, ok := f.info.Uses[x].(*types.Func); ok {
			return f.functionValue(x, fn, f.typeArgs(x), f.typ(x))
		}
	case *ast.IndexListExpr:
		return f.instantiated(x, x.X)
	case *ast.IndexExpr:
		typ := f.typ(x.X)
		if signatureOf(typ) != nil {
			return f.instantiated(x, x.X)
		}
		switch u := types.Unalias(typ).Underlying().(type) {
		case *types.Map:
			m := f.t.entries(u)
			head, key := f.expr(x.X), f.key(x.Index, u)
			v := place{typ: u.Elem(), read: fmt.Sprintf("%s[map_find(%s, %s, %s)].v", m, m, head, key), addressable: true}
			return f.load(v)
		case *types.Basic:
			return "HEAP[elem_at(" + f.expr(x.X) + ", " + f.index(x.Index) + ")]"
		}
	case *ast.SelectorExpr:
		if fn, ok := f.info.Uses[x.Sel].(*types.Func); ok {
			if id, ok := x.X.(*ast.Ident); ok {
				if _, ok := f.info.Uses[id].(*types.PkgName); ok {
					return f.functionValue(x, fn, f.typeArgs(x.Sel), f.typ(x))
				}
			}
			if f.info.Types[x.X].IsType() {
				return f.methodExpression(x)
			}
			return f.methodValue(x)
		}
	case *ast.BasicLit:
		return f.t.constantText(f.typ(e), f.info.Types[e].Value)
	case *ast.FuncLit:
		return f.literal(x)
	case *ast.CompositeLit:
		return f.composite(x, f.typ(x))
	case *ast.CallExpr:
		return f.call(x)
	case *ast.BinaryExpr:
		return f.binary(x)
	case *ast.UnaryExpr:
		return f.unary(x)
	case *ast.SliceExpr:
		return f.slice(x)
	case *ast.TypeAssertExpr:
		typ := f.typ(x.Type)
		n := f.temp("x")
		ok := f.hasType(n, typ)
		result := n
		if !f.t.isIface(typ) {
			result = f.t.fromIface(typ, n)
		}
		return fmt.Sprintf("({ let %s = %s; if !(%s) { abort(\"interface conversion\"); } %s })", n, f.expr(x.X), ok, result)
	}
	return f.errorf(e, "expression %T", e)
}

// hasType tests the dynamic type of an interface held in a Goose variable.
func (f *function) hasType(name string, typ types.Type) string {
	if f.t.isIface(typ) {
		if types.Unalias(typ).Underlying().(*types.Interface).NumMethods() == 0 {
			return name + ".tag != 0"
		}
		return f.t.implements(typ) + "(" + name + ".tag)"
	}
	return name + ".tag == " + f.t.tag(typ)
}

func (f *function) key(e ast.Expr, m *types.Map) string { return f.typedExpr(e, m.Key()) }

func (f *function) typedExpr(e ast.Expr, typ types.Type) string {
	return f.typed(typ, f.convert(e, typ))
}

func (f *function) typeArgs(id *ast.Ident) []types.Type {
	inst, ok := f.info.Instances[id]
	if !ok {
		return nil
	}
	list := make([]types.Type, inst.TypeArgs.Len())
	for i := range list {
		list[i] = f.t.apply(f.m, inst.TypeArgs.At(i))
	}
	return list
}

func (f *function) instantiated(e ast.Expr, fun ast.Expr) string {
	var id *ast.Ident
	switch x := ast.Unparen(fun).(type) {
	case *ast.Ident:
		id = x
	case *ast.SelectorExpr:
		id = x.Sel
	}
	if fn, ok := f.info.Uses[id].(*types.Func); ok {
		return f.functionValue(e, fn, f.typeArgs(id), f.typ(e))
	}
	return f.errorf(e, "instantiation")
}

func (f *function) functionValue(e ast.Node, fn *types.Func, args []types.Type, typ types.Type) string {
	s := signatureOf(typ)
	if native := intrinsics[fn.Origin().FullName()]; native != nil {
		tag := f.register(e, s, fn.FullName(), fn.FullName(), func(g *function, env string, a []string) string { return native(g, nil, a, args) })
		return fmt.Sprintf("Func { tag: %d }", tag)
	}
	name := f.t.want(fn.Origin(), args, nil)
	tag := f.register(e, s, name, name, func(g *function, env string, a []string) string {
		return g.callee(name) + "(" + strings.Join(a, ", ") + ")"
	})
	return fmt.Sprintf("Func { tag: %d } /*%s*/", tag, name)
}

func (f *function) methodExpression(x *ast.SelectorExpr) string {
	recv := f.typ(x.X)
	s := signatureOf(f.typ(x))
	key := "expr " + f.t.typeKey(recv) + "." + x.Sel.Name
	pkg, name := f.pkg, x.Sel.Name
	targs := f.typeArgs(x.Sel)
	tag := f.register(x, s, key, f.t.shortName(recv)+"_"+name, func(g *function, env string, a []string) string {
		return g.callMethod(targs, g.valuePlace(recv, a[0]), pkg, name, a[1:])
	})
	return fmt.Sprintf("Func { tag: %d } /*%s.%s*/", tag, f.t.shortName(recv), name)
}

func (f *function) methodValue(x *ast.SelectorExpr) string {
	base, obj, index := f.selection(x)
	m := obj.(*types.Func)
	if f.isPathReceiver(x.X) {
		return f.expr(x.X)
	}
	recv := base.typ
	value := ""
	_, wantsPtr := types.Unalias(m.Signature().Recv().Type()).(*types.Pointer)
	if ptr, ok := types.Unalias(recv).Underlying().(*types.Pointer); ok && !wantsPtr && len(index) == 1 {
		// The receiver is copied when the method value is made.
		recv = ptr.Elem()
		value = f.load(f.deref(recv, f.load(base)))
	} else if ok || f.t.isIface(recv) {
		value = f.load(base)
	} else if _, ptr := types.Unalias(m.Signature().Recv().Type()).(*types.Pointer); ptr && len(index) == 1 {
		value = f.address(x, base)
		recv = types.NewPointer(recv)
	} else {
		value = f.load(base)
	}
	key := "bound " + f.t.typeKey(recv) + "." + x.Sel.Name
	pkg, name := f.pkg, x.Sel.Name
	targs := f.typeArgs(x.Sel)
	env := value
	read := func(env string) string { return env }
	if f.t.goose(recv) != "u32" {
		a := f.t.arena(recv)
		env = f.t.create(recv, f.typed(recv, value))
		read = func(env string) string { return a + "[" + env + "]" }
	}
	tag := f.register(x, signatureOf(f.typ(x)), key, key, func(g *function, env string, a []string) string {
		return g.callMethod(targs, g.valuePlace(recv, read(env)), pkg, name, a)
	})
	return fmt.Sprintf("Func { tag: %d, env: %s } /*%s.%s*/", tag, env, f.t.shortName(recv), name)
}

// literal translates a function literal as a separate function and builds its environment.
func (f *function) literal(x *ast.FuncLit) string {
	sig := signatureOf(f.typ(x))
	g := f.nested(sig)
	if v := f.holder; v != nil {
		// The body can call itself through the variable.
		f.holder = nil
		name := g.name
		f.known[v] = &knownFunc{key: "literal " + name, name: name, call: func(h *function, env string, a []string) string {
			return h.callee(name) + "(" + strings.Join(append([]string{env}, a...), ", ") + ")"
		}}
	}
	var list []string
	raw := f.info.TypeOf(x).(*types.Signature)
	for i := range raw.Params().Len() {
		list = append(list, g.parameter(raw.Params().At(i), fmt.Sprintf("unused%d", i+1)))
	}
	g.results(raw)
	g.block(x.Body.List)
	return f.closure(x, g, list, x.Body)
}

func (f *function) nested(sig *types.Signature) *function {
	root := f
	for root.outer != nil {
		root = root.outer
	}
	*root.lits++
	g := f.t.newFunction(root.name+"_fn"+strconv.Itoa(*root.lits), f.pkg, f.m, sig)
	g.outer = f
	g.recv, g.recvFn, g.path = f.recv, f.recvFn, f.path
	return g
}

func (f *function) closure(node ast.Node, g *function, params []string, body *ast.BlockStmt) string {
	f.t.unique(g.name, "literal "+g.name)
	text := g.body.String()
	g.body.Reset()
	env := "0"
	if len(g.captures) == 1 && g.captures[0].typ == "u32" {
		c := g.captures[0]
		text = fmt.Sprintf("    let %s = env_0;\n", c.name) + text
		env = c.name
	} else if len(g.captures) > 0 {
		name := "Env_" + g.name
		var fields, values []string
		var open strings.Builder
		for _, c := range g.captures {
			fields = append(fields, c.name+": "+c.typ+" = "+zeroOf(c.typ, f.t))
			values = append(values, c.name+": "+c.name)
			fmt.Fprintf(&open, "    let %s = %s[env_0].%s;\n", c.name, name+heapSuffix, c.name)
		}
		f.t.structs[name] = &structDef{name: name, fields: fields}
		f.t.structOrder = append(f.t.structOrder, f.t.structs[name])
		a := f.t.arenaOf(name, name+" {}")
		text = open.String() + text
		env = "new_in(" + a + ", " + name + " { " + strings.Join(values, ", ") + " })"
	}
	g.body.WriteString(text)
	g.finish(strings.Join(append([]string{"env_0: u32"}, params...), ", "), body)
	root := f
	for root.outer != nil {
		root = root.outer
	}
	root.loose = append(root.loose, g)
	name := g.name
	tag := f.register(node, g.sig, "literal "+name, name, func(h *function, env string, a []string) string {
		return h.callee(name) + "(" + strings.Join(append([]string{env}, a...), ", ") + ")"
	})
	return fmt.Sprintf("Func { tag: %d, env: %s } /*%s*/", tag, env, name)
}

func zeroOf(g string, t *translator) string {
	switch g {
	case "bool":
		return "false"
	case "f64", "f32":
		return "0.0"
	}
	if g[0] == 'i' || g[0] == 'u' {
		if i := strings.IndexByte(g, '['); i > 0 {
			return "[0; " + strings.TrimSuffix(g[i+1:], "]") + "]"
		}
		return "0"
	}
	if i := strings.LastIndexByte(g, '['); i > 0 {
		return "[" + zeroOf(g[:i], t) + "; " + strings.TrimSuffix(g[i+1:], "]") + "]"
	}
	return g + " {}"
}

func (f *function) composite(x *ast.CompositeLit, typ types.Type) string {
	if ptr, ok := types.Unalias(typ).Underlying().(*types.Pointer); ok {
		return f.compositePointer(x, ptr.Elem())
	}
	switch u := types.Unalias(typ).Underlying().(type) {
	case *types.Struct:
		parts, ordered, effects := f.parts(x, typ)
		if len(parts) == 0 {
			return f.t.goose(typ) + " {}"
		}
		// Goose wants fields in the order of the declaration, but Go evaluates them as written.
		var early strings.Builder
		if !ordered {
			for i, p := range parts {
				if effects > 1 && impure(p.value) {
					n := f.temp("v")
					fmt.Fprintf(&early, "let %s: %s = %s; ", n, p.typ, p.value)
					parts[i].value = n
				}
			}
			slices.SortFunc(parts, func(a, b part) int { return slices.Compare(a.path, b.path) })
		}
		text := f.structLiteral(x, typ, parts)
		if early.Len() > 0 {
			return "({ " + early.String() + text + " })"
		}
		return text
	case *types.Array:
		return "[" + strings.Join(f.elements(x, u.Elem(), int(u.Len())), ", ") + "]"
	case *types.Slice:
		if len(x.Elts) == 0 {
			return "Slice { p: 1 }"
		}
		return "slice_of(" + f.t.arena(u.Elem()) + ", [" + strings.Join(f.elements(x, u.Elem(), -1), ", ") + "])"
	case *types.Map:
		m, n := f.t.entries(u), f.temp("m")
		var b strings.Builder
		fmt.Fprintf(&b, "({ let %s = map_new(%d); ", n, len(x.Elts))
		for _, e := range x.Elts {
			kv := e.(*ast.KeyValueExpr)
			fmt.Fprintf(&b, "map_put(%s, %s, %s, %s); ", m, n, f.typedExpr(kv.Key, u.Key()), f.typedExpr(kv.Value, u.Elem()))
		}
		return b.String() + n + " })"
	}
	return f.errorf(x, "composite literal of %s", typ)
}

// part is the value a struct literal gives to a field, which can belong to an embedded struct.
type part struct {
	path  []int
	value string
	typ   string
}

// parts translates the values of a struct literal. It says whether they follow the order of the declaration, and how
// many of them can have side effects.
func (f *function) parts(x *ast.CompositeLit, typ types.Type) (parts []part, ordered bool, effects int) {
	ordered = true
	for i, e := range x.Elts {
		path, value := []int{i}, e
		if kv, ok := e.(*ast.KeyValueExpr); ok {
			value = kv.Value
			_, path = f.t.lookup(typ, f.pkg, kv.Key.(*ast.Ident).Name)
		}
		field := typ
		for _, at := range path {
			field = types.Unalias(field).Underlying().(*types.Struct).Field(at).Type()
		}
		s := f.convert(value, field)
		if len(parts) > 0 && slices.Compare(parts[len(parts)-1].path, path) > 0 {
			ordered = false
		}
		if impure(s) {
			effects++
		}
		parts = append(parts, part{path, s, f.t.goose(field)})
	}
	return parts, ordered, effects
}

func (f *function) compositePointer(x *ast.CompositeLit, typ types.Type) string {
	return f.t.create(typ, f.composite(x, typ))
}

func (f *function) structLiteral(x ast.Node, typ types.Type, parts []part) string {
	u := types.Unalias(typ).Underlying().(*types.Struct)
	var fields []string
	for i := 0; i < len(parts); {
		at := parts[i].path[0]
		s := parts[i].value
		v := u.Field(at)
		if f.t.goose(v.Type()) == "Unit" {
			i++
			continue
		}
		if len(parts[i].path) > 1 {
			var inner []part
			for ; i < len(parts) && parts[i].path[0] == at; i++ {
				inner = append(inner, part{parts[i].path[1:], parts[i].value, parts[i].typ})
			}
			s = f.structLiteral(x, v.Type(), inner)
		} else {
			i++
		}
		if f.t.backedField(v) {
			s = "slice_of(" + f.t.arena(v.Type().Underlying().(*types.Array).Elem()) + ", " + s + ").p"
		} else if f.t.boxedField(v) {
			s = f.t.create(v.Type(), f.typed(v.Type(), s))
		}
		fields = append(fields, f.t.fieldName(u, at)+": "+s)
	}
	return f.t.goose(typ) + " { " + strings.Join(fields, ", ") + " }"
}

// elements lists array or slice elements in order, filling gaps with zero values.
func (f *function) elements(x *ast.CompositeLit, elem types.Type, size int) []string {
	at := 0
	var list []string
	for _, e := range x.Elts {
		if kv, ok := e.(*ast.KeyValueExpr); ok {
			n, _ := constant.Int64Val(constant.ToInt(f.info.Types[kv.Key].Value))
			at, e = int(n), kv.Value
		}
		for len(list) <= at {
			list = append(list, f.typed(elem, f.t.zero(elem)))
		}
		list[at] = f.typedExpr(e, elem)
		at++
	}
	for len(list) < size {
		list = append(list, f.typed(elem, f.t.zero(elem)))
	}
	return list
}

func (f *function) unary(x *ast.UnaryExpr) string {
	switch x.Op {
	case token.NOT:
		return "!(" + f.expr(x.X) + ")"
	case token.SUB:
		if f.t.goose(f.typ(x))[0] == 'u' {
			return "(0 - " + f.expr(x.X) + ")"
		}
		return "(-(" + f.expr(x.X) + "))"
	case token.ADD:
		return f.expr(x.X)
	case token.XOR:
		return "(~(" + f.expr(x.X) + "))"
	case token.AND:
		if lit, ok := ast.Unparen(x.X).(*ast.CompositeLit); ok {
			typ := f.typ(lit)
			return f.compositePointer(lit, typ)
		}
		return f.address(x, f.place(x.X))
	}
	return f.errorf(x, "operator %s", x.Op)
}

func (f *function) binary(x *ast.BinaryExpr) string {
	switch x.Op {
	case token.LAND:
		return "(" + f.expr(x.X) + " && " + f.expr(x.Y) + ")"
	case token.LOR:
		return "(" + f.expr(x.X) + " || " + f.expr(x.Y) + ")"
	case token.EQL, token.NEQ:
		if v := f.variableOf(x.X); v != nil && f.info.Types[x.Y].IsNil() {
			if k := f.knownVar(v); k != nil && k.param {
				return strconv.FormatBool(x.Op == token.NEQ)
			}
		}
		s := f.equals(x)
		if !strings.Contains(s, "\x03") {
			if x.Op == token.NEQ {
				return "!" + s
			}
			return s
		}
		return "(" + strings.Replace(s, "\x03", x.Op.String(), 1) + ")"
	case token.SHL, token.SHR:
		return f.shift(x.Op, f.typ(x), f.convert(x.X, f.typ(x)), x.Y)
	}
	typ := f.typ(x.X)
	if f.info.Types[x.X].Value != nil {
		typ = f.typ(x.Y)
	}
	a, b := f.convert(x.X, typ), f.convert(x.Y, typ)
	if strings.Contains(a, "[") && !impure(a) && changes(b) {
		// Go calls functions on the right before it reads variables on the left.
		n := f.temp("v")
		return "({ let " + n + ": " + f.t.goose(typ) + " = " + b + "; " + f.arithmetic(x, x.Op, typ, a, n) + " })"
	}
	return f.arithmetic(x, x.Op, typ, a, b)
}

func (f *function) arithmetic(n ast.Node, op token.Token, typ types.Type, a, b string) string {
	basic, _ := types.Unalias(typ).Underlying().(*types.Basic)
	if basic == nil {
		return f.errorf(n, "arithmetic on %s", typ)
	}
	if basic.Info()&types.IsString != 0 {
		if op == token.ADD {
			return "join_text(" + a + ", " + b + ")"
		}
		return "(compare_text(" + a + ", " + b + ") " + op.String() + " 0)"
	}
	switch op {
	case token.REM:
		if basic.Info()&types.IsUnsigned == 0 {
			return "rem_of(" + f.typed(typ, a) + ", " + f.typed(typ, b) + ")"
		}
	case token.AND_NOT:
		return "(" + a + " & ~(" + f.typed(typ, b) + "))"
	}
	return "(" + a + " " + op.String() + " " + b + ")"
}

func (f *function) shiftInRange(count ast.Expr, width int) bool {
	for {
		switch e := count.(type) {
		case *ast.ParenExpr:
			count = e.X
			continue
		case *ast.CallExpr:
			if len(e.Args) == 1 {
				if basic, ok := types.Unalias(f.typ(e)).Underlying().(*types.Basic); ok && basic.Info()&types.IsUnsigned != 0 {
					if f.info.Types[e.Fun].IsType() {
						count = e.Args[0]
						continue
					}
				}
			}
		case *ast.BinaryExpr:
			if e.Op == token.AND {
				for _, side := range [2]ast.Expr{e.X, e.Y} {
					if tv := f.info.Types[side]; tv.Value != nil {
						if n, ok := constant.Int64Val(constant.ToInt(tv.Value)); ok && n >= 0 && n < int64(width) {
							return true
						}
					}
				}
			} else if e.Op == token.SHR {
				if basic, ok := types.Unalias(f.typ(e.X)).Underlying().(*types.Basic); ok && basic.Info()&types.IsUnsigned != 0 {
					if tv := f.info.Types[e.Y]; tv.Value != nil {
						if k, ok := constant.Int64Val(constant.ToInt(tv.Value)); ok && k > 0 {
							bw := 0
							switch basic.Kind() {
							case types.Uint8:
								bw = 8
							case types.Uint16:
								bw = 16
							case types.Uint32:
								bw = 32
							case types.Uint64, types.Uint, types.Uintptr:
								bw = 64
							}
							if rem := bw - int(k); rem >= 0 && rem < 63 && (int64(1)<<rem) <= int64(width) {
								return true
							}
						}
					}
				}
			}
		}
		return false
	}
}

func (f *function) shift(op token.Token, typ types.Type, a string, count ast.Expr) string {
	g := f.t.goose(typ)
	width, _ := strconv.Atoi(g[1:])
	if tv := f.info.Types[count]; tv.Value != nil {
		if n, ok := constant.Int64Val(constant.ToInt(tv.Value)); ok && n < int64(width) {
			return fmt.Sprintf("(%s %s %d)", f.typed(typ, a), op, n)
		}
	}
	if f.shiftInRange(count, width) {
		return fmt.Sprintf("(%s %s ((%s) as! i64))", f.typed(typ, a), op, f.expr(count))
	}
	name := "shift_left"
	if op == token.SHR {
		name = "shift_right"
	}
	return fmt.Sprintf("%s(%s, (%s) as! u64, %d)", name, f.typed(typ, a), f.expr(count), width)
}

// equals compares two operands. The byte 3 stands for the operator when a plain comparison is enough.
func (f *function) equals(x *ast.BinaryExpr) string {
	a, b := x.X, x.Y
	if f.info.Types[a].IsNil() {
		a, b = b, a
	}
	if f.info.Types[b].IsNil() {
		if f.isPathReceiver(a) {
			return "false"
		}
		v := f.expr(a)
		switch f.t.goose(f.typ(a)) {
		case "Slice":
			return "(" + v + ").p \x03 0"
		case "Iface", "Func":
			return "(" + v + ").tag \x03 0"
		}
		return v + " \x03 0"
	}
	ta, tb := f.typ(a), f.typ(b)
	if f.info.Types[a].Value != nil {
		ta = tb
	}
	typ := ta
	if f.t.isIface(tb) {
		typ = tb
	}
	va, vb := f.convert(a, typ), f.convert(b, typ)
	if f.t.goose(typ) == "Str" {
		if vb == "Str {}" {
			return "(" + va + ").n \x03 0"
		}
		if va == "Str {}" {
			return "(" + vb + ").n \x03 0"
		}
	}
	if f.t.plainEqual(typ) {
		return va + " \x03 " + vb
	}
	return f.t.equal(typ, va, vb)
}

func (f *function) slice(x *ast.SliceExpr) string {
	typ := f.typ(x.X)
	lo, hi := "0", ""
	if x.Low != nil {
		lo = f.index(x.Low)
	}
	if x.High != nil {
		hi = f.index(x.High)
	}
	var base string
	if ptr, ok := types.Unalias(typ).Underlying().(*types.Pointer); ok {
		return f.errorf(x, "slice of a pointer to %s", ptr.Elem())
	}
	switch u := types.Unalias(typ).Underlying().(type) {
	case *types.Basic:
		if hi == "" {
			return "text_from(" + f.expr(x.X) + ", " + lo + ")"
		}
		return "text_part(" + f.expr(x.X) + ", " + lo + ", " + hi + ")"
	case *types.Slice:
		base = f.expr(x.X)
	case *types.Array:
		p := f.place(x.X)
		if p.base == "" && f.t.inPlace(u) {
			p.base = f.address(x, p)
			p.baseWrite = p.base
		}
		if p.base == "" {
			switch {
			case len(p.path) > 0 && p.path[len(p.path)-1] != nil && !f.t.boxedField(p.path[len(p.path)-1]):
				f.t.back(p.path[len(p.path)-1])
			case p.variable != nil && len(p.path) == 0 && !f.t.taken[p.variable]:
				f.t.back(p.variable)
			default:
				return f.errorf(x, "slice of an array that is not a variable or a field")
			}
			return "Slice {}"
		}
		base = fmt.Sprintf("Slice { p: %s, n: %d, c: %d }", p.baseWrite, u.Len(), u.Len())
		if x.Low == nil && x.High == nil {
			return base
		}
	}
	words, step := "", ""
	switch u := types.Unalias(typ).Underlying().(type) {
	case *types.Slice:
		step = f.t.step(u.Elem())
	case *types.Array:
		step = f.t.step(u.Elem())
	}
	if step != "" {
		words = "words_"
	}
	if x.Max != nil {
		return fmt.Sprintf("%sslice_limit(%s, %s, %s, %s%s)", words, base, lo, hi, f.index(x.Max), step)
	}
	if hi == "" {
		return words + "slice_from(" + base + ", " + lo + step + ")"
	}
	return words + "slice_part(" + base + ", " + lo + ", " + hi + step + ")"
}
