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

// sortTypes merges the ascending runs of a list. Types compare as equal only if they are the same.
func sortTypes(types []*Type) {
	n := 1
	for n < len(types) && CompareTypes(types[n-1], types[n]) <= 0 {
		n++
	}
	if n == len(types) {
		return
	}
	if len(types) <= shortRun {
		insertTypes(types, n)
		return
	}
	ends := make([]int32, 0, len(types)/shortRun+2)
	for start := 0; ; {
		// Short runs grow by insertion.
		if least := min(start+shortRun, len(types)); n < least {
			insertTypes(types[start:least], n-start)
			n = least
		}
		ends = append(ends, int32(n))
		if n == len(types) {
			break
		}
		start = n
		n++
		for n < len(types) && CompareTypes(types[n-1], types[n]) <= 0 {
			n++
		}
	}
	spare := make([]*Type, len(types))
	for len(ends) > 1 {
		start, count := 0, 0
		for i := 0; i < len(ends); i += 2 {
			middle := int(ends[i])
			end := middle
			if i+1 < len(ends) {
				end = int(ends[i+1])
				mergeTypes(types[start:end], middle-start, spare)
			}
			ends[count] = int32(end)
			count++
			start = end
		}
		ends = ends[:count]
	}
}

const shortRun = 8

// insertTypes sorts types of which the first n are sorted.
func insertTypes(types []*Type, n int) {
	for ; n < len(types); n++ {
		t := types[n]
		i := n
		for i > 0 && types[i-1] != t && CompareTypes(types[i-1], t) > 0 {
			types[i] = types[i-1]
			i--
		}
		types[i] = t
	}
}

// mergeTypes merges two sorted parts, the first with n types.
func mergeTypes(types []*Type, n int, spare []*Type) {
	if CompareTypes(types[n-1], types[n]) <= 0 {
		return
	}
	first := spare[:n]
	copy(first, types)
	i, j, to := 0, n, 0
	for i < len(first) && j < len(types) {
		if CompareTypes(first[i], types[j]) <= 0 {
			types[to] = first[i]
			i++
		} else {
			types[to] = types[j]
			j++
		}
		to++
	}
	copy(types[to:], first[i:])
}
