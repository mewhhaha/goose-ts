fn missing_parameter_key(checker: Checker&, source: const u8[:], receiver: const u8[:],
                         bound: Span, key: Token, generic: bool) -> bool {
    let members = checker.type_members;
    if bound.start >= bound.end { return true; }
    let head .= members[bound.start];
    if (head.end != bound.end && head.base_end != bound.end) || head.keyof { return false; }
    let name = source[head.token.start..head.token.end];
    let property = object_member_name(source, key);
    let numeric = numeric_index_property(source, key) || spells(source, key, "number");
    if head.base_end < bound.end {
        if name == receiver { return true; }
        if members[head.base_end].kind != TypeSyntaxKind.ArraySuffix { return false; }
        return !numeric && !augmented_array(checker) && !contains_sorted_name(ARRAY_MEMBERS, property) &&
               (!object_prototype_property(property) || property == "constructor");
    }
    if head.kind == TypeSyntaxKind.Name {
        if name == "any" || name == "unknown" || name == "object" || name == receiver { return true; }
        if name == "never" { return generic; }
        if name == "string" || name == "number" {
            if name == "string" && numeric { return false; }
            let properties = if name == "string" { STRING_MEMBERS } else { NUMBER_MEMBERS };
            return !contains_sorted_name(properties, property) && !object_prototype_property(property);
        }
    }
    if head.kind == TypeSyntaxKind.Generic && name == "Record" && bound.start + 1 < bound.end &&
       spells(source, members[bound.start + 1].token, "string") && unshadowed_standard_type(checker, source, head.token) {
        return numeric || generic;
    }
    if key.kind == TokenKind.String || key.kind == TokenKind.Number {
        if head.kind == TypeSyntaxKind.Object {
            let fields = Span { start: bound.start + 1, end: bound.end };
            return keyof_fields_presence(checker, source, fields, property) == PropertyPresence.Missing;
        }
        if head.kind == TypeSyntaxKind.Generic && head.base_end == bound.end && head.end != bound.end {
            let origin = get(checker.aliases, name);
            if origin == null || !checker.declarations[origin].interface_type { return false; }
            let fields = declaration_type_shape(members, checker.declarations[origin]);
            return keyof_fields_presence(checker, source, fields, property) == PropertyPresence.Missing;
        }
        let presence, _ = object_property_presence(checker, source, checker.declarations, bound, property, 12, true);
        return presence == PropertyPresence.Missing;
    }
    return head.kind == TypeSyntaxKind.Object && head.string_index < 0 && head.number_index < 0;
}

fn check_parameter_index_chain(checker: Checker&, source: const u8[:], path: const u8[:],
                               start: i64, suffix: i64, constraint: Span, mapped: const MappedKeyScope[:]) {
    let members = checker.type_members;
    let root .= members[suffix - 1];
    for prior in start..suffix {
        let part .= members[prior];
        if part.kind == TypeSyntaxKind.Conditional && suffix >= part.base_end && suffix < part.arguments { return; }
    }
    var bound = constraint;
    var at = suffix;
    var receiver = Diagnostics {};
    append_token(source, root.token, receiver.text);
    while at < root.end {
        let access .= members[at];
        if access.kind != TypeSyntaxKind.IndexSuffix || access.end != at + 2 { return; }
        let key .= members[at + 1];
        if key.kind != TypeSyntaxKind.Name || key.end != access.end { return; }
        if at != suffix {
            if key.token.kind != TokenKind.String || key.keyof { return; }
            if missing_parameter_key(checker, source, receiver.text, bound, key.token, false) {
                var display = Diagnostics {};
                if !append_assignment_literal(source, key.token, display) { return; }
                seek_diagnostic(checker, source, root.token.start);
                report_generic_object_index(checker.diagnostics, path, checker.position, display.text, receiver.text);
                checker.failed = true;
            }
        }
        if access.end >= root.end { return; }
        receiver.text.push('[');
        if key.keyof { receiver.text.append("keyof "); }
        if !append_assignment_literal(source, key.token, receiver) { append_token(source, key.token, receiver.text); }
        receiver.text.push(']');
        if bound.start < bound.end {
            let node .= members[bound.start];
            if node.end != bound.end { return; }
            if node.base_end < node.end && members[node.base_end].kind == TypeSyntaxKind.ArraySuffix {
                if key.token.kind == TokenKind.String && contains_sorted_name(ARRAY_MEMBERS, object_member_name(source, key.token)) {
                    return;
                }
                // A homomorphic mapped type over an array visits the elements,
                // unlike a free K extends keyof T which also includes methods.
                var element = numeric_index_property(source, key.token) || spells(source, key.token, "number");
                for scope in mapped {
                    let domain .= members[scope.constraint];
                    if domain.keyof && spells(source, domain.token, source[root.token.start..root.token.end]) &&
                       spells(source, scope.token, source[key.token.start..key.token.end]) { element = true; }
                }
                if element {
                    if members[node.base_end].end != node.end { return; }
                    bound.end = node.base_end;
                } else { bound = Span { start: 0, end: 0 }; }
            } else if node.kind == TypeSyntaxKind.Object && node.base_end == node.end {
                let literal = key.token.kind == TokenKind.String || key.token.kind == TokenKind.Number;
                let selected = select_object_index(checker, source, checker.declarations, members,
                    if key.token.kind == TokenKind.Number { TYPE_NUMBER } else { TYPE_STRING },
                    literal, object_member_name(source, key.token), bound.start + 1, bound.end);
                if selected < 0 { bound = Span { start: 0, end: 0 }; }
                else {
                    let member .= members[selected];
                    let first = if member.kind == TypeSyntaxKind.IndexSignature { member.base_end } else { selected + 1 };
                    bound = Span { start: first, end: member.end };
                }
            } else if node.kind == TypeSyntaxKind.Name && node.base_end == node.end &&
                      (spells(source, node.token, "object") || spells(source, node.token, "unknown")) {
                bound = Span { start: 0, end: 0 };
            } else { return; }
        }
        at = access.end;
    }
}

// An indexed access on a type parameter must be justified by the receiver
// constraint or by a key constrained to keyof the receiver.
fn check_parameter_index(checker: Checker&, source: const u8[:], path: const u8[:], start: i64, suffix: i64,
                         mapped: const MappedKeyScope[:], inferred: const InferredTypeScope[:]) -> bool {
    let members = checker.type_members;
    let head .= members[suffix - 1];
    if head.base_end != suffix || head.end <= suffix || head.token.kind != TokenKind.Identifier { return false; }
    let name = source[head.token.start..head.token.end];
    let parameter = index_parameter_binding(checker, source, name);
    if parameter < 0 || mapped_key_in(source, name, mapped) ||
       inferred_type_in(source, name, suffix - start - 1, inferred) { return false; }
    var bound = parameter_constraint(checker, parameter);
    // A direct self-index in a union or intersection cannot use the
    // constraint currently being resolved as evidence for its own key.
    if suffix > bound.start && suffix < bound.end && members[suffix].end == head.end {
        var part = bound.start;
        while part < suffix - 1 && members[part].end > part { part = members[part].end; }
        if part == suffix - 1 { bound.end = bound.start; }
    }
    let reported = check_first_parameter_key(checker, source, path, start, suffix, bound, mapped, inferred);
    if members[suffix].end < head.end { check_parameter_index_chain(checker, source, path, start, suffix, bound, mapped); }
    return reported;
}

fn check_first_parameter_key(checker: Checker&, source: const u8[:], path: const u8[:], start: i64, suffix: i64,
                             bound: Span, mapped: const MappedKeyScope[:], inferred: const InferredTypeScope[:]) -> bool {
    let members = checker.type_members;
    let head .= members[suffix - 1];
    let name = source[head.token.start..head.token.end];
    let end = members[suffix].end;
    var display = Diagnostics {};
    var missing = false;
    for index in suffix + 1..end {
        let key .= members[index];
        if key.keyof || key.intersection || key.end != index + 1 { return false; }
        let text = source[key.token.start..key.token.end];
        if key.kind == TypeSyntaxKind.Object {
            display.text.append("{}");
        } else if key.kind != TypeSyntaxKind.Name || text == "any" || text == "never" { return false; }
        else if !append_assignment_literal(source, key.token, display) {
            if primitive_type(source, key.token) == TYPE_UNKNOWN && text != "symbol" && text != "unknown" {
                if inferred_type_in(source, text, index - start, inferred) { return false; }
                let key_parameter = index_parameter_binding(checker, source, text);
                var key_bound = Span { start: 0, end: 0 };
                if mapped_key_in(source, text, mapped) {
                    for scope in mapped {
                        if spells(source, scope.token, text) {
                            key_bound = Span { start: scope.constraint, end: members[scope.constraint].end };
                        }
                    }
                } else if key_parameter >= 0 { key_bound = parameter_constraint(checker, key_parameter); }
                else { return false; }
                if key_bound.start < key_bound.end {
                    let constraint .= members[key_bound.start];
                    if constraint.keyof || constraint.end != key_bound.end || bound.start < bound.end ||
                       constraint.kind != TypeSyntaxKind.Name || constraint.base_end != key_bound.end ||
                       (constraint.token.kind == TokenKind.Identifier && primitive_type(source, constraint.token) == TYPE_UNKNOWN) {
                        return false;
                    }
                }
            }
            display.text.append(text);
        }
        if index + 1 < end { display.text.append(" | "); }
        let generic = key.token.kind == TokenKind.Identifier && index_parameter_binding(checker, source, text) >= 0;
        var absent = missing_parameter_key(checker, source, name, bound, key.token, generic);
        // A conditional's true branch supplements the declared constraint.
        for prior in start + 1..suffix {
            let conditional .= members[prior];
            if conditional.kind != TypeSyntaxKind.Conditional || suffix < conditional.base_end ||
               suffix >= conditional.arguments { continue; }
            if spells(source, members[prior - 1].token, name) && members[prior - 1].kind == TypeSyntaxKind.Name {
                let extra = Span { start: prior + 1, end: conditional.base_end };
                absent = absent && missing_parameter_key(checker, source, name, extra, key.token, generic);
            } else if members[prior + 1].keyof && spells(source, members[prior + 1].token, name) { return false; }
        }
        missing = missing || absent;
    }
    if !missing { return false; }
    seek_diagnostic(checker, source, head.token.start);
    report_generic_object_index(checker.diagnostics, path, checker.position, display.text, name);
    checker.failed = true;
    return true;
}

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

// An assignment has the type of its right operand, even when that operand
// fails the assignment check. Follow inferred constants to the named key type.
fn check_inferred_record_key(checker: Checker&, source: const u8[:], path: const u8[:],
                             owner: i64, value: i64, offset: i64) {
    let nodes = checker.expressions;
    var at = ungroup(nodes, value);
    loop {
        let item .= nodes[at];
        if item.kind == ExpressionKind.Assignment && spells(source, item.token, "=") {
            at = ungroup(nodes, item.right);
            continue;
        }
        if item.kind != ExpressionKind.Leaf || item.token.kind != TokenKind.Identifier { return; }
        // A guard may already have narrowed the key or one of its aliases.
        if checker.saved_facts.len > 0 {
            let saved .= checker.saved_facts[at];
            if saved.slot >= 0 && saved.fact.value >= 0 {
                let flow .= checker.flow_values[saved.fact.value];
                if flow.kind == FlowValueKind.Narrow &&
                   (flow.asserts_type || (flow.structural && flow.mask != TYPE_NULL)) { return; }
            }
        }
        let first, last, initializer = expression_annotation(checker, source, checker.declarations, nodes, owner, at);
        if first < last {
            if first + 1 == last && checker.type_members[first].kind == TypeSyntaxKind.Name {
                let token = checker.type_members[first].token;
                let name = source[token.start..token.end];
                if contains(checker.aliases, name) && annotated_record(checker, source, owner, first, last).site >= 0 {
                    invalid_index_key(checker, source, path, offset, name);
                    if nodes[value].kind == ExpressionKind.Assignment && checker.diagnostics.track_entries {
                        checker.diagnostics.entries[checker.diagnostics.entries.len - 1].extended_span = true;
                    }
                }
            }
            return;
        }
        // Earlier initializers only, so a circular alias cannot re-enter.
        if initializer < 0 || initializer >= at { return; }
        at = ungroup(nodes, initializer);
    }
}

fn check_index_key(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64, key: i64, types: u8) {
    let nodes = checker.expressions;
    // The last operand supplies the index type, but the diagnostic covers the whole key.
    let input = sequence_result(source, nodes, key);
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
    if node.kind == ExpressionKind.Assignment {
        check_inferred_record_key(checker, source, path, owner, input, offset);
    } else if node.kind == ExpressionKind.Array || node.kind == ExpressionKind.Object {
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
        } else if node.kind == ExpressionKind.Leaf && initializer >= 0 && nodes[initializer].kind == ExpressionKind.Class {
            let class .= checker.local_classes[nodes[initializer].alternate];
            var display = Diagnostics {};
            display.text.append("typeof ");
            append_token(source, if class.anonymous { node.token } else { class.name }, display.text);
            invalid_index_key(checker, source, path, offset, display.text[..]);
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
        } else if initializer >= 0 && node.kind == ExpressionKind.Leaf {
            check_inferred_record_key(checker, source, path, owner, input, offset);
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
            // Typed records check symbol keys against their members in check_computed_binding.
            if !circular && annotated && checker.type_members[annotation.start].kind == TypeSyntaxKind.Object &&
               checker.type_members[annotation.start].base_end == annotation.end && spells(source, token, "symbol") { return; }
            invalid_index_key(checker, source, path, key.token.start,
                              if checker.type_members[first].unique_symbol { "unique symbol" } else { source[token.start..token.end] });
        }
    } else if circular || (local_reference(checker, input) < 0 && flow_value_binding(checker, source, checker.declarations[owner], name) < 0 &&
               !contains(checker.imports, name) && !global_binding(checker, name).has_value &&
               find_parameter(checker, source, checker.declarations[owner], name) < 0 &&
               arrow_parameter(checker, source, nodes, owner, name) < 0 && !standard_value(checker.libraries, name)) {
        // A self-referencing key in an object binding is checked with the
        // empty object type. An unresolved external key still has type any.
        let key_type = if circular && (inferred_object || annotated) { "{}" } else { "any" };
        invalid_index_key(checker, source, path, key.token.start, key_type);
    }
}
