import hash_table;

struct IndexedUnionMember {
    missing: Span = Span { start: 0, end: 0 },
    readonly: bool = false,
    types: u8 = TYPE_UNKNOWN,
}

// Explicit members take precedence over index signatures in each branch.
// A numeric key uses a number index before falling back to a string index.
fn indexed_union_member(checker: Checker&, source: const u8[:], owner: i64, root: i64, span: Span,
                        key: Token, symbol: bool = false) -> IndexedUnionMember {
    let empty = IndexedUnionMember {};
    let nodes = checker.type_members;
    if span.start >= span.end || nodes[span.start].end >= span.end ||
       nodes[span.start].kind != TypeSyntaxKind.Object ||
       !ambient_union_receiver(checker, source, owner, root) ||
       !unrefined_object_receiver(checker, source, checker.declarations, checker.expressions, owner, root) { return empty; }
    let name = object_member_name(source, key);
    if !symbol && object_prototype_property(name) { return empty; }
    let numeric = !symbol && numeric_index_property(source, key);
    var result = IndexedUnionMember {};
    var indexed = false;
    var known = true;
    var at = span.start;
    while at < span.end {
        let part .= nodes[at];
        if part.kind != TypeSyntaxKind.Object || part.end <= at || part.end > span.end || part.base_end != part.end ||
           part.intersection || part.keyof { return empty; }
        var field = at + 1;
        var found = -1;
        var number = -1;
        var string_index = -1;
        while field < part.end {
            let item .= nodes[field];
            if item.end <= field || item.end > part.end { return empty; }
            if item.kind == TypeSyntaxKind.IndexSignature {
                if item.arguments != 1 || item.invalid_index_parameter || item.base_end != field + 2 { return empty; }
                let domain = broad_index_keys(source, nodes, field + 1, item.base_end);
                if domain == TYPE_NUMBER { number = field; }
                else if domain == TYPE_STRING { string_index = field; }
                else { return empty; }
                indexed = true;
            } else if item.kind == TypeSyntaxKind.ObjectProperty {
                if !symbol && object_member_name(source, item.token) == name { found = field; }
            } else if item.kind == TypeSyntaxKind.ComputedProperty {
                if symbol && spells(source, item.token, name) { found = field; }
                else if resolved_property_literal(checker, source, item).kind != TokenKind.End { return empty; }
            } else { return empty; }
            field = item.end;
        }
        if found < 0 && !symbol { found = if numeric && number >= 0 { number } else { string_index }; }
        if found < 0 {
            if result.missing.start == result.missing.end { result.missing = Span { start: at, end: part.end }; }
        } else {
            let entry .= nodes[found];
            if entry.readonly_property { result.readonly = true; }
            let start = if entry.kind == TypeSyntaxKind.IndexSignature { entry.base_end } else { found + 1 };
            let field_type = assignment_field_type(checker, source, Span { start: start, end: entry.end });
            if entry.optional || entry.object_accessor != 0 || field_type.array || field_type.types == TYPE_UNKNOWN { known = false; }
            result.types |= field_type.types;
        }
        at = part.end;
    }
    if !indexed { return empty; }
    if !known { result.types = TYPE_UNKNOWN; }
    return result;
}

fn check_union_index_key(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64, access: i64) -> bool {
    let expressions = checker.expressions;
    let element .= expressions[access];
    let root = ungroup(expressions, element.left);
    let index = ungroup(expressions, element.right);
    if !checker.no_implicit_any || owner < 0 || expressions[root].kind != ExpressionKind.Leaf ||
       expressions[index].kind != ExpressionKind.Leaf { return false; }
    let key = expressions[index].token;
    let symbol = key.kind == TokenKind.Identifier;
    if !symbol && key.kind != TokenKind.Number && key.kind != TokenKind.String { return false; }
    let annotation = literal_reference_annotation(checker, source, owner, root);
    if !signature_atom(checker, annotation) { return false; }
    let span = contextual_type_span(checker, source, annotation.start, annotation.end);
    if span.start >= span.end || checker.type_members[span.start].end >= span.end ||
       (symbol && symbol_source(checker, source, owner, index) != SymbolSource.Unique) { return false; }
    let member = indexed_union_member(checker, source, owner, root, span, key, symbol);
    if member.missing.start >= member.missing.end { return false; }
    let alias = object_member_name(source, checker.type_members[annotation.start].token);
    let name = object_member_name(source, key);
    var label = Diagnostics {};
    if symbol { label.text.push('['); }
    label.text.append(name);
    if symbol { label.text.push(']'); }
    seek_diagnostic(checker, source, expression_start(expressions, access));
    report_missing_object_index(checker.diagnostics, path, checker.position, alias,
                                if symbol { "unique symbol" } else { name }, label.text, key.kind == TokenKind.String, "");
    checker.failed = true;
    return true;
}

// A numeric index shared with string is read-only. A narrowed class or
// interface can still be writable, but an unassigned read uses the full
// declared union even on the non-string side of a typeof guard.
fn check_string_union_write(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                            target: i64, annotation: Span) {
    if !signature_atom(checker, annotation) { return; }
    let members = checker.type_members;
    let alias = object_member_name(source, members[annotation.start].token);
    let entry = get(checker.aliases, alias);
    if entry == null || !checker.declarations[entry].alias { return; }
    let union = contextual_type_span(checker, source, annotation.start, annotation.end);
    if union.start + 2 != union.end || members[union.start + 1].intersection ||
       !signature_atom(checker, Span { start: union.start, end: union.start + 1 }) ||
       !signature_atom(checker, Span { start: union.start + 1, end: union.end }) { return; }
    var at = union.start;
    if spells(source, members[at].token, "string") { at += 1; }
    else if !spells(source, members[at + 1].token, "string") { return; }
    let expressions = checker.expressions;
    let root = ungroup(expressions, expressions[target].left);
    if expressions[root].kind != ExpressionKind.Leaf { return; }
    let binding = module_value_reference(checker, source, expressions, owner, root);
    if binding >= 0 {
        let scope .= checker.declarations[owner];
        if binding >= owner || !scope.executable_statement || checker.arrow_scopes.len > 0 { return; }
        let variable .= checker.declarations[binding];
        // A module alias need not have a flow slot. Without a saved fact,
        // only use the ambient type for a direct, unguarded assignment.
        if variable.ambient {
            let statement .= checker.statements[scope.body];
            if statement.kind != StatementKind.Assignment || statement.child != target ||
               !unrefined_object_receiver(checker, source, checker.declarations, expressions, owner, root) { return; }
        } else if !checker.strict_null_checks ||
                  !unassigned_module_read(checker, source, owner, binding, root, false, false, false) { return; }
    } else {
        let slot = saved_flow_slot(checker, source, checker.declarations[owner], expressions, root);
        if slot < checker.locals.len || slot >= checker.locals.len + checker.parameters.len ||
           !unrefined_object_receiver(checker, source, checker.declarations, expressions, owner, root) { return; }
    }
    let origin, _ = class_annotation_origin(checker, source, at, at + 1);
    if origin < checker.declaration_base || origin >= checker.declaration_base + checker.declarations.len { return; }
    let shape .= checker.all_declarations[origin];
    if shape.generic_count != 0 { return; }
    if shape.class_declaration {
        let _, found, _ = class_index_signature(checker, source, origin, false, TYPE_NUMBER, "", true);
        if !found { return; }
    } else if shape.interface_type {
        let selected = find_object_index(checker, source, checker.declarations, members, TYPE_NUMBER, false, "",
                                         shape.type_start, shape.type_end);
        if selected.priority != 2 { return; }
    } else { return; }
    seek_diagnostic(checker, source, expression_start(expressions, target));
    report_readonly_index_signature(checker.diagnostics, path, checker.position, alias, "", TYPE_NUMBER, TYPE_UNKNOWN);
    checker.failed = true;
}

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

fn literal_class_key_field(checker: Checker&, source: const u8[:], owner: i64, key: const Expression&) -> bool {
    let parent = checker.this_class;
    if parent < 0 || owner < 0 || key.kind != ExpressionKind.Property { return false; }
    let receiver .= checker.expressions[key.left];
    if receiver.kind != ExpressionKind.Leaf { return false; }
    let through_this = spells(source, receiver.token, "this");
    if !through_this && !spells(source, receiver.token, object_member_name(source, checker.declarations[parent].name)) { return false; }
    for i in parent + 1..parent + 1 + checker.declarations[parent].class_member_count {
        let field .= checker.declarations[i];
        if field.static_member != (!through_this || checker.declarations[owner].static_member) || field.function_declaration ||
           !spells(source, field.name, object_member_name(source, key.token)) { continue; }
        let _, readonly = member_modifiers(source, field.statement_start, field.name.start);
        return (field.type_start + 1 == field.type_end && checker.type_members[field.type_start].token.kind == TokenKind.String) ||
               (readonly && field.type_start == field.type_end && field.initializer >= 0 &&
                checker.expressions[field.initializer].token.kind == TokenKind.String);
    }
    return false;
}

// A single broad computed key gives the initializer a string index
// signature. Getters and setters contribute their value type, while a
// method contributes its call signature.
fn check_single_computed_field(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                               object: const Expression&, member: const Expression&) {
    if owner < 0 { return; }
    let binding .= checker.declarations[owner];
    let expressions = checker.expressions;
    let nodes = checker.type_members;
    let first = binding.type_start;
    let last = binding.type_end;
    if !binding.class_member || binding.function_declaration || binding.initializer < 0 || first >= last ||
       expressions[ungroup(expressions, binding.initializer)].token.start != object.token.start { return; }
    let key .= expressions[ungroup(expressions, member.alternate)];
    if key.kind != ExpressionKind.Property || literal_class_key_field(checker, source, owner, key) ||
       computed_context_name(checker, source, expressions, owner, member.alternate).len > 0 { return; }
    let indexed = nodes[first].kind == TypeSyntaxKind.Object && first + 4 == last;
    var expected = TYPE_UNKNOWN;
    if indexed {
        let index .= nodes[first + 1];
        if index.kind != TypeSyntaxKind.IndexSignature || index.arguments != 1 || index.invalid_index_parameter ||
           index.base_end != first + 3 || index.end != last ||
           broad_index_keys(source, nodes, first + 2, index.base_end) != TYPE_STRING { return; }
        expected = primitive_type(source, nodes[index.base_end].token);
    } else if first + 1 == last && nodes[first].kind == TypeSyntaxKind.Name {
        expected = primitive_type(source, nodes[first].token);
    }
    if expected != TYPE_STRING && expected != TYPE_NUMBER && expected != TYPE_BOOLEAN && expected != TYPE_BIGINT { return; }
    let value .= expressions[ungroup(expressions, member.left)];
    var actual = TYPE_UNKNOWN;
    var callable = false;
    var display = Diagnostics {};
    let receiver .= expressions[key.left];
    if expressions[member.alternate].kind == ExpressionKind.Property && receiver.kind == ExpressionKind.Leaf &&
       receiver.token.kind == TokenKind.Identifier && !spells(source, receiver.token, "this") {
        display.text.append("{ [");
        append_token(source, receiver.token, display.text);
        display.text.push('.');
        append_token(source, key.token, display.text);
        display.text.append("]: ");
    } else { display.text.append("{ [x: string]: "); }
    let start = display.text.len;
    if value.kind == ExpressionKind.Leaf {
        actual = literal_type(source, value.token);
    } else if value.kind == ExpressionKind.ObjectMethod {
        let method .= checker.local_classes[value.alternate];
        if method.async_function || method.generator || method.method_body < 0 || method.generic_start < method.generic_end { return; }
        if method.accessor == 's' {
            if method.parameter_end != method.parameter_start + 1 { return; }
            let parameter .= checker.parameters[method.parameter_start];
            if parameter.type_start + 1 != parameter.type_end { return; }
            actual = primitive_type(source, nodes[parameter.type_start].token);
        } else {
            callable = method.accessor == 0;
            if callable && !append_index_method_parameters(checker, source, method, display) { return; }
            if method.type_start < method.type_end {
                if method.type_start + 1 != method.type_end { return; }
                actual = primitive_type(source, nodes[method.type_start].token);
            } else {
                let body .= expressions[method.method_body];
                let result = sole_return_expression(checker, body);
                if result >= 0 && expressions[result].kind == ExpressionKind.Leaf { actual = literal_type(source, expressions[result].token); }
                else if callable && body.body >= 0 && checker.statements[body.body].child < 0 { actual = TYPE_VOID; }
            }
        }
    }
    if actual == TYPE_UNKNOWN || (actual & TYPE_NULLISH) != 0 || (indexed && !callable && actual == expected) { return; }
    append_type(display, actual);
    let end = display.text.len;
    display.text.append("; }");
    var wanted = Diagnostics {};
    if indexed {
        if !append_index_target(checker, source, nodes[first + 1], TYPE_STRING, wanted) { return; }
    } else { append_type(wanted, expected); }
    report_assignment_difference(checker, source, path, binding.name.start, display.text, wanted.text, false);
    if indexed {
        let message = checker.diagnostics;
        message.text.append("  'string' index signatures are incompatible.\n    Type '");
        message.text.append(display.text[start..end]);
        message.text.append("' is not assignable to type '");
        append_type(message, expected);
        message.text.append("'.\n");
    }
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

// Compare the declared signature itself. Looking up an inherited signature
// here would compare the base with its own unsubstituted value type.
fn own_contract_index(checker: Checker&, source: const u8[:], owner: i64, symbols: bool = false) -> i64, u8 {
    let declaration .= checker.declarations[owner];
    let nodes = checker.type_members;
    var index = declaration.class_index_start;
    if declaration.interface_type {
        let fields = declaration_type_shape(nodes, declaration);
        index = interface_heritage_end(nodes, fields.start, fields.end);
        if index >= fields.end || nodes[index].end != fields.end { return -1, TYPE_UNKNOWN; }
    } else if !declaration.class_declaration || declaration.class_member_count != 0 ||
              index < 0 || nodes[index].argument_end >= 0 { return -1, TYPE_UNKNOWN; }
    let signature .= nodes[index];
    if signature.kind != TypeSyntaxKind.IndexSignature || signature.static_index || signature.invalid_index_parameter ||
       signature.arguments != 1 || signature.base_end + 1 != signature.end ||
       !signature_atom(checker, Span { start: signature.base_end, end: signature.end }) { return -1, TYPE_UNKNOWN; }
    let key = broad_index_keys(source, nodes, index + 1, signature.base_end);
    if key != TYPE_STRING && key != TYPE_NUMBER && !(symbols && key == INDEX_SYMBOL_KEY) { return -1, TYPE_UNKNOWN; }
    return signature.base_end, key;
}

// Required fields are displayed in declaration order, followed by those
// from the parent interface. Stop at an unresolved or cyclic base.
fn index_record_fields(checker: Checker&, source: const u8[:], owner: i64, supplied: i64,
                       required: i64, missing: Span[5]&, conflict: Diagnostics? = null) -> i64, bool {
    let nodes = checker.type_members;
    let actual = Span { start: supplied, end: supplied + 1 };
    let origin = local_record_declaration(checker, source, actual, owner);
    let scalar = primitive_type(source, nodes[supplied].token);
    if origin < 0 {
        if scalar != TYPE_NUMBER && scalar != TYPE_STRING && scalar != TYPE_BOOLEAN { return -1, false; }
    } else if !checker.declarations[origin].interface_type || checker.declarations[origin].generic_count > 0 {
        return -1, false;
    }
    var target = local_record_declaration(checker, source, Span { start: required, end: required + 1 }, owner);
    var count = 0;
    var compatible = true;
    for depth in 16 {
        if target < 0 { return -1, false; }
        if target == origin { return count, compatible; }
        let record .= checker.declarations[target];
        if !record.interface_type || record.generic_count > 0 { return -1, false; }
        let fields = declaration_type_shape(nodes, record);
        let first = interface_heritage_end(nodes, fields.start, fields.end);
        var index = first;
        while index < fields.end {
            let field .= nodes[index];
            if field.kind != TypeSyntaxKind.ObjectProperty || field.end <= index { return -1, false; }
            index = field.end;
            let key = object_member_name(source, field.token);
            if field.optional || object_prototype_property(key) { continue; }
            if origin < 0 {
                if contains_sorted_name(primitive_members(scalar), key) { continue; }
            } else {
                let start, end = property_annotation_named(checker, source, checker.declarations, key, actual.start, actual.end);
                if start < end {
                    let from = ambient_primitive_type(source, nodes, start, end);
                    let to = ambient_primitive_type(source, nodes, field.base_end, field.end);
                    if conflict != null && compatible && !nodes[start - 1].optional &&
                       !assignable(from, to, checker.strict_null_checks) &&
                       (from == TYPE_NUMBER || from == TYPE_BOOLEAN || from == TYPE_STRING) &&
                       (to == TYPE_NUMBER || to == TYPE_BOOLEAN || to == TYPE_STRING) {
                        conflict.text.append("        Types of property '");
                        conflict.text.append(key);
                        conflict.text.append("' are incompatible.\n          Type '");
                        append_type(conflict, from);
                        conflict.text.append("' is not assignable to type '");
                        append_type(conflict, to);
                        conflict.text.append("'.\n");
                    }
                    if nodes[start - 1].optional || !assignable(from, to, checker.strict_null_checks) { compatible = false; }
                    continue;
                }
                if inherited_property_may_exist(checker, source, checker.declarations, key,
                    declaration_type_shape(nodes, checker.declarations[origin])) { return -1, false; }
            }
            if count < missing.len { missing[count] = Span { start: field.token.start, end: field.token.end }; }
            count += 1;
            compatible = false;
        }
        if first == fields.start { return count, compatible; }
        if first != fields.start + 1 { return -1, false; }
        target = local_record_declaration(checker, source, Span { start: fields.start, end: first }, target);
    }
    return -1, false;
}

// A field can inherit its index contract from a named interface even
// when neither class declares an index signature of its own.
fn check_index_field_override(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                              name: Token, base: i64, field: const Declaration&, original: const Declaration&) -> bool {
    let supplied = Span { start: field.type_start, end: field.type_end };
    let required = Span { start: original.type_start, end: original.type_end };
    if !signature_atom(checker, supplied) || !signature_atom(checker, required) ||
       field.function_declaration || original.function_declaration || field.static_member ||
       field.computed_key >= 0 || original.computed_key >= 0 || field.accessor != 0 || original.accessor != 0 ||
       scan_spells(source, field.name.end, "?") || scan_spells(source, original.name.end, "?") { return false; }
    let left = local_record_declaration(checker, source, supplied, owner);
    let right = local_record_declaration(checker, source, required, base - checker.declaration_base);
    if left < 0 || right < 0 || left == right || !checker.declarations[left].interface_type ||
       !checker.declarations[right].interface_type || checker.declarations[left].generic_count != 0 ||
       checker.declarations[right].generic_count != 0 { return false; }
    let from, key = own_contract_index(checker, source, left);
    let to, target = own_contract_index(checker, source, right);
    let nodes = checker.type_members;
    if from < 0 || to < 0 || key != target || primitive_type(source, nodes[from].token) != TYPE_UNKNOWN { return false; }
    var missing: Span[5] = default<Span[5]>();
    var conflict = Diagnostics {};
    let count, compatible = index_record_fields(checker, source, owner, from, to, missing, conflict);
    if compatible || count < 0 || (count == 0 && conflict.text.len == 0) { return false; }
    begin_contract_error(checker, source, path, field.name, name, checker.all_declarations[base].name);
    let message = checker.diagnostics;
    append_token(source, nodes[supplied.start].token, message.text);
    message.text.append("' is not assignable to type '");
    append_token(source, nodes[required.start].token, message.text);
    message.text.append("'.\n    '");
    append_type(message, key);
    message.text.append("' index signatures are incompatible.\n      ");
    let actual = object_member_name(source, nodes[from].token);
    let expected = object_member_name(source, nodes[to].token);
    if count > 0 {
        let shown = if count > 5 { 4 } else { count };
        report_missing_required_properties(message, "", checker.position, actual, expected, source,
                                           missing[..shown], count - shown, false, true);
    } else {
        message.text.append("Type '");
        message.text.append(actual);
        message.text.append("' is not assignable to type '");
        message.text.append(expected);
        message.text.append("'.\n");
        message.text.append(conflict.text);
    }
    return true;
}

fn check_index_contract(checker: Checker&, source: const u8[:], path: const u8[:],
                        owner: i64, base: i64, arguments: Span) {
    let derived .= checker.declarations[owner];
    let parent .= checker.declarations[base];
    let from, key = own_contract_index(checker, source, owner);
    if from < 0 { return; }
    let expected, required = own_contract_index(checker, source, base);
    if expected < 0 { return; }
    let nodes = checker.type_members;
    var to = expected;
    if parent.generic_count > 0 {
        if parent.generic_count != 1 || !signature_atom(checker, arguments) ||
           !spells(source, nodes[parent.generic_start].token, object_member_name(source, nodes[expected].token)) { return; }
        to = arguments.start;
    } else if arguments.start != arguments.end { return; }
    let actual = object_member_name(source, nodes[from].token);
    let target = object_member_name(source, nodes[to].token);
    let implementation = derived.class_declaration && parent.interface_type;
    let absent = key == TYPE_NUMBER && required == TYPE_STRING;
    let parameters = Span { start: derived.generic_start, end: derived.generic_end };
    let ordinal = type_parameter_index(source, nodes, parameters, Span { start: to, end: to + 1 });
    var missing: Span[5] = default<Span[5]>();
    var detail = Diagnostics {};
    if absent {
        // check_implemented_interface already reports missing non-generic signatures.
        if !implementation || derived.initializer >= 0 ||
           (derived.generic_count == 0 && parent.generic_count == 0) { return; }
        detail.text.append("Index signature for type 'string' is missing in type '");
        append_declared_generic_name(checker, source, derived, detail);
        detail.text.append("'.\n");
    } else if actual != target {
        var bound = -1;
        var count = 0;
        if ordinal >= 0 {
            // A value satisfying a bound need not be valid for every subtype of that bound.
            if actual == "any" || actual == "never" || derived.generic_count != 1 { return; }
            let constraint = parameter_constraint(checker, derived.generic_start);
            if !signature_atom(checker, constraint) { return; }
            let fields, compatible = index_record_fields(checker, source, owner, from, constraint.start, missing);
            if fields < 0 { return; }
            if compatible { bound = constraint.start; }
        } else {
            let fields, _ = index_record_fields(checker, source, owner, from, to, missing);
            count = fields;
        }
        if ordinal >= 0 || count > 0 {
            detail.text.push(39);
            append_type(detail, key);
            if key != required { detail.text.append("' and '"); append_type(detail, required); }
            detail.text.append("' index signatures are incompatible.\n    ");
            if ordinal >= 0 || primitive_type(source, nodes[from].token) != TYPE_UNKNOWN {
                detail.text.append("Type '");
                detail.text.append(actual);
                detail.text.append("' is not assignable to type '");
                detail.text.append(target);
                detail.text.append("'.\n");
                if ordinal >= 0 {
                    detail.text.append("    ");
                    append_parameter_mismatch(detail, actual, target,
                        if bound >= 0 { object_member_name(source, nodes[bound].token) } else { "" });
                }
            } else {
                let shown = if count > 5 { 4 } else { count };
                report_missing_required_properties(detail, "", checker.position, actual, target, source,
                                                   missing[..shown], count - shown, false, true);
            }
        }
    }
    if detail.text.len > 0 {
        seek_diagnostic(checker, source, derived.name.start);
        let message = checker.diagnostics;
        append_diagnostic_position(message, path, checker.position);
        if implementation { message.text.append("TS2420: Class '"); }
        else if derived.interface_type { message.text.append("TS2430: Interface '"); }
        else { message.text.append("TS2415: Class '"); }
        append_declared_generic_name(checker, source, derived, message);
        if implementation { message.text.append("' incorrectly implements interface '"); }
        else if derived.interface_type { message.text.append("' incorrectly extends interface '"); }
        else { message.text.append("' incorrectly extends base class '"); }
        append_token(source, parent.name, message.text);
        append_override_arguments(checker, source, arguments.start, arguments.end);
        message.text.append("'.\n  ");
        message.text.append(detail.text);
        checker.failed = true;
    }
    // The type argument's constraint is checked at the reference itself,
    // independently of whether the derived type declares an index signature.
}

// Return the value annotation of a single index signature, substituting
// the type argument at the use site when the signature returns a parameter.
fn assignment_index_value(checker: Checker&, source: const u8[:], annotation: Span) -> i64, u8 {
    let nodes = checker.type_members;
    let head .= nodes[annotation.start];
    if head.end != annotation.end || head.base_end != annotation.end || head.keyof { return -1, TYPE_UNKNOWN; }
    if head.kind == TypeSyntaxKind.Object {
        let at = annotation.start + 1;
        if at >= annotation.end { return -1, TYPE_UNKNOWN; }
        let signature .= nodes[at];
        if signature.kind != TypeSyntaxKind.IndexSignature || signature.end != annotation.end ||
           signature.arguments != 1 || signature.invalid_index_parameter ||
           !signature_atom(checker, Span { start: signature.base_end, end: signature.end }) { return -1, TYPE_UNKNOWN; }
        return signature.base_end, broad_index_keys(source, nodes, at + 1, signature.base_end);
    }
    let origin, arguments = class_annotation_origin(checker, source, annotation.start, annotation.end);
    let local = origin - checker.declaration_base;
    if local < 0 || local >= checker.declarations.len { return -1, TYPE_UNKNOWN; }
    let value, key = own_contract_index(checker, source, local);
    if value < 0 { return -1, TYPE_UNKNOWN; }
    let declaration .= checker.declarations[local];
    if declaration.generic_count == 0 && arguments.start == arguments.end { return value, key; }
    if declaration.generic_count != 1 || !signature_atom(checker, arguments) ||
       !spells(source, nodes[declaration.generic_start].token, object_member_name(source, nodes[value].token)) {
        return -1, TYPE_UNKNOWN;
    }
    return arguments.start, key;
}

fn indexed_callable_return(checker: Checker&, source: const u8[:], value: const Expression&) -> u8 {
    var body = value.body;
    var returned = value.left;
    var result = Span { start: value.type_start, end: value.type_end };
    if value.kind == ExpressionKind.ObjectMethod && value.alternate >= 0 {
        let method .= checker.local_classes[value.alternate];
        if method.body < 0 || method.parameter_start != method.parameter_end || method.accessor != 0 ||
           method.generic_count != 0 || method.async_function || method.generator { return TYPE_UNKNOWN; }
        body = method.body;
        result = Span { start: method.type_start, end: method.type_end };
    } else if value.kind != ExpressionKind.Arrow || value.right >= 0 || value.generic_start != value.generic_end ||
              value.async_function || value.generator { return TYPE_UNKNOWN; }
    if result.start < result.end {
        if !signature_atom(checker, result) { return TYPE_UNKNOWN; }
        return primitive_type(source, checker.type_members[result.start].token);
    }
    if body >= 0 {
        let first = checker.statements[body].child;
        if first < 0 { return TYPE_VOID; }
        let statement .= checker.statements[first];
        if statement.next >= 0 { return TYPE_UNKNOWN; }
        if statement.kind == StatementKind.Throw { return TYPE_NEVER; }
        if statement.kind != StatementKind.Return { return TYPE_UNKNOWN; }
        returned = statement.expression;
        if returned < 0 { return TYPE_VOID; }
    }
    if returned < 0 { return TYPE_UNKNOWN; }
    let node .= checker.expressions[ungroup(checker.expressions, returned)];
    if node.kind != ExpressionKind.Leaf { return TYPE_UNKNOWN; }
    let types = literal_type(source, node.token);
    if !checker.strict_null_checks && (types & TYPE_NULLISH) != 0 { return TYPE_UNKNOWN; }
    return types;
}

// Function values and asserted interfaces have no primitive mask. Keep
// their source types when checking each property against a scalar index.
fn check_scalar_index_entry(checker: Checker&, source: const u8[:], path: const u8[:], entry: const Expression&,
                            value: const Expression&, expected: u8) {
    var display = Diagnostics {};
    var offset = entry.token.start;
    if value.kind == ExpressionKind.TypeAssertion {
        let origin, _ = class_annotation_origin(checker, source, value.type_start, value.type_end);
        if value.type_start + 1 != value.type_end || origin < checker.declaration_base ||
           origin >= checker.declaration_base + checker.declarations.len ||
           !checker.all_declarations[origin].interface_type || checker.all_declarations[origin].generic_count != 0 { return; }
        append_token(source, checker.type_members[value.type_start].token, display.text);
    } else {
        let result = indexed_callable_return(checker, source, value);
        if result == TYPE_UNKNOWN { return; }
        display.text.append("() => ");
        append_type(display, result);
        if result == expected { offset = value.token.start; }
    }
    report_assignment_difference(checker, source, path, offset, display.text, primitive_name(expected), false);
}

fn check_index_literal_values(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                              wanted: Span, object: const Expression&) {
    let at, key = assignment_index_value(checker, source, wanted);
    if at < 0 || (key != TYPE_NUMBER && key != TYPE_STRING) { return; }
    let expected = primitive_type(source, checker.type_members[at].token);
    let scalar = expected == TYPE_STRING || expected == TYPE_NUMBER || expected == TYPE_BOOLEAN;
    let target, array, _ = assignment_class(checker, source, Span { start: at, end: at + 1 });
    let base = checker.declaration_base;
    if !scalar && (array || target < base || target >= base + checker.declarations.len ||
       !checker.all_declarations[target].class_declaration || checker.all_declarations[target].generic_count != 0) { return; }
    let expressions = checker.expressions;
    var next = object.left;
    while next >= 0 {
        let entry .= expressions[next];
        next = entry.right;
        if entry.left < 0 || entry.alternate >= 0 || spells(source, entry.token, "...") ||
           (key == TYPE_NUMBER && !numeric_index_property(source, entry.token)) { continue; }
        let index = ungroup(expressions, entry.left);
        let value .= expressions[index];
        if scalar {
            check_scalar_index_entry(checker, source, path, entry, value, expected);
            continue;
        }
        // A constructor supplies static members even when the index
        // requires an instance of that same class.
        if value.kind != ExpressionKind.Leaf && !value.construct { continue; }
        let actual = class_value_origin(checker, source, expressions, owner, if value.construct { value.left } else { index });
        if actual < base || actual >= base + checker.declarations.len || checker.all_declarations[actual].generic_count != 0 {
            continue;
        }
        if value.construct {
            check_instance_assignment(checker, source, path, actual, target, entry.token.start, false);
            continue;
        }
        collect_class_members(checker, actual);
        if !checker.class_members_complete { continue; }
        let comparison = compare_instance_members(checker, source, actual, target, checker.class_members_range,
                                                  false, ContractOverrides {}, TYPE_UNKNOWN, TYPE_UNKNOWN, true);
        if comparison.count == 0 { continue; }
        var display = Diagnostics {};
        display.text.append("typeof ");
        append_token(source, checker.all_declarations[actual].name, display.text);
        let shown = if comparison.count > 5 { 4 } else { comparison.count };
        // Highlight the constructor itself only if constructing it would
        // supply a compatible value. Otherwise the property is in error.
        let instance = compare_class_fields(checker, source, actual, target);
        let constructible = instance.count == 0 && instance.incompatible < 0 && instance.optional_source < 0 &&
                            instance.restriction.supplied < 0;
        seek_diagnostic(checker, source, if constructible { value.token.start } else { entry.token.start });
        report_missing_required_properties(checker.diagnostics, path, checker.position, display.text,
                                           object_member_name(source, checker.all_declarations[target].name),
                                           source, comparison.missing[..shown], comparison.count - shown);
        checker.failed = true;
    }
}

fn append_index_assignment_type(checker: Checker&, source: const u8[:], at: i64, value: i64,
                                key: u8, message: Diagnostics&) -> bool {
    let nodes = checker.type_members;
    let head .= nodes[at];
    if head.kind == TypeSyntaxKind.Object {
        return append_index_target(checker, source, nodes[at + 1], key, message);
    }
    if head.kind != TypeSyntaxKind.Name && head.kind != TypeSyntaxKind.Generic { return false; }
    append_token(source, head.token, message.text);
    if head.arguments == 1 {
        message.text.push('<');
        append_token(source, nodes[value].token, message.text);
        message.text.push('>');
    }
    return true;
}

// A single generic index signature supplies the element type of T[].
// String indices also cover numeric keys. The converse does not hold.
fn generic_dictionary_key(checker: Checker&, source: const u8[:], span: Span) -> u8 {
    let nodes = checker.type_members;
    if span.start + 2 != span.end || nodes[span.start].kind != TypeSyntaxKind.Generic { return TYPE_UNKNOWN; }
    let origin, args = class_annotation_origin(checker, source, span.start, span.end);
    let local = origin - checker.declaration_base;
    if local < 0 || local >= checker.declarations.len || !signature_atom(checker, args) { return TYPE_UNKNOWN; }
    let declaration .= checker.declarations[local];
    if !declaration.interface_type || declaration.generic_count != 1 { return TYPE_UNKNOWN; }
    let fields = declaration_type_shape(nodes, declaration);
    if fields.start >= fields.end || nodes[fields.start].kind != TypeSyntaxKind.IndexSignature ||
       nodes[fields.start].base_end != fields.start + 2 { return TYPE_UNKNOWN; }
    let value, key = own_contract_index(checker, source, local, true);
    if value < 0 || !spells(source, nodes[value].token, object_member_name(source, nodes[declaration.generic_start].token)) {
        return TYPE_UNKNOWN;
    }
    return key;
}

struct DictionaryArray {
    argument: i64 = -1,
    parameter: i64 = -1,
    element: const u8[:] = "",
    missing: u8 = TYPE_UNKNOWN,
}

fn dictionary_array_call(checker: Checker&, source: const u8[:], owner: i64, call: const Expression&,
                         context: Span) -> DictionaryArray {
    let expressions = checker.expressions;
    let nodes = checker.type_members;
    if owner < 0 || call.kind != ExpressionKind.Call || call.construct || call.spread_arguments ||
       call.alternate != 1 || call.type_arguments > 1 || call.right < 0 { return DictionaryArray {}; }
    let origin = module_value_reference(checker, source, expressions, owner, call.left);
    if origin < 0 || checker.values[origin].first_overload >= 0 { return DictionaryArray {}; }
    let function .= checker.declarations[origin];
    if !function.function_declaration || function.generic_count != 1 || function.generic_start + 1 != function.generic_end ||
       function.parameter_start + 1 != function.parameter_end || function.rest_parameter { return DictionaryArray {}; }
    let parameter .= checker.parameters[function.parameter_start];
    let target = Span { start: parameter.type_start, end: parameter.type_end };
    let key = generic_dictionary_key(checker, source, target);
    if key == TYPE_UNKNOWN { return DictionaryArray {}; }
    let type_name = object_member_name(source, nodes[function.generic_start].token);
    let result = inference_projection(checker, source, nodes, function.type_start, function.type_end);
    if result.kind != InferenceShapeKind.Array || result.start + 1 != result.end ||
       !spells(source, nodes[result.start].token, type_name) ||
       !spells(source, nodes[target.start + 1].token, type_name) { return DictionaryArray {}; }
    let value = ungroup(expressions, expressions[call.right].left);
    if expressions[value].kind != ExpressionKind.Leaf { return DictionaryArray {}; }
    let first, last, _ = expression_annotation(checker, source, checker.declarations, expressions, owner, value);
    let actual = generic_dictionary_key(checker, source, Span { start: first, end: last });
    if actual == TYPE_UNKNOWN { return DictionaryArray {}; }
    let fits = actual == key || (actual == TYPE_STRING && key == TYPE_NUMBER);
    var inferred = -1;
    if call.type_arguments == 1 {
        let explicit = explicit_call_type_argument(nodes, call, 0);
        if !signature_atom(checker, explicit) { return DictionaryArray {}; }
        inferred = explicit.start;
    } else if fits {
        inferred = first + 1;
    } else if context.start < context.end {
        let expected = array_element_annotation(checker, source, context.start, context.end);
        if !signature_atom(checker, expected) { return DictionaryArray {}; }
        inferred = expected.start;
    }
    let element = if inferred < 0 { "unknown" } else { object_member_name(source, nodes[inferred].token) };
    return DictionaryArray { argument: first, parameter: target.start, element: element,
                             missing: if fits { TYPE_UNKNOWN } else { key } };
}

fn check_dictionary_array_argument(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                                   call: const Expression&, context: Span, offset: i64) -> bool {
    let inferred = dictionary_array_call(checker, source, owner, call, context);
    if inferred.missing == TYPE_UNKNOWN { return false; }
    var supplied = Diagnostics {};
    var wanted = Diagnostics {};
    if !append_index_assignment_type(checker, source, inferred.argument, inferred.argument + 1,
                                     inferred.missing, supplied) { return false; }
    append_token(source, checker.type_members[inferred.parameter].token, wanted.text);
    wanted.text.push('<');
    wanted.text.append(inferred.element);
    wanted.text.push('>');
    report_assignment_difference(checker, source, path, offset, supplied.text, wanted.text, true);
    if inferred.missing == INDEX_SYMBOL_KEY {
        checker.diagnostics.text.append("  Index signature for type 'symbol' is missing in type '");
        checker.diagnostics.text.append(supplied.text);
        checker.diagnostics.text.append("'.\n");
    } else { append_missing_assignment_index(checker.diagnostics, inferred.missing, supplied.text); }
    return true;
}

// For an iterator parameter written O[keyof O], first substitute O and
// then look up the type parameter used in its string index signature.
fn dictionary_iterator_parameter(checker: Checker&, source: const u8[:], view: TypeView, first: i64,
                                 generics: Span, bindings: TypeViewBinding[>..<]&) -> i64 {
    let nodes = checker.type_members;
    let end = nodes[first].end;
    if first + 1 >= end { return -1; }
    let value = resolve_type_view(checker, source, type_view_slice(view, first + 1, end), bindings);
    let at = value.syntax.start;
    if at + 3 != value.syntax.end || nodes[at].kind != TypeSyntaxKind.Name ||
       nodes[at + 1].kind != TypeSyntaxKind.IndexSuffix || !nodes[at + 2].keyof ||
       !spells(source, nodes[at + 2].token, object_member_name(source, nodes[at].token)) {
        return type_parameter_index(source, nodes, generics, value.syntax);
    }
    let object = resolve_type_view(checker, source, type_view_slice(value, at, at + 1), bindings);
    if object.syntax.start >= object.syntax.end { return -1; }
    let element, key = assignment_index_value(checker, source, object.syntax);
    if element < 0 || key != TYPE_STRING { return -1; }
    let item = resolve_type_view(checker, source, type_view_slice(object, element, element + 1), bindings);
    return type_parameter_index(source, nodes, generics, item.syntax);
}

// Follow the result type parameter of a dictionary-producing call back
// to its callback, including signatures declared through iterator aliases.
fn dictionary_call_result(checker: Checker&, source: const u8[:], owner: i64, call: const Expression&) -> i64, u8 {
    let nodes = checker.type_members;
    let expressions = checker.expressions;
    if call.kind != ExpressionKind.Call || call.construct || call.spread_arguments || call.type_arguments != 0 ||
       call.alternate != 2 || call.optional { return -1, TYPE_UNKNOWN; }
    let callee = ungroup(expressions, call.left);
    let name = expressions[callee].token;
    if expressions[callee].kind != ExpressionKind.Leaf || local_reference(checker, callee) >= 0 { return -1, TYPE_UNKNOWN; }
    let symbol = get(checker.symbols, source[name.start..name.end]);
    if symbol == null { return -1, TYPE_UNKNOWN; }
    let function .= checker.declarations[symbol];
    if !function.function_declaration || function.parameter_start + 2 != function.parameter_end ||
       function.type_start + 2 != function.type_end || function.overload_signature || function.async_function ||
       function.generator || function.generic_count == 0 { return -1, TYPE_UNKNOWN; }
    let result = Span { start: function.type_start, end: function.type_end };
    let element, key = assignment_index_value(checker, source, result);
    if key != TYPE_STRING || element != result.start + 1 { return -1, TYPE_UNKNOWN; }
    let generics = Span { start: function.generic_start, end: function.generic_end };
    let ordinal = type_parameter_index(source, nodes, generics, Span { start: element, end: result.end });
    if ordinal < 0 { return -1, TYPE_UNKNOWN; }
    let formal .= checker.parameters[function.parameter_start + 1];
    var bindings: TypeViewBinding[>..<] = [];
    let view = resolve_type_view(checker, source, TypeView {
        syntax: Span { start: formal.type_start, end: formal.type_end }, owner: symbol }, bindings);
    let signature = callable_annotation(checker, source, view.syntax.start, view.syntax.end);
    if signature.generic_count != 0 || signature.returns.start >= signature.returns.end { return -1, TYPE_UNKNOWN; }
    let returned = resolve_type_view(checker, source,
        type_view_slice(view, signature.returns.start, signature.returns.end), bindings);
    if type_parameter_index(source, nodes, generics, returned.syntax) != ordinal { return -1, TYPE_UNKNOWN; }
    let argument = expressions[call.right].right;
    let callback = ungroup(expressions, expressions[argument].left);
    let arrow .= expressions[callback];
    if arrow.kind != ExpressionKind.Arrow || arrow.async_function || arrow.generator { return -1, TYPE_UNKNOWN; }
    let types = if callback < checker.arrow_return_types.len { checker.arrow_return_types[callback].types } else { TYPE_UNKNOWN };
    if types != TYPE_UNKNOWN { return result.start, types; }
    let body = inferred_arrow_return(checker, arrow);
    if body < 0 || arrow.right < 0 || signature.parameters.start >= signature.parameters.end { return -1, TYPE_UNKNOWN; }
    let property .= expressions[ungroup(expressions, body)];
    let parameter .= expressions[arrow.right];
    if property.kind != ExpressionKind.Property || property.optional || parameter.binding >= 0 ||
       parameter.left < parameter.alternate || expressions[property.left].kind != ExpressionKind.Leaf ||
       !spells(source, expressions[property.left].token, object_member_name(source, parameter.token)) { return -1, TYPE_UNKNOWN; }
    let item = dictionary_iterator_parameter(checker, source, view, signature.parameters.start, generics, bindings);
    if item < 0 || item == ordinal { return -1, TYPE_UNKNOWN; }
    let collection .= checker.parameters[function.parameter_start];
    if collection.type_start >= collection.type_end { return -1, TYPE_UNKNOWN; }
    let branch = Span { start: collection.type_start, end: nodes[collection.type_start].end };
    let supplied, domain = assignment_index_value(checker, source, branch);
    if domain != TYPE_STRING || supplied < 0 ||
       type_parameter_index(source, nodes, generics, Span { start: supplied, end: supplied + 1 }) != item { return -1, TYPE_UNKNOWN; }
    let input = ungroup(expressions, expressions[call.right].left);
    if expressions[input].kind != ExpressionKind.Leaf { return -1, TYPE_UNKNOWN; }
    // An argument narrowed to null, undefined or never supplies no item type.
    let slot = saved_flow_slot(checker, source, checker.declarations[owner], expressions, input);
    if slot >= 0 {
        let fact = flow_at(checker, slot, input);
        if fact.unreachable || fact.boolean_values == BOOLEAN_FALSE { return -1, TYPE_UNKNOWN; }
        if fact.value >= 0 {
            let flow .= checker.flow_values[fact.value];
            if flow.kind == FlowValueKind.Narrow && (flow.mask & ~(TYPE_NULLISH | TYPE_VOID)) == 0 {
                return -1, TYPE_UNKNOWN;
            }
        }
    }
    let record = literal_reference_annotation(checker, source, owner, input);
    if record.start + 3 != record.end || !builtin_record(checker, source, nodes[record.start]) ||
       !spells(source, nodes[record.start + 1].token, "string") { return -1, TYPE_UNKNOWN; }
    let first, last = object_member_span(checker, source, checker.declarations, record.start + 2, record.end);
    let start, end = own_property_annotation(checker, source, object_member_name(source, property.token), first, last);
    if start >= end || nodes[start - 1].optional { return -1, TYPE_UNKNOWN; }
    return result.start, instance_primitive_argument(checker, source, Span { start: start, end: end });
}

fn check_dictionary_record(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                           first: i64, last: i64, input: i64, offset: i64) -> bool {
    let nodes = checker.type_members;
    let head .= nodes[first];
    if !builtin_record(checker, source, head) || head.base_end != last || last > first + 4 ||
       nodes[first + 1].argument_end != first + 2 || nodes[first + 2].end != first + 3 ||
       !spells(source, nodes[first + 1].token, "string") { return false; }
    let target = first + 2;
    if !signature_atom(checker, Span { start: target, end: target + 1 }) { return false; }
    let nullable = target + 2 == last;
    if nullable && (!checker.strict_null_checks || nodes[target + 1].intersection ||
       (annotation_member_type(source, nodes[target + 1].token) & TYPE_NULLISH) == 0) { return false; }
    let start, end = object_member_span(checker, source, checker.declarations, target, target + 1);
    if start >= end { return false; }
    let expressions = checker.expressions;
    let index = ungroup(expressions, input);
    if expressions[index].kind != ExpressionKind.Leaf { return false; }
    let a, b, _ = expression_annotation(checker, source, checker.declarations, expressions, owner, index);
    var origin = a;
    var types = TYPE_UNKNOWN;
    if a < b {
        let element, key = assignment_index_value(checker, source, Span { start: a, end: b });
        if key != TYPE_STRING || element != a + 1 || b != a + 2 { return false; }
        types = primitive_type(source, nodes[element].token);
    } else {
        var value = prior_const_initializer(checker, source, expressions, owner, index, expressions[index].token.start);
        if value < 0 { return false; }
        let initial .= expressions[value];
        if initial.kind == ExpressionKind.Conditional {
            let left .= expressions[ungroup(expressions, initial.right)];
            let right .= expressions[ungroup(expressions, initial.alternate)];
            if left.kind == ExpressionKind.Object && left.left < 0 { value = ungroup(expressions, initial.alternate); }
            else if right.kind == ExpressionKind.Object && right.left < 0 { value = ungroup(expressions, initial.right); }
            else { return false; }
        }
        origin, types = dictionary_call_result(checker, source, owner, expressions[value]);
    }
    if origin < 0 || (types != TYPE_STRING && types != TYPE_NUMBER) { return false; }
    var weak = true;
    var at = start;
    while at < end {
        let field .= nodes[at];
        if field.kind != TypeSyntaxKind.ObjectProperty || field.token.kind != TokenKind.Identifier { return false; }
        let name = object_member_name(source, field.token);
        if object_prototype_property(name) || contains_sorted_name(primitive_members(types), name) { return false; }
        if !field.optional { weak = false; }
        at = field.end;
    }
    var supplied = Diagnostics {};
    append_collection_type(supplied, object_member_name(source, nodes[origin].token), false, TYPE_UNKNOWN, types);
    var expected = Diagnostics {};
    expected.text.append("Record<string, ");
    append_token(source, nodes[target].token, expected.text);
    if nullable {
        expected.text.append(" | ");
        append_token(source, nodes[target + 1].token, expected.text);
    }
    expected.text.push('>');
    report_assignment_difference(checker, source, path, offset, supplied.text, expected.text, false);
    let message = checker.diagnostics;
    message.text.append("  'string' index signatures are incompatible.\n    Type '");
    append_type(message, types);
    message.text.append(if weak { "' has no properties in common with type '" } else { "' is not assignable to type '" });
    append_token(source, nodes[target].token, message.text);
    message.text.append("'.\n");
    return true;
}

// Intersecting a mapped type with a nonempty object leaves writes through
// a generic key deferred. The mapped value alone is not the write type.
fn mapped_intersection_receiver(checker: Checker&, source: const u8[:], owner: i64, span: Span) -> bool {
    let nodes = checker.type_members;
    let head .= nodes[span.start];
    if head.kind != TypeSyntaxKind.Generic || head.keyof || head.arguments != 1 || head.base_end != span.end ||
       !signature_atom(checker, Span { start: span.start + 1, end: span.end }) { return false; }
    let target = type_view_declaration(checker, source, TypeView { syntax: span, owner: owner });
    if target < 0 { return false; }
    let alias .= checker.declarations[target];
    let first = alias.type_start;
    if !alias.alias || alias.interface_type || alias.generic_count != 1 || first >= alias.type_end { return false; }
    let next = nodes[first].end;
    if next <= first || next >= alias.type_end || !nodes[next].intersection || nodes[next].end != alias.type_end { return false; }
    let reverse = nodes[first].kind == TypeSyntaxKind.Object;
    let object = if reverse { first } else { next };
    let other .= nodes[object];
    let mapped = if reverse { next } else { first };
    if other.kind != TypeSyntaxKind.Object || other.keyof || other.base_end != other.end ||
       other.end <= object + 1 { return false; }
    let part .= nodes[mapped];
    if part.keyof || part.base_end != part.end || mapped + 2 >= part.end { return false; }
    var key = mapped + 1;
    if part.kind == TypeSyntaxKind.Mapped {
        if nodes[key].kind != TypeSyntaxKind.MappedKey || mapped + 3 >= part.end { return false; }
        key += 1;
        if !scan_spells(source, nodes[key].token.end, "]") { return false; }
    } else if !builtin_record(checker, source, part) || nodes[key].argument_end != key + 1 { return false; }
    let domain .= nodes[key];
    return domain.kind == TypeSyntaxKind.Name && domain.keyof && domain.end == key + 1 &&
           spells(source, domain.token, object_member_name(source, nodes[alias.generic_start].token));
}

// A generic receiver can have a narrower set of writable properties than
// its constraint. Numeric index signatures still permit numeric writes.
fn check_parameter_index_write(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                               target: const Expression&, parameter: i64) {
    let nodes = checker.type_members;
    let expressions = checker.expressions;
    let bound = parameter_constraint(checker, parameter);
    if bound.start >= bound.end { return; }
    let index = ungroup(expressions, target.right);
    let key .= expressions[index];
    if key.kind != ExpressionKind.Leaf { return; }
    var numeric = key.token.kind == TokenKind.Number;
    var name = source[..0];
    if key.token.kind == TokenKind.String { name = object_member_name(source, key.token); }
    else if !numeric {
        let first, last, _ = expression_annotation(checker, source, checker.declarations, expressions, owner, index);
        if first < 0 || first >= last { return; }
        for at in first..last {
            let member .= nodes[at];
            if member.kind != TypeSyntaxKind.Name || member.keyof || member.intersection || member.end != at + 1 { return; }
            if member.token.kind == TokenKind.String && first + 1 == last { name = object_member_name(source, member.token); }
            else if spells(source, member.token, "number") { numeric = first + 1 == last; }
            else if !spells(source, member.token, "string") && !spells(source, member.token, "symbol") { return; }
        }
    }
    if object_prototype_property(name) { return; }
    var string_index = false;
    var number_index = false;
    var part = bound.start;
    while part < bound.end {
        let item .= nodes[part];
        if item.end <= part || item.end > bound.end || item.keyof || (part > bound.start && !item.intersection) { return; }
        if item.base_end + 1 == item.end && nodes[item.base_end].kind == TypeSyntaxKind.ArraySuffix {
            if item.readonly_start >= 0 || contains_sorted_name(ARRAY_MEMBERS, name) { return; }
            number_index = true;
        } else if item.base_end != item.end { return; }
        else if builtin_record(checker, source, item) {
            let end = nodes[part + 1].argument_end;
            for at in part + 1..end {
                let field .= nodes[at];
                if field.kind != TypeSyntaxKind.Name || field.end != at + 1 || field.keyof || field.intersection { return; }
                if spells(source, field.token, "string") { string_index = true; }
                else if spells(source, field.token, "number") { number_index = true; }
                else if spells(source, field.token, "PropertyKey") && unshadowed_standard_type(checker, source, field.token) {
                    number_index = true;
                    string_index = true;
                } else if !spells(source, field.token, "symbol") { return; }
            }
        } else if item.kind == TypeSyntaxKind.Object {
            var at = part + 1;
            while at < item.end {
                let field .= nodes[at];
                if field.kind == TypeSyntaxKind.ObjectProperty {
                    if object_member_name(source, field.token) == name { return; }
                } else if field.kind == TypeSyntaxKind.IndexSignature && !field.readonly_property &&
                          field.arguments == 1 && field.base_end == at + 2 {
                    if spells(source, nodes[at + 1].token, "string") { string_index = true; }
                    else if spells(source, nodes[at + 1].token, "number") { number_index = true; }
                    else { return; }
                } else { return; }
                at = field.end;
            }
        } else { return; }
        part = item.end;
    }
    if number_index && (numeric || decimal_index_name(name)) { return; }
    if string_index {
        seek_diagnostic(checker, source, expression_start(expressions, target.left));
        report_generic_index_write(checker.diagnostics, path, checker.position, object_member_name(source, nodes[parameter].token));
    } else if number_index && checker.no_implicit_any {
        seek_diagnostic(checker, source, expression_start(expressions, target.right));
        report_non_numeric_index(checker.diagnostics, path, checker.position);
    } else { return; }
    checker.failed = true;
}

// In Record<keyof T | "fixed", V>, the string index of T's constraint
// permits reads. Only a key of T or a fixed member guarantees a write.
fn generic_record_write(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                        target: const Expression&, start: i64, end: i64, initializer: i64,
                        literal: bool, name: const u8[:]) -> u8 {
    let expressions = checker.expressions;
    let nodes = checker.type_members;
    var span = Span { start: start, end: end };
    if start == end && initializer >= 0 {
        let value .= expressions[ungroup(expressions, initializer)];
        if value.kind != ExpressionKind.TypeAssertion { return TYPE_UNKNOWN; }
        span = Span { start: value.type_start, end: value.type_end };
    }
    if span.start < 0 || span.start + 3 > span.end { return TYPE_UNKNOWN; }
    let head .= nodes[span.start];
    if !builtin_record(checker, source, head) || head.base_end != span.end { return TYPE_UNKNOWN; }
    let value = nodes[span.start + 1].argument_end;
    if value + 1 != span.end || nodes[value].kind != TypeSyntaxKind.Name || nodes[value].keyof { return TYPE_UNKNOWN; }
    let types = primitive_type(source, nodes[value].token);
    if types == TYPE_UNKNOWN { return TYPE_UNKNOWN; }
    var domain = -1;
    var closest = -1;
    var distance = (name.len * 2 / 5 + 1) * 10;
    var known = false;
    for at in span.start + 1..value {
        let member .= nodes[at];
        if member.kind != TypeSyntaxKind.Name || member.end != at + 1 || member.intersection { return TYPE_UNKNOWN; }
        if member.keyof {
            if domain >= 0 { return TYPE_UNKNOWN; }
            domain = at;
        } else {
            if member.token.kind != TokenKind.String || !plain_discriminant_literal(source, member.token) { return TYPE_UNKNOWN; }
            let key = object_member_name(source, member.token);
            if literal && key == name { known = true; }
            let score = property_spelling_distance(name, key, distance);
            if score < distance { closest = at; distance = score; }
        }
    }
    if domain < 0 { return TYPE_UNKNOWN; }
    let parameter = object_member_name(source, nodes[domain].token);
    let binding = index_parameter_binding(checker, source, parameter);
    if binding < 0 { return TYPE_UNKNOWN; }
    let bound = parameter_constraint(checker, binding);
    if bound.start + 3 > bound.end || !builtin_record(checker, source, nodes[bound.start]) ||
       nodes[bound.start].base_end != bound.end || nodes[bound.start + 1].argument_end != bound.start + 2 ||
       !spells(source, nodes[bound.start + 1].token, "string") { return TYPE_UNKNOWN; }
    if known { return types; }
    if !literal {
        let first, last, _ = expression_annotation(checker, source, checker.declarations, expressions, owner, target.right);
        if first < 0 || first + 1 != last || nodes[first].kind != TypeSyntaxKind.Name { return TYPE_UNKNOWN; }
        let key .= nodes[first];
        if key.keyof && spells(source, key.token, parameter) { return types; }
        if key.keyof || (!spells(source, key.token, "string") && !spells(source, key.token, "number")) {
            return TYPE_UNKNOWN;
        }
    }
    var display = Diagnostics {};
    display.text.append("Record<");
    for at in span.start + 1..value {
        if at == domain { continue; }
        if !append_jsx_string_literal(source, nodes[at].token, display) { return TYPE_UNKNOWN; }
        display.text.append(" | ");
    }
    display.text.append("keyof ");
    display.text.append(parameter);
    display.text.append(", ");
    append_type(display, types);
    display.text.push('>');
    if target.kind == ExpressionKind.Property {
        seek_diagnostic(checker, source, target.token.start);
        report_missing_property(checker.diagnostics, path, checker.position, name, display.text,
                                if closest >= 0 { object_member_name(source, nodes[closest].token) } else { "" });
    } else {
        seek_diagnostic(checker, source, expression_start(expressions, target.left));
        report_generic_index_write(checker.diagnostics, path, checker.position, display.text);
    }
    checker.failed = true;
    return TYPE_UNKNOWN;
}

// A write through a union of keys must satisfy every selected property.
// Even any is not assignable to a disjoint intersection of primitives.
fn check_disjoint_key_write(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                            target: i64, input: i64, offset: i64) -> bool {
    if owner < 0 || checker.arrow_scopes.len > 0 { return false; }
    let expressions = checker.expressions;
    let access .= expressions[target];
    let index = ungroup(expressions, access.right);
    let binding = module_value_reference(checker, source, expressions, owner, index);
    if binding < 0 || binding >= owner { return false; }
    let variable .= checker.declarations[binding];
    let scope .= checker.declarations[owner];
    if !variable.ambient || variable.type_start + 1 >= variable.type_end ||
       !scope.executable_statement || scope.body < 0 || checker.statements[scope.body].child != target ||
       !unrefined_object_receiver(checker, source, checker.declarations, expressions, owner, index) ||
       !binding_input_is_any(checker, source, owner, input) { return false; }
    let initial = prior_const_initializer(checker, source, expressions, owner, ungroup(expressions, access.left), access.token.start);
    if initial < 0 || expressions[initial].kind != ExpressionKind.Object { return false; }
    var common = TYPE_NUMBER | TYPE_STRING | TYPE_BOOLEAN | TYPE_BIGINT | TYPE_NULLISH;
    for i in variable.type_start..variable.type_end {
        let part .= checker.type_members[i];
        if part.kind != TypeSyntaxKind.Name || part.token.kind != TokenKind.String ||
           part.intersection || part.keyof || part.end != i + 1 { return false; }
        let field = object_literal_property(source, expressions, expressions[initial].left, object_member_name(source, part.token));
        if field < 0 { return false; }
        let kind = inferred_literal_kind(source, expressions, field);
        if kind == TYPE_UNKNOWN || (!checker.strict_null_checks && (kind & TYPE_NULLISH) != 0) { return false; }
        common = common & kind;
    }
    if common != 0 { return false; }
    report_assignment_difference(checker, source, path, offset, "any", "never", false);
    return true;
}

fn check_mapped_intersection_write(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                                   span: Span, index: i64, input: i64, actual: u8, offset: i64) -> bool {
    if owner < 0 || actual == TYPE_UNKNOWN || actual == TYPE_NEVER || (actual & (actual - 1)) != 0 ||
       (!checker.strict_null_checks && (actual & TYPE_NULLISH) != 0) ||
       checker.expressions[ungroup(checker.expressions, input)].kind != ExpressionKind.Leaf { return false; }
    let fn_decl .= checker.declarations[owner];
    if fn_decl.generic_count == 0 || !mapped_intersection_receiver(checker, source, owner, span) { return false; }
    let nodes = checker.type_members;
    let argument = nodes[span.start + 1].token;
    let name = object_member_name(source, argument);
    if find_type_parameter(nodes, source, name, fn_decl.generic_start, fn_decl.generic_end) < 0 { return false; }
    let first, last, _ = expression_annotation(checker, source, checker.declarations, checker.expressions, owner, index);
    if first < 0 || last != first + 1 || nodes[first].kind != TypeSyntaxKind.Name || nodes[first].end != last { return false; }
    let key .= nodes[first];
    var domain = first;
    if !key.keyof {
        let param = find_type_parameter(nodes, source, object_member_name(source, key.token),
                                        fn_decl.generic_start, fn_decl.generic_end);
        if param < 0 { return false; }
        let bound = parameter_constraint(checker, param);
        if bound.start + 1 != bound.end { return false; }
        domain = bound.start;
    }
    if nodes[domain].kind != TypeSyntaxKind.Name || !nodes[domain].keyof ||
       !spells(source, nodes[domain].token, name) { return false; }
    var target = Diagnostics {};
    append_token(source, nodes[span.start].token, target.text);
    target.text.push('<');
    target.text.append(name);
    target.text.append(">[");
    if key.keyof { target.text.append("keyof "); }
    append_token(source, key.token, target.text);
    target.text.push(']');
    var supplied = Diagnostics {};
    append_type(supplied, actual);
    report_assignment_difference(checker, source, path, offset, supplied.text, target.text, false);
    return true;
}

// Recognize Record<K, V> and aliases whose entire body is { [P in K]: V }.
fn required_record_map(checker: Checker&, source: const u8[:], owner: i64, span: Span) -> bool {
    if span.start + 3 != span.end { return false; }
    let nodes = checker.type_members;
    let head .= nodes[span.start];
    if head.kind != TypeSyntaxKind.Generic || head.arguments != 2 || head.base_end != span.end || head.keyof ||
       !signature_atom(checker, Span { start: span.start + 1, end: span.start + 2 }) ||
       !signature_atom(checker, Span { start: span.start + 2, end: span.end }) { return false; }
    if builtin_record(checker, source, head) { return true; }
    let target = type_view_declaration(checker, source, TypeView { syntax: span, owner: owner });
    if target < 0 { return false; }
    let alias .= checker.declarations[target];
    let body = alias.type_start;
    if !alias.alias || alias.interface_type || alias.generic_count != 2 || body + 4 != alias.type_end ||
       nodes[body].kind != TypeSyntaxKind.Mapped || nodes[body].keyof ||
       nodes[body + 1].kind != TypeSyntaxKind.MappedKey || nodes[body + 1].optional { return false; }
    let key .= nodes[alias.generic_start];
    let value .= nodes[key.end];
    // In { [V in K]: V } the value names the mapped key, not the outer V.
    if spells(source, nodes[body + 1].token, object_member_name(source, value.token)) { return false; }
    return signature_atom(checker, Span { start: body + 2, end: body + 3 }) &&
           signature_atom(checker, Span { start: body + 3, end: body + 4 }) &&
           spells(source, nodes[body + 2].token, object_member_name(source, key.token)) &&
           spells(source, nodes[body + 3].token, object_member_name(source, value.token));
}

fn append_record_map(checker: Checker&, source: const u8[:], span: Span, display: Diagnostics&) -> bool {
    append_token(source, checker.type_members[span.start].token, display.text);
    display.text.push('<');
    if !append_signature_atom(checker, source, Span { start: span.start + 1, end: span.start + 2 }, display) { return false; }
    display.text.append(", ");
    if !append_signature_atom(checker, source, Span { start: span.start + 2, end: span.end }, display) { return false; }
    display.text.push('>');
    return true;
}

fn check_record_map_key(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                        wanted: Span, supplied: Span, offset: i64) -> bool {
    if !required_record_map(checker, source, owner, supplied) { return false; }
    let nodes = checker.type_members;
    let key = nodes[wanted.start + 1].token;
    let other = nodes[supplied.start + 1].token;
    let kind = literal_type(source, key);
    if (kind != TYPE_STRING && kind != TYPE_NUMBER) || !plain_discriminant_literal(source, key) { return false; }
    let name = object_member_name(source, key);
    let broad = primitive_type(source, other);
    if broad == TYPE_STRING || broad == TYPE_NUMBER {
        // The same alias can relate its key arguments by variance before a structural comparison.
        if kind == broad && spells(source, nodes[supplied.start].token, object_member_name(source, nodes[wanted.start].token)) {
            let value = nodes[supplied.start + 2].token;
            let actual = primitive_type(source, value);
            let expected = primitive_type(source, nodes[wanted.start + 2].token);
            if expected == TYPE_UNKNOWN || (actual == TYPE_UNKNOWN && !spells(source, value, "unknown")) ||
               (actual != TYPE_UNKNOWN && assignable(actual, expected, checker.strict_null_checks)) { return false; }
        }
    } else if !plain_discriminant_literal(source, other) || object_member_name(source, other) == name {
        return false;
    }
    var left = Diagnostics {};
    var right = Diagnostics {};
    if !append_record_map(checker, source, wanted, left) || !append_record_map(checker, source, supplied, right) { return false; }
    var missing: Span[1] = default<Span[1]>();
    missing[0] = Span { start: 0, end: name.len };
    seek_diagnostic(checker, source, offset);
    report_missing_required_properties(checker.diagnostics, path, checker.position, right.text, left.text, name, missing);
    checker.failed = true;
    return true;
}

// Extract the required property of a string index whose value is a
// single-field record. Shared keys need a separate value intersection.
fn indexed_value_property(checker: Checker&, source: const u8[:], at: i64) -> i64 {
    let nodes = checker.type_members;
    let part .= nodes[at];
    if part.kind != TypeSyntaxKind.Object || part.keyof || part.base_end != part.end || at + 1 >= part.end { return -1; }
    let signature .= nodes[at + 1];
    if signature.kind != TypeSyntaxKind.IndexSignature || signature.arguments != 1 || signature.invalid_index_parameter ||
       signature.end != part.end || signature.base_end >= part.end ||
       broad_index_keys(source, nodes, at + 2, signature.base_end) != TYPE_STRING { return -1; }
    let value .= nodes[signature.base_end];
    let field = signature.base_end + 1;
    if value.kind != TypeSyntaxKind.Object || value.keyof || value.end != part.end || value.base_end != value.end ||
       field >= value.end || nodes[field].end != value.end || !index_data_property(source, nodes[field]) ||
       nodes[field].optional || nodes[field].token.kind != TokenKind.Identifier ||
       !signature_atom(checker, Span { start: field + 1, end: value.end }) { return -1; }
    let kind = annotation_member_type(source, nodes[field + 1].token);
    if kind != TYPE_NUMBER && kind != TYPE_STRING && kind != TYPE_BOOLEAN { return -1; }
    return field;
}

fn check_indexed_value_literal(checker: Checker&, source: const u8[:], path: const u8[:], entry: const Expression&,
                               first: i64, second: i64, target: const u8[:]) -> bool {
    let nodes = checker.type_members;
    let expressions = checker.expressions;
    let object .= expressions[ungroup(expressions, entry.left)];
    if object.kind != ExpressionKind.Object || object.object_spread { return false; }
    var excess = -1;
    var found = -1;
    var both = false;
    var mismatch = false;
    var next = object.left;
    while next >= 0 {
        let index = next;
        let field .= expressions[index];
        next = field.right;
        if field.left < 0 || field.alternate >= 0 { return mismatch; }
        let key = object_member_name(source, field.token);
        let member = if spells(source, nodes[first].token, key) { first }
                     else if spells(source, nodes[second].token, key) { second } else { -1 };
        if member < 0 {
            if excess < 0 { excess = index; }
            continue;
        }
        if found >= 0 && found != member { both = true; }
        found = member;
        let value .= expressions[ungroup(expressions, field.left)];
        if value.kind != ExpressionKind.Leaf || !plain_discriminant_literal(source, value.token) ||
           spells(source, value.token, "null") { return mismatch; }
        let wanted = nodes[member + 1].token;
        let actual = literal_type(source, value.token);
        let same = actual == annotation_member_type(source, wanted);
        if same && (primitive_type(source, wanted) == actual ||
           literal_target_accepts(checker, source, Span { start: member + 1, end: member + 2 }, value.token)) { continue; }
        var left = Diagnostics {};
        var right = Diagnostics {};
        if !append_signature_atom(checker, source, Span { start: member + 1, end: member + 2 }, left) { return mismatch; }
        if same || (actual == TYPE_BOOLEAN && literal_type(source, wanted) != TYPE_UNKNOWN) {
            if !assignment_literal_text(source, value.token, right) { return mismatch; }
        } else { append_type(right, actual); }
        report_assignment_difference(checker, source, path, field.token.start, right.text, left.text, false);
        mismatch = true;
    }
    if mismatch { return true; }
    if excess >= 0 {
        let token = expressions[excess].token;
        seek_diagnostic(checker, source, token.start);
        report_excess_property(checker.diagnostics, path, checker.position, source[token.start..token.end], target, "");
        checker.failed = true;
        return true;
    }
    if both { return false; }
    // Keep contextual literal types from the matching constituent in the
    // outer diagnostic, then explain the first unsatisfied constituent.
    let missing = if found == first { second } else { first };
    let other = if missing == first { second } else { first };
    let record = AssignmentRecord { literal: object.left, empty_literal: object.left < 0, contextual_literal: true };
    var actual = Diagnostics {};
    var expected = Diagnostics {};
    if !append_assignment_record(checker, source, record, actual, Span { start: other, end: nodes[other].end }) ||
       !append_jsx_object_annotation(checker, source, checker.declarations,
                                     Span { start: missing, end: nodes[missing].end }, expected, 8) { return false; }
    report_assignment_difference(checker, source, path, entry.token.start, actual.text, target, false);
    let name = nodes[missing].token;
    let names = [Span { start: name.start, end: name.end }];
    report_missing_required_properties(checker.diagnostics, path, checker.position, actual.text, expected.text,
                                       source, names, 0, true);
    return true;
}

fn check_indexed_intersection(checker: Checker&, source: const u8[:], path: const u8[:],
                              wanted: Span, object: const Expression&) -> bool {
    let nodes = checker.type_members;
    let split = nodes[wanted.start].end;
    if split <= wanted.start || split >= wanted.end || !nodes[split].intersection || nodes[split].end != wanted.end { return false; }
    let first = indexed_value_property(checker, source, wanted.start);
    let second = indexed_value_property(checker, source, split);
    if first < 0 || second < 0 || spells(source, nodes[first].token, object_member_name(source, nodes[second].token)) { return false; }
    var display = Diagnostics {};
    if !append_jsx_object_annotation(checker, source, checker.declarations,
                                     Span { start: first, end: nodes[first].end }, display, 8) { return false; }
    display.text.append(" & ");
    if !append_jsx_object_annotation(checker, source, checker.declarations,
                                     Span { start: second, end: nodes[second].end }, display, 8) { return false; }
    var error = false;
    var next = object.left;
    while next >= 0 {
        let entry .= checker.expressions[next];
        next = entry.right;
        if entry.left < 0 || entry.alternate >= 0 || spells(source, entry.token, "...") { continue; }
        if check_indexed_value_literal(checker, source, path, entry, first, second, display.text) { error = true; }
    }
    return error;
}

// Follow simple parameter bounds until a primitive or an unconstrained
// parameter is reached. A bound on the target does not make it concrete.
fn mapped_value_bound(checker: Checker&, source: const u8[:], at: i64, target: i64) -> i64 {
    let nodes = checker.type_members;
    var current = at;
    for _ in 12 {
        let variable = index_type_parameter(checker, source, current, current + 1);
        if variable < 0 { return current; }
        if variable == target { return -1; }
        let bound = parameter_constraint(checker, variable);
        if bound.start == bound.end { return current; }
        if !signature_atom(checker, bound) { return -1; }
        current = bound.start;
    }
    return -1;
}

fn mapped_value_conflict(checker: Checker&, source: const u8[:], from: i64, to: i64, detail: Diagnostics&) -> bool {
    let nodes = checker.type_members;
    let actual = object_member_name(source, nodes[from].token);
    let expected = object_member_name(source, nodes[to].token);
    if actual == expected || actual == "any" || actual == "never" || expected == "any" || expected == "unknown" {
        return false;
    }
    let variable = index_type_parameter(checker, source, to, to + 1);
    let a = mapped_value_bound(checker, source, from, variable);
    let b = mapped_value_bound(checker, source, to, -1);
    if a < 0 || b < 0 { return false; }
    let left = primitive_type(source, nodes[a].token);
    let right = primitive_type(source, nodes[b].token);
    if left == TYPE_NEVER || (left == TYPE_UNKNOWN && index_type_parameter(checker, source, a, a + 1) < 0 &&
       !spells(source, nodes[a].token, "unknown")) { return false; }
    let compatible = left != TYPE_UNKNOWN && right != TYPE_UNKNOWN && assignable(left, right, checker.strict_null_checks);
    if variable >= 0 {
        if right == TYPE_UNKNOWN && index_type_parameter(checker, source, b, b + 1) < 0 { return false; }
        variable_mismatch(source, nodes[from].token, nodes[to].token, false, false, "  ", detail,
                          if compatible { object_member_name(source, nodes[b].token) } else { "" });
    } else {
        if compatible || right == TYPE_UNKNOWN { return false; }
        append_assignment_detail(detail, actual, expected);
    }
    return true;
}

// An open mapped key can require specific properties. A string index
// supplies a value type for every present key, but guarantees none of them.
fn check_open_map_index(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                        mapped: Span, dictionary: Span, map_target: bool, offset: i64) -> bool {
    let nodes = checker.type_members;
    if mapped.start >= mapped.end || dictionary.start >= dictionary.end ||
       nodes[dictionary.start].kind != TypeSyntaxKind.Object { return false; }
    let head .= nodes[mapped.start];
    let inline_map = head.kind == TypeSyntaxKind.Mapped;
    if inline_map {
        if mapped.start + 4 != mapped.end || head.end != mapped.end || head.base_end != mapped.end || head.keyof ||
           nodes[mapped.start + 1].kind != TypeSyntaxKind.MappedKey || nodes[mapped.start + 1].optional ||
           !scan_spells(source, head.token.end, "[") ||
           !signature_atom(checker, Span { start: mapped.end - 1, end: mapped.end }) ||
           spells(source, nodes[mapped.end - 1].token, object_member_name(source, nodes[mapped.start + 1].token)) {
            return false;
        }
    } else if !required_record_map(checker, source, owner, mapped) { return false; }
    let key = mapped.end - 2;
    let variable = index_type_parameter(checker, source, key, key + 1);
    if variable < 0 { return false; }
    let bound = parameter_constraint(checker, variable);
    if !signature_atom(checker, bound) { return false; }
    let domain = primitive_type(source, nodes[bound.start].token);
    if domain != TYPE_STRING && domain != TYPE_NUMBER { return false; }
    let value, kind = assignment_index_value(checker, source, dictionary);
    if value < 0 || kind != TYPE_STRING { return false; }
    var detail = Diagnostics {};
    if !map_target && !mapped_value_conflict(checker, source, mapped.end - 1, value, detail) { return false; }
    var index_type = Diagnostics {};
    var map_type = Diagnostics {};
    if !append_index_target(checker, source, nodes[dictionary.start + 1], kind, index_type) { return false; }
    if inline_map {
        map_type.text.append("{ [");
        append_token(source, nodes[mapped.start + 1].token, map_type.text);
        map_type.text.append(" in ");
        append_token(source, nodes[key].token, map_type.text);
        map_type.text.append("]: ");
        append_token(source, nodes[mapped.end - 1].token, map_type.text);
        map_type.text.append("; }");
    } else if !append_record_map(checker, source, mapped, map_type) { return false; }
    if map_target {
        report_assignment_difference(checker, source, path, offset, index_type.text, map_type.text, false);
    } else {
        report_assignment_difference(checker, source, path, offset, map_type.text, index_type.text, false);
        checker.diagnostics.text.append(detail.text);
    }
    return true;
}

fn check_index_assignment(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                          wanted: Span, input: i64, offset: i64) -> bool {
    let expressions = checker.expressions;
    let index = ungroup(expressions, input);
    if expressions[index].kind == ExpressionKind.Object {
        return check_indexed_intersection(checker, source, path, wanted, expressions[index]);
    }
    if expressions[index].kind != ExpressionKind.Leaf || expressions[index].token.kind != TokenKind.Identifier {
        return false;
    }
    if checker.type_members[wanted.start].kind == TypeSyntaxKind.Mapped || required_record_map(checker, source, owner, wanted) {
        let start, end, _ = expression_annotation(checker, source, checker.declarations, expressions, owner, index);
        if check_open_map_index(checker, source, path, owner, wanted, Span { start: start, end: end }, true, offset) {
            return true;
        }
        if checker.type_members[wanted.start].kind == TypeSyntaxKind.Mapped { return false; }
        return check_record_map_key(checker, source, path, owner, wanted, Span { start: start, end: end }, offset);
    }
    let to, key = assignment_index_value(checker, source, wanted);
    if to < 0 || (key != TYPE_NUMBER && key != TYPE_STRING) { return false; }
    let first, last, _ = expression_annotation(checker, source, checker.declarations, expressions, owner, index);
    if first >= last { return false; }
    if check_open_map_index(checker, source, path, owner, Span { start: first, end: last }, wanted, false, offset) {
        return true;
    }
    let from, provided = assignment_index_value(checker, source, Span { start: first, end: last });
    if from < 0 || provided != key { return false; }
    let nodes = checker.type_members;
    let actual = object_member_name(source, nodes[from].token);
    let target = object_member_name(source, nodes[to].token);
    if actual == target || actual == "any" || actual == "never" || target == "any" || target == "unknown" { return false; }
    let function .= checker.declarations[owner];
    let source_parameter = find_type_parameter(nodes, source, actual, function.generic_start, function.generic_end);
    let target_parameter = find_type_parameter(nodes, source, target, function.generic_start, function.generic_end);
    var given = from;
    var required = to;
    if source_parameter >= 0 || target_parameter >= 0 {
        if source_parameter >= 0 && target_parameter >= 0 { return false; }
        let bound = parameter_constraint(checker, if source_parameter >= 0 { source_parameter } else { target_parameter });
        if !signature_atom(checker, bound) { return false; }
        if source_parameter >= 0 { given = bound.start; }
        else { required = bound.start; }
    }
    let concrete = object_member_name(source, nodes[given].token);
    let expected = object_member_name(source, nodes[required].token);
    var missing: Span[5] = default<Span[5]>();
    let count, compatible = index_record_fields(checker, source, owner, given, required, missing);
    let scalar = primitive_type(source, nodes[required].token);
    let record = local_record_declaration(checker, source, Span { start: given, end: given + 1 }, owner);
    let to_scalar = (scalar == TYPE_STRING || scalar == TYPE_NUMBER || scalar == TYPE_BOOLEAN) &&
                    record >= 0 && checker.declarations[record].interface_type;
    if !to_scalar && (count < 0 || (count == 0 && target_parameter < 0)) { return false; }
    var left = Diagnostics {};
    var right = Diagnostics {};
    if !append_index_assignment_type(checker, source, first, from, key, right) ||
       !append_index_assignment_type(checker, source, wanted.start, to, key, left) { return false; }
    report_assignment_difference(checker, source, path, offset, right.text, left.text, false);
    let message = checker.diagnostics;
    // Two instantiations of the same generic compare their arguments directly.
    let same = nodes[first].kind == TypeSyntaxKind.Generic && nodes[wanted.start].kind == TypeSyntaxKind.Generic &&
               spells(source, nodes[first].token, object_member_name(source, nodes[wanted.start].token));
    let indent = if same { "  " } else { "    " };
    if !same {
        message.text.append("  '");
        append_type(message, key);
        message.text.append("' index signatures are incompatible.\n");
    }
    message.text.append(indent);
    if target_parameter >= 0 || source_parameter >= 0 {
        message.text.append("Type '");
        message.text.append(actual);
        message.text.append("' is not assignable to type '");
        message.text.append(target);
        message.text.append("'.\n");
        message.text.append(indent);
        if target_parameter >= 0 {
            append_parameter_mismatch(message, actual, target, if compatible { expected } else { "" });
            return true;
        }
        message.text.append("  ");
    }
    if to_scalar || primitive_type(source, nodes[given].token) != TYPE_UNKNOWN {
        message.text.append("Type '");
        message.text.append(concrete);
        message.text.append("' is not assignable to type '");
        message.text.append(expected);
        message.text.append("'.\n");
    } else {
        let shown = if count > 5 { 4 } else { count };
        report_missing_required_properties(message, "", checker.position, concrete, expected, source,
                                           missing[..shown], count - shown, false, true);
    }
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
        if types == TYPE_UNKNOWN && node.kind == TypeSyntaxKind.GenericFunction && node.base_end == syntax.end {
            let signature = callable_annotation(checker, source, syntax.start, syntax.end);
            if signature.generic_count == 0 { return false; }
            if optional { display.text.push('('); }
            let count, _ = append_simple_signature(checker, source, signature, display);
            if count < 0 { return false; }
            if optional { display.text.append(") | undefined"); }
            return true;
        }
        if types == TYPE_UNKNOWN && node.kind == TypeSyntaxKind.Query && syntax.start + 1 == syntax.end && !node.keyof {
            display.text.append("typeof ");
            append_token(source, node.token, display.text);
            if optional { display.text.append(" | undefined"); }
            return true;
        }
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

fn append_index_method_parameters(checker: Checker&, source: const u8[:], field: const Declaration&, display: Diagnostics&) -> bool {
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
    return true;
}

fn index_method_type(checker: Checker&, source: const u8[:], field: const Declaration&, display: Diagnostics&) -> bool {
    if !append_index_method_parameters(checker, source, field, display) { return false; }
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

// A method with multiple call signatures is one property. Use the index
// signature identity to keep methods in nested object types separate.
fn check_index_overloads(checker: Checker&, source: const u8[:], path: const u8[:], scope: const TypeSyntax[:],
                         member: TypeSyntax, target: i64, key: const u8[:], expected: u8, optional: bool) -> bool {
    if member.kind != TypeSyntaxKind.ObjectProperty || member.object_accessor != 0 ||
       member.base_end >= member.end || checker.type_members[member.base_end].kind != TypeSyntaxKind.Function ||
       index_data_property(source, member) { return false; }
    let name = object_member_name(source, member.token);
    var supplied = Diagnostics {};
    var first = -1;
    var count = 0;
    for &item in scope {
        if item.kind != TypeSyntaxKind.ObjectProperty || item.object_accessor != 0 ||
           (if key == "number" { item.number_index } else { item.string_index }) != target ||
           object_member_name(source, item.token) != name { continue; }
        if item.base_end >= item.end || checker.type_members[item.base_end].kind != TypeSyntaxKind.Function ||
           index_data_property(source, item) { return false; }
        let syntax = Span { start: item.base_end, end: item.end };
        let signature, construct, _ = assignment_signature(checker, source, syntax);
        if construct || signature.returns.start >= signature.returns.end { return false; }
        if count == 0 { supplied.text.append("{ "); first = item.index_signature_start; }
        let _, size = append_simple_signature(checker, source, signature, supplied, true, true);
        if size < 0 { return false; }
        supplied.text.append("; ");
        count += 1;
    }
    if count < 2 { return false; }
    supplied.text.push('}');
    if optional { supplied.text.append(" | undefined"); }
    let index .= checker.type_members[target];
    var required = Diagnostics {};
    if !index_property_display(checker, source, Span { start: index.base_end, end: index.end }, expected, false, required) {
        return false;
    }
    if first == member.index_signature_start {
        seek_diagnostic(checker, source, first);
        report_incompatible_index_property(checker.diagnostics, path, checker.position, name, key,
                                           TYPE_UNKNOWN, expected, supplied.text, required.text);
        checker.failed = true;
    }
    return true;
}

// A primitive property must satisfy the index for every possible type
// argument. A required key alone can prove failure, even if its type is generic.
fn append_primitive_index_target(checker: Checker&, source: const u8[:], value: Span, actual: u8,
                                 target: Span, display: Diagnostics&) -> bool {
    let nodes = checker.type_members;
    let head .= nodes[target.start];
    if value.start < 0 || value.start >= value.end || head.keyof || head.end != target.end ||
       head.base_end != target.end || (actual & (TYPE_STRING | TYPE_NUMBER | TYPE_BOOLEAN | TYPE_BIGINT)) == 0 { return false; }
    for at in value.start..value.end {
        let item .= nodes[at];
        if item.kind != TypeSyntaxKind.Name || item.keyof || item.intersection || item.end != at + 1 ||
           (annotation_member_type(source, item.token) == TYPE_UNKNOWN &&
            enum_annotation_reference(checker, source, Span { start: at, end: at + 1 }).origin < 0) { return false; }
    }
    if head.kind == TypeSyntaxKind.GenericFunction {
        let signature, construct, _ = assignment_signature(checker, source, target);
        if construct || signature.returns.start >= signature.returns.end { return false; }
        let _, count = append_simple_signature(checker, source, signature, display, false, true);
        return count >= 0;
    }
    let name = object_member_name(source, head.token);
    if head.kind == TypeSyntaxKind.Query {
        if target.start + 1 != target.end || contains(checker.imports, name) ||
           lexical_value_in_type(checker, source, head.token, name) || annotation_scope(checker, head.token) >= 0 { return false; }
        let symbol = get(checker.symbols, name);
        if symbol == null { return false; }
        let binding .= checker.declarations[symbol];
        if !binding.class_declaration {
            let space = get(checker.namespace_declarations, name);
            if !binding.function_declaration || space == null || !declared_namespace_has_value(checker, source, space) { return false; }
        }
        display.text.append("typeof ");
        display.text.append(name);
        return true;
    }
    if head.kind != TypeSyntaxKind.Name && head.kind != TypeSyntaxKind.Generic { return false; }
    if declared_type_parameter(checker, source, name) {
        if head.kind != TypeSyntaxKind.Name { return false; }
        display.text.append(name);
        return true;
    }
    if local_type_alias(checker, name, head.token.start) >= 0 { return false; }
    let local = type_view_target(checker, source, annotation_scope(checker, head.token), name);
    if local < 0 { return false; }
    let decl .= checker.declarations[local];
    if (!decl.interface_type && !decl.class_declaration) || decl.generic_count != head.arguments { return false; }
    for kind in [TYPE_STRING, TYPE_NUMBER, TYPE_BOOLEAN, TYPE_BIGINT] {
        if (actual & kind) == 0 { continue; }
        let wrapper = if kind == TYPE_NUMBER { "Number" } else if kind == TYPE_STRING { "String" }
                      else if kind == TYPE_BIGINT { "BigInt" } else { "Boolean" };
        if contains(checker.aliases, wrapper) || global_binding(checker, wrapper).has_type { continue; }
        let missing = if decl.interface_type { missing_interface_field(checker, source, local, kind) }
                      else { missing_instance_field(checker, source, checker.declaration_base + local, kind) };
        if missing { return index_property_display(checker, source, target, TYPE_UNKNOWN, false, display); }
    }
    return false;
}

// A named class or interface instance, a function, and a constructor
// object cannot satisfy a primitive index result. Type aliases may
// themselves resolve to primitives, so do not assume they are objects.
fn nonprimitive_index_source(checker: Checker&, source: const u8[:], syntax: Span) -> bool {
    if syntax.start >= syntax.end { return false; }
    let head .= checker.type_members[syntax.start];
    if head.keyof || head.end != syntax.end || head.base_end != syntax.end { return false; }
    let name = object_member_name(source, head.token);
    if head.kind == TypeSyntaxKind.GenericFunction { return true; }
    if head.kind == TypeSyntaxKind.Generic {
        let local = get(checker.aliases, name);
        if local != null {
            let item .= checker.declarations[local];
            return item.class_declaration || item.interface_type;
        }
        return (name == "Array" || name == "ReadonlyArray" || name == "Set" || name == "Map" ||
                name == "Promise" || name == "PromiseLike") && unshadowed_standard_type(checker, source, head.token);
    }
    if syntax.start + 1 != syntax.end { return false; }
    if head.kind == TypeSyntaxKind.Query {
        let binding = get(checker.symbols, name);
        if binding == null { return false; }
        let item .= checker.declarations[binding];
        return item.class_declaration || item.enum_declaration || item.namespace_declaration ||
               (item.function_declaration && contains(checker.namespace_declarations, name));
    }
    if head.kind != TypeSyntaxKind.Name { return false; }
    if name == "Object" && unshadowed_standard_type(checker, source, head.token) { return true; }
    let parameter = assignment_type_parameter(checker, source, syntax.start, syntax.end);
    return parameter >= 0 && checker.type_members[parameter].base_end == parameter + 1;
}

fn check_structured_index(checker: Checker&, source: const u8[:], path: const u8[:], offset: i64,
                          name: const u8[:], key: const u8[:], syntax: Span, actual: u8,
                          signature: TypeSyntax, expected: u8, optional: bool, pair: bool = false) {
    let target = Span { start: signature.base_end, end: signature.end };
    if target.start >= target.end { return; }
    var required = Diagnostics {};
    if actual != TYPE_UNKNOWN && expected != TYPE_UNKNOWN {
        if assignable(actual, expected, checker.strict_null_checks) {
            // Different enums can have the same primitive representation.
            if pair || !checker.has_enum_bindings || !signature_atom(checker, syntax) || !signature_atom(checker, target) { return; }
            let from = enum_annotation_reference(checker, source, syntax).origin;
            let to = enum_annotation_reference(checker, source, target).origin;
            var detail = Diagnostics {};
            if from < 0 || to < 0 || enum_signature_accepts(checker, from, to, false, detail) { return; }
        }
    } else if actual != TYPE_UNKNOWN {
        if actual == TYPE_NEVER || (!checker.strict_null_checks && (actual & ~TYPE_NULLISH) == 0) { return; }
        if checker.type_members[target.start].kind == TypeSyntaxKind.Object {
            let fields = Span { start: target.start + 1, end: target.end };
            if fields.start == fields.end && (actual & (TYPE_NULLISH | TYPE_VOID)) == 0 { return; }
            let failed, _ = incompatible_primitive_fields(checker, source, fields, actual);
            if failed == TYPE_UNKNOWN { return; }
        } else if !index_object_type(checker, source, target, true) &&
                  (pair || !append_primitive_index_target(checker, source, syntax, actual, target, required)) { return; }
    } else if expected != TYPE_UNKNOWN {
        if !index_object_type(checker, source, syntax, false) &&
           (pair || !nonprimitive_index_source(checker, source, syntax)) { return; }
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
    if !index_property_display(checker, source, syntax, actual, optional, supplied) ||
       (required.text.len == 0 && !index_property_display(checker, source, target, expected, false, required)) { return; }
    seek_diagnostic(checker, source, offset);
    if pair { report_incompatible_number_index(checker.diagnostics, path, checker.position, supplied.text, required.text); }
    else {
        report_incompatible_index_property(checker.diagnostics, path, checker.position, name, key,
                                           actual, expected, supplied.text, required.text);
    }
    checker.failed = true;
}
