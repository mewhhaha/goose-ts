package main

import (
	"sort"
	"strconv"
	"strings"
	"unicode"
	"unicode/utf16"
	"unicode/utf8"

	"github.com/mewhhaha/ts-goose/tools/port/host"
)

func out(parts ...string) { host.WriteStdout(strings.Join(parts, "|") + "\n") }
func n(v int) string      { return strconv.Itoa(v) }

type byLen []string

func (b byLen) Len() int           { return len(b) }
func (b byLen) Less(i, j int) bool { return len(b[i]) < len(b[j]) }
func (b byLen) Swap(i, j int)      { b[i], b[j] = b[j], b[i] }

func main() {
	s := "héllo, 世界 🎉\xff!"
	for i, r := range s {
		out(n(i), n(int(r)), string(r))
	}
	out(n(len(s)), n(utf8.RuneCountInString(s)), n(len([]rune(s))), string([]rune(s)[7:9]))
	b := []byte("abc")
	t := string(b)
	b[0] = 'X'
	out(t, string(b), t[1:], t[:1], string(t[1]))
	x := "ab"
	y := x + "c"
	z := x + "d"
	out(x, y, z, strconv.FormatBool(x < y), strconv.FormatBool(y == "abc"), strconv.FormatBool(y >= z))
	var sb strings.Builder
	for i := range 5 {
		sb.WriteString(n(i))
		sb.WriteByte(',')
		sb.WriteRune('é')
	}
	out(sb.String(), n(sb.Len()))
	out(strings.Split("a,b,,c", ",")...)
	out(strings.Fields("  a b   c ")...)
	out(strings.ToUpper("straße é"), strings.ToLower("ÀBC"), strings.TrimSpace("  x \n"), strings.TrimLeft("xxabc", "x"), strings.TrimSuffix("file.ts", ".ts"))
	out(strings.Replace("aaa", "a", "b", 2), strings.ReplaceAll("a.b.c", ".", "::"), n(strings.Index("chicken", "ken")), n(strings.LastIndex("go gopher", "go")), n(strings.IndexAny("golang", "ny")))
	out(strconv.FormatBool(strings.HasPrefix("prefix", "pre")), strconv.FormatBool(strings.Contains("abc", "bd")), strconv.FormatBool(strings.EqualFold("Go", "GO")), n(strings.Count("cheese", "e")), n(strings.Count("abc", "")))
	before, after, ok := strings.Cut("key=value", "=")
	out(before, after, strconv.FormatBool(ok))
	out(strconv.Quote("a\"b\n\x00é\u2028"), strconv.QuoteToASCII("é🎉"))
	u, err := strconv.Unquote(`"a\tb\u00e9"`)
	out(u, strconv.FormatBool(err == nil))
	out(strings.Map(func(r rune) rune {
		if r == 'a' {
			return -1
		}
		return unicode.ToUpper(r)
	}, "banana"))
	out(strconv.FormatBool(unicode.IsLetter('世')), strconv.FormatBool(unicode.IsDigit('5')), strconv.FormatBool(unicode.IsSpace('\u00a0')), strconv.FormatBool(unicode.IsUpper('É')), strconv.FormatBool(unicode.Is(unicode.Greek, 'λ')))
	r1, r2 := utf16.EncodeRune('🎉')
	out(n(int(r1)), n(int(r2)), n(len(utf16.Encode([]rune("a🎉")))))
	words := []string{"ccc", "a", "bb", "dddd", ""}
	sort.Strings(words)
	out(words...)
	sort.Sort(sort.Reverse(byLen(words)))
	out(words...)
	sort.Slice(words, func(i, j int) bool { return words[i] < words[j] })
	out(words...)
	r, size := utf8.DecodeRuneInString("世x")
	out(n(int(r)), n(size))
	r, size = utf8.DecodeLastRuneInString("x世")
	out(n(int(r)), n(size))
	out(string(utf8.AppendRune(nil, 'é')), n(utf8.RuneLen('世')), strconv.FormatBool(utf8.ValidString("\xff")))
	rep := strings.NewReplacer("<", "&lt;", ">", "&gt;")
	out(rep.Replace("<a>"))
	out(n(strings.Compare("a", "b")), strings.Title("hello world"), strings.Join(strings.SplitN("a:b:c", ":", 2), "+"))
	switch s[:2] {
	case "h\xc3":
		out("split rune")
	}
	for l := range strings.SplitSeq("x\ny\nz", "\n") {
		out(l)
	}
	for l := range strings.Lines("x\ny\nz") {
		out(strconv.Quote(l))
	}
	raw := `raw \n
line`
	out(raw)
	c := s[1]
	c += 'a' - 'A'
	out(n(int(c)))
}
