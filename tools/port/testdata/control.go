package main

import (
	"strconv"

	"github.com/mewhhaha/ts-goose/tools/port/host"
)

func out(s string)   { host.WriteStdout(s + "\n") }
func n(v int) string { return strconv.Itoa(v) }

type color int

const (
	red color = iota
	green
	_
	blue
	alias = green
)
const (
	kb = 1 << (10 * (iota + 1))
	mb
)
const big = 1 << 62
const typed uint8 = 'a' + 1

var order []string

func note(s string) int { order = append(order, s); return len(order) }

var (
	third  = second + note("third")
	second = first * 10
	first  = note("first")
	table  = [...]string{green: "green", red: "red", blue: "blue"}
)

func init() { note("init one") }
func init() { note("init two") }

func classify(i int) string {
	s := ""
	switch i {
	case 0:
		s += "zero "
		fallthrough
	case 1:
		s += "one "
	case 2, 3:
		s += "few "
		if i == 3 {
			break
		}
		s += "two "
	default:
		s += "many "
		fallthrough
	case 99:
		s += "after "
	}
	switch x := i * 2; {
	case x > 4 && x < 10:
		s += "mid"
	case x >= 10:
		s += "high"
	}
	switch s {
	case "one ":
		s = "ONE"
	case "zero one ":
		s = "ZERO"
	}
	return s
}

func search(grid [][]int, want int) string {
	res := "none"
rows:
	for i, row := range grid {
		for j, v := range row {
			switch {
			case v == want:
				res = n(i) + "," + n(j)
				break rows
			case v < 0:
				continue rows
			}
		}
		res += "."
	}
	return res
}

func multi() (int, string, error) { return 1, "x", nil }

func named(x int) (a, b int) {
	a = x
	if x > 1 {
		b = 2
		return
	}
	return b, a
}

func sidefx(xs *[]int, v int) int { *xs = append(*xs, v); return v }

var countdown = 3

func next() (int, bool) {
	countdown--
	return countdown, countdown >= 0
}

func going(i int, ok bool) bool { return ok && i < 10 }

func report(i int, ok bool) { out(n(i) + strconv.FormatBool(ok)) }

func main() {
	// f(g()) with several results runs g as often as f.
	for going(next()) {
		out("going " + n(countdown))
	}
	if countdown > 100 && going(next()) || countdown == 7 {
		out("wrong")
	} else if countdown == -1 && !going(next()) {
		out(n(countdown))
	}
	report(next())
	defer report(next())
	for i := range 6 {
		out(classify(i))
	}
	out(classify(99))
	out(search([][]int{{1, 2}, {-1, 5}, {5, 6}}, 5))
	out(search([][]int{{1, 2}}, 5))
	for _, s := range order {
		out(s)
	}
	out(n(first) + n(second) + " " + n(third) + table[1] + table[3] + table[2] + n(len(table)))
	out(n(int(blue)) + n(int(alias)) + n(kb) + n(mb) + n(big) + n(int(typed)))
	a, b, err := multi()
	out(n(a) + b + strconv.FormatBool(err == nil))
	c, d := named(1)
	out(n(c) + n(d))
	c, d = named(5)
	c, d = d, c
	out(n(c) + n(d))
	xs := []int{0, 1, 2}
	i := 0
	i, xs[i] = 2, 9
	out(n(xs[0]) + n(xs[2]))
	xs[0], xs[1], xs[2] = xs[2], xs[0], xs[1]
	out(n(xs[0]) + n(xs[1]) + n(xs[2]))
	var log []int
	if sidefx(&log, 0) == 1 && sidefx(&log, 1) == 1 || sidefx(&log, 2) == 2 {
		out(n(len(log)))
	}
	k := 0
	for k < 10 {
		k++
		if k%2 == 0 {
			continue
		}
		if k > 6 {
			break
		}
	}
	out(n(k))
	for i, j := 0, 10; i < j; i, j = i+1, j-2 {
		out(n(i) + ":" + n(j))
	}
	if v, ok := map[int]int{1: 2}[1]; ok && v == 2 {
		out("found")
	} else if v > 3 {
		out("no")
	} else {
		out("neither")
	}
	{
		k := "shadow"
		out(k)
	}
	switch k := any(k).(type) {
	case int:
		k++
		out(n(k))
	}
}

type cursor struct{ pos int }

func (c *cursor) next() int        { c.pos++; return c.pos }
func (c *cursor) both() (int, int) { return c.pos, c.next() }
func pair(a, b, c int) string      { return n(a) + n(b) + n(c) }
func created() map[string]int      { return map[string]int{"k": 7} }

func init() {
	c := &cursor{}
	note(pair(c.pos, c.next(), c.pos))
	a, b := c.both()
	note(n(a) + n(b))
	c.pos += c.next()
	note(n(c.pos) + n(c.pos*10+c.next()) + n(created()["k"]))
}
