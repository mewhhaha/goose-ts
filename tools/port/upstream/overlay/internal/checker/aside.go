package checker

import (
	"github.com/microsoft/TypeScript/tsc/internal/ast"
	"github.com/microsoft/TypeScript/tsc/internal/collections"
	"github.com/microsoft/TypeScript/tsc/internal/core"
	"github.com/microsoft/TypeScript/tsc/internal/goosert/context"
	"github.com/microsoft/TypeScript/tsc/internal/goosert/words"
	"github.com/microsoft/TypeScript/tsc/internal/scanner"
)

// Some types take a fifth of a whole check, and most files need them. The processes would all work such a type out at the
// same time, step by step together. So a process tells the others what it is working on, and one that needs the same
// checks other files until it is done. For that it sets aside what it has begun: everything that EnterCommon gives to a
// process because others must not find it. The files are then checked as if by one more process.
//
// Nobody has to wait for anyone. A process that has no other file, or has set aside too much already, works the type out
// itself. The same goes for a type whose process has set it aside.

const (
	workBits = 12
	// A process can set aside its work this often without having come back to it.
	maxAside = 7
	// In smaller programs no type takes long, and it counts more that the slow files do not come last. The unit is that of
	// fullRoomWeight.
	minAsideWeight = 8000
	// Most types are done long before this many looks at the table.
	workLooks = 400
)

type work struct {
	what uint32 // the number of a symbol or signature, or 0
	who  uint32 // the rank of the process * (maxAside + 1) + how often it had set work aside before
}

type workTable struct {
	entries [1 << workBits]work
	aside   [8][16]uint32 // cache-line padded by rank: how much each process has set aside.
}

// prepareWork makes the table for a program of some weight, if it is worth it.
func (c *Checker) prepareWork(weight int) {
	if weight >= minAsideWeight {
		c.work = &workTable{}
	}
}

// beginWork tells the others that this process works something out. If one of them already does so, it checks other files
// first, so what is asked for can be there when it returns. The result is for endWork.
func (c *Checker) beginWork(what uint32) *work {
	if c.work == nil || c.CheckOther == nil {
		return nil
	}
	place := &c.work.entries[what*2654435769>>(32-workBits)]
	if c.isWorkOfOther(place, what) {
		for range workLooks {
			if place.what != what {
				break
			}
		}
		for c.isWorkOfOther(place, what) && c.checkOther() {
		}
	}
	if place.what != 0 && c.isActive(place.who) {
		return nil
	}
	place.who = c.idRank*(maxAside+1) + uint32(c.asideCount)
	place.what = what
	return place
}

func (c *Checker) endWork(place *work, what uint32) {
	if place != nil && place.what == what && place.who == c.idRank*(maxAside+1)+uint32(c.asideCount) {
		place.what = 0
	}
}

func (c *Checker) isActive(who uint32) bool {
	return c.work.aside[who/(maxAside+1)][0] == who%(maxAside+1)
}

func (c *Checker) isWorkOfOther(place *work, what uint32) bool {
	return place.what == what && place.who/(maxAside+1) != c.idRank && c.isActive(place.who)
}

// checkOther checks another file, if there is one.
func (c *Checker) checkOther() bool {
	if c.asideCount == maxAside {
		return false
	}
	if c.asides == nil {
		c.asides = make([]*begun, maxAside)
	}
	state := c.asides[c.asideCount]
	if state == nil {
		state = newBegun()
		c.asides[c.asideCount] = state
	}
	c.exchange(state)
	c.asideCount++
	c.work.aside[c.idRank][0] = uint32(c.asideCount)
	found := c.CheckOther()
	c.asideCount--
	c.work.aside[c.idRank][0] = uint32(c.asideCount)
	c.exchange(state)
	return found
}

// begun has the fields of Checker that tell of something in progress, or that a process fills in for the files that it
// checks. The last part of EnterCommon has them too.
type begun struct {
	ctx                           context.Context
	nodeLinks                     nodeLinkStore[NodeLinks]
	symbolNodeLinks               nodeInlineLinkStore[SymbolNodeLinks]
	lateBoundLinks                core.MapLinkStore[*ast.Symbol, LateBoundLinks]
	sourceFileLinks               core.MapLinkStore[*ast.SourceFile, SourceFileLinks]
	assertionLinks                core.MapLinkStore[*ast.Node, AssertionLinks]
	switchStatementLinks          core.MapLinkStore[*ast.Node, SwitchStatementLinks]
	arrayLiteralLinks             core.MapLinkStore[*ast.Node, ArrayLiteralLinks]
	jsxElementLinks               core.MapLinkStore[*ast.Node, JsxElementLinks]
	callLinks                     nodeLinkStore[SignatureLinks]
	expressionLinks               nodeInlineLinkStore[ExpressionLinks]
	names                         []nameMemo // the rest of memos has only answers, and these stand for a symbol in symbolNodeLinks too
	members                       []memberMemo
	partialStack                  []partialTypeEntry
	earlyTypes                    map[*Type]*StructuredType
	partialMembers                map[*MembersAndExportsLinks]*MembersAndExportsLinks
	partialDeclared               map[*Type]*InterfaceType
	partialBases                  map[*Type]*[]*Type
	partialDefaults               map[*Type]*Type
	partialVariances              map[*VarianceLinks]bool
	declaring                     map[*DeclaredTypeLinks]*Type
	contextFreeTypes              map[*ast.Node]*Type
	flowLoopCache                 map[FlowLoopKey]*Type
	flowTypeCache                 map[*ast.Node]*Type
	resolvingExplicitTypeOfSymbol collections.Set[*ast.Symbol]
	constructorOrFunctionChecked  collections.Set[*ast.Symbol]
	skipDirectInferenceNodes      collections.Set[*ast.Node]
	reportedUnreachableNodes      collections.Set[*ast.Node]
	layoutMembers                 ast.SymbolTable
	layoutBaseIndices             []int32
	typeToStringNodebuilder       *NodeBuilder
	regExpScanner                 *scanner.Scanner
	deferredDiagnosticCallbacks   []func()
	typeResolutions               []TypeResolution
	varianceStack                 []VarianceStackEntry
	callResolutionStack           []*ast.Node
	flowLoopStack                 []FlowLoopInfo
	sharedFlows                   []SharedFlow
	antecedentTypes               []*Type
	contextualInfos               []ContextualInfo
	inferenceContextInfos         []InferenceContextInfo
	awaitedTypeStack              []*Type
	simplifyingIndexed            []simplifyingIndexedEntry
	reverseMappedSourceStack      []*Type
	reverseMappedSourceIds        []knownRecursionId
	reverseMappedTargetStack      []*Type
	reverseMappedTargetIds        []knownRecursionId
	resolvingObjectTypeStack      []ResolvingObjectType
	contextualBindingPatterns     []*ast.Node
	renamedBindingElementsInTypes []*ast.Node
	instantiationStack            [101]*Type
	activeMappers                 [100]*TypeMapper
	activeTypeMappersCaches       [100]clearableMap[*Type]
	activeTypeIdCaches            [100]idClearableMap
	activeMapperCount             int
	activeMapperMask              uint64
	instantiationCount            uint32
	instantiationDepth            int
	conditionalConstraintDepth    uint32
	inlineLevel                   int
	serializationLevel            int
	currentNode                   *ast.Node
	varianceTypeParameter         *Type
	isInferencePartiallyBlocked   bool
	withinUnreachableCode         bool
	flowAnalysisDisabled          bool
	flowInvocationCount           int
	contextualReferences          int
	circularities                 int
	reports                       int
	reliabilityFlags              RelationComparisonResult
	reverseExpandingFlags         ExpandingFlags
	resolutionStart               int
	apparentArgumentCount         *int
}

func newBegun() *begun {
	b := &begun{
		names:            make([]nameMemo, 1<<memoBits),
		members:          make([]memberMemo, 1<<memoBits),
		earlyTypes:       make(map[*Type]*StructuredType),
		partialDeclared:  make(map[*Type]*InterfaceType),
		partialBases:     make(map[*Type]*[]*Type),
		declaring:        make(map[*DeclaredTypeLinks]*Type),
		contextFreeTypes: make(map[*ast.Node]*Type),
		flowLoopCache:    make(map[FlowLoopKey]*Type),
	}
	words.Own(b.earlyTypes)
	words.Own(b.partialDeclared)
	words.Own(b.partialBases)
	words.Own(b.declaring)
	words.Own(b.contextFreeTypes)
	words.Own(b.flowLoopCache)
	b.nodeLinks.Renew()
	b.symbolNodeLinks.Renew()
	b.lateBoundLinks.Renew()
	b.sourceFileLinks.Renew()
	b.assertionLinks.Renew()
	b.switchStatementLinks.Renew()
	b.arrayLiteralLinks.Renew()
	b.jsxElementLinks.Renew()
	b.callLinks.Renew()
	b.expressionLinks.Renew()
	return b
}

func swap[T any](a *T, b *T) { *a, *b = *b, *a }

func (c *Checker) exchange(b *begun) {
	swap(&c.ctx, &b.ctx)
	swap(&c.nodeLinks, &b.nodeLinks)
	swap(&c.symbolNodeLinks, &b.symbolNodeLinks)
	swap(&c.lateBoundLinks, &b.lateBoundLinks)
	swap(&c.sourceFileLinks, &b.sourceFileLinks)
	swap(&c.assertionLinks, &b.assertionLinks)
	swap(&c.switchStatementLinks, &b.switchStatementLinks)
	swap(&c.arrayLiteralLinks, &b.arrayLiteralLinks)
	swap(&c.jsxElementLinks, &b.jsxElementLinks)
	swap(&c.callLinks, &b.callLinks)
	swap(&c.expressionLinks, &b.expressionLinks)
	swap(&c.memos.names, &b.names)
	swap(&c.memos.members, &b.members)
	swap(&c.partialStack, &b.partialStack)
	swap(&c.earlyTypes, &b.earlyTypes)
	swap(&c.partialMembers, &b.partialMembers)
	swap(&c.partialDeclared, &b.partialDeclared)
	swap(&c.partialBases, &b.partialBases)
	swap(&c.partialDefaults, &b.partialDefaults)
	swap(&c.partialVariances, &b.partialVariances)
	swap(&c.declaring, &b.declaring)
	swap(&c.contextFreeTypes, &b.contextFreeTypes)
	swap(&c.flowLoopCache, &b.flowLoopCache)
	swap(&c.flowTypeCache, &b.flowTypeCache)
	swap(&c.resolvingExplicitTypeOfSymbol, &b.resolvingExplicitTypeOfSymbol)
	swap(&c.constructorOrFunctionChecked, &b.constructorOrFunctionChecked)
	swap(&c.skipDirectInferenceNodes, &b.skipDirectInferenceNodes)
	swap(&c.reportedUnreachableNodes, &b.reportedUnreachableNodes)
	swap(&c.layoutMembers, &b.layoutMembers)
	swap(&c.layoutBaseIndices, &b.layoutBaseIndices)
	swap(&c.typeToStringNodebuilder, &b.typeToStringNodebuilder)
	swap(&c.regExpScanner, &b.regExpScanner)
	swap(&c.deferredDiagnosticCallbacks, &b.deferredDiagnosticCallbacks)
	swap(&c.typeResolutions, &b.typeResolutions)
	swap(&c.varianceStack, &b.varianceStack)
	swap(&c.callResolutionStack, &b.callResolutionStack)
	swap(&c.flowLoopStack, &b.flowLoopStack)
	swap(&c.sharedFlows, &b.sharedFlows)
	swap(&c.antecedentTypes, &b.antecedentTypes)
	swap(&c.contextualInfos, &b.contextualInfos)
	swap(&c.inferenceContextInfos, &b.inferenceContextInfos)
	swap(&c.awaitedTypeStack, &b.awaitedTypeStack)
	swap(&c.simplifyingIndexed, &b.simplifyingIndexed)
	swap(&c.reverseMappedSourceStack, &b.reverseMappedSourceStack)
	swap(&c.reverseMappedSourceIds, &b.reverseMappedSourceIds)
	swap(&c.reverseMappedTargetStack, &b.reverseMappedTargetStack)
	swap(&c.reverseMappedTargetIds, &b.reverseMappedTargetIds)
	swap(&c.resolvingObjectTypeStack, &b.resolvingObjectTypeStack)
	swap(&c.contextualBindingPatterns, &b.contextualBindingPatterns)
	swap(&c.renamedBindingElementsInTypes, &b.renamedBindingElementsInTypes)
	swap(&c.instantiationStack, &b.instantiationStack)
	swap(&c.activeMappers, &b.activeMappers)
	swap(&c.activeTypeMappersCaches, &b.activeTypeMappersCaches)
	swap(&c.activeTypeIdCaches, &b.activeTypeIdCaches)
	swap(&c.activeMapperCount, &b.activeMapperCount)
	swap(&c.activeMapperMask, &b.activeMapperMask)
	swap(&c.instantiationCount, &b.instantiationCount)
	swap(&c.instantiationDepth, &b.instantiationDepth)
	swap(&c.conditionalConstraintDepth, &b.conditionalConstraintDepth)
	swap(&c.inlineLevel, &b.inlineLevel)
	swap(&c.serializationLevel, &b.serializationLevel)
	swap(&c.currentNode, &b.currentNode)
	swap(&c.varianceTypeParameter, &b.varianceTypeParameter)
	swap(&c.isInferencePartiallyBlocked, &b.isInferencePartiallyBlocked)
	swap(&c.withinUnreachableCode, &b.withinUnreachableCode)
	swap(&c.flowAnalysisDisabled, &b.flowAnalysisDisabled)
	swap(&c.flowInvocationCount, &b.flowInvocationCount)
	swap(&c.contextualReferences, &b.contextualReferences)
	swap(&c.circularities, &b.circularities)
	swap(&c.reports, &b.reports)
	swap(&c.reliabilityFlags, &b.reliabilityFlags)
	swap(&c.reverseExpandingFlags, &b.reverseExpandingFlags)
	swap(&c.resolutionStart, &b.resolutionStart)
	swap(&c.apparentArgumentCount, &b.apparentArgumentCount)
	if c.nameResolver != nil && !c.compilerOptions.NoUnusedLocals.IsTrue() && !c.compilerOptions.NoUnusedParameters.IsTrue() {
		if len(c.renamedBindingElementsInTypes) != 0 {
			c.nameResolver.SymbolReferenced = c.symbolReferenced
		} else {
			c.nameResolver.SymbolReferenced = nil
		}
	}
}
