// Package words turns pointers into numbers and back. In the translated program a pointer is a number.
package words

// Of returns the number of a pointer. A nil pointer has the number 0.
func Of[T any](pointer *T) uint32 { panic("words: only the translated program has these") }

// At returns the pointer with the given number, which must have come from a pointer of the same type.
func At[T any](number uint32) *T { panic("words: only the translated program has these") }
