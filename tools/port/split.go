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
	structs map[string][][2]string // the numbers in the structs that divide, as paths and types
	fields  map[string][][2]string // fields of those structs
	results map[string][]string    // types of the several results of functions that return a struct among them
	current []string               // the results of the function being rewritten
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
	structPattern   = regexp.MustCompile(`(?ms)^struct (\w+) \{(.*?)\}$`)
	functionPattern = regexp.MustCompile(`(?m)^(?:\x01[^\x01]*\x01)?(?:inline |recursive )?fn (\w+)(?:<[\w, ]+>)?`)
	definition      = regexp.MustCompile(`^<[\w, ]+>\(`)
	arenaPattern    = regexp.MustCompile(`(?m)^var (\w+): (\w+)(?:<(\w+), .*>)?\[>\.\.\]`)
	path            = regexp.MustCompile(`^\w+(?:\[\w+\]|\[\w+(?:\[\w+\]|\.\w+)*\]|\.\w+)*$`)
	scalars         = map[string]bool{"bool": true, "i8": true, "i16": true, "i32": true, "i64": true, "u8": true, "u16": true, "u32": true, "u64": true, "f32": true, "f64": true}
	simpleArgument  = regexp.MustCompile(`^(?:\w+|\(-\d+\)|\(\w+ as \w+\))$`)
	hoistable       = regexp.MustCompile(`^(?:return |(?:let |var )[\w:, ]+ = |[\w.\[\]]+ = |)$`)
	severalLets     = regexp.MustCompile(`^let ((?:\w+, )+\w+) = (\w+)\(`)
)

// expression is the body of a function that returns one struct expression.
type expression struct {
	params []string
	uses   []int
	value  string
}

func newSplitter(texts []string) *splitter {
	s := &splitter{structs: map[string][][2]string{}, fields: map[string][][2]string{}, results: map[string][]string{}, params: map[string][]string{}, bodies: map[string]*expression{},
		arenas: map[string]string{}, keys: map[string]string{}, extra: map[string]string{}, same: map[string]bool{}, source: texts[0]}
	for range 3 { // a struct can come before those it holds
		s.divideStructs(texts)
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

func (s *splitter) divideStructs(texts []string) {
	for _, text := range texts {
		for _, m := range structPattern.FindAllStringSubmatch(text, -1) {
			var fields, numbers [][2]string
			for _, f := range divide(m[2]) {
				name, rest, ok := strings.Cut(f, ": ")
				typ, _, _ := strings.Cut(rest, " ")
				name = strings.TrimSpace(name)
				inner := s.structs[typ]
				if !ok || !scalars[typ] && inner == nil {
					numbers = nil
					break
				}
				fields = append(fields, [2]string{name, typ})
				for _, f := range inner {
					numbers = append(numbers, [2]string{name + "." + f[0], f[1]})
				}
				if inner == nil {
					numbers = append(numbers, fields[len(fields)-1])
				}
			}
			if len(numbers) > 0 && len(numbers) <= 6 {
				s.structs[m[1]] = numbers
				s.fields[m[1]] = fields
			}
		}
	}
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
		if !simpleArgument.MatchString(a) && (e.uses[i] > 1 || impure(a) || impure(e.value)) {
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
	case "len_of":
		if path.MatchString(arena) {
			return "(" + arena + ".n as i64)"
		}
		return ""
	case "append_one":
		if typ := s.arenas[arena]; len(args) == 3 && !scalars[typ] && args[2] == typ+" {}" {
			return "append_zero(" + arena + ", " + args[1] + ")"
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
		b.WriteString(s.finish(s.extra[s.order[i]]) + "\n")
	}
	return b.String()
}

// finish rewrites a text one function at a time.
func (s *splitter) finish(text string) string {
	parts := strings.SplitAfter(text, "\n}\n")
	for i, p := range parts {
		parts[i] = flatten(s.rewrite(flatten(p)))
	}
	return strings.Join(parts, "")
}

// find records the functions of a text that take a struct.
func (s *splitter) find(text string, inlined func(string) bool) {
	for _, m := range functionPattern.FindAllStringSubmatchIndex(text, -1) {
		name := text[m[2]:m[3]]
		if _, twice := s.params[name]; twice {
			s.params[name] = nil
			delete(s.results, name)
			continue
		}
		s.params[name] = nil
		if strings.Contains(text[m[0]:m[1]], "inline ") {
			continue
		}
		end := closing(text, m[1])
		results := divide(strings.TrimPrefix(strings.TrimSpace(text[end+1:end+strings.IndexByte(text[end:], '{')]), "-> "))
		if len(results) > 1 && slices.ContainsFunc(results, func(r string) bool { return s.structs[r] != nil }) {
			s.results[name] = results
		}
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
			fresh := strings.TrimSpace(string(out[line:])) == ""
			if m := severalLets.FindStringSubmatchIndex(text[i:]); name == "let" && fresh && m != nil && s.results[text[i+m[4]:i+m[5]]] != nil {
				close := closing(text, i+m[1]-1)
				names, lets := s.names(strings.Split(text[i+m[2]:i+m[3]], ", "), s.results[text[i+m[4]:i+m[5]]])
				out = append(out, "let "+names+" = "...)
				text = text[i+m[4]:close+1] + ";" + lets + strings.TrimPrefix(text[close+1:], ";")
				i = 0
				break
			}
			if name == "return" && fresh && s.current != nil {
				stop := statementEnd(text, end)
				if args := divide(text[end:stop]); len(args) == len(s.current) {
					early, call := s.call("", s.current, args)
					out = append(out, early+"return "+call[1:len(call)-1]+";"...)
					i = stop + 1
					break
				}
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
			if defined {
				s.current = s.results[name]
				if s.current != nil {
					close := closing(text, end)
					open := close + strings.IndexByte(text[close:], '{')
					var list []string
					for _, r := range s.current {
						if s.structs[r] == nil {
							list = append(list, r)
						}
						for _, f := range s.structs[r] {
							list = append(list, f[1])
						}
					}
					text = text[:close+1] + " -> " + strings.Join(list, ", ") + " " + text[open:]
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
var special = map[string]bool{"map_find": true, "map_put": true, "map_delete": true, "new_in": true, "box_in": true, "at_in": true, "slice_of": true, "len_of": true, "append_one": true}

func (s *splitter) header(params string, types []string) string {
	var list []string
	for i, p := range parameters(params) {
		name, _, _ := strings.Cut(p, ":")
		if fields := s.structs[types[i]]; fields != nil {
			for _, f := range fields {
				list = append(list, name+"_"+flat(f[0])+": "+f[1])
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
		value := s.literal(types[i], name)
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

func flat(path string) string { return strings.ReplaceAll(path, ".", "_") }

// literal joins the numbers of a struct, which are in variables whose names start with name.
func (s *splitter) literal(typ, name string) string {
	var values []string
	for _, f := range s.fields[typ] {
		value := name + "_" + f[0]
		if s.fields[f[1]] != nil {
			value = s.literal(f[1], value)
		}
		values = append(values, f[0]+": "+value)
	}
	return typ + " { " + strings.Join(values, ", ") + " }"
}

// names returns the names for the divided results of a call and the statements that join them again.
func (s *splitter) names(names, types []string) (string, string) {
	var list []string
	lets := ""
	for i, n := range names {
		numbers := s.structs[types[i]]
		if numbers == nil {
			list = append(list, n)
			continue
		}
		for _, f := range numbers {
			if n == "_" {
				list = append(list, n)
			} else {
				list = append(list, n+"_"+flat(f[0]))
			}
		}
		if n != "_" {
			lets += " let " + n + ": " + types[i] + " = " + s.literal(types[i], n) + ";"
		}
	}
	return strings.Join(list, ", "), lets
}

// statementEnd returns the index of the semicolon that ends a statement, or the end of the text.
func statementEnd(text string, i int) int {
	for ; i < len(text) && text[i] != ';'; i++ {
		switch text[i] {
		case '(', '[', '{':
			i = closing(text, i)
		case '"':
			i = afterString(text, i) - 1
		case '\'':
			i = afterChar(text, i) - 1
		case '/':
			i = afterComment(text, i) - 1
		}
	}
	return i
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
	fields = s.fields[typ]
	for _, part := range divide(value[len(typ)+2 : end]) {
		name, v, _ := strings.Cut(part, ": ")
		for at < len(fields) && fields[at][0] != name {
			list = append(list, s.zeros(fields[at][1])...)
			at++
		}
		if at == len(fields) {
			return nil
		}
		if inner := s.structs[fields[at][1]]; inner != nil {
			parts := s.pieces(v, fields[at][1], inner)
			if parts == nil {
				return nil
			}
			list = append(list, parts...)
		} else {
			list = append(list, s.rewrite(v))
		}
		at++
	}
	for ; at < len(fields); at++ {
		list = append(list, s.zeros(fields[at][1])...)
	}
	return list
}

func (s *splitter) zeros(typ string) []string {
	if s.structs[typ] == nil {
		return []string{zeroField(typ)}
	}
	var list []string
	for _, f := range s.structs[typ] {
		list = append(list, zeroField(f[1]))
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

var blockValue = regexp.MustCompile(`(?m)(?:^ *|[;{}] +)((?:return |(?:let |var )[\w:, ]+ = |[\w.\[\]]+ = )\(?)\(\{ `)

// flatten moves the statements of a block that is the whole value of a statement in front of that statement. The names
// in such blocks are unique in their function.
func flatten(text string) string {
	if len(text) > 200000 { // tables
		return text
	}
	for from := 0; ; {
		m := blockValue.FindStringSubmatchIndex(text[from:])
		if m == nil {
			return text
		}
		start, open := from+m[2], from+m[1]-len("({ ")
		prefix := text[start:open]
		end := closing(text, open) + 1
		inner := strings.TrimSpace(text[open+2 : end-2])
		if bare, ok := strings.CutSuffix(prefix, "("); ok && end < len(text) && text[end] == ')' {
			prefix = bare
			end++
		}
		last := lastStatement(inner)
		if end >= len(text) || text[end] != ';' || last == 0 || strings.HasSuffix(prefix, "(") {
			from = open + 2
			continue
		}
		text = text[:start] + inner[:last] + " " + prefix + strings.TrimSpace(inner[last:]) + text[end:]
		from = max(0, start-2)
	}
}

var control = regexp.MustCompile(`^(?:if|while|for|loop|match)\b|^\{`)

// lastStatement returns where the value of a block starts, after its statements.
func lastStatement(inner string) int {
	last := 0
	for i := 0; ; last = i {
		for i < len(inner) && (inner[i] == ' ' || inner[i] == '\n') {
			i++
		}
		if !control.MatchString(inner[i:]) {
			if i = statementEnd(inner, i) + 1; i >= len(inner) {
				return last
			}
			continue
		}
		for {
			for inner[i] != '{' {
				if inner[i] == '(' || inner[i] == '[' {
					i = closing(inner, i)
				}
				i++
			}
			i = closing(inner, i) + 1
			if !strings.HasPrefix(inner[i:], " else ") {
				break
			}
		}
		if i >= len(inner) {
			return last
		}
	}
}
