package checker

import (
	"hash/maphash"

	"github.com/microsoft/TypeScript/tsc/internal/ast"
	"github.com/microsoft/TypeScript/tsc/internal/goosert/host"
	"github.com/microsoft/TypeScript/tsc/internal/goosert/words"
)

// answers is a table of what a checker has found out: which type an instantiation gives, how two types compare, and the
// like. Questions of all kinds share it, so each takes a look at one place in memory, where a map for each kind or type
// needs three or four. Processes with a common checker use it at the same time and never wait: a place that is taken
// stays so, with the same question.
//
// A question is a number of 96 bits, most often a hash. Two questions with the same number would get the same answer, but
// even among a billion of them the chance of that is one in 10^11.
//
// A question can be in any of answerSteps places. If all of them are taken, the table gives way to a larger one.
// With a common checker the others may use it at that moment, so there it stays, and the larger one comes next to it.
type answers struct {
	base uint32 // the number of the first place, see words.Of
	mask uint32
	next *answers
	lock uint32
}

type answer struct {
	low   uint64
	tag   uint32 // 0 in a free place
	value uint32 // 0 while a process fills in the place
}

const (
	answerWords = 4
	answerSteps = 128 // Avoid single-entry overflow chains around 55-60% load while keeping fast-path 2-slot probing unchanged.
	answerMiss  = ^uint32(0)
)

type question struct {
	low uint64
	tag uint32
}

// Kinds of questions. Questions about a type or a relation have its number instead, which is larger.
const (
	answersIntersection uint32 = iota + 1
	answersUnion
	answersTuple
	answersError
	answersTemplate
	answersIndexed
	answersLayout
	answersFruitless  // two kinds (with/without InferencePriorityNoConstraints)
	answersProperties = answersFruitless + 2  // two kinds
	answersUnionPair  = answersProperties + 2 // three kinds (UnionReductionNone, Literal, Subtype)
	answersJsxIntrinsicSig = answersUnionPair + 3
	answersGenericTarget   = answersJsxIntrinsicSig + 1 // two kinds (assignableRelation, subtypeRelation)
	answersUnionProp       = answersGenericTarget + 2   // two kinds (augmented, non-augmented)
	answersCached          = answersUnionProp + 2
)

var unionPropHashSeed = maphash.MakeSeed()

func hashUnionPropName(name string) uint64 {
	return maphash.String(unionPropHashSeed, name)
}

func unionPropKey(typeId TypeId, name string, hash64 uint64, skipAugment bool) question {
	kind := uint32(0)
	if skipAugment {
		kind = 1
	}
	low := hash64 ^ uint64(typeId)*0x9e3779b97f4a7c15 ^ uint64(kind)*0xbf58476d1ce4e5b9
	tag := ((uint32(typeId) ^ uint32(len(name))<<20 ^ uint32(hash64>>32)*0x85ebca6b ^ (kind << 29)) & 0x3FFFFFFF) | (1 << 30)
	return question{low: low, tag: tag}
}

func stringLiteralKey(value string) question {
	h := maphash.String(unionPropHashSeed, value)
	n := len(value)
	extra := uint32(n) * 0x9e3779b1
	if n > 0 {
		extra ^= uint32(value[0]) | uint32(value[n-1])<<8 | uint32(value[n>>1])<<16
	}
	low := h ^ 0x517cc1b727220a95
	tag := ((uint32(h>>32)*0x85ebca6b ^ extra) & 0x1FFFFFFF) | (1 << 29)
	return question{low: low, tag: tag}
}

func (c *Checker) findStringLiteralType(value string) *Type {
	return words.At[Type](c.answers.find(stringLiteralKey(value)))
}

func (c *Checker) internStringLiteralType(value string, t *Type) *Type {
	return words.At[Type](c.answers.intern(stringLiteralKey(value), words.Of(t)))
}

func (c *Checker) getUnionProp(t *Type, name string, hash64 uint64, skipAugment bool) *ast.Symbol {
	return words.At[ast.Symbol](c.answers.find(unionPropKey(t.id, name, hash64, skipAugment)))
}

func (c *Checker) internUnionProp(t *Type, name string, hash64 uint64, skipAugment bool, prop *ast.Symbol) *ast.Symbol {
	return words.At[ast.Symbol](c.answers.intern(unionPropKey(t.id, name, hash64, skipAugment), words.Of(prop)))
}

// newAnswers returns a table with a number of places that is a power of two.
func newAnswers(size int) *answers {
	// A cache line has four places, so the first one is at the start of a line.
	places := make([]answer, size+4)
	return &answers{base: (words.Of(&places[0]) + 15) &^ 15, mask: uint32(size - 1)}
}

func newAnswersForProgram(fileCount int) *answers {
	if !InCommon {
		if fileCount > 512 {
			return newAnswers(1 << 18)
		}
		if fileCount > 128 {
			return newAnswers(1 << 16)
		}
	}
	return newAnswers(1 << 10)
}

// forked prepares the memory of a table that count processes use from now on. Each does a strictly disjoint set of
// large pages by extending each worker's chunk by largePage-1 words (covering any straddling boundary page once).
func (l *answers) forked(rank int, count int) {
	const largePage = 1 << 19 // words
	size := (int(l.mask) + 1) * answerWords
	part := size / count
	host.FillLane(l.base+uint32(part*rank), min(part+largePage-1, size-part*rank))
}

func answerKey(kind uint32, key CacheHashKey) question {
	return question{low: key.Lo ^ uint64(kind)*0x9e3779b97f4a7c15, tag: uint32(key.Hi) | 1<<31}
}

// pairKey is for questions that are two numbers. The kind also changes the place, because there can be more kinds than
// answerSteps.
func pairKey(kind uint32, a uint32, b uint32) question {
	return question{low: (uint64(a)<<32|uint64(b))*0x9e3779b97f4a7c15 ^ uint64(kind)<<34, tag: kind + 1}
}

// at returns a place for a question. The first four are in one cache line.
func (l *answers) at(q question, step uint32) *answer {
	first := uint32(q.low >> 32)
	return words.At[answer](l.base + ((first+step)&3|(first+step&^3)&l.mask&^3)*answerWords)
}

// find returns the answer to a question, or 0.
func (l *answers) find(q question) uint32 {
	a := words.At[answer](l.base + (uint32(q.low>>32)&l.mask)*answerWords)
	if tag := a.tag; tag == q.tag && a.low == q.low {
		return a.value
	} else if tag == 0 {
		return 0
	}
	first := uint32(q.low>>32) & l.mask
	a = words.At[answer](l.base + ((first&^3)|((first+1)&3))*answerWords)
	if tag := a.tag; tag == q.tag && a.low == q.low {
		return a.value
	} else if tag == 0 {
		return 0
	}
	return l.findSlow(q)
}

func (l *answers) findDirect(q question) uint32 {
	a := words.At[answer](l.base + (uint32(q.low>>32)&l.mask)*answerWords)
	tag := a.tag
	if tag == q.tag && a.low == q.low {
		return a.value
	}
	if tag == 0 {
		return 0
	}
	return answerMiss
}

func (l *answers) findSlow(q question) uint32 {
	first := uint32(q.low >> 32)
	slot0 := first & 3
	skipSlots := true
	for l != nil {
		base := l.base
		mask := l.mask
		line := first & mask &^ 3
		for range answerSteps / 4 {
			lineBase := base + line*answerWords
			k := uint32(0)
			if skipSlots {
				skipSlots = false
				k = 2
			}
			for ; k < 4; k++ {
				a := words.At[answer](lineBase + ((slot0+k)&3)*answerWords)
				tag := a.tag
				if tag == q.tag && a.low == q.low {
					return a.value
				}
				if tag == 0 {
					return 0
				}
			}
			line = (line + 4) & mask
		}
		l = l.next
	}
	return 0
}

// place returns the place of a question, and whether it is a new one that the caller has to fill in. It returns nil if
// there is none left.
func (l *answers) place(q question) (*answer, bool) {
	first := uint32(q.low >> 32)
	base := l.base
	mask := l.mask
	for step := uint32(0); step < answerSteps; step++ {
		a := words.At[answer](base + ((first+step)&3|(first+step&^3)&mask&^3)*answerWords)
		tag := a.tag
		if tag == 0 {
			tag = words.Take(&a.tag, q.tag)
			if tag == 0 {
				return a, true
			}
		}
		if tag == q.tag {
			if a.value == 0 {
				words.AwaitNonZero(&a.value)
			}
			if a.low == q.low {
				return a, false
			}
		}
	}
	return nil, false
}

// intern adds an answer unless there is one, and returns the one that the table has then.
func (l *answers) intern(q question, value uint32) uint32 {
	base := l.base
	first := uint32(q.low>>32) & l.mask
	a := words.At[answer](base + first*answerWords)
	tag := a.tag
	if tag == 0 {
		if !InCommon {
			a.low = q.low
			a.tag = q.tag
			a.value = value
			return value
		}
		if host.CompareAndSwap(words.Of(&a.tag), 0, q.tag) == 0 {
			a.low = q.low
			a.value = value
			return value
		}
		return l.internSlow(q, value)
	}
	if tag == q.tag {
		cur := a.value
		if cur == 0 {
			return l.internSlow(q, value)
		}
		if a.low == q.low {
			return cur
		}
	}
	next := (first &^ 3) | ((first + 1) & 3)
	a = words.At[answer](base + next*answerWords)
	tag = a.tag
	if tag == 0 {
		if !InCommon {
			a.low = q.low
			a.tag = q.tag
			a.value = value
			return value
		}
		if host.CompareAndSwap(words.Of(&a.tag), 0, q.tag) == 0 {
			a.low = q.low
			a.value = value
			return value
		}
		return l.internSlow(q, value)
	}
	if tag == q.tag {
		if cur := a.value; cur != 0 && a.low == q.low {
			return cur
		}
	}
	return l.internSlow(q, value)
}

func (l *answers) internSlow(q question, value uint32) uint32 {
	for {
		a, added := l.place(q)
		if added {
			a.low = q.low
			a.value = value
			return value
		}
		if a != nil {
			return a.value
		}
		l = l.larger()
	}
}

// set adds or changes an answer. 0 means that there is none.
func (l *answers) set(q question, value uint32) {
	if value == 0 {
		return
	}
	base := l.base
	first := uint32(q.low>>32) & l.mask
	a := words.At[answer](base + first*answerWords)
	tag := a.tag
	if tag == 0 {
		if !InCommon {
			a.low = q.low
			a.tag = q.tag
			a.value = value
			return
		}
		if host.CompareAndSwap(words.Of(&a.tag), 0, q.tag) == 0 {
			a.low = q.low
			a.value = value
			return
		}
		l.setSlow(q, value)
		return
	}
	if tag == q.tag {
		cur := a.value
		if cur == 0 {
			l.setSlow(q, value)
			return
		}
		if a.low == q.low {
			if cur != value {
				a.value = value
			}
			return
		}
	}
	next := (first &^ 3) | ((first + 1) & 3)
	a = words.At[answer](base + next*answerWords)
	tag = a.tag
	if tag == 0 {
		if !InCommon {
			a.low = q.low
			a.tag = q.tag
			a.value = value
			return
		}
		if host.CompareAndSwap(words.Of(&a.tag), 0, q.tag) == 0 {
			a.low = q.low
			a.value = value
			return
		}
		l.setSlow(q, value)
		return
	}
	if tag == q.tag {
		if cur := a.value; cur != 0 && a.low == q.low {
			if cur != value {
				a.value = value
			}
			return
		}
	}
	l.setSlow(q, value)
}

func (l *answers) setSlow(q question, value uint32) {
	for {
		a, added := l.place(q)
		if a != nil {
			if added {
				a.low = q.low
				a.value = value
			} else if a.value != value {
				a.value = value
			}
			return
		}
		l = l.larger()
	}
}

// larger returns the table to go on with when a question has no place in this one.
func (l *answers) larger() *answers {
	if InCommon {
		if l.next == nil {
			if words.Claim(&l.lock) {
				if l.next == nil {
					l.next = newAnswers((int(l.mask) + 1) * 2)
				}
				words.Finish(&l.lock)
			} else {
				words.Await(&l.lock)
			}
		}
		return l.next
	}
	oldBase, oldMask := l.base, l.mask
	*l = *l.copy((int(l.mask) + 1) * 2)
	words.Give(oldBase, (oldMask+1)*answerWords)
	return l
}

// copy returns a table with the same answers and at least a number of places.
func (l *answers) copy(size int) *answers {
	size = max(size, int(l.mask)+1)
	for {
		if to := newAnswers(size); l.copyTo(to) {
			return to
		}
		size *= 2
	}
}

func (l *answers) copyTo(to *answers) bool {
	base := to.base
	mask := to.mask
	for ; l != nil; l = l.next {
		for i := range l.mask + 1 {
			from := words.At[answer](l.base + i*answerWords)
			tag := from.tag
			if tag == 0 {
				continue
			}
			low := from.low
			first := uint32(low >> 32)
			placed := false
			for step := uint32(0); step < answerSteps; step++ {
				a := words.At[answer](base + ((first+step)&3|(first+step&^3)&mask&^3)*answerWords)
				if a.tag == 0 {
					a.low = low
					a.tag = tag
					a.value = from.value
					placed = true
					break
				}
				if a.tag == tag && a.low == low {
					placed = true
					break
				}
			}
			if !placed {
				return false
			}
		}
	}
	return true
}

func (c *Checker) getInstantiation(target uint32, key CacheHashKey) *Type {
	return words.At[Type](c.answers.find(answerKey(target, key)))
}

func (c *Checker) getInstantiationParts(target uint32, keyHi, keyLo uint64) *Type {
	return words.At[Type](c.answers.find(question{low: keyLo ^ uint64(target)*0x9e3779b97f4a7c15, tag: uint32(keyHi) | 1<<31}))
}

func (c *Checker) setInstantiation(target uint32, key CacheHashKey, t *Type) {
	c.answers.set(answerKey(target, key), words.Of(t))
}

func (c *Checker) setInstantiationParts(target uint32, keyHi, keyLo uint64, t *Type) {
	c.answers.set(question{low: keyLo ^ uint64(target)*0x9e3779b97f4a7c15, tag: uint32(keyHi) | 1<<31}, words.Of(t))
}

// addInstantiation is for types that are compared by identity. It returns the type to use, which can be that of another
// process.
func (c *Checker) addInstantiation(target uint32, key CacheHashKey, t *Type) *Type {
	return words.At[Type](c.answers.intern(answerKey(target, key), words.Of(t)))
}

func (c *Checker) getCachedType(key CachedTypeKey) *Type {
	return words.At[Type](c.answers.find(pairKey(answersCached+uint32(key.kind), 0, uint32(key.typeId))))
}

func (c *Checker) setCachedType(key CachedTypeKey, t *Type) {
	c.answers.set(pairKey(answersCached+uint32(key.kind), 0, uint32(key.typeId)), words.Of(t))
}

func (c *Checker) getCachedSignature(key CachedSignatureKey) *Signature {
	return words.At[Signature](c.answers.find(answerKey(words.Of(key.sig), key.key)))
}

func (c *Checker) setCachedSignature(key CachedSignatureKey, signature *Signature) {
	c.answers.set(answerKey(words.Of(key.sig), key.key), words.Of(signature))
}

func propertiesKey(key PropertiesTypesKey) question {
	kind := answersProperties
	if key.includeOrigin {
		kind++
	}
	return pairKey(kind, uint32(key.include), uint32(key.typeId))
}

func (c *Checker) getPropertiesType(key PropertiesTypesKey) *Type {
	return words.At[Type](c.answers.find(propertiesKey(key)))
}

func (c *Checker) setPropertiesType(key PropertiesTypesKey, t *Type) {
	c.answers.set(propertiesKey(key), words.Of(t))
}

func fruitlessKey(sourceId uint32, targetId uint32, noConstraints bool) question {
	kind := answersFruitless
	if noConstraints {
		kind++
	}
	return pairKey(kind, sourceId, targetId)
}

func (c *Checker) getFruitless(sourceId uint32, targetId uint32, noConstraints bool) (uint32, bool) {
	v := c.answers.find(fruitlessKey(sourceId, targetId, noConstraints))
	if v == 0 {
		return 0, false
	}
	return v & variableBits, true
}

func (c *Checker) setFruitless(sourceId uint32, targetId uint32, noConstraints bool, reached uint32) {
	c.answers.set(fruitlessKey(sourceId, targetId, noConstraints), reached|(1<<31))
}
