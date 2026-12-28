package compiler

import (
	"cmp"
	"slices"

	"github.com/microsoft/TypeScript/tsc/internal/ast"
	"github.com/microsoft/TypeScript/tsc/internal/checker"
)

// nameIndex knows which top-level statements of a program mention or declare a name. It follows a change from statement to
// statement by the rules of reach.go, but can also follow names of the global scope, and only looks at what it reaches.
type nameIndex struct {
	program *Program
	jsx     []string
	ids     map[string]int32
	names   []string // by id
	files   []*fileNames
	into    [][]importEdge // for each file, the statements that import it
	leads   [][]int32      // for each file, those that the loader reaches from it, or nil if that is not certain: see leadsTo
	roots   []int32        // the files that the project names
	rest    []int32        // the files that are not reached from those
	// For each file, whether its place among the others matters, because it adds to something that others also add to.
	isOrdered []bool
	maxPlaces int            // how far a change is followed
	augmented map[int32]bool // the files that others add to
	star      int32          // stands for all names of a module
	normal    int32          // default
}

type fileNames struct {
	statements []statementNames
	uses       []nameUse       // sorted by name
	declared   map[int32]int32 // how many statements declare a name or assign to it
	top        map[int32]bool  // the names that statements declare
	isGlobal   bool            // whether its declarations are global
	opaque     bool            // whether its statements cannot be told apart
}

type nameUse struct {
	name      int32
	statement int32
	inside    bool // whether it only matters within the statement: see isInside
}

type statementNames struct {
	declares []int32
	exports  []int32
	globals  []int32 // what it adds to the global scope
	// What it adds to another module. An application often adds its own types to a library, and then most of both depend on
	// each other. So this only counts if what it adds did change: see span.joins.
	adds    []int32
	target  int32   // that module, or -1
	joined  []place // where others find what it adds to, besides that module, which can have it from others by export *
	written []int32 // variables that it assigns to or adds a property to
	flows   bool    // whether later statements can depend on it without mentioning a name of it
	isLink  bool    // whether it is an import or export declaration, which only passes names on
	unknown bool    // whether it adds to a module that is no file, so that a change of it goes where nothing here follows
}

// importEdge is a statement that imports a module.
type importEdge struct {
	file, statement int32
	whole           bool       // whether any change of the module matters to the whole statement
	star            bool       // export *
	exports         bool       // whether the pairs name exports of the importing file
	pairs           [][2]int32 // names in the module, and in the importing file
}

func (x *nameIndex) id(name string) int32 {
	id, ok := x.ids[name]
	if !ok {
		id = int32(len(x.names))
		x.ids[name] = id
		x.names = append(x.names, name)
	}
	return id
}

// newNameIndex looks at all files of a program that the checker has checked.
func newNameIndex(p *Program, c *checker.Checker) *nameIndex {
	x := &nameIndex{program: p, jsx: p.jsxNames(), ids: make(map[string]int32), augmented: make(map[int32]bool)}
	x.star = x.id("*")
	x.normal = x.id("default")
	x.files = make([]*fileNames, len(p.files))
	x.into = make([][]importEdge, len(p.files))
	x.isOrdered = make([]bool, len(p.files))
	for _, file := range p.orderedFiles() {
		x.isOrdered[p.fileIndex(file)] = true
	}
	statements := 0
	for i, file := range p.files {
		if !p.skipsFile(i) {
			statements += len(file.Statements.Nodes)
		}
		x.files[i] = x.describeFile(file, c)
		x.addImports(i, file)
	}
	x.maxPlaces = max(minPlaces, statements/5)
	x.prepareWalk()
	return x
}

func (x *nameIndex) describeFile(file *ast.SourceFile, c *checker.Checker) *fileNames {
	f := &fileNames{isGlobal: !ast.IsExternalOrCommonJSModule(file)}
	f.opaque = ast.IsSourceFileJS(file) || ast.IsJsonSourceFile(file) || slices.ContainsFunc(file.Pragmas, choosesJSX)
	for i, statement := range file.Statements.Nodes {
		s, uses := x.describeStatement(statement, int32(i))
		if len(s.adds) > 0 {
			for _, other := range c.Additions(statement) {
				if parent := other.Parent; ast.IsSourceFile(parent) && ast.IsExternalModule(parent.AsSourceFile()) && other.Name() != nil {
					index, name := int32(x.program.fileIndex(parent.AsSourceFile())), x.id(other.Name().Text())
					s.joined = append(s.joined, place{placeName, index, name})
					if ast.HasSyntacticModifier(other, ast.ModifierFlagsDefault) {
						name = x.normal
					}
					s.joined = append(s.joined, place{placeExport, index, name})
				} else if !ast.IsModuleBlock(parent) || !ast.IsExternalModuleAugmentation(parent.Parent) {
					s.unknown = true
				}
			}
		}
		if s.flows && isCallStatement(statement) && !file.IsDeclarationFile {
			s.flows = joins(statement) || evolves(ast.SkipParentheses(statement.Expression()).Expression()) || c.DecidesFlow(ast.SkipParentheses(statement.Expression()))
			if s.flows {
				// A function that is passed to the call can decide what it says about a variable.
				for i := range uses {
					uses[i].inside = false
				}
			}
		}
		f.statements = append(f.statements, s)
		f.uses = append(f.uses, uses...)
	}
	f.finish()
	return f
}

// finish works out what depends on several statements.
func (f *fileNames) finish() {
	f.declared, f.top = make(map[int32]int32), make(map[int32]bool)
	for i := range f.statements {
		for _, name := range f.statements[i].declares {
			f.declared[name]++
			f.top[name] = true
		}
		for _, name := range f.statements[i].written {
			f.declared[name]++
		}
	}
	slices.SortFunc(f.uses, func(a, b nameUse) int {
		if d := cmp.Compare(a.name, b.name); d != 0 {
			return d
		}
		return cmp.Compare(a.statement, b.statement)
	})
}

// isCallStatement reports whether a statement calls something and does nothing else.
func isCallStatement(statement *ast.Node) bool {
	return ast.IsExpressionStatement(statement) && ast.IsCallExpression(ast.SkipParentheses(statement.Expression()))
}

// setsProperty reports whether a statement assigns to a property of a variable and does nothing else.
func setsProperty(statement *ast.Node) bool {
	if !ast.IsExpressionStatement(statement) || !ast.IsBinaryExpression(statement.Expression()) {
		return false
	}
	assignment := statement.Expression().AsBinaryExpression()
	return assignment.OperatorToken.Kind == ast.KindEqualsToken && ast.IsPropertyAccessExpression(assignment.Left) && isDottedName(assignment.Left) &&
		!hasEffect(assignment.Right)
}

// assigned returns the names of the variables that something below a node assigns to.
func assigned(node *ast.Node) map[string]bool {
	var result map[string]bool
	var add func(target *ast.Node)
	add = func(target *ast.Node) {
		if ast.IsIdentifier(target) {
			if result == nil {
				result = make(map[string]bool)
			}
			result[target.Text()] = true
		}
		target.ForEachChild(func(child *ast.Node) bool {
			add(child)
			return false
		})
	}
	var visit func(node *ast.Node) bool
	visit = func(node *ast.Node) bool {
		switch node.Kind {
		case ast.KindBinaryExpression:
			if ast.IsAssignmentOperator(node.AsBinaryExpression().OperatorToken.Kind) {
				add(node.AsBinaryExpression().Left)
			}
		case ast.KindPrefixUnaryExpression:
			if operator := node.AsPrefixUnaryExpression().Operator; operator == ast.KindPlusPlusToken || operator == ast.KindMinusMinusToken {
				add(node.AsPrefixUnaryExpression().Operand)
			}
		case ast.KindPostfixUnaryExpression:
			add(node.AsPostfixUnaryExpression().Operand)
		case ast.KindForInStatement, ast.KindForOfStatement:
			if !ast.IsVariableDeclarationList(node.Initializer()) {
				add(node.Initializer())
			}
		}
		node.ForEachChild(visit)
		return false
	}
	visit(node)
	return result
}

// declaredBelow returns the names that are declared in a statement such as a loop, without those in functions.
func declaredBelow(statement *ast.Node) []string {
	var result []string
	var visit func(node *ast.Node) bool
	visit = func(node *ast.Node) bool {
		if name := node.Name(); ast.IsDeclaration(node) && name != nil && ast.IsIdentifier(name) && !slices.Contains(result, name.Text()) {
			result = append(result, name.Text())
		}
		if !ast.IsFunctionLike(node) && !ast.IsClassLike(node) {
			node.ForEachChild(visit)
		}
		return false
	}
	visit(statement)
	return result
}

// joins reports whether a function in an expression runs as part of the code around it.
func joins(node *ast.Node) bool {
	return node.ForEachChild(func(child *ast.Node) bool {
		return joinsFlow(child) || !ast.IsFunctionLike(child) && joins(child)
	})
}

func (x *nameIndex) describeStatement(statement *ast.Node, index int32) (statementNames, []nameUse) {
	info := describe(statement, x.jsx)
	s := statementNames{target: -1, flows: info.flows, isLink: ast.IsImportDeclaration(statement) || ast.IsExportDeclaration(statement)}
	uses := make([]nameUse, 0, len(info.mentions))
	for name := range info.mentions {
		uses = append(uses, nameUse{x.id(name), index, !info.outside[name]})
	}
	if info.isVague {
		info.declares = declaredBelow(statement)
	}
	for _, name := range info.declares {
		s.declares = append(s.declares, x.id(name))
	}
	exports := make(map[string]bool)
	if !exportsOf(&info, exports) {
		exports["*"] = true
	}
	if ast.GetSourceFileOfNode(statement).IsDeclarationFile && !ast.IsImportDeclaration(statement) {
		for _, name := range info.declares {
			exports[name] = true
		}
	}
	for name := range exports {
		s.exports = append(s.exports, x.id(name))
	}
	for name := range info.written {
		s.written = append(s.written, x.id(name))
	}
	for name := range assigned(statement) {
		if !info.written[name] {
			s.written = append(s.written, x.id(name))
		}
	}
	if setsProperty(statement) && !joins(statement) {
		// That it narrows the property only matters to those who mention the variable.
		s.flows = false
	}
	if statement.Kind == ast.KindNamespaceExportDeclaration {
		s.globals = append(s.globals, x.id(statement.Name().Text()))
	}
	if augments(statement) && statement.Body() != nil && ast.IsModuleBlock(statement.Body()) {
		var names []int32
		for _, inner := range statement.Body().Statements() {
			for _, name := range describe(inner, nil).declares {
				names = append(names, x.id(name))
			}
		}
		if ast.IsGlobalScopeAugmentation(statement) {
			s.globals = names
		} else {
			s.adds = names
			s.unknown = true
			if target := x.program.importedFile(ast.GetSourceFileOfNode(statement), statement.Name()); target != nil {
				s.target = int32(x.program.fileIndex(target))
				s.unknown = false
				x.augmented[s.target] = true
			}
		}
	}
	return s, uses
}

func (x *nameIndex) addImports(index int, file *ast.SourceFile) {
	for _, name := range file.Imports() {
		target := x.program.importedFile(file, name)
		if target == nil {
			continue
		}
		at := x.program.fileIndex(target)
		statement := ast.FindAncestor(name, func(node *ast.Node) bool { return node.Parent != nil && ast.IsSourceFile(node.Parent) })
		e := importEdge{file: int32(index), statement: -1}
		if statement != nil {
			e.statement = int32(slices.Index(file.Statements.Nodes, statement))
		}
		pair := func(from string, to *ast.Node) { e.pairs = append(e.pairs, [2]int32{x.id(from), x.id(to.Text())}) }
		switch name.Parent.Kind {
		case ast.KindImportDeclaration:
			clause := name.Parent.ImportClause()
			if clause == nil {
				continue
			}
			if clause.Name() != nil {
				pair("default", clause.Name())
			}
			if bindings := clause.AsImportClause().NamedBindings; bindings != nil {
				if ast.IsNamespaceImport(bindings) {
					pair("*", bindings.Name())
				} else {
					for _, element := range bindings.Elements() {
						pair(element.PropertyNameOrName().Text(), element.Name())
					}
				}
			}
		case ast.KindExportDeclaration:
			e.exports = true
			clause := name.Parent.AsExportDeclaration().ExportClause
			if clause == nil {
				e.star = true
			} else if ast.IsNamespaceExport(clause) {
				pair("*", clause.Name())
			} else {
				for _, element := range clause.Elements() {
					pair(element.PropertyNameOrName().Text(), element.Name())
				}
			}
		default:
			e.whole = true
		}
		x.into[at] = append(x.into[at], e)
	}
}

// replace takes a new version of a file, in which statement i has the position that pairs[i] says in the old one, or is
// new or different if that is -1. What the old version imports was dropped before.
func (x *nameIndex) replace(index int, file *ast.SourceFile, pairs []int) {
	old := x.files[index]
	f := &fileNames{isGlobal: old.isGlobal, opaque: old.opaque}
	moved := make([]int32, len(old.statements))
	for i := range moved {
		moved[i] = -1
	}
	for i, statement := range file.Statements.Nodes {
		if at := pairs[i]; at >= 0 {
			moved[at] = int32(i)
			f.statements = append(f.statements, old.statements[at])
			continue
		}
		s, uses := x.describeStatement(statement, int32(i))
		if isCallStatement(statement) {
			// Whether that is right is seen once its function is known.
			s.flows = joins(statement) || evolves(ast.SkipParentheses(statement.Expression()).Expression())
		}
		f.statements = append(f.statements, s)
		f.uses = append(f.uses, uses...)
	}
	for _, use := range old.uses {
		if at := moved[use.statement]; at >= 0 {
			use.statement = at
			f.uses = append(f.uses, use)
		}
	}
	f.finish()
	x.files[index] = f
	x.addImports(index, file)
}

// isDeclared reports whether a statement of the file itself declares a name. What one assigns to is otherwise its own, such
// as a local variable of a function.
func (f *fileNames) isDeclared(name int32) bool {
	_, ok := f.top[name]
	return ok
}

// use returns the first use of a name in a file, or the place where it would be.
func (f *fileNames) use(name int32) int {
	at, _ := slices.BinarySearchFunc(f.uses, name, func(u nameUse, name int32) int { return cmp.Compare(u.name, name) })
	return at
}

// A place is something that a change can reach.
type place struct {
	kind placeKind
	file int32
	item int32 // a statement or name
}

type placeKind int32

const (
	placeStatement placeKind = iota
	placeName                // what a name means in a module
	placeGlobal              // what a name means in the global scope
	placeExport              // what others get from a module by a name
)

// placeInfo is a place that a change reached.
type placeInfo struct {
	place
	out    []placeEdge
	links  []place // import and export declarations that this name or export comes through
	spread bool    // whether out is known
}

type placeEdge struct {
	to     int32
	inside bool // the change matters only within that statement
	flow   bool // the change matters to all of that statement
}

// span is all that a change can reach.
type span struct {
	*nameIndex
	places []placeInfo
	known  map[place]int32
	queue  []int32
	joins  bool // whether it goes on where statementNames.joined says
}

func (x *nameIndex) newSpan() *span { return &span{nameIndex: x, known: make(map[place]int32)} }

func (s *span) at(p place) int32 {
	i, ok := s.known[p]
	if !ok {
		i = int32(len(s.places))
		s.known[p] = i
		s.places = append(s.places, placeInfo{place: p})
	}
	return i
}

// reach adds a place, and what depends on it.
func (s *span) reach(p place) int32 {
	i := s.at(p)
	if !s.places[i].spread {
		s.places[i].spread = true
		s.queue = append(s.queue, i)
	}
	return i
}

func (s *span) name(file, name int32) place {
	if s.files[file].isGlobal {
		return place{placeGlobal, -1, name}
	}
	return place{placeName, file, name}
}

// whole adds an edge to a statement of which everything matters.
func (s *span) whole(from int32, to place) {
	edge := placeEdge{to: s.reach(to), flow: true}
	s.places[from].out = append(s.places[from].out, edge)
}

func (s *span) edge(from int32, to place) {
	edge := placeEdge{to: s.reach(to)}
	s.places[from].out = append(s.places[from].out, edge)
}

// A change is followed to this many places, or in a large program to as many as a fifth of the statements that are checked.
// One that may reach more takes longer to follow than checking everything.
const minPlaces = 4000

func (s *span) spread() bool {
	for len(s.queue) > 0 {
		if len(s.places) > s.maxPlaces {
			return false
		}
		at := s.queue[len(s.queue)-1]
		s.queue = s.queue[:len(s.queue)-1]
		p := s.places[at].place
		switch p.kind {
		case placeStatement:
			s.spreadStatement(at, p)
		case placeName:
			s.spreadName(at, p.file, p.item)
		case placeGlobal:
			for i := range s.files {
				s.spreadName(at, int32(i), p.item)
			}
		case placeExport:
			s.spreadExport(at, p)
		}
	}
	return true
}

func (s *span) spreadStatement(at int32, p place) {
	f := s.files[p.file]
	statement := &f.statements[p.item]
	for _, name := range statement.declares {
		s.edge(at, s.name(p.file, name))
	}
	for _, name := range statement.written {
		if f.isGlobal || f.opaque || f.isDeclared(name) {
			s.edge(at, s.name(p.file, name))
		}
	}
	for _, name := range statement.exports {
		s.edge(at, place{placeExport, p.file, name})
	}
	for _, name := range statement.globals {
		s.edge(at, place{placeGlobal, -1, name})
	}
	if s.joins {
		for _, name := range s.joinedBy(statement) {
			s.edge(at, name)
		}
	}
	if f.opaque {
		s.edge(at, place{placeExport, p.file, s.star})
	}
	if statement.flows || f.opaque {
		for i := range f.statements {
			if i > int(p.item) || f.opaque && i != int(p.item) {
				s.whole(at, place{placeStatement, p.file, int32(i)})
			}
		}
	}
}

// joinedBy returns where others find what a statement adds to other modules.
func (s *span) joinedBy(statement *statementNames) []place {
	result := slices.Clone(statement.joined)
	if statement.target >= 0 {
		for _, name := range statement.adds {
			result = append(result, place{placeExport, statement.target, name}, s.name(statement.target, name))
		}
	}
	return result
}

func (s *span) spreadName(at, file, name int32) {
	f := s.files[file]
	if f.opaque {
		for i := range f.statements {
			s.whole(at, place{placeStatement, file, int32(i)})
		}
		return
	}
	for i := f.use(name); i < len(f.uses) && f.uses[i].name == name; i++ {
		use := f.uses[i]
		statement := &f.statements[use.statement]
		to := place{placeStatement, file, use.statement}
		if statement.isLink {
			s.places[at].links = append(s.places[at].links, to)
			node := s.program.files[file].Statements.Nodes[use.statement]
			if ast.IsExportDeclaration(node) && node.AsExportDeclaration().ModuleSpecifier == nil {
				for _, element := range node.AsExportDeclaration().ExportClause.Elements() {
					if element.PropertyNameOrName().Text() == s.names[name] {
						s.edge(at, place{placeExport, file, s.id(element.Name().Text())})
					}
				}
			}
			continue
		}
		if f.declared[name] == 1 && slices.Contains(statement.declares, name) {
			// It is what it is because of this statement.
			continue
		}
		if use.inside {
			edge := placeEdge{to: s.at(to), inside: true}
			s.places[at].out = append(s.places[at].out, edge)
		} else {
			s.edge(at, to)
		}
	}
}

func (s *span) spreadExport(at int32, p place) {
	for _, e := range s.into[p.file] {
		to := place{placeStatement, e.file, e.statement}
		if e.statement < 0 {
			// The compiler adds this import, for all JSX syntax in the file.
			for i := range s.files[e.file].statements {
				s.whole(at, place{placeStatement, e.file, int32(i)})
			}
			continue
		}
		if e.whole {
			s.whole(at, to)
			continue
		}
		if e.star {
			s.places[at].links = append(s.places[at].links, to)
			if p.item != s.normal {
				s.edge(at, place{placeExport, e.file, p.item})
			}
			continue
		}
		for _, pair := range e.pairs {
			// The default export of a CommonJS module can be the module.
			if pair[0] != p.item && pair[0] != s.star && p.item != s.star && pair[0] != s.normal {
				continue
			}
			s.places[at].links = append(s.places[at].links, to)
			if e.exports {
				s.edge(at, place{placeExport, e.file, pair[1]})
			} else {
				s.edge(at, s.name(e.file, pair[1]))
			}
		}
	}
}

// order returns the places in groups. Each group only depends on those before it. The places of one group depend on each
// other.
func (s *span) order() [][]int32 {
	// Tarjan's algorithm.
	count := len(s.places)
	number, lowest, open := make([]int32, count), make([]int32, count), make([]bool, count)
	var stack []int32
	var groups [][]int32
	next := int32(0)
	var visit func(at int32)
	visit = func(at int32) {
		next++
		number[at], lowest[at] = next, next
		open[at] = true
		stack = append(stack, at)
		for _, e := range s.places[at].out {
			if number[e.to] == 0 {
				visit(e.to)
				lowest[at] = min(lowest[at], lowest[e.to])
			} else if open[e.to] {
				lowest[at] = min(lowest[at], number[e.to])
			}
		}
		if lowest[at] != number[at] {
			return
		}
		start := len(stack) - 1
		for stack[start] != at {
			start--
		}
		group := slices.Clone(stack[start:])
		for _, member := range group {
			open[member] = false
		}
		stack = stack[:start]
		groups = append(groups, group)
	}
	for i := range s.places {
		if number[i] == 0 {
			visit(int32(i))
		}
	}
	slices.Reverse(groups)
	return groups
}
