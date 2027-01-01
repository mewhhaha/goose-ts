package checker

import "github.com/microsoft/TypeScript/tsc/internal/ast"

// isUsedInSignature reports whether a signature refers to the name that a binding element in one of its parameters gives,
// such as alias in ({ name: alias }: Named, other: typeof alias) => void. Upstream looks at what it noted for each name
// that it ever resolved. Here that is only noted for the options that ask for more, as every name would take longer.
func (c *Checker) isUsedInSignature(element *ast.Node) bool {
	symbol := c.getSymbolOfDeclaration(element)
	text := element.Name().Text()
	var visit func(node *ast.Node) bool
	visit = func(node *ast.Node) bool {
		if node.Kind != ast.KindIdentifier {
			return node.ForEachChild(visit)
		}
		if node.Text() != text || node == element.Name() {
			return false
		}
		whole := node
		for whole.Parent.Kind == ast.KindQualifiedName && whole.Parent.AsQualifiedName().Left == whole {
			whole = whole.Parent
		}
		return (ast.IsTypeQueryNode(whole.Parent) || ast.IsExpressionNode(node)) &&
			c.resolveEntityName(node, ast.SymbolFlagsValue, true /*ignoreErrors*/, true /*dontResolveAlias*/, nil) == symbol
	}
	return visit(ast.GetContainingFunction(element))
}
