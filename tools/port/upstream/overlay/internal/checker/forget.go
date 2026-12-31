package checker

import (
	"slices"

	"github.com/microsoft/TypeScript/tsc/internal/ast"
	"github.com/microsoft/TypeScript/tsc/internal/collections"
	"github.com/microsoft/TypeScript/tsc/internal/core"
	"github.com/microsoft/TypeScript/tsc/internal/goosert/context"
	"github.com/microsoft/TypeScript/tsc/internal/goosert/words"
)

// Forget drops what the checker found out about everything below a node: its nodes and the symbols that they declare.
// What others know of these symbols is only right if they are the same afterwards. See compiler/recheck.go.
// It reports whether that is possible: a member can be merged for good with one that has a computed name.
func (c *Checker) Forget(node *ast.Node) bool {
	c.memos.clearDerived()
	c.condCache = nil
	c.optionalTypes = nil
	if c.nameResolver != nil {
		c.nameResolver.ResetScopeCache()
	}
	c.forgetErrors(node)
	c.forgetDeferred(node)
	return c.forgetBelow(node)
}

// forgetErrors drops the errors below a node that the search for what changed has met. It reports whether there are any.
func (c *Checker) forgetErrors(node *ast.Node) bool {
	file := ast.GetSourceFileOfNode(node)
	isBelow := func(d *ast.Diagnostic) bool { return d.File() == file && d.Pos() >= node.Pos() && d.Pos() < node.End() }
	errors := c.diagnostics.GetDiagnostics()
	if !slices.ContainsFunc(errors, isBelow) {
		return false
	}
	c.diagnostics = ast.DiagnosticsCollection{}
	for _, d := range errors {
		if !isBelow(d) {
			c.diagnostics.Add(d)
		}
	}
	c.nonExistentProperties = collections.Set[NonExistentPropertyKey]{}
	return true
}

// forgetDescribed makes the checker find errors in a statement again, after the description of what it declares met some.
// That asks for types in another way than a check, which can give other errors, but remembers the types that have them.
func (c *Checker) forgetDescribed(statement *ast.Node) {
	c.reportDeferred()
	if c.forgetErrors(statement) {
		c.Forget(statement)
	}
}

// reportDeferred reports the errors that wait for the end of the check of a file, also those that turn up on the way.
func (c *Checker) reportDeferred() {
	for len(c.deferredDiagnosticCallbacks) > 0 {
		callbacks := c.deferredDiagnosticCallbacks
		c.deferredDiagnosticCallbacks = nil
		for _, report := range callbacks {
			report()
		}
	}
}

// forgetDeferred takes what is below a node from the list for the end of the check. An earlier question can have left it
// there, but the end of the check needs what that found out. The check of the node lists it again.
func (c *Checker) forgetDeferred(node *ast.Node) {
	links := c.sourceFileLinks.TryGet(ast.GetSourceFileOfNode(node))
	if links == nil || links.deferredNodes.Size() == 0 {
		return
	}
	var kept collections.OrderedSet[*ast.Node]
	for deferred := range links.deferredNodes.Values() {
		if deferred.Pos() < node.Pos() || deferred.End() > node.End() {
			kept.Add(deferred)
		}
	}
	links.deferredNodes = kept
}

func (c *Checker) forgetBelow(node *ast.Node) bool {
	at := words.Of(node)
	forgetInline(&c.nodeLinks.InlineLinkStore, at)
	forget(&c.signatureLinks.LinkStore, at)
	forgetInline(&c.symbolNodeLinks.InlineLinkStore, at)
	forgetInline(&c.typeNodeLinks.InlineLinkStore, at)
	forget(&c.enumMemberLinks, at)
	c.assertionLinks.Forget(node)
	c.arrayLiteralLinks.Forget(node)
	c.switchStatementLinks.Forget(node)
	c.jsxElementLinks.Forget(node)
	forget(&c.computedNameLinks, at)
	forget(&c.callLinks.LinkStore, at)
	forgetInline(&c.expressionLinks.InlineLinkStore, at)
	c.memos.forget(node)
	if ast.IsFunctionLike(node) {
		delete(c.contextFreeTypes, node)
		delete(c.cachedArgumentsReferenced, node)
	}
	if symbol := node.Symbol(); symbol != nil {
		c.ForgetSymbol(symbol)
	}
	if symbol := node.LocalSymbol(); symbol != nil {
		c.ForgetSymbol(symbol)
	}
	if data := node.LocalsContainerData(); data != nil {
		for _, symbol := range data.Locals.All() {
			c.ForgetSymbol(symbol)
		}
	}
	if ast.IsInJSFile(node) {
		for _, comment := range node.EagerJSDoc(nil) {
			c.forgetBelow(comment)
		}
	}
	// What a statement adds to a module or to the global scope was merged before anything was known, and a change of it
	// reaches all that the whole symbol does: see compiler/names.go.
	augments := ast.IsModuleBlock(node) && (ast.IsExternalModuleAugmentation(node.Parent) || ast.IsGlobalScopeAugmentation(node.Parent))
	return !node.ForEachChild(func(child *ast.Node) bool {
		symbol := child.Symbol()
		return symbol != nil && c.getMergedSymbol(symbol) != symbol && !augments || !c.forgetBelow(child)
	})
}

func forget[K comparable, V any](store *core.LinkStore[K, V], at uint32) {
	if links := store.TryGetAt(at); links != nil {
		var none V
		*links = none
	}
}

func forgetInline[K comparable, V any](store *core.InlineLinkStore[K, V], at uint32) {
	if links := store.TryGetAt(at); links != nil {
		var none V
		*links = none
	}
}

// ForgetSymbol drops what the checker found out about a symbol, and about the one that it is merged into.
func (c *Checker) ForgetSymbol(symbol *ast.Symbol) {
	if merged := c.getMergedSymbol(symbol); merged != symbol {
		c.forgetSymbol(merged)
	}
	c.forgetSymbol(symbol)
}

func (c *Checker) forgetSymbol(symbol *ast.Symbol) {
	if links := c.knownLinksOf(symbol); links != nil {
		*links = ValueSymbolLinks{owner: c}
	}
	if links := c.knownOthersOf(symbol); links != nil {
		*links = otherSymbolLinks{owner: c}
	}
	at := words.Of(symbol) >> 1
	c.lateBoundLinks.Forget(symbol)
	forgetInline(&c.markedAssignmentSymbolLinks.InlineLinkStore, at)
	// A member with a computed name is only added to the members of a class while its own symbol is not known.
	for _, declaration := range symbol.Declarations() {
		c.forgetComputed(getMembersOfDeclaration(declaration))
	}
	if assigned := symbol.Exports().Get(ast.InternalSymbolNameAssignmentDeclaration); assigned != nil {
		c.forgetComputed(assigned.Declarations())
	}
	if symbol.Flags()&ast.SymbolFlagsClass != 0 {
		// The binder makes this symbol without a declaration.
		if prototype := symbol.Exports().Get("prototype"); prototype != nil {
			c.forgetSymbol(prototype)
		}
	}
	if symbol.Flags()&ast.SymbolFlagsEnum != 0 {
		for key := range c.enumLiteralTypes {
			if key.enumSymbol == symbol {
				delete(c.enumLiteralTypes, key)
			}
		}
	}
	delete(c.uniqueESSymbolTypes, symbol)
	delete(c.enumNaNLiteralTypes, symbol)
	delete(c.thisExpandoKinds, symbol)
	delete(c.thisExpandoLocations, symbol)
	delete(c.undefinedProperties, symbol)
	delete(c.moduleImportAttributesTypes, symbol)
	c.constructorOrFunctionChecked.Delete(symbol)
	c.mergedExportsChecked.Delete(symbol)
}

// forgetComputed drops the symbols of the members whose names have to be worked out: [name] = 1 and f[name] = 1.
func (c *Checker) forgetComputed(members []*ast.Node) {
	for _, member := range members {
		if name := ast.GetNameOfDeclaration(member); name != nil && (ast.IsComputedPropertyName(name) || !ast.IsPropertyName(name)) {
			forgetInline(&c.symbolNodeLinks.InlineLinkStore, words.Of(member))
		}
	}
}

// ForgetExports drops which names a module exports.
func (c *Checker) ForgetExports(module *ast.Symbol) {
	if module != nil {
		if links := c.knownOthersOf(module); links != nil {
			links.moduleSymbolLinks = nil
		}
		if merged := c.getMergedSymbol(module); merged != module {
			if links := c.knownOthersOf(merged); links != nil {
				links.moduleSymbolLinks = nil
			}
		}
	}
}

// typeOnlyExportsOf returns the names that a module has from export type *.
func (c *Checker) typeOnlyExportsOf(module *ast.Symbol) map[string]*ast.Node {
	c.getExportsOfModule(module)
	return c.moduleLinksOf(module).typeOnlyExportStarMap
}

// IsMerged reports whether another file adds to what a statement or file declares. The checker then has a copy of the
// symbol with the contents of both.
func (c *Checker) IsMerged(node *ast.Node) bool {
	for _, symbol := range []*ast.Symbol{node.Symbol(), node.LocalSymbol()} {
		if symbol != nil && c.getMergedSymbol(symbol) != symbol {
			return true
		}
	}
	return false
}

func (c *Checker) knownOthersOf(symbol *ast.Symbol) *otherSymbolLinks {
	if symbol.Others != 0 {
		if links := words.At[otherSymbolLinks](symbol.Others); links.owner == c {
			return links
		}
	}
	return c.otherSymbolLinks.TryGet(symbol)
}

// StartAgain prepares a checker that has checked the program for another look at parts of it.
func (c *Checker) StartAgain() {
	c.ctx = context.Background()
	c.memos = newMemos()
	c.condCache = nil
	c.optionalTypes = nil
	c.globalObjectFilter = 0
	c.globalCallableFilter = 0
	c.globalNewableFilter = 0
	if c.nameResolver != nil {
		c.nameResolver.ResetScopeCache()
	}
	c.diagnostics = ast.DiagnosticsCollection{}
	c.nonExistentProperties = collections.Set[NonExistentPropertyKey]{}
	clear(c.instantiationExpressionTypes)
	clear(c.discriminatedContextualTypes)
	clear(c.enumRelation)
	c.ForgetLoops()
	clear(c.flowNodeReachable)
	clear(c.flowNodePostSuper)
	c.lastFlowNode = nil
	c.symbolTableAliasCache = nil
	c.classExpressionNameTables = nil
	c.externalModuleContainers = nil
	c.modulesByImporter = nil
	c.symbolContainerLinks = symbolLinkStore[ContainingSymbolLinks]{}
}

// ForgetLoops drops the types that references were found to have in loops. For a variable without a type of its own, what
// they are stored under does not say what they were made from.
func (c *Checker) ForgetLoops() {
	if len(c.flowLoopCache) > 0 {
		c.flowLoopCache = make(map[FlowLoopKey]*Type)
	}
}

// Declared is what a statement declares, as others see it. Only variables that cannot be assigned to and functions can be
// compared: the other declarations make types of their own.
type Declared struct {
	statement *ast.Node
	values    []declaredValue
	isAll     bool // whether these are all that it declares
	isOld     bool // whether the statement has other code now
}

type declaredValue struct {
	symbol *ast.Symbol
	text   string // what can be seen of it, or "" if that cannot be told
	links  ValueSymbolLinks
}

// DeclaredBefore returns what a statement declares before anything changes.
func (c *Checker) DeclaredBefore(statement *ast.Node) *Declared {
	// An error that is found here is about the old version.
	errors, properties := c.diagnostics, c.nonExistentProperties
	c.diagnostics = ast.DiagnosticsCollection{}
	c.nonExistentProperties = collections.Set[NonExistentPropertyKey]{}
	d := c.DeclaredTogether([]*ast.Node{statement})[0]
	c.diagnostics, c.nonExistentProperties = errors, properties
	return d
}

// DeclaredTogether returns what each of some statements declares, before Forget of any. They can lead to others of which
// the checker does not know yet what they declare now. It keeps the errors in those, because it does not find them again.
func (c *Checker) DeclaredTogether(statements []*ast.Node) []*Declared {
	var result []*Declared
	for _, statement := range statements {
		result = append(result, c.declaredBy(statement, statements))
	}
	c.reportDeferred()
	// What these know of nodes is about the old version. Forget only takes care of the rest.
	if len(c.instantiationExpressionTypes) > 0 {
		c.instantiationExpressionTypes = make(map[InstantiationExpressionKey]*Type)
	}
	if len(c.discriminatedContextualTypes) > 0 {
		c.discriminatedContextualTypes = make(map[DiscriminatedContextualTypeKey]*Type)
	}
	c.ForgetLoops()
	if len(c.flowNodeReachable) > 0 {
		c.flowNodeReachable = make(map[*ast.FlowNode]bool)
	}
	if len(c.flowNodePostSuper) > 0 {
		c.flowNodePostSuper = make(map[*ast.FlowNode]bool)
	}
	c.lastFlowNode = nil
	return result
}

// At returns the same for the version of the statement that replaces it.
func (d *Declared) At(statement *ast.Node) *Declared {
	return &Declared{statement: statement, values: d.values, isAll: d.isAll, isOld: true}
}

// StayTogether reports whether statements that depend on each other declare the same as before, after Forget of them all.
// They become what they were before then. One that leads back to itself without an end is an error, and counts as different.
func (c *Checker) StayTogether(before []*Declared) bool {
	var statements []*ast.Node
	for _, d := range before {
		statements = append(statements, d.statement)
	}
	reports, same := c.reports, true
	for _, d := range before {
		together := statements
		if d.isOld {
			together = []*ast.Node{d.statement} // as DeclaredBefore did
		}
		now := c.declaredBy(d.statement, together)
		if !d.isAll || !now.isAll || c.reports != reports || !slices.EqualFunc(d.values, now.values, func(old, value declaredValue) bool {
			return old.symbol == value.symbol && old.text == value.text && old.text != ""
		}) {
			same = false
			break
		}
	}
	for _, statement := range statements {
		c.forgetDescribed(statement)
	}
	if !same {
		return false
	}
	for _, d := range before {
		if d.isOld {
			continue
		}
		for _, old := range d.values {
			if links := c.knownLinksOf(old.symbol); links != nil {
				*links = old.links
			}
		}
	}
	return true
}

func (c *Checker) declaredBy(statement *ast.Node, together []*ast.Node) *Declared {
	c.ctx = context.Background()
	d := &Declared{statement: statement}
	add := func(declaration *ast.Node) {
		symbol := c.getSymbolOfDeclaration(declaration)
		if symbol == nil {
			return
		}
		value := declaredValue{symbol: symbol, text: c.describeDeclaration(together, declaration)}
		if links := c.knownLinksOf(symbol); links != nil {
			value.links = *links
		}
		d.values = append(d.values, value)
	}
	if ast.IsFunctionDeclaration(statement) {
		add(statement)
		d.isAll = len(d.values) == 1
	} else if ast.IsImportDeclaration(statement) {
		c.addImported(d)
	} else if ast.IsVariableStatement(statement) {
		for _, declaration := range statement.AsVariableStatement().DeclarationList.AsVariableDeclarationList().Declarations.Nodes {
			if ast.IsIdentifier(declaration.Name()) {
				add(declaration)
			}
		}
		d.isAll = len(d.values) == len(statement.AsVariableStatement().DeclarationList.AsVariableDeclarationList().Declarations.Nodes)
	}
	return d
}

// SameIn returns the names of those that look the same in another version of the statement, which can be the statement
// itself after Forget. If it is the statement itself, they become what they were before.
func (d *Declared) SameIn(c *Checker, statement *ast.Node) map[string]bool {
	result := make(map[string]bool)
	now := c.declaredBy(statement, []*ast.Node{statement})
	c.forgetDescribed(statement)
	for _, value := range now.values {
		for _, old := range d.values {
			if old.symbol != value.symbol || old.text != value.text || old.text == "" {
				continue
			}
			result[old.symbol.Name()] = true
			if statement == d.statement && !d.isOld {
				if links := c.knownLinksOf(old.symbol); links != nil {
					*links = old.links
				}
			}
		}
	}
	return result
}

func (c *Checker) describeDeclaration(together []*ast.Node, declaration *ast.Node) string {
	symbol := c.getSymbolOfDeclaration(declaration)
	if len(symbol.Declarations()) != 1 || symbol.Exports().Len() > 0 {
		return ""
	}
	t := c.getTypeOfSymbol(symbol)
	d := &describer{c: c, roots: together}
	d.number(uint32(declaration.Kind))
	d.number(uint32(symbol.Flags()))
	d.number(uint32(ast.GetCombinedModifierFlags(declaration)))
	if ast.IsVariableDeclaration(declaration) {
		if !ast.IsVarConst(declaration) {
			return ""
		}
		if t.flags&TypeFlagsObject == 0 && (declaration.Type() == nil || t.flags&TypeFlagsUnionOrIntersection == 0) && !hidesValue(declaration.Initializer()) {
			// How it is computed can matter: in an enum, or if it says something of another variable.
			return ""
		}
		if declaration.Type() != nil && declaration.Initializer() != nil && t.flags&TypeFlagsUnion != 0 {
			// It starts as a narrower type.
			d.describe(c.getInitialType(declaration), describeDepth)
		}
	}
	d.describe(t, describeDepth)
	if d.failed {
		return ""
	}
	return d.out.String()
}

// hidesValue reports whether nothing looks into the value that a variable starts with, but only at its type.
func hidesValue(value *ast.Node) bool {
	if value == nil {
		return true
	}
	switch ast.SkipParentheses(value).Kind {
	case ast.KindCallExpression, ast.KindNewExpression, ast.KindAwaitExpression, ast.KindAsExpression, ast.KindTaggedTemplateExpression:
		return true
	}
	return false
}

// addImported adds the names of an import. They mean the same if they stand for the same symbols.
func (c *Checker) addImported(d *Declared) {
	add := func(node *ast.Node) {
		symbol := node.Symbol()
		if symbol == nil || symbol.Flags()&ast.SymbolFlagsAlias == 0 {
			return
		}
		target := c.resolveAlias(symbol)
		if target == c.unknownSymbol {
			return
		}
		text := &describer{c: c}
		text.number(words.Of(target))
		if c.getTypeOnlyAliasDeclaration(symbol) != nil {
			text.number(1)
		}
		value := declaredValue{symbol: symbol, text: text.out.String()}
		if links := c.knownLinksOf(symbol); links != nil {
			value.links = *links
		}
		d.values = append(d.values, value)
	}
	clause := d.statement.ImportClause()
	if clause == nil {
		return
	}
	if clause.Name() != nil {
		add(clause)
	}
	if bindings := clause.AsImportClause().NamedBindings; bindings != nil {
		if ast.IsNamespaceImport(bindings) {
			add(bindings)
			return
		}
		for _, element := range bindings.Elements() {
			add(element)
		}
	}
}

// Additions returns the declarations of other files that are merged with what a statement adds to a module.
func (c *Checker) Additions(statement *ast.Node) []*ast.Node {
	var others []*ast.Node
	for _, symbol := range statement.Symbol().Exports().All() {
		if merged := c.getMergedSymbol(symbol); merged != symbol {
			for _, declaration := range merged.Declarations() {
				if ast.GetSourceFileOfNode(declaration) != ast.GetSourceFileOfNode(statement) {
					others = append(others, declaration)
				}
			}
		}
	}
	return others
}
