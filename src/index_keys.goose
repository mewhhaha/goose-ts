fn invalid_index_key(checker: Checker&, source: const u8[:], path: const u8[:], offset: i64, name: const u8[:]) {
    seek_diagnostic(checker, source, offset);
    report_invalid_index_type(checker.diagnostics, path, checker.position, name);
    checker.failed = true;
}

fn check_primitive_key(checker: Checker&, source: const u8[:], path: const u8[:], offset: i64, types: u8) {
    let split = (types & TYPE_BOOLEAN) != 0 && types != TYPE_BOOLEAN;
    if (types & TYPE_BIGINT) != 0 { invalid_index_key(checker, source, path, offset, "bigint"); }
    if types == TYPE_BOOLEAN { invalid_index_key(checker, source, path, offset, "boolean"); }
    if split { invalid_index_key(checker, source, path, offset, "false"); }
    if (types & TYPE_NULL) != 0 { invalid_index_key(checker, source, path, offset, "null"); }
    if split { invalid_index_key(checker, source, path, offset, "true"); }
    if (types & TYPE_UNDEFINED) != 0 { invalid_index_key(checker, source, path, offset, "undefined"); }
    if (types & TYPE_VOID) != 0 { invalid_index_key(checker, source, path, offset, "void"); }
}

// For expressions the flow type has already removed guarded constituents.
// Only inspect the annotation for alternatives the primitive mask cannot hold.
fn check_key_annotation(checker: Checker&, source: const u8[:], path: const u8[:],
                        first: i64, last: i64, offset: i64, type_access: bool) {
    var index = first;
    if first < last && checker.type_members[first].kind == TypeSyntaxKind.Group &&
       checker.type_members[first].base_end == last { index += 1; }
    var types = TYPE_UNKNOWN;
    var boolean_values: u8 = 0;
    while index < last {
        let part .= checker.type_members[index];
        if part.end <= index || part.end > last || part.keyof || part.intersection { return; }
        let token = part.token;
        let name = source[token.start..token.end];
        if part.kind == TypeSyntaxKind.Name && part.end == index + 1 {
            if name == "any" { return; }
            if name == "unknown" || name == "object" || standard_assignment_annotation(checker, source,
               Span { start: index, end: part.end }).len > 0 {
                invalid_index_key(checker, source, path, offset, name);
            } else if part.token.kind == TokenKind.Identifier && checker.type_owner >= 0 &&
                      contains(checker.aliases, name) {
                let record = annotated_record(checker, source, checker.type_owner, index, part.end);
                if record.site >= 0 { invalid_index_key(checker, source, path, offset, name); }
            } else if type_access {
                if name == "true" { boolean_values |= BOOLEAN_TRUE; }
                else if name == "false" { boolean_values |= BOOLEAN_FALSE; }
                else if token.kind == TokenKind.BigInt {
                    invalid_index_key(checker, source, path, offset, name);
                } else { types |= primitive_type(source, token); }
            }
        } else if part.kind == TypeSyntaxKind.Tuple && part.end == index + 1 {
            invalid_index_key(checker, source, path, offset, "[]");
        } else if part.kind == TypeSyntaxKind.Object && part.base_end == part.end {
            var display = Diagnostics {};
            let record = AssignmentRecord { fields: Span { start: index + 1, end: part.end }, site: index };
            if append_assignment_record(checker, source, record, display) {
                invalid_index_key(checker, source, path, offset, display.text[..]);
            }
        } else if part.kind == TypeSyntaxKind.Generic || part.base_end < part.end {
            let array = assignment_array_type(checker, source, index, part.end);
            if array.array {
                var display = Diagnostics {};
                append_assignment_array(checker, source, display, array);
                invalid_index_key(checker, source, path, offset, display.text[..]);
            }
        }
        index = part.end;
    }
    if boolean_values == BOOLEAN_BOTH { types |= TYPE_BOOLEAN; }
    else if boolean_values != 0 && (types & TYPE_BOOLEAN) == 0 {
        invalid_index_key(checker, source, path, offset, if boolean_values == BOOLEAN_TRUE { "true" } else { "false" });
    }
    if type_access { check_primitive_key(checker, source, path, offset, types); }
}

fn check_index_key(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64, key: i64, types: u8) {
    let nodes = checker.expressions;
    let input = ungroup(nodes, key);
    let node .= nodes[input];
    let offset = expression_start(nodes, key);
    if types != TYPE_UNKNOWN {
        if (types & ~(TYPE_STRING | TYPE_NUMBER | TYPE_NEVER)) == 0 { return; }
        if types == TYPE_BOOLEAN && node.kind == ExpressionKind.Leaf {
            let slot = saved_flow_slot(checker, source, checker.declarations[owner], nodes, input);
            let narrowed = if slot >= 0 { flow_at(checker, slot, input).boolean_values } else { BOOLEAN_BOTH };
            let values = if narrowed != BOOLEAN_BOTH { narrowed }
                         else { possible_boolean_values(checker, source, checker.declarations, nodes, owner, input, 8) };
            if values == BOOLEAN_TRUE || values == BOOLEAN_FALSE {
                invalid_index_key(checker, source, path, offset, if values == BOOLEAN_TRUE { "true" } else { "false" });
                return;
            }
        }
        if (types == TYPE_BOOLEAN || types == TYPE_BIGINT) && node.kind == ExpressionKind.Leaf {
            let first, last, _ = expression_annotation(checker, source, checker.declarations, nodes, owner, input);
            let token = if first + 1 == last { checker.type_members[first].token } else { node.token };
            if spells(source, token, "true") || spells(source, token, "false") ||
               (token.kind == TokenKind.BigInt && first < last) {
                invalid_index_key(checker, source, path, offset, source[token.start..token.end]);
                return;
            }
        }
        check_primitive_key(checker, source, path, offset, types);
        return;
    }
    if node.kind == ExpressionKind.Array || node.kind == ExpressionKind.Object {
        var display = Diagnostics {};
        if append_collection_source(checker, source, input, display) {
            invalid_index_key(checker, source, path, offset, display.text[..]);
        }
    } else if node.kind == ExpressionKind.Arrow && !node.async_function && !node.generator {
        var display = Diagnostics {};
        let attribute = JsxAttributeType { part: -1, types: TYPE_UNKNOWN, result: checker.arrow_return_types[input].types };
        if append_jsx_inferred_arrow(checker, source, checker.declarations, nodes, input, attribute, display) {
            invalid_index_key(checker, source, path, offset, display.text[..]);
        }
    } else if node.kind == ExpressionKind.Leaf && node.token.kind == TokenKind.RegExp {
        invalid_index_key(checker, source, path, offset, "RegExp");
    } else if node.kind == ExpressionKind.Call && node.construct {
        let name = standard_assignment_source(checker, source, owner, input);
        if name.len > 0 { invalid_index_key(checker, source, path, offset, name); }
        else if node.type_arguments == 0 && nodes[node.left].kind == ExpressionKind.Leaf &&
                class_value_origin(checker, source, nodes, owner, node.left) >= 0 {
            let token = nodes[node.left].token;
            invalid_index_key(checker, source, path, offset, source[token.start..token.end]);
        }
    } else if node.kind == ExpressionKind.Leaf || node.kind == ExpressionKind.Element {
        if node.kind == ExpressionKind.Leaf && class_value_origin(checker, source, nodes, owner, input) >= 0 {
            var display: u8[>..<] = [];
            display.append("typeof ");
            display.append(source[node.token.start..node.token.end]);
            invalid_index_key(checker, source, path, offset, display[..]);
            return;
        }
        let first, last, initializer = expression_annotation(checker, source, checker.declarations, nodes, owner, input);
        if first < last {
            if first + 1 == last && spells(source, checker.type_members[first].token, "unknown") &&
               unknown_binding_type(checker, source, checker.declarations, nodes, owner, input) != UnknownBindingType.Unknown { return; }
            check_key_annotation(checker, source, path, first, last, offset, false);
        } else if initializer >= 0 && nodes[initializer].kind == ExpressionKind.Array && nodes[initializer].left >= 0 {
            var display = Diagnostics {};
            if append_collection_source(checker, source, initializer, display) {
                invalid_index_key(checker, source, path, offset, display.text[..]);
            }
        }
    }
}
