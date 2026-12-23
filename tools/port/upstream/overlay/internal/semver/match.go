package semver

import (
	"strings"
	"unicode/utf8"
)

// The functions here replace the regular expressions of the upstream version.go and version_range.go.

// isIdentifierRune matches (?i)[a-z0-9-]. Case folding also lets in two letters outside ASCII.
func isIdentifierRune(r rune) bool {
	return 'a' <= r && r <= 'z' || 'A' <= r && r <= 'Z' || '0' <= r && r <= '9' || r == '-' || r == '\u017f' || r == '\u212a'
}

func isIdentifier(s string) bool {
	for _, r := range s {
		if !isIdentifierRune(r) {
			return false
		}
	}
	return s != ""
}

// numberEnd returns the end of (0|[1-9]\d*) at i, or i if there is none.
func numberEnd(s string, i int) int {
	if i < len(s) && s[i] == '0' {
		return i + 1
	}
	for i < len(s) && '0' <= s[i] && s[i] <= '9' {
		i++
	}
	return i
}

func isNumericIdentifier(s string) bool { return s != "" && numberEnd(s, 0) == len(s) }

func isPrereleasePart(s string) bool {
	return isIdentifier(s) && (isNumericIdentifier(s) || s[0] < '0' || s[0] > '9')
}

func everyPart(s string, test func(string) bool) bool {
	for _, part := range strings.Split(s, ".") {
		if !test(part) {
			return false
		}
	}
	return true
}

// versionParts holds the major, minor and patch numbers, the prerelease and the build of a version. Missing parts are "".
type versionParts [6]string

// matchVersion matches N(.N(.N(-P)?(+B)?)?)?, where N is a number or, with wildcards, one of x, X and *. The match for
// each part is at the index of its group, as in a submatch slice.
func matchVersion(s string, wildcards bool) (match versionParts, ok bool) {
	i := 0
	for group := 1; ; group++ {
		end := numberEnd(s, i)
		if end == i && wildcards && i < len(s) && (s[i] == 'x' || s[i] == 'X' || s[i] == '*') {
			end++
		}
		if end == i {
			return match, false
		}
		match[group] = s[i:end]
		i = end
		if i == len(s) {
			return match, true
		}
		if group == 3 {
			break
		}
		if s[i] != '.' {
			return match, false
		}
		i++
	}
	for group, mark := range []byte{4: '-', 5: '+'} {
		if group < 4 || i == len(s) || s[i] != mark {
			continue
		}
		start := i + 1
		i = start
		for i < len(s) {
			r, size := utf8.DecodeRuneInString(s[i:])
			if !isIdentifierRune(r) && r != '.' {
				break
			}
			i += size
		}
		if i == start {
			return match, false
		}
		match[group] = s[start:i]
	}
	return match, i == len(s)
}

func isSpace(r rune) bool { return r == ' ' || r == '\t' || r == '\n' || r == '\f' || r == '\r' }

// isPartial matches (?i)[a-z0-9-+.*]+
func isPartial(s string) bool {
	for _, r := range s {
		if !isIdentifierRune(r) && r != '+' && r != '.' && r != '*' {
			return false
		}
	}
	return s != ""
}

// matchHyphen matches two partial versions separated by a hyphen between spaces.
func matchHyphen(s string) (left, right string, ok bool) {
	fields := strings.FieldsFunc(s, isSpace)
	if len(fields) != 3 || fields[1] != "-" || !isPartial(fields[0]) || !isPartial(fields[2]) {
		return "", "", false
	}
	return fields[0], fields[2], true
}

// matchRange matches an optional operator and a partial version.
func matchRange(s string) (operator, partial string, ok bool) {
	size := 0
	if s != "" && strings.IndexByte("~^<>=", s[0]) >= 0 {
		size = 1
		if len(s) > 1 && s[1] == '=' && (s[0] == '<' || s[0] == '>') {
			size = 2
		}
	}
	partial = strings.TrimLeftFunc(s[size:], isSpace)
	return s[:size], partial, isPartial(partial)
}
