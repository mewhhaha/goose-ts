// Package osvfs is the real file system, reached through goosert/host.
package osvfs

import (
	"errors"
	"slices"
	"strings"
	"unicode"
	"unicode/utf16"

	"github.com/microsoft/TypeScript/tsc/internal/checkcache"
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
	if swapped := swapCase(directory); swapped != directory && checkcache.IsDir(swapped) {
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
	data, ok := checkcache.ReadFile(path.AsString())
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
	return !nativepath.IsNetworkPath(path.AsString()) && checkcache.IsDir(path.AsString())
}

func (fs *osFS) FileExists(path tspath.RootedFilePath) bool {
	return !nativepath.IsNetworkPath(path.AsString()) && checkcache.FileExists(path.AsString())
}

func (fs *osFS) GetAccessibleEntries(path tspath.RootedDirectoryPath) (entries vfs.Entries) {
	if nativepath.IsNetworkPath(path.AsString()) {
		return entries
	}
	// The cache needs a question for each name.
	if checkcache.Active() == nil {
		if kinds, ok := host.ListKinds(path.AsString()); ok {
			return entriesOfKinds(path, kinds)
		}
	}
	names, _ := checkcache.ListDir(path.AsString())
	slices.Sort(names)
	for _, name := range names {
		child := path.ResolveFile(name).AsString()
		// Most are files, and those need one question then.
		if checkcache.FileExists(child) {
			entries.Files = append(entries.Files, name)
		} else if checkcache.IsDir(child) {
			entries.Directories = append(entries.Directories, name)
		}
	}
	return entries
}

// entriesOfKinds sorts what host.ListKinds returned.
func entriesOfKinds(path tspath.RootedDirectoryPath, kinds []string) (entries vfs.Entries) {
	for _, line := range kinds {
		kind, name := line[0], line[1:]
		if kind == '?' {
			child := path.ResolveFile(name).AsString()
			if host.FileExists(child) {
				kind = 'f'
			} else if host.IsDir(child) {
				kind = 'd'
			}
		}
		if kind == 'f' {
			entries.Files = append(entries.Files, name)
		} else if kind == 'd' {
			entries.Directories = append(entries.Directories, name)
		}
	}
	slices.Sort(entries.Files)
	slices.Sort(entries.Directories)
	return entries
}

func (fs *osFS) Realpath(path tspath.RootedPath) tspath.RootedPath {
	if nativepath.IsNetworkPath(path.AsString()) {
		return path
	}
	resolved, ok := checkcache.Realpath(path.AsString())
	if !ok || nativepath.IsNetworkPath(resolved) {
		return path
	}
	return tspath.RootedPathFromAbsolute(resolved)
}

func (fs *osFS) WriteFile(path tspath.RootedFilePath, content string) error {
	name := path.AsString()
	if nativepath.IsNetworkPath(name) {
		return errNetworkPath
	}
	if checkcache.WriteFile(name, content) {
		return nil
	}
	directory := path.Directory().AsString()
	if !host.MakeDir(directory) {
		return errors.New("mkdir " + directory + ": permission denied")
	}
	if checkcache.WriteFile(name, content) {
		return nil
	}
	if checkcache.IsDir(name) {
		return errors.New("open " + name + ": is a directory")
	}
	return errors.New("open " + name + ": permission denied")
}
