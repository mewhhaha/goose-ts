package vfs

import "github.com/microsoft/TypeScript/tsc/internal/tspath"

// FS is a file system abstraction over rooted, normalized paths. Operations
// declare whether they require a file, directory, or either kind of path.
type FS interface {
	// CaseSensitivity returns whether path comparison is case-sensitive.
	CaseSensitivity() tspath.CaseSensitivity

	// FileExists returns true if the file exists.
	FileExists(path tspath.RootedFilePath) bool

	// ReadFile reads the file specified by path and returns the content.
	// If the file fails to be read, ok will be false.
	ReadFile(path tspath.RootedFilePath) (contents string, ok bool)

	WriteFile(path tspath.RootedFilePath, data string) error

	// DirectoryExists returns true if the path is a directory.
	DirectoryExists(path tspath.RootedDirectoryPath) bool

	// GetAccessibleEntries returns the files/directories in the specified directory.
	// If any entry is a symlink, it will be followed.
	GetAccessibleEntries(path tspath.RootedDirectoryPath) Entries

	// Realpath returns the "real path" of the specified path,
	// following symlinks and correcting filename casing.
	Realpath(path tspath.RootedPath) tspath.RootedPath
}

type Entries struct {
	Files       []string
	Directories []string

	// Symlinks contains the names of entries in Files or Directories that are symbolic links.
	// nil means symlink information is not available and the entries may need
	// to be re-checked for symlinks.
	Symlinks map[string]struct{}
}
