package ast

// Graft gives a function of a program the body of its counterpart in a new version of the file. The function, and
// everything outside it, stay the nodes and symbols that a checker already knows. Both files must be bound, and the two
// functions must be equal besides their bodies. It reports whether the new body can work in the old place. If not, the
// old file is in no usable state.
func Graft(old, now *Node) bool {
	body := now.Body()
	g := &graft{old: old, now: now, body: body, counterparts: make(map[*Node]*Node), seen: make(map[*FlowNode]bool)}
	if !g.pair(old, now) {
		return false
	}

	// The names of a function's parameters and those in its body are in one table.
	oldLocals, locals := old.LocalsContainerData(), now.LocalsContainerData()
	merged := NewSymbolTable()
	for name, symbol := range locals.Locals.All() {
		inside, outside := false, false
		for _, declaration := range symbol.Declarations() {
			if g.isInside(declaration) {
				inside = true
			} else {
				outside = true
			}
		}
		if inside == outside {
			return false
		}
		if outside {
			symbol = oldLocals.Locals.Get(name)
			if symbol == nil {
				return false
			}
		}
		merged.Set(name, symbol)
	}
	oldLocals.Locals = merged

	oldData, data := old.BodyData(), now.BodyData()
	g.flow(data.EndFlowNode)
	g.flows(body)
	if g.failed {
		return false
	}
	oldData.Body = body
	oldData.EndFlowNode = data.EndFlowNode
	body.Parent = old
	const fromBody = NodeFlagsReachabilityAndEmitFlags | NodeFlagsContainsThis
	old.Flags = old.Flags&^fromBody | now.Flags&fromBody
	if sf := GetSourceFileOfNode(old); sf != nil {
		sf.Exits = nil
		sf.Assignments = nil
		sf.ExitsBuilt = false
	}
	return true
}

type graft struct {
	old, now, body *Node
	counterparts   map[*Node]*Node // of the new function and what is in it besides the body
	seen           map[*FlowNode]bool
	failed         bool
}

func (g *graft) pair(old, now *Node) bool {
	if old.Kind != now.Kind {
		return false
	}
	g.counterparts[now] = old
	xs, ys := ChildrenOf(old), ChildrenOf(now)
	if len(xs) != len(ys) {
		return false
	}
	for i := range xs {
		if ys[i] != g.body && !g.pair(xs[i], ys[i]) {
			return false
		}
	}
	return true
}

func (g *graft) isInside(node *Node) bool {
	return FindAncestor(node, func(n *Node) bool { return n == g.body }) != nil
}

// flows visits the flow nodes of everything below a node.
func (g *graft) flows(node *Node) {
	if data := node.FlowNodeData(); data != nil {
		g.flow(data.FlowNode)
	}
	if data := node.BodyData(); data != nil {
		g.flow(data.EndFlowNode)
	}
	switch node.Kind {
	case KindCaseClause, KindDefaultClause:
		g.flow(node.CaseOrDefaultClauseData().FallthroughFlowNode)
	case KindConstructor:
		g.flow(node.AsConstructorDeclaration().ReturnFlowNode)
	case KindClassStaticBlockDeclaration:
		g.flow(node.AsClassStaticBlockDeclaration().ReturnFlowNode)
	}
	node.ForEachChild(func(child *Node) bool {
		g.flows(child)
		return false
	})
}

// flow makes a flow node, and those before it, name nodes that are in the program.
func (g *graft) flow(flow *FlowNode) {
	for flow != nil && !g.failed && !g.seen[flow] {
		g.seen[flow] = true
		if node := flow.Node; node != nil {
			switch node.Kind {
			case kindFlowSwitchClauseData:
				g.failed = !g.isInside(node.AsFlowSwitchClauseData().SwitchStatement)
			case kindFlowReduceLabelData:
				data := node.AsFlowReduceLabelData()
				g.flow(data.Target)
				g.list(data.Antecedents)
			default:
				if old := g.counterparts[node]; old != nil {
					flow.Node = old
				} else if !g.isInside(node) {
					g.failed = true
				}
			}
		}
		g.list(flow.Antecedents)
		flow = flow.Antecedent
	}
}

func (g *graft) list(list *FlowList) {
	for ; list != nil; list = list.Next {
		g.flow(list.Flow)
	}
}

// ChildrenOf returns the nodes that ForEachChild visits.
func ChildrenOf(node *Node) []*Node {
	var result []*Node
	node.ForEachChild(func(child *Node) bool {
		result = append(result, child)
		return false
	})
	return result
}

// TakeText makes this file have the text of a new version of it, after its nodes were given their new places.
func (node *SourceFile) TakeText(now *SourceFile) {
	node.text = now.text
	node.Loc = now.Loc
	node.ecmaLineMap = nil
	node.jsdocCache = now.jsdocCache
	node.hasLazyJSDoc = now.hasLazyJSDoc
	node.NodeCount = now.NodeCount
	node.TextCount = now.TextCount
	node.IdentifierCount = now.IdentifierCount
	node.identifiers = now.identifiers
}
