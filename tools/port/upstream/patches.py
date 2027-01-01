"""What derive.py takes from upstream and how it changes it."""

import re

# Packages under internal/ to copy, in dependency order.
PACKAGES = [
    "debug", "stringutil", "tspath", "collections", "core", "diagnostics", "spanmap", "ast", "vfs", "jsnum", "scanner",
    "binder", "astnav", "parser", "vfs/vfsmatch", "contentmapper", "evaluator", "semver", "packagejson", "module",
    "outputpaths", "symlinks", "nativepath", "tsoptions", "modulespecifiers", "nodebuilder", "sourcemap", "printer",
    "pseudochecker", "checker", "transformers", "transformers/declarations", "transformers/estransforms",
    "transformers/inliners", "transformers/jsxtransforms", "transformers/moduletransforms",
    "transformers/tstransforms", "vfs/cachedvfs", "compiler", "diagnosticwriter", "execute/tsc/extendedconfigcache.go",
]

DROPPED_FILES = {
    "checker/tracer.go",  # --generateTrace
    "contentmapper/host.go", "contentmapper/hostimpl.go", "contentmapper/protocol_generated.go",
    "contentmapper/transform.go",  # Running a mapper starts a process, which needs --runExternalCode.
    "core/bfs.go", "core/context.go", "core/semaphore.go",  # Watch mode, the server and parallel work.
    "diagnostics/loc_generated.go",  # Translated messages.
    "nativepath/eintr_unix.go", "nativepath/realpath_linux.go", "nativepath/realpath_other.go",
    "nativepath/symlink_other.go",  # goosert/host does this.
    "sourcemap/source_mapper.go",  # Reading source maps is for the language service.
    "tsoptions/rawcompileroptions.go", "tsoptions/showconfig.go",
    "vfs/vfsmatch/prefetch.go",  # Concurrent directory reads.
    "vfs/walkdir.go",
}

OFFSET_CHECKS = r"^(?:// (?:Enforce the layout|Every concrete node embeds).*\n)?var \(\n(?:\t_ \[0 - unsafe\.Offsetof.*\n)+\)\n\n?"


def patch(files):
    f = files

    # Layout: check_imports verifies statically that every converted struct starts with its header.
    f["ast/ast_generated.go"].regex(OFFSET_CHECKS, "")
    f["checker/types.go"].regex(OFFSET_CHECKS, "")
    # A wrong cast is a bug in the compiler, never a property of its input, and casts are everywhere.
    f["ast/ast_generated.go"].text, casts = re.subn(
        r'\tif n\.Kind != Kind\w+ \{\n\t\tpanic\("Invalid node cast to \w+"\)\n\t\}\n', "", f["ast/ast_generated.go"].text)
    assert casts > 150, casts
    f["checker/types.go"].sub('\tif t.kind != kind {\n\t\tpanic("Invalid type cast")\n\t}\n', "")
    for name, target in (
        ("AsStructuredType", "StructuredType"),
        ("AsObjectType", "ObjectType"),
        ("AsTypeReference", "TypeReference"),
        ("AsInterfaceType", "InterfaceType"),
        ("AsUnionOrIntersectionType", "UnionOrIntersectionType"),
    ):
        f["checker/types.go"].body("Type." + name, f"\treturn (*{target})(unsafe.Pointer(t))")
    f["checker/mapper.go"].sub('\tif m.kind != kind {\n\t\tpanic("Incorrect type mapper kind")\n\t}\n', "")
    f["checker/mapper.go"].regex(OFFSET_CHECKS, "")
    f["ast/flow.go"].regex(r"^var _ \[0 - unsafe\.Offsetof.*\n\n?", "", 2)

    core = f["core/core.go"]
    core.drop("ApplyDebugStackLimit")
    core.body("StringifyJson", "\tout, err := appendJson(nil, input)\n\treturn string(out), err")
    core.sub("func StringifyJson(input any, prefix string, indent string)", "// StringifyJson writes the values that a parsed configuration file can hold.\nfunc StringifyJson(input any)")
    core.text += '''
func appendJson(out []byte, input any) ([]byte, error) {
	switch input := input.(type) {
	case nil:
		return append(out, "null"...), nil
	case string:
		return json.AppendString(out, input), nil
	case float64:
		return json.AppendNumber(out, input), nil
	case bool:
		return strconv.AppendBool(out, input), nil
	case []any:
		out = append(out, '[')
		for i, element := range input {
			if i > 0 {
				out = append(out, ',')
			}
			var err error
			if out, err = appendJson(out, element); err != nil {
				return out, err
			}
		}
		return append(out, ']'), nil
	case *collections.OrderedMap[string, any]:
		out = append(out, '{')
		first := true
		for key, value := range input.Entries() {
			if !first {
				out = append(out, ',')
			}
			first = false
			out = append(json.AppendString(out, key), ':')
			var err error
			if out, err = appendJson(out, value); err != nil {
				return out, err
			}
		}
		return append(out, '}'), nil
	}
	return out, errors.New("unsupported JSON value")
}
'''
    core.sub('import (\n', 'import (\n\t"errors"\n\t"github.com/microsoft/TypeScript/tsc/internal/collections"\n')
    # An iterator costs a call through a value for each element.
    core.sub("	for _, value := range slices.Backward(slice) {\n", """	for i := len(slice) - 1; i >= 0; i-- {
		value := slice[i]
""")
    core.sub("	for i, value := range slices.Backward(slice) {\n", """	for i := len(slice) - 1; i >= 0; i-- {
		value := slice[i]
""")
    # These took the address of the field, which would give it a place of its own.
    utilities = f["ast/utilities.go"]
    # Upstream compares each exported name with every statement: see overlay/internal/ast/statementnames.go.
    utilities.sub("			for _, statement := range p.Statements() {\n				if NodeHasName(statement, name) {\n",
                  "			for _, statement := range statementsNamed(p, name) {\n				{\n")
    utilities.drop("GetSymbolTable")
    for name, owner, field in (("GetMembers", "symbol.ensureExtra(arena)", "members"),
                               ("GetExports", "symbol.ensureExtra(arena)", "exports"),
                               ("GetLocals", "container.LocalsContainerData()", "Locals")):
        utilities.body(name, f"""
	owner := {owner}
	if owner.{field} == nil {{
		owner.{field} = NewSymbolTable()
	}}
	return owner.{field}
""")
    for name, count in (("checker/checker.go", 4), ("binder/binder.go", 1)):
        f[name].regex(r"^(\t+)(.*)ast\.GetSymbolTable\(&([\w.]+)\)(.*)\n",
                      r"\1if \3 == nil {\n\1\t\3 = ast.NewSymbolTable()\n\1}\n\1\2\3\4\n", count)
    modules = f["transformers/moduletransforms/commonjsmodule.go"]
    modules.regex(r"&(node|decl|exportSpecifier\.Name\(\))\.Loc\b", r"copyLoc(\1.Loc)", 5)
    modules.text += "\nfunc copyLoc(loc core.TextRange) *core.TextRange { return &loc }\n"
    grammar = f["checker/grammarchecks.go"]
    grammar.sub("var commonProp *ast.NamedMemberBase", "var postfixToken *ast.Node")
    grammar.regex(r"commonProp = &(prop\.As\w+\(\))\.NamedMemberBase", r"postfixToken = \1.PostfixToken", 2)
    grammar.regex(r"commonProp\.PostfixToken", "postfixToken", 2)
    f["ast/symbol.go"].body("NewSymbol", "\treturn (&SymbolWithData{}).Initialize()")
    # Nearly all symbols that a checker makes get links, so they come with them. See checker/links.go in the overlay.
    f["checker/checker.go"].sub("c.symbolWithDataArena.New().Initialize()", "c.newWholeSymbol()")
    f["checker/checker.go"].sub("c.symbolArena.New()", "c.newPartialSymbol()")
    f["checker/checker.go"].regex(r"^\tsymbolArena +core\.Arena\[ast\.Symbol\]\n\tsymbolWithDataArena +core\.Arena\[ast\.SymbolWithData\]\n", "")
    # The properties of most mapped types are made on demand, see mapped.go.
    types = f["checker/types.go"]
    types.sub("	lazy                  *LazyState // Resolved member layout and instantiation state\n", "")
    types.regex(r"^type StructuredType struct \{\n	ConstrainedType\n", "type StructuredType struct {\n	ConstrainedType\n"
                "	lazy       *LazyState // Resolved member layout and instantiation state\n")
    types.body("StructuredType.getLazyState", "	return t.lazy")
    types.sub("type LazyState struct {\n", "type LazyState struct {\n	origin             *mappedOrigin // for a mapped type\n")
    types.regex(r"^type MemberLayout struct \{\n", "type MemberLayout struct {\n	public           uint32          // 1 if all members are public, 2 if not, 0 if not known\n"
                "	requiredDone     uint32          // 0=not computed, 1=computing, 2=computed\n"
                "	sorted           *MemberLayout   // the same members in the order of declaration\n"
                "	requiredProps    []*ast.Symbol   // non-static-private, non-optional, non-partial symbols in members\n")
    types.sub("		symbol := lazy.layout.members.SymbolAt(index)\n		baseIndex := lazy.layout.baseIndices[index]\n		if baseIndex < 0 {",
              "		symbol := lazy.layout.members.SymbolAt(index)\n		baseIndex := int32(-1)\n		if lazy.origin == nil {\n"
              "			baseIndex = lazy.layout.baseIndices[index]\n		}\n"
              "		if lazy.origin != nil {\n			member = lazy.origin.makeProperty(index, symbol)\n		} else if baseIndex < 0 {")
    mapped = f["checker/checker.go"]
    mapped.sub("	if c.isMappedTypeWithKeyofConstraintDeclaration(t) {\n		// We have a { [P in keyof T]: X }\n",
               """	if c.isMappedTypeWithKeyofConstraintDeclaration(t) {
		// We have a { [P in keyof T]: X }
		if nameType == nil {
			if state := c.newMappedState(t, modifiersType, templateModifiers); state != nil {
				for _, info := range c.getIndexInfosOfType(modifiersType) {
					addMemberForKeyType(info.keyType)
				}
				c.setStructuredTypeMembers(t, nil, nil, nil, indexInfos)
				c.findPartialType(t).lazy = state
				return
			}
		}
""")
    mapped.regex(r"				isOptional := templateModifiers&MappedTypeModifiersIncludeOptional != 0(?:.*\n)*?				members.Set\(propName, prop\)\n",
                 "				members.Set(propName, c.newMappedProperty(t, templateModifiers, propName, keyType, propNameType, modifiersProp, shouldLinkPropDeclarations))\n")
    f["checker/relater.go"].sub("if requireOptionalProperties || targetProp.Flags()&ast.SymbolFlagsOptional == 0 && targetProp.CheckFlags()&ast.CheckFlagsPartial == 0 {",
                                "if requireOptionalProperties || !mapped.isOptional(targetProp) && targetProp.CheckFlags()&ast.CheckFlagsPartial == 0 {")
    mapped.sub("return s.Flags()&ast.SymbolFlagsOptional != 0 && node.Symbol().Members().Get(s.Name()) == nil",
               "return c.isOptionalInLayout(contextualType, s) && node.Symbol().Members().Get(s.Name()) == nil")
    f["checker/relater.go"].sub("			return p.Flags()&ast.SymbolFlagsOptional != 0\n		})\n	}\n	if t.flags&TypeFlagsSubstitution",
                                "			return resolved.getLazyState().isOptional(p)\n		})\n	}\n	if t.flags&TypeFlagsSubstitution")
    f["binder/binder.go"].sub("b.symbolWithDataArena.New().Initialize()", "ast.NewSymbol()")
    f["binder/binder.go"].sub(
        "\t\tsymbol = symbolTable.Get(name)\n\t\tif symbol == nil {\n\t\t\tsymbol = b.newSymbol(ast.SymbolFlagsNone, name)\n\t\t\tsymbolTable.Set(name, symbol)\n",
        "\t\tnameHash := ast.HashKey(name)\n\t\tsymbol = symbolTable.GetHashed(name, nameHash)\n\t\tif symbol == nil {\n\t\t\tsymbol = b.newSymbol(ast.SymbolFlagsNone, name)\n\t\t\tsymbolTable.AddNew(name, nameHash, symbol)\n",
    )
    # Compare a stored hash first: a name is three reads away from the table.
    symbols = f["ast/symbol.go"]
    symbols.sub(
        '\t"github.com/microsoft/TypeScript/tsc/internal/core"\n',
        '\t"github.com/microsoft/TypeScript/tsc/internal/core"\n\t"github.com/microsoft/TypeScript/tsc/internal/goosert/host"\n\t"github.com/microsoft/TypeScript/tsc/internal/goosert/textscan"\n\t"github.com/microsoft/TypeScript/tsc/internal/goosert/words"\n',
    )
    # Every lookup by name compares it, so keep the name in the symbol. Nothing renames a symbol that shares its data.
    symbols.sub("	data       *symbolData\n", "	data       *symbolData\n	name       string\n")
    symbols.sub("	name             string\n	declarations ", "	declarations ")
    symbols.sub("return s.data.name }", "return s.name }")
    symbols.sub("s.data.name = value", "s.name = value")
    symbols.sub("	s.data = other.data\n", "	s.data = other.data\n	s.name = other.name\n")
    symbols.sub("proxy.data.name = key", "proxy.name = key")
    # Pack hash (upper 32 bits) and symbol word offset (lower 32 bits) into one []uint64 slice.
    symbols.sub("	entries []*Symbol\n", "	entries []uint64 // uint64(hash)<<32 | uint64(words.Of(entry))\n	seen    uint64   // has a bit for the first six bits of each hash\n")
    symbols.sub("		m.entries = make([]*Symbol, 0, capacity)\n",
                "		m.entries = make([]uint64, 0, capacity)\n")
    symbols.body("SymbolMap.KeyAt", "\treturn words.At[Symbol](uint32(m.entries[i])).name")
    symbols.body("SymbolMap.SymbolAt", """\tsymbol := words.At[Symbol](uint32(m.entries[i]))
\tif symbol.flags == SymbolFlagsNameProxy {
\t\tsymbol = symbol.data.parent
\t}
\treturn symbol""")
    symbols.body("SymbolMap.Find", "	if m == nil {\n		return -1\n	}\n	return m.findHash(key, hashKey(key))")
    symbols.text += '''
func hashKey(key string) uint32 { return uint32(maphash.String(symbolTableSeed, key)) }

func (m *SymbolMap) findHash(key string, hash uint32) int {
	if m.seen>>(hash>>26)&1 == 0 {
		return -1
	}
	n := len(m.index)
	if n == 0 {
		return m.findHashLinearSlow(key, hash)
	}
	mask := uint32(n - 1)
	p := uint32(m.index[hash&mask])
	if p == 0 {
		return -1
	}
	if (p^hash)&^mask == 0 {
		i := int(p&mask - 1)
		if e := m.entries[i]; uint32(e>>32) == hash {
			return m.findHashVerifySlow(key, hash, i, uint32(e))
		}
	}
	return m.findHashSlow(key, hash)
}

func (m *SymbolMap) findHashVerifySlow(key string, hash uint32, i int, sym uint32) int {
	eq := textscan.Equal16(words.At[Symbol](sym).name, key)
	if eq > 0 {
		return i
	}
	if eq < 0 {
		return m.findHashLongSlow(key, hash, i)
	}
	return m.findHashSlow(key, hash)
}

func (m *SymbolMap) findHashLinearSlow(key string, hash uint32) int {
	for i, e := range m.entries {
		if uint32(e>>32) == hash {
			return m.findHashLinearMatchSlow(key, hash, i, uint32(e))
		}
	}
	return -1
}

func (m *SymbolMap) findHashLinearMatchSlow(key string, hash uint32, i int, sym uint32) int {
	eq := textscan.Equal16(words.At[Symbol](sym).name, key)
	if eq > 0 {
		return i
	}
	if eq < 0 {
		return m.findHashLinearLongSlow(key, hash, i)
	}
	return m.findHashLinearLongSlow(key, hash, i+1)
}

func (m *SymbolMap) findHashLinearLongSlow(key string, hash uint32, start int) int {
	for i := start; i < len(m.entries); i++ {
		e := m.entries[i]
		if uint32(e>>32) == hash && textscan.Equal(words.At[Symbol](uint32(e)).name, key) {
			return i
		}
	}
	return -1
}

func (m *SymbolMap) findHashLongSlow(key string, hash uint32, i int) int {
	if textscan.Equal(words.At[Symbol](uint32(m.entries[i])).name, key) {
		return i
	}
	return m.findHashSlow(key, hash)
}

func (m *SymbolMap) findHashSlow(key string, hash uint32) int {
	mask := uint32(len(m.index) - 1)
	for slot := (hash + 1) & mask; ; slot = (slot + 1) & mask {
		p := uint32(m.index[slot])
		if p == 0 {
			return -1
		}
		if (p^hash)&^mask == 0 {
			i := int(p&mask - 1)
			if e := m.entries[i]; uint32(e>>32) == hash && textscan.Equal(words.At[Symbol](uint32(e)).name, key) {
				return i
			}
		}
	}
}
'''
    # The key is nearly always the name of the symbol.
    symbols.sub("	if i := m.Find(key); i >= 0 {\n		if replace {\n			m.entries[i] = makeEntry(key, symbol)\n", """	hash, entry := symbol.hash, symbol
	if key != symbol.name {
		hash, entry = hashKey(key), nil
	} else if hash == 0 {
		hash = hashKey(key)
		symbol.hash = hash
	}
	if i := m.findHash(key, hash); i >= 0 {
		if replace {
			if entry == nil {
				entry = makeEntry(key, symbol)
			}
			m.entries[i] = uint64(hash)<<32 | uint64(words.Of(entry))
""")
    symbols.sub("	m.entries = append(m.entries, makeEntry(key, symbol))\n", "	if entry == nil {\n		entry = makeEntry(key, symbol)\n	}\n	m.entries = append(m.entries, uint64(hash)<<32|uint64(words.Of(entry)))\n	m.seen |= 1 << (hash >> 26)\n")
    symbols.sub("		m.entries = make([]*Symbol, 0, 2)\n", "		m.entries = make([]uint64, 0, 2)\n")
    symbols.sub("		m.insertIndex(key, i)\n", "		m.insertIndex(hash, i)\n")
    symbols.sub("	for i := range m.entries {\n		m.insertIndex(m.KeyAt(i), i)\n	}\n",
                "	for i, e := range m.entries {\n		m.insertIndex(uint32(e>>32), i)\n	}\n")
    # A slot also keeps the bits of the hash that did not choose it, above the number of the entry.
    symbols.sub("	m.index[slot] = int32(i + 1)\n", "	m.index[slot] = int32(uint32(i+1) | hash&^mask)\n")
    symbols.sub("insertIndex(key string, i int)", "insertIndex(hash uint32, i int)")
    symbols.sub("	mask := uint64(len(m.index) - 1)\n	slot := maphash.String(symbolTableSeed, key) & mask\n	for",
                "	mask := uint32(len(m.index) - 1)\n	slot := hash & mask\n	for")
    symbols.sub("	clone.entries = slices.Clone(m.entries)\n",
                "	clone.entries = slices.Clone(m.entries)\n	clone.seen = m.seen\n")
    symbols.sub("""		clear(m.entries)
		clear(m.index)
		m.entries = m.entries[:0]""", """		if len(m.index) != 0 {
			clear(m.index)
		}
		m.entries = m.entries[:0]
		m.seen = 0""")
    symbols.text += '''
// GetHash looks up key using a precomputed hash from HashKey without reloading entries[i].
func (m *SymbolMap) GetHash(key string, hash uint32) *Symbol {
	if m == nil || m.seen>>(hash>>26)&1 == 0 {
		return nil
	}
	n := len(m.index)
	if n == 0 {
		return m.getHashLinearSlow(key, hash)
	}
	mask := uint32(n - 1)
	p := uint32(m.index[hash&mask])
	if p == 0 {
		return nil
	}
	if (p^hash)&^mask == 0 {
		i := int(p&mask - 1)
		if e := m.entries[i]; uint32(e>>32) == hash {
			return m.getHashVerifySlow(key, hash, uint32(e))
		}
	}
	return m.getHashSlow(key, hash)
}

func (m *SymbolMap) getHashVerifySlow(key string, hash uint32, sym uint32) *Symbol {
	s := words.At[Symbol](sym)
	eq := textscan.Equal16(s.name, key)
	if eq > 0 {
		if s.flags == SymbolFlagsNameProxy {
			return s.data.parent
		}
		return s
	}
	if eq < 0 && textscan.Equal(s.name, key) {
		if s.flags == SymbolFlagsNameProxy {
			return s.data.parent
		}
		return s
	}
	return m.getHashSlow(key, hash)
}

func (m *SymbolMap) getHashLinearSlow(key string, hash uint32) *Symbol {
	for i, e := range m.entries {
		if uint32(e>>32) == hash {
			return m.getHashLinearMatchSlow(key, hash, i, uint32(e))
		}
	}
	return nil
}

func (m *SymbolMap) getHashLinearMatchSlow(key string, hash uint32, i int, sym uint32) *Symbol {
	s := words.At[Symbol](sym)
	eq := textscan.Equal16(s.name, key)
	if eq > 0 {
		if s.flags == SymbolFlagsNameProxy {
			return s.data.parent
		}
		return s
	}
	if eq < 0 {
		return m.getHashLinearLongSlow(key, hash, i)
	}
	return m.getHashLinearLongSlow(key, hash, i+1)
}

func (m *SymbolMap) getHashLinearLongSlow(key string, hash uint32, start int) *Symbol {
	for j := start; j < len(m.entries); j++ {
		ej := m.entries[j]
		if uint32(ej>>32) == hash {
			sj := words.At[Symbol](uint32(ej))
			if textscan.Equal(sj.name, key) {
				if sj.flags == SymbolFlagsNameProxy {
					return sj.data.parent
				}
				return sj
			}
		}
	}
	return nil
}

func (m *SymbolMap) getHashSlow(key string, hash uint32) *Symbol {
	mask := uint32(len(m.index) - 1)
	for slot := (hash + 1) & mask; ; slot = (slot + 1) & mask {
		p := uint32(m.index[slot])
		if p == 0 {
			return nil
		}
		if (p^hash)&^mask == 0 {
			i := int(p&mask - 1)
			if e := m.entries[i]; uint32(e>>32) == hash {
				s := words.At[Symbol](uint32(e))
				if textscan.Equal(s.name, key) {
					if s.flags == SymbolFlagsNameProxy {
						return s.data.parent
					}
					return s
				}
			}
		}
	}
}

// AddNew appends a symbol whose key is already known to be absent from the table.
func (m *SymbolMap) AddNew(key string, hash uint32, symbol *Symbol) {
	entry := symbol
	if key != symbol.name {
		entry = makeEntry(key, symbol)
	} else if symbol.hash == 0 {
		symbol.hash = hash
	}
	i := len(m.entries)
	if cap(m.entries) == 0 {
		m.entries = make([]uint64, 0, 2)
	}
	m.entries = append(m.entries, uint64(hash)<<32|uint64(words.Of(entry)))
	m.seen |= 1 << (hash >> 26)
	if len(m.index) != 0 && len(m.entries)*4 <= len(m.index)*3 {
		m.insertIndex(hash, i)
	} else if len(m.entries) > symbolTableLinearMax {
		m.buildIndex()
	}
}
'''
    # Mix each value into the key as it comes, without a buffer. Only the identity of a key matters.
    # The comparison of declarations after an edit needs all types.
    resolver = f["checker/emitresolver.go"]
    resolver.sub("	return r.checker.GetEffectiveDeclarationFlags(node, flags)\n",
                 "	if ShowPrivateMembers {\n		flags &^= ast.ModifierFlagsPrivate\n	}\n	return r.checker.GetEffectiveDeclarationFlags(node, flags)\n")
    resolver.sub("func (r *EmitResolver) GetEffectiveDeclarationFlags(", """// ShowPrivateMembers makes declarations say the types of private members, for comparison.
var ShowPrivateMembers bool

func (r *EmitResolver) GetEffectiveDeclarationFlags(""")
    checker = f["checker/checker.go"]
    checker.sub("	inlineLength   int\n	overflowBuffer []byte\n	inlineBuffer   [192]byte\n", "	h1, h2 uint64\n")
    checker.drop("keyBuilder.spill", "keyBuilder.reserve")
    checker.regex(r"^\tb\.reserve\(.*\n", "", 2)
    checker.body("keyBuilder.hash", "	return CacheHashKey(xxh3.Finish(b.h1, b.h2))")
    for name, value in (("writeByte", "1<<40 | uint64(c)"), ("writeUint32", "1<<41 | uint64(v)"), ("writeUint64", "v")):
        checker.body("keyBuilder." + name, "	b.h1, b.h2 = xxh3.Add(b.h1, b.h2, " + value + ")")
    checker.body("keyBuilder.writeString", "	h := xxh3.HashString128(s)\n	b.writeUint64(h.Hi)\n	b.writeUint64(h.Lo)")
    checker.sub(
        "core.Some(t.alias.typeArguments, c.couldContainTypeVariables)",
        "c.someCouldContainTypeVariables(t.alias.typeArguments)",
    )
    checker.sub(
        "core.Some(c.getTypeArguments(t), c.couldContainTypeVariables)",
        "c.someCouldContainTypeVariables(c.getTypeArguments(t))",
    )
    checker.sub(
        "core.Some(t.Types(), c.couldContainTypeVariables)",
        "c.someCouldContainTypeVariables(t.Types())",
    )
    checker.sub(
        "resultCouldContainObjectFlags := core.Some(typeArguments, c.couldContainTypeVariables)",
        "resultCouldContainObjectFlags := c.someCouldContainTypeVariables(typeArguments)",
    )
    # Direct instantiation loops (avoid indirect Func dispatch via instantiateList) and zero-alloc instantiateTypeAlias.
    checker.body("Checker.instantiateTypeAlias", """	if alias == nil {
		return nil
	}
	newArgs := c.instantiateTypes(alias.typeArguments, m)
	if core.Same(newArgs, alias.typeArguments) {
		return alias
	}
	return &TypeAlias{symbol: alias.symbol, typeArguments: newArgs}""")
    checker.body("Checker.instantiateTypes", """	if m == nil || len(types) == 0 {
		return types
	}
	for i, value := range types {
		if value == nil || (value.flags&TypeFlagsStructuredOrInstantiable == 0 && value.alias == nil) ||
			(value.objectFlags&(ObjectFlagsCouldContainTypeVariablesComputed|ObjectFlagsCouldContainTypeVariables) == ObjectFlagsCouldContainTypeVariablesComputed && value.alias == nil) {
			continue
		}
		mapped := c.instantiateType(value, m)
		if mapped != value {
			result := make([]*Type, len(types))
			copy(result, types[:i])
			result[i] = mapped
			for j := i + 1; j < len(types); j++ {
				v := types[j]
				if v == nil || (v.flags&TypeFlagsStructuredOrInstantiable == 0 && v.alias == nil) ||
					(v.objectFlags&(ObjectFlagsCouldContainTypeVariablesComputed|ObjectFlagsCouldContainTypeVariables) == ObjectFlagsCouldContainTypeVariablesComputed && v.alias == nil) {
					result[j] = v
				} else {
					result[j] = c.instantiateType(v, m)
				}
			}
			return result
		}
	}
	return types""")
    checker.body("Checker.instantiateSymbols", """	for i, value := range symbols {
		mapped := c.instantiateSymbol(value, m)
		if mapped != value {
			result := make([]*ast.Symbol, len(symbols))
			copy(result, symbols[:i])
			result[i] = mapped
			for j := i + 1; j < len(symbols); j++ {
				result[j] = c.instantiateSymbol(symbols[j], m)
			}
			return result
		}
	}
	return symbols""")
    checker.body("Checker.instantiateSignatures", """	for i, value := range signatures {
		mapped := c.instantiateSignature(value, m)
		if mapped != value {
			result := make([]*Signature, len(signatures))
			copy(result, signatures[:i])
			result[i] = mapped
			for j := i + 1; j < len(signatures); j++ {
				result[j] = c.instantiateSignature(signatures[j], m)
			}
			return result
		}
	}
	return signatures""")
    checker.body("Checker.instantiateIndexInfos", """	for i, value := range indexInfos {
		mapped := c.instantiateIndexInfo(value, m)
		if mapped != value {
			result := make([]*IndexInfo, len(indexInfos))
			copy(result, indexInfos[:i])
			result[i] = mapped
			for j := i + 1; j < len(indexInfos); j++ {
				result[j] = c.instantiateIndexInfo(indexInfos[j], m)
			}
			return result
		}
	}
	return indexInfos""")
    # Frameless fast path for Simple/Pair/Triple/Quad/Array TypeMapper + flattening; slow path handles Merged/Composite/etc.
    f["checker/mapper.go"].sub("""	TypeMapperKindUnknown TypeMapperKind = iota
	TypeMapperKindSimple
	TypeMapperKindArray""", """	TypeMapperKindUnknown TypeMapperKind = iota
	TypeMapperKindSimple
	TypeMapperKindPair
	TypeMapperKindTriple
	TypeMapperKindQuad
	TypeMapperKindArray""")
    f["checker/mapper.go"].body("newTypeMapper", """	if len(sources) == 1 {
		return newSimpleTypeMapper(sources[0], targets[0])
	}
	if len(sources) == 2 && len(targets) >= 2 {
		return newPairTypeMapper(sources[0], sources[1], targets[0], targets[1])
	}
	if len(sources) == 3 && len(targets) >= 3 {
		return newTripleTypeMapper(sources[0], sources[1], sources[2], targets[0], targets[1], targets[2])
	}
	if len(sources) == 4 && len(targets) >= 4 {
		return newQuadTypeMapper(sources[0], sources[1], sources[2], sources[3], targets[0], targets[1], targets[2], targets[3])
	}
	return newArrayTypeMapper(sources, targets)""")
    f["checker/mapper.go"].body("Checker.combineTypeMappers", """	if m1 == nil {
		return m2
	}
	if m2 != nil {
		if m1.kind == TypeMapperKindSimple {
			s1 := castTypeMapper[SimpleTypeMapper](m1, TypeMapperKindSimple)
			if s1.target == s1.source {
				return m2
			}
			if isClosedForInstantiate(s1.target) {
				if m2.kind == TypeMapperKindSimple {
					s2 := castTypeMapper[SimpleTypeMapper](m2, TypeMapperKindSimple)
					return newPairTypeMapper(s1.source, s2.source, s1.target, s2.target)
				}
				if m2.kind == TypeMapperKindPair {
					p2 := castTypeMapper[PairTypeMapper](m2, TypeMapperKindPair)
					return newTripleTypeMapper(s1.source, p2.s0, p2.s1, s1.target, p2.t0, p2.t1)
				}
				if m2.kind == TypeMapperKindTriple {
					tr2 := castTypeMapper[TripleTypeMapper](m2, TypeMapperKindTriple)
					return newQuadTypeMapper(s1.source, tr2.s0, tr2.s1, tr2.s2, s1.target, tr2.t0, tr2.t1, tr2.t2)
				}
			}
		} else if m1.kind == TypeMapperKindPair {
			p1 := castTypeMapper[PairTypeMapper](m1, TypeMapperKindPair)
			if p1.t0 != p1.s0 && p1.t1 != p1.s1 && isClosedForInstantiate(p1.t0) && isClosedForInstantiate(p1.t1) {
				if m2.kind == TypeMapperKindSimple {
					s2 := castTypeMapper[SimpleTypeMapper](m2, TypeMapperKindSimple)
					return newTripleTypeMapper(p1.s0, p1.s1, s2.source, p1.t0, p1.t1, s2.target)
				}
				if m2.kind == TypeMapperKindPair {
					p2 := castTypeMapper[PairTypeMapper](m2, TypeMapperKindPair)
					return newQuadTypeMapper(p1.s0, p1.s1, p2.s0, p2.s1, p1.t0, p1.t1, p2.t0, p2.t1)
				}
			}
		} else if m1.kind == TypeMapperKindTriple && m2.kind == TypeMapperKindSimple {
			tr1 := castTypeMapper[TripleTypeMapper](m1, TypeMapperKindTriple)
			if tr1.t0 != tr1.s0 && tr1.t1 != tr1.s1 && tr1.t2 != tr1.s2 && isClosedForInstantiate(tr1.t0) && isClosedForInstantiate(tr1.t1) && isClosedForInstantiate(tr1.t2) {
				s2 := castTypeMapper[SimpleTypeMapper](m2, TypeMapperKindSimple)
				return newQuadTypeMapper(tr1.s0, tr1.s1, tr1.s2, s2.source, tr1.t0, tr1.t1, tr1.t2, s2.target)
			}
		}
	}
	return newCompositeTypeMapper(c, m1, m2)""")
    f["checker/mapper.go"].body("mergeTypeMappers", """	if m1 == nil {
		return m2
	}
	if m2 != nil {
		if m1.kind == TypeMapperKindSimple {
			s1 := castTypeMapper[SimpleTypeMapper](m1, TypeMapperKindSimple)
			if m2.kind == TypeMapperKindSimple {
				s2 := castTypeMapper[SimpleTypeMapper](m2, TypeMapperKindSimple)
				nt0 := s1.target
				if nt0 == s2.source {
					nt0 = s2.target
				}
				return newPairTypeMapper(s1.source, s2.source, nt0, s2.target)
			}
			if m2.kind == TypeMapperKindPair {
				p2 := castTypeMapper[PairTypeMapper](m2, TypeMapperKindPair)
				nt0 := s1.target
				if nt0 == p2.s0 {
					nt0 = p2.t0
				} else if nt0 == p2.s1 {
					nt0 = p2.t1
				}
				return newTripleTypeMapper(s1.source, p2.s0, p2.s1, nt0, p2.t0, p2.t1)
			}
			if m2.kind == TypeMapperKindTriple {
				tr2 := castTypeMapper[TripleTypeMapper](m2, TypeMapperKindTriple)
				nt0 := s1.target
				if nt0 == tr2.s0 {
					nt0 = tr2.t0
				} else if nt0 == tr2.s1 {
					nt0 = tr2.t1
				} else if nt0 == tr2.s2 {
					nt0 = tr2.t2
				}
				return newQuadTypeMapper(s1.source, tr2.s0, tr2.s1, tr2.s2, nt0, tr2.t0, tr2.t1, tr2.t2)
			}
		} else if m1.kind == TypeMapperKindPair {
			p1 := castTypeMapper[PairTypeMapper](m1, TypeMapperKindPair)
			if m2.kind == TypeMapperKindSimple {
				s2 := castTypeMapper[SimpleTypeMapper](m2, TypeMapperKindSimple)
				nt0 := p1.t0
				if nt0 == s2.source {
					nt0 = s2.target
				}
				nt1 := p1.t1
				if nt1 == s2.source {
					nt1 = s2.target
				}
				return newTripleTypeMapper(p1.s0, p1.s1, s2.source, nt0, nt1, s2.target)
			}
			if m2.kind == TypeMapperKindPair {
				p2 := castTypeMapper[PairTypeMapper](m2, TypeMapperKindPair)
				nt0 := p1.t0
				if nt0 == p2.s0 {
					nt0 = p2.t0
				} else if nt0 == p2.s1 {
					nt0 = p2.t1
				}
				nt1 := p1.t1
				if nt1 == p2.s0 {
					nt1 = p2.t0
				} else if nt1 == p2.s1 {
					nt1 = p2.t1
				}
				return newQuadTypeMapper(p1.s0, p1.s1, p2.s0, p2.s1, nt0, nt1, p2.t0, p2.t1)
			}
		} else if m1.kind == TypeMapperKindTriple && m2.kind == TypeMapperKindSimple {
			tr1 := castTypeMapper[TripleTypeMapper](m1, TypeMapperKindTriple)
			s2 := castTypeMapper[SimpleTypeMapper](m2, TypeMapperKindSimple)
			nt0 := tr1.t0
			if nt0 == s2.source {
				nt0 = s2.target
			}
			nt1 := tr1.t1
			if nt1 == s2.source {
				nt1 = s2.target
			}
			nt2 := tr1.t2
			if nt2 == s2.source {
				nt2 = s2.target
			}
			return newQuadTypeMapper(tr1.s0, tr1.s1, tr1.s2, s2.source, nt0, nt1, nt2, s2.target)
		}
	}
	return newMergedTypeMapper(m1, m2)""")
    f["checker/mapper.go"].body("prependTypeMapping", """	s0 := getNonDistributedTypeParameter(source)
	if mapper == nil {
		return newSimpleTypeMapper(s0, target)
	}
	if mapper.kind == TypeMapperKindSimple {
		s2 := castTypeMapper[SimpleTypeMapper](mapper, TypeMapperKindSimple)
		nt0 := target
		if nt0 == s2.source {
			nt0 = s2.target
		}
		return newPairTypeMapper(s0, s2.source, nt0, s2.target)
	}
	if mapper.kind == TypeMapperKindPair {
		p2 := castTypeMapper[PairTypeMapper](mapper, TypeMapperKindPair)
		nt0 := target
		if nt0 == p2.s0 {
			nt0 = p2.t0
		} else if nt0 == p2.s1 {
			nt0 = p2.t1
		}
		return newTripleTypeMapper(s0, p2.s0, p2.s1, nt0, p2.t0, p2.t1)
	}
	if mapper.kind == TypeMapperKindTriple {
		tr2 := castTypeMapper[TripleTypeMapper](mapper, TypeMapperKindTriple)
		nt0 := target
		if nt0 == tr2.s0 {
			nt0 = tr2.t0
		} else if nt0 == tr2.s1 {
			nt0 = tr2.t1
		} else if nt0 == tr2.s2 {
			nt0 = tr2.t2
		}
		return newQuadTypeMapper(s0, tr2.s0, tr2.s1, tr2.s2, nt0, tr2.t0, tr2.t1, tr2.t2)
	}
	return newMergedTypeMapper(newSimpleTypeMapper(s0, target), mapper)""")
    f["checker/mapper.go"].body("appendTypeMapping", """	s := getNonDistributedTypeParameter(source)
	if mapper == nil {
		return newSimpleTypeMapper(s, target)
	}
	if mapper.kind == TypeMapperKindSimple {
		s1 := castTypeMapper[SimpleTypeMapper](mapper, TypeMapperKindSimple)
		nt0 := s1.target
		if nt0 == s {
			nt0 = target
		}
		return newPairTypeMapper(s1.source, s, nt0, target)
	}
	if mapper.kind == TypeMapperKindPair {
		p1 := castTypeMapper[PairTypeMapper](mapper, TypeMapperKindPair)
		nt0 := p1.t0
		if nt0 == s {
			nt0 = target
		}
		nt1 := p1.t1
		if nt1 == s {
			nt1 = target
		}
		return newTripleTypeMapper(p1.s0, p1.s1, s, nt0, nt1, target)
	}
	if mapper.kind == TypeMapperKindTriple {
		tr1 := castTypeMapper[TripleTypeMapper](mapper, TypeMapperKindTriple)
		nt0 := tr1.t0
		if nt0 == s {
			nt0 = target
		}
		nt1 := tr1.t1
		if nt1 == s {
			nt1 = target
		}
		nt2 := tr1.t2
		if nt2 == s {
			nt2 = target
		}
		return newQuadTypeMapper(tr1.s0, tr1.s1, tr1.s2, s, nt0, nt1, nt2, target)
	}
	return newMergedTypeMapper(mapper, newSimpleTypeMapper(s, target))""")
    f["checker/mapper.go"].body("TypeMapper.Map", """	switch m.kind {
	case TypeMapperKindSimple:
		s := castTypeMapper[SimpleTypeMapper](m, TypeMapperKindSimple)
		if t == s.source {
			return s.target
		}
		return t
	case TypeMapperKindPair:
		p := castTypeMapper[PairTypeMapper](m, TypeMapperKindPair)
		if t == p.s0 {
			return p.t0
		}
		if t == p.s1 {
			return p.t1
		}
		return t
	case TypeMapperKindTriple:
		tr := castTypeMapper[TripleTypeMapper](m, TypeMapperKindTriple)
		if t == tr.s0 {
			return tr.t0
		}
		if t == tr.s1 {
			return tr.t1
		}
		if t == tr.s2 {
			return tr.t2
		}
		return t
	case TypeMapperKindQuad:
		q := castTypeMapper[QuadTypeMapper](m, TypeMapperKindQuad)
		if t == q.s0 {
			return q.t0
		}
		if t == q.s1 {
			return q.t1
		}
		if t == q.s2 {
			return q.t2
		}
		if t == q.s3 {
			return q.t3
		}
		return t
	case TypeMapperKindArray:
		a := castTypeMapper[ArrayTypeMapper](m, TypeMapperKindArray)
		for i, s := range a.sources {
			if t == s {
				return a.targets[i]
			}
		}
		return t
	}
	return m.mapSlow(t)""")
    f["checker/mapper.go"].text += """
func isClosedForInstantiate(t *Type) bool {
	if t == nil || (t.flags&TypeFlagsStructuredOrInstantiable == 0 && t.alias == nil) || (t.flags&TypeFlagsObject != 0 && t.objectFlags&ObjectFlagsNoOuterTypeParameters != 0) {
		return true
	}
	return t.objectFlags&(ObjectFlagsCouldContainTypeVariablesComputed|ObjectFlagsCouldContainTypeVariables) == ObjectFlagsCouldContainTypeVariablesComputed && (t.alias == nil || len(t.alias.typeArguments) == 0)
}

type PairTypeMapper struct {
	TypeMapperBase
	s0, s1 *Type
	t0, t1 *Type
}

func newPairTypeMapper(s0, s1, t0, t1 *Type) *TypeMapper {
	m := &PairTypeMapper{}
	m.kind = TypeMapperKindPair
	m.pure = true
	m.variables = variablesSeen | variableBitOf(s0) | variableBitOf(s1)
	m.s0 = s0
	m.s1 = s1
	m.t0 = t0
	m.t1 = t1
	return &m.TypeMapper
}

type TripleTypeMapper struct {
	TypeMapperBase
	s0, s1, s2 *Type
	t0, t1, t2 *Type
}

func newTripleTypeMapper(s0, s1, s2, t0, t1, t2 *Type) *TypeMapper {
	m := &TripleTypeMapper{}
	m.kind = TypeMapperKindTriple
	m.pure = true
	m.variables = variablesSeen | variableBitOf(s0) | variableBitOf(s1) | variableBitOf(s2)
	m.s0 = s0
	m.s1 = s1
	m.s2 = s2
	m.t0 = t0
	m.t1 = t1
	m.t2 = t2
	return &m.TypeMapper
}

type QuadTypeMapper struct {
	TypeMapperBase
	s0, s1, s2, s3 *Type
	t0, t1, t2, t3 *Type
}

func newQuadTypeMapper(s0, s1, s2, s3, t0, t1, t2, t3 *Type) *TypeMapper {
	m := &QuadTypeMapper{}
	m.kind = TypeMapperKindQuad
	m.pure = true
	m.variables = variablesSeen | variableBitOf(s0) | variableBitOf(s1) | variableBitOf(s2) | variableBitOf(s3)
	m.s0 = s0
	m.s1 = s1
	m.s2 = s2
	m.s3 = s3
	m.t0 = t0
	m.t1 = t1
	m.t2 = t2
	m.t3 = t3
	return &m.TypeMapper
}

func (m *TypeMapper) mapSlow(t *Type) *Type {
	if v := m.variables; v != 0 && t.flags&TypeFlagsTypeParameter != 0 {
		if v&identityBitOf(t) == 0 {
			return t
		}
	}
	return m.mapSlowLoop(t)
}

func (m *TypeMapper) mapSlowLoop(t *Type) *Type {
	var tBit uint32
	for {
		if v := m.variables; v != 0 {
			if tBit == 0 {
				tBit = variableBitOf(t)
			}
			if v&tBit == 0 {
				return t
			}
		}
		switch m.kind {
		case TypeMapperKindSimple:
			s := castTypeMapper[SimpleTypeMapper](m, TypeMapperKindSimple)
			if t == s.source {
				return s.target
			}
			return t
		case TypeMapperKindPair:
			p := castTypeMapper[PairTypeMapper](m, TypeMapperKindPair)
			if t == p.s0 {
				return p.t0
			}
			if t == p.s1 {
				return p.t1
			}
			return t
		case TypeMapperKindTriple:
			tr := castTypeMapper[TripleTypeMapper](m, TypeMapperKindTriple)
			if t == tr.s0 {
				return tr.t0
			}
			if t == tr.s1 {
				return tr.t1
			}
			if t == tr.s2 {
				return tr.t2
			}
			return t
		case TypeMapperKindQuad:
			q := castTypeMapper[QuadTypeMapper](m, TypeMapperKindQuad)
			if t == q.s0 {
				return q.t0
			}
			if t == q.s1 {
				return q.t1
			}
			if t == q.s2 {
				return q.t2
			}
			if t == q.s3 {
				return q.t3
			}
			return t
		case TypeMapperKindArray:
			a := castTypeMapper[ArrayTypeMapper](m, TypeMapperKindArray)
			for i, s := range a.sources {
				if t == s {
					return a.targets[i]
				}
			}
			return t
		case TypeMapperKindMerged:
			mg := castTypeMapper[MergedTypeMapper](m, TypeMapperKindMerged)
			m1 := mg.m1
			v1 := m1.variables
			if v1 != 0 && tBit == 0 {
				tBit = variableBitOf(t)
			}
			if v1 == 0 || v1&tBit != 0 {
				var nt *Type
				switch m1.kind {
				case TypeMapperKindSimple:
					s := castTypeMapper[SimpleTypeMapper](m1, TypeMapperKindSimple)
					if t == s.source {
						nt = s.target
					} else {
						nt = t
					}
				case TypeMapperKindPair:
					p := castTypeMapper[PairTypeMapper](m1, TypeMapperKindPair)
					if t == p.s0 {
						nt = p.t0
					} else if t == p.s1 {
						nt = p.t1
					} else {
						nt = t
					}
				case TypeMapperKindTriple:
					tr := castTypeMapper[TripleTypeMapper](m1, TypeMapperKindTriple)
					if t == tr.s0 {
						nt = tr.t0
					} else if t == tr.s1 {
						nt = tr.t1
					} else if t == tr.s2 {
						nt = tr.t2
					} else {
						nt = t
					}
				case TypeMapperKindQuad:
					q := castTypeMapper[QuadTypeMapper](m1, TypeMapperKindQuad)
					if t == q.s0 {
						nt = q.t0
					} else if t == q.s1 {
						nt = q.t1
					} else if t == q.s2 {
						nt = q.t2
					} else if t == q.s3 {
						nt = q.t3
					} else {
						nt = t
					}
				case TypeMapperKindArray:
					a := castTypeMapper[ArrayTypeMapper](m1, TypeMapperKindArray)
					nt = t
					for i, s := range a.sources {
						if t == s {
							nt = a.targets[i]
							break
						}
					}
				default:
					nt = m1.Map(t)
				}
				if nt != t {
					t = nt
					tBit = 0
				}
			}
			m = mg.m2
			continue
		case TypeMapperKindComposite:
			comp := castTypeMapper[CompositeTypeMapper](m, TypeMapperKindComposite)
			m1 := comp.m1
			v1 := m1.variables
			if v1 != 0 && tBit == 0 {
				tBit = variableBitOf(t)
			}
			if v1 == 0 || v1&tBit != 0 {
				var t1 *Type
				switch m1.kind {
				case TypeMapperKindSimple:
					s := castTypeMapper[SimpleTypeMapper](m1, TypeMapperKindSimple)
					if t == s.source {
						t1 = s.target
					} else {
						t1 = t
					}
				case TypeMapperKindPair:
					p := castTypeMapper[PairTypeMapper](m1, TypeMapperKindPair)
					if t == p.s0 {
						t1 = p.t0
					} else if t == p.s1 {
						t1 = p.t1
					} else {
						t1 = t
					}
				case TypeMapperKindTriple:
					tr := castTypeMapper[TripleTypeMapper](m1, TypeMapperKindTriple)
					if t == tr.s0 {
						t1 = tr.t0
					} else if t == tr.s1 {
						t1 = tr.t1
					} else if t == tr.s2 {
						t1 = tr.t2
					} else {
						t1 = t
					}
				case TypeMapperKindQuad:
					q := castTypeMapper[QuadTypeMapper](m1, TypeMapperKindQuad)
					if t == q.s0 {
						t1 = q.t0
					} else if t == q.s1 {
						t1 = q.t1
					} else if t == q.s2 {
						t1 = q.t2
					} else if t == q.s3 {
						t1 = q.t3
					} else {
						t1 = t
					}
				case TypeMapperKindArray:
					a := castTypeMapper[ArrayTypeMapper](m1, TypeMapperKindArray)
					t1 = t
					for i, s := range a.sources {
						if t == s {
							t1 = a.targets[i]
							break
						}
					}
				default:
					t1 = m1.Map(t)
				}
				if t1 != t {
					return comp.c.instantiateType(t1, comp.m2)
				}
			}
			m = comp.m2
			continue
		case TypeMapperKindArrayToSingle:
			a := castTypeMapper[ArrayToSingleTypeMapper](m, TypeMapperKindArrayToSingle)
			for _, s := range a.sources {
				if t == s {
					return a.target
				}
			}
			return t
		case TypeMapperKindDeferred:
			return castTypeMapper[DeferredTypeMapper](m, TypeMapperKindDeferred).Map(t)
		case TypeMapperKindFunction:
			return castTypeMapper[FunctionTypeMapper](m, TypeMapperKindFunction).Map(t)
		case TypeMapperKindInference:
			return castTypeMapper[InferenceTypeMapper](m, TypeMapperKindInference).Map(t)
		default:
			panic("Invalid type mapper kind")
		}
	}
}
"""
    # Share precomputed packagesMap from Program and avoid scanning all resolvedModules per worker.
    f["checker/utilities.go"].body("Checker.getPackagesMap", """\tif c.packagesMap == nil {
\t\tc.packagesMap = c.program.GetPackagesMap()
\t}
\treturn c.packagesMap""")
    f["compiler/fileloader.go"].sub("	resolvedModules               map[tspath.PathKey]module.ModeAwareCache[*module.ResolvedModule]\n",
                                    "	resolvedModules               map[tspath.PathKey]module.ModeAwareCache[*module.ResolvedModule]\n	builtPackagesMap              map[string]bool\n")
    f["compiler/filesparser.go"].sub("		resolvedModules[key] = module.ModeAwareCache[*module.ResolvedModule]{\n			module.ModeAwareCacheKey{Name: value.libraryName, Mode: core.ModuleKindCommonJS}: value.resolution,\n		}\n",
                                     """		resolvedModules[key] = module.ModeAwareCache[*module.ResolvedModule]{
			module.ModeAwareCacheKey{Name: value.libraryName, Mode: core.ModuleKindCommonJS}: value.resolution,
		}
		if !early.unusual && early.packagesMap != nil && value.resolution != nil && value.resolution.PackageId.Name != "" {
			if value.resolution.Extension == tspath.ExtensionDts {
				early.packagesMap[value.resolution.PackageId.Name] = true
			} else if _, ok := early.packagesMap[value.resolution.PackageId.Name]; !ok {
				early.packagesMap[value.resolution.PackageId.Name] = false
			}
		}
""")
    f["compiler/filesparser.go"].sub("		resolvedModules:                      resolvedModules,\n",
                                     "		resolvedModules:                      resolvedModules,\n		builtPackagesMap:                     func() map[string]bool { if !early.unusual { return early.packagesMap }; return nil }(),\n")
    f["compiler/program.go"].body("Program.GetPackagesMap", """\tif p.builtPackagesMap != nil {
\t\treturn p.builtPackagesMap
\t}
\tp.packagesMapOnce.Do(func() {
\t\tp.packagesMap = make(map[string]bool)
\t\tfor _, resolvedModulesInFile := range p.resolvedModules {
\t\t\tfor _, mod := range resolvedModulesInFile {
\t\t\t\tif mod.PackageId.Name != "" {
\t\t\t\t\tp.packagesMap[mod.PackageId.Name] = p.packagesMap[mod.PackageId.Name] || mod.Extension == tspath.ExtensionDts
\t\t\t\t}
\t\t\t}
\t\t}
\t})
\treturn p.packagesMap""")

    # Direct walk for forEachYieldExpression with binder-collected exits fast path.
    f["checker/utilities.go"].body("forEachYieldExpression", """	if exits, ok := ast.ExitsForBody(body); ok {
		for _, exit := range exits {
			if exit.Kind == ast.KindYieldExpression && visitor(exit) {
				return true
			}
		}
		return false
	}
	var traverse func(*ast.Node) bool
	traverse = func(node *ast.Node) bool {
		if node == nil {
			return false
		}
		switch node.Kind {
		case ast.KindYieldExpression:
			if visitor(node) {
				return true
			}
			return traverse(node.Expression())
		case ast.KindEnumDeclaration, ast.KindInterfaceDeclaration, ast.KindModuleDeclaration, ast.KindTypeAliasDeclaration,
			ast.KindIdentifier, ast.KindNumericLiteral, ast.KindStringLiteral, ast.KindBigIntLiteral,
			ast.KindNoSubstitutionTemplateLiteral, ast.KindRegularExpressionLiteral, ast.KindTrueKeyword,
			ast.KindFalseKeyword, ast.KindNullKeyword, ast.KindThisKeyword, ast.KindSuperKeyword,
			ast.KindEmptyStatement, ast.KindBreakStatement, ast.KindContinueStatement, ast.KindDebuggerStatement:
			return false
		case ast.KindBlock:
			for _, stmt := range node.Statements() {
				if traverse(stmt) {
					return true
				}
			}
			return false
		case ast.KindExpressionStatement:
			return traverse(node.AsExpressionStatement().Expression)
		case ast.KindReturnStatement:
			return traverse(node.AsReturnStatement().Expression)
		case ast.KindParenthesizedExpression:
			return traverse(node.AsParenthesizedExpression().Expression)
		case ast.KindAwaitExpression:
			return traverse(node.AsAwaitExpression().Expression)
		case ast.KindBinaryExpression:
			b := node.AsBinaryExpression()
			return traverse(b.Left) || traverse(b.Right)
		case ast.KindPropertyAccessExpression:
			return traverse(node.AsPropertyAccessExpression().Expression)
		case ast.KindElementAccessExpression:
			e := node.AsElementAccessExpression()
			return traverse(e.Expression) || traverse(e.ArgumentExpression)
		case ast.KindCallExpression:
			c := node.AsCallExpression()
			if traverse(c.Expression) {
				return true
			}
			if c.Arguments != nil {
				for _, arg := range c.Arguments.Nodes {
					if traverse(arg) {
						return true
					}
				}
			}
			return false
		case ast.KindVariableStatement:
			return traverse(node.AsVariableStatement().DeclarationList)
		case ast.KindVariableDeclarationList:
			if list := node.AsVariableDeclarationList().Declarations; list != nil {
				for _, decl := range list.Nodes {
					if traverse(decl) {
						return true
					}
				}
			}
			return false
		case ast.KindVariableDeclaration:
			d := node.AsVariableDeclaration()
			return traverse(d.Name()) || traverse(d.Initializer)
		case ast.KindIfStatement:
			s := node.AsIfStatement()
			return traverse(s.Expression) || traverse(s.ThenStatement) || traverse(s.ElseStatement)
		case ast.KindConditionalExpression:
			e := node.AsConditionalExpression()
			return traverse(e.Condition) || traverse(e.WhenTrue) || traverse(e.WhenFalse)
		case ast.KindObjectLiteralExpression:
			if list := node.AsObjectLiteralExpression().Properties; list != nil {
				for _, prop := range list.Nodes {
					if traverse(prop) {
						return true
					}
				}
			}
			return false
		case ast.KindPropertyAssignment:
			p := node.AsPropertyAssignment()
			return traverse(p.Name()) || traverse(p.Initializer)
		case ast.KindShorthandPropertyAssignment:
			return traverse(node.AsShorthandPropertyAssignment().ObjectAssignmentInitializer)
		case ast.KindSpreadAssignment:
			return traverse(node.AsSpreadAssignment().Expression)
		case ast.KindArrayLiteralExpression:
			if list := node.AsArrayLiteralExpression().Elements; list != nil {
				for _, el := range list.Nodes {
					if traverse(el) {
						return true
					}
				}
			}
			return false
		case ast.KindPrefixUnaryExpression:
			return traverse(node.AsPrefixUnaryExpression().Operand)
		case ast.KindPostfixUnaryExpression:
			return traverse(node.AsPostfixUnaryExpression().Operand)
		case ast.KindAsExpression:
			return traverse(node.AsAsExpression().Expression)
		case ast.KindSatisfiesExpression:
			return traverse(node.AsSatisfiesExpression().Expression)
		case ast.KindNonNullExpression:
			return traverse(node.AsNonNullExpression().Expression)
		case ast.KindForStatement:
			s := node.AsForStatement()
			return traverse(s.Initializer) || traverse(s.Condition) || traverse(s.Incrementor) || traverse(s.Statement)
		case ast.KindForOfStatement, ast.KindForInStatement:
			s := node.AsForInOrOfStatement()
			return traverse(s.Initializer) || traverse(s.Expression) || traverse(s.Statement)
		case ast.KindWhileStatement:
			s := node.AsWhileStatement()
			return traverse(s.Expression) || traverse(s.Statement)
		case ast.KindDoStatement:
			s := node.AsDoStatement()
			return traverse(s.Statement) || traverse(s.Expression)
		case ast.KindTryStatement:
			s := node.AsTryStatement()
			return traverse(s.TryBlock) || traverse(s.CatchClause) || traverse(s.FinallyBlock)
		case ast.KindCatchClause:
			s := node.AsCatchClause()
			return traverse(s.VariableDeclaration) || traverse(s.Block)
		case ast.KindSwitchStatement:
			s := node.AsSwitchStatement()
			return traverse(s.Expression) || traverse(s.CaseBlock)
		case ast.KindCaseBlock:
			if list := node.AsCaseBlock().Clauses; list != nil {
				for _, cl := range list.Nodes {
					if traverse(cl) {
						return true
					}
				}
			}
			return false
		case ast.KindCaseClause:
			if traverse(node.Expression()) {
				return true
			}
			for _, st := range node.Statements() {
				if traverse(st) {
					return true
				}
			}
			return false
		case ast.KindDefaultClause:
			for _, st := range node.Statements() {
				if traverse(st) {
					return true
				}
			}
			return false
		case ast.KindTemplateExpression:
			e := node.AsTemplateExpression()
			if e.TemplateSpans != nil {
				for _, sp := range e.TemplateSpans.Nodes {
					if traverse(sp.AsTemplateSpan().Expression) {
						return true
					}
				}
			}
			return false
		case ast.KindSpreadElement:
			return traverse(node.AsSpreadElement().Expression)
		case ast.KindTaggedTemplateExpression:
			e := node.AsTaggedTemplateExpression()
			return traverse(e.Tag) || traverse(e.Template)
		case ast.KindNewExpression:
			e := node.AsNewExpression()
			if traverse(e.Expression) {
				return true
			}
			if e.Arguments != nil {
				for _, arg := range e.Arguments.Nodes {
					if traverse(arg) {
						return true
					}
				}
			}
			return false
		default:
			if ast.IsFunctionLike(node) {
				if node.Name() != nil && ast.IsComputedPropertyName(node.Name()) {
					return traverse(node.Name().Expression())
				}
			} else if !ast.IsPartOfTypeNode(node) {
				return node.ForEachChild(traverse)
			}
		}
		return false
	}
	return traverse(body)""")
    # Hash name once in NameResolver.Resolve, split frameless scopeCache fast-path from resolveSlow, and bypass r.Lookup Func dispatch.
    nr = f["binder/nameresolver.go"]
    nr.sub('	"github.com/microsoft/TypeScript/tsc/internal/diagnostics"\n',
           '	"github.com/microsoft/TypeScript/tsc/internal/diagnostics"\n	"github.com/microsoft/TypeScript/tsc/internal/goosert/textscan"\n	"github.com/microsoft/TypeScript/tsc/internal/goosert/words"\n')
    nr.sub("	Lookup                           func(symbols ast.SymbolTable, name string, meaning ast.SymbolFlags) *ast.Symbol\n",
           "	Lookup                           func(symbols ast.SymbolTable, name string, meaning ast.SymbolFlags) *ast.Symbol\n"
           "	CheckSymbol                      func(symbol *ast.Symbol, meaning ast.SymbolFlags) *ast.Symbol\n"
           "	scopeCache                       []nameScopeMemo\n"
           "	pendingLoc                       *ast.Node\n"
           "	pendingLast                      *ast.Node\n"
           "	pendingSlot                      *nameScopeMemo\n"
           "	pendingScope                     *ast.Node\n"
           "	pendingNotFound                  *diagnostics.Message\n"
           "	pendingHash                      uint32\n")
    nr.sub("""func (r *NameResolver) Resolve(location *ast.Node, name string, meaning ast.SymbolFlags, nameNotFoundMessage *diagnostics.Message, isUse bool, excludeGlobals bool) *ast.Symbol {
	var result *ast.Symbol
	var lastLocation *ast.Node
	var lastSelfReferenceLocation *ast.Node
	var propertyWithInvalidInitializer *ast.Node
	var associatedDeclarationForContainingInitializerOrBindingName *ast.Node
	var withinDeferredContext bool
	var grandparent *ast.Node
	originalLocation := location // needed for did-you-mean error reporting, which gathers candidates starting from the original location
	nameIsConst := name == "const"
""", """func (r *NameResolver) Resolve(location *ast.Node, name string, meaning ast.SymbolFlags, nameNotFoundMessage *diagnostics.Message, isUse bool, excludeGlobals bool) *ast.Symbol {
	nameHash := ast.HashKey(name)
	var cacheSlot *nameScopeMemo
	var cacheScope *ast.Node
	var startLoc *ast.Node = location
	var startLast *ast.Node
	if r.CheckSymbol != nil && !excludeGlobals && location != nil && (len(name) != 5 || name[0] != 'c' || name != "const") {
		cur := location
		var prev *ast.Node
		isTypeOnly := meaning&ast.SymbolFlagsValue == 0
		for cur != nil {
			k := cur.Kind
			if trivialNameParent[k] {
				prev = cur
				cur = cur.Parent
				continue
			}
			if k == ast.KindBlock || k == ast.KindForStatement || k == ast.KindForInStatement || k == ast.KindForOfStatement || k == ast.KindCatchClause {
				if res := r.checkBlockLocalSlow(cur, k, name, nameHash, meaning); res != nil {
					if res == blockLocalStopSentinel {
						break
					}
					return r.finishBlockLocalSlow(location, res, meaning, prev, nameNotFoundMessage, isUse)
				}
				prev = cur
				cur = cur.Parent
				continue
			}
			if prev != nil && canSkipNameParentSlow(cur, prev, isTypeOnly) {
				prev = cur
				cur = cur.Parent
				continue
			}
			break
		}
		if cur != nil && prev != nil {
			k := cur.Kind
			if k == ast.KindBlock || k == ast.KindSourceFile || k == ast.KindModuleBlock || canCacheNameScopeSlow(cur, prev, isTypeOnly) {
				if r.scopeCache == nil {
					r.initScopeCacheSlow()
				}
				slot := &r.scopeCache[(words.Of(cur)*0x9e3779b1^nameHash^uint32(meaning))&4095]
				if slot.scope == cur && slot.meaning == meaning && slot.nameHash == nameHash && textscan.Equal(slot.name, name) {
					res := slot.result
					if (!isUse || !slot.canRef || r.SymbolReferenced == nil) && (nameNotFoundMessage == nil || r.OnSuccessfullyResolvedSymbol == nil) {
						return res
					}
					return r.finishCacheHitSlow(location, slot, meaning, nameNotFoundMessage, isUse)
				}
				cacheSlot = slot
				cacheScope = cur
				startLoc = cur
				startLast = prev
			}
		}
	}
	r.pendingLoc = startLoc
	r.pendingLast = startLast
	r.pendingSlot = cacheSlot
	r.pendingScope = cacheScope
	r.pendingNotFound = nameNotFoundMessage
	r.pendingHash = nameHash
	var f uint32
	if isUse {
		f |= 1
	}
	if excludeGlobals {
		f |= 2
	}
	return r.resolveSlow(location, name, meaning, f)
}

var blockLocalStopSentinel = &ast.Symbol{}

func (r *NameResolver) checkBlockLocalSlow(cur *ast.Node, k ast.Kind, name string, nameHash uint32, meaning ast.SymbolFlags) *ast.Symbol {
	if k == ast.KindBlock && (cur.Parent == nil || (ast.IsFunctionLike(cur.Parent) && !(cur.Parent.Kind == ast.KindArrowFunction && cur == cur.Parent.AsArrowFunction().Body))) {
		return blockLocalStopSentinel
	}
	if locals := cur.Locals(); locals != nil {
		if sym := locals.GetHash(name, nameHash); sym != nil && meaning&ast.SymbolFlagsAll != 0 {
			if res := r.CheckSymbol(sym, meaning); res != nil {
				return res
			}
		}
	}
	return nil
}

func (r *NameResolver) finishBlockLocalSlow(location *ast.Node, res *ast.Symbol, meaning ast.SymbolFlags, prev *ast.Node, nameNotFoundMessage *diagnostics.Message, isUse bool) *ast.Symbol {
	r.pendingNotFound = nameNotFoundMessage
	var f uint32 = 4
	if isUse {
		f |= 1
	}
	return r.finishResolved(location, res, meaning, prev, f)
}

func (r *NameResolver) finishCacheHitSlow(location *ast.Node, slot *nameScopeMemo, meaning ast.SymbolFlags, nameNotFoundMessage *diagnostics.Message, isUse bool) *ast.Symbol {
	r.pendingNotFound = nameNotFoundMessage
	var f uint32
	if isUse {
		f |= 1
	}
	if slot.deferred {
		f |= 2
	}
	if slot.canRef {
		f |= 4
	}
	return r.finishResolved(location, slot.result, meaning, slot.lastLocation, f)
}

func canSkipNameParentSlow(cur, prev *ast.Node, isTypeOnly bool) bool {
	switch cur.Kind {
	case ast.KindParameter:
		return prev == cur.AsParameterDeclaration().Type
	case ast.KindTypeParameter:
		tp := cur.AsTypeParameterDeclaration()
		return prev == tp.Constraint || prev == tp.DefaultType
	case ast.KindExpressionWithTypeArguments:
		return prev != cur.AsExpressionWithTypeArguments().Expression
	case ast.KindAsExpression, ast.KindTypeAssertionExpression:
		return true
	case ast.KindConditionalType:
		return prev != cur.AsConditionalTypeNode().TrueType
	case ast.KindMethodSignature, ast.KindCallSignature, ast.KindConstructSignature, ast.KindFunctionType, ast.KindConstructorType:
		return isTypeOnly && cur.Locals() == nil && (prev == cur.Type() || prev.Kind == ast.KindParameter)
	}
	return false
}

func canCacheNameScopeSlow(cur, prev *ast.Node, isTypeOnly bool) bool {
	switch cur.Kind {
	case ast.KindArrowFunction:
		return prev == cur.AsArrowFunction().Body
	case ast.KindFunctionDeclaration, ast.KindMethodDeclaration:
		return isTypeOnly && (prev == cur.Type() || prev.Kind == ast.KindParameter)
	case ast.KindTypeAliasDeclaration:
		return prev == cur.AsTypeAliasDeclaration().Type
	case ast.KindInterfaceDeclaration:
		return prev != cur.Name() && prev.Kind != ast.KindTypeParameter && prev.Kind != ast.KindHeritageClause && !ast.IsStatic(prev)
	case ast.KindMethodSignature, ast.KindCallSignature, ast.KindConstructSignature, ast.KindFunctionType, ast.KindConstructorType:
		return prev == cur.Type() || prev.Kind == ast.KindParameter
	case ast.KindMappedType:
		return prev == cur.AsMappedTypeNode().Type
	case ast.KindConditionalType:
		return prev == cur.AsConditionalTypeNode().TrueType
	}
	return false
}

func (r *NameResolver) initScopeCacheSlow() {
	r.scopeCache = make([]nameScopeMemo, 4096)
}

func (r *NameResolver) finishResolved(location *ast.Node, res *ast.Symbol, meaning ast.SymbolFlags, lastLocation *ast.Node, flags uint32) *ast.Symbol {
	nameNotFoundMessage := r.pendingNotFound
	if flags&1 != 0 && flags&4 != 0 && r.SymbolReferenced != nil {
		r.SymbolReferenced(res, meaning)
	}
	if nameNotFoundMessage != nil && r.OnSuccessfullyResolvedSymbol != nil {
		r.OnSuccessfullyResolvedSymbol(location, res, meaning, lastLocation, nil, flags&2 != 0)
	}
	return res
}

func (r *NameResolver) resolveSlow(originalLocation *ast.Node, name string, meaning ast.SymbolFlags, flags uint32) *ast.Symbol {
	location := r.pendingLoc
	lastLocation := r.pendingLast
	nameHash := r.pendingHash
	nameNotFoundMessage := r.pendingNotFound
	cacheSlot := r.pendingSlot
	cacheScope := r.pendingScope
	isUse := flags&1 != 0
	excludeGlobals := flags&2 != 0
	initialDeferred := flags&4 != 0
	var result *ast.Symbol
	var lastSelfReferenceLocation *ast.Node
	var propertyWithInvalidInitializer *ast.Node
	var associatedDeclarationForContainingInitializerOrBindingName *ast.Node
	var withinDeferredContext bool
	var grandparent *ast.Node
	hadError := false
	nameIsConst := name == "const"
""")
    nr.sub("r.OnSuccessfullyResolvedSymbol(originalLocation, result, meaning, lastLocation, associatedDeclarationForContainingInitializerOrBindingName, withinDeferredContext)",
           "r.OnSuccessfullyResolvedSymbol(originalLocation, result, meaning, lastLocation, associatedDeclarationForContainingInitializerOrBindingName, withinDeferredContext || initialDeferred)")
    nr.sub("r.error(originalLocation, diagnostics.Cannot_access_0_from_another_file_without_qualification_when_1_is_enabled_Use_2_instead,",
           "hadError = true\n\t\t\t\t\tr.error(originalLocation, diagnostics.Cannot_access_0_from_another_file_without_qualification_when_1_is_enabled_Use_2_instead,")
    nr.sub("""	if nameNotFoundMessage != nil {
		if propertyWithInvalidInitializer != nil && r.OnPropertyWithInvalidInitializer != nil && r.OnPropertyWithInvalidInitializer(originalLocation, name, propertyWithInvalidInitializer, result) {
			return nil
		}""", """	if cacheSlot != nil && result != nil && !hadError && propertyWithInvalidInitializer == nil && associatedDeclarationForContainingInitializerOrBindingName == nil {
		*cacheSlot = nameScopeMemo{
			scope:        cacheScope,
			name:         name,
			nameHash:     nameHash,
			meaning:      meaning,
			result:       result,
			lastLocation: lastLocation,
			deferred:     withinDeferredContext,
			canRef:       lastSelfReferenceLocation == nil || result != lastSelfReferenceLocation.Symbol(),
		}
	}
	if nameNotFoundMessage != nil {
		if propertyWithInvalidInitializer != nil && r.OnPropertyWithInvalidInitializer != nil && r.OnPropertyWithInvalidInitializer(originalLocation, name, propertyWithInvalidInitializer, result) {
			return nil
		}""")
    nr.sub("loop:\n\tfor location != nil {\n", """loop:
	for location != nil {
		for location != nil && trivialNameParent[location.Kind] {
			lastLocation = location
			location = location.Parent
		}
		if location == nil {
			break
		}
""")
    nr.sub("""				moduleExport := moduleExports.Get(name)
				if moduleExport != nil && moduleExport.Flags() == ast.SymbolFlagsAlias && (ast.GetDeclarationOfKind(moduleExport, ast.KindExportSpecifier) != nil || ast.GetDeclarationOfKind(moduleExport, ast.KindNamespaceExport) != nil) {
					break
				}
			}
			if name != ast.InternalSymbolNameDefault {
				if result = r.lookup(moduleExports, name, meaning&ast.SymbolFlagsModuleMember); result != nil {""", """				if r.CheckSymbol != nil {
					moduleExport := moduleExports.GetHash(name, nameHash)
					if moduleExport == nil {
						break
					}
					if moduleExport.Flags() == ast.SymbolFlagsAlias && (ast.GetDeclarationOfKind(moduleExport, ast.KindExportSpecifier) != nil || ast.GetDeclarationOfKind(moduleExport, ast.KindNamespaceExport) != nil) {
						break
					}
					if name != ast.InternalSymbolNameDefault {
						if result = r.checkFoundSymbol(moduleExport, moduleExports, name, meaning&ast.SymbolFlagsModuleMember); result != nil {
							if ast.IsSourceFile(location) && location.AsSourceFile().CommonJSModuleIndicator != nil && result.Flags()&ast.SymbolFlagsType == 0 {
								result = nil
							} else {
								break loop
							}
						}
					}
					break
				}
				moduleExport := moduleExports.GetHash(name, nameHash)
				if moduleExport != nil && moduleExport.Flags() == ast.SymbolFlagsAlias && (ast.GetDeclarationOfKind(moduleExport, ast.KindExportSpecifier) != nil || ast.GetDeclarationOfKind(moduleExport, ast.KindNamespaceExport) != nil) {
					break
				}
			}
			if name != ast.InternalSymbolNameDefault {
				if result = r.lookupHash(moduleExports, name, nameHash, meaning&ast.SymbolFlagsModuleMember); result != nil {""")
    nr.sub("r.lookup(locals, name, meaning)", "r.lookupHash(locals, name, nameHash, meaning)")
    nr.sub("r.lookup(enumSymbol.Exports(), name, meaning&ast.SymbolFlagsEnumMember)", "r.lookupHash(enumSymbol.Exports(), name, nameHash, meaning&ast.SymbolFlagsEnumMember)")
    nr.sub("r.lookup(ctor.Locals(), name, meaning&ast.SymbolFlagsValue)", "r.lookupHash(ctor.Locals(), name, nameHash, meaning&ast.SymbolFlagsValue)")
    nr.sub("r.lookup(r.getSymbolOfDeclaration(location).Members(), name, meaning&ast.SymbolFlagsType)", "r.lookupHash(r.getSymbolOfDeclaration(location).Members(), name, nameHash, meaning&ast.SymbolFlagsType)")
    nr.sub("r.lookup(r.getSymbolOfDeclaration(container).Members(), name, meaning&ast.SymbolFlagsType)", "r.lookupHash(r.getSymbolOfDeclaration(container).Members(), name, nameHash, meaning&ast.SymbolFlagsType)")
    nr.sub("r.lookup(r.getSymbolOfDeclaration(grandparent).Members(), name, meaning&ast.SymbolFlagsType)", "r.lookupHash(r.getSymbolOfDeclaration(grandparent).Members(), name, nameHash, meaning&ast.SymbolFlagsType)")
    nr.sub("r.lookup(r.Globals, name, meaning|ast.SymbolFlagsGlobalLookup)", "r.lookupHash(r.Globals, name, nameHash, meaning|ast.SymbolFlagsGlobalLookup)")
    nr.sub("moduleExports.Get(ast.InternalSymbolNameDefault)", "moduleExports.GetHash(ast.InternalSymbolNameDefault, defaultSymbolHash)")
    nr.text += """
var defaultSymbolHash = ast.HashKey(ast.InternalSymbolNameDefault)

type nameScopeMemo struct {
	scope        *ast.Node
	name         string
	nameHash     uint32
	meaning      ast.SymbolFlags
	result       *ast.Symbol
	lastLocation *ast.Node
	deferred     bool
	canRef       bool
}

func (r *NameResolver) ResetScopeCache() {
	r.scopeCache = nil
}

var trivialNameParent = [512]bool{
	ast.KindIdentifier:                  true,
	ast.KindPropertyAccessExpression:    true,
	ast.KindElementAccessExpression:     true,
	ast.KindCallExpression:              true,
	ast.KindNewExpression:               true,
	ast.KindBinaryExpression:            true,
	ast.KindParenthesizedExpression:     true,
	ast.KindExpressionStatement:         true,
	ast.KindReturnStatement:             true,
	ast.KindIfStatement:                 true,
	ast.KindVariableDeclaration:         true,
	ast.KindVariableDeclarationList:     true,
	ast.KindVariableStatement:           true,
	ast.KindObjectLiteralExpression:     true,
	ast.KindArrayLiteralExpression:      true,
	ast.KindPropertyAssignment:          true,
	ast.KindShorthandPropertyAssignment: true,
	ast.KindSpreadAssignment:            true,
	ast.KindSpreadElement:               true,
	ast.KindConditionalExpression:       true,
	ast.KindPrefixUnaryExpression:       true,
	ast.KindPostfixUnaryExpression:      true,
	ast.KindTemplateExpression:          true,
	ast.KindTemplateSpan:                true,
	ast.KindTaggedTemplateExpression:    true,
	ast.KindAwaitExpression:             true,
	ast.KindYieldExpression:             true,
	ast.KindNonNullExpression:           true,
	ast.KindSatisfiesExpression:         true,
	ast.KindJsxAttribute:                true,
	ast.KindJsxAttributes:               true,
	ast.KindJsxExpression:               true,
	ast.KindJsxOpeningElement:           true,
	ast.KindJsxSelfClosingElement:       true,
	ast.KindJsxElement:                  true,
	ast.KindJsxFragment:                 true,
	ast.KindTypeReference:               true,
	ast.KindQualifiedName:               true,
	ast.KindUnionType:                   true,
	ast.KindIntersectionType:            true,
	ast.KindArrayType:                   true,
	ast.KindTupleType:                   true,
	ast.KindTypeLiteral:                 true,
	ast.KindPropertySignature:           true,
	ast.KindParenthesizedType:           true,
	ast.KindIndexedAccessType:           true,
	ast.KindOptionalType:                true,
	ast.KindRestType:                    true,
	ast.KindNamedTupleMember:            true,
	ast.KindTypeOperator:                true,
	ast.KindThrowStatement:              true,
	ast.KindSwitchStatement:             true,
	ast.KindCaseClause:                  true,
	ast.KindDefaultClause:               true,
	ast.KindTryStatement:                true,
	ast.KindWhileStatement:              true,
	ast.KindDoStatement:                 true,
	ast.KindLabeledStatement:            true,
	ast.KindImportClause:                true,
	ast.KindNamedImports:                true,
	ast.KindImportSpecifier:             true,
	ast.KindNamespaceImport:             true,
	ast.KindImportDeclaration:           true,
	ast.KindExportDeclaration:           true,
	ast.KindNamedExports:                true,
	ast.KindExportAssignment:            true,
	ast.KindHeritageClause:              true,
	ast.KindTypeOfExpression:            true,
	ast.KindVoidExpression:              true,
	ast.KindDeleteExpression:            true,
	ast.KindTypePredicate:               true,
	ast.KindLiteralType:                 true,
	ast.KindTemplateLiteralType:         true,
	ast.KindTemplateLiteralTypeSpan:     true,
	ast.KindImportType:                  true,
}

func (r *NameResolver) checkFoundSymbol(symbol *ast.Symbol, symbols ast.SymbolTable, name string, meaning ast.SymbolFlags) *ast.Symbol {
	if r.CheckSymbol != nil {
		if meaning&ast.SymbolFlagsAll == 0 {
			return nil
		}
		return r.CheckSymbol(symbol, meaning)
	}
	return r.lookup(symbols, name, meaning)
}

func (r *NameResolver) lookupHash(symbols ast.SymbolTable, name string, hash uint32, meaning ast.SymbolFlags) *ast.Symbol {
	if r.CheckSymbol != nil {
		if meaning&ast.SymbolFlagsAll == 0 {
			return nil
		}
		symbol := symbols.GetHash(name, hash)
		if symbol == nil {
			return nil
		}
		return r.CheckSymbol(symbol, meaning)
	}
	return r.lookup(symbols, name, meaning)
}
"""
    checker.sub("		Lookup:                           c.getSymbol,\n",
                "		Lookup:                           c.getSymbol,\n"
                "		CheckSymbol:                      c.checkResolvedSymbol,\n")
    checker.text += """
func (c *Checker) checkResolvedSymbol(symbol *ast.Symbol, meaning ast.SymbolFlags) *ast.Symbol {
	symbol = c.getMergedSymbol(symbol)
	if symbol != nil {
		if symbol.Flags()&meaning != 0 {
			return symbol
		}
		if symbol.Flags()&ast.SymbolFlagsAlias != 0 {
			targetFlags := c.getSymbolFlags(symbol)
			if targetFlags&meaning != 0 {
				return symbol
			}
		}
	}
	return nil
}
"""
    checker.text += """
func (c *Checker) someCouldContainTypeVariables(types []*Type) bool {
	for _, t := range types {
		if c.couldContainTypeVariablesWorker(t) {
			return true
		}
	}
	return false
}
"""
    f["core/arena.go"].body("nextArenaSize", '''
	// Upstream also limits a chunk to 512 bytes; the size of T is not available here.
	return min(max(size, 1)*2, 32)
''')

    strings = f["stringutil/util.go"]
    strings.regex(r"^var matchSlashSomething = .*\n\n", "")
    strings.drop("matchSlashReplacer")
    strings.sub("	return matchSlashSomething.ReplaceAllStringFunc(inner, matchSlashReplacer)\n", '''	if strings.IndexByte(inner, '\\\\') < 0 {
		return inner
	}
	out := make([]byte, 0, len(inner))
	for i := 0; i < len(inner); i++ {
		if inner[i] == '\\\\' && i+1 < len(inner) && inner[i+1] != '\\n' {
			// Copy the first byte of the character. A backslash cannot be one of its other bytes.
			i++
		}
		out = append(out, inner[i])
	}
	return string(out)
''')
    f["tspath/path.go"].sub("return unsafe.String(&b[0], len(b))", "return string(b)")

    collections = f["collections/ordered_map.go"]
    collections.drop("OrderedMap.MarshalJSONTo", "OrderedMap.UnmarshalJSONFrom", "resolveKeyName")
    collections.regex(r"^var _ json\..*\n\n", "", 2)

    messages = f["diagnostics/diagnostics.go"]
    messages.drop("localizedMessagesCache", "getLocalizedMessages", "placeholderRegexp")
    messages.sub('''	text := message.text
	if localized, ok := getLocalizedMessages(language.Tag(locale))[message.key]; ok {
		text = localized
	}

	return Format(text, args)
''', "	return Format(message.text, args)\n")
    messages.sub('''	return placeholderRegexp.ReplaceAllStringFunc(text, func(match string) string {
		index, err := strconv.ParseInt(match[1:len(match)-1], 10, 0)
		if err != nil || int(index) >= len(args) {
			panic("Invalid formatting placeholder")
		}
		return args[int(index)]
	})
''', '''	// Replace each {digits}.
	out := make([]byte, 0, len(text)+32)
	copied := 0
	for i := 0; i < len(text); i++ {
		if text[i] != '{' {
			continue
		}
		end := i + 1
		for end < len(text) && '0' <= text[end] && text[end] <= '9' {
			end++
		}
		if end == i+1 || end == len(text) || text[end] != '}' {
			continue
		}
		index, err := strconv.Atoi(text[i+1 : end])
		if err != nil || index >= len(args) {
			panic("Invalid formatting placeholder")
		}
		out = append(out, text[copied:i]...)
		out = append(out, args[index]...)
		copied = end + 1
		i = end
	}
	return string(append(out, text[copied:]...))
''')
    messages.sub('''			result[i] = fmt.Sprintf("%v", arg)
''', '''			result[i] = fmt.Sprint(arg)
''')
    # Relations and inference look up every property of one type in another, so a symbol keeps the hash of its name, and
    # these lookups find what getPropertyOfType finds without repeating its general steps for each property.
    symbols.sub("	name       string\n", "	hash       uint32 // of the name, or 0 if not computed yet\n	name       string\n")
    symbols.sub("s.name = value", "s.name, s.hash = value, 0")
    symbols.sub("	s.name = other.name\n", "	s.name, s.hash = other.name, other.hash\n")
    symbols.text += '''
// GetNamesake returns the symbol of the map with the same name without reloading entries[i].
func (m *SymbolMap) GetNamesake(symbol *Symbol) *Symbol {
	if m == nil {
		return nil
	}
	hash := symbol.hash
	if hash == 0 {
		hash = hashKey(symbol.name)
		symbol.hash = hash
	}
	if m.seen>>(hash>>26)&1 == 0 {
		return nil
	}
	return m.getNamesakeHash(symbol.name, hash, words.Of(symbol))
}

func (m *SymbolMap) getNamesakeHash(key string, hash uint32, symWord uint32) *Symbol {
	if len(m.index) != 0 {
		mask := uint32(len(m.index) - 1)
		for slot := hash & mask; ; slot = (slot + 1) & mask {
			p := uint32(m.index[slot])
			if p == 0 {
				return nil
			}
			if (p^hash)&^mask == 0 {
				i := int(p&mask - 1)
				e := m.entries[i]
				w := uint32(e)
				if w == symWord {
					s := words.At[Symbol](w)
					if s.flags == SymbolFlagsNameProxy {
						return s.data.parent
					}
					return s
				}
				if uint32(e>>32) == hash {
					s := words.At[Symbol](w)
					if textscan.Equal(s.name, key) {
						if s.flags == SymbolFlagsNameProxy {
							return s.data.parent
						}
						return s
					}
				}
			}
		}
	}
	for _, e := range m.entries {
		if uint32(e>>32) == hash {
			w := uint32(e)
			if w == symWord {
				s := words.At[Symbol](w)
				if s.flags == SymbolFlagsNameProxy {
					return s.data.parent
				}
				return s
			}
			s := words.At[Symbol](w)
			if textscan.Equal(s.name, key) {
				if s.flags == SymbolFlagsNameProxy {
					return s.data.parent
				}
				return s
			}
		}
	}
	return nil
}

func (m *SymbolMap) FindNamesake(symbol *Symbol) int {
	hash := symbol.hash
	if hash == 0 {
		hash = hashKey(symbol.name)
		symbol.hash = hash
	}
	if m.seen>>(hash>>26)&1 == 0 {
		return -1
	}
	return m.findNamesakeHash(symbol.name, hash, words.Of(symbol))
}

// FindNamesakeAt checks hint first without mutating the shared SymbolMap (zero heap escape, zero MESI false sharing).
func (m *SymbolMap) FindNamesakeAt(symbol *Symbol, hint int) int {
	hash := symbol.hash
	if hash == 0 {
		hash = hashKey(symbol.name)
		symbol.hash = hash
	}
	if m.seen>>(hash>>26)&1 == 0 {
		return -1
	}
	symWord := words.Of(symbol)
	if hint < len(m.entries) {
		if e := m.entries[hint]; uint32(e>>32) == hash && (uint32(e) == symWord || textscan.Equal(words.At[Symbol](uint32(e)).name, symbol.name)) {
			return hint
		}
	}
	return m.findNamesakeHash(symbol.name, hash, symWord)
}

func (m *SymbolMap) findNamesakeHash(key string, hash uint32, symWord uint32) int {
	if len(m.index) != 0 {
		mask := uint32(len(m.index) - 1)
		for slot := hash & mask; ; slot = (slot + 1) & mask {
			p := uint32(m.index[slot])
			if p == 0 {
				return -1
			}
			if (p^hash)&^mask == 0 {
				i := int(p&mask - 1)
				e := m.entries[i]
				w := uint32(e)
				if w == symWord || uint32(e>>32) == hash && textscan.Equal(words.At[Symbol](w).name, key) {
					return i
				}
			}
		}
	}
	for i, e := range m.entries {
		if uint32(e>>32) == hash {
			w := uint32(e)
			if w == symWord || textscan.Equal(words.At[Symbol](w).name, key) {
				return i
			}
		}
	}
	return -1
}
'''
    f["checker/types.go"].body("StructuredType.getMember", """	if m := t.members; m != nil {
		if i := m.Find(name); i >= 0 {
			return m.SymbolAt(i)
		}
		return nil
	}
	if lazy := t.getLazyState(); lazy != nil {
		if i := lazy.layout.members.Find(name); i >= 0 {
			return t.getPropertyAt(i)
		}
	}
	return nil""")
    f["checker/types.go"].text += '''
func (t *StructuredType) getMemberHashed(name string, hash uint32) *ast.Symbol {
	if m := t.members; m != nil {
		return m.GetHashed(name, hash)
	}
	if lazy := t.getLazyState(); lazy != nil {
		if i := lazy.layout.members.FindHashed(name, hash); i >= 0 {
			return t.getPropertyAt(i)
		}
	}
	return nil
}

func (t *StructuredType) getNamesake(prop *ast.Symbol) *ast.Symbol {
	if m := t.members; m != nil {
		return m.GetNamesake(prop)
	}
	if lazy := t.getLazyState(); lazy != nil {
		if i := lazy.layout.members.FindNamesake(prop); i >= 0 {
			return t.getPropertyAt(i)
		}
	}
	return nil
}
'''
    f["checker/checker.go"].text += '''
// getNamesakeOfType is getPropertyOfType with the name of a symbol.
func (c *Checker) getNamesakeOfType(t *Type, prop *ast.Symbol) *ast.Symbol {
	return c.getNamesakeOfApparentType(c.getReducedApparentType(t), prop)
}

// getNamesakeOfApparentType is getNamesakeOfType for a result of getReducedApparentType.
func (c *Checker) getNamesakeOfApparentType(t *Type, prop *ast.Symbol) *ast.Symbol {
	if t.flags&TypeFlagsObject != 0 {
		if t.objectFlags&ObjectFlagsMembersResolved == 0 ||
			t.symbol != nil && t.symbol.Flags()&ast.SymbolFlagsValueModule != 0 {
			return c.getPropertyOfApparentTypeHashed(t, prop.Name(), prop.Hash(), 0)
		}
		resolved := t.AsStructuredType()
		if symbol := resolved.getNamesake(prop); symbol != nil && c.symbolIsValue(symbol) {
			return symbol
		}
		return c.getNamesakeOfGlobalFallback(t, resolved, prop)
	}
	if t.flags&TypeFlagsUnionOrIntersection != 0 {
		data := t.AsUnionOrIntersectionType()
		var symbol *ast.Symbol
		if t.flags&TypeFlagsUnion != 0 {
			symbol = data.propertyCache.GetNamesake(prop)
		} else {
			symbol = data.propertyCacheWithoutFunctionPropertyAugment.GetNamesake(prop)
		}
		if symbol != nil && symbol.CheckFlags()&ast.CheckFlagsReadPartial == 0 {
			return symbol
		}
		return c.getPropertyOfApparentTypeHashed(t, prop.Name(), prop.Hash(), 0)
	}
	return nil
}

func (c *Checker) getNamesakeOfGlobalFallback(t *Type, resolved *StructuredType, prop *ast.Symbol) *ast.Symbol {
	var functionType *Type
	var fnFilter ast.NameFilter
	switch {
	case t == c.anyFunctionType:
		functionType = c.globalFunctionType
	case len(resolved.CallSignatures()) != 0:
		functionType = c.globalCallableFunctionType
		fnFilter = c.globalCallableFilter
		if fnFilter == 0 && functionType != nil {
			c.resolveStructuredTypeMembers(functionType)
			if m := namesOf(functionType); m != nil {
				fnFilter = m.Filter()
				c.globalCallableFilter = fnFilter
			}
		}
	case len(resolved.ConstructSignatures()) != 0:
		functionType = c.globalNewableFunctionType
		fnFilter = c.globalNewableFilter
		if fnFilter == 0 && functionType != nil {
			c.resolveStructuredTypeMembers(functionType)
			if m := namesOf(functionType); m != nil {
				fnFilter = m.Filter()
				c.globalNewableFilter = fnFilter
			}
		}
	}
	if functionType != nil && (fnFilter == 0 || fnFilter.MayHave(prop)) {
		if symbol := c.getNamesakeOfObjectType(functionType, prop); symbol != nil {
			return symbol
		}
	}
	objFilter := c.globalObjectFilter
	if objFilter == 0 {
		c.resolveStructuredTypeMembers(c.globalObjectType)
		if m := namesOf(c.globalObjectType); m != nil {
			objFilter = m.Filter()
			c.globalObjectFilter = objFilter
		}
	}
	if objFilter != 0 && !objFilter.MayHave(prop) {
		return nil
	}
	return c.getNamesakeOfObjectType(c.globalObjectType, prop)
}

func (c *Checker) getNamesakeOfObjectType(t *Type, prop *ast.Symbol) *ast.Symbol {
	if t.flags&TypeFlagsObject != 0 {
		if symbol := c.resolveStructuredTypeMembers(t).getNamesake(prop); symbol != nil && c.symbolIsValue(symbol) {
			return symbol
		}
	}
	return nil
}
'''
    f["checker/relater.go"].sub("sourceProp := c.getPropertyOfType(source, targetProp.Name())",
                                  "sourceProp := c.getNamesakeOfType(source, targetProp)")
    f["checker/relater.go"].sub("targetProp = c.getPropertyOfType(target, targetProp.Name())", "targetProp = c.getNamesakeOfType(target, targetProp)")
    f["checker/inference.go"].sub("""	properties := c.getPropertiesOfObjectType(target)
	for _, targetProp := range properties {
		sourceProp := c.getPropertyOfType(source, targetProp.Name())
""", """	properties := c.getPropertiesOfObjectType(target)
	if len(properties) == 0 {
		return
	}
	apparentSource := c.getReducedApparentType(source)
	var possible ast.NameFilter
	var srcNames *ast.SymbolMap
	var srcResolved *StructuredType
	useFast := false
	if apparentSource.flags&TypeFlagsObject != 0 && apparentSource.objectFlags&ObjectFlagsMembersResolved != 0 &&
		(apparentSource.symbol == nil || apparentSource.symbol.Flags()&ast.SymbolFlagsValueModule == 0) {
		srcResolved = apparentSource.AsStructuredType()
		srcNames = namesOf(apparentSource)
		possible = c.possibleNames(apparentSource)
		useFast = true
	}
	near := 0
	for _, targetProp := range properties {
		var sourceProp *ast.Symbol
		if useFast {
			if !possible.MayHave(targetProp) {
				sourceProp = nil
			} else if srcNames != nil {
				if si := srcNames.FindNamesakeAt(targetProp, near); si >= 0 {
					near = si + 1
					var s *ast.Symbol
					if srcResolved.members != nil {
						s = srcNames.SymbolAt(si)
					} else {
						s = srcResolved.getPropertyAt(si)
					}
					if c.symbolIsValue(s) {
						sourceProp = s
					} else {
						sourceProp = c.getNamesakeOfGlobalFallback(apparentSource, srcResolved, targetProp)
					}
				} else {
					sourceProp = c.getNamesakeOfGlobalFallback(apparentSource, srcResolved, targetProp)
				}
			} else {
				sourceProp = c.getNamesakeOfGlobalFallback(apparentSource, srcResolved, targetProp)
			}
		} else {
			sourceProp = c.getNamesakeOfApparentType(apparentSource, targetProp)
		}
""")
    # A reference walks back over every variable declared before it. Let it jump over the ones that have another name.
    f["ast/flow.go"].sub("	Antecedents *FlowList // Linked list of antecedents for FlowLabel\n",
                         "	Antecedents *FlowList // Linked list of antecedents for FlowLabel\n"
                         "	Skip        *FlowSkip // For the declaration of a variable with a name\n")
    f["ast/flow.go"].text += """
// FlowSkip lets a reference to another variable go from the declaration of one variable back to an earlier flow node.
// The distances grow as in a skip list, so that a long run of declarations takes few steps.
type FlowSkip struct {
	own   uint32   // the hash of the declared name
	depth int32    // how many such declarations directly precede each other here, with this one
	names uint64   // a filter of all names that are declared before reaching to
	more  []uint64 // a larger one instead if they are many
	to    *FlowNode
}

// longFlowSkip is the number of names from which on a FlowSkip has a larger filter.
const longFlowSkip = 32

// NoFlowName is the hash for a reference that no declaration of a variable matches.
const NoFlowName = 1

// FlowNameHash returns a number for a name that is not 0 or NoFlowName.
func FlowNameHash(name string) uint32 {
	hash := uint32(len(name))
	for i := 0; i < len(name); i++ {
		hash = (hash ^ uint32(name[i])) * 0x01000193
	}
	return (hash ^ hash>>15) | 1<<31
}

func NewFlowSkip(name string, before *FlowNode) *FlowSkip {
	own := FlowNameHash(name)
	s := &FlowSkip{own: own, depth: 1, names: 1 << (own & 63), to: before}
	p := before.Skip
	if p == nil {
		return s
	}
	s.depth = p.depth + 1
	q := p.to.Skip
	if q == nil {
		return s
	}
	var rest int32
	if q.to.Skip != nil {
		rest = q.to.Skip.depth
	}
	if p.depth-q.depth != q.depth-rest {
		return s
	}
	s.names |= p.names | q.names
	s.to = q.to
	if count := s.depth - rest; count >= longFlowSkip {
		size := uint32(1)
		for size*4 < uint32(count) {
			size *= 2
		}
		s.more = make([]uint64, size)
		hash := own
		for node := before; ; node = node.Antecedent {
			s.more[hash>>6&(size-1)] |= 1 << (hash & 63)
			if node == s.to {
				break
			}
			hash = node.Skip.own
		}
	}
	return s
}

// Before returns the flow node to go to from a declaration that does not declare the name with the given hash, or nil if
// it may declare that name.
func (s *FlowSkip) Before(hash uint32, flow *FlowNode) *FlowNode {
	if hash == NoFlowName {
		return s.to
	}
	names := s.names
	if len(s.more) != 0 {
		names = s.more[hash>>6&uint32(len(s.more)-1)]
	}
	if names&(1<<(hash&63)) == 0 {
		return s.to
	}
	if s.own != hash {
		return flow.Antecedent
	}
	return nil
}
"""
    f["binder/binder.go"].sub("func (b *Binder) bind(node *ast.Node) bool {\n	if node == nil {\n		return false\n	}\n", """func (b *Binder) bind(node *ast.Node) bool {
	if node == nil {
		return false
	}
	if node.Kind <= ast.KindLastToken {
		b.BindToken(node)
		return false
	}
	if b.currentFlow == nil && !b.inAssignmentPattern && len(b.file.Diagnostics()) == 0 && len(b.file.JSDiagnostics()) == 0 && (b.file.IsDeclarationFile || node.Flags&ast.NodeFlagsAmbient != 0 && !ast.IsInJSFile(node)) {
		switch node.Kind {
		case ast.KindLiteralType, ast.KindQualifiedName:
			return false
		case ast.KindTypeReference:
			if ta := node.AsTypeReferenceNode().TypeArguments; ta != nil {
				ast.BindTreeAll(ta.Nodes, b, 2)
			}
			return false
		case ast.KindUnionType:
			if ts := node.AsUnionTypeNode().Types; ts != nil {
				ast.BindTreeAll(ts.Nodes, b, 2)
			}
			return false
		case ast.KindIntersectionType:
			if ts := node.AsIntersectionTypeNode().Types; ts != nil {
				ast.BindTreeAll(ts.Nodes, b, 2)
			}
			return false
		case ast.KindArrayType:
			if t := node.AsArrayTypeNode().ElementType; t != nil && t.Kind > ast.KindLastToken {
				ast.BindAmbientType(t, b)
			}
			return false
		case ast.KindParenthesizedType:
			if t := node.AsParenthesizedTypeNode().Type; t != nil && t.Kind > ast.KindLastToken {
				ast.BindAmbientType(t, b)
			}
			return false
		case ast.KindOptionalType:
			if t := node.AsOptionalTypeNode().Type; t != nil && t.Kind > ast.KindLastToken {
				ast.BindAmbientType(t, b)
			}
			return false
		case ast.KindRestType:
			if t := node.AsRestTypeNode().Type; t != nil && t.Kind > ast.KindLastToken {
				ast.BindAmbientType(t, b)
			}
			return false
		case ast.KindTypeOperator:
			if t := node.AsTypeOperatorNode().Type; t != nil && t.Kind > ast.KindLastToken {
				ast.BindAmbientType(t, b)
			}
			return false
		case ast.KindIndexedAccessType:
			ia := node.AsIndexedAccessTypeNode()
			if ia.ObjectType != nil && ia.ObjectType.Kind > ast.KindLastToken {
				ast.BindAmbientType(ia.ObjectType, b)
			}
			if ia.IndexType != nil && ia.IndexType.Kind > ast.KindLastToken {
				ast.BindAmbientType(ia.IndexType, b)
			}
			return false
		case ast.KindTupleType:
			if els := node.AsTupleTypeNode().Elements; els != nil {
				ast.BindTreeAll(els.Nodes, b, 2)
			}
			return false
		case ast.KindNamedTupleMember:
			if t := node.AsNamedTupleMember().Type; t != nil && t.Kind > ast.KindLastToken {
				ast.BindAmbientType(t, b)
			}
			return false
		case ast.KindTypeQuery:
			tq := node.AsTypeQueryNode()
			if tq.ExprName == nil || tq.ExprName.Kind == ast.KindIdentifier {
				if ta := tq.TypeArguments; ta != nil {
					ast.BindTreeAll(ta.Nodes, b, 2)
				}
				return false
			}
		case ast.KindTypePredicate:
			tp := node.AsTypePredicateNode()
			if tp.ParameterName == nil || tp.ParameterName.Kind == ast.KindIdentifier {
				if t := tp.Type; t != nil && t.Kind > ast.KindLastToken {
					ast.BindAmbientType(t, b)
				}
				return false
			}
		case ast.KindTemplateLiteralType:
			if spans := node.AsTemplateLiteralTypeNode().TemplateSpans; spans != nil {
				for _, span := range spans.Nodes {
					if t := span.AsTemplateLiteralTypeSpan().Type; t != nil && t.Kind > ast.KindLastToken {
						ast.BindAmbientType(t, b)
					}
				}
			}
			return false
		case ast.KindExpressionWithTypeArguments:
			ewa := node.AsExpressionWithTypeArguments()
			if ewa.Expression == nil || ewa.Expression.Kind == ast.KindIdentifier {
				if ta := ewa.TypeArguments; ta != nil {
					ast.BindTreeAll(ta.Nodes, b, 2)
				}
				return false
			}
		}
	}
	if b.currentFlow != b.unreachableFlow {
		switch node.Kind {
		case ast.KindTypeReference, ast.KindUnionType, ast.KindIntersectionType, ast.KindArrayType,
			ast.KindParenthesizedType, ast.KindLiteralType, ast.KindIndexedAccessType,
			ast.KindOptionalType, ast.KindRestType, ast.KindTupleType, ast.KindNamedTupleMember,
			ast.KindConditionalType, ast.KindTypeQuery, ast.KindExpressionWithTypeArguments, ast.KindImportType:
			saveInAssignmentPattern := b.inAssignmentPattern
			b.inAssignmentPattern = false
			saveSeenParseError := b.seenParseError
			b.seenParseError = false
			b.bindEachChild(node)
			if b.seenParseError || node.Flags&ast.NodeFlagsThisNodeHasError != 0 {
				node.Flags |= ast.NodeFlagsThisNodeOrAnySubNodesHasError
				b.seenParseError = true
			} else {
				b.seenParseError = saveSeenParseError
			}
			b.inAssignmentPattern = saveInAssignmentPattern
			return false
		}
	}
	return b.bindNode(node)
}

func (b *Binder) bindNode(node *ast.Node) bool {
	if !b.file.IsDeclarationFile && b.currentFlow != b.unreachableFlow && !b.inAssignmentPattern &&
		len(b.file.Diagnostics()) == 0 && len(b.file.JSDiagnostics()) == 0 &&
		node.Flags&ast.NodeFlagsThisNodeHasError == 0 && !ast.IsInJSFile(node) {
		switch node.Kind {
		case ast.KindCallExpression:
			if !ast.IsOptionalChain(node) {
				call := node.AsCallExpression()
				expr := call.Expression
				if expr.Kind != ast.KindFunctionExpression && expr.Kind != ast.KindArrowFunction && expr.Kind != ast.KindParenthesizedExpression && expr.Kind != ast.KindSuperKeyword {
					b.bind(expr)
					if call.TypeArguments != nil {
						ast.BindTreeAll(call.TypeArguments.Nodes, b, 0)
					}
					if call.Arguments != nil {
						ast.BindTreeAll(call.Arguments.Nodes, b, 0)
					}
					if expr.Kind == ast.KindPropertyAccessExpression {
						access := expr.AsPropertyAccessExpression()
						name := access.Name()
						if name.Kind == ast.KindIdentifier && ast.IsPushOrUnshiftIdentifier(name) && isNarrowableOperand(access.Expression) {
							b.currentFlow = b.createFlowMutation(ast.FlowFlagsArrayMutation, b.currentFlow, node)
						}
					}
					return false
				}
			}
		case ast.KindPropertyAccessExpression:
			if !ast.IsOptionalChain(node) {
				pa := node.AsPropertyAccessExpression()
				if b.currentFlow != nil && isNarrowableReference(node) {
					pa.FlowNode = b.currentFlow
				}
				b.bind(pa.Expression)
				name := pa.Name()
				if name.Kind == ast.KindIdentifier {
					b.BindToken(name)
				} else {
					b.bind(name)
				}
				return false
			}
		case ast.KindPropertyAssignment:
			pa := node.AsPropertyAssignment()
			if pa.Modifiers() == nil && pa.Type == nil {
				b.bindPropertyOrMethodOrAccessor(node, ast.SymbolFlagsProperty, ast.SymbolFlagsPropertyExcludes)
				name := pa.Name()
				if name.Kind > ast.KindLastToken {
					b.bind(name)
				} else if name.Kind == ast.KindIdentifier || name.Kind == ast.KindPrivateIdentifier {
					b.BindToken(name)
				}
				init := pa.Initializer
				if init != nil {
					if init.Kind > ast.KindLastToken {
						b.bind(init)
					} else if init.Kind == ast.KindIdentifier || init.Kind == ast.KindThisKeyword || init.Kind == ast.KindSuperKeyword || init.Kind == ast.KindPrivateIdentifier {
						b.BindToken(init)
					}
				}
				return false
			}
		case ast.KindObjectLiteralExpression:
			ol := node.AsObjectLiteralExpression()
			b.bindAnonymousDeclaration(node, ast.SymbolFlagsObjectLiteral, ast.InternalSymbolNameObject)
			saveContainer := b.container
			saveBlock := b.blockScopeContainer
			b.container = node
			b.blockScopeContainer = node
			if ol.Properties != nil {
				ast.BindTreeAll(ol.Properties.Nodes, b, 0)
			}
			b.container = saveContainer
			b.blockScopeContainer = saveBlock
			return false
		case ast.KindArrayLiteralExpression:
			if els := node.AsArrayLiteralExpression().Elements; els != nil {
				ast.BindTreeAll(els.Nodes, b, 0)
			}
			return false
		case ast.KindParenthesizedExpression:
			b.bind(node.AsParenthesizedExpression().Expression)
			return false
		case ast.KindAsExpression:
			as := node.AsAsExpression()
			b.bind(as.Expression)
			b.bind(as.Type)
			return false
		case ast.KindSatisfiesExpression:
			sat := node.AsSatisfiesExpression()
			b.bind(sat.Expression)
			b.bind(sat.Type)
			return false
		case ast.KindSpreadElement:
			b.bind(node.AsSpreadElement().Expression)
			return false
		case ast.KindNewExpression:
			ne := node.AsNewExpression()
			b.bind(ne.Expression)
			if ne.TypeArguments != nil {
				ast.BindTreeAll(ne.TypeArguments.Nodes, b, 0)
			}
			if ne.Arguments != nil {
				ast.BindTreeAll(ne.Arguments.Nodes, b, 0)
			}
			return false
		}
	}
""")
    f["binder/binder.go"].sub("""		b.currentFlow = b.createFlowMutation(ast.FlowFlagsAssignment, b.currentFlow, node)
	}
}

func (b *Binder) bindAccessExpressionFlow(""", """		before := b.currentFlow
		b.currentFlow = b.createFlowMutation(ast.FlowFlagsAssignment, before, node)
		if name != nil && ast.IsIdentifier(name) && !(ast.IsVariableDeclaration(node) && ast.IsForInStatement(node.Parent.Parent)) {
			b.currentFlow.Skip = ast.NewFlowSkip(name.Text(), before)
		}
	}
}

func (b *Binder) bindAccessExpressionFlow(""")
    flow = f["checker/flow.go"]
    flow.sub("	refKey          CacheHashKey\n", "	refKey          CacheHashKey\n	nameHash        uint32 // for ast.FlowSkip, or 0 if the reference does not start with a name\n")
    flow.sub("	f.sharedFlowStart = len(c.sharedFlows)\n	c.flowInvocationCount++\n",
             "	f.nameHash = flowNameHash(reference)\n	f.sharedFlowStart = len(c.sharedFlows)\n	c.flowInvocationCount++\n")
    flow.sub("			t = c.getTypeAtFlowAssignment(f, flow)\n", """			if flow.Skip != nil && f.nameHash != 0 {
				if before := flow.Skip.Before(f.nameHash, flow); before != nil {
					flow = before
					continue
				}
			}
			t = c.getTypeAtFlowAssignment(f, flow)
""")
    flow.text += """
func flowNameHash(reference *ast.Node) uint32 {
	for {
		switch reference.Kind {
		case ast.KindIdentifier:
			return ast.FlowNameHash(reference.Text())
		case ast.KindThisKeyword, ast.KindSuperKeyword, ast.KindCallExpression, ast.KindNewExpression, ast.KindMetaProperty,
			ast.KindObjectBindingPattern, ast.KindArrayBindingPattern, ast.KindFunctionExpression, ast.KindArrowFunction,
			ast.KindMethodDeclaration:
			return ast.NoFlowName
		case ast.KindPropertyAccessExpression, ast.KindElementAccessExpression, ast.KindNonNullExpression, ast.KindParenthesizedExpression:
			reference = reference.Expression()
		default:
			return 0
		}
	}
}
"""
    f["checker/checker.go"].sub("includeTypeOnlyMembers bool) *ast.Symbol {\n	t = c.getReducedApparentType(t)\n",
                                "includeTypeOnlyMembers bool) *ast.Symbol {\n"
                                "	return c.getPropertyOfApparentType(c.getReducedApparentType(t), name, skipObjectFunctionPropertyAugment, includeTypeOnlyMembers)\n}\n\n"
                                "// getPropertyOfApparentType is getPropertyOfTypeEx for a result of getReducedApparentType.\n"
                                "func (c *Checker) getPropertyOfApparentType(t *Type, name string, skipObjectFunctionPropertyAugment bool, includeTypeOnlyMembers bool) *ast.Symbol {\n")
    # Most properties only need to be there, which the names of the members tell.
    f["checker/relater.go"].sub("			sourceProp := c.getNamesakeOfType(source, targetProp)\n			if sourceProp == nil ||", """			if apparentSource == nil {
				apparentSource = c.getReducedApparentType(source)
				apparentTarget = c.getReducedApparentType(target)
			}
			if names == nil {
				names = namesOf(apparentSource)
			}
			if names != nil {
				if i := names.FindNamesake(targetProp); i >= 0 && c.symbolIsValue(names.SymbolAt(i)) {
					if !matchDiscriminantProperties || c.getTypeOfSymbol(c.getNamesakeOfApparentType(apparentTarget, targetProp)).flags&TypeFlagsUnit == 0 {
						continue
					}
				}
			}
			sourceProp := c.getNamesakeOfApparentType(apparentSource, targetProp)
			if sourceProp == nil ||""")
    f["checker/relater.go"].sub("propsOut *[]*ast.Symbol) *ast.Symbol {\n	for _, targetProp := range c.getLayoutPropertiesOfType(target) {\n",
                                "propsOut *[]*ast.Symbol) *ast.Symbol {\n	var apparentSource, apparentTarget *Type\n	var names *ast.SymbolMap\n	mapped := c.mappedStateOfType(target)\n	for _, targetProp := range c.getLayoutPropertiesOfType(target) {\n")
    f["checker/checker.go"].text += """
// namesOf returns the members of an object type by name, without making the ones that are not there yet. It returns nil
// for types that need more than that.
func namesOf(t *Type) *ast.SymbolMap {
	if t.flags&TypeFlagsObject == 0 || t.objectFlags&ObjectFlagsMembersResolved == 0 ||
		t.symbol != nil && t.symbol.Flags()&ast.SymbolFlagsValueModule != 0 {
		return nil
	}
	resolved := t.AsStructuredType()
	if resolved.members != nil {
		return resolved.members
	}
	if lazy := resolved.getLazyState(); lazy != nil {
		return lazy.layout.members
	}
	return nil
}

// possibleNames returns a filter for the names for which getNamesakeOfApparentType can find a property.
func (c *Checker) possibleNames(t *Type) ast.NameFilter {
	if t.flags&TypeFlagsObject == 0 || t.objectFlags&ObjectFlagsMembersResolved == 0 || t == c.anyFunctionType ||
		t.symbol != nil && t.symbol.Flags()&ast.SymbolFlagsValueModule != 0 {
		return ast.AnyName
	}
	resolved := t.AsStructuredType()
	if len(resolved.getSignatures()) != 0 {
		return ast.AnyName
	}
	c.resolveStructuredTypeMembers(c.globalObjectType)
	return namesOf(t).Filter() | namesOf(c.globalObjectType).Filter()
}
"""
    # Many targets have hundreds of optional properties, and the source has a few of them. So look for those that the
    # source can have, and make only these of the target.
    f["checker/relater.go"].sub("""	properties := r.c.getPropertiesOfType(target)
	numericNamesOnly := isTupleType(source) && isTupleType(target)
	for _, targetProp := range excludeProperties(properties, excludedProperties) {
""", """	apparentSource, apparentTarget := r.c.getReducedApparentType(source), r.c.getReducedApparentType(target)
	var lazyTarget, sameSource *StructuredType
	var properties []*ast.Symbol
	if len(excludedProperties.M) == 0 && !optionalsOnly && r.c.getLazyStateOfType(apparentTarget) != nil {
		lazyTarget = r.c.resolveStructuredTypeMembers(apparentTarget)
		properties = r.c.getLayoutPropertiesOfType(apparentTarget)
		if lazyTarget.members == nil && lazyTarget.lazy != nil &&
			apparentSource.flags&TypeFlagsObject != 0 && apparentSource.objectFlags&ObjectFlagsMembersResolved != 0 &&
			(apparentSource.symbol == nil || apparentSource.symbol.Flags()&ast.SymbolFlagsValueModule == 0) {
			st := apparentSource.AsStructuredType()
			if st.members == nil && st.lazy != nil && st.lazy.layout == lazyTarget.lazy.layout {
				sameSource = st
			}
		}
	} else {
		properties = excludeProperties(r.c.getPropertiesOfType(target), excludedProperties)
	}
	var possible ast.NameFilter
	if sameSource == nil {
		possible = r.c.possibleNames(apparentSource)
	}
	numericNamesOnly := isTupleType(source) && isTupleType(target)
	if !numericNamesOnly && !optionalsOnly && len(excludedProperties.M) == 0 && sameSource == nil &&
		target == apparentTarget &&
		apparentSource.flags&TypeFlagsObject != 0 && apparentSource.objectFlags&ObjectFlagsMembersResolved != 0 &&
		apparentSource != r.c.anyFunctionType &&
		(apparentSource.symbol == nil || apparentSource.symbol.Flags()&ast.SymbolFlagsValueModule == 0) {
		srcSt := apparentSource.AsStructuredType()
		targetNames := namesOf(apparentTarget)
		if targetNames != nil && len(srcSt.getSignatures()) == 0 {
			srcProps := r.c.getLayoutPropertiesOfType(apparentSource)
			if len(srcProps)*3+12 < len(properties) {
				if reportErrors {
					if len(srcProps) <= 16 {
						return r.propertiesRelatedToReverseErr(source, target, apparentSource, srcSt, srcProps, targetNames, lazyTarget, apparentTarget.AsStructuredType(), intersectionState)
					}
				} else {
					targetFilter := targetNames.Filter()
					srcLazy := srcSt.getLazyState()
					var tgtResolved *StructuredType
					if lazyTarget != nil {
						tgtResolved = lazyTarget
					} else {
						tgtResolved = apparentTarget.AsStructuredType()
					}
					nearT := 0
					for si, sp := range srcProps {
						if !targetFilter.MayHave(sp) {
							continue
						}
						if ti := targetNames.FindNamesakeAt(sp, nearT); ti >= 0 {
							nearT = ti + 1
							var tp *ast.Symbol
							if lazyTarget != nil {
								tp = lazyTarget.getPropertyAt(ti)
							} else if tgtResolved.members != nil {
								tp = targetNames.SymbolAt(ti)
							} else {
								tp = tgtResolved.getPropertyAt(ti)
							}
							if tp.Flags()&ast.SymbolFlagsPrototype == 0 && r.c.symbolIsValue(tp) {
								sourceProp := sp
								if srcLazy != nil {
									sourceProp = srcSt.getPropertyAt(si)
								}
								if sourceProp != nil && r.c.symbolIsValue(sourceProp) && sourceProp != tp {
									related := r.propertyRelatedTo(source, target, sourceProp, tp, r.c.getNonMissingTypeOfSymbol, false, intersectionState, r.relation == r.c.comparableRelation)
									if related == TernaryFalse {
										return TernaryFalse
									}
									result &= related
								}
							}
						}
					}
					objFilter := r.c.globalObjectFilter
					if objFilter == 0 {
						r.c.resolveStructuredTypeMembers(r.c.globalObjectType)
						if m := namesOf(r.c.globalObjectType); m != nil {
							objFilter = m.Filter()
							r.c.globalObjectFilter = objFilter
						}
					}
					if objFilter == 0 || targetFilter&objFilter != 0 {
						r.c.resolveStructuredTypeMembers(r.c.globalObjectType)
						srcNames := namesOf(apparentSource)
						for _, gp := range r.c.getLayoutPropertiesOfType(r.c.globalObjectType) {
							if !targetFilter.MayHave(gp) {
								continue
							}
							if srcNames != nil && srcNames.Filter().MayHave(gp) {
								if si := srcNames.FindNamesake(gp); si >= 0 && r.c.symbolIsValue(srcNames.SymbolAt(si)) {
									continue
								}
							}
							if ti := targetNames.FindNamesake(gp); ti >= 0 {
								var tp *ast.Symbol
								if lazyTarget != nil {
									tp = lazyTarget.getPropertyAt(ti)
								} else if tgtResolved.members != nil {
									tp = targetNames.SymbolAt(ti)
								} else {
									tp = tgtResolved.getPropertyAt(ti)
								}
								if tp.Flags()&ast.SymbolFlagsPrototype == 0 && r.c.symbolIsValue(tp) && gp != tp {
									if sourceProp := r.c.getNamesakeOfObjectType(r.c.globalObjectType, tp); sourceProp != nil && sourceProp != tp {
										related := r.propertyRelatedTo(source, target, sourceProp, tp, r.c.getNonMissingTypeOfSymbol, false, intersectionState, r.relation == r.c.comparableRelation)
										if related == TernaryFalse {
											return TernaryFalse
										}
										result &= related
									}
								}
							}
						}
					}
					return result
				}
			}
		}
	}
	var srcNames *ast.SymbolMap
	var srcResolved *StructuredType
	if sameSource == nil {
		srcNames = namesOf(apparentSource)
		if srcNames != nil {
			srcResolved = apparentSource.AsStructuredType()
		}
	}
	nearS := 0
	for i, targetProp := range properties {
		if sameSource == nil && !possible.MayHave(targetProp) {
			continue
		}
		if lazyTarget != nil {
			targetProp = lazyTarget.getPropertyAt(i)
		}
""")
    symbols.text += """
// NameFilter has a bit for the first six bits of the hashes of some names.
type NameFilter uint64

const AnyName = ^NameFilter(0)

func (m *SymbolMap) Filter() NameFilter {
	if m == nil {
		return 0
	}
	return NameFilter(m.seen)
}

// MayHave reports whether the name of the symbol can be one of the names.
func (f NameFilter) MayHave(symbol *Symbol) bool {
	if symbol.hash == 0 {
		symbol.hash = hashKey(symbol.name)
	}
	return f>>(symbol.hash>>26)&1 != 0
}

// MayHaveHash reports whether a precomputed hash can be one of the names.
func (f NameFilter) MayHaveHash(hash uint32) bool {
	return f>>(hash>>26)&1 != 0
}
"""
    f["checker/checker.go"].sub("	data := t.AsUnionOrIntersectionType()\n	if skipObjectFunctionPropertyAugment {\n",
                                "	data := t.AsUnionOrIntersectionType()\n	hash := ast.HashKey(name)\n	if skipObjectFunctionPropertyAugment {\n")
    f["checker/checker.go"].sub("prop := data.propertyCacheWithoutFunctionPropertyAugment.Get(name)", "prop := data.propertyCacheWithoutFunctionPropertyAugment.GetHashed(name, hash)", 2)
    f["checker/checker.go"].sub("prop := data.propertyCache.Get(name)", "prop := data.propertyCache.GetHashed(name, hash)")
    symbols.text += """
// HashKey returns the hash of a name for GetHashed.
func HashKey(key string) uint32 { return hashKey(key) }

// HashKey64 returns the full 64-bit hash of a name (low 32 bits match HashKey).
func HashKey64(key string) uint64 { return maphash.String(symbolTableSeed, key) }

// Hash returns the cached hash of the symbol's name.
func (s *Symbol) Hash() uint32 {
	if s.hash == 0 {
		s.hash = hashKey(s.name)
	}
	return s.hash
}

func (m *SymbolMap) FindHashed(key string, hash uint32) int {
	if m == nil {
		return -1
	}
	return m.findHash(key, hash)
}

func (m *SymbolMap) GetHashed(key string, hash uint32) *Symbol {
	return m.GetHash(key, hash)
}
"""
    # Find the links of a symbol in the symbol itself. The first checker that asks owns them. See checker/links.go in the
    # overlay.
    users = [name for name in f if name.startswith("checker/") and name != "checker/links.go"]
    symbols.sub("	hash       uint32 // of the name, or 0 if not computed yet\n",
                "	hash       uint32 // of the name, or 0 if not computed yet\n	Links      uint32 // the ValueSymbolLinks of the first checker, see linksOf\n")
    f["checker/types.go"].sub("type ValueSymbolLinks struct {\n", "type ValueSymbolLinks struct {\n	owner        *Checker\n")
    for name in users:
        f[name].text = f[name].text.replace("valueSymbolLinks.Get(", "linksOf(")
    for name in ("checker/services.go", "checker/exports.go", "checker/nodebuilderimpl.go"):
        f[name].text = f[name].text.replace("valueSymbolLinks.TryGet(", "knownLinksOf(")
        f[name].text = re.sub(r"!(b\.ch\.)valueSymbolLinks\.Has\((\w+)\)", r"\1knownLinksOf(\2) == nil", f[name].text)
        f[name].text = re.sub(r"valueSymbolLinks\.Has\((\w+)\)", r"knownLinksOf(\1) != nil", f[name].text)
    # Reach the other links that most programs ask for through the symbol too, instead of a map for each kind. Those of
    # mapped properties go with the rest of the property.
    symbols.sub("	Links      uint32 // the ValueSymbolLinks of the first checker, see linksOf\n",
                "	Links      uint32 // the ValueSymbolLinks of the first checker, see linksOf\n"
                "	Others     uint32 // the otherSymbolLinks of the first checker, see othersOf\n")
    f["checker/types.go"].sub("type valueSymbolExtra struct {\n", "type valueSymbolExtra struct {\n	mapped         MappedSymbolLinks\n")
    f["checker/types.go"].sub("type structuredTypeExtra struct {\n", "type structuredTypeExtra struct {\n	requiredProps  []*ast.Symbol\n")
    kinds = {"aliasSymbolLinks": "AliasSymbolLinks", "membersAndExportsLinks": "MembersAndExportsLinks", "typeAliasLinks": "TypeAliasLinks",
             "declaredTypeLinks": "DeclaredTypeLinks", "varianceLinks": "VarianceLinks",
             "moduleSymbolLinks": "ModuleSymbolLinks", "deferredSymbolLinks": "DeferredSymbolLinks",
             "exportTypeLinks": "ExportTypeLinks", "spreadLinks": "SpreadLinks",
             "ReverseMappedSymbolLinks": "ReverseMappedSymbolLinks"}
    for store, kind in kinds.items():
        f["checker/checker.go"].regex(rf"^\t{store} +core\.LinkStore\[\*ast\.Symbol, {kind}\]\n", "")
    f["checker/checker.go"].regex(r"^(\t)mappedSymbolLinks +core\.LinkStore\[\*ast\.Symbol, MappedSymbolLinks\]\n",
                                  r"\1otherSymbolLinks symbolLinkStore[otherSymbolLinks] // of symbols that another checker owns\n")
    f["checker/emitsupport.go"].sub("		c.mappedSymbolLinks.Has(symbol)\n", "")
    f["checker/emitsupport.go"].sub("c.ReverseMappedSymbolLinks.Has(symbol) && c.ReverseMappedSymbolLinks.Get(symbol).mappedType != nil",
                                    "c.knownReverseMappedLinksOf(symbol) != nil && c.knownReverseMappedLinksOf(symbol).mappedType != nil")
    f["checker/nodebuilderimpl.go"].sub("if b.ch.ReverseMappedSymbolLinks.Has(last) {", "if b.ch.knownReverseMappedLinksOf(last) != nil {")
    f["checker/nodebuilderimpl.go"].sub("if !b.ch.ReverseMappedSymbolLinks.Has(propertySymbol) {", "if b.ch.knownReverseMappedLinksOf(propertySymbol) == nil {")
    f["checker/nodebuilderimpl.go"].sub("if b.ch.ReverseMappedSymbolLinks.Has(prop) {", "if b.ch.knownReverseMappedLinksOf(prop) != nil {")
    f["checker/nodebuilderimpl.go"].text = f["checker/nodebuilderimpl.go"].text.replace("b.ch.ReverseMappedSymbolLinks.TryGet(", "b.ch.knownReverseMappedLinksOf(")
    f["checker/inference.go"].sub("""		inferredProp := c.newSymbolEx(ast.SymbolFlagsProperty|prop.Flags()&optionalMask, prop.Name(), checkFlags)
		inferredProp.SetDeclarations(prop.Declarations())
		c.linksOf(inferredProp).setNameType(c, c.linksOf(prop).getNameType())
		links := c.ReverseMappedSymbolLinks.Get(inferredProp)""", """		inferredProp, inferredLinks, links := c.newWholeReverseMappedSymbol(ast.SymbolFlagsProperty|prop.Flags()&optionalMask, prop.Name(), checkFlags)
		inferredProp.SetDeclarations(prop.Declarations())
		inferredLinks.setNameType(c, c.linksOf(prop).getNameType())""")
    f["checker/inference.go"].sub("c.ReverseMappedSymbolLinks.Get(", "c.reverseMappedLinksOf(")
    f["checker/relater.go"].sub("c.exportTypeLinks.Has(source.symbol)", "c.knownExportTypeLinksOf(source.symbol) != nil")
    f["checker/services.go"].sub("c.mappedSymbolLinks.Has(symbol)", "c.mappedLinksOf(symbol).syntheticOrigin != nil")
    f["checker/services.go"].sub("if c.spreadLinks.Has(symbol) {", "if c.knownSpreadLinksOf(symbol) != nil {")
    f["checker/services.go"].sub("} else if c.exportTypeLinks.Has(next) {", "} else if c.knownExportTypeLinksOf(next) != nil {")
    for name in users:
        f[name].text = re.sub(r"\b(mapped|alias|membersAndExports|typeAlias|declaredType|variance|module|deferred|exportType|spread)(?:Symbol)?Links\.Get\(", r"\1LinksOf(", f[name].text)
    # Most pairs of types lead to no type parameter of the call, and later calls compare the same pairs again. Remember
    # them with the type variables that they do lead to, because another call may ask for one of those.
    f["checker/checker.go"].sub("	valueSymbolLinks                            symbolLinkStore[ValueSymbolLinks]\n",
                                "	valueSymbolLinks                            symbolLinkStore[ValueSymbolLinks]\n"
                                "	circularities                               int                     // failures of pushTypeResolution\n"
                                "	reports                                     int                     // of errors\n"
                                "	circles                                     map[string]bool         // see Circles\n")
    f["checker/checker.go"].regex(r"(?s)(func \(c \*Checker\) pushTypeResolution\(.*?)\t\treturn false\n", r"\1\t\tc.circularities++\n\t\treturn false\n")
    f["checker/checker.go"].sub("		return c.diagnostics.Add(diagnostic)\n	}\n	return diagnostic\n",
                                "		return c.diagnostics.Add(diagnostic)\n	}\n	c.discarded++\n	return diagnostic\n")
    # A call within a call hides what is being resolved around it, so that a circle is only met the second time round.
    f["checker/checker.go"].sub("	c.typeResolutions = append(c.typeResolutions, TypeResolution{target: target", """	for i := range min(c.resolutionStart, len(c.typeResolutions)) {
		if c.typeResolutions[i].target == target && c.typeResolutions[i].propertyName == propertyName {
			c.hiddenCircles++
		}
	}
	c.typeResolutions = append(c.typeResolutions, TypeResolution{target: target""")
    # A union can have thousands of literals, which all lack the property. Their undefined types are one for the result,
    # and a union of two types is remembered.
    f["checker/relater.go"].body("Checker.getTypeOfPropertyInTypes", """
	var propTypes []*Type
	var lacking *Type // an apparent type without the property
	hasUndefined := false
	for _, t := range types {
		t = c.getApparentType(t)
		if t == lacking {
			continue
		}
		propType := c.getTypeOfPropertyInType(t, name)
		if propType == c.undefinedType {
			lacking = t
			if hasUndefined {
				continue
			}
			hasUndefined = true
		}
		propTypes = append(propTypes, propType)
	}
	return c.getUnionType(propTypes)
""")
    # The types of variables without an annotation cross between processes: see share.go in the overlay.
    f["checker/checker.go"].sub("	circularities                               int ",
                                "	initialTypes                                []*Type      // by id, until StartSharing\n"
                                "	sharing                                     *typeSharing // nil without other processes\n"
                                "	circularities                               int ")
    f["checker/checker.go"].sub("	c := &Checker{}\n", "	c := &Checker{initialTypes: []*Type{nil}}\n")
    f["checker/checker.go"].sub("	t.id = TypeId(c.TypeCount)\n", """	t.id = TypeId(c.TypeCount)
	if c.initialTypes != nil {
		c.initialTypes = append(c.initialTypes, t)
	}
""")
    f["checker/checker.go"].sub("""as an error.")
	// Discard""", """as an error.")
	c.reports++
	c.noteCircle(diagnostic)
	// Discard""")
    f["checker/checker.go"].sub("		t := c.getTypeOfVariableOrParameterOrPropertyWorker(symbol)\n", """		shares := c.sharing != nil && sharesType(symbol)
		if shares {
			if t := c.getSharedType(symbol.ValueDeclaration()); t != nil {
				links.resolvedType = t
				return t
			}
		}
		reports, circularities := c.reports, c.circularities
		t := c.getTypeOfVariableOrParameterOrPropertyWorker(symbol)
		if shares && t != nil && reports == c.reports && circularities == c.circularities {
			c.shareType(symbol.ValueDeclaration(), t)
		}
""")
    f["checker/checker.go"].sub("	if !c.pushTypeResolution(sig, TypeSystemPropertyNameResolvedReturnType) {\n", """	shares := sig.target == nil && sig.declaration != nil && sig.getComposite() == nil && c.sharesReturnType(sig.declaration)
	if shares {
		if t := c.getSharedType(sig.declaration); t != nil {
			sig.resolvedReturnType = t
			return t
		}
	}
	reports, circularities := c.reports, c.circularities
	if !c.pushTypeResolution(sig, TypeSystemPropertyNameResolvedReturnType) {
""")
    f["checker/checker.go"].sub("""		sig.resolvedReturnType = t
	}
	return sig.resolvedReturnType
}
""", """		sig.resolvedReturnType = t
	}
	if shares && reports == c.reports && circularities == c.circularities {
		c.shareType(sig.declaration, sig.resolvedReturnType)
	}
	return sig.resolvedReturnType
}
""")
    inference = f["checker/inference.go"]
    inference.sub("""	next              *InferenceState
}""", """	next              *InferenceState
	visitedMask       uint64 // bloom filter for <= 8 visited keys
	wanted            uint32 // variableBitOf the type parameters to infer
	reached           uint32 // and of the other type variables that targets led to
}""")
    inference.sub("	if !c.couldContainTypeVariables(target) || c.isNoInferType(target) {\n", "	if !c.couldContainTypeVariables(target) || c.isNoInferType(target) || c.leadsNowhere(n, target) {\n")
    inference.sub("	n.contravariant = contravariant\n	c.inferFromTypes(n,", """	n.contravariant = contravariant
	for _, inference := range inferences {
		n.wanted |= variableBitOf(inference.typeParameter)
	}
	c.inferFromTypes(n,""")
    inference.sub("""				return inference
			}
		}
	}
	return nil
""", """				return inference
			}
		}
		n.reached |= identityBitOf(t)
	}
	return nil
""")
    inference.sub("	if status, ok := n.visited.get(key); ok {\n", """	noConstraints := n.priority&InferencePriorityNoConstraints != 0
	if status, ok := n.visited.get(key); ok {
		if reached, ok := c.getFruitless(uint32(source.id), uint32(target.id), noConstraints); ok {
			n.reached |= reached
		} else {
			n.reached = variableBits
		}
""")
    inference.sub("	n.visited.set(key, InferencePriorityCircularity)\n", """	if n.propagationType == nil && n.expandingFlags == 0 {
		if reached, ok := c.getFruitless(uint32(source.id), uint32(target.id), noConstraints); ok && reached&n.wanted == 0 {
			n.reached |= reached
			return
		}
	}
	saveReached := n.reached
	n.reached = 0
	circularities := c.circularities
	n.visited.set(key, InferencePriorityCircularity)
""")
    inference.sub("	if c.isDeeplyNestedType(source, n.sourceStack, 2) {\n", "	if len(n.sourceStack) >= 2 && c.isDeeplyNestedType(source, n.sourceStack, 2) {\n")
    inference.sub("	if c.isDeeplyNestedType(target, n.targetStack, 2) {\n", "	if len(n.targetStack) >= 2 && c.isDeeplyNestedType(target, n.targetStack, 2) {\n")
    inference.sub("	n.visited.set(key, n.inferencePriority)\n", """	n.visited.set(key, n.inferencePriority)
	if n.inferencePriority == InferencePriorityMaxValue && n.propagationType == nil && circularities == c.circularities {
		c.setFruitless(uint32(source.id), uint32(target.id), noConstraints, n.reached)
	}
	n.reached |= saveReached
""")
    # These fields only cut an initialization cycle that Go has.
    for name in [name for name in f if name.startswith("checker/")]:
        f[name].text = re.sub(r"\bc\.(isStringIndexSignatureOnlyType|markNodeAssignments|compareTypesAssignable|couldContainTypeVariables)\(",
                              r"c.\1Worker(", f[name].text)
    checker.sub("func (c *Checker) couldContainTypeVariablesWorker(t *Type) bool {\n", """func (c *Checker) couldContainTypeVariablesWorker(t *Type) bool {
	if t.flags&TypeFlagsStructuredOrInstantiable == 0 {
		return false
	}
	if objectFlags := t.objectFlags; objectFlags&ObjectFlagsCouldContainTypeVariablesComputed != 0 {
		return objectFlags&ObjectFlagsCouldContainTypeVariables != 0
	}
	return c.computeCouldContainTypeVariables(t)
}

func (c *Checker) computeCouldContainTypeVariables(t *Type) bool {
""")
    checker.sub("""func (c *Checker) getReducedApparentType(t *Type) *Type {
	// Since getApparentType may return a non-reduced union or intersection type, we need to perform
	// type reduction both before and after obtaining the apparent type. For example, given a type parameter
	// 'T extends A | B', the type 'T & X' becomes 'A & X | B & X' after obtaining the apparent type, and
	// that type may need further reduction to remove empty intersections.
	if t.flags&TypeFlagsObject != 0 && t.objectFlags&ObjectFlagsMapped == 0 {
		// Neither reduces nor has a different apparent type.
		return t
	}
	return c.getReducedType(c.getApparentType(c.getReducedType(t)))
}""", """func (c *Checker) getReducedApparentType(t *Type) *Type {
	if t.flags&TypeFlagsObject != 0 && t.objectFlags&ObjectFlagsMapped == 0 {
		return t
	}
	return c.getReducedApparentTypeSlow(t)
}

func (c *Checker) getReducedApparentTypeSlow(t *Type) *Type {
	return c.getReducedType(c.getApparentType(c.getReducedType(t)))
}""")
    # Only the message for a type that is too deep needs the types here. It is given at 100 of them.
    checker.sub("	instantiationStack ", "	instantiationDepth                          int\n	instantiationStack ")
    checker.regex(r"(\tinstantiationStack +)\[\]\*Type", r"\1[101]*Type")
    checker.sub("	if len(c.instantiationStack) == 100 ||", "	if c.instantiationDepth == 100 ||")
    checker.sub("	c.instantiationStack = append(c.instantiationStack, t)\n", "	c.instantiationStack[c.instantiationDepth] = t\n	c.instantiationDepth++\n")
    checker.sub("	c.instantiationStack[len(c.instantiationStack)-1] = nil\n	c.instantiationStack = c.instantiationStack[:len(c.instantiationStack)-1]\n",
                "	c.instantiationDepth--\n")
    checker.sub("range c.instantiationStack {", "range c.instantiationStack[:c.instantiationDepth] {")
    # Remember which object types use no type parameter from around them, because an instantiation returns them as they are.
    f["checker/types.go"].sub("	ObjectFlagsFromTypeNode                = 1 << 29 // Originates in resolution of AST type node\n",
                              "	ObjectFlagsFromTypeNode                = 1 << 29 // Originates in resolution of AST type node\n"
                              "	ObjectFlagsNoOuterTypeParameters       = 1 << 30 // Has no type parameters to instantiate\n")
    checker = f["checker/checker.go"]
    checker.sub("	if len(typeParameters) == 0 {\n		return t\n	}\n	// We are instantiating an anonymous type",
                "	if len(typeParameters) == 0 {\n		t.objectFlags |= ObjectFlagsNoOuterTypeParameters\n		return t\n	}\n	// We are instantiating an anonymous type")
    checker.sub("	// Check for type variables in the alias, so things like",
                "	if t != nil && t.flags&TypeFlagsObject != 0 && t.objectFlags&ObjectFlagsNoOuterTypeParameters != 0 {\n		return t\n	}\n"
                "	// Check for type variables in the alias, so things like")
    # These keys are complete before anything else makes one, so they can share a builder.
    for name in ("getTypeListKey", "getAliasKey", "getUnionKey", "getIntersectionKey", "getTupleKey", "getTypeInstantiationKey", "getIndexedAccessKey",
                 "getTemplateTypeKey", "getConditionalTypeKey", "getNodeListKey", "getActiveMapperCacheKey"):
        checker.regex(r"(?s)(^func " + name + r"\(.*?)\tvar b keyBuilder\n", r"\1	b := newKey()\n")
    checker.sub("	var b keyBuilder\n	var constrained bool\n	if isTypeReferenceWithGenericArguments(source) && isTypeReferenceWithGenericArguments(target) {\n",
                "	if source.objectFlags&ObjectFlagsReference == 0 || target.objectFlags&ObjectFlagsReference == 0 || !isTypeReferenceWithGenericArguments(source) || !isTypeReferenceWithGenericArguments(target) {\n"
                "		lo := (uint64(source.id)<<32 | uint64(target.id)) * 0x9e3779b97f4a7c15\n"
                "		lo = (lo ^ lo>>32) * 0xbf58476d1ce4e5b9\n"
                "		if intersectionState != 0 {\n"
                "			lo ^= uint64(intersectionState) * 0xff51afd7ed558ccd\n"
                "		}\n"
                "		hi := uint64(source.id) ^ uint64(target.id)*0x85ebca6b ^ uint64(intersectionState)*0xc2b2ae35\n"
                "		return CacheHashKey{Hi: hi, Lo: lo}, false\n"
                "	}\n"
                "	var b keyBuilder\n	var constrained bool\n	{\n")
    checker.sub("ignoreConstraints)\n	} else {\n		b.writeByte('s')\n		b.writeType(source)\n		b.writeType(target)\n	}\n", "ignoreConstraints)\n	}\n")
    checker.body("isTypeReferenceWithGenericArguments", """	if t.objectFlags&ObjectFlagsReference == 0 {
		return false
	}
	d := t.AsTypeReference()
	if d.node != nil {
		return false
	}
	if v := t.variables; v&variablesSeen != 0 && v&variableBits == 0 {
		return false
	}
	for _, a := range d.resolvedTypeArguments {
		if a.flags&TypeFlagsTypeParameter != 0 || isTypeReferenceWithGenericArguments(a) {
			return true
		}
	}
	return false""")
    checker.text += """
var sharedKey keyBuilder

func newKey() *keyBuilder {
	sharedKey.h1, sharedKey.h2 = 0, 0
	return &sharedKey
}
"""
    # The message for a name that is missing depends on the name, and nearly all names are there.
    checker.sub("				c.getCannotFindNameDiagnosticForName(node), !ast.IsWriteOnlyAccess(node), false /*excludeGlobals*/)",
                "				cannotFindNameOfNode, !ast.IsWriteOnlyAccess(node), false /*excludeGlobals*/)")
    checker.sub("	declarationName := name\n	if errorLocation != nil && ast.IsIdentifier(errorLocation)",
                "	if nameNotFoundMessage == cannotFindNameOfNode {\n		nameNotFoundMessage = c.getCannotFindNameDiagnosticForName(errorLocation)\n	}\n"
                "	declarationName := name\n	if errorLocation != nil && ast.IsIdentifier(errorLocation)")
    checker.text += """
// cannotFindNameOfNode stands for the result of getCannotFindNameDiagnosticForName.
var cannotFindNameOfNode = &diagnostics.Message{}
"""
    # Most intersections have two types, and then the names of the first can be looked up in the second.
    checker.sub("	// Collect declaration counts for each property across all constituent types of the intersection.\n",
                """	if types := t.Types(); len(types) == 2 {
		properties := c.getLayoutPropertiesOfType(types[0])
		if len(c.getLayoutPropertiesOfType(types[1])) == 0 {
			return false
		}
		first, second := c.getReducedApparentType(types[0]), c.getReducedApparentType(types[1])
		if names := namesOf(second); names != nil {
			resolved := c.getLazyStateOfType(first) == nil && c.getLazyStateOfType(second) == nil
			near := 0
			for _, prop := range properties {
				i := names.FindNamesakeAt(prop, near)
				if i < 0 {
					continue
				}
				near = i + 1
				if resolved && names.SymbolAt(i) == prop {
					if c.isNeverReducedProperty(prop) {
						return true
					}
				} else if prop := c.getPropertyOfUnionOrIntersectionType(t, prop.Name(), true /*skipObjectFunctionPropertyAugment*/); prop != nil && c.isNeverReducedProperty(prop) {
					return true
				}
			}
			return false
		}
	}
	// Collect declaration counts for each property across all constituent types of the intersection.
""")
    # Every reference to a variable walks up to its function.
    checker.body("Checker.getControlFlowContainer", """	start := node.Parent
	if start == nil {
		return nil
	}
	memo := &c.memos.containers[words.Of(start)*0x9e3779b1>>(32-containerMemoBits)]
	if memo.node == start {
		return memo.container
	}
	return c.getControlFlowContainerSlow(start, memo)""")
    checker.text += """
func (c *Checker) getControlFlowContainerSlow(start *ast.Node, memo *containerMemo) *ast.Node {
	var anchor *ast.Node
	for cur := start; cur != nil; cur = cur.Parent {
		switch cur.Kind {
		case ast.KindModuleBlock, ast.KindSourceFile, ast.KindPropertyDeclaration:
			*memo = containerMemo{node: start, container: cur}
			if anchor != nil {
				c.memos.containers[words.Of(anchor)*0x9e3779b1>>(32-containerMemoBits)] = containerMemo{node: anchor, container: cur}
			}
			return cur
		case ast.KindBlock, ast.KindJsxElement, ast.KindJsxSelfClosingElement, ast.KindCallExpression,
			ast.KindVariableDeclaration, ast.KindExpressionStatement, ast.KindReturnStatement, ast.KindObjectLiteralExpression:
			if cur != start {
				if cm := &c.memos.containers[words.Of(cur)*0x9e3779b1>>(32-containerMemoBits)]; cm.node == cur {
					*memo = containerMemo{node: start, container: cm.container}
					if anchor != nil {
						c.memos.containers[words.Of(anchor)*0x9e3779b1>>(32-containerMemoBits)] = containerMemo{node: anchor, container: cm.container}
					}
					return cm.container
				}
				if anchor == nil {
					anchor = cur
				}
			}
			continue
		case ast.KindPropertyAccessExpression, ast.KindPropertyAssignment, ast.KindVariableDeclarationList,
			ast.KindVariableStatement, ast.KindIfStatement, ast.KindBinaryExpression, ast.KindParenthesizedExpression,
			ast.KindJsxOpeningElement, ast.KindJsxAttribute, ast.KindJsxAttributes, ast.KindJsxExpression, ast.KindJsxFragment,
			ast.KindArrayLiteralExpression, ast.KindElementAccessExpression, ast.KindConditionalExpression,
			ast.KindAsExpression, ast.KindTypeAssertionExpression, ast.KindNonNullExpression,
			ast.KindTemplateExpression, ast.KindTemplateSpan, ast.KindSpreadElement, ast.KindSpreadAssignment,
			ast.KindShorthandPropertyAssignment, ast.KindPrefixUnaryExpression, ast.KindPostfixUnaryExpression,
			ast.KindAwaitExpression, ast.KindNewExpression, ast.KindTaggedTemplateExpression, ast.KindTypeOfExpression,
			ast.KindSwitchStatement, ast.KindCaseClause, ast.KindDefaultClause, ast.KindForStatement,
			ast.KindForOfStatement, ast.KindForInStatement, ast.KindWhileStatement, ast.KindTryStatement, ast.KindCatchClause:
			continue
		}
		if ast.IsFunctionLike(cur) && ast.GetImmediatelyInvokedFunctionExpression(cur) == nil {
			*memo = containerMemo{node: start, container: cur}
			if anchor != nil {
				c.memos.containers[words.Of(anchor)*0x9e3779b1>>(32-containerMemoBits)] = containerMemo{node: anchor, container: cur}
			}
			return cur
		}
	}
	*memo = containerMemo{node: start, container: nil}
	return nil
}
"""
    # Most types are normal already, and most class and interface types have no single base that is the same.
    checker.sub("func (c *Checker) getNormalizedType(t *Type, writing bool) *Type {\n", """func (c *Checker) getNormalizedType(t *Type, writing bool) *Type {
	if t.flags&(TypeFlagsFreshable|TypeFlagsUnionOrIntersection|TypeFlagsSubstitution|TypeFlagsSimplifiable) == 0 && t.objectFlags&ObjectFlagsReference == 0 {
		return t
	}
""")
    f["checker/types.go"].sub("	ObjectFlagsNoOuterTypeParameters       = 1 << 30",
                              "	ObjectFlagsHasIdenticalBaseType        = 1 << 31 // getSingleBaseForNonAugmentingSubtype has a result\n	ObjectFlagsNoOuterTypeParameters       = 1 << 30")
    checker.sub("""	key := CachedTypeKey{kind: CachedTypeKindEquivalentBaseType, typeId: t.id}
	if t.objectFlags&ObjectFlagsIdenticalBaseTypeCalculated != 0 {
""", """	if t.objectFlags&(ObjectFlagsIdenticalBaseTypeCalculated|ObjectFlagsHasIdenticalBaseType) == ObjectFlagsIdenticalBaseTypeCalculated {
		return nil
	}
	key := CachedTypeKey{kind: CachedTypeKindEquivalentBaseType, typeId: t.id}
	if t.objectFlags&ObjectFlagsIdenticalBaseTypeCalculated != 0 {
""")
    checker.sub("	c.cachedTypes[key] = instantiatedBase\n	return instantiatedBase\n",
                "	if instantiatedBase != nil {\n		t.objectFlags |= ObjectFlagsHasIdenticalBaseType\n		c.cachedTypes[key] = instantiatedBase\n	}\n	return instantiatedBase\n")
    # Most strings that are compared with a template do not even start and end like it.
    f["checker/relater.go"].sub("	case source.flags&TypeFlagsStringLiteral != 0:\n		return c.inferFromLiteralPartsToTemplateLiteral([]string{getStringLiteralValue(source)}, nil, target)\n",
                                """	case source.flags&TypeFlagsStringLiteral != 0:
		text, first, last := getStringLiteralValue(source), target.texts[0], target.texts[len(target.texts)-1]
		if len(text) < len(first)+len(last) || !strings.HasPrefix(text, first) || !strings.HasSuffix(text, last) {
			return nil
		}
		return c.inferFromLiteralPartsToTemplateLiteral([]string{text}, nil, target)
""")
    f["checker/relater.go"].sub("sourceProp := r.c.getPropertyOfType(source, name)", """var sourceProp *ast.Symbol
			if sameSource != nil {
				if s := sameSource.getPropertyAt(i); s != nil && r.c.symbolIsValue(s) {
					sourceProp = s
				} else {
					sourceProp = r.c.getNamesakeOfApparentType(apparentSource, targetProp)
				}
			} else {
				sourceProp = r.c.getNamesakeOfApparentType(apparentSource, targetProp)
			}""")
    f["checker/relater.go"].sub("r.c.getPropertyOfType(t, sourceProperty.Name())", "r.c.getNamesakeOfType(t, sourceProperty)")
    f["checker/relater.go"].sub("r.c.getPropertyOfObjectType(target, sourceProp.Name())", "r.c.getNamesakeOfObjectType(target, sourceProp)", 2)
    f["checker/types.go"].sub("t.checker.getPropertyOfType(lazy.baseTypes[baseIndex], symbol.Name())", "t.checker.getNamesakeOfType(lazy.baseTypes[baseIndex], symbol)")
    # A pointer receiver would give the variable of each step of a flow analysis a place in memory.
    f["checker/flow.go"].sub("func (ft *FlowType) isNil()", "func (ft FlowType) isNil()")
    # At most as many mappers are active as instantiations can be nested, so they need no slices.
    f["checker/checker.go"].regex(r"^	activeMappers +\[\]\*TypeMapper\n	activeTypeMappersCaches +\[\]clearableMap\[\*Type\]\n",
                                  "	activeMappers                               [100]*TypeMapper\n"
                                  "	activeTypeMappersCaches                     [100]clearableMap[*Type]\n"
                                  "	activeTypeIdCaches                          [100]idClearableMap\n"
                                  "	activeMapperCount                           int\n"
                                  "	activeMapperMask                            uint64\n")
    f["checker/checker.go"].body("Checker.pushActiveMapper", """	c.activeMappers[c.activeMapperCount] = mapper
	c.activeMapperCount++
	c.activeMapperMask |= uint64(1) << ((words.Of(mapper) * 0x9e3779b1) >> 26)""")
    f["checker/checker.go"].body("Checker.popActiveMapper", """	n := c.activeMapperCount - 1
	c.activeMapperCount = n
	if n == 0 {
		c.activeMapperMask = 0
	}
	if c.activeTypeMappersCaches[n].count != 0 {
		c.activeTypeMappersCaches[n].clear()
	}
	if c.activeTypeIdCaches[n].count != 0 {
		c.activeTypeIdCaches[n].clear()
	}""")
    f["checker/checker.go"].body("Checker.findActiveMapper", """	n := c.activeMapperCount
	if n == 0 {
		return -1
	}
	if c.activeMappers[n-1] == mapper {
		return n - 1
	}
	if n == 1 || c.activeMapperMask&(uint64(1)<<((words.Of(mapper)*0x9e3779b1)>>26)) == 0 {
		return -1
	}
	for i := n - 2; i >= 0; i-- {
		if c.activeMappers[i] == mapper {
			return i
		}
	}
	return -1""")
    f["checker/checker.go"].body("Checker.clearActiveMapperCaches", """	for i := range c.activeMapperCount {
		if c.activeTypeMappersCaches[i].count != 0 {
			c.activeTypeMappersCaches[i].clear()
		}
		if c.activeTypeIdCaches[i].count != 0 {
			c.activeTypeIdCaches[i].clear()
		}
	}""")
    # Comments are a large part of declaration files, so look through them eight bytes at a time.
    scanner = f["scanner/scanner.go"]
    scanner.sub("""func (s *Scanner) Scan() ast.Kind {
	s.fullStartPos = s.pos
	s.tokenFlags = ast.TokenFlagsNone
	for {""", """func (s *Scanner) Scan() ast.Kind {
	s.fullStartPos = s.pos
	s.tokenFlags = ast.TokenFlagsNone
	if !s.skipTrivia {
		return s.scanSlow(s.pos)
	}
	text := s.text
	pos := s.pos
	end := s.end
	for pos < end {
		b := text[pos]
		if b <= ' ' {
			if b == ' ' {
				pos++
				for pos < end && text[pos] == ' ' {
					pos++
				}
				continue
			}
			if b == '\\n' || b == '\\r' {
				s.tokenFlags |= ast.TokenFlagsPrecedingLineBreak
				pos++
				for pos+8 <= end && textscan.WordAt(text, pos) == 0x2020202020202020 {
					pos += 8
				}
				for pos < end {
					b = text[pos]
					if b == ' ' || (b >= '\\t' && b <= '\\r') {
						pos++
					} else {
						break
					}
				}
				continue
			}
			if b == '\\t' {
				pos++
				continue
			}
			return s.scanSlow(pos)
		}
		if fast := scanFastToken[b]; fast != 0 {
			if fast != ast.KindIdentifier {
				s.tokenStart = pos
				s.pos = pos + 1
				s.token = fast
				return fast
			}
			if pos+9 <= end {
				w := textscan.WordAt(text, pos+1)
				if k := textscan.IdentFastK(w); uint(k) < 8 {
					p := pos + 1 + k
					s.tokenStart = pos
					s.pos = p
					if k > 0 && b-'a' <= 'z'-'a' {
						x := uint32(k+1) | uint32(b)<<8 | uint32(byte(w))<<16 | uint32(byte(w>>(uint((k-1)*8)&63)))<<24
						entry := &keywordTable[uint8((x*keywordHashMultiplier)>>24)]
						if entry.key == x && (k <= 2 || uint32(b)|uint32(w)<<8 == uint32(entry.w0) && (k == 3 || uint32(w>>(uint((k-4)*8)&63)) == entry.w1)) {
							s.tokenValue = entry.text
							kind := entry.kind
							s.token = kind
							return kind
						}
					}
					s.tokenValue = text[pos:p]
					s.token = ast.KindIdentifier
					return ast.KindIdentifier
				} else if k == 8 {
					return s.scanIdentLongAt(pos)
				} else if k < 0 {
					return s.scanSlow(pos)
				}
			}
			return s.scanIdentLongSlow(pos)
		}
		if b == '"' || b == '\\'' {
			return s.scanFastStringSlow(pos)
		}
		if b == '/' {
			return s.skipCommentAndScanSlow(pos)
		}
		return s.scanPunct(pos)
	}
	return s.scanSlow(pos)
}

func (s *Scanner) skipCommentAndScanSlow(pos int) ast.Kind {
	nextPos := s.skipCommentSlow(pos)
	if nextPos < 0 {
		return s.scanSlow(pos)
	}
	text := s.text
	end := s.end
	pos = nextPos
	for pos < end {
		b := text[pos]
		if b <= ' ' {
			if b == ' ' || b == '\\t' {
				pos++
				continue
			}
			if b == '\\n' || b == '\\r' {
				s.tokenFlags |= ast.TokenFlagsPrecedingLineBreak
				pos++
				continue
			}
			return s.scanSlow(pos)
		}
		if b == '/' {
			if np := s.skipCommentSlow(pos); np >= 0 {
				pos = np
				continue
			}
			return s.scanSlow(pos)
		}
		if fast := scanFastToken[b]; fast != 0 {
			if fast != ast.KindIdentifier {
				s.tokenStart = pos
				s.pos = pos + 1
				s.token = fast
				return fast
			}
			if pos+9 <= end {
				w := textscan.WordAt(text, pos+1)
				if k := textscan.IdentFastK(w); uint(k) < 8 {
					p := pos + 1 + k
					s.tokenStart = pos
					s.pos = p
					if k > 0 && b-'a' <= 'z'-'a' {
						x := uint32(k+1) | uint32(b)<<8 | uint32(byte(w))<<16 | uint32(byte(w>>(uint((k-1)*8)&63)))<<24
						entry := &keywordTable[uint8((x*keywordHashMultiplier)>>24)]
						if entry.key == x && (k <= 2 || uint32(b)|uint32(w)<<8 == uint32(entry.w0) && (k == 3 || uint32(w>>(uint((k-4)*8)&63)) == entry.w1)) {
							s.tokenValue = entry.text
							kind := entry.kind
							s.token = kind
							return kind
						}
					}
					s.tokenValue = text[pos:p]
					s.token = ast.KindIdentifier
					return ast.KindIdentifier
				} else if k == 8 {
					return s.scanIdentLongAt(pos)
				} else if k < 0 {
					return s.scanSlow(pos)
				}
			}
			return s.scanIdentLongSlow(pos)
		}
		return s.scanSlow(pos)
	}
	return s.scanSlow(pos)
}

func (s *Scanner) skipCommentSlow(pos int) int {
	text := s.text
	end := s.end
	if pos+1 >= end {
		return -1
	}
	next := text[pos+1]
	if next == '/' {
		p := pos + 2 + textscan.Until3(text[pos+2:end], '\\n', '\\r', '\\r')
		if p < end && text[p] != '\\n' && text[p] != '\\r' {
			return -1
		}
		dp := pos + 2
		for dp < p && text[dp] == '/' {
			dp++
		}
		for dp < p && (text[dp] == ' ' || text[dp] == '\\t') {
			dp++
		}
		if dp < p && text[dp] == '@' {
			return -1
		}
		return p
	}
	if next == '*' {
		bodyStart := pos + 2
		if size := textscan.CommentEnd(text[bodyStart:end]); size >= 0 {
			isJSDoc := bodyStart < end && text[bodyStart] == '*' && (bodyStart+1 >= end || text[bodyStart+1] != '/')
			if isJSDoc && !s.skipJSDocTags {
				return -1
			}
			lastLineStart := pos
			if start := textscan.LastLineStart(text[bodyStart : bodyStart+size]); start > 0 {
				lastLineStart = bodyStart + start
			}
			p := bodyStart + size + 2
			dp := lastLineStart
			for dp < p && (text[dp] == ' ' || text[dp] == '\\t') {
				dp++
			}
			for dp < p && (text[dp] == '/' || text[dp] == '*') {
				dp++
			}
			for dp < p && (text[dp] == ' ' || text[dp] == '\\t') {
				dp++
			}
			if dp < p && text[dp] == '@' {
				return -1
			}
			if lastLineStart != pos {
				s.tokenFlags |= ast.TokenFlagsPrecedingLineBreak
			}
			if isJSDoc {
				s.tokenFlags |= ast.TokenFlagsPrecedingJSDocComment
			}
			return p
		}
	}
	return -1
}

func (s *Scanner) scanIdentLongAt(pos int) ast.Kind {
	text := s.text
	end := s.end
	var p int
	if pos+17 <= end {
		k2 := textscan.IdentFastK(textscan.WordAt(text, pos+9))
		if uint(k2) < 8 {
			p = pos + 9 + k2
		} else if k2 < 0 {
			return s.scanSlow(pos)
		} else if k2 == 8 {
			p = textscan.IdentifierEndAt(text, pos+17, end)
			if p < 0 {
				return s.scanSlow(pos)
			}
		} else {
			p = textscan.IdentifierEndAt(text, pos+9, end)
			if p < 0 {
				return s.scanSlow(pos)
			}
		}
	} else {
		p = textscan.IdentifierEndAt(text, pos+9, end)
		if p < 0 {
			return s.scanSlow(pos)
		}
	}
	s.tokenStart = pos
	s.pos = p
	size := p - pos
	if size <= 11 {
		b := text[pos]
		if b-'a' <= 'z'-'a' {
			x := uint32(size) | uint32(b)<<8 | uint32(text[pos+1])<<16 | uint32(text[p-1])<<24
			entry := &keywordTable[uint8((x*keywordHashMultiplier)>>24)]
			if entry.key == x && textscan.WordAt(text, pos) == entry.w0 && textscan.HalfAt(text, p-4) == entry.w1 {
				s.tokenValue = entry.text
				s.token = entry.kind
				return entry.kind
			}
		}
	}
	s.tokenValue = text[pos:p]
	s.token = ast.KindIdentifier
	return ast.KindIdentifier
}

func (s *Scanner) scanIdentLongSlow(pos int) ast.Kind {
	text := s.text
	end := s.end
	p := textscan.IdentifierEndAt(text, pos+1, end)
	if p < 0 {
		return s.scanSlow(pos)
	}
	s.tokenStart = pos
	s.pos = p
	size := p - pos
	if uint(size-2) <= 9 {
		b := text[pos]
		if b-'a' <= 'z'-'a' {
			x := uint32(size) | uint32(b)<<8 | uint32(text[pos+1])<<16 | uint32(text[p-1])<<24
			entry := &keywordTable[uint8((x*keywordHashMultiplier)>>24)]
			if entry.key == x && (size <= 3 || (size <= 8 && textscan.HalfAt(text, pos) == uint32(entry.w0) && textscan.HalfAt(text, p-4) == entry.w1) || (size > 8 && textscan.WordAt(text, pos) == entry.w0 && textscan.HalfAt(text, p-4) == entry.w1)) {
				s.tokenValue = entry.text
				s.token = entry.kind
				return entry.kind
			}
		}
	}
	s.tokenValue = text[pos:p]
	s.token = ast.KindIdentifier
	return ast.KindIdentifier
}

func (s *Scanner) scanFastStringSlow(pos int) ast.Kind {
	text := s.text
	end := s.end
	b := text[pos]
	p := pos + 1 + textscan.StringEndAt(text, pos+1, end, b)
	if p < end && text[p] == b {
		s.tokenStart = pos
		s.pos = p + 1
		if b == '\\'' {
			s.tokenFlags |= ast.TokenFlagsSingleQuote
		}
		s.tokenValue = text[pos+1 : p]
		s.token = ast.KindStringLiteral
		return ast.KindStringLiteral
	}
	return s.scanSlow(pos)
}

func (s *Scanner) scanPunct(pos int) ast.Kind {
	text := s.text
	end := s.end
	b := text[pos]
	switch b {
	case '=':
		if pos+1 < end {
			next := text[pos+1]
			if next == '>' {
				s.tokenStart = pos
				s.pos = pos + 2
				s.token = ast.KindEqualsGreaterThanToken
				return ast.KindEqualsGreaterThanToken
			}
			if next != '=' {
				s.tokenStart = pos
				s.pos = pos + 1
				s.token = ast.KindEqualsToken
				return ast.KindEqualsToken
			}
		} else {
			s.tokenStart = pos
			s.pos = pos + 1
			s.token = ast.KindEqualsToken
			return ast.KindEqualsToken
		}
	case '?':
		if pos+1 >= end || (text[pos+1] != '?' && text[pos+1] != '.') {
			s.tokenStart = pos
			s.pos = pos + 1
			s.token = ast.KindQuestionToken
			return ast.KindQuestionToken
		}
	case '|':
		if pos+1 >= end || (text[pos+1] != '|' && text[pos+1] != '=') {
			s.tokenStart = pos
			s.pos = pos + 1
			s.token = ast.KindBarToken
			return ast.KindBarToken
		}
	case '&':
		if pos+1 >= end || (text[pos+1] != '&' && text[pos+1] != '=') {
			s.tokenStart = pos
			s.pos = pos + 1
			s.token = ast.KindAmpersandToken
			return ast.KindAmpersandToken
		}
	case '<':
		if pos+1 >= end || (text[pos+1] != '<' && text[pos+1] != '=' && text[pos+1] != '/') {
			s.tokenStart = pos
			s.pos = pos + 1
			s.token = ast.KindLessThanToken
			return ast.KindLessThanToken
		}
	case '>':
		if pos+1 >= end || (text[pos+1] != '>' && text[pos+1] != '=') {
			s.tokenStart = pos
			s.pos = pos + 1
			s.token = ast.KindGreaterThanToken
			return ast.KindGreaterThanToken
		}
	case '.':
		if pos+1 < end {
			next := text[pos+1]
			if next != '.' && (next < '0' || next > '9') {
				s.tokenStart = pos
				s.pos = pos + 1
				s.token = ast.KindDotToken
				return ast.KindDotToken
			}
		} else {
			s.tokenStart = pos
			s.pos = pos + 1
			s.token = ast.KindDotToken
			return ast.KindDotToken
		}
	case '0':
		if pos+1 >= end {
			s.tokenStart = pos
			s.pos = pos + 1
			s.tokenValue = text[pos : pos+1]
			s.token = ast.KindNumericLiteral
			return ast.KindNumericLiteral
		}
		next := text[pos+1]
		if next < 0x80 && (next < '0' || next > '9') && next != '.' && next != '_' && next != '\\\\' && next != '$' && (next|0x20 < 'a' || next|0x20 > 'z') {
			s.tokenStart = pos
			s.pos = pos + 1
			s.tokenValue = text[pos : pos+1]
			s.token = ast.KindNumericLiteral
			return ast.KindNumericLiteral
		}
	case '1', '2', '3', '4', '5', '6', '7', '8', '9':
		p := pos + 1
		for p < end && text[p] >= '0' && text[p] <= '9' {
			p++
		}
		if p-pos <= 15 && (p >= end || (text[p] < 0x80 && text[p] != '.' && text[p] != '_' && text[p] != '\\\\' && text[p] != '$' && (text[p]|0x20 < 'a' || text[p]|0x20 > 'z'))) {
			s.tokenStart = pos
			s.pos = p
			s.tokenValue = text[pos:p]
			s.token = ast.KindNumericLiteral
			return ast.KindNumericLiteral
		}
	case '!':
		if pos+1 >= end || text[pos+1] != '=' {
			s.tokenStart = pos
			s.pos = pos + 1
			s.token = ast.KindExclamationToken
			return ast.KindExclamationToken
		}
	case '+':
		if pos+1 >= end || (text[pos+1] != '+' && text[pos+1] != '=') {
			s.tokenStart = pos
			s.pos = pos + 1
			s.token = ast.KindPlusToken
			return ast.KindPlusToken
		}
	case '-':
		if pos+1 >= end || (text[pos+1] != '-' && text[pos+1] != '=') {
			s.tokenStart = pos
			s.pos = pos + 1
			s.token = ast.KindMinusToken
			return ast.KindMinusToken
		}
	case '*':
		if s.skipJSDocLeadingAsterisks == 0 && (pos+1 >= end || (text[pos+1] != '*' && text[pos+1] != '=')) {
			s.tokenStart = pos
			s.pos = pos + 1
			s.token = ast.KindAsteriskToken
			return ast.KindAsteriskToken
		}
	}
	return s.scanSlow(pos)
}

func (s *Scanner) scanSlow(pos int) ast.Kind {
	s.pos = pos
	if s.skipTrivia {
		text := s.text
		end := s.end
		for pos < end {
			b := text[pos]
			if b <= ' ' {
				if b == ' ' {
					pos += 1 + textscan.SkipSpaces(text[pos+1:end])
					continue
				}
				if b == '\\n' || b == '\\r' {
					s.tokenFlags |= ast.TokenFlagsPrecedingLineBreak
					pos++
					for pos < end {
						b = text[pos]
						if b == ' ' {
							pos += 1 + textscan.SkipSpaces(text[pos+1:end])
						} else if b >= '\\t' && b <= '\\r' {
							pos++
						} else {
							break
						}
					}
					continue
				}
				if b == '\\t' {
					pos++
					continue
				}
				break
			}
			if b == '/' {
				if pos+1 < end {
					next := text[pos+1]
					if next == '/' {
						commentStart := pos
						pos += 2
						for {
							pos += textscan.Until3(text[pos:end], '\\n', '\\r', '\\r')
							if pos >= end || text[pos] == '\\n' || text[pos] == '\\r' {
								break
							}
							s.pos = pos
							ch1, size := s.charAndSize()
							if size == 0 || stringutil.IsLineBreak(ch1) {
								break
							}
							pos += size
						}
						dp := commentStart + 2
						for dp < pos && text[dp] == '/' {
							dp++
						}
						for dp < pos && (text[dp] == ' ' || text[dp] == '\\t') {
							dp++
						}
						if dp < pos && text[dp] == '@' {
							s.processCommentDirective(commentStart, pos, false)
						}
						continue
					}
					if next == '*' {
						commentStart := pos
						bodyStart := pos + 2
						if size := textscan.CommentEnd(text[bodyStart:end]); size >= 0 {
							isJSDoc := bodyStart < end && text[bodyStart] == '*' && (bodyStart+1 >= end || text[bodyStart+1] != '/')
							lastLineStart := commentStart
							if start := textscan.LastLineStart(text[bodyStart : bodyStart+size]); start > 0 {
								lastLineStart = bodyStart + start
								s.tokenFlags |= ast.TokenFlagsPrecedingLineBreak
							}
							pos = bodyStart + size + 2
							if isJSDoc {
								s.tokenFlags |= ast.TokenFlagsPrecedingJSDocComment
								if !s.skipJSDocTags {
									s.scanJSDocCommentForTags(text[commentStart:pos])
								}
							}
							dp := lastLineStart
							for dp < pos && (text[dp] == ' ' || text[dp] == '\\t') {
								dp++
							}
							for dp < pos && (text[dp] == '/' || text[dp] == '*') {
								dp++
							}
							for dp < pos && (text[dp] == ' ' || text[dp] == '\\t') {
								dp++
							}
							if dp < pos && text[dp] == '@' {
								s.processCommentDirective(lastLineStart, pos, true)
							}
							continue
						}
						break
					}
					if next != '=' {
						s.tokenStart = pos
						s.pos = pos + 1
						s.token = ast.KindSlashToken
						return ast.KindSlashToken
					}
				} else {
					s.tokenStart = pos
					s.pos = pos + 1
					s.token = ast.KindSlashToken
					return ast.KindSlashToken
				}
			} else if b == '"' || b == '\\'' {
				rest := text[pos+1 : end]
				size := textscan.StringEnd(rest, b)
				if size < len(rest) && rest[size] == b {
					if b == '\\'' {
						s.tokenFlags |= ast.TokenFlagsSingleQuote
					}
					s.tokenStart = pos
					s.pos = pos + 1 + size + 1
					s.tokenValue = rest[:size]
					s.token = ast.KindStringLiteral
					return ast.KindStringLiteral
				}
			}
			break
		}
		s.pos = pos
	}
	for {""")
    scanner.text += """
var scanFastToken = func() [256]ast.Kind {
	var t [256]ast.Kind
	for c := byte('a'); c <= 'z'; c++ {
		t[c] = ast.KindIdentifier
	}
	for c := byte('A'); c <= 'Z'; c++ {
		t[c] = ast.KindIdentifier
	}
	t['_'] = ast.KindIdentifier
	t['$'] = ast.KindIdentifier
	t[';'] = ast.KindSemicolonToken
	t[','] = ast.KindCommaToken
	t['('] = ast.KindOpenParenToken
	t[')'] = ast.KindCloseParenToken
	t['{'] = ast.KindOpenBraceToken
	t['}'] = ast.KindCloseBraceToken
	t['['] = ast.KindOpenBracketToken
	t[']'] = ast.KindCloseBracketToken
	t[':'] = ast.KindColonToken
	t['@'] = ast.KindAtToken
	t['~'] = ast.KindTildeToken
	return t
}()

func (s *Scanner) HasAnyUnicodeEscape() bool {
	return s.tokenFlags&(ast.TokenFlagsUnicodeEscape|ast.TokenFlagsExtendedUnicodeEscape) != 0
}
"""
    f["parser/parser.go"].sub(
        "	if ast.IsKeyword(p.token) && (p.scanner.HasUnicodeEscape() || p.scanner.HasExtendedUnicodeEscape()) {",
        "	if p.scanner.HasAnyUnicodeEscape() && ast.IsKeyword(p.token) {",
    )
    scanner.sub("""	// Fast path for simple strings without escape sequences.
	strLen := strings.IndexByte(s.text[s.pos:], byte(quote))
	if strLen == 0 {
		s.pos++
		return ""
	}
	if strLen > 0 {
		str := s.text[s.pos : s.pos+strLen]
		if jsxAttributeString ||
			strings.IndexByte(str, '\\\\') < 0 && strings.IndexByte(str, '\\r') < 0 && strings.IndexByte(str, '\\n') < 0 {
			s.pos += strLen + 1
			return str
		}
	}""", """	// Fast path for simple strings without escape sequences.
	if !jsxAttributeString {
		rest := s.text[s.pos:s.end]
		strLen := textscan.StringEnd(rest, byte(quote))
		if strLen < len(rest) && rest[strLen] == byte(quote) {
			s.pos += strLen + 1
			return rest[:strLen]
		}
	} else {
		strLen := strings.IndexByte(s.text[s.pos:], byte(quote))
		if strLen >= 0 {
			str := s.text[s.pos : s.pos+strLen]
			s.pos += strLen + 1
			return str
		}
	}""")
    scanner.sub('	"github.com/microsoft/TypeScript/tsc/internal/jsnum"\n',
                '	"github.com/microsoft/TypeScript/tsc/internal/goosert/textscan"\n	"github.com/microsoft/TypeScript/tsc/internal/jsnum"\n')
    scanner.sub("""					s.scanASCIIWhile(func(b byte) bool {
						return b != '\\n' && b != '\\r'
					})
""", "					s.pos += textscan.Until3(s.text[s.pos:s.end], '\\n', '\\r', '\\r')\n")
    scanner.sub("""				lastLineStart := s.tokenStart
				for {
""", """				lastLineStart := s.tokenStart
				if size := textscan.CommentEnd(s.text[s.pos:s.end]); size >= 0 {
					if start := textscan.LastLineStart(s.text[s.pos : s.pos+size]); start > 0 {
						lastLineStart = s.pos + start
						s.tokenFlags |= ast.TokenFlagsPrecedingLineBreak
					}
					s.pos += size + 2
					commentClosed = true
				}
				for !commentClosed {
""")
    scanner.sub("""					s.scanASCIIWhile(func(b byte) bool {
						return b != '*' && b != '\\n' && b != '\\r'
					})
""", "					s.pos += textscan.Until3(s.text[s.pos:s.end], '*', '\\n', '\\r')\n")
    scanner.sub("""		s.scanASCIIWhile(func(b byte) bool {
			return isASCIIIdentifierPart[b]
		})
""", "		s.pos += textscan.IdentifierEnd(s.text[s.pos:s.end])\n")
    # Most tokens are short names or follow one space, so these are read without storing the position in between.
    scanner.sub("""		s.pos++
		s.pos += textscan.IdentifierEnd(s.text[s.pos:s.end])
		ch = s.char()
		if ch < utf8.RuneSelf && ch != '\\\\' {
			s.tokenValue = s.text[start:s.pos]
			return true
		}
		s.pos = identifierStart
""", """		rest := s.text[identifierStart:s.end]
		size := textscan.IdentifierEnd(rest)
		if size == len(rest) || rest[size] < utf8.RuneSelf && rest[size] != '\\\\' {
			s.pos = identifierStart + size
			s.tokenValue = s.text[start:s.pos]
			return true
		}
""")
    scanner.sub("""		default:
			if ch < 0 {
				s.token = ast.KindEndOfFile
				break
			}
""", """		default:
			if ch < 0 {
				s.token = ast.KindEndOfFile
				break
			}
			if stringutil.IsASCIILetter(ch) || ch == '_' || ch == '$' {
				rest := s.text[s.tokenStart:s.end]
				size := textscan.IdentifierEnd(rest)
				if size == len(rest) || rest[size] < utf8.RuneSelf && rest[size] != '\\\\' {
					s.pos = s.tokenStart + size
					s.tokenValue = rest[:size]
					s.token = GetIdentifierToken(rest[:size])
					break
				}
			}
""")
    scanner.sub("	for ch, size := s.charAndSize(); s.pos < len(s.text) && !stringutil.IsLineBreak(ch) && ch != '`'; ch, size = s.charAndSize() {\n",
                """	for {
		s.pos += textscan.UntilJSDocMark(s.text[s.pos:])
		ch, size := s.charAndSize()
		if s.pos >= len(s.text) || stringutil.IsLineBreak(ch) || ch == '`' {
			break
		}
""")
    scanner.sub("	skipTrivia      bool\n", "	skipTrivia      bool\n	skipJSDocTags   bool\n")
    scanner.sub("					s.scanJSDocCommentForTags(s.text[s.tokenStart:s.pos])\n",
                "					if !s.skipJSDocTags {\n						s.scanJSDocCommentForTags(s.text[s.tokenStart:s.pos])\n					}\n")
    scanner.text += "\nfunc (s *Scanner) SetSkipJSDocTags(skip bool) { s.skipJSDocTags = skip }\n"
    # Most tags are none of the ones to look for, which their first letter tells.
    scanner.sub("""		commentText = commentText[i+1:]
""", """		commentText = commentText[i+1:]
		if commentText == "" || commentText[0] != 'd' && commentText[0] != 's' && commentText[0] != 'l' {
			continue
		}
""")
    # Few tokens are modifiers, and only those need the state of the parser to return to.
    f["parser/parser.go"].body("Parser.parseContextualModifier", """	if p.token != t {
		return false
	}
	state := p.mark()
	if p.nextTokenCanFollowModifier() {
		return true
	}
	p.rewind(state)
	return false""")
    f["parser/parser.go"].body("Parser.parseAnyContextualModifier", """	if !ast.IsModifierKind(p.token) {
		return false
	}
	state := p.mark()
	if p.nextTokenCanFollowModifier() {
		return true
	}
	p.rewind(state)
	return false""")
    # Both words have a rare letter in the third place.
    f["ast/utilities.go"].body("findImportOrRequire", """	index = max(start, 0)
	for index+2 < len(text) {
		next := strings.IndexAny(text[index+2:], "pq")
		if next < 0 {
			break
		}
		index += next
		if text[index+2] == 'p' {
			if strings.HasPrefix(text[index:], "import") {
				return index, 6
			}
		} else if strings.HasPrefix(text[index:], "require") {
			return index, 7
		}
		index++
	}
	return -1, 0""")
    f["tspath/path.go"].body("ToFileNameLowerCase", """	const IWithDot = '\\u0130'
	if lower, ok := textscan.LowerASCII(fileName); ok {
		return lower
	}
	return strings.Map(func(r rune) rune {
		if r == IWithDot {
			return r
		}
		return unicode.ToLower(r)
	}, fileName)""")
    # Every path that module resolution makes goes through this.
    f["tspath/path.go"].sub('	"github.com/microsoft/TypeScript/tsc/internal/stringutil"\n',
                            '	"github.com/microsoft/TypeScript/tsc/internal/goosert/textscan"\n	"github.com/microsoft/TypeScript/tsc/internal/stringutil"\n')
    f["tspath/path.go"].body("hasRelativePathSegment", """	if p == "" {
		return false
	}
	if startsWithRelativeSegment(p) {
		return true
	}
	for {
		i := textscan.SlashBeforeSlashOrDot(p)
		if i < 0 {
			return false
		}
		p = p[i+1:]
		if p[0] == '/' || startsWithRelativeSegment(p) {
			return true
		}
	}""")
    f["tspath/extension.go"].sub("func TryGetExtensionFromPath(p string) string {\n", """func TryGetExtensionFromPath(p string) string {
	if strings.IndexByte(p[max(0, len(p)-len(ExtensionJson)):], '.') < 0 {
		return ""
	}
""")
    f["tspath/rooted_path.go"].body("lastDirectorySeparator", "	return strings.LastIndexByte(path, DirectorySeparator)")
    # Most paths are absolute, and most names are joined to them as they are. These answer that with one look at the name.
    rooted = f["tspath/rooted_path.go"]
    rooted.sub('import (\n', 'import (\n	"github.com/microsoft/TypeScript/tsc/internal/goosert/textscan"\n')
    rooted.sub("func hasURLRoot(path string) bool {\n", "func hasURLRoot(path string) bool {\n	if path != \"\" && path[0] == '/' {\n		return false\n	}\n")
    for name, result in ("ResolveFile", "RootedFilePath"), ("ResolveDirectory", "RootedDirectoryPath"):
        rooted.sub(f"func (d RootedDirectoryPath) {name}(path string) {result} {{\n", f"""func (d RootedDirectoryPath) {name}(path string) {result} {{
	if joined := joinPlainPath(d.AsString(), path); joined != "" {{
		return {result}(joined)
	}}
""")
    rooted.sub("""	validateFileNameSuffix(s.AsString(), suffix)
	result := s.AsString() + suffix
""", """	if name := s.AsString(); len(name) > 1 && len(suffix) > 1 && name[0] == '/' && suffix[0] == '.' &&
		name[len(name)-1] != '/' && name[len(name)-1] != '.' && textscan.IsPlainRelativePath(suffix[1:]) && strings.IndexByte(suffix, '/') < 0 {
		return RootedFilePath(name + suffix)
	}
	validateFileNameSuffix(s.AsString(), suffix)
	result := s.AsString() + suffix
""")
    rooted.text += """
// joinPlainPath joins a normalized directory that starts with one slash and a path of plain names, after any "./" and
// "../" in front. It returns "" if either is something else.
func joinPlainPath(directory string, path string) string {
	if directory == "" || directory[0] != '/' || len(directory) > 1 && directory[1] == '/' {
		return ""
	}
	for len(path) > 2 && path[0] == '.' {
		if path[1] == '/' {
			path = path[2:]
		} else if path[1] == '.' && path[2] == '/' && len(directory) > 1 {
			directory = directory[:max(1, strings.LastIndexByte(directory, '/'))]
			path = path[3:]
		} else {
			break
		}
	}
	if !textscan.IsPlainRelativePath(path) {
		return ""
	}
	if len(directory) == 1 {
		return directory + path
	}
	return directory + "/" + path
}
"""
    # goosert/fmt finds the text of a path through this method.
    f["tspath/path.go"].text += '''
// startsWithRelativeSegment reports whether p is "." or "..", or starts with one of these and a slash.
func startsWithRelativeSegment(p string) bool {
	if p[0] != '.' {
		return false
	}
	if len(p) > 1 && p[1] == '.' {
		return len(p) == 2 || p[2] == '/'
	}
	return len(p) == 1 || p[1] == '/'
}

func (p RootedPath) String() string          { return string(p) }
func (p RootedFilePath) String() string      { return string(p) }
func (p RootedDirectoryPath) String() string { return string(p) }
'''

    f["spanmap/spanmap.go"].drop("Unmarshal", "SpanMap.Marshal")
    f["jsnum/string.go"].sub('''	b, _ := json.Marshal(float64(n))
	return string(b)
''', '''	return string(json.AppendNumber(nil, float64(n)))
''')
    f["jsnum/string.go"].sub("f, _ := bi.Float64()", "f := bi.Float64()")
    f["jsnum/jsnum.go"].sub("result, _ := new(big.Float).SetPrec(256).SetInt(ri).Float64()", "result := ri.Float64()")
    f["jsnum/jsnum.go"].sub("big.NewInt(int64(e)), nil)", "big.NewInt(int64(e)))")

    version = f["semver/version.go"]
    version.regex(r"^var versionRegexp = .*\n", "")
    version.regex(r"^var \(\n(?:\t\w+ += regexp\..*\n)+\)\n", "", 2)
    version.regex(r"^var numericIdentifierRegExp = .*\n", "")
    version.sub("numericIdentifierRegExp.MatchString(", "isNumericIdentifier(", 2)
    version.sub('''	match := versionRegexp.FindStringSubmatch(text)
	if match == nil {''', '''	match, ok := matchVersion(text, false)
	if !ok {''')
    version.sub("!prereleaseRegexp.MatchString(prereleaseStr)", "!everyPart(prereleaseStr, isPrereleasePart)")
    version.sub("!buildRegExp.MatchString(buildStr)", "!everyPart(buildStr, isIdentifier)")
    ranges = f["semver/version_range.go"]
    ranges.regex(r"^var \(\n(?:\t\w+ += regexp\..*\n)+\)\n", "")
    ranges.regex(r"^var \w+ = regexp\..*\n", "", 3)
    ranges.sub("logicalOrRegExp.Split(text, -1)", 'strings.Split(text, "||")')
    ranges.sub("if hyphenMatch := hyphenRegExp.FindStringSubmatch(r); hyphenMatch != nil {",
               "if left, right, ok := matchHyphen(r); ok {")
    ranges.sub("parseHyphen(hyphenMatch[1], hyphenMatch[2])", "parseHyphen(left, right)")
    ranges.sub("whitespaceRegExp.Split(r, -1)", "strings.FieldsFunc(r, isSpace)")
    ranges.sub('''match := rangeRegExp.FindStringSubmatch(strings.TrimSpace(simple))
				if match == nil {''', '''operator, partial, ok := matchRange(strings.TrimSpace(simple))
				if !ok {''')
    ranges.sub("parseComparator(match[1], match[2])", "parseComparator(operator, partial)")
    ranges.sub('''	match := partialRegExp.FindStringSubmatch(text)
	if match == nil {''', '''	match, ok := matchVersion(text, true)
	if !ok {''')

    matching = f["vfs/vfsmatch/vfsmatch.go"]
    matching.sub("host, runtime.GOMAXPROCS(0))", "host, 0)")
    matching.regex(r"^\tprefetched +map.*\n", "")
    matching.sub("	prefetched, hasPrefetched := v.prefetched[absolutePath]\n", "")
    matching.sub('''	} else if hasPrefetched {
		realPath = prefetched.realPath
''', "")
    matching.sub('''	var entries vfs.Entries
	if hasPrefetched {
		entries = prefetched.entries
	} else {
		entries = v.host.GetAccessibleEntries(absolutePath)
	}
''', "	entries := v.host.GetAccessibleEntries(absolutePath)\n")
    matching.drop_blocks("if prefetchWorkers > 0 {", 1)
    # Names in one directory have the same path before them, so each pattern keeps how far that goes.
    matching.sub("	matchAllNames   bool\n", """	matchAllNames   bool
	known           string // the path that the next three are about
	knownOffset     int
	knownComponents int  // the leading ones without wildcards that it has
	knownMismatch   bool // or it has something else there
""")
    matching.body("globPattern.matchesParts", """
	if len(prefix) == 0 || len(suffix) == 0 || prefix[len(prefix)-1] != '/' {
		return p.matchPathParts(prefix, suffix, 0, 0, false)
	}
	if p.known != prefix {
		p.known, p.knownOffset, p.knownComponents, p.knownMismatch = prefix, 0, 0, false
		for p.knownComponents < len(p.components) && p.components[p.knownComponents].kind == kindLiteral {
			part, next, ok := nextPathPartSingle(prefix, p.knownOffset)
			if !ok {
				break
			}
			if !p.stringsEqual(p.components[p.knownComponents].literal, part) {
				p.knownMismatch = true
				break
			}
			p.knownOffset = next
			p.knownComponents++
		}
	}
	return !p.knownMismatch && p.matchPathParts(prefix, suffix, p.knownOffset, p.knownComponents, false)
""")

    mapper = f["contentmapper/contentmapper.go"]
    mapper.drop("ErrProjectUnavailable", "Mapper.TransformIdentity", "Mapper.MarshalDeclaredOptions", "compilerOptionFields")
    mapper.regex(r"json\.Value( +`)", r"string    \1")
    mapper.sub("(m.Options == nil) == (other.Options == nil) &&\n		slices.Equal(m.Options, other.Options)", "m.Options == other.Options")

    f["packagejson/exportsorimports.go"].drop("ExportsOrImports.UnmarshalJSONFrom")
    f["packagejson/exportsorimports.go"].regex(r"^var _ json\..*\n\n", "")
    exports = f["packagejson/jsonvalue.go"]
    exports.regex(r"^var _ json\..*\n\n", "")
    exports.drop("JSONValue.UnmarshalJSONFrom", "JSONValue.unmarshalJSONValueFrom")
    exports.text += '''
// readJSONValue converts a parsed value. T is JSONValue or ExportsOrImports, which wrap converts to.
func readJSONValue[T any](value *json.Value, wrap func(JSONValue) T) JSONValue {
	switch value.Kind {
	case json.Null:
		return JSONValue{Type: JSONValueTypeNull}
	case json.String:
		return JSONValue{Type: JSONValueTypeString, Value: value.Text}
	case json.Boolean:
		return JSONValue{Type: JSONValueTypeBoolean, Value: value.Bool}
	case json.Array:
		var elements []T
		for _, element := range value.Elements {
			elements = append(elements, wrap(readJSONValue(element, wrap)))
		}
		return JSONValue{Type: JSONValueTypeArray, Value: elements}
	case json.Object:
		object := &collections.OrderedMap[string, T]{}
		for _, member := range value.Members {
			object.Set(member.Name, wrap(readJSONValue(member.Value, wrap)))
		}
		return JSONValue{Type: JSONValueTypeObject, Value: object}
	default:
		return JSONValue{Type: JSONValueTypeNumber, Value: value.Number}
	}
}

func asJSONValue(value JSONValue) JSONValue { return value }

func asExportsOrImports(value JSONValue) ExportsOrImports { return ExportsOrImports{JSONValue: value} }
'''
    fields = f["packagejson/packagejson.go"]
    fields.drop("typeScriptFields")
    fields.body("Parse", '''
	root, err := json.ParseMembers(string(data), unused)
	if err != nil {
		return Fields{}, err
	}
	var fields Fields
	if root.Kind == json.Null {
		return fields, nil
	}
	if root.Kind != json.Object {
		return fields, errors.New("package.json does not hold an object")
	}
	var typeScript Expected[Expected[ContentMapperFields]]
	for _, member := range root.Members {
		value := member.Value
		if member.Name == "typesVersions" && clashes(fields.TypesVersions, value) ||
			member.Name == "imports" && clashes(fields.Imports.JSONValue, value) ||
			member.Name == "exports" && clashes(fields.Exports.JSONValue, value) {
			return Fields{}, errors.New("a repeated member has another type")
		}
		switch member.Name {
		case "name":
			fields.Name.read(value, decodeString)
		case "version":
			fields.Version.read(value, decodeString)
		case "type":
			fields.Type.read(value, decodeString)
		case "tsconfig":
			fields.TSConfig.read(value, decodeString)
		case "main":
			fields.Main.read(value, decodeString)
		case "types":
			fields.Types.read(value, decodeString)
		case "typings":
			fields.Typings.read(value, decodeString)
		case "typesVersions":
			fields.TypesVersions = readJSONValue(value, asJSONValue)
		case "imports":
			fields.Imports = asExportsOrImports(readJSONValue(value, asExportsOrImports))
		case "exports":
			fields.Exports = asExportsOrImports(readJSONValue(value, asExportsOrImports))
		case "dependencies":
			fields.Dependencies.read(value, decodeStringMap)
		case "devDependencies":
			fields.DevDependencies.read(value, decodeStringMap)
		case "peerDependencies":
			fields.PeerDependencies.read(value, decodeStringMap)
		case "optionalDependencies":
			fields.OptionalDependencies.read(value, decodeStringMap)
		case "typescript":
			typeScript.read(value, decodeTypeScript)
		}
	}
	fields.ContentMapper, _ = typeScript.GetValue()
	return fields, nil
''')
    fields.text += '''
// unused reports whether Parse has no field for a member.
func unused(member string) bool {
	switch member {
	case "name", "version", "type", "tsconfig", "main", "types", "typings", "typesVersions", "imports", "exports",
		"dependencies", "devDependencies", "peerDependencies", "optionalDependencies", "typescript":
		return false
	}
	return true
}

// clashes reports whether value cannot be decoded over previous, an earlier member of the same name. Decoding a string,
// number or boolean reuses the type that is there.
func clashes(previous JSONValue, value *json.Value) bool {
	switch value.Kind {
	case json.String:
		return previous.Value != nil && previous.Type != JSONValueTypeString
	case json.Boolean:
		return previous.Value != nil && previous.Type != JSONValueTypeBoolean
	case json.Number:
		return previous.Value != nil && previous.Type != JSONValueTypeNumber
	}
	return false
}

func decodeTypeScript(value *json.Value, target *Expected[ContentMapperFields]) bool {
	members := value.UniqueMembers()
	for _, member := range members {
		if member.Name == "contentMapper" {
			target.read(member.Value, decodeContentMapper)
		}
	}
	return value.Kind == json.Object && len(members) == len(value.Members)
}

func decodeContentMapper(value *json.Value, target *ContentMapperFields) bool {
	members := value.UniqueMembers()
	for _, member := range members {
		switch member.Name {
		case "extensions":
			target.Extensions.read(member.Value, decodeStrings)
		case "exec":
			target.Exec.read(member.Value, decodeStrings)
		case "compilerOptions":
			target.CompilerOptions.read(member.Value, decodeStrings)
		case "dynamicConfig":
			target.DynamicConfig.read(member.Value, decodeBool)
		case "outputExtensions":
			target.OutputExtensions.read(member.Value, decodeStringMap)
		}
	}
	return value.Kind == json.Object && len(members) == len(value.Members)
}
'''
    fields.sub("import (\n", 'import (\n\t"errors"\n')

    config = f["tsoptions/tsconfigparsing.go"]
    config.drop("orderedMapType", "ParseJsonConfigFileContent", "normalizeJsonValue")
    config.sub("reflect.TypeOf(value).Kind() == reflect.Slice", "isSlice(value)", 5)
    config.sub("reflect.TypeOf(value).Kind() == reflect.String", "isAny[string](value)", 3)
    config.sub("reflect.TypeOf(value).Kind() == reflect.Bool", "isAny[bool](value)")
    config.sub("reflect.TypeOf(value).Kind() == reflect.Float64", "isAny[float64](value)")
    config.sub("reflect.TypeOf(value) == orderedMapType", "isAny[*collections.OrderedMap[string, any]](value)")
    config.sub("func(element any) bool { return reflect.TypeOf(element) == orderedMapType }",
               "isAny[*collections.OrderedMap[string, any]]", 3)
    config.sub('includeSpecs, "", ""', "includeSpecs")
    config.sub('excludeSpecs, "", ""', "excludeSpecs")
    config.text += '''
func isAny[T any](value any) bool {
	_, ok := value.(T)
	return ok
}

// isSlice covers the slices that a configuration file and the command line produce.
func isSlice(value any) bool { return isAny[[]any](value) || isAny[[]string](value) }
'''
    config.drop("GetContentMapperOptionDiagnosticLocation")
    f["tsoptions/options_generated.go"].drop("serializeCompilerOptions", "serializeCompilerOptionEnum")
    f["tsoptions/parsinghelpers.go"].sub("mapper.Options, _ = json.Marshal(options)", "mapper.Options, _ = core.StringifyJson(options)")
    f["tsoptions/parsinghelpers.go"].regex(r'^\t".*/internal/json"\n', "")
    commandline = f["tsoptions/parsedcommandline.go"]
    commandline.drop("ParsedCommandLine.WildcardDirectoryGlobs", "ParsedCommandLine.PossiblyMatchesFileName")
    commandline.regex(r"^\t+includeGlobs.*\n", "", 4)

    specifiers = f["modulespecifiers/util.go"]
    specifiers.regex(r"^var \(\n\tregexPatternCacheMu.*\n.*\n\)\n\n", "")
    specifiers.drop("regexPatternCacheKey", "stringToRegex")
    # Only the language service has preferences that hold patterns.
    specifiers.body("IsExcludedByRegex", "	return false")

    maps = f["sourcemap/generator.go"]
    maps.body("Generator.bytes", '''
	m := gen.RawSourceMap()
	out := []byte(`{"version":3,"file":`)
	out = json.AppendString(out, m.File)
	if m.SourceRoot != "" {
		out = append(out, `,"sourceRoot":`...)
		out = json.AppendString(out, m.SourceRoot)
	}
	out = append(out, `,"sources":`...)
	out = appendStrings(out, m.Sources)
	out = append(out, `,"names":`...)
	out = appendStrings(out, m.Names)
	out = append(out, `,"mappings":`...)
	out = json.AppendString(out, m.Mappings)
	if m.SourcesContent != nil {
		out = append(out, `,"sourcesContent":[`...)
		for i, content := range m.SourcesContent {
			if i > 0 {
				out = append(out, ',')
			}
			if content == nil {
				out = append(out, "null"...)
			} else {
				out = json.AppendString(out, *content)
			}
		}
		out = append(out, ']')
	}
	return append(out, '}')
''')
    maps.body("Generator.Base64DataURL", '''
	return "data:application/json;base64," + base64.EncodeToString(gen.String())
''')
    maps.text += '''
func appendStrings(out []byte, values []string) []byte {
	out = append(out, '[')
	for i, value := range values {
		if i > 0 {
			out = append(out, ',')
		}
		out = json.AppendString(out, value)
	}
	return append(out, ']')
}
'''

    checker = f["checker/checker.go"]
    # After an edit, only some statements need a check: see overlay/internal/compiler/reach.go.
    checker.sub("type Checker struct {\n", """type Checker struct {
	Statements                                  map[*ast.SourceFile]map[*ast.Node]bool // if a file is in it, only these are checked
""")
    checker.sub("		c.checkSourceElements(sourceFile.Statements.Nodes)\n", """		if only := c.Statements[sourceFile]; only != nil {
			c.checkSourceElements(core.Filter(sourceFile.Statements.Nodes, func(node *ast.Node) bool { return only[node] }))
		} else {
			c.checkSourceElements(sourceFile.Statements.Nodes)
		}
""")
    checker.regex(r"^\ttracer \*Tracer.*\n", "")
    checker.sub("func NewChecker(program Program, tracer *Tracer)", "func NewChecker(program Program)")
    checker.sub("	c.tracer = tracer\n", "")
    checker.drop_blocks("if tr := c.tracer; tr != nil {", 8)
    checker.drop_blocks("if c.tracer != nil {", 1)
    f["checker/flow.go"].drop_blocks("if tr := c.tracer; tr != nil {", 1)
    relater = f["checker/relater.go"]
    relater.drop_blocks("if tr := c.tracer; tr != nil {", 2)
    relater.drop_blocks("if tr := r.c.tracer; tr != nil {", 3)
    relater.sub("		var traceArgs map[string]any\n", "")
    relater.drop("Relater.traceUnionsOrIntersectionsTooLarge")
    relater.regex(r"^\t+r\.traceUnionsOrIntersectionsTooLarge\(.*\n", "", 2)

    cached = f["vfs/cachedvfs/cachedvfs.go"]
    cached.drop("FS.Remove", "FS.Chtimes", "FS.Stat", "FS.AppendFile")
    cached.regex(r"^\tstatCache .*\n", "")
    cached.sub("	fsys.statCache.Clear()\n", "")
    cached.sub("""type FS struct {
	fs      vfs.FS
	enabled atomic.Bool""", """type ownDirCache interface {
	HasOwnDirCache() bool
	ClearCache()
}

type FS struct {
	fs       vfs.FS
	ownCache ownDirCache
	enabled  atomic.Bool""")
    cached.sub("""func From(fs vfs.FS) *FS {
	fsys := &FS{fs: fs}""", """func From(fs vfs.FS) *FS {
	oc, _ := fs.(ownDirCache)
	fsys := &FS{fs: fs, ownCache: oc}""")
    cached.sub("""func (fsys *FS) ClearCache() {
	fsys.directoryExistsCache.Clear()""", """func (fsys *FS) ClearCache() {
	if fsys.ownCache != nil {
		fsys.ownCache.ClearCache()
	}
	fsys.directoryExistsCache.Clear()""")
    cached.sub("""func (fsys *FS) DirectoryExists(path tspath.RootedDirectoryPath) bool {
	if fsys.enabled.Load() {""", """func (fsys *FS) DirectoryExists(path tspath.RootedDirectoryPath) bool {
	if fsys.ownCache != nil && fsys.ownCache.HasOwnDirCache() {
		return fsys.fs.DirectoryExists(path)
	}
	if fsys.enabled.Load() {""")
    cached.sub("""func (fsys *FS) FileExists(path tspath.RootedFilePath) bool {
	if fsys.enabled.Load() {""", """func (fsys *FS) FileExists(path tspath.RootedFilePath) bool {
	if fsys.ownCache != nil && fsys.ownCache.HasOwnDirCache() {
		return fsys.fs.FileExists(path)
	}
	if fsys.enabled.Load() {""")
    cached.sub("""func (fsys *FS) Realpath(path tspath.RootedPath) tspath.RootedPath {
	if fsys.enabled.Load() {""", """func (fsys *FS) Realpath(path tspath.RootedPath) tspath.RootedPath {
	if fsys.ownCache != nil && fsys.ownCache.HasOwnDirCache() {
		return fsys.fs.Realpath(path)
	}
	if fsys.enabled.Load() {""")
    faking = f["compiler/projectreferencedtsfakinghost.go"]
    faking.drop("projectReferenceDtsFakingVfs.Remove", "projectReferenceDtsFakingVfs.Chtimes",
                "projectReferenceDtsFakingVfs.Stat", "projectReferenceDtsFakingVfs.AppendFile")
    for name in ("compiler/fileloader.go", "compiler/filesparser.go", "compiler/program.go", "compiler/emitter.go",
                 "compiler/projectreferenceparser.go", "compiler/checkerpool.go", "compiler/host.go"):
        untrace(f[name])
    f["compiler/emitter.go"].regex(r"^\ttr +\*tracing\.Tracing\n", "")
    program = f["compiler/program.go"]
    program.regex(r"^(?:\t//.*\n)*\tTracing \*tracing\.Tracing\n", "")
    program.drop("Program.Tracing")
    # Errors suggest the extension of a file that exists, so the next check after an edit has to ask again.
    program.sub("	return p.Host().FS().FileExists(path)\n", "	exists := p.Host().FS().FileExists(path)\n	checkcache.Checked(path.AsString(), exists)\n	return exists\n")
    program.sub('	"github.com/microsoft/TypeScript/tsc/internal/checker"\n', '	"github.com/microsoft/TypeScript/tsc/internal/checkcache"\n	"github.com/microsoft/TypeScript/tsc/internal/checker"\n')
    program.sub("newCheckerPoolWithAssignment(p, p.hosts.Tracing, assign)", "newCheckerPoolWithAssignment(p, assign)")
    program.sub("			tr: p.hosts.Tracing,\n", "")
    program.sub("core.Must(json.Marshal(suggestion))", "json.AppendString(nil, suggestion)")
    program.sub("%s]}`, json", "%s]}`, string(json")
    program.sub("(nil, suggestion))", "(nil, suggestion)))")
    loader = f["compiler/fileloader.go"]
    loader.regex(r"^\ttracing +\*tracing\.Tracing\n", "")
    loader.regex(r"^\t\ttracing: +opts\.Tracing,\n", "")
    # A content mapper never has a project here, so its files always take the path for a disabled one.
    loader.drop("maxContentMapperFailures", "contentMapperTransformDiagnostic", "ContentMapperProjectErrorDiagnostic",
                "contentMapperTransformDiagnosticChain", "contentMapperTransformDiagnosticWithDetail",
                "contentMapperMappingDiagnostic", "ContentMapperInitializationDiagnostic",
                "ContentMapperProjectDiagnostic", "fileLoader.recordContentMapperFailure",
                "fileLoader.getContentMapperTransformIdentity")
    loader.regex(r"^\tcontentMapperFailures .*\n", "")
    loader.sub(" || p.contentMapperFailures[mapper] >= maxContentMapperFailures", "")
    loader.body("fileLoader.parseContentMappedFile", '''
	if !p.contentMapperUnavailable(mapper) {
		file, loc := tsoptions.GetContentMapperDiagnosticLocation(config, mapper)
		p.recordContentMapperUnavailable(mapper, ast.NewDiagnostic(file, loc, diagnostics.Content_mappers_require_the_runExternalCode_command_line_flag_to_be_enabled))
	}
	return p.emptyContentMappedFile(opts, mapper.Identity(), "")
''')
    hosts = f["compiler/host.go"]
    hosts.drop("compilerHost.GetContentMappedSourceFiles", "compilerHost.ContentMapperProject")
    hosts.regex(r"^(?:\t//.*\n)+\t(?:GetContentMappedSourceFiles|ContentMapperProject)\(.*\n", "", 2)
    hosts.regex(r"^\t+contentMapperProject[: ].*\n", "", 4)
    hosts.sub("trace, contentMapperProject)", "trace)")
    hosts.sub("	text, ok := h.FS().ReadFile(opts.FileName)\n", "	if file := preparedFiles[opts]; file != nil {\n		return file\n	}\n	if file := keptFile(opts); file != nil {\n		return file\n	}\n	if file, ok := activeParsers.take(opts); ok {\n		return file\n	}\n	text, ok := h.FS().ReadFile(opts.FileName)\n")

    # Lists are collected on one stack and copied when they are complete, instead of each in a slice with room for 16.
    parser = f["parser/parser.go"]
    # Upstream parses the comments of a TypeScript file when something asks for them, except those with @see and @link, which
    # can use an import. No import of a declaration file is reported as unused.
    parser.sub("	nodeSliceArena             core.Arena[*ast.Node]\n", "	isDeclarationFile          bool\n	nodeSliceArena             core.Arena[*ast.Node]\n")
    parser.sub("	p.initializeState(opts, sourceText, scriptKind)\n	p.nextToken()\n",
               "	p.initializeState(opts, sourceText, scriptKind)\n	p.scanner.SetSkipJSDocTags(opts.FileName.IsDeclarationFile())\n	p.nextToken()\n")
    parser.sub("	isDeclarationFile := p.opts.FileName.IsDeclarationFile()\n", "	isDeclarationFile := p.opts.FileName.IsDeclarationFile()\n	p.isDeclarationFile = isDeclarationFile\n")
    f["parser/jsdoc.go"].sub("		if info&jsdocScannerInfoHasSeeOrLink == 0 {", "		if info&jsdocScannerInfoHasSeeOrLink == 0 || p.isDeclarationFile {")
    parser.sub("	nodeSliceArena             core.Arena[*ast.Node]\n", "	nodeSliceArena             core.Arena[*ast.Node]\n	listStack                  []*ast.Node // the elements of the lists that are being parsed\n")
    parser.sub("	*p = Parser{scanner: p.scanner, setParentFromContext: p.setParentFromContext}\n",
               "	*p = Parser{scanner: p.scanner, setParentFromContext: p.setParentFromContext, listStack: p.listStack[:0]}\n")
    parser.text += """
// takeList returns a copy of the elements from start on the stack of lists and removes them.
func (p *Parser) takeList(start int) []*ast.Node {
	list := p.nodeSliceArena.Clone(p.listStack[start:])
	p.listStack = p.listStack[:start]
	return list
}
"""
    parser.sub("	list := make([]*ast.Node, 0, 16)\n", "	start := len(p.listStack)\n", 3)
    parser.sub("parseElement(p, len(list))", "parseElement(p, len(p.listStack)-start)")
    parser.sub("						list = append(list, e)\n", "						p.listStack = append(p.listStack, e)\n")
    parser.sub("			list = append(list, elt)\n", "			p.listStack = append(p.listStack, elt)\n")
    parser.sub("	p.parsingContexts = saveParsingContexts\n	return p.nodeSliceArena.Clone(list)\n", "	p.parsingContexts = saveParsingContexts\n	return p.takeList(start)\n")
    parser.sub("				// Return nil to indicate parseElement failed\n", "				p.listStack = p.listStack[:start]\n				// Return nil to indicate parseElement failed\n")
    parser.sub("			list = append(list, element)\n			if p.parseOptional(ast.KindCommaToken) {", "			p.listStack = append(p.listStack, element)\n			if p.parseOptional(ast.KindCommaToken) {")
    parser.sub("	return p.newNodeList(core.NewTextRange(pos, p.nodePos()), p.nodeSliceArena.Clone(list))\n", "	return p.newNodeList(core.NewTextRange(pos, p.nodePos()), p.takeList(start))\n")
    parser.sub("			list = append(list, decorator)\n", "			p.listStack = append(p.listStack, decorator)\n")
    parser.sub("			list = append(list, modifier)\n", "			p.listStack = append(p.listStack, modifier)\n")
    parser.sub("	if len(list) != 0 {\n		return p.newModifierList(core.NewTextRange(pos, p.nodePos()), p.nodeSliceArena.Clone(list))\n",
               "	if len(p.listStack) != start {\n		return p.newModifierList(core.NewTextRange(pos, p.nodePos()), p.takeList(start))\n")

    # Other processes parse files ahead of time: see overlay/internal/compiler/parsers.go.
    files = f["compiler/filesparser.go"]
    files.sub("		t.metadata = loader.loadSourceFileMetaData(t.normalizedFilePath)\n", "		t.loadMetaData(loader)\n")
    files.sub("func (t *parseTask) redirect(", """func (t *parseTask) loadMetaData(loader *fileLoader) {
	if t.libFile == nil && !t.hasMetaData {
		t.hasMetaData = true
		if keptResolutions != nil {
			if known, ok := keptResolutions.sourceFileMetaDatas[t.path]; ok {
				t.metadata = known
				return
			}
		}
		t.metadata = loader.loadSourceFileMetaData(t.normalizedFilePath)
	} else if t.libFile != nil {
		t.metadata = ast.SourceFileMetaData{ImpliedNodeFormat: core.ResolutionModeCommonJS}
	}
}

func (t *parseTask) redirect(""")
    files.sub("	metadata                     ast.SourceFileMetaData\n", "	metadata                     ast.SourceFileMetaData\n	hasMetaData                  bool\n")
    files.sub("""			putParseTaskData(candidate)
		}
""", """			putParseTaskData(candidate)
		} else {
			activeParsers.ahead(ctx, loader, task)
		}
""")
    files.sub("""				}
			}
		})
	}
}
""", """				}
			}
		})
	}
	activeParsers.send()
}
""")
    loader.sub('	"github.com/microsoft/TypeScript/tsc/internal/module"\n',
               '	"github.com/microsoft/TypeScript/tsc/internal/module"\n	"github.com/microsoft/TypeScript/tsc/internal/packagejson"\n')
    # A program that takes files from an earlier one can also take where their imports lead: see KeepResolutions.
    loader.sub("p.resolver.ResolveModuleName(moduleName, fileName, mode, redirect)", "p.resolveModule(t, moduleName, fileName, mode, redirect)")
    loader.sub("p.resolver.ResolveTypeReferenceDirective(ref.FileName, fileName, resolutionMode, redirect)", "p.resolveTypes(t, ref.FileName, fileName, resolutionMode, redirect)")
    loader.sub("	if opts.CreateModuleResolver != nil {\n", "	if keptResolutions != nil {\n		loader.resolver = keptResolutions.resolutionData.NewResolver(loader.projectReferences.host)\n	} else if opts.CreateModuleResolver != nil {\n")
    loader.sub("	rootTasks   []*parseTask\n", "	rootTasks   []*parseTask\n	scopes      map[tspath.RootedDirectoryPath]*packagejson.InfoCacheEntry // the package of each directory with files\n")
    loader.sub("	packageJsonScope := p.resolver.GetResolutionData().NewResolver(p.projectReferences.host).GetPackageScopeForPath(fileName.Directory())\n",
               """	directory := fileName.Directory()
	packageJsonScope, known := p.scopes[directory]
	if !known {
		packageJsonScope = p.resolver.GetResolutionData().NewResolver(p.projectReferences.host).GetPackageScopeForPath(directory)
		if p.scopes == nil {
			p.scopes = make(map[tspath.RootedDirectoryPath]*packagejson.InfoCacheEntry)
		}
		p.scopes[directory] = packageJsonScope
	}
""")
    # Four of five imports name a file that is known already.
    files.sub("""		candidate := getParseTaskData(task)
		data, loaded := w.taskDataByPath.LoadOrStore(task.path, candidate)
		if loaded {
			putParseTaskData(candidate)
		} else {
""", """		data, loaded := w.taskDataByPath.Load(task.path)
		if !loaded {
			candidate := getParseTaskData(task)
			if data, loaded = w.taskDataByPath.LoadOrStore(task.path, candidate); loaded {
				putParseTaskData(candidate)
			}
		}
		task.data = data
		if !loaded {
""")
    files.sub("	loadedTask                  *parseTask\n", "	loadedTask                  *parseTask\n	data                        *parseTaskData // of its path, once started\n")
    files.sub("	startedSubTasks bool\n	packageId       module.PackageId\n", """	startedSubTasks bool
	packageId       module.PackageId
	// For getProcessedFiles, which walks each file once and collects a reason for each import of it.
	path           tspath.PathKey
	seenAs         tspath.RootedFilePath
	includeReasons []*FileIncludeReason
""")
    files.sub("			data, _ := w.taskDataByPath.Load(task.path)\n			if !task.loaded {\n				continue\n			}\n",
              "			if !task.loaded {\n				continue\n			}\n			data := task.data\n")
    files.sub("if checkedName, ok := seen[data]; ok {", 'if checkedName := data.seenAs; checkedName != "" {')
    files.sub("				seen[data] = task.normalizedFilePath\n", "				data.seenAs = task.normalizedFilePath\n")
    files.sub("if !loader.opts.Config.CompilerOptions().ForceConsistentCasingInFileNames.IsFalse() {",
              "if checkedName != task.normalizedFilePath && !loader.opts.Config.CompilerOptions().ForceConsistentCasingInFileNames.IsFalse() {")
    files.sub("func(tasks []*parseTask, seen map[*parseTaskData]tspath.RootedFilePath)", "func(tasks []*parseTask, from *parseTaskData)", 2)
    files.sub("collectFiles(subTasks, seen)", "collectFiles(subTasks, data)")
    files.sub("	collectFiles(loader.rootTasks, make(map[*parseTaskData]tspath.RootedFilePath, totalFileCount))\n", """	collectFiles(loader.rootTasks, nil)
	for _, data := range w.included {
		includeData.fileIncludeReasons[data.path] = data.includeReasons
	}
""")
    files.sub('	"github.com/microsoft/TypeScript/tsc/internal/ast"\n', '	"github.com/microsoft/TypeScript/tsc/internal/ast"\n	"github.com/microsoft/TypeScript/tsc/internal/binder"\n')
    # What the checker pool asks of each file is noted while the file is at hand: see overlay/internal/compiler/notes.go.
    files.sub("	hasMetaData                  bool\n", "	hasMetaData                  bool\n	note                         fileNote\n	otherModules                 []*module.ResolvedModule // resolved, but not among the subtasks\n	resolutionDiagnostics        bool\n")
    files.sub("	loadedTask                  *parseTask\n", "	loadedTask                  *parseTask\n	isImport                    bool // the first of its parent with this name and mode\n")
    files.sub("	path           tspath.PathKey\n	seenAs ", "	path           tspath.PathKey\n	number         int32 // for programNotes\n	seenAs ")
    files.sub("	loader.resolveImportsAndModuleAugmentations(ctx, t)\n", "	binder.BindSourceFile(file) // unless a parser did\n	t.note = noteFile(file)\n	loader.resolveImportsAndModuleAugmentations(ctx, t)\n")
    files.sub("			includeReason := task.includeReason\n			// Exclude", "			includeReason := task.includeReason\n			notes.reached(from, task)\n			// Exclude")
    files.sub("					filesByPath[task.path] = packageIdFile\n", "					filesByPath[task.path] = packageIdFile\n					notes.replaced(data, packageIdFile)\n")
    files.sub("				files = append(files, file)\n			}\n			filesByPath[path] = file\n", """				files = append(files, file)
			}
			notes.walked(data, task)
			filesByPath[path] = file
""")
    files.sub("	var collectFiles func(", "	notes := newProgramNotes(loader, totalFileCount)\n	var collectFiles func(")
    files.sub("	allFiles := append(libFiles, files...)\n", "	allFiles := append(libFiles, files...)\n	notes.settle(w, libFiles)\n")
    files.sub("		files:                                allFiles,\n", "		files:                                allFiles,\n		notes:                                notes,\n")
    loader.sub("type processedFiles struct {\n	files []*ast.SourceFile\n", "type processedFiles struct {\n	files []*ast.SourceFile\n	notes *programNotes // or nil if files changed\n")
    loader.sub("""			var resolvedModule *module.ResolvedModule
			var trace []module.DiagAndArgs
			var err error
			resolvedModule, trace, err = p.resolveModule(t, moduleName, fileName, mode, redirect)
			if err != nil {
				p.moduleResolutionErrorOnce.Do(func() {
					p.moduleResolutionError = err
				})
			}
			if resolvedModule == nil {
				resolvedModule = &module.ResolvedModule{}
			}
			resolutionsInFile[module.ModeAwareCacheKey{Name: moduleName, Mode: mode}] = resolvedModule
""", """			var resolvedModule *module.ResolvedModule
			var trace []module.DiagAndArgs
			var err error
			resKey := module.ModeAwareCacheKey{Name: moduleName, Mode: mode}
			isImport := false
			if !optionsForFile.TraceResolution.IsTrue() {
				if prev, ok := resolutionsInFile[resKey]; ok {
					resolvedModule = prev
				}
			}
			if resolvedModule == nil {
				resolvedModule, trace, err = p.resolveModule(t, moduleName, fileName, mode, redirect)
				if err != nil {
					p.moduleResolutionErrorOnce.Do(func() {
						p.moduleResolutionError = err
					})
				}
				if resolvedModule == nil {
					resolvedModule = &module.ResolvedModule{}
				}
				before := len(resolutionsInFile)
				resolutionsInFile[resKey] = resolvedModule
				isImport = len(resolutionsInFile) > before
				if len(resolvedModule.ResolutionDiagnostics) != 0 {
					t.resolutionDiagnostics = true
				}
			}
""")
    loader.sub("""					packageId:     packageIdRef(&resolvedModule.PackageId),
				}, nil)
""", """					packageId:     packageIdRef(&resolvedModule.PackageId),
				}, nil)
				t.subTasks[len(t.subTasks)-1].isImport = isImport
			} else if isImport {
				t.otherModules = append(t.otherModules, resolvedModule)
""")
    files.sub("	maxDepth       int\n", "	maxDepth       int\n	included       []*parseTaskData // the files with a reason, in the order of the first one\n")
    files.sub("w.addIncludeReason(includeData, task, includeReason)", "w.addIncludeReason(task, includeReason)")
    files.sub("addIncludeReason(includeProcessor *fileIncludeData, task", "addIncludeReason(task")
    files.body("filesParser.addIncludeReason", """
	if task.redirectedParseTask != nil {
		w.addIncludeReason(task.redirectedParseTask, reason)
	} else if task.loaded {
		if len(task.data.includeReasons) == 0 {
			task.data.path = task.path
			w.included = append(w.included, task.data)
		}
		task.data.includeReasons = append(task.data.includeReasons, reason)
	}
""")
    loader.sub("""	options := p.projectReferences.getCompilerOptionsForFile(t)
	parseOptions := ast""", """	parseOptions := p.parseOptions(t)
	config := p.projectReferences.getContentMapperConfigForSource(t.path)
	if mapper := config.GetContentMapperForFileName(t.normalizedFilePath); mapper != nil {
		return p.parseContentMappedFile(parseOptions, config, mapper)
	}
	return p.host.GetSourceFile(parseOptions)
}

func (p *fileLoader) parseOptions(t *parseTask) ast.SourceFileParseOptions {
	options := p.projectReferences.getCompilerOptionsForFile(t)
	return ast""")
    loader.sub("""		ExternalModuleIndicatorOptions: ast.GetExternalModuleIndicatorOptions(t.normalizedFilePath, options, t.metadata),
	}
	config := p.projectReferences.getContentMapperConfigForSource(t.path)
	if mapper := config.GetContentMapperForFileName(t.normalizedFilePath); mapper != nil {
		return p.parseContentMappedFile(parseOptions, config, mapper)
	}
	return p.host.GetSourceFile(parseOptions)
}
""", """		ExternalModuleIndicatorOptions: ast.GetExternalModuleIndicatorOptions(t.normalizedFilePath, options, t.metadata),
	}
}
""")
    loader.sub("wg:       core.NewWorkGroup(core.WorkGroupConcurrency(singleThreaded)),", "wg:       core.NewWorkQueue(),")
    # The parsers begin while the first process still looks at the other root files.
    loader.sub("	loader.filesParser.parse(ctx, &loader, loader.rootTasks)\n", "	loader.filesParser.parse(ctx, &loader, loader.rootTasks)\n	activeParsers.finish()\n")
    loader.sub("	for index, rootFile := range rootFiles {\n", "	loader.filesParser.early.start(len(rootFiles) * 2)\n	startParsers(opts.Host.FS(), compilerOptions, singleThreaded, len(rootFiles))\n	for index, rootFile := range rootFiles {\n")
    loader.sub("	if len(rootFiles) > 0 && !opts.SkipModuleResolution {\n		loader.addAutomaticTypeDirectiveTasks()\n	}\n",
               "	activeParsers.send()\n	if len(rootFiles) > 0 && !opts.SkipModuleResolution {\n		loader.addAutomaticTypeDirectiveTasks()\n	}\n")
    loader.sub("		loader.addRootFileTask(rootFile, opts.Config.RootFileNameForDiagnostic(index), nil, &FileIncludeReason{kind: fileIncludeKindRootFile, index: index})\n",
               "		loader.addRootFileTask(rootFile, opts.Config.RootFileNameForDiagnostic(index), nil, &FileIncludeReason{kind: fileIncludeKindRootFile, index: index})\n		activeParsers.ahead(ctx, &loader, loader.rootTasks[len(loader.rootTasks)-1])\n		if index%16 == 0 {\n			activeParsers.send()\n		}\n")
    # Watch mode and the language service update a program after an edit; the command line does not.
    program.drop("Program.UpdateProgram", "Program.ReuseProgram")
    program.sub("	p.collectContentMapperOptionDiagnostics()\n", "")
    program.drop("Program.ContentMapperProject", "Program.collectContentMapperOptionDiagnostics")
    pool = f["compiler/checkerpool.go"]
    pool.regex(r"^\ttracing \*tracing\.Tracing\n", "")
    pool.regex(r"^\t\ttracing: +tr,\n", "")
    pool.regex(r"^\t+var tracer \*checker\.Tracer\n", "")
    pool.drop("newCheckerPoolWithTracing")
    pool.sub("newCheckerPoolWithTracing(program, nil)", "newCheckerPoolWithAssignment(program, nil)")
    pool.sub("program *Program, tr *tracing.Tracing, assign", "program *Program, assign")
    pool.sub("checker.NewChecker(p.program, tracer)", "checker.NewChecker(p.program)")

    pool.body("checkerPool.getImportAdjacency", """
	return p.program.importAdjacency()
""")
    pool.sub("""			for i, file := range p.program.files {
				baseWeight := getCheckerAssociationBaseWeight(file.NodeCount, len(file.Text()))
""", """			for i := range p.program.files {
				note := p.program.note(i)
				baseWeight := int(note.weight)
""")
    pool.sub("				if file.IsDeclarationFile {\n					declarationBaseWeight", "				if note.declaration {\n					declarationBaseWeight")
    pool.sub("importCounts[i] = len(file.Imports())", "importCounts[i] = int(note.imports)")
    pool.sub("isDeclarationFile[i] = file.IsDeclarationFile", "isDeclarationFile[i] = note.declaration")
    f["compiler/includeprocessor.go"].sub("		for _, resolutions := range p.resolvedModules {\n",
        "		resolvedModules := p.resolvedModules\n		if p.notes != nil && p.notes.quiet {\n			resolvedModules = nil\n		}\n		for _, resolutions := range resolvedModules {\n")
    files.sub("		for _, trace := range value.trace {\n", "		notes.quiet = notes.quiet && (value.resolution == nil || len(value.resolution.ResolutionDiagnostics) == 0)\n		for _, trace := range value.trace {\n")
    # The tables by path are filled while files load: see overlay/internal/compiler/early.go.
    files.sub("	number         int32 // for programNotes\n", "	number         int32 // for programNotes\n	sharesPackage  bool  // with another path\n	inProgram      bool\n	replaced       bool // by the same file of another copy of the package\n")
    files.sub("	maxDepth       int\n", "	maxDepth       int\n	early          earlyFiles\n")
    files.sub("	path           tspath.PathKey\n	number ", "	number ")
    files.regex(r"^\tincluded +\[\]\*parseTaskData.*\n", "")
    files.sub("		if !loaded {\n			activeParsers.ahead(", "		if !loaded {\n			w.early.met(task.path)\n			activeParsers.ahead(")
    files.sub("					data.tasks[task.normalizedFilePath] = task\n", "					data.tasks[task.normalizedFilePath] = task\n					w.early.unusual = true\n")
    files.sub("				data.packageId = *task.packageId\n", "				data.packageId = *task.packageId\n				w.early.inPackage(data)\n")
    files.sub("	for _, supplemental := range file.SupplementalSourceFiles() {\n", "	loader.filesParser.early.entered(t)\n	for _, supplemental := range file.SupplementalSourceFiles() {\n")
    files.sub("	filesByPath := make(map[tspath.PathKey]*ast.SourceFile, totalFileCount)\n", """	early := &w.early
	if early.unusual {
		early.start(totalFileCount)
	}
	filesByPath := early.filesByPath
""")
    files.sub("	if loader.caseSensitivity.IsCaseSensitive() {\n		tasksSeen", "	if early.unusual && loader.caseSensitivity.IsCaseSensitive() {\n		tasksSeen")
    files.sub("		fileIncludeReasons: make(map[tspath.PathKey][]*FileIncludeReason, totalFileCount),\n", "		byPath: &w.taskDataByPath,\n")
    files.regex(r"^\tresolvedModules := make\(.*\n\ttypeResolutionsInFile := make\(.*\n\tsourceFileMetaDatas := make\(.*\n",
                "	resolvedModules := early.resolvedModules\n	typeResolutionsInFile := early.typeResolutionsInFile\n	sourceFileMetaDatas := early.sourceFileMetaDatas\n")
    files.regex(r"^\tvar sourceFilesFoundSearchingNodeModules .*\n", "")
    files.regex(r"^\t+if data\.lowestDepth > 0 \{\n\t+sourceFilesFoundSearchingNodeModules\.Add\(.*\n\t+\}\n", "", 2)
    files.regex(r"^\t+sourceFilesFoundSearchingNodeModules: .*\n", "")
    files.sub('packageIdToSourceFile != nil && data.packageId.Name != "" {', "packageIdToSourceFile != nil && data.sharesPackage {")
    files.sub("					notes.replaced(data, packageIdFile)\n", "					data.replaced = true\n					notes.replaced(data, packageIdFile)\n")
    files.sub("""			filesByPath[path] = file
			resolvedModules[path] = task.resolutionsInFile
			typeResolutionsInFile[path] = task.typeResolutionsInFile
			sourceFileMetaDatas[path] = task.metadata
""", """			data.inProgram = true
			if early.unusual {
				filesByPath[path] = file
				resolvedModules[path] = task.resolutionsInFile
				typeResolutionsInFile[path] = task.typeResolutionsInFile
				sourceFileMetaDatas[path] = task.metadata
			}
""")
    files.sub("""	for _, data := range w.included {
		includeData.fileIncludeReasons[data.path] = data.includeReasons
	}
""", "	early.walked(len(files)+len(libFiles), &w.taskDataByPath)\n")
    files.body("filesParser.addIncludeReason", """
	if task.redirectedParseTask != nil {
		w.addIncludeReason(task.redirectedParseTask, reason)
	} else if task.loaded {
		task.data.includeReasons = append(task.data.includeReasons, reason)
	}
""")
    includes = f["compiler/includeprocessor.go"]
    includes.regex(r"^\tfileIncludeReasons +map.*\n", "	byPath                pathData\n")
    includes.sub("i.fileIncludeReasons[file]", "i.reasons(file)")
    f["compiler/processingDiagnostic.go"].sub("program.fileIncludeReasons[diag.file]", "program.reasons(diag.file)")
    program.drop("Program.GetIncludeReasons")
    program.sub("p.fileIncludeReasons[file.PathKey()]", "p.reasons(file.PathKey())")
    program.sub("p.sourceFilesFoundSearchingNodeModules.Has(file.PathKey())", "p.foundInNodeModules(file.PathKey())")
    loader.regex(r"^\tsourceFilesFoundSearchingNodeModules .*\n", "")
    loader.body("fileLoader.sortLibs", """
	sortByPriority(libFiles, p.getDefaultLibFilePriority)
""")
    checking = f["checker/checker.go"]
    checking.sub("	SourceFiles() []*ast.SourceFile\n", "	SourceFiles() []*ast.SourceFile\n	AddsNothing(index int) bool\n")
    checking.sub("	for _, file := range c.files {\n		if !ast.IsExternalOrCommonJSModule(file) {\n",
                 "	for i, file := range c.files {\n		if c.program.AddsNothing(i) {\n			continue\n		}\n		if !ast.IsExternalOrCommonJSModule(file) {\n")
    # Files without an error need not be asked for them, nor be bound again.
    program.sub("	return p.collectDiagnostics(ctx, sourceFile, false /*concurrent*/, func(_ context.Context, file *ast.SourceFile) []*ast.Diagnostic {\n",
                "	if p.notes != nil && p.notes.clean {\n		return nil\n	}\n	return p.collectDiagnostics(ctx, sourceFile, false /*concurrent*/, func(_ context.Context, file *ast.SourceFile) []*ast.Diagnostic {\n", 2)
    program.sub("func (p *Program) bindSourceFiles(ctx context.Context) {\n", "func (p *Program) bindSourceFiles(ctx context.Context) {\n	if p.notes != nil && p.notes.clean {\n		return\n	}\n")
    # Checkers belong to processes: see overlay/internal/compiler/workers.go. The assignment of files stays upstream's,
    # but it is made before the checkers, and a checker that has nothing to check is made only if emit needs it.
    pool.sub("	fileAssociations   map[*ast.SourceFile]*checker.Checker\n", """	fileAssociations   map[*ast.SourceFile]int
	skipped            []bool // skips for each file of the program
	active             []bool // the checkers that have files to check
	owners             []int  // the process of each checker
	workers            *workers
	only               map[*ast.SourceFile]bool // if set, other files need no check: see incremental.go
	statements         map[*ast.SourceFile]map[*ast.Node]bool // likewise the other statements of these files
	tookOver           bool // whether the memory for collectTakingOver is used
	noGlobals          bool // whether checkers that are not made yet would have no global errors: see common.go
	declarer           *declarer        // after a check with the common checker
	declaring          *checker.Checker // set while that looks for errors in declarations
	stopDeclaring      uint32           // see declarer.stop
	badOwner           uint32           // shared first bad file index+1 per checker owner: see common.go
	activeFiles        uint32           // shared active giant file state (4 words/worker) for intra-file warming
	sched              *commonSchedule  // import-ready max-weight file queue for collectInCommon
	cleanLibrary       bool // the prepared library files are known to have no errors: see prepared.go
""")
    pool.sub("""		checkerCount := len(p.checkers)
		wg := core.NewWorkGroup(core.WorkGroupConcurrency(p.program.SingleThreaded()))
		for i := range checkerCount {
			wg.Queue(func() {
				p.checkers[i], p.locks[i] = checker.NewChecker(p.program)
			})
		}

		wg.RunAndWait()

""", """		checkerCount := len(p.checkers)
		if p.only != nil && p.associations == nil {
			if limitedWeight(p.only, p.statements) < singleCheckerWeight {
				p.associations = make([]int, len(p.program.files))
			}
		}
""")
    pool.sub("""		p.fileAssociations = make(map[*ast.SourceFile]*checker.Checker, len(p.program.files))
		for i, file := range p.program.files {
			p.fileAssociations[file] = p.checkers[associations[i]]
		}
	})
}
""", """		p.fileAssociations = make(map[*ast.SourceFile]int, len(p.program.files))
		p.active = make([]bool, checkerCount)
		p.skipped = make([]bool, len(p.program.files))
		p.cleanLibrary = p.program.hasCleanLibrary()
		weight := 0
		for i, file := range p.program.files {
			p.fileAssociations[file] = associations[i]
			p.skipped[i] = p.only != nil && !p.only[file] || p.program.skipsFile(i) || p.cleanLibrary && isPrepared(file)
			if !p.skipped[i] {
				p.active[associations[i]] = true
				weight += int(p.program.note(i).weight)
			}
		}
		activeCount := 0
		for _, active := range p.active {
			if active {
				activeCount++
			}
		}
		if activeCount == 0 && p.only == nil {
			// The first checker still reports missing global types.
			p.active[0] = true
			activeCount = 1
		}
		// Bind first: the processes share what exists when they are made.
		p.program.BindSourceFiles()
		p.workers = startWorkers(activeCount, weight, len(p.program.files))
		p.owners = make([]int, checkerCount)
		next := 0
		for i, active := range p.active {
			if active {
				p.owners[i] = next % p.workers.count
				next++
			}
		}
	})
}

// skips reports whether a file needs no checker.
func (p *checkerPool) skips(file *ast.SourceFile) bool {
	return p.only != nil && !p.only[file] || p.program.SkipTypeChecking(file, false) || p.cleanLibrary && isPrepared(file)
}

// owned returns the checker with an index, or nil if it belongs to another process.
func (p *checkerPool) owned(idx int) *checker.Checker {
	if p.owners[idx] != p.workers.rank {
		return nil
	}
	return p.checker(idx)
}

func (p *checkerPool) checker(idx int) *checker.Checker {
	if p.checkers[idx] == nil {
		p.checkers[idx], p.locks[idx] = checker.NewChecker(p.program)
		p.checkers[idx].Statements = p.statements
		p.checkers[idx].StartSharing(idx, func(file *ast.SourceFile) int { return p.fileAssociations[file] })
	}
	return p.checkers[idx]
}
""")
    pool.sub("	c := p.checkers[0]\n", "	c := p.checker(0)\n")
    pool.sub("	return p.fileAssociations[file], noop\n", "	if p.declaring != nil {\n		return p.declaring, noop\n	}\n	return p.checker(p.fileAssociations[file]), noop\n")
    pool.sub("	c := p.fileAssociations[file]\n	idx := slices.Index(p.checkers, c)\n", "	idx := p.fileAssociations[file]\n	c := p.checker(idx)\n")
    pool.sub("	return p.checkers[0], noop\n", "	return p.checker(0), noop\n")
    pool.body("checkerPool.forEachCheckerParallel", """
	p.createCheckers()
	for idx, active := range p.active {
		if active {
			if c := p.owned(idx); c != nil {
				cb(idx, c)
			}
		}
	}
""")
    pool.body("checkerPool.GetGlobalDiagnostics", """
	p.createCheckers()
	globalDiagnostics := make([][]*ast.Diagnostic, len(p.checkers))
	collect := func(idx int, checker *checker.Checker) {
		globalDiagnostics[idx] = checker.GetGlobalDiagnostics()
	}
	if p.noGlobals {
		for idx, checker := range p.checkers {
			if checker != nil {
				collect(idx, checker)
			}
		}
	} else {
		p.forEachCheckerParallel(collect)
	}
	p.program.shareDiagnostics(p.workers, globalDiagnostics)
	return SortAndDeduplicateDiagnostics(slices.Concat(globalDiagnostics...))
""")
    pool.body("checkerPool.forEachCheckerGroupDo", """
	p.program.bindSourceFiles(ctx)
	p.createCheckers()
	for idx, active := range p.active {
		if !active {
			continue
		}
		if c := p.owned(idx); c != nil {
			for i, file := range files {
				if p.fileAssociations[file] == idx && !p.skips(file) {
					cb(c, i, file)
				}
			}
		}
	}
	if p.workers.rank == 0 {
		// The callback does not use a checker for these.
		for i, file := range files {
			if p.skips(file) {
				cb(nil, i, file)
			}
		}
	}
""")
    pool.sub("""	for i, file := range files {
		idx := slices.Index(p.checkers, p.fileAssociations[file])
		groups[idx] = append(groups[idx], i)
	}
""", """	for i, file := range files {
		if idx := p.fileAssociations[file]; p.owners[idx] == p.workers.rank {
			groups[idx] = append(groups[idx], i)
		}
	}
""")
    pool.sub("// groupFilesByChecker returns the indices of files grouped by the checker each file is associated with.", "// groupFilesByChecker returns the indices of the files that this process owns, grouped by checker.")
    program.sub("	compilerCheckerPool *checkerPool\n", "	compilerCheckerPool *checkerPool\n	fileIndices         map[*ast.SourceFile]int\n")
    program.sub("""	diagnostics := make([][]*ast.Diagnostic, len(sourceFiles))
	if p.compilerCheckerPool != nil {
""", """	diagnostics := make([][]*ast.Diagnostic, len(sourceFiles))
	if p.compilerCheckerPool != nil && p.compilerCheckerPool.canTakeOver(sourceFiles) {
		p.compilerCheckerPool.collectTakingOver(diagnostics, func(c *checker.Checker, file *ast.SourceFile) []*ast.Diagnostic {
			return collect(ctx, c, file)
		})
	} else if p.compilerCheckerPool != nil {
""")
    program.sub("""			diagnostics[fileIndex] = collect(ctx, c, file)
		})
""", """			diagnostics[fileIndex] = collect(ctx, c, file)
		})
		p.shareDiagnostics(p.compilerCheckerPool.workers, diagnostics)
""")
    program.sub("""	compilerOptions := p.Options()
	if p.SkipTypeChecking(sourceFile, false) {
		return nil
	}
	var previousGlobals""", """	compilerOptions := p.Options()
	if p.SkipTypeChecking(sourceFile, false) || p.compilerCheckerPool != nil && p.compilerCheckerPool.skips(sourceFile) {
		return nil
	}
	var previousGlobals""")
    # Another process can have found the type of a node, but the symbols of nodes are not common.
    f["checker/nodebuilderimpl.go"].sub("""	links := b.ch.symbolNodeLinks.TryGet(node)
	if links == nil {
		return nil
	}
	return links.resolvedSymbol
""", """	links := b.ch.symbolNodeLinks.TryGet(node)
	if InCommon && (links == nil || links.resolvedSymbol == nil) {
		return b.ch.symbolOfTypeNode(node)
	}
	if links == nil {
		return nil
	}
	return links.resolvedSymbol
""")
    f["checker/checker.go"].sub("""func (c *Checker) getTypeFromImportTypeNode(node *ast.Node) *Type {
	links := c.typeNodeLinks.Get(node)
	if links.resolvedType == nil {
""", """func (c *Checker) getTypeFromImportTypeNode(node *ast.Node) *Type {
	links := c.typeNodeLinks.Get(node)
	if links.resolvedType == nil || node == c.importAgain {
""")
    f["checker/checker.go"].sub("type Checker struct {\n", "type Checker struct {\n	importAgain *ast.Node // see symbolOfTypeNode\n")
    # The search for a similar name asks what an alias stands for. Where that is the type of an expression, which can lead
    # back to the place with the unknown name, the errors depend on what was asked before.
    f["checker/checker.go"].sub("""			alias := c.tryResolveAlias(candidate)
""", """			if d := c.getDeclarationOfAliasSymbol(candidate); d != nil && ast.IsExportAssignment(d) && !ast.IsEntityName(d.Expression()) {
				c.memos.expanded = true
			}
			alias := c.tryResolveAlias(candidate)
""")
    # Most files import the same few modules.
    f["symlinks/knownsymlinks.go"].sub("""	forEachResolvedModule(func(resolution *module.ResolvedModule, moduleName string, mode core.ResolutionMode, filePath tspath.PathKey) {
		cache""", """	seen := make(map[tspath.RootedFilePath]tspath.RootedFilePath)
	forEachResolvedModule(func(resolution *module.ResolvedModule, moduleName string, mode core.ResolutionMode, filePath tspath.PathKey) {
		if resolution.OriginalPath == "" || seen[resolution.OriginalPath] == resolution.ResolvedFileName {
			return
		}
		seen[resolution.OriginalPath] = resolution.ResolvedFileName
		cache""")
    # What the declarations of a file name in others: see checker/named.go.
    f["checker/checker.go"].sub("type Checker struct {\n", "type Checker struct {\n	named *Named // what is noted now, or nil\n	hiddenCircles int // see CirclesMet\n	discarded int // errors that were met in the text of others, see addDiagnostic\n	modulesByImporter map[importsOfFile][]*ast.Symbol // see importedModules\n	containerParts map[int]*containerPart // see containers.go\n	nextContainers uint32 // a word that all processes have: the first part that none has begun\n")
    # Which modules a file imports is asked for each symbol that a declaration of it names.
    f["checker/symbolaccessibility.go"].regex(
        r"^\t\tfor _, importRef := range containingFile\.Imports\(\) \{\n(?:.*\n)*?\t\t\tif resolvedModule == nil \{\n\t\t\t\tcontinue\n\t\t\t\}\n",
        "\t\tfor _, resolvedModule := range c.importedModules(containingFile, enclosingDeclaration) {\n")
    f["checker/symbolaccessibility.go"].drop("Checker.getExternalModuleContainers", "Checker.buildExternalModuleContainerIndex",
                                             "externalModuleContainerIndex.add")
    c = f["checker/checker.go"]
    begin = c.text.index("	var (\n		contextSpecifier *ast.Node\n")
    end = c.text.index("	resolvedModule := c.program.GetResolvedModule(importingSourceFile, moduleReference, mode)\n", begin)
    mode = c.text[begin:end].split("	)\n\n", 1)[1].replace("mode = c.program.", "return c.program.").rstrip()
    c.text = c.text[:begin] + "	mode := c.modeOfImport(location, importingSourceFile)\n" + c.text[end:] + f"""
func (c *Checker) modeOfImport(location *ast.Node, importingSourceFile *ast.SourceFile) core.ResolutionMode {{
	var contextSpecifier *ast.Node
{mode}
}}
"""
    # Only an assignment to a property that the binder gave a symbol adds to a declaration, and few files have any.
    f["transformers/declarations/transform.go"].sub("""	tx.cjsExportAssignmentVisitor.VisitNode(node.AsNode()) // collect nested module.exports= assignments
	tx.expressionVisitor.VisitNode(node.AsNode())          // collect expando members (requires any export assignment be located in advance)
""", """	if ast.IsInJSFile(node.AsNode()) {
		tx.cjsExportAssignmentVisitor.VisitNode(node.AsNode()) // collect nested module.exports= assignments
	}
	if ast.IsInJSFile(node.AsNode()) || assignsToProperty(node.AsNode()) {
		tx.expressionVisitor.VisitNode(node.AsNode()) // collect expando members (requires any export assignment be located in advance)
	}
""")
    f["transformers/declarations/transform.go"].text += """
type assignmentFinder struct {
	found bool
}

func (f *assignmentFinder) BindChild(node *ast.Node) {
	if f.found {
		return
	}
	if node.Kind == ast.KindBinaryExpression {
		if symbol := node.Symbol(); symbol != nil && symbol.Flags()&ast.SymbolFlagsAssignment != 0 {
			f.found = true
			return
		}
	}
	ast.BindChildren(node, f)
}

func assignsToProperty(file *ast.Node) bool {
	f := &assignmentFinder{}
	ast.BindChildren(file, f)
	return f.found
}
"""
    f["checker/symbolaccessibility.go"].sub("""	return c.getAccessibleSymbolChainEx(accessibleSymbolChainContext{symbol, enclosingDeclaration, meaning, useOnlyExternalAliasing, make(map[ast.SymbolId]map[symbolTableID]struct{})})
""", """	chain := c.getAccessibleSymbolChainEx(accessibleSymbolChainContext{symbol, enclosingDeclaration, meaning, useOnlyExternalAliasing, make(map[ast.SymbolId]map[symbolTableID]struct{})})
	c.noteNamed(symbol)
	c.noteNamed(chain...)
	return chain
""")
    f["checker/nodebuilderimpl.go"].sub("""overrideImportMode core.ResolutionMode) moduleSpecifierResult {
""", """overrideImportMode core.ResolutionMode) moduleSpecifierResult {
	if b.ch.named != nil {
		b.ch.named.Specifies = true
		b.ch.noteNamed(symbol)
	}
""")
    program.body("Program.GetDeclarationDiagnostics", """
	if pool := p.compilerCheckerPool; sourceFile == nil && pool != nil {
		pool.createCheckers()
		if pool.declaresInCommon(ctx) {
			return nil
		}
		diagnostics := p.collectDiagnosticsFromFiles(ctx, p.files, true, func(ctx context.Context, file *ast.SourceFile) []*ast.Diagnostic {
			if pool.owners[pool.fileAssociations[file]] != pool.workers.rank {
				return nil
			}
			return p.getDeclarationDiagnosticsForFile(ctx, file)
		})
		p.shareDiagnostics(pool.workers, diagnostics)
		return filterAndSortDiagnostics(slices.Concat(diagnostics...))
	}
	return p.collectDiagnostics(ctx, sourceFile, true /*concurrent*/, p.getDeclarationDiagnosticsForFile)
""")
    program.sub("""	// collect results from emit, preserving input order
""", """	if p.compilerCheckerPool != nil && !p.SingleThreaded() {
		p.shareEmitResults(p.compilerCheckerPool.workers, emitters)
	}

	// collect results from emit, preserving input order
""")

    # A node or symbol is known by its position in memory. This saves the ids that upstream stores.
    f["ast/ast.go"].sub("	id     atomic.Uint64\n", "")
    # Several processes can report errors in one file.
    f["ast/ast.go"].sub("""			lineMap = core.ComputeECMALineStarts(node.Text())
			node.ecmaLineMap = lineMap
""", """			lineMap = words.PublishSlice(&node.ecmaLineMap, []core.TextPos(core.ComputeECMALineStarts(node.Text())))
""")
    f["ast/ast.go"].sub('	"github.com/microsoft/TypeScript/tsc/internal/spanmap"\n', '	"github.com/microsoft/TypeScript/tsc/internal/goosert/words"\n	"github.com/microsoft/TypeScript/tsc/internal/spanmap"\n')
    symbols.sub("	id         atomic.Uint64\n", "")
    ids = f["ast/utilities.go"]
    ids.text = re.sub(r"(?s)// Atomic ids\n.*?(?=func GetMembers\()", """// The position of a node or symbol in memory is its id. It is the same in all processes that share the memory.

func GetNodeId(node *Node) NodeId { return NodeId(words.Of(node)) }

func GetSymbolId(symbol *Symbol) SymbolId { return SymbolId(words.Of(symbol)) }

""", ids.text)
    # Nobody asks for suggestions, so do no work that only finds some.
    checker.body("Checker.checkContextualDeprecations", "")
    checker.body("Checker.checkDeprecatedSignature", "")
    checker.body("Checker.checkDeprecatedProperty", "")
    checker.body("Checker.IsDeprecatedDeclaration", "\treturn false")
    checker.body("Checker.isDeprecatedSymbol", "\treturn false")
    checker.body("Checker.errorOrSuggestion", "\tif isError {\n\t\tc.addDiagnostic(NewDiagnosticForNode(location, message, args...))\n\t}")
    checker.body("Checker.addErrorOrSuggestion", "\tif isError {\n\t\tc.addDiagnostic(diagnostic)\n\t}")
    checker.sub("func (c *Checker) reportImplicitAny(declaration *ast.Node, t *Type, wideningKind WideningKind) {\n",
                "func (c *Checker) reportImplicitAny(declaration *ast.Node, t *Type, wideningKind WideningKind) {\n\tif !c.noImplicitAny {\n\t\treturn\n\t}\n")
    checker.sub("""		symbol := c.getResolvedSymbolOrNil(node)
		if symbol != nil {
			if core.Some(symbol.Declarations(), func(d *ast.Node) bool { return ast.IsTypeDeclaration(d) && c.IsDeprecatedDeclaration(d) }) {
				c.addDeprecatedSuggestion(c.getDeprecatedSuggestionNode(node), symbol.Declarations(), symbol.Name())
			}
		}""", "")
    checker.sub("""	if ast.IsImportSpecifier(node) {
		targetSymbol := c.resolveAliasWithDeprecationCheck(symbol, node)
		if c.isDeprecatedSymbol(targetSymbol) && targetSymbol.Declarations() != nil {
			c.addDeprecatedSuggestion(node, targetSymbol.Declarations(), targetSymbol.Name())
		}
	}""", "")
    checker.sub("""	targetSymbol := c.resolveAliasWithDeprecationCheck(localOrExportSymbol, node)
	if len(targetSymbol.Declarations()) != 0 && c.isDeprecatedSymbol(targetSymbol) && c.isUncalledFunctionReference(node, targetSymbol) {
		c.addDeprecatedSuggestion(node, targetSymbol.Declarations(), node.Text())
	}""", "")
    checker.sub("""		if indexInfo.declaration != nil && c.IsDeprecatedDeclaration(indexInfo.declaration) {
			c.addDeprecatedSuggestion(right, []*ast.Node{indexInfo.declaration}, right.Text())
		}""", "")
    checker.sub("""		targetPropSymbol := c.resolveAliasWithDeprecationCheck(prop, right)
		if c.isDeprecatedSymbol(targetPropSymbol) && c.isUncalledFunctionReference(node, targetPropSymbol) && targetPropSymbol.Declarations() != nil {
			c.addDeprecatedSuggestion(right, targetPropSymbol.Declarations(), right.Text())
		}""", "")
    checker.sub("""			if accessFlags&AccessFlagsReportDeprecated != 0 && accessNode != nil && len(prop.Declarations()) != 0 && c.isDeprecatedSymbol(prop) && c.isUncalledFunctionReference(accessNode, prop) {
				var deprecatedNode *ast.Node
				if accessExpression != nil {
					deprecatedNode = accessExpression.AsElementAccessExpression().ArgumentExpression
				} else if ast.IsIndexedAccessTypeNode(accessNode) {
					deprecatedNode = accessNode.AsIndexedAccessTypeNode().IndexType
				} else {
					deprecatedNode = accessNode
				}
				c.addDeprecatedSuggestion(deprecatedNode, prop.Declarations(), propName)
			}""", "")
    # checkIdentifierWorker: fast exit when FlowNode == nil and defer isNeverInitialized / isSpreadDestructuringAssignmentTarget.
    checker.sub("""	t = c.getNarrowableTypeForReference(t, node, checkMode)
	// The declaration container is the innermost function that encloses the declaration of the variable
	// or parameter. The flow container is the innermost function starting with which we analyze the control
	// flow graph to determine the control flow based type.
	isParameter := ast.GetRootDeclaration(declaration).Kind == ast.KindParameter
	declarationContainer := c.getControlFlowContainer(declaration)
	flowContainer := c.getControlFlowContainer(node)
	isOuterVariable := flowContainer != declarationContainer
	isSpreadDestructuringAssignmentTarget := node.Parent != nil && node.Parent.Parent != nil && ast.IsSpreadAssignment(node.Parent) && c.isDestructuringAssignmentTarget(node.Parent.Parent)
	isModuleExports := symbol.Flags()&ast.SymbolFlagsModuleExports != 0
	typeIsAutomatic := t == c.autoType || t == c.autoArrayType
	isAutomaticTypeInNonNull := typeIsAutomatic && node.Parent.Kind == ast.KindNonNullExpression
	// When the control flow originates in a function expression, arrow function, method, or accessor, and
	// we are referencing a closed-over const variable or parameter or mutable local variable past its last
	// assignment, we extend the origin of the control flow analysis to include the immediately enclosing
	// control flow container.
	for flowContainer != declarationContainer &&
		(ast.IsFunctionExpressionOrArrowFunction(flowContainer) || ast.IsObjectLiteralOrClassExpressionMethodOrAccessor(flowContainer)) &&
		(c.isConstantVariable(localOrExportSymbol) && t != c.autoArrayType || c.isParameterOrMutableLocalVariable(localOrExportSymbol) && c.isPastLastAssignment(localOrExportSymbol, node)) {
		flowContainer = c.getControlFlowContainer(flowContainer)
	}
	// We only look for uninitialized variables in strict null checking mode, and only when we can analyze
	// the entire control flow graph from the variable's declaration (i.e. when the flow container and
	// declaration container are the same).
	isNeverInitialized := immediateDeclaration != nil && ast.IsVariableDeclaration(immediateDeclaration) && !ast.IsForInOrOfStatement(immediateDeclaration.Parent.Parent) &&
		immediateDeclaration.Initializer() == nil && immediateDeclaration.AsVariableDeclaration().ExclamationToken == nil &&
		c.isMutableLocalVariableDeclaration(immediateDeclaration) && !c.isSymbolAssignedDefinitely(symbol)
	assumeInitialized := isParameter ||
		isAlias ||
		(isOuterVariable && !isNeverInitialized) ||
		isSpreadDestructuringAssignmentTarget ||
		isModuleExports ||
		c.isSameScopedBindingElement(node, declaration) ||
		t != c.autoType && t != c.autoArrayType && (!c.strictNullChecks || t.flags&(TypeFlagsAnyOrUnknown|TypeFlagsVoid) != 0 || IsInTypeQuery(node) || c.isInAmbientOrTypeNode(node) || node.Parent.Kind == ast.KindExportSpecifier) ||
		ast.IsNonNullExpression(node.Parent) ||
		ast.IsVariableDeclaration(declaration) && declaration.AsVariableDeclaration().ExclamationToken != nil ||
		declaration.Flags&ast.NodeFlagsAmbient != 0""", """	t = c.getNarrowableTypeForReference(t, node, checkMode)
	typeIsAutomatic := t == c.autoType || t == c.autoArrayType
	if !typeIsAutomatic && !c.flowAnalysisDisabled && node.AsIdentifier().FlowNode == nil {
		return t
	}
	isParameter := !isAlias && (declaration.Kind == ast.KindParameter || (declaration.Kind == ast.KindBindingElement && ast.GetRootDeclaration(declaration).Kind == ast.KindParameter))
	flowContainer := c.getControlFlowContainer(node)
	declarationContainer := flowContainer
	if localOrExportSymbol.Flags()&ast.SymbolFlagsVariable != 0 {
		if !(declaration.Kind == ast.KindParameter && declaration.Parent == flowContainer) &&
			!(declaration.Kind == ast.KindVariableDeclaration && declaration.Parent != nil && declaration.Parent.Parent != nil && declaration.Parent.Parent.Parent == flowContainer) {
			declarationContainer = c.getControlFlowContainer(declaration)
		}
	}
	isOuterVariable := flowContainer != declarationContainer
	isAutomaticTypeInNonNull := typeIsAutomatic && node.Parent.Kind == ast.KindNonNullExpression
	for flowContainer != declarationContainer &&
		(ast.IsFunctionExpressionOrArrowFunction(flowContainer) || ast.IsObjectLiteralOrClassExpressionMethodOrAccessor(flowContainer)) &&
		(c.isConstantVariable(localOrExportSymbol) && t != c.autoArrayType || c.isParameterOrMutableLocalVariable(localOrExportSymbol) && c.isPastLastAssignment(localOrExportSymbol, node)) {
		flowContainer = c.getControlFlowContainer(flowContainer)
	}
	assumeInitialized := isParameter || isAlias
	if !assumeInitialized && isOuterVariable {
		isNeverInitialized := immediateDeclaration != nil && ast.IsVariableDeclaration(immediateDeclaration) && !ast.IsForInOrOfStatement(immediateDeclaration.Parent.Parent) &&
			immediateDeclaration.Initializer() == nil && immediateDeclaration.AsVariableDeclaration().ExclamationToken == nil &&
			c.isMutableLocalVariableDeclaration(immediateDeclaration) && !c.isSymbolAssignedDefinitely(symbol)
		assumeInitialized = !isNeverInitialized
	}
	if !assumeInitialized {
		assumeInitialized = (node.Parent != nil && node.Parent.Parent != nil && ast.IsSpreadAssignment(node.Parent) && c.isDestructuringAssignmentTarget(node.Parent.Parent)) ||
			symbol.Flags()&ast.SymbolFlagsModuleExports != 0 ||
			c.isSameScopedBindingElement(node, declaration) ||
			!typeIsAutomatic && (!c.strictNullChecks || t.flags&(TypeFlagsAnyOrUnknown|TypeFlagsVoid) != 0 || IsInTypeQuery(node) || c.isInAmbientOrTypeNode(node) || node.Parent.Kind == ast.KindExportSpecifier) ||
			ast.IsNonNullExpression(node.Parent) ||
			ast.IsVariableDeclaration(declaration) && declaration.AsVariableDeclaration().ExclamationToken != nil ||
			declaration.Flags&ast.NodeFlagsAmbient != 0
	}""")
    # createUnionOrIntersectionProperty: precompute nameHash once and short-circuit isReadonlySymbol.
    checker.sub("""	syntheticFlag := ast.CheckFlagsSyntheticMethod
	mergedInstantiations := false
	for _, current := range containingType.Types() {
		t := current
		var prop *ast.Symbol
		if member, ok := getValueMemberOfResolvedObjectType(current, name, skipObjectFunctionPropertyAugment); ok {
			prop = member""", """	syntheticFlag := ast.CheckFlagsSyntheticMethod
	mergedInstantiations := false
	nameHash := ast.HashKey(name)
	for _, current := range containingType.Types() {
		t := current
		var prop *ast.Symbol
		if member, ok := getValueMemberOfResolvedObjectTypeHashed(current, name, nameHash, skipObjectFunctionPropertyAugment); ok {
			prop = member""")
    checker.sub("""			if isUnion && c.isReadonlySymbol(prop) {
				checkFlags |= ast.CheckFlagsReadonly
			} else if !isUnion && !c.isReadonlySymbol(prop) {
				checkFlags &^= ast.CheckFlagsReadonly
			}""", """			if isUnion {
				if checkFlags&ast.CheckFlagsReadonly == 0 && c.isReadonlySymbol(prop) {
					checkFlags |= ast.CheckFlagsReadonly
				}
			} else if checkFlags&ast.CheckFlagsReadonly != 0 && !c.isReadonlySymbol(prop) {
				checkFlags &^= ast.CheckFlagsReadonly
			}""")
    checker.text += """
func getValueMemberOfResolvedObjectTypeHashed(t *Type, name string, hash uint32, skipObjectFunctionPropertyAugment bool) (*ast.Symbol, bool) {
	if t.flags != TypeFlagsObject || t.objectFlags&(ObjectFlagsMapped|ObjectFlagsMembersResolved) != ObjectFlagsMembersResolved ||
		t.symbol != nil && t.symbol.Flags()&ast.SymbolFlagsValueModule != 0 {
		return nil, false
	}
	prop := t.AsStructuredType().getMemberHashed(name, hash)
	if prop == nil {
		return nil, skipObjectFunctionPropertyAugment
	}
	return prop, prop.Flags()&ast.SymbolFlagsValue != 0
}
"""
    # getTypeAtFlowNode: inline empty reduceLabels check and fast-skip non-auto array mutations.
    flow.sub("""		case flags&ast.FlowFlagsArrayMutation != 0:
			t = c.getTypeAtFlowArrayMutation(f, flow)""", """		case flags&ast.FlowFlagsArrayMutation != 0:
			if f.declaredType != c.autoType && f.declaredType != c.autoArrayType {
				flow = flow.Antecedent
				continue
			}
			t = c.getTypeAtFlowArrayMutation(f, flow)""")
    flow.sub("""		case flags&ast.FlowFlagsBranchLabel != 0:
			antecedents := getBranchLabelAntecedents(flow, f.reduceLabels)""", """		case flags&ast.FlowFlagsBranchLabel != 0:
			antecedents := flow.Antecedents
			if len(f.reduceLabels) != 0 {
				antecedents = getBranchLabelAntecedents(flow, f.reduceLabels)
			}""")
    # getUnmatchedPropertiesWorker: fast-reject with possibleNames and avoid re-searching apparentSource/target.
    f["checker/relater.go"].sub("""func (c *Checker) getUnmatchedPropertiesWorker(source *Type, target *Type, requireOptionalProperties bool, matchDiscriminantProperties bool, propsOut *[]*ast.Symbol) *ast.Symbol {
	var apparentSource, apparentTarget *Type
	var names *ast.SymbolMap
	mapped := c.mappedStateOfType(target)
	for _, targetProp := range c.getLayoutPropertiesOfType(target) {
		// TODO: remove this when we support static private identifier fields and find other solutions to get privateNamesAndStaticFields test to pass
		if isStaticPrivateIdentifierProperty(targetProp) {
			continue
		}
		if requireOptionalProperties || !mapped.isOptional(targetProp) && targetProp.CheckFlags()&ast.CheckFlagsPartial == 0 {
			if apparentSource == nil {
				apparentSource = c.getReducedApparentType(source)
				apparentTarget = c.getReducedApparentType(target)
			}
			if names == nil {
				names = namesOf(apparentSource)
			}
			if names != nil {
				if i := names.FindNamesake(targetProp); i >= 0 && c.symbolIsValue(names.SymbolAt(i)) {
					if !matchDiscriminantProperties || c.getTypeOfSymbol(c.getNamesakeOfApparentType(apparentTarget, targetProp)).flags&TypeFlagsUnit == 0 {
						continue
					}
				}
			}
			sourceProp := c.getNamesakeOfApparentType(apparentSource, targetProp)
			if sourceProp == nil || matchDiscriminantProperties {
				targetProp = c.getNamesakeOfType(target, targetProp)
			}
			if sourceProp == nil {
				if propsOut == nil {
					return targetProp
				}
				*propsOut = append(*propsOut, targetProp)
			} else if matchDiscriminantProperties {
				targetType := c.getTypeOfSymbol(targetProp)
				if targetType.flags&TypeFlagsUnit != 0 {
					sourceType := c.getTypeOfSymbol(sourceProp)
					if !(sourceType.flags&TypeFlagsAny != 0 || c.getRegularTypeOfLiteralType(sourceType) == c.getRegularTypeOfLiteralType(targetType)) {
						if propsOut == nil {
							return targetProp
						}
						*propsOut = append(*propsOut, targetProp)
					}
				}
			}
		}
	}
	return nil
}""", """func (c *Checker) getUnmatchedPropertiesWorker(source *Type, target *Type, requireOptionalProperties bool, matchDiscriminantProperties bool, propsOut *[]*ast.Symbol) *ast.Symbol {
	if !requireOptionalProperties && target.flags&TypeFlagsObject != 0 && target.done == 2 && target.reqState == 2 {
		return nil
	}
	if !matchDiscriminantProperties && source.flags&TypeFlagsObject != 0 && target.flags&TypeFlagsObject != 0 &&
		(source.objectFlags|target.objectFlags)&ObjectFlagsMapped == 0 &&
		source.objectFlags&target.objectFlags&ObjectFlagsMembersResolved != 0 &&
		(source.symbol == nil || source.symbol.Flags()&ast.SymbolFlagsValueModule == 0) &&
		(target.symbol == nil || target.symbol.Flags()&ast.SymbolFlagsValueModule == 0) {
		if source == target {
			return nil
		}
		stS, stT := source.AsStructuredType(), target.AsStructuredType()
		if stS.members == nil && stT.members == nil && stS.lazy != nil && stT.lazy != nil && stS.lazy.layout == stT.lazy.layout {
			return nil
		}
	}
	canCacheReq := !requireOptionalProperties && target.flags&TypeFlagsObject != 0 && target.done == 2
	var apparentSource, apparentTarget *Type
	var names *ast.SymbolMap
	var resolvedSource *StructuredType
	near := 0
	possible := ast.AnyName
	mapped := c.mappedStateOfType(target)
	var props []*ast.Symbol
	knownRequired := false
	if !requireOptionalProperties {
		if mapped != nil {
			mode := mapped.optionalMode()
			if mode == 1 {
				if canCacheReq {
					target.reqState = 2
				}
				return nil
			}
			if mode == 0 && mapped.layout.members.Len() >= 4 {
				props = mapped.layout.getRequiredProps()
				if len(props) == 0 {
					if canCacheReq {
						target.reqState = 2
					}
					return nil
				}
				knownRequired = true
			}
		} else if target.flags&TypeFlagsObject != 0 && target.objectFlags&ObjectFlagsMapped == 0 && target.objectFlags&ObjectFlagsMembersResolved != 0 {
			st := target.AsStructuredType()
			if st.members == nil && st.lazy != nil && st.lazy.layout.members.Len() >= 4 {
				props = st.lazy.layout.getRequiredProps()
				if len(props) == 0 {
					if canCacheReq {
						target.reqState = 2
					}
					return nil
				}
				knownRequired = true
			}
		}
	}
	if !knownRequired && canCacheReq {
		if target.reqState == 3 {
			if ex := target.AsStructuredType().extra; ex != nil && len(ex.requiredProps) > 0 {
				props = ex.requiredProps
				knownRequired = true
			}
		}
	}
	if !knownRequired {
		props = c.getLayoutPropertiesOfType(target)
	}
	reqCount := 0
	targetDirect := target.flags&TypeFlagsObject != 0 && target.objectFlags&ObjectFlagsMembersResolved != 0 && target.AsStructuredType().members != nil && (target.symbol == nil || target.symbol.Flags()&ast.SymbolFlagsValueModule == 0)
	for _, targetProp := range props {
		if !knownRequired {
			if isStaticPrivateIdentifierProperty(targetProp) {
				continue
			}
			if !(requireOptionalProperties || !mapped.isOptional(targetProp) && targetProp.CheckFlags()&ast.CheckFlagsPartial == 0) {
				continue
			}
			reqCount++
		}
		{
			if apparentSource == nil {
				apparentSource = c.getReducedApparentType(source)
				apparentTarget = c.getReducedApparentType(target)
				names = namesOf(apparentSource)
				if names != nil {
					resolvedSource = apparentSource.AsStructuredType()
					possible = c.possibleNames(apparentSource)
				}
			}
			var sourceProp *ast.Symbol
			var targetType *Type
			if !possible.MayHave(targetProp) {
				sourceProp = nil
			} else if names != nil {
				if i := names.FindNamesakeAt(targetProp, near); i >= 0 {
					near = i + 1
					if c.symbolIsValue(names.SymbolAt(i)) {
						if !matchDiscriminantProperties {
							continue
						}
						tp := targetProp
						if !targetDirect {
							tp = c.getNamesakeOfApparentType(apparentTarget, targetProp)
						}
						targetType = c.getTypeOfSymbol(tp)
						if targetType.flags&TypeFlagsUnit == 0 {
							continue
						}
						if resolvedSource.members != nil {
							sourceProp = names.SymbolAt(i)
						} else {
							sourceProp = resolvedSource.getPropertyAt(i)
						}
						targetProp = tp
					} else {
						sourceProp = c.getNamesakeOfGlobalFallback(apparentSource, resolvedSource, targetProp)
					}
				} else {
					sourceProp = c.getNamesakeOfGlobalFallback(apparentSource, resolvedSource, targetProp)
				}
			} else {
				sourceProp = c.getNamesakeOfApparentType(apparentSource, targetProp)
			}
			if sourceProp == nil {
				if !targetDirect {
					targetProp = c.getNamesakeOfType(target, targetProp)
				}
				if propsOut == nil {
					return targetProp
				}
				*propsOut = append(*propsOut, targetProp)
			} else if matchDiscriminantProperties {
				if targetType == nil {
					if !targetDirect {
						targetProp = c.getNamesakeOfType(target, targetProp)
					}
					targetType = c.getTypeOfSymbol(targetProp)
				}
				if targetType.flags&TypeFlagsUnit != 0 {
					sourceType := c.getTypeOfSymbol(sourceProp)
					if !(sourceType.flags&TypeFlagsAny != 0 || c.getRegularTypeOfLiteralType(sourceType) == c.getRegularTypeOfLiteralType(targetType)) {
						if propsOut == nil {
							return targetProp
						}
						*propsOut = append(*propsOut, targetProp)
					}
				}
			}
		}
	}
	if !knownRequired && canCacheReq && target.reqState == 0 {
		if reqCount == 0 {
			target.reqState = 2
		} else if len(props) >= 16 && reqCount*2 < len(props) {
			reqs := make([]*ast.Symbol, 0, reqCount)
			for _, tp := range props {
				if !isStaticPrivateIdentifierProperty(tp) && !mapped.isOptional(tp) && tp.CheckFlags()&ast.CheckFlagsPartial == 0 {
					reqs = append(reqs, tp)
				}
			}
			st := target.AsStructuredType()
			ex := st.extra
			if ex == nil {
				ex = words.Publish(&st.extra, c.structuredTypeExtraArena.New())
			}
			words.PublishSlice(&ex.requiredProps, reqs)
			target.reqState = 3
		} else {
			target.reqState = 1
		}
	}
	return nil
}""")
    # Parser: devirtualize parseList, parseListIndex, and parseDelimitedList to eliminate closure allocs and call_Parser_to_Node.
    pgo = f["parser/parser.go"]
    pgo.sub("			elt := parseElement(p, len(p.listStack)-start)\n", """			var elt *ast.Node
			if kind == PCSourceElements {
				elt = p.parseToplevelStatement(len(p.listStack) - start)
			} else {
				elt = parseElement(p, len(p.listStack)-start)
			}
""")
    pgo.body("Parser.parseList", """	pos := p.nodePos()
	saveParsingContexts := p.parsingContexts
	p.parsingContexts |= 1 << kind
	outerReparseList := p.reparseList
	p.reparseList = nil
	start := len(p.listStack)
	for !p.isListTerminator(kind) {
		if p.isListElement(kind, false /*inErrorRecovery*/) {
			var elt *ast.Node
			switch kind {
			case PCBlockStatements, PCSwitchClauseStatements:
				elt = p.parseStatement()
			case PCTypeMembers:
				elt = p.parseTypeMember()
			case PCClassMembers:
				elt = p.parseClassElement()
			case PCSwitchClauses:
				elt = p.parseCaseOrDefaultClause()
			case PCJsxAttributes:
				elt = p.parseJsxAttribute()
			default:
				elt = parseElement(p)
			}
			if len(p.reparseList) != 0 {
				for _, e := range p.reparseList {
					if (ast.IsJSTypeAliasDeclaration(e) || ast.IsJSImportDeclaration(e)) && kind != PCSourceElements && kind != PCBlockStatements {
						outerReparseList = append(outerReparseList, e)
					} else {
						p.listStack = append(p.listStack, e)
					}
				}
				p.reparseList = nil
			}
			p.listStack = append(p.listStack, elt)
			continue
		}
		if p.abortParsingListOrMoveToNextToken(kind) {
			break
		}
	}
	p.reparseList = outerReparseList
	p.parsingContexts = saveParsingContexts
	return p.newNodeList(core.NewTextRange(pos, p.nodePos()), p.takeList(start))""")
    pgo.sub("			element := parseElement(p)\n", """			var element *ast.Node
			switch kind {
			case PCTypeArguments:
				element = p.parseType()
			case PCArgumentExpressions:
				element = p.parseArgumentExpression()
			case PCObjectLiteralMembers:
				element = p.parseObjectLiteralElement()
			case PCArrayLiteralMembers:
				element = p.parseArgumentOrArrayLiteralElement()
			case PCTypeParameters:
				element = p.parseTypeParameter()
			case PCArrayBindingElements:
				element = p.parseArrayBindingElement()
			case PCObjectBindingElements:
				element = p.parseObjectBindingElement()
			case PCEnumMembers:
				element = p.parseEnumMember()
			case PCImportAttributes:
				element = p.parseImportAttribute()
			case PCTupleElementTypes:
				element = p.parseTupleElementNameOrTupleElementType()
			default:
				element = parseElement(p)
			}
""")
    grammar = f["checker/grammarchecks.go"]
    grammar.body("Checker.checkGrammarNumericLiteral", "")
    grammar.sub('	"github.com/microsoft/TypeScript/tsc/internal/jsnum"\n', "")
    # Only literals and unions differ with the context.
    checker.sub("""	t := c.checkExpressionEx(node, checkMode)
	switch {
	case c.isConstContext(node):
""", """	t := c.checkExpressionEx(node, checkMode)
	if t.flags&(TypeFlagsLiteral|TypeFlagsEnumLike|TypeFlagsUniqueESSymbol|TypeFlagsUnion) == 0 {
		return t
	}
	switch {
	case c.isConstContext(node):
""")
    checker.sub("		isReadonly := c.isConstContext(node)\n",
                "		isReadonly := (hasComputedStringProperty || hasComputedNumberProperty || hasComputedSymbolProperty) && c.isConstContext(node)\n")
    # A question about a statement goes back over all earlier ones that no label ends. Remember the answer in some places.
    flow.sub("""		flags := flow.Flags
		if flags&ast.FlowFlagsShared != 0 {
			if !noCacheCheck && len(f.reduceLabels) == 0 {
""", """		flags := flow.Flags
		if flags&ast.FlowFlagsShared != 0 || uint32(words.Of(flow))*0x9e3779b1>>27 == 0 {
			if !noCacheCheck && len(f.reduceLabels) == 0 {
""")
    # What kinds of types a union has is asked for every value that it is the context of.
    f["checker/types.go"].sub("	types                                       []*Type\n	propertyCache ",
                              "	types                                       []*Type\n	kinds                                       TypeFlags // see kindsOf\n	propertyCache ")
    checker.body("Checker.maybeTypeOfKind", "	return t.flags&kind != 0 || t.flags&TypeFlagsUnionOrIntersection != 0 && kindsOf(t)&kind != 0")
    checker.text += """
// kindsOf returns the flags of a type and, if it is a union or an intersection, of all types in it. Processes that do
// this at the same time store the same.
func kindsOf(t *Type) TypeFlags {
	if t.flags&TypeFlagsUnionOrIntersection == 0 {
		return t.flags
	}
	data := t.AsUnionOrIntersectionType()
	if data.kinds == 0 {
		kinds := t.flags
		for _, s := range data.types {
			kinds |= kindsOf(s)
		}
		data.kinds = kinds
	}
	return data.kinds
}
"""
    # Split CompareTypes into a tiny leaf fast path (no go_any shadow stack, inlinable) + compareTypesSlow.
    f["checker/utilities.go"].sub("""func CompareTypes(t1, t2 *Type) int {
	if t1 == t2 {
		return 0
	}
	if t1 == nil {
		return -1
	}
	if t2 == nil {
		return 1
	}
	if t1.checker != t2.checker {
		panic("Cannot compare types from different checkers")
	}""", """func CompareTypes(t1, t2 *Type) int {
	if t1 == t2 {
		return 0
	}
	if t1 == nil {
		return -1
	}
	if t2 == nil {
		return 1
	}
	f1, f2 := t1.flags, t2.flags
	if t1.checker == t2.checker {
		if f1 != f2 && (f1|f2)&(TypeFlagsEnumLiteral|TypeFlagsEnum) == 0 {
			return int(f1) - int(f2)
		}
		if f1 == f2 && f1&(TypeFlagsAny|TypeFlagsUnknown|TypeFlagsString|TypeFlagsNumber|TypeFlagsBoolean|TypeFlagsBigInt|TypeFlagsESSymbol|TypeFlagsVoid|TypeFlagsUndefined|TypeFlagsNull|TypeFlagsNever|TypeFlagsNonPrimitive) != 0 && t1.alias == nil && t2.alias == nil && t1.symbol == nil && t2.symbol == nil {
			return int(t1.id) - int(t2.id)
		}
	}
	return compareTypesSlow(t1, t2)
}

func compareTypesSlow(t1, t2 *Type) int {
	if t1.flags&t2.flags&TypeFlagsStringLiteral != 0 && t1.flags == t2.flags && t1.flags&TypeFlagsEnumLiteral == 0 && t1.alias == nil && t2.alias == nil {
		if c := strings.Compare(t1.AsLiteralType().value.(string), t2.AsLiteralType().value.(string)); c != 0 {
			return c
		}
		return int(t1.id) - int(t2.id)
	}
	if t1.checker != t2.checker {
		panic("Cannot compare types from different checkers")
	}""")
    # The types that are being compared are asked for their recursion identity again and again.
    relater = f["checker/relater.go"]
    relater.sub("""func (c *Checker) isDeeplyNestedType(t *Type, stack []*Type, maxDepth int) bool {
	if len(stack) >= maxDepth {
		target := getRecursionIdentityTarget(t)
		if target.flags&TypeFlagsIntersection != 0 {
			for _, t := range target.Types() {
				if c.isDeeplyNestedType(t, stack, maxDepth) {
					return true
				}
			}
		} else {
			identity := getRecursionIdentityFromTarget(target)
			count := 0
			lastTypeId := TypeId(0)
			for _, t := range stack {
				if hasMatchingRecursionIdentity(t, identity) {
					// We only count occurrences with a higher type id than the previous occurrence, since higher
					// type ids are an indicator of newer instantiations caused by recursion.
					if t.id >= lastTypeId {
						count++
						if count >= maxDepth {
							return true
						}
					}
					lastTypeId = t.id
				}
			}
		}
	}
	return false
}""", """func (c *Checker) isDeeplyNestedType(t *Type, stack []*Type, maxDepth int, known *[]knownRecursionId) bool {
	if len(stack) < maxDepth {
		return false
	}
	return c.isDeeplyNestedTypeWork(t, stack, maxDepth, known)
}

func (c *Checker) isDeeplyNestedTypeWork(t *Type, stack []*Type, maxDepth int, known *[]knownRecursionId) bool {
	target := getRecursionIdentityTarget(t)
	if target.flags&TypeFlagsIntersection != 0 {
		return c.isDeeplyNestedIntersectionSlow(target, stack, maxDepth, known)
	}
	identity := getRecursionIdentityFromTarget(target)
	ids := *known
	if len(ids) > len(stack) {
		ids = ids[:len(stack)]
		*known = ids
	} else if len(ids) < len(stack) {
		ids = fillKnownRecursionIdsSlow(t, identity, stack, known)
	}
	if maxDepth >= 2 && ids[len(stack)-1].seen2&recursionBit(identity) == 0 {
		return false
	}
	return c.countDeeplyNestedSlow(identity, stack, ids, maxDepth)
}

func (c *Checker) isDeeplyNestedIntersectionSlow(target *Type, stack []*Type, maxDepth int, known *[]knownRecursionId) bool {
	for _, mt := range target.Types() {
		if c.isDeeplyNestedTypeWork(mt, stack, maxDepth, known) {
			return true
		}
	}
	return false
}

func fillKnownRecursionIdsSlow(t *Type, identity RecursionId, stack []*Type, known *[]knownRecursionId) []knownRecursionId {
	ids := *known
	for i := len(ids); i < len(stack); i++ {
		st := stack[i]
		var prev1, prev2 uint64
		if i > 0 {
			prev1, prev2 = ids[i-1].seen1, ids[i-1].seen2
		}
		var id RecursionId
		var b uint64
		if st == t {
			id = identity
			b = recursionBit(id)
		} else if target := getRecursionIdentityTarget(st); target.flags&TypeFlagsIntersection == 0 {
			id = getRecursionIdentityFromTarget(target)
			b = recursionBit(id)
		} else {
			b = ^uint64(0)
		}
		ids = append(ids, knownRecursionId{
			identity: id,
			seen1:    prev1 | b,
			seen2:    prev2 | (prev1 & b),
		})
	}
	*known = ids
	return ids
}

func (c *Checker) countDeeplyNestedSlow(identity RecursionId, stack []*Type, ids []knownRecursionId, maxDepth int) bool {
	count := 0
	nested := 0
	lastTypeId := TypeId(0)
	for i, st := range stack {
		if ids[i].identity == identity || ids[i].identity.value == 0 && hasMatchingRecursionIdentity(st, identity) {
			if st.id >= lastTypeId {
				count++
				if count >= maxDepth {
					c.memos.nested = true
					return true
				}
			}
			lastTypeId = st.id
			nested++
			if nested >= maxDepth {
				c.memos.nested = true
			}
		}
	}
	return false
}""")
    relater.sub("""type RecursionId struct {
	value any
}

// This function exists to constrain the types of values that can be used as recursion IDs.
func asRecursionId[T *ast.Node | *ast.Symbol | *Type](value T) RecursionId {
	return RecursionId{value: value}
}""", """// knownRecursionId is the identity of a type on a stack, or none if the type is an intersection.
type knownRecursionId struct {
	identity RecursionId
	seen1    uint64
	seen2    uint64
}

type RecursionId struct {
	value uint32
}""")
    relater.regex(r"\basRecursionId\((.+)\)", r"RecursionId{value: words.Of(\1)}", 6)
    relater.sub("	sourceStack    []*Type\n	targetStack    []*Type\n",
                "	sourceStack    []*Type\n	targetStack    []*Type\n	sourceIds      []knownRecursionId\n	targetIds      []knownRecursionId\n	propPairs      []relaterPropPair\n	sourceNested   int\n	targetNested   int\n")
    relater.sub("		targetStack:  r.targetStack[:0],\n",
                "		targetStack:  r.targetStack[:0],\n		sourceIds:    r.sourceIds[:0],\n		targetIds:    r.targetIds[:0],\n")
    relater.sub("		r.sourceStack = r.sourceStack[:len(r.sourceStack)-1]\n",
                "		r.sourceStack = r.sourceStack[:len(r.sourceStack)-1]\n		if len(r.sourceIds) > len(r.sourceStack) {\n			r.sourceIds = r.sourceIds[:len(r.sourceStack)]\n		}\n")
    relater.sub("		r.targetStack = r.targetStack[:len(r.targetStack)-1]\n",
                "		r.targetStack = r.targetStack[:len(r.targetStack)-1]\n		if len(r.targetIds) > len(r.targetStack) {\n			r.targetIds = r.targetIds[:len(r.targetStack)]\n		}\n")
    inference = f["checker/inference.go"]
    inference.sub("	sourceStack       []*Type\n	targetStack       []*Type\n",
                  "	sourceStack       []*Type\n	targetStack       []*Type\n	sourceIds         []knownRecursionId\n	targetIds         []knownRecursionId\n")
    inference.sub("		targetStack: n.targetStack[:0],\n",
                  "		targetStack: n.targetStack[:0],\n		sourceIds:   n.sourceIds[:0],\n		targetIds:   n.targetIds[:0],\n")
    inference.sub("	n.targetStack = n.targetStack[:len(n.targetStack)-1]\n	n.sourceStack = n.sourceStack[:len(n.sourceStack)-1]\n",
                  "	n.targetStack = n.targetStack[:len(n.targetStack)-1]\n	n.sourceStack = n.sourceStack[:len(n.sourceStack)-1]\n	if len(n.targetIds) > len(n.targetStack) {\n		n.targetIds = n.targetIds[:len(n.targetStack)]\n	}\n	if len(n.sourceIds) > len(n.sourceStack) {\n		n.sourceIds = n.sourceIds[:len(n.sourceStack)]\n	}\n")
    inference.sub("	c.reverseMappedSourceStack = c.reverseMappedSourceStack[:len(c.reverseMappedSourceStack)-1]\n	c.reverseMappedTargetStack = c.reverseMappedTargetStack[:len(c.reverseMappedTargetStack)-1]\n",
                  "	c.reverseMappedSourceStack = c.reverseMappedSourceStack[:len(c.reverseMappedSourceStack)-1]\n	c.reverseMappedTargetStack = c.reverseMappedTargetStack[:len(c.reverseMappedTargetStack)-1]\n	if len(c.reverseMappedSourceIds) > len(c.reverseMappedSourceStack) {\n		c.reverseMappedSourceIds = c.reverseMappedSourceIds[:len(c.reverseMappedSourceStack)]\n	}\n	if len(c.reverseMappedTargetIds) > len(c.reverseMappedTargetStack) {\n		c.reverseMappedTargetIds = c.reverseMappedTargetIds[:len(c.reverseMappedTargetStack)]\n	}\n")
    inference.sub("n.sourceStack, 2)", "n.sourceStack, 2, &n.sourceIds)")
    inference.sub("n.targetStack, 2)", "n.targetStack, 2, &n.targetIds)")
    inference.sub("c.reverseMappedSourceStack, 2)", "c.reverseMappedSourceStack, 2, &c.reverseMappedSourceIds)")
    inference.sub("c.reverseMappedTargetStack, 2)", "c.reverseMappedTargetStack, 2, &c.reverseMappedTargetIds)")
    checker.regex(r"^(	reverseMapped)(Source|Target)Stack( +)\[\]\*Type$", r"\g<0>\n\1\2Ids\3  []knownRecursionId", 2)
    for depth, count in (("3", 1), ("10", 1)):
        relater.sub(f"r.sourceStack, {depth})", f"r.sourceStack, {depth}, &r.sourceIds)", count)
        relater.sub(f"r.targetStack, {depth})", f"r.targetStack, {depth}, &r.targetIds)", count)
    # Most numbers in programs are a few digits, and most other names start with a letter.
    f["jsnum/string.go"].sub("	s = strings.TrimFunc(s, isStrWhiteSpace)\n\n	switch s {\n	case \"\":\n		return 0\n	case \"Infinity\"", """	if len(s) > 0 && len(s) <= 15 {
		n := 0
		i := 0
		for i < len(s) && s[i] >= '0' && s[i] <= '9' {
			n = n*10 + int(s[i]-'0')
			i++
		}
		if i == len(s) {
			return Number(n)
		}
		if first := s[0]; first >= 'a' && first <= 'z' || first == '_' {
			return NaN()
		}
	}

	s = strings.TrimFunc(s, isStrWhiteSpace)

	switch s {
	case "":
		return 0
	case "Infinity\"""")

    # What a mapper has for a type parameter is found as quickly as in the cache of the mapper, unless that asks others.
    # Types without a type parameter that the mapper maps stay the same: see overlay/internal/checker/variables.go.
    f["checker/types.go"].sub("	id          TypeId\n", "	id          TypeId\n	variables   uint32 // see variablesOf\n")
    f["checker/types.go"].sub("	kind        typeKind `customlint:\"protected\"`\n",
                              "	kind         typeKind `customlint:\"protected\"`\n	weakState    uint8 // 0=unknown, 1=not weak, 2=weak\n	reqState     uint8 // 0=unknown, 1=has required props, 2=no required props\n	instantiated uint8 // 0=unknown, 1=distributive, 2=non-distributive\n")
    f["checker/mapper.go"].sub("""	kind TypeMapperKind `customlint:"protected"`
""", """	kind      TypeMapperKind `customlint:"protected"`
	pure      bool   // true when mapper tree contains only Simple/Array/ArrayToSingle/Merged (never recurses into instantiateType)
	variables uint32 // see variablesOfMapper
""")
    f["checker/mapper.go"].sub("	m.kind = TypeMapperKindSimple //nolint:customlint\n",
                               "	m.kind = TypeMapperKindSimple //nolint:customlint\n	m.pure = true\n	m.variables = variablesSeen | variableBitOf(source)\n")
    f["checker/mapper.go"].sub("	m.kind = TypeMapperKindArray //nolint:customlint\n",
                               "	m.kind = TypeMapperKindArray //nolint:customlint\n	m.pure = true\n	if len(sources) <= 32 {\n		v := variablesSeen\n		for _, s := range sources {\n			v |= variableBitOf(s)\n		}\n		m.variables = v\n	}\n")
    f["checker/mapper.go"].sub("	m.kind = TypeMapperKindArrayToSingle //nolint:customlint\n",
                               "	m.kind = TypeMapperKindArrayToSingle //nolint:customlint\n	m.pure = true\n	if len(sources) <= 32 {\n		v := variablesSeen\n		for _, s := range sources {\n			v |= variableBitOf(s)\n		}\n		m.variables = v\n	}\n")
    f["checker/mapper.go"].sub("	m.kind = TypeMapperKindDeferred //nolint:customlint\n",
                               "	m.kind = TypeMapperKindDeferred //nolint:customlint\n	if len(sources) <= 32 {\n		v := variablesSeen\n		for _, s := range sources {\n			v |= variableBitOf(s)\n		}\n		m.variables = v\n	}\n")
    f["checker/mapper.go"].sub("	m.kind = TypeMapperKindMerged //nolint:customlint\n",
                               "	m.kind = TypeMapperKindMerged //nolint:customlint\n	m.pure = m1.pure && m2.pure\n	if m1.variables != 0 && m2.variables != 0 {\n		m.variables = m1.variables | m2.variables\n	}\n")
    f["checker/mapper.go"].sub("	m.kind = TypeMapperKindComposite //nolint:customlint\n",
                               "	m.kind = TypeMapperKindComposite //nolint:customlint\n	if m1.variables != 0 && m2.variables != 0 {\n		m.variables = m1.variables | m2.variables\n	}\n")
    # Wave 5A: cache isWeakType in Type.weakState (zero-byte padding slot), kill GC-only clear()s, O(1) FlowState sharedFlows, fast isMatchingReference/IsThisIdentifier.
    f["checker/relater.go"].body("Checker.isWeakType", """	if s := t.weakState; s != 0 {
		return s == 2
	}
	if t.flags&TypeFlagsObject != 0 {
		resolved := c.resolveStructuredTypeMembers(t)
		res := false
		if len(resolved.getSignatures()) == 0 && len(resolved.getIndexInfos()) == 0 && c.getPropertyCountOfType(t) != 0 {
			lazy := resolved.getLazyState()
			if lazy != nil && lazy.origin != nil && lazy.origin.modifiers&MappedTypeModifiersIncludeOptional != 0 {
				res = true
			} else {
				res = true
				for _, p := range c.getLayoutPropertiesOfType(t) {
					if !lazy.isOptional(p) {
						res = false
						break
					}
				}
			}
		}
		if t.done == 2 {
			if res {
				t.weakState = 2
			} else {
				t.weakState = 1
			}
		}
		return res
	}
	if t.flags&TypeFlagsSubstitution != 0 {
		res := c.isWeakType(t.AsSubstitutionType().baseType)
		if len(c.partialStack) == 0 && len(c.earlyTypes) == 0 {
			if res {
				t.weakState = 2
			} else {
				t.weakState = 1
			}
		}
		return res
	}
	if t.flags&TypeFlagsIntersection != 0 {
		res := true
		for _, m := range t.Types() {
			if !c.isWeakType(m) {
				res = false
				break
			}
		}
		if len(c.partialStack) == 0 && len(c.earlyTypes) == 0 {
			if res {
				t.weakState = 2
			} else {
				t.weakState = 1
			}
		}
		return res
	}
	return false""")
    # Wave 5C: O(1) generation-stamped hash table for temporaryTypeSet (eliminates 338k map_clear calls / ~500M Wasm insns on server).
    f["checker/utilities.go"].sub("""type orderedSet[T comparable] struct {
	valuesByKey map[T]struct{}
	values      []T
}

// Composite type construction often finds an existing interned type. Borrow
// workspace for normalization, and copy constituents only when publishing a
// new type. Each recursive construction borrows a separate set.
type temporaryTypeSet struct {
	orderedSet[*Type]
	inline [16]*Type
	next   *temporaryTypeSet
}

func (c *Checker) getTemporaryTypeSet() *temporaryTypeSet {
	set := c.freeTypeSets
	if set == nil {
		set = &temporaryTypeSet{}
		set.values = set.inline[:0]
	} else {
		c.freeTypeSets = set.next
		set.next = nil
	}
	return set
}

func (c *Checker) releaseTemporaryTypeSet(set *temporaryTypeSet) {
	clear(set.values)
	if cap(set.values) > len(set.inline) {
		clear(set.inline[:])
	}
	clear(set.valuesByKey)
	// Do not retain arbitrarily large temporary unions and their dedup maps.
	if cap(set.values) > 4096 {
		set.values = set.inline[:0]
		set.valuesByKey = nil
	} else {
		set.values = set.values[:0]
	}
	set.next = c.freeTypeSets
	c.freeTypeSets = set
}""", """type typeSetEntry struct {
	key uint32
	gen uint32
}

type orderedSet struct {
	values    []*Type
	table     []typeSetEntry
	gen       uint32
	used      int
	usingHash bool
}

// Composite type construction often finds an existing interned type. Borrow
// workspace for normalization, and copy constituents only when publishing a
// new type. Each recursive construction borrows a separate set.
type temporaryTypeSet struct {
	orderedSet
	inline [16]*Type
	next   *temporaryTypeSet
}

func (c *Checker) getTemporaryTypeSet() *temporaryTypeSet {
	set := c.freeTypeSets
	if set == nil {
		set = &temporaryTypeSet{}
		set.values = set.inline[:0]
		set.gen = 1
	} else {
		c.freeTypeSets = set.next
		set.next = nil
	}
	return set
}

func (c *Checker) releaseTemporaryTypeSet(set *temporaryTypeSet) {
	if set.usingHash {
		set.usingHash = false
		set.used = 0
		set.gen++
		if set.gen == 0 {
			clear(set.table)
			set.gen = 1
		}
	}
	if cap(set.values) > 4096 {
		set.values = set.inline[:0]
		set.table = nil
		set.gen = 1
	} else if len(set.values) != 0 {
		set.values = set.values[:0]
	}
	set.next = c.freeTypeSets
	c.freeTypeSets = set
}""")
    f["checker/utilities.go"].sub("""func (s *orderedSet[T]) contains(value T) bool {
	if s.valuesByKey == nil {
		return slices.Contains(s.values, value)
	}
	_, ok := s.valuesByKey[value]
	return ok
}

func (s *orderedSet[T]) add(value T) {
	s.values = append(s.values, value)
	// Small sets are served by a linear scan over values; only materialize the map once the set
	// grows large enough for hashing to win.
	if s.valuesByKey == nil {
		if len(s.values) <= orderedSetMapThreshold {
			return
		}
		s.valuesByKey = make(map[T]struct{}, len(s.values))
		for _, v := range s.values[:len(s.values)-1] {
			s.valuesByKey[v] = struct{}{}
		}
	}
	s.valuesByKey[value] = struct{}{}
}

// replace preserves order. The caller must ensure newValue is not already in the set.
func (s *orderedSet[T]) replace(oldValue T, newValue T) bool {
	if !s.contains(oldValue) {
		return false
	}
	s.values[slices.Index(s.values, oldValue)] = newValue
	if s.valuesByKey != nil {
		delete(s.valuesByKey, oldValue)
		s.valuesByKey[newValue] = struct{}{}
	}
	return true
}""", """func (s *orderedSet) contains(value *Type) bool {
	if !s.usingHash {
		for _, v := range s.values {
			if v == value {
				return true
			}
		}
		return false
	}
	w := words.Of(value)
	table := s.table
	gen := s.gen
	mask := uint32(len(table) - 1)
	for slot := (w * 0x9e3779b1 >> 16) & mask; ; slot = (slot + 1) & mask {
		e := &table[slot]
		if e.gen != gen {
			return false
		}
		if e.key == w {
			return true
		}
	}
}

func (s *orderedSet) putHash(w uint32) {
	if (s.used+1)*4 > len(s.table)*3 {
		s.growHash()
	}
	table := s.table
	gen := s.gen
	mask := uint32(len(table) - 1)
	tomb := -1
	for slot := (w * 0x9e3779b1 >> 16) & mask; ; slot = (slot + 1) & mask {
		e := &table[slot]
		if e.gen != gen {
			if tomb >= 0 {
				table[tomb].key = w
				return
			}
			e.key = w
			e.gen = gen
			s.used++
			return
		}
		if e.key == w {
			return
		}
		if e.key == 0 && tomb < 0 {
			tomb = int(slot)
		}
	}
}

func (s *orderedSet) growHash() {
	old := s.table
	oldGen := s.gen
	size := max(len(old)*2, 64)
	for size*3 < len(s.values)*4 {
		size *= 2
	}
	table := make([]typeSetEntry, size)
	mask := uint32(size - 1)
	used := 0
	for i := range old {
		if e := &old[i]; e.gen == oldGen && e.key != 0 {
			for slot := (e.key * 0x9e3779b1 >> 16) & mask; ; slot = (slot + 1) & mask {
				if table[slot].gen != 1 {
					table[slot].key = e.key
					table[slot].gen = 1
					used++
					break
				}
			}
		}
	}
	s.table = table
	s.gen = 1
	s.used = used
}

func (s *orderedSet) add(value *Type) {
	s.values = append(s.values, value)
	if !s.usingHash {
		if len(s.values) <= orderedSetMapThreshold {
			return
		}
		s.usingHash = true
		if len(s.table) == 0 {
			s.table = make([]typeSetEntry, 64)
			if s.gen == 0 {
				s.gen = 1
			}
		}
		for _, v := range s.values {
			s.putHash(words.Of(v))
		}
		return
	}
	s.putHash(words.Of(value))
}

// replace preserves order. The caller must ensure newValue is not already in the set.
func (s *orderedSet) replace(oldValue *Type, newValue *Type) bool {
	if !s.contains(oldValue) {
		return false
	}
	s.values[slices.Index(s.values, oldValue)] = newValue
	if s.usingHash {
		ow := words.Of(oldValue)
		table := s.table
		gen := s.gen
		mask := uint32(len(table) - 1)
		for slot := (ow * 0x9e3779b1 >> 16) & mask; ; slot = (slot + 1) & mask {
			e := &table[slot]
			if e.gen != gen {
				break
			}
			if e.key == ow {
				e.key = 0
				break
			}
		}
		s.putHash(words.Of(newValue))
	}
	return true
}""")
    f["checker/checker.go"].sub("typeSet *orderedSet[*Type]", "typeSet *orderedSet", 2)
    f["checker/utilities.go"].sub("""	if p.indices == nil {
		p.indices = make(map[string]int32)
	}""", """	if p.indices == nil {
		p.indices = make(map[string]int32)
		words.Own(p.indices)
	}""")
    f["checker/utilities.go"].sub("""func (p *temporaryPropertyCounts) Clear() {
	clear(p.entries)
	p.entries = p.entries[:0]
	clear(p.indices)
}""", """func (p *temporaryPropertyCounts) Clear() {
	p.entries = p.entries[:0]
	if len(p.indices) != 0 {
		clear(p.indices)
	}
}""")
    f["checker/checker.go"].sub("\t\tclear(types[unique:])\n", "")
    f["ast/utilities.go"].body("IsThisIdentifier", """	return node != nil && node.Kind == KindIdentifier && node.AsIdentifier().Text == "this" """)
    f["checker/flow.go"].sub("""	case ast.KindIdentifier, ast.KindPrivateIdentifier:
		if ast.IsThisInTypeQuery(source) {
			return target.Kind == ast.KindThisKeyword
		}
		if ast.IsIdentifier(target) {
			return c.getResolvedSymbol(source) == c.getResolvedSymbol(target)
		}""", """	case ast.KindIdentifier, ast.KindPrivateIdentifier:
		tk := target.Kind
		if tk != ast.KindIdentifier && tk != ast.KindThisKeyword && tk != ast.KindVariableDeclaration && tk != ast.KindBindingElement {
			return false
		}
		mr := &c.memos.matchRef
		if mr.node != source {
			mr.node = source
			mr.thisInQuery = ast.IsThisInTypeQuery(source)
			mr.resolved = nil
			mr.exportSym = nil
		}
		if mr.thisInQuery {
			return tk == ast.KindThisKeyword
		}
		if tk == ast.KindIdentifier {
			if source.Kind == ast.KindIdentifier {
				st := source.AsIdentifier().Text
				if st != target.AsIdentifier().Text {
					srcSym := mr.resolved
					if srcSym == nil {
						srcSym = c.getResolvedSymbol(source)
						if mr.node == source {
							mr.resolved = srcSym
						}
					}
					if srcSym != c.unknownSymbol {
						return false
					}
					return srcSym == c.getResolvedSymbol(target)
				}
			}
			srcSym := mr.resolved
			if srcSym == nil {
				srcSym = c.getResolvedSymbol(source)
				if mr.node == source {
					mr.resolved = srcSym
				}
			}
			return srcSym == c.getResolvedSymbol(target)
		}
		if tk == ast.KindVariableDeclaration || tk == ast.KindBindingElement {
			if name := target.Name(); name != nil && ast.IsIdentifier(name) && name.AsIdentifier().Text != source.Text() {
				return false
			}
			srcSym := mr.resolved
			if srcSym == nil {
				srcSym = c.getResolvedSymbol(source)
				if mr.node == source {
					mr.resolved = srcSym
				}
			}
			return c.getExportSymbolOfValueSymbolIfExported(srcSym) == c.getSymbolOfDeclaration(target)
		}
		return false""")
    f["checker/flow.go"].sub("""	sharedFlowStart int
	reduceLabels    []*ast.FlowReduceLabelData
	next            *FlowState
}""", """	sharedFlowStart int
	sharedCount     int
	sharedGen       uint32
	sharedMask      uint64
	sharedTab       []sharedFlowEntry
	reduceLabels    []*ast.FlowReduceLabelData
	next            *FlowState
}""")
    f["checker/flow.go"].body("Checker.putFlowState", """	if f.sharedCount > 0 {
		f.sharedCount = 0
		f.sharedGen++
		if f.sharedGen == 0 {
			clear(f.sharedTab)
			f.sharedGen = 1
		}
	}
	f.sharedMask = 0
	if len(f.reduceLabels) != 0 {
		f.reduceLabels = f.reduceLabels[:0]
	}
	f.reference = nil
	f.declaredType = nil
	f.initialType = nil
	f.flowContainer = nil
	f.refKey = CacheHashKey{}
	f.depth = 0
	f.sharedFlowStart = 0
	f.next = c.freeFlowState
	c.freeFlowState = f""")
    f["checker/flow.go"].sub("""			for i := f.sharedFlowStart; i < len(c.sharedFlows); i++ {
				if c.sharedFlows[i].flow == flow {
					f.depth--
					return c.sharedFlows[i].flowType
				}
			}""", """			if f.sharedCount > 0 {
				if ft, ok := f.findSharedFlow(flow); ok {
					f.depth--
					return ft
				}
			} else {
				for i := f.sharedFlowStart; i < len(c.sharedFlows); i++ {
					if c.sharedFlows[i].flow == flow {
						f.depth--
						return c.sharedFlows[i].flowType
					}
				}
			}""")
    f["checker/flow.go"].sub("""		if sharedFlow != nil {
			// Record visited node and the associated type in the cache.
			c.sharedFlows = append(c.sharedFlows, SharedFlow{flow: sharedFlow, flowType: t})
		}""", """		if sharedFlow != nil {
			// Record visited node and the associated type in the cache.
			c.sharedFlows = append(c.sharedFlows, SharedFlow{flow: sharedFlow, flowType: t})
			if f.sharedCount > 0 {
				f.putSharedFlow(sharedFlow, t)
			} else if len(c.sharedFlows)-f.sharedFlowStart > 8 {
				f.promoteSharedFlows(c.sharedFlows[f.sharedFlowStart:])
			}
		}""")
    f["checker/flow.go"].text += """
type sharedFlowEntry struct {
	flow     *ast.FlowNode
	flowType FlowType
	gen      uint32
}

func (f *FlowState) findSharedFlow(flow *ast.FlowNode) (FlowType, bool) {
	tab := f.sharedTab
	mask := uint32(len(tab) - 1)
	gen := f.sharedGen
	for slot := (words.Of(flow) * 0x9e3779b1 >> 16) & mask; ; slot = (slot + 1) & mask {
		e := &tab[slot]
		if e.gen != gen {
			return FlowType{}, false
		}
		if e.flow == flow {
			return e.flowType, true
		}
	}
}

func (f *FlowState) putSharedFlow(flow *ast.FlowNode, ft FlowType) {
	if f.sharedCount*2 >= len(f.sharedTab) {
		f.growSharedFlows()
	}
	tab := f.sharedTab
	mask := uint32(len(tab) - 1)
	gen := f.sharedGen
	for slot := (words.Of(flow) * 0x9e3779b1 >> 16) & mask; ; slot = (slot + 1) & mask {
		e := &tab[slot]
		if e.gen != gen {
			*e = sharedFlowEntry{flow: flow, flowType: ft, gen: gen}
			f.sharedCount++
			return
		}
		if e.flow == flow {
			e.flowType = ft
			return
		}
	}
}

func (f *FlowState) promoteSharedFlows(items []SharedFlow) {
	if len(f.sharedTab) < 32 {
		f.sharedTab = make([]sharedFlowEntry, 32)
	}
	if f.sharedGen == 0 {
		f.sharedGen = 1
	}
	for _, it := range items {
		f.putSharedFlow(it.flow, it.flowType)
	}
}

func (f *FlowState) growSharedFlows() {
	oldTab := f.sharedTab
	oldGen := f.sharedGen
	newTab := make([]sharedFlowEntry, len(oldTab)*2)
	mask := uint32(len(newTab) - 1)
	for i := range oldTab {
		e := &oldTab[i]
		if e.gen == oldGen {
			for slot := (words.Of(e.flow) * 0x9e3779b1 >> 16) & mask; ; slot = (slot + 1) & mask {
				if newTab[slot].gen != oldGen {
					newTab[slot] = *e
					break
				}
			}
		}
	}
	f.sharedTab = newTab
}
"""
    f["checker/checker.go"].sub("	index := c.findActiveMapper(m)\n	var key CacheHashKey\n", """	if t.flags&TypeFlagsTypeParameter != 0 && m.kind <= TypeMapperKindArrayToSingle {
		c.TotalInstantiationCount++
		c.instantiationCount++
		return getMappedType(t, m)
	}
	if alias == nil && c.variablesOf(t)&variablesKept != 0 && t.variables&variablesOfMapper(m)&variableBits == 0 {
		return t
	}
	index := c.findActiveMapper(m)
	var key CacheHashKey
""")
    f["checker/checker.go"].sub("		links.setOuterTypeParameters(c, typeParameters)\n", "		links.setOuterTypeParameters(c, typeParameters)\n		c.parameterLists++\n")
    f["checker/checker.go"].sub("	valueSymbolLinks   ", "	parameterLists                              uint32 // how often one was found, see variablesOf\n	valueSymbolLinks   ")
    f["checker/checker.go"].sub("	result := c.instantiateTypeWorker(t, m, alias)\n", """	result := c.instantiateTypeWorker(t, m, alias)
	if alias == nil && result == t && c.variablesOf(t) != 0 && t.variables&variablesOfMapper(m)&variableBits == 0 {
		t.variables |= variablesKept
	}
""")

    # Remember the latest answers to some questions, see memo.go.
    f["checker/checker.go"].sub("	initialTypes                                []*Type", "	memos                                       memos\n	condCache                                   *[flowCondCacheSize]flowCondEntry\n	optionalTypes                               *[128]optionalTypeEntry\n	ActiveStmtPtr                               *uint32\n	globalObjectFilter                          ast.NameFilter\n	globalCallableFilter                        ast.NameFilter\n	globalNewableFilter                         ast.NameFilter\n	contextualReferences                        int // see checkIdentifier\n	inferSteps                                  uint32\n	checkedExprs                                uint32\n	compareSteps                                uint32\n	deepestInstantiation                        int\n	tagComparedExtends                          *Type\n	initialTypes                                []*Type")
    f["checker/checker.go"].sub("func (c *Checker) checkIdentifier(", "func (c *Checker) checkIdentifierWorker(")
    f["checker/checker.go"].sub("func (c *Checker) checkPropertyAccessExpressionOrQualifiedName(", "func (c *Checker) checkMemberWorker(")
    f["checker/inference.go"].sub("func (c *Checker) typesDefinitelyUnrelated(", "func (c *Checker) typesDefinitelyUnrelatedWorker(")
    f["checker/checker.go"].sub("substituteConstraints := checkMode&CheckModeInferential == 0 && someType(t, c.isGenericTypeWithUnionConstraint) &&",
                                "substituteConstraints := c.dependsOnContext(t, checkMode) &&")
    f["checker/checker.go"].sub("""		return c.resolveExternalModule(location, moduleReferenceExpression.Text(), moduleNotFoundError,""", """		if !ignoreErrors && !isForAugmentation {
			return c.resolveModuleOnce(location, moduleReferenceExpression, moduleNotFoundError, importAttributesType)
		}
		return c.resolveExternalModule(location, moduleReferenceExpression.Text(), moduleNotFoundError,""")
    # A recheck can have forgotten the exports of a module whose type is known: see ForgetExports.
    f["checker/checker.go"].sub("c.moduleLinksOf(t.symbol).typeOnlyExportStarMap[name] != nil", "c.typeOnlyExportsOf(t.symbol)[name] != nil")
    f["checker/checker.go"].sub("func (c *Checker) isContextSensitiveFunctionLikeDeclaration(",
                                 "func (c *Checker) computeContextSensitivity(")
    f["checker/checker.go"].sub("	c.languageVersion = ", "	c.memos = newMemos()\n	c.languageVersion = ")
    f["checker/checker.go"].sub("	return c.getUnionTypeWorker(types, unionReduction, alias, origin)\n", """	if origin == nil {
		return c.getUnionTypeOnce(types, unionReduction, alias)
	}
	return c.getUnionTypeWorker(types, unionReduction, alias, origin)
""")
    relater = f["checker/relater.go"]
    # See relation.go.
    relater.regex(r"(?s)type Relation struct \{\n.*?(?=func \(c \*Checker\) isTypeIdenticalTo)", "")
    relater.regex(r"(?s)(func \(c \*Checker\) isTypeRelatedTo\(.*?)(\tif source\.flags&TypeFlagsObject != 0 && target\.flags&TypeFlagsObject != 0 \{\n)",
                  r"""\1	if (source.flags|target.flags)&TypeFlagsStructuredOrInstantiable == 0 {
		return false
	}
	return c.compareStructured(source, target, relation)
}

func (c *Checker) compareStructuredWorker(source *Type, target *Type, relation *Relation) bool {
\2""")
    # These maps never leave the process.
    # Few comparisons are in progress at a time, so looking through them costs less than a set.
    relater.sub("	if r.maybeKeysSet.Has(id) {", "	if r.isMaybe(id) {")
    relater.sub("r.maybeKeysSet.Has(broadestEquivalentId)", "r.isMaybe(broadestEquivalentId)")
    # A partial check cannot replay assumptions in the same order as a fresh one.
    relater.sub("if r.isMaybe(id) {", "if r.isMaybe(id) {\n		r.c.memos.recursive = true")
    relater.sub("if r.isMaybe(broadestEquivalentId) {", "if r.isMaybe(broadestEquivalentId) {\n			r.c.memos.recursive = true")
    # Which types count as nested depends on the order in which they were made (already handled in countDeeplyNestedSlow).
    for side in ("source", "target"):
        relater.sub(f"r.c.isDeeplyNestedType({side}, r.{side}Stack, 3, &r.{side}Ids)", f"r.nests({side}, r.{side}Stack, &r.{side}Ids, &r.{side}Nested)")
    # Success is what a comparison that stops there assumes too. Only the outermost of these comparisons counts.
    relater.sub("	saveExpandingFlags := r.expandingFlags\n", "	nestedBefore := r.nestBoth()\n	saveExpandingFlags := r.expandingFlags\n")
    relater.sub("	propagatingVarianceFlags := r.c.reliabilityFlags\n	r.c.reliabilityFlags |= saveReliabilityFlags\n", """	if result == TernaryFalse && !nestedBefore && r.nestBoth() {
		r.orderDecided(source, target)
	}
	propagatingVarianceFlags := r.c.reliabilityFlags
	r.c.reliabilityFlags |= saveReliabilityFlags
""")
    relater.sub("if r.expandingFlags == ExpandingFlagsBoth {", "if r.expandingFlags == ExpandingFlagsBoth {\n		r.c.memos.expanded = true")
    # Variances come from such comparisons too, and are kept.
    f["checker/types.go"].sub("type VarianceLinks struct {\n", "type VarianceLinks struct {\n	decided bool // by the order of checks\n")
    relater.sub("				modifiers := c.getTypeParameterModifiers(tp)\n				var variance VarianceFlags\n", """				modifiers := c.getTypeParameterModifiers(tp)
				saveExpanded, saveDecided := c.memos.expanded, len(c.memos.decided)
				c.memos.expanded = false
				var variance VarianceFlags
""")
    relater.sub("				// If variance computation was restarted due to a circularity we may have already\n", """				if c.memos.expanded || len(c.memos.decided) > saveDecided {
					links.decided = true
				}
				c.memos.expanded = c.memos.expanded || saveExpanded
				// If variance computation was restarted due to a circularity we may have already
""")
    relater.sub("		}\n	}\n	return links.variances\n", "		}\n	}\n	if links.decided {\n		c.memos.orderDecided(c.currentNode)\n	}\n	return links.variances\n")
    relater.sub("	id, constrained := getRelationKey(source, target, intersectionState,", "	if r.c.memos.tracing {\n		r.c.trace(source, target)\n	}\n	id, constrained := getRelationKey(source, target, intersectionState,")
    # A failure that an earlier comparison left can stand where a fresh check would stop and assume success.
    relater.sub("			if entry&RelationComparisonResultSucceeded != 0 {\n				return TernaryTrue\n			}\n			return TernaryFalse\n", """			if entry&RelationComparisonResultSucceeded != 0 {
				return TernaryTrue
			}
			if r.couldExpand(source, target, recursionFlags) {
				r.orderDecided(source, target)
			}
			return TernaryFalse
""")
    relater.sub("	r.maybeKeysSet.Add(id)\n", "	r.keepMaybe(id)\n")
    relater.sub("		r.maybeKeysSet.Delete(r.maybeKeys[i])\n", "")
    relater.sub("	r.maybeKeys = r.maybeKeys[:maybeStart]\n", "	r.dropMaybe(maybeStart)\n")
    relater.sub("	r.maybeKeysSet.Clear()\n", "	if len(r.maybeKeys) > maybeScan {\n		r.maybeKeysSet.Clear()\n	}\n")
    # Types are the same only if they are one object.
    f["checker/checker.go"].body("containsType", """
	if len(types) <= 32 {
		return slices.Index(types, t) >= 0
	}
	_, ok := slices.BinarySearchFunc(types, t, CompareTypes)
	return ok
""")
    f["checker/checker.go"].sub("""			return
		}
		types = append(types, t)
	}
	var lastType *Type
	for _, t := range sourceTypes {
		if t != lastType {
			if t.flags&TypeFlagsUnion != 0 {
""", """			return
		}
		// A sort would compare the same ones many times.
		if earlier <= 16 && slices.Index(types[:earlier], t) >= 0 {
			return
		}
		types = append(types, t)
	}
	var lastType *Type
	for _, t := range sourceTypes {
		if t != lastType {
			earlier = len(types)
			if t.flags&TypeFlagsUnion != 0 {
""")
    f["checker/checker.go"].sub("	var includes TypeFlags\n	addType := func(t *Type) {\n		flags := t.flags\n		// We ignore 'never' types in unions\n", "	var includes TypeFlags\n	earlier := 0\n	addType := func(t *Type) {\n		flags := t.flags\n		// We ignore 'never' types in unions\n")
    f["checker/checker.go"].sub("""		// Sort and deduplicate types
		slices.SortStableFunc(types, CompareTypes)
		unique := 1
""", """		// Sort and deduplicate types. They come from lists that are sorted already.
		sortTypes(types, sorted)
		unique := 1
""")
    f["checker/checker.go"].sub("""				for _, s := range u.types {
					addType(s)
				}
			} else {
				addType(t)
""", """				for _, s := range u.types {
					addType(s)
				}
				if earlier == 0 {
					sorted = len(types)
				}
			} else {
				addType(t)
""")
    f["checker/checker.go"].sub("	earlier := 0\n	addType := ", "	earlier, sorted := 0, 0\n	addType := ")
    # Cheaper questions first.
    checker = f["checker/checker.go"]
    checker.sub("""	// No need to check for require or exports for ES6 modules and later
	if c.program.GetEmitModuleFormatOfFile(ast.GetSourceFileOfNode(node)) >= core.ModuleKindES2015 {
		return
	}
	if name == nil || !c.needCollisionCheckForIdentifier(node, name, "require") && !c.needCollisionCheckForIdentifier(node, name, "exports") {
		return
	}
""", """	if name == nil || !c.needCollisionCheckForIdentifier(node, name, "require") && !c.needCollisionCheckForIdentifier(node, name, "exports") {
		return
	}
	// No need to check for require or exports for ES6 modules and later
	if c.program.GetEmitModuleFormatOfFile(ast.GetSourceFileOfNode(node)) >= core.ModuleKindES2015 {
		return
	}
""")
    f["checker/grammarchecks.go"].sub(
        "if c.program.GetEmitModuleFormatOfFile(ast.GetSourceFileOfNode(node.AsNode())) < core.ModuleKindSystem && (node.Parent.Parent.Flags&ast.NodeFlagsAmbient == 0) && ast.HasSyntacticModifier(node.Parent.Parent, ast.ModifierFlagsExport) {",
        "if (node.Parent.Parent.Flags&ast.NodeFlagsAmbient == 0) && ast.HasSyntacticModifier(node.Parent.Parent, ast.ModifierFlagsExport) && c.program.GetEmitModuleFormatOfFile(ast.GetSourceFileOfNode(node.AsNode())) < core.ModuleKindSystem {")
    checker.sub("""	declContainer := ast.GetEnclosingBlockScopeContainer(declaration)
	if declarationFile != useFile {
		// nodes are in different files and order cannot be determined
		return true
	}
""", """	if declarationFile != useFile || isUsedAfterStatement(declaration, usage) {
		// nodes are in different files and order cannot be determined
		return true
	}
	declContainer := ast.GetEnclosingBlockScopeContainer(declaration)
""")
    checker.sub("""	templates := core.Filter(types, c.isPatternLiteralType)
	if len(templates) != 0 {
""", """	templates := core.Filter(types, c.isPatternLiteralType)
	if len(templates) != 0 {
		starts := startsOfTemplates(templates)
""")
    checker.sub("			if t.flags&TypeFlagsStringLiteral != 0 && core.Some(templates, func(template *Type) bool {",
                "			if t.flags&TypeFlagsStringLiteral != 0 && starts.canStart(t) && core.Some(templates, func(template *Type) bool {")
    checker.sub("			writeModifiers := getDeclarationModifierFlagsFromSymbolEx(prop, true /*isWrite*/)\n", """			writeModifiers := modifiers
			if prop.CheckFlags()&ast.CheckFlagsSynthetic != 0 || prop.Flags()&ast.SymbolFlagsAccessor != 0 {
				writeModifiers = getDeclarationModifierFlagsFromSymbolEx(prop, true /*isWrite*/)
			}
""")
    relater.sub("""	sourcePropFlags := getDeclarationModifierFlagsFromSymbol(sourceProp)
	targetPropFlags := getDeclarationModifierFlagsFromSymbol(targetProp)
	switch {
	case sourcePropFlags&ast.ModifierFlagsPrivate""", """	sourcePropFlags := accessibilityOf(sourceProp)
	targetPropFlags := accessibilityOf(targetProp)
	switch {
	case sourcePropFlags&ast.ModifierFlagsPrivate""")
    f["core/core.go"].sub("""	checkedCandidates := 0
	for candidate := range candidates {
""", """	checkedCandidates := 0
	letters := lettersOf(name)
	for candidate := range candidates {
""")
    f["core/core.go"].sub("			distance := levenshteinWithMax(buffers, runeName, []rune(candidateName), bestDistance)\n", """			// Each letter that only one of the names has takes an insertion, a deletion or half of a substitution.
			if other := lettersOf(candidateName); letters != 0 && other != 0 && float64(bits.OnesCount64(letters^other)) > bestDistance {
				continue
			}
			distance := levenshteinWithMax(buffers, runeName, []rune(candidateName), bestDistance)
""")
    f["core/core.go"].sub("func GetSpellingSuggestionForStrings(", """// lettersOf returns the set of bytes in a name without regard to case, or 0 if it has any that are not ASCII.
func lettersOf(name string) uint64 {
	var result uint64
	for i := range len(name) {
		b := name[i]
		if b >= 0x80 {
			return 0
		}
		if 'A' <= b && b <= 'Z' {
			b += 'a' - 'A'
		}
		result |= 1 << (b & 63)
	}
	return result
}

func GetSpellingSuggestionForStrings(""")
    f["core/core.go"].sub('	"math"\n', '	"math"\n	"math/bits"\n')
    relater.sub("		r = &Relater{c: c}\n", "		r = &Relater{c: c, maybeKeysSet: collections.Set[CacheHashKey]{M: make(map[CacheHashKey]struct{})}}\n		words.Own(r.maybeKeysSet.M)\n")
    f["checker/utilities.go"].sub("import (\n", 'import (\n	"github.com/microsoft/TypeScript/tsc/internal/goosert/words"\n')
    flow = f["checker/flow.go"]
    flow.regex(r"(\t\tif flowNode == nil \{\n\t\t\treturn declaredType\n\t\t\}\n\t\}\n)(\tf := c\.getFlowState\(\)\n)",
               r"""\1	return c.getFlowTypeOnce(reference, declaredType, initialType, flowContainer, flowNode)
}

func (c *Checker) getFlowTypeOfReferenceWorker(reference *ast.Node, declaredType *Type, initialType *Type, flowContainer *ast.Node, flowNode *ast.FlowNode) *Type {
\2""")

    # common.patch, which derive.py applies next, uses these.
    f["checker/checker.go"].sub("import (\n", 'import (\n	"github.com/microsoft/TypeScript/tsc/internal/goosert/host"\n')
    for name in ("ast/utilities.go", "checker/checker.go", "checker/flow.go", "checker/relater.go", "checker/types.go"):
        f[name].sub("import (\n", 'import (\n	"github.com/microsoft/TypeScript/tsc/internal/goosert/words"\n')

    # The processes that check a program can add the rare parts of a common record at the same moment. All of them have to
    # go on with the same part, or one loses what another has stored.
    types = f["checker/types.go"]
    types.sub("		links.extra = c.valueSymbolExtraArena.New()\n", "		words.Publish(&links.extra, c.valueSymbolExtraArena.New())\n", 3)
    types.sub("		s.extra = c.signatureExtraArena.New()\n", "		words.Publish(&s.extra, c.signatureExtraArena.New())\n")
    types.sub("		t.extra = t.checker.structuredTypeExtraArena.New()\n", "		words.Publish(&t.extra, t.checker.structuredTypeExtraArena.New())\n")
    # A signature gets a parameter for `this` when its type is known, because others can see it from then on.
    f["checker/checker.go"].sub("""			if parameter == nil {
				sig.setThisParameter(c, c.createSymbolWithType(context.ThisParameter(), nil /*type*/))
			}
			c.assignParameterType(sig.ThisParameter(), c.getTypeOfSymbol(context.ThisParameter()))
""", """			added := parameter == nil
			if added {
				parameter = c.createSymbolWithType(context.ThisParameter(), nil /*type*/)
			}
			c.assignParameterType(parameter, c.getTypeOfSymbol(context.ThisParameter()))
			if added {
				sig.setThisParameter(c, parameter)
			}
""")

    # goosert/fmt has no reflection, so named integers become plain ones.
    f["packagejson/jsonvalue.go"].sub('"unknown(%d)", t)', '"unknown(%d)", int(t))')
    f["printer/namegenerator.go"].sub('"_%d", count-26)', '"_%d", int(count-26))')
    f["printer/factory.go"].sub('"(auto@%d)", id)', '"(auto@%d)", int(id))', 2)
    f["printer/factory.go"].regex(
        r'"\(generated@%v\)", (ast\.GetNodeId\(.*\))\)$', r'"(generated@%v)", uint64(\1))', 2)
    f["ast/utilities.go"].sub("modifier replaced: %d\", node.Kind)", "modifier replaced: %d\", int(node.Kind))")
    f["module/resolver.go"].sub("""	isExtraExtension := slices.Contains(r.resolver.allContentMapperExtensions, extension)
	if !isExtraExtension {
		extension = tspath.RootedFilePathFromPath(fileName.path).Extension()
	}
	if len(r.compilerOptions.ModuleSuffixes) == 0 {
		candidate := tspath.RootedFilePathFromPath(fileName.path)
		if r.tryFileLookup(candidate) {
			return candidate, true
		}
		return "", false
	}
""", """	if len(r.compilerOptions.ModuleSuffixes) == 0 {
		candidate := tspath.RootedFilePathFromPath(fileName.path)
		if r.tryFileLookup(candidate) {
			return candidate, true
		}
		return "", false
	}
	isExtraExtension := slices.Contains(r.resolver.allContentMapperExtensions, extension)
	if !isExtraExtension {
		extension = tspath.RootedFilePathFromPath(fileName.path).Extension()
	}
""")
    # The peer dependencies of a package are asked for with each of its files.
    f["packagejson/cache.go"].regex(r"^type InfoCacheEntry struct \{\n", """type InfoCacheEntry struct {
	PeerDependencies *string // what the resolver found for PackageDirectory, if it looked
""")
    f["module/resolver.go"].sub("PeerDependencies: r.readPackageJsonPeerDependencies(packageInfo),", "PeerDependencies: r.peerDependencies(packageInfo),")
    f["module/resolver.go"].text += """
func (r *resolutionState) peerDependencies(info *packagejson.InfoCacheEntry) string {
	if r.tracer != nil {
		return r.readPackageJsonPeerDependencies(info)
	}
	if info.PeerDependencies == nil {
		found := r.readPackageJsonPeerDependencies(info)
		info.PeerDependencies = &found
	}
	return *info.PeerDependencies
}
"""
    f["module/resolver.go"].sub('moduleResolution: %d", moduleResolution)', 'moduleResolution: %d", int(moduleResolution))')
    f["compiler/fileInclude.go"].sub('"unknown reason: %v", r.kind)', '"unknown reason: %v", int(r.kind))', 5)
    printer = f["printer/printer.go"]
    printer.sub('kind: %v", snippetElement.Kind)', 'kind: %v", int(snippetElement.Kind))')
    printer.sub('precedence: %v", precedence)', 'precedence: %v", int(precedence))')
    printer.sub('WriteKind: %v", writeKind)', 'WriteKind: %v", int(writeKind))')
    printer.sub('bracket: %v", format&LFBracketsMask)', 'bracket: %v", int(format&LFBracketsMask))', 2)
    f["spanmap/spanmap.go"].regex(r"(?<=, )p\.(?:Virtual|Original)Pos(?=[,)])", r"int(\g<0>)", 6)
    f["transformers/estransforms/esdecorator.go"].regex(r"(?<=, )tx\.top(?:\.next)?\.kind(?=, )", r"int(\g<0>)", 7)


def untrace(file):
    """Remove the events of --generateTrace."""
    for header in ("if p.tracing != nil {", "if loader.tracing != nil {", "if e.tr != nil {", "if opts.Tracing != nil {",
                   "if p.hosts.Tracing != nil {", "if tr := p.hosts.Tracing; tr != nil {", "if tr := p.tracing; tr != nil {",
                   "if tr := loader.tracing; tr != nil {", "if traceDone != nil {"):
        file.drop_blocks(header, file.text.count(header))
    file.text = "".join(line for line in file.text.splitlines(True) if "var traceDone func()" not in line)


def share_answers(files):
    """Keep finished types, signatures and comparisons in one table instead of many maps, see checker/answers.go."""
    f = files["checker/checker.go"]
    # Instantiations, by the target and the type arguments.
    f.sub("	c.emptyGenericType.AsObjectType().instantiations = make(map[CacheHashKey]*Type)\n", "")
    f.sub("			d.instantiations = make(map[CacheHashKey]*Type)\n"
          "			d.instantiations[getTypeListKey(d.resolvedTypeArguments)] = t\n",
          "			c.setInstantiation(words.Of(d), getTypeListKey(d.resolvedTypeArguments), t)\n")
    f.sub("	d.instantiations = make(map[CacheHashKey]*Type)\n	d.instantiations[getTypeListKey(d.TypeParameters())] = t\n",
          "	c.setInstantiation(words.Of(d), getTypeListKey(d.TypeParameters()), t)\n")
    f.sub("	if data.instantiations == nil {\n		instantiations := make(map[CacheHashKey]*Type)\n", "	if !data.instantiated {\n")
    f.sub("			instantiations[getTypeInstantiationKey(typeParameters, target.alias, false)] = target\n",
          "			c.setInstantiation(words.Of(data), getTypeInstantiationKey(typeParameters, target.alias, false), target)\n")
    f.sub("		words.PublishMap(&data.instantiations, instantiations)\n", "		data.instantiated = true\n")
    f.sub("				words.PublishSlice(&links.typeParameters, typeParameters)\n				instantiations := make(map[CacheHashKey]*Type)\n"
          "				instantiations[getTypeListKey(typeParameters)] = t\n				words.PublishMap(&links.instantiations, instantiations)\n",
          "				c.setInstantiation(words.Of(links), getTypeListKey(typeParameters), t)\n"
          "				words.PublishSlice(&links.typeParameters, typeParameters)\n")
    f.regex(r"^			instantiations := make\(map\[CacheHashKey\]\*Type\)\n(			// The identity)", r"\1")
    f.sub("				instantiations[getConditionalTypeKey(outerTypeParameters, nil /*alias*/, false /*forConstraint*/)] = t\n",
          "				c.setInstantiation(words.Of(root), getConditionalTypeKey(outerTypeParameters, nil /*alias*/, false /*forConstraint*/), t)\n")
    f.sub("			root.instantiations = instantiations\n", "")
    f.sub("	if t, ok := intf.instantiations[id]; ok {\n", "	if t := c.getInstantiation(words.Of(intf), id); t != nil {\n")
    f.sub("	t = words.Intern(intf.instantiations, id, t)\n",
          "	t = words.At[Type](c.answers.intern(answerKey(words.Of(intf), id), words.Of(t)))\n")
    f.regex(r"\b(data|root|links)\.instantiations\[key\] = (\w+)$", r"c.setInstantiation(words.Of(\1), key, \2)", 4)
    f.regex(r"\b(data|root|links)\.instantiations\[key\]$", r"c.getInstantiation(words.Of(\1), key)", 4)
    types = files["checker/types.go"]
    types.regex(r"^	instantiations +map\[CacheHashKey\]\*Type // Map of type instantiations\n", "")
    types.regex(r"^	instantiations +map\[CacheHashKey\]\*Type.*\n", "", 2)

    # Direct dynamic-import tracking in Parser (avoids O(N^2) text scan + GetNodeAtPosition on TS files).
    files["ast/utilities.go"].sub("""func IsImportCall(node *Node) bool {
	if !IsCallExpression(node) {
		return false
	}
	e := node.Expression()
	return e.Kind == KindImportKeyword || IsImportPhaseMetaProperty(e)
}""", """func IsImportCall(node *Node) bool {
	if node.Kind != KindCallExpression {
		return false
	}
	e := node.AsCallExpression().Expression
	return e.Kind == KindImportKeyword || (e.Kind == KindMetaProperty && IsImportPhaseMetaProperty(e))
}""")
    parser_go = files["parser/parser.go"]
    parser_go.sub("	reparseList                []*ast.Node\n",
                  "	reparseList                []*ast.Node\n	dynamicImports             []*ast.Node\n")
    parser_go.sub("	reparsedClonesLen           int\n",
                  "	reparsedClonesLen           int\n	dynamicImportsLen           int\n")
    parser_go.sub("		reparsedClonesLen:           len(p.reparsedClones),\n",
                  "		reparsedClonesLen:           len(p.reparsedClones),\n		dynamicImportsLen:           len(p.dynamicImports),\n")
    parser_go.sub("""	p.diagnostics = p.diagnostics[0:state.diagnosticsLen]
	p.jsDiagnostics = p.jsDiagnostics[0:state.jsDiagnosticsLen]
	p.jsdocInfos = p.jsdocInfos[0:state.jsdocInfosLen]
	p.reparsedClones = p.reparsedClones[0:state.reparsedClonesLen]
""", """	if len(p.diagnostics) != state.diagnosticsLen {
		p.diagnostics = p.diagnostics[0:state.diagnosticsLen]
	}
	if len(p.jsDiagnostics) != state.jsDiagnosticsLen {
		p.jsDiagnostics = p.jsDiagnostics[0:state.jsDiagnosticsLen]
	}
	if len(p.jsdocInfos) != state.jsdocInfosLen {
		p.jsdocInfos = p.jsdocInfos[0:state.jsdocInfosLen]
	}
	if len(p.reparsedClones) != state.reparsedClonesLen {
		p.reparsedClones = p.reparsedClones[0:state.reparsedClonesLen]
	}
	if len(p.dynamicImports) != state.dynamicImportsLen {
		p.dynamicImports = p.dynamicImports[0:state.dynamicImportsLen]
	}
""")
    parser_go.sub("""func (p *Parser) parseImportType() *ast.Node {
	p.sourceFlags |= ast.NodeFlagsPossiblyContainsDynamicImport""", """func (p *Parser) parseImportType() *ast.Node {
	p.sourceFlags |= ast.NodeFlagsPossiblyContainsDynamicImport
	dynIdx := len(p.dynamicImports)
	p.dynamicImports = append(p.dynamicImports, nil)""")
    parser_go.sub("	return p.finishNode(p.factory.NewImportTypeNode(isTypeOf, typeNode, attributes, qualifier, typeArguments), pos)\n}",
                  "	node := p.finishNode(p.factory.NewImportTypeNode(isTypeOf, typeNode, attributes, qualifier, typeArguments), pos)\n	p.dynamicImports[dynIdx] = node\n	return node\n}")
    parser_go.sub("""			inner := expression
			argumentList := p.parseArgumentList()
			isOptionalChain := questionDotToken != nil || p.tryReparseOptionalChain(expression)
			expression = p.checkCommonJSModuleIndicator(p.checkJSSyntax(p.finishNode(p.factory.NewCallExpression(expression, questionDotToken, typeArguments, argumentList, core.IfElse(isOptionalChain, ast.NodeFlagsOptionalChain, ast.NodeFlagsNone)), pos)))
			p.unparseExpressionWithTypeArguments(inner, typeArguments, expression)""", """			inner := expression
			dynIdx := -1
			if expression.Kind == ast.KindImportKeyword || (expression.Kind == ast.KindMetaProperty && ast.IsImportPhaseMetaProperty(expression)) {
				dynIdx = len(p.dynamicImports)
				p.dynamicImports = append(p.dynamicImports, nil)
			}
			argumentList := p.parseArgumentList()
			isOptionalChain := questionDotToken != nil || p.tryReparseOptionalChain(expression)
			expression = p.checkCommonJSModuleIndicator(p.checkJSSyntax(p.finishNode(p.factory.NewCallExpression(expression, questionDotToken, typeArguments, argumentList, core.IfElse(isOptionalChain, ast.NodeFlagsOptionalChain, ast.NodeFlagsNone)), pos)))
			if dynIdx >= 0 {
				p.dynamicImports[dynIdx] = expression
			}
			p.unparseExpressionWithTypeArguments(inner, typeArguments, expression)""")
    parser_go.sub("""	if !result.IsDeclarationFile && result.ExternalModuleIndicator != nil && len(p.possibleAwaitSpans) > 0 {
		reparse := p.finishNode(p.reparseTopLevelAwait(result), pos)
		if node != reparse {
			// Reparsing can change which CommonJS constructs exist, so recompute from the final tree.
			if p.contextFlags&ast.NodeFlagsJavaScriptFile != 0 {
				p.commonJSModuleIndicator = findCommonJSModuleIndicator(reparse)
			}
			result = reparse.AsSourceFile()
			p.finishSourceFile(result, isDeclarationFile)
		}
	}
	collectExternalModuleReferences(result)""", """	reparsedAwait := false
	if !result.IsDeclarationFile && result.ExternalModuleIndicator != nil && len(p.possibleAwaitSpans) > 0 {
		reparse := p.finishNode(p.reparseTopLevelAwait(result), pos)
		if node != reparse {
			reparsedAwait = true
			// Reparsing can change which CommonJS constructs exist, so recompute from the final tree.
			if p.contextFlags&ast.NodeFlagsJavaScriptFile != 0 {
				p.commonJSModuleIndicator = findCommonJSModuleIndicator(reparse)
			}
			result = reparse.AsSourceFile()
			p.finishSourceFile(result, isDeclarationFile)
		}
	}
	if !reparsedAwait && !ast.IsInJSFile(result.AsNode()) && len(result.Diagnostics()) == 0 {
		collectExternalModuleReferencesFast(result, p.dynamicImports)
	} else {
		collectExternalModuleReferences(result)
	}""")
    files["parser/references.go"].text += """
func collectExternalModuleReferencesFast(file *ast.SourceFile, dynamicImports []*ast.Node) {
	for _, node := range file.Statements.Nodes {
		collectModuleReferences(file, node, false /*inAmbientModule*/)
	}
	for _, node := range dynamicImports {
		if node == nil {
			continue
		}
		if ast.IsImportCall(node) && len(node.Arguments()) > 0 && ast.IsStringLiteralLike(node.Arguments()[0]) {
			ast.SetImportsOfSourceFile(file, append(file.Imports(), node.Arguments()[0]))
		} else if ast.IsLiteralImportTypeNode(node) {
			ast.SetImportsOfSourceFile(file, append(file.Imports(), node.AsImportTypeNode().Argument.AsLiteralTypeNode().Literal))
		}
	}
}
"""
    # Fast GetNodeAtPosition (binary search top-level statements) and ForEachDynamicImportOrRequireCall (skip "require" in TS files + word boundaries).
    files["ast/utilities.go"].sub("""func GetNodeAtPosition(file *SourceFile, position int, includeJSDoc bool) *Node {
	current := file.AsNode()
	for {
		var child *Node
		if includeJSDoc {
			for _, jsdoc := range current.JSDoc(file) {
				if nodeContainsPosition(jsdoc, position) {
					child = jsdoc
					break
				}
			}
		}
		if child == nil {
			current.ForEachChild(func(node *Node) bool {
				if nodeContainsPosition(node, position) {
					child = node
					return true
				}
				return false
			})
		}
		if child == nil || IsMetaProperty(child) {
			return current
		}
		current = child
	}
}""", """func GetNodeAtPosition(file *SourceFile, position int, includeJSDoc bool) *Node {
	current := file.AsNode()
	if !includeJSDoc && file.Statements != nil && len(file.Statements.Nodes) > 0 {
		stmts := file.Statements.Nodes
		lo, hi := 0, len(stmts)
		for lo < hi {
			mid := int(uint(lo+hi) >> 1)
			if stmts[mid].End() <= position {
				lo = mid + 1
			} else {
				hi = mid
			}
		}
		if lo < len(stmts) && nodeContainsPosition(stmts[lo], position) {
			current = stmts[lo]
		} else if file.EndOfFileToken != nil && nodeContainsPosition(file.EndOfFileToken, position) {
			return file.EndOfFileToken
		} else {
			return current
		}
	}
	for {
		var child *Node
		if includeJSDoc {
			for _, jsdoc := range current.JSDoc(file) {
				if nodeContainsPosition(jsdoc, position) {
					child = jsdoc
					break
				}
			}
		}
		if child == nil {
			current.ForEachChild(func(node *Node) bool {
				if nodeContainsPosition(node, position) {
					child = node
					return true
				}
				return false
			})
		}
		if child == nil || IsMetaProperty(child) {
			return current
		}
		current = child
	}
}

func isASCIIIdentByte(b byte) bool {
	return (b >= 'a' && b <= 'z') || (b >= 'A' && b <= 'Z') || (b >= '0' && b <= '9') || b == '_' || b == '$'
}

func findImportOnly(text string, start int) (int, int) {
	index := max(start, 0)
	n := len(text)
	for index < n {
		next := strings.Index(text[index:], "import")
		if next < 0 {
			return -1, 0
		}
		index += next
		if (index == 0 || !isASCIIIdentByte(text[index-1])) && (index+6 == n || !isASCIIIdentByte(text[index+6])) {
			return index, 6
		}
		index += 6
	}
	return -1, 0
}""")
    files["ast/utilities.go"].sub("""	isJavaScriptFile := IsInJSFile(file.AsNode())
	lastIndex, size := findImportOrRequire(file.Text(), 0)
	for lastIndex >= 0 {""", """	isJavaScriptFile := IsInJSFile(file.AsNode())
	text := file.Text()
	var lastIndex, size int
	if isJavaScriptFile {
		lastIndex, size = findImportOrRequire(text, 0)
	} else {
		lastIndex, size = findImportOnly(text, 0)
	}
	for lastIndex >= 0 {""")
    files["ast/utilities.go"].sub("""		// skip past import/require
		lastIndex += size
		lastIndex, size = findImportOrRequire(file.Text(), lastIndex)""", """		// skip past import/require
		lastIndex += size
		if isJavaScriptFile {
			lastIndex, size = findImportOrRequire(text, lastIndex)
		} else {
			lastIndex, size = findImportOnly(text, lastIndex)
		}""")
    # Signatures that belong to a generic signature: direct L1 fields on rare signatureExtra (zero Type struct bloat).
    types.sub("""type signatureExtra struct {
	typeParameters        []*Type""", """type signatureExtra struct {
	erasedSignature       *Signature
	canonicalSignature    *Signature
	baseSignature         *Signature
	typeParameters        []*Type""")
    fc = files["checker/checker.go"]
    fc.sub("""func (c *Checker) getErasedSignature(signature *Signature) *Signature {
	if len(signature.TypeParameters()) == 0 {
		return signature
	}
	key := CachedSignatureKey{sig: signature, key: SignatureKeyErased}
	erased := c.cachedSignatures[key]
	if erased == nil {
		erased = c.instantiateSignatureEx(signature, newArrayToSingleTypeMapper(signature.TypeParameters(), c.anyType), true /*eraseTypeParameters*/)
		c.cachedSignatures[key] = erased
	}
	return erased
}

func (c *Checker) getCanonicalSignature(signature *Signature) *Signature {
	if len(signature.TypeParameters()) == 0 {
		return signature
	}
	key := CachedSignatureKey{sig: signature, key: SignatureKeyCanonical}
	canonical := c.cachedSignatures[key]
	if canonical == nil {
		canonical = c.createCanonicalSignature(signature)
		c.cachedSignatures[key] = canonical
	}
	return canonical
}""", """func (c *Checker) getErasedSignature(signature *Signature) *Signature {
	if signature.extra == nil || len(signature.extra.typeParameters) == 0 {
		return signature
	}
	extra := signature.extra
	if extra.erasedSignature != nil {
		return extra.erasedSignature
	}
	erased := c.instantiateSignatureEx(signature, newArrayToSingleTypeMapper(extra.typeParameters, c.anyType), true /*eraseTypeParameters*/)
	return words.Publish(&extra.erasedSignature, erased)
}

func (c *Checker) getCanonicalSignature(signature *Signature) *Signature {
	if signature.extra == nil || len(signature.extra.typeParameters) == 0 {
		return signature
	}
	extra := signature.extra
	if extra.canonicalSignature != nil {
		return extra.canonicalSignature
	}
	canonical := c.createCanonicalSignature(signature)
	return words.Publish(&extra.canonicalSignature, canonical)
}""")
    fc.sub("""func (c *Checker) getBaseSignature(signature *Signature) *Signature {
	typeParameters := signature.TypeParameters()
	if len(typeParameters) == 0 {
		return signature
	}
	key := CachedSignatureKey{sig: signature, key: SignatureKeyBase}
	if cached := c.cachedSignatures[key]; cached != nil {
		return cached
	}""", """func (c *Checker) getBaseSignature(signature *Signature) *Signature {
	if signature.extra == nil || len(signature.extra.typeParameters) == 0 {
		return signature
	}
	extra := signature.extra
	if extra.baseSignature != nil {
		return extra.baseSignature
	}
	typeParameters := extra.typeParameters""")
    fc.sub("""	result := c.instantiateSignatureEx(signature, newTypeMapper(typeParameters, baseConstraints), true /*eraseTypeParameters*/)
	c.cachedSignatures[key] = result
	return result""", """	result := c.instantiateSignatureEx(signature, newTypeMapper(typeParameters, baseConstraints), true /*eraseTypeParameters*/)
	return words.Publish(&extra.baseSignature, result)""")
    # Types and signatures that belong to another one.
    for name in ("checker/checker.go", "checker/flow.go"):
        f = files[name]
        for kind, count in ("Type", (24, 1)), ("Signature", (4, 0)):
            count = count[name != "checker/checker.go"]
            field = rf"c\.cached{kind}s\[(key|Cached{kind}Key\{{.*?\}})\]"
            if kind == "Type" and count > 1:
                f.sub("	c.cachedTypes = make(map[CachedTypeKey]*Type)\n", "")
                f.sub("	c.cachedSignatures = make(map[CachedSignatureKey]*Signature)\n", "	c.answers = newAnswersForProgram(len(program.SourceFiles()))\n")
                f.regex(r"^	cachedTypes +map\[CachedTypeKey\]\*Type$", "	answers *answers")
                f.regex(r"^	cachedSignatures +map\[CachedSignatureKey\]\*Signature\n", "")
            f.text = re.sub(rf"\b(\w+), ok := {field}; ok ", rf"\1 := c.getCached{kind}(\2); \1 != nil ", f.text)
            f.text = re.sub(rf"{field} = (.*)", rf"c.setCached{kind}(\1, \2)", f.text)
            f.text = re.sub(field, rf"c.getCached{kind}(\1)", f.text)
    # Types that stand for a list of types, or for a key that has two numbers.
    f = files["checker/checker.go"]
    for name, field in ("Intersection", "intersectionTypes"), ("Indexed", "indexedAccessTypes"):
        f.regex(rf"^	{field} +map\[CacheHashKey\]\*Type\n", "")
        f.regex(rf"^	c\.{field} = make\(.*\n", "")
        f.regex(rf"c\.{field}\[key\] = (\w+)$", rf"c.setInstantiation(answers{name}, key, \1)")
        f.regex(rf"c\.{field}\[key\]$", rf"c.getInstantiation(answers{name}, key)")
    for name, field in ("Union", "unionTypes"), ("Tuple", "tupleTypes"), ("Error", "errorTypes"), ("Template", "templateLiteralTypes"):
        f.regex(rf"^	{field} +map\[CacheHashKey\]\*Type\n", "")
        f.regex(rf"^	c\.{field} = make\(.*\n", "")
        f.regex(rf"c\.{field}\[key\]$", rf"c.getInstantiation(answers{name}, key)")
        if name == "Error":
            f.sub(f"c.{field}[key] = errorType", f"c.setInstantiation(answers{name}, key, errorType)")
        else:
            f.sub(f"words.Intern(c.{field}, key, t)", f"c.addInstantiation(answers{name}, key, t)")
    f.sub("words.At[Type](c.answers.intern(answerKey(words.Of(intf), id), words.Of(t)))", "c.addInstantiation(words.Of(intf), id, t)")
    f.drop("Checker.UnionTypes")
    f.regex(r"^	propertiesTypes +map.*\n", "")
    f.regex(r"^	c\.propertiesTypes = make\(.*\n", "")
    f.sub("if cached, ok := c.propertiesTypes[key]; ok {\n", "if cached := c.getPropertiesType(key); cached != nil {\n")
    f.sub("c.propertiesTypes[key] = result\n", "c.setPropertiesType(key, result)\n")
    f.regex(r"^	memberLayoutCache +map.*\n", "")
    f.sub("	layout := c.memberLayoutCache[key]\n", "	layout := words.At[MemberLayout](c.answers.find(answerKey(answersLayout, key)))\n")
    f.regex(r"^		if c\.memberLayoutCache == nil \{\n.*\n		\}\n", "")
    f.sub("		c.memberLayoutCache[key] = layout\n", "		c.answers.set(answerKey(answersLayout, key), words.Of(layout))\n")
    relater = files["checker/relater.go"]
    relater.sub("		related := relation.get(id)\n", "		related := c.getRelated(relation, id)\n")
    relater.sub("		relation.set(id, ", "		c.setRelated(relation, id, ")
    relater.sub("r.relation.get(id)", "r.c.getRelated(r.relation, id)")
    relater.regex(r"r\.relation\.set\(", "r.c.setRelated(r.relation, ", 2)
    files["checker/checker.go"].regex(r"^			instantiations: +nil,\n", "")
    # Cache target -> (declaration, outerTypeParameters) in L1 outerParams memo to skip symbol/Declarations/typeNodeLinks radix walk.
    files["checker/checker.go"].sub("""func (c *Checker) getObjectTypeInstantiation(t *Type, m *TypeMapper, alias *TypeAlias) *Type {
	var declaration *ast.Node
	var target *Type
	var typeParameters []*Type
	switch {
	case t.objectFlags&ObjectFlagsReference != 0: // Deferred type reference
		declaration = t.AsTypeReference().node
	case t.objectFlags&ObjectFlagsInstantiationExpressionType != 0:
		declaration = t.AsInstantiationExpressionType().node
	default:
		declaration = t.symbol.Declarations()[0]
	}
	links := c.typeNodeLinks.Get(declaration)
	switch {
	case t.objectFlags&ObjectFlagsReference != 0: // Deferred type reference
		target = links.resolvedType
	case t.objectFlags&ObjectFlagsInstantiated != 0:
		target = t.Target()
	default:
		target = t
	}
	typeParameters = links.getOuterTypeParameters()
	if typeParameters == nil {
		// The first time an anonymous type is instantiated we compute and store a list of the type
		// parameters that are in scope (and therefore potentially referenced). For type literals that
		// aren't the right hand side of a generic type alias declaration we optimize by reducing the
		// set of type parameters to those that are possibly referenced in the literal.
		typeParameters = c.getOuterTypeParameters(declaration, true /*includeThisTypes*/)
		if len(target.alias.TypeArguments()) == 0 {
			if t.objectFlags&(ObjectFlagsReference|ObjectFlagsInstantiationExpressionType) != 0 {
				typeParameters = core.Filter(typeParameters, func(tp *Type) bool {
					return c.isTypeParameterPossiblyReferenced(tp, declaration)
				})
			} else if target.symbol.Flags()&(ast.SymbolFlagsMethod|ast.SymbolFlagsTypeLiteral) != 0 {
				typeParameters = core.Filter(typeParameters, func(tp *Type) bool {
					return core.Some(t.symbol.Declarations(), func(d *ast.Node) bool {
						return c.isTypeParameterPossiblyReferenced(tp, d)
					})
				})
			}
		}
		if typeParameters == nil {
			typeParameters = []*Type{}
		}
		links.setOuterTypeParameters(c, typeParameters)
		c.parameterLists++
	}
	if len(typeParameters) == 0 {
		t.objectFlags |= ObjectFlagsNoOuterTypeParameters
		return t
	}""", """func (c *Checker) getObjectTypeInstantiation(t *Type, m *TypeMapper, alias *TypeAlias) *Type {
	var declaration *ast.Node
	var target *Type
	var memoKey uint32
	var memo *outerParamsMemo
	if t.objectFlags&(ObjectFlagsReference|ObjectFlagsInstantiationExpressionType) == 0 {
		if t.objectFlags&ObjectFlagsInstantiated != 0 {
			target = t.Target()
		} else {
			target = t
		}
		memoKey = words.Of(target)
		memo = &c.memos.outerParams[memoKey*0x9e3779b1>>(32-outerParamsMemoBits)]
		if memo.key != memoKey {
			return c.getObjectTypeInstantiationMemoMissSlow(t, target, t.symbol.Declarations()[0], m, alias, memoKey, memo)
		}
		declaration = memo.declaration
	} else if t.objectFlags&ObjectFlagsReference != 0 {
		declaration = t.AsTypeReference().node
		memoKey = words.Of(declaration)
		memo = &c.memos.outerParams[memoKey*0x9e3779b1>>(32-outerParamsMemoBits)]
		if memo.key != memoKey {
			return c.getObjectTypeInstantiationMemoMissSlow(t, nil, declaration, m, alias, memoKey, memo)
		}
		target = memo.target
	} else {
		declaration = t.AsInstantiationExpressionType().node
		if t.objectFlags&ObjectFlagsInstantiated != 0 {
			target = t.Target()
		} else {
			target = t
		}
		return c.getObjectTypeInstantiationMemoMissSlow(t, target, declaration, m, alias, 0, nil)
	}
	nParams := len(memo.typeParameters)
	if nParams == 1 {
		return c.getObjectTypeInstantiation1(t, target, declaration, m, alias, memo.typeParameters[0])
	}
	if nParams > 4 {
		return c.getObjectTypeInstantiationManySlow(t, target, declaration, m, alias, memo.typeParameters)
	}
	p0 := memo.typeParameters[0]
	p1 := memo.typeParameters[1]
	var p2, p3 *Type
	if nParams > 2 {
		p2 = memo.typeParameters[2]
	}
	if nParams > 3 {
		p3 = memo.typeParameters[3]
	}
	return c.getObjectTypeInstantiationFast(t, target, declaration, m, alias, nParams, p0, p1, p2, p3)
}

func (c *Checker) getObjectTypeInstantiation1(t *Type, target *Type, declaration *ast.Node, m *TypeMapper, alias *TypeAlias, p0 *Type) *Type {
	var a0 *Type
	if tMapper := t.Mapper(); tMapper == nil {
		a0 = getMappedType(p0, m)
	} else {
		a0 = c.mapTypeWithCompositeMapper(p0, tMapper, m)
	}
	newAlias := alias
	if newAlias == nil && t.alias != nil {
		newAlias = c.instantiateTypeAlias(t.alias, m)
	}
	data := target.AsObjectType()
	singleSig := t.objectFlags&ObjectFlagsSingleSignatureType != 0
	if a0 == p0 && !singleSig && (newAlias == target.alias || newAlias != nil && target.alias != nil && newAlias.symbol == target.alias.symbol && slices.Equal(newAlias.typeArguments, target.alias.typeArguments)) {
		if data.instantiated == 0 {
			if c.isInDistributiveContext(declaration, nil /*symbol*/) {
				data.instantiated = 1
			} else {
				data.instantiated = 2
			}
		}
		if data.instantiated == 2 {
			return target
		}
	}
	var keyHi, keyLo uint64
	if newAlias == nil {
		keyHi, keyLo = typeListKey1Parts(a0)
		if singleSig {
			keyLo ^= 0x94d049bb133111eb
			keyHi ^= 0x55555555
		}
	} else {
		keyHi, keyLo = typeListAliasKeyPartsSlow(1, a0, nil, nil, nil, newAlias, singleSig)
	}
	if result := c.getInstantiationParts(words.Of(data), keyHi, keyLo); result != nil {
		return result
	}
	return c.getObjectTypeInstantiationMissFast(t, target, declaration, data, m, newAlias, a0, nil, nil, nil, 1, keyLo, keyHi)
}

func (c *Checker) getObjectTypeInstantiationMemoMissSlow(t *Type, target *Type, declaration *ast.Node, m *TypeMapper, alias *TypeAlias, memoKey uint32, memo *outerParamsMemo) *Type {
	links := c.typeNodeLinks.Get(declaration)
	if t.objectFlags&ObjectFlagsReference != 0 {
		target = links.resolvedType
	}
	typeParameters := links.getOuterTypeParameters()
	if typeParameters == nil {
		typeParameters = c.getOuterTypeParameters(declaration, true /*includeThisTypes*/)
		if len(target.alias.TypeArguments()) == 0 {
			if t.objectFlags&(ObjectFlagsReference|ObjectFlagsInstantiationExpressionType) != 0 {
				typeParameters = core.Filter(typeParameters, func(tp *Type) bool {
					return c.isTypeParameterPossiblyReferenced(tp, declaration)
				})
			} else if target.symbol.Flags()&(ast.SymbolFlagsMethod|ast.SymbolFlagsTypeLiteral) != 0 {
				typeParameters = core.Filter(typeParameters, func(tp *Type) bool {
					return core.Some(t.symbol.Declarations(), func(d *ast.Node) bool {
						return c.isTypeParameterPossiblyReferenced(tp, d)
					})
				})
			}
		}
		if typeParameters == nil {
			typeParameters = []*Type{}
		}
		links.setOuterTypeParameters(c, typeParameters)
		c.parameterLists++
	}
	if len(typeParameters) == 0 {
		t.objectFlags |= ObjectFlagsNoOuterTypeParameters
		return t
	}
	if memo != nil && target != nil {
		*memo = outerParamsMemo{key: memoKey, target: target, declaration: declaration, typeParameters: typeParameters}
	}
	nParams := len(typeParameters)
	if nParams == 1 {
		return c.getObjectTypeInstantiation1(t, target, declaration, m, alias, typeParameters[0])
	}
	if nParams > 4 {
		return c.getObjectTypeInstantiationManySlow(t, target, declaration, m, alias, typeParameters)
	}
	p0 := typeParameters[0]
	p1 := typeParameters[1]
	var p2, p3 *Type
	if nParams > 2 {
		p2 = typeParameters[2]
	}
	if nParams > 3 {
		p3 = typeParameters[3]
	}
	return c.getObjectTypeInstantiationFast(t, target, declaration, m, alias, nParams, p0, p1, p2, p3)
}

func (c *Checker) getObjectTypeInstantiationFast(t *Type, target *Type, declaration *ast.Node, m *TypeMapper, alias *TypeAlias, nParams int, p0, p1, p2, p3 *Type) *Type {""")
    # Avoid heap-allocating typeArguments on cache hits for 1-4 outer type parameters in getObjectTypeInstantiation.
    files["checker/checker.go"].sub("""	typeArguments := make([]*Type, len(typeParameters))
	for i, tp := range typeParameters {
		typeArguments[i] = c.mapTypeWithCompositeMapper(tp, t.Mapper(), m)
	}
	newAlias := alias
	if newAlias == nil {
		newAlias = c.instantiateTypeAlias(t.alias, m)
	}
	data := target.AsObjectType()
	key := getTypeInstantiationKey(typeArguments, newAlias, t.objectFlags&ObjectFlagsSingleSignatureType != 0)
	if !data.instantiated {
		// The identity instantiation isn't the declared type itself when the type is declared in a
		// distributive context, as instantiation maps distributed type parameters back to their
		// non-distributed form.
		if !c.isInDistributiveContext(declaration, nil /*symbol*/) {
			c.setInstantiation(words.Of(data), getTypeInstantiationKey(typeParameters, target.alias, false), target)
		}
		data.instantiated = true
	}
	result := c.getInstantiation(words.Of(data), key)
	if result == nil {""", """	var a0, a1, a2, a3 *Type
	tMapper := t.Mapper()
	if tMapper == nil {
		a0 = getMappedType(p0, m)
		if nParams > 1 {
			a1 = getMappedType(p1, m)
		}
		if nParams > 2 {
			a2 = getMappedType(p2, m)
		}
		if nParams > 3 {
			a3 = getMappedType(p3, m)
		}
	} else {
		a0 = c.mapTypeWithCompositeMapper(p0, tMapper, m)
		if nParams > 1 {
			a1 = c.mapTypeWithCompositeMapper(p1, tMapper, m)
		}
		if nParams > 2 {
			a2 = c.mapTypeWithCompositeMapper(p2, tMapper, m)
		}
		if nParams > 3 {
			a3 = c.mapTypeWithCompositeMapper(p3, tMapper, m)
		}
	}
	newAlias := alias
	if newAlias == nil {
		newAlias = c.instantiateTypeAlias(t.alias, m)
	}
	data := target.AsObjectType()
	singleSig := t.objectFlags&ObjectFlagsSingleSignatureType != 0
	if !singleSig && (newAlias == target.alias || newAlias != nil && target.alias != nil && newAlias.symbol == target.alias.symbol && slices.Equal(newAlias.typeArguments, target.alias.typeArguments)) {
		isIdentity := a0 == p0 &&
			(nParams < 2 || a1 == p1) &&
			(nParams < 3 || a2 == p2) &&
			(nParams < 4 || a3 == p3)
		if isIdentity {
			if data.instantiated == 0 {
				if c.isInDistributiveContext(declaration, nil /*symbol*/) {
					data.instantiated = 1
				} else {
					data.instantiated = 2
				}
			}
			if data.instantiated == 2 {
				return target
			}
		}
	}
	var keyHi, keyLo uint64
	if newAlias == nil {
		switch nParams {
		case 1:
			keyHi, keyLo = typeListKey1Parts(a0)
		case 2:
			keyHi, keyLo = typeListKey2Parts(a0, a1)
		case 3:
			keyHi, keyLo = typeListKey3Parts(a0, a1, a2)
		default:
			keyHi, keyLo = typeListKey4Parts(a0, a1, a2, a3)
		}
		if singleSig {
			keyLo ^= 0x94d049bb133111eb
			keyHi ^= 0x55555555
		}
	} else {
		keyHi, keyLo = typeListAliasKeyPartsSlow(nParams, a0, a1, a2, a3, newAlias, singleSig)
	}
	if result := c.getInstantiationParts(words.Of(data), keyHi, keyLo); result != nil {
		return result
	}
	return c.getObjectTypeInstantiationMissFast(t, target, declaration, data, m, newAlias, a0, a1, a2, a3, nParams, keyLo, keyHi)
}

func (c *Checker) getObjectTypeInstantiationMissFast(t *Type, target *Type, declaration *ast.Node, data *ObjectType, m *TypeMapper, newAlias *TypeAlias, a0, a1, a2, a3 *Type, nParams int, keyLo, keyHi uint64) *Type {
	typeParameters := c.typeNodeLinks.Get(declaration).getOuterTypeParameters()
	return c.getObjectTypeInstantiationMiss(t, target, data, m, newAlias, typeParameters, nil, a0, a1, a2, a3, nParams, keyLo, keyHi)
}

func typeListAliasKeyPartsSlow(nParams int, a0, a1, a2, a3 *Type, alias *TypeAlias, flag bool) (uint64, uint64) {
	b := newKey()
	b.writeInt(nParams)
	b.writeType(a0)
	if nParams > 1 {
		b.writeType(a1)
	}
	if nParams > 2 {
		b.writeType(a2)
	}
	if nParams > 3 {
		b.writeType(a3)
	}
	b.writeAlias(alias)
	if flag {
		b.writeByte('!')
	}
	k := b.hash()
	return k.Hi, k.Lo
}

func (c *Checker) getObjectTypeInstantiationManySlow(t *Type, target *Type, declaration *ast.Node, m *TypeMapper, alias *TypeAlias, typeParameters []*Type) *Type {
	tMapper := t.Mapper()
	nParams := len(typeParameters)
	typeArguments := make([]*Type, nParams)
	if tMapper == nil {
		for i, tp := range typeParameters {
			typeArguments[i] = getMappedType(tp, m)
		}
	} else {
		for i, tp := range typeParameters {
			typeArguments[i] = c.mapTypeWithCompositeMapper(tp, tMapper, m)
		}
	}
	newAlias := alias
	if newAlias == nil {
		newAlias = c.instantiateTypeAlias(t.alias, m)
	}
	data := target.AsObjectType()
	singleSig := t.objectFlags&ObjectFlagsSingleSignatureType != 0
	if !singleSig && (newAlias == target.alias || newAlias != nil && target.alias != nil && newAlias.symbol == target.alias.symbol && slices.Equal(newAlias.typeArguments, target.alias.typeArguments)) {
		isIdentity := true
		for i, tp := range typeParameters {
			if typeArguments[i] != tp {
				isIdentity = false
				break
			}
		}
		if isIdentity {
			if data.instantiated == 0 {
				if c.isInDistributiveContext(declaration, nil /*symbol*/) {
					data.instantiated = 1
				} else {
					data.instantiated = 2
				}
			}
			if data.instantiated == 2 {
				return target
			}
		}
	}
	k := getTypeInstantiationKey(typeArguments, newAlias, singleSig)
	if result := c.getInstantiationParts(words.Of(data), k.Hi, k.Lo); result != nil {
		return result
	}
	return c.getObjectTypeInstantiationMiss(t, target, data, m, newAlias, typeParameters, typeArguments, nil, nil, nil, nil, nParams, k.Lo, k.Hi)
}

func (c *Checker) getObjectTypeInstantiationMiss(t *Type, target *Type, data *ObjectType, m *TypeMapper, newAlias *TypeAlias, typeParameters []*Type, typeArguments []*Type, a0, a1, a2, a3 *Type, nParams int, keyLo, keyHi uint64) *Type {
	key := CacheHashKey{Hi: keyHi, Lo: keyLo}
	var result *Type
	if result == nil {
		if nParams <= 4 {
			switch nParams {
			case 1:
				typeArguments = []*Type{a0}
			case 2:
				typeArguments = []*Type{a0, a1}
			case 3:
				typeArguments = []*Type{a0, a1, a2}
			default:
				typeArguments = []*Type{a0, a1, a2, a3}
			}
		}""")
    # Avoid slice allocation on cached 1..4-arg non-tuple TypeReference instantiations.
    files["checker/checker.go"].sub("""			if objectFlags&ObjectFlagsReference != 0 && t.AsTypeReference().node == nil {
				resolvedTypeArguments := t.AsTypeReference().resolvedTypeArguments
				newTypeArguments := c.instantiateTypes(resolvedTypeArguments, m)
				if core.Same(newTypeArguments, resolvedTypeArguments) {
					return t
				}
				return c.createNormalizedTypeReference(t.Target(), newTypeArguments)
			}""", """			if objectFlags&ObjectFlagsReference != 0 && t.AsTypeReference().node == nil {
				resolvedTypeArguments := t.AsTypeReference().resolvedTypeArguments
				target := t.Target()
				n := len(resolvedTypeArguments)
				if n >= 1 && n <= 4 && target.objectFlags&ObjectFlagsTuple == 0 {
					a0 := c.instantiateType(resolvedTypeArguments[0], m)
					if n == 1 {
						if a0 == resolvedTypeArguments[0] {
							return t
						}
						keyHi, keyLo := typeListKey1Parts(a0)
						intf := target.AsInterfaceType()
						if res := c.getInstantiationParts(words.Of(intf), keyHi, keyLo); res != nil {
							return res
						}
						return c.createTypeReferenceWithKey(target, intf, CacheHashKey{Hi: keyHi, Lo: keyLo}, []*Type{a0})
					}
					a1 := c.instantiateType(resolvedTypeArguments[1], m)
					if n == 2 {
						if a0 == resolvedTypeArguments[0] && a1 == resolvedTypeArguments[1] {
							return t
						}
						keyHi, keyLo := typeListKey2Parts(a0, a1)
						intf := target.AsInterfaceType()
						if res := c.getInstantiationParts(words.Of(intf), keyHi, keyLo); res != nil {
							return res
						}
						return c.createTypeReferenceWithKey(target, intf, CacheHashKey{Hi: keyHi, Lo: keyLo}, []*Type{a0, a1})
					}
					a2 := c.instantiateType(resolvedTypeArguments[2], m)
					if n == 3 {
						if a0 == resolvedTypeArguments[0] && a1 == resolvedTypeArguments[1] && a2 == resolvedTypeArguments[2] {
							return t
						}
						keyHi, keyLo := typeListKey3Parts(a0, a1, a2)
						intf := target.AsInterfaceType()
						if res := c.getInstantiationParts(words.Of(intf), keyHi, keyLo); res != nil {
							return res
						}
						return c.createTypeReferenceWithKey(target, intf, CacheHashKey{Hi: keyHi, Lo: keyLo}, []*Type{a0, a1, a2})
					}
					a3 := c.instantiateType(resolvedTypeArguments[3], m)
					if a0 == resolvedTypeArguments[0] && a1 == resolvedTypeArguments[1] && a2 == resolvedTypeArguments[2] && a3 == resolvedTypeArguments[3] {
						return t
					}
					keyHi, keyLo := typeListKey4Parts(a0, a1, a2, a3)
					intf := target.AsInterfaceType()
					if res := c.getInstantiationParts(words.Of(intf), keyHi, keyLo); res != nil {
						return res
					}
					return c.createTypeReferenceWithKey(target, intf, CacheHashKey{Hi: keyHi, Lo: keyLo}, []*Type{a0, a1, a2, a3})
				}
				newTypeArguments := c.instantiateTypes(resolvedTypeArguments, m)
				if core.Same(newTypeArguments, resolvedTypeArguments) {
					return t
				}
				return c.createNormalizedTypeReference(target, newTypeArguments)
			}""")
    files["checker/checker.go"].body("getTypeListKey", """	switch len(types) {
	case 1:
		return typeListKey1(types[0])
	case 2:
		return typeListKey2(types[0], types[1])
	case 3:
		return typeListKey3(types[0], types[1], types[2])
	case 4:
		return typeListKey4(types[0], types[1], types[2], types[3])
	}
	b := newKey()
	b.writeTypes(types)
	return b.hash()""")
    files["checker/checker.go"].body("getTypeInstantiationKey", """	if alias == nil {
		n := len(typeArguments)
		if n >= 1 && n <= 4 {
			var key CacheHashKey
			switch n {
			case 1:
				key = typeListKey1(typeArguments[0])
			case 2:
				key = typeListKey2(typeArguments[0], typeArguments[1])
			case 3:
				key = typeListKey3(typeArguments[0], typeArguments[1], typeArguments[2])
			default:
				key = typeListKey4(typeArguments[0], typeArguments[1], typeArguments[2], typeArguments[3])
			}
			if singleSignature {
				key.Lo ^= 0x94d049bb133111eb
				key.Hi ^= 0x55555555
			}
			return key
		}
	}
	b := newKey()
	b.writeTypes(typeArguments)
	b.writeAlias(alias)
	if singleSignature {
		b.writeByte('!')
	}
	return b.hash()""")
    files["checker/checker.go"].body("Checker.createTypeReferenceEx", """	id := getTypeListKey(typeArguments)
	intf := target.AsInterfaceType()
	if t := c.getInstantiation(words.Of(intf), id); t != nil {
		return t
	}
	return c.createTypeReferenceMiss(target, intf, id, typeArguments, objectFlags)""")
    files["checker/checker.go"].body("getUnionKey", """	if origin == nil && alias == nil {
		switch len(types) {
		case 2:
			return typeListKey2(types[0], types[1])
		case 3:
			return typeListKey3(types[0], types[1], types[2])
		case 4:
			return typeListKey4(types[0], types[1], types[2], types[3])
		}
	}
	b := newKey()
	switch {
	case origin == nil:
		b.writeTypes(types)
	case origin.flags&TypeFlagsUnion != 0:
		b.writeByte('|')
		b.writeTypes(origin.Types())
	case origin.flags&TypeFlagsIntersection != 0:
		b.writeByte('&')
		b.writeTypes(origin.Types())
	case origin.flags&TypeFlagsIndex != 0:
		b.writeByte('#')
		b.writeType(origin)
		b.writeByte('|')
		b.writeTypes(types)
	default:
		panic("Unhandled case in getUnionKey")
	}
	b.writeAlias(alias)
	return b.hash()""")
    files["checker/checker.go"].body("Checker.getUnionTypeEx", """	n := len(types)
	if n == 0 {
		return c.neverType
	}
	if n == 1 {
		return types[0]
	}
	if n == 2 && origin == nil {
		t0, t1 := types[0], types[1]
		if alias == nil {
			f0, f1 := t0.flags, t1.flags
			if (f0|f1)&TypeFlagsUnion != 0 {
				id1, id2 := uint32(t0.id), uint32(t1.id)
				if id1 > id2 {
					id1, id2 = id2, id1
				}
				q := pairKey(answersUnionPair+uint32(unionReduction), id1, id2)
				mkHi := uint64(q.tag) | 1<<63
				memo := &c.memos.unions[q.low&(1<<memoBits-1)]
				if memo.key.Lo == q.low && memo.key.Hi == mkHi && memo.t != nil {
					return memo.t
				}
				if t := words.At[Type](c.answers.find(q)); t != nil {
					memo.key.Hi = mkHi
					memo.key.Lo = q.low
					memo.t = t
					return t
				}
				t := c.getUnionTypeWorker(types, unionReduction, nil, nil)
				if t != c.errorType {
					c.answers.set(q, words.Of(t))
					memo.key.Hi = mkHi
					memo.key.Lo = q.low
					memo.t = t
				}
				return t
			}
			if t0 == t1 {
				if f0&(TypeFlagsAny|TypeFlagsNever|TypeFlagsIntersection) == 0 && (c.strictNullChecks || f0&TypeFlagsNullable == 0) {
					return t0
				}
			} else if c.strictNullChecks && unionReduction != UnionReductionSubtype {
				f := f0 | f1
				const fastSkip = TypeFlagsNever | TypeFlagsAnyOrUnknown | TypeFlagsIntersection | TypeFlagsTemplateLiteral | TypeFlagsStringMapping
				if f&fastSkip == 0 && (f0&TypeFlagsUndefined == 0 || f1&TypeFlagsUndefined == 0) {
					reducible := false
					if unionReduction != UnionReductionNone && f&(TypeFlagsEnum|TypeFlagsLiteral|TypeFlagsUniqueESSymbol) != 0 {
						if f&(TypeFlagsString|TypeFlagsNumber|TypeFlagsBigInt|TypeFlagsESSymbol) != 0 {
							reducible = true
						} else if f0&TypeFlagsLiteral != 0 && f1&TypeFlagsLiteral != 0 &&
							(isFreshLiteralType(t0) && t0.AsLiteralType().regularType == t1 || isFreshLiteralType(t1) && t1.AsLiteralType().regularType == t0) {
							reducible = true
						}
					}
					if !reducible {
						a, b := t0, t1
						if CompareTypes(a, b) > 0 {
							a, b = b, a
						}
						key := typeListKey2(a, b)
						memo := &c.memos.unions[key.Lo&(1<<memoBits-1)]
						if memo.key.Lo == key.Lo && memo.key.Hi == key.Hi && memo.t != nil {
							return memo.t
						}
						if t := c.getInstantiation(answersUnion, key); t != nil {
							memo.key.Hi = key.Hi
							memo.key.Lo = key.Lo
							memo.t = t
							return t
						}
						objectFlags := ObjectFlagsNone
						if f&(TypeFlagsNotPrimitiveUnion|TypeFlagsInstantiable) == 0 {
							objectFlags = ObjectFlagsPrimitiveUnion
						}
						var prop ObjectFlags
						if a.flags&TypeFlagsNullable == 0 {
							prop |= a.objectFlags
						}
						if b.flags&TypeFlagsNullable == 0 {
							prop |= b.objectFlags
						}
						t := c.newUnionType2(objectFlags|(prop&ObjectFlagsPropagatingFlags), a, b)
						if a.flags&TypeFlagsBooleanLiteral != 0 && b.flags&TypeFlagsBooleanLiteral != 0 {
							t.flags |= TypeFlagsBoolean
						}
						t = c.addInstantiation(answersUnion, key, t)
						memo.key.Hi = key.Hi
						memo.key.Lo = key.Lo
						memo.t = t
						return t
					}
				}
			}
		} else if (t0.flags|t1.flags)&TypeFlagsUnion != 0 {
			return c.getUnionOfUnionWithAlias(types, t0, t1, unionReduction, alias)
		}
	}
	if origin == nil {
		return c.getUnionTypeOnce(types, unionReduction, alias)
	}
	return c.getUnionTypeWorker(types, unionReduction, alias, origin)""")
    files["checker/types.go"].sub("	constituentMap      map[*Type]*Type // Constituents keyed by unit type discriminants\n}",
                                  "	constituentMap      map[*Type]*Type // Constituents keyed by unit type discriminants\n	memberIncludes      TypeFlags\n}")
    files["checker/checker.go"].body("Checker.addTypesToUnion", """	var includes TypeFlags
	strictNull := c.strictNullChecks
	var lastType *Type
	earlier, sorted := 0, 0
	for _, t := range sourceTypes {
		if t == lastType {
			continue
		}
		lastType = t
		earlier = len(types)
		if t.flags&TypeFlagsUnion != 0 {
			u := t.AsUnionType()
			if t.alias != nil || u.origin != nil {
				includes |= TypeFlagsUnion
			}
			if mi := u.memberIncludes; mi != 0 && (strictNull || mi&TypeFlagsNullable == 0) {
				includes |= mi
				if earlier == 0 {
					types = append(types, u.types...)
					sorted = len(types)
				} else if earlier <= 16 {
					for _, s := range u.types {
						if slices.Index(types[:earlier], s) < 0 {
							types = append(types, s)
						}
					}
				} else {
					types = append(types, u.types...)
				}
				continue
			}
			for _, s := range u.types {
				flags := s.flags
				if flags&TypeFlagsNever != 0 {
					continue
				}
				includes |= flags & TypeFlagsIncludesMask
				if flags&TypeFlagsInstantiable != 0 {
					includes |= TypeFlagsIncludesInstantiable
				}
				if flags&TypeFlagsIntersection != 0 && s.objectFlags&ObjectFlagsIsConstrainedTypeVariable != 0 {
					includes |= TypeFlagsIncludesConstrainedTypeVariable
				}
				if flags&TypeFlagsAny != 0 {
					if s == c.wildcardType {
						includes |= TypeFlagsIncludesWildcard
					}
					if c.isErrorType(s) {
						includes |= TypeFlagsIncludesError
					}
				}
				if isFreshLiteralType(s) {
					includes |= TypeFlagsReserved3
				}
				if !strictNull && flags&TypeFlagsNullable != 0 {
					if s.objectFlags&ObjectFlagsContainsWideningType == 0 {
						includes |= TypeFlagsIncludesNonWideningType
					}
					continue
				}
				if earlier <= 16 && slices.Index(types[:earlier], s) >= 0 {
					continue
				}
				types = append(types, s)
			}
			if earlier == 0 {
				sorted = len(types)
			}
		} else {
			flags := t.flags
			if flags&TypeFlagsNever != 0 {
				continue
			}
			includes |= flags & TypeFlagsIncludesMask
			if flags&TypeFlagsInstantiable != 0 {
				includes |= TypeFlagsIncludesInstantiable
			}
			if flags&TypeFlagsIntersection != 0 && t.objectFlags&ObjectFlagsIsConstrainedTypeVariable != 0 {
				includes |= TypeFlagsIncludesConstrainedTypeVariable
			}
			if flags&TypeFlagsAny != 0 {
				if t == c.wildcardType {
					includes |= TypeFlagsIncludesWildcard
				}
				if c.isErrorType(t) {
					includes |= TypeFlagsIncludesError
				}
			}
			if isFreshLiteralType(t) {
				includes |= TypeFlagsReserved3
			}
			if !strictNull && flags&TypeFlagsNullable != 0 {
				if t.objectFlags&ObjectFlagsContainsWideningType == 0 {
					includes |= TypeFlagsIncludesNonWideningType
				}
				continue
			}
			if earlier <= 16 && slices.Index(types[:earlier], t) >= 0 {
				continue
			}
			types = append(types, t)
		}
	}
	n := len(types)
	if n == 2 {
		t0, t1 := types[0], types[1]
		if t0 == t1 {
			types[1] = nil
			types = types[:1]
		} else if CompareTypes(t0, t1) > 0 {
			types[0], types[1] = t1, t0
		}
	} else if n > 2 {
		sortTypes(types, sorted)
		unique := 1
		for _, t := range types[1:] {
			if t != types[unique-1] {
				types[unique] = t
				unique++
			}
		}
		if unique < n {
			clear(types[unique:])
			types = types[:unique]
		}
	}
	return types, includes""")
    files["checker/checker.go"].body("Checker.removeRedundantLiteralTypes", """	hasString := includes&TypeFlagsString != 0
	hasNumber := includes&TypeFlagsNumber != 0
	hasBigInt := includes&TypeFlagsBigInt != 0
	hasSymbol := includes&TypeFlagsESSymbol != 0
	hasVoid := reduceVoidUndefined && includes&TypeFlagsVoid != 0
	hasFresh := includes&TypeFlagsReserved3 != 0
	if !hasString && !hasNumber && !hasBigInt && !hasSymbol && !hasVoid && !hasFresh {
		return types
	}
	out := 0
	for i, t := range types {
		flags := t.flags
		remove := hasString && flags&(TypeFlagsStringLiteral|TypeFlagsTemplateLiteral|TypeFlagsStringMapping) != 0 ||
			hasNumber && flags&TypeFlagsNumberLiteral != 0 ||
			hasBigInt && flags&TypeFlagsBigIntLiteral != 0 ||
			hasSymbol && flags&TypeFlagsUniqueESSymbol != 0 ||
			hasVoid && flags&TypeFlagsUndefined != 0
		if !remove && hasFresh && isFreshLiteralType(t) {
			reg := t.AsLiteralType().regularType
			if out == i {
				remove = containsType(types, reg)
			} else {
				remove = containsType(types[:out], reg) || containsType(types[i+1:], reg)
			}
		}
		if !remove {
			if out != i {
				types[out] = t
			}
			out++
		}
	}
	if out < len(types) {
		clear(types[out:])
		types = types[:out]
	}
	return types""")
    files["checker/checker.go"].sub("""	objectFlags := core.IfElse(includes&TypeFlagsNotPrimitiveUnion != 0, ObjectFlagsNone, ObjectFlagsPrimitiveUnion) |
		core.IfElse(includes&TypeFlagsIntersection != 0, ObjectFlagsContainsIntersections, ObjectFlagsNone)
	return c.getUnionTypeFromSortedList(typeSet, objectFlags, alias, origin)""", """	objectFlags := core.IfElse(includes&TypeFlagsNotPrimitiveUnion != 0, ObjectFlagsNone, ObjectFlagsPrimitiveUnion) |
		core.IfElse(includes&TypeFlagsIntersection != 0, ObjectFlagsContainsIntersections, ObjectFlagsNone)
	mi := TypeFlagsNone
	if len(typeSet) == preRedLen {
		mi = includes &^ TypeFlagsUnion
	}
	return c.getUnionTypeFromSortedListWithIncludes(typeSet, objectFlags, alias, origin, mi)""")
    files["checker/checker.go"].sub("""func (c *Checker) getUnionTypeFromSortedList(types []*Type, precomputedObjectFlags ObjectFlags, alias *TypeAlias, origin *Type) *Type {
	if len(types) == 0 {""", """func (c *Checker) getUnionTypeFromSortedList(types []*Type, precomputedObjectFlags ObjectFlags, alias *TypeAlias, origin *Type) *Type {
	return c.getUnionTypeFromSortedListWithIncludes(types, precomputedObjectFlags, alias, origin, TypeFlagsNone)
}

func (c *Checker) getUnionTypeFromSortedListWithIncludes(types []*Type, precomputedObjectFlags ObjectFlags, alias *TypeAlias, origin *Type, memberIncludes TypeFlags) *Type {
	if len(types) == 0 {""")
    files["checker/checker.go"].sub("""		t.AsUnionType().origin = origin
		t.alias = alias""", """		t.AsUnionType().origin = origin
		t.AsUnionType().memberIncludes = memberIncludes
		t.alias = alias""")
    files["checker/checker.go"].sub("""	typeSet, includes := c.addTypesToUnion(types, set.values[:0])
	set.values = typeSet""", """	typeSet, includes := c.addTypesToUnion(types, set.values[:0])
	set.values = typeSet
	preRedLen := len(typeSet)""")
    files["checker/checker.go"].sub("""	set := c.getTemporaryTypeSet()
	defer c.releaseTemporaryTypeSet(set)
	typeSet, includes := c.addTypesToUnion(types, set.values[:0])""", """	set := c.getTemporaryTypeSet()
	res := c.getUnionTypeWithSet(set, types, unionReduction, alias, origin)
	c.releaseTemporaryTypeSet(set)
	return res
}

func (c *Checker) newUnionType2(objectFlags ObjectFlags, a, b *Type) *Type {
	data := c.unionTypeArena.New()
	s := c.typeListArena.NewSlice(2)
	s[0] = a
	s[1] = b
	data.types = s
	return c.newType(TypeFlagsUnion, objectFlags, data.AsType(), typeKindUnion)
}

func (c *Checker) getUnionTypeWithSet(set *temporaryTypeSet, types []*Type, unionReduction UnionReduction, alias *TypeAlias, origin *Type) *Type {
	typeSet, includes := c.addTypesToUnion(types, set.values[:0])""")
    files["checker/checker.go"].body("getIntersectionKey", """	if alias == nil && flags&IntersectionFlagsNoConstraintReduction == 0 {
		switch len(types) {
		case 2:
			return typeListKey2(types[0], types[1])
		case 3:
			return typeListKey3(types[0], types[1], types[2])
		case 4:
			return typeListKey4(types[0], types[1], types[2], types[3])
		}
	}
	b := newKey()
	b.writeTypes(types)
	if flags&IntersectionFlagsNoConstraintReduction == 0 {
		b.writeAlias(alias)
	} else {
		b.writeByte('*')
	}
	return b.hash()""")
    files["checker/checker.go"].body("getIndexedAccessKey", """	if alias == nil {
		k := typeListKey2(objectType, indexType)
		k.Lo ^= uint64(accessFlags) * 0x94d049bb133111eb
		k.Hi ^= uint64(accessFlags)*0x7f4a7c15 ^ 0x77777777
		return k
	}
	b := newKey()
	b.writeType(objectType)
	b.writeType(indexType)
	b.writeUint32(uint32(accessFlags))
	b.writeAlias(alias)
	return b.hash()""")
    files["checker/checker.go"].body("getConditionalTypeKey", """	if alias == nil {
		n := len(typeArguments)
		if n >= 1 && n <= 4 {
			var k CacheHashKey
			switch n {
			case 1:
				k = typeListKey1(typeArguments[0])
			case 2:
				k = typeListKey2(typeArguments[0], typeArguments[1])
			case 3:
				k = typeListKey3(typeArguments[0], typeArguments[1], typeArguments[2])
			default:
				k = typeListKey4(typeArguments[0], typeArguments[1], typeArguments[2], typeArguments[3])
			}
			if forConstraint {
				k.Lo ^= 0x94d049bb133111eb
				k.Hi ^= 0x55555555
			}
			return k
		}
	}
	b := newKey()
	b.writeTypes(typeArguments)
	b.writeAlias(alias)
	if forConstraint {
		b.writeByte('!')
	}
	return b.hash()""")
    files["checker/checker.go"].text += """
func (c *Checker) createTypeReferenceMiss(target *Type, intf *InterfaceType, id CacheHashKey, typeArguments []*Type, objectFlags ObjectFlags) *Type {
	t := c.newObjectType(ObjectFlagsReference|objectFlags|c.getPropagatingFlagsOfTypes(typeArguments, TypeFlagsNone), target.symbol)
	d := t.AsTypeReference()
	d.target = target
	d.resolvedTypeArguments = typeArguments
	return c.addInstantiation(words.Of(intf), id, t)
}

func typeListKey1Parts(a0 *Type) (uint64, uint64) {
	lo := (uint64(a0.id) | 1<<32) * 0x9e3779b97f4a7c15
	lo = (lo ^ lo>>32) * 0xbf58476d1ce4e5b9
	return uint64(a0.id) ^ 0x11111111, lo
}

func typeListKey2Parts(a0, a1 *Type) (uint64, uint64) {
	lo := (uint64(a0.id)<<32 | uint64(a1.id)) * 0x9e3779b97f4a7c15
	lo = (lo ^ lo>>32) * 0xbf58476d1ce4e5b9
	return uint64(a0.id) ^ uint64(a1.id)*0x85ebca6b ^ 0x22222222, lo
}

func typeListKey3Parts(a0, a1, a2 *Type) (uint64, uint64) {
	lo := ((uint64(a0.id)<<32 | uint64(a1.id)) * 0x9e3779b97f4a7c15) ^ (uint64(a2.id) * 0xff51afd7ed558ccd)
	lo = (lo ^ lo>>32) * 0xbf58476d1ce4e5b9
	return uint64(a0.id) ^ uint64(a1.id)*0x85ebca6b ^ uint64(a2.id)*0xc2b2ae35 ^ 0x33333333, lo
}

func typeListKey4Parts(a0, a1, a2, a3 *Type) (uint64, uint64) {
	lo := ((uint64(a0.id)<<32 | uint64(a1.id)) * 0x9e3779b97f4a7c15) ^ ((uint64(a2.id)<<32 | uint64(a3.id)) * 0xff51afd7ed558ccd)
	lo = (lo ^ lo>>32) * 0xbf58476d1ce4e5b9
	return uint64(a0.id) ^ uint64(a1.id)*0x85ebca6b ^ uint64(a2.id)*0xc2b2ae35 ^ uint64(a3.id)*0x27d4eb2f ^ 0x44444444, lo
}

func typeListKey1(a0 *Type) CacheHashKey {
	hi, lo := typeListKey1Parts(a0)
	return CacheHashKey{Hi: hi, Lo: lo}
}

func typeListKey2(a0, a1 *Type) CacheHashKey {
	hi, lo := typeListKey2Parts(a0, a1)
	return CacheHashKey{Hi: hi, Lo: lo}
}

func typeListKey3(a0, a1, a2 *Type) CacheHashKey {
	hi, lo := typeListKey3Parts(a0, a1, a2)
	return CacheHashKey{Hi: hi, Lo: lo}
}

func typeListKey4(a0, a1, a2, a3 *Type) CacheHashKey {
	hi, lo := typeListKey4Parts(a0, a1, a2, a3)
	return CacheHashKey{Hi: hi, Lo: lo}
}

func (c *Checker) createTypeReferenceWithKey(target *Type, intf *InterfaceType, id CacheHashKey, typeArguments []*Type) *Type {
	t := c.newObjectType(ObjectFlagsReference|c.getPropagatingFlagsOfTypes(typeArguments, TypeFlagsNone), target.symbol)
	d := t.AsTypeReference()
	d.target = target
	d.resolvedTypeArguments = typeArguments
	return c.addInstantiation(words.Of(intf), id, t)
}
"""
    # Wave 1 memory & allocator optimizations:
    # 1. Replace c.partialTypes map with c.partialStack slice + pooled TypeReference scratch buffers.
    cgo = files["checker/checker.go"]
    cgo.sub("	partialTypes                                map[*Type]*StructuredType // what this process has begun, also below: common.go\n",
            "	partialStack                                []partialTypeEntry        // what this process has begun, also below: common.go\n"
            "	freePartials                                []*TypeReference\n"
            "	freeStringSets                              []map[string]struct{}\n"
            "	freeUnionTypeSets                           []map[*Type]struct{}\n"
            "	freeSymbolSets                              []map[*ast.Symbol]struct{}\n")
    cgo.sub("""	if t.done != 2 {
		partial := c.partialTypes[t]
		if partial != nil && partial.done != 0 {
			return partial
		}
		if early := c.earlyTypes[t]; early != nil {
			return early
		}
		nested := partial != nil
		if !nested {
			partial = c.newPartial(t)
		}
		if c.partialTypes == nil {
			c.partialTypes = make(map[*Type]*StructuredType)
		}
		c.partialTypes[t] = partial""", """	if t.done != 2 {
		partial := c.findPartialType(t)
		if partial != nil && partial.done != 0 {
			return partial
		}
		if len(c.earlyTypes) != 0 {
			if early := c.earlyTypes[t]; early != nil {
				return early
			}
		}
		nested := partial != nil
		var ref *TypeReference
		if !nested {
			ref = c.newPartialRef(t)
			partial = ref.AsStructuredType()
			c.partialStack = append(c.partialStack, partialTypeEntry{t: t, partial: partial, ref: ref})
		}""")
    cgo.sub("""		delete(c.partialTypes, t)
		if c.partialBases[t] != nil {
			// It has to be resolved again once its base types are known.
			if c.earlyTypes == nil {
				c.earlyTypes = make(map[*Type]*StructuredType)
			}
			c.earlyTypes[t] = partial
			return partial
		}
		c.publishMembers(t, partial)""", """		c.deletePartialType(t)
		if len(c.partialBases) != 0 && c.partialBases[t] != nil {
			// It has to be resolved again once its base types are known.
			if c.earlyTypes == nil {
				c.earlyTypes = make(map[*Type]*StructuredType)
			}
			c.earlyTypes[t] = partial
			return partial
		}
		c.publishMembers(t, partial)
		c.putPartialRef(ref)""")
    cgo.sub("	c.partialTypes[t].AsType().AsTypeReference().lazy = lazyState\n",
            "	c.findPartialType(t).AsType().AsTypeReference().lazy = lazyState\n")
    cgo.sub("	into := c.partialTypes[r.t]\n", "	into := c.findPartialType(r.t)\n")
    cgo.sub("		delete(c.earlyTypes, t)\n		if unfinished := c.partialTypes[t]; unfinished != nil {\n",
            "		if len(c.earlyTypes) != 0 {\n			delete(c.earlyTypes, t)\n		}\n		if unfinished := c.findPartialType(t); unfinished != nil {\n")
    cgo.sub("	into := c.partialTypes[t]\n", "	into := c.findPartialType(t)\n")
    cgo.sub("	if p := c.partialTypes[t]; p != nil {\n", "	if p := c.findPartialType(t); p != nil {\n")

    # 2. getTypeWithThisArgument: zero-shadow-stack 0..3-arg fast path using typeListKey1..4Parts + cold slow tails.
    cgo.body("Checker.getTypeWithThisArgument", """	if t.objectFlags&ObjectFlagsReference == 0 {
		if t.flags&TypeFlagsIntersection == 0 && !needApparentType {
			return t
		}
		return c.getTypeWithThisArgumentOtherSlow(t, thisArgument, needApparentType)
	}
	target := t.Target()
	typeArguments := c.getTypeArguments(t)
	intf := target.AsInterfaceType()
	n := len(typeArguments)
	if len(intf.TypeParameters()) != n {
		return t
	}
	if thisArgument == nil {
		thisArgument = intf.thisType
	}
	if n <= 3 {
		var keyHi, keyLo uint64
		switch n {
		case 0:
			keyHi, keyLo = typeListKey1Parts(thisArgument)
		case 1:
			keyHi, keyLo = typeListKey2Parts(typeArguments[0], thisArgument)
		case 2:
			keyHi, keyLo = typeListKey3Parts(typeArguments[0], typeArguments[1], thisArgument)
		default:
			keyHi, keyLo = typeListKey4Parts(typeArguments[0], typeArguments[1], typeArguments[2], thisArgument)
		}
		if res := c.getInstantiationParts(words.Of(intf), keyHi, keyLo); res != nil {
			return res
		}
		return c.getTypeWithThisArgumentMissSlow(target, intf, typeArguments, thisArgument, keyHi, keyLo)
	}
	return c.getTypeWithThisArgumentManySlow(target, intf, typeArguments, thisArgument)""")
    cgo.text += """
func (c *Checker) getTypeWithThisArgumentMissSlow(target *Type, intf *InterfaceType, typeArguments []*Type, thisArgument *Type, keyHi, keyLo uint64) *Type {
	args := make([]*Type, len(typeArguments)+1)
	copy(args, typeArguments)
	args[len(typeArguments)] = thisArgument
	return c.createTypeReferenceWithKey(target, intf, CacheHashKey{Hi: keyHi, Lo: keyLo}, args)
}

func (c *Checker) getTypeWithThisArgumentManySlow(target *Type, intf *InterfaceType, typeArguments []*Type, thisArgument *Type) *Type {
	b := newKey()
	b.writeInt(len(typeArguments) + 1)
	for _, a := range typeArguments {
		b.writeType(a)
	}
	b.writeType(thisArgument)
	id := b.hash()
	if res := c.getInstantiation(words.Of(intf), id); res != nil {
		return res
	}
	args := make([]*Type, len(typeArguments)+1)
	copy(args, typeArguments)
	args[len(typeArguments)] = thisArgument
	return c.createTypeReferenceWithKey(target, intf, id, args)
}

func (c *Checker) getTypeWithThisArgumentOtherSlow(t *Type, thisArgument *Type, needApparentType bool) *Type {
	if t.flags&TypeFlagsIntersection != 0 {
		types := t.Types()
		newTypes := core.SameMap(types, func(t *Type) *Type { return c.getTypeWithThisArgument(t, thisArgument, needApparentType) })
		if core.Same(newTypes, types) {
			return t
		}
		return c.getIntersectionType(newTypes)
	}
	if needApparentType {
		return c.getApparentType(t)
	}
	return t
}
"""
    # resolveObjectTypeMembers: single-slice copy instead of double-alloc core.Concatenate.
    cgo.sub("		if len(typeArguments) == len(typeParameters)-1 {\n			typeArguments = core.Concatenate(typeArguments, []*Type{t})\n		}\n",
            """		if len(typeArguments) == len(typeParameters)-1 {
			args := make([]*Type, len(typeArguments)+1)
			copy(args, typeArguments)
			args[len(typeArguments)] = t
			typeArguments = args
		}
""")

    # 3. getUnionTypeWorker: zero-alloc sorted merge for single named union, pooled scratch set for >1.
    cgo.sub("""	if origin == nil && includes&TypeFlagsUnion != 0 {
		namedUnions := c.addNamedUnions(nil, types)
		// CompareTypes only returns 0 for identical types, so membership is a pointer lookup.
		var namedTypes collections.Set[*Type]
		for _, u := range namedUnions {
			for _, t := range u.Types() {
				namedTypes.Add(t)
			}
		}
		var reducedTypes []*Type
		for _, t := range typeSet {
			if !namedTypes.Has(t) {
				reducedTypes = append(reducedTypes, t)
			}
		}
		if alias == nil && len(namedUnions) == 1 && len(reducedTypes) == 0 {
			return namedUnions[0]
		}
		// We create a denormalized origin type only when the union was created from one or more named unions
		// (unions with alias symbols or origins) and when there is no overlap between those named unions.
		namedTypesCount := 0
		for _, u := range namedUnions {
			namedTypesCount += len(u.Types())
		}
		if namedTypesCount+len(reducedTypes) == len(typeSet) {
			for _, t := range namedUnions {
				reducedTypes, _ = insertType(reducedTypes, t)
			}
			origin = c.newUnionType(ObjectFlagsNone, reducedTypes)
		}
	}""", """	if origin == nil && includes&TypeFlagsUnion != 0 {
		namedUnions := c.addNamedUnions(nil, types)
		if len(namedUnions) == 1 {
			u := namedUnions[0]
			uTypes := u.Types()
			if alias == nil && len(uTypes) == len(typeSet) && slices.Equal(uTypes, typeSet) {
				return u
			}
			var reducedTypes []*Type
			j := 0
			for _, t := range typeSet {
				for j < len(uTypes) && uTypes[j] != t && isTypeAfter(t, uTypes[j]) {
					j++
				}
				if j < len(uTypes) && uTypes[j] == t {
					j++
				} else {
					reducedTypes = append(reducedTypes, t)
				}
			}
			if alias == nil && len(reducedTypes) == 0 {
				return u
			}
			if len(uTypes)+len(reducedTypes) == len(typeSet) {
				reducedTypes, _ = insertType(reducedTypes, u)
				origin = c.newUnionType(ObjectFlagsNone, reducedTypes)
			}
		} else if len(namedUnions) > 1 {
			namedTypes := c.getScratchUnionTypeSet()
			namedTypesCount := 0
			for _, u := range namedUnions {
				uTypes := u.Types()
				namedTypesCount += len(uTypes)
				for _, t := range uTypes {
					namedTypes[t] = struct{}{}
				}
			}
			var reducedTypes []*Type
			for _, t := range typeSet {
				if _, ok := namedTypes[t]; !ok {
					reducedTypes = append(reducedTypes, t)
				}
			}
			c.putScratchUnionTypeSet(namedTypes)
			if namedTypesCount+len(reducedTypes) == len(typeSet) {
				for _, t := range namedUnions {
					reducedTypes, _ = insertType(reducedTypes, t)
				}
				origin = c.newUnionType(ObjectFlagsNone, reducedTypes)
			}
		}
	}""")

    # 4. getPropertiesOfUnionOrIntersectionType: skip checked set for single type (all unions), pool for intersections.
    cgo.sub("""		var checked collections.Set[string]
		props := []*ast.Symbol{}
		types := d.types
		if t.flags&TypeFlagsUnion != 0 {
			// Find the constituent type of the union with the fewest properties and no index signature. This type will be used
			// as the representative for checking properties of the union, as all properties must be present in all constituent types.
			var smallestType *Type
			var smallestPropertyCount int
			for _, current := range d.types {
				if len(c.getIndexInfosOfType(current)) == 0 {
					if count := c.getPropertyCountOfType(current); smallestType == nil || count < smallestPropertyCount {
						smallestType = current
						smallestPropertyCount = count
						if count == 0 {
							break
						}
					}
				}
			}
			if smallestType != nil {
				types = []*Type{smallestType}
			}
		}
		for _, current := range types {
			for _, prop := range c.getPropertiesOfType(current) {
				if !checked.Has(prop.Name()) {
					checked.Add(prop.Name())
					combinedProp := c.getPropertyOfUnionOrIntersectionType(t, prop.Name(), t.flags&TypeFlagsIntersection != 0 /*skipObjectFunctionPropertyAugment*/)
					if combinedProp != nil {
						props = append(props, combinedProp)
					}
				}
			}
		}""", """		props := []*ast.Symbol{}
		types := d.types
		isIntersection := t.flags&TypeFlagsIntersection != 0
		if t.flags&TypeFlagsUnion != 0 {
			var smallestType *Type
			var smallestPropertyCount int
			for _, current := range d.types {
				if len(c.getIndexInfosOfType(current)) == 0 {
					if count := c.getPropertyCountOfType(current); smallestType == nil || count < smallestPropertyCount {
						smallestType = current
						smallestPropertyCount = count
						if count == 0 {
							break
						}
					}
				}
			}
			if smallestType != nil {
				for _, prop := range c.getPropertiesOfType(smallestType) {
					if combinedProp := c.getPropertyOfUnionOrIntersectionTypeHashed(t, prop.Name(), prop.Hash(), false); combinedProp != nil {
						props = append(props, combinedProp)
					}
				}
				types = nil
			}
		}
		if len(types) == 1 {
			for _, prop := range c.getPropertiesOfType(types[0]) {
				if combinedProp := c.getPropertyOfUnionOrIntersectionTypeHashed(t, prop.Name(), prop.Hash(), isIntersection); combinedProp != nil {
					props = append(props, combinedProp)
				}
			}
		} else if len(types) > 1 {
			checked := c.getScratchStringSet()
			for _, current := range types {
				for _, prop := range c.getPropertiesOfType(current) {
					name := prop.Name()
					if _, ok := checked[name]; !ok {
						checked[name] = struct{}{}
						if combinedProp := c.getPropertyOfUnionOrIntersectionTypeHashed(t, name, prop.Hash(), isIntersection); combinedProp != nil {
							props = append(props, combinedProp)
						}
					}
				}
			}
			c.putScratchStringSet(checked)
		}""")

    # 5. Grammar checks: stack-allocated [8] scan for object literals and JSX elements (zero map alloc for small nodes).
    gr = files["checker/grammarchecks.go"]
    gr.sub("""	seen := make(map[string]DeclarationMeaning)

	var properties []*ast.Node
	if node.Properties != nil {
		properties = node.Properties.Nodes
	}""", """	if node.Properties == nil || len(node.Properties.Nodes) == 0 {
		return false
	}
	properties := node.Properties.Nodes
	var seen map[string]DeclarationMeaning
	var smallNames [8]string
	var smallKinds [8]DeclarationMeaning
	smallCount := 0""")
    gr.sub("""			existingKind := seen[effectiveName]
			if existingKind == 0 {
				seen[effectiveName] = currentKind
			} else {
				if (currentKind&DeclarationMeaningMethod != 0) && (existingKind&DeclarationMeaningMethod != 0) {
					c.grammarErrorOnNode(name, diagnostics.Duplicate_identifier_0, scanner.GetTextOfNode(name))
				} else if (currentKind&DeclarationMeaningPropertyAssignment != 0) && (existingKind&DeclarationMeaningPropertyAssignment != 0) {
					c.grammarErrorOnNode(name, diagnostics.An_object_literal_cannot_have_multiple_properties_with_the_same_name, scanner.GetTextOfNode(name))
				} else if (currentKind&DeclarationMeaningGetOrSetAccessor != 0) && (existingKind&DeclarationMeaningGetOrSetAccessor != 0) {
					if existingKind != DeclarationMeaningGetOrSetAccessor && currentKind != existingKind {
						seen[effectiveName] = currentKind | existingKind
					} else {
						return c.grammarErrorOnNode(name, diagnostics.An_object_literal_cannot_have_multiple_get_Slashset_accessors_with_the_same_name)
					}
				} else {
					return c.grammarErrorOnNode(name, diagnostics.An_object_literal_cannot_have_property_and_accessor_with_the_same_name)
				}
			}""", """			var existingKind DeclarationMeaning
			smallIdx := -1
			if seen != nil {
				existingKind = seen[effectiveName]
			} else {
				for i := range smallCount {
					if smallNames[i] == effectiveName {
						existingKind = smallKinds[i]
						smallIdx = i
						break
					}
				}
			}
			if existingKind == 0 {
				if seen != nil {
					seen[effectiveName] = currentKind
				} else if smallCount < len(smallNames) {
					smallNames[smallCount] = effectiveName
					smallKinds[smallCount] = currentKind
					smallCount++
				} else {
					seen = make(map[string]DeclarationMeaning, len(properties))
					for i := range smallCount {
						seen[smallNames[i]] = smallKinds[i]
					}
					seen[effectiveName] = currentKind
				}
			} else {
				if (currentKind&DeclarationMeaningMethod != 0) && (existingKind&DeclarationMeaningMethod != 0) {
					c.grammarErrorOnNode(name, diagnostics.Duplicate_identifier_0, scanner.GetTextOfNode(name))
				} else if (currentKind&DeclarationMeaningPropertyAssignment != 0) && (existingKind&DeclarationMeaningPropertyAssignment != 0) {
					c.grammarErrorOnNode(name, diagnostics.An_object_literal_cannot_have_multiple_properties_with_the_same_name, scanner.GetTextOfNode(name))
				} else if (currentKind&DeclarationMeaningGetOrSetAccessor != 0) && (existingKind&DeclarationMeaningGetOrSetAccessor != 0) {
					if existingKind != DeclarationMeaningGetOrSetAccessor && currentKind != existingKind {
						if seen != nil {
							seen[effectiveName] = currentKind | existingKind
						} else {
							smallKinds[smallIdx] = currentKind | existingKind
						}
					} else {
						return c.grammarErrorOnNode(name, diagnostics.An_object_literal_cannot_have_multiple_get_Slashset_accessors_with_the_same_name)
					}
				} else {
					return c.grammarErrorOnNode(name, diagnostics.An_object_literal_cannot_have_property_and_accessor_with_the_same_name)
				}
			}""")
    gr.sub("""	var seen collections.Set[string]
	for _, attrNode := range node.Attributes().Properties() {
		if attrNode.Kind == ast.KindJsxSpreadAttribute {
			continue
		}
		attr := attrNode.AsJsxAttribute()
		name := attr.Name()
		initializer := attr.Initializer
		textOfName := name.Text()
		if !seen.Has(textOfName) {
			seen.Add(textOfName)
		} else {
			return c.grammarErrorOnNode(name, diagnostics.JSX_elements_cannot_have_multiple_attributes_with_the_same_name)
		}""", """	var seen collections.Set[string]
	var smallNames [8]string
	smallCount := 0
	for _, attrNode := range node.Attributes().Properties() {
		if attrNode.Kind == ast.KindJsxSpreadAttribute {
			continue
		}
		attr := attrNode.AsJsxAttribute()
		name := attr.Name()
		initializer := attr.Initializer
		textOfName := name.Text()
		dup := false
		if seen.Len() != 0 {
			if seen.Has(textOfName) {
				dup = true
			} else {
				seen.Add(textOfName)
			}
		} else {
			for i := range smallCount {
				if smallNames[i] == textOfName {
					dup = true
					break
				}
			}
			if !dup {
				if smallCount < len(smallNames) {
					smallNames[smallCount] = textOfName
					smallCount++
				} else {
					for i := range smallCount {
						seen.Add(smallNames[i])
					}
					seen.Add(textOfName)
				}
			}
		}
		if dup {
			return c.grammarErrorOnNode(name, diagnostics.JSX_elements_cannot_have_multiple_attributes_with_the_same_name)
		}""")

    # 6. InferenceContext: single-allocation small contexts (1..3 type params) and flat []InferenceInfo (no core.Map).
    inf = files["checker/inference.go"]
    inf.body("Checker.newInferenceContext", """	if compareTypes == nil {
		compareTypes = c.compareTypesAssignable
	}
	nParams := len(typeParameters)
	var n *InferenceContext
	switch nParams {
	case 1:
		s := &inferenceContext1{}
		info := &s.info[0]
		info.typeParameter = typeParameters[0]
		info.priority = InferencePriorityMaxValue
		info.topLevel = true
		info.impliedArity = -1
		s.ptrs[0] = info
		n = &s.ctx
		n.inferences = s.ptrs[:]
	case 2:
		s := &inferenceContext2{}
		i0 := &s.info[0]
		i0.typeParameter = typeParameters[0]
		i0.priority = InferencePriorityMaxValue
		i0.topLevel = true
		i0.impliedArity = -1
		s.ptrs[0] = i0
		i1 := &s.info[1]
		i1.typeParameter = typeParameters[1]
		i1.priority = InferencePriorityMaxValue
		i1.topLevel = true
		i1.impliedArity = -1
		s.ptrs[1] = i1
		n = &s.ctx
		n.inferences = s.ptrs[:]
	case 3:
		s := &inferenceContext3{}
		for i := range 3 {
			info := &s.info[i]
			info.typeParameter = typeParameters[i]
			info.priority = InferencePriorityMaxValue
			info.topLevel = true
			info.impliedArity = -1
			s.ptrs[i] = info
		}
		n = &s.ctx
		n.inferences = s.ptrs[:]
	case 4:
		s := &inferenceContext4{}
		for i := range 4 {
			info := &s.info[i]
			info.typeParameter = typeParameters[i]
			info.priority = InferencePriorityMaxValue
			info.topLevel = true
			info.impliedArity = -1
			s.ptrs[i] = info
		}
		n = &s.ctx
		n.inferences = s.ptrs[:]
	default:
		var ptrs []*InferenceInfo
		if nParams > 0 {
			buf := make([]InferenceInfo, nParams)
			ptrs = make([]*InferenceInfo, nParams)
			for i, tp := range typeParameters {
				info := &buf[i]
				info.typeParameter = tp
				info.priority = InferencePriorityMaxValue
				info.topLevel = true
				info.impliedArity = -1
				ptrs[i] = info
			}
		}
		n = &InferenceContext{inferences: ptrs}
	}
	n.signature = signature
	n.flags = flags
	n.compareTypes = compareTypes
	n.mapper = c.initInferenceTypeMapper(&n.mapperStorage[0], n, true /*fixing*/)
	n.nonFixingMapper = c.initInferenceTypeMapper(&n.mapperStorage[1], n, false /*fixing*/)
	return n""")
    inf.body("Checker.cloneInferenceContext", """	if n == nil {
		return nil
	}
	return c.cloneInferenceInfos(n.inferences, n.signature, n.flags|extraFlags, n.compareTypes)""")
    inf.body("Checker.cloneInferredPartOfContext", """	count := 0
	for _, info := range n.inferences {
		if hasInferenceCandidates(info) {
			count++
		}
	}
	if count == 0 {
		return nil
	}
	if count == len(n.inferences) {
		return c.cloneInferenceInfos(n.inferences, n.signature, n.flags, n.compareTypes)
	}
	buf := make([]InferenceInfo, count)
	ptrs := make([]*InferenceInfo, count)
	j := 0
	for _, info := range n.inferences {
		if hasInferenceCandidates(info) {
			buf[j] = InferenceInfo{
				typeParameter:    info.typeParameter,
				candidates:       slices.Clone(info.candidates),
				contraCandidates: slices.Clone(info.contraCandidates),
				inferredType:     info.inferredType,
				priority:         info.priority,
				topLevel:         info.topLevel,
				isFixed:          info.isFixed,
				impliedArity:     info.impliedArity,
			}
			ptrs[j] = &buf[j]
			j++
		}
	}
	return c.newInferenceContextWorker(ptrs, n.signature, n.flags, n.compareTypes)""")
    inf.text += """
type inferenceContext1 struct {
	ctx  InferenceContext
	info [1]InferenceInfo
	ptrs [1]*InferenceInfo
}

type inferenceContext2 struct {
	ctx  InferenceContext
	info [2]InferenceInfo
	ptrs [2]*InferenceInfo
}

type inferenceContext3 struct {
	ctx  InferenceContext
	info [3]InferenceInfo
	ptrs [3]*InferenceInfo
}

type inferenceContext4 struct {
	ctx  InferenceContext
	info [4]InferenceInfo
	ptrs [4]*InferenceInfo
}

func (c *Checker) cloneInferenceInfos(src []*InferenceInfo, signature *Signature, flags InferenceFlags, compareTypes TypeComparer) *InferenceContext {
	nParams := len(src)
	var n *InferenceContext
	switch nParams {
	case 1:
		s := &inferenceContext1{}
		info := src[0]
		s.info[0] = InferenceInfo{
			typeParameter:    info.typeParameter,
			candidates:       slices.Clone(info.candidates),
			contraCandidates: slices.Clone(info.contraCandidates),
			inferredType:     info.inferredType,
			priority:         info.priority,
			topLevel:         info.topLevel,
			isFixed:          info.isFixed,
			impliedArity:     info.impliedArity,
		}
		s.ptrs[0] = &s.info[0]
		n = &s.ctx
		n.inferences = s.ptrs[:]
	case 2:
		s := &inferenceContext2{}
		for i := range 2 {
			info := src[i]
			s.info[i] = InferenceInfo{
				typeParameter:    info.typeParameter,
				candidates:       slices.Clone(info.candidates),
				contraCandidates: slices.Clone(info.contraCandidates),
				inferredType:     info.inferredType,
				priority:         info.priority,
				topLevel:         info.topLevel,
				isFixed:          info.isFixed,
				impliedArity:     info.impliedArity,
			}
			s.ptrs[i] = &s.info[i]
		}
		n = &s.ctx
		n.inferences = s.ptrs[:]
	case 3:
		s := &inferenceContext3{}
		for i := range 3 {
			info := src[i]
			s.info[i] = InferenceInfo{
				typeParameter:    info.typeParameter,
				candidates:       slices.Clone(info.candidates),
				contraCandidates: slices.Clone(info.contraCandidates),
				inferredType:     info.inferredType,
				priority:         info.priority,
				topLevel:         info.topLevel,
				isFixed:          info.isFixed,
				impliedArity:     info.impliedArity,
			}
			s.ptrs[i] = &s.info[i]
		}
		n = &s.ctx
		n.inferences = s.ptrs[:]
	default:
		var ptrs []*InferenceInfo
		if nParams > 0 {
			buf := make([]InferenceInfo, nParams)
			ptrs = make([]*InferenceInfo, nParams)
			for i, info := range src {
				buf[i] = InferenceInfo{
					typeParameter:    info.typeParameter,
					candidates:       slices.Clone(info.candidates),
					contraCandidates: slices.Clone(info.contraCandidates),
					inferredType:     info.inferredType,
					priority:         info.priority,
					topLevel:         info.topLevel,
					isFixed:          info.isFixed,
					impliedArity:     info.impliedArity,
				}
				ptrs[i] = &buf[i]
			}
		}
		n = &InferenceContext{inferences: ptrs}
	}
	n.signature = signature
	n.flags = flags
	n.compareTypes = compareTypes
	n.mapper = c.initInferenceTypeMapper(&n.mapperStorage[0], n, true /*fixing*/)
	n.nonFixingMapper = c.initInferenceTypeMapper(&n.mapperStorage[1], n, false /*fixing*/)
	return n
}
"""


def split_checker(files):
    # The most common answers of these are ready, so they are worth a small function of their own.
    split = files["checker/checker.go"]
    split.sub("	resolveName                                 func(location *ast.Node, name string, meaning ast.SymbolFlags, nameNotFoundMessage *diagnostics.Message, isUse bool, excludeGlobals bool) *ast.Symbol\n",
              "	nameResolver                                *binder.NameResolver\n")
    split.sub("	c.resolveName = c.createNameResolver().Resolve\n",
              "	c.nameResolver = c.createNameResolver()\n")
    for cname, src in files.items():
        if cname.startswith("checker/") and ".resolveName" in src.text:
            src.text = re.sub(r"\.resolveName\b", ".nameResolver.Resolve", src.text)
    split.sub("func (c *Checker) resolveStructuredTypeMembers(t *Type) *StructuredType {\n", """func (c *Checker) resolveStructuredTypeMembers(t *Type) *StructuredType {
	if t.done == 2 {
		return t.AsStructuredType()
	}
	return c.resolveMembersNow(t)
}

func (c *Checker) resolveMembersNow(t *Type) *StructuredType {
""")
    split.sub("func (c *Checker) isConstTypeVariable(t *Type, depth int) bool {\n	if depth >= 5 || t == nil {\n", """func (c *Checker) isConstTypeVariable(t *Type, depth int) bool {
	if t == nil || !c.couldContainTypeVariablesWorker(t) {
		return false
	}
	return c.isConstVariable(t, depth)
}

func (c *Checker) isConstVariable(t *Type, depth int) bool {
	if depth >= 5 {
""")
    split.sub("func (c *Checker) instantiateTypeWithAlias(t *Type, m *TypeMapper, alias *TypeAlias) *Type {\n", """func (c *Checker) instantiateTypeWithAlias(t *Type, m *TypeMapper, alias *TypeAlias) *Type {
	if t == nil || m == nil || (t.flags&TypeFlagsStructuredOrInstantiable == 0 && t.alias == nil) || t.flags&TypeFlagsObject != 0 && t.objectFlags&ObjectFlagsNoOuterTypeParameters != 0 {
		return t
	}
	if alias == nil && t.variables == variablesSeen|variablesKept {
		return t
	}
	if t.objectFlags&(ObjectFlagsCouldContainTypeVariablesComputed|ObjectFlagsCouldContainTypeVariables) == ObjectFlagsCouldContainTypeVariablesComputed && (t.alias == nil || len(t.alias.typeArguments) == 0) {
		return t
	}
	if c.instantiationDepth != 100 && c.instantiationCount < 5_000_000 {
		if t.flags&TypeFlagsTypeParameter != 0 && m.pure {
			c.TotalInstantiationCount++
			c.instantiationCount++
			tp := t.AsTypeParameter()
			if tp.isDistributed {
				t = tp.constraint
			}
			switch m.kind {
			case TypeMapperKindSimple:
				s := castTypeMapper[SimpleTypeMapper](m, TypeMapperKindSimple)
				if t == s.source {
					return s.target
				}
				return t
			case TypeMapperKindPair:
				p := castTypeMapper[PairTypeMapper](m, TypeMapperKindPair)
				if t == p.s0 {
					return p.t0
				}
				if t == p.s1 {
					return p.t1
				}
				return t
			case TypeMapperKindTriple:
				tr := castTypeMapper[TripleTypeMapper](m, TypeMapperKindTriple)
				if t == tr.s0 {
					return tr.t0
				}
				if t == tr.s1 {
					return tr.t1
				}
				if t == tr.s2 {
					return tr.t2
				}
				return t
			case TypeMapperKindQuad:
				q := castTypeMapper[QuadTypeMapper](m, TypeMapperKindQuad)
				if t == q.s0 {
					return q.t0
				}
				if t == q.s1 {
					return q.t1
				}
				if t == q.s2 {
					return q.t2
				}
				if t == q.s3 {
					return q.t3
				}
				return t
			case TypeMapperKindArray:
				a := castTypeMapper[ArrayTypeMapper](m, TypeMapperKindArray)
				for i, src := range a.sources {
					if t == src {
						if i < len(a.targets) {
							return a.targets[i]
						}
						return c.anyType
					}
				}
				return t
			}
			return getMappedType(t, m)
		}
		if alias == nil && t.variables&variablesKept != 0 && m.variables != 0 && t.variables&m.variables&variableBits == 0 {
			return t
		}
		if c.activeMapperCount == 0 && alias == nil && t.alias == nil && m.pure &&
			((t.flags&TypeFlagsObject != 0 && t.objectFlags&ObjectFlagsReference != 0) ||
				t.flags&(TypeFlagsUnion|TypeFlagsEnumLiteral) == TypeFlagsUnion) {
			return c.instantiateTypeFast(t, m)
		}
	}
	return c.instantiateTypeNow(t, m, alias)
}

func (c *Checker) mapSimpleTypeArg(arg *Type, m *TypeMapper) (*Type, uint32) {
	if arg == nil {
		return nil, 0
	}
	if arg.flags&TypeFlagsTypeParameter != 0 {
		tp := arg.AsTypeParameter()
		if tp.isDistributed {
			arg = tp.constraint
		}
		switch m.kind {
		case TypeMapperKindSimple:
			s := castTypeMapper[SimpleTypeMapper](m, TypeMapperKindSimple)
			if arg == s.source {
				return s.target, 2
			}
			return arg, 2
		case TypeMapperKindPair:
			p := castTypeMapper[PairTypeMapper](m, TypeMapperKindPair)
			if arg == p.s0 {
				return p.t0, 2
			}
			if arg == p.s1 {
				return p.t1, 2
			}
			return arg, 2
		case TypeMapperKindTriple:
			tr := castTypeMapper[TripleTypeMapper](m, TypeMapperKindTriple)
			if arg == tr.s0 {
				return tr.t0, 2
			}
			if arg == tr.s1 {
				return tr.t1, 2
			}
			if arg == tr.s2 {
				return tr.t2, 2
			}
			return arg, 2
		case TypeMapperKindQuad:
			q := castTypeMapper[QuadTypeMapper](m, TypeMapperKindQuad)
			if arg == q.s0 {
				return q.t0, 2
			}
			if arg == q.s1 {
				return q.t1, 2
			}
			if arg == q.s2 {
				return q.t2, 2
			}
			if arg == q.s3 {
				return q.t3, 2
			}
			return arg, 2
		case TypeMapperKindArray:
			a := castTypeMapper[ArrayTypeMapper](m, TypeMapperKindArray)
			for i, src := range a.sources {
				if arg == src {
					if i < len(a.targets) {
						return a.targets[i], 2
					}
					return c.anyType, 2
				}
			}
			return arg, 2
		}
		return getMappedType(arg, m), 2
	}
	if (arg.flags&TypeFlagsStructuredOrInstantiable == 0 && arg.alias == nil) ||
		arg.variables == variablesSeen|variablesKept ||
		(arg.flags&TypeFlagsObject != 0 && arg.objectFlags&ObjectFlagsNoOuterTypeParameters != 0) ||
		(arg.objectFlags&(ObjectFlagsCouldContainTypeVariablesComputed|ObjectFlagsCouldContainTypeVariables) == ObjectFlagsCouldContainTypeVariablesComputed && (arg.alias == nil || len(arg.alias.typeArguments) == 0)) ||
		(arg.variables&variablesKept != 0 && m.variables != 0 && arg.variables&m.variables&variableBits == 0) {
		return arg, 1
	}
	return nil, 0
}

func (c *Checker) instantiateTypeFast(t *Type, m *TypeMapper) *Type {
	if t.flags&TypeFlagsObject != 0 {
		ref := t.AsTypeReference()
		if ref.node == nil {
			args := ref.resolvedTypeArguments
			n := len(args)
			if n >= 1 && n <= 4 {
				target := ref.target
				if target.objectFlags&ObjectFlagsTuple == 0 {
					a0, k0 := c.mapSimpleTypeArg(args[0], m)
					if k0 != 0 {
						if n == 1 {
							if k0 == 2 {
								c.TotalInstantiationCount += 2
								c.instantiationCount += 2
							}
							if a0 == args[0] {
								return t
							}
							keyHi, keyLo := typeListKey1Parts(a0)
							intf := target.AsInterfaceType()
							if res := c.getInstantiationParts(words.Of(intf), keyHi, keyLo); res != nil {
								return res
							}
							return c.createTypeReferenceWithKey(target, intf, CacheHashKey{Hi: keyHi, Lo: keyLo}, []*Type{a0})
						}
						a1, k1 := c.mapSimpleTypeArg(args[1], m)
						if k1 != 0 {
							if n == 2 {
								if (k0|k1)&2 != 0 {
									nInst := 1 + (k0 >> 1) + (k1 >> 1)
									c.TotalInstantiationCount += nInst
									c.instantiationCount += nInst
								}
								if a0 == args[0] && a1 == args[1] {
									return t
								}
								keyHi, keyLo := typeListKey2Parts(a0, a1)
								intf := target.AsInterfaceType()
								if res := c.getInstantiationParts(words.Of(intf), keyHi, keyLo); res != nil {
									return res
								}
								return c.createTypeReferenceWithKey(target, intf, CacheHashKey{Hi: keyHi, Lo: keyLo}, []*Type{a0, a1})
							}
							a2, k2 := c.mapSimpleTypeArg(args[2], m)
							if k2 != 0 {
								if n == 3 {
									if (k0|k1|k2)&2 != 0 {
										nInst := 1 + (k0 >> 1) + (k1 >> 1) + (k2 >> 1)
										c.TotalInstantiationCount += nInst
										c.instantiationCount += nInst
									}
									if a0 == args[0] && a1 == args[1] && a2 == args[2] {
										return t
									}
									keyHi, keyLo := typeListKey3Parts(a0, a1, a2)
									intf := target.AsInterfaceType()
									if res := c.getInstantiationParts(words.Of(intf), keyHi, keyLo); res != nil {
										return res
									}
									return c.createTypeReferenceWithKey(target, intf, CacheHashKey{Hi: keyHi, Lo: keyLo}, []*Type{a0, a1, a2})
								}
								a3, k3 := c.mapSimpleTypeArg(args[3], m)
								if k3 != 0 {
									if (k0|k1|k2|k3)&2 != 0 {
										nInst := 1 + (k0 >> 1) + (k1 >> 1) + (k2 >> 1) + (k3 >> 1)
										c.TotalInstantiationCount += nInst
										c.instantiationCount += nInst
									}
									if a0 == args[0] && a1 == args[1] && a2 == args[2] && a3 == args[3] {
										return t
									}
									keyHi, keyLo := typeListKey4Parts(a0, a1, a2, a3)
									intf := target.AsInterfaceType()
									if res := c.getInstantiationParts(words.Of(intf), keyHi, keyLo); res != nil {
										return res
									}
									return c.createTypeReferenceWithKey(target, intf, CacheHashKey{Hi: keyHi, Lo: keyLo}, []*Type{a0, a1, a2, a3})
								}
							}
						}
					}
				}
			}
		}
		return c.instantiateTypeNow(t, m, nil)
	}
	u := t.AsUnionType()
	if u.origin == nil && len(u.types) == 2 {
		a0, k0 := c.mapSimpleTypeArg(u.types[0], m)
		if k0 != 0 {
			a1, k1 := c.mapSimpleTypeArg(u.types[1], m)
			if k1 != 0 {
				if (k0|k1)&2 != 0 {
					nInst := 1 + (k0 >> 1) + (k1 >> 1)
					c.TotalInstantiationCount += nInst
					c.instantiationCount += nInst
				}
				if a0 == u.types[0] && a1 == u.types[1] {
					return t
				}
				return c.getUnionType2Ex(a0, a1, UnionReductionLiteral)
			}
		}
	}
	return c.instantiateTypeNow(t, m, nil)
}

func (c *Checker) instantiateTypeNow(t *Type, m *TypeMapper, alias *TypeAlias) *Type {
""")
    # Strip duplicate checks already guaranteed by instantiateTypeWithAlias before entering instantiateTypeNow.
    split.sub("""	if t != nil && t.flags&TypeFlagsObject != 0 && t.objectFlags&ObjectFlagsNoOuterTypeParameters != 0 {
		return t
	}
	// Check for type variables in the alias, so things like `type Brand<T> = number & {}` can potentially be copied with new alias type args, despite them being unreferenced.
	// This is the behavior most people using aliases expect, and prevents the cache from leaking type parameters outside their scope of validity.
	// tests/cases/compiler/declarationEmitArrowFunctionNoRenaming.ts contains an example of this, which previously only worked in strada via some input node reuse logic instead.
	if t == nil || m == nil || !(c.couldContainTypeVariablesWorker(t) || (t.alias != nil && len(t.alias.typeArguments) > 0 && c.someCouldContainTypeVariables(t.alias.typeArguments))) {
		return t
	}""", """	if t.flags&TypeFlagsTypeParameter == 0 {
		of := t.objectFlags
		if of&ObjectFlagsCouldContainTypeVariablesComputed == 0 {
			return c.instantiateTypeNowUncomputed(t, m, alias)
		}
		if of&ObjectFlagsCouldContainTypeVariables == 0 {
			return c.instantiateTypeNowAliasCheck(t, m, alias)
		}
	}""")
    split.text += """
func (c *Checker) instantiateTypeNowUncomputed(t *Type, m *TypeMapper, alias *TypeAlias) *Type {
	if !(c.couldContainTypeVariablesWorker(t) || (t.alias != nil && len(t.alias.typeArguments) > 0 && c.someCouldContainTypeVariables(t.alias.typeArguments))) {
		t.variables = variablesSeen | variablesKept
		return t
	}
	return c.instantiateTypeNowBody(t, m, alias)
}

func (c *Checker) instantiateTypeNowAliasCheck(t *Type, m *TypeMapper, alias *TypeAlias) *Type {
	if t.alias == nil || len(t.alias.typeArguments) == 0 || !c.someCouldContainTypeVariables(t.alias.typeArguments) {
		t.variables = variablesSeen | variablesKept
		return t
	}
	return c.instantiateTypeNowBody(t, m, alias)
}
"""
    split.sub("""	if c.instantiationDepth == 100 || c.instantiationCount >= 5_000_000 {""", """	return c.instantiateTypeNowBody(t, m, alias)
}

func (c *Checker) instantiateTypeNowBody(t *Type, m *TypeMapper, alias *TypeAlias) *Type {
	if c.instantiationDepth == 100 || c.instantiationCount >= 5_000_000 {""")
    split.sub("""	if index == -1 {
		// A newly pushed mapper has an empty cache, and the result is not cached below.
		c.pushActiveMapper(m)
	} else {
		key = getActiveMapperCacheKey(t, alias)
		if cachedType, ok := c.activeTypeMappersCaches[index].get(key); ok {
			return cachedType
		}
	}""", """	if index == -1 {
		// A newly pushed mapper has an empty cache, and the result is not cached below.
		c.pushActiveMapper(m)
	} else if alias == nil {
		if c.activeTypeIdCaches[index].count != 0 {
			if cachedType, ok := c.activeTypeIdCaches[index].get(t.id); ok {
				return cachedType
			}
		}
	} else {
		key = getActiveMapperCacheKey(t, alias)
		if c.activeTypeMappersCaches[index].count != 0 {
			if cachedType, ok := c.activeTypeMappersCaches[index].get(key); ok {
				return cachedType
			}
		}
	}""")
    split.sub("""	if index == -1 {
		c.popActiveMapper()
	} else {
		c.activeTypeMappersCaches[index].set(key, result)
	}""", """	if index == -1 {
		c.popActiveMapper()
	} else if alias == nil {
		c.activeTypeIdCaches[index].set(t.id, result)
	} else {
		c.activeTypeMappersCaches[index].set(key, result)
	}""")


def share_work(files):
    """Processes tell each other what they are working out: see checker/aside.go."""
    checker = files["checker/checker.go"]
    checker.sub("func (c *Checker) getTypeOfVariableOrParameterOrProperty(symbol *ast.Symbol) *Type {\n", """func (c *Checker) getTypeOfVariableOrParameterOrProperty(symbol *ast.Symbol) *Type {
	if symbol.Links != 0 {
		if links := words.At[ValueSymbolLinks](symbol.Links); links.owner == c && links.resolvedType != nil {
			return links.resolvedType
		}
	}
	return c.getTypeOfVariableOrParameterOrPropertySlow(symbol)
}

func (c *Checker) getTypeOfVariableOrParameterOrPropertySlow(symbol *ast.Symbol) *Type {
	links := c.linksOf(symbol)
	if links.resolvedType == nil {
		place := c.beginWork(words.Of(symbol))
		t := links.resolvedType
		if t == nil {
			t = c.getTypeOfVariableOrParameterOrPropertyNow(symbol)
		}
		c.endWork(place, words.Of(symbol))
		return t
	}
	return links.resolvedType
}

func (c *Checker) getTypeOfVariableOrParameterOrPropertyNow(symbol *ast.Symbol) *Type {
""")
    checker.sub("func (c *Checker) getDeclaredTypeOfTypeAlias(symbol *ast.Symbol) *Type {\n", """func (c *Checker) getDeclaredTypeOfTypeAlias(symbol *ast.Symbol) *Type {
	links := c.typeAliasLinksOf(symbol)
	if links.declaredType == nil {
		place := c.beginWork(words.Of(symbol))
		t := links.declaredType
		if t == nil {
			t = c.getDeclaredTypeOfTypeAliasNow(symbol)
		}
		c.endWork(place, words.Of(symbol))
		return t
	}
	return links.declaredType
}

func (c *Checker) getDeclaredTypeOfTypeAliasNow(symbol *ast.Symbol) *Type {
""")
    checker.sub("func (c *Checker) getReturnTypeOfSignature(sig *Signature) *Type {\n", """func (c *Checker) getReturnTypeOfSignature(sig *Signature) *Type {
	if sig.resolvedReturnType != nil {
		return sig.resolvedReturnType
	}
	return c.getReturnTypeOfSignatureSlow(sig)
}

func (c *Checker) getReturnTypeOfSignatureSlow(sig *Signature) *Type {
	place := c.beginWork(words.Of(sig))
	t := sig.resolvedReturnType
	if t == nil {
		t = c.getReturnTypeOfSignatureNow(sig)
	}
	c.endWork(place, words.Of(sig))
	return t
}

func (c *Checker) getReturnTypeOfSignatureNow(sig *Signature) *Type {
""")
    checker.sub("""func (c *Checker) getExportsOfModule(moduleSymbol *ast.Symbol) ast.SymbolTable {
	links := c.moduleLinksOf(moduleSymbol)
	if links.resolvedExports == nil {
		exports, typeOnlyExportStarMap := c.getExportsOfModuleWorker(moduleSymbol)
		links.typeOnlyExportStarMap = typeOnlyExportStarMap
		words.Publish(&links.resolvedExports, exports)
	}
	return links.resolvedExports
}""", """func (c *Checker) getExportsOfModule(moduleSymbol *ast.Symbol) ast.SymbolTable {
	links := c.moduleLinksOf(moduleSymbol)
	if links.resolvedExports == nil {
		place := c.beginWork(words.Of(moduleSymbol))
		if links.resolvedExports == nil {
			exports, typeOnlyExportStarMap := c.getExportsOfModuleWorker(moduleSymbol)
			links.typeOnlyExportStarMap = typeOnlyExportStarMap
			words.Publish(&links.resolvedExports, exports)
		}
		c.endWork(place, words.Of(moduleSymbol))
	}
	return links.resolvedExports
}""")
    checker.sub("	idBase, idRank, idStep ", """	CheckOther                                  func() bool // checks a file if one is left: see beginWork
	work                                        *workTable // of all processes
	asides                                      []*begun
	asideCount                                  int
	idBase, idRank, idStep """)


def visit_children(files):
    """The parser sets the parents of all children of each node, and the binder binds them, so both get their own copy of
    ForEachChild without a call through a variable for each child."""
    text = files["ast/ast.go"].text + files["ast/ast_generated.go"].text
    children = {}
    for name, body in re.findall(r"^func \(node \*(\w+)\) ForEachChild\(v Visitor\) bool \{\n(.*?)\n\}\n", text, re.M | re.S):
        body = re.sub(r"^\treturn |\s*\|\|\s*", "\n\t\t", body)
        for old, new in ("visitModifiers", "Modifiers"), ("visitNodeList", "List"), ("visitNodes", "All"), ("visit", "One"):
            body = re.sub(rf"\b{old}\(v, ([\w.()]+)\)", rf"@{new}(parent, \1@)", body)
        children[name] = body
    cases = re.search(r"^func \(n \*Node\) ForEachChild\(v Visitor\) bool \{\n(.*?)^\}\n", text, re.M | re.S)[1]

    def case(match):
        kinds, name = match.groups()
        if name == "JSDocParameterOrPropertyTag":
            return (f"\tcase {kinds}:\n\t\tnode := (*{name})(unsafe.Pointer(parent))\n"
                    "\t\t@One(parent, node.TagName@)\n"
                    "\t\tif node.IsNameFirst {\n\t\t\t@One(parent, node.name@)\n\t\t\t@One(parent, node.TypeExpression@)\n"
                    "\t\t} else {\n\t\t\t@One(parent, node.TypeExpression@)\n\t\t\t@One(parent, node.name@)\n\t\t}\n"
                    "\t\t@List(parent, node.Comment@)\n")
        body = children[name]
        if "(v" in body or "v)" in body:
            return ""  # left to ForEachChild
        return f"\tcase {kinds}:\n\t\tnode := (*{name})(unsafe.Pointer(parent)){body}\n"

    cases = re.sub(r"^\tcase ([\w, ]+):\n\t\t// SAFETY.*\n\t\treturn \(\*(\w+)\)\(unsafe\.Pointer\(n\)\)\.ForEachChild\(v\)\n", case, cases, flags=re.M)
    cases = cases.replace("switch n.Kind", "switch parent.Kind").rsplit("\tdefault:", 1)[0]

    def copy(name, comment, parameters, types, argument, action):
        visits = cases.replace("@)", argument + ")").replace("@", name)
        head = f"[{types}]" if types else ""
        if name == "Adopt":
            visits = re.sub(r"AdoptOne\(parent, ([\w.()]+)\)", r"if c := \1; c != nil { c.Parent = parent }", visits)
            visits = re.sub(r"AdoptList\(parent, ([\w.()]+)\)", r"if l := \1; l != nil { AdoptAll(parent, l.Nodes) }", visits)
            visits = re.sub(r"AdoptModifiers\(parent, ([\w.()]+)\)", r"if l := \1; l != nil { AdoptAll(parent, l.Nodes) }", visits)
            return f"""
// {comment}
func AdoptChildren(parent *Node) {{
	if parent.Kind < KindFirstNode {{
		return
	}}
{visits}	default:
		parent.ForEachChild(func(child *Node) bool {{
			child.Parent = parent
			return false
		}})
	}}
}}

func AdoptAll(parent *Node, children []*Node) {{
	for _, child := range children {{
		child.Parent = parent
	}}
}}
"""
        if name == "BindTree":
            visits = re.sub(
                r"BindTreeOne\(parent, ([\w.()]+), b, mode\)",
                r"if c := \1; c != nil { bindTreeOne(c, b, mode) }",
                visits,
            )
            visits = re.sub(
                r"BindTreeList\(parent, ([\w.()]+), b, mode\)",
                r"if l := \1; l != nil { BindTreeAll(l.Nodes, b, mode) }",
                visits,
            )
            visits = re.sub(
                r"BindTreeModifiers\(parent, ([\w.()]+), b, mode\)",
                r"if l := \1; l != nil { BindTreeMod(l.Nodes, b) }",
                visits,
            )
            visits = re.sub(
                r"BindTreeAll\(parent, ([\w.()]+), b, mode\)",
                r"BindTreeAll(\1, b, mode)",
                visits,
            )
            return f"""
// {comment}
func BindTree[B TreeBinder](parent *Node, b B, mode uint8) {{
	if parent.Kind < KindFirstNode {{
		return
	}}
{visits}	default:
		parent.ForEachChild(func(child *Node) bool {{
			b.BindChild(child)
			return false
		}})
	}}
}}

func bindTreeOne[B TreeBinder](c *Node, b B, mode uint8) {{
	if c.Kind > KindLastToken {{
		if mode == 2 {{
			BindAmbientType(c, b)
		}} else {{
			b.BindChild(c)
		}}
		return
	}}
	if c.Kind == KindIdentifier {{
		if mode == 0 || c.Flags&NodeFlagsThisNodeHasError != 0 {{
			b.BindToken(c)
		}}
	}} else if c.Kind == KindThisKeyword || c.Kind == KindSuperKeyword || c.Kind == KindPrivateIdentifier || c.Flags&NodeFlagsThisNodeHasError != 0 {{
		b.BindToken(c)
	}}
}}

func BindAmbientType[B TreeBinder](c *Node, b B) {{
	for {{
		switch c.Kind {{
		case KindTypeReference:
			if ta := c.AsTypeReferenceNode().TypeArguments; ta != nil {{
				for _, a := range ta.Nodes {{
					if a.Kind > KindLastToken {{
						BindAmbientType(a, b)
					}}
				}}
			}}
			return
		case KindLiteralType, KindQualifiedName:
			return
		case KindArrayType:
			c = c.AsArrayTypeNode().ElementType
			if c == nil || c.Kind <= KindLastToken {{
				return
			}}
		case KindParenthesizedType:
			c = c.AsParenthesizedTypeNode().Type
			if c == nil || c.Kind <= KindLastToken {{
				return
			}}
		case KindOptionalType:
			c = c.AsOptionalTypeNode().Type
			if c == nil || c.Kind <= KindLastToken {{
				return
			}}
		case KindRestType:
			c = c.AsRestTypeNode().Type
			if c == nil || c.Kind <= KindLastToken {{
				return
			}}
		case KindTypeOperator:
			c = c.AsTypeOperatorNode().Type
			if c == nil || c.Kind <= KindLastToken {{
				return
			}}
		case KindNamedTupleMember:
			c = c.AsNamedTupleMember().Type
			if c == nil || c.Kind <= KindLastToken {{
				return
			}}
		case KindUnionType:
			if l := c.AsUnionTypeNode().Types; l != nil {{
				for _, a := range l.Nodes {{
					if a.Kind > KindLastToken {{
						BindAmbientType(a, b)
					}}
				}}
			}}
			return
		case KindIntersectionType:
			if l := c.AsIntersectionTypeNode().Types; l != nil {{
				for _, a := range l.Nodes {{
					if a.Kind > KindLastToken {{
						BindAmbientType(a, b)
					}}
				}}
			}}
			return
		case KindTupleType:
			if l := c.AsTupleTypeNode().Elements; l != nil {{
				for _, a := range l.Nodes {{
					if a.Kind > KindLastToken {{
						BindAmbientType(a, b)
					}}
				}}
			}}
			return
		case KindIndexedAccessType:
			ia := c.AsIndexedAccessTypeNode()
			if ia.ObjectType != nil && ia.ObjectType.Kind > KindLastToken {{
				BindAmbientType(ia.ObjectType, b)
			}}
			c = ia.IndexType
			if c == nil || c.Kind <= KindLastToken {{
				return
			}}
		case KindTypeQuery:
			tq := c.AsTypeQueryNode()
			if tq.ExprName != nil && tq.ExprName.Kind != KindIdentifier {{
				b.BindChild(c)
				return
			}}
			if ta := tq.TypeArguments; ta != nil {{
				for _, a := range ta.Nodes {{
					if a.Kind > KindLastToken {{
						BindAmbientType(a, b)
					}}
				}}
			}}
			return
		case KindTypePredicate:
			tp := c.AsTypePredicateNode()
			if tp.ParameterName != nil && tp.ParameterName.Kind != KindIdentifier {{
				b.BindChild(c)
				return
			}}
			c = tp.Type
			if c == nil || c.Kind <= KindLastToken {{
				return
			}}
		case KindTemplateLiteralType:
			if spans := c.AsTemplateLiteralTypeNode().TemplateSpans; spans != nil {{
				for _, span := range spans.Nodes {{
					if t := span.AsTemplateLiteralTypeSpan().Type; t != nil && t.Kind > KindLastToken {{
						BindAmbientType(t, b)
					}}
				}}
			}}
			return
		case KindExpressionWithTypeArguments:
			ewa := c.AsExpressionWithTypeArguments()
			if ewa.Expression != nil && ewa.Expression.Kind != KindIdentifier {{
				b.BindChild(c)
				return
			}}
			if ta := ewa.TypeArguments; ta != nil {{
				for _, a := range ta.Nodes {{
					if a.Kind > KindLastToken {{
						BindAmbientType(a, b)
					}}
				}}
			}}
			return
		default:
			b.BindChild(c)
			return
		}}
	}}
}}

func BindTreeAll[B TreeBinder](children []*Node, b B, mode uint8) {{
	if mode == 2 {{
		for _, c := range children {{
			if c.Kind > KindLastToken {{
				BindAmbientType(c, b)
			}} else if c.Kind == KindThisKeyword || c.Kind == KindSuperKeyword || c.Kind == KindPrivateIdentifier {{
				b.BindToken(c)
			}}
		}}
		return
	}}
	for _, c := range children {{
		if c.Kind > KindLastToken {{
			b.BindChild(c)
		}} else if c.Kind == KindIdentifier {{
			if mode == 0 || c.Flags&NodeFlagsThisNodeHasError != 0 {{
				b.BindToken(c)
			}}
		}} else if c.Kind == KindThisKeyword || c.Kind == KindSuperKeyword || c.Kind == KindPrivateIdentifier || c.Flags&NodeFlagsThisNodeHasError != 0 {{
			b.BindToken(c)
		}}
	}}
}}

func BindTreeMod[B TreeBinder](children []*Node, b B) {{
	for _, c := range children {{
		if c.Kind > KindLastToken {{
			b.BindChild(c)
		}} else if c.Flags&NodeFlagsThisNodeHasError != 0 {{
			b.BindToken(c)
		}}
	}}
}}
"""
        return f"""
// {comment}
func {name}Children{head}(parent *Node{parameters}) {{
	if parent.Kind < KindFirstNode {{
		return
	}}
{visits}	default:
		parent.ForEachChild(func(child *Node) bool {{
			{action}
			return false
		}})
	}}
}}

func {name}One{head}(parent *Node, child *Node{parameters}) {{
	if child != nil {{
		{action}
	}}
}}

func {name}All{head}(parent *Node, children []*Node{parameters}) {{
	for _, child := range children {{
		{action}
	}}
}}

func {name}List{head}(parent *Node, list *NodeList{parameters}) {{
	if list != nil {{
		{name}All(parent, list.Nodes{argument})
	}}
}}

func {name}Modifiers{head}(parent *Node, list *ModifierList{parameters}) {{
	if list != nil {{
		{name}All(parent, list.Nodes{argument})
	}}
}}
"""

    files["ast/ast_generated.go"].text += copy(
        "Adopt", "AdoptChildren makes a node the parent of its children.", "", "", "", "child.Parent = parent") + copy(
        "Bind", "BindChildren gives all children of a node to a binder.", ", b B", "B ChildBinder", ", b", "b.BindChild(child)") + copy(
        "BindTree", "BindTree gives non-trivial children of a node to a binder.", ", b B, mode uint8", "B TreeBinder", ", b, mode", "b.BindChild(child)") + """
type ChildBinder interface {
	BindChild(node *Node)
}

type TreeBinder interface {
	BindChild(node *Node)
	BindToken(node *Node)
}
"""
    files["parser/parser.go"].sub(
        "	p.currentParent = node\n	node.ForEachChild(p.setParentFromContext)\n	p.currentParent = nil\n", "	if node.Kind >= ast.KindFirstNode {\n		ast.AdoptChildren(node)\n	}\n")
    files["parser/parser.go"].sub(
        "\tp.overrideParentInImmediateChildren(node)\n\treturn node\n}", "\tif node.Kind >= ast.KindFirstNode {\n\t\tast.AdoptChildren(node)\n\t}\n\treturn node\n}")
    files["binder/binder.go"].sub("	node.ForEachChild(b.bindFunc)\n}\n", """	var mode uint8
	if b.currentFlow == nil {
		if !b.inAssignmentPattern && len(b.file.Diagnostics()) == 0 && len(b.file.JSDiagnostics()) == 0 && (b.file.IsDeclarationFile || node.Flags&ast.NodeFlagsAmbient != 0 && !ast.IsInJSFile(node)) {
			mode = 2
		} else if node.Flags&(ast.NodeFlagsAmbient|ast.NodeFlagsJSDoc) != 0 || len(b.file.Diagnostics()) != 0 {
			mode = 1
		}
	}
	ast.BindTree(node, b, mode)
}

func (b *Binder) BindChild(node *ast.Node) {
	b.bind(node)
}

func (b *Binder) BindToken(node *ast.Node) {
	if node.Flags&ast.NodeFlagsThisNodeHasError != 0 {
		node.Flags |= ast.NodeFlagsThisNodeOrAnySubNodesHasError
		b.seenParseError = true
	}
	switch node.Kind {
	case ast.KindIdentifier:
		id := node.AsIdentifier()
		id.FlowNode = b.currentFlow
		if node.Flags&(ast.NodeFlagsAmbient|ast.NodeFlagsJSDoc) == 0 && len(b.file.Diagnostics()) == 0 {
			text := id.Text
			n := uint(len(text))
			if n <= 10 && (uint32(1)<<n)&0x6E8 != 0 {
				c0 := uint(text[0] - 'a')
				cl := uint(text[n-1] - 'a')
				if c0 < 26 && (uint32(1)<<c0)&0x01048901 != 0 && cl < 26 && (uint32(1)<<cl)&0x000C001C != 0 {
					b.checkContextualIdentifier(node)
				}
			}
		}
	case ast.KindThisKeyword:
		b.seenThisKeyword = true
		node.AsKeywordExpression().FlowNode = b.currentFlow
	case ast.KindSuperKeyword:
		node.AsKeywordExpression().FlowNode = b.currentFlow
	case ast.KindPrivateIdentifier:
		b.checkPrivateIdentifier(node)
	}
}
""")
    files["binder/binder.go"].body("Binder.checkContextualIdentifier", """	if len(b.file.Diagnostics()) != 0 || node.Flags&(ast.NodeFlagsAmbient|ast.NodeFlagsJSDoc) != 0 {
		return
	}
	text := node.AsIdentifier().Text
	n := len(text)
	if n < 3 || n > 10 {
		return
	}
	switch text[0] {
	case 'a':
		if n == 5 && text == "await" && !ast.IsIdentifierName(node) {
			if ast.IsExternalModule(b.file) && ast.IsInTopLevelContext(node) {
				b.errorOnNode(node, diagnostics.Identifier_expected_0_is_a_reserved_word_at_the_top_level_of_a_module, scanner.DeclarationNameToString(node))
			} else if node.Flags&ast.NodeFlagsAwaitContext != 0 {
				b.errorOnNode(node, diagnostics.Identifier_expected_0_is_a_reserved_word_that_cannot_be_used_here, scanner.DeclarationNameToString(node))
			}
		}
		return
	case 'i':
		if (n == 10 && text == "implements" || n == 9 && text == "interface") && !ast.IsIdentifierName(node) {
			b.errorOnNode(node, b.getStrictModeIdentifierMessage(node), scanner.DeclarationNameToString(node))
		}
		return
	case 'l':
		if n == 3 && text == "let" && !ast.IsIdentifierName(node) {
			b.errorOnNode(node, b.getStrictModeIdentifierMessage(node), scanner.DeclarationNameToString(node))
		}
		return
	case 'p':
		if (n == 7 && (text == "package" || text == "private") || n == 9 && text == "protected" || n == 6 && text == "public") && !ast.IsIdentifierName(node) {
			b.errorOnNode(node, b.getStrictModeIdentifierMessage(node), scanner.DeclarationNameToString(node))
		}
		return
	case 's':
		if n == 6 && text == "static" && !ast.IsIdentifierName(node) {
			b.errorOnNode(node, b.getStrictModeIdentifierMessage(node), scanner.DeclarationNameToString(node))
		}
		return
	case 'y':
		if n == 5 && text == "yield" && !ast.IsIdentifierName(node) {
			b.errorOnNode(node, b.getStrictModeIdentifierMessage(node), scanner.DeclarationNameToString(node))
		}
		return
	}""")
    # Wave 5C: remaining high-impact checker optimizations (clearableMap inline slot, putRelater/putInferenceState
    # in-place reset, EmitResolver statement walk, isReadonlySymbol + getDeclarationModifierFlagsFromSymbolEx,
    # createUnionOrIntersectionProperty lazy propList, sortSymbols Schwartzian + compareNodes,
    # markNodeAssignmentsWorker via ast.BindChildren, inferFromTypes fast paths).
    files["checker/clearablemap.go"].body("clearableMap.get", """	var zero V
	if m.count == 0 {
		return zero, false
	}
	entries := m.entries
	gen := m.generation
	mask := len(entries) - 1
	for i := int(((key.Lo ^ key.Hi) * 0x9e3779b97f4a7c15) >> m.shift); ; i = (i + 1) & mask {
		e := &entries[i]
		if e.generation != gen {
			return zero, false
		}
		if e.key.Lo == key.Lo && e.key.Hi == key.Hi {
			return e.value, true
		}
	}""")
    files["checker/clearablemap.go"].body("clearableMap.set", """	if (m.count+1)*4 > len(m.entries)*3 {
		m.growAndSet(key, value)
		return
	}
	entries := m.entries
	gen := m.generation
	mask := len(entries) - 1
	for i := int(((key.Lo ^ key.Hi) * 0x9e3779b97f4a7c15) >> m.shift); ; i = (i + 1) & mask {
		e := &entries[i]
		if e.generation != gen {
			e.key = key
			e.value = value
			e.generation = gen
			m.count++
			return
		}
		if e.key.Lo == key.Lo && e.key.Hi == key.Hi {
			e.value = value
			return
		}
	}""")
    files["checker/clearablemap.go"].text += """
func (m *clearableMap[V]) growAndSet(key CacheHashKey, value V) {
	m.grow()
	entries := m.entries
	gen := m.generation
	mask := len(entries) - 1
	for i := int(((key.Lo ^ key.Hi) * 0x9e3779b97f4a7c15) >> m.shift); ; i = (i + 1) & mask {
		e := &entries[i]
		if e.generation != gen {
			e.key = key
			e.value = value
			e.generation = gen
			m.count++
			return
		}
		if e.key.Lo == key.Lo && e.key.Hi == key.Hi {
			e.value = value
			return
		}
	}
}
"""
    files["ast/ast.go"].sub("""func (n *Node) Text() string {
	switch n.Kind {""", """func (n *Node) Text() string {
	if n.Kind == KindIdentifier {
		return n.AsIdentifier().Text
	}
	if n.Kind == KindStringLiteral {
		return n.AsStringLiteral().Text
	}
	switch n.Kind {""")
    files["checker/relater.go"].body("Checker.putRelater", """	if len(r.maybeKeys) != 0 {
		if len(r.maybeKeys) > maybeScan {
			r.maybeKeysSet.Clear()
		}
		r.maybeKeys = r.maybeKeys[:0]
	}
	if len(r.sourceStack) != 0 {
		r.sourceStack = r.sourceStack[:0]
	}
	if len(r.targetStack) != 0 {
		r.targetStack = r.targetStack[:0]
	}
	if len(r.sourceIds) != 0 {
		r.sourceIds = r.sourceIds[:0]
	}
	if len(r.targetIds) != 0 {
		r.targetIds = r.targetIds[:0]
	}
	if len(r.propPairs) != 0 {
		r.propPairs = r.propPairs[:0]
	}
	r.relation = nil
	r.errorNode = nil
	r.errorChain = nil
	r.relatedInfo = nil
	r.maybeCount = 0
	r.sourceDepth = 0
	r.targetDepth = 0
	r.sourceNested = 0
	r.targetNested = 0
	r.expandingFlags = 0
	r.overflow = false
	r.relationCount = 0
	r.next = c.freeRelater
	c.freeRelater = r""")
    files["checker/inference.go"].body("Checker.putInferenceState", """	if n.visited.count != 0 {
		n.visited.clear()
	}
	if len(n.inferences) != 0 {
		n.inferences = n.inferences[:0]
	}
	if len(n.sourceStack) != 0 {
		n.sourceStack = n.sourceStack[:0]
	}
	if len(n.targetStack) != 0 {
		n.targetStack = n.targetStack[:0]
	}
	if len(n.sourceIds) != 0 {
		n.sourceIds = n.sourceIds[:0]
	}
	if len(n.targetIds) != 0 {
		n.targetIds = n.targetIds[:0]
	}
	n.originalSource = nil
	n.originalTarget = nil
	n.priority = 0
	n.inferencePriority = 0
	n.contravariant = false
	n.bivariant = false
	n.expandingFlags = 0
	n.propagationType = nil
	n.wanted = 0
	n.reached = 0
	n.found = 0
	n.visitedMask = 0
	n.next = c.freeinferenceState
	c.freeinferenceState = n""")
    files["checker/emitresolver.go"].sub("""	file.AsNode().ForEachChild(r.aliasMarkingVisitor)
}""", """	if len(file.Diagnostics()) != 0 {
		file.AsNode().ForEachChild(r.aliasMarkingVisitor)
		return
	}
	if file.Statements != nil {
		r.markAliasesInStatements(file.Statements.Nodes, file.CommonJSModuleIndicator != nil)
	}
}

func (r *EmitResolver) markAliasesInStatements(stmts []*ast.Node, isCJS bool) {
	for _, stmt := range stmts {
		switch stmt.Kind {
		case ast.KindExpressionStatement:
			if isCJS {
				expr := stmt.AsExpressionStatement().Expression
				if expr.Kind == ast.KindBinaryExpression && isCommonJSModuleExports(expr) && ast.IsIdentifier(expr.AsBinaryExpression().Right) {
					r.markLinkedAliases(expr.AsBinaryExpression().Right)
				}
			}
		case ast.KindExportAssignment:
			if stmt.Expression().Kind == ast.KindIdentifier {
				r.markLinkedAliases(stmt.Expression())
			}
		case ast.KindExportDeclaration:
			if clause := stmt.AsExportDeclaration().ExportClause; clause != nil && clause.Kind == ast.KindNamedExports {
				if elems := clause.AsNamedExports().Elements; elems != nil {
					for _, elem := range elems.Nodes {
						r.markLinkedAliases(elem.PropertyNameOrName())
					}
				}
			}
		case ast.KindModuleDeclaration:
			body := stmt.AsModuleDeclaration().Body
			for body != nil && body.Kind == ast.KindModuleDeclaration {
				body = body.AsModuleDeclaration().Body
			}
			if body != nil && body.Kind == ast.KindModuleBlock {
				if bstmts := body.AsModuleBlock().Statements; bstmts != nil {
					r.markAliasesInStatements(bstmts.Nodes, false)
				}
			}
		}
	}
}""")
    files["checker/checker.go"].body("Checker.isReadonlySymbol", """	if symbol.CheckFlags()&ast.CheckFlagsReadonly != 0 {
		return true
	}
	flags := symbol.Flags()
	if flags&ast.SymbolFlagsProperty != 0 {
		if symbol.CheckFlags()&ast.CheckFlagsSynthetic == 0 && flags&ast.SymbolFlagsGetAccessor == 0 {
			if decl := symbol.ValueDeclaration(); decl != nil {
				switch decl.Kind {
				case ast.KindPropertySignature:
					if m := decl.AsPropertySignatureDeclaration().Modifiers(); m != nil && m.ModifierFlags&ast.ModifierFlagsReadonly != 0 {
						return true
					}
				case ast.KindPropertyDeclaration:
					if m := decl.AsPropertyDeclaration().Modifiers(); m != nil && m.ModifierFlags&ast.ModifierFlagsReadonly != 0 {
						return true
					}
				case ast.KindPropertyAssignment, ast.KindShorthandPropertyAssignment:
				default:
					if decl.Kind != ast.KindBindingElement && decl.Kind != ast.KindVariableDeclaration && decl.Kind != ast.KindVariableDeclarationList {
						if decl.ModifierFlags()&ast.ModifierFlagsReadonly != 0 {
							return true
						}
					} else if getDeclarationModifierFlagsFromSymbol(symbol)&ast.ModifierFlagsReadonly != 0 {
						return true
					}
				}
			}
		} else if getDeclarationModifierFlagsFromSymbol(symbol)&ast.ModifierFlagsReadonly != 0 {
			return true
		}
	}
	if flags&ast.SymbolFlagsVariable != 0 && c.getDeclarationNodeFlagsFromSymbol(symbol)&ast.NodeFlagsConstant != 0 {
		return true
	}
	if flags&ast.SymbolFlagsAccessor != 0 && flags&ast.SymbolFlagsSetAccessor == 0 {
		return true
	}
	if flags&ast.SymbolFlagsEnumMember != 0 {
		return true
	}
	for _, d := range symbol.Declarations() {
		if d.Kind == ast.KindCallExpression && c.isReadonlyAssignmentDeclaration(d) {
			return true
		}
	}
	return false""")
    files["checker/utilities.go"].sub("""	if s.ValueDeclaration() != nil {
		var declaration *ast.Node
		if isWrite {
			declaration = core.Find(s.Declarations(), ast.IsSetAccessorDeclaration)
		}
		if declaration == nil && s.Flags()&ast.SymbolFlagsGetAccessor != 0 {
			declaration = core.Find(s.Declarations(), ast.IsGetAccessorDeclaration)
		}
		if declaration == nil {
			declaration = s.ValueDeclaration()
		}
		flags := ast.GetCombinedModifierFlags(declaration)
		if s.Parent() != nil && s.Parent().Flags()&ast.SymbolFlagsClass != 0 {
			return flags
		}
		return flags & ^ast.ModifierFlagsAccessibilityModifier
	}""", """	if vd := s.ValueDeclaration(); vd != nil {
		declaration := vd
		sflags := s.Flags()
		if isWrite && sflags&ast.SymbolFlagsSetAccessor != 0 {
			if found := core.Find(s.Declarations(), ast.IsSetAccessorDeclaration); found != nil {
				declaration = found
			}
		}
		if declaration == vd && sflags&ast.SymbolFlagsGetAccessor != 0 {
			if found := core.Find(s.Declarations(), ast.IsGetAccessorDeclaration); found != nil {
				declaration = found
			}
		}
		var flags ast.ModifierFlags
		switch declaration.Kind {
		case ast.KindPropertySignature:
			if m := declaration.AsPropertySignatureDeclaration().Modifiers(); m != nil {
				flags = m.ModifierFlags
			}
		case ast.KindPropertyDeclaration:
			if m := declaration.AsPropertyDeclaration().Modifiers(); m != nil {
				flags = m.ModifierFlags
			}
		case ast.KindMethodSignature:
			if m := declaration.AsMethodSignatureDeclaration().Modifiers(); m != nil {
				flags = m.ModifierFlags
			}
		case ast.KindMethodDeclaration:
			if m := declaration.AsMethodDeclaration().Modifiers(); m != nil {
				flags = m.ModifierFlags
			}
		case ast.KindPropertyAssignment, ast.KindShorthandPropertyAssignment:
			flags = ast.ModifierFlagsNone
		case ast.KindBindingElement, ast.KindVariableDeclaration, ast.KindVariableDeclarationList:
			flags = ast.GetCombinedModifierFlags(declaration)
		default:
			flags = declaration.ModifierFlags()
		}
		if s.Parent() != nil && s.Parent().Flags()&ast.SymbolFlagsClass != 0 {
			return flags
		}
		return flags & ^ast.ModifierFlagsAccessibilityModifier
	}""")
    files["checker/checker.go"].sub("""	var singleProp *ast.Symbol
	var propSet collections.OrderedSet[*ast.Symbol]
	var indexTypes []*Type""", """	var singleProp *ast.Symbol
	var propList []*ast.Symbol
	var propMap map[*ast.Symbol]struct{}
	var indexTypes []*Type""")
    files["checker/checker.go"].sub("""		var modifiers ast.ModifierFlags
		if prop != nil {
			modifiers = getDeclarationModifierFlagsFromSymbol(prop)
			writeModifiers := modifiers
			if prop.CheckFlags()&ast.CheckFlagsSynthetic != 0 || prop.Flags()&ast.SymbolFlagsAccessor != 0 {
				writeModifiers = getDeclarationModifierFlagsFromSymbolEx(prop, true /*isWrite*/)
			}""", """		var modifiers ast.ModifierFlags
		if prop != nil {
			pflags := prop.Flags()
			pcheck := prop.CheckFlags()
			fastNoMods := false
			if pcheck&ast.CheckFlagsSynthetic == 0 && pflags&(ast.SymbolFlagsPrototype|ast.SymbolFlagsAccessor) == 0 &&
				(prop.Parent() == nil || prop.Parent().Flags()&ast.SymbolFlagsClass == 0) {
				vd := prop.ValueDeclaration()
				if vd == nil || vd.Kind == ast.KindPropertyAssignment || vd.Kind == ast.KindShorthandPropertyAssignment ||
					(vd.Kind == ast.KindPropertySignature && vd.AsPropertySignatureDeclaration().Modifiers() == nil) ||
					(vd.Kind == ast.KindMethodSignature && vd.AsMethodSignatureDeclaration().Modifiers() == nil) {
					fastNoMods = true
				}
			}
			var writeModifiers ast.ModifierFlags
			if !fastNoMods {
				modifiers = getDeclarationModifierFlagsFromSymbol(prop)
				writeModifiers = modifiers
				if pcheck&ast.CheckFlagsSynthetic != 0 || pflags&ast.SymbolFlagsAccessor != 0 {
					writeModifiers = getDeclarationModifierFlagsFromSymbolEx(prop, true /*isWrite*/)
				}
			}""")
    files["checker/checker.go"].sub("""					if propSet.Size() == 0 {
						propSet.Add(singleProp)
					}
					propSet.Add(prop)""", """					if len(propList) == 0 {
						propList = append(propList, singleProp, prop)
					} else if propMap != nil {
						if _, ok := propMap[prop]; !ok {
							propMap[prop] = struct{}{}
							propList = append(propList, prop)
						}
					} else if !slices.Contains(propList, prop) {
						propList = append(propList, prop)
						if len(propList) > 16 {
							propMap = c.getScratchSymbolSet()
							for _, p := range propList {
								propMap[p] = struct{}{}
							}
						}
					}""")
    files["checker/checker.go"].sub("""	if isUnion &&
		(propSet.Size() != 0 || checkFlags&ast.CheckFlagsPartial != 0) &&
		checkFlags&(ast.CheckFlagsContainsPrivate|ast.CheckFlagsContainsProtected|ast.CheckFlagsContainsWritePrivate|ast.CheckFlagsContainsWriteProtected) != 0 &&
		!(propSet.Size() != 0 && c.hasCommonDeclaration(&propSet)) {""", """	if isUnion &&
		(len(propList) != 0 || checkFlags&ast.CheckFlagsPartial != 0) &&
		checkFlags&(ast.CheckFlagsContainsPrivate|ast.CheckFlagsContainsProtected|ast.CheckFlagsContainsWritePrivate|ast.CheckFlagsContainsWriteProtected) != 0 &&
		!(len(propList) != 0 && c.hasCommonDeclarationSlice(propList)) {""")
    files["checker/checker.go"].sub("	if propSet.Size() == 0 && checkFlags&ast.CheckFlagsReadPartial == 0 && len(indexTypes) == 0 {",
                                    "	if len(propList) == 0 && checkFlags&ast.CheckFlagsReadPartial == 0 && len(indexTypes) == 0 {")
    files["checker/checker.go"].sub("""	if propSet.Size() == 0 {
		propSet.Add(singleProp)
	}""", """	if len(propList) == 0 {
		propList = append(propList, singleProp)
	}""")
    files["checker/checker.go"].sub("	for prop := range propSet.Values() {", "	for _, prop := range propList {")
    files["checker/checker.go"].sub("func (c *Checker) hasCommonDeclaration(symbols *collections.OrderedSet[*ast.Symbol]) bool {", """func (c *Checker) hasCommonDeclarationSlice(symbols []*ast.Symbol) bool {
	var commonDeclarations collections.Set[*ast.Node]
	for _, symbol := range symbols {
		if len(symbol.Declarations()) == 0 {
			return false
		}
		if commonDeclarations.Len() == 0 {
			for _, d := range symbol.Declarations() {
				commonDeclarations.Add(d)
			}
			continue
		}
		for d := range commonDeclarations.Keys() {
			if !slices.Contains(symbol.Declarations(), d) {
				commonDeclarations.Delete(d)
			}
		}
		if commonDeclarations.Len() == 0 {
			return false
		}
	}
	return commonDeclarations.Len() != 0
}

func (c *Checker) hasCommonDeclaration(symbols *collections.OrderedSet[*ast.Symbol]) bool {""")
    # Fast compareNodes (2-level ancestor check) and Schwartzian sortSymbols (O(N) file/pos lookup, zero indirect calls).
    files["checker/utilities.go"].sub("""	if n1.Parent != nil && n1.Parent == n2.Parent {
		return n1.Pos() - n2.Pos()
	}""", """	if p1, p2 := n1.Parent, n2.Parent; p1 != nil && p2 != nil {
		if p1 == p2 || (p1.Parent != nil && p1.Parent == p2.Parent) {
			return n1.Pos() - n2.Pos()
		}
	}""")
    files["checker/utilities.go"].body("Checker.sortSymbols", """	n := len(symbols)
	if n <= 1 {
		return
	}
	if n == 2 {
		if c.compareSymbolsWorker(symbols[0], symbols[1]) > 0 {
			symbols[0], symbols[1] = symbols[1], symbols[0]
		}
		return
	}
	if cap(c.memos.sortKeys) < n {
		c.memos.sortKeys = make([]symbolSortKey, max(n, 32))
	}
	keys := c.memos.sortKeys[:n]
	var lastFile *ast.SourceFile
	var lastParent *ast.Node
	var lastFileIdx int32
	sorted := true
	for i, s := range symbols {
		var k symbolSortKey
		if s == nil {
			k = symbolSortKey{sym: nil, fileIdx: 0x7fffffff}
		} else if decls := s.Declarations(); len(decls) == 0 {
			k = symbolSortKey{sym: s, fileIdx: 0x7ffffffe}
		} else if d := decls[0]; d == nil {
			k = symbolSortKey{sym: s, fileIdx: 0x7ffffffd}
		} else {
			var fidx int32
			if dp := d.Parent; dp != nil && dp == lastParent {
				fidx = lastFileIdx
			} else {
				sf := ast.GetSourceFileOfNode(d)
				if sf == lastFile {
					fidx = lastFileIdx
				} else {
					fidx = int32(c.fileIndexMap[sf])
					lastFile = sf
					lastFileIdx = fidx
				}
				lastParent = dp
			}
			k = symbolSortKey{sym: s, fileIdx: fidx, pos: int32(d.Pos())}
		}
		keys[i] = k
		if sorted && i > 0 && compareSymbolSortKeys(keys[i-1], k) > 0 {
			sorted = false
		}
	}
	if sorted {
		return
	}
	slices.SortFunc(keys, compareSymbolSortKeys)
	for i := range keys {
		symbols[i] = keys[i].sym
	}""")
    files["checker/utilities.go"].text += """
type symbolSortKey struct {
	sym     *ast.Symbol
	fileIdx int32
	pos     int32
}

func compareSymbolSortKeys(a, b symbolSortKey) int {
	if a.fileIdx != b.fileIdx {
		if a.fileIdx < b.fileIdx {
			return -1
		}
		return 1
	}
	if a.pos != b.pos {
		if a.pos < b.pos {
			return -1
		}
		return 1
	}
	s1, s2 := a.sym, b.sym
	if s1 == s2 {
		return 0
	}
	if r := strings.Compare(s1.Name(), s2.Name()); r != 0 {
		return r
	}
	return cmp.Compare(ast.GetSymbolId(s1), ast.GetSymbolId(s2))
}
"""
    # markNodeAssignmentsWorker: skip tokens (< KindFirstNode) and use ast.BindChildren instead of ForEachChild closure.
    files["checker/flow.go"].sub("""	if ast.IsTypeNode(node) {
		return false
	}
	return node.ForEachChild(c.markNodeAssignments)
}""", """	if node.Kind < ast.KindFirstNode || ast.IsTypeNode(node) {
		return false
	}
	ast.BindChildren(node, (*assignMarker)(c))
	return false
}

type assignMarker Checker

func (m *assignMarker) BindChild(node *ast.Node) {
	(*Checker)(m).markNodeAssignmentsWorker(node)
}""")
    # Spatial InlineLinkStore for 1- and 2-word link stores (no Arena, 1 fewer pointer chase, direct words.Of key).
    ch = files["checker/checker.go"]
    ch.sub("\tmergedSymbols                               symbolLinkStore[*ast.Symbol]\n",
           "\tmergedSymbols                               symbolInlineLinkStore[*ast.Symbol]\n")
    ch.sub("\tnodeLinks                                   core.LinkStore[*ast.Node, NodeLinks]\n",
           "\tnodeLinks                                   nodeLinkStore[NodeLinks]\n")
    ch.sub("\tsymbolNodeLinks                             nodeLinkStore[SymbolNodeLinks]\n",
           "\tsymbolNodeLinks                             nodeInlineLinkStore[SymbolNodeLinks]\n")
    ch.sub("\ttypeNodeLinks                               nodeLinkStore[TypeNodeLinks]\n",
           "\ttypeNodeLinks                               nodeInlineLinkStore[TypeNodeLinks]\n")
    ch.sub("\tassertionLinks                              core.LinkStore[*ast.Node, AssertionLinks]\n",
           "\tassertionLinks                              core.MapLinkStore[*ast.Node, AssertionLinks]\n")
    ch.sub("\tarrayLiteralLinks                           core.LinkStore[*ast.Node, ArrayLiteralLinks]\n",
           "\tarrayLiteralLinks                           core.MapLinkStore[*ast.Node, ArrayLiteralLinks]\n")
    ch.sub("\tswitchStatementLinks                        core.LinkStore[*ast.Node, SwitchStatementLinks]\n",
           "\tswitchStatementLinks                        core.MapLinkStore[*ast.Node, SwitchStatementLinks]\n")
    ch.sub("\tjsxElementLinks                             core.LinkStore[*ast.Node, JsxElementLinks]\n",
           "\tjsxElementLinks                             core.MapLinkStore[*ast.Node, JsxElementLinks]\n")
    ch.sub("\tsourceFileLinks                             core.LinkStore[*ast.SourceFile, SourceFileLinks]\n",
           "\tsourceFileLinks                             core.MapLinkStore[*ast.SourceFile, SourceFileLinks]\n")
    ch.sub("\tsymbolReferenceLinks                        core.LinkStore[*ast.Symbol, SymbolReferenceLinks]\n",
           "\tsymbolReferenceLinks                        symbolInlineLinkStore[SymbolReferenceLinks]\n")
    ch.sub("\tlateBoundLinks                              core.LinkStore[*ast.Symbol, LateBoundLinks]\n",
           "\tlateBoundLinks                              core.MapLinkStore[*ast.Symbol, LateBoundLinks]\n")
    ch.sub("\tsymbolContainerLinks                        core.LinkStore[*ast.Symbol, ContainingSymbolLinks]\n",
           "\tsymbolContainerLinks                        symbolLinkStore[ContainingSymbolLinks]\n")
    ch.sub("\tmarkedAssignmentSymbolLinks                 core.LinkStore[*ast.Symbol, MarkedAssignmentSymbolLinks]\n",
           "\tmarkedAssignmentSymbolLinks                 symbolLinkStore[MarkedAssignmentSymbolLinks]\n")
    files["checker/flow.go"].sub("""	if c.expressionLinks.Has(node) {
		t := c.expressionLinks.Get(node).resolvedType
		if t != nil {
			return t
		}
	}""", """	if links := c.expressionLinks.TryGet(node); links != nil && links.resolvedType != nil {
		return links.resolvedType
	}""")
    # inferFromTypes: inline couldContainTypeVariables fast-reject, inline isNoInferType, avoid core.Every closure.
    files["checker/inference.go"].sub(
        "	if !c.couldContainTypeVariablesWorker(target) || c.isNoInferType(target) || c.leadsNowhere(n, target) {\n",
        """	if target.flags&TypeFlagsStructuredOrInstantiable == 0 ||
		target.objectFlags&(ObjectFlagsCouldContainTypeVariablesComputed|ObjectFlagsCouldContainTypeVariables) == ObjectFlagsCouldContainTypeVariablesComputed ||
		!c.couldContainTypeVariablesWorker(target) ||
		(target.flags&TypeFlagsSubstitution != 0 && target.AsSubstitutionType().constraint.flags&TypeFlagsUnknown != 0) ||
		c.leadsNowhere(n, target) {
""",
    )
    files["checker/inference.go"].sub(
        "	} else if target.flags&TypeFlagsIntersection != 0 && !core.Every(target.Types(), c.isNonGenericObjectType) {\n",
        """	} else if target.flags&TypeFlagsIntersection != 0 && !c.allNonGenericObjectTypes(target.Types()) {
""",
    )
    files["checker/inference.go"].text += """
func (c *Checker) allNonGenericObjectTypes(types []*Type) bool {
	for _, t := range types {
		if t.flags&TypeFlagsObject == 0 || (t.objectFlags&ObjectFlagsMapped != 0 && c.isGenericMappedType(t)) {
			return false
		}
	}
	return true
}
"""
    # Wave 7E: single-core LLC-miss and allocation wins in checkMemberWorker, checkIdentifierWorker, instantiateSymbol, and FlowFlagsStart.
    ch.sub("""func (c *Checker) isThisPropertyAccessInConstructor(node *ast.Node, prop *ast.Symbol) bool {
	var constructor *ast.Node
	if kind, location := c.isConstructorDeclaredThisProperty(prop); kind == thisAssignmentDeclarationConstructor {
		constructor = location
	} else if isThisProperty(node) && c.isAutoTypedProperty(prop) {
		constructor = c.getDeclaringConstructor(prop)
	}
	return ast.GetThisContainer(node, true /*includeArrowFunctions*/, false /*includeClassComputedPropertyName*/) == constructor
}""", """func (c *Checker) isThisPropertyAccessInConstructor(node *ast.Node, prop *ast.Symbol) bool {
	var constructor *ast.Node
	if kind, location := c.isConstructorDeclaredThisProperty(prop); kind == thisAssignmentDeclarationConstructor {
		constructor = location
	} else if isThisProperty(node) && c.isAutoTypedProperty(prop) {
		constructor = c.getDeclaringConstructor(prop)
	}
	if constructor == nil {
		return false
	}
	return ast.GetThisContainer(node, true /*includeArrowFunctions*/, false /*includeClassComputedPropertyName*/) == constructor
}""")
    ch.sub("""func (c *Checker) isInPropertyInitializerOrClassStaticBlock(node *ast.Node, ignoreArrowFunctions bool) bool {
	return ast.FindAncestorOrQuit(node, func(node *ast.Node) ast.FindAncestorResult {
		switch node.Kind {
		case ast.KindPropertyDeclaration, ast.KindClassStaticBlockDeclaration:
			return ast.FindAncestorTrue
		case ast.KindTypeQuery, ast.KindJsxClosingElement:
			return ast.FindAncestorQuit
		case ast.KindArrowFunction:
			return core.IfElse(ignoreArrowFunctions, ast.FindAncestorFalse, ast.FindAncestorQuit)
		case ast.KindBlock:
			return core.IfElse(ast.IsFunctionLikeDeclaration(node.Parent) && node.Parent.Kind != ast.KindArrowFunction, ast.FindAncestorQuit, ast.FindAncestorFalse)
		default:
			return ast.FindAncestorFalse
		}
	}) != nil
}""", """func (c *Checker) isInPropertyInitializerOrClassStaticBlock(node *ast.Node, ignoreArrowFunctions bool) bool {
	for cur := node; cur != nil; cur = cur.Parent {
		switch cur.Kind {
		case ast.KindPropertyDeclaration, ast.KindClassStaticBlockDeclaration:
			return true
		case ast.KindTypeQuery, ast.KindJsxClosingElement:
			return false
		case ast.KindArrowFunction:
			if !ignoreArrowFunctions {
				return false
			}
		case ast.KindBlock:
			if cur.Parent != nil && ast.IsFunctionLikeDeclaration(cur.Parent) && cur.Parent.Kind != ast.KindArrowFunction {
				return false
			}
		}
	}
	return false
}""")
    ch.sub("""func (c *Checker) checkPropertyNotUsedBeforeDeclaration(prop *ast.Symbol, node *ast.Node, right *ast.Node) {
	valueDeclaration := prop.ValueDeclaration()
	if valueDeclaration == nil || ast.GetSourceFileOfNode(node).IsDeclarationFile {
		return
	}
	var diagnostic *ast.Diagnostic
	declarationName := right.Text()
	if c.isInPropertyInitializerOrClassStaticBlock(node, false /*ignoreArrowFunctions*/) &&
		!c.isOptionalPropertyDeclaration(valueDeclaration) &&
		!(ast.IsAccessExpression(node) && ast.IsAccessExpression(node.Expression())) &&
		!c.isBlockScopedNameDeclaredBeforeUse(valueDeclaration, right) &&
		!(ast.IsMethodDeclaration(valueDeclaration) && c.getCombinedModifierFlagsCached(valueDeclaration)&ast.ModifierFlagsStatic != 0) &&
		(c.compilerOptions.GetUseDefineForClassFields() || !c.isPropertyDeclaredInAncestorClass(prop)) {
		diagnostic = c.error(right, diagnostics.Property_0_is_used_before_its_initialization, declarationName)
	} else if ast.IsClassDeclaration(valueDeclaration) && !ast.IsTypeReferenceNode(node.Parent) && valueDeclaration.Flags&ast.NodeFlagsAmbient == 0 && !c.isBlockScopedNameDeclaredBeforeUse(valueDeclaration, right) {
		diagnostic = c.error(right, diagnostics.Class_0_used_before_its_declaration, declarationName)
	}
	if diagnostic != nil {
		diagnostic.AddRelatedInfo(NewDiagnosticForNode(valueDeclaration, diagnostics.X_0_is_declared_here, declarationName))
	}
}""", """func (c *Checker) checkPropertyNotUsedBeforeDeclaration(prop *ast.Symbol, node *ast.Node, right *ast.Node) {
	valueDeclaration := prop.ValueDeclaration()
	if valueDeclaration == nil {
		return
	}
	inPropInit := c.isInPropertyInitializerOrClassStaticBlock(node, false /*ignoreArrowFunctions*/)
	isClassDecl := !inPropInit && valueDeclaration.Kind == ast.KindClassDeclaration
	if !inPropInit && !isClassDecl {
		return
	}
	if ast.GetSourceFileOfNode(node).IsDeclarationFile {
		return
	}
	var diagnostic *ast.Diagnostic
	declarationName := right.Text()
	if inPropInit &&
		!c.isOptionalPropertyDeclaration(valueDeclaration) &&
		!(ast.IsAccessExpression(node) && ast.IsAccessExpression(node.Expression())) &&
		!c.isBlockScopedNameDeclaredBeforeUse(valueDeclaration, right) &&
		!(ast.IsMethodDeclaration(valueDeclaration) && c.getCombinedModifierFlagsCached(valueDeclaration)&ast.ModifierFlagsStatic != 0) &&
		(c.compilerOptions.GetUseDefineForClassFields() || !c.isPropertyDeclaredInAncestorClass(prop)) {
		diagnostic = c.error(right, diagnostics.Property_0_is_used_before_its_initialization, declarationName)
	} else if isClassDecl && !ast.IsTypeReferenceNode(node.Parent) && valueDeclaration.Flags&ast.NodeFlagsAmbient == 0 && !c.isBlockScopedNameDeclaredBeforeUse(valueDeclaration, right) {
		diagnostic = c.error(right, diagnostics.Class_0_used_before_its_declaration, declarationName)
	}
	if diagnostic != nil {
		diagnostic.AddRelatedInfo(NewDiagnosticForNode(valueDeclaration, diagnostics.X_0_is_declared_here, declarationName))
	}
}""")
    ch.sub("""func (c *Checker) getResolvedSymbolOrNil(node *ast.Node) *ast.Symbol {
	return c.symbolNodeLinks.Get(node).resolvedSymbol
}""", """func (c *Checker) getResolvedSymbolOrNil(node *ast.Node) *ast.Symbol {
	if links := c.symbolNodeLinks.TryGet(node); links != nil {
		return links.resolvedSymbol
	}
	return nil
}""")
    ch.sub("""		c.checkPropertyNotUsedBeforeDeclaration(prop, node, right)
		c.markPropertyAsReferenced(prop, node, c.isSelfTypeAccess(left, parentSymbol))
		c.symbolNodeLinks.Get(node).resolvedSymbol = prop
		c.checkPropertyAccessibility(node, left.Kind == ast.KindSuperKeyword, ast.IsWriteAccess(node), apparentType, prop)
		if c.isAssignmentToReadonlyEntity(node, prop, assignmentKind) {""", """		c.checkPropertyNotUsedBeforeDeclaration(prop, node, right)
		if prop.Flags()&ast.SymbolFlagsClassMember != 0 {
			c.markPropertyAsReferenced(prop, node, c.isSelfTypeAccess(left, parentSymbol))
		}
		c.symbolNodeLinks.Get(node).resolvedSymbol = prop
		c.checkPropertyAccessibility(node, left.Kind == ast.KindSuperKeyword, ast.IsWriteAccess(node), apparentType, prop)
		if assignmentKind != AssignmentKindNone && c.isAssignmentToReadonlyEntity(node, prop, assignmentKind) {""")
    ch.sub("""	if shouldMarkIdentifierAliasReferenced(node) {
		c.markLinkedReferences(node, ReferenceHintIdentifier, nil /*propSymbol*/, nil /*parentType*/)
	}""", """	if c.canCollectSymbolAliasAccessibilityData && shouldMarkIdentifierAliasReferenced(node) {
		c.markLinkedReferences(node, ReferenceHintIdentifier, nil /*propSymbol*/, nil /*parentType*/)
	}""")
    ch.sub("""	if links.resolvedType != nil && !c.couldContainTypeVariablesWorker(links.resolvedType) {
		if symbol.Flags()&ast.SymbolFlagsSetAccessor == 0 {
			return symbol
		}
		// If we're a setter, check writeType.
		if links.getWriteType() != nil && !c.couldContainTypeVariablesWorker(links.getWriteType()) {
			return symbol
		}
	}""", """	if rt := links.resolvedType; rt != nil {
		if !c.couldContainTypeVariablesWorker(rt) || (c.variablesOf(rt)&variablesKept != 0 && rt.variables&variablesOfMapper(m)&variableBits == 0) {
			if symbol.Flags()&ast.SymbolFlagsSetAccessor == 0 {
				return symbol
			}
			// If we're a setter, check writeType.
			if wt := links.getWriteType(); wt != nil && (!c.couldContainTypeVariablesWorker(wt) || (c.variablesOf(wt)&variablesKept != 0 && wt.variables&variablesOfMapper(m)&variableBits == 0)) {
				return symbol
			}
		}
	} else if symbol.CheckFlags()&^ast.CheckFlagsReadonly == 0 && symbol.Flags()&(ast.SymbolFlagsSetAccessor|ast.SymbolFlagsGetAccessor) == 0 && links.getNameType() == nil && len(symbol.Declarations()) == 1 {
		decl := symbol.Declarations()[0]
		if decl != nil && (decl.Kind == ast.KindPropertySignature || (decl.Kind == ast.KindPropertyDeclaration && decl.Initializer() == nil)) {
			if name := decl.Name(); name == nil || name.Kind != ast.KindComputedPropertyName {
				if tn := decl.Type(); tn != nil {
					switch tn.Kind {
					case ast.KindAnyKeyword, ast.KindUnknownKeyword, ast.KindStringKeyword, ast.KindNumberKeyword,
						ast.KindBigIntKeyword, ast.KindBooleanKeyword, ast.KindSymbolKeyword, ast.KindObjectKeyword,
						ast.KindVoidKeyword, ast.KindUndefinedKeyword, ast.KindNeverKeyword, ast.KindLiteralType:
						return symbol
					case ast.KindParenthesizedType, ast.KindOptionalType, ast.KindArrayType,
						ast.KindUnionType, ast.KindIntersectionType, ast.KindTupleType:
						if isVariableFreeTypeNode(tn, 0) {
							return symbol
						}
					}
				}
			}
		}
	}""")
    ch.sub("	resultLinks.setNameType(c, links.getNameType())\n",
           "	if nameType := links.getNameType(); nameType != nil {\n		resultLinks.setNameType(c, nameType)\n	}\n")
    files["checker/flow.go"].sub("""	if flowNode == nil {
		flowNode = getFlowNodeOfNode(reference)
		if flowNode == nil {
			return declaredType
		}
	}
	return c.getFlowTypeOnce(reference, declaredType, initialType, flowContainer, flowNode)""", """	if flowNode == nil {
		flowNode = getFlowNodeOfNode(reference)
		if flowNode == nil {
			return declaredType
		}
	}
	if flowNode.Flags == ast.FlowFlagsStart {
		container := flowNode.Node
		if container == nil || container == flowContainer || ast.IsPropertyAccessExpression(reference) || ast.IsElementAccessExpression(reference) {
			init := initialType
			if init == nil {
				init = declaredType
			}
			if init.objectFlags&ObjectFlagsEvolvingArray == 0 && init != c.unreachableNeverType && (reference.Parent == nil || reference.Parent.Kind != ast.KindNonNullExpression) {
				c.flowInvocationCount++
				return init
			}
		}
	}
	return c.getFlowTypeOnce(reference, declaredType, initialType, flowContainer, flowNode)""")
    # Wave 7F: use local near cursor in propertiesRelatedTo main loop and skip 64 MiB c.answers for concrete permissive/restrictive types + direct Promise<T>.
    files["checker/relater.go"].sub("""			} else {
				sourceProp = r.c.getNamesakeOfApparentType(apparentSource, targetProp)
			}""", """			} else if srcNames != nil {
				if si := srcNames.FindNamesakeAt(targetProp, nearS); si >= 0 {
					nearS = si + 1
					var s *ast.Symbol
					if srcResolved.members != nil {
						s = srcNames.SymbolAt(si)
					} else {
						s = srcResolved.getPropertyAt(si)
					}
					if r.c.symbolIsValue(s) {
						sourceProp = s
					} else {
						sourceProp = r.c.getNamesakeOfGlobalFallback(apparentSource, srcResolved, targetProp)
					}
				} else {
					sourceProp = r.c.getNamesakeOfGlobalFallback(apparentSource, srcResolved, targetProp)
				}
			} else {
				sourceProp = r.c.getNamesakeOfApparentType(apparentSource, targetProp)
			}""")
    ch.sub("""func (c *Checker) getPermissiveInstantiation(t *Type) *Type {
	if t.flags&(TypeFlagsPrimitive|TypeFlagsAnyOrUnknown|TypeFlagsNever) != 0 {
		return t
	}""", """func (c *Checker) getPermissiveInstantiation(t *Type) *Type {
	if t.flags&(TypeFlagsPrimitive|TypeFlagsAnyOrUnknown|TypeFlagsNever) != 0 {
		return t
	}
	if t.flags&TypeFlagsConditional == 0 && !c.couldContainTypeVariablesWorker(t) && (t.alias == nil || len(t.alias.typeArguments) == 0) {
		return t
	}""")
    ch.sub("""func (c *Checker) getRestrictiveInstantiation(t *Type) *Type {
	if t.flags&(TypeFlagsPrimitive|TypeFlagsAnyOrUnknown|TypeFlagsNever) != 0 {
		return t
	}""", """func (c *Checker) getRestrictiveInstantiation(t *Type) *Type {
	if t.flags&(TypeFlagsPrimitive|TypeFlagsAnyOrUnknown|TypeFlagsNever) != 0 {
		return t
	}
	if t.flags&TypeFlagsConditional == 0 && !c.couldContainTypeVariablesWorker(t) && (t.alias == nil || len(t.alias.typeArguments) == 0) {
		return t
	}""")
    ch.sub("""	if IsTypeAny(t) {
		return nil
	}
	key := CachedTypeKey{kind: CachedTypeKindPromisedTypeOfPromise, typeId: t.id}
	if cached := c.getCachedType(key); cached != nil {
		return cached
	}
	if c.isReferenceToType(t, c.getGlobalPromiseType()) {""", """	if IsTypeAny(t) {
		return nil
	}
	if t.objectFlags&ObjectFlagsReference != 0 && c.isReferenceToType(t, c.getGlobalPromiseType()) {
		return c.getTypeArguments(t)[0]
	}
	key := CachedTypeKey{kind: CachedTypeKindPromisedTypeOfPromise, typeId: t.id}
	if cached := c.getCachedType(key); cached != nil {
		return cached
	}
	if c.isReferenceToType(t, c.getGlobalPromiseType()) {""")
    # Wave 7G: skip suggestion-only Phase 2 JSDoc parsing, skip symbolReferenceLinks when unused checks are off,
    # pool scratch InferenceInfo slices in getConditionalType, and devirtualize invokeOnce with inline visited reached.
    files["checker/jsdoc.go"].sub("""func (c *Checker) checkUnmatchedJSDocParameters(node *ast.Node) {
	var jsdocParameters []*ast.Node""", """func (c *Checker) checkUnmatchedJSDocParameters(node *ast.Node) {
	if !ast.IsInJSFile(node) {
		return
	}
	var jsdocParameters []*ast.Node""")
    ch.sub("""		CheckSymbol:                      c.checkResolvedSymbol,
		SymbolReferenced:                 c.symbolReferenced,""", """		CheckSymbol:                      c.checkResolvedSymbol,
		SymbolReferenced:                 core.IfElse(c.compilerOptions.NoUnusedLocals.IsTrue() || c.compilerOptions.NoUnusedParameters.IsTrue(), c.symbolReferenced, nil),""")
    ch.sub("""		c.renamedBindingElementsInTypes = nil""", """		c.renamedBindingElementsInTypes = nil
		if !c.compilerOptions.NoUnusedLocals.IsTrue() && !c.compilerOptions.NoUnusedParameters.IsTrue() {
			c.nameResolver.SymbolReferenced = nil
		}""")
    ch.sub("""			c.renamedBindingElementsInTypes = append(c.renamedBindingElementsInTypes, node)""", """			c.renamedBindingElementsInTypes = append(c.renamedBindingElementsInTypes, node)
			c.nameResolver.SymbolReferenced = c.symbolReferenced""")
    ch.sub("""func (c *Checker) markPropertyAsReferenced(prop *ast.Symbol, nodeForCheckWriteOnly *ast.Node, isSelfTypeAccess bool) {
	if prop.Flags()&ast.SymbolFlagsClassMember == 0 || prop.ValueDeclaration() == nil {""", """func (c *Checker) markPropertyAsReferenced(prop *ast.Symbol, nodeForCheckWriteOnly *ast.Node, isSelfTypeAccess bool) {
	if !c.compilerOptions.NoUnusedLocals.IsTrue() && !c.compilerOptions.NoUnusedParameters.IsTrue() {
		return
	}
	if prop.Flags()&ast.SymbolFlagsClassMember == 0 || prop.ValueDeclaration() == nil {""")
    ch.sub("""func (c *Checker) registerForUnusedIdentifiersCheck(node *ast.Node) {
	sourceFile := ast.GetSourceFileOfNode(node)""", """func (c *Checker) registerForUnusedIdentifiersCheck(node *ast.Node) {
	if !c.compilerOptions.NoUnusedLocals.IsTrue() && !c.compilerOptions.NoUnusedParameters.IsTrue() {
		return
	}
	sourceFile := ast.GetSourceFileOfNode(node)""")
    files["checker/types.go"].sub("""type ConditionalRoot struct {
	node                *ast.ConditionalTypeNode
	checkType           *Type
	extendsType         *Type
	isDistributive      bool
	inferTypeParameters []*Type""", """type ConditionalRoot struct {
	node                  *ast.ConditionalTypeNode
	checkType             *Type
	extendsType           *Type
	isDistributive        bool
	inferConstraintsState uint8
	distributionDependent uint8
	unknownMapper         *TypeMapper
	inferTypeParameters   []*Type""")
    ch.sub("	freeinferenceState                          *InferenceState\n",
           "	freeinferenceState                          *InferenceState\n	freeCondInfs                                [][]*InferenceInfo\n")
    ch.sub("""		if len(root.inferTypeParameters) != 0 {
			// When we're looking at making an inference for an infer type, when we get its constraint, it'll automagically be
			// instantiated with the context, so it doesn't need the mapper for the inference context - however the constraint
			// may refer to another _root_, _uncloned_ `infer` type parameter [1], or to something mapped by `mapper` [2].
			// [1] Eg, if we have `Foo<T, U extends T>` and `Foo<number, infer B>` - `B` is constrained to `T`, which, in turn, has been instantiated
			// as `number`
			// Conversely, if we have `Foo<infer A, infer B>`, `B` is still constrained to `T` and `T` is instantiated as `A`
			// [2] Eg, if we have `Foo<T, U extends T>` and `Foo<Q, infer B>` where `Q` is mapped by `mapper` into `number` - `B` is constrained to `T`
			// which is in turn instantiated as `Q`, which is in turn instantiated as `number`.
			// So we need to:
			//    * combine `context.nonFixingMapper` with `mapper` so their constraints can be instantiated in the context of `mapper` (otherwise they'd only get inference context information)
			//    * incorporate all of the component mappers into the combined mapper for the true and false members
			// This means we have two mappers that need applying:
			//    * The original `mapper` used to create this conditional
			//    * The mapper that maps the infer type parameter to its inference result (`context.mapper`)
			context := c.newInferenceContext(root.inferTypeParameters, nil /*signature*/, InferenceFlagsNone, nil)
			if mapper != nil {
				context.nonFixingMapper = c.combineTypeMappers(context.nonFixingMapper, mapper)
			}
			if !checkTypeDeferred {
				// We don't want inferences from constraints as they may cause us to eagerly resolve the
				// conditional type instead of deferring resolution. Also, we always want strict function
				// types rules (i.e. proper contravariance) for inferences.
				c.inferTypes(context.inferences, checkType, extendsType, InferencePriorityNoConstraints|InferencePriorityAlwaysStrict, false)
			}
			// It's possible for 'infer T' type parameters to be given uninstantiated constraints when the
			// those type parameters are used in type references (see getInferredTypeParameterConstraint). For
			// that reason we need context.mapper to be first in the combined mapper. See #42636 for examples.
			if mapper != nil {
				combinedMapper = c.combineTypeMappers(context.mapper, mapper)
			} else {
				combinedMapper = context.mapper
			}
		}""", """		if len(root.inferTypeParameters) != 0 {
			state := root.inferConstraintsState
			if state == 0 {
				inferBits := bitsOfAll(root.inferTypeParameters)
				hasAny := false
				hasSelf := false
				for _, tp := range root.inferTypeParameters {
					if constraint := c.getConstraintOfTypeParameter(tp); constraint != nil {
						hasAny = true
						v := c.variablesOf(constraint)
						if v == 0 || v&(inferBits|variablesAlias) != 0 {
							hasSelf = true
							break
						}
					}
				}
				if hasSelf {
					state = 1
				} else if !hasAny {
					state = 2
				} else {
					state = 3
				}
				root.inferConstraintsState = state
			}
			if state == 2 {
				var inferMapper *TypeMapper
				anyCand := false
				var infs []*InferenceInfo
				if !checkTypeDeferred {
					infs = c.getScratchCondInfs(root.inferTypeParameters)
					c.inferTypes(infs, checkType, extendsType, InferencePriorityNoConstraints|InferencePriorityAlwaysStrict, false)
					for _, info := range infs {
						if len(info.candidates) != 0 || len(info.contraCandidates) != 0 {
							anyCand = true
							break
						}
					}
				}
				if !anyCand {
					inferMapper = root.unknownMapper
					if inferMapper == nil {
						if len(root.inferTypeParameters) == 1 {
							tp0 := root.inferTypeParameters[0]
							if tp0 == c.errorType {
								inferMapper = newSimpleTypeMapper(tp0, tp0)
							} else {
								inferMapper = newSimpleTypeMapper(tp0, c.unknownType)
							}
						} else {
							hasErr := false
							for _, tp := range root.inferTypeParameters {
								if tp == c.errorType {
									hasErr = true
									break
								}
							}
							if !hasErr {
								inferMapper = newArrayToSingleTypeMapper(root.inferTypeParameters, c.unknownType)
							} else {
								ts := make([]*Type, len(root.inferTypeParameters))
								for i, tp := range root.inferTypeParameters {
									if tp == c.errorType {
										ts[i] = tp
									} else {
										ts[i] = c.unknownType
									}
								}
								inferMapper = newTypeMapper(root.inferTypeParameters, ts)
							}
						}
						inferMapper = words.Publish(&root.unknownMapper, inferMapper)
					}
				} else if len(infs) == 1 {
					inferMapper = newSimpleTypeMapper(root.inferTypeParameters[0], c.getCondInferredType(infs[0]))
				} else {
					ts := make([]*Type, len(infs))
					for i, info := range infs {
						ts[i] = c.getCondInferredType(info)
					}
					inferMapper = newTypeMapper(root.inferTypeParameters, ts)
				}
				if infs != nil {
					c.putScratchCondInfs(infs)
				}
				if mapper != nil {
					combinedMapper = c.combineTypeMappers(inferMapper, mapper)
				} else {
					combinedMapper = inferMapper
				}
			} else if state == 3 {
				var infs []*InferenceInfo
				if !checkTypeDeferred {
					infs = c.getScratchCondInfs(root.inferTypeParameters)
					c.inferTypes(infs, checkType, extendsType, InferencePriorityNoConstraints|InferencePriorityAlwaysStrict, false)
				}
				n := len(root.inferTypeParameters)
				var inferMapper *TypeMapper
				if n == 1 {
					tp := root.inferTypeParameters[0]
					var info *InferenceInfo
					if infs != nil {
						info = infs[0]
					}
					inferMapper = newSimpleTypeMapper(tp, c.resolveCondConstrainedInfer(tp, info, mapper))
				} else {
					ts := make([]*Type, n)
					for i, tp := range root.inferTypeParameters {
						var info *InferenceInfo
						if infs != nil {
							info = infs[i]
						}
						ts[i] = c.resolveCondConstrainedInfer(tp, info, mapper)
					}
					inferMapper = newTypeMapper(root.inferTypeParameters, ts)
				}
				if infs != nil {
					c.putScratchCondInfs(infs)
				}
				if mapper != nil {
					combinedMapper = c.combineTypeMappers(inferMapper, mapper)
				} else {
					combinedMapper = inferMapper
				}
			} else {
				context := c.newInferenceContext(root.inferTypeParameters, nil /*signature*/, InferenceFlagsNone, nil)
				if mapper != nil {
					context.nonFixingMapper = c.combineTypeMappers(context.nonFixingMapper, mapper)
				}
				if !checkTypeDeferred {
					c.inferTypes(context.inferences, checkType, extendsType, InferencePriorityNoConstraints|InferencePriorityAlwaysStrict, false)
				}
				if mapper != nil {
					combinedMapper = c.combineTypeMappers(context.mapper, mapper)
				} else {
					combinedMapper = context.mapper
				}
			}
		}""")
    ch.text += """
func (c *Checker) resolveCondConstrainedInfer(tp *Type, info *InferenceInfo, mapper *TypeMapper) *Type {
	if tp == c.errorType {
		return tp
	}
	var inferredType *Type
	if info != nil {
		if n := len(info.candidates); n != 0 {
			if n == 1 {
				inferredType = info.candidates[0]
			} else {
				inferredType = c.getUnionTypeEx(info.candidates, UnionReductionSubtype, nil, nil)
			}
		} else if n := len(info.contraCandidates); n != 0 {
			if n == 1 {
				inferredType = info.contraCandidates[0]
			} else {
				inferredType = c.getIntersectionType(info.contraCandidates)
			}
		}
	}
	constraint := c.getConstraintOfTypeParameter(tp)
	if constraint != nil {
		instantiatedConstraint := c.instantiateType(constraint, mapper)
		if inferredType != nil {
			constraintWithThis := c.getTypeWithThisArgument(instantiatedConstraint, inferredType, false)
			if c.compareTypesAssignableWorker(inferredType, constraintWithThis, false) == TernaryFalse {
				inferredType = nil
			}
		}
		if inferredType == nil {
			return instantiatedConstraint
		}
		return inferredType
	}
	if inferredType == nil {
		return c.unknownType
	}
	return inferredType
}
func (c *Checker) getScratchCondInfs(typeParameters []*Type) []*InferenceInfo {
	n := len(typeParameters)
	var infs []*InferenceInfo
	if l := len(c.freeCondInfs); l > 0 {
		infs = c.freeCondInfs[l-1]
		c.freeCondInfs[l-1] = nil
		c.freeCondInfs = c.freeCondInfs[:l-1]
	}
	if cap(infs) < n {
		buf := make([]InferenceInfo, n)
		infs = make([]*InferenceInfo, n)
		for i := range n {
			infs[i] = &buf[i]
		}
	} else {
		infs = infs[:n]
	}
	for i, tp := range typeParameters {
		*infs[i] = InferenceInfo{typeParameter: tp, priority: InferencePriorityMaxValue, topLevel: true, impliedArity: -1}
	}
	return infs
}

func (c *Checker) putScratchCondInfs(infs []*InferenceInfo) {
	if len(c.freeCondInfs) < 16 {
		c.freeCondInfs = append(c.freeCondInfs, infs[:cap(infs)])
	}
}

func (c *Checker) getCondInferredType(info *InferenceInfo) *Type {
	if info.typeParameter == c.errorType {
		return info.typeParameter
	}
	if n := len(info.candidates); n != 0 {
		if n == 1 {
			return info.candidates[0]
		}
		return c.getUnionTypeEx(info.candidates, UnionReductionSubtype, nil, nil)
	}
	if n := len(info.contraCandidates); n != 0 {
		if n == 1 {
			return info.contraCandidates[0]
		}
		return c.getIntersectionType(info.contraCandidates)
	}
	return c.unknownType
}
"""
    files["checker/clearablemap.go"].text += """
func (m *clearableMap[V]) setSlot(key CacheHashKey, value V) int {
	if (m.count+1)*4 > len(m.entries)*3 {
		m.grow()
	}
	entries := m.entries
	gen := m.generation
	mask := len(entries) - 1
	for i := int(((key.Lo ^ key.Hi) * 0x9e3779b97f4a7c15) >> m.shift); ; i = (i + 1) & mask {
		e := &entries[i]
		if e.generation != gen {
			e.key = key
			e.value = value
			e.generation = gen
			m.count++
			return i
		}
		if e.key.Lo == key.Lo && e.key.Hi == key.Hi {
			e.value = value
			return i
		}
	}
}
"""
    inf = files["checker/inference.go"]
    inf.sub("	visited           clearableMap[InferencePriority]\n",
            "	visited           clearableMap[visitedInference]\n")
    inf.sub("c.invokeOnce(n, source, target, (*Checker).inferFromAliasTypeArguments)", "c.invokeOnce(n, source, target, inferActionAlias)")
    inf.sub("c.invokeOnce(n, source, target, (*Checker).inferFromReferenceTypeArguments)", "c.invokeOnce(n, source, target, inferActionReference)")
    inf.sub("c.invokeOnce(n, source, target, (*Checker).inferToConditionalType)", "c.invokeOnce(n, source, target, inferActionConditional)")
    inf.sub("c.invokeOnce(n, source, target, (*Checker).inferFromGenericMappedTypes)", "c.invokeOnce(n, source, target, inferActionMapped)")
    inf.sub("c.invokeOnce(n, source, target, (*Checker).inferFromObjectTypes)", "c.invokeOnce(n, source, target, inferActionObject)")
    inf.sub("func (c *Checker) invokeOnce(n *InferenceState, source *Type, target *Type, action func(c *Checker, n *InferenceState, source *Type, target *Type)) {",
            "func (c *Checker) invokeOnce(n *InferenceState, source *Type, target *Type, action uint8) {")
    inf.body("Checker.invokeOnce", """	lo := uint64(source.id)<<32 | uint64(target.id)
	hi := uint64(uint32(n.priority))<<2 | uint64(core.IfElse(n.contravariant, 2, 0)) | uint64(core.IfElse(n.bivariant, 1, 0))
	key := CacheHashKey{Lo: lo, Hi: hi}
	if n.visited.count != 0 {
		if n.visited.count > 8 || n.visitedMask&(uint64(1)<<(((lo^hi)*0x9e3779b97f4a7c15)>>58)) != 0 {
			if entry, ok := n.visited.get(key); ok {
				n.reached |= entry.reached
				n.inferencePriority = min(n.inferencePriority, entry.status)
				return
			}
		}
	}
	noConstraints := n.priority&InferencePriorityNoConstraints != 0
	if n.propagationType == nil && n.expandingFlags == 0 {
		if reached, ok := c.getFruitless(uint32(source.id), uint32(target.id), noConstraints); ok && reached&n.wanted == 0 {
			n.reached |= reached
			return
		}
	}
	c.invokeOnceSlow(n, source, target, action, key, noConstraints)""")
    inf.text += """
func (c *Checker) invokeOnceSlow(n *InferenceState, source *Type, target *Type, action uint8, key CacheHashKey, noConstraints bool) {
	saveReached := n.reached
	n.reached = 0
	circularities := c.circularities
	slot := n.visited.setSlot(key, visitedInference{status: InferencePriorityCircularity, reached: variableBits})
	if n.visited.count <= 8 {
		n.visitedMask |= uint64(1) << (((key.Lo ^ key.Hi) * 0x9e3779b97f4a7c15) >> 58)
	}
	capBefore := len(n.visited.entries)
	saveInferencePriority := n.inferencePriority
	n.inferencePriority = InferencePriorityMaxValue
	saveExpandingFlags := n.expandingFlags
	n.sourceStack = append(n.sourceStack, source)
	n.targetStack = append(n.targetStack, target)
	if n.expandingFlags&ExpandingFlagsSource == 0 && len(n.sourceStack) >= 2 && c.isDeeplyNestedType(source, n.sourceStack, 2, &n.sourceIds) {
		n.expandingFlags |= ExpandingFlagsSource
	}
	if n.expandingFlags&ExpandingFlagsTarget == 0 && len(n.targetStack) >= 2 && c.isDeeplyNestedType(target, n.targetStack, 2, &n.targetIds) {
		n.expandingFlags |= ExpandingFlagsTarget
	}
	if n.expandingFlags != ExpandingFlagsBoth {
		switch action {
		case inferActionAlias:
			c.inferFromAliasTypeArguments(n, source, target)
		case inferActionReference:
			c.inferFromReferenceTypeArguments(n, source, target)
		case inferActionConditional:
			c.inferToConditionalType(n, source, target)
		case inferActionMapped:
			c.inferFromGenericMappedTypes(n, source, target)
		default:
			c.inferFromObjectTypes(n, source, target)
		}
	} else {
		n.inferencePriority = InferencePriorityCircularity
	}
	n.targetStack = n.targetStack[:len(n.targetStack)-1]
	n.sourceStack = n.sourceStack[:len(n.sourceStack)-1]
	if len(n.sourceIds) > len(n.sourceStack) {
		n.sourceIds = n.sourceIds[:len(n.sourceStack)]
	}
	if len(n.targetIds) > len(n.targetStack) {
		n.targetIds = n.targetIds[:len(n.targetStack)]
	}
	n.expandingFlags = saveExpandingFlags
	storedReached := variableBits
	if n.inferencePriority == InferencePriorityMaxValue && n.propagationType == nil && circularities == c.circularities {
		c.setFruitless(uint32(source.id), uint32(target.id), noConstraints, n.reached)
		storedReached = n.reached
	}
	if len(n.visited.entries) == capBefore {
		n.visited.entries[slot].value = visitedInference{status: n.inferencePriority, reached: storedReached}
	} else {
		n.visited.set(key, visitedInference{status: n.inferencePriority, reached: storedReached})
	}
	n.reached |= saveReached
	n.inferencePriority = min(n.inferencePriority, saveInferencePriority)
}
"""
    inf.text += """
type visitedInference struct {
	status  InferencePriority
	reached uint32
}

const (
	inferActionAlias uint8 = iota
	inferActionReference
	inferActionConditional
	inferActionMapped
	inferActionObject
)
"""
    # Wave 9B+9C: keep checkExpressionEx cold-call out-of-line for PGO and single-hash getPropertyOfApparentType.
    ch.sub("""	uninstantiatedType := c.checkExpressionWorker(node, checkMode)
	t := c.instantiateTypeWithSingleGenericCallSignature(node, uninstantiatedType, checkMode)
	if isConstEnumObjectType(t) {
		c.checkConstEnumAccess(node, t)
	}""", """	uninstantiatedType := c.checkExpressionWorker(node, checkMode)
	t := uninstantiatedType
	if checkMode&(CheckModeInferential|CheckModeSkipGenericFunctions) != 0 && uninstantiatedType.flags&TypeFlagsObject != 0 {
		t = c.instantiateTypeWithSingleGenericCallSignature(node, uninstantiatedType, checkMode)
	}
	if t.flags&TypeFlagsObject != 0 && isConstEnumObjectType(t) {
		c.checkConstEnumAccess(node, t)
	}""")
    ch.sub("""		resolved := c.resolveStructuredTypeMembers(t)
		symbol := resolved.getMember(name)
		if symbol != nil {
			if !includeTypeOnlyMembers && t.symbol != nil && t.symbol.Flags()&ast.SymbolFlagsValueModule != 0 && c.typeOnlyExportsOf(t.symbol)[name] != nil {
				// If this is the type of a module, `resolved.members.get(name)` might have effectively skipped over
				// an `export type * from './foo'`, leaving `symbolIsValue` unable to see that the symbol is being
				// viewed through a type-only export.
				return nil
			}
			if c.symbolIsValueEx(symbol, includeTypeOnlyMembers) {
				return symbol
			}
		}
		if skipObjectFunctionPropertyAugment {
			return nil
		}
		var functionType *Type
		switch {
		case t == c.anyFunctionType:
			functionType = c.globalFunctionType
		case len(resolved.CallSignatures()) != 0:
			functionType = c.globalCallableFunctionType
		case len(resolved.ConstructSignatures()) != 0:
			functionType = c.globalNewableFunctionType
		}
		if functionType != nil {
			symbol = c.getPropertyOfObjectType(functionType, name)
			if symbol != nil {
				return symbol
			}
		}
		return c.getPropertyOfObjectType(c.globalObjectType, name)""", """		resolved := c.resolveStructuredTypeMembers(t)
		nameHash := ast.HashKey(name)
		symbol := resolved.getMemberHashed(name, nameHash)
		if symbol != nil {
			if !includeTypeOnlyMembers && t.symbol != nil && t.symbol.Flags()&ast.SymbolFlagsValueModule != 0 && c.typeOnlyExportsOf(t.symbol)[name] != nil {
				return nil
			}
			if c.symbolIsValueEx(symbol, includeTypeOnlyMembers) {
				return symbol
			}
		}
		if skipObjectFunctionPropertyAugment {
			return nil
		}
		var functionType *Type
		switch {
		case t == c.anyFunctionType:
			functionType = c.globalFunctionType
		case len(resolved.CallSignatures()) != 0:
			functionType = c.globalCallableFunctionType
		case len(resolved.ConstructSignatures()) != 0:
			functionType = c.globalNewableFunctionType
		}
		if functionType != nil {
			symbol = c.getPropertyOfObjectTypeHashed(functionType, name, nameHash)
			if symbol != nil {
				return symbol
			}
		}
		return c.getPropertyOfObjectTypeHashed(c.globalObjectType, name, nameHash)""")
    ch.text += """
func (c *Checker) getPropertyOfObjectTypeHashed(t *Type, name string, hash uint32) *ast.Symbol {
	if t.flags&TypeFlagsObject != 0 {
		resolved := c.resolveStructuredTypeMembers(t)
		symbol := resolved.getMemberHashed(name, hash)
		if symbol != nil && c.symbolIsValue(symbol) {
			return symbol
		}
	}
	return nil
}

func (c *Checker) getUnionOfUnionWithAlias(types []*Type, t0, t1 *Type, unionReduction UnionReduction, alias *TypeAlias) *Type {
	id1 := t0.id
	id2 := t1.id
	if id1 > id2 {
		id1, id2 = id2, id1
	}
	key := UnionOfUnionKey{id1: id1, id2: id2, r: unionReduction, a: getAliasKey(alias)}
	t := c.unionOfUnionTypes[key]
	if t == nil {
		t = c.getUnionTypeWorker(types, unionReduction, alias, nil /*origin*/)
		c.unionOfUnionTypes[key] = t
	}
	return t
}

func (c *Checker) getUnionType2(t0, t1 *Type) *Type {
	return c.getUnionType2Ex(t0, t1, UnionReductionLiteral)
}

func (c *Checker) getUnionType2Ex(t0, t1 *Type, unionReduction UnionReduction) *Type {
	f0, f1 := t0.flags, t1.flags
	if (f0|f1)&TypeFlagsUnion != 0 {
		id1, id2 := uint32(t0.id), uint32(t1.id)
		if id1 > id2 {
			id1, id2 = id2, id1
		}
		q := pairKey(answersUnionPair+uint32(unionReduction), id1, id2)
		mkHi := uint64(q.tag) | 1<<63
		memo := &c.memos.unions[q.low&(1<<memoBits-1)]
		if memo.key.Lo == q.low && memo.key.Hi == mkHi && memo.t != nil {
			return memo.t
		}
		if t := words.At[Type](c.answers.find(q)); t != nil {
			memo.key.Hi = mkHi
			memo.key.Lo = q.low
			memo.t = t
			return t
		}
		t := c.getUnionTypeWorker([]*Type{t0, t1}, unionReduction, nil, nil)
		if t != c.errorType {
			c.answers.set(q, words.Of(t))
			memo.key.Hi = mkHi
			memo.key.Lo = q.low
			memo.t = t
		}
		return t
	}
	if t0 == t1 {
		if f0&(TypeFlagsAny|TypeFlagsNever|TypeFlagsIntersection) == 0 && (c.strictNullChecks || f0&TypeFlagsNullable == 0) {
			return t0
		}
	} else if c.strictNullChecks && unionReduction != UnionReductionSubtype {
		f := f0 | f1
		const fastSkip = TypeFlagsNever | TypeFlagsAnyOrUnknown | TypeFlagsIntersection | TypeFlagsTemplateLiteral | TypeFlagsStringMapping
		if f&fastSkip == 0 && (f0&TypeFlagsUndefined == 0 || f1&TypeFlagsUndefined == 0) {
			reducible := false
			if unionReduction != UnionReductionNone && f&(TypeFlagsEnum|TypeFlagsLiteral|TypeFlagsUniqueESSymbol) != 0 {
				if f&(TypeFlagsString|TypeFlagsNumber|TypeFlagsBigInt|TypeFlagsESSymbol) != 0 {
					reducible = true
				} else if f0&TypeFlagsLiteral != 0 && f1&TypeFlagsLiteral != 0 &&
					(isFreshLiteralType(t0) && t0.AsLiteralType().regularType == t1 || isFreshLiteralType(t1) && t1.AsLiteralType().regularType == t0) {
					reducible = true
				}
			}
			if !reducible {
				a, b := t0, t1
				if CompareTypes(a, b) > 0 {
					a, b = b, a
				}
				key := typeListKey2(a, b)
				memo := &c.memos.unions[key.Lo&(1<<memoBits-1)]
				if memo.key.Lo == key.Lo && memo.key.Hi == key.Hi && memo.t != nil {
					return memo.t
				}
				if t := c.getInstantiation(answersUnion, key); t != nil {
					memo.key.Hi = key.Hi
					memo.key.Lo = key.Lo
					memo.t = t
					return t
				}
				objectFlags := ObjectFlagsNone
				if f&(TypeFlagsNotPrimitiveUnion|TypeFlagsInstantiable) == 0 {
					objectFlags = ObjectFlagsPrimitiveUnion
				}
				var prop ObjectFlags
				if a.flags&TypeFlagsNullable == 0 {
					prop |= a.objectFlags
				}
				if b.flags&TypeFlagsNullable == 0 {
					prop |= b.objectFlags
				}
				t := c.newUnionType2(objectFlags|(prop&ObjectFlagsPropagatingFlags), a, b)
				if a.flags&TypeFlagsBooleanLiteral != 0 && b.flags&TypeFlagsBooleanLiteral != 0 {
					t.flags |= TypeFlagsBoolean
				}
				t = c.addInstantiation(answersUnion, key, t)
				memo.key.Hi = key.Hi
				memo.key.Lo = key.Lo
				memo.t = t
				return t
			}
		}
	}
	return c.getUnionTypeOnce([]*Type{t0, t1}, unionReduction, nil)
}

func (c *Checker) mapConditionalUnion(t *Type, root *ConditionalRoot, checkType *Type, newMapper *TypeMapper, forConstraint bool, alias *TypeAlias) *Type {
	if t.flags&TypeFlagsNever != 0 {
		return t
	}
	if t.flags&TypeFlagsUnion == 0 {
		return c.getConditionalType(root, prependTypeMapping(checkType, t, newMapper), forConstraint, nil)
	}
	if alias != nil {
		src := t.Types()
		mapped := make([]*Type, len(src))
		for i, s := range src {
			mapped[i] = c.getConditionalType(root, prependTypeMapping(checkType, s, newMapper), forConstraint, nil)
		}
		return c.getUnionTypeEx(mapped, UnionReductionLiteral, alias, nil)
	}
	u := t.AsUnionType()
	types := u.types
	if u.origin != nil && u.origin.flags&TypeFlagsUnion != 0 {
		types = u.origin.Types()
	}
	if !forConstraint && len(types) >= tagMemoMinMembers {
		if res, ok := c.mapConditionalUnionTagged(t, types, root, checkType, newMapper); ok {
			return res
		}
	}
	var set *temporaryTypeSet
	var mappedTypes []*Type
	var changed bool
	for i, s := range types {
		var mapped *Type
		if s.flags&TypeFlagsUnion != 0 {
			mapped = c.mapConditionalUnion(s, root, checkType, newMapper, forConstraint, nil)
		} else {
			mapped = c.getConditionalType(root, prependTypeMapping(checkType, s, newMapper), forConstraint, nil)
		}
		if mapped != s && !changed {
			changed = true
			set = c.getTemporaryTypeSet()
			mappedTypes = set.values[:0]
			mappedTypes = append(mappedTypes, types[:i]...)
		}
		if changed && mapped != nil {
			mappedTypes = append(mappedTypes, mapped)
		}
	}
	if changed {
		set.values = mappedTypes
		var res *Type
		if len(mappedTypes) != 0 {
			res = c.getUnionTypeEx(mappedTypes, UnionReductionLiteral, nil, nil)
		}
		c.releaseTemporaryTypeSet(set)
		return res
	}
	return t
}

func (c *Checker) getConditionalTypeInstantiationMiss(root *ConditionalRoot, typeArguments []*Type, a0, a1, a2, a3 *Type, nParams int, forConstraint bool, alias *TypeAlias, keyLo, keyHi uint64) *Type {
	outerParams := root.outerTypeParameters
	var newMapper *TypeMapper
	if nParams == 1 {
		newMapper = newSimpleTypeMapper(outerParams[0], a0)
	} else {
		if nParams <= 4 {
			switch nParams {
			case 2:
				typeArguments = []*Type{a0, a1}
			case 3:
				typeArguments = []*Type{a0, a1, a2}
			default:
				typeArguments = []*Type{a0, a1, a2, a3}
			}
		}
		newMapper = newTypeMapper(outerParams, typeArguments)
	}
	checkType := root.checkType
	var distributionType *Type
	if root.isDistributive {
		distributionType = c.getReducedType(getMappedType(checkType, newMapper))
	}
	var result *Type
	if distributionType != nil && checkType != distributionType && distributionType.flags&(TypeFlagsUnion|TypeFlagsNever) != 0 {
		result = c.mapConditionalUnion(distributionType, root, checkType, newMapper, forConstraint, alias)
	} else {
		result = c.getConditionalType(root, newMapper, forConstraint, alias)
	}
	c.setInstantiation(words.Of(root), CacheHashKey{Hi: keyHi, Lo: keyLo}, result)
	return result
}
"""
    # Zero-alloc 1..4 outerTypeParameters fast path for getConditionalTypeInstantiation & getMappedTypeConstituentInstantiation (no shadow stack).
    ch.body("Checker.getConditionalTypeInstantiation", """	root := t.AsConditionalType().root
	nParams := len(root.outerTypeParameters)
	if nParams == 0 {
		return t
	}
	if nParams > 4 {
		return c.getConditionalTypeInstantiationManySlow(root, mapper, forConstraint, alias)
	}
	p0 := root.outerTypeParameters[0]
	var p1, p2, p3 *Type
	if nParams > 1 {
		p1 = root.outerTypeParameters[1]
	}
	if nParams > 2 {
		p2 = root.outerTypeParameters[2]
	}
	if nParams > 3 {
		p3 = root.outerTypeParameters[3]
	}
	a0 := mapper.Map(p0)
	var a1, a2, a3 *Type
	if nParams > 1 {
		a1 = mapper.Map(p1)
	}
	if nParams > 2 {
		a2 = mapper.Map(p2)
	}
	if nParams > 3 {
		a3 = mapper.Map(p3)
	}
	var keyHi, keyLo uint64
	if alias == nil {
		switch nParams {
		case 1:
			keyHi, keyLo = typeListKey1Parts(a0)
		case 2:
			keyHi, keyLo = typeListKey2Parts(a0, a1)
		case 3:
			keyHi, keyLo = typeListKey3Parts(a0, a1, a2)
		default:
			keyHi, keyLo = typeListKey4Parts(a0, a1, a2, a3)
		}
		if forConstraint {
			keyLo ^= 0x94d049bb133111eb
			keyHi ^= 0x55555555
		}
	} else {
		keyHi, keyLo = typeListAliasKeyPartsSlow(nParams, a0, a1, a2, a3, alias, forConstraint)
	}
	if result := c.getInstantiationParts(words.Of(root), keyHi, keyLo); result != nil {
		return result
	}
	return c.getConditionalTypeInstantiationMiss(root, nil, a0, a1, a2, a3, nParams, forConstraint, alias, keyLo, keyHi)""")
    ch.body("Checker.getMappedTypeConstituentInstantiation", """	mapper := prependTypeMapping(typeVariable, s, m)
	if mapper.Map(typeVariable) != s {
		return c.instantiateAnonymousType(t, mapper, nil)
	}
	alias := c.instantiateTypeAlias(t.alias, mapper)
	nParams := len(typeParameters)
	var keyHi, keyLo uint64
	if alias == nil && nParams >= 1 && nParams <= 4 {
		a0 := mapper.Map(typeParameters[0])
		switch nParams {
		case 1:
			keyHi, keyLo = typeListKey1Parts(a0)
		case 2:
			keyHi, keyLo = typeListKey2Parts(a0, mapper.Map(typeParameters[1]))
		case 3:
			keyHi, keyLo = typeListKey3Parts(a0, mapper.Map(typeParameters[1]), mapper.Map(typeParameters[2]))
		default:
			keyHi, keyLo = typeListKey4Parts(a0, mapper.Map(typeParameters[1]), mapper.Map(typeParameters[2]), mapper.Map(typeParameters[3]))
		}
	} else {
		keyHi, keyLo = c.getMappedTypeConstituentKeySlow(typeParameters, mapper, alias)
	}
	data := t.AsObjectType()
	result := c.getInstantiationParts(words.Of(data), keyHi, keyLo)
	if result == nil {
		result = c.instantiateAnonymousType(t, mapper, alias)
		c.setInstantiationParts(words.Of(data), keyHi, keyLo, result)
	}
	return result""")
    # Zero-alloc 2-element union instantiation in instantiateTypeWorker.
    ch.sub("""		types := source.Types()
		newTypes := c.instantiateTypes(types, m)
		if core.Same(newTypes, types) && alias.Symbol() == t.alias.Symbol() {
			return t
		}""", """		types := source.Types()
		if len(types) == 2 && source.flags&TypeFlagsUnion != 0 && alias == nil && t.alias == nil {
			a0 := c.instantiateType(types[0], m)
			a1 := c.instantiateType(types[1], m)
			if a0 == types[0] && a1 == types[1] {
				return t
			}
			return c.getUnionType2Ex(a0, a1, UnionReductionLiteral)
		}
		newTypes := c.instantiateTypes(types, m)
		if core.Same(newTypes, types) && alias.Symbol() == t.alias.Symbol() {
			return t
		}""")
    # Rewrite hot 2-element getUnionType([]*Type{a, b}) calls to zero-alloc getUnionType2(a, b).
    for fname in ("checker/checker.go", "checker/flow.go", "checker/jsx.go", "checker/relater.go"):
        ft = files[fname].text
        def _rewrite_union2(src):
            out = []
            i = 0
            needle = "getUnionType([]*Type{"
            while True:
                j = src.find(needle, i)
                if j < 0:
                    out.append(src[i:])
                    return "".join(out)
                # Find matching `})`
                k = j + len(needle)
                depth = 1
                pdepth = 0
                commas = []
                ok = True
                while k < len(src) and depth > 0:
                    ch_k = src[k]
                    if ch_k == "{":
                        depth += 1
                    elif ch_k == "}":
                        depth -= 1
                    elif ch_k == "(":
                        pdepth += 1
                    elif ch_k == ")":
                        pdepth -= 1
                    elif ch_k == "," and depth == 1 and pdepth == 0:
                        commas.append(k)
                    elif ch_k == "\n":
                        ok = False
                        break
                    k += 1
                if ok and depth == 0 and len(commas) == 1 and k < len(src) and src[k] == ")":
                    a = src[j + len(needle):commas[0]].strip()
                    b = src[commas[0] + 1:k - 1].strip()
                    if a and b:
                        out.append(src[i:j])
                        out.append(f"getUnionType2({a}, {b})")
                        i = k + 1
                        continue
                out.append(src[i:j + len(needle)])
                i = j + len(needle)
        files[fname].text = _rewrite_union2(ft)
    # Wave 15: devirtualize inferFromMatchingTypes + eliminate slices/closures in inferToMultipleTypes.
    inf.sub("c.inferFromMatchingTypes(n, sourceTypes, target.Types(), (*Checker).isTypeOrBaseIdenticalTo, false /*sort*/)",
            "c.inferFromMatchingTypes(n, sourceTypes, target.Types(), inferMatchOrBase, false)")
    inf.sub("c.inferFromMatchingTypes(n, tempSources, tempTargets, (*Checker).isTypeCloselyMatchedBy, true /*sort*/)",
            "c.inferFromMatchingTypes(n, tempSources, tempTargets, inferMatchClosely, true)")
    inf.sub("c.inferFromMatchingTypes(n, sourceTypes, target.Types(), (*Checker).isTypeIdenticalTo, false /*sort*/)",
            "c.inferFromMatchingTypes(n, sourceTypes, target.Types(), inferMatchIdentical, false)")
    inf.sub("func (c *Checker) inferFromMatchingTypes(n *InferenceState, sources []*Type, targets []*Type, matches func(c *Checker, s *Type, t *Type) bool, sort bool) ([]*Type, []*Type) {",
            "func (c *Checker) inferFromMatchingTypes(n *InferenceState, sources []*Type, targets []*Type, matchKind uint8, sort bool) ([]*Type, []*Type) {")
    inf.body("Checker.inferFromMatchingTypes", """	var matchedSources []*Type
	var matchedTargets []*Type
	for _, t := range targets {
		for _, s := range sources {
			var ok bool
			switch matchKind {
			case inferMatchIdentical:
				ok = c.isTypeIdenticalTo(s, t)
			case inferMatchOrBase:
				ok = c.isTypeOrBaseIdenticalTo(s, t)
			default:
				ok = c.isTypeCloselyMatchedBy(s, t)
			}
			if ok {
				if !sort {
					c.inferFromTypes(n, s, t)
				}
				matchedSources = core.AppendIfUnique(matchedSources, s)
				matchedTargets = core.AppendIfUnique(matchedTargets, t)
			}
		}
	}
	if sort && len(matchedTargets) > 0 {
		if len(matchedTargets) > 1 {
			slices.SortFunc(matchedTargets, compareTypesAndDepth)
		}
		for _, t := range matchedTargets {
			for _, s := range matchedSources {
				var ok bool
				switch matchKind {
				case inferMatchIdentical:
					ok = c.isTypeIdenticalTo(s, t)
				case inferMatchOrBase:
					ok = c.isTypeOrBaseIdenticalTo(s, t)
				default:
					ok = c.isTypeCloselyMatchedBy(s, t)
				}
				if ok {
					c.inferFromTypes(n, s, t)
				}
			}
		}
	}
	if len(matchedSources) != 0 {
		if len(matchedSources) == len(sources) {
			sources = nil
		} else {
			rem := make([]*Type, 0, len(sources)-len(matchedSources))
			for _, s := range sources {
				if !slices.Contains(matchedSources, s) {
					rem = append(rem, s)
				}
			}
			sources = rem
		}
	}
	if len(matchedTargets) != 0 {
		if len(matchedTargets) == len(targets) {
			targets = nil
		} else {
			rem := make([]*Type, 0, len(targets)-len(matchedTargets))
			for _, t := range targets {
				if !slices.Contains(matchedTargets, t) {
					rem = append(rem, t)
				}
			}
			targets = rem
		}
	}
	return sources, targets""")
    inf.sub("""		var sources []*Type
		if source.flags&TypeFlagsUnion != 0 {
			sources = source.Types()
		} else {
			sources = []*Type{source}
		}
		matched := make([]bool, len(sources))
		inferenceCircularity := false
		// First infer to types that are not naked type variables. For each source type we
		// track whether inferences were made from that particular type to some target with
		// equal priority (i.e. of equal quality) to what we would infer for a naked type
		// parameter.
		for _, t := range targets {
			if getInferenceInfoForType(n, t) != nil {
				nakedTypeVariable = t
				typeVariableCount++
			} else {
				for i := range sources {
					saveInferencePriority := n.inferencePriority
					n.inferencePriority = InferencePriorityMaxValue
					c.inferFromTypes(n, sources[i], t)
					if n.inferencePriority == n.priority {
						matched[i] = true
					}
					inferenceCircularity = inferenceCircularity || n.inferencePriority == InferencePriorityCircularity
					n.inferencePriority = min(n.inferencePriority, saveInferencePriority)
				}
			}
		}
		if typeVariableCount == 0 {
			// If every target is an intersection of types containing a single naked type variable,
			// make a lower priority inference to that type variable. This handles inferring from
			// 'A | B' to 'T & (X | Y)' where we want to infer 'A | B' for T.
			intersectionTypeVariable := getSingleTypeVariableFromIntersectionTypes(n, targets)
			if intersectionTypeVariable != nil {
				c.inferWithPriority(n, source, intersectionTypeVariable, InferencePriorityNakedTypeVariable)
			}
			return
		}
		// If the target has a single naked type variable and no inference circularities were
		// encountered above (meaning we explored the types fully), create a union of the source
		// types from which no inferences have been made so far and infer from that union to the
		// naked type variable.
		if typeVariableCount == 1 && !inferenceCircularity {
			var unmatched []*Type
			for i, s := range sources {
				if !matched[i] {
					unmatched = append(unmatched, s)
				}
			}
			if len(unmatched) != 0 {
				c.inferFromTypes(n, c.getUnionType(unmatched), nakedTypeVariable)
				return
			}
		}""", """		var sources []*Type
		isUnionSource := source.flags&TypeFlagsUnion != 0
		if isUnionSource {
			sources = source.Types()
		}
		var matchedBits uint64
		var matchedBig []bool
		if isUnionSource && len(sources) > 64 {
			matchedBig = make([]bool, len(sources))
		}
		inferenceCircularity := false
		for _, t := range targets {
			if getInferenceInfoForType(n, t) != nil {
				nakedTypeVariable = t
				typeVariableCount++
			} else if isUnionSource {
				for i, s := range sources {
					saveInferencePriority := n.inferencePriority
					n.inferencePriority = InferencePriorityMaxValue
					c.inferFromTypes(n, s, t)
					if n.inferencePriority == n.priority {
						if matchedBig != nil {
							matchedBig[i] = true
						} else {
							matchedBits |= 1 << uint(i)
						}
					}
					inferenceCircularity = inferenceCircularity || n.inferencePriority == InferencePriorityCircularity
					n.inferencePriority = min(n.inferencePriority, saveInferencePriority)
				}
			} else {
				saveInferencePriority := n.inferencePriority
				n.inferencePriority = InferencePriorityMaxValue
				c.inferFromTypes(n, source, t)
				if n.inferencePriority == n.priority {
					matchedBits = 1
				}
				inferenceCircularity = inferenceCircularity || n.inferencePriority == InferencePriorityCircularity
				n.inferencePriority = min(n.inferencePriority, saveInferencePriority)
			}
		}
		if typeVariableCount == 0 {
			intersectionTypeVariable := getSingleTypeVariableFromIntersectionTypes(n, targets)
			if intersectionTypeVariable != nil {
				c.inferWithPriority(n, source, intersectionTypeVariable, InferencePriorityNakedTypeVariable)
			}
			return
		}
		if typeVariableCount == 1 && !inferenceCircularity {
			if !isUnionSource {
				if matchedBits == 0 {
					c.inferFromTypes(n, source, nakedTypeVariable)
					return
				}
			} else {
				var unmatched []*Type
				for i, s := range sources {
					isMatched := false
					if matchedBig != nil {
						isMatched = matchedBig[i]
					} else {
						isMatched = matchedBits&(1<<uint(i)) != 0
					}
					if !isMatched {
						unmatched = append(unmatched, s)
					}
				}
				if len(unmatched) != 0 {
					c.inferFromTypes(n, c.getUnionType(unmatched), nakedTypeVariable)
					return
				}
			}
		}""")
    inf.text += """
const (
	inferMatchIdentical uint8 = iota
	inferMatchOrBase
	inferMatchClosely
)
"""
    # Wave 16: Eliminate remaining hot shadow-stack triggers (recursiveTypeRelatedTo, getTypeAtFlowNode,
    # createUnionOrIntersectionProperty, getPropertyTypeForIndexType, structuredTypeRelatedToWorker,
    # getConditionalTypeInstantiation, getMappedTypeConstituentInstantiation) + fast-path FlowFlagsAssignment.
    rel = files["checker/relater.go"]
    fl = files["checker/flow.go"]
    ch.text += """
func (c *Checker) getConditionalTypeInstantiationManySlow(root *ConditionalRoot, mapper *TypeMapper, forConstraint bool, alias *TypeAlias) *Type {
	outerParams := root.outerTypeParameters
	nParams := len(outerParams)
	typeArguments := make([]*Type, nParams)
	for i, tp := range outerParams {
		typeArguments[i] = mapper.Map(tp)
	}
	k := getConditionalTypeKey(typeArguments, alias, forConstraint)
	if result := c.getInstantiationParts(words.Of(root), k.Hi, k.Lo); result != nil {
		return result
	}
	return c.getConditionalTypeInstantiationMiss(root, typeArguments, nil, nil, nil, nil, nParams, forConstraint, alias, k.Lo, k.Hi)
}

func (c *Checker) getMappedTypeConstituentKeySlow(typeParameters []*Type, mapper *TypeMapper, alias *TypeAlias) (uint64, uint64) {
	args := make([]*Type, len(typeParameters))
	for i, tp := range typeParameters {
		args[i] = mapper.Map(tp)
	}
	k := getTypeInstantiationKey(args, alias, false)
	return k.Hi, k.Lo
}

func getRelationKeyGenericSlow(source *Type, target *Type, intersectionState IntersectionState, ignoreConstraints bool) (uint64, uint64, bool) {
	b := newKey()
	b.writeByte('g')
	constrained := b.writeGenericTypeReferences(source, target, ignoreConstraints)
	b.writeUint32(uint32(intersectionState))
	k := b.hash()
	return k.Hi, k.Lo, constrained
}

func getRelationKeyParts(source *Type, target *Type, intersectionState IntersectionState, isIdentity bool, ignoreConstraints bool) (uint64, uint64, bool) {
	if isIdentity && source.id > target.id {
		source, target = target, source
	}
	if source.objectFlags&ObjectFlagsReference != 0 && target.objectFlags&ObjectFlagsReference != 0 &&
		isTypeReferenceWithGenericArguments(source) && isTypeReferenceWithGenericArguments(target) {
		return getRelationKeyGenericSlow(source, target, intersectionState, ignoreConstraints)
	}
	lo := (uint64(source.id)<<32 | uint64(target.id)) * 0x9e3779b97f4a7c15
	lo = (lo ^ lo>>32) * 0xbf58476d1ce4e5b9
	if intersectionState != 0 {
		lo ^= uint64(intersectionState) * 0xff51afd7ed558ccd
	}
	hi := uint64(source.id) ^ uint64(target.id)*0x85ebca6b ^ uint64(intersectionState)*0xc2b2ae35
	return hi, lo, false
}
"""
    # 1. Relater.recursiveTypeRelatedTo: bare zero-call cache-hit fast path (zero shadow stack, zero pushes).
    rel.body("Relater.recursiveTypeRelatedTo", """	if r.overflow {
		return TernaryFalse
	}
	if r.c.memos.tracing || (source.objectFlags&target.objectFlags&ObjectFlagsReference != 0 &&
		!(source.variables&variablesSeen != 0 && source.variables&variableBits == 0) &&
		!(target.variables&variablesSeen != 0 && target.variables&variableBits == 0)) {
		return r.recursiveTypeRelatedToSpecialSlow(source, target, reportErrors, intersectionState, recursionFlags)
	}
	s, t := source, target
	if r.relation == r.c.identityRelation && s.id > t.id {
		s, t = t, s
	}
	idLo := (uint64(s.id)<<32 | uint64(t.id)) * 0x9e3779b97f4a7c15
	idLo = (idLo ^ idLo>>32) * 0xbf58476d1ce4e5b9
	if intersectionState != 0 {
		idLo ^= uint64(intersectionState) * 0xff51afd7ed558ccd
	}
	idHi := uint64(s.id) ^ uint64(t.id)*0x85ebca6b ^ uint64(intersectionState)*0xc2b2ae35
	entry := r.c.getRelatedPartsDirect(r.relation, idHi, idLo)
	if entry == answerMiss {
		flags := uint32(intersectionState) | uint32(recursionFlags)<<8
		if reportErrors {
			flags |= 1 << 16
		}
		return r.recursiveTypeRelatedToProbeSlow(source, target, flags, idHi, idLo)
	}
	if entry != 0 {
		res := RelationComparisonResult(entry)
		if !(reportErrors && res&RelationComparisonResultFailed != 0 && res&RelationComparisonResultOverflow == 0) {
			r.c.reliabilityFlags |= res & (RelationComparisonResultReportsUnmeasurable | RelationComparisonResultReportsUnreliable)
			if !(reportErrors && res&RelationComparisonResultOverflow != 0) {
				if res&RelationComparisonResultSucceeded != 0 {
					return TernaryTrue
				}
				if len(r.sourceStack) < 2 || len(r.targetStack) < 2 {
					return TernaryFalse
				}
			}
			return r.recursiveTypeRelatedToHitSlow(source, target, reportErrors, recursionFlags, res)
		}
	}
	flags := uint32(intersectionState) | uint32(recursionFlags)<<8
	if reportErrors {
		flags |= 1 << 16
	}
	return r.recursiveTypeRelatedToSlow(source, target, flags, idHi, idLo)""")
    rel.text += """
func (r *Relater) recursiveTypeRelatedToProbeSlow(source *Type, target *Type, packed uint32, idHi, idLo uint64) Ternary {
	reportErrors := packed&(1<<16) != 0
	if entry := r.c.getRelatedParts(r.relation, idHi, idLo); entry != RelationComparisonResultNone {
		if !(reportErrors && entry&RelationComparisonResultFailed != 0 && entry&RelationComparisonResultOverflow == 0) {
			r.c.reliabilityFlags |= entry & (RelationComparisonResultReportsUnmeasurable | RelationComparisonResultReportsUnreliable)
			return r.recursiveTypeRelatedToHitSlow(source, target, reportErrors, RecursionFlags(packed>>8&0xff), entry)
		}
	}
	return r.recursiveTypeRelatedToSlow(source, target, packed, idHi, idLo)
}
func (r *Relater) recursiveTypeRelatedToSpecialSlow(source *Type, target *Type, reportErrors bool, intersectionState IntersectionState, recursionFlags RecursionFlags) Ternary {
	if r.c.memos.tracing {
		r.c.trace(source, target)
	}
	idHi, idLo, constrained := getRelationKeyParts(source, target, intersectionState, r.relation == r.c.identityRelation, false)
	if entry := r.c.getRelatedParts(r.relation, idHi, idLo); entry != RelationComparisonResultNone {
		if !(reportErrors && entry&RelationComparisonResultFailed != 0 && entry&RelationComparisonResultOverflow == 0) {
			r.c.reliabilityFlags |= entry & (RelationComparisonResultReportsUnmeasurable | RelationComparisonResultReportsUnreliable)
			return r.recursiveTypeRelatedToHitSlow(source, target, reportErrors, recursionFlags, entry)
		}
	}
	packed := uint32(intersectionState) | uint32(recursionFlags)<<8
	if reportErrors {
		packed |= 1 << 16
	}
	if constrained {
		packed |= 1 << 17
	}
	return r.recursiveTypeRelatedToSlow(source, target, packed, idHi, idLo)
}

func (r *Relater) recursiveTypeRelatedToHitSlow(source *Type, target *Type, reportErrors bool, recursionFlags RecursionFlags, entry RelationComparisonResult) Ternary {
	if reportErrors && entry&RelationComparisonResultOverflow != 0 {
		r.reportError(diagnostics.Excessive_complexity_comparing_types_0_and_1, r.c.TypeToString(source), r.c.TypeToString(target))
	}
	if entry&RelationComparisonResultSucceeded != 0 {
		return TernaryTrue
	}
	if r.couldExpand(source, target, recursionFlags) {
		r.orderDecided(source, target)
	}
	return TernaryFalse
}

func (r *Relater) recursiveTypeRelatedToSlow(source *Type, target *Type, packed uint32, idHi, idLo uint64) Ternary {
	reportErrors := packed&(1<<16) != 0
	intersectionState := IntersectionState(packed & 0xff)
	recursionFlags := RecursionFlags(packed >> 8 & 0xff)
	constrained := packed&(1<<17) != 0
	if r.relationCount <= 0 {
		r.overflow = true
		return TernaryFalse
	}
	id := CacheHashKey{Hi: idHi, Lo: idLo}
	if r.isMaybe(id) {
		r.c.memos.recursive = true
		return TernaryMaybe
	}
	if constrained {
		bHi, bLo, _ := getRelationKeyParts(source, target, intersectionState, r.relation == r.c.identityRelation, true)
		if r.isMaybe(CacheHashKey{Hi: bHi, Lo: bLo}) {
			r.c.memos.recursive = true
			return TernaryMaybe
		}
	}
	if len(r.sourceStack) == 100 || len(r.targetStack) == 100 {
		return TernaryMaybe
	}
	maybeStart := len(r.maybeKeys)
	r.maybeKeys = append(r.maybeKeys, id)
	r.keepMaybe(id)
	nestedBefore := r.nestBoth()
	saveExpandingFlags := r.expandingFlags
	if recursionFlags&RecursionFlagsSource != 0 {
		r.sourceStack = append(r.sourceStack, source)
		if r.expandingFlags&ExpandingFlagsSource == 0 && r.nests(source, r.sourceStack, &r.sourceIds, &r.sourceNested) {
			r.expandingFlags |= ExpandingFlagsSource
		}
	}
	if recursionFlags&RecursionFlagsTarget != 0 {
		r.targetStack = append(r.targetStack, target)
		if r.expandingFlags&ExpandingFlagsTarget == 0 && r.nests(target, r.targetStack, &r.targetIds, &r.targetNested) {
			r.expandingFlags |= ExpandingFlagsTarget
		}
	}
	saveReliabilityFlags := r.c.reliabilityFlags
	r.c.reliabilityFlags = 0
	var result Ternary
	if r.expandingFlags == ExpandingFlagsBoth {
		r.c.memos.expanded = true
		result = TernaryMaybe
	} else {
		result = r.structuredTypeRelatedTo(source, target, reportErrors, intersectionState)
	}
	if result == TernaryFalse && !nestedBefore && r.nestBoth() {
		r.orderDecided(source, target)
	}
	propagatingVarianceFlags := r.c.reliabilityFlags
	r.c.reliabilityFlags |= saveReliabilityFlags
	if recursionFlags&RecursionFlagsSource != 0 {
		r.sourceStack = r.sourceStack[:len(r.sourceStack)-1]
		if len(r.sourceIds) > len(r.sourceStack) {
			r.sourceIds = r.sourceIds[:len(r.sourceStack)]
		}
	}
	if recursionFlags&RecursionFlagsTarget != 0 {
		r.targetStack = r.targetStack[:len(r.targetStack)-1]
		if len(r.targetIds) > len(r.targetStack) {
			r.targetIds = r.targetIds[:len(r.targetStack)]
		}
	}
	r.expandingFlags = saveExpandingFlags
	if result != TernaryFalse {
		if result == TernaryTrue || (len(r.sourceStack) == 0 && len(r.targetStack) == 0) {
			if result == TernaryTrue || result == TernaryMaybe {
				r.resetMaybeStack(maybeStart, propagatingVarianceFlags, true)
			} else {
				r.resetMaybeStack(maybeStart, propagatingVarianceFlags, false)
			}
		}
	} else {
		r.c.setRelatedParts(r.relation, idHi, idLo, RelationComparisonResultFailed|propagatingVarianceFlags)
		r.relationCount--
		r.resetMaybeStack(maybeStart, propagatingVarianceFlags, false)
	}
	return result
}
"""
    # 2. Relater.structuredTypeRelatedTo / structuredTypeRelatedToWorker / relateVariances: eliminate errorState struct & address-taken locals.
    rel.sub("""func (r *Relater) structuredTypeRelatedTo(source *Type, target *Type, reportErrors bool, intersectionState IntersectionState) Ternary {
	saveErrorState := r.getErrorState()
	result := r.structuredTypeRelatedToWorker(source, target, reportErrors, intersectionState)""", """func (r *Relater) structuredTypeRelatedTo(source *Type, target *Type, reportErrors bool, intersectionState IntersectionState) Ternary {
	saveErrorChain := r.errorChain
	saveRelatedLen := len(r.relatedInfo)
	result := r.structuredTypeRelatedToWorker(source, target, reportErrors, intersectionState)""")
    rel.sub("""	if result != TernaryFalse {
		r.restoreErrorState(saveErrorState)
	}
	return result
}

func (r *Relater) isSourceIntersectionNeedingExtraCheck(source *Type, target *Type) bool {
	return source.flags&TypeFlagsIntersection != 0 && r.c.getApparentType(source).flags&TypeFlagsStructuredType != 0 &&
		!core.Some(source.Types(), func(t *Type) bool {
			return t == target || t.objectFlags&ObjectFlagsNonInferrableType != 0
		})
}

// relateVariances relates type arguments according to the given variances. The boolean result
// reports whether the returned Ternary is final; otherwise a structural comparison should follow.
func (r *Relater) relateVariances(sourceTypeArguments []*Type, targetTypeArguments []*Type, variances []VarianceFlags, reportErrors bool, intersectionState IntersectionState, saveErrorState errorState, varianceCheckFailed *bool, originalErrorChain **ErrorChain) (Ternary, bool) {
	if result := r.typeArgumentsRelatedTo(sourceTypeArguments, targetTypeArguments, variances, reportErrors, intersectionState); result != TernaryFalse {
		return result, true
	}
	if core.Some(variances, func(v VarianceFlags) bool { return v&VarianceFlagsAllowsStructuralFallback != 0 }) {
		// If some type parameter was `Unmeasurable` or `Unreliable`, and we couldn't pass by assuming it was identical, then we
		// have to allow a structural fallback check
		// We elide the variance-based error elaborations, since those might not be too helpful, since we'll potentially
		// be assuming identity of the type parameter.
		*originalErrorChain = nil
		r.restoreErrorState(saveErrorState)
		return TernaryFalse, false
	}
	allowStructuralFallback := r.c.hasCovariantVoidArgument(targetTypeArguments, variances)
	*varianceCheckFailed = !allowStructuralFallback
	// The type arguments did not relate appropriately, but it may be because we have no variance
	// information (in which case typeArgumentsRelatedTo defaulted to covariance for all type
	// arguments). It might also be the case that the target type has a 'void' type argument for
	// a covariant type parameter that is only used in return positions within the generic type
	// (in which case any type argument is permitted on the source side). In those cases we proceed
	// with a structural comparison. Otherwise, we know for certain the instantiations aren't
	// related and we can return here.
	if len(variances) != 0 && !allowStructuralFallback {
		// In some cases generic types that are covariant in regular type checking mode become
		// invariant in --strictFunctionTypes mode because one or more type parameters are used in
		// both co- and contravariant positions. In order to make it easier to diagnose *why* such
		// types are invariant, if any of the type parameters are invariant we reset the reported
		// errors and instead force a structural comparison (which will include elaborations that
		// reveal the reason).
		// We can switch on `reportErrors` here, since varianceCheckFailed guarantees we return `False`,
		// we can return `False` early here to skip calculating the structural error message we don't need.
		if *varianceCheckFailed && !(reportErrors && core.Some(variances, func(v VarianceFlags) bool { return (v & VarianceFlagsVarianceMask) == VarianceFlagsInvariant })) {
			return TernaryFalse, true
		}
		// We remember the original error information so we can restore it in case the structural
		// comparison unexpectedly succeeds. This can happen when the structural comparison result
		// is a Ternary.Maybe for example caused by the recursion depth limiter.
		*originalErrorChain = r.errorChain
		r.restoreErrorState(saveErrorState)
	}
	return TernaryFalse, false
}""", """	if result != TernaryFalse {
		r.errorChain = saveErrorChain
		if len(r.relatedInfo) > saveRelatedLen {
			r.relatedInfo = r.relatedInfo[:saveRelatedLen]
		}
	}
	return result
}

func (r *Relater) isSourceIntersectionNeedingExtraCheck(source *Type, target *Type) bool {
	if source.flags&TypeFlagsIntersection == 0 || r.c.getApparentType(source).flags&TypeFlagsStructuredType == 0 {
		return false
	}
	for _, t := range source.Types() {
		if t == target || t.objectFlags&ObjectFlagsNonInferrableType != 0 {
			return false
		}
	}
	return true
}

func (r *Relater) relateVariances(sourceTypeArguments []*Type, targetTypeArguments []*Type, variances []VarianceFlags, reportErrors bool, intersectionState IntersectionState, saveErrorChain *ErrorChain, saveRelatedLen int, varianceCheckFailed bool, originalErrorChain *ErrorChain) (Ternary, bool, bool, *ErrorChain) {
	if result := r.typeArgumentsRelatedTo(sourceTypeArguments, targetTypeArguments, variances, reportErrors, intersectionState); result != TernaryFalse {
		return result, true, varianceCheckFailed, originalErrorChain
	}
	for _, v := range variances {
		if v&VarianceFlagsAllowsStructuralFallback != 0 {
			r.errorChain = saveErrorChain
			if len(r.relatedInfo) > saveRelatedLen {
				r.relatedInfo = r.relatedInfo[:saveRelatedLen]
			}
			return TernaryFalse, false, varianceCheckFailed, nil
		}
	}
	allowStructuralFallback := r.c.hasCovariantVoidArgument(targetTypeArguments, variances)
	varianceCheckFailed = !allowStructuralFallback
	if len(variances) != 0 && !allowStructuralFallback {
		hasInvariant := false
		if reportErrors && varianceCheckFailed {
			for _, v := range variances {
				if (v & VarianceFlagsVarianceMask) == VarianceFlagsInvariant {
					hasInvariant = true
					break
				}
			}
		}
		if varianceCheckFailed && !hasInvariant {
			return TernaryFalse, true, varianceCheckFailed, originalErrorChain
		}
		originalErrorChain = r.errorChain
		r.errorChain = saveErrorChain
		if len(r.relatedInfo) > saveRelatedLen {
			r.relatedInfo = r.relatedInfo[:saveRelatedLen]
		}
	}
	return TernaryFalse, false, varianceCheckFailed, originalErrorChain
}""")
    rel.sub("""func (r *Relater) structuredTypeRelatedToWorker(source *Type, target *Type, reportErrors bool, intersectionState IntersectionState) Ternary {
	var result Ternary
	var varianceCheckFailed bool
	var originalErrorChain *ErrorChain
	saveErrorState := r.getErrorState()""", """func (r *Relater) structuredTypeRelatedToWorker(source *Type, target *Type, reportErrors bool, intersectionState IntersectionState) Ternary {
	var result Ternary
	var varianceCheckFailed bool
	var originalErrorChain *ErrorChain
	saveErrorChain := r.errorChain
	saveRelatedLen := len(r.relatedInfo)""")
    rel.sub("		varianceResult, ok := r.relateVariances(sourceTypes, targetTypes, variances, reportErrors, intersectionState, saveErrorState, &varianceCheckFailed, &originalErrorChain)",
            "		var varianceResult Ternary\n		var ok bool\n		varianceResult, ok, varianceCheckFailed, originalErrorChain = r.relateVariances(sourceTypes, targetTypes, variances, reportErrors, intersectionState, saveErrorChain, saveRelatedLen, varianceCheckFailed, originalErrorChain)")
    rel.sub("			varianceResult, ok := r.relateVariances(r.c.getTypeArguments(source), r.c.getTypeArguments(target), variances, reportErrors, intersectionState, saveErrorState, &varianceCheckFailed, &originalErrorChain)",
            "			var varianceResult Ternary\n			var ok bool\n			varianceResult, ok, varianceCheckFailed, originalErrorChain = r.relateVariances(r.c.getTypeArguments(source), r.c.getTypeArguments(target), variances, reportErrors, intersectionState, saveErrorChain, saveRelatedLen, varianceCheckFailed, originalErrorChain)")
    rel.sub("""					if reportErrors && originalErrorChain != nil {
						// create a new chain for the constraint error
						r.restoreErrorState(saveErrorState)
					}""", """					if reportErrors && originalErrorChain != nil {
						r.errorChain = saveErrorChain
						if len(r.relatedInfo) > saveRelatedLen {
							r.relatedInfo = r.relatedInfo[:saveRelatedLen]
						}
					}""")
    rel.sub("				originalErrorChain = r.errorChain\n				r.restoreErrorState(saveErrorState)",
            "				originalErrorChain = r.errorChain\n				r.errorChain = saveErrorChain\n				if len(r.relatedInfo) > saveRelatedLen {\n					r.relatedInfo = r.relatedInfo[:saveRelatedLen]\n				}")
    rel.sub("				r.restoreErrorState(saveErrorState)\n				result = r.isRelatedTo(distributiveConstraint, target, RecursionFlagsSource, reportErrors)",
            "				r.errorChain = saveErrorChain\n				if len(r.relatedInfo) > saveRelatedLen {\n					r.relatedInfo = r.relatedInfo[:saveRelatedLen]\n				}\n				result = r.isRelatedTo(distributiveConstraint, target, RecursionFlagsSource, reportErrors)")
    rel.sub("			reportStructuralErrors := reportErrors && r.errorChain == saveErrorState.errorChain && !sourceIsPrimitive",
            "			reportStructuralErrors := reportErrors && r.errorChain == saveErrorChain && !sourceIsPrimitive")
    rel.sub("				} else if r.errorChain == nil {\n					r.errorChain = saveErrorState.errorChain",
            "				} else if r.errorChain == nil {\n					r.errorChain = saveErrorChain")
    # Wave 21: Cache JSX intrinsic element synthetic signatures/types in c.answers, and track active statements for intra-file warming.
    files["checker/jsx.go"].body("Checker.createSignatureForJSXIntrinsic", """	elementType := c.errorType
	if namespace := c.getJsxNamespaceAt(node); namespace != nil {
		if typeSymbol := c.getSymbol(c.getExportsOfSymbol(namespace), JsxNames.Element, ast.SymbolFlagsType); typeSymbol != nil {
			elementType = c.getDeclaredTypeOfSymbol(typeSymbol)
		}
	}
	return c.getOrCreateJsxIntrinsicSignature(result, elementType)""")
    ch.sub("""		c.checkSourceElements(sourceFile.Statements.Nodes)""", """		if c.ActiveStmtPtr != nil {
			ptr := c.ActiveStmtPtr
			for i, stmt := range sourceFile.Statements.Nodes {
				*ptr = uint32(i)
				if c.isCanceled() {
					break
				}
				c.checkSourceElement(stmt)
			}
		} else {
			c.checkSourceElements(sourceFile.Statements.Nodes)
		}""")

    # Wave 22: Binder exits index (ForEachReturnStatement + forEachYieldExpression), globalObject/Function NameFilter fast-reject,
    # object literal allPropertiesTable spread guard, and identifier contextual property fast-path.
    files["ast/ast.go"].sub("	NodeCount                   int\n",
                            "	NodeCount                   int\n	Exits                       map[*Node][]*Node\n	Assignments                 []*Node\n	ExitsBuilt                  bool\n")
    files["ast/utilities.go"].sub("func ForEachReturnStatement(body *Node, visitor func(stmt *Node) bool) bool {\n",
                                  """func ForEachReturnStatement(body *Node, visitor func(stmt *Node) bool) bool {
	if exits, ok := ExitsForBody(body); ok {
		for _, exit := range exits {
			if exit.Kind == KindReturnStatement && visitor(exit) {
				return true
			}
		}
		return false
	}
""")
    files["binder/binder.go"].sub("		file.SymbolCount = b.symbolCount\n",
                                  "		file.SymbolCount = b.symbolCount\n		file.SortExits()\n")
    files["binder/binder.go"].sub("	case ast.KindReturnStatement:\n		b.bindReturnStatement(node)\n",
                                  "	case ast.KindReturnStatement:\n		b.file.RecordExit(node)\n		b.bindReturnStatement(node)\n	case ast.KindYieldExpression:\n		b.file.RecordExit(node)\n		b.bindEachChild(node)\n")
    # Wave 25: Binder Assignments index for markNodeAssignmentsFast, isDistributionDependent cache, isConstContext cache, getOptionalType 128-slot cache.
    files["binder/binder.go"].sub("""	case ast.KindBinaryExpression:
		switch ast.GetAssignmentDeclarationKind(node) {
		case ast.JSDeclarationKindModuleExports:
			b.bindModuleExportsAssignment(node)
		case ast.JSDeclarationKindExportsProperty:
			b.bindExportsOrObjectDefineProperty(node)
		case ast.JSDeclarationKindProperty:
			b.bindExpandoPropertyAssignment(node)
		case ast.JSDeclarationKindThisProperty:
			b.bindThisPropertyAssignment(node)
		}
		b.checkStrictModeBinaryExpression(node)""", """	case ast.KindBinaryExpression:
		if ast.IsAssignmentOperator(node.AsBinaryExpression().OperatorToken.Kind) {
			b.file.RecordAssignment(node)
			switch ast.GetAssignmentDeclarationKind(node) {
			case ast.JSDeclarationKindModuleExports:
				b.bindModuleExportsAssignment(node)
			case ast.JSDeclarationKindExportsProperty:
				b.bindExportsOrObjectDefineProperty(node)
			case ast.JSDeclarationKindProperty:
				b.bindExpandoPropertyAssignment(node)
			case ast.JSDeclarationKindThisProperty:
				b.bindThisPropertyAssignment(node)
			}
			b.checkStrictModeBinaryExpression(node)
		}""")
    files["binder/binder.go"].sub("""	case ast.KindPostfixUnaryExpression:
		b.checkStrictModePostfixUnaryExpression(node)
	case ast.KindPrefixUnaryExpression:
		b.checkStrictModePrefixUnaryExpression(node)""", """	case ast.KindPostfixUnaryExpression:
		b.file.RecordAssignment(node)
		b.checkStrictModePostfixUnaryExpression(node)
	case ast.KindPrefixUnaryExpression:
		if op := node.AsPrefixUnaryExpression().Operator; op == ast.KindPlusPlusToken || op == ast.KindMinusMinusToken {
			b.file.RecordAssignment(node)
			b.checkStrictModePrefixUnaryExpression(node)
		}
	case ast.KindForInStatement, ast.KindForOfStatement:
		if init := node.Initializer(); init != nil && init.Kind != ast.KindVariableDeclarationList {
			b.file.RecordAssignment(node)
		}""")
    files["binder/binder.go"].sub("""	case ast.KindImportEqualsDeclaration, ast.KindNamespaceImport, ast.KindImportSpecifier, ast.KindExportSpecifier:
		b.declareSymbolAndAddToSymbolTable(node, ast.SymbolFlagsAlias, ast.SymbolFlagsAliasExcludes)""", """	case ast.KindImportEqualsDeclaration, ast.KindNamespaceImport, ast.KindImportSpecifier, ast.KindExportSpecifier:
		if node.Kind == ast.KindExportSpecifier {
			b.file.RecordAssignment(node)
		}
		b.declareSymbolAndAddToSymbolTable(node, ast.SymbolFlagsAlias, ast.SymbolFlagsAliasExcludes)""")
    files["checker/flow.go"].sub("""		if !c.hasParentWithAssignmentsMarked(parent) {
			c.markNodeAssignmentsWorker(parent)
		}""", """		if !c.hasParentWithAssignmentsMarked(parent) {
			c.markNodeAssignmentsFast(parent)
		}""")
    files["checker/flow.go"].text += """
func isWithoutAssignments(kind ast.Kind) bool {
	return kind == ast.KindInterfaceDeclaration || kind == ast.KindTypeAliasDeclaration ||
		kind == ast.KindJSTypeAliasDeclaration || kind == ast.KindEnumDeclaration || ast.IsTypeNodeKind(kind)
}

func isWalkedForAssignments(node, root *ast.Node) bool {
	if isWithoutAssignments(root.Kind) {
		return false
	}
	for cur := node.Parent; cur != nil; cur = cur.Parent {
		if cur == root {
			return true
		}
		if isWithoutAssignments(cur.Kind) {
			return false
		}
	}
	return false
}

func (c *Checker) markNodeAssignmentsFast(root *ast.Node) {
	if ast.IsInJSFile(root) || root.Flags&ast.NodeFlagsReparsed != 0 {
		c.markNodeAssignmentsWorker(root)
		return
	}
	sf := ast.GetSourceFileOfNode(root)
	if sf == nil || !sf.ExitsBuilt {
		c.markNodeAssignmentsWorker(root)
		return
	}
	done := -1
	for _, node := range ast.AssignmentsInRange(sf, root.Pos(), root.End()) {
		if node.Pos() < done || !isWalkedForAssignments(node, root) {
			continue
		}
		var target *ast.Node
		switch node.Kind {
		case ast.KindBinaryExpression:
			target = node.AsBinaryExpression().Left
		case ast.KindForInStatement, ast.KindForOfStatement:
			target = node.Initializer()
		case ast.KindExportSpecifier:
			target = node
		case ast.KindPrefixUnaryExpression:
			target = node.AsPrefixUnaryExpression().Operand
		case ast.KindPostfixUnaryExpression:
			target = node.AsPostfixUnaryExpression().Operand
		}
		if target != nil {
			c.markNodeAssignmentsWorker(target)
			done = target.End()
		}
	}
}
"""
    files["checker/relater.go"].body("Checker.isDistributionDependent", """	if !root.isDistributive {
		return false
	}
	if root.distributionDependent == 0 {
		if c.isTypeParameterPossiblyReferenced(root.checkType, root.node.AsConditionalTypeNode().TrueType) ||
			c.isTypeParameterPossiblyReferenced(root.checkType, root.node.AsConditionalTypeNode().FalseType) {
			root.distributionDependent = 2
		} else {
			root.distributionDependent = 1
		}
	}
	return root.distributionDependent == 2""")
    # Avoid allocating nonTypeOnlyNames Set[string] unless export type * is actually present.
    ch.sub("""	var visitedSymbols []*ast.Symbol
	nonTypeOnlyNames := collections.NewSetWithSizeHint[string](moduleSymbol.Exports().Len())
	// The ES6 spec permits export * declarations in a module to circularly reference the module itself. For example,
	// module 'a' can 'export * from "b"' and 'b' can 'export * from "a"' without error.

	var visit func(*ast.Symbol, *ast.Node, bool) ast.SymbolTable
	visit = func(symbol *ast.Symbol, exportStar *ast.Node, isTypeOnly bool) ast.SymbolTable {
		if !isTypeOnly && symbol != nil {
			// Add non-type-only names before checking if we've visited this module,
			// because we might have visited it via an 'export type *', and visiting
			// again with 'export *' will override the type-onlyness of its exports.
			for name := range symbol.Exports().All() {
				nonTypeOnlyNames.Add(name)
			}
		}""", """	var visitedSymbols []*ast.Symbol
	var nonTypeOnlyModules []*ast.Symbol
	// The ES6 spec permits export * declarations in a module to circularly reference the module itself. For example,
	// module 'a' can 'export * from "b"' and 'b' can 'export * from "a"' without error.

	var visit func(*ast.Symbol, *ast.Node, bool) ast.SymbolTable
	visit = func(symbol *ast.Symbol, exportStar *ast.Node, isTypeOnly bool) ast.SymbolTable {
		if !isTypeOnly && symbol != nil && symbol.Exports() != nil {
			nonTypeOnlyModules = append(nonTypeOnlyModules, symbol)
		}""")
    ch.sub("""	for name := range nonTypeOnlyNames.Keys() {
		delete(typeOnlyExportStarMap, name)
	}""", """	if len(typeOnlyExportStarMap) != 0 {
		for _, sym := range nonTypeOnlyModules {
			for name := range sym.Exports().All() {
				delete(typeOnlyExportStarMap, name)
			}
		}
	}""")
    ch.sub("""type ContextualInfo struct {
	node    *ast.Node
	t       *Type
	isCache bool
}""", """type ContextualInfo struct {
	node     *ast.Node
	t        *Type
	isCache  bool
	constCtx uint8
}

type optionalTypeEntry struct {
	t      *Type
	res    *Type
	isProp bool
}""")
    ch.sub("	c.contextualInfos = append(c.contextualInfos, ContextualInfo{node, t, isCache})\n",
           "	c.contextualInfos = append(c.contextualInfos, ContextualInfo{node: node, t: t, isCache: isCache})\n")
    ch.body("Checker.isConstContext", """	infos := c.contextualInfos
	idx := -1
	for i := len(infos) - 1; i >= 0; i-- {
		if infos[i].node == node {
			if cc := infos[i].constCtx; cc != 0 {
				return cc == 2
			}
			idx = i
			break
		}
	}
	parent := node.Parent
	res := ast.IsConstAssertion(parent) ||
		c.isInlineImportAttributes(node) ||
		c.isValidConstAssertionArgument(node) && c.isConstTypeVariable(c.getContextualType(node, ContextFlagsNone), 0) ||
		(ast.IsParenthesizedExpression(parent) || ast.IsArrayLiteralExpression(parent) || ast.IsSpreadElement(parent)) && c.isConstContext(parent) ||
		(ast.IsPropertyAssignment(parent) || ast.IsShorthandPropertyAssignment(parent) || ast.IsTemplateSpan(parent)) && c.isConstContext(parent.Parent)
	if idx >= 0 && idx < len(c.contextualInfos) && c.contextualInfos[idx].node == node {
		if res {
			c.contextualInfos[idx].constCtx = 2
		} else {
			c.contextualInfos[idx].constCtx = 1
		}
	}
	return res""")
    ch.body("Checker.getOptionalType", """	missingOrUndefined := core.IfElse(isProperty, c.undefinedOrMissingType, c.undefinedType)
	if t == missingOrUndefined || t.flags&TypeFlagsUnion != 0 && t.Types()[0] == missingOrUndefined {
		return t
	}
	idx := words.Of(t)
	if isProperty {
		idx ^= 0x55555555
	}
	idx &= 127
	if c.optionalTypes != nil {
		if e := &c.optionalTypes[idx]; e.t == t && e.isProp == isProperty {
			return e.res
		}
	}
	res := c.getUnionType([]*Type{t, missingOrUndefined})
	if c.optionalTypes == nil {
		c.optionalTypes = new([128]optionalTypeEntry)
	}
	c.optionalTypes[idx] = optionalTypeEntry{t: t, res: res, isProp: isProperty}
	return res""")
    ch.sub("""		var functionType *Type
		switch {
		case t == c.anyFunctionType:
			functionType = c.globalFunctionType
		case len(resolved.CallSignatures()) != 0:
			functionType = c.globalCallableFunctionType
		case len(resolved.ConstructSignatures()) != 0:
			functionType = c.globalNewableFunctionType
		}
		if functionType != nil {
			symbol = c.getPropertyOfObjectTypeHashed(functionType, name, nameHash)
			if symbol != nil {
				return symbol
			}
		}
		return c.getPropertyOfObjectTypeHashed(c.globalObjectType, name, nameHash)""",
           """		var functionType *Type
		var fnFilter ast.NameFilter
		switch {
		case t == c.anyFunctionType:
			functionType = c.globalFunctionType
		case len(resolved.CallSignatures()) != 0:
			functionType = c.globalCallableFunctionType
			fnFilter = c.globalCallableFilter
			if fnFilter == 0 && functionType != nil {
				c.resolveStructuredTypeMembers(functionType)
				if m := namesOf(functionType); m != nil {
					fnFilter = m.Filter()
					c.globalCallableFilter = fnFilter
				}
			}
		case len(resolved.ConstructSignatures()) != 0:
			functionType = c.globalNewableFunctionType
			fnFilter = c.globalNewableFilter
			if fnFilter == 0 && functionType != nil {
				c.resolveStructuredTypeMembers(functionType)
				if m := namesOf(functionType); m != nil {
					fnFilter = m.Filter()
					c.globalNewableFilter = fnFilter
				}
			}
		}
		if functionType != nil && (fnFilter == 0 || fnFilter.MayHaveHash(nameHash)) {
			symbol = c.getPropertyOfObjectTypeHashed(functionType, name, nameHash)
			if symbol != nil {
				return symbol
			}
		}
		objFilter := c.globalObjectFilter
		if objFilter == 0 {
			c.resolveStructuredTypeMembers(c.globalObjectType)
			if m := namesOf(c.globalObjectType); m != nil {
				objFilter = m.Filter()
				c.globalObjectFilter = objFilter
			}
		}
		if objFilter != 0 && !objFilter.MayHaveHash(nameHash) {
			return nil
		}
		return c.getPropertyOfObjectTypeHashed(c.globalObjectType, name, nameHash)""")
    # Wave 23: getPropertyOfApparentTypeHashed (avoid re-hashing across unions/intersections & getNamesakeOfApparentType),
    # CheckFlagsNoModifiers set by Binder (fast-pathing checkPropertyAccessibilityAtLocation, isReadonlySymbol, getDeclarationModifierFlagsFromSymbolEx),
    # Relater zero-signature & zero-index-info skip, and markLinkedReferences fast-skip.
    files["ast/checkflags.go"].sub("	CheckFlagsIndexSymbol            CheckFlags = 1 << 26 // Synthetic property created from index signature\n",
                                   "	CheckFlagsIndexSymbol            CheckFlags = 1 << 26 // Synthetic property created from index signature\n	CheckFlagsNoModifiers            CheckFlags = 1 << 27 // Binder confirmed no declarations have modifiers, private names, or call expressions\n")
    files["binder/binder.go"].sub("""	if symbol.Declarations() == nil {
		symbol.SetDeclarations(b.newSingleDeclaration(node))
	} else {
		symbol.SetDeclarations(core.AppendIfUnique(symbol.Declarations(), node))
	}""", """	plain := symbol.CheckFlags()
	if symbol.Declarations() == nil {
		if symbol.Flags()&ast.SymbolFlagsPrototype == 0 {
			plain = ast.CheckFlagsNoModifiers
		}
		symbol.SetDeclarations(b.newSingleDeclaration(node))
	} else {
		symbol.SetDeclarations(core.AppendIfUnique(symbol.Declarations(), node))
	}
	if plain&ast.CheckFlagsNoModifiers != 0 {
		var mods ast.ModifierFlags
		if node.Kind == ast.KindVariableDeclaration || node.Kind == ast.KindBindingElement {
			mods = ast.GetCombinedModifierFlags(node)
		} else {
			mods = node.ModifierFlags()
		}
		if mods != 0 || (symbolFlags&ast.SymbolFlagsClassMember != 0 && ast.IsPrivateIdentifier(node.Name())) || ast.IsCallExpression(node) {
			plain &^= ast.CheckFlagsNoModifiers
		}
	}
	symbol.SetCheckFlags(plain)""")
    ch.sub("result.SetCheckFlags(ast.CheckFlagsInstantiated | symbol.CheckFlags()&(ast.CheckFlagsReadonly|ast.CheckFlagsLate|ast.CheckFlagsOptionalParameter|ast.CheckFlagsRestParameter))",
           "result.SetCheckFlags(ast.CheckFlagsInstantiated | symbol.CheckFlags()&(ast.CheckFlagsReadonly|ast.CheckFlagsLate|ast.CheckFlagsOptionalParameter|ast.CheckFlagsRestParameter|ast.CheckFlagsNoModifiers))")
    ch.sub("func (c *Checker) checkPropertyAccessibilityAtLocation(location *ast.Node, isSuper bool, writing bool, containingType *Type, prop *ast.Symbol, errorNode *ast.Node) bool {\n",
           "func (c *Checker) checkPropertyAccessibilityAtLocation(location *ast.Node, isSuper bool, writing bool, containingType *Type, prop *ast.Symbol, errorNode *ast.Node) bool {\n	if !isSuper && prop.CheckFlags()&(ast.CheckFlagsNoModifiers|ast.CheckFlagsSynthetic) == ast.CheckFlagsNoModifiers {\n		return true\n	}\n")
    ch.sub("func (c *Checker) isReadonlySymbol(symbol *ast.Symbol) bool {\n",
           "func (c *Checker) isReadonlySymbol(symbol *ast.Symbol) bool {\n	if symbol.CheckFlags()&(ast.CheckFlagsNoModifiers|ast.CheckFlagsReadonly) == ast.CheckFlagsNoModifiers && symbol.Flags()&(ast.SymbolFlagsVariable|ast.SymbolFlagsAccessor|ast.SymbolFlagsEnumMember) == 0 {\n		return false\n	}\n")
    files["checker/utilities.go"].sub("func getDeclarationModifierFlagsFromSymbolEx(s *ast.Symbol, isWrite bool) ast.ModifierFlags {\n",
                                      "func getDeclarationModifierFlagsFromSymbolEx(s *ast.Symbol, isWrite bool) ast.ModifierFlags {\n	if s.CheckFlags()&(ast.CheckFlagsNoModifiers|ast.CheckFlagsSynthetic) == ast.CheckFlagsNoModifiers {\n		return ast.ModifierFlagsNone\n	}\n")
    ch.sub("	c.markLinkedReferences(node, ReferenceHintProperty, prop, leftType)\n",
           "	if c.canCollectSymbolAliasAccessibilityData {\n		c.markLinkedReferences(node, ReferenceHintProperty, prop, leftType)\n	}\n")
    ch.sub("""func (c *Checker) getPropertyOfApparentType(t *Type, name string, skipObjectFunctionPropertyAugment bool, includeTypeOnlyMembers bool) *ast.Symbol {
	switch {
	case t.flags&TypeFlagsObject != 0:
		if t.objectFlags&ObjectFlagsMembersResolved == 0 && len(c.resolvingObjectTypeStack) != 0 {
			if symbol := c.getDeclaredPropertyOfResolvingType(t, name); symbol != nil {
				return symbol
			}
		}
		resolved := c.resolveStructuredTypeMembers(t)
		nameHash := ast.HashKey(name)""", """func (c *Checker) getPropertyOfApparentType(t *Type, name string, skipObjectFunctionPropertyAugment bool, includeTypeOnlyMembers bool) *ast.Symbol {
	if t.flags&(TypeFlagsUnion|TypeFlagsIntersection) != 0 {
		h64 := ast.HashKey64(name)
		if t.flags&TypeFlagsIntersection != 0 {
			if prop := c.getPropertyOfUnionOrIntersectionTypeHashed64(t, name, h64, true); prop != nil {
				return prop
			}
			if !skipObjectFunctionPropertyAugment {
				return c.getPropertyOfUnionOrIntersectionTypeHashed64(t, name, h64, false)
			}
			return nil
		}
		return c.getPropertyOfUnionOrIntersectionTypeHashed64(t, name, h64, skipObjectFunctionPropertyAugment)
	}
	var flags uint32
	if skipObjectFunctionPropertyAugment {
		flags |= 1
	}
	if includeTypeOnlyMembers {
		flags |= 2
	}
	return c.getPropertyOfApparentTypeHashed(t, name, ast.HashKey(name), flags)
}

func (c *Checker) getPropertyOfApparentTypeHashed(t *Type, name string, nameHash uint32, flags uint32) *ast.Symbol {
	skipObjectFunctionPropertyAugment := flags&1 != 0
	includeTypeOnlyMembers := flags&2 != 0
	switch {
	case t.flags&TypeFlagsObject != 0:
		if t.objectFlags&ObjectFlagsMembersResolved == 0 && len(c.resolvingObjectTypeStack) != 0 {
			if symbol := c.getDeclaredPropertyOfResolvingType(t, name); symbol != nil {
				return symbol
			}
		}
		resolved := c.resolveStructuredTypeMembers(t)""")
    ch.sub("""	case t.flags&TypeFlagsIntersection != 0:
		prop := c.getPropertyOfUnionOrIntersectionType(t, name, true /*skipObjectFunctionPropertyAugment*/)
		if prop != nil {
			return prop
		}
		if !skipObjectFunctionPropertyAugment {
			return c.getPropertyOfUnionOrIntersectionType(t, name, skipObjectFunctionPropertyAugment)
		}
		return nil
	case t.flags&TypeFlagsUnion != 0:
		return c.getPropertyOfUnionOrIntersectionType(t, name, skipObjectFunctionPropertyAugment)""", """	case t.flags&TypeFlagsIntersection != 0:
		prop := c.getPropertyOfUnionOrIntersectionTypeHashed(t, name, nameHash, true /*skipObjectFunctionPropertyAugment*/)
		if prop != nil {
			return prop
		}
		if !skipObjectFunctionPropertyAugment {
			return c.getPropertyOfUnionOrIntersectionTypeHashed(t, name, nameHash, skipObjectFunctionPropertyAugment)
		}
		return nil
	case t.flags&TypeFlagsUnion != 0:
		return c.getPropertyOfUnionOrIntersectionTypeHashed(t, name, nameHash, skipObjectFunctionPropertyAugment)""")
    ch.sub("""func (c *Checker) getPropertyOfUnionOrIntersectionType(t *Type, name string, skipObjectFunctionPropertyAugment bool) *ast.Symbol {
	prop := c.getUnionOrIntersectionProperty(t, name, skipObjectFunctionPropertyAugment)""", """func (c *Checker) getPropertyOfUnionOrIntersectionType(t *Type, name string, skipObjectFunctionPropertyAugment bool) *ast.Symbol {
	return c.getPropertyOfUnionOrIntersectionTypeHashed64(t, name, ast.HashKey64(name), skipObjectFunctionPropertyAugment)
}

func (c *Checker) getPropertyOfUnionOrIntersectionTypeHashed64(t *Type, name string, h64 uint64, skipObjectFunctionPropertyAugment bool) *ast.Symbol {
	prop := c.getUnionOrIntersectionPropertyHashed64(t, name, h64, skipObjectFunctionPropertyAugment)
	if prop != nil && prop.CheckFlags()&ast.CheckFlagsReadPartial != 0 {
		return nil
	}
	return prop
}

func (c *Checker) getPropertyOfUnionOrIntersectionTypeHashed(t *Type, name string, hash uint32, skipObjectFunctionPropertyAugment bool) *ast.Symbol {
	prop := c.getUnionOrIntersectionPropertyHashed(t, name, hash, skipObjectFunctionPropertyAugment)""")
    ch.sub("""func (c *Checker) getUnionOrIntersectionProperty(t *Type, name string, skipObjectFunctionPropertyAugment bool) *ast.Symbol {
	data := t.AsUnionOrIntersectionType()""", """func (c *Checker) getUnionOrIntersectionProperty(t *Type, name string, skipObjectFunctionPropertyAugment bool) *ast.Symbol {
	return c.getUnionOrIntersectionPropertyHashed(t, name, ast.HashKey(name), skipObjectFunctionPropertyAugment)
}

func (c *Checker) getUnionOrIntersectionPropertyHashed(t *Type, name string, hash uint32, skipObjectFunctionPropertyAugment bool) *ast.Symbol {
	data := t.AsUnionOrIntersectionType()""")
    ch.sub("	prop := c.createUnionOrIntersectionProperty(t, name, skipObjectFunctionPropertyAugment)\n",
           "	prop := c.createUnionOrIntersectionPropertyHashed(t, name, hash, skipObjectFunctionPropertyAugment)\n")
    rel.sub("""			result = r.propertiesRelatedTo(source, target, reportStructuralErrors, collections.Set[string]{} /*excludedProperties*/, false /*optionalsOnly*/, intersectionState)
			if result != TernaryFalse {
				result &= r.signaturesRelatedTo(source, target, SignatureKindCall, reportStructuralErrors, intersectionState)
				if result != TernaryFalse {
					result &= r.signaturesRelatedTo(source, target, SignatureKindConstruct, reportStructuralErrors, intersectionState)
					if result != TernaryFalse {
						result &= r.indexSignaturesRelatedTo(source, target, sourceIsPrimitive, reportStructuralErrors, intersectionState)
					}
				}
			}""", """			result = r.propertiesRelatedTo(source, target, reportStructuralErrors, collections.Set[string]{} /*excludedProperties*/, false /*optionalsOnly*/, intersectionState)
			if result != TernaryFalse {
				if !r.haveNoSignatures(source, target) {
					result &= r.signaturesRelatedTo(source, target, SignatureKindCall, reportStructuralErrors, intersectionState)
					if result != TernaryFalse {
						result &= r.signaturesRelatedTo(source, target, SignatureKindConstruct, reportStructuralErrors, intersectionState)
					}
				}
				if result != TernaryFalse && !r.haveNoIndexInfos(source, target) {
					result &= r.indexSignaturesRelatedTo(source, target, sourceIsPrimitive, reportStructuralErrors, intersectionState)
				}
			}""")
    rel.sub("""		result &= r.propertiesRelatedTo(source, t /*reportErrors*/, false, excludedProperties /*optionalsOnly*/, false, IntersectionStateNone)
		if result != TernaryFalse {
			result &= r.signaturesRelatedTo(source, t, SignatureKindCall /*reportErrors*/, false, IntersectionStateNone)
			if result != TernaryFalse {
				result &= r.signaturesRelatedTo(source, t, SignatureKindConstruct /*reportErrors*/, false, IntersectionStateNone)
				if result != TernaryFalse && !(isTupleType(source) && isTupleType(t)) {
					// Comparing numeric index types when both `source` and `type` are tuples is unnecessary as the
					// element types should be sufficiently covered by `propertiesRelatedTo`. It also causes problems
					// with index type assignability as the types for the excluded discriminants are still included
					// in the index type.
					result &= r.indexSignaturesRelatedTo(source, t /*sourceIsPrimitive*/, false /*reportErrors*/, false, IntersectionStateNone)
				}
			}
		}""", """		result &= r.propertiesRelatedTo(source, t /*reportErrors*/, false, excludedProperties /*optionalsOnly*/, false, IntersectionStateNone)
		if result != TernaryFalse {
			if !r.haveNoSignatures(source, t) {
				result &= r.signaturesRelatedTo(source, t, SignatureKindCall /*reportErrors*/, false, IntersectionStateNone)
				if result != TernaryFalse {
					result &= r.signaturesRelatedTo(source, t, SignatureKindConstruct /*reportErrors*/, false, IntersectionStateNone)
				}
			}
			if result != TernaryFalse && !(isTupleType(source) && isTupleType(t)) && !r.haveNoIndexInfos(source, t) {
				result &= r.indexSignaturesRelatedTo(source, t /*sourceIsPrimitive*/, false /*reportErrors*/, false, IntersectionStateNone)
			}
		}""")
    rel.text += """
func (r *Relater) haveNoSignatures(source, target *Type) bool {
	if target == r.c.anyFunctionType ||
		source.flags&TypeFlagsObject == 0 || target.flags&TypeFlagsObject == 0 ||
		source.objectFlags&(ObjectFlagsMembersResolved|ObjectFlagsMapped|ObjectFlagsReverseMapped) != ObjectFlagsMembersResolved ||
		target.objectFlags&(ObjectFlagsMembersResolved|ObjectFlagsMapped|ObjectFlagsReverseMapped) != ObjectFlagsMembersResolved {
		return false
	}
	return len(source.AsStructuredType().getSignatures()) == 0 && len(target.AsStructuredType().getSignatures()) == 0
}

func (r *Relater) haveNoIndexInfos(source, target *Type) bool {
	if target.flags&TypeFlagsObject == 0 ||
		target.objectFlags&(ObjectFlagsMembersResolved|ObjectFlagsMapped|ObjectFlagsReverseMapped) != ObjectFlagsMembersResolved {
		return false
	}
	if len(target.AsStructuredType().getIndexInfos()) != 0 {
		return false
	}
	if r.relation == r.c.identityRelation {
		if source.flags&TypeFlagsObject == 0 ||
			source.objectFlags&(ObjectFlagsMembersResolved|ObjectFlagsMapped|ObjectFlagsReverseMapped) != ObjectFlagsMembersResolved ||
			len(source.AsStructuredType().getIndexInfos()) != 0 {
			return false
		}
	}
	return true
}
"""
    ch.sub("""	var allPropertiesTable ast.SymbolTable
	if c.strictNullChecks {
		allPropertiesTable = ast.NewSymbolTable()
	}""", """	var allPropertiesTable ast.SymbolTable
	if c.strictNullChecks && slices.ContainsFunc(node.Properties(), ast.IsSpreadAssignment) {
		allPropertiesTable = ast.NewSymbolTable()
	}""")
    ch.sub("""	if t != nil {
		if c.hasBindableName(element) {""", """	if t != nil {
		if elemName := element.Name(); elemName != nil && elemName.Kind == ast.KindIdentifier {
			return c.getTypeOfPropertyOfContextualType(t, c.getSymbolOfDeclaration(element).Name())
		}
		if c.hasBindableName(element) {""")

    files["ast/utilities.go"].body("IsThisInTypeQuery", """	if node == nil || node.Kind != KindIdentifier {
		return false
	}
	p := node.Parent
	if p == nil || (p.Kind != KindTypeQuery && p.Kind != KindQualifiedName) {
		return false
	}
	if !IsThisIdentifier(node) {
		return false
	}
	for p != nil && p.Kind == KindQualifiedName && p.AsQualifiedName().Left == node {
		node = p
		p = node.Parent
	}
	return p != nil && p.Kind == KindTypeQuery""")

    # 3. Checker.getTypeAtFlowNode: remove FlowType struct local + split depth-2000 & sharedFlow store -> zero shadow stack, plus fast-skip mismatched identifier assignments & cached conditions/calls/branch-diamonds.
    fl.sub("\t\"github.com/microsoft/TypeScript/tsc/internal/ast\"\n",
           "\t\"github.com/microsoft/TypeScript/tsc/internal/ast\"\n\t\"github.com/microsoft/TypeScript/tsc/internal/goosert/words\"\n")
    fl.sub("""	narrowedType := c.narrowType(f, nonEvolvingType, flow.Node, assumeTrue)
	if narrowedType == nonEvolvingType {""", """	narrowedType := c.narrowType(f, nonEvolvingType, flow.Node, assumeTrue)
	if c.condCache == nil || c.condCache[(words.Of(flow)>>3)&flowCondCacheMask].flow != flow {
		c.recordFlowCond(flow)
	}
	if narrowedType == nonEvolvingType {""")
    fl.body("Checker.getTypeAtFlowNode", """	if f.depth == 2000 {
		return c.getTypeAtFlowNodeDepthLimitSlow(f)
	}
	f.depth++
	var sharedFlow *ast.FlowNode
	ref := f.reference
	refIsIdent := ref.Kind == ast.KindIdentifier
	nonAuto := f.declaredType != c.autoType && f.declaredType != c.autoArrayType
	sawBranch := false
	var refBit uint64
	if f.nameHash != 0 {
		refBit = flowCondBit(f.nameHash)
	}
	skippedDepth := 0
	for {
		flags := flow.Flags
		if flags&ast.FlowFlagsShared != 0 {
			if f.sharedMask&(uint64(1)<<((words.Of(flow)>>3)&63)) != 0 {
				if f.sharedCount > 0 {
					if ft, ok := f.findSharedFlow(flow); ok {
						resT, resInc := ft.t, ft.incomplete
						if sawBranch {
							resT, resInc = c.finishFlowBranch(f, resT, resInc)
						}
						if sharedFlow != nil && sharedFlow != flow {
							c.recordSharedFlowSlow(f, sharedFlow, resT, resInc)
						}
						f.depth--
						return FlowType{t: resT, incomplete: resInc}
					}
				} else {
					for i := f.sharedFlowStart; i < len(c.sharedFlows); i++ {
						if c.sharedFlows[i].flow == flow {
							ft := c.sharedFlows[i].flowType
							resT, resInc := ft.t, ft.incomplete
							if sawBranch {
								resT, resInc = c.finishFlowBranch(f, resT, resInc)
							}
							if sharedFlow != nil && sharedFlow != flow {
								c.recordSharedFlowSlow(f, sharedFlow, resT, resInc)
							}
							f.depth--
							return FlowType{t: resT, incomplete: resInc}
						}
					}
				}
			}
			sharedFlow = flow
		}
		var resT *Type
		var resInc bool
		if flags&(ast.FlowFlagsCall|ast.FlowFlagsCondition|ast.FlowFlagsSwitchClause|ast.FlowFlagsBranchLabel) != 0 && c.condCache != nil {
			if e := &c.condCache[(words.Of(flow)>>3)&flowCondCacheMask]; e.flow == flow && e.skipTo != nil {
				meta := e.meta
				eMask := meta & flowCondMaskAll
				eFlags := uint8((meta >> 54) & 3)
				eDepth := int(meta >> 56)
				if ((eMask == 0 && flags&ast.FlowFlagsCall != 0) || (refBit != 0 && eMask&refBit == 0)) && f.depth+skippedDepth+eDepth < 1900 && (eFlags == 0 || (nonAuto && len(f.reduceLabels) == 0)) {
					if eFlags != 0 {
						sawBranch = true
					}
					flow = e.skipTo
					skippedDepth += eDepth
					continue
				}
			}
		}
		switch {
		case flags&ast.FlowFlagsAssignment != 0:
			if flow.Skip != nil && f.nameHash != 0 {
				if before := flow.Skip.Before(f.nameHash, flow); before != nil {
					flow = before
					continue
				}
			}
			if refIsIdent {
				node := flow.Node
				if node.Kind == ast.KindIdentifier {
					if node.AsIdentifier().Text != ref.AsIdentifier().Text {
						flow = flow.Antecedent
						continue
					}
				} else if node.Kind == ast.KindVariableDeclaration && node.Parent != nil && node.Parent.Parent != nil && node.Parent.Parent.Kind == ast.KindVariableStatement {
					if name := node.Name(); name.Kind == ast.KindIdentifier && name.AsIdentifier().Text != ref.AsIdentifier().Text {
						flow = flow.Antecedent
						continue
					}
				}
			}
			ft := c.getTypeAtFlowAssignment(f, flow)
			if ft.t == nil {
				flow = flow.Antecedent
				continue
			}
			resT, resInc = ft.t, ft.incomplete
		case flags&ast.FlowFlagsCall != 0:
			ft := c.getTypeAtFlowCall(f, flow)
			if ft.t == nil {
				c.recordFlowCallNoEffect(flow)
				flow = flow.Antecedent
				continue
			}
			resT, resInc = ft.t, ft.incomplete
		case flags&ast.FlowFlagsCondition != 0:
			ft := c.getTypeAtFlowCondition(f, flow)
			resT, resInc = ft.t, ft.incomplete
		case flags&ast.FlowFlagsSwitchClause != 0:
			ft := c.getTypeAtSwitchClause(f, flow)
			if c.condCache == nil || c.condCache[(words.Of(flow)>>3)&flowCondCacheMask].flow != flow {
				c.recordFlowSwitchClause(flow)
			}
			resT, resInc = ft.t, ft.incomplete
		case flags&ast.FlowFlagsBranchLabel != 0:
			if len(f.reduceLabels) == 0 {
				antecedents := flow.Antecedents
				if antecedents.Next == nil {
					flow = antecedents.Flow
					continue
				}
				ft := c.getTypeAtFlowBranchLabel(f, flow, antecedents)
				if c.condCache == nil {
					c.recordFlowBranch(flow)
				} else if e := &c.condCache[(words.Of(flow)>>3)&flowCondCacheMask]; e.flow != flow || uint8((e.meta>>54)&3) == flowCondSeenOnce {
					c.recordFlowBranch(flow)
				}
				resT, resInc = ft.t, ft.incomplete
			} else {
				antecedents := getBranchLabelAntecedentsOf(flow, f)
				if antecedents.Next == nil {
					flow = antecedents.Flow
					continue
				}
				ft := c.getTypeAtFlowBranchLabel(f, flow, antecedents)
				resT, resInc = ft.t, ft.incomplete
			}
		case flags&ast.FlowFlagsLoopLabel != 0:
			if flow.Antecedents.Next == nil {
				flow = flow.Antecedents.Flow
				continue
			}
			ft := c.getTypeAtFlowLoopLabel(f, flow)
			resT, resInc = ft.t, ft.incomplete
		case flags&ast.FlowFlagsArrayMutation != 0:
			if nonAuto {
				flow = flow.Antecedent
				continue
			}
			ft := c.getTypeAtFlowArrayMutation(f, flow)
			if ft.t == nil {
				flow = flow.Antecedent
				continue
			}
			resT, resInc = ft.t, ft.incomplete
		case flags&ast.FlowFlagsReduceLabel != 0:
			ft := c.getTypeAtFlowReduceLabelSlow(f, flow)
			resT, resInc = ft.t, ft.incomplete
		case flags&ast.FlowFlagsStart != 0:
			container := flow.Node
			if container != nil && container != f.flowContainer && !ast.IsPropertyAccessExpression(ref) && !ast.IsElementAccessExpression(ref) && !(ref.Kind == ast.KindThisKeyword && !ast.IsArrowFunction(container)) {
				flow = container.FlowNodeData().FlowNode
				continue
			}
			resT = f.initialType
		default:
			resT = c.convertAutoToAny(f.declaredType)
		}
		if sawBranch {
			resT, resInc = c.finishFlowBranch(f, resT, resInc)
		}
		if sharedFlow != nil {
			c.recordSharedFlowSlow(f, sharedFlow, resT, resInc)
		}
		f.depth--
		return FlowType{t: resT, incomplete: resInc}
	}""")
    fl.text += """
func getBranchLabelAntecedentsOf(flow *ast.FlowNode, f *FlowState) *ast.FlowList {
	return getBranchLabelAntecedents(flow, f.reduceLabels)
}

func (c *Checker) getTypeAtFlowReduceLabelSlow(f *FlowState, flow *ast.FlowNode) FlowType {
	f.reduceLabels = append(f.reduceLabels, flow.Node.AsFlowReduceLabelData())
	ft := c.getTypeAtFlowNode(f, flow.Antecedent)
	f.reduceLabels = f.reduceLabels[:len(f.reduceLabels)-1]
	return ft
}

func (c *Checker) getTypeAtFlowNodeDepthLimitSlow(f *FlowState) FlowType {
	c.flowAnalysisDisabled = true
	c.reportFlowControlError(f.reference)
	return FlowType{t: c.errorType}
}

func (c *Checker) recordSharedFlowSlow(f *FlowState, sharedFlow *ast.FlowNode, resT *Type, resInc bool) {
	f.sharedMask |= uint64(1) << ((words.Of(sharedFlow) >> 3) & 63)
	t := FlowType{t: resT, incomplete: resInc}
	c.sharedFlows = append(c.sharedFlows, SharedFlow{flow: sharedFlow, flowType: t})
	if f.sharedCount > 0 {
		f.putSharedFlow(sharedFlow, t)
	} else if len(c.sharedFlows)-f.sharedFlowStart > 8 {
		f.promoteSharedFlows(c.sharedFlows[f.sharedFlowStart:])
	}
}
"""
    # 4. Checker.createUnionOrIntersectionProperty: precomputed-hash 0/1-prop fast loop (no modifier/readonly work on single-symbol & empty intersections) + Combine/Slow/ManySlow helpers + getUnionType2.
    ch.body("Checker.createUnionOrIntersectionProperty", """	return c.createUnionOrIntersectionPropertyHashed(containingType, name, ast.HashKey(name), skipObjectFunctionPropertyAugment)""")
    ch.text += """
func (c *Checker) createUnionOrIntersectionPropertyHashed(containingType *Type, name string, nameHash uint32, skipObjectFunctionPropertyAugment bool) *ast.Symbol {
	isUnion := containingType.flags&TypeFlagsUnion != 0
	var singleProp *ast.Symbol
	objFilter := c.globalObjectFilter
	types := containingType.Types()
	for i, current := range types {
		var prop *ast.Symbol
		var t *Type
		if member, ok := getValueMemberOfResolvedObjectTypeHashed(current, name, nameHash, skipObjectFunctionPropertyAugment); ok {
			prop = member
			t = current
		} else if !skipObjectFunctionPropertyAugment && current.flags == TypeFlagsObject &&
			current.objectFlags&(ObjectFlagsMapped|ObjectFlagsMembersResolved) == ObjectFlagsMembersResolved &&
			current != c.anyFunctionType &&
			(current.symbol == nil || current.symbol.Flags()&ast.SymbolFlagsValueModule == 0) &&
			objFilter != 0 && !objFilter.MayHaveHash(nameHash) &&
			len(current.AsStructuredType().getSignatures()) == 0 {
			m := current.AsStructuredType().getMemberHashed(name, nameHash)
			if m == nil {
				t = current
			} else if m.Flags()&ast.SymbolFlagsValue != 0 {
				prop = m
				t = current
			} else {
				t = current
			}
		} else {
			t = c.getApparentType(current)
			if c.isErrorType(t) || t.flags&TypeFlagsNever != 0 {
				continue
			}
			var flags uint32
			if skipObjectFunctionPropertyAugment {
				flags = 1
			}
			prop = c.getPropertyOfApparentTypeHashed(c.getReducedApparentType(t), name, nameHash, flags)
		}
		if prop == nil {
			if !isUnion {
				continue
			}
			return c.createUnionOrIntersectionPropertyCombine(containingType, name, nameHash, skipObjectFunctionPropertyAugment, singleProp, i, t, nil)
		}
		if prop == singleProp {
			continue
		}
		if singleProp != nil || (prop.CheckFlags()&ast.CheckFlagsNoModifiers == 0 && core.Some(prop.Declarations(), ast.IsCallExpression)) {
			return c.createUnionOrIntersectionPropertyCombine(containingType, name, nameHash, skipObjectFunctionPropertyAugment, singleProp, i, t, prop)
		}
		singleProp = prop
	}
	return singleProp
}

func (c *Checker) createUnionOrIntersectionPropertyCombine(containingType *Type, name string, nameHash uint32, skipObjectFunctionPropertyAugment bool, singleProp *ast.Symbol, startIdx int, firstT *Type, firstProp *ast.Symbol) *ast.Symbol {
	propFlags := ast.SymbolFlagsNone
	var secondProp *ast.Symbol
	var firstIndexType *Type
	isUnion := containingType.flags&TypeFlagsUnion != 0
	var checkFlags ast.CheckFlags
	var optionalFlag ast.SymbolFlags
	if !isUnion {
		checkFlags = ast.CheckFlagsReadonly
		optionalFlag = ast.SymbolFlagsOptional
	}
	syntheticFlag := ast.CheckFlagsSyntheticMethod
	mergedInstantiations := false
	addPropMeta := func(prop *ast.Symbol) {
		pflags := prop.Flags()
		pcheck := prop.CheckFlags()
		var modifiers, writeModifiers ast.ModifierFlags
		if pcheck&(ast.CheckFlagsNoModifiers|ast.CheckFlagsSynthetic) != ast.CheckFlagsNoModifiers {
			modifiers = getDeclarationModifierFlagsFromSymbol(prop)
			writeModifiers = modifiers
			if pcheck&ast.CheckFlagsSynthetic != 0 || pflags&ast.SymbolFlagsAccessor != 0 {
				writeModifiers = getDeclarationModifierFlagsFromSymbolEx(prop, true /*isWrite*/)
			}
		}
		if pflags&ast.SymbolFlagsClassMember != 0 {
			if isUnion {
				optionalFlag |= pflags & ast.SymbolFlagsOptional
			} else {
				optionalFlag &= pflags
			}
		}
		if isUnion {
			if checkFlags&ast.CheckFlagsReadonly == 0 && c.isReadonlySymbol(prop) {
				checkFlags |= ast.CheckFlagsReadonly
			}
		} else if checkFlags&ast.CheckFlagsReadonly != 0 && !c.isReadonlySymbol(prop) {
			checkFlags &^= ast.CheckFlagsReadonly
		}
		if modifiers&ast.ModifierFlagsProtected != 0 && modifiers&ast.ModifierFlagsPublic == 0 {
			checkFlags |= ast.CheckFlagsContainsProtected
		} else if modifiers&ast.ModifierFlagsPrivate != 0 && modifiers&ast.ModifierFlagsPublic == 0 {
			checkFlags |= ast.CheckFlagsContainsPrivate
		} else {
			checkFlags |= ast.CheckFlagsContainsPublic
		}
		if writeModifiers&ast.ModifierFlagsProtected != 0 && writeModifiers&ast.ModifierFlagsPublic == 0 {
			checkFlags |= ast.CheckFlagsContainsWriteProtected
		} else if writeModifiers&ast.ModifierFlagsPrivate != 0 && writeModifiers&ast.ModifierFlagsPublic == 0 {
			checkFlags |= ast.CheckFlagsContainsWritePrivate
		} else {
			checkFlags |= ast.CheckFlagsContainsWritePublic
		}
		if modifiers&ast.ModifierFlagsStatic != 0 {
			checkFlags |= ast.CheckFlagsContainsStatic
		}
		if !isPrototypeProperty(prop) {
			syntheticFlag = ast.CheckFlagsSyntheticProperty
		}
	}
	if singleProp != nil {
		propFlags = core.OrElse(singleProp.Flags()&ast.SymbolFlagsAccessor, ast.SymbolFlagsProperty)
		addPropMeta(singleProp)
	}
	types := containingType.Types()
	for i := startIdx; i < len(types); i++ {
		var t *Type
		var prop *ast.Symbol
		if i == startIdx {
			t, prop = firstT, firstProp
		} else {
			current := types[i]
			if member, ok := getValueMemberOfResolvedObjectTypeHashed(current, name, nameHash, skipObjectFunctionPropertyAugment); ok {
				prop = member
				t = current
			} else {
				t = c.getApparentType(current)
				if c.isErrorType(t) || t.flags&TypeFlagsNever != 0 {
					continue
				}
				var flags uint32
				if skipObjectFunctionPropertyAugment {
					flags = 1
				}
				prop = c.getPropertyOfApparentTypeHashed(c.getReducedApparentType(t), name, nameHash, flags)
			}
		}
		if prop != nil {
			pflags := prop.Flags()
			if singleProp == nil {
				singleProp = prop
				propFlags = core.OrElse(pflags&ast.SymbolFlagsAccessor, ast.SymbolFlagsProperty)
			} else if prop != singleProp {
				isInstantiation := c.getTargetSymbol(prop) == c.getTargetSymbol(singleProp)
				if isInstantiation && c.compareProperties(singleProp, prop, compareTypesEqual) == TernaryTrue {
					mergedInstantiations = singleProp.Parent() != nil && len(c.getLocalTypeParametersOfClassOrInterfaceOrTypeAlias(singleProp.Parent())) != 0
				} else if secondProp == nil {
					secondProp = prop
				} else if prop != secondProp {
					return c.createUnionOrIntersectionPropertyManySlow(containingType, name, skipObjectFunctionPropertyAugment)
				}
				if propFlags&ast.SymbolFlagsAccessor != 0 && (pflags&ast.SymbolFlagsAccessor != (propFlags & ast.SymbolFlagsAccessor)) {
					propFlags = (propFlags &^ ast.SymbolFlagsAccessor) | ast.SymbolFlagsProperty
				}
			}
			addPropMeta(prop)
		} else if isUnion {
			var indexInfo *IndexInfo
			if !isLateBoundName(name) {
				indexInfo = c.getApplicableIndexInfoForName(t, name)
			}
			if indexInfo != nil {
				propFlags = propFlags&^ast.SymbolFlagsAccessor | ast.SymbolFlagsProperty
				checkFlags |= ast.CheckFlagsWritePartial | core.IfElse(indexInfo.isReadonly, ast.CheckFlagsReadonly, 0)
				var idxType *Type
				if isTupleType(t) {
					idxType = c.getRestTypeOfTupleType(t)
					if idxType == nil {
						idxType = c.undefinedType
					}
				} else {
					idxType = indexInfo.valueType
				}
				if firstIndexType != nil {
					return c.createUnionOrIntersectionPropertyManySlow(containingType, name, skipObjectFunctionPropertyAugment)
				}
				firstIndexType = idxType
			} else if isObjectLiteralType(t) && t.objectFlags&ObjectFlagsContainsSpread == 0 {
				checkFlags |= ast.CheckFlagsWritePartial
				if firstIndexType != nil {
					return c.createUnionOrIntersectionPropertyManySlow(containingType, name, skipObjectFunctionPropertyAugment)
				}
				firstIndexType = c.undefinedType
			} else {
				checkFlags |= ast.CheckFlagsReadPartial
			}
		}
	}
	if singleProp == nil {
		return nil
	}
	if secondProp == nil && checkFlags&ast.CheckFlagsReadPartial == 0 && firstIndexType == nil {
		if !mergedInstantiations {
			return singleProp
		}
		return c.createUnionOrIntersectionPropertyCloneSlow(containingType, singleProp)
	}
	return c.createUnionOrIntersectionPropertySlow(containingType, name, isUnion, singleProp, secondProp, firstIndexType, propFlags, optionalFlag, checkFlags, syntheticFlag)
}
"""
    ch.text += """
func (c *Checker) createUnionOrIntersectionPropertyCloneSlow(containingType *Type, singleProp *ast.Symbol) *ast.Symbol {
	var singlePropType *Type
	var singlePropMapper *TypeMapper
	if singleProp.Flags()&ast.SymbolFlagsTransient != 0 {
		links := c.linksOf(singleProp)
		singlePropType = links.resolvedType
		singlePropMapper = links.mapper
	}
	clone := c.createSymbolWithType(singleProp, singlePropType)
	if singleProp.ValueDeclaration() != nil {
		clone.SetParent(singleProp.ValueDeclaration().Symbol().Parent())
	}
	links := c.linksOf(clone)
	links.setContainingType(c, containingType)
	links.mapper = singlePropMapper
	links.setWriteType(c, c.getWriteTypeOfSymbol(singleProp))
	return clone
}

func hasCommonDeclarationPair(a, b *ast.Symbol) bool {
	da := a.Declarations()
	db := b.Declarations()
	if len(da) == 0 || len(db) == 0 {
		return false
	}
	for _, d := range da {
		if slices.Contains(db, d) {
			return true
		}
	}
	return false
}

func (c *Checker) createUnionOrIntersectionPropertySlow(containingType *Type, name string, isUnion bool, singleProp *ast.Symbol, secondProp *ast.Symbol, firstIndexType *Type, propFlags ast.SymbolFlags, optionalFlag ast.SymbolFlags, checkFlags ast.CheckFlags, syntheticFlag ast.CheckFlags) *ast.Symbol {
	if isUnion &&
		checkFlags&(ast.CheckFlagsContainsPrivate|ast.CheckFlagsContainsProtected|ast.CheckFlagsContainsWritePrivate|ast.CheckFlagsContainsWriteProtected) != 0 &&
		!(secondProp != nil && hasCommonDeclarationPair(singleProp, secondProp)) {
		if checkFlags&(ast.CheckFlagsContainsPrivate|ast.CheckFlagsContainsProtected) != 0 {
			return nil
		}
		if checkFlags&ast.CheckFlagsContainsWritePrivate != 0 {
			checkFlags &^= ast.CheckFlagsContainsWritePublic | ast.CheckFlagsContainsWriteProtected
		} else if checkFlags&ast.CheckFlagsContainsWriteProtected != 0 {
			checkFlags &^= ast.CheckFlagsContainsWritePublic
		}
	}
	var declarations []*ast.Node
	firstValueDeclaration := singleProp.ValueDeclaration()
	hasNonUniformValueDeclaration := false
	for _, declaration := range singleProp.Declarations() {
		declarations = core.AppendIfUnique(declarations, declaration)
	}
	t0 := c.getTypeOfSymbol(singleProp)
	firstType := t0
	nameType := c.linksOf(singleProp).getNameType()
	w0 := c.getWriteTypeOfSymbol(singleProp)
	hasWriteDiff := w0 != t0
	if isLiteralType(t0) || c.isPatternLiteralType(t0) {
		checkFlags |= ast.CheckFlagsHasLiteralType
	}
	if t0.flags&TypeFlagsNever != 0 && t0 != c.uniqueLiteralType {
		checkFlags |= ast.CheckFlagsHasNeverType
	}
	var t1, w1 *Type
	nProps := 1
	if secondProp != nil {
		nProps = 2
		if firstValueDeclaration == nil {
			firstValueDeclaration = secondProp.ValueDeclaration()
		} else if secondProp.ValueDeclaration() != nil && secondProp.ValueDeclaration() != firstValueDeclaration {
			hasNonUniformValueDeclaration = true
		}
		for _, declaration := range secondProp.Declarations() {
			declarations = core.AppendIfUnique(declarations, declaration)
		}
		t1 = c.getTypeOfSymbol(secondProp)
		w1 = c.getWriteTypeOfSymbol(secondProp)
		if w1 != t1 {
			hasWriteDiff = true
		}
		if t1 != firstType {
			checkFlags |= ast.CheckFlagsHasNonUniformType
		}
		if isLiteralType(t1) || c.isPatternLiteralType(t1) {
			checkFlags |= ast.CheckFlagsHasLiteralType
		}
		if t1.flags&TypeFlagsNever != 0 && t1 != c.uniqueLiteralType {
			checkFlags |= ast.CheckFlagsHasNeverType
		}
	}
	totalTypes := nProps
	if firstIndexType != nil {
		totalTypes++
	}
	result := c.newSymbolEx(propFlags|optionalFlag, name, checkFlags|syntheticFlag)
	result.SetDeclarations(declarations)
	if !hasNonUniformValueDeclaration && firstValueDeclaration != nil {
		result.SetValueDeclaration(firstValueDeclaration)
		result.SetParent(firstValueDeclaration.Symbol().Parent())
	}
	links := c.linksOf(result)
	links.setContainingType(c, containingType)
	links.setNameType(c, nameType)
	if totalTypes > 2 {
		propTypes := []*Type{t0, t1, firstIndexType}
		var writeTypes []*Type
		if hasWriteDiff {
			writeTypes = []*Type{w0, w1}
		}
		result.SetCheckFlags(result.CheckFlags() | ast.CheckFlagsDeferredType)
		deferred := c.deferredLinksOf(result)
		deferred.parent = containingType
		deferred.constituents = propTypes
		deferred.writeConstituents = writeTypes
		return result
	}
	if totalTypes == 2 {
		second := t1
		if second == nil {
			second = firstIndexType
		}
		if isUnion {
			links.resolvedType = c.getUnionType2(t0, second)
		} else {
			links.resolvedType = c.getIntersectionType([]*Type{t0, second})
		}
	} else {
		if isUnion {
			links.resolvedType = c.getUnionType([]*Type{t0})
		} else {
			links.resolvedType = c.getIntersectionType([]*Type{t0})
		}
	}
	if hasWriteDiff {
		if nProps == 2 {
			if isUnion {
				links.setWriteType(c, c.getUnionType2(w0, w1))
			} else {
				links.setWriteType(c, c.getIntersectionType([]*Type{w0, w1}))
			}
		} else {
			if isUnion {
				links.setWriteType(c, c.getUnionType([]*Type{w0}))
			} else {
				links.setWriteType(c, c.getIntersectionType([]*Type{w0}))
			}
		}
	}
	return result
}

func (c *Checker) createUnionOrIntersectionPropertyManySlow(containingType *Type, name string, skipObjectFunctionPropertyAugment bool) *ast.Symbol {
	propFlags := ast.SymbolFlagsNone
	var singleProp *ast.Symbol
	var propList []*ast.Symbol
	var propMap map[*ast.Symbol]struct{}
	var indexTypes []*Type
	isUnion := containingType.flags&TypeFlagsUnion != 0
	var checkFlags ast.CheckFlags
	var optionalFlag ast.SymbolFlags
	if !isUnion {
		checkFlags = ast.CheckFlagsReadonly
		optionalFlag = ast.SymbolFlagsOptional
	}
	syntheticFlag := ast.CheckFlagsSyntheticMethod
	mergedInstantiations := false
	nameHash := ast.HashKey(name)
	for _, current := range containingType.Types() {
		t := current
		var prop *ast.Symbol
		if member, ok := getValueMemberOfResolvedObjectTypeHashed(current, name, nameHash, skipObjectFunctionPropertyAugment); ok {
			prop = member
		} else {
			t = c.getApparentType(current)
			if c.isErrorType(t) || t.flags&TypeFlagsNever != 0 {
				continue
			}
			prop = c.getPropertyOfTypeEx(t, name, skipObjectFunctionPropertyAugment, false)
		}
		var modifiers ast.ModifierFlags
		if prop != nil {
			pflags := prop.Flags()
			pcheck := prop.CheckFlags()
			fastNoMods := false
			if pcheck&ast.CheckFlagsSynthetic == 0 && pflags&(ast.SymbolFlagsPrototype|ast.SymbolFlagsAccessor) == 0 &&
				(prop.Parent() == nil || prop.Parent().Flags()&ast.SymbolFlagsClass == 0) {
				vd := prop.ValueDeclaration()
				if vd == nil || vd.Kind == ast.KindPropertyAssignment || vd.Kind == ast.KindShorthandPropertyAssignment ||
					(vd.Kind == ast.KindPropertySignature && vd.AsPropertySignatureDeclaration().Modifiers() == nil) ||
					(vd.Kind == ast.KindMethodSignature && vd.AsMethodSignatureDeclaration().Modifiers() == nil) {
					fastNoMods = true
				}
			}
			var writeModifiers ast.ModifierFlags
			if !fastNoMods {
				modifiers = getDeclarationModifierFlagsFromSymbol(prop)
				writeModifiers = modifiers
				if pcheck&ast.CheckFlagsSynthetic != 0 || pflags&ast.SymbolFlagsAccessor != 0 {
					writeModifiers = getDeclarationModifierFlagsFromSymbolEx(prop, true /*isWrite*/)
				}
			}
			if pflags&ast.SymbolFlagsClassMember != 0 {
				if isUnion {
					optionalFlag |= pflags & ast.SymbolFlagsOptional
				} else {
					optionalFlag &= pflags
				}
			}
			if singleProp == nil {
				singleProp = prop
				propFlags = core.OrElse(pflags&ast.SymbolFlagsAccessor, ast.SymbolFlagsProperty)
			} else if prop != singleProp {
				isInstantiation := c.getTargetSymbol(prop) == c.getTargetSymbol(singleProp)
				if isInstantiation && c.compareProperties(singleProp, prop, compareTypesEqual) == TernaryTrue {
					mergedInstantiations = singleProp.Parent() != nil && len(c.getLocalTypeParametersOfClassOrInterfaceOrTypeAlias(singleProp.Parent())) != 0
				} else {
					if len(propList) == 0 {
						propList = append(propList, singleProp, prop)
					} else if propMap != nil {
						if _, ok := propMap[prop]; !ok {
							propMap[prop] = struct{}{}
							propList = append(propList, prop)
						}
					} else if !slices.Contains(propList, prop) {
						propList = append(propList, prop)
						if len(propList) > 16 {
							propMap = c.getScratchSymbolSet()
							for _, p := range propList {
								propMap[p] = struct{}{}
							}
						}
					}
				}
				if propFlags&ast.SymbolFlagsAccessor != 0 && (pflags&ast.SymbolFlagsAccessor != (propFlags & ast.SymbolFlagsAccessor)) {
					propFlags = (propFlags &^ ast.SymbolFlagsAccessor) | ast.SymbolFlagsProperty
				}
			}
			if isUnion {
				if checkFlags&ast.CheckFlagsReadonly == 0 && c.isReadonlySymbol(prop) {
					checkFlags |= ast.CheckFlagsReadonly
				}
			} else if checkFlags&ast.CheckFlagsReadonly != 0 && !c.isReadonlySymbol(prop) {
				checkFlags &^= ast.CheckFlagsReadonly
			}
			if modifiers&ast.ModifierFlagsProtected != 0 && modifiers&ast.ModifierFlagsPublic == 0 {
				checkFlags |= ast.CheckFlagsContainsProtected
			} else if modifiers&ast.ModifierFlagsPrivate != 0 && modifiers&ast.ModifierFlagsPublic == 0 {
				checkFlags |= ast.CheckFlagsContainsPrivate
			} else {
				checkFlags |= ast.CheckFlagsContainsPublic
			}
			if writeModifiers&ast.ModifierFlagsProtected != 0 && writeModifiers&ast.ModifierFlagsPublic == 0 {
				checkFlags |= ast.CheckFlagsContainsWriteProtected
			} else if writeModifiers&ast.ModifierFlagsPrivate != 0 && writeModifiers&ast.ModifierFlagsPublic == 0 {
				checkFlags |= ast.CheckFlagsContainsWritePrivate
			} else {
				checkFlags |= ast.CheckFlagsContainsWritePublic
			}
			if modifiers&ast.ModifierFlagsStatic != 0 {
				checkFlags |= ast.CheckFlagsContainsStatic
			}
			if !isPrototypeProperty(prop) {
				syntheticFlag = ast.CheckFlagsSyntheticProperty
			}
		} else if isUnion {
			var indexInfo *IndexInfo
			if !isLateBoundName(name) {
				indexInfo = c.getApplicableIndexInfoForName(t, name)
			}
			if indexInfo != nil {
				propFlags = propFlags&^ast.SymbolFlagsAccessor | ast.SymbolFlagsProperty
				checkFlags |= ast.CheckFlagsWritePartial | core.IfElse(indexInfo.isReadonly, ast.CheckFlagsReadonly, 0)
				if isTupleType(t) {
					indexType := c.getRestTypeOfTupleType(t)
					if indexType == nil {
						indexType = c.undefinedType
					}
					indexTypes = append(indexTypes, indexType)
				} else {
					indexTypes = append(indexTypes, indexInfo.valueType)
				}
			} else if isObjectLiteralType(t) && t.objectFlags&ObjectFlagsContainsSpread == 0 {
				checkFlags |= ast.CheckFlagsWritePartial
				indexTypes = append(indexTypes, c.undefinedType)
			} else {
				checkFlags |= ast.CheckFlagsReadPartial
			}
		}
	}
	if propMap != nil {
		c.putScratchSymbolSet(propMap)
	}
	if singleProp == nil {
		return nil
	}
	if isUnion &&
		(len(propList) != 0 || checkFlags&ast.CheckFlagsPartial != 0) &&
		checkFlags&(ast.CheckFlagsContainsPrivate|ast.CheckFlagsContainsProtected|ast.CheckFlagsContainsWritePrivate|ast.CheckFlagsContainsWriteProtected) != 0 &&
		!(len(propList) != 0 && c.hasCommonDeclarationSlice(propList)) {
		if checkFlags&(ast.CheckFlagsContainsPrivate|ast.CheckFlagsContainsProtected) != 0 {
			return nil
		}
		if checkFlags&ast.CheckFlagsContainsWritePrivate != 0 {
			checkFlags &^= ast.CheckFlagsContainsWritePublic | ast.CheckFlagsContainsWriteProtected
		} else if checkFlags&ast.CheckFlagsContainsWriteProtected != 0 {
			checkFlags &^= ast.CheckFlagsContainsWritePublic
		}
	}
	if len(propList) == 0 && checkFlags&ast.CheckFlagsReadPartial == 0 && len(indexTypes) == 0 {
		if !mergedInstantiations {
			return singleProp
		}
		return c.createUnionOrIntersectionPropertyCloneSlow(containingType, singleProp)
	}
	if len(propList) == 0 {
		propList = append(propList, singleProp)
	}
	var declarations []*ast.Node
	var firstType *Type
	var nameType *Type
	var propTypes []*Type
	var writeTypes []*Type
	var firstValueDeclaration *ast.Node
	var hasNonUniformValueDeclaration bool
	for _, prop := range propList {
		if firstValueDeclaration == nil {
			firstValueDeclaration = prop.ValueDeclaration()
		} else if prop.ValueDeclaration() != nil && prop.ValueDeclaration() != firstValueDeclaration {
			hasNonUniformValueDeclaration = true
		}
		for _, declaration := range prop.Declarations() {
			declarations = core.AppendIfUnique(declarations, declaration)
		}
		t := c.getTypeOfSymbol(prop)
		if firstType == nil {
			firstType = t
			nameType = c.linksOf(prop).getNameType()
		}
		writeType := c.getWriteTypeOfSymbol(prop)
		if writeTypes != nil || writeType != t {
			if writeTypes == nil {
				writeTypes = slices.Clone(propTypes)
			}
			writeTypes = append(writeTypes, writeType)
		}
		if t != firstType {
			checkFlags |= ast.CheckFlagsHasNonUniformType
		}
		if isLiteralType(t) || c.isPatternLiteralType(t) {
			checkFlags |= ast.CheckFlagsHasLiteralType
		}
		if t.flags&TypeFlagsNever != 0 && t != c.uniqueLiteralType {
			checkFlags |= ast.CheckFlagsHasNeverType
		}
		propTypes = append(propTypes, t)
	}
	propTypes = append(propTypes, indexTypes...)
	result := c.newSymbolEx(propFlags|optionalFlag, name, checkFlags|syntheticFlag)
	result.SetDeclarations(declarations)
	if !hasNonUniformValueDeclaration && firstValueDeclaration != nil {
		result.SetValueDeclaration(firstValueDeclaration)
		result.SetParent(firstValueDeclaration.Symbol().Parent())
	}
	links := c.linksOf(result)
	links.setContainingType(c, containingType)
	links.setNameType(c, nameType)
	if len(propTypes) > 2 {
		result.SetCheckFlags(result.CheckFlags() | ast.CheckFlagsDeferredType)
		deferred := c.deferredLinksOf(result)
		deferred.parent = containingType
		deferred.constituents = propTypes
		deferred.writeConstituents = writeTypes
		return result
	}
	if isUnion {
		links.resolvedType = c.getUnionType(propTypes)
	} else {
		links.resolvedType = c.getIntersectionType(propTypes)
	}
	if writeTypes != nil {
		if isUnion {
			links.setWriteType(c, c.getUnionType(writeTypes))
		} else {
			links.setWriteType(c, c.getIntersectionType(writeTypes))
		}
	}
	return result
}
"""
    # 5. Checker.getPropertyTypeForIndexType: split clean fast path (no shadow stack, no error slice allocs) from Slow.
    ch.sub("func (c *Checker) getPropertyTypeForIndexType(originalObjectType *Type, objectType *Type, indexType *Type, fullIndexType *Type, accessNode *ast.Node, accessFlags AccessFlags) *Type {\n",
           """func (c *Checker) getPropertyTypeForIndexType(originalObjectType *Type, objectType *Type, indexType *Type, fullIndexType *Type, accessNode *ast.Node, accessFlags AccessFlags) *Type {
	if accessNode == nil && accessFlags&AccessFlagsContextual == 0 {
		propName := c.getPropertyNameFromIndex(indexType, nil)
		if propName != ast.InternalSymbolNameMissing {
			if prop := c.getPropertyOfType(objectType, propName); prop != nil {
				if accessFlags&AccessFlagsWriting != 0 {
					return c.getWriteTypeOfSymbol(prop)
				}
				return c.getTypeOfSymbol(prop)
			}
		}
	} else if accessNode != nil && !ast.IsElementAccessExpression(accessNode) && !ast.IsPrivateIdentifier(accessNode) && accessFlags&AccessFlagsContextual == 0 {
		propName := c.getPropertyNameFromIndex(indexType, accessNode)
		if propName != ast.InternalSymbolNameMissing {
			if prop := c.getPropertyOfType(objectType, propName); prop != nil &&
				(accessFlags&AccessFlagsReportDeprecated == 0 || len(prop.Declarations()) == 0 || !c.isDeprecatedSymbol(prop)) {
				var propType *Type
				if accessFlags&AccessFlagsWriting != 0 {
					propType = c.getWriteTypeOfSymbol(prop)
				} else {
					propType = c.getTypeOfSymbol(prop)
				}
				if ast.IsIndexedAccessTypeNode(accessNode) && c.containsMissingType(propType) {
					return c.getUnionType2(propType, c.undefinedType)
				}
				return propType
			}
		}
	}
	return c.getPropertyTypeForIndexTypeSlow(originalObjectType, objectType, indexType, fullIndexType, accessNode, accessFlags)
}

func (c *Checker) getPropertyTypeForIndexTypeSlow(originalObjectType *Type, objectType *Type, indexType *Type, fullIndexType *Type, accessNode *ast.Node, accessFlags AccessFlags) *Type {
""")
    # Wave 26: Eliminate per-call new_words(1) boxing of excludedProperties in propertiesRelatedTo/excludeProperties,
    # add reportErrors=true reverse property walk in exact target order, and route getIntersectionTypeEx &
    # getTypeOfPropertyOfContextualTypeEx through per-checker L2 memos.
    rel = files["checker/relater.go"]
    rel.sub("	if excludedProperties.Len() == 0 || len(properties) == 0 {\n",
            "	if len(excludedProperties.M) == 0 || len(properties) == 0 {\n")
    rel.sub("		if !excludedProperties.Has(prop.Name()) {\n",
            "		if _, excludedProp := excludedProperties.M[prop.Name()]; !excludedProp {\n")
    rel.sub("			canExcludeDiscriminants := excludedProperties.Len() != 0\n",
            "			canExcludeDiscriminants := len(excludedProperties.M) != 0\n")
    rel.sub("					if canExcludeDiscriminants && excludedProperties.Has(strconv.Itoa(sourcePosition)) {\n",
            "					if canExcludeDiscriminants {\n\t\t\t\t\t\tif _, ok := excludedProperties.M[strconv.Itoa(sourcePosition)]; ok {\n\t\t\t\t\t\t\tcontinue\n\t\t\t\t\t\t}\n\t\t\t\t\t}\n\t\t\t\t\tif false {\n")
    rel.text += """
type reversePropMatch struct {
	ti         int
	sourceProp *ast.Symbol
	targetProp *ast.Symbol
}

func (r *Relater) propertiesRelatedToReverseErr(source, target, apparentSource *Type, srcSt *StructuredType, srcProps []*ast.Symbol, targetNames *ast.SymbolMap, lazyTarget, tgtResolved *StructuredType, intersectionState IntersectionState) Ternary {
	targetFilter := targetNames.Filter()
	srcLazy := srcSt.getLazyState()
	if lazyTarget != nil {
		tgtResolved = lazyTarget
	}
	var matches []reversePropMatch
	nearT := 0
	for si, sp := range srcProps {
		if !targetFilter.MayHave(sp) {
			continue
		}
		if ti := targetNames.FindNamesakeAt(sp, nearT); ti >= 0 {
			nearT = ti + 1
			var tp *ast.Symbol
			if lazyTarget != nil {
				tp = lazyTarget.getPropertyAt(ti)
			} else if tgtResolved.members != nil {
				tp = targetNames.SymbolAt(ti)
			} else {
				tp = tgtResolved.getPropertyAt(ti)
			}
			if tp.Flags()&ast.SymbolFlagsPrototype == 0 && r.c.symbolIsValue(tp) {
				sourceProp := sp
				if srcLazy != nil {
					sourceProp = srcSt.getPropertyAt(si)
				}
				if sourceProp != nil && r.c.symbolIsValue(sourceProp) && sourceProp != tp {
					matches = append(matches, reversePropMatch{ti: ti, sourceProp: sourceProp, targetProp: tp})
				}
			}
		}
	}
	objFilter := r.c.globalObjectFilter
	if objFilter == 0 {
		r.c.resolveStructuredTypeMembers(r.c.globalObjectType)
		if m := namesOf(r.c.globalObjectType); m != nil {
			objFilter = m.Filter()
			r.c.globalObjectFilter = objFilter
		}
	}
	if objFilter == 0 || targetFilter&objFilter != 0 {
		r.c.resolveStructuredTypeMembers(r.c.globalObjectType)
		srcNames := namesOf(apparentSource)
		for _, gp := range r.c.getLayoutPropertiesOfType(r.c.globalObjectType) {
			if !targetFilter.MayHave(gp) {
				continue
			}
			if srcNames != nil && srcNames.Filter().MayHave(gp) {
				if si := srcNames.FindNamesake(gp); si >= 0 && r.c.symbolIsValue(srcNames.SymbolAt(si)) {
					continue
				}
			}
			if ti := targetNames.FindNamesake(gp); ti >= 0 {
				var tp *ast.Symbol
				if lazyTarget != nil {
					tp = lazyTarget.getPropertyAt(ti)
				} else if tgtResolved.members != nil {
					tp = targetNames.SymbolAt(ti)
				} else {
					tp = tgtResolved.getPropertyAt(ti)
				}
				if tp.Flags()&ast.SymbolFlagsPrototype == 0 && r.c.symbolIsValue(tp) && gp != tp {
					if sourceProp := r.c.getNamesakeOfObjectType(r.c.globalObjectType, tp); sourceProp != nil && sourceProp != tp {
						matches = append(matches, reversePropMatch{ti: ti, sourceProp: sourceProp, targetProp: tp})
					}
				}
			}
		}
	}
	for i := 1; i < len(matches); i++ {
		cur := matches[i]
		j := i - 1
		for j >= 0 && matches[j].ti > cur.ti {
			matches[j+1] = matches[j]
			j--
		}
		matches[j+1] = cur
	}
	result := TernaryTrue
	skipOpt := r.relation == r.c.comparableRelation
	for i := range matches {
		m := matches[i]
		related := r.propertyRelatedTo(source, target, m.sourceProp, m.targetProp, r.c.getNonMissingTypeOfSymbol, true, intersectionState, skipOpt)
		if related == TernaryFalse {
			return TernaryFalse
		}
		result &= related
	}
	return result
}
"""
    ch.sub("func (c *Checker) getTypeOfPropertyOfContextualTypeEx(", "func (c *Checker) getTypeOfPropertyOfContextualTypeExWorker(")
    # Wave 28/29/37: InferMemo (+ blindWalks), TagMemo, CompareTypes long-compare cache, isTypeSubsetOfUnion memo.
    inf = files["checker/inference.go"]
    inf.sub("	next              *InferenceState\n", "	found             uint32\n	next              *InferenceState\n")
    inf.body("Checker.isFromInferenceBlockedSource", """	if len(c.skipDirectInferenceNodes.M) == 0 || t.symbol == nil {
		return false
	}
	return core.Some(t.symbol.Declarations(), c.isSkipDirectInferenceNode)""")
    inf.body("Checker.inferFromProperties", """	if target.flags&TypeFlagsObject == 0 {
		return
	}
	resolvedTarget := c.resolveStructuredTypeMembers(target)
	var lazyTarget *StructuredType
	var properties []*ast.Symbol
	if resolvedTarget.members == nil && resolvedTarget.lazy != nil {
		lazyTarget = resolvedTarget
		properties = lazyTarget.lazy.layout.getLayoutProps()
	} else {
		properties = resolvedTarget.getProperties()
	}
	if len(properties) == 0 {
		return
	}
	apparentSource := c.getReducedApparentType(source)
	var possible ast.NameFilter
	var srcNames *ast.SymbolMap
	var srcResolved *StructuredType
	var sameSource *StructuredType
	useFast := false
	if apparentSource.flags&TypeFlagsObject != 0 && apparentSource.objectFlags&ObjectFlagsMembersResolved != 0 &&
		(apparentSource.symbol == nil || apparentSource.symbol.Flags()&ast.SymbolFlagsValueModule == 0) {
		srcResolved = apparentSource.AsStructuredType()
		srcNames = namesOf(apparentSource)
		if lazyTarget != nil && srcResolved.members == nil && srcResolved.lazy != nil && srcResolved.lazy.layout == lazyTarget.lazy.layout {
			sameSource = srcResolved
		} else {
			possible = c.possibleNames(apparentSource)
			useFast = true
		}
	}
	hasSkip := len(c.skipDirectInferenceNodes.M) != 0
	if sameSource != nil {
		for ti := range properties {
			sourceProp := sameSource.getPropertyAt(ti)
			if sourceProp != nil && (!hasSkip || !core.Some(sourceProp.Declarations(), c.isSkipDirectInferenceNode)) {
				targetProp := lazyTarget.getPropertyAt(ti)
				c.inferFromTypes(n, c.removeMissingType(c.getTypeOfSymbol(sourceProp), sourceProp.Flags()&ast.SymbolFlagsOptional != 0), c.removeMissingType(c.getTypeOfSymbol(targetProp), targetProp.Flags()&ast.SymbolFlagsOptional != 0))
			}
		}
		return
	}
	near := 0
	for ti, targetProp := range properties {
		var sourceProp *ast.Symbol
		if useFast {
			if !possible.MayHave(targetProp) {
				continue
			}
			if srcNames != nil {
				if si := srcNames.FindNamesakeAt(targetProp, near); si >= 0 {
					near = si + 1
					var s *ast.Symbol
					if srcResolved.members != nil {
						s = srcNames.SymbolAt(si)
					} else {
						s = srcResolved.getPropertyAt(si)
					}
					if c.symbolIsValue(s) {
						sourceProp = s
					} else {
						sourceProp = c.getNamesakeOfGlobalFallback(apparentSource, srcResolved, targetProp)
					}
				} else {
					sourceProp = c.getNamesakeOfGlobalFallback(apparentSource, srcResolved, targetProp)
				}
			} else {
				sourceProp = c.getNamesakeOfGlobalFallback(apparentSource, srcResolved, targetProp)
			}
		} else {
			sourceProp = c.getNamesakeOfApparentType(apparentSource, targetProp)
		}
		if sourceProp != nil && (!hasSkip || !core.Some(sourceProp.Declarations(), c.isSkipDirectInferenceNode)) {
			if lazyTarget != nil {
				targetProp = lazyTarget.getPropertyAt(ti)
			}
			c.inferFromTypes(n, c.removeMissingType(c.getTypeOfSymbol(sourceProp), sourceProp.Flags()&ast.SymbolFlagsOptional != 0), c.removeMissingType(c.getTypeOfSymbol(targetProp), targetProp.Flags()&ast.SymbolFlagsOptional != 0))
		}
	}""")
    inf.body("Checker.inferFromSignature", """	if source.flags&SignatureFlagsIsNonInferrable == 0 {
		saveBivariant := n.bivariant
		kind := ast.KindUnknown
		if target.declaration != nil {
			kind = target.declaration.Kind
		}
		n.bivariant = n.bivariant || kind == ast.KindMethodDeclaration || kind == ast.KindMethodSignature || kind == ast.KindConstructor
		sourceCount := c.getParameterCount(source)
		targetCount := c.getParameterCount(target)
		sourceRestType := c.getEffectiveRestType(source)
		targetRestType := c.getEffectiveRestType(target)
		targetNonRestCount := targetCount
		if targetRestType != nil {
			targetNonRestCount--
		}
		paramCount := targetNonRestCount
		if sourceRestType == nil {
			paramCount = min(sourceCount, targetNonRestCount)
		}
		sourceThisType := c.getThisTypeOfSignature(source)
		if sourceThisType != nil {
			targetThisType := c.getThisTypeOfSignature(target)
			if targetThisType != nil {
				c.inferFromContravariantTypesIfStrictFunctionTypes(n, sourceThisType, targetThisType)
			}
		}
		for i := range paramCount {
			c.inferFromContravariantTypesIfStrictFunctionTypes(n, c.getTypeAtPosition(source, i), c.getTypeAtPosition(target, i))
		}
		if targetRestType != nil {
			c.inferFromContravariantTypesIfStrictFunctionTypes(n, c.getRestTypeAtPosition(source, paramCount, c.isConstTypeVariable(targetRestType, 0) && !someType(targetRestType, c.isMutableArrayLikeType)), targetRestType)
		}
		n.bivariant = saveBivariant
	}
	targetTypePredicate := c.getTypePredicateOfSignature(target)
	if targetTypePredicate != nil {
		sourceTypePredicate := c.getTypePredicateOfSignature(source)
		if sourceTypePredicate != nil && c.typePredicateKindsMatch(sourceTypePredicate, targetTypePredicate) && sourceTypePredicate.t != nil && targetTypePredicate.t != nil {
			c.inferFromTypes(n, sourceTypePredicate.t, targetTypePredicate.t)
			return
		}
	}
	targetReturnType := c.getReturnTypeOfSignature(target)
	if c.couldContainTypeVariablesWorker(targetReturnType) {
		c.inferFromTypes(n, c.getReturnTypeOfSignature(source), targetReturnType)
	}""")
    ch.sub("""				if !isFromBindingPattern {
					// We clone the inference context to avoid disturbing a resolution in progress for an
					// outer call expression. Effectively we just want a snapshot of whatever has been
					// inferred for any outer call expression so far.
					outerMapper := c.getMapperFromContext(c.cloneInferenceContext(outerContext, InferenceFlagsNoDefault))
					instantiatedType := c.instantiateType(contextualType, outerMapper)
					// If the contextual type is a generic function type with a single call signature, we
					// instantiate the type with its own type parameters and type arguments. This ensures that
					// the type parameters are not erased to type any during type inference such that they can
					// be inferred as actual types from the contextual type. For example:
					//   declare function arrayMap<T, U>(f: (x: T) => U): (a: T[]) => U[];
					//   const boxElements: <A>(a: A[]) => { value: A }[] = arrayMap(value => ({ value }));
					// Above, the type of the 'value' parameter is inferred to be 'A'.
					contextualSignature := c.getSingleCallSignature(instantiatedType)
					var inferenceSourceType *Type
					if contextualSignature != nil && len(contextualSignature.TypeParameters()) != 0 {
						inferenceSourceType = c.getOrCreateTypeFromSignature(c.getSignatureInstantiationWithoutFillingInTypeArguments(contextualSignature, contextualSignature.TypeParameters()))
					} else {
						inferenceSourceType = instantiatedType
					}
					// Inferences made from return types have lower priority than all other inferences.
					c.inferTypes(context.inferences, inferenceSourceType, inferenceTargetType, InferencePriorityReturnType, false)
				}
				// Create a type mapper for instantiating generic contextual types using the inferences made
				// from the return type. We need a separate inference pass here because (a) instantiation of
				// the source type uses the outer context's return mapper (which excludes inferences made from
				// outer arguments), and (b) we don't want any further inferences going into this context.
				// We use `createOuterReturnMapper` to ensure that all occurrences of outer type parameters are
				// replaced with inferences produced from the outer return type or preceding outer arguments.
				// This protects against circular inferences, i.e. avoiding situations where inferences reference
				// type parameters for which the inferences are being made.
				returnContext := c.newInferenceContext(signature.TypeParameters(), signature, context.flags, nil)
				var outerReturnMapper *TypeMapper
				if outerContext != nil {
					outerReturnMapper = c.createOuterReturnMapper(outerContext)
				}
				returnSourceType := c.instantiateType(contextualType, outerReturnMapper)
				c.inferTypes(returnContext.inferences, returnSourceType, inferenceTargetType, InferencePriorityReturnType, false)
				if core.Some(returnContext.inferences, hasInferenceCandidates) {
					context.returnMapper = c.getMapperFromContext(c.cloneInferredPartOfContext(returnContext))
				} else {
					context.returnMapper = nil
				}""", """				var inferenceSourceType *Type
				fresh := false
				reports0, circ0, rel0 := c.reports, c.circularities, c.reliabilityFlags
				depth0 := c.instantiationDepth
				if !isFromBindingPattern {
					sigParams := signature.TypeParameters()
					if context.signature == signature && len(context.inferences) == len(sigParams) {
						fresh = true
						for i, info := range context.inferences {
							if info.typeParameter != sigParams[i] || len(info.candidates) != 0 || len(info.contraCandidates) != 0 || info.isFixed || info.priority != InferencePriorityMaxValue || !info.topLevel || info.inferredType != nil || info.impliedArity >= 0 {
								fresh = false
								break
							}
						}
					}
					outerMapper := c.getMapperFromContext(c.cloneInferenceContext(outerContext, InferenceFlagsNoDefault))
					instantiatedType := c.instantiateType(contextualType, outerMapper)
					contextualSignature := c.getSingleCallSignature(instantiatedType)
					if contextualSignature != nil && len(contextualSignature.TypeParameters()) != 0 {
						inferenceSourceType = c.getOrCreateTypeFromSignature(c.getSignatureInstantiationWithoutFillingInTypeArguments(contextualSignature, contextualSignature.TypeParameters()))
					} else {
						inferenceSourceType = instantiatedType
					}
					c.inferTypes(context.inferences, inferenceSourceType, inferenceTargetType, InferencePriorityReturnType, false)
				}
				var outerReturnMapper *TypeMapper
				if outerContext != nil {
					outerReturnMapper = c.createOuterReturnMapper(outerContext)
				}
				returnSourceType := c.instantiateType(contextualType, outerReturnMapper)
				if fresh && returnSourceType == inferenceSourceType &&
					c.reports == reports0 && c.circularities == circ0 && c.reliabilityFlags == rel0 &&
					depth0 == 0 && c.instantiationCount < 4_000_000 {
					if core.Some(context.inferences, hasInferenceCandidates) {
						context.returnMapper = c.getMapperFromContext(c.cloneInferredPartOfContext(context))
					} else {
						context.returnMapper = nil
					}
				} else {
					infs := c.getScratchCondInfs(signature.TypeParameters())
					c.inferTypes(infs, returnSourceType, inferenceTargetType, InferencePriorityReturnType, false)
					if core.Some(infs, hasInferenceCandidates) {
						context.returnMapper = c.getMapperFromContext(c.cloneInferredPartOfInfos(infs, signature, context.flags, c.compareTypesAssignable))
					} else {
						context.returnMapper = nil
					}
					c.putScratchCondInfs(infs)
				}""")
    inf.sub("""func (c *Checker) inferTypes(inferences []*InferenceInfo, originalSource *Type, originalTarget *Type, priority InferencePriority, contravariant bool) {
	n := c.getInferenceState()
	n.inferences = inferences
	n.originalSource = originalSource
	n.originalTarget = originalTarget
	n.priority = priority
	n.inferencePriority = InferencePriorityMaxValue
	n.contravariant = contravariant
	for _, inference := range inferences {
		n.wanted |= variableBitOf(inference.typeParameter)
	}
	c.inferFromTypes(n, originalSource, originalTarget)
	c.putInferenceState(n)
}""", """func (c *Checker) inferTypesWorker(inferences []*InferenceInfo, originalSource *Type, originalTarget *Type, priority InferencePriority, contravariant bool) bool {
	n := c.getInferenceState()
	n.inferences = inferences
	n.originalSource = originalSource
	n.originalTarget = originalTarget
	n.priority = priority
	n.inferencePriority = InferencePriorityMaxValue
	n.contravariant = contravariant
	for _, inference := range inferences {
		n.wanted |= variableBitOf(inference.typeParameter)
	}
	c.inferFromTypes(n, originalSource, originalTarget)
	isBlind := n.found == 0
	c.putInferenceState(n)
	return isBlind
}""")
    inf.sub("""		for _, inference := range n.inferences {
			if t == inference.typeParameter {
				return inference
			}
		}""", """		for _, inference := range n.inferences {
			if t == inference.typeParameter {
				n.found++
				return inference
			}
		}""")
    inf.sub("func (c *Checker) inferFromTypes(n *InferenceState, source *Type, target *Type) {\n",
            "func (c *Checker) inferFromTypes(n *InferenceState, source *Type, target *Type) {\n\tc.inferSteps++\n")
    ch.sub("func (c *Checker) checkExpressionWorker(node *ast.Node, checkMode CheckMode) *Type {\n",
           "func (c *Checker) checkExpressionWorker(node *ast.Node, checkMode CheckMode) *Type {\n\tc.checkedExprs++\n")
    ch.sub("\tc.instantiationDepth++\n",
           "\tc.instantiationDepth++\n\tif c.instantiationDepth > c.deepestInstantiation {\n\t\tc.deepestInstantiation = c.instantiationDepth\n\t}\n")
    ch.sub("			if inferredExtendsType.flags&TypeFlagsAnyOrUnknown == 0 && (checkType.flags&TypeFlagsAny != 0 || !c.isTypeAssignableTo(c.getPermissiveInstantiation(checkType), c.getPermissiveInstantiation(inferredExtendsType))) {\n",
           "			if inferredExtendsType.flags&TypeFlagsAnyOrUnknown == 0 && (checkType.flags&TypeFlagsAny != 0 || !c.isTypeAssignableTo(c.getPermissiveInstantiation(checkType), c.getPermissiveInstantiation(inferredExtendsType))) {\n\t\t\t\tif checkType.flags&TypeFlagsAny == 0 {\n\t\t\t\t\tc.tagComparedExtends = inferredExtendsType\n\t\t\t\t}\n")
    files["checker/utilities.go"].sub("func compareTypesSlow(t1, t2 *Type) int {\n",
                                      "func compareTypesSlow(t1, t2 *Type) int {\n\treturn compareTypesCached(t1, t2)\n}\n\nfunc compareTypesSlowWorker(t1, t2 *Type) int {\n")
    rel.body("Checker.isTypeSubsetOfUnion", """	if source.flags&TypeFlagsUnion != 0 {
		sourceTypes, targetTypes := source.Types(), target.Types()
		if len(sourceTypes) > len(targetTypes) {
			return false
		}
		if ans, ok := c.isTypeSubsetOfUnionCached(source, target); ok {
			return ans
		}
		ans := true
		if len(sourceTypes)*bits.Len(uint(len(targetTypes)))*8 >= len(targetTypes) {
			for _, t := range sourceTypes {
				i := slices.Index(targetTypes, t)
				if i < 0 {
					ans = false
					break
				}
				targetTypes = targetTypes[i+1:]
			}
		} else {
			for _, t := range sourceTypes {
				i, found := slices.BinarySearchFunc(targetTypes, t, CompareTypes)
				if !found {
					ans = false
					break
				}
				targetTypes = targetTypes[i+1:]
			}
		}
		c.cacheTypeSubsetOfUnion(source, target, ans)
		return ans
	}
	if source.flags&TypeFlagsEnumLike != 0 && c.getBaseTypeOfEnumLikeType(source) == target {
		return true
	}
	return containsType(target.Types(), source)""")
    # Wave 38A: unified pairProperties in Relater.propertiesRelatedTo, fast getOptionalDiscriminants for JSX/objects,
    # checkIdentifier evolving-array skip, IsValidTypeOnlyAliasUseSite fast path, hasLocalTypeParameters zero-alloc.
    rel.text += """
type relaterPropPair struct {
	ti  int32
	si  int32
	src *ast.Symbol
	tgt *ast.Symbol
}
"""
    rel.sub("""	requireOptionalProperties := (r.relation == r.c.subtypeRelation || r.relation == r.c.strictSubtypeRelation) && !isObjectLiteralType(source) && !r.c.isEmptyArrayLiteralType(source) && !isTupleType(source)
	unmatchedProperty := r.c.getUnmatchedProperty(source, target, requireOptionalProperties, false /*matchDiscriminantProperties*/)
	if unmatchedProperty != nil {
		if reportErrors && r.c.shouldReportUnmatchedPropertyError(source, target) {
			r.reportUnmatchedProperty(source, target, unmatchedProperty, requireOptionalProperties)
		}
		return TernaryFalse
	}""", """	requireOptionalProperties := (r.relation == r.c.subtypeRelation || r.relation == r.c.strictSubtypeRelation) && !isObjectLiteralType(source) && !r.c.isEmptyArrayLiteralType(source) && !isTupleType(source)
	if !isObjectLiteralType(target) && len(excludedProperties.M) == 0 && !optionalsOnly && !(isTupleType(source) && isTupleType(target)) &&
		target.flags&TypeFlagsObject != 0 && target.objectFlags&ObjectFlagsMembersResolved != 0 &&
		(target.symbol == nil || target.symbol.Flags()&ast.SymbolFlagsValueModule == 0) {
		apparentSource, apparentTarget := r.c.getReducedApparentType(source), r.c.getReducedApparentType(target)
		if target == apparentTarget &&
			apparentSource.flags&TypeFlagsObject != 0 && apparentSource.objectFlags&ObjectFlagsMembersResolved != 0 &&
			(apparentSource.symbol == nil || apparentSource.symbol.Flags()&ast.SymbolFlagsValueModule == 0) {
			stTgt := apparentTarget.AsStructuredType()
			var lazyTarget *StructuredType
			var props []*ast.Symbol
			if stTgt.members == nil && stTgt.lazy != nil {
				lazyTarget = stTgt
				props = lazyTarget.lazy.layout.getLayoutProps()
			} else {
				props = stTgt.getProperties()
			}
			stSrc := apparentSource.AsStructuredType()
			if lazyTarget != nil && stSrc.members == nil && stSrc.lazy != nil && stSrc.lazy.layout == lazyTarget.lazy.layout {
				for ti, tp := range props {
					if tp.Flags()&ast.SymbolFlagsPrototype == 0 {
						sp := stSrc.getPropertyAt(ti)
						tp = lazyTarget.getPropertyAt(ti)
						if sp != nil && sp != tp {
							related := r.propertyRelatedTo(source, target, sp, tp, r.c.getNonMissingTypeOfSymbol, reportErrors, intersectionState, r.relation == r.c.comparableRelation)
							if related == TernaryFalse {
								return TernaryFalse
							}
							result &= related
						}
					}
				}
				return result
			}
			srcNames := namesOf(apparentSource)
			if srcNames != nil {
				useReverse := apparentSource != r.c.anyFunctionType && len(stSrc.getSignatures()) == 0 &&
					namesOf(apparentTarget) != nil && len(r.c.getLayoutPropertiesOfType(apparentSource))*3+12 < len(props) &&
					(!reportErrors || len(r.c.getLayoutPropertiesOfType(apparentSource)) <= 16)
				if !useReverse {
					mapped := r.c.mappedStateOfType(target)
					possible := r.c.possibleNames(apparentSource)
					base := len(r.propPairs)
					nearS := 0
					for ti, targetProp := range props {
						si := int32(-1)
						var sourceProp *ast.Symbol
						if possible.MayHave(targetProp) {
							if idx := srcNames.FindNamesakeAt(targetProp, nearS); idx >= 0 {
								nearS = idx + 1
								if r.c.symbolIsValue(srcNames.SymbolAt(idx)) {
									if stSrc.members != nil {
										sourceProp = srcNames.SymbolAt(idx)
									} else {
										si = int32(idx)
									}
								} else {
									sourceProp = r.c.getNamesakeOfGlobalFallback(apparentSource, stSrc, targetProp)
								}
							} else {
								sourceProp = r.c.getNamesakeOfGlobalFallback(apparentSource, stSrc, targetProp)
							}
						}
						if sourceProp == nil && si < 0 {
							if !isStaticPrivateIdentifierProperty(targetProp) && (requireOptionalProperties || !mapped.isOptional(targetProp) && targetProp.CheckFlags()&ast.CheckFlagsPartial == 0) {
								r.propPairs = r.propPairs[:base]
								if lazyTarget != nil {
									targetProp = lazyTarget.getPropertyAt(ti)
								}
								if reportErrors && r.c.shouldReportUnmatchedPropertyError(source, target) {
									r.reportUnmatchedProperty(source, target, targetProp, requireOptionalProperties)
								}
								return TernaryFalse
							}
						} else if targetProp.Flags()&ast.SymbolFlagsPrototype == 0 {
							r.propPairs = append(r.propPairs, relaterPropPair{ti: int32(ti), si: si, src: sourceProp, tgt: targetProp})
						}
					}
					end := len(r.propPairs)
					for k := base; k < end; k++ {
						p := r.propPairs[k]
						sp := p.src
						if p.si >= 0 {
							sp = stSrc.getPropertyAt(int(p.si))
						}
						tp := p.tgt
						if lazyTarget != nil {
							tp = lazyTarget.getPropertyAt(int(p.ti))
						}
						if sp != nil && sp != tp {
							related := r.propertyRelatedTo(source, target, sp, tp, r.c.getNonMissingTypeOfSymbol, reportErrors, intersectionState, r.relation == r.c.comparableRelation)
							if related == TernaryFalse {
								r.propPairs = r.propPairs[:base]
								return TernaryFalse
							}
							result &= related
						}
					}
					r.propPairs = r.propPairs[:base]
					return result
				}
			}
		}
	}
	unmatchedProperty := r.c.getUnmatchedProperty(source, target, requireOptionalProperties, false /*matchDiscriminantProperties*/)
	if unmatchedProperty != nil {
		if reportErrors && r.c.shouldReportUnmatchedPropertyError(source, target) {
			r.reportUnmatchedProperty(source, target, unmatchedProperty, requireOptionalProperties)
		}
		return TernaryFalse
	}""")
    ch.sub("	if !c.isEvolvingArrayOperationTarget(node) && (t == c.autoType || t == c.autoArrayType) {",
           """	isEvolving := false
	if typeIsAutomatic {
		isEvolving = c.isEvolvingArrayOperationTarget(node)
	} else if node.Parent != nil && (node.Parent.Kind == ast.KindElementAccessExpression || node.Parent.Kind == ast.KindParenthesizedExpression) {
		c.isEvolvingArrayOperationTarget(node)
	}
	if !isEvolving && typeIsAutomatic {""")
    ch.sub("mergedInstantiations = singleProp.Parent() != nil && len(c.getLocalTypeParametersOfClassOrInterfaceOrTypeAlias(singleProp.Parent())) != 0",
           "mergedInstantiations = hasLocalTypeParameters(singleProp.Parent())", 2)
    ch.text += """
func hasLocalTypeParameters(symbol *ast.Symbol) bool {
	if symbol == nil {
		return false
	}
	for _, node := range symbol.Declarations() {
		if (ast.NodeKindIs(node, ast.KindInterfaceDeclaration, ast.KindClassDeclaration, ast.KindClassExpression) || isTypeAlias(node)) && len(node.TypeParameters()) != 0 {
			return true
		}
	}
	return false
}

func (c *Checker) getOptionalDiscriminantsForUnion(contextualType *Type, props []*ast.Symbol, nodeMembers ast.SymbolTable, jsxChildrenName string, hasJsxChildren bool) []*ast.Symbol {
	if c.memos.noDiscriminantUnion != nil {
		if _, none := c.memos.noDiscriminantUnion[contextualType]; none {
			return nil
		}
	}
	isReduced := c.getReducedType(contextualType) == contextualType
	var result []*ast.Symbol
	hasCandidates := false
	for _, s := range props {
		if !c.isOptionalInLayout(contextualType, s) {
			continue
		}
		if isReduced {
			cf := s.CheckFlags()
			if cf&ast.CheckFlagsSyntheticProperty == 0 {
				continue
			}
			if cf&ast.CheckFlagsIsDiscriminantComputed != 0 {
				if cf&ast.CheckFlagsIsDiscriminant == 0 {
					continue
				}
				hasCandidates = true
				if hasJsxChildren && s.Name() == jsxChildrenName {
					continue
				}
				if nodeMembers.Get(s.Name()) == nil {
					result = append(result, s)
				}
				continue
			}
			if cf&ast.CheckFlagsNonUniformAndLiteral != ast.CheckFlagsNonUniformAndLiteral {
				s.SetCheckFlags(cf | ast.CheckFlagsIsDiscriminantComputed)
				continue
			}
		}
		hasCandidates = true
		if hasJsxChildren && s.Name() == jsxChildrenName {
			continue
		}
		if nodeMembers.Get(s.Name()) == nil && c.isDiscriminantProperty(contextualType, s.Name()) {
			result = append(result, s)
		}
	}
	if !hasCandidates && len(c.resolvingObjectTypeStack) == 0 && len(c.partialStack) == 0 {
		if c.memos.noDiscriminantUnion == nil {
			c.memos.noDiscriminantUnion = make(map[*Type]struct{}, 64)
			words.Own(c.memos.noDiscriminantUnion)
		}
		c.memos.noDiscriminantUnion[contextualType] = struct{}{}
	}
	return result
}
"""
    ch.body("Checker.discriminateContextualTypeByObjectMembers", """	key := DiscriminatedContextualTypeKey{nodeId: ast.GetNodeId(node), typeId: contextualType.id}
	if discriminated := c.discriminatedContextualTypes[key]; discriminated != nil {
		return discriminated
	}
	discriminated := c.getMatchingUnionConstituentForObjectLiteral(contextualType, node)
	if discriminated == nil {
		var discriminantProperties []*ast.Node
		for _, p := range node.Properties() {
			symbol := p.Symbol()
			if symbol == nil {
				continue
			}
			if ast.IsPropertyAssignment(p) {
				if c.isPossiblyDiscriminantValue(p.Initializer()) && c.isDiscriminantProperty(contextualType, symbol.Name()) {
					discriminantProperties = append(discriminantProperties, p)
				}
			} else if ast.IsShorthandPropertyAssignment(p) {
				if c.isDiscriminantProperty(contextualType, symbol.Name()) {
					discriminantProperties = append(discriminantProperties, p)
				}
			}
		}
		discriminantMembers := c.getOptionalDiscriminantsForUnion(contextualType, c.getLayoutPropertiesOfType(contextualType), node.Symbol().Members(), "", false)
		discriminator := &ObjectLiteralDiscriminator{c: c, props: discriminantProperties, members: discriminantMembers}
		discriminated = c.discriminateTypeByDiscriminableItems(contextualType, discriminator)
	}
	c.discriminatedContextualTypes[key] = discriminated
	return discriminated""")
    files["checker/jsx.go"].body("Checker.discriminateContextualTypeByJSXAttributes", """	key := DiscriminatedContextualTypeKey{nodeId: ast.GetNodeId(node), typeId: contextualType.id}
	if discriminated := c.discriminatedContextualTypes[key]; discriminated != nil {
		return discriminated
	}
	jsxChildrenPropertyName := c.getJsxElementChildrenPropertyName(c.getJsxNamespaceAt(node))
	var discriminantProperties []*ast.Node
	for _, p := range node.Properties() {
		symbol := p.Symbol()
		if symbol == nil || !ast.IsJsxAttribute(p) {
			continue
		}
		initializer := p.Initializer()
		if (initializer == nil || c.isPossiblyDiscriminantValue(initializer)) && c.isDiscriminantProperty(contextualType, symbol.Name()) {
			discriminantProperties = append(discriminantProperties, p)
		}
	}
	var discriminantMembers []*ast.Symbol
	if node.Symbol() != nil {
		element := node.Parent.Parent
		hasJsxChildren := ast.IsJsxElement(element) && len(ast.GetSemanticJsxChildren(element.Children().Nodes)) != 0
		discriminantMembers = c.getOptionalDiscriminantsForUnion(contextualType, c.getPropertiesOfType(contextualType), node.Symbol().Members(), jsxChildrenPropertyName, hasJsxChildren)
	}
	discriminator := &ObjectLiteralDiscriminator{c: c, props: discriminantProperties, members: discriminantMembers}
	discriminated := c.discriminateTypeByDiscriminableItems(contextualType, discriminator)
	c.discriminatedContextualTypes[key] = discriminated
	return discriminated""")
    files["ast/utilities.go"].sub("""func IsValidTypeOnlyAliasUseSite(useSite *Node) bool {
	return useSite.Flags&(NodeFlagsAmbient|NodeFlagsJSDoc) != 0 ||
		IsPartOfTypeQuery(useSite) ||""", """func IsValidTypeOnlyAliasUseSite(useSite *Node) bool {
	if useSite.Flags&(NodeFlagsAmbient|NodeFlagsJSDoc) != 0 {
		return true
	}
	if useSite.Parent != nil && useSite.Parent.Kind == KindTypeReference {
		return true
	}
	return IsPartOfTypeQuery(useSite) ||""")

    # Wave 39: zero-alloc direct Relater.signatureRelatedTo, parametric generic-interface-to-target subtyping,
    # and chooseOverload argument check reuse across inferTypeArguments / isSignatureApplicable / rounds.
    rel = files["checker/relater.go"]
    rel.sub("""func (r *Relater) signatureRelatedTo(source *Signature, target *Signature, erase bool, reportErrors bool, intersectionState IntersectionState) Ternary {
	checkMode := SignatureCheckModeNone
	switch {
	case r.relation == r.c.subtypeRelation:
		checkMode = SignatureCheckModeStrictTopSignature
	case r.relation == r.c.strictSubtypeRelation:
		checkMode = SignatureCheckModeStrictTopSignature | SignatureCheckModeStrictArity
	}
	if erase {
		source = r.c.getErasedSignature(source)
		target = r.c.getErasedSignature(target)
	}
	isRelatedToWorker := func(source *Type, target *Type, reportErrors bool) Ternary {
		return r.isRelatedToEx(source, target, RecursionFlagsBoth, reportErrors, nil /*headMessage*/, intersectionState)
	}
	return r.c.compareSignaturesRelated(source, target, checkMode, reportErrors, r.reportError, isRelatedToWorker, r.c.reportUnreliableMapper)
}""", """func (r *Relater) signatureRelatedTo(source *Signature, target *Signature, erase bool, reportErrors bool, intersectionState IntersectionState) Ternary {
	checkMode := SignatureCheckModeNone
	switch {
	case r.relation == r.c.subtypeRelation:
		checkMode = SignatureCheckModeStrictTopSignature
	case r.relation == r.c.strictSubtypeRelation:
		checkMode = SignatureCheckModeStrictTopSignature | SignatureCheckModeStrictArity
	}
	if erase {
		source = r.c.getErasedSignature(source)
		target = r.c.getErasedSignature(target)
	}
	return r.compareSignaturesRelatedDirect(source, target, checkMode, reportErrors, intersectionState)
}

func (r *Relater) compareRelatedNone(source *Type, target *Type, reportErrors bool) Ternary {
	flags := uint32(RecursionFlagsBoth) << 8
	if reportErrors {
		flags |= 1 << 16
	}
	return r.isRelatedToFlags(source, target, flags)
}

func (r *Relater) compareSignaturesRelatedDirect(source *Signature, target *Signature, checkMode SignatureCheckMode, reportErrors bool, intersectionState IntersectionState) Ternary {
	if source == target {
		return TernaryTrue
	}
	c := r.c
	if !(checkMode&SignatureCheckModeStrictTopSignature != 0 && c.isTopSignature(source)) && c.isTopSignature(target) {
		return TernaryTrue
	}
	if checkMode&SignatureCheckModeStrictTopSignature != 0 && c.isTopSignature(source) && !c.isTopSignature(target) {
		return TernaryFalse
	}
	targetCount := c.getParameterCount(target)
	var sourceHasMoreParameters bool
	if !c.hasEffectiveRestParameter(target) {
		if checkMode&SignatureCheckModeStrictArity != 0 {
			sourceHasMoreParameters = c.hasEffectiveRestParameter(source) || c.getParameterCount(source) > targetCount
		} else {
			sourceHasMoreParameters = c.getMinArgumentCount(source) > targetCount
		}
	}
	if sourceHasMoreParameters {
		if reportErrors && (checkMode&SignatureCheckModeStrictArity == 0) {
			r.reportError(diagnostics.Target_signature_provides_too_few_arguments_Expected_0_or_more_but_got_1, c.getMinArgumentCount(source), targetCount)
		}
		return TernaryFalse
	}
	if len(source.TypeParameters()) != 0 && !core.Same(source.TypeParameters(), target.TypeParameters()) {
		target = c.getCanonicalSignature(target)
		var cmp TypeComparer
		if intersectionState == IntersectionStateNone {
			cmp = r.compareRelatedNone
		} else {
			cmp = func(s *Type, t *Type, rep bool) Ternary {
				flags := uint32(intersectionState) | uint32(RecursionFlagsBoth)<<8
				if rep {
					flags |= 1 << 16
				}
				return r.isRelatedToFlags(s, t, flags)
			}
		}
		source = c.instantiateSignatureInContextOf(source, target /*inferenceContext*/, nil, cmp)
	}
	sourceCount := c.getParameterCount(source)
	sourceRestType := c.getNonArrayRestType(source)
	targetRestType := c.getNonArrayRestType(target)
	if sourceRestType != nil || targetRestType != nil {
		c.instantiateType(core.IfElse(sourceRestType != nil, sourceRestType, targetRestType), c.reportUnreliableMapper)
	}
	kind := ast.KindUnknown
	if target.declaration != nil {
		kind = target.declaration.Kind
	}
	strictVariance := checkMode&SignatureCheckModeCallback == 0 && c.strictFunctionTypes && kind != ast.KindMethodDeclaration && kind != ast.KindMethodSignature && kind != ast.KindConstructor
	result := TernaryTrue
	sourceThisType := c.getThisTypeOfSignature(source)
	if sourceThisType != nil && sourceThisType != c.voidType {
		targetThisType := c.getThisTypeOfSignature(target)
		if targetThisType != nil {
			var related Ternary
			baseFlags := uint32(intersectionState) | uint32(RecursionFlagsBoth)<<8
			if !strictVariance {
				related = r.isRelatedToFlags(sourceThisType, targetThisType, baseFlags)
			}
			if related == TernaryFalse {
				f := baseFlags
				if reportErrors {
					f |= 1 << 16
				}
				related = r.isRelatedToFlags(targetThisType, sourceThisType, f)
			}
			if related == TernaryFalse {
				if reportErrors {
					r.reportError(diagnostics.The_this_types_of_each_signature_are_incompatible)
				}
				return TernaryFalse
			}
			result &= related
		}
	}
	var paramCount int
	if sourceRestType != nil || targetRestType != nil {
		paramCount = min(sourceCount, targetCount)
	} else {
		paramCount = max(sourceCount, targetCount)
	}
	restIndex := -1
	if sourceRestType != nil || targetRestType != nil {
		restIndex = paramCount - 1
	}
	for i := range paramCount {
		var sourceType *Type
		if i == restIndex {
			sourceType = c.getRestOrAnyTypeAtPosition(source, i)
		} else {
			sourceType = c.tryGetTypeAtPosition(source, i)
		}
		var targetType *Type
		if i == restIndex {
			targetType = c.getRestOrAnyTypeAtPosition(target, i)
		} else {
			targetType = c.tryGetTypeAtPosition(target, i)
		}
		if sourceType != nil && targetType != nil && (sourceType != targetType || checkMode&SignatureCheckModeStrictArity != 0) {
			var sourceSig *Signature
			var targetSig *Signature
			if checkMode&SignatureCheckModeCallback == 0 && !c.isInstantiatedGenericParameter(source, i) {
				sourceSig = c.getSingleCallSignature(c.GetNonNullableType(sourceType))
			}
			if checkMode&SignatureCheckModeCallback == 0 && !c.isInstantiatedGenericParameter(target, i) {
				targetSig = c.getSingleCallSignature(c.GetNonNullableType(targetType))
			}
			callbacks := sourceSig != nil && targetSig != nil && c.getTypePredicateOfSignature(sourceSig) == nil && c.getTypePredicateOfSignature(targetSig) == nil &&
				c.getTypeFacts(sourceType, TypeFactsIsUndefinedOrNull) == c.getTypeFacts(targetType, TypeFactsIsUndefinedOrNull)
			var related Ternary
			if callbacks {
				related = r.compareSignaturesRelatedDirect(targetSig, sourceSig, checkMode&SignatureCheckModeStrictArity|core.IfElse(strictVariance, SignatureCheckModeStrictCallback, SignatureCheckModeBivariantCallback), reportErrors, intersectionState)
			} else {
				baseFlags := uint32(intersectionState) | uint32(RecursionFlagsBoth)<<8
				if checkMode&SignatureCheckModeCallback == 0 && !strictVariance {
					related = r.isRelatedToFlags(sourceType, targetType, baseFlags)
				}
				if related == TernaryFalse {
					f := baseFlags
					if reportErrors {
						f |= 1 << 16
					}
					related = r.isRelatedToFlags(targetType, sourceType, f)
				}
			}
			if related != TernaryFalse && checkMode&SignatureCheckModeStrictArity != 0 && i >= c.getMinArgumentCount(source) && i < c.getMinArgumentCount(target) && r.isRelatedToFlags(sourceType, targetType, uint32(intersectionState)|uint32(RecursionFlagsBoth)<<8) != TernaryFalse {
				related = TernaryFalse
			}
			if related == TernaryFalse {
				if reportErrors {
					r.reportError(diagnostics.Types_of_parameters_0_and_1_are_incompatible, c.getParameterNameAtPosition(source, i), c.getParameterNameAtPosition(target, i))
				}
				return TernaryFalse
			}
			result &= related
		}
	}
	if checkMode&SignatureCheckModeIgnoreReturnTypes == 0 {
		targetReturnType := c.getNonCircularReturnTypeOfSignature(target)
		if targetReturnType == c.voidType || targetReturnType == c.anyType {
			return result
		}
		sourceReturnType := c.getNonCircularReturnTypeOfSignature(source)
		targetTypePredicate := c.getTypePredicateOfSignature(target)
		if targetTypePredicate != nil {
			sourceTypePredicate := c.getTypePredicateOfSignature(source)
			if sourceTypePredicate != nil {
				var cmp TypeComparer
				if intersectionState == IntersectionStateNone {
					cmp = r.compareRelatedNone
				} else {
					cmp = func(s *Type, t *Type, rep bool) Ternary {
						return r.isRelatedToEx(s, t, RecursionFlagsBoth, rep, nil /*headMessage*/, intersectionState)
					}
				}
				result &= c.compareTypePredicateRelatedTo(sourceTypePredicate, targetTypePredicate, reportErrors, r.reportError, cmp)
			} else if targetTypePredicate.kind == TypePredicateKindIdentifier || targetTypePredicate.kind == TypePredicateKindThis {
				if reportErrors {
					r.reportError(diagnostics.Signature_0_must_be_a_type_predicate, c.signatureToString(source))
				}
				return TernaryFalse
			}
		} else {
			var related Ternary
			baseFlags := uint32(intersectionState) | uint32(RecursionFlagsBoth)<<8
			if checkMode&SignatureCheckModeBivariantCallback != 0 {
				related = r.isRelatedToFlags(targetReturnType, sourceReturnType, baseFlags)
			}
			if related == TernaryFalse {
				f := baseFlags
				if reportErrors {
					f |= 1 << 16
				}
				related = r.isRelatedToFlags(sourceReturnType, targetReturnType, f)
			}
			result &= related
			if result == TernaryFalse && reportErrors {
				var message *diagnostics.Message
				if len(source.parameters) == 0 && len(target.parameters) == 0 {
					message = core.IfElse(source.flags&SignatureFlagsConstruct != 0,
						diagnostics.Construct_signatures_with_no_arguments_have_incompatible_return_types_0_and_1,
						diagnostics.Call_signatures_with_no_arguments_have_incompatible_return_types_0_and_1)
				} else {
					message = core.IfElse(source.flags&SignatureFlagsConstruct != 0,
						diagnostics.Construct_signature_return_types_0_and_1_are_incompatible,
						diagnostics.Call_signature_return_types_0_and_1_are_incompatible)
				}
				r.reportError(message, c.TypeToString(sourceReturnType), c.TypeToString(targetReturnType))
			}
		}
	}
	return result
}""")

    # Wave 39.3: Parametric Generic-Interface-to-Target subtyping shortcut in Relater.structuredTypeRelatedToWorker.
    ch.sub("""func (c *Checker) getConstraintOfTypeParameter(typeParameter *Type) *Type {
	if c.hasNonCircularBaseConstraint(typeParameter) {""", """func (c *Checker) getConstraintOfTypeParameter(typeParameter *Type) *Type {
	if c.memos.inGenericTarget && variableBitOf(typeParameter)&c.memos.probeParamBits != 0 {
		c.memos.probeNeedsConstraint = true
	}
	if c.hasNonCircularBaseConstraint(typeParameter) {""")
    rel.sub("""func (r *Relater) structuredTypeRelatedToWorker(source *Type, target *Type, reportErrors bool, intersectionState IntersectionState) Ternary {
	var result Ternary""", """func (r *Relater) structuredTypeRelatedToWorker(source *Type, target *Type, reportErrors bool, intersectionState IntersectionState) Ternary {
	if r.c.memos.inGenericTarget && !r.c.memos.probeUnsafe {
		bits := r.c.memos.probeParamBits
		if source.flags&(TypeFlagsTypeParameter|TypeFlagsIntersection|TypeFlagsConditional|TypeFlagsIndexedAccess|TypeFlagsSubstitution|TypeFlagsIndex|TypeFlagsTemplateLiteral|TypeFlagsStringMapping) != 0 ||
			source.objectFlags&(ObjectFlagsMapped|ObjectFlagsReverseMapped|ObjectFlagsAnonymous) != 0 && source.objectFlags&ObjectFlagsSingleSignatureType == 0 {
			if sv := r.c.variablesOf(source); sv == 0 || sv&bits != 0 {
				if source.flags&TypeFlagsTypeParameter != 0 {
					r.c.memos.probeNeedsConstraint = true
				} else if source.flags&TypeFlagsIndexedAccess != 0 && source.AsIndexedAccessType().objectType.flags&TypeFlagsTypeParameter != 0 {
					if iv := r.c.variablesOf(source.AsIndexedAccessType().indexType); iv != 0 && iv&bits == 0 {
						r.c.memos.probeNeedsConstraint = true
					} else {
						r.c.memos.probeUnsafe = true
					}
				} else {
					r.c.memos.probeUnsafe = true
				}
			}
		}
		if target.flags&(TypeFlagsTypeParameter|TypeFlagsIntersection|TypeFlagsConditional|TypeFlagsIndexedAccess|TypeFlagsSubstitution|TypeFlagsIndex|TypeFlagsTemplateLiteral|TypeFlagsStringMapping) != 0 ||
			target.objectFlags&(ObjectFlagsMapped|ObjectFlagsReverseMapped|ObjectFlagsAnonymous) != 0 && target.objectFlags&ObjectFlagsSingleSignatureType == 0 {
			if tv := r.c.variablesOf(target); tv == 0 || tv&bits != 0 {
				r.c.memos.probeUnsafe = true
			}
		}
	}
	var result Ternary""")
    rel.sub("""		if source.flags&(TypeFlagsObject|TypeFlagsIntersection) != 0 && target.flags&TypeFlagsObject != 0 {""",
            """		if !reportErrors && intersectionState == IntersectionStateNone &&
			source.objectFlags&(ObjectFlagsReference|ObjectFlagsTuple) == ObjectFlagsReference &&
			target.flags&TypeFlagsObject != 0 && target.objectFlags&ObjectFlagsFreshLiteral == 0 &&
			(r.relation == r.c.assignableRelation || r.relation == r.c.subtypeRelation) &&
			r.expandingFlags == 0 && !r.c.memos.tracing && !r.c.memos.inGenericTarget &&
			len(r.sourceStack) < 70 && len(r.targetStack) < 70 {
			if res := r.tryGenericTargetRelatedTo(source, target); res != TernaryUnknown {
				return res
			}
		}
		if source.flags&(TypeFlagsObject|TypeFlagsIntersection) != 0 && target.flags&TypeFlagsObject != 0 {""")
    rel.text += """
func (r *Relater) tryGenericTargetRelatedTo(source *Type, target *Type) Ternary {
	c := r.c
	g := source.Target()
	if g == source || g == target || (target.objectFlags&ObjectFlagsReference != 0 && g == target.Target()) {
		return TernaryUnknown
	}
	if g.objectFlags&ObjectFlagsClassOrInterface == 0 {
		return TernaryUnknown
	}
	if c.isMarkerType(source) || c.isMarkerType(target) {
		return TernaryUnknown
	}
	if tv := c.variablesOf(target); tv == 0 || tv&variableBits != 0 {
		return TernaryUnknown
	}
	gi := g.AsInterfaceType()
	if len(gi.OuterTypeParameters()) != 0 {
		return TernaryUnknown
	}
	params := gi.TypeParameters()
	n := len(params)
	if n == 0 || n > 8 {
		return TernaryUnknown
	}
	typeArgs := c.getTypeArguments(source)
	if len(typeArgs) != n {
		return TernaryUnknown
	}
	hasNever := false
	for _, a := range typeArgs {
		if a == c.errorType || a.flags&(TypeFlagsAny|TypeFlagsInstantiable) != 0 {
			return TernaryUnknown
		}
		if a.flags&TypeFlagsNever != 0 {
			hasNever = true
		}
	}
	kind := answersGenericTarget
	if r.relation == r.c.subtypeRelation {
		kind = answersGenericTarget + 1
	}
	q := pairKey(kind, words.Of(g), words.Of(target))
	ans := c.answers.find(q)
	if ans == 1 {
		return TernaryUnknown
	}
	if ans == 2 {
		return TernaryTrue
	}
	if ans == 6 {
		return TernaryFalse
	}
	if ans == 0 {
		// Gate probing on the 2nd visit to (g, target) so one-off pairs pay zero extra work.
		sk := uint64(words.Of(g))<<32 | uint64(words.Of(target))
		slot := &c.memos.cold.seenGenericTarget[(uint32(sk>>32)*0x9e3779b1^uint32(sk)*0x85ebca6b)&255]
		if *slot != sk {
			*slot = sk
			return TernaryUnknown
		}
		c.memos.probeParamBits = bitsOfAll(params)
		c.memos.probeNeedsConstraint = false
		c.memos.probeUnsafe = false
		c.memos.inGenericTarget = true
		reports0, circ0, rel0 := c.reports, c.circularities, c.reliabilityFlags
		saveRec, saveExp := c.memos.recursive, c.memos.expanded
		c.reliabilityFlags = 0
		c.memos.expanded = false
		ok := c.isTypeRelatedTo(g, target, r.relation)
		probeRel := c.reliabilityFlags
		probeExp := c.memos.expanded
		needsConstr := c.memos.probeNeedsConstraint
		unsafe := c.memos.probeUnsafe
		c.reliabilityFlags = rel0
		c.memos.recursive = saveRec
		c.memos.expanded = saveExp
		c.memos.inGenericTarget = false
		if c.reports != reports0 || c.circularities != circ0 || probeRel != 0 || probeExp {
			c.answers.set(q, 1)
			return TernaryUnknown
		}
		if !ok {
			// Check for a concrete unit-typed property witness on interface g that proves
			// G<A1..An> can never satisfy target for any non-any/non-instantiable Ai.
			val := uint32(1)
			if g.objectFlags&ObjectFlagsInterface != 0 && target.objectFlags&(ObjectFlagsMapped|ObjectFlagsReverseMapped) == 0 {
				tProps := c.getPropertiesOfType(target)
				if len(tProps) > 0 && len(tProps) <= 8 {
					for _, tp := range tProps {
						if tp.Flags()&(ast.SymbolFlagsOptional|ast.SymbolFlagsProperty|ast.SymbolFlagsMethod|ast.SymbolFlagsAccessor) != ast.SymbolFlagsProperty {
							continue
						}
						gp := c.getPropertyOfType(g, tp.Name())
						if gp == nil || gp.Flags()&(ast.SymbolFlagsOptional|ast.SymbolFlagsProperty|ast.SymbolFlagsMethod|ast.SymbolFlagsAccessor) != ast.SymbolFlagsProperty {
							continue
						}
						gt := c.getTypeOfSymbol(gp)
						if gt == nil || gt.flags&TypeFlagsUnit == 0 {
							continue
						}
						tt := c.getTypeOfSymbol(tp)
						if tt == nil || tt == c.errorType || tt.flags&(TypeFlagsAny|TypeFlagsUnknown) != 0 {
							continue
						}
						if tv2 := c.variablesOf(tt); tv2 == 0 || tv2&variableBits != 0 {
							continue
						}
						c.memos.inGenericTarget = true
						r1, c1 := c.reports, c.circularities
						c.reliabilityFlags = 0
						c.memos.expanded = false
						propOk := c.isTypeRelatedTo(gt, tt, r.relation)
						pRel := c.reliabilityFlags
						pExp := c.memos.expanded
						c.reliabilityFlags = rel0
						c.memos.recursive = saveRec
						c.memos.expanded = saveExp
						c.memos.inGenericTarget = false
						if !propOk && c.reports == r1 && c.circularities == c1 && pRel == 0 && !pExp {
							val = 6
							break
						}
					}
				}
			}
			c.answers.set(q, val)
			if val == 6 {
				return TernaryFalse
			}
			return TernaryUnknown
		}
		if unsafe {
			c.answers.set(q, 1)
			return TernaryUnknown
		}
		if !needsConstr {
			c.answers.set(q, 2)
			return TernaryTrue
		}
		for _, p := range params {
			if constraint := c.getConstraintOfTypeParameter(p); constraint != nil {
				if cv := c.variablesOf(constraint); cv == 0 || cv&variableBits != 0 {
					c.answers.set(q, 1)
					return TernaryUnknown
				}
			}
		}
		val := uint32(4)
		if hasNever {
			neverArgs := make([]*Type, n)
			for i, p := range params {
				if constraint := c.getConstraintOfTypeParameter(p); constraint != nil {
					neverArgs[i] = constraint
				} else {
					neverArgs[i] = c.neverType
				}
			}
			c.memos.inGenericTarget = true
			reports1, circ1 := c.reports, c.circularities
			c.reliabilityFlags = 0
			c.memos.expanded = false
			okNever := c.isTypeRelatedTo(c.createTypeReference(g, neverArgs), target, r.relation)
			probeRel1 := c.reliabilityFlags
			probeExp1 := c.memos.expanded
			c.reliabilityFlags = rel0
			c.memos.recursive = saveRec
			c.memos.expanded = saveExp
			c.memos.inGenericTarget = false
			if okNever && c.reports == reports1 && c.circularities == circ1 && probeRel1 == 0 && !probeExp1 {
				val = 5
			}
		}
		c.answers.set(q, val)
		ans = val
	}
	if hasNever && ans < 5 {
		return TernaryUnknown
	}
	for i, p := range params {
		constraint := c.getConstraintOfTypeParameter(p)
		if constraint == nil {
			continue
		}
		if cv := c.variablesOf(constraint); cv == 0 || cv&variableBits != 0 {
			return TernaryUnknown
		}
		a := typeArgs[i]
		if a == constraint || c.isSimpleTypeRelatedTo(a, constraint, c.assignableRelation, nil) {
			continue
		}
		var idHi, idLo uint64
		if a.objectFlags&constraint.objectFlags&ObjectFlagsReference != 0 &&
			!(a.variables&variablesSeen != 0 && a.variables&variableBits == 0) &&
			!(constraint.variables&variablesSeen != 0 && constraint.variables&variableBits == 0) {
			idHi, idLo, _ = getRelationKeyParts(a, constraint, IntersectionStateNone, false, false)
		} else {
			idLo = (uint64(a.id)<<32 | uint64(constraint.id)) * 0x9e3779b97f4a7c15
			idLo = (idLo ^ idLo>>32) * 0xbf58476d1ce4e5b9
			idHi = uint64(a.id) ^ uint64(constraint.id)*0x85ebca6b
		}
		entry := c.getRelatedParts(c.assignableRelation, idHi, idLo)
		if entry&RelationComparisonResultSucceeded == 0 || entry&(RelationComparisonResultReportsUnmeasurable|RelationComparisonResultReportsUnreliable) != 0 {
			return TernaryUnknown
		}
	}
	return TernaryTrue
}
"""

    # Wave 39.4: chooseOverload argument check reuse (contextualReads + inferentialSkipped + stack-allocated argReuseEntry[8]).
    ch.sub("	contextualReferences                        int // see checkIdentifier\n",
           "	contextualReferences                        int // see checkIdentifier\n	contextualReads                             uint32\n	inferentialSkipped                          uint32\n")
    ch.sub("""func (c *Checker) findContextualNode(node *ast.Node, includeCaches bool) int {
	for i, info := range c.contextualInfos {
		if node == info.node && (includeCaches || !info.isCache) {
			return i
		}
	}
	return -1
}""", """func (c *Checker) findContextualNode(node *ast.Node, includeCaches bool) int {
	for i, info := range c.contextualInfos {
		if node == info.node && (includeCaches || !info.isCache) {
			c.contextualReads++
			return i
		}
	}
	return -1
}""")
    ch.sub("""		if infos[i].node == node {
			if cc := infos[i].constCtx; cc != 0 {
				return cc == 2
			}
			idx = i
			break
		}""", """		if infos[i].node == node {
			c.contextualReads++
			if cc := infos[i].constCtx; cc != 0 {
				return cc == 2
			}
			idx = i
			break
		}""")
    ch.sub("""func (c *Checker) getInferenceContext(node *ast.Node) *InferenceContext {
	for _, v := range slices.Backward(c.inferenceContextInfos) {
		if isNodeDescendantOf(node, v.node) {
			return v.context
		}
	}
	return nil
}""", """func (c *Checker) getInferenceContext(node *ast.Node) *InferenceContext {
	for _, v := range slices.Backward(c.inferenceContextInfos) {
		if isNodeDescendantOf(node, v.node) {
			if v.context != nil {
				c.contextualReads++
			}
			return v.context
		}
	}
	return nil
}""")
    ch.sub("""func (c *Checker) skippedGenericFunction(node *ast.Node, checkMode CheckMode) {
	if checkMode&CheckModeInferential != 0 {""", """func (c *Checker) skippedGenericFunction(node *ast.Node, checkMode CheckMode) {
	c.inferentialSkipped++
	if checkMode&CheckModeInferential != 0 {""")
    ch.sub("""	context := c.getInferenceContext(node)
	// We have an expression that is an argument of a generic function for which we are performing""", """	c.inferentialSkipped++
	context := c.getInferenceContext(node)
	// We have an expression that is an argument of a generic function for which we are performing""")
    files["checker/inference.go"].sub("""	n.intraExpressionInferenceSites = append(n.intraExpressionInferenceSites, IntraExpressionInferenceSite{node: node, t: t})""",
           """	c.inferentialSkipped++
	n.intraExpressionInferenceSites = append(n.intraExpressionInferenceSites, IntraExpressionInferenceSite{node: node, t: t})""")
    ch.sub("""					if checkMode&CheckModeInferential != 0 {
						c.inferFromAnnotatedParametersAndReturn(signature, contextualSignature, inferenceContext)""", """					if checkMode&CheckModeInferential != 0 {
						c.inferentialSkipped++
						c.inferFromAnnotatedParametersAndReturn(signature, contextualSignature, inferenceContext)""")
    ch.sub("""				if checkMode&CheckModeInferential != 0 {
					c.inferFromAnnotatedParametersAndReturn(signature, contextualSignature, inferenceContext)""", """				if checkMode&CheckModeInferential != 0 {
					c.inferentialSkipped++
					c.inferFromAnnotatedParametersAndReturn(signature, contextualSignature, inferenceContext)""")
    ch.sub("""			t := c.getReducedType(c.checkExpressionEx(memberDecl.Expression(), checkMode&CheckModeInferential))""", """			if checkMode&CheckModeInferential != 0 {
				c.inferentialSkipped++
			}
			t := c.getReducedType(c.checkExpressionEx(memberDecl.Expression(), checkMode&CheckModeInferential))""")
    files["checker/jsx.go"].sub("""				exprType := c.getReducedType(c.checkExpressionEx(attributeDecl.Expression(), checkMode&CheckModeInferential))""", """				if checkMode&CheckModeInferential != 0 {
					c.inferentialSkipped++
				}
				exprType := c.getReducedType(c.checkExpressionEx(attributeDecl.Expression(), checkMode&CheckModeInferential))""")

    ch.sub("""		if c.noImplicitAny && !expressionResultIsUnused(node) {
			contextualType := c.getContextualType(node, ContextFlagsNone)""", """		if c.noImplicitAny && !expressionResultIsUnused(node) {
			c.inferentialSkipped++
			contextualType := c.getContextualType(node, ContextFlagsNone)""")
    ch.sub("""type CallState struct {""", """type argReuseEntry struct {
	t         *Type
	paramType *Type
	checkMode CheckMode
	gen       uint32
	ctxFree   bool
	fromInfer bool
}

type CallState struct {
	reuseGen uint32
	argReuse [8]argReuseEntry""")
    ch.sub("""		if !c.isSignatureApplicable(s.node, s.args, candidate, relation, CheckModeNormal, false /*reportErrors*/, nil /*diagnosticOutput*/) {""",
           """		if !c.isSignatureApplicableCall(s, candidate, relation, CheckModeNormal) {""")
    ch.sub("""				typeArgumentTypes = c.inferTypeArguments(s.node, candidate, s.args, s.argCheckMode|CheckModeSkipGenericFunctions, inferenceContext)""",
           """				typeArgumentTypes = c.inferTypeArgumentsCall(s, candidate, s.argCheckMode|CheckModeSkipGenericFunctions, inferenceContext)""")
    ch.sub("""\n\t\tif !c.isSignatureApplicable(s.node, s.args, checkCandidate, relation, s.argCheckMode, false /*reportErrors*/, nil /*diagnosticOutput*/) {""",
           """\n\t\tif !c.isSignatureApplicableCall(s, checkCandidate, relation, s.argCheckMode) {""")
    ch.sub("""				typeArgumentTypes := c.inferTypeArguments(s.node, candidate, s.args, s.argCheckMode, inferenceContext)""",
           """				typeArgumentTypes := c.inferTypeArgumentsCall(s, candidate, s.argCheckMode, inferenceContext)""")
    ch.sub("""\n\t\t\tif !c.isSignatureApplicable(s.node, s.args, checkCandidate, relation, s.argCheckMode, false /*reportErrors*/, nil /*diagnosticOutput*/) {""",
           """\n\t\t\tif !c.isSignatureApplicableCall(s, checkCandidate, relation, s.argCheckMode) {""")
    ch.sub("""func (c *Checker) inferTypeArguments(node *ast.Node, signature *Signature, args []*ast.Node, checkMode CheckMode, context *InferenceContext) []*Type {""",
           """func (c *Checker) inferTypeArguments(node *ast.Node, signature *Signature, args []*ast.Node, checkMode CheckMode, context *InferenceContext) []*Type {
	var s CallState
	s.node = node
	s.args = args
	return c.inferTypeArgumentsCall(&s, signature, checkMode, context)
}

func (c *Checker) inferTypeArgumentsCall(s *CallState, signature *Signature, checkMode CheckMode, context *InferenceContext) []*Type {
	node := s.node
	args := s.args
	reuse := &s.argReuse
	reuseGen := s.reuseGen""")
    ch.sub("""	for i := range argCount {
		arg := args[i]
		if arg.Kind != ast.KindOmittedExpression {
			paramType := c.getTypeAtPosition(signature, i)
			if c.couldContainTypeVariablesWorker(paramType) {
				argType := c.checkExpressionWithContextualType(arg, paramType, context, checkMode)
				c.inferTypes(context.inferences, argType, paramType, InferencePriorityNone, false)
			}
		}
	}""", """	for i := range argCount {
		arg := args[i]
		if arg.Kind != ast.KindOmittedExpression {
			paramType := c.getTypeAtPosition(signature, i)
			if c.couldContainTypeVariablesWorker(paramType) {
				var argType *Type
				if reuseGen != 0 && i < 8 {
					e := &reuse[i]
					if e.gen == reuseGen && e.fromInfer && e.checkMode == checkMode && (e.ctxFree || e.paramType == paramType) {
						argType = e.t
					}
				}
				if argType == nil {
					r0, c0, cr0, is0, rd0, dd0 := c.reports, c.circularities, c.contextualReferences, c.inferentialSkipped, c.contextualReads, len(c.deferredDiagnosticCallbacks)
					argType = c.checkExpressionWithContextualType(arg, paramType, context, checkMode)
					if reuseGen != 0 && i < 8 &&
						c.reports == r0 && c.circularities == c0 && c.contextualReferences == cr0 &&
						c.inferentialSkipped == is0 && len(c.deferredDiagnosticCallbacks) == dd0 &&
						len(c.flowLoopStack) == 0 && len(c.contextualBindingPatterns) == 0 {
						ctxFree := c.contextualReads == rd0 && !c.maybeTypeOfKind(argType, TypeFlagsLiteral)
						reuse[i] = argReuseEntry{t: argType, paramType: paramType, checkMode: checkMode, gen: reuseGen, ctxFree: ctxFree, fromInfer: true}
					}
				}
				c.inferTypes(context.inferences, argType, paramType, InferencePriorityNone, false)
			}
		}
	}""")
    ch.text += """
func (c *Checker) isSignatureApplicableCall(s *CallState, signature *Signature, relation *Relation, checkMode CheckMode) bool {
	node := s.node
	if ast.IsJsxCallLike(node) {
		return c.checkApplicableSignatureForJsxCallLikeElement(node, signature, relation, checkMode, false, nil)
	}
	thisType := c.getThisTypeOfSignature(signature)
	if thisType != nil && thisType != c.voidType && !(ast.IsNewExpression(node) || ast.IsCallExpression(node) && ast.IsSuperProperty(node.Expression())) {
		thisArgumentNode := c.getThisArgumentOfCall(node)
		thisArgumentType := c.getThisArgumentType(thisArgumentNode)
		if !c.isTypeRelatedTo(thisArgumentType, thisType, relation) {
			return false
		}
	}
	args := s.args
	restType := c.getNonArrayRestType(signature)
	var argCount int
	if restType != nil {
		argCount = min(c.getParameterCount(signature)-1, len(args))
	} else {
		argCount = len(args)
	}
	reuse := &s.argReuse
	reuseGen := s.reuseGen
	for i := range argCount {
		arg := args[i]
		if !ast.IsOmittedExpression(arg) {
			paramType := c.getTypeAtPosition(signature, i)
			var argType *Type
			if reuseGen != 0 && i < 8 {
				e := &reuse[i]
				if e.gen == reuseGen && ((!e.fromInfer && e.checkMode == checkMode) || (e.fromInfer && e.checkMode&^CheckModeSkipGenericFunctions == checkMode&^CheckModeSkipGenericFunctions)) {
					if e.ctxFree || e.paramType == paramType {
						argType = e.t
					} else if checkMode == CheckModeNormal && e.t == paramType && e.t.flags&TypeFlagsAny == 0 && !c.isContextSensitive(arg) {
						continue
					}
				}
			}
			if argType == nil {
				r0, c0, cr0, is0, rd0, dd0 := c.reports, c.circularities, c.contextualReferences, c.inferentialSkipped, c.contextualReads, len(c.deferredDiagnosticCallbacks)
				argType = c.checkExpressionWithContextualType(arg, paramType, nil /*inferenceContext*/, checkMode)
				if reuseGen != 0 && i < 8 && (reuse[i].gen != reuseGen || (!reuse[i].fromInfer && reuse[i].checkMode != checkMode)) &&
					c.reports == r0 && c.circularities == c0 && c.contextualReferences == cr0 &&
					c.inferentialSkipped == is0 && len(c.deferredDiagnosticCallbacks) == dd0 &&
					len(c.flowLoopStack) == 0 && len(c.contextualBindingPatterns) == 0 {
					ctxFree := c.contextualReads == rd0 && !c.maybeTypeOfKind(argType, TypeFlagsLiteral)
					reuse[i] = argReuseEntry{t: argType, paramType: paramType, checkMode: checkMode, gen: reuseGen, ctxFree: ctxFree, fromInfer: false}
				}
			}
			var checkArgType *Type
			if checkMode&CheckModeSkipContextSensitive != 0 {
				checkArgType = c.getRegularTypeOfObjectLiteral(argType)
			} else {
				checkArgType = argType
			}
			if checkArgType == paramType {
				continue
			}
			if !c.isTypeRelatedTo(checkArgType, paramType, relation) {
				return false
			}
		}
	}
	if restType != nil {
		spreadType := c.getSpreadArgumentType(args, argCount, len(args), restType, nil /*context*/, checkMode)
		if !c.isTypeRelatedTo(spreadType, restType, relation) {
			return false
		}
	}
	return true
}

func (c *Checker) isSignatureApplicableSimple(node *ast.Node, args []*ast.Node, signature *Signature) bool {
	relation := c.assignableRelation
	if ast.IsJsxCallLike(node) {
		return c.checkApplicableSignatureForJsxCallLikeElement(node, signature, relation, CheckModeNormal, false, nil)
	}
	thisType := c.getThisTypeOfSignature(signature)
	if thisType != nil && thisType != c.voidType && !(ast.IsNewExpression(node) || ast.IsCallExpression(node) && ast.IsSuperProperty(node.Expression())) {
		thisArgumentNode := c.getThisArgumentOfCall(node)
		thisArgumentType := c.getThisArgumentType(thisArgumentNode)
		if !c.isTypeRelatedTo(thisArgumentType, thisType, relation) {
			return false
		}
	}
	restType := c.getNonArrayRestType(signature)
	var argCount int
	if restType != nil {
		argCount = min(c.getParameterCount(signature)-1, len(args))
	} else {
		argCount = len(args)
	}
	for i := range argCount {
		arg := args[i]
		if !ast.IsOmittedExpression(arg) {
			paramType := c.getTypeAtPosition(signature, i)
			argType := c.checkExpressionWithContextualType(arg, paramType, nil /*inferenceContext*/, CheckModeNormal)
			if argType == paramType {
				continue
			}
			if !c.isTypeRelatedTo(argType, paramType, relation) {
				return false
			}
		}
	}
	if restType != nil {
		spreadType := c.getSpreadArgumentType(args, argCount, len(args), restType, nil /*context*/, CheckModeNormal)
		if !c.isTypeRelatedTo(spreadType, restType, relation) {
			return false
		}
	}
	return true
}
"""

    # Wave 40: getTypeOfSymbol leaf fast-path, getNarrowableTypeForReference fast-skip,
    # checkIdentifierWorker inline checks, and Binder.declareSymbolEx single-shot new-symbol fast-path.
    ch.sub("""func (c *Checker) getTypeOfSymbol(symbol *ast.Symbol) *Type {
	if symbol.CheckFlags()&ast.CheckFlagsDeferredType != 0 {""", """func (c *Checker) getTypeOfSymbol(symbol *ast.Symbol) *Type {
	cf := symbol.CheckFlags()
	if cf&(ast.CheckFlagsDeferredType|ast.CheckFlagsMapped|ast.CheckFlagsReverseMapped) == 0 &&
		(cf&ast.CheckFlagsInstantiated != 0 || (symbol.Flags()&(ast.SymbolFlagsVariable|ast.SymbolFlagsProperty) != 0 && symbol.Flags()&ast.SymbolFlagsAccessor == 0)) {
		if symbol.Links != 0 {
			if links := words.At[ValueSymbolLinks](symbol.Links); links.owner == c && links.resolvedType != nil {
				return links.resolvedType
			}
		}
	}
	return c.getTypeOfSymbolSlow(symbol)
}

func (c *Checker) getTypeOfSymbolSlow(symbol *ast.Symbol) *Type {
	if symbol.CheckFlags()&ast.CheckFlagsDeferredType != 0 {""")
    ch.sub("""func (c *Checker) getNarrowableTypeForReference(t *Type, reference *ast.Node, checkMode CheckMode) *Type {
	if c.isNoInferType(t) {""", """func (c *Checker) getNarrowableTypeForReference(t *Type, reference *ast.Node, checkMode CheckMode) *Type {
	if t.flags&(TypeFlagsUnion|TypeFlagsIntersection|TypeFlagsInstantiable) == 0 {
		return t
	}
	if c.isNoInferType(t) {""")
    ch.sub("""	localOrExportSymbol := c.getExportSymbolOfValueSymbolIfExported(symbol)

	declaration := localOrExportSymbol.ValueDeclaration()
	immediateDeclaration := declaration
	// If the identifier is declared in a binding pattern for which we're currently computing the implied type and the
	// reference occurs with the same binding pattern, return the non-inferrable any type. This for example occurs in
	// 'const [a, b = a + 1] = [2]' when we're computing the contextual type for the array literal '[2]'.
	if declaration != nil && declaration.Kind == ast.KindBindingElement && slices.Contains(c.contextualBindingPatterns, declaration.Parent) &&
		ast.FindAncestor(node, func(parent *ast.Node) bool { return parent == declaration.Parent }) != nil {
		return c.nonInferrableAnyType
	}
	t := c.getNarrowedTypeOfSymbol(localOrExportSymbol, node)""", """	localOrExportSymbol := symbol
	if symbol.Flags()&ast.SymbolFlagsExportValue != 0 {
		localOrExportSymbol = c.getExportSymbolOfValueSymbolIfExported(symbol)
	}

	declaration := localOrExportSymbol.ValueDeclaration()
	immediateDeclaration := declaration
	if len(c.contextualBindingPatterns) != 0 && declaration != nil && declaration.Kind == ast.KindBindingElement && slices.Contains(c.contextualBindingPatterns, declaration.Parent) {
		targetParent := declaration.Parent
		for anc := node; anc != nil; anc = anc.Parent {
			if anc == targetParent {
				return c.nonInferrableAnyType
			}
		}
	}
	var t *Type
	if declaration == nil || (declaration.Kind != ast.KindBindingElement && (declaration.Kind != ast.KindParameter || declaration.Type() != nil)) {
		t = c.getTypeOfSymbol(localOrExportSymbol)
	} else {
		t = c.getNarrowedTypeOfSymbol(localOrExportSymbol, node)
	}""")
    files["binder/binder.go"].sub("""		symbol = symbolTable.GetHashed(name, nameHash)
		if symbol == nil {
			symbol = b.newSymbol(ast.SymbolFlagsNone, name)
			symbolTable.AddNew(name, nameHash, symbol)
			if isReplaceableByMethod {
				symbol.SetFlags(symbol.Flags() | ast.SymbolFlagsReplaceableByMethod)
			}
		}""", """		symbol = symbolTable.GetHashed(name, nameHash)
		if symbol == nil {
			flags := includes
			if isReplaceableByMethod {
				flags |= ast.SymbolFlagsReplaceableByMethod
			}
			symbol = b.newSymbol(flags, name)
			symbolTable.AddNew(name, nameHash, symbol)
			node.DeclarationData().Symbol = symbol
			symbol.SetDeclarations(b.newSingleDeclaration(node))
			if flags&ast.SymbolFlagsPrototype == 0 {
				var mods ast.ModifierFlags
				if node.Kind == ast.KindVariableDeclaration || node.Kind == ast.KindBindingElement {
					mods = ast.GetCombinedModifierFlags(node)
				} else {
					mods = node.ModifierFlags()
				}
				if mods == 0 && (includes&ast.SymbolFlagsClassMember == 0 || !ast.IsPrivateIdentifier(node.Name())) && !ast.IsCallExpression(node) {
					symbol.SetCheckFlags(ast.CheckFlagsNoModifiers)
				}
			}
			if includes&ast.SymbolFlagsValue != 0 {
				symbol.SetValueDeclaration(node)
			}
			symbol.SetParent(parent)
			return symbol
		}""")

    # Wave 41: Outline cold paths in Relater.isRelatedToEx, Relater.propertiesRelatedTo, and Checker.checkIdentifierWorker.
    rel.sub("""	source := r.c.getNormalizedType(originalSource, false /*writing*/)
	target := r.c.getNormalizedType(originalTarget, true /*writing*/)
	if source == target {
		return TernaryTrue
	}""", """	source := originalSource
	if originalSource.flags&(TypeFlagsFreshable|TypeFlagsUnionOrIntersection|TypeFlagsSubstitution|TypeFlagsSimplifiable) != 0 ||
		(originalSource.objectFlags&ObjectFlagsReference != 0 &&
			(originalSource.AsTypeReference().node != nil ||
				originalSource.objectFlags&(ObjectFlagsIdenticalBaseTypeCalculated|ObjectFlagsHasIdenticalBaseType|ObjectFlagsTuple) != ObjectFlagsIdenticalBaseTypeCalculated)) {
		source = r.c.getNormalizedType(originalSource, false /*writing*/)
	}
	target := originalTarget
	if originalTarget.flags&(TypeFlagsFreshable|TypeFlagsUnionOrIntersection|TypeFlagsSubstitution|TypeFlagsSimplifiable) != 0 ||
		(originalTarget.objectFlags&ObjectFlagsReference != 0 &&
			(originalTarget.AsTypeReference().node != nil ||
				originalTarget.objectFlags&(ObjectFlagsIdenticalBaseTypeCalculated|ObjectFlagsHasIdenticalBaseType|ObjectFlagsTuple) != ObjectFlagsIdenticalBaseTypeCalculated)) {
		target = r.c.getNormalizedType(originalTarget, true /*writing*/)
	}
	if source == target {
		return TernaryTrue
	}""")
    rel.sub("""	if r.relation == r.c.comparableRelation && target.flags&TypeFlagsNever == 0 && r.c.isSimpleTypeRelatedTo(target, source, r.relation, nil) ||
		r.c.isSimpleTypeRelatedTo(source, target, r.relation, core.IfElse(reportErrors, r.reportError, nil)) {
		return TernaryTrue
	}
	if source.flags&TypeFlagsStructuredOrInstantiable != 0 || target.flags&TypeFlagsStructuredOrInstantiable != 0 {
		isPerformingExcessPropertyChecks := intersectionState&IntersectionStateTarget == 0 && isObjectLiteralType(source) && source.objectFlags&ObjectFlagsFreshLiteral != 0
		if isPerformingExcessPropertyChecks {
			if r.hasExcessProperties(source, target, reportErrors) {
				if reportErrors {
					r.reportRelationError(headMessage, source, core.IfElse(originalTarget.alias != nil, originalTarget, target))
				}
				return TernaryFalse
			}
		}
		isPerformingCommonPropertyChecks := (r.relation != r.c.comparableRelation || isUnitType(source)) &&
			intersectionState&IntersectionStateTarget == 0 &&
			source.flags&(TypeFlagsPrimitive|TypeFlagsObject|TypeFlagsIntersection) != 0 && source != r.c.globalObjectType &&
			target.flags&(TypeFlagsObject|TypeFlagsIntersection) != 0 && r.c.isWeakType(target) && (len(r.c.getPropertiesOfType(source)) > 0 || r.c.typeHasCallOrConstructSignatures(source))
		isComparingJsxAttributes := source.objectFlags&ObjectFlagsJsxAttributes != 0
		if isPerformingCommonPropertyChecks && !r.c.hasCommonProperties(source, target, isComparingJsxAttributes) {
			if reportErrors {
				sourceString := r.c.TypeToString(core.IfElse(originalSource.alias != nil, originalSource, source))
				targetString := r.c.TypeToString(core.IfElse(originalTarget.alias != nil, originalTarget, target))
				calls := r.c.getSignaturesOfType(source, SignatureKindCall)
				constructs := r.c.getSignaturesOfType(source, SignatureKindConstruct)
				if len(calls) > 0 && r.isRelatedTo(r.c.getReturnTypeOfSignature(calls[0]), target, RecursionFlagsSource, false /*reportErrors*/) != TernaryFalse ||
					len(constructs) > 0 && r.isRelatedTo(r.c.getReturnTypeOfSignature(constructs[0]), target, RecursionFlagsSource, false /*reportErrors*/) != TernaryFalse {
					r.reportError(diagnostics.Value_of_type_0_has_no_properties_in_common_with_type_1_Did_you_mean_to_call_it, sourceString, targetString)
				} else {
					r.reportError(diagnostics.Type_0_has_no_properties_in_common_with_type_1, sourceString, targetString)
				}
			}
			return TernaryFalse
		}""", """	if r.relation == r.c.comparableRelation && target.flags&TypeFlagsNever == 0 && r.c.isSimpleTypeRelatedTo(target, source, r.relation, nil) {
		return TernaryTrue
	}
	if source.flags&^TypeFlagsStructuredOrInstantiable|target.flags&^(TypeFlagsStructuredOrInstantiable&^TypeFlagsUnion) != 0 {
		var reporter ErrorReporter
		if reportErrors {
			reporter = r.reportError
		}
		if r.c.isSimpleTypeRelatedToWorker(source, target, r.relation, reporter) {
			return TernaryTrue
		}
	}
	if source.flags&TypeFlagsStructuredOrInstantiable != 0 || target.flags&TypeFlagsStructuredOrInstantiable != 0 {
		if intersectionState&IntersectionStateTarget == 0 && source.objectFlags&ObjectFlagsFreshLiteral != 0 && isObjectLiteralType(source) {
			if r.hasExcessProperties(source, target, reportErrors) {
				if reportErrors {
					r.reportRelationError(headMessage, source, core.IfElse(originalTarget.alias != nil, originalTarget, target))
				}
				return TernaryFalse
			}
		}
		if target.weakState != 1 && intersectionState&IntersectionStateTarget == 0 &&
			target.flags&(TypeFlagsObject|TypeFlagsIntersection) != 0 &&
			source.flags&(TypeFlagsPrimitive|TypeFlagsObject|TypeFlagsIntersection) != 0 && source != r.c.globalObjectType &&
			(r.relation != r.c.comparableRelation || isUnitType(source)) &&
			r.c.isWeakType(target) && (len(r.c.getPropertiesOfType(source)) > 0 || r.c.typeHasCallOrConstructSignatures(source)) {
			if !r.c.hasCommonProperties(source, target, source.objectFlags&ObjectFlagsJsxAttributes != 0) {
				if reportErrors {
					r.reportWeakTypeError(originalSource, originalTarget, source, target)
				}
				return TernaryFalse
			}
		}""")
    rel.text += """
func (r *Relater) reportWeakTypeError(originalSource, originalTarget, source, target *Type) {
	sourceString := r.c.TypeToString(core.IfElse(originalSource.alias != nil, originalSource, source))
	targetString := r.c.TypeToString(core.IfElse(originalTarget.alias != nil, originalTarget, target))
	calls := r.c.getSignaturesOfType(source, SignatureKindCall)
	constructs := r.c.getSignaturesOfType(source, SignatureKindConstruct)
	if len(calls) > 0 && r.isRelatedTo(r.c.getReturnTypeOfSignature(calls[0]), target, RecursionFlagsSource, false /*reportErrors*/) != TernaryFalse ||
		len(constructs) > 0 && r.isRelatedTo(r.c.getReturnTypeOfSignature(constructs[0]), target, RecursionFlagsSource, false /*reportErrors*/) != TernaryFalse {
		r.reportError(diagnostics.Value_of_type_0_has_no_properties_in_common_with_type_1_Did_you_mean_to_call_it, sourceString, targetString)
	} else {
		r.reportError(diagnostics.Type_0_has_no_properties_in_common_with_type_1, sourceString, targetString)
	}
}
"""
    rel.sub("""	if isTupleType(target) {
		if r.c.isArrayOrTupleType(source) {""", """	if isTupleType(target) {
		if res, done := r.tuplePropertiesRelatedTo(source, target, reportErrors, excludedProperties, intersectionState); done {
			return res
		}
	}
	requireOptionalProperties := (r.relation == r.c.subtypeRelation || r.relation == r.c.strictSubtypeRelation) && !isObjectLiteralType(source) && !r.c.isEmptyArrayLiteralType(source) && !isTupleType(source)
	if !isObjectLiteralType(target) && len(excludedProperties.M) == 0 && !optionalsOnly && !(isTupleType(source) && isTupleType(target)) &&
		target.flags&TypeFlagsObject != 0 && target.objectFlags&ObjectFlagsMembersResolved != 0 &&
		(target.symbol == nil || target.symbol.Flags()&ast.SymbolFlagsValueModule == 0) {
		apparentSource, apparentTarget := r.c.getReducedApparentType(source), r.c.getReducedApparentType(target)
		if target == apparentTarget &&
			apparentSource.flags&TypeFlagsObject != 0 && apparentSource.objectFlags&ObjectFlagsMembersResolved != 0 &&
			(apparentSource.symbol == nil || apparentSource.symbol.Flags()&ast.SymbolFlagsValueModule == 0) {
			stTgt := apparentTarget.AsStructuredType()
			var lazyTarget *StructuredType
			var props []*ast.Symbol
			if stTgt.members == nil && stTgt.lazy != nil {
				lazyTarget = stTgt
				props = lazyTarget.lazy.layout.getLayoutProps()
			} else {
				props = stTgt.getProperties()
			}
			stSrc := apparentSource.AsStructuredType()
			if lazyTarget != nil && stSrc.members == nil && stSrc.lazy != nil && stSrc.lazy.layout == lazyTarget.lazy.layout {
				for ti, tp := range props {
					if tp.Flags()&ast.SymbolFlagsPrototype == 0 {
						sp := stSrc.getPropertyAt(ti)
						tp = lazyTarget.getPropertyAt(ti)
						if sp != nil && sp != tp {
							related := r.propertyRelatedTo(source, target, sp, tp, r.c.getNonMissingTypeOfSymbol, reportErrors, intersectionState, r.relation == r.c.comparableRelation)
							if related == TernaryFalse {
								return TernaryFalse
							}
							result &= related
						}
					}
				}
				return result
			}
			srcNames := namesOf(apparentSource)
			if srcNames != nil {
				useReverse := apparentSource != r.c.anyFunctionType && len(stSrc.getSignatures()) == 0 &&
					namesOf(apparentTarget) != nil && len(r.c.getLayoutPropertiesOfType(apparentSource))*3+12 < len(props) &&
					(!reportErrors || len(r.c.getLayoutPropertiesOfType(apparentSource)) <= 16)
				if !useReverse {
					mapped := r.c.mappedStateOfType(target)
					possible := r.c.possibleNames(apparentSource)
					base := len(r.propPairs)
					nearS := 0
					for ti, targetProp := range props {
						si := int32(-1)
						var sourceProp *ast.Symbol
						if possible.MayHave(targetProp) {
							if idx := srcNames.FindNamesakeAt(targetProp, nearS); idx >= 0 {
								nearS = idx + 1
								if r.c.symbolIsValue(srcNames.SymbolAt(idx)) {
									if stSrc.members != nil {
										sourceProp = srcNames.SymbolAt(idx)
									} else {
										si = int32(idx)
									}
								} else {
									sourceProp = r.c.getNamesakeOfGlobalFallback(apparentSource, stSrc, targetProp)
								}
							} else {
								sourceProp = r.c.getNamesakeOfGlobalFallback(apparentSource, stSrc, targetProp)
							}
						}
						if sourceProp == nil && si < 0 {
							if !isStaticPrivateIdentifierProperty(targetProp) && (requireOptionalProperties || !mapped.isOptional(targetProp) && targetProp.CheckFlags()&ast.CheckFlagsPartial == 0) {
								r.propPairs = r.propPairs[:base]
								if lazyTarget != nil {
									targetProp = lazyTarget.getPropertyAt(ti)
								}
								if reportErrors && r.c.shouldReportUnmatchedPropertyError(source, target) {
									r.reportUnmatchedProperty(source, target, targetProp, requireOptionalProperties)
								}
								return TernaryFalse
							}
						} else if targetProp.Flags()&ast.SymbolFlagsPrototype == 0 {
							r.propPairs = append(r.propPairs, relaterPropPair{ti: int32(ti), si: si, src: sourceProp, tgt: targetProp})
						}
					}
					end := len(r.propPairs)
					for k := base; k < end; k++ {
						p := r.propPairs[k]
						sp := p.src
						if p.si >= 0 {
							sp = stSrc.getPropertyAt(int(p.si))
						}
						tp := p.tgt
						if lazyTarget != nil {
							tp = lazyTarget.getPropertyAt(int(p.ti))
						}
						if sp != nil && sp != tp {
							related := r.propertyRelatedTo(source, target, sp, tp, r.c.getNonMissingTypeOfSymbol, reportErrors, intersectionState, r.relation == r.c.comparableRelation)
							if related == TernaryFalse {
								r.propPairs = r.propPairs[:base]
								return TernaryFalse
							}
							result &= related
						}
					}
					r.propPairs = r.propPairs[:base]
					return result
				}
			}
		}
	}
	return r.propertiesRelatedToSlow(source, target, reportErrors, excludedProperties, optionalsOnly, intersectionState, requireOptionalProperties)
}

func (r *Relater) tuplePropertiesRelatedTo(source *Type, target *Type, reportErrors bool, excludedProperties collections.Set[string], intersectionState IntersectionState) (Ternary, bool) {
	result := TernaryTrue
	if r.c.isArrayOrTupleType(source) {""")
    rel.sub("""			return result
		}
		if target.TargetTupleType().combinedFlags&ElementFlagsVariable != 0 {
			return TernaryFalse
		}
	}
	requireOptionalProperties := (r.relation == r.c.subtypeRelation || r.relation == r.c.strictSubtypeRelation) && !isObjectLiteralType(source) && !r.c.isEmptyArrayLiteralType(source) && !isTupleType(source)
	if !isObjectLiteralType(target) && len(excludedProperties.M) == 0 && !optionalsOnly && !(isTupleType(source) && isTupleType(target)) &&
		target.flags&TypeFlagsObject != 0 && target.objectFlags&ObjectFlagsMembersResolved != 0 &&
		(target.symbol == nil || target.symbol.Flags()&ast.SymbolFlagsValueModule == 0) {
		apparentSource, apparentTarget := r.c.getReducedApparentType(source), r.c.getReducedApparentType(target)
		if target == apparentTarget &&
			apparentSource.flags&TypeFlagsObject != 0 && apparentSource.objectFlags&ObjectFlagsMembersResolved != 0 &&
			(apparentSource.symbol == nil || apparentSource.symbol.Flags()&ast.SymbolFlagsValueModule == 0) {
			stTgt := apparentTarget.AsStructuredType()
			var lazyTarget *StructuredType
			var props []*ast.Symbol
			if stTgt.members == nil && stTgt.lazy != nil {
				lazyTarget = stTgt
				props = lazyTarget.lazy.layout.getLayoutProps()
			} else {
				props = stTgt.getProperties()
			}
			stSrc := apparentSource.AsStructuredType()
			if lazyTarget != nil && stSrc.members == nil && stSrc.lazy != nil && stSrc.lazy.layout == lazyTarget.lazy.layout {
				for ti, tp := range props {
					if tp.Flags()&ast.SymbolFlagsPrototype == 0 {
						sp := stSrc.getPropertyAt(ti)
						tp = lazyTarget.getPropertyAt(ti)
						if sp != nil && sp != tp {
							related := r.propertyRelatedTo(source, target, sp, tp, r.c.getNonMissingTypeOfSymbol, reportErrors, intersectionState, r.relation == r.c.comparableRelation)
							if related == TernaryFalse {
								return TernaryFalse
							}
							result &= related
						}
					}
				}
				return result
			}
			srcNames := namesOf(apparentSource)
			if srcNames != nil {
				useReverse := apparentSource != r.c.anyFunctionType && len(stSrc.getSignatures()) == 0 &&
					namesOf(apparentTarget) != nil && len(r.c.getLayoutPropertiesOfType(apparentSource))*3+12 < len(props) &&
					(!reportErrors || len(r.c.getLayoutPropertiesOfType(apparentSource)) <= 16)
				if !useReverse {
					mapped := r.c.mappedStateOfType(target)
					possible := r.c.possibleNames(apparentSource)
					base := len(r.propPairs)
					nearS := 0
					for ti, targetProp := range props {
						si := int32(-1)
						var sourceProp *ast.Symbol
						if possible.MayHave(targetProp) {
							if idx := srcNames.FindNamesakeAt(targetProp, nearS); idx >= 0 {
								nearS = idx + 1
								if r.c.symbolIsValue(srcNames.SymbolAt(idx)) {
									if stSrc.members != nil {
										sourceProp = srcNames.SymbolAt(idx)
									} else {
										si = int32(idx)
									}
								} else {
									sourceProp = r.c.getNamesakeOfGlobalFallback(apparentSource, stSrc, targetProp)
								}
							} else {
								sourceProp = r.c.getNamesakeOfGlobalFallback(apparentSource, stSrc, targetProp)
							}
						}
						if sourceProp == nil && si < 0 {
							if !isStaticPrivateIdentifierProperty(targetProp) && (requireOptionalProperties || !mapped.isOptional(targetProp) && targetProp.CheckFlags()&ast.CheckFlagsPartial == 0) {
								r.propPairs = r.propPairs[:base]
								if lazyTarget != nil {
									targetProp = lazyTarget.getPropertyAt(ti)
								}
								if reportErrors && r.c.shouldReportUnmatchedPropertyError(source, target) {
									r.reportUnmatchedProperty(source, target, targetProp, requireOptionalProperties)
								}
								return TernaryFalse
							}
						} else if targetProp.Flags()&ast.SymbolFlagsPrototype == 0 {
							r.propPairs = append(r.propPairs, relaterPropPair{ti: int32(ti), si: si, src: sourceProp, tgt: targetProp})
						}
					}
					end := len(r.propPairs)
					for k := base; k < end; k++ {
						p := r.propPairs[k]
						sp := p.src
						if p.si >= 0 {
							sp = stSrc.getPropertyAt(int(p.si))
						}
						tp := p.tgt
						if lazyTarget != nil {
							tp = lazyTarget.getPropertyAt(int(p.ti))
						}
						if sp != nil && sp != tp {
							related := r.propertyRelatedTo(source, target, sp, tp, r.c.getNonMissingTypeOfSymbol, reportErrors, intersectionState, r.relation == r.c.comparableRelation)
							if related == TernaryFalse {
								r.propPairs = r.propPairs[:base]
								return TernaryFalse
							}
							result &= related
						}
					}
					r.propPairs = r.propPairs[:base]
					return result
				}
			}
		}
	}
	unmatchedProperty := r.c.getUnmatchedProperty(source, target, requireOptionalProperties, false /*matchDiscriminantProperties*/)""", """			return result, true
		}
		if target.TargetTupleType().combinedFlags&ElementFlagsVariable != 0 {
			return TernaryFalse, true
		}
	return TernaryFalse, false
}

func (r *Relater) propertiesRelatedToSlow(source *Type, target *Type, reportErrors bool, excludedProperties collections.Set[string], optionalsOnly bool, intersectionState IntersectionState, requireOptionalProperties bool) Ternary {
	result := TernaryTrue
	unmatchedProperty := r.c.getUnmatchedProperty(source, target, requireOptionalProperties, false /*matchDiscriminantProperties*/)""")
    rel.sub("""			if !target.TargetTupleType().readonly && (r.c.isReadonlyArrayType(source) || isTupleType(source) && source.TargetTupleType().readonly) {
				return TernaryFalse
			}""", """			if !target.TargetTupleType().readonly && (r.c.isReadonlyArrayType(source) || isTupleType(source) && source.TargetTupleType().readonly) {
				return TernaryFalse, true
			}""")
    rel.sub("""			if !sourceRest && sourceArity < targetMinLength {
				if reportErrors {
					r.reportError(diagnostics.Source_has_0_element_s_but_target_requires_1, sourceArity, targetMinLength)
				}
				return TernaryFalse
			}
			if !targetHasVariableElement && targetArity < sourceMinLength {
				if reportErrors {
					r.reportError(diagnostics.Source_has_0_element_s_but_target_allows_only_1, sourceMinLength, targetArity)
				}
				return TernaryFalse
			}
			if !targetHasVariableElement && (sourceRest || targetArity < sourceArity) {
				if reportErrors {
					if sourceMinLength < targetMinLength {
						r.reportError(diagnostics.Target_requires_0_element_s_but_source_may_have_fewer, targetMinLength)
					} else {
						r.reportError(diagnostics.Target_allows_only_0_element_s_but_source_may_have_more, targetArity)
					}
				}
				return TernaryFalse
			}""", """			if !sourceRest && sourceArity < targetMinLength {
				if reportErrors {
					r.reportError(diagnostics.Source_has_0_element_s_but_target_requires_1, sourceArity, targetMinLength)
				}
				return TernaryFalse, true
			}
			if !targetHasVariableElement && targetArity < sourceMinLength {
				if reportErrors {
					r.reportError(diagnostics.Source_has_0_element_s_but_target_allows_only_1, sourceMinLength, targetArity)
				}
				return TernaryFalse, true
			}
			if !targetHasVariableElement && (sourceRest || targetArity < sourceArity) {
				if reportErrors {
					if sourceMinLength < targetMinLength {
						r.reportError(diagnostics.Target_requires_0_element_s_but_source_may_have_fewer, targetMinLength)
					} else {
						r.reportError(diagnostics.Target_allows_only_0_element_s_but_source_may_have_more, targetArity)
					}
				}
				return TernaryFalse, true
			}""")
    rel.sub("""					if sourcePosition >= targetArity {
						if reportErrors {
							r.reportError(diagnostics.Target_allows_only_0_element_s_but_source_may_have_more, targetArity)
						}
						return TernaryFalse
					}""", """					if sourcePosition >= targetArity {
						if reportErrors {
							r.reportError(diagnostics.Target_allows_only_0_element_s_but_source_may_have_more, targetArity)
						}
						return TernaryFalse, true
					}""")
    rel.sub("""				if targetFlags&ElementFlagsVariadic != 0 && sourceFlags&ElementFlagsVariadic == 0 {
					if reportErrors {
						r.reportError(diagnostics.Source_provides_no_match_for_variadic_element_at_position_0_in_target, targetPosition)
					}
					return TernaryFalse
				}
				if sourceFlags&ElementFlagsVariadic != 0 && targetFlags&ElementFlagsVariable == 0 {
					if reportErrors {
						r.reportError(diagnostics.Variadic_element_at_position_0_in_source_does_not_match_element_at_position_1_in_target, sourcePosition, targetPosition)
					}
					return TernaryFalse
				}
				if targetFlags&ElementFlagsRequired != 0 && sourceFlags&ElementFlagsRequired == 0 {
					if reportErrors {
						r.reportError(diagnostics.Source_provides_no_match_for_required_element_at_position_0_in_target, targetPosition)
					}
					return TernaryFalse
				}""", """				if targetFlags&ElementFlagsVariadic != 0 && sourceFlags&ElementFlagsVariadic == 0 {
					if reportErrors {
						r.reportError(diagnostics.Source_provides_no_match_for_variadic_element_at_position_0_in_target, targetPosition)
					}
					return TernaryFalse, true
				}
				if sourceFlags&ElementFlagsVariadic != 0 && targetFlags&ElementFlagsVariable == 0 {
					if reportErrors {
						r.reportError(diagnostics.Variadic_element_at_position_0_in_source_does_not_match_element_at_position_1_in_target, sourcePosition, targetPosition)
					}
					return TernaryFalse, true
				}
				if targetFlags&ElementFlagsRequired != 0 && sourceFlags&ElementFlagsRequired == 0 {
					if reportErrors {
						r.reportError(diagnostics.Source_provides_no_match_for_required_element_at_position_0_in_target, targetPosition)
					}
					return TernaryFalse, true
				}""")
    rel.sub("""					return TernaryFalse
				}
				result &= related
			}
			return result, true""", """					return TernaryFalse, true
				}
				result &= related
			}
			return result, true""")
    ch.sub("""	assignmentKind := getAssignmentTargetKind(node)
	if assignmentKind != AssignmentKindNone {
		if localOrExportSymbol.Flags()&ast.SymbolFlagsVariable == 0 && !(ast.IsInJSFile(node) && localOrExportSymbol.Flags()&ast.SymbolFlagsValueModule != 0) {
			var assignmentError *diagnostics.Message
			switch {
			case localOrExportSymbol.Flags()&ast.SymbolFlagsEnum != 0:
				assignmentError = diagnostics.Cannot_assign_to_0_because_it_is_an_enum
			case localOrExportSymbol.Flags()&ast.SymbolFlagsClass != 0:
				assignmentError = diagnostics.Cannot_assign_to_0_because_it_is_a_class
			case localOrExportSymbol.Flags()&ast.SymbolFlagsModule != 0:
				assignmentError = diagnostics.Cannot_assign_to_0_because_it_is_a_namespace
			case localOrExportSymbol.Flags()&ast.SymbolFlagsFunction != 0:
				assignmentError = diagnostics.Cannot_assign_to_0_because_it_is_a_function
			case localOrExportSymbol.Flags()&ast.SymbolFlagsAlias != 0:
				assignmentError = diagnostics.Cannot_assign_to_0_because_it_is_an_import
			default:
				assignmentError = diagnostics.Cannot_assign_to_0_because_it_is_not_a_variable
			}
			c.error(node, assignmentError, c.symbolToString(symbol))
			return c.errorType
		}
		if c.isReadonlySymbol(localOrExportSymbol) {
			if localOrExportSymbol.Flags()&ast.SymbolFlagsVariable != 0 {
				c.error(node, diagnostics.Cannot_assign_to_0_because_it_is_a_constant, c.symbolToString(symbol))
			} else {
				c.error(node, diagnostics.Cannot_assign_to_0_because_it_is_a_read_only_property, c.symbolToString(symbol))
			}
			return c.errorType
		}
	}
	isAlias := localOrExportSymbol.Flags()&ast.SymbolFlagsAlias != 0
	// We only narrow variables and parameters occurring in a non-assignment position. For all other
	// entities we simply return the declared type.
	if localOrExportSymbol.Flags()&ast.SymbolFlagsVariable != 0 {
		if assignmentKind == AssignmentKindDefinite {
			if isInCompoundLikeAssignment(node) {
				return c.getBaseTypeOfLiteralType(t)
			}
			return t
		}
	} else if isAlias {
		declaration = c.getDeclarationOfAliasSymbol(symbol)
	} else {
		return t
	}""", """	var assignmentKind AssignmentKind
	if p := node.Parent; p != nil && potentialAssignParent[p.Kind] {
		assignmentKind = getAssignmentTargetKind(node)
	}
	symFlags := localOrExportSymbol.Flags()
	if assignmentKind != AssignmentKindNone {
		if !c.checkIdentifierAssignment(node, symbol, localOrExportSymbol) {
			return c.errorType
		}
		if symFlags&ast.SymbolFlagsVariable != 0 && assignmentKind == AssignmentKindDefinite {
			if isInCompoundLikeAssignment(node) {
				return c.getBaseTypeOfLiteralType(t)
			}
			return t
		}
	}
	isAlias := symFlags&ast.SymbolFlagsAlias != 0
	if symFlags&ast.SymbolFlagsVariable == 0 {
		if !isAlias {
			return t
		}
		declaration = c.getDeclarationOfAliasSymbol(symbol)
	}""")
    ch.text += """
var potentialAssignParent = [512]bool{
	ast.KindBinaryExpression:            true,
	ast.KindPrefixUnaryExpression:       true,
	ast.KindPostfixUnaryExpression:      true,
	ast.KindForInStatement:              true,
	ast.KindForOfStatement:              true,
	ast.KindParenthesizedExpression:     true,
	ast.KindArrayLiteralExpression:      true,
	ast.KindSpreadElement:               true,
	ast.KindNonNullExpression:           true,
	ast.KindSpreadAssignment:            true,
	ast.KindShorthandPropertyAssignment: true,
	ast.KindPropertyAssignment:          true,
}

func (c *Checker) checkIdentifierAssignment(node *ast.Node, symbol, localOrExportSymbol *ast.Symbol) bool {
	if localOrExportSymbol.Flags()&ast.SymbolFlagsVariable == 0 && !(ast.IsInJSFile(node) && localOrExportSymbol.Flags()&ast.SymbolFlagsValueModule != 0) {
		var assignmentError *diagnostics.Message
		switch {
		case localOrExportSymbol.Flags()&ast.SymbolFlagsEnum != 0:
			assignmentError = diagnostics.Cannot_assign_to_0_because_it_is_an_enum
		case localOrExportSymbol.Flags()&ast.SymbolFlagsClass != 0:
			assignmentError = diagnostics.Cannot_assign_to_0_because_it_is_a_class
		case localOrExportSymbol.Flags()&ast.SymbolFlagsModule != 0:
			assignmentError = diagnostics.Cannot_assign_to_0_because_it_is_a_namespace
		case localOrExportSymbol.Flags()&ast.SymbolFlagsFunction != 0:
			assignmentError = diagnostics.Cannot_assign_to_0_because_it_is_a_function
		case localOrExportSymbol.Flags()&ast.SymbolFlagsAlias != 0:
			assignmentError = diagnostics.Cannot_assign_to_0_because_it_is_an_import
		default:
			assignmentError = diagnostics.Cannot_assign_to_0_because_it_is_not_a_variable
		}
		c.error(node, assignmentError, c.symbolToString(symbol))
		return false
	}
	if c.isReadonlySymbol(localOrExportSymbol) {
		if localOrExportSymbol.Flags()&ast.SymbolFlagsVariable != 0 {
			c.error(node, diagnostics.Cannot_assign_to_0_because_it_is_a_constant, c.symbolToString(symbol))
		} else {
			c.error(node, diagnostics.Cannot_assign_to_0_because_it_is_a_read_only_property, c.symbolToString(symbol))
		}
		return false
	}
	return true
}
"""

    # Wave 42: Fast Parser paths (expression end peek, member/call rest bail, lookAhead peeks,
    # delimited list fast terminator/ident, finishNodeNoAdopt on top 6 AST nodes),
    # resolveObjectTypeMembers/getMemberLayout empty-slice & closure-skip + fast layout key,
    # zero-alloc 1-param getObjectTypeInstantiationMiss, and FlowFlagsCall assertion caching.
    files["scanner/scanner.go"].text += """
func (s *Scanner) PeekNonSpaceByte() byte {
	text := s.text
	end := s.end
	p := s.pos
	for p < end {
		b := text[p]
		if b != ' ' && b != '\\t' && b != '\\n' && b != '\\r' {
			return b
		}
		p++
	}
	return 0
}

func (s *Scanner) NextByteEndsExpr() bool {
	b := s.PeekNonSpaceByte()
	return b == ',' || b == ')' || b == ';' || b == '}' || b == ']' || b == ':'
}
"""
    p42 = files["parser/parser.go"]
    p42.sub("""func (p *Parser) finishNodeWithEnd(node *ast.Node, pos int, end int) *ast.Node {""",
            """func (p *Parser) finishNodeNoAdopt(node *ast.Node, pos int) *ast.Node {
	node.Loc = core.NewTextRange(pos, p.nodePos())
	node.Flags |= p.contextFlags
	if p.hasParseError {
		node.Flags |= ast.NodeFlagsThisNodeHasError
		p.hasParseError = false
	}
	return node
}

func (p *Parser) finishNodeWithEnd(node *ast.Node, pos int, end int) *ast.Node {""")
    p42.sub("""	return p.finishNode(p.factory.NewLiteralTypeNode(expression), pos)
}

func (p *Parser) parseTypeReference() *ast.Node {
	pos := p.nodePos()
	return p.finishNode(p.factory.NewTypeReferenceNode(p.parseEntityNameOfTypeReference(), p.parseTypeArgumentsOfTypeReference()), pos)
}""", """	node := p.factory.NewLiteralTypeNode(expression)
	if expression != nil {
		expression.Parent = node
	}
	return p.finishNodeNoAdopt(node, pos)
}

func (p *Parser) parseTypeReference() *ast.Node {
	pos := p.nodePos()
	name := p.parseEntityNameOfTypeReference()
	typeArgs := p.parseTypeArgumentsOfTypeReference()
	node := p.factory.NewTypeReferenceNode(name, typeArgs)
	if name != nil {
		name.Parent = node
	}
	if typeArgs != nil {
		ast.AdoptAll(node, typeArgs.Nodes)
	}
	return p.finishNodeNoAdopt(node, pos)
}""")
    p42.sub("""		entity = p.finishNode(p.factory.NewQualifiedName(entity, p.parseRightSideOfDot(allowReservedWords, allowPrivateName, true /*allowUnicodeEscapeSequenceInIdentifierName*/)), pos)""",
            """		right := p.parseRightSideOfDot(allowReservedWords, allowPrivateName, true /*allowUnicodeEscapeSequenceInIdentifierName*/)
		qn := p.factory.NewQualifiedName(entity, right)
		if entity != nil {
			entity.Parent = qn
		}
		if right != nil {
			right.Parent = qn
		}
		entity = p.finishNodeNoAdopt(qn, pos)""")
    p42.sub("""func (p *Parser) makeBinaryExpression(left *ast.Expression, operatorToken *ast.Node, right *ast.Expression, pos int) *ast.Node {
	return p.checkCommonJSModuleIndicator(p.finishNode(p.factory.NewBinaryExpression(nil /*modifiers*/, left, nil /*typeNode*/, operatorToken, right), pos))
}""", """func (p *Parser) makeBinaryExpression(left *ast.Expression, operatorToken *ast.Node, right *ast.Expression, pos int) *ast.Node {
	node := p.factory.NewBinaryExpression(nil /*modifiers*/, left, nil /*typeNode*/, operatorToken, right)
	if left != nil {
		left.Parent = node
	}
	if operatorToken != nil {
		operatorToken.Parent = node
	}
	if right != nil {
		right.Parent = node
	}
	return p.checkCommonJSModuleIndicator(p.finishNodeNoAdopt(node, pos))
}""")
    p42.sub("""	return p.finishNode(propertyAccess, pos)
}""", """	if expression != nil {
		expression.Parent = propertyAccess
	}
	if questionDotToken != nil {
		questionDotToken.Parent = propertyAccess
	}
	if name != nil {
		name.Parent = propertyAccess
	}
	return p.finishNodeNoAdopt(propertyAccess, pos)
}""")
    p42.sub("""			expression = p.checkCommonJSModuleIndicator(p.checkJSSyntax(p.finishNode(p.factory.NewCallExpression(expression, questionDotToken, typeArguments, argumentList, core.IfElse(isOptionalChain, ast.NodeFlagsOptionalChain, ast.NodeFlagsNone)), pos)))""",
            """			callNode := p.factory.NewCallExpression(expression, questionDotToken, typeArguments, argumentList, core.IfElse(isOptionalChain, ast.NodeFlagsOptionalChain, ast.NodeFlagsNone))
			if expression != nil {
				expression.Parent = callNode
			}
			if questionDotToken != nil {
				questionDotToken.Parent = callNode
			}
			if typeArguments != nil {
				ast.AdoptAll(callNode, typeArguments.Nodes)
			}
			if argumentList != nil {
				ast.AdoptAll(callNode, argumentList.Nodes)
			}
			expression = p.checkCommonJSModuleIndicator(p.checkJSSyntax(p.finishNodeNoAdopt(callNode, pos)))""")
    p42.sub("""func (p *Parser) parseMemberExpressionRest(pos int, expression *ast.Expression, allowOptionalChain bool) *ast.Expression {
	for {
		var questionDotToken *ast.Node""", """func (p *Parser) parseMemberExpressionRest(pos int, expression *ast.Expression, allowOptionalChain bool) *ast.Expression {
	for {
		switch p.token {
		case ast.KindDotToken, ast.KindQuestionDotToken, ast.KindOpenBracketToken,
			ast.KindNoSubstitutionTemplateLiteral, ast.KindTemplateHead,
			ast.KindExclamationToken, ast.KindLessThanToken, ast.KindLessThanLessThanToken:
		default:
			return expression
		}
		var questionDotToken *ast.Node""")
    p42.sub("""func (p *Parser) parseCallExpressionRest(pos int, expression *ast.Expression) *ast.Expression {
	for {
		expression = p.parseMemberExpressionRest(pos, expression /*allowOptionalChain*/, true)""", """func (p *Parser) parseCallExpressionRest(pos int, expression *ast.Expression) *ast.Expression {
	for {
		switch p.token {
		case ast.KindCommaToken, ast.KindCloseParenToken, ast.KindSemicolonToken, ast.KindCloseBraceToken, ast.KindCloseBracketToken, ast.KindColonToken:
			return expression
		}
		expression = p.parseMemberExpressionRest(pos, expression /*allowOptionalChain*/, true)""")
    p42.sub("""func (p *Parser) isStartOfFunctionTypeOrConstructorType() bool {
	return p.token == ast.KindLessThanToken ||
		p.token == ast.KindOpenParenToken && p.lookAhead((*Parser).nextIsUnambiguouslyStartOfFunctionType) ||
		p.token == ast.KindNewKeyword ||
		p.token == ast.KindAbstractKeyword && p.lookAhead((*Parser).nextTokenIsNewKeyword)
}""", """func (p *Parser) isStartOfFunctionTypeOrConstructorType() bool {
	switch p.token {
	case ast.KindLessThanToken, ast.KindNewKeyword:
		return true
	case ast.KindOpenParenToken:
		b := p.scanner.PeekNonSpaceByte()
		if b == ')' {
			return true
		}
		if b == '"' || b == '\\'' || (b >= '0' && b <= '9') {
			return false
		}
		return p.lookAhead((*Parser).nextIsUnambiguouslyStartOfFunctionType)
	case ast.KindAbstractKeyword:
		return p.lookAhead((*Parser).nextTokenIsNewKeyword)
	default:
		return false
	}
}""")
    p42.sub("""func (p *Parser) parseTupleElementNameOrTupleElementType() *ast.Node {
	if p.lookAhead((*Parser).scanStartOfNamedTupleElement) {""", """func (p *Parser) parseTupleElementNameOrTupleElementType() *ast.Node {
	mayBeNamed := p.token == ast.KindDotDotDotToken
	if !mayBeNamed && tokenIsIdentifierOrKeyword(p.token) {
		b := p.scanner.PeekNonSpaceByte()
		mayBeNamed = b == ':' || b == '?' || b == '/'
	}
	if mayBeNamed && p.lookAhead((*Parser).scanStartOfNamedTupleElement) {""")
    p42.sub("""	start := len(p.listStack)
	for {
		if p.isListElement(kind, false /*inErrorRecovery*/) {""", """	var fastTerm ast.Kind
	switch kind {
	case PCArgumentExpressions:
		fastTerm = ast.KindCloseParenToken
	case PCTypeArguments, PCTypeParameters:
		fastTerm = ast.KindGreaterThanToken
	case PCObjectLiteralMembers:
		fastTerm = ast.KindCloseBraceToken
	case PCArrayLiteralMembers, PCTupleElementTypes:
		fastTerm = ast.KindCloseBracketToken
	}
	start := len(p.listStack)
	for {
		var isElem bool
		if fastTerm != ast.KindUnknown {
			tok := p.token
			if tok == fastTerm {
				break
			}
			isElem = tok == ast.KindIdentifier || p.isListElement(kind, false /*inErrorRecovery*/)
		} else {
			isElem = p.isListElement(kind, false /*inErrorRecovery*/)
		}
		if isElem {""")
    ch.sub("""	} else {
		mapper = newTypeMapper(typeParameters, typeArguments)
		callSignatures = c.instantiateSignatures(resolved.declaredCallSignatures, mapper)
		constructSignatures = c.instantiateSignatures(resolved.declaredConstructSignatures, mapper)
		indexInfos = c.instantiateIndexInfos(resolved.declaredIndexInfos, mapper)
	}""", """	} else {
		mapper = newTypeMapper(typeParameters, typeArguments)
		if len(resolved.declaredCallSignatures) != 0 {
			callSignatures = c.instantiateSignatures(resolved.declaredCallSignatures, mapper)
		}
		if len(resolved.declaredConstructSignatures) != 0 {
			constructSignatures = c.instantiateSignatures(resolved.declaredConstructSignatures, mapper)
		}
		if len(resolved.declaredIndexInfos) != 0 {
			indexInfos = c.instantiateIndexInfos(resolved.declaredIndexInfos, mapper)
		}
	}""")
    ch.sub("""		indexInfos = core.Concatenate(indexInfos, core.Filter(inheritedIndexInfos, func(info *IndexInfo) bool {
			return findIndexInfo(indexInfos, info.keyType) == nil
		}))""", """		if len(inheritedIndexInfos) != 0 {
			if len(indexInfos) == 0 {
				indexInfos = inheritedIndexInfos
			} else {
				for _, info := range inheritedIndexInfos {
					if findIndexInfo(indexInfos, info.keyType) == nil {
						indexInfos = append(indexInfos, info)
					}
				}
			}
		}""")
    ch.sub("""func (c *Checker) getMemberLayout(t *Type, baseTypes []*Type) *MemberLayout {
	if t.objectFlags&ObjectFlagsReference == 0 {
		return c.createMemberLayout(t, baseTypes)
	}
	source := c.getTargetType(t)
	key := c.getMemberLayoutKey(source, baseTypes)
	layout := words.At[MemberLayout](c.answers.find(answerKey(answersLayout, key)))
	if layout == nil {
		layout = c.createMemberLayout(source, baseTypes)
		c.answers.set(answerKey(answersLayout, key), words.Of(layout))
	}
	return layout
}""", """func (c *Checker) getMemberLayout(t *Type, baseTypes []*Type) *MemberLayout {
	if t.objectFlags&ObjectFlagsReference == 0 {
		return c.createMemberLayout(t, baseTypes)
	}
	source := c.getTargetType(t)
	if len(baseTypes) == 0 {
		intf := source.AsInterfaceType()
		dc := int32(intf.declaredMembers.Len())
		if layout := intf.defaultLayout; layout != nil && layout.declaredCount == dc {
			return layout
		}
		layout := c.createMemberLayout(source, baseTypes)
		layout.declaredCount = dc
		if intf.defaultLayout == nil {
			layout = words.Publish(&intf.defaultLayout, layout)
		} else {
			intf.defaultLayout = layout
		}
		return layout
	}
	key := c.getMemberLayoutKey(source, baseTypes)
	layout := words.At[MemberLayout](c.answers.find(answerKey(answersLayout, key)))
	if layout == nil {
		layout = c.createMemberLayout(source, baseTypes)
		c.answers.set(answerKey(answersLayout, key), words.Of(layout))
	}
	return layout
}""")
    ch.sub("""		if nParams <= 4 {
			switch nParams {
			case 1:
				typeArguments = []*Type{a0}
			case 2:
				typeArguments = []*Type{a0, a1}
			case 3:
				typeArguments = []*Type{a0, a1, a2}
			default:
				typeArguments = []*Type{a0, a1, a2, a3}
			}
		}
		newMapper := newTypeMapper(typeParameters, typeArguments)""", """		var newMapper *TypeMapper
		switch nParams {
		case 1:
			newMapper = newSimpleTypeMapper(typeParameters[0], a0)
		case 2:
			newMapper = newPairTypeMapper(typeParameters[0], typeParameters[1], a0, a1)
		case 3:
			newMapper = newTripleTypeMapper(typeParameters[0], typeParameters[1], typeParameters[2], a0, a1, a2)
		case 4:
			typeArguments = []*Type{a0, a1, a2, a3}
			newMapper = newTypeMapper(typeParameters, typeArguments)
		default:
			newMapper = newTypeMapper(typeParameters, typeArguments)
		}""")
    ch.sub("""			resultCouldContainObjectFlags := c.someCouldContainTypeVariables(typeArguments)""", """			var resultCouldContainObjectFlags bool
			switch nParams {
			case 1:
				resultCouldContainObjectFlags = c.couldContainTypeVariables(a0)
			case 2:
				resultCouldContainObjectFlags = c.couldContainTypeVariables(a0) || c.couldContainTypeVariables(a1)
			case 3:
				resultCouldContainObjectFlags = c.couldContainTypeVariables(a0) || c.couldContainTypeVariables(a1) || c.couldContainTypeVariables(a2)
			case 4:
				resultCouldContainObjectFlags = c.couldContainTypeVariables(a0) || c.couldContainTypeVariables(a1) || c.couldContainTypeVariables(a2) || c.couldContainTypeVariables(a3)
			default:
				resultCouldContainObjectFlags = c.someCouldContainTypeVariables(typeArguments)
			}""")
    files["checker/flow.go"].sub("""		if predicate != nil && (predicate.kind == TypePredicateKindAssertsThis || predicate.kind == TypePredicateKindAssertsIdentifier) {
			flowType := c.getTypeAtFlowNode(f, flow.Antecedent)""", """		if predicate != nil && (predicate.kind == TypePredicateKindAssertsThis || predicate.kind == TypePredicateKindAssertsIdentifier) {
			if len(c.flowLoopStack) == 0 {
				c.recordFlowCallAssert(flow, predicate)
			}
			flowType := c.getTypeAtFlowNode(f, flow.Antecedent)""")

    # Wave 43: filesParser.start inline duplicate skip,
    # StructuredType.getMemberHashed/getNamesake inline property hit, instantiateTypeNow fast TypeParameter skip,
    # and CompareTypes inline string-literal comparison.
    # (Scanner 2-3 byte keyword fast path is integrated directly into Scanner.scanIdent.)
    files["compiler/filesparser.go"].sub("""func getParseTaskData(task *parseTask) *parseTaskData {
	td := parseTaskDataPool.Get().(*parseTaskData)
	td.tasks[task.normalizedFilePath] = task
	td.lowestDepth = math.MaxInt
	return td
}

func putParseTaskData(td *parseTaskData) {
	clear(td.tasks)
	parseTaskDataPool.Put(td)
}

type parseTaskData struct {
	// map of tasks by file casing
	tasks           map[tspath.RootedFilePath]*parseTask""", """func getParseTaskData(task *parseTask) *parseTaskData {
	td := parseTaskDataPool.Get().(*parseTaskData)
	td.firstTask = task
	td.tasks[task.normalizedFilePath] = task
	td.lowestDepth = math.MaxInt
	return td
}

func putParseTaskData(td *parseTaskData) {
	td.firstTask = nil
	clear(td.tasks)
	parseTaskDataPool.Put(td)
}

type parseTaskData struct {
	// map of tasks by file casing
	tasks           map[tspath.RootedFilePath]*parseTask
	firstTask       *parseTask""")
    files["compiler/filesparser.go"].sub("""		task.data = data
		if !loaded {
			w.early.met(task.path)
			activeParsers.ahead(ctx, loader, task)
		}

		w.wg.Queue(func() {""", """		task.data = data
		if !loaded {
			w.early.met(task.path)
			activeParsers.ahead(ctx, loader, task)
		} else if len(data.tasks) == 1 && data.firstTask != nil && data.firstTask.loaded &&
			data.firstTask.normalizedFilePath == task.normalizedFilePath &&
			(data.packageId.Name != "" || task.packageId == nil) {
			currentDepth := core.IfElse(task.increaseDepth, depth+1, depth)
			if currentDepth >= data.lowestDepth && (!task.elideOnDepth || currentDepth <= w.maxDepth) {
				tasks[i].loadedTask = data.firstTask
				continue
			}
		}

		w.wg.Queue(func() {""")
    files["checker/types.go"].sub("""func (t *StructuredType) getMemberHashed(name string, hash uint32) *ast.Symbol {
	if m := t.members; m != nil {
		return m.GetHashed(name, hash)
	}
	if lazy := t.getLazyState(); lazy != nil {
		if i := lazy.layout.members.FindHashed(name, hash); i >= 0 {
			return t.getPropertyAt(i)
		}
	}
	return nil
}

func (t *StructuredType) getNamesake(prop *ast.Symbol) *ast.Symbol {
	if m := t.members; m != nil {
		return m.GetNamesake(prop)
	}
	if lazy := t.getLazyState(); lazy != nil {
		if i := lazy.layout.members.FindNamesake(prop); i >= 0 {
			return t.getPropertyAt(i)
		}
	}
	return nil
}""", """func (t *StructuredType) getMemberHashed(name string, hash uint32) *ast.Symbol {
	m := t.members
	if m == nil {
		lazy := t.lazy
		if lazy == nil {
			return nil
		}
		m = lazy.layout.members
	}
	i := m.FindHashed(name, hash)
	if i < 0 {
		return nil
	}
	if t.members != nil {
		return m.SymbolAt(i)
	}
	if i < len(t.properties) {
		if p := t.properties[i]; p != nil {
			return p
		}
	}
	return t.getPropertyAtSlow(i)
}

func (t *StructuredType) getNamesake(prop *ast.Symbol) *ast.Symbol {
	m := t.members
	if m == nil {
		lazy := t.lazy
		if lazy == nil {
			return nil
		}
		m = lazy.layout.members
	}
	i := m.FindNamesake(prop)
	if i < 0 {
		return nil
	}
	if t.members != nil {
		return m.SymbolAt(i)
	}
	if i < len(t.properties) {
		if p := t.properties[i]; p != nil {
			return p
		}
	}
	return t.getPropertyAtSlow(i)
}""")
    ch.sub("""	if t.flags&TypeFlagsTypeParameter != 0 && m.kind <= TypeMapperKindArrayToSingle {
		c.TotalInstantiationCount++
		c.instantiationCount++
		return getMappedType(t, m)
	}""", """	if t.flags&TypeFlagsTypeParameter != 0 {
		tp := getNonDistributedTypeParameter(t)
		if m.variables != 0 && m.variables&variableBitOf(tp) == 0 {
			c.TotalInstantiationCount++
			c.instantiationCount++
			return tp
		}
	}""")
    files["checker/utilities.go"].sub("""		if f1 == f2 && f1&(TypeFlagsAny|TypeFlagsUnknown|TypeFlagsString|TypeFlagsNumber|TypeFlagsBoolean|TypeFlagsBigInt|TypeFlagsESSymbol|TypeFlagsVoid|TypeFlagsUndefined|TypeFlagsNull|TypeFlagsNever|TypeFlagsNonPrimitive) != 0 && t1.alias == nil && t2.alias == nil && t1.symbol == nil && t2.symbol == nil {
			return int(t1.id) - int(t2.id)
		}""", """		if f1 == f2 {
			if f1 == TypeFlagsStringLiteral && t1.alias == nil && t2.alias == nil {
				if c := strings.Compare(t1.AsLiteralType().value.(string), t2.AsLiteralType().value.(string)); c != 0 {
					return c
				}
				return int(t1.id) - int(t2.id)
			}
			if f1&(TypeFlagsAny|TypeFlagsUnknown|TypeFlagsString|TypeFlagsNumber|TypeFlagsBoolean|TypeFlagsBigInt|TypeFlagsESSymbol|TypeFlagsVoid|TypeFlagsUndefined|TypeFlagsNull|TypeFlagsNever|TypeFlagsNonPrimitive) != 0 && t1.alias == nil && t2.alias == nil && t1.symbol == nil && t2.symbol == nil {
				return int(t1.id) - int(t2.id)
			}
		}""")

    # Wave 45A: Phase 1 module resolution & filesParser overhaul.
    # 1. Two-level MRU moduleResolutionCache (avoids re-hashing 100B containingDirectory per import).
    # 2. Nearest existing node_modules + @types ancestor skip map + per-node_modules package lookup cache.
    # 3. Eliminate taskDataByPath.Load and seen[data] map lookups in filesParser.getProcessedFiles.
    files["module/cache.go"].sub(
        '\t"github.com/microsoft/TypeScript/tsc/internal/core"\n',
        '\t"github.com/microsoft/TypeScript/tsc/internal/core"\n\t"github.com/microsoft/TypeScript/tsc/internal/goosert/host"\n',
    )
    files["module/cache.go"].sub("""type moduleResolutionCache struct {
	cache collections.SyncMap[moduleResolutionCacheKey, *ResolvedModule]
}

func (c *moduleResolutionCache) Get(key moduleResolutionCacheKey) (*ResolvedModule, bool) {
	return c.cache.Load(key)
}

func (c *moduleResolutionCache) Set(key moduleResolutionCacheKey, value *ResolvedModule) {
	c.cache.LoadOrStore(key, value)
}""", """type dirModResKey struct {
	moduleName         string
	resolutionMode     core.ResolutionMode
	redirectConfigName tspath.RootedFilePath
}

type moduleResolutionCache struct {
	cache   collections.SyncMap[moduleResolutionCacheKey, *ResolvedModule]
	byDir   map[tspath.RootedDirectoryPath]map[dirModResKey]*ResolvedModule
	lastDir tspath.RootedDirectoryPath
	lastSub map[dirModResKey]*ResolvedModule
}

func (c *moduleResolutionCache) Get(key moduleResolutionCacheKey) (*ResolvedModule, bool) {
	dk := dirModResKey{moduleName: key.moduleName, resolutionMode: key.resolutionMode, redirectConfigName: key.redirectConfigName}
	if !host.IsCommon() {
		if c.lastSub != nil && c.lastDir == key.containingDirectory {
			v, ok := c.lastSub[dk]
			return v, ok
		}
		if c.byDir != nil {
			if sub := c.byDir[key.containingDirectory]; sub != nil {
				c.lastDir = key.containingDirectory
				c.lastSub = sub
				v, ok := sub[dk]
				return v, ok
			}
		}
		return nil, false
	}
	if c.byDir != nil {
		if sub := c.byDir[key.containingDirectory]; sub != nil {
			if v, ok := sub[dk]; ok {
				return v, true
			}
		}
	}
	return c.cache.Load(key)
}

func (c *moduleResolutionCache) Set(key moduleResolutionCacheKey, value *ResolvedModule) {
	if !host.IsCommon() {
		dk := dirModResKey{moduleName: key.moduleName, resolutionMode: key.resolutionMode, redirectConfigName: key.redirectConfigName}
		if c.lastSub != nil && c.lastDir == key.containingDirectory {
			if _, exists := c.lastSub[dk]; !exists {
				c.lastSub[dk] = value
			}
			return
		}
		if c.byDir == nil {
			c.byDir = make(map[tspath.RootedDirectoryPath]map[dirModResKey]*ResolvedModule, 128)
		}
		sub := c.byDir[key.containingDirectory]
		if sub == nil {
			sub = make(map[dirModResKey]*ResolvedModule, 8)
			c.byDir[key.containingDirectory] = sub
		}
		c.lastDir = key.containingDirectory
		c.lastSub = sub
		if _, exists := sub[dk]; !exists {
			sub[dk] = value
		}
		return
	}
	c.cache.LoadOrStore(key, value)
}""")
    files["module/resolver.go"].sub(
        '\t"github.com/microsoft/TypeScript/tsc/internal/core"\n',
        '\t"github.com/microsoft/TypeScript/tsc/internal/core"\n\t"github.com/microsoft/TypeScript/tsc/internal/goosert/host"\n',
    )
    files["module/resolver.go"].sub(
        "\tresolvePackageDirectoryOnly             bool\n",
        "\tresolvePackageDirectoryOnly             bool\n\tresolutionMode                          core.ResolutionMode\n",
    )
    files["module/resolver.go"].sub(
        "\t\tcontentMapperFileMatcher: resolver.contentMappers.FileMatcher,\n\t}",
        "\t\tcontentMapperFileMatcher: resolver.contentMappers.FileMatcher,\n\t\tresolutionMode:           resolutionMode,\n\t}",
    )
    files["module/resolver.go"].sub("""	// Cached representations for `core.CompilerOptions.paths`, keyed by the
	// path mappings themselves. This does not handle other path patterns such
	// as `typesVersions`.
	parsedPatternsForPaths parsedPatternsCache
}""", """	// Cached representations for `core.CompilerOptions.paths`, keyed by the
	// path mappings themselves. This does not handle other path patterns such
	// as `typesVersions`.
	parsedPatternsForPaths parsedPatternsCache

	lastFile           tspath.RootedFilePath
	lastFileDir        tspath.RootedDirectoryPath
	nearestNodeModules map[tspath.RootedDirectoryPath]*nmDirEntry
	nmLookupCache      map[nmLookupKey]nmLookupResult
}

type nmDirEntry struct {
	parent     tspath.RootedDirectoryPath
	folder     tspath.RootedDirectoryPath
	atTypes    tspath.RootedDirectoryPath
	hasAtTypes bool
	exists     bool
}

type nmLookupKey struct {
	folder         tspath.RootedDirectoryPath
	name           string
	ext            extensions
	features       NodeResolutionFeatures
	resolutionMode core.ResolutionMode
	esmMode        bool
	typesScopeOnly bool
}

type nmLookupResult struct {
	res                         *resolved
	candidateEndingIsFromConfig bool
	resolvedPackageDirectory    bool
}

var noNodeModulesEntry = &nmDirEntry{}

func (r *DefaultResolver) findNearestNodeModules(dir tspath.RootedDirectoryPath) *nmDirEntry {
	if r.nearestNodeModules != nil {
		if e := r.nearestNodeModules[dir]; e != nil {
			return e
		}
	} else {
		r.nearestNodeModules = make(map[tspath.RootedDirectoryPath]*nmDirEntry, 256)
	}
	var visited [16]tspath.RootedDirectoryPath
	nVisited := 0
	var extraVisited []tspath.RootedDirectoryPath
	cur := dir
	var found *nmDirEntry
	for {
		if e := r.nearestNodeModules[cur]; e != nil {
			found = e
			break
		}
		if nVisited < len(visited) {
			visited[nVisited] = cur
			nVisited++
		} else {
			extraVisited = append(extraVisited, cur)
		}
		parent := cur.AsPath().Directory()
		nextDir := parent
		if parent == cur {
			nextDir = ""
		}
		if cur.AsPath().BaseName() != "node_modules" {
			nmFolder := cur.ResolveDirectory("node_modules")
			if r.fs.DirectoryExists(nmFolder) {
				atTypes := nmFolder.ResolveDirectory("@types")
				hasAtTypes := r.fs.DirectoryExists(atTypes)
				found = &nmDirEntry{
					parent:     nextDir,
					folder:     nmFolder,
					atTypes:    atTypes,
					hasAtTypes: hasAtTypes,
					exists:     true,
				}
				break
			}
		}
		if nextDir == "" {
			found = noNodeModulesEntry
			break
		}
		cur = nextDir
	}
	for i := 0; i < nVisited; i++ {
		r.nearestNodeModules[visited[i]] = found
	}
	for _, v := range extraVisited {
		r.nearestNodeModules[v] = found
	}
	return found
}""")
    files["module/resolver.go"].sub("""func (r *DefaultResolver) ResolveModuleName(moduleName string, containingFile tspath.RootedFilePath, resolutionMode core.ResolutionMode, redirectedReference ResolvedProjectReference) (*ResolvedModule, []DiagAndArgs, error) {
	result, trace := r.resolveModuleName(moduleName, containingFile.AsPath(), containingFile.Directory(), resolutionMode, redirectedReference)
	return result, trace, nil
}""", """func (r *DefaultResolver) ResolveModuleName(moduleName string, containingFile tspath.RootedFilePath, resolutionMode core.ResolutionMode, redirectedReference ResolvedProjectReference) (*ResolvedModule, []DiagAndArgs, error) {
	var dir tspath.RootedDirectoryPath
	if !host.IsCommon() {
		if r.lastFile == containingFile && r.lastFileDir != "" {
			dir = r.lastFileDir
		} else {
			dir = containingFile.Directory()
			r.lastFile = containingFile
			r.lastFileDir = dir
		}
	} else {
		dir = containingFile.Directory()
	}
	result, trace := r.resolveModuleName(moduleName, containingFile.AsPath(), dir, resolutionMode, redirectedReference)
	return result, trace, nil
}""")
    files["module/resolver.go"].sub("""func (r *resolutionState) loadModuleFromNearestNodeModulesDirectoryWorker(ext extensions, mode core.ResolutionMode, typesScopeOnly bool) *resolved {
	result, _ := r.containingDirectory.ForEachAncestorDirectory(
		func(directory tspath.RootedDirectoryPath) (result *resolved, stop bool) {
			// !!! stop at global cache
			if directory.AsPath().BaseName() != "node_modules" {
				result := r.loadModuleFromImmediateNodeModulesDirectory(ext, directory, typesScopeOnly)
				return result, !result.shouldContinueSearching()
			}
			return continueSearching(), false
		},
	)
	return result
}""", """func (r *resolutionState) loadModuleFromNearestNodeModulesDirectoryWorker(ext extensions, mode core.ResolutionMode, typesScopeOnly bool) *resolved {
	if r.tracer == nil && !host.IsCommon() {
		canCache := r.compilerOptions == r.resolver.compilerOptions && len(r.contentMapperExtensions) == 0 && !r.resolvePackageDirectoryOnly && !r.isConfigLookup && len(r.diagnostics) == 0 && r.unclaimedCandidate == ""
		for dir := r.containingDirectory; dir != ""; {
			entry := r.resolver.findNearestNodeModules(dir)
			if !entry.exists {
				return continueSearching()
			}
			var res *resolved
			if canCache {
				key := nmLookupKey{
					folder:         entry.folder,
					name:           r.name,
					ext:            ext,
					features:       r.features,
					resolutionMode: r.resolutionMode,
					esmMode:        r.esmMode,
					typesScopeOnly: typesScopeOnly,
				}
				if r.resolver.nmLookupCache != nil {
					if cached, ok := r.resolver.nmLookupCache[key]; ok {
						if cached.candidateEndingIsFromConfig {
							r.candidateEndingIsFromConfig = true
						}
						if cached.resolvedPackageDirectory {
							r.resolvedPackageDirectory = true
						}
						res = cached.res
						if !res.shouldContinueSearching() {
							return res
						}
						dir = entry.parent
						continue
					}
				} else {
					r.resolver.nmLookupCache = make(map[nmLookupKey]nmLookupResult, 512)
				}
				prevCfg := r.candidateEndingIsFromConfig
				prevPkg := r.resolvedPackageDirectory
				r.candidateEndingIsFromConfig = false
				r.resolvedPackageDirectory = false
				if !typesScopeOnly {
					res = r.loadModuleFromSpecificNodeModulesDirectory(ext, r.name, entry.folder)
				}
				if res.shouldContinueSearching() && ext&extensionsDeclaration != 0 && entry.hasAtTypes {
					res = r.loadModuleFromSpecificNodeModulesDirectory(extensionsDeclaration, r.mangleScopedPackageName(r.name), entry.atTypes)
				}
				resCfg := r.candidateEndingIsFromConfig
				resPkg := r.resolvedPackageDirectory
				r.candidateEndingIsFromConfig = prevCfg || resCfg
				r.resolvedPackageDirectory = prevPkg || resPkg
				if len(r.diagnostics) == 0 && r.unclaimedCandidate == "" {
					r.resolver.nmLookupCache[key] = nmLookupResult{
						res:                         res,
						candidateEndingIsFromConfig: resCfg,
						resolvedPackageDirectory:    resPkg,
					}
				}
			} else {
				if !typesScopeOnly {
					res = r.loadModuleFromSpecificNodeModulesDirectory(ext, r.name, entry.folder)
				}
				if res.shouldContinueSearching() && ext&extensionsDeclaration != 0 && entry.hasAtTypes {
					res = r.loadModuleFromSpecificNodeModulesDirectory(extensionsDeclaration, r.mangleScopedPackageName(r.name), entry.atTypes)
				}
			}
			if !res.shouldContinueSearching() {
				return res
			}
			dir = entry.parent
		}
		return continueSearching()
	}
	result, _ := r.containingDirectory.ForEachAncestorDirectory(
		func(directory tspath.RootedDirectoryPath) (result *resolved, stop bool) {
			// !!! stop at global cache
			if directory.AsPath().BaseName() != "node_modules" {
				result := r.loadModuleFromImmediateNodeModulesDirectory(ext, directory, typesScopeOnly)
				return result, !result.shouldContinueSearching()
			}
			return continueSearching(), false
		},
	)
	return result
}""")

    # Wave 45B: Bare inferFromTypes fast-exit wrapper + isConstantReference memo.
    files["checker/inference.go"].sub("""func (c *Checker) inferFromTypes(n *InferenceState, source *Type, target *Type) {
	c.inferSteps++
	if target.flags&TypeFlagsStructuredOrInstantiable == 0 ||
		target.objectFlags&(ObjectFlagsCouldContainTypeVariablesComputed|ObjectFlagsCouldContainTypeVariables) == ObjectFlagsCouldContainTypeVariablesComputed ||
		!c.couldContainTypeVariablesWorker(target) ||
		(target.flags&TypeFlagsSubstitution != 0 && target.AsSubstitutionType().constraint.flags&TypeFlagsUnknown != 0) ||
		c.leadsNowhere(n, target) {
		return
	}""", """func (c *Checker) inferFromTypes(n *InferenceState, source *Type, target *Type) {
	c.inferSteps++
	if target.flags&TypeFlagsStructuredOrInstantiable == 0 ||
		target.objectFlags&(ObjectFlagsCouldContainTypeVariablesComputed|ObjectFlagsCouldContainTypeVariables) == ObjectFlagsCouldContainTypeVariablesComputed {
		return
	}
	if v := target.variables; v&variablesSeen != 0 && v&(n.wanted|variablesAlias) == 0 && target.flags&TypeFlagsSubstitution == 0 {
		n.reached |= v & variableBits
		return
	}
	c.inferFromTypesBody(n, source, target)
}

func (c *Checker) inferFromTypesBody(n *InferenceState, source *Type, target *Type) {
	if !c.couldContainTypeVariablesWorker(target) ||
		(target.flags&TypeFlagsSubstitution != 0 && target.AsSubstitutionType().constraint.flags&TypeFlagsUnknown != 0) ||
		c.leadsNowhere(n, target) {
		return
	}""")
    files["checker/flow.go"].sub("""	case ast.KindIdentifier:
		if !ast.IsThisInTypeQuery(node) {
			symbol := c.getResolvedSymbol(node)
			return c.isConstantVariable(symbol) || c.isParameterOrMutableLocalVariable(symbol) && !c.isSymbolAssigned(symbol) || symbol.ValueDeclaration() != nil && ast.IsFunctionExpression(symbol.ValueDeclaration())
		}""", """	case ast.KindIdentifier:
		if !ast.IsThisInTypeQuery(node) {
			symbol := c.getResolvedSymbol(node)
			memo := &c.memos.constRefs[words.Of(symbol)*0x9e3779b1>>(32-constRefMemoBits)]
			if memo.symbol == symbol {
				return memo.constant
			}
			res := c.isConstantVariable(symbol) || c.isParameterOrMutableLocalVariable(symbol) && !c.isSymbolAssigned(symbol) || symbol.ValueDeclaration() != nil && ast.IsFunctionExpression(symbol.ValueDeclaration())
			*memo = constRefMemo{symbol: symbol, constant: res}
			return res
		}""")
    # Fix pre-existing common-checker race in isConstructorDeclaredThisProperty:
    # publish thisExpandoLocations before thisExpandoKinds so concurrent workers never see a missing location.
    files["checker/checker.go"].sub("""	if kind, ok := c.thisExpandoKinds[symbol]; ok {
		location, ok2 := c.thisExpandoLocations[symbol]
		if !ok2 {
			panic("location should be cached whenever this expando symbol is cached")
		}
		return kind, location
	}""", """	if kind, ok := c.thisExpandoKinds[symbol]; ok {
		if location, ok2 := c.thisExpandoLocations[symbol]; ok2 {
			return kind, location
		}
	}""")
    files["checker/checker.go"].sub("""	c.thisExpandoKinds[symbol] = kind
	c.thisExpandoLocations[symbol] = location""", """	c.thisExpandoLocations[symbol] = location
	c.thisExpandoKinds[symbol] = kind""")

    # Wave 47A: Bare-leaf fast paths for StructuredType.getPropertyAt and Checker.getPropertyOfApparentTypeHashed.
    files["checker/types.go"].sub("""func (t *StructuredType) getPropertyAt(index int) *ast.Symbol {
	lazy := t.getLazyState()""", """func (t *StructuredType) getPropertyAt(index int) *ast.Symbol {
	if index < len(t.properties) {
		if member := t.properties[index]; member != nil {
			return member
		}
	}
	return t.getPropertyAtSlow(index)
}

func (t *StructuredType) getPropertyAtSlow(index int) *ast.Symbol {
	lazy := t.getLazyState()""")
    files["checker/checker.go"].sub("""func (c *Checker) getPropertyOfApparentTypeHashed(t *Type, name string, nameHash uint32, flags uint32) *ast.Symbol {
	skipObjectFunctionPropertyAugment := flags&1 != 0
	includeTypeOnlyMembers := flags&2 != 0
	switch {""", """func (c *Checker) getPropertyOfApparentTypeHashed(t *Type, name string, nameHash uint32, flags uint32) *ast.Symbol {
	if t.flags&TypeFlagsObject != 0 && t.objectFlags&ObjectFlagsMembersResolved != 0 {
		resolved := t.AsStructuredType()
		if symbol := resolved.getMemberHashed(name, nameHash); symbol != nil {
			if (flags&2 != 0 || t.symbol == nil || t.symbol.Flags()&ast.SymbolFlagsValueModule == 0) && symbol.Flags()&ast.SymbolFlagsValue != 0 {
				return symbol
			}
			return c.getPropertyOfApparentTypeHashedSlow(t, name, nameHash, flags)
		}
		if flags&1 != 0 {
			return nil
		}
		if t != c.anyFunctionType && len(resolved.CallSignatures()) == 0 && len(resolved.ConstructSignatures()) == 0 && c.globalObjectFilter != 0 && !c.globalObjectFilter.MayHaveHash(nameHash) {
			return nil
		}
	}
	return c.getPropertyOfApparentTypeHashedSlow(t, name, nameHash, flags)
}

func (c *Checker) getPropertyOfApparentTypeHashedSlow(t *Type, name string, nameHash uint32, flags uint32) *ast.Symbol {
	skipObjectFunctionPropertyAugment := flags&1 != 0
	includeTypeOnlyMembers := flags&2 != 0
	switch {""")

    # Wave 47B: Split Parser.createIdentifierWithDiagnostic fast path from 45-line error tail.
    files["parser/parser.go"].sub("""func (p *Parser) createIdentifierWithDiagnostic(isIdentifier bool, diagnosticMessage *diagnostics.Message, privateIdentifierDiagnosticMessage *diagnostics.Message) *ast.Node {
	if isIdentifier {
		var pos int
		if p.scanner.HasPrecedingJSDocLeadingAsterisks() {
			pos = p.scanner.TokenStart()
		} else {
			pos = p.nodePos()
		}
		text := p.scanner.TokenValue()
		p.nextTokenWithoutCheck()
		return p.finishNode(p.newIdentifier(text), pos)
	}
	if p.token == ast.KindPrivateIdentifier {""", """func (p *Parser) createIdentifierWithDiagnostic(isIdentifier bool, diagnosticMessage *diagnostics.Message, privateIdentifierDiagnosticMessage *diagnostics.Message) *ast.Node {
	if isIdentifier {
		var pos int
		if p.scanner.HasPrecedingJSDocLeadingAsterisks() {
			pos = p.scanner.TokenStart()
		} else {
			pos = p.nodePos()
		}
		text := p.scanner.TokenValue()
		p.nextTokenWithoutCheck()
		return p.finishNodeNoAdopt(p.newIdentifier(text), pos)
	}
	return p.createIdentifierWithDiagnosticSlow(diagnosticMessage, privateIdentifierDiagnosticMessage)
}

func (p *Parser) createIdentifierWithDiagnosticSlow(diagnosticMessage *diagnostics.Message, privateIdentifierDiagnosticMessage *diagnostics.Message) *ast.Node {
	if p.token == ast.KindPrivateIdentifier {""")

    # Wave 48: Remove defer closure in mapTypeEx, bare-leaf pushTypeResolution, and deferred-node work-stealing.
    files["collections/ordered_set.go"].text += """
func (s *OrderedSet[T]) Slice() []T {
	return s.m.keys
}
"""
    files["checker/checker.go"].sub("""	var set *temporaryTypeSet
	defer func() {
		if set != nil {
			c.releaseTemporaryTypeSet(set)
		}
	}()
	var mappedTypes []*Type
	var changed bool
	for i, s := range types {
		var mapped *Type
		if s.flags&TypeFlagsUnion != 0 {
			mapped = c.mapTypeEx(s, f, noReductions)
		} else {
			mapped = f(s)
		}
		if mapped != s && !changed {
			changed = true
			set = c.getTemporaryTypeSet()
			mappedTypes = set.values[:0]
			mappedTypes = append(mappedTypes, types[:i]...)
		}
		if changed && mapped != nil {
			mappedTypes = append(mappedTypes, mapped)
		}
	}
	if changed {
		set.values = mappedTypes
		if len(mappedTypes) == 0 {
			return nil
		}
		return c.getUnionTypeEx(mappedTypes, core.IfElse(noReductions, UnionReductionNone, UnionReductionLiteral), nil /*alias*/, nil /*origin*/)
	}""", """	var set *temporaryTypeSet
	var mappedTypes []*Type
	var changed bool
	for i, s := range types {
		var mapped *Type
		if s.flags&TypeFlagsUnion != 0 {
			mapped = c.mapTypeEx(s, f, noReductions)
		} else {
			mapped = f(s)
		}
		if mapped != s && !changed {
			changed = true
			set = c.getTemporaryTypeSet()
			mappedTypes = set.values[:0]
			mappedTypes = append(mappedTypes, types[:i]...)
		}
		if changed && mapped != nil {
			mappedTypes = append(mappedTypes, mapped)
		}
	}
	if changed {
		set.values = mappedTypes
		var res *Type
		if len(mappedTypes) != 0 {
			res = c.getUnionTypeEx(mappedTypes, core.IfElse(noReductions, UnionReductionNone, UnionReductionLiteral), nil /*alias*/, nil /*origin*/)
		}
		c.releaseTemporaryTypeSet(set)
		return res
	}""")
    files["checker/checker.go"].sub("""func (c *Checker) pushTypeResolution(target TypeSystemEntity, propertyName TypeSystemPropertyName) bool {
	resolutionCycleStartIndex := c.findResolutionCycleStartIndex(target, propertyName)""", """func (c *Checker) pushTypeResolution(target TypeSystemEntity, propertyName TypeSystemPropertyName) bool {
	if c.resolutionStart == 0 && len(c.typeResolutions) == 0 {
		c.typeResolutions = append(c.typeResolutions, TypeResolution{target: target, propertyName: propertyName, result: true})
		return true
	}
	return c.pushTypeResolutionSlow(target, propertyName)
}

func (c *Checker) pushTypeResolutionSlow(target TypeSystemEntity, propertyName TypeSystemPropertyName) bool {
	resolutionCycleStartIndex := c.findResolutionCycleStartIndex(target, propertyName)""")
    files["checker/checker.go"].sub("""func (c *Checker) checkDeferredNodes(context *ast.SourceFile) {
	links := c.sourceFileLinks.Get(context)
	for node := range links.deferredNodes.Values() {
		if c.isCanceled() {
			break
		}
		c.checkDeferredNode(node)
	}
	links.deferredNodes = collections.OrderedSet[*ast.Node]{}
}""", """func (c *Checker) checkDeferredNodes(context *ast.SourceFile) {
	links := c.sourceFileLinks.Get(context)
	for i := 0; ; i++ {
		nodes := links.deferredNodes.Slice()
		if i >= len(nodes) || c.isCanceled() {
			break
		}
		c.checkDeferredNode(nodes[i])
	}
	links.deferredNodes = collections.OrderedSet[*ast.Node]{}
}""")

    # Wave 49:
    # 1. NodeFactory.newNode: eliminate 24B f.hooks value copy & shadow-stack frame on every AST allocation.
    files["ast/ast.go"].sub("""func (f *NodeFactory) newNode(kind Kind, n *Node) *Node {
	f.nodeCount++
	return newNode(kind, n, f.hooks)
}""", """func (f *NodeFactory) newNode(kind Kind, n *Node) *Node {
	f.nodeCount++
	n.Loc = core.UndefinedTextRange()
	n.Kind = kind //nolint:customlint
	if f.hooks.OnCreate != nil {
		return f.onCreateSlow(n)
	}
	return n
}

func (f *NodeFactory) onCreateSlow(n *Node) *Node {
	f.hooks.OnCreate(n)
	return n
}""")

    # 2. Fast-reject private identifier checks using an inline CheckFlags bit set whenever symbol.name starts with 0xFE.
    files["ast/checkflags.go"].sub(
        "	CheckFlagsNoModifiers            CheckFlags = 1 << 27 // Binder confirmed no declarations have modifiers, private names, or call expressions\n",
        "	CheckFlagsNoModifiers            CheckFlags = 1 << 27 // Binder confirmed no declarations have modifiers, private names, or call expressions\n"
        "	CheckFlagsHasInternalPrefix      CheckFlags = 1 << 28 // Symbol name starts with InternalSymbolNamePrefix (0xFE)\n",
    )
    files["ast/symbol.go"].sub(
        "func (s *Symbol) SetCheckFlags(value CheckFlags)  { s.checkFlags = value }",
        "func (s *Symbol) SetCheckFlags(value CheckFlags)  { s.checkFlags = value | (s.checkFlags & CheckFlagsHasInternalPrefix) }",
    )
    files["ast/symbol.go"].sub(
        "func (s *Symbol) SetName(value string)            { s.name, s.hash = value, 0 }",
        """func (s *Symbol) SetName(value string) {
	s.name, s.hash = value, 0
	if len(value) != 0 && value[0] == 0xFE {
		s.checkFlags |= CheckFlagsHasInternalPrefix
	} else {
		s.checkFlags &^= CheckFlagsHasInternalPrefix
	}
}""",
    )
    files["ast/symbol.go"].sub(
        "\ts.name, s.hash = other.name, other.hash\n",
        "\ts.name, s.hash = other.name, other.hash\n\ts.checkFlags = (s.checkFlags &^ CheckFlagsHasInternalPrefix) | (other.checkFlags & CheckFlagsHasInternalPrefix)\n",
    )
    files["ast/symbol.go"].sub(
        "\tproxy.name = key\n",
        "\tproxy.name = key\n\tif len(key) != 0 && key[0] == 0xFE {\n\t\tproxy.checkFlags |= CheckFlagsHasInternalPrefix\n\t}\n",
    )
    files["checker/utilities.go"].sub("""func isStaticPrivateIdentifierProperty(s *ast.Symbol) bool {
	return s.ValueDeclaration() != nil && ast.IsPrivateIdentifierClassElementDeclaration(s.ValueDeclaration()) && ast.IsStatic(s.ValueDeclaration())
}""", """func isStaticPrivateIdentifierProperty(s *ast.Symbol) bool {
	if s.CheckFlags()&ast.CheckFlagsHasInternalPrefix == 0 {
		return false
	}
	return isStaticPrivateIdentifierPropertySlow(s)
}

func isStaticPrivateIdentifierPropertySlow(s *ast.Symbol) bool {
	vd := s.ValueDeclaration()
	return vd != nil && ast.IsPrivateIdentifierClassElementDeclaration(vd) && ast.IsStatic(vd)
}""")
    files["ast/symbol.go"].sub("""func SymbolName(symbol *Symbol) string {
	if symbol.ValueDeclaration() != nil && IsPrivateIdentifierClassElementDeclaration(symbol.ValueDeclaration()) {
		return symbol.ValueDeclaration().Name().Text()
	}
	return symbol.Name()
}""", """func SymbolName(symbol *Symbol) string {
	if symbol.checkFlags&CheckFlagsHasInternalPrefix != 0 {
		if vd := symbol.ValueDeclaration(); vd != nil && IsPrivateIdentifierClassElementDeclaration(vd) {
			return vd.Name().Text()
		}
	}
	return symbol.name
}""")

    # 3. Split cold error varargs out of Checker.instantiateTypeNow (removes shadow-stack prologue on every call).
    files["checker/checker.go"].sub("""	if c.instantiationDepth == 100 || c.instantiationCount >= 5_000_000 {
		// We have reached 100 recursive type instantiations, or 5M type instantiations caused by the same statement
		// or expression. There is a very high likelihood we're dealing with a combination of infinite generic types
		// that perpetually generate new type identities, so we stop the recursion here by yielding the error type.
		circularTypeNames := c.getCircularTypeNames()
		switch {
		case len(circularTypeNames) == 1:
			c.error(c.currentNode, diagnostics.Instantiations_of_type_0_appear_infinitely_circular, circularTypeNames[0])
		case len(circularTypeNames) > 1:
			c.error(c.currentNode, diagnostics.Instantiations_of_the_following_types_appear_infinitely_circular_Colon_0, quotedAndCommaSeparated(circularTypeNames))
		default:
			c.error(c.currentNode, diagnostics.Type_instantiation_is_excessively_deep_and_possibly_infinite)
		}
		return c.errorType
	}""", """	if c.instantiationDepth == 100 || c.instantiationCount >= 5_000_000 {
		return c.instantiateTypeDepthLimitSlow()
	}""")
    files["checker/checker.go"].text += """
func (c *Checker) instantiateTypeDepthLimitSlow() *Type {
	circularTypeNames := c.getCircularTypeNames()
	switch {
	case len(circularTypeNames) == 1:
		c.error(c.currentNode, diagnostics.Instantiations_of_type_0_appear_infinitely_circular, circularTypeNames[0])
	case len(circularTypeNames) > 1:
		c.error(c.currentNode, diagnostics.Instantiations_of_the_following_types_appear_infinitely_circular_Colon_0, quotedAndCommaSeparated(circularTypeNames))
	default:
		c.error(c.currentNode, diagnostics.Type_instantiation_is_excessively_deep_and_possibly_infinite)
	}
	return c.errorType
}
"""

    # 4. Split bare-leaf cache-hit fast path out of Checker.getResolvedBaseConstraint.
    files["checker/checker.go"].sub("""func (c *Checker) getResolvedBaseConstraint(t *Type, stack []baseConstraintFrame) *Type {
	constrained := t.AsConstrainedType()
	if constrained == nil {
		return t
	}
	if constrained.resolvedBaseConstraint != nil {
		return constrained.resolvedBaseConstraint
	}
	if !c.pushTypeResolution(t, TypeSystemPropertyNameResolvedBaseConstraint) {""", """func (c *Checker) getResolvedBaseConstraint(t *Type, stack []baseConstraintFrame) *Type {
	constrained := t.AsConstrainedType()
	if constrained == nil {
		return t
	}
	if constrained.resolvedBaseConstraint != nil {
		return constrained.resolvedBaseConstraint
	}
	return c.getResolvedBaseConstraintSlow(t, constrained, stack)
}

func (c *Checker) getResolvedBaseConstraintSlow(t *Type, constrained *ConstrainedType, stack []baseConstraintFrame) *Type {
	if !c.pushTypeResolution(t, TypeSystemPropertyNameResolvedBaseConstraint) {""")

    # Wave 50:
    # 1. Packed keywordEntry fields (key, w0, w1) for branchless keyword checks in Scanner.scanIdent.
    files["scanner/scanner.go"].sub("""type keywordEntry struct {
	text string
	kind ast.Kind
}""", """type keywordEntry struct {
	text  string
	kind  ast.Kind
	key   uint32
	w1    uint32
	w0    uint64
	extra uint32
}""")
    files["scanner/scanner.go"].sub("""		*entry = keywordEntry{text, kind}""", """		k := uint32(len(text)) | uint32(text[0])<<8 | uint32(text[1])<<16 | uint32(text[len(text)-1])<<24
		var w0 uint64
		var w1 uint32
		if len(text) >= 4 {
			if len(text) <= 8 {
				w0 = uint64(textscan.HalfAt(text, 0))
			} else {
				w0 = textscan.WordAt(text, 0)
			}
			w1 = textscan.HalfAt(text, len(text)-4)
		}
		*entry = keywordEntry{text: text, kind: kind, key: k, w1: w1, w0: w0}""")

    # 2. Split error varargs out of Parser.parseExpectedWithDiagnostic and Parser.parseExpectedToken.
    files["parser/parser.go"].sub("""func (p *Parser) parseExpectedWithDiagnostic(kind ast.Kind, message *diagnostics.Message, shouldAdvance bool) bool {
	if p.token == kind {
		if shouldAdvance {
			p.nextToken()
		}
		return true
	}
	// Report specific message if provided with one.  Otherwise, report generic fallback message.
	if message != nil {
		p.parseErrorAtCurrentToken(message)
	} else {
		p.parseErrorAtCurrentToken(diagnostics.X_0_expected, scanner.TokenToString(kind))
	}
	return false
}""", """func (p *Parser) parseExpectedWithDiagnostic(kind ast.Kind, message *diagnostics.Message, shouldAdvance bool) bool {
	if p.token == kind {
		if shouldAdvance {
			p.nextToken()
		}
		return true
	}
	return p.parseExpectedErrorSlow(kind, message)
}

func (p *Parser) parseExpectedErrorSlow(kind ast.Kind, message *diagnostics.Message) bool {
	if message != nil {
		p.parseErrorAtCurrentToken(message)
	} else {
		p.parseErrorAtCurrentToken(diagnostics.X_0_expected, scanner.TokenToString(kind))
	}
	return false
}""")
    files["parser/parser.go"].sub("""func (p *Parser) parseExpectedToken(kind ast.Kind) *ast.Node {
	token := p.parseOptionalToken(kind)
	if token == nil {
		p.parseErrorAtCurrentToken(diagnostics.X_0_expected, scanner.TokenToString(kind))
		token = p.finishNode(p.factory.NewToken(kind), p.nodePos())
	}
	return token
}""", """func (p *Parser) parseExpectedToken(kind ast.Kind) *ast.Node {
	if p.token == kind {
		return p.parseTokenNode()
	}
	return p.parseExpectedTokenErrorSlow(kind)
}

func (p *Parser) parseExpectedTokenErrorSlow(kind ast.Kind) *ast.Node {
	p.parseErrorAtCurrentToken(diagnostics.X_0_expected, scanner.TokenToString(kind))
	return p.finishNode(p.factory.NewToken(kind), p.nodePos())
}""")

    # 3. Eliminate shadow-stack prologue on every Checker.checkExpressionEx by extracting cold BigIntLiteral case.
    files["checker/checker.go"].sub("""	case ast.KindBigIntLiteral:
		c.checkGrammarBigIntLiteral(node.AsBigIntLiteral())
		return c.getFreshTypeOfLiteralType(c.getBigIntLiteralType(jsnum.NewPseudoBigInt(jsnum.ParsePseudoBigInt(node.Text()), false /*negative*/)))""", """	case ast.KindBigIntLiteral:
		return c.checkBigIntLiteral(node)""")
    files["checker/checker.go"].text += """
func (c *Checker) checkBigIntLiteral(node *ast.Node) *Type {
	c.checkGrammarBigIntLiteral(node.AsBigIntLiteral())
	return c.getFreshTypeOfLiteralType(c.getBigIntLiteralType(jsnum.NewPseudoBigInt(jsnum.ParsePseudoBigInt(node.Text()), false /*negative*/)))
}
"""

    # 4. Direct FIFO work queue + lazy casing map in filesParser (eliminates all closure allocs, mutexes, and 5K map allocs).
    files["compiler/filesparser.go"].sub("""type filesParser struct {
	wg             core.WorkGroup
	taskDataByPath collections.SyncMap[tspath.PathKey, *parseTaskData]
	maxDepth       int
	early          earlyFiles
}

var parseTaskDataPool = sync.Pool{
	New: func() any {
		return &parseTaskData{
			tasks: make(map[tspath.RootedFilePath]*parseTask, 1),
		}
	},
}

func getParseTaskData(task *parseTask) *parseTaskData {
	td := parseTaskDataPool.Get().(*parseTaskData)
	td.firstTask = task
	td.tasks[task.normalizedFilePath] = task
	td.lowestDepth = math.MaxInt
	return td
}

func putParseTaskData(td *parseTaskData) {
	td.firstTask = nil
	clear(td.tasks)
	parseTaskDataPool.Put(td)
}

type parseTaskData struct {
	// map of tasks by file casing
	tasks           map[tspath.RootedFilePath]*parseTask
	firstTask       *parseTask
	mu              sync.Mutex
	lowestDepth     int
	startedSubTasks bool""", """type parseWorkItem struct {
	task   *parseTask
	data   *parseTaskData
	depth  int
	loaded bool
}

type filesParser struct {
	wg             core.WorkGroup
	queue          []parseWorkItem
	taskDataByPath collections.SyncMap[tspath.PathKey, *parseTaskData]
	maxDepth       int
	early          earlyFiles
}

var parseTaskDataPool = sync.Pool{
	New: func() any {
		return &parseTaskData{}
	},
}

func getParseTaskData(task *parseTask) *parseTaskData {
	td := parseTaskDataPool.Get().(*parseTaskData)
	td.firstTask = task
	td.lowestDepth = math.MaxInt
	td.queuedDepth = math.MaxInt
	return td
}

func putParseTaskData(td *parseTaskData) {
	td.firstTask = nil
	if td.tasks != nil {
		clear(td.tasks)
	}
	parseTaskDataPool.Put(td)
}

type parseTaskData struct {
	// map of tasks by file casing (allocated lazily only when multiple casings appear)
	tasks           map[tspath.RootedFilePath]*parseTask
	firstTask       *parseTask
	lowestDepth     int
	queuedDepth     int
	startedSubTasks bool""")
    files["compiler/filesparser.go"].sub("""func (w *filesParser) parse(ctx context.Context, loader *fileLoader, tasks []*parseTask) {
	w.start(ctx, loader, tasks, 0)
	w.wg.RunAndWait()
}

func (w *filesParser) start(ctx context.Context, loader *fileLoader, tasks []*parseTask, depth int) {
	for i, task := range tasks {
		if ctx.Err() != nil {
			return
		}
		if task.path == "" {
			panic("parse task must have a path key: " + task.normalizedFilePath.AsString())
		}
		data, loaded := w.taskDataByPath.Load(task.path)
		if !loaded {
			candidate := getParseTaskData(task)
			if data, loaded = w.taskDataByPath.LoadOrStore(task.path, candidate); loaded {
				putParseTaskData(candidate)
			}
		}
		task.data = data
		if !loaded {
			w.early.met(task.path)
			activeParsers.ahead(ctx, loader, task)
		} else if len(data.tasks) == 1 && data.firstTask != nil && data.firstTask.loaded &&
			data.firstTask.normalizedFilePath == task.normalizedFilePath &&
			(data.packageId.Name != "" || task.packageId == nil) {
			currentDepth := core.IfElse(task.increaseDepth, depth+1, depth)
			if currentDepth >= data.lowestDepth && (!task.elideOnDepth || currentDepth <= w.maxDepth) {
				tasks[i].loadedTask = data.firstTask
				continue
			}
		}

		w.wg.Queue(func() {
			data.mu.Lock()
			defer data.mu.Unlock()
			if ctx.Err() != nil {
				return
			}

			startSubtasks := false
			if loaded {
				if existingTask, ok := data.tasks[task.normalizedFilePath]; ok {
					tasks[i].loadedTask = existingTask
				} else {
					data.tasks[task.normalizedFilePath] = task
					w.early.unusual = true
					// This is new task for file name - so load subtasks if there was loading for any other casing
					startSubtasks = data.startedSubTasks
				}
			}

			// Propagate packageId to data if we have one and data doesn't yet
			if data.packageId.Name == "" && task.packageId != nil {
				data.packageId = *task.packageId
				w.early.inPackage(data)
			}

			currentDepth := core.IfElse(task.increaseDepth, depth+1, depth)
			lowered := currentDepth < data.lowestDepth
			if lowered {
				// If we're seeing this task at a lower depth than before,
				// reprocess its subtasks to ensure they are loaded.
				data.lowestDepth = currentDepth
				startSubtasks = true
				data.startedSubTasks = true
			}

			if task.elideOnDepth && currentDepth > w.maxDepth {
				return
			}

			for _, taskByFileName := range data.tasks {
				if ctx.Err() != nil {
					return
				}
				loadSubTasks := startSubtasks
				if !taskByFileName.loaded {
					taskByFileName.load(ctx, loader)
					if taskByFileName.redirectedParseTask != nil {
						// Always load redirected task
						loadSubTasks = true
						data.startedSubTasks = true
					}
				}
				if loadSubTasks && (lowered || !taskByFileName.startedSubTasks) {
					taskByFileName.startedSubTasks = true
					w.start(ctx, loader, taskByFileName.subTasks, data.lowestDepth)
				}
			}
		})
	}
	activeParsers.send()
}""", """func (w *filesParser) parse(ctx context.Context, loader *fileLoader, tasks []*parseTask) {
	w.start(ctx, loader, tasks, 0)
	for head := 0; head < len(w.queue); head++ {
		if ctx.Err() != nil {
			return
		}
		item := w.queue[head]
		w.queue[head] = parseWorkItem{}
		task := item.task
		data := item.data
		if data.tasks != nil || (item.loaded && (data.firstTask == nil || data.firstTask.normalizedFilePath != task.normalizedFilePath)) {
			w.parseMultiCasingSlow(ctx, loader, item)
			continue
		}
		if item.loaded {
			task.loadedTask = data.firstTask
		}
		if data.packageId.Name == "" && task.packageId != nil {
			data.packageId = *task.packageId
			w.early.inPackage(data)
		}
		currentDepth := core.IfElse(task.increaseDepth, item.depth+1, item.depth)
		lowered := currentDepth < data.lowestDepth
		startSubtasks := lowered
		if lowered {
			data.lowestDepth = currentDepth
			data.startedSubTasks = true
		}
		if task.elideOnDepth && currentDepth > w.maxDepth {
			continue
		}
		taskByFileName := data.firstTask
		if taskByFileName != nil {
			loadSubTasks := startSubtasks
			if !taskByFileName.loaded {
				taskByFileName.load(ctx, loader)
				if taskByFileName.redirectedParseTask != nil {
					loadSubTasks = true
					data.startedSubTasks = true
				}
			}
			if loadSubTasks && (lowered || !taskByFileName.startedSubTasks) {
				taskByFileName.startedSubTasks = true
				w.start(ctx, loader, taskByFileName.subTasks, data.lowestDepth)
			}
		}
	}
	w.queue = nil
}

func (w *filesParser) parseMultiCasingSlow(ctx context.Context, loader *fileLoader, item parseWorkItem) {
	task := item.task
	data := item.data
	startSubtasks := false
	if item.loaded {
		if data.tasks == nil {
			data.tasks = make(map[tspath.RootedFilePath]*parseTask, 2)
			if data.firstTask != nil {
				data.tasks[data.firstTask.normalizedFilePath] = data.firstTask
			}
			data.tasks[task.normalizedFilePath] = task
			w.early.unusual = true
			startSubtasks = data.startedSubTasks
		} else if existingTask, ok := data.tasks[task.normalizedFilePath]; ok {
			task.loadedTask = existingTask
		} else {
			data.tasks[task.normalizedFilePath] = task
			w.early.unusual = true
			startSubtasks = data.startedSubTasks
		}
	}
	if data.packageId.Name == "" && task.packageId != nil {
		data.packageId = *task.packageId
		w.early.inPackage(data)
	}
	currentDepth := core.IfElse(task.increaseDepth, item.depth+1, item.depth)
	lowered := currentDepth < data.lowestDepth
	if lowered {
		data.lowestDepth = currentDepth
		startSubtasks = true
		data.startedSubTasks = true
	}
	if task.elideOnDepth && currentDepth > w.maxDepth {
		return
	}
	for _, taskByFileName := range data.tasks {
		if ctx.Err() != nil {
			return
		}
		loadSubTasks := startSubtasks
		if !taskByFileName.loaded {
			taskByFileName.load(ctx, loader)
			if taskByFileName.redirectedParseTask != nil {
				loadSubTasks = true
				data.startedSubTasks = true
			}
		}
		if loadSubTasks && (lowered || !taskByFileName.startedSubTasks) {
			taskByFileName.startedSubTasks = true
			w.start(ctx, loader, taskByFileName.subTasks, data.lowestDepth)
		}
	}
}

func (w *filesParser) start(ctx context.Context, loader *fileLoader, tasks []*parseTask, depth int) {
	for i, task := range tasks {
		if ctx.Err() != nil {
			return
		}
		if task.path == "" {
			panic("parse task must have a path key: " + task.normalizedFilePath.AsString())
		}
		data, loaded := w.taskDataByPath.Load(task.path)
		if !loaded {
			candidate := getParseTaskData(task)
			if data, loaded = w.taskDataByPath.LoadOrStore(task.path, candidate); loaded {
				putParseTaskData(candidate)
			}
		}
		task.data = data
		currentDepth := core.IfElse(task.increaseDepth, depth+1, depth)
		if !loaded {
			w.early.met(task.path)
			activeParsers.ahead(ctx, loader, task)
			if !(task.elideOnDepth && currentDepth > w.maxDepth) {
				data.queuedDepth = currentDepth
			}
		} else if data.tasks == nil && data.firstTask != nil &&
			data.firstTask.normalizedFilePath == task.normalizedFilePath &&
			(data.packageId.Name != "" || task.packageId == nil) &&
			currentDepth >= data.queuedDepth && (!task.elideOnDepth || currentDepth <= w.maxDepth) {
			tasks[i].loadedTask = data.firstTask
			continue
		} else if data.tasks == nil && data.firstTask != nil &&
			data.firstTask.normalizedFilePath == task.normalizedFilePath &&
			!(task.elideOnDepth && currentDepth > w.maxDepth) && currentDepth < data.queuedDepth {
			data.queuedDepth = currentDepth
		}
		w.queue = append(w.queue, parseWorkItem{task: task, data: data, depth: depth, loaded: loaded})
	}
	activeParsers.send()
}""")

    # 5. Per-directory 2-level module resolution cache in DefaultResolver + fast Extension check in fileLoader.
    files["module/resolver.go"].sub("""	lastFile           tspath.RootedFilePath
	lastFileDir        tspath.RootedDirectoryPath
	nearestNodeModules map[tspath.RootedDirectoryPath]*nmDirEntry
	nmLookupCache      map[nmLookupKey]nmLookupResult
}""", """	lastFile           tspath.RootedFilePath
	lastFileDir        tspath.RootedDirectoryPath
	lastResDir         tspath.RootedDirectoryPath
	lastResMap         map[dirModuleKey]*ResolvedModule
	dirResCache        map[tspath.RootedDirectoryPath]map[dirModuleKey]*ResolvedModule
	nearestNodeModules map[tspath.RootedDirectoryPath]*nmDirEntry
	nmLookupCache      map[nmLookupKey]nmLookupResult
}

type dirModuleKey struct {
	moduleName     string
	resolutionMode core.ResolutionMode
}""")
    files["module/resolver.go"].sub("""	traceBuilder := r.newTraceBuilder()

	cacheKey := moduleResolutionCacheKey{
		containingDirectory: containingDirectory,
		moduleName:          moduleName,
		resolutionMode:      resolutionMode,
		redirectConfigName:  getRedirectConfigName(redirectedReference),
	}

	if traceBuilder == nil {
		if cached, ok := r.moduleResolutionCache.Get(cacheKey); ok {
			return cached, nil
		}
	}""", """	traceBuilder := r.newTraceBuilder()
	useDirCache := traceBuilder == nil && redirectedReference == nil && !host.IsCommon()
	var dKey dirModuleKey
	var dMap map[dirModuleKey]*ResolvedModule
	if useDirCache {
		dKey = dirModuleKey{moduleName: moduleName, resolutionMode: resolutionMode}
		if r.lastResMap != nil && r.lastResDir == containingDirectory {
			dMap = r.lastResMap
		} else if r.dirResCache != nil {
			dMap = r.dirResCache[containingDirectory]
			if dMap != nil {
				r.lastResDir = containingDirectory
				r.lastResMap = dMap
			}
		}
		if dMap != nil {
			if cached, ok := dMap[dKey]; ok {
				return cached, nil
			}
		}
	}

	cacheKey := moduleResolutionCacheKey{
		containingDirectory: containingDirectory,
		moduleName:          moduleName,
		resolutionMode:      resolutionMode,
		redirectConfigName:  getRedirectConfigName(redirectedReference),
	}

	if traceBuilder == nil {
		if cached, ok := r.moduleResolutionCache.Get(cacheKey); ok {
			if useDirCache {
				if dMap == nil {
					if r.dirResCache == nil {
						r.dirResCache = make(map[tspath.RootedDirectoryPath]map[dirModuleKey]*ResolvedModule, 128)
					}
					dMap = make(map[dirModuleKey]*ResolvedModule, 8)
					r.dirResCache[containingDirectory] = dMap
					r.lastResDir = containingDirectory
					r.lastResMap = dMap
				}
				dMap[dKey] = cached
			}
			return cached, nil
		}
	}""")
    files["module/resolver.go"].sub("""	finalResult := r.tryResolveFromTypingsLocation(moduleName, containingDirectory, result, traceBuilder)
	r.moduleResolutionCache.Set(cacheKey, finalResult)""", """	finalResult := r.tryResolveFromTypingsLocation(moduleName, containingDirectory, result, traceBuilder)
	r.moduleResolutionCache.Set(cacheKey, finalResult)
	if useDirCache {
		if dMap == nil {
			if r.dirResCache == nil {
				r.dirResCache = make(map[tspath.RootedDirectoryPath]map[dirModuleKey]*ResolvedModule, 128)
			}
			dMap = make(map[dirModuleKey]*ResolvedModule, 8)
			r.dirResCache[containingDirectory] = dMap
			r.lastResDir = containingDirectory
			r.lastResMap = dMap
		}
		dMap[dKey] = finalResult
	}""")
    files["compiler/fileloader.go"].sub(
        "			isJsFile := !resolvedModule.ResolvedUsingExtraExtensions && !resolvedFileName.ExtensionIsOneOf(tspath.SupportedTSExtensionsWithJsonFlat) && p.projectReferences.getRedirectParsedCommandLineForResolution(ast.NewHasFileName(resolvedFileName, resolvedModule.ResolvedPath)) == nil",
        "			ext := resolvedModule.Extension\n"
        "			isTSOrJson := ext == tspath.ExtensionDts || ext == tspath.ExtensionTs || ext == tspath.ExtensionTsx || ext == tspath.ExtensionMts || ext == tspath.ExtensionDmts || ext == tspath.ExtensionCts || ext == tspath.ExtensionDcts || ext == tspath.ExtensionJson\n"
        "			isJsFile := !resolvedModule.ResolvedUsingExtraExtensions && !isTSOrJson && !resolvedFileName.ExtensionIsOneOf(tspath.SupportedTSExtensionsWithJsonFlat) && p.projectReferences.getRedirectParsedCommandLineForResolution(ast.NewHasFileName(resolvedFileName, resolvedModule.ResolvedPath)) == nil",
    )

    # Wave 51:
    # Scan c.typeResolutions in L1 before ever touching LinkStores in typeResolutionHasProperty (99.9% non-cycle fast path).
    files["checker/checker.go"].sub("""func (c *Checker) pushTypeResolutionSlow(target TypeSystemEntity, propertyName TypeSystemPropertyName) bool {
	resolutionCycleStartIndex := c.findResolutionCycleStartIndex(target, propertyName)
	if resolutionCycleStartIndex >= 0 {
		// A cycle was found
		for i := resolutionCycleStartIndex; i < len(c.typeResolutions); i++ {
			c.typeResolutions[i].result = false
		}
		c.circularities++
		return false
	}
	for i := range min(c.resolutionStart, len(c.typeResolutions)) {
		if c.typeResolutions[i].target == target && c.typeResolutions[i].propertyName == propertyName {
			c.hiddenCircles++
		}
	}
	c.typeResolutions = append(c.typeResolutions, TypeResolution{target: target, propertyName: propertyName, result: true})
	return true
}""", """func (c *Checker) pushTypeResolutionSlow(target TypeSystemEntity, propertyName TypeSystemPropertyName) bool {
	found := -1
	for i := len(c.typeResolutions) - 1; i >= c.resolutionStart; i-- {
		r := &c.typeResolutions[i]
		if r.target == target && r.propertyName == propertyName {
			found = i
			break
		}
	}
	if found >= 0 && c.findResolutionCycleCheckSlow(found) {
		for i := found; i < len(c.typeResolutions); i++ {
			c.typeResolutions[i].result = false
		}
		c.circularities++
		return false
	}
	if c.resolutionStart > 0 {
		for i := range min(c.resolutionStart, len(c.typeResolutions)) {
			if c.typeResolutions[i].target == target && c.typeResolutions[i].propertyName == propertyName {
				c.hiddenCircles++
			}
		}
	}
	c.typeResolutions = append(c.typeResolutions, TypeResolution{target: target, propertyName: propertyName, result: true})
	return true
}

func (c *Checker) findResolutionCycleCheckSlow(found int) bool {
	for i := len(c.typeResolutions) - 1; i >= found; i-- {
		if c.typeResolutionHasProperty(&c.typeResolutions[i]) {
			return false
		}
	}
	return true
}""")

    # Wave 52:
    # 1) Avoid c.answers DRAM misses for primitive/never in getPromisedTypeOfPromiseEx.
    files["checker/checker.go"].sub("""	if t.objectFlags&ObjectFlagsReference != 0 && c.isReferenceToType(t, c.getGlobalPromiseType()) {
		return c.getTypeArguments(t)[0]
	}
	key := CachedTypeKey{kind: CachedTypeKindPromisedTypeOfPromise, typeId: t.id}""", """	if t.objectFlags&ObjectFlagsReference != 0 && c.isReferenceToType(t, c.getGlobalPromiseType()) {
		return c.getTypeArguments(t)[0]
	}
	if t.flags&(TypeFlagsPrimitive|TypeFlagsNever) != 0 {
		return nil
	}
	key := CachedTypeKey{kind: CachedTypeKindPromisedTypeOfPromise, typeId: t.id}""")
    # 2) Store hottest CachedTypeKind fields directly on Type, IndexedAccessType, and ConditionalType via words.Publish.
    files["checker/types.go"].sub("""	done        uint32 // 2 if the members are resolved: see publishMembers
}""", """	done                     uint32 // 2 if the members are resolved: see publishMembers
	permissiveInstantiation  *Type
	restrictiveInstantiation *Type
}""")
    files["checker/types.go"].sub("""	accessFlags        AccessFlags // Only includes AccessFlags.Persistent
	resolvedConstraint *Type
}""", """	accessFlags        AccessFlags // Only includes AccessFlags.Persistent
	resolvedConstraint *Type
	simplifiedReading  *Type
	simplifiedWriting  *Type
}""")
    files["checker/types.go"].sub("""	mapper                           *TypeMapper
	combinedMapper                   *TypeMapper
}""", """	mapper                           *TypeMapper
	combinedMapper                   *TypeMapper
	simplifiedReading                *Type
	simplifiedWriting                *Type
}""")
    files["checker/checker.go"].sub("	awaitedTypeStack                            []*Type\n",
                                    "	awaitedTypeStack                            []*Type\n\tsimplifyingIndexed                          []simplifyingIndexedEntry\n")
    files["checker/checker.go"].text += """
type simplifyingIndexedEntry struct {
	t       *Type
	writing bool
}
"""
    files["checker/checker.go"].sub(
        "		if d.root.isDistributive && c.getCachedType(CachedTypeKey{kind: CachedTypeKindRestrictiveInstantiation, typeId: t.id}) != t {",
        "		if d.root.isDistributive && t.restrictiveInstantiation != t {",
    )
    files["checker/checker.go"].sub("""func (c *Checker) getPermissiveInstantiation(t *Type) *Type {
	if t.flags&(TypeFlagsPrimitive|TypeFlagsAnyOrUnknown|TypeFlagsNever) != 0 {
		return t
	}
	if t.flags&TypeFlagsConditional == 0 && !c.couldContainTypeVariablesWorker(t) && (t.alias == nil || len(t.alias.typeArguments) == 0) {
		return t
	}
	key := CachedTypeKey{kind: CachedTypeKindPermissiveInstantiation, typeId: t.id}
	if cached := c.getCachedType(key); cached != nil {
		return cached
	}
	result := c.instantiateType(t, c.permissiveMapper)
	c.setCachedType(key, result)
	return result
}""", """func (c *Checker) getPermissiveInstantiation(t *Type) *Type {
	if cached := t.permissiveInstantiation; cached != nil {
		return cached
	}
	if t.flags&(TypeFlagsPrimitive|TypeFlagsAnyOrUnknown|TypeFlagsNever) != 0 {
		return t
	}
	if t.flags&TypeFlagsConditional == 0 && !c.couldContainTypeVariablesWorker(t) && (t.alias == nil || len(t.alias.typeArguments) == 0) {
		return t
	}
	result := c.instantiateType(t, c.permissiveMapper)
	return words.Publish(&t.permissiveInstantiation, result)
}""")
    files["checker/checker.go"].sub("""func (c *Checker) getRestrictiveInstantiation(t *Type) *Type {
	if t.flags&(TypeFlagsPrimitive|TypeFlagsAnyOrUnknown|TypeFlagsNever) != 0 {
		return t
	}
	if t.flags&TypeFlagsConditional == 0 && !c.couldContainTypeVariablesWorker(t) && (t.alias == nil || len(t.alias.typeArguments) == 0) {
		return t
	}
	key := CachedTypeKey{kind: CachedTypeKindRestrictiveInstantiation, typeId: t.id}
	if cached := c.getCachedType(key); cached != nil {
		return cached
	}
	result := c.instantiateType(t, c.restrictiveMapper)
	c.setCachedType(key, result)
	// We set the following so we don't attempt to set the restrictive instance of a restrictive instance
	// which is redundant - we'll produce new type identities, but all type params have already been mapped.
	// This also gives us a way to detect restrictive instances upon comparisons and _disable_ the "distributeive constraint"
	// assignability check for them, which is distinctly unsafe, as once you have a restrctive instance, all the type parameters
	// are constrained to `unknown` and produce tons of false positives/negatives!
	c.setCachedType(CachedTypeKey{kind: CachedTypeKindRestrictiveInstantiation, typeId: result.id}, result)
	return result
}""", """func (c *Checker) getRestrictiveInstantiation(t *Type) *Type {
	if cached := t.restrictiveInstantiation; cached != nil {
		return cached
	}
	if t.flags&(TypeFlagsPrimitive|TypeFlagsAnyOrUnknown|TypeFlagsNever) != 0 {
		return t
	}
	if t.flags&TypeFlagsConditional == 0 && !c.couldContainTypeVariablesWorker(t) && (t.alias == nil || len(t.alias.typeArguments) == 0) {
		return t
	}
	result := c.instantiateType(t, c.restrictiveMapper)
	result = words.Publish(&t.restrictiveInstantiation, result)
	if result.restrictiveInstantiation == nil {
		words.Publish(&result.restrictiveInstantiation, result)
	}
	return result
}""")
    files["checker/checker.go"].sub("""func (c *Checker) getSimplifiedIndexedAccessType(t *Type, writing bool) *Type {
	key := CachedTypeKey{kind: core.IfElse(writing, CachedTypeKindIndexedAccessForWriting, CachedTypeKindIndexedAccessForReading), typeId: t.id}
	if cached := c.getCachedType(key); cached != nil {
		return core.IfElse(cached == c.circularConstraintType, t, cached)
	}
	c.setCachedType(key, t)
	result := c.getSimplifiedIndexedAccessTypeWorker(t, writing)
	if result != t {
		// If the simplification is a union type that includes t, remove t from the type.
		result = c.removeType(result, t)
		c.setCachedType(key, result)
	}
	return result
}""", """func (c *Checker) getSimplifiedIndexedAccessType(t *Type, writing bool) *Type {
	ia := t.AsIndexedAccessType()
	if writing {
		if cached := ia.simplifiedWriting; cached != nil {
			return cached
		}
	} else {
		if cached := ia.simplifiedReading; cached != nil {
			return cached
		}
	}
	for i := len(c.simplifyingIndexed) - 1; i >= 0; i-- {
		if c.simplifyingIndexed[i].t == t && c.simplifyingIndexed[i].writing == writing {
			return t
		}
	}
	c.simplifyingIndexed = append(c.simplifyingIndexed, simplifyingIndexedEntry{t: t, writing: writing})
	result := c.getSimplifiedIndexedAccessTypeWorker(t, writing)
	c.simplifyingIndexed = c.simplifyingIndexed[:len(c.simplifyingIndexed)-1]
	if result != t {
		result = c.removeType(result, t)
	}
	if writing {
		return words.Publish(&ia.simplifiedWriting, result)
	}
	return words.Publish(&ia.simplifiedReading, result)
}""")
    files["checker/checker.go"].sub("""func (c *Checker) getSimplifiedConditionalType(t *Type, writing bool) *Type {
	key := CachedTypeKey{kind: core.IfElse(writing, CachedTypeKindSimplifiedConditionalTypeForWriting, CachedTypeKindSimplifiedConditionalTypeForReading), typeId: t.id}
	if cached := c.getCachedType(key); cached != nil {
		return cached
	}
	result := c.getSimplifiedConditionalTypeWorker(t, writing)
	c.setCachedType(key, result)
	return result
}""", """func (c *Checker) getSimplifiedConditionalType(t *Type, writing bool) *Type {
	ct := t.AsConditionalType()
	if writing {
		if cached := ct.simplifiedWriting; cached != nil {
			return cached
		}
		result := c.getSimplifiedConditionalTypeWorker(t, true)
		return words.Publish(&ct.simplifiedWriting, result)
	}
	if cached := ct.simplifiedReading; cached != nil {
		return cached
	}
	result := c.getSimplifiedConditionalTypeWorker(t, false)
	return words.Publish(&ct.simplifiedReading, result)
}""")

    # Wave 55A: compact 16-byte power-of-2 idClearableMap for alias==nil active mapper caches.
    files["checker/clearablemap.go"].text += """
type idClearableMap struct {
	entries    []idClearableMapEntry
	generation uint32
	count      int
	shift      uint8
}

type idClearableMapEntry struct {
	keyGen uint64 // uint64(generation)<<32 | uint64(id)
	value  *Type
	extra  uint32
}

func (m *idClearableMap) get(id TypeId) *Type {
	entries := m.entries
	gen := m.generation
	want := uint64(gen)<<32 | uint64(id)
	mask := len(entries) - 1
	for i := int((uint64(id) * 0x9e3779b97f4a7c15) >> m.shift); ; i = (i + 1) & mask {
		e := &entries[i]
		kg := e.keyGen
		if kg == want {
			return e.value
		}
		if uint32(kg>>32) != gen {
			return nil
		}
	}
}

func (m *idClearableMap) set(id TypeId, value *Type) {
	if (m.count+1)*4 > len(m.entries)*3 {
		m.growAndSet(id, value)
		return
	}
	entries := m.entries
	gen := m.generation
	want := uint64(gen)<<32 | uint64(id)
	mask := len(entries) - 1
	for i := int((uint64(id) * 0x9e3779b97f4a7c15) >> m.shift); ; i = (i + 1) & mask {
		e := &entries[i]
		kg := e.keyGen
		if uint32(kg>>32) != gen {
			e.keyGen = want
			e.value = value
			m.count++
			return
		}
		if kg == want {
			e.value = value
			return
		}
	}
}

func (m *idClearableMap) growAndSet(id TypeId, value *Type) {
	old := m.entries
	oldGen := m.generation
	size := max(len(old)*2, 8)
	m.entries = make([]idClearableMapEntry, size)
	m.shift = uint8(64 - bits.TrailingZeros(uint(size)))
	m.generation = 1
	m.count = 0
	mask := size - 1
	for i := range old {
		kg := old[i].keyGen
		if uint32(kg>>32) == oldGen {
			oid := TypeId(kg)
			owant := uint64(1)<<32 | uint64(oid)
			for j := int((uint64(oid) * 0x9e3779b97f4a7c15) >> m.shift); ; j = (j + 1) & mask {
				if uint32(m.entries[j].keyGen>>32) != 1 {
					m.entries[j].keyGen = owant
					m.entries[j].value = old[i].value
					m.count++
					break
				}
			}
		}
	}
	want := uint64(1)<<32 | uint64(id)
	for j := int((uint64(id) * 0x9e3779b97f4a7c15) >> m.shift); ; j = (j + 1) & mask {
		e := &m.entries[j]
		kg := e.keyGen
		if uint32(kg>>32) != 1 {
			e.keyGen = want
			e.value = value
			m.count++
			return
		}
		if kg == want {
			e.value = value
			return
		}
	}
}

func (m *idClearableMap) clear() {
	if m.count == 0 {
		return
	}
	m.count = 0
	m.generation++
	if m.generation == 0 {
		clear(m.entries)
		m.generation = 1
	}
}
"""

    # Wave 55B: Move UnionOrIntersectionType property caches to lock-free c.answers gated by inline 32-bit bloom filters.
    files["checker/types.go"].sub(
        "\tpropertyCache                               map[string]*ast.Symbol // Augmented entries, except complete ones already in the non-augmented cache.\n"
        "\tpropertyCacheWithoutFunctionPropertyAugment map[string]*ast.Symbol\n",
        "\tpropCacheAugBloom                           uint32 // 32-bit bloom filter for augmented entries in c.answers\n"
        "\tpropCacheRawBloom                           uint32 // 32-bit bloom filter for non-augmented entries in c.answers\n",
    )
    files["checker/checker.go"].sub("""func (c *Checker) getUnionOrIntersectionProperty(t *Type, name string, skipObjectFunctionPropertyAugment bool) *ast.Symbol {
	return c.getUnionOrIntersectionPropertyHashed(t, name, ast.HashKey(name), skipObjectFunctionPropertyAugment)
}

func (c *Checker) getUnionOrIntersectionPropertyHashed(t *Type, name string, hash uint32, skipObjectFunctionPropertyAugment bool) *ast.Symbol {
	data := t.AsUnionOrIntersectionType()
	if skipObjectFunctionPropertyAugment {
		if prop := data.propertyCacheWithoutFunctionPropertyAugment[name]; prop != nil {
			return prop
		}
	} else {
		if prop := data.propertyCache[name]; prop != nil {
			return prop
		}
		// Complete non-augmented properties are also valid for augmented
		// lookup. Share the entry instead of retaining it in both tables.
		if prop := data.propertyCacheWithoutFunctionPropertyAugment[name]; prop != nil && prop.CheckFlags()&ast.CheckFlagsPartial == 0 {
			return prop
		}
	}
	prop := c.createUnionOrIntersectionPropertyHashed(t, name, hash, skipObjectFunctionPropertyAugment)
	if prop != nil {
		cache := &data.propertyCache
		if skipObjectFunctionPropertyAugment {
			cache = &data.propertyCacheWithoutFunctionPropertyAugment
		}
		if *cache == nil {
			words.PublishMap(cache, make(map[string]*ast.Symbol))
		}
		prop = words.Intern(*cache, name, prop)
	}
	return prop
}""", """func (c *Checker) getUnionOrIntersectionProperty(t *Type, name string, skipObjectFunctionPropertyAugment bool) *ast.Symbol {
	return c.getUnionOrIntersectionPropertyHashed64(t, name, ast.HashKey64(name), skipObjectFunctionPropertyAugment)
}

func (c *Checker) getUnionOrIntersectionPropertyHashed(t *Type, name string, hash uint32, skipObjectFunctionPropertyAugment bool) *ast.Symbol {
	data := t.AsUnionOrIntersectionType()
	bit := uint32(1) << (hash >> 27)
	if skipObjectFunctionPropertyAugment {
		if data.propCacheRawBloom&bit != 0 {
			if prop := c.getUnionProp(t, name, hashUnionPropName(name), true); prop != nil {
				return prop
			}
		}
	} else if (data.propCacheAugBloom|data.propCacheRawBloom)&bit != 0 {
		h64 := hashUnionPropName(name)
		if data.propCacheAugBloom&bit != 0 {
			if prop := c.getUnionProp(t, name, h64, false); prop != nil {
				return prop
			}
		}
		// Complete non-augmented properties are also valid for augmented lookup.
		if data.propCacheRawBloom&bit != 0 {
			if prop := c.getUnionProp(t, name, h64, true); prop != nil && prop.CheckFlags()&ast.CheckFlagsPartial == 0 {
				return prop
			}
		}
	}
	return c.getUnionOrIntersectionPropertyMiss(t, name, hash, bit, skipObjectFunctionPropertyAugment)
}

func (c *Checker) getUnionOrIntersectionPropertyHashed64(t *Type, name string, h64 uint64, skipObjectFunctionPropertyAugment bool) *ast.Symbol {
	data := t.AsUnionOrIntersectionType()
	hash := uint32(h64)
	bit := uint32(1) << (hash >> 27)
	if skipObjectFunctionPropertyAugment {
		if data.propCacheRawBloom&bit != 0 {
			if prop := c.getUnionProp(t, name, h64, true); prop != nil {
				return prop
			}
		}
	} else if (data.propCacheAugBloom|data.propCacheRawBloom)&bit != 0 {
		if data.propCacheAugBloom&bit != 0 {
			if prop := c.getUnionProp(t, name, h64, false); prop != nil {
				return prop
			}
		}
		if data.propCacheRawBloom&bit != 0 {
			if prop := c.getUnionProp(t, name, h64, true); prop != nil && prop.CheckFlags()&ast.CheckFlagsPartial == 0 {
				return prop
			}
		}
	}
	return c.getUnionOrIntersectionPropertyMiss64(t, name, h64, bit, skipObjectFunctionPropertyAugment)
}

func (c *Checker) getUnionOrIntersectionPropertyMiss(t *Type, name string, hash uint32, bit uint32, skipObjectFunctionPropertyAugment bool) *ast.Symbol {
	prop := c.createUnionOrIntersectionPropertyHashed(t, name, hash, skipObjectFunctionPropertyAugment)
	if prop != nil {
		h64 := hashUnionPropName(name)
		prop = c.internUnionProp(t, name, h64, skipObjectFunctionPropertyAugment, prop)
		data := t.AsUnionOrIntersectionType()
		if skipObjectFunctionPropertyAugment {
			if data.propCacheRawBloom&bit == 0 {
				words.Or(&data.propCacheRawBloom, bit)
			}
		} else {
			if data.propCacheAugBloom&bit == 0 {
				words.Or(&data.propCacheAugBloom, bit)
			}
		}
	}
	return prop
}

func (c *Checker) getUnionOrIntersectionPropertyMiss64(t *Type, name string, h64 uint64, bit uint32, skipObjectFunctionPropertyAugment bool) *ast.Symbol {
	prop := c.createUnionOrIntersectionPropertyHashed(t, name, uint32(h64), skipObjectFunctionPropertyAugment)
	if prop != nil {
		prop = c.internUnionProp(t, name, h64, skipObjectFunctionPropertyAugment, prop)
		data := t.AsUnionOrIntersectionType()
		if skipObjectFunctionPropertyAugment {
			if data.propCacheRawBloom&bit == 0 {
				words.Or(&data.propCacheRawBloom, bit)
			}
		} else {
			if data.propCacheAugBloom&bit == 0 {
				words.Or(&data.propCacheAugBloom, bit)
			}
		}
	}
	return prop
}""")
    files["checker/checker.go"].sub(
        "\t\tcase t.flags&TypeFlagsStringLiteral != 0:\n\t\t\treturn c.stringLiteralTypes[getStringLiteralValue(t)]\n",
        "\t\tcase t.flags&TypeFlagsStringLiteral != 0:\n\t\t\treturn c.findStringLiteralType(getStringLiteralValue(t))\n",
    )
    files["checker/checker.go"].sub(
        "\tc.stringLiteralTypes = make(map[string]*Type)\n",
        "",
    )
    files["checker/checker.go"].sub("""	if t.flags&TypeFlagsUnionOrIntersection != 0 {
		data := t.AsUnionOrIntersectionType()
		var symbol *ast.Symbol
		if t.flags&TypeFlagsUnion != 0 {
			symbol = data.propertyCache[prop.Name()]
		} else {
			symbol = data.propertyCacheWithoutFunctionPropertyAugment[prop.Name()]
		}
		if symbol != nil && symbol.CheckFlags()&ast.CheckFlagsReadPartial == 0 {
			return symbol
		}
		return c.getPropertyOfApparentTypeHashed(t, prop.Name(), prop.Hash(), 0)
	}""", """	if t.flags&TypeFlagsUnionOrIntersection != 0 {
		data := t.AsUnionOrIntersectionType()
		hash := prop.Hash()
		bit := uint32(1) << (hash >> 27)
		var symbol *ast.Symbol
		if t.flags&TypeFlagsUnion != 0 {
			if data.propCacheAugBloom&bit != 0 {
				name := prop.Name()
				symbol = c.getUnionProp(t, name, hashUnionPropName(name), false)
			}
		} else {
			if data.propCacheRawBloom&bit != 0 {
				name := prop.Name()
				symbol = c.getUnionProp(t, name, hashUnionPropName(name), true)
			}
		}
		if symbol != nil && symbol.CheckFlags()&ast.CheckFlagsReadPartial == 0 {
			return symbol
		}
		return c.getPropertyOfApparentTypeHashed(t, prop.Name(), hash, 0)
	}""")

    # Wave 55C: Mark process-private maps in checker with words.Own to avoid shared spinlocks & double probes in in_common.
    files["checker/utilities.go"].sub(
        "\t\tp.indices = make(map[string]int32)\n",
        "\t\tp.indices = make(map[string]int32)\n\t\twords.Own(p.indices)\n",
    )
    files["checker/grammarchecks.go"].sub(
        '\t"github.com/microsoft/TypeScript/tsc/internal/core"\n',
        '\t"github.com/microsoft/TypeScript/tsc/internal/core"\n\t"github.com/microsoft/TypeScript/tsc/internal/goosert/words"\n',
    )
    files["checker/grammarchecks.go"].sub(
        "\t\t\t\t\tseen = make(map[string]DeclarationMeaning, len(properties))\n",
        "\t\t\t\t\tseen = make(map[string]DeclarationMeaning, len(properties))\n\t\t\t\t\twords.Own(seen)\n",
    )
    for old_make in (
        "\t\t\t\tc.partialMembers = make(map[*MembersAndExportsLinks]*MembersAndExportsLinks)\n",
        "\t\t\t\tc.partialDefaults = make(map[*Type]*Type)\n",
        "\t\t\t\t\tstaticNames = make(map[string]int)\n",
        "\t\t\t\t\tinstanceNames = make(map[string]int)\n",
        "\t\t\t\t\t\tprivateNames = make(map[string]int)\n",
        "\tseen := make(map[string]InheritanceInfo)\n",
        "\t\tseen := make(map[*ast.Symbol]struct{})\n",
        "\t\t\t\ttypeOnlyExportStarMap = make(map[string]*ast.Node)\n",
        "\t\tw.childContexts = make(map[string]*WideningContext)\n",
        "\tcounters := make(map[string]int)\n",
    ):
        indent = old_make[:len(old_make) - len(old_make.lstrip("\t"))]
        var_name = old_make.strip().split()[0]
        files["checker/checker.go"].sub(old_make, old_make + f"{indent}words.Own({var_name})\n")
    files["checker/relater.go"].sub(
        "\t\t\t\t\tc.partialVariances = make(map[*VarianceLinks]bool)\n",
        "\t\t\t\t\tc.partialVariances = make(map[*VarianceLinks]bool)\n\t\t\t\t\twords.Own(c.partialVariances)\n",
    )

    # Wave 56A: Outline cold existing/conflict diagnostic block out of Binder.declareSymbolEx (eliminates sparse stack frame & 169 spills).
    files["binder/binder.go"].sub("""		} else if isReplaceableByMethod && symbol.Flags()&ast.SymbolFlagsReplaceableByMethod == 0 {
			// A symbol already exists, so don't add this as a declaration.
			return symbol
		} else if symbol.Flags()&excludes != 0 {""", """		}
		return b.declareSymbolExistingSlow(symbolTable, parent, node, includes, excludes, isReplaceableByMethod, isDefaultExport, name, symbol)
	}
	b.addDeclarationToSymbol(symbol, node, includes)
	if symbol.Parent() == nil {
		symbol.SetParent(parent)
	} else if symbol.Parent() != parent {
		panic("Existing symbol parent should match new one")
	}
	return symbol
}

func (b *Binder) declareSymbolExistingSlow(symbolTable ast.SymbolTable, parent *ast.Symbol, node *ast.Node, includes ast.SymbolFlags, excludes ast.SymbolFlags, isReplaceableByMethod bool, isDefaultExport bool, name string, symbol *ast.Symbol) *ast.Symbol {
	if true {
		if isReplaceableByMethod && symbol.Flags()&ast.SymbolFlagsReplaceableByMethod == 0 {
			// A symbol already exists, so don't add this as a declaration.
			return symbol
		} else if symbol.Flags()&excludes != 0 {""")

    # Wave 69A: Pack flags in Relater.recursiveTypeRelatedTo (6->4 args, 0 stack args, -96B)
    # and finishNodeNoAdopt on top 22 remaining hot AST nodes (eliminates ~90% of ast.AdoptChildren calls in P1).
    files["checker/relater.go"].sub(
        "\t\treturn r.recursiveTypeRelatedTo(source, target, false /*reportErrors*/, IntersectionStateNone, recursionFlags)\n",
        "\t\treturn r.recursiveTypeRelatedTo(source, target, uint32(recursionFlags)<<8)\n",
    )
    files["checker/relater.go"].sub(
        "\t\t\tresult = r.recursiveTypeRelatedTo(source, target, reportErrors, intersectionState, recursionFlags)\n",
        """			flags := uint32(intersectionState) | uint32(recursionFlags)<<8
			if reportErrors {
				flags |= 1 << 16
			}
			result = r.recursiveTypeRelatedTo(source, target, flags)
""",
    )
    files["checker/relater.go"].sub("""func (r *Relater) recursiveTypeRelatedTo(source *Type, target *Type, reportErrors bool, intersectionState IntersectionState, recursionFlags RecursionFlags) Ternary {
	if r.overflow {
		return TernaryFalse
	}
	if r.c.memos.tracing || (source.objectFlags&target.objectFlags&ObjectFlagsReference != 0 &&
		!(source.variables&variablesSeen != 0 && source.variables&variableBits == 0) &&
		!(target.variables&variablesSeen != 0 && target.variables&variableBits == 0)) {
		return r.recursiveTypeRelatedToSpecialSlow(source, target, reportErrors, intersectionState, recursionFlags)
	}
	s, t := source, target
	if r.relation == r.c.identityRelation && s.id > t.id {
		s, t = t, s
	}
	idLo := (uint64(s.id)<<32 | uint64(t.id)) * 0x9e3779b97f4a7c15
	idLo = (idLo ^ idLo>>32) * 0xbf58476d1ce4e5b9
	if intersectionState != 0 {
		idLo ^= uint64(intersectionState) * 0xff51afd7ed558ccd
	}
	idHi := uint64(s.id) ^ uint64(t.id)*0x85ebca6b ^ uint64(intersectionState)*0xc2b2ae35
	entry := r.c.getRelatedPartsDirect(r.relation, idHi, idLo)
	if entry == answerMiss {
		flags := uint32(intersectionState) | uint32(recursionFlags)<<8
		if reportErrors {
			flags |= 1 << 16
		}
		return r.recursiveTypeRelatedToProbeSlow(source, target, flags, idHi, idLo)
	}
	if entry != 0 {
		res := RelationComparisonResult(entry)
		if !(reportErrors && res&RelationComparisonResultFailed != 0 && res&RelationComparisonResultOverflow == 0) {
			r.c.reliabilityFlags |= res & (RelationComparisonResultReportsUnmeasurable | RelationComparisonResultReportsUnreliable)
			if !(reportErrors && res&RelationComparisonResultOverflow != 0) {
				if res&RelationComparisonResultSucceeded != 0 {
					return TernaryTrue
				}
				if len(r.sourceStack) < 2 || len(r.targetStack) < 2 {
					return TernaryFalse
				}
			}
			return r.recursiveTypeRelatedToHitSlow(source, target, reportErrors, recursionFlags, res)
		}
	}
	flags := uint32(intersectionState) | uint32(recursionFlags)<<8
	if reportErrors {
		flags |= 1 << 16
	}
	return r.recursiveTypeRelatedToSlow(source, target, flags, idHi, idLo)
}""", """func (r *Relater) recursiveTypeRelatedTo(source *Type, target *Type, flags uint32) Ternary {
	if r.overflow {
		return TernaryFalse
	}
	if r.c.memos.tracing || (source.objectFlags&target.objectFlags&ObjectFlagsReference != 0 &&
		!(source.variables&variablesSeen != 0 && source.variables&variableBits == 0) &&
		!(target.variables&variablesSeen != 0 && target.variables&variableBits == 0)) {
		return r.recursiveTypeRelatedToSpecialSlow(source, target, flags&(1<<16) != 0, IntersectionState(flags&0xff), RecursionFlags((flags>>8)&0xff))
	}
	s, t := source, target
	if r.relation == r.c.identityRelation && s.id > t.id {
		s, t = t, s
	}
	idLo := (uint64(s.id)<<32 | uint64(t.id)) * 0x9e3779b97f4a7c15
	idLo = (idLo ^ idLo>>32) * 0xbf58476d1ce4e5b9
	idHi := uint64(s.id) ^ uint64(t.id)*0x85ebca6b
	if is := uint64(flags & 0xff); is != 0 {
		idLo ^= is * 0xff51afd7ed558ccd
		idHi ^= is * 0xc2b2ae35
	}
	entry := r.c.getRelatedPartsDirect(r.relation, idHi, idLo)
	if entry == answerMiss {
		return r.recursiveTypeRelatedToProbeSlow(source, target, flags, idHi, idLo)
	}
	if entry != 0 {
		res := RelationComparisonResult(entry)
		reportErrors := flags&(1<<16) != 0
		if !(reportErrors && res&RelationComparisonResultFailed != 0 && res&RelationComparisonResultOverflow == 0) {
			r.c.reliabilityFlags |= res & (RelationComparisonResultReportsUnmeasurable | RelationComparisonResultReportsUnreliable)
			if !(reportErrors && res&RelationComparisonResultOverflow != 0) {
				if res&RelationComparisonResultSucceeded != 0 {
					return TernaryTrue
				}
				if len(r.sourceStack) < 2 || len(r.targetStack) < 2 {
					return TernaryFalse
				}
			}
			return r.recursiveTypeRelatedToHitSlow(source, target, reportErrors, RecursionFlags((flags>>8)&0xff), res)
		}
	}
	return r.recursiveTypeRelatedToSlow(source, target, flags, idHi, idLo)
}""")

    p69 = files["parser/parser.go"]
    p69.sub(
        "\t\tresult := p.finishNode(p.factory.NewBlock(statements, multiline), pos)\n",
        "\t\tresult := p.factory.NewBlock(statements, multiline)\n\t\tif statements != nil {\n\t\t\tast.AdoptAll(result, statements.Nodes)\n\t\t}\n\t\tp.finishNodeNoAdopt(result, pos)\n",
    )
    p69.sub(
        "\tresult := p.finishNode(p.factory.NewReturnStatement(expression), pos)\n",
        "\tresult := p.factory.NewReturnStatement(expression)\n\tif expression != nil {\n\t\texpression.Parent = result\n\t}\n\tp.finishNodeNoAdopt(result, pos)\n",
    )
    p69.sub(
        "\tresult := p.finishNode(p.factory.NewExpressionStatement(expression), pos)\n",
        "\tresult := p.factory.NewExpressionStatement(expression)\n\tif expression != nil {\n\t\texpression.Parent = result\n\t}\n\tp.finishNodeNoAdopt(result, pos)\n",
    )
    p69.sub(
        "\tresult := p.finishNode(p.factory.NewVariableStatement(modifiers, declarationList), pos)\n",
        "\tresult := p.factory.NewVariableStatement(modifiers, declarationList)\n\tif modifiers != nil {\n\t\tast.AdoptAll(result, modifiers.Nodes)\n\t}\n\tif declarationList != nil {\n\t\tdeclarationList.Parent = result\n\t}\n\tp.finishNodeNoAdopt(result, pos)\n",
    )
    p69.sub(
        "\tresult := p.finishNode(p.factory.NewVariableDeclarationList(declarations, flags), pos)\n",
        "\tresult := p.factory.NewVariableDeclarationList(declarations, flags)\n\tif declarations != nil {\n\t\tast.AdoptAll(result, declarations.Nodes)\n\t}\n\tp.finishNodeNoAdopt(result, pos)\n",
    )
    p69.sub(
        "\tresult := p.finishNode(p.factory.NewVariableDeclaration(name, exclamationToken, typeNode, initializer), pos)\n",
        "\tresult := p.factory.NewVariableDeclaration(name, exclamationToken, typeNode, initializer)\n\tif name != nil {\n\t\tname.Parent = result\n\t}\n\tif exclamationToken != nil {\n\t\texclamationToken.Parent = result\n\t}\n\tif typeNode != nil {\n\t\ttypeNode.Parent = result\n\t}\n\tif initializer != nil {\n\t\tinitializer.Parent = result\n\t}\n\tp.finishNodeNoAdopt(result, pos)\n",
    )
    p69.sub(
        "\treturn p.finishNode(p.factory.NewNamedImports(imports), pos)\n",
        "\tnode := p.factory.NewNamedImports(imports)\n\tif imports != nil {\n\t\tast.AdoptAll(node, imports.Nodes)\n\t}\n\treturn p.finishNodeNoAdopt(node, pos)\n",
    )
    p69.sub(
        "\t\ttypeNode = p.createUnionOrIntersectionTypeNode(operator, p.newNodeList(core.NewTextRange(pos, p.nodePos()), p.nodeSliceArena.Clone(types)))\n\t\tp.finishNode(typeNode, pos)\n",
        "\t\tlist := p.newNodeList(core.NewTextRange(pos, p.nodePos()), p.nodeSliceArena.Clone(types))\n\t\ttypeNode = p.createUnionOrIntersectionTypeNode(operator, list)\n\t\tast.AdoptAll(typeNode, list.Nodes)\n\t\tp.finishNodeNoAdopt(typeNode, pos)\n",
    )
    p69.sub(
        "\t\t\t\ttypeNode = p.finishNode(p.factory.NewArrayTypeNode(typeNode), pos)\n",
        "\t\t\t\telem := typeNode\n\t\t\t\ttypeNode = p.factory.NewArrayTypeNode(elem)\n\t\t\t\tif elem != nil {\n\t\t\t\t\telem.Parent = typeNode\n\t\t\t\t}\n\t\t\t\tp.finishNodeNoAdopt(typeNode, pos)\n",
    )
    p69.sub(
        "\tresult := p.finishNode(p.factory.NewTypeLiteralNode(p.parseObjectTypeMembers()), pos)\n",
        "\tmembers := p.parseObjectTypeMembers()\n\tresult := p.factory.NewTypeLiteralNode(members)\n\tif members != nil {\n\t\tast.AdoptAll(result, members.Nodes)\n\t}\n\tp.finishNodeNoAdopt(result, pos)\n",
    )
    p69.sub(
        "\treturn p.finishNode(p.factory.NewParenthesizedTypeNode(typeNode), pos)\n",
        "\tnode := p.factory.NewParenthesizedTypeNode(typeNode)\n\tif typeNode != nil {\n\t\ttypeNode.Parent = node\n\t}\n\treturn p.finishNodeNoAdopt(node, pos)\n",
    )
    p69.sub("""	result := p.factory.NewParameterDeclaration(
		modifiers,
		dotDotDotToken,
		p.parseNameOfParameter(modifiers),
		p.parseOptionalToken(ast.KindQuestionToken),
		p.parseTypeAnnotation(),
		p.parseInitializer(),
	)
	p.withJSDoc(p.finishNode(result, pos), jsdoc)""", """	name := p.parseNameOfParameter(modifiers)
	questionToken := p.parseOptionalToken(ast.KindQuestionToken)
	typeNode := p.parseTypeAnnotation()
	initializer := p.parseInitializer()
	result := p.factory.NewParameterDeclaration(modifiers, dotDotDotToken, name, questionToken, typeNode, initializer)
	if modifiers != nil {
		ast.AdoptAll(result, modifiers.Nodes)
	}
	if dotDotDotToken != nil {
		dotDotDotToken.Parent = result
	}
	if name != nil {
		name.Parent = result
	}
	if questionToken != nil {
		questionToken.Parent = result
	}
	if typeNode != nil {
		typeNode.Parent = result
	}
	if initializer != nil {
		initializer.Parent = result
	}
	p.withJSDoc(p.finishNodeNoAdopt(result, pos), jsdoc)""")
    p69.sub("""	if p.token == ast.KindOpenParenToken || p.token == ast.KindLessThanToken {
		// Method signatures don't exist in expression contexts.  So they have neither
		// [Yield] nor [Await]
		typeParameters := p.parseTypeParameters()
		parameters := p.parseParameters(ParseFlagsType)
		returnType := p.parseReturnType(ast.KindColonToken /*isType*/, true)
		result = p.factory.NewMethodSignatureDeclaration(modifiers, name, questionToken, typeParameters, parameters, returnType)
	} else {
		typeNode := p.parseTypeAnnotation()
		// Although type literal properties cannot not have initializers, we attempt
		// to parse an initializer so we can report in the checker that an interface
		// property or type literal property cannot have an initializer.
		var initializer *ast.Expression
		if p.token == ast.KindEqualsToken {
			initializer = p.parseInitializer()
		}
		result = p.factory.NewPropertySignatureDeclaration(modifiers, name, questionToken, typeNode, initializer)
	}
	p.parseTypeMemberSemicolon()
	p.withJSDoc(p.finishNode(result, pos), jsdoc)""", """	if p.token == ast.KindOpenParenToken || p.token == ast.KindLessThanToken {
		typeParameters := p.parseTypeParameters()
		parameters := p.parseParameters(ParseFlagsType)
		returnType := p.parseReturnType(ast.KindColonToken /*isType*/, true)
		result = p.factory.NewMethodSignatureDeclaration(modifiers, name, questionToken, typeParameters, parameters, returnType)
		if modifiers != nil {
			ast.AdoptAll(result, modifiers.Nodes)
		}
		if name != nil {
			name.Parent = result
		}
		if questionToken != nil {
			questionToken.Parent = result
		}
		if typeParameters != nil {
			ast.AdoptAll(result, typeParameters.Nodes)
		}
		if parameters != nil {
			ast.AdoptAll(result, parameters.Nodes)
		}
		if returnType != nil {
			returnType.Parent = result
		}
	} else {
		typeNode := p.parseTypeAnnotation()
		var initializer *ast.Expression
		if p.token == ast.KindEqualsToken {
			initializer = p.parseInitializer()
		}
		result = p.factory.NewPropertySignatureDeclaration(modifiers, name, questionToken, typeNode, initializer)
		if modifiers != nil {
			ast.AdoptAll(result, modifiers.Nodes)
		}
		if name != nil {
			name.Parent = result
		}
		if questionToken != nil {
			questionToken.Parent = result
		}
		if typeNode != nil {
			typeNode.Parent = result
		}
		if initializer != nil {
			initializer.Parent = result
		}
	}
	p.parseTypeMemberSemicolon()
	p.withJSDoc(p.finishNodeNoAdopt(result, pos), jsdoc)""")
    p69.sub(
        "\tresult := p.finishNode(p.factory.NewArrowFunction(modifiers, typeParameters, parameters, returnType, nil /*fullSignature*/, equalsGreaterThanToken, body), pos)\n",
        "\tresult := p.factory.NewArrowFunction(modifiers, typeParameters, parameters, returnType, nil /*fullSignature*/, equalsGreaterThanToken, body)\n\tif modifiers != nil {\n\t\tast.AdoptAll(result, modifiers.Nodes)\n\t}\n\tif typeParameters != nil {\n\t\tast.AdoptAll(result, typeParameters.Nodes)\n\t}\n\tif parameters != nil {\n\t\tast.AdoptAll(result, parameters.Nodes)\n\t}\n\tif returnType != nil {\n\t\treturnType.Parent = result\n\t}\n\tif equalsGreaterThanToken != nil {\n\t\tequalsGreaterThanToken.Parent = result\n\t}\n\tif body != nil {\n\t\tbody.Parent = result\n\t}\n\tp.finishNodeNoAdopt(result, pos)\n",
    )
    p69.sub(
        "\tparameter := p.finishNode(p.factory.NewParameterDeclaration(nil /*modifiers*/, nil /*dotDotDotToken*/, identifier, nil /*questionToken*/, nil /*typeNode*/, nil /*initializer*/), identifier.Pos())\n",
        "\tparameter := p.factory.NewParameterDeclaration(nil /*modifiers*/, nil /*dotDotDotToken*/, identifier, nil /*questionToken*/, nil /*typeNode*/, nil /*initializer*/)\n\tif identifier != nil {\n\t\tidentifier.Parent = parameter\n\t}\n\tp.finishNodeNoAdopt(parameter, identifier.Pos())\n",
    )
    p69.sub(
        "\treturn p.finishNode(p.factory.NewConditionalExpression(leftOperand, questionToken, trueExpression, colonToken, falseExpression), pos)\n",
        "\tnode := p.factory.NewConditionalExpression(leftOperand, questionToken, trueExpression, colonToken, falseExpression)\n\tif leftOperand != nil {\n\t\tleftOperand.Parent = node\n\t}\n\tif questionToken != nil {\n\t\tquestionToken.Parent = node\n\t}\n\tif trueExpression != nil {\n\t\ttrueExpression.Parent = node\n\t}\n\tif colonToken != nil {\n\t\tcolonToken.Parent = node\n\t}\n\tif falseExpression != nil {\n\t\tfalseExpression.Parent = node\n\t}\n\treturn p.finishNodeNoAdopt(node, pos)\n",
    )
    p69.sub(
        "\treturn p.checkJSSyntax(p.finishNode(p.factory.NewAsExpression(left, right), left.Pos()))\n",
        "\tnode := p.factory.NewAsExpression(left, right)\n\tif left != nil {\n\t\tleft.Parent = node\n\t}\n\tif right != nil {\n\t\tright.Parent = node\n\t}\n\treturn p.checkJSSyntax(p.finishNodeNoAdopt(node, left.Pos()))\n",
    )
    p69.sub(
        "\treturn p.finishNode(p.factory.NewJsxAttributes(p.parseList(PCJsxAttributes, (*Parser).parseJsxAttribute)), pos)\n",
        "\tattrs := p.parseList(PCJsxAttributes, (*Parser).parseJsxAttribute)\n\tnode := p.factory.NewJsxAttributes(attrs)\n\tif attrs != nil {\n\t\tast.AdoptAll(node, attrs.Nodes)\n\t}\n\treturn p.finishNodeNoAdopt(node, pos)\n",
    )
    p69.sub(
        "\treturn p.finishNode(p.factory.NewJsxAttribute(p.parseJsxAttributeName(), p.parseJsxAttributeValue()), pos)\n",
        "\tname := p.parseJsxAttributeName()\n\tval := p.parseJsxAttributeValue()\n\tnode := p.factory.NewJsxAttribute(name, val)\n\tif name != nil {\n\t\tname.Parent = node\n\t}\n\tif val != nil {\n\t\tval.Parent = node\n\t}\n\treturn p.finishNodeNoAdopt(node, pos)\n",
    )
    p69.sub(
        "\treturn p.finishNode(p.factory.NewElementAccessExpression(expression, questionDotToken, argumentExpression, core.IfElse(isOptionalChain, ast.NodeFlagsOptionalChain, ast.NodeFlagsNone)), pos)\n",
        "\tnode := p.factory.NewElementAccessExpression(expression, questionDotToken, argumentExpression, core.IfElse(isOptionalChain, ast.NodeFlagsOptionalChain, ast.NodeFlagsNone))\n\tif expression != nil {\n\t\texpression.Parent = node\n\t}\n\tif questionDotToken != nil {\n\t\tquestionDotToken.Parent = node\n\t}\n\tif argumentExpression != nil {\n\t\targumentExpression.Parent = node\n\t}\n\treturn p.finishNodeNoAdopt(node, pos)\n",
    )
    p69.sub(
        "\tresult := p.finishNode(p.factory.NewParenthesizedExpression(expression), pos)\n",
        "\tresult := p.factory.NewParenthesizedExpression(expression)\n\tif expression != nil {\n\t\texpression.Parent = result\n\t}\n\tp.finishNodeNoAdopt(result, pos)\n",
    )
    p69.sub(
        "\treturn p.finishNode(p.factory.NewArrayLiteralExpression(elements, multiLine), pos)\n",
        "\tnode := p.factory.NewArrayLiteralExpression(elements, multiLine)\n\tif elements != nil {\n\t\tast.AdoptAll(node, elements.Nodes)\n\t}\n\treturn p.finishNodeNoAdopt(node, pos)\n",
    )
    p69.sub(
        "\treturn p.finishNode(p.factory.NewObjectLiteralExpression(properties, multiLine), pos)\n",
        "\tnode := p.factory.NewObjectLiteralExpression(properties, multiLine)\n\tif properties != nil {\n\t\tast.AdoptAll(node, properties.Nodes)\n\t}\n\treturn p.finishNodeNoAdopt(node, pos)\n",
    )
    p69.sub("""	if isShorthandPropertyAssignment {
		equalsToken := p.parseOptionalToken(ast.KindEqualsToken)
		var initializer *ast.Expression
		if equalsToken != nil {
			initializer = p.doInContext(ast.NodeFlagsDisallowInContext, false, (*Parser).parseAssignmentExpressionOrHigher)
		}
		node = p.factory.NewShorthandPropertyAssignment(modifiers, name, postfixToken, nil /*typeNode*/, equalsToken, initializer)
	} else {
		p.parseExpected(ast.KindColonToken)
		initializer := p.doInContext(ast.NodeFlagsDisallowInContext, false, (*Parser).parseAssignmentExpressionOrHigher)
		node = p.factory.NewPropertyAssignment(modifiers, name, postfixToken, nil /*typeNode*/, initializer)
	}
	p.finishNode(node, pos)""", """	if isShorthandPropertyAssignment {
		equalsToken := p.parseOptionalToken(ast.KindEqualsToken)
		var initializer *ast.Expression
		if equalsToken != nil {
			initializer = p.doInContext(ast.NodeFlagsDisallowInContext, false, (*Parser).parseAssignmentExpressionOrHigher)
		}
		node = p.factory.NewShorthandPropertyAssignment(modifiers, name, postfixToken, nil /*typeNode*/, equalsToken, initializer)
		if modifiers != nil {
			ast.AdoptAll(node, modifiers.Nodes)
		}
		if name != nil {
			name.Parent = node
		}
		if postfixToken != nil {
			postfixToken.Parent = node
		}
		if equalsToken != nil {
			equalsToken.Parent = node
		}
		if initializer != nil {
			initializer.Parent = node
		}
	} else {
		p.parseExpected(ast.KindColonToken)
		initializer := p.doInContext(ast.NodeFlagsDisallowInContext, false, (*Parser).parseAssignmentExpressionOrHigher)
		node = p.factory.NewPropertyAssignment(modifiers, name, postfixToken, nil /*typeNode*/, initializer)
		if modifiers != nil {
			ast.AdoptAll(node, modifiers.Nodes)
		}
		if name != nil {
			name.Parent = node
		}
		if postfixToken != nil {
			postfixToken.Parent = node
		}
		if initializer != nil {
			initializer.Parent = node
		}
	}
	p.finishNodeNoAdopt(node, pos)""")

    # Wave 70A: 1024-byte (8192-bit) L1D bloom filter for c.mergedSymbols.
    ch70 = files["checker/checker.go"]
    ch70.sub(
        "\tmergedSymbols                               symbolInlineLinkStore[*ast.Symbol]\n",
        "\tmergedSymbols                               symbolInlineLinkStore[*ast.Symbol]\n\tmergedFilterPtr                             *mergedFilterTable\n\tmergedFilterBuf                             mergedFilterTable\n",
    )
    ch70.sub(
        "\tc := &Checker{initialTypes: []*Type{nil}}\n",
        "\tc := &Checker{initialTypes: []*Type{nil}}\n\tc.mergedFilterPtr = &c.mergedFilterBuf\n",
    )
    ch70.sub("""func (c *Checker) getMergedSymbol(symbol *ast.Symbol) *ast.Symbol {
	if symbol != nil {
		if merged := c.mergedSymbols.TryGet(symbol); merged != nil && *merged != nil {
			return *merged
		}
	}
	return symbol
}""", """type mergedFilterTable struct {
	bits [256]uint32
}

func (c *Checker) getMergedSymbol(symbol *ast.Symbol) *ast.Symbol {
	if symbol != nil {
		h := (words.Of(symbol) * 2654435761) >> 19
		if c.mergedFilterPtr.bits[h>>5]&(uint32(1)<<(h&31)) != 0 {
			if merged := c.mergedSymbols.TryGet(symbol); merged != nil && *merged != nil {
				return *merged
			}
		}
	}
	return symbol
}""")
    ch70.sub("""func (c *Checker) recordMergedSymbol(target *ast.Symbol, source *ast.Symbol) {
	*c.mergedSymbols.Get(source) = target
}""", """func (c *Checker) recordMergedSymbol(target *ast.Symbol, source *ast.Symbol) {
	h := (words.Of(source) * 2654435761) >> 19
	bit := uint32(1) << (h & 31)
	if InCommon {
		words.Or(&c.mergedFilterPtr.bits[h>>5], bit)
	} else {
		c.mergedFilterPtr.bits[h>>5] |= bit
	}
	*c.mergedSymbols.Get(source) = target
}""")

    # Wave 70B: Checker.getTypeOfParameter fast path (avoid Initializer/HasQuestionToken/addOptionalityEx on required params).
    ch70.sub("""func (c *Checker) getTypeOfParameter(symbol *ast.Symbol) *Type {
	declaration := symbol.ValueDeclaration()
	return c.addOptionalityEx(c.getTypeOfSymbol(symbol), false, declaration != nil && (declaration.Initializer() != nil || isOptionalDeclaration(declaration)))
}""", """func (c *Checker) getTypeOfParameter(symbol *ast.Symbol) *Type {
	declaration := symbol.ValueDeclaration()
	t := c.getTypeOfSymbol(symbol)
	if !c.strictNullChecks || declaration == nil {
		return t
	}
	if declaration.Kind == ast.KindParameter {
		p := declaration.AsParameterDeclaration()
		if p.Initializer == nil && p.QuestionToken == nil {
			return t
		}
		return c.getOptionalType(t, false)
	}
	if declaration.Initializer() != nil || ast.HasQuestionToken(declaration) {
		return c.getOptionalType(t, false)
	}
	return t
}""")

    # Wave 70C: Exact FlowNode.Reach (uint64) + FlowNode.Start (*FlowNode) for O(1) isReachableFlowNode
    # and O(1) straight-line / cross-closure jumps in getTypeAtFlowNode.
    aflow = files["ast/flow.go"]
    aflow.sub("""type FlowNode struct {
	Flags       FlowFlags
	Node        *Node     // Associated AST node
	Antecedent  *FlowNode // Antecedent for all but FlowLabel
	Antecedents *FlowList // Linked list of antecedents for FlowLabel
	Skip        *FlowSkip // For the declaration of a variable with a name
}""", """const (
	FlowReachMaybeUnreachable uint64 = 1 << 61
	FlowReachArrayMutation    uint64 = 1 << 62
	FlowReachComplex          uint64 = 1 << 63
)

type FlowNode struct {
	Flags       FlowFlags
	Node        *Node     // Associated AST node
	Antecedent  *FlowNode // Antecedent for all but FlowLabel
	Antecedents *FlowList // Linked list of antecedents for FlowLabel
	Skip        *FlowSkip // For the declaration of a variable with a name
	Start       *FlowNode // Enclosing FlowFlagsStart for straight-line fast jump
	Reach       uint64    // Summary: bits 0..60 assigned root-ident bloom, bit 61 maybeUnreachable, bit 62 arrayMutation, bit 63 complex
}

func FlowIdentReachBit(name string) uint64 {
	h := HashKey(name)
	b := h >> 26
	if b >= 61 {
		b -= 61
	}
	return uint64(1) << b
}

func FlowAssignReachBit(node *Node) uint64 {
	if node == nil {
		return FlowReachComplex
	}
	if node.Kind == KindVariableDeclaration {
		if node.Parent != nil && node.Parent.Parent != nil && node.Parent.Parent.Kind == KindForInStatement {
			return FlowReachComplex
		}
		if name := node.AsVariableDeclaration().Name(); name != nil && name.Kind == KindIdentifier {
			return FlowIdentReachBit(name.AsIdentifier().Text)
		}
		return FlowReachComplex
	}
	if node.Kind == KindBindingElement {
		if name := node.AsBindingElement().Name(); name != nil && name.Kind == KindIdentifier {
			return FlowIdentReachBit(name.AsIdentifier().Text)
		}
		return FlowReachComplex
	}
	cur := node
	for {
		switch cur.Kind {
		case KindIdentifier:
			return FlowIdentReachBit(cur.AsIdentifier().Text)
		case KindParenthesizedExpression, KindNonNullExpression:
			cur = cur.Expression()
		case KindPropertyAccessExpression:
			cur = cur.Expression()
		case KindBinaryExpression:
			be := cur.AsBinaryExpression()
			if IsAssignmentExpression(cur, false) {
				cur = be.Left
			} else if be.OperatorToken.Kind == KindCommaToken {
				cur = be.Right
			} else {
				return FlowReachComplex
			}
		default:
			return FlowReachComplex
		}
		if cur == nil {
			return FlowReachComplex
		}
	}
}""")
    bflow = files["binder/binder.go"]
    bflow.sub("""func (b *Binder) newFlowNode(flags ast.FlowFlags) *ast.FlowNode {
	result := b.flowNodeArena.New()
	result.Flags = flags
	return result
}

func (b *Binder) newFlowNodeEx(flags ast.FlowFlags, node *ast.Node, antecedent *ast.FlowNode) *ast.FlowNode {
	result := b.newFlowNode(flags)
	result.Node = node
	result.Antecedent = antecedent
	return result
}""", """func (b *Binder) newFlowNode(flags ast.FlowFlags) *ast.FlowNode {
	result := b.flowNodeArena.New()
	result.Flags = flags
	if flags == ast.FlowFlagsStart {
		result.Start = result
	} else {
		result.Reach = ast.FlowReachComplex | ast.FlowReachMaybeUnreachable
	}
	return result
}

func (b *Binder) newFlowNodeEx(flags ast.FlowFlags, node *ast.Node, antecedent *ast.FlowNode) *ast.FlowNode {
	result := b.flowNodeArena.New()
	result.Flags = flags
	result.Node = node
	result.Antecedent = antecedent
	switch {
	case flags&ast.FlowFlagsAssignment != 0:
		result.Start = antecedent.Start
		result.Reach = antecedent.Reach | ast.FlowAssignReachBit(node)
	case flags&ast.FlowFlagsArrayMutation != 0:
		result.Start = antecedent.Start
		result.Reach = antecedent.Reach | ast.FlowReachArrayMutation
	case flags&ast.FlowFlagsCondition != 0:
		result.Start = antecedent.Start
		result.Reach = antecedent.Reach | ast.FlowReachComplex
	case flags&ast.FlowFlagsSwitchClause != 0:
		reach := antecedent.Reach | ast.FlowReachComplex
		if data := node.AsFlowSwitchClauseData(); data.ClauseStart == data.ClauseEnd {
			reach |= ast.FlowReachMaybeUnreachable
		}
		result.Reach = reach
	default:
		result.Reach = antecedent.Reach | ast.FlowReachComplex | ast.FlowReachMaybeUnreachable
	}
	return result
}""")
    bflow.sub("""func (b *Binder) finishFlowLabel(label *ast.FlowLabel) *ast.FlowNode {
	if label.Antecedents == nil {
		return b.unreachableFlow
	}
	if label.Antecedents.Next == nil {
		return label.Antecedents.Flow
	}
	return label
}""", """func (b *Binder) finishFlowLabel(label *ast.FlowLabel) *ast.FlowNode {
	if label.Antecedents == nil {
		return b.unreachableFlow
	}
	if label.Antecedents.Next == nil {
		return label.Antecedents.Flow
	}
	reach := ast.FlowReachComplex
	for list := label.Antecedents; list != nil; list = list.Next {
		reach |= list.Flow.Reach & ast.FlowReachMaybeUnreachable
	}
	label.Reach = reach
	return label
}""")
    ch70.sub(
        "\ttrueCondition := &ast.FlowNode{Flags: ast.FlowFlagsTrueCondition, Node: expr, Antecedent: antecedent}\n",
        "\ttrueCondition := &ast.FlowNode{Flags: ast.FlowFlagsTrueCondition, Node: expr, Antecedent: antecedent, Reach: antecedent.Reach | ast.FlowReachComplex}\n",
    )
    ch70.sub(
        "\tfalseCondition := &ast.FlowNode{Flags: ast.FlowFlagsFalseCondition, Node: expr, Antecedent: antecedent}\n",
        "\tfalseCondition := &ast.FlowNode{Flags: ast.FlowFlagsFalseCondition, Node: expr, Antecedent: antecedent, Reach: antecedent.Reach | ast.FlowReachComplex}\n",
    )
    cflow = files["checker/flow.go"]
    cflow.sub(
        "\tdepth           int\n",
        "\tdepth           int\n\trefBlockMask    uint64\n",
    )
    cflow.sub(
        "\tf.sharedFlowStart = len(c.sharedFlows)\n",
        "\tf.sharedFlowStart = len(c.sharedFlows)\n\tf.refBlockMask = flowRefBlockMask(reference)\n",
    )
    cflow.sub("""			sharedFlow = flow
		}
		var resT *Type""", """			sharedFlow = flow
		}
		if f.refBlockMask != 0 && flow.Reach&f.refBlockMask == 0 && flow.Start != nil && flow != flow.Start {
			flow = flow.Start
			flags = flow.Flags
		}
		var resT *Type""")
    cflow.sub("""func (c *Checker) isReachableFlowNode(flow *ast.FlowNode) bool {
	f := c.getFlowState()""", """func flowRefBlockMask(ref *ast.Node) uint64 {
	cur := ref
	for cur != nil {
		switch cur.Kind {
		case ast.KindIdentifier:
			if ast.IsThisInTypeQuery(cur) {
				return 0
			}
			return ast.FlowReachComplex | ast.FlowReachArrayMutation | ast.FlowReachMaybeUnreachable | ast.FlowIdentReachBit(cur.AsIdentifier().Text)
		case ast.KindPropertyAccessExpression, ast.KindParenthesizedExpression, ast.KindNonNullExpression, ast.KindSatisfiesExpression:
			cur = cur.Expression()
		default:
			return 0
		}
	}
	return 0
}

func (c *Checker) isReachableFlowNode(flow *ast.FlowNode) bool {
	if flow.Reach&ast.FlowReachMaybeUnreachable == 0 {
		return true
	}
	f := c.getFlowState()""")
    cflow.sub("""func (c *Checker) isReachableFlowNodeWorker(f *FlowState, flow *ast.FlowNode, noCacheCheck bool) bool {
	for {
		if flow == c.lastFlowNode {
			return c.lastFlowNodeReachable
		}""", """func (c *Checker) isReachableFlowNodeWorker(f *FlowState, flow *ast.FlowNode, noCacheCheck bool) bool {
	for {
		if len(f.reduceLabels) == 0 && flow.Reach&ast.FlowReachMaybeUnreachable == 0 {
			return true
		}
		if flow == c.lastFlowNode {
			return c.lastFlowNodeReachable
		}""")

    # Wave 70D: Parser.isListElement fast-exit for PCTypeMembers and PCClassMembers before p.lookAhead.
    p70 = files["parser/parser.go"]
    p70.sub("""	case PCTypeMembers:
		return p.lookAhead((*Parser).scanTypeMemberStart)
	case PCClassMembers:
		// We allow semicolons as class elements (as specified by ES6) as long as we're
		// not in error recovery.  If we're in error recovery, we don't want an errant
		// semicolon to be treated as a class member (since they're almost always used
		// for statements.
		return p.lookAhead((*Parser).scanClassMemberStart) || p.token == ast.KindSemicolonToken && !inErrorRecovery""", """	case PCTypeMembers:
		switch p.token {
		case ast.KindCloseBraceToken, ast.KindEndOfFile:
			return false
		case ast.KindOpenParenToken, ast.KindLessThanToken, ast.KindGetKeyword, ast.KindSetKeyword, ast.KindOpenBracketToken:
			return true
		case ast.KindIdentifier:
			switch p.scanner.PeekNonSpaceByte() {
			case ':', '(', ',', ';', '}':
				return true
			}
		}
		return p.lookAhead((*Parser).scanTypeMemberStart)
	case PCClassMembers:
		switch p.token {
		case ast.KindCloseBraceToken, ast.KindEndOfFile:
			return false
		case ast.KindSemicolonToken:
			return !inErrorRecovery
		case ast.KindAtToken, ast.KindAsteriskToken, ast.KindOpenBracketToken,
			ast.KindIdentifier, ast.KindPrivateIdentifier, ast.KindStringLiteral,
			ast.KindNumericLiteral, ast.KindBigIntLiteral, ast.KindNoSubstitutionTemplateLiteral,
			ast.KindGetKeyword, ast.KindSetKeyword:
			return true
		}
		if ast.IsClassMemberModifier(p.token) {
			return true
		}
		return p.lookAhead((*Parser).scanClassMemberStart)""")

    # Wave 71B-1: ObjectFlagsConstEnum (bit 28, disjoint from ObjectFlagsReference/Union) eliminates t.symbol + symbol.Flags() LLC miss on every expression.
    ch71 = files["checker/checker.go"]
    files["checker/types.go"].sub(
        "\tlayoutProperties []*ast.Symbol   // Lazily created list of layout properties (the symbols in members)\n",
        "\tlayoutProperties []*ast.Symbol   // Lazily created list of layout properties (the symbols in members)\n"
        "\tdeclaredCount    int32           // declaredMembers.Len() when cached on InterfaceType.defaultLayout\n",
    )
    files["checker/types.go"].sub(
        "\tdeclaredIndexInfos          []*IndexInfo    // Declared index signatures\n",
        "\tdeclaredIndexInfos          []*IndexInfo    // Declared index signatures\n"
        "\tdefaultLayout               *MemberLayout   // Cached 0-base MemberLayout\n",
    )
    files["checker/types.go"].sub(
        "\tObjectFlagsNoOuterTypeParameters       = 1 << 30 // Has no type parameters to instantiate\n",
        "\tObjectFlagsNoOuterTypeParameters       = 1 << 30 // Has no type parameters to instantiate\n"
        "\tObjectFlagsConstEnum                   = 1 << 28 // Anonymous object type for a const enum (disjoint from ObjectFlagsReference)\n",
    )
    ch71.sub("""func (c *Checker) newObjectType(objectFlags ObjectFlags, symbol *ast.Symbol) *Type {
	var t *Type""", """func (c *Checker) newObjectType(objectFlags ObjectFlags, symbol *ast.Symbol) *Type {
	if objectFlags&ObjectFlagsAnonymous != 0 && symbol != nil && symbol.Flags()&ast.SymbolFlagsConstEnum != 0 {
		objectFlags |= ObjectFlagsConstEnum
	}
	var t *Type""")
    ch71.sub("""func isConstEnumObjectType(t *Type) bool {
	return t.objectFlags&ObjectFlagsAnonymous != 0 && t.symbol != nil && isConstEnumSymbol(t.symbol)
}""", """func isConstEnumObjectType(t *Type) bool {
	return t.flags&TypeFlagsObject != 0 && t.objectFlags&(ObjectFlagsAnonymous|ObjectFlagsConstEnum) == ObjectFlagsAnonymous|ObjectFlagsConstEnum
}""")

    # Wave 71B-2: Fast-path single non-generic resolveCall, 1-sig reorderCandidates, and zero-clearing generation-stamped CallState pool.
    ch71.sub("\tfreeFlowState                               *FlowState\n",
             "\tfreeFlowState                               *FlowState\n\tfreeCallState                               *CallState\n\targReuseGen                                 uint32\n")
    ch71.sub("""type CallState struct {
	reuseGen uint32
	argReuse [8]argReuseEntry""", """type CallState struct {
	next     *CallState
	reuseGen uint32
	argReuse [8]argReuseEntry""")
    ch71.sub("""func (c *Checker) reorderCandidates(signatures []*Signature, callChainFlags SignatureFlags) []*Signature {
	var lastParent *ast.Node""", """func (c *Checker) reorderCandidates(signatures []*Signature, callChainFlags SignatureFlags) []*Signature {
	if len(signatures) == 1 {
		sig := signatures[0]
		if callChainFlags != 0 {
			sig = c.getOptionalCallSignature(sig, callChainFlags)
		}
		return []*Signature{sig}
	}
	var lastParent *ast.Node""")
    ch71.sub("""	var s CallState
	s.node = node
	if !isDecorator && !isInstanceof && !isSuperCall(node) && !ast.IsJsxOpeningFragment(node) {
		s.typeArguments = node.TypeArguments()
		// We already perform checking on the type arguments on the class declaration itself.
		if isTaggedTemplate || isJsxOpeningOrSelfClosingElement || node.Expression().Kind != ast.KindSuperKeyword {
			c.checkSourceElements(s.typeArguments)
		}
	}
	s.candidates = c.reorderCandidates(signatures, callChainFlags)""", """	var typeArguments []*ast.Node
	if !isDecorator && !isInstanceof && !isSuperCall(node) && !ast.IsJsxOpeningFragment(node) {
		typeArguments = node.TypeArguments()
		// We already perform checking on the type arguments on the class declaration itself.
		if isTaggedTemplate || isJsxOpeningOrSelfClosingElement || node.Expression().Kind != ast.KindSuperKeyword {
			c.checkSourceElements(typeArguments)
		}
	}
	if len(signatures) == 1 && callChainFlags == 0 && candidatesOutArray == nil && len(signatures[0].TypeParameters()) == 0 && len(typeArguments) == 0 {
		candidate := signatures[0]
		args := c.getEffectiveCallArguments(node)
		trailingComma := checkMode&CheckModeIsForSignatureHelp != 0 && ast.IsCallExpression(node) && node.ArgumentList().HasTrailingComma()
		if c.hasCorrectArity(node, args, candidate, trailingComma) {
			c.callResolutionStack = append(c.callResolutionStack, node)
			ok := c.isSignatureApplicableSimple(node, args, candidate)
			c.callResolutionStack = c.callResolutionStack[:len(c.callResolutionStack)-1]
			if ok {
				return candidate
			}
			return c.resolveCallSingleFail(node, signatures, candidate, args, checkMode, trailingComma, reportErrors, isInstanceof, headMessage, true)
		}
		return c.resolveCallSingleFail(node, signatures, candidate, args, checkMode, trailingComma, reportErrors, isInstanceof, headMessage, false)
	}
	s := c.getCallState()
	s.node = node
	s.typeArguments = typeArguments
	s.candidates = c.reorderCandidates(signatures, callChainFlags)""")
    ch71.sub("""	if len(s.candidates) == 0 {
		// In Strada we would error here, but no known repro doesn't have at least
		// one other error in this codepath. Just return instead. See #54442
		return c.unknownSignature
	}""", """	if len(s.candidates) == 0 {
		c.putCallState(s)
		return c.unknownSignature
	}""")
    ch71.sub("""	if len(s.candidates) > 1 {
		result = c.chooseOverload(&s, c.subtypeRelation)
	}
	if result == nil {
		result = c.chooseOverload(&s, c.assignableRelation)
	}
	c.callResolutionStack = c.callResolutionStack[:len(c.callResolutionStack)-1]
	if result != nil {
		return result
	}""", """	if !s.isSingleNonGenericCandidate {
		c.argReuseGen++
		if c.argReuseGen == 0 {
			c.argReuseGen = 1
			s.argReuse = [8]argReuseEntry{}
		}
		s.reuseGen = c.argReuseGen
	} else {
		s.reuseGen = 0
	}
	if len(s.candidates) > 1 {
		result = c.chooseOverload(s, c.subtypeRelation)
	}
	if result == nil {
		result = c.chooseOverload(s, c.assignableRelation)
	}
	c.callResolutionStack = c.callResolutionStack[:len(c.callResolutionStack)-1]
	if result != nil {
		c.putCallState(s)
		return result
	}""")
    ch71.sub("""		c.reportCallResolutionErrors(node, &s, signatures, headMessage)
	}
	return result
}""", """		c.reportCallResolutionErrors(node, s, signatures, headMessage)
	}
	c.putCallState(s)
	return result
}

func (c *Checker) resolveCallSingleFail(node *ast.Node, signatures []*Signature, candidate *Signature, args []*ast.Node, checkMode CheckMode, trailingComma bool, reportErrors bool, isInstanceof bool, headMessage *diagnostics.Message, argErr bool) *Signature {
	s := c.getCallState()
	s.node = node
	s.typeArguments = nil
	s.args = args
	s.candidates = []*Signature{candidate}
	s.argCheckMode = CheckModeNormal
	s.isSingleNonGenericCandidate = true
	s.signatureHelpTrailingComma = trailingComma
	s.recursiveResolution = false
	s.candidateForArgumentArityError = nil
	s.candidateForTypeArgumentError = nil
	if argErr {
		s.candidatesForArgumentError = []*Signature{candidate}
	} else {
		s.candidatesForArgumentError = nil
	}
	result := c.getCandidateForOverloadFailure(s.node, s.candidates, s.args, false, checkMode)
	c.signatureLinks.Get(node).resolvedSignature = result
	if reportErrors {
		if headMessage == nil && isInstanceof {
			headMessage = diagnostics.The_left_hand_side_of_an_instanceof_expression_must_be_assignable_to_the_first_argument_of_the_right_hand_side_s_Symbol_hasInstance_method
		}
		c.reportCallResolutionErrors(node, s, signatures, headMessage)
	}
	c.putCallState(s)
	return result
}

func (c *Checker) getCallState() *CallState {
	s := c.freeCallState
	if s == nil {
		return &CallState{}
	}
	c.freeCallState = s.next
	return s
}

func (c *Checker) putCallState(s *CallState) {
	s.next = c.freeCallState
	c.freeCallState = s
}""")

    # Wave 73: Bare 3-instruction fast path in getGenericObjectFlags (95% of types are non-generic).
    ch71.sub("""func (c *Checker) getGenericObjectFlags(t *Type) ObjectFlags {
	var combinedFlags ObjectFlags""", """func (c *Checker) getGenericObjectFlags(t *Type) ObjectFlags {
	if t.flags&(TypeFlagsUnionOrIntersection|TypeFlagsInstantiable|TypeFlagsTemplateLiteral|TypeFlagsStringMapping) == 0 &&
		t.objectFlags&(ObjectFlagsMapped|ObjectFlagsTuple) == 0 {
		return 0
	}
	var combinedFlags ObjectFlags""")

    # Wave 73A: Specialize the 4 hottest delimited lists (arguments, type arguments, object/array literals)
    # and fast-path plain identifier properties in parseObjectLiteralElement (skipping parseModifiersEx & doInContext).
    p73 = files["parser/parser.go"]
    p73.sub("""func (p *Parser) parseArgumentList() *ast.NodeList {
	p.parseExpected(ast.KindOpenParenToken)
	result := p.parseDelimitedList(PCArgumentExpressions, (*Parser).parseArgumentExpression)
	p.parseExpected(ast.KindCloseParenToken)
	return result
}""", """func (p *Parser) parseArgumentList() *ast.NodeList {
	p.parseExpected(ast.KindOpenParenToken)
	result := p.parseArgumentExpressionsList()
	p.parseExpected(ast.KindCloseParenToken)
	return result
}

func (p *Parser) parseDelimitedListTail(kind ParsingContext, parseElement func(p *Parser) *ast.Node, pos int, savePC ParsingContexts, start int, afterElement bool, startPos int) *ast.NodeList {
	for {
		if afterElement {
			afterElement = false
			if p.isListTerminator(kind) {
				break
			}
			if p.token != ast.KindCommaToken && kind == PCEnumMembers {
				p.parseErrorAtCurrentToken(diagnostics.An_enum_member_name_must_be_followed_by_a_or)
			} else {
				p.parseExpected(ast.KindCommaToken)
			}
			if (kind == PCObjectLiteralMembers || kind == PCImportAttributes) && p.token == ast.KindSemicolonToken && !p.hasPrecedingLineBreak() {
				p.nextToken()
			}
			if startPos == p.nodePos() {
				p.nextToken()
			}
			continue
		}
		if p.isListElement(kind, false) {
			startPos = p.nodePos()
			var element *ast.Node
			switch kind {
			case PCTypeArguments:
				element = p.parseType()
			case PCArgumentExpressions:
				element = p.parseArgumentExpression()
			case PCObjectLiteralMembers:
				element = p.parseObjectLiteralElement()
			case PCArrayLiteralMembers:
				element = p.parseArgumentOrArrayLiteralElement()
			default:
				element = parseElement(p)
			}
			if element == nil {
				p.parsingContexts = savePC
				p.listStack = p.listStack[:start]
				return nil
			}
			p.listStack = append(p.listStack, element)
			if p.parseOptional(ast.KindCommaToken) {
				continue
			}
			afterElement = true
			continue
		}
		if p.isListTerminator(kind) {
			break
		}
		if p.abortParsingListOrMoveToNextToken(kind) {
			break
		}
	}
	p.parsingContexts = savePC
	return p.newNodeList(core.NewTextRange(pos, p.nodePos()), p.takeList(start))
}

func (p *Parser) parseArgumentExpressionsList() *ast.NodeList {
	pos := p.nodePos()
	if p.token == ast.KindCloseParenToken {
		return p.newNodeList(core.NewTextRange(pos, pos), nil)
	}
	savePC := p.parsingContexts
	p.parsingContexts |= 1 << PCArgumentExpressions
	start := len(p.listStack)
	for {
		tok := p.token
		if tok == ast.KindCloseParenToken {
			break
		}
		if tok == ast.KindIdentifier || tok == ast.KindStringLiteral || tok == ast.KindNumericLiteral ||
			tok == ast.KindOpenBraceToken || tok == ast.KindOpenBracketToken || tok == ast.KindOpenParenToken ||
			tok == ast.KindTrueKeyword || tok == ast.KindFalseKeyword || tok == ast.KindNullKeyword ||
			tok == ast.KindThisKeyword || tok == ast.KindNewKeyword || tok == ast.KindDotDotDotToken ||
			tok == ast.KindNoSubstitutionTemplateLiteral || tok == ast.KindTemplateHead ||
			tok == ast.KindAsyncKeyword || tok == ast.KindAwaitKeyword || tok == ast.KindMinusToken || tok == ast.KindExclamationToken {
			startPos := p.nodePos()
			saveCtx := p.contextFlags
			p.contextFlags &^= ast.NodeFlagsDisallowInContext | ast.NodeFlagsDecoratorContext
			var element *ast.Node
			if tok == ast.KindDotDotDotToken {
				element = p.parseSpreadElement()
			} else {
				element = p.parseAssignmentExpressionOrHigher()
			}
			p.contextFlags = saveCtx
			p.listStack = append(p.listStack, element)
			if p.token == ast.KindCommaToken {
				p.nextToken()
				continue
			}
			if p.token == ast.KindCloseParenToken {
				break
			}
			return p.parseDelimitedListTail(PCArgumentExpressions, (*Parser).parseArgumentExpression, pos, savePC, start, true, startPos)
		}
		return p.parseDelimitedListTail(PCArgumentExpressions, (*Parser).parseArgumentExpression, pos, savePC, start, false, 0)
	}
	p.parsingContexts = savePC
	return p.newNodeList(core.NewTextRange(pos, p.nodePos()), p.takeList(start))
}

func (p *Parser) parseTypeArgumentsList() *ast.NodeList {
	pos := p.nodePos()
	savePC := p.parsingContexts
	p.parsingContexts |= 1 << PCTypeArguments
	start := len(p.listStack)
	for {
		tok := p.token
		if tok == ast.KindGreaterThanToken || tok == ast.KindGreaterThanGreaterThanToken ||
			tok == ast.KindGreaterThanGreaterThanGreaterThanToken || tok == ast.KindGreaterThanEqualsToken {
			break
		}
		if tok == ast.KindIdentifier || tok == ast.KindStringKeyword || tok == ast.KindNumberKeyword ||
			tok == ast.KindBooleanKeyword || tok == ast.KindVoidKeyword || tok == ast.KindAnyKeyword ||
			tok == ast.KindUnknownKeyword || tok == ast.KindNeverKeyword || tok == ast.KindUndefinedKeyword ||
			tok == ast.KindNullKeyword || tok == ast.KindObjectKeyword || tok == ast.KindOpenBraceToken ||
			tok == ast.KindOpenBracketToken || tok == ast.KindOpenParenToken || tok == ast.KindStringLiteral ||
			tok == ast.KindNumericLiteral || tok == ast.KindTrueKeyword || tok == ast.KindFalseKeyword ||
			tok == ast.KindReadonlyKeyword || tok == ast.KindTypeOfKeyword || tok == ast.KindKeyOfKeyword ||
			tok == ast.KindNoSubstitutionTemplateLiteral || tok == ast.KindTemplateHead {
			element := p.parseType()
			p.listStack = append(p.listStack, element)
			if p.token == ast.KindCommaToken {
				p.nextToken()
				continue
			}
			break
		}
		return p.parseDelimitedListTail(PCTypeArguments, (*Parser).parseType, pos, savePC, start, false, 0)
	}
	p.parsingContexts = savePC
	return p.newNodeList(core.NewTextRange(pos, p.nodePos()), p.takeList(start))
}

func (p *Parser) parseObjectLiteralMembersList() *ast.NodeList {
	pos := p.nodePos()
	if p.token == ast.KindCloseBraceToken {
		return p.newNodeList(core.NewTextRange(pos, pos), nil)
	}
	savePC := p.parsingContexts
	p.parsingContexts |= 1 << PCObjectLiteralMembers
	start := len(p.listStack)
	for {
		tok := p.token
		if tok == ast.KindCloseBraceToken {
			break
		}
		if tok == ast.KindIdentifier || tok == ast.KindStringLiteral || tok == ast.KindNumericLiteral ||
			tok == ast.KindDotDotDotToken || tok == ast.KindOpenBracketToken ||
			tok >= ast.KindFirstKeyword && tok <= ast.KindLastKeyword {
			startPos := p.nodePos()
			element := p.parseObjectLiteralElement()
			p.listStack = append(p.listStack, element)
			if p.token == ast.KindCommaToken {
				p.nextToken()
				continue
			}
			if p.token == ast.KindCloseBraceToken {
				break
			}
			return p.parseDelimitedListTail(PCObjectLiteralMembers, (*Parser).parseObjectLiteralElement, pos, savePC, start, true, startPos)
		}
		return p.parseDelimitedListTail(PCObjectLiteralMembers, (*Parser).parseObjectLiteralElement, pos, savePC, start, false, 0)
	}
	p.parsingContexts = savePC
	return p.newNodeList(core.NewTextRange(pos, p.nodePos()), p.takeList(start))
}

func (p *Parser) parseArrayLiteralMembersList() *ast.NodeList {
	pos := p.nodePos()
	if p.token == ast.KindCloseBracketToken {
		return p.newNodeList(core.NewTextRange(pos, pos), nil)
	}
	savePC := p.parsingContexts
	p.parsingContexts |= 1 << PCArrayLiteralMembers
	start := len(p.listStack)
	for {
		tok := p.token
		if tok == ast.KindCloseBracketToken {
			break
		}
		if tok == ast.KindIdentifier || tok == ast.KindStringLiteral || tok == ast.KindNumericLiteral ||
			tok == ast.KindOpenBraceToken || tok == ast.KindOpenBracketToken || tok == ast.KindOpenParenToken ||
			tok == ast.KindTrueKeyword || tok == ast.KindFalseKeyword || tok == ast.KindNullKeyword ||
			tok == ast.KindThisKeyword || tok == ast.KindNewKeyword || tok == ast.KindDotDotDotToken ||
			tok == ast.KindNoSubstitutionTemplateLiteral || tok == ast.KindTemplateHead ||
			tok == ast.KindAsyncKeyword || tok == ast.KindAwaitKeyword || tok == ast.KindMinusToken || tok == ast.KindExclamationToken {
			startPos := p.nodePos()
			var element *ast.Node
			if tok == ast.KindDotDotDotToken {
				element = p.parseSpreadElement()
			} else {
				element = p.parseAssignmentExpressionOrHigher()
			}
			p.listStack = append(p.listStack, element)
			if p.token == ast.KindCommaToken {
				p.nextToken()
				continue
			}
			if p.token == ast.KindCloseBracketToken {
				break
			}
			return p.parseDelimitedListTail(PCArrayLiteralMembers, (*Parser).parseArgumentOrArrayLiteralElement, pos, savePC, start, true, startPos)
		}
		return p.parseDelimitedListTail(PCArrayLiteralMembers, (*Parser).parseArgumentOrArrayLiteralElement, pos, savePC, start, false, 0)
	}
	p.parsingContexts = savePC
	return p.newNodeList(core.NewTextRange(pos, p.nodePos()), p.takeList(start))
}""")
    p73.sub(
        "\t\treturn p.parseBracketedList(PCTypeArguments, (*Parser).parseType, ast.KindLessThanToken, ast.KindGreaterThanToken)\n",
        "\t\tif p.parseExpected(ast.KindLessThanToken) {\n\t\t\tresult := p.parseTypeArgumentsList()\n\t\t\tp.parseExpected(ast.KindGreaterThanToken)\n\t\t\treturn result\n\t\t}\n\t\treturn p.createMissingList()\n",
    )
    p73.sub(
        "\t\ttypeArguments := p.parseDelimitedList(PCTypeArguments, (*Parser).parseType)\n",
        "\t\ttypeArguments := p.parseTypeArgumentsList()\n",
    )
    p73.sub(
        "\telements := p.parseDelimitedList(PCArrayLiteralMembers, (*Parser).parseArgumentOrArrayLiteralElement)\n",
        "\telements := p.parseArrayLiteralMembersList()\n",
    )
    p73.sub(
        "\tproperties := p.parseDelimitedList(PCObjectLiteralMembers, (*Parser).parseObjectLiteralElement)\n",
        "\tproperties := p.parseObjectLiteralMembersList()\n",
    )
    p73.sub("""func (p *Parser) parseObjectLiteralElement() *ast.Node {
	pos := p.nodePos()
	jsdoc := p.jsdocScannerInfo()
	if p.parseOptional(ast.KindDotDotDotToken) {""", """func (p *Parser) parseObjectLiteralElement() *ast.Node {
	pos := p.nodePos()
	jsdoc := p.jsdocScannerInfo()
	if p.token == ast.KindIdentifier {
		name := p.parseIdentifierName()
		if p.token == ast.KindColonToken {
			p.nextToken()
			saveCtx := p.contextFlags
			p.contextFlags &^= ast.NodeFlagsDisallowInContext
			initializer := p.parseAssignmentExpressionOrHigher()
			p.contextFlags = saveCtx
			node := p.factory.NewPropertyAssignment(nil, name, nil, nil, initializer)
			name.Parent = node
			if initializer != nil {
				initializer.Parent = node
			}
			p.finishNodeNoAdopt(node, pos)
			p.withJSDoc(node, jsdoc)
			return node
		}
		if p.token == ast.KindCommaToken || p.token == ast.KindCloseBraceToken {
			node := p.factory.NewShorthandPropertyAssignment(nil, name, nil, nil, nil, nil)
			name.Parent = node
			p.finishNodeNoAdopt(node, pos)
			p.withJSDoc(node, jsdoc)
			return node
		}
		postfixToken := p.parseOptionalToken(ast.KindQuestionToken)
		if postfixToken == nil {
			postfixToken = p.parseOptionalToken(ast.KindExclamationToken)
		}
		if p.token == ast.KindOpenParenToken || p.token == ast.KindLessThanToken {
			return p.parseMethodDeclaration(pos, jsdoc, nil, nil, name, postfixToken, nil)
		}
		var node *ast.Node
		if p.token != ast.KindColonToken {
			equalsToken := p.parseOptionalToken(ast.KindEqualsToken)
			var initializer *ast.Expression
			if equalsToken != nil {
				initializer = p.doInContext(ast.NodeFlagsDisallowInContext, false, (*Parser).parseAssignmentExpressionOrHigher)
			}
			node = p.factory.NewShorthandPropertyAssignment(nil, name, postfixToken, nil, equalsToken, initializer)
			name.Parent = node
			if postfixToken != nil {
				postfixToken.Parent = node
			}
			if equalsToken != nil {
				equalsToken.Parent = node
			}
			if initializer != nil {
				initializer.Parent = node
			}
		} else {
			p.nextToken()
			initializer := p.doInContext(ast.NodeFlagsDisallowInContext, false, (*Parser).parseAssignmentExpressionOrHigher)
			node = p.factory.NewPropertyAssignment(nil, name, postfixToken, nil, initializer)
			name.Parent = node
			if postfixToken != nil {
				postfixToken.Parent = node
			}
			if initializer != nil {
				initializer.Parent = node
			}
		}
		p.finishNodeNoAdopt(node, pos)
		p.withJSDoc(node, jsdoc)
		return node
	}
	if p.parseOptional(ast.KindDotDotDotToken) {""")

    # Wave 71B-3: Eliminate 5 heap allocations (closure env + 4 boxed locals) on every checkObjectLiteral,
    # folding all 6 booleans into a single uint32 litFlags (no extra call or spilled flag locals).
    ch71.sub("""	patternWithComputedProperties := false
	hasComputedStringProperty := false
	hasComputedNumberProperty := false
	hasComputedSymbolProperty := false""", """	var litFlags uint32
	if contextualType == nil {
		litFlags |= 8
	}
	if inDestructuringPattern {
		litFlags |= 32
	}""")
    ch71.sub("""	offset := 0
	createObjectLiteralType := func() *Type {
		var indexInfos []*IndexInfo
		isReadonly := (hasComputedStringProperty || hasComputedNumberProperty || hasComputedSymbolProperty) && c.isConstContext(node)
		if hasComputedStringProperty {
			indexInfos = append(indexInfos, c.getObjectLiteralIndexInfo(isReadonly, propertiesArray[offset:], c.stringType))
		}
		if hasComputedNumberProperty {
			indexInfos = append(indexInfos, c.getObjectLiteralIndexInfo(isReadonly, propertiesArray[offset:], c.numberType))
		}
		if hasComputedSymbolProperty {
			indexInfos = append(indexInfos, c.getObjectLiteralIndexInfo(isReadonly, propertiesArray[offset:], c.esSymbolType))
		}
		result := c.newAnonymousType(node.Symbol(), propertiesTable, nil, nil, indexInfos)
		result.objectFlags |= objectFlags | ObjectFlagsObjectLiteral | ObjectFlagsContainsObjectOrArrayLiteral
		if contextualType == nil && ast.IsInJSFile(node) && !ast.IsInJsonFile(node) {
			result.objectFlags |= ObjectFlagsJSLiteral
		}
		if patternWithComputedProperties {
			result.objectFlags |= ObjectFlagsObjectLiteralPatternWithComputedProperties
		}
		if inDestructuringPattern {
			c.patternForType[result] = node
		}
		return result
	}""", "\toffset := 0")
    ch71.sub("""				spread = c.getSpreadType(spread, createObjectLiteralType(), node.Symbol(), objectFlags, inConstContext)
				propertiesArray = nil
				propertiesTable = ast.NewSymbolTable()
				hasComputedStringProperty = false
				hasComputedNumberProperty = false
				hasComputedSymbolProperty = false""", """				spread = c.getSpreadType(spread, c.finishObjectLiteralType(node, propertiesTable, propertiesArray[offset:], objectFlags, litFlags), node.Symbol(), objectFlags, inConstContext)
				propertiesArray = nil
				propertiesTable = ast.NewSymbolTable()
				litFlags &^= 7""")
    ch71.sub("""				if c.isTypeAssignableTo(computedNameType, c.numberType) {
					hasComputedNumberProperty = true
				} else if c.isTypeAssignableTo(computedNameType, c.esSymbolType) {
					hasComputedSymbolProperty = true
				} else {
					hasComputedStringProperty = true
				}
				if inDestructuringPattern {
					patternWithComputedProperties = true
				}""", """				if c.isTypeAssignableTo(computedNameType, c.numberType) {
					litFlags |= 2
				} else if c.isTypeAssignableTo(computedNameType, c.esSymbolType) {
					litFlags |= 4
				} else {
					litFlags |= 1
				}
				if inDestructuringPattern {
					litFlags |= 16
				}""")
    ch71.sub("""	if spread != c.emptyObjectType {
		if len(propertiesArray) > 0 {
			spread = c.getSpreadType(spread, createObjectLiteralType(), node.Symbol(), objectFlags, inConstContext)
			propertiesArray = nil
			propertiesTable = ast.NewSymbolTable()
			hasComputedStringProperty = false
			hasComputedNumberProperty = false
		}
		// remap the raw emptyObjectType fed in at the top into a fresh empty object literal type, unique to this use site
		return c.mapType(spread, func(t *Type) *Type {
			if t == c.emptyObjectType {
				return createObjectLiteralType()
			}
			return t
		})
	}
	return createObjectLiteralType()
}""", """	if spread != c.emptyObjectType {
		if len(propertiesArray) > 0 {
			spread = c.getSpreadType(spread, c.finishObjectLiteralType(node, propertiesTable, propertiesArray[offset:], objectFlags, litFlags), node.Symbol(), objectFlags, inConstContext)
			propertiesArray = nil
			propertiesTable = ast.NewSymbolTable()
			litFlags &^= 3
		}
		return c.mapType(spread, func(t *Type) *Type {
			if t == c.emptyObjectType {
				var tail []*ast.Symbol
				if offset < len(propertiesArray) {
					tail = propertiesArray[offset:]
				}
				return c.finishObjectLiteralType(node, propertiesTable, tail, objectFlags, litFlags)
			}
			return t
		})
	}
	return c.finishObjectLiteralType(node, propertiesTable, propertiesArray[offset:], objectFlags, litFlags)
}

func (c *Checker) finishObjectLiteralType(node *ast.Node, propertiesTable ast.SymbolTable, props []*ast.Symbol, objectFlags ObjectFlags, litFlags uint32) *Type {
	var indexInfos []*IndexInfo
	if litFlags&7 != 0 {
		isReadonly := c.isConstContext(node)
		if litFlags&1 != 0 {
			indexInfos = append(indexInfos, c.getObjectLiteralIndexInfo(isReadonly, props, c.stringType))
		}
		if litFlags&2 != 0 {
			indexInfos = append(indexInfos, c.getObjectLiteralIndexInfo(isReadonly, props, c.numberType))
		}
		if litFlags&4 != 0 {
			indexInfos = append(indexInfos, c.getObjectLiteralIndexInfo(isReadonly, props, c.esSymbolType))
		}
	}
	result := c.newAnonymousType(node.Symbol(), propertiesTable, nil, nil, indexInfos)
	result.objectFlags |= objectFlags | ObjectFlagsObjectLiteral | ObjectFlagsContainsObjectOrArrayLiteral
	if litFlags&8 != 0 && ast.IsInJSFile(node) && !ast.IsInJsonFile(node) {
		result.objectFlags |= ObjectFlagsJSLiteral
	}
	if litFlags&16 != 0 {
		result.objectFlags |= ObjectFlagsObjectLiteralPatternWithComputedProperties
	}
	if litFlags&32 != 0 {
		c.patternForType[result] = node
	}
	return result
}""")

    # Wave 75C: Relater.isRelatedToFlags (4 regs, tail-calls recursiveTypeRelatedTo & unionOrIntersectionRelatedTo)
    # + Relater.propertyRelatedToNoError (4 regs, direct getNonMissingTypeOfSymbol, zero error-path bloat).
    rel75 = files["checker/relater.go"]
    rel75.sub(
        "\tresult := r.isRelatedToEx(source, target, RecursionFlagsBoth, errorNode != nil /*reportErrors*/, headMessage, IntersectionStateNone)\n",
        "\tvar result Ternary\n\tif errorNode == nil {\n\t\tresult = r.isRelatedToFlags(source, target, uint32(RecursionFlagsBoth)<<8)\n\t} else {\n\t\tresult = r.isRelatedToEx(source, target, RecursionFlagsBoth, true, headMessage, IntersectionStateNone)\n\t}\n",
    )
    rel75.body("Relater.isRelatedToSimple", "\treturn r.isRelatedToFlags(source, target, uint32(RecursionFlagsBoth)<<8)")
    rel75.body("Relater.isRelatedToWorker", """\tflags := uint32(RecursionFlagsBoth) << 8
\tif reportErrors {
\t\tflags |= 1 << 16
\t}
\treturn r.isRelatedToFlags(source, target, flags)""")
    rel75.body("Relater.isRelatedTo", """\tflags := uint32(recursionFlags) << 8
\tif reportErrors {
\t\tflags |= 1 << 16
\t}
\treturn r.isRelatedToFlags(source, target, flags)""")
    rel75.sub(
        "related := r.isRelatedToEx(t, target, RecursionFlagsSource, reportErrors && i == len(sourceTypes)-1, nil /*headMessage*/, intersectionState)",
        "related := r.isRelatedToFlags(t, target, relPackFlags(RecursionFlagsSource, intersectionState, reportErrors && i == len(sourceTypes)-1))",
    )
    rel75.sub(
        "related := r.isRelatedToEx(sourceType, strippedTypes[i%len(strippedTypes)], RecursionFlagsBoth, false /*reportErrors*/, nil /*headMessage*/, intersectionState)",
        "related := r.isRelatedToFlags(sourceType, strippedTypes[i%len(strippedTypes)], uint32(intersectionState)|uint32(RecursionFlagsBoth)<<8)",
    )
    rel75.sub(
        "related := r.isRelatedToEx(sourceType, target, RecursionFlagsSource, reportErrors, nil /*headMessage*/, intersectionState)",
        "related := r.isRelatedToFlags(sourceType, target, relPackFlags(RecursionFlagsSource, intersectionState, reportErrors))",
    )
    rel75.sub(
        "related := r.isRelatedToEx(source, match, RecursionFlagsTarget, false /*reportErrors*/, nil /*headMessage*/, intersectionState)",
        "related := r.isRelatedToFlags(source, match, uint32(intersectionState)|uint32(RecursionFlagsTarget)<<8)",
    )
    rel75.sub(
        "related := r.isRelatedToEx(source, t, RecursionFlagsTarget, false /*reportErrors*/, nil /*headMessage*/, intersectionState)",
        "related := r.isRelatedToFlags(source, t, uint32(intersectionState)|uint32(RecursionFlagsTarget)<<8)",
    )
    rel75.sub(
        "related := r.isRelatedToEx(source, targetType, RecursionFlagsTarget, reportErrors /*headMessage*/, nil, intersectionState)",
        "related := r.isRelatedToFlags(source, targetType, relPackFlags(RecursionFlagsTarget, intersectionState, reportErrors))",
    )
    rel75.sub(
        "result = r.isRelatedToEx(constraint, target, RecursionFlagsSource, false /*reportErrors*/, nil /*headMessage*/, intersectionState)",
        "result = r.isRelatedToFlags(constraint, target, uint32(intersectionState)|uint32(RecursionFlagsSource)<<8)",
        2,
    )
    rel75.sub(
        "result = r.isRelatedToEx(source, constraint, RecursionFlagsTarget, reportErrors, nil /*headMessage*/, intersectionState)",
        "result = r.isRelatedToFlags(source, constraint, relPackFlags(RecursionFlagsTarget, intersectionState, reportErrors))",
    )
    rel75.sub(
        "result = r.isRelatedToEx(source, r.c.getTrueTypeFromConditionalType(target), RecursionFlagsTarget, false /*reportErrors*/, nil /*headMessage*/, intersectionState)",
        "result = r.isRelatedToFlags(source, r.c.getTrueTypeFromConditionalType(target), uint32(intersectionState)|uint32(RecursionFlagsTarget)<<8)",
    )
    rel75.sub(
        "result &= r.isRelatedToEx(source, r.c.getFalseTypeFromConditionalType(target), RecursionFlagsTarget, false /*reportErrors*/, nil /*headMessage*/, intersectionState)",
        "result &= r.isRelatedToFlags(source, r.c.getFalseTypeFromConditionalType(target), uint32(intersectionState)|uint32(RecursionFlagsTarget)<<8)",
    )
    rel75.sub(
        "result = r.isRelatedToEx(constraintWithThis, target, RecursionFlagsSource, reportErrors && constraint != r.c.unknownType && target.flags&source.flags&TypeFlagsTypeParameter == 0, nil /*headMessage*/, intersectionState)",
        "result = r.isRelatedToFlags(constraintWithThis, target, relPackFlags(RecursionFlagsSource, intersectionState, reportErrors && constraint != r.c.unknownType && target.flags&source.flags&TypeFlagsTypeParameter == 0))",
    )
    rel75.sub(
        "related = r.isRelatedToEx(s, t, RecursionFlagsBoth, reportErrors, nil /*headMessage*/, intersectionState)",
        "related = r.isRelatedToFlags(s, t, relPackFlags(RecursionFlagsBoth, intersectionState, reportErrors))",
        3,
    )
    rel75.sub(
        "related = r.isRelatedToEx(t, s, RecursionFlagsBoth, reportErrors, nil /*headMessage*/, intersectionState)",
        "related = r.isRelatedToFlags(t, s, relPackFlags(RecursionFlagsBoth, intersectionState, reportErrors))",
    )
    rel75.sub(
        "related &= r.isRelatedToEx(t, s, RecursionFlagsBoth, reportErrors, nil /*headMessage*/, intersectionState)",
        "related &= r.isRelatedToFlags(t, s, relPackFlags(RecursionFlagsBoth, intersectionState, reportErrors))",
    )
    rel75.sub(
        "related := r.isRelatedToEx(sourceType, targetCheckType, RecursionFlagsBoth, reportErrors, nil /*headMessage*/, intersectionState)",
        "related := r.isRelatedToFlags(sourceType, targetCheckType, relPackFlags(RecursionFlagsBoth, intersectionState, reportErrors))",
    )
    rel75.sub(
        "return r.isRelatedToEx(effectiveSource, effectiveTarget, RecursionFlagsBoth, reportErrors, nil /*headMessage*/, intersectionState)",
        "return r.isRelatedToFlags(effectiveSource, effectiveTarget, relPackFlags(RecursionFlagsBoth, intersectionState, reportErrors))",
    )
    rel75.sub(
        "related := r.isRelatedToEx(t, targetInfo.valueType, RecursionFlagsBoth, reportErrors, nil /*headMessage*/, intersectionState)",
        "related := r.isRelatedToFlags(t, targetInfo.valueType, relPackFlags(RecursionFlagsBoth, intersectionState, reportErrors))",
    )
    rel75.sub(
        "related := r.isRelatedToEx(sourceInfo.valueType, targetInfo.valueType, RecursionFlagsBoth, reportErrors, nil /*headMessage*/, intersectionState)",
        "related := r.isRelatedToFlags(sourceInfo.valueType, targetInfo.valueType, relPackFlags(RecursionFlagsBoth, intersectionState, reportErrors))",
    )
    rel75.sub(
        "related := r.propertyRelatedTo(source, target, sourceProp, tp, r.c.getNonMissingTypeOfSymbol, false, intersectionState, r.relation == r.c.comparableRelation)",
        "related := r.propertyRelatedToNoError(sourceProp, tp, propRelFlags(intersectionState, r.relation == r.c.comparableRelation))",
        2,
    )
    rel75.sub(
        "related := r.propertyRelatedTo(source, target, sp, tp, r.c.getNonMissingTypeOfSymbol, reportErrors, intersectionState, r.relation == r.c.comparableRelation)",
        "var related Ternary\n\t\t\t\t\t\tif !reportErrors {\n\t\t\t\t\t\t\trelated = r.propertyRelatedToNoError(sp, tp, propRelFlags(intersectionState, r.relation == r.c.comparableRelation))\n\t\t\t\t\t\t} else {\n\t\t\t\t\t\t\trelated = r.propertyRelatedTo(source, target, sp, tp, r.c.getNonMissingTypeOfSymbol, true, intersectionState, r.relation == r.c.comparableRelation)\n\t\t\t\t\t\t}",
        2,
    )
    rel75.sub(
        "related := r.propertyRelatedTo(source, target, sourceProp, targetProp, r.c.getNonMissingTypeOfSymbol, reportErrors, intersectionState, r.relation == r.c.comparableRelation)",
        "var related Ternary\n\t\t\t\tif !reportErrors {\n\t\t\t\t\trelated = r.propertyRelatedToNoError(sourceProp, targetProp, propRelFlags(intersectionState, r.relation == r.c.comparableRelation))\n\t\t\t\t} else {\n\t\t\t\t\trelated = r.propertyRelatedTo(source, target, sourceProp, targetProp, r.c.getNonMissingTypeOfSymbol, true, intersectionState, r.relation == r.c.comparableRelation)\n\t\t\t\t}",
    )
    rel75.text += """
func relPackFlags(rec RecursionFlags, is IntersectionState, rep bool) uint32 {
	f := uint32(is) | uint32(rec)<<8
	if rep {
		f |= 1 << 16
	}
	return f
}

func propRelFlags(is IntersectionState, skipOpt bool) uint32 {
	f := uint32(is)
	if skipOpt {
		f |= 1 << 8
	}
	return f
}

func (r *Relater) isRelatedToFlags(source *Type, target *Type, flags uint32) Ternary {
	if flags&(1<<16) != 0 {
		return r.isRelatedToEx(source, target, RecursionFlags((flags>>8)&0xff), true, nil, IntersectionState(flags&0xff))
	}
	if source == target {
		return TernaryTrue
	}
	if source.flags&TypeFlagsObject != 0 && target.flags&TypeFlagsPrimitive != 0 {
		if r.relation == r.c.comparableRelation && target.flags&TypeFlagsNever == 0 && r.c.isSimpleTypeRelatedTo(target, source, r.relation, nil) ||
			r.c.isSimpleTypeRelatedTo(source, target, r.relation, nil) {
			return TernaryTrue
		}
		return TernaryFalse
	}
	if target.flags&TypeFlagsTemplateLiteral != 0 && r.relation != r.c.identityRelation &&
		r.c.isDefinitelyNotRelatedToTemplateLiteral(source, target.AsTemplateLiteralType(), r.relation) {
		return TernaryFalse
	}
	if source.flags&(TypeFlagsFreshable|TypeFlagsUnionOrIntersection|TypeFlagsSubstitution|TypeFlagsSimplifiable) != 0 ||
		(source.objectFlags&ObjectFlagsReference != 0 &&
			(source.AsTypeReference().node != nil ||
				source.objectFlags&(ObjectFlagsIdenticalBaseTypeCalculated|ObjectFlagsHasIdenticalBaseType|ObjectFlagsTuple) != ObjectFlagsIdenticalBaseTypeCalculated)) {
		source = r.c.getNormalizedType(source, false /*writing*/)
	}
	if target.flags&(TypeFlagsFreshable|TypeFlagsUnionOrIntersection|TypeFlagsSubstitution|TypeFlagsSimplifiable) != 0 ||
		(target.objectFlags&ObjectFlagsReference != 0 &&
			(target.AsTypeReference().node != nil ||
				target.objectFlags&(ObjectFlagsIdenticalBaseTypeCalculated|ObjectFlagsHasIdenticalBaseType|ObjectFlagsTuple) != ObjectFlagsIdenticalBaseTypeCalculated)) {
		target = r.c.getNormalizedType(target, true /*writing*/)
	}
	if source == target {
		return TernaryTrue
	}
	if r.relation == r.c.identityRelation {
		if source.flags != target.flags {
			return TernaryFalse
		}
		if source.flags&TypeFlagsSingleton != 0 {
			return TernaryTrue
		}
		return r.recursiveTypeRelatedTo(source, target, flags&^0xff)
	}
	if source.flags&TypeFlagsTypeParameter != 0 && r.c.getConstraintOfType(source) == target {
		return TernaryTrue
	}
	if source.flags&TypeFlagsDefinitelyNonNullable != 0 && target.flags&TypeFlagsUnion != 0 {
		types := target.Types()
		var candidate *Type
		switch {
		case len(types) == 2 && types[0].flags&TypeFlagsNullable != 0:
			candidate = types[1]
		case len(types) == 3 && types[0].flags&TypeFlagsNullable != 0 && types[1].flags&TypeFlagsNullable != 0:
			candidate = types[2]
		}
		if candidate != nil && candidate.flags&TypeFlagsNullable == 0 {
			target = r.c.getNormalizedType(candidate, true /*writing*/)
			if source == target {
				return TernaryTrue
			}
		}
	}
	if r.relation == r.c.comparableRelation && target.flags&TypeFlagsNever == 0 && r.c.isSimpleTypeRelatedTo(target, source, r.relation, nil) {
		return TernaryTrue
	}
	if source.flags&^TypeFlagsStructuredOrInstantiable|target.flags&^(TypeFlagsStructuredOrInstantiable&^TypeFlagsUnion) != 0 {
		if r.c.isSimpleTypeRelatedToWorker(source, target, r.relation, nil) {
			return TernaryTrue
		}
	}
	if source.flags&TypeFlagsStructuredOrInstantiable != 0 || target.flags&TypeFlagsStructuredOrInstantiable != 0 {
		if flags&uint32(IntersectionStateTarget) == 0 && source.objectFlags&ObjectFlagsFreshLiteral != 0 && isObjectLiteralType(source) {
			if r.hasExcessProperties(source, target, false) {
				return TernaryFalse
			}
		}
		if target.weakState != 1 && flags&uint32(IntersectionStateTarget) == 0 &&
			target.flags&(TypeFlagsObject|TypeFlagsIntersection) != 0 &&
			source.flags&(TypeFlagsPrimitive|TypeFlagsObject|TypeFlagsIntersection) != 0 && source != r.c.globalObjectType &&
			(r.relation != r.c.comparableRelation || isUnitType(source)) &&
			r.c.isWeakType(target) && (len(r.c.getPropertiesOfType(source)) > 0 || r.c.typeHasCallOrConstructSignatures(source)) {
			if !r.c.hasCommonProperties(source, target, source.objectFlags&ObjectFlagsJsxAttributes != 0) {
				return TernaryFalse
			}
		}
		if source.flags&TypeFlagsUnion != 0 && len(source.Types()) < 4 && target.flags&TypeFlagsUnion == 0 ||
			target.flags&TypeFlagsUnion != 0 && len(target.Types()) < 4 && source.flags&TypeFlagsStructuredOrInstantiable == 0 {
			return r.unionOrIntersectionRelatedTo(source, target, false, IntersectionState(flags&0xff))
		}
		return r.recursiveTypeRelatedTo(source, target, flags)
	}
	return TernaryFalse
}

func (r *Relater) checkPropertyAccessibilityNoError(sourceProp *ast.Symbol, targetProp *ast.Symbol, sourcePropFlags ast.ModifierFlags, targetPropFlags ast.ModifierFlags) bool {
	if sourcePropFlags&ast.ModifierFlagsPrivate != 0 || targetPropFlags&ast.ModifierFlagsPrivate != 0 {
		return sourceProp.ValueDeclaration() == targetProp.ValueDeclaration()
	}
	if targetPropFlags&ast.ModifierFlagsProtected != 0 {
		return r.c.isValidOverrideOf(sourceProp, targetProp)
	}
	return sourcePropFlags&ast.ModifierFlagsProtected == 0
}

func (r *Relater) propertyRelatedToNoError(sourceProp *ast.Symbol, targetProp *ast.Symbol, flags uint32) Ternary {
	sourcePropFlags := accessibilityOf(sourceProp)
	targetPropFlags := accessibilityOf(targetProp)
	if (sourcePropFlags|targetPropFlags)&(ast.ModifierFlagsPrivate|ast.ModifierFlagsProtected) != 0 {
		if !r.checkPropertyAccessibilityNoError(sourceProp, targetProp, sourcePropFlags, targetPropFlags) {
			return TernaryFalse
		}
	}
	if r.relation == r.c.strictSubtypeRelation && r.c.isReadonlySymbol(sourceProp) && !r.c.isReadonlySymbol(targetProp) {
		return TernaryFalse
	}
	effectiveTarget := r.c.getNonMissingTypeOfSymbol(targetProp)
	if r.c.strictNullChecks && targetProp.CheckFlags()&ast.CheckFlagsPartial != 0 {
		effectiveTarget = r.c.getOptionalType(effectiveTarget, false)
	}
	var related Ternary
	if effectiveTarget.flags&core.IfElse(r.relation == r.c.strictSubtypeRelation, TypeFlagsAny, TypeFlagsAnyOrUnknown) != 0 {
		related = TernaryTrue
	} else {
		effectiveSource := r.c.getNonMissingTypeOfSymbol(sourceProp)
		related = r.isRelatedToFlags(effectiveSource, effectiveTarget, uint32(flags&0xff)|uint32(RecursionFlagsBoth)<<8)
		if related == TernaryFalse {
			return TernaryFalse
		}
	}
	if flags&(1<<8) == 0 && sourceProp.Flags()&ast.SymbolFlagsOptional != 0 && targetProp.Flags()&ast.SymbolFlagsClassMember != 0 && targetProp.Flags()&ast.SymbolFlagsOptional == 0 {
		return TernaryFalse
	}
	return related
}
"""

    # Wave 75D: Bare fast-return getRegularTypeOfObjectLiteral + lazy SymbolTable reuse (zero ObjectType struct bloat).
    ch75 = files["checker/checker.go"]
    ch75.body("Checker.getRegularTypeOfObjectLiteral", """\tif t.objectFlags&ObjectFlagsFreshLiteral == 0 || !isObjectLiteralType(t) {
\t\treturn t
\t}
\treturn c.getRegularTypeOfObjectLiteralSlow(t)""")
    ch75.text += """
func (c *Checker) getRegularTypeOfObjectLiteralSlow(t *Type) *Type {
	key := CachedTypeKey{kind: CachedTypeKindRegularObjectLiteral, typeId: t.id}
	if cached := c.getCachedType(key); cached != nil {
		return cached
	}
	resolved := c.resolveStructuredTypeMembers(t)
	props := resolved.getProperties()
	var members ast.SymbolTable
	for i, property := range props {
		original := c.getTypeOfSymbol(property)
		updated := original
		if original.objectFlags&ObjectFlagsFreshLiteral != 0 && isObjectLiteralType(original) {
			updated = c.getRegularTypeOfObjectLiteralSlow(original)
		}
		if updated != original {
			if members == nil {
				members = ast.NewSymbolTableWithCapacity(len(props))
				for j := range i {
					p := props[j]
					members.Set(p.Name(), p)
				}
			}
			property = c.createSymbolWithType(property, updated)
			members.Set(property.Name(), property)
		} else if members != nil {
			members.Set(property.Name(), property)
		}
	}
	if members == nil {
		if m := resolved.members; m != nil && m.Len() == len(props) {
			members = m
		} else {
			members = ast.NewSymbolTableWithCapacity(len(props))
			for _, p := range props {
				members.Set(p.Name(), p)
			}
		}
	}
	regular := c.newAnonymousType(t.symbol, members, resolved.CallSignatures(), resolved.ConstructSignatures(), resolved.getIndexInfos())
	regular.flags = resolved.flags
	regular.objectFlags |= resolved.objectFlags & ^ObjectFlagsFreshLiteral
	c.setCachedType(key, regular)
	return regular
}
"""

    # Wave 75E: checkObjectLiteral single pre-pass (hasSpread + hasComputed), pre-sized propertiesTable,
    # and skip propertiesArray slice allocations on non-spread, non-computed object literals (~95%).
    ch75.sub("""\tvar allPropertiesTable ast.SymbolTable
\tif c.strictNullChecks && slices.ContainsFunc(node.Properties(), ast.IsSpreadAssignment) {
\t\tallPropertiesTable = ast.NewSymbolTable()
\t}
\tpropertiesTable := ast.NewSymbolTable()""", """\tnodeProps := node.Properties()
\thasSpread := false
\thasComputed := false
\tfor _, elem := range nodeProps {
\t\tif elem.Kind == ast.KindSpreadAssignment {
\t\t\thasSpread = true
\t\t} else if elem.Name() != nil && elem.Name().Kind == ast.KindComputedPropertyName {
\t\t\thasComputed = true
\t\t}
\t}
\tvar allPropertiesTable ast.SymbolTable
\tif c.strictNullChecks && hasSpread {
\t\tallPropertiesTable = ast.NewSymbolTable()
\t}
\tvar propertiesTable ast.SymbolTable
\tif !hasSpread && len(nodeProps) > 2 {
\t\tpropertiesTable = ast.NewSymbolTableWithCapacity(len(nodeProps))
\t} else {
\t\tpropertiesTable = ast.NewSymbolTable()
\t}""")
    ch75.sub("""\tfor _, elem := range node.Properties() {
\t\tif elem.Name() != nil && ast.IsComputedPropertyName(elem.Name()) {
\t\t\tc.checkComputedPropertyName(elem.Name())
\t\t}
\t}""", """\tif hasComputed {
\t\tfor _, elem := range nodeProps {
\t\t\tif elem.Name() != nil && elem.Name().Kind == ast.KindComputedPropertyName {
\t\t\t\tc.checkComputedPropertyName(elem.Name())
\t\t\t}
\t\t}
\t}""")
    ch75.sub(
        "\t\tpropertiesArray = append(propertiesArray, member)\n",
        "\t\tif hasSpread || hasComputed {\n\t\t\tpropertiesArray = append(propertiesArray, member)\n\t\t}\n",
    )

    # Wave 75F: Bare zero-push Checker.getTypeAtFlowNode entry loop -> tail-call getTypeAtFlowNodeWorker.
    fl75 = files["checker/flow.go"]
    fl75.sub(
        "func (c *Checker) getTypeAtFlowNode(f *FlowState, flow *ast.FlowNode) FlowType {\n",
        """func (c *Checker) getTypeAtFlowNode(f *FlowState, flow *ast.FlowNode) FlowType {
	if f.depth == 2000 {
		return c.getTypeAtFlowNodeDepthLimitSlow(f)
	}
	nonAuto := f.declaredType != c.autoType && f.declaredType != c.autoArrayType
	for {
		flags := flow.Flags
		if flags&ast.FlowFlagsShared != 0 {
			return c.getTypeAtFlowNodeWorker(f, flow)
		}
		if f.refBlockMask != 0 && flow.Reach&f.refBlockMask == 0 && flow.Start != nil && flow != flow.Start {
			flow = flow.Start
			flags = flow.Flags
		}
		if flags&ast.FlowFlagsStart != 0 {
			if flow.Node == nil || flow.Node == f.flowContainer {
				return FlowType{t: f.initialType}
			}
			return c.getTypeAtFlowNodeWorker(f, flow)
		}
		if flags&ast.FlowFlagsArrayMutation != 0 && nonAuto {
			flow = flow.Antecedent
			continue
		}
		if flags&ast.FlowFlagsBranchLabel != 0 && len(f.reduceLabels) == 0 && flow.Antecedents.Next == nil {
			flow = flow.Antecedents.Flow
			continue
		}
		if flags&ast.FlowFlagsLoopLabel != 0 && flow.Antecedents.Next == nil {
			flow = flow.Antecedents.Flow
			continue
		}
		return c.getTypeAtFlowNodeWorker(f, flow)
	}
}

func (c *Checker) getTypeAtFlowNodeWorker(f *FlowState, flow *ast.FlowNode) FlowType {
""",
    )

    # Wave 75G: Pack checkPropertyAccessExpressionOrQualifiedName to 6 regs (bare tail-call checkMemberMiss).
    ch75.sub(
        "\treturn c.checkPropertyAccessExpressionOrQualifiedName(node, left, leftType, node.AsQualifiedName().Right, checkMode, false)\n",
        "\treturn c.checkPropertyAccessExpressionOrQualifiedName(node, left, leftType, node.AsQualifiedName().Right, uint32(checkMode))\n",
    )
    ch75.sub(
        "\treturn c.checkPropertyAccessExpressionOrQualifiedName(node, expr, c.checkNonNullExpression(expr), node.AsPropertyAccessExpression().Name(), checkMode, writeOnly)\n",
        "\tmodeFlags := uint32(checkMode)\n\tif writeOnly {\n\t\tmodeFlags |= 1 << 16\n\t}\n\treturn c.checkPropertyAccessExpressionOrQualifiedName(node, expr, c.checkNonNullExpression(expr), node.AsPropertyAccessExpression().Name(), modeFlags)\n",
    )
    ch75.sub(
        "\treturn c.propagateOptionalTypeMarker(c.checkPropertyAccessExpressionOrQualifiedName(node, node.Expression(), c.checkNonNullType(nonOptionalType, node.Expression()), node.Name(), checkMode, false), node, nonOptionalType != leftType)\n",
        "\treturn c.propagateOptionalTypeMarker(c.checkPropertyAccessExpressionOrQualifiedName(node, node.Expression(), c.checkNonNullType(nonOptionalType, node.Expression()), node.Name(), uint32(checkMode)), node, nonOptionalType != leftType)\n",
    )

    # Wave 78D: Cluster hot scalar/pointer fields into the first 2-3 cache lines of Checker (offsets < 128 use disp8)
    # and sink the large inline arrays to the tail of Checker.
    def reorder_checker_struct(text):
        marker = "type Checker struct {\n"
        start = text.index(marker) + len(marker)
        end = text.index("\n}\n", start) + 1
        lines = text[start:end].splitlines(keepends=True)
        hot_order = [
            "answers", "currentNode", "reliabilityFlags",
            "TypeCount", "SymbolCount", "SignatureCount", "TotalInstantiationCount", "instantiationCount",
            "strictNullChecks", "strictFunctionTypes", "strictBindCallApply", "exactOptionalPropertyTypes",
            "noImplicitAny", "noImplicitThis", "useUnknownInCatchVariables", "strictBuiltinIteratorReturn",
            "anyType", "errorType", "unknownType", "undefinedType", "nullType", "neverType",
            "voidType", "stringType", "numberType", "booleanType", "emptyObjectType",
            "silentNeverType", "wildcardType", "autoType", "optionalType", "missingType",
            "subtypeRelation", "strictSubtypeRelation", "assignableRelation", "comparableRelation", "identityRelation",
            "freeRelater", "freeFlowState", "freeCallState", "freeinferenceState", "freeTypeSets",
            "mergedFilterPtr", "nameResolver", "contextualReads",
            "activeMapperCount", "activeMapperMask", "instantiationDepth",
            "reports", "circularities", "contextualReferences",
            "contextualBindingPatterns", "flowLoopStack", "resolvingObjectTypeStack", "partialStack",
            "valueSymbolLinks", "symbolNodeLinks", "typeNodeLinks", "nodeLinks", "signatureLinks",
            "memos",
        ]
        cold_tail = {
            "instantiationStack", "mergedFilterBuf",
            "activeMappers", "activeTypeMappersCaches", "activeTypeIdCaches",
        }
        hot_map = {}
        cold_lines = []
        mid_lines = []
        for ln in lines:
            stripped = ln.strip()
            fname = stripped.split()[0] if stripped and not stripped.startswith("//") else ""
            if fname in hot_order and fname not in hot_map:
                hot_map[fname] = ln
            elif fname in cold_tail:
                cold_lines.append(ln)
            else:
                mid_lines.append(ln)
        reordered = [hot_map[k] for k in hot_order if k in hot_map] + mid_lines + cold_lines
        return text[:start] + "".join(reordered) + text[end:]

    ch75.text = reorder_checker_struct(ch75.text)

    # Wave 79A: Avoid allocating structuredTypeExtra when all three slices are empty non-nil slices.
    ch75.sub(
        "if data.extra == nil && callSignatures == nil && constructSignatures == nil && indexInfos == nil {",
        "if data.extra == nil && len(callSignatures) == 0 && len(constructSignatures) == 0 && len(indexInfos) == 0 {",
    )

    # Wave 79B: Syntactic variable-free type node helper for instantiateSymbol (catches string | undefined, etc.).
    ch75.text += """
func isVariableFreeTypeNode(tn *ast.Node, depth int) bool {
	switch tn.Kind {
	case ast.KindAnyKeyword, ast.KindUnknownKeyword, ast.KindStringKeyword, ast.KindNumberKeyword,
		ast.KindBigIntKeyword, ast.KindBooleanKeyword, ast.KindSymbolKeyword, ast.KindObjectKeyword,
		ast.KindVoidKeyword, ast.KindUndefinedKeyword, ast.KindNeverKeyword, ast.KindLiteralType:
		return true
	case ast.KindParenthesizedType, ast.KindOptionalType:
		return depth < 2 && isVariableFreeTypeNode(tn.Type(), depth+1)
	case ast.KindArrayType:
		return depth < 2 && isVariableFreeTypeNode(tn.AsArrayTypeNode().ElementType, depth+1)
	case ast.KindUnionType:
		if depth >= 2 {
			return false
		}
		nodes := tn.AsUnionTypeNode().Types.Nodes
		if len(nodes) > 16 {
			return false
		}
		for _, el := range nodes {
			if !isVariableFreeTypeNode(el, depth+1) {
				return false
			}
		}
		return true
	case ast.KindIntersectionType:
		if depth >= 2 {
			return false
		}
		nodes := tn.AsIntersectionTypeNode().Types.Nodes
		if len(nodes) > 16 {
			return false
		}
		for _, el := range nodes {
			if !isVariableFreeTypeNode(el, depth+1) {
				return false
			}
		}
		return true
	case ast.KindTupleType:
		if depth >= 2 {
			return false
		}
		nodes := tn.AsTupleTypeNode().Elements.Nodes
		if len(nodes) > 8 {
			return false
		}
		for _, el := range nodes {
			if el.Kind == ast.KindNamedTupleMember {
				el = el.Type()
			}
			if !isVariableFreeTypeNode(el, depth+1) {
				return false
			}
		}
		return true
	}
	return false
}
"""

    # Wave 79D: cloneInferredPartOfInfos helper for pooled returnContext inferences.
    files["checker/inference.go"].sub(
        "func (c *Checker) cloneInferredPartOfContext(n *InferenceContext) *InferenceContext {\n",
        """func (c *Checker) cloneInferredPartOfContext(n *InferenceContext) *InferenceContext {
	return c.cloneInferredPartOfInfos(n.inferences, n.signature, n.flags, n.compareTypes)
}

func (c *Checker) cloneInferredPartOfInfos(infs []*InferenceInfo, sig *Signature, flags InferenceFlags, compareTypes TypeComparer) *InferenceContext {
	count := 0
	for _, info := range infs {
		if hasInferenceCandidates(info) {
			count++
		}
	}
	if count == 0 {
		return nil
	}
	if count == len(infs) {
		return c.cloneInferenceInfos(infs, sig, flags, compareTypes)
	}
	buf := make([]InferenceInfo, count)
	ptrs := make([]*InferenceInfo, count)
	j := 0
	for _, info := range infs {
		if hasInferenceCandidates(info) {
			buf[j] = InferenceInfo{
				typeParameter:    info.typeParameter,
				candidates:       slices.Clone(info.candidates),
				contraCandidates: slices.Clone(info.contraCandidates),
				inferredType:     info.inferredType,
				priority:         info.priority,
				topLevel:         info.topLevel,
				isFixed:          info.isFixed,
				impliedArity:     info.impliedArity,
			}
			ptrs[j] = &buf[j]
			j++
		}
	}
	return c.newInferenceContextWorker(ptrs, sig, flags, compareTypes)
}

func (c *Checker) _unusedCloneInferredPartOfContext(n *InferenceContext) *InferenceContext {
""",
    )

    # Wave 81B + 82A: Outline cold alias != nil path and avoid redundant variablesOf/variablesOfMapper calls in instantiateTypeNowBody.
    ch75.sub("""	if alias == nil && c.variablesOf(t)&variablesKept != 0 && t.variables&variablesOfMapper(m)&variableBits == 0 {
		return t
	}
	index := c.findActiveMapper(m)
	var key CacheHashKey
	if index == -1 {
		// A newly pushed mapper has an empty cache, and the result is not cached below.
		c.pushActiveMapper(m)
	} else if alias == nil {
		if c.activeTypeIdCaches[index].count != 0 {
			if cachedType, ok := c.activeTypeIdCaches[index].get(t.id); ok {
				return cachedType
			}
		}
	} else {
		key = getActiveMapperCacheKey(t, alias)
		if c.activeTypeMappersCaches[index].count != 0 {
			if cachedType, ok := c.activeTypeMappersCaches[index].get(key); ok {
				return cachedType
			}
		}
	}
	c.TotalInstantiationCount++
	c.instantiationCount++
	c.instantiationStack[c.instantiationDepth] = t
	c.instantiationDepth++
	if c.instantiationDepth > c.deepestInstantiation {
		c.deepestInstantiation = c.instantiationDepth
	}
	result := c.instantiateTypeWorker(t, m, alias)
	if alias == nil && result == t && c.variablesOf(t) != 0 && t.variables&variablesOfMapper(m)&variableBits == 0 {
		t.variables |= variablesKept
	}
	if index == -1 {
		c.popActiveMapper()
	} else if alias == nil {
		c.activeTypeIdCaches[index].set(t.id, result)
	} else {
		c.activeTypeMappersCaches[index].set(key, result)
	}
	c.instantiationDepth--
	return result""", """	if alias != nil {
		return c.instantiateTypeNowAliasSlow(t, m, alias)
	}
	if t.variables&variablesSeen == 0 || m.variables == 0 {
		if c.variablesOf(t)&variablesKept != 0 && t.variables&variablesOfMapper(m)&variableBits == 0 {
			return t
		}
	}
	index := c.findActiveMapper(m)
	if index == -1 {
		c.pushActiveMapper(m)
	} else if c.activeTypeIdCaches[index].count != 0 {
		if cachedType := c.activeTypeIdCaches[index].get(t.id); cachedType != nil {
			return cachedType
		}
	}
	c.TotalInstantiationCount++
	c.instantiationCount++
	c.instantiationStack[c.instantiationDepth] = t
	c.instantiationDepth++
	if c.instantiationDepth > c.deepestInstantiation {
		c.deepestInstantiation = c.instantiationDepth
	}
	result := c.instantiateTypeWorker(t, m, nil)
	if result == t && c.variablesOf(t) != 0 && t.variables&variablesOfMapper(m)&variableBits == 0 {
		t.variables |= variablesKept
	}
	if index == -1 {
		c.popActiveMapper()
	} else {
		c.activeTypeIdCaches[index].set(t.id, result)
	}
	c.instantiationDepth--
	return result
}

func (c *Checker) instantiateTypeNowAliasSlow(t *Type, m *TypeMapper, alias *TypeAlias) *Type {
	index := c.findActiveMapper(m)
	var key CacheHashKey
	if index == -1 {
		c.pushActiveMapper(m)
	} else {
		key = getActiveMapperCacheKey(t, alias)
		if c.activeTypeMappersCaches[index].count != 0 {
			if cachedType, ok := c.activeTypeMappersCaches[index].get(key); ok {
				return cachedType
			}
		}
	}
	c.TotalInstantiationCount++
	c.instantiationCount++
	c.instantiationStack[c.instantiationDepth] = t
	c.instantiationDepth++
	if c.instantiationDepth > c.deepestInstantiation {
		c.deepestInstantiation = c.instantiationDepth
	}
	result := c.instantiateTypeWorker(t, m, alias)
	if index == -1 {
		c.popActiveMapper()
	} else {
		c.activeTypeMappersCaches[index].set(key, result)
	}
	c.instantiationDepth--
	return result""")

    # Wave 81E-1: De-spill Checker.checkIdentifierWorker (75sp -> ~10sp on hot non-flow path).
    ch75.sub("""	if !typeIsAutomatic && !c.flowAnalysisDisabled && node.AsIdentifier().FlowNode == nil {
		return t
	}
	isParameter := !isAlias && (declaration.Kind == ast.KindParameter || (declaration.Kind == ast.KindBindingElement && ast.GetRootDeclaration(declaration).Kind == ast.KindParameter))
	flowContainer := c.getControlFlowContainer(node)
	declarationContainer := flowContainer
	if localOrExportSymbol.Flags()&ast.SymbolFlagsVariable != 0 {
		if !(declaration.Kind == ast.KindParameter && declaration.Parent == flowContainer) &&
			!(declaration.Kind == ast.KindVariableDeclaration && declaration.Parent != nil && declaration.Parent.Parent != nil && declaration.Parent.Parent.Parent == flowContainer) {
			declarationContainer = c.getControlFlowContainer(declaration)
		}
	}
	isOuterVariable := flowContainer != declarationContainer
	isAutomaticTypeInNonNull := typeIsAutomatic && node.Parent.Kind == ast.KindNonNullExpression
	for flowContainer != declarationContainer &&
		(ast.IsFunctionExpressionOrArrowFunction(flowContainer) || ast.IsObjectLiteralOrClassExpressionMethodOrAccessor(flowContainer)) &&
		(c.isConstantVariable(localOrExportSymbol) && t != c.autoArrayType || c.isParameterOrMutableLocalVariable(localOrExportSymbol) && c.isPastLastAssignment(localOrExportSymbol, node)) {
		flowContainer = c.getControlFlowContainer(flowContainer)
	}
	assumeInitialized := isParameter || isAlias
	if !assumeInitialized && isOuterVariable {
		isNeverInitialized := immediateDeclaration != nil && ast.IsVariableDeclaration(immediateDeclaration) && !ast.IsForInOrOfStatement(immediateDeclaration.Parent.Parent) &&
			immediateDeclaration.Initializer() == nil && immediateDeclaration.AsVariableDeclaration().ExclamationToken == nil &&
			c.isMutableLocalVariableDeclaration(immediateDeclaration) && !c.isSymbolAssignedDefinitely(symbol)
		assumeInitialized = !isNeverInitialized
	}
	if !assumeInitialized {
		assumeInitialized = (node.Parent != nil && node.Parent.Parent != nil && ast.IsSpreadAssignment(node.Parent) && c.isDestructuringAssignmentTarget(node.Parent.Parent)) ||
			symbol.Flags()&ast.SymbolFlagsModuleExports != 0 ||
			c.isSameScopedBindingElement(node, declaration) ||
			!typeIsAutomatic && (!c.strictNullChecks || t.flags&(TypeFlagsAnyOrUnknown|TypeFlagsVoid) != 0 || IsInTypeQuery(node) || c.isInAmbientOrTypeNode(node) || node.Parent.Kind == ast.KindExportSpecifier) ||
			ast.IsNonNullExpression(node.Parent) ||
			ast.IsVariableDeclaration(declaration) && declaration.AsVariableDeclaration().ExclamationToken != nil ||
			declaration.Flags&ast.NodeFlagsAmbient != 0
	}
	var initialType *Type
	switch {
	case isAutomaticTypeInNonNull:
		initialType = c.undefinedType
	case assumeInitialized && isParameter:
		initialType = c.removeOptionalityFromDeclaredType(t, declaration)
	case assumeInitialized:
		initialType = t
	case typeIsAutomatic:
		initialType = c.undefinedType
	default:
		initialType = c.getOptionalType(t, false /*isProperty*/)
	}
	var flowType *Type
	if isAutomaticTypeInNonNull {
		flowType = c.GetNonNullableType(c.getFlowTypeOfReferenceEx(node, t, initialType, flowContainer, nil))
	} else {
		flowType = c.getFlowTypeOfReferenceEx(node, t, initialType, flowContainer, nil)
	}
	// A variable is considered uninitialized when it is possible to analyze the entire control flow graph
	// from declaration to use, and when the variable's declared type doesn't include undefined but the
	// control flow based type does include undefined.
	isEvolving := false
	if typeIsAutomatic {
		isEvolving = c.isEvolvingArrayOperationTarget(node)
	} else if node.Parent != nil && (node.Parent.Kind == ast.KindElementAccessExpression || node.Parent.Kind == ast.KindParenthesizedExpression) {
		c.isEvolvingArrayOperationTarget(node)
	}
	if !isEvolving && typeIsAutomatic {
		if flowType == c.autoType || flowType == c.autoArrayType {
			if c.noImplicitAny {
				c.error(ast.GetNameOfDeclaration(declaration), diagnostics.Variable_0_implicitly_has_type_1_in_some_locations_where_its_type_cannot_be_determined, c.symbolToString(symbol), c.TypeToString(flowType))
				c.error(node, diagnostics.Variable_0_implicitly_has_an_1_type, c.symbolToString(symbol), c.TypeToString(flowType))
			}
			return c.convertAutoToAny(flowType)
		}
	} else if !assumeInitialized && !c.containsUndefinedType(t) && c.containsUndefinedType(flowType) {
		c.error(node, diagnostics.Variable_0_is_used_before_being_assigned, c.symbolToString(symbol))
		// Return the declared type to reduce follow-on errors
		return t
	}
	if assignmentKind != AssignmentKindNone {
		// Identifier is target of a compound assignment
		return c.getBaseTypeOfLiteralType(flowType)
	}
	return flowType
}""", """	if !typeIsAutomatic && !c.flowAnalysisDisabled && node.AsIdentifier().FlowNode == nil {
		return t
	}
	var flags uint32
	if typeIsAutomatic {
		flags |= 1
	}
	if isAlias {
		flags |= 2
	}
	if assignmentKind != AssignmentKindNone {
		flags |= 4
	}
	return c.checkIdentifierFlowSlow(node, symbol, localOrExportSymbol, declaration, immediateDeclaration, t, flags)
}

func (c *Checker) checkIdentifierFlowSlow(node *ast.Node, symbol *ast.Symbol, localOrExportSymbol *ast.Symbol, declaration *ast.Node, immediateDeclaration *ast.Node, t *Type, flags uint32) *Type {
	typeIsAutomatic := flags&1 != 0
	isAlias := flags&2 != 0
	hasAssignment := flags&4 != 0
	isParameter := !isAlias && (declaration.Kind == ast.KindParameter || (declaration.Kind == ast.KindBindingElement && ast.GetRootDeclaration(declaration).Kind == ast.KindParameter))
	flowContainer := c.getControlFlowContainer(node)
	declarationContainer := flowContainer
	if localOrExportSymbol.Flags()&ast.SymbolFlagsVariable != 0 {
		if !(declaration.Kind == ast.KindParameter && declaration.Parent == flowContainer) &&
			!(declaration.Kind == ast.KindVariableDeclaration && declaration.Parent != nil && declaration.Parent.Parent != nil && declaration.Parent.Parent.Parent == flowContainer) {
			declarationContainer = c.getControlFlowContainer(declaration)
		}
	}
	isOuterVariable := flowContainer != declarationContainer
	isAutomaticTypeInNonNull := typeIsAutomatic && node.Parent.Kind == ast.KindNonNullExpression
	for flowContainer != declarationContainer &&
		(ast.IsFunctionExpressionOrArrowFunction(flowContainer) || ast.IsObjectLiteralOrClassExpressionMethodOrAccessor(flowContainer)) &&
		(c.isConstantVariable(localOrExportSymbol) && t != c.autoArrayType || c.isParameterOrMutableLocalVariable(localOrExportSymbol) && c.isPastLastAssignment(localOrExportSymbol, node)) {
		flowContainer = c.getControlFlowContainer(flowContainer)
	}
	assumeInitialized := isParameter || isAlias
	if !assumeInitialized && isOuterVariable {
		isNeverInitialized := immediateDeclaration != nil && ast.IsVariableDeclaration(immediateDeclaration) && !ast.IsForInOrOfStatement(immediateDeclaration.Parent.Parent) &&
			immediateDeclaration.Initializer() == nil && immediateDeclaration.AsVariableDeclaration().ExclamationToken == nil &&
			c.isMutableLocalVariableDeclaration(immediateDeclaration) && !c.isSymbolAssignedDefinitely(symbol)
		assumeInitialized = !isNeverInitialized
	}
	if !assumeInitialized {
		assumeInitialized = (node.Parent != nil && node.Parent.Parent != nil && ast.IsSpreadAssignment(node.Parent) && c.isDestructuringAssignmentTarget(node.Parent.Parent)) ||
			symbol.Flags()&ast.SymbolFlagsModuleExports != 0 ||
			c.isSameScopedBindingElement(node, declaration) ||
			!typeIsAutomatic && (!c.strictNullChecks || t.flags&(TypeFlagsAnyOrUnknown|TypeFlagsVoid) != 0 || IsInTypeQuery(node) || c.isInAmbientOrTypeNode(node) || node.Parent.Kind == ast.KindExportSpecifier) ||
			ast.IsNonNullExpression(node.Parent) ||
			ast.IsVariableDeclaration(declaration) && declaration.AsVariableDeclaration().ExclamationToken != nil ||
			declaration.Flags&ast.NodeFlagsAmbient != 0
	}
	var initialType *Type
	switch {
	case isAutomaticTypeInNonNull:
		initialType = c.undefinedType
	case assumeInitialized && isParameter:
		initialType = c.removeOptionalityFromDeclaredType(t, declaration)
	case assumeInitialized:
		initialType = t
	case typeIsAutomatic:
		initialType = c.undefinedType
	default:
		initialType = c.getOptionalType(t, false /*isProperty*/)
	}
	var flowType *Type
	if isAutomaticTypeInNonNull {
		flowType = c.GetNonNullableType(c.getFlowTypeOfReferenceEx(node, t, initialType, flowContainer, nil))
	} else {
		flowType = c.getFlowTypeOfReferenceEx(node, t, initialType, flowContainer, nil)
	}
	isEvolving := false
	if typeIsAutomatic {
		isEvolving = c.isEvolvingArrayOperationTarget(node)
	} else if node.Parent != nil && (node.Parent.Kind == ast.KindElementAccessExpression || node.Parent.Kind == ast.KindParenthesizedExpression) {
		c.isEvolvingArrayOperationTarget(node)
	}
	if !isEvolving && typeIsAutomatic {
		if flowType == c.autoType || flowType == c.autoArrayType {
			if c.noImplicitAny {
				c.error(ast.GetNameOfDeclaration(declaration), diagnostics.Variable_0_implicitly_has_type_1_in_some_locations_where_its_type_cannot_be_determined, c.symbolToString(symbol), c.TypeToString(flowType))
				c.error(node, diagnostics.Variable_0_implicitly_has_an_1_type, c.symbolToString(symbol), c.TypeToString(flowType))
			}
			return c.convertAutoToAny(flowType)
		}
	} else if !assumeInitialized && !c.containsUndefinedType(t) && c.containsUndefinedType(flowType) {
		c.error(node, diagnostics.Variable_0_is_used_before_being_assigned, c.symbolToString(symbol))
		return t
	}
	if hasAssignment {
		return c.getBaseTypeOfLiteralType(flowType)
	}
	return flowType
}""")

    # Wave 81E-2: De-spill Relater.propertiesRelatedTo (214sp -> ~25sp) by outlining sameLayout, pairs compare, and error report.
    rel81 = files["checker/relater.go"]
    rel81.sub("""func (r *Relater) propertiesRelatedTo(source *Type, target *Type, reportErrors bool, excludedProperties collections.Set[string], optionalsOnly bool, intersectionState IntersectionState) Ternary {
	if r.relation == r.c.identityRelation {
		return r.propertiesIdenticalTo(source, target, excludedProperties)
	}
	result := TernaryTrue""", """func (r *Relater) propertiesRelatedTo(source *Type, target *Type, reportErrors bool, excludedProperties collections.Set[string], optionalsOnly bool, intersectionState IntersectionState) Ternary {
	if r.relation == r.c.identityRelation {
		return r.propertiesIdenticalTo(source, target, excludedProperties)
	}""")
    rel81.sub("""			if lazyTarget != nil && stSrc.members == nil && stSrc.lazy != nil && stSrc.lazy.layout == lazyTarget.lazy.layout {
				for ti, tp := range props {
					if tp.Flags()&ast.SymbolFlagsPrototype == 0 {
						sp := stSrc.getPropertyAt(ti)
						tp = lazyTarget.getPropertyAt(ti)
						if sp != nil && sp != tp {
							var related Ternary
						if !reportErrors {
							related = r.propertyRelatedToNoError(sp, tp, propRelFlags(intersectionState, r.relation == r.c.comparableRelation))
						} else {
							related = r.propertyRelatedTo(source, target, sp, tp, r.c.getNonMissingTypeOfSymbol, true, intersectionState, r.relation == r.c.comparableRelation)
						}
							if related == TernaryFalse {
								return TernaryFalse
							}
							result &= related
						}
					}
				}
				return result
			}""", """			if lazyTarget != nil && stSrc.members == nil && stSrc.lazy != nil && stSrc.lazy.layout == lazyTarget.lazy.layout {
				return r.propertiesRelatedToSameLayoutSlow(source, target, stSrc, lazyTarget, props, reportErrors, intersectionState)
			}""")
    rel81.sub("""					mapped := r.c.mappedStateOfType(target)
					possible := r.c.possibleNames(apparentSource)
					base := len(r.propPairs)
					nearS := 0
					for ti, targetProp := range props {
						si := int32(-1)
						var sourceProp *ast.Symbol
						if possible.MayHave(targetProp) {
							if idx := srcNames.FindNamesakeAt(targetProp, nearS); idx >= 0 {
								nearS = idx + 1
								if r.c.symbolIsValue(srcNames.SymbolAt(idx)) {
									if stSrc.members != nil {
										sourceProp = srcNames.SymbolAt(idx)
									} else {
										si = int32(idx)
									}
								} else {
									sourceProp = r.c.getNamesakeOfGlobalFallback(apparentSource, stSrc, targetProp)
								}
							} else {
								sourceProp = r.c.getNamesakeOfGlobalFallback(apparentSource, stSrc, targetProp)
							}
						}
						if sourceProp == nil && si < 0 {
							if !isStaticPrivateIdentifierProperty(targetProp) && (requireOptionalProperties || !mapped.isOptional(targetProp) && targetProp.CheckFlags()&ast.CheckFlagsPartial == 0) {""", """					optMode := r.c.mappedStateOfType(target).optionalMode()
					possible := r.c.possibleNames(apparentSource)
					base := len(r.propPairs)
					nearS := 0
					for ti, targetProp := range props {
						si := int32(-1)
						var sourceProp *ast.Symbol
						if possible.MayHave(targetProp) {
							if idx := srcNames.FindNamesakeAt(targetProp, nearS); idx >= 0 {
								nearS = idx + 1
								sym := srcNames.SymbolAt(idx)
								if r.c.symbolIsValue(sym) {
									if stSrc.members != nil {
										sourceProp = sym
									} else {
										si = int32(idx)
									}
								} else {
									sourceProp = r.c.getNamesakeOfGlobalFallback(apparentSource, stSrc, targetProp)
								}
							} else {
								sourceProp = r.c.getNamesakeOfGlobalFallback(apparentSource, stSrc, targetProp)
							}
						}
						if sourceProp == nil && si < 0 {
							if !isStaticPrivateIdentifierProperty(targetProp) && (requireOptionalProperties || optMode != 1 && (optMode == 2 || targetProp.Flags()&ast.SymbolFlagsOptional == 0) && targetProp.CheckFlags()&ast.CheckFlagsPartial == 0) {""")
    rel81.sub("""						if sourceProp == nil && si < 0 {
							if !isStaticPrivateIdentifierProperty(targetProp) && (requireOptionalProperties || optMode != 1 && (optMode == 2 || targetProp.Flags()&ast.SymbolFlagsOptional == 0) && targetProp.CheckFlags()&ast.CheckFlagsPartial == 0) {
								r.propPairs = r.propPairs[:base]
								if lazyTarget != nil {
									targetProp = lazyTarget.getPropertyAt(ti)
								}
								if reportErrors && r.c.shouldReportUnmatchedPropertyError(source, target) {
									r.reportUnmatchedProperty(source, target, targetProp, requireOptionalProperties)
								}
								return TernaryFalse
							}
						} else if targetProp.Flags()&ast.SymbolFlagsPrototype == 0 {
							r.propPairs = append(r.propPairs, relaterPropPair{ti: int32(ti), si: si, src: sourceProp, tgt: targetProp})
						}
					}
					end := len(r.propPairs)
					for k := base; k < end; k++ {
						p := r.propPairs[k]
						sp := p.src
						if p.si >= 0 {
							sp = stSrc.getPropertyAt(int(p.si))
						}
						tp := p.tgt
						if lazyTarget != nil {
							tp = lazyTarget.getPropertyAt(int(p.ti))
						}
						if sp != nil && sp != tp {
							var related Ternary
						if !reportErrors {
							related = r.propertyRelatedToNoError(sp, tp, propRelFlags(intersectionState, r.relation == r.c.comparableRelation))
						} else {
							related = r.propertyRelatedTo(source, target, sp, tp, r.c.getNonMissingTypeOfSymbol, true, intersectionState, r.relation == r.c.comparableRelation)
						}
							if related == TernaryFalse {
								r.propPairs = r.propPairs[:base]
								return TernaryFalse
							}
							result &= related
						}
					}
					r.propPairs = r.propPairs[:base]
					return result""", """						if sourceProp == nil && si < 0 {
							if !isStaticPrivateIdentifierProperty(targetProp) && (requireOptionalProperties || optMode != 1 && (optMode == 2 || targetProp.Flags()&ast.SymbolFlagsOptional == 0) && targetProp.CheckFlags()&ast.CheckFlagsPartial == 0) {
								r.propPairs = r.propPairs[:base]
								if reportErrors {
									r.propertiesRelatedToUnmatchedSlow(source, target, lazyTarget, targetProp, ti, requireOptionalProperties)
								}
								return TernaryFalse
							}
						} else if targetProp.Flags()&ast.SymbolFlagsPrototype == 0 {
							r.propPairs = append(r.propPairs, relaterPropPair{ti: int32(ti), si: si, src: sourceProp, tgt: targetProp})
						}
					}
					return r.propertiesRelatedToPairsSlow(source, target, stSrc, lazyTarget, base, reportErrors, intersectionState)""")
    rel81.text += """
func (r *Relater) propertiesRelatedToSameLayoutSlow(source, target *Type, stSrc, lazyTarget *StructuredType, props []*ast.Symbol, reportErrors bool, intersectionState IntersectionState) Ternary {
	result := TernaryTrue
	comp := r.relation == r.c.comparableRelation
	pflags := propRelFlags(intersectionState, comp)
	for ti, tp := range props {
		if tp.Flags()&ast.SymbolFlagsPrototype == 0 {
			sp := stSrc.getPropertyAt(ti)
			tp = lazyTarget.getPropertyAt(ti)
			if sp != nil && sp != tp {
				var related Ternary
				if !reportErrors {
					related = r.propertyRelatedToNoError(sp, tp, pflags)
				} else {
					related = r.propertyRelatedTo(source, target, sp, tp, r.c.getNonMissingTypeOfSymbol, true, intersectionState, comp)
				}
				if related == TernaryFalse {
					return TernaryFalse
				}
				result &= related
			}
		}
	}
	return result
}

func (r *Relater) propertiesRelatedToUnmatchedSlow(source, target *Type, lazyTarget *StructuredType, targetProp *ast.Symbol, ti int, requireOptionalProperties bool) {
	if lazyTarget != nil {
		targetProp = lazyTarget.getPropertyAt(ti)
	}
	if r.c.shouldReportUnmatchedPropertyError(source, target) {
		r.reportUnmatchedProperty(source, target, targetProp, requireOptionalProperties)
	}
}

func (r *Relater) propertiesRelatedToPairsSlow(source, target *Type, stSrc, lazyTarget *StructuredType, base int, reportErrors bool, intersectionState IntersectionState) Ternary {
	result := TernaryTrue
	comp := r.relation == r.c.comparableRelation
	pflags := propRelFlags(intersectionState, comp)
	end := len(r.propPairs)
	for k := base; k < end; k++ {
		p := r.propPairs[k]
		sp := p.src
		if p.si >= 0 {
			sp = stSrc.getPropertyAt(int(p.si))
		}
		tp := p.tgt
		if lazyTarget != nil {
			tp = lazyTarget.getPropertyAt(int(p.ti))
		}
		if sp != nil && sp != tp {
			var related Ternary
			if !reportErrors {
				related = r.propertyRelatedToNoError(sp, tp, pflags)
			} else {
				related = r.propertyRelatedTo(source, target, sp, tp, r.c.getNonMissingTypeOfSymbol, true, intersectionState, comp)
			}
			if related == TernaryFalse {
				r.propPairs = r.propPairs[:base]
				return TernaryFalse
			}
			result &= related
		}
	}
	r.propPairs = r.propPairs[:base]
	return result
}
"""

    # Wave 81E-3: De-spill Checker.getTypeAtFlowNodeWorker by outlining cold shared-flow lookup & rare flow kinds.
    fl75.sub("""		if flags&ast.FlowFlagsShared != 0 {
			if f.sharedMask&(uint64(1)<<((words.Of(flow)>>3)&63)) != 0 {
				if f.sharedCount > 0 {
					if ft, ok := f.findSharedFlow(flow); ok {
						resT, resInc := ft.t, ft.incomplete
						if sawBranch {
							resT, resInc = c.finishFlowBranch(f, resT, resInc)
						}
						if sharedFlow != nil && sharedFlow != flow {
							c.recordSharedFlowSlow(f, sharedFlow, resT, resInc)
						}
						f.depth--
						return FlowType{t: resT, incomplete: resInc}
					}
				} else {
					for i := f.sharedFlowStart; i < len(c.sharedFlows); i++ {
						if c.sharedFlows[i].flow == flow {
							ft := c.sharedFlows[i].flowType
							resT, resInc := ft.t, ft.incomplete
							if sawBranch {
								resT, resInc = c.finishFlowBranch(f, resT, resInc)
							}
							if sharedFlow != nil && sharedFlow != flow {
								c.recordSharedFlowSlow(f, sharedFlow, resT, resInc)
							}
							f.depth--
							return FlowType{t: resT, incomplete: resInc}
						}
					}
				}
			}
			sharedFlow = flow
		}""", """		if flags&ast.FlowFlagsShared != 0 {
			if f.sharedMask&(uint64(1)<<((words.Of(flow)>>3)&63)) != 0 {
				if ft, ok := c.lookupSharedFlowSlow(f, flow); ok {
					resT, resInc := ft.t, ft.incomplete
					if sawBranch {
						resT, resInc = c.finishFlowBranch(f, resT, resInc)
					}
					if sharedFlow != nil && sharedFlow != flow {
						c.recordSharedFlowSlow(f, sharedFlow, resT, resInc)
					}
					f.depth--
					return FlowType{t: resT, incomplete: resInc}
				}
			}
			sharedFlow = flow
		}""")
    fl75.text += """
func (c *Checker) lookupSharedFlowSlow(f *FlowState, flow *ast.FlowNode) (FlowType, bool) {
	if f.sharedCount > 0 {
		return f.findSharedFlow(flow)
	}
	for i := f.sharedFlowStart; i < len(c.sharedFlows); i++ {
		if c.sharedFlows[i].flow == flow {
			return c.sharedFlows[i].flowType, true
		}
	}
	return FlowType{}, false
}
"""


