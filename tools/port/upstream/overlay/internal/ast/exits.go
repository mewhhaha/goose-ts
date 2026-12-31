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

// RecordAssignment records an assignment-bearing node (assignment BinaryExpression, ++/--,
// non-var-decl ForIn/ForOf, ExportSpecifier) for fast markNodeAssignments.
func (f *SourceFile) RecordAssignment(node *Node) {
	f.Assignments = append(f.Assignments, node)
}

// AssignmentsInRange returns the slice of pre-collected assignment nodes with Pos in [start, end).
func AssignmentsInRange(sf *SourceFile, start, end int) []*Node {
	list := sf.Assignments
	n := len(list)
	lo, hi := 0, n
	for lo < hi {
		mid := int(uint(lo+hi) >> 1)
		if list[mid].Pos() < start {
			lo = mid + 1
		} else {
			hi = mid
		}
	}
	from := lo
	lo, hi = from, n
	for lo < hi {
		mid := int(uint(lo+hi) >> 1)
		if list[mid].Pos() < end {
			lo = mid + 1
		} else {
			hi = mid
		}
	}
	return list[from:lo]
}

// SortExits ensures each function's exit list and the file's assignment list are in exact AST pre-order (Pos asc, End desc),
// correcting rare binder flow-order differences such as ForStatement incrementor vs body.
func (f *SourceFile) SortExits() {
	for _, list := range f.Exits {
		sortNodesPreOrder(list)
	}
	sortNodesPreOrder(f.Assignments)
	f.ExitsBuilt = true
}

func sortNodesPreOrder(list []*Node) {
	n := len(list)
	if n <= 1 {
		return
	}
	ordered := true
	for i := 1; i < n; i++ {
		if exitBefore(list[i], list[i-1]) {
			ordered = false
			break
		}
	}
	if ordered {
		return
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
