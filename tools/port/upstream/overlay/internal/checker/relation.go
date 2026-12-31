package checker

import (
	"github.com/microsoft/TypeScript/tsc/internal/goosert/words"
)

// Relation is a way to compare two types. The results of all relations are in Checker.answers.
type Relation struct {
	count int // the results that this process has added
}

func (c *Checker) getRelated(r *Relation, key CacheHashKey) RelationComparisonResult {
	return RelationComparisonResult(c.answers.find(answerKey(words.Of(r), key)))
}

func (c *Checker) getRelatedParts(r *Relation, keyHi, keyLo uint64) RelationComparisonResult {
	return RelationComparisonResult(c.answers.find(question{low: keyLo ^ uint64(words.Of(r))*0x9e3779b97f4a7c15, tag: uint32(keyHi) | 1<<31}))
}

func (c *Checker) getRelatedPartsDirect(r *Relation, keyHi, keyLo uint64) (RelationComparisonResult, bool) {
	v, ok := c.answers.findDirect(question{low: keyLo ^ uint64(words.Of(r))*0x9e3779b97f4a7c15, tag: uint32(keyHi) | 1<<31})
	return RelationComparisonResult(v), ok
}

func (c *Checker) setRelated(r *Relation, key CacheHashKey, result RelationComparisonResult) {
	r.count++
	c.answers.set(answerKey(words.Of(r), key), uint32(result))
}

func (c *Checker) setRelatedParts(r *Relation, keyHi, keyLo uint64, result RelationComparisonResult) {
	r.count++
	c.answers.set(question{low: keyLo ^ uint64(words.Of(r))*0x9e3779b97f4a7c15, tag: uint32(keyHi) | 1<<31}, uint32(result))
}

func (r *Relation) size() int { return r.count }
