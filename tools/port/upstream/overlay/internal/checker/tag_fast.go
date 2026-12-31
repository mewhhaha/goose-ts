package checker

import (
	"github.com/microsoft/TypeScript/tsc/internal/ast"
	"github.com/microsoft/TypeScript/tsc/internal/collections"
	"github.com/microsoft/TypeScript/tsc/internal/goosert/words"
)

// getOrCreateJsxIntrinsicSignature caches the synthetic signature (and its isolated
// signature type) for JSX intrinsic elements keyed by (result, elementType), so
// JSX.LibraryManagedAttributes<C, P> hits the type-alias instantiation cache on every
// repeated <div>/<span>/<View> instead of creating a fresh signature type each time.
func (c *Checker) getOrCreateJsxIntrinsicSignature(result *Type, elementType *Type) *Signature {
	q := pairKey(answersJsxIntrinsicSig, words.Of(result), words.Of(elementType))
	if existing := words.At[Signature](c.answers.find(q)); existing != nil {
		return existing
	}
	parameterSymbol := c.newSymbol(ast.SymbolFlagsFunctionScopedVariable, "props")
	c.valueSymbolLinks.Get(parameterSymbol).resolvedType = result
	sig := c.newSignature(SignatureFlagsNone, nil, nil, nil, []*ast.Symbol{parameterSymbol}, elementType, nil, 1)
	// Populate isolatedSignatureType before publishing so concurrent common workers only read it.
	c.getOrCreateTypeFromSignature(sig)
	return words.At[Signature](c.answers.intern(q, words.Of(sig)))
}

// WarmSourceElements checks statements [mid, end) of sourceFile into the shared common checker
// caches while discarding all local diagnostics and stopping early if the owner finishes or
// an error in this worker's own files becomes ready for early recheck.
func (c *Checker) WarmSourceElements(sourceFile *ast.SourceFile, mid, end int, fileSlot uint32, expectedFile uint32, genSlot uint32, expectedGen uint32, badOwnerSlot uint32) {
	stmts := sourceFile.Statements.Nodes
	if mid < 0 {
		mid = 0
	}
	if end > len(stmts) {
		end = len(stmts)
	}
	if mid >= end {
		return
	}
	savedDiag := c.diagnostics
	savedSugg := c.suggestionDiagnostics
	savedNode := c.currentNode
	savedUnreach := c.withinUnreachableCode
	savedActive := c.ActiveStmtPtr
	savedDef := c.ActiveDefSlot
	links := c.sourceFileLinks.Get(sourceFile)
	savedDeferred := links.deferredNodes
	c.diagnostics = ast.DiagnosticsCollection{}
	c.suggestionDiagnostics = ast.DiagnosticsCollection{}
	c.ActiveStmtPtr = nil
	c.ActiveDefSlot = 0
	links.deferredNodes = collections.OrderedSet[*ast.Node]{}

	for i := mid; i < end; i++ {
		if *words.At[uint32](fileSlot) != expectedFile || *words.At[uint32](genSlot) != expectedGen {
			break
		}
		if badOwnerSlot != 0 && *words.At[uint32](badOwnerSlot) != 0 {
			break
		}
		c.checkSourceElement(stmts[i])
	}
	for _, node := range links.deferredNodes.Slice() {
		if *words.At[uint32](fileSlot) != expectedFile || *words.At[uint32](genSlot) != expectedGen {
			break
		}
		if badOwnerSlot != 0 && *words.At[uint32](badOwnerSlot) != 0 {
			break
		}
		c.checkDeferredNode(node)
	}

	links.deferredNodes = savedDeferred
	c.ActiveDefSlot = savedDef
	c.ActiveStmtPtr = savedActive
	c.withinUnreachableCode = savedUnreach
	c.currentNode = savedNode
	c.suggestionDiagnostics = savedSugg
	c.diagnostics = savedDiag
}

// WarmDeferredNodes checks deferred nodes [mid, end) from another worker's active deferred-node
// slice into the shared common checker caches while discarding all local diagnostics.
func (c *Checker) WarmDeferredNodes(defPtr uint32, mid, end int, defSlot uint32, expectedDef uint32, genSlot uint32, expectedGen uint32, badOwnerSlot uint32) {
	if defPtr == 0 || mid >= end {
		return
	}
	savedDiag := c.diagnostics
	savedSugg := c.suggestionDiagnostics
	savedNode := c.currentNode
	savedUnreach := c.withinUnreachableCode
	savedActive := c.ActiveStmtPtr
	savedDef := c.ActiveDefSlot
	c.diagnostics = ast.DiagnosticsCollection{}
	c.suggestionDiagnostics = ast.DiagnosticsCollection{}
	c.ActiveStmtPtr = nil
	c.ActiveDefSlot = 0

	for i := mid; i < end; i++ {
		if *words.At[uint32](defSlot) != expectedDef || *words.At[uint32](genSlot) != expectedGen {
			break
		}
		if badOwnerSlot != 0 && *words.At[uint32](badOwnerSlot) != 0 {
			break
		}
		if node := words.At[ast.Node](*words.At[uint32](defPtr + uint32(i))); node != nil {
			c.checkDeferredNode(node)
		}
	}

	c.ActiveDefSlot = savedDef
	c.ActiveStmtPtr = savedActive
	c.withinUnreachableCode = savedUnreach
	c.currentNode = savedNode
	c.suggestionDiagnostics = savedSugg
	c.diagnostics = savedDiag
}
