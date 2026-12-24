package main

import (
	"fmt"
	"go/ast"
	"go/types"
	"slices"
	"strings"
)

// A family is a struct B and every struct that starts with it, directly or through other embedded structs, when the
// program casts pointers between them. A pointer to any member is the position of its B, so those casts and the address
// of an embedded member cost nothing. The other fields of a member S are a record in the array of S. The index of the
// record is in B when nothing else embeds S. It is also there when what embeds S has no other fields. Otherwise it is in a
// field of B when many members embed S, and in the array S_at when few do.

// first returns the index of the field at offset zero, or -1.
func (t *translator) first(x *types.Struct) int {
	for i := range x.NumFields() {
		if t.goose(x.Field(i).Type()) != "Unit" {
			return i
		}
	}
	return -1
}

// start returns the type of the field at offset zero.
func (t *translator) start(typ types.Type) (*types.Var, bool) {
	x, ok := types.Unalias(typ).Underlying().(*types.Struct)
	if !ok || x.NumFields() == 0 {
		return nil, false
	}
	i := t.first(x)
	if i < 0 {
		return nil, false
	}
	return x.Field(i), true
}

// begins says whether outer has inner at offset zero.
func (t *translator) begins(outer, inner types.Type) bool {
	for {
		v, ok := t.start(outer)
		if !ok {
			return false
		}
		outer = v.Type()
		if t.goose(outer) == t.goose(inner) {
			return true
		}
	}
}

// family returns the struct at the start of every member of typ's family, or nil.
func (t *translator) family(typ types.Type) types.Type {
	if len(t.families) == 0 {
		return nil
	}
	g := t.goose(typ)
	if r, ok := t.familyOf[g]; ok {
		return r
	}
	var r types.Type
	for typ, more := typ, true; more; {
		if t.families[t.goose(typ)] {
			r = typ
		}
		var v *types.Var
		if v, more = t.start(typ); more {
			typ = v.Type()
		}
	}
	t.familyOf[g] = r
	return r
}

// member says whether typ is a member of a family other than its base.
func (t *translator) member(typ types.Type) bool {
	b := t.family(typ)
	return b != nil && t.goose(b) != t.goose(typ)
}

// split says whether the field at offset zero of a member is a record of its own.
func (t *translator) split(v *types.Var) bool {
	return t.families[t.goose(v.Type())] || t.boxedField(v)
}

// bare says whether a member has no fields of its own.
func (t *translator) bare(typ types.Type) bool {
	x := types.Unalias(typ).Underlying().(*types.Struct)
	for i := range x.NumFields() {
		v := x.Field(i)
		if t.goose(v.Type()) == "Unit" {
			continue
		}
		if i != t.first(x) || !t.split(v) && !t.bare(v.Type()) {
			return false
		}
	}
	return true
}

// record returns the fields of a member that id points to.
func (t *translator) record(typ types.Type, id string) string {
	if g := t.goose(typ); t.mids[g] && !t.alone[g] {
		if base := t.family(typ); slices.Contains(t.close[t.goose(base)], g) {
			return t.at(typ, t.at(base, id)+"."+g+"_at")
		}
		if impure(id) {
			return t.at(typ, "at_in("+t.index(typ)+", "+id+")")
		}
		return t.at(typ, t.index(typ)+"["+id+"]")
	}
	return t.at(typ, t.at(t.family(typ), id)+".record_")
}

// index names the array that maps a position in the family to the record of a member that others embed.
func (t *translator) index(typ types.Type) string {
	name := t.goose(typ) + "_at"
	if !t.arenas[name] {
		t.arenas[name] = true
		t.arenaOrder = append(t.arenaOrder, fmt.Sprintf("var %s: u32[>..] = [0];", name))
	}
	return name
}

// create returns a pointer to a new variable that holds value.
func (t *translator) create(typ types.Type, value string) string {
	if !t.member(typ) {
		return "new_in(" + t.arena(typ) + ", " + value + ")"
	}
	if value != t.zero(typ) {
		t.errorf(nil, "copy of a %s, which belongs to a family", t.goose(typ))
	}
	g := t.goose(typ)
	name := "new_" + g
	if t.helper(name) {
		return name + "()"
	}
	base := t.family(typ)
	var b strings.Builder
	record := "0"
	if !t.mids[g] && !t.bare(typ) {
		record = t.records(typ) + ".len as! u32"
	}
	made := t.made[t.goose(base)]
	if made == nil {
		made = map[string]int{}
		t.made[t.goose(base)] = made
	}
	made[""]++
	head := ""
	var others []string // embedded members that B has no field for
	for typ := typ; ; {
		if !t.bare(typ) {
			a := t.records(typ)
			if m := t.goose(typ); slices.Contains(t.close[t.goose(base)], m) {
				made[m]++
				head += ", " + m + "_at: " + a + ".len as! u32"
			} else if t.mids[m] && t.alone[m] {
				made[m]++
				others = append(others, m)
				record = a + ".len as! u32"
			} else if t.mids[m] {
				made[m]++
				others = append(others, m)
				fmt.Fprintf(&b, "    index_put(%s, id, %s.len as! u32);\n", t.index(typ), a)
			}
			fmt.Fprintf(&b, "    %s.push(%s);\n", a, t.zero(typ))
		}
		for {
			v, _ := t.start(typ)
			typ = v.Type()
			if t.split(v) {
				break
			}
		}
		if t.goose(typ) == t.goose(base) {
			break
		}
	}
	if len(others) > 1 || !t.mids[g] && !t.bare(typ) {
		for _, m := range others {
			t.shared[m] = true
		}
	}
	head = "record_: " + record + head
	t.helpers = append(t.helpers, fmt.Sprintf("fn %s() -> u32 {\n    let id = new_in(%s, %s { %s });\n%s    return id;\n}\n",
		name, t.arena(base), t.goose(base), head, b.String()))
	return name + "()"
}

// placeRecords puts the records that at least a third of a family's members have within reach of its base.
func (t *translator) placeRecords() {
	for base, made := range t.made {
		var close []string
		for m, n := range made {
			if m != "" && n*3 >= made[""] {
				close = append(close, m)
			}
		}
		slices.Sort(close)
		if len(close) != len(t.close[base]) {
			t.close[base] = close
			t.dirty = true
		}
		for m := range made {
			if m != "" && !slices.Contains(close, m) && !t.shared[m] != t.alone[m] {
				t.alone[m] = !t.shared[m]
				t.dirty = true
			}
		}
	}
}

// createIn returns the position of n elements of an array or boxed field, which are made when slot is first used.
func (f *function) createIn(typ types.Type, slot string, n int64) string {
	t := f.t
	if !t.member(typ) {
		return fmt.Sprintf("array_in(%s, %s, %d)", t.arena(typ), slot, n)
	}
	name := "array_of_" + t.goose(typ)
	if !t.helper(name) {
		create := t.create(typ, t.zero(typ))
		t.helpers = append(t.helpers, fmt.Sprintf(`fn %s(slot: u32&, n: i64) -> u32 {
    if slot == 0 {
        let first = %s;
        for _ in 1..n { let _ = %s; }
        slot = first;
    }
    return slot;
}
`, name, create, create))
	}
	return fmt.Sprintf("%s(%s, %d)", name, slot, n)
}

// createWith returns a pointer to a new member with some fields set.
func (f *function) createWith(n ast.Node, typ types.Type, parts []part) string {
	if len(parts) == 0 {
		return f.t.create(typ, f.t.zero(typ))
	}
	id := f.temp("n")
	saved, depth := f.body.String(), f.depth
	f.body.Reset()
	f.depth = -1
	f.line("({ let %s = %s;", id, f.t.create(typ, f.t.zero(typ)))
	for _, p := range parts {
		at := f.deref(typ, id)
		for _, i := range p.path {
			at = f.field(at, i)
		}
		f.storePlace(nil, at, p.value)
	}
	text := strings.ReplaceAll(strings.TrimSpace(f.body.String()), "\n", " ") + " " + id + " })"
	f.body.Reset()
	f.body.WriteString(saved)
	f.depth = depth
	return text
}

// castPointer checks a cast between pointers to members of a family, which changes nothing.
func (f *function) castPointer(n ast.Node, from, to types.Type) bool {
	t := f.t
	mark := func(set map[string]bool, typ types.Type) {
		if g := t.goose(typ); !set[g] {
			set[g] = true
			t.dirty = true
		}
	}
	base := from
	switch {
	case t.goose(from) == t.goose(to):
		return true
	case t.family(from) != nil && t.family(from) == t.family(to):
	case t.begins(to, from):
	case t.begins(from, to):
		base = to
	default:
		return false
	}
	if t.family(base) == nil {
		mark(t.families, base)
	}
	mark(t.bases, from)
	mark(t.bases, to)
	return true
}
