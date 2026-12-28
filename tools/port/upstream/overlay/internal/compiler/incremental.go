package compiler

import (
	"slices"

	"github.com/microsoft/TypeScript/tsc/internal/ast"
	"github.com/microsoft/TypeScript/tsc/internal/binder"
	"github.com/microsoft/TypeScript/tsc/internal/checkcache"
	"github.com/microsoft/TypeScript/tsc/internal/checker"
	"github.com/microsoft/TypeScript/tsc/internal/core"
	"github.com/microsoft/TypeScript/tsc/internal/goosert/context"
	"github.com/microsoft/TypeScript/tsc/internal/goosert/host"
	"github.com/microsoft/TypeScript/tsc/internal/module"
	"github.com/microsoft/TypeScript/tsc/internal/parser"
	"github.com/microsoft/TypeScript/tsc/internal/tspath"
)

// After a check, an executable can keep the whole program in its memory: every file parsed and bound, and the errors of
// each. It is written by a process that was forked before the first checker was made, so it holds no types. When that
// executable runs, it parses the files that changed since and checks the files that the change can affect. The other
// errors are still right.
//
// A file's errors depend on the files that it imports, directly or not, and on the global scope. If the declarations
// that a changed file shows to others are the same as before, only that file is affected. Otherwise it is also every file
// that reaches it through imports. Anything that can change the global scope or a module from outside it affects all.

// baseline is the program in this executable's memory.
var baseline struct {
	program    *Program
	errors     map[*ast.SourceFile][]*ast.Diagnostic // an empty entry requires a whole-file check too
	decided    map[*ast.SourceFile]bool              // whether such an entry is only about the order: see workers.expanded
	id         string
	generation int // the number of images in a row that were made from another one
}

// maxGenerations limits what images keep of replaced programs and files.
const maxGenerations = 40

// singleCheckerWeight is the estimate of nodes to check up to which one checker does better than several, because each
// would resolve the same imported types.
const singleCheckerWeight = 60000

// HasBaseline reports whether this executable holds a program.
func HasBaseline() bool { return baseline.program != nil }

// decodeBaseline makes a program the baseline, with what Finish wrote about it.
func decodeBaseline(program *Program, d *ast.Decoder) {
	baseline.program = program
	baseline.errors = make(map[*ast.SourceFile][]*ast.Diagnostic)
	baseline.decided = make(map[*ast.SourceFile]bool)
	for !d.Done() {
		file, expanded := program.marked(d.Int())
		baseline.errors[file] = d.Diagnostics(program.files)
		if !expanded {
			baseline.decided[file] = true
		}
	}
}

// CanUseBaseline reports whether an image can still be made from this one.
func CanUseBaseline() bool { return baseline.generation < maxGenerations }

// CanKeep reports whether the options of a program let an image have it. Written files are not in an image.
func CanKeep(program *Program) bool { return program.Options().NoEmit.IsTrue() }

// keptFiles are the files of the baseline that are the same on disk.
var keptFiles map[ast.SourceFileParseOptions]*ast.SourceFile

func keptFile(opts ast.SourceFileParseOptions) *ast.SourceFile {
	if file := keptFiles[opts]; file != nil && checkcache.Keep(opts.FileName.AsString()) {
		return file
	}
	return nil
}

// KeepFiles lets the next program use the parsed files of the baseline, besides those named. It reports whether all of
// these are source files of the baseline. If not, options or packages can have changed.
func KeepFiles(changed []string) bool {
	keptFiles = make(map[ast.SourceFileParseOptions]*ast.SourceFile, len(baseline.program.files))
	names := make(map[string]*ast.SourceFile, len(baseline.program.files))
	for _, file := range baseline.program.files {
		names[file.FileName().AsString()] = file
		keptFiles[file.ParseOptions()] = file
	}
	known := true
	for _, name := range changed {
		file := names[name]
		if file == nil || ast.IsJsonSourceFile(file) {
			known = false
		}
		if file != nil {
			delete(keptFiles, file.ParseOptions())
		}
	}
	return known
}

// keptResolutions is the baseline if its answers to where imports lead hold for the next program.
var keptResolutions *Program

// KeepResolutions lets the next program use the answers of the baseline to where the imports of a file lead. That must
// still be what the file system says. It reports whether that is possible.
func KeepResolutions() bool {
	p := baseline.program
	if p.moduleResolutionError != nil || len(p.opts.Config.ProjectReferences()) > 0 || p.Options().TraceResolution.IsTrue() {
		return false
	}
	keptResolutions = p
	return true
}

func (p *fileLoader) resolveModule(t *parseTask, name string, from tspath.RootedFilePath, mode core.ResolutionMode, redirect module.ResolvedProjectReference) (*module.ResolvedModule, []module.DiagAndArgs, error) {
	if keptResolutions != nil {
		// An empty answer can also stand for a module that the file declares.
		if known := keptResolutions.resolvedModules[t.path][module.ModeAwareCacheKey{Name: name, Mode: mode}]; known != nil && known.IsResolved() {
			return known, nil, nil
		}
	}
	return p.resolver.ResolveModuleName(name, from, mode, redirect)
}

func (p *fileLoader) resolveTypes(t *parseTask, name string, from tspath.RootedFilePath, mode core.ResolutionMode, redirect module.ResolvedProjectReference) (*module.ResolvedTypeReferenceDirective, []module.DiagAndArgs) {
	if keptResolutions != nil {
		if known := keptResolutions.typeResolutionsInFile[t.path][module.ModeAwareCacheKey{Name: name, Mode: mode}]; known != nil && known.IsResolved() {
			return known, nil
		}
	}
	return p.resolver.ResolveTypeReferenceDirective(name, from, mode, redirect)
}

// ReplaceFiles returns the baseline with new versions of the named files, or nil if that needs a new program. It follows
// upstream's Program.ReuseProgram. The files are read unless texts has them.
func ReplaceFiles(changed []string, texts map[string]string) *Program {
	p := baseline.program
	if len(changed) == 0 {
		return p
	}
	if p.moduleResolutionError != nil {
		return nil
	}
	result := &Program{
		opts:                        p.opts,
		hosts:                       p.hosts,
		resolutionData:              p.resolutionData,
		caseSensitivity:             p.caseSensitivity,
		processedFiles:              p.processedFiles,
		usesUriStyleNodeCoreModules: p.usesUriStyleNodeCoreModules,
		programDiagnostics:          p.programDiagnostics,
		hasEmitBlockingDiagnostics:  p.hasEmitBlockingDiagnostics,
	}
	result.files = slices.Clone(p.files)
	result.notes = nil
	result.filesByPath = make(map[tspath.PathKey]*ast.SourceFile, len(p.filesByPath))
	for path, file := range p.filesByPath {
		result.filesByPath[path] = file
	}
	for _, name := range changed {
		index := slices.IndexFunc(p.files, func(file *ast.SourceFile) bool { return file.FileName().AsString() == name })
		if index < 0 {
			return nil
		}
		oldFile := p.files[index]
		path := oldFile.PathKey()
		_, isRedirect := p.redirectFilesByPath[path]
		_, isRedirectTarget := p.redirectTargetsMap[path]
		if isRedirect || isRedirectTarget || oldFile.ContentMapper() != "" || ast.IsJsonSourceFile(oldFile) {
			return nil
		}
		var newFile *ast.SourceFile
		if text, ok := texts[name]; ok {
			newFile = parser.ParseSourceFile(oldFile.ParseOptions(), text, core.EnsureScriptKindFromFileName(oldFile.FileName()))
		} else {
			newFile = p.Host().GetSourceFile(oldFile.ParseOptions())
		}
		if !p.canReplaceFileInProgram(oldFile, newFile) || !p.hasSameSyntheticImports(oldFile, newFile) {
			return nil
		}
		result.files[index] = newFile
		result.filesByPath[path] = newFile
		result.replaceSyntheticImports(newFile, nil)
	}
	result.initCheckerPool(nil, nil)
	for _, name := range changed {
		if !slices.Contains(latest.replaced, name) {
			latest.replaced = append(latest.replaced, name)
		}
	}
	latest.program = result
	return result
}

// Increment is the check of one program that leaves out what the baseline knows and can become the next baseline.
type Increment struct {
	program  *Program
	affected map[*ast.SourceFile]bool // nil: all files
	// statements has the statements to check of affected files where the others are known to have no errors.
	statements map[*ast.SourceFile]map[*ast.Node]bool
	results    [][]*ast.Diagnostic
	keeper     int
	started    int64
}

// StartIncrement prepares the check of a program. Call it before anything makes a checker. With everything, no error of
// the baseline is used again. keep runs in another process, with the memory of the finished image.
func StartIncrement(program *Program, everything bool, keep func(records string, result Result)) *Increment {
	c := &Increment{program: program, started: host.NowNanos(), keeper: -1}
	program.BindSourceFiles()
	ownTrees() // for the images
	if baseline.program != program {
		c.keeper = host.Fork()
		if c.keeper == 0 {
			records, ok := host.Receive(0)
			errors, ok2 := host.Receive(0)
			rest, ok3 := host.Receive(0)
			// The original waits for the answer only. The rest takes longer than some checks.
			if ok && ok2 && ok3 && host.Detach() && host.Send(0, "") {
				if baseline.program != nil {
					baseline.generation++
				}
				baseline.program = program
				baseline.id = newImageId()
				lanesInImage = laneCount > 0
				latest.replaced = nil
				latest.program = nil
				d := ast.NewDecoder(errors)
				decodeBaseline(program, d)
				keptFiles = nil
				keptResolutions = nil
				d = ast.NewDecoder(rest)
				keep(records, Result{Output: d.Text(), Code: d.Int(), Large: d.Int() == 1})
			}
			host.Exit(0)
		}
	}
	// What a file would declare can change in more files than their errors. Only a checker that is kept can tell where.
	if baseline.program != nil && !everything && !program.Options().GetEmitDeclarations() {
		c.affected = c.findAffected()
		if c.affected == nil {
			// The search can have left a limit.
			program.initCheckerPool(nil, nil)
		}
	}
	if c.affected != nil {
		if limitedWeight(c.affected, c.statements) >= singleCheckerWeight {
			// Several processes check, and none could go back to a whole file.
			c.statements = nil
		}
		program.checkOnly(c.affected, c.statements)
	}
	return c
}

// checkOnly limits the program's checkers to some files, and in some of those to some statements.
func (p *Program) checkOnly(files map[*ast.SourceFile]bool, statements map[*ast.SourceFile]map[*ast.Node]bool) {
	pool := p.compilerCheckerPool
	if pool.only != nil && pool.checkers[0] != nil && limitedWeight(pool.only, pool.statements) < singleCheckerWeight &&
		limitedWeight(files, statements) < singleCheckerWeight {
		// The one checker already knows types that these files use.
		pool.active[0] = true
	} else {
		p.initCheckerPool(nil, nil)
		pool = p.compilerCheckerPool
	}
	pool.only = files
	pool.statements = statements
	if pool.checkers[0] != nil {
		pool.checkers[0].Statements = statements
	}
}

// limitedWeight estimates the work that checkOnly leaves.
func limitedWeight(files map[*ast.SourceFile]bool, statements map[*ast.SourceFile]map[*ast.Node]bool) int {
	weight := 0
	for file := range files {
		weight += checkedWeight(file, statements[file])
	}
	return weight
}

// checkedWeight estimates the work to check a file or, if set, only some of its statements.
func checkedWeight(file *ast.SourceFile, statements map[*ast.Node]bool) int {
	weight := getCheckerAssociationBaseWeight(file.NodeCount, len(file.Text()))
	if statements == nil {
		return weight
	}
	length := 0
	for node := range statements {
		length += node.End() - node.Pos()
	}
	return weight * length / max(len(file.Text()), 1)
}

// GetSemanticDiagnostics is the program's method of that name, with the errors that are known.
func (c *Increment) GetSemanticDiagnostics(ctx context.Context) []*ast.Diagnostic {
	p := c.program
	// Record deep expansions in the initial check. The parsed image can be
	// used before a warm checker exists, or when one cannot be made.
	inCircle, inHidden := false, false
	collect := func(ctx context.Context, ch *checker.Checker, file *ast.SourceFile) []*ast.Diagnostic {
		result := p.getSemanticDiagnosticsWithChecker(ctx, ch, file)
		if ch != nil {
			inCircle = inCircle || ch.CirclesMet() > 0
			inHidden = inHidden || ch.HiddenCircles() > 0
			_, expanded := ch.TakeAssumptions()
			if decided, _ := ch.TakeDecided(); expanded || len(decided) > 0 {
				p.compilerCheckerPool.workers.markExpanded(file, expanded)
			}
		}
		return result
	}
	c.results = p.collectCheckerDiagnosticsFromFiles(ctx, p.files, collect)
	again := make(map[*ast.SourceFile]bool)
	// With more to check there are several processes, and the checkers were new.
	single := c.affected != nil && limitedWeight(c.affected, c.statements) < singleCheckerWeight
	hasErrors := func(errors []*ast.Diagnostic) bool { return len(errors) > 0 }
	if single && (inCircle || inHidden && slices.ContainsFunc(c.results, hasErrors) || slices.ContainsFunc(slices.Concat(c.results...), inAliasCircle)) {
		// Where the circle is entered decides the errors of all files that use it. Only the usual checkers agree on that.
		c.affected = nil
		c.statements = nil
		p.initCheckerPool(nil, nil)
		c.results = p.collectCheckerDiagnosticsFromFiles(ctx, p.files, collect)
		single = false
	}
	for i, file := range p.files {
		// What other statements compare decides where a comparison of types that expand without end stops.
		partial := c.statements[file] != nil && p.compilerCheckerPool.workers.marks(file)
		if single && c.affected[file] && (partial || slices.ContainsFunc(c.results[i], checker.DependsOnOrder)) {
			again[file] = true
		}
	}
	if len(again) > 0 {
		// These must not see what the checker did before.
		expanded := p.compilerCheckerPool.workers.expanded
		p.initCheckerPool(nil, nil)
		p.checkOnly(again, nil)
		for i, errors := range p.collectCheckerDiagnosticsFromFiles(ctx, p.files, collect) {
			if again[p.files[i]] {
				c.results[i] = errors
			} else if deep, ok := expanded[p.files[i]]; ok {
				p.compilerCheckerPool.workers.markExpanded(p.files[i], deep)
			}
		}
	}
	if c.affected != nil {
		for i, file := range p.files {
			if !c.affected[file] {
				c.results[i] = baseline.errors[file]
			}
		}
	}
	return filterAndSortDiagnostics(slices.Concat(c.results...))
}

// Result is what a run printed and returned. Large is set if it took long enough that the next one should start from a
// new image.
type Result struct {
	Output string
	Code   int
	Large  bool
}

// Finish makes an image if this check took long enough to be worth it, or else a file for Recall. Only the first process
// calls it, with all diagnostics of the run and the cache that has what the run looked at. A warm image is made of the
// program in any case, unless hasWarm says that there is one and this program has errors in the files that changed: until
// they are fixed, no warm image could answer. It reports whether another process makes an image.
func (c *Increment) Finish(all []*ast.Diagnostic, cache *checkcache.Cache, result Result, hasWarm bool) bool {
	const worthwhile = 300_000_000
	if c.keeper <= 0 || c.results == nil || !cache.Safe() || !CanKeep(c.program) {
		return false
	}
	for _, d := range all {
		if d.File() == nil {
			// Not found in one file.
			return false
		}
	}
	for _, file := range c.program.files {
		if len(c.program.GetIncludeProcessorDiagnostics(file)) > 0 {
			return false
		}
	}
	if c.program.Options().GetEmitDeclarations() && len(all) > 0 && !slices.ContainsFunc(c.results, func(errors []*ast.Diagnostic) bool { return len(errors) > 0 }) {
		// These are about declarations, which the next check would have to know.
		return false
	}
	inside := true
	index := func(file *ast.SourceFile) int {
		if c.program.filesByPath[file.PathKey()] != file {
			inside = false
			return -1
		}
		return c.program.fileIndex(file)
	}
	e := &ast.Encoder{}
	for i, errors := range c.results {
		file := c.program.files[i]
		// Encode an empty list for a clean file with an order-sensitive
		// comparison. Both the keeper and Recall preserve map membership.
		_, kept := baseline.errors[file]
		kept = kept && !c.affected[file] && c.affected != nil
		expanded, marked := c.program.compilerCheckerPool.workers.expanded[file]
		if len(errors) > 0 || marked || kept {
			e.Int(c.program.mark(file, expanded || !marked && !(kept && baseline.decided[file])))
			e.Diagnostics(errors, index)
		}
	}
	if inside && baseline.program != nil && host.NowNanos()-c.started+latest.spent < worthwhile {
		c.remember(e.String())
		if hasWarm && slices.ContainsFunc(latest.replaced, func(name string) bool {
			return slices.ContainsFunc(all, func(d *ast.Diagnostic) bool { return d.File().FileName().AsString() == name })
		}) {
			return false
		}
	} else {
		result.Large = true
	}
	rest := &ast.Encoder{}
	rest.Text(result.Output)
	rest.Int(result.Code)
	if result.Large {
		rest.Int(1)
	} else {
		rest.Int(0)
	}
	if inside && host.Send(c.keeper, cache.Export()) && host.Send(c.keeper, e.String()) && host.Send(c.keeper, rest.String()) {
		// Until then, it ends with this process.
		_, ok := host.Receive(c.keeper)
		return ok
	}
	return false
}

// findAffected returns the files whose errors can differ from the baseline's, or nil if all can.
func (c *Increment) findAffected() map[*ast.SourceFile]bool {
	p, old := c.program, baseline.program
	affected := make(map[*ast.SourceFile]bool)
	if p == old {
		return affected
	}
	if !slices.Equal(p.orderedFiles(), old.orderedFiles()) {
		return nil
	}
	inOld := make(map[*ast.SourceFile]bool, len(old.files))
	for _, file := range old.files {
		inOld[file] = true
	}
	inNew := make(map[*ast.SourceFile]bool, len(p.files))
	for _, file := range p.files {
		inNew[file] = true
	}

	// A file with new contents shows others what its text says, or if that is a lot to check, what its types say.
	importers := p.importers()
	jsx := p.jsxNames()
	var changed []*ast.SourceFile
	for _, file := range p.files {
		if inOld[file] && p.resolvesAs(old, file, false) {
			continue
		}
		changed = append(changed, file)
	}
	fast := p.checksFast()
	reached, bounded := c.follow(changed, nil, importers, jsx, fast)
	if fast && !bounded {
		return nil
	}
	if bounded && c.callsDecideFlow(reached) {
		argumentsDecideFlow = true
		reached, bounded = c.follow(changed, nil, importers, jsx, fast)
	}
	weight := 0
	for file, r := range reached {
		if !slices.Contains(changed, file) {
			weight += r.weight(p, file)
		}
	}
	if (weight > compareWeight || !bounded) && !fast {
		same := make(map[*ast.SourceFile]bool)
		for _, file := range changed {
			before := old.filesByPath[file.PathKey()]
			if r := reached[file]; !inOld[file] && before != nil && !r.global && r.passesOn() && p.resolvesAs(old, file, false) && sameDeclarations(old, before, p, file) {
				same[file] = true
			}
		}
		if len(same) > 0 {
			reached, bounded = c.follow(changed, same, importers, jsx, false)
		}
	}
	if !bounded {
		return nil
	}
	c.statements = make(map[*ast.SourceFile]map[*ast.Node]bool)
	for file, r := range reached {
		affected[file] = true
		before := old.filesByPath[file.PathKey()]
		if _, whole := baseline.errors[before]; before != nil && !whole {
			if statements := r.statements(p, file); statements != nil {
				c.statements[file] = statements
			}
		}
	}
	// An error can point to a place in another file, which may have moved.
	for file, errors := range baseline.errors {
		if inNew[file] && !affected[file] && !slices.ContainsFunc(errors, func(d *ast.Diagnostic) bool { return !refersTo(d, inNew) }) {
			continue
		}
		if inNew[file] {
			affected[file] = true
			delete(c.statements, file)
		}
	}
	return affected
}

// callsDecideFlow reports whether any call to check could let what is passed to it matter to other statements.
func (c *Increment) callsDecideFlow(reached map[*ast.SourceFile]*reach) bool {
	var calls []*ast.Node
	for file, r := range reached {
		if c.program.SkipTypeChecking(file, false) {
			continue
		}
		for i := range r.calls {
			calls = append(calls, r.info[i].node.Expression())
		}
	}
	if len(calls) == 0 {
		return false
	}
	c.program.checkOnly(map[*ast.SourceFile]bool{ast.GetSourceFileOfNode(calls[0]): true}, nil)
	pool := c.program.compilerCheckerPool
	pool.createCheckers()
	return slices.ContainsFunc(calls, pool.checker(0).ArgumentsDecideFlow)
}

// compareWeight is the estimate of nodes to check in files that import a changed one from which it pays to compare the
// declarations first.
const compareWeight = 3000

// checksFast reports whether to check all files takes less time than to compare declarations. Those need a checker that
// works out what the changed files use. In many programs that is most of all types, and several processes are done with
// the whole check before that one.
func (p *Program) checksFast() bool {
	if p.SingleThreaded() {
		return false
	}
	weight := 0
	for i := range p.files {
		if !p.skipsFile(i) {
			weight += int(p.note(i).weight)
		}
	}
	return weight < fastWeight
}

// fastWeight is the estimate of nodes in a program from which it pays to compare declarations although several processes
// check. The largest T3 project has 2,200,000.
const fastWeight = 6_000_000

// follow finds what changed files reach. Those in same show others the same as before. It also reports whether that
// is all: a change of the global scope or of a module from outside it can reach files without an import. With whole, it
// stops as soon as it meets one.
func (c *Increment) follow(changed []*ast.SourceFile, same map[*ast.SourceFile]bool, importers map[*ast.SourceFile][]*ast.SourceFile, jsx []string, whole bool) (map[*ast.SourceFile]*reach, bool) {
	p, old := c.program, baseline.program
	reached := make(map[*ast.SourceFile]*reach)
	bounded := true
	var queue []*ast.SourceFile
	for _, file := range changed {
		r := newReach(p, file, jsx)
		reached[file] = r
		before := old.filesByPath[file.PathKey()]
		if before == nil || before == file || r.opaque || !p.resolvesAs(old, file, true) || !samePragmas(before, file) {
			r.everything = true
		} else {
			r.whole = old.SkipTypeChecking(before, false) || len(before.CommentDirectives) > 0
			r.compare(p, before, file, jsx)
		}
		if same[file] {
			r.spread(file)
			r.forget()
		}
		queue = append(queue, file)
	}
	isChanged := make(map[*ast.SourceFile]bool)
	for _, file := range changed {
		isChanged[file] = true
	}
	for len(queue) > 0 {
		file := queue[len(queue)-1]
		queue = queue[:len(queue)-1]
		r := reached[file]
		r.spread(file)
		passes := r.passesOn()
		if r.global || passes && (r.everything && augmentsModules(file) || !ast.IsExternalOrCommonJSModule(file) || addsGlobals(file.GlobalExports)) {
			bounded = false
			if whole {
				break
			}
			continue
		}
		for _, importer := range importers[file] {
			// An error about a missing export can also name what is there instead.
			missing := len(baseline.errors[importer]) > 0 && (passes || isChanged[file])
			if !passes && !missing {
				continue
			}
			next := reached[importer]
			if next == nil {
				next = newReach(p, importer, jsx)
				next.whole = missing
				before := next.size()
				if passes {
					next.enter(p, importer, file, r)
				}
				if next.size() == before && !next.whole && !next.everything {
					continue
				}
				reached[importer] = next
				queue = append(queue, importer)
				continue
			}
			next.whole = next.whole || missing
			if passes && next.enter(p, importer, file, r) {
				queue = append(queue, importer)
			}
		}
	}
	return reached, bounded
}

func refersTo(d *ast.Diagnostic, files map[*ast.SourceFile]bool) bool {
	if d.File() != nil && !files[d.File()] {
		return false
	}
	for _, next := range d.MessageChain() {
		if !refersTo(next, files) {
			return false
		}
	}
	for _, next := range d.RelatedInformation() {
		if !refersTo(next, files) {
			return false
		}
	}
	return true
}

// augmentsModules reports whether a file can change what others see of a module without being imported by them.
func augmentsModules(file *ast.SourceFile) bool {
	return len(file.ModuleAugmentations) > 0 || len(file.AmbientModuleNames) > 0
}

// orderedFiles returns the files that add to the global scope or augment
// a module. Their order can decide which overload a call selects.
func (p *Program) orderedFiles() []*ast.SourceFile {
	return core.Filter(p.files, func(file *ast.SourceFile) bool {
		return !ast.IsExternalOrCommonJSModule(file) && !ast.IsJsonSourceFile(file) || addsGlobals(file.GlobalExports) ||
			augmentsModules(file)
	})
}

// importers returns, for each file, the files that name it in an import or a reference.
func (p *Program) importers() map[*ast.SourceFile][]*ast.SourceFile {
	result := make(map[*ast.SourceFile][]*ast.SourceFile, len(p.files))
	add := func(target *ast.SourceFile, file *ast.SourceFile) {
		if target != nil && target != file {
			result[target] = append(result[target], file)
		}
	}
	for _, file := range p.files {
		for _, resolved := range p.resolvedModules[file.PathKey()] {
			if resolved.IsResolved() {
				add(p.GetSourceFileForResolvedModule(resolved), file)
			}
		}
		for _, resolved := range p.typeResolutionsInFile[file.PathKey()] {
			if resolved.IsResolved() {
				add(p.getSourceFileWithRedirect(resolved.ResolvedFileName, resolved.ResolvedPath), file)
			}
		}
		for _, reference := range file.ReferencedFiles {
			add(p.GetSourceFile(tspath.ToRootedFilePath(reference.FileName, file.FileName().Directory())), file)
		}
	}
	return result
}

// resolvesAs reports whether the imports of a file lead to the same places in both programs.
// If the file was edited, only those that both versions have count.
func (p *Program) resolvesAs(old *Program, file *ast.SourceFile, edited bool) bool {
	path := file.PathKey()
	if p.sourceFileMetaDatas[path] != old.sourceFileMetaDatas[path] {
		return false
	}
	modules, oldModules := p.resolvedModules[path], old.resolvedModules[path]
	types, oldTypes := p.typeResolutionsInFile[path], old.typeResolutionsInFile[path]
	if !edited && len(modules) != len(oldModules) || len(types) != len(oldTypes) {
		return false
	}
	for key, a := range modules {
		b, ok := oldModules[key]
		if !ok && edited {
			continue
		}
		if !ok || a != b && !sameModule(a, b) {
			return false
		}
		if a.IsResolved() && (p.GetSourceFileForResolvedModule(a) == nil) != (old.GetSourceFileForResolvedModule(b) == nil) {
			return false
		}
	}
	for key, a := range types {
		b, ok := oldTypes[key]
		if !ok || a != b && (a.ResolvedFileName != b.ResolvedFileName || a.Primary != b.Primary || a.IsExternalLibraryImport != b.IsExternalLibraryImport) {
			return false
		}
	}
	return true
}

func sameModule(a, b *module.ResolvedModule) bool {
	return a != nil && b != nil && a.ResolvedFileName == b.ResolvedFileName && a.OriginalPath == b.OriginalPath && a.Extension == b.Extension &&
		a.ResolvedUsingTsExtension == b.ResolvedUsingTsExtension && a.ResolvedUsingExtraExtensions == b.ResolvedUsingExtraExtensions &&
		a.IsExternalLibraryImport == b.IsExternalLibraryImport && a.PackageId == b.PackageId && a.AlternateResult == b.AlternateResult &&
		len(a.ResolutionDiagnostics) == 0 && len(b.ResolutionDiagnostics) == 0
}

// sameDeclarations reports whether two versions of a file show the same declarations to files that import them.
func sameDeclarations(old *Program, before *ast.SourceFile, p *Program, after *ast.SourceFile) bool {
	if before.IsDeclarationFile || after.IsDeclarationFile || ast.IsSourceFileJS(after) || ast.IsJsonSourceFile(after) ||
		hidesVariance(before.AsNode(), false) || hidesVariance(after.AsNode(), false) {
		return false
	}
	a, ok := old.declarations(before)
	if !ok {
		return false
	}
	b, ok := p.declarations(after)
	return ok && a == b
}

// hidesVariance reports whether a class with type parameters has a member with a #name. Declarations never say its type,
// which can decide whether two instances are compatible.
func hidesVariance(node *ast.Node, generic bool) bool {
	generic = generic || (ast.IsClassLike(node) || ast.IsFunctionLike(node)) && len(node.TypeParameters()) > 0
	return node.ForEachChild(func(child *ast.Node) bool {
		return generic && ast.IsClassElement(child) && child.Name() != nil && ast.IsPrivateIdentifier(child.Name()) || hidesVariance(child, generic)
	})
}

// declarations returns the text of a file's declarations as upstream's incremental builds compare them. It fails if they
// cannot be written, because then the text does not say everything.
func (p *Program) declarations(file *ast.SourceFile) (string, bool) {
	binder.BindSourceFile(file)
	// Upstream leaves out the types of private members, but they decide whether two instances of a class are compatible,
	// and obj["name"] has them.
	checker.ShowPrivateMembers = true
	defer func() { checker.ShowPrivateMembers = false }()
	p.checkOnly(map[*ast.SourceFile]bool{file: true}, nil)
	result, ok := "", false
	p.Emit(context.Background(), EmitOptions{
		TargetSourceFiles: []*ast.SourceFile{file},
		EmitOnly:          EmitOnlyBuilderSignature,
		WriteFile: func(_ tspath.RootedFilePath, text string, data *WriteFileData) error {
			result, ok = text, len(data.Diagnostics) == 0
			return nil
		},
	})
	return result, ok
}

func addsGlobals(symbols ast.SymbolTable) bool {
	for range symbols.All() {
		return true
	}
	return false
}
