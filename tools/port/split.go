package main

import (
	"fmt"
	"regexp"
	"slices"
	"strings"
)

// Goose passes a struct in memory, which costs the callee a stack frame, and returns a small one in registers. The
// functions here rewrite generated text so that small structs of numbers are passed as separate numbers. A struct that
// comes from an inlined function or a block costs a stack frame too, so those are avoided where that is easy.

// splitter knows how to divide parameters.
type splitter struct {
	structs map[string][][2]string // fields of the structs that divide, as names and types
	params  map[string][]string    // parameter types of the functions that take one
	bodies  map[string]*expression // functions that only return a struct expression
	arenas  map[string]string      // element types of arrays
	keys    map[string]string      // key types of maps that are such structs, by the array of the entries
	extra   map[string]string      // functions made here
	same    map[string]bool        // functions that return their argument
	order   []string
	source  string // the runtime
	temps   int
}

var (
	structPattern   = regexp.MustCompile(`(?m)^struct (\w+) \{([^}]*)\}`)
	functionPattern = regexp.MustCompile(`(?m)^(?:\x01[^\x01]*\x01)?(?:inline |recursive )?fn (\w+)(?:<[\w, ]+>)?`)
	definition      = regexp.MustCompile(`^<[\w, ]+>\(`)
	arenaPattern    = regexp.MustCompile(`(?m)^var (\w+): (\w+)(?:<(\w+), .*>)?\[>\.\.\]`)
	path            = regexp.MustCompile(`^\w+(?:\[\w+\]|\[\w+(?:\[\w+\]|\.\w+)*\]|\.\w+)*$`)
	scalars         = map[string]bool{"bool": true, "i8": true, "i16": true, "i32": true, "i64": true, "u8": true, "u16": true, "u32": true, "u64": true, "f32": true, "f64": true}
	simpleArgument  = regexp.MustCompile(`^(?:\w+|\(-\d+\)|\(\w+ as \w+\))$`)
	hoistable       = regexp.MustCompile(`^(?:return |(?:let |var )[\w: ]+ = |[\w.\[\]]+ = |)$`)
)

// expression is the body of a function that returns one struct expression.
type expression struct {
	params []string
	uses   []int
	value  string
}

func newSplitter(texts []string) *splitter {
	s := &splitter{structs: map[string][][2]string{}, params: map[string][]string{}, bodies: map[string]*expression{},
		arenas: map[string]string{}, keys: map[string]string{}, extra: map[string]string{}, same: map[string]bool{}, source: texts[0]}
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
	for _, text := range texts {
		for _, m := range arenaPattern.FindAllStringSubmatch(text, -1) {
			if m[3] == "" {
				s.arenas[m[1]] = m[2]
			} else if s.structs[m[3]] != nil {
				s.keys[m[1]] = m[3]
			}
		}
	}
	return s
}

// returnsStruct says whether a function gives a struct or several values, and returns the text of its body.
func returnsStruct(text string, end int) (bool, string) {
	open := end + strings.IndexByte(text[end:], '{')
	result := strings.TrimSpace(text[end+1 : open])
	if result == "" || scalars[strings.TrimPrefix(result, "-> ")] {
		return false, ""
	}
	return true, strings.TrimSpace(text[open+1 : closing(text, open)])
}

// expressions records the functions that would be inlined and return a struct. Those that only return an expression are
// replaced by it, and the others are called.
func (s *splitter) expressions(text string, inlined func(string) bool, call func(string)) {
	for _, m := range functionPattern.FindAllStringSubmatchIndex(text, -1) {
		name := text[m[2]:m[3]]
		if !inlined(name) {
			continue
		}
		end := closing(text, m[1])
		yes, body := returnsStruct(text, end)
		if !yes {
			continue
		}
		call(name)
		value, ok := strings.CutPrefix(body, "return ")
		if !ok || strings.IndexByte(value, ';') != len(value)-1 || strings.Contains(value, "\"") {
			continue
		}
		e := &expression{value: strings.TrimSuffix(value, ";")}
		for _, p := range parameters(text[m[1]+1 : end]) {
			n, _, _ := strings.Cut(p, ":")
			e.params = append(e.params, n)
			e.uses = append(e.uses, 0)
			replaceVariables(e.value, func(w string) string {
				if w == n {
					e.uses[len(e.uses)-1]++
				}
				return w
			})
		}
		if len(divide(e.value)) == 1 {
			s.bodies[name] = e
		}
	}
}

var identity = regexp.MustCompile(`fn (\w+)\((\w+): u32\) -> u32 \{\s*return (\w+);\s*\}`)

// identities records the functions that return their argument, such as casts between members of a family.
func (s *splitter) identities(text string) {
	for _, m := range identity.FindAllStringSubmatch(text, -1) {
		if m[2] == m[3] {
			s.same[m[1]] = true
		}
	}
}

// uncast removes the calls of those functions.
func (s *splitter) uncast(text string) string {
	var b strings.Builder
	at := 0
	for _, m := range calls.FindAllStringSubmatchIndex(text, -1) {
		if !s.same[text[m[2]:m[3]]] || strings.HasSuffix(text[:m[0]], "fn ") {
			continue
		}
		b.WriteString(text[at:m[0]])
		at = m[1] - 1
		if end := at + strings.IndexAny(text[at:], ")\n"); isName(text[at+1:end]) && text[end] == ')' {
			b.WriteString(text[at+1 : end])
			at = end + 1
		}
	}
	return b.String() + text[at:]
}

// expand returns the expression that a call stands for, if its arguments can take the place of the parameters.
func (s *splitter) expand(name string, args []string) (string, bool) {
	e := s.bodies[name]
	if e == nil || len(args) != len(e.params) {
		return "", false
	}
	for i, a := range args {
		if !simpleArgument.MatchString(a) && (e.uses[i] > 1 || !path.MatchString(a) || impure(e.value)) {
			return "", false
		}
	}
	return replaceVariables(e.value, func(w string) string {
		for i, p := range e.params {
			if p == w {
				return args[i]
			}
		}
		return w
	}), true
}

// replaceVariables replaces the words of an expression that are not names of fields.
func replaceVariables(text string, replace func(string) string) string {
	var b strings.Builder
	at := 0
	for _, m := range words.FindAllStringIndex(text, -1) {
		if m[0] > 0 && text[m[0]-1] == '.' || strings.HasPrefix(text[m[1]:], ": ") {
			continue
		}
		b.WriteString(text[at:m[0]] + replace(text[m[0]:m[1]]))
		at = m[1]
	}
	return b.String() + text[at:]
}

// special replaces calls of runtime functions that would pass a struct in memory. It returns nothing for other calls.
func (s *splitter) special(name string, args []string) string {
	if len(args) == 0 {
		return ""
	}
	arena := args[0]
	switch name {
	case "at_in":
		if !impure(args[1]) {
			return arena + "[" + args[1] + "]"
		}
		return ""
	case "slice_of":
		if len(args) != 2 || args[1][0] != '[' {
			return ""
		}
		values := divide(args[1][1 : len(args[1])-1])
		if len(values) == 0 || len(values) > 3 || strings.Contains(args[1], "; ") && !strings.Contains(args[1], "(") {
			return ""
		}
		if scalars[s.arenas[arena]] {
			return fmt.Sprintf("slice_of_%d(%s, %s)", len(values), arena, strings.Join(values, ", "))
		}
		for _, v := range values {
			if arena != "Iface_" || !strings.HasPrefix(v, "Iface {") {
				return ""
			}
		}
		name := fmt.Sprintf("ifaces_of_%d", len(values))
		if s.extra[name] == "" {
			text := "fn " + name + "("
			for i := range values {
				text += fmt.Sprintf("%c: Iface, ", 'a'+i)
			}
			text = strings.TrimSuffix(text, ", ") + ") -> Slice {\n    let p = Iface_.len as! u32;\n"
			for i := range values {
				text += fmt.Sprintf("    Iface_.push(%c);\n", 'a'+i)
			}
			text += fmt.Sprintf("    return Slice { p: p, n: %d, c: %d };\n}\n", len(values), len(values))
			s.make(name, text)
			s.find(text, func(string) bool { return false })
		}
		return name + "(" + strings.Join(values, ", ") + ")"
	case "map_find", "map_put", "map_delete":
		key := s.keys[arena]
		if key == "" {
			return ""
		}
		for _, n := range []string{"map_find_hash", "map_find", "map_put", "map_delete"} {
			s.keyed(n, key)
		}
		return name + "_" + key + "(" + strings.Join(args, ", ") + ")"
	case "new_in", "box_in":
		typ, value := s.arenas[arena], args[len(args)-1]
		if typ == "" && strings.HasPrefix(value, "[") && strings.Contains(value, "; ") && !strings.Contains(value, "(") {
			typ = strings.TrimSuffix(arena, "_")
			if name == "box_in" {
				return ""
			}
			s.make("new_zero_"+typ, fmt.Sprintf("fn new_zero_%s() -> u32 {\n    let id = %s.len as! u32;\n    %s.push(%s);\n    return id;\n}\n", typ, arena, arena, value))
			return "new_zero_" + typ + "()"
		}
		if typ == "" || !strings.HasPrefix(value, typ+" {") || closing(value, len(typ)+1) != len(value)-1 {
			return ""
		}
		if value == typ+" {}" {
			s.make("new_zero_"+typ, fmt.Sprintf("fn new_zero_%s() -> u32 {\n    let id = %s.len as! u32;\n    %s.push(%s);\n    return id;\n}\n", typ, arena, arena, value))
			if name == "new_in" {
				return "new_zero_" + typ + "()"
			}
			s.make("box_"+typ, fmt.Sprintf("inline fn box_%s(slot: u32&) -> u32 {\n    if slot == 0 { slot = new_zero_%s(); }\n    return slot;\n}\n", typ, typ))
			return "box_" + typ + "(" + args[1] + ")"
		}
		if name == "new_in" && !impure(value) {
			s.temps++
			return fmt.Sprintf("({ let id_%d = %s.len as! u32; %s.push(%s); id_%d })", s.temps, arena, arena, s.rewrite(value), s.temps)
		}
	}
	return ""
}

func (s *splitter) make(name, text string) {
	if s.extra[name] == "" {
		s.extra[name] = text
		s.order = append(s.order, name)
	}
}

// keyed makes a copy of a function on maps for one type of keys.
func (s *splitter) keyed(name, key string) {
	full := name + "_" + key
	if s.extra[full] != "" {
		return
	}
	at := strings.Index(s.source, "\nfn "+name+"<K, V>(") + 1
	text := s.source[at : at+strings.Index(s.source[at:], "\n}\n")+3]
	text = strings.Replace(text, "<K, V>(", "<V>(", 1)
	text = regexp.MustCompile(`\bK\b`).ReplaceAllString(text, key)
	text = regexp.MustCompile(`\b(map_find_hash|map_find|map_put|map_delete)\b`).ReplaceAllString(text, "${1}_"+key)
	s.make(full, text)
	s.find(text, func(string) bool { return false })
}

// made returns the functions made here.
func (s *splitter) made() string {
	var b strings.Builder
	for i := 0; i < len(s.order); i++ {
		b.WriteString(s.rewrite(s.extra[s.order[i]]) + "\n")
	}
	return b.String()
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
		if inlined(name) || strings.Contains(text[m[0]:m[1]], "inline ") {
			continue
		}
		end := closing(text, m[1])
		var types []string
		useful := false
		for _, p := range parameters(text[m[1]+1 : end]) {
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

var typeArguments = regexp.MustCompile(`<(\w+), (\w+)>`)

// parameters cuts a parameter list at its commas.
func parameters(text string) []string {
	list := divide(typeArguments.ReplaceAllString(text, "<$1\x02$2>"))
	for i, p := range list {
		list[i] = strings.ReplaceAll(p, "\x02", ", ")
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
			if end == len(text) {
				out = append(out, name...)
				i = end
				break
			}
			defined := strings.HasSuffix(string(out[line:]), "fn ")
			generic := ""
			if defined {
				if d := definition.FindString(text[end:]); d != "" {
					generic = d[:len(d)-1]
					end += len(generic)
				}
			}
			if text[end] == '(' && !defined && (s.bodies[name] != nil || special[name]) {
				close := closing(text, end)
				args := divide(text[end+1 : close])
				value, ok := s.expand(name, args)
				if !ok {
					value = s.special(name, args)
				}
				if value != "" {
					text = value + text[close+1:]
					i = 0
					if special[name] && strings.HasPrefix(value, "({") {
						i = len(value)
						out = append(out, value...)
					}
					break
				}
			}
			if text[end] != '(' || types == nil {
				out = append(out, name+generic...)
				i = end
				break
			}
			close := closing(text, end)
			if defined {
				i = close + 1 + strings.IndexByte(text[close:], '{')
				out = append(out, name+generic+"("+s.header(text[end+1:close], types)+text[close:i]...)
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

// special names the functions that the method of that name replaces.
var special = map[string]bool{"map_find": true, "map_put": true, "map_delete": true, "new_in": true, "box_in": true, "at_in": true, "slice_of": true}

func (s *splitter) header(params string, types []string) string {
	var list []string
	for i, p := range parameters(params) {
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
	for i, p := range parameters(params) {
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
		if pieces[i] == nil && path.MatchString(a) && !slices.ContainsFunc(args[i+1:], impure) {
			for _, f := range fields {
				pieces[i] = append(pieces[i], a+"."+f[0])
			}
		}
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
