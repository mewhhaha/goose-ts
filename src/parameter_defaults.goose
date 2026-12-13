// Defaults run from left to right, before the function body. A nested
// function normally captures the binding without reading it yet.
struct ParameterDefault {
    owner: i64 = -1,
    arrow: i64 = -1,
    parameter: i64 = -1,
    value: i64 = -1,
    name: Span = Span { start: 0, end: 0 },
    infer: bool = false,
}

fn later_parameter(checker: Checker&, source: const u8[:], active: ParameterDefault, name: const u8[:]) -> bool {
    let expressions = checker.expressions;
    if active.arrow >= 0 {
        var next = expressions[active.parameter].right;
        while next >= 0 {
            let parameter .= expressions[next];
            if parameter.binding >= 0 {
                if binding_contains(source, expressions, parameter.binding, name) { return true; }
            } else if spells(source, parameter.token, name) { return true; }
            next = parameter.right;
        }
    } else {
        for index in active.parameter + 1..checker.declarations[active.owner].parameter_end {
            let parameter .= checker.parameters[index];
            if parameter.binding >= 0 {
                if binding_contains(source, expressions, parameter.binding, name) { return true; }
            } else if spells(source, parameter.name, name) { return true; }
        }
    }
    return false;
}

fn check_default_reference(checker: Checker&, source: const u8[:], path: const u8[:], token: Token, name: const u8[:]) {
    let active = checker.parameter_default;
    if !runs_in_current_flow(checker, active.arrow) { return; }
    let expressions = checker.expressions;
    var depth = checker.arrow_scopes.len;
    while depth > 0 {
        depth -= 1;
        let frame .= checker.arrow_scopes[depth];
        if frame.expression == active.arrow { break; }
        if frame.async_function || expressions[frame.expression].generator { return; }
        var next = frame.first_parameter;
        while next >= 0 {
            let parameter .= expressions[next];
            if spells(source, parameter.token, name) ||
               (parameter.binding >= 0 && binding_contains(source, expressions, parameter.binding, name)) { return; }
            next = parameter.right;
        }
    }
    let binding = if active.arrow >= 0 { expressions[active.parameter].binding } else { checker.parameters[active.parameter].binding };
    let leaf = if binding >= 0 { binding_leaf_index(source, expressions, binding, name) } else { -1 };
    let same = source[active.name.start..active.name.end] == name;
    if !same && !(leaf >= 0 && expressions[leaf].token.start > active.name.start) &&
       !later_parameter(checker, source, active, name) { return; }
    var end = active.name.end;
    if binding >= 0 && active.name.start == expressions[binding].token.start {
        let open = source[active.name.start..end];
        let close = if open == "[" { "]" } else { "}" };
        var nesting = 1;
        while nesting > 0 {
            let next = scan(source, end);
            if next.kind == TokenKind.End { break; }
            if spells(source, next, open) { nesting += 1; }
            if spells(source, next, close) { nesting -= 1; }
            end = next.end;
        }
    }
    let current = source[active.name.start..end];
    if (same || (leaf >= 0 && end != active.name.end)) && active.infer && checker.no_implicit_any {
        let value .= expressions[ungroup(expressions, active.value)];
        if value.kind != ExpressionKind.TypeAssertion &&
           !(value.kind == ExpressionKind.Unary && spells(source, value.token, "void")) {
            seek_diagnostic(checker, source, if same { active.name.start } else { expressions[leaf].token.start });
            report_circular_value(checker.diagnostics, path, checker.position, name, false);
            checker.parameter_default.infer = false;
        }
    }
    seek_diagnostic(checker, source, token.start);
    append_diagnostic_position(checker.diagnostics, path, checker.position);
    checker.diagnostics.text.append(if same { "TS2372: Parameter '" } else { "TS2373: Parameter '" });
    checker.diagnostics.text.append(current);
    if same {
        checker.diagnostics.text.append("' cannot reference itself.\n");
    } else {
        checker.diagnostics.text.append("' cannot reference identifier '");
        checker.diagnostics.text.append(name);
        checker.diagnostics.text.append("' declared after it.\n");
    }
    checker.failed = true;
}
