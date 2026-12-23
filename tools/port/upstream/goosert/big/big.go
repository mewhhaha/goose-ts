// Package big is the part of math/big that number and bigint literals use.
package big

import "math"

// Int is an unsigned integer in base 1<<32, least significant word first, without leading zero words, and a sign.
type Int struct {
	negative bool
	words    []uint32
}

func NewInt(x int64) *Int {
	z := &Int{negative: x < 0}
	u := uint64(x)
	if x < 0 {
		u = -u
	}
	for ; u != 0; u >>= 32 {
		z.words = append(z.words, uint32(u))
	}
	return z
}

func (z *Int) multiplyAdd(factor, term uint32) {
	carry := uint64(term)
	for i, w := range z.words {
		carry += uint64(w) * uint64(factor)
		z.words[i] = uint32(carry)
		carry >>= 32
	}
	if carry != 0 {
		z.words = append(z.words, uint32(carry))
	}
}

// SetString reads digits after an optional 0b, 0o or 0x prefix that sets the base.
func (z *Int) SetString(s string, base int) (*Int, bool) {
	z.words, z.negative = nil, false
	base = 10
	if len(s) > 1 && s[0] == '0' {
		switch s[1] {
		case 'b', 'B':
			base = 2
		case 'o', 'O':
			base = 8
		case 'x', 'X':
			base = 16
		}
		if base != 10 {
			s = s[2:]
		}
	}
	if s == "" {
		return nil, false
	}
	for i := range len(s) {
		c := s[i]
		digit := 99
		switch {
		case '0' <= c && c <= '9':
			digit = int(c - '0')
		case 'a' <= c && c <= 'f':
			digit = int(c-'a') + 10
		case 'A' <= c && c <= 'F':
			digit = int(c-'A') + 10
		}
		if digit >= base {
			return nil, false
		}
		z.multiplyAdd(uint32(base), uint32(digit))
	}
	return z, true
}

func (z *Int) String() string {
	if len(z.words) == 0 {
		return "0"
	}
	words := append([]uint32(nil), z.words...)
	var reversed []byte
	for len(words) > 0 {
		remainder := uint64(0)
		for i := len(words) - 1; i >= 0; i-- {
			remainder = remainder<<32 | uint64(words[i])
			words[i] = uint32(remainder / 1000000000)
			remainder %= 1000000000
		}
		for len(words) > 0 && words[len(words)-1] == 0 {
			words = words[:len(words)-1]
		}
		for range 9 {
			reversed = append(reversed, byte('0'+remainder%10))
			remainder /= 10
		}
	}
	n := len(reversed)
	for reversed[n-1] == '0' {
		n--
	}
	out := make([]byte, 0, n+1)
	if z.negative {
		out = append(out, '-')
	}
	for i := n - 1; i >= 0; i-- {
		out = append(out, reversed[i])
	}
	return string(out)
}

func multiply(x, y []uint32) []uint32 {
	if len(x) == 0 || len(y) == 0 {
		return nil
	}
	out := make([]uint32, len(x)+len(y))
	for i, a := range x {
		carry := uint64(0)
		for j, b := range y {
			carry += uint64(a)*uint64(b) + uint64(out[i+j])
			out[i+j] = uint32(carry)
			carry >>= 32
		}
		out[i+len(y)] = uint32(carry)
	}
	for len(out) > 0 && out[len(out)-1] == 0 {
		out = out[:len(out)-1]
	}
	return out
}

// Exp sets z to x**y for y >= 0. There is no modulus.
func (z *Int) Exp(x, y *Int) *Int {
	result := []uint32{1}
	square := x.words
	for i, w := range y.words {
		for bit := range 32 {
			if w>>bit&1 != 0 {
				result = multiply(result, square)
			}
			if i < len(y.words)-1 || w>>bit > 1 {
				square = multiply(square, square)
			}
		}
	}
	z.words = result
	z.negative = x.negative && len(y.words) > 0 && y.words[0]&1 != 0
	return z
}

// Float64 rounds to the nearest float64, with ties to even.
func (z *Int) Float64() float64 {
	n := len(z.words)
	if n == 0 {
		return 0
	}
	length := n * 32
	for top := z.words[n-1]; top < 1<<31; top <<= 1 {
		length--
	}
	// The top 64 bits, with every lower bit that is set recorded in the lowest one.
	var mantissa uint64
	bit := func(i int) uint64 {
		if i < 0 {
			return 0
		}
		return uint64(z.words[i/32]>>(i%32)) & 1
	}
	for i := range 64 {
		mantissa = mantissa<<1 | bit(length-1-i)
	}
	for i := length - 65; i >= 0; i-- {
		if bit(i) != 0 {
			mantissa |= 1
			break
		}
	}
	rounded := mantissa >> 11
	if low := mantissa & 2047; low > 1024 || low == 1024 && rounded&1 != 0 {
		rounded++
	}
	value := math.Inf(1)
	if length <= 1024 {
		value = float64(rounded)
		for exponent := length - 53; exponent != 0; {
			if exponent > 0 {
				value *= 2
				exponent--
			} else {
				value /= 2
				exponent++
			}
		}
	}
	if z.negative {
		value = -value
	}
	return value
}
