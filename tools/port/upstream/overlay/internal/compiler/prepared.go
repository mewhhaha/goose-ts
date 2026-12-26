package compiler

import (
	"strconv"
	"strings"

	"github.com/microsoft/TypeScript/tsc/internal/ast"
	"github.com/microsoft/TypeScript/tsc/internal/binder"
	"github.com/microsoft/TypeScript/tsc/internal/core"
	"github.com/microsoft/TypeScript/tsc/internal/goosert/context"
	"github.com/microsoft/TypeScript/tsc/internal/goosert/host"
	"github.com/microsoft/TypeScript/tsc/internal/goosert/libs"
	"github.com/microsoft/TypeScript/tsc/internal/parser"
	"github.com/microsoft/TypeScript/tsc/internal/tsoptions"
	"github.com/microsoft/TypeScript/tsc/internal/tspath"
	"github.com/microsoft/TypeScript/tsc/internal/vfs"
)

var (
	// preparedFiles holds library files that were parsed and bound when the program image was made. The key is
	// everything besides the text that a parse depends on; no compiler option is part of it for a declaration file.
	// Binding takes no options, and upstream's language service also shares bound files between programs with different
	// options.
	preparedFiles map[ast.SourceFileParseOptions]*ast.SourceFile
	// preparedNames maps each prepared file to its position in the library.
	preparedNames map[*ast.SourceFile]int
	// libraryGlobals has every name that some library file declares globally.
	libraryGlobals map[string]bool
	// cleanLibraries has the libraryKey of programs that consist only of library files and have no errors.
	cleanLibraries map[string]bool
)

func isPrepared(file *ast.SourceFile) bool {
	_, ok := preparedNames[file]
	return ok
}

// PrepareLibrary parses and binds every library file, and checks the usual combinations of them.
func PrepareLibrary(fs vfs.FS, directory tspath.RootedDirectoryPath) {
	preparedFiles = make(map[ast.SourceFileParseOptions]*ast.SourceFile)
	preparedNames = make(map[*ast.SourceFile]int)
	libraryGlobals = make(map[string]bool)
	cleanLibraries = make(map[string]bool)
	for i, name := range libs.Names() {
		path := directory.ResolveFile(name)
		text, ok := fs.ReadFile(path)
		if !ok {
			continue
		}
		file := prepareFile(fs, path, text)
		preparedNames[file] = i
		for name := range file.Locals.All() {
			libraryGlobals[name] = true
		}
	}

	// A program needs a file to have a library. This one is empty.
	root := directory.ResolveFile("goose-empty.d.ts")
	prepareFile(fs, root, "")
	var children []int
	for _, target := range []core.ScriptTarget{core.ScriptTargetNone, core.ScriptTargetES5, core.ScriptTargetES2015, core.ScriptTargetES2016, core.ScriptTargetES2017, core.ScriptTargetES2018, core.ScriptTargetES2019, core.ScriptTargetES2020, core.ScriptTargetES2021, core.ScriptTargetES2022, core.ScriptTargetES2023, core.ScriptTargetES2024, core.ScriptTargetES2025, core.ScriptTargetESNext} {
		for _, strict := range []core.Tristate{core.TSTrue, core.TSFalse} {
			for _, lib := range []string{"", "lib.esnext.d.ts"} {
				options := &core.CompilerOptions{Target: target, Strict: strict, SingleThreaded: core.TSTrue, NoEmit: core.TSTrue}
				if lib != "" {
					options.Lib = []string{lib}
				}
				// Each check runs in its own process, so that the image does not keep what it made.
				handle := host.Fork()
				if handle == 0 {
					host.Send(0, checkLibrary(fs, directory, root, options))
					host.Exit(0)
				}
				if handle > 0 {
					children = append(children, handle)
				}
			}
		}
	}
	for _, child := range children {
		if key, ok := host.Receive(child); ok && key != "" {
			cleanLibraries[key] = true
		}
	}
	for opts := range preparedFiles {
		if opts.FileName == root {
			delete(preparedFiles, opts)
			break
		}
	}
}

func prepareFile(fs vfs.FS, path tspath.RootedFilePath, text string) *ast.SourceFile {
	opts := ast.SourceFileParseOptions{FileName: path, PathKey: fs.CaseSensitivity().PathKey(tspath.RootedPath(path))}
	file := parser.ParseSourceFile(opts, text, core.EnsureScriptKindFromFileName(path))
	binder.BindSourceFile(file)
	preparedFiles[opts] = file
	return file
}

// checkLibrary returns the key of a program that has only library files, or "" if it has errors.
func checkLibrary(fs vfs.FS, directory tspath.RootedDirectoryPath, root tspath.RootedFilePath, options *core.CompilerOptions) string {
	ctx := context.Background()
	compilerHost := NewCachedFSCompilerHost(fs, directory, nil, nil)
	config := tsoptions.NewParsedCommandLine(options, []tspath.RootedFilePath{root}, nil, directory, fs.CaseSensitivity())
	program, err := NewProgram(ctx, ProgramOptions{Config: config, Host: compilerHost})
	if err != nil || len(program.GetSemanticDiagnostics(ctx, nil)) > 0 || len(program.GetGlobalDiagnostics(ctx)) > 0 {
		return ""
	}
	return program.libraryKey()
}

// libraryKey names the library files of a program, in order, and the options that can change what a checker reports in
// them. They are ambient scripts without imports, so options about modules, JavaScript, JSX, emit, statements and
// unused declarations have no effect there.
func (p *Program) libraryKey() string {
	var key strings.Builder
	for _, file := range p.files {
		if name, ok := preparedNames[file]; ok {
			key.WriteString(strconv.Itoa(name))
			key.WriteByte(' ')
		}
	}
	o := p.Options()
	key.WriteString(strconv.Itoa(int(o.GetEmitScriptTarget())))
	for _, value := range []bool{
		o.GetStrictOptionValue(o.NoImplicitAny), o.GetStrictOptionValue(o.NoImplicitThis),
		o.GetStrictOptionValue(o.StrictBindCallApply), o.GetStrictOptionValue(o.StrictBuiltinIteratorReturn),
		o.GetStrictOptionValue(o.StrictFunctionTypes), o.GetStrictOptionValue(o.StrictNullChecks),
		o.GetStrictOptionValue(o.StrictPropertyInitialization), o.GetStrictOptionValue(o.UseUnknownInCatchVariables),
		o.ErasableSyntaxOnly.IsTrue(), o.ExactOptionalPropertyTypes.IsTrue(), o.GetIsolatedModules(),
		o.NoImplicitOverride.IsTrue(), o.NoPropertyAccessFromIndexSignature.IsTrue(), o.NoUncheckedIndexedAccess.IsTrue(),
		o.ShouldPreserveConstEnums(), o.VerbatimModuleSyntax.IsTrue(),
	} {
		if value {
			key.WriteString(" 1")
		} else {
			key.WriteString(" 0")
		}
	}
	return key.String()
}

// hasCleanLibrary reports whether checking the prepared library files of this program would find nothing. That was
// tried for the same files and options without other files, so the others must not change what a name in the library
// means: they add no global that any library file declares, and no global augmentation.
func (p *Program) hasCleanLibrary() bool {
	if len(cleanLibraries) == 0 || !cleanLibraries[p.libraryKey()] {
		return false
	}
	for i, file := range p.files {
		if isPrepared(file) || p.AddsNothing(i) {
			continue
		}
		if ast.IsSourceFileJS(file) {
			return false
		}
		for _, name := range file.ModuleAugmentations {
			if ast.IsGlobalScopeAugmentation(name.Parent) {
				return false
			}
		}
		if !ast.IsExternalOrCommonJSModule(file) && !addsOnlyNewGlobals(file.Locals) || !addsOnlyNewGlobals(file.GlobalExports) {
			return false
		}
	}
	return true
}

func addsOnlyNewGlobals(symbols ast.SymbolTable) bool {
	for name := range symbols.All() {
		if libraryGlobals[name] || name == "undefined" || name == "globalThis" {
			return false
		}
	}
	return true
}
