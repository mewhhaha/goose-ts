// Package textscan finds bytes in comments and names. The runtime has versions that read eight bytes at a time.
package textscan

// Until3 returns how many bytes come before the first that is a, b, c or not ASCII.
func Until3(text string, a, b, c byte) int {
	i := 0
	for i < len(text) && text[i] < 0x80 && text[i] != a && text[i] != b && text[i] != c {
		i++
	}
	return i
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
