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
            let fact = if slot >= 0 { flow_at(checker, slot, input) } else { FlowFact {} };
            let initial = assigned_literal_initializer(checker, source, owner, input, slot, fact.value);
            let values = if fact.boolean_values != BOOLEAN_BOTH { fact.boolean_values }
                         else if initial >= 0 { possible_boolean_values(checker, source, checker.declarations, nodes, owner, initial, 8) }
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
    } else if node.kind == ExpressionKind.Property && invalid_computed_key(checker, source, nodes, owner, input, types) {
        let name = if spells(source, node.token, "for") { "(key: string) => symbol" }
                   else if spells(source, node.token, "keyFor") && checker.strict_null_checks { "(sym: symbol) => string | undefined" }
                   else if spells(source, node.token, "keyFor") { "(sym: symbol) => string" }
                   else { "Symbol" };
        invalid_index_key(checker, source, path, offset, name);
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
               unknown_binding_type(checker, source, checker.declarations, nodes, owner, input) != UnknownBindingType.Unknown {
                let name = narrowed_instance_name(checker, source, owner, input);
                if name.len > 0 { invalid_index_key(checker, source, path, offset, name); }
                return;
            }
            check_key_annotation(checker, source, path, first, last, offset, false);
        } else if initializer >= 0 && nodes[initializer].kind == ExpressionKind.Arrow &&
                  !nodes[initializer].async_function && !nodes[initializer].generator {
            var display = Diagnostics {};
            let attribute = JsxAttributeType { part: -1, types: TYPE_UNKNOWN, result: checker.arrow_return_types[initializer].types };
            if append_jsx_inferred_arrow(checker, source, checker.declarations, nodes, initializer, attribute, display) {
                invalid_index_key(checker, source, path, offset, display.text[..]);
            }
        } else if initializer >= 0 && nodes[initializer].kind == ExpressionKind.Array && nodes[initializer].left >= 0 {
            var display = Diagnostics {};
            if append_collection_source(checker, source, initializer, display) {
                invalid_index_key(checker, source, path, offset, display.text[..]);
            }
        }
    }
}

fn check_binding_key(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                     item: const Expression&, annotation: Span, inferred_object: bool) {
    let nodes = checker.expressions;
    let types = check_expression(checker, source, path, checker.declarations, nodes, owner, item.alternate, true);
    let input = ungroup(nodes, item.alternate);
    let key .= nodes[input];
    let invalid = invalid_computed_key(checker, source, nodes, owner, input, types);
    let annotated = annotation.start < annotation.end;
    let dynamic = annotated && untyped_annotation(checker, source, annotation.start, annotation.end, false);
    if invalid {
        seek_diagnostic(checker, source, item.token.start);
        report_computed_property_key(checker.diagnostics, path, checker.position);
        checker.failed = true;
        if !dynamic { check_index_key(checker, source, path, owner, item.alternate, types); }
        return;
    }
    if dynamic || key.kind != ExpressionKind.Leaf || key.token.kind != TokenKind.Identifier || types != TYPE_UNKNOWN { return; }
    let name = source[key.token.start..key.token.end];
    let circular = item.left >= 0 && spells(source, nodes[item.left].token, name);
    if !circular && !inferred_object && (!annotated || checker.type_members[annotation.start].kind != TypeSyntaxKind.Object) { return; }
    let first, last, _ = expression_annotation(checker, source, checker.declarations, nodes, owner, input);
    if first < last {
        if first + 1 == last && (spells(source, checker.type_members[first].token, "symbol") ||
           spells(source, checker.type_members[first].token, "any")) {
            let token = checker.type_members[first].token;
            invalid_index_key(checker, source, path, key.token.start, source[token.start..token.end]);
        }
    } else if circular || (local_reference(checker, input) < 0 && flow_value_binding(checker, source, checker.declarations[owner], name) < 0 &&
               !contains(checker.imports, name) && !global_binding(checker, name).has_value &&
               find_parameter(checker, source, checker.declarations[owner], name) < 0 &&
               arrow_parameter(checker, source, nodes, owner, name) < 0 && !standard_value(checker.libraries, name)) {
        invalid_index_key(checker, source, path, key.token.start, "any");
        if circular && checker.no_implicit_any && !annotated && inferred_object {
            check_implicit_binding_elements(checker, source, path, nodes, item.left);
        }
    }
}
