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
	"github.com/microsoft/TypeScript/tsc/internal/parser"
	"github.com/microsoft/TypeScript/tsc/internal/tspath"
	"github.com/microsoft/TypeScript/tsc/internal/vfs"
)

// Upstream loads files on threads. Here one process finds the files, in the order that upstream's queue has without
// threads, and asks others to read, parse and bind them ahead of time. These parsers put the trees where the first
// process can use them in place: see host.OpenLanes. What the first process needs before a parser has begun with it, it
// parses itself.
type parsers struct {
	fs       vfs.FS
	requests map[ast.SourceFileParseOptions]*parseRequest
	queue    []*parseRequest // not sent yet
	arrived  []*parseRequest // done, but maybe not loaded
	parsers  []*fileParser
	started  bool
	disabled bool
	options  *core.CompilerOptions
}

type parseRequest struct {
	opts    ast.SourceFileParseOptions
	ctx     context.Context
	loader  *fileLoader
	task    *parseTask  // the first one for the file
	parser  *fileParser // if sent
	done    bool
	file    *ast.SourceFile
	records string // what the cache needs to know about the file
}

type fileParser struct {
	handle int
	sent   []*parseRequest // without an answer
}

const (
	parserCount = checker.CommonLane
	// Fewer files are not worth more processes.
	minParserFiles = 48
	// Enough to be busy until this process looks again, and few enough that no other parser could have done them sooner.
	// All messages about them must fit into the buffers of a connection, or two processes could wait for each other.
	maxSentFiles = 12
)

// activeParsers belongs to the program that is being loaded.
var activeParsers *parsers

func startParsers(fs vfs.FS, options *core.CompilerOptions, singleThreaded bool) {
	activeParsers = &parsers{fs: fs, options: options, requests: make(map[ast.SourceFileParseOptions]*parseRequest), disabled: singleThreaded}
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
	for len(p.queue) > 0 && len(p.parsers) > 0 {
		next := p.queue[0]
		if next.done {
			p.queue = p.queue[1:]
			continue
		}
		to := p.parsers[0]
		for _, other := range p.parsers {
			if len(other.sent) < len(to.sent) {
				to = other
			}
		}
		if len(to.sent) >= maxSentFiles {
			return
		}
		e := &ast.Encoder{}
		e.Text(next.opts.FileName.AsString())
		e.Text(next.opts.PathKey.AsString())
		e.Bool(next.opts.ExternalModuleIndicatorOptions.JSX)
		e.Bool(next.opts.ExternalModuleIndicatorOptions.Force)
		if !host.Send(to.handle, e.String()) {
			p.lose(to)
			continue
		}
		p.queue = p.queue[1:]
		next.parser = to
		to.sent = append(to.sent, next)
	}
}

func (p *parsers) start() {
	p.started = true
	if !openLanes(p.options) {
		p.disabled = true
		return
	}
	for i := range parserCount {
		handle := host.Fork()
		if handle == 0 {
			parseForParent(p.fs, i)
		}
		if handle > 0 {
			p.parsers = append(p.parsers, &fileParser{handle: handle})
		}
	}
}

// parseForParent is the whole work of a parser.
func parseForParent(fs vfs.FS, lane int) {
	if !host.EnterLane(lane) {
		host.Exit(1)
	}
	checkcache.Forked()
	for {
		message, ok := host.Receive(0)
		if !ok || message == "" {
			host.Exit(0)
		}
		d := ast.NewDecoder(message)
		opts := ast.SourceFileParseOptions{FileName: tspath.RootedFilePath(d.Text()), PathKey: tspath.PathKey(d.Text())}
		opts.ExternalModuleIndicatorOptions.JSX = d.Bool()
		opts.ExternalModuleIndicatorOptions.Force = d.Bool()
		var file *ast.SourceFile
		if text, ok := fs.ReadFile(opts.FileName); ok {
			file = parser.ParseSourceFile(opts, text, core.EnsureScriptKindFromFileName(opts.FileName))
			binder.BindSourceFile(file)
		}
		e := &ast.Encoder{}
		e.Int(host.Share(file))
		if cache := checkcache.Active(); cache != nil {
			e.Text(cache.Added())
			checkcache.Forked()
		} else {
			e.Text("")
		}
		if !host.SaveLane(lane) || !host.Send(0, e.String()) {
			host.Exit(1)
		}
	}
}

// receive takes one answer from any parser. If there is none, it can wait for one. It reports whether there was one.
func (p *parsers) receive(wait bool) bool {
	handle := host.Poll(wait)
	at := slices.IndexFunc(p.parsers, func(other *fileParser) bool { return other.handle == handle })
	if at < 0 {
		return false
	}
	from := p.parsers[at]
	message, ok := host.Receive(from.handle)
	if !ok {
		p.lose(from)
		return true
	}
	d := ast.NewDecoder(message)
	r := from.sent[0]
	from.sent = from.sent[1:]
	r.done = true
	r.file, _ = host.Shared(d.Int()).(*ast.SourceFile)
	r.records = d.Text()
	p.arrived = append(p.arrived, r)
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
	for len(p.queue) > 0 {
		r := p.queue[len(p.queue)-1]
		p.queue = p.queue[:len(p.queue)-1]
		if r.done {
			continue
		}
		r.done = true
		r.parser = &fileParser{}
		if text, ok := p.fs.ReadFile(r.opts.FileName); ok {
			r.file = parser.ParseSourceFile(r.opts, text, core.EnsureScriptKindFromFileName(r.opts.FileName))
			binder.BindSourceFile(r.file)
		}
		p.arrived = append(p.arrived, r)
		return true
	}
	return false
}

// lose goes on without a parser that ended. What it sent is still there.
func (p *parsers) lose(gone *fileParser) {
	for _, r := range gone.sent {
		r.parser = nil
	}
	gone.sent = nil
	// Or Poll would name it again.
	host.Wait(gone.handle)
	p.parsers = core.Filter(p.parsers, func(other *fileParser) bool { return other != gone })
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
	for len(p.queue) > 0 && p.receive(false) || !r.done && r.parser != nil && (p.receive(false) || p.loadArrived() || p.parseQueued() || p.receive(true)) {
		p.send()
	}
	if !r.done {
		r.done = true
		return nil, false
	}
	if r.parser == nil {
		// Asked for again.
		return nil, false
	}
	if cache := checkcache.Active(); cache != nil && r.records != "" {
		cache.Merge(r.records)
		r.records = ""
	}
	return r.file, true
}

// finish ends the parsers and makes their files this process's own.
func (p *parsers) finish() {
	activeParsers = nil
	if !p.started || p.disabled {
		laneCount = 0
		return
	}
	for len(p.parsers) > 0 {
		if last := p.parsers[0]; len(last.sent) == 0 {
			host.Send(last.handle, "")
			p.parsers = p.parsers[1:]
		} else if !p.receive(true) {
			break
		}
	}
	host.SettleLanes(parserCount)
}
