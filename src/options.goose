import json;
import trivia;
import diagnostics;

// Convert compilerOptions the way TypeScript reads them: unknown names, wrong
// value types and unknown enum values are reported and the option stays unset.

let BOOLEAN_OPTIONS = "preserveWatchOutput listFiles explainFiles listEmittedFiles pretty traceResolution diagnostics extendedDiagnostics incremental declaration declarationMap emitDeclarationOnly sourceMap inlineSourceMap noCheck deduplicatePackages noEmit assumeChangesOnlyAffectDirectDependencies quiet singleThreaded all version init allowJs checkJs composite removeComments importHelpers downlevelIteration isolatedModules verbatimModuleSyntax isolatedDeclarations erasableSyntaxOnly libReplacement strict noImplicitAny strictNullChecks strictFunctionTypes strictBindCallApply strictPropertyInitialization strictBuiltinIteratorReturn noImplicitThis useUnknownInCatchVariables alwaysStrict stableTypeOrdering noUnusedLocals noUnusedParameters exactOptionalPropertyTypes noImplicitReturns noFallthroughCasesInSwitch noUncheckedIndexedAccess noImplicitOverride noPropertyAccessFromIndexSignature allowSyntheticDefaultImports esModuleInterop preserveSymlinks allowUmdGlobalAccess allowImportingTsExtensions rewriteRelativeImportExtensions resolvePackageJsonExports resolvePackageJsonImports noUncheckedSideEffectImports inlineSources experimentalDecorators emitDecoratorMetadata resolveJsonModule allowArbitraryExtensions skipDefaultLibCheck emitBOM noErrorTruncation noLib noResolve stripInternal disableSizeLimit disableSourceOfProjectReferenceRedirect disableSolutionSearching disableReferencedProjectLoad noEmitHelpers noEmitOnError preserveConstEnums skipLibCheck allowUnusedLabels allowUnreachableCode forceConsistentCasingInFileNames useDefineForClassFields";
let STRING_OPTIONS = "generateCpuProfile generateTrace pprofDir project outFile outDir rootDir tsBuildInfoFile baseUrl sourceRoot mapRoot jsxFactory jsxFragmentFactory jsxImportSource reactNamespace declarationDir ignoreDeprecations";
let ENUM_OPTIONS = "target module jsx moduleResolution newLine moduleDetection";
let NUMBER_OPTIONS = "checkers maxNodeModuleJsDepth";
let ARRAY_OPTIONS = "lib rootDirs typeRoots types moduleSuffixes customConditions plugins";
let COMMAND_LINE_OPTIONS = "help watch locale runExternalCode showConfig listFilesOnly ignoreConfig";
let OBJECT_OPTIONS = "paths";

let TARGET_VALUES = "es6 es2015 es2016 es2017 es2018 es2019 es2020 es2021 es2022 es2023 es2024 es2025 es2026 esnext";
// Each value is followed by its canonical name. A removed value is still
// accepted, then reported by the program checks, so messages leave it out.
let MODULE_KINDS = "commonjs CommonJS amd AMD system System umd UMD es6 ES2015 es2015 ES2015 es2020 ES2020 es2022 ES2022 esnext ESNext node16 Node16 node18 Node18 node20 Node20 nodenext NodeNext preserve Preserve";
let RESOLUTION_KINDS = "node16 Node16 nodenext NodeNext bundler Bundler classic Classic node node10 node10 node10";
let LIBRARY_VALUES = "es5 es6 es2015 es7 es2016 es2017 es2018 es2019 es2020 es2021 es2022 es2023 es2024 es2025 es2026 esnext dom dom.iterable dom.asynciterable webworker webworker.importscripts webworker.iterable webworker.asynciterable scripthost es2015.core es2015.collection es2015.generator es2015.iterable es2015.promise es2015.proxy es2015.reflect es2015.symbol es2015.symbol.wellknown es2016.array.include es2016.intl es2017.arraybuffer es2017.date es2017.object es2017.sharedmemory es2017.string es2017.intl es2017.typedarrays es2018.asyncgenerator es2018.asynciterable es2018.intl es2018.promise es2018.regexp es2019.array es2019.object es2019.string es2019.symbol es2019.intl es2020.bigint es2020.date es2020.promise es2020.sharedmemory es2020.string es2020.symbol.wellknown es2020.intl es2020.number es2021.promise es2021.string es2021.weakref es2021.intl es2022.array es2022.error es2022.intl es2022.object es2022.string es2022.regexp es2023.array es2023.collection es2023.intl es2024.arraybuffer es2024.collection es2024.object es2024.promise es2024.regexp es2024.sharedmemory es2024.string es2025.collection es2025.float16 es2025.intl es2025.iterator es2025.promise es2025.regexp es2026.array es2026.collection es2026.error es2026.iterator es2026.json es2026.math es2026.typedarrays esnext.asynciterable esnext.symbol esnext.bigint esnext.weakref esnext.object esnext.regexp esnext.string esnext.float16 esnext.array esnext.collection esnext.error esnext.typedarrays esnext.iterator esnext.promise esnext.date esnext.decorators esnext.disposable esnext.intl esnext.modulesource esnext.sharedmemory esnext.temporal decorators decorators.legacy";

enum OptionKind { Unknown, Boolean, String, Enum, Number, Array, Object, CommandLine }

// One property of the compilerOptions object in the root config.
struct OptionSite { name: Span, key: i64, value: i64 }

struct OptionIssue {
    position: DiagnosticPosition,
    code: i64,
    message: Span,
    layer: i64 = 0,
}

fn next_word(words: const u8[:], start: i64) -> Span {
    var end = start;
    while end < words.len && words[end] != ' ' { end += 1; }
    return Span { start: start, end: end };
}

fn contains_word(words: const u8[:], name: const u8[:]) -> bool {
    var start = 0;
    while start < words.len {
        let word = next_word(words, start);
        if ascii_equal_folded(words[word.start..word.end], name) { return true; }
        start = word.end + 1;
    }
    return false;
}

fn contains_option(options: const u8[:], name: const u8[:]) -> bool {
    var start = 0;
    while start < options.len {
        let word = next_word(options, start);
        if options[word.start..word.end] == name { return true; }
        start = word.end + 1;
    }
    return false;
}

fn canonical_value(pairs: const u8[:], value: const u8[:]) -> const u8[:] {
    var start = 0;
    while start < pairs.len {
        let word = next_word(pairs, start);
        let canonical = next_word(pairs, word.end + 1);
        if ascii_equal_folded(pairs[word.start..word.end], value) { return pairs[canonical.start..canonical.end]; }
        start = canonical.end + 1;
    }
    return "";
}

fn option_kind(name: const u8[:]) -> OptionKind {
    if contains_option(BOOLEAN_OPTIONS, name) { return OptionKind.Boolean; }
    if contains_option(ENUM_OPTIONS, name) { return OptionKind.Enum; }
    if contains_option(STRING_OPTIONS, name) { return OptionKind.String; }
    if contains_option(ARRAY_OPTIONS, name) { return OptionKind.Array; }
    if contains_option(OBJECT_OPTIONS, name) { return OptionKind.Object; }
    if contains_option(NUMBER_OPTIONS, name) { return OptionKind.Number; }
    if contains_option(COMMAND_LINE_OPTIONS, name) { return OptionKind.CommandLine; }
    return OptionKind.Unknown;
}

fn option_accepts(name: const u8[:], value: const u8[:]) -> bool {
    if name == "target" { return contains_word(TARGET_VALUES, value) || ascii_equal_folded(value, "es5"); }
    if name == "module" { return canonical_value(MODULE_KINDS, value).len > 0; }
    if name == "moduleResolution" { return canonical_value(RESOLUTION_KINDS, value).len > 0; }
    return contains_word(option_values(name), value);
}

// The values that messages offer, in declaration order.
fn option_values(name: const u8[:]) -> const u8[:] {
    if name == "target" { return TARGET_VALUES; }
    if name == "module" { return "commonjs es6 es2015 es2020 es2022 esnext node16 node18 node20 nodenext preserve"; }
    if name == "moduleResolution" { return "node16 nodenext bundler"; }
    if name == "jsx" { return "preserve react-native react-jsx react-jsxdev react"; }
    if name == "moduleDetection" { return "auto legacy force"; }
    if name == "newLine" { return "crlf lf"; }
    return LIBRARY_VALUES;
}

// The byte after one valid JSON value that starts at offset.
fn json_value_end(text: const u8[:], offset: i64) -> i64 {
    var at = offset;
    var depth = 0;
    var quoted = false;
    while at < text.len {
        let byte = text[at];
        if quoted {
            if byte == '\\' { at += 1; }
            else if byte == '"' { quoted = false; }
        } else if byte == '"' { quoted = true; }
        else if byte == '[' || byte == '{' { depth += 1; }
        else if byte == ']' || byte == '}' || byte == ',' {
            if depth == 0 { return at; }
            if byte != ',' { depth -= 1; }
        }
        at += 1;
    }
    return at;
}

fn add_option_issue(issues: OptionIssue[>..]&, messages: u8[>..]&, layer: i64, position: DiagnosticPosition,
                    code: i64, message: const u8[:]) {
    let start = messages.len;
    messages.append("TS");
    format(messages, code);
    messages.append(": ");
    messages.append(message);
    messages.push('\n');
    issues.push(OptionIssue { position: position, code: code, message: Span { start: start, end: messages.len }, layer: layer });
}

fn report_option_value(issues: OptionIssue[>..]&, messages: u8[>..]&, layer: i64, position: DiagnosticPosition,
                       name: const u8[:]) {
    var text: u8[>..] = [];
    text.append("Argument for '--");
    text.append(name);
    text.append("' option must be: '");
    for byte in option_values(name) {
        if byte == ' ' { text.append("', '"); } else { text.push(byte); }
    }
    text.append("'.");
    add_option_issue(issues, messages, layer, position, 6046, text);
}

fn report_option_type(issues: OptionIssue[>..]&, messages: u8[>..]&, layer: i64, position: DiagnosticPosition,
                      name: const u8[:], expected: const u8[:]) {
    add_option_issue(issues, messages, layer, position, 5024,
                     str("Compiler option '", name, "' requires a value of type ", expected, "."));
}

fn report_unknown_option(issues: OptionIssue[>..]&, messages: u8[>..]&, layer: i64, position: DiagnosticPosition,
                         name: const u8[:]) {
    var search = NameSuggestion { name: name, distance: (name.len * 2 / 5 + 1) * 10 };
    for names in [BOOLEAN_OPTIONS, STRING_OPTIONS, ENUM_OPTIONS, NUMBER_OPTIONS, ARRAY_OPTIONS, OBJECT_OPTIONS,
                  COMMAND_LINE_OPTIONS] { consider_names(search, names); }
    if search.best.len > 0 {
        add_option_issue(issues, messages, layer, position, 5025,
                         str("Unknown compiler option '", name, "'. Did you mean '", search.best, "'?"));
    } else {
        add_option_issue(issues, messages, layer, position, 5023, str("Unknown compiler option '", name, "'."));
    }
}

// source keeps the comments that text replaces with spaces. Byte offsets match.
fn convert_options(source: const u8[:], text: u8[>..]&, options: json::Node?, layer: i64,
                   issues: OptionIssue[>..]&, messages: u8[>..]&) {
    guard options else { return; }
    match options.val { Obj => {}, _ => { return; }, }
    var position = DiagnosticPosition { offset: 0, line: 1, column: 1 };
    var next = options.first;
    while next {
        let property .= next;
        next .= property.next;
        let name = property.key;
        let kind = option_kind(name);
        let expected = match kind {
            Boolean => "boolean", String => "string", Enum => "enum", Number => "number", Array => "Array", _ => "",
        };
        if kind == OptionKind.Unknown || kind == OptionKind.CommandLine {
            advance_position(position, source, option_offset(text, property, false));
            if kind == OptionKind.CommandLine {
                add_option_issue(issues, messages, layer, position, 6266,
                                 str("Option '", name, "' can only be specified on command line."));
            } else { report_unknown_option(issues, messages, layer, position, name); }
            continue;
        }
        let actual = match property.val {
            Null => expected, Bool => "boolean", Int => "number", Num => "number", Arr => "Array",
            Str => if kind == OptionKind.Enum { "enum" } else { "string" },
            Obj => "object",
        };
        if expected.len > 0 && actual != expected {
            advance_position(position, source, option_offset(text, property));
            report_option_type(issues, messages, layer, position, name, expected);
            continue;
        }
        if kind == OptionKind.Enum {
            let value, present = json::as_string(property);
            // TypeScript treats an empty enum value as unset.
            if present && value.len > 0 && !option_accepts(name, value) {
                advance_position(position, source, option_offset(text, property));
                report_option_value(issues, messages, layer, position, name);
            }
        }
        if kind == OptionKind.Array && name != "plugins" {
            var at = option_offset(text, property) + 1;
            var item = property.first;
            while item {
                at = skip_trivia(text, at).end;
                let value, valid = json::as_string(item);
                let empty = match item.val { Null => true, _ => false, };
                if !valid && !empty {
                    advance_position(position, source, at);
                    report_option_type(issues, messages, layer, position, name, if name == "lib" { "enum" } else { "string" });
                } else if valid && name == "lib" && value.len > 0 && !option_accepts(name, value) {
                    advance_position(position, source, at);
                    report_option_value(issues, messages, layer, position, name);
                }
                at = json_value_end(text, at) + 1;
                item .= item.next;
            }
        }
    }
}

fn read_option_bool(options: json::Node?, name: const u8[:]) -> i64 {
    let value, valid = json::as_bool(json::member(options, name));
    return if !valid { -1 } else if value { 1 } else { 0 };
}

// Whether a string option is set. An empty string overrides an inherited value.
fn read_option_presence(options: json::Node?, name: const u8[:]) -> i64 {
    let value, valid = json::as_string(json::member(options, name));
    return if !valid { -1 } else if value.len > 0 { 1 } else { 0 };
}
