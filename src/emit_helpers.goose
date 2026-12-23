import packages;
import diagnostics;

// With importHelpers, syntax that needs a runtime helper imports it from tslib.
// Report a missing module once per file and each missing helper once.

enum EmitHelpers {
    Resources, AsyncGenerator, Awaiter, Decorate, DecorateParameter, StandardDecorators, NamedDecorators, ExportStar,
    ImportDefault, ImportStar, ObjectRest, AsyncValues,
}

fn helper_names(helpers: EmitHelpers) -> const u8[:] {
    return match helpers {
        Resources => "__addDisposableResource __disposeResources",
        AsyncGenerator => "__asyncGenerator __await",
        Awaiter => "__awaiter",
        Decorate => "__decorate",
        DecorateParameter => "__decorate __param",
        StandardDecorators => "__esDecorate __runInitializers",
        NamedDecorators => "__esDecorate __runInitializers __setFunctionName",
        ExportStar => "__exportStar",
        ImportDefault => "__importDefault",
        ImportStar => "__importStar",
        ObjectRest => "__rest",
        AsyncValues => "__asyncValues",
    };
}

struct HelperRequest { start: i64, helpers: EmitHelpers }

// The module format one file is emitted in, which can differ from the option.
fn emits_commonjs(program: Program&, resolver: PackageResolver&, path: const u8[:]) -> bool {
    if program.module_assignment == ModuleAssignmentMode.Preserve { return false; }
    if has_suffix(path, ".cts") || has_suffix(path, ".cjs") { return true; }
    if has_suffix(path, ".mts") || has_suffix(path, ".mjs") { return false; }
    if program.module_assignment == ModuleAssignmentMode.Node { return !node_esm_source(resolver, path); }
    return program.module_assignment == ModuleAssignmentMode.CommonJS;
}

fn request_decorator_helpers(program: Program&, source: const u8[:], declarations: const Declaration[:],
                             parameters: const Parameter[:], expressions: const Expression[:],
                             requests: HelperRequest[>..]&) {
    let legacy = program.experimental_decorators;
    if !legacy && program.target_year == 9999 { return; }
    for &declaration, index in declarations {
        if declaration.ambient { continue; }
        if legacy && (declaration.class_member || declaration.class_declaration) {
            for &parameter in parameters[declaration.parameter_start..declaration.parameter_end] {
                if parameter.decorators < 0 { continue; }
                requests.push(HelperRequest { start: expressions[parameter.decorators].token.start,
                                              helpers: EmitHelpers.DecorateParameter });
            }
        }
        if declaration.decorators < 0 { continue; }
        let start = expressions[declaration.decorators].token.start;
        if legacy {
            requests.push(HelperRequest { start: start, helpers: EmitHelpers.Decorate });
            continue;
        }
        var named = declaration.class_member && source[declaration.name.start] == '#' &&
                    (declaration.initializer < 0 && declaration.method_body >= 0 || declaration.auto_accessor);
        if declaration.class_declaration {
            named = declaration.anonymous;
            for &member in declarations[index + 1..min(index + 1 + declaration.class_member_count, declarations.len)] {
                named = named || member.decorators >= 0 || member.static_block ||
                        (member.static_member && source[member.name.start] == '#');
            }
        }
        requests.push(HelperRequest { start: start, helpers: if named { EmitHelpers.NamedDecorators }
                                                             else { EmitHelpers.StandardDecorators } });
    }
}

fn request_module_helpers(source: const u8[:], declarations: const Declaration[:], specifiers: const ExportSpecifier[:],
                          requests: HelperRequest[>..]&) {
    for &declaration in declarations {
        let importing = declaration.module_import && declaration.named_import && !declaration.import_equals &&
                     !declaration.qualified_import;
        if !importing && !declaration.reexport { continue; }
        let start = declaration.statement_start;
        if declaration.star_export { requests.push(HelperRequest { start: start, helpers: EmitHelpers.ExportStar }); }
        var namespace_import = false;
        for &specifier in specifiers[declaration.export_start..declaration.export_end] {
            namespace_import = namespace_import || specifier.namespace_specifier;
        }
        if namespace_import { requests.push(HelperRequest { start: start, helpers: EmitHelpers.ImportStar }); }
        for &specifier in specifiers[declaration.export_start..declaration.export_end] {
            if specifier.namespace_specifier { continue; }
            let name = specifier.local;
            let named_default = spells(source, name, "default") || spells(source, name, "\"default\"") ||
                                spells(source, name, "'default'");
            if specifier.default_import {
                if !namespace_import { requests.push(HelperRequest { start: start, helpers: EmitHelpers.ImportDefault }); }
            } else if named_default {
                requests.push(HelperRequest { start: specifier.start, helpers: EmitHelpers.ImportDefault });
            }
        }
    }
}

fn object_rest_start(source: const u8[:], expressions: const Expression[:], pattern: i64) -> i64 {
    var next = expressions[pattern].left;
    while next >= 0 {
        let member .= expressions[next];
        if spells(source, member.token, "...") { return scan(source, member.token.end).start; }
        next = member.right;
    }
    return -1;
}

fn async_modifier_start(source: const u8[:], start: i64) -> i64 {
    var end = start;
    while end > 0 && source[end - 1] <= ' ' { end -= 1; }
    return if ends_with(source[..end], "async") { end - 5 } else { start };
}

fn request_function_helpers(program: Program&, checker: Checker&, source: const u8[:], requests: HelperRequest[>..]&) {
    let expressions = checker.expressions;
    if program.target_year >= 2018 { return; }
    for &statement in checker.statements {
        if statement.iteration_await != IterationAwait.None {
            requests.push(HelperRequest { start: statement.token.start, helpers: EmitHelpers.AsyncValues });
        }
    }
    for &declaration in checker.declarations {
        if declaration.ambient { continue; }
        if declaration.binding_pattern >= 0 && !declaration.binding_leaf &&
           has_object_rest_binding(source, expressions, declaration.binding_pattern) {
            requests.push(HelperRequest { start: object_rest_start(source, expressions, declaration.binding_pattern),
                                          helpers: EmitHelpers.ObjectRest });
        }
        if !declaration.async_function { continue; }
        let start = if declaration.anonymous { declaration.statement_start } else { declaration.name.start };
        if declaration.generator { requests.push(HelperRequest { start: start, helpers: EmitHelpers.AsyncGenerator }); }
        else if program.target_year < 2017 { requests.push(HelperRequest { start: start, helpers: EmitHelpers.Awaiter }); }
    }
    for &expression in expressions {
        if expression.kind != ExpressionKind.Arrow || !expression.async_function { continue; }
        // A named function or method is reported at its name, and any other at its modifier.
        let start = if expression.alternate >= 0 { expressions[expression.alternate].token.start }
                    else if expression.generator_method { expression.token.start }
                    else { async_modifier_start(source, expression.token.start) };
        if expression.generator { requests.push(HelperRequest { start: start, helpers: EmitHelpers.AsyncGenerator }); }
        else if program.target_year < 2017 { requests.push(HelperRequest { start: start, helpers: EmitHelpers.Awaiter }); }
    }
}

fn check_emit_helpers(program: Program&, resolver: PackageResolver&, checker: Checker&, specifiers: const ExportSpecifier[:],
                      source: const u8[:], path: const u8[:]) {
    var requests: HelperRequest[>..] = [];
    if program.target_year != 9999 {
        for &declaration in checker.declarations {
            if !declaration.ambient && declaration.resource != ResourceKind.None && declaration.starts_statement {
                requests.push(HelperRequest { start: declaration.statement_start, helpers: EmitHelpers.Resources });
            }
        }
        for &statement in checker.statements {
            if statement.resource != ResourceKind.None {
                requests.push(HelperRequest { start: statement.token.start, helpers: EmitHelpers.Resources });
            }
        }
    }
    request_decorator_helpers(program, source, checker.declarations, checker.parameters, checker.expressions, requests);
    request_function_helpers(program, checker, source, requests);
    if emits_commonjs(program, resolver, path) { request_module_helpers(source, checker.declarations, specifiers, requests); }
    if requests.len == 0 { return; }
    sort(requests) { a, b => a.start < b.start }
    var module = ambient_module_dependency(program, "tslib");
    if module == -1 {
        var resolved: u8[>..] = [];
        let found, _ = resolve_package_path(resolver, path, "tslib", ResolutionKind.Source, resolved);
        if found {
            let file = get(program.visited, resolved);
            if file == null { return; }
            module = file;
        } else {
            let javascript, _ = resolve_package_path(resolver, path, "tslib", ResolutionKind.JavaScript, resolved);
            if javascript { return; }
            seek_diagnostic(checker, source, requests[0].start);
            append_diagnostic_position(checker.diagnostics, path, checker.position);
            checker.diagnostics.text.append("TS2354: This syntax requires an imported helper but module 'tslib' cannot be found.\n");
            checker.failed = true;
            return;
        }
    }
    // A shorthand ambient module and an unavailable export list have no missing members.
    if module <= FIRST_AMBIENT_MODULE && program.ambient_modules[FIRST_AMBIENT_MODULE - module].shorthand { return; }
    var reported: u8[>..] = [];
    for request in requests {
        let names = helper_names(request.helpers);
        var start = 0;
        while start < names.len {
            let word = next_word(names, start);
            let name = names[word.start..word.end];
            start = word.end + 1;
            if contains_option(reported, name) { continue; }
            reported.append(name);
            reported.push(' ');
            let _, found = find_module_export(program, module, name);
            if found { continue; }
            seek_diagnostic(checker, source, request.start);
            append_diagnostic_position(checker.diagnostics, path, checker.position);
            checker.diagnostics.text.append("TS2343: This syntax requires an imported helper named '");
            checker.diagnostics.text.append(name);
            checker.diagnostics.text.append("' which does not exist in 'tslib'. Consider upgrading your version of 'tslib'.\n");
            checker.failed = true;
        }
    }
}
