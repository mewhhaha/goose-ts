// Command goosetsc is the part of tsc that ts-goose translates: load a project, check it and emit it.
package main

import (
	"strings"

	"github.com/microsoft/TypeScript/tsc/internal/ast"
	"github.com/microsoft/TypeScript/tsc/internal/bundled"
	"github.com/microsoft/TypeScript/tsc/internal/checkcache"
	"github.com/microsoft/TypeScript/tsc/internal/compiler"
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
		cache = checkcache.Open(args[1], args[2:])
		args = args[2:]
		if output, code, ok := cache.Find(); ok {
			host.WriteStdout(output)
			host.Exit(code)
		}
	}
	var output strings.Builder
	code := run(args, &output)
	if compiler.IsWorker() {
		if cache.Changed() {
			host.Exit(compiler.WorkerFoundInput)
		}
		host.Exit(0)
	}
	host.WriteStdout(output.String())
	if cache != nil && compiler.WaitWorkers() {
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
	report := func(d *ast.Diagnostic) {
		diagnosticwriter.WriteFormatDiagnostic(output, diagnosticwriter.WrapASTDiagnostic(d), format)
	}
	if len(command.Errors) > 0 {
		for _, d := range command.Errors {
			report(d)
		}
		return 1
	}
	config := command
	cache := &tsc.ExtendedConfigCache{}
	if project := command.CompilerOptions().Project; project != "" {
		var name tspath.RootedFilePath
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
		parsed, errors := tsoptions.GetParsedCommandLineOfConfigFilePath(name, fs.CaseSensitivity().PathKey(tspath.RootedPath(name)), command.CompilerOptions(), nil, tsoptions.NewDefaultParseConfigHost(fs), cache)
		if len(errors) != 0 {
			for _, d := range errors {
				report(d)
			}
			return 2
		}
		config = parsed
	}
	compilerHost := compiler.NewCachedFSCompilerHost(fs, bundled.LibPath(), cache, func(*diagnostics.Message, ...any) {})
	program, err := compiler.NewProgram(ctx, compiler.ProgramOptions{Config: config, Host: compilerHost})
	if err != nil {
		return 6
	}
	all := compiler.GetDiagnosticsOfAnyProgram(ctx, program, nil, false, program.GetBindDiagnostics, program.GetSemanticDiagnostics)
	emit := program.Emit(ctx, compiler.EmitOptions{})
	if emit != nil {
		all = append(all, emit.Diagnostics...)
	}
	all = compiler.SortAndDeduplicateDiagnostics(all)
	for _, d := range all {
		report(d)
	}
	if len(all) == 0 {
		return 0
	}
	if emit != nil && emit.EmitSkipped {
		return 1
	}
	return 2
}
