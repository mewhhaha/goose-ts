// Defaults run from left to right, before the function body. A nested
// function normally captures the binding without reading it yet.
struct ParameterDefault {
    owner: i64 = -1,
    arrow: i64 = -1,
    parameter: i64 = -1,
    value: i64 = -1,
    name: Span = Span { start: 0, end: 0 },
    infer: bool = false,
    checked_optionality: bool = false,
}

// Only supply a callback context when its inputs can be resolved here.
// Named and generic inputs may need substitutions from an enclosing call.
fn default_callback_context(checker: Checker&, source: const u8[:], value: i64, target: Span) -> Span {
    let empty = Span { start: 0, end: 0 };
    if target.start >= target.end || checker.expressions[ungroup(checker.expressions, value)].kind != ExpressionKind.Arrow ||
       checker.type_members[target.start].kind != TypeSyntaxKind.Function { return empty; }
    let parameters = callable_annotation(checker, source, target.start, target.end).parameters;
    var at = parameters.start;
    if at >= parameters.end { return empty; }
    while at < parameters.end {
        let item .= checker.type_members[at];
        if item.rest || at + 1 >= item.end || !primitive_constraint(source, checker.type_members, at + 1, item.end) {
            return empty;
        }
        at = item.end;
    }
    return target;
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

// Some downlevel transforms move the entire parameter list's initializers
// into the body. Only then can a body variable hide an outer binding.
fn lowered_parameter_expression(checker: Checker&, source: const u8[:], index: i64, pattern: bool) -> bool {
    if index < 0 { return false; }
    let expressions = checker.expressions;
    var pending: i64[>..<] = [];
    pending.push(index);
    while pending.len > 0 {
        let value .= expressions[pending.pop()];
        if value.kind == ExpressionKind.Arrow || value.kind == ExpressionKind.ObjectMethod { continue; }
        if value.kind == ExpressionKind.Class {
            if !checker.native_class_fields {
                for &member in local_class_members(checker, value.alternate) {
                    if member.static_member && (member.initializer >= 0 || member.static_block) { return true; }
                }
            }
            continue;
        }
        if checker.target_year < 2020 && (value.optional ||
           (value.kind == ExpressionKind.Binary && spells(source, value.token, "??"))) { return true; }
        if pattern && checker.target_year < 2018 && value.kind == ExpressionKind.ObjectMember &&
           spells(source, value.token, "...") { return true; }
        if value.left >= 0 { pending.push(value.left); }
        if value.right >= 0 { pending.push(value.right); }
        if value.alternate >= 0 && (value.kind == ExpressionKind.Conditional || value.kind == ExpressionKind.ObjectMember) {
            pending.push(value.alternate);
        }
    }
    return false;
}

fn lowered_body_variable(checker: Checker&, source: const u8[:], active: ParameterDefault, name: const u8[:]) -> i64 {
    if checker.target_year >= 2020 && checker.native_class_fields { return -1; }
    let declaration .= checker.declarations[active.owner];
    let body = if active.arrow >= 0 { checker.expressions[active.arrow].body } else { declaration.body };
    if body < 0 { return -1; }
    var found = -1;
    for i in declaration.local_start..declaration.local_end {
        let local .= checker.locals[i];
        if checker.local_states[i].scope == body && !local.class_binding && !local.parameter_binding &&
           local.enum_binding < 0 && spells(source, local.name, name) {
            found = i;
            break;
        }
    }
    if found < 0 { return -1; }
    var lowered = false;
    if active.arrow >= 0 {
        var index = checker.expressions[active.arrow].right;
        while index >= 0 {
            let parameter .= checker.expressions[index];
            if spells(source, parameter.token, name) || (parameter.binding >= 0 &&
               binding_contains(source, checker.expressions, parameter.binding, name)) { return -1; }
            lowered = lowered || lowered_parameter_expression(checker, source, parameter.binding, true) ||
                      lowered_parameter_expression(checker, source, parameter.default_value, false);
            index = parameter.right;
        }
    } else {
        if find_parameter(checker, source, declaration, name) >= 0 ||
           parameter_binding_contains(checker, source, declaration, name) { return -1; }
        for &parameter in checker.parameters[declaration.parameter_start..declaration.parameter_end] {
            lowered = lowered || lowered_parameter_expression(checker, source, parameter.binding, true) ||
                      lowered_parameter_expression(checker, source, parameter.default_value, false);
        }
    }
    return if lowered { found } else { -1 };
}

fn check_default_reference(checker: Checker&, source: const u8[:], path: const u8[:], token: Token, name: const u8[:]) -> i64 {
    let active = checker.parameter_default;
    if !runs_in_current_flow(checker, active.arrow) { return -1; }
    let expressions = checker.expressions;
    var depth = checker.arrow_scopes.len;
    while depth > 0 {
        depth -= 1;
        let frame .= checker.arrow_scopes[depth];
        if frame.expression == active.arrow { break; }
        if frame.async_function || expressions[frame.expression].generator { return -1; }
        var next = frame.first_parameter;
        while next >= 0 {
            let parameter .= expressions[next];
            if spells(source, parameter.token, name) ||
               (parameter.binding >= 0 && binding_contains(source, expressions, parameter.binding, name)) { return -1; }
            next = parameter.right;
        }
    }
    let binding = if active.arrow >= 0 { expressions[active.parameter].binding } else { checker.parameters[active.parameter].binding };
    let leaf = if binding >= 0 { binding_leaf_index(source, expressions, binding, name) } else { -1 };
    let same = source[active.name.start..active.name.end] == name;
    let body = !same && !(leaf >= 0 && expressions[leaf].token.start > active.name.start) &&
               !later_parameter(checker, source, active, name);
    let local = if body { lowered_body_variable(checker, source, active, name) } else { -1 };
    if body && local < 0 { return -1; }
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
    // Removing undefined from a defaulted parameter depends on the type
    // of its initializer. A self-read can therefore re-enter an explicit
    // annotation. Report the cycle once and each invalid read separately.
    if same && binding < 0 && checker.strict_null_checks && !active.checked_optionality {
        checker.parameter_default.checked_optionality = true;
        let value .= expressions[ungroup(expressions, active.value)];
        if value.kind != ExpressionKind.TypeAssertion &&
           !(value.kind == ExpressionKind.Unary && spells(source, value.token, "void")) {
            let arrow = active.arrow >= 0;
            let slot = active.parameter;
            let start = if arrow { expressions[slot].left } else { checker.parameters[slot].type_start };
            let last = if arrow { expressions[slot].alternate } else { checker.parameters[slot].type_end };
            let optional = if arrow { expressions[slot].optional } else { checker.parameters[slot].optional };
            if start < last && ((annotation_nullish_type(checker, source, start, last) & TYPE_UNDEFINED) != 0 ||
               (optional && !annotation_absorbs_nullish(checker, source, Span { start: start, end: last }))) {
                let declaration = if arrow { expressions[slot].token } else { checker.parameters[slot].name };
                circular_annotation(checker, source, path, declaration);
            }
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
    if local >= 0 && !checker.locals[local].function_scoped && !checker.locals[local].function_binding {
        report_early_reference(checker.diagnostics, path, checker.position, name, true, false);
    }
    return local;
}

// A union that already includes undefined retains its alias at a call.
// Follow simple renames to the declaration that introduced the union.
fn default_parameter_alias(checker: Checker&, source: const u8[:], slot: i64) -> const u8[:] {
    if !checker.strict_null_checks || (checker.parameter_types[slot] & TYPE_UNDEFINED) == 0 { return ""; }
    let parameter .= checker.parameters[slot];
    var start = parameter.type_start;
    var end = parameter.type_end;
    var remaining = checker.declarations.len;
    while start + 1 == end && remaining > 0 {
        let node .= checker.type_members[start];
        if node.kind != TypeSyntaxKind.Name || node.keyof { break; }
        let name = source[node.token.start..node.token.end];
        let alias = get(checker.aliases, name);
        if alias == null { break; }
        let declaration .= checker.declarations[alias];
        if !declaration.alias || declaration.generic_count != 0 { break; }
        start = declaration.type_start;
        end = declaration.type_end;
        if start < end && checker.type_members[start].end < end { return name; }
        remaining -= 1;
    }
    return "";
}

// Keep the declared union for calls and assignments. A defined default
// excludes undefined only from the value reaching the function body.
fn prepare_parameter_defaults(checker: Checker&, source: const u8[:], function: const Declaration&) {
    var index = function.parameter_end;
    while index > function.parameter_start {
        index -= 1;
        let parameter .= checker.parameters[index];
        // A later initializer or binding pattern can write an earlier parameter.
        if parameter.binding >= 0 { break; }
        if parameter.default_value < 0 { continue; }
        let initial = iteration_expression(checker.expressions, parameter.default_value);
        if initial.kind != ExpressionKind.Leaf { break; }
        let fallback = literal_type(source, initial.token);
        let declared = checker.parameter_types[index];
        if (declared & TYPE_UNDEFINED) == 0 || (declared & fallback) == 0 { continue; }
        let value = checker.flow_values.len;
        checker.flow_values.push(FlowValue { kind: FlowValueKind.Narrow, left: -1, mask: TYPE_ALL & ~TYPE_UNDEFINED });
        write_flow(checker, checker.locals.len + index, FlowFact { value: value, assigned: true });
    }
}
