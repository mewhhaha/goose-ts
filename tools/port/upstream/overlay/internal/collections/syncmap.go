package collections

import (
	"iter"
	"maps"
)

// SyncMap is a map. The program has one thread, so it needs no locks.
type SyncMap[K comparable, V any] struct {
	m map[K]V
}

func (s *SyncMap[K, V]) Load(key K) (value V, ok bool) {
	value, ok = s.m[key]
	return value, ok
}

func (s *SyncMap[K, V]) Store(key K, value V) {
	if s.m == nil {
		s.m = make(map[K]V)
	}
	s.m[key] = value
}

func (s *SyncMap[K, V]) LoadOrStore(key K, value V) (actual V, loaded bool) {
	if actual, loaded = s.m[key]; loaded {
		return actual, true
	}
	s.Store(key, value)
	return value, false
}

func (s *SyncMap[K, V]) Delete(key K) { delete(s.m, key) }

func (s *SyncMap[K, V]) Clear() { clear(s.m) }

func (s *SyncMap[K, V]) Range(f func(key K, value V) bool) {
	for key, value := range s.m {
		if !f(key, value) {
			return
		}
	}
}

func (s *SyncMap[K, V]) Size() int { return len(s.m) }

func (s *SyncMap[K, V]) ToMap() map[K]V {
	m := make(map[K]V, len(s.m))
	maps.Copy(m, s.m)
	return m
}

func (s *SyncMap[K, V]) Keys() iter.Seq[K] { return maps.Keys(s.m) }

func (s *SyncMap[K, V]) Clone() *SyncMap[K, V] { return &SyncMap[K, V]{m: s.ToMap()} }
