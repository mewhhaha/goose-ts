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

// offsetMethodInfo caches a method on a MEM pointer whose body maps recv.Kind -> a fixed word offset.
type offsetMethodInfo struct {
	table    []uint8 // indexed by Kind; 0 means not covered (default/panic)
	loadMode bool    // true: MEM[(base + off)], false: (base + off)
}

// tryOffsetSwitch collapses a switch whose every case returns a fixed word offset from the same MEM pointer
// (either an embedded struct address `base + off` or a u32 pointer field `MEM[base + off]`) into a compact
// constant u8 offset table lookup, eliminating br_table indirect jumps.
func (f *function) tryOffsetSwitch(s *ast.SwitchStmt, label string) bool {
	if s.Init != nil || s.Tag == nil || breaks(s, label) || f.ranged != nil || len(f.defers) > 0 || len(f.named) > 0 {
		return false
	}
	if f.sig.Results().Len() != 1 || f.t.goose(f.t.apply(f.m, f.sig.Results().At(0).Type())) != "u32" {
		return false
	}
	table, idxExpr, base, loadMode, defClause, ok := f.t.analyzeOffsetSwitch(f.info, f.pkg, f.m, s, 4, func(v *types.Var) bool {
		return f.names[v] != ""
	})
	if !ok {
		return false
	}

	tName := f.t.unique("sw_off_"+f.name, "sw_off "+f.name+" "+strconv.Itoa(int(s.Pos())))
	var elems strings.Builder
	elems.Grow(len(table) * 4)
	for i, v := range table {
		if i > 0 {
			elems.WriteString(", ")
		}
		elems.WriteString(strconv.Itoa(int(v)))
	}
	fmt.Fprintf(f.t.file(f.t.fileOf(f.pkg)+"_constants"), "const %s: u8[%d] = [%s];\n", tName, len(table), elems.String())

	idxTyp := types.Default(f.typ(idxExpr))
	idxVar := f.temp("sw_i")
	offVar := f.temp("sw_o")
	baseName := f.names[base]
	f.line("{")
	f.depth++
	f.line("let %s: i64 = (%s as i64);", idxVar, f.convert(idxExpr, idxTyp))
	f.line("if (%s as! u64) < %d {", idxVar, len(table))
	f.depth++
	f.line("let %s: u32 = %s[%s];", offVar, tName, idxVar)
	if loadMode {
		f.line("if %s != 0 { return MEM[(%s + %s)]; }", offVar, baseName, offVar)
	} else {
		f.line("if %s != 0 { return (%s + %s); }", offVar, baseName, offVar)
	}
	f.depth--
	f.line("}")
	if defClause != nil && len(defClause.Body) > 0 {
		f.block(defClause.Body)
	}
	f.depth--
	f.line("}")
	return true
}

func (t *translator) analyzeOffsetSwitch(info *types.Info, pkg *types.Package, m subst, s *ast.SwitchStmt, minClauses int, isLocal func(*types.Var) bool) ([]uint8, ast.Expr, *types.Var, bool, *ast.CaseClause, bool) {
	typ := types.Default(t.apply(m, info.TypeOf(s.Tag)))
	g := t.goose(typ)
	if len(g) == 0 || (g[0] != 'i' && g[0] != 'u') {
		return nil, nil, nil, false, nil, false
	}
	var clauses []*ast.CaseClause
	var defClause *ast.CaseClause
	for _, stmt := range s.Body.List {
		c := stmt.(*ast.CaseClause)
		if fallsThrough(c) {
			return nil, nil, nil, false, nil, false
		}
		if c.List == nil {
			defClause = c
			continue
		}
		clauses = append(clauses, c)
	}
	if len(clauses) < minClauses {
		return nil, nil, nil, false, nil, false
	}

	var base *types.Var
	var loadMode bool
	haveMode := false
	byKey := map[int64]uint8{}
	maxKey := int64(-1)
	for _, c := range clauses {
		if len(c.Body) != 1 {
			return nil, nil, nil, false, nil, false
		}
		ret, ok := c.Body[0].(*ast.ReturnStmt)
		if !ok || len(ret.Results) != 1 {
			return nil, nil, nil, false, nil, false
		}
		var keys []int64
		for _, e := range c.List {
			val := info.Types[e].Value
			if val == nil {
				return nil, nil, nil, false, nil, false
			}
			k, ok := constant.Int64Val(val)
			if !ok || k < 0 || k > 511 {
				return nil, nil, nil, false, nil, false
			}
			keys = append(keys, k)
		}
		b, isLoad, byteOff, ok := t.offsetExpr(info, pkg, m, isLocal, ret.Results[0], nil, nil, 0, 0, keys)
		if !ok || byteOff <= 0 || byteOff%4 != 0 || byteOff/4 > 255 {
			return nil, nil, nil, false, nil, false
		}
		if !haveMode {
			base, loadMode, haveMode = b, isLoad, true
		} else if b != base || isLoad != loadMode {
			return nil, nil, nil, false, nil, false
		}
		wordOff := uint8(byteOff / 4)
		for _, k := range keys {
			if _, exists := byKey[k]; !exists {
				byKey[k] = wordOff
			}
			if k > maxKey {
				maxKey = k
			}
		}
	}
	if !haveMode || maxKey < 0 {
		return nil, nil, nil, false, nil, false
	}

	var table []uint8
	idxExpr := s.Tag
	if composed, inner, ok := t.composeConstArray(info, s.Tag, byKey); ok {
		table = composed
		idxExpr = inner
	} else {
		table = make([]uint8, maxKey+1)
		for k, v := range byKey {
			table[k] = v
		}
	}
	return table, idxExpr, base, loadMode, defClause, true
}

// offsetMethodOf returns the static Kind -> word offset table for a 0-arg method on a MEM pointer
// (e.g. (*ast.Node).Expression, Name, Type, Initializer, Symbol, Body, ParameterList).
func (t *translator) offsetMethodOf(fn *types.Func) (offsetMethodInfo, bool) {
	if fn == nil {
		return offsetMethodInfo{}, false
	}
	origin := fn.Origin()
	if t.offsetMethodChecked[origin] {
		om, ok := t.offsetMethods[origin]
		return om, ok
	}
	t.offsetMethodChecked[origin] = true
	decl := t.decls[origin]
	if decl == nil || decl.Body == nil || len(decl.Body.List) == 0 || decl.Recv == nil || len(decl.Recv.List) != 1 || len(decl.Recv.List[0].Names) != 1 {
		return offsetMethodInfo{}, false
	}
	sig, ok := origin.Type().(*types.Signature)
	if !ok || sig.TypeParams().Len() != 0 || sig.Params().Len() != 0 || sig.Results().Len() != 1 {
		return offsetMethodInfo{}, false
	}
	if t.goose(sig.Results().At(0).Type()) != "u32" {
		return offsetMethodInfo{}, false
	}
	info := t.info[origin.Pkg()]
	if info == nil {
		return offsetMethodInfo{}, false
	}
	recvVar, ok := info.Defs[decl.Recv.List[0].Names[0]].(*types.Var)
	if !ok || t.boxed[recvVar] || t.goose(recvVar.Type()) != "u32" {
		return offsetMethodInfo{}, false
	}
	// Case A: direct switch on recv.Kind (or constArr[recv.Kind]).
	if sw, ok := decl.Body.List[0].(*ast.SwitchStmt); ok && sw.Init == nil && sw.Tag != nil {
		table, idxExpr, base, loadMode, _, ok := t.analyzeOffsetSwitch(info, origin.Pkg(), nil, sw, 1, func(v *types.Var) bool {
			return v == recvVar
		})
		if ok && base == recvVar && isKindSelectorOf(info, idxExpr, recvVar) {
			om := offsetMethodInfo{table: table, loadMode: loadMode}
			t.offsetMethods[origin] = om
			return om, true
		}
	}
	// Case B1: single `return recv.Helper().Field` where Helper is an address-mode offsetMethod.
	if len(decl.Body.List) == 1 {
		if ret, ok := decl.Body.List[0].(*ast.ReturnStmt); ok && len(ret.Results) == 1 {
			if om, ok := t.derivedOffsetExpr(info, recvVar, ret.Results[0]); ok {
				t.offsetMethods[origin] = om
				return om, true
			}
		}
	}
	// Case B2: `if d := recv.Helper(); d != nil { return d.Field }; return nil`
	//       or `d := recv.Helper(); if d != nil { return d.Field }; return nil`.
	if om, ok := t.derivedNilGuardMethod(info, recvVar, decl.Body.List); ok {
		t.offsetMethods[origin] = om
		return om, true
	}
	return offsetMethodInfo{}, false
}

func (t *translator) derivedOffsetExpr(info *types.Info, recvVar *types.Var, e ast.Expr) (offsetMethodInfo, bool) {
	selExpr, ok := ast.Unparen(e).(*ast.SelectorExpr)
	if !ok {
		return offsetMethodInfo{}, false
	}
	sel := info.Selections[selExpr]
	if sel == nil || sel.Kind() != types.FieldVal {
		return offsetMethodInfo{}, false
	}
	helperOm, ok := t.helperMethodCall(info, recvVar, selExpr.X)
	if !ok || helperOm.loadMode {
		return offsetMethodInfo{}, false
	}
	fieldOff, fieldTyp, ok := t.selectionOffset(info.TypeOf(selExpr.X), sel.Index())
	if !ok || fieldOff < 0 || fieldOff%4 != 0 || t.small(fieldTyp) || t.goose(fieldTyp) != "u32" {
		return offsetMethodInfo{}, false
	}
	return deriveOffsetTable(helperOm.table, fieldOff/4), true
}

func (t *translator) derivedNilGuardMethod(info *types.Info, recvVar *types.Var, stmts []ast.Stmt) (offsetMethodInfo, bool) {
	var initStmt *ast.AssignStmt
	var ifStmt *ast.IfStmt
	if len(stmts) == 2 {
		if s, ok := stmts[0].(*ast.IfStmt); ok && s.Else == nil {
			initStmt, _ = s.Init.(*ast.AssignStmt)
			ifStmt = s
		}
	} else if len(stmts) == 3 {
		initStmt, _ = stmts[0].(*ast.AssignStmt)
		if s, ok := stmts[1].(*ast.IfStmt); ok && s.Init == nil && s.Else == nil {
			ifStmt = s
		}
	}
	if initStmt == nil || ifStmt == nil || initStmt.Tok != token.DEFINE || len(initStmt.Lhs) != 1 || len(initStmt.Rhs) != 1 {
		return offsetMethodInfo{}, false
	}
	lhsId, ok := initStmt.Lhs[0].(*ast.Ident)
	if !ok {
		return offsetMethodInfo{}, false
	}
	tmpVar, ok := info.Defs[lhsId].(*types.Var)
	if !ok {
		return offsetMethodInfo{}, false
	}
	helperOm, ok := t.helperMethodCall(info, recvVar, initStmt.Rhs[0])
	if !ok || helperOm.loadMode {
		return offsetMethodInfo{}, false
	}
	bin, ok := ast.Unparen(ifStmt.Cond).(*ast.BinaryExpr)
	if !ok || bin.Op != token.NEQ {
		return offsetMethodInfo{}, false
	}
	condOk := (isVarIdent(info, bin.X, tmpVar) && isNilExpr(info, bin.Y)) || (isNilExpr(info, bin.X) && isVarIdent(info, bin.Y, tmpVar))
	if !condOk || len(ifStmt.Body.List) != 1 {
		return offsetMethodInfo{}, false
	}
	ret, ok := ifStmt.Body.List[0].(*ast.ReturnStmt)
	if !ok || len(ret.Results) != 1 {
		return offsetMethodInfo{}, false
	}
	selExpr, ok := ast.Unparen(ret.Results[0]).(*ast.SelectorExpr)
	if !ok || !isVarIdent(info, selExpr.X, tmpVar) {
		return offsetMethodInfo{}, false
	}
	sel := info.Selections[selExpr]
	if sel == nil || sel.Kind() != types.FieldVal {
		return offsetMethodInfo{}, false
	}
	fieldOff, fieldTyp, ok := t.selectionOffset(tmpVar.Type(), sel.Index())
	if !ok || fieldOff < 0 || fieldOff%4 != 0 || t.small(fieldTyp) || t.goose(fieldTyp) != "u32" {
		return offsetMethodInfo{}, false
	}
	return deriveOffsetTable(helperOm.table, fieldOff/4), true
}

func (t *translator) helperMethodCall(info *types.Info, recvVar *types.Var, e ast.Expr) (offsetMethodInfo, bool) {
	call, ok := ast.Unparen(e).(*ast.CallExpr)
	if !ok || len(call.Args) != 0 {
		return offsetMethodInfo{}, false
	}
	selExpr, ok := ast.Unparen(call.Fun).(*ast.SelectorExpr)
	if !ok || !isVarIdent(info, selExpr.X, recvVar) {
		return offsetMethodInfo{}, false
	}
	sel := info.Selections[selExpr]
	if sel == nil || sel.Kind() != types.MethodVal || len(sel.Index()) != 1 {
		return offsetMethodInfo{}, false
	}
	fn, ok := sel.Obj().(*types.Func)
	if !ok {
		return offsetMethodInfo{}, false
	}
	return t.offsetMethodOf(fn)
}

func deriveOffsetTable(base []uint8, addWords int) offsetMethodInfo {
	derived := make([]uint8, len(base))
	for k, w := range base {
		if w != 0 && int(w)+addWords > 0 && int(w)+addWords <= 255 {
			derived[k] = uint8(int(w) + addWords)
		}
	}
	return offsetMethodInfo{table: derived, loadMode: true}
}

func isVarIdent(info *types.Info, e ast.Expr, v *types.Var) bool {
	id, ok := ast.Unparen(e).(*ast.Ident)
	return ok && info.Uses[id] == v
}

func isKindSelectorOf(info *types.Info, e ast.Expr, v *types.Var) bool {
	sel, ok := ast.Unparen(e).(*ast.SelectorExpr)
	if !ok || sel.Sel.Name != "Kind" {
		return false
	}
	return isVarIdent(info, sel.X, v)
}

// kindSelectorVar returns the variable v when e is `v.Kind` or an immutable local alias `k` initialized from `v.Kind`.
func kindSelectorVar(info *types.Info, aliases map[*types.Var]*types.Var, e ast.Expr) (*types.Var, bool) {
	e = ast.Unparen(e)
	if sel, ok := e.(*ast.SelectorExpr); ok && sel.Sel.Name == "Kind" {
		s := info.Selections[sel]
		if s == nil || s.Kind() != types.FieldVal {
			return nil, false
		}
		id, ok := ast.Unparen(sel.X).(*ast.Ident)
		if !ok {
			return nil, false
		}
		v, ok := info.Uses[id].(*types.Var)
		return v, ok
	}
	if len(aliases) > 0 {
		if id, ok := e.(*ast.Ident); ok {
			if v, ok := info.Uses[id].(*types.Var); ok {
				if src := aliases[v]; src != nil {
					return src, true
				}
			}
		}
	}
	return nil, false
}

// kindPredicateOf inspects a 1-arg static bool function (such as ast.IsPropertyAccessExpression)
// and returns the exact set of Kind values that make it return true.
func (t *translator) kindPredicateOf(fn *types.Func) ([]int64, bool) {
	if fn == nil {
		return nil, false
	}
	origin := fn.Origin()
	if t.kindPredicateChecked[origin] {
		ks, ok := t.kindPredicates[origin]
		return ks, ok
	}
	t.kindPredicateChecked[origin] = true
	decl := t.decls[origin]
	if decl == nil || decl.Body == nil || decl.Recv != nil || len(decl.Body.List) != 1 {
		return nil, false
	}
	sig, ok := origin.Type().(*types.Signature)
	if !ok || sig.TypeParams().Len() != 0 || sig.Params().Len() != 1 || sig.Results().Len() != 1 {
		return nil, false
	}
	if b, ok := sig.Results().At(0).Type().Underlying().(*types.Basic); !ok || b.Kind() != types.Bool {
		return nil, false
	}
	if len(decl.Type.Params.List) != 1 || len(decl.Type.Params.List[0].Names) != 1 {
		return nil, false
	}
	info := t.info[origin.Pkg()]
	if info == nil {
		return nil, false
	}
	param, ok := info.Defs[decl.Type.Params.List[0].Names[0]].(*types.Var)
	if !ok || t.goose(param.Type()) != "u32" {
		return nil, false
	}
	switch stmt := decl.Body.List[0].(type) {
	case *ast.ReturnStmt:
		if len(stmt.Results) == 1 {
			guards := t.extractKindGuardsDepth(info, nil, stmt.Results[0], 1)
			if ks := guards[param]; len(ks) > 0 {
				t.kindPredicates[origin] = ks
				return ks, true
			}
		}
	case *ast.SwitchStmt:
		if stmt.Init == nil && stmt.Tag != nil && isKindSelectorOf(info, stmt.Tag, param) {
			var ks []int64
			for _, cs := range stmt.Body.List {
				c := cs.(*ast.CaseClause)
				if fallsThrough(c) || len(c.Body) != 1 {
					return nil, false
				}
				ret, ok := c.Body[0].(*ast.ReturnStmt)
				if !ok || len(ret.Results) != 1 {
					return nil, false
				}
				val := info.Types[ret.Results[0]].Value
				if val == nil || val.Kind() != constant.Bool {
					return nil, false
				}
				if constant.BoolVal(val) {
					if c.List == nil {
						return nil, false
					}
					for _, e := range c.List {
						kv := info.Types[e].Value
						if kv == nil || kv.Kind() != constant.Int {
							return nil, false
						}
						k, ok := constant.Int64Val(kv)
						if !ok || k < 0 || k > 511 {
							return nil, false
						}
						ks = append(ks, k)
					}
				}
			}
			if len(ks) > 0 {
				t.kindPredicates[origin] = ks
				return ks, true
			}
		}
	}
	return nil, false
}

func (t *translator) extractKindGuards(info *types.Info, aliases map[*types.Var]*types.Var, cond ast.Expr) map[*types.Var][]int64 {
	return t.extractKindGuardsDepth(info, aliases, cond, 0)
}

func (t *translator) extractKindGuardsDepth(info *types.Info, aliases map[*types.Var]*types.Var, cond ast.Expr, depth int) map[*types.Var][]int64 {
	if cond == nil || depth > 3 {
		return nil
	}
	cond = ast.Unparen(cond)
	switch e := cond.(type) {
	case *ast.BinaryExpr:
		switch e.Op {
		case token.LAND:
			left := t.extractKindGuardsDepth(info, aliases, e.X, depth)
			right := t.extractKindGuardsDepth(info, aliases, e.Y, depth)
			if len(left) == 0 {
				return right
			}
			if len(right) == 0 {
				return left
			}
			out := map[*types.Var][]int64{}
			for v, ks := range left {
				out[v] = ks
			}
			for v, ks := range right {
				if prev, ok := out[v]; ok {
					inter := intersectInt64(prev, ks)
					if len(inter) > 0 {
						out[v] = inter
					} else {
						delete(out, v)
					}
				} else {
					out[v] = ks
				}
			}
			return out
		case token.LOR:
			left := t.extractKindGuardsDepth(info, aliases, e.X, depth)
			right := t.extractKindGuardsDepth(info, aliases, e.Y, depth)
			if len(left) != 1 || len(right) != 1 {
				return nil
			}
			for v, lks := range left {
				if rks, ok := right[v]; ok {
					return map[*types.Var][]int64{v: unionInt64(lks, rks)}
				}
			}
			return nil
		case token.EQL:
			if v, k, ok := kindEqPair(info, aliases, e.X, e.Y); ok {
				return map[*types.Var][]int64{v: {k}}
			}
			if v, k, ok := kindEqPair(info, aliases, e.Y, e.X); ok {
				return map[*types.Var][]int64{v: {k}}
			}
		}
	case *ast.CallExpr:
		if len(e.Args) == 1 && depth < 3 {
			argId, ok := ast.Unparen(e.Args[0]).(*ast.Ident)
			if !ok {
				return nil
			}
			v, ok := info.Uses[argId].(*types.Var)
			if !ok {
				return nil
			}
			var fn *types.Func
			switch fun := ast.Unparen(e.Fun).(type) {
			case *ast.Ident:
				fn, _ = info.Uses[fun].(*types.Func)
			case *ast.SelectorExpr:
				if info.Selections[fun] == nil {
					fn, _ = info.Uses[fun.Sel].(*types.Func)
				}
			}
			if fn != nil {
				if ks, ok := t.kindPredicateOf(fn); ok {
					return map[*types.Var][]int64{v: ks}
				}
			}
		}
	}
	return nil
}

func kindEqPair(info *types.Info, aliases map[*types.Var]*types.Var, lhs, rhs ast.Expr) (*types.Var, int64, bool) {
	v, ok := kindSelectorVar(info, aliases, lhs)
	if !ok {
		return nil, 0, false
	}
	val := info.Types[rhs].Value
	if val == nil || val.Kind() != constant.Int {
		return nil, 0, false
	}
	k, ok := constant.Int64Val(val)
	if !ok || k < 0 || k > 511 {
		return nil, 0, false
	}
	return v, k, true
}

func unionInt64(a, b []int64) []int64 {
	out := make([]int64, 0, len(a)+len(b))
	out = append(out, a...)
	for _, x := range b {
		found := false
		for _, y := range out {
			if x == y {
				found = true
				break
			}
		}
		if !found {
			out = append(out, x)
		}
	}
	return out
}

func intersectInt64(a, b []int64) []int64 {
	var out []int64
	for _, x := range a {
		for _, y := range b {
			if x == y {
				out = append(out, x)
				break
			}
		}
	}
	return out
}

func varMutatedIn(info *types.Info, v *types.Var, stmts []ast.Stmt) bool {
	mutated := false
	for _, s := range stmts {
		ast.Inspect(s, func(n ast.Node) bool {
			if mutated {
				return false
			}
			switch x := n.(type) {
			case *ast.AssignStmt:
				for _, l := range x.Lhs {
					if isVarIdent(info, l, v) {
						mutated = true
						return false
					}
				}
			case *ast.IncDecStmt:
				if isVarIdent(info, x.X, v) {
					mutated = true
					return false
				}
			case *ast.RangeStmt:
				if x.Tok == token.ASSIGN && (isVarIdent(info, x.Key, v) || isVarIdent(info, x.Value, v)) {
					mutated = true
					return false
				}
			}
			return true
		})
		if mutated {
			return true
		}
	}
	return false
}

func hasLabeledStmt(stmts []ast.Stmt) bool {
	found := false
	for _, s := range stmts {
		ast.Inspect(s, func(n ast.Node) bool {
			if found {
				return false
			}
			switch n.(type) {
			case *ast.FuncLit:
				return false
			case *ast.LabeledStmt:
				found = true
				return false
			}
			return true
		})
		if found {
			return true
		}
	}
	return false
}

func isNilExpr(info *types.Info, e ast.Expr) bool {
	id, ok := ast.Unparen(e).(*ast.Ident)
	if !ok {
		return false
	}
	_, ok = info.Uses[id].(*types.Nil)
	return ok
}

// composeConstArray checks whether tag is `constArr[idx]` for an unmodified package-level array initialized
// from a constant composite literal, and if so returns the composed offset table and `idx`.
func (t *translator) composeConstArray(fInfo *types.Info, tag ast.Expr, byKey map[int64]uint8) ([]uint8, ast.Expr, bool) {
	ix, ok := ast.Unparen(tag).(*ast.IndexExpr)
	if !ok {
		return nil, nil, false
	}
	id, ok := ast.Unparen(ix.X).(*ast.Ident)
	if !ok {
		return nil, nil, false
	}
	v, ok := fInfo.Uses[id].(*types.Var)
	if !ok || v.Pkg() == nil || t.facts(v).assigned > 0 {
		return nil, nil, false
	}
	arr, ok := v.Type().Underlying().(*types.Array)
	if !ok || arr.Len() <= 0 || arr.Len() > 512 {
		return nil, nil, false
	}
	info := t.info[v.Pkg()]
	if info == nil {
		return nil, nil, false
	}
	var rhs ast.Expr
	for _, init := range info.InitOrder {
		if len(init.Lhs) == 1 && init.Lhs[0] == v {
			rhs = init.Rhs
			break
		}
	}
	lit, ok := rhs.(*ast.CompositeLit)
	if !ok {
		return nil, nil, false
	}
	composed := make([]uint8, arr.Len())
	nextIdx := int64(0)
	for _, el := range lit.Elts {
		var valExpr ast.Expr
		if kv, ok := el.(*ast.KeyValueExpr); ok {
			kvVal := info.Types[kv.Key].Value
			if kvVal == nil {
				return nil, nil, false
			}
			k, ok := constant.Int64Val(kvVal)
			if !ok || k < 0 || k >= arr.Len() {
				return nil, nil, false
			}
			nextIdx = k
			valExpr = kv.Value
		} else {
			if nextIdx < 0 || nextIdx >= arr.Len() {
				return nil, nil, false
			}
			valExpr = el
		}
		ev := info.Types[valExpr].Value
		if ev == nil {
			return nil, nil, false
		}
		mapped, ok := constant.Int64Val(ev)
		if !ok {
			return nil, nil, false
		}
		if off, found := byKey[mapped]; found {
			composed[nextIdx] = off
		}
		nextIdx++
	}
	return composed, ix.Index, true
}

// offsetExpr determines whether e computes either `base + byteOff` (load=false) or `*(*u32)(base + byteOff)` (load=true)
// for a single local u32 pointer variable base.
func (t *translator) offsetExpr(info *types.Info, pkg *types.Package, m subst, isLocal func(*types.Var) bool, e ast.Expr, envVar *types.Var, envBase *types.Var, envOff int, depth int, caseKeys []int64) (*types.Var, bool, int, bool) {
	if depth > 6 {
		return nil, false, 0, false
	}
	e = ast.Unparen(e)
	switch x := e.(type) {
	case *ast.Ident:
		v, ok := info.Uses[x].(*types.Var)
		if !ok {
			return nil, false, 0, false
		}
		if envVar != nil {
			if v == envVar {
				return envBase, false, envOff, true
			}
			return nil, false, 0, false
		}
		if !isLocal(v) || t.boxed[v] || t.goose(t.apply(m, v.Type())) != "u32" {
			return nil, false, 0, false
		}
		return v, false, 0, true

	case *ast.UnaryExpr:
		if x.Op != token.AND {
			return nil, false, 0, false
		}
		selExpr, ok := ast.Unparen(x.X).(*ast.SelectorExpr)
		if !ok {
			return nil, false, 0, false
		}
		sel := info.Selections[selExpr]
		if sel == nil || sel.Kind() != types.FieldVal {
			return nil, false, 0, false
		}
		base, xLoad, xOff, ok := t.offsetExpr(info, pkg, m, isLocal, selExpr.X, envVar, envBase, envOff, depth+1, caseKeys)
		if !ok || xLoad {
			return nil, false, 0, false
		}
		addOff, _, ok := t.selectionOffset(t.apply(m, info.TypeOf(selExpr.X)), sel.Index())
		if !ok {
			return nil, false, 0, false
		}
		return base, false, xOff + addOff, true

	case *ast.SelectorExpr:
		sel := info.Selections[x]
		if sel == nil || sel.Kind() != types.FieldVal {
			return nil, false, 0, false
		}
		base, xLoad, xOff, ok := t.offsetExpr(info, pkg, m, isLocal, x.X, envVar, envBase, envOff, depth+1, caseKeys)
		if !ok || xLoad {
			return nil, false, 0, false
		}
		addOff, fieldTyp, ok := t.selectionOffset(t.apply(m, info.TypeOf(x.X)), sel.Index())
		if !ok || t.small(fieldTyp) || t.goose(fieldTyp) != "u32" {
			return nil, false, 0, false
		}
		return base, true, xOff + addOff, true

	case *ast.CallExpr:
		if len(x.Args) == 1 && info.Types[x.Fun].IsType() {
			targetTyp := t.apply(m, info.Types[x.Fun].Type)
			argTyp := t.apply(m, info.TypeOf(x.Args[0]))
			if t.goose(targetTyp) != "u32" || t.goose(argTyp) != "u32" {
				return nil, false, 0, false
			}
			// Only zero-cost pointer/unsafe.Pointer conversions.
			if !isPointerLike(targetTyp) || !isPointerLike(argTyp) {
				return nil, false, 0, false
			}
			return t.offsetExpr(info, pkg, m, isLocal, x.Args[0], envVar, envBase, envOff, depth+1, caseKeys)
		}
		if len(x.Args) != 0 {
			return nil, false, 0, false
		}
		selExpr, ok := ast.Unparen(x.Fun).(*ast.SelectorExpr)
		if !ok {
			return nil, false, 0, false
		}
		sel := info.Selections[selExpr]
		if sel == nil || sel.Kind() != types.MethodVal {
			return nil, false, 0, false
		}
		fn, ok := sel.Obj().(*types.Func)
		if !ok {
			return nil, false, 0, false
		}
		origin := fn.Origin()
		decl := t.decls[origin]
		if decl == nil || decl.Body == nil || decl.Recv == nil || len(decl.Recv.List) != 1 || len(decl.Recv.List[0].Names) != 1 {
			return nil, false, 0, false
		}
		calleeInfo := t.info[origin.Pkg()]
		if calleeInfo == nil {
			return nil, false, 0, false
		}
		recvVar, ok := calleeInfo.Defs[decl.Recv.List[0].Names[0]].(*types.Var)
		if !ok {
			return nil, false, 0, false
		}
		var ret *ast.ReturnStmt
		if len(decl.Body.List) == 1 {
			ret, ok = decl.Body.List[0].(*ast.ReturnStmt)
		} else if len(decl.Body.List) == 2 && kindGuardSatisfied(calleeInfo, decl.Body.List[0], recvVar, caseKeys) {
			ret, ok = decl.Body.List[1].(*ast.ReturnStmt)
		} else {
			return nil, false, 0, false
		}
		if !ok || len(ret.Results) != 1 {
			return nil, false, 0, false
		}
		base, xLoad, xOff, ok := t.offsetExpr(info, pkg, m, isLocal, selExpr.X, envVar, envBase, envOff, depth+1, caseKeys)
		if !ok || xLoad {
			return nil, false, 0, false
		}
		promoOff := 0
		if idx := sel.Index(); len(idx) > 1 {
			var ok2 bool
			promoOff, _, ok2 = t.selectionOffset(t.apply(m, info.TypeOf(selExpr.X)), idx[:len(idx)-1])
			if !ok2 {
				return nil, false, 0, false
			}
		}
		return t.offsetExpr(calleeInfo, origin.Pkg(), nil, isLocal, ret.Results[0], recvVar, base, xOff+promoOff, depth+1, nil)
	}
	return nil, false, 0, false
}

// kindGuardSatisfied verifies that stmt is `switch recv.Kind { case K...: default: ... }` where every key in caseKeys
// is matched by an empty case clause, guaranteeing the guard is a no-op for the enclosing switch arm.
func kindGuardSatisfied(info *types.Info, stmt ast.Stmt, recv *types.Var, caseKeys []int64) bool {
	if len(caseKeys) == 0 {
		return false
	}
	sw, ok := stmt.(*ast.SwitchStmt)
	if !ok || sw.Init != nil || sw.Tag == nil {
		return false
	}
	sel, ok := ast.Unparen(sw.Tag).(*ast.SelectorExpr)
	if !ok || sel.Sel.Name != "Kind" {
		return false
	}
	id, ok := ast.Unparen(sel.X).(*ast.Ident)
	if !ok || info.Uses[id] != recv {
		return false
	}
	allowed := map[int64]bool{}
	for _, s := range sw.Body.List {
		c := s.(*ast.CaseClause)
		if c.List == nil {
			continue
		}
		if len(c.Body) != 0 {
			return false
		}
		for _, e := range c.List {
			val := info.Types[e].Value
			if val == nil {
				return false
			}
			if k, ok := constant.Int64Val(val); ok {
				allowed[k] = true
			}
		}
	}
	for _, k := range caseKeys {
		if !allowed[k] {
			return false
		}
	}
	return true
}

func isPointerLike(t types.Type) bool {
	u := types.Unalias(t).Underlying()
	if _, ok := u.(*types.Pointer); ok {
		return true
	}
	if b, ok := u.(*types.Basic); ok && b.Kind() == types.UnsafePointer {
		return true
	}
	return false
}

// selectionOffset walks a field index path from a struct (or *struct) in MEM and returns the total byte offset
// and the leaf field type, rejecting any intermediate pointer indirection or boxed/backed field.
func (t *translator) selectionOffset(start types.Type, index []int) (int, types.Type, bool) {
	cur := types.Unalias(start)
	if p, ok := cur.Underlying().(*types.Pointer); ok {
		cur = types.Unalias(p.Elem())
	}
	total := 0
	for _, idx := range index {
		st, ok := cur.Underlying().(*types.Struct)
		if !ok || idx < 0 || idx >= st.NumFields() {
			return 0, nil, false
		}
		field := st.Field(idx)
		if t.boxedField(field) || t.backedField(field) {
			return 0, nil, false
		}
		// Ensure the struct layout is computed so fieldOffset is populated.
		_ = t.goose(cur)
		total += t.fieldOffset(cur, idx)
		cur = types.Unalias(field.Type())
	}
	return total, cur, true
}
