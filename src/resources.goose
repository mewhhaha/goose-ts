// Explicit resource management JS runtime helpers, matching the TypeScript emit protocol.
// Adapted from TypeScript's printer helpers (Microsoft, Apache-2.0).

struct ResourceIterationName { binding: Span, last_number: i64 }

root struct ResourceNames {
    active: bool,
    environment: i64 = 0,
    error: i64 = 0,
    result: i64 = 0,
    iterations: ResourceIterationName[>..] = [],
}

fn report_resource_context(checker: Checker&, source: const u8[:], path: const u8[:], token: Token,
                           context: IterationAwait) {
    if context == IterationAwait.Function || context == IterationAwait.None ||
       (context == IterationAwait.TopLevel && checker.is_module &&
        checker.top_level_await_options && !checker.commonjs_source) ||
       (context == IterationAwait.TopLevel && reparsed_await(checker, source, token.start)) { return; }
    seek_diagnostic(checker, source, token.start);
    if context == IterationAwait.Invalid {
        append_diagnostic_position(checker.diagnostics, path, checker.position);
        checker.diagnostics.text.append("TS2852: 'await using' statements are only allowed within async functions and at the top levels of modules.\n");
    } else if context == IterationAwait.StaticBlock {
        append_diagnostic_position(checker.diagnostics, path, checker.position);
        checker.diagnostics.text.append("TS18054: 'await using' statements cannot be used inside a class static block.\n");
    } else {
        if !checker.is_module {
            append_diagnostic_position(checker.diagnostics, path, checker.position);
            checker.diagnostics.text.append("TS2853: 'await using' statements are only allowed at the top level of a file when that file is a module, but this file has no imports or exports. Consider adding an empty 'export {}' to make this file a module.\n");
        }
        if checker.commonjs_source {
            report_commonjs_await(checker.diagnostics, path, checker.position);
        } else if !checker.top_level_await_options {
            append_diagnostic_position(checker.diagnostics, path, checker.position);
            checker.diagnostics.text.append("TS2854: Top-level 'await using' statements are only allowed when the 'module' option is set to 'es2022', 'esnext', 'system', 'node16', 'node18', 'node20', 'nodenext', or 'preserve', and the 'target' option is set to 'es2017' or higher.\n");
        }
    }
    checker.failed = true;
}

fn resource_kind_text(resource: ResourceKind) -> const u8[:] {
    return if resource == ResourceKind.Async { "await using" } else { "using" };
}

// Iterator describes the protocol only. IteratorObject and Generator also
// inherit the built-in disposal method. Their async counterparts require
// an await using declaration.
fn nondisposable_annotation(checker: Checker&, source: const u8[:], owner: i64, first: i64, last: i64,
                            asynchronous: bool, display: Diagnostics&) -> bool {
    if first >= last { return false; }
    let node .= checker.type_members[first];
    if node.end != last || node.keyof || node.intersection { return false; }
    let view = TypeView { syntax: Span { start: first, end: last }, owner: owner };
    if node.kind == TypeSyntaxKind.Object && node.base_end == last {
        return append_jsx_object_annotation(checker, source, checker.declarations,
                                            Span { start: first + 1, end: last }, display, 8);
    }
    if node.kind == TypeSyntaxKind.Name && node.base_end < last {
        if node.readonly_start >= 0 { display.text.append("readonly "); }
        return append_assignment_reference(checker, source, view, display);
    }
    if (node.kind != TypeSyntaxKind.Name && node.kind != TypeSyntaxKind.Generic) || node.base_end != last { return false; }
    let name = source[node.token.start..node.token.end];
    if name == "object" { display.text.append("{}"); return true; }
    if name == "AsyncDisposable" && !asynchronous && !contains(checker.aliases, name) && !contains(checker.imports, name) {
        display.text.append(name);
        return true;
    }
    if !unshadowed_standard_type(checker, source, node.token) || global_binding(checker, name).has_type { return false; }
    if name == "Array" || name == "ReadonlyArray" {
        if name == "ReadonlyArray" { display.text.append("readonly "); }
        if node.arguments != 1 || !append_assignment_reference(checker, source, type_argument_view(checker, view, 0), display) { return false; }
        display.text.append("[]");
        return true;
    }
    let async_only = name == "AsyncGenerator" || name == "AsyncIteratorObject";
    if async_only && asynchronous { return false; }
    if !async_only && !contains_sorted_name("AsyncIterable AsyncIterableIterator AsyncIterator Date Iterable IterableIterator Iterator Map Promise ReadonlyMap ReadonlySet Set", name) { return false; }
    let iterator = async_only || name == "Iterator" || name == "AsyncIterator";
    let count = if iterator { 3 } else { node.arguments };
    if iterator && (node.arguments < 1 || node.arguments > 3) { return false; }
    display.text.append(name);
    for ordinal in count {
        display.text.append(if ordinal == 0 { "<" } else { ", " });
        if ordinal >= node.arguments {
            display.text.append(if name == "AsyncIteratorObject" { "unknown" } else { "any" });
        } else if !append_assignment_reference(checker, source, type_argument_view(checker, view, ordinal), display) { return false; }
    }
    if count > 0 { display.text.push('>'); }
    return true;
}

fn check_resource_initializer(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64, expression: i64,
                              types: u8, resource: ResourceKind) {
    if expression < 0 { return; }
    let input = ungroup(checker.expressions, expression);
    let value .= checker.expressions[input];
    let primitive = (types & (TYPE_STRING | TYPE_NUMBER | TYPE_BOOLEAN | TYPE_BIGINT | TYPE_VOID)) != 0;
    let asynchronous = resource == ResourceKind.Async;
    var annotation = Span { start: 0, end: 0 };
    var unknown = UnknownBindingType.Other;
    var nullable = false;
    var broad_object = false;
    if checker.disposable_library && value.kind == ExpressionKind.Leaf && value.token.kind == TokenKind.Identifier {
        let first, last, _ = expression_annotation(checker, source, checker.declarations, checker.expressions, owner, input);
        annotation = Span { start: first, end: last };
        let member = nonnull_union_constituent(checker, source, annotation);
        if member.start < member.end { annotation = member; }
        if checker.strict_null_checks {
            let slot = saved_flow_slot(checker, source, checker.declarations[owner], checker.expressions, input);
            if slot >= 0 {
                let fact = flow_at(checker, slot, input);
                if fact.value >= 0 {
                    let flow .= checker.flow_values[fact.value];
                    if flow.kind == FlowValueKind.Narrow && (flow.mask & ~(TYPE_NULLISH | TYPE_VOID)) == 0 { return; }
                }
            }
            nullable = expression_nullish_type(checker, source, checker.declarations, checker.expressions, owner, input) != 0;
        }
        if types == TYPE_UNKNOWN {
            unknown = unknown_binding_type(checker, source, checker.declarations, checker.expressions, owner, input);
            broad_object = annotation.start < annotation.end && spells(source, checker.type_members[annotation.start].token, "object");
        } else if !primitive { return; }
    } else if !primitive && (!checker.disposable_library || value.kind != ExpressionKind.Object || value.left >= 0) {
        return;
    }
    var display = Diagnostics {};
    if primitive && nullable {
        if !append_assignment_reference(checker, source, TypeView { syntax: annotation, owner: owner }, display) { nullable = false; }
    } else if !primitive && unknown != UnknownBindingType.Unknown {
        if value.kind == ExpressionKind.Object || unknown == UnknownBindingType.NonNullish { display.text.append("{}"); }
        else if !nondisposable_annotation(checker, source, owner, annotation.start, annotation.end, asynchronous, display) { return; }
    }
    if !checker.disposable_library && (!global_binding(checker, "Disposable").has_type ||
       (asynchronous && !global_binding(checker, "AsyncDisposable").has_type)) { return; }
    seek_diagnostic(checker, source, expression_start(checker.expressions, expression));
    append_diagnostic_position(checker.diagnostics, path, checker.position);
    let missing = !primitive && unknown != UnknownBindingType.Unknown;
    let direct = missing && !nullable && !broad_object;
    if asynchronous {
        checker.diagnostics.text.append("TS2851: The initializer of an 'await using' declaration must be either an object with a '[Symbol.asyncDispose]()' or '[Symbol.dispose]()' method, or be 'null' or 'undefined'.\n");
    } else if !direct {
        checker.diagnostics.text.append("TS2850: The initializer of a 'using' declaration must be either an object with a '[Symbol.dispose]()' method, or be 'null' or 'undefined'.\n");
    }
    if !asynchronous && missing {
        checker.diagnostics.text.append(if direct { "TS2741: " } else { "  " });
        checker.diagnostics.text.append("Property '[Symbol.dispose]' is missing in type '");
        checker.diagnostics.text.append(display.text);
        checker.diagnostics.text.append("' but required in type 'Disposable'.\n");
        if annotation.start < annotation.end {
            let node .= checker.type_members[annotation.start];
            if node.base_end == annotation.end && (spells(source, node.token, "AsyncDisposable") ||
               spells(source, node.token, "AsyncIteratorObject") || spells(source, node.token, "AsyncGenerator")) {
                checker.diagnostics.text.append("  This initializer has a '[Symbol.asyncDispose]()' method. Did you mean to use 'await using'?\n");
            }
        }
    } else if nullable && display.text.len > 0 {
        checker.diagnostics.text.append("  Type '");
        checker.diagnostics.text.append(display.text);
        checker.diagnostics.text.append("' is not assignable to type '");
        checker.diagnostics.text.append(if asynchronous { "AsyncDisposable | Disposable | null | undefined" } else { "Disposable" });
        checker.diagnostics.text.append("'.\n");
    }
    checker.failed = true;
}

fn report_resource_global_types(program: Program&) {
    if program.disposable_library { return; }
    let lacks_sync = !contains(program.global_bindings, "Disposable");
    let lacks_async = !contains(program.global_bindings, "AsyncDisposable");
    if !lacks_sync && !lacks_async { return; }
    var sync = false;
    var asynchronous = false;
    for &parsed in program.parsed {
        if !parsed.has_resource_syntax || !parsed.check_diagnostics { continue; }
        for issue in program.grammar[parsed.grammar.start..parsed.grammar.end] {
            if issue.code == 1039 && issue.first_name >= 0 {
                sync = true;
                let source = program.sources[parsed.source.start..parsed.source.end];
                if scan_spells(source, issue.first_name, "await") { asynchronous = true; break; }
            }
        }
        // Only an initializer requires a check against the disposal protocol.
        // Iteration variables and missing initializers have separate diagnostics.
        for &declaration in program.declarations[parsed.declarations.start..parsed.declarations.end] {
            if declaration.resource == ResourceKind.None || declaration.initializer < 0 ||
               declaration.binding_pattern >= 0 { continue; }
            sync = true;
            if declaration.resource == ResourceKind.Async { asynchronous = true; break; }
        }
        if !asynchronous {
            let locals = program.locals[parsed.locals.start..parsed.locals.end];
            for &statement in program.statements[parsed.statements.start..parsed.statements.end] {
                if statement.kind != StatementKind.Local || statement.resource == ResourceKind.None { continue; }
                for &binding in locals[statement.child..statement.alternate] {
                    if binding.binding_owner != statement.token.start || binding.binding_root >= 0 ||
                       binding.initializer < 0 { continue; }
                    sync = true;
                    asynchronous = statement.resource == ResourceKind.Async;
                    break;
                }
                if asynchronous { break; }
            }
        }
        if asynchronous || (sync && !lacks_async) { break; }
    }
    if asynchronous && lacks_async {
        write_stdout("error TS2318: Cannot find global type 'AsyncDisposable'.\n");
        program.failed = true;
    }
    if sync && lacks_sync {
        write_stdout("error TS2318: Cannot find global type 'Disposable'.\n");
        program.failed = true;
    }
}

fn report_resource_initializer_required(checker: Checker&, source: const u8[:], path: const u8[:],
                                        name: Token, resource: ResourceKind, unannotated: bool) {
    seek_diagnostic(checker, source, name.start);
    append_diagnostic_position(checker.diagnostics, path, checker.position);
    checker.diagnostics.text.append("TS1155: '");
    checker.diagnostics.text.append(resource_kind_text(resource));
    checker.diagnostics.text.append("' declarations must be initialized.\n");
    if unannotated && checker.no_implicit_any {
        report_implicit_any_variable(checker.diagnostics, path, checker.position, source[name.start..name.end]);
    }
    checker.failed = true;
}

fn report_resource_pattern(checker: Checker&, source: const u8[:], path: const u8[:], pattern: i64, resource: ResourceKind) {
    seek_diagnostic(checker, source, checker.expressions[pattern].token.start);
    append_diagnostic_position(checker.diagnostics, path, checker.position);
    checker.diagnostics.text.append("TS1492: '");
    checker.diagnostics.text.append(resource_kind_text(resource));
    checker.diagnostics.text.append("' declarations may not have binding patterns.\n");
    checker.failed = true;
}

fn check_resource_declaration(checker: Checker&, source: const u8[:], path: const u8[:],
                              declaration: const Declaration&) {
    if declaration.binding_leaf { return; }
    let resource = declaration.resource;
    let token = scan(source, declaration.statement_start);
    if declaration.starts_statement && (declaration.exported || spells(source, token, "declare")) {
        seek_diagnostic(checker, source, token.start);
        report_grammar_issue(checker.diagnostics, path, checker.position, source,
                             GrammarIssue { start: token.start, code: if resource == ResourceKind.Async { 1495 } else { 1491 } });
        checker.failed = true;
    } else if declaration.starts_statement {
        if declaration.ambient {
            seek_diagnostic(checker, source, token.start);
            report_grammar_issue(checker.diagnostics, path, checker.position, source,
                                 GrammarIssue { start: token.start, code: if resource == ResourceKind.Async { 1546 } else { 1545 } });
            checker.failed = true;
        } else if resource == ResourceKind.Async {
            report_resource_context(checker, source, path, token,
                if declaration.namespace_owner >= 0 { IterationAwait.Invalid } else { IterationAwait.TopLevel });
        }
    }
    if declaration.binding_pattern >= 0 {
        report_resource_pattern(checker, source, path, declaration.binding_pattern, resource);
    } else if !declaration.ambient && declaration.initializer < 0 {
        report_resource_initializer_required(checker, source, path, declaration.name, resource,
                                             declaration.type_start == declaration.type_end);
    }
}

fn append_resource_name(output: u8[>..]&, prefix: const u8[:], number: i64) {
    output.append(prefix);
    output.push('_');
    format(output, number);
}

fn next_resource_name(source: const u8[:], prefix: const u8[:], previous: i64) -> i64 {
    var number = previous;
    var name: u8[>..] = [];
    loop {
        number += 1;
        name.resize(0);
        append_resource_name(name, prefix, number);
        if !source_uses_identifier(source, name) { return number; }
    }
}

fn emit_resource_scope_start(output: u8[>..]&, indent: i64, environment: i64) {
    output.append("const ");
    append_resource_name(output, "env", environment);
    output.append(" = { stack: [], error: void 0, hasError: false };");
    emit_line(output, indent);
    output.append("try {");
}

fn emit_resource_scope_end(output: u8[>..]&, indent: i64, environment: i64, error: i64, result: i64,
                           line_started: bool = false) {
    if line_started { for _ in indent { output.append("    "); } }
    else { emit_line(output, indent); }
    output.push('}');
    emit_line(output, indent);
    output.append("catch (");
    append_resource_name(output, "e", error);
    output.append(") {");
    emit_line(output, indent + 1);
    append_resource_name(output, "env", environment);
    output.append(".error = ");
    append_resource_name(output, "e", error);
    output.push(';');
    emit_line(output, indent + 1);
    append_resource_name(output, "env", environment);
    output.append(".hasError = true;");
    emit_line(output, indent);
    output.push('}');
    emit_line(output, indent);
    output.append("finally {");
    emit_line(output, indent + 1);
    if result > 0 {
        output.append("const ");
        append_resource_name(output, "result", result);
        output.append(" = ");
    }
    output.append("__disposeResources(");
    append_resource_name(output, "env", environment);
    output.append(");");
    if result > 0 {
        emit_line(output, indent + 1);
        output.append("if (");
        append_resource_name(output, "result", result);
        output.push(')');
        emit_line(output, indent + 2);
        output.append("await ");
        append_resource_name(output, "result", result);
        output.push(';');
    }
    emit_line(output, indent);
    output.push('}');
}

fn reserve_resource_environment(source: const u8[:], names: ResourceNames&) -> i64 {
    names.environment = next_resource_name(source, "env", names.environment);
    return names.environment;
}

fn reserve_iteration_name(source: const u8[:], names: ResourceNames&, token: Token) -> i64 {
    let prefix = source[token.start..token.end];
    if prefix == "env" { return reserve_resource_environment(source, names); }
    if prefix == "e" {
        names.error = next_resource_name(source, prefix, names.error);
        return names.error;
    }
    if prefix == "result" {
        names.result = next_resource_name(source, prefix, names.result);
        return names.result;
    }
    for &entry, index in names.iterations {
        if source[entry.binding.start..entry.binding.end] == prefix {
            let number = next_resource_name(source, prefix, entry.last_number);
            names.iterations[index].last_number = number;
            return number;
        }
    }
    let number = next_resource_name(source, prefix, 0);
    names.iterations.push(ResourceIterationName {
        binding: Span { start: token.start, end: token.end }, last_number: number,
    });
    return number;
}

fn reserve_resource_cleanup(source: const u8[:], names: ResourceNames&, awaited: bool,
                            active: bool = true) -> i64, i64 {
    if !active { return 0, 0; }
    names.error = next_resource_name(source, "e", names.error);
    if !awaited { return names.error, 0; }
    names.result = next_resource_name(source, "result", names.result);
    return names.error, names.result;
}

fn resource_registration_start(output: u8[>..]&, environment: i64) {
    output.append("__addDisposableResource(");
    append_resource_name(output, "env", environment);
    output.append(", ");
}

fn resource_registration_end(output: u8[>..]&, resource: ResourceKind) {
    output.append(if resource == ResourceKind.Async { ", true)" } else { ", false)" });
}

fn resource_block_kind(statements: const Statement[:], first: i64) -> ResourceKind {
    var resource = ResourceKind.None;
    var next = first;
    while next >= 0 {
        let statement .= statements[next];
        if statement.resource == ResourceKind.Async { return ResourceKind.Async; }
        if statement.resource == ResourceKind.Sync { resource = ResourceKind.Sync; }
        next = statement.next;
    }
    return resource;
}

fn resource_prologue(body: BodySyntax, first: i64) -> i64 {
    var next = first;
    while next >= 0 {
        let statement .= body.statements[next];
        if statement.kind != StatementKind.Expression { break; }
        let expression .= body.expressions[statement.expression];
        if expression.kind != ExpressionKind.Leaf || expression.token.kind != TokenKind.String { break; }
        next = statement.next;
    }
    return next;
}

fn top_level_resources(declarations: const Declaration[:], active: bool) -> i64, ResourceKind {
    if !active { return -1, ResourceKind.None; }
    var first = -1;
    var resource = ResourceKind.None;
    for &declaration, index in declarations {
        if declaration.namespace_owner >= 0 || declaration.ambient || declaration.resource == ResourceKind.None { continue; }
        if first < 0 { first = index; }
        if declaration.resource == ResourceKind.Async { return first, ResourceKind.Async; }
        resource = ResourceKind.Sync;
    }
    return first, resource;
}

fn hoist_resource_binding(name: const u8[:], exported: bool, variables: u8[>..]&, exports: u8[>..]&) {
    if exported { append_hoisted_name(exports, name); }
    else { append_hoisted_name(variables, name); }
}

fn append_hoisted_name(names: u8[>..]&, name: const u8[:]) {
    var start = 0;
    for byte, index in names {
        if byte != ',' { continue; }
        if names[start..index] == name { return; }
        start = index + 2;
    }
    if names[start..] == name { return; }
    if names.len > 0 { names.append(", "); }
    names.append(name);
}

fn resource_default_name(source: const u8[:], output: u8[>..]&) {
    if source_uses_identifier(source, "_default") {
        append_resource_name(output, "_default", next_resource_name(source, "_default", 0));
    } else {
        output.append("_default");
    }
}

fn emit_resource_variable(source: const u8[:], body: BodySyntax, declaration: const Declaration&,
                          environment: i64, output: u8[>..]&) {
    if declaration.initializer < 0 && declaration.resource == ResourceKind.None { return; }
    output.append("    ");
    if declaration.binding_pattern >= 0 {
        output.push('(');
        emit_expression(source, body, declaration.binding_pattern, 1, output);
    } else {
        append_token(source, declaration.name, output);
    }
    output.append(" = ");
    if declaration.resource != ResourceKind.None { resource_registration_start(output, environment); }
    if declaration.initializer >= 0 { emit_expression(source, body, declaration.initializer, 1, output); }
    else { output.append("void 0"); }
    if declaration.resource != ResourceKind.None { resource_registration_end(output, declaration.resource); }
    if declaration.binding_pattern >= 0 { output.push(')'); }
    output.append(";\n");
}

fn emit_disposable_helpers(output: u8[>..]&) {
    output.append("var __addDisposableResource = (this && this.__addDisposableResource) || function (env, value, async) {\n");
    output.append("    if (value !== null && value !== void 0) {\n");
    output.append("        if (typeof value !== \"object\" && typeof value !== \"function\") throw new TypeError(\"Object expected.\");\n");
    output.append("        var dispose, inner;\n");
    output.append("        if (async) {\n");
    output.append("            if (!Symbol.asyncDispose) throw new TypeError(\"Symbol.asyncDispose is not defined.\");\n");
    output.append("            dispose = value[Symbol.asyncDispose];\n");
    output.append("        }\n");
    output.append("        if (dispose === void 0) {\n");
    output.append("            if (!Symbol.dispose) throw new TypeError(\"Symbol.dispose is not defined.\");\n");
    output.append("            dispose = value[Symbol.dispose];\n");
    output.append("            if (async) inner = dispose;\n");
    output.append("        }\n");
    output.append("        if (typeof dispose !== \"function\") throw new TypeError(\"Object not disposable.\");\n");
    output.append("        if (inner) dispose = function() { try { inner.call(this); } catch (e) { return Promise.reject(e); } };\n");
    output.append("        env.stack.push({ value: value, dispose: dispose, async: async });\n");
    output.append("    }\n");
    output.append("    else if (async) {\n");
    output.append("        env.stack.push({ async: true });\n");
    output.append("    }\n");
    output.append("    return value;\n");
    output.append("};\n");
    output.append("var __disposeResources = (this && this.__disposeResources) || (function (SuppressedError) {\n");
    output.append("    return function (env) {\n");
    output.append("        function fail(e) {\n");
    output.append("            env.error = env.hasError ? new SuppressedError(e, env.error, \"An error was suppressed during disposal.\") : e;\n");
    output.append("            env.hasError = true;\n");
    output.append("        }\n");
    output.append("        var r, s = 0;\n");
    output.append("        function next() {\n");
    output.append("            while (r = env.stack.pop()) {\n");
    output.append("                try {\n");
    output.append("                    if (!r.async && s === 1) return s = 0, env.stack.push(r), Promise.resolve().then(next);\n");
    output.append("                    if (r.dispose) {\n");
    output.append("                        var result = r.dispose.call(r.value);\n");
    output.append("                        if (r.async) return s |= 2, Promise.resolve(result).then(next, function(e) { fail(e); return next(); });\n");
    output.append("                    }\n");
    output.append("                    else s |= 1;\n");
    output.append("                }\n");
    output.append("                catch (e) {\n");
    output.append("                    fail(e);\n");
    output.append("                }\n");
    output.append("            }\n");
    output.append("            if (s === 1) return env.hasError ? Promise.reject(env.error) : Promise.resolve();\n");
    output.append("            if (env.hasError) throw env.error;\n");
    output.append("        }\n");
    output.append("        return next();\n");
    output.append("    };\n");
    output.append("})(typeof SuppressedError === \"function\" ? SuppressedError : function (error, suppressed, message) {\n");
    output.append("    var e = new Error(message);\n");
    output.append("    return e.name = \"SuppressedError\", e.error = error, e.suppressed = suppressed, e;\n");
    output.append("});\n");
}

fn insert_disposable_helpers(output: u8[>..]&, offset: i64) {
    var helpers: u8[>..] = [];
    emit_disposable_helpers(helpers);
    var next = output.len;
    output.resize(next + helpers.len, 0);
    while next > offset {
        next -= 1;
        output[next + helpers.len] = output[next];
    }
    for byte, index in helpers { output[offset + index] = byte; }
}
