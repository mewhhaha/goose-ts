package main

import (
	"strconv"
	"unsafe"

	"github.com/mewhhaha/ts-goose/tools/port/host"
)

type node struct {
	kind   int
	parent *node
}

type mark struct{}

type inner struct {
	mark
	node
	name string
}

type data struct{ symbol int }

type middle struct {
	inner
	data
	count int
}

type alpha struct{ middle }
type beta struct {
	middle
	extra string
}

func (d *data) box() *data      { return d }
func (m *middle) base() *middle { return m }
func (n *node) asNode() *node   { return n }
func (n *node) alpha() *alpha   { return (*alpha)(unsafe.Pointer(n)) }
func (n *node) beta() *beta     { return (*beta)(unsafe.Pointer(n)) }
func (n *node) text() string {
	switch n.kind {
	case 1:
		return "alpha " + n.alpha().name + strconv.Itoa(n.alpha().count)
	case 2:
		return "beta " + n.beta().extra + strconv.Itoa(n.beta().box().symbol)
	}
	return "?"
}

type shared node

func (s *shared) set(p *node) { s.parent = p }

func main() {
	a := &alpha{}
	a.kind, a.name, a.count = 1, "a", 5
	b := &beta{extra: "x"}
	b.kind = 2
	b.data.symbol = 9
	b.base().count = 3
	nodes := []*node{a.asNode(), b.asNode()}
	(*shared)(nodes[1]).set(nodes[0])
	for _, n := range nodes {
		host.WriteStdout(n.text() + "\n")
	}
	host.WriteStdout(b.parent.text() + strconv.Itoa(nodes[1].beta().base().count) + strconv.FormatBool(nodes[1].beta() == b) + "\n")
}

type union struct {
	middle
	types int
}

type reduced struct {
	union
	origin string
}

func (n *node) union() *union     { return (*union)(unsafe.Pointer(n)) }
func (n *node) reduced() *reduced { return (*reduced)(unsafe.Pointer(n)) }

func init() {
	r := &reduced{origin: "o"}
	r.types = 7
	n := r.asNode()
	n.union().types++
	host.WriteStdout(strconv.Itoa(n.reduced().types) + n.reduced().origin + strconv.FormatBool(n.union().asNode() == n) + "\n")
}

type owner struct {
	pair [2]alpha
}

func init() {
	o := &owner{}
	first, second := o.pair[0].asNode(), o.pair[1].asNode()
	other := &beta{}
	other.kind = 5
	first.kind, second.kind = 3, 4
	host.WriteStdout(strconv.Itoa(int(first.kind)) + strconv.Itoa(int(second.kind)) + strconv.Itoa(int(other.kind)) +
		strconv.FormatBool(first == o.pair[0].asNode()) + strconv.FormatBool(first == second) + "\n")
}
