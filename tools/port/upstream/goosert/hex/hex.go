// Package hex is the part of encoding/hex that the compiler uses.
package hex

import "errors"

const digits = "0123456789abcdef"

func EncodeToString(src []byte) string {
	out := make([]byte, 0, len(src)*2)
	for _, b := range src {
		out = append(out, digits[b>>4], digits[b&15])
	}
	return string(out)
}

func DecodeString(s string) ([]byte, error) {
	if len(s)%2 != 0 {
		return nil, errors.New("encoding/hex: odd length hex string")
	}
	out := make([]byte, 0, len(s)/2)
	for i := 0; i < len(s); i += 2 {
		high, low := digit(s[i]), digit(s[i+1])
		if high > 15 || low > 15 {
			return nil, errors.New("encoding/hex: invalid byte")
		}
		out = append(out, high<<4|low)
	}
	return out, nil
}

func digit(c byte) byte {
	switch {
	case '0' <= c && c <= '9':
		return c - '0'
	case 'a' <= c && c <= 'f':
		return c - 'a' + 10
	case 'A' <= c && c <= 'F':
		return c - 'A' + 10
	}
	return 255
}
