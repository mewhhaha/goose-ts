package ast

import (
	"maps"
	"slices"

	"github.com/microsoft/TypeScript/tsc/internal/collections"
	"github.com/microsoft/TypeScript/tsc/internal/core"
	"github.com/microsoft/TypeScript/tsc/internal/diagnostics"
	"github.com/microsoft/TypeScript/tsc/internal/tspath"
)

// Encoder writes values that a Decoder reads back in the same order in another process of the same compilation.
type Encoder struct {
	out []byte
}

func (e *Encoder) String() string { return string(e.out) }

func (e *Encoder) Int(v int) {
	u := uint64(v)<<1 ^ uint64(v>>63)
	for u >= 0x80 {
		e.out = append(e.out, byte(u)|0x80)
		u >>= 7
	}
	e.out = append(e.out, byte(u))
}

func (e *Encoder) Bool(v bool) {
	if v {
		e.out = append(e.out, 1)
	} else {
		e.out = append(e.out, 0)
	}
}

func (e *Encoder) Text(s string) {
	e.Int(len(s))
	e.out = append(e.out, s...)
}

// Diagnostics writes diagnostics whose files fileIndex knows.
func (e *Encoder) Diagnostics(list []*Diagnostic, fileIndex func(*SourceFile) int) {
	e.Int(len(list))
	for _, d := range list {
		if d.file == nil {
			e.Int(-1)
		} else {
			e.Int(fileIndex(d.file))
		}
		e.Int(d.loc.Pos())
		e.Int(d.loc.End())
		e.Int(int(d.code))
		e.Int(int(d.category))
		e.Text(d.source)
		e.Text(d.messageText)
		e.Text(string(d.messageKey))
		// A message that is not in the table travels as text.
		adHoc := d.message != nil && d.message.Code() == -1
		e.Bool(adHoc)
		if adHoc {
			e.Text(d.message.String())
		}
		e.Int(len(d.messageArgs))
		for _, arg := range d.messageArgs {
			e.Text(arg)
		}
		e.Bool(d.reportsUnnecessary)
		e.Bool(d.reportsDeprecated)
		e.Bool(d.skippedOnNoEmit)
		e.Diagnostics(d.messageChain, fileIndex)
		e.Diagnostics(d.relatedInformation, fileIndex)
	}
}

type Decoder struct {
	in string
	at int
}

func NewDecoder(in string) *Decoder { return &Decoder{in: in} }

func (d *Decoder) Done() bool { return d.at == len(d.in) }

func (d *Decoder) Int() int {
	var u uint64
	shift := uint(0)
	for {
		b := d.in[d.at]
		d.at++
		u |= uint64(b&0x7f) << shift
		if b < 0x80 {
			break
		}
		shift += 7
	}
	return int(u>>1) ^ -int(u&1)
}

func (d *Decoder) Bool() bool {
	d.at++
	return d.in[d.at-1] != 0
}

func (d *Decoder) Text() string {
	n := d.Int()
	d.at += n
	return d.in[d.at-n : d.at]
}

func (d *Decoder) Diagnostics(files []*SourceFile) []*Diagnostic {
	n := d.Int()
	if n == 0 {
		return nil
	}
	list := make([]*Diagnostic, n)
	for i := range list {
		r := &Diagnostic{}
		if file := d.Int(); file >= 0 {
			r.file = files[file]
		}
		pos := d.Int()
		r.loc = core.NewTextRange(pos, d.Int())
		r.code = int32(d.Int())
		r.category = diagnostics.Category(d.Int())
		r.source = d.Text()
		r.messageText = d.Text()
		r.messageKey = diagnostics.Key(d.Text())
		if d.Bool() {
			r.message = diagnostics.NewAdHocMessage(d.Text())
		}
		if count := d.Int(); count > 0 {
			r.messageArgs = make([]string, count)
			for j := range r.messageArgs {
				r.messageArgs[j] = d.Text()
			}
		}
		r.reportsUnnecessary = d.Bool()
		r.reportsDeprecated = d.Bool()
		r.skippedOnNoEmit = d.Bool()
		r.messageChain = d.Diagnostics(files)
		r.relatedInformation = d.Diagnostics(files)
		list[i] = r
	}
	return list
}

// Forked makes the lists of a collection this process's own. Another copy of the process has the same ones, and both
// sort them in place and add to them.
func (c *DiagnosticsCollection) Forked() {
	c.fileDiagnostics = ownLists(c.fileDiagnostics)
	c.diagnosticCollisions = ownLists(c.diagnosticCollisions)
	c.diagnosticIndex = maps.Clone(c.diagnosticIndex)
	c.nonFileDiagnostics = slices.Clone(c.nonFileDiagnostics)
	c.fileDiagnosticsSorted = collections.Set[tspath.PathKey]{}
	c.nonFileDiagnosticsSorted = false
}

func ownLists[K comparable](lists map[K][]*Diagnostic) map[K][]*Diagnostic {
	lists = maps.Clone(lists)
	for key, list := range lists {
		lists[key] = slices.Clone(list)
	}
	return lists
}
