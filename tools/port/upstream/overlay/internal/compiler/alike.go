package compiler

import (
	"github.com/microsoft/TypeScript/tsc/internal/ast"
)

// alike compares two versions of a statement and finds that they mean the same to others although their texts differ.
// Only a difference in a block can be harmless: the result of a function depends on its return and yield expressions,
// on the names that these mention, and on what narrows or ends the flow of control before them.
type alike struct {
	program       *Program // of after
	before, after *ast.SourceFile
}

func (a alike) text(node *ast.Node, from *ast.SourceFile) string {
	return from.Text()[node.Pos():node.End()]
}

func childrenOf(node *ast.Node) []*ast.Node {
	var result []*ast.Node
	node.ForEachChild(func(child *ast.Node) bool {
		result = append(result, child)
		return false
	})
	return result
}

func (a alike) nodes(x, y *ast.Node) bool {
	if x.Kind != y.Kind {
		return false
	}
	if a.text(x, a.before) == a.text(y, a.after) || isInside(x) && isInside(y) {
		return true
	}
	if ast.IsBlock(x) {
		return a.blocks(x.Statements(), y.Statements())
	}
	xs, ys := childrenOf(x), childrenOf(y)
	if len(xs) == 0 || len(xs) != len(ys) {
		return false
	}
	atX, atY := x.Pos(), y.Pos()
	for i := range xs {
		// A child can lie before the last one, such as a type that belongs to several declarations.
		if xs[i].Pos() < atX || ys[i].Pos() < atY || a.before.Text()[atX:xs[i].Pos()] != a.after.Text()[atY:ys[i].Pos()] || !a.nodes(xs[i], ys[i]) {
			return false
		}
		atX, atY = xs[i].End(), ys[i].End()
	}
	return a.before.Text()[atX:x.End()] == a.after.Text()[atY:y.End()]
}

func (a alike) blocks(old, now []*ast.Node) bool {
	start, oldEnd, end := a.difference(old, now)
	if oldEnd-start == 1 && end-start == 1 && a.nodes(old[start], now[start]) {
		return true
	}
	names := make(map[string]bool)
	for i := start; i < oldEnd; i++ {
		if !a.harmless(old[i], names) {
			return false
		}
	}
	reached := make(map[int]bool)
	for i := start; i < end; i++ {
		reached[i] = true
		if !a.harmless(now[i], names) {
			return false
		}
	}
	for again := len(names) > 0; again; {
		again = false
		for i, statement := range now {
			if !reached[i] && mentions(statement, names) {
				reached[i] = true
				again = true
				if !a.harmless(statement, names) {
					return false
				}
			}
		}
	}
	return true
}

// difference returns where two lists of statements differ: from start to an end in each.
func (a alike) difference(old, now []*ast.Node) (start, oldEnd, end int) {
	same := func(x, y *ast.Node) bool {
		return x.Kind == y.Kind && a.text(x, a.before) == a.text(y, a.after)
	}
	for start < len(old) && start < len(now) && same(old[start], now[start]) {
		start++
	}
	oldEnd, end = len(old), len(now)
	for oldEnd > start && end > start && same(old[oldEnd-1], now[end-1]) {
		oldEnd--
		end--
	}
	return start, oldEnd, end
}

func mentions(node *ast.Node, names map[string]bool) bool {
	return node.ForEachChild(func(child *ast.Node) bool {
		return ast.IsIdentifier(child) && names[child.Text()] || mentions(child, names)
	})
}

// harmless reports whether a statement in a block can only matter to statements that mention a name that it declares,
// and adds these names.
func (a alike) harmless(statement *ast.Node, names map[string]bool) bool {
	switch statement.Kind {
	case ast.KindVariableStatement:
		list := statement.AsVariableStatement().DeclarationList
		if !ast.IsVarConstLike(list) && !ast.IsVarLet(list) {
			return false
		}
		var bind func(name *ast.Node)
		bind = func(name *ast.Node) {
			if name == nil {
				return
			}
			if ast.IsIdentifier(name) {
				names[name.Text()] = true
				return
			}
			for _, element := range name.Elements() {
				bind(element.Name())
			}
		}
		for _, declaration := range list.AsVariableDeclarationList().Declarations.Nodes {
			bind(declaration.Name())
		}
	case ast.KindFunctionDeclaration, ast.KindInterfaceDeclaration, ast.KindTypeAliasDeclaration:
		if statement.Name() == nil {
			return false
		}
		names[statement.Name().Text()] = true
	case ast.KindExpressionStatement:
		if expression := statement.Expression(); !ast.IsVoidExpression(expression) && !a.logs(expression) {
			return false
		}
	case ast.KindEmptyStatement:
	default:
		return false
	}
	return !statement.ForEachChild(hasEffect)
}

// hasEffect reports whether a node holds something that can narrow a variable or add to what a function yields.
func hasEffect(node *ast.Node) bool {
	if joinsFlow(node) {
		return true
	}
	switch node.Kind {
	case ast.KindYieldExpression, ast.KindPostfixUnaryExpression, ast.KindDeleteExpression:
		return true
	case ast.KindPrefixUnaryExpression:
		if operator := node.AsPrefixUnaryExpression().Operator; operator == ast.KindPlusPlusToken || operator == ast.KindMinusMinusToken {
			return true
		}
	case ast.KindBinaryExpression:
		if ast.IsAssignmentOperator(node.AsBinaryExpression().OperatorToken.Kind) {
			return true
		}
	case ast.KindForInStatement, ast.KindForOfStatement:
		return true
	}
	return node.ForEachChild(hasEffect)
}

// logs reports whether an expression is a call of the global console that only prints.
func (a alike) logs(expression *ast.Node) bool {
	if !ast.IsCallExpression(expression) || !ast.IsPropertyAccessExpression(expression.Expression()) {
		return false
	}
	object, method := expression.Expression().Expression(), expression.Expression().Name().Text()
	return ast.IsIdentifier(object) && object.Text() == "console" && a.program.consolePrints(method) && !declares(a.before.AsNode(), "console") && !declares(a.after.AsNode(), "console")
}

// consolePrints reports whether a method of the console has no effect on the types of a program: every declaration of it
// returns void. Any file can add an overload that is an assertion.
func (p *Program) consolePrints(method string) bool {
	found := false
	check := func(symbols ast.SymbolTable) bool {
		if symbol := symbols.Get("console"); symbol != nil {
			for _, declaration := range symbol.Declarations() {
				if !ast.IsVariableDeclaration(declaration) {
					return false
				}
				typeNode := declaration.Type()
				if typeNode == nil || !ast.IsTypeReferenceNode(typeNode) || !ast.IsIdentifier(typeNode.AsTypeReferenceNode().TypeName) ||
					typeNode.AsTypeReferenceNode().TypeName.Text() != "Console" {
					return false
				}
			}
		}
		symbol := symbols.Get("Console")
		if symbol == nil {
			return true
		}
		for _, declaration := range symbol.Declarations() {
			if !ast.IsInterfaceDeclaration(declaration) || declaration.AsInterfaceDeclaration().HeritageClauses != nil {
				return false
			}
		}
		member := symbol.Members().Get(method)
		if member == nil {
			return true
		}
		for _, declaration := range member.Declarations() {
			if !ast.IsMethodSignatureDeclaration(declaration) || declaration.Type() == nil || declaration.Type().Kind != ast.KindVoidKeyword {
				return false
			}
		}
		found = true
		return true
	}
	for _, file := range p.files {
		if !ast.IsExternalOrCommonJSModule(file) && !check(file.Locals) {
			return false
		}
		for _, name := range file.ModuleAugmentations {
			if ast.IsGlobalScopeAugmentation(name.Parent) && !check(name.Parent.Symbol().Exports()) {
				return false
			}
		}
	}
	return found
}

// declares reports whether something below a node declares a name.
func declares(node *ast.Node, name string) bool {
	return node.ForEachChild(func(child *ast.Node) bool {
		if ast.IsDeclaration(child) && child.Name() != nil && ast.IsIdentifier(child.Name()) && child.Name().Text() == name {
			return true
		}
		return declares(child, name)
	})
}
