package main

import (
	"fmt"
	"go/types"
	"sort"
	"strconv"
	"strings"
)

type subst map[*types.TypeParam]types.Type

// apply replaces type parameters throughout t.
func (t *translator) apply(m subst, typ types.Type) types.Type {
	if len(m) == 0 || typ == nil {
		return typ
	}
	switch x := types.Unalias(typ).(type) {
	case *types.TypeParam:
		if r, ok := m[x]; ok {
			return r
		}
		return x
	case *types.Named:
		args := x.TypeArgs()
		if args == nil || args.Len() == 0 {
			return x
		}
		list := make([]types.Type, args.Len())
		changed := false
		for i := range list {
			list[i] = t.apply(m, args.At(i))
			changed = changed || list[i] != args.At(i)
		}
		if !changed {
			return x
		}
		r, err := types.Instantiate(t.ctx, x.Origin(), list, false)
		if err != nil {
			panic(err)
		}
		return r
	case *types.Pointer:
		if e := t.apply(m, x.Elem()); e != x.Elem() {
			return types.NewPointer(e)
		}
		return x
	case *types.Slice:
		if e := t.apply(m, x.Elem()); e != x.Elem() {
			return types.NewSlice(e)
		}
		return x
	case *types.Array:
		if e := t.apply(m, x.Elem()); e != x.Elem() {
			return types.NewArray(e, x.Len())
		}
		return x
	case *types.Map:
		k, v := t.apply(m, x.Key()), t.apply(m, x.Elem())
		if k != x.Key() || v != x.Elem() {
			return types.NewMap(k, v)
		}
		return x
	case *types.Chan:
		if e := t.apply(m, x.Elem()); e != x.Elem() {
			return types.NewChan(x.Dir(), e)
		}
		return x
	case *types.Tuple:
		return t.applyTuple(m, x)
	case *types.Signature:
		p, r := t.applyTuple(m, x.Params()), t.applyTuple(m, x.Results())
		if p == x.Params() && r == x.Results() {
			return x
		}
		return types.NewSignatureType(nil, nil, nil, p, r, x.Variadic())
	case *types.Struct:
		fields := make([]*types.Var, x.NumFields())
		tags := make([]string, x.NumFields())
		changed := false
		for i := range fields {
			f := x.Field(i)
			fields[i], tags[i] = f, x.Tag(i)
			if e := t.apply(m, f.Type()); e != f.Type() {
				fields[i] = types.NewField(f.Pos(), f.Pkg(), f.Name(), e, f.Embedded())
				t.origins[fields[i]] = f
				changed = true
			}
		}
		if !changed {
			return x
		}
		return types.NewStruct(fields, tags)
	case *types.Interface:
		methods := make([]*types.Func, x.NumExplicitMethods())
		changed := false
		for i := range methods {
			f := x.ExplicitMethod(i)
			methods[i] = f
			if s := t.apply(m, f.Signature()); s != types.Type(f.Signature()) {
				methods[i] = types.NewFunc(f.Pos(), f.Pkg(), f.Name(), s.(*types.Signature))
				changed = true
			}
		}
		embedded := make([]types.Type, x.NumEmbeddeds())
		for i := range embedded {
			embedded[i] = t.apply(m, x.EmbeddedType(i))
			changed = changed || embedded[i] != x.EmbeddedType(i)
		}
		if !changed {
			return x
		}
		return types.NewInterfaceType(methods, embedded).Complete()
	}
	return typ
}

func (t *translator) applyTuple(m subst, x *types.Tuple) *types.Tuple {
	if x == nil {
		return nil
	}
	changed := false
	list := make([]*types.Var, x.Len())
	for i := range list {
		v := x.At(i)
		list[i] = v
		if e := t.apply(m, v.Type()); e != v.Type() {
			list[i] = types.NewVar(v.Pos(), v.Pkg(), v.Name(), e)
			changed = true
		}
	}
	if !changed {
		return x
	}
	return types.NewTuple(list...)
}

// typeKey identifies a type. Distinct local types with the same name differ.
func (t *translator) typeKey(typ types.Type) string {
	typ = types.Unalias(typ)
	if k, ok := t.keys[typ]; ok {
		return k
	}
	k := t.writeKey(typ)
	t.keys[typ] = k
	return k
}

// writeKey spells a type like types.TypeString but looks through aliases everywhere.
func (t *translator) writeKey(typ types.Type) string {
	list := func(x *types.Tuple) string {
		var parts []string
		for v := range x.Variables() {
			parts = append(parts, t.typeKey(v.Type()))
		}
		return "(" + strings.Join(parts, ",") + ")"
	}
	switch x := typ.(type) {
	case *types.Named:
		o := x.Obj()
		k := o.Name()
		if o.Pkg() != nil {
			k = o.Pkg().Path() + "." + k
			if o.Parent() != o.Pkg().Scope() {
				k += fmt.Sprintf("@%d", o.Pos())
			}
		}
		if x.TypeArgs() != nil {
			for a := range x.TypeArgs().Types() {
				k += "[" + t.typeKey(a) + "]"
			}
		}
		return k
	case *types.Pointer:
		return "*" + t.typeKey(x.Elem())
	case *types.Slice:
		return "[]" + t.typeKey(x.Elem())
	case *types.Array:
		return fmt.Sprintf("[%d]%s", x.Len(), t.typeKey(x.Elem()))
	case *types.Map:
		return "map[" + t.typeKey(x.Key()) + "]" + t.typeKey(x.Elem())
	case *types.Signature:
		k := "func" + list(x.Params()) + list(x.Results())
		if x.Variadic() {
			k += "..."
		}
		return k
	case *types.Struct:
		k := "struct{"
		for i := range x.NumFields() {
			f := x.Field(i)
			k += t.structField(f) + " " + t.typeKey(f.Type()) + ";"
		}
		return k + "}"
	case *types.Interface:
		var parts []string
		for m := range x.Methods() {
			parts = append(parts, m.Name()+t.typeKey(m.Type()))
		}
		sort.Strings(parts)
		return "interface{" + strings.Join(parts, ";") + "}"
	}
	return types.TypeString(typ, func(p *types.Package) string { return p.Path() })
}

func (t *translator) structField(f *types.Var) string {
	if f.Embedded() {
		return "^" + f.Name()
	}
	return f.Name()
}

// shortName names a type inside a generated identifier.
func (t *translator) shortName(typ types.Type) string {
	switch x := types.Unalias(typ).(type) {
	case *types.Named:
		s := x.Obj().Name()
		if a := x.TypeArgs(); a != nil {
			for i := range a.Len() {
				s += "_" + t.shortName(a.At(i))
			}
		}
		return s
	case *types.Pointer:
		return t.shortName(x.Elem())
	case *types.Slice:
		return "s" + t.shortName(x.Elem())
	case *types.Array:
		return "a" + strconv.FormatInt(x.Len(), 10) + t.shortName(x.Elem())
	case *types.Map:
		return "m" + t.shortName(x.Key()) + "_" + t.shortName(x.Elem())
	case *types.Basic:
		return x.Name()
	case *types.Signature:
		return "func"
	case *types.Interface:
		return "any"
	case *types.Struct:
		if x.NumFields() == 0 {
			return "unit"
		}
		return "struct"
	}
	return "x"
}

// goose returns the Goose spelling of a type's representation.
func (t *translator) goose(typ types.Type) string {
	typ = types.Unalias(typ)
	if s, ok := t.spelled[typ]; ok {
		return s
	}
	s := t.spell(typ)
	t.spelled[typ] = s
	return s
}

func (t *translator) spell(typ types.Type) string {
	switch x := typ.Underlying().(type) {
	case *types.Basic:
		switch x.Kind() {
		case types.Bool, types.UntypedBool:
			return "bool"
		case types.Int, types.Int64, types.UntypedInt:
			return "i64"
		case types.Uint, types.Uint64, types.Uintptr:
			return "u64"
		case types.Int8:
			return "i8"
		case types.Int16:
			return "i16"
		case types.Int32, types.UntypedRune:
			return "i32"
		case types.Uint8:
			return "u8"
		case types.Uint16:
			return "u16"
		case types.Uint32, types.UnsafePointer, types.UntypedNil:
			return "u32"
		case types.Float32:
			return "f32"
		case types.Float64, types.UntypedFloat:
			return "f64"
		case types.String, types.UntypedString:
			return "Str"
		}
	case *types.Pointer, *types.Map:
		return "u32"
	case *types.Slice:
		return "Slice"
	case *types.Interface:
		return "Iface"
	case *types.Signature:
		return "Func"
	case *types.Array:
		return t.goose(x.Elem()) + "[" + strconv.FormatInt(x.Len(), 10) + "]"
	case *types.Struct:
		if x.NumFields() == 0 {
			return "Unit"
		}
		return t.structName(typ, x)
	}
	t.errorf(nil, "type %s", typ)
	return "u32"
}

func (t *translator) structName(typ types.Type, x *types.Struct) string {
	name := "Anon"
	if n, ok := typ.(*types.Named); ok {
		if n.TypeArgs() == nil {
			// A type defined as another struct type shares its layout, so pointers convert between them.
			if s := t.layouts[x]; s != "" {
				return s
			}
			defer func() { t.layouts[x] = t.spelled[typ] }()
		}
		name = t.shortName(n)
		if o := n.Obj(); t.globals[name] != "" && o.Pkg() != nil {
			name = o.Pkg().Name() + "_" + name
		}
	}
	name = t.unique(name, "type "+t.typeKey(typ))
	if t.structs[name] != nil {
		return name
	}
	var units []string
	d := &structDef{name: name, typ: typ}
	t.structs[name] = d
	t.structOrder = append(t.structOrder, d)
	t.spelled[typ] = name
	for i := range x.NumFields() {
		f := x.Field(i)
		fn := t.fieldName(x, i)
		g, zero := "u32", "0"
		if !t.boxedField(f) && !t.backedField(f) {
			g, zero = t.goose(f.Type()), t.zeroField(f.Type())
		}
		if g == "Unit" {
			// These take a byte. At the end they do not move the struct that another one starts with.
			units = append(units, fn)
			d.offsets = append(d.offsets, 0)
			continue
		}
		d.offsets = append(d.offsets, d.add(t, fn, g, zero))
	}
	for _, fn := range units {
		d.add(t, fn, "Unit", "Unit {}")
	}
	d.align()
	return name
}

// zeroField is the default of a field. goosew takes defaults that need other defaults, several levels deep, for a cycle,
// so small structs are written out.
func (t *translator) zeroField(typ types.Type) string {
	zero := t.zero(typ)
	d := t.structs[strings.TrimSuffix(zero, " {}")]
	if d == nil || len(d.fields) == 0 || len(d.fields) > 4 {
		return zero
	}
	var parts []string
	for _, f := range d.fields {
		name, _, _ := strings.Cut(f, ": ")
		_, value, _ := strings.Cut(f, " = ")
		parts = append(parts, name+": "+value)
	}
	return d.name + " { " + strings.Join(parts, ", ") + " }"
}

func (t *translator) fieldName(x *types.Struct, i int) string {
	n := x.Field(i).Name()
	if n == "_" {
		return fmt.Sprintf("blank%d", i)
	}
	return safeName(n)
}

var reserved = map[string]bool{}

func init() {
	for _, w := range strings.Fields(`fn let var const struct enum match if else for in while loop break continue return
		guard import namespace root recursive coro yield resume result as take replace linear trusted checkfree extern null
		true false it abort print format str assert args bool i8 i16 i32 i64 u8 u16 u32 u64 f32 f64 varint from upto free
		len cap min max exit sizeof typeof same block self export defer test inline namespace enum static async await loop match type trait impl dyn
		thread_fn
		ident namespace recursive threadfn`) {
		reserved[w] = true
	}
}

// safeName keeps a Go identifier clear of Goose keywords and of generated names, which contain underscores.
func safeName(n string) string {
	if reserved[n] || strings.Contains(n, "_") && n != "_" {
		return n + "_v"
	}
	for _, r := range n {
		if r > 127 {
			return "v" + fmt.Sprintf("%x", n)
		}
	}
	return n
}

func (t *translator) zero(typ types.Type) string {
	switch x := types.Unalias(typ).Underlying().(type) {
	case *types.Basic:
		switch {
		case x.Info()&types.IsBoolean != 0:
			return "false"
		case x.Info()&types.IsFloat != 0:
			return "0.0"
		case x.Info()&types.IsString != 0:
			return "Str {}"
		}
		return "0"
	case *types.Slice:
		return "Slice {}"
	case *types.Interface:
		return "Iface {}"
	case *types.Signature:
		return "Func {}"
	case *types.Array:
		return "[" + t.zero(x.Elem()) + "; " + strconv.FormatInt(x.Len(), 10) + "]"
	case *types.Struct:
		return t.goose(typ) + " {}"
	}
	return "0"
}

// arena names the global array that holds every addressable value of a type.
func (t *translator) arena(typ types.Type) string {
	return t.arenaOf(t.goose(typ), t.zero(typ))
}

func (t *translator) arenaOf(g, zero string) string {
	if g == "u8" {
		return "HEAP"
	}
	name := strings.NewReplacer("[", "x", "]", "").Replace(g) + "_"
	if !small(g) {
		return t.view(strings.TrimSuffix(name, "_")+heapSuffix, g, max(1, (t.byteSize(g)+3)/4))
	}
	if !t.arenas[name] {
		t.arenas[name] = true
		t.arenaOrder = append(t.arenaOrder, fmt.Sprintf("var %s: %s[>..] = [%s];", name, g, zero))
	}
	return name
}

// entries names the array that holds the entries of every map of a type.
func (t *translator) entries(m *types.Map) string {
	k, v := t.goose(m.Key()), t.goose(m.Elem())
	name := "Map_" + strings.NewReplacer("[", "x", "]", "").Replace(k+"_"+v) + heapSuffix
	if !t.arenas[name] {
		t.hashable(m.Key())
	}
	return t.view(name, "Entry<"+k+", "+v+">", (t.byteSize(k)+t.byteSize(v)+7)/4)
}

// view declares the array that gives the values of a type in MEM.
func (t *translator) view(name, g string, words int) string {
	if !t.arenas[name] {
		t.arenas[name] = true
		t.wordsOf[name] = words
		t.arenaOrder = append(t.arenaOrder, fmt.Sprintf("var %s: %s[>..] = [];", name, g))
	}
	return name
}

func (t *translator) origin(f *types.Var) *types.Var {
	for {
		if o, ok := t.origins[f]; ok {
			f = o
			continue
		}
		if o := f.Origin(); o != f {
			f = o
			continue
		}
		return f
	}
}

// Fields of a generic struct share an origin, so the type of this one matters too.
func (t *translator) boxedField(f *types.Var) bool { return t.boxed[t.origin(f)] && t.small(f.Type()) }

func (t *translator) backedField(f *types.Var) bool {
	if !t.backed[t.origin(f)] {
		return false
	}
	a, ok := f.Type().Underlying().(*types.Array)
	return ok && !t.inPlace(a)
}

// back stores the elements of an array variable or field separately, so slices and pointers can reach them.
func (t *translator) back(v *types.Var) {
	if v = t.origin(v); !t.backed[v] {
		t.backed[v] = true
		t.dirty = true
	}
}

// unpack returns the array whose elements start at p as one value.
func (t *translator) unpack(typ types.Type, p string) string {
	g := t.goose(typ)
	name := "unpack_" + strings.NewReplacer("[", "x", "]", "").Replace(g)
	if !t.helper(name) {
		a := types.Unalias(typ).Underlying().(*types.Array)
		t.helpers = append(t.helpers, fmt.Sprintf(
			"fn %s(p: u32) -> %s {\n    var r: %s = %s;\n    if p != 0 { for i in 0..%d { r[i] = %s[p + %s]; } }\n    return r;\n}\n",
			name, g, g, t.zero(typ), a.Len(), t.arena(a.Elem()), t.times(a.Elem(), "i")))
	}
	return name + "(" + p + ")"
}

// needsClone says whether copying a value must also copy boxed fields.
func (t *translator) needsClone(typ types.Type) bool {
	switch x := types.Unalias(typ).Underlying().(type) {
	case *types.Struct:
		for i := range x.NumFields() {
			if t.boxedField(x.Field(i)) || t.backedField(x.Field(i)) || t.needsClone(x.Field(i).Type()) {
				return true
			}
		}
	case *types.Array:
		return t.needsClone(x.Elem())
	}
	return false
}

// clone returns the name of the function that copies a value with boxed fields.
func (t *translator) clone(typ types.Type) string {
	g := t.goose(typ)
	name := "clone_" + strings.NewReplacer("[", "x", "]", "").Replace(g)
	if t.helper(name) {
		return name
	}
	var b strings.Builder
	fmt.Fprintf(&b, "fn %s(v: %s) -> %s {\n    var r = v;\n", name, g, g)
	switch x := types.Unalias(typ).Underlying().(type) {
	case *types.Struct:
		for i := range x.NumFields() {
			f, n := x.Field(i), t.fieldName(x, i)
			if t.backedField(f) {
				u := f.Type().Underlying().(*types.Array)
				if t.needsClone(u.Elem()) {
					t.errorf(nil, "copy of %s, whose elements hold separate fields", g)
				}
				fmt.Fprintf(&b, "    r.%s = array_copy(%s, r.%s, %d);\n", n, t.arena(u.Elem()), n, u.Len())
			} else if t.boxedField(f) {
				a := t.arena(f.Type())
				v := a + "[r." + n + "]"
				if t.needsClone(f.Type()) {
					v = t.clone(f.Type()) + "(" + v + ")"
				}
				fmt.Fprintf(&b, "    if r.%s != 0 { r.%s = new_in(%s, %s); }\n", n, n, a, v)
			} else if t.needsClone(f.Type()) {
				fmt.Fprintf(&b, "    r.%s = %s(r.%s);\n", n, t.clone(f.Type()), n)
			}
		}
	case *types.Array:
		fmt.Fprintf(&b, "    for i in 0..%d { r[i] = %s(v[i]); }\n", x.Len(), t.clone(x.Elem()))
	}
	b.WriteString("    return r;\n}\n")
	t.helpers = append(t.helpers, b.String())
	return name
}

// plainEqual says whether Goose's == compares a representation correctly.
func (t *translator) plainEqual(typ types.Type) bool {
	switch x := types.Unalias(typ).Underlying().(type) {
	case *types.Basic:
		return x.Info()&types.IsString == 0
	case *types.Interface, *types.Slice, *types.Signature:
		return false
	case *types.Array:
		return t.plainEqual(x.Elem())
	case *types.Struct:
		for i := range x.NumFields() {
			if t.boxedField(x.Field(i)) || t.backedField(x.Field(i)) || !t.plainEqual(x.Field(i).Type()) {
				return false
			}
		}
	}
	return true
}

// equal compares two values of the same type.
func (t *translator) equal(typ types.Type, a, b string) string {
	if t.plainEqual(typ) {
		return a + " == " + b
	}
	t.equality(typ)
	if t.goose(typ) == "Str" {
		return "same_text(" + a + ", " + b + ")"
	}
	return "same_value(" + a + ", " + b + ")"
}

// equality emits an overload of same_value for a struct or array type.
func (t *translator) equality(typ types.Type) {
	switch types.Unalias(typ).Underlying().(type) {
	case *types.Interface:
		t.ifaceEqual = true
		return
	case *types.Struct, *types.Array:
	default:
		return
	}
	g := t.goose(typ)
	if g == "Unit" || t.helper("same_value "+g) {
		return
	}
	var b strings.Builder
	name := "same_value " + g
	t.recursion.node(name)
	fmt.Fprintf(&b, "%sfn same_value(a: %s, b: %s) -> bool {\n", recursiveMark(name), g, g)
	switch x := types.Unalias(typ).Underlying().(type) {
	case *types.Struct:
		for i := range x.NumFields() {
			f, n := x.Field(i), t.fieldName(x, i)
			if f.Name() == "_" {
				continue
			}
			l, r := "a."+n, "b."+n
			if t.backedField(f) {
				l, r = t.unpack(f.Type(), l), t.unpack(f.Type(), r)
			} else if t.boxedField(f) {
				l, r = t.arena(f.Type())+"["+l+"]", t.arena(f.Type())+"["+r+"]"
			}
			t.equalEdge(name, f.Type())
			fmt.Fprintf(&b, "    if !(%s) { return false; }\n", t.equal(f.Type(), l, r))
		}
	case *types.Array:
		t.equalEdge(name, x.Elem())
		fmt.Fprintf(&b, "    for i in 0..%d { if !(%s) { return false; } }\n", x.Len(), t.equal(x.Elem(), "a[i]", "b[i]"))
	}
	b.WriteString("    return true;\n}\n")
	t.helpers = append(t.helpers, b.String())
}

func (t *translator) equalEdge(from string, typ types.Type) {
	if _, ok := types.Unalias(typ).Underlying().(*types.Interface); ok {
		t.recursion.edge(from, "same_value Iface")
	} else {
		t.recursion.edge(from, "same_value "+t.goose(typ))
	}
}

// hashable emits the overloads that maps with this key type need.
func (t *translator) hashable(typ types.Type) {
	t.equality(typ)
	switch x := types.Unalias(typ).Underlying().(type) {
	case *types.Interface:
		t.ifaceEqual, t.ifaceHash = true, true
	case *types.Struct:
		g := t.goose(typ)
		if g == "Unit" || t.helper("hash_value "+g) {
			return
		}
		if g == "Uint128" {
			// Most of these keys are hashes already, and the others are two numbers.
			t.helpers = append(t.helpers, "inline fn hash_value(a: Uint128) -> u64 { return mix_hash(a.Hi, a.Lo); }\n")
			return
		}
		var b strings.Builder
		name := "hash_value " + g
		fmt.Fprintf(&b, "%sfn hash_value(a: %s) -> u64 {\n    var h: u64 = %d;\n", recursiveMark(name), g, x.NumFields())
		for i := range x.NumFields() {
			f := x.Field(i)
			v := "a." + t.fieldName(x, i)
			if t.backedField(f) {
				v = t.unpack(f.Type(), v)
			} else if t.boxedField(f) {
				v = t.arena(f.Type()) + "[" + v + "]"
			}
			t.hashable(f.Type())
			if _, ok := f.Type().Underlying().(*types.Interface); ok {
				t.recursion.edge(name, "hash_value Iface")
			} else {
				t.recursion.edge(name, "hash_value "+t.goose(f.Type()))
			}
			fmt.Fprintf(&b, "    h = mix_hash(h, hash_value(%s));\n", v)
		}
		b.WriteString("    return h;\n}\n")
		t.helpers = append(t.helpers, b.String())
	case *types.Array:
		g := t.goose(typ)
		if t.helper("hash_value " + g) {
			return
		}
		t.hashable(x.Elem())
		t.helpers = append(t.helpers, fmt.Sprintf(
			"fn hash_value(a: %s) -> u64 {\n    var h: u64 = %d;\n    for i in 0..%d { h = mix_hash(h, hash_value(a[i])); }\n    return h;\n}\n",
			g, x.Len(), x.Len()))
	}
}
