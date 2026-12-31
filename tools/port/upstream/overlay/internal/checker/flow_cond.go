package checker

import (
	"github.com/microsoft/TypeScript/tsc/internal/ast"
	"github.com/microsoft/TypeScript/tsc/internal/goosert/words"
)

const (
	flowCondCacheSize = 1024
	flowCondCacheMask = flowCondCacheSize - 1
	flowCondMaskAll   = ^uint64(0)
	flowCondBitNoName = uint64(1)
)

type flowCondEntry struct {
	flow *ast.FlowNode
	mask uint64
}

func flowCondBit(hash uint32) uint64 {
	if hash == ast.NoFlowName {
		return flowCondBitNoName
	}
	b := hash & 63
	if b == 0 {
		b = 1
	}
	return uint64(1) << b
}

func flowCondNameBit(name string) uint64 {
	return flowCondBit(ast.FlowNameHash(name))
}

func (c *Checker) putFlowCondMask(flow *ast.FlowNode, mask uint64) {
	if c.condCache == nil {
		c.condCache = new([flowCondCacheSize]flowCondEntry)
	}
	idx := (words.Of(flow) >> 3) & flowCondCacheMask
	c.condCache[idx] = flowCondEntry{flow: flow, mask: mask}
}

func (c *Checker) recordFlowCond(flow *ast.FlowNode) {
	assumeTrue := flow.Flags&ast.FlowFlagsTrueCondition != 0
	mask := c.scanFlowCondition(flow.Node, assumeTrue, 0)
	c.putFlowCondMask(flow, mask)
}

func (c *Checker) recordFlowCallNoEffect(flow *ast.FlowNode) {
	c.putFlowCondMask(flow, 0)
}

func (c *Checker) scanFlowCondition(expr *ast.Node, assumeTrue bool, depth int) uint64 {
	if expr == nil || depth > 5 {
		return flowCondMaskAll
	}
	// Optional chain root or ?? / ??= left operand -> narrowTypeByOptionality.
	if ast.IsExpressionOfOptionalChainRoot(expr) ||
		(expr.Parent != nil && ast.IsBinaryExpression(expr.Parent) &&
			(expr.Parent.AsBinaryExpression().OperatorToken.Kind == ast.KindQuestionQuestionToken ||
				expr.Parent.AsBinaryExpression().OperatorToken.Kind == ast.KindQuestionQuestionEqualsToken) &&
			expr.Parent.AsBinaryExpression().Left == expr) {
		return c.scanFlowOperand(expr) | c.scanFlowOptChain(expr)
	}
	return c.scanFlowNarrow(expr, assumeTrue, depth)
}

func (c *Checker) scanFlowNarrow(expr *ast.Node, assumeTrue bool, depth int) uint64 {
	if expr == nil || depth > 5 {
		return flowCondMaskAll
	}
	switch expr.Kind {
	case ast.KindParenthesizedExpression, ast.KindNonNullExpression, ast.KindSatisfiesExpression:
		return c.scanFlowNarrow(expr.Expression(), assumeTrue, depth)
	case ast.KindPrefixUnaryExpression:
		if expr.AsPrefixUnaryExpression().Operator == ast.KindExclamationToken {
			return c.scanFlowNarrow(expr.AsPrefixUnaryExpression().Operand, !assumeTrue, depth)
		}
		return 0
	case ast.KindIdentifier:
		sym := c.getResolvedSymbolOrNil(expr)
		if sym == nil {
			return flowCondMaskAll
		}
		mask := flowCondNameBit(expr.Text())
		// Destructuring / parameter pseudo-reference discriminant candidate.
		if vd := c.getExportSymbolOfValueSymbolIfExported(sym).ValueDeclaration(); vd != nil &&
			(ast.IsBindingElement(vd) || ast.IsParameterDeclaration(vd)) && vd.Initializer() == nil && !hasDotDotDotToken(vd) {
			mask |= flowCondBitNoName
		}
		if c.isConstantVariable(sym) {
			decl := sym.ValueDeclaration()
			if decl != nil && ast.IsVariableDeclaration(decl) && decl.Type() == nil && decl.Initializer() != nil {
				mask |= c.scanFlowNarrow(decl.Initializer(), assumeTrue, depth+1)
				if mask == flowCondMaskAll {
					return flowCondMaskAll
				}
			}
			mask |= c.scanFlowDiscriminantAlias(sym)
		}
		return mask
	case ast.KindThisKeyword, ast.KindSuperKeyword:
		return flowCondBitNoName
	case ast.KindPropertyAccessExpression, ast.KindElementAccessExpression:
		mask := c.scanFlowOperand(expr)
		if mask == flowCondMaskAll {
			return flowCondMaskAll
		}
		if c.strictNullChecks {
			mask |= c.scanFlowOptChain(expr)
		}
		return mask
	case ast.KindCallExpression:
		var mask uint64
		for _, arg := range expr.Arguments() {
			mask |= c.scanFlowOperand(arg)
			if c.strictNullChecks {
				mask |= c.scanFlowOptChain(arg)
			}
			mask |= c.scanFlowDiscriminant(arg)
			if mask == flowCondMaskAll {
				return flowCondMaskAll
			}
		}
		callee := expr.Expression()
		if ast.IsPropertyAccessExpression(callee) {
			mask |= c.scanFlowOperand(callee.Expression())
		}
		return mask
	case ast.KindBinaryExpression:
		be := expr.AsBinaryExpression()
		op := be.OperatorToken.Kind
		switch op {
		case ast.KindEqualsToken, ast.KindBarBarEqualsToken, ast.KindAmpersandAmpersandEqualsToken, ast.KindQuestionQuestionEqualsToken:
			m := c.scanFlowNarrow(be.Right, assumeTrue, depth)
			if m == flowCondMaskAll {
				return flowCondMaskAll
			}
			return m | c.scanFlowTruthiness(be.Left)
		case ast.KindEqualsEqualsToken, ast.KindExclamationEqualsToken, ast.KindEqualsEqualsEqualsToken, ast.KindExclamationEqualsEqualsToken:
			left := c.getReferenceCandidate(be.Left)
			right := c.getReferenceCandidate(be.Right)
			if left.Kind == ast.KindTypeOfExpression && ast.IsStringLiteralLike(right) {
				return c.scanFlowTypeof(left)
			}
			if right.Kind == ast.KindTypeOfExpression && ast.IsStringLiteralLike(left) {
				return c.scanFlowTypeof(right)
			}
			mask := c.scanFlowOperand(left) | c.scanFlowOperand(right)
			if mask == flowCondMaskAll {
				return flowCondMaskAll
			}
			if c.strictNullChecks {
				mask |= c.scanFlowOptChain(left) | c.scanFlowOptChain(right)
			}
			mask |= c.scanFlowDiscriminant(left) | c.scanFlowDiscriminant(right)
			if mask == flowCondMaskAll {
				return flowCondMaskAll
			}
			// Boolean comparison: `x === true`, `x !== false`
			var boolExpr, boolLit *ast.Node
			if ast.IsBooleanLiteral(right) && !ast.IsAccessExpression(left) {
				boolExpr, boolLit = left, right
			} else if ast.IsBooleanLiteral(left) && !ast.IsAccessExpression(right) {
				boolExpr, boolLit = right, left
			}
			if boolExpr != nil {
				eq := op == ast.KindEqualsEqualsToken || op == ast.KindEqualsEqualsEqualsToken
				nextTrue := (assumeTrue == (boolLit.Kind == ast.KindTrueKeyword)) == eq
				mask |= c.scanFlowNarrow(boolExpr, nextTrue, depth)
			}
			return mask
		case ast.KindInstanceOfKeyword:
			left := c.getReferenceCandidate(be.Left)
			mask := c.scanFlowOperand(left)
			if assumeTrue && c.strictNullChecks {
				mask |= c.scanFlowOptChain(left)
			}
			return mask
		case ast.KindInKeyword:
			target := c.getReferenceCandidate(be.Right)
			return c.scanFlowOperand(target)
		case ast.KindCommaToken:
			return c.scanFlowNarrow(be.Right, assumeTrue, depth)
		case ast.KindAmpersandAmpersandToken:
			if !assumeTrue {
				return flowCondMaskAll
			}
			m := c.scanFlowNarrow(be.Left, true, depth)
			if m == flowCondMaskAll {
				return flowCondMaskAll
			}
			return m | c.scanFlowNarrow(be.Right, true, depth)
		case ast.KindBarBarToken:
			if assumeTrue {
				return flowCondMaskAll
			}
			m := c.scanFlowNarrow(be.Left, false, depth)
			if m == flowCondMaskAll {
				return flowCondMaskAll
			}
			return m | c.scanFlowNarrow(be.Right, false, depth)
		}
		return 0
	}
	return 0
}

func (c *Checker) scanFlowTruthiness(expr *ast.Node) uint64 {
	mask := c.scanFlowOperand(expr)
	if mask == flowCondMaskAll {
		return flowCondMaskAll
	}
	if c.strictNullChecks {
		mask |= c.scanFlowOptChain(expr)
	}
	return mask | c.scanFlowDiscriminant(expr)
}

func (c *Checker) scanFlowTypeof(typeOfExpr *ast.Node) uint64 {
	target := c.getReferenceCandidate(typeOfExpr.AsTypeOfExpression().Expression)
	mask := c.scanFlowOperand(target)
	if mask == flowCondMaskAll {
		return flowCondMaskAll
	}
	if c.strictNullChecks {
		mask |= c.scanFlowOptChain(target)
	}
	return mask | c.scanFlowDiscriminant(target)
}

func (c *Checker) scanFlowDiscriminant(expr *ast.Node) uint64 {
	if expr == nil {
		return 0
	}
	if ast.IsIdentifier(expr) {
		sym := c.getResolvedSymbolOrNil(expr)
		if sym == nil {
			return flowCondMaskAll
		}
		var mask uint64
		if vd := c.getExportSymbolOfValueSymbolIfExported(sym).ValueDeclaration(); vd != nil &&
			(ast.IsBindingElement(vd) || ast.IsParameterDeclaration(vd)) && vd.Initializer() == nil && !hasDotDotDotToken(vd) {
			mask |= flowCondBitNoName
		}
		if c.isConstantVariable(sym) {
			mask |= c.scanFlowDiscriminantAlias(sym)
		}
		return mask
	}
	return 0
}

func (c *Checker) scanFlowDiscriminantAlias(sym *ast.Symbol) uint64 {
	decl := sym.ValueDeclaration()
	if decl == nil {
		return 0
	}
	if init := getCandidateVariableDeclarationInitializer(decl); init != nil && ast.IsAccessExpression(init) {
		return c.scanFlowOperand(init.Expression())
	}
	if ast.IsBindingElement(decl) && decl.Initializer() == nil && decl.Parent != nil && decl.Parent.Parent != nil {
		if init := getCandidateVariableDeclarationInitializer(decl.Parent.Parent); init != nil && (ast.IsIdentifier(init) || ast.IsAccessExpression(init)) {
			return c.scanFlowOperand(init)
		}
	}
	return 0
}

func (c *Checker) scanFlowOperand(node *ast.Node) uint64 {
	for node != nil {
		node = c.getReferenceCandidate(node)
		switch node.Kind {
		case ast.KindPropertyAccessExpression:
			node = node.Expression()
		case ast.KindElementAccessExpression:
			arg := node.AsElementAccessExpression().ArgumentExpression
			if !ast.IsStringLiteralLike(arg) && !ast.IsNumericLiteral(arg) {
				return flowCondMaskAll
			}
			node = node.Expression()
		case ast.KindIdentifier:
			if c.getResolvedSymbolOrNil(node) == nil {
				return flowCondMaskAll
			}
			return flowCondNameBit(node.Text())
		case ast.KindThisKeyword, ast.KindSuperKeyword, ast.KindCallExpression, ast.KindNewExpression, ast.KindMetaProperty:
			return flowCondBitNoName
		case ast.KindNonNullExpression, ast.KindSatisfiesExpression:
			node = node.Expression()
		default:
			return 0
		}
	}
	return 0
}

func (c *Checker) scanFlowOptChain(node *ast.Node) uint64 {
	var mask uint64
	for node != nil {
		for node.Kind == ast.KindParenthesizedExpression || node.Kind == ast.KindNonNullExpression {
			node = node.Expression()
		}
		if !ast.IsOptionalChain(node) {
			break
		}
		node = node.Expression()
		part := ast.SkipParentheses(node)
		for part.Kind == ast.KindNonNullExpression {
			part = ast.SkipParentheses(part.Expression())
		}
		if ast.IsElementAccessExpression(part) && ast.IsEntityNameExpression(part.AsElementAccessExpression().ArgumentExpression) {
			return flowCondMaskAll
		}
		mask |= c.scanFlowOperand(part)
		if mask == flowCondMaskAll {
			return flowCondMaskAll
		}
	}
	return mask
}
