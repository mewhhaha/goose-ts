import packages;
import trivia;
import json;
import hash_table;
import libraries;
import diagnostics;

enum ModuleAssignmentMode { Unspecified, ESM, Preserve, CommonJS, Node }

let NODE_NEXT = 99;

// Module kinds in the reference's order.
let MODULE_COMMONJS = 1;
let MODULE_ES2015 = 5;
let MODULE_ES2020 = 6;
let MODULE_ES2022 = 7;
let MODULE_ESNEXT = 99;
let MODULE_NODE16 = 100;
let MODULE_NODE18 = 101;
let MODULE_NODE20 = 102;
let MODULE_NODENEXT = 199;
let MODULE_PRESERVE = 200;

fn module_kind(name: const u8[:]) -> i64 {
    return if name == "commonjs" { MODULE_COMMONJS } else if name == "es6" || name == "es2015" { MODULE_ES2015 }
           else if name == "es2020" { MODULE_ES2020 } else if name == "es2022" { MODULE_ES2022 }
           else if name == "esnext" { MODULE_ESNEXT } else if name == "node16" { MODULE_NODE16 }
           else if name == "node18" { MODULE_NODE18 } else if name == "node20" { MODULE_NODE20 }
           else if name == "nodenext" { MODULE_NODENEXT } else if name == "preserve" { MODULE_PRESERVE } else { -1 };
}

fn module_kind_name(kind: i64) -> const u8[:] {
    return if kind == MODULE_COMMONJS { "CommonJS" } else if kind == MODULE_ES2015 { "ES2015" }
           else if kind == MODULE_ES2020 { "ES2020" } else if kind == MODULE_ES2022 { "ES2022" }
           else if kind == MODULE_ESNEXT { "ESNext" } else if kind == MODULE_NODE16 { "Node16" }
           else if kind == MODULE_NODE18 { "Node18" } else if kind == MODULE_NODE20 { "Node20" }
           else if kind == MODULE_NODENEXT { "NodeNext" } else { "Preserve" };
}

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
    types: Span = Span { start: -1, end: -1 },
    type_roots: Span = Span { start: -1, end: -1 },
    path_mappings: Span = Span { start: -1, end: -1 },
    out_dir: Span = Span { start: -1, end: -1 },
    root_dir: Span = Span { start: -1, end: -1 },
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
    bundler_resolution: i64 = -1,
    node_resolution: i64 = 0,
    // Node's module version. NodeNext follows every numbered release.
    node_module: i64 = 0,
    module_kind: i64 = -1,
    package_exports: i64 = -1,
    package_imports: i64 = -1,
    allow_arbitrary: i64 = -1,
    js_depth: i64 = -1,
    declaration_dir: Span = Span { start: -1, end: -1 },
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
    removed_module: const u8[:] = "",
    removed_resolution: const u8[:] = "",
    downlevel_iteration: bool = false,
    module_await: i64 = -1,
    import_options: bool = false,
    deferred_imports: bool = false,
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
    target_error: i64,
    target_position: DiagnosticPosition,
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
    target_value: i64 = -1,
    module_value: i64 = -1,
    resolution_value: i64 = -1,
    iteration_key: i64 = -1,
    isolated_key: i64 = -1,
    verbatim_key: i64 = -1,
    preserve_enums_key: i64 = -1,
    library_key: i64 = -1,
    null_checks_key: i64 = -1,
    initialization_key: i64 = -1,
    exact_optional_key: i64 = -1,
    decorators_key: i64 = -1,
    metadata_key: i64 = -1,
    declaration_key: i64 = -1,
    declaration_map_key: i64 = -1,
    isolated_declarations_key: i64 = -1,
    factory_key: i64 = -1,
    factory_value: i64 = -1,
    fragment_key: i64 = -1,
    fragment_value: i64 = -1,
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

struct OptionDiagnostic { offset: i64, code: i64, option: const u8[:], layer: i64 = 0 }

fn dependency_offset(dependency: i64, key: i64) -> i64 {
    if dependency >= 0 && (key < 0 || dependency < key) { return dependency; }
    return key;
}

fn append_target_error(message: Diagnostics&, code: i64) {
    if code == 5024 {
        message.text.append("TS5024: Compiler option 'target' requires a value of type enum.\n");
        return;
    }
    message.text.append("TS6046: Argument for '--target' option must be: 'es6', 'es2015', 'es2016', 'es2017', 'es2018', ");
    message.text.append("'es2019', 'es2020', 'es2021', 'es2022', 'es2023', 'es2024', 'es2025', ");
    message.text.append("'es2026', ");
    message.text.append("'esnext'.\n");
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

fn collect_option_errors(config: ProjectConfig&, output: u8[>..]&) {
    let options .= config.options;
    var errors: OptionDiagnostic[>..] = [];
    let factory = options.jsx_factory;
    for index in 0..2 {
        let fragment = index == 1;
        let span = if fragment { options.jsx_fragment_factory } else { factory };
        if span.end <= span.start { continue; }
        let name = if fragment { "jsxFragmentFactory" } else { "jsxFactory" };
        let key = if fragment { config.fragment_key } else { config.factory_key };
        if fragment && factory.end <= factory.start {
            errors.push(OptionDiagnostic { offset: dependency_offset(config.factory_key, key), code: 5052, option: name });
        }
        if options.jsx_mode == 2 || options.jsx_mode == 3 {
            errors.push(OptionDiagnostic { offset: key, code: 5089, option: name });
        }
        if !valid_factory_name(config.text[span.start..span.end]) {
            errors.push(OptionDiagnostic { offset: if fragment { config.fragment_value } else { config.factory_value },
                                           code: if fragment { 18035 } else { 5067 }, option: name });
        }
    }
    if options.no_lib == 1 && options.has_libraries {
        errors.push(OptionDiagnostic { offset: config.library_key, code: 5053, option: "lib" });
    }
    if options.preserve_const_enums == 0 && (options.isolated_modules == 1 || options.verbatim_module_syntax == 1) {
        let verbatim = options.verbatim_module_syntax == 1;
        let key = if verbatim { config.verbatim_key } else { config.isolated_key };
        errors.push(OptionDiagnostic { offset: dependency_offset(config.preserve_enums_key, key),
                                       code: 5091, option: if verbatim { "verbatimModuleSyntax" } else { "isolatedModules" } });
    }
    if options.decorator_metadata == 1 && options.experimental_decorators != 1 {
        errors.push(OptionDiagnostic { offset: dependency_offset(config.decorators_key, config.metadata_key),
                                       code: 5052, option: "emitDecoratorMetadata" });
    }
    if options.composite == 1 && options.declaration == 0 {
        errors.push(OptionDiagnostic { offset: config.declaration_key, code: 6304, option: "declaration" });
    } else if options.declaration_map == 1 && options.declaration != 1 && options.composite != 1 {
        errors.push(OptionDiagnostic { offset: dependency_offset(config.declaration_key, config.declaration_map_key),
                                       code: 5069, option: "declarationMap" });
    }
    if options.isolated_declarations == 1 && options.declaration != 1 && options.composite != 1 {
        errors.push(OptionDiagnostic { offset: dependency_offset(config.declaration_key, config.isolated_declarations_key),
                                       code: 5069, option: "isolatedDeclarations" });
    }
    if options.strict_null_checks == 0 || (options.strict_null_checks < 0 && options.strict == 0) {
        if options.exact_optional_property_types == 1 {
            errors.push(OptionDiagnostic { offset: dependency_offset(config.null_checks_key, config.exact_optional_key),
                                           code: 5052, option: "exactOptionalPropertyTypes" });
        }
        if options.strict_property_initialization == 1 {
            errors.push(OptionDiagnostic { offset: dependency_offset(config.null_checks_key, config.initialization_key),
                                           code: 5052, option: "strictPropertyInitialization" });
        }
    }
    if options.removed_target {
        errors.push(OptionDiagnostic { offset: config.target_value, code: 5108, option: "target=ES5" });
    }
    if options.removed_module.len > 0 {
        errors.push(OptionDiagnostic { offset: config.module_value, code: 5108, option: options.removed_module });
        if options.bundler_resolution != 0 || options.removed_resolution.len > 0 {
            errors.push(OptionDiagnostic { offset: config.resolution_value, code: 5095, option: "" });
        }
    }
    if options.removed_resolution.len > 0 {
        errors.push(OptionDiagnostic { offset: config.resolution_value, code: 5108, option: options.removed_resolution });
    }
    if options.downlevel_iteration {
        errors.push(OptionDiagnostic { offset: config.iteration_key, code: 5102, option: "downlevelIteration" });
    }
    if errors.len == 0 { return; }
    // Conversion errors are also reported when option checks stop the build.
    for &layer, index in config.layers {
        if layer.target_error == 0 { continue; }
        errors.push(OptionDiagnostic { offset: layer.target_position.offset, code: layer.target_error,
                                       option: "target", layer: index });
    }
    for &issue in errors {
        if issue.offset < 0 { issue.offset = config.compiler_key; }
    }
    let layers = config.layers[..];
    let paths = config.text[..];
    sort(errors) { a, b =>
        if a.layer == b.layer { a.offset < b.offset || (a.offset == b.offset && a.code < b.code) }
        else {
            let left = layers[a.layer].path;
            let right = layers[b.layer].path;
            compare(paths[left.start..left.end], paths[right.start..right.end]) < 0
        }
    }
    var message = Diagnostics {};
    var position = DiagnosticPosition { offset: 0, line: 1, column: 1 };
    for issue in errors {
        let path = layers[issue.layer].path;
        if issue.layer != 0 {
            append_diagnostic_position(message, paths[path.start..path.end], layers[issue.layer].target_position);
        } else if issue.offset >= 0 {
            advance_position(position, config.root_source, issue.offset);
            append_diagnostic_position(message, config.text[path.start..path.end], position);
        } else { message.text.append("error "); }
        if issue.code == 6046 || issue.code == 5024 {
            append_target_error(message, issue.code);
        } else if issue.code == 5067 || issue.code == 18035 {
            let span = if issue.code == 5067 { options.jsx_factory } else { options.jsx_fragment_factory };
            message.text.append(if issue.code == 5067 { "TS5067" } else { "TS18035" });
            message.text.append(": Invalid value for '");
            message.text.append(issue.option);
            message.text.append("'. '");
            message.text.append(config.text[span.start..span.end]);
            message.text.append("' is not a valid identifier or qualified-name.\n");
        } else if issue.code == 5089 {
            message.text.append("TS5089: Option '");
            message.text.append(issue.option);
            message.text.append("' cannot be specified when option 'jsx' is '");
            message.text.append(if options.jsx_mode == 3 { "react-jsxdev" } else { "react-jsx" });
            message.text.append("'.\n");
        } else if issue.code == 5091 {
            message.text.append("TS5091: Option 'preserveConstEnums' cannot be disabled when '");
            message.text.append(issue.option);
            message.text.append("' is enabled.\n");
        } else if issue.code == 5052 {
            message.text.append("TS5052: Option '");
            message.text.append(issue.option);
            message.text.append("' cannot be specified without specifying option '");
            message.text.append(if issue.option == "emitDecoratorMetadata" { "experimentalDecorators" }
                                else if issue.option == "jsxFragmentFactory" { "jsxFactory" } else { "strictNullChecks" });
            message.text.append("'.\n");
        } else if issue.code == 5053 {
            message.text.append("TS5053: Option 'lib' cannot be specified with option 'noLib'.\n");
        } else if issue.code == 5069 {
            message.text.append("TS5069: Option '");
            message.text.append(issue.option);
            message.text.append("' cannot be specified without specifying option 'declaration' or option 'composite'.\n");
        } else if issue.code == 6304 {
            message.text.append("TS6304: Composite projects may not disable declaration emit.\n");
        } else if issue.code == 5095 {
            message.text.append("TS5095: Option 'bundler' can only be used when 'module' is set to 'preserve', 'commonjs', or 'es2015' or later.\n");
        } else {
            message.text.append("TS");
            format(message.text, issue.code);
            message.text.append(": Option '");
            message.text.append(issue.option);
            message.text.append("' has been removed. Please remove it from your configuration.\n");
        }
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
                     relative_paths: bool, allow_single: bool = false) -> Span {
    if node == null { return Span { start: -1, end: -1 }; }
    let start = config.paths.len;
    match node.val {
        Arr => {
            var child = node.first;
            while child {
                let path, valid = json::as_string(child);
                if !valid { config_error(config, "Expected a path string in ", base); }
                else {
                    let stored = if relative_paths { store_config_path(config, base, path) }
                                 else { store_config_specifier(config, path) };
                    config.paths.push(stored);
                }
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

fn read_config_directory(config: ProjectConfig&, node: json::Node?, base: const u8[:]) -> Span {
    if node == null { return Span { start: -1, end: -1 }; }
    let value, valid = json::as_string(node);
    if !valid {
        config_error(config, "Expected a directory path in ", base);
        return Span { start: -1, end: -1 };
    }
    return store_config_path(config, base, value);
}

fn read_config_type_list(config: ProjectConfig&, node: json::Node?, base: const u8[:], roots: bool) -> Span {
    if node != null {
        match node.val {
            Null => { return Span { start: -2, end: -2 }; },
            _ => {},
        }
    }
    return read_config_paths(config, node, base, roots);
}

fn read_config_bool(config: ProjectConfig&, node: json::Node?, path: const u8[:]) -> i64 {
    if node == null { return -1; }
    let value, valid = json::as_bool(node);
    if !valid { config_error(config, "Expected a boolean compiler option in ", path); }
    return if value { 1 } else { 0 };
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
    let base = path[..directory_end(path)];
    let files = read_config_paths(config, json::member(root, "files"), base, true);
    let include = read_config_paths(config, json::member(root, "include"), base, true);
    let exclude = read_config_paths(config, json::member(root, "exclude"), base, true);
    let parents = read_config_paths(config, json::member(root, "extends"), base, false, true);
    let types = read_config_type_list(config, json::member(compiler, "types"), base, false);
    let type_roots = read_config_type_list(config, json::member(compiler, "typeRoots"), base, true);
    let mappings = read_path_mappings(config, json::member(compiler, "paths"), base);
    let out_dir = read_config_directory(config, json::member(compiler, "outDir"), base);
    let root_dir = read_config_directory(config, json::member(compiler, "rootDir"), base);
    let no_emit = read_config_bool(config, json::member(compiler, "noEmit"), path);
    let no_emit_on_error = read_config_bool(config, json::member(compiler, "noEmitOnError"), path);
    let allow_ts_extensions = read_config_bool(config, json::member(compiler, "allowImportingTsExtensions"), path);
    let jsx = json::member(compiler, "jsx");
    var jsx_mode = -1;
    if jsx != null {
        let mode, valid = json::as_string(jsx);
        if valid {
            jsx_mode = if mode == "preserve" { 1 }
                       else if mode == "react-jsx" { 2 }
                       else if mode == "react-jsxdev" { 3 }
                       else if mode == "react-native" { 4 }
                       else { 0 };
        }
    }
    let import_source, has_import_source = json::as_string(json::member(compiler, "jsxImportSource"));
    let jsx_import_source = if has_import_source { store_config_specifier(config, import_source) }
                            else { Span { start: -1, end: -1 } };
    let factory, has_factory = json::as_string(json::member(compiler, "jsxFactory"));
    let fragment, has_fragment = json::as_string(json::member(compiler, "jsxFragmentFactory"));
    let jsx_factory = if has_factory { store_config_specifier(config, factory) } else { Span { start: -1, end: -1 } };
    let jsx_fragment = if has_fragment { store_config_specifier(config, fragment) } else { Span { start: -1, end: -1 } };
    let target_node = json::member(compiler, "target");
    let target, valid_target = json::as_string(target_node);
    var target_year = if valid_target { config_target_year(target) } else { -1 };
    var target_error = 0;
    var target_position = DiagnosticPosition { offset: 0, line: 1, column: 1 };
    if valid_target {
        let latest = 2026;
        if target.len == 0 { target_year = -1; }
        else if !ascii_equal_folded(target, "es5") && !ascii_equal_folded(target, "esnext") &&
                (target_year < 2015 || target_year > latest) {
            target_error = 6046;
            target_year = -1;
        }
    } else if target_node != null {
        match target_node.val { Null => {}, _ => { target_error = 5024; }, }
    }
    if target_error != 0 { advance_position(target_position, raw, option_offset(text, target_node)); }
    var module_await = -1;
    var import_options = false;
    var deferred_imports = false;
    var module_assignment = ModuleAssignmentMode.Unspecified;
    var node_module = 0;
    var emitted_module = -1;
    let module_node = json::member(compiler, "module");
    let module, valid_module = json::as_string(module_node);
    var removed_module: const u8[:] = "";
    if valid_module {
        var lower: u8[>..] = [];
        for byte in module { lower.push(if byte >= 'A' && byte <= 'Z' { byte + 32 } else { byte }); }
        if lower == "amd" { removed_module = "module=AMD"; }
        if lower == "umd" { removed_module = "module=UMD"; }
        if lower == "system" { removed_module = "module=System"; }
        import_options = lower == "esnext" || lower == "node16" || lower == "node18" ||
                         lower == "node20" || lower == "nodenext" || lower == "preserve";
        deferred_imports = lower == "esnext" || lower == "preserve";
        module_await = if lower == "es2022" || lower == "system" || import_options { 1 } else { 0 };
        module_assignment = if lower == "preserve" { ModuleAssignmentMode.Preserve }
                            else if lower == "commonjs" { ModuleAssignmentMode.CommonJS }
                            else if lower == "node16" || lower == "node18" || lower == "node20" || lower == "nodenext" {
                                ModuleAssignmentMode.Node
                            } else { ModuleAssignmentMode.ESM };
        emitted_module = module_kind(lower);
        node_module = if lower == "node16" { 16 } else if lower == "node18" { 18 } else if lower == "node20" { 20 }
                      else if lower == "nodenext" { NODE_NEXT } else { 0 };
    }
    let resolution_node = json::member(compiler, "moduleResolution");
    let resolution, has_resolution = json::as_string(resolution_node);
    var removed_resolution: const u8[:] = "";
    var bundler_resolution = -1;
    var node_resolution = 0;
    if has_resolution {
        var lower: u8[>..] = [];
        for byte in resolution { lower.push(byte | 32); }
        if lower == "classic" { removed_resolution = "moduleResolution=Classic"; }
        if lower == "node" || lower == "node10" { removed_resolution = "moduleResolution=node10"; }
        bundler_resolution = if lower == "bundler" { 1 } else { 0 };
        node_resolution = if lower == "node16" { 16 } else if lower == "nodenext" { NODE_NEXT } else { 0 };
    }
    let js_depth, has_js_depth = json::as_i64(json::member(compiler, "maxNodeModuleJsDepth"));
    let iteration = json::member(compiler, "downlevelIteration");
    let isolated = json::member(compiler, "isolatedModules");
    let verbatim = json::member(compiler, "verbatimModuleSyntax");
    let preserve_enums = json::member(compiler, "preserveConstEnums");
    let initialization = json::member(compiler, "strictPropertyInitialization");
    let exact_optional = json::member(compiler, "exactOptionalPropertyTypes");
    let decorators = json::member(compiler, "experimentalDecorators");
    let metadata = json::member(compiler, "emitDecoratorMetadata");
    let declaration = json::member(compiler, "declaration");
    let declaration_map = json::member(compiler, "declarationMap");
    let isolated_declarations = json::member(compiler, "isolatedDeclarations");
    let removed_target = valid_target && ascii_equal_folded(target, "es5");
    if config.layers.len == 0 && (parents.start >= 0 || target_error != 0 || removed_target || removed_module.len > 0 ||
                                  removed_resolution.len > 0 || iteration != null || preserve_enums != null ||
                                  initialization != null || exact_optional != null || metadata != null || has_factory || has_fragment ||
                                  declaration != null || declaration_map != null || isolated_declarations != null ||
                                  json::member(compiler, "noLib") != null) {
        config.root_source.append(raw);
        config.compiler_key = option_offset(text, compiler, false);
        config.factory_key = option_offset(text, json::member(compiler, "jsxFactory"), false);
        config.factory_value = option_offset(text, json::member(compiler, "jsxFactory"));
        config.fragment_key = option_offset(text, json::member(compiler, "jsxFragmentFactory"), false);
        config.fragment_value = option_offset(text, json::member(compiler, "jsxFragmentFactory"));
        config.library_key = dependency_offset(option_offset(text, json::member(compiler, "lib"), false),
                                                option_offset(text, json::member(compiler, "noLib"), false));
        config.target_value = option_offset(text, target_node);
        config.module_value = option_offset(text, module_node);
        config.resolution_value = option_offset(text, resolution_node);
        config.iteration_key = option_offset(text, iteration, false);
        config.isolated_key = option_offset(text, isolated, false);
        config.verbatim_key = option_offset(text, verbatim, false);
        config.preserve_enums_key = option_offset(text, preserve_enums, false);
        config.null_checks_key = option_offset(text, json::member(compiler, "strictNullChecks"), false);
        config.initialization_key = option_offset(text, initialization, false);
        config.exact_optional_key = option_offset(text, exact_optional, false);
        config.decorators_key = option_offset(text, decorators, false);
        config.metadata_key = option_offset(text, metadata, false);
        config.declaration_key = option_offset(text, declaration, false);
        config.declaration_map_key = option_offset(text, declaration_map, false);
        config.isolated_declarations_key = option_offset(text, isolated_declarations, false);
    }
    let detection, valid_detection = json::as_string(json::member(compiler, "moduleDetection"));
    let module_detection = if !valid_detection { ModuleDetectionMode.Unspecified }
                           else if ascii_equal_folded(detection, "force") { ModuleDetectionMode.Force }
                           else if ascii_equal_folded(detection, "legacy") { ModuleDetectionMode.Legacy }
                           else { ModuleDetectionMode.Auto };
    let no_lib = read_config_bool(config, json::member(compiler, "noLib"), path);
    let strict = read_config_bool(config, json::member(compiler, "strict"), path);
    let no_implicit_any = read_config_bool(config, json::member(compiler, "noImplicitAny"), path);
    let no_unchecked_indexed_access = read_config_bool(config, json::member(compiler, "noUncheckedIndexedAccess"), path);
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
        target_error: target_error, target_position: target_position,
        own: ProjectOptions {
            files: files, include: include, exclude: exclude, out_dir: out_dir, root_dir: root_dir,
            types: types, type_roots: type_roots,
            path_mappings: mappings,
            no_emit: no_emit, no_emit_on_error: no_emit_on_error,
            no_emit_helpers: read_config_bool(config, json::member(compiler, "noEmitHelpers"), path),
            import_helpers: read_config_bool(config, json::member(compiler, "importHelpers"), path),
            experimental_decorators: read_config_bool(config, decorators, path),
            decorator_metadata: read_config_bool(config, metadata, path),
            declaration: read_config_bool(config, declaration, path),
            declaration_map: read_config_bool(config, declaration_map, path),
            isolated_declarations: read_config_bool(config, isolated_declarations, path),
            composite: read_config_bool(config, json::member(compiler, "composite"), path),
            allow_ts_extensions: allow_ts_extensions,
            allow_js: read_config_bool(config, json::member(compiler, "allowJs"), path),
            resolve_json_module: read_config_bool(config, json::member(compiler, "resolveJsonModule"), path),
            preserve_symlinks: read_config_bool(config, json::member(compiler, "preserveSymlinks"), path),
            bundler_resolution: bundler_resolution,
            node_resolution: node_resolution, node_module: node_module,
            module_kind: emitted_module,
            package_exports: read_config_bool(config, json::member(compiler, "resolvePackageJsonExports"), path),
            package_imports: read_config_bool(config, json::member(compiler, "resolvePackageJsonImports"), path),
            allow_arbitrary: read_config_bool(config, json::member(compiler, "allowArbitraryExtensions"), path),
            js_depth: if has_js_depth { js_depth } else { -1 },
            declaration_dir: read_config_directory(config, json::member(compiler, "declarationDir"), base),
            root_dirs: read_config_paths(config, json::member(compiler, "rootDirs"), base, true),
            module_suffixes: read_config_paths(config, json::member(compiler, "moduleSuffixes"), base, false),
            conditions: read_config_paths(config, json::member(compiler, "customConditions"), base, false),
            synthetic_default_imports: read_config_bool(config, json::member(compiler, "allowSyntheticDefaultImports"), path),
            module_interop: read_config_bool(config, json::member(compiler, "esModuleInterop"), path),
            check_js: read_config_bool(config, json::member(compiler, "checkJs"), path),
            allow_umd_global_access: read_config_bool(config, json::member(compiler, "allowUmdGlobalAccess"), path),
            jsx_mode: jsx_mode, jsx_import_source: jsx_import_source,
            jsx_factory: jsx_factory, jsx_fragment_factory: jsx_fragment,
            target_year: target_year,
            define_class_fields: read_config_bool(config, json::member(compiler, "useDefineForClassFields"), path),
            removed_target: removed_target, removed_module: removed_module,
            removed_resolution: removed_resolution, downlevel_iteration: iteration != null,
            module_await: module_await, import_options: import_options, deferred_imports: deferred_imports, module_assignment: module_assignment,
            preserve_const_enums: read_config_bool(config, preserve_enums, path),
            isolated_modules: read_config_bool(config, isolated, path),
            verbatim_module_syntax: read_config_bool(config, verbatim, path),
            erasable_syntax_only: read_config_bool(config, json::member(compiler, "erasableSyntaxOnly"), path),
            module_detection: module_detection,
            has_libraries: has_libraries, libraries: library_mask, disposable_library: disposable_library, no_lib: no_lib,
            library_globals: library_globals,
            atomics_pause: atomics_pause,
            symbol_weak_keys: symbol_weak_keys,
            set_methods: set_methods,
            skip_lib_check: read_config_bool(config, json::member(compiler, "skipLibCheck"), path),
            strict: strict,
            strict_null_checks: read_config_bool(config, json::member(compiler, "strictNullChecks"), path),
            strict_function_types: read_config_bool(config, json::member(compiler, "strictFunctionTypes"), path),
            strict_bind_call_apply: read_config_bool(config, json::member(compiler, "strictBindCallApply"), path),
            strict_property_initialization: read_config_bool(config, initialization, path),
            unknown_catch: read_config_bool(config, json::member(compiler, "useUnknownInCatchVariables"), path),
            exact_optional_property_types: read_config_bool(config, exact_optional, path),
            effect_diagnostics: effect, effect_rules: effect_rules,
            no_implicit_any: no_implicit_any,
            no_implicit_this: read_config_bool(config, json::member(compiler, "noImplicitThis"), path),
            allow_unreachable_code: read_config_bool(config, json::member(compiler, "allowUnreachableCode"), path),
            allow_unused_labels: read_config_bool(config, json::member(compiler, "allowUnusedLabels"), path),
            no_fallthrough_cases: read_config_bool(config, json::member(compiler, "noFallthroughCasesInSwitch"), path),
            no_implicit_returns: read_config_bool(config, json::member(compiler, "noImplicitReturns"), path),
            no_unused_locals: read_config_bool(config, json::member(compiler, "noUnusedLocals"), path),
            no_unused_parameters: read_config_bool(config, json::member(compiler, "noUnusedParameters"), path),
            no_unchecked_indexed_access: no_unchecked_indexed_access,
            no_unchecked_side_effect_imports: read_config_bool(config, json::member(compiler, "noUncheckedSideEffectImports"), path),
            no_implicit_override: read_config_bool(config, json::member(compiler, "noImplicitOverride"), path),
            no_property_access_from_index_signature:
                read_config_bool(config, json::member(compiler, "noPropertyAccessFromIndexSignature"), path),
        },
    });
    return index;
}

fn merge_config(base: ProjectOptions&, override: ProjectOptions) {
    if override.files.start >= 0 { base.files = override.files; }
    if override.include.start >= 0 { base.include = override.include; }
    if override.exclude.start >= 0 { base.exclude = override.exclude; }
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
    if override.bundler_resolution >= 0 {
        base.bundler_resolution = override.bundler_resolution;
        base.node_resolution = override.node_resolution;
        base.removed_resolution = override.removed_resolution;
    }
    if override.package_exports >= 0 { base.package_exports = override.package_exports; }
    if override.synthetic_default_imports >= 0 { base.synthetic_default_imports = override.synthetic_default_imports; }
    if override.module_interop >= 0 { base.module_interop = override.module_interop; }
    if override.package_imports >= 0 { base.package_imports = override.package_imports; }
    if override.allow_arbitrary >= 0 { base.allow_arbitrary = override.allow_arbitrary; }
    if override.js_depth >= 0 { base.js_depth = override.js_depth; }
    if override.declaration_dir.start >= 0 { base.declaration_dir = override.declaration_dir; }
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
    if override.module_await >= 0 { base.module_await = override.module_await; }
    if override.module_assignment != ModuleAssignmentMode.Unspecified {
        base.import_options = override.import_options;
        base.deferred_imports = override.deferred_imports;
        base.module_assignment = override.module_assignment;
        base.node_module = override.node_module;
        base.module_kind = override.module_kind;
        base.removed_module = override.removed_module;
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
        return out_dir.start >= 0 && matches_path(config.text[out_dir.start..out_dir.end], path, PatternMode.Exclude);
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

fn list_project_sources(config: ProjectConfig&, sources: ProjectSources&) -> bool {
    var scratch: u8[>..] = [];
    let files = config.options.files;
    if files.start >= 0 {
        for index in files.start..files.end {
            let span = config.paths[index];
            let path = config.text[span.start..span.end];
            if file_exists(project_probe_path(sources, path, scratch)) { add_project_file(sources, path); }
            else {
                write_stdout("error TS6053: File '");
                write_stdout(path);
                write_stdout("' not found.\n  The file is in the program because:\n    Part of 'files' list in tsconfig.json\n");
                config.failed = true;
            }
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
    if sources.files.len == 0 && !config.failed {
        write_stdout("error TS18003: No inputs were found in the project config.\n");
        config.failed = true;
    }
    return !config.failed;
}
