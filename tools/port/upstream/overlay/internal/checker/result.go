package checker

import (
	"github.com/microsoft/TypeScript/tsc/internal/ast"
	"github.com/microsoft/TypeScript/tsc/internal/goosert/context"
)

// Result is what a function without a written result type returned before it got another body.
type Result struct {
	signature *Signature
	t         *Type
}

const resultDepth = 6

// ResultOf returns the inferred result of a function, or nil if it is not one that KeepsResults can compare. Everything in
// it is resolved now, because that would no longer work with another body.
func (c *Checker) ResultOf(function *ast.Node) *Result {
	c.ctx = context.Background()
	defer func() { c.ctx = nil }()
	signature := c.getSignatureFromDeclaration(function)
	if len(function.Symbol().Declarations()) != 1 || c.getTypePredicateOfSignature(signature) != nil {
		return nil
	}
	t := c.getReturnTypeOfSignature(signature)
	if !(&comparison{c, function}).types(t, t, resultDepth) {
		return nil
	}
	return &Result{signature, t}
}

// Forget makes the checker infer the result anew, once the function has its other body.
func (r *Result) Forget(c *Checker) {
	r.signature.resolvedReturnType = nil
	r.signature.setResolvedTypePredicate(c, nil)
}

// KeepsResults reports whether functions return the same type as before, or one that is made of the same types, without
// an error in finding that out.
func (c *Checker) KeepsResults(results []*Result) bool {
	c.ctx = context.Background()
	defer func() { c.ctx = nil }()
	before := c.reports
	for _, old := range results {
		t := c.getReturnTypeOfSignature(old.signature)
		if c.getTypePredicateOfSignature(old.signature) != nil || !(&comparison{c, nil}).types(old.t, t, resultDepth) {
			return false
		}
	}
	return c.reports == before
}

// comparison finds whether nothing can tell two types apart. It knows few kinds of types that are made for each
// expression: object literals, functions, and arrays and unions of these. With a function to resolve, it compares a type
// with itself, to look at everything that was made of expressions in this function.
type comparison struct {
	*Checker
	resolve *ast.Node
}

func (c *comparison) types(x, y *Type, depth int) bool {
	const kinds = ObjectFlagsObjectTypeKindMask | ObjectFlagsInstantiated | ObjectFlagsObjectLiteral | ObjectFlagsObjectLiteralPatternWithComputedProperties |
		ObjectFlagsJsxAttributes | ObjectFlagsJSLiteral | ObjectFlagsFreshLiteral | ObjectFlagsArrayLiteral | ObjectFlagsContainsWideningType |
		ObjectFlagsContainsObjectOrArrayLiteral | ObjectFlagsNonInferrableType | ObjectFlagsContainsSpread | ObjectFlagsObjectRestType
	if x == y && c.resolve == nil {
		return true
	}
	if depth == 0 || x.flags != y.flags {
		return false
	}
	all := func(xs, ys []*Type) bool {
		if len(xs) != len(ys) {
			return false
		}
		for i := range xs {
			if !c.types(xs[i], ys[i], depth-1) {
				return false
			}
		}
		return true
	}
	if x.flags&TypeFlagsUnion != 0 {
		return x.alias == y.alias && all(x.Types(), y.Types())
	}
	if x.flags&TypeFlagsObject == 0 || x.objectFlags&(ObjectFlagsAnonymous|ObjectFlagsReference) == 0 {
		return x == y
	}
	if x.objectFlags&kinds != y.objectFlags&kinds || x.alias != y.alias {
		return false
	}
	if x.objectFlags&ObjectFlagsReference != 0 {
		if x == y && x.objectFlags&ObjectFlagsClassOrInterface != 0 {
			return true
		}
		return x.Target() == y.Target() && all(c.getTypeArguments(x), c.getTypeArguments(y))
	}
	if x == y && (x.symbol == nil || ast.FindAncestor(x.symbol.ValueDeclaration(), func(node *ast.Node) bool { return node == c.resolve }) == nil) {
		return true
	}
	if x.symbol == nil || y.symbol == nil || x.symbol.Flags() != y.symbol.Flags() ||
		x.symbol.Flags()&(ast.SymbolFlagsObjectLiteral|ast.SymbolFlagsFunction|ast.SymbolFlagsMethod) == 0 || x.objectFlags&ObjectFlagsInstantiated != 0 {
		return x == y
	}
	if len(c.getIndexInfosOfType(x))+len(c.getIndexInfosOfType(y)) > 0 ||
		len(c.getSignaturesOfType(x, SignatureKindConstruct))+len(c.getSignaturesOfType(y, SignatureKindConstruct)) > 0 {
		return false
	}
	calls, others := c.getSignaturesOfType(x, SignatureKindCall), c.getSignaturesOfType(y, SignatureKindCall)
	if len(calls) != len(others) {
		return false
	}
	for i := range calls {
		if !c.signatures(calls[i], others[i], depth) {
			return false
		}
	}
	return c.symbols(c.getPropertiesOfType(x), c.getPropertiesOfType(y), depth)
}

func (c *comparison) signatures(x, y *Signature, depth int) bool {
	return x.Flags() == y.Flags() && len(x.TypeParameters())+len(y.TypeParameters()) == 0 && x.ThisParameter() == nil && y.ThisParameter() == nil &&
		x.minArgumentCount == y.minArgumentCount && c.symbols(x.parameters, y.parameters, depth) &&
		c.getTypePredicateOfSignature(x) == nil && c.getTypePredicateOfSignature(y) == nil &&
		c.types(c.getReturnTypeOfSignature(x), c.getReturnTypeOfSignature(y), depth-1)
}

func (c *comparison) symbols(xs, ys []*ast.Symbol, depth int) bool {
	if len(xs) != len(ys) {
		return false
	}
	for i := range xs {
		if xs[i].Name() != ys[i].Name() || xs[i].Flags() != ys[i].Flags() || xs[i].CheckFlags() != ys[i].CheckFlags() || xs[i].Flags()&ast.SymbolFlagsAccessor != 0 ||
			!c.types(c.getTypeOfSymbol(xs[i]), c.getTypeOfSymbol(ys[i]), depth-1) {
			return false
		}
	}
	return true
}
