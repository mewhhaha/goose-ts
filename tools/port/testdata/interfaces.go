package main

import (
	"errors"
	"strconv"

	"github.com/mewhhaha/ts-goose/tools/port/host"
)

type shape interface {
	area() int
	named
}
type named interface{ name() string }
type square struct{ s int }
type rect struct{ w, h int }
type kind uint8
type fn func(int) int

func (s square) area() int    { return s.s * s.s }
func (s square) name() string { return "square" }
func (r *rect) area() int     { return r.w * r.h }
func (r *rect) name() string  { return "rect" }
func (k kind) String() string { return "kind" + strconv.Itoa(int(k)) }
func (f fn) twice(x int) int  { return f(f(x)) }

type wrapped struct{ shape }

func show(v any) string {
	switch v := v.(type) {
	case nil:
		return "nil"
	case int, int64:
		_, ok := v.(int)
		return "integer " + strconv.FormatBool(ok)
	case string:
		return "string " + v
	case bool:
		return "bool " + strconv.FormatBool(v)
	case kind:
		return v.String()
	case []int:
		return "ints " + strconv.Itoa(len(v))
	case shape:
		return v.name() + " " + strconv.Itoa(v.area())
	case error:
		return "error " + v.Error()
	case float64:
		return "float " + strconv.FormatFloat(v, 'g', -1, 64)
	case func() int:
		return "func " + strconv.Itoa(v())
	case map[string]int:
		return "map " + strconv.Itoa(v["k"])
	default:
		return "other"
	}
}

type myErr struct{ code int }

func (e *myErr) Error() string { return "code " + strconv.Itoa(e.code) }
func fail(code int) error {
	if code == 0 {
		return nil
	}
	return &myErr{code}
}

func main() {
	out := func(s string) { host.WriteStdout(s + "\n") }
	for _, v := range []any{nil, 1, int64(2), "s", true, kind(3), []int{1, 2}, square{3}, &rect{2, 5}, errors.New("bad"), 1.5,
		func() int { return 7 }, map[string]int{"k": 4}, struct{}{}, wrapped{square{6}}, &wrapped{&rect{1, 1}}, uint8(4), rect{}} {
		out(show(v))
	}
	var s shape = &rect{1, 2}
	r, ok := s.(*rect)
	out(strconv.FormatBool(ok && r.w == 1))
	_, ok = s.(square)
	out(strconv.FormatBool(ok))
	var a, b any = 1, 1
	out(strconv.FormatBool(a == b) + strconv.FormatBool(a == any(int64(1))) + strconv.FormatBool(any("x") == any("x")))
	out(strconv.FormatBool(any(square{1}) == any(square{1})) + strconv.FormatBool(s == shape(r)))
	err := fail(3)
	var me *myErr
	if errors.As(err, &me) {
		out(me.Error())
	}
	out(strconv.FormatBool(fail(0) == nil))
	out(strconv.Itoa(fn(func(x int) int { return x * 3 }).twice(2)))
	m := map[any]int{1: 1, "a": 2, square{2}: 3}
	out(strconv.Itoa(m[1]) + strconv.Itoa(m["a"]) + strconv.Itoa(m[square{2}]) + strconv.Itoa(m[square{3}]))
	if n, ok := a.(named); !ok && n == nil {
		out("not named")
	}
	f := shape.area
	out(strconv.Itoa(f(square{5})))
	e := errors.Join(errors.New("x"), errors.New("y"))
	out(e.Error())
	w := errors.Is(e, e)
	out(strconv.FormatBool(w))
	if a == 1 && s != nil {
		out("compared")
	}
}
