// Package osvfs is the real file system, reached through goosert/host.
package osvfs

import (
	"errors"
	"slices"
	"strings"
	"unicode"
	"unicode/utf16"

	"github.com/microsoft/TypeScript/tsc/internal/goosert/host"
	"github.com/microsoft/TypeScript/tsc/internal/nativepath"
	"github.com/microsoft/TypeScript/tsc/internal/tspath"
	"github.com/microsoft/TypeScript/tsc/internal/vfs"
)

// FS creates a new FS from the OS file system.
func FS() vfs.FS {
	fs := &osFS{caseSensitivity: tspath.CaseSensitive}
	// Upstream looks for its own executable under a different case. The working directory serves as well.
	directory := host.Getwd()
	if swapped := swapCase(directory); swapped != directory && host.IsDir(swapped) {
		fs.caseSensitivity = tspath.CaseInsensitive
	}
	return fs
}

type osFS struct {
	caseSensitivity tspath.CaseSensitivity
}

func (fs *osFS) CaseSensitivity() tspath.CaseSensitivity { return fs.caseSensitivity }

// Convert all lowercase chars to uppercase, and vice-versa
func swapCase(str string) string {
	return strings.Map(func(r rune) rune {
		if upper := unicode.ToUpper(r); upper != r {
			return upper
		}
		return unicode.ToLower(r)
	}, str)
}

// errNetworkPath is returned when writing to a path that refers to a network
// location. Such paths are never accessed; see [nativepath.IsNetworkPath].
var errNetworkPath = errors.New("network paths are not supported")

func (fs *osFS) ReadFile(path tspath.RootedFilePath) (contents string, ok bool) {
	if nativepath.IsNetworkPath(path.AsString()) {
		return "", false
	}
	data, ok := host.ReadFile(path.AsString())
	if !ok {
		return "", false
	}
	return decodeBytes(data), true
}

func decodeBytes(s string) string {
	if len(s) >= 2 && s[0] == 0xFF && s[1] == 0xFE {
		return decodeUtf16(s[2:], 0, 1)
	}
	if len(s) >= 2 && s[0] == 0xFE && s[1] == 0xFF {
		return decodeUtf16(s[2:], 1, 0)
	}
	if len(s) >= 3 && s[0] == 0xEF && s[1] == 0xBB && s[2] == 0xBF {
		return s[3:]
	}
	return s
}

func decodeUtf16(s string, low, high int) string {
	units := make([]uint16, len(s)/2)
	for i := range units {
		units[i] = uint16(s[2*i+low]) | uint16(s[2*i+high])<<8
	}
	return string(utf16.Decode(units))
}

func (fs *osFS) DirectoryExists(path tspath.RootedDirectoryPath) bool {
	return !nativepath.IsNetworkPath(path.AsString()) && host.IsDir(path.AsString())
}

func (fs *osFS) FileExists(path tspath.RootedFilePath) bool {
	return !nativepath.IsNetworkPath(path.AsString()) && host.FileExists(path.AsString())
}

func (fs *osFS) GetAccessibleEntries(path tspath.RootedDirectoryPath) (entries vfs.Entries) {
	if nativepath.IsNetworkPath(path.AsString()) {
		return entries
	}
	names, _ := host.ListDir(path.AsString())
	slices.Sort(names)
	for _, name := range names {
		child := path.ResolveFile(name).AsString()
		if host.IsDir(child) {
			entries.Directories = append(entries.Directories, name)
		} else if host.FileExists(child) {
			entries.Files = append(entries.Files, name)
		}
	}
	return entries
}

func (fs *osFS) Realpath(path tspath.RootedPath) tspath.RootedPath {
	if nativepath.IsNetworkPath(path.AsString()) {
		return path
	}
	resolved, ok := host.Realpath(path.AsString())
	if !ok || nativepath.IsNetworkPath(resolved) {
		return path
	}
	return tspath.RootedPathFromAbsolute(resolved)
}

func makeDirs(directory string) bool {
	if host.MakeDir(directory) {
		return true
	}
	parent := strings.LastIndexByte(directory, '/')
	return parent > 0 && makeDirs(directory[:parent]) && host.MakeDir(directory)
}

func (fs *osFS) WriteFile(path tspath.RootedFilePath, content string) error {
	name := path.AsString()
	if nativepath.IsNetworkPath(name) {
		return errNetworkPath
	}
	if host.WriteFile(name, content) {
		return nil
	}
	directory := path.Directory().AsString()
	if !makeDirs(directory) {
		return errors.New("mkdir " + directory + ": permission denied")
	}
	if host.WriteFile(name, content) {
		return nil
	}
	if host.IsDir(name) {
		return errors.New("open " + name + ": is a directory")
	}
	return errors.New("open " + name + ": permission denied")
}
