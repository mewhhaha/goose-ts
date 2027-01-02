package checker

import (
	"github.com/microsoft/TypeScript/tsc/internal/ast"
	"github.com/microsoft/TypeScript/tsc/internal/collections"
	"github.com/microsoft/TypeScript/tsc/internal/core"
	"github.com/microsoft/TypeScript/tsc/internal/goosert/host"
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
	if base := host.ShareWords(256); base != 0 {
		shared := words.At[mergedFilterTable](base)
		*shared = c.mergedFilterBuf
		c.mergedFilterPtr = shared
	} else {
		for i := range c.mergedFilterBuf.bits {
			c.mergedFilterBuf.bits[i] = ^uint32(0)
		}
	}
	linkSize := 1 << 14
	for linkSize < weight/4 && linkSize < 1<<19 {
		linkSize *= 2
	}
	c.signatureLinks.PrepareSized(linkSize)
	c.typeNodeLinks.Prepare()
	c.enumMemberLinks.Prepare()
	c.computedNameLinks.Prepare()
	if c.compilerOptions.NoUnusedLocals.IsTrue() || c.compilerOptions.NoUnusedParameters.IsTrue() {
		c.symbolReferenceLinks.Prepare()
	}
	if SharedWordStart < ^uint32(0) {
		c.valueSymbolLinks.PrepareSized(1 << 15)
		c.otherSymbolLinks.PrepareSized(1 << 13)
	} else {
		c.valueSymbolLinks.PrepareSized(linkSize * 2)
		c.otherSymbolLinks.PrepareSized(linkSize)
	}
	c.markedAssignmentSymbolLinks.PrepareSized(1 << 12)
	c.symbolContainerLinks.Prepare()
	if c.fileIndexMap == nil {
		c.fileIndexMap = make(map[*ast.SourceFile]int)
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
	if c.unresolvedSymbols == nil {
		c.unresolvedSymbols = make(map[string]*ast.Symbol)
	}
	if c.moduleSymbols == nil {
		c.moduleSymbols = make(map[*ast.Node]*ast.Symbol)
	}
	if c.unionOfUnionTypes == nil {
		c.unionOfUnionTypes = make(map[UnionOfUnionKey]*Type)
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
	c.containerParts = make(map[int]*containerPart)
	c.nextContainers = host.ShareWords(1)
	clock := &make([]uint32, 32)[16] // in a cache line of its own
	*clock = c.TypeCount
	c.idClock = clock
	if c.enumRelation == nil {
		c.enumRelation = make(map[EnumRelationKey]RelationComparisonResult)
	}
	// Size answers for fixed lib baseline + linear program weight so load stays ~30-50% (avoids findSlow & overflow chains).
	want := 220_000 + weight*4/3
	places := 1 << 19
	for places < want && places < 1<<23 {
		places *= 2
	}
	c.answers = c.answers.copy(places)
	c.prepareWork(weight)
}

// isDeeplyNestedType uses the order of type ids to detect expanding recursion. Independent counters can make
// a new type look older than one it contains and cut inference short. Count from the last pre-fork id in one
// shared word, including types made between PrepareCommon and the fork.
func (c *Checker) newCommonId() TypeId {
	for id := *c.idClock; ; {
		found := host.CompareAndSwap(words.Of(c.idClock), id, id+1)
		if found == id {
			return TypeId(id + 1)
		}
		id = found
	}
}

// Upstream sets the computed bit first, so a recursive question sees false. Keep that guard local until the
// answer is ready. Otherwise another process may skip narrowing a union while this one is still checking it.
func (c *Checker) commonDiscriminant(prop *ast.Symbol) bool {
	flags := ast.CheckFlagsIsDiscriminantComputed
	if prop.CheckFlags()&ast.CheckFlagsNonUniformAndLiteral == ast.CheckFlagsNonUniformAndLiteral {
		for _, active := range c.discriminants {
			if active == prop {
				return false
			}
		}
		c.discriminants = append(c.discriminants, prop)
		if !c.isGenericType(c.getTypeOfSymbol(prop)) {
			flags |= ast.CheckFlagsIsDiscriminant
		}
		c.discriminants = c.discriminants[:len(c.discriminants)-1]
	}
	prop.SetCheckFlags(prop.CheckFlags() | flags)
	return flags&ast.CheckFlagsIsDiscriminant != 0
}

// EnterCommon gives a process its own state after the fork.
func (c *Checker) EnterCommon(rank int, count int) {
	sync.Forked()
	c.answers.forked(rank, count)
	c.diagnostics.Forked()
	c.suggestionDiagnostics.Forked()

	c.idRank = uint32(rank)
	c.TypeCount = 0
	c.condCache = nil
	c.optionalTypes = nil
	c.globalObjectFilter = 0
	c.globalCallableFilter = 0
	c.globalNewableFilter = 0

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
	if c.compilerOptions.NoUnusedLocals.IsTrue() || c.compilerOptions.NoUnusedParameters.IsTrue() {
		c.symbolReferenceLinks.Forked()
	} else {
		c.symbolReferenceLinks.Renew()
	}
	c.valueSymbolLinks.Forked()
	c.otherSymbolLinks.Forked()
	c.markedAssignmentSymbolLinks.Forked()
	c.symbolContainerLinks.Forked()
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
	c.circles = make(map[string]bool)
	c.classExpressionNameTables = make(map[ast.NodeId]ast.SymbolTable)
	c.resolvingExplicitTypeOfSymbol = collections.Set[*ast.Symbol]{}
	c.constructorOrFunctionChecked = collections.Set[*ast.Symbol]{}
	c.layoutMembers = nil
	c.partialMembers = nil
	c.partialDefaults = nil
	c.partialEnums = nil
	c.partialVariances = nil
	c.typeToStringNodebuilder = nil
	c.regExpScanner = nil
	c.packagesMap = nil
	c.activeMapperCount = 0
	c.activeMapperMask = 0
	clear(c.activeTypeMappersCaches[:])
	clear(c.activeTypeIdCaches[:])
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
	c.simplifyingIndexed = nil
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
	c.freeCallState = nil
	c.argReuseGen = 0
	c.freeRelater = nil
	c.partialStack = nil
	c.freePartials = nil
	c.freeStringSets = nil
	c.freeUnionTypeSets = nil
	c.freeSymbolSets = nil
	c.freeCondInfs = nil
	if c.nameResolver != nil {
		nr := *c.nameResolver
		nr.ResetScopeCache()
		c.nameResolver = &nr
	}
	c.memos = newMemos()

	// No other process gets to these.
	c.earlyTypes = make(map[*Type]*StructuredType)
	c.partialDeclared = make(map[*Type]*InterfaceType)
	c.partialBases = make(map[*Type]*partialBaseTypes)
	c.declaring = make(map[*DeclaredTypeLinks]*Type)
	c.unionOfUnionTypes = make(map[UnionOfUnionKey]*Type)
	words.Own(c.earlyTypes)
	words.Own(c.partialDeclared)
	words.Own(c.partialBases)
	words.Own(c.declaring)
	words.Own(c.unionOfUnionTypes)
	words.Own(c.contextFreeTypes)
	words.Own(c.flowLoopCache)
	words.Own(c.flowNodeReachable)
	words.Own(c.flowNodePostSuper)
	words.Own(c.circles)
	words.Own(c.classExpressionNameTables)
	c.skipDirectInferenceNodes.M = make(map[*ast.Node]struct{})
	c.reportedUnreachableNodes.M = make(map[*ast.Node]struct{})
	c.nonExistentProperties.M = make(map[NonExistentPropertyKey]struct{})
	c.mergedExportsChecked.M = make(map[*ast.Symbol]struct{})
	c.resolvingExplicitTypeOfSymbol.M = make(map[*ast.Symbol]struct{})
	c.constructorOrFunctionChecked.M = make(map[*ast.Symbol]struct{})
	words.Own(c.skipDirectInferenceNodes.M)
	words.Own(c.reportedUnreachableNodes.M)
	words.Own(c.nonExistentProperties.M)
	words.Own(c.mergedExportsChecked.M)
	words.Own(c.resolvingExplicitTypeOfSymbol.M)
	words.Own(c.constructorOrFunctionChecked.M)
}

type partialTypeEntry struct {
	t       *Type
	partial *StructuredType
	ref     *TypeReference
}

// partialBaseTypes has the base types of a class or interface that this process has found so far. A resolution can contain
// another one of the same type that sees no circle, for example while variances are measured. The inner one ends first and
// its result counts until the outer one ends, which can find more.
type partialBaseTypes struct {
	types []*Type
	done  bool // the inner one has ended
}

func (p *partialBaseTypes) isDone() bool { return p != nil && p.done }

func (c *Checker) findPartialType(t *Type) *StructuredType {
	for i := len(c.partialStack) - 1; i >= 0; i-- {
		if c.partialStack[i].t == t {
			return c.partialStack[i].partial
		}
	}
	return nil
}

func (c *Checker) deletePartialType(t *Type) {
	for i := len(c.partialStack) - 1; i >= 0; i-- {
		if c.partialStack[i].t == t {
			last := len(c.partialStack) - 1
			c.partialStack[i] = c.partialStack[last]
			c.partialStack[last] = partialTypeEntry{}
			c.partialStack = c.partialStack[:last]
			return
		}
	}
}

// newPartialRef returns a pooled scratch TypeReference that holds the members of a type until all of them are known.
func (c *Checker) newPartialRef(t *Type) *TypeReference {
	var reference *TypeReference
	if n := len(c.freePartials); n > 0 {
		reference = c.freePartials[n-1]
		c.freePartials[n-1] = nil
		c.freePartials = c.freePartials[:n-1]
		*reference = TypeReference{}
	} else {
		reference = &TypeReference{}
	}
	if t.objectFlags&(ObjectFlagsClassOrInterface|ObjectFlagsReference) != 0 {
		reference.kind = typeKindTypeReference
	}
	partial := reference.AsStructuredType()
	partial.checker = c
	partial.flags = t.flags
	partial.objectFlags = t.objectFlags
	partial.symbol = t.symbol
	return reference
}

func (c *Checker) putPartialRef(reference *TypeReference) {
	if reference != nil && len(c.freePartials) < 16 {
		c.freePartials = append(c.freePartials, reference)
	}
}

func (c *Checker) getScratchStringSet() map[string]struct{} {
	if n := len(c.freeStringSets); n > 0 {
		s := c.freeStringSets[n-1]
		c.freeStringSets[n-1] = nil
		c.freeStringSets = c.freeStringSets[:n-1]
		return s
	}
	s := make(map[string]struct{})
	words.Own(s)
	return s
}

func (c *Checker) putScratchStringSet(s map[string]struct{}) {
	if len(c.freeStringSets) < 8 {
		clear(s)
		c.freeStringSets = append(c.freeStringSets, s)
	}
}

func (c *Checker) getScratchUnionTypeSet() map[*Type]struct{} {
	if n := len(c.freeUnionTypeSets); n > 0 {
		s := c.freeUnionTypeSets[n-1]
		c.freeUnionTypeSets[n-1] = nil
		c.freeUnionTypeSets = c.freeUnionTypeSets[:n-1]
		return s
	}
	s := make(map[*Type]struct{})
	words.Own(s)
	return s
}

func (c *Checker) putScratchUnionTypeSet(s map[*Type]struct{}) {
	if len(c.freeUnionTypeSets) < 4 {
		clear(s)
		c.freeUnionTypeSets = append(c.freeUnionTypeSets, s)
	}
}

func (c *Checker) getScratchSymbolSet() map[*ast.Symbol]struct{} {
	if n := len(c.freeSymbolSets); n > 0 {
		s := c.freeSymbolSets[n-1]
		c.freeSymbolSets[n-1] = nil
		c.freeSymbolSets = c.freeSymbolSets[:n-1]
		return s
	}
	s := make(map[*ast.Symbol]struct{})
	words.Own(s)
	return s
}

func (c *Checker) putScratchSymbolSet(s map[*ast.Symbol]struct{}) {
	if len(c.freeSymbolSets) < 8 {
		clear(s)
		c.freeSymbolSets = append(c.freeSymbolSets, s)
	}
}

// publishMembers stores the members of a type, unless another process has done so.
func (c *Checker) publishMembers(t *Type, from *StructuredType) {
	if words.Claim(&t.done) {
		data := t.AsStructuredType()
		data.members = from.members
		data.properties = from.properties
		data.extra = from.extra
		data.lazy = from.lazy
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

// symbolOfTypeNode finds what a type node names, after another process found its type.
func (c *Checker) symbolOfTypeNode(node *ast.Node) *ast.Symbol {
	switch node.Kind {
	case ast.KindTypeReference, ast.KindExpressionWithTypeArguments:
		if isConstTypeReference(node) || c.getIntendedTypeFromJSDocTypeReference(node) != nil {
			return nil
		}
		return c.getSymbolFromTypeReference(node)
	case ast.KindImportType:
		c.importAgain = node
		c.getTypeFromImportTypeNode(node)
		c.importAgain = nil
		return c.symbolNodeLinks.Get(node).resolvedSymbol
	}
	return nil
}

// publishEnumMembers makes the types of an enum's members those of all processes, and puts the ones that another process
// was first with in the list. The type of an initializer can lead back to the enum, which then gets a first set of types
// while some values are not known yet. Those stay in partialEnums until they are replaced.
func (c *Checker) publishEnumMembers(symbol *ast.Symbol, memberTypes []*Type) {
	index := 0
	for _, declaration := range symbol.Declarations() {
		if declaration.Kind == ast.KindEnumDeclaration {
			for _, member := range declaration.Members() {
				if !ast.HasDynamicName(member) {
					links := c.declaredTypeLinksOf(c.getSymbolOfDeclaration(member))
					if fresh := c.partialEnums[links]; fresh != nil {
						delete(c.partialEnums, links)
						if first := words.Publish(&links.declaredType, fresh); first != fresh {
							memberTypes[index] = c.getRegularTypeOfLiteralType(first)
						}
					}
					index++
				}
			}
		}
	}
}

// declaredMembersOf returns the declared members of a class or interface, also while its signatures are worked out.
func (c *Checker) declaredMembersOf(t *Type) ast.SymbolTable {
	if len(c.partialDeclared) != 0 {
		if partial := c.partialDeclared[t]; partial != nil {
			return partial.declaredMembers
		}
	}
	return t.AsInterfaceType().declaredMembers
}
