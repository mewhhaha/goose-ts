import packages;
import diagnostics;

// TypeScript's module kind numbers. Options are compared by these ranges.
const MODULE_COMMONJS = 1;
const MODULE_SYSTEM = 4;
const MODULE_ES2015 = 5;
const MODULE_ES2020 = 6;
const MODULE_ES2022 = 7;
const MODULE_ESNEXT = 99;
const MODULE_NODE16 = 100;
const MODULE_NODE18 = 101;
const MODULE_NODE20 = 102;
const MODULE_NODENEXT = 199;
const MODULE_PRESERVE = 200;

// An unset module option follows the target.
fn effective_module(kind: const u8[:], target: i64) -> i64 {
    if kind == "CommonJS" { return MODULE_COMMONJS; }
    if kind == "System" { return MODULE_SYSTEM; }
    if kind == "ES2015" { return MODULE_ES2015; }
    if kind == "ES2020" { return MODULE_ES2020; }
    if kind == "ES2022" { return MODULE_ES2022; }
    if kind == "ESNext" { return MODULE_ESNEXT; }
    if kind == "Node16" { return MODULE_NODE16; }
    if kind == "Node18" { return MODULE_NODE18; }
    if kind == "Node20" { return MODULE_NODE20; }
    if starts_with(kind, "Node") { return MODULE_NODENEXT; }
    if kind == "Preserve" { return MODULE_PRESERVE; }
    if target == 9999 { return MODULE_ESNEXT; }
    if target >= 2022 { return MODULE_ES2022; }
    return if target >= 2020 { MODULE_ES2020 } else { MODULE_ES2015 };
}

fn module_name(kind: i64) -> const u8[:] {
    if kind == MODULE_COMMONJS { return "CommonJS"; }
    if kind == MODULE_SYSTEM { return "System"; }
    if kind == MODULE_ES2015 { return "ES2015"; }
    if kind == MODULE_ES2020 { return "ES2020"; }
    if kind == MODULE_ES2022 { return "ES2022"; }
    if kind == MODULE_NODE16 { return "Node16"; }
    if kind == MODULE_NODE18 { return "Node18"; }
    if kind == MODULE_NODE20 { return "Node20"; }
    if kind == MODULE_NODENEXT { return "NodeNext"; }
    return if kind == MODULE_PRESERVE { "Preserve" } else { "ESNext" };
}

// The module format one file is emitted in, which can differ from the option.
fn emits_commonjs(program: Program&, resolver: PackageResolver&, path: const u8[:]) -> bool {
    if has_suffix(path, ".cts") || has_suffix(path, ".cjs") { return true; }
    if has_suffix(path, ".mts") || has_suffix(path, ".mjs") { return false; }
    if program.module_assignment == ModuleAssignmentMode.Node { return !node_esm_source(resolver, path); }
    return program.module_assignment == ModuleAssignmentMode.CommonJS;
}

fn report_module_format(checker: Checker&, source: const u8[:], path: const u8[:], offset: i64, text: const u8[:]) {
    seek_diagnostic(checker, source, offset);
    append_diagnostic_position(checker.diagnostics, path, checker.position);
    checker.diagnostics.text.append(text);
    checker.failed = true;
}

fn report_named_format(checker: Checker&, source: const u8[:], path: const u8[:], offset: i64,
                       before: const u8[:], name: const u8[:], after: const u8[:]) {
    seek_diagnostic(checker, source, offset);
    append_diagnostic_position(checker.diagnostics, path, checker.position);
    checker.diagnostics.text.append(before);
    checker.diagnostics.text.append(name);
    checker.diagnostics.text.append(after);
    checker.failed = true;
}

fn report_verbatim_syntax(checker: Checker&, source: const u8[:], path: const u8[:], offset: i64) {
    report_module_format(checker, source, path, offset, if has_suffix(path, ".cts") || has_suffix(path, ".cjs") {
        "TS1286: ECMAScript imports and exports cannot be written in a CommonJS file under 'verbatimModuleSyntax'.\n"
    } else {
        "TS1295: ECMAScript imports and exports cannot be written in a CommonJS file under 'verbatimModuleSyntax'. Adjust the 'type' field in the nearest 'package.json' to make this file an ECMAScript module, or adjust your 'verbatimModuleSyntax', 'module', and 'moduleResolution' settings in TypeScript.\n"
    });
}

fn check_import_meta(checker: Checker&, source: const u8[:], path: const u8[:]) {
    if !checker.commonjs_source && (checker.module_kind >= MODULE_ES2020 || checker.module_kind == MODULE_SYSTEM) { return; }
    let expressions = checker.expressions;
    for &expression in expressions {
        if expression.kind != ExpressionKind.Property || expression.left < 0 { continue; }
        let receiver .= expressions[expression.left];
        if receiver.kind != ExpressionKind.Leaf || !spells(source, receiver.token, "import") ||
           spells(source, expression.token, "defer") || spells(source, expression.token, "source") { continue; }
        report_module_format(checker, source, path, receiver.token.start, if checker.commonjs_source {
            "TS1470: The 'import.meta' meta-property is not allowed in files which will build into CommonJS output.\n"
        } else {
            "TS1343: The 'import.meta' meta-property is only allowed when the '--module' option is 'es2020', 'es2022', 'esnext', 'system', 'node16', 'node18', 'node20', or 'nodenext'.\n"
        });
    }
}

const DEFERRED_IMPORT_FORMAT = "TS18060: Deferred imports are only supported when the '--module' flag is set to 'esnext' or 'preserve'.\n";

fn check_deferred_import(checker: Checker&, source: const u8[:], path: const u8[:], declaration: const Declaration&) {
    if !declaration.module_import { return; }
    let word = scan(source, declaration.keyword.end);
    if !defers_import(source, word) { return; }
    let binding = scan(source, word.end);
    if binding.kind == TokenKind.String {
        report_module_format(checker, source, path, word.start,
            "TS18117: A deferred import must specify a namespace binding.\n");
    } else if spells(source, binding, "{") {
        report_module_format(checker, source, path, word.start,
            "TS18059: Named imports are not allowed in a deferred import.\n");
    } else if !spells(source, binding, "*") {
        report_module_format(checker, source, path, word.start,
            "TS18058: Default imports are not allowed in a deferred import.\n");
    } else if checker.module_kind != MODULE_ESNEXT && checker.module_kind != MODULE_PRESERVE {
        report_module_format(checker, source, path, word.start, DEFERRED_IMPORT_FORMAT);
    }
}

// Report an import call that the module option rejects outright.
fn unsupported_import_call(checker: Checker&, source: const u8[:], path: const u8[:], offset: i64) -> bool {
    if checker.verbatim_module_syntax && checker.module_kind == MODULE_COMMONJS {
        report_verbatim_syntax(checker, source, path, offset);
        return true;
    }
    let word = scan(source, offset);
    if spells(source, word, "import") && scan_spells(source, word.end, ".") {
        if checker.module_kind == MODULE_ESNEXT || checker.module_kind == MODULE_PRESERVE { return false; }
        report_module_format(checker, source, path, offset, DEFERRED_IMPORT_FORMAT);
        return true;
    }
    if checker.module_kind != MODULE_ES2015 { return false; }
    report_module_format(checker, source, path, offset,
        "TS1323: Dynamic imports are only supported when the '--module' flag is set to 'es2020', 'es2022', 'esnext', 'commonjs', 'amd', 'system', 'umd', 'node16', 'node18', 'node20', or 'nodenext'.\n");
    return true;
}

fn quoted_text(source: const u8[:], token: Token) -> const u8[:] {
    if token.kind != TokenKind.String || token.end - token.start < 2 { return ""; }
    return source[token.start + 1..token.end - 1];
}

// TypeScript keeps syntax that could be read as JSX out of .mts and .cts files.
fn check_reserved_syntax(checker: Checker&, source: const u8[:], path: const u8[:]) {
    if !has_suffix(path, ".mts") && !has_suffix(path, ".cts") { return; }
    for &expression in checker.expressions {
        if (expression.kind == ExpressionKind.TypeAssertion || expression.kind == ExpressionKind.ConstAssertion) &&
           spells(source, expression.token, "<") {
            report_module_format(checker, source, path, expression.token.start,
                "TS7059: This syntax is reserved in files with the .mts or .cts extension. Use an `as` expression instead.\n");
        }
        if expression.kind != ExpressionKind.Arrow || expression.generator_method ||
           expression.generic_end <= expression.generic_start { continue; }
        // A function expression starts with its own keyword.
        if !spells(source, expression.token, "<") &&
           !(spells(source, expression.token, "async") && scan_spells(source, expression.token.end, "<")) { continue; }
        let generic .= checker.type_members[expression.generic_start];
        if generic.end != expression.generic_end { continue; }
        let name = generic.token;
        if scan_spells(source, name.end, ">") || scan_spells(source, name.end, "=") {
            report_module_format(checker, source, path, name.start,
                "TS7060: This syntax is reserved in files with the .mts or .cts extension. Add a trailing comma or explicit constraint.\n");
        }
    }
}

struct ImportAttributes { keyword: i64, count: i64, mode: bool, value: Token }

fn read_import_attributes(source: const u8[:], start: i64) -> ImportAttributes {
    let keyword = scan(source, start);
    let open = scan(source, keyword.end);
    var result = ImportAttributes { keyword: keyword.start, count: 0, mode: false, value: open };
    var token = scan(source, open.end);
    while token.kind != TokenKind.End && !spells(source, token, "}") {
        result.mode = result.count == 0 && quoted_text(source, token) == "resolution-mode";
        result.value = scan(source, scan(source, token.end).end);
        result.count += 1;
        token = scan(source, result.value.end);
        if spells(source, token, ",") { token = scan(source, token.end); }
    }
    return result;
}

fn overrides_resolution(source: const u8[:], attributes: const ImportAttributes&) -> bool {
    let requested = quoted_text(source, attributes.value);
    return attributes.mode && (requested == "import" || requested == "require");
}

fn check_statement_attributes(program: Program&, resolver: PackageResolver&, checker: Checker&, source: const u8[:],
                              path: const u8[:], declaration: const Declaration&) {
    let attributes = read_import_attributes(source, declaration.import_attributes);
    let valid = overrides_resolution(source, attributes);
    if declaration.type_only_reference {
        if attributes.mode && !valid && attributes.value.kind == TokenKind.String {
            report_module_format(checker, source, path, attributes.value.start,
                "TS1453: `resolution-mode` should be either `require` or `import`.\n");
        }
        return;
    }
    if checker.module_kind != MODULE_ESNEXT && checker.module_kind < MODULE_NODE18 {
        report_module_format(checker, source, path, attributes.keyword,
            "TS2823: Import attributes are only supported when the '--module' option is set to 'esnext', 'node18', 'node20', 'nodenext', or 'preserve'.\n");
    } else if emits_commonjs(program, resolver, path) {
        report_module_format(checker, source, path, attributes.keyword,
            "TS2856: Import attributes are not allowed on statements that compile to CommonJS 'require' calls.\n");
    } else if valid {
        report_module_format(checker, source, path, attributes.keyword,
            "TS1454: `resolution-mode` can only be set for type-only imports.\n");
    }
}

// Before Node 20, `require` cannot load an ECMAScript module.
fn requires_esm(program: Program&, resolver: PackageResolver&, checker: Checker&, dependency: i64) -> bool {
    if (checker.module_kind != MODULE_NODE16 && checker.module_kind != MODULE_NODE18) || dependency < 0 { return false; }
    let file = program.files[dependency];
    let target = program.paths[file.start..file.end];
    return !has_suffix(target, ".json") && program.parsed[dependency].is_module && node_esm_source(resolver, target);
}

fn append_module_conversion(resolver: PackageResolver&, path: const u8[:], message: Diagnostics&) {
    let typescript = has_suffix(path, ".ts");
    let extended = typescript || has_suffix(path, ".js");
    if declaration_source(path) || (!extended && !has_suffix(path, ".tsx") && !has_suffix(path, ".jsx")) { return; }
    var directory: u8[>..] = [];
    append_relative_path(resolver.cwd, path[..directory_end(path)], directory);
    let scope = nearest_package_scope(resolver, directory);
    let untyped = scope >= 0 && !resolver.package_scopes[scope].typed;
    message.text.append("  To convert this file to an ECMAScript module, ");
    if extended {
        message.text.append("change its file extension to '");
        message.text.append(if typescript { ".mts'" } else { ".mjs'" });
        message.text.append(if untyped { ", or " } else { " or " });
    }
    if untyped {
        message.text.append("add the field `\"type\": \"module\"` to '");
        let owner = resolver.package_scopes[scope].directory;
        append_relative_path(resolver.directory_keys[owner.start..owner.end], "package.json", message.text);
        message.text.append("'.\n");
    } else { message.text.append("create a local package.json file with `{ \"type\": \"module\" }`.\n"); }
}

fn check_required_module(program: Program&, resolver: PackageResolver&, checker: Checker&, source: const u8[:],
                         path: const u8[:], declaration: const Declaration&) {
    if !requires_esm(program, resolver, checker, declaration.dependency) { return; }
    let name = quoted_text(source, declaration.name);
    if declaration.import_equals {
        report_named_format(checker, source, path, declaration.name.start, "TS1471: Module '", name,
            "' cannot be imported using this construct. The specifier only resolves to an ES module, which cannot be imported with 'require'. Use an ECMAScript import instead.\n");
        return;
    }
    if node_esm_source(resolver, path) { return; }
    if declaration.import_attributes >= 0 {
        let attributes = read_import_attributes(source, declaration.import_attributes);
        if overrides_resolution(source, attributes) { return; }
    }
    if declaration.type_only_reference && !declaration.reexport {
        report_module_format(checker, source, path, declaration.name.start,
            "TS1541: Type-only import of an ECMAScript module from a CommonJS module must have a 'resolution-mode' attribute.\n");
    } else {
        report_named_format(checker, source, path, declaration.name.start,
            "TS1479: The current file is a CommonJS module whose imports will produce 'require' calls; however, the referenced file is an ECMAScript module and cannot be imported with 'require'. Consider writing a dynamic 'import(\"",
            name, "\")' call instead.\n");
    }
    append_module_conversion(resolver, path, checker.diagnostics);
}

fn check_required_types(program: Program&, resolver: PackageResolver&, checker: Checker&, source: const u8[:],
                        path: const u8[:], references: Span) {
    if checker.module_kind != MODULE_NODE16 && checker.module_kind != MODULE_NODE18 { return; }
    for index in references.start..references.end {
        let reference = program.import_types[index];
        if reference.syntax < 0 { continue; }
        let kind = checker.type_members[reference.syntax].kind;
        if kind != TypeSyntaxKind.ImportType && kind != TypeSyntaxKind.ImportTypeQuery { continue; }
        let specifier = checker.type_members[reference.syntax + 1].token;
        if scan_spells(source, specifier.end, ",") || !requires_esm(program, resolver, checker, reference.dependency) ||
           node_esm_source(resolver, path) { continue; }
        report_module_format(checker, source, path, specifier.start,
            "TS1542: Type import of an ECMAScript module from a CommonJS module must have a 'resolution-mode' attribute.\n");
        append_module_conversion(resolver, path, checker.diagnostics);
    }
}

fn isolated_flag_name(checker: Checker&) -> const u8[:] {
    return if checker.verbatim_module_syntax { "verbatimModuleSyntax" } else { "isolatedModules" };
}

fn check_const_enum_alias(checker: Checker&, source: const u8[:], path: const u8[:], offset: i64,
                          member: const ModuleExport&) {
    if !checker.verbatim_module_syntax || !member.has_value || member.value_origin < 0 { return; }
    let definition = get(checker.enum_definitions, member.value_origin);
    if definition != null { check_ambient_enum_access(checker, source, path, offset, definition); }
}

// A target that is neither a value nor a type-only view of one is a type.
fn type_only_target(member: const ModuleExport&) -> bool {
    return !member.has_value && !member.type_only_value;
}

fn local_value_declared(checker: Checker&, source: const u8[:], name: const u8[:]) -> bool {
    if get(checker.symbols, name) != null { return true; }
    let space = get(checker.namespace_declarations, name);
    return space != null && declared_namespace_has_value(checker, source, space);
}

fn module_member_exists(member: const ModuleExport&) -> bool {
    return member.has_value || member.has_type || member.type_only_value ||
           member.namespace_file != -1 || member.namespace_exports.start >= 0;
}

fn check_isolated_import(checker: Checker&, source: const u8[:], path: const u8[:], declaration: const Declaration&,
                         specifier: const ExportSpecifier&, member: const ModuleExport&) {
    let offset = if declaration.import_equals { declaration.statement_start } else { specifier.start };
    let is_type = type_only_target(member);
    if is_type && declaration.import_equals && declaration.exported {
        report_named_format(checker, source, path, offset,
            "TS1269: Cannot use 'export import' on a type or type-only namespace when '", isolated_flag_name(checker),
            "' is enabled.\n");
    }
    // The verbatim rule already reports an import that is not type-only.
    if checker.isolated_option && local_value_declared(checker, source, module_export_name(checker, source, specifier.public_name)) {
        report_named_format(checker, source, path, offset, "TS2865: Import '",
            module_export_name(checker, source, specifier.public_name),
            "' conflicts with local value, so must be declared with a type-only import when 'isolatedModules' is enabled.\n");
    }
    if checker.verbatim_module_syntax && !member.has_value {
        let name = module_export_name(checker, source, specifier.local);
        report_named_format(checker, source, path, offset, if is_type { "TS1484: '" } else { "TS1485: '" }, name,
            if is_type { "' is a type and must be imported using a type-only import when 'verbatimModuleSyntax' is enabled.\n" }
            else { "' resolves to a type-only declaration and must be imported using a type-only import when 'verbatimModuleSyntax' is enabled.\n" });
    }
}

fn check_isolated_export(checker: Checker&, source: const u8[:], path: const u8[:],
                         specifier: const ExportSpecifier&, member: const ModuleExport&) {
    if member.has_value { return; }
    let is_type = type_only_target(member);
    seek_diagnostic(checker, source, specifier.start);
    append_diagnostic_position(checker.diagnostics, path, checker.position);
    let message .= checker.diagnostics.text;
    if is_type {
        message.append("TS1205: Re-exporting a type when '");
        message.append(isolated_flag_name(checker));
        message.append("' is enabled requires using 'export type'.\n");
    } else {
        message.append("TS1448: '");
        message.append(module_export_name(checker, source, specifier.local));
        message.append("' resolves to a type-only declaration and must be re-exported using a type-only re-export when '");
        message.append(isolated_flag_name(checker));
        message.append("' is enabled.\n");
    }
    checker.failed = true;
}

fn check_esm_specifier(checker: Checker&, source: const u8[:], path: const u8[:], offset: i64, commonjs: bool) {
    if !commonjs { return; }
    if checker.verbatim_module_syntax {
        report_verbatim_syntax(checker, source, path, offset);
    } else if checker.module_kind == MODULE_PRESERVE {
        report_module_format(checker, source, path, offset,
            "TS1293: ECMAScript module syntax is not allowed in a CommonJS module when 'module' is set to 'preserve'.\n");
    }
}

fn export_modifier_start(source: const u8[:], declaration: const Declaration&) -> i64 {
    var token = scan(source, declaration.statement_start);
    var depth = 0;
    while token.kind != TokenKind.End && (depth > 0 || !spells(source, token, "export")) {
        if spells(source, token, "(") || spells(source, token, "{") || spells(source, token, "[") { depth += 1; }
        if spells(source, token, ")") || spells(source, token, "}") || spells(source, token, "]") { depth -= 1; }
        if depth == 0 && token.start >= declaration.name.start && declaration.name.end > declaration.statement_start {
            return declaration.statement_start;
        }
        token = scan(source, token.end);
    }
    return token.start;
}

fn shorthand_module(program: Program&, dependency: i64) -> bool {
    return dependency <= FIRST_AMBIENT_MODULE && program.ambient_modules[FIRST_AMBIENT_MODULE - dependency].shorthand;
}

// The parser first reads an `await` before a bracket, template, sign or new
// line as a name. In a module it then parses that whole statement again in an
// await context, where the top-level rules no longer apply. Exported classes
// and default exports always use that context.
fn reparsed_await(checker: Checker&, source: const u8[:], offset: i64) -> bool {
    if !checker.is_module { return false; }
    var start = -1;
    var end = source.len;
    var context_start = -1;
    for &declaration in checker.declarations {
        if declaration.class_member || declaration.namespace_owner >= 0 || declaration.binding_leaf ||
           (declaration.initializer >= 0 && !declaration.starts_statement) { continue; }
        let at = declaration.statement_start;
        if at > offset { end = min(end, at); continue; }
        if at < start { continue; }
        start = at;
        if (declaration.class_declaration && declaration.exported) ||
           (declaration.default_export && !declaration.function_declaration && !declaration.interface_type) { context_start = at; }
    }
    if start < 0 { return false; }
    if context_start == start { return true; }
    for &expression in checker.expressions {
        if !expression.top_level_await || expression.token.start < start || expression.token.start >= end { continue; }
        let operand = scan(source, expression.token.end);
        if operand.line_break || (operand.kind != TokenKind.Identifier && operand.kind != TokenKind.Number &&
           operand.kind != TokenKind.BigInt && operand.kind != TokenKind.String) { return true; }
    }
    return false;
}

// Node loads a JSON file into an ECMAScript module only as a default export.
fn check_json_import(program: Program&, resolver: PackageResolver&, checker: Checker&, source: const u8[:],
                     path: const u8[:], declaration: const Declaration&, specifiers: const ExportSpecifier[:]) {
    if checker.module_kind < MODULE_NODE16 || checker.module_kind > MODULE_NODENEXT || declaration.dependency < 0 ||
       declaration.import_equals || specifiers.len == 0 || !node_esm_source(resolver, path) { return; }
    let file = program.files[declaration.dependency];
    if !has_suffix(program.paths[file.start..file.end], ".json") { return; }
    let kind = module_name(checker.module_kind);
    var typed = declaration.type_only_reference || declaration.reexport || checker.module_kind == MODULE_NODE16;
    if declaration.import_attributes >= 0 {
        let keyword = scan(source, declaration.import_attributes);
        var token = scan(source, scan(source, keyword.end).end);
        while token.kind != TokenKind.End && !spells(source, token, "}") {
            let value = scan(source, scan(source, token.end).end);
            if (spells(source, token, "type") || quoted_text(source, token) == "type") && quoted_text(source, value) == "json" { typed = true; }
            token = scan(source, value.end);
            if spells(source, token, ",") { token = scan(source, token.end); }
        }
    }
    if !typed {
        report_named_format(checker, source, path, declaration.name.start,
            "TS1543: Importing a JSON file into an ECMAScript module requires a 'type: \"json\"' import attribute when 'module' is set to '",
            kind, "'.\n");
    }
    for specifier in specifiers {
        if specifier.default_import || specifier.namespace_specifier || spells(source, specifier.local, "default") { continue; }
        report_named_format(checker, source, path, specifier.local.start,
            "TS1544: Named imports from a JSON file into an ECMAScript module are not allowed when 'module' is set to '",
            kind, "'.\n");
    }
}
