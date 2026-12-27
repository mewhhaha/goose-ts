package checker

import (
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
}

type answer struct {
	low   uint64
	tag   uint32 // 0 in a free place
	value uint32 // 0 while a process fills in the place
}

const (
	answerWords = 4
	answerSteps = 64 // Even in a table that is a third full, a few of a million questions need more than 16.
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
	answersProperties // two kinds
	answersCached     = answersProperties + 2
)

// newAnswers returns a table with a number of places that is a power of two.
func newAnswers(size int) *answers {
	// A cache line has four places, so the first one is at the start of a line.
	places := make([]answer, size+4)
	return &answers{base: (words.Of(&places[0]) + 15) &^ 15, mask: uint32(size - 1)}
}

// forked prepares the memory of a table that count processes use from now on. Each does a part. The parts overlap by the
// size of a large page, because they do not start with one.
func (l *answers) forked(rank int, count int) {
	const largePage = 1 << 19 // words
	size := (int(l.mask) + 1) * answerWords
	part := size / count
	host.FillLane(l.base+uint32(part*rank), min(part+largePage, size-part*rank))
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
	for l != nil {
		for step := uint32(0); step < answerSteps; step++ {
			a := l.at(q, step)
			tag := a.tag
			if tag == q.tag && a.low == q.low {
				return a.value
			}
			if tag == 0 {
				return 0
			}
		}
		l = l.next
	}
	return 0
}

// place returns the place of a question, and whether it is a new one that the caller has to fill in. It returns nil if
// there is none left.
func (l *answers) place(q question) (*answer, bool) {
	for step := uint32(0); step < answerSteps; step++ {
		a := l.at(q, step)
		tag := a.tag
		if tag == 0 {
			tag = words.Take(&a.tag, q.tag)
			if tag == 0 {
				return a, true
			}
		}
		if tag == q.tag {
			for a.value == 0 {
				words.Take(&a.value, 0)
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
	for {
		a, added := l.place(q)
		if a != nil {
			if added {
				a.low = q.low
			}
			a.value = value
			return
		}
		l = l.larger()
	}
}

// larger returns the table to go on with when a question has no place in this one.
func (l *answers) larger() *answers {
	if InCommon {
		if l.next == nil {
			words.Publish(&l.next, newAnswers((int(l.mask)+1)*2))
		}
		return l.next
	}
	*l = *l.copy((int(l.mask) + 1) * 4)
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
	for ; l != nil; l = l.next {
		for i := range l.mask + 1 {
			from := words.At[answer](l.base + i*answerWords)
			if from.tag == 0 {
				continue
			}
			a, _ := to.place(question{low: from.low, tag: from.tag})
			if a == nil {
				return false
			}
			a.low = from.low
			a.value = from.value
		}
	}
	return true
}

func (c *Checker) getInstantiation(target uint32, key CacheHashKey) *Type {
	return words.At[Type](c.answers.find(answerKey(target, key)))
}

func (c *Checker) setInstantiation(target uint32, key CacheHashKey, t *Type) {
	c.answers.set(answerKey(target, key), words.Of(t))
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
