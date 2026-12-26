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
	linkLowBits    = 4 // above those two. Most tables have one or two records, so they are small.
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

// Renew makes the store empty and this process's own.
func (s *LinkStore[K, V]) Renew() {
	s.Forked()
	s.root = words.Of(&linkTop{})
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
	s.Prepare()
	if found := s.find(at); found != 0 {
		return words.At[V](found)
	}
	middle := s.root + linkTopIndex(at)
	if *words.At[uint32](middle) == 0 {
		s.announce(middle, words.Of(&linkMiddle{}))
	}
	low := *words.At[uint32](middle) + linkMiddleIndex(at)
	if *words.At[uint32](low) == 0 {
		s.announce(low, words.Of(&linkLow{}))
	}
	return words.At[V](s.announce(*words.At[uint32](low)+linkLowIndex(at), words.Of(s.arena.New())))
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
	if s.own {
		*words.At[uint32](at) = value
		return value
	}
	if found := host.CompareAndSwap(at, 0, value); found != 0 {
		return found
	}
	return value
}
