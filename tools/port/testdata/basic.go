package main

import "github.com/mewhhaha/ts-goose/tools/port/host"

func out(s string) { host.WriteStdout(s + "\n") }

func itoa(n int) string {
	if n < 0 {
		return "-" + itoa(-n)
	}
	if n < 10 {
		return string(rune('0' + n))
	}
	return itoa(n/10) + itoa(n%10)
}

type point struct{ x, y int }

func (p *point) move(d int) { p.x += d }

func main() {
	out("hello")
	s := 0
	for i := 0; i < 10; i++ {
		s += i
	}
	out(itoa(s))
	p := point{1, 2}
	q := p
	p.move(5)
	r := &point{y: 3}
	r.move(-7)
	out(itoa(p.x) + " " + itoa(q.x) + " " + itoa(r.x))
	xs := []int{1, 2, 3}
	ys := append(xs[:1], 9)
	out(itoa(xs[1]) + itoa(len(ys)))
	m := map[string]int{"a": 1}
	m["b"] += 4
	for k, v := range m {
		if k == "b" {
			out(k + itoa(v))
		}
	}
}
