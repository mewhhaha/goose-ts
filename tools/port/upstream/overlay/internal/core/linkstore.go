package core

import (
	"github.com/microsoft/TypeScript/tsc/internal/goosert/host"
	"github.com/microsoft/TypeScript/tsc/internal/goosert/words"
)

// Link store
//
// LinkStore has a record of type V for each node, symbol or file that someone asked about. It maps the word position
// of the key in MEM to a stable Arena-allocated *V using a compact cache-line-aligned open-addressed table (8 entries
// per 64-byte cache line). Per-process stores grow in place and recycle their old table memory via words.Give; shared
// stores chain overflow tables lock-free so concurrent readers never lock and concurrent inserts always return the
// same *V.

type linkEntry struct {
	key uint32 // word position + 1 (never 0)
	val uint32 // words.Of(*V)
}

const (
	linkEntryWords = 2
	linkSteps      = 64 // 8 cache lines of 8 entries each
)

type linkTable struct {
	base  uint32 // 16-word (64-byte) aligned start of [mask+1]linkEntry
	mask  uint32 // size - 1 (power of 2)
	count uint32 // live entries (tracked in own / !IsCommon mode)
	next  *linkTable
	lock  uint32
}

func newLinkTable(size int) *linkTable {
	if size < 16 {
		size = 16
	}
	places := make([]linkEntry, size+8)
	return &linkTable{
		base: (words.Of(&places[0]) + 15) &^ 15,
		mask: uint32(size - 1),
	}
}

func hashLinkKey(k uint32) uint32 {
	h := k * 0x9e3779b1
	return h ^ (h >> 16)
}

func (t *linkTable) copyTo(to *linkTable) bool {
	base := to.base
	mask := to.mask
	for ; t != nil; t = t.next {
		for i := range t.mask + 1 {
			from := words.At[linkEntry](t.base + i*linkEntryWords)
			key := from.key
			if key == 0 {
				continue
			}
			first := hashLinkKey(key)
			slot0 := first & 7
			line := first & mask &^ 7
			placed := false
			for range linkSteps / 8 {
				lineBase := base + line*linkEntryWords
				for k := range uint32(8) {
					e := words.At[linkEntry](lineBase + ((slot0+k)&7)*linkEntryWords)
					if e.key == 0 {
						e.key = key
						e.val = from.val
						to.count++
						placed = true
						break
					}
					if e.key == key {
						placed = true
						break
					}
				}
				if placed {
					break
				}
				line = (line + 8) & mask
			}
			if !placed {
				return false
			}
		}
	}
	return true
}

func (t *linkTable) copySized(size int) *linkTable {
	for {
		to := newLinkTable(size)
		if t.copyTo(to) {
			return to
		}
		size *= 2
	}
}

func (t *linkTable) growOwn() {
	oldBase, oldMask := t.base, t.mask
	grown := t.copySized(int(oldMask+1) * 2)
	*t = *grown
	words.Give(oldBase, (oldMask+1)*linkEntryWords)
}

func (t *linkTable) largerShared() *linkTable {
	if t.next == nil {
		if words.Claim(&t.lock) {
			if t.next == nil {
				t.next = newLinkTable(int(t.mask+1) * 2)
			}
			words.Finish(&t.lock)
		} else {
			words.Await(&t.lock)
		}
	}
	return t.next
}

type LinkStore[K comparable, V any] struct {
	table *linkTable
	own   bool // by one process
	arena Arena[V]
}

// Prepare makes what processes need in common, before they are forked.
func (s *LinkStore[K, V]) Prepare() {
	s.PrepareSized(1 << 10)
}

// PrepareSized prepares a shared table with at least minSize slots (a power of two).
func (s *LinkStore[K, V]) PrepareSized(minSize int) {
	if s.table == nil {
		s.table = newLinkTable(minSize)
		return
	}
	if int(s.table.mask+1) < minSize || int(s.table.count)*2 >= int(s.table.mask+1) {
		want := int(s.table.mask+1) * 2
		if want < minSize {
			want = minSize
		}
		s.table = s.table.copySized(want)
	}
}

// Forked gives this process its own memory for new records.
func (s *LinkStore[K, V]) Forked() { s.arena = Arena[V]{} }

// Renew makes the store empty and this process's own, allocating its table lazily on first write.
func (s *LinkStore[K, V]) Renew() {
	s.Forked()
	s.table = nil
	s.own = true
}

// New returns a record that the store does not find.
func (s *LinkStore[K, V]) New() *V { return s.arena.New() }

// GetAt returns the record of the key at a position. It makes one if there is none.
func (s *LinkStore[K, V]) GetAt(at uint32) *V {
	if t := s.table; t != nil {
		k := at + 1
		first := hashLinkKey(k)
		lineBase := t.base + (first&t.mask&^7)*linkEntryWords
		slot := first & 7
		e := words.At[linkEntry](lineBase + slot*linkEntryWords)
		if ek := e.key; ek == k {
			if val := e.val; val != 0 {
				return words.At[V](val)
			}
		} else if ek != 0 {
			e = words.At[linkEntry](lineBase + ((slot+1)&7)*linkEntryWords)
			if e.key == k {
				if val := e.val; val != 0 {
					return words.At[V](val)
				}
			}
		}
	}
	return s.getAtSlow(at)
}

func (s *LinkStore[K, V]) getAtSlow(at uint32) *V {
	k := at + 1
	first := hashLinkKey(k)
	slot0 := first & 7
	if s.own || !host.IsCommon() {
		if s.table == nil {
			s.table = newLinkTable(256)
		}
		t := s.table
		for {
			mask := t.mask
			base := t.base
			line := first & mask &^ 7
			for range linkSteps / 8 {
				lineBase := base + line*linkEntryWords
				for step := range uint32(8) {
					e := words.At[linkEntry](lineBase + ((slot0+step)&7)*linkEntryWords)
					ek := e.key
					if ek == k {
						return words.At[V](e.val)
					}
					if ek == 0 {
						if t.count*5 >= (mask+1)*3 {
							t.growOwn()
							goto retryOwn
						}
						v := s.arena.New()
						e.key = k
						e.val = words.Of(v)
						t.count++
						return v
					}
				}
				line = (line + 8) & mask
			}
			t.growOwn()
		retryOwn:
		}
	}
	if s.table == nil {
		s.Prepare()
	}
	for t := s.table; ; t = t.largerShared() {
		mask := t.mask
		base := t.base
		line := first & mask &^ 7
		for range linkSteps / 8 {
			lineBase := base + line*linkEntryWords
			for step := range uint32(8) {
				e := words.At[linkEntry](lineBase + ((slot0+step)&7)*linkEntryWords)
				ek := e.key
				if ek == 0 {
					ek = words.Take(&e.key, k)
					if ek == 0 {
						v := s.arena.New()
						e.val = words.Of(v)
						return v
					}
				}
				if ek == k {
					val := e.val
					for val == 0 {
						val = host.CompareAndSwap(words.Of(&e.val), 0, 0)
					}
					return words.At[V](val)
				}
			}
			line = (line + 8) & mask
		}
	}
}

// TryGetAt returns the record of the key at a position, or nil.
func (s *LinkStore[K, V]) TryGetAt(at uint32) *V {
	t := s.table
	if t == nil {
		return nil
	}
	k := at + 1
	first := hashLinkKey(k)
	slot0 := first & 7
	for ; t != nil; t = t.next {
		mask := t.mask
		base := t.base
		line := first & mask &^ 7
		for range linkSteps / 8 {
			lineBase := base + line*linkEntryWords
			for step := range uint32(8) {
				e := words.At[linkEntry](lineBase + ((slot0+step)&7)*linkEntryWords)
				ek := e.key
				if ek == k {
					val := e.val
					if val == 0 && !s.own && host.IsCommon() {
						for val == 0 {
							val = host.CompareAndSwap(words.Of(&e.val), 0, 0)
						}
					}
					return words.At[V](val)
				}
				if ek == 0 {
					return nil
				}
			}
			line = (line + 8) & mask
		}
	}
	return nil
}

func (s *LinkStore[K, V]) Get(key K) *V    { return s.GetAt(position(key)) }
func (s *LinkStore[K, V]) Has(key K) bool  { return s.TryGet(key) != nil }
func (s *LinkStore[K, V]) TryGet(key K) *V { return s.TryGetAt(position(key)) }

func position(key any) uint32 { return uint32(host.Share(key)) }

// InlineLinkStore stores dense small records directly inside the lowest spatial radix table, avoiding hash overhead
// and Arena dereferences while preserving cache-line locality across adjacent AST nodes.
const (
	inlineLowBits    = 4
	inlineMiddleBits = 11
	inlineTopBits    = 15
)

type (
	inlineLinkTop         struct{ tables [1 << inlineTopBits]uint32 }
	inlineLinkMiddle      struct{ tables [1 << inlineMiddleBits]uint32 }
	inlineLinkLow[V any]  struct{ records [1 << inlineLowBits]V }
)

func inlineTopIndex(at uint32) uint32    { return at >> (inlineMiddleBits + inlineLowBits + 2) }
func inlineMiddleIndex(at uint32) uint32 { return at >> (inlineLowBits + 2) & (1<<inlineMiddleBits - 1) }
func inlineLowIndex(at uint32) uint32    { return at >> 2 & (1<<inlineLowBits - 1) }

type InlineLinkStore[K comparable, V any] struct {
	root uint32
	own  bool
}

func (s *InlineLinkStore[K, V]) Prepare() {
	if s.root == 0 {
		s.root = words.Of(&inlineLinkTop{})
	}
}

func (s *InlineLinkStore[K, V]) Forked() {}

func (s *InlineLinkStore[K, V]) Renew() {
	s.root = 0
	s.own = true
}

func (s *InlineLinkStore[K, V]) GetAt(at uint32) *V {
	if s.root != 0 {
		if middle := *words.At[uint32](s.root + inlineTopIndex(at)); middle != 0 {
			if low := *words.At[uint32](middle + inlineMiddleIndex(at)); low != 0 {
				return &words.At[inlineLinkLow[V]](low).records[inlineLowIndex(at)]
			}
		}
	}
	return s.getAtSlow(at)
}

func (s *InlineLinkStore[K, V]) getAtSlow(at uint32) *V {
	s.Prepare()
	top := s.root + inlineTopIndex(at)
	middle := *words.At[uint32](top)
	if middle == 0 {
		middle = s.announce(top, words.Of(&inlineLinkMiddle{}))
	}
	slot := middle + inlineMiddleIndex(at)
	low := *words.At[uint32](slot)
	if low == 0 {
		low = s.announce(slot, words.Of(&inlineLinkLow[V]{}))
	}
	return &words.At[inlineLinkLow[V]](low).records[inlineLowIndex(at)]
}

func (s *InlineLinkStore[K, V]) TryGetAt(at uint32) *V {
	if s.root == 0 {
		return nil
	}
	middle := *words.At[uint32](s.root + inlineTopIndex(at))
	if middle == 0 {
		return nil
	}
	low := *words.At[uint32](middle + inlineMiddleIndex(at))
	if low == 0 {
		return nil
	}
	return &words.At[inlineLinkLow[V]](low).records[inlineLowIndex(at)]
}

func (s *InlineLinkStore[K, V]) Get(key K) *V    { return s.GetAt(position(key)) }
func (s *InlineLinkStore[K, V]) Has(key K) bool  { return s.TryGet(key) != nil }
func (s *InlineLinkStore[K, V]) TryGet(key K) *V { return s.TryGetAt(position(key)) }

func (s *InlineLinkStore[K, V]) announce(at uint32, value uint32) uint32 {
	if s.own || !host.IsCommon() {
		*words.At[uint32](at) = value
		return value
	}
	if found := host.CompareAndSwap(at, 0, value); found != 0 {
		return found
	}
	return value
}

// MapLinkStore is a compact per-process store for sparse links (SourceFileLinks, ArrayLiteralLinks, etc.)
// that avoids allocating large tables for a few thousand entries.
type MapLinkStore[K comparable, V any] struct {
	m     map[K]*V
	own   bool
	arena Arena[V]
}

func (s *MapLinkStore[K, V]) Prepare() {}
func (s *MapLinkStore[K, V]) Forked()  { s.arena = Arena[V]{} }

func (s *MapLinkStore[K, V]) Renew() {
	s.m = nil
	s.arena = Arena[V]{}
	s.own = true
}

func (s *MapLinkStore[K, V]) Get(key K) *V {
	if s.m != nil {
		if v := s.m[key]; v != nil {
			return v
		}
	} else {
		s.m = make(map[K]*V)
		if s.own {
			words.Own(s.m)
		}
	}
	v := s.arena.New()
	s.m[key] = v
	return v
}

func (s *MapLinkStore[K, V]) TryGet(key K) *V {
	if s.m == nil {
		return nil
	}
	return s.m[key]
}

func (s *MapLinkStore[K, V]) Has(key K) bool { return s.TryGet(key) != nil }

func (s *MapLinkStore[K, V]) Forget(key K) {
	if s.m != nil {
		delete(s.m, key)
	}
}
