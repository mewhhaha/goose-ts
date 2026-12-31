package checker

import (
	"slices"

	"github.com/microsoft/TypeScript/tsc/internal/ast"
	"github.com/microsoft/TypeScript/tsc/internal/goosert/words"
)

const (
	flowCondCacheSize = 16384
	flowCondCacheMask = flowCondCacheSize - 1
	flowCondMaskAll   = (uint64(1) << 54) - 1
	flowCondBitNoName = uint64(1)
	flowCondHasBranch = uint8(1)
	flowCondSeenOnce  = uint8(2)
)

type flowCondEntry struct {
	flow   *ast.FlowNode
	skipTo *ast.FlowNode
	meta   uint64 // bits 0..53: mask, bits 54..55: flags, bits 56..63: depth
}

func packFlowCondMeta(mask uint64, depth uint16, flags uint8) uint64 {
	return (mask & flowCondMaskAll) | (uint64(flags&3) << 54) | (uint64(depth) << 56)
}

func flowCondBit(hash uint32) uint64 {
	if hash == ast.NoFlowName {
		return flowCondBitNoName
	}
	b := hash & 63
	if b == 0 || b >= 54 {
		b = (hash % 53) + 1
	}
	return uint64(1) << b
}

func flowCondNameBit(name string) uint64 {
	return flowCondBit(ast.FlowNameHash(name))
}

func (c *Checker) putFlowCondEntry(flow, skipTo *ast.FlowNode, mask uint64, depth uint16, flags uint8) {
	if c.condCache == nil {
		c.condCache = new([flowCondCacheSize]flowCondEntry)
	}
	idx := (words.Of(flow) >> 3) & flowCondCacheMask
	c.condCache[idx] = flowCondEntry{flow: flow, skipTo: skipTo, meta: packFlowCondMeta(mask, depth, flags)}
}

func (c *Checker) scanFlowAssignment(node *ast.Node) uint64 {
	if node == nil {
		return flowCondMaskAll
	}
	if node.Kind == ast.KindIdentifier {
		return c.scanFlowOperand(node)
	}
	if node.Kind == ast.KindVariableDeclaration && node.Parent != nil && node.Parent.Parent != nil && node.Parent.Parent.Kind == ast.KindVariableStatement {
		if name := node.Name(); name != nil && name.Kind == ast.KindIdentifier {
			return flowCondNameBit(name.Text())
		}
	}
	return flowCondMaskAll
}

func (c *Checker) stepFlowSkip(cur *ast.FlowNode, scanCond bool) (*ast.FlowNode, uint64, uint16, uint8, bool) {
	if cur == nil {
		return nil, 0, 0, 0, false
	}
	if c.condCache != nil {
		if e := &c.condCache[(words.Of(cur)>>3)&flowCondCacheMask]; e.flow == cur {
			meta := e.meta
			mask := meta & flowCondMaskAll
			if e.skipTo != nil && mask != flowCondMaskAll {
				return e.skipTo, mask, uint16(meta >> 56), uint8((meta >> 54) & 3), true
			}
			return nil, 0, 0, 0, false
		}
	}
	flags := cur.Flags
	switch {
	case flags&ast.FlowFlagsCondition != 0:
		if !scanCond {
			return nil, 0, 0, 0, false
		}
		m := c.scanFlowCondition(cur.Node, flags&ast.FlowFlagsTrueCondition != 0, 0)
		if m == flowCondMaskAll {
			c.putFlowCondEntry(cur, nil, flowCondMaskAll, 0, 0)
			return nil, 0, 0, 0, false
		}
		c.putFlowCondEntry(cur, cur.Antecedent, m, 1, 0)
		return cur.Antecedent, m, 1, 0, true
	case flags&ast.FlowFlagsSwitchClause != 0:
		if !scanCond {
			return nil, 0, 0, 0, false
		}
		m := c.scanFlowSwitchClause(cur)
		if m == flowCondMaskAll {
			c.putFlowCondEntry(cur, nil, flowCondMaskAll, 0, 0)
			return nil, 0, 0, 0, false
		}
		c.putFlowCondEntry(cur, cur.Antecedent, m, 1, 0)
		return cur.Antecedent, m, 1, 0, true
	case flags&ast.FlowFlagsAssignment != 0:
		m := c.scanFlowAssignment(cur.Node)
		if m == flowCondMaskAll {
			c.putFlowCondEntry(cur, nil, flowCondMaskAll, 0, 0)
			return nil, 0, 0, 0, false
		}
		c.putFlowCondEntry(cur, cur.Antecedent, m, 0, 0)
		return cur.Antecedent, m, 0, 0, true
	case flags&ast.FlowFlagsArrayMutation != 0:
		return cur.Antecedent, 0, 0, flowCondHasBranch, true
	case flags&ast.FlowFlagsBranchLabel != 0:
		if cur.Antecedents != nil && cur.Antecedents.Next == nil {
			return cur.Antecedents.Flow, 0, 0, flowCondHasBranch, true
		}
		return nil, 0, 0, 0, false
	case flags&ast.FlowFlagsLoopLabel != 0:
		if cur.Antecedents != nil && cur.Antecedents.Next == nil {
			return cur.Antecedents.Flow, 0, 0, 0, true
		}
		return nil, 0, 0, 0, false
	default:
		return nil, 0, 0, 0, false
	}
}

func (c *Checker) extendFlowSkip(next *ast.FlowNode, mask uint64, depth uint16, flags uint8) (*ast.FlowNode, uint64, uint16, uint8) {
	for range 16 {
		if next == nil || depth >= 180 {
			break
		}
		n2, m2, d2, f2, ok := c.stepFlowSkip(next, false)
		if !ok || mask|m2 == flowCondMaskAll || int(depth)+int(d2) >= 200 {
			break
		}
		next = n2
		mask |= m2
		depth += d2
		flags |= f2
	}
	return next, mask, depth, flags
}

func (c *Checker) scanFlowSwitchClause(flow *ast.FlowNode) uint64 {
	data := flow.Node.AsFlowSwitchClauseData()
	expr := ast.SkipParentheses(data.SwitchStatement.Expression())
	if expr.Kind == ast.KindTrueKeyword {
		return flowCondMaskAll
	}
	if expr.Kind == ast.KindTypeOfExpression {
		return c.scanFlowTypeof(expr)
	}
	return c.scanFlowTruthiness(expr)
}

func (c *Checker) recordFlowSwitchClause(flow *ast.FlowNode) {
	mask := c.scanFlowSwitchClause(flow)
	if mask == flowCondMaskAll {
		c.putFlowCondEntry(flow, nil, flowCondMaskAll, 0, 0)
		return
	}
	skipTo, mask, depth, flags := c.extendFlowSkip(flow.Antecedent, mask, 1, 0)
	c.putFlowCondEntry(flow, skipTo, mask, depth, flags)
}

func (c *Checker) recordFlowCond(flow *ast.FlowNode) {
	assumeTrue := flow.Flags&ast.FlowFlagsTrueCondition != 0
	mask := c.scanFlowCondition(flow.Node, assumeTrue, 0)
	if mask == flowCondMaskAll {
		c.putFlowCondEntry(flow, nil, flowCondMaskAll, 0, 0)
		return
	}
	skipTo, mask, depth, flags := c.extendFlowSkip(flow.Antecedent, mask, 1, 0)
	c.putFlowCondEntry(flow, skipTo, mask, depth, flags)
}

func (c *Checker) recordFlowCallNoEffect(flow *ast.FlowNode) {
	skipTo, mask, depth, flags := c.extendFlowSkip(flow.Antecedent, 0, 0, 0)
	c.putFlowCondEntry(flow, skipTo, mask, depth, flags)
}

func (c *Checker) recordFlowCallAssert(flow *ast.FlowNode, predicate *TypePredicate) {
	var mask uint64
	if predicate.t != nil {
		arg := c.getTypePredicateArgument(predicate, flow.Node)
		if arg == nil {
			mask = 0
		} else {
			mask = c.scanFlowOperand(arg)
		}
	} else if predicate.kind == TypePredicateKindAssertsIdentifier && predicate.parameterIndex >= 0 && int(predicate.parameterIndex) < len(flow.Node.Arguments()) {
		arg := ast.SkipParentheses(flow.Node.Arguments()[predicate.parameterIndex])
		if arg.Kind == ast.KindFalseKeyword {
			c.putFlowCondEntry(flow, nil, flowCondMaskAll, 0, 0)
			return
		}
		mask = c.scanFlowCondition(arg, true, 0)
	} else {
		mask = 0
	}
	if mask == flowCondMaskAll {
		c.putFlowCondEntry(flow, nil, flowCondMaskAll, 0, 0)
		return
	}
	skipTo, mask, depth, flags := c.extendFlowSkip(flow.Antecedent, mask, 1, 0)
	c.putFlowCondEntry(flow, skipTo, mask, depth, flags)
}

func (c *Checker) recordFlowBranch(flow *ast.FlowNode) {
	// Gate on 2nd visit: single-visit branch labels never benefit from diamond scanning.
	idx := (words.Of(flow) >> 3) & flowCondCacheMask
	if c.condCache == nil {
		c.condCache = new([flowCondCacheSize]flowCondEntry)
	}
	if e := &c.condCache[idx]; e.flow != flow {
		*e = flowCondEntry{flow: flow, skipTo: nil, meta: packFlowCondMeta(flowCondMaskAll, 0, flowCondSeenOnce)}
		return
	} else if uint8((e.meta>>54)&3) != flowCondSeenOnce {
		return
	}
	ants := flow.Antecedents
	if ants == nil || ants.Next == nil {
		return
	}
	var path [25]*ast.FlowNode
	var pMask [25]uint64
	var pDepth [25]uint16
	path[0] = ants.Flow
	n := 1
	for n <= 24 {
		next, m, d, _, ok := c.stepFlowSkip(path[n-1], true)
		if !ok || pMask[n-1]|m == flowCondMaskAll || int(pDepth[n-1])+int(d) >= 180 {
			break
		}
		path[n] = next
		pMask[n] = pMask[n-1] | m
		pDepth[n] = pDepth[n-1] + d
		n++
	}
	domIdx := 0
	var totalMask uint64
	var maxDepth uint16
	for list := ants.Next; list != nil; list = list.Next {
		cur := list.Flow
		var bMask uint64
		var bDepth uint16
		matched := false
		for steps := 0; steps <= 24; steps++ {
			for j := domIdx; j < n; j++ {
				if cur == path[j] {
					if j > domIdx {
						maxDepth += pDepth[j] - pDepth[domIdx]
						domIdx = j
					}
					totalMask |= bMask
					if bDepth > maxDepth {
						maxDepth = bDepth
					}
					matched = true
					break
				}
			}
			if matched || steps == 24 {
				break
			}
			next, m, d, _, ok := c.stepFlowSkip(cur, true)
			if !ok || bMask|m == flowCondMaskAll || int(bDepth)+int(d) >= 180 {
				break
			}
			cur = next
			bMask |= m
			bDepth += d
		}
		if !matched {
			c.putFlowCondEntry(flow, nil, flowCondMaskAll, 0, 0)
			return
		}
	}
	dom := path[domIdx]
	finalMask := totalMask | pMask[domIdx]
	if finalMask == flowCondMaskAll {
		c.putFlowCondEntry(flow, nil, flowCondMaskAll, 0, 0)
		return
	}
	finalDepth := maxDepth
	if pDepth[domIdx] > finalDepth {
		finalDepth = pDepth[domIdx]
	}
	finalDepth++
	if finalDepth >= 200 {
		c.putFlowCondEntry(flow, nil, flowCondMaskAll, 0, 0)
		return
	}
	skipTo, finalMask, finalDepth, _ := c.extendFlowSkip(dom, finalMask, finalDepth, flowCondHasBranch)
	c.putFlowCondEntry(flow, skipTo, finalMask, finalDepth, flowCondHasBranch)
}

func (c *Checker) finishFlowBranch(f *FlowState, resT *Type, resInc bool) (*Type, bool) {
	if resT == f.declaredType && f.declaredType == f.initialType {
		return resT, false
	}
	if resT == c.unknownUnionType {
		resT = c.unknownType
	}
	if resT != f.declaredType && resT.flags&f.declaredType.flags&TypeFlagsUnion != 0 && slices.Equal(resT.AsUnionType().types, f.declaredType.AsUnionType().types) {
		resT = f.declaredType
	}
	if resInc && resT.flags&TypeFlagsNever != 0 {
		resT = c.silentNeverType
	}
	return resT, resInc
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
