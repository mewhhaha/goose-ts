package checker

import (
	"cmp"
	"slices"

	"github.com/microsoft/TypeScript/tsc/internal/ast"
	"github.com/microsoft/TypeScript/tsc/internal/goosert/host"
)

// A declaration that names something from a module which its file does not import needs all modules that export it, so
// the exports of the whole program are looked at once. All processes with a common checker need that at about the same
// time, so each one takes parts of it. A module's own exports are not listed, because these know their module.
const containerParts = 64

type containerPart struct {
	targets []*ast.Symbol
	modules []*ast.Symbol
}

func (index *externalModuleContainerIndex) add(target *ast.Symbol, container *ast.Symbol) {
	// Modules are indexed one at a time, so a repeat of this container is always the last entry.
	if existing := index.containersByTarget[target]; len(existing) == 0 || existing[len(existing)-1] != container {
		index.containersByTarget[target] = append(existing, container)
	}
}

// with adds a module in the order of the program's files.
func (index *externalModuleContainerIndex) with(containers []*ast.Symbol, module *ast.Symbol) []*ast.Symbol {
	order, isModule := index.moduleOrder[module]
	if !isModule {
		return containers
	}
	at, found := slices.BinarySearchFunc(containers, order, func(container *ast.Symbol, order int) int {
		return cmp.Compare(index.moduleOrder[container], order)
	})
	if found {
		return containers
	}
	return slices.Insert(slices.Clone(containers), at, module)
}

func (c *Checker) getExternalModuleContainers(symbol *ast.Symbol) []*ast.Symbol {
	if c.externalModuleContainers == nil {
		c.buildExternalModuleContainerIndex()
	}
	index := c.externalModuleContainers
	if !index.complete {
		// Re-entered from an alias resolved while building the index; answer this query without it.
		return c.scanExternalModuleContainers(symbol)
	}
	target := c.getResolvedTarget(symbol)
	containers := index.containersByTarget[target]
	if module := c.getParentOfSymbol(target); module != nil {
		if _, isModule := index.moduleOrder[module]; isModule && isIdentifierExportName(target.Name()) &&
			c.getExportsOfSymbol(module).Get(target.Name()) == target && c.isOwnExport(target, target.Name(), module) {
			containers = index.with(containers, module)
		}
	}
	// The parent module contains the symbol even when the symbol is absent from its exports.
	return index.with(containers, c.getParentOfSymbol(symbol))
}

// isOwnExport reports whether an export of a module is found through the symbol itself.
func (c *Checker) isOwnExport(exported *ast.Symbol, name string, module *ast.Symbol) bool {
	return exported.Flags()&ast.SymbolFlagsAlias == 0 && exported.Name() == name && c.getParentOfSymbol(exported) == module &&
		c.getMergedSymbol(exported) == exported
}

func (c *Checker) buildExternalModuleContainerIndex() {
	files := c.program.SourceFiles()
	index := &externalModuleContainerIndex{
		containersByTarget: make(map[*ast.Symbol][]*ast.Symbol),
		moduleOrder:        make(map[*ast.Symbol]int, len(files)),
	}
	c.externalModuleContainers = index
	modules := make([]*ast.Symbol, 0, len(files))
	for _, file := range files {
		if ast.IsExternalModule(file) {
			module := c.getSymbolOfDeclaration(file.AsNode())
			index.moduleOrder[module] = len(index.moduleOrder)
			modules = append(modules, module)
		}
	}
	isShared := InCommon && c.nextContainers != 0
	for part := c.takeContainers(isShared); part < containerParts; part = c.takeContainers(isShared) {
		c.containerParts[part] = c.containersOf(modules, part)
	}
	for part := range containerParts {
		if !isShared {
			index.addAll(c.containersOf(modules, part))
			continue
		}
		found := c.containerParts[part]
		for begin := host.NowNanos(); found == nil; found = c.containerParts[part] {
			if host.NowNanos()-begin > 2_000_000 {
				// Another process may have come to something else on the way.
				found = c.containersOf(modules, part)
				break
			}
		}
		index.addAll(found)
	}
	index.complete = true
}

func (index *externalModuleContainerIndex) addAll(part *containerPart) {
	for i, target := range part.targets {
		index.add(target, part.modules[i])
	}
}

// takeContainers returns the next part that no process has begun, or containerParts.
func (c *Checker) takeContainers(isShared bool) int {
	if !isShared {
		return containerParts
	}
	for next := uint32(0); next < containerParts; {
		now := host.CompareAndSwap(c.nextContainers, next, next+1)
		if now == next {
			return int(next)
		}
		next = now
	}
	return containerParts
}

func (c *Checker) containersOf(modules []*ast.Symbol, number int) *containerPart {
	part := &containerPart{}
	for _, module := range modules[len(modules)*number/containerParts : len(modules)*(number+1)/containerParts] {
		for name, exported := range c.getExportsOfSymbol(module).All() {
			if !c.isOwnExport(exported, name, module) && isIdentifierExportName(name) {
				part.targets = append(part.targets, c.getResolvedTarget(exported))
				part.modules = append(part.modules, module)
			}
		}
		if exportEquals := module.Exports().Get(ast.InternalSymbolNameExportEquals); exportEquals != nil {
			part.targets = append(part.targets, c.getResolvedTarget(exportEquals))
			part.modules = append(part.modules, module)
		}
	}
	return part
}
