package main

import (
	"strconv"

	"github.com/mewhhaha/ts-goose/tools/port/host"
)

func out(s string)   { host.WriteStdout(s + "\n") }
func n(v int) string { return strconv.Itoa(v) }

func counter() (func() int, func()) {
	c := 0
	return func() int { c++; return c }, func() { c = 100 }
}

type acc struct{ total int }

func (a *acc) add(x int) { a.total += x }
func (a acc) get() int   { return a.total }

func apply(f func(int), xs ...int) {
	for _, x := range xs {
		f(x)
	}
}

func seq(limit int) func(func(int) bool) {
	return func(yield func(int) bool) {
		for i := 0; i < limit; i++ {
			if !yield(i) {
				out("stopped at " + n(i))
				return
			}
		}
	}
}

func find(limit, want int) (int, bool) {
	for v := range seq(limit) {
		if v == want {
			return v * 10, true
		}
	}
	return -1, false
}

func deferred(x int) (r int) {
	defer func() { r += 100 }()
	defer out("second " + n(x))
	if x > 5 {
		defer func(y int) { out("late " + n(y)); r *= y }(x)
		x = 0
		return 7
	}
	return x
}

func nested() string {
	s := ""
outer:
	for i := range seq(4) {
		for j := range seq(4) {
			if j == 2 {
				continue outer
			}
			if i == 2 {
				break outer
			}
			s += n(i) + n(j) + ";"
		}
	}
	return s
}

func main() {
	next, reset := counter()
	next()
	out(n(next()))
	reset()
	out(n(next()))
	a := &acc{}
	apply(a.add, 1, 2, 3)
	out(n(a.total))
	g := a.get
	a.add(10)
	out(n(g()) + " " + n(a.get()))
	h := (*acc).add
	h(a, 5)
	k := acc.get
	out(n(k(*a)))
	var fs []func() int
	for i := 0; i < 3; i++ {
		fs = append(fs, func() int { i += 10; return i })
	}
	for _, f := range fs {
		out(n(f()) + " " + n(f()))
	}
	for i, v := range []int{4, 5} {
		fs = append(fs, func() int { return i * v })
	}
	out(n(fs[4]()))
	var fib func(int) int
	fib = func(x int) int {
		if x < 2 {
			return x
		}
		return fib(x-1) + fib(x-2)
	}
	out(n(fib(20)))
	v, ok := find(10, 4)
	out(n(v) + strconv.FormatBool(ok))
	v, ok = find(3, 4)
	out(n(v) + strconv.FormatBool(ok))
	out(n(deferred(3)))
	out(n(deferred(8)))
	out(nested())
	table := map[string]func(int, int) int{"+": func(a, b int) int { return a + b }, "-": func(a, b int) int { return a - b }}
	out(n(table["+"](3, 4)) + n(table["-"](3, 4)))
	x := 1
	func() {
		x := 5
		x++
		_ = x
	}()
	func() { x++ }()
	out(n(x))
	var nilf func()
	out(strconv.FormatBool(nilf == nil) + strconv.FormatBool(reset != nil))
	total := 0
	for v := range seq(3) {
		total += v
	}
	out(n(total))
}
