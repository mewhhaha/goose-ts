package checker

import "github.com/microsoft/TypeScript/tsc/internal/ast"

// settleContext computes the contextual type of an expression whose own type does not depend on it. Types that refer to
// each other get what is known where they are first asked for, so upstream's answers need this as early as upstream asks.
func (c *Checker) settleContext(node *ast.Node) {
	if node.Kind == ast.KindObjectLiteralExpression || node.Kind == ast.KindArrayLiteralExpression {
		return // The check of the literal did it.
	}
	parent := node.Parent
	if n := len(c.contextualInfos); n != 0 {
		info := &c.contextualInfos[n-1]
		switch parent.Kind {
		case ast.KindPropertyAssignment, ast.KindShorthandPropertyAssignment:
			if info.hasApparent && info.node == parent.Parent && (info.apparent == nil || parent.Name().Kind == ast.KindIdentifier && c.settleProperty(info.apparent, parent.Name().Text(), node)) {
				return
			}
		case ast.KindArrayLiteralExpression:
			// All elements of an array have the same contextual type.
			if info.hasApparent && info.node == parent && (info.apparent == nil || node != parent.Elements()[0] && c.isArrayType(info.apparent)) {
				return
			}
		}
	}
	if !c.isConstContext(node) && !isTypeAssertion(node) {
		c.instantiateContextualType(c.getContextualType(node, ContextFlagsNone), node, ContextFlagsNone)
	}
}

// noteApparentContext keeps what getApparentTypeOfContextualType returned for the literal that is being checked.
func (c *Checker) noteApparentContext(t *Type) {
	info := &c.contextualInfos[len(c.contextualInfos)-1]
	info.apparent = t
	info.hasApparent = true
}

// settleProperty does the work of settleContext for a property of an apparent contextual type if the type of that property
// is known already, and otherwise returns false.
func (c *Checker) settleProperty(t *Type, name string, node *ast.Node) bool {
	if t.flags&TypeFlagsUnion != 0 {
		for _, u := range t.Types() {
			if propType, ok := c.settledPropertyType(u, name); !ok || propType != nil && c.maybeTypeOfKind(propType, TypeFlagsInstantiable) {
				return false
			}
		}
		return true
	}
	propType, ok := c.settledPropertyType(t, name)
	if ok && propType != nil && c.maybeTypeOfKind(propType, TypeFlagsInstantiable) && !isTypeAssertion(node) {
		c.instantiateContextualType(propType, node, ContextFlagsNone)
	}
	return ok
}

func (c *Checker) settledPropertyType(t *Type, name string) (*Type, bool) {
	if t.flags&TypeFlagsObject == 0 {
		return nil, t.flags&(TypeFlagsIntersection|TypeFlagsInstantiable) == 0
	}
	if t.objectFlags&ObjectFlagsMembersResolved == 0 || t.objectFlags&ObjectFlagsMapped != 0 && c.isGenericMappedType(t) {
		return nil, false
	}
	prop := t.AsStructuredType().getMember(name)
	if prop == nil {
		return nil, true
	}
	links := c.linksOf(prop)
	return links.resolvedType, links.resolvedType != nil
}
