package compiler

import (
	"github.com/microsoft/TypeScript/tsc/internal/ast"
	"github.com/microsoft/TypeScript/tsc/internal/core"
	"github.com/microsoft/TypeScript/tsc/internal/module"
)

// Between loading and checking, only one process has work, and most of its time went into waiting for memory: each step
// asked something of every file and every resolved import, and those lie all over the memory of the processes that made
// them. So the first process notes the answers while it has a file at hand, in lists that lie together.

// fileNote is what the checker pool and the first diagnostics need to know about a file.
type fileNote struct {
	weight      int32 // getCheckerAssociationBaseWeight
	imports     int32
	declaration bool
	typescript  bool // TypeScript without a comment that turns checks on or off
	clean       bool // parsed and bound without an error, and with nothing left to look for
	plain       bool // a module that adds nothing to what all files see
}

func noteFile(file *ast.SourceFile) fileNote {
	javascript := ast.IsSourceFileJS(file)
	return fileNote{
		weight:      int32(getCheckerAssociationBaseWeight(file.NodeCount, len(file.Text()))),
		imports:     int32(len(file.Imports())),
		declaration: file.IsDeclarationFile,
		clean: file.IsBound() && len(file.Diagnostics()) == 0 && len(file.JSDiagnostics()) == 0 && len(file.BindDiagnostics()) == 0 &&
			!javascript && file.ContentMapper() == "",
		typescript: (file.ScriptKind == core.ScriptKindTS || file.ScriptKind == core.ScriptKindTSX) && file.CheckJsDirective == nil,
		plain: file.IsBound() && !javascript && ast.IsExternalOrCommonJSModule(file) && len(file.ModuleAugmentations) == 0 &&
			len(file.PatternAmbientModules) == 0 && file.GlobalExports.Len() == 0,
	}
}

// programNotes belongs to a program whose files are still those that were loaded.
type programNotes struct {
	files []fileNote // in the order of the program's files
	clean bool       // all files are
	quiet bool       // no resolved import has diagnostics
	// Imports of one file by another, each once for a name and mode in the importing file. During the walk over the tasks
	// a file is a number that its data gets when it is met first, later it is an index in the program.
	edges  []int32 // pairs of an importing and an imported file
	usable bool    // the edges are right
	others []otherImport
	count  int32
	places []int32       // by number: 1 + the index of the file, or 0
	stands []replacement // for package redirects
}

type otherImport struct {
	from   int32
	module *module.ResolvedModule
}

type replacement struct {
	number int32
	by     *ast.SourceFile
}

func newProgramNotes(loader *fileLoader, files int) *programNotes {
	config := loader.opts.Config
	return &programNotes{
		files:  make([]fileNote, 0, files),
		clean:  len(config.ContentMapperExtensions()) == 0,
		quiet:  true,
		usable: len(config.ProjectReferences()) == 0,
		places: make([]int32, 1, files+files/4+1),
	}
}

func (n *programNotes) numberOf(data *parseTaskData) int32 {
	if data.number == 0 {
		n.count++
		data.number = n.count
		n.places = append(n.places, 0)
	}
	return data.number
}

// reached is called for each subtask of a file, and with nil for the roots.
func (n *programNotes) reached(from *parseTaskData, task *parseTask) {
	if task.redirectedParseTask != nil {
		n.usable = false
	}
	if from != nil && task.isImport {
		if task.data == nil {
			n.usable = false
			return
		}
		n.edges = append(n.edges, n.numberOf(from), n.numberOf(task.data))
	}
}

// walked is called when a file gets its place among the libraries or the other files.
func (n *programNotes) walked(data *parseTaskData, task *parseTask) {
	number := n.numberOf(data)
	n.clean = n.clean && task.note.clean
	n.quiet = n.quiet && !task.resolutionDiagnostics
	for _, other := range task.otherModules {
		n.others = append(n.others, otherImport{number, other})
	}
	if task.libFile == nil {
		n.files = append(n.files, task.note)
		n.places[number] = int32(len(n.files))
	}
}

func (n *programNotes) replaced(data *parseTaskData, by *ast.SourceFile) {
	n.stands = append(n.stands, replacement{n.numberOf(data), by})
}

// settle is called when the libraries have their order before all other files.
func (n *programNotes) settle(w *filesParser, libFiles []*ast.SourceFile) {
	files := make([]fileNote, 0, len(libFiles)+len(n.files))
	for _, file := range libFiles {
		files = append(files, noteFile(file))
	}
	n.files = append(files, n.files...)
	for i, place := range n.places {
		if place != 0 {
			n.places[i] = place + int32(len(libFiles))
		}
	}
	for i, file := range libFiles {
		if data, _ := w.taskDataByPath.Load(file.PathKey()); data != nil && data.number != 0 {
			n.places[data.number] = int32(i + 1)
		}
	}
	for _, stand := range n.stands {
		if data, _ := w.taskDataByPath.Load(stand.by.PathKey()); data != nil && data.number != 0 {
			n.places[stand.number] = n.places[data.number]
		}
	}
	for i, number := range n.edges {
		n.edges[i] = n.places[number] - 1
	}
}

// note returns the note of a file of the program.
func (p *Program) note(index int) fileNote {
	if p.notes != nil {
		return p.notes.files[index]
	}
	return noteFile(p.files[index])
}

// AddsNothing reports whether a file has nothing for the global scope or for other modules. False can mean that it is not
// known.
func (p *Program) AddsNothing(index int) bool { return p.notes != nil && p.notes.files[index].plain }

// skipsFile is SkipTypeChecking for the file with an index.
func (p *Program) skipsFile(index int) bool {
	options := p.Options()
	if p.notes == nil || !p.notes.usable || !p.notes.files[index].typescript || options.SkipDefaultLibCheck.IsTrue() {
		return p.SkipTypeChecking(p.files[index], false)
	}
	return options.NoCheck.IsTrue() || options.SkipLibCheck.IsTrue() && p.notes.files[index].declaration
}

// importEdges returns the imports of files by files as pairs of indices. One of a pair can be negative.
func (p *Program) importEdges() []int32 {
	if n := p.notes; n != nil && n.usable && len(n.others) == 0 {
		return n.edges
	}
	fileIndices := make(map[*ast.SourceFile]int, len(p.files))
	add := func(edges []int32, from int, resolved *module.ResolvedModule) []int32 {
		if len(fileIndices) == 0 {
			for i, file := range p.files {
				fileIndices[file] = i
			}
		}
		if index, ok := fileIndices[p.GetSourceFileForResolvedModule(resolved)]; ok {
			return append(edges, int32(from), int32(index))
		}
		return edges
	}
	if n := p.notes; n != nil && n.usable {
		if len(n.others) != 0 {
			edges := n.edges
			for _, other := range n.others {
				edges = add(edges, int(n.places[other.from]-1), other.module)
			}
			n.edges = edges
			n.others = nil
		}
		return n.edges
	}
	var edges []int32
	for i, file := range p.files {
		for _, resolved := range p.resolvedModules[file.PathKey()] {
			if resolved != nil && resolved.IsResolved() {
				edges = add(edges, i, resolved)
			}
		}
	}
	return edges
}

// importAdjacency returns the other end of each import, from both sides.
func (p *Program) importAdjacency() [][]int {
	edges := p.importEdges()
	counts := make([]int32, len(p.files))
	for i := 0; i < len(edges); i += 2 {
		if from, to := edges[i], edges[i+1]; from >= 0 && to >= 0 && from != to {
			counts[from]++
			counts[to]++
		}
	}
	all := make([]int, len(edges))
	adjacentFiles := make([][]int, len(p.files))
	start := 0
	for i, count := range counts {
		end := start + int(count)
		adjacentFiles[i] = all[start:start:end]
		start = end
	}
	for i := 0; i < len(edges); i += 2 {
		if from, to := edges[i], edges[i+1]; from >= 0 && to >= 0 && from != to {
			adjacentFiles[from] = append(adjacentFiles[from], int(to))
			adjacentFiles[to] = append(adjacentFiles[to], int(from))
		}
	}
	return adjacentFiles
}
