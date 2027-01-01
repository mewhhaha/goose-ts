package checker

import (
	"github.com/microsoft/TypeScript/tsc/internal/ast"
	"github.com/microsoft/TypeScript/tsc/internal/diagnostics"
	"github.com/microsoft/TypeScript/tsc/internal/goosert/textscan"
	"github.com/microsoft/TypeScript/tsc/internal/goosert/words"
)

// Most questions between types are asked many times, and half of the references in control flow are followed again when
// the arguments of a call are checked again. These small tables have the latest answers. An entry gives way to any other
// one with the same place, so that the tables never grow. Each process has its own.
type memoColdBits struct {
	longInferBits     [64]uint64
	longCompareBits   [64]uint64
	seenGenericTarget [256]uint64
}

type memos struct {
	related             []relatedMemo
	apart               []apartMemo
	unions              []unionMemo
	contextualProps     []contextualPropMemo
	flows               []flowMemo
	names               []nameMemo
	members             []memberMemo
	modules             []moduleMemo
	functions           []functionMemo
	containers          []containerMemo
	outerParams         []outerParamsMemo
	constRefs           []constRefMemo
	stringLiterals      []stringLiteralMemo
	sortKeys            []symbolSortKey
	inferWalks          map[inferWalkKey]*inferWalkVal
	blindWalks          map[inferBlindKey]inferBlindVal
	tagTests            map[*ConditionalRoot]*tagTest
	tagPairs            map[tagPairKey]*tagPair
	longCompares        map[uint64]int8
	unionSubsets        map[uint64]bool
	noDiscriminantUnion map[*Type]struct{}
	cold                *memoColdBits
	probeParamBits      uint32
	inGenericTarget      bool
	probeNeedsConstraint bool
	probeUnsafe          bool
	matchRef            matchingRefMemo
	recursive, expanded bool
	nested              bool                 // whether the last isDeeplyNestedType met enough types, in any order
	decided             []*ast.Node          // see TakeDecided
	deciding            map[RecursionId]bool // see TakeDecided
	compared            []Compared           // see Trace
	tracing             bool
}

// TakeAssumptions reports comparisons that used a provisional result since
// the previous call. Image builders collect them after each file.
func (c *Checker) TakeAssumptions() (bool, bool) {
	recursive, expanded := c.memos.recursive, c.memos.expanded
	c.memos.recursive, c.memos.expanded = false, false
	return recursive, expanded
}

// TakeDecided returns the nodes that were checked when a comparison failed, or an earlier failure was found, where another
// order of checks could have stopped with a provisional success, since the previous call. It also returns the origins of
// the types that were nested. If there are none, only variances were used that had been worked out before.
func (c *Checker) TakeDecided() ([]*ast.Node, map[RecursionId]bool) {
	decided, deciding := c.memos.decided, c.memos.deciding
	c.memos.decided, c.memos.deciding = nil, nil
	return decided, deciding
}

// Compared says that types of these origins were compared while a node was checked.
type Compared struct {
	Node           *ast.Node
	source, target RecursionId
}

// Meets reports whether one of the types has one of these origins.
func (d Compared) Meets(origins map[RecursionId]bool) bool {
	return origins[d.source] || origins[d.target]
}

// Trace starts to note all comparisons for TakeCompared.
func (c *Checker) Trace() {
	c.memos.tracing = true
	c.memos.compared = nil
}

// TakeCompared returns the comparisons since the previous call.
func (c *Checker) TakeCompared() []Compared {
	compared := c.memos.compared
	c.memos.compared = nil
	return compared
}

func (c *Checker) trace(source, target *Type) {
	d := Compared{c.currentNode, getRecursionIdentity(source), getRecursionIdentity(target)}
	if last := len(c.memos.compared) - 1; last < 0 || c.memos.compared[last] != d {
		c.memos.compared = append(c.memos.compared, d)
	}
}

// orderDecided notes a comparison of source and target, or of the types around them, for TakeDecided.
func (r *Relater) orderDecided(source, target *Type) {
	m := &r.c.memos
	m.orderDecided(r.c.currentNode)
	if m.tracing {
		if m.deciding == nil {
			m.deciding = make(map[RecursionId]bool)
			words.Own(m.deciding)
		}
		noteNested(m.deciding, r.sourceStack, source)
		noteNested(m.deciding, r.targetStack, target)
	}
}

func noteNested(origins map[RecursionId]bool, stack []*Type, last *Type) {
	counts := map[RecursionId]int{getRecursionIdentity(last): 1}
	for _, t := range stack {
		origin := getRecursionIdentity(t)
		counts[origin]++
		if counts[origin] >= 3 {
			origins[origin] = true
		}
	}
}

func (m *memos) orderDecided(node *ast.Node) {
	if last := len(m.decided) - 1; last < 0 || m.decided[last] != node {
		m.decided = append(m.decided, node)
	}
}

// nests is isDeeplyNestedType for the last type of a stack. Upstream counts only types that were made after the ones
// around them, and what else was checked decides that. So depth gets the length of the stack at which there are enough
// types made in any order.
func (r *Relater) nests(t *Type, stack []*Type, known *[]knownRecursionId, depth *int) bool {
	if *depth >= len(stack) {
		*depth = 0
	}
	if len(stack) < 3 {
		return false
	}
	r.c.memos.nested = false
	result := r.c.isDeeplyNestedType(t, stack, 3, known)
	if r.c.memos.nested && *depth == 0 {
		*depth = len(stack)
	}
	return result
}

// nestBoth reports whether there are enough such types around the ones that are being compared.
func (r *Relater) nestBoth() bool {
	return r.sourceNested != 0 && r.targetNested != 0 && r.sourceNested <= len(r.sourceStack) && r.targetNested <= len(r.targetStack)
}

// couldExpand reports whether both sides could be found to expand without end just when they are compared now. If that
// holds for the types around them already, the comparison of those tells it.
func (r *Relater) couldExpand(source, target *Type, recursionFlags RecursionFlags) bool {
	if len(r.sourceStack) < 2 || len(r.targetStack) < 2 || r.nestBoth() {
		return false
	}
	return nestsWith(r, source, recursionFlags&RecursionFlagsSource != 0, &r.sourceStack, &r.sourceIds, r.sourceNested) &&
		nestsWith(r, target, recursionFlags&RecursionFlagsTarget != 0, &r.targetStack, &r.targetIds, r.targetNested)
}

// nestsWith reports whether there are enough such types on one side, together with t if that would be on the stack.
func nestsWith(r *Relater, t *Type, push bool, stack *[]*Type, known *[]knownRecursionId, depth int) bool {
	length := len(*stack)
	if depth != 0 && depth <= length {
		return true
	}
	if !push {
		return false
	}
	*stack = append(*stack, t)
	r.c.memos.nested = false
	if len(*stack) >= 3 {
		r.c.isDeeplyNestedType(t, *stack, 3, known)
	}
	nested := r.c.memos.nested
	*stack = (*stack)[:length]
	if len(*known) > length {
		*known = (*known)[:length]
	}
	return nested
}

func recursionBit(id RecursionId) uint64 {
	return uint64(1) << ((id.value * 2654435761) >> 26)
}

type relatedMemo struct {
	source, target *Type
	relation       *Relation
	result         RelationComparisonResult // with the reliability flags of the comparison
}

type apartMemo struct {
	source, target *Type
	unrelated      bool
}

type unionMemo struct {
	key CacheHashKey
	t   *Type
}

type flowMemo struct {
	reference                 *ast.Node
	flowNode                  *ast.FlowNode
	container                 *ast.Node
	declaredType, initialType *Type
	t                         *Type
}

type nameMemo struct {
	node         *ast.Node
	symbol       *ast.Symbol
	resolvedType *Type // of the symbol. The first check of a function can come before its parameters have types.
	t            *Type
}

type memberMemo struct {
	node         *ast.Node
	leftType     *Type
	symbol       *ast.Symbol
	resolvedType *Type // of the symbol
	t            *Type
	writeOnly    bool
}

type moduleMemo struct {
	location, specifier *ast.Node
	symbol              *ast.Symbol
}

type functionMemo struct {
	node      *ast.Node
	sensitive bool
}

type containerMemo struct {
	node      *ast.Node
	container *ast.Node
}

type outerParamsMemo struct {
	key            uint32
	target         *Type
	declaration    *ast.Node
	typeParameters []*Type
}

type constRefMemo struct {
	symbol   *ast.Symbol
	constant bool
}

type stringLiteralMemo struct {
	value string
	t     *Type
}

type contextualPropMemo struct {
	owner *Type
	name  string
	res   *Type
}

type matchingRefMemo struct {
	node           *ast.Node
	thisInQuery    bool
	resolved       *ast.Symbol
	exportSym      *ast.Symbol
}

const (
	memoBits               = 12
	flowMemoBits           = 12
	apartMemoBits          = 12
	nameMemoBits           = 12
	memberMemoBits         = 12
	functionMemoBits       = 12
	contextualPropMemoBits = 8
	moduleMemoBits         = 8
	containerMemoBits      = 11
	outerParamsMemoBits    = 9
	constRefMemoBits       = 10
	stringLiteralMemoBits  = 11
)

func newMemos() memos {
	return memos{
		related:         make([]relatedMemo, 1<<memoBits),
		apart:           make([]apartMemo, 1<<apartMemoBits),
		unions:          make([]unionMemo, 1<<memoBits),
		contextualProps: make([]contextualPropMemo, 1<<contextualPropMemoBits),
		flows:           newFlowMemos(),
		names:           make([]nameMemo, 1<<nameMemoBits),
		members:         make([]memberMemo, 1<<memberMemoBits),
		modules:         make([]moduleMemo, 1<<moduleMemoBits),
		functions:       make([]functionMemo, 1<<functionMemoBits),
		containers:      make([]containerMemo, 1<<containerMemoBits),
		outerParams:     make([]outerParamsMemo, 1<<outerParamsMemoBits),
		constRefs:       make([]constRefMemo, 1<<constRefMemoBits),
		stringLiterals:  make([]stringLiteralMemo, 1<<stringLiteralMemoBits),
		cold:            &memoColdBits{},
	}
}

func stringLiteralSlot(value string) uint32 {
	n := len(value)
	h := uint32(n)
	if n > 0 {
		h ^= uint32(value[0])<<8 | uint32(value[n-1])<<16 | uint32(value[n>>1])<<24
	}
	return (h * 0x9e3779b1) >> (32 - stringLiteralMemoBits)
}

func (c *Checker) getStringLiteralTypeSlow(value string, memo *stringLiteralMemo) *Type {
	t := c.findStringLiteralType(value)
	if t == nil {
		t = c.newLiteralType(TypeFlagsStringLiteral, value, nil)
		t = c.internStringLiteralType(value, t)
	}
	memo.value = value
	memo.t = t
	return t
}

func (m *memos) clearDerived() {
	clear(m.containers)
	clear(m.outerParams)
	clear(m.constRefs)
	clear(m.contextualProps)
	clear(m.inferWalks)
	clear(m.blindWalks)
	clear(m.tagTests)
	clear(m.tagPairs)
	clear(m.longCompares)
	clear(m.unionSubsets)
	clear(m.noDiscriminantUnion)
	if m.cold != nil {
		*m.cold = memoColdBits{}
	}
	m.matchRef = matchingRefMemo{}
}

func newFlowMemos() []flowMemo { return make([]flowMemo, 1<<flowMemoBits) }

// forget drops what is known of a node.
func (m *memos) forget(node *ast.Node) {
	hash := words.Of(node) * 0x9e3779b1
	if memo := &m.flows[hash>>(32-flowMemoBits)]; memo.reference == node {
		*memo = flowMemo{}
	}
	if memo := &m.names[hash>>(32-nameMemoBits)]; memo.node == node {
		*memo = nameMemo{}
	}
	if memo := &m.members[hash>>(32-memberMemoBits)]; memo.node == node {
		*memo = memberMemo{}
	}
	if memo := &m.functions[hash>>(32-functionMemoBits)]; memo.node == node {
		*memo = functionMemo{}
	}
	if memo := &m.modules[hash>>(32-moduleMemoBits)]; memo.specifier == node {
		*memo = moduleMemo{}
	}
	if m.matchRef.node == node {
		m.matchRef = matchingRefMemo{}
	}
}

// compareStructured is the part of isTypeRelatedTo for types that are not both simple.
func (c *Checker) compareStructured(source *Type, target *Type, relation *Relation) bool {
	memo := &c.memos.related[(words.Of(source)*0x9e3779b1^words.Of(target)*0x85ebca6b^words.Of(relation))*0x9e3779b1>>(32-memoBits)]
	if !c.memos.tracing && memo.source == source && memo.target == target && memo.relation == relation {
		c.reliabilityFlags |= memo.result & (RelationComparisonResultReportsUnmeasurable | RelationComparisonResultReportsUnreliable)
		return memo.result&RelationComparisonResultSucceeded != 0
	}
	return c.compareStructuredMiss(source, target, relation, memo)
}

func (c *Checker) compareStructuredMiss(source *Type, target *Type, relation *Relation, memo *relatedMemo) bool {
	if c.memos.tracing {
		c.trace(source, target)
		if memo.source == source && memo.target == target && memo.relation == relation {
			c.reliabilityFlags |= memo.result & (RelationComparisonResultReportsUnmeasurable | RelationComparisonResultReportsUnreliable)
			return memo.result&RelationComparisonResultSucceeded != 0
		}
	}
	flags, reports, circularities := c.reliabilityFlags, c.reports, c.circularities
	c.reliabilityFlags = 0
	result := c.compareStructuredWorker(source, target, relation)
	found := c.reliabilityFlags & (RelationComparisonResultReportsUnmeasurable | RelationComparisonResultReportsUnreliable)
	c.reliabilityFlags |= flags
	if reports == c.reports && circularities == c.circularities {
		if result {
			found |= RelationComparisonResultSucceeded
		}
		*memo = relatedMemo{source: source, target: target, relation: relation, result: found}
	}
	return result
}

// typesDefinitelyUnrelated looks at all properties of both types. Inference asks for the same two again when it goes over
// the arguments of a call again.
func (c *Checker) typesDefinitelyUnrelated(source *Type, target *Type) bool {
	memo := &c.memos.apart[(words.Of(source)*0x9e3779b1^words.Of(target)*0x85ebca6b)*0x9e3779b1>>(32-apartMemoBits)]
	if memo.source == source && memo.target == target {
		return memo.unrelated
	}
	return c.typesDefinitelyUnrelatedMiss(source, target, memo)
}

func (c *Checker) typesDefinitelyUnrelatedMiss(source *Type, target *Type, memo *apartMemo) bool {
	reports, circularities := c.reports, c.circularities
	unrelated := c.typesDefinitelyUnrelatedWorker(source, target)
	if reports == c.reports && circularities == c.circularities {
		*memo = apartMemo{source: source, target: target, unrelated: unrelated}
	}
	return unrelated
}

// getUnionTypeOnce is getUnionTypeWorker without an origin.
func (c *Checker) getUnionTypeOnce(types []*Type, unionReduction UnionReduction, alias *TypeAlias) *Type {
	if alias == nil && len(types) == 2 {
		key := typeListKey2(types[0], types[1])
		key.Lo ^= uint64(unionReduction) * 0x94d049bb133111eb
		key.Hi ^= uint64(unionReduction)*0x7f4a7c15 ^ 0x66666666
		memo := &c.memos.unions[key.Lo&(1<<memoBits-1)]
		if memo.key == key && memo.t != nil {
			return memo.t
		}
		return c.getUnionTypeOnceMiss(types, unionReduction, nil, key, memo)
	}
	return c.getUnionTypeOnceSlow(types, unionReduction, alias)
}

func (c *Checker) getUnionTypeOnceSlow(types []*Type, unionReduction UnionReduction, alias *TypeAlias) *Type {
	var key CacheHashKey
	if alias == nil && len(types) == 3 {
		key = typeListKey3(types[0], types[1], types[2])
		key.Lo ^= uint64(unionReduction) * 0x94d049bb133111eb
		key.Hi ^= uint64(unionReduction)*0x7f4a7c15 ^ 0x66666666
	} else {
		b := newKey()
		b.writeTypes(types)
		b.writeUint32(uint32(unionReduction))
		b.writeAlias(alias)
		key = b.hash()
	}
	memo := &c.memos.unions[key.Lo&(1<<memoBits-1)]
	if memo.key == key && memo.t != nil {
		return memo.t
	}
	return c.getUnionTypeOnceMiss(types, unionReduction, alias, key, memo)
}

func (c *Checker) getUnionTypeOnceMiss(types []*Type, unionReduction UnionReduction, alias *TypeAlias, key CacheHashKey, memo *unionMemo) *Type {
	t := c.getUnionTypeWorker(types, unionReduction, alias, nil /*origin*/)
	if t != c.errorType {
		*memo = unionMemo{key: key, t: t}
	}
	return t
}

// getFlowTypeOnce is getFlowTypeOfReferenceWorker. The answer can be for now only: in a loop, or if it goes round in a
// circle. The first answer that has to work out the type at the start of a loop can also differ from later ones, which
// find that type in flowLoopCache, so it is not kept either.
func (c *Checker) getFlowTypeOnce(reference *ast.Node, declaredType *Type, initialType *Type, flowContainer *ast.Node, flowNode *ast.FlowNode) *Type {
	memo := &c.memos.flows[words.Of(reference)*0x9e3779b1>>(32-flowMemoBits)]
	if memo.reference == reference && memo.flowNode == flowNode && memo.container == flowContainer && memo.declaredType == declaredType && memo.initialType == initialType {
		return memo.t
	}
	return c.getFlowTypeOnceSlow(reference, declaredType, initialType, flowContainer, flowNode)
}

func (c *Checker) getFlowTypeOnceSlow(reference *ast.Node, declaredType *Type, initialType *Type, flowContainer *ast.Node, flowNode *ast.FlowNode) *Type {
	memo := &c.memos.flows[words.Of(reference)*0x9e3779b1>>(32-flowMemoBits)]
	reports, circularities, loops := c.reports, c.circularities, len(c.flowLoopCache)
	t := c.getFlowTypeOfReferenceWorker(reference, declaredType, initialType, flowContainer, flowNode)
	if len(c.flowLoopStack) == 0 && loops == len(c.flowLoopCache) && reports == c.reports && circularities == c.circularities {
		*memo = flowMemo{reference: reference, flowNode: flowNode, container: flowContainer, declaredType: declaredType, initialType: initialType, t: t}
	}
	return t
}

// checkIdentifier is checkIdentifierWorker. It keeps the type unless that is for now only, see getFlowTypeOnce, or
// depends on where the caller needs it.
func (c *Checker) checkIdentifier(node *ast.Node, checkMode CheckMode) *Type {
	memo := &c.memos.names[words.Of(node)*0x9e3779b1>>(32-nameMemoBits)]
	if memo.node == node && len(c.contextualBindingPatterns) == 0 {
		if sym := memo.symbol; sym.Links != 0 {
			if links := words.At[ValueSymbolLinks](sym.Links); links.owner == c {
				if links.resolvedType == memo.resolvedType {
					return memo.t
				}
				return c.checkIdentifierMiss(node, checkMode, memo)
			}
		}
	}
	return c.checkIdentifierMiss(node, checkMode, memo)
}

func (c *Checker) checkIdentifierMiss(node *ast.Node, checkMode CheckMode, memo *nameMemo) *Type {
	if memo.node == node && len(c.contextualBindingPatterns) == 0 {
		if kl := c.knownLinksOf(memo.symbol); (kl == nil && memo.resolvedType == nil) || (kl != nil && kl.resolvedType == memo.resolvedType) {
			return memo.t
		}
	}
	reports, circularities, loops, contextual := c.reports, c.circularities, len(c.flowLoopCache), c.contextualReferences
	t := c.checkIdentifierWorker(node, checkMode)
	if len(c.flowLoopStack) == 0 && loops == len(c.flowLoopCache) && reports == c.reports && circularities == c.circularities &&
		contextual == c.contextualReferences && len(c.contextualBindingPatterns) == 0 {
		if sl := c.symbolNodeLinks.TryGet(node); sl != nil && sl.resolvedSymbol != nil {
			var rt *Type
			if kl := c.knownLinksOf(sl.resolvedSymbol); kl != nil {
				rt = kl.resolvedType
			}
			*memo = nameMemo{node: node, symbol: sl.resolvedSymbol, resolvedType: rt, t: t}
		}
	}
	return t
}

// checkPropertyAccessExpressionOrQualifiedName does the same for a property once the type on its left is known.
func (c *Checker) checkPropertyAccessExpressionOrQualifiedName(node *ast.Node, left *ast.Node, leftType *Type, right *ast.Node, modeFlags uint32) *Type {
	writeOnly := modeFlags&(1<<16) != 0
	memo := &c.memos.members[words.Of(node)*0x9e3779b1>>(32-memberMemoBits)]
	if memo.node == node && memo.leftType == leftType && memo.writeOnly == writeOnly && len(c.contextualBindingPatterns) == 0 {
		if sym := memo.symbol; sym.Links != 0 {
			if links := words.At[ValueSymbolLinks](sym.Links); links.owner == c {
				if links.resolvedType == memo.resolvedType {
					return memo.t
				}
				return c.checkMemberMiss(node, left, leftType, right, modeFlags)
			}
		}
	}
	return c.checkMemberMiss(node, left, leftType, right, modeFlags)
}

func (c *Checker) checkMemberMiss(node *ast.Node, left *ast.Node, leftType *Type, right *ast.Node, modeFlags uint32) *Type {
	checkMode := CheckMode(modeFlags & 0xffff)
	writeOnly := modeFlags&(1<<16) != 0
	memo := &c.memos.members[words.Of(node)*0x9e3779b1>>(32-memberMemoBits)]
	if memo.node == node && memo.leftType == leftType && memo.writeOnly == writeOnly && len(c.contextualBindingPatterns) == 0 {
		if kl := c.knownLinksOf(memo.symbol); (kl == nil && memo.resolvedType == nil) || (kl != nil && kl.resolvedType == memo.resolvedType) {
			return memo.t
		}
	}
	reports, circularities, loops, contextual := c.reports, c.circularities, len(c.flowLoopCache), c.contextualReferences
	t := c.checkMemberWorker(node, left, leftType, right, checkMode, writeOnly)
	if len(c.flowLoopStack) == 0 && loops == len(c.flowLoopCache) && reports == c.reports && circularities == c.circularities &&
		contextual == c.contextualReferences && len(c.contextualBindingPatterns) == 0 && t != c.errorType {
		if sl := c.symbolNodeLinks.TryGet(node); sl != nil && sl.resolvedSymbol != nil {
			var rt *Type
			if kl := c.knownLinksOf(sl.resolvedSymbol); kl != nil {
				rt = kl.resolvedType
			}
			*memo = memberMemo{node: node, leftType: leftType, symbol: sl.resolvedSymbol, resolvedType: rt, t: t, writeOnly: writeOnly}
		}
	}
	return t
}

// dependsOnContext reports whether a reference of a type can have another one where the constraint of it is wanted, and
// tells checkIdentifier so.
func (c *Checker) dependsOnContext(t *Type, checkMode CheckMode) bool {
	if t.flags&(TypeFlagsUnion|TypeFlagsInstantiable|TypeFlagsIntersection) == 0 {
		return false
	}
	if checkMode&CheckModeInferential != 0 {
		if someType(t, func(t *Type) bool { return t.flags&(TypeFlagsInstantiable|TypeFlagsIntersection) != 0 }) {
			c.contextualReferences++
		}
		return false
	}
	if !someType(t, c.isGenericTypeWithUnionConstraint) {
		return false
	}
	c.contextualReferences++
	return true
}

// resolveModuleOnce is resolveExternalModule for the specifier of a declaration, which each imported name asks for.
func (c *Checker) resolveModuleOnce(location *ast.Node, specifier *ast.Node, notFound *diagnostics.Message, importAttributesType *Type) *ast.Symbol {
	if importAttributesType != nil && importAttributesType != c.emptyObjectType {
		return c.resolveExternalModule(location, specifier.Text(), notFound, specifier, false /*isForAugmentation*/, importAttributesType)
	}
	memo := &c.memos.modules[words.Of(specifier)*0x9e3779b1>>(32-moduleMemoBits)]
	if memo.specifier == specifier && memo.location == location {
		return c.getMergedSymbol(memo.symbol)
	}
	reports := c.reports
	symbol := c.resolveExternalModule(location, specifier.Text(), notFound, specifier, false /*isForAugmentation*/, importAttributesType)
	if symbol != nil && reports == c.reports {
		*memo = moduleMemo{location: location, specifier: specifier, symbol: symbol}
	}
	return symbol
}

// Whether a function is context sensitive depends on the bound syntax.
// A generator in particular can require a walk of its entire body.
func (c *Checker) isContextSensitiveFunctionLikeDeclaration(node *ast.Node) bool {
	memo := &c.memos.functions[words.Of(node)*0x9e3779b1>>(32-functionMemoBits)]
	if memo.node == node {
		return memo.sensitive
	}
	return c.isContextSensitiveMiss(node, memo)
}

func (c *Checker) isContextSensitiveMiss(node *ast.Node, memo *functionMemo) bool {
	sensitive := c.computeContextSensitivity(node)
	*memo = functionMemo{node, sensitive}
	return sensitive
}

// getTypeOfPropertyOfContextualTypeEx caches clean contextual property lookups across repeated object literals/JSX.
func (c *Checker) getTypeOfPropertyOfContextualTypeEx(t *Type, name string, nameType *Type) *Type {
	if nameType == nil && len(c.resolvingObjectTypeStack) == 0 && c.instantiationDepth == 0 && len(c.flowLoopStack) == 0 {
		n := len(name)
		h := words.Of(t)*0x9e3779b1 ^ uint32(n)*0x85ebca6b
		if n > 0 {
			h ^= uint32(name[0])<<8 | uint32(name[n-1])<<16
		}
		memo := &c.memos.contextualProps[(h*0x9e3779b1)>>(32-contextualPropMemoBits)]
		if memo.owner == t && textscan.Equal(memo.name, name) {
			return memo.res
		}
		return c.getTypeOfPropertyOfContextualTypeExMiss(t, name, memo)
	}
	return c.getTypeOfPropertyOfContextualTypeExWorker(t, name, nameType)
}

func (c *Checker) getTypeOfPropertyOfContextualTypeExMiss(t *Type, name string, memo *contextualPropMemo) *Type {
	reports, circularities := c.reports, c.circularities
	res := c.getTypeOfPropertyOfContextualTypeExWorker(t, name, nil)
	if reports == c.reports && circularities == c.circularities && res != c.errorType {
		*memo = contextualPropMemo{owner: t, name: name, res: res}
	}
	return res
}
