package compiler

import (
	"slices"
	"strings"

	"github.com/microsoft/TypeScript/tsc/internal/ast"
)

// How far a change reaches is worked out from names alone, without types. What a top-level statement of a module means
// depends on the names that it mentions and on the statements before it that can end or narrow the flow of control. So a
// change reaches the statements that mention a name that it can have changed, and from there the names that these
// declare. Files that import such a name go on from there. Too much is found, because a name that is mentioned need not
// matter, and because equal names count as the same.

// statementInfo is what the search needs to know of a top-level statement.
type statementInfo struct {
	node     *ast.Node
	declares []string
	mentions map[string]bool // all names in it
	outside  map[string]bool // the names that can matter to other statements: see isInside
	written  map[string]bool // the names of which it sets a property, which can add one to a function
	flows    bool            // whether later statements can depend on it without mentioning a name of it
}

// reach is how far a change goes in one file.
type reach struct {
	info       []statementInfo
	mutable    map[string]bool // the variables that can be assigned to
	opaque     bool            // whether the file's statements cannot be told apart
	everything bool            // whether all exports can mean something else, and the errors of all statements differ
	global     bool            // whether a declaration in it that adds to another module or the global scope can differ
	whole      bool            // whether the errors of all statements can differ
	names      map[string]bool // names that can mean something else than before
	seeds      map[int]bool    // statements that changed
	only       map[int]bool    // statements to check that change nothing for others
	exports    map[string]bool // exports that can mean something else than before
	check      map[int]bool    // the statements to check, of which all are in the result
	calls      map[int]bool    // those of them that pass nothing on because the change is in a function that they pass to a call
}

// jsxNames are the names that JSX syntax can use without mentioning them.
func (p *Program) jsxNames() []string {
	names := []string{"React", "Fragment", "JSX"}
	for _, name := range []string{p.Options().JsxFactory, p.Options().JsxFragmentFactory, p.Options().ReactNamespace} {
		name, _, _ = strings.Cut(name, ".")
		names = append(names, name)
	}
	return names
}

// argumentsDecideFlow is set once a call was found where a function that is passed to it matters to later statements.
var argumentsDecideFlow bool

// isInside reports whether a part of a statement only matters within it: the body of a function with a written return
// type, or a function that a statement passes to a call and nothing else. For a call that needs a look at the types:
// see Increment.callsDecideFlow.
func isInside(node *ast.Node) bool {
	parent := node.Parent
	switch parent.Kind {
	case ast.KindFunctionDeclaration, ast.KindMethodDeclaration, ast.KindGetAccessor:
		return parent.Type() != nil && parent.Body() == node
	case ast.KindArrowFunction, ast.KindFunctionExpression:
		return parent.Type() != nil && parent.Body() == node && !ast.IsParenthesizedExpression(parent.Parent) &&
			!(ast.IsCallExpression(parent.Parent) && parent.Parent.Expression() == parent)
	case ast.KindCallExpression:
		return !argumentsDecideFlow && ast.IsExpressionStatement(parent.Parent) && ast.IsSourceFile(parent.Parent.Parent) &&
			(ast.IsArrowFunction(node) || ast.IsFunctionExpression(node)) && isDottedName(parent.Expression())
	}
	return false
}

// joinsFlow reports whether a function or block that is part of an expression or a class runs as part of the code around
// it, so that a throw in it ends that code too. This can be true of more than the binder says.
func joinsFlow(node *ast.Node) bool {
	return node.Kind == ast.KindClassStaticBlockDeclaration ||
		ast.GetImmediatelyInvokedFunctionExpression(node) != nil && !ast.HasSyntacticModifier(node, ast.ModifierFlagsAsync)
}

func isDottedName(node *ast.Node) bool {
	for ast.IsPropertyAccessExpression(node) {
		node = node.Expression()
	}
	return ast.IsIdentifier(node)
}

func describe(statement *ast.Node, jsx []string) statementInfo {
	s := statementInfo{node: statement, mentions: make(map[string]bool), outside: make(map[string]bool), written: make(map[string]bool)}
	inside, called := false, false
	add := func(name string) {
		s.mentions[name] = true
		if !inside {
			s.outside[name] = true
		}
	}
	var visit func(node *ast.Node) bool
	visit = func(node *ast.Node) bool {
		switch node.Kind {
		case ast.KindIdentifier:
			add(node.Text())
			return false
		case ast.KindJsxElement, ast.KindJsxSelfClosingElement, ast.KindJsxFragment:
			for _, name := range jsx {
				add(name)
			}
		case ast.KindBinaryExpression:
			target := node.AsBinaryExpression().Left
			for ast.IsAssignmentOperator(node.AsBinaryExpression().OperatorToken.Kind) &&
				(ast.IsPropertyAccessExpression(target) || ast.IsElementAccessExpression(target)) {
				target = target.Expression()
				if ast.IsIdentifier(target) {
					s.written[target.Text()] = true
				}
			}
		}
		wasInside, wasCalled := inside, called
		inside = inside || isInside(node)
		if joinsFlow(node) {
			s.flows = s.flows || !called
		} else if ast.IsFunctionLike(node) {
			called = true
		}
		node.ForEachChild(visit)
		inside, called = wasInside, wasCalled
		return false
	}
	visit(statement)

	declare := func(name *ast.Node) {
		if name != nil {
			s.declares = append(s.declares, name.Text())
		}
	}
	var bind func(name *ast.Node)
	bind = func(name *ast.Node) {
		if name == nil || ast.IsIdentifier(name) {
			declare(name)
			return
		}
		for _, element := range name.Elements() {
			bind(element.Name())
		}
	}
	switch statement.Kind {
	case ast.KindVariableStatement:
		for _, declaration := range statement.AsVariableStatement().DeclarationList.AsVariableDeclarationList().Declarations.Nodes {
			bind(declaration.Name())
		}
	case ast.KindFunctionDeclaration, ast.KindClassDeclaration, ast.KindInterfaceDeclaration, ast.KindTypeAliasDeclaration,
		ast.KindEnumDeclaration, ast.KindModuleDeclaration, ast.KindImportEqualsDeclaration:
		declare(statement.Name())
	case ast.KindImportDeclaration:
		if clause := statement.ImportClause(); clause != nil {
			declare(clause.Name())
			if bindings := clause.AsImportClause().NamedBindings; bindings != nil {
				if ast.IsNamespaceImport(bindings) {
					declare(bindings.Name())
				} else {
					for _, element := range bindings.Elements() {
						declare(element.Name())
					}
				}
			}
		}
	case ast.KindExportDeclaration, ast.KindExportAssignment, ast.KindEmptyStatement:
	case ast.KindExpressionStatement:
		s.flows = true
	default:
		// It can hold any declaration.
		s.flows = true
		for name := range s.mentions {
			s.declares = append(s.declares, name)
		}
	}
	return s
}

// exportsOf adds the exported names of a statement to a set. It returns false if they cannot be told.
func exportsOf(s *statementInfo, names map[string]bool) bool {
	switch s.node.Kind {
	case ast.KindExportAssignment:
		names["default"] = true
		return !s.node.AsExportAssignment().IsExportEquals
	case ast.KindExportDeclaration:
		clause := s.node.AsExportDeclaration().ExportClause
		if clause == nil {
			return false
		}
		if ast.IsNamespaceExport(clause) {
			names[clause.Name().Text()] = true
			return true
		}
		for _, element := range clause.Elements() {
			names[element.Name().Text()] = true
		}
	default:
		if ast.HasSyntacticModifier(s.node, ast.ModifierFlagsDefault) {
			names["default"] = true
		} else if ast.HasSyntacticModifier(s.node, ast.ModifierFlagsExport) {
			for _, name := range s.declares {
				names[name] = true
			}
		}
	}
	return true
}

func newReach(p *Program, file *ast.SourceFile, jsx []string) *reach {
	r := &reach{
		mutable: make(map[string]bool),
		names:   make(map[string]bool),
		seeds:   make(map[int]bool),
		only:    make(map[int]bool),
		exports: make(map[string]bool),
		check:   make(map[int]bool),
		calls:   make(map[int]bool),
	}
	if ast.IsSourceFileJS(file) || ast.IsJsonSourceFile(file) || !ast.IsExternalOrCommonJSModule(file) || slices.ContainsFunc(file.Pragmas, choosesJSX) {
		r.opaque = true
		return r
	}
	for _, name := range file.Imports() {
		if p.importedFile(file, name) == file {
			r.opaque = true
			return r
		}
	}
	for _, statement := range file.Statements.Nodes {
		s := describe(statement, jsx)
		r.info = append(r.info, s)
		r.addMutable(&s)
	}
	return r
}

func augments(statement *ast.Node) bool {
	return ast.IsModuleDeclaration(statement) && (ast.IsStringLiteral(statement.Name()) || ast.IsGlobalScopeAugmentation(statement))
}

// choosesJSX reports whether a pragma decides what JSX syntax in its file means.
func choosesJSX(pragma ast.Pragma) bool { return strings.HasPrefix(pragma.Name, "jsx") }

// samePragmas reports whether comments give two versions of a file the same settings.
func samePragmas(before, after *ast.SourceFile) bool {
	return equalCheckJSDirectives(before.CheckJsDirective, after.CheckJsDirective) && slices.EqualFunc(before.Pragmas, after.Pragmas, func(a, b ast.Pragma) bool {
		return before.Text()[a.Pos():a.End()] == after.Text()[b.Pos():b.End()]
	})
}

func (r *reach) addMutable(s *statementInfo) {
	if ast.IsVariableStatement(s.node) && !ast.IsVarConstLike(s.node.AsVariableStatement().DeclarationList) {
		for _, name := range s.declares {
			r.mutable[name] = true
		}
	}
}

func (p *Program) importedFile(file *ast.SourceFile, name *ast.Node) *ast.SourceFile {
	resolved := p.GetResolvedModuleFromModuleSpecifier(file, name)
	if resolved == nil || !resolved.IsResolved() {
		return nil
	}
	return p.GetSourceFileForResolvedModule(resolved)
}

// compare starts from the difference between two versions of a file.
func (r *reach) compare(p *Program, before, after *ast.SourceFile, jsx []string) {
	if r.everything {
		return
	}
	old, now := before.Statements.Nodes, after.Statements.Nodes
	compared := alike{p, before, after}
	start, oldEnd, end := compared.difference(old, now)
	if start > 0 && ast.IsFunctionDeclaration(now[start-1]) && now[start-1].Body() == nil {
		// Its implementation must follow.
		r.only[start-1] = true
	}
	var gone []statementInfo
	for i := start; i < oldEnd; i++ {
		s := describe(old[i], jsx)
		r.addMutable(&s)
		gone = append(gone, s)
	}
	paired := oldEnd == end
	for i := start; i < end; i++ {
		if paired && compared.nodes(old[i], now[i]) {
			r.only[i] = true
			r.assigns(&r.info[i])
			r.assigns(&gone[i-start])
		} else {
			r.seeds[i] = true
		}
	}
	for i := range gone {
		if paired && r.only[start+i] && !r.seeds[start+i] {
			continue
		}
		r.global = r.global || augments(gone[i].node)
		r.assigns(&gone[i])
		for _, name := range gone[i].declares {
			r.names[name] = true
		}
		if !exportsOf(&gone[i], r.exports) {
			r.everything = true
		}
		if gone[i].flows {
			for j := start; j < len(now); j++ {
				r.seeds[j] = true
			}
		}
	}
}

// assigns adds the variables that a statement can assign to, itself or in a property.
func (r *reach) assigns(s *statementInfo) {
	for name := range s.mentions {
		if r.mutable[name] {
			r.names[name] = true
		}
	}
	for name := range s.written {
		r.names[name] = true
	}
}

func overlap(a, b map[string]bool) bool {
	if len(b) < len(a) {
		a, b = b, a
	}
	for name := range a {
		if b[name] {
			return true
		}
	}
	return false
}

// spread finds all statements and exports that the change reaches within the file.
func (r *reach) spread(file *ast.SourceFile) {
	if r.everything {
		return
	}
	passed := make(map[int]bool)
	for again := true; again; {
		again = false
		later := false
		for i := range r.info {
			s := &r.info[i]
			if later {
				r.seeds[i] = true
			}
			if passed[i] {
				later = later || s.flows
				continue
			}
			if r.seeds[i] || r.only[i] || overlap(s.mentions, r.names) {
				r.check[i] = true
			}
			if s.node.Kind == ast.KindImportDeclaration || s.node.Kind == ast.KindExportDeclaration {
				if !r.seeds[i] {
					continue
				}
			} else if !r.seeds[i] && !overlap(s.outside, r.names) {
				if r.check[i] && ast.IsExpressionStatement(s.node) && ast.IsCallExpression(s.node.Expression()) {
					r.calls[i] = true
				}
				continue
			}
			passed[i] = true
			delete(r.calls, i)
			r.global = r.global || augments(s.node)
			again = true
			for _, name := range s.declares {
				r.names[name] = true
			}
			r.assigns(s)
			if !exportsOf(s, r.exports) {
				r.everything = true
				return
			}
			later = later || s.flows
		}
	}
	for i := range r.info {
		if node := r.info[i].node; ast.IsExportDeclaration(node) && node.AsExportDeclaration().ModuleSpecifier == nil {
			for _, element := range node.AsExportDeclaration().ExportClause.Elements() {
				if r.names[element.PropertyNameOrName().Text()] {
					r.exports[element.Name().Text()] = true
				}
			}
		}
		if ast.IsExportAssignment(r.info[i].node) && r.info[i].node.AsExportAssignment().IsExportEquals && len(r.names)+len(r.exports) > 0 {
			r.everything = true
		}
	}
	if file.IsDeclarationFile && len(r.names) > 0 {
		// Its statements are exports without saying so.
		r.everything = true
	}
}

// forget leaves only what to check. The change is known to mean nothing to other files.
func (r *reach) forget() {
	r.whole = r.whole || r.everything
	r.everything = false
	r.global = false
	for i := range r.check {
		r.only[i] = true
	}
	clear(r.seeds)
	clear(r.names)
	clear(r.exports)
}

// passesOn reports whether other files can see the change.
func (r *reach) passesOn() bool { return r.everything || len(r.exports) > 0 }

// size grows with each thing found.
func (r *reach) size() int { return len(r.names) + len(r.exports) + len(r.seeds) + len(r.only) }

// enter continues a change of an imported file. It reports whether it found anything new.
func (r *reach) enter(p *Program, file, target *ast.SourceFile, from *reach) bool {
	if r.everything {
		return false
	}
	if r.opaque {
		r.everything = true
		return true
	}
	before := r.size()
	has := func(name string) bool {
		// The default export of a CommonJS module can be the module.
		return from.everything || name == "default" || name == "module.exports" || from.exports[name]
	}
	found := false
	for _, name := range file.Imports() {
		if p.importedFile(file, name) != target {
			continue
		}
		found = true
		statement := ast.FindAncestor(name, func(node *ast.Node) bool { return node.Parent != nil && ast.IsSourceFile(node.Parent) })
		index := -1
		for i := range r.info {
			if r.info[i].node == statement {
				index = i
			}
		}
		if index < 0 {
			r.everything = true
			return true
		}
		switch name.Parent.Kind {
		case ast.KindImportDeclaration:
			clause := name.Parent.ImportClause()
			if clause == nil {
				continue
			}
			if clause.Name() != nil {
				r.names[clause.Name().Text()] = true
			}
			if bindings := clause.AsImportClause().NamedBindings; bindings != nil {
				if ast.IsNamespaceImport(bindings) {
					r.names[bindings.Name().Text()] = true
				} else {
					for _, element := range bindings.Elements() {
						if has(element.PropertyNameOrName().Text()) {
							r.names[element.Name().Text()] = true
						}
					}
				}
			}
		case ast.KindExportDeclaration:
			clause := name.Parent.AsExportDeclaration().ExportClause
			r.only[index] = true
			if clause == nil {
				if from.everything {
					r.everything = true
					return true
				}
				for exported := range from.exports {
					r.exports[exported] = true
				}
			} else if ast.IsNamespaceExport(clause) {
				r.exports[clause.Name().Text()] = true
			} else {
				for _, element := range clause.Elements() {
					if has(element.PropertyNameOrName().Text()) {
						r.exports[element.Name().Text()] = true
					}
				}
			}
		default:
			r.seeds[index] = true
		}
	}
	for i := range r.info {
		if node := r.info[i].node; ast.IsModuleDeclaration(node) && ast.IsStringLiteral(node.Name()) && p.importedFile(file, node.Name()) == target {
			// It sees the names of that module without an import.
			found = true
			r.only[i] = true
			if from.everything || overlap(r.info[i].mentions, from.names) || overlap(r.info[i].mentions, from.exports) {
				r.seeds[i] = true
			}
		}
	}
	if !found {
		r.everything = true
	}
	return r.everything || r.size() != before
}

// weight estimates the work to check what was reached.
func (r *reach) weight(p *Program, file *ast.SourceFile) int {
	if p.SkipTypeChecking(file, false) {
		return 0
	}
	return checkedWeight(file, r.statements(p, file))
}

// statements returns the statements to check, or nil if that must be the whole file.
func (r *reach) statements(p *Program, file *ast.SourceFile) map[*ast.Node]bool {
	options := p.Options()
	if r.opaque || r.everything || r.whole || file.IsDeclarationFile || len(file.CommentDirectives) > 0 || len(file.Pragmas) > 0 || file.CheckJsDirective != nil ||
		len(file.Diagnostics()) > 0 || len(file.BindDiagnostics()) > 0 || options.NoUnusedLocals.IsTrue() || options.NoUnusedParameters.IsTrue() {
		return nil
	}
	result := make(map[*ast.Node]bool, len(r.check))
	for i := range r.check {
		result[r.info[i].node] = true
	}
	return result
}

// dependsOnOrder reports whether an error can depend on what else was checked: which of the declarations in a circle
// is met first, or how much work was done before.
func dependsOnOrder(d *ast.Diagnostic) bool {
	switch d.Code() {
	case 2310, 2313, 2321, 2372, 2448, 2449, 2450, 2454, 2456, 2502, 2506, 2577, 2589, 2590, 2615, 2716, 2719, 2799, 2800, 2859,
		7022, 7023, 7024, 7056, 9010, 9011:
		return true
	}
	return false
}

// inAliasCircle reports whether an error is about an import that leads back to itself.
func inAliasCircle(d *ast.Diagnostic) bool { return d.Code() == 2303 }
