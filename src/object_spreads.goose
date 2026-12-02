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
