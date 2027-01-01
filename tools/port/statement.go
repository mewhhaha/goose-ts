package main

import (
	"fmt"
	"go/ast"
	"go/constant"
	"go/token"
	"go/types"
	"strconv"
	"strings"
)

func (f *function) block(list []ast.Stmt) {
	if start, end := jump(list); end > 0 {
		// A jump forward leaves a loop that runs once.
		f.block(list[:start])
		done := f.enter(&frame{label: gotoLabel(list[end].(*ast.LabeledStmt).Label.Name), goose: true, jump: true})
		f.line("loop {")
		f.nest(list[start:end])
		if !ends(list[start:end]) {
			f.line("    break;")
		}
		f.line("}")
		done()
		f.block(list[end:])
		return
	}
	for _, s := range list {
		f.statement(s, "")
	}
}

func gotoLabel(name string) string { return "goto " + name }

// jump finds the last label in a block that an earlier statement of the block jumps to.
func jump(list []ast.Stmt) (start, end int) {
	first := func(name string) int {
		for i, s := range list {
			found := false
			ast.Inspect(s, func(n ast.Node) bool {
				if b, ok := n.(*ast.BranchStmt); ok && b.Tok == token.GOTO && b.Label.Name == name {
					found = true
				}
				return !found
			})
			if found {
				return i
			}
		}
		return len(list)
	}
	for i := len(list) - 1; i > 0; i-- {
		l, ok := list[i].(*ast.LabeledStmt)
		if !ok {
			continue
		}
		at := first(l.Label.Name)
		switch {
		case at >= i:
		case end == 0:
			start, end = at, i
		case i > start && at < start:
			start = at
		}
	}
	return start, end
}

func (f *function) nest(list []ast.Stmt) {
	f.depth++
	f.block(list)
	f.depth--
}

func (f *function) statement(s ast.Stmt, label string) {
	switch s := s.(type) {
	case nil, *ast.EmptyStmt:
	case *ast.BlockStmt:
		f.line("{")
		f.nest(s.List)
		f.line("}")
	case *ast.ExprStmt:
		if call, ok := ast.Unparen(s.X).(*ast.CallExpr); ok {
			text := f.call(call)
			if sig := signatureOf(f.typ(call.Fun)); strings.HasPrefix(text, "({") && sig != nil && sig.Results().Len() == 1 {
				// Goose takes a block at the end of a branch for the value of the branch.
				text = "let _ = " + text
			}
			f.line("%s;", text)
			return
		}
		f.line("%s;", f.expr(s.X))
	case *ast.AssignStmt:
		f.assign(s)
	case *ast.IncDecStmt:
		op := token.ADD_ASSIGN
		if s.Tok == token.DEC {
			op = token.SUB_ASSIGN
		}
		f.update(s, s.X, op, "1", nil)
	case *ast.DeclStmt:
		f.declaration(s.Decl.(*ast.GenDecl))
	case *ast.ReturnStmt:
		f.returnStatement(s)
	case *ast.IfStmt:
		f.ifStatement(s, "")
	case *ast.ForStmt:
		f.forStatement(s, label)
	case *ast.RangeStmt:
		f.rangeStatement(s, label)
	case *ast.SwitchStmt:
		f.switchStatement(s, label)
	case *ast.TypeSwitchStmt:
		f.typeSwitch(s, label)
	case *ast.LabeledStmt:
		f.statement(s.Stmt, s.Label.Name)
	case *ast.BranchStmt:
		f.branch(s)
	case *ast.DeferStmt:
		f.deferStatement(s)
	default:
		f.errorf(s, "statement %T", s)
	}
}

func (f *function) declaration(d *ast.GenDecl) {
	if d.Tok != token.VAR {
		return
	}
	for _, spec := range d.Specs {
		spec := spec.(*ast.ValueSpec)
		if len(spec.Values) == 1 && len(spec.Names) > 1 {
			values := f.multiple(spec.Values[0])
			for i, id := range spec.Names {
				if v, ok := f.info.Defs[id].(*types.Var); ok && id.Name != "_" {
					f.declare(v, values[i].as(f, f.t.apply(f.m, v.Type())))
				}
			}
			continue
		}
		var values []string
		for i, id := range spec.Names {
			v, _ := f.info.Defs[id].(*types.Var)
			value := ""
			if i < len(spec.Values) {
				value = f.convert(spec.Values[i], f.t.apply(f.m, v.Type()))
				if len(spec.Values) > 1 {
					n := f.temp("v")
					f.line("let %s: %s = %s;", n, f.t.goose(f.t.apply(f.m, v.Type())), value)
					value = n
				}
			}
			values = append(values, value)
		}
		for i, id := range spec.Names {
			v, _ := f.info.Defs[id].(*types.Var)
			if id.Name == "_" {
				if values[i] != "" {
					f.line("let _ = %s;", values[i])
				}
				continue
			}
			f.declare(v, values[i])
		}
	}
}

// result is one value of an expression that produces several.
type result struct {
	typ  types.Type
	text string
}

func (r result) as(f *function, target types.Type) string {
	if f.t.isIface(target) && !f.t.isIface(r.typ) {
		return f.t.toIface(types.Default(r.typ), r.text)
	}
	return r.text
}

// multiple evaluates an expression with several values into temporaries.
func (f *function) multiple(e ast.Expr) []result {
	e = ast.Unparen(e)
	boolean := types.Typ[types.Bool]
	switch x := e.(type) {
	case *ast.IndexExpr:
		if u, ok := types.Unalias(f.typ(x.X)).Underlying().(*types.Map); ok {
			m, n := f.t.entries(u), f.temp("i")
			f.line("let %s = map_find(%s, %s, %s);", n, m, f.expr(x.X), f.key(x.Index, u))
			v := place{typ: u.Elem(), read: m + "[" + n + "].v", addressable: true}
			return []result{{u.Elem(), f.load(v)}, {boolean, "(" + n + " != 0)"}}
		}
	case *ast.TypeAssertExpr:
		typ, n := f.typ(x.Type), f.temp("x")
		f.line("let %s = %s;", n, f.expr(x.X))
		ok := f.hasType(n, typ)
		if f.t.isIface(typ) {
			return []result{{typ, "if " + ok + " { " + n + " } else { Iface {} }"}, {boolean, "(" + ok + ")"}}
		}
		return []result{{typ, "if " + ok + " { " + f.t.fromIface(typ, n) + " } else { " + f.typed(typ, f.t.zero(typ)) + " }"}, {boolean, "(" + ok + ")"}}
	case *ast.CallExpr:
		tuple, ok := f.typ(x).(*types.Tuple)
		if !ok {
			break
		}
		var names []string
		var list []result
		for i := range tuple.Len() {
			n := f.temp("r")
			names = append(names, n)
			list = append(list, result{tuple.At(i).Type(), n})
		}
		f.line("let %s = %s;", strings.Join(names, ", "), f.call(x))
		return list
	}
	f.errorf(e, "several values from %T", e)
	return make([]result, 8)
}

func (f *function) assign(s *ast.AssignStmt) {
	if s.Tok != token.ASSIGN && s.Tok != token.DEFINE {
		f.update(s, s.Lhs[0], s.Tok, "", s.Rhs[0])
		return
	}
	var values []result
	var frozen []func(string)
	if len(s.Rhs) == 1 && len(s.Lhs) > 1 {
		values = f.multiple(s.Rhs[0])
	} else if len(s.Lhs) == 1 {
		f.assignOne(s.Lhs[0], s.Tok, s.Rhs[0])
		return
	} else {
		if s.Tok == token.ASSIGN {
			frozen = f.freeze(s.Lhs)
		}
		for i, e := range s.Rhs {
			target := f.target(s.Lhs[i])
			if target == nil {
				target = types.Default(f.typ(e))
			}
			n := f.temp("v")
			f.line("let %s: %s = %s;", n, f.t.goose(target), f.convert(e, target))
			values = append(values, result{target, n})
		}
	}
	for i, l := range s.Lhs {
		id, _ := ast.Unparen(l).(*ast.Ident)
		if id != nil && id.Name == "_" {
			continue
		}
		if id != nil && s.Tok == token.DEFINE {
			if v, ok := f.info.Defs[id].(*types.Var); ok {
				f.declare(v, values[i].as(f, f.t.apply(f.m, v.Type())))
				continue
			}
		}
		value := values[i].as(f, f.typ(l))
		if frozen != nil && frozen[i] != nil {
			frozen[i](value)
		} else {
			f.store(l, value)
		}
	}
}

// target returns the type of an assignment's left side, or nil when any type will do.
// freeze evaluates the operands of assignment targets that the assignment itself could change.
func (f *function) freeze(targets []ast.Expr) []func(string) {
	changed := map[types.Object]bool{}
	for _, l := range targets {
		if id, ok := ast.Unparen(l).(*ast.Ident); ok {
			changed[f.info.Uses[id]] = true
		}
	}
	var steady func(ast.Expr) bool
	steady = func(e ast.Expr) bool {
		switch x := e.(type) {
		case *ast.ParenExpr:
			return steady(x.X)
		case *ast.BinaryExpr:
			return steady(x.X) && steady(x.Y)
		case *ast.BasicLit:
			return true
		case *ast.Ident:
			v, ok := f.info.Uses[x].(*types.Var)
			return !ok || !changed[v] && !f.t.boxed[v] && v.Parent() != v.Pkg().Scope()
		}
		return false
	}
	hold := func(e ast.Expr, value string) string {
		if steady(e) {
			return value
		}
		n := f.temp("at")
		f.line("let %s = %s;", n, value)
		return n
	}
	var fixed func(ast.Expr) place
	fixed = func(e ast.Expr) place {
		switch x := ast.Unparen(e).(type) {
		case *ast.StarExpr:
			if !f.isPathReceiver(x.X) {
				return f.deref(f.typ(x), hold(x.X, f.expr(x.X)))
			}
		case *ast.IndexExpr:
			switch u := types.Unalias(f.typ(x.X)).Underlying().(type) {
			case *types.Slice:
				at := "elem_at(" + f.expr(x.X) + ", " + f.index(x.Index) + f.t.step(u.Elem()) + ")"
				if !steady(x.X) || !steady(x.Index) {
					at = hold(x, at)
				}
				return f.deref(u.Elem(), at)
			case *types.Array:
				return f.element(fixed(x.X), hold(x.Index, f.index(x.Index)))
			}
		case *ast.SelectorExpr:
			if sel := f.info.Selections[x]; sel != nil && !f.isPathReceiver(x.X) {
				base, _, index := f.selection(x)
				if _, ok := types.Unalias(base.typ).Underlying().(*types.Pointer); ok {
					base = f.valuePlace(base.typ, hold(x.X, f.load(base)))
				} else {
					base = fixed(x.X)
				}
				for _, i := range index {
					base = f.field(base, i)
				}
				return base
			}
		}
		return f.place(e)
	}
	stores := make([]func(string), len(targets))
	for i, l := range targets {
		if _, ok := ast.Unparen(l).(*ast.Ident); ok {
			continue
		}
		if x, ok := ast.Unparen(l).(*ast.IndexExpr); ok {
			if u, ok := types.Unalias(f.typ(x.X)).Underlying().(*types.Map); ok {
				m, k := hold(x.X, f.expr(x.X)), hold(x.Index, f.key(x.Index, u))
				stores[i] = func(value string) {
					f.line("map_put(%s, %s, %s, %s);", f.t.entries(u), m, k, f.typed(u.Elem(), value))
				}
				continue
			}
		}
		p := fixed(l)
		stores[i] = func(value string) { f.storePlace(l, p, value) }
	}
	return stores
}

func (f *function) target(l ast.Expr) types.Type {
	if id, ok := ast.Unparen(l).(*ast.Ident); ok {
		if id.Name == "_" {
			return nil
		}
		if v, ok := f.info.Defs[id].(*types.Var); ok {
			return f.t.apply(f.m, v.Type())
		}
	}
	return f.typ(l)
}

func (f *function) assignOne(l ast.Expr, tok token.Token, e ast.Expr) {
	target := f.target(l)
	if target == nil {
		target = types.Default(f.typ(e))
		f.line("let _ = %s;", f.typed(target, f.convert(e, target)))
		return
	}
	f.holding(l, e)
	value := f.convert(e, target)
	if id, ok := ast.Unparen(l).(*ast.Ident); ok && tok == token.DEFINE {
		if v, ok := f.info.Defs[id].(*types.Var); ok {
			f.recordKindAlias(v, e)
			f.declare(v, value)
			return
		}
	}
	f.store(l, value)
}

func (f *function) recordKindAlias(v *types.Var, e ast.Expr) {
	if v == nil || f.t.facts(v).assigned > 0 || f.t.boxed[v] || f.t.taken[v] {
		return
	}
	src, ok := kindSelectorVar(f.info, nil, e)
	if !ok || src == nil || f.t.facts(src).assigned > 0 || f.t.boxed[src] || f.t.taken[src] || f.recv == src {
		return
	}
	f.kindAliases[v] = src
}

func (f *function) store(l ast.Expr, value string) {
	if x, ok := ast.Unparen(l).(*ast.IndexExpr); ok {
		if u, ok := types.Unalias(f.typ(x.X)).Underlying().(*types.Map); ok {
			f.line("map_put(%s, %s, %s, %s);", f.t.entries(u), f.expr(x.X), f.key(x.Index, u), f.typed(u.Elem(), value))
			return
		}
	}
	f.storePlace(l, f.place(l), value)
}

// whole says that a target is the result of a function, which only a reference can write to.
func whole(target string) bool {
	return strings.HasPrefix(target, "at_in(") && strings.HasSuffix(target, ")")
}

func (f *function) storePlace(l ast.Expr, p place, value string) {
	if p.base != "" {
		a := p.typ.Underlying().(*types.Array)
		n, to := f.temp("v"), f.temp("p")
		f.line("let %s: %s = %s;", n, f.t.goose(p.typ), value)
		f.line("let %s = %s;", to, p.baseWrite)
		f.line("for i in 0..%d { %s[%s + %s] = %s[i]; }", a.Len(), f.t.arena(a.Elem()), to, f.t.times(a.Elem(), "i"), n)
		return
	}
	if p.write == "" {
		f.errorf(l, "assignment to %T", l)
		return
	}
	if whole(p.write) {
		r := f.temp("r")
		f.line("let %s .= %s;", r, p.write)
		f.line("%s = %s;", r, value)
		return
	}
	f.line("%s = %s;", p.write, value)
}

// update translates an assignment that also reads its target.
func (f *function) update(n ast.Node, l ast.Expr, tok token.Token, literal string, e ast.Expr) {
	op := map[token.Token]token.Token{
		token.ADD_ASSIGN: token.ADD, token.SUB_ASSIGN: token.SUB, token.MUL_ASSIGN: token.MUL, token.QUO_ASSIGN: token.QUO,
		token.REM_ASSIGN: token.REM, token.AND_ASSIGN: token.AND, token.OR_ASSIGN: token.OR, token.XOR_ASSIGN: token.XOR,
		token.SHL_ASSIGN: token.SHL, token.SHR_ASSIGN: token.SHR, token.AND_NOT_ASSIGN: token.AND_NOT,
	}[tok]
	typ := f.typ(l)
	value := func(current string) string {
		if op == token.SHL || op == token.SHR {
			return f.shift(op, typ, current, e)
		}
		b := literal
		if e != nil {
			b = f.convert(e, typ)
		} else if f.t.goose(typ)[0] == 'f' {
			b = "1.0"
		}
		return f.arithmetic(n, op, typ, current, b)
	}
	if x, ok := ast.Unparen(l).(*ast.IndexExpr); ok {
		if u, ok := types.Unalias(f.typ(x.X)).Underlying().(*types.Map); ok {
			m, h, k := f.t.entries(u), f.temp("m"), f.temp("k")
			f.line("let %s = %s;", h, f.expr(x.X))
			f.line("let %s: %s = %s;", k, f.t.goose(u.Key()), f.key(x.Index, u))
			f.line("map_put(%s, %s, %s, %s);", m, h, k, value(fmt.Sprintf("%s[map_find(%s, %s, %s)].v", m, m, h, k)))
			return
		}
	}
	p := f.place(l)
	if p.write == "" {
		f.errorf(l, "update of %T", l)
		return
	}
	simple := op == token.ADD || op == token.SUB || op == token.MUL || op == token.QUO || op == token.AND || op == token.OR || op == token.XOR
	if simple && f.t.goose(typ) != "Str" {
		b := literal
		if e != nil {
			b = f.convert(e, typ)
			if changes(b) && strings.Contains(p.write, "[") {
				// Go reads the target after it calls functions on the right.
				n := f.temp("v")
				f.line("let %s: %s = %s;", n, f.t.goose(typ), b)
				b = n
			}
		} else if f.t.goose(typ)[0] == 'f' {
			b = "1.0"
		}
		if whole(p.write) {
			r := f.temp("r")
			f.line("let %s .= %s;", r, p.write)
			p.write = r
		}
		f.line("%s %s= %s;", p.write, op, b)
		return
	}
	if !strings.ContainsAny(p.write, "[(") {
		f.line("%s = %s;", p.write, value(p.write))
		return
	}
	r := f.temp("r")
	f.line("let %s .= %s;", r, p.write)
	f.line("%s = %s;", r, value(r))
}

func (f *function) returnStatement(s *ast.ReturnStmt) {
	var values []string
	results := f.sig.Results()
	target := f
	if f.ranged != nil {
		// The body of a range over a function returns from the function around the loop.
		for target.ranged != nil {
			target = target.ranged.parent
		}
		results = target.sig.Results()
	}
	switch {
	case len(s.Results) == 0:
		if f.ranged == nil {
			for i := range f.named {
				values = append(values, f.load(f.variablePlace(f.named[i])))
			}
		} else if results.Len() > 0 {
			f.leaveRange(nil, true)
			return
		}
	case len(s.Results) == 1 && results.Len() > 1:
		call, ok := ast.Unparen(s.Results[0]).(*ast.CallExpr)
		tuple, _ := f.typ(s.Results[0]).(*types.Tuple)
		same := ok && tuple != nil && len(f.defers) == 0 && f.ranged == nil && len(f.named) == 0
		for i := 0; same && i < tuple.Len(); i++ {
			same = f.t.isIface(tuple.At(i).Type()) == f.t.isIface(results.At(i).Type())
		}
		if same {
			f.line("return %s;", f.call(call))
			return
		}
		for i, r := range f.multiple(s.Results[0]) {
			if i < results.Len() {
				values = append(values, r.as(f, results.At(i).Type()))
			}
		}
	default:
		for i, e := range s.Results {
			values = append(values, f.convert(e, results.At(i).Type()))
		}
		var early string
		if early, values = f.sequence(values); early != "" {
			f.line("%s", strings.TrimSpace(early))
		}
	}
	if f.ranged != nil {
		f.leaveRange(values, false)
		return
	}
	f.emitReturn(values, len(s.Results) > 0)
}

// emitReturn returns after running deferred calls, which may still change named results.
func (f *function) emitReturn(values []string, explicit bool) {
	if len(f.defers) == 0 {
		if len(values) == 0 {
			f.line("return;")
		} else {
			f.line("return %s;", strings.Join(values, ", "))
		}
		return
	}
	if len(values) == 0 {
		f.line("\x02return;")
		return
	}
	if len(f.named) > 0 {
		if explicit {
			var temps []string
			for i, v := range values {
				n := f.temp("v")
				temps = append(temps, n)
				f.line("let %s: %s = %s;", n, f.t.goose(f.sig.Results().At(i).Type()), v)
			}
			for i, v := range f.named {
				if v.Name() != "_" {
					f.line("%s = %s;", f.variablePlace(v).write, temps[i])
				}
			}
		}
		f.line("\x02")
		var reads []string
		for _, v := range f.named {
			reads = append(reads, f.load(f.variablePlace(v)))
		}
		f.line("return %s;", strings.Join(reads, ", "))
		return
	}
	var temps []string
	for i, v := range values {
		n := f.temp("v")
		temps = append(temps, n)
		f.line("let %s: %s = %s;", n, f.t.goose(f.sig.Results().At(i).Type()), v)
	}
	f.line("\x02")
	f.line("return %s;", strings.Join(temps, ", "))
}

func (f *function) nestWithKinds(list []ast.Stmt, guards map[*types.Var][]int64) {
	if len(guards) == 0 || hasLabeledStmt(list) {
		f.nest(list)
		return
	}
	type savedKind struct {
		v    *types.Var
		prev []int64
		had  bool
	}
	var saved []savedKind
	for v, ks := range guards {
		if len(ks) == 0 || f.t.boxed[v] || f.t.taken[v] || f.recv == v || varMutatedIn(f.info, v, list) {
			continue
		}
		prev, had := f.knownKinds[v]
		if had {
			inter := intersectInt64(prev, ks)
			if len(inter) == 0 {
				continue
			}
			ks = inter
		}
		saved = append(saved, savedKind{v: v, prev: prev, had: had})
		f.knownKinds[v] = ks
	}
	f.nest(list)
	for _, s := range saved {
		if s.had {
			f.knownKinds[s.v] = s.prev
		} else {
			delete(f.knownKinds, s.v)
		}
	}
}

func (f *function) ifStatement(s *ast.IfStmt, prefix string) {
	if s.Init != nil {
		if prefix != "" {
			f.line("%s{", prefix)
		} else {
			f.line("{")
		}
		f.depth++
		f.statement(s.Init, "")
		prefix = ""
		defer func() { f.depth--; f.line("}") }()
	}
	f.line("%sif %s {", prefix, f.condition(s.Cond))
	f.nestWithKinds(s.Body.List, f.t.extractKindGuards(f.info, f.kindAliases, s.Cond))
	switch e := s.Else.(type) {
	case nil:
		f.line("}")
	case *ast.BlockStmt:
		f.line("} else {")
		f.nest(e.List)
		f.line("}")
	case *ast.IfStmt:
		if e.Init == nil {
			f.ifStatement(e, "} else ")
			return
		}
		f.line("} else {")
		f.depth++
		f.ifStatement(e, "")
		f.depth--
		f.line("}")
	}
}

func (f *function) condition(e ast.Expr) string {
	s := f.expr(e)
	if strings.HasPrefix(s, "(") && matching(s) == len(s)-1 && !strings.HasPrefix(s, "({") {
		return s[1 : len(s)-1]
	}
	if strings.Contains(s, "{") {
		return "(" + s + ")"
	}
	return s
}

// matching finds the parenthesis that closes the first one, or -1 near text it cannot judge.
func matching(s string) int {
	if strings.ContainsAny(s, "{/") {
		return -1
	}
	depth := 0
	for i, c := range s {
		switch c {
		case '(':
			depth++
		case ')':
			depth--
			if depth == 0 {
				return i
			}
		}
	}
	return -1
}

// breaks reports whether an unlabeled break, or a break to label, leaves this statement.
func breaks(body ast.Node, label string) bool {
	found := false
	var visit func(ast.Node, bool)
	visit = func(root ast.Node, direct bool) {
		ast.Inspect(root, func(n ast.Node) bool {
			switch n := n.(type) {
			case *ast.FuncLit:
				return false
			case *ast.BranchStmt:
				if n.Tok == token.BREAK && (n.Label == nil && direct || n.Label != nil && n.Label.Name == label) {
					found = true
				}
			case *ast.ForStmt, *ast.RangeStmt, *ast.SwitchStmt, *ast.TypeSwitchStmt, *ast.SelectStmt:
				if n != root && direct {
					visit(n, false)
					return false
				}
			}
			return true
		})
	}
	visit(body, true)
	return found
}

// enter opens a statement that break can leave. The returned function closes it, and says what nested exits it must pass on.
func (f *function) enter(fr *frame) func() {
	fr.state = map[int]bool{}
	fr.flag = f.temp("leave")
	saved := f.body.String()
	f.body.Reset()
	f.frames = append(f.frames, fr)
	return func() {
		f.frames = f.frames[:len(f.frames)-1]
		text := f.body.String()
		f.body.Reset()
		f.body.WriteString(saved)
		if len(fr.state) > 0 {
			f.line("var %s = 0;", fr.flag)
		}
		f.body.WriteString(text)
		if !fr.goose {
			return
		}
		// Pass on exits that a nested statement asked of the statements around this loop.
		var inner *frame
		for i := len(f.frames) - 1; i >= 0; i-- {
			o := f.frames[i]
			for _, code := range []int{1, 2} {
				if !o.state[code] || !strings.Contains(text, fmt.Sprintf("%s = %d;", o.flag, code)) {
					continue
				}
				if inner == nil {
					if code == 1 {
						f.line("if %s == 1 { break; }", o.flag)
					} else {
						f.line("if %s == 2 { %s = 0; %scontinue; }", o.flag, o.flag, o.next)
					}
				} else {
					f.line("if %s == %d { break; }", o.flag, code)
				}
			}
			if o.goose && inner == nil {
				inner = o
			}
		}
	}
}

func (f *function) branch(s *ast.BranchStmt) {
	code := 1
	switch s.Tok {
	case token.CONTINUE:
		code = 2
	case token.BREAK:
	case token.GOTO:
		s = &ast.BranchStmt{TokPos: s.TokPos, Tok: token.BREAK, Label: &ast.Ident{Name: gotoLabel(s.Label.Name)}}
	case token.FALLTHROUGH:
		return // the switch translation reads it
	default:
		f.errorf(s, "%s", s.Tok)
		return
	}
	crossed := false
	for i := len(f.frames) - 1; i >= 0; i-- {
		fr := f.frames[i]
		if s.Label != nil && fr.label != s.Label.Name || s.Label == nil && (fr.jump || code == 2 && !fr.loop) {
			crossed = crossed || fr.goose
			continue
		}
		switch {
		case crossed:
			fr.state[code] = true
			f.line("%s = %d;", fr.flag, code)
			f.line("break;")
		case code == 1:
			f.line("break;")
		default:
			if fr.next != "" {
				f.line("%s", strings.TrimSpace(fr.next))
			}
			f.line("continue;")
		}
		return
	}
	if f.ranged != nil {
		f.leaveRangeBranch(s, code)
		return
	}
	f.errorf(s, "%s without a target", s.Tok)
}

func (f *function) forStatement(s *ast.ForStmt, label string) {
	f.line("{")
	f.depth++
	var loops []*types.Var
	if s.Init != nil {
		f.statement(s.Init, "")
		if init, ok := s.Init.(*ast.AssignStmt); ok && init.Tok == token.DEFINE {
			for _, l := range init.Lhs {
				if v, ok := f.info.Defs[l.(*ast.Ident)].(*types.Var); ok && f.t.boxed[v] {
					loops = append(loops, v)
				}
			}
		}
	}
	fr := &frame{label: label, loop: true, goose: true}
	// Every iteration has its own copy of a loop variable that a closure or pointer can reach.
	var next []string
	for _, v := range loops {
		n := f.names[v]
		a := f.t.arena(f.t.apply(f.m, v.Type()))
		next = append(next, fmt.Sprintf("%s = %s;", n, f.t.create(f.t.apply(f.m, v.Type()), a+"["+n+"]")))
	}
	if len(loops) > 0 {
		text := f.body.String()
		for _, v := range loops {
			i := strings.LastIndex(text, "let "+f.names[v]+": u32 = ")
			text = text[:i] + "var" + text[i+3:]
		}
		f.body.Reset()
		f.body.WriteString(text)
	}
	if s.Post != nil {
		before := f.body.String()
		f.body.Reset()
		depth := f.depth
		f.depth = -1
		f.statement(s.Post, "")
		f.depth = depth
		next = append(next, strings.Split(strings.TrimSpace(f.body.String()), "\n")...)
		f.body.Reset()
		f.body.WriteString(before)
	}
	fr.next = strings.Join(next, " ")
	if fr.next != "" {
		fr.next += " "
	}
	done := f.enter(fr)
	if s.Cond != nil {
		f.line("while %s {", f.condition(s.Cond))
	} else {
		f.line("loop {")
	}
	f.nest(s.Body.List)
	if !ends(s.Body.List) {
		for _, n := range next {
			f.line("    %s", n)
		}
	}
	f.line("}")
	done()
	f.depth--
	f.line("}")
}

// ends says whether control cannot reach the end of a statement list.
func ends(list []ast.Stmt) bool {
	if len(list) == 0 {
		return false
	}
	switch s := list[len(list)-1].(type) {
	case *ast.ReturnStmt:
		return true
	case *ast.BranchStmt:
		return s.Tok != token.FALLTHROUGH
	}
	return false
}

// bind gives the key or value of a range statement its value for this iteration.
func (f *function) bind(s *ast.RangeStmt, e ast.Expr, typ types.Type, value string) {
	if e == nil {
		return
	}
	id, _ := e.(*ast.Ident)
	if id != nil && id.Name == "_" {
		return
	}
	if s.Tok == token.DEFINE {
		v := f.info.Defs[id].(*types.Var)
		f.declare(v, value)
		return
	}
	f.store(e, result{typ, value}.as(f, f.typ(e)))
}

func blank(e ast.Expr) bool {
	id, ok := e.(*ast.Ident)
	return e == nil || ok && id.Name == "_"
}

func (f *function) rangeStatement(s *ast.RangeStmt, label string) {
	typ := types.Unalias(f.typ(s.X))
	integer := types.Typ[types.Int]
	if sig, ok := typ.Underlying().(*types.Signature); ok {
		if f.rangeSymbolMap(s, label) {
			return
		}
		f.rangeFunction(s, sig, label)
		return
	}
	f.line("{")
	f.depth++
	fr := &frame{label: label, loop: true, goose: true}
	body := func(header string, before func()) {
		done := f.enter(fr)
		f.line("%s", header)
		f.depth++
		before()
		f.block(s.Body.List)
		f.depth--
		f.line("}")
		done()
	}
	i := f.temp("i")
	switch u := typ.Underlying().(type) {
	case *types.Basic:
		if u.Info()&types.IsString != 0 {
			text, next, r := f.temp("s"), f.temp("next"), f.temp("c")
			f.line("let %s = %s;", text, f.expr(s.X))
			f.line("var %s: i64 = 0;", next)
			body(fmt.Sprintf("while %s < len_of(%s) {", next, text), func() {
				f.line("let %s = %s;", i, next)
				f.line("let %s, %s = decode_rune(%s, %s);", r, i+"w", text, i)
				f.line("%s += %s;", next, i+"w")
				f.bind(s, s.Key, integer, i)
				f.bind(s, s.Value, types.Typ[types.Rune], r)
			})
			break
		}
		n := f.temp("n")
		f.line("let %s = %s;", n, f.integer(s.X))
		body(fmt.Sprintf("for %s in 0..max_of(%s, 0) {", i, n), func() {
			value := i
			if s.Key != nil && !blank(s.Key) {
				k := f.target(s.Key)
				if g := f.t.goose(k); g != "i64" {
					value = "(" + i + " as! " + g + ")"
				}
				f.bind(s, s.Key, k, value)
			}
		})
	case *types.Slice:
		x, a := f.temp("s"), f.t.arena(u.Elem())
		f.line("let %s = %s;", x, f.expr(s.X))
		body(fmt.Sprintf("for %s in 0..len_of(%s) {", i, x), func() {
			f.bind(s, s.Key, integer, i)
			if !blank(s.Value) {
				p := place{typ: u.Elem(), read: fmt.Sprintf("%s[%s.p + %s]", a, x, f.t.times(u.Elem(), i)), addressable: true}
				f.bind(s, s.Value, u.Elem(), f.load(p))
			}
		})
	case *types.Array:
		x := ""
		if !blank(s.Value) {
			x = f.temp("s")
			f.line("let %s: %s = %s;", x, f.t.goose(typ), f.expr(s.X))
		}
		body(fmt.Sprintf("for %s in 0..%d {", i, u.Len()), func() {
			f.bind(s, s.Key, integer, i)
			if !blank(s.Value) {
				f.bind(s, s.Value, u.Elem(), f.load(place{typ: u.Elem(), read: x + "[" + i + "]", addressable: true}))
			}
		})
	case *types.Pointer:
		arr, ok := u.Elem().Underlying().(*types.Array)
		if !ok {
			f.errorf(s, "range over %s", typ)
			break
		}
		x := f.temp("s")
		f.line("let %s = %s;", x, f.expr(s.X))
		body(fmt.Sprintf("for %s in 0..%d {", i, arr.Len()), func() {
			f.bind(s, s.Key, integer, i)
			if !blank(s.Value) {
				f.bind(s, s.Value, arr.Elem(), f.load(f.element(f.deref(u.Elem(), x), i)))
			}
		})
	case *types.Map:
		x, m, at := f.temp("m"), f.t.entries(u), f.temp("e")
		f.line("let %s = %s;", x, f.expr(s.X))
		f.line("var %s = map_range(%s);", i, x)
		body("loop {", func() {
			f.line("let %s = map_next(%s, %s, %s);", at, m, x, i)
			f.line("if %s == 0 { break; }", at)
			// Both values are read before the body can change the map.
			f.bind(s, s.Key, u.Key(), f.load(place{typ: u.Key(), read: m + "[" + at + "].k", addressable: true}))
			if !blank(s.Value) {
				f.bind(s, s.Value, u.Elem(), f.load(place{typ: u.Elem(), read: m + "[" + at + "].v", addressable: true}))
			}
		})
	default:
		f.errorf(s, "range over %s", typ)
	}
	f.depth--
	f.line("}")
}

// rangeSymbolMap lowers range over (*ast.SymbolMap).All/Keys/Values directly to an index loop,
// avoiding closure allocation and indirect yield calls.
func (f *function) rangeSymbolMap(s *ast.RangeStmt, label string) bool {
	call, ok := ast.Unparen(s.X).(*ast.CallExpr)
	if !ok || len(call.Args) != 0 {
		return false
	}
	sel, ok := ast.Unparen(call.Fun).(*ast.SelectorExpr)
	if !ok {
		return false
	}
	selection := f.info.Selections[sel]
	if selection == nil || selection.Kind() != types.MethodVal {
		return false
	}
	fn, ok := selection.Obj().(*types.Func)
	if !ok || fn.Pkg() == nil || !strings.HasSuffix(fn.Pkg().Path(), "/internal/ast") {
		return false
	}
	mode := fn.Name()
	if mode != "All" && mode != "Keys" && mode != "Values" {
		return false
	}
	ptr, ok := types.Unalias(selection.Recv()).(*types.Pointer)
	if !ok {
		return false
	}
	named, ok := types.Unalias(ptr.Elem()).(*types.Named)
	if !ok || named.Obj().Name() != "SymbolMap" {
		return false
	}
	var keyAtFn, symAtFn *types.Func
	for i := range named.NumMethods() {
		m := named.Method(i)
		switch m.Name() {
		case "KeyAt":
			keyAtFn = m
		case "SymbolAt":
			symAtFn = m
		}
	}
	if keyAtFn == nil || symAtFn == nil {
		return false
	}
	// Resolve SymbolMap.entries field type.
	st, ok := named.Underlying().(*types.Struct)
	if !ok {
		return false
	}
	var entriesField *types.Var
	for i := range st.NumFields() {
		if st.Field(i).Name() == "entries" {
			entriesField = st.Field(i)
			break
		}
	}
	if entriesField == nil {
		return false
	}
	f.line("{")
	f.depth++
	mVar := f.temp("sm")
	f.line("let %s = %s;", mVar, f.expr(sel.X))
	f.line("if %s != 0 {", mVar)
	f.depth++
	eVar := f.temp("se")
	i := f.temp("i")
	f.line("let %s = %s[%s].entries;", eVar, f.t.arena(named), mVar)
	fr := &frame{label: label, loop: true, goose: true}
	done := f.enter(fr)
	f.line("for %s in 0..len_of(%s) {", i, eVar)
	f.depth++
	keyAt := func() string { return f.callee(f.t.want(keyAtFn, nil, nil)) + "(" + mVar + ", " + i + ")" }
	symAt := func() string { return f.callee(f.t.want(symAtFn, nil, nil)) + "(" + mVar + ", " + i + ")" }
	symType := symAtFn.Signature().Results().At(0).Type()
	switch mode {
	case "All":
		if !blank(s.Key) {
			f.bind(s, s.Key, types.Typ[types.String], keyAt())
		}
		if !blank(s.Value) {
			f.bind(s, s.Value, symType, symAt())
		}
	case "Keys":
		if !blank(s.Key) {
			f.bind(s, s.Key, types.Typ[types.String], keyAt())
		}
	case "Values":
		if !blank(s.Key) {
			f.bind(s, s.Key, symType, symAt())
		}
	}
	f.block(s.Body.List)
	f.depth--
	f.line("}")
	done()
	f.depth--
	f.line("}")
	f.depth--
	f.line("}")
	return true
}

// rangeFunction turns the loop body into a function that returns false to stop.
func (f *function) rangeFunction(s *ast.RangeStmt, sig *types.Signature, label string) {
	yield := signatureOf(sig.Params().At(0).Type())
	f.line("{")
	f.depth++
	state := f.temp("state")
	outer := f
	for outer.ranged != nil {
		outer = outer.ranged.parent
	}
	ranged := &rangedBody{state: state, parent: f, exits: map[int]*ast.BranchStmt{}}
	f.line("let %s: u32 = new_in(%s, 0);", state, f.t.arena(types.Typ[types.Int]))
	for i := range outer.sig.Results().Len() {
		ranged.results = append(ranged.results, fmt.Sprintf("%s_r%d", state, i))
	}
	g := f.nested(yield)
	g.ranged = ranged
	g.frames = nil
	var list []string
	type binding struct {
		e    ast.Expr
		typ  types.Type
		name string
	}
	var bindings []binding
	for i, e := range []ast.Expr{s.Key, s.Value} {
		if i < yield.Params().Len() {
			n := fmt.Sprintf("y%d", i+1)
			typ := yield.Params().At(i).Type()
			list = append(list, n+": "+f.t.goose(typ))
			bindings = append(bindings, binding{e, typ, n})
		}
	}
	for _, b := range bindings {
		g.bind(s, b.e, b.typ, b.name)
	}
	fr := &frame{label: label, loop: true}
	g.rangeFrame(fr, s.Body.List)
	g.line("return true;")
	value := f.closure(nil, g, list, nil)
	if ranged.returns {
		for i, n := range ranged.results {
			typ := outer.sig.Results().At(i).Type()
			f.line("let %s: u32 = %s;", n, f.t.create(typ, f.typed(typ, f.t.zero(typ))))
		}
	}
	f.line("%s(%s, %s);", f.callee(f.t.caller(sig)), f.expr(s.X), value)
	cell := f.t.arena(types.Typ[types.Int]) + "[" + state + "]"
	if ranged.returns {
		f.line("if %s == 1 {", cell)
		f.depth++
		var values []string
		for i, n := range ranged.results {
			values = append(values, f.t.arena(outer.sig.Results().At(i).Type())+"["+n+"]")
		}
		if f.ranged != nil {
			f.leaveRange(values, false)
		} else {
			f.emitReturn(values, true)
		}
		f.depth--
		f.line("}")
	}
	if ranged.bare {
		f.line("if %s == 2 {", cell)
		f.depth++
		f.returnStatement(&ast.ReturnStmt{Return: s.Pos()})
		f.depth--
		f.line("}")
	}
	for code := 3; code < 3+len(ranged.exits); code++ {
		f.line("if %s == %d {", cell, code)
		f.depth++
		f.branch(ranged.exits[code])
		f.depth--
		f.line("}")
	}
	f.depth--
	f.line("}")
}

// rangeFrame translates the body with break and continue as returns.
func (f *function) rangeFrame(fr *frame, list []ast.Stmt) {
	f.ranged.exits = map[int]*ast.BranchStmt{}
	f.frames = nil
	f.rangeLabel = fr.label
	f.block(list)
}

func (f *function) rangeCell() string {
	f.synthetic(f.ranged.state, "u32", f.ranged.parent)
	return f.t.arena(types.Typ[types.Int]) + "[" + f.ranged.state + "]"
}

func (f *function) leaveRange(values []string, bare bool) {
	if bare {
		f.ranged.bare = true
		f.line("%s = 2;", f.rangeCell())
		f.line("return false;")
		return
	}
	outer := f
	for outer.ranged != nil {
		outer = outer.ranged.parent
	}
	f.ranged.returns = true
	for i, v := range values {
		f.synthetic(f.ranged.results[i], "u32", f.ranged.parent)
		f.line("%s[%s] = %s;", f.t.arena(outer.sig.Results().At(i).Type()), f.ranged.results[i], v)
	}
	f.line("%s = 1;", f.rangeCell())
	f.line("return false;")
}

func (f *function) leaveRangeBranch(s *ast.BranchStmt, code int) {
	if s.Label == nil || s.Label.Name == f.rangeLabel {
		f.line("return %t;", code == 2)
		return
	}
	n := 0
	for k, e := range f.ranged.exits {
		if e.Tok == s.Tok && e.Label.Name == s.Label.Name {
			n = k
		}
	}
	if n == 0 {
		n = 3 + len(f.ranged.exits)
		f.ranged.exits[n] = s
	}
	f.line("%s = %d;", f.rangeCell(), n)
	f.line("return false;")
}

func fallsThrough(c *ast.CaseClause) bool {
	if n := len(c.Body); n > 0 {
		b, ok := c.Body[n-1].(*ast.BranchStmt)
		return ok && b.Tok == token.FALLTHROUGH
	}
	return false
}

func (f *function) switchStatement(s *ast.SwitchStmt, label string) {
	if f.tryOffsetSwitch(s, label) {
		return
	}
	f.line("{")
	f.depth++
	if s.Init != nil {
		f.statement(s.Init, "")
	}
	tag := ""
	var typ types.Type
	if s.Tag != nil {
		typ = types.Default(f.typ(s.Tag))
		tag = f.temp("tag")
		f.line("let %s: %s = %s;", tag, f.t.goose(typ), f.convert(s.Tag, typ))
	}
	leaves := breaks(s, label)
	fr := &frame{label: label, goose: leaves}
	done := f.enter(fr)
	if leaves {
		f.line("loop {")
		f.depth++
	}
	var clauses []*ast.CaseClause
	falls := false
	matchable := tag != "" && len(s.Body.List) > 0
	for _, c := range s.Body.List {
		c := c.(*ast.CaseClause)
		clauses = append(clauses, c)
		falls = falls || fallsThrough(c)
		for _, e := range c.List {
			if f.info.Types[e].Value == nil {
				matchable = false
			}
		}
	}
	if matchable {
		g := f.t.goose(typ)
		matchable = g[0] == 'i' || g[0] == 'u'
	}
	open := func(run func(i int, c *ast.CaseClause)) {
		if matchable {
			f.line("match %s {", tag)
			var other *ast.CaseClause
			seen := map[string]bool{}
			for i, c := range clauses {
				if c.List == nil {
					other = c
					continue
				}
				var names []string
				for _, e := range c.List {
					v := f.info.Types[e].Value.ExactString()
					if !seen[v] {
						seen[v] = true
						names = append(names, strings.Trim(f.constant(e, typ, f.info.Types[e].Value), "()"))
					}
				}
				if len(names) == 0 {
					continue
				}
				f.line("    %s => {", strings.Join(names, ", "))
				f.depth++
				run(i, c)
				f.depth--
				f.line("    },")
			}
			f.line("    _ => {")
			if other != nil {
				for i, c := range clauses {
					if c == other {
						f.depth++
						run(i, c)
						f.depth--
					}
				}
			}
			f.line("    },")
			f.line("}")
			return
		}
		prefix := ""
		other := -1
		for i, c := range clauses {
			if c.List == nil {
				other = i
				continue
			}
			var tests []string
			for _, e := range c.List {
				tests = append(tests, f.caseTest(tag, typ, e))
			}
			test := strings.Join(tests, " || ")
			if strings.Contains(test, "{") {
				test = "(" + test + ")"
			}
			f.line("%sif %s {", prefix, test)
			run(i, c)
			prefix = "} else "
		}
		if other >= 0 {
			if prefix == "" {
				f.line("{")
			} else {
				f.line("} else {")
			}
			run(other, clauses[other])
			prefix = "}"
		}
		if prefix != "" {
			f.line("}")
		}
	}
	var kindVar *types.Var
	if s.Tag != nil {
		if v, ok := kindSelectorVar(f.info, f.kindAliases, s.Tag); ok {
			kindVar = v
		}
	}
	clauseBody := func(c *ast.CaseClause) {
		if kindVar != nil && len(c.List) > 0 {
			var ks []int64
			allConst := true
			for _, e := range c.List {
				val := f.info.Types[e].Value
				if val == nil || val.Kind() != constant.Int {
					allConst = false
					break
				}
				k, ok := constant.Int64Val(val)
				if !ok || k < 0 || k > 511 {
					allConst = false
					break
				}
				ks = append(ks, k)
			}
			if allConst && len(ks) > 0 {
				f.nestWithKinds(c.Body, map[*types.Var][]int64{kindVar: ks})
				return
			}
		}
		f.nest(c.Body)
	}
	if falls {
		// Clauses that fall through and the clauses after them run in order, from the clause that was picked. The others run
		// at once.
		linked := func(i int) bool { return fallsThrough(clauses[i]) || i > 0 && fallsThrough(clauses[i-1]) }
		at := f.temp("clause")
		f.line("var %s = -1;", at)
		open(func(i int, c *ast.CaseClause) {
			if linked(i) {
				f.line("    %s = %d;", at, i)
			} else {
				clauseBody(c)
			}
		})
		f.line("if %s >= 0 {", at)
		f.depth++
		for i, c := range clauses {
			if !linked(i) {
				continue
			}
			f.line("if %s == %d {", at, i)
			f.nest(c.Body)
			if fallsThrough(c) {
				f.line("    %s = %d;", at, i+1)
			}
			f.line("}")
		}
		f.depth--
		f.line("}")
	} else {
		open(func(i int, c *ast.CaseClause) { clauseBody(c) })
	}
	if leaves {
		f.line("break;")
		f.depth--
		f.line("}")
	}
	done()
	f.depth--
	f.line("}")
}

func (f *function) caseTest(tag string, typ types.Type, e ast.Expr) string {
	if tag == "" {
		return f.expr(e)
	}
	if f.info.Types[e].IsNil() {
		switch f.t.goose(typ) {
		case "Iface", "Func":
			return tag + ".tag == 0"
		case "Slice":
			return tag + ".p == 0"
		}
		return tag + " == 0"
	}
	if from := f.typ(e); f.t.isIface(from) && !f.t.isIface(typ) {
		return "(" + f.t.equal(from, f.t.toIface(typ, tag), f.expr(e)) + ")"
	}
	return "(" + f.t.equal(typ, tag, f.convert(e, typ)) + ")"
}

func (f *function) typeSwitch(s *ast.TypeSwitchStmt, label string) {
	f.line("{")
	f.depth++
	if s.Init != nil {
		f.statement(s.Init, "")
	}
	var e ast.Expr
	switch a := s.Assign.(type) {
	case *ast.AssignStmt:
		e = a.Rhs[0]
	case *ast.ExprStmt:
		e = a.X
	}
	x := ast.Unparen(e).(*ast.TypeAssertExpr).X
	tag := f.temp("x")
	f.line("let %s = %s;", tag, f.convert(x, types.NewInterfaceType(nil, nil)))
	leaves := breaks(s, label)
	fr := &frame{label: label, goose: leaves}
	done := f.enter(fr)
	if leaves {
		f.line("loop {")
		f.depth++
	}
	body := func(c *ast.CaseClause) {
		if v, ok := f.info.Implicits[c].(*types.Var); ok {
			value := tag
			if typ := f.t.apply(f.m, v.Type()); !f.t.isIface(typ) {
				value = f.t.fromIface(typ, tag)
			}
			f.depth++
			f.declare(v, value)
			f.depth--
		}
		f.nest(c.Body)
	}
	prefix := ""
	var other *ast.CaseClause
	for _, c := range s.Body.List {
		c := c.(*ast.CaseClause)
		if c.List == nil {
			other = c
			continue
		}
		var tests []string
		for _, e := range c.List {
			if f.info.Types[e].IsNil() {
				tests = append(tests, tag+".tag == 0")
			} else {
				tests = append(tests, f.hasType(tag, f.typ(e)))
			}
		}
		f.line("%sif %s {", prefix, strings.Join(tests, " || "))
		body(c)
		prefix = "} else "
	}
	if other != nil {
		f.line("%s{", prefix)
		body(other)
		prefix = "}"
	}
	if prefix != "" {
		f.line("}")
	}
	if leaves {
		f.line("break;")
		f.depth--
		f.line("}")
	}
	done()
	f.depth--
	f.line("}")
}

// deferStatement saves the call as a function value that every exit of the function runs.
func (f *function) deferStatement(s *ast.DeferStmt) {
	for _, fr := range f.frames {
		if fr.loop {
			f.errorf(s, "defer inside a loop")
			return
		}
	}
	if f.ranged != nil {
		f.errorf(s, "defer inside a range over a function")
		return
	}
	flag := "defer" + strconv.Itoa(len(f.defers)+1)
	d := &deferred{flag: flag}
	none := types.NewSignatureType(nil, nil, nil, nil, nil, false)
	fun := s.Call.Fun
	if _, ok := f.info.Types[fun]; ok && f.info.Types[fun].IsBuiltin() {
		f.errorf(s, "deferred builtin")
		return
	}
	sel, method := ast.Unparen(fun).(*ast.SelectorExpr)
	if method && (f.info.Selections[sel] == nil || f.info.Selections[sel].Kind() != types.MethodVal) {
		method = false
	}
	fn := f.static(fun)
	sig := signatureOf(f.typ(fun))
	// Direct lowering for static functions and method calls: avoids heap closure allocation and go_dispatch.
	if method || fn != nil {
		d.direct = true
		var rvar string
		var recv types.Type
		if method {
			base, _, _ := f.selection(sel)
			recv = base.typ
			rvar = flag + "_r"
			if _, ok := types.Unalias(recv).Underlying().(*types.Pointer); !ok && !f.t.isIface(recv) {
				d.decls = append(d.decls, fmt.Sprintf("var %s: u32 = 0;", rvar))
				f.line("%s = %s;", rvar, f.address(s, base))
				recv = types.NewPointer(recv)
			} else {
				rtyp := f.t.goose(recv)
				d.decls = append(d.decls, fmt.Sprintf("var %s: %s = %s;", rvar, rtyp, f.t.zero(recv)))
				f.line("%s = %s;", rvar, f.load(base))
			}
		}
		values := f.arguments(s.Call, sig)
		if f.spread != "" {
			f.line("%s", f.spread)
			f.spread = ""
		}
		var args []string
		for i, v := range values {
			n := fmt.Sprintf("%s_a%d", flag, i)
			ptyp := f.t.apply(f.m, sig.Params().At(i).Type())
			d.decls = append(d.decls, fmt.Sprintf("var %s: %s = %s;", n, f.t.goose(ptyp), f.t.zero(ptyp)))
			f.line("%s = %s;", n, v)
			args = append(args, n)
		}
		if method {
			d.call = f.callMethod(f.typeArgs(sel.Sel), f.valuePlace(recv, rvar), f.pkg, sel.Sel.Name, args)
		} else {
			d.call = f.callFunction(s.Call, fn, args)
		}
		if strings.HasPrefix(d.call, "({") && sig != nil && sig.Results().Len() == 1 {
			d.call = "let _ = " + d.call
		}
		f.line("%s = true;", flag)
		f.defers = append(f.defers, d)
		return
	}
	if sig != nil && sig.Params().Len() == 0 && sig.Results().Len() == 0 {
		f.line("%s_call = %s;", flag, f.expr(s.Call.Fun))
		d.call = f.callee(f.t.caller(none)) + "(" + flag + "_call)"
		f.line("%s = true;", flag)
		f.defers = append(f.defers, d)
		return
	}
	// Evaluate the arguments now and call later through a generated function.
	g := f.nested(none)
	var args []string
	values := f.arguments(s.Call, sig)
	if f.spread != "" {
		f.line("%s", f.spread)
		f.spread = ""
	}
	for i, v := range values {
		n := f.temp("d")
		typ := f.t.goose(sig.Params().At(i).Type())
		f.line("let %s: %s = %s;", n, typ, v)
		g.capture(n, typ)
		args = append(args, n)
	}
	n := f.temp("d")
	f.line("let %s = %s;", n, f.expr(fun))
	g.capture(n, "Func")
	call := g.callee(f.t.caller(sig)) + "(" + strings.Join(append([]string{n}, args...), ", ") + ")"
	g.line("%s;", call)
	f.line("%s_call = %s;", flag, f.closure(nil, g, nil, nil))
	f.line("%s = true;", flag)
	d.call = f.callee(f.t.caller(none)) + "(" + flag + "_call)"
	f.defers = append(f.defers, d)
}
