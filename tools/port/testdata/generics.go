package main

import (
	"cmp"
	"iter"
	"maps"
	"slices"
	"strconv"
	"strings"

	"github.com/mewhhaha/ts-goose/tools/port/host"
)

func out(parts ...string) { host.WriteStdout(strings.Join(parts, " ") + "\n") }

type number interface{ ~int | ~int32 | ~float64 }

func sum[T number](xs ...T) T {
	var t T
	for _, x := range xs {
		t += x
	}
	return t
}

func mapTo[T, U any](xs []T, f func(T) U) []U {
	r := make([]U, 0, len(xs))
	for _, x := range xs {
		r = append(r, f(x))
	}
	return r
}

type stack[T any] struct{ items []T }

func (s *stack[T]) push(x T) { s.items = append(s.items, x) }
func (s *stack[T]) pop() (T, bool) {
	var zero T
	if len(s.items) == 0 {
		return zero, false
	}
	x := s.items[len(s.items)-1]
	s.items = s.items[:len(s.items)-1]
	return x, true
}
func (s *stack[T]) all() iter.Seq2[int, T] {
	return func(yield func(int, T) bool) {
		for i, x := range s.items {
			if !yield(i, x) {
				return
			}
		}
	}
}

func (s *stack[T]) convert[U any](f func(T) U) *stack[U] {
	r := &stack[U]{}
	for _, x := range s.items {
		r.push(f(x))
	}
	return r
}

type pair[K comparable, V any] struct {
	key K
	val V
}

type ordered[K comparable, V any] struct {
	keys []K
	m    map[K]V
}

func (o *ordered[K, V]) set(k K, v V) {
	if o.m == nil {
		o.m = make(map[K]V)
	}
	if _, ok := o.m[k]; !ok {
		o.keys = append(o.keys, k)
	}
	o.m[k] = v
}

type tree[T cmp.Ordered] struct {
	left, right *tree[T]
	v           T
}

func (t *tree[T]) insert(v T) *tree[T] {
	if t == nil {
		return &tree[T]{v: v}
	}
	switch {
	case v < t.v:
		t.left = t.left.insert(v)
	case v > t.v:
		t.right = t.right.insert(v)
	}
	return t
}

func (t *tree[T]) walk(yield func(T) bool) bool {
	return t == nil || t.left.walk(yield) && yield(t.v) && t.right.walk(yield)
}

func ptr[T any](v T) *T { return &v }

func isString[T any](v T) bool {
	_, ok := any(v).(string)
	return ok
}

type idler interface{ id() int }
type thing struct{ n int }

func (t *thing) id() int { return t.n }

func total[T idler](xs []T) (r int) {
	for _, x := range xs {
		r += x.id()
	}
	return
}

type builder[T any] interface {
	*T
	reset(int)
}

func (t *thing) reset(n int) { t.n = n }
func build[T any, P builder[T]](n int) *T {
	var v T
	P(&v).reset(n)
	return &v
}

func main() {
	out(strconv.Itoa(sum(1, 2, 3)), strconv.FormatFloat(sum(1.5, 2.25), 'f', 2, 64), strconv.Itoa(int(sum[int32](4, 5))))
	out(mapTo([]int{1, 2, 3}, strconv.Itoa)...)
	s := &stack[string]{}
	s.push("a")
	s.push("b")
	s.push("c")
	for i, v := range s.all() {
		if i == 2 {
			break
		}
		out(strconv.Itoa(i), v)
	}
	v, ok := s.pop()
	out(v, strconv.FormatBool(ok), strconv.Itoa(len(s.items)))
	lens := s.convert(func(s string) int { return len(s) * 7 })
	out(strconv.Itoa(sum(lens.items...)))
	var o ordered[string, pair[string, int]]
	o.set("z", pair[string, int]{"q", 1})
	o.set("a", pair[string, int]{"r", 2})
	for _, k := range o.keys {
		out(k, o.m[k].key, strconv.Itoa(o.m[k].val))
	}
	var t *tree[int]
	for _, v := range []int{5, 2, 8, 1, 9, 3} {
		t = t.insert(v)
	}
	line := ""
	t.walk(func(v int) bool { line += strconv.Itoa(v) + ","; return v < 8 })
	out(line)
	p := ptr(3)
	*p++
	out(strconv.Itoa(*p), strconv.FormatBool(isString("x")), strconv.FormatBool(isString(1)))
	out(strconv.Itoa(total([]*thing{{1}, {2}})), strconv.Itoa(build[thing](12).n))

	xs := []string{"pear", "fig", "apple", "kiwi"}
	slices.Sort(xs)
	out(xs...)
	slices.SortFunc(xs, func(a, b string) int { return cmp.Or(cmp.Compare(len(a), len(b)), strings.Compare(a, b)) })
	out(xs...)
	i, found := slices.BinarySearch([]int{1, 3, 5, 7}, 5)
	out(strconv.Itoa(i), strconv.FormatBool(found), strconv.Itoa(slices.Index(xs, "apple")), strconv.FormatBool(slices.Contains(xs, "nope")))
	m := map[string]int{"b": 2, "a": 1, "c": 3}
	keys := slices.Sorted(maps.Keys(m))
	out(keys...)
	out(strconv.Itoa(slices.Max([]int{3, 9, 2})), strconv.Itoa(min(4, 2, 3)), strings.Repeat("ab", 3))
	xs = slices.Insert(xs, 1, "new", "two")
	xs = slices.Delete(xs, 0, 1)
	slices.Reverse(xs)
	out(xs...)
	xs = slices.Compact(slices.Clone(append(xs, xs[len(xs)-1])))
	out(strconv.Itoa(len(xs)), strconv.FormatBool(slices.Equal(xs, xs)))
	big := make([]int, 300)
	seed := uint32(1)
	for i := range big {
		seed = seed*1664525 + 1013904223
		big[i] = int(seed >> 20)
	}
	slices.Sort(big)
	out(strconv.FormatBool(slices.IsSorted(big)), strconv.Itoa(big[0]), strconv.Itoa(big[299]))
	type rec struct{ k, i int }
	rs := make([]rec, 100)
	for i := range rs {
		rs[i] = rec{i * 7 % 10, i}
	}
	slices.SortStableFunc(rs, func(a, b rec) int { return a.k - b.k })
	stable := true
	for i := 1; i < len(rs); i++ {
		if rs[i-1].k == rs[i].k && rs[i-1].i > rs[i].i {
			stable = false
		}
	}
	out(strconv.FormatBool(stable))
	for c := range slices.Chunk([]int{1, 2, 3, 4, 5}, 2) {
		out(strconv.Itoa(len(c)))
	}
}
