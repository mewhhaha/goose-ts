// Package textscan looks at the bytes of comments, names and paths. The runtime has versions that read eight bytes at a time.
package textscan

// Until3 returns how many bytes come before the first that is a, b, c or not ASCII.
func Until3(text string, a, b, c byte) int {
	i := 0
	for i < len(text) && text[i] < 0x80 && text[i] != a && text[i] != b && text[i] != c {
		i++
	}
	return i
}

// CommentEnd returns the index of the first asterisk with a slash after it, or -1.
func CommentEnd(text string) int {
	for i := 1; i < len(text); i++ {
		if text[i] == '/' && text[i-1] == '*' {
			return i - 1
		}
	}
	return -1
}

// LastLineStart returns the index after the last line break, or 0 if there is none.
func LastLineStart(text string) int {
	for i := len(text); i > 0; i-- {
		switch b := text[i-1]; {
		case b == '\n' || b == '\r':
			return i
		case (b == 0xa8 || b == 0xa9) && i > 2 && text[i-2] == 0x80 && text[i-3] == 0xe2: // U+2028 and U+2029
			return i
		}
	}
	return 0
}

// UntilJSDocMark returns how many bytes come before the first that is a line break, '`', '{', '@' or not ASCII.
func UntilJSDocMark(text string) int {
	i := Until3(text, '\n', '\r', '`')
	for j := 0; j < i; j++ {
		if text[j] == '{' || text[j] == '@' {
			return j
		}
	}
	return i
}

// IdentifierEnd returns how many bytes come before the first that is not a letter, a digit, an underscore or a dollar sign.
func IdentifierEnd(text string) int {
	i := 0
	for i < len(text) && (text[i]|0x20 >= 'a' && text[i]|0x20 <= 'z' || text[i] >= '0' && text[i] <= '9' || text[i] == '_' || text[i] == '$') {
		i++
	}
	return i
}

// SkipSpaces returns how many leading space bytes start text.
func SkipSpaces(text string) int {
	i := 0
	for i < len(text) && text[i] == ' ' {
		i++
	}
	return i
}

// SlashBeforeSlashOrDot returns the index of the first slash that has a slash or a dot after it, or -1.
func SlashBeforeSlashOrDot(text string) int {
	for i := 0; i+1 < len(text); i++ {
		if text[i] == '/' && (text[i+1] == '/' || text[i+1] == '.') {
			return i
		}
	}
	return -1
}

// IsPlainRelativePath reports whether path is names with one slash between them, none of which starts with a dot, and has
// no byte that means something else in some kind of path. The answer can be false for a path with bytes above 0x7f.
func IsPlainRelativePath(path string) bool {
	before := byte('/')
	for i := 0; i < len(path); i++ {
		c := path[i]
		if c >= 0x80 || before == '/' && (c == '/' || c == '.') || c == '\\' || c == ':' || c == '?' || c == '#' || c == '^' {
			return false
		}
		before = c
	}
	return before != '/'
}

// PlainJSONString returns how many bytes come before the first that is a quote, a backslash, a control character or not ASCII.
func PlainJSONString(text string) int {
	i := 0
	for i < len(text) && text[i] >= ' ' && text[i] < 0x80 && text[i] != '"' && text[i] != '\\' {
		i++
	}
	return i
}

// StringEnd returns how many bytes come before the first that is quote, backslash, or a line break.
func StringEnd(text string, quote byte) int {
	i := 0
	for i < len(text) && text[i] != quote && text[i] != '\\' && text[i] != '\n' && text[i] != '\r' {
		i++
	}
	return i
}

// LowerASCII returns text with small letters if it is ASCII. Otherwise it returns false.
func LowerASCII(text string) (string, bool) {
	b := []byte(text)
	for i, c := range b {
		if c >= 0x80 {
			return "", false
		}
		if 'A' <= c && c <= 'Z' {
			b[i] = c + 'a' - 'A'
		}
	}
	return string(b), true
}

// Equal reports whether a and b have the same bytes, with an inline fast path for short strings.
func Equal(a, b string) bool { return a == b }

// Equal16 compares a and b without any call when len <= 16: returns 1 if equal, 0 if unequal, -1 if len > 16.
func Equal16(a, b string) int {
	if a == b {
		return 1
	}
	if len(a) != len(b) || len(a) <= 16 {
		return 0
	}
	return -1
}

// SkipSpacesAt returns how many leading space bytes start text[pos:end].
func SkipSpacesAt(text string, pos, end int) int { return SkipSpaces(text[pos:end]) }

// IdentFastK returns k in 0..7 if bytes 0..k-1 of w are ASCII letters and byte k is a clean ASCII terminator,
// 8 if all 8 bytes are ASCII letters, 9 if terminated by [0-9_$], or -1 if terminated by '\\' or >= 0x80.
func IdentFastK(w uint64) int {
	for k := range 8 {
		c := byte(w >> (k * 8))
		if c|0x20 >= 'a' && c|0x20 <= 'z' {
			continue
		}
		if c >= 0x80 || c == '\\' {
			return -1
		}
		if c >= '0' && c <= '9' || c == '_' || c == '$' {
			return 9
		}
		return k
	}
	return 8
}

// IdentifierEndAt returns the end index of an ASCII identifier starting at pos in text[:end],
// or -1 if terminated by '\\' or a non-ASCII byte.
func IdentifierEndAt(text string, pos, end int) int {
	for pos < end {
		c := text[pos]
		if c >= 0x80 || c == '\\' {
			return -1
		}
		if !(c|0x20 >= 'a' && c|0x20 <= 'z' || c >= '0' && c <= '9' || c == '_' || c == '$') {
			return pos
		}
		pos++
	}
	return pos
}

// StringEndAt returns how many ASCII bytes start text[pos:end] before quote, backslash, line break, or non-ASCII.
func StringEndAt(text string, pos, end int, quote byte) int {
	i := pos
	for i < end && text[i] < 0x80 && text[i] != quote && text[i] != '\\' && text[i] != '\n' && text[i] != '\r' {
		i++
	}
	return i - pos
}

// LineCommentEndAt returns how many ASCII bytes start text[pos:end] before a line break, '@', or non-ASCII.
func LineCommentEndAt(text string, pos, end int) int {
	i := pos
	for i < end && text[i] < 0x80 && text[i] != '\n' && text[i] != '\r' && text[i] != '@' {
		i++
	}
	return i - pos
}

// HalfAt returns 4 little-endian bytes starting at text[pos].
func HalfAt(text string, pos int) uint32 {
	return uint32(text[pos]) | uint32(text[pos+1])<<8 | uint32(text[pos+2])<<16 | uint32(text[pos+3])<<24
}

// WordAt returns 8 little-endian bytes starting at text[pos].
func WordAt(text string, pos int) uint64 {
	return uint64(HalfAt(text, pos)) | uint64(HalfAt(text, pos+4))<<32
}
