package compiler

import (
	"maps"
	"slices"

	"github.com/microsoft/TypeScript/tsc/internal/ast"
	"github.com/microsoft/TypeScript/tsc/internal/module"
)

// A change of the imports of a file is only for the image with a checker if a full load would find the same files. It
// would find them in another order, which matters for files that add to the global scope or to modules.

// importedFiles returns the positions of the files that a file imports, and whether it names others in another way.
func (p *Program) importedFiles(file *ast.SourceFile) (targets []int32, more bool) {
	add := func(target *ast.SourceFile) {
		if target == nil {
			return
		}
		if at := int32(p.fileIndex(target)); !slices.Contains(targets, at) {
			targets = append(targets, at)
		}
	}
	for _, name := range file.Imports() {
		add(p.importedFile(file, name))
	}
	for _, name := range file.ModuleAugmentations {
		if ast.IsStringLiteral(name) {
			add(p.importedFile(file, name))
		}
	}
	for _, name := range []*ast.Node{p.importHelpersImportSpecifiers[file.PathKey()], p.jsxRuntime(file)} {
		if name != nil {
			add(p.importedFile(file, name))
		}
	}
	return targets, len(file.ReferencedFiles)+len(file.TypeReferenceDirectives)+len(file.LibReferenceDirectives) > 0
}

// specifiers returns how a file names each file that it imports.
func (p *Program) specifiers(file *ast.SourceFile) map[*ast.SourceFile][]string {
	result := make(map[*ast.SourceFile][]string)
	for _, name := range file.Imports() {
		if target := p.importedFile(file, name); target != nil && !slices.Contains(result[target], name.Text()) {
			result[target] = append(result[target], name.Text())
		}
	}
	return result
}

// sameSpecifiers reports whether two versions of a file name the modules that both import in the same way. Errors use the
// first name.
func sameSpecifiers(a, b map[*ast.SourceFile][]string) bool {
	for target, names := range a {
		if others, ok := b[target]; ok && !slices.Equal(names, others) {
			return false
		}
	}
	return true
}

func (p *Program) jsxRuntime(file *ast.SourceFile) *ast.Node {
	if found := p.jsxRuntimeImportSpecifiers[file.PathKey()]; found != nil {
		return found.specifier
	}
	return nil
}

// isSameBesidesImports is canReplaceFileInProgram without the imports.
func isSameBesidesImports(a, b *ast.SourceFile) bool {
	return b != nil && a.ParseOptions() == b.ParseOptions() && a.VirtualFileName() == b.VirtualFileName() && a.ScriptKind == b.ScriptKind &&
		ast.IsExternalOrCommonJSModule(a) == ast.IsExternalOrCommonJSModule(b) && a.UsesUriStyleNodeCoreModules == b.UsesUriStyleNodeCoreModules &&
		slices.EqualFunc(a.ModuleAugmentations, b.ModuleAugmentations, equalModuleAugmentationNames) && slices.Equal(a.AmbientModuleNames, b.AmbientModuleNames) &&
		slices.EqualFunc(a.ReferencedFiles, b.ReferencedFiles, equalFileReferences) &&
		slices.EqualFunc(a.TypeReferenceDirectives, b.TypeReferenceDirectives, equalFileReferences) &&
		slices.EqualFunc(a.LibReferenceDirectives, b.LibReferenceDirectives, equalFileReferences) && equalCheckJSDirectives(a.CheckJsDirective, b.CheckJsDirective)
}

// takeImports resolves what a new version of a file imports. It reports whether the program keeps its files.
func (r *recheck) takeImports(index int32, after *ast.SourceFile) bool {
	p := r.program
	if len(p.opts.Config.ProjectReferences()) > 0 {
		return false
	}
	resolutions := maps.Clone(p.resolvedModules[after.PathKey()])
	if resolutions == nil {
		resolutions = make(module.ModeAwareCache[*module.ResolvedModule])
	}
	var resolver *module.DefaultResolver
	for _, name := range after.Imports() {
		if name.Text() == "" || ast.IsSourcePhaseImport(name.Parent) || slices.Contains(after.AmbientModuleNames, name.Text()) {
			return false
		}
		key := module.ModeAwareCacheKey{Name: name.Text(), Mode: p.GetModeForUsageLocation(after, name)}
		if _, ok := resolutions[key]; ok {
			continue
		}
		if resolver == nil {
			resolver = p.newResolver()
		}
		resolved, _, err := resolver.ResolveModuleName(key.Name, after.FileName(), key.Mode, nil)
		if err != nil || resolved == nil || resolved.IsResolved() && p.GetSourceFileForResolvedModule(resolved) == nil {
			return false
		}
		resolutions[key] = resolved
	}
	p.resolvedModules[after.PathKey()] = resolutions

	old := r.names.imports[index]
	now, _ := p.importedFiles(after)
	var differ []int32
	// Targets are unique, in order of first use. Even adding a duplicate import
	// at the top can reverse two existing targets. The walk below only checks
	// additions and removals, so let the loader redo a reordered walk.
	last := -1
	for _, at := range old {
		if i := slices.Index(now, at); i < 0 {
			differ = append(differ, at)
		} else if i < last {
			return false
		} else {
			last = i
		}
	}
	removed := len(differ)
	for _, at := range now {
		if !slices.Contains(old, at) {
			differ = append(differ, at)
		}
	}
	if len(differ) == 0 {
		return true
	}
	if r.hasMoved {
		// The rules below are for one such file.
		return false
	}
	r.hasMoved = true

	// Files are in the order in which a walk through the imports leaves them. Those directly before this one can be there
	// because of it. What comes earlier stays where it is.
	behind := r.names.reachedFrom(index, 0)
	first := index
	for first > 0 && behind[first-1] {
		first--
	}
	r.names.imports[index] = now
	for i, at := range differ {
		if at < first {
			continue
		}
		moved := r.names.reachedFrom(at, first)
		for other := range moved {
			if r.names.isOrdered[other] {
				return false
			}
		}
		if i < removed && !slices.Contains(p.CommandLine().FileNames(), p.files[at].FileName()) {
			// Something else must import it, and not only because of it.
			moved = r.names.reachedFrom(at, 0)
			found := false
			for other, targets := range r.names.imports {
				if !moved[int32(other)] && slices.Contains(targets, at) {
					found = true
					break
				}
			}
			if !found {
				return false
			}
		}
	}
	return true
}

// reachedFrom returns a file and those that it leads to through imports, without what comes before first.
func (x *nameIndex) reachedFrom(index, first int32) map[int32]bool {
	result := map[int32]bool{index: true}
	open := []int32{index}
	for len(open) > 0 {
		at := open[len(open)-1]
		open = open[:len(open)-1]
		for _, next := range x.imports[at] {
			if next >= first && !result[next] {
				result[next] = true
				open = append(open, next)
			}
		}
	}
	return result
}
