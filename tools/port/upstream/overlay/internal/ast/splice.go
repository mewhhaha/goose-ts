package ast

import (
	"slices"
	"strconv"
	"strings"
)

// Regroup says that a statement has no counterpart in another version of its file if one that shares a declared name with
// it has none, because a checker sees them as one. pairs has, for each statement of now, the position of its counterpart
// in old, or -1. Both files must be bound.
func Regroup(old, now *SourceFile, pairs []int) {
	paired := make([]bool, len(old.Statements.Nodes)) // by position in old
	for _, at := range pairs {
		if at >= 0 {
			paired[at] = true
		}
	}
	groups, oldGroups := statementGroups(now), statementGroups(old)
	for again := true; again; {
		again = false
		for i, at := range pairs {
			// Whether something is wrong with an overload depends on what is next to it.
			if at >= 0 && isOverload(now, i) &&
				((i+1 < len(pairs)) != (at+1 < len(old.Statements.Nodes)) || i+1 < len(pairs) && pairs[i+1] != at+1) {
				paired[at] = false
				pairs[i] = -1
				again = true
			}
		}
		for _, group := range groups {
			if !slices.ContainsFunc(group, func(i int) bool { return pairs[i] < 0 }) {
				continue
			}
			for _, i := range group {
				if pairs[i] >= 0 {
					paired[pairs[i]] = false
					pairs[i] = -1
					again = true
				}
			}
		}
		for _, group := range oldGroups {
			if !slices.ContainsFunc(group, func(i int) bool { return !paired[i] }) {
				continue
			}
			for _, at := range group {
				if paired[at] {
					paired[at] = false
					pairs[slices.Index(pairs, at)] = -1
					again = true
				}
			}
		}
	}
}

// isOverload reports whether a statement is a function without a body.
func isOverload(file *SourceFile, at int) bool {
	statement := file.Statements.Nodes[at]
	return IsFunctionDeclaration(statement) && statement.Body() == nil
}

// statementGroups returns the positions of the statements that declare the same symbol, if they are several.
func statementGroups(file *SourceFile) [][]int {
	positions := statementPositions(file)
	var result [][]int
	add := func(symbol *Symbol) {
		var group []int
		var visit func(symbol *Symbol, depth int)
		visit = func(symbol *Symbol, depth int) {
			for _, declaration := range symbol.Declarations() {
				if at := positions.of(declaration); at >= 0 && !slices.Contains(group, at) {
					group = append(group, at)
				}
				if depth > 0 && IsVariableDeclaration(declaration) && declaration.Initializer() != nil {
					// const f = () => {}; f.property = 1;
					if value := SkipParentheses(declaration.Initializer()).Symbol(); value != nil {
						visit(value, depth)
					}
				}
			}
			if depth > 0 {
				// A property that is assigned to a function is declared where that happens.
				for _, member := range symbol.Exports().All() {
					visit(member, depth-1)
				}
			}
		}
		visit(symbol, 1)
		if len(group) > 1 {
			result = append(result, group)
		}
	}
	// A name that is declared twice in a way that cannot be merged gets several symbols, and an error for each.
	var conflicting []int
	for _, d := range file.bindDiagnostics {
		for i, statement := range file.Statements.Nodes {
			if statement.Pos() <= d.Pos() && d.Pos() < statement.End() && !slices.Contains(conflicting, i) {
				conflicting = append(conflicting, i)
			}
		}
	}
	if len(conflicting) > 1 {
		result = append(result, conflicting)
	}
	for _, symbol := range file.Locals.All() {
		add(symbol)
	}
	if file.Symbol != nil {
		for _, symbol := range file.Symbol.Exports().All() {
			add(symbol)
		}
	}
	return result
}

type positionsOfStatements map[*Node]int

func statementPositions(file *SourceFile) positionsOfStatements {
	result := make(positionsOfStatements, len(file.Statements.Nodes))
	for i, statement := range file.Statements.Nodes {
		result[statement] = i
	}
	return result
}

// of returns the position of the statement that a node is in, or -1.
func (p positionsOfStatements) of(node *Node) int {
	for ; node != nil; node = node.Parent {
		if at, ok := p[node]; ok {
			return at
		}
	}
	return -1
}

// Splice turns a file of a program into a new version of it, of which it takes everything besides the statements that
// have a counterpart. The file, these statements, and all symbols with a name that both versions declare, stay the ones
// that a checker knows. now is of no use afterwards. pairs is as Regroup leaves it. Splice reports whether that worked. If
// not, the file is in no usable state.
func Splice(old, now *SourceFile, pairs []int) bool {
	s := &splice{old: old, now: now, pairs: pairs, seen: make(map[*FlowNode]bool), counterparts: make(map[*Node]*Node), wanted: make(map[*Node]*Node)}
	s.counterparts[now.AsNode()] = old.AsNode()
	for _, name := range now.imports {
		s.wanted[name] = name
	}
	for _, name := range now.ModuleAugmentations {
		s.wanted[name] = name
	}
	if now.ExternalModuleIndicator != nil {
		s.wanted[now.ExternalModuleIndicator] = now.ExternalModuleIndicator
	}
	if now.CommonJSModuleIndicator != nil || now.GlobalExports.Len()+old.GlobalExports.Len() > 0 || len(now.PatternAmbientModules)+len(old.PatternAmbientModules) > 0 ||
		(old.Symbol == nil) || (now.Symbol == nil) {
		return false
	}
	positions := statementPositions(now)

	statements := make([]*Node, len(now.Statements.Nodes))
	for i, statement := range now.Statements.Nodes {
		if at := pairs[i]; at >= 0 {
			statements[i] = old.Statements.Nodes[at]
			if !s.pair(statements[i], statement, true) {
				return false
			}
		} else {
			statements[i] = statement
		}
	}
	for i, statement := range statements {
		if pairs[i] < 0 {
			s.flows(statement)
		} else {
			s.keptFlows(statement)
		}
	}
	if s.failed {
		return false
	}
	locals, ok := s.table(old.Locals, now.Locals, positions)
	if !ok {
		return false
	}
	exports, ok := s.table(old.Symbol.Exports(), now.Symbol.Exports(), positions)
	if !ok {
		return false
	}
	for _, symbol := range s.taken {
		if other := symbol.ExportSymbol(); other != nil {
			for _, r := range s.renamed {
				if r[0] == other {
					symbol.data.extra.exportSymbol = r[1]
				}
			}
		}
	}
	for i, statement := range statements {
		if pairs[i] < 0 {
			statement.Parent = old.AsNode()
		}
	}

	old.TakeText(now)
	old.Flags = now.Flags
	old.Locals = locals
	if exports != nil || old.Symbol.data.extra != nil {
		if old.Symbol.data.extra == nil {
			old.Symbol.data.extra = &symbolExtra{}
		}
		old.Symbol.data.extra.exports = exports
	}
	old.Statements = now.Statements
	old.Statements.Nodes = statements
	old.EndOfFileToken = now.EndOfFileToken
	old.EndOfFileToken.Parent = old.AsNode()
	old.diagnostics = now.diagnostics
	old.jsdocDiagnostics = now.jsdocDiagnostics
	old.bindDiagnostics = now.bindDiagnostics
	for _, d := range slices.Concat(old.diagnostics, old.jsdocDiagnostics, old.bindDiagnostics) {
		d.moveTo(now, old)
	}
	old.CommentDirectives = now.CommentDirectives
	old.Pragmas = now.Pragmas
	old.ReferencedFiles = now.ReferencedFiles
	old.TypeReferenceDirectives = now.TypeReferenceDirectives
	old.LibReferenceDirectives = now.LibReferenceDirectives
	old.CheckJsDirective = now.CheckJsDirective
	old.SymbolCount = now.SymbolCount
	old.ReparsedClones = now.ReparsedClones
	old.imports = now.imports
	for i, name := range old.imports {
		old.imports[i] = s.wanted[name]
	}
	old.ModuleAugmentations = now.ModuleAugmentations
	for i, name := range old.ModuleAugmentations {
		old.ModuleAugmentations[i] = s.wanted[name]
	}
	if indicator := now.ExternalModuleIndicator; indicator == now.AsNode() {
		old.ExternalModuleIndicator = old.AsNode()
	} else if indicator != nil {
		old.ExternalModuleIndicator = s.wanted[indicator]
	} else {
		old.ExternalModuleIndicator = nil
	}
	old.Exits = nil
	old.Assignments = nil
	old.ExitsBuilt = false
	delete(statementNames, old.AsNode())
	return true
}

func (d *Diagnostic) moveTo(from, to *SourceFile) {
	if d.file == from {
		d.file = to
	}
	for _, next := range d.messageChain {
		next.moveTo(from, to)
	}
	for _, next := range d.relatedInformation {
		next.moveTo(from, to)
	}
}

type splice struct {
	old, now     *SourceFile
	pairs        []int
	counterparts map[*Node]*Node // of nodes of kept statements that the flow of the file can name
	wanted       map[*Node]*Node // what the file refers to, and the node in the old file for it
	seen         map[*FlowNode]bool
	renamed      [][2]*Symbol // new symbols and the old ones that take their place
	taken        []*Symbol    // symbols with new contents
	failed       bool
	visitor      *NodeVisitor // of partsOf
	children     []*Node
	lists        []*NodeList
}

// pair moves a kept node to its new place. While outer, it belongs to the flow of control of the file.
func (s *splice) pair(old, now *Node, outer bool) bool {
	if old == now {
		// The body that Graft put there.
		return true
	}
	if old.Kind != now.Kind {
		return false
	}
	if a, b := old.Symbol(), now.Symbol(); a != nil && b != nil && a.Flags() != b.Flags() {
		// Whether a namespace is a value depends on what it exports, which another statement can declare.
		return false
	}
	old.Loc = now.Loc
	old.Flags = now.Flags
	if _, ok := s.wanted[now]; ok {
		s.wanted[now] = old
	}
	if outer {
		s.counterparts[now] = old
		if data, other := old.FlowNodeData(), now.FlowNodeData(); data != nil {
			data.FlowNode = other.FlowNode
		}
		switch old.Kind {
		case KindCaseClause, KindDefaultClause:
			old.CaseOrDefaultClauseData().FallthroughFlowNode = now.CaseOrDefaultClauseData().FallthroughFlowNode
		case KindClassStaticBlockDeclaration:
			old.AsClassStaticBlockDeclaration().ReturnFlowNode = now.AsClassStaticBlockDeclaration().ReturnFlowNode
		}
		if hasOwnFlow(old) {
			if GetImmediatelyInvokedFunctionExpression(old) == nil {
				outer = false
			} else if data := old.BodyData(); data != nil {
				data.EndFlowNode = now.BodyData().EndFlowNode
			}
		} else if data := old.BodyData(); data != nil {
			data.EndFlowNode = now.BodyData().EndFlowNode
		}
	}
	xs, lists := s.partsOf(old)
	ys, places := s.partsOf(now)
	if len(xs) != len(ys) || len(lists) != len(places) {
		return false
	}
	for i := range lists {
		lists[i].Loc = places[i].Loc
	}
	for i := range xs {
		if !s.pair(xs[i], ys[i], outer) {
			return false
		}
	}
	return true
}

// hasOwnFlow reports whether the flow of control around a node does not go through it. It does for an index signature,
// which counts as a function otherwise.
func hasOwnFlow(node *Node) bool { return IsFunctionLike(node) && !IsIndexSignatureDeclaration(node) }

// partsOf returns the children of a node and the lists that hold them.
func (s *splice) partsOf(node *Node) ([]*Node, []*NodeList) {
	if s.visitor == nil {
		list := func(list *NodeList) {
			if list != nil {
				s.lists = append(s.lists, list)
				s.children = append(s.children, list.Nodes...)
			}
		}
		s.visitor = NewNodeVisitor(func(child *Node) *Node {
			s.children = append(s.children, child)
			return child
		}, nil, NodeVisitorHooks{
			VisitNodes: func(nodes *NodeList, _ *NodeVisitor) *NodeList {
				list(nodes)
				return nodes
			},
			VisitModifiers: func(nodes *ModifierList, _ *NodeVisitor) *ModifierList {
				if nodes != nil {
					list(&nodes.NodeList)
				}
				return nodes
			},
		})
	}
	s.children, s.lists = nil, nil
	s.visitor.VisitEachChild(node)
	return s.children, s.lists
}

// flows visits the flow nodes of everything below a new node.
func (s *splice) flows(node *Node) {
	s.flowsOf(node)
	node.ForEachChild(func(child *Node) bool {
		s.flows(child)
		return false
	})
}

// keptFlows visits those of a kept node that pair replaced.
func (s *splice) keptFlows(node *Node) {
	if hasOwnFlow(node) && GetImmediatelyInvokedFunctionExpression(node) == nil {
		if data := node.FlowNodeData(); data != nil {
			s.flow(data.FlowNode)
		}
		return
	}
	s.flowsOf(node)
	node.ForEachChild(func(child *Node) bool {
		s.keptFlows(child)
		return false
	})
}

func (s *splice) flowsOf(node *Node) {
	if data := node.FlowNodeData(); data != nil {
		s.flow(data.FlowNode)
	}
	if data := node.BodyData(); data != nil {
		s.flow(data.EndFlowNode)
	}
	switch node.Kind {
	case KindCaseClause, KindDefaultClause:
		s.flow(node.CaseOrDefaultClauseData().FallthroughFlowNode)
	case KindConstructor:
		s.flow(node.AsConstructorDeclaration().ReturnFlowNode)
	case KindClassStaticBlockDeclaration:
		s.flow(node.AsClassStaticBlockDeclaration().ReturnFlowNode)
	}
}

// flow makes a flow node, and those before it, name nodes that are in the program.
func (s *splice) flow(flow *FlowNode) {
	for flow != nil && !s.failed && !s.seen[flow] {
		s.seen[flow] = true
		if node := flow.Node; node != nil {
			switch node.Kind {
			case kindFlowSwitchClauseData:
				s.failed = s.counterparts[node.AsFlowSwitchClauseData().SwitchStatement] != nil
			case kindFlowReduceLabelData:
				data := node.AsFlowReduceLabelData()
				s.flow(data.Target)
				s.list(data.Antecedents)
			default:
				if old := s.counterparts[node]; old != nil {
					flow.Node = old
				}
			}
		}
		s.list(flow.Antecedents)
		flow = flow.Antecedent
	}
}

func (s *splice) list(list *FlowList) {
	for ; list != nil; list = list.Next {
		s.flow(list.Flow)
	}
}

// table returns the symbols that the file has now under each name.
func (s *splice) table(old, now SymbolTable, positions positionsOfStatements) (SymbolTable, bool) {
	if now == nil {
		return nil, true
	}
	result := NewSymbolTableWithCapacity(now.Len())
	for name, symbol := range now.All() {
		known := old.Get(name)
		kept, replaced := false, len(symbol.Declarations()) == 0
		for _, declaration := range symbol.Declarations() {
			if at := positions.of(declaration); at >= 0 && s.pairs[at] >= 0 {
				kept = true
			} else {
				replaced = true
			}
		}
		if kept == replaced || kept && known == nil {
			return nil, false
		}
		if replaced {
			s.taken = append(s.taken, symbol)
			if symbol.Parent() == s.now.Symbol {
				symbol.SetParent(s.old.Symbol)
			}
			if known != nil {
				s.take(known, symbol)
				symbol = known
			}
		} else {
			symbol = known
		}
		result.Set(name, symbol)
	}
	return result, true
}

// take gives a known symbol the contents of a new one.
func (s *splice) take(old, now *Symbol) {
	old.flags = now.flags
	old.data = now.data
	s.renamed = append(s.renamed, [2]*Symbol{now, old})
	s.taken = append(s.taken, old)
	for _, declaration := range old.Declarations() {
		if data := declaration.DeclarationData(); data != nil && data.Symbol == now {
			data.Symbol = old
		}
		if data := declaration.ExportableData(); data != nil && data.LocalSymbol == now {
			data.LocalSymbol = old
		}
	}
	for _, table := range []SymbolTable{old.Members(), old.Exports()} {
		for _, member := range table.All() {
			if member.Parent() == now {
				member.SetParent(old)
			}
		}
	}
	if extra := old.data.extra; extra != nil {
		extra.members = renamePrivate(extra.members, old, now)
		extra.exports = renamePrivate(extra.exports, old, now)
	}
	// Members with a computed name are in no table, nor are those that conflict with another.
	for _, declaration := range old.Declarations() {
		if !IsClassLike(declaration) && !IsInterfaceDeclaration(declaration) {
			continue
		}
		for _, member := range declaration.Members() {
			if symbol := member.Symbol(); symbol != nil && symbol.Parent() == now {
				symbol.SetParent(old)
				if rest, ok := strings.CutPrefix(symbol.Name(), privatePrefix(now)); ok {
					symbol.SetName(privatePrefix(old) + rest)
				}
			}
		}
	}
}

func privatePrefix(class *Symbol) string {
	return InternalSymbolNamePrefix + "#" + strconv.Itoa(int(GetSymbolId(class))) + "@"
}

// renamePrivate gives the members of a class with a name like #name the names that they have in a class with another
// symbol, because that is part of the name: see binder.GetSymbolNameForPrivateIdentifier.
func renamePrivate(table SymbolTable, to, from *Symbol) SymbolTable {
	before := privatePrefix(from)
	found := false
	for name := range table.All() {
		found = found || strings.HasPrefix(name, before)
	}
	if !found {
		return table
	}
	result := NewSymbolTableWithCapacity(table.Len())
	for name, symbol := range table.All() {
		if rest, ok := strings.CutPrefix(name, before); ok {
			name = privatePrefix(to) + rest
			symbol.SetName(name)
		}
		result.Set(name, symbol)
	}
	return result
}
