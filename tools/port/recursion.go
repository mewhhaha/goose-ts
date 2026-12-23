package main

import (
	"regexp"
	"sort"
)

// callGraph finds the functions Goose needs marked recursive.
type callGraph struct {
	edges map[string]map[string]bool
}

func newCallGraph() *callGraph { return &callGraph{edges: map[string]map[string]bool{}} }

func (g *callGraph) node(name string) {
	if g.edges[name] == nil {
		g.edges[name] = map[string]bool{}
	}
}

func (g *callGraph) edge(from, to string) {
	g.node(from)
	g.edges[from][to] = true
}

// cyclic returns the functions that can reach themselves.
func (g *callGraph) cyclic() map[string]bool {
	index, low := map[string]int{}, map[string]int{}
	onStack := map[string]bool{}
	var stack []string
	result := map[string]bool{}
	var visit func(string)
	visit = func(v string) {
		index[v] = len(index) + 1
		low[v] = index[v]
		stack = append(stack, v)
		onStack[v] = true
		for w := range g.edges[v] {
			if index[w] == 0 {
				visit(w)
				low[v] = min(low[v], low[w])
			} else if onStack[w] {
				low[v] = min(low[v], index[w])
			}
		}
		if low[v] == index[v] {
			var group []string
			for {
				w := stack[len(stack)-1]
				stack = stack[:len(stack)-1]
				onStack[w] = false
				group = append(group, w)
				if w == v {
					break
				}
			}
			if len(group) > 1 || g.edges[v][v] {
				for _, w := range group {
					result[w] = true
				}
			}
		}
	}
	names := make([]string, 0, len(g.edges))
	for n := range g.edges {
		names = append(names, n)
	}
	sort.Strings(names)
	for _, n := range names {
		if index[n] == 0 {
			visit(n)
		}
	}
	return result
}

// recursiveMark stands for the recursive keyword until the whole call graph is known.
func recursiveMark(name string) string { return "\x01" + name + "\x01" }

var markPattern = regexp.MustCompile("\x01([^\x01]*)\x01")

func resolveMarks(text string, cyclic map[string]bool) string {
	return markPattern.ReplaceAllStringFunc(text, func(m string) string {
		if cyclic[m[1:len(m)-1]] {
			return "recursive "
		}
		return ""
	})
}
