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

// Resume is the program after initialization. An executable written by host.Snapshot starts here.
func Resume() {
	args := host.Args()
	var cache *checkcache.Cache
	if len(args) >= 2 && args[0] == "--check-cache" {
		directory := args[1]
		args = args[2:]
		// Colors depend on the terminal, so they are part of what a run asks for.
		key := []string{strconv.FormatBool(defaultIsPretty())}
		cache = checkcache.Open(directory, append(key, args...))
		if output, code, ok := cache.Find(); ok {
			host.WriteStdout(output)
			host.Exit(code)
		}
	}
	var output strings.Builder
	code := run(args, &output)
	if compiler.IsWorker() {
		if cache != nil {
			host.Send(0, cache.Added())
		}
		host.Exit(0)
	}
	host.WriteStdout(output.String())
	if cache != nil && compiler.JoinWorkers(cache) {
		cache.Store(output.String(), code)
	}
	host.Exit(code)
}

func run(args []string, output *strings.Builder) int {
	ctx := context.Background()
	cwd := tspath.RootedDirectoryPathFromAbsolute(host.Getwd())
	fs := bundled.WrapFS(osvfs.FS())
	command := tsoptions.ParseCommandLine(args, fs, cwd)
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
	if option := unsupported(args, command.CompilerOptions()); option != "" {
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
	config := command
	cache := &tsc.ExtendedConfigCache{}
	var name tspath.RootedFilePath
	if project := command.CompilerOptions().Project; project != "" {
		if len(command.FileNames()) != 0 {
			report(ast.NewCompilerDiagnostic(diagnostics.Option_project_cannot_be_mixed_with_source_files_on_a_command_line))
			return 1
		}
		if directory := tspath.RootedDirectoryPathFromPath(project); fs.DirectoryExists(directory) {
			name = directory.ResolveFile("tsconfig.json")
			if !fs.FileExists(name) {
				report(ast.NewCompilerDiagnostic(diagnostics.Cannot_find_a_tsconfig_json_file_at_the_current_directory_Colon_0, name))
				return 1
			}
		} else {
			name = tspath.RootedFilePathFromPath(project)
			if !fs.FileExists(name) {
				report(ast.NewCompilerDiagnostic(diagnostics.The_specified_path_does_not_exist_Colon_0, project))
				return 1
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
				return 1
			}
		} else if !ok {
			note("ts-goose found no tsconfig.json here or in a parent directory, and no files were named")
			return 1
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
			return 2
		}
		config = parsed
		if option := unsupported(nil, config.CompilerOptions()); option != "" {
			note("ts-goose does not support " + strings.TrimPrefix(option, "--") + ", which " + name.AsString() + " asks for")
			return 1
		}
	}
	if options := config.CompilerOptions(); (options.Incremental.IsTrue() || options.Composite.IsTrue()) && !options.NoEmit.IsTrue() && !compiler.IsWorker() {
		note("ts-goose does not write .tsbuildinfo files")
	}
	compilerHost := compiler.NewCachedFSCompilerHost(fs, bundled.LibPath(), cache, func(*diagnostics.Message, ...any) {})
	program, err := compiler.NewProgram(ctx, compiler.ProgramOptions{Config: config, Host: compilerHost})
	if err != nil {
		return 6
	}
	all := compiler.GetDiagnosticsOfAnyProgram(ctx, program, nil, false, program.GetBindDiagnostics, program.GetSemanticDiagnostics)
	var emit *compiler.EmitResult
	if !config.CompilerOptions().ListFilesOnly.IsTrue() {
		emit = program.Emit(ctx, compiler.EmitOptions{})
	}
	if emit != nil {
		all = append(all, emit.Diagnostics...)
	}
	all = compiler.SortAndDeduplicateDiagnostics(all)
	for _, d := range all {
		report(d)
	}
	if emit != nil && config.CompilerOptions().ListEmittedFiles.IsTrue() {
		for _, file := range emit.EmittedFiles {
			output.WriteString("TSFILE: " + file.AsString() + "\n")
		}
	}
	if config.CompilerOptions().ListFiles.IsTrue() || config.CompilerOptions().ListFilesOnly.IsTrue() {
		for _, file := range program.GetSourceFiles() {
			output.WriteString(file.FileName().AsString() + "\n")
		}
	}
	if summary := config.CompilerOptions().Pretty; summary.IsTrue() || summary.IsUnknown() && defaultIsPretty() {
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
