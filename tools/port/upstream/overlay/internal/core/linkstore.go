package core

import (
	"github.com/microsoft/TypeScript/tsc/internal/goosert/host"
	"github.com/microsoft/TypeScript/tsc/internal/goosert/words"
)

// Link store

// LinkStore has a record of type V for each node, symbol or file that someone asked about. It finds the record by the
// position of the key in memory, in tables of three levels. Several processes can use one store at the same time: a
// table or record that has been stored stays where it is, and the first one counts.
type LinkStore[K comparable, V any] struct {
	root  uint32
	own   bool // by one process
	arena Arena[V]
}

// A position counts words. Keys are longer than four of them, so the last two bits of a position do not tell two apart.
const (
	linkLowBits    = 4
	linkMiddleBits = 11
	linkTopBits    = 15
)

type (
	linkTop    struct{ tables [1 << linkTopBits]uint32 }
	linkMiddle struct{ tables [1 << linkMiddleBits]uint32 }
	linkLow    struct{ records [1 << linkLowBits]uint32 }
)

func linkTopIndex(at uint32) uint32    { return at >> (linkMiddleBits + linkLowBits + 2) }
func linkMiddleIndex(at uint32) uint32 { return at >> (linkLowBits + 2) & (1<<linkMiddleBits - 1) }
func linkLowIndex(at uint32) uint32    { return at >> 2 & (1<<linkLowBits - 1) }

// Prepare makes what processes need in common, before they are forked.
func (s *LinkStore[K, V]) Prepare() {
	if s.root == 0 {
		s.root = words.Of(&linkTop{})
	}
}

// Forked gives this process its own memory for new records.
func (s *LinkStore[K, V]) Forked() { s.arena = Arena[V]{} }

// Renew makes the store empty and this process's own, allocating its root lazily on first write.
func (s *LinkStore[K, V]) Renew() {
	s.Forked()
	s.root = 0
	s.own = true
}

// New returns a record that the store does not find.
func (s *LinkStore[K, V]) New() *V { return s.arena.New() }

func (s *LinkStore[K, V]) find(at uint32) uint32 {
	middle := *words.At[uint32](s.root + linkTopIndex(at))
	if middle == 0 {
		return 0
	}
	low := *words.At[uint32](middle + linkMiddleIndex(at))
	if low == 0 {
		return 0
	}
	return *words.At[uint32](low + linkLowIndex(at))
}

// GetAt returns the record of the key at a position. It makes one if there is none.
func (s *LinkStore[K, V]) GetAt(at uint32) *V {
	if s.root != 0 {
		if middle := *words.At[uint32](s.root + linkTopIndex(at)); middle != 0 {
			if low := *words.At[uint32](middle + linkMiddleIndex(at)); low != 0 {
				if found := *words.At[uint32](low + linkLowIndex(at)); found != 0 {
					return words.At[V](found)
				}
			}
		}
	}
	return s.getAtSlow(at)
}

func (s *LinkStore[K, V]) getAtSlow(at uint32) *V {
	s.Prepare()
	top := s.root + linkTopIndex(at)
	middle := *words.At[uint32](top)
	if middle == 0 {
		middle = s.announce(top, words.Of(&linkMiddle{}))
	}
	slot := middle + linkMiddleIndex(at)
	low := *words.At[uint32](slot)
	if low == 0 {
		low = s.announce(slot, words.Of(&linkLow{}))
	}
	record := low + linkLowIndex(at)
	found := *words.At[uint32](record)
	if found == 0 {
		found = s.announce(record, words.Of(s.arena.New()))
	}
	return words.At[V](found)
}

// TryGetAt returns the record of the key at a position, or nil.
func (s *LinkStore[K, V]) TryGetAt(at uint32) *V {
	if s.root == 0 {
		return nil
	}
	return words.At[V](s.find(at))
}

func (s *LinkStore[K, V]) Get(key K) *V    { return s.GetAt(position(key)) }
func (s *LinkStore[K, V]) Has(key K) bool  { return s.TryGet(key) != nil }
func (s *LinkStore[K, V]) TryGet(key K) *V { return s.TryGetAt(position(key)) }

func position(key any) uint32 { return uint32(host.Share(key)) }

// announce stores a position in a word that is still 0. It returns what the word has then.
func (s *LinkStore[K, V]) announce(at uint32, value uint32) uint32 {
	if s.own || !host.IsCommon() {
		*words.At[uint32](at) = value
		return value
	}
	if found := host.CompareAndSwap(at, 0, value); found != 0 {
		return found
	}
	return value
}

// InlineLinkStore stores small records of type V directly inside the lowest radix table, avoiding an Arena
// allocation and an extra pointer chase per lookup while preserving spatial locality across adjacent keys.
type InlineLinkStore[K comparable, V any] struct {
	root uint32
	own  bool
}

type inlineLinkLow[V any] struct {
	records [1 << linkLowBits]V
}

func (s *InlineLinkStore[K, V]) Prepare() {
	if s.root == 0 {
		s.root = words.Of(&linkTop{})
	}
}

func (s *InlineLinkStore[K, V]) Forked() {}

func (s *InlineLinkStore[K, V]) Renew() {
	s.root = 0
	s.own = true
}

func (s *InlineLinkStore[K, V]) GetAt(at uint32) *V {
	if s.root != 0 {
		if middle := *words.At[uint32](s.root + linkTopIndex(at)); middle != 0 {
			if low := *words.At[uint32](middle + linkMiddleIndex(at)); low != 0 {
				return &words.At[inlineLinkLow[V]](low).records[linkLowIndex(at)]
			}
		}
	}
	return s.getAtSlow(at)
}

func (s *InlineLinkStore[K, V]) getAtSlow(at uint32) *V {
	s.Prepare()
	top := s.root + linkTopIndex(at)
	middle := *words.At[uint32](top)
	if middle == 0 {
		middle = s.announce(top, words.Of(&linkMiddle{}))
	}
	slot := middle + linkMiddleIndex(at)
	low := *words.At[uint32](slot)
	if low == 0 {
		low = s.announce(slot, words.Of(&inlineLinkLow[V]{}))
	}
	return &words.At[inlineLinkLow[V]](low).records[linkLowIndex(at)]
}

func (s *InlineLinkStore[K, V]) TryGetAt(at uint32) *V {
	if s.root == 0 {
		return nil
	}
	middle := *words.At[uint32](s.root + linkTopIndex(at))
	if middle == 0 {
		return nil
	}
	low := *words.At[uint32](middle + linkMiddleIndex(at))
	if low == 0 {
		return nil
	}
	return &words.At[inlineLinkLow[V]](low).records[linkLowIndex(at)]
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
// that avoids allocating 128-256 KiB radix top tables and 8 KiB middle tables for a few thousand entries.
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
		if v := s.m[key]; v != nil {
			var none V
			*v = none
		}
	}
}
