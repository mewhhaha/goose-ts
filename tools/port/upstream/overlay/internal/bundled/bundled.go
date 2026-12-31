// Package bundled provides access to files bundled with TypeScript.
package bundled

import (
	"strings"

	"github.com/microsoft/TypeScript/tsc/internal/goosert/libs"
	"github.com/microsoft/TypeScript/tsc/internal/tspath"
	"github.com/microsoft/TypeScript/tsc/internal/vfs"
)

const scheme = "bundled:///"

// LibPath returns the path to the directory containing the bundled lib.d.ts files.
func LibPath() tspath.RootedDirectoryPath {
	return tspath.RootedDirectoryPathFromNormalized(scheme + "libs")
}

// WrapFS returns an FS which redirects embedded paths to the embedded file system.
func WrapFS(fs vfs.FS) vfs.FS { return &wrappedFS{fs: fs} }

type wrappedFS struct {
	fs vfs.FS
}

func library(rest string) (string, bool) {
	name, ok := strings.CutPrefix(rest, "libs/")
	if !ok {
		return "", false
	}
	return libs.Lookup(name)
}

func (vfs *wrappedFS) HasOwnDirCache() bool {
	if oc, ok := vfs.fs.(interface{ HasOwnDirCache() bool }); ok {
		return oc.HasOwnDirCache()
	}
	return false
}

func (vfs *wrappedFS) ClearCache() {
	if cc, ok := vfs.fs.(interface{ ClearCache() }); ok {
		cc.ClearCache()
	}
}

func (vfs *wrappedFS) CaseSensitivity() tspath.CaseSensitivity {
	return vfs.fs.CaseSensitivity()
}

func (vfs *wrappedFS) FileExists(path tspath.RootedFilePath) bool {
	if rest, ok := strings.CutPrefix(path.AsString(), scheme); ok {
		_, ok := library(rest)
		return ok
	}
	return vfs.fs.FileExists(path)
}

func (vfs *wrappedFS) ReadFile(path tspath.RootedFilePath) (contents string, ok bool) {
	if rest, ok := strings.CutPrefix(path.AsString(), scheme); ok {
		return library(rest)
	}
	return vfs.fs.ReadFile(path)
}

func (vfs *wrappedFS) DirectoryExists(path tspath.RootedDirectoryPath) bool {
	if rest, ok := strings.CutPrefix(path.AsString(), scheme); ok {
		return rest == "libs"
	}
	return vfs.fs.DirectoryExists(path)
}

func (vfs *wrappedFS) GetAccessibleEntries(path tspath.RootedDirectoryPath) (result vfs.Entries) {
	if rest, ok := strings.CutPrefix(path.AsString(), scheme); ok {
		if rest == "" {
			result.Directories = []string{"libs"}
		} else if rest == "libs" {
			result.Files = libs.Names()
		}
		return result
	}
	return vfs.fs.GetAccessibleEntries(path)
}

func (vfs *wrappedFS) Realpath(path tspath.RootedPath) tspath.RootedPath {
	if strings.HasPrefix(path.AsString(), scheme) {
		return path
	}
	return vfs.fs.Realpath(path)
}

func (vfs *wrappedFS) WriteFile(path tspath.RootedFilePath, data string) error {
	if strings.HasPrefix(path.AsString(), scheme) {
		panic("cannot write to embedded file system")
	}
	return vfs.fs.WriteFile(path, data)
}
