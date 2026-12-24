// Package textscan finds bytes in comments. The runtime has versions that read eight bytes at a time.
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
