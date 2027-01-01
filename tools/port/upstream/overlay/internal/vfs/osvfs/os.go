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

const (
	dirStateProbed1    uint8 = 1 // probed once, not yet listed
	dirStateKnown      uint8 = 2 // entries populated via ListKindsProbe / ListKinds
	dirStateMissing    uint8 = 3 // definitely not an existing directory
	dirStateSkip       uint8 = 4 // too large/unreadable for ListKindsProbe, dir existence unknown
	dirStateExists     uint8 = 5 // confirmed dir via host.IsDir fallback, not yet listed
	dirStateSkipExists uint8 = 6 // skip ListKindsProbe and confirmed dir via host.IsDir
)

type osDirEntry struct {
	state         uint8
	entries       map[string]byte
	cachedEntries *vfs.Entries
	realpath      string
}

var (
	probed1DirEntry    = &osDirEntry{state: dirStateProbed1}
	missingDirEntry    = &osDirEntry{state: dirStateMissing}
	skipDirEntry       = &osDirEntry{state: dirStateSkip}
	existsDirEntry     = &osDirEntry{state: dirStateExists}
	skipExistsDirEntry = &osDirEntry{state: dirStateSkipExists}
)

type osFS struct {
	caseSensitivity tspath.CaseSensitivity
	dirs            map[string]*osDirEntry
	fileFallback    map[string]bool
	realpathCache   map[string]string
	lastDir         string
	lastEntry       *osDirEntry
}

func isNetworkPathFast(s string) bool {
	return len(s) >= 2 && (s[0] == '/' && s[1] == '/' || s[0] == '\\') && nativepath.IsNetworkPath(s)
}

func (fs *osFS) canCacheDirs() bool {
	return fs.caseSensitivity == tspath.CaseSensitive && checkcache.Active() == nil && !host.IsCommon()
}

func (fs *osFS) HasOwnDirCache() bool {
	return fs.canCacheDirs()
}

func (fs *osFS) ClearCache() {
	clear(fs.dirs)
	clear(fs.fileFallback)
	clear(fs.realpathCache)
	fs.lastDir = ""
	fs.lastEntry = nil
}

func (fs *osFS) ensureDirs() {
	if fs.dirs == nil {
		fs.dirs = make(map[string]*osDirEntry, 256)
	}
}

func (fs *osFS) rememberDir(dir string, e *osDirEntry) {
	fs.lastDir = dir
	fs.lastEntry = e
}

func (fs *osFS) lookupDir(dir string) *osDirEntry {
	if fs.lastEntry != nil && fs.lastDir == dir {
		return fs.lastEntry
	}
	if fs.dirs != nil {
		if e := fs.dirs[dir]; e != nil {
			fs.lastDir = dir
			fs.lastEntry = e
			return e
		}
	}
	return nil
}

func (fs *osFS) setDir(dir string, e *osDirEntry) {
	fs.ensureDirs()
	fs.dirs[dir] = e
	fs.rememberDir(dir, e)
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
	e := fs.lookupDir(dir)
	if e != nil {
		switch e.state {
		case dirStateKnown:
			k, found := e.entries[base]
			if !found {
				return 1
			}
			if k == '?' {
				k = resolveEntryKind(e.entries, dir, base)
			}
			return matchEntryKind(k, wantDir)
		case dirStateMissing:
			return 1
		case dirStateSkip, dirStateSkipExists:
			return 0
		default:
			// dirStateProbed1 or dirStateExists: second probe triggers directory listing.
			kinds, status := host.ListKindsProbe(dir)
			if status <= 0 {
				if status == 0 {
					fs.setDir(dir, missingDirEntry)
					return 1
				}
				if e.state == dirStateExists {
					fs.setDir(dir, skipExistsDirEntry)
				} else {
					fs.setDir(dir, skipDirEntry)
				}
				return 0
			}
			entries := make(map[string]byte, len(kinds))
			for _, line := range kinds {
				entries[line[1:]] = line[0]
			}
			ke := &osDirEntry{state: dirStateKnown, entries: entries}
			fs.setDir(dir, ke)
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
	// Walk up ancestors in memory to short-circuit missing subtrees (e.g. missing node_modules) with zero syscalls.
	cur := dir
	for {
		parent, dirBase, ok := splitDirBase(cur)
		if !ok {
			break
		}
		pe := fs.lookupDir(parent)
		if pe != nil {
			if pe.state == dirStateMissing {
				fs.setDir(dir, missingDirEntry)
				if cur != dir {
					fs.dirs[cur] = missingDirEntry
				}
				return 1
			}
			if pe.state == dirStateKnown {
				pk, found := pe.entries[dirBase]
				if !found || pk == 'f' || pk == 'F' || pk == 'X' {
					fs.setDir(dir, missingDirEntry)
					if cur != dir {
						fs.dirs[cur] = missingDirEntry
					}
					return 1
				}
				break
			}
			if pe.state == dirStateExists || pe.state == dirStateSkipExists {
				break
			}
		}
		cur = parent
	}
	fs.setDir(dir, probed1DirEntry)
	return 0
}

func (fs *osFS) invalidateDir(dir string) {
	if fs.dirs != nil {
		clear(fs.dirs)
	}
	if fs.fileFallback != nil {
		clear(fs.fileFallback)
	}
	if fs.realpathCache != nil {
		clear(fs.realpathCache)
	}
	fs.lastDir = ""
	fs.lastEntry = nil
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
	s := path.AsString()
	if isNetworkPathFast(s) {
		return "", false
	}
	if fs.canCacheDirs() {
		if dir, base, hasDir := splitDirBase(s); hasDir {
			if e := fs.lookupDir(dir); e != nil {
				if e.state == dirStateMissing {
					return "", false
				}
				if e.state == dirStateKnown {
					k, found := e.entries[base]
					if !found || k == 'd' || k == 'D' || k == 'X' {
						return "", false
					}
				}
			}
		}
		if fs.fileFallback != nil {
			if v, exists := fs.fileFallback[s]; exists && !v {
				return "", false
			}
		}
	}
	data, ok := checkcache.ReadFile(s)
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
	if isNetworkPathFast(s) {
		return false
	}
	if fs.canCacheDirs() {
		e := fs.lookupDir(s)
		if e != nil {
			switch e.state {
			case dirStateKnown, dirStateExists, dirStateSkipExists:
				return true
			case dirStateMissing:
				return false
			}
		}
		if parent, base, ok := splitDirBase(s); ok {
			if r := fs.probeDir(parent, base, true); r != 0 {
				if r == 1 {
					fs.ensureDirs()
					fs.dirs[s] = missingDirEntry
				}
				return r == 2
			}
		}
		ok := host.IsDir(s)
		if !ok {
			fs.setDir(s, missingDirEntry)
		} else if e != nil && e.state == dirStateSkip {
			fs.setDir(s, skipExistsDirEntry)
		} else if e == nil {
			fs.setDir(s, existsDirEntry)
		}
		return ok
	}
	return checkcache.IsDir(s)
}

func (fs *osFS) FileExists(path tspath.RootedFilePath) bool {
	s := path.AsString()
	if isNetworkPathFast(s) {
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
		if fs.canCacheDirs() {
			if e := fs.lookupDir(dir); e != nil {
				switch e.state {
				case dirStateMissing:
					return entries
				case dirStateKnown:
					if e.cachedEntries != nil {
						return *e.cachedEntries
					}
					ent := entriesOfMap(path, e.entries)
					e.cachedEntries = &ent
					return ent
				}
			}
		}
		if kinds, ok := host.ListKinds(dir); ok {
			var ke *osDirEntry
			var dirMap map[string]byte
			if fs.canCacheDirs() && len(kinds) <= 4096 {
				fs.ensureDirs()
				if existing := fs.dirs[dir]; existing != nil && existing.state == dirStateKnown {
					ke = existing
					dirMap = existing.entries
				} else {
					m := make(map[string]byte, len(kinds))
					for _, line := range kinds {
						m[line[1:]] = line[0]
					}
					ke = &osDirEntry{state: dirStateKnown, entries: m}
					fs.setDir(dir, ke)
					dirMap = m
				}
			}
			ent := entriesOfKinds(path, kinds, dirMap)
			if ke != nil {
				ke.cachedEntries = &ent
			}
			return ent
		}
		if fs.canCacheDirs() && !host.IsDir(dir) {
			fs.setDir(dir, missingDirEntry)
			return entries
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

// entriesOfMap builds sorted vfs.Entries from an already-listed osDirEntry map without re-listing the directory.
func entriesOfMap(path tspath.RootedDirectoryPath, dirMap map[string]byte) (entries vfs.Entries) {
	var unknowns []string
	for name, kind := range dirMap {
		switch kind {
		case 'f', 'F':
			entries.Files = append(entries.Files, name)
		case 'd', 'D':
			entries.Directories = append(entries.Directories, name)
		case '?':
			unknowns = append(unknowns, name)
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
				switch mode & 0xf000 {
				case 0x8000:
					dirMap[name] = 'F'
					entries.Files = append(entries.Files, name)
				case 0x4000:
					dirMap[name] = 'D'
					entries.Directories = append(entries.Directories, name)
				default:
					dirMap[name] = 'X'
				}
			}
			unknowns = nil
		}
	}
	for _, name := range unknowns {
		child := path.ResolveFile(name).AsString()
		kind := host.PathKind(child)
		switch kind {
		case 'f':
			dirMap[name] = 'F'
			entries.Files = append(entries.Files, name)
		case 'd':
			dirMap[name] = 'D'
			entries.Directories = append(entries.Directories, name)
		default:
			dirMap[name] = 'X'
		}
	}
	slices.Sort(entries.Files)
	slices.Sort(entries.Directories)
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
	if isNetworkPathFast(s) {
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
		var dirEntry *osDirEntry
		if hasDir {
			if e := fs.lookupDir(dir); e != nil && e.state == dirStateKnown {
				dirEntry = e
				baseKind = e.entries[base]
				if baseKind == 'f' || baseKind == 'd' {
					rdir := e.realpath
					if rdir == "" {
						var ok bool
						if fs.realpathCache != nil {
							rdir, ok = fs.realpathCache[dir]
						}
						if !ok {
							rdir = fs.Realpath(tspath.RootedPathFromAbsolute(dir)).AsString()
						}
						e.realpath = rdir
					}
					if rdir == dir {
						return path
					}
					if rdir == "/" {
						return tspath.RootedPathFromAbsolute("/" + base)
					}
					return tspath.RootedPathFromAbsolute(rdir + "/" + base)
				}
			}
		}
		resolved, ok := host.Realpath(s)
		if !ok || isNetworkPathFast(resolved) {
			return path
		}
		if fs.realpathCache == nil {
			fs.realpathCache = make(map[string]string, 256)
		}
		fs.realpathCache[s] = resolved
		if hasDir {
			if resolved == s {
				if fs.dirs != nil {
					if se := fs.dirs[s]; se != nil && se.state == dirStateKnown {
						se.realpath = s
					}
				}
				if dirEntry != nil {
					dirEntry.realpath = dir
				}
				// Canonical path guarantees all ancestor directories are canonical too.
				p := dir
				for len(p) > 1 {
					if _, exists := fs.realpathCache[p]; exists {
						break
					}
					fs.realpathCache[p] = p
					if fs.dirs != nil {
						if pe := fs.dirs[p]; pe != nil && pe.state == dirStateKnown {
							pe.realpath = p
						}
					}
					var okp bool
					p, _, okp = splitDirBase(p)
					if !okp {
						break
					}
				}
			} else if (baseKind == 'f' || baseKind == 'd') && len(resolved) > len(base)+1 && resolved[len(resolved)-len(base)-1] == '/' && resolved[len(resolved)-len(base):] == base {
				rdir := resolved[:len(resolved)-len(base)-1]
				fs.realpathCache[dir] = rdir
				if dirEntry != nil {
					dirEntry.realpath = rdir
				}
			}
		}
		return tspath.RootedPathFromAbsolute(resolved)
	}
	resolved, ok := checkcache.Realpath(s)
	if !ok || isNetworkPathFast(resolved) {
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
