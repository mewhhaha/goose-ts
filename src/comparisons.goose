// Equality permits nullish tests even when the static types do not overlap.
// For other primitive pairs TS displays the widened types, using literal names
// only when widening would make the two operands appear to be identical.
fn comparison_token(source: const u8[:], token: Token, display: Diagnostics&) -> bool {
    if token.kind == TokenKind.Number {
        let value = read_enum_number(source, token);
        if !value.known { return false; }
        emit_enum_number(value.number, display.text);
        return true;
    }
    if token.kind == TokenKind.BigInt {
        if numeric_radix(source, token.start) != 10 { return false; }
        for byte in source[token.start..token.end] { if byte != '_' { display.text.push(byte); } }
        return true;
    }
    return append_assignment_literal(source, token, display);
}

fn comparison_template(source: const u8[:], expressions: const Expression[:], index: i64, display: Diagnostics&) -> bool {
    display.text.push('"');
    var part = index;
    while part >= 0 {
        let chunk .= expressions[part];
        let end = chunk.token.end - (if chunk.left >= 0 { 2 } else { 1 });
        for byte in source[chunk.token.start + 1..end] {
            if byte == '\\' || byte == '"' || byte < 32 { return false; }
            display.text.push(byte);
        }
        if chunk.left >= 0 {
            let value .= expressions[ungroup(expressions, chunk.left)];
            if value.kind != ExpressionKind.Leaf { return false; }
            if value.token.kind == TokenKind.String {
                for byte in object_member_name(source, value.token) {
                    if byte == '\\' || byte == '"' { return false; }
                    display.text.push(byte);
                }
            } else if (value.token.kind != TokenKind.Number && literal_type(source, value.token) != TYPE_BOOLEAN) ||
                      !comparison_token(source, value.token, display) { return false; }
        }
        part = chunk.right;
    }
    display.text.push('"');
    return true;
}

fn comparison_excluded(checker: Checker&, source: const u8[:], flow: i64, literal: Token) -> bool {
    var current = flow;
    while current >= 0 {
        let value .= checker.flow_values[current];
        if value.kind != FlowValueKind.Narrow { break; }
        if value.excluded_literal >= 0 {
            let other = checker.expressions[value.excluded_literal].token;
            if other.kind == literal.kind && object_member_name(source, other) == object_member_name(source, literal) { return true; }
        }
        current = value.left;
    }
    return false;
}

fn comparison_annotation(checker: Checker&, source: const u8[:], owner: i64, input: i64, other: i64) -> Span {
    let value .= checker.expressions[ungroup(checker.expressions, input)];
    let literal .= checker.expressions[ungroup(checker.expressions, other)];
    if value.kind != ExpressionKind.Leaf || value.token.kind != TokenKind.Identifier ||
       literal.kind != ExpressionKind.Leaf || (literal.token.kind != TokenKind.String && literal.token.kind != TokenKind.Number) {
        return Span { start: 0, end: 0 };
    }
    let first, last, _ = expression_annotation(checker, source, checker.declarations, checker.expressions, owner, input);
    return Span { start: first, end: last };
}

fn disjoint_literal_union(checker: Checker&, source: const u8[:], owner: i64, input: i64, other: i64,
                          annotation: Span, display: Diagnostics&) -> bool {
    let index = ungroup(checker.expressions, input);
    let value .= checker.expressions[index];
    let literal .= checker.expressions[ungroup(checker.expressions, other)];
    if value.kind != ExpressionKind.Leaf || value.token.kind != TokenKind.Identifier ||
       literal.kind != ExpressionKind.Leaf || !plain_discriminant_literal(source, literal.token) ||
       (literal.token.kind != TokenKind.String && literal.token.kind != TokenKind.Number) { return false; }
    let first = annotation.start;
    let last = annotation.end;
    if first < 0 || first >= last { return false; }
    let parameter = index_type_parameter(checker, source, first, last);
    let span = if parameter < 0 { contextual_type_span(checker, source, first, last) }
               else { contextual_type_span(checker, source, parameter + 1, checker.type_members[parameter].base_end) };
    if span.start >= span.end { return false; }
    let slot = saved_flow_slot(checker, source, checker.declarations[owner], checker.expressions, index);
    let flow = if slot >= 0 { flow_at(checker, slot, index).value } else { -1 };
    var options: Token[>..<] = [];
    for i in span.start..span.end {
        let node .= checker.type_members[i];
        if node.kind != TypeSyntaxKind.Name || node.keyof || node.intersection || node.end != i + 1 ||
           node.token.kind != literal.token.kind || !plain_discriminant_literal(source, node.token) { return false; }
        if comparison_excluded(checker, source, flow, node.token) { continue; }
        if object_member_name(source, node.token) == object_member_name(source, literal.token) { return false; }
        options.push(node.token);
    }
    if options.len == 0 { return false; }
    if last == first + 1 && (parameter >= 0 || (options.len > 1 && options.len == span.end - span.start)) {
        append_token(source, checker.type_members[first].token, display.text);
        return true;
    }
    sort(options) { a, b =>
        if a.kind == TokenKind.Number { read_enum_number(source, a).number < read_enum_number(source, b).number }
        else { compare(object_member_name(source, a), object_member_name(source, b)) < 0 }
    }
    for i in options.len {
        if i > 0 { display.text.append(" | "); }
        if !comparison_token(source, options[i], display) { return false; }
    }
    return true;
}

// A literal initializer narrows a union at the point of declaration, but a
// deferred function can observe later writes. A join has no single source.
fn assigned_comparison_value(checker: Checker&, source: const u8[:], owner: i64, index: i64,
                             annotation: Span, slot: i64, flow: i64) -> i64 {
    if annotation.start < 0 || annotation.start >= annotation.end { return -1; }
    let span = contextual_type_span(checker, source, annotation.start, annotation.end);
    if !string_literal_union_annotation(source, checker.type_members, span.start, span.end) { return -1; }
    let start = assigned_literal_initializer(checker, source, owner, index, slot, flow);
    if start < 0 { return -1; }
    let literal .= checker.expressions[start];
    if literal.token.kind != TokenKind.String { return -1; }
    for i in span.start..span.end {
        if object_member_name(source, checker.type_members[i].token) == object_member_name(source, literal.token) { return start; }
    }
    return -1;
}

fn assigned_literal_initializer(checker: Checker&, source: const u8[:], owner: i64, index: i64,
                                slot: i64, flow: i64) -> i64 {
    var initial = -1;
    if flow >= 0 {
        let write .= checker.flow_values[flow];
        if write.kind != FlowValueKind.Assignment || write.operator != '=' { return -1; }
        initial = write.left;
    } else {
        let local = local_reference(checker, index);
        if local >= 0 {
            if checker.locals[local].mutable && !runs_in_current_flow(checker, checker.local_states[local].function_expression) { return -1; }
            initial = checker.locals[local].initializer;
        } else {
            let token = checker.expressions[index].token;
            let name = source[token.start..token.end];
            if arrow_parameter(checker, source, checker.expressions, owner, name) >= 0 ||
               find_parameter(checker, source, checker.declarations[owner], name) >= 0 { return -1; }
            let symbol = get(checker.symbols, name);
            if symbol == null { return -1; }
            let declaration .= checker.declarations[symbol];
            if !spells(source, declaration.keyword, "const") && (slot < 0 || !mutable_module_slot(checker, slot) ||
               checker.declarations[owner].function_declaration || !runs_in_current_flow(checker, -1)) { return -1; }
            initial = declaration.initializer;
        }
    }
    if initial < 0 { return -1; }
    let start = ungroup(checker.expressions, initial);
    let literal .= checker.expressions[start];
    if literal.kind != ExpressionKind.Leaf || literal.token.start >= checker.expressions[index].token.start { return -1; }
    return start;
}

fn comparison_literal(checker: Checker&, source: const u8[:], owner: i64, input: i64, annotation: Span, display: Diagnostics&) -> bool {
    let expressions = checker.expressions;
    let index = ungroup(expressions, input);
    let value .= expressions[index];
    if value.kind == ExpressionKind.Template { return comparison_template(source, expressions, index, display); }
    if value.kind != ExpressionKind.Leaf { return false; }
    if literal_type(source, value.token) != TYPE_UNKNOWN { return comparison_token(source, value.token, display); }
    if value.token.kind != TokenKind.Identifier { return false; }
    let slot = saved_flow_slot(checker, source, checker.declarations[owner], expressions, index);
    var current = -1;
    if slot >= 0 {
        current = flow_at(checker, slot, index).value;
        while current >= 0 {
            let flow .= checker.flow_values[current];
            if flow.kind != FlowValueKind.Narrow { break; }
            if flow.included_literal >= 0 { return comparison_token(source, expressions[flow.included_literal].token, display); }
            current = flow.left;
        }
    }
    let local = local_reference(checker, index);
    var initial = if local >= 0 && !checker.locals[local].mutable && checker.locals[local].binding_source < 0 &&
                     checker.locals[local].type_start == checker.locals[local].type_end { checker.locals[local].initializer }
                  else { prior_const_initializer(checker, source, expressions, owner, index, value.token.start) };
    if initial < 0 { initial = assigned_comparison_value(checker, source, owner, index, annotation, slot, current); }
    if initial < 0 { return false; }
    let literal .= expressions[initial];
    if literal.kind == ExpressionKind.Template { return comparison_template(source, expressions, initial, display); }
    if literal.kind != ExpressionKind.Leaf || literal_type(source, literal.token) == TYPE_UNKNOWN { return false; }
    if slot >= 0 && comparison_excluded(checker, source, flow_at(checker, slot, index).value, literal.token) { return false; }
    return comparison_token(source, literal.token, display);
}

fn check_equality_overlap(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                          expression: const Expression&, left: u8, right: u8) {
    let allowed = TYPE_NUMBER | TYPE_BOOLEAN | TYPE_STRING | TYPE_BIGINT;
    if (left == TYPE_UNKNOWN && right == TYPE_UNKNOWN) || ((left | right) & ~allowed) != 0 ||
       (left != 0 && (left & (left - 1)) != 0) || (right != 0 && (right & (right - 1)) != 0) { return; }
    let a_type = comparison_annotation(checker, source, owner, expression.left, expression.right);
    let b_type = comparison_annotation(checker, source, owner, expression.right, expression.left);
    var a = Diagnostics {};
    var b = Diagnostics {};
    if left == right || left == TYPE_UNKNOWN || right == TYPE_UNKNOWN {
        let left_known = comparison_literal(checker, source, owner, expression.left, a_type, a);
        let right_known = comparison_literal(checker, source, owner, expression.right, b_type, b);
        if !left_known && !right_known { return; }
        if !left_known && !disjoint_literal_union(checker, source, owner, expression.left, expression.right, a_type, a) { return; }
        if !right_known && !disjoint_literal_union(checker, source, owner, expression.right, expression.left, b_type, b) { return; }
        if a.text == b.text { return; }
    } else {
        append_type(a, left);
        append_type(b, right);
    }
    seek_diagnostic(checker, source, expression_start(checker.expressions, expression.left));
    report_disjoint_comparison(checker.diagnostics, path, checker.position, a.text, b.text);
    checker.failed = true;
}
