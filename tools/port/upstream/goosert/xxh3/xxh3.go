// Package xxh3 stands in for github.com/zeebo/xxh3. It computes MurmurHash3 x64 128: only the identity of keys depends
// on the values, never the output, and 64-bit products are cheaper to translate than 128-bit ones.
package xxh3

type Uint128 struct {
	Hi, Lo uint64
}

const (
	c1 = 0x87c37b91114253d5
	c2 = 0x4cf5ad432745937f
)

func mix(k uint64) uint64 {
	k ^= k >> 33
	k *= 0xff51afd7ed558ccd
	k ^= k >> 33
	k *= 0xc4ceb9fe1a85ec53
	return k ^ k>>33
}

func block(h1, h2, k1, k2 uint64) (uint64, uint64) {
	k1 *= c1
	k1 = k1<<31 | k1>>33
	h1 ^= k1 * c2
	h1 = h1<<27 | h1>>37
	h1 = (h1+h2)*5 + 0x52dce729
	k2 *= c2
	k2 = k2<<33 | k2>>31
	h2 ^= k2 * c1
	h2 = h2<<31 | h2>>33
	h2 = (h2+h1)*5 + 0x38495ab5
	return h1, h2
}

func finish(h1, h2, k1, k2 uint64, n int) Uint128 {
	k2 *= c2
	k2 = k2<<33 | k2>>31
	h2 ^= k2 * c1
	k1 *= c1
	k1 = k1<<31 | k1>>33
	h1 ^= k1 * c2
	h1 ^= uint64(n)
	h2 ^= uint64(n)
	h1 += h2
	h2 += h1
	h1 = mix(h1)
	h2 = mix(h2)
	h1 += h2
	h2 += h1
	return Uint128{Hi: h1, Lo: h2}
}

func Hash128(b []byte) Uint128 {
	var h1, h2, k1, k2 uint64
	i := 0
	for ; i+16 <= len(b); i += 16 {
		p := b[i : i+16]
		k1 = uint64(p[0]) | uint64(p[1])<<8 | uint64(p[2])<<16 | uint64(p[3])<<24 |
			uint64(p[4])<<32 | uint64(p[5])<<40 | uint64(p[6])<<48 | uint64(p[7])<<56
		k2 = uint64(p[8]) | uint64(p[9])<<8 | uint64(p[10])<<16 | uint64(p[11])<<24 |
			uint64(p[12])<<32 | uint64(p[13])<<40 | uint64(p[14])<<48 | uint64(p[15])<<56
		h1, h2 = block(h1, h2, k1, k2)
	}
	k1, k2 = 0, 0
	for j := i; j < len(b); j++ {
		if n := j - i; n < 8 {
			k1 |= uint64(b[j]) << (8 * n)
		} else {
			k2 |= uint64(b[j]) << (8 * (n - 8))
		}
	}
	return finish(h1, h2, k1, k2, len(b))
}

func HashString128(s string) Uint128 {
	var h1, h2, k1, k2 uint64
	i := 0
	for ; i+16 <= len(s); i += 16 {
		k1 = uint64(s[i]) | uint64(s[i+1])<<8 | uint64(s[i+2])<<16 | uint64(s[i+3])<<24 |
			uint64(s[i+4])<<32 | uint64(s[i+5])<<40 | uint64(s[i+6])<<48 | uint64(s[i+7])<<56
		k2 = uint64(s[i+8]) | uint64(s[i+9])<<8 | uint64(s[i+10])<<16 | uint64(s[i+11])<<24 |
			uint64(s[i+12])<<32 | uint64(s[i+13])<<40 | uint64(s[i+14])<<48 | uint64(s[i+15])<<56
		h1, h2 = block(h1, h2, k1, k2)
	}
	k1, k2 = 0, 0
	for j := i; j < len(s); j++ {
		if n := j - i; n < 8 {
			k1 |= uint64(s[j]) << (8 * n)
		} else {
			k2 |= uint64(s[j]) << (8 * (n - 8))
		}
	}
	return finish(h1, h2, k1, k2, len(s))
}

// Add mixes a word into two independent sums, each of which changes with every change to v.
func Add(h1, h2, v uint64) (uint64, uint64) {
	h1 = (h1 ^ v) * 0x9e3779b97f4a7c15
	h2 = ((h2<<29 | h2>>35) + v) * c1
	return h1 ^ h1>>32, h2 ^ h2>>31
}

func Finish(h1, h2 uint64) Uint128 { return Uint128{Hi: mix(h1 + 1), Lo: mix(h2 + 1)} }
