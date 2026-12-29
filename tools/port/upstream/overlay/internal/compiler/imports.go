package compiler

import (
	"maps"
	"slices"
	"strings"

	"github.com/microsoft/TypeScript/tsc/internal/ast"
	"github.com/microsoft/TypeScript/tsc/internal/binder"
	"github.com/microsoft/TypeScript/tsc/internal/goosert/context"
	"github.com/microsoft/TypeScript/tsc/internal/module"
	"github.com/microsoft/TypeScript/tsc/internal/packagejson"
	"github.com/microsoft/TypeScript/tsc/internal/tspath"
)

// A change of the imports of a file, and a file that comes or goes, change which files a program has and their order. A
// full load leaves files in the order of a walk through their imports. The image with a checker makes the same walk over
// the files that it knows and those that are new to it. It refuses the change if files that add to the global scope or to
// modules come in another order, since that matters for others.

// leadsTo returns the positions of the files that the loader reaches from a file, in its order. A path that stands for a
// file of another copy of the package gives the complement of that one's position.
func (p *Program) leadsTo(file *ast.SourceFile) []int32 {
	var result []int32
	add := func(name tspath.RootedFilePath, path tspath.PathKey) {
		target := p.getSourceFileWithRedirect(name, path)
		if target == nil {
			return
		}
		at := int32(p.fileIndex(target))
		if _, isRedirect := p.redirectFilesByPath[path]; isRedirect {
			at = ^at
		}
		if !slices.Contains(result, at) {
			result = append(result, at)
		}
	}
	directory := file.FileName().Directory()
	for _, reference := range file.ReferencedFiles {
		name := tspath.ToRootedFilePath(reference.FileName, directory)
		add(name, p.PathKeyForFileName(name))
	}
	options := p.projectReferenceFileMapper.getCompilerOptionsForFile(file)
	for _, reference := range file.TypeReferenceDirectives {
		mode := getModeForTypeReferenceDirectiveInFile(reference, file, p.sourceFileMetaDatas[file.PathKey()], options)
		if resolved := p.typeResolutionsInFile[file.PathKey()][module.ModeAwareCacheKey{Name: reference.FileName, Mode: mode}]; resolved != nil && resolved.IsResolved() {
			add(resolved.ResolvedFileName, resolved.ResolvedPath)
		}
	}
	for _, name := range []*ast.Node{p.importHelpersImportSpecifiers[file.PathKey()], p.jsxRuntime(file)} {
		if name != nil {
			if resolved := p.GetResolvedModuleFromModuleSpecifier(file, name); p.loads(file, resolved) {
				add(resolved.ResolvedFileName, resolved.ResolvedPath)
			}
		}
	}
	for _, name := range file.Imports() {
		if !ast.IsInJSFile(name) && name.Flags&ast.NodeFlagsJSDoc != 0 {
			continue
		}
		if resolved := p.GetResolvedModuleFromModuleSpecifier(file, name); p.loads(file, resolved) {
			add(resolved.ResolvedFileName, resolved.ResolvedPath)
		}
	}
	return result
}

// leadsIntoLibrary reports whether a file names a source file of a package by its path, while others only import it from the
// package. It would belong to the project then, so it would have to be listed, and its declarations would matter. What a
// source file of a package names by its path is a part of that package either way.
func (p *Program) leadsIntoLibrary(file *ast.SourceFile) bool {
	if p.IsSourceFileFromExternalLibrary(file) {
		return false
	}
	directory := file.FileName().Directory()
	for _, reference := range file.ReferencedFiles {
		target := p.GetSourceFile(tspath.ToRootedFilePath(reference.FileName, directory))
		if target != nil && !target.IsDeclarationFile && p.IsSourceFileFromExternalLibrary(target) {
			return true
		}
	}
	for _, name := range file.Imports() {
		if resolved := p.GetResolvedModuleFromModuleSpecifier(file, name); p.loads(file, resolved) && !resolved.IsExternalLibraryImport {
			target := p.getSourceFileWithRedirect(resolved.ResolvedFileName, resolved.ResolvedPath)
			if target != nil && !target.IsDeclarationFile && p.IsSourceFileFromExternalLibrary(target) {
				return true
			}
		}
	}
	return false
}

// loads reports whether an import that leads somewhere makes the loader add that file.
func (p *Program) loads(file *ast.SourceFile, resolved *module.ResolvedModule) bool {
	return resolved != nil && resolved.IsResolved() &&
		module.GetResolutionDiagnostic(p.projectReferenceFileMapper.getCompilerOptionsForFile(file), resolved, file) == nil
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

// takeImports finds out where the imports of a new or changed file lead, and loads what the program does not have yet. It
// reports whether that is possible.
func (r *recheck) takeImports(file *ast.SourceFile) bool {
	p := r.program
	resolutions := maps.Clone(p.resolvedModules[file.PathKey()])
	if resolutions == nil {
		resolutions = make(module.ModeAwareCache[*module.ResolvedModule])
	}
	names := file.Imports()
	if name := p.jsxRuntime(file); name != nil {
		names = append([]*ast.Node{name}, names...)
	}
	for _, name := range names {
		if name.Text() == "" || ast.IsSourcePhaseImport(name.Parent) || slices.Contains(file.AmbientModuleNames, name.Text()) {
			return false
		}
		key := module.ModeAwareCacheKey{Name: name.Text(), Mode: p.GetModeForUsageLocation(file, name)}
		if _, ok := resolutions[key]; ok {
			continue
		}
		if r.resolver == nil {
			r.resolver = p.newResolver()
		}
		resolved, _, err := r.resolver.ResolveModuleName(key.Name, file.FileName(), key.Mode, nil)
		if err != nil || resolved == nil {
			return false
		}
		if resolved.IsResolved() {
			target := p.GetSourceFileForResolvedModule(resolved)
			if target == nil {
				target = r.addFile(resolved.ResolvedFileName, resolved.ResolvedPath, &resolved.PackageId, resolved.IsExternalLibraryImport || p.IsSourceFileFromExternalLibrary(file))
			}
			if target == nil {
				return false
			}
		}
		resolutions[key] = resolved
	}
	p.resolvedModules[file.PathKey()] = resolutions
	return true
}

// takePackages looks at the package.json files among changed files, and returns the others. It reports whether every name
// of a module leads to the same file as before.
func (r *recheck) takePackages(changed []string) (others []string, ok bool) {
	p := r.program
	var packages []string // by name
	for _, name := range changed {
		if !strings.HasSuffix(name, "/package.json") {
			others = append(others, name)
			continue
		}
		file := tspath.RootedFilePathFromAbsolute(name)
		before := p.GetPackageJsonInfo(file)
		text, found := p.Host().FS().ReadFile(file)
		if !before.Exists() || !found || p.filesByPath[p.PathKeyForFileName(file)] != nil {
			return nil, false
		}
		after, err := packagejson.Parse([]byte(text))
		title, known := after.Name.GetValue()
		if err != nil || !known || !samePackage(&before.Contents.Fields, &after) || strings.HasPrefix(title, "@types/") ||
			strings.Contains(name, "/node_modules/") && !strings.HasSuffix(name, "/node_modules/"+title+"/package.json") {
			return nil, false
		}
		if !slices.Contains(packages, title) {
			packages = append(packages, title)
		}
	}
	if len(packages) == 0 {
		return others, true
	}
	r.isLed, r.hasPackages = true, true
	if r.names.leads == nil || len(p.opts.Config.ContentMapperExtensions()) > 0 {
		return nil, false
	}
	isFrom := func(name string) bool {
		return slices.ContainsFunc(packages, func(title string) bool {
			return strings.HasPrefix(name, title) && (len(name) == len(title) || name[len(title)] == '/')
		})
	}
	// What the old resolver knows of packages is out of date.
	host := &compilerResolutionHost{host: p.hosts.Host, baseDirectory: p.BaseDirectory()}
	resolver := module.NewResolver(module.ResolverOptions{Host: p.projectReferenceFileMapper.resolutionHost(host), CompilerOptions: p.Options(),
		TypingsLocation: p.opts.TypingsLocation, ProjectName: p.opts.ProjectName, ContentMappers: &module.ContentMapperResolution{}})
	p.resolutionData = resolver.GetResolutionData()
	type question struct {
		directory tspath.RootedDirectoryPath
		key       module.ModeAwareCacheKey
	}
	asked := make(map[question]bool)
	for _, file := range p.files {
		for key := range p.typeResolutionsInFile[file.PathKey()] {
			if isFrom(key.Name) {
				return nil, false
			}
		}
		for key, known := range p.resolvedModules[file.PathKey()] {
			q := question{file.FileName().Directory(), key}
			if !isFrom(key.Name) || asked[q] {
				continue
			}
			asked[q] = true
			resolved, _, err := resolver.ResolveModuleName(key.Name, file.FileName(), key.Mode, nil)
			if err != nil || resolved == nil || resolved.ResolvedFileName != known.ResolvedFileName || resolved.PackageId != known.PackageId ||
				len(resolved.ResolutionDiagnostics)+len(known.ResolutionDiagnostics) > 0 {
				return nil, false
			}
		}
	}
	return others, true
}

// samePackage reports whether two versions of a package.json file only differ in what cannot matter, or in exports, for
// which takePackages looks at each name.
func samePackage(a, b *packagejson.Fields) bool {
	same := func(x, y *packagejson.Expected[string]) bool {
		s, known := x.GetValue()
		t, found := y.GetValue()
		return known == found && s == t
	}
	peers, _ := a.PeerDependencies.GetValue()
	others, _ := b.PeerDependencies.GetValue()
	return same(&a.Name, &b.Name) && same(&a.Version, &b.Version) && same(&a.Type, &b.Type) && same(&a.Main, &b.Main) &&
		same(&a.Types, &b.Types) && same(&a.Typings, &b.Typings) && maps.Equal(peers, others) &&
		a.Imports.Type == packagejson.JSONValueTypeNotPresent && b.Imports.Type == packagejson.JSONValueTypeNotPresent &&
		a.TypesVersions.Type == packagejson.JSONValueTypeNotPresent && b.TypesVersions.Type == packagejson.JSONValueTypeNotPresent
}

// addFile loads a file that the program does not have yet, and what that imports. It returns nil if the file does more
// than to declare a module of its own. isLibrary says whether the file belongs to a package: see leadsIntoLibrary.
func (r *recheck) addFile(name tspath.RootedFilePath, path tspath.PathKey, packageId *module.PackageId, isLibrary bool) *ast.SourceFile {
	p := r.program
	if len(p.opts.Config.ContentMapperExtensions()) > 0 || !name.ExtensionIsOneOf(typescriptExtensions) {
		return nil
	}
	for other := range p.filesByPath {
		if other.CaseInsensitiveKey() == path.CaseInsensitiveKey() {
			// There would be an error about that.
			return nil
		}
	}
	if packageId != nil && packageId.Name != "" {
		// Another copy of the package can stand for this one.
		for _, resolutions := range p.resolvedModules {
			for _, resolved := range resolutions {
				if resolved.PackageId == *packageId && resolved.ResolvedPath != path {
					return nil
				}
			}
		}
	}
	if r.loader == nil {
		host := &compilerResolutionHost{host: p.hosts.Host, baseDirectory: p.BaseDirectory()}
		r.loader = &fileLoader{opts: p.opts, host: p.Host(), resolver: p.newResolver(), caseSensitivity: p.caseSensitivity,
			projectReferences: &projectReferenceFileMapperBuilder{p.projectReferenceFileMapper, p.projectReferenceFileMapper.resolutionHost(host)}}
	}
	t := &parseTask{normalizedFilePath: name, path: path, parseTaskResult: &parseTaskResult{}}
	t.loadMetaData(r.loader)
	file := r.loader.parseSourceFile(context.Background(), t)
	if file == nil || !ast.IsExternalModule(file) || file.VirtualFileName() != "" || augmentsModules(file) || slices.ContainsFunc(file.Pragmas, choosesJSX) ||
		len(file.ReferencedFiles)+len(file.TypeReferenceDirectives)+len(file.LibReferenceDirectives) > 0 {
		return nil
	}
	binder.BindSourceFile(file)
	if addsGlobals(file.GlobalExports) {
		return nil
	}
	index := int32(len(p.files))
	p.fileIndex(p.files[0])
	p.fileIndices[file] = int(index)
	p.files = append(p.files, file)
	p.filesByPath[path] = file
	p.sourceFileMetaDatas[path] = t.metadata
	if runtime := p.jsxRuntimeImportSpecifier(file); runtime != "" {
		if p.jsxRuntimeImportSpecifiers == nil {
			p.jsxRuntimeImportSpecifiers = make(map[tspath.PathKey]*jsxRuntimeImportSpecifier)
		}
		var factory ast.NodeFactory
		p.jsxRuntimeImportSpecifiers[path] = &jsxRuntimeImportSpecifier{moduleReference: runtime, specifier: newSyntheticImport(&factory, runtime, file)}
	}
	r.names.files = append(r.names.files, &fileNames{})
	r.names.into = append(r.names.into, nil)
	r.names.leads = append(r.names.leads, nil)
	r.names.isOrdered = append(r.names.isOrdered, false)
	r.added = append(r.added, index)
	if isLibrary {
		p.addToNodeModules(path)
	}
	if !r.takeImports(file) {
		return nil
	}
	return file
}

var typescriptExtensions = []string{tspath.ExtensionTs, tspath.ExtensionTsx, tspath.ExtensionMts, tspath.ExtensionCts}

// walk returns the files that the loader reaches from the project's own files, in the order in which it leaves them, and
// then those that it only reaches in other ways. It reports whether that is certain.
func (x *nameIndex) walk(roots []int32) (order []int32, own int, ok bool) {
	seen := make([]bool, len(x.leads))
	ok = true
	var visit func(at int32)
	visit = func(at int32) {
		if at < 0 {
			// Otherwise, this copy of the package would be the one that counts.
			ok = ok && seen[^at]
			return
		}
		if seen[at] || x.isLibrary(at) {
			return
		}
		seen[at] = true
		for _, next := range x.leads[at] {
			visit(next)
		}
		order = append(order, at)
	}
	for _, root := range roots {
		visit(root)
	}
	own = len(order)
	for _, at := range x.rest {
		visit(at)
	}
	return order, own, ok
}

func (x *nameIndex) isLibrary(at int32) bool {
	return x.program.libFiles[x.program.files[at].PathKey()] != nil
}

// roots returns the positions of files by their names, or nil if the program does not have one of them.
func (p *Program) roots(names []tspath.RootedFilePath) []int32 {
	result := make([]int32, 0, len(names))
	for _, name := range names {
		path := p.PathKeyForFileName(name)
		file := p.filesByPath[path]
		if file == nil || file.PathKey() != path {
			return nil
		}
		result = append(result, int32(p.fileIndex(file)))
	}
	return result
}

// prepareWalk checks that a walk finds the files of the program in the order in which they are.
func (x *nameIndex) prepareWalk() {
	p := x.program
	if len(p.opts.Config.ProjectReferences()) > 0 || p.moduleResolutionError != nil {
		return
	}
	x.leads = make([][]int32, len(p.files))
	var files []int32
	for i, file := range p.files {
		if !x.isLibrary(int32(i)) {
			files = append(files, int32(i))
			x.leads[i] = p.leadsTo(file)
		}
	}
	x.roots = p.roots(p.CommandLine().FileNames())
	order, own, ok := x.walk(x.roots)
	if x.roots == nil || !ok || own > len(files) || !slices.Equal(order, files[:own]) {
		x.leads = nil
		return
	}
	// Types that the options ask for come last.
	x.rest = files[own:]
}

// arrange finds out which files the program has after the change, and in which order. It reports whether that makes no
// difference to files that stay the same.
func (r *recheck) arrange(names []tspath.RootedFilePath, gone []string) bool {
	p, x := r.program, r.names
	same := len(r.added) == 0 && len(gone) == 0
	moved := slices.Clone(r.added) // the files with other imports than before
	if x.leads == nil {
		return same
	}
	if p.Options().GetEmitDeclarations() {
		for _, f := range r.files {
			if p.leadsIntoLibrary(f.after) {
				return false
			}
		}
		for _, index := range r.added {
			if p.leadsIntoLibrary(p.files[index]) {
				return false
			}
		}
	}
	for _, f := range r.files {
		leads := p.leadsTo(f.after)
		if !slices.Equal(leads, x.leads[f.index]) {
			if slices.Contains(x.rest, f.index) {
				return false
			}
			same = false
			moved = append(moved, f.index)
		}
		x.leads[f.index] = leads
	}
	for _, index := range r.added {
		x.leads[index] = p.leadsTo(p.files[index])
	}
	roots := x.roots
	if names != nil {
		if roots = p.roots(names); len(roots) == 0 {
			return false
		}
		same = same && slices.Equal(roots, x.roots)
	}
	if same {
		return true
	}
	r.isLed = true
	if options := p.Options(); options.RootDir != "" || options.OutDir != "" || options.DeclarationDir != "" {
		// There can be errors about where files are.
		return false
	}
	order, own, ok := x.walk(roots)
	if !ok {
		return false
	}
	if p.Options().Composite.IsTrue() {
		isRoot := make([]bool, len(p.files))
		for _, at := range roots {
			isRoot[at] = true
		}
		if slices.ContainsFunc(order, func(at int32) bool { return !isRoot[at] && sourceFileMayBeEmitted(p.files[at], p, false, false) }) {
			// Such a project must list all its files.
			return false
		}
	}
	reached := make([]bool, len(p.files))
	last, isMoved := int32(-1), false
	var ordered []int32
	for i, at := range order {
		reached[at] = true
		if slices.Contains(r.added, at) {
			continue
		}
		isMoved = isMoved || at < last
		last = at
		if x.isOrdered[at] {
			if i >= own && !slices.Contains(x.rest, at) || slices.ContainsFunc(ordered, func(other int32) bool { return other > at && x.addSame(other, at) }) {
				return false
			}
			ordered = append(ordered, at)
		}
	}
	for i, file := range p.files {
		at := int32(i)
		if reached[at] || x.isLibrary(at) {
			continue
		}
		if x.isOrdered[at] || x.augmented[at] || len(file.LibReferenceDirectives) > 0 || slices.Contains(r.added, at) {
			return false
		}
		if r.dropped == nil {
			r.dropped = make(map[int32]bool)
		}
		r.dropped[at] = true
	}
	for _, name := range gone {
		file := p.filesByPath[p.PathKeyForFileName(tspath.RootedFilePathFromAbsolute(name))]
		if file == nil || file.FileName().AsString() != name || !r.dropped[int32(p.fileIndex(file))] {
			// A file that stays the same still imports it, or it did something else.
			return false
		}
	}
	if len(gone) > 0 {
		// An import can resolve to a file that cannot be loaded. Then the walk
		// has no edge to it, but a diagnostic can still name the file.
		for _, at := range order {
			file := p.files[at]
			for _, resolved := range p.resolvedModules[file.PathKey()] {
				if resolved != nil && resolved.IsResolved() {
					target := p.filesByPath[resolved.ResolvedPath]
					if target != nil && r.dropped[int32(p.fileIndex(target))] && !p.loads(file, resolved) {
						return false
					}
				}
			}
		}
	}
	for at := range r.dropped {
		delete(p.filesByPath, p.files[at].PathKey())
	}
	if x.assignsInCircle(moved) {
		return false
	}
	r.isMoved = isMoved
	if len(r.added) > 0 {
		r.checker.PlaceFiles(p.files, order, r.added)
	}
	r.files = slices.DeleteFunc(r.files, func(f *changedFile) bool { return r.dropped[f.index] })
	return true
}

// assignsInCircle reports whether one of some files is in a circle of imports with a file that uses export = or an import
// like that. Which of these has the error about a circle can depend on the one that the checker looks at first.
func (x *nameIndex) assignsInCircle(files []int32) bool {
	leads, ledBy := x.reachable(files, x.leads), make([][]int32, len(x.leads))
	for at, targets := range x.leads {
		for _, target := range targets {
			if target < 0 {
				target = ^target
			}
			ledBy[target] = append(ledBy[target], int32(at))
		}
	}
	for at := range x.reachable(files, ledBy) {
		if leads[at] && slices.ContainsFunc(x.program.files[at].Statements.Nodes, func(statement *ast.Node) bool {
			return ast.IsImportEqualsDeclaration(statement) || ast.IsExportAssignment(statement) && statement.AsExportAssignment().IsExportEquals
		}) {
			return true
		}
	}
	return false
}

func (x *nameIndex) reachable(files []int32, edges [][]int32) map[int32]bool {
	result := make(map[int32]bool)
	open := slices.Clone(files)
	for len(open) > 0 {
		at := open[len(open)-1]
		open = open[:len(open)-1]
		if at < 0 {
			at = ^at
		}
		if !result[at] {
			result[at] = true
			open = append(open, edges[at]...)
		}
	}
	return result
}

// addSame reports whether two files can add to the same thing in the global scope or in a module. Then their order matters.
func (x *nameIndex) addSame(a, b int32) bool {
	one, other := x.program.files[a], x.program.files[b]
	if x.files[a].opaque || x.files[b].opaque || len(one.AmbientModuleNames) > 0 && len(other.AmbientModuleNames) > 0 {
		return true
	}
	names := make(map[int32]bool)
	for _, name := range x.added(a) {
		names[name] = true
	}
	return slices.ContainsFunc(x.added(b), func(name int32) bool { return names[name] })
}

// added returns the names that a file adds to the global scope or to other modules.
func (x *nameIndex) added(at int32) []int32 {
	var result []int32
	for i := range x.files[at].statements {
		s := &x.files[at].statements[i]
		result = append(append(result, s.globals...), s.adds...)
		if x.files[at].isGlobal {
			result = append(result, s.declares...)
		}
	}
	return result
}

// drop forgets what some files import.
func (x *nameIndex) drop(files map[int32]bool) {
	for at := range x.into {
		x.into[at] = slices.DeleteFunc(x.into[at], func(e importEdge) bool { return files[e.file] })
	}
}

// tellsOrder reports whether the text of an error can depend on the order of files that this program has in another one:
// the types of a union are in the order of their declarations, and a type that a file does not know is named by the first
// module that has it.
func (r *recheck) tellsOrder(d *ast.Diagnostic) bool {
	return slices.ContainsFunc(d.MessageArgs(), func(text string) bool {
		return r.isMoved && strings.ContainsAny(text, "|&") || (r.isMoved || len(r.added)+len(r.dropped) > 0) && strings.Contains(text, "import(")
	}) || slices.ContainsFunc(d.MessageChain(), r.tellsOrder) || slices.ContainsFunc(d.RelatedInformation(), r.tellsOrder)
}
