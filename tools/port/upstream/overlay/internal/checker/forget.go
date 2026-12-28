package checker

import (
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
	c.forgetDeferred(node)
	return c.forgetBelow(node)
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
	forget(&c.nodeLinks, at)
	forget(&c.signatureLinks.LinkStore, at)
	forget(&c.symbolNodeLinks.LinkStore, at)
	forget(&c.typeNodeLinks.LinkStore, at)
	forget(&c.enumMemberLinks, at)
	forget(&c.assertionLinks, at)
	forget(&c.arrayLiteralLinks, at)
	forget(&c.switchStatementLinks, at)
	forget(&c.jsxElementLinks, at)
	forget(&c.computedNameLinks, at)
	forget(&c.callLinks, at)
	forget(&c.expressionLinks, at)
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
	at := words.Of(symbol)
	forget(&c.deferredSymbolLinks, at)
	forget(&c.moduleSymbolLinks, at)
	forget(&c.lateBoundLinks, at)
	forget(&c.exportTypeLinks, at)
	forget(&c.spreadLinks, at)
	forget(&c.markedAssignmentSymbolLinks, at)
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
			forget(&c.symbolNodeLinks.LinkStore, words.Of(member))
		}
	}
}

// ForgetExports drops which names a module exports.
func (c *Checker) ForgetExports(module *ast.Symbol) {
	if module != nil {
		forget(&c.moduleSymbolLinks, words.Of(module))
		forget(&c.moduleSymbolLinks, words.Of(c.getMergedSymbol(module)))
	}
}

// typeOnlyExportsOf returns the names that a module has from export type *.
func (c *Checker) typeOnlyExportsOf(module *ast.Symbol) map[string]*ast.Node {
	c.getExportsOfModule(module)
	return c.moduleSymbolLinks.Get(module).typeOnlyExportStarMap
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
		return c.othersOf(symbol)
	}
	return c.otherSymbolLinks.TryGet(symbol)
}

// StartAgain prepares a checker that has checked the program for another look at parts of it.
func (c *Checker) StartAgain() {
	c.ctx = context.Background()
	c.memos = newMemos()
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
	c.symbolContainerLinks = core.LinkStore[*ast.Symbol, ContainingSymbolLinks]{}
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
}

type declaredValue struct {
	symbol *ast.Symbol
	text   string // what can be seen of it, or "" if that cannot be told
	links  ValueSymbolLinks
}

// DeclaredBy returns what a statement declares, before Forget.
func (c *Checker) DeclaredBy(statement *ast.Node) *Declared {
	// An error that is found here is about the old version.
	errors, properties := c.diagnostics, c.nonExistentProperties
	c.diagnostics = ast.DiagnosticsCollection{}
	c.nonExistentProperties = collections.Set[NonExistentPropertyKey]{}
	d := c.declaredBy(statement)
	c.diagnostics, c.nonExistentProperties = errors, properties
	// So is what these know of nodes. Forget only takes care of the rest.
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
	return d
}

func (c *Checker) declaredBy(statement *ast.Node) *Declared {
	c.ctx = context.Background()
	d := &Declared{statement: statement}
	add := func(declaration *ast.Node) {
		symbol := c.getSymbolOfDeclaration(declaration)
		if symbol == nil {
			return
		}
		value := declaredValue{symbol: symbol, text: c.describeDeclaration(statement, declaration)}
		if links := c.knownLinksOf(symbol); links != nil {
			value.links = *links
		}
		d.values = append(d.values, value)
	}
	if ast.IsFunctionDeclaration(statement) {
		add(statement)
	} else if ast.IsImportDeclaration(statement) {
		c.addImported(d)
	} else if ast.IsVariableStatement(statement) {
		for _, declaration := range statement.AsVariableStatement().DeclarationList.AsVariableDeclarationList().Declarations.Nodes {
			if ast.IsIdentifier(declaration.Name()) {
				add(declaration)
			}
		}
	}
	return d
}

// SameIn returns the names of those that look the same in another version of the statement, which can be the statement
// itself after Forget. If it is the statement itself, they become what they were before.
func (d *Declared) SameIn(c *Checker, statement *ast.Node) map[string]bool {
	result := make(map[string]bool)
	now := c.declaredBy(statement)
	for _, value := range now.values {
		for _, old := range d.values {
			if old.symbol != value.symbol || old.text != value.text || old.text == "" {
				continue
			}
			result[old.symbol.Name()] = true
			if statement == d.statement {
				if links := c.knownLinksOf(old.symbol); links != nil {
					*links = old.links
				}
			}
		}
	}
	return result
}

func (c *Checker) describeDeclaration(statement *ast.Node, declaration *ast.Node) string {
	symbol := c.getSymbolOfDeclaration(declaration)
	if len(symbol.Declarations()) != 1 || symbol.Exports().Len() > 0 {
		return ""
	}
	t := c.getTypeOfSymbol(symbol)
	d := &describer{c: c, root: statement}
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
