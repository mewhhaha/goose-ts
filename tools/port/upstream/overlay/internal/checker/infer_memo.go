package checker

import (
	"math/bits"
	"slices"

	"github.com/microsoft/TypeScript/tsc/internal/ast"
	"github.com/microsoft/TypeScript/tsc/internal/goosert/words"
)

// ---- InferMemo: memoizes repeated expensive inferTypes walks (e.g. Effect Schema.optional / contextual returns) ----

const (
	inferMemoMinSteps   = 8
	inferMemoMaxInfs    = 12
	inferMemoMaxEntries = 8192
)

type inferWalkKey struct {
	source   uint32
	target   uint32
	priority uint32
	flags    uint32 // len(infs) | (contra << 4)
	stateLo  uint64
	stateHi  uint64
}

type inferBlindKey struct {
	source   uint32
	target   uint32
	priority uint32 // priority &^ InferencePriorityReturnType
	flags    uint32 // len(infs) | (contra << 4)
	tpLo     uint64
	tpHi     uint64
}

type inferBlindVal struct {
	instDelta uint32
	depth     int32
	valid     bool
}

type savedInf struct {
	priority         InferencePriority
	topLevel         bool
	isFixed          bool
	candidates       []*Type
	contraCandidates []*Type
}

type inferWalkVal struct {
	instDelta uint32
	depth     int
	changed   bool
	infs      []savedInf
}

func makeInferBlindKey(inferences []*InferenceInfo, source, target *Type, priority InferencePriority, contravariant bool) inferBlindKey {
	lo := uint64(0x9e3779b97f4a7c15)
	hi := uint64(0xbf58476d1ce4e5b9)
	for _, info := range inferences {
		tw := uint64(words.Of(info.typeParameter))
		lo = (lo ^ tw) * 0x9e3779b97f4a7c15
		hi = (hi ^ (tw * 0x85ebca6b)) * 0x94d049bb133111eb
	}
	f := uint32(len(inferences))
	if contravariant {
		f |= 16
	}
	return inferBlindKey{
		source:   words.Of(source),
		target:   words.Of(target),
		priority: uint32(priority &^ InferencePriorityReturnType),
		flags:    f,
		tpLo:     lo,
		tpHi:     hi,
	}
}

func makeInferWalkKey(inferences []*InferenceInfo, source, target *Type, priority InferencePriority, contravariant bool) inferWalkKey {
	var lo, hi uint64
	lo = 0x9e3779b97f4a7c15
	hi = 0xbf58476d1ce4e5b9
	for _, info := range inferences {
		w0 := uint64(words.Of(info.typeParameter)) | uint64(uint32(info.priority))<<32
		flags := uint64(uint32(info.impliedArity)) << 4
		if info.topLevel {
			flags |= 1
		}
		if info.isFixed {
			flags |= 2
		}
		lo = (lo ^ w0) * 0x9e3779b97f4a7c15
		hi = (hi ^ flags ^ (w0 >> 29)) * 0x94d049bb133111eb
		if n := len(info.candidates); n != 0 {
			lo = (lo ^ uint64(n) ^ 0x100000001) * 0x9e3779b97f4a7c15
			for _, t := range info.candidates {
				tw := uint64(words.Of(t))
				lo = (lo ^ tw) * 0x9e3779b97f4a7c15
				hi = (hi ^ (tw * 0x85ebca6b)) * 0x94d049bb133111eb
			}
		}
		if n := len(info.contraCandidates); n != 0 {
			hi = (hi ^ uint64(n) ^ 0x200000002) * 0x94d049bb133111eb
			for _, t := range info.contraCandidates {
				tw := uint64(words.Of(t))
				lo = (lo ^ (tw * 0xc2b2ae35)) * 0x9e3779b97f4a7c15
				hi = (hi ^ tw) * 0x94d049bb133111eb
			}
		}
	}
	f := uint32(len(inferences))
	if contravariant {
		f |= 16
	}
	return inferWalkKey{
		source:   words.Of(source),
		target:   words.Of(target),
		priority: uint32(priority),
		flags:    f,
		stateLo:  lo,
		stateHi:  hi,
	}
}

func (c *Checker) inferTypes(inferences []*InferenceInfo, originalSource *Type, originalTarget *Type, priority InferencePriority, contravariant bool) {
	nInf := len(inferences)
	if nInf == 0 || nInf > inferMemoMaxInfs ||
		len(c.skipDirectInferenceNodes.M) != 0 ||
		len(c.resolvingObjectTypeStack) != 0 ||
		len(c.flowLoopStack) != 0 ||
		c.instantiationDepth >= 80 {
		c.inferTypesWorker(inferences, originalSource, originalTarget, priority, contravariant)
		return
	}
	// Quick bail for targets that obviously cannot infer anything (avoids hashing key).
	if originalTarget.flags&TypeFlagsStructuredOrInstantiable == 0 ||
		originalTarget.objectFlags&(ObjectFlagsCouldContainTypeVariablesComputed|ObjectFlagsCouldContainTypeVariables) == ObjectFlagsCouldContainTypeVariablesComputed {
		return
	}
	th := words.Of(originalTarget) * 0x9e3779b1
	tIdx := th >> 26
	tBit := uint64(1) << ((th >> 20) & 63)
	if c.memos.cold.longInferBits[tIdx]&tBit != 0 {
		c.inferTypesMemoSlow(inferences, originalSource, originalTarget, priority, contravariant)
		return
	}
	reports0 := c.reports
	circ0 := c.circularities
	rel0 := c.reliabilityFlags
	types0 := c.TypeCount
	syms0 := c.SymbolCount
	sigs0 := c.SignatureCount
	inst0 := c.TotalInstantiationCount
	instCount0 := c.instantiationCount
	expr0 := c.checkedExprs
	steps0 := c.inferSteps
	depth0 := c.instantiationDepth
	outerDeep := c.deepestInstantiation
	c.deepestInstantiation = depth0

	isBlind := c.inferTypesWorker(inferences, originalSource, originalTarget, priority, contravariant)

	deepest := c.deepestInstantiation
	if outerDeep > deepest {
		c.deepestInstantiation = outerDeep
	}
	if c.inferSteps-steps0 < inferMemoMinSteps ||
		c.reports != reports0 ||
		c.circularities != circ0 ||
		c.reliabilityFlags != rel0 ||
		c.TypeCount != types0 ||
		c.SymbolCount != syms0 ||
		c.SignatureCount != sigs0 ||
		c.checkedExprs != expr0 ||
		deepest >= 100 {
		return
	}
	instDelta := c.TotalInstantiationCount - inst0
	if c.instantiationCount-instCount0 != instDelta || instDelta >= 100000 || (depth0 != 0 && instDelta != 0) {
		return
	}
	c.memos.cold.longInferBits[tIdx] |= tBit
	if isBlind {
		c.recordInferBlindSlow(inferences, originalSource, originalTarget, priority, contravariant, instDelta, int32(deepest-depth0))
	}
}

func (c *Checker) recordInferBlindSlow(inferences []*InferenceInfo, originalSource *Type, originalTarget *Type, priority InferencePriority, contravariant bool, instDelta uint32, depth int32) {
	if c.memos.blindWalks == nil {
		c.memos.blindWalks = make(map[inferBlindKey]inferBlindVal, 128)
		words.Own(c.memos.blindWalks)
	} else if len(c.memos.blindWalks) >= inferMemoMaxEntries {
		clear(c.memos.blindWalks)
	}
	bKey := makeInferBlindKey(inferences, originalSource, originalTarget, priority, contravariant)
	c.memos.blindWalks[bKey] = inferBlindVal{
		instDelta: instDelta,
		depth:     depth,
		valid:     true,
	}
}

func (c *Checker) inferTypesMemoSlow(inferences []*InferenceInfo, originalSource *Type, originalTarget *Type, priority InferencePriority, contravariant bool) {
	if c.memos.blindWalks != nil {
		bKey := makeInferBlindKey(inferences, originalSource, originalTarget, priority, contravariant)
		if bv := c.memos.blindWalks[bKey]; bv.valid {
			if (c.instantiationDepth == 0 || bv.instDelta == 0) &&
				c.instantiationDepth+int(bv.depth) < 100 &&
				c.instantiationCount+bv.instDelta < 5_000_000 {
				if bv.instDelta != 0 {
					c.instantiationCount += bv.instDelta
					c.TotalInstantiationCount += bv.instDelta
					if d := c.instantiationDepth + int(bv.depth); d > c.deepestInstantiation {
						c.deepestInstantiation = d
					}
				}
				return
			}
		}
	}
	key := makeInferWalkKey(inferences, originalSource, originalTarget, priority, contravariant)
	if c.memos.inferWalks != nil {
		if val := c.memos.inferWalks[key]; val != nil {
			if (c.instantiationDepth == 0 || val.instDelta == 0) &&
				c.instantiationDepth+val.depth < 100 &&
				c.instantiationCount+val.instDelta < 5_000_000 {
				if val.instDelta != 0 {
					c.instantiationCount += val.instDelta
					c.TotalInstantiationCount += val.instDelta
					if d := c.instantiationDepth + val.depth; d > c.deepestInstantiation {
						c.deepestInstantiation = d
					}
				}
				if val.changed {
					for i, info := range inferences {
						sv := val.infs[i]
						info.priority = sv.priority
						info.topLevel = sv.topLevel
						info.isFixed = sv.isFixed
						info.candidates = sv.candidates
						info.contraCandidates = sv.contraCandidates
					}
					clearCachedInferences(inferences)
				}
				return
			}
		}
	}

	reports0 := c.reports
	circ0 := c.circularities
	rel0 := c.reliabilityFlags
	types0 := c.TypeCount
	syms0 := c.SymbolCount
	sigs0 := c.SignatureCount
	inst0 := c.TotalInstantiationCount
	instCount0 := c.instantiationCount
	expr0 := c.checkedExprs
	steps0 := c.inferSteps
	depth0 := c.instantiationDepth
	outerDeep := c.deepestInstantiation
	c.deepestInstantiation = depth0

	isBlind := c.inferTypesWorker(inferences, originalSource, originalTarget, priority, contravariant)

	deepest := c.deepestInstantiation
	if outerDeep > deepest {
		c.deepestInstantiation = outerDeep
	}
	if c.inferSteps-steps0 < inferMemoMinSteps ||
		c.reports != reports0 ||
		c.circularities != circ0 ||
		c.reliabilityFlags != rel0 ||
		c.TypeCount != types0 ||
		c.SymbolCount != syms0 ||
		c.SignatureCount != sigs0 ||
		c.checkedExprs != expr0 ||
		deepest >= 100 {
		return
	}
	instDelta := c.TotalInstantiationCount - inst0
	if c.instantiationCount-instCount0 != instDelta || instDelta >= 100000 || (depth0 != 0 && instDelta != 0) {
		return
	}
	if isBlind {
		c.recordInferBlindSlow(inferences, originalSource, originalTarget, priority, contravariant, instDelta, int32(deepest-depth0))
		return
	}
	afterKey := makeInferWalkKey(inferences, originalSource, originalTarget, priority, contravariant)
	changed := afterKey.stateLo != key.stateLo || afterKey.stateHi != key.stateHi
	val := &inferWalkVal{
		instDelta: instDelta,
		depth:     deepest - depth0,
		changed:   changed,
	}
	if changed {
		saved := make([]savedInf, len(inferences))
		for i, info := range inferences {
			var cands, contra []*Type
			if len(info.candidates) != 0 {
				cands = slices.Clip(append([]*Type(nil), info.candidates...))
			}
			if len(info.contraCandidates) != 0 {
				contra = slices.Clip(append([]*Type(nil), info.contraCandidates...))
			}
			saved[i] = savedInf{
				priority:         info.priority,
				topLevel:         info.topLevel,
				isFixed:          info.isFixed,
				candidates:       cands,
				contraCandidates: contra,
			}
		}
		val.infs = saved
	}
	if c.memos.inferWalks == nil {
		c.memos.inferWalks = make(map[inferWalkKey]*inferWalkVal, 256)
		words.Own(c.memos.inferWalks)
	} else if len(c.memos.inferWalks) >= inferMemoMaxEntries {
		clear(c.memos.inferWalks)
	}
	c.memos.inferWalks[key] = val
}

// ---- TagMemo: O(n^2) -> O(n) for Effect RPC / discriminated-union conditional types ----

const tagMemoMinMembers = 8

type tagTest struct {
	valid    bool
	target   *Type
	argIdx   int
	paramIdx int
}

type tagPairKey struct {
	root   uint32
	member uint32
}

type tagPair struct {
	tag       *Type
	instDelta uint32
	depth     int
	repeats   bool
}

func hasTagShape(node *ast.ConditionalTypeNode) bool {
	if ast.SkipTypeParentheses(node.FalseType).Kind != ast.KindNeverKeyword {
		return false
	}
	ext := node.ExtendsType
	return ast.IsTypeReferenceNode(ext) && len(ext.TypeArguments()) > 0
}

func isPlainStringTag(t *Type) bool {
	return t.flags&(TypeFlagsStringLiteral|TypeFlagsEnumLiteral) == TypeFlagsStringLiteral
}

func isPlainInterfaceRef(t *Type) bool {
	return t.objectFlags&ObjectFlagsReference != 0 &&
		t.AsTypeReference().node == nil &&
		t.AsTypeReference().target.objectFlags&ObjectFlagsClassOrInterface != 0
}

func (c *Checker) isFreeOfOuterTypes(root *ConditionalRoot, t *Type) bool {
	if !c.couldContainTypeVariables(t) {
		return true
	}
	if slices.Contains(root.inferTypeParameters, t) {
		return true
	}
	if isPlainInterfaceRef(t) {
		for _, a := range c.getTypeArguments(t) {
			if !c.isFreeOfOuterTypes(root, a) {
				return false
			}
		}
		return true
	}
	return false
}

func (c *Checker) getTagTest(root *ConditionalRoot) *tagTest {
	if c.memos.tagTests != nil {
		if tt, ok := c.memos.tagTests[root]; ok {
			return tt
		}
	} else {
		c.memos.tagTests = make(map[*ConditionalRoot]*tagTest, 32)
		words.Own(c.memos.tagTests)
	}
	tt := c.computeTagTest(root)
	c.memos.tagTests[root] = tt
	return tt
}

func (c *Checker) computeTagTest(root *ConditionalRoot) *tagTest {
	ext := root.extendsType
	if !isPlainInterfaceRef(ext) {
		return &tagTest{}
	}
	found := false
	argIdx := -1
	paramIdx := -1
	for i, a := range c.getTypeArguments(ext) {
		if c.isFreeOfOuterTypes(root, a) {
			continue
		}
		p := slices.Index(root.outerTypeParameters, a)
		if p < 0 || a == root.checkType || found {
			return &tagTest{}
		}
		found = true
		argIdx = i
		paramIdx = p
	}
	if !found {
		return &tagTest{}
	}
	for _, p := range root.inferTypeParameters {
		if constraint := c.getConstraintOfTypeParameter(p); constraint != nil && c.couldContainTypeVariables(constraint) {
			return &tagTest{}
		}
	}
	return &tagTest{
		valid:    true,
		target:   ext.AsTypeReference().target,
		argIdx:   argIdx,
		paramIdx: paramIdx,
	}
}

func (c *Checker) tagDecides(tt *tagTest, member, ext, loopTag, loopRegTag *Type) *Type {
	if member.objectFlags&ObjectFlagsReference == 0 ||
		member.AsTypeReference().target != tt.target ||
		!isPlainInterfaceRef(ext) ||
		ext.AsTypeReference().target != tt.target {
		return nil
	}
	variances := c.getVariances(tt.target)
	if len(variances) <= tt.argIdx {
		return nil
	}
	for _, v := range variances {
		if v&VarianceFlagsAllowsStructuralFallback != 0 {
			return nil
		}
	}
	vm := variances[tt.argIdx] & VarianceFlagsVarianceMask
	if vm != VarianceFlagsCovariant && vm != VarianceFlagsContravariant && vm != VarianceFlagsInvariant {
		return nil
	}
	extArgs := c.getTypeArguments(ext)
	if len(extArgs) <= tt.argIdx || extArgs[tt.argIdx] != loopTag {
		return nil
	}
	for _, a := range extArgs {
		if a.flags&TypeFlagsVoid != 0 {
			return nil
		}
	}
	mArgs := c.getTypeArguments(member)
	if len(mArgs) <= tt.argIdx {
		return nil
	}
	mTag := c.getRegularTypeOfLiteralType(mArgs[tt.argIdx])
	if !isPlainStringTag(mTag) || mTag == loopRegTag {
		return nil
	}
	if c.getPermissiveInstantiation(member) != member || c.getPermissiveInstantiation(ext) != ext {
		return nil
	}
	if tt.target.symbol == nil || c.getMembersOfSymbol(tt.target.symbol).Len() == 0 {
		return nil
	}
	if len(c.getIndexInfosOfType(ext)) != 0 {
		return nil
	}
	for _, bt := range c.getBaseTypes(tt.target) {
		if c.couldContainTypeVariables(bt) {
			return nil
		}
	}
	return mTag
}

func (c *Checker) mapConditionalUnionTagged(t *Type, types []*Type, root *ConditionalRoot, checkType *Type, newMapper *TypeMapper) (*Type, bool) {
	if len(types) < tagMemoMinMembers ||
		!hasTagShape(root.node) ||
		len(c.skipDirectInferenceNodes.M) != 0 ||
		c.conditionalConstraintDepth != 0 ||
		c.findActiveMapper(c.permissiveMapper) != -1 {
		return nil, false
	}
	tt := c.getTagTest(root)
	if !tt.valid {
		return nil, false
	}
	loopTag := getMappedType(root.outerTypeParameters[tt.paramIdx], newMapper)
	if !isPlainStringTag(loopTag) {
		return nil, false
	}
	loopRegTag := c.getRegularTypeOfLiteralType(loopTag)

	var set *temporaryTypeSet
	var mappedTypes []*Type
	var changed bool
	rootW := words.Of(root)
	for i, s := range types {
		var mapped *Type
		if s.flags&TypeFlagsUnion != 0 {
			mapped = c.mapConditionalUnion(s, root, checkType, newMapper, false, nil)
		} else {
			pk := tagPairKey{root: rootW, member: words.Of(s)}
			var prev *tagPair
			if c.memos.tagPairs != nil {
				prev = c.memos.tagPairs[pk]
			}
			if prev != nil && prev.repeats && prev.tag != loopRegTag &&
				c.instantiationDepth+prev.depth < 100 &&
				c.instantiationCount+prev.instDelta < 5_000_000 {
				c.instantiationCount += prev.instDelta
				c.TotalInstantiationCount += prev.instDelta
				if len(root.inferTypeParameters) != 0 {
					c.clearActiveMapperCaches()
				}
				if d := c.instantiationDepth + prev.depth; d > c.deepestInstantiation {
					c.deepestInstantiation = d
				}
				mapped = c.neverType
			} else {
				reports0 := c.reports
				circ0 := c.circularities
				rel0 := c.reliabilityFlags
				syms0 := c.SymbolCount
				sigs0 := c.SignatureCount
				inst0 := c.TotalInstantiationCount
				instCount0 := c.instantiationCount
				expr0 := c.checkedExprs
				depth0 := c.instantiationDepth
				outerDeep := c.deepestInstantiation
				c.deepestInstantiation = depth0
				c.tagComparedExtends = nil

				mapped = c.getConditionalType(root, prependTypeMapping(checkType, s, newMapper), false, nil)

				deepest := c.deepestInstantiation
				if outerDeep > deepest {
					c.deepestInstantiation = outerDeep
				}
				ext := c.tagComparedExtends
				c.tagComparedExtends = nil
				if mapped == c.neverType && ext != nil &&
					c.reports == reports0 &&
					c.circularities == circ0 &&
					c.reliabilityFlags == rel0 &&
					c.SymbolCount == syms0 &&
					c.SignatureCount == sigs0 &&
					c.checkedExprs == expr0 &&
					deepest < 100 {
					delta := c.TotalInstantiationCount - inst0
					if c.instantiationCount-instCount0 == delta {
						if mTag := c.tagDecides(tt, s, ext, loopTag, loopRegTag); mTag != nil {
							d := deepest - depth0
							repeats := prev != nil && prev.tag == mTag && prev.instDelta == delta && prev.depth == d
							if c.memos.tagPairs == nil {
								c.memos.tagPairs = make(map[tagPairKey]*tagPair, 64)
								words.Own(c.memos.tagPairs)
							}
							c.memos.tagPairs[pk] = &tagPair{
								tag:       mTag,
								instDelta: delta,
								depth:     d,
								repeats:   repeats,
							}
						}
					}
				}
			}
		}
		if mapped != s && !changed {
			changed = true
			set = c.getTemporaryTypeSet()
			mappedTypes = set.values[:0]
			mappedTypes = append(mappedTypes, types[:i]...)
		}
		if changed && mapped != nil {
			mappedTypes = append(mappedTypes, mapped)
		}
	}
	if changed {
		set.values = mappedTypes
		var res *Type
		if len(mappedTypes) != 0 {
			res = c.getUnionTypeEx(mappedTypes, UnionReductionLiteral, nil, nil)
		}
		c.releaseTemporaryTypeSet(set)
		return res, true
	}
	return t, true
}

// ---- CompareTypes long-compare cache (UnionRuns.long_compares) & isTypeSubsetOfUnion memo ----

func compareTypesCached(t1, t2 *Type) int {
	c := t1.checker
	if c == nil || t1.flags&TypeFlagsStructuredOrInstantiable == 0 || t2.flags&TypeFlagsStructuredOrInstantiable == 0 {
		return compareTypesSlowWorker(t1, t2)
	}
	c.compareSteps++
	w1 := words.Of(t1)
	th := w1 * 0x9e3779b1
	tIdx := th >> 26
	tBit := uint64(1) << ((th >> 20) & 63)
	if c.memos.cold.longCompareBits[tIdx]&tBit != 0 && c.memos.longCompares != nil {
		if v, ok := c.memos.longCompares[uint64(w1)<<32|uint64(words.Of(t2))]; ok {
			return int(v)
		}
	}
	before := c.compareSteps
	res := compareTypesSlowWorker(t1, t2)
	if c.compareSteps-before > 16 {
		w2 := words.Of(t2)
		th2 := w2 * 0x9e3779b1
		c.memos.cold.longCompareBits[tIdx] |= tBit
		c.memos.cold.longCompareBits[th2>>26] |= uint64(1) << ((th2 >> 20) & 63)
		if c.memos.longCompares == nil {
			c.memos.longCompares = make(map[uint64]int8, 128)
			words.Own(c.memos.longCompares)
		}
		var sign int8
		if res < 0 {
			sign = -1
		} else if res > 0 {
			sign = 1
		}
		c.memos.longCompares[uint64(w1)<<32|uint64(w2)] = sign
		c.memos.longCompares[uint64(w2)<<32|uint64(w1)] = -sign
	}
	return res
}

func (c *Checker) isTypeSubsetOfUnionCached(source, target *Type) (bool, bool) {
	n, m := len(source.Types()), len(target.Types())
	if n*bits.Len(uint(m)) < 64 {
		return false, false
	}
	key := uint64(words.Of(source))<<32 | uint64(words.Of(target))
	if c.memos.unionSubsets != nil {
		if v, ok := c.memos.unionSubsets[key]; ok {
			return v, true
		}
	}
	return false, false
}

func (c *Checker) cacheTypeSubsetOfUnion(source, target *Type, ans bool) {
	n, m := len(source.Types()), len(target.Types())
	if n*bits.Len(uint(m)) < 64 {
		return
	}
	if c.memos.unionSubsets == nil {
		c.memos.unionSubsets = make(map[uint64]bool, 64)
		words.Own(c.memos.unionSubsets)
	}
	c.memos.unionSubsets[uint64(words.Of(source))<<32|uint64(words.Of(target))] = ans
}
