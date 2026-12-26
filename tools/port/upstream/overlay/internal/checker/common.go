package checker

import (
	"github.com/microsoft/TypeScript/tsc/internal/ast"
	"github.com/microsoft/TypeScript/tsc/internal/collections"
	"github.com/microsoft/TypeScript/tsc/internal/core"
	"github.com/microsoft/TypeScript/tsc/internal/goosert/sync"
	"github.com/microsoft/TypeScript/tsc/internal/goosert/words"
	"github.com/microsoft/TypeScript/tsc/internal/jsnum"
)

// Several processes can check a program with one checker. The first makes it in memory that all of them share, see
// host.EnterLane, and then forks. The Checker itself is not in that memory. Each process has its own copy at the same
// address, with its own stacks, arenas and errors, but its maps and link stores lead to the same records.
//
// Nothing locks while it checks, so what others can reach follows these rules:
//   - Finish a value, then store it with words.Publish, and go on with the one that it returns.
//   - Never store that something is in progress, or a part of it. That goes to a map of the process, such as partialTypes.
//   - Several fields that belong together are written between words.Claim and words.Finish. Who loses waits.
//   - Types that are compared by identity are added with words.Intern. Other caches can hold what was stored last.
//   - Whatever the process alone uses after the fork is made in EnterCommon. What was made before is shared.
//
// The result can still depend on which process comes first, so the caller only relies on files without errors. See
// compiler/common.go.

// InCommon is set from before the common checker is made until the processes go on with checkers of their own.
var InCommon bool

// ExpressionLinks has what checkExpressionCached returns for an expression, and checkComputedPropertyName for a name.
type ExpressionLinks struct {
	resolvedType *Type
}

// CommonLane is the lane of the first process. The others have the next ones. Parsers have those before.
const CommonLane = 3

// fullRoomWeight is the size of a program, in units of getCheckerAssociationBaseWeight, that fills the largest tables.
const fullRoomWeight = 1000000

// PrepareCommon makes the tables that the processes share, for a program of some weight.
func (c *Checker) PrepareCommon(weight int) {
	// A set makes its map when something is added.
	c.markerTypes.Add(c.anyType)
	c.markerTypes.Delete(c.anyType)
	c.mergedSymbols.Prepare()
	c.signatureLinks.Prepare()
	c.typeNodeLinks.Prepare()
	c.enumMemberLinks.Prepare()
	c.computedNameLinks.Prepare()
	c.symbolReferenceLinks.Prepare()
	c.valueSymbolLinks.Prepare()
	c.otherSymbolLinks.Prepare()
	c.deferredSymbolLinks.Prepare()
	c.moduleSymbolLinks.Prepare()
	c.exportTypeLinks.Prepare()
	c.spreadLinks.Prepare()
	c.ReverseMappedSymbolLinks.Prepare()
	c.markedAssignmentSymbolLinks.Prepare()
	c.symbolContainerLinks.Prepare()
	if c.fileIndexMap == nil {
		c.fileIndexMap = make(map[*ast.SourceFile]int)
	}
	if c.stringLiteralTypes == nil {
		c.stringLiteralTypes = make(map[string]*Type)
	}
	if c.numberLiteralTypes == nil {
		c.numberLiteralTypes = make(map[jsnum.Number]*Type)
	}
	if c.bigintLiteralTypes == nil {
		c.bigintLiteralTypes = make(map[jsnum.PseudoBigInt]*Type)
	}
	if c.enumLiteralTypes == nil {
		c.enumLiteralTypes = make(map[EnumLiteralKey]*Type)
	}
	if c.enumNaNLiteralTypes == nil {
		c.enumNaNLiteralTypes = make(map[*ast.Symbol]*Type)
	}
	if c.indexedAccessTypes == nil {
		c.indexedAccessTypes = make(map[CacheHashKey]*Type)
	}
	if c.templateLiteralTypes == nil {
		c.templateLiteralTypes = make(map[CacheHashKey]*Type)
	}
	if c.stringMappingTypes == nil {
		c.stringMappingTypes = make(map[StringMappingKey]*Type)
	}
	if c.uniqueESSymbolTypes == nil {
		c.uniqueESSymbolTypes = make(map[*ast.Symbol]*Type)
	}
	if c.thisExpandoKinds == nil {
		c.thisExpandoKinds = make(map[*ast.Symbol]thisAssignmentDeclarationKind)
	}
	if c.thisExpandoLocations == nil {
		c.thisExpandoLocations = make(map[*ast.Symbol]*ast.Node)
	}
	if c.subtypeReductionCache == nil {
		c.subtypeReductionCache = make(map[CacheHashKey][]*Type)
	}
	if c.cachedTypes == nil {
		c.cachedTypes = make(map[CachedTypeKey]*Type)
	}
	if c.cachedSignatures == nil {
		c.cachedSignatures = make(map[CachedSignatureKey]*Signature)
	}
	if c.undefinedProperties == nil {
		c.undefinedProperties = make(map[*ast.Symbol]*ast.Symbol)
	}
	if c.narrowedTypes == nil {
		c.narrowedTypes = make(map[NarrowedTypeKey]*Type)
	}
	if c.assignmentReducedTypes == nil {
		c.assignmentReducedTypes = make(map[AssignmentReducedKey]*Type)
	}
	if c.discriminatedContextualTypes == nil {
		c.discriminatedContextualTypes = make(map[DiscriminatedContextualTypeKey]*Type)
	}
	if c.instantiationExpressionTypes == nil {
		c.instantiationExpressionTypes = make(map[InstantiationExpressionKey]*Type)
	}
	if c.substitutionTypes == nil {
		c.substitutionTypes = make(map[SubstitutionTypeKey]*Type)
	}
	if c.reverseMappedCache == nil {
		c.reverseMappedCache = make(map[ReverseMappedTypeKey]*Type)
	}
	if c.reverseHomomorphicMappedCache == nil {
		c.reverseHomomorphicMappedCache = make(map[ReverseMappedTypeKey]*Type)
	}
	if c.iterationTypesCache == nil {
		c.iterationTypesCache = make(map[IterationTypesKey]IterationTypes)
	}
	if c.memberLayoutCache == nil {
		c.memberLayoutCache = make(map[CacheHashKey]*MemberLayout)
	}
	if c.unresolvedSymbols == nil {
		c.unresolvedSymbols = make(map[string]*ast.Symbol)
	}
	if c.errorTypes == nil {
		c.errorTypes = make(map[CacheHashKey]*Type)
	}
	if c.moduleSymbols == nil {
		c.moduleSymbols = make(map[*ast.Node]*ast.Symbol)
	}
	if c.tupleTypes == nil {
		c.tupleTypes = make(map[CacheHashKey]*Type)
	}
	if c.unionTypes == nil {
		c.unionTypes = make(map[CacheHashKey]*Type)
	}
	if c.unionOfUnionTypes == nil {
		c.unionOfUnionTypes = make(map[UnionOfUnionKey]*Type)
	}
	if c.intersectionTypes == nil {
		c.intersectionTypes = make(map[CacheHashKey]*Type)
	}
	if c.propertiesTypes == nil {
		c.propertiesTypes = make(map[PropertiesTypesKey]*Type)
	}
	if c.patternForType == nil {
		c.patternForType = make(map[*Type]*ast.Node)
	}
	if c.cachedArgumentsReferenced == nil {
		c.cachedArgumentsReferenced = make(map[*ast.Node]bool)
	}
	if c.moduleImportAttributesTypes == nil {
		c.moduleImportAttributesTypes = make(map[*ast.Symbol]*Type)
	}
	if c.enumRelation == nil {
		c.enumRelation = make(map[EnumRelationKey]RelationComparisonResult)
	}
	// All processes add to these all the time, and wait while one of them grows. Smaller programs need less.
	less := 0
	for ; less < 3 && weight<<less < fullRoomWeight; less++ {
	}
	c.assignableRelation.prepare(1 << 13 >> less)
	c.comparableRelation.prepare(1 << 11 >> less)
	c.strictSubtypeRelation.prepare(1 << 11 >> less)
	c.subtypeRelation.prepare(1 << 8 >> less)
	c.identityRelation.prepare(1 << 11 >> less)
	words.Reserve(c.stringLiteralTypes, 1<<16>>less)
	words.Reserve(c.memberLayoutCache, 1<<15>>less)
	words.Reserve(c.unionTypes, 1<<15>>less)
	words.Reserve(c.intersectionTypes, 1<<15>>less)
	words.Reserve(c.propertiesTypes, 1<<15>>less)
	words.Reserve(c.cachedTypes, 1<<15>>less)
	words.Reserve(c.cachedSignatures, 1<<15>>less)
}

// EnterCommon gives a process its own state after the fork.
func (c *Checker) EnterCommon(rank int, count int) {
	sync.Forked()
	c.diagnostics.Forked()
	c.suggestionDiagnostics.Forked()

	// Types have different numbers in all processes, and larger ones than those from before.
	c.idBase = c.TypeCount + 1
	c.idRank = uint32(rank)
	c.idStep = uint32(count)
	c.TypeCount = 0

	// What was found out about checking a node belongs to the process that checks it. To check an expression also finds
	// errors and leaves function bodies for later, which a process that takes the type from another one would miss.
	c.nodeLinks.Renew()
	c.symbolNodeLinks.Renew()
	c.lateBoundLinks.Renew()
	c.sourceFileLinks.Renew()
	c.assertionLinks.Renew()
	c.switchStatementLinks.Renew()
	c.arrayLiteralLinks.Renew()
	c.jsxElementLinks.Renew()
	c.callLinks.Renew()
	c.expressionLinks.Renew()

	// The other links are common, but not the memory for new ones.
	c.mergedSymbols.Forked()
	c.signatureLinks.Forked()
	c.typeNodeLinks.Forked()
	c.enumMemberLinks.Forked()
	c.computedNameLinks.Forked()
	c.symbolReferenceLinks.Forked()
	c.valueSymbolLinks.Forked()
	c.otherSymbolLinks.Forked()
	c.deferredSymbolLinks.Forked()
	c.moduleSymbolLinks.Forked()
	c.exportTypeLinks.Forked()
	c.spreadLinks.Forked()
	c.ReverseMappedSymbolLinks.Forked()
	c.markedAssignmentSymbolLinks.Forked()
	c.symbolContainerLinks.Forked()
	c.symbolArena = core.Arena[ast.Symbol]{}
	c.symbolWithDataArena = core.Arena[ast.SymbolWithData]{}
	c.symbolExtraArena = ast.SymbolExtraArena{}
	c.signatureArena = core.Arena[Signature]{}
	c.signatureExtraArena = core.Arena[signatureExtra]{}
	c.indexInfoArena = core.Arena[IndexInfo]{}
	c.literalTypeArena = core.Arena[LiteralType]{}
	c.objectTypeArena = core.Arena[ObjectType]{}
	c.typeReferenceArena = core.Arena[TypeReference]{}
	c.interfaceTypeArena = core.Arena[InterfaceType]{}
	c.mappedTypeArena = core.Arena[MappedType]{}
	c.unionTypeArena = core.Arena[UnionType]{}
	c.intersectionTypeArena = core.Arena[IntersectionType]{}
	c.typeParameterArena = core.Arena[TypeParameter]{}
	c.indexedAccessTypeArena = core.Arena[IndexedAccessType]{}
	c.conditionalTypeArena = core.Arena[ConditionalType]{}
	c.typeListArena = core.Arena[*Type]{}
	c.outerTypeParameterListArena = core.Arena[[]*Type]{}
	c.valueSymbolExtraArena = core.Arena[valueSymbolExtra]{}
	c.structuredTypeExtraArena = core.Arena[structuredTypeExtra]{}
	c.lazyStateArena = core.Arena[LazyState]{}
	c.memberLayoutArena = core.Arena[MemberLayout]{}

	c.factory = ast.NodeFactory{}
	c.emitResolverLinks = EmitResolverLinks{}
	c.skipDirectInferenceNodes = collections.Set[*ast.Node]{}
	c.reportedUnreachableNodes = collections.Set[*ast.Node]{}
	c.nonExistentProperties = collections.Set[NonExistentPropertyKey]{}
	c.mergedExportsChecked = collections.Set[*ast.Symbol]{}
	c.contextFreeTypes = make(map[*ast.Node]*Type)
	c.flowLoopCache = make(map[FlowLoopKey]*Type)
	c.flowNodeReachable = make(map[*ast.FlowNode]bool)
	c.flowNodePostSuper = make(map[*ast.FlowNode]bool)
	c.fruitless = make(map[CacheHashKey]uint64)
	c.circles = make(map[string]bool)
	c.classExpressionNameTables = make(map[ast.NodeId]ast.SymbolTable)
	c.resolvingExplicitTypeOfSymbol = collections.Set[*ast.Symbol]{}
	c.constructorOrFunctionChecked = collections.Set[*ast.Symbol]{}
	c.layoutMembers = nil
	c.partialMembers = nil
	c.partialDefaults = nil
	c.partialVariances = nil
	c.typeToStringNodebuilder = nil
	c.regExpScanner = nil
	c.packagesMap = nil
	c.activeMappers = nil
	c.activeTypeMappersCaches = nil
	c.deferredDiagnosticCallbacks = nil
	c.flowTypeCache = nil
	c.symbolTableAliasCache = nil
	c.typeResolutions = nil
	c.varianceStack = nil
	c.callResolutionStack = nil
	c.flowLoopStack = nil
	c.sharedFlows = nil
	c.antecedentTypes = nil
	c.contextualInfos = nil
	c.inferenceContextInfos = nil
	c.awaitedTypeStack = nil
	c.reverseMappedSourceStack = nil
	c.reverseMappedTargetStack = nil
	c.resolvingObjectTypeStack = nil
	c.contextualBindingPatterns = nil
	c.renamedBindingElementsInTypes = nil
	c.layoutBaseIndices = nil
	c.freeTypeSets = nil
	c.freePropertyCounts = nil
	c.freeinferenceState = nil
	c.freeFlowState = nil
	c.freeRelater = nil
	c.memos = newMemos()

	// No other process gets to these.
	c.partialTypes = make(map[*Type]*StructuredType)
	c.earlyTypes = make(map[*Type]*StructuredType)
	c.partialDeclared = make(map[*Type]*InterfaceType)
	c.partialBases = make(map[*Type]*[]*Type)
	c.declaring = make(map[*DeclaredTypeLinks]*Type)
	words.Own(c.partialTypes)
	words.Own(c.earlyTypes)
	words.Own(c.partialDeclared)
	words.Own(c.partialBases)
	words.Own(c.declaring)
	words.Own(c.contextFreeTypes)
	words.Own(c.flowLoopCache)
	words.Own(c.flowNodeReachable)
	words.Own(c.flowNodePostSuper)
	words.Own(c.fruitless)
}

// newPartial returns the record of this process that holds the members of a type until all of them are known. It stands
// for the type, so it has what is known about that. For a type with a layout, see LazyState, it is a TypeReference.
func (c *Checker) newPartial(t *Type) *StructuredType {
	var partial *StructuredType
	if t.objectFlags&(ObjectFlagsClassOrInterface|ObjectFlagsReference) == 0 {
		partial = &StructuredType{}
	} else {
		reference := &TypeReference{}
		reference.kind = typeKindTypeReference
		partial = reference.AsStructuredType()
	}
	partial.checker = c
	partial.flags = t.flags
	partial.objectFlags = t.objectFlags
	partial.symbol = t.symbol
	return partial
}

// publishMembers stores the members of a type, unless another process has done so.
func (c *Checker) publishMembers(t *Type, from *StructuredType) {
	if words.Claim(&t.done) {
		data := t.AsStructuredType()
		data.members = from.members
		data.properties = from.properties
		data.extra = from.extra
		if from.kind == typeKindTypeReference {
			t.AsTypeReference().lazy = from.AsType().AsTypeReference().lazy
		}
		t.objectFlags |= ObjectFlagsMembersResolved
		words.Finish(&t.done)
	} else {
		words.Await(&t.done)
	}
}

// findLateSymbol returns the symbol that another process has made for a member with a computed name.
func (c *Checker) findLateSymbol(symbol *ast.Symbol) *ast.Symbol {
	parent := c.getMergedSymbol(symbol.Parent())
	if parent == nil || parent.Flags()&ast.SymbolFlagsLateBindingContainer == 0 {
		return nil
	}
	kind := MembersOrExportsResolutionKindResolvedMembers
	if core.Some(symbol.Declarations(), ast.HasStaticModifier) {
		kind = MembersOrExportsResolutionKindResolvedExports
	}
	table := c.membersAndExportsLinksOf(parent)[kind]
	if table == nil {
		return nil
	}
	for _, decl := range symbol.Declarations() {
		if !c.hasLateBindableName(decl) {
			continue
		}
		if t := c.getTypeOfLateName(decl); isTypeUsableAsPropertyName(t) {
			if late := table.Get(getPropertyNameFromType(t)); late != nil {
				return late
			}
		}
	}
	return nil
}

// getTypeOfLateName returns the type of the computed name of a declaration.
func (c *Checker) getTypeOfLateName(decl *ast.Node) *Type {
	var declName *ast.Node
	if ast.IsBinaryExpression(decl) {
		declName = decl.AsBinaryExpression().Left
	} else {
		declName = decl.Name()
	}
	if ast.IsElementAccessExpression(declName) {
		return c.checkExpressionCached(declName.AsElementAccessExpression().ArgumentExpression)
	}
	return c.checkComputedPropertyName(declName)
}
