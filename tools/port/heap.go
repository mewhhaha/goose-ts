package main

import (
	"fmt"
	"go/ast"
	"go/types"
	"regexp"
	"slices"
	"strconv"
	"strings"
)

// Every value that a pointer can reach is in one array of 32-bit words, MEM, except for numbers of less than 32 bits and
// bool. Those have an array for each type, because slices keep them next to each other. A pointer to a value in MEM is the
// number of its first word, so a struct holds its fields and embedded structs in place, and a pointer to one of them is a
// sum. A field with a small number that a pointer can reach is a position in the array of its type instead.

const heapSuffix = "_in_MEM"

// small says whether values of a type have an array of their own.
func small(g string) bool {
	switch g {
	case "bool", "u8", "i8", "u16", "i16":
		return true
	}
	return false
}

func (t *translator) small(typ types.Type) bool { return small(t.goose(typ)) }

// byteSize returns the number of bytes in a value of a Goose type.
func (t *translator) byteSize(g string) int {
	if i := strings.LastIndexByte(g, '['); i > 0 {
		n, _ := strconv.Atoi(strings.TrimSuffix(g[i+1:], "]"))
		return n * t.byteSize(g[:i])
	}
	switch g {
	case "bool", "u8", "i8", "Unit":
		return 1
	case "u16", "i16":
		return 2
	case "u32", "i32", "f32":
		return 4
	case "u64", "i64", "f64", "Str", "Iface", "Func":
		return 8
	case "Slice":
		return 12
	}
	d := t.structs[g]
	if d == nil {
		panic("size of " + g)
	}
	if d.size > 0 {
		return d.size
	}
	size := 0
	for _, f := range d.fields {
		_, typ, _ := strings.Cut(f, ": ")
		typ, _, _ = strings.Cut(typ, " = ")
		size += t.byteSize(typ)
	}
	return size
}

// words returns the distance between elements of a slice. Elements without fields take a word, so that they differ.
func (t *translator) words(typ types.Type) int {
	if t.small(typ) {
		return 1
	}
	return (t.byteSize(t.goose(typ)) + 3) / 4
}

// step is the last argument of functions on slices whose elements take several words.
func (t *translator) step(typ types.Type) string {
	if n := t.words(typ); n > 1 {
		return ", " + strconv.Itoa(n)
	}
	return ""
}

// times multiplies an index by the size of an element.
func (t *translator) times(typ types.Type, index string) string {
	if n := t.words(typ); n > 1 {
		return index + " * " + strconv.Itoa(n)
	}
	return index
}

// add adds a field to a struct. Fields of 32 bits or more start at a word, and a struct ends at one.
func (d *structDef) add(t *translator, name, typ, zero string) int {
	if typ != "Unit" && !small(typ) {
		d.align()
	}
	d.fields = append(d.fields, name+": "+typ+" = "+zero)
	at := d.size
	d.size += t.byteSize(typ)
	return at
}

func (d *structDef) align() {
	if d.size%2 != 0 {
		d.fields = append(d.fields, fmt.Sprintf("pad%d_: u8 = 0", d.size))
		d.size++
	}
	if d.size%4 != 0 {
		d.fields = append(d.fields, fmt.Sprintf("pad%d_: u16 = 0", d.size))
		d.size += 2
	}
}

// fieldOffset returns where a field of a struct starts, in bytes.
func (t *translator) fieldOffset(typ types.Type, i int) int {
	d := t.structs[t.goose(typ)]
	if d == nil || i >= len(d.offsets) {
		return 0
	}
	return d.offsets[i]
}

// inPlace says whether pointers can reach the elements of an array where they are.
func (t *translator) inPlace(a *types.Array) bool {
	return !t.small(a.Elem()) && t.byteSize(t.goose(a.Elem()))%4 == 0
}

// plus adds words to a position.
func plus(id string, words int, index string) string {
	if words != 0 {
		id += " + " + strconv.Itoa(words)
	}
	if id += index; words != 0 || index != "" {
		return "(" + id + ")"
	}
	return id
}

// create returns a pointer to a new variable that holds value.
func (t *translator) create(typ types.Type, value string) string {
	return "new_in(" + t.arena(typ) + ", " + value + ")"
}

// begins says whether outer has inner at offset zero.
func (t *translator) begins(outer, inner types.Type) bool {
	for t.goose(outer) != t.goose(inner) {
		x, ok := types.Unalias(outer).Underlying().(*types.Struct)
		if !ok {
			return false
		}
		i := 0
		for i < x.NumFields() && t.goose(x.Field(i).Type()) == "Unit" {
			i++
		}
		if i == x.NumFields() {
			return false
		}
		outer = x.Field(i).Type()
	}
	return true
}

// castPointer checks a cast between pointers to structs of which one starts with the other. It changes nothing.
func (f *function) castPointer(n ast.Node, from, to types.Type) bool {
	return f.t.begins(from, to) || f.t.begins(to, from)
}

// The rest works on generated text. See split.go.

// heapCall replaces a call whose first argument is an array of values in MEM.
func (s *splitter) heapCall(name string, args []string) string {
	arena := args[0]
	typ, words := s.arenas[arena], strconv.Itoa(s.words[arena])
	switch name {
	case "new_in":
		return s.newValue(arena, args[1])
	case "slice_of":
		if values := args[1]; strings.HasPrefix(values, "[") && closing(values, 0) == len(values)-1 && !strings.Contains(values, "; ") {
			if list := divide(values[1 : len(values)-1]); len(list) <= 4 {
				return s.template(fmt.Sprintf("slice_of_%d", len(list)), arena) + "(" + strings.Join(list, ", ") + ")"
			}
		}
	case "append_one":
		if isZero(args[2], typ) {
			name = "append_zero"
			args = args[:2]
		}
	case "map_clear":
		return s.template("map_clear_entries", arena) + "(" + args[1] + ")"
	}
	if strings.Contains(heapText, "fn words_"+name+"(") {
		return "words_" + name + "(" + strings.Join(append([]string{words}, args[1:]...), ", ") + ")"
	}
	return s.template(name, arena) + "(" + strings.Join(args[1:], ", ") + ")"
}

// template returns the name of the copy of a function in templates.goose for one array.
func (s *splitter) template(name, arena string) string {
	full := name + "_" + strings.TrimSuffix(arena, heapSuffix)
	if s.extra[full] != "" {
		return full
	}
	tplName := name
	if name == "map_find_hash" && s.entries[arena][0] == "Str" {
		tplName = "map_find_hash_str"
	} else if name == "map_find" && s.entries[arena][0] == "Str" {
		tplName = "map_find_str"
	}
	at := strings.Index(templateText, "\nfn "+tplName) + 1
	if at == 0 || !strings.ContainsRune("<(", rune(templateText[at+len("fn "+tplName)])) {
		panic("no template " + tplName + " for " + arena)
	}
	text := templateText[at : at+strings.Index(templateText[at:], "\n}\n")+3]
	open := strings.IndexByte(text, '(')
	end := closing(text, open)
	params := parameters(text[open+1 : end])
	param, _, _ := strings.Cut(params[0], ":")
	text = "fn " + full + "(" + strings.Join(params[1:], ", ") + text[end:]
	text = replaceWord(text, param, arena)
	text = replaceWord(text, "WORDS", strconv.Itoa(s.words[arena]))
	text = replaceWord(text, "T", s.arenas[arena])
	if e := s.entries[arena]; e[0] != "" {
		text = replaceWord(text, "K", e[0])
		text = replaceWord(text, "V", e[1])
	}
	s.make(full, text)
	s.find(text, func(string) bool { return false })
	return full
}

func replaceWord(text, word, by string) string {
	return regexp.MustCompile(`\b`+word+`\b`).ReplaceAllLiteralString(text, by)
}

var zeroText = regexp.MustCompile(`^(?:\(?0(?: as \w+\))?|0\.0|false|\w+ \{\}|\[0; \d+\])$`)

// isZero says whether an expression is the zero value of a type.
func isZero(value, typ string) bool {
	return zeroText.MatchString(value) || strings.HasPrefix(value, "[") && strings.Contains(value, "; ") && isZero(value[1:strings.LastIndex(value, "; ")], "")
}

// newValue returns the code that puts a value in new words. Only the parts that are not zero are stored.
func (s *splitter) newValue(arena, value string) string {
	make := fmt.Sprintf("new_words(%d)", s.words[arena])
	if isZero(value, s.arenas[arena]) {
		return make
	}
	s.temps++
	id := fmt.Sprintf("id_%d", s.temps)
	return "({ let " + id + " = " + make + ";" + s.stores(arena+"["+id+"]", s.arenas[arena], value) + " " + id + " })"
}

func (s *splitter) stores(target, typ, value string) string {
	if isZero(value, typ) {
		return ""
	}
	if s.structs[typ] == nil && strings.HasPrefix(value, typ+" {") && closing(value, len(typ)+1) == len(value)-1 {
		text := ""
		for _, part := range divide(value[len(typ)+2 : len(value)-1]) {
			name, v, _ := strings.Cut(part, ": ")
			text += s.stores(target+"."+name, s.fieldType(typ, name), v)
		}
		return text
	}
	return " " + target + " = " + s.rewrite(value) + ";"
}

// fieldType returns the type of a field.
func (s *splitter) fieldType(typ, name string) string {
	i := slices.IndexFunc(s.all[typ], func(f [2]string) bool { return f[0] == name })
	if i < 0 {
		return ""
	}
	return s.all[typ][i][1]
}
