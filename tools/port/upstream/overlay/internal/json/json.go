// Package json reads and writes the little JSON the compiler needs outside its own parser: package.json files, source
// maps and quoted values in diagnostics. It follows the rules of encoding/json/v2: reading
// rejects invalid UTF-8 and lone surrogates, writing replaces them.
package json

import (
	"errors"
	"math"
	"strconv"
	"unicode/utf8"

	"github.com/microsoft/TypeScript/tsc/internal/goosert/textscan"
)

type Kind byte

const (
	Null    Kind = 'n'
	Boolean Kind = 't'
	Number  Kind = '0'
	String  Kind = '"'
	Array   Kind = '['
	Object  Kind = '{'
)

// Value is a parsed JSON value. Members keeps every member of an object in source order, duplicates included.
type Value struct {
	Kind     Kind
	Bool     bool
	Number   float64
	Text     string
	Elements []*Value
	Members  []Member
}

type Member struct {
	Name  string
	Value *Value
}

// UniqueMembers returns the members before the first that repeats a name or holds an object that does.
func (v *Value) UniqueMembers() []Member {
	seen := make(map[string]bool, len(v.Members))
	for i, member := range v.Members {
		if seen[member.Name] || !member.Value.unique() {
			return v.Members[:i]
		}
		seen[member.Name] = true
	}
	return v.Members
}

func (v *Value) unique() bool {
	for _, element := range v.Elements {
		if !element.unique() {
			return false
		}
	}
	return len(v.UniqueMembers()) == len(v.Members)
}

var errSyntax = errors.New("invalid JSON")

type reader struct {
	text string
	pos  int
	skip func(name string) bool // the members of the outermost object whose value is not wanted, or nil
}

// Parse reads a text that holds exactly one JSON value.
func Parse(text string) (*Value, error) { return ParseMembers(text, nil) }

// ParseMembers is Parse, except that an outermost object comes without the members that skip reports. These are still read,
// so a mistake in one is an error.
func ParseMembers(text string, skip func(name string) bool) (*Value, error) {
	r := reader{text: text, skip: skip}
	value := r.value(0)
	r.space()
	if value == nil || r.pos != len(text) {
		return nil, errSyntax
	}
	return value, nil
}

func (r *reader) space() {
	text := r.text
	pos := r.pos
	n := len(text)
	for pos < n {
		c := text[pos]
		if c == ' ' || c == '\n' || c == '\t' || c == '\r' {
			pos++
		} else {
			break
		}
	}
	r.pos = pos
}

// next skips space and returns the following byte, or 0 at the end.
func (r *reader) next() byte {
	r.space()
	if r.pos == len(r.text) {
		return 0
	}
	return r.text[r.pos]
}

func (r *reader) word(word string) bool {
	if len(r.text)-r.pos < len(word) || r.text[r.pos:r.pos+len(word)] != word {
		return false
	}
	r.pos += len(word)
	return true
}

func (r *reader) value(depth int) *Value {
	if depth > 10000 {
		return nil
	}
	switch c := r.next(); c {
	case 'n':
		if r.word("null") {
			return &Value{Kind: Null}
		}
	case 't':
		if r.word("true") {
			return &Value{Kind: Boolean, Bool: true}
		}
	case 'f':
		if r.word("false") {
			return &Value{Kind: Boolean}
		}
	case '"':
		if text, ok := r.string(); ok {
			return &Value{Kind: String, Text: text}
		}
	case '[':
		r.pos++
		array := &Value{Kind: Array}
		if r.next() == ']' {
			r.pos++
			return array
		}
		for {
			element := r.value(depth + 1)
			if element == nil {
				return nil
			}
			array.Elements = append(array.Elements, element)
			switch r.next() {
			case ',':
				r.pos++
			case ']':
				r.pos++
				return array
			default:
				return nil
			}
		}
	case '{':
		r.pos++
		object := &Value{Kind: Object}
		if r.next() == '}' {
			r.pos++
			return object
		}
		for {
			if r.next() != '"' {
				return nil
			}
			name, ok := r.string()
			if !ok || r.next() != ':' {
				return nil
			}
			r.pos++
			if depth == 0 && r.skip != nil && r.skip(name) {
				if !r.pass(1) {
					return nil
				}
			} else {
				value := r.value(depth + 1)
				if value == nil {
					return nil
				}
				object.Members = append(object.Members, Member{name, value})
			}
			switch r.next() {
			case ',':
				r.pos++
			case '}':
				r.pos++
				return object
			default:
				return nil
			}
		}
	default:
		if c == '-' || '0' <= c && c <= '9' {
			return r.number()
		}
	}
	return nil
}

// pass reads a value without keeping it or allocating Value nodes.
func (r *reader) pass(depth int) bool {
	if depth > 10000 {
		return false
	}
	switch c := r.next(); c {
	case '"':
		return r.skipString()
	case '{':
		r.pos++
		if r.next() == '}' {
			r.pos++
			return true
		}
		for {
			if r.next() != '"' || !r.skipString() || r.next() != ':' {
				return false
			}
			r.pos++
			if !r.pass(depth + 1) {
				return false
			}
			switch r.next() {
			case ',':
				r.pos++
			case '}':
				r.pos++
				return true
			default:
				return false
			}
		}
	case '[':
		r.pos++
		if r.next() == ']' {
			r.pos++
			return true
		}
		for {
			if !r.pass(depth + 1) {
				return false
			}
			switch r.next() {
			case ',':
				r.pos++
			case ']':
				r.pos++
				return true
			default:
				return false
			}
		}
	case 't':
		return r.word("true")
	case 'f':
		return r.word("false")
	case 'n':
		return r.word("null")
	default:
		if c == '-' || '0' <= c && c <= '9' {
			return r.skipNumber()
		}
		return false
	}
}

func (r *reader) skipNumber() bool {
	r.word("-")
	if !r.word("0") && !r.digits() {
		return false
	}
	if r.word(".") && !r.digits() {
		return false
	}
	if r.word("e") || r.word("E") {
		if !r.word("+") {
			r.word("-")
		}
		if !r.digits() {
			return false
		}
	}
	return true
}

func (r *reader) skipString() bool {
	text := r.text
	n := len(text)
	r.pos++
	r.pos += textscan.PlainJSONString(text[r.pos:])
	if r.pos < n && text[r.pos] == '"' {
		r.pos++
		return true
	}
	for r.pos < n {
		c := text[r.pos]
		switch {
		case c == '"':
			r.pos++
			return true
		case c < ' ':
			return false
		case c >= utf8.RuneSelf:
			char, size := utf8.DecodeRuneInString(text[r.pos:])
			if char == utf8.RuneError && size == 1 {
				return false
			}
			r.pos += size
		case c != '\\':
			r.pos++
		default:
			if r.pos+1 == n {
				return false
			}
			escape := text[r.pos+1]
			r.pos += 2
			switch escape {
			case '"', '\\', '/', 'b', 'f', 'n', 'r', 't':
			case 'u':
				unit, ok := r.hex()
				if !ok {
					return false
				}
				if 0xD800 <= unit && unit < 0xE000 {
					if unit >= 0xDC00 || !r.word("\\u") {
						return false
					}
					low, ok := r.hex()
					if !ok || low < 0xDC00 || low >= 0xE000 {
						return false
					}
				}
			default:
				return false
			}
		}
	}
	return false
}

func (r *reader) digits() bool {
	start := r.pos
	for r.pos < len(r.text) && '0' <= r.text[r.pos] && r.text[r.pos] <= '9' {
		r.pos++
	}
	return r.pos > start
}

func (r *reader) number() *Value {
	start := r.pos
	r.word("-")
	if !r.word("0") && !r.digits() {
		return nil
	}
	if r.word(".") && !r.digits() {
		return nil
	}
	if r.word("e") || r.word("E") {
		if !r.word("+") {
			r.word("-")
		}
		if !r.digits() {
			return nil
		}
	}
	number, _ := strconv.ParseFloat(r.text[start:r.pos], 64) // Too large a number reads as infinity.
	return &Value{Kind: Number, Number: number}
}

func (r *reader) string() (string, bool) {
	r.pos++
	start := r.pos
	r.pos += textscan.PlainJSONString(r.text[start:])
	if r.pos < len(r.text) && r.text[r.pos] == '"' {
		r.pos++
		return r.text[start : r.pos-1], true
	}
	out := []byte(r.text[start:r.pos])
	for r.pos < len(r.text) {
		c := r.text[r.pos]
		switch {
		case c == '"':
			r.pos++
			return string(out), true
		case c < ' ':
			return "", false
		case c >= utf8.RuneSelf:
			char, size := utf8.DecodeRuneInString(r.text[r.pos:])
			if char == utf8.RuneError && size == 1 {
				return "", false
			}
			out = utf8.AppendRune(out, char)
			r.pos += size
		case c != '\\':
			out = append(out, c)
			r.pos++
		default:
			if r.pos+1 == len(r.text) {
				return "", false
			}
			escape := r.text[r.pos+1]
			r.pos += 2
			switch escape {
			case '"', '\\', '/':
				out = append(out, escape)
			case 'b':
				out = append(out, '\b')
			case 'f':
				out = append(out, '\f')
			case 'n':
				out = append(out, '\n')
			case 'r':
				out = append(out, '\r')
			case 't':
				out = append(out, '\t')
			case 'u':
				unit, ok := r.hex()
				if !ok {
					return "", false
				}
				if 0xD800 <= unit && unit < 0xE000 {
					if unit >= 0xDC00 || !r.word("\\u") {
						return "", false
					}
					low, ok := r.hex()
					if !ok || low < 0xDC00 || low >= 0xE000 {
						return "", false
					}
					unit = (unit-0xD800)<<10 + (low - 0xDC00) + 0x10000
				}
				out = utf8.AppendRune(out, unit)
			default:
				return "", false
			}
		}
	}
	return "", false
}

func (r *reader) hex() (rune, bool) {
	if r.pos+4 > len(r.text) {
		return 0, false
	}
	unit, err := strconv.ParseUint(r.text[r.pos:r.pos+4], 16, 16)
	r.pos += 4
	return rune(unit), err == nil
}

// AppendString appends s as a JSON string.
func AppendString(out []byte, s string) []byte {
	const digits = "0123456789abcdef"
	out = append(out, '"')
	for i := 0; i < len(s); {
		c := s[i]
		if c >= utf8.RuneSelf {
			char, size := utf8.DecodeRuneInString(s[i:])
			out = utf8.AppendRune(out, char)
			i += size
			continue
		}
		i++
		switch c {
		case '"', '\\':
			out = append(out, '\\', c)
		case '\b':
			out = append(out, '\\', 'b')
		case '\f':
			out = append(out, '\\', 'f')
		case '\n':
			out = append(out, '\\', 'n')
		case '\r':
			out = append(out, '\\', 'r')
		case '\t':
			out = append(out, '\\', 't')
		default:
			if c < ' ' {
				out = append(out, '\\', 'u', '0', '0', digits[c>>4], digits[c&15])
			} else {
				out = append(out, c)
			}
		}
	}
	return append(out, '"')
}

// AppendNumber appends n as JavaScript prints it.
func AppendNumber(out []byte, n float64) []byte {
	size := math.Abs(n)
	if size != 0 && (size < 1e-6 || size >= 1e21) {
		out = strconv.AppendFloat(out, n, 'e', -1, 64)
		// Go writes at least two exponent digits.
		if end := len(out); end >= 4 && (out[end-3] == '-' || out[end-3] == '+') && out[end-2] == '0' {
			out[end-2] = out[end-1]
			out = out[:end-1]
		}
		return out
	}
	return strconv.AppendFloat(out, n, 'f', -1, 64)
}
