package checker

import (
	"slices"

	"github.com/microsoft/TypeScript/tsc/internal/ast"
	"github.com/microsoft/TypeScript/tsc/internal/collections"
	"github.com/microsoft/TypeScript/tsc/internal/goosert/context"
	"github.com/microsoft/TypeScript/tsc/internal/goosert/words"
)

// ForgetBody drops what the checker found out about the body of a function, which can be a new one, and about where the
// variables around it are assigned to: that was worked out for a whole function or file at once. It reports
// whether that is possible, see Forget.
func (c *Checker) ForgetBody(function *ast.Node) bool {
	c.ForgetAssignments(function)
	return c.Forget(function.Body())
}

func (c *Checker) ForgetAssignments(node *ast.Node) {
	for ; node != nil; node = node.Parent {
		if ast.IsFunctionOrSourceFile(node) {
			if links := c.nodeLinks.TryGet(node); links != nil {
				links.flags &^= NodeCheckFlagsAssignmentsMarked
			}
		}
		for _, symbol := range node.Locals().All() {
			forget(&c.markedAssignmentSymbolLinks.LinkStore, words.Of(symbol)>>1)
		}
	}
}

// CheckAgain checks statements and functions of a file after Reopen and Forget or ForgetBody.
// The errors are then those that the checker has of this file.
func (c *Checker) CheckAgain(file *ast.SourceFile, statements []*ast.Node, functions []*ast.Node) {
	c.ctx = context.Background()
	links := c.sourceFileLinks.Get(file)
	c.renamedBindingElementsInTypes = nil
	c.checkGrammarSourceFile(file)
	c.checkSourceElements(statements)
	for _, function := range functions {
		if ast.IsFunctionExpressionOrArrowFunction(function) || ast.IsObjectLiteralExpression(function.Parent) {
			// What the expression around it means did not change.
			c.checkNodeDeferred(function)
		} else {
			c.checkSourceElement(function)
		}
	}
	c.checkDeferredNodes(file)
	if ast.IsExternalOrCommonJSModule(file) {
		c.moduleLinksOf(c.getSymbolOfDeclaration(file.AsNode())).exportsChecked = false
		c.checkExternalModuleExports(file.AsNode())
	}
	c.checkUnusedRenamedBindingElements()
	c.produceDeferredDiagnostics()
	c.reportedUnreachableNodes.Clear()
	links.typeChecked = true
}

// Reopen prepares a file that was checked for CheckAgain. It must come before anything asks for a type of what the checker
// forgot: that can already leave functions for the end of the check. Where variables are assigned to is worked out anew.
func (c *Checker) Reopen(file *ast.SourceFile) {
	c.memos.clearDerived()
	c.condCache = nil
	c.optionalTypes = nil
	if c.nameResolver != nil {
		c.nameResolver.ResetScopeCache()
	}
	links := c.sourceFileLinks.Get(file)
	links.jsxFragmentType = nil
	if links.typeChecked {
		links.typeChecked = false
		links.deferredNodes = collections.OrderedSet[*ast.Node]{}
	}
	if links := c.nodeLinks.TryGet(file.AsNode()); links != nil {
		links.flags &^= NodeCheckFlagsAssignmentsMarked
	}
}

// PlaceFiles tells the checker about files that were added at the end of the program's list. The order says where they
// belong. Between two others, that is directly behind the first.
func (c *Checker) PlaceFiles(files []*ast.SourceFile, order []int32, added []int32) {
	const room = 1 << 20
	c.files = files
	c.fileIndexMap = make(map[*ast.SourceFile]int, len(files))
	for i, file := range files {
		c.fileIndexMap[file] = i * room
	}
	last := 0
	for _, at := range order {
		if slices.Contains(added, at) {
			last++
			c.fileIndexMap[files[at]] = last
		} else {
			last = int(at) * room
		}
	}
}

// GetAllErrors returns what the checker found since StartAgain.
func (c *Checker) GetAllErrors() []*ast.Diagnostic { return c.diagnostics.GetDiagnostics() }
