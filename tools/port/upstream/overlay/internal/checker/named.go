package checker

import (
	"github.com/microsoft/TypeScript/tsc/internal/ast"
	"github.com/microsoft/TypeScript/tsc/internal/core"
)

// Named is what the declarations of a file, as a declaration file would have them, take from other files besides types:
// whether something can be named there depends on what another file exports.
type Named struct {
	Nodes     map[*ast.Node]bool // the statements that declare what is named or what leads to it, and files for whole modules
	Specifies bool               // whether an import had to be made up, which depends on where all files are
}

// NoteNamed begins to note that for a file, and returns where. It ends with nil.
func (c *Checker) NoteNamed(begin bool) *Named {
	c.named = nil
	if begin {
		c.named = &Named{Nodes: make(map[*ast.Node]bool)}
	}
	return c.named
}

func (c *Checker) noteNamed(symbols ...*ast.Symbol) {
	if c.named == nil {
		return
	}
	for _, symbol := range symbols {
		if symbol == nil {
			continue
		}
		for _, declaration := range symbol.Declarations() {
			for declaration.Parent != nil && !ast.IsSourceFile(declaration.Parent) {
				declaration = declaration.Parent
			}
			c.named.Nodes[declaration] = true
		}
	}
}

// ForgetNamed drops what the checker remembers about names in declarations.
func (c *Checker) ForgetNamed() {
	c.emitResolverLinks = EmitResolverLinks{}
	c.symbolTableAliasCache = nil
	c.classExpressionNameTables = nil
	c.externalModuleContainers = nil
	c.modulesByImporter = nil
	c.symbolContainerLinks = core.LinkStore[*ast.Symbol, ContainingSymbolLinks]{}
}

// importsOfFile is what the modules that a file imports depend on, for imports that say nothing themselves.
type importsOfFile struct {
	file *ast.SourceFile
	mode core.ResolutionMode
}

// importedModules returns the modules that the imports of a file lead to, as far as they are found.
func (c *Checker) importedModules(file *ast.SourceFile, location *ast.Node) []*ast.Symbol {
	key := importsOfFile{file, c.modeOfImport(location, file)}
	if modules, ok := c.modulesByImporter[key]; ok {
		return modules
	}
	modules := make([]*ast.Symbol, 0, len(file.Imports()))
	for _, specifier := range file.Imports() {
		if ast.NodeIsSynthesized(specifier) {
			// Synthetic names can't be resolved by `resolveExternalModuleName` - they'll cause a debug assert if they error
			continue
		}
		module := c.resolveExternalModuleName(location, specifier, true, c.getImportAttributesTypeForModuleSpecifier(specifier))
		if module != nil {
			modules = append(modules, module)
		}
	}
	if c.modulesByImporter == nil {
		c.modulesByImporter = make(map[importsOfFile][]*ast.Symbol)
	}
	c.modulesByImporter[key] = modules
	return modules
}
