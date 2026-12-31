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
	typ := types.Default(f.typ(s.Tag))
	g := f.t.goose(typ)
	if len(g) == 0 || (g[0] != 'i' && g[0] != 'u') {
		return false
	}
	var clauses []*ast.CaseClause
	var defClause *ast.CaseClause
	for _, stmt := range s.Body.List {
		c := stmt.(*ast.CaseClause)
		if fallsThrough(c) {
			return false
		}
		if c.List == nil {
			defClause = c
			continue
		}
		clauses = append(clauses, c)
	}
	if len(clauses) < 4 {
		return false
	}

	var base *types.Var
	var loadMode bool
	haveMode := false
	byKey := map[int64]uint8{}
	maxKey := int64(-1)
	for _, c := range clauses {
		if len(c.Body) != 1 {
			return false
		}
		ret, ok := c.Body[0].(*ast.ReturnStmt)
		if !ok || len(ret.Results) != 1 {
			return false
		}
		var keys []int64
		for _, e := range c.List {
			val := f.info.Types[e].Value
			if val == nil {
				return false
			}
			k, ok := constant.Int64Val(val)
			if !ok || k < 0 || k > 511 {
				return false
			}
			keys = append(keys, k)
		}
		b, isLoad, byteOff, ok := f.offsetExpr(f.info, f.pkg, f.m, ret.Results[0], nil, nil, 0, 0, keys)
		if !ok || byteOff <= 0 || byteOff%4 != 0 || byteOff/4 > 255 {
			return false
		}
		if !haveMode {
			base, loadMode, haveMode = b, isLoad, true
		} else if b != base || isLoad != loadMode {
			return false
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
		return false
	}

	// If the switch tag indexes a read-only package-level constant array (such as ast.nodeNameDispatch[n.Kind]),
	// compose the two tables into a single direct lookup indexed by n.Kind.
	var table []uint8
	idxExpr := s.Tag
	if composed, inner, ok := f.composeConstArray(s.Tag, byKey); ok {
		table = composed
		idxExpr = inner
	} else {
		table = make([]uint8, maxKey+1)
		for k, v := range byKey {
			table[k] = v
		}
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
func (f *function) composeConstArray(tag ast.Expr, byKey map[int64]uint8) ([]uint8, ast.Expr, bool) {
	ix, ok := ast.Unparen(tag).(*ast.IndexExpr)
	if !ok {
		return nil, nil, false
	}
	id, ok := ast.Unparen(ix.X).(*ast.Ident)
	if !ok {
		return nil, nil, false
	}
	v, ok := f.info.Uses[id].(*types.Var)
	if !ok || v.Pkg() == nil || f.t.facts(v).assigned > 0 {
		return nil, nil, false
	}
	arr, ok := v.Type().Underlying().(*types.Array)
	if !ok || arr.Len() <= 0 || arr.Len() > 512 {
		return nil, nil, false
	}
	info := f.t.info[v.Pkg()]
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
func (f *function) offsetExpr(info *types.Info, pkg *types.Package, m subst, e ast.Expr, envVar *types.Var, envBase *types.Var, envOff int, depth int, caseKeys []int64) (*types.Var, bool, int, bool) {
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
		if f.names[v] == "" || f.t.boxed[v] || f.t.goose(f.t.apply(m, v.Type())) != "u32" {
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
		base, xLoad, xOff, ok := f.offsetExpr(info, pkg, m, selExpr.X, envVar, envBase, envOff, depth+1, caseKeys)
		if !ok || xLoad {
			return nil, false, 0, false
		}
		addOff, _, ok := f.selectionOffset(f.t.apply(m, info.TypeOf(selExpr.X)), sel.Index())
		if !ok {
			return nil, false, 0, false
		}
		return base, false, xOff + addOff, true

	case *ast.SelectorExpr:
		sel := info.Selections[x]
		if sel == nil || sel.Kind() != types.FieldVal {
			return nil, false, 0, false
		}
		base, xLoad, xOff, ok := f.offsetExpr(info, pkg, m, x.X, envVar, envBase, envOff, depth+1, caseKeys)
		if !ok || xLoad {
			return nil, false, 0, false
		}
		addOff, fieldTyp, ok := f.selectionOffset(f.t.apply(m, info.TypeOf(x.X)), sel.Index())
		if !ok || f.t.small(fieldTyp) || f.t.goose(fieldTyp) != "u32" {
			return nil, false, 0, false
		}
		return base, true, xOff + addOff, true

	case *ast.CallExpr:
		if len(x.Args) == 1 && info.Types[x.Fun].IsType() {
			targetTyp := f.t.apply(m, info.Types[x.Fun].Type)
			argTyp := f.t.apply(m, info.TypeOf(x.Args[0]))
			if f.t.goose(targetTyp) != "u32" || f.t.goose(argTyp) != "u32" {
				return nil, false, 0, false
			}
			// Only zero-cost pointer/unsafe.Pointer conversions.
			if !isPointerLike(targetTyp) || !isPointerLike(argTyp) {
				return nil, false, 0, false
			}
			return f.offsetExpr(info, pkg, m, x.Args[0], envVar, envBase, envOff, depth+1, caseKeys)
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
		decl := f.t.decls[origin]
		if decl == nil || decl.Body == nil || decl.Recv == nil || len(decl.Recv.List) != 1 || len(decl.Recv.List[0].Names) != 1 {
			return nil, false, 0, false
		}
		calleeInfo := f.t.info[origin.Pkg()]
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
		base, xLoad, xOff, ok := f.offsetExpr(info, pkg, m, selExpr.X, envVar, envBase, envOff, depth+1, caseKeys)
		if !ok || xLoad {
			return nil, false, 0, false
		}
		promoOff := 0
		if idx := sel.Index(); len(idx) > 1 {
			var ok2 bool
			promoOff, _, ok2 = f.selectionOffset(f.t.apply(m, info.TypeOf(selExpr.X)), idx[:len(idx)-1])
			if !ok2 {
				return nil, false, 0, false
			}
		}
		return f.offsetExpr(calleeInfo, origin.Pkg(), nil, ret.Results[0], recvVar, base, xOff+promoOff, depth+1, nil)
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
func (f *function) selectionOffset(start types.Type, index []int) (int, types.Type, bool) {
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
		if f.t.boxedField(field) || f.t.backedField(field) {
			return 0, nil, false
		}
		// Ensure the struct layout is computed so fieldOffset is populated.
		_ = f.t.goose(cur)
		total += f.t.fieldOffset(cur, idx)
		cur = types.Unalias(field.Type())
	}
	return total, cur, true
}
