enum SpreadField { Unknown, Required, Optional, Missing, Untyped }

let MERGED_SPREAD_PROPERTY: i64 = -2;

struct MergedSpreadArray {
    object: i32 = -1,
    access: i32 = -1,
}

fn object_literal_member_key(expressions: const Expression[:], member: const Expression&) -> Token {
    if member.alternate < 0 { return member.token; }
    let key .= expressions[ungroup(expressions, member.alternate)];
    if key.kind == ExpressionKind.Leaf && (key.token.kind == TokenKind.String || key.token.kind == TokenKind.Number) {
        return key.token;
    }
    return Token { kind: TokenKind.End, start: 0, end: 0, line_break: false };
}

// Data properties, methods, getters and setters have different rules for
// repeated names. In particular a getter plus a setter is a single property.
let LITERAL_DATA: u8 = 1;
let LITERAL_METHOD: u8 = 2;
let LITERAL_GET: u8 = 4;
let LITERAL_SET: u8 = 8;

struct LiteralBinding {
    first: i64,
    second: i64 = -1,
    kinds: u8 = 0,
    conflict: bool = false,
    reported: bool = false,
}

fn literal_binding_key(checker: Checker&, source: const u8[:], owner: i64,
                       member: const Expression&) -> const u8[:], bool, bool {
    let expressions = checker.expressions;
    let token = object_literal_member_key(expressions, member);
    if token.kind != TokenKind.End { return object_member_name(source, token), false, true; }
    return constant_property_key(checker, source, owner, member.alternate);
}

fn constant_property_key(checker: Checker&, source: const u8[:], owner: i64, input: i64) -> const u8[:], bool, bool {
    let expressions = checker.expressions;
    let key, named, _ = const_literal_source(checker, source, expressions, owner, input);
    let value .= expressions[key];
    if value.kind == ExpressionKind.Template && value.left < 0 && value.right < 0 {
        let literal = presence_key(value);
        return object_member_name(source, literal), false, true;
    }
    if value.kind == ExpressionKind.Leaf && (value.token.kind == TokenKind.String || value.token.kind == TokenKind.Number) {
        return object_member_name(source, value.token), false, true;
    }
    if value.kind == ExpressionKind.Unary && (spells(source, value.token, "+") || spells(source, value.token, "-")) {
        let number .= expressions[ungroup(expressions, value.left)];
        if number.kind == ExpressionKind.Leaf && number.token.kind == TokenKind.Number {
            let text = object_member_name(source, number.token);
            if spells(source, value.token, "+") || text == "0" { return text, false, true; }
            if value.token.end == number.token.start {
                return source[value.token.start..number.token.start + text.len], false, true;
            }
        }
    }
    if value.kind == ExpressionKind.Property && contains_sorted_name(WELL_KNOWN_SYMBOLS, source[value.token.start..value.token.end]) &&
       standard_static_receiver(checker, source, checker.declarations, expressions, owner, value.left, "Symbol") {
        return source[value.token.start..value.token.end], true, true;
    }
    if named && symbol_factory(checker, source, owner, key) {
        let ref = expressions[ungroup(expressions, input)].token;
        return source[ref.start..ref.end], true, true;
    }
    if value.kind == ExpressionKind.Leaf && value.token.kind == TokenKind.Identifier {
        let name = source[value.token.start..value.token.end];
        let item = get(checker.symbols, name);
        if item != null && local_reference(checker, key) < 0 {
            let declaration .= checker.declarations[item];
            if declaration.type_end == declaration.type_start + 1 {
                let annotation .= checker.type_members[declaration.type_start];
                if annotation.unique_symbol { return name, true, true; }
                if annotation.token.kind == TokenKind.String || annotation.token.kind == TokenKind.Number {
                    return object_member_name(source, annotation.token), false, true;
                }
            }
        }
    }
    return "", false, false;
}

fn duplicate_literal_name(checker: Checker&, source: const u8[:], path: const u8[:], index: i64) {
    let member .= checker.expressions[index];
    var token = member.token;
    if member.alternate >= 0 {
        let key .= checker.expressions[ungroup(checker.expressions, member.alternate)];
        let close = scan(source, key.token.end);
        if spells(source, close, "]") { token.end = close.end; }
    }
    seek_diagnostic(checker, source, token.start);
    report_name_error(checker.diagnostics, path, checker.position, source[token.start..token.end], 2300);
    checker.failed = true;
}

fn check_literal_names(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64, first: i64) {
    let expressions = checker.expressions;
    if first < 0 || expressions[first].right < 0 { return; }
    var names = HashTable<const u8[:], LiteralBinding> {};
    var symbols = HashTable<const u8[:], LiteralBinding> {};
    var next = first;
    while next >= 0 {
        let index = next;
        let member .= expressions[index];
        next = member.right;
        if member.left < 0 || spells(source, member.token, "...") { continue; }
        let name, symbol, bound = literal_binding_key(checker, source, owner, member);
        if !bound { continue; }
        let group: LiteralBinding& = if symbol { get_or_insert(symbols, name, LiteralBinding { first: index }) }
                                     else { get_or_insert(names, name, LiteralBinding { first: index }) };
        let value .= expressions[member.left];
        var kind = LITERAL_DATA;
        if value.kind == ExpressionKind.ObjectMethod {
            let accessor = checker.local_classes[value.alternate].accessor;
            kind = if accessor == 'g' { LITERAL_GET } else if accessor == 's' { LITERAL_SET } else { LITERAL_METHOD };
        }
        let prior = group.kinds;
        group.kinds |= kind;
        if prior == 0 { continue; }
        if !group.conflict {
            var code = 0;
            let accessors = LITERAL_GET | LITERAL_SET;
            if prior == LITERAL_DATA && kind == LITERAL_DATA { code = 1117; }
            else if (prior & kind & accessors) != 0 { code = 1118; }
            else if (prior & kind) == 0 && ((prior & accessors) == 0 || (kind & accessors) == 0) { code = 1119; }
            if code != 0 { grammar_error_at(checker, source, path, member.token.start, code); }
            if code == 1118 || (group.kinds & LITERAL_METHOD) != 0 {
                // Methods with a late-bound key conflict at the later declaration.
                let late_method = prior == LITERAL_METHOD && kind == LITERAL_METHOD &&
                                   object_literal_member_key(expressions, member).kind == TokenKind.End;
                if !group.reported && !late_method {
                    duplicate_literal_name(checker, source, path, group.first);
                    if group.second >= 0 { duplicate_literal_name(checker, source, path, group.second); }
                }
                duplicate_literal_name(checker, source, path, index);
                group.reported = true;
            }
            if code == 1119 { group.conflict = true; }
        }
        group.second = index;
    }
}

recursive fn spread_field_presence(checker: Checker&, source: const u8[:], declarations: const Declaration[:],
                                   expressions: const Expression[:], owner: i64, operand: i64, name: const u8[:]) -> SpreadField {
    let first, last, initializer = expression_annotation(checker, source, declarations, expressions, owner, operand);
    if first < last {
        let span = contextual_type_span(checker, source, first, last);
        if span.start >= span.end || checker.type_members[span.start].end != span.end { return SpreadField.Unknown; }
        if untyped_annotation(checker, source, span.start, span.end, false) { return SpreadField.Untyped; }
        let start, end = object_member_span(checker, source, declarations, span.start, span.end);
        let field, stop = object_member_annotation(checker, source, declarations, name, start, end);
        if field < stop {
            return if checker.type_members[field - 1].optional { SpreadField.Optional } else { SpreadField.Required };
        }
        let imported .= imported_type_reference(checker, source, span);
        let fields = resolve_binding_shape(checker.published_binding_properties, imported.properties);
        let index = named_binding_property(checker.published_binding_properties, checker.published_sources, fields, name);
        if index >= 0 {
            return if checker.published_binding_properties[index].optional { SpreadField.Optional } else { SpreadField.Required };
        }
        let presence, _ = object_property_presence(checker, source, declarations, span, name, 16);
        return if presence == PropertyPresence.Missing { SpreadField.Missing } else { SpreadField.Unknown };
    }
    let object .= expressions[ungroup(expressions, if initializer >= 0 { initializer } else { operand })];
    if object.kind == ExpressionKind.Object {
        var presence = SpreadField.Missing;
        var next = object.left;
        while next >= 0 {
            let member .= expressions[next];
            let key = object_literal_member_key(expressions, member);
            if key.kind == TokenKind.End || spells(source, member.token, "...") { presence = SpreadField.Unknown; }
            else if object_member_name(source, key) == name { return SpreadField.Required; }
            next = member.right;
        }
        return presence;
    }
    return SpreadField.Unknown;
}

recursive fn spread_property_writer(checker: Checker&, source: const u8[:], declarations: const Declaration[:],
                                    expressions: const Expression[:], owner: i64, object: i64, name: const u8[:]) -> i64 {
    // A sole candidate needs no type lookup. Most updates spread one object
    // and assign a different member.
    var candidate = -1;
    var entry = expressions[object].left;
    while entry >= 0 {
        let member .= expressions[entry];
        let key = object_literal_member_key(expressions, member);
        if spells(source, member.token, "...") || (key.kind != TokenKind.End && object_member_name(source, key) == name) {
            if candidate >= 0 { break; }
            candidate = entry;
        }
        entry = member.right;
    }
    if entry < 0 { return candidate; }
    var writer = -1;
    var next = expressions[object].left;
    while next >= 0 {
        let member .= expressions[next];
        if spells(source, member.token, "...") {
            let presence = spread_field_presence(checker, source, declarations, expressions, owner, member.left, name);
            if presence == SpreadField.Untyped { return -1; }
            if presence == SpreadField.Optional && writer != -1 { writer = MERGED_SPREAD_PROPERTY; }
            else if presence != SpreadField.Missing { writer = next; }
        } else {
            let key = object_literal_member_key(expressions, member);
            if key.kind != TokenKind.End && object_member_name(source, key) == name { writer = next; }
        }
        next = member.right;
    }
    return writer;
}

// An optional write keeps the old value when the operand omits the field.
recursive fn merged_spread_array(checker: Checker&, source: const u8[:], expressions: const Expression[:],
                                 owner: i64, object: i64, name: const u8[:], field: const u8[:] = "", remaining: i64 = 16) -> bool, u8 {
    if remaining == 0 { return false, TYPE_UNKNOWN; }
    let declarations = checker.declarations;
    var found = false;
    var known = false;
    var types = TYPE_UNKNOWN;
    var next = expressions[object].left;
    while next >= 0 {
        let member .= expressions[next];
        next = member.right;
        let spread = spells(source, member.token, "...");
        let key = object_literal_member_key(expressions, member);
        if !spread && (key.kind == TokenKind.End || object_member_name(source, key) != name) { continue; }
        let presence = if spread { spread_field_presence(checker, source, declarations, expressions, owner, member.left, name) }
                       else { SpreadField.Required };
        if presence == SpreadField.Missing { continue; }
        var first, last, initializer = expression_annotation(checker, source, declarations, expressions, owner, member.left);
        let nested = if initializer >= 0 && initializer < member.left { ungroup(expressions, initializer) } else { ungroup(expressions, member.left) };
        let inferred = spread && first == last && expressions[nested].kind == ExpressionKind.Object;
        if spread { first, last = property_annotation_named(checker, source, declarations, name, first, last); }
        var array = false;
        var value = TYPE_UNKNOWN;
        if first < last {
            array, value = array_receiver_annotation(checker, source, declarations, first, last);
            if field.len > 0 {
                let element = array_element_annotation(checker, source, first, last);
                let start, end = property_annotation_named(checker, source, declarations, field, element.start, element.end);
                if start < end { value = resolve_annotation(checker, source, declarations, checker.type_members, start, end); }
                else {
                    let item .= imported_type_reference(checker, source, element);
                    let property, _ = json_named_property(checker, item.properties, field);
                    value = property.types;
                }
            }
        } else if inferred {
            array, value = merged_spread_array(checker, source, expressions, owner, nested, name, field, remaining - 1);
        } else {
            var result = imported_expression_property(checker, source, declarations, expressions, owner, member.left,
                                                       expressions[object].token.start, if spread { name } else { "" });
            if spread {
                let property, _ = json_named_property(checker, result.properties, name);
                result = property;
            }
            array = result.array;
            value = result.array_element;
            if !array && !spread { array, value = array_callback_receiver(checker, source, declarations, expressions, owner, member.left); }
            if field.len > 0 {
                let property, _ = json_named_property(checker, result.array_element_properties, field);
                value = property.types;
            }
        }
        if presence == SpreadField.Optional && found {
            known = known && array;
            types = union_types(types, value);
        } else {
            found = true;
            known = array;
            types = value;
        }
    }
    return known, types;
}

recursive fn check_spread_overwrites(checker: Checker&, source: const u8[:], path: const u8[:],
                                     declarations: const Declaration[:], expressions: const Expression[:], owner: i64,
                                     first: i64) {
    var last_spread = -1;
    var next = first;
    while next >= 0 {
        if spells(source, expressions[next].token, "...") { last_spread = next; }
        next = expressions[next].right;
    }
    if last_spread < 0 { return; }
    next = first;
    while next != last_spread {
        let member .= expressions[next];
        let key = object_literal_member_key(expressions, member);
        if !spells(source, member.token, "...") && key.kind != TokenKind.End {
            let name = object_member_name(source, key);
            var later = member.right;
            while later >= 0 {
                let entry .= expressions[later];
                if spells(source, entry.token, "...") &&
                   spread_field_presence(checker, source, declarations, expressions, owner, entry.left, name) == SpreadField.Required {
                    seek_diagnostic(checker, source, member.token.start);
                    report_spread_overwrite(checker.diagnostics, path, checker.position, name);
                    checker.failed = true;
                    break;
                }
                if later == last_spread { break; }
                later = entry.right;
            }
        }
        next = member.right;
    }
}
