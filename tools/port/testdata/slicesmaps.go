package main

import (
	"maps"
	"slices"
	"sort"
	"strconv"

	"github.com/mewhhaha/ts-goose/tools/port/host"
)

func out(s string) { host.WriteStdout(s + "\n") }
func show(xs []int) string {
	s := "["
	for i, x := range xs {
		if i > 0 {
			s += " "
		}
		s += strconv.Itoa(x)
	}
	return s + "]" + strconv.Itoa(len(xs))
}

type node struct {
	kids []*node
	tags map[string]bool
	v    int
}

func change(xs []int) { xs[0] = 99 }

// shrink deletes most entries of a map while it ranges over them, and then adds others.
func shrink(size int) string {
	m := map[int]int{}
	for i := range size {
		m[i] = i
	}
	seen := 0
	for k := range m {
		if k >= size {
			continue
		}
		seen++
		delete(m, k)
		if seen > size/2 {
			m[size+seen] = 0
			m[size+seen+1] = 0
		}
	}
	return strconv.Itoa(seen)
}

func main() {
	out(shrink(8) + " " + shrink(100))
	a := []int{1, 2, 3, 4, 5}
	b := a[1:3]
	out(show(b) + strconv.Itoa(cap(b)))
	b = append(b, 100)
	out(show(a) + show(b))
	c := a[1:3:3]
	c = append(c, 200)
	c[0] = -1
	out(show(a) + show(c))
	change(a[2:])
	out(show(a))
	d := append([]int(nil), a...)
	d[0] = 50
	out(show(a) + show(d))
	out(strconv.Itoa(copy(a, a[2:])) + show(a))
	copy(a[1:], a)
	out(show(a))
	var e []int
	out(strconv.FormatBool(e == nil) + strconv.Itoa(len(e)) + strconv.FormatBool([]int{} == nil))
	for i := range 20 {
		e = append(e, i)
	}
	f := e[:20:20]
	e = append(e, 1)
	f = append(f, 2)
	out(show(e[18:]) + show(f[18:]))
	g := make([]int, 2, 10)
	h1 := append(g, 1)
	h2 := append(g, 2)
	out(show(h1) + show(h2))
	clear(h1)
	out(show(h1) + show(g[:3]))
	bs := []byte("hey")
	bs = append(bs, " you"...)
	out(string(bs))
	out(strconv.Itoa(copy(bs, "HE")))
	out(string(bs))

	m := map[int]string{}
	for i := range 100 {
		m[i*i] = strconv.Itoa(i)
	}
	delete(m, 49)
	delete(m, 5)
	out(m[81] + m[49] + strconv.Itoa(len(m)))
	sum := 0
	for k, v := range m {
		n, _ := strconv.Atoi(v)
		if n*n != k {
			out("bad")
		}
		sum += k
		if k%2 == 0 {
			delete(m, k)
		}
	}
	out(strconv.Itoa(sum) + " " + strconv.Itoa(len(m)))
	keys := make([]int, 0)
	for k := range m {
		keys = append(keys, k)
	}
	sort.Ints(keys)
	out(show(keys[:5]))
	var nm map[string]int
	_, ok := nm["x"]
	out(strconv.Itoa(nm["x"]) + strconv.FormatBool(ok) + strconv.FormatBool(nm == nil) + strconv.Itoa(len(nm)))
	mm := map[string][]int{}
	mm["a"] = append(mm["a"], 1)
	mm["a"] = append(mm["a"], 2)
	mc := maps.Clone(mm)
	mc["b"] = nil
	out(show(mm["a"]) + strconv.Itoa(len(mm)) + strconv.Itoa(len(mc)))
	nested := map[string]map[string]int{"x": {"y": 1}}
	nested["x"]["z"]++
	nested["x"]["y"] += 5
	out(strconv.Itoa(nested["x"]["z"]) + strconv.Itoa(nested["x"]["y"]) + strconv.Itoa(nested["q"]["r"]))
	set := map[[2]int]struct{}{{1, 2}: {}}
	_, ok = set[[2]int{1, 2}]
	out(strconv.FormatBool(ok))
	clear(mm)
	out(strconv.Itoa(len(mm)))

	root := &node{v: 1, tags: map[string]bool{"r": true}}
	root.kids = append(root.kids, &node{v: 2}, &node{v: 3, kids: []*node{{v: 4}}})
	var walk func(*node) int
	walk = func(x *node) int {
		t := x.v
		for _, k := range x.kids {
			t = t*10 + walk(k)
		}
		return t
	}
	out(strconv.Itoa(walk(root)) + strconv.FormatBool(root.tags["r"]) + strconv.FormatBool(root.kids[0].tags["r"]))
	var buf [8]int
	part := buf[2:5]
	part[0] = 7
	part = append(part, 8)
	out(show(buf[:]))
	grid := make([][]int, 3)
	for i := range grid {
		grid[i] = make([]int, 3)
		grid[i][i] = i + 1
	}
	out(show(slices.Concat(grid...)))
	type item struct {
		name string
		n    int
	}
	items := []item{{"b", 2}, {"a", 2}, {"c", 1}}
	sort.SliceStable(items, func(i, j int) bool { return items[i].n < items[j].n })
	out(items[0].name + items[1].name + items[2].name)
	for i := range items {
		items[i].n *= 2
		p := &items[i]
		p.name += "!"
	}
	out(items[2].name + strconv.Itoa(items[2].n))
	fp := float64(0)
	fm := map[float64]int{fp: 1}
	out(strconv.Itoa(fm[-fp]))
	ps := map[*node]int{root: 5}
	ps[root]++
	out(strconv.Itoa(ps[root]) + strconv.Itoa(ps[nil]))
	arr := [3]int{1, 2, 3}
	for i, v := range arr {
		arr[2] = 10
		out(strconv.Itoa(i) + strconv.Itoa(v))
	}
	a3 := [3]int(a[:3])
	a3[0] = 1234
	out(strconv.Itoa(a[0]) + show(a3[:]))
	calls := 0
	size := func() int { calls++; return calls * 2 }
	out(strconv.Itoa(len(make([]int, size()))) + strconv.Itoa(calls))
}
