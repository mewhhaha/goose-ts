// Package libs holds the library declaration files. The translator supplies Lookup and Names from its own data; the Go
// build embeds the files. names.go and data/ are written by derive.py.
package libs

import "embed"

//go:embed data
var data embed.FS

// Lookup returns the text of a library file such as "lib.es5.d.ts".
func Lookup(name string) (string, bool) {
	text, err := data.ReadFile("data/" + name)
	return string(text), err == nil
}

// Names returns the names of the library files, sorted.
func Names() []string { return names }
