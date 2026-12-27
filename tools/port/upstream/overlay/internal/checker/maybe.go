package checker

import "slices"

// Comparisons in progress count as true until their end. maybeKeys has them in order. Only when there are more than this
// many, maybeKeysSet has them too.
const maybeScan = 16

func (r *Relater) isMaybe(id CacheHashKey) bool {
	if len(r.maybeKeys) > maybeScan {
		return r.maybeKeysSet.Has(id)
	}
	return slices.Contains(r.maybeKeys, id)
}

// keepMaybe is called after a key was added.
func (r *Relater) keepMaybe(id CacheHashKey) {
	switch {
	case len(r.maybeKeys) == maybeScan+1:
		for _, key := range r.maybeKeys {
			r.maybeKeysSet.Add(key)
		}
	case len(r.maybeKeys) > maybeScan:
		r.maybeKeysSet.Add(id)
	}
}

func (r *Relater) dropMaybe(start int) {
	if start <= maybeScan {
		if len(r.maybeKeys) > maybeScan {
			r.maybeKeysSet.Clear()
		}
	} else {
		for _, key := range r.maybeKeys[start:] {
			r.maybeKeysSet.Delete(key)
		}
	}
	r.maybeKeys = r.maybeKeys[:start]
}
