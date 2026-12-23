// Package host is the program's only access to the outside world. The translator supplies these functions by name, so
// only the Go build uses the bodies here.
package host

import (
	"io"
	"os"
	"path/filepath"
	"sort"
	"time"
)

// ReadFile returns the bytes of a file, or false if it cannot be read.
func ReadFile(path string) (string, bool) {
	data, err := os.ReadFile(path)
	return string(data), err == nil
}

// WriteFile creates or replaces a file in a directory that exists.
func WriteFile(path, data string) bool { return os.WriteFile(path, []byte(data), 0o666) == nil }

// ListDir returns the names in a directory, sorted by their bytes.
func ListDir(path string) ([]string, bool) {
	entries, err := os.ReadDir(path)
	if err != nil {
		return nil, false
	}
	names := make([]string, len(entries))
	for i, entry := range entries {
		names[i] = entry.Name()
	}
	sort.Strings(names)
	return names, true
}

// IsDir follows symbolic links.
func IsDir(path string) bool {
	info, err := os.Stat(path)
	return err == nil && info.IsDir()
}

// FileExists reports whether path exists and is not a directory. It follows symbolic links.
func FileExists(path string) bool {
	info, err := os.Stat(path)
	return err == nil && !info.IsDir()
}

// Realpath resolves every symbolic link in an absolute path, or returns false if the path does not exist.
func Realpath(path string) (string, bool) {
	resolved, err := filepath.EvalSymlinks(path)
	return resolved, err == nil
}

// MakeDir creates a directory and its missing parents.
func MakeDir(path string) bool { return os.MkdirAll(path, 0o777) == nil }

func DeleteFile(path string) bool { return os.Remove(path) == nil }

func Getwd() string {
	dir, _ := os.Getwd()
	return dir
}

// Args returns the arguments after the program's name.
func Args() []string { return os.Args[1:] }

func Getenv(name string) (string, bool) { return os.LookupEnv(name) }

func WriteStdout(s string) { _, _ = io.WriteString(os.Stdout, s) }

func WriteStderr(s string) { _, _ = io.WriteString(os.Stderr, s) }

func Exit(code int) { os.Exit(code) }

func NowNanos() int64 { return time.Now().UnixNano() }
