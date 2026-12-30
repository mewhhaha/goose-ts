package main

import (
	"go/token"
	"go/types"
	"path/filepath"
	"testing"
)

func TestPanicLocation(t *testing.T) {
	pkg := types.NewPackage("example.org/compiler/internal/core", "core")
	pos := token.Position{Line: 520, Column: 9}
	for _, root := range []string{"a", "another-build"} {
		pos.Filename = filepath.Join(t.TempDir(), root, "internal", "core", "core.go")
		if got := panicLocation(pkg, pos); got != "example.org/compiler/internal/core/core.go:520:9" {
			t.Errorf("panic location includes a build path or loses source detail: %s", got)
		}
	}
	pos.Filename = "relative/file.go"
	if got := panicLocation(pkg, pos); got != "relative/file.go:520:9" {
		t.Errorf("relative position changed: %s", got)
	}
}
