import sys
from pathlib import Path
d=Path(sys.argv[1])/'internal/checker'
(d/'trace.go').write_text(Path(__file__).with_name('trace.go.txt').read_text())
p=d/'checker.go'; s=p.read_text()
def sub(a,b):
    global s
    assert s.count(a)==1,(s.count(a),a); s=s.replace(a,b)
sub('''		contextualSignature := c.getContextualSignature(node)
		// If a type check is started at a function expression that is an argument''','''		contextualSignature := c.getContextualSignature(node)
		if c.traced(node) {
			more := "mode " + strconv.Itoa(int(checkMode)) + " done " + strconv.Itoa(int(links.flags&NodeCheckFlagsContextChecked)) + " depth " + strconv.Itoa(len(c.typeResolutions))
			if contextualSignature == nil {
				more += " NOCONTEXT"
			} else if len(contextualSignature.parameters) > 0 {
				more += " context " + strconv.Itoa(int(words.Of(contextualSignature)))
			}
			c.tell("contextual", node, nil, more)
		}
		// If a type check is started at a function expression that is an argument''')
sub('''func (c *Checker) assignParameterType(parameter *ast.Symbol, contextualType *Type) {
	links := c.linksOf(parameter)
''','''func (c *Checker) assignParameterType(parameter *ast.Symbol, contextualType *Type) {
	links := c.linksOf(parameter)
	if d := parameter.ValueDeclaration(); d != nil && c.traced(d) {
		c.tell("assign, has", d, links.resolvedType, "")
		c.tell("assign, gets", d, contextualType, "")
	}
''')
sub('''		if links.resolvedType == nil && !c.isParameterOfContextSensitiveSignature(symbol) {
			links.resolvedType = t
		}
		return t
''','''		if links.resolvedType == nil && !c.isParameterOfContextSensitiveSignature(symbol) {
			links.resolvedType = t
		}
		if d := symbol.ValueDeclaration(); d != nil && c.traced(d) {
			c.tell("found "+symbol.Name(), d, t, "depth "+strconv.Itoa(len(c.typeResolutions))+" circ "+strconv.Itoa(c.circularities))
			if d.Kind == ast.KindVariableDeclaration {
				c.tellMiddleware(d)
			}
		}
		return t
''')
a='func (c *Checker) getReturnTypeFromBody(fn *ast.Node, checkMode CheckMode) *Type {\n'
sub(a,a+'''	if c.traced(fn) {
		c.tell("body start", fn, nil, "mode "+strconv.Itoa(int(checkMode))+" depth "+strconv.Itoa(len(c.typeResolutions)))
		t := c.getReturnTypeFromBodyNow(fn, checkMode)
		c.tell("body end", fn, t, "mode "+strconv.Itoa(int(checkMode))+" circ "+strconv.Itoa(c.circularities))
		return t
	}
	return c.getReturnTypeFromBodyNow(fn, checkMode)
}

func (c *Checker) getReturnTypeFromBodyNow(fn *ast.Node, checkMode CheckMode) *Type {
''')
if '"strconv"' not in s[:3000]: s=s.replace('import (\n','import (\n\t"strconv"\n',1)
p.write_text(s)
