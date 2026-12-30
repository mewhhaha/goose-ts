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

func (c *Checker) setRelated(r *Relation, key CacheHashKey, result RelationComparisonResult) {
	r.count++
	c.answers.set(answerKey(words.Of(r), key), uint32(result))
}

func (r *Relation) size() int { return r.count }
