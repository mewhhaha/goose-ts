package checker

import (
	"github.com/microsoft/TypeScript/tsc/internal/ast"
	"github.com/microsoft/TypeScript/tsc/internal/goosert/words"
)

// Half of all instantiations give back the type they were asked for, because none of the type parameters in it is one
// that the mapper maps. That shows only after a walk through the whole type. So types and mappers keep which type
// parameters they are about, each as one of 29 bits. Two parameters can share a bit, and then the walk is made. In the same
// way, inference skips the types without a type parameter that it looks for.
const (
	variableBits   uint32 = 1<<29 - 1
	variablesAlias uint32 = 1 << 29 // whether arguments of an alias have other type parameters than the bits say
	variablesKept  uint32 = 1 << 30 // whether a mapper without any of the bits is known to give back the same type
	variablesSeen  uint32 = 1 << 31 // whether the bits are known
)

// variableBitOf returns the bit of a type parameter. Mapped types backwards look for other types.
func variableBitOf(t *Type) uint32 {
	if t.flags&TypeFlagsTypeParameter == 0 {
		return variableBits
	}
	return identityBitOf(t)
}

// identityBitOf returns a bit for a type that a target led to. Whoever looks for one that is no type parameter looks for
// all bits.
func identityBitOf(t *Type) uint32 {
	b := (uint32(t.id) * 2654435761) >> 27
	if b >= 29 {
		b -= 29
	}
	return uint32(1) << (b & 31)
}

// variablesOf returns the bits for a type, or 0 if they are not known yet.
func (c *Checker) variablesOf(t *Type) uint32 {
	if t.variables&variablesSeen != 0 {
		return t.variables
	}
	return c.askVariables(t)
}

func (c *Checker) askVariables(t *Type) uint32 {
	// Asking again helps only after another list of type parameters became known. Until then the type keeps how many
	// there were, or types within types would be asked many times over.
	if t.variables == c.parameterLists+1 {
		return 0
	}
	if result := c.findVariables(t); result != 0 {
		t.variables = result
		return result
	}
	t.variables = c.parameterLists + 1
	return 0
}

func (c *Checker) findVariables(t *Type) uint32 {
	const none = variablesSeen | variablesKept
	const any = variablesSeen | variableBits
	if t.flags&TypeFlagsTypeParameter != 0 {
		if getNonDistributedTypeParameter(t) != t {
			return any
		}
		return none | variableBitOf(t)
	}
	if !c.couldContainTypeVariablesWorker(t) && len(t.alias.TypeArguments()) == 0 {
		return none
	}
	switch {
	case t.flags&TypeFlagsObject != 0:
		if t.objectFlags&(ObjectFlagsReference|ObjectFlagsAnonymous|ObjectFlagsMapped) == 0 || t.objectFlags&ObjectFlagsNoOuterTypeParameters != 0 {
			return none
		}
		if t.objectFlags&ObjectFlagsReverseMapped != 0 {
			return any
		}
		var declaration *ast.Node
		switch {
		case t.objectFlags&ObjectFlagsReference != 0:
			declaration = t.AsTypeReference().node
			if declaration == nil {
				result := c.variablesOfAll(none, t.AsTypeReference().resolvedTypeArguments)
				// An instantiation does not look at the alias, see instantiateTypeWorker, but inference does.
				if alias := c.variablesOfAll(variablesSeen, t.alias.TypeArguments()); result != 0 && (alias == 0 || alias&^result&(variableBits|variablesAlias) != 0) {
					result |= variablesAlias
				}
				return result
			}
			key := words.Of(declaration)
			if memo := &c.memos.outerParams[key*0x9e3779b1>>(32-outerParamsMemoBits)]; memo.key == key {
				mapper := t.AsObjectType().mapper
				kept := t.alias == nil && mapper != nil && t.objectFlags&ObjectFlagsInstantiated != 0 && t.objectFlags&ObjectFlagsSingleSignatureType == 0
				return c.variablesOfMapped(memo.typeParameters, mapper, t.alias, kept)
			}
		case t.objectFlags&ObjectFlagsInstantiationExpressionType != 0:
			declaration = t.AsInstantiationExpressionType().node
		default:
			target := t
			if t.objectFlags&ObjectFlagsInstantiated != 0 {
				target = t.Target()
			}
			key := words.Of(target)
			if memo := &c.memos.outerParams[key*0x9e3779b1>>(32-outerParamsMemoBits)]; memo.key == key {
				mapper := t.AsObjectType().mapper
				kept := t.alias == nil && mapper != nil && t.objectFlags&ObjectFlagsInstantiated != 0 && t.objectFlags&ObjectFlagsSingleSignatureType == 0
				return c.variablesOfMapped(memo.typeParameters, mapper, t.alias, kept)
			}
			declaration = t.symbol.Declarations()[0]
		}
		links := c.typeNodeLinks.Get(declaration)
		if links.getOuterTypeParameters() == nil {
			return 0
		}
		mapper := t.AsObjectType().mapper
		kept := t.alias == nil && mapper != nil && t.objectFlags&ObjectFlagsInstantiated != 0 && t.objectFlags&ObjectFlagsSingleSignatureType == 0
		return c.variablesOfMapped(links.getOuterTypeParameters(), mapper, t.alias, kept)
	case t.flags&TypeFlagsConditional != 0:
		return c.variablesOfMapped(t.AsConditionalType().root.outerTypeParameters, t.AsConditionalType().mapper, t.alias, false)
	case t.flags&TypeFlagsUnionOrIntersection != 0:
		types := t.Types()
		if t.flags&TypeFlagsUnion != 0 {
			if origin := t.AsUnionType().origin; origin != nil && origin.flags&TypeFlagsUnionOrIntersection != 0 {
				types = origin.Types()
			}
		}
		base := variablesSeen
		if t.alias == nil {
			base = none
		}
		return c.variablesOfAll(c.variablesOfAll(base, types), t.alias.TypeArguments())
	case t.flags&TypeFlagsTemplateLiteral != 0:
		return c.variablesOfAll(variablesSeen, t.Types())
	case t.flags&TypeFlagsIndexedAccess != 0:
		return c.variablesOfAll(joinVariables(joinVariables(variablesSeen, c.variablesOf(t.AsIndexedAccessType().objectType)),
			c.variablesOf(t.AsIndexedAccessType().indexType)), t.alias.TypeArguments())
	}
	return any
}

func joinVariables(a uint32, b uint32) uint32 {
	if a == 0 || b == 0 {
		return 0
	}
	return a&b&variablesKept | (a|b)&^variablesKept
}

func (c *Checker) variablesOfAll(result uint32, types []*Type) uint32 {
	for _, t := range types {
		result = joinVariables(result, c.variablesOf(t))
	}
	return result
}

// variablesOfMapped is for a type that is made anew from the types that its mapper has for some type parameters.
func (c *Checker) variablesOfMapped(typeParameters []*Type, mapper *TypeMapper, alias *TypeAlias, kept bool) uint32 {
	if mapper != nil && !mapper.isPlain() {
		return variablesSeen | variableBits
	}
	result := variablesSeen
	if kept {
		result |= variablesKept
	}
	for _, t := range typeParameters {
		if declared := getNonDistributedTypeParameter(t); declared != t {
			// Conditional types ask a mapper for the distributed type parameter, others for the declared one.
			result = (result | variableBitOf(t)) &^ variablesKept
			t = declared
		}
		if mapper != nil {
			t = mapper.Map(t)
		}
		result = joinVariables(result, c.variablesOf(t))
	}
	return c.variablesOfAll(result, alias.TypeArguments())
}

// isPlain reports whether asking a mapper for a type does nothing else.
func (m *TypeMapper) isPlain() bool {
	switch m.kind {
	case TypeMapperKindSimple, TypeMapperKindPair, TypeMapperKindTriple, TypeMapperKindQuad, TypeMapperKindArray, TypeMapperKindArrayToSingle:
		return true
	case TypeMapperKindMerged:
		merged := castTypeMapper[MergedTypeMapper](m, TypeMapperKindMerged)
		return merged.m1.isPlain() && merged.m2.isPlain()
	case TypeMapperKindComposite:
		// This gives a mapped type a type parameter of its own.
		composite := castTypeMapper[CompositeTypeMapper](m, TypeMapperKindComposite)
		return composite.m1.kind == TypeMapperKindSimple && composite.m2.isPlain() &&
			castTypeMapper[SimpleTypeMapper](composite.m1, TypeMapperKindSimple).target.flags&TypeFlagsTypeParameter != 0
	}
	return false
}

func bitsOfAll(types []*Type) uint32 {
	var result uint32
	for _, t := range types {
		result |= variableBitOf(t)
	}
	return result
}

// leadsNowhere reports whether inference has nothing to find in a target.
func (c *Checker) leadsNowhere(n *InferenceState, target *Type) bool {
	if v := c.variablesOf(target); v == 0 || v&(n.wanted|variablesAlias) != 0 {
		return false
	}
	n.reached |= target.variables & variableBits
	return true
}

// variablesOfMapper returns the bits of the type parameters that a mapper maps.
func variablesOfMapper(m *TypeMapper) uint32 {
	if m.variables == 0 {
		m.variables = findMapperVariables(m)
	}
	return m.variables
}

func findMapperVariables(m *TypeMapper) uint32 {
	result := variablesSeen
	switch m.kind {
	case TypeMapperKindSimple:
		result |= variableBitOf(castTypeMapper[SimpleTypeMapper](m, TypeMapperKindSimple).source)
	case TypeMapperKindPair:
		p := castTypeMapper[PairTypeMapper](m, TypeMapperKindPair)
		result |= variableBitOf(p.s0) | variableBitOf(p.s1)
	case TypeMapperKindTriple:
		tr := castTypeMapper[TripleTypeMapper](m, TypeMapperKindTriple)
		result |= variableBitOf(tr.s0) | variableBitOf(tr.s1) | variableBitOf(tr.s2)
	case TypeMapperKindQuad:
		q := castTypeMapper[QuadTypeMapper](m, TypeMapperKindQuad)
		result |= variableBitOf(q.s0) | variableBitOf(q.s1) | variableBitOf(q.s2) | variableBitOf(q.s3)
	case TypeMapperKindArray:
		result |= bitsOfAll(castTypeMapper[ArrayTypeMapper](m, TypeMapperKindArray).sources)
	case TypeMapperKindArrayToSingle:
		result |= bitsOfAll(castTypeMapper[ArrayToSingleTypeMapper](m, TypeMapperKindArrayToSingle).sources)
	case TypeMapperKindDeferred:
		result |= bitsOfAll(castTypeMapper[DeferredTypeMapper](m, TypeMapperKindDeferred).sources)
	case TypeMapperKindMerged:
		merged := castTypeMapper[MergedTypeMapper](m, TypeMapperKindMerged)
		result |= variablesOfMapper(merged.m1) | variablesOfMapper(merged.m2)
	case TypeMapperKindComposite:
		composite := castTypeMapper[CompositeTypeMapper](m, TypeMapperKindComposite)
		result |= variablesOfMapper(composite.m1) | variablesOfMapper(composite.m2)
	case TypeMapperKindInference:
		for _, inference := range castTypeMapper[InferenceTypeMapper](m, TypeMapperKindInference).n.inferences {
			result |= variableBitOf(inference.typeParameter)
		}
	default:
		result |= variableBits
	}
	return result
}
