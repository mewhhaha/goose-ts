package main

import (
	"regexp"
	"sort"
	"strings"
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

var (
	comments = regexp.MustCompile(`/\*[^*]*\*/|"[^"]*"`)
	words    = regexp.MustCompile(`[A-Za-z_0-9]+`)
)

// weight estimates the size of a function body.
func weight(text string) int {
	return len(words.FindAllString(comments.ReplaceAllString(text, ""), -1))
}

// inlined chooses the functions that are copied into their callers. Goose copies nothing but the simplest functions into
// recursive ones unless told to, and most of a translated program is recursive because of its calls through values.
func (t *translator) inlined(cyclic map[string]bool) map[string]bool {
	uses := map[string]int{}
	count := func(text string) {
		for _, m := range calls.FindAllStringSubmatch(text, -1) {
			if t.sizes[m[1]] > 0 {
				uses[m[1]]++
			}
		}
	}
	for _, b := range t.files {
		count(b.String())
	}
	for _, h := range t.helpers {
		count(h)
	}
	chosen := map[string]bool{}
	for name, size := range t.sizes {
		n := uses[name] - 1 // the definition
		if !cyclic[name] && !strings.HasPrefix(name, "init_") &&
			!strings.HasSuffix(name, "Slow") && !strings.HasSuffix(name, "Miss") &&
			!strings.HasSuffix(name, "Fallback") && !strings.HasSuffix(name, "WithAlias") &&
			(size <= 45 || (size <= 150 && n <= 1 || size*n <= 400) &&
				!strings.Contains(name, "Error") && !strings.Contains(name, "checkGrammar") &&
				!strings.Contains(name, "Diagnostic") && !strings.HasPrefix(name, "Checker_report")) {
			chosen[name] = true
		}
	}
	return chosen
}

func resolveMarks(text string, cyclic, inlined map[string]bool) string {
	return markPattern.ReplaceAllStringFunc(text, func(m string) string {
		switch name := m[1 : len(m)-1]; {
		case cyclic[name] || !inlined[name] && (strings.HasSuffix(name, "Slow") || strings.HasSuffix(name, "Miss") || strings.HasSuffix(name, "Fallback")):
			return "recursive "
		case inlined[name]:
			return "inline "
		}
		return ""
	})
}
