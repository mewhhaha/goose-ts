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
                "	sorted           *MemberLayout   // the same members in the order of declaration\n")
    types.sub("		symbol := lazy.layout.members.SymbolAt(index)\n		baseIndex := lazy.layout.baseIndices[index]\n		if baseIndex < 0 {",
              "		symbol := lazy.layout.members.SymbolAt(index)\n		baseIndex := int32(-1)\n		if lazy.origin == nil {\n"
              "			baseIndex = lazy.layout.baseIndices[index]\n		}\n"
              "		if lazy.origin != nil {\n			member = lazy.origin.makeProperty(symbol)\n		} else if baseIndex < 0 {")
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
				c.partialTypes[t].lazy = state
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
    # Compare a stored hash first: a name is three reads away from the table.
    symbols = f["ast/symbol.go"]
    # Every lookup by name compares it, so keep the name in the symbol. Nothing renames a symbol that shares its data.
    symbols.sub("	data       *symbolData\n", "	data       *symbolData\n	name       string\n")
    symbols.sub("	name             string\n	declarations ", "	declarations ")
    symbols.sub("return s.data.name }", "return s.name }")
    symbols.sub("s.data.name = value", "s.name = value")
    symbols.sub("	s.data = other.data\n", "	s.data = other.data\n	s.name = other.name\n")
    symbols.sub("proxy.data.name = key", "proxy.name = key")
    symbols.sub("	entries []*Symbol\n", "	entries []*Symbol\n	hashes  []uint32 // of the keys of entries\n	seen    uint64   // has a bit for the first six bits of each hash\n	near    uint32   // the entry after the last one that FindNamesake returned\n")
    symbols.sub("		m.entries = make([]*Symbol, 0, capacity)\n",
                "		m.entries = make([]*Symbol, 0, capacity)\n		m.hashes = make([]uint32, 0, capacity)\n")
    symbols.body("SymbolMap.Find", "	if m == nil {\n		return -1\n	}\n	return m.findHash(key, hashKey(key))")
    symbols.text += '''
func hashKey(key string) uint32 { return uint32(maphash.String(symbolTableSeed, key)) }

func (m *SymbolMap) findHash(key string, hash uint32) int {
	if len(m.index) != 0 {
		mask := uint32(len(m.index) - 1)
		for slot := hash & mask; ; slot = (slot + 1) & mask {
			p := uint32(m.index[slot])
			if p == 0 {
				return -1
			}
			if (p^hash)&^mask == 0 {
				if i := int(p&mask - 1); m.KeyAt(i) == key {
					return i
				}
			}
		}
	}
	if m.seen>>(hash>>26)&1 == 0 {
		return -1
	}
	for i, h := range m.hashes {
		if h == hash && m.KeyAt(i) == key {
			return i
		}
	}
	return -1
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
			m.entries[i] = entry
""")
    symbols.sub("	m.entries = append(m.entries, makeEntry(key, symbol))\n", "	if entry == nil {\n		entry = makeEntry(key, symbol)\n	}\n	m.entries = append(m.entries, entry)\n")
    symbols.sub("		m.entries = make([]*Symbol, 0, 2)\n", "		m.entries = make([]*Symbol, 0, 2)\n		m.hashes = make([]uint32, 0, 2)\n")
    symbols.sub("	m.entries = append(m.entries, entry)\n",
                "	m.entries = append(m.entries, entry)\n	m.seen |= 1 << (hash >> 26)\n	m.hashes = append(m.hashes, hash)\n")
    symbols.sub("		m.insertIndex(key, i)\n", "		m.insertIndex(hash, i)\n")
    symbols.sub("		m.insertIndex(m.KeyAt(i), i)\n", "		m.insertIndex(m.hashes[i], i)\n")
    # A slot also keeps the bits of the hash that did not choose it, above the number of the entry.
    symbols.sub("	m.index[slot] = int32(i + 1)\n", "	m.index[slot] = int32(uint32(i+1) | hash&^mask)\n")
    symbols.sub("insertIndex(key string, i int)", "insertIndex(hash uint32, i int)")
    symbols.sub("	mask := uint64(len(m.index) - 1)\n	slot := maphash.String(symbolTableSeed, key) & mask\n	for",
                "	mask := uint32(len(m.index) - 1)\n	slot := hash & mask\n	for")
    symbols.sub("	m.entries = slices.Delete(m.entries, d, d+1)\n",
                "	m.entries = slices.Delete(m.entries, d, d+1)\n	m.hashes = slices.Delete(m.hashes, d, d+1)\n")
    symbols.sub("	clone.entries = slices.Clone(m.entries)\n",
                "	clone.entries = slices.Clone(m.entries)\n	clone.hashes = slices.Clone(m.hashes)\n	clone.seen = m.seen\n")
    symbols.sub("		m.entries = m.entries[:0]\n", "		m.entries = m.entries[:0]\n		m.hashes = m.hashes[:0]\n		m.seen = 0\n")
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
// GetNamesake returns the symbol of the map with the same name.
func (m *SymbolMap) GetNamesake(symbol *Symbol) *Symbol {
	if m == nil {
		return nil
	}
	if i := m.FindNamesake(symbol); i >= 0 {
		return m.SymbolAt(i)
	}
	return nil
}

func (m *SymbolMap) FindNamesake(symbol *Symbol) int {
	if symbol.hash == 0 {
		symbol.hash = hashKey(symbol.name)
	}
	// Two types with the same members often have them in the same order.
	if i := int(m.near); i < len(m.hashes) && m.hashes[i] == symbol.hash && m.KeyAt(i) == symbol.name {
		m.near++
		return i
	}
	i := m.findHash(symbol.name, symbol.hash)
	if i >= 0 {
		m.near = uint32(i + 1)
	}
	return i
}
'''
    f["checker/types.go"].text += '''
func (t *StructuredType) getNamesake(prop *ast.Symbol) *ast.Symbol {
	if t.members != nil {
		return t.members.GetNamesake(prop)
	}
	lazy := t.getLazyState()
	if lazy == nil {
		return nil
	}
	index := lazy.layout.members.FindNamesake(prop)
	if index < 0 {
		return nil
	}
	return t.getPropertyAt(index)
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
			return c.getPropertyOfApparentType(t, prop.Name(), false, false)
		}
		resolved := t.AsStructuredType()
		if symbol := resolved.getNamesake(prop); symbol != nil && c.symbolIsValue(symbol) {
			return symbol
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
			if symbol := c.getNamesakeOfObjectType(functionType, prop); symbol != nil {
				return symbol
			}
		}
		return c.getNamesakeOfObjectType(c.globalObjectType, prop)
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
		return c.getPropertyOfApparentType(t, prop.Name(), false, false)
	}
	return nil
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
	var apparentSource *Type
	for _, targetProp := range properties {
		if apparentSource == nil {
			apparentSource = c.getReducedApparentType(source)
		}
		sourceProp := c.getNamesakeOfApparentType(apparentSource, targetProp)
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
	possible := r.c.possibleNames(apparentSource)
	var lazyTarget *StructuredType
	var properties []*ast.Symbol
	if excludedProperties.Len() == 0 && !optionalsOnly && r.c.getLazyStateOfType(apparentTarget) != nil {
		lazyTarget = r.c.resolveStructuredTypeMembers(apparentTarget)
		properties = r.c.getLayoutPropertiesOfType(apparentTarget)
	} else {
		properties = excludeProperties(r.c.getPropertiesOfType(target), excludedProperties)
	}
	numericNamesOnly := isTupleType(source) && isTupleType(target)
	for i, targetProp := range properties {
		if !possible.MayHave(targetProp) {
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
"""
    f["checker/checker.go"].sub("	data := t.AsUnionOrIntersectionType()\n	if skipObjectFunctionPropertyAugment {\n",
                                "	data := t.AsUnionOrIntersectionType()\n	hash := ast.HashKey(name)\n	if skipObjectFunctionPropertyAugment {\n")
    f["checker/checker.go"].sub("prop := data.propertyCacheWithoutFunctionPropertyAugment.Get(name)", "prop := data.propertyCacheWithoutFunctionPropertyAugment.GetHashed(name, hash)", 2)
    f["checker/checker.go"].sub("prop := data.propertyCache.Get(name)", "prop := data.propertyCache.GetHashed(name, hash)")
    symbols.text += """
// HashKey returns the hash of a name for GetHashed.
func HashKey(key string) uint32 { return hashKey(key) }

func (m *SymbolMap) GetHashed(key string, hash uint32) *Symbol {
	if m == nil {
		return nil
	}
	if i := m.findHash(key, hash); i >= 0 {
		return m.SymbolAt(i)
	}
	return nil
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
    kinds = {"aliasSymbolLinks": "AliasSymbolLinks", "membersAndExportsLinks": "MembersAndExportsLinks", "typeAliasLinks": "TypeAliasLinks",
             "declaredTypeLinks": "DeclaredTypeLinks", "varianceLinks": "VarianceLinks"}
    for store, kind in kinds.items():
        f["checker/checker.go"].regex(rf"^\t{store} +core\.LinkStore\[\*ast\.Symbol, {kind}\]\n", "")
    f["checker/checker.go"].regex(r"^(\t)mappedSymbolLinks +core\.LinkStore\[\*ast\.Symbol, MappedSymbolLinks\]\n",
                                  r"\1otherSymbolLinks core.LinkStore[*ast.Symbol, otherSymbolLinks] // of symbols that another checker owns\n")
    f["checker/emitsupport.go"].sub("		c.mappedSymbolLinks.Has(symbol)\n", "")
    f["checker/services.go"].sub("c.mappedSymbolLinks.Has(symbol)", "c.mappedLinksOf(symbol).syntheticOrigin != nil")
    for name in users:
        f[name].text = re.sub(r"\b(mapped|alias|membersAndExports|typeAlias|declaredType|variance)(?:Symbol)?Links\.Get\(", r"\1LinksOf(", f[name].text)
    # Most pairs of types lead to no type parameter of the call, and later calls compare the same pairs again. Remember
    # them with the type variables that they do lead to, because another call may ask for one of those.
    f["checker/checker.go"].sub("	valueSymbolLinks                            symbolLinkStore[ValueSymbolLinks]\n",
                                "	valueSymbolLinks                            symbolLinkStore[ValueSymbolLinks]\n"
                                "	fruitless                                   map[CacheHashKey]uint32 // see invokeOnce\n"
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
    inference.sub("	if status, ok := n.visited.get(key); ok {\n", """	pair := CacheHashKey{Lo: key.Lo, Hi: uint64(uint32(n.priority & InferencePriorityNoConstraints))}
	if status, ok := n.visited.get(key); ok {
		if reached, ok := c.fruitless[pair]; ok {
			n.reached |= reached
		} else {
			n.reached = variableBits
		}
""")
    inference.sub("	n.visited.set(key, InferencePriorityCircularity)\n", """	if n.propagationType == nil && n.expandingFlags == 0 {
		if reached, ok := c.fruitless[pair]; ok && reached&n.wanted == 0 {
			n.reached |= reached
			return
		}
	}
	saveReached := n.reached
	n.reached = 0
	circularities := c.circularities
	n.visited.set(key, InferencePriorityCircularity)
""")
    inference.sub("	n.visited.set(key, n.inferencePriority)\n", """	n.visited.set(key, n.inferencePriority)
	if n.inferencePriority == InferencePriorityMaxValue && n.propagationType == nil && circularities == c.circularities {
		if c.fruitless == nil {
			c.fruitless = make(map[CacheHashKey]uint32)
		}
		c.fruitless[pair] = n.reached
	}
	n.reached |= saveReached
""")
    # These fields only cut an initialization cycle that Go has.
    for name in [name for name in f if name.startswith("checker/")]:
        f[name].text = re.sub(r"\bc\.(isStringIndexSignatureOnlyType|markNodeAssignments|compareTypesAssignable|couldContainTypeVariables)\(",
                              r"c.\1Worker(", f[name].text)
    checker.sub("func (c *Checker) couldContainTypeVariablesWorker(t *Type) bool {\n", """func (c *Checker) couldContainTypeVariablesWorker(t *Type) bool {
	if t.objectFlags&ObjectFlagsCouldContainTypeVariablesComputed == 0 || t.flags&TypeFlagsStructuredOrInstantiable == 0 {
		return c.computeCouldContainTypeVariables(t)
	}
	return t.objectFlags&ObjectFlagsCouldContainTypeVariables != 0
}

func (c *Checker) computeCouldContainTypeVariables(t *Type) bool {
""")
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
                "	if !isTypeReferenceWithGenericArguments(source) || !isTypeReferenceWithGenericArguments(target) {\n"
                "		b := newKey()\n		b.writeByte('s')\n		b.writeType(source)\n		b.writeType(target)\n"
                "		b.writeUint32(uint32(intersectionState))\n		return b.hash(), false\n	}\n"
                "	var b keyBuilder\n	var constrained bool\n	{\n")
    checker.sub("ignoreConstraints)\n	} else {\n		b.writeByte('s')\n		b.writeType(source)\n		b.writeType(target)\n	}\n", "ignoreConstraints)\n	}\n")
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
    # Most nodes between a name and its declaration are of kinds that declare nothing and that the loop has no rule for.
    f["binder/nameresolver.go"].sub("	for location != nil {\n", """	for location != nil {
		switch location.Kind {
		case ast.KindCallExpression, ast.KindPropertyAccessExpression, ast.KindPropertyAssignment, ast.KindObjectLiteralExpression,
			ast.KindArrayLiteralExpression, ast.KindBinaryExpression, ast.KindParenthesizedExpression, ast.KindVariableDeclaration,
			ast.KindVariableDeclarationList, ast.KindVariableStatement, ast.KindExpressionStatement, ast.KindReturnStatement,
			ast.KindIfStatement, ast.KindIdentifier, ast.KindQualifiedName, ast.KindTypeReference, ast.KindUnionType, ast.KindIntersectionType,
			ast.KindArrayType, ast.KindTypeLiteral, ast.KindPropertySignature, ast.KindIndexedAccessType, ast.KindTypeOperator:
			lastLocation = location
			location = location.Parent
			continue
		}
""")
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
			for _, prop := range properties {
				i := names.FindNamesake(prop)
				if i < 0 {
					continue
				}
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
    checker.body("Checker.getControlFlowContainer", """	for node = node.Parent; node != nil; node = node.Parent {
		switch node.Kind {
		case ast.KindModuleBlock, ast.KindSourceFile, ast.KindPropertyDeclaration:
			return node
		case ast.KindBlock, ast.KindCallExpression, ast.KindPropertyAccessExpression, ast.KindPropertyAssignment, ast.KindObjectLiteralExpression,
			ast.KindVariableDeclaration, ast.KindVariableDeclarationList, ast.KindVariableStatement, ast.KindExpressionStatement, ast.KindReturnStatement,
			ast.KindIfStatement, ast.KindBinaryExpression, ast.KindParenthesizedExpression:
			continue
		}
		if ast.IsFunctionLike(node) && ast.GetImmediatelyInvokedFunctionExpression(node) == nil {
			return node
		}
	}
	return nil""")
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
    f["checker/relater.go"].sub("sourceProp := r.c.getPropertyOfType(source, name)", "sourceProp := r.c.getNamesakeOfApparentType(apparentSource, targetProp)")
    f["checker/relater.go"].sub("r.c.getPropertyOfType(t, sourceProperty.Name())", "r.c.getNamesakeOfType(t, sourceProperty)")
    f["checker/relater.go"].sub("r.c.getPropertyOfObjectType(target, sourceProp.Name())", "r.c.getNamesakeOfObjectType(target, sourceProp)", 2)
    f["checker/types.go"].sub("t.checker.getPropertyOfType(lazy.baseTypes[baseIndex], symbol.Name())", "t.checker.getNamesakeOfType(lazy.baseTypes[baseIndex], symbol)")
    # A pointer receiver would give the variable of each step of a flow analysis a place in memory.
    f["checker/flow.go"].sub("func (ft *FlowType) isNil()", "func (ft FlowType) isNil()")
    # At most as many mappers are active as instantiations can be nested, so they need no slices.
    f["checker/checker.go"].regex(r"^	activeMappers +\[\]\*TypeMapper\n	activeTypeMappersCaches +\[\]clearableMap\[\*Type\]\n",
                                  "	activeMappers                               [100]*TypeMapper\n"
                                  "	activeTypeMappersCaches                     [100]clearableMap[*Type]\n"
                                  "	activeMapperCount                           int\n")
    f["checker/checker.go"].body("Checker.pushActiveMapper", """	c.activeMappers[c.activeMapperCount] = mapper
	c.activeMapperCount++""")
    f["checker/checker.go"].body("Checker.popActiveMapper", """	c.activeMapperCount--
	c.activeTypeMappersCaches[c.activeMapperCount].clear()""")
    f["checker/checker.go"].body("Checker.findActiveMapper", """	for i := c.activeMapperCount - 1; i >= 0; i-- {
		if c.activeMappers[i] == mapper {
			return i
		}
	}
	return -1""")
    f["checker/checker.go"].body("Checker.clearActiveMapperCaches", """	for i := range c.activeMapperCount {
		c.activeTypeMappersCaches[i].clear()
	}""")
    # Comments are a large part of declaration files, so look through them eight bytes at a time.
    scanner = f["scanner/scanner.go"]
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
    loader.sub("""			resolutionsInFile[module.ModeAwareCacheKey{Name: moduleName, Mode: mode}] = resolvedModule
""", """			before := len(resolutionsInFile)
			resolutionsInFile[module.ModeAwareCacheKey{Name: moduleName, Mode: mode}] = resolvedModule
			isImport := len(resolutionsInFile) > before
			if len(resolvedModule.ResolutionDiagnostics) != 0 {
				t.resolutionDiagnostics = true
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
    # Most types that are compared are strings without a name.
    f["checker/utilities.go"].sub("""	if t1.checker != t2.checker {
		panic("Cannot compare types from different checkers")
	}
""", """	if t1.flags&t2.flags&TypeFlagsStringLiteral != 0 && t1.flags == t2.flags && t1.flags&TypeFlagsEnumLiteral == 0 && t1.alias == nil && t2.alias == nil {
		if c := strings.Compare(t1.AsLiteralType().value.(string), t2.AsLiteralType().value.(string)); c != 0 {
			return c
		}
		return int(t1.id) - int(t2.id)
	}
	if t1.checker != t2.checker {
		panic("Cannot compare types from different checkers")
	}
""")
    # The types that are being compared are asked for their recursion identity again and again.
    relater = f["checker/relater.go"]
    relater.sub("func (c *Checker) isDeeplyNestedType(t *Type, stack []*Type, maxDepth int) bool {",
                "func (c *Checker) isDeeplyNestedType(t *Type, stack []*Type, maxDepth int, known *[]knownRecursionId) bool {")
    relater.sub("				if c.isDeeplyNestedType(t, stack, maxDepth) {", "				if c.isDeeplyNestedType(t, stack, maxDepth, known) {")
    relater.sub("""			for _, t := range stack {
				if hasMatchingRecursionIdentity(t, identity) {
""", """			for len(*known) < len(stack) {
				*known = append(*known, knownRecursionId{})
			}
			ids := *known
			for i, t := range stack {
				if ids[i].t != t {
					ids[i] = knownRecursionId{t: t}
					if target := getRecursionIdentityTarget(t); target.flags&TypeFlagsIntersection == 0 {
						ids[i].identity = getRecursionIdentityFromTarget(target)
					}
				}
				if ids[i].identity == identity || ids[i].identity.value == nil && hasMatchingRecursionIdentity(t, identity) {
""")
    relater.sub("type RecursionId struct {", """// knownRecursionId is the identity of a type on a stack, or none if the type is an intersection.
type knownRecursionId struct {
	t        *Type
	identity RecursionId
}

type RecursionId struct {""")
    relater.sub("	sourceStack    []*Type\n	targetStack    []*Type\n",
                "	sourceStack    []*Type\n	targetStack    []*Type\n	sourceIds      []knownRecursionId\n	targetIds      []knownRecursionId\n	sourceNested   int\n	targetNested   int\n")
    relater.sub("		targetStack:  r.targetStack[:0],\n",
                "		targetStack:  r.targetStack[:0],\n		sourceIds:    r.sourceIds,\n		targetIds:    r.targetIds,\n")
    inference = f["checker/inference.go"]
    inference.sub("	sourceStack       []*Type\n	targetStack       []*Type\n",
                  "	sourceStack       []*Type\n	targetStack       []*Type\n	sourceIds         []knownRecursionId\n	targetIds         []knownRecursionId\n")
    inference.sub("		targetStack: n.targetStack[:0],\n",
                  "		targetStack: n.targetStack[:0],\n		sourceIds:   n.sourceIds,\n		targetIds:   n.targetIds,\n")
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
    f["checker/mapper.go"].sub("""	kind TypeMapperKind `customlint:"protected"`
""", """	kind      TypeMapperKind `customlint:"protected"`
	variables uint32 // see variablesOfMapper
""")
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
    f["checker/checker.go"].sub("	fruitless                                   map", "	memos                                       memos\n	contextualReferences                        int // see checkIdentifier\n	fruitless                                   map")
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
    f["checker/checker.go"].sub("c.moduleSymbolLinks.Get(t.symbol).typeOnlyExportStarMap[name] != nil", "c.typeOnlyExportsOf(t.symbol)[name] != nil")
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
    # Which types count as nested depends on the order in which they were made.
    relater.sub("					lastTypeId = t.id\n", "					lastTypeId = t.id\n					nested++\n					if nested >= maxDepth {\n						c.memos.nested = true\n					}\n")
    relater.sub("			lastTypeId := TypeId(0)\n", "			nested := 0\n			lastTypeId := TypeId(0)\n")
    relater.sub("						if count >= maxDepth {\n", "						if count >= maxDepth {\n							c.memos.nested = true\n")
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
    f["checker/utilities.go"].sub("		s.valuesByKey = make(map[T]struct{}, len(s.values))\n", "		s.valuesByKey = make(map[T]struct{}, len(s.values))\n		words.Own(s.valuesByKey)\n")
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
    types.regex(r"^	instantiations +map\[CacheHashKey\]\*Type // Map of type instantiations$", "	instantiated bool // whether the type itself is among its instantiations")
    types.regex(r"^	instantiations +map\[CacheHashKey\]\*Type.*\n", "", 2)

    # Types and signatures that belong to another one.
    for name in ("checker/checker.go", "checker/flow.go"):
        f = files[name]
        for kind, count in ("Type", (24, 1)), ("Signature", (4, 0)):
            count = count[name != "checker/checker.go"]
            field = rf"c\.cached{kind}s\[(key|Cached{kind}Key\{{.*?\}})\]"
            if kind == "Type" and count > 1:
                f.sub("	c.cachedTypes = make(map[CachedTypeKey]*Type)\n", "")
                f.sub("	c.cachedSignatures = make(map[CachedSignatureKey]*Signature)\n", "	c.answers = newAnswers(1 << 10)\n")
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
    f.sub("	if cached, ok := c.propertiesTypes[key]; ok {\n", "	if cached := c.getPropertiesType(key); cached != nil {\n")
    f.sub("	c.propertiesTypes[key] = result\n", "	c.setPropertiesType(key, result)\n")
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


def split_checker(files):
    # The most common answers of these are ready, so they are worth a small function of their own.
    split = files["checker/checker.go"]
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
	if t == nil || m == nil || t.flags&TypeFlagsObject != 0 && t.objectFlags&ObjectFlagsNoOuterTypeParameters != 0 {
		return t
	}
	if t.flags&TypeFlagsTypeParameter != 0 && m.kind <= TypeMapperKindArrayToSingle && c.instantiationDepth != 100 && c.instantiationCount < 5_000_000 {
		c.TotalInstantiationCount++
		c.instantiationCount++
		return getMappedType(t, m)
	}
	return c.instantiateTypeNow(t, m, alias)
}

func (c *Checker) instantiateTypeNow(t *Type, m *TypeMapper, alias *TypeAlias) *Type {
""")


def share_work(files):
    """Processes tell each other what they are working out: see checker/aside.go."""
    checker = files["checker/checker.go"]
    for name, parameter, links, field in (
            ("getTypeOfVariableOrParameterOrProperty", "symbol *ast.Symbol", "c.linksOf(symbol)", "resolvedType"),
            ("getDeclaredTypeOfTypeAlias", "symbol *ast.Symbol", "c.typeAliasLinksOf(symbol)", "declaredType"),
            ("getReturnTypeOfSignature", "sig *Signature", "sig", "resolvedReturnType")):
        what = parameter.split()[0]
        now = name + "Now"
        checker.sub(f"func (c *Checker) {name}({parameter}) *Type {{\n", f"""func (c *Checker) {name}({parameter}) *Type {{
	links := {links}
	if links.{field} == nil {{
		place := c.beginWork(words.Of({what}))
		t := links.{field}
		if t == nil {{
			t = c.{now}({what})
		}}
		c.endWork(place, words.Of({what}))
		return t
	}}
	return links.{field}
}}

func (c *Checker) {now}({parameter}) *Type {{
""")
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
        body = children[name]
        if "(v" in body or "v)" in body:
            return ""  # left to ForEachChild
        return f"\tcase {kinds}:\n\t\tnode := (*{name})(unsafe.Pointer(parent)){body}\n"

    cases = re.sub(r"^\tcase ([\w, ]+):\n\t\t// SAFETY.*\n\t\treturn \(\*(\w+)\)\(unsafe\.Pointer\(n\)\)\.ForEachChild\(v\)\n", case, cases, flags=re.M)
    cases = cases.replace("switch n.Kind", "switch parent.Kind").rsplit("\tdefault:", 1)[0]

    def copy(name, comment, parameters, types, argument, action):
        visits = cases.replace("@)", argument + ")").replace("@", name)
        head = f"[{types}]" if types else ""
        loop = f"for _, child := range children {{\n\t\t{action}\n\t}}"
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
	{loop}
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
        "Bind", "BindChildren gives all children of a node to a binder.", ", b B", "B ChildBinder", ", b", "b.BindChild(child)") + """
type ChildBinder interface {
	BindChild(node *Node)
}
"""
    files["parser/parser.go"].sub(
        "	p.currentParent = node\n	node.ForEachChild(p.setParentFromContext)\n	p.currentParent = nil\n", "	ast.AdoptChildren(node)\n")
    files["binder/binder.go"].sub("	node.ForEachChild(b.bindFunc)\n}\n", """	ast.BindChildren(node, b)
}

func (b *Binder) BindChild(node *ast.Node) {
	b.bind(node)
}
""")
