import hash_table;

// A simple computed class field with a broad key contributes an index type.
// String indexes include named and numeric fields, while number indexes
// include only numeric fields. Complex computed names are checked against
// that union and do not contribute to it.
fn inferred_class_index(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64, key: u8,
                        static: bool = false) -> u8 {
    let expressions = checker.expressions;
    var found = false;
    var types = TYPE_NEVER;
    for index in owner + 1..owner + 1 + checker.declarations[owner].class_member_count {
        let field .= checker.declarations[index];
        if field.static_member != static || field.static_block || spells(source, field.name, "constructor") ||
           source[field.name.start] == '#' { continue; }
        var numeric = numeric_index_property(source, field.name);
        if field.computed_key >= 0 {
            if !simple_class_key(source, expressions, field.computed_key) { continue; }
            let name .= expressions[field.computed_key];
            if name.kind == ExpressionKind.Leaf && name.token.kind != TokenKind.Identifier {
                numeric = numeric_index_property(source, name.token);
            } else {
                let mask = check_expression(checker, source, path, checker.declarations, expressions,
                                            owner, field.computed_key, false);
                if mask == TYPE_UNKNOWN {
                    if untyped_index_key(checker, source, expressions, owner, field.computed_key).start == 0 { continue; }
                    if key != TYPE_NUMBER { continue; }
                    numeric = true;
                    found = true;
                } else {
                    numeric = mask == TYPE_NUMBER;
                    let domain = if numeric { TYPE_NUMBER } else { TYPE_STRING };
                    if domain == key && (name.kind == ExpressionKind.Property || mask == (TYPE_STRING | TYPE_NUMBER) ||
                       wide_index_key(checker, source, expressions, owner, field.computed_key, mask)) { found = true; }
                }
            }
        }
        if key == TYPE_NUMBER && !numeric { continue; }
        let value = checker.values[index].types;
        if field.function_declaration || value == TYPE_UNKNOWN { return TYPE_UNKNOWN; }
        types = union_types(types, value);
    }
    return if found { types } else { TYPE_UNKNOWN };
}

// Dynamic computed names contribute one index signature to the object.
// Compare its widened value union at the binding, in target declaration order.
fn check_computed_index_assignment(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                                   object: const Expression&, context: Span, key: u8) -> bool {
    if owner < 0 || object.kind != ExpressionKind.Object || object.object_spread ||
       (key != TYPE_STRING && key != TYPE_NUMBER) || context.end != context.start + 1 { return false; }
    let binding .= checker.declarations[owner];
    let expressions = checker.expressions;
    if binding.initializer < 0 || expressions[ungroup(expressions, binding.initializer)].token.start != object.token.start ||
       binding.type_start != context.start || binding.type_end != context.end ||
       binding.name.kind != TokenKind.Identifier { return false; }
    let target = annotated_record(checker, source, owner, context.start, context.end);
    if target.interface_index < 0 || target.parameters.start != target.parameters.end { return false; }
    var actual = TYPE_UNKNOWN;
    var next = object.left;
    while next >= 0 {
        let field .= expressions[next];
        if field.left < 0 || field.alternate < 0 { return false; }
        let computed .= expressions[ungroup(expressions, field.alternate)];
        if computed.kind != ExpressionKind.Unary && computed.kind != ExpressionKind.Binary { return false; }
        let item .= expressions[ungroup(expressions, field.left)];
        if item.kind != ExpressionKind.Leaf { return false; }
        let value = literal_type(source, item.token);
        if value == TYPE_UNKNOWN || value == TYPE_NULL ||
           check_computed_key(checker, source, path, checker.declarations, expressions, owner,
                              field.token, field.alternate, false) != key { return false; }
        actual |= value;
        next = field.right;
    }
    let members = checker.type_members;
    var at = target.fields.start;
    var expected = TYPE_UNKNOWN;
    var index_key = TYPE_UNKNOWN;
    while at < target.fields.end {
        let field .= members[at];
        if field.kind != TypeSyntaxKind.IndexSignature || field.arguments != 1 || field.invalid_index_parameter ||
           field.base_end != at + 2 || field.end != field.base_end + 1 { return false; }
        let index = broad_index_keys(source, members, at + 1, field.base_end);
        let value = primitive_type(source, members[field.base_end].token);
        if value == TYPE_UNKNOWN || (index != TYPE_STRING && index != TYPE_NUMBER) { return false; }
        if expected == TYPE_UNKNOWN && (index == key || index == TYPE_STRING) &&
           !assignable(actual, value, checker.strict_null_checks) {
            index_key = index;
            expected = value;
        }
        at = field.end;
    }
    if expected == TYPE_UNKNOWN { return false; }
    var display = Diagnostics {};
    display.text.append("{ [x: ");
    append_type(display, key);
    display.text.append("]: ");
    append_type(display, actual);
    display.text.append("; }");
    let name = members[context.start].token;
    report_assignment_difference(checker, source, path, binding.name.start, display.text, source[name.start..name.end], false);
    let message = checker.diagnostics;
    message.text.append("  '");
    append_type(message, key);
    if index_key != key { message.text.append("' and '"); append_type(message, index_key); }
    message.text.append("' index signatures are incompatible.\n    Type '");
    append_type(message, actual);
    message.text.append("' is not assignable to type '");
    append_type(message, expected);
    message.text.append("'.\n");
    append_union_mismatch(message, actual, expected, false, "", "    ");
    return true;
}

fn class_index_difference(checker: Checker&, source: const u8[:], origin: i64, base: i64) -> const u8[:], u8, u8 {
    if checker.all_declarations[origin].class_index_start >= 0 {
        let keys: u8[3] = [TYPE_STRING, TYPE_NUMBER, INDEX_SYMBOL_KEY];
        for key in keys {
            let actual, _, _ = class_index_signature(checker, source, origin, false, key, "", true);
            if actual == TYPE_UNKNOWN { continue; }
            let expected, _, _ = class_index_signature(checker, source, base, false, key, "", true);
            if expected == TYPE_UNKNOWN || assignable(actual, expected, checker.strict_null_checks) { continue; }
            let name = if key == TYPE_STRING { "string" } else if key == TYPE_NUMBER { "number" } else { "symbol" };
            return name, actual, expected;
        }
    }
    return "", TYPE_UNKNOWN, TYPE_UNKNOWN;
}

fn append_index_value(checker: Checker&, source: const u8[:], span: Span, types: u8, display: Diagnostics&) {
    if !discriminant_literals(checker, source, span) {
        append_type(display, types);
        return;
    }
    for index in span.start..span.end {
        if index > span.start { display.text.append(" | "); }
        append_assignment_literal(source, checker.type_members[index].token, display);
    }
}

fn check_index_pair(checker: Checker&, source: const u8[:], path: const u8[:], offset: i64,
                    numeric: u8, text: u8, from: Span, to: Span) {
    if numeric == TYPE_UNKNOWN || text == TYPE_UNKNOWN {
        if from.start >= from.end || to.start >= to.end { return; }
        let signature = TypeSyntax { kind: TypeSyntaxKind.IndexSignature, token: checker.type_members[to.start].token,
                                     base_end: to.start, end: to.end };
        check_structured_index(checker, source, path, offset, "", "string", from, numeric, signature, text, false, true);
        return;
    }
    if assignable(numeric, text, checker.strict_null_checks) {
        if !discriminant_literals(checker, source, to) || from.start >= from.end { return; }
        var matched = true;
        for index in from.start..from.end {
            let part .= checker.type_members[index];
            if part.kind != TypeSyntaxKind.Name || part.end != index + 1 ||
               annotation_member_type(source, part.token) == TYPE_UNKNOWN { return; }
            if !literal_target_accepts(checker, source, to, part.token) { matched = false; }
        }
        if matched { return; }
    }
    var actual = Diagnostics {};
    var expected = Diagnostics {};
    append_index_value(checker, source, from, numeric, actual);
    append_index_value(checker, source, to, text, expected);
    seek_diagnostic(checker, source, offset);
    report_incompatible_number_index(checker.diagnostics, path, checker.position, actual.text, expected.text);
    checker.failed = true;
}

fn check_class_index_pair(checker: Checker&, source: const u8[:], path: const u8[:], origin: i64, signature: i64) {
    let item .= checker.type_members[signature];
    let keys = broad_index_keys(source, checker.type_members, signature + 1, item.base_end);
    if (keys & (TYPE_NUMBER | TYPE_STRING)) == 0 { return; }
    var numeric, has_number, number_index = class_index_signature(checker, source, origin, item.static_index, TYPE_NUMBER, "", true);
    var text, has_string, string_index = class_index_signature(checker, source, origin, item.static_index, TYPE_STRING, "", true);
    let owner = origin - checker.declaration_base;
    if !has_number && string_index == signature {
        numeric = inferred_class_index(checker, source, path, owner, TYPE_NUMBER, item.static_index);
    }
    if !has_string && number_index == signature {
        text = inferred_class_index(checker, source, path, owner, TYPE_STRING, item.static_index);
    }
    if numeric == TYPE_UNKNOWN && number_index < 0 { return; }
    if (text == TYPE_UNKNOWN && string_index < 0) || number_index == string_index { return; }
    // Prefer the numeric declaration, unless it came from the base class.
    if number_index != signature {
        if string_index != signature { return; }
        var own = checker.all_declarations[origin].class_index_start;
        while own >= 0 {
            if own == number_index { return; }
            own = checker.type_members[own].argument_end;
        }
    }
    let empty = TypeSyntax { kind: TypeSyntaxKind.IndexSignature, token: item.token };
    let number = if number_index >= 0 { checker.type_members[number_index] } else { empty };
    let string = if string_index >= 0 { checker.type_members[string_index] } else { empty };
    check_index_pair(checker, source, path, item.index_signature_start, numeric, text,
                     Span { start: number.base_end, end: number.end }, Span { start: string.base_end, end: string.end });
}

// The first declaration of a property in the derived-to-base walk wins.
// Inherited properties are checked at the new index signature's location.
fn check_inherited_index_members(checker: Checker&, source: const u8[:], path: const u8[:],
                                 origin: i64, signature: i64) {
    let item .= checker.type_members[signature];
    var seen = HashTable<const u8[:], bool> {};
    var current = origin;
    var remaining = checker.declarations.len;
    while current >= checker.declaration_base && current < checker.declaration_base + checker.declarations.len && remaining > 0 {
        let base = current - checker.declaration_base;
        let declaration .= checker.declarations[base];
        if !declaration.class_declaration { break; }
        for index in base + 1..base + 1 + declaration.class_member_count {
            let field .= checker.declarations[index];
            if field.static_member != item.static_index || field.static_block { continue; }
            let key = if field.computed_key >= 0 && checker.expressions[field.computed_key].kind == ExpressionKind.Leaf {
                checker.expressions[field.computed_key].token
            } else { field.name };
            let name = object_member_name(source, key);
            if contains(seen, name) { continue; }
            insert(seen, name, true);
            if current != origin { check_class_index_member(checker, source, path, origin, index, signature); }
        }
        let heritage = get(checker.class_heritage, current);
        if heritage == null { break; }
        current = heritage.base;
        remaining -= 1;
    }
}

// An index signature constrains each named property as a whole. Preserve
// complete annotations for object, tuple and function types in TS2411.
fn index_property_display(checker: Checker&, source: const u8[:], syntax: Span, types: u8,
                          optional: bool, display: Diagnostics&) -> bool {
    if syntax.start < syntax.end {
        let node .= checker.type_members[syntax.start];
        if node.kind == TypeSyntaxKind.Tuple && node.base_end == syntax.end {
            return append_simple_tuple_type(checker, source, syntax, display.text);
        }
        if node.kind == TypeSyntaxKind.Name && syntax.start + 1 == syntax.end && !node.keyof {
            if types == TYPE_UNKNOWN || enum_annotation_reference(checker, source, syntax).origin >= 0 {
                append_token(source, node.token, display.text);
                if optional { display.text.append(" | undefined"); }
                return true;
            }
            if append_assignment_literal(source, node.token, display) {
                if optional { display.text.append(" | undefined"); }
                return true;
            }
        }
    }
    if types != TYPE_UNKNOWN {
        let strip = !checker.strict_null_checks && (types & ~TYPE_NULLISH) != 0;
        append_type(display, if strip { types & ~TYPE_NULLISH } else { types });
        return true;
    }
    return append_jsx_prop_annotation(checker, source, checker.declarations, syntax, optional, display);
}

fn index_object_mismatch(checker: Checker&, source: const u8[:], value: Span, target: Span) -> bool {
    let nodes = checker.type_members;
    var shared = false;
    var weak = false;
    var at = target.start + 1;
    while at < target.end {
        let field .= nodes[at];
        if field.kind == TypeSyntaxKind.ObjectProperty {
            let name = object_member_name(source, field.token);
            let first, last = own_property_annotation(checker, source, name, value.start + 1, value.end);
            if first == last {
                if field.optional { weak = true; }
                if !field.optional && name != "toString" && name != "valueOf" { return true; }
            } else {
                shared = true;
                if nodes[first - 1].optional && !field.optional { return true; }
                let actual = ambient_primitive_type(source, nodes, first, last);
                let expected = ambient_primitive_type(source, nodes, field.base_end, field.end);
                if actual != TYPE_UNKNOWN && expected != TYPE_UNKNOWN &&
                   !assignable(actual, expected, checker.strict_null_checks) { return true; }
            }
        }
        at = field.end;
    }
    return weak && !shared && value.start + 1 < value.end;
}

fn index_object_type(checker: Checker&, source: const u8[:], syntax: Span, target: bool) -> bool {
    if syntax.start >= syntax.end { return false; }
    let head .= checker.type_members[syntax.start];
    if head.end != syntax.end || head.keyof { return false; }
    if head.base_end < syntax.end { return checker.type_members[syntax.end - 1].kind == TypeSyntaxKind.ArraySuffix; }
    if head.kind == TypeSyntaxKind.Object {
        if !target { return true; }
        var index = syntax.start + 1;
        while index < syntax.end {
            let member .= checker.type_members[index];
            if member.kind == TypeSyntaxKind.ObjectProperty {
                let key = object_member_name(source, member.token);
                if key != "toString" && key != "valueOf" && !contains_sorted_name(STRING_MEMBERS, key) &&
                   !contains_sorted_name(NUMBER_MEMBERS, key) { return true; }
            }
            index = member.end;
        }
        return false;
    }
    if head.kind == TypeSyntaxKind.Function || head.kind == TypeSyntaxKind.Tuple { return true; }
    if head.kind != TypeSyntaxKind.Name { return false; }
    let name = source[head.token.start..head.token.end];
    if name == "object" || (!target && name == "unknown") { return true; }
    if standard_assignment_annotation(checker, source, syntax).len > 0 {
        return !target || boxed_primitive(name).len == 0;
    }
    let alias = get(checker.aliases, name);
    if alias == null { return false; }
    let declaration .= checker.declarations[alias];
    if !target { return declaration.class_declaration || declaration.interface_type; }
    if declaration.class_declaration {
        for index in alias + 1..alias + 1 + declaration.class_member_count {
            let field .= checker.declarations[index];
            if field.static_member || field.computed_key >= 0 || scan_spells(source, field.name.end, "?") { continue; }
            let key = object_member_name(source, field.name);
            if key != "constructor" && key != "toString" && key != "valueOf" &&
               !contains_sorted_name(STRING_MEMBERS, key) && !contains_sorted_name(NUMBER_MEMBERS, key) { return true; }
        }
    }
    return false;
}

fn index_method_mismatch(checker: Checker&, source: const u8[:], index: i64, signature: TypeSyntax,
                         required: Diagnostics&) -> bool {
    let syntax = Span { start: signature.base_end, end: signature.end };
    let target, construct, _ = assignment_signature(checker, source, syntax);
    let result = target.returns;
    if construct || target.generic_count > 0 || result.start >= result.end { return false; }
    let nodes = checker.type_members;
    let expected = ambient_primitive_type(source, nodes, result.start, result.end);
    if expected == TYPE_VOID || !index_property_display(checker, source, syntax, TYPE_UNKNOWN, false, required) {
        return false;
    }
    let field .= checker.declarations[index];
    let annotated = field.type_start < field.type_end;
    let returned = if annotated || field.body < 0 { -1 } else { sole_block_return(checker, field.body) };
    if expected != TYPE_UNKNOWN {
        var actual = ambient_primitive_type(source, nodes, field.type_start, field.type_end);
        if returned >= 0 {
            let literal = literal_assignment_field(checker, source, returned);
            if literal.array { return true; }
            actual = literal.types;
        } else if !annotated && field.body >= 0 && checker.statements[field.body].child < 0 { actual = TYPE_VOID; }
        return actual != TYPE_UNKNOWN && !assignable(actual, expected, checker.strict_null_checks);
    }
    let head .= nodes[result.start];
    if head.base_end != result.end { return false; }
    if head.kind == TypeSyntaxKind.Object {
        if annotated {
            let from = Span { start: field.type_start, end: field.type_end };
            return nodes[from.start].kind == TypeSyntaxKind.Object && nodes[from.start].base_end == from.end &&
                   index_object_mismatch(checker, source, from, result);
        }
        if returned < 0 { return false; }
        let value .= checker.expressions[ungroup(checker.expressions, returned)];
        if value.kind != ExpressionKind.Object { return false; }
        var at = result.start + 1;
        while at < result.end {
            let prop .= nodes[at];
            if prop.kind != TypeSyntaxKind.ObjectProperty { return false; }
            let key = object_member_name(source, prop.token);
            let member = object_literal_property(source, checker.expressions, value.left, key);
            if member < 0 {
                if !prop.optional && !object_prototype_property(key) { return true; }
            } else {
                let supplied = literal_assignment_field(checker, source, member);
                let wanted = assignment_field_type(checker, source, Span { start: prop.base_end, end: prop.end });
                if supplied.types != TYPE_UNKNOWN && wanted.types != TYPE_UNKNOWN &&
                   (supplied.array != wanted.array || !assignable(supplied.types, wanted.types, checker.strict_null_checks)) {
                    return true;
                }
            }
            at = prop.end;
        }
        return false;
    }
    let to, _ = class_annotation_origin(checker, source, result.start, result.end);
    if to < checker.declaration_base || to >= checker.declaration_base + checker.declarations.len ||
       !checker.all_declarations[to].class_declaration { return false; }
    var from, _ = class_annotation_origin(checker, source, field.type_start, field.type_end);
    if returned >= 0 && checker.expressions[returned].construct {
        from = class_value_origin(checker, source, checker.expressions, index, checker.expressions[returned].left);
    }
    if from < checker.declaration_base || from >= checker.declaration_base + checker.declarations.len { return false; }
    let comparison = compare_class_fields(checker, source, from, to);
    return comparison.count > 0 || comparison.incompatible >= 0 || comparison.restriction.supplied >= 0;
}

fn index_method_type(checker: Checker&, source: const u8[:], field: const Declaration&, display: Diagnostics&) -> bool {
    if field.generator || field.async_function || field.generic_count != 0 { return false; }
    display.text.push('(');
    for index in field.parameter_start..field.parameter_end {
        let parameter .= checker.parameters[index];
        if parameter.binding >= 0 || parameter.default_value >= 0 { return false; }
        if index > field.parameter_start { display.text.append(", "); }
        if parameter.rest { display.text.append("..."); }
        append_token(source, parameter.name, display.text);
        if parameter.optional { display.text.push('?'); }
        display.text.append(": ");
        let annotation = Span { start: parameter.type_start, end: parameter.type_end };
        if annotation.start == annotation.end { display.text.append("any"); }
        else if !append_jsx_prop_annotation(checker, source, checker.declarations, annotation,
                                             parameter.optional && checker.strict_null_checks, display) { return false; }
    }
    display.text.append(") => ");
    if field.type_start < field.type_end {
        let result = Span { start: field.type_start, end: field.type_end };
        return append_jsx_prop_annotation(checker, source, checker.declarations, result, false, display);
    }
    if field.body < 0 { return false; }
    if checker.statements[field.body].child < 0 { display.text.append("void"); return true; }
    let returned = sole_block_return(checker, field.body);
    if returned < 0 { return false; }
    let value .= checker.expressions[ungroup(checker.expressions, returned)];
    if value.kind == ExpressionKind.Object {
        let record = AssignmentRecord { literal: value.left, empty_literal: value.left < 0 };
        return append_assignment_record(checker, source, record, display);
    }
    if value.construct && value.left >= 0 && checker.expressions[value.left].kind == ExpressionKind.Leaf {
        append_token(source, checker.expressions[value.left].token, display.text);
        return true;
    }
    let literal = literal_assignment_field(checker, source, returned);
    if literal.types == TYPE_UNKNOWN { return false; }
    append_assignment_field(display, literal);
    return true;
}

recursive fn index_value_mismatch(checker: Checker&, source: const u8[:], value: Span, target: Span, depth: i64) -> bool {
    if depth <= 0 || value.start >= value.end || target.start >= target.end { return false; }
    let nodes = checker.type_members;
    let left .= nodes[value.start];
    let right .= nodes[target.start];
    if left.base_end != value.end || right.base_end != target.end || left.keyof || right.keyof { return false; }
    if (left.kind != TypeSyntaxKind.Name && left.kind != TypeSyntaxKind.Object) ||
       (right.kind != TypeSyntaxKind.Name && right.kind != TypeSyntaxKind.Object) { return false; }
    if left.kind == TypeSyntaxKind.Name && spells(source, left.token, "any") { return false; }
    if right.kind == TypeSyntaxKind.Name && (spells(source, right.token, "any") || spells(source, right.token, "unknown")) {
        return false;
    }
    let actual = ambient_primitive_type(source, nodes, value.start, value.end);
    let expected = ambient_primitive_type(source, nodes, target.start, target.end);
    if expected != TYPE_UNKNOWN {
        if actual != TYPE_UNKNOWN { return !assignable(actual, expected, checker.strict_null_checks); }
        return index_object_type(checker, source, value, false);
    }
    if left.kind == TypeSyntaxKind.Name && spells(source, left.token, "unknown") {
        return checker.strict_null_checks || target.start + 1 < target.end;
    }
    if actual != TYPE_UNKNOWN {
        if actual == TYPE_NEVER || (!checker.strict_null_checks && (actual & ~TYPE_NULLISH) == 0) { return false; }
        let first, last = object_member_span(checker, source, checker.declarations, target.start, target.end);
        var index = first;
        while index < last {
            let member .= nodes[index];
            if member.kind == TypeSyntaxKind.IndexSignature {
                let keys = broad_index_keys(source, nodes, index + 1, member.base_end);
                if (keys & TYPE_STRING) != 0 { return true; }
                if (keys & TYPE_NUMBER) != 0 {
                    if actual != TYPE_STRING { return true; }
                    let element = ambient_primitive_type(source, nodes, member.base_end, member.end);
                    if element != TYPE_UNKNOWN && (element & TYPE_STRING) == 0 { return true; }
                }
            }
            index = member.end;
        }
        if first >= last { return index_object_type(checker, source, target, true); }
        let failed, _ = incompatible_primitive_fields(checker, source, Span { start: first, end: last }, actual);
        return failed != TYPE_UNKNOWN;
    }
    return named_index_mismatch(checker, source, value, target, depth - 1);
}

recursive fn named_index_mismatch(checker: Checker&, source: const u8[:], value: Span, target: Span, depth: i64 = 8) -> bool {
    let members = checker.type_members;
    let instance, many, _ = assignment_class(checker, source, value);
    let required, array, _ = assignment_class(checker, source, target);
    if instance >= 0 && required >= 0 && !many && !array {
        return !instance_assignable(checker, source, instance, required);
    }
    let right .= members[target.start];
    if right.kind == TypeSyntaxKind.Name && spells(source, right.token, "Object") && checker.strict_null_checks {
        let parameter = assignment_type_parameter(checker, source, value.start, value.end);
        if parameter < 0 { return false; }
        let constraint, _, known = assignment_constraint(checker, source, parameter, -1);
        return known && (constraint.len == 0 || constraint == "unknown");
    }
    let first, last = object_member_span(checker, source, checker.declarations, target.start, target.end);
    var at = first;
    while at < last {
        let field .= members[at];
        let index = at;
        at = field.end;
        if field.kind == TypeSyntaxKind.IndexSignature && depth > 0 {
            let start, end = object_member_span(checker, source, checker.declarations, value.start, value.end);
            let keys = broad_index_keys(source, members, index + 1, field.base_end);
            let wanted = Span { start: field.base_end, end: field.end };
            for key in [TYPE_NUMBER, TYPE_STRING] {
                if (keys & key) == 0 { continue; }
                let found = select_object_index(checker, source, checker.declarations, members, key, false, "", start, end);
                if found < 0 {
                    // Object literals have implicit index signatures. Interfaces
                    // require a declaration, except for a string-to-any target.
                    if key == TYPE_STRING && wanted.start + 1 == wanted.end && spells(source, members[wanted.start].token, "any") {
                        continue;
                    }
                    let declaration = local_record_declaration(checker, source, value, checker.type_owner);
                    if declaration >= 0 && checker.declarations[declaration].interface_type { return true; }
                    continue;
                }
                if found == index { continue; }
                let entry .= members[found];
                let supplied = Span { start: entry.base_end, end: entry.end };
                if index_value_mismatch(checker, source, supplied, wanted, depth) { return true; }
            }
        }
        if field.kind != TypeSyntaxKind.ObjectProperty || field.optional { continue; }
        let name = object_member_name(source, field.token);
        if object_prototype_property(name) { continue; }
        let presence, _ = object_property_presence(checker, source, checker.declarations, value, name, 12);
        if presence == PropertyPresence.Missing { return true; }
        let start, end = property_annotation_named(checker, source, checker.declarations, name, value.start, value.end);
        if start >= end {
            // An index signature permits a key without guaranteeing its presence.
            let begin, limit = object_member_span(checker, source, checker.declarations, value.start, value.end);
            if begin < limit && members[begin].kind == TypeSyntaxKind.IndexSignature { return true; }
            continue;
        }
        if members[start - 1].optional { return true; }
        let actual = ambient_primitive_type(source, members, start, end);
        let expected = ambient_primitive_type(source, members, field.base_end, field.end);
        if actual != TYPE_UNKNOWN && expected != TYPE_UNKNOWN && !assignable(actual, expected, checker.strict_null_checks) {
            return true;
        }
    }
    return false;
}

fn check_structured_index(checker: Checker&, source: const u8[:], path: const u8[:], offset: i64,
                          name: const u8[:], key: const u8[:], syntax: Span, actual: u8,
                          signature: TypeSyntax, expected: u8, optional: bool, pair: bool = false) {
    let target = Span { start: signature.base_end, end: signature.end };
    if target.start >= target.end { return; }
    if actual != TYPE_UNKNOWN && expected != TYPE_UNKNOWN {
        if assignable(actual, expected, checker.strict_null_checks) { return; }
    } else if actual != TYPE_UNKNOWN {
        if actual == TYPE_NEVER || (!checker.strict_null_checks && (actual & ~TYPE_NULLISH) == 0) { return; }
        if checker.type_members[target.start].kind == TypeSyntaxKind.Object {
            let fields = Span { start: target.start + 1, end: target.end };
            if fields.start == fields.end && (actual & (TYPE_NULLISH | TYPE_VOID)) == 0 { return; }
            let failed, _ = incompatible_primitive_fields(checker, source, fields, actual);
            if failed == TYPE_UNKNOWN { return; }
        } else if !index_object_type(checker, source, target, true) { return; }
    } else if expected != TYPE_UNKNOWN {
        if !index_object_type(checker, source, syntax, false) { return; }
    } else {
        if syntax.start >= syntax.end { return; }
        let left .= checker.type_members[syntax.start];
        let right .= checker.type_members[target.start];
        if left.base_end != syntax.end || right.base_end != target.end { return; }
        if left.kind == TypeSyntaxKind.Object && right.kind == TypeSyntaxKind.Object {
            if !index_object_mismatch(checker, source, syntax, target) { return; }
        } else if pair && (left.kind == TypeSyntaxKind.Name || left.kind == TypeSyntaxKind.Object) &&
                  (right.kind == TypeSyntaxKind.Name || right.kind == TypeSyntaxKind.Object) {
            if !named_index_mismatch(checker, source, syntax, target) { return; }
        } else if left.kind == TypeSyntaxKind.Function && right.kind == TypeSyntaxKind.Function {
            var detail = Diagnostics {};
            let item = TypeSyntax { kind: TypeSyntaxKind.ObjectProperty, token: left.token,
                                    base_end: syntax.start, end: syntax.end };
            if !inherited_signature_difference(checker, source, item, signature, detail) { return; }
        } else if left.kind != TypeSyntaxKind.Function || right.kind != TypeSyntaxKind.Object ||
                  !index_object_mismatch(checker, source, Span { start: 0, end: 0 }, target) { return; }
    }
    var supplied = Diagnostics {};
    var required = Diagnostics {};
    if !index_property_display(checker, source, syntax, actual, optional, supplied) ||
       !index_property_display(checker, source, target, expected, false, required) { return; }
    seek_diagnostic(checker, source, offset);
    if pair { report_incompatible_number_index(checker.diagnostics, path, checker.position, supplied.text, required.text); }
    else {
        report_incompatible_index_property(checker.diagnostics, path, checker.position, name, key,
                                           actual, expected, supplied.text, required.text);
    }
    checker.failed = true;
}
