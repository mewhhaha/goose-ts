package checker

import "github.com/microsoft/TypeScript/tsc/internal/goosert/words"

// Relation has the results of comparing two types. Processes that check with a common checker add to it all the time, so
// it has several maps: only those that add to the same one wait for each other.
type Relation struct {
	results [relationMaps]map[CacheHashKey]RelationComparisonResult
}

const relationMaps = 16

func (r *Relation) of(key CacheHashKey) *map[CacheHashKey]RelationComparisonResult {
	return &r.results[key.Hi>>60]
}

func (r *Relation) get(key CacheHashKey) RelationComparisonResult { return (*r.of(key))[key] }

func (r *Relation) set(key CacheHashKey, result RelationComparisonResult) {
	results := r.of(key)
	if *results == nil {
		*results = make(map[CacheHashKey]RelationComparisonResult)
	}
	(*results)[key] = result
}

func (r *Relation) size() int {
	size := 0
	for _, results := range r.results {
		size += len(results)
	}
	return size
}

// prepare makes room in the maps, before other processes use them.
func (r *Relation) prepare(room int) {
	for i := range r.results {
		if r.results[i] == nil {
			r.results[i] = make(map[CacheHashKey]RelationComparisonResult)
		}
		words.Reserve(r.results[i], room)
	}
}
