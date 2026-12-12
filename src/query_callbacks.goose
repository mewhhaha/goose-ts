enum RequestParameter { None, Input, Init }

struct QueryCallbackResult {
    types: u8 = TYPE_UNKNOWN,
    response: bool = false,
    required: i64 = 0,
    signature: const u8[:] = "",
    parameters: Span = Span { start: 0, end: 0 },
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
    if !global && span.start + 1 != span.end { return absent; }
    let token = if global { checker.type_members[span.start + 1].token } else { query.token };
    let name = source[token.start..token.end];
    let start = checker.imported_context_types.len;
    if !global {
        if contains(checker.imports, name) || find_parameter(checker, source, checker.declarations[owner], name) >= 0 ||
           arrow_parameter(checker, source, checker.expressions, owner, name) >= 0 { return absent; }
        let symbol = flow_value_binding(checker, source, checker.declarations[owner], name);
        if symbol >= 0 {
            let declaration .= checker.declarations[symbol];
            if declaration.function_declaration {
                if declaration.generic_count > 0 || checker.values[symbol].first_overload >= 0 { return absent; }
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
            return Span { start: start, end: checker.imported_context_types.len };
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
    let end = checker.imported_context_types.len;
    result.parameters = Span { start: start, end: end };
    if !checker.imported_context_types[end - 1].rest {
        var next = arrow.right;
        var required = 0;
        while next >= 0 {
            let parameter .= checker.expressions[next];
            if !parameter.rest && !parameter.optional && parameter.default_value < 0 { required += 1; }
            next = parameter.right;
        }
        if required > end - start { result.required = required; return absent; }
    }
    return Span { start: start, end: end };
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
    if result.types == TYPE_VOID || inferred == TYPE_NEVER { return; }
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
    if concise && mismatch {
        let offset = expression_start(expressions, arrow.left);
        if response && result.response {
            seek_diagnostic(checker, source, offset);
            append_diagnostic_position(checker.diagnostics, path, checker.position);
            checker.diagnostics.text.append("TS2739: Type 'Response' is missing the following properties from type 'Promise<Response>': then, catch, [Symbol.toStringTag], finally\n");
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
    if result.signature.len == 0 || declaration.initializer < 0 || ungroup(expressions, declaration.initializer) != index { return; }
    var display = Diagnostics {};
    if !append_query_arrow(checker, source, arrow, result, returns.text, display) { return; }
    report_assignment_difference(checker, source, path, declaration.name.start, display.text, result.signature, false);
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
