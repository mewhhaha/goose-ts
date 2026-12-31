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
	fileFallback    map[string]bool
	dirFallback     map[string]bool
	realpathCache   map[string]string
	lastDir         string
	lastEntries     map[string]byte
	lastMissing     string
}

func (fs *osFS) canCacheDirs() bool {
	return fs.caseSensitivity == tspath.CaseSensitive && checkcache.Active() == nil && !host.IsCommon()
}

func (fs *osFS) HasOwnDirCache() bool {
	return fs.canCacheDirs()
}

func (fs *osFS) ClearCache() {
	clear(fs.dirKnown)
	clear(fs.dirMissing)
	clear(fs.dirSkip)
	clear(fs.dirProbes)
	clear(fs.fileFallback)
	clear(fs.dirFallback)
	clear(fs.realpathCache)
	fs.lastDir = ""
	fs.lastEntries = nil
	fs.lastMissing = ""
}

func resolveEntryKind(entries map[string]byte, dir string, base string) byte {
	full := dir + "/" + base
	if dir == "/" {
		full = "/" + base
	}
	var resolved byte = 'X'
	switch host.PathKind(full) {
	case 'f':
		resolved = 'F'
	case 'd':
		resolved = 'D'
	}
	entries[base] = resolved
	return resolved
}

func matchEntryKind(k byte, wantDir bool) uint8 {
	if wantDir {
		if k == 'd' || k == 'D' {
			return 2
		}
		return 1
	}
	if k == 'f' || k == 'F' {
		return 2
	}
	return 1
}

// probeDir returns 0 (unknown/fallback to stat), 1 (definitely false), or 2 (definitely true).
func (fs *osFS) probeDir(dir string, base string, wantDir bool) uint8 {
	if fs.lastMissing != "" && dir == fs.lastMissing {
		return 1
	}
	if fs.lastEntries != nil && dir == fs.lastDir {
		k, found := fs.lastEntries[base]
		if !found {
			return 1
		}
		if k == '?' {
			k = resolveEntryKind(fs.lastEntries, dir, base)
		}
		return matchEntryKind(k, wantDir)
	}
	if fs.dirMissing != nil && fs.dirMissing[dir] {
		fs.lastMissing = dir
		return 1
	}
	if fs.dirKnown != nil {
		if entries, ok := fs.dirKnown[dir]; ok {
			fs.lastDir = dir
			fs.lastEntries = entries
			k, found := entries[base]
			if !found {
				return 1
			}
			if k == '?' {
				k = resolveEntryKind(entries, dir, base)
			}
			return matchEntryKind(k, wantDir)
		}
	}
	if fs.dirSkip != nil && fs.dirSkip[dir] {
		return 0
	}
	if parent, dirBase, ok := splitDirBase(dir); ok {
		if (fs.lastMissing != "" && parent == fs.lastMissing) || (fs.dirMissing != nil && fs.dirMissing[parent]) {
			if fs.dirMissing == nil {
				fs.dirMissing = make(map[string]bool, 128)
			}
			fs.dirMissing[dir] = true
			fs.lastMissing = dir
			return 1
		}
		var pEntries map[string]byte
		if fs.lastEntries != nil && parent == fs.lastDir {
			pEntries = fs.lastEntries
		} else if fs.dirKnown != nil {
			pEntries = fs.dirKnown[parent]
		}
		if pEntries != nil {
			pk, found := pEntries[dirBase]
			if !found || pk == 'f' || pk == 'F' || pk == 'X' {
				if fs.dirMissing == nil {
					fs.dirMissing = make(map[string]bool, 128)
				}
				fs.dirMissing[dir] = true
				fs.lastMissing = dir
				return 1
			}
		}
	}
	if fs.dirProbes == nil {
		fs.dirProbes = make(map[string]uint8, 256)
	}
	n := fs.dirProbes[dir] + 1
	fs.dirProbes[dir] = n
	if n < 2 {
		return 0
	}
	kinds, status := host.ListKindsProbe(dir)
	if status <= 0 {
		if status == 0 {
			if fs.dirMissing == nil {
				fs.dirMissing = make(map[string]bool, 128)
			}
			fs.dirMissing[dir] = true
			fs.lastMissing = dir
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
	fs.lastDir = dir
	fs.lastEntries = entries
	k, found := entries[base]
	if !found {
		return 1
	}
	if k == '?' {
		k = resolveEntryKind(entries, dir, base)
	}
	return matchEntryKind(k, wantDir)
}

func (fs *osFS) invalidateDir(dir string) {
	if fs.dirKnown != nil {
		delete(fs.dirKnown, dir)
	}
	if fs.dirMissing != nil {
		clear(fs.dirMissing)
	}
	if fs.fileFallback != nil {
		clear(fs.fileFallback)
	}
	if fs.dirFallback != nil {
		clear(fs.dirFallback)
	}
	if fs.realpathCache != nil {
		clear(fs.realpathCache)
	}
	if fs.lastDir == dir {
		fs.lastDir = ""
		fs.lastEntries = nil
	}
	if fs.lastMissing == dir {
		fs.lastMissing = ""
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
		if fs.dirFallback != nil {
			if v, ok := fs.dirFallback[s]; ok {
				return v
			}
		}
		ok := host.IsDir(s)
		if !ok {
			if fs.dirMissing == nil {
				fs.dirMissing = make(map[string]bool, 128)
			}
			fs.dirMissing[s] = true
			fs.lastMissing = s
		} else {
			if fs.dirFallback == nil {
				fs.dirFallback = make(map[string]bool, 64)
			}
			fs.dirFallback[s] = true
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
		if fs.fileFallback != nil {
			if v, ok := fs.fileFallback[s]; ok {
				return v
			}
		}
		ok := host.FileExists(s)
		if fs.fileFallback == nil {
			fs.fileFallback = make(map[string]bool, 128)
		}
		fs.fileFallback[s] = ok
		return ok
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
			var dirMap map[string]byte
			if fs.canCacheDirs() && len(kinds) <= 4096 {
				if fs.dirKnown == nil {
					fs.dirKnown = make(map[string]map[string]byte, 256)
				}
				if existing, exists := fs.dirKnown[dir]; !exists {
					m := make(map[string]byte, len(kinds))
					for _, line := range kinds {
						m[line[1:]] = line[0]
					}
					fs.dirKnown[dir] = m
					dirMap = m
				} else {
					dirMap = existing
				}
			}
			return entriesOfKinds(path, kinds, dirMap)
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
func entriesOfKinds(path tspath.RootedDirectoryPath, kinds []string, dirMap map[string]byte) (entries vfs.Entries) {
	var unknowns []string
	for _, line := range kinds {
		kind, name := line[0], line[1:]
		if kind == '?' {
			unknowns = append(unknowns, name)
		} else if kind == 'f' {
			entries.Files = append(entries.Files, name)
		} else if kind == 'd' {
			entries.Directories = append(entries.Directories, name)
		}
	}
	if len(unknowns) >= 4 {
		dir := path.AsString()
		prefix := dir + "/"
		if dir == "/" {
			prefix = "/"
		}
		var b strings.Builder
		b.Grow(len(unknowns) * (len(prefix) + 24))
		starts := make([]int, len(unknowns))
		for i, name := range unknowns {
			starts[i] = b.Len() + 1
			b.WriteString(prefix)
			b.WriteString(name)
			b.WriteByte(0)
		}
		if stats, ok := host.StatAll(b.String(), starts); ok && len(stats) == len(unknowns)*48 {
			for i, name := range unknowns {
				off := i * 48
				mode := uint32(stats[off]) | uint32(stats[off+1])<<8 | uint32(stats[off+2])<<16 | uint32(stats[off+3])<<24
				var kind byte
				switch mode & 0xf000 {
				case 0x8000:
					kind = 'f'
					entries.Files = append(entries.Files, name)
				case 0x4000:
					kind = 'd'
					entries.Directories = append(entries.Directories, name)
				}
				if dirMap != nil {
					switch kind {
					case 'f':
						dirMap[name] = 'F'
					case 'd':
						dirMap[name] = 'D'
					default:
						dirMap[name] = 'X'
					}
				}
			}
			unknowns = nil
		}
	}
	for _, name := range unknowns {
		child := path.ResolveFile(name).AsString()
		kind := host.PathKind(child)
		if dirMap != nil {
			switch kind {
			case 'f':
				dirMap[name] = 'F'
			case 'd':
				dirMap[name] = 'D'
			default:
				dirMap[name] = 'X'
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
		if hasDir {
			var entries map[string]byte
			if fs.lastEntries != nil && dir == fs.lastDir {
				entries = fs.lastEntries
			} else if fs.dirKnown != nil {
				entries = fs.dirKnown[dir]
			}
			if entries != nil {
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
				for len(p) > 1 {
					if _, exists := fs.realpathCache[p]; exists {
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
