package main

import (
	"strconv"

	"github.com/mewhhaha/ts-goose/tools/port/host"
)

// Small structs that inlined functions, blocks and maps pass around.

type span struct{ pos, end int32 }

type pairKey struct{ hi, lo uint64 }

type holder struct {
	names []string
	name  string
	at    span
	next  *holder
	extra *extra
}

type extra struct {
	list []int
	at   span
}

type visits struct {
	seen  map[pairKey]int
	texts map[string]span
	last  span
}

func newSpan(pos, end int) span          { return span{pos: int32(pos), end: int32(end)} }
func (h *holder) Name() string           { return h.name }
func (h *holder) At() span               { return h.at }
func (h *holder) Names() []string        { return h.names }
func (h *holder) First() string          { return h.names[0] }
func (h *holder) Extra() []int           { return h.ensure().list }
func (s span) size() int                 { return int(s.end - s.pos) }
func undefined() span                    { return newSpan(-1, -1) }
func other(h *holder, i int) (int, span) { return i, h.at }

func (h *holder) ensure() *extra {
	if h.extra == nil {
		h.extra = &extra{at: newSpan(3, 4)}
	}
	return h.extra
}

// bump changes the holder, so the slice next to it must be read first.
func (h *holder) bump() int {
	h.names = append(h.names, "x"+strconv.Itoa(len(h.names)))
	h.name += "!"
	return len(h.names)
}

func join(names []string, n int, name string) string {
	s := strconv.Itoa(n) + ":" + name
	for _, x := range names {
		s += "," + x
	}
	return s
}

func chain(n int) *holder {
	if n == 0 {
		return nil
	}
	return &holder{name: "c" + strconv.Itoa(n), at: newSpan(n, 2*n), next: chain(n - 1), extra: &extra{at: newSpan(n, n)}}
}

func (v *visits) visit(hi, lo uint64) int {
	k := pairKey{hi, lo}
	if n, ok := v.seen[k]; ok {
		v.seen[k] = n + 1
		return n
	}
	v.seen[k] = 1
	return 0
}

func main() {
	out := func(s string) { host.WriteStdout(s + "\n") }
	h := &holder{names: []string{"a", "b"}, name: "h"}
	out(join(h.names[:1], h.bump(), h.Name()))
	out(join(h.Names(), h.bump(), h.name))
	out(h.First() + strconv.Itoa(h.At().size()) + strconv.Itoa(undefined().size()+int(undefined().pos)))
	for c := chain(4); c != nil; c = c.next {
		n, at := other(c, c.at.size())
		out(c.Name() + strconv.Itoa(n) + strconv.Itoa(at.size()) + strconv.Itoa(int(c.extra.at.end)))
	}
	out(strconv.Itoa(len(h.Extra())) + strconv.Itoa(h.ensure().at.size()))
	h.ensure().list = append(h.Extra(), 5, 6, 7)
	h.ensure().list = h.Extra()[1:]
	out(strconv.Itoa(h.Extra()[1]) + strconv.Itoa(len(h.Extra()[:1])))

	v := &visits{seen: map[pairKey]int{}, texts: map[string]span{}}
	total := 0
	for i := range 300 {
		total += v.visit(uint64(i%40)<<33, uint64(i%7))
		v.texts["t"+strconv.Itoa(i%90)] = newSpan(i, i+3)
		if i%11 == 0 {
			delete(v.texts, "t"+strconv.Itoa(i%13))
			delete(v.seen, pairKey{uint64(i%40) << 33, uint64(i % 7)})
		}
	}
	out(strconv.Itoa(total) + " " + strconv.Itoa(len(v.seen)) + " " + strconv.Itoa(len(v.texts)))
	count := 0
	for k, at := range v.texts {
		if v.texts[k] != at {
			out("lost " + k)
		}
		count += at.size()
	}
	_, gone := v.texts["t900"]
	out(strconv.Itoa(count) + strconv.FormatBool(gone) + strconv.Itoa(v.texts["t88"].size()))
	small := map[string]int{"a": 1, "b": 2}
	delete(small, "a")
	small["c"]++
	small["b"] += 5
	out(strconv.Itoa(small["a"]) + strconv.Itoa(small["b"]) + strconv.Itoa(small["c"]) + strconv.Itoa(len(small)))
}
