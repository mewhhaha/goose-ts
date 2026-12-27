// Command goosetsc is the part of tsc that ts-goose translates: load a project, check it and emit it.
package main

import (
	"strconv"
	"strings"

	"github.com/microsoft/TypeScript/tsc/internal/ast"
	"github.com/microsoft/TypeScript/tsc/internal/bundled"
	"github.com/microsoft/TypeScript/tsc/internal/checkcache"
	"github.com/microsoft/TypeScript/tsc/internal/compiler"
	"github.com/microsoft/TypeScript/tsc/internal/core"
	"github.com/microsoft/TypeScript/tsc/internal/diagnostics"
	"github.com/microsoft/TypeScript/tsc/internal/diagnosticwriter"
	"github.com/microsoft/TypeScript/tsc/internal/execute/tsc"
	"github.com/microsoft/TypeScript/tsc/internal/goosert/context"
	"github.com/microsoft/TypeScript/tsc/internal/goosert/host"
	"github.com/microsoft/TypeScript/tsc/internal/tsoptions"
	"github.com/microsoft/TypeScript/tsc/internal/tspath"
	"github.com/microsoft/TypeScript/tsc/internal/vfs"
	"github.com/microsoft/TypeScript/tsc/internal/vfs/osvfs"
)

func main() {
	if args := host.Args(); len(args) == 2 && args[0] == "--write-image" {
		// Build time: parse and bind the library, and write an executable that starts from here.
		checkcache.Identify()
		compiler.PrepareLibrary(bundled.WrapFS(osvfs.FS()), bundled.LibPath())
		if !host.Snapshot(args[1]) {
			host.WriteStderr("cannot write " + args[1] + "\n")
			host.Exit(1)
		}
		return
	}
	Resume()
}

// An executable with a program in its memory was asked for something else. The launcher runs the compiler instead.
const exitOther = 125

// An executable that also has a checker cannot tell the result quickly. The launcher runs the one without. To tell a
// result from a fault, it adds exitWarm to the exit code of a result.
const (
	exitFull = 123
	exitCold = 124
	exitWarm = 100
)

// What names the files next to an image: that for compiler.Recall, the image with a checker, and the mark of the
// process that makes that one.
const (
	latestSuffix = ".latest"
	warmSuffix   = ".warm"
	stateSuffix  = ".state"
)

// What the file with stateSuffix can say of the warm image, other than which process makes one. launcher.sh reads it too.
const (
	stateNone   = ""
	stateFailed = "none: "
	stateReady  = "ready"
	stateDue    = "due" // runs became slower, so that the launcher should have a new one made
)

// Every run starts from the warm image and does all work again for what changed since that was made. It is due for
// replacement if that means manyChanged files or takes longer than slowRepeat.
const (
	manyChanged = 4
	slowRepeat  = 60_000_000 // nanoseconds
)

// imageKey says what the program in this executable's memory was made for.
var imageKey string

// warmTask is the run that a warm image was made by.
var warmTask *task

// repeat prints the result of the task for a program where some files changed, and returns the exit code. If it is
// not certain, it ends the process.
func (t *task) repeat(change checkcache.Change) int {
	if defaultIsPretty() != t.isPretty {
		host.Exit(exitCold)
	}
	if change.IsEmpty() {
		host.WriteStdout(t.output.String())
		return t.code
	}
	all, ok := compiler.Recheck(change)
	if !ok {
		if compiler.NeedsFullCheck() {
			host.Exit(exitFull)
		}
		host.Exit(exitCold)
	}
	t.output.Reset()
	t.reportAll(all)
	host.WriteStdout(t.output.String())
	if len(all) > 0 {
		return exitErrors
	}
	return 0
}

// exitErrors is the exit code of a run with errors that writes no files.
const exitErrors = 2

// Resume is the program after initialization. An executable written by host.Snapshot starts here.
func Resume() {
	args := host.Args()
	var cache *checkcache.Cache
	directory, image := "", ""
	if len(args) >= 2 && args[0] == "--check-cache" {
		directory = args[1]
		args = args[2:]
		if len(args) >= 2 && args[0] == "--check-image" {
			image = args[1]
			args = args[2:]
		}
	}
	if compiler.IsWarm() {
		if image == "" || checkcache.ImageKey(args) != imageKey {
			host.Exit(exitCold)
		}
		started := host.NowNanos()
		change := checkcache.Changes()
		if change.Unclear {
			host.Exit(exitCold)
		}
		code := warmTask.repeat(change)
		if len(change.Files)+len(change.Gone) >= manyChanged || !change.IsEmpty() && host.NowNanos()-started > slowRepeat {
			if state, _ := host.ReadFile(image + stateSuffix); state == stateReady {
				host.WriteFile(image+stateSuffix, stateDue)
			}
		}
		host.Exit(exitWarm + code)
	}
	if compiler.HasBaseline() {
		if image == "" || checkcache.ImageKey(args) != imageKey || !compiler.CanUseBaseline() {
			host.Exit(exitOther)
		}
		cache = checkcache.Active()
		compiler.Recall(image + latestSuffix)
	} else if directory != "" {
		// Colors depend on the terminal, so they are part of what a run asks for.
		key := []string{strconv.FormatBool(defaultIsPretty())}
		cache = checkcache.Open(directory, append(key, args...))
		if image != "" && !host.FileExists(image+latestSuffix) {
			// Like the entry of the cache, these can be in a directory that the project lists.
			host.WriteFile(image+latestSuffix, "")
			host.WriteFile(image+stateSuffix, stateNone)
			host.WriteFile(image+warmSuffix, "")
		}
		if output, code, ok := cache.Find(); ok {
			host.WriteStdout(output)
			host.Exit(code)
		}
	}
	t := &task{args: args, image: image}
	code := t.run()
	if compiler.IsWorker() {
		if cache != nil {
			host.Send(0, checkcache.Active().Added())
		}
		host.Exit(0)
	}
	host.WriteStdout(t.output.String())
	if cache = checkcache.Active(); cache != nil && compiler.JoinWorkers(cache) {
		state, _ := host.ReadFile(image + stateSuffix)
		kept := t.increment != nil && t.increment.Finish(t.all, cache, compiler.Result{Output: t.output.String(), Code: code}, state != stateNone && !strings.HasPrefix(state, stateFailed))
		if !kept && !compiler.HasBaseline() {
			// Not every program can be kept, but its result can.
			cache.Store(t.output.String(), code)
		}
	}
	host.Exit(code)
}

// task is one run of the compiler.
type task struct {
	args      []string
	image     string // where to keep the program for the next run, if anywhere
	output    strings.Builder
	all       []*ast.Diagnostic
	increment *compiler.Increment
	code      int
	isPretty  bool                        // what defaultIsPretty said
	reportAll func(all []*ast.Diagnostic) // prints errors, and nothing else that a run prints
}

func (t *task) run() int {
	ctx := context.Background()
	output := &t.output
	var changed []string
	var program *compiler.Program
	everything := false
	if compiler.HasBaseline() {
		change := checkcache.Changes()
		changed = change.Files
		if !change.Other {
			program = compiler.ReplaceFiles(changed, nil)
		}
		if program == nil {
			everything = !compiler.KeepFiles(changed) || change.Configuration
			if change.Lookups || !compiler.KeepResolutions() {
				checkcache.Restart()
			}
		}
	}
	cwd := tspath.RootedDirectoryPathFromAbsolute(host.Getwd())
	fs := bundled.WrapFS(osvfs.FS())
	command := tsoptions.ParseCommandLine(t.args, fs, cwd)
	format := &diagnosticwriter.FormattingOptions{NewLine: "\n", CurrentDirectory: cwd, CaseSensitivity: fs.CaseSensitivity(), Locale: command.Locale()}
	pretty := command.CompilerOptions().Pretty.IsTrue() || command.CompilerOptions().Pretty.IsUnknown() && defaultIsPretty()
	report := func(d *ast.Diagnostic) {
		if command.CompilerOptions().Quiet.IsTrue() {
			return
		}
		if pretty {
			diagnosticwriter.FormatDiagnosticWithColorAndContext(output, diagnosticwriter.WrapASTDiagnostic(d), format)
			output.WriteString("\n")
		} else {
			diagnosticwriter.WriteFormatDiagnostic(output, diagnosticwriter.WrapASTDiagnostic(d), format)
		}
	}
	if option := unsupported(t.args, command.CompilerOptions()); option != "" {
		note("ts-goose does not support " + option)
		return 1
	}
	if len(command.Errors) > 0 {
		for _, d := range command.Errors {
			report(d)
		}
		return 1
	}
	if command.CompilerOptions().Version.IsTrue() {
		output.WriteString(diagnostics.Version_0.Localize(command.Locale(), core.Version()) + "\n")
		return 0
	}
	if program == nil {
		loaded, code := load(ctx, fs, cwd, command, report)
		if loaded == nil {
			return code
		}
		program = loaded
		if compiler.HasBaseline() && !compiler.CanKeep(program) {
			host.Exit(exitOther)
		}
	}
	options := program.Options()
	t.isPretty = defaultIsPretty()
	summary := options.Pretty
	t.reportAll = func(all []*ast.Diagnostic) {
		for _, d := range all {
			report(d)
		}
		if summary.IsTrue() || summary.IsUnknown() && t.isPretty {
			diagnosticwriter.WriteErrorSummaryText(output, diagnosticwriter.FromASTDiagnostics(all), format)
		}
	}
	getSemanticDiagnostics := program.GetSemanticDiagnostics
	getBindDiagnostics := program.GetBindDiagnostics
	if t.image != "" {
		// Upstream asks for these in this order, and for the second only if there are no syntax errors.
		getBindDiagnostics = func(ctx context.Context, file *ast.SourceFile) []*ast.Diagnostic {
			t.increment = compiler.StartIncrement(program, everything, t.keep)
			return program.GetBindDiagnostics(ctx, file)
		}
		getSemanticDiagnostics = func(ctx context.Context, file *ast.SourceFile) []*ast.Diagnostic {
			return t.increment.GetSemanticDiagnostics(ctx)
		}
	}
	all := compiler.GetDiagnosticsOfAnyProgram(ctx, program, nil, false, getBindDiagnostics, getSemanticDiagnostics)
	var emit *compiler.EmitResult
	if !options.ListFilesOnly.IsTrue() {
		emit = program.Emit(ctx, compiler.EmitOptions{})
	}
	if emit != nil {
		all = append(all, emit.Diagnostics...)
	}
	if compiler.IsWorker() {
		return 0 // the first process prints
	}
	all = compiler.SortAndDeduplicateDiagnostics(all)
	t.all = all
	for _, d := range all {
		report(d)
	}
	if emit != nil && options.ListEmittedFiles.IsTrue() {
		for _, file := range emit.EmittedFiles {
			output.WriteString("TSFILE: " + file.AsString() + "\n")
		}
	}
	if options.ListFiles.IsTrue() || options.ListFilesOnly.IsTrue() {
		for _, file := range program.GetSourceFiles() {
			output.WriteString(file.FileName().AsString() + "\n")
		}
	}
	if summary.IsTrue() || summary.IsUnknown() && t.isPretty {
		diagnosticwriter.WriteErrorSummaryText(output, diagnosticwriter.FromASTDiagnostics(all), format)
	}
	if len(all) == 0 {
		return 0
	}
	if emit != nil && emit.EmitSkipped {
		return 1
	}
	return 2
}

// keep writes the image, in the process that has the finished program in its memory.
func (t *task) keep(records string, result compiler.Result) {
	// Only the last process that writes its mark goes on with a warm image.
	mark := strconv.FormatInt(host.NowNanos(), 10)
	host.WriteFile(t.image+stateSuffix, mark)
	superseded := func() bool {
		last, _ := host.ReadFile(t.image + stateSuffix)
		return last != mark
	}
	checkcache.Import(records)
	checkcache.Settle()
	imageKey = checkcache.ImageKey(t.args)
	if result.Large {
		host.Snapshot(t.image)
	}
	state := stateFailed + "different output"
	t.output.Reset()
	t.reportAll(compiler.BaselineErrors())
	t.code = result.Code
	warmTask = t
	if t.output.String() == result.Output {
		if reason := compiler.Warm(superseded); reason != "" {
			state = stateFailed + reason
		} else if !superseded() {
			state = stateFailed + "snapshot"
			if host.SnapshotLight(t.image + warmSuffix) {
				state = stateReady
			}
		}
	}
	if !superseded() {
		host.WriteFile(t.image+stateSuffix, state)
	}
}

// load returns the program that a command line asks for, or the exit code after an error.
func load(ctx context.Context, fs vfs.FS, cwd tspath.RootedDirectoryPath, command *tsoptions.ParsedCommandLine, report func(*ast.Diagnostic)) (*compiler.Program, int) {
	config := command
	cache := &tsc.ExtendedConfigCache{}
	var name tspath.RootedFilePath
	if project := command.CompilerOptions().Project; project != "" {
		if len(command.FileNames()) != 0 {
			report(ast.NewCompilerDiagnostic(diagnostics.Option_project_cannot_be_mixed_with_source_files_on_a_command_line))
			return nil, 1
		}
		if directory := tspath.RootedDirectoryPathFromPath(project); fs.DirectoryExists(directory) {
			name = directory.ResolveFile("tsconfig.json")
			if !fs.FileExists(name) {
				report(ast.NewCompilerDiagnostic(diagnostics.Cannot_find_a_tsconfig_json_file_at_the_current_directory_Colon_0, name))
				return nil, 1
			}
		} else {
			name = tspath.RootedFilePathFromPath(project)
			if !fs.FileExists(name) {
				report(ast.NewCompilerDiagnostic(diagnostics.The_specified_path_does_not_exist_Colon_0, project))
				return nil, 1
			}
		}
	} else if !command.CompilerOptions().IgnoreConfig.IsTrue() || len(command.FileNames()) == 0 {
		found, ok := cwd.ForEachAncestorDirectory(func(ancestor tspath.RootedDirectoryPath) (tspath.RootedFilePath, bool) {
			file := ancestor.ResolveFile("tsconfig.json")
			return file, fs.FileExists(file)
		})
		if len(command.FileNames()) != 0 {
			if ok {
				report(ast.NewCompilerDiagnostic(diagnostics.X_tsconfig_json_is_present_but_will_not_be_loaded_if_files_are_specified_on_commandline_Use_ignoreConfig_to_skip_this_error))
				return nil, 1
			}
		} else if !ok {
			note("ts-goose found no tsconfig.json here or in a parent directory, and no files were named")
			return nil, 1
		} else {
			name = found
		}
	}
	if name != "" {
		parsed, errors := tsoptions.GetParsedCommandLineOfConfigFilePath(name, fs.CaseSensitivity().PathKey(tspath.RootedPath(name)), command.CompilerOptions(), nil, tsoptions.NewDefaultParseConfigHost(fs), cache)
		if len(errors) != 0 {
			for _, d := range errors {
				report(d)
			}
			return nil, 2
		}
		config = parsed
		if option := unsupported(nil, config.CompilerOptions()); option != "" {
			note("ts-goose does not support " + strings.TrimPrefix(option, "--") + ", which " + name.AsString() + " asks for")
			return nil, 1
		}
	}
	if options := config.CompilerOptions(); (options.Incremental.IsTrue() || options.Composite.IsTrue()) && !options.NoEmit.IsTrue() && !compiler.IsWorker() {
		note("ts-goose does not write .tsbuildinfo files")
	}
	compilerHost := compiler.NewCachedFSCompilerHost(fs, bundled.LibPath(), cache, func(*diagnostics.Message, ...any) {})
	program, err := compiler.NewProgram(ctx, compiler.ProgramOptions{Config: config, Host: compilerHost})
	if err != nil {
		return nil, 6
	}
	return program, 0
}

// note says something that upstream does not. The cache holds only standard output, so it must not repeat this run.
func note(text string) {
	host.WriteStderr(text + "\n")
	checkcache.Forget()
}

// unsupported returns the first thing that was asked for and that this program leaves out, so that it is not mistaken
// for done.
func unsupported(args []string, options *core.CompilerOptions) string {
	if len(args) > 0 && (args[0] == "-b" || args[0] == "--b" || args[0] == "-build" || args[0] == "--build") {
		return "--build"
	}
	for _, option := range []struct {
		name string
		set  bool
	}{
		{"--watch", options.Watch.IsTrue()},
		{"--init", options.Init.IsTrue()},
		{"--help", options.Help.IsTrue()},
		{"--all", options.All.IsTrue()},
		{"--showConfig", options.ShowConfig.IsTrue()},
		{"--explainFiles", options.ExplainFiles.IsTrue()},
		{"--traceResolution", options.TraceResolution.IsTrue()},
		{"--diagnostics", options.Diagnostics.IsTrue()},
		{"--extendedDiagnostics", options.ExtendedDiagnostics.IsTrue()},
		{"--generateTrace", options.GenerateTrace != ""},
		{"--pprofDir", options.PprofDir != ""},
	} {
		if option.set {
			return option.name
		}
	}
	return ""
}

// defaultIsPretty is upstream's choice when no option asks for colors.
func defaultIsPretty() bool {
	if color, ok := host.Getenv("FORCE_COLOR"); ok {
		return color == "" || color == "1" || color == "2" || color == "3" || color == "true"
	}
	if off, _ := host.Getenv("NO_COLOR"); off != "" {
		return false
	}
	if term, _ := host.Getenv("TERM"); term == "dumb" {
		return false
	}
	return host.IsTerminal()
}
