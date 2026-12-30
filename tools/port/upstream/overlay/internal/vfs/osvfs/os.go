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
	dirKnown        map[string]map[string]byte
	dirMissing      map[string]bool
	dirSkip         map[string]bool
	dirProbes       map[string]uint8
	realpathCache   map[string]string
}

func (fs *osFS) canCacheDirs() bool {
	return fs.caseSensitivity == tspath.CaseSensitive && checkcache.Active() == nil && !host.IsCommon()
}

// probeDir returns 0 (unknown/fallback to stat), 1 (definitely false), or 2 (definitely true).
func (fs *osFS) probeDir(dir string, base string, wantDir bool) uint8 {
	if fs.dirMissing != nil && fs.dirMissing[dir] {
		return 1
	}
	if fs.dirKnown != nil {
		if entries, ok := fs.dirKnown[dir]; ok {
			k, found := entries[base]
			if !found {
				return 1
			}
			if k == '?' {
				return 0
			}
			if wantDir {
				if k == 'd' {
					return 2
				}
				return 1
			}
			if k == 'f' {
				return 2
			}
			return 1
		}
	}
	if fs.dirSkip != nil && fs.dirSkip[dir] {
		return 0
	}
	if fs.dirProbes == nil {
		fs.dirProbes = make(map[string]uint8, 256)
	}
	n := fs.dirProbes[dir] + 1
	fs.dirProbes[dir] = n
	if n < 2 {
		return 0
	}
	kinds, ok := host.ListKindsSmall(dir)
	if !ok {
		if !host.IsDir(dir) {
			if fs.dirMissing == nil {
				fs.dirMissing = make(map[string]bool, 128)
			}
			fs.dirMissing[dir] = true
			return 1
		}
		if fs.dirSkip == nil {
			fs.dirSkip = make(map[string]bool, 64)
		}
		fs.dirSkip[dir] = true
		return 0
	}
	if fs.dirKnown == nil {
		fs.dirKnown = make(map[string]map[string]byte, 256)
	}
	entries := make(map[string]byte, len(kinds))
	for _, line := range kinds {
		entries[line[1:]] = line[0]
	}
	fs.dirKnown[dir] = entries
	k, found := entries[base]
	if !found {
		return 1
	}
	if k == '?' {
		return 0
	}
	if wantDir {
		if k == 'd' {
			return 2
		}
		return 1
	}
	if k == 'f' {
		return 2
	}
	return 1
}

func (fs *osFS) invalidateDir(dir string) {
	if fs.dirKnown != nil {
		delete(fs.dirKnown, dir)
	}
	if fs.dirMissing != nil {
		delete(fs.dirMissing, dir)
	}
	if fs.realpathCache != nil {
		clear(fs.realpathCache)
	}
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

func splitDirBase(s string) (string, string, bool) {
	if len(s) <= 1 {
		return "", "", false
	}
	if s[len(s)-1] == '/' {
		s = s[:len(s)-1]
	}
	i := strings.LastIndexByte(s, '/')
	if i < 0 || i+1 >= len(s) {
		return "", "", false
	}
	if i == 0 {
		return "/", s[1:], true
	}
	return s[:i], s[i+1:], true
}

func (fs *osFS) DirectoryExists(path tspath.RootedDirectoryPath) bool {
	s := path.AsString()
	if nativepath.IsNetworkPath(s) {
		return false
	}
	if fs.canCacheDirs() {
		if fs.dirMissing != nil && fs.dirMissing[s] {
			return false
		}
		if fs.dirKnown != nil {
			if _, ok := fs.dirKnown[s]; ok {
				return true
			}
		}
		if parent, base, ok := splitDirBase(s); ok {
			if r := fs.probeDir(parent, base, true); r != 0 {
				if r == 1 {
					if fs.dirMissing == nil {
						fs.dirMissing = make(map[string]bool, 128)
					}
					fs.dirMissing[s] = true
				}
				return r == 2
			}
		}
		ok := host.IsDir(s)
		if !ok {
			if fs.dirMissing == nil {
				fs.dirMissing = make(map[string]bool, 128)
			}
			fs.dirMissing[s] = true
		}
		return ok
	}
	return checkcache.IsDir(s)
}

func (fs *osFS) FileExists(path tspath.RootedFilePath) bool {
	s := path.AsString()
	if nativepath.IsNetworkPath(s) {
		return false
	}
	if fs.canCacheDirs() {
		if dir, base, ok := splitDirBase(s); ok {
			if r := fs.probeDir(dir, base, false); r != 0 {
				return r == 2
			}
		}
		return host.FileExists(s)
	}
	return checkcache.FileExists(s)
}

func (fs *osFS) GetAccessibleEntries(path tspath.RootedDirectoryPath) (entries vfs.Entries) {
	if nativepath.IsNetworkPath(path.AsString()) {
		return entries
	}
	// The cache needs a question for each name.
	if checkcache.Active() == nil {
		dir := path.AsString()
		if kinds, ok := host.ListKinds(dir); ok {
			if fs.canCacheDirs() && len(kinds) <= 256 {
				if fs.dirKnown == nil {
					fs.dirKnown = make(map[string]map[string]byte, 256)
				}
				if _, exists := fs.dirKnown[dir]; !exists {
					m := make(map[string]byte, len(kinds))
					for _, line := range kinds {
						m[line[1:]] = line[0]
					}
					fs.dirKnown[dir] = m
				}
			}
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
	s := path.AsString()
	if nativepath.IsNetworkPath(s) {
		return path
	}
	if fs.canCacheDirs() {
		if fs.realpathCache != nil {
			if r, ok := fs.realpathCache[s]; ok {
				return tspath.RootedPathFromAbsolute(r)
			}
		}
		dir, base, hasDir := splitDirBase(s)
		var baseKind byte
		if hasDir && fs.dirKnown != nil {
			if entries, ok := fs.dirKnown[dir]; ok {
				baseKind = entries[base]
				if baseKind == 'f' || baseKind == 'd' {
					var rdir string
					var ok bool
					if fs.realpathCache != nil {
						rdir, ok = fs.realpathCache[dir]
					}
					if !ok {
						rdir = fs.Realpath(tspath.RootedPathFromAbsolute(dir)).AsString()
					}
					joined := rdir + "/" + base
					if rdir == "/" {
						joined = "/" + base
					}
					if fs.realpathCache == nil {
						fs.realpathCache = make(map[string]string, 256)
					}
					fs.realpathCache[s] = joined
					return tspath.RootedPathFromAbsolute(joined)
				}
			}
		}
		resolved, ok := host.Realpath(s)
		if !ok || nativepath.IsNetworkPath(resolved) {
			return path
		}
		if fs.realpathCache == nil {
			fs.realpathCache = make(map[string]string, 256)
		}
		fs.realpathCache[s] = resolved
		if hasDir {
			if resolved == s {
				// Canonical path guarantees all ancestor directories are canonical too.
				p := dir
				for range 4 {
					if _, exists := fs.realpathCache[p]; exists || len(p) <= 1 {
						break
					}
					fs.realpathCache[p] = p
					var okp bool
					p, _, okp = splitDirBase(p)
					if !okp {
						break
					}
				}
			} else if (baseKind == 'f' || baseKind == 'd') && len(resolved) > len(base)+1 && resolved[len(resolved)-len(base)-1] == '/' && resolved[len(resolved)-len(base):] == base {
				fs.realpathCache[dir] = resolved[:len(resolved)-len(base)-1]
			}
		}
		return tspath.RootedPathFromAbsolute(resolved)
	}
	resolved, ok := checkcache.Realpath(s)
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
	fs.invalidateDir(path.Directory().AsString())
	if checkcache.WriteFile(name, content) {
		return nil
	}
	directory := path.Directory().AsString()
	if !host.MakeDir(directory) {
		return errors.New("mkdir " + directory + ": permission denied")
	}
	fs.invalidateDir(directory)
	if checkcache.WriteFile(name, content) {
		return nil
	}
	if checkcache.IsDir(name) {
		return errors.New("open " + name + ": is a directory")
	}
	return errors.New("open " + name + ": permission denied")
}
