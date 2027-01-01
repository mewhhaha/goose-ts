package checker

import (
	"github.com/microsoft/TypeScript/tsc/internal/ast"
	"github.com/microsoft/TypeScript/tsc/internal/goosert/words"
)

// A mapped type { [P in keyof T]: X } has properties with the names of those of T, and most of them are never looked at.
// So the type takes the layout of T, and a property is made when something asks for it, as for references to classes and
// interfaces. The symbols in the layout are those of T or of what T itself took them from, so they tell the names of the
// properties, but whether one is optional takes LazyState.isOptional.

// mappedOrigin says where the properties of such a mapped type come from.
type mappedOrigin struct {
	mapped        *Type // the mapped type itself
	modifiersType *Type
	modifiers     MappedTypeModifiers
	from          *LazyState // of modifiersType, or nil
}

// newMappedState returns the layout for a mapped type, or nil if its properties have to be made at once.
func (c *Checker) newMappedState(t *Type, modifiersType *Type, modifiers MappedTypeModifiers) *LazyState {
	if modifiersType.flags&TypeFlagsObject == 0 {
		return nil
	}
	resolved := c.resolveStructuredTypeMembers(modifiersType)
	if modifiersType.done != 2 {
		return nil // its members are not known yet
	}
	from := resolved.getLazyState()
	var layout *MemberLayout
	if from != nil {
		layout = from.layout
		if from.origin == nil && !layout.hasAllKeys(c) {
			return nil
		}
		layout = c.sortedLayout(layout)
	} else {
		if resolved.members == nil || resolved.members.Len() != len(resolved.properties) || modifiersType.objectFlags&(ObjectFlagsAnonymous|ObjectFlagsMapped) == 0 ||
			modifiersType.symbol != nil && modifiersType.symbol.Flags()&(ast.SymbolFlagsClass|ast.SymbolFlagsValueModule|ast.SymbolFlagsEnum) != 0 ||
			c.hasUnionName(resolved.properties) {
			return nil
		}
		layout = c.memberLayoutArena.New()
		layout.members = resolved.members
		if !inOrder(resolved.members, resolved.properties) {
			layout.members = tableOf(resolved.properties)
		}
		layout.sorted = layout
	}
	state := c.lazyStateArena.New()
	state.layout = layout
	state.origin = &mappedOrigin{mapped: t, modifiersType: modifiersType, modifiers: modifiers, from: from}
	return state
}

// sortedLayout returns the layout with the members in the order of declaration, which the properties of a mapped type have.
func (c *Checker) sortedLayout(l *MemberLayout) *MemberLayout {
	if l.sorted == nil {
		n := l.members.Len()
		properties := make([]*ast.Symbol, n)
		for i := range n {
			properties[i] = l.members.SymbolAt(i)
		}
		c.sortSymbols(properties)
		sorted := l
		if !inOrder(l.members, properties) {
			sorted = &MemberLayout{members: tableOf(properties)}
			sorted.sorted = sorted
		}
		words.Publish(&l.sorted, sorted)
	}
	return l.sorted
}

func inOrder(members ast.SymbolTable, properties []*ast.Symbol) bool {
	for i, symbol := range properties {
		if members.SymbolAt(i) != symbol {
			return false
		}
	}
	return true
}

func tableOf(properties []*ast.Symbol) ast.SymbolTable {
	members := ast.NewSymbolTableWithCapacity(len(properties))
	for _, symbol := range properties {
		members.Set(symbol.Name(), symbol)
	}
	return members
}

// hasAllKeys tells whether keyof gives the names of all members.
func (l *MemberLayout) hasAllKeys(c *Checker) bool {
	if l.allKeys == 0 {
		allKeys := uint32(1)
		for i := range l.members.Len() {
			symbol := l.members.SymbolAt(i)
			if getDeclarationModifierFlagsFromSymbol(symbol)&ast.ModifierFlagsNonPublicAccessibilityModifier != 0 ||
				symbol.CheckFlags()&ast.CheckFlagsHasInternalPrefix != 0 && symbol.ValueDeclaration() != nil && ast.IsPrivateIdentifierClassElementDeclaration(symbol.ValueDeclaration()) ||
				c.isNamedByUnion(symbol) {
				allKeys = 2
				break
			}
		}
		l.allKeys = allKeys
	}
	return l.allKeys == 1
}

func (c *Checker) hasUnionName(properties []*ast.Symbol) bool {
	for _, symbol := range properties {
		if c.isNamedByUnion(symbol) {
			return true
		}
	}
	return false
}

// isNamedByUnion tells whether a property has the union of several keys as its name: the members of two enums can have the
// same value. getLiteralTypeFromProperty gives no key for it, so { [P in keyof T]: X } does not have the property.
func (c *Checker) isNamedByUnion(symbol *ast.Symbol) bool {
	if symbol.Flags()&ast.SymbolFlagsTransient == 0 {
		return false // it has a declaration, and the name of that
	}
	links := c.knownLinksOf(symbol)
	if links == nil {
		return false
	}
	name := links.getNameType()
	return name != nil && name.flags&TypeFlagsUnion != 0
}

// isOptional tells whether the property for a symbol of the layout is optional.
func (l *LazyState) isOptional(symbol *ast.Symbol) bool {
	for l != nil && l.origin != nil {
		if l.origin.modifiers&MappedTypeModifiersIncludeOptional != 0 {
			return true
		}
		if l.origin.modifiers&MappedTypeModifiersExcludeOptional != 0 {
			return false
		}
		l = l.origin.from
	}
	return symbol.Flags()&ast.SymbolFlagsOptional != 0
}

// optionalMode reports how a mapped LazyState changes optionality:
// 0 = inherits optionality from layout symbols, 1 = all optional, 2 = all required.
func (l *LazyState) optionalMode() uint8 {
	for l != nil && l.origin != nil {
		if l.origin.modifiers&MappedTypeModifiersIncludeOptional != 0 {
			return 1
		}
		if l.origin.modifiers&MappedTypeModifiersExcludeOptional != 0 {
			return 2
		}
		l = l.origin.from
	}
	return 0
}

func (l *MemberLayout) getLayoutProps() []*ast.Symbol {
	if l.layoutProperties == nil {
		n := l.members.Len()
		props := make([]*ast.Symbol, n)
		for i := range n {
			props[i] = l.members.SymbolAt(i)
		}
		words.PublishSlice(&l.layoutProperties, props)
	}
	return l.layoutProperties
}

func (l *MemberLayout) getRequiredProps() []*ast.Symbol {
	if l.requiredDone != 2 {
		if words.Claim(&l.requiredDone) {
			var reqs []*ast.Symbol
			for i := range l.members.Len() {
				s := l.members.SymbolAt(i)
				if !isStaticPrivateIdentifierProperty(s) && s.Flags()&ast.SymbolFlagsOptional == 0 && s.CheckFlags()&ast.CheckFlagsPartial == 0 {
					reqs = append(reqs, s)
				}
			}
			l.requiredProps = reqs
			words.Finish(&l.requiredDone)
		} else {
			words.Await(&l.requiredDone)
		}
	}
	return l.requiredProps
}

// makeProperty makes the property for a symbol of the layout.
func (o *mappedOrigin) makeProperty(index int, symbol *ast.Symbol) *ast.Symbol {
	c := o.mapped.checker
	var modifiersProp *ast.Symbol
	if o.from != nil {
		if o.from.layout == o.mapped.AsStructuredType().lazy.layout {
			modifiersProp = o.modifiersType.AsStructuredType().getPropertyAt(index)
		} else {
			modifiersProp = c.getNamesakeOfObjectType(o.modifiersType, symbol)
		}
	} else if st := o.modifiersType.AsStructuredType(); st.members != nil && st.members == o.mapped.AsStructuredType().lazy.layout.members {
		modifiersProp = st.members.SymbolAt(index)
	} else {
		modifiersProp = c.getNamesakeOfObjectType(o.modifiersType, symbol)
	}
	keyType := c.getLiteralTypeFromProperty(modifiersProp, TypeFlagsStringOrNumberLiteralOrUnique, false /*includeNonPublic*/)
	return c.newMappedProperty(o.mapped, o.modifiers, symbol.Name(), keyType, keyType, modifiersProp, true /*linkDeclarations*/)
}

func (c *Checker) newMappedProperty(t *Type, modifiers MappedTypeModifiers, name string, keyType *Type, nameType *Type, modifiersProp *ast.Symbol, linkDeclarations bool) *ast.Symbol {
	isOptional := modifiers&MappedTypeModifiersIncludeOptional != 0 || modifiers&MappedTypeModifiersExcludeOptional == 0 && modifiersProp != nil && modifiersProp.Flags()&ast.SymbolFlagsOptional != 0
	isReadonly := modifiers&MappedTypeModifiersIncludeReadonly != 0 || modifiers&MappedTypeModifiersExcludeReadonly == 0 && modifiersProp != nil && c.isReadonlySymbol(modifiersProp)
	flags, checkFlags := ast.SymbolFlagsProperty, ast.CheckFlagsMapped
	if isOptional {
		flags |= ast.SymbolFlagsOptional
	}
	if isReadonly {
		checkFlags |= ast.CheckFlagsReadonly
	}
	if modifiersProp != nil {
		checkFlags |= modifiersProp.CheckFlags() & ast.CheckFlagsLate
		if c.strictNullChecks && !isOptional && modifiersProp.Flags()&ast.SymbolFlagsOptional != 0 {
			checkFlags |= ast.CheckFlagsStripOptional
		}
	}
	prop, _, extra := c.newWholeMappedSymbol(flags, name)
	prop.SetCheckFlags(checkFlags)
	extra.containingType = t
	extra.nameType = nameType
	extra.mapped.keyType = keyType
	if modifiersProp != nil {
		extra.mapped.syntheticOrigin = modifiersProp
		if linkDeclarations {
			prop.SetDeclarations(modifiersProp.Declarations())
		}
	}
	return prop
}

// isOptionalInLayout tells whether a property of a type that getLayoutPropertiesOfType gave is optional.
func (c *Checker) isOptionalInLayout(t *Type, symbol *ast.Symbol) bool {
	return c.mappedStateOfType(t).isOptional(symbol)
}

// mappedStateOfType returns the state of a mapped type that takes its layout from another type.
func (c *Checker) mappedStateOfType(t *Type) *LazyState {
	t = c.getReducedApparentType(t)
	if t.flags&TypeFlagsObject != 0 && t.objectFlags&ObjectFlagsMapped != 0 {
		return c.resolveStructuredTypeMembers(t).lazy
	}
	return nil
}
