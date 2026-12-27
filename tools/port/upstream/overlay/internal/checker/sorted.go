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

func isTypeAfter(t *Type, other *Type) bool {
	if t.flags != other.flags && (t.flags|other.flags)&(TypeFlagsEnumLiteral|TypeFlagsEnum) == 0 {
		return t.flags > other.flags
	}
	return CompareTypes(t, other) > 0
}

const (
	shortRun = 8
	farMerge = 8 // times as many types as the ones that they are merged with
)

// sortTypes merges the ascending runs of a list, whose first n types are sorted. Types compare as equal only if they are
// the same.
func sortTypes(types []*Type, n int) {
	n = max(n, 1)
	for n < len(types) && !isTypeAfter(types[n-1], types[n]) {
		n++
	}
	if n == len(types) {
		return
	}
	if len(types)-n <= shortRun && (len(types) <= shortRun || n >= (len(types)-n)*farMerge) {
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
		for n < len(types) && !isTypeAfter(types[n-1], types[n]) {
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

// insertTypes sorts types of which the first n are sorted.
func insertTypes(types []*Type, n int) {
	for ; n < len(types); n++ {
		t := types[n]
		i := n
		if n > shortRun*2 {
			i = placeOf(types[:n], t)
			copy(types[i+1:n+1], types[i:n])
		} else {
			for i > 0 && types[i-1] != t && isTypeAfter(types[i-1], t) {
				types[i] = types[i-1]
				i--
			}
		}
		types[i] = t
	}
}

// placeOf returns how many of the sorted types belong before another one.
func placeOf(types []*Type, t *Type) int {
	low, high := 0, len(types)
	for low < high {
		middle := (low + high) / 2
		if isTypeAfter(types[middle], t) {
			high = middle
		} else {
			low = middle + 1
		}
	}
	return low
}

// mergeTypes merges two sorted parts, the first with n types.
func mergeTypes(types []*Type, n int, spare []*Type) {
	if !isTypeAfter(types[n-1], types[n]) {
		return
	}
	if more := len(types) - n; n >= more*farMerge {
		// Most types of the first part move together.
		second := spare[:more]
		copy(second, types[n:])
		for i := more - 1; i >= 0; i-- {
			at := placeOf(types[:n], second[i])
			copy(types[at+i+1:], types[at:n])
			types[at+i] = second[i]
			n = at
		}
		return
	}
	first := spare[:n]
	copy(first, types)
	i, j, to := 0, n, 0
	for i < len(first) && j < len(types) {
		if !isTypeAfter(first[i], types[j]) {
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
