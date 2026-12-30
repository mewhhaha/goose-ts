package compiler

import (
	"cmp"
	"maps"
	"slices"

	"github.com/microsoft/TypeScript/tsc/internal/ast"
	"github.com/microsoft/TypeScript/tsc/internal/binder"
	"github.com/microsoft/TypeScript/tsc/internal/checkcache"
	"github.com/microsoft/TypeScript/tsc/internal/checker"
	"github.com/microsoft/TypeScript/tsc/internal/core"
	"github.com/microsoft/TypeScript/tsc/internal/goosert/context"
	"github.com/microsoft/TypeScript/tsc/internal/goosert/host"
	"github.com/microsoft/TypeScript/tsc/internal/module"
	"github.com/microsoft/TypeScript/tsc/internal/tspath"
	"github.com/microsoft/TypeScript/tsc/internal/vfs/cachedvfs"
)

// The checker of a warm image knows the types of a whole program. After an edit, most of them are still right. A recheck
// puts what changed into the files that the checker knows, and lets it forget only what the change reaches:
//
//   - A function with another body but the same head stays, and gets the new body.
//   - Any other statement that differs is replaced. The symbols that it declares stay, with new contents, so that the
//     statements which import them find them.
//   - From there, names.go says which statements can depend on the change. They are taken in an order where each comes
//     after those that it depends on. The checker forgets what it knew of one and finds out anew what it declares. If
//     others see the same as before, the change goes no further.
//   - What was reached is checked again. The other errors of the program are still right.
//   - A file that is new to the program counts as one whose statements are all new. One that is not part of it any more
//     stays where it is, but nothing imports it, and nobody asks for its errors: see imports.go.
//
// The process ends afterwards, so nothing has to be undone, and whenever something is not certain it can give up: then the
// image without a checker does the work.

// recheck is one such run.
type recheck struct {
	program *Program
	checker *checker.Checker
	names   *nameIndex
	files   []*changedFile
	span    *span
	origin  map[int32]*origin                     // by place in span: the statements to start from
	done    map[place]bool                        // the statements that the checker forgot already
	whole   map[int32]map[*ast.Node]bool          // by file, the statements to check
	parts   map[int32][]*ast.Node                 // by file, the functions to check in other statements
	errors  map[*ast.SourceFile][]*ast.Diagnostic // those of the baseline that still hold
	// Places that changed because of what a statement adds to another module.
	joined  []place
	added   []int32        // the files that the program did not have
	dropped map[int32]bool // the files that nothing leads to any more
	isMoved bool           // whether the other files come in another order
	isLed   bool           // whether imports can lead elsewhere than before
	// Whether a package.json file changed.
	hasPackages bool
	wasStopped  bool // whether something kept checkFiles from finding out that no declarations have errors
	resolver    *module.DefaultResolver
	loader      *fileLoader
	circles     int // how many the checker had met before
	hidden      int // the same for checker.HiddenCircles
	isHidden    bool // whether it, or a process that helps, has met such a one since then
}

// changedFile is a file with other contents than in the image.
type changedFile struct {
	index         int32
	before, after *ast.SourceFile
	pairs         []int                     // for each new statement, the same one in the old file, or -1
	grafts        map[int]*functionGraft    // by new position, for those of pairs that differ in the bodies of functions
	twins         map[int]*checker.Declared // by new position, what an old statement at the same place declared, for others and those of grafts
	gone          []statementNames          // the old statements without a counterpart
	flowsFrom     int                       // the first new statement that a statement in gone could end or narrow, or -1
	renames       bool                      // whether errors can name a module that it imports in another way
	reexports     bool                      // whether it exports other names than before
}

// origin says how a statement changed.
type origin struct {
	graft *functionGraft
	twin  *checker.Declared // of the statement that this one replaces, or from before the graft
	isNew bool              // whether the checker does not know it
}

// functionGraft has functions of a statement that differ in their bodies only.
type functionGraft struct {
	alike
	old, now []*ast.Node
	inferred []*ast.Node // those of the old functions whose results can differ
	asked    []*ast.Node // calls of both versions that must not decide the flow of control: see alike.calls
	results  []*checker.Result
}

// Recheck returns the errors of the program after some of its files changed. It reports whether that is certain.
func Recheck(change checkcache.Change) ([]*ast.Diagnostic, bool) {
	r := &recheck{program: baseline.program, checker: warm.checker, names: warm.names, done: make(map[place]bool),
		whole: make(map[int32]map[*ast.Node]bool), parts: make(map[int32][]*ast.Node), origin: make(map[int32]*origin),
		circles: warm.checker.CirclesMet(), hidden: warm.checker.HiddenCircles()}
	var unparsed []*ast.Diagnostic
	if fs, isCached := r.program.Host().FS().(*cachedvfs.FS); isCached && change.Other {
		fs.ClearCache()
	}
	files, ok := r.takePackages(change.Files)
	if !ok {
		return nil, false
	}
	r.program.notes = nil // these are about the files as they were loaded
	r.checker.StartAgain()
	r.checker.Trace()
	if !r.loadAll(files) {
		return nil, false
	}
	var names []tspath.RootedFilePath
	if change.Listed {
		if names = r.list(); names == nil {
			return nil, false
		}
	}
	if !r.arrange(names, change.Gone) {
		return nil, false
	}
	for _, f := range r.files {
		unparsed = append(unparsed, f.after.Diagnostics()...)
	}
	for _, index := range r.added {
		unparsed = append(unparsed, r.program.files[index].Diagnostics()...)
	}
	if len(unparsed) > 0 {
		// Without these errors, there would be a search for others.
		return SortAndDeduplicateDiagnostics(unparsed), true
	}
	if !r.keepErrors() {
		return nil, false
	}
	r.span = r.names.newSpan()
	outdated := maps.Clone(r.dropped)
	if outdated == nil {
		outdated = make(map[int32]bool)
	}
	for _, f := range r.files {
		outdated[f.index] = true
	}
	r.names.drop(outdated)
	for _, f := range r.files {
		if !r.apply(f) {
			return nil, false
		}
	}
	for _, index := range r.added {
		file := r.program.files[index]
		pairs := make([]int, len(file.Statements.Nodes))
		for i := range pairs {
			pairs[i] = -1
		}
		r.names.replace(int(index), file, pairs)
		if !r.program.SkipTypeChecking(file, false) {
			r.files = append(r.files, &changedFile{index: index, before: file, after: file, pairs: pairs, flowsFrom: -1})
		}
	}
	for _, f := range r.files {
		r.start(f)
	}
	modules := r.changedModules()
	for _, index := range modules {
		module := r.program.files[index].Symbol
		r.checker.ForgetExports(module)
		if module != nil && slices.ContainsFunc(r.files, func(f *changedFile) bool { return f.reexports }) {
			// What an import of the whole module stands for can depend on its members, before any of them is met.
			r.checker.ForgetSymbol(module)
		}
	}
	r.startFromErrors(modules)
	if !r.span.spread() || !r.follow() || !r.followJoined() {
		return nil, false
	}
	for _, f := range r.files {
		if !slices.Contains(r.added, f.index) {
			continue
		}
		if r.whole[f.index] == nil {
			r.whole[f.index] = make(map[*ast.Node]bool)
		}
		for _, statement := range f.after.Statements.Nodes {
			r.whole[f.index][statement] = true
		}
	}
	return r.check()
}

// list returns the names of the project's files after entries of directories changed, and loads those that are new to the
// program. It returns nil if a recheck cannot deal with that.
func (r *recheck) list() []tspath.RootedFilePath {
	p := r.program
	config := p.CommandLine()
	if r.names.leads == nil || config.ConfigFile == nil || p.Options().TypeRoots != nil {
		return nil
	}
	names := config.ReloadFileNamesOfParsedCommandLine(p.Host().FS()).FileNames()
	for _, name := range names {
		path := p.PathKeyForFileName(name)
		if file := p.filesByPath[path]; file == nil && r.addFile(name, path, nil, false) == nil || file != nil && p.IsSourceFileFromExternalLibrary(file) {
			return nil
		}
	}
	return names
}

// loadAll reads the changed files and finds out what differs. It reports whether a recheck can deal with that, and whether
// it pays: a change of a file that most others import can reach more than maxPlaces. That is known from the old names, so
// such files come first.
func (r *recheck) loadAll(changed []string) bool {
	p := r.program
	places := make(map[string]int, len(changed))
	for i, file := range p.files {
		if name := file.FileName().AsString(); slices.Contains(changed, name) {
			places[name] = i
		}
	}
	if len(places) < len(changed) {
		return false
	}
	changed = slices.Clone(changed)
	slices.SortStableFunc(changed, func(a, b string) int { return len(r.names.into[places[b]]) - len(r.names.into[places[a]]) })
	reached := r.names.newSpan()
	for _, name := range changed {
		f := r.load(places[name])
		if f == nil {
			return false
		}
		r.files = append(r.files, f)
		if len(f.after.Diagnostics()) > 0 {
			// Nothing else counts then.
			continue
		}
		binder.BindSourceFile(f.after)
		if !r.compare(f) {
			return false
		}
		for j := range f.before.Statements.Nodes {
			if !slices.Contains(f.pairs, j) {
				reached.reach(place{placeStatement, f.index, int32(j)})
			}
		}
		if !reached.spread() {
			return false
		}
	}
	return true
}

// load reads a changed file. It returns nil if a recheck cannot deal with that.
func (r *recheck) load(index int) *changedFile {
	p := r.program
	before := p.files[index]
	path := before.PathKey()
	_, isRedirect := p.redirectFilesByPath[path]
	_, isRedirectTarget := p.redirectTargetsMap[path]
	if isRedirect || isRedirectTarget || before.ContentMapper() != "" || ast.IsSourceFileJS(before) || ast.IsJsonSourceFile(before) || !ast.IsExternalModule(before) {
		return nil
	}
	after := p.Host().GetSourceFile(before.ParseOptions())
	if !isSameBesidesImports(before, after) || !p.hasSameSyntheticImports(before, after) || !samePragmas(before, after) || slices.ContainsFunc(after.Pragmas, choosesJSX) {
		return nil
	}
	named := p.specifiers(before)
	if !p.canReplaceFileInProgram(before, after) && (r.names.leads == nil || !r.takeImports(after)) {
		return nil
	}
	return &changedFile{renames: !sameSpecifiers(named, p.specifiers(after)), index: int32(index), before: before, after: after, grafts: make(map[int]*functionGraft), twins: make(map[int]*checker.Declared), flowsFrom: -1}
}

// compare finds the counterparts of statements in the old file, and asks the checker about those that have none while it
// still can.
func (r *recheck) compare(f *changedFile) bool {
	if r.program.SkipTypeChecking(f.before, false) || r.checker.IsMerged(f.before.AsNode()) || r.names.augmented[f.index] {
		return false
	}
	// In a declaration file the first export declaration turns off implicit exports.
	// Even unchanged statements can then bind to different local and exported symbols.
	if (f.before.AsNode().Flags^f.after.AsNode().Flags)&ast.NodeFlagsExportContext != 0 {
		return false
	}
	exports, others := f.before.Symbol.Exports(), f.after.Symbol.Exports()
	f.reexports = exports.Len() != others.Len()
	for name := range exports.All() {
		f.reexports = f.reexports || others.Get(name) == nil
	}
	old, now := f.before.Statements.Nodes, f.after.Statements.Nodes
	compared := alike{program: r.program, before: f.before, after: f.after}
	f.pairs = compared.pair(old, now)
	// Between two pairs, statements that differ can be versions of the same one.
	twins := make(map[int]int)
	at, last := 0, -1
	for i := 0; i <= len(now); i++ {
		end := len(old)
		if i < len(now) {
			if f.pairs[i] < 0 {
				continue
			}
			end = f.pairs[i]
		}
		for k := last + 1; k < i; k++ {
			for j := at; j < end; j++ {
				if old[j].Kind == now[k].Kind && (end-at == i-last-1 && j-at == k-last-1 || sameName(old[j], now[k])) {
					twins[k] = j
					at = j + 1
					break
				}
			}
		}
		last, at = i, end+1
	}
	hasErrors := r.statementsWithErrors(f.before)
	for k := range now {
		j, ok := twins[k]
		if !ok || augments(old[j]) {
			continue
		}
		g := &functionGraft{alike: compared}
		g.calls = &g.asked
		if !hasErrors[old[j]] && g.find(old[j], now[k], false) && r.canGraft(f, g, old[j], now[k]) {
			f.pairs[k] = j
			f.grafts[k] = g
			f.twins[k] = r.checker.DeclaredBefore(old[j]).At(old[j])
		}
	}
	ast.Regroup(f.before, f.after, f.pairs)
	for k := range now {
		if f.pairs[k] >= 0 {
			continue
		}
		delete(f.grafts, k)
		if augments(now[k]) || now[k].Kind == ast.KindNamespaceExportDeclaration {
			return false
		}
		if j, ok := twins[k]; ok {
			f.twins[k] = r.checker.DeclaredBefore(old[j])
		}
	}
	known := r.names.files[f.index]
	for j, statement := range old {
		if slices.Contains(f.pairs, j) {
			continue
		}
		if augments(statement) || statement.Kind == ast.KindNamespaceExportDeclaration || r.checker.IsMerged(statement) {
			return false
		}
		f.gone = append(f.gone, known.statements[j])
		if known.statements[j].flows && f.flowsFrom < 0 {
			f.flowsFrom = 0
			for k, at := range f.pairs {
				if at >= 0 && at < j {
					f.flowsFrom = k + 1
				}
			}
		}
	}
	return true
}

func sameName(a, b *ast.Node) bool {
	x, y := describe(a, nil).declares, describe(b, nil).declares
	return len(x) > 0 && slices.Equal(x, y)
}

// pair returns the position of the same statement in the old list for each new one, or -1. The order is the same in both.
func (a alike) pair(old, now []*ast.Node) []int {
	start, oldEnd, end := a.difference(old, now)
	pairs := make([]int, len(now))
	next := start
	for i := range now {
		pairs[i] = -1
		if i < start {
			pairs[i] = i
		} else if i >= end {
			pairs[i] = i - end + oldEnd
		} else {
			for j := next; j < oldEnd; j++ {
				if old[j].Kind == now[i].Kind && a.text(old[j], a.before) == a.text(now[i], a.after) {
					pairs[i] = j
					next = j + 1
					break
				}
			}
		}
	}
	return pairs
}

// canGraft asks the checker whether the functions of a graft can be compared afterwards.
func (r *recheck) canGraft(f *changedFile, g *functionGraft, x, y *ast.Node) bool {
	if len(g.old) == 0 {
		return false
	}
	for _, statement := range []*ast.Node{x, y} {
		for name := range assigned(statement) {
			if f.after.Locals.Get(name) != nil || f.before.Locals.Get(name) != nil {
				return false
			}
		}
		for name := range describe(statement, nil).written {
			if f.after.Locals.Get(name) != nil || f.before.Locals.Get(name) != nil {
				return false
			}
		}
	}
	var added []*ast.Node
	for _, call := range g.asked {
		if ast.GetSourceFileOfNode(call) == g.after {
			added = append(added, call)
		} else if r.checker.DecidesFlow(call) {
			return false
		}
	}
	g.asked = added
	for _, function := range g.inferred {
		result := r.checker.ResultOf(function)
		if result == nil {
			return false
		}
		g.results = append(g.results, result)
	}
	return true
}

// find looks for functions where two versions of a node differ. It returns false if they also differ elsewhere, or if a
// body can matter outside of its function.
func (g *functionGraft) find(x, y *ast.Node, inFunction bool) bool {
	if x.Kind != y.Kind {
		return false
	}
	if g.text(x, g.before) == g.text(y, g.after) {
		return true
	}
	isFunction := ast.IsFunctionLike(x)
	if isFunction && x.Body() != nil && y.Body() != nil && ast.IsBlock(x.Body()) && ast.IsBlock(y.Body()) {
		a, b := x.Body(), y.Body()
		if ast.IsConstructorDeclaration(x) || joinsFlow(x) || inFunction && x.Type() != nil ||
			g.before.Text()[x.Pos():a.Pos()] != g.after.Text()[y.Pos():b.Pos()] || a.End() != x.End() || b.End() != y.End() {
			// A constructor decides the types of properties. A function with a written type can assign to variables of the
			// one around it.
			return false
		}
		asked := len(g.asked)
		if !g.nodes(a, b) {
			g.asked = g.asked[:asked]
			if !canInfer(x) || !canInfer(y) {
				return false
			}
			g.inferred = append(g.inferred, x)
		}
		g.old = append(g.old, x)
		g.now = append(g.now, y)
		return true
	}
	if x.Kind == ast.KindClassStaticBlockDeclaration || ast.IsBlock(x) {
		return false
	}
	xs, ys := ast.ChildrenOf(x), ast.ChildrenOf(y)
	if len(xs) == 0 || len(xs) != len(ys) {
		return false
	}
	atX, atY := x.Pos(), y.Pos()
	for i := range xs {
		if xs[i].Pos() < atX || ys[i].Pos() < atY || g.before.Text()[atX:xs[i].Pos()] != g.after.Text()[atY:ys[i].Pos()] ||
			!g.find(xs[i], ys[i], inFunction || isFunction) {
			return false
		}
		atX, atY = xs[i].End(), ys[i].End()
	}
	return g.before.Text()[atX:x.End()] == g.after.Text()[atY:y.End()]
}

// canInfer reports whether the checker can find out again what a function without a written result type returns: its type
// must not take part in an inference around it. In a class, its body must not mention a member that can have its type
// because of what this function returns: the checker already knows that one, but a check from the start could find a circle.
func canInfer(function *ast.Node) bool {
	if function.Type() != nil {
		return false
	}
	parent := function.Parent
	switch {
	case ast.IsFunctionDeclaration(function):
		return ast.IsSourceFile(parent)
	case ast.IsArrowFunction(function) || ast.IsFunctionExpression(function):
		return ast.IsVariableDeclaration(parent) && parent.Type() == nil && ast.IsSourceFile(parent.Parent.Parent.Parent)
	case ast.IsMethodDeclaration(function) && ast.IsClassDeclaration(parent) && ast.IsSourceFile(parent.Parent):
		names := make(map[string]bool)
		if name := parent.Name(); name != nil {
			names[name.Text()] = true
		}
		for _, member := range parent.Members() {
			if name := member.Name(); name != nil && member.Type() == nil {
				if !ast.IsIdentifier(name) && !ast.IsPrivateIdentifier(name) {
					return false
				}
				names[name.Text()] = true
			}
		}
		return !mentions(function.Body(), names)
	}
	return false
}

// statementOf returns the statement of a file that a position is in, or nil.
func statementOf(file *ast.SourceFile, position int) *ast.Node {
	at, found := slices.BinarySearchFunc(file.Statements.Nodes, position, func(statement *ast.Node, position int) int { return cmp.Compare(statement.Pos(), position) })
	if !found {
		at--
	}
	if at < 0 || position > file.Statements.Nodes[at].End() {
		return nil
	}
	return file.Statements.Nodes[at]
}

// statementsWithErrors returns the statements of a file where the baseline has an error.
func (r *recheck) statementsWithErrors(file *ast.SourceFile) map[*ast.Node]bool {
	result := make(map[*ast.Node]bool)
	for _, d := range baseline.errors[file] {
		result[statementOf(file, d.Pos())] = true
	}
	return result
}

// keepErrors moves the errors of the baseline to where they are in the new files. What is not in a statement that stays
// is dropped.
func (r *recheck) keepErrors() bool {
	r.errors = make(map[*ast.SourceFile][]*ast.Diagnostic, len(baseline.errors))
	for file, errors := range baseline.errors {
		for _, d := range errors {
			if d.File() != file || statementOf(file, d.Pos()) == nil {
				return false
			}
		}
		if !r.dropped[int32(r.program.fileIndex(file))] {
			r.errors[file] = errors
		}
	}
	for _, f := range r.files {
		if f.renames && len(r.errors[f.before]) > 0 {
			return false
		}
		var kept []*ast.Diagnostic
		for _, d := range r.errors[f.before] {
			j := slices.Index(f.before.Statements.Nodes, statementOf(f.before, d.Pos()))
			if k := slices.Index(f.pairs, j); k >= 0 {
				moved := d.Clone()
				distance := f.after.Statements.Nodes[k].Pos() - f.before.Statements.Nodes[j].Pos()
				moved.SetLocation(core.NewTextRange(d.Pos()+distance, d.End()+distance))
				kept = append(kept, moved)
			} else if isAboutFile(d) {
				return false
			}
		}
		r.errors[f.before] = kept
	}
	return true
}

// apply puts the new version of a file into the old one.
func (r *recheck) apply(f *changedFile) bool {
	for _, g := range f.grafts {
		for i := range g.old {
			if !ast.Graft(g.old[i], g.now[i]) {
				return false
			}
		}
	}
	if !ast.Splice(f.before, f.after, f.pairs) {
		return false
	}
	pairs := slices.Clone(f.pairs)
	for k := range f.grafts {
		pairs[k] = -1
	}
	r.names.replace(int(f.index), f.before, pairs)
	// Nodes that stay can be at other places in the flow of control.
	r.checker.ForgetAssignments(f.before.AsNode())
	return true
}

// start marks where the change of a file begins to spread.
func (r *recheck) start(f *changedFile) {
	s := r.span
	begin := func(k int, o *origin) { r.origin[s.reach(place{placeStatement, f.index, int32(k)})] = o }
	for k := range f.pairs {
		if g := f.grafts[k]; g != nil {
			if len(g.inferred) > 0 || len(g.asked) > 0 {
				begin(k, &origin{graft: g, twin: f.twins[k]})
			} else {
				r.origin[s.at(place{placeStatement, f.index, int32(k)})] = &origin{graft: g, twin: f.twins[k]}
			}
		} else if f.pairs[k] < 0 {
			begin(k, &origin{twin: f.twins[k], isNew: true})
		} else if f.flowsFrom >= 0 && k >= f.flowsFrom {
			begin(k, &origin{})
		}
	}
	now := r.names.files[f.index]
	for _, statement := range f.gone {
		for _, name := range statement.declares {
			if !slices.ContainsFunc(now.statements, func(other statementNames) bool { return slices.Contains(other.declares, name) }) {
				r.changed(s.name(f.index, name))
			}
		}
		for _, name := range statement.written {
			r.changed(s.name(f.index, name))
		}
		for _, name := range statement.exports {
			if !slices.ContainsFunc(now.statements, func(other statementNames) bool { return slices.Contains(other.exports, name) }) {
				r.changed(place{placeExport, f.index, name})
			}
		}
	}
}

func (r *recheck) changed(p place) { r.origin[r.span.reach(p)] = &origin{} }

// changedModules returns the changed files and those that export everything from them.
func (r *recheck) changedModules() []int32 {
	var modules []int32
	for _, f := range r.files {
		modules = append(modules, f.index)
	}
	for i := 0; i < len(modules); i++ {
		for _, e := range r.names.into[modules[i]] {
			if e.star && !slices.Contains(modules, e.file) {
				modules = append(modules, e.file)
			}
		}
	}
	return modules
}

// startFromErrors adds the statements with errors whose text can depend on more than the names that they mention: an
// error about a name that is missing can say which ones there are.
func (r *recheck) startFromErrors(modules []int32) {
	near := make(map[int32]bool)
	for _, index := range modules {
		near[index] = true
		for _, e := range r.names.into[index] {
			near[e.file] = true
		}
	}
	for file, errors := range r.errors {
		if len(errors) == 0 {
			continue
		}
		index := int32(r.program.fileIndex(file))
		for _, d := range errors {
			if near[index] || slices.ContainsFunc(r.files, func(f *changedFile) bool { return pointsTo(d, f.before) }) {
				at := r.span.reach(place{placeStatement, index, int32(slices.Index(file.Statements.Nodes, statementOf(file, d.Pos())))})
				if r.origin[at] == nil {
					r.origin[at] = &origin{}
				}
			}
		}
	}
}

func pointsTo(d *ast.Diagnostic, file *ast.SourceFile) bool {
	return d.File() == file || slices.ContainsFunc(d.MessageChain(), func(next *ast.Diagnostic) bool { return pointsTo(next, file) }) ||
		slices.ContainsFunc(d.RelatedInformation(), func(next *ast.Diagnostic) bool { return pointsTo(next, file) })
}

// arrival is what a change brings to a place.
type arrival struct {
	names map[string]bool // that a statement mentions
	all   bool            // whether all of the statement can differ
}

// follow goes through the places in order and lets the checker forget what differs. It reports whether that worked.
func (r *recheck) follow() bool {
	s := r.span
	arrivals := make([]*arrival, len(s.places))
	arrive := func(e placeEdge, from place) {
		a := arrivals[e.to]
		if a == nil {
			a = &arrival{names: make(map[string]bool)}
			arrivals[e.to] = a
		}
		if e.flow || from.kind == placeExport {
			a.all = true
		} else if from.kind != placeStatement {
			a.names[s.names[from.item]] = true
		}
	}
	pass := func(at int32, same map[string]bool) {
		from := &s.places[at]
		if same["*"] {
			return
		}
		for _, e := range from.out {
			to := s.places[e.to].place
			if !e.flow && to.kind != placeStatement && r.isSame(from.place, to, same) {
				continue
			}
			arrive(e, from.place)
		}
	}
	for _, group := range s.order() {
		if !slices.ContainsFunc(group, func(at int32) bool { return arrivals[at] != nil || r.origin[at] != nil }) {
			continue
		}
		if len(group) > 1 {
			// These depend on each other, so that no one of them can be compared before the others are known.
			declared := r.declaredIn(group)
			for _, at := range group {
				if !r.forget(at) {
					return false
				}
			}
			if declared != nil && r.checker.StayTogether(declared) {
				continue
			}
			for _, at := range group {
				if !r.passesOn(at) {
					return false
				}
			}
			for _, at := range group {
				pass(at, nil)
			}
			continue
		}
		at := group[0]
		if s.places[at].kind != placeStatement {
			if !r.forget(at) {
				return false
			}
			pass(at, nil)
			continue
		}
		same, ok := r.renew(at, arrivals[at])
		if !ok || !same["*"] && !r.passesOn(at) {
			return false
		}
		pass(at, same)
	}
	return true
}

// maxTogether is the number of statements that depend on each other from which it does not pay to compare them.
const maxTogether = 32

// declaredIn returns what the statements of a group declare, or nil if that cannot be compared with what they declare later.
func (r *recheck) declaredIn(group []int32) []*checker.Declared {
	if len(group) > 4*maxTogether {
		return nil
	}
	var places []place
	twins := make(map[place]*checker.Declared)
	for _, at := range group {
		o := r.origin[at]
		if o != nil && (o.twin == nil && (o.isNew || o.graft != nil) || o.graft != nil && len(o.graft.asked) > 0) {
			return nil
		}
		switch p := r.span.places[at].place; p.kind {
		case placeStatement:
			if r.done[p] {
				return nil
			}
			places = append(places, p)
			if o != nil && o.twin != nil {
				twins[p] = o.twin
			}
		case placeGlobal:
			return nil
		}
	}
	if len(places) > maxTogether {
		return nil
	}
	slices.SortFunc(places, func(a, b place) int { return cmp.Or(cmp.Compare(a.file, b.file), cmp.Compare(a.item, b.item)) })
	var statements []*ast.Node
	for _, p := range places {
		statement := r.program.files[p.file].Statements.Nodes[p.item]
		if !ast.IsFunctionDeclaration(statement) && !ast.IsVariableStatement(statement) {
			return nil
		}
		statements = append(statements, statement)
	}
	declared := r.checker.DeclaredTogether(statements)
	for i, p := range places {
		if twin := twins[p]; twin != nil {
			declared[i] = twin.At(statements[i])
		}
	}
	return declared
}

// passesOn notes where a change of a place goes without an edge. It reports whether that is known.
func (r *recheck) passesOn(at int32) bool {
	p := r.span.places[at].place
	if p.kind != placeStatement {
		return true
	}
	statement := &r.names.files[p.file].statements[p.item]
	if !r.span.joins {
		r.joined = append(r.joined, r.span.joinedBy(statement)...)
	}
	return !statement.unknown
}

// followJoined follows the change once more, from what statements added to other modules. What was compared so far did not
// take that into account, so nothing counts as forgotten. It reports whether that worked.
func (r *recheck) followJoined() bool {
	if len(r.joined) == 0 {
		return true
	}
	r.span = r.names.newSpan()
	r.span.joins = true
	r.origin = make(map[int32]*origin)
	r.done = make(map[place]bool)
	for _, p := range r.joined {
		r.changed(p)
	}
	r.joined = nil
	return r.span.spread() && r.follow()
}

// isSame reports whether others see the same of a statement by a name that it declares or exports.
func (r *recheck) isSame(statement, name place, same map[string]bool) bool {
	if statement.kind != placeStatement {
		return false
	}
	text := r.span.names[name.item]
	if same[text] {
		return true
	}
	if name.kind == placeExport && name.item == r.names.normal {
		// export default function name() {}
		declares := r.names.files[statement.file].statements[statement.item].declares
		return len(declares) == 1 && same[r.span.names[declares[0]]]
	}
	return false
}

// forget drops what the checker knows of a place.
func (r *recheck) forget(at int32) bool {
	p := &r.span.places[at]
	for _, link := range p.links {
		// If this one also changed itself, the checker already found out where it leads, by what was known before.
		delete(r.done, link)
		if !r.forgetStatement(link) {
			return false
		}
	}
	switch p.kind {
	case placeStatement:
		return r.forgetStatement(p.place)
	case placeExport:
		if symbol := r.program.files[p.file].Symbol; symbol != nil {
			r.checker.ForgetSymbol(symbol)
		}
	}
	return true
}

func (r *recheck) forgetStatement(p place) bool {
	if r.done[p] {
		return true
	}
	r.done[p] = true
	file := r.program.files[p.file]
	if r.program.IsSourceFileDefaultLibrary(file.PathKey()) {
		// The checker keeps types of the library for itself.
		return false
	}
	statement := file.Statements.Nodes[p.item]
	if !r.checker.Forget(statement) {
		return false
	}
	r.checker.Reopen(file)
	if r.whole[p.file] == nil {
		r.whole[p.file] = make(map[*ast.Node]bool)
	}
	r.whole[p.file][statement] = true
	if isCallStatement(statement) && !r.names.files[p.file].statements[p.item].flows {
		return !r.checker.DecidesFlow(ast.SkipParentheses(statement.Expression()))
	}
	return true
}

// renew lets the checker find out again what a statement declares. It returns the names that others see the same by, with
// "*" for all.
func (r *recheck) renew(at int32, a *arrival) (map[string]bool, bool) {
	p := r.span.places[at].place
	file := r.program.files[p.file]
	statement := file.Statements.Nodes[p.item]
	if r.done[p] {
		// What it declared before is not known any more.
		return nil, true
	}
	o := r.origin[at]
	if o == nil {
		o = &origin{}
	}
	if (o.graft != nil || r.origin[at] == nil && !r.hasErrors(file, statement)) && (a == nil || !a.all) {
		same, ok := r.renewParts(p, statement, o.graft, a)
		if ok {
			return map[string]bool{"*": true}, true
		}
		if !same {
			return nil, r.forgetStatement(p)
		}
	}
	declared := o.twin
	if o.graft != nil && len(o.graft.asked) > 0 {
		declared = nil
	}
	if declared == nil && o.graft == nil && !o.isNew {
		declared = r.checker.DeclaredTogether([]*ast.Node{statement})[0]
	}
	if !r.forgetStatement(p) {
		return nil, false
	}
	if declared == nil {
		return nil, true
	}
	return declared.SameIn(r.checker, statement), true
}

// renewParts is renew for a statement where the change only matters in some functions. It reports whether others see the
// same as before. If not, comparable says whether nothing was forgotten yet.
func (r *recheck) renewParts(p place, statement *ast.Node, g *functionGraft, a *arrival) (comparable bool, ok bool) {
	var functions []*ast.Node
	var results []*checker.Result
	if g != nil {
		functions = slices.Clone(g.old)
		results = slices.Clone(g.results)
	}
	if a != nil {
		parts := &functionParts{names: a.names, jsx: slices.ContainsFunc(r.names.jsx, func(name string) bool { return a.names[name] })}
		if !parts.find(statement) {
			return g == nil, false
		}
		for _, function := range parts.functions {
			if slices.Contains(functions, function) {
				continue
			}
			if slices.Contains(parts.inferred, function) {
				result := r.checker.ResultOf(function)
				if result == nil {
					return g == nil, false
				}
				results = append(results, result)
			}
			functions = append(functions, function)
		}
	}
	r.checker.Reopen(r.program.files[p.file])
	for _, function := range functions {
		if !r.checker.ForgetBody(function) {
			// Nothing is known about it now, so its statement has to be looked at as a whole, which fails as well.
			return false, false
		}
	}
	for _, result := range results {
		result.Forget(r.checker)
	}
	for _, result := range results {
		if !result.Keeps(r.checker) {
			return false, false
		}
	}
	if g != nil {
		if slices.ContainsFunc(g.asked, r.checker.DecidesFlow) {
			return false, false
		}
	} else {
		for _, result := range results {
			result.Restore()
		}
	}
	r.parts[p.file] = append(r.parts[p.file], functions...)
	return true, true
}

// hasErrors reports whether the baseline has an error in a statement.
func (r *recheck) hasErrors(file *ast.SourceFile, statement *ast.Node) bool {
	return slices.ContainsFunc(r.errors[file], func(d *ast.Diagnostic) bool { return statementOf(file, d.Pos()) == statement })
}

// functionParts finds the functions of a statement outside of which some names are not mentioned.
type functionParts struct {
	names     map[string]bool
	jsx       bool // whether JSX syntax mentions one of the names
	functions []*ast.Node
	inferred  []*ast.Node // those whose results can differ
}

func (f *functionParts) find(node *ast.Node) bool {
	if f.isMention(node) {
		return false
	}
	if isInside(node) && !ast.IsCallExpression(node.Parent) {
		if f.mentionedIn(node) {
			f.functions = append(f.functions, node.Parent)
		}
		return true
	}
	known, inferred := len(f.functions), len(f.inferred)
	if !node.ForEachChild(func(child *ast.Node) bool { return !f.find(child) }) {
		return true
	}
	f.functions, f.inferred = f.functions[:known], f.inferred[:inferred]
	if !ast.IsFunctionLike(node) || node.Body() == nil || !ast.IsBlock(node.Body()) || joinsFlow(node) || !canInfer(node) {
		return false
	}
	if node.ForEachChild(func(child *ast.Node) bool { return child != node.Body() && f.mentionedIn(child) }) {
		return false
	}
	f.functions = append(f.functions, node)
	f.inferred = append(f.inferred, node)
	return true
}

func (f *functionParts) mentionedIn(node *ast.Node) bool {
	return f.isMention(node) || node.ForEachChild(f.mentionedIn)
}

func (f *functionParts) isMention(node *ast.Node) bool {
	return ast.IsIdentifier(node) && f.names[node.Text()] || f.jsx && usesJSX(node)
}

// check checks what was reached, and returns all errors of the program.
func (r *recheck) check() ([]*ast.Diagnostic, bool) {
	var files []int32
	for file := range r.whole {
		files = append(files, file)
	}
	for file := range r.parts {
		if r.whole[file] == nil {
			files = append(files, file)
		}
	}
	for _, f := range r.files {
		if !slices.Contains(files, f.index) {
			files = append(files, f.index)
		}
	}
	files = slices.DeleteFunc(files, func(index int32) bool { return r.dropped[index] })
	// Without what changed code compared, or code with changed types, others that stay the same can meet other results.
	refuse := slices.ContainsFunc(r.files, func(f *changedFile) bool {
		t := warm.touchy[f.before]
		return t != nil && slices.ContainsFunc(t.nodes, func(node *ast.Node) bool { return !f.keeps(node) || r.reaches(node) })
	})
	for _, index := range files {
		file := r.program.files[index]
		if warm.ordered[file] {
			refuse = true
			// The warm checker may observe a shortcut that the initial
			// check did not. Only marked files are safe in the parsed image.
			_, whole := baseline.errors[file]
			warm.full = warm.full || !whole
		}
	}
	if refuse {
		return nil, false
	}
	slices.Sort(files)
	_, expanded := r.checker.TakeAssumptions()
	decided, _ := r.checker.TakeDecided()
	if expanded || r.meetsCircle() || slices.ContainsFunc(r.checker.TakeCompared(), r.disturbs) || slices.ContainsFunc(decided, func(node *ast.Node) bool { return !warm.decided[node] }) {
		// The search for what changed looked at types already, and the checker remembers the answers.
		return nil, false
	}
	r.checker.ForgetLoops()
	declared, declares := r.toDeclare(files)
	if !declares {
		declared = nil
	}
	found, ok := r.checkFiles(files, declared)
	if !ok {
		return nil, false
	}
	if r.isHidden && slices.ContainsFunc(files, func(index int32) bool { return len(found[index]) > 0 }) {
		return nil, false
	}
	var all []*ast.Diagnostic
	for _, index := range files {
		for _, d := range found[index] {
			if checker.DependsOnOrder(d) || inAliasCircle(d) || isAboutFile(d) {
				return nil, false
			}
			if d.Code() == unusedDirective && !r.wasChecked(index, d.Pos()) {
				// What it is for was not looked at.
				continue
			}
			all = append(all, d)
		}
	}
	for file, errors := range r.errors {
		index := int32(r.program.fileIndex(file))
		_, checked := found[index]
		for _, d := range errors {
			if checked && isAboutExports(d) {
				// That was looked at again for the whole file.
				continue
			}
			if checked && isAboutFile(d) {
				return nil, false
			}
			if !r.whole[index][statementOf(file, d.Pos())] {
				all = append(all, d)
			} else if checker.DependsOnOrder(d) || inAliasCircle(d) {
				return nil, false
			}
		}
	}
	if !checkcache.Active().Safe() || slices.ContainsFunc(all, r.tellsOrder) {
		return nil, false
	}
	all = SortAndDeduplicateDiagnostics(all)
	if !r.sameWhereDecided(all) {
		// Only the order of checks decided some of these comparisons. The edit can have changed that order.
		return nil, false
	}
	if len(all) == 0 && (!declares || r.wasStopped) {
		return nil, false
	}
	return all, true
}

// expanded reports whether a comparison met types that expand without end. The checker already knows more pairs of types
// than a new one would at this place, and those decide where such a comparison stops. Where that was so in the kept
// program too, check looks at what came out.
func (r *recheck) expanded() bool {
	_, expanded := r.checker.TakeAssumptions()
	decided, _ := r.checker.TakeDecided()
	return expanded || r.meetsCircle() || slices.ContainsFunc(r.checker.TakeCompared(), r.disturbs) || slices.ContainsFunc(decided, func(node *ast.Node) bool {
		return !warm.decided[node] || !r.reaches(node)
	})
}

// meetsCircle reports whether the checker came back to a type that it was working out. What it takes for that type then
// depends on where it entered the circle, and the search for what changed enters it elsewhere than a check of all files.
func (r *recheck) meetsCircle() bool {
	r.isHidden = r.isHidden || r.checker.HiddenCircles() > r.hidden
	return r.checker.CirclesMet() > r.circles
}

// disturbs reports whether a new comparison in a changed file could decide another one that stays.
func (r *recheck) disturbs(d checker.Compared) bool {
	return slices.ContainsFunc(r.files, func(f *changedFile) bool {
		t := warm.touchy[f.before]
		return t != nil && d.Meets(t.origins) && (d.Node == nil || !r.reaches(d.Node) || ast.GetSourceFileOfNode(d.Node) == f.after)
	})
}

// keeps reports whether a node of the old file is still there.
func (f *changedFile) keeps(node *ast.Node) bool {
	at := slices.Index(f.before.Statements.Nodes, topStatement(node))
	i := slices.Index(f.pairs, at)
	return at >= 0 && i >= 0 && (f.grafts[i] == nil || !isInAny(node, f.grafts[i].old))
}

func isInAny(node *ast.Node, outer []*ast.Node) bool {
	return ast.FindAncestor(node, func(node *ast.Node) bool { return slices.Contains(outer, node) }) != nil
}

// topStatement returns the statement of a file that a node is in, or nil.
func topStatement(node *ast.Node) *ast.Node {
	return ast.FindAncestor(node, func(node *ast.Node) bool { return node.Parent != nil && ast.IsSourceFile(node.Parent) })
}

// sameWhereDecided reports whether the errors are those that the kept program had, in the statements that are checked again
// and where only the order of checks decided the result of a comparison.
func (r *recheck) sameWhereDecided(errors []*ast.Diagnostic) bool {
	statements := make(map[*ast.Node]bool)
	for node := range warm.decided {
		if r.reaches(node) {
			statements[topStatement(node)] = true
		}
	}
	if len(statements) == 0 {
		return true
	}
	elsewhere := func(d *ast.Diagnostic) bool { return !statements[statementOf(d.File(), d.Pos())] }
	var before []*ast.Diagnostic
	for _, known := range r.errors {
		before = append(before, known...)
	}
	return slices.EqualFunc(slices.DeleteFunc(SortAndDeduplicateDiagnostics(before), elsewhere), slices.DeleteFunc(slices.Clone(errors), elsewhere), ast.EqualDiagnostics)
}

// reaches reports whether a node is part of what is to be checked again.
func (r *recheck) reaches(node *ast.Node) bool {
	if node == nil {
		return true
	}
	index := int32(r.program.fileIndex(ast.GetSourceFileOfNode(node)))
	return ast.FindAncestor(node, func(node *ast.Node) bool { return r.whole[index][node] || slices.Contains(r.parts[index], node) }) != nil
}

// checkFiles checks what was reached in some files, and returns the errors of each. It reports whether these are certain. If
// there are none, it also looks for errors in the declarations of the files in declared, and notes whether it found any.
func (r *recheck) checkFiles(files, declared []int32) (map[int32][]*ast.Diagnostic, bool) {
	files = slices.DeleteFunc(slices.Clone(files), func(index int32) bool { return r.program.skipsFile(int(index)) })
	weights := make(map[int32]int, len(files))
	total := 0
	for _, index := range files {
		weights[index] = checkedWeight(r.program.files[index], r.whole[index])
		total += weights[index]
	}
	count := 4
	if r.program.SingleThreaded() {
		count = 1
	} else if checkers := r.program.Options().Checkers; checkers != nil {
		count = min(*checkers, maxCommonWorkers)
	}
	var next uint32
	if count > 1 && total+len(declared)*declaredWeight >= parallelWeight {
		next = host.ShareWords(3)
	}
	declare := func(found map[int32][]*ast.Diagnostic) {
		for _, errors := range found {
			if len(errors) > 0 {
				host.CompareAndSwap(next+8, 0, 1)
			}
		}
		r.takeDeclared(declared, next+4, next+8)
	}
	if next == 0 {
		found := make(map[int32][]*ast.Diagnostic)
		for _, index := range files {
			found[index] = r.checkFile(index)
		}
		others, ok := r.otherErrors(found)
		ok = ok && len(others) == 0 && !r.expanded()
		r.wasStopped = ok && slices.ContainsFunc(declared, func(index int32) bool { return r.program.declares(r.checker, r.program.files[index]) == nil })
		return found, ok
	}

	// Each process has a copy of the checker, and takes the largest file that is left.
	slices.SortStableFunc(files, func(a, b int32) int { return cmp.Compare(weights[b], weights[a]) })
	var children []int
	for range count - 1 {
		handle := host.Fork()
		if handle == 0 {
			found := r.takeFiles(files, next)
			others, ok := r.otherErrors(found)
			e := &ast.Encoder{}
			e.Bool(ok && checkcache.Active().Safe() && !r.expanded())
			e.Bool(r.isHidden)
			e.Int(len(found))
			for index, errors := range found {
				e.Int(int(index))
				e.Diagnostics(errors, r.program.fileIndex)
			}
			e.Diagnostics(others, r.program.fileIndex)
			declare(found)
			host.Send(0, e.String())
			host.Exit(0)
		}
		if handle < 0 {
			break
		}
		children = append(children, handle)
	}
	found := r.takeFiles(files, next)
	others, ok := r.otherErrors(found)
	ok = ok && !r.expanded()
	declare(found)
	for _, child := range children {
		data, received := host.Receive(child)
		if !received {
			return nil, false
		}
		d := ast.NewDecoder(data)
		ok = d.Bool() && ok
		r.isHidden = d.Bool() || r.isHidden
		for range d.Int() {
			index := int32(d.Int())
			found[index] = d.Diagnostics(r.program.files)
		}
		others = append(others, d.Diagnostics(r.program.files)...)
	}
	for _, other := range others {
		if !slices.ContainsFunc(found[int32(r.program.fileIndex(other.File()))], func(d *ast.Diagnostic) bool { return ast.EqualDiagnostics(d, other) }) {
			// The check of the file itself should have found it.
			return nil, false
		}
	}
	r.wasStopped = host.CompareAndSwap(next+8, 0, 0) != 0
	return found, ok && len(found) == len(files)
}

// parallelWeight is the estimate of nodes to check from which it pays to start other processes.
const parallelWeight = 20000

// declaredWeight is about what it takes to look for errors in the declarations of a file, in nodes to check.
const declaredWeight = 400

// takeFiles checks files that no other process has taken. The word at next says how many are taken.
func (r *recheck) takeFiles(files []int32, next uint32) map[int32][]*ast.Diagnostic {
	found := make(map[int32][]*ast.Diagnostic)
	for taken := uint32(0); int(taken) < len(files); {
		if now := host.CompareAndSwap(next, taken, taken+1); now != taken {
			taken = now
			continue
		}
		found[files[taken]] = r.checkFile(files[taken])
		taken++
	}
	return found
}

func (r *recheck) checkFile(index int32) []*ast.Diagnostic {
	file := r.program.files[index]
	var statements []*ast.Node
	for _, statement := range file.Statements.Nodes {
		if r.whole[index][statement] {
			statements = append(statements, statement)
		}
	}
	functions := slices.DeleteFunc(slices.Clone(r.parts[index]), func(function *ast.Node) bool {
		return ast.FindAncestor(function, func(node *ast.Node) bool { return r.whole[index][node] }) != nil
	})
	r.checker.CheckAgain(file, statements, functions)
	return r.program.getSemanticDiagnosticsWithChecker(context.Background(), r.checker, file)
}

// otherErrors returns the errors that this process found in files that it did not check. It reports whether the check of
// one file found none in another one that was checked before.
func (r *recheck) otherErrors(found map[int32][]*ast.Diagnostic) ([]*ast.Diagnostic, bool) {
	var others []*ast.Diagnostic
	for _, d := range r.checker.GetAllErrors() {
		if d.File() == nil {
			return nil, false
		}
		index := r.program.fileIndex(d.File())
		if ast.IsPlainJSFile(d.File(), r.program.Options().CheckJs) && !plainJSErrors.Has(d.Code()) {
			// Nobody looks at this one.
			continue
		}
		if _, checked := found[int32(index)]; !checked && !r.program.skipsFile(index) && !r.dropped[int32(index)] {
			others = append(others, d)
		}
	}
	for index, errors := range found {
		if len(errors) != len(r.program.getSemanticDiagnosticsWithChecker(context.Background(), r.checker, r.program.files[index])) {
			return nil, false
		}
	}
	return others, true
}

const (
	unusedDirective   = 2578
	importHidesGlobal = 2866
	withoutJSXRuntime = 2875
	otherFunctionName = 2389
)

// isAboutFile reports whether an error can come from another statement than the one where it is: it is where the import
// is, where the first JSX syntax of the file is, at the function after an overload, or right behind a statement that is
// not complete.
func isAboutFile(d *ast.Diagnostic) bool {
	switch d.Code() {
	case importHidesGlobal, withoutJSXRuntime, otherFunctionName:
		return true
	}
	statement := statementOf(d.File(), d.Pos())
	return statement != nil && statement.Pos() == d.Pos() && d.Pos() > 0
}

// isAboutExports reports whether an error comes from checkExternalModuleExports.
func isAboutExports(d *ast.Diagnostic) bool { return d.Code() == 2309 || d.Code() == 2323 }

// wasChecked reports whether a place in a file is in something that check looked at.
func (r *recheck) wasChecked(file int32, position int) bool {
	if position >= r.program.files[file].EndOfFileToken.Pos() {
		return true
	}
	return r.whole[file][statementOf(r.program.files[file], position)] ||
		slices.ContainsFunc(r.parts[file], func(function *ast.Node) bool { return function.Pos() <= position && position < function.End() })
}
