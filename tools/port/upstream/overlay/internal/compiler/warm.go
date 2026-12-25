package compiler

import (
	"slices"

	"github.com/microsoft/TypeScript/tsc/internal/ast"
	"github.com/microsoft/TypeScript/tsc/internal/binder"
	"github.com/microsoft/TypeScript/tsc/internal/checkcache"
	"github.com/microsoft/TypeScript/tsc/internal/checker"
	"github.com/microsoft/TypeScript/tsc/internal/goosert/context"
	"github.com/microsoft/TypeScript/tsc/internal/goosert/host"
)

// A warm image also has a checker that has checked the whole program. It only answers runs where nothing changed, or
// where all changes are in the bodies of functions, mean nothing outside of them and have no errors. Then it puts the new
// bodies into the old files and checks these functions alone, with all types of the program at hand. Whatever else
// happens, it gives up, and the image without a checker does the work. So it never has to undo anything, and no image is
// made from a warm one.

var warm struct {
	checker *checker.Checker
	circles map[*ast.SourceFile]bool // the files that import themselves, through others or in a way that names do not show
	pretty  bool // whether the output has colors
	output  string
	code    int
}

// IsWarm reports whether this executable has a checker that knows the program.
func IsWarm() bool { return warm.checker != nil }

// Warm checks the program of this process with one checker, and keeps that. It reports whether it found the same errors
// as the run whose output it gets. superseded is asked from time to time whether to stop.
func Warm(output string, code int, pretty bool, superseded func() bool) bool {
	p := baseline.program
	options := p.Options()
	if options.NoUnusedLocals.IsTrue() || options.NoUnusedParameters.IsTrue() {
		// What a body uses then matters outside of it.
		return false
	}
	p.initCheckerPool(nil, func(files []*ast.SourceFile) []int { return make([]int, len(files)) })
	pool := p.compilerCheckerPool
	pool.createCheckers()
	c := pool.checker(0)
	index := func(file *ast.SourceFile) int { return p.fileIndex(file) }
	found, expected := &ast.Encoder{}, &ast.Encoder{}
	for i, file := range p.files {
		if i%64 == 0 && superseded() {
			return false
		}
		found.Diagnostics(p.getSemanticDiagnosticsWithChecker(context.Background(), c, file), index)
		expected.Diagnostics(baseline.errors[file], index)
	}
	if found.String() != expected.String() {
		return false
	}
	warm.checker = c
	warm.circles = p.findCircles()
	warm.output = output
	warm.code = code
	warm.pretty = pretty
	return true
}

// CheckWarm returns the output and exit code of a run in which only the named files are different, if that is certain.
func CheckWarm(changed []string, pretty bool) (output string, code int, ok bool) {
	if pretty != warm.pretty {
		return "", 0, false
	}
	p := baseline.program
	// A call would need a look at the types: see isInside.
	argumentsDecideFlow = true
	var grafts []*fileGraft
	for _, name := range changed {
		g := p.graftFile(name)
		if g == nil {
			return "", 0, false
		}
		grafts = append(grafts, g)
	}
	var results []*checker.Result
	var added []*ast.Node // calls
	for _, g := range grafts {
		for _, function := range g.inferred {
			result := warm.checker.ResultOf(function)
			if result == nil {
				return "", 0, false
			}
			results = append(results, result)
		}
		for _, call := range g.asked {
			if ast.GetSourceFileOfNode(call) == g.after {
				added = append(added, call)
			} else if warm.checker.DecidesFlow(call) {
				return "", 0, false
			}
		}
	}
	for _, g := range grafts {
		if !g.apply() {
			return "", 0, false
		}
	}
	for _, result := range results {
		result.Forget(warm.checker)
	}
	for _, g := range grafts {
		if len(g.old) > 0 && !warm.checker.CheckAgain(g.before, g.old) {
			return "", 0, false
		}
	}
	if !warm.checker.KeepsResults(results) || slices.ContainsFunc(added, warm.checker.DecidesFlow) {
		return "", 0, false
	}
	return warm.output, warm.code, true
}

// fileGraft is the difference between two versions of a file: the functions with other bodies.
type fileGraft struct {
	alike
	old, now []*ast.Node
	inferred []*ast.Node     // those of the old functions whose results the checker must infer again
	asked    []*ast.Node     // calls of both versions that must not decide the flow of control: see alike.calls
	outside  []statementInfo // both versions of the statements that they are in
}

// graftFile returns how to change a file of the program into its new version, or nil if that takes more than new bodies.
// Like reach.go, it goes by names where it would need types.
func (p *Program) graftFile(name string) *fileGraft {
	index := slices.IndexFunc(p.files, func(file *ast.SourceFile) bool { return file.FileName().AsString() == name })
	if index < 0 {
		return nil
	}
	before := p.files[index]
	path := before.PathKey()
	_, isRedirect := p.redirectFilesByPath[path]
	_, isRedirectTarget := p.redirectTargetsMap[path]
	if isRedirect || isRedirectTarget || before.ContentMapper() != "" || before.IsDeclarationFile || ast.IsSourceFileJS(before) || ast.IsJsonSourceFile(before) ||
		!ast.IsExternalModule(before) || len(before.CommentDirectives) > 0 || p.SkipTypeChecking(before, false) {
		return nil
	}
	for file, errors := range baseline.errors {
		// An error can point to a place in another file, which may move.
		if len(errors) > 0 && (file == before || slices.ContainsFunc(errors, func(d *ast.Diagnostic) bool { return pointsTo(d, before) })) {
			return nil
		}
	}
	after := p.Host().GetSourceFile(before.ParseOptions())
	if !p.canReplaceFileInProgram(before, after) || !p.hasSameSyntheticImports(before, after) || !samePragmas(before, after) ||
		len(after.Diagnostics()) > 0 || len(after.CommentDirectives) > 0 {
		return nil
	}
	const fromBodies = ast.NodeFlagsPossiblyContainsDynamicImport | ast.NodeFlagsPossiblyContainsImportMeta
	if before.Flags&fromBodies != after.Flags&fromBodies {
		return nil
	}
	binder.BindSourceFile(after)
	if len(after.BindDiagnostics()) > 0 {
		return nil
	}
	g := &fileGraft{alike: alike{program: p, before: before, after: after}}
	g.calls = &g.asked
	xs, ys := before.Statements.Nodes, after.Statements.Nodes
	if len(xs) != len(ys) {
		return nil
	}
	for i := range xs {
		known := len(g.old)
		if !g.find(xs[i], ys[i], false) {
			return nil
		}
		if len(g.old) > known {
			g.outside = append(g.outside, describe(xs[i], nil), describe(ys[i], nil))
		}
	}
	if len(g.old) > 0 && g.assignsOutside() {
		return nil
	}
	return g
}

func pointsTo(d *ast.Diagnostic, file *ast.SourceFile) bool {
	return d.File() == file || slices.ContainsFunc(d.MessageChain(), func(next *ast.Diagnostic) bool { return pointsTo(next, file) }) ||
		slices.ContainsFunc(d.RelatedInformation(), func(next *ast.Diagnostic) bool { return pointsTo(next, file) })
}

// find looks for functions where two versions of a node differ. It returns false if they also differ elsewhere, or if a
// body can matter outside of its function.
func (g *fileGraft) find(x, y *ast.Node, inFunction bool) bool {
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
			if !g.canInfer(x, y) {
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

// canInfer reports whether the checker can find out if another body gives a function without a written result type the
// same result. The type of the function must not take part in an inference around it. And its body must not mention a name
// that can mean something because of what this function returns: the checker already knows such a name, but a check from
// the start could find a circle.
func (g *fileGraft) canInfer(x, y *ast.Node) bool {
	if x.Type() != nil || warm.circles[g.before] {
		return false
	}
	statement := y
	for !ast.IsSourceFile(statement.Parent) {
		statement = statement.Parent
	}
	names := make(map[string]bool)
	switch parent := y.Parent; {
	case ast.IsFunctionDeclaration(y) && statement == y:
	case ast.IsArrowFunction(y) || ast.IsFunctionExpression(y):
		if !ast.IsVariableDeclaration(parent) || parent.Parent.Parent != statement {
			return false
		}
	case ast.IsMethodDeclaration(y) && parent == statement && ast.IsClassDeclaration(parent):
		for _, member := range parent.Members() {
			if name := member.Name(); name != nil && member.Type() == nil {
				if !ast.IsIdentifier(name) && !ast.IsPrivateIdentifier(name) {
					return false
				}
				names[name.Text()] = true
			}
		}
	default:
		return false
	}
	// Its own name can stay. The checker notices when a function needs its own result.
	own := ""
	if name := y.Name(); name != nil && !ast.IsMethodDeclaration(y) {
		own = name.Text()
	} else if ast.IsVariableDeclaration(y.Parent) && ast.IsIdentifier(y.Parent.Name()) {
		own = y.Parent.Name().Text()
	}
	var others []statementInfo
	for _, other := range g.after.Statements.Nodes {
		s := describe(other, nil)
		if other != statement {
			others = append(others, s)
			continue
		}
		for _, name := range s.declares {
			names[name] = true
		}
	}
	for again := true; again; {
		again = false
		rest := others[:0]
		for _, s := range others {
			if !overlap(s.mentions, names) {
				rest = append(rest, s)
				continue
			}
			again = true
			for _, name := range s.declares {
				if name == own {
					return false
				}
				names[name] = true
			}
		}
		others = rest
	}
	delete(names, own)
	return !mentions(y, names)
}

// findCircles returns the files that import themselves through others. Every file can use what is global, so it counts as
// one that imports those that declare something global.
func (p *Program) findCircles() map[*ast.SourceFile]bool {
	var global []int
	for i, file := range p.files {
		if !ast.IsExternalModule(file) || len(file.ModuleAugmentations) > 0 {
			global = append(global, i)
		}
	}
	// Tarjan's algorithm. The number after the last file stands for all that is global.
	count := len(p.files)
	order, lowest := make([]int, count+1), make([]int, count+1)
	open := make([]bool, count+1)
	var stack []int
	next := 0
	result := make(map[*ast.SourceFile]bool)
	var visit func(at int)
	visit = func(at int) {
		next++
		order[at], lowest[at] = next, next
		open[at] = true
		stack = append(stack, at)
		follow := func(to int) {
			if to == at && at < count {
				result[p.files[at]] = true
			}
			if order[to] == 0 {
				visit(to)
				lowest[at] = min(lowest[at], lowest[to])
			} else if open[to] {
				lowest[at] = min(lowest[at], order[to])
			}
		}
		if at == count {
			for _, to := range global {
				follow(to)
			}
		} else {
			file := p.files[at]
			for _, name := range file.Imports() {
				if imported := p.importedFile(file, name); imported != nil {
					if to := p.fileIndex(imported); to >= 0 {
						follow(to)
					}
				}
			}
			follow(count)
		}
		if lowest[at] != order[at] {
			return
		}
		start := slices.Index(stack, at)
		for _, member := range stack[start:] {
			open[member] = false
			if member < count && len(stack)-start > 1 {
				result[p.files[member]] = true
			}
		}
		stack = stack[:start]
	}
	for i := range p.files {
		if order[i] == 0 {
			visit(i)
		}
	}
	return result
}

// assignsOutside reports whether a changed statement can assign to a variable of the file or add a property to one.
func (g *fileGraft) assignsOutside() bool {
	r := &reach{mutable: make(map[string]bool)}
	declared := make(map[string]bool)
	for _, statement := range g.after.Statements.Nodes {
		if ast.IsVariableStatement(statement) || ast.IsFunctionDeclaration(statement) || ast.IsClassDeclaration(statement) || ast.IsImportDeclaration(statement) {
			s := describe(statement, nil)
			r.addMutable(&s)
			for _, name := range s.declares {
				declared[name] = true
			}
		}
	}
	for i := range g.outside {
		if overlap(g.outside[i].mentions, r.mutable) || overlap(g.outside[i].written, declared) {
			return true
		}
	}
	return false
}

func (g *fileGraft) apply() bool {
	for i := range g.old {
		if !ast.Graft(g.old[i], g.now[i]) {
			return false
		}
	}
	if !g.place(g.before.AsNode(), g.after.AsNode()) {
		return false
	}
	g.before.TakeText(g.after)
	return true
}

// place moves the nodes of the old file to where they are in the new one.
func (g *fileGraft) place(x, y *ast.Node) bool {
	x.Loc = y.Loc
	xs, ys := ast.ChildrenOf(x), ast.ChildrenOf(y)
	if x.Kind != y.Kind || len(xs) != len(ys) {
		return false
	}
	for i := range xs {
		if xs[i] != ys[i] && !g.place(xs[i], ys[i]) {
			return false
		}
	}
	return true
}
