"""What derive.py takes from upstream and how it changes it."""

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
    # goosert/fmt finds the text of a path through this method.
    f["tspath/path.go"].text += '''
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
	root, err := json.Parse(string(data))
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
    checker.regex(r"^\ttracer \*Tracer.*\n", "")
    checker.sub("func NewChecker(program Program, tracer *Tracer)", "func NewChecker(program Program)")
    checker.sub("	c.tracer = tracer\n", "")
    checker.drop_blocks("if tr := c.tracer; tr != nil {", 8)
    checker.drop_blocks("if c.tracer != nil {", 1)
    checker.sub("	binary.LittleEndian.PutUint32(b.inlineBuffer[b.inlineLength:], v)\n", '''	p := b.inlineBuffer[b.inlineLength : b.inlineLength+4]
	p[0], p[1], p[2], p[3] = byte(v), byte(v>>8), byte(v>>16), byte(v>>24)
''')
    checker.sub("	binary.LittleEndian.PutUint64(b.inlineBuffer[b.inlineLength:], v)\n", '''	p := b.inlineBuffer[b.inlineLength : b.inlineLength+8]
	p[0], p[1], p[2], p[3] = byte(v), byte(v>>8), byte(v>>16), byte(v>>24)
	p[4], p[5], p[6], p[7] = byte(v>>32), byte(v>>40), byte(v>>48), byte(v>>56)
''')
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
    hosts.sub("	text, ok := h.FS().ReadFile(opts.FileName)\n", "	if file := preparedFiles[opts]; file != nil {\n		return file\n	}\n	text, ok := h.FS().ReadFile(opts.FileName)\n")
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

    # Checkers belong to processes: see overlay/internal/compiler/workers.go. The assignment of files stays upstream's,
    # but it is made before the checkers, and a checker that has nothing to check is made only if emit needs it.
    pool.sub("	fileAssociations   map[*ast.SourceFile]*checker.Checker\n", """	fileAssociations   map[*ast.SourceFile]int
	active             []bool // the checkers that have files to check
	owners             []int  // the process of each checker
	workers            *workers
""")
    pool.sub("""		checkerCount := len(p.checkers)
		wg := core.NewWorkGroup(core.WorkGroupConcurrency(p.program.SingleThreaded()))
		for i := range checkerCount {
			wg.Queue(func() {
				p.checkers[i], p.locks[i] = checker.NewChecker(p.program)
			})
		}

		wg.RunAndWait()

""", "		checkerCount := len(p.checkers)\n")
    pool.sub("""		p.fileAssociations = make(map[*ast.SourceFile]*checker.Checker, len(p.program.files))
		for i, file := range p.program.files {
			p.fileAssociations[file] = p.checkers[associations[i]]
		}
	})
}
""", """		p.fileAssociations = make(map[*ast.SourceFile]int, len(p.program.files))
		p.active = make([]bool, checkerCount)
		weight := 0
		for i, file := range p.program.files {
			p.fileAssociations[file] = associations[i]
			if !p.program.SkipTypeChecking(file, false) {
				p.active[associations[i]] = true
				weight += getCheckerAssociationBaseWeight(file.NodeCount, len(file.Text()))
			}
		}
		activeCount := 0
		for _, active := range p.active {
			if active {
				activeCount++
			}
		}
		if activeCount == 0 {
			// The first checker still reports missing global types.
			p.active[0] = true
			activeCount = 1
		}
		// Bind first: the processes share what exists when they are made.
		p.program.BindSourceFiles()
		p.workers = startWorkers(activeCount, weight)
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
	}
	return p.checkers[idx]
}
""")
    pool.sub("	c := p.checkers[0]\n", "	c := p.checker(0)\n")
    pool.sub("	return p.fileAssociations[file], noop\n", "	return p.checker(p.fileAssociations[file]), noop\n")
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
	p.forEachCheckerParallel(func(idx int, checker *checker.Checker) {
		globalDiagnostics[idx] = checker.GetGlobalDiagnostics()
	})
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
				if p.fileAssociations[file] == idx && !p.program.SkipTypeChecking(file, false) {
					cb(c, i, file)
				}
			}
		}
	}
	if p.workers.rank == 0 {
		// The callback does not use a checker for these.
		for i, file := range files {
			if p.program.SkipTypeChecking(file, false) {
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
    program.sub("""			diagnostics[fileIndex] = collect(ctx, c, file)
		})
""", """			diagnostics[fileIndex] = collect(ctx, c, file)
		})
		p.shareDiagnostics(p.compilerCheckerPool.workers, diagnostics)
""")
    program.body("Program.GetDeclarationDiagnostics", """
	if pool := p.compilerCheckerPool; sourceFile == nil && pool != nil {
		pool.createCheckers()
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

    # goosert/fmt has no reflection, so named integers become plain ones.
    f["packagejson/jsonvalue.go"].sub('"unknown(%d)", t)', '"unknown(%d)", int(t))')
    f["printer/namegenerator.go"].sub('"_%d", count-26)', '"_%d", int(count-26))')
    f["printer/factory.go"].sub('"(auto@%d)", id)', '"(auto@%d)", int(id))', 2)
    f["printer/factory.go"].regex(
        r'"\(generated@%v\)", (ast\.GetNodeId\(.*\))\)$', r'"(generated@%v)", uint64(\1))', 2)
    f["ast/utilities.go"].sub("modifier replaced: %d\", node.Kind)", "modifier replaced: %d\", int(node.Kind))")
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
