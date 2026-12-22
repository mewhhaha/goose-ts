enum RequestParameter { None, Input, Init }

struct QueryCallbackResult {
    types: u8 = TYPE_UNKNOWN,
    response: bool = false,
    required: i64 = 0,
    local_symbol: i64 = -1,
    signature: const u8[:] = "",
    parameters: Span = Span { start: 0, end: 0 },
}

// Console methods with a variadic data parameter optionally take a typed first argument.
fn console_rest_callback(checker: Checker&, name: const u8[:]) -> Span {
    let start = checker.imported_context_types.len;
    if name == "assert" || name == "timeLog" {
        let first = if name == "assert" { TYPE_BOOLEAN } else { TYPE_STRING };
        checker.imported_context_types.push(CallbackParameter {
            types: if checker.strict_null_checks { first | TYPE_UNDEFINED } else { first }
        });
    } else if !contains_sorted_name("debug dirxml error group groupCollapsed info log trace warn", name) {
        return Span { start: -1, end: -1 };
    }
    checker.imported_context_types.push(CallbackParameter { rest: true, array: true });
    return Span { start: start, end: checker.imported_context_types.len };
}

// A typeof constituent refers to the variable's declared signature, even
// after its value has been narrowed. Keep both return types for the write.
recursive fn check_queried_signature_union(checker: Checker&, source: const u8[:], path: const u8[:],
                                          owner: i64, statement: const Statement&, context: Span) -> bool {
    let nodes = checker.type_members;
    let second = nodes[context.start].end;
    if second >= context.end || nodes[second].end != context.end || owner < 0 ||
       checker.declarations[owner].namespace_owner >= 0 ||
       (nodes[context.start].kind != TypeSyntaxKind.Query && nodes[second].kind != TypeSyntaxKind.Query) { return false; }
    let expressions = checker.expressions;
    let index = ungroup(expressions, statement.expression);
    let arrow .= expressions[index];
    if arrow.async_function || arrow.generator || arrow.generic_start != arrow.generic_end ||
       arrow.type_start != arrow.type_end || arrow.right < 0 || spells(source, arrow.token, "function") { return false; }
    var next = arrow.right;
    var count = 0;
    while next >= 0 {
        let param .= expressions[next];
        if param.rest || param.optional || param.left != param.alternate || param.default_value >= 0 ||
           param.token.kind != TokenKind.Identifier { return false; }
        count += 1;
        next = param.right;
    }
    var targets: DeclaredType[2] = default<DeclaredType[2]>();
    for i in 0..2 {
        let at = if i == 0 { context.start } else { second };
        let node .= nodes[at];
        if node.keyof || node.intersection || node.base_end != node.end { return false; }
        var binding = owner;
        var span = Span { start: at, end: node.end };
        if node.kind == TypeSyntaxKind.Query {
            if node.arguments != 0 || at + 1 != node.end { return false; }
            let name = source[node.token.start..node.token.end];
            if contains(checker.imports, name) || visible_local(checker, name) >= 0 ||
               find_parameter(checker, source, checker.declarations[owner], name) >= 0 ||
               arrow_parameter(checker, source, expressions, owner, name) >= 0 { return false; }
            let symbol = get(checker.symbols, name);
            if symbol == null { return false; }
            binding = symbol;
            let value .= checker.declarations[binding];
            if value.namespace_owner >= 0 || value.type_start >= value.type_end ||
               !(spells(source, value.keyword, "var") || spells(source, value.keyword, "let") ||
                 spells(source, value.keyword, "const")) { return false; }
            span = Span { start: value.type_start, end: value.type_end };
        }
        span = contextual_type_span(checker, source, span.start, span.end);
        if span.start >= span.end { return false; }
        let head .= nodes[span.start];
        if head.kind != TypeSyntaxKind.Function || head.keyof || head.end != span.end ||
           head.base_end != span.end { return false; }
        let target = DeclaredType { file: checker.file_id, syntax: span, owner: checker.declaration_base + binding };
        let view, signature = declared_callable_type(checker, target);
        if view.file != checker.file_id || signature.generic_count != 0 { return false; }
        let result = contextual_parameter_primitive(checker, declared_type_slice(view, signature.returns.start, signature.returns.end));
        if result != TYPE_NUMBER && result != TYPE_STRING && result != TYPE_BOOLEAN && result != TYPE_VOID { return false; }
        let _, maximum = factory_call_arity(nodes, source, signature.parameters);
        if count > maximum { return false; }
        targets[i] = target;
    }
    if targets[0].syntax.start == targets[1].syntax.start ||
       !matching_declared_callbacks(checker, targets[0], targets[1]) { return false; }
    let callback = contextual_declared_callback(checker, targets[0]);
    if callback.start < 0 { return false; }
    let types = ContextualTypeArguments { assignment_target: statement.child, assignment_value: statement.expression,
                                          declared_callback: true };
    check_expression(checker, source, path, checker.declarations, expressions, owner, statement.expression, true,
                     context, EMPTY_ARRAY_CALLBACK_CONTEXT, callback, Span { start: 0, end: 0 }, types);
    check_union_callback_result(checker, source, path, index, expression_start(expressions, statement.child), callback, targets[..]);
    return true;
}

fn query_callback_context(checker: Checker&, source: const u8[:], owner: i64, annotation: Span,
                          arrow: const Expression&, result: QueryCallbackResult&) -> Span {
    let absent = Span { start: -1, end: -1 };
    let span = contextual_type_span(checker, source, annotation.start, annotation.end);
    if span.start >= span.end { return absent; }
    let query .= checker.type_members[span.start];
    if query.kind != TypeSyntaxKind.Query || query.keyof || query.end != span.end ||
       query.base_end != span.end || query.arguments != 0 { return absent; }
    let global = spells(source, query.token, "globalThis") && span.start + 2 == span.end;
    let qualified = !global && span.start + 1 < span.end;
    let token = if global { checker.type_members[span.start + 1].token } else { query.token };
    let name = source[token.start..token.end];
    let start = checker.imported_context_types.len;
    if !global {
        if contains(checker.imports, name) || find_parameter(checker, source, checker.declarations[owner], name) >= 0 ||
           arrow_parameter(checker, source, checker.expressions, owner, name) >= 0 { return absent; }
        let symbol = if qualified {
            local_qualified_member(checker, source, checker.type_members, query.token, span.start + 1, span.end, false)
        } else { flow_value_binding(checker, source, checker.declarations[owner], name) };
        if qualified && symbol < 0 {
            if name == "console" && span.start + 2 == span.end && standard_value(checker.libraries, name) &&
               !global_binding(checker, name).has_value && visible_local(checker, name) < 0 &&
               flow_value_binding(checker, source, checker.declarations[owner], name) < 0 {
                let method = checker.type_members[span.start + 1].token;
                return console_rest_callback(checker, source[method.start..method.end]);
            }
            return absent;
        }
        if symbol >= 0 {
            let declaration .= checker.declarations[symbol];
            if declaration.function_declaration {
                if declaration.generic_count > 0 || checker.values[symbol].first_overload >= 0 { return absent; }
                // Qualified lookup can return the first signature, including in a merged namespace.
                if qualified && declaration.namespace_owner >= 0 && declaration.body < 0 {
                    let member = source[declaration.name.start..declaration.name.end];
                    for &other, i in checker.declarations {
                        if i != symbol && other.function_declaration && !other.class_member &&
                           exported_namespace_child(checker.declarations, other) && spells(source, other.name, member) &&
                           same_namespace_scope(source, checker.declarations, declaration.namespace_owner, other.namespace_owner) {
                            return absent;
                        }
                    }
                }
                let first = runtime_parameters(source, checker.parameters, declaration);
                result.types = ambient_primitive_type(source, checker.type_members, declaration.type_start, declaration.type_end);
                for param in checker.parameters[first..declaration.parameter_end] {
                    var parameter = CallbackParameter { rest: param.rest };
                    set_callback_annotation(checker, source, Span { start: param.type_start, end: param.type_end },
                                            parameter, param.optional || param.default_value >= 0);
                    checker.imported_context_types.push(parameter);
                }
            } else {
                var index = contextual_signature(checker, source, declaration.type_start, declaration.type_end);
                if index < 0 { return absent; }
                let signature = callable_annotation(checker, source, declaration.type_start, declaration.type_end);
                if signature.returns.start < signature.returns.end {
                    result.types = ambient_primitive_type(source, checker.type_members, signature.returns.start, signature.returns.end);
                }
                while index < declaration.type_end && checker.type_members[index].kind == TypeSyntaxKind.SignatureParameter {
                    let param .= checker.type_members[index];
                    var parameter = CallbackParameter { rest: param.rest };
                    set_callback_annotation(checker, source, Span { start: index + 1, end: param.end }, parameter, param.optional);
                    checker.imported_context_types.push(parameter);
                    index = param.end;
                }
            }
            result.local_symbol = symbol;
            return query_callback_parameters(checker, arrow, result, start);
        }
    }
    if name == "fetch" && (standard_web_declaration(checker, name, "/@types/node/web-globals/fetch.d.ts", true) ||
                            ((checker.libraries & LIB_WORKER) != 0 && !global_binding(checker, name).has_value)) {
        checker.has_request_context = true;
        result.response = true;
        result.signature = if checker.strict_null_checks {
            "(input: URL | RequestInfo, init?: RequestInit | undefined) => Promise<Response>"
        } else { "(input: URL | RequestInfo, init?: RequestInit) => Promise<Response>" };
        checker.imported_context_types.push(CallbackParameter { request: RequestParameter.Input });
        checker.imported_context_types.push(CallbackParameter { request: RequestParameter.Init });
    } else {
        if !standard_value(checker.libraries, name) || global_binding(checker, name).has_value { return absent; }
        if name == "parseInt" || name == "parseFloat" {
            result.types = TYPE_NUMBER;
            result.signature = if name == "parseFloat" { "(string: string) => number" }
                               else if checker.strict_null_checks { "(string: string, radix?: number | undefined) => number" }
                               else { "(string: string, radix?: number) => number" };
            checker.imported_context_types.push(CallbackParameter { types: TYPE_STRING });
            if name == "parseInt" { checker.imported_context_types.push(CallbackParameter { types: TYPE_NUMBER | TYPE_UNDEFINED }); }
        } else if name == "isNaN" || name == "isFinite" {
            result.types = TYPE_BOOLEAN;
            result.signature = "(number: number) => boolean";
            checker.imported_context_types.push(CallbackParameter { types: TYPE_NUMBER });
        } else if name == "setTimeout" || name == "setInterval" {
            checker.imported_context_types.push(CallbackParameter {});
            checker.imported_context_types.push(CallbackParameter { types: TYPE_NUMBER | TYPE_UNDEFINED });
            checker.imported_context_types.push(CallbackParameter { rest: true, array: true });
        } else {
            let types, returns = primitive_conversion_signature(name);
            if types == TYPE_UNKNOWN { return absent; }
            result.types = returns;
            checker.imported_context_types.push(CallbackParameter { types: types });
        }
    }
    return query_callback_parameters(checker, arrow, result, start);
}

fn query_callback_parameters(checker: Checker&, arrow: const Expression&, result: QueryCallbackResult&, start: i64) -> Span {
    let end = checker.imported_context_types.len;
    result.parameters = Span { start: start, end: end };
    if start == end || !checker.imported_context_types[end - 1].rest {
        var next = arrow.right;
        var required = 0;
        while next >= 0 {
            let parameter .= checker.expressions[next];
            if !parameter.rest && !parameter.optional && parameter.default_value < 0 { required += 1; }
            next = parameter.right;
        }
        if required > end - start { result.required = required; return Span { start: -1, end: -1 }; }
    }
    return result.parameters;
}

fn request_parameter(checker: Checker&, source: const u8[:], owner: i64, root: i64) -> RequestParameter, bool {
    let expressions = checker.expressions;
    let leaf .= expressions[root];
    if leaf.kind != ExpressionKind.Leaf || leaf.token.kind != TokenKind.Identifier { return RequestParameter.None, false; }
    let parameter = arrow_parameter(checker, source, expressions, owner, source[leaf.token.start..leaf.token.end]);
    if parameter < 0 { return RequestParameter.None, false; }
    let param .= expressions[parameter];
    if param.kind != ExpressionKind.ArrowParameter || param.binding >= 0 || param.left != param.alternate {
        return RequestParameter.None, false;
    }
    let request = imported_callback_parameter(checker, expressions, parameter).request;
    if request == RequestParameter.None { return request, false; }
    let slot = arrow_flow_slot(checker, expressions, parameter);
    let value = if slot < 0 { -1 } else { flow_at(checker, slot, root).value };
    if request == RequestParameter.Input {
        // A type guard may have selected a particular member of the input union.
        if value >= 0 && checker.flow_values[value].kind == FlowValueKind.Narrow { return RequestParameter.None, false; }
        return request, false;
    }
    let optional = checker.strict_null_checks && param.default_value < 0 &&
                   narrow_nullish_type(checker, source, owner, value, TYPE_UNDEFINED) != 0;
    return request, optional;
}

fn check_request_assignment(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                            value: i64, offset: i64, target: Token, primitive: u8) -> bool {
    let request, optional = request_parameter(checker, source, owner, ungroup(checker.expressions, value));
    if request == RequestParameter.None { return false; }
    let input = request == RequestParameter.Input;
    let expected = source[target.start..target.end];
    if (primitive & (TYPE_STRING | TYPE_BOOLEAN | TYPE_NUMBER | TYPE_BIGINT)) == 0 &&
       !(input && (expected == "URL" || expected == "Request")) && !(optional && expected == "RequestInit") { return false; }
    let supplied = if input { "URL | RequestInfo" } else if optional { "RequestInit | undefined" } else { "RequestInit" };
    report_assignment_difference(checker, source, path, offset, supplied, expected, false);
    if input || optional {
        let detail = if optional { "undefined" } else if primitive == TYPE_STRING { "Request" } else { "string" };
        checker.diagnostics.text.append("  Type '");
        checker.diagnostics.text.append(detail);
        checker.diagnostics.text.append("' is not assignable to type '");
        checker.diagnostics.text.append(expected);
        checker.diagnostics.text.append("'.\n");
    }
    return true;
}

let REQUEST_INIT_MEMBERS = "body cache credentials headers integrity keepalive method mode priority redirect referrer referrerPolicy signal window";

fn request_property(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                    access: const Expression&, report: bool) -> u8 {
    let root = ungroup(checker.expressions, access.left);
    let request, optional = request_parameter(checker, source, owner, root);
    if request == RequestParameter.None { return TYPE_UNKNOWN; }
    let token = access.token;
    let key = source[token.start..token.end];
    if report && optional && !access.optional {
        let name = checker.expressions[root].token;
        seek_diagnostic(checker, source, name.start);
        report_nullish_operand(checker.diagnostics, path, checker.position, source[name.start..name.end], TYPE_UNDEFINED);
        checker.failed = true;
    }
    if object_prototype_property(key) { return TYPE_UNKNOWN; }
    if request == RequestParameter.Init && contains_sorted_name(REQUEST_INIT_MEMBERS, key) {
        let missing: u8 = if checker.strict_null_checks { TYPE_UNDEFINED } else { 0 };
        if key == "method" || key == "referrer" || key == "integrity" { return TYPE_STRING | missing; }
        if key == "keepalive" { return TYPE_BOOLEAN | missing; }
        return TYPE_UNKNOWN;
    }
    if report {
        seek_diagnostic(checker, source, token.start);
        if request == RequestParameter.Input {
            report_missing_property(checker.diagnostics, path, checker.position, key, "URL | RequestInfo");
            checker.diagnostics.text.append("  Property '");
            checker.diagnostics.text.append(key);
            checker.diagnostics.text.append("' does not exist on type '");
            checker.diagnostics.text.append(if contains_sorted_name(STRING_MEMBERS, key) { "Request" } else { "string" });
            checker.diagnostics.text.append("'.\n");
        } else {
            report_missing_property(checker.diagnostics, path, checker.position, key, "RequestInit",
                                    primitive_suggestion(key, REQUEST_INIT_MEMBERS));
        }
        checker.failed = true;
    }
    return TYPE_UNKNOWN;
}

fn append_query_arrow(checker: Checker&, source: const u8[:], arrow: const Expression&,
                      result: QueryCallbackResult, returns: const u8[:], display: Diagnostics&) -> bool {
    var next = arrow.right;
    var slot = result.parameters.start;
    display.text.push('(');
    while next >= 0 {
        let parameter .= checker.expressions[next];
        if parameter.binding >= 0 || parameter.rest || parameter.left != parameter.alternate ||
           parameter.default_value >= 0 || parameter.optional { return false; }
        if next != arrow.right { display.text.append(", "); }
        append_token(source, parameter.token, display.text);
        display.text.append(": ");
        if result.required > 0 { display.text.append("any"); }
        else {
            if slot >= result.parameters.end { return false; }
            let context .= checker.imported_context_types[slot];
            if context.request == RequestParameter.Input { display.text.append("URL | RequestInfo"); }
            else if context.request == RequestParameter.Init {
                display.text.append(if checker.strict_null_checks { "RequestInit | undefined" } else { "RequestInit" });
            } else { append_type(display, context.types); }
        }
        next = parameter.right;
        slot += 1;
    }
    display.text.append(") => ");
    display.text.append(returns);
    return true;
}

fn check_query_callback_result(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                               index: i64, inferred: u8, result: QueryCallbackResult) {
    if (result.types == TYPE_VOID && result.required == 0) || inferred == TYPE_NEVER { return; }
    let expressions = checker.expressions;
    let arrow .= expressions[index];
    let concise = arrow.body < 0;
    var actual = inferred;
    var promise = arrow.async_function;
    var response = false;
    if concise && actual == TYPE_UNKNOWN {
        var value = ungroup(expressions, arrow.left);
        let expression .= expressions[value];
        if expression.kind == ExpressionKind.Call && !expression.construct {
            let known, resolved = promise_callback_receiver(checker, source, checker.declarations, expressions, owner, value);
            if known {
                promise = true;
                actual = resolved;
                if expression.right >= 0 && spells(source, expressions[expression.left].token, "resolve") {
                    value = ungroup(expressions, expressions[expression.right].left);
                }
            }
        }
        let call .= expressions[value];
        response = call.kind == ExpressionKind.Call && call.construct &&
                   standard_static_receiver(checker, source, checker.declarations, expressions, owner, call.left, "Response");
    }
    if actual == TYPE_NEVER || (actual == TYPE_UNKNOWN && !response) ||
       (!checker.strict_null_checks && actual != TYPE_UNKNOWN && (actual & ~TYPE_NULLISH) == 0) { return; }
    let mismatch = if result.response { !promise || !response }
                   else { promise || response || !assignable(actual, result.types, checker.strict_null_checks) };
    if !mismatch && result.required == 0 { return; }
    var returns = Diagnostics {};
    if promise { returns.text.append("Promise<"); }
    if response { returns.text.append("Response"); } else { append_type(returns, actual); }
    if promise { returns.text.push('>'); }
    let expected = if result.response { "Promise<Response>" } else { primitive_name(result.types) };
    if concise && mismatch && result.required == 0 {
        let offset = expression_start(expressions, arrow.left);
        if response && result.response {
            seek_diagnostic(checker, source, offset);
            append_diagnostic_position(checker.diagnostics, path, checker.position);
            checker.diagnostics.text.append("TS2739: Type 'Response' is missing the following properties from type 'Promise<Response>': then, catch, ");
            checker.diagnostics.text.append(if checker.typescript { "finally, [Symbol.toStringTag]\n" } else { "[Symbol.toStringTag], finally\n" });
            checker.failed = true;
            return;
        }
        report_assignment_difference(checker, source, path, offset, returns.text, expected, false);
        if promise && result.response {
            checker.diagnostics.text.append("  Type '");
            append_type(checker.diagnostics, actual);
            checker.diagnostics.text.append("' is not assignable to type 'Response'.\n");
        }
        return;
    }
    let declaration .= checker.declarations[owner];
    if declaration.initializer < 0 || ungroup(expressions, declaration.initializer) != index { return; }
    var display = Diagnostics {};
    if !append_query_arrow(checker, source, arrow, result, returns.text, display) { return; }
    var wanted = Diagnostics {};
    if result.local_symbol >= 0 {
        let target .= checker.declarations[result.local_symbol];
        if target.function_declaration {
            if !append_local_function_signature(checker, source, target, false, wanted) { return; }
        } else {
            let callable = callable_annotation(checker, source, target.type_start, target.type_end);
            if callable.returns.start >= callable.returns.end { return; }
            let _, maximum = append_simple_signature(checker, source, callable, wanted, false, true);
            if maximum < 0 { return; }
        }
    } else if result.signature.len > 0 { wanted.text.append(result.signature); }
    else { return; }
    report_assignment_difference(checker, source, path, declaration.name.start, display.text, wanted.text, false);
    if result.required > 0 {
        checker.diagnostics.text.append("  Target signature provides too few arguments. Expected ");
        format(checker.diagnostics.text, result.required);
        checker.diagnostics.text.append(" or more, but got ");
        format(checker.diagnostics.text, result.parameters.end - result.parameters.start);
        checker.diagnostics.text.append(".\n");
    } else {
        checker.diagnostics.text.append("  Type '");
        checker.diagnostics.text.append(returns.text);
        checker.diagnostics.text.append("' is not assignable to type '");
        checker.diagnostics.text.append(expected);
        checker.diagnostics.text.append("'.\n");
    }
}
