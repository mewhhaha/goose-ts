package checker

import (
	"github.com/microsoft/TypeScript/tsc/internal/ast"
	"github.com/microsoft/TypeScript/tsc/internal/core"
	"github.com/microsoft/TypeScript/tsc/internal/goosert/context"
)

// ArgumentsDecideFlow reports whether the arguments of a call that is a statement can decide what the code after it
// knows: if the function asserts something of a type that it infers, or if only some of its signatures assert or never
// return. See getEffectsSignature.
func (c *Checker) ArgumentsDecideFlow(call *ast.Node) bool {
	function := c.getTypeOfDottedName(call.Expression(), nil /*diagnostic*/)
	if function == nil {
		return false
	}
	signatures := c.getSignaturesOfType(c.getApparentType(function), SignatureKindCall)
	return (len(signatures) > 1 || len(signatures) == 1 && len(signatures[0].TypeParameters()) > 0) &&
		core.Some(signatures, c.hasTypePredicateOrNeverReturnType)
}

// DecidesFlow reports whether a call that is a statement can narrow a variable or never returns.
func (c *Checker) DecidesFlow(node *ast.Node) bool {
	c.ctx = context.Background()
	defer func() { c.ctx = nil }()
	before := c.reports
	return c.getEffectsSignature(node) != nil || c.reports != before
}
