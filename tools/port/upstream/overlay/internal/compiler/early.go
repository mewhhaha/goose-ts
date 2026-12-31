package compiler

import (
	"slices"

	"github.com/microsoft/TypeScript/tsc/internal/ast"
	"github.com/microsoft/TypeScript/tsc/internal/collections"
	"github.com/microsoft/TypeScript/tsc/internal/module"
	"github.com/microsoft/TypeScript/tsc/internal/tspath"
)

// earlyFiles is what getProcessedFiles collects by path, but entered while the files load. After loading only one
// process has work. If two paths differ only in casing, the walk over the tasks still does all of it, in its own order.
type earlyFiles struct {
	filesByPath           map[tspath.PathKey]*ast.SourceFile
	resolvedModules       map[tspath.PathKey]module.ModeAwareCache[*module.ResolvedModule]
	typeResolutionsInFile map[tspath.PathKey]module.ModeAwareCache[*module.ResolvedTypeReferenceDirective]
	sourceFileMetaDatas   map[tspath.PathKey]ast.SourceFileMetaData
	loaded                []*parseTask    // one for each entry
	folded                map[uint64]bool // hashes of the paths without their casing
	packages              map[module.PackageId]*parseTaskData
	packagesMap           map[string]bool
	unusual               bool
}

func (e *earlyFiles) start(files int) {
	e.filesByPath = make(map[tspath.PathKey]*ast.SourceFile, files)
	e.resolvedModules = make(map[tspath.PathKey]module.ModeAwareCache[*module.ResolvedModule], files)
	e.typeResolutionsInFile = make(map[tspath.PathKey]module.ModeAwareCache[*module.ResolvedTypeReferenceDirective], files)
	e.sourceFileMetaDatas = make(map[tspath.PathKey]ast.SourceFileMetaData, files)
	e.folded = make(map[uint64]bool, files)
	e.packages = make(map[module.PackageId]*parseTaskData)
	e.packagesMap = make(map[string]bool, 64)
}

// met is called once for each path.
func (e *earlyFiles) met(path tspath.PathKey) {
	hash := uint64(14695981039346656037)
	for _, c := range []byte(path) {
		if c >= 0x80 {
			e.unusual = true
		}
		hash = (hash ^ uint64(c|0x20)) * 1099511628211
	}
	if e.folded[hash] {
		e.unusual = true
	}
	e.folded[hash] = true
}

// inPackage is called when the package of a path becomes known.
func (e *earlyFiles) inPackage(data *parseTaskData) {
	if first := e.packages[data.packageId]; first != nil && first != data {
		first.sharesPackage = true
		data.sharesPackage = true
	} else {
		e.packages[data.packageId] = data
	}
}

// entered is called for a task whose file and imports are known. It may not have been started yet: see loadArrived.
func (e *earlyFiles) entered(t *parseTask) {
	if e.unusual {
		return
	}
	e.filesByPath[t.path] = t.file
	e.resolvedModules[t.path] = t.resolutionsInFile
	e.typeResolutionsInFile[t.path] = t.typeResolutionsInFile
	e.sourceFileMetaDatas[t.path] = t.metadata
	e.loaded = append(e.loaded, t)
	if e.packagesMap != nil {
		for _, mod := range t.resolutionsInFile {
			if mod.PackageId.Name != "" {
				if mod.Extension == tspath.ExtensionDts {
					e.packagesMap[mod.PackageId.Name] = true
				} else if _, ok := e.packagesMap[mod.PackageId.Name]; !ok {
					e.packagesMap[mod.PackageId.Name] = false
				}
			}
		}
	}
}

// walked is called after the walk with the number of files it found. Others that were loaded do not belong to the program.
// A path can have been entered twice, by a task that was loaded ahead of time and by the one that was started.
func (e *earlyFiles) walked(count int, byPath pathData) {
	if len(e.filesByPath) == count {
		return
	}
	e.packagesMap = nil
	for _, t := range e.loaded {
		data, _ := byPath.Load(t.path)
		if data != nil && data.inProgram {
			continue
		}
		if data == nil || !data.replaced {
			delete(e.filesByPath, t.path)
		}
		delete(e.resolvedModules, t.path)
		delete(e.typeResolutionsInFile, t.path)
		delete(e.sourceFileMetaDatas, t.path)
	}
}

// pathData finds what loading noted about each path.
type pathData = *collections.SyncMap[tspath.PathKey, *parseTaskData]

func (i *fileIncludeData) reasons(path tspath.PathKey) []*FileIncludeReason {
	if i.byPath == nil {
		return nil
	}
	if data, _ := i.byPath.Load(path); data != nil {
		return data.includeReasons
	}
	return nil
}

// foundInNodeModules reports whether a file of the program was only reached through an import from node_modules.
func (i *fileIncludeData) foundInNodeModules(path tspath.PathKey) bool {
	if i.byPath == nil {
		return false
	}
	data, _ := i.byPath.Load(path)
	return data != nil && data.lowestDepth > 0
}

// addToNodeModules notes that for a file that is new to the program.
func (i *fileIncludeData) addToNodeModules(path tspath.PathKey) {
	if i.byPath == nil {
		i.byPath = &collections.SyncMap[tspath.PathKey, *parseTaskData]{}
	}
	i.byPath.Store(path, &parseTaskData{lowestDepth: 1})
}

// sortByPriority sorts in place without changing the order of equal ones.
func sortByPriority(files []*ast.SourceFile, priority func(*ast.SourceFile) int) {
	type entry struct {
		file     *ast.SourceFile
		priority int
	}
	entries := make([]entry, len(files))
	for i, file := range files {
		entries[i] = entry{file, priority(file)}
	}
	slices.SortStableFunc(entries, func(a, b entry) int { return a.priority - b.priority })
	for i, e := range entries {
		files[i] = e.file
	}
}
