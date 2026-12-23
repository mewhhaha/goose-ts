// Package locale checks language tags. Diagnostics are always in English.
package locale

import "strings"

type Locale string

var Default Locale

func (l Locale) String() string { return string(l) }

// Parse reports whether s has the form of an IETF BCP 47 tag: a language, then an optional script, region, variants,
// extensions and private use subtags. Unlike golang.org/x/text it does not look subtags up in the registry.
func Parse(s string) (locale Locale, ok bool) {
	if s == "" {
		return "", false
	}
	parts := strings.Split(strings.ReplaceAll(s, "_", "-"), "-")
	for _, part := range parts {
		if !isSubtag(part) {
			return "", false
		}
	}
	first := strings.ToLower(parts[0])
	if first == "x" || first == "i" {
		return Locale(s), len(parts) > 1
	}
	if len(first) < 2 || len(first) > 3 || !isAlphabetic(first) {
		return "", false
	}
	i := 1
	if i < len(parts) && len(parts[i]) == 3 && isAlphabetic(parts[i]) {
		i++
	}
	if i < len(parts) && len(parts[i]) == 4 && isAlphabetic(parts[i]) {
		i++
	}
	if i < len(parts) && (len(parts[i]) == 2 && isAlphabetic(parts[i]) || len(parts[i]) == 3 && isNumeric(parts[i])) {
		i++
	}
	for i < len(parts) && (len(parts[i]) >= 5 || len(parts[i]) == 4 && isNumeric(parts[i][:1])) {
		i++
	}
	// An extension is a single character followed by at least one longer subtag.
	for i < len(parts) {
		if len(parts[i]) != 1 || i+1 == len(parts) || len(parts[i+1]) == 1 {
			return "", false
		}
		private := parts[i] == "x" || parts[i] == "X"
		for i++; i < len(parts) && (private || len(parts[i]) > 1); i++ {
		}
	}
	return Locale(s), true
}

func isSubtag(s string) bool {
	if len(s) == 0 || len(s) > 8 {
		return false
	}
	for i := range len(s) {
		if !isAlphabetic(s[i:i+1]) && !isNumeric(s[i:i+1]) {
			return false
		}
	}
	return true
}

func isAlphabetic(s string) bool {
	for i := range len(s) {
		if c := s[i] | 0x20; c < 'a' || c > 'z' {
			return false
		}
	}
	return true
}

func isNumeric(s string) bool {
	for i := range len(s) {
		if s[i] < '0' || s[i] > '9' {
			return false
		}
	}
	return true
}
