fn unique_symbol_source(kind: SymbolSource) -> bool {
    return kind == SymbolSource.Unique || kind == SymbolSource.WellKnown;
}

fn symbol_operand_name(checker: Checker&, source: const u8[:], index: i64, kind: SymbolSource,
                       types: u8, identity: bool, display: Diagnostics&) {
    if kind == SymbolSource.None { append_type(display, types); }
    else if !unique_symbol_source(kind) { display.text.append("symbol"); }
    else if !identity { display.text.append("unique symbol"); }
    else {
        display.text.append("typeof ");
        if kind == SymbolSource.WellKnown { display.text.append("Symbol."); }
        append_token(source, checker.expressions[ungroup(checker.expressions, index)].token, display.text);
    }
}

// A union with any or unknown loses its symbol constituent. A type
// parameter with that constraint still preserves other union members.
enum SymbolConversion { Absent, Possible, Absorbed }

fn symbol_conversion_union(checker: Checker&, source: const u8[:], span: Span) -> SymbolConversion {
    let nodes = checker.type_members;
    var result = SymbolConversion.Absent;
    for i in span.start..span.end {
        let part .= nodes[i];
        if part.intersection || part.end != i + 1 { return SymbolConversion.Absorbed; }
        let resolved = contextual_type_span(checker, source, i, part.end);
        if !signature_atom(checker, resolved) { return SymbolConversion.Absorbed; }
        let token = nodes[resolved.start].token;
        let name = source[token.start..token.end];
        if name == "any" || name == "unknown" { return SymbolConversion.Absorbed; }
        if name == "symbol" || (name == "PropertyKey" && unshadowed_standard_type(checker, source, token)) {
            result = SymbolConversion.Possible;
        }
    }
    return result;
}

fn possible_symbol_conversion(checker: Checker&, source: const u8[:], owner: i64, index: i64) -> bool {
    let expressions = checker.expressions;
    let root = ungroup(expressions, index);
    let item .= expressions[root];
    if item.kind != ExpressionKind.Leaf || item.token.kind != TokenKind.Identifier ||
       !unrefined_object_receiver(checker, source, checker.declarations, expressions, owner, root) { return false; }
    let start, end, _ = expression_annotation(checker, source, checker.declarations, expressions, owner, root);
    if start < 0 || start >= end { return false; }
    let span = contextual_type_span(checker, source, start, end);
    let nodes = checker.type_members;
    var found = false;
    for i in span.start..span.end {
        let part .= nodes[i];
        if part.kind != TypeSyntaxKind.Name || part.keyof || part.intersection || part.end != i + 1 { return false; }
        let parameter = assignment_type_parameter(checker, source, i, part.end);
        if parameter < 0 {
            let resolved = contextual_type_span(checker, source, i, part.end);
            let result = symbol_conversion_union(checker, source, resolved);
            if result == SymbolConversion.Absorbed { return false; }
            if result == SymbolConversion.Possible { found = true; }
        } else if parameter + 1 < nodes[parameter].base_end {
            let bound = contextual_type_span(checker, source, parameter + 1, nodes[parameter].base_end);
            if symbol_conversion_union(checker, source, bound) == SymbolConversion.Possible { found = true; }
        }
    }
    return found;
}

fn operator_symbol(checker: Checker&, source: const u8[:], owner: i64, index: i64, conversion: bool) -> SymbolSource {
    let kind = symbol_source(checker, source, owner, index);
    if kind != SymbolSource.None || !conversion { return kind; }
    return if possible_symbol_conversion(checker, source, owner, index) { SymbolSource.Widened } else { SymbolSource.None };
}

fn check_template_symbol(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64, index: i64, value: u8) {
    if value != TYPE_UNKNOWN || operator_symbol(checker, source, owner, index, true) == SymbolSource.None { return; }
    seek_diagnostic(checker, source, expression_start(checker.expressions, index));
    append_diagnostic_position(checker.diagnostics, path, checker.position);
    checker.diagnostics.text.append("TS2731: Implicit conversion of a 'symbol' to a 'string' will fail at runtime. Consider wrapping this expression in 'String(...)'.\n");
    checker.failed = true;
}

fn check_symbol_operator(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                         lhs: i64, rhs: i64, left: u8, right: u8, operator: const u8[:],
                         equality: bool = false, skip_left: bool = false) {
    let addition = operator == "+" || operator == "+=";
    let a = if !skip_left && left == TYPE_UNKNOWN { operator_symbol(checker, source, owner, lhs, addition && right == TYPE_STRING) }
            else { SymbolSource.None };
    let b = if rhs >= 0 && right == TYPE_UNKNOWN { operator_symbol(checker, source, owner, rhs, addition && left == TYPE_STRING) }
            else { SymbolSource.None };
    if a == SymbolSource.None && b == SymbolSource.None { return; }
    let expressions = checker.expressions;
    let relational = operator == "<" || operator == ">" || operator == "<=" || operator == ">=";
    let first = expression_start(expressions, lhs);
    if relational || (addition && ((a == SymbolSource.None && (left == TYPE_UNKNOWN || left == TYPE_STRING)) ||
                                   (b == SymbolSource.None && (right == TYPE_UNKNOWN || right == TYPE_STRING)))) {
        seek_diagnostic(checker, source, if a != SymbolSource.None { first } else { expression_start(expressions, rhs) });
        report_symbol_operator(checker.diagnostics, path, checker.position, operator);
    } else if equality || addition {
        let both = unique_symbol_source(a) && unique_symbol_source(b);
        if equality && !both && ((a == SymbolSource.None && (left & ~TYPE_NULLISH) == 0) ||
                                (b == SymbolSource.None && (right & ~TYPE_NULLISH) == 0) ||
                                (a != SymbolSource.None && b != SymbolSource.None)) { return; }
        var x = Diagnostics {};
        var y = Diagnostics {};
        symbol_operand_name(checker, source, lhs, a, left, both, x);
        symbol_operand_name(checker, source, rhs, b, right, both, y);
        if equality && x.text[..] == y.text[..] { return; }
        seek_diagnostic(checker, source, first);
        if equality { report_disjoint_comparison(checker.diagnostics, path, checker.position, x.text, y.text); }
        else { report_incompatible_operator(checker.diagnostics, path, checker.position, operator, x.text, y.text); }
    } else {
        if a != SymbolSource.None {
            seek_diagnostic(checker, source, first);
            report_arithmetic_operand(checker.diagnostics, path, checker.position, if rhs < 0 { 2356 } else { 2362 });
        }
        if b != SymbolSource.None {
            seek_diagnostic(checker, source, expression_start(expressions, rhs));
            report_arithmetic_operand(checker.diagnostics, path, checker.position, 2363);
        }
    }
    checker.failed = true;
}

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

fn append_comparison_text(input: const u8[:], display: Diagnostics&, template: bool) -> bool {
    var decoded: u8[>..] = [];
    if !append_escaped_export_name(input, decoded, template) { return false; }
    for byte in decoded {
        match byte {
            8 => { display.text.append("\\b"); },
            9 => { display.text.append("\\t"); },
            10 => { display.text.append("\\n"); },
            12 => { display.text.append("\\f"); },
            13 => { display.text.append("\\r"); },
            _ => {
                if byte < 32 { return false; }
                if byte == '"' || byte == '\\' { display.text.push('\\'); }
                display.text.push(byte);
            },
        }
    }
    return true;
}

fn comparison_template(source: const u8[:], expressions: const Expression[:], index: i64, display: Diagnostics&) -> bool {
    display.text.push('"');
    var part = index;
    while part >= 0 {
        let chunk .= expressions[part];
        let end = chunk.token.end - (if chunk.left >= 0 { 2 } else { 1 });
        if !append_comparison_text(source[chunk.token.start + 1..end], display, true) { return false; }
        if chunk.left >= 0 {
            let value .= expressions[ungroup(expressions, chunk.left)];
            if value.kind != ExpressionKind.Leaf { return false; }
            if value.token.kind == TokenKind.String {
                if !append_comparison_text(object_member_name(source, value.token), display, false) { return false; }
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
    if value.kind == ExpressionKind.TypeAssertion {
        return Span { start: value.type_start, end: value.type_end };
    }
    if value.kind != ExpressionKind.Leaf || value.token.kind != TokenKind.Identifier ||
       (literal.kind != ExpressionKind.Leaf && literal.kind != ExpressionKind.TypeAssertion) {
        return Span { start: 0, end: 0 };
    }
    let first, last, _ = expression_annotation(checker, source, checker.declarations, checker.expressions, owner, input);
    if first >= 0 && first + 1 == last && checker.type_members[first].token.kind == TokenKind.Identifier {
        let span = reduce_numeric_union(checker, source, contextual_type_span(checker, source, first, last));
        if signature_atom(checker, span) && checker.type_members[span.start].token.kind == TokenKind.Number { return span; }
    }
    return Span { start: first, end: last };
}

// A variant can use more than one string tag. Collect the individual
// literals still possible at this read, including tags shared by variants.
fn disjoint_property_literals(checker: Checker&, source: const u8[:], owner: i64, input: i64,
                              literal: Token, display: Diagnostics&) -> bool {
    let expressions = checker.expressions;
    let access .= expressions[input];
    if owner < 0 || access.optional || literal.kind != TokenKind.String ||
       !plain_discriminant_literal(source, literal) { return false; }
    let key = discriminant_member_key(expressions, input);
    if key.kind == TokenKind.End || (access.kind == ExpressionKind.Element && !plain_discriminant_literal(source, key)) {
        return false;
    }
    let receiver = ungroup(expressions, access.left);
    if expressions[receiver].kind != ExpressionKind.Leaf { return false; }
    let declared = literal_reference_annotation(checker, source, owner, receiver);
    let span = contextual_type_span(checker, source, declared.start, declared.end);
    let nodes = checker.type_members;
    if span.start >= span.end || nodes[span.start].end >= span.end { return false; }
    let name = object_member_name(source, key);
    let slot = saved_flow_slot(checker, source, checker.declarations[owner], expressions, receiver);
    if slot >= 0 && !union_shape_preserved(checker, flow_at(checker, slot, receiver).value, 16, false) { return false; }
    let discriminant = flow_discriminant_for_expression(checker, source, checker.declarations[owner], expressions, receiver);
    var choices: Token[>..<] = [];
    var index = span.start;
    while index < span.end {
        let part .= nodes[index];
        if part.intersection || part.keyof || part.base_end != part.end || part.end <= index || part.end > span.end ||
           (part.kind != TypeSyntaxKind.Object && part.kind != TypeSyntaxKind.Name) { return false; }
        let first, last = property_annotation_named(checker, source, checker.declarations, name, index, part.end);
        if first <= 0 || first >= last || nodes[first - 1].optional ||
           !discriminant_literals(checker, source, Span { start: first, end: last }) { return false; }
        for at in first..last {
            let tag = nodes[at].token;
            if tag.kind != TokenKind.String { return false; }
            if discriminant >= 0 {
                let filter .= checker.flow_discriminants[discriminant];
                if filter.property_presence || filter.previous_conjunction >= 0 ||
                   object_member_name(source, filter.key) != name { return false; }
                if !matches_discriminant(checker, source, Span { start: at, end: at + 1 }, filter) { continue; }
            }
            if discriminant_literal_equal(source, tag, literal) { return false; }
            choices.push(tag);
        }
        index = part.end;
    }
    return choices.len > 0 && append_sorted_string_literals(source, choices, display);
}

fn disjoint_literal_union(checker: Checker&, source: const u8[:], owner: i64, input: i64, other: i64,
                          annotation: Span, other_type: Span, display: Diagnostics&) -> bool {
    let index = ungroup(checker.expressions, input);
    let value .= checker.expressions[index];
    var literal = checker.expressions[ungroup(checker.expressions, other)];
    if (value.kind == ExpressionKind.Property || value.kind == ExpressionKind.Element) &&
       literal.kind == ExpressionKind.Leaf {
        return disjoint_property_literals(checker, source, owner, index, literal.token, display);
    }
    if literal.token.kind == TokenKind.Identifier && signature_atom(checker, other_type) &&
       checker.type_members[other_type.start].token.kind == TokenKind.Number {
        literal.token = checker.type_members[other_type.start].token;
    }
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
    if !string_literal_union_annotation(source, checker.type_members, span.start, span.end) &&
       !numeric_literal_union(checker, source, span) { return -1; }
    let start = assigned_literal_initializer(checker, source, owner, index, slot, flow);
    if start < 0 { return -1; }
    let literal .= checker.expressions[start];
    return if literal_target_accepts(checker, source, span, literal.token) { start } else { -1 };
}

fn assigned_literal_initializer(checker: Checker&, source: const u8[:], owner: i64, index: i64,
                                slot: i64, flow: i64) -> i64 {
    let start = reaching_initializer(checker, source, owner, index, slot, flow);
    return if start >= 0 && checker.expressions[start].kind == ExpressionKind.Leaf { start } else { -1 };
}

fn reaching_initializer(checker: Checker&, source: const u8[:], owner: i64, index: i64,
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
    if literal.token.start >= checker.expressions[index].token.start { return -1; }
    return start;
}

fn imported_const_literal(checker: Checker&, source: const u8[:], owner: i64, index: i64, display: Diagnostics&) -> bool {
    if checker.imports.count == 0 || local_reference(checker, index) >= 0 { return false; }
    let token = checker.expressions[index].token;
    let name = source[token.start..token.end];
    let binding = get(checker.imports, name);
    if binding == null || binding.type_only || binding.duplicate || binding.unresolved ||
       arrow_parameter(checker, source, checker.expressions, owner, name) >= 0 ||
       find_parameter(checker, source, checker.declarations[owner], name) >= 0 { return false; }
    let origin = binding.member.value_origin;
    let file = declaration_source_index(checker, origin);
    if file < 0 { return false; }
    let declaration .= checker.all_declarations[origin];
    let text = declared_type_source(checker, file);
    if declaration.initializer < 0 || declaration.binding_leaf || declaration.type_start != declaration.type_end ||
       !spells(text, declaration.keyword, "const") { return false; }
    let span = checker.parsed_files[file].expressions;
    let nodes = checker.all_expressions[span.start..span.end];
    let value .= nodes[ungroup(nodes, declaration.initializer)];
    let literal = if value.kind == ExpressionKind.ConstAssertion { nodes[ungroup(nodes, value.left)] } else { value };
    return literal.kind == ExpressionKind.Leaf && literal_type(text, literal.token) != TYPE_UNKNOWN &&
           comparison_token(text, literal.token, display);
}

fn comparison_literal(checker: Checker&, source: const u8[:], owner: i64, input: i64, annotation: Span, display: Diagnostics&) -> bool {
    let expressions = checker.expressions;
    let index = ungroup(expressions, input);
    let value .= expressions[index];
    if value.kind == ExpressionKind.Template { return comparison_template(source, expressions, index, display); }
    if annotation.start >= 0 && annotation.start + 1 == annotation.end {
        let part .= checker.type_members[annotation.start];
        if part.kind == TypeSyntaxKind.Name && !part.keyof && plain_discriminant_literal(source, part.token) &&
           (part.token.kind == TokenKind.String || part.token.kind == TokenKind.Number) {
            return comparison_token(source, part.token, display);
        }
    }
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
    if local < 0 && checker.declared_context_scopes > 0 {
        let name = object_member_name(source, value.token);
        let formal = arrow_parameter(checker, source, expressions, owner, name);
        if formal >= 0 && expressions[formal].binding < 0 {
            let argument = declared_callback_type(checker, formal);
            if argument.combined == TYPE_STRING && argument.mapped_key >= 0 {
                append_mapped_key(source, argument.mapped_key, display);
                return true;
            }
        }
    }
    var initial = if local >= 0 && !checker.locals[local].mutable && checker.locals[local].binding_source < 0 &&
                     checker.locals[local].type_start == checker.locals[local].type_end { checker.locals[local].initializer }
                  else { prior_const_initializer(checker, source, expressions, owner, index, value.token.start) };
    if initial < 0 { initial = assigned_comparison_value(checker, source, owner, index, annotation, slot, current); }
    if initial < 0 { return imported_const_literal(checker, source, owner, index, display); }
    let literal .= expressions[initial];
    if literal.kind == ExpressionKind.Template { return comparison_template(source, expressions, initial, display); }
    if literal.kind != ExpressionKind.Leaf || literal_type(source, literal.token) == TYPE_UNKNOWN { return false; }
    if slot >= 0 && comparison_excluded(checker, source, flow_at(checker, slot, index).value, literal.token) { return false; }
    return comparison_token(source, literal.token, display);
}

// Widen literal constituents for operator diagnostics. A named union keeps
// its alias when neither widening nor a flow guard changed the constituents.
fn operand_alias(checker: Checker&, source: const u8[:], owner: i64, input: i64, types: u8) -> i64 {
    let node .= checker.expressions[ungroup(checker.expressions, input)];
    if (types & (types - 1)) != 0 && (types & TYPE_BOOLEAN) == 0 &&
       node.kind == ExpressionKind.Leaf && node.token.kind == TokenKind.Identifier {
        let first, last, _ = expression_annotation(checker, source, checker.declarations, checker.expressions, owner, input);
        if first >= 0 && last == first + 1 {
            let span = contextual_type_span(checker, source, first, last);
            var declared = TYPE_UNKNOWN;
            for i in span.start..span.end {
                let part .= checker.type_members[i];
                let kind = primitive_type(source, part.token);
                if part.kind != TypeSyntaxKind.Name || part.end != i + 1 || part.intersection || kind == TYPE_UNKNOWN {
                    declared = TYPE_UNKNOWN;
                    break;
                }
                declared |= kind;
            }
            if operand_types(declared, checker.strict_null_checks) == types { return first; }
        }
    }
    return -1;
}

fn append_operator_operand(checker: Checker&, source: const u8[:], alias: i64,
                           types: u8, origin: i64, display: Diagnostics&) {
    if alias >= 0 {
        append_token(source, checker.type_members[alias].token, display.text);
        return;
    }
    if origin >= 0 {
        let definition = get(checker.enum_definitions, origin);
        if definition != null {
            append_enum_display(checker, definition, false, display.text, origin);
            return;
        }
    }
    append_type(display, types);
}

fn incompatible_operands(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                         expression: const Expression&, left: u8, right: u8, equality: bool) {
    let first = operand_alias(checker, source, owner, expression.left, left);
    let second = operand_alias(checker, source, owner, expression.right, right);
    let addition = checker.has_enum_bindings && spells(source, expression.token, "+");
    let lhs = if addition && left == TYPE_NUMBER { comparison_enum(checker, source, owner, ungroup(checker.expressions, expression.left)).origin } else { -1 };
    let rhs = if addition && right == TYPE_NUMBER { comparison_enum(checker, source, owner, ungroup(checker.expressions, expression.right)).origin } else { -1 };
    var a = Diagnostics {};
    var b = Diagnostics {};
    append_operator_operand(checker, source, first, left, lhs, a);
    append_operator_operand(checker, source, second, right, rhs, b);
    seek_diagnostic(checker, source, expression_start(checker.expressions, expression.left));
    if equality {
        report_disjoint_comparison(checker.diagnostics, path, checker.position, a.text, b.text);
    } else {
        let token = expression.token;
        report_incompatible_operator(checker.diagnostics, path, checker.position, source[token.start..token.end], a.text, b.text);
    }
    checker.failed = true;
}

// Preserve T & P unless T's constraint already implies P or rules out
// the whole intersection. Ordering admits mixed number and bigint operands.
fn compare_generic_intersection(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                                expression: const Expression&, reverse: bool, other: u8, equality: bool) -> bool {
    let numeric = TYPE_NUMBER | TYPE_BIGINT;
    let primitives = numeric | TYPE_BOOLEAN | TYPE_STRING;
    if other == TYPE_UNKNOWN || (other & ~primitives) != 0 || (other & (other - 1)) != 0 { return false; }
    let input = if reverse { expression.right } else { expression.left };
    let span = declared_comparison_operand(checker, source, owner, input);
    let nodes = checker.type_members;
    if span.start + 2 != span.end || !nodes[span.start + 1].intersection ||
       !signature_atom(checker, Span { start: span.start, end: span.start + 1 }) ||
       !signature_atom(checker, Span { start: span.start + 1, end: span.end }) { return false; }
    let generic = if assignment_type_parameter(checker, source, span.start, span.start + 1) >= 0 {
        span.start
    } else { span.start + 1 };
    let parameter = assignment_type_parameter(checker, source, generic, generic + 1);
    if parameter < 0 { return false; }
    let atom = if generic == span.start { span.start + 1 } else { span.start };
    let kind = annotation_member_type(source, nodes[atom].token);
    if (kind & primitives) == 0 { return false; }
    var bound = TYPE_UNKNOWN;
    let limit = nodes[parameter].base_end;
    for i in parameter + 1..limit {
        let part .= nodes[i];
        if part.end != i + 1 || part.keyof || part.intersection { return false; }
        if limit == parameter + 2 && (spells(source, part.token, "any") || spells(source, part.token, "unknown") ||
           part.kind == TypeSyntaxKind.Object) { break; }
        let mask = annotation_member_type(source, part.token);
        if part.kind != TypeSyntaxKind.Name || (mask & primitives) == 0 { return false; }
        bound |= mask;
    }
    let impossible = bound != TYPE_UNKNOWN && (bound & kind) == 0;
    if impossible {
        if equality || (other & numeric) != 0 { return false; }
    } else if other == kind || (!equality && ((kind | other) & ~numeric) == 0) { return false; }
    var display = Diagnostics {};
    if impossible { display.text.append("never"); }
    else if bound == kind && primitive_type(source, nodes[atom].token) == kind {
        append_token(source, nodes[generic].token, display.text);
    } else {
        for i in span.start..span.end {
            if i > span.start { display.text.append(" & "); }
            if !append_signature_atom(checker, source, Span { start: i, end: i + 1 }, display) { return false; }
        }
    }
    let name = primitive_name(other);
    return report_operand_comparison(checker, source, path, expression, equality,
        if reverse { name } else { display.text[..] }, if reverse { display.text[..] } else { name });
}

// Related type parameters can be compared in either direction. A common
// numeric constraint allows ordering but does not establish overlap for
// equality between two independently instantiated type parameters.
fn check_generic_comparison(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                            expression: const Expression&, left: u8, right: u8, equality: bool) -> bool {
    if owner < 0 || (left != TYPE_UNKNOWN && right != TYPE_UNKNOWN) ||
       (checker.generic_start == checker.generic_end && checker.arrow_scopes.len == 0 &&
        checker.enclosing_class_generics.start == checker.enclosing_class_generics.end) { return false; }
    let op = expression.token;
    let operator = source[op.start..op.end];
    if !equality && operator != "<" && operator != ">" && operator != "<=" && operator != ">=" { return false; }
    let a = operand_type_parameter(checker, source, owner, expression.left);
    let b = operand_type_parameter(checker, source, owner, expression.right);
    if a == b {
        if a >= 0 || left == right { return false; }
        return compare_generic_intersection(checker, source, path, owner, expression, right == TYPE_UNKNOWN,
                                            left | right, equality);
    }
    if a >= 0 && b >= 0 {
        let x, forward, known_x = assignment_constraint(checker, source, a, b);
        let y, reverse, known_y = assignment_constraint(checker, source, b, a);
        if !known_x || !known_y || forward || reverse { return false; }
        if !equality && (x == "number" || x == "bigint") && (y == "number" || y == "bigint") { return false; }
        let first = checker.type_members[a].token;
        let second = checker.type_members[b].token;
        seek_diagnostic(checker, source, expression_start(checker.expressions, expression.left));
        if equality {
            report_disjoint_comparison(checker.diagnostics, path, checker.position,
                                       source[first.start..first.end], source[second.start..second.end]);
        } else {
            report_incompatible_operator(checker.diagnostics, path, checker.position, operator,
                                         source[first.start..first.end], source[second.start..second.end]);
        }
    } else {
        let numeric = if a >= 0 { right } else { left };
        if equality || (numeric != TYPE_NUMBER && numeric != TYPE_BIGINT) { return false; }
        let index = if a >= 0 { expression.right } else { expression.left };
        let start, end, _ = expression_annotation(checker, source, checker.declarations, checker.expressions, owner, index);
        if assignment_type_parameter(checker, source, start, end) >= 0 { return false; }
        let parameter = if a >= 0 { a } else { b };
        let bound, _, known = assignment_constraint(checker, source, parameter, -1);
        if !known || bound == "number" || bound == "bigint" { return false; }
        let token = checker.type_members[parameter].token;
        let name = source[token.start..token.end];
        seek_diagnostic(checker, source, expression_start(checker.expressions, expression.left));
        report_incompatible_operator(checker.diagnostics, path, checker.position, operator,
            if a >= 0 { name } else { primitive_name(numeric) }, if b >= 0 { name } else { primitive_name(numeric) });
    }
    checker.failed = true;
    return true;
}

fn check_numeric_comparison(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                            expression: const Expression&, number_first: bool) {
    let expressions = checker.expressions;
    let index = ungroup(expressions, if number_first { expression.right } else { expression.left });
    let operand .= expressions[index];
    if operand.kind != ExpressionKind.Leaf || operand.token.kind != TokenKind.Identifier { return; }
    let first, last, initial = expression_annotation(checker, source, checker.declarations, expressions, owner, index);
    if first >= last || initial >= 0 { return; }
    let context .= checker.declarations[owner];
    let slot = saved_flow_slot(checker, source, context, expressions, index);
    if slot >= 0 {
        if flow_at(checker, slot, index).value >= 0 { return; }
    } else {
        // Some module bindings have no flow slot. A previous use may have
        // narrowed or assigned the operand, so require a direct first read.
        let root = if context.executable_statement && context.body >= 0 &&
                      checker.statements[context.body].kind == StatementKind.Expression {
            checker.statements[context.body].expression
        } else { context.initializer };
        if root < 0 || expressions[ungroup(expressions, root)].token.start != expression.token.start { return; }
        let name = source[operand.token.start..operand.token.end];
        for &prior in expressions[..index] {
            if prior.kind == ExpressionKind.Leaf && spells(source, prior.token, name) { return; }
        }
    }

    // One nonnumeric branch invalidates a numeric comparison. Intersecting
    // with number instead creates a numeric subtype, and conflicting tags
    // can reduce an entire intersection to never.
    let nodes = checker.type_members;
    let span = Span { start: first, end: last };
    let impossible, _ = impossible_iterator_type(checker, source, span, 8);
    if impossible { return; }
    var number = false;
    var objects = 0;
    var at = first;
    var display = Diagnostics {};
    while at < last {
        let part .= nodes[at];
        if part.end <= at || part.end > last || part.keyof { return; }
        let branch = Span { start: at, end: part.end };
        if part.kind == TypeSyntaxKind.Name && part.end == at + 1 && spells(source, part.token, "number") {
            if part.intersection || number { return; }
            number = true;
        } else {
            let promise = part.kind == TypeSyntaxKind.Generic && part.base_end == part.end &&
                          spells(source, part.token, "Promise") && unshadowed_standard_type(checker, source, part.token);
            if !promise && !object_operand_annotation(checker, source, owner, branch) { return; }
            if part.intersection && (number || objects == 0) { return; }
            if objects > 0 { display.text.append(if part.intersection { " & " } else { " | " }); }
            if part.kind == TypeSyntaxKind.Object && part.end == part.base_end {
                let fields = Span { start: at + 1, end: part.end };
                if !append_jsx_object_annotation(checker, source, checker.declarations, fields, display, 24) { return; }
            } else if part.kind == TypeSyntaxKind.Name && spells(source, part.token, "object") && at + 1 == part.end {
                display.text.append("object");
            } else if !append_jsx_prop_annotation(checker, source, checker.declarations, branch, false, display) { return; }
            objects += 1;
        }
        at = part.end;
    }
    if objects == 0 { return; }
    var description = Diagnostics {};
    if number { description.text.append("number | "); }
    description.text.append(display.text);
    let op = expression.token;
    seek_diagnostic(checker, source, expression_start(expressions, expression.left));
    report_incompatible_operator(checker.diagnostics, path, checker.position, source[op.start..op.end],
                                 if number_first { "number" } else { description.text[..] },
                                 if number_first { description.text[..] } else { "number" });
    checker.failed = true;
}

fn operand_types(types: u8, strict_null_checks: bool) -> u8 {
    let defined = types & ~TYPE_NULLISH;
    return if strict_null_checks || defined == TYPE_UNKNOWN { types } else { defined };
}

fn incompatible_primitive_operator(a: u8, b: u8, relational: bool) -> bool {
    let numeric = TYPE_NUMBER | TYPE_BIGINT;
    let primitives = numeric | TYPE_BOOLEAN | TYPE_STRING | TYPE_VOID;
    if a == TYPE_UNKNOWN || b == TYPE_UNKNOWN || ((a | b) & ~primitives) != 0 { return false; }
    if relational {
        // A numeric operand requires all possibilities on the other side
        // to be numeric too. Other comparisons need overlapping types.
        let left_numeric = (a & ~numeric) == 0;
        let right_numeric = (b & ~numeric) == 0;
        if left_numeric || right_numeric { return left_numeric != right_numeric; }
        return (a & b) == 0;
    }
    if a == TYPE_STRING || b == TYPE_STRING { return false; }
    return a != b || (a != TYPE_NUMBER && a != TYPE_BIGINT);
}

fn narrow_declared_enum(checker: Checker&, source: const u8[:], function: const Declaration&,
                        expressions: const Expression[:], target: i64, other: i64, equal: bool) -> bool {
    let owner = checker.type_owner;
    let input .= expressions[target];
    let test .= expressions[other];
    if owner < 0 || input.kind != ExpressionKind.Leaf || input.token.kind != TokenKind.Identifier { return false; }
    let property = test.kind == ExpressionKind.Property || test.kind == ExpressionKind.Element;
    if !property && (test.kind != ExpressionKind.Leaf ||
       (test.token.kind != TokenKind.Number && test.token.kind != TokenKind.String)) { return false; }
    let slot = flow_slot(checker, source, function, expressions, target);
    if slot < 0 || (slot >= checker.locals.len && slot < checker.locals.len + checker.parameters.len &&
                    checker.parameters[slot - checker.locals.len].optional) { return false; }
    let annotation = literal_reference_annotation(checker, source, owner, target);
    let declared = enum_annotation_reference(checker, source, annotation);
    let definition = get(checker.enum_definitions, declared.origin);
    if definition == null || definition.members.end - definition.members.start > 63 { return false; }
    let current = enum_flow_reference(checker, source, owner, target, declared, slot, checker.flow_facts[slot].value, 6);
    let item = if property { enum_member_reference(checker, source, expressions, owner, other) } else { EnumReference {} };
    if property && (!item.found || item.reverse || declared.origin != item.origin) { return false; }
    var literal = Diagnostics {};
    if !property && !comparison_token(source, test.token, literal) { return false; }
    var remaining = 0;
    for i in definition.members.start..definition.members.end {
        if !accepts_enum_member(checker, source, current, i) { continue; }
        let value = checker.enum_values[i].value;
        var matches = item.member == i;
        if property {
            matches = matches || (value.known && item.value.known && equal_enum_constants(checker, value, item.value));
        } else {
            if !value.known { return false; }
            var display = Diagnostics {};
            emit_enum_constant(value, checker.enum_text, display.text);
            matches = display.text == literal.text;
        }
        if matches == equal { remaining |= (1 as i64) << (i - definition.members.start); }
    }
    narrow_enum_remainder(checker, source, function, expressions, target, remaining, 0);
    return true;
}

fn comparison_enum(checker: Checker&, source: const u8[:], owner: i64, index: i64) -> EnumReference {
    let value .= checker.expressions[index];
    if value.kind == ExpressionKind.Property || value.kind == ExpressionKind.Element {
        let member = enum_member_reference(checker, source, checker.expressions, owner, index);
        if member.found && !member.reverse { return member; }
    } else if value.kind == ExpressionKind.Leaf && value.token.kind == TokenKind.Identifier &&
              literal_type(source, value.token) == TYPE_UNKNOWN {
        return assigned_enum_reference(checker, source, owner, index);
    }
    return EnumReference {};
}

fn append_comparison_enum(checker: Checker&, source: const u8[:], definition: EnumDefinition,
                          item: EnumReference, precise: bool, output: u8[>..]&) {
    if precise && item.found && definition.members.end - definition.members.start > 1 {
        append_enum_choice(checker, definition, item.member, output);
    } else if precise && item.joined != 0 && item.joined != enum_member_mask(definition.members) {
        for i in definition.members.start..definition.members.end {
            if !accepts_enum_member(checker, source, item, i) { continue; }
            if output.len > 0 { output.append(" | "); }
            append_enum_choice(checker, definition, i, output);
        }
    } else if precise && item.choices.start < item.choices.end {
        append_enum_union(checker, source, definition, item, output);
    } else {
        append_enum_display(checker, definition, false, output);
    }
}

fn compare_enum_operands(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                         expression: const Expression&, left: u8, right: u8) -> bool {
    let first = ungroup(checker.expressions, expression.left);
    let second = ungroup(checker.expressions, expression.right);
    let a = comparison_enum(checker, source, owner, first);
    let b = comparison_enum(checker, source, owner, second);
    if a.origin < 0 && b.origin < 0 { return false; }
    let primary = if a.origin >= 0 { a } else { b };
    let definition = get(checker.enum_definitions, primary.origin);
    if definition == null { return false; }
    var lhs = Diagnostics {};
    var rhs = Diagnostics {};
    if a.origin >= 0 && b.origin >= 0 {
        let other = get(checker.enum_definitions, b.origin);
        if other == null { return false; }
        if a.origin == b.origin {
            for i in definition.members.start..definition.members.end {
                if accepts_enum_member(checker, source, a, i) && accepts_enum_member(checker, source, b, i) { return true; }
            }
        } else if checker.published_sources[definition.name.start..definition.name.end] ==
                  checker.published_sources[other.name.start..other.name.end] {
            return false;
        }
        append_comparison_enum(checker, source, definition, a, a.origin == b.origin, lhs.text);
        append_comparison_enum(checker, source, other, b, a.origin == b.origin, rhs.text);
    } else {
        let other = if a.origin >= 0 { second } else { first };
        let types = if a.origin >= 0 { right } else { left };
        let precise = (left & right) != 0;
        var literal = Diagnostics {};
        if precise {
            if !comparison_literal(checker, source, owner, other, Span { start: 0, end: 0 }, literal) { return true; }
            for i in definition.members.start..definition.members.end {
                if !accepts_enum_member(checker, source, primary, i) { continue; }
                let value = checker.enum_values[i].value;
                if !value.known { return true; }
                var display = Diagnostics {};
                emit_enum_constant(value, checker.enum_text, display.text);
                if display.text == literal.text { return true; }
            }
        } else { append_type(literal, types); }
        if a.origin >= 0 {
            append_comparison_enum(checker, source, definition, primary, precise, lhs.text);
            rhs.text.append(literal.text);
        } else {
            lhs.text.append(literal.text);
            append_comparison_enum(checker, source, definition, primary, precise, rhs.text);
        }
    }
    seek_diagnostic(checker, source, expression_start(checker.expressions, expression.left));
    report_disjoint_comparison(checker.diagnostics, path, checker.position, lhs.text, rhs.text);
    checker.failed = true;
    return true;
}

// A string literal can overlap a structural type (for example one
// requiring length). Only reject the union if both alternatives fail.
fn disjoint_record_union(checker: Checker&, source: const u8[:], owner: i64, input: i64, annotation: Span,
                          literal: Diagnostics&, actual: u8, display: Diagnostics&) -> bool {
    let start = annotation.start;
    if actual == TYPE_UNKNOWN || start < 0 || start + 2 != annotation.end { return false; }
    let members = checker.type_members;
    let index = ungroup(checker.expressions, input);
    if checker.expressions[index].kind != ExpressionKind.Leaf { return false; }
    let slot = saved_flow_slot(checker, source, checker.declarations[owner], checker.expressions, index);
    if slot >= 0 && flow_at(checker, slot, index).value >= 0 { return false; }
    for at in start..annotation.end {
        let node .= members[at];
        if node.kind != TypeSyntaxKind.Name || node.keyof || node.intersection || node.end != at + 1 { return false; }
    }
    let text = if members[start].token.kind == TokenKind.String { start } else { start + 1 };
    let record = if text == start { start + 1 } else { start };
    if members[text].token.kind != TokenKind.String || members[record].token.kind != TokenKind.Identifier { return false; }
    var pending: Span[>..<] = [];
    var visited: i64[>..<] = [];
    pending.push(Span { start: record, end: record + 1 });
    var disjoint = false;
    var weak = false;
    while pending.len > 0 {
        let shape = next_interface_base(checker, source, checker.declarations, pending, visited);
        let first = interface_heritage_end(members, shape.start, shape.end);
        if first >= shape.end { continue; }
        let rejected, optional = incompatible_primitive_fields(checker, source, Span { start: first, end: shape.end }, actual);
        if rejected != TYPE_UNKNOWN && (!optional || (pending.len == 0 && visited.len == 1)) {
            disjoint = true;
            weak = optional;
            break;
        }
    }
    if !disjoint { return false; }
    if actual == TYPE_STRING || (weak && actual == TYPE_NUMBER && literal.text.len > 0) {
        if literal.text.len == 0 || !comparison_token(source, members[text].token, display) ||
           display.text == literal.text { return false; }
    } else {
        display.text.append("string");
        literal.text.resize(0);
        append_type(literal, actual);
    }
    display.text.append(" | ");
    append_token(source, members[record].token, display.text);
    return true;
}

// TS2839 inspects the immediate operand. Parentheses and type assertions
// are distinct syntax nodes even when they contain an object literal.
fn fresh_reference_operand(value: const Expression&) -> bool {
    return value.kind == ExpressionKind.Object || value.kind == ExpressionKind.Array ||
           value.kind == ExpressionKind.Arrow || value.kind == ExpressionKind.Class ||
           (value.kind == ExpressionKind.Leaf && value.token.kind == TokenKind.RegExp);
}

// A constructor must supply both the static properties and a compatible
// instance in the same direction. Either direction can establish overlap.
fn incompatible_class_value(checker: Checker&, source: const u8[:], actual: i64, target: i64) -> bool {
    let instance = compare_class_fields(checker, source, actual, target);
    if instance.count > 0 || instance.incompatible >= 0 || instance.restriction.supplied >= 0 { return true; }
    let static_side = compare_class_fields(checker, source, actual, target, true);
    return static_side.count > 0 || static_side.incompatible >= 0 || static_side.restriction.supplied >= 0;
}

// When a function forwards its result through an untyped identity
// function, the returned parameter can still supply its display type.
fn comparison_function_result(checker: Checker&, source: const u8[:], target: i64, display: Diagnostics&) -> bool {
    let expressions = checker.expressions;
    var current = target;
    for depth in 8 {
        let declaration .= checker.declarations[current];
        if declaration.body < 0 || declaration.generator || declaration.async_function ||
           checker.values[current].first_overload >= 0 || declaration.type_start != declaration.type_end { return false; }
        let statement = checker.statements[declaration.body].child;
        if statement < 0 || checker.statements[statement].next >= 0 ||
           checker.statements[statement].kind != StatementKind.Return || checker.statements[statement].expression < 0 { return false; }
        let value .= expressions[ungroup(expressions, checker.statements[statement].expression)];
        if value.kind == ExpressionKind.Call && !value.construct && !value.optional && value.type_arguments == 0 {
            current = result_function_target(checker, source, expressions, current, value.left);
            if current < 0 || current == target || checker.declarations[current].generic_count != 0 { return false; }
            continue;
        }
        if value.kind != ExpressionKind.Leaf { return false; }
        let position = find_parameter(checker, source, declaration, object_member_name(source, value.token));
        if position < 0 { return false; }
        let param .= checker.parameters[position];
        if param.rest || param.binding >= 0 || param.default_value >= 0 || param.optional { return false; }
        if param.type_start == param.type_end { display.text.append("any"); return true; }
        return append_signature_atom(checker, source, Span { start: param.type_start, end: param.type_end }, display);
    }
    return false;
}

fn relational_operand(checker: Checker&, source: const u8[:], owner: i64, input: i64, types: u8,
                      origin: i64, display: Diagnostics&) -> bool {
    if types == TYPE_STRING || types == TYPE_NUMBER || types == TYPE_BOOLEAN || types == TYPE_BIGINT {
        append_type(display, types);
        return true;
    }
    let expressions = checker.expressions;
    let at = ungroup(expressions, input);
    if types != TYPE_UNKNOWN || expressions[at].kind != ExpressionKind.Leaf ||
       expressions[at].token.kind != TokenKind.Identifier { return false; }
    if origin >= 0 {
        let declaration .= checker.all_declarations[origin];
        if declaration.generic_count != 0 || declaration.namespace_owner >= 0 ||
           get(checker.namespace_declarations, object_member_name(source, declaration.name)) != null { return false; }
        display.text.append("typeof ");
        append_token(source, declaration.name, display.text);
        return true;
    }
    let target = result_function_target(checker, source, expressions, owner, at);
    if target < 0 { return false; }
    let fn_decl .= checker.declarations[target];
    if fn_decl.generator || fn_decl.async_function || checker.values[target].first_overload >= 0 ||
       !append_function_parameters(checker, source, fn_decl, display, true) { return false; }
    if fn_decl.type_start < fn_decl.type_end {
        let result = Span { start: fn_decl.type_start, end: fn_decl.type_end };
        return append_signature_atom(checker, source, result, display);
    }
    let result = checker.values[target].inferred;
    if result == TYPE_UNKNOWN { return comparison_function_result(checker, source, target, display); }
    if !checker.strict_null_checks && (result & ~TYPE_NULLISH) == 0 { display.text.append("any"); }
    else { append_type(display, result); }
    return true;
}

fn comparison_instance(checker: Checker&, source: const u8[:], owner: i64, index: i64) -> i64 {
    let expressions = checker.expressions;
    if expressions[index].kind != ExpressionKind.Leaf || expressions[index].token.kind != TokenKind.Identifier { return -1; }
    let slot = saved_flow_slot(checker, source, checker.declarations[owner], expressions, index);
    if !uses_declared_operand_type(checker, slot, index) { return -1; }
    var annotation = Span { start: 0, end: 0 };
    let origin, _ = class_instance_origin(checker, source, expressions, owner, index, annotation);
    return comparison_class(checker, source, origin, annotation);
}

fn comparison_class(checker: Checker&, source: const u8[:], origin: i64, annotation: Span) -> i64 {
    if origin < checker.declaration_base || origin >= checker.declaration_base + checker.declarations.len { return -1; }
    let instance .= checker.all_declarations[origin];
    if !instance.class_declaration || instance.generic_count != 0 || instance.namespace_owner >= 0 ||
       instance.class_index_start >= 0 || contains(checker.augmentation_heads, origin) { return -1; }
    if annotation.start < annotation.end && (!signature_atom(checker, annotation) ||
       !spells(source, checker.type_members[annotation.start].token, object_member_name(source, instance.name))) { return -1; }
    return origin;
}

// Two unions can overlap even when neither is assignable to the other.
// Instance comparisons also ignore static fields on the constructors.
fn incompatible_instance(checker: Checker&, source: const u8[:], actual: i64, required: i64) -> bool {
    let fields = compare_class_fields(checker, source, actual, required);
    return fields.count > 0 || fields.restriction.supplied >= 0 ||
           (fields.incompatible >= 0 && (fields.actual & fields.expected) == 0);
}

fn compare_class_instances(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                           expression: const Expression&, equality: bool) -> bool {
    if owner < 0 || !checker.has_class_binding { return false; }
    let a = comparison_instance(checker, source, owner, ungroup(checker.expressions, expression.left));
    if a < 0 { return false; }
    let b = comparison_instance(checker, source, owner, ungroup(checker.expressions, expression.right));
    if b < 0 || a == b || !incompatible_instance(checker, source, a, b) ||
       !incompatible_instance(checker, source, b, a) { return false; }
    let left = object_member_name(source, checker.all_declarations[a].name);
    let right = object_member_name(source, checker.all_declarations[b].name);
    return report_operand_comparison(checker, source, path, expression, equality, left, right);
}

fn report_operand_comparison(checker: Checker&, source: const u8[:], path: const u8[:], expression: const Expression&,
                            equality: bool, left: const u8[:], right: const u8[:]) -> bool {
    seek_diagnostic(checker, source, expression_start(checker.expressions, expression.left));
    if equality {
        report_disjoint_comparison(checker.diagnostics, path, checker.position, left, right);
    } else {
        let operator = object_member_name(source, expression.token);
        report_incompatible_operator(checker.diagnostics, path, checker.position, operator, left, right);
    }
    checker.failed = true;
    return true;
}

fn declared_comparison_operand(checker: Checker&, source: const u8[:], owner: i64, input: i64) -> Span {
    let empty = Span { start: 0, end: 0 };
    let index = ungroup(checker.expressions, input);
    let operand .= checker.expressions[index];
    if operand.kind != ExpressionKind.Leaf || operand.token.kind != TokenKind.Identifier { return empty; }
    let slot = saved_flow_slot(checker, source, checker.declarations[owner], checker.expressions, index);
    if !uses_declared_operand_type(checker, slot, index) { return empty; }
    let start, end, _ = expression_annotation(checker, source, checker.declarations, checker.expressions, owner, index);
    if start < 0 || start >= end { return empty; }
    return Span { start: start, end: end };
}

// Combine the complete property sets of the interface constituents. A
// repeated property could reduce the intersection to never.
fn comparison_interface_fields(checker: Checker&, source: const u8[:], owner: i64,
                               span: Span, fields: i64[>..<]&) -> bool {
    let nodes = checker.type_members;
    for at in span.start..span.end {
        let part .= nodes[at];
        if part.kind != TypeSyntaxKind.Name || part.keyof || part.end != at + 1 ||
           (at > span.start && !part.intersection) { return false; }
        let name = object_member_name(source, part.token);
        if declared_type_parameter(checker, source, name) || local_type_alias(checker, name, part.token.start) >= 0 { return false; }
        let site = local_record_declaration(checker, source, Span { start: at, end: at + 1 }, owner);
        var component: i64[>..<] = [];
        if site < 0 || !constraint_interface_fields(checker, source, checker.declaration_base + site, component, true) {
            return false;
        }
        for field in component {
            let key = object_member_name(source, nodes[field].token);
            if constraint_field_present(source, nodes, fields, key) { return false; }
            fields.push(field);
        }
    }
    return true;
}

fn missing_comparison_field(source: const u8[:], nodes: const TypeSyntax[:],
                            from: const i64[:], to: const i64[:]) -> bool {
    for index in to {
        let field .= nodes[index];
        let key = object_member_name(source, field.token);
        if !field.optional && !object_prototype_property(key) && !constraint_field_present(source, nodes, from, key) {
            return true;
        }
    }
    return false;
}

// An intersection and another record cannot be compared if each lacks
// a required property of the other, including inherited properties.
fn disjoint_interface_intersection(checker: Checker&, source: const u8[:], owner: i64, a: Span, b: Span) -> bool {
    if a.start < 0 || b.start < 0 || a.start >= a.end || b.start >= b.end ||
       (a.start + 1 == a.end && b.start + 1 == b.end) { return false; }
    var left: i64[>..<] = [];
    var right: i64[>..<] = [];
    return comparison_interface_fields(checker, source, owner, a, left) &&
           comparison_interface_fields(checker, source, owner, b, right) &&
           missing_comparison_field(source, checker.type_members, left, right) &&
           missing_comparison_field(source, checker.type_members, right, left);
}

fn compare_interface_intersections(checker: Checker&, source: const u8[:], path: const u8[:],
                                   owner: i64, expression: const Expression&) -> bool {
    if owner < 0 { return false; }
    let a = declared_comparison_operand(checker, source, owner, expression.left);
    if a.start >= a.end { return false; }
    let b = declared_comparison_operand(checker, source, owner, expression.right);
    if !disjoint_interface_intersection(checker, source, owner, a, b) { return false; }
    var x = Diagnostics {};
    var y = Diagnostics {};
    if !append_intersection_property_type(checker, source, checker.declarations, a, x) ||
       !append_intersection_property_type(checker, source, checker.declarations, b, y) { return false; }
    return report_operand_comparison(checker, source, path, expression, true, x.text, y.text);
}

// Numeric properties are covered by a string index as well. Compare the
// values on those shared keys, preserving the operand's declared spelling.
fn comparison_index_value(checker: Checker&, source: const u8[:], owner: i64, input: i64) -> i64, u8, Span {
    let empty = Span { start: 0, end: 0 };
    let operand = declared_comparison_operand(checker, source, owner, input);
    let span = contextual_type_span(checker, source, operand.start, operand.end);
    if span.start < 0 || span.start >= span.end { return -1, TYPE_UNKNOWN, empty; }
    let value, key = assignment_index_value(checker, source, span);
    if key != TYPE_STRING && key != TYPE_NUMBER { return -1, TYPE_UNKNOWN, empty; }
    return value, key, operand;
}

fn append_index_operand(checker: Checker&, source: const u8[:], span: Span, key: u8, display: Diagnostics&) -> bool {
    if checker.type_members[span.start].kind == TypeSyntaxKind.Object {
        return append_index_target(checker, source, checker.type_members[span.start + 1], key, display);
    }
    return append_signature_atom(checker, source, span, display);
}

fn comparison_record(checker: Checker&, source: const u8[:], owner: i64, input: i64) -> AssignmentRecord {
    let span = declared_comparison_operand(checker, source, owner, input);
    if span.start >= span.end || checker.type_members[span.start].kind != TypeSyntaxKind.Generic {
        return AssignmentRecord {};
    }
    return annotated_record(checker, source, owner, span.start, span.end);
}

// A conflict in a shared field is enough to rule out overlap, even for
// recursive interfaces. An unused type argument alone proves nothing.
fn compare_generic_records(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                           expression: const Expression&, equality: bool) -> bool {
    if owner < 0 { return false; }
    let a = comparison_record(checker, source, owner, expression.left);
    if a.interface_index < 0 { return false; }
    let b = comparison_record(checker, source, owner, expression.right);
    if b.interface_index < 0 || a.site == b.site { return false; }
    let allowed = TYPE_NUMBER | TYPE_BOOLEAN | TYPE_STRING | TYPE_BIGINT;
    var index = a.fields.start;
    while index < a.fields.end {
        let current = index;
        let field .= checker.type_members[current];
        index = field.end;
        if index <= current || index > a.fields.end { return false; }
        if field.kind != TypeSyntaxKind.ObjectProperty || field.object_accessor != 0 ||
           field.token.kind != TokenKind.Identifier { continue; }
        let x = assignment_field(checker, source, a, current);
        if x.array || x.types == TYPE_UNKNOWN || (x.types & ~allowed) != 0 { continue; }
        let name = object_member_name(source, field.token);
        let start, end = own_property_annotation(checker, source, name, b.fields.start, b.fields.end);
        if start >= end || checker.type_members[start - 1].object_accessor != 0 { continue; }
        let y = assignment_field(checker, source, b, start - 1);
        if y.array || y.types == TYPE_UNKNOWN || (y.types & ~allowed) != 0 || (x.types & y.types) != 0 { continue; }
        var left = Diagnostics {};
        var right = Diagnostics {};
        if !append_assignment_record(checker, source, a, left) ||
           !append_assignment_record(checker, source, b, right) { return false; }
        return report_operand_comparison(checker, source, path, expression, equality, left.text, right.text);
    }
    return false;
}

fn compare_indexed_objects(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                           expression: const Expression&, equality: bool) -> bool {
    if owner < 0 { return false; }
    let a, a_key, lhs = comparison_index_value(checker, source, owner, expression.left);
    if a < 0 { return false; }
    let b, b_key, rhs = comparison_index_value(checker, source, owner, expression.right);
    if b < 0 || a == b { return false; }
    let x = primitive_type(source, checker.type_members[a].token);
    let y = primitive_type(source, checker.type_members[b].token);
    if x == TYPE_UNKNOWN && y == TYPE_UNKNOWN {
        let first, _ = class_annotation_origin(checker, source, a, a + 1);
        let second, _ = class_annotation_origin(checker, source, b, b + 1);
        if first == second || comparison_class(checker, source, first, Span { start: a, end: a + 1 }) < 0 ||
           comparison_class(checker, source, second, Span { start: b, end: b + 1 }) < 0 ||
           !incompatible_instance(checker, source, first, second) ||
           !incompatible_instance(checker, source, second, first) { return false; }
    } else {
        let allowed = TYPE_NUMBER | TYPE_BOOLEAN | TYPE_STRING | TYPE_BIGINT |
                      (if checker.strict_null_checks { TYPE_NULLISH } else { TYPE_UNKNOWN });
        if x == TYPE_UNKNOWN || y == TYPE_UNKNOWN || x == y || ((x | y) & ~allowed) != 0 { return false; }
    }
    var left = Diagnostics {};
    var right = Diagnostics {};
    if !append_index_operand(checker, source, lhs, a_key, left) ||
       !append_index_operand(checker, source, rhs, b_key, right) { return false; }
    return report_operand_comparison(checker, source, path, expression, equality, left.text, right.text);
}

// A single construct signature prints as a function type. A method
// retains its name and the surrounding object type.
fn comparison_signature(checker: Checker&, source: const u8[:], owner: i64, input: i64) -> CallableAnnotation, i64 {
    let span = declared_comparison_operand(checker, source, owner, input);
    let nodes = checker.type_members;
    let first = span.start + 1;
    if first >= span.end || nodes[span.start].kind != TypeSyntaxKind.Object ||
       nodes[span.start].base_end != span.end || nodes[first].end != span.end { return CallableAnnotation {}, -1; }
    let field .= nodes[first];
    let method = field.kind == TypeSyntaxKind.ObjectProperty;
    if method && (field.optional || field.token.kind != TokenKind.Identifier ||
       !scan_spells(source, field.token.end, "(")) { return CallableAnnotation {}, -1; }
    let start = if method { first + 1 } else { first };
    if start >= span.end || nodes[start].kind != TypeSyntaxKind.Function { return CallableAnnotation {}, -1; }
    let signature, construct, abstract_input = assignment_signature(checker, source, Span { start: start, end: span.end });
    if construct == method || abstract_input || !signature_atom(checker, signature.returns) {
        return CallableAnnotation {}, -1;
    }
    return signature, if method { first } else { -1 };
}

fn incompatible_signature_atom(checker: Checker&, source: const u8[:], a: i64, b: i64) -> bool {
    let left = Span { start: a, end: a + 1 };
    let right = Span { start: b, end: b + 1 };
    let x = primitive_type(source, checker.type_members[a].token);
    let y = primitive_type(source, checker.type_members[b].token);
    if x == y && x != TYPE_UNKNOWN { return false; }
    if ((x | y) & ~(TYPE_STRING | TYPE_NUMBER | TYPE_BOOLEAN | TYPE_BIGINT)) != 0 { return false; }
    if x != TYPE_UNKNOWN { return y != TYPE_UNKNOWN || primitive_missing_class_field(checker, source, right, x); }
    if y != TYPE_UNKNOWN { return primitive_missing_class_field(checker, source, left, y); }
    // Rest parameters compare their element names. The full annotation
    // extends past the atom to include the array suffix.
    if !signature_atom(checker, left) || !signature_atom(checker, right) { return false; }
    let actual, _ = named_annotation_origin(checker, source, a, checker.type_members[a]);
    let required, _ = named_annotation_origin(checker, source, b, checker.type_members[b]);
    return actual != required && comparison_class(checker, source, actual, left) >= 0 &&
           comparison_class(checker, source, required, right) >= 0 && incompatible_instance(checker, source, actual, required);
}

// Check each direction separately. Methods are bivariant in each
// parameter, while strict construct signatures reverse all parameters
// together. Both optional inputs can share undefined under strict null checks.
fn incompatible_signature(checker: Checker&, source: const u8[:], a: CallableAnnotation, b: CallableAnnotation,
                          method: bool) -> bool {
    let nodes = checker.type_members;
    if incompatible_signature_atom(checker, source, a.returns.start, b.returns.start) { return true; }
    var i = a.parameters.start;
    var j = b.parameters.start;
    while i < a.parameters.end && j < b.parameters.end {
        let x .= nodes[i];
        let y .= nodes[j];
        if x.rest != y.rest || x.end != i + (if x.rest { 3 } else { 2 }) ||
           y.end != j + (if y.rest { 3 } else { 2 }) { return false; }
        if !(checker.strict_null_checks && x.optional && y.optional) &&
           incompatible_signature_atom(checker, source, j + 1, i + 1) &&
           ((!method && checker.strict_function_types) || incompatible_signature_atom(checker, source, i + 1, j + 1)) {
            return true;
        }
        i = x.end;
        j = y.end;
    }
    return false;
}

fn append_comparison_signature(checker: Checker&, source: const u8[:], signature: CallableAnnotation,
                               method: i64, display: Diagnostics&) -> bool {
    if method < 0 { display.text.append("new "); }
    else {
        display.text.append("{ ");
        append_token(source, checker.type_members[method].token, display.text);
    }
    let _, size = append_simple_signature(checker, source, signature, display, method >= 0, true,
                                           SignatureScope {}, false, false, true);
    if method >= 0 { display.text.append("; }"); }
    return size >= 0;
}

fn compare_object_signatures(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                             expression: const Expression&, equality: bool) -> bool {
    if owner < 0 { return false; }
    let a, first = comparison_signature(checker, source, owner, expression.left);
    if a.returns.start >= a.returns.end { return false; }
    let b, second = comparison_signature(checker, source, owner, expression.right);
    if b.returns.start >= b.returns.end { return false; }
    let method = first >= 0;
    let same = if method { second >= 0 && spells(source, checker.type_members[first].token,
                            object_member_name(source, checker.type_members[second].token)) } else { second < 0 };
    // A differently named method can still be supplied by a prototype.
    if !same {
        if first >= 0 {
            let name = object_member_name(source, checker.type_members[first].token);
            if object_prototype_property(name) || (second < 0 && function_object_property(name)) { return false; }
        }
        if second >= 0 {
            let name = object_member_name(source, checker.type_members[second].token);
            if object_prototype_property(name) || (first < 0 && function_object_property(name)) { return false; }
        }
    }
    if same && (!incompatible_signature(checker, source, a, b, method) ||
                 !incompatible_signature(checker, source, b, a, method)) { return false; }
    var left = Diagnostics {};
    var right = Diagnostics {};
    if !append_comparison_signature(checker, source, a, first, left) ||
       !append_comparison_signature(checker, source, b, second, right) { return false; }
    return report_operand_comparison(checker, source, path, expression, equality, left.text, right.text);
}

fn compare_relational_values(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                             expression: const Expression&, left: u8, right: u8) -> bool {
    let operator = object_member_name(source, expression.token);
    if owner < 0 || (operator != "<" && operator != ">" && operator != "<=" && operator != ">=") { return false; }
    let expressions = checker.expressions;
    let lhs = ungroup(expressions, expression.left);
    let rhs = ungroup(expressions, expression.right);
    if (left == TYPE_UNKNOWN && expressions[lhs].kind != ExpressionKind.Leaf) ||
       (right == TYPE_UNKNOWN && expressions[rhs].kind != ExpressionKind.Leaf) { return false; }
    let a = if left == TYPE_UNKNOWN { class_value_origin(checker, source, expressions, owner, lhs) } else { -1 };
    let b = if right == TYPE_UNKNOWN { class_value_origin(checker, source, expressions, owner, rhs) } else { -1 };
    let limit = checker.declaration_base + checker.declarations.len;
    if a < 0 && b < 0 && left == TYPE_UNKNOWN && right == TYPE_UNKNOWN {
        return compare_class_instances(checker, source, path, owner, expression, false) ||
               compare_indexed_objects(checker, source, path, owner, expression, false) ||
               compare_generic_records(checker, source, path, owner, expression, false) ||
               compare_object_signatures(checker, source, path, owner, expression, false);
    }
    if (a >= 0 && (a < checker.declaration_base || a >= limit)) ||
       (b >= 0 && (b < checker.declaration_base || b >= limit)) { return false; }
    if a >= 0 && b >= 0 && (a == b || !incompatible_class_value(checker, source, a, b) ||
                            !incompatible_class_value(checker, source, b, a)) { return false; }
    var x = Diagnostics {};
    var y = Diagnostics {};
    if !relational_operand(checker, source, owner, lhs, left, a, x) ||
       !relational_operand(checker, source, owner, rhs, right, b, y) { return false; }
    seek_diagnostic(checker, source, expression_start(checker.expressions, expression.left));
    report_incompatible_operator(checker.diagnostics, path, checker.position, operator, x.text, y.text);
    checker.failed = true;
    return true;
}

fn compare_class_values(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                        expression: const Expression&) {
    let expressions = checker.expressions;
    let left = ungroup(expressions, expression.left);
    let right = ungroup(expressions, expression.right);
    if expressions[left].kind != ExpressionKind.Leaf || expressions[right].kind != ExpressionKind.Leaf { return; }
    let a = class_value_origin(checker, source, expressions, owner, left);
    let limit = checker.declaration_base + checker.declarations.len;
    if a < checker.declaration_base || a >= limit { return; }
    let b = class_value_origin(checker, source, expressions, owner, right);
    if b == a || b < checker.declaration_base || b >= limit { return; }
    let first .= checker.all_declarations[a];
    let second .= checker.all_declarations[b];
    if first.generic_count != 0 || second.generic_count != 0 || first.namespace_owner >= 0 || second.namespace_owner >= 0 ||
       get(checker.namespace_declarations, source[first.name.start..first.name.end]) != null ||
       get(checker.namespace_declarations, source[second.name.start..second.name.end]) != null { return; }
    if !incompatible_class_value(checker, source, a, b) || !incompatible_class_value(checker, source, b, a) { return; }
    var x = Diagnostics {};
    var y = Diagnostics {};
    x.text.append("typeof ");
    y.text.append("typeof ");
    append_token(source, first.name, x.text);
    append_token(source, second.name, y.text);
    seek_diagnostic(checker, source, expression_start(expressions, expression.left));
    report_disjoint_comparison(checker.diagnostics, path, checker.position, x.text, y.text);
    checker.failed = true;
}

let TYPEOF_RESULT = "\"bigint\" | \"boolean\" | \"function\" | \"number\" | \"object\" | \"string\" | \"symbol\" | \"undefined\"";

fn invalid_typeof_tag(source: const u8[:], token: Token) -> bool {
    if token.kind != TokenKind.String || !plain_discriminant_literal(source, token) { return false; }
    let name = object_member_name(source, token);
    return typeof_mask(source, token) == TYPE_UNKNOWN && name != "symbol" && name != "function";
}

// A const assertion or Object.freeze retains the property's literal even
// when the ordinary member lookup only carries its primitive type.
fn frozen_comparison_literal(checker: Checker&, source: const u8[:], owner: i64,
                             input: i64, other: i64, display: Diagnostics&) -> bool {
    if owner < 0 { return false; }
    let expressions = checker.expressions;
    let literal .= expressions[ungroup(expressions, other)];
    if literal.kind != ExpressionKind.Leaf { return false; }
    let kind = literal_type(source, literal.token);
    if kind != TYPE_BOOLEAN && kind != TYPE_STRING && kind != TYPE_NUMBER { return false; }
    let initial = frozen_property_initializer(checker, source, owner, input, true);
    if initial < 0 { return false; }
    let value .= expressions[ungroup(expressions, initial)];
    return value.kind == ExpressionKind.Leaf && literal_type(source, value.token) == kind &&
           comparison_token(source, value.token, display);
}

fn check_equality_overlap(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                          expression: const Expression&, lhs: u8, rhs: u8) {
    if lhs == TYPE_STRING && rhs == TYPE_STRING {
        let expressions = checker.expressions;
        let a .= expressions[ungroup(expressions, expression.left)];
        let b .= expressions[ungroup(expressions, expression.right)];
        let reverse = b.kind == ExpressionKind.Unary;
        let query = if reverse { b } else { a };
        let literal = if reverse { a } else { b };
        if query.kind == ExpressionKind.Unary && spells(source, query.token, "typeof") &&
           literal.kind == ExpressionKind.Leaf && invalid_typeof_tag(source, literal.token) {
            var display = Diagnostics {};
            if !assignment_literal_text(source, literal.token, display) { return; }
            seek_diagnostic(checker, source, expression_start(expressions, expression.left));
            report_disjoint_comparison(checker.diagnostics, path, checker.position,
                if reverse { display.text } else { TYPEOF_RESULT }, if reverse { TYPEOF_RESULT } else { display.text });
            checker.failed = true;
            return;
        }
    }
    if fresh_reference_operand(checker.expressions[expression.left]) ||
       fresh_reference_operand(checker.expressions[expression.right]) {
        seek_diagnostic(checker, source, expression_start(checker.expressions, expression.left));
        report_reference_equality(checker.diagnostics, path, checker.position, source[expression.token.start] == '!');
        checker.failed = true;
    }
    let left = operand_types(lhs, checker.strict_null_checks);
    let right = operand_types(rhs, checker.strict_null_checks);
    let allowed = TYPE_NUMBER | TYPE_BOOLEAN | TYPE_STRING | TYPE_BIGINT | TYPE_VOID;
    // undefined is assignable to void even though their primitive masks differ.
    if ((left & TYPE_VOID) != 0 && (right & TYPE_UNDEFINED) != 0) ||
       ((right & TYPE_VOID) != 0 && (left & TYPE_UNDEFINED) != 0) { return; }
    if checker.has_enum_bindings && left != TYPE_UNKNOWN && right != TYPE_UNKNOWN &&
       ((left | right) & ~allowed) == 0 && compare_enum_operands(checker, source, path, owner, expression, left, right) { return; }
    if (left & allowed) != 0 && (right & allowed) != 0 && (left & right) == 0 &&
       ((left | right) & ~(allowed | TYPE_NULLISH)) == 0 {
        incompatible_operands(checker, source, path, owner, expression, left, right, true);
        return;
    }
    if left == TYPE_UNKNOWN && right == TYPE_UNKNOWN {
        if compare_indexed_objects(checker, source, path, owner, expression, true) ||
           compare_generic_records(checker, source, path, owner, expression, true) ||
           compare_interface_intersections(checker, source, path, owner, expression) ||
           compare_object_signatures(checker, source, path, owner, expression, true) { return; }
        if checker.has_class_binding && !compare_class_instances(checker, source, path, owner, expression, true) {
            compare_class_values(checker, source, path, owner, expression);
        }
        return;
    }
    if ((left | right) & ~allowed) != 0 { return; }
    let mixed = (left != 0 && (left & (left - 1)) != 0) || (right != 0 && (right & (right - 1)) != 0);
    if mixed && (left & right) == 0 { return; }
    let a_type = comparison_annotation(checker, source, owner, expression.left, expression.right);
    let b_type = comparison_annotation(checker, source, owner, expression.right, expression.left);
    var a = Diagnostics {};
    var b = Diagnostics {};
    let left_known = comparison_literal(checker, source, owner, expression.left, a_type, a) ||
                     frozen_comparison_literal(checker, source, owner, expression.left, expression.right, a);
    let right_known = comparison_literal(checker, source, owner, expression.right, b_type, b) ||
                      frozen_comparison_literal(checker, source, owner, expression.right, expression.left, b);
    if !left_known && !right_known {
        if left == TYPE_UNKNOWN && right != TYPE_STRING {
            if !disjoint_record_union(checker, source, owner, expression.left, a_type, b, right, a) { return; }
        } else if right == TYPE_UNKNOWN && left != TYPE_STRING {
            if !disjoint_record_union(checker, source, owner, expression.right, b_type, a, left, b) { return; }
        } else { return; }
    } else if mixed {
        if !left_known && !disjoint_mixed_union(checker, source, owner, ungroup(checker.expressions, expression.left),
                                                a_type, b.text, right, a) { return; }
        if !right_known && !disjoint_mixed_union(checker, source, owner, ungroup(checker.expressions, expression.right),
                                                 b_type, a.text, left, b) { return; }
    } else {
        if !left_known && !disjoint_literal_union(checker, source, owner, expression.left, expression.right, a_type, b_type, a) &&
           !disjoint_record_union(checker, source, owner, expression.left, a_type, b, right, a) { return; }
        if !right_known && !disjoint_literal_union(checker, source, owner, expression.right, expression.left, b_type, a_type, b) &&
           !disjoint_record_union(checker, source, owner, expression.right, b_type, a, left, b) { return; }
    }
    if a.text == b.text { return; }
    seek_diagnostic(checker, source, expression_start(checker.expressions, expression.left));
    report_disjoint_comparison(checker.diagnostics, path, checker.position, a.text, b.text);
    checker.failed = true;
}

// Broad constituents absorb matching literals before the remaining
// alternatives are formatted for a case label or equality comparison.
fn disjoint_mixed_union(checker: Checker&, source: const u8[:], owner: i64, input: i64, annotation: Span,
                         value: const u8[:], actual: u8, display: Diagnostics&) -> bool {
    if annotation.start < 0 || annotation.start >= annotation.end { return false; }
    let span = contextual_type_span(checker, source, annotation.start, annotation.end);
    let slot = saved_flow_slot(checker, source, checker.declarations[owner], checker.expressions, input);
    let flow = if slot < 0 { -1 } else { flow_at(checker, slot, input).value };
    var primitives = TYPE_UNKNOWN;
    var nullable = TYPE_UNKNOWN;
    var literals: Token[>..<] = [];
    var booleans = 0;
    var narrowed = false;
    for i in span.start..span.end {
        let part .= checker.type_members[i];
        if part.kind != TypeSyntaxKind.Name || part.keyof || part.intersection || part.end != i + 1 { return false; }
        let kind = primitive_type(source, part.token);
        if kind != TYPE_UNKNOWN {
            if (kind & actual) != 0 { return false; }
            primitives |= kind & ~TYPE_NULLISH;
            if checker.strict_null_checks { nullable |= kind & TYPE_NULLISH; }
            continue;
        }
        if comparison_excluded(checker, source, flow, part.token) { narrowed = true; continue; }
        var literal = Diagnostics {};
        if !comparison_token(source, part.token, literal) || literal.text == value { return false; }
        if spells(source, part.token, "true") { booleans |= 1; }
        if spells(source, part.token, "false") { booleans |= 2; }
        literals.push(part.token);
    }
    if booleans == 3 { primitives |= TYPE_BOOLEAN; }
    sort(literals) { a, b =>
        if a.kind != b.kind { literal_type(source, a) < literal_type(source, b) }
        else if a.kind == TokenKind.Number { read_enum_number(source, a).number < read_enum_number(source, b).number }
        else { compare(object_member_name(source, a), object_member_name(source, b)) < 0 }
    }
    var options = Diagnostics {};
    var count = 0;
    for i in literals.len {
        let token = literals[i];
        if (literal_type(source, token) & primitives) != 0 ||
           (i > 0 && discriminant_literal_equal(source, token, literals[i - 1])) { continue; }
        if count > 0 { options.text.append(" | "); }
        if !comparison_token(source, token, options) { return false; }
        count += 1;
    }
    let multiple = (primitives != 0 && (primitives & (primitives - 1)) != 0) ||
                   (primitives == TYPE_BOOLEAN && nullable != 0) || count > 1 || (count > 0 && primitives != 0);
    if count == 0 {
        if nullable == 0 && (primitives & TYPE_BOOLEAN) == 0 { return false; }
        if !multiple && primitives != 0 { return false; }
    }
    if !narrowed && multiple && annotation.end == annotation.start + 1 && span.end > span.start + 1 {
        append_token(source, checker.type_members[annotation.start].token, display.text);
        return true;
    }
    append_type(display, primitives & ~TYPE_BOOLEAN);
    if count > 0 {
        if display.text.len > 0 { display.text.append(" | "); }
        display.text.append(options.text);
    }
    let trailing = (primitives & TYPE_BOOLEAN) | (if multiple || (count == 0 && primitives == 0) { nullable } else { TYPE_UNKNOWN });
    if trailing != TYPE_UNKNOWN {
        if display.text.len > 0 { display.text.append(" | "); }
        append_type(display, trailing);
    }
    return true;
}

fn switch_literal(checker: Checker&, source: const u8[:], owner: i64, input: i64, annotation: Span,
                  display: Diagnostics&) -> bool {
    let node .= checker.expressions[ungroup(checker.expressions, input)];
    if node.kind == ExpressionKind.Unary && spells(source, node.token, "-") {
        let operand .= checker.expressions[ungroup(checker.expressions, node.left)];
        if operand.kind != ExpressionKind.Leaf || operand.token.kind != TokenKind.Number { return false; }
        let number = read_enum_number(source, operand.token);
        if !number.known { return false; }
        emit_enum_number(-number.number, display.text);
        return true;
    }
    return comparison_literal(checker, source, owner, input, annotation, display);
}

fn remaining_enum_cases(checker: Checker&, source: const u8[:], expressions: const Expression[:],
                        statement: const Statement&) -> i64, u8 {
    if !checker.has_enum_bindings || checker.type_owner < 0 { return -1, 0; }
    let target = ungroup(expressions, statement.expression);
    if expressions[target].kind != ExpressionKind.Leaf || expressions[target].token.kind != TokenKind.Identifier { return -1, 0; }
    let annotation = literal_reference_annotation(checker, source, checker.type_owner, target);
    let span = contextual_type_span(checker, source, annotation.start, annotation.end);
    let part = nonnull_union_constituent(checker, source, span);
    let expected = enum_annotation_reference(checker, source, if part.start < part.end { part } else { annotation });
    let definition = get(checker.enum_definitions, expected.origin);
    if definition == null || definition.members.end <= definition.members.start ||
       definition.members.end - definition.members.start > 63 { return -1, 0; }
    var nullish: u8 = 0;
    if checker.strict_null_checks {
        nullish = annotation_nullish_type(checker, source, span.start, span.end);
        let slot = flow_slot(checker, source, checker.declarations[checker.type_owner], expressions, target) - checker.locals.len;
        if slot >= 0 && slot < checker.parameters.len && checker.parameters[slot].optional { nullish |= TYPE_UNDEFINED; }
    }
    var remaining = 0;
    for i in definition.members.start..definition.members.end {
        if accepts_enum_member(checker, source, expected, i) {
            remaining |= (1 as i64) << (i - definition.members.start);
        }
    }
    var clause = statement.child;
    while clause >= 0 {
        let branch .= checker.statements[clause];
        clause = branch.next;
        if branch.expression < 0 { continue; }
        let label = ungroup(expressions, branch.expression);
        if expressions[label].kind == ExpressionKind.Leaf {
            if spells(source, expressions[label].token, "null") { nullish &= ~TYPE_NULL; }
            if undefined_guard(checker, source, checker.declarations[checker.type_owner], expressions, label) { nullish &= ~TYPE_UNDEFINED; }
        }
        if expressions[label].kind != ExpressionKind.Property && expressions[label].kind != ExpressionKind.Element { continue; }
        let item = enum_member_reference(checker, source, expressions, checker.type_owner, label);
        if !item.found || item.reverse || item.origin != expected.origin { continue; }
        for i in definition.members.start..definition.members.end {
            let value = checker.enum_values[i].value;
            if item.member == i || (value.known && item.value.known && equal_enum_constants(checker, value, item.value)) {
                remaining &= ~((1 as i64) << (i - definition.members.start));
            }
        }
    }
    return remaining, nullish;
}

fn narrow_enum_remainder(checker: Checker&, source: const u8[:], function: const Declaration&,
                         expressions: const Expression[:], target: i64, remaining: i64, nullish: u8) {
    if checker.flow_facts.len == 0 { return; }
    let slot = flow_slot(checker, source, function, expressions, target);
    if slot < 0 { return; }
    var fact = checker.flow_facts[slot];
    let index = checker.flow_values.len;
    let mask = if remaining != 0 { (TYPE_ALL & ~TYPE_NULLISH) | nullish }
               else if nullish != 0 { nullish } else { TYPE_NEVER };
    checker.flow_values.push(FlowValue { kind: FlowValueKind.Narrow, left: fact.value,
        enum_remaining: remaining, mask: mask });
    fact.value = index;
    write_flow(checker, slot, fact);
}

// Collect the possible string values of a case expression. Commas discard
// their left side, while logical operators retain only short-circuit values.
recursive fn case_strings(checker: Checker&, source: const u8[:], owner: i64, input: i64,
                          literals: Token[>..<]&, depth: i64 = 0) -> bool {
    if input < 0 || depth >= 32 { return false; }
    let index = ungroup(checker.expressions, input);
    let value .= checker.expressions[index];
    if value.kind == ExpressionKind.Conditional {
        return case_strings(checker, source, owner, value.right, literals, depth + 1) &&
               case_strings(checker, source, owner, value.alternate, literals, depth + 1);
    }
    if value.kind == ExpressionKind.Binary {
        if spells(source, value.token, ",") { return case_strings(checker, source, owner, value.right, literals, depth + 1); }
        let operator = logical_operator(source, value.token);
        if operator != LogicalOperator.Or && operator != LogicalOperator.And { return false; }
        let start = literals.len;
        if !case_strings(checker, source, owner, value.left, literals, depth + 1) { return false; }
        var keep = start;
        for i in start..literals.len {
            if (literals[i].end > literals[i].start + 2) == (operator == LogicalOperator.Or) {
                literals[keep] = literals[i];
                keep += 1;
            }
        }
        if keep == literals.len { return true; }
        while literals.len > keep { literals.pop(); }
        return case_strings(checker, source, owner, value.right, literals, depth + 1);
    }
    if value.kind != ExpressionKind.Leaf { return false; }
    var token = value.token;
    if token.kind == TokenKind.Identifier {
        let annotation = literal_reference_annotation(checker, source, owner, index);
        if !signature_atom(checker, annotation) { return false; }
        token = checker.type_members[annotation.start].token;
    }
    if token.kind != TokenKind.String || !plain_discriminant_literal(source, token) { return false; }
    literals.push(token);
    return true;
}

// Recover a tag fixed by a preceding object assignment. Other writes may
// select only part of the union, so do not fall back to the declared type.
fn assigned_switch_tag(checker: Checker&, source: const u8[:], owner: i64, receiver: i64,
                       key: const u8[:]) -> bool, Token {
    let empty = Token { kind: TokenKind.End, start: 0, end: 0, line_break: false };
    let expressions = checker.expressions;
    let slot = saved_flow_slot(checker, source, checker.declarations[owner], expressions, receiver);
    if slot < 0 { return true, empty; }
    var at = flow_at(checker, slot, receiver).value;
    while at >= 0 {
        let flow .= checker.flow_values[at];
        if flow.kind == FlowValueKind.MemberNarrow || (flow.kind == FlowValueKind.Narrow && !flow.structural) {
            at = flow.left;
            continue;
        }
        if flow.kind != FlowValueKind.Assignment || flow.left < 0 || flow.operator != '=' { return false, empty; }
        let value .= expressions[ungroup(expressions, flow.left)];
        if value.kind != ExpressionKind.Object { return false, empty; }
        let field = object_literal_property(source, expressions, value.left, key);
        if field < 0 { return false, empty; }
        let tag .= expressions[ungroup(expressions, field)];
        return tag.kind == ExpressionKind.Leaf && tag.token.kind == TokenKind.String &&
               plain_discriminant_literal(source, tag.token), tag.token;
    }
    return true, empty;
}

// A case can refer to the object being switched on through a discriminant.
// Read its declared variants directly so resolving the case does not feed
// back into the switch's own narrowing.
fn check_discriminant_case(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                           access: const Expression&, label: i64) {
    let expressions = checker.expressions;
    let receiver = ungroup(expressions, access.left);
    if owner < 0 || access.optional || expressions[receiver].kind != ExpressionKind.Leaf ||
       !same_key_reference(source, expressions, receiver, label) { return; }
    let annotation = literal_reference_annotation(checker, source, owner, receiver);
    let nodes = checker.type_members;
    if annotation.start >= annotation.end || nodes[annotation.start].kind != TypeSyntaxKind.Object { return; }
    let key = object_member_name(source, access.token);
    let known, assigned = assigned_switch_tag(checker, source, owner, receiver, key);
    if !known { return; }
    let discriminant = flow_discriminant_for_expression(checker, source, checker.declarations[owner], expressions, receiver);
    var tags: Token[>..<] = [];
    var supplied = Diagnostics {};
    var last = 0;
    var index = annotation.start;
    while index < annotation.end {
        let variant .= nodes[index];
        if variant.kind != TypeSyntaxKind.Object || variant.keyof || variant.intersection ||
           variant.end != variant.base_end { return; }
        let fields = Span { start: index + 1, end: variant.end };
        index = variant.end;
        let first, end = own_property_annotation(checker, source, key, fields.start, fields.end);
        let tag = Span { start: first, end: end };
        if !signature_atom(checker, tag) || nodes[first - 1].optional || nodes[first].token.kind != TokenKind.String ||
           !plain_discriminant_literal(source, nodes[first].token) { return; }
        if assigned.kind == TokenKind.String && !discriminant_literal_equal(source, assigned, nodes[first].token) { continue; }
        if discriminant >= 0 {
            let filter .= checker.flow_discriminants[discriminant];
            if filter.property_presence || filter.previous_conjunction >= 0 ||
               object_member_name(source, filter.key) != key { return; }
            if !matches_discriminant(checker, source, tag, filter) { continue; }
        }
        if tags.len > 0 { supplied.text.append(" | "); }
        last = supplied.text.len;
        if !append_jsx_object_annotation(checker, source, checker.declarations, fields, supplied, 12) { return; }
        tags.push(nodes[first].token);
    }
    var expected = Diagnostics {};
    if tags.len == 0 || !append_sorted_string_literals(source, tags, expected) { return; }
    let detail = if tags.len > 1 { supplied.text[last..] } else { "" };
    seek_diagnostic(checker, source, expression_start(expressions, label));
    report_incomparable_case(checker.diagnostics, path, checker.position, supplied.text, expected.text, detail);
    checker.failed = true;
}

// A fresh object literal in a case label is checked against the switch
// expression. Spread properties are not excess keys of the literal itself.
fn check_class_literal_case(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                           input: i64, first: i64) {
    let expressions = checker.expressions;
    let value .= expressions[input];
    var origin = -1;
    if value.kind == ExpressionKind.Call && value.construct {
        origin = class_value_origin(checker, source, expressions, owner, value.left);
    } else if value.kind == ExpressionKind.Leaf && value.token.kind == TokenKind.Identifier {
        let slot = saved_flow_slot(checker, source, checker.declarations[owner], expressions, input);
        if !uses_declared_operand_type(checker, slot, input) { return; }
        let start, end, _ = expression_annotation(checker, source, checker.declarations, expressions, owner, input);
        if start >= end { return; }
        let declared, _ = class_annotation_origin(checker, source, start, end);
        origin = declared;
    }
    let fields = literal_class_shape(checker, source, origin, false);
    if fields.start >= fields.end { return; }
    let target = checker.all_declarations[origin].name;
    var next = first;
    while next >= 0 {
        let member .= expressions[next];
        next = member.right;
        if spells(source, member.token, "...") { continue; }
        if member.alternate >= 0 { return; }
        let key = member.token;
        let known, closest, _ = match_literal_class_key(checker, source, fields, object_member_name(source, key));
        if known { continue; }
        seek_diagnostic(checker, source, key.start);
        report_excess_property(checker.diagnostics, path, checker.position, source[key.start..key.end],
                               source[target.start..target.end], closest);
        checker.failed = true;
        return;
    }
}

fn check_switch_case(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                     input: i64, label: i64, target: u8, actual: u8) {
    let expressions = checker.expressions;
    let value .= expressions[ungroup(expressions, input)];
    if value.kind == ExpressionKind.Property {
        check_discriminant_case(checker, source, path, owner, value, label);
        return;
    }
    let branch .= expressions[ungroup(expressions, label)];
    if branch.kind == ExpressionKind.Object {
        check_class_literal_case(checker, source, path, owner, ungroup(expressions, input), branch.left);
        return;
    }
    if value.kind != ExpressionKind.Leaf && value.kind != ExpressionKind.Template && value.kind != ExpressionKind.Unary { return; }
    let allowed = TYPE_NUMBER | TYPE_BIGINT | TYPE_BOOLEAN | TYPE_STRING;
    if ((target | actual) & ~(allowed | TYPE_NULLISH)) != 0 { return; }
    let left = target & allowed;
    let right = actual & allowed;
    if actual != TYPE_UNKNOWN && right == TYPE_UNKNOWN { return; }
    let constructor = right == TYPE_UNKNOWN && branch.kind == ExpressionKind.Leaf &&
                      class_value_origin(checker, source, expressions, owner, label) >= 0;
    if right == TYPE_UNKNOWN && !constructor { return; }
    let empty = Span { start: 0, end: 0 };
    var annotation = empty;
    if value.kind == ExpressionKind.Leaf && value.token.kind == TokenKind.Identifier {
        let first, last, _ = expression_annotation(checker, source, checker.declarations, expressions, owner, input);
        annotation = Span { start: first, end: last };
    }
    var expected = Diagnostics {};
    var supplied = Diagnostics {};
    if checker.has_enum_bindings && annotation.start < annotation.end &&
       (branch.kind == ExpressionKind.Property || branch.kind == ExpressionKind.Element) {
        let subject = enum_annotation_reference(checker, source, annotation);
        let item = enum_member_reference(checker, source, expressions, owner, ungroup(expressions, label));
        let definition = get(checker.enum_definitions, subject.origin);
        if definition != null && item.found && !item.reverse && item.origin == subject.origin {
            if accepts_enum_member(checker, source, subject, item.member) { return; }
            if subject.found { append_enum_choice(checker, definition, subject.member, expected.text); }
            else { append_enum_union(checker, source, definition, subject, expected.text); }
            append_enum_choice(checker, definition, item.member, supplied.text);
            seek_diagnostic(checker, source, expression_start(expressions, label));
            report_incomparable_case(checker.diagnostics, path, checker.position, supplied.text, expected.text);
            checker.failed = true;
            return;
        }
    }
    let fixed = switch_literal(checker, source, owner, input, annotation, expected);
    var literal = switch_literal(checker, source, owner, label, empty, supplied);
    var detail = Diagnostics {};
    if !literal && left == TYPE_STRING && right == TYPE_STRING {
        var strings: Token[>..<] = [];
        if !case_strings(checker, source, owner, label, strings) || strings.len == 0 { return; }
        if !append_sorted_string_literals(source, strings, supplied) { return; }
        literal = true;
        if !discriminant_literal_equal(source, strings[0], strings[strings.len - 1]) {
            if !fixed { return; }
            for token in strings {
                var member = Diagnostics {};
                if !comparison_token(source, token, member) || member.text == expected.text { return; }
            }
            comparison_token(source, strings[strings.len - 1], detail);
        }
    }
    if constructor {
        if !fixed { return; }
        supplied.text.append("typeof ");
        append_token(source, branch.token, supplied.text);
    } else if fixed && literal {
        if expected.text == supplied.text || left == TYPE_UNKNOWN || right == TYPE_UNKNOWN { return; }
    } else if fixed || !literal || !disjoint_mixed_union(checker, source, owner, ungroup(expressions, input),
                                                         annotation, supplied.text, right, expected) {
        if left == TYPE_UNKNOWN || right == TYPE_UNKNOWN || (left & right) != 0 { return; }
        if !fixed { append_type(expected, left); }
        supplied.text.clear();
        append_type(supplied, right);
    }
    seek_diagnostic(checker, source, expression_start(expressions, label));
    let compound = branch.kind == ExpressionKind.Binary || branch.kind == ExpressionKind.Conditional;
    report_incomparable_case(checker.diagnostics, path, checker.position, supplied.text, expected.text, detail.text, compound);
    checker.failed = true;
}
