package checker

import (
	"maps"
	"math"
	"slices"
	"strconv"
	"strings"

	"github.com/microsoft/TypeScript/tsc/internal/ast"
	"github.com/microsoft/TypeScript/tsc/internal/core"
	"github.com/microsoft/TypeScript/tsc/internal/diagnostics"
	"github.com/microsoft/TypeScript/tsc/internal/goosert/host"
	"github.com/microsoft/TypeScript/tsc/internal/goosert/words"
	"github.com/microsoft/TypeScript/tsc/internal/jsnum"
)

// The processes that check a program tell each other the types of variables and
// the return types of functions that have no annotation. A process that has
// worked out such a type describes it in memory that all of them share, and the others build it from the description
// instead of checking the initializer or the body again.
//
// A description is a graph of records. A record is a kind and the numbers of other records, and of symbols and nodes,
// which exist since before the fork and so are the same in every process. Only the owner of a part of the memory writes
// there, and it announces a type after its last record. The checker that owns a file works out all types in it itself.

const (
	shareSlots      = 1 << 14 // a power of two
	shareSlotWords  = 2
	sharePartWords  = 1 << 20
	shareProcesses  = 16
	shareMaxText    = 1 << 12
	shareMaxMembers = 1 << 14
)

const (
	shareInitial uint32 = iota + 1
	shareString
	shareNumber
	shareBigInt
	shareEnum
	shareUnique
	shareUnion
	shareOrigin
	shareIntersection
	shareThis
	shareParameter
	shareIndex
	shareIndexedAccess
	shareTemplate
	shareMapping
	shareReference
	shareTuple
	shareClass
	shareNode
	shareInstance
	shareConditional
	shareDeclared
	shareSignature
	shareLiteral
)

var (
	shareBase  uint32 // of the memory, or 0 if there is none
	shareRank  int
	shareCount int
	shareNext  uint32
	shareEnd   uint32
	shareUsed  int
	shareFiles uint32 // a word for each file of the program: see TakeFile
)

const (
	fileIsTaken    uint32 = 1
	fileIsReturned uint32 = 2
)

// PrepareSharing makes the memory. It is called before the fork.
func PrepareSharing(processes int, files int) {
	shareCount = min(processes, shareProcesses)
	shareBase = host.ShareWords(shareCount*sharePartWords + files)
	shareFiles = shareBase + uint32(shareCount*sharePartWords)
}

// StartSharing tells a process its number after the fork.
func StartSharing(rank int, count int) {
	if count < 2 || rank >= shareCount {
		shareBase = 0
		return
	}
	shareCount = min(count, shareCount)
	shareRank = rank
	shareNext = shareBase + uint32(rank*sharePartWords) + shareSlots*shareSlotWords
	shareEnd = shareBase + uint32((rank+1)*sharePartWords)
}

// TakeFile reports whether this process is to check a file, by its index in the program. Two processes that ask at the
// same moment can both be told so.
func TakeFile(file int, owns bool) bool {
	at := shareFiles + uint32(file)
	if state := shareLoad(at); state == fileIsTaken || state == fileIsReturned && !owns {
		return false
	}
	shareStore(at, fileIsTaken)
	return true
}

// ReturnFile leaves a file to the checker that owns it.
func ReturnFile(file int) { shareStore(shareFiles+uint32(file), fileIsReturned) }

// IsFree reports whether no process has taken a file.
func IsFree(file int) bool { return shareLoad(shareFiles+uint32(file)) == 0 }

type typeSharing struct {
	index   int
	visited *ast.SourceFile // of another checker, but checked here
	owner   func(file *ast.SourceFile) int
	initial []*Type          // by id, what every checker makes when it starts
	written map[*Type]uint32 // the record, or 0 if the type cannot be described
	read    map[uint32]*Type
}

func (c *Checker) StartSharing(index int, owner func(file *ast.SourceFile) int) {
	if shareBase != 0 {
		c.sharing = &typeSharing{index: index, owner: owner, initial: c.initialTypes, written: make(map[*Type]uint32), read: make(map[uint32]*Type)}
	}
	c.initialTypes = nil
}

// Shares reports whether the checker can exchange types with other processes.
func (c *Checker) Shares() bool { return c.sharing != nil }

// Visit tells the checker that it checks a file that another one owns, so that it works out all types in it itself.
func (c *Checker) Visit(file *ast.SourceFile) { c.sharing.visited = file }

// noteCircle remembers an error that depends on the order of checking.
func (c *Checker) noteCircle(d *ast.Diagnostic) {
	if !DependsOnOrder(d) && d.Code() != diagnostics.Circular_definition_of_import_alias_0.Code() {
		return
	}
	at := strconv.Itoa(int(d.Code()))
	if d.File() != nil {
		at = d.File().FileName().AsString() + ":" + strconv.Itoa(d.Pos()) + ":" + at
	}
	if c.circles == nil {
		c.circles = make(map[string]bool)
	}
	c.circles[at] = true
}

// Circles describes where the checker has met circles in what it worked out, and errors that depend on the order of
// checking for another reason. Checkers of which this is the same agree on the types of what is in these circles.
// It is false if the checker met a circle that it has not reported.
func (c *Checker) Circles() (string, bool) {
	return strings.Join(slices.Sorted(maps.Keys(c.circles)), "\n"), c.circularities == 0
}

// CirclesMet counts how often the checker came back to a type that it was working out. It goes on with a guess then, most
// often any, so types and errors depend on where it entered the circle, whether or not that gives an error itself.
func (c *Checker) CirclesMet() int { return c.circularities + c.discarded }

// HiddenCircles counts the circles that the checker could not see at first, because a call was between their ends. Such a
// circle often is none, for example where a function calls itself with a callback. But if there are errors, which ones can
// depend on where the checker entered it.
func (c *Checker) HiddenCircles() int { return c.hiddenCircles }

// Discards reports whether an error is missing because the checker met it when it wrote the text of another one. It has it
// if it meets it first, so an edit elsewhere can bring it to light.
func (c *Checker) Discards() bool { return c.discarded > 0 }

// HasErrors reports whether the checker has found errors in a file, also without checking all of it.
func (c *Checker) HasErrors(file *ast.SourceFile) bool {
	return len(c.diagnostics.GetDiagnosticsForFile(file)) != 0
}

// FilesWithErrors returns the files for which HasErrors is true.
func (c *Checker) FilesWithErrors() map[*ast.SourceFile]bool {
	files := make(map[*ast.SourceFile]bool)
	for _, d := range c.diagnostics.GetDiagnostics() {
		if d.File() != nil {
			files[d.File()] = true
		}
	}
	return files
}

// HasErrorsWith reports whether the checker has found an error in the file that counts.
func (c *Checker) HasErrorsWith(file *ast.SourceFile, counts func(d *ast.Diagnostic) bool) bool {
	return slices.ContainsFunc(c.diagnostics.GetDiagnosticsForFile(file), counts)
}

// DependsOnOrder reports whether an error can depend on what else was checked: which of the declarations in a circle
// is met first, how much work was done before, or which use of a type has the error, if only the first one does.
func DependsOnOrder(d *ast.Diagnostic) bool {
	switch d.Code() {
	case 1062, 2310, 2313, 2321, 2372, 2448, 2449, 2450, 2454, 2456, 2502, 2506, 2577, 2589, 2590, 2615, 2716,
		2719, 2799, 2800, 2859, 5114, 7022, 7023, 7024, 7056, 9010, 9011:
		return true
	}
	return ReportedOnce(d)
}

// ReportedOnce reports whether an error can be about a type or function as a whole and is at the first use of it. The
// checker does not find it again.
func ReportedOnce(d *ast.Diagnostic) bool {
	switch d.Code() {
	case 1320, 1321, 1322, 2489, 2490, 2519, 2547, 2563, 2767, 2768:
		return true
	}
	return false
}

// ReachesOtherFiles reports whether an error like that leaves a type unknown, and which one depends on the order. Another
// file that uses the type may then have an error or not.
func ReachesOtherFiles(d *ast.Diagnostic) bool {
	switch d.Code() {
	case 2372, 2448, 2449, 2450, 2454, 2719, 9010, 9011:
		return false // about the place of a use, the wording or the declaration file
	}
	return DependsOnOrder(d)
}

func shareLoad(at uint32) uint32         { return *words.At[uint32](at) }
func shareStore(at uint32, value uint32) { *words.At[uint32](at) = value }

// sharesType reports whether symbol is a variable of a module whose type comes from its initializer.
func sharesType(symbol *ast.Symbol) bool {
	d := symbol.ValueDeclaration()
	if d == nil || d.Kind != ast.KindVariableDeclaration || d.Type() != nil || d.Initializer() == nil {
		return false
	}
	p := d.Parent
	return p != nil && p.Parent != nil && p.Parent.Parent != nil && p.Parent.Parent.Kind == ast.KindSourceFile && !p.Parent.Parent.AsSourceFile().IsDeclarationFile
}

// findShared returns the slot of a declaration in the table of a process, which has 0 there if it is not announced.
func findShared(rank int, declaration uint32) uint32 {
	table := shareBase + uint32(rank*sharePartWords)
	i := (declaration * 0x9e3779b1) >> 18
	for {
		slot := table + i*shareSlotWords
		if found := shareLoad(slot); found == 0 || found == declaration {
			return slot
		}
		i = (i + 1) & (shareSlots - 1)
	}
}

// sharesReturnType reports whether function belongs to a module and its return type comes from its body.
func (c *Checker) sharesReturnType(function *ast.Node) bool {
	if c.sharing == nil || function.Type() != nil || function.Symbol() == nil {
		return false
	}
	switch function.Kind {
	case ast.KindFunctionDeclaration:
		return function.Parent.Kind == ast.KindSourceFile
	case ast.KindArrowFunction, ast.KindFunctionExpression:
		p := function.Parent
		return p.Kind == ast.KindVariableDeclaration && p.Type() == nil && p.Symbol() != nil && sharesType(p.Symbol())
	}
	return false
}

// getSharedType returns the type of the variable or the return type of the function that declaration is, if another
// process has announced it.
func (c *Checker) getSharedType(declaration *ast.Node) *Type {
	if InCommon {
		return nil
	}
	s := c.sharing
	if file := ast.GetSourceFileOfNode(declaration); s.owner(file) == s.index || file == s.visited {
		return nil
	}
	number := words.Of(declaration)
	for rank := range shareCount {
		if rank == shareRank {
			continue
		}
		if slot := findShared(rank, number); shareLoad(slot) != 0 {
			return c.readType(shareLoad(slot + 1))
		}
	}
	return nil
}

func (c *Checker) shareType(declaration *ast.Node, t *Type) {
	if InCommon || t == c.errorType || t == c.anyType || shareUsed > shareSlots/2 {
		return
	}
	number := words.Of(declaration)
	for rank := range shareCount {
		if shareLoad(findShared(rank, number)) != 0 {
			return
		}
	}
	record := c.writeType(t)
	if record == 0 {
		return
	}
	slot := findShared(shareRank, number)
	shareStore(slot+1, record)
	shareStore(slot, number)
	shareUsed++
}

// Writing

type shareWriter struct {
	values []uint32
	failed bool
}

func (w *shareWriter) add(value uint32) { w.values = append(w.values, value) }

func (c *Checker) writeType(t *Type) uint32 {
	s := c.sharing
	if record, ok := s.written[t]; ok {
		return record
	}
	s.written[t] = 0
	w := &shareWriter{}
	if t == c.errorType {
		// Checking the initializer again may find another type.
		w.failed = true
	} else if int(t.id) < len(s.initial) {
		w.add(shareInitial)
		w.add(uint32(t.id))
	} else {
		c.describeType(w, t)
	}
	if w.failed || len(w.values) == 0 || shareNext+uint32(len(w.values)) > shareEnd {
		return 0
	}
	record := shareNext
	for i, value := range w.values {
		shareStore(record+uint32(i), value)
	}
	shareNext += uint32(len(w.values))
	s.written[t] = record
	return record
}

func (c *Checker) addType(w *shareWriter, t *Type) {
	if w.failed {
		return
	}
	record := c.writeType(t)
	if record == 0 {
		w.failed = true
	}
	w.add(record)
}

func (c *Checker) addTypes(w *shareWriter, types []*Type) {
	w.add(uint32(len(types)))
	for _, t := range types {
		c.addType(w, t)
	}
}

func (w *shareWriter) addText(text string) {
	if len(text) > shareMaxText {
		w.failed = true
		return
	}
	w.add(uint32(len(text)))
	for i := 0; i < len(text); i += 4 {
		var value uint32
		for j := i; j < min(i+4, len(text)); j++ {
			value |= uint32(text[j]) << (8 * (j - i))
		}
		w.add(value)
	}
}

func (w *shareWriter) addNode(node *ast.Node) { w.add(words.Of(node)) }

// addSymbol adds a symbol from before the fork that getMergedSymbol turns into symbol.
func (c *Checker) addSymbol(w *shareWriter, symbol *ast.Symbol) {
	if symbol != nil && symbol.Flags()&ast.SymbolFlagsTransient != 0 {
		merged := symbol
		symbol = nil
		if len(merged.Declarations()) != 0 {
			symbol = merged.Declarations()[0].Symbol()
		}
		if symbol == nil || symbol.Flags()&ast.SymbolFlagsTransient != 0 || c.getMergedSymbol(symbol) != merged {
			w.failed = true
			return
		}
	}
	w.add(words.Of(symbol))
}

func (c *Checker) addAlias(w *shareWriter, alias *TypeAlias) {
	if alias == nil || alias.symbol == nil {
		w.add(0)
		return
	}
	c.addSymbol(w, alias.symbol)
	c.addTypes(w, alias.typeArguments)
}

func (c *Checker) describeType(w *shareWriter, t *Type) {
	fresh := core.IfElse[uint32](isFreshLiteralType(t), 1, 0)
	switch {
	case t.flags&(TypeFlagsEnumLiteral|TypeFlagsEnum) != 0:
		w.add(shareEnum)
		w.add(uint32(t.flags))
		w.add(fresh)
		c.addSymbol(w, t.symbol)
	case t.flags&TypeFlagsStringLiteral != 0:
		w.add(shareString)
		w.add(fresh)
		w.addText(getStringLiteralValue(t))
	case t.flags&TypeFlagsNumberLiteral != 0:
		bits := math.Float64bits(float64(getNumberLiteralValue(t)))
		w.add(shareNumber)
		w.add(fresh)
		w.add(uint32(bits))
		w.add(uint32(bits >> 32))
	case t.flags&TypeFlagsBigIntLiteral != 0:
		value := getBigIntLiteralValue(t)
		w.add(shareBigInt)
		w.add(fresh)
		w.add(core.IfElse[uint32](value.Negative, 1, 0))
		w.addText(value.Base10Value)
	case t.flags&TypeFlagsUniqueESSymbol != 0:
		if t.symbol.Flags()&ast.SymbolFlagsTransient != 0 || t.symbol.ValueDeclaration() == nil {
			w.failed = true
			return
		}
		w.add(shareUnique)
		w.addNode(t.symbol.ValueDeclaration())
	case t.flags&TypeFlagsUnion != 0:
		u := t.AsUnionType()
		w.add(shareUnion)
		w.add(uint32(t.objectFlags & (ObjectFlagsPrimitiveUnion | ObjectFlagsContainsIntersections)))
		c.addTypes(w, u.types)
		c.addAlias(w, t.alias)
		switch {
		case u.origin == nil:
			w.add(0)
		case u.origin.flags&TypeFlagsUnion != 0:
			w.add(shareOrigin)
			c.addTypes(w, u.origin.AsUnionType().types)
		default:
			w.add(1)
			c.addType(w, u.origin)
		}
	case t.flags&TypeFlagsIntersection != 0:
		w.add(shareIntersection)
		c.addTypes(w, t.Types())
		c.addAlias(w, t.alias)
	case t.flags&TypeFlagsTypeParameter != 0:
		p := t.AsTypeParameter()
		if t.symbol == nil || p.target != nil || p.isDistributed || !p.isThisType && c.declaredTypeLinksOf(t.symbol).declaredType != t {
			w.failed = true
			return
		}
		w.add(core.IfElse(p.isThisType, shareThis, shareParameter))
		c.addSymbol(w, t.symbol)
	case t.flags&TypeFlagsIndex != 0:
		w.add(shareIndex)
		w.add(uint32(t.AsIndexType().indexFlags))
		c.addType(w, t.AsIndexType().target)
	case t.flags&TypeFlagsIndexedAccess != 0:
		w.add(shareIndexedAccess)
		w.add(uint32(t.AsIndexedAccessType().accessFlags))
		c.addType(w, t.AsIndexedAccessType().objectType)
		c.addType(w, t.AsIndexedAccessType().indexType)
		c.addAlias(w, t.alias)
	case t.flags&TypeFlagsTemplateLiteral != 0:
		w.add(shareTemplate)
		c.addTypes(w, t.AsTemplateLiteralType().types)
		for _, text := range t.AsTemplateLiteralType().texts {
			w.addText(text)
		}
	case t.flags&TypeFlagsStringMapping != 0:
		w.add(shareMapping)
		c.addSymbol(w, t.symbol)
		c.addType(w, t.AsStringMappingType().target)
	case t.flags&TypeFlagsConditional != 0:
		root := t.AsConditionalType().root
		target := c.typeNodeLinks.Get(root.node.AsNode()).resolvedType
		c.describeInstance(w, shareConditional, t, target, t.AsConditionalType().mapper, root.outerTypeParameters, root.node.AsNode())
	case t.flags&TypeFlagsObject == 0:
		w.failed = true
	case t.objectFlags&ObjectFlagsReference != 0 && t.Target() != t:
		d := t.AsTypeReference()
		switch {
		case d.node != nil:
			links := c.typeNodeLinks.Get(d.node)
			c.describeInstance(w, shareInstance, t, links.resolvedType, d.mapper, links.getOuterTypeParameters(), d.node)
		case t.objectFlags&ObjectFlagsArrayLiteral != 0:
			w.failed = true
		default:
			w.add(shareReference)
			c.addType(w, d.target)
			c.addTypes(w, d.resolvedTypeArguments)
		}
	case t.objectFlags&ObjectFlagsTuple != 0:
		d := t.AsTupleType()
		w.add(shareTuple)
		w.add(core.IfElse[uint32](d.readonly, 1, 0))
		w.add(uint32(len(d.elementInfos)))
		for _, info := range d.elementInfos {
			w.add(uint32(info.flags))
			w.addNode(info.labeledDeclaration)
		}
	case t.objectFlags&ObjectFlagsClassOrInterface != 0:
		w.add(shareClass)
		w.add(uint32(t.objectFlags & ObjectFlagsClassOrInterface))
		c.addSymbol(w, t.symbol)
	default:
		c.describeObject(w, t)
	}
}

func (c *Checker) describeInstance(w *shareWriter, kind uint32, t *Type, target *Type, mapper *TypeMapper, parameters []*Type, node *ast.Node) {
	if target == t {
		w.add(shareNode)
		w.addNode(node)
		return
	}
	if target == nil || mapper == nil || len(parameters) == 0 {
		w.failed = true
		return
	}
	w.add(kind)
	c.addType(w, target)
	c.addTypes(w, parameters)
	for _, p := range parameters {
		if argument := mapper.resolved(getNonDistributedTypeParameter(p)); argument != nil {
			c.addType(w, argument)
		} else {
			w.failed = true
		}
	}
	c.addAlias(w, t.alias)
}

// resolved returns what Map does if that makes no types and checks nothing, or nil.
func (m *TypeMapper) resolved(t *Type) *Type {
	switch m.kind {
	case TypeMapperKindSimple, TypeMapperKindArray, TypeMapperKindArrayToSingle:
		return m.Map(t)
	case TypeMapperKindMerged:
		d := castTypeMapper[MergedTypeMapper](m, TypeMapperKindMerged)
		if t = d.m1.resolved(t); t != nil {
			return d.m2.resolved(t)
		}
	case TypeMapperKindComposite:
		d := castTypeMapper[CompositeTypeMapper](m, TypeMapperKindComposite)
		t1 := d.m1.resolved(t)
		if t1 == t {
			return d.m2.resolved(t)
		}
		if t1 != nil && !d.c.couldContainTypeVariables(t1) {
			return t1
		}
	}
	return nil
}

// addMapper adds a mapper that lists its types, or nothing for nil.
func (c *Checker) addMapper(w *shareWriter, m *TypeMapper) {
	var sources, targets []*Type
	switch {
	case m == nil:
	case m.kind == TypeMapperKindSimple:
		d := castTypeMapper[SimpleTypeMapper](m, TypeMapperKindSimple)
		sources, targets = []*Type{d.source}, []*Type{d.target}
	case m.kind == TypeMapperKindArray:
		d := castTypeMapper[ArrayTypeMapper](m, TypeMapperKindArray)
		sources, targets = d.sources, d.targets
		if len(targets) == 0 {
			w.failed = true
		}
	default:
		w.failed = true
	}
	c.addTypes(w, sources)
	c.addTypes(w, targets)
}

// describeSignature describes the type of a generic function that a call returned, with type parameters that the call
// inferred. See getSignatureInstantiation.
func (c *Checker) describeSignature(w *shareWriter, t *Type) {
	data := t.AsStructuredType()
	if t.objectFlags&(ObjectFlagsInstantiated|ObjectFlagsMembersResolved) != ObjectFlagsMembersResolved || t.alias != nil || len(data.CallSignatures()) != 1 {
		w.failed = true
		return
	}
	signature := data.CallSignatures()[0]
	target := signature.target
	if target == nil || target.target != nil || target.declaration == nil || signature.mapper == nil || signature.getComposite() != nil ||
		signature.flags != target.flags&SignatureFlagsPropagatingFlags || c.getSignatureFromDeclaration(target.declaration) != target {
		w.failed = true
		return
	}
	w.add(shareSignature)
	w.addNode(target.declaration)
	c.addTypes(w, signature.TypeParameters())
	c.addMapper(w, signature.mapper)
	c.addMapper(w, t.Mapper())
}

func (c *Checker) describeObject(w *shareWriter, t *Type) {
	if t.objectFlags&ObjectFlagsSingleSignatureType != 0 {
		c.describeSignature(w, t)
		return
	}
	if t.objectFlags&(ObjectFlagsReverseMapped|ObjectFlagsInstantiationExpressionType|ObjectFlagsEvolvingArray|ObjectFlagsJsxAttributes|ObjectFlagsObjectRestType) != 0 {
		w.failed = true
		return
	}
	if t.symbol == nil {
		w.failed = true
		return
	}
	if t.symbol.Flags()&ast.SymbolFlagsObjectLiteral != 0 && t.objectFlags&(ObjectFlagsMapped|ObjectFlagsInstantiated) == 0 {
		c.describeLiteral(w, t)
		return
	}
	if len(t.symbol.Declarations()) == 0 {
		w.failed = true
		return
	}
	d := t.symbol.Declarations()[0]
	if t.objectFlags&ObjectFlagsInstantiated != 0 {
		c.describeInstance(w, shareInstance, t, t.Target(), t.Mapper(), c.typeNodeLinks.Get(d).getOuterTypeParameters(), d)
		return
	}
	switch d.Kind {
	case ast.KindTypeLiteral, ast.KindFunctionType, ast.KindConstructorType, ast.KindMappedType:
		if c.typeNodeLinks.Get(d).resolvedType != t {
			w.failed = true
			return
		}
		w.add(shareNode)
		w.addNode(d)
		return
	case ast.KindArrowFunction, ast.KindFunctionExpression, ast.KindMethodDeclaration, ast.KindFunctionDeclaration:
		// Parameters without a type get theirs where the function is used.
		if !ast.GetSourceFileOfNode(d).IsDeclarationFile && c.isContextSensitive(d) && !(d.Parent.Kind == ast.KindVariableDeclaration && d.Parent.Type() == nil) {
			w.failed = true
			return
		}
	}
	if t.symbol.Flags()&(ast.SymbolFlagsFunction|ast.SymbolFlagsMethod|ast.SymbolFlagsClass|ast.SymbolFlagsEnum|ast.SymbolFlagsValueModule) == 0 || c.linksOf(t.symbol).resolvedType != t {
		w.failed = true
		return
	}
	w.add(shareDeclared)
	c.addSymbol(w, t.symbol)
	var result uint32
	if ast.IsFunctionLikeDeclaration(d) && d.Type() == nil && len(t.symbol.Declarations()) == 1 {
		if resolved := c.getSignatureFromDeclaration(d).resolvedReturnType; resolved != nil {
			result = c.writeType(resolved)
		}
	}
	w.add(result) // 0 if the reader has to find the return type
}

func (c *Checker) describeLiteral(w *shareWriter, t *Type) {
	data := t.AsStructuredType()
	if t.objectFlags&ObjectFlagsMembersResolved == 0 || len(data.getSignatures()) != 0 || data.members.Len() > shareMaxMembers {
		w.failed = true
		return
	}
	w.add(shareLiteral)
	c.addSymbol(w, t.symbol)
	w.add(uint32(t.objectFlags &^ (ObjectFlagsCouldContainTypeVariablesComputed | ObjectFlagsCouldContainTypeVariables | ObjectFlagsMembersResolved | ObjectFlagsNoOuterTypeParameters)))
	c.addAlias(w, t.alias)
	infos := data.getIndexInfos()
	w.add(uint32(len(infos)))
	for _, info := range infos {
		c.addType(w, info.keyType)
		c.addType(w, info.valueType)
		w.add(core.IfElse[uint32](info.isReadonly, 1, 0))
		w.addNode(info.declaration)
		w.add(uint32(len(info.components)))
		for _, node := range info.components {
			w.addNode(node)
		}
	}
	w.add(uint32(data.members.Len()))
	for name, p := range data.members.All() {
		if w.failed {
			return
		}
		if p.Name() != name {
			w.failed = true
			return
		}
		if p.Flags()&ast.SymbolFlagsTransient == 0 {
			w.add(words.Of(p))
			continue
		}
		links := c.linksOf(p)
		if links.resolvedType == nil || links.getWriteType() != nil || links.getNameType() != nil {
			w.failed = true
			return
		}
		w.add(0)
		w.add(uint32(p.Flags()))
		w.add(uint32(p.CheckFlags() & (ast.CheckFlagsReadonly | ast.CheckFlagsLate)))
		c.addType(w, links.resolvedType)
		if links.target != nil && links.target.Flags()&ast.SymbolFlagsTransient == 0 {
			w.add(words.Of(links.target))
		} else {
			w.add(0)
		}
		w.add(core.IfElse[uint32](p.Parent() != nil, 1, 0))
		if p.Parent() != nil {
			c.addSymbol(w, p.Parent())
		}
		w.addNode(p.ValueDeclaration())
		w.add(uint32(len(p.Declarations())))
		for _, node := range p.Declarations() {
			w.addNode(node)
		}
		if d := p.Declarations(); len(d) != 0 && d[0].Symbol() != nil && d[0].Symbol().Name() == name {
			w.add(0)
		} else {
			w.add(1)
			w.addText(name)
		}
	}
}

// Reading

type shareReader struct {
	c      *Checker
	at     uint32
	failed bool
}

func (r *shareReader) next() uint32 {
	value := shareLoad(r.at)
	r.at++
	return value
}

func (r *shareReader) text() string {
	n := int(r.next())
	bytes := make([]byte, 0, n)
	for i := 0; i < n; i += 4 {
		value := r.next()
		for j := i; j < min(i+4, n); j++ {
			bytes = append(bytes, byte(value>>(8*(j-i))))
		}
	}
	return string(bytes)
}

func (r *shareReader) node() *ast.Node { return words.At[ast.Node](r.next()) }

func (r *shareReader) symbol() *ast.Symbol {
	return r.c.getMergedSymbol(words.At[ast.Symbol](r.next()))
}

func (r *shareReader) one() *Type {
	record := r.next()
	if r.failed {
		return nil
	}
	t := r.c.readType(record)
	if t == nil {
		r.failed = true
	}
	return t
}

func (r *shareReader) types() []*Type {
	result := make([]*Type, r.next())
	for i := range result {
		result[i] = r.one()
	}
	return result
}

func (r *shareReader) alias() *TypeAlias {
	symbol := r.symbol()
	if symbol == nil {
		return nil
	}
	alias := &TypeAlias{symbol: symbol}
	if arguments := r.types(); len(arguments) != 0 {
		alias.typeArguments = arguments
	}
	return alias
}

func (r *shareReader) mapper() *TypeMapper {
	sources := r.types()
	targets := r.types()
	if r.failed || len(sources) == 0 {
		return nil
	}
	return newTypeMapper(sources, targets)
}

func (c *Checker) readType(record uint32) *Type {
	s := c.sharing
	if t, ok := s.read[record]; ok {
		return t
	}
	r := &shareReader{c: c, at: record}
	t := r.build()
	if r.failed {
		t = nil
	}
	s.read[record] = t
	return t
}

func (c *Checker) freshIf(t *Type, fresh bool) *Type {
	if fresh {
		return c.getFreshTypeOfLiteralType(t)
	}
	return t
}

func (r *shareReader) build() *Type {
	c := r.c
	switch kind := r.next(); kind {
	case shareInitial:
		return c.sharing.initial[r.next()]
	case shareString:
		fresh := r.next() != 0
		return c.freshIf(c.getStringLiteralType(r.text()), fresh)
	case shareNumber:
		fresh := r.next() != 0
		low := uint64(r.next())
		return c.freshIf(c.getNumberLiteralType(jsnum.Number(math.Float64frombits(low|uint64(r.next())<<32))), fresh)
	case shareBigInt:
		fresh := r.next() != 0
		negative := r.next() != 0
		return c.freshIf(c.getBigIntLiteralType(jsnum.PseudoBigInt{Negative: negative, Base10Value: r.text()}), fresh)
	case shareEnum:
		flags := TypeFlags(r.next())
		fresh := r.next() != 0
		t := c.getDeclaredTypeOfSymbol(r.symbol())
		if t.flags != flags {
			return nil
		}
		return c.freshIf(c.getRegularTypeOfLiteralType(t), fresh)
	case shareUnique:
		t := c.getESSymbolLikeTypeForNode(r.node())
		if t.flags&TypeFlagsUniqueESSymbol == 0 {
			return nil
		}
		return t
	case shareUnion:
		flags := ObjectFlags(r.next())
		types := r.types()
		alias := r.alias()
		var origin *Type
		switch r.next() {
		case 0:
		case shareOrigin:
			parts := r.types()
			if r.failed {
				return nil
			}
			origin = c.newUnionType(ObjectFlagsNone, parts)
		default:
			origin = r.one()
		}
		if r.failed {
			return nil
		}
		for i := 1; i < len(types); i++ {
			if CompareTypes(types[i-1], types[i]) >= 0 {
				return nil
			}
		}
		return c.getUnionTypeFromSortedList(types, flags, alias, origin)
	case shareIntersection:
		types := r.types()
		alias := r.alias()
		if r.failed {
			return nil
		}
		return c.getIntersectionTypeEx(types, IntersectionFlagsNone, alias)
	case shareThis:
		t := c.getDeclaredTypeOfSymbol(r.symbol())
		if t.objectFlags&ObjectFlagsClassOrInterface == 0 {
			return nil
		}
		return t.AsInterfaceType().thisType
	case shareParameter:
		return c.getDeclaredTypeOfTypeParameter(r.symbol())
	case shareIndex:
		flags := IndexFlags(r.next())
		if t := r.one(); t != nil {
			return c.getIndexTypeEx(t, flags)
		}
		return nil
	case shareIndexedAccess:
		flags := AccessFlags(r.next())
		object := r.one()
		index := r.one()
		alias := r.alias()
		if r.failed {
			return nil
		}
		return c.getIndexedAccessTypeEx(object, index, flags, nil, alias)
	case shareTemplate:
		types := r.types()
		texts := make([]string, len(types)+1)
		for i := range texts {
			texts[i] = r.text()
		}
		if r.failed {
			return nil
		}
		return c.getTemplateLiteralType(texts, types)
	case shareMapping:
		symbol := r.symbol()
		if t := r.one(); t != nil {
			return c.getStringMappingType(symbol, t)
		}
		return nil
	case shareReference:
		target := r.one()
		arguments := r.types()
		if r.failed {
			return nil
		}
		return c.createTypeReference(target, arguments)
	case shareTuple:
		readonly := r.next() != 0
		infos := make([]TupleElementInfo, r.next())
		for i := range infos {
			infos[i].flags = ElementFlags(r.next())
			infos[i].labeledDeclaration = r.node()
		}
		return c.getTupleTargetType(infos, readonly)
	case shareClass:
		flags := ObjectFlags(r.next())
		t := c.getDeclaredTypeOfSymbol(r.symbol())
		if t.objectFlags&ObjectFlagsClassOrInterface != flags {
			return nil
		}
		return t
	case shareNode:
		return c.getTypeFromTypeNode(r.node())
	case shareInstance, shareConditional:
		target := r.one()
		parameters := r.types()
		arguments := make([]*Type, len(parameters))
		for i := range arguments {
			arguments[i] = r.one()
		}
		alias := r.alias()
		if r.failed {
			return nil
		}
		if kind == shareConditional {
			if target.flags&TypeFlagsConditional == 0 {
				return nil
			}
			return c.getConditionalTypeInstantiation(target, newTypeMapper(parameters, arguments), false, alias)
		}
		return c.getObjectTypeInstantiation(target, newTypeMapper(parameters, arguments), alias)
	case shareDeclared:
		symbol := r.symbol()
		if result := r.next(); result != 0 {
			if t := c.readType(result); t != nil {
				if signature := c.getSignatureFromDeclaration(symbol.Declarations()[0]); signature.resolvedReturnType == nil {
					signature.resolvedReturnType = t
				}
			}
		}
		return c.getTypeOfSymbol(symbol)
	case shareSignature:
		target := c.getSignatureFromDeclaration(r.node())
		parameters := r.types()
		mapper := r.mapper()
		outer := r.mapper()
		if r.failed {
			return nil
		}
		signature := c.instantiateSignatureEx(target, mapper, true /*eraseTypeParameters*/)
		if len(parameters) != 0 {
			signature.setTypeParameters(c, parameters)
		}
		t := c.getOrCreateTypeFromSignature(signature)
		t.AsObjectType().mapper = outer
		return t
	case shareLiteral:
		return r.literal()
	}
	return nil
}

func (r *shareReader) literal() *Type {
	c := r.c
	symbol := r.symbol()
	flags := ObjectFlags(r.next())
	alias := r.alias()
	infos := make([]*IndexInfo, r.next())
	for i := range infos {
		key := r.one()
		value := r.one()
		readonly := r.next() != 0
		declaration := r.node()
		components := make([]*ast.Node, r.next())
		for j := range components {
			components[j] = r.node()
		}
		infos[i] = c.newIndexInfo(key, value, readonly, declaration, components)
	}
	n := int(r.next())
	members := ast.NewSymbolTableWithCapacity(n)
	for range n {
		if p := words.At[ast.Symbol](r.next()); p != nil {
			members.Set(p.Name(), p)
			continue
		}
		symbolFlags := ast.SymbolFlags(r.next())
		checkFlags := ast.CheckFlags(r.next())
		t := r.one()
		if r.failed {
			return nil
		}
		target := words.At[ast.Symbol](r.next())
		var parent *ast.Symbol
		if r.next() != 0 {
			parent = r.symbol()
		}
		value := r.node()
		declarations := make([]*ast.Node, r.next())
		for i := range declarations {
			declarations[i] = r.node()
		}
		var name string
		if r.next() == 0 {
			name = declarations[0].Symbol().Name()
		} else {
			name = r.text()
		}
		p := c.newSymbolEx(symbolFlags, name, checkFlags)
		if len(declarations) != 0 {
			p.SetDeclarations(declarations)
		}
		p.SetParent(parent)
		p.SetValueDeclaration(value)
		links := c.linksOf(p)
		links.resolvedType = t
		links.target = target
		members.Set(name, p)
	}
	if len(infos) == 0 {
		infos = nil
	}
	t := c.newAnonymousType(symbol, members, nil, nil, infos)
	t.alias = alias
	t.objectFlags |= flags
	return t
}
