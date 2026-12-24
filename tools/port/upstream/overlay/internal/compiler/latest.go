package compiler

import (
	"strconv"

	"github.com/microsoft/TypeScript/tsc/internal/ast"
	"github.com/microsoft/TypeScript/tsc/internal/checkcache"
	"github.com/microsoft/TypeScript/tsc/internal/goosert/host"
)

// An image is large, so quick checks do not write a new one. Instead they leave a small file next to it with the texts
// that differ from the image, and the errors that they found. The next run makes that program its baseline. Without
// this, every run would check again what was edited since the image.
var latest struct {
	path     string
	replaced []string // the names of files that differ from the image
	program  *Program // the program with these
	spent    int64    // nanoseconds
	records  int      // the number of the image's records
}

const (
	// More than this deserves a new image.
	maxLatestFiles = 64
	maxLatestText  = 4_000_000
)

// Recall makes the program of the last run the baseline, if a file at path says how it differs from this image. The next
// check can leave such a file there.
func Recall(path string) {
	started := host.NowNanos()
	latest.path = path
	latest.records = checkcache.Count()
	defer func() { latest.spent = host.NowNanos() - started }()
	data, ok := host.ReadFile(path)
	if !ok || data == "" {
		return
	}
	data, ok = checkcache.Unseal(data)
	if !ok {
		return
	}
	d := ast.NewDecoder(data)
	if d.Text() != baseline.id {
		return
	}
	texts := make(map[string]string)
	var names, answers, identities []string
	for range d.Int() {
		name := d.Text()
		names = append(names, name)
		texts[name] = d.Text()
		answers = append(answers, d.Text())
		identities = append(identities, d.Text())
	}
	records := d.Text()
	program := ReplaceFiles(names, texts)
	if program == nil {
		return
	}
	program.BindSourceFiles()
	errors := make(map[*ast.SourceFile][]*ast.Diagnostic)
	for !d.Done() {
		file := program.files[d.Int()]
		errors[file] = d.Diagnostics(program.files)
	}
	checkcache.Active().Merge(records)
	for i, name := range names {
		checkcache.Assume(name, answers[i], identities[i])
	}
	baseline.program = program
	baseline.errors = errors
}

// remember leaves what Recall needs. The program has to consist of the image's files and replaced ones.
func (c *Increment) remember(errors string) {
	if latest.path == "" || latest.program != c.program || len(latest.replaced) > maxLatestFiles {
		return
	}
	texts := make(map[string]string)
	for _, file := range c.program.files {
		texts[file.FileName().AsString()] = file.Text()
	}
	e := &ast.Encoder{}
	e.Text(baseline.id)
	e.Int(len(latest.replaced))
	size := 0
	for _, name := range latest.replaced {
		answer, identity := checkcache.Recorded(name)
		size += len(texts[name])
		e.Text(name)
		e.Text(texts[name])
		e.Text(answer)
		e.Text(identity)
	}
	e.Text(checkcache.AddedSince(latest.records))
	if size <= maxLatestText {
		host.WriteFile(latest.path, checkcache.Seal(e.String()+errors))
	}
}

// newImageId names an image. A file for Recall belongs to one image.
func newImageId() string { return strconv.FormatInt(host.NowNanos(), 10) }
