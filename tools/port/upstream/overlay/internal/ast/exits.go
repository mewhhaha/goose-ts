package ast

// RecordExit records a ReturnStatement or YieldExpression on the enclosing function
// whose body walk (ForEachReturnStatement / forEachYieldExpression) would visit it.
func (f *SourceFile) RecordExit(node *Node) {
	fn := functionOfExit(node)
	if fn == nil {
		return
	}
	if f.Exits == nil {
		f.Exits = make(map[*Node][]*Node)
	}
	f.Exits[fn] = append(f.Exits[fn], node)
}

// SortExits ensures each function's exit list is in exact AST pre-order (Pos asc, End desc),
// correcting rare binder flow-order differences such as ForStatement incrementor vs body.
func (f *SourceFile) SortExits() {
	for _, list := range f.Exits {
		n := len(list)
		if n <= 1 {
			continue
		}
		ordered := true
		for i := 1; i < n; i++ {
			if exitBefore(list[i], list[i-1]) {
				ordered = false
				break
			}
		}
		if ordered {
			continue
		}
		for i := 1; i < n; i++ {
			cur := list[i]
			j := i - 1
			for j >= 0 && exitBefore(cur, list[j]) {
				list[j+1] = list[j]
				j--
			}
			list[j+1] = cur
		}
	}
	f.ExitsBuilt = true
}

func exitBefore(a, b *Node) bool {
	pa, pb := a.Pos(), b.Pos()
	if pa != pb {
		return pa < pb
	}
	return a.End() > b.End()
}

func functionOfExit(node *Node) *Node {
	isYield := node.Kind == KindYieldExpression
	cur := node
	for {
		parent := cur.Parent
		if parent == nil {
			return nil
		}
		if IsFunctionLike(parent) {
			if parent.Body() == cur {
				return parent
			}
			if !isYield || parent.Name() != cur || cur.Kind != KindComputedPropertyName {
				return nil
			}
		} else if isYield {
			switch parent.Kind {
			case KindEnumDeclaration, KindInterfaceDeclaration, KindModuleDeclaration, KindTypeAliasDeclaration:
				return nil
			default:
				if parent.Kind <= KindLastToken || IsPartOfTypeNode(parent) {
					return nil
				}
			}
		} else {
			if !canHaveReturn(parent) {
				return nil
			}
		}
		cur = parent
	}
}

func canHaveReturn(node *Node) bool {
	switch node.Kind {
	case KindCaseBlock, KindBlock, KindIfStatement, KindDoStatement, KindWhileStatement,
		KindForStatement, KindForInStatement, KindForOfStatement, KindWithStatement,
		KindSwitchStatement, KindCaseClause, KindDefaultClause, KindLabeledStatement,
		KindTryStatement, KindCatchClause:
		return true
	}
	return false
}

// ExitsForBody returns the pre-collected exits slice for a bound function body,
// along with ok=true if the file's exits index is authoritative for this body.
func ExitsForBody(body *Node) ([]*Node, bool) {
	if body == nil {
		return nil, false
	}
	fn := body.Parent
	if fn == nil || !IsFunctionLike(fn) || fn.Body() != body || fn.Flags&NodeFlagsReparsed != 0 {
		return nil, false
	}
	sf := GetSourceFileOfNode(fn)
	if sf == nil || !sf.ExitsBuilt {
		return nil, false
	}
	if sf.Exits == nil {
		return nil, true
	}
	return sf.Exits[fn], true
}
