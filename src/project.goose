import packages;
import trivia;
import json;
import hash_table;
import libraries;
import diagnostics;
import options;

enum ModuleAssignmentMode { Unspecified, ESM, Preserve, CommonJS, Node }

enum ModuleDetectionMode { Unspecified, Auto, Force, Legacy }

enum EffectSeverity { Off, Warning, Error, Suggestion, Message }

enum EffectRule { Unknown, All, Unstable, SucceedVoid, SucceedOption, MapSome, CatchSucceed, SingleYield, PipeChain, TryCatch, AbortController, NestedRun, FlatmapCondition, FlatmapSequence, ConditionalRefail, ReturnInGen, UnusedDirective, UnnecessaryFail }

struct EffectRuleOptions {
    rule: EffectRule = EffectRule.Unknown,
    severity: EffectSeverity = EffectSeverity.Off,
    affects_exit: bool = false,
}

struct EffectOutputOptions {
    suggestions: bool = true,
    warning_exit: bool = true,
    error_exit: bool = true,
    suggestion_exit: bool = false,
}

struct EffectOptions {
    output: EffectOutputOptions = EffectOutputOptions {},
    unused_directive: EffectRuleOptions = EffectRuleOptions {},
    unstable: EffectRuleOptions = EffectRuleOptions {},
    succeed_void: EffectRuleOptions = EffectRuleOptions {},
    succeed_option: EffectRuleOptions = EffectRuleOptions {},
    map_some: EffectRuleOptions = EffectRuleOptions {},
    catch_succeed: EffectRuleOptions = EffectRuleOptions {},
    single_yield: EffectRuleOptions = EffectRuleOptions {},
    pipe_chain: EffectRuleOptions = EffectRuleOptions {},
    nested_run: EffectRuleOptions = EffectRuleOptions {},
    try_catch: EffectRuleOptions = EffectRuleOptions {},
    abort_controller: EffectRuleOptions = EffectRuleOptions {},
    flatmap_condition: EffectRuleOptions = EffectRuleOptions {},
    flatmap_sequence: EffectRuleOptions = EffectRuleOptions {},
    conditional_refail: EffectRuleOptions = EffectRuleOptions {},
    return_in_gen: EffectRuleOptions = EffectRuleOptions {},
    unnecessary_fail: EffectRuleOptions = EffectRuleOptions {},
    allowed: Span = Span { start: -1, end: -1 },
}

struct ProjectOptions {
    files: Span = Span { start: -1, end: -1 },
    include: Span = Span { start: -1, end: -1 },
    exclude: Span = Span { start: -1, end: -1 },
    // The include and exclude lists as JSON text, for TS18003.
    include_text: Span = Span { start: -1, end: -1 },
    exclude_text: Span = Span { start: -1, end: -1 },
    types: Span = Span { start: -1, end: -1 },
    type_roots: Span = Span { start: -1, end: -1 },
    path_mappings: Span = Span { start: -1, end: -1 },
    out_dir: Span = Span { start: -1, end: -1 },
    root_dir: Span = Span { start: -1, end: -1 },
    declaration_directory: Span = Span { start: -1, end: -1 },
    no_emit: i64 = -1,
    no_emit_on_error: i64 = -1,
    no_emit_helpers: i64 = -1,
    import_helpers: i64 = -1,
    experimental_decorators: i64 = -1,
    decorator_metadata: i64 = -1,
    declaration: i64 = -1,
    declaration_map: i64 = -1,
    isolated_declarations: i64 = -1,
    composite: i64 = -1,
    allow_ts_extensions: i64 = -1,
    allow_js: i64 = -1,
    resolve_json_module: i64 = -1,
    preserve_symlinks: i64 = -1,
    package_exports: i64 = -1,
    package_imports: i64 = -1,
    allow_arbitrary: i64 = -1,
    js_depth: i64 = -1,
    root_dirs: Span = Span { start: -1, end: -1 },
    module_suffixes: Span = Span { start: -1, end: -1 },
    conditions: Span = Span { start: -1, end: -1 },
    synthetic_default_imports: i64 = -1,
    module_interop: i64 = -1,
    check_js: i64 = -1,
    allow_umd_global_access: i64 = -1,
    jsx_mode: i64 = -1,
    jsx_import_source: Span = Span { start: -1, end: -1 },
    jsx_factory: Span = Span { start: -1, end: -1 },
    jsx_fragment_factory: Span = Span { start: -1, end: -1 },
    target_year: i64 = -1,
    define_class_fields: i64 = -1,
    removed_target: bool = false,
    // Canonical names, or empty when the option is unset.
    module_kind: const u8[:] = "",
    resolution_kind: const u8[:] = "",
    downlevel_iteration: bool = false,
    always_strict: i64 = -1,
    incremental: i64 = -1,
    source_map: i64 = -1,
    inline_source_map: i64 = -1,
    inline_sources: i64 = -1,
    emit_declaration_only: i64 = -1,
    rewrite_extensions: i64 = -1,
    base_url: Span = Span { start: -1, end: -1 },
    react_namespace: Span = Span { start: -1, end: -1 },
    // Only whether these strings are set matters to a check.
    out_file: i64 = -1,
    map_root: i64 = -1,
    source_root: i64 = -1,
    declaration_dir: i64 = -1,
    module_await: i64 = -1,
    import_options: bool = false,
    module_assignment: ModuleAssignmentMode = ModuleAssignmentMode.Unspecified,
    preserve_const_enums: i64 = -1,
    isolated_modules: i64 = -1,
    verbatim_module_syntax: i64 = -1,
    erasable_syntax_only: i64 = -1,
    module_detection: ModuleDetectionMode = ModuleDetectionMode.Unspecified,
    // Every bit of the library mask can be set, including the sign bit.
    has_libraries: bool = false,
    libraries: i64 = 0,
    library_globals: i64 = 0,
    disposable_library: i64 = -1,
    atomics_pause: bool = false,
    symbol_weak_keys: bool = false,
    set_methods: bool = false,
    no_lib: i64 = -1,
    skip_lib_check: i64 = -1,
    strict: i64 = -1,
    strict_null_checks: i64 = -1,
    strict_function_types: i64 = -1,
    strict_bind_call_apply: i64 = -1,
    strict_property_initialization: i64 = -1,
    unknown_catch: i64 = -1,
    exact_optional_property_types: i64 = -1,
    effect_diagnostics: i64 = -1,
    effect_rules: EffectOptions = EffectOptions {},
    no_implicit_any: i64 = -1,
    no_implicit_this: i64 = -1,
    allow_unreachable_code: i64 = -1,
    allow_unused_labels: i64 = -1,
    no_fallthrough_cases: i64 = -1,
    no_implicit_returns: i64 = -1,
    no_unused_locals: i64 = -1,
    no_unused_parameters: i64 = -1,
    no_unchecked_indexed_access: i64 = -1,
    no_unchecked_side_effect_imports: i64 = -1,
    no_implicit_override: i64 = -1,
    no_property_access_from_index_signature: i64 = -1,
}

struct ConfigLayer {
    path: Span,
    parents: Span,
    own: ProjectOptions,
    options: ProjectOptions = ProjectOptions {},
    active: bool = true,
}

struct ConfigFrame { config: i64, next: i64 }

root struct ProjectConfig {
    text: u8[>..] = [],
    paths: Span[>..] = [],
    mappings: PathMapping[>..] = [],
    layers: ConfigLayer[>..] = [],
    root_directory: Span = Span { start: 0, end: 0 },
    compiler_key: i64 = -1,
    // Properties of the root compilerOptions object, for program diagnostics.
    sites: OptionSite[>..] = [],
    issues: OptionIssue[>..] = [],
    // Problems with the root files and type libraries. These stop the build.
    root_issues: OptionIssue[>..] = [],
    messages: u8[>..] = [],
    // The files value and the references count in the root config, -1 if absent.
    files_value: i64 = -1,
    references: i64 = -1,
    root_source: u8[>..] = [],
    loaded: HashTable<const u8[:], i64>&,
    options: ProjectOptions = ProjectOptions {},
    failed: bool = false,
}

// JSONC normalization preserves byte offsets. TS5108 points at the value,
// TS5102 at the key, and inherited options at the root compilerOptions key.
fn option_offset(text: u8[>..]&, node: json::Node?, value: bool = true) -> i64 {
    if node == null { return -1; }
    let start = text.range_index(node.key);
    if start <= 0 { return -1; }
    if !value { return start - 1; }
    let colon = skip_trivia(text, start + node.key.len + 1).end;
    return skip_trivia(text, colon + 1).end;
}

fn valid_factory_name(name: const u8[:]) -> bool {
    var part = scan(name, 0);
    while part.kind == TokenKind.Identifier {
        let next = scan(name, part.end);
        if next.kind == TokenKind.End { return true; }
        if !spells(name, next, ".") { return false; }
        part = scan(name, next.end);
    }
    return false;
}

fn option_site(config: ProjectConfig&, first: const u8[:], second: const u8[:], on_key: bool) -> i64 {
    for site in config.sites {
        let name = config.text[site.name.start..site.name.end];
        if name == first || (second.len > 0 && name == second) { return if on_key { site.key } else { site.value }; }
    }
    return config.compiler_key;
}

// Name one or two options and point at whichever comes first in the root config.
fn option_error(config: ProjectConfig&, issues: OptionIssue[>..]&, first: const u8[:], second: const u8[:],
                code: i64, message: const u8[:], on_key: bool = true) {
    let position = DiagnosticPosition { offset: option_site(config, first, second, on_key), line: 0, column: 0 };
    add_option_issue(issues, config.messages, 0, position, code, message);
}

fn removed_option(config: ProjectConfig&, issues: OptionIssue[>..]&, name: const u8[:], value: const u8[:]) {
    let shown = if value.len > 0 { str(name, "=", value) } else { str(name) };
    option_error(config, issues, name, "", if value.len > 0 { 5108 } else { 5102 },
                 str("Option '", shown, "' has been removed. Please remove it from your configuration."), value.len == 0);
}

fn option_requires(config: ProjectConfig&, issues: OptionIssue[>..]&, option: const u8[:], required: const u8[:]) {
    option_error(config, issues, option, required, 5052,
                 str("Option '", option, "' cannot be specified without specifying option '", required, "'."));
}

fn option_requires_either(config: ProjectConfig&, issues: OptionIssue[>..]&, option: const u8[:], first: const u8[:],
                          second: const u8[:]) {
    option_error(config, issues, option, first, 5069,
                 str("Option '", option, "' cannot be specified without specifying option '", first, "' or option '", second, "'."));
}

fn option_conflicts(config: ProjectConfig&, issues: OptionIssue[>..]&, option: const u8[:], other: const u8[:]) {
    option_error(config, issues, option, other, 5053,
                 str("Option '", option, "' cannot be specified with option '", other, "'."));
}

fn check_jsx_mode(config: ProjectConfig&, issues: OptionIssue[>..]&, option: const u8[:], mode: const u8[:]) {
    option_error(config, issues, option, mode, 5089,
                 str("Option '", option, "' cannot be specified when option 'jsx' is '", mode, "'."));
}

fn check_jsx_options(config: ProjectConfig&, issues: OptionIssue[>..]&) {
    let options .= config.options;
    let automatic = options.jsx_mode == 2 || options.jsx_mode == 3;
    let mode = if options.jsx_mode == 3 { "react-jsxdev" } else { "react-jsx" };
    let factory = config.text[max(options.jsx_factory.start, 0)..max(options.jsx_factory.end, 0)];
    let fragment = config.text[max(options.jsx_fragment_factory.start, 0)..max(options.jsx_fragment_factory.end, 0)];
    let react_name = config.text[max(options.react_namespace.start, 0)..max(options.react_namespace.end, 0)];
    if factory.len > 0 {
        if react_name.len > 0 { option_conflicts(config, issues, "reactNamespace", "jsxFactory"); }
        if automatic { check_jsx_mode(config, issues, "jsxFactory", mode); }
        if !valid_factory_name(factory) {
            option_error(config, issues, "jsxFactory", "", 5067,
                         str("Invalid value for 'jsxFactory'. '", factory, "' is not a valid identifier or qualified-name."), false);
        }
    } else if react_name.len > 0 {
        let name = scan(react_name, 0);
        if name.kind != TokenKind.Identifier || name.start != 0 || name.end != react_name.len {
            option_error(config, issues, "reactNamespace", "", 5059,
                         str("Invalid value for '--reactNamespace'. '", react_name, "' is not a valid identifier."), false);
        }
    }
    if fragment.len > 0 {
        if factory.len == 0 { option_requires(config, issues, "jsxFragmentFactory", "jsxFactory"); }
        if automatic { check_jsx_mode(config, issues, "jsxFragmentFactory", mode); }
        if !valid_factory_name(fragment) {
            option_error(config, issues, "jsxFragmentFactory", "", 18035,
                         str("Invalid value for 'jsxFragmentFactory'. '", fragment, "' is not a valid identifier or qualified-name."), false);
        }
    }
    if react_name.len > 0 && automatic { check_jsx_mode(config, issues, "reactNamespace", mode); }
    if options.jsx_import_source.end > options.jsx_import_source.start && options.jsx_mode == 0 {
        check_jsx_mode(config, issues, "jsxImportSource", "react");
    }
}

// Removed resolution modes fall back to the mode the module option implies.
fn module_resolution(options: ProjectOptions) -> const u8[:] {
    let explicit = options.resolution_kind;
    if explicit.len > 0 && explicit != "Classic" && explicit != "node10" { return explicit; }
    if options.module_kind == "NodeNext" { return "NodeNext"; }
    return if starts_with(options.module_kind, "Node") { "Node16" } else { "Bundler" };
}

fn check_module_options(config: ProjectConfig&, issues: OptionIssue[>..]&) {
    let module = config.options.module_kind;
    let node_module = starts_with(module, "Node");
    let resolution = module_resolution(config.options);
    if resolution == "Bundler" && (node_module || module == "AMD" || module == "System" || module == "UMD") {
        option_error(config, issues, "moduleResolution", "", 5095,
                     "Option 'bundler' can only be used when 'module' is set to 'preserve', 'commonjs', or 'es2015' or later.", false);
    }
    if node_module && resolution == "Bundler" {
        option_error(config, issues, "moduleResolution", "", 5109,
                     str("Option 'moduleResolution' must be set to '", if module == "NodeNext" { module } else { "Node16" },
                         "' (or left unspecified) when option 'module' is set to '", module, "'."), false);
    } else if !node_module && resolution != "Bundler" {
        option_error(config, issues, "module", "", 5110,
                     str("Option 'module' must be set to '", resolution, "' when option 'moduleResolution' is set to '",
                         resolution, "'."), false);
    }
}

fn check_removed_options(config: ProjectConfig&, issues: OptionIssue[>..]&) {
    let options .= config.options;
    if options.base_url.start >= 0 {
        let url = config.text[options.base_url.start..options.base_url.end];
        var target: u8[>..] = [];
        if !starts_with(url, "./") && !starts_with(url, "../") { target.append("./"); }
        target.append(url);
        if target[target.len - 1] != '/' { target.push('/'); }
        target.push('*');
        var shown: u8[>..] = [];
        json::format_string(shown, target);
        option_error(config, issues, "baseUrl", "", 5102,
                     str("Option 'baseUrl' has been removed. Please remove it from your configuration.\n  Use '\"paths\": {\"*\": [",
                         shown, "]}' instead."));
    }
    if options.out_file == 1 { removed_option(config, issues, "outFile", ""); }
    if options.removed_target { removed_option(config, issues, "target", "ES5"); }
    let module = options.module_kind;
    if module == "AMD" || module == "System" || module == "UMD" { removed_option(config, issues, "module", module); }
    let resolution = options.resolution_kind;
    if resolution == "Classic" || resolution == "node10" { removed_option(config, issues, "moduleResolution", resolution); }
    if options.always_strict == 0 { removed_option(config, issues, "alwaysStrict", "false"); }
    if options.module_interop == 0 { removed_option(config, issues, "esModuleInterop", "false"); }
    if options.synthetic_default_imports == 0 { removed_option(config, issues, "allowSyntheticDefaultImports", "false"); }
    if options.downlevel_iteration { removed_option(config, issues, "downlevelIteration", ""); }
}

fn check_program_options(config: ProjectConfig&, issues: OptionIssue[>..]&) {
    check_removed_options(config, issues);
    check_jsx_options(config, issues);
    check_module_options(config, issues);
    let options .= config.options;
    let declarations = options.declaration == 1 || options.composite == 1;
    if options.strict_null_checks == 0 || (options.strict_null_checks < 0 && options.strict == 0) {
        if options.strict_property_initialization == 1 {
            option_requires(config, issues, "strictPropertyInitialization", "strictNullChecks");
        }
        if options.exact_optional_property_types == 1 {
            option_requires(config, issues, "exactOptionalPropertyTypes", "strictNullChecks");
        }
    }
    if options.isolated_declarations == 1 {
        if project_allows_js(options) { option_conflicts(config, issues, "allowJs", "isolatedDeclarations"); }
        if !declarations { option_requires_either(config, issues, "isolatedDeclarations", "declaration", "composite"); }
    }
    if options.inline_source_map == 1 {
        if options.source_map == 1 { option_conflicts(config, issues, "sourceMap", "inlineSourceMap"); }
        if options.map_root == 1 { option_conflicts(config, issues, "mapRoot", "inlineSourceMap"); }
    }
    if options.composite == 1 {
        if options.declaration == 0 {
            option_error(config, issues, "declaration", "", 6304, "Composite projects may not disable declaration emit.");
        }
        if options.incremental == 0 {
            option_error(config, issues, "declaration", "", 6379, "Composite projects may not disable incremental compilation.");
        }
    }
    if options.source_map != 1 && options.inline_source_map != 1 {
        // The unbalanced quote matches the reference message.
        if options.inline_sources == 1 {
            option_error(config, issues, "inlineSources", "", 5051,
                         "Option 'inlineSources can only be used when either option '--inlineSourceMap' or option '--sourceMap' is provided.");
        }
        if options.source_root == 1 {
            option_error(config, issues, "sourceRoot", "", 5051,
                         "Option 'sourceRoot can only be used when either option '--inlineSourceMap' or option '--sourceMap' is provided.");
        }
    }
    if options.map_root == 1 && options.source_map != 1 && options.declaration_map != 1 {
        option_requires_either(config, issues, "mapRoot", "sourceMap", "declarationMap");
    }
    if !declarations {
        if options.declaration_dir == 1 { option_requires_either(config, issues, "declarationDir", "declaration", "composite"); }
        if options.declaration_map == 1 { option_requires_either(config, issues, "declarationMap", "declaration", "composite"); }
        if options.emit_declaration_only == 1 {
            option_requires_either(config, issues, "emitDeclarationOnly", "declaration", "composite");
        }
    }
    if options.no_lib == 1 && options.has_libraries { option_conflicts(config, issues, "lib", "noLib"); }
    if options.preserve_const_enums == 0 && (options.isolated_modules == 1 || options.verbatim_module_syntax == 1) {
        let name = if options.verbatim_module_syntax == 1 { "verbatimModuleSyntax" } else { "isolatedModules" };
        option_error(config, issues, name, "preserveConstEnums", 5091,
                     str("Option 'preserveConstEnums' cannot be disabled when '", name, "' is enabled."));
    }
    if options.check_js == 1 && !project_allows_js(options) { option_requires(config, issues, "checkJs", "allowJs"); }
    if options.decorator_metadata == 1 && options.experimental_decorators != 1 {
        option_requires(config, issues, "emitDecoratorMetadata", "experimentalDecorators");
    }
    if options.allow_ts_extensions == 1 && options.no_emit != 1 && options.emit_declaration_only != 1 &&
       options.rewrite_extensions != 1 {
        option_error(config, issues, "allowImportingTsExtensions", "", 5096,
                     "Option 'allowImportingTsExtensions' can only be used when one of 'noEmit', 'emitDeclarationOnly', or 'rewriteRelativeImportExtensions' is set.",
                     false);
    }
}

fn collect_option_errors(config: ProjectConfig&, output: u8[>..]&) {
    var issues: OptionIssue[>..] = [];
    check_program_options(config, issues);
    issues.append(config.root_issues);
    if issues.len == 0 { return; }
    // Conversion errors are also reported when option checks stop the build.
    issues.append(config.issues);
    let layers = config.layers[..];
    let paths = config.text[..];
    let messages = config.messages[..];
    sort(issues) { a, b =>
        let located = a.position.line > 0 || a.position.offset >= 0;
        if located != (b.position.line > 0 || b.position.offset >= 0) { !located }
        else if a.layer != b.layer {
            let left = layers[a.layer].path;
            let right = layers[b.layer].path;
            compare(paths[left.start..left.end], paths[right.start..right.end]) < 0
        } else if a.position.offset != b.position.offset { a.position.offset < b.position.offset }
        else if a.code != b.code { a.code < b.code }
        else { compare(messages[a.message.start..a.message.end], messages[b.message.start..b.message.end]) < 0 }
    }
    var message = Diagnostics {};
    var position = DiagnosticPosition { offset: 0, line: 1, column: 1 };
    var previous = Span { start: 0, end: 0 };
    for issue in issues {
        let path = layers[issue.layer].path;
        let global = issue.position.line <= 0 && issue.position.offset < 0;
        let body = messages[issue.message.start..issue.message.end];
        if global && body == messages[previous.start..previous.end] { continue; }
        previous = issue.message;
        if issue.position.line > 0 {
            append_diagnostic_position(message, paths[path.start..path.end], issue.position);
        } else if issue.position.offset >= 0 {
            advance_position(position, config.root_source, issue.position.offset);
            append_diagnostic_position(message, paths[path.start..path.end], position);
        } else { message.text.append("error "); }
        message.text.append(messages[issue.message.start..issue.message.end]);
    }
    output.append(message.text);
}

fn config_error(config: ProjectConfig&, message: const u8[:], path: const u8[:]) {
    write_stdout(message);
    write_stdout(path);
    write_stdout("\n");
    config.failed = true;
}

// Leave offsets intact while adapting JSON syntax for the standard library parser.
fn normalize_json(input: const u8[:], output: u8[>..]&, strip_comments: bool) {
    var at = 0;
    var in_string = false;
    if input.len >= 3 && input[0] == 239 && input[1] == 187 && input[2] == 191 {
        output.append("   ");
        at = 3;
    }
    while at < input.len {
        let byte = input[at];
        if in_string {
            output.push(byte);
            at += 1;
            if byte == '"' { in_string = false; }
            else if byte == '\\' && at < input.len {
                output.push(input[at]);
                at += 1;
            }
        } else if strip_comments && byte == '/' && at + 1 < input.len &&
                  (input[at + 1] == '/' || input[at + 1] == '*') {
            let trivia = skip_trivia(input, at);
            if trivia.unterminated_comment {
                output.append(input[at..]);
                return;
            }
            while at < trivia.end {
                let next = input[at];
                output.push(if next == '\n' || next == '\r' { next } else { ' ' });
                at += 1;
            }
        } else {
            if byte == '"' { in_string = true; }
            var keep = byte;
            if byte == ',' {
                let next = skip_trivia(input, at + 1);
                if next.end < input.len && (input[next.end] == ']' || input[next.end] == '}') {
                    var previous = output.len - 1;
                    while previous >= 0 && output[previous] <= ' ' { previous -= 1; }
                    if previous >= 0 && output[previous] != '[' && output[previous] != '{' &&
                       output[previous] != ',' && output[previous] != ':' { keep = ' '; }
                }
            }
            output.push(keep);
            at += 1;
        }
    }
}

fn store_config_path(config: ProjectConfig&, base: const u8[:], path: const u8[:]) -> Span {
    let start = config.text.len;
    let marker = "${configDir}";
    if path.len >= marker.len && path[..marker.len] == marker &&
       (path.len == marker.len || path[marker.len] == '/') {
        let root = config.root_directory;
        let offset = min(marker.len + 1, path.len);
        append_relative_path(config.text[root.start..root.end], path[offset..], config.text);
    } else {
        append_relative_path(base, path, config.text);
    }
    return Span { start: start, end: config.text.len };
}

fn store_config_specifier(config: ProjectConfig&, path: const u8[:]) -> Span {
    let start = config.text.len;
    config.text.append(path);
    return Span { start: start, end: config.text.len };
}

fn read_path_mappings(config: ProjectConfig&, node: json::Node?, base: const u8[:]) -> Span {
    if node == null { return Span { start: -1, end: -1 }; }
    let start = config.mappings.len;
    match node.val {
        Obj => {
            let directory = store_config_path(config, "", base);
            var item = node.first;
            while item {
                let pattern = store_config_specifier(config, item.key);
                let targets = config.paths.len;
                match item.val {
                    Arr => {
                        var child = item.first;
                        while child {
                            let value, valid = json::as_string(child);
                            if valid { config.paths.push(store_config_specifier(config, value)); }
                            child .= child.next;
                        }
                    },
                    _ => {},
                }
                config.mappings.push(PathMapping {
                    pattern: pattern, targets: Span { start: targets, end: config.paths.len }, directory: directory,
                });
                item .= item.next;
            }
        },
        _ => {},
    }
    return Span { start: start, end: config.mappings.len };
}

fn read_config_paths(config: ProjectConfig&, node: json::Node?, base: const u8[:],
                     relative_paths: bool, allow_single: bool = false, converted: bool = false) -> Span {
    if node == null { return Span { start: -1, end: -1 }; }
    let start = config.paths.len;
    match node.val {
        Arr => {
            var child = node.first;
            while child {
                let path, valid = json::as_string(child);
                if valid {
                    let stored = if relative_paths { store_config_path(config, base, path) }
                                 else { store_config_specifier(config, path) };
                    config.paths.push(stored);
                }
                // Conversion has already reported a bad compilerOptions element.
                else if !converted { config_error(config, "Expected a path string in ", base); }
                child .= child.next;
            }
        },
        Str value => {
            if allow_single { config.paths.push(store_config_specifier(config, value.s)); }
            else { config_error(config, "Expected an array of paths in ", base); }
        },
        _ => { config_error(config, "Invalid config path list in ", base); },
    }
    return Span { start: start, end: config.paths.len };
}

fn append_json_string(output: u8[>..]&, value: const u8[:]) {
    output.push('"');
    for byte in value {
        if byte == '"' || byte == 92 { output.push(92); }
        output.push(byte);
    }
    output.push('"');
}

// Keep the path specs as written, relative to the root config's directory.
fn store_spec_text(config: ProjectConfig&, node: json::Node?, base: const u8[:]) -> Span {
    if node == null { return Span { start: -1, end: -1 }; }
    let root = config.root_directory;
    var prefix: u8[>..] = [];
    if starts_with(base, config.text[root.start..root.end]) { prefix.append(base[root.end - root.start..]); }
    else { prefix.append(base); }
    let start = config.text.len;
    config.text.push('[');
    var child = node.first;
    while child {
        let path, valid = json::as_string(child);
        if valid {
            if config.text[config.text.len - 1] != '[' { config.text.push(','); }
            if absolute_path(path) { append_json_string(config.text, path); }
            else { append_json_string(config.text, str(prefix, path)); }
        }
        child .= child.next;
    }
    config.text.push(']');
    return Span { start: start, end: config.text.len };
}

fn read_config_directory(config: ProjectConfig&, node: json::Node?, base: const u8[:]) -> Span {
    if node == null { return Span { start: -1, end: -1 }; }
    let value, valid = json::as_string(node);
    if !valid { return Span { start: -1, end: -1 }; }
    return store_config_path(config, base, value);
}

fn read_config_type_list(config: ProjectConfig&, node: json::Node?, base: const u8[:], roots: bool) -> Span {
    if node != null {
        match node.val {
            Null => { return Span { start: -2, end: -2 }; },
            Arr => {},
            _ => { return Span { start: -1, end: -1 }; },
        }
    }
    return read_config_paths(config, node, base, roots, false, true);
}

fn effect_bool(plugin: json::Node?, key: const u8[:], fallback: bool) -> bool {
    let flag, configured = json::as_bool(json::member(plugin, key));
    return if configured { flag } else { fallback };
}

fn effect_severity_setting(value: const u8[:]) -> EffectSeverity {
    var start = 0;
    var end = value.len;
    while start < end && value[start] <= ' ' { start += 1; }
    while end > start && value[end - 1] <= ' ' { end -= 1; }
    var name: u8[>..] = [];
    for byte in value[start..end] { name.push(if byte >= 'A' && byte <= 'Z' { byte + 32 } else { byte }); }
    if name == "off" || name == "skip-file" { return EffectSeverity.Off; }
    if name == "warning" || name == "warn" { return EffectSeverity.Warning; }
    if name == "suggestion" { return EffectSeverity.Suggestion; }
    if name == "message" { return EffectSeverity.Message; }
    return EffectSeverity.Error;
}

fn effect_allowed_apis(config: ProjectConfig&, plugin: json::Node?) -> Span {
    let node = json::member(plugin, "allowedUnstableApis");
    let absent = Span { start: -1, end: -1 };
    if node == null { return absent; }
    match node.val {
        Arr => {
            var child = node.first;
            while child {
                let _, valid = json::as_string(child);
                if !valid { return absent; }
                child .= child.next;
            }
        },
        _ => { return absent; },
    }
    return read_config_paths(config, node, "", false);
}

fn effect_rule_name(rule: EffectRule) -> const u8[:] {
    return match rule {
        Unstable => "unstableApiUsage",
        SucceedVoid => "effectSucceedWithVoid",
        SucceedOption => "preferSucceedSomeOrNone",
        MapSome => "mapSomeToAsSome",
        CatchSucceed => "catchToOrElseSucceed",
        SingleYield => "unnecessaryEffectGen",
        PipeChain => "unnecessaryPipeChain",
        TryCatch => "tryCatchInEffectGen",
        AbortController => "abortControllerInEffect",
        NestedRun => "runEffectInsideEffect",
        FlatmapCondition => "flatMapConditionalToFilterOrFail",
        FlatmapSequence => "flatMapIgnoredParamToAndThen",
        ConditionalRefail => "catchConditionalRefailToCatchIf",
        ReturnInGen => "returnEffectInGen",
        UnnecessaryFail => "unnecessaryFailYieldableError",
        UnusedDirective => "unusedDirective",
        All => "*", Unknown => "",
    };
}

fn effect_output_rule(rule: EffectRule, severity: EffectSeverity, output: EffectOutputOptions) -> EffectRuleOptions {
    let visible = severity != EffectSeverity.Suggestion || output.suggestions;
    let exits = match severity {
        Warning => output.warning_exit, Error => output.error_exit, Suggestion => output.suggestion_exit, _ => false,
    };
    return EffectRuleOptions { rule: rule, severity: if visible { severity } else { EffectSeverity.Off }, affects_exit: exits && visible };
}

fn effect_rule_options(plugin: json::Node?, rule: EffectRule, fallback: EffectSeverity, output: EffectOutputOptions) -> EffectRuleOptions {
    let configured, valid = json::as_string(json::member(json::member(plugin, "diagnosticSeverity"), effect_rule_name(rule)));
    return effect_output_rule(rule, if valid { effect_severity_setting(configured) } else { fallback }, output);
}

fn config_target_year(target: const u8[:]) -> i64 {
    if ascii_equal_folded(target, "esnext") { return 9999; }
    if ascii_equal_folded(target, "es6") { return 2015; }
    if target.len != 6 || !ascii_equal_folded(target[..2], "es") { return 0; }
    var year = 0;
    for byte in target[2..] {
        if !decimal_digit(byte) { return 0; }
        year = year * 10 + byte - '0';
    }
    return year;
}

// Only the ES2023 collection fragment augments WeakKeyTypes with symbol.
// Later bundles include the fragment, but later collection fragments do not.
fn provides_symbol_weak_keys(name: const u8[:]) -> bool {
    let year = config_target_year(name);
    return ascii_equal_folded(name, "es2023.collection") || year == 9999 || (year >= 2023 && year <= 2026);
}

fn provides_set_methods(name: const u8[:]) -> bool {
    let year = config_target_year(name);
    return ascii_equal_folded(name, "es2025.collection") || year == 9999 || (year >= 2025 && year <= 2026);
}

fn read_effect_diagnostics(config: ProjectConfig&, plugins: json::Node?) -> i64, EffectOptions {
    var options = EffectOptions {};
    if plugins == null { return -1, options; }
    match plugins.val {
        Arr => {
            var plugin = plugins.first;
            while plugin {
                let name, _ = json::as_string(json::member(plugin, "name"));
                if name == "@effect/language-service" {
                    let settings = json::member(plugin, "diagnosticSeverity");
                    if settings != null {
                        match settings.val { Null => { return 0, options; }, _ => {}, }
                    }
                    let diagnostics, configured = json::as_bool(json::member(plugin, "diagnostics"));
                    options.output = EffectOutputOptions {
                        suggestions: effect_bool(plugin, "includeSuggestionsInTsc", true),
                        warning_exit: !effect_bool(plugin, "ignoreEffectWarningsInTscExitCode", false),
                        error_exit: !effect_bool(plugin, "ignoreEffectErrorsInTscExitCode", false),
                        suggestion_exit: !effect_bool(plugin, "ignoreEffectSuggestionsInTscExitCode", true),
                    };
                    options.unstable = effect_rule_options(plugin, EffectRule.Unstable, EffectSeverity.Warning, options.output);
                    options.succeed_void = effect_rule_options(plugin, EffectRule.SucceedVoid, EffectSeverity.Suggestion, options.output);
                    options.succeed_option = effect_rule_options(plugin, EffectRule.SucceedOption, EffectSeverity.Suggestion, options.output);
                    options.map_some = effect_rule_options(plugin, EffectRule.MapSome, EffectSeverity.Suggestion, options.output);
                    options.catch_succeed = effect_rule_options(plugin, EffectRule.CatchSucceed, EffectSeverity.Suggestion, options.output);
                    options.single_yield = effect_rule_options(plugin, EffectRule.SingleYield, EffectSeverity.Suggestion, options.output);
                    options.pipe_chain = effect_rule_options(plugin, EffectRule.PipeChain, EffectSeverity.Suggestion, options.output);
                    options.try_catch = effect_rule_options(plugin, EffectRule.TryCatch, EffectSeverity.Suggestion, options.output);
                    options.abort_controller = effect_rule_options(plugin, EffectRule.AbortController, EffectSeverity.Suggestion, options.output);
                    options.nested_run = effect_rule_options(plugin, EffectRule.NestedRun, EffectSeverity.Suggestion, options.output);
                    options.flatmap_condition = effect_rule_options(plugin, EffectRule.FlatmapCondition, EffectSeverity.Suggestion, options.output);
                    options.flatmap_sequence = effect_rule_options(plugin, EffectRule.FlatmapSequence, EffectSeverity.Suggestion, options.output);
                    options.conditional_refail = effect_rule_options(plugin, EffectRule.ConditionalRefail, EffectSeverity.Suggestion, options.output);
                    options.return_in_gen = effect_rule_options(plugin, EffectRule.ReturnInGen, EffectSeverity.Suggestion, options.output);
                    options.unnecessary_fail = effect_rule_options(plugin, EffectRule.UnnecessaryFail, EffectSeverity.Suggestion, options.output);
                    options.unused_directive = effect_rule_options(plugin, EffectRule.UnusedDirective, EffectSeverity.Warning, options.output);
                    options.allowed = effect_allowed_apis(config, plugin);
                    return if !configured || diagnostics { 1 } else { 0 }, options;
                }
                plugin .= plugin.next;
            }
            return 0, options;
        },
        _ => { return -1, options; },
    }
}

fn remember_config(config: ProjectConfig&, path: const u8[:]) -> i64 {
    var raw: u8[>..] = [];
    if !read_file(path, raw) {
        config_error(config, "Could not read config file ", path);
        return -1;
    }
    var text: u8[>..] = [];
    normalize_json(raw, text, true);
    var nodes: json::Node[>..] = [];
    var decoded: u8[>..] = [];
    let root, error = json::parse(text, nodes, decoded);
    if root == null {
        config_error(config, str(error, " in "), path);
        return -1;
    }
    match root.val {
        Obj => {},
        _ => { config_error(config, "Expected a config object in ", path); return -1; },
    }
    let compiler = json::member(root, "compilerOptions");
    let layer = config.layers.len;
    if layer == 0 {
        config.compiler_key = option_offset(text, compiler, false);
        config.root_source.append(raw);
        let references = json::member(root, "references");
        if references != null {
            config.references = 0;
            var reference = references.first;
            while reference { config.references += 1; reference .= reference.next; }
        }
        config.files_value = option_offset(text, json::member(root, "files"));
        if compiler != null {
            var property = compiler.first;
            while property {
                config.sites.push(OptionSite {
                    name: store_config_specifier(config, property.key),
                    key: option_offset(text, property, false), value: option_offset(text, property),
                });
                property .= property.next;
            }
        }
    }
    convert_options(raw, text, compiler, layer, config.issues, config.messages);
    let base = path[..directory_end(path)];
    let files = read_config_paths(config, json::member(root, "files"), base, true);
    let include = read_config_paths(config, json::member(root, "include"), base, true);
    let exclude = read_config_paths(config, json::member(root, "exclude"), base, true);
    let include_text = store_spec_text(config, json::member(root, "include"), base);
    let exclude_text = store_spec_text(config, json::member(root, "exclude"), base);
    let parents = read_config_paths(config, json::member(root, "extends"), base, false, true);
    let types = read_config_type_list(config, json::member(compiler, "types"), base, false);
    let type_roots = read_config_type_list(config, json::member(compiler, "typeRoots"), base, true);
    let mappings = read_path_mappings(config, json::member(compiler, "paths"), base);
    let out_dir = read_config_directory(config, json::member(compiler, "outDir"), base);
    let declaration_directory = read_config_directory(config, json::member(compiler, "declarationDir"), base);
    let root_dir = read_config_directory(config, json::member(compiler, "rootDir"), base);
    let no_emit = read_option_bool(compiler, "noEmit");
    let no_emit_on_error = read_option_bool(compiler, "noEmitOnError");
    let allow_ts_extensions = read_option_bool(compiler, "allowImportingTsExtensions");
    let jsx = json::member(compiler, "jsx");
    var jsx_mode = -1;
    if jsx != null {
        let mode, valid = json::as_string(jsx);
        if valid {
            jsx_mode = if ascii_equal_folded(mode, "preserve") { 1 }
                       else if ascii_equal_folded(mode, "react-jsx") { 2 }
                       else if ascii_equal_folded(mode, "react-jsxdev") { 3 }
                       else if ascii_equal_folded(mode, "react-native") { 4 }
                       else if ascii_equal_folded(mode, "react") { 0 } else { -1 };
        }
    }
    let import_source, has_import_source = json::as_string(json::member(compiler, "jsxImportSource"));
    let jsx_import_source = if has_import_source { store_config_specifier(config, import_source) }
                            else { Span { start: -1, end: -1 } };
    let factory, has_factory = json::as_string(json::member(compiler, "jsxFactory"));
    let fragment, has_fragment = json::as_string(json::member(compiler, "jsxFragmentFactory"));
    let jsx_factory = if has_factory { store_config_specifier(config, factory) } else { Span { start: -1, end: -1 } };
    let jsx_fragment = if has_fragment { store_config_specifier(config, fragment) } else { Span { start: -1, end: -1 } };
    let react_name, has_namespace = json::as_string(json::member(compiler, "reactNamespace"));
    let react_namespace = if has_namespace { store_config_specifier(config, react_name) } else { Span { start: -1, end: -1 } };
    let url, has_url = json::as_string(json::member(compiler, "baseUrl"));
    let base_url = if has_url { store_config_path(config, "", url) } else { Span { start: -1, end: -1 } };
    let target, valid_target = json::as_string(json::member(compiler, "target"));
    let target_year = if valid_target && option_accepts("target", target) { config_target_year(target) } else { -1 };
    let removed_target = valid_target && ascii_equal_folded(target, "es5");
    var module_await = -1;
    var import_options = false;
    var module_assignment = ModuleAssignmentMode.Unspecified;
    let module, _ = json::as_string(json::member(compiler, "module"));
    let module_kind = canonical_value(MODULE_KINDS, module);
    if module_kind.len > 0 {
        let node = starts_with(module_kind, "Node");
        import_options = module_kind == "ESNext" || module_kind == "Preserve" || node;
        module_await = if module_kind == "ES2022" || module_kind == "System" || import_options { 1 } else { 0 };
        module_assignment = if module_kind == "Preserve" { ModuleAssignmentMode.Preserve }
                            else if module_kind == "CommonJS" { ModuleAssignmentMode.CommonJS }
                            else if node { ModuleAssignmentMode.Node } else { ModuleAssignmentMode.ESM };
    }
    let resolution, _ = json::as_string(json::member(compiler, "moduleResolution"));
    let resolution_kind = canonical_value(RESOLUTION_KINDS, resolution);
    let js_depth, has_js_depth = json::as_i64(json::member(compiler, "maxNodeModuleJsDepth"));
    let detection, valid_detection = json::as_string(json::member(compiler, "moduleDetection"));
    let module_detection = if !valid_detection { ModuleDetectionMode.Unspecified }
                           else if ascii_equal_folded(detection, "force") { ModuleDetectionMode.Force }
                           else if ascii_equal_folded(detection, "legacy") { ModuleDetectionMode.Legacy }
                           else { ModuleDetectionMode.Auto };
    let no_lib = read_option_bool(compiler, "noLib");
    let strict = read_option_bool(compiler, "strict");
    let no_implicit_any = read_option_bool(compiler, "noImplicitAny");
    let no_unchecked_indexed_access = read_option_bool(compiler, "noUncheckedIndexedAccess");
    var has_libraries = false;
    var library_mask: i64 = 0;
    var library_globals: i64 = 0;
    var disposable_library = -1;
    var atomics_pause = false;
    var symbol_weak_keys = false;
    var set_methods = false;
    let library_node = json::member(compiler, "lib");
    if library_node != null {
        match library_node.val {
            Arr => {
                var selected: i64 = 0;
                has_libraries = true;
                disposable_library = 0;
                var item = library_node.first;
                while item {
                    let name, valid = json::as_string(item);
                    if valid {
                        var lower: u8[>..] = [];
                        for byte in name { lower.push(if byte >= 'A' && byte <= 'Z' { byte + 32 } else { byte }); }
                        selected |= library_option(lower);
                        library_globals |= component_global_types(lower);
                        if lower[..] == "esnext.disposable" || lower[..] == "esnext" { disposable_library = 1; }
                        if lower[..] == "esnext.sharedmemory" || lower[..] == "esnext" { atomics_pause = true; }
                        if provides_symbol_weak_keys(lower) { symbol_weak_keys = true; }
                        if provides_set_methods(lower) { set_methods = true; }
                    }
                    item .= item.next;
                }
                library_mask = selected;
            },
            _ => {},
        }
    }
    let effect, effect_rules = read_effect_diagnostics(config, json::member(compiler, "plugins"));
    let path_start = config.text.len;
    config.text.append(path);
    let path_end = config.text.len;
    let index = config.layers.len;
    insert(config.loaded, config.text[path_start..path_end], index);
    config.layers.push(ConfigLayer {
        path: Span { start: path_start, end: path_end }, parents: parents,
        own: ProjectOptions {
            files: files, include: include, exclude: exclude, include_text: include_text, exclude_text: exclude_text,
            declaration_directory: declaration_directory, out_dir: out_dir, root_dir: root_dir,
            types: types, type_roots: type_roots,
            path_mappings: mappings,
            no_emit: no_emit, no_emit_on_error: no_emit_on_error,
            no_emit_helpers: read_option_bool(compiler, "noEmitHelpers"),
            import_helpers: read_option_bool(compiler, "importHelpers"),
            experimental_decorators: read_option_bool(compiler, "experimentalDecorators"),
            decorator_metadata: read_option_bool(compiler, "emitDecoratorMetadata"),
            declaration: read_option_bool(compiler, "declaration"),
            declaration_map: read_option_bool(compiler, "declarationMap"),
            isolated_declarations: read_option_bool(compiler, "isolatedDeclarations"),
            composite: read_option_bool(compiler, "composite"),
            allow_ts_extensions: allow_ts_extensions,
            allow_js: read_option_bool(compiler, "allowJs"),
            resolve_json_module: read_option_bool(compiler, "resolveJsonModule"),
            preserve_symlinks: read_option_bool(compiler, "preserveSymlinks"),
            package_exports: read_option_bool(compiler, "resolvePackageJsonExports"),
            package_imports: read_option_bool(compiler, "resolvePackageJsonImports"),
            allow_arbitrary: read_option_bool(compiler, "allowArbitraryExtensions"),
            js_depth: if has_js_depth { js_depth } else { -1 },
            root_dirs: read_config_paths(config, json::member(compiler, "rootDirs"), base, true, false, true),
            module_suffixes: read_config_paths(config, json::member(compiler, "moduleSuffixes"), base, false, false, true),
            conditions: read_config_paths(config, json::member(compiler, "customConditions"), base, false, false, true),
            synthetic_default_imports: read_option_bool(compiler, "allowSyntheticDefaultImports"),
            module_interop: read_option_bool(compiler, "esModuleInterop"),
            check_js: read_option_bool(compiler, "checkJs"),
            allow_umd_global_access: read_option_bool(compiler, "allowUmdGlobalAccess"),
            jsx_mode: jsx_mode, jsx_import_source: jsx_import_source,
            jsx_factory: jsx_factory, jsx_fragment_factory: jsx_fragment,
            target_year: target_year,
            define_class_fields: read_option_bool(compiler, "useDefineForClassFields"),
            removed_target: removed_target, module_kind: module_kind, resolution_kind: resolution_kind,
            downlevel_iteration: read_option_bool(compiler, "downlevelIteration") >= 0,
            always_strict: read_option_bool(compiler, "alwaysStrict"),
            incremental: read_option_bool(compiler, "incremental"),
            source_map: read_option_bool(compiler, "sourceMap"),
            inline_source_map: read_option_bool(compiler, "inlineSourceMap"),
            inline_sources: read_option_bool(compiler, "inlineSources"),
            emit_declaration_only: read_option_bool(compiler, "emitDeclarationOnly"),
            rewrite_extensions: read_option_bool(compiler, "rewriteRelativeImportExtensions"),
            base_url: base_url, react_namespace: react_namespace,
            out_file: read_option_presence(compiler, "outFile"),
            map_root: read_option_presence(compiler, "mapRoot"),
            source_root: read_option_presence(compiler, "sourceRoot"),
            declaration_dir: read_option_presence(compiler, "declarationDir"),
            module_await: module_await, import_options: import_options, module_assignment: module_assignment,
            preserve_const_enums: read_option_bool(compiler, "preserveConstEnums"),
            isolated_modules: read_option_bool(compiler, "isolatedModules"),
            verbatim_module_syntax: read_option_bool(compiler, "verbatimModuleSyntax"),
            erasable_syntax_only: read_option_bool(compiler, "erasableSyntaxOnly"),
            module_detection: module_detection,
            has_libraries: has_libraries, libraries: library_mask, disposable_library: disposable_library, no_lib: no_lib,
            library_globals: library_globals,
            atomics_pause: atomics_pause,
            symbol_weak_keys: symbol_weak_keys,
            set_methods: set_methods,
            skip_lib_check: read_option_bool(compiler, "skipLibCheck"),
            strict: strict,
            strict_null_checks: read_option_bool(compiler, "strictNullChecks"),
            strict_function_types: read_option_bool(compiler, "strictFunctionTypes"),
            strict_bind_call_apply: read_option_bool(compiler, "strictBindCallApply"),
            strict_property_initialization: read_option_bool(compiler, "strictPropertyInitialization"),
            unknown_catch: read_option_bool(compiler, "useUnknownInCatchVariables"),
            exact_optional_property_types: read_option_bool(compiler, "exactOptionalPropertyTypes"),
            effect_diagnostics: effect, effect_rules: effect_rules,
            no_implicit_any: no_implicit_any,
            no_implicit_this: read_option_bool(compiler, "noImplicitThis"),
            allow_unreachable_code: read_option_bool(compiler, "allowUnreachableCode"),
            allow_unused_labels: read_option_bool(compiler, "allowUnusedLabels"),
            no_fallthrough_cases: read_option_bool(compiler, "noFallthroughCasesInSwitch"),
            no_implicit_returns: read_option_bool(compiler, "noImplicitReturns"),
            no_unused_locals: read_option_bool(compiler, "noUnusedLocals"),
            no_unused_parameters: read_option_bool(compiler, "noUnusedParameters"),
            no_unchecked_indexed_access: no_unchecked_indexed_access,
            no_unchecked_side_effect_imports: read_option_bool(compiler, "noUncheckedSideEffectImports"),
            no_implicit_override: read_option_bool(compiler, "noImplicitOverride"),
            no_property_access_from_index_signature:
                read_option_bool(compiler, "noPropertyAccessFromIndexSignature"),
        },
    });
    return index;
}

fn merge_config(base: ProjectOptions&, override: ProjectOptions) {
    if override.files.start >= 0 { base.files = override.files; }
    if override.include.start >= 0 { base.include = override.include; base.include_text = override.include_text; }
    if override.exclude.start >= 0 { base.exclude = override.exclude; base.exclude_text = override.exclude_text; }
    if override.declaration_directory.start >= 0 { base.declaration_directory = override.declaration_directory; }
    if override.types.start != -1 { base.types = override.types; }
    if override.type_roots.start != -1 { base.type_roots = override.type_roots; }
    if override.path_mappings.start >= 0 { base.path_mappings = override.path_mappings; }
    if override.out_dir.start >= 0 { base.out_dir = override.out_dir; }
    if override.root_dir.start >= 0 { base.root_dir = override.root_dir; }
    if override.no_emit >= 0 { base.no_emit = override.no_emit; }
    if override.no_emit_on_error >= 0 { base.no_emit_on_error = override.no_emit_on_error; }
    if override.no_emit_helpers >= 0 { base.no_emit_helpers = override.no_emit_helpers; }
    if override.import_helpers >= 0 { base.import_helpers = override.import_helpers; }
    if override.experimental_decorators >= 0 { base.experimental_decorators = override.experimental_decorators; }
    if override.decorator_metadata >= 0 { base.decorator_metadata = override.decorator_metadata; }
    if override.declaration >= 0 { base.declaration = override.declaration; }
    if override.declaration_map >= 0 { base.declaration_map = override.declaration_map; }
    if override.isolated_declarations >= 0 { base.isolated_declarations = override.isolated_declarations; }
    if override.composite >= 0 { base.composite = override.composite; }
    if override.allow_ts_extensions >= 0 { base.allow_ts_extensions = override.allow_ts_extensions; }
    if override.allow_js >= 0 { base.allow_js = override.allow_js; }
    if override.resolve_json_module >= 0 { base.resolve_json_module = override.resolve_json_module; }
    if override.preserve_symlinks >= 0 { base.preserve_symlinks = override.preserve_symlinks; }
    if override.resolution_kind.len > 0 { base.resolution_kind = override.resolution_kind; }
    if override.package_exports >= 0 { base.package_exports = override.package_exports; }
    if override.synthetic_default_imports >= 0 { base.synthetic_default_imports = override.synthetic_default_imports; }
    if override.module_interop >= 0 { base.module_interop = override.module_interop; }
    if override.package_imports >= 0 { base.package_imports = override.package_imports; }
    if override.allow_arbitrary >= 0 { base.allow_arbitrary = override.allow_arbitrary; }
    if override.js_depth >= 0 { base.js_depth = override.js_depth; }
    if override.root_dirs.start >= 0 { base.root_dirs = override.root_dirs; }
    if override.module_suffixes.start >= 0 { base.module_suffixes = override.module_suffixes; }
    if override.conditions.start >= 0 { base.conditions = override.conditions; }
    if override.check_js >= 0 { base.check_js = override.check_js; }
    if override.allow_umd_global_access >= 0 { base.allow_umd_global_access = override.allow_umd_global_access; }
    if override.jsx_mode >= 0 { base.jsx_mode = override.jsx_mode; }
    if override.jsx_import_source.start >= 0 { base.jsx_import_source = override.jsx_import_source; }
    if override.jsx_factory.start >= 0 { base.jsx_factory = override.jsx_factory; }
    if override.jsx_fragment_factory.start >= 0 { base.jsx_fragment_factory = override.jsx_fragment_factory; }
    if override.define_class_fields >= 0 { base.define_class_fields = override.define_class_fields; }
    if override.target_year >= 0 {
        base.target_year = override.target_year;
        base.removed_target = override.removed_target;
    }
    if override.downlevel_iteration { base.downlevel_iteration = true; }
    if override.always_strict >= 0 { base.always_strict = override.always_strict; }
    if override.incremental >= 0 { base.incremental = override.incremental; }
    if override.source_map >= 0 { base.source_map = override.source_map; }
    if override.inline_source_map >= 0 { base.inline_source_map = override.inline_source_map; }
    if override.inline_sources >= 0 { base.inline_sources = override.inline_sources; }
    if override.emit_declaration_only >= 0 { base.emit_declaration_only = override.emit_declaration_only; }
    if override.rewrite_extensions >= 0 { base.rewrite_extensions = override.rewrite_extensions; }
    if override.out_file >= 0 { base.out_file = override.out_file; }
    if override.map_root >= 0 { base.map_root = override.map_root; }
    if override.source_root >= 0 { base.source_root = override.source_root; }
    if override.declaration_dir >= 0 { base.declaration_dir = override.declaration_dir; }
    if override.base_url.start >= 0 { base.base_url = override.base_url; }
    if override.react_namespace.start >= 0 { base.react_namespace = override.react_namespace; }
    if override.module_await >= 0 { base.module_await = override.module_await; }
    if override.module_assignment != ModuleAssignmentMode.Unspecified {
        base.import_options = override.import_options;
        base.module_assignment = override.module_assignment;
        base.module_kind = override.module_kind;
    }
    if override.preserve_const_enums >= 0 { base.preserve_const_enums = override.preserve_const_enums; }
    if override.isolated_modules >= 0 { base.isolated_modules = override.isolated_modules; }
    if override.verbatim_module_syntax >= 0 { base.verbatim_module_syntax = override.verbatim_module_syntax; }
    if override.erasable_syntax_only >= 0 { base.erasable_syntax_only = override.erasable_syntax_only; }
    if override.module_detection != ModuleDetectionMode.Unspecified {
        base.module_detection = override.module_detection;
    }
    if override.has_libraries {
        base.has_libraries = true;
        base.libraries = override.libraries;
        base.library_globals = override.library_globals;
        base.atomics_pause = override.atomics_pause;
        base.symbol_weak_keys = override.symbol_weak_keys;
        base.set_methods = override.set_methods;
    }
    if override.disposable_library >= 0 { base.disposable_library = override.disposable_library; }
    if override.no_lib >= 0 { base.no_lib = override.no_lib; }
    if override.skip_lib_check >= 0 { base.skip_lib_check = override.skip_lib_check; }
    if override.strict >= 0 { base.strict = override.strict; }
    if override.strict_null_checks >= 0 { base.strict_null_checks = override.strict_null_checks; }
    if override.strict_function_types >= 0 { base.strict_function_types = override.strict_function_types; }
    if override.strict_bind_call_apply >= 0 { base.strict_bind_call_apply = override.strict_bind_call_apply; }
    if override.strict_property_initialization >= 0 { base.strict_property_initialization = override.strict_property_initialization; }
    if override.unknown_catch >= 0 { base.unknown_catch = override.unknown_catch; }
    if override.exact_optional_property_types >= 0 { base.exact_optional_property_types = override.exact_optional_property_types; }
    if override.effect_diagnostics >= 0 {
        base.effect_diagnostics = override.effect_diagnostics;
        base.effect_rules = override.effect_rules;
    }
    if override.no_implicit_any >= 0 { base.no_implicit_any = override.no_implicit_any; }
    if override.no_implicit_this >= 0 { base.no_implicit_this = override.no_implicit_this; }
    if override.allow_unreachable_code >= 0 { base.allow_unreachable_code = override.allow_unreachable_code; }
    if override.allow_unused_labels >= 0 { base.allow_unused_labels = override.allow_unused_labels; }
    if override.no_fallthrough_cases >= 0 { base.no_fallthrough_cases = override.no_fallthrough_cases; }
    if override.no_implicit_returns >= 0 { base.no_implicit_returns = override.no_implicit_returns; }
    if override.no_unused_locals >= 0 { base.no_unused_locals = override.no_unused_locals; }
    if override.no_unused_parameters >= 0 { base.no_unused_parameters = override.no_unused_parameters; }
    if override.no_implicit_override >= 0 { base.no_implicit_override = override.no_implicit_override; }
    if override.no_property_access_from_index_signature >= 0 {
        base.no_property_access_from_index_signature = override.no_property_access_from_index_signature;
    }
    if override.no_unchecked_indexed_access >= 0 {
        base.no_unchecked_indexed_access = override.no_unchecked_indexed_access;
    }
    if override.no_unchecked_side_effect_imports >= 0 {
        base.no_unchecked_side_effect_imports = override.no_unchecked_side_effect_imports;
    }
}

fn parent_config(config: ProjectConfig&, resolver: PackageResolver&, importer: Span, specifier: Span) -> i64 {
    let source = config.text[specifier.start..specifier.end];
    var path: u8[>..] = [];
    let containing_file = config.text[importer.start..importer.end];
    let found, external = resolve_package_path(resolver, containing_file, source, ResolutionKind.Config, path);
    if !found {
        config_error(config, "Could not resolve extended config ", source);
        return -1;
    }
    let existing = get(config.loaded, path);
    if existing != null {
        let index: i64 = existing;
        if config.layers[index].active {
            config_error(config, "Circular tsconfig inheritance involving ", path);
            return -1;
        }
        return index;
    }
    return remember_config(config, path);
}

fn load_project(config: ProjectConfig&, requested: const u8[:]) -> bool {
    var path: u8[>..] = [];
    append_normal_path(requested, path);
    let directory = path.len == 0 || is_dir(path);
    if directory {
        if path.len > 0 && path[path.len - 1] != '/' { path.push('/'); }
        path.append("tsconfig.json");
    }
    if !file_exists(path) {
        if directory {
            config_error(config, "error TS5081: Cannot find a tsconfig.json file at the current directory: ", str(path, "."));
        } else {
            config_error(config, "error TS5058: The specified path does not exist: '", str(path, "'."));
        }
        return false;
    }
    config.root_directory = store_config_path(config, "", path[..directory_end(path)]);
    if remember_config(config, path) < 0 || config.failed { return false; }

    var resolver_package_searches = HashTable<ResolutionName, PackageSearch> {};
    var resolver_module_ancestry = HashTable<const u8[:], i64> {};
    var resolver_scope_ancestry = HashTable<const u8[:], i64> {};
    var resolver_package_directories = HashTable<const u8[:], bool> {};
    var resolver_package_types = HashTable<const u8[:], bool> {};
    var resolver_manifests = HashTable<const u8[:], i64> {};
    var resolver_import_directories = HashTable<const u8[:], i64> {};
    var resolver_cache = HashTable<ResolutionName, CachedResolution> {};
    var resolver = PackageResolver {
        manifests: resolver_manifests,
        package_searches: resolver_package_searches,
        module_ancestry: resolver_module_ancestry,
        scope_ancestry: resolver_scope_ancestry,
        package_directories: resolver_package_directories,
        package_types: resolver_package_types,
        import_directories: resolver_import_directories,
        cache: resolver_cache,
    };
    var stack: ConfigFrame[>..<] = [];
    stack.push(ConfigFrame { config: 0, next: config.layers[0].parents.start });
    while stack.len > 0 {
        let top = stack.len - 1;
        let current = stack[top];
        let layer = config.layers[current.config];
        if current.next == layer.parents.end {
            merge_config(config.layers[current.config].options, layer.own);
            config.layers[current.config].active = false;
            stack.pop();
            if stack.len > 0 {
                let parent = stack[stack.len - 1].config;
                merge_config(config.layers[parent].options, config.layers[current.config].options);
            }
            continue;
        }
        stack[top].next += 1;
        let count = config.layers.len;
        let parent = parent_config(config, resolver, layer.path, config.paths[current.next]);
        if parent < 0 || config.failed { return false; }
        if parent < count {
            merge_config(config.layers[current.config].options, config.layers[parent].options);
        } else {
            stack.push(ConfigFrame { config: parent, next: config.layers[parent].parents.start });
        }
    }
    config.options = config.layers[0].options;
    return true;
}

enum PatternMode { File, Directory, Exclude }

fn wildcard_index(pattern: const u8[:]) -> i64 {
    for index in pattern.len {
        if pattern[index] == '*' || pattern[index] == '?' { return index; }
    }
    return -1;
}

fn component_end(path: const u8[:]) -> i64 {
    var end = 0;
    while end < path.len && path[end] != '/' { end += 1; }
    return end;
}

fn component_matches(pattern: const u8[:], name: const u8[:]) -> bool {
    var p = 0;
    var n = 0;
    var star = -1;
    var retry = 0;
    while n < name.len {
        if p < pattern.len && pattern[p] == '*' {
            star = p;
            retry = n;
            p += 1;
        } else if p < pattern.len && (pattern[p] == '?' || pattern[p] == name[n]) {
            p += 1;
            n += 1;
        } else if star >= 0 {
            retry += 1;
            n = retry;
            p = star + 1;
        } else {
            return false;
        }
    }
    while p < pattern.len && pattern[p] == '*' { p += 1; }
    return p == pattern.len;
}

fn wildcard_directory(name: const u8[:]) -> bool {
    return (name.len == 0 || name[0] != '.') &&
           name != "node_modules" && name != "bower_components" && name != "jspm_packages";
}

recursive fn matches_path(pattern: const u8[:], path: const u8[:], mode: PatternMode) -> bool {
    if pattern.len == 0 { return path.len == 0 || mode == PatternMode.Exclude; }
    if path.len == 0 && mode == PatternMode.Directory { return true; }
    let pattern_end = component_end(pattern);
    let path_end = component_end(path);
    let first = pattern[..pattern_end];
    let name = path[..path_end];
    let tail = pattern[min(pattern_end + 1, pattern.len)..];
    let rest = path[min(path_end + 1, path.len)..];
    if first == "**" {
        if matches_path(tail, path, mode) { return true; }
        return path.len > 0 && (mode == PatternMode.Exclude || wildcard_directory(name)) &&
               matches_path(pattern, rest, mode);
    }
    if path.len == 0 { return false; }
    if mode != PatternMode.Exclude && wildcard_index(first) >= 0 {
        if name.len > 0 && name[0] == '.' && first[0] != '.' { return false; }
        if (rest.len > 0 || mode == PatternMode.Directory) && !wildcard_directory(name) &&
           (name.len == 0 || name[0] != '.') {
            return false;
        }
    }
    return component_matches(first, name) && matches_path(tail, rest, mode);
}

fn project_excludes(config: ProjectConfig&, path: const u8[:]) -> bool {
    let exclude = config.options.exclude;
    if exclude.start < 0 {
        let out_dir = config.options.out_dir;
        let declarations = config.options.declaration_directory;
        return (out_dir.start >= 0 && matches_path(config.text[out_dir.start..out_dir.end], path, PatternMode.Exclude)) ||
               (declarations.start >= 0 &&
                matches_path(config.text[declarations.start..declarations.end], path, PatternMode.Exclude));
    }
    for index in exclude.start..exclude.end {
        let pattern = config.paths[index];
        if matches_path(config.text[pattern.start..pattern.end], path, PatternMode.Exclude) {
            return true;
        }
    }
    return false;
}

fn matching_include(config: ProjectConfig&, patterns: Span, path: const u8[:], mode: PatternMode) -> i64 {
    for index in patterns.start..patterns.end {
        let pattern = config.paths[index];
        if matches_path(config.text[pattern.start..pattern.end], path, mode) { return index; }
    }
    return -1;
}

struct IncludedSource { path: Span, pattern: i64 }

root struct ProjectSources {
    text: u8[>..] = [],
    cwd: u8[>..] = [],
    files: Span[>..] = [],
    included: IncludedSource[>..] = [],
    directories: Span[>..] = [],
    seen: HashTable<const u8[:], bool>&,
}

fn project_probe_path(sources: ProjectSources&, path: const u8[:], scratch: u8[>..]&) -> const u8[:] {
    if !parent_relative_path(path) { return path; }
    if sources.cwd.len == 0 { append_working_directory(sources.cwd); }
    scratch.resize(0, 0);
    append_relative_path(sources.cwd, path, scratch);
    return scratch[..];
}

fn add_project_file(sources: ProjectSources&, path: const u8[:], pattern: i64 = -1) {
    let start = sources.text.len;
    sources.text.append(path);
    let span = Span { start: start, end: sources.text.len };
    if pattern < 0 { sources.files.push(span); }
    else { sources.included.push(IncludedSource { path: span, pattern: pattern }); }
}

let SOURCE_EXTENSIONS: const u8[:][11] = [".ts", ".tsx", ".d.ts", ".js", ".jsx", ".cts", ".d.cts", ".cjs", ".mts", ".d.mts", ".mjs"];

fn source_extension_group(path: const u8[:]) -> i64, i64 {
    if has_suffix(path, ".cts") || has_suffix(path, ".cjs") { return 5, 8; }
    if has_suffix(path, ".mts") || has_suffix(path, ".mjs") { return 8, 11; }
    return 0, 5;
}

fn select_included_sources(sources: ProjectSources&) {
    let paths = sources.text[..];
    sort(sources.included) { a, b =>
        a.pattern < b.pattern || (a.pattern == b.pattern && compare(paths[a.path.start..a.path.end], paths[b.path.start..b.path.end]) < 0)
    }
    var explicit = HashTable<const u8[:], bool> {};
    var wildcard = HashTable<const u8[:], bool> {};
    for span in sources.files { insert(explicit, paths[span.start..span.end], true); }
    var sibling: u8[>..] = [];
    for entry in sources.included {
        let path = paths[entry.path.start..entry.path.end];
        let first, last = source_extension_group(path);
        var extension = last - 1;
        while extension > first && !has_suffix(path, SOURCE_EXTENSIONS[extension]) { extension -= 1; }
        let stem = path.len - SOURCE_EXTENSIONS[extension].len;
        sibling.resize(0, 0);
        sibling.append(path[..stem]);
        var shadowed = false;
        for next in first..last {
            let suffix = SOURCE_EXTENSIONS[next];
            if has_suffix(path, suffix) && !(suffix == ".ts" && SOURCE_EXTENSIONS[extension] == ".d.ts") { break; }
            // TypeScript permits JavaScript alongside its .d.ts declaration.
            if suffix == ".d.ts" && javascript_source(path) { continue; }
            sibling.resize(stem, 0);
            sibling.append(suffix);
            if contains(explicit, sibling[..]) || contains(wildcard, sibling[..]) { shadowed = true; break; }
        }
        if shadowed { continue; }
        var lower = last;
        while lower > first {
            lower -= 1;
            if has_suffix(path, SOURCE_EXTENSIONS[lower]) { break; }
            sibling.resize(stem, 0);
            sibling.append(SOURCE_EXTENSIONS[lower]);
            remove(wildcard, sibling[..]);
        }
        if !contains(explicit, path) { insert(wildcard, path, true); }
    }
    for entry in sources.included {
        if remove(wildcard, paths[entry.path.start..entry.path.end]) { sources.files.push(entry.path); }
    }
}

fn add_project_directory(sources: ProjectSources&, path: const u8[:]) {
    if contains(sources.seen, path) { return; }
    let start = sources.text.len;
    sources.text.append(path);
    let end = sources.text.len;
    insert(sources.seen, sources.text[start..end], true);
    sources.directories.push(Span { start: start, end: end });
}

fn project_allows_js(options: ProjectOptions) -> bool {
    return options.allow_js == 1 || (options.allow_js < 0 && options.check_js == 1);
}

fn project_source(options: ProjectOptions, path: const u8[:]) -> bool {
    return typescript_source(path) || (project_allows_js(options) && javascript_source(path));
}

fn normalize_include_patterns(config: ProjectConfig&, sources: ProjectSources&) -> Span {
    var scratch: u8[>..] = [];
    var include = config.options.include;
    if include.start < 0 {
        let start = config.paths.len;
        if config.options.files.start < 0 {
            let config_path = config.layers[0].path;
            let path = config.text[config_path.start..config_path.end];
            config.paths.push(store_config_path(config, path[..directory_end(path)], "**/*"));
        }
        include = Span { start: start, end: config.paths.len };
    }

    let start = config.paths.len;
    for index in include.start..include.end {
        let raw = config.paths[index];
        let pattern = config.text[raw.start..raw.end];
        let wildcard = wildcard_index(pattern);
        if wildcard < 0 {
            let probe = project_probe_path(sources, pattern, scratch);
            if pattern.len == 0 || is_dir(probe) {
                let recursive_pattern = store_config_path(config, pattern, "**/*");
                config.paths.push(recursive_pattern);
                add_project_directory(sources, pattern);
            } else if project_source(config.options, pattern) && file_exists(probe) &&
                      !project_excludes(config, pattern) {
                add_project_file(sources, pattern, config.paths.len);
                config.paths.push(raw);
            }
        } else {
            config.paths.push(raw);
            let end = directory_end(pattern[..wildcard]);
            let root_end = if end > 1 { end - 1 } else { end };
            let root = pattern[..root_end];
            if root.len == 0 || is_dir(project_probe_path(sources, root, scratch)) { add_project_directory(sources, root); }
        }
    }
    return Span { start: start, end: config.paths.len };
}

fn project_resolves_json(options: ProjectOptions) -> bool {
    if options.resolve_json_module >= 0 { return options.resolve_json_module == 1; }
    return options.module_kind == "Node20" || options.module_kind == "NodeNext" || module_resolution(options) == "Bundler";
}

fn append_config_path(sources: ProjectSources&, path: const u8[:], output: u8[>..]&) {
    if sources.cwd.len == 0 { append_working_directory(sources.cwd); }
    append_relative_path(sources.cwd, path, output);
}

fn report_root_file(config: ProjectConfig&, sources: ProjectSources&, path: const u8[:], code: i64,
                    before: const u8[:], after: const u8[:]) {
    var message: u8[>..] = [];
    message.append(before);
    append_config_path(sources, path, message);
    message.append(after);
    if code == 6054 || code == 6231 {
        let javascript = project_allows_js(config.options);
        var separate = false;
        for extension in SOURCE_EXTENSIONS {
            if !javascript && javascript_source(extension) { continue; }
            message.append(if separate { ", '" } else { "'" });
            message.append(extension);
            message.push(39);
            separate = true;
        }
        message.push('.');
    }
    message.append("\n  The file is in the program because:\n    Part of 'files' list in tsconfig.json");
    add_option_issue(config.root_issues, config.messages, 0, DiagnosticPosition { offset: -1, line: 0, column: 0 },
                     code, message);
}

fn list_root_file(config: ProjectConfig&, sources: ProjectSources&, path: const u8[:], scratch: u8[>..]&) {
    var name = path.len;
    var extension_found = false;
    while name > 0 && path[name - 1] != '/' {
        name -= 1;
        if path[name] == '.' { extension_found = true; }
    }
    if !extension_found {
        var candidate: u8[>..] = [];
        for extension in SOURCE_EXTENSIONS[0..5] {
            if javascript_source(extension) && !project_allows_js(config.options) { continue; }
            candidate.resize(0, 0);
            candidate.append(path);
            candidate.append(extension);
            if file_exists(project_probe_path(sources, candidate, scratch)) {
                add_project_file(sources, candidate);
                return;
            }
        }
        report_root_file(config, sources, path, 6231, "Could not resolve the path '", "' with the extensions: ");
        return;
    }
    if !project_source(config.options, path) && !(has_suffix(path, ".json") && project_resolves_json(config.options)) {
        if javascript_source(path) {
            report_root_file(config, sources, path, 6504, "File '",
                             "' is a JavaScript file. Did you mean to enable the 'allowJs' option?");
        } else {
            report_root_file(config, sources, path, 6054, "File '",
                             "' has an unsupported extension. The only supported extensions are ");
        }
        return;
    }
    if file_exists(project_probe_path(sources, path, scratch)) { add_project_file(sources, path); }
    else { report_root_file(config, sources, path, 6053, "File '", "' not found."); }
}

fn report_empty_project(config: ProjectConfig&, sources: ProjectSources&) {
    let config_path = config.layers[0].path;
    let path = config.text[config_path.start..config_path.end];
    var message: u8[>..] = [];
    let files = config.options.files;
    if config.files_value >= 0 && files.start == files.end && config.references <= 0 &&
       config.layers[0].parents.start == config.layers[0].parents.end {
        message.append("The 'files' list in config file '");
        append_config_path(sources, path, message);
        message.append("' is empty.");
        var position = DiagnosticPosition { offset: 0, line: 1, column: 1 };
        advance_position(position, config.root_source, config.files_value);
        add_option_issue(config.issues, config.messages, 0, position, 18002, message);
    }
    if sources.files.len > 0 || config.root_issues.len > 0 || files.start >= 0 || config.references >= 0 { return; }
    message.append("No inputs were found in config file '");
    append_config_path(sources, path, message);
    message.append("'. Specified 'include' paths were '");
    let include = config.options.include_text;
    message.append(if include.start >= 0 { config.text[include.start..include.end] } else { "[\"**/*\"]" });
    message.append("' and 'exclude' paths were '");
    let exclude = config.options.exclude_text;
    if exclude.start >= 0 { message.append(config.text[exclude.start..exclude.end]); }
    else {
        message.push('[');
        for directory in [config.options.out_dir, config.options.declaration_directory] {
            if directory.start < 0 { continue; }
            var resolved: u8[>..] = [];
            append_config_path(sources, config.text[directory.start..directory.end], resolved);
            if message[message.len - 1] != '[' { message.push(','); }
            append_json_string(message, resolved);
        }
        message.push(']');
    }
    message.append("'.");
    add_option_issue(config.issues, config.messages, 0, DiagnosticPosition { offset: -1, line: 0, column: 0 }, 18003, message);
}

fn list_project_sources(config: ProjectConfig&, sources: ProjectSources&) {
    var scratch: u8[>..] = [];
    let files = config.options.files;
    if files.start >= 0 {
        for index in files.start..files.end {
            let span = config.paths[index];
            let path = config.text[span.start..span.end];
            list_root_file(config, sources, path, scratch);
        }
    }
    let patterns = normalize_include_patterns(config, sources);
    var next_directory = 0;
    var listing: u8[>..] = [];
    var candidate: u8[>..<] = [];
    while next_directory < sources.directories.len {
        let span = sources.directories[next_directory];
        next_directory += 1;
        let directory = sources.text[span.start..span.end];
        if directory.len > 0 && project_excludes(config, directory) { continue; }
        let from = if directory.len == 0 { "." } else { directory };
        listing.resize(0, 0);
        if !list_dir(project_probe_path(sources, from, scratch), listing) { continue; }
        var start = 0;
        while start < listing.len {
            var end = start;
            while end < listing.len && listing[end] != '\n' { end += 1; }
            let name = listing[start..end];
            start = end + 1;
            if name.len == 0 { continue; }
            candidate.resize(0, 0);
            candidate.append(directory);
            if directory.len > 0 && directory[directory.len - 1] != '/' { candidate.push('/'); }
            candidate.append(name);
            if project_excludes(config, candidate) { continue; }
            let probe = project_probe_path(sources, candidate, scratch);
            if matching_include(config, patterns, candidate, PatternMode.Directory) >= 0 && is_dir(probe) {
                add_project_directory(sources, candidate);
            } else if project_source(config.options, candidate) {
                let pattern = matching_include(config, patterns, candidate, PatternMode.File);
                if pattern >= 0 && file_exists(probe) { add_project_file(sources, candidate, pattern); }
            }
        }
    }
    select_included_sources(sources);
    report_empty_project(config, sources);
}
