package checker

import (
	"github.com/microsoft/TypeScript/tsc/internal/ast"
	"github.com/microsoft/TypeScript/tsc/internal/collections"
	"github.com/microsoft/TypeScript/tsc/internal/goosert/context"
)

// CheckAgain checks functions of a file that got new bodies after this checker had checked the file. It reports whether
// it found no error.
func (c *Checker) CheckAgain(file *ast.SourceFile, functions []*ast.Node) bool {
	c.ctx = context.Background()
	defer func() { c.ctx = nil }()
	for _, function := range functions {
		// Where variables are assigned to was worked out for a whole function or file at once.
		for node := function; node != nil; node = node.Parent {
			if ast.IsFunctionOrSourceFile(node) {
				c.nodeLinks.Get(node).flags &^= NodeCheckFlagsAssignmentsMarked
			}
			for _, symbol := range node.Locals().All() {
				*c.markedAssignmentSymbolLinks.Get(symbol) = MarkedAssignmentSymbolLinks{}
			}
		}
	}
	// Nodes around the new bodies can get other answers in the new control flow.
	c.memos.flows = newFlowMemos()
	links := c.sourceFileLinks.Get(file)
	links.typeChecked = false
	links.deferredNodes = collections.OrderedSet[*ast.Node]{}
	c.renamedBindingElementsInTypes = nil
	before := c.reports
	for _, function := range functions {
		if ast.IsFunctionExpressionOrArrowFunction(function) || ast.IsObjectLiteralExpression(function.Parent) {
			// What the expression around it means did not change.
			c.checkNodeDeferred(function)
		} else {
			c.checkSourceElement(function)
		}
	}
	c.checkDeferredNodes(file)
	c.checkUnusedRenamedBindingElements()
	c.produceDeferredDiagnostics()
	links.typeChecked = true
	return c.reports == before
}
