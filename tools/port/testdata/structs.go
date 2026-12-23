package main

import (
	"strconv"

	"github.com/mewhhaha/ts-goose/tools/port/host"
)

func out(parts ...string) {
	line := ""
	for i, p := range parts {
		if i > 0 {
			line += " "
		}
		line += p
	}
	host.WriteStdout(line + "\n")
}

func n(v int) string { return strconv.Itoa(v) }

type vec struct{ x, y int }

type base struct {
	id   int
	name string
	pos  vec
}

func (b *base) setID(v int)     { b.id = v }
func (b *base) self() *base     { return b }
func (b base) describe() string { return b.name + "#" + n(b.id) }

type middle struct {
	base
	extra int
}

type outer struct {
	middle
	*vec
	grid [3]int
	in   struct{ a, b vec }
}

type describer interface{ describe() string }

func grow(p *int) { *p += 10 }

type list struct {
	next *list
	v    int
}

func main() {
	a := base{id: 1, name: "a"}
	b := a
	b.name = "b"
	b.pos.x = 7
	out(a.describe(), b.describe(), n(a.pos.x), n(b.pos.x))

	o := outer{vec: &vec{3, 4}}
	o.setID(42)
	o.name = "outer"
	out(o.describe(), n(o.x), n(o.middle.base.id))
	o.x++
	out(n(o.vec.x))
	p := o.self()
	p.id = 9
	out(n(o.id))
	o2 := o
	o2.setID(10)
	out(n(o.id), n(o2.id), n(p.id))

	grow(&o.extra)
	grow(&o.in.b.y)
	out(n(o.extra), n(o.in.b.y))
	x := 1
	grow(&x)
	px := &x
	*px *= 2
	out(n(x))

	xs := []vec{{1, 2}, {3, 4}}
	e := &xs[1]
	e.x = 100
	out(n(xs[1].x))
	q := &xs[1]
	out(strconv.FormatBool(q == e), strconv.FormatBool(q == &xs[0]))

	var d describer = &a
	out(d.describe())
	d = a
	a.name = "changed"
	out(d.describe())

	o.grid[1] = 5
	g := o.grid
	g[2] = 6
	out(n(o.grid[1]+o.grid[2]), n(g[1]+g[2]), n(len(g)))
	out(strconv.FormatBool(o.grid == g), strconv.FormatBool(vec{1, 2} == xs[0]), strconv.FormatBool(xs[0] != vec{1, 2}))

	var head *list
	for i := range 5 {
		head = &list{head, i}
	}
	sum := 0
	for l := head; l != nil; l = l.next {
		sum = sum*10 + l.v
	}
	out(n(sum))

	m := map[vec]string{{1, 2}: "one-two"}
	m[vec{3, 4}] = "three"
	out(m[xs[0]], m[vec{3, 4}], m[vec{0, 0}], n(len(m)))
	pp := new(vec)
	*pp = xs[0]
	pp.y = 50
	out(n(xs[0].y), n(pp.y))
	pg := &o.grid
	pg[0] = 77
	for i, v := range pg {
		out(n(i), n(v))
	}
	type local struct{ v vec }
	ls := []local{{vec{1, 1}}}
	for _, l := range ls {
		l.v.x = 9
	}
	out(n(ls[0].v.x))
	arr := [...]vec{{1, 2}, {5, 6}}
	arr2 := arr
	arr2[0].x = 8
	out(n(arr[0].x), n(arr2[0].x))
}

type options struct {
	base
	extra int
}

func init() {
	count := 0
	next := func() int { count++; return count }
	o := options{extra: next(), name: "promoted", id: next()}
	out(o.name, n(o.id), n(o.extra))
}
