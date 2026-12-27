package checker

import (
	"github.com/microsoft/TypeScript/tsc/internal/ast"
)

// isUsedAfterStatement reports whether a variable of a variable statement is used after its declaration ends. That is
// always fine, and by far the most common case of isBlockScopedNameDeclaredBeforeUse.
func isUsedAfterStatement(declaration *ast.Node, usage *ast.Node) bool {
	for declaration.Kind == ast.KindBindingElement {
		declaration = declaration.Parent.Parent
	}
	return declaration.Kind == ast.KindVariableDeclaration && declaration.Pos() >= 0 && usage.Pos() >= declaration.End() &&
		declaration.Parent.Parent.Kind == ast.KindVariableStatement
}

// templateStarts holds the first bytes that a string needs to match one of some templates.
type templateStarts struct {
	bytes [4]uint64
	any   bool
}

func startsOfTemplates(templates []*Type) *templateStarts {
	s := &templateStarts{}
	for _, t := range templates {
		if t.flags&TypeFlagsTemplateLiteral == 0 || t.AsTemplateLiteralType().texts[0] == "" {
			s.any = true
			return s
		}
		b := t.AsTemplateLiteralType().texts[0][0]
		s.bytes[b>>6] |= 1 << (b & 63)
	}
	return s
}

func (s *templateStarts) canStart(t *Type) bool {
	if s.any {
		return true
	}
	text := getStringLiteralValue(t)
	return text != "" && s.bytes[text[0]>>6]&(1<<(text[0]&63)) != 0
}

// accessibilityOf returns only whether a property is private or protected.
func accessibilityOf(s *ast.Symbol) ast.ModifierFlags {
	if s.CheckFlags()&ast.CheckFlagsSynthetic == 0 && (s.Parent() == nil || s.Parent().Flags()&ast.SymbolFlagsClass == 0) {
		return 0
	}
	return getDeclarationModifierFlagsFromSymbol(s)
}
