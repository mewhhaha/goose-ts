package main

import (
	"fmt"
	"go/ast"
	"go/token"
	"go/types"
	"maps"
	"slices"
	"sort"
	"strconv"
	"strings"
)

type structDef struct {
	name    string
	typ     types.Type
	fields  []string
	offsets []int // of the Go fields, in bytes
	size    int
}

// place is a storage location, or a value when it cannot be written.
type place struct {
	typ         types.Type
	read, write string       // Goose expressions for reading and for writing the location
	id, idWrite string       // pointer to the root of the location, when the root lives in an arena
	root        types.Type   // type of the root
	path        []*types.Var // fields between the root and this location
	suffix      string       // the same path as text
	variable    *types.Var   // local or global variable at the root
	offset      int          // bytes from the root to this location
	index       string       // terms to add to that for elements of arrays, in words
	base        string       // first element, for an array stored as separate elements
	baseWrite   string       // the same, creating the elements first
	addressable bool
}

// receiverPath lets a method on an embedded field work on the struct around it.
type receiverPath struct {
	root   types.Type
	path   []*types.Var
	suffix string
}

func (r *receiverPath) key(t *translator) string {
	return t.typeKey(r.root) + r.suffix
}

// funcValue is a function that some expression uses as a value.
type funcValue struct {
	tag  int
	name string
	call func(f *function, env string, args []string) string
}

type instance struct {
	fn   *types.Func
	args []types.Type
	path *receiverPath
	name string
	// Functions that parameters always hold.
	known map[int]*knownFunc
}

type translator struct {
	*program
	ctx         *types.Context
	origins     map[*types.Var]*types.Var
	checked     bool
	noFork      bool
	wordSamples bool
	boxed       map[*types.Var]bool  // fields and variables that need an address of their own
	unpathable  map[*types.Func]bool // methods whose receiver escapes
	wordsOf     map[string]int       // size of the elements of arrays in MEM
	taken       map[*types.Var]bool  // variables whose address the program takes
	backed      map[*types.Var]bool  // arrays that are sliced, stored as separate elements
	escapes     map[*types.Var]bool  // parameters that a function uses as more than a callee
	sequenced   int                  // expressions whose parts run in another order than written
	dirty       bool
	errors      []string
	reported    map[string]bool
	keys        map[types.Type]string
	spelled     map[types.Type]string
	globals     map[string]string // generated name to what it names
	named       map[string]string // what it names to generated name
	structs     map[string]*structDef
	structOrder []*structDef
	embedded    map[string]string        // files next to the output that the program embeds
	layouts     map[*types.Struct]string // name of the first type with a given layout
	arenas      map[string]bool
	arenaOrder  []string
	helpers     []string
	helperSeen  map[string]bool
	recursion   *callGraph
	sizes       map[string]int // of function bodies, in words
	files       map[string]*strings.Builder
	fileOrder   []string
	queue       []*instance
	instances   map[string]*instance
	constants   map[*types.Const]string
	variables   map[*types.Var]string
	literals    map[string]int
	blob        []byte
	tags        map[string]int
	tagTypes    []types.Type
	values      map[string][]*funcValue
	valueSeen   map[string]*funcValue
	valueTypes  map[string]*types.Signature
	valueOrder  []string
	valueCount  int
	dispatches  map[string]*dispatch
	dispatchSeq []string
	implemented map[string]types.Type
	implOrder   []string
	ifaceEqual           bool
	ifaceHash            bool
	lookups              map[lookupKey]lookupResult
	offsetMethods        map[*types.Func]offsetMethodInfo
	offsetMethodChecked  map[*types.Func]bool
	kindPredicates       map[*types.Func][]int64
	kindPredicateChecked map[*types.Func]bool
}

type lookupKey struct {
	typ  types.Type
	pkg  *types.Package
	name string
}

type lookupResult struct {
	obj   types.Object
	index []int
}

// dispatch is a method call through an interface.
type dispatch struct {
	name   string
	iface  types.Type
	method *types.Func
}

func newTranslator(p *program) *translator {
	return &translator{program: p, escapes: map[*types.Var]bool{}, ctx: types.NewContext(), origins: map[*types.Var]*types.Var{},
		boxed: map[*types.Var]bool{}, unpathable: map[*types.Func]bool{}, backed: map[*types.Var]bool{}, taken: map[*types.Var]bool{},
		lookups: map[lookupKey]lookupResult{}, keys: map[types.Type]string{}}
}

func (t *translator) reset() {
	t.errors = nil
	t.sequenced = 0
	t.reported = map[string]bool{}
	t.spelled = map[types.Type]string{}
	t.globals = map[string]string{}
	t.named = map[string]string{}
	t.structs = map[string]*structDef{}
	t.embedded = map[string]string{}
	t.layouts = map[*types.Struct]string{}
	t.structOrder = nil
	t.arenas = map[string]bool{}
	t.arenaOrder = nil
	t.wordsOf = map[string]int{}
	t.helpers = nil
	t.helperSeen = map[string]bool{}
	t.recursion = newCallGraph()
	t.sizes = map[string]int{}
	t.files = map[string]*strings.Builder{}
	t.fileOrder = nil
	t.queue = nil
	t.instances = map[string]*instance{}
	t.constants = map[*types.Const]string{}
	t.variables = map[*types.Var]string{}
	t.literals = map[string]int{}
	t.blob = []byte{0}
	t.tags = map[string]int{}
	t.tagTypes = nil
	t.values = map[string][]*funcValue{}
	t.valueSeen = map[string]*funcValue{}
	t.valueTypes = map[string]*types.Signature{}
	t.valueOrder = nil
	t.valueCount = 0
	t.dispatches = map[string]*dispatch{}
	t.dispatchSeq = nil
	t.implemented = map[string]types.Type{}
	t.implOrder = nil
	t.ifaceEqual, t.ifaceHash = false, false
	t.offsetMethods = map[*types.Func]offsetMethodInfo{}
	t.offsetMethodChecked = map[*types.Func]bool{}
	t.kindPredicates = map[*types.Func][]int64{}
	t.kindPredicateChecked = map[*types.Func]bool{}
	for _, n := range strings.Fields("Str Slice Iface Func Unit Entry MapHead MapRange HEAP MEM") {
		t.globals[n] = "runtime"
	}
}

func (t *translator) errorf(n ast.Node, format string, args ...any) {
	where := ""
	if n != nil {
		where = t.fset.Position(n.Pos()).String() + ": "
	}
	message := where + fmt.Sprintf(format, args...)
	if !t.reported[message] {
		t.reported[message] = true
		t.errors = append(t.errors, message)
	}
}

// box asks for a variable or field to live in an arena. Everything is translated again when the set grows.
func (t *translator) box(v *types.Var) {
	v = t.origin(v)
	if !t.boxed[v] {
		t.boxed[v] = true
		t.dirty = true
	}
}

func (t *translator) unique(name, what string) string {
	if n, ok := t.named[what]; ok {
		return n
	}
	n := name
	for i := 2; ; i++ {
		if _, taken := t.globals[n]; !taken {
			break
		}
		n = name + "_" + strconv.Itoa(i)
	}
	t.globals[n] = what
	t.named[what] = n
	return n
}

func (t *translator) helper(name string) bool {
	if t.helperSeen[name] {
		return true
	}
	t.helperSeen[name] = true
	return false
}

func (t *translator) file(name string) *strings.Builder {
	b := t.files[name]
	if b == nil {
		b = &strings.Builder{}
		t.files[name] = b
		t.fileOrder = append(t.fileOrder, name)
	}
	return b
}

func (t *translator) lookup(typ types.Type, pkg *types.Package, name string) (types.Object, []int) {
	k := lookupKey{typ, pkg, name}
	r, ok := t.lookups[k]
	if !ok {
		r.obj, r.index, _ = types.LookupFieldOrMethod(typ, true, pkg, name)
		t.lookups[k] = r
	}
	return r.obj, r.index
}

func (t *translator) translate() map[string]string {
	for round := 1; ; round++ {
		t.reset()
		t.dirty = false
		t.run()
		if !t.dirty {
			break
		}
		if round > 60 {
			t.errorf(nil, "address analysis does not settle")
			break
		}
	}
	return t.assemble()
}

func (t *translator) run() {
	main := t.want(t.entry, nil, nil)
	t.arena(types.Typ[types.String])
	t.arena(types.Typ[types.Uint64])
	resume := ""
	if t.resume != nil {
		resume = t.want(t.resume, nil, nil)
	}
	var starts []string
	for _, pkg := range t.pkgs {
		if t.std[pkg.Types] {
			continue
		}
		for i, decl := range t.inits[pkg.Types] {
			fn := pkg.TypesInfo.Defs[decl.Name].(*types.Func)
			starts = append(starts, pkg.Types.Path()+"\x00"+t.wantNamed(fn, nil, nil, fmt.Sprintf("%s_init%d", pkg.Name, i+1)))
		}
	}
	// Dispatch reaches new functions, and those reach new types and new function values.
	var dispatchText string
	for {
		for len(t.queue) > 0 {
			next := t.queue[0]
			t.queue = t.queue[1:]
			t.function(next)
		}
		before := t.size()
		dispatchText = t.dispatchers()
		if len(t.queue) == 0 && t.size() == before {
			break
		}
	}
	b := t.file("dispatch")
	b.WriteString(dispatchText)
	entry := t.file("main")
	entry.WriteString("fn initialize() {\n")
	t.recursion.node("main")
	for _, pkg := range t.pkgs {
		for _, init := range pkg.TypesInfo.InitOrder {
			name := ""
			for _, v := range init.Lhs {
				if t.variables[v] != "" && v.Name() != "_" {
					name = "init_" + t.variables[v]
					break
				}
			}
			if name != "" {
				fmt.Fprintf(entry, "    %s();\n", name)
			}
		}
		for _, s := range starts {
			if path, fn, _ := strings.Cut(s, "\x00"); path == pkg.Types.Path() {
				fmt.Fprintf(entry, "    %s();\n", fn)
			}
		}
	}
	fmt.Fprintf(entry, "}\n\nfn main() {\n    initialize();\n    %s();\n}\n", main)
	if resume != "" {
		fmt.Fprintf(entry, "\nexport fn wt_resume() {\n    %s();\n    flush_stdout();\n}\n", resume)
	}
}

func (t *translator) size() int {
	return len(t.instances) + len(t.tagTypes) + t.valueCount + len(t.dispatches) + len(t.implemented) + len(t.variables) + len(t.arenas) +
		len(t.helperSeen) + len(t.structs)
}

// want returns the name of a function's translation and queues it the first time.
func (t *translator) want(fn *types.Func, args []types.Type, path *receiverPath) string {
	return t.wantNamed(fn, args, path, "")
}

func (t *translator) wantNamed(fn *types.Func, args []types.Type, path *receiverPath, name string) string {
	return t.wantInstance(fn, args, path, name, nil)
}

func (t *translator) wantKnown(fn *types.Func, args []types.Type, path *receiverPath, known map[int]*knownFunc) string {
	return t.wantInstance(fn, args, path, "", known)
}

func (t *translator) wantInstance(fn *types.Func, args []types.Type, path *receiverPath, name string, known map[int]*knownFunc) string {
	key := "func " + fn.FullName()
	if name != "" {
		key += "#" + name
	}
	if fn.Pkg() != nil && fn.Signature().Recv() != nil {
		key += "@" + strconv.Itoa(int(fn.Pos()))
	}
	for _, a := range args {
		key += "," + t.typeKey(a)
	}
	if path != nil {
		key += "|" + path.key(t)
	}
	knownKey, knownName := knownKey(known)
	key += knownKey
	if i := t.instances[key]; i != nil {
		return i.name
	}
	if name == "" {
		name = t.functionName(fn)
		for i, a := range args {
			if i < 3 {
				name += "_" + t.shortName(a)
			}
		}
		if path != nil {
			name = t.shortName(path.root) + "_" + fn.Name()
		}
		if name += knownName; len(name) > 100 {
			name = name[:100]
		}
	}
	i := &instance{fn: fn, args: args, path: path, name: t.unique(name, key), known: known}
	t.instances[key] = i
	t.queue = append(t.queue, i)
	return i.name
}

func (t *translator) functionName(fn *types.Func) string {
	if recv := fn.Signature().Recv(); recv != nil {
		typ := types.Unalias(recv.Type())
		if p, ok := typ.(*types.Pointer); ok {
			typ = types.Unalias(p.Elem())
		}
		if n, ok := typ.(*types.Named); ok {
			return n.Obj().Name() + "_" + fn.Name()
		}
	}
	return fn.Pkg().Name() + "_" + fn.Name()
}

// literal returns the Goose value of a string constant, which lives in the initial heap.
func (t *translator) literal(s string) string {
	if s == "" {
		return "Str {}"
	}
	p, ok := t.literals[s]
	if !ok {
		p = len(t.blob)
		t.literals[s] = p
		t.blob = append(t.blob, s...)
	}
	comment := ""
	if len(s) <= 60 && !strings.Contains(s, "*/") && !strings.Contains(s, "/*") && !strings.HasPrefix(s, "/") && !strings.HasSuffix(s, "/") {
		comment = " /*" + strings.Trim(strconv.QuoteToASCII(s), `"`) + "*/"
	}
	return fmt.Sprintf("Str { p: %d, n: %d }%s", p, len(s), comment)
}

// tag numbers a dynamic type.
func (t *translator) tag(typ types.Type) string {
	k := t.typeKey(typ)
	n, ok := t.tags[k]
	if !ok {
		t.tagTypes = append(t.tagTypes, typ)
		n = len(t.tagTypes)
		t.tags[k] = n
	}
	return t.tagName(n)
}

func (t *translator) tagName(n int) string {
	typ := t.tagTypes[n-1]
	name := t.shortName(typ)
	if _, ok := types.Unalias(typ).(*types.Pointer); ok {
		name = "p" + name
	}
	return t.unique("TAG_"+name, "tag "+t.typeKey(typ))
}

// inlineTag says whether an interface holds the value itself instead of a pointer to it.
func (t *translator) inlineTag(typ types.Type) bool {
	switch t.goose(typ) {
	case "bool", "u32", "i32", "u16", "i16", "u8", "i8":
		return true
	}
	return false
}

func (t *translator) toIface(typ types.Type, value string) string {
	if types.Identical(typ, types.Typ[types.UntypedNil]) {
		return "Iface {}"
	}
	tag := t.tag(typ)
	if t.goose(typ) == "Unit" {
		return "Iface { tag: " + tag + ", id: 1 }"
	}
	if t.inlineTag(typ) {
		if t.goose(typ) != "u32" {
			value = "(" + value + ") as! u32"
		}
		return "Iface { tag: " + tag + ", id: " + value + " }"
	}
	return "Iface { tag: " + tag + ", id: " + t.create(typ, value) + " }"
}

// fromIface unwraps a value whose tag is known to match.
func (t *translator) fromIface(typ types.Type, value string) string {
	switch g := t.goose(typ); {
	case g == "Unit":
		return "Unit {}"
	case g == "bool":
		return "(" + value + ".id != 0)"
	case g == "u32":
		return value + ".id"
	case t.inlineTag(typ):
		return "(" + value + ".id as! " + g + ")"
	}
	v := t.at(typ, value+".id")
	if t.needsClone(typ) {
		v = t.clone(typ) + "(" + v + ")"
	}
	return v
}

func (t *translator) isIface(typ types.Type) bool {
	_, ok := types.Unalias(typ).Underlying().(*types.Interface)
	return ok
}

// implements returns a test for whether a dynamic type satisfies an interface.
func (t *translator) implements(typ types.Type) string {
	k := t.typeKey(typ)
	if t.implemented[k] == nil {
		t.implemented[k] = typ
		t.implOrder = append(t.implOrder, k)
	}
	return t.unique("implements_"+t.shortName(typ), "implements "+k)
}

func signatureOf(t types.Type) *types.Signature {
	s, _ := types.Unalias(t).Underlying().(*types.Signature)
	return s
}

func (t *translator) signatureKey(s *types.Signature) string {
	var b strings.Builder
	for i := range s.Params().Len() {
		b.WriteString(t.typeKey(s.Params().At(i).Type()) + ",")
	}
	b.WriteString("->")
	for i := range s.Results().Len() {
		b.WriteString(t.typeKey(s.Results().At(i).Type()) + ",")
	}
	return b.String()
}

// value registers a function used as a value and returns its tag.
func (t *translator) value(s *types.Signature, key string, name string, call func(*function, string, []string) string) int {
	k := t.signatureKey(s)
	if v := t.valueSeen[k+"|"+key]; v != nil {
		return v.tag
	}
	if t.valueTypes[k] == nil {
		t.valueTypes[k] = s
		t.valueOrder = append(t.valueOrder, k)
	}
	// Each signature has its own caller. Number its cases consecutively so
	// Goose can use a single br_table. Tag zero still means a nil function.
	t.valueCount++
	v := &funcValue{tag: len(t.values[k]) + 1, name: name, call: call}
	t.valueSeen[k+"|"+key] = v
	t.values[k] = append(t.values[k], v)
	return v.tag
}

// caller names the function that calls any value with this signature.
func (t *translator) caller(s *types.Signature) string {
	k := t.signatureKey(s)
	if t.valueTypes[k] == nil {
		t.valueTypes[k] = s
		t.valueOrder = append(t.valueOrder, k)
	}
	name := "call"
	for i := range min(s.Params().Len(), 3) {
		name += "_" + t.shortName(s.Params().At(i).Type())
	}
	if s.Results().Len() > 0 {
		name += "_to_" + t.shortName(s.Results().At(0).Type())
	}
	return t.unique(name, "caller "+k)
}

func (t *translator) signature(s *types.Signature) (params []string, names []string, results string) {
	for i := range s.Params().Len() {
		n := "a" + strconv.Itoa(i+1)
		names = append(names, n)
		params = append(params, n+": "+t.goose(s.Params().At(i).Type()))
	}
	return params, names, t.results(s)
}

func (t *translator) results(s *types.Signature) string {
	if s.Results().Len() == 0 {
		return ""
	}
	var list []string
	for i := range s.Results().Len() {
		list = append(list, t.goose(s.Results().At(i).Type()))
	}
	return " -> " + strings.Join(list, ", ")
}

// method names the function that calls a method through an interface.
func (t *translator) method(iface types.Type, m *types.Func) string {
	k := t.typeKey(iface) + "." + m.Name()
	d := t.dispatches[k]
	if d == nil {
		d = &dispatch{name: t.unique(t.shortName(iface)+"_"+m.Name(), "method "+k), iface: iface, method: m}
		t.dispatches[k] = d
		t.dispatchSeq = append(t.dispatchSeq, k)
	}
	return d.name
}

// dispatchers writes the functions that choose a callee at run time.
func (t *translator) dispatchers() string {
	var b strings.Builder
	for i := 0; i < len(t.dispatchSeq); i++ {
		d := t.dispatches[t.dispatchSeq[i]]
		s := d.method.Signature()
		params, names, results := t.signature(s)
		f := &function{t: t, name: d.name, sig: s}
		t.recursion.node(d.name)
		fmt.Fprintf(&b, "%sfn %s(x: Iface%s)%s {\n    match x.tag {\n", recursiveMark(d.name), d.name, prefixed(params), results)
		iface := types.Unalias(d.iface).Underlying().(*types.Interface)
		for n := 0; n < len(t.tagTypes); n++ {
			typ := t.tagTypes[n]
			if t.isIface(typ) || !types.Implements(typ, iface) {
				continue
			}
			call := f.callMethod(nil, f.valuePlace(typ, t.fromIface(typ, "x")), d.method.Pkg(), d.method.Name(), names)
			if results != "" {
				call = "return " + call
			}
			fmt.Fprintf(&b, "        %s => { %s; },\n", t.tagName(n+1), call)
		}
		fmt.Fprintf(&b, "        _ => { abort(\"nil or unknown receiver of %s\"); },\n    }\n%s}\n\n", d.name, f.fallback())
	}
	for i := 0; i < len(t.valueOrder); i++ {
		k := t.valueOrder[i]
		s := t.valueTypes[k]
		name := t.caller(s)
		params, names, results := t.signature(s)
		f := &function{t: t, name: name, sig: s}
		t.recursion.node(name)
		fmt.Fprintf(&b, "%sfn %s(f: Func%s)%s {\n    match f.tag {\n", recursiveMark(name), name, prefixed(params), results)
		for j := 0; j < len(t.values[k]); j++ {
			v := t.values[k][j]
			call := v.call(f, "f.env", names)
			if results != "" {
				call = "return " + call
			}
			fmt.Fprintf(&b, "        %d => { %s; },\n", v.tag, call)
		}
		fmt.Fprintf(&b, "        _ => { abort(\"call of a nil function\"); },\n    }\n%s}\n\n", f.fallback())
	}
	for i := 0; i < len(t.implOrder); i++ {
		typ := t.implemented[t.implOrder[i]]
		iface := typ.Underlying().(*types.Interface)
		var tags []string
		for n, c := range t.tagTypes {
			if types.Implements(c, iface) {
				tags = append(tags, t.tagName(n+1))
			}
		}
		fmt.Fprintf(&b, "fn %s(tag: u32) -> bool {\n    match tag {\n", t.implements(typ))
		if len(tags) > 0 {
			fmt.Fprintf(&b, "        %s => { return true; },\n", strings.Join(tags, ", "))
		}
		b.WriteString("        _ => { return false; },\n    }\n}\n\n")
	}
	if t.ifaceEqual || t.ifaceHash {
		t.interfaceHelpers(&b)
	}
	return b.String()
}

func (t *translator) interfaceHelpers(b *strings.Builder) {
	name := "same_value Iface"
	t.recursion.node(name)
	fmt.Fprintf(b, "%sfn same_value(a: Iface, b: Iface) -> bool {\n    if a.tag != b.tag { return false; }\n    match a.tag {\n", recursiveMark(name))
	for n := 0; n < len(t.tagTypes); n++ {
		typ := t.tagTypes[n]
		if t.inlineTag(typ) || t.goose(typ) == "Unit" || !types.Comparable(typ) {
			continue
		}
		t.equalEdge(name, typ)
		a := t.arena(typ)
		fmt.Fprintf(b, "        %s => { return %s; },\n", t.tagName(n+1), t.equal(typ, a+"[a.id]", a+"[b.id]"))
	}
	b.WriteString("        _ => { return a.id == b.id; },\n    }\n}\n\n")
	if !t.ifaceHash {
		return
	}
	name = "hash_value Iface"
	t.recursion.node(name)
	fmt.Fprintf(b, "%sfn hash_value(a: Iface) -> u64 {\n    match a.tag {\n", recursiveMark(name))
	for n := 0; n < len(t.tagTypes); n++ {
		typ := t.tagTypes[n]
		if t.inlineTag(typ) || t.goose(typ) == "Unit" || !types.Comparable(typ) {
			continue
		}
		t.hashable(typ)
		t.recursion.edge(name, "hash_value "+t.goose(typ))
		fmt.Fprintf(b, "        %s => { return hash_value(%s[a.id]); },\n", t.tagName(n+1), t.arena(typ))
	}
	b.WriteString("        _ => { return hash_value(a.id); },\n    }\n}\n\n")
}

func prefixed(params []string) string {
	if len(params) == 0 {
		return ""
	}
	return ", " + strings.Join(params, ", ")
}

// constant names a package-level constant.
func (t *translator) constant(c *types.Const) string {
	if n, ok := t.constants[c]; ok {
		return n
	}
	n := t.unique(c.Pkg().Name()+"_"+c.Name(), "const "+c.Pkg().Path()+"."+c.Name())
	t.constants[c] = n
	fmt.Fprintf(t.file(t.fileOf(c.Pkg())+"_constants"), "const %s: %s = %s;\n", n, t.goose(c.Type()), t.constantText(c.Type(), c.Val()))
	return n
}

// variable names a package-level variable and queues its initializer.
func (t *translator) variable(v *types.Var) string {
	if n, ok := t.variables[v]; ok {
		return n
	}
	n := t.unique(v.Pkg().Name()+"_"+v.Name(), "var "+v.Pkg().Path()+"."+v.Name())
	t.variables[v] = n
	b := t.file(t.fileOf(v.Pkg()) + "_constants")
	if a, ok := v.Type().Underlying().(*types.Array); ok && t.backed[v] {
		fmt.Fprintf(b, "let %s: u32 = array_new(%s, %d);\n", n, t.arena(a.Elem()), a.Len())
	} else if t.boxed[v] {
		fmt.Fprintf(b, "let %s: u32 = %s;\n", n, t.create(v.Type(), t.zero(v.Type())))
	} else {
		fmt.Fprintf(b, "var %s: %s = %s;\n", n, t.goose(v.Type()), t.zero(v.Type()))
	}
	info := t.info[v.Pkg()]
	for _, init := range info.InitOrder {
		for _, l := range init.Lhs {
			if l == v {
				t.initializer(v.Pkg(), init)
				return n
			}
		}
	}
	return n
}

func (t *translator) initializer(pkg *types.Package, init *types.Initializer) {
	for _, l := range init.Lhs {
		if l.Name() != "_" {
			t.variable(l)
		}
	}
	first := ""
	for _, l := range init.Lhs {
		if l.Name() != "_" {
			first = t.variables[l]
			break
		}
	}
	name := "init_" + first
	if t.helper(name) {
		return
	}
	f := t.newFunction(name, pkg, nil, types.NewSignatureType(nil, nil, nil, nil, nil, false))
	if len(init.Lhs) == 1 {
		f.storePlace(init.Rhs, f.variablePlace(init.Lhs[0]), f.convert(init.Rhs, init.Lhs[0].Type()))
	} else {
		var temps []string
		for range init.Lhs {
			temps = append(temps, f.temp("v"))
		}
		f.line("let %s = %s;", strings.Join(temps, ", "), f.expr(init.Rhs))
		for i, l := range init.Lhs {
			if l.Name() != "_" {
				f.line("%s = %s;", f.variablePlace(l).write, temps[i])
			}
		}
	}
	f.finish("", nil)
	t.file(t.fileOf(pkg)).WriteString(f.text(""))
}

func (t *translator) fileOf(pkg *types.Package) string {
	name := pkg.Name()
	for other := range t.info {
		if other != pkg && other.Name() == name && len(other.Path()) < len(pkg.Path()) {
			return strings.NewReplacer("/", "_", ".", "_", "-", "_").Replace(pkg.Path())
		}
	}
	return name
}

// assemble joins the generated pieces into files.
func (t *translator) assemble() map[string]string {
	runtime := runtimeText + "\n" + heapSource(t.wordSamples)
	cyclic := t.recursion.cyclic()
	inlined := t.inlined(cyclic)
	out := map[string]string{}
	var types strings.Builder
	types.WriteString("// Generated by tools/port. Struct layouts and the arrays that hold them.\n\n")
	fmt.Fprintf(&types, "const NO_FORK: bool = %t;\nconst CHECKED: bool = %t;\n\n", t.noFork, t.checked)
	for _, s := range t.structOrder {
		if len(s.fields) == 0 {
			fmt.Fprintf(&types, "struct %s { }\n\n", s.name)
			continue
		}
		fmt.Fprintf(&types, "struct %s {\n    %s,\n}\n\n", s.name, strings.Join(s.fields, ",\n    "))
	}
	for i := range t.tagTypes {
		fmt.Fprintf(&types, "const %s: u32 = %d;\n", t.tagName(i+1), i+1)
	}
	types.WriteString("\n")
	sort.Strings(t.arenaOrder)
	for _, a := range t.arenaOrder {
		types.WriteString(a + "\n")
	}
	fmt.Fprintf(&types, "\nvar HEAP: u8[>..] = %s;\n", gooseBytes(t.blob))
	// Position 0 is the zero value of every type.
	fmt.Fprintf(&types, "var MEM: u32[>..] = [0 as u32; %d];\n\n", slices.Max(slices.Collect(maps.Values(t.wordsOf)))+64)
	layout := types.String()
	helpers := strings.Join(t.helpers, "\n") + "\n"
	split := newSplitter([]string{runtime, layout}, t.wordsOf)
	inline := func(name string) bool { return inlined[name] && !cyclic[name] }
	drop := func(name string) { delete(inlined, name) }
	split.identities(helpers)
	for _, name := range t.fileOrder {
		split.identities(t.files[name].String())
	}
	helpers = split.uncast(helpers)
	for _, name := range t.fileOrder {
		text := split.uncast(t.files[name].String())
		t.files[name].Reset()
		t.files[name].WriteString(text)
	}
	split.expressions(helpers, inline, drop)
	for _, name := range t.fileOrder {
		split.expressions(t.files[name].String(), inline, drop)
	}
	split.find(runtime, inline)
	split.find(helpers, inline)
	for _, name := range t.fileOrder {
		split.find(t.files[name].String(), inline)
	}
	finish := func(text string) string { return resolveMarks(split.finish(text), cyclic, inlined) }
	out["runtime.goose"] = finish(runtime)
	out["layout.goose"] = layout + finish(helpers)
	imports := []string{"import layout;", "import runtime;"}
	for _, name := range t.fileOrder {
		if name == "main" {
			continue
		}
		file := "go_" + name
		imports = append(imports, "import "+file+";")
		out[file+".goose"] = "// Generated by tools/port.\n\n" + finish(t.files[name].String())
	}
	defer func() { out["layout.goose"] += split.made() }()
	out["main.goose"] = "// Generated by tools/port.\n\n" + strings.Join(imports, "\n") + "\n\n" + finish(t.files["main"].String())
	maps.Copy(out, t.embedded)
	return out
}

func gooseBytes(data []byte) string {
	var b strings.Builder
	b.WriteByte('"')
	for _, c := range data {
		switch {
		case c == '"' || c == '\\':
			b.WriteByte('\\')
			b.WriteByte(c)
		case c == '\n':
			b.WriteString("\\n")
		case c >= 32 && c < 127:
			b.WriteByte(c)
		default:
			fmt.Fprintf(&b, "\\x%02x", c)
		}
	}
	b.WriteByte('"')
	return b.String()
}

var _ = token.NoPos
