package main

import (
	"fmt"
	"regexp"
	"strings"
)

// Goose passes a struct in memory, which costs the callee a stack frame, and returns a small one in registers. The
// functions here rewrite generated text so that small structs of numbers are passed as separate numbers.

// splitter knows how to divide parameters.
type splitter struct {
	structs map[string][][2]string // fields of the structs that divide, as names and types
	params  map[string][]string    // parameter types of the functions that take one
	temps   int
}

var (
	structPattern   = regexp.MustCompile(`(?m)^struct (\w+) \{([^}]*)\}`)
	functionPattern = regexp.MustCompile(`(?m)^(?:\x01[^\x01]*\x01)?(?:inline |recursive )?fn (\w+)(<)?`)
	scalars         = map[string]bool{"bool": true, "i8": true, "i16": true, "i32": true, "i64": true, "u8": true, "u16": true, "u32": true, "u64": true, "f32": true, "f64": true}
	simpleArgument  = regexp.MustCompile(`^(?:\w+|\(-\d+\)|\(\w+ as \w+\))$`)
	hoistable       = regexp.MustCompile(`^(?:return |let [\w: ]+ = |)$`)
)

func newSplitter(texts []string) *splitter {
	s := &splitter{structs: map[string][][2]string{}, params: map[string][]string{}}
	for _, text := range texts {
		for _, m := range structPattern.FindAllStringSubmatch(text, -1) {
			if strings.Contains(m[2], "{") {
				continue
			}
			var fields [][2]string
			for _, f := range divide(m[2]) {
				name, rest, ok := strings.Cut(f, ": ")
				typ, _, _ := strings.Cut(rest, " ")
				if !ok || !scalars[typ] {
					fields = nil
					break
				}
				fields = append(fields, [2]string{strings.TrimSpace(name), typ})
			}
			if len(fields) > 0 && len(fields) <= 4 {
				s.structs[m[1]] = fields
			}
		}
	}
	return s
}

// find records the functions of a text that take a struct.
func (s *splitter) find(text string, inlined func(string) bool) {
	for _, m := range functionPattern.FindAllStringSubmatchIndex(text, -1) {
		name := text[m[2]:m[3]]
		if _, twice := s.params[name]; twice {
			s.params[name] = nil
			continue
		}
		s.params[name] = nil
		if m[4] >= 0 || inlined(name) || strings.Contains(text[m[0]:m[1]], "inline ") {
			continue
		}
		end := closing(text, m[1])
		var types []string
		useful := false
		for _, p := range divide(text[m[1]+1 : end]) {
			_, typ, _ := strings.Cut(p, ": ")
			types = append(types, typ)
			useful = useful || s.structs[typ] != nil
		}
		if useful {
			s.params[name] = types
		}
	}
}

// closing returns the index of the bracket that closes the one at start.
func closing(text string, start int) int {
	depth := 0
	for i := start; i < len(text); i++ {
		switch text[i] {
		case '(', '[', '{':
			depth++
		case ')', ']', '}':
			if depth--; depth == 0 {
				return i
			}
		case '"':
			i = afterString(text, i) - 1
		case '\'':
			i = afterChar(text, i) - 1
		case '/':
			i = afterComment(text, i) - 1
		}
	}
	panic("unbalanced text")
}

func afterString(text string, i int) int {
	for i++; text[i] != '"'; i++ {
		if text[i] == '\\' {
			i++
		}
	}
	return i + 1
}

func afterChar(text string, i int) int {
	if text[i+1] == '\\' {
		i++
	}
	return i + 3
}

func afterComment(text string, i int) int {
	if strings.HasPrefix(text[i:], "/*") {
		return i + 4 + strings.Index(text[i+2:], "*/")
	}
	if strings.HasPrefix(text[i:], "//") {
		if n := strings.IndexByte(text[i:], '\n'); n >= 0 {
			return i + n
		}
		return len(text)
	}
	return i + 1
}

// divide cuts a list at its commas.
func divide(text string) []string {
	var list []string
	start := 0
	for i := 0; i < len(text); i++ {
		switch text[i] {
		case '(', '[', '{':
			i = closing(text, i)
		case '"':
			i = afterString(text, i) - 1
		case '\'':
			i = afterChar(text, i) - 1
		case '/':
			i = afterComment(text, i) - 1
		case ',':
			list = append(list, strings.TrimSpace(text[start:i]))
			start = i + 1
		}
	}
	if last := strings.TrimSpace(text[start:]); last != "" {
		list = append(list, last)
	}
	return list
}

func isWord(c byte) bool {
	return c == '_' || '0' <= c && c <= '9' || 'a' <= c && c <= 'z' || 'A' <= c && c <= 'Z'
}

// rewrite divides the parameters and arguments in a text.
func (s *splitter) rewrite(text string) string {
	out := make([]byte, 0, len(text)+len(text)/8)
	line := 0 // start of the statement in out
	for i := 0; i < len(text); {
		c := text[i]
		switch {
		case c == '"' || c == '\'' || c == '/':
			end := i + 1
			switch c {
			case '"':
				end = afterString(text, i)
			case '\'':
				end = afterChar(text, i)
			case '/':
				end = afterComment(text, i)
			}
			out = append(out, text[i:end]...)
			i = end
		case c == '\n' || c == ';' || c == '{':
			out = append(out, c)
			line = len(out)
			i++
		case isWord(c):
			end := i
			for end < len(text) && isWord(text[end]) {
				end++
			}
			name := text[i:end]
			types := s.params[name]
			if end == len(text) || text[end] != '(' || types == nil {
				out = append(out, name...)
				i = end
				break
			}
			close := closing(text, end)
			if strings.HasSuffix(string(out[line:]), "fn ") {
				i = close + 1 + strings.IndexByte(text[close:], '{')
				out = append(out, name+"("+s.header(text[end+1:close], types)+text[close:i]...)
				text = text[:i] + s.prologue(text[i:], text[end+1:close], types)
				break
			}
			early, call := s.call(name, types, divide(text[end+1:close]))
			i = close + 1
			if early == "" {
				out = append(out, call...)
				break
			}
			prefix := string(out[line:])
			if i < len(text) && text[i] == ';' && hoistable.MatchString(strings.TrimLeft(prefix, " ")) {
				indent := prefix[:len(prefix)-len(strings.TrimLeft(prefix, " "))]
				out = append(out[:line], indent+strings.TrimSpace(early)+" "+strings.TrimLeft(prefix, " ")+call...)
				break
			}
			block := "({ " + early + call + " })"
			if before := strings.TrimLeft(prefix, " "); strings.HasSuffix(before, "if ") || strings.HasSuffix(before, "while ") || strings.HasSuffix(before, "match ") {
				block = "(" + block + ")"
			}
			out = append(out, block...)
		default:
			out = append(out, c)
			i++
		}
	}
	return string(out)
}

func (s *splitter) header(params string, types []string) string {
	var list []string
	for i, p := range divide(params) {
		name, _, _ := strings.Cut(p, ":")
		if fields := s.structs[types[i]]; fields != nil {
			for _, f := range fields {
				list = append(list, name+"_"+f[0]+": "+f[1])
			}
			continue
		}
		list = append(list, p)
	}
	return strings.Join(list, ", ")
}

// prologue joins the divided parameters again at the start of a body.
func (s *splitter) prologue(body, params string, types []string) string {
	end := strings.Index(body, "\n}")
	if end < 0 {
		end = len(body)
	}
	rest := body[end:]
	body = body[:end]
	lets := ""
	for i, p := range divide(params) {
		fields := s.structs[types[i]]
		if fields == nil {
			continue
		}
		name, _, _ := strings.Cut(p, ":")
		var values []string
		for _, f := range fields {
			values = append(values, f[0]+": "+name+"_"+f[0])
		}
		value := types[i] + " { " + strings.Join(values, ", ") + " }"
		if at := strings.Index(body, "\n    var "+name+" = "+name+";\n"); at >= 0 {
			body = body[:at] + "\n    var " + name + " = " + value + ";" + body[at+len("\n    var  = ;")+2*len(name):]
			continue
		}
		boxed := regexp.MustCompile(`\n    let ` + name + `: u32 = new_in\(\w+, ` + name + `\);\n`)
		if at := boxed.FindStringIndex(body); at != nil {
			old := body[at[0]:at[1]]
			body = body[:at[0]] + strings.TrimSuffix(old, name+");\n") + value + ");\n" + body[at[1]:]
			continue
		}
		lets += " let " + name + ": " + types[i] + " = " + value + ";"
	}
	return lets + body + rest
}

// call returns the statements that must run before a call, and the call.
func (s *splitter) call(name string, types, args []string) (early, call string) {
	if len(types) != len(args) {
		panic(fmt.Sprintf("%s takes %d arguments, not %d: %q", name, len(types), len(args), args))
	}
	last := -1
	pieces := make([][]string, len(args))
	for i, a := range args {
		fields := s.structs[types[i]]
		if fields == nil {
			args[i] = s.rewrite(a)
			continue
		}
		pieces[i] = s.pieces(a, types[i], fields)
		if pieces[i] == nil {
			args[i] = s.rewrite(a)
			last = i
		}
	}
	var list []string
	hold := func(value, typ string) string {
		if simpleArgument.MatchString(value) {
			return value
		}
		s.temps++
		n := fmt.Sprintf("part_%d", s.temps)
		early += "let " + n + ": " + typ + " = " + value + "; "
		return n
	}
	for i, a := range args {
		fields := s.structs[types[i]]
		switch {
		case fields == nil:
			if i < last && types[i][len(types[i])-1] != '&' {
				a = hold(a, types[i])
			}
			list = append(list, a)
		case pieces[i] != nil:
			for j, p := range pieces[i] {
				if i < last {
					p = hold(p, fields[j][1])
				}
				list = append(list, p)
			}
		default:
			n := hold(a, types[i])
			for _, f := range fields {
				list = append(list, n+"."+f[0])
			}
		}
	}
	return early, name + "(" + strings.Join(list, ", ") + ")"
}

// pieces divides an argument that is a variable or a literal.
func (s *splitter) pieces(value, typ string, fields [][2]string) []string {
	var list []string
	if isName(value) {
		for _, f := range fields {
			list = append(list, value+"."+f[0])
		}
		return list
	}
	if !strings.HasPrefix(value, typ+" {") {
		return nil
	}
	end := closing(value, len(typ)+1)
	if rest := strings.TrimSpace(value[end+1:]); rest != "" && !(strings.HasPrefix(rest, "/*") && strings.Index(rest, "*/") == len(rest)-2) {
		return nil
	}
	at := 0
	for _, part := range divide(value[len(typ)+2 : end]) {
		name, v, _ := strings.Cut(part, ": ")
		for at < len(fields) && fields[at][0] != name {
			list = append(list, zeroField(fields[at][1]))
			at++
		}
		if at == len(fields) {
			return nil
		}
		list = append(list, s.rewrite(v))
		at++
	}
	for ; at < len(fields); at++ {
		list = append(list, zeroField(fields[at][1]))
	}
	return list
}

func zeroField(typ string) string {
	switch typ[0] {
	case 'b':
		return "false"
	case 'f':
		return "0.0"
	}
	return "0"
}

func isName(text string) bool {
	for i := range len(text) {
		if !isWord(text[i]) {
			return false
		}
	}
	return text != ""
}
