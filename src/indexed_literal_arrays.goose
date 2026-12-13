// A finite index keeps the selected object keys in their original syntax or
// published alias. Each possible key must lead to an array.
struct LiteralIndex {
    object: i64 = -1,
    frozen: bool = false,
    literal: i64 = -1,
    keys: Span = Span { start: 0, end: 0 },
    published: bool = false,
    object_keys: bool = false,
    rows: bool = false,
    flow: i64 = -1,
    field: Token = Token { kind: TokenKind.End, start: 0, end: 0, line_break: false },
}

fn literal_index(checker: Checker&, source: const u8[:], expressions: const Expression[:], owner: i64,
                 access: const Expression&) -> LiteralIndex {
    if access.kind != ExpressionKind.Element { return LiteralIndex {}; }
    let object, _, frozen = const_literal_source(checker, source, expressions, owner, access.left);
    if expressions[object].kind != ExpressionKind.Object { return LiteralIndex {}; }
    let index = ungroup(expressions, access.right);
    let key .= expressions[index];
    if key.kind == ExpressionKind.Leaf && (key.token.kind == TokenKind.String || key.token.kind == TokenKind.Number) {
        return LiteralIndex { object: object, frozen: frozen, literal: index, keys: Span { start: 0, end: 1 } };
    }
    let slot = if key.kind == ExpressionKind.Leaf && key.token.kind == TokenKind.Identifier {
        saved_flow_slot(checker, source, checker.declarations[owner], expressions, index)
    } else { -1 };
    let flow = if slot >= 0 { flow_at(checker, slot, index).value } else { -1 };
    var current = flow;
    while current >= 0 {
        let fact .= checker.flow_values[current];
        if fact.kind != FlowValueKind.Narrow { break; }
        if fact.included_literal >= 0 {
            return LiteralIndex { object: object, frozen: frozen, literal: fact.included_literal, keys: Span { start: 0, end: 1 } };
        }
        current = fact.left;
    }
    let first, last, _ = expression_annotation(checker, source, checker.declarations, expressions, owner, index);
    let parameter = index_type_parameter(checker, source, first, last);
    let keys = if parameter >= 0 {
        contextual_type_span(checker, source, parameter + 1, checker.type_members[parameter].base_end)
    } else { contextual_type_span(checker, source, first, last) };
    if keys.start >= keys.end { return LiteralIndex {}; }
    let head .= checker.type_members[keys.start];
    if head.kind == TypeSyntaxKind.Query && head.keyof && head.base_end == keys.end && keys.start + 1 == keys.end {
        let name = source[head.token.start..head.token.end];
        let binding = get(checker.symbols, name);
        if binding == null || lexical_value_in_type(checker, source, head.token, name) { return LiteralIndex {}; }
        let declaration .= checker.declarations[binding];
        if declaration.initializer < 0 || declaration.type_start != declaration.type_end ||
           !spells(source, declaration.keyword, "const") { return LiteralIndex {}; }
        let other, _, _ = const_literal_source(checker, source, expressions, binding, declaration.initializer);
        if expressions[other].kind != ExpressionKind.Object || expressions[other].left < 0 { return LiteralIndex {}; }
        return LiteralIndex { object: object, frozen: frozen,
                              keys: Span { start: expressions[other].left, end: expressions.len }, object_keys: true, flow: flow };
    }
    if head.token.kind == TokenKind.String || head.token.kind == TokenKind.Number {
        return LiteralIndex { object: object, frozen: frozen, keys: keys, flow: flow };
    }
    let alias .= imported_named_type(checker, source, keys);
    let literals = get(checker.published_literal_types, alias.origin);
    if literals == null || literals.start >= literals.end || literals.end > checker.published_property_literals.len {
        return LiteralIndex {};
    }
    return LiteralIndex { object: object, frozen: frozen, keys: literals, published: true, flow: flow };
}

// Project a field from every possible row. Keep the row list so a second
// callback can read properties of its elements without choosing a sample row.
fn nested_literal_arrays(checker: Checker&, source: const u8[:], expressions: const Expression[:],
                         owner: i64, receiver: i64) -> LiteralIndex {
    let access .= expressions[receiver];
    let destructured = access.kind == ExpressionKind.Leaf;
    if !destructured && access.kind != ExpressionKind.Property && access.kind != ExpressionKind.Element {
        return LiteralIndex {};
    }
    let base = if destructured { receiver } else { ungroup(expressions, access.left) };
    let target .= expressions[base];
    var field = if destructured { access.token } else { member_key(expressions, receiver, true) };
    if field.kind == TokenKind.End { return LiteralIndex {}; }
    var rows = -1;
    var frozen = false;
    if !destructured && target.kind == ExpressionKind.Element {
        let key .= expressions[ungroup(expressions, target.right)];
        if key.kind != ExpressionKind.Leaf || tuple_index_position(source, key.token) < 0 { return LiteralIndex {}; }
        let array, _, tuple = const_literal_source(checker, source, expressions, owner, target.left);
        if tuple { return LiteralIndex {}; }
        rows = array;
    } else if target.kind == ExpressionKind.Leaf && target.token.kind == TokenKind.Identifier {
        let local = local_reference(checker, base);
        if local >= 0 {
            let binding .= checker.locals[local];
            if destructured || binding.iteration_source < 0 || binding.property_iteration || binding.mutable ||
               binding.binding_root >= 0 || binding.type_start < binding.type_end { return LiteralIndex {}; }
            let array, _, exact = const_literal_source(checker, source, expressions, owner, binding.iteration_source);
            rows = array;
            frozen = exact;
        } else if checker.contextual_row_scopes > 0 {
            let name = source[target.token.start..target.token.end];
            let parameter = arrow_parameter(checker, source, expressions, owner, name);
            if parameter < 0 { return LiteralIndex {}; }
            let formal .= expressions[parameter];
            if formal.kind != ExpressionKind.ArrowParameter || formal.left != formal.alternate ||
               destructured != (formal.binding >= 0) { return LiteralIndex {}; }
            if destructured {
                let entry = direct_object_binding_member(source, expressions, formal.binding, name);
                if entry < 0 { return LiteralIndex {}; }
                field = expressions[entry].token;
            }
            for scope in checker.arrow_scopes {
                let context .= scope.array_context;
                let first = scope.first_parameter;
                if first < 0 || context.literal_rows < 0 { continue; }
                if (parameter == first && context.parameters != 4) ||
                   (parameter == expressions[first].right && (context.parameters == 4 || context.compare_elements)) {
                    rows = context.literal_rows;
                    break;
                }
            }
        }
    }
    if rows < 0 || expressions[rows].kind != ExpressionKind.Array || expressions[rows].left < 0 { return LiteralIndex {}; }
    return LiteralIndex { object: rows, frozen: frozen, keys: Span { start: expressions[rows].left, end: expressions.len },
                          rows: true, field: field };
}

fn receiver_literal_index(checker: Checker&, source: const u8[:], expressions: const Expression[:], owner: i64,
                          receiver: i64) -> LiteralIndex {
    let index, _, _ = const_literal_source(checker, source, expressions, owner, receiver);
    let access .= expressions[index];
    let nested = nested_literal_arrays(checker, source, expressions, owner, index);
    if nested.object >= 0 { return nested; }
    if access.kind != ExpressionKind.Property && access.kind != ExpressionKind.Element { return LiteralIndex {}; }
    let field = member_key(expressions, index, true);
    if field.kind != TokenKind.End {
        let base, _, _ = const_literal_source(checker, source, expressions, owner, access.left);
        if expressions[base].kind == ExpressionKind.Element {
            var selection = literal_index(checker, source, expressions, owner, expressions[base]);
            selection.field = field;
            return selection;
        }
    }
    return literal_index(checker, source, expressions, owner, access);
}

fn next_index_key(expressions: const Expression[:], selection: const LiteralIndex&, cursor: i64&) -> i64 {
    let key = cursor;
    if key < 0 || key >= selection.keys.end { return -1; }
    cursor = if selection.object_keys || selection.rows { expressions[key].right } else { key + 1 };
    return key;
}

// A negative result distinguishes a key excluded by flow (-2) from a missing array (-1).
fn selected_literal_array(checker: Checker&, source: const u8[:], expressions: const Expression[:], owner: i64,
                          selection: const LiteralIndex&, index: i64) -> i64, bool {
    if selection.rows {
        let item .= expressions[index];
        if item.left < 0 || spells(source, item.token, "...") { return -1, false; }
        let row = iteration_expression(expressions, item.left);
        if row.kind != ExpressionKind.Object { return -1, false; }
        let value = object_literal_property(source, expressions, row.left, object_member_name(source, selection.field));
        if value < 0 { return -1, false; }
        let array, named, asserted = const_literal_source(checker, source, expressions, owner, value);
        if expressions[array].kind != ExpressionKind.Array { return -1, false; }
        return array, asserted || (selection.frozen && !named);
    }
    var token: Token;
    if selection.literal >= 0 { token = expressions[selection.literal].token; }
    else if selection.object_keys {
        let entry .= expressions[index];
        if entry.alternate >= 0 || spells(source, entry.token, "...") { return -1, false; }
        token = entry.token;
    } else if selection.published {
        token = checker.published_property_literals[index];
    } else {
        let key .= checker.type_members[index];
        if key.kind != TypeSyntaxKind.Name || key.end != index + 1 || key.intersection || key.keyof { return -1, false; }
        token = key.token;
    }
    if token.kind != TokenKind.String && token.kind != TokenKind.Number &&
       !(selection.object_keys && token.kind == TokenKind.Identifier) { return -1, false; }
    let name = object_member_name(if selection.published { checker.published_sources } else { source }, token);
    var current = selection.flow;
    while current >= 0 {
        let fact .= checker.flow_values[current];
        if fact.kind != FlowValueKind.Narrow { break; }
        if fact.excluded_literal >= 0 {
            let excluded = expressions[fact.excluded_literal].token;
            if (excluded.kind == token.kind || (token.kind == TokenKind.Identifier && excluded.kind == TokenKind.String)) &&
               object_member_name(source, excluded) == name { return -2, false; }
        }
        current = fact.left;
    }
    let value = object_literal_property(source, expressions, expressions[selection.object].left, name);
    if value < 0 { return -1, false; }
    var item, named, asserted = const_literal_source(checker, source, expressions, owner, value);
    var exact = asserted || (selection.frozen && !named);
    if selection.field.kind != TokenKind.End {
        if expressions[item].kind != ExpressionKind.Object { return -1, false; }
        let member = object_literal_property(source, expressions, expressions[item].left, object_member_name(source, selection.field));
        if member < 0 { return -1, false; }
        item, named, asserted = const_literal_source(checker, source, expressions, owner, member);
        exact = asserted || (exact && !named);
    }
    return if expressions[item].kind == ExpressionKind.Array { item } else { -1 }, exact;
}

recursive fn indexed_literal_array_type(checker: Checker&, source: const u8[:], expressions: const Expression[:], owner: i64,
                                        access: const Expression&, field: const Token?, limit: i64) -> bool, u8 {
    var selection = literal_index(checker, source, expressions, owner, access);
    if selection.object < 0 { return false, TYPE_UNKNOWN; }
    if field != null { selection.field = field; }
    return selected_array_type(checker, source, expressions, owner, selection, limit);
}

recursive fn selected_array_type(checker: Checker&, source: const u8[:], expressions: const Expression[:], owner: i64,
                                 selection: const LiteralIndex&, limit: i64) -> bool, u8 {
    var types = TYPE_NEVER;
    var cursor = selection.keys.start;
    loop {
        let index = next_index_key(expressions, selection, cursor);
        if index < 0 { break; }
        let array, _ = selected_literal_array(checker, source, expressions, owner, selection, index);
        if array == -2 { continue; }
        if array < 0 { return false, TYPE_UNKNOWN; }
        let _, element = array_callback_receiver(checker, source, checker.declarations, expressions, owner, array, limit);
        types = union_types(types, element);
    }
    return true, types;
}

fn nested_literal_property(checker: Checker&, source: const u8[:], expressions: const Expression[:],
                           owner: i64, rows: const Expression&, key: const u8[:]) -> u8 {
    var result = TYPE_NEVER;
    var next = rows.left;
    while next >= 0 {
        let entry .= expressions[next];
        if entry.left < 0 || spells(source, entry.token, "...") { return TYPE_UNKNOWN; }
        let row = iteration_expression(expressions, entry.left);
        if row.kind != ExpressionKind.Array { return TYPE_UNKNOWN; }
        var item = row.left;
        while item >= 0 {
            let cell .= expressions[item];
            if cell.left < 0 || spells(source, cell.token, "...") { return TYPE_UNKNOWN; }
            let index = ungroup(expressions, cell.left);
            let init = prior_const_initializer(checker, source, expressions, owner, index, expressions[index].token.start);
            let object = iteration_expression(expressions, if init >= 0 { init } else { index });
            if object.kind != ExpressionKind.Object { return TYPE_UNKNOWN; }
            let types = literal_row_property(source, expressions, object, key);
            if types == TYPE_UNKNOWN { return TYPE_UNKNOWN; }
            result = union_types(result, types);
            item = cell.right;
        }
        next = entry.right;
    }
    return if result == TYPE_NEVER { TYPE_UNKNOWN } else { result };
}

fn literal_row_property(source: const u8[:], expressions: const Expression[:], rows: const Expression&, key: const u8[:]) -> u8 {
    if rows.kind == ExpressionKind.Object {
        let property = object_literal_property(source, expressions, rows.left, key);
        if property < 0 { return TYPE_UNKNOWN; }
        let value = iteration_expression(expressions, property);
        return if value.kind == ExpressionKind.Leaf { literal_type(source, value.token) } else { TYPE_UNKNOWN };
    }
    var next = rows.left;
    if next < 0 { return TYPE_UNKNOWN; }
    var result = TYPE_NEVER;
    while next >= 0 {
        let entry .= expressions[next];
        if entry.left < 0 || spells(source, entry.token, "...") { return TYPE_UNKNOWN; }
        let row = iteration_expression(expressions, entry.left);
        if row.kind != ExpressionKind.Object { return TYPE_UNKNOWN; }
        let property = object_literal_property(source, expressions, row.left, key);
        if property < 0 { return TYPE_UNKNOWN; }
        let value = iteration_expression(expressions, property);
        if value.kind != ExpressionKind.Leaf { return TYPE_UNKNOWN; }
        let types = literal_type(source, value.token);
        if types == TYPE_UNKNOWN { return TYPE_UNKNOWN; }
        result = union_types(result, types);
        next = entry.right;
    }
    return result;
}

fn append_frozen_tuple(source: const u8[:], expressions: const Expression[:], array: const Expression&, display: Diagnostics&) -> bool {
    display.text.append("readonly [");
    var next = array.left;
    while next >= 0 {
        let token = const_tuple_literal(source, expressions, next);
        if token.kind == TokenKind.End { return false; }
        if next != array.left { display.text.append(", "); }
        if token.kind == TokenKind.String {
            if !append_jsx_string_literal(source, token, display) { return false; }
        } else if token.kind == TokenKind.Number {
            let number = read_enum_number(source, token);
            if !number.known { return false; }
            emit_enum_number(number.number, display.text);
        } else { append_token(source, token, display.text); }
        next = expressions[next].right;
    }
    display.text.push(']');
    return true;
}

fn indexed_readonly_array(checker: Checker&, source: const u8[:], expressions: const Expression[:], owner: i64,
                          receiver: i64) -> LiteralIndex {
    let selection = receiver_literal_index(checker, source, expressions, owner, receiver);
    var readonly = false;
    var cursor = selection.keys.start;
    loop {
        let key = next_index_key(expressions, selection, cursor);
        if key < 0 { break; }
        let array, exact = selected_literal_array(checker, source, expressions, owner, selection, key);
        if array == -2 { continue; }
        if array < 0 { return LiteralIndex {}; }
        readonly = readonly || exact;
    }
    return if readonly { selection } else { LiteralIndex {} };
}

fn report_indexed_tuple_method(checker: Checker&, source: const u8[:], path: const u8[:], expressions: const Expression[:],
                               owner: i64, token: Token, selection: const LiteralIndex&) {
    var display = Diagnostics {};
    var branches: Span[>..<] = [];
    var cursor = selection.keys.start;
    loop {
        let key = next_index_key(expressions, selection, cursor);
        if key < 0 { break; }
        let array, exact = selected_literal_array(checker, source, expressions, owner, selection, key);
        if array == -2 { continue; }
        if array < 0 || !exact { return; }
        let saved = display.text.len;
        if saved > 0 { display.text.append(" | "); }
        let start = display.text.len;
        if !append_frozen_tuple(source, expressions, expressions[array], display) { return; }
        let end = display.text.len;
        var duplicate = false;
        for branch in branches {
            if display.text[branch.start..branch.end] == display.text[start..end] { duplicate = true; break; }
        }
        if duplicate { display.text.resize(saved, 0); }
        else { branches.push(Span { start: start, end: end }); }
    }
    let name = object_member_name(source, token);
    seek_diagnostic(checker, source, token.start);
    report_missing_property(checker.diagnostics, path, checker.position, name, display.text);
    if branches.len > 1 {
        checker.diagnostics.text.append("  Property '");
        checker.diagnostics.text.append(name);
        checker.diagnostics.text.append("' does not exist on type '");
        checker.diagnostics.text.append(display.text[..branches[0].end]);
        checker.diagnostics.text.append("'.\n");
    }
    checker.failed = true;
}
