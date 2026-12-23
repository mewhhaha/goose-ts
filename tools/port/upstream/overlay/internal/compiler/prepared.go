package compiler

import (
	"github.com/microsoft/TypeScript/tsc/internal/ast"
	"github.com/microsoft/TypeScript/tsc/internal/binder"
	"github.com/microsoft/TypeScript/tsc/internal/core"
	"github.com/microsoft/TypeScript/tsc/internal/goosert/libs"
	"github.com/microsoft/TypeScript/tsc/internal/parser"
	"github.com/microsoft/TypeScript/tsc/internal/tspath"
	"github.com/microsoft/TypeScript/tsc/internal/vfs"
)

// preparedFiles holds library files that were parsed and bound when the program image was made. The key is everything
// besides the text that a parse depends on; no compiler option is part of it for a declaration file. Binding takes no
// options, and upstream's language service also shares bound files between programs with different options.
var preparedFiles map[ast.SourceFileParseOptions]*ast.SourceFile

// PrepareLibrary parses and binds every library file.
func PrepareLibrary(fs vfs.FS, directory tspath.RootedDirectoryPath) {
	preparedFiles = make(map[ast.SourceFileParseOptions]*ast.SourceFile)
	for _, name := range libs.Names() {
		path := directory.ResolveFile(name)
		text, ok := fs.ReadFile(path)
		if !ok {
			continue
		}
		opts := ast.SourceFileParseOptions{FileName: path, PathKey: fs.CaseSensitivity().PathKey(tspath.RootedPath(path))}
		file := parser.ParseSourceFile(opts, text, core.EnsureScriptKindFromFileName(path))
		binder.BindSourceFile(file)
		preparedFiles[opts] = file
	}
}
