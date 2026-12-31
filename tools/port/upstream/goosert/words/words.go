// Package words turns pointers into numbers and back. In the translated program a pointer is a number.
package words

// Of returns the number of a pointer. A nil pointer has the number 0.
func Of[T any](pointer *T) uint32 { panic("words: only the translated program has these") }

// At returns the pointer with the given number, which must have come from a pointer of the same type.
func At[T any](number uint32) *T { panic("words: only the translated program has these") }

// The processes that check a program can use the same memory, see checker/common.go. What one of them makes must be
// finished before the others can find it.

// Publish stores a value unless another process has stored one. It returns the one that is there.
func Publish[T any](place **T, value *T) *T {
	if *place == nil {
		*place = value
	}
	return *place
}

// PublishMap is Publish for maps.
func PublishMap[K comparable, V any](place *map[K]V, value map[K]V) map[K]V {
	if *place == nil {
		*place = value
	}
	return *place
}

// PublishSlice is Publish for slices.
func PublishSlice[T any](place *[]T, value []T) []T {
	if *place == nil {
		*place = value
	}
	return *place
}

// Intern adds an entry to a map unless it has one with this key. It returns the value that the map has.
func Intern[K comparable, V any](m map[K]V, key K, value V) V {
	if found, ok := m[key]; ok {
		return found
	}
	m[key] = value
	return value
}

// Own tells that no other process will ever use a map, so that nothing has to lock it.
func Own[K comparable, V any](m map[K]V) {}

// Reserve makes room for a number of entries, a power of two, in a map that no other process uses yet.
func Reserve[K comparable, V any](m map[K]V, room int) {}

// Give returns words that only this process has ever reached, so later small allocations can reuse them.
func Give(at uint32, count uint32) {}

// Claim reports whether this process is to fill in what the word stands for, and then call Finish.
func Claim(word *uint32) bool { *word = 1; return true }

// Finish tells the others that it is filled in.
func Finish(word *uint32) { *word = 2 }

// Await waits for Finish.
func Await(word *uint32) {}

// AwaitNonZero waits until a word becomes non-zero and returns its value.
func AwaitNonZero(word *uint32) uint32 { return *word }

// Take stores a value in a word that is 0. It returns what the word was before.
func Take(word *uint32, value uint32) uint32 {
	found := *word
	if found == 0 {
		*word = value
	}
	return found
}

// Or sets bits in a uint32 word atomically when other processes share memory.
func Or[T ~uint32](word *T, bits T) {
	*word |= bits
}

// OrByte sets bits in a uint8 struct field atomically when other processes share memory.
func OrByte(place *uint8, bits uint8) {
	*place |= bits
}
