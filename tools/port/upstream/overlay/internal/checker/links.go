package checker

import (
	"github.com/microsoft/TypeScript/tsc/internal/ast"
	"github.com/microsoft/TypeScript/tsc/internal/core"
	"github.com/microsoft/TypeScript/tsc/internal/goosert/host"
	"github.com/microsoft/TypeScript/tsc/internal/goosert/words"
)

// When possible, nodeLinkStore and symbolLinkStore store Node and Symbol links in an efficient and densely
// packed paged array store. When a Node or Symbol has not yet been assigned an ID, the store provides one
// from a generator that produces sequences of IDs in a reserved range of the ID space. The generator grabs
// chunks of 256 IDs from a central atomic counter, ensuring that each block of 256 IDs is consecutive and
// causing Node or Symbol links to be densely packed within a single page.

type nodeLinkStore[V any] struct{ core.LinkStore[*ast.Node, V] }

func (s *nodeLinkStore[V]) Get(node *ast.Node) *V    { return s.GetAt(words.Of(node)) }
func (s *nodeLinkStore[V]) TryGet(node *ast.Node) *V { return s.TryGetAt(words.Of(node)) }
func (s *nodeLinkStore[V]) Has(node *ast.Node) bool  { return s.TryGetAt(words.Of(node)) != nil }

type symbolLinkStore[V any] struct{ core.LinkStore[*ast.Symbol, V] }

// ast.Symbol is 8 words (32 B), so words.Of(symbol)>>1 stays collision-free while halving radix-tree density.
func (s *symbolLinkStore[V]) Get(symbol *ast.Symbol) *V    { return s.GetAt(words.Of(symbol) >> 1) }
func (s *symbolLinkStore[V]) TryGet(symbol *ast.Symbol) *V { return s.TryGetAt(words.Of(symbol) >> 1) }
func (s *symbolLinkStore[V]) Has(symbol *ast.Symbol) bool  { return s.TryGetAt(words.Of(symbol) >> 1) != nil }

type nodeInlineLinkStore[V any] struct{ core.InlineLinkStore[*ast.Node, V] }

func (s *nodeInlineLinkStore[V]) Get(node *ast.Node) *V    { return s.GetAt(words.Of(node)) }
func (s *nodeInlineLinkStore[V]) TryGet(node *ast.Node) *V { return s.TryGetAt(words.Of(node)) }
func (s *nodeInlineLinkStore[V]) Has(node *ast.Node) bool  { return s.TryGetAt(words.Of(node)) != nil }

type symbolInlineLinkStore[V any] struct{ core.InlineLinkStore[*ast.Symbol, V] }

func (s *symbolInlineLinkStore[V]) Get(symbol *ast.Symbol) *V {
	return s.GetAt(words.Of(symbol) >> 1)
}
func (s *symbolInlineLinkStore[V]) TryGet(symbol *ast.Symbol) *V {
	return s.TryGetAt(words.Of(symbol) >> 1)
}
func (s *symbolInlineLinkStore[V]) Has(symbol *ast.Symbol) bool {
	return s.TryGetAt(words.Of(symbol)>>1) != nil
}

// A symbol that a checker makes is in one piece with its links, so that other processes never see it without them.
type (
	wholeSymbol struct {
		symbol ast.SymbolWithData
		links  ValueSymbolLinks
	}
	wholeMappedSymbol struct {
		symbol ast.SymbolWithData
		links  ValueSymbolLinks
		extra  valueSymbolExtra
	}
	wholeReverseMappedSymbol struct {
		symbol  ast.SymbolWithData
		links   ValueSymbolLinks
		others  otherSymbolLinks
		reverse ReverseMappedSymbolLinks
	}
	partialSymbol struct { // with the data of another symbol
		symbol ast.Symbol
		links  ValueSymbolLinks
	}
)

func (c *Checker) newWholeSymbol() *ast.Symbol {
	made := &wholeSymbol{}
	made.links.owner = c
	symbol := made.symbol.Initialize()
	symbol.Links = words.Of(&made.links)
	return symbol
}

func (c *Checker) newWholeMappedSymbol(flags ast.SymbolFlags, name string) (*ast.Symbol, *ValueSymbolLinks, *valueSymbolExtra) {
	c.SymbolCount++
	made := &wholeMappedSymbol{}
	made.links.owner = c
	made.links.extra = &made.extra
	symbol := made.symbol.Initialize()
	symbol.SetFlags(flags | ast.SymbolFlagsTransient)
	symbol.SetName(name)
	symbol.Links = words.Of(&made.links)
	return symbol, &made.links, &made.extra
}

func (c *Checker) newWholeReverseMappedSymbol(flags ast.SymbolFlags, name string, checkFlags ast.CheckFlags) (*ast.Symbol, *ValueSymbolLinks, *ReverseMappedSymbolLinks) {
	c.SymbolCount++
	made := &wholeReverseMappedSymbol{}
	made.links.owner = c
	made.others.owner = c
	made.others.reverseMappedLinks = &made.reverse
	symbol := made.symbol.Initialize()
	symbol.SetFlags(flags | ast.SymbolFlagsTransient)
	symbol.SetName(name)
	symbol.SetCheckFlags(checkFlags)
	symbol.Links = words.Of(&made.links)
	symbol.Others = words.Of(&made.others)
	return symbol, &made.links, &made.reverse
}

func (c *Checker) newPartialSymbol() *ast.Symbol {
	made := &partialSymbol{}
	made.links.owner = c
	made.symbol.Links = words.Of(&made.links)
	return &made.symbol
}

// SharedWordStart is the starting MEM word offset of shared parser/checker lanes
// when parser trees live in MAP_SHARED memory; otherwise ^uint32(0).
var SharedWordStart uint32 = ^uint32(0)

// linksOf returns the links of a symbol as a value. They are reached through the symbol. Only symbols of a file can be
// in memory that each process has a copy of, or in use by two checkers, so for those the store decides.
func (c *Checker) linksOf(symbol *ast.Symbol) *ValueSymbolLinks {
	if symbol.Links != 0 {
		if links := words.At[ValueSymbolLinks](symbol.Links); links.owner == c {
			return links
		}
	}
	return c.linksOfSlow(symbol)
}

func (c *Checker) linksOfSlow(symbol *ast.Symbol) *ValueSymbolLinks {
	if symbol.Links == 0 && (!InCommon || symbol.Flags()&ast.SymbolFlagsTransient != 0 || words.Of(symbol) >= SharedWordStart) {
		links := c.valueSymbolLinks.New()
		links.owner = c
		if !InCommon {
			symbol.Links = words.Of(links)
			return links
		}
		if found := host.CompareAndSwap(words.Of(&symbol.Links), 0, words.Of(links)); found != 0 {
			return words.At[ValueSymbolLinks](found)
		}
		return links
	}
	links := c.valueSymbolLinks.Get(symbol)
	links.owner = c
	if symbol.Links == 0 {
		symbol.Links = words.Of(links)
	}
	return links
}

// knownLinksOf returns the same links, or nil if nothing has asked for them.
func (c *Checker) knownLinksOf(symbol *ast.Symbol) *ValueSymbolLinks {
	if symbol.Links != 0 {
		if links := words.At[ValueSymbolLinks](symbol.Links); links.owner == c {
			return links
		}
	}
	return c.valueSymbolLinks.TryGet(symbol)
}

func (c *Checker) mappedLinksOf(symbol *ast.Symbol) *MappedSymbolLinks {
	links := c.linksOf(symbol)
	if links.extra == nil {
		words.Publish(&links.extra, c.valueSymbolExtraArena.New())
	}
	return &links.extra.mapped
}

func (c *Checker) knownReverseMappedLinksOf(symbol *ast.Symbol) *ReverseMappedSymbolLinks {
	if others := c.knownOthersOf(symbol); others != nil {
		return others.reverseMappedLinks
	}
	return nil
}

func (c *Checker) reverseMappedLinksOf(symbol *ast.Symbol) *ReverseMappedSymbolLinks {
	others := c.othersOf(symbol)
	if others.reverseMappedLinks == nil {
		return words.Publish(&others.reverseMappedLinks, new(ReverseMappedSymbolLinks))
	}
	return others.reverseMappedLinks
}

type otherSymbolLinks struct {
	owner                  *Checker
	aliasSymbolLinks       *AliasSymbolLinks
	membersAndExportsLinks *MembersAndExportsLinks
	typeAliasLinks         *TypeAliasLinks
	declaredTypeLinks      *DeclaredTypeLinks
	varianceLinks          *VarianceLinks
	moduleSymbolLinks      *ModuleSymbolLinks
	deferredSymbolLinks    *DeferredSymbolLinks
	exportTypeLinks        *ExportTypeLinks
	spreadLinks            *SpreadLinks
	reverseMappedLinks     *ReverseMappedSymbolLinks
}

func (c *Checker) othersOf(symbol *ast.Symbol) *otherSymbolLinks {
	if symbol != nil {
		if symbol.Others != 0 {
			if links := words.At[otherSymbolLinks](symbol.Others); links.owner == c {
				return links
			}
		} else {
			if !InCommon || symbol.Flags()&ast.SymbolFlagsTransient != 0 || words.Of(symbol) >= SharedWordStart {
				links := c.otherSymbolLinks.New()
				links.owner = c
				if !InCommon {
					symbol.Others = words.Of(links)
					return links
				}
				if found := host.CompareAndSwap(words.Of(&symbol.Others), 0, words.Of(links)); found != 0 {
					return words.At[otherSymbolLinks](found)
				}
				return links
			}
			links := c.otherSymbolLinks.Get(symbol)
			links.owner = c
			symbol.Others = words.Of(links)
			return links
		}
	}
	return c.otherSymbolLinks.Get(symbol)
}

func (c *Checker) aliasLinksOf(symbol *ast.Symbol) *AliasSymbolLinks {
	others := c.othersOf(symbol)
	if others.aliasSymbolLinks == nil {
		return words.Publish(&others.aliasSymbolLinks, new(AliasSymbolLinks))
	}
	return others.aliasSymbolLinks
}

func (c *Checker) membersAndExportsLinksOf(symbol *ast.Symbol) *MembersAndExportsLinks {
	others := c.othersOf(symbol)
	if others.membersAndExportsLinks == nil {
		return words.Publish(&others.membersAndExportsLinks, new(MembersAndExportsLinks))
	}
	return others.membersAndExportsLinks
}

func (c *Checker) typeAliasLinksOf(symbol *ast.Symbol) *TypeAliasLinks {
	others := c.othersOf(symbol)
	if others.typeAliasLinks == nil {
		return words.Publish(&others.typeAliasLinks, new(TypeAliasLinks))
	}
	return others.typeAliasLinks
}

func (c *Checker) declaredTypeLinksOf(symbol *ast.Symbol) *DeclaredTypeLinks {
	others := c.othersOf(symbol)
	if others.declaredTypeLinks == nil {
		return words.Publish(&others.declaredTypeLinks, new(DeclaredTypeLinks))
	}
	return others.declaredTypeLinks
}

func (c *Checker) varianceLinksOf(symbol *ast.Symbol) *VarianceLinks {
	others := c.othersOf(symbol)
	if others.varianceLinks == nil {
		return words.Publish(&others.varianceLinks, new(VarianceLinks))
	}
	return others.varianceLinks
}

func (c *Checker) moduleLinksOf(symbol *ast.Symbol) *ModuleSymbolLinks {
	others := c.othersOf(symbol)
	if others.moduleSymbolLinks == nil {
		return words.Publish(&others.moduleSymbolLinks, new(ModuleSymbolLinks))
	}
	return others.moduleSymbolLinks
}

func (c *Checker) deferredLinksOf(symbol *ast.Symbol) *DeferredSymbolLinks {
	others := c.othersOf(symbol)
	if others.deferredSymbolLinks == nil {
		return words.Publish(&others.deferredSymbolLinks, new(DeferredSymbolLinks))
	}
	return others.deferredSymbolLinks
}

func (c *Checker) exportTypeLinksOf(symbol *ast.Symbol) *ExportTypeLinks {
	others := c.othersOf(symbol)
	if others.exportTypeLinks == nil {
		return words.Publish(&others.exportTypeLinks, new(ExportTypeLinks))
	}
	return others.exportTypeLinks
}

func (c *Checker) knownExportTypeLinksOf(symbol *ast.Symbol) *ExportTypeLinks {
	if others := c.knownOthersOf(symbol); others != nil {
		return others.exportTypeLinks
	}
	return nil
}

func (c *Checker) spreadLinksOf(symbol *ast.Symbol) *SpreadLinks {
	others := c.othersOf(symbol)
	if others.spreadLinks == nil {
		return words.Publish(&others.spreadLinks, new(SpreadLinks))
	}
	return others.spreadLinks
}

func (c *Checker) knownSpreadLinksOf(symbol *ast.Symbol) *SpreadLinks {
	if others := c.knownOthersOf(symbol); others != nil {
		return others.spreadLinks
	}
	return nil
}
