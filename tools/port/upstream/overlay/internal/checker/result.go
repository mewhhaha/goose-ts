package checker

import (
	"slices"
	"strconv"
	"strings"

	"github.com/microsoft/TypeScript/tsc/internal/ast"
	"github.com/microsoft/TypeScript/tsc/internal/goosert/context"
)

// Result is what a function without a written result type returned before it got another body.
type Result struct {
	signature *Signature
	function  *ast.Node
	t         *Type
	text      string
}

// ResultOf returns the inferred result of a function, or nil if it is not one that Keeps can compare.
func (c *Checker) ResultOf(function *ast.Node) *Result {
	c.ctx = context.Background()
	signature := c.getSignatureFromDeclaration(function)
	if len(function.Symbol().Declarations()) != 1 || c.getTypePredicateOfSignature(signature) != nil {
		return nil
	}
	t := c.getReturnTypeOfSignature(signature)
	d := &describer{c: c, roots: []*ast.Node{function}}
	d.describe(t, describeDepth)
	if d.failed {
		return nil
	}
	return &Result{signature, function, t, d.out.String()}
}

// Forget makes the checker infer the result anew, once the function has its other body.
func (r *Result) Forget(c *Checker) {
	r.signature.resolvedReturnType = nil
	r.signature.setResolvedTypePredicate(c, nil)
}

// Restore makes the result what it was. That is for a function that kept its body.
func (r *Result) Restore() { r.signature.resolvedReturnType = r.t }

// Keeps reports whether the function returns the same type as before, or one that is made of the same types, without an
// error in finding that out.
func (r *Result) Keeps(c *Checker) bool {
	c.ctx = context.Background()
	before := c.reports
	t := c.getReturnTypeOfSignature(r.signature)
	if c.getTypePredicateOfSignature(r.signature) != nil {
		return false
	}
	d := &describer{c: c, roots: []*ast.Node{r.function}}
	d.describe(t, describeDepth)
	c.reportDeferred()
	return !d.failed && c.reports == before && d.out.String() == r.text
}

// describer writes what can be seen of a type, so that two types with the same text cannot be told apart. It only knows
// few kinds of types that are made for each expression or declaration, and only looks into those from below some nodes:
// object literals and types like them, functions, and arrays and unions of these. Any other type is known by its number.
type describer struct {
	c      *Checker
	roots  []*ast.Node
	out    strings.Builder
	around []*Type
	failed bool
}

// Types that go on for longer than this are not compared.
const describeDepth, describeLength = 20, 1 << 15

func (d *describer) number(value uint32) {
	d.out.WriteString(strconv.FormatUint(uint64(value), 32))
	d.out.WriteByte(' ')
}

func (d *describer) isLocal(symbol *ast.Symbol) bool {
	return symbol != nil && slices.ContainsFunc(symbol.Declarations(), func(node *ast.Node) bool {
		return ast.FindAncestor(node, func(node *ast.Node) bool { return slices.Contains(d.roots, node) }) != nil
	})
}

func (d *describer) list(types []*Type, depth int) {
	d.number(uint32(len(types)))
	for _, t := range types {
		d.describe(t, depth-1)
	}
}

func (d *describer) describe(t *Type, depth int) {
	const kinds = ObjectFlagsObjectTypeKindMask | ObjectFlagsInstantiated | ObjectFlagsObjectLiteral | ObjectFlagsObjectLiteralPatternWithComputedProperties |
		ObjectFlagsJsxAttributes | ObjectFlagsJSLiteral | ObjectFlagsFreshLiteral | ObjectFlagsArrayLiteral | ObjectFlagsContainsWideningType |
		ObjectFlagsContainsObjectOrArrayLiteral | ObjectFlagsNonInferrableType | ObjectFlagsContainsSpread | ObjectFlagsObjectRestType
	if depth == 0 || d.out.Len() > describeLength {
		d.failed = true
	}
	if d.failed {
		return
	}
	if i := slices.Index(d.around, t); i >= 0 {
		d.out.WriteByte('^')
		d.number(uint32(i))
		return
	}
	alias := func() {
		if t.alias == nil {
			d.out.WriteByte('-')
			return
		}
		d.number(uint32(ast.GetSymbolId(t.alias.symbol)))
		d.list(t.alias.typeArguments, depth)
	}
	d.around = append(d.around, t)
	defer func() { d.around = d.around[:len(d.around)-1] }()
	switch {
	case t.flags&TypeFlagsUnion != 0 && t.flags&(TypeFlagsBoolean|TypeFlagsEnumLike) == 0:
		d.out.WriteByte('|')
		d.number(uint32(t.flags))
		alias()
		d.list(t.Types(), depth)
	case t.flags&TypeFlagsObject == 0:
		d.out.WriteByte('#')
		d.number(uint32(t.id))
	case t.objectFlags&ObjectFlagsReference != 0 && t.objectFlags&ObjectFlagsClassOrInterface == 0 && t.Target() != t:
		d.out.WriteByte('<')
		d.number(uint32(t.objectFlags & kinds))
		alias()
		d.number(uint32(t.Target().id))
		d.list(d.c.getTypeArguments(t), depth)
	case t.objectFlags&ObjectFlagsAnonymous != 0 && t.objectFlags&ObjectFlagsInstantiated == 0 && d.isLocal(t.symbol) &&
		t.symbol.Flags()&(ast.SymbolFlagsObjectLiteral|ast.SymbolFlagsFunction|ast.SymbolFlagsMethod|ast.SymbolFlagsTypeLiteral) != 0:
		d.out.WriteByte('{')
		d.number(uint32(t.objectFlags & kinds))
		d.number(uint32(t.symbol.Flags()))
		alias()
		d.object(t, depth)
	default:
		d.out.WriteByte('#')
		d.number(uint32(t.id))
	}
}

func (d *describer) object(t *Type, depth int) {
	c := d.c
	if len(c.getIndexInfosOfType(t)) > 0 || len(c.getSignaturesOfType(t, SignatureKindConstruct)) > 0 || t.symbol.Flags()&ast.SymbolFlagsFunction != 0 && t.symbol.Exports().Len() > 0 {
		d.failed = true
		return
	}
	calls := c.getSignaturesOfType(t, SignatureKindCall)
	d.number(uint32(len(calls)))
	for _, s := range calls {
		if len(s.TypeParameters()) > 0 || s.ThisParameter() != nil || c.getTypePredicateOfSignature(s) != nil {
			d.failed = true
			return
		}
		d.number(uint32(s.Flags()))
		d.number(uint32(s.minArgumentCount))
		d.symbols(s.parameters, depth)
		d.describe(c.getReturnTypeOfSignature(s), depth-1)
	}
	d.symbols(c.getPropertiesOfType(t), depth)
}

func (d *describer) symbols(symbols []*ast.Symbol, depth int) {
	d.number(uint32(len(symbols)))
	for _, symbol := range symbols {
		if symbol.Flags()&ast.SymbolFlagsAccessor != 0 {
			d.failed = true
		}
		if d.failed {
			return
		}
		d.out.WriteString(symbol.Name())
		d.out.WriteByte(' ')
		d.number(uint32(symbol.Flags()))
		d.number(uint32(symbol.CheckFlags()))
		d.number(uint32(getDeclarationModifierFlagsFromSymbol(symbol)))
		d.describe(d.c.getTypeOfSymbol(symbol), depth-1)
	}
}
