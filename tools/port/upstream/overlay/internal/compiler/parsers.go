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
	"github.com/microsoft/TypeScript/tsc/internal/goosert/words"
	"github.com/microsoft/TypeScript/tsc/internal/parser"
	"github.com/microsoft/TypeScript/tsc/internal/vfs"
)

// Upstream loads files on threads. Here one process finds the files, in the order that upstream's queue has without
// threads, and asks others to read, parse and bind them ahead of time. These parsers put the trees where the first
// process can use them in place: see host.OpenLanes. What the first process needs before a parser has begun with it, it
// parses itself.
type parsers struct {
	fs        vfs.FS
	requests  map[ast.SourceFileParseOptions]*parseRequest
	queue     []*parseRequest // not on the board yet
	arrived   []*parseRequest // done, but maybe not loaded
	parsers   []int           // handles, 0 for one that ended
	board     *board
	places    []*parseRequest // that are on the board, by place
	put       uint32          // how many files this process put there
	finished  uint32          // and how many it got back from parsers
	started   bool
	disabled  bool
	rootFiles int
	options   *core.CompilerOptions
}

type parseRequest struct {
	opts    ast.SourceFileParseOptions
	ctx     context.Context
	loader  *fileLoader
	task    *parseTask // the first one for the file
	number  uint32     // on the board
	ahead   bool       // on the board, or parsed before its turn
	done    bool
	file    *ast.SourceFile
	records string // what the cache needs to know about the file
}

const (
	parserCount = checker.CommonLane
	// Fewer files are not worth more processes.
	minParserFiles = 16
	// The pages of 2 MB that warm prepares: one for this many files, capped so parsers do not over-allocate unused pages.
	warmFiles = 24
	warmFirst = 4
	warmMax   = 96
)

// activeParsers belongs to the program that is being loaded.
var activeParsers *parsers

// lastBoard is the board of the parsers that may still prepare memory.
var lastBoard *board

func startParsers(fs vfs.FS, options *core.CompilerOptions, singleThreaded bool, rootFiles int) {
	p := &parsers{fs: fs, options: options, requests: make(map[ast.SourceFileParseOptions]*parseRequest, rootFiles*2), disabled: singleThreaded, rootFiles: rootFiles}
	if !singleThreaded && rootFiles >= minParserFiles && len(keptFiles) == 0 {
		p.start()
	}
	activeParsers = p
}

// ahead asks for the file of a new task if it will be parsed. It repeats the decisions of parseTask.load.
func (p *parsers) ahead(ctx context.Context, loader *fileLoader, t *parseTask) {
	if p == nil || p.disabled || t.parseTaskResult != nil || t.isForAutomaticTypeDirective || t.failedLookup || t.isContentMapperSupplemental || t.file != nil || t.elideOnDepth {
		return
	}
	if redirect, _ := loader.projectReferences.getParseFileRedirect(t); redirect != "" {
		return
	}
	if len(loader.opts.Config.ContentMapperExtensions()) > 0 || t.normalizedFilePath.HasExtension() &&
		!loader.opts.Config.CompilerOptions().AllowNonTsExtensions.IsTrue() && !loader.isSupportedExtension(t.path) {
		return
	}
	t.parseTaskResult = &parseTaskResult{}
	t.loadMetaData(loader)
	opts := loader.parseOptions(t)
	if preparedFiles[opts] != nil || keptFiles[opts] != nil || p.requests[opts] != nil {
		return
	}
	request := &parseRequest{opts: opts, ctx: ctx, loader: loader, task: t}
	p.requests[opts] = request
	p.queue = append(p.queue, request)
}

// send gives the parsers more to do.
func (p *parsers) send() {
	if p == nil || p.disabled || !p.started && len(p.queue) < minParserFiles {
		return
	}
	if !p.started {
		p.start()
	}
	added := 0
	for len(p.queue) > 0 && p.board != nil && len(p.parsers) > 0 {
		next := p.queue[0]
		if next.done || !fitsOnBoard(next.opts) {
			p.queue = p.queue[1:]
			continue
		}
		// The parsers have passed the place if they are less than a round behind.
		if p.places[p.put%boardPlaces] != nil || p.put-p.board.get(boardNext) >= boardPlaces {
			break
		}
		p.queue = p.queue[1:]
		next.ahead = true
		next.number = p.put
		p.places[p.put%boardPlaces] = next
		p.board.put(p.put, next.opts)
		p.put++
		added++
	}
	for i := 0; i < len(p.parsers) && added > 0; i++ {
		if p.parsers[i] > 0 && p.board.swap(boardSleepers+uint32(i), 1, 0) {
			host.Send(p.parsers[i], "more")
			added--
		}
	}
}

func (p *parsers) start() {
	p.started = true
	if lanesInImage || !openLanes(p.options) {
		p.disabled = true
		return
	}
	p.board = newBoard()
	if p.board == nil {
		return
	}
	p.places = make([]*parseRequest, boardPlaces)
	for i := range parserCount {
		handle := host.Fork()
		if handle == 0 {
			p.board.parse(p.fs, i, !p.options.ListFilesOnly.IsTrue())
		}
		if handle < 0 {
			break
		}
		p.parsers = append(p.parsers, handle)
	}
}

// parse is the whole work of a parser.
func (b *board) parse(fs vfs.FS, lane int, warm bool) {
	if !host.EnterLane(lane) {
		host.Exit(1)
	}
	if lane == 0 {
		host.CompareAndSwap(b.base+boardLaneMiddle, 0, host.LaneStart())
	}
	checkcache.Forked()
	if warm {
		// Its first trees would fill small pages before anybody else could prepare this one.
		host.WarmLane(lane, 0)
	}
	files, page := 0, lane // the next one to prepare
	for {
		number := b.take(lane)
		if number < 0 {
			if b.looked() {
				continue
			}
			if warm && b.warm(page, files) {
				page += parserCount
				continue
			}
			if !b.wait(lane) {
				host.Exit(0)
			}
			continue
		}
		opts := b.options(uint32(number))
		var file *ast.SourceFile
		if text, ok := fs.ReadFile(opts.FileName); ok {
			file = parser.ParseSourceFile(opts, text, core.EnsureScriptKindFromFileName(opts.FileName))
			binder.BindSourceFile(file)
		}
		records := ""
		if cache := checkcache.Active(); cache != nil {
			records = cache.Added()
			checkcache.Forked()
		}
		if !host.SaveLane(lane) {
			host.Exit(1)
		}
		b.finish(uint32(number), file, records)
		files++
		if b.swap(boardSleeping, 1, 0) && !host.Send(0, "done") {
			host.Exit(1)
		}
	}
}

// warm uses the time that a parser has nothing else to do to prepare memory for the checkers: the page with a number, if
// the files so far need that many. Each checker saves the time that the system takes to clear the memory. It reports
// whether there is more to prepare.
func (b *board) warm(number int, files int) bool {
	workers := laneCount - checker.CommonLane
	if number >= warmMax || number >= files*parserCount/warmFiles || b.get(boardChecking) != 0 {
		return false
	}
	lane, page := 0, number
	if number >= warmFirst {
		// The first process also makes the common checker.
		lane, page = (number-warmFirst)%workers, (number-warmFirst)/workers
		if lane == 0 {
			page += warmFirst
		}
	}
	return host.WarmLane(checker.CommonLane+lane, page)
}

// receive takes one file that a parser has finished. It reports whether there was one.
func (p *parsers) receive() bool {
	if p.board == nil {
		return false
	}
	at := p.board.finished(p.finished)
	if at < 0 {
		return false
	}
	p.finished++
	r := p.places[at]
	p.places[at] = nil
	first := slotAt(uint32(at))
	r.done = true
	r.file = words.At[ast.SourceFile](p.board.get(first + slotFile))
	r.records = *words.At[string](p.board.base + first + slotRecords)
	p.arrived = append(p.arrived, r)
	return true
}

// sleep waits until a parser has finished a file or ended. It reports whether there are parsers.
func (p *parsers) sleep() bool {
	ready := func() bool { return p.board.get(boardRing+p.finished%boardPlaces) != 0 }
	for range boardLooks {
		if ready() {
			return true
		}
		p.board.swap(boardSleeping, 0, 0) // leaves the other processes a moment
	}
	p.board.swap(boardSleeping, 0, 1)
	if ready() {
		p.board.swap(boardSleeping, 1, 0)
		return true
	}
	handle := host.Poll(true)
	at := slices.Index(p.parsers, handle)
	if at < 0 {
		return false
	}
	if _, ok := host.Receive(handle); !ok {
		p.lose(at)
	}
	return true
}

// takeBack takes a file that no parser has begun with off the board.
func (p *parsers) takeBack(r *parseRequest) bool {
	if !p.board.takeBack(r.number) {
		return false
	}
	p.places[r.number%boardPlaces] = nil
	return true
}

// loadArrived uses the time of waiting for a file to find the imports of another one, so that the parsers can go on with
// those. Loading a task does not depend on the order: upstream does it on threads. It reports whether there was one.
func (p *parsers) loadArrived() bool {
	for len(p.arrived) > 0 {
		r := p.arrived[0]
		p.arrived = p.arrived[1:]
		if r.task.loaded || r.file == nil {
			continue
		}
		r.task.load(r.ctx, r.loader)
		for _, t := range r.task.subTasks {
			if _, known := r.loader.filesParser.taskDataByPath.Load(t.path); !known {
				p.ahead(r.ctx, r.loader, t)
			}
		}
		return true
	}
	return false
}

// parseQueued uses the time of waiting to parse the file that the parsers would get to last. It reports whether there was
// one.
func (p *parsers) parseQueued() bool {
	for {
		var r *parseRequest
		if len(p.queue) > 0 {
			r = p.queue[len(p.queue)-1]
			p.queue = p.queue[:len(p.queue)-1]
		} else {
			for number := p.put; r == nil && p.board != nil && int32(number-p.board.get(boardNext)) > 0; {
				number--
				if found := p.places[number%boardPlaces]; found != nil && found.number == number && p.takeBack(found) {
					r = found
				}
			}
			if r == nil {
				return false
			}
		}
		if r.done {
			continue
		}
		r.done = true
		r.ahead = true
		if text, ok := p.fs.ReadFile(r.opts.FileName); ok {
			r.file = parser.ParseSourceFile(r.opts, text, core.EnsureScriptKindFromFileName(r.opts.FileName))
			binder.BindSourceFile(r.file)
		}
		p.arrived = append(p.arrived, r)
		return true
	}
}

// lose goes on without a parser that ended. What it finished is still there, and what it had begun with is parsed again.
func (p *parsers) lose(at int) {
	for p.receive() {
	}
	for i, r := range p.places {
		if r != nil && p.board.get(slotAt(uint32(i))+slotState) == stateTaken+uint32(at) {
			p.places[i] = nil
			r.ahead = false
			r.done = true
		}
	}
	// Or Poll would name it again.
	host.Wait(p.parsers[at])
	p.parsers[at] = 0
}

// take returns the file if a parser has it or works on it. Otherwise the caller has to parse it.
func (p *parsers) take(opts ast.SourceFileParseOptions) (*ast.SourceFile, bool) {
	if p == nil {
		return nil, false
	}
	r := p.requests[opts]
	if r == nil {
		return nil, false
	}
	for p.receive() {
	}
	p.send()
	for !r.done && len(p.arrived) > 0 && p.loadArrived() {
		p.send()
		for p.receive() {
		}
	}
	if !r.done && r.ahead && !p.takeBack(r) {
		for !r.done && (p.receive() || p.loadArrived() || p.parseQueued() || p.sleep()) {
			p.send()
		}
	}
	if !r.done {
		r.done = true
		return nil, false
	}
	if !r.ahead {
		// Asked for again.
		return nil, false
	}
	if cache := checkcache.Active(); cache != nil && r.records != "" {
		cache.Merge(r.records)
		r.records = ""
	}
	return r.file, true
}

// finish ends the parsers. Their files stay in shared memory until ownTrees.
func (p *parsers) finish() {
	activeParsers = nil
	if !p.started || p.disabled {
		return
	}
	if p.board != nil {
		for _, r := range p.places {
			// A parser that has begun with a file still writes to memory that will be shared.
			for r != nil && !r.done && !p.takeBack(r) && (p.receive() || p.sleep()) {
			}
		}
		p.board.swap(boardClosed, 0, 1)
		if m := p.board.get(boardLaneMiddle); m != 0 {
			checker.SharedWordStart = m
		}
		lastBoard = p.board
		for _, handle := range p.parsers {
			if handle > 0 {
				host.Send(handle, "")
			}
		}
	}
	treesShared = true
}
