// Follow copies of a declared value without losing its namespace. An explicit
// annotation or a literal initializer is the boundary of this lookup.
fn assignment_origin(checker: Checker&, source: const u8[:], owner: i64, value: i64) -> i64 {
    let expressions = checker.expressions;
    var scope = owner;
    var current = value;
    for _ in 24 {
        if current < 0 { return -1; }
        let index = ungroup(expressions, current);
        let expression .= expressions[index];
        let name = object_member_name(source, expression.token);
        var target = -1;
        if expression.kind == ExpressionKind.Property && checker.namespace_declarations.count > 0 {
            let parent = local_namespace_receiver(checker, source, checker.declarations[scope],
                                                  expressions, scope, expression.left);
            if parent < 0 { return -1; }
            target = scoped_namespace_member(checker, source, parent, name, false, false, true);
        } else if expression.kind == ExpressionKind.Leaf && expression.token.kind == TokenKind.Identifier &&
                  local_reference(checker, index) < 0 &&
                  find_parameter(checker, source, checker.declarations[scope], name) < 0 &&
                  arrow_parameter(checker, source, expressions, scope, name) < 0 {
            let previous = checker.type_owner;
            checker.type_owner = scope;
            target = lexical_namespace_member(checker, source, name, false);
            checker.type_owner = previous;
            if target < 0 {
                let symbol = get(checker.symbols, name);
                if symbol != null { target = symbol; }
            }
        }
        if target < 0 || target == scope { return -1; }
        let binding .= checker.declarations[target];
        if binding.function_declaration || binding.binding_leaf || binding.class_declaration { return -1; }
        if binding.type_start < binding.type_end || binding.initializer < 0 { return target; }
        current = binding.initializer;
        let kind = expressions[ungroup(expressions, current)].kind;
        if kind == ExpressionKind.Object || kind == ExpressionKind.Arrow ||
           (kind == ExpressionKind.Call && expressions[ungroup(expressions, current)].construct) { return target; }
        scope = target;
    }
    return -1;
}

struct AssignmentField {
    types: u8 = TYPE_UNKNOWN,
    array: bool = false,
}

fn assignment_field_type(checker: Checker&, source: const u8[:], span: Span) -> AssignmentField {
    if span.start >= span.end { return AssignmentField {}; }
    let member .= checker.type_members[span.start];
    if member.kind != TypeSyntaxKind.Name || member.end != span.end || member.keyof { return AssignmentField {}; }
    let array = member.base_end < member.end;
    if array && (member.base_end + 1 != member.end ||
       checker.type_members[member.base_end].kind != TypeSyntaxKind.ArraySuffix) { return AssignmentField {}; }
    let types = primitive_type(source, member.token);
    if member.readonly_start >= 0 || (types == TYPE_UNKNOWN && !spells(source, member.token, "any")) {
        return AssignmentField {};
    }
    return AssignmentField { types: types, array: array };
}

fn literal_assignment_field(checker: Checker&, source: const u8[:], index: i64) -> AssignmentField {
    let expressions = checker.expressions;
    let value .= expressions[ungroup(expressions, index)];
    if value.kind == ExpressionKind.TypeAssertion {
        return assignment_field_type(checker, source, Span { start: value.type_start, end: value.type_end });
    }
    if value.kind == ExpressionKind.Leaf { return AssignmentField { types: literal_type(source, value.token) }; }
    if value.kind != ExpressionKind.Array { return AssignmentField {}; }
    var item = value.left;
    var element = TYPE_UNKNOWN;
    while item >= 0 {
        let entry .= expressions[item];
        if entry.left < 0 || spells(source, entry.token, "...") { return AssignmentField {}; }
        let literal .= expressions[ungroup(expressions, entry.left)];
        if literal.kind != ExpressionKind.Leaf { return AssignmentField {}; }
        let next = literal_type(source, literal.token);
        if next == TYPE_UNKNOWN || (element != TYPE_UNKNOWN && next != element) { return AssignmentField {}; }
        element = next;
        item = entry.right;
    }
    return AssignmentField { types: element, array: element != TYPE_UNKNOWN };
}

struct AssignmentRecord {
    fields: Span = Span { start: 0, end: 0 },
    parameters: Span = Span { start: 0, end: 0 },
    site: i64 = -1,
    literal: i64 = -1,
    literal_owner: i64 = -1,
    empty_literal: bool = false,
    object_keyword: bool = false,
    contextual_literal: bool = false,
    compare_inherited: bool = false,
    interface_index: i64 = -1,
}

fn assignment_record(checker: Checker&, source: const u8[:], origin: i64) -> AssignmentRecord {
    let value .= checker.declarations[origin];
    if value.type_start >= value.type_end {
        if value.initializer < 0 { return AssignmentRecord {}; }
        let literal .= checker.expressions[ungroup(checker.expressions, value.initializer)];
        if literal.kind == ExpressionKind.Object {
            return AssignmentRecord { literal: literal.left, empty_literal: literal.left < 0 };
        }
        return AssignmentRecord {};
    }
    return annotated_record(checker, source, origin, value.type_start, value.type_end);
}

fn annotated_record(checker: Checker&, source: const u8[:], origin: i64, first: i64, last: i64) -> AssignmentRecord {
    let syntax .= checker.type_members[first];
    if syntax.end != last || syntax.base_end != last || syntax.keyof { return AssignmentRecord {}; }
    if syntax.kind == TypeSyntaxKind.Object {
        return AssignmentRecord { fields: Span { start: first + 1, end: last }, site: first };
    }
    let target = local_record_declaration(checker, source, Span { start: first, end: last }, origin);
    if target < 0 { return AssignmentRecord {}; }
    let shape .= checker.declarations[target];
    var start = shape.type_start;
    if !shape.interface_type {
        if !shape.alias || start >= shape.type_end || checker.type_members[start].kind != TypeSyntaxKind.Object ||
           checker.type_members[start].base_end != shape.type_end { return AssignmentRecord {}; }
        start += 1;
    }
    return AssignmentRecord {
        fields: Span { start: start, end: shape.type_end }, site: first,
        parameters: Span { start: shape.generic_start, end: shape.generic_end },
        interface_index: if shape.interface_type { target } else { -1 },
    };
}

fn assignment_field(checker: Checker&, source: const u8[:], record: AssignmentRecord, index: i64) -> AssignmentField {
    if record.literal >= 0 {
        let item .= checker.expressions[index];
        if item.left < 0 || item.alternate >= 0 || spells(source, item.token, "...") { return AssignmentField {}; }
        if record.literal_owner >= 0 {
            let value .= checker.expressions[item.left];
            if value.kind == ExpressionKind.Leaf && value.token.kind == TokenKind.Identifier &&
               literal_type(source, value.token) == TYPE_UNKNOWN {
                let local = local_reference(checker, item.left);
                if local >= 0 {
                    let binding .= checker.locals[local];
                    return assignment_field_type(checker, source, Span { start: binding.type_start, end: binding.type_end });
                }
                let origin = assignment_origin(checker, source, record.literal_owner, item.left);
                if origin < 0 { return AssignmentField {}; }
                let binding .= checker.declarations[origin];
                return assignment_field_type(checker, source, Span { start: binding.type_start, end: binding.type_end });
            }
        }
        return literal_assignment_field(checker, source, item.left);
    }
    let members = checker.type_members;
    let property .= members[index];
    if property.kind != TypeSyntaxKind.ObjectProperty { return AssignmentField {}; }
    var span = Span { start: index + 1, end: property.end };
    let ordinal = type_parameter_index(source, members, record.parameters, span);
    if ordinal >= 0 { span = ambient_callback_alias_argument(members, record.site, record.parameters, ordinal); }
    return assignment_field_type(checker, source, span);
}

fn append_assignment_field(display: Diagnostics&, field: AssignmentField) {
    if field.types == TYPE_UNKNOWN { display.text.append("any"); }
    else { append_type(display, field.types); }
    if field.array { display.text.append("[]"); }
}

fn append_index_target(checker: Checker&, source: const u8[:], field: const TypeSyntax&, key: u8, display: Diagnostics&,
                       inferred_unknown: bool = false) -> bool {
    display.text.append(if field.readonly_property { "{ readonly [" } else { "{ [" });
    append_token(source, field.token, display.text);
    display.text.append(": ");
    append_type(display, key);
    display.text.append("]: ");
    if inferred_unknown { display.text.append("unknown"); }
    else if !append_signature_atom(checker, source, Span { start: field.base_end, end: field.end }, display) { return false; }
    display.text.append("; }");
    return true;
}

// The missing-property diagnostic describes the source callback. Keep
// its parameter name even when the contextual signature supplies the type.
fn append_record_callback(checker: Checker&, source: const u8[:], item: i64, context: Span, display: Diagnostics&) -> bool {
    let expressions = checker.expressions;
    let field .= expressions[item];
    if field.left < 0 || context.start >= context.end { return false; }
    let arrow .= expressions[ungroup(expressions, field.left)];
    let returned = inferred_arrow_return(checker, arrow);
    if returned < 0 || arrow.right < 0 || arrow.generic_start != arrow.generic_end { return false; }
    let param .= expressions[arrow.right];
    if param.right >= 0 || param.optional || param.rest || param.binding >= 0 || param.default_value >= 0 { return false; }
    let start, end = own_property_annotation(checker, source, object_member_name(source, field.token), context.start, context.end);
    if start >= end { return false; }
    let signature = callable_annotation(checker, source, start, end);
    let first = signature.parameters.start;
    let nodes = checker.type_members;
    if signature.generic_count != 0 || first >= signature.parameters.end || nodes[first].end != signature.parameters.end ||
       nodes[first].optional || nodes[first].rest || first + 2 != signature.parameters.end ||
       signature.returns.start + 1 != signature.returns.end { return false; }
    let input_name = nodes[first + 1].token;
    let output_name = nodes[signature.returns.start].token;
    let input = primitive_type(source, input_name);
    let output = primitive_type(source, output_name);
    let any_input = spells(source, input_name, "any");
    if (!any_input && (input & (TYPE_STRING | TYPE_NUMBER | TYPE_BOOLEAN)) == 0) ||
       (output == TYPE_UNKNOWN && !spells(source, output_name, "any") && !spells(source, output_name, "unknown")) ||
       (param.left < param.alternate && (param.left + 1 != param.alternate ||
           !spells(source, nodes[param.left].token, object_member_name(source, input_name)))) { return false; }
    let body .= expressions[ungroup(expressions, returned)];
    let name = object_member_name(source, param.token);
    var actual = TYPE_UNKNOWN;
    if body.kind == ExpressionKind.Leaf {
        if spells(source, body.token, name) { actual = input; }
        else if checker.type_owner >= 0 && undefined_guard(checker, source, checker.declarations[checker.type_owner],
                                                           expressions, ungroup(expressions, returned)) {
            actual = TYPE_UNDEFINED;
        } else {
            actual = literal_type(source, body.token);
            if actual == TYPE_UNKNOWN { return false; }
        }
        // A non-strict nullish return widens to any in the source signature.
        if !checker.strict_null_checks && (actual & TYPE_NULLISH) != 0 { actual = TYPE_UNKNOWN; }
    } else if body.kind == ExpressionKind.Property && !any_input {
        let receiver .= expressions[ungroup(expressions, body.left)];
        let key = object_member_name(source, body.token);
        let wrapper = if input == TYPE_STRING { "String" } else if input == TYPE_NUMBER { "Number" } else { "Boolean" };
        if receiver.kind != ExpressionKind.Leaf || !spells(source, receiver.token, name) ||
           global_binding(checker, wrapper).has_type || contains(checker.aliases, wrapper) ||
           object_prototype_property(key) || contains_sorted_name(primitive_members(input), key) { return false; }
        // An unresolved property is already diagnosed in the body and
        // supplies the error type (displayed as any) for the return.
    } else { return false; }
    if actual != TYPE_UNKNOWN && output != TYPE_UNKNOWN && actual != output && output != TYPE_VOID { return false; }
    display.text.push('(');
    append_token(source, param.token, display.text);
    display.text.append(": ");
    append_token(source, input_name, display.text);
    display.text.append(") => ");
    if actual == TYPE_UNKNOWN { display.text.append("any"); }
    else { append_type(display, actual); }
    return true;
}

fn append_assignment_record(checker: Checker&, source: const u8[:], record: AssignmentRecord,
                            display: Diagnostics&, context: Span = Span { start: 0, end: 0 },
                            nested: i64 = -1, nested_type: const u8[:] = "") -> bool {
    if record.site >= 0 {
        let syntax .= checker.type_members[record.site];
        if syntax.kind == TypeSyntaxKind.Object {
            return append_jsx_object_annotation(checker, source, checker.declarations, record.fields, display, 8, true);
        }
        if syntax.kind == TypeSyntaxKind.Qualified && syntax.arguments == 0 {
            append_token(source, checker.type_members[syntax.end - 1].token, display.text);
            return true;
        }
        append_token(source, syntax.token, display.text);
        return syntax.kind == TypeSyntaxKind.Name ||
               append_jsx_type_arguments(checker, source, checker.declarations, record.site + 1, syntax.end, display, 8);
    }
    if record.empty_literal { display.text.append("{}"); return true; }
    display.text.push('{');
    var item = record.literal;
    while item >= 0 {
        let field = assignment_field(checker, source, record, item);
        let show_nested = nested >= 0 && checker.expressions[item].left == nested;
        display.text.push(' ');
        if !append_index_property_name(source, checker.expressions[item].token, display) { return false; }
        display.text.append(": ");
        var literal = field.types == TYPE_BOOLEAN;
        if record.contextual_literal && !literal && context.start < context.end {
            let key = object_member_name(source, checker.expressions[item].token);
            let first, last = own_property_annotation(checker, source, key, context.start, context.end);
            literal = discriminant_literals(checker, source, Span { start: first, end: last });
        }
        if show_nested { display.text.append(nested_type); }
        else if field.types == TYPE_UNKNOWN && !field.array {
            if !record.contextual_literal || !append_record_callback(checker, source, item, context, display) { return false; }
        }
        else if record.contextual_literal && !field.array && literal {
            let value .= checker.expressions[ungroup(checker.expressions, checker.expressions[item].left)];
            if value.kind == ExpressionKind.Leaf {
                if !append_assignment_literal(source, value.token, display) { return false; }
            }
            else { append_assignment_field(display, field); }
        } else { append_assignment_field(display, field); }
        display.text.push(';');
        item = checker.expressions[item].right;
    }
    display.text.append(" }");
    return true;
}

// A literal with the same widened properties as the other branch is
// absorbed by that branch when TypeScript reduces the union.
fn matching_fallback_record(checker: Checker&, source: const u8[:], owner: i64,
                            candidate: Span, literal: i64, context: Span) -> bool {
    let branch = annotated_record(checker, source, owner, candidate.start, candidate.end);
    if branch.fields.start >= branch.fields.end { return false; }
    let target = annotated_record(checker, source, owner, context.start, context.end);
    if target.fields.start >= target.fields.end { return false; }
    var at = branch.fields.start;
    var count = 0;
    while at < branch.fields.end {
        let field .= checker.type_members[at];
        if field.kind != TypeSyntaxKind.ObjectProperty || field.optional { return false; }
        let key = object_member_name(source, field.token);
        let value = object_literal_property(source, checker.expressions, literal, key);
        if value < 0 { return false; }
        let shape = assignment_field(checker, source, branch, at);
        if shape.types == TYPE_UNKNOWN || literal_assignment_field(checker, source, value) != shape { return false; }
        let start, end = own_property_annotation(checker, source, key, target.fields.start, target.fields.end);
        if start < end && assignment_field(checker, source, target, start - 1) != shape { return false; }
        count += 1;
        at = field.end;
    }
    var item = literal;
    while item >= 0 {
        count -= 1;
        item = checker.expressions[item].right;
    }
    return count == 0;
}

// Only a complete set of public instance fields can determine excess
// keys. For C[] the C annotation ends before the array suffix.
fn literal_class_fields(checker: Checker&, source: const u8[:], context: Span) -> Span {
    let empty = Span { start: 0, end: 0 };
    if !signature_atom(checker, context) { return empty; }
    let head .= checker.type_members[context.start];
    let origin, _ = named_annotation_origin(checker, source, context.start, head);
    if origin < checker.declaration_base || origin >= checker.declaration_base + checker.declarations.len ||
       contains(checker.augmentation_heads, origin) { return empty; }
    let class .= checker.all_declarations[origin];
    if !class.class_declaration || class.generic_count > 0 || class.initializer >= 0 ||
       class.class_index_start >= 0 || class.anonymous ||
       merged_class_declaration(checker, source, origin - checker.declaration_base, false) { return empty; }
    let fields = Span { start: origin + 1, end: origin + 1 + class.class_member_count };
    var known = false;
    for &member in checker.all_declarations[fields.start..fields.end] {
        if member.static_member || member.static_block { continue; }
        if member.computed_key >= 0 || member.function_declaration || member.type_start >= member.type_end ||
           member.name.kind != TokenKind.Identifier || source[member.name.start] == '#' { return empty; }
        let visibility, _ = member_modifiers(source, member.statement_start, member.name.start);
        if visibility != 0 { return empty; }
        known = true;
    }
    return if known { fields } else { empty };
}

fn check_record_excess_key(checker: Checker&, source: const u8[:], path: const u8[:], context: Span, token: Token) {
    let operand = partial_operand(checker, source, context);
    let partial = operand.start < operand.end;
    let span = if partial { operand } else { context };
    let record .= checker.type_members[span.start];
    if record.end != span.end || record.base_end != span.end || !builtin_record(checker, source, record) { return; }
    let first = span.start + 1;
    let value = checker.type_members[first].argument_end;
    let keys = contextual_type_span(checker, source, first, value);
    let name = object_member_name(source, token);
    var closest = source[..0];
    var limit = (name.len * 2 / 5 + 1) * 10;
    // A broad index signature or unresolved key may still admit this property.
    if keys.start >= keys.end { return; }
    for i in keys.start..keys.end {
        let key .= checker.type_members[i];
        if key.kind != TypeSyntaxKind.Name || key.end != i + 1 || key.token.kind != TokenKind.String ||
           key.intersection || key.keyof { return; }
        let candidate = object_member_name(source, key.token);
        if candidate == name { return; }
        let score = property_spelling_distance(name, candidate, limit);
        if score < limit { limit = score; closest = candidate; }
    }
    var display = Diagnostics {};
    if partial { display.text.append("Partial<"); }
    display.text.append("Record<");
    if checker.type_members[first].token.kind == TokenKind.Identifier && first + 1 == value {
        append_token(source, checker.type_members[first].token, display.text);
    } else if !append_jsx_union_literals(checker, source, keys, display) { return; }
    display.text.append(", ");
    if !append_generic_result_type(checker, source, Span { start: value, end: span.end }, display) { return; }
    display.text.push('>');
    if partial { display.text.push('>'); }
    seek_diagnostic(checker, source, token.start);
    report_excess_property(checker.diagnostics, path, checker.position, source[token.start..token.end], display.text, closest);
    checker.failed = true;
}

// Forwarding aliases share the union's original name. Its final syntax
// index is unchanged by any outer parentheses around the declaration.
fn declared_union_name(checker: Checker&, source: const u8[:], union: Span) -> const u8[:] {
    for &alias in checker.local_type_aliases {
        if alias.type_end == union.end && alias.type_start <= union.start {
            return source[alias.name.start..alias.name.end];
        }
    }
    for &alias in checker.declarations {
        if alias.alias && alias.type_end == union.end && alias.type_start <= union.start {
            return source[alias.name.start..alias.name.end];
        }
    }
    return "";
}

// A fieldless interface or ThisType marker does not introduce any keys.
// Contextually type the literal with the other constituent, but retain
// the whole intersection when reporting an unknown key.
fn sole_intersection_record(checker: Checker&, source: const u8[:], owner: i64, context: Span) -> Span {
    let empty = Span { start: 0, end: 0 };
    let nodes = checker.type_members;
    let split = nodes[context.start].end;
    if split <= context.start || split >= context.end || !nodes[split].intersection ||
       nodes[split].end != context.end { return empty; }
    var selected = empty;
    var at = context.start;
    while at < context.end {
        let part .= nodes[at];
        let span = Span { start: at, end: part.end };
        at = part.end;
        if part.keyof || part.base_end != part.end { return empty; }
        if part.kind == TypeSyntaxKind.Name && spells(source, part.token, "object") { continue; }
        if part.kind == TypeSyntaxKind.Generic && part.arguments == 1 && spells(source, part.token, "ThisType") &&
           unshadowed_standard_type(checker, source, part.token) { continue; }
        let record = annotated_record(checker, source, owner, span.start, span.end);
        if record.site < 0 || record.parameters.start < record.parameters.end ||
           merged_assignment_record(checker, source, record) { return empty; }
        if record.fields.start == record.fields.end && record.interface_index >= 0 { continue; }
        if selected.start < selected.end || record.fields.start >= record.fields.end { return empty; }
        selected = span;
    }
    return selected;
}

fn check_descriptor_keys(checker: Checker&, source: const u8[:], path: const u8[:], literal: const Expression&,
                         display: const u8[:]) {
    if literal.kind != ExpressionKind.Object || contains(checker.interface_heads, "PropertyDescriptor") ||
       global_binding(checker, "PropertyDescriptor").has_type { return; }
    let keys = "configurable enumerable get set value writable";
    var excess = -1;
    var next = literal.left;
    while next >= 0 {
        let entry .= checker.expressions[next];
        if entry.alternate >= 0 || entry.left < 0 || spells(source, entry.token, "...") { return; }
        let name = object_member_name(source, entry.token);
        if !contains_sorted_name(keys, name) {
            if excess < 0 { excess = next; }
        } else if name == "configurable" || name == "enumerable" || name == "writable" {
            // A bad value takes precedence over excess properties.
            if literal_assignment_field(checker, source, entry.left).types != TYPE_BOOLEAN { return; }
        }
        next = entry.right;
    }
    if excess < 0 { return; }
    let token = checker.expressions[excess].token;
    seek_diagnostic(checker, source, token.start);
    report_excess_property(checker.diagnostics, path, checker.position, source[token.start..token.end], display,
                           primitive_suggestion(object_member_name(source, token), keys));
    checker.failed = true;
}

fn check_excess_property(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                         context: Span, token: Token, class_fields: Span = Span { start: 0, end: 0 },
                         union: Span = Span { start: 0, end: 0 }, intersection: Span = Span { start: 0, end: 0 }) {
    if context.start >= context.end { return; }
    let node .= checker.type_members[context.start];
    let target = if node.kind == TypeSyntaxKind.Object && node.base_end == context.end && !node.keyof {
        AssignmentRecord { fields: Span { start: context.start + 1, end: context.end }, site: context.start }
    } else { annotated_record(checker, source, owner, context.start, context.end) };
    if target.fields.start >= target.fields.end && class_fields.start >= class_fields.end {
        check_record_excess_key(checker, source, path, context, token);
        return;
    }
    let name = object_member_name(source, token);
    var closest = source[..0];
    var limit = (name.len * 2 / 5 + 1) * 10;
    for &member in checker.all_declarations[class_fields.start..class_fields.end] {
        if member.static_member || member.static_block { continue; }
        let candidate = object_member_name(source, member.name);
        if candidate == name { return; }
        let distance = property_spelling_distance(name, candidate, limit);
        if distance < limit { limit = distance; closest = candidate; }
    }
    var indexed = false;
    var at = target.fields.start;
    while at < target.fields.end {
        let field .= checker.type_members[at];
        if field.end <= at { return; }
        // A numeric or symbol index signature leaves unrelated string keys
        // subject to excess property checking. Other signatures may admit them.
        if field.kind == TypeSyntaxKind.IndexSignature {
            if field.invalid_index_parameter || field.arguments != 1 || field.base_end != at + 2 ||
               object_prototype_property(name) { return; }
            let key = broad_index_keys(source, checker.type_members, at + 1, field.base_end);
            if key == TYPE_NUMBER {
                if numeric_index_property(source, token) { return; }
            } else if key != INDEX_SYMBOL_KEY { return; }
            indexed = true;
            at = field.end;
            continue;
        }
        // Symbol keys do not admit extra string keys or participate in spelling suggestions.
        if field.kind == TypeSyntaxKind.ComputedProperty {
            let _, kind = interface_symbol_key(checker, source, field);
            if kind == SymbolSource.Widened { return; }
            at = field.end;
            continue;
        }
        if field.kind != TypeSyntaxKind.ObjectProperty { return; }
        let candidate = object_member_name(source, field.token);
        if candidate == name { return; }
        let distance = property_spelling_distance(name, candidate, limit);
        if distance < limit { limit = distance; closest = candidate; }
        at = field.end;
    }
    if indexed && token.kind == TokenKind.String { closest = source[..0]; }
    if target.interface_index >= 0 {
        let original = checker.declarations[target.interface_index];
        for &declaration, index in checker.declarations {
            if index != target.interface_index && (declaration.interface_type || declaration.class_declaration) &&
               spells(source, declaration.name, object_member_name(source, original.name)) { return; }
        }
    }
    var display = Diagnostics {};
    if union.start < union.end {
        if object_prototype_property(name) { return; }
        let alias = declared_union_name(checker, source, union);
        if alias.len == 0 { return; }
        display.text.append(alias);
    } else if intersection.start < intersection.end {
        var index = intersection.start;
        while index < intersection.end {
            if index != intersection.start { display.text.append(" & "); }
            let part = if index == target.site { target } else { AssignmentRecord { site: index } };
            if !append_assignment_record(checker, source, part, display) { return; }
            index = checker.type_members[index].end;
        }
    } else if class_fields.start < class_fields.end { append_token(source, node.token, display.text); }
    else if !(target.parameters.start < target.parameters.end &&
              append_assertion_target(checker, source, owner, context, display)) &&
            !append_assignment_record(checker, source, target, display) { return; }
    seek_diagnostic(checker, source, token.start);
    report_excess_property(checker.diagnostics, path, checker.position, source[token.start..token.end], display.text, closest);
    checker.failed = true;
}

fn check_union_tag(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                   union: Span, field: const Expression&, actual: u8) {
    let key = object_member_name(source, field.token);
    let value = ungroup(checker.expressions, field.left);
    var item = checker.expressions[value];
    if item.kind != ExpressionKind.Leaf || (!checker.strict_null_checks && (actual & TYPE_NULLISH) != 0) { return; }
    if actual == TYPE_STRING && item.token.kind != TokenKind.String {
        let first, last, _ = expression_annotation(checker, source, checker.declarations, checker.expressions, owner, value);
        if first == last {
            // A mutable binding initialized from a fresh string literal widens
            // to string. Const bindings and const assertions retain the tag.
            let initial = prior_variable_initializer(checker, source, checker.expressions, owner, value, item.token.start, false);
            if initial < 0 || prior_const_initializer(checker, source, checker.expressions, owner, value, item.token.start) >= 0 {
                return;
            }
            let literal .= checker.expressions[initial];
            if literal.kind != ExpressionKind.Leaf || literal.token.kind != TokenKind.String { return; }
        } else if first + 1 != last || !spells(source, checker.type_members[first].token, "string") { return; }
        let slot = saved_flow_slot(checker, source, checker.declarations[owner], checker.expressions, value);
        if slot >= 0 {
            let fact = flow_at(checker, slot, value);
            if fact.literal_start < fact.literal_end { return; }
            var current = fact.value;
            while current >= 0 {
                let flow .= checker.flow_values[current];
                if flow.kind != FlowValueKind.Narrow { break; }
                if flow.included_literal >= 0 {
                    item = checker.expressions[flow.included_literal];
                    if item.token.kind != TokenKind.String { return; }
                    break;
                }
                current = flow.left;
            }
        }
    }
    var choices: Token[>..<] = [];
    var optional = false;
    var i = union.start;
    while i < union.end {
        let part .= checker.type_members[i];
        if part.intersection || part.end <= i || part.end > union.end { return; }
        let first, last = property_annotation_named(checker, source, checker.declarations, key, i, part.end);
        if first <= 0 || first >= last { return; }
        optional = optional || checker.type_members[first - 1].optional;
        for &tag, at in checker.type_members[first..last] {
            if tag.kind != TypeSyntaxKind.Name || tag.end != first + at + 1 || tag.token.kind != TokenKind.String ||
               !plain_discriminant_literal(source, tag.token) || discriminant_literal_equal(source, tag.token, item.token) { return; }
            choices.push(tag.token);
        }
        i = part.end;
    }
    if choices.len == 0 || (optional && actual == TYPE_UNDEFINED && !checker.exact_optional_property_types) { return; }
    var expected = Diagnostics {};
    if !append_sorted_string_literals(source, choices, expected) { return; }
    let distinct = object_member_name(source, choices[0]) != object_member_name(source, choices[choices.len - 1]);
    if optional && checker.strict_null_checks && !checker.exact_optional_property_types &&
       (distinct || item.token.kind != TokenKind.String) { expected.text.append(" | undefined"); }
    var supplied = Diagnostics {};
    if item.token.kind == TokenKind.String || literal_type(source, item.token) == TYPE_BOOLEAN {
        if !append_assignment_literal(source, item.token, supplied) { return; }
    } else if actual == TYPE_NULL || actual == TYPE_UNDEFINED || actual == TYPE_NUMBER || actual == TYPE_BOOLEAN || actual == TYPE_STRING {
        append_type(supplied, actual);
    } else { return; }
    if distinct && item.token.kind == TokenKind.String &&
       suggest_string_choice(checker, source, path, field.token.start, item.token, choices, supplied.text, expected.text) { return; }
    seek_diagnostic(checker, source, field.token.start);
    report_named_type_mismatch(checker.diagnostics, path, checker.position, supplied.text, expected.text);
    checker.failed = true;
}

struct UnionAssignmentSite {
    start: i64 = -1,
    offset: i64 = -1,
    argument: bool = false,
}

// For a property shared by all branches, first compare against the union
// of the property types. If only the selected branch rejects the value,
// the diagnostic belongs to the enclosing assignment or call argument.
fn check_shared_union_field(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                            object: const Expression&, member: const Expression&, union: Span, branch: Span,
                            property: Span, target: Span, site: UnionAssignmentSite, actual: u8, expected: u8) -> bool {
    let nested = actual == TYPE_UNKNOWN;
    if !checker.strict_null_checks || (!nested && (actual & (actual - 1)) != 0) ||
       (expected == TYPE_UNKNOWN && checker.type_members[property.start].kind != TypeSyntaxKind.Object) { return false; }
    let name = object_member_name(source, member.token);
    var types: u8 = 0;
    var shape = Span { start: 0, end: 0 };
    var start = union.start;
    while start < union.end {
        let part .= checker.type_members[start];
        let first, last = property_annotation_named(checker, source, checker.declarations, name, start, part.end);
        if first <= 0 || first >= last || checker.type_members[first - 1].optional { return false; }
        let span = Span { start: first, end: last };
        if discriminant_literals(checker, source, span) && !spells(source, checker.type_members[first].token, "null") { return false; }
        let value = resolve_annotation(checker, source, checker.declarations, checker.type_members, first, last);
        if value == TYPE_UNKNOWN {
            if shape.start < shape.end || checker.type_members[first].kind != TypeSyntaxKind.Object ||
               checker.type_members[first].base_end != last { return false; }
            if expected == TYPE_UNKNOWN && (actual & TYPE_NULLISH) == 0 &&
               (first + 1 >= last || checker.type_members[first + 1].optional) { return false; }
            shape = span;
        } else { types |= value; }
        start = part.end;
    }
    var wanted = Diagnostics {};
    if shape.start < shape.end && !append_jsx_prop_annotation(checker, source, checker.declarations, shape, false, wanted) {
        return false;
    }
    var value = Diagnostics {};
    if nested {
        let child .= checker.expressions[member.left];
        if shape.start >= shape.end || !matching_fallback_record(checker, source, owner, shape, child.left, shape) ||
           !append_assignment_record(checker, source, AssignmentRecord { literal: child.left }, value) { return false; }
    } else { append_type(value, actual); }
    if !nested && (types & actual) == 0 {
        if types != 0 && (shape.start == shape.end || (actual & TYPE_NULLISH) != 0) {
            if wanted.text.len > 0 { wanted.text.append(" | "); }
            append_type(wanted, types);
        }
        seek_diagnostic(checker, source, member.token.start);
        report_named_type_mismatch(checker.diagnostics, path, checker.position, value.text, wanted.text);
        checker.failed = true;
        return true;
    }
    if site.start != object.token.start { return false; }
    if expected != TYPE_UNKNOWN {
        wanted.text.clear();
        append_type(wanted, expected);
    }
    let record = annotated_record(checker, source, owner, branch.start, branch.end);
    let supplied = AssignmentRecord { literal: object.left, contextual_literal: true };
    var display = Diagnostics {};
    if !append_assignment_record(checker, source, supplied, display, record.fields, if nested { member.left } else { -1 }, value.text) ||
       !report_union_assignment(checker, source, path, site.offset, display.text, target, site.argument) { return false; }
    append_assignment_property_detail(checker, name, value.text, wanted.text);
    return true;
}

fn append_assignment_property_detail(checker: Checker&, name: const u8[:], value: const u8[:], wanted: const u8[:],
                                     indent: const u8[:] = "") {
    checker.diagnostics.text.append(indent);
    checker.diagnostics.text.append("  Types of property '");
    checker.diagnostics.text.append(name);
    checker.diagnostics.text.append("' are incompatible.\n");
    checker.diagnostics.text.append(indent);
    checker.diagnostics.text.append("    Type '");
    checker.diagnostics.text.append(value);
    checker.diagnostics.text.append("' is not assignable to type '");
    checker.diagnostics.text.append(wanted);
    checker.diagnostics.text.append("'.\n");
}

fn report_union_assignment(checker: Checker&, source: const u8[:], path: const u8[:], offset: i64,
                           supplied: const u8[:], union: Span, argument: bool, conflict: const u8[:] = "") -> bool {
    var outer = Diagnostics {};
    var index = union.start;
    while index < union.end {
        let part .= checker.type_members[index];
        if index > union.start { outer.text.append(if part.intersection { " & " } else { " | " }); }
        // An element alias in U[] shares its syntax node with the array.
        if part.kind == TypeSyntaxKind.Name && (part.end == index + 1 || signature_atom(checker, union)) {
            append_token(source, part.token, outer.text);
        } else if part.kind == TypeSyntaxKind.Object && part.end == part.base_end {
            let fields = Span { start: index + 1, end: part.end };
            if !append_jsx_object_annotation(checker, source, checker.declarations, fields, outer, 8) { return false; }
        } else { return false; }
        index = part.end;
    }
    if conflict.len == 0 {
        report_assignment_difference(checker, source, path, offset, supplied, outer.text, argument);
    } else {
        report_assignment_difference(checker, source, path, offset, supplied, "never", argument);
        checker.diagnostics.text.append("  The intersection '");
        checker.diagnostics.text.append(outer.text);
        checker.diagnostics.text.append("' was reduced to 'never' because property '");
        checker.diagnostics.text.append(conflict);
        checker.diagnostics.text.append("' has conflicting types in some constituents.\n");
    }
    return true;
}

fn all_branches_require_fields(checker: Checker&, source: const u8[:], owner: i64, span: Span) -> bool {
    if span.start >= span.end || checker.type_members[span.start].end >= span.end { return false; }
    var i = span.start;
    while i < span.end {
        let branch .= checker.type_members[i];
        if branch.intersection || branch.end <= i || branch.end > span.end { return false; }
        let record = annotated_record(checker, source, owner, i, branch.end);
        var field = record.fields.start;
        var required = false;
        while field < record.fields.end {
            let entry .= checker.type_members[field];
            if entry.kind == TypeSyntaxKind.ObjectProperty && !entry.optional &&
               !object_prototype_property(object_member_name(source, entry.token)) { required = true; break; }
            field = entry.end;
        }
        if !required { return false; }
        i = branch.end;
    }
    return true;
}

// A script-level interface merges with the library wrapper. In a module
// the same spelling can instead name an unrelated local interface.
fn augmented_wrapper(checker: Checker&, source: const u8[:], index: i64) -> const u8[:] {
    if index < 0 || checker.is_module || (checker.libraries & LIB_ES5) == 0 { return ""; }
    let part .= checker.declarations[index];
    if !part.interface_type || part.namespace_owner >= 0 || part.generic_count > 0 { return ""; }
    let name = object_member_name(source, part.name);
    return if name == "Number" || name == "Boolean" || name == "String" { name } else { "" };
}

struct RecordContainer {
    array: InferenceShapeKind = InferenceShapeKind.Unknown,
    generic: i64 = -1,
    intersection: Span = Span { start: 0, end: 0 },
}

fn append_record_container(checker: Checker&, source: const u8[:], container: RecordContainer,
                           element: const u8[:], display: Diagnostics&, target: bool) {
    if container.generic >= 0 {
        append_token(source, checker.type_members[container.generic].token, display.text);
        display.text.push('<');
        display.text.append(element);
        display.text.push('>');
    } else {
        if target && container.array == InferenceShapeKind.ReadonlyArray { display.text.append("readonly "); }
        display.text.append(element);
        display.text.append("[]");
    }
}

// Missing properties are listed after the interface's own members, in
// depth-first base order. Overrides, overloads and diamonds contribute once.
fn inherited_requirements(checker: Checker&, source: const u8[:], owner: i64, shape: Span, fields: i64[>..<]&) -> bool {
    let nodes = checker.type_members;
    let first = interface_heritage_end(nodes, shape.start, shape.end);
    var pending: Span[>..<] = [];
    var seen: i64[>..<] = [];
    enqueue_interface_bases(nodes, shape.start, first, pending);
    if pending.len != first - shape.start { return false; }
    while pending.len > 0 {
        let input = pending.pop();
        let base = local_record_declaration(checker, source, input, owner);
        if base < 0 || base == owner { return false; }
        var visited = false;
        for index in seen { if index == base { visited = true; break; } }
        if visited { continue; }
        seen.push(base);
        let declaration .= checker.declarations[base];
        if !declaration.interface_type || declaration.generic_count != 0 ||
           declaration.namespace_owner != checker.declarations[owner].namespace_owner { return false; }
        let members = declaration_type_shape(nodes, declaration);
        var at = interface_heritage_end(nodes, members.start, members.end);
        let prior = pending.len;
        enqueue_interface_bases(nodes, members.start, at, pending);
        if pending.len - prior != at - members.start { return false; }
        while at < members.end {
            let current = at;
            let field .= nodes[current];
            if field.kind != TypeSyntaxKind.ObjectProperty || field.end <= current ||
               field.token.kind != TokenKind.Identifier { return false; }
            at = field.end;
            let name = object_member_name(source, field.token);
            if object_prototype_property(name) { continue; }
            let start, end = own_property_annotation(checker, source, name, first, shape.end);
            if start < end { continue; }
            var repeated = false;
            for other in fields {
                if object_member_name(source, nodes[other].token) == name { repeated = true; break; }
            }
            if !repeated { fields.push(current); }
        }
    }
    // TS-Rust instead lists the inherited portion in source order.
    if !checker.typescript { sort(fields) { a, b => nodes[a].token.start < nodes[b].token.start } }
    return true;
}

fn check_overload_object_result(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                                arrow: const Expression&, param: Token, input: u8, result: Span) -> bool {
    let expressions = checker.expressions;
    let body .= expressions[ungroup(expressions, arrow.left)];
    let fields = Span { start: result.start+1, end: result.end };
    var display = Diagnostics {};
    display.text.push('{');
    var at = body.left;
    while at >= 0 {
        let entry .= expressions[at];
        if entry.left < 0 || entry.alternate >= 0 || entry.token.kind != TokenKind.Identifier { return false; }
        let key = object_member_name(source, entry.token);
        let first, last = own_property_annotation(checker, source, key, fields.start, fields.end);
        var expected = TYPE_UNKNOWN;
        if first != last {
            if first+1 != last || checker.type_members[first].kind != TypeSyntaxKind.Name { return false; }
            expected = primitive_type(source, checker.type_members[first].token);
            if expected != TYPE_STRING && expected != TYPE_NUMBER && expected != TYPE_BOOLEAN { return false; }
        }
        let value = ungroup(expressions, entry.left);
        let item .= expressions[value];
        let name = object_member_name(source, param);
        var actual = TYPE_UNKNOWN;
        if item.kind == ExpressionKind.Leaf {
            actual = literal_type(source, item.token);
            if spells(source, item.token, name) { actual = input; }
            else if actual == TYPE_UNKNOWN && (item.token.kind != TokenKind.Identifier || local_reference(checker, value) >= 0 ||
                     module_value_reference(checker, source, expressions, owner, value) >= 0) { return false; }
        } else if item.kind == ExpressionKind.Property && expressions[item.left].kind == ExpressionKind.Leaf &&
                  spells(source, expressions[item.left].token, name) {
            let member = object_member_name(source, item.token);
            if input == TYPE_STRING && member == "length" { actual = TYPE_NUMBER; }
            else if object_prototype_property(member) || contains_sorted_name(primitive_members(input), member) { return false; }
        } else { return false; }
        if expected != TYPE_UNKNOWN && actual != TYPE_UNKNOWN && !assignable(actual, expected, checker.strict_null_checks) {
            begin_last_overload_error(checker, source, path, entry.token.start);
            checker.diagnostics.text.append("Type '");
            append_type(checker.diagnostics, actual);
            checker.diagnostics.text.append("' is not assignable to type '");
            append_type(checker.diagnostics, expected);
            checker.diagnostics.text.append("'.\n");
            return true;
        }
        display.text.push(' ');
        display.text.append(key);
        display.text.append(": ");
        // An unresolved value recovers to any. Checking the callback body
        // still reports the original name or property error independently.
        if actual == TYPE_UNKNOWN { display.text.append("any"); }
        else { append_type(display, actual); }
        display.text.push(';');
        at = entry.right;
    }
    if body.left >= 0 { display.text.push(' '); }
    display.text.push('}');
    let supplied = AssignmentRecord { literal: body.left, empty_literal: body.left < 0 };
    let wanted = AssignmentRecord { fields: fields, site: result.start };
    check_missing_record_fields(checker, source, path, supplied, wanted, expression_start(expressions, arrow.left),
                                Span { start: 0, end: 0 }, false, true, true, false, RecordContainer {}, -1, null, display.text);
    return true;
}

fn check_missing_record_fields(checker: Checker&, source: const u8[:], path: const u8[:],
                               supplied: AssignmentRecord, wanted: AssignmentRecord, offset: i64,
                               union: Span = Span { start: 0, end: 0 }, argument: bool = false,
                               overload: bool = false, report: bool = true, indexed: bool = false,
                               container: RecordContainer = RecordContainer {}, receiver: i64 = -1,
                               parameter_detail: Diagnostics? = null, supplied_label: const u8[:] = "") -> bool {
    let members = checker.type_members;
    // An index signature constrains property values without guaranteeing a
    // named property. Call and construct signatures likewise add no fields.
    var signature = -1;
    var paired = false;
    var at = supplied.fields.start;
    while at < supplied.fields.end {
        let member .= members[at];
        if member.end <= at { return false; }
        if indexed && member.kind == TypeSyntaxKind.Function {
            if signature >= 0 { return false; }
            signature = at;
        } else if member.kind != TypeSyntaxKind.ObjectProperty &&
                  !(indexed && member.kind == TypeSyntaxKind.IndexSignature) { return false; }
        at = member.end;
    }
    let wrapper = augmented_wrapper(checker, source, supplied.interface_index);
    var missing: Span[5] = default<Span[5]>();
    var count = 0;
    var item = if wanted.literal >= 0 { wanted.literal } else { wanted.fields.start };
    var limit = wanted.fields.end;
    var inherited = Span { start: 0, end: 0 };
    var requirements: i64[>..<] = [];
    // For an empty source every required field is missing. Visit the
    // derived interface first, then the fields it did not redeclare.
    if supplied.empty_literal && wanted.literal < 0 && item < limit && members[item].kind == TypeSyntaxKind.Name {
        if members[item].end != item + 1 || members[item].keyof { return false; }
        inherited.start, inherited.end = object_member_span(checker, source, checker.declarations, item, item + 1);
        if inherited.start >= inherited.end { return false; }
        item += 1;
    } else if wanted.compare_inherited && supplied.interface_index >= 0 && wanted.interface_index >= 0 &&
              supplied.parameters.start == supplied.parameters.end && wanted.parameters.start == wanted.parameters.end &&
              item < limit && members[item].kind == TypeSyntaxKind.Name {
        if !inherited_requirements(checker, source, wanted.interface_index, wanted.fields, requirements) { return false; }
        item = interface_heritage_end(members, item, limit);
    }
    var base = false;
    var group = wanted.fields.start;
    var prior = 0;
    while item >= 0 {
        if wanted.literal < 0 && item >= limit {
            if base || inherited.start >= inherited.end { break; }
            base = true;
            prior = count;
            group = inherited.start;
            item = inherited.start;
            limit = inherited.end;
        }
        let current = item;
        if wanted.literal >= 0 {
            let entry .= checker.expressions[current];
            if entry.alternate >= 0 || spells(source, entry.token, "...") { return false; }
            item = entry.right;
        } else {
            let entry .= members[current];
            if signature >= 0 && entry.kind == TypeSyntaxKind.Function && entry.end > current {
                if paired || spells(source, members[signature].token, "new") != spells(source, entry.token, "new") { return false; }
                paired = true;
                item = entry.end;
                continue;
            }
            if indexed && entry.kind == TypeSyntaxKind.IndexSignature && entry.end > current {
                item = entry.end;
                continue;
            }
            if entry.kind != TypeSyntaxKind.ObjectProperty || entry.end <= current { return false; }
            item = entry.end;
            if entry.optional { continue; }
        }
        let token = if wanted.literal >= 0 { checker.expressions[current].token } else { members[current].token };
        let name = object_member_name(source, token);
        if object_prototype_property(name) || (signature >= 0 && function_object_property(name)) { continue; }
        if wrapper == "Number" && contains_sorted_name(NUMBER_MEMBERS, name) { continue; }
        if wrapper == "String" && contains_sorted_name(STRING_MEMBERS, name) {
            let library, _ = string_member_library(name);
            if library == 0 || (checker.libraries & library) != 0 { continue; }
        }
        if base {
            let first, last = own_property_annotation(checker, source, name, wanted.fields.start + 1, wanted.fields.end);
            if first < last { continue; }
        }
        if supplied.literal >= 0 {
            if object_literal_property(source, checker.expressions, supplied.literal, name) >= 0 { continue; }
        } else {
            let start, end = own_property_annotation(checker, source, name, supplied.fields.start, supplied.fields.end);
            if start < end { continue; }
            if container.intersection.start < container.intersection.end {
                let first, last = own_property_annotation(checker, source, name, container.intersection.start, container.intersection.end);
                if first < last { continue; }
            }
        }
        var position = count;
        if supplied.empty_literal && wanted.literal < 0 && group > 0 &&
           members[group - 1].kind == TypeSyntaxKind.MergedInterface {
            // Merged declarations store later overloads first, but missing
            // properties are listed once each in source order.
            let start, end = own_property_annotation(checker, source, name, group, current);
            if start < end { continue; }
            if position > missing.len { position = missing.len; }
            while position > prior && missing[position - 1].start > token.start {
                if position < missing.len { missing[position] = missing[position - 1]; }
                position -= 1;
            }
        }
        if position < missing.len { missing[position] = Span { start: token.start, end: token.end }; }
        count += 1;
    }
    for requirement in requirements {
        let field .= members[requirement];
        if field.optional { continue; }
        let name = object_member_name(source, field.token);
        let start, end = own_property_annotation(checker, source, name, supplied.fields.start, supplied.fields.end);
        if start < end { continue; }
        if count < missing.len { missing[count] = Span { start: field.token.start, end: field.token.end }; }
        count += 1;
    }
    if count == 0 || (signature >= 0 && !paired) { return false; }
    if merged_assignment_record(checker, source, supplied) { return false; }
    var left = Diagnostics {};
    var right = Diagnostics {};
    if supplied_label.len > 0 { right.text.append(supplied_label); }
    else if receiver >= 0 {
        // A method receives the widened object, including its sibling signatures.
        if !append_closed_index_object(checker, source, checker.expressions, receiver, false, right, 8,
                                       supplied.literal_owner, "", true) { return false; }
    } else if !append_assignment_record(checker, source, supplied, right, wanted.fields) { return false; }
    if !append_assignment_record(checker, source, wanted, left) { return false; }
    if !report { return true; }
    distinguish_record_names(checker, source, path, supplied, wanted, right, left);
    let wrapped = container.generic >= 0 || container.array != InferenceShapeKind.Unknown;
    let nested = union.start < union.end || supplied.object_keyword || wrapped;
    let shown = if count > 5 { 4 } else { count };
    if parameter_detail != null {
        parameter_detail.text.append("  ");
        report_missing_required_properties(parameter_detail, path, checker.position, right.text, left.text,
                                           source, missing[..shown], count - shown, true);
        return true;
    }
    if wrapped {
        var actual = Diagnostics {};
        var expected = Diagnostics {};
        append_record_container(checker, source, container, right.text, actual, false);
        append_record_container(checker, source, container, left.text, expected, true);
        report_assignment_difference(checker, source, path, offset, actual.text, expected.text, argument);
        // The entire source intersection must satisfy the target's first constituent.
        if container.intersection.start < container.intersection.end {
            right.text.clear();
            right.text.append(actual.text);
        }
    } else if supplied.object_keyword {
        report_assignment_difference(checker, source, path, offset, "object", left.text, argument);
    } else if nested {
        if !report_union_assignment(checker, source, path, offset, right.text, union, argument) { return false; }
    } else if overload {
        begin_last_overload_error(checker, source, path, offset);
    } else {
        seek_diagnostic(checker, source, offset);
    }
    report_missing_required_properties(checker.diagnostics, path, checker.position, right.text, left.text,
                                       source, missing[..shown], count - shown, nested, overload);
    checker.failed = true;
    return true;
}

// A typeof query on an unannotated object captures its widened fields.
// Use that shape both for a direct parameter and for an inferred constraint.
fn check_query_record_argument(checker: Checker&, source: const u8[:], path: const u8[:], context: Span,
                               value: i64, actual: u8, offset: i64) -> bool {
    if context.start < 0 || context.start + 1 != context.end { return false; }
    let query .= checker.type_members[context.start];
    if query.kind != TypeSyntaxKind.Query || query.keyof || query.base_end != context.end ||
       query.end != context.end || query.arguments != 0 { return false; }
    let name = source[query.token.start..query.token.end];
    let symbol = get(checker.symbols, name);
    if symbol == null || contains(checker.imports, name) || lexical_value_in_type(checker, source, query.token, name) ||
       (checker.namespace_declarations.count > 0 && lexical_namespace_member(checker, source, name, false) >= 0) { return false; }
    let declaration .= checker.declarations[symbol];
    if declaration.type_start < declaration.type_end || declaration.initializer < 0 || declaration.binding_leaf { return false; }
    let record = assignment_record(checker, source, symbol);
    if record.literal < 0 && !record.empty_literal { return false; }
    let input .= checker.expressions[ungroup(checker.expressions, value)];
    if actual == TYPE_UNKNOWN {
        return input.kind == ExpressionKind.Object && input.left < 0 && record.literal >= 0 &&
               check_missing_record_fields(checker, source, path, AssignmentRecord { empty_literal: true }, record, offset);
    }
    if actual == TYPE_NEVER || (actual & (actual - 1)) != 0 { return false; }
    var missing = (actual & (TYPE_NULLISH | TYPE_VOID)) != 0;
    if missing && !checker.strict_null_checks && actual != TYPE_VOID { return false; }
    if !missing {
        let wrapper = if actual == TYPE_STRING { "String" } else if actual == TYPE_NUMBER { "Number" }
                      else if actual == TYPE_BIGINT { "BigInt" } else { "Boolean" };
        if contains(checker.aliases, wrapper) || global_binding(checker, wrapper).has_type { return false; }
    }
    var at = record.literal;
    while at >= 0 {
        let field .= checker.expressions[at];
        if field.alternate >= 0 || field.left < 0 || spells(source, field.token, "...") { return false; }
        let key = object_member_name(source, field.token);
        if !missing && !object_prototype_property(key) && !contains_sorted_name(primitive_members(actual), key) {
            missing = true;
        }
        at = field.right;
    }
    if !missing { return false; }
    var expected = Diagnostics {};
    if !append_assignment_record(checker, source, record, expected) { return false; }
    var supplied = Diagnostics {};
    append_type(supplied, actual);
    report_assignment_difference(checker, source, path, offset, supplied.text, expected.text, true);
    return true;
}

// A record containing only named properties has no call or construct signature.
// Interfaces also lack the implicit index signature available on object literals.
fn check_record_signature_target(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                                  target: Span, value: i64, offset: i64, argument: bool) -> bool {
    if target.start >= target.end { return false; }
    let nodes = checker.type_members;
    let head .= nodes[target.start];
    if head.end != target.end || head.base_end != target.end || head.keyof { return false; }
    let first = if head.kind == TypeSyntaxKind.Object { target.start + 1 } else { target.start };
    if first >= target.end { return false; }
    let field .= nodes[first];
    let indexed = field.kind == TypeSyntaxKind.IndexSignature;
    if field.end != target.end || (!indexed && field.kind != TypeSyntaxKind.GenericFunction &&
       field.kind != TypeSyntaxKind.Function) || field.abstract_constructor { return false; }
    let origin = assignment_origin(checker, source, owner, value);
    if origin < 0 { return false; }
    let record = assignment_record(checker, source, origin);
    if record.site < 0 && record.literal < 0 && !record.empty_literal { return false; }
    let fields = if record.interface_index >= 0 { declaration_type_shape(nodes, checker.declarations[record.interface_index]) }
                 else { record.fields };
    var at = fields.start;
    var indexer = -1;
    var returns_string = false;
    while at < fields.end {
        let part .= nodes[at];
        if part.kind == TypeSyntaxKind.IndexSignature {
            if indexed && indexer >= 0 { return false; }
            indexer = at;
        } else if part.kind == TypeSyntaxKind.Function || part.kind == TypeSyntaxKind.GenericFunction {
            if !indexed && spells(source, part.token, "new") == spells(source, field.token, "new") { return false; }
            if indexed {
                let signature = callable_annotation(checker, source, at, part.end);
                if signature.returns.start + 1 == signature.returns.end &&
                   spells(source, nodes[signature.returns.start].token, "string") { returns_string = true; }
            }
        } else if part.kind != TypeSyntaxKind.ObjectProperty { return false; }
        at = part.end;
    }
    var actual = Diagnostics {};
    if !append_assignment_record(checker, source, record, actual) { return false; }
    var expected = Diagnostics {};
    var detail = Diagnostics {};
    var location = offset;
    if indexed {
        if record.interface_index < 0 || field.arguments != 1 || field.base_end != first + 2 ||
           field.base_end + 1 != field.end || field.invalid_index_parameter { return false; }
        let key = broad_index_keys(source, nodes, first + 1, field.base_end);
        if key != TYPE_NUMBER && key != TYPE_STRING { return false; }
        if key == TYPE_STRING && spells(source, nodes[field.base_end].token, "any") { return false; }
        // When invoking the source would satisfy the index signature,
        // TypeScript points to the expression that could be called.
        if returns_string && key == TYPE_NUMBER && indexer < 0 &&
           (spells(source, nodes[field.base_end].token, "string") || spells(source, nodes[field.base_end].token, "any") ||
            spells(source, nodes[field.base_end].token, "unknown")) {
            location = expression_start(checker.expressions, value);
        }
        if !append_index_target(checker, source, field, key, expected) { return false; }
        if indexer >= 0 {
            let index .= nodes[indexer];
            if index.arguments != 1 || index.invalid_index_parameter || index.base_end + 1 != index.end { return false; }
            let from = broad_index_keys(source, nodes, indexer + 1, index.base_end);
            if from != key && !(from == TYPE_STRING && key == TYPE_NUMBER) { return false; }
            let given = primitive_type(source, nodes[index.base_end].token);
            let wanted = primitive_type(source, nodes[field.base_end].token);
            if given == TYPE_UNKNOWN || wanted == TYPE_UNKNOWN || assignable(given, wanted, checker.strict_null_checks) { return false; }
            detail.text.append("  '");
            append_type(detail, from);
            if from != key { detail.text.append("' and '"); append_type(detail, key); }
            detail.text.append("' index signatures are incompatible.\n    Type '");
            append_type(detail, given);
            detail.text.append("' is not assignable to type '");
            append_type(detail, wanted);
        } else {
            detail.text.append("  Index signature for type '");
            append_type(detail, key);
            detail.text.append("' is missing in type '");
            detail.text.append(actual.text);
        }
    } else {
        let signature, construct, _ = assignment_signature(checker, source, target);
        if signature.returns.start >= signature.returns.end { return false; }
        detail.text.append("  Type '");
        detail.text.append(actual.text);
        detail.text.append("' provides no match for the signature '");
        if construct { expected.text.append("new "); detail.text.append("new "); }
        let _, count = append_simple_signature(checker, source, signature, expected);
        if count < 0 { return false; }
        append_simple_signature(checker, source, signature, detail, true);
    }
    report_assignment_difference(checker, source, path, location, actual.text, expected.text, argument);
    checker.diagnostics.text.append(detail.text);
    checker.diagnostics.text.append("'.\n");
    return true;
}

fn check_inferred_function_target(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                                  target: i64, initializer: i64, value: i64, offset: i64) -> bool {
    let origin = assignment_origin(checker, source, owner, value);
    if origin < 0 { return false; }
    let declaration .= checker.declarations[origin];
    var expected = Diagnostics {};
    var result = FunctionResultDisplay {};
    if !append_function_value(checker, source, target, initializer, expected, result, true) || result.start < 4 { return false; }
    let span = Span { start: declaration.type_start, end: declaration.type_end };
    let signature, constructor, _ = assignment_signature(checker, source, span);
    if signature.returns.start < signature.returns.end {
        // No source parameters need checking for a nullary function.
        if constructor || signature.generic_count > 0 || signature.parameters.start != signature.parameters.end ||
           !signature_atom(checker, signature.returns) { return false; }
        let token = checker.type_members[signature.returns.start].token;
        let from = primitive_type(source, token);
        if (from == TYPE_UNKNOWN && !spells(source, token, "unknown")) || from == TYPE_NEVER || (from & TYPE_NULLISH) != 0 { return false; }
        let arrow .= checker.expressions[ungroup(checker.expressions, initializer)];
        let returned = arrow_return_annotation(checker, source, checker.expressions, arrow);
        let generics = Span { start: arrow.generic_start, end: arrow.generic_end };
        let generic = type_parameter_index(source, checker.type_members, generics, returned);
        if generic >= 0 {
            var at = generics.start;
            for _ in generic { at = checker.type_members[at].end; }
            if checker.type_members[at].end != at + 1 { return false; }
        } else if result.literal_union {
            if (result.primitive & from) != 0 { return false; }
        } else {
            let to = if signature_atom(checker, returned) { primitive_type(source, checker.type_members[returned.start].token) }
                     else { result.primitive };
            if to == TYPE_UNKNOWN || to == TYPE_VOID || (from != TYPE_UNKNOWN && assignable(from, to, checker.strict_null_checks)) { return false; }
        }
        var supplied = Diagnostics {};
        let _, count = append_simple_signature(checker, source, signature, supplied);
        if count < 0 { return false; }
        report_assignment_difference(checker, source, path, offset, supplied.text, expected.text, false);
        let message = checker.diagnostics;
        let label = expected.text[result.start..];
        message.text.append("  Type '");
        message.text.append(primitive_name(from));
        message.text.append("' is not assignable to type '");
        message.text.append(label);
        message.text.append("'.\n");
        if generic >= 0 {
            message.text.append("  ");
            append_parameter_mismatch(message, primitive_name(from), label, "");
        }
        return true;
    }
    let record = assignment_record(checker, source, origin);
    if record.site < 0 && record.literal < 0 && !record.empty_literal { return false; }
    let fields = if record.interface_index >= 0 { declaration_type_shape(checker.type_members, checker.declarations[record.interface_index]) }
                 else { record.fields };
    var at = fields.start;
    while at < fields.end {
        if checker.type_members[at].kind != TypeSyntaxKind.ObjectProperty { return false; }
        at = checker.type_members[at].end;
    }
    var actual = Diagnostics {};
    if !append_assignment_record(checker, source, record, actual) { return false; }
    report_assignment_difference(checker, source, path, offset, actual.text, expected.text, false);
    let message = checker.diagnostics;
    message.text.append("  Type '");
    message.text.append(actual.text);
    message.text.append("' provides no match for the signature '");
    message.text.append(expected.text[..result.start - 4]);
    message.text.append(": ");
    message.text.append(expected.text[result.start..]);
    message.text.append("'.\n");
    return true;
}

// Infer a class instance from constructor parameter properties. Resolve the
// constructor in the initializer's namespace even if the instance was copied.
fn instance_primitive_argument(checker: Checker&, source: const u8[:], arguments: Span) -> u8 {
    if arguments.start + 1 != arguments.end { return TYPE_UNKNOWN; }
    let item .= checker.type_members[arguments.start];
    if item.kind != TypeSyntaxKind.Name || item.keyof || item.base_end != arguments.end { return TYPE_UNKNOWN; }
    return primitive_type(source, item.token);
}

fn constructed_primitive_argument(checker: Checker&, source: const u8[:], local: i64, call: const Expression&) -> u8 {
    if call.type_arguments > 0 {
        return instance_primitive_argument(checker, source, Span { start: call.type_start, end: call.type_end });
    }
    let class .= checker.declarations[local];
    if class.generic_count != 1 || class.generic_start + 1 != class.generic_end ||
       checker.type_members[class.generic_start].const_parameter || call.spread_arguments || call.alternate != 1 {
        return TYPE_UNKNOWN;
    }
    let ctor, known = class_constructor_signature(checker, source, local);
    if !known || ctor.rest || ctor.parameters.start == ctor.parameters.end { return TYPE_UNKNOWN; }
    let formal .= checker.parameters[ctor.parameters.start];
    if type_parameter_index(source, checker.type_members, Span { start: class.generic_start, end: class.generic_end },
                            Span { start: formal.type_start, end: formal.type_end }) != 0 { return TYPE_UNKNOWN; }
    let field = literal_assignment_field(checker, source, checker.expressions[call.right].left);
    return if field.array { TYPE_UNKNOWN } else { field.types };
}

// A type parameter used only by a constructor does not distinguish instances.
// A parameter property, field or method signature exposes it on the instance.
fn instance_exposes_parameter(checker: Checker&, source: const u8[:], local: i64) -> bool {
    let class .= checker.declarations[local];
    let generic = Span { start: class.generic_start, end: class.generic_end };
    for &member in checker.declarations[local + 1..local + 1 + class.class_member_count] {
        if member.static_member || member.static_block || member.generic_count > 0 { continue; }
        if member.function_declaration {
            let constructor = spells(source, member.name, "constructor");
            for &param in checker.parameters[member.parameter_start..member.parameter_end] {
                if constructor && !param.property { continue; }
                var span = Span { start: param.type_start, end: param.type_end };
                if span.start + 2 == span.end && checker.type_members[span.start + 1].kind == TypeSyntaxKind.ArraySuffix {
                    span.end -= 1;
                }
                if type_parameter_index(source, checker.type_members, generic, span) == 0 { return true; }
            }
            if constructor { continue; }
        }
        if type_parameter_index(source, checker.type_members, generic,
                      Span { start: member.type_start, end: member.type_end }) == 0 { return true; }
        else if member.type_start + 2 == member.type_end &&
                checker.type_members[member.type_start + 1].kind == TypeSyntaxKind.ArraySuffix &&
                type_parameter_index(source, checker.type_members, generic,
                    Span { start: member.type_start, end: member.type_start + 1 }) == 0 { return true; }
    }
    return false;
}

// An empty instance supplies no candidates for the type parameter of C<T>.
// Keep the source's declared type argument even after an instanceof guard.
fn check_inferred_instance_fields(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                                 generic: Span, input: Span, value: i64, offset: i64) -> bool {
    let nodes = checker.type_members;
    let expressions = checker.expressions;
    let root = ungroup(expressions, value);
    if !checker.has_class_binding || expressions[root].kind != ExpressionKind.Leaf ||
       expressions[root].token.kind != TokenKind.Identifier || nodes[input.start].kind != TypeSyntaxKind.Generic { return false; }
    let target, output = class_annotation_origin(checker, source, input.start, input.end);
    if target < checker.declaration_base || target >= checker.declaration_base + checker.declarations.len ||
       type_parameter_index(source, nodes, generic, output) != 0 { return false; }
    let class .= checker.all_declarations[target];
    if !class.class_declaration || class.generic_count != 1 || class.initializer >= 0 { return false; }
    let annotation = literal_reference_annotation(checker, source, owner, root);
    if annotation.start >= annotation.end { return false; }
    var narrowed = -1;
    if root < checker.saved_facts.len && checker.saved_facts[root].slot >= 0 {
        var current = checker.saved_facts[root].fact.value;
        while current >= 0 {
            let flow .= checker.flow_values[current];
            if flow.kind != FlowValueKind.Narrow { break; }
            if flow.instance_constructor >= 0 {
                if narrowed >= 0 { return false; }
                narrowed = class_value_origin(checker, source, expressions, owner, flow.instance_constructor);
                if narrowed < 0 || narrowed == target { return false; }
            }
            current = flow.left;
        }
    }
    var selected = -1;
    var arguments = Span { start: 0, end: 0 };
    var at = annotation.start;
    while at < annotation.end {
        let part .= nodes[at];
        if part.kind != TypeSyntaxKind.Generic || part.intersection || part.end != at + 2 { return false; }
        let origin, args = class_annotation_origin(checker, source, at, part.end);
        if origin < checker.declaration_base || origin >= checker.declaration_base + checker.declarations.len { return false; }
        if origin == target {
            if narrowed < 0 { return false; }
        } else {
            if selected >= 0 || (narrowed >= 0 && narrowed != origin) { return false; }
            selected = origin;
            arguments = args;
        }
        at = part.end;
    }
    if selected < 0 { return false; }
    let supplied .= checker.all_declarations[selected];
    if !supplied.class_declaration || supplied.initializer >= 0 || supplied.generic_count != 1 { return false; }
    collect_class_members(checker, selected);
    if !checker.class_members_complete || checker.class_members_range.start != checker.class_members_range.end { return false; }
    var from = Diagnostics {};
    if !assignment_class_label(checker, source, selected, arguments, from) { return false; }
    var to = Diagnostics {};
    append_token(source, class.name, to.text);
    to.text.append("<unknown>");
    return missing_interface_fields(checker, source, path, offset, target, -1, true,
                                    from.text, to.text, Span { start: 0, end: 0 });
}

fn check_instance_argument(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                           origin: i64, expected: u8, value: i64, offset: i64, argument: bool) -> bool {
    let local = origin - checker.declaration_base;
    if local < 0 || local >= checker.declarations.len || value < 0 { return false; }
    let class .= checker.declarations[local];
    if !class.class_declaration || class.generic_count != 1 || class.initializer >= 0 ||
       (expected != TYPE_NUMBER && expected != TYPE_STRING && expected != TYPE_BOOLEAN && expected != TYPE_BIGINT) { return false; }
    let expressions = checker.expressions;
    let index = ungroup(expressions, value);
    let node .= expressions[index];
    if node.kind != ExpressionKind.Leaf && node.kind != ExpressionKind.Call { return false; }
    let start, end, initializer = expression_annotation(checker, source, checker.declarations, expressions, owner, index);
    var actual = TYPE_UNKNOWN;
    var instance = -1;
    if node.kind == ExpressionKind.Call && !node.construct {
        instance = origin;
        // Resolve a method returning an instance of its own class. A reference
        // to the class parameter uses the receiver's type argument.
        if node.optional || node.type_arguments != 0 || node.alternate != 0 { return false; }
        let access = expressions[ungroup(expressions, node.left)];
        if access.kind != ExpressionKind.Property || access.optional { return false; }
        let receiver = ungroup(expressions, access.left);
        if expressions[receiver].kind != ExpressionKind.Leaf { return false; }
        let receiver_start, receiver_end, _ = expression_annotation(checker, source, checker.declarations, expressions, owner, receiver);
        if receiver_start < 0 || receiver_start + 2 != receiver_end { return false; }
        let receiver_origin, inputs = class_annotation_origin(checker, source, receiver_start, receiver_end);
        if receiver_origin != origin { return false; }
        let name = object_member_name(source, access.token);
        var method = -1;
        for i in local + 1..local + 1 + class.class_member_count {
            let member = checker.declarations[i];
            if member.static_member || member.static_block || member.computed_key >= 0 ||
               object_member_name(source, member.name) != name { continue; }
            if method >= 0 || !member.function_declaration || member.accessor != 0 ||
               member.generic_count != 0 || member.parameter_start != member.parameter_end ||
               member.async_function || member.generator { return false; }
            method = i;
        }
        if method < 0 { return false; }
        let member = checker.declarations[method];
        var result = Span { start: 0, end: 0 };
        if member.type_start < member.type_end {
            let result_origin, args = class_annotation_origin(checker, source, member.type_start, member.type_end);
            if result_origin != instance { return false; }
            result = args;
        } else {
            let value = iterator_method_return(checker, member);
            if value < 0 { return false; }
            let returned = expressions[ungroup(expressions, value)];
            if returned.kind == ExpressionKind.Leaf && spells(source, returned.token, "this") {
                result = inputs;
            } else {
                if !returned.construct || returned.type_arguments != 1 ||
                   class_value_origin(checker, source, expressions, method, returned.left) != instance { return false; }
                result = Span { start: returned.type_start, end: returned.type_end };
            }
        }
        let generic = Span { start: class.generic_start, end: class.generic_end };
        if type_parameter_index(source, checker.type_members, generic, result) == 0 { result = inputs; }
        actual = instance_primitive_argument(checker, source, result);
    } else if start < end && !node.construct {
        let other, inputs = class_annotation_origin(checker, source, start, end);
        instance = other;
        actual = instance_primitive_argument(checker, source, inputs);
    } else {
        var initial = if node.construct { index } else { initializer };
        if initial < 0 { initial = prior_variable_initializer(checker, source, expressions, owner, index, node.token.start, false); }
        if initial < 0 { return false; }
        let call .= expressions[ungroup(expressions, initial)];
        if !call.construct { return false; }
        instance = class_value_origin(checker, source, expressions, owner, call.left);
        let slot = instance - checker.declaration_base;
        if slot < 0 || slot >= checker.declarations.len { return false; }
        actual = constructed_primitive_argument(checker, source, slot, call);
    }
    if instance < checker.declaration_base || instance >= checker.declaration_base + checker.declarations.len ||
       (actual != TYPE_NUMBER && actual != TYPE_STRING && actual != TYPE_BOOLEAN && actual != TYPE_BIGINT) { return false; }
    if instance == origin && (actual == expected || !instance_exposes_parameter(checker, source, local)) { return false; }
    let supplied .= checker.all_declarations[instance];
    if !supplied.class_declaration || supplied.generic_count != 1 { return false; }
    let name = source[class.name.start..class.name.end];
    var from = Diagnostics {};
    var to = Diagnostics {};
    append_collection_type(from, source[supplied.name.start..supplied.name.end], false, TYPE_UNKNOWN, actual);
    append_collection_type(to, name, false, TYPE_UNKNOWN, expected);
    if instance != origin {
        let fields = compare_class_fields(checker, source, instance, origin, false, ContractOverrides {}, actual, expected);
        if fields.count > 0 || fields.restriction.supplied >= 0 || fields.optional_source >= 0 ||
           fields.incompatible < 0 { return false; }
        report_assignment_difference(checker, source, path, offset, from.text, to.text, argument);
        append_class_field_difference(checker, source, path, fields, instance, origin, false);
        return true;
    }
    report_assignment_difference(checker, source, path, offset, from.text, to.text, argument);
    checker.diagnostics.text.append("  Type '");
    append_type(checker.diagnostics, actual);
    checker.diagnostics.text.append("' is not assignable to type '");
    append_type(checker.diagnostics, expected);
    checker.diagnostics.text.append("'.\n");
    return true;
}

fn check_inferred_instance_target(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                                  target: i64, call: const Expression&, value: i64, offset: i64) -> bool {
    let previous = checker.type_owner;
    checker.type_owner = target;
    let origin = class_value_origin(checker, source, checker.expressions, target, call.left);
    checker.type_owner = previous;
    let local = origin - checker.declaration_base;
    if local < 0 || local >= checker.declarations.len { return false; }
    let class .= checker.declarations[local];
    if class.generic_count == 1 && check_instance_argument(checker, source, path, owner, origin,
       constructed_primitive_argument(checker, source, local, call), value, offset, false) { return true; }
    if call.spread_arguments || call.type_arguments > 0 || call.alternate == 0 { return false; }
    if class.class_member_count != 1 || class.initializer >= 0 || class.generic_count != call.alternate ||
       class.generic_end - class.generic_start != class.generic_count { return false; }
    let ctor, known = class_constructor_signature(checker, source, local);
    if !known || ctor.rest || ctor.minimum != call.alternate || ctor.parameters.end - ctor.parameters.start != call.alternate { return false; }
    let from = assignment_origin(checker, source, owner, value);
    if from < 0 || from == target { return false; }
    let record = assignment_record(checker, source, from);
    if record.site < 0 { return false; }
    var fields = record.fields;
    if record.interface_index >= 0 { fields = declaration_type_shape(checker.type_members, checker.declarations[record.interface_index]); }
    var at = fields.start;
    while at < fields.end {
        if checker.type_members[at].kind != TypeSyntaxKind.ObjectProperty { return false; }
        at = checker.type_members[at].end;
    }
    var supplied = Diagnostics {};
    if !append_assignment_record(checker, source, record, supplied) { return false; }
    var expected = Diagnostics {};
    append_token(source, class.name, expected.text);
    expected.text.push('<');
    var missing: Span[5] = default<Span[5]>();
    var count = 0;
    var mismatch = -1;
    var visibility: u8 = 0;
    var actual = AssignmentField {};
    var wanted = AssignmentField {};
    var nullable = false;
    var argument = call.right;
    for position in call.alternate {
        let param .= checker.parameters[ctor.parameters.start + position];
        if param.property_start < 0 || param.binding >= 0 || param.type_start + 1 != param.type_end ||
           type_parameter_index(source, checker.type_members, Span { start: class.generic_start, end: class.generic_end },
                                Span { start: param.type_start, end: param.type_end }) != position { return false; }
        let field = literal_assignment_field(checker, source, checker.expressions[argument].left);
        argument = checker.expressions[argument].right;
        if field.types == TYPE_UNKNOWN || (field.types & TYPE_NULLISH) != 0 { return false; }
        if position > 0 { expected.text.append(", "); }
        append_assignment_field(expected, field);
        let name = source[param.name.start..param.name.end];
        let start, end = own_property_annotation(checker, source, name, fields.start, fields.end);
        if start >= end {
            if count < missing.len { missing[count] = Span { start: param.name.start, end: param.name.end }; }
            count += 1;
            continue;
        }
        if mismatch >= 0 { continue; }
        let access, _ = member_modifiers(source, param.property_start, param.name.start);
        let item = assignment_field(checker, source, record, start - 1);
        let optional = checker.type_members[start - 1].optional;
        if access == 0 {
            if item.types == TYPE_UNKNOWN || (optional && (!checker.strict_null_checks || checker.exact_optional_property_types)) { return false; }
            if !optional && field.array == item.array && assignable(item.types, field.types, checker.strict_null_checks) { continue; }
        }
        mismatch = ctor.parameters.start + position;
        visibility = access;
        actual = item;
        wanted = field;
        nullable = optional;
    }
    expected.text.push('>');
    if count == 0 && mismatch < 0 { return false; }
    seek_diagnostic(checker, source, offset);
    let message = checker.diagnostics;
    if count > 0 {
        let shown = if count > 5 { 4 } else { count };
        report_missing_required_properties(message, path, checker.position, supplied.text, expected.text, source, missing[..shown], count - shown);
    } else {
        report_named_type_mismatch(message, path, checker.position, supplied.text, expected.text);
        let name = checker.parameters[mismatch].name;
        if visibility == 0 {
            append_record_field_difference(message, source[name.start..name.end], actual, wanted, nullable);
        } else {
            message.text.append("  Property '");
            append_token(source, name, message.text);
            if visibility == 1 {
                message.text.append("' is private in type '");
                message.text.append(expected.text);
                message.text.append("' but not in type '");
                message.text.append(supplied.text);
            } else {
                message.text.append("' is protected but type '");
                message.text.append(supplied.text);
                message.text.append("' is not a class derived from '");
                append_visibility_class(checker, origin, message.text);
            }
            message.text.append("'.\n");
        }
    }
    checker.failed = true;
    return true;
}

fn single_record_method(checker: Checker&, source: const u8[:], record: AssignmentRecord, key: const u8[:]) -> i64 {
    if record.site < 0 || record.parameters.start < record.parameters.end { return -1; }
    let start, end = own_property_annotation(checker, source, key, record.fields.start, record.fields.end);
    if start >= end || checker.type_members[start].kind != TypeSyntaxKind.Function { return -1; }
    // A compatible overload need not be the first declaration of the method.
    let next, last = own_property_annotation(checker, source, key, end, record.fields.end);
    return if next < last { -1 } else { start - 1 };
}

// String.match can fail even if the target method requires a successful
// match. A nullable return annotation accepts both outcomes.
fn requires_successful_match(checker: Checker&, source: const u8[:], target: AssignmentRecord) -> bool {
    if !checker.strict_null_checks || target.interface_index < 0 || target.parameters.start < target.parameters.end {
        return false;
    }
    let first, last = own_property_annotation(checker, source, "match", target.fields.start, target.fields.end);
    if first >= last { return false; }
    let method = callable_annotation(checker, source, first, last);
    let inputs = method.parameters;
    if method.generic_count > 0 || inputs.start + 2 != inputs.end ||
       !signature_atom(checker, method.returns) { return false; }
    let value = checker.type_members[inputs.start + 1].token;
    let result = checker.type_members[method.returns.start].token;
    return (spells(source, value, "string") || spells(source, value, "RegExp")) &&
           spells(source, result, "RegExpMatchArray") && unshadowed_standard_type(checker, source, result);
}

fn check_record_method(checker: Checker&, source: const u8[:], path: const u8[:], supplied: AssignmentRecord,
                       wanted: AssignmentRecord, key: const u8[:], offset: i64, argument: bool) -> bool {
    let from = single_record_method(checker, source, supplied, key);
    if from < 0 || checker.type_members[from].optional { return false; }
    let to = single_record_method(checker, source, wanted, key);
    if to < 0 { return false; }
    var detail = Diagnostics {};
    if !inherited_signature_difference(checker, source, checker.type_members[from], checker.type_members[to], detail) {
        return false;
    }
    var left = Diagnostics {};
    var right = Diagnostics {};
    if !append_assignment_record(checker, source, supplied, left) ||
       !append_assignment_record(checker, source, wanted, right) { return false; }
    report_assignment_difference(checker, source, path, offset, left.text, right.text, argument);
    checker.diagnostics.text.append("  ");
    checker.diagnostics.text.append(detail.text);
    return true;
}

// Enum values become property names in Record<E, V>. Sort the names
// before formatting and merge duplicate values, including 0 and "0".
fn check_empty_enum_record(checker: Checker&, source: const u8[:], path: const u8[:], target: Span, offset: i64,
                           overload: bool = false, report: bool = true) -> bool {
    let record = record_annotation_span(checker, source, target.start, target.end);
    if record.start >= record.end { return false; }
    let key = record.start + 1;
    let reference = enum_annotation_reference(checker, source, Span { start: key, end: checker.type_members[key].argument_end });
    if reference.origin < 0 || reference.choices.start < reference.choices.end { return false; }
    let definition = get(checker.enum_definitions, reference.origin);
    if definition == null { return false; }
    let members = if reference.member >= 0 { Span { start: reference.member, end: reference.member + 1 } }
                  else { definition.members };
    var text: u8[>..] = [];
    var keys: Span[>..<] = [];
    for item in checker.enum_values[members.start..members.end] {
        let value = item.value;
        if !value.known { return false; }
        let start = text.len;
        if value.types == TYPE_NUMBER { emit_enum_number(value.number, text); }
        else if value.types == TYPE_STRING { text.append(checker.enum_text[value.text.start..value.text.end]); }
        else { return false; }
        if !object_prototype_property(text[start..]) { keys.push(Span { start: start, end: text.len }); }
    }
    if keys.len == 0 { return false; }
    sort(keys) { a, b => compare(text[a.start..a.end], text[b.start..b.end]) < 0 }
    var missing: Span[5] = default<Span[5]>();
    var count = 0;
    var display = Diagnostics {};
    for i in keys.len {
        let name = text[keys[i].start..keys[i].end];
        if i > 0 && name == text[keys[i - 1].start..keys[i - 1].end] { continue; }
        if count < missing.len {
            let start = display.text.len;
            let token = scan(name, 0);
            if token.kind == TokenKind.Identifier && token.end == name.len { display.text.append(name); }
            else if decimal_index_name(name) {
                if name[0] == '-' { display.text.push('['); }
                display.text.append(name);
                if name[0] == '-' { display.text.push(']'); }
            } else { json::format_string(display.text, name); }
            missing[count] = Span { start: start, end: display.text.len };
        }
        count += 1;
    }
    let start = display.text.len;
    let resolved = contextual_type_span(checker, source, target.start, target.end);
    var outer = if resolved.start == record.start { target } else { resolved };
    var wrappers = 0;
    while outer.start < outer.end && readonly_wrapper(checker, source, checker.type_members[outer.start], outer.end) {
        display.text.append("Readonly<");
        wrappers += 1;
        outer.start += 1;
    }
    if !append_signature_atom(checker, source, outer, display) {
        if outer.start != record.start || outer.end != record.end { return false; }
        display.text.append("Record<");
        let value = checker.type_members[key].argument_end;
        if reference.member >= 0 { append_enum_choice(checker, definition, reference.member, display.text); }
        else { append_enum_display(checker, definition, true, display.text, reference.origin); }
        display.text.append(", ");
        if !append_jsx_prop_annotation(checker, source, checker.declarations,
                                       Span { start: value, end: record.end }, false, display) { return false; }
        display.text.push('>');
    }
    for _ in wrappers { display.text.push('>'); }
    if !report { return true; }
    let shown = if count > missing.len { 4 } else { count };
    if overload { begin_last_overload_error(checker, source, path, offset); }
    else { seek_diagnostic(checker, source, offset); }
    report_missing_required_properties(checker.diagnostics, path, checker.position, "{}", display.text[start..],
                                       display.text[..start], missing[..shown], count - shown, false, overload);
    checker.failed = true;
    return true;
}

// Only use a declared interface on a straight-line assignment. A prior
// assertion call or an early exit can narrow even a top-level variable.
fn direct_record_assignment(checker: Checker&, source: const u8[:], owner: i64, origin: i64, start: i64) -> bool {
    if origin < 0 || origin >= owner { return false; }
    for &prior in checker.declarations[origin + 1..owner] {
        if prior.executable_statement && (prior.body < 0 || checker.statements[prior.body].kind != StatementKind.Assignment) {
            return false;
        }
    }
    let declaration .= checker.declarations[owner];
    var root = declaration.initializer;
    if declaration.executable_statement && declaration.body >= 0 {
        let statement .= checker.statements[declaration.body];
        if statement.kind != StatementKind.Assignment && statement.kind != StatementKind.Expression { return false; }
        root = statement.expression;
        if root >= 0 && checker.expressions[root].kind == ExpressionKind.Binary {
            if !spells(source, checker.expressions[root].token, "=") { return false; }
            root = checker.expressions[root].right;
        }
    }
    return root >= 0 && checker.expressions[ungroup(checker.expressions, root)].token.start == start;
}

fn interface_assignment_fields(checker: Checker&, source: const u8[:], supplied: AssignmentRecord,
                               target: AssignmentRecord) -> AssignmentRecord {
    var wanted = target;
    let parent = wanted.fields.start;
    if supplied.interface_index >= 0 && wanted.interface_index >= 0 &&
       supplied.parameters.start == supplied.parameters.end && wanted.parameters.start == wanted.parameters.end &&
       parent < wanted.fields.end && checker.type_members[parent].kind == TypeSyntaxKind.Name &&
       checker.type_members[parent].end == parent + 1 &&
       local_record_declaration(checker, source, Span { start: parent, end: parent + 1 }, wanted.interface_index) ==
           supplied.interface_index {
        wanted.fields.start += 1;
    }
    return wanted;
}

// The object keyword guarantees no named fields. An unconstrained type
// parameter can also be nullish, even when every target field is optional.
fn check_open_record_source(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                            input: i64, wanted: AssignmentRecord, offset: i64) -> bool {
    let span = literal_reference_annotation(checker, source, owner, input);
    if !signature_atom(checker, span) || !unrefined_object_receiver(checker, source, checker.declarations,
                                                                  checker.expressions, owner, input) { return false; }
    let nodes = checker.type_members;
    let name = nodes[span.start].token;
    if spells(source, name, "object") {
        let apparent = AssignmentRecord { empty_literal: true, object_keyword: true };
        return check_missing_record_fields(checker, source, path, apparent, wanted, offset);
    }
    if !checker.strict_null_checks || wanted.fields.start >= wanted.fields.end ||
       wanted.parameters.start < wanted.parameters.end { return false; }
    let parameter = assignment_type_parameter(checker, source, span.start, span.end);
    if parameter < 0 || nodes[parameter].base_end != parameter + 1 { return false; }
    var at = wanted.fields.start;
    while at < wanted.fields.end {
        let field .= nodes[at];
        if field.kind != TypeSyntaxKind.ObjectProperty || !field.optional { return false; }
        at = field.end;
    }
    var expected = Diagnostics {};
    if !append_assignment_record(checker, source, wanted, expected) { return false; }
    report_assignment_difference(checker, source, path, offset, object_member_name(source, name), expected.text, false);
    return true;
}

// Missing-property errors and the assignment headline distinguish homonymous
// interfaces. Nested property details use the original short names.
fn distinguish_record_names(checker: Checker&, source: const u8[:], path: const u8[:], supplied: AssignmentRecord,
                            wanted: AssignmentRecord, from: Diagnostics&, to: Diagnostics&) {
    if supplied.interface_index < 0 || wanted.interface_index < 0 || supplied.interface_index == wanted.interface_index ||
       from.text[..] != to.text[..] { return; }
    qualify_record_name(checker, source, path, supplied.interface_index, from);
    qualify_record_name(checker, source, path, wanted.interface_index, to);
}

fn qualify_record_name(checker: Checker&, source: const u8[:], path: const u8[:], index: i64, display: Diagnostics&) {
    let declaration .= checker.declarations[index];
    if declaration.namespace_owner < 0 { return; }
    display.text.clear();
    append_namespace_path(checker, source, path, declaration.namespace_owner, display.text);
    display.text.push('.');
    append_token(source, declaration.name, display.text);
}

fn merged_assignment_record(checker: Checker&, source: const u8[:], record: AssignmentRecord) -> bool {
    if record.interface_index < 0 { return false; }
    let original .= checker.declarations[record.interface_index];
    let name = object_member_name(source, original.name);
    for &declaration, index in checker.declarations {
        if index != record.interface_index && (declaration.interface_type || declaration.class_declaration) &&
           spells(source, declaration.name, name) &&
           same_namespace_scope(source, checker.declarations, original.namespace_owner, declaration.namespace_owner) {
            return true;
        }
    }
    return false;
}

// A typeof annotation can preserve a single optional property even when the
// initializer gives it a value. Use the queried declaration for the target.
fn queried_assignment_record(checker: Checker&, source: const u8[:], target: i64) -> AssignmentRecord {
    let binding .= checker.declarations[target];
    if binding.type_start + 1 != binding.type_end { return AssignmentRecord {}; }
    let query .= checker.type_members[binding.type_start];
    if query.kind != TypeSyntaxKind.Query || query.keyof || query.arguments != 0 { return AssignmentRecord {}; }
    let name = object_member_name(source, query.token);
    var index = lexical_namespace_member(checker, source, name, false);
    if index < 0 {
        let symbol = get(checker.symbols, name);
        if symbol == null { return AssignmentRecord {}; }
        index = symbol;
    }
    let value .= checker.declarations[index];
    if value.type_start >= value.type_end || checker.type_members[value.type_start].kind != TypeSyntaxKind.Object {
        return AssignmentRecord {};
    }
    return assignment_record(checker, source, index);
}

fn single_record_field(checker: Checker&, record: AssignmentRecord) -> bool {
    if record.fields.start >= record.fields.end || record.parameters.start < record.parameters.end { return false; }
    let field .= checker.type_members[record.fields.start];
    return field.kind == TypeSyntaxKind.ObjectProperty && field.end == record.fields.end &&
           field.token.kind == TokenKind.Identifier && field.object_accessor == 0;
}

fn check_record_presence(checker: Checker&, source: const u8[:], path: const u8[:], target: i64,
                         supplied: AssignmentRecord, wanted: AssignmentRecord, offset: i64) -> bool {
    if !single_record_field(checker, supplied) || supplied.interface_index < 0 { return false; }
    let nodes = checker.type_members;
    let input .= nodes[supplied.fields.start];
    var token = input.token;
    var optional = false;
    var expected = -1;
    var instance = -1;
    if wanted.literal >= 0 {
        let entry .= checker.expressions[wanted.literal];
        if entry.right >= 0 || entry.left < 0 || entry.alternate >= 0 || entry.token.kind != TokenKind.Identifier { return false; }
        let value .= checker.expressions[ungroup(checker.expressions, entry.left)];
        if !value.construct || value.left < 0 || checker.expressions[value.left].kind != ExpressionKind.Leaf { return false; }
        instance = class_value_origin(checker, source, checker.expressions, target, value.left);
        if instance < 0 || checker.all_declarations[instance].generic_count > 0 { return false; }
    }
    var to = Diagnostics {};
    if wanted.literal >= 0 {
        let entry .= checker.expressions[wanted.literal];
        let name = class_display_name(checker, instance);
        if name.len == 0 || !append_assignment_record(checker, source, wanted, to, wanted.fields, entry.left, name) {
            return false;
        }
        token = entry.token;
    } else {
        if !single_record_field(checker, wanted) || merged_assignment_record(checker, source, wanted) { return false; }
        let field .= nodes[wanted.fields.start];
        optional = field.optional;
        token = field.token;
        expected = wanted.fields.start + 1;
        if !append_assignment_record(checker, source, wanted, to) { return false; }
    }
    let key = object_member_name(source, token);
    let same = spells(source, input.token, key);
    if same && (!input.optional || optional) { return false; }
    if !same && !optional && instance < 0 { return false; }
    if merged_assignment_record(checker, source, supplied) { return false; }
    var from = Diagnostics {};
    if !append_assignment_record(checker, source, supplied, from) { return false; }
    if !same {
        if optional { report_no_shared_properties(checker, source, path, offset, from.text, to.text); }
        else {
            seek_diagnostic(checker, source, offset);
            let missing = [Span { start: token.start, end: token.end }];
            report_missing_required_properties(checker.diagnostics, path, checker.position, from.text, to.text,
                                               source, missing[..], 0, false, false);
            checker.failed = true;
        }
        return true;
    }
    let actual = supplied.fields.start + 1;
    if actual >= input.end { return false; }
    var a = Diagnostics {};
    var b = Diagnostics {};
    let callable = nodes[actual].kind == TypeSyntaxKind.Function;
    if callable {
        if expected < 0 || expected >= wanted.fields.end || nodes[expected].kind != TypeSyntaxKind.Function { return false; }
        let left = callable_annotation(checker, source, actual, input.end);
        let right = callable_annotation(checker, source, expected, wanted.fields.end);
        if !signature_atom(checker, left.returns) || !signature_atom(checker, right.returns) { return false; }
        let x, _ = append_simple_signature(checker, source, left, a);
        let y, _ = append_simple_signature(checker, source, right, b);
        if x < 0 || y < 0 || a.text[..] != b.text[..] { return false; }
    } else {
        if !append_signature_atom(checker, source, Span { start: actual, end: input.end }, a) { return false; }
        if instance >= 0 { b.text.append(class_display_name(checker, instance)); }
        else if !append_signature_atom(checker, source, Span { start: expected, end: wanted.fields.end }, b) { return false; }
        if a.text[..] == "never" { return false; }
        if instance < 0 && contains(checker.aliases, b.text[..]) {
            let resolved = contextual_type_span(checker, source, expected, wanted.fields.end);
            if resolved.start != expected { return false; }
        }
        if a.text[..] != b.text[..] {
            let origin, _ = class_annotation_origin(checker, source, actual, input.end);
            if instance < 0 {
                let base, _ = class_annotation_origin(checker, source, expected, wanted.fields.end);
                instance = base;
            }
            if origin < 0 || instance < 0 || !derives_from_class(checker, origin, instance) { return false; }
        }
    }
    let short_from = from.text.len;
    let short_to = to.text.len;
    distinguish_record_names(checker, source, path, supplied, wanted, from, to);
    report_assignment_difference(checker, source, path, offset, from.text, to.text, false);
    let message = checker.diagnostics;
    if checker.strict_null_checks && !checker.exact_optional_property_types &&
       b.text[..] != "any" && b.text[..] != "unknown" && b.text[..] != "undefined" && b.text[..] != "void" {
        message.text.append("  Types of property '");
        message.text.append(key);
        message.text.append("' are incompatible.\n    Type '");
        if callable { message.text.push('('); }
        message.text.append(a.text);
        if callable { message.text.push(')'); }
        message.text.append(" | undefined' is not assignable to type '");
        message.text.append(b.text);
        message.text.append("'.\n      Type 'undefined' is not assignable to type '");
        message.text.append(b.text);
    } else {
        message.text.append("  Property '");
        message.text.append(key);
        message.text.append("' is optional in type '");
        message.text.append(from.text[from.text.len - short_from..]);
        message.text.append("' but required in type '");
        message.text.append(to.text[to.text.len - short_to..]);
    }
    message.text.append("'.\n");
    return true;
}

// A named field can lead back to its containing interface. Keep that edge
// out of the comparison and look for a concrete difference in a sibling.
fn nested_assignment_fields(checker: Checker&, source: const u8[:], parent: i64, annotation: Span) -> Span {
    let empty = Span { start: 0, end: 0 };
    if plain_object_fields(checker, source, annotation) {
        return Span { start: annotation.start + 1, end: annotation.end };
    }
    if !signature_atom(checker, annotation) { return empty; }
    let inner = annotated_record(checker, source, parent, annotation.start, annotation.end);
    if inner.interface_index < 0 || inner.parameters.start < inner.parameters.end ||
       merged_assignment_record(checker, source, inner) { return empty; }
    let members = checker.type_members;
    var at = inner.fields.start;
    while at < inner.fields.end {
        let field .= members[at];
        if field.kind != TypeSyntaxKind.ObjectProperty || field.token.kind != TokenKind.Identifier ||
           field.end != at + 2 || members[at + 1].kind != TypeSyntaxKind.Name { return empty; }
        let part = Span { start: at + 1, end: field.end };
        if primitive_type(source, members[at + 1].token) == TYPE_UNKNOWN &&
           local_record_declaration(checker, source, part, inner.interface_index) != parent { return empty; }
        at = field.end;
    }
    return inner.fields;
}

// Follow one unambiguous property path on an inferred object. Keep the
// displayed type and the path together, including calls and constructions.
fn literal_assignment_path(checker: Checker&, source: const u8[:], owner: i64, first: i64,
                           display: Diagnostics&, path: Diagnostics&) -> u8, bool {
    let expressions = checker.expressions;
    var field = first;
    var depth = 0;
    var returned = false;
    var types = TYPE_UNKNOWN;
    while field >= 0 {
        let property .= expressions[field];
        if property.right >= 0 || property.alternate >= 0 || property.left < 0 ||
           property.token.kind != TokenKind.Identifier { return TYPE_UNKNOWN, false; }
        display.text.append("{ ");
        append_token(source, property.token, display.text);
        if depth > 0 { path.text.push('.'); }
        append_token(source, property.token, path.text);
        depth += 1;
        var index = ungroup(expressions, property.left);
        let value .= expressions[index];
        if value.kind == ExpressionKind.ObjectMethod || value.kind == ExpressionKind.Arrow {
            if depth == 1 { returned = true; }
            if value.kind == ExpressionKind.ObjectMethod {
                let method .= checker.local_classes[value.alternate];
                if method.method_body < 0 || method.async_function || method.generator || method.accessor != 0 ||
                   method.parameter_start != method.parameter_end || method.generic_count != 0 ||
                   method.type_start != method.type_end { return TYPE_UNKNOWN, false; }
                index = sole_return_expression(checker, expressions[method.method_body]);
                display.text.append("(): ");
            } else {
                if value.right >= 0 || value.async_function || value.generator || value.generic_start != value.generic_end ||
                   value.type_start != value.type_end { return TYPE_UNKNOWN, false; }
                index = sole_return_expression(checker, value);
                display.text.append(": () => ");
            }
            if index < 0 { return TYPE_UNKNOWN, false; }
            index = ungroup(expressions, index);
            path.text.append("()");
        } else { display.text.append(": "); }
        let child .= expressions[index];
        if child.kind == ExpressionKind.Object {
            field = child.left;
            continue;
        }
        if child.kind != ExpressionKind.Leaf { return TYPE_UNKNOWN, false; }
        types = literal_type(source, child.token);
        if types != TYPE_UNKNOWN {
            if depth == 1 && !returned { return TYPE_UNKNOWN, false; }
            append_type(display, types);
        } else {
            let binding = module_value_reference(checker, source, expressions, owner, index);
            if binding < 0 { return TYPE_UNKNOWN, false; }
            let class .= checker.declarations[binding];
            if !class.class_declaration || class.class_member_count != 1 || class.initializer >= 0 ||
               class.generic_count != 0 { return TYPE_UNKNOWN, false; }
            let member .= checker.declarations[binding + 1];
            if member.static_member || member.function_declaration || member.computed_key >= 0 ||
               member.type_start != member.type_end || member.initializer < 0 ||
               member.name.kind != TokenKind.Identifier { return TYPE_UNKNOWN, false; }
            let access, readonly = member_modifiers(source, member.statement_start, member.name.start);
            if access != 0 || readonly { return TYPE_UNKNOWN, false; }
            let initial .= expressions[ungroup(expressions, member.initializer)];
            if initial.kind != ExpressionKind.Leaf { return TYPE_UNKNOWN, false; }
            types = literal_type(source, initial.token);
            display.text.append("typeof ");
            append_token(source, class.name, display.text);
            var constructed = Diagnostics {};
            constructed.text.append("(new ");
            constructed.text.append(path.text);
            constructed.text.append("()).");
            append_token(source, member.name, constructed.text);
            path.text.clear();
            path.text.append(constructed.text);
            if depth == 1 { returned = true; }
        }
        break;
    }
    if types != TYPE_STRING && types != TYPE_NUMBER && types != TYPE_BOOLEAN && types != TYPE_BIGINT {
        return TYPE_UNKNOWN, false;
    }
    for level in depth { display.text.append("; }"); }
    return types, returned;
}

fn check_literal_assignment_path(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                                 supplied: i64, wanted: i64, offset: i64) -> bool {
    var actual = Diagnostics {};
    var expected = Diagnostics {};
    var from = Diagnostics {};
    var to = Diagnostics {};
    let a, returned = literal_assignment_path(checker, source, owner, supplied, actual, from);
    if a == TYPE_UNKNOWN { return false; }
    let b, target_return = literal_assignment_path(checker, source, owner, wanted, expected, to);
    if b == TYPE_UNKNOWN || a == b || from.text != to.text || returned != target_return { return false; }
    report_assignment_difference(checker, source, path, offset, actual.text, expected.text, false);
    let message = checker.diagnostics;
    message.text.append(if returned { "  The types returned by '" } else { "  The types of '" });
    message.text.append(from.text);
    message.text.append("' are incompatible between these types.\n    Type '");
    append_type(message, a);
    message.text.append("' is not assignable to type '");
    append_type(message, b);
    message.text.append("'.\n");
    return true;
}

fn nested_assignment_difference(checker: Checker&, source: const u8[:], path: const u8[:], offset: i64,
                                supplied: AssignmentRecord, wanted: AssignmentRecord, key: const u8[:], field: i64) -> bool {
    if supplied.interface_index < 0 || wanted.interface_index < 0 || supplied.interface_index == wanted.interface_index ||
       supplied.parameters.start < supplied.parameters.end || wanted.parameters.start < wanted.parameters.end { return false; }
    let nodes = checker.type_members;
    let required = Span { start: field + 1, end: nodes[field].end };
    if required.start >= required.end { return false; }
    let first, last = own_property_annotation(checker, source, key, supplied.fields.start, supplied.fields.end);
    if first >= last || nodes[first - 1].optional { return false; }
    let actual = Span { start: first, end: last };
    let from = nested_assignment_fields(checker, source, supplied.interface_index, actual);
    if from.start >= from.end { return false; }
    let to = nested_assignment_fields(checker, source, wanted.interface_index, required);
    if to.start >= to.end { return false; }
    var missing: Span[5] = default<Span[5]>();
    let count, conflict, input = compare_plain_fields(checker, source, from, to, missing);
    if count > 0 || conflict < 0 { return false; }
    var left = Diagnostics {};
    var right = Diagnostics {};
    if !append_assignment_record(checker, source, supplied, right) ||
       !append_assignment_record(checker, source, wanted, left) { return false; }
    report_assignment_difference(checker, source, path, offset, right.text, left.text, false);
    append_nested_field_difference(checker, source, key, input, conflict, checker.diagnostics);
    return true;
}

// A field of type T or a method returning T exposes the container's value.
// So does a callback receiving T as a method argument (two parameter positions).
// A method accepting T directly does not establish this relation.
fn exposes_record_argument(checker: Checker&, source: const u8[:], index: i64) -> bool {
    let shape .= checker.declarations[index];
    if !shape.interface_type || shape.generic_count != 1 || shape.type_start >= shape.type_end { return false; }
    let nodes = checker.type_members;
    let property .= nodes[shape.type_start];
    if property.kind != TypeSyntaxKind.ObjectProperty || property.end != shape.type_end || property.optional { return false; }
    let parameter = nodes[shape.generic_start].token;
    let name = source[parameter.start..parameter.end];
    let field = Span { start: shape.type_start + 1, end: property.end };
    if signature_atom(checker, field) { return spells(source, nodes[field.start].token, name); }
    if type_parameter_uses(checker, source, field, parameter) != 1 { return false; }
    let method = callable_annotation(checker, source, field.start, field.end);
    for &node in nodes[method.generics.start..method.generics.end] {
        if node.kind == TypeSyntaxKind.TypeParameter && spells(source, node.token, name) { return false; }
    }
    if signature_atom(checker, method.returns) && spells(source, nodes[method.returns.start].token, name) { return true; }
    let formal = method.parameters;
    if formal.start >= formal.end || nodes[formal.start].end != formal.end || nodes[formal.start].rest { return false; }
    let callback = callable_annotation(checker, source, formal.start + 1, formal.end);
    let input = callback.parameters;
    return callback.generic_count == 0 && input.start + 2 == input.end && !nodes[input.start].rest &&
           signature_atom(checker, Span { start: input.start + 1, end: input.end }) &&
           spells(source, nodes[input.start + 1].token, name);
}

// Two instantiations of the same fixed-key Pick alias compare the source
// arguments covariantly. Pick<T, keyof T> instead maps the whole object.
fn fixed_pick_alias(checker: Checker&, source: const u8[:], alias: const Declaration&) -> bool {
    let nodes = checker.type_members;
    let at = alias.type_start;
    if !alias.alias || alias.interface_type || alias.generic_count != 1 || at + 2 >= alias.type_end { return false; }
    let utility .= nodes[at];
    if utility.kind != TypeSyntaxKind.Generic || utility.arguments != 2 || utility.keyof ||
       utility.base_end != alias.type_end || utility.end != alias.type_end || !spells(source, utility.token, "Pick") ||
       !unshadowed_standard_type(checker, source, utility.token) { return false; }
    let base .= nodes[at + 1];
    if base.kind != TypeSyntaxKind.Name || base.keyof || base.argument_end != at + 2 ||
       !spells(source, base.token, object_member_name(source, nodes[alias.generic_start].token)) { return false; }
    for key in at + 2..alias.type_end {
        let part .= nodes[key];
        if part.kind != TypeSyntaxKind.Name || part.keyof || part.intersection || part.end != key + 1 ||
           !literal_pick_key(source, part.token) { return false; }
    }
    return true;
}

fn check_pick_arguments(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                        first: i64, target: i64, offset: i64, argument: bool) -> bool {
    let from = Span { start: first + 1, end: first + 2 };
    let to = Span { start: target + 1, end: target + 2 };
    let given = simple_interface_record(checker, source, owner, from);
    let wanted = simple_interface_record(checker, source, owner, to);
    let container = RecordContainer { generic: target };
    if given.site >= 0 && wanted.site >= 0 && given.interface_index != wanted.interface_index {
        return check_missing_record_fields(checker, source, path, given,
            interface_assignment_fields(checker, source, given, wanted), offset,
            Span { start: 0, end: 0 }, argument, false, true, false, container);
    }
    let a, _ = class_annotation_origin(checker, source, from.start, from.end);
    let b, _ = class_annotation_origin(checker, source, to.start, to.end);
    if a == b { return false; }
    for origin in [a, b] {
        if origin < checker.declaration_base || origin >= checker.declaration_base + checker.declarations.len { return false; }
        let shape .= checker.all_declarations[origin];
        if !shape.class_declaration || shape.generic_count != 0 || shape.namespace_owner >= 0 { return false; }
    }
    let comparison = compare_class_fields(checker, source, a, b);
    if comparison.count == 0 { return false; }
    var left = Diagnostics {};
    var right = Diagnostics {};
    append_record_container(checker, source, container, object_member_name(source, checker.type_members[from.start].token), left, false);
    append_record_container(checker, source, container, object_member_name(source, checker.type_members[to.start].token), right, true);
    report_assignment_difference(checker, source, path, offset, left.text, right.text, argument);
    append_class_field_difference(checker, source, path, comparison, a, b, true);
    return true;
}

// A required property of type Output<T> passes its declared covariance
// through the enclosing interface, even if Output itself has a variance error.
fn covariant_container(checker: Checker&, source: const u8[:], index: i64) -> bool {
    let wrapper .= checker.declarations[index];
    if !wrapper.interface_type || wrapper.generic_count != 1 { return false; }
    let nodes = checker.type_members;
    if nodes[wrapper.generic_start].covariant { return true; }
    let span = declaration_type_shape(nodes, wrapper);
    if span.start + 3 != span.end || nodes[span.start].kind != TypeSyntaxKind.ObjectProperty ||
       nodes[span.start].optional || nodes[span.start].end != span.end { return false; }
    let inner .= nodes[span.start+1];
    if inner.kind != TypeSyntaxKind.Generic || inner.arguments != 1 || inner.keyof || inner.base_end != span.end ||
       nodes[span.start+2].kind != TypeSyntaxKind.Name || nodes[span.start+2].keyof ||
       !spells(source, nodes[span.start+2].token, object_member_name(source, nodes[wrapper.generic_start].token)) { return false; }
    let site = local_record_declaration(checker, source, Span { start: span.start + 1, end: span.end }, index);
    if site < 0 { return false; }
    let output .= checker.declarations[site];
    return output.interface_type && output.generic_count == 1 && nodes[output.generic_start].covariant;
}

fn check_container_records(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                          target: Span, value: i64, offset: i64, argument: bool) -> bool {
    if target.start + 2 != target.end { return false; }
    let nodes = checker.type_members;
    let to .= nodes[target.start];
    if to.kind != TypeSyntaxKind.Generic || to.arguments != 1 || to.keyof || to.base_end != target.end { return false; }
    let first, last, _ = expression_annotation(checker, source, checker.declarations, checker.expressions, owner, value);
    if first + 2 != last { return false; }
    let from .= nodes[first];
    let name = source[to.token.start..to.token.end];
    if from.kind != TypeSyntaxKind.Generic || from.arguments != 1 || from.keyof || from.base_end != last ||
       !spells(source, from.token, name) || local_type_alias(checker, name, from.token.start) >= 0 ||
       local_type_alias(checker, name, to.token.start) >= 0 || declared_type_parameter(checker, source, name) { return false; }
    let index = local_record_declaration(checker, source, target, owner);
    if index < 0 {
        if name != "Promise" || !unshadowed_standard_type(checker, source, to.token) { return false; }
    } else if owner >= 0 && fixed_pick_alias(checker, source, checker.declarations[index]) {
        let slot = saved_flow_slot(checker, source, checker.declarations[owner], checker.expressions, value);
        if !uses_declared_operand_type(checker, slot, value) ||
           local_record_declaration(checker, source, Span { start: first, end: last }, owner) != index { return false; }
        return check_pick_arguments(checker, source, path, owner, first, target.start, offset, argument);
    }
    var container = RecordContainer { generic: target.start };
    if index >= 0 && owner >= 0 && !argument && checker.has_class_binding &&
       covariant_container(checker, source, index) &&
       local_record_declaration(checker, source, Span { start: first, end: last }, owner) == index &&
       uses_declared_operand_type(checker, saved_flow_slot(checker, source, checker.declarations[owner],
                                  checker.expressions, value), value) {
        let contract, _ = class_annotation_origin(checker, source, first + 1, last);
        let instance, _ = class_annotation_origin(checker, source, target.start + 1, target.end);
        let limit = checker.declaration_base + checker.declarations.len;
        if contract >= checker.declaration_base && contract < limit && instance >= checker.declaration_base && instance < limit {
            let a .= checker.all_declarations[contract];
            let b .= checker.all_declarations[instance];
            if a.interface_type && b.class_declaration && a.generic_count == 0 && b.generic_count == 0 &&
               !contains(checker.augmentation_heads, contract) &&
               missing_interface_fields(checker, source, path, offset, instance, contract, true,
                   object_member_name(source, a.name), object_member_name(source, b.name), declaration_type_shape(nodes, a),
                   false, FieldArrayContext.None, -1, target.start) { return true; }
        }
    }
    if index >= 0 && !exposes_record_argument(checker, source, index) {
        // For T & { ... }, compare T first, accounting for fields contributed
        // by the object. Its members may refer back to the alias itself.
        let alias .= checker.declarations[index];
        let at = alias.type_start;
        if owner < 0 || !alias.alias || alias.interface_type || alias.generic_count != 1 || at + 2 >= alias.type_end ||
           nodes[at].kind != TypeSyntaxKind.Name || nodes[at].end != at + 1 || nodes[at].keyof ||
           !spells(source, nodes[at].token, object_member_name(source, nodes[alias.generic_start].token)) ||
           !nodes[at + 1].intersection || nodes[at + 1].kind != TypeSyntaxKind.Object ||
           nodes[at + 1].base_end != alias.type_end || nodes[at + 1].end != alias.type_end { return false; }
        let slot = saved_flow_slot(checker, source, checker.declarations[owner], checker.expressions, value);
        if !uses_declared_operand_type(checker, slot, value) { return false; }
        var field = at + 2;
        while field < alias.type_end {
            if nodes[field].kind != TypeSyntaxKind.ObjectProperty || nodes[field].end <= field ||
               nodes[field].token.kind != TokenKind.Identifier { return false; }
            field = nodes[field].end;
        }
        container.intersection = Span { start: at + 2, end: alias.type_end };
    }
    let given = simple_interface_record(checker, source, owner, Span { start: first + 1, end: last });
    var wanted = simple_interface_record(checker, source, owner, Span { start: target.start + 1, end: target.end });
    if given.site < 0 || wanted.site < 0 || given.interface_index == wanted.interface_index { return false; }
    if container.intersection.start < container.intersection.end {
        wanted = interface_assignment_fields(checker, source, given, wanted);
    }
    return check_missing_record_fields(checker, source, path, given, wanted, offset,
                                       Span { start: 0, end: 0 }, argument, false, true, false, container);
}

// Compare a string literal property before the shared part of an intersection.
// A required string property in that part removes the source's optionality.
fn intersection_string_tag(checker: Checker&, source: const u8[:], syntax: Span, tail: Diagnostics&) -> bool, bool {
    let at = syntax.start;
    let nodes = checker.type_members;
    if at + 3 >= syntax.end || nodes[at].kind != TypeSyntaxKind.Object || nodes[at].end != at + 3 ||
       nodes[at].keyof || nodes[at + 1].kind != TypeSyntaxKind.ObjectProperty || nodes[at + 1].end != at + 3 ||
       nodes[at + 1].token.kind != TokenKind.Identifier || nodes[at + 2].token.kind != TokenKind.String ||
       !nodes[at + 3].intersection || nodes[at + 3].end != syntax.end { return false, false; }
    let key = object_member_name(source, nodes[at + 1].token);
    let rest .= nodes[at + 3];
    var optional = nodes[at + 1].optional;
    if rest.kind == TypeSyntaxKind.Object {
        var index = at + 4;
        while index < syntax.end {
            let field .= nodes[index];
            if field.kind != TypeSyntaxKind.ObjectProperty || field.end != index + 2 ||
               nodes[index + 1].kind != TypeSyntaxKind.Name || primitive_type(source, nodes[index + 1].token) == TYPE_UNKNOWN {
                return false, false;
            }
            if object_member_name(source, field.token) == key {
                if field.optional || !spells(source, nodes[index + 1].token, "string") { return false, false; }
                optional = false;
            }
            index = field.end;
        }
    } else if rest.kind != TypeSyntaxKind.Name ||
              (!spells(source, rest.token, "string") && !spells(source, rest.token, "number")) { return false, false; }
    let suffix = Span { start: at + 3, end: syntax.end };
    return append_intersection_property_type(checker, source, checker.declarations, suffix, tail), optional;
}

fn check_intersection_tag(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                          target: Span, value: i64, offset: i64, argument: bool) -> bool {
    if target.start + 3 >= target.end || !checker.type_members[target.start + 3].intersection { return false; }
    let first, last, _ = expression_annotation(checker, source, checker.declarations, checker.expressions, owner, value);
    var right = Diagnostics {};
    let valid, _ = intersection_string_tag(checker, source, target, right);
    if !valid { return false; }
    let input = Span { start: first, end: last };
    var left = Diagnostics {};
    let known, optional = intersection_string_tag(checker, source, input, left);
    if !known || left.text != right.text { return false; }
    let nodes = checker.type_members;
    let field .= nodes[target.start + 1];
    let key = object_member_name(source, field.token);
    if !spells(source, nodes[first + 1].token, key) { return false; }
    let a = nodes[first + 2].token;
    let b = nodes[target.start + 2].token;
    let undefined = optional && checker.strict_null_checks && !checker.exact_optional_property_types;
    if discriminant_literal_equal(source, a, b) && (!undefined || field.optional) { return false; }
    var actual = Diagnostics {};
    var expected = Diagnostics {};
    var supplied = Diagnostics {};
    var wanted = Diagnostics {};
    var part = Diagnostics {};
    if !append_jsx_string_literal(source, a, actual) || !append_jsx_string_literal(source, b, expected) ||
       !append_intersection_property_type(checker, source, checker.declarations, input, supplied) ||
       !append_intersection_property_type(checker, source, checker.declarations, target, wanted) ||
       !append_jsx_object_annotation(checker, source, checker.declarations,
                                     Span { start: target.start + 1, end: target.start + 3 }, part, 24) { return false; }
    let exact = checker.exact_optional_property_types && optional && field.optional;
    report_assignment_difference(checker, source, path, offset, supplied.text, wanted.text, argument, exact);
    let message = checker.diagnostics;
    message.text.append("  Type '");
    message.text.append(supplied.text);
    message.text.append("' is not assignable to type '");
    message.text.append(part.text);
    if exact { append_exact_optional_hint(message); }
    else { message.text.append("'.\n"); }
    message.text.append("    Types of property '");
    message.text.append(key);
    message.text.append("' are incompatible.\n      Type '");
    message.text.append(actual.text);
    if undefined { message.text.append(" | undefined"); }
    message.text.append("' is not assignable to type '");
    message.text.append(expected.text);
    if undefined && field.optional { message.text.append(" | undefined"); }
    message.text.append("'.\n");
    if undefined {
        message.text.append("        Type '");
        if field.optional { message.text.append(actual.text); } else { message.text.append("undefined"); }
        message.text.append("' is not assignable to type '");
        message.text.append(expected.text);
        message.text.append("'.\n");
    }
    return true;
}

// For TagUnion & Extra, a missing field of Extra fails in every branch.
// The first source tag selects the matching target branch for the detail.
fn tagged_intersection_part(checker: Checker&, source: const u8[:], syntax: Span) -> Span, Span {
    let empty = Span { start: 0, end: 0 };
    let nodes = checker.type_members;
    let at = syntax.start + 1;
    if at >= syntax.end || !signature_atom(checker, Span { start: syntax.start, end: at }) ||
       !nodes[at].intersection || nodes[at].kind != TypeSyntaxKind.Object ||
       nodes[at].base_end != syntax.end || nodes[at].end != syntax.end { return empty, empty; }
    let fields = Span { start: at + 1, end: syntax.end };
    if !single_record_field(checker, AssignmentRecord { fields: fields }) ||
       !signature_atom(checker, Span { start: fields.start + 1, end: fields.end }) ||
       annotation_member_type(source, nodes[fields.start + 1].token) == TYPE_UNKNOWN { return empty, empty; }
    let tags = contextual_type_span(checker, source, syntax.start, at);
    if tags.start >= tags.end || nodes[tags.start].end >= tags.end { return empty, empty; }
    return tags, fields;
}

fn check_shared_tag_union(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                          annotation: Span, target: Span, value: i64, offset: i64, argument: bool) -> bool {
    if owner < 0 || !signature_atom(checker, annotation) { return false; }
    let nodes = checker.type_members;
    let tags, required = tagged_intersection_part(checker, source, target);
    if tags.start >= tags.end || nodes[required.start].optional { return false; }
    let input = declared_comparison_operand(checker, source, owner, value);
    if !signature_atom(checker, input) { return false; }
    let origin = contextual_type_span(checker, source, input.start, input.end);
    let variants, supplied = tagged_intersection_part(checker, source, origin);
    if variants.start != tags.start || variants.end != tags.end { return false; }
    let missing = nodes[required.start].token;
    let name = object_member_name(source, missing);
    if spells(source, nodes[supplied.start].token, name) || object_prototype_property(name) { return false; }
    var i = tags.start;
    while i < tags.end {
        let part .= nodes[i];
        if part.kind != TypeSyntaxKind.Object || part.intersection || part.end > tags.end || part.base_end != part.end ||
           !single_record_field(checker, AssignmentRecord { fields: Span { start: i + 1, end: part.end } }) ||
           nodes[i + 1].optional || !signature_atom(checker, Span { start: i + 2, end: part.end }) ||
           !plain_discriminant_literal(source, nodes[i + 2].token) { return false; }
        let tag = object_member_name(source, nodes[i + 1].token);
        if !spells(source, nodes[tags.start + 1].token, tag) || tag == name ||
           spells(source, nodes[supplied.start].token, tag) { return false; }
        i = part.end;
    }
    let first = Span { start: tags.start + 1, end: nodes[tags.start].end };
    var actual = Diagnostics {};
    var expected = Diagnostics {};
    if !append_jsx_object_annotation(checker, source, checker.declarations, first, actual, 8) { return false; }
    actual.text.append(" & ");
    expected.text.append(actual.text);
    let prefix = expected.text.len;
    if !append_jsx_object_annotation(checker, source, checker.declarations, supplied, actual, 8) ||
       !append_jsx_object_annotation(checker, source, checker.declarations, required, expected, 8) { return false; }
    let alias = object_member_name(source, nodes[annotation.start].token);
    report_assignment_difference(checker, source, path, offset, object_member_name(source, nodes[input.start].token), alias, argument);
    append_assignment_detail(checker.diagnostics, actual.text, alias);
    checker.diagnostics.text.append("  ");
    append_assignment_detail(checker.diagnostics, actual.text, expected.text);
    checker.diagnostics.text.append("    ");
    let key = [Span { start: missing.start, end: missing.end }];
    report_missing_required_properties(checker.diagnostics, path, checker.position, actual.text, expected.text[prefix..],
                                       source, key[..], 0, true);
    return true;
}

// An intersection requires every constituent. Report the first failing
// record under the complete target, keeping an alias in the outer message.
fn check_intersection_fields(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                             annotation: Span, value: i64, offset: i64, argument: bool) -> bool {
    let members = checker.type_members;
    let span = contextual_type_span(checker, source, annotation.start, annotation.end);
    if span.start >= span.end || members[span.start].end >= span.end { return false; }
    if check_shared_tag_union(checker, source, path, owner, annotation, span, value, offset, argument) { return true; }
    if span.start == annotation.start && span.end == annotation.end &&
       check_intersection_tag(checker, source, path, owner, span, value, offset, argument) { return true; }
    var conflict = -1;
    var at = span.start;
    while at < span.end {
        let part .= members[at];
        if (at > span.start && !part.intersection) || part.end <= at || part.end > span.end ||
           (part.kind != TypeSyntaxKind.Object && part.kind != TypeSyntaxKind.Name) { return false; }
        let record = annotated_record(checker, source, owner, at, part.end);
        if record.site < 0 || record.parameters.start < record.parameters.end { return false; }
        var field = record.fields.start;
        while field < record.fields.end {
            let property .= members[field];
            if property.kind != TypeSyntaxKind.ObjectProperty || property.end <= field ||
               assignment_field(checker, source, record, field).types == TYPE_UNKNOWN { return false; }
            // A conflicting discriminant reduces the entire target before
            // the checker compares the source with individual constituents.
            var prior = span.start;
            while prior < at && conflict < 0 {
                let earlier = annotated_record(checker, source, owner, prior, members[prior].end);
                let key = object_member_name(source, property.token);
                let start, end = own_property_annotation(checker, source, key, earlier.fields.start, earlier.fields.end);
                if start < end && conflicting_discriminants(checker, source, Span { start: start, end: end },
                                                            Span { start: field + 1, end: property.end }) {
                    conflict = field;
                }
                prior = members[prior].end;
            }
            field = property.end;
        }
        at = part.end;
    }
    let origin = assignment_origin(checker, source, owner, value);
    if origin < 0 { return false; }
    let supplied = assignment_record(checker, source, origin);
    if supplied.site < 0 || supplied.parameters.start < supplied.parameters.end { return false; }
    if conflict >= 0 {
        var display = Diagnostics {};
        if !append_assignment_record(checker, source, supplied, display) { return false; }
        return report_union_assignment(checker, source, path, offset, display.text, annotation, argument,
                                       object_member_name(source, members[conflict].token));
    }
    at = span.start;
    while at < span.end {
        let part = annotated_record(checker, source, owner, at, members[at].end);
        if check_missing_record_fields(checker, source, path, supplied, part, offset, annotation, argument) { return true; }
        // A type mismatch in an earlier constituent takes precedence over
        // a missing field in a later one. Only advance past proven matches.
        var field = part.fields.start;
        while field < part.fields.end {
            let property .= members[field];
            let key = object_member_name(source, property.token);
            let start, end = own_property_annotation(checker, source, key, supplied.fields.start, supplied.fields.end);
            if start >= end || members[start - 1].optional ||
               assignment_field(checker, source, supplied, start - 1) != assignment_field(checker, source, part, field) {
                return false;
            }
            field = property.end;
        }
        at = members[at].end;
    }
    return false;
}

// A namespace query describes the exported values of the resolved namespace,
// including its merged declarations. Type-only children contribute no fields.
fn check_namespace_query_assignment(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                                    annotation: Span, value: i64, offset: i64) -> bool {
    let declarations = checker.declarations;
    if owner < 0 || annotation.start + 1 != annotation.end || checker.namespace_declarations.count == 0 ||
       declarations[owner].namespace_owner >= 0 || declarations[owner].function_declaration ||
       checker.arrow_scopes.len > 0 { return false; }
    let query .= checker.type_members[annotation.start];
    if query.kind != TypeSyntaxKind.Query || query.keyof || query.arguments != 0 { return false; }
    let name = object_member_name(source, query.token);
    let target = get(checker.namespace_declarations, name);
    if target == null || !instantiated_namespace(checker, source, target) { return false; }
    let actual = local_namespace_receiver(checker, source, declarations[owner], checker.expressions, owner, value);
    if actual < 0 || same_namespace_scope(source, declarations, target, actual) ||
       !instantiated_namespace(checker, source, actual) { return false; }
    // A namespace merged with a class, function or enum has other properties.
    let input = checker.expressions[ungroup(checker.expressions, value)].token;
    let from = get(checker.symbols, object_member_name(source, input));
    let to = get(checker.symbols, name);
    if (from != null && !declarations[from].namespace_declaration && !declarations[from].qualified_import) ||
       (to != null && !declarations[to].namespace_declaration && !declarations[to].qualified_import) { return false; }
    return missing_namespace_exports(checker, source, path, target, actual, offset);
}

// A negative source denotes an empty object literal.
fn missing_namespace_exports(checker: Checker&, source: const u8[:], path: const u8[:],
                             target: i64, actual: i64, offset: i64) -> bool {
    let declarations = checker.declarations;
    var missing: Span[5] = default<Span[5]>();
    var count = 0;
    for &fragment, parent in declarations {
        if !fragment.namespace_declaration || !same_namespace_scope(source, declarations, target, parent) { continue; }
        var index = parent + 1;
        while index < fragment.namespace_end {
            let current = index;
            let child .= declarations[current];
            index = if child.namespace_declaration { child.namespace_end } else { current + 1 };
            if child.export_list || child.export_assignment { return false; }
            if !exported_namespace_child(declarations, child) || !namespace_child_binding(child) || child.alias ||
               (child.namespace_declaration && !instantiated_namespace(checker, source, current)) { continue; }
            let key = object_member_name(source, child.name);
            if object_prototype_property(key) { continue; }
            if actual >= 0 {
                if scoped_namespace_member(checker, source, actual, key, false, false, true) >= 0 { continue; }
                let nested = scoped_namespace_member(checker, source, actual, key, false, true, true);
                if nested >= 0 && instantiated_namespace(checker, source, nested) { continue; }
            }
            var duplicate = false;
            for slot in 0..count {
                if slot >= missing.len { break; }
                if source[missing[slot].start..missing[slot].end] == key { duplicate = true; break; }
            }
            if duplicate { continue; }
            if count < missing.len { missing[count] = Span { start: child.name.start, end: child.name.end }; }
            count += 1;
        }
    }
    if count == 0 { return false; }
    var supplied = Diagnostics {};
    if actual < 0 { supplied.text.append("{}"); }
    else {
        supplied.text.append("typeof ");
        append_token(source, declarations[actual].name, supplied.text);
    }
    var expected = Diagnostics {};
    expected.text.append("typeof ");
    append_token(source, declarations[target].name, expected.text);
    let shown = if count > 5 { 4 } else { count };
    seek_diagnostic(checker, source, offset);
    report_missing_required_properties(checker.diagnostics, path, checker.position, supplied.text, expected.text,
                                       source, missing[..shown], count - shown);
    checker.failed = true;
    return true;
}

// Reduce { tag: T } & (A | B) before taking keyof. A single surviving
// variant contributes its own keys, including those absent from the others.
fn mapped_tag_fields(checker: Checker&, source: const u8[:], variants: Span, tag: const u8[:],
                     input: Span, display: Diagnostics&) -> Span {
    let empty = Span { start: 0, end: 0 };
    let nodes = checker.type_members;
    let key = Span { start: input.start + 1, end: input.end };
    let literal = nodes[key.start].token;
    var reference = EnumReference {};
    append_token(source, nodes[input.start].token, display.text);
    display.text.push('<');
    if nodes[key.start].kind == TypeSyntaxKind.Qualified && key.start + 2 == key.end {
        reference = enum_annotation_reference(checker, source, key);
        if !reference.found || !reference.value.known { return empty; }
        append_token(source, literal, display.text);
        display.text.push('.');
        append_token(source, nodes[key.start + 1].token, display.text);
    } else if !plain_discriminant_literal(source, literal) || !append_signature_atom(checker, source, key, display) {
        return empty;
    }
    display.text.push('>');
    var selected = empty;
    var part = variants.start;
    while part < variants.end {
        let item .= nodes[part];
        if item.kind != TypeSyntaxKind.Object || item.keyof || item.intersection || item.base_end != item.end ||
           item.end > variants.end || item.end <= part { return empty; }
        var index = part + 1;
        while index < item.end {
            if nodes[index].kind != TypeSyntaxKind.ObjectProperty || nodes[index].token.kind != TokenKind.Identifier {
                return empty;
            }
            index = nodes[index].end;
        }
        let i, j = own_property_annotation(checker, source, tag, part + 1, item.end);
        if i >= j || nodes[i - 1].optional { return empty; }
        let annotation = Span { start: i, end: j };
        var matches = false;
        if reference.found {
            let member = enum_annotation_reference(checker, source, annotation);
            if !member.found || member.origin != reference.origin || !member.value.known { return empty; }
            matches = equal_enum_constants(checker, member.value, reference.value);
        } else {
            if !signature_atom(checker, annotation) || !plain_discriminant_literal(source, nodes[i].token) { return empty; }
            matches = discriminant_literal_equal(source, literal, nodes[i].token);
        }
        if matches {
            if selected.start != 0 { return empty; }
            selected = Span { start: part + 1, end: item.end };
        }
        part = item.end;
    }
    return selected;
}

fn check_mapped_tag_keys(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                         target: Span, value: i64, offset: i64) -> bool {
    let nodes = checker.type_members;
    if owner < 0 || target.start < 0 || target.start + 1 >= target.end { return false; }
    let node .= nodes[target.start];
    if node.kind != TypeSyntaxKind.Generic || node.arguments != 1 || node.keyof ||
       node.base_end != target.end || node.end != target.end { return false; }
    let site = type_view_declaration(checker, source, TypeView { syntax: target, owner: owner });
    if site < 0 { return false; }
    let mapped .= checker.declarations[site];
    let start = mapped.type_start;
    if !mapped.alias || mapped.generic_count != 1 || start + 5 != mapped.type_end ||
       nodes[start].kind != TypeSyntaxKind.Mapped || nodes[start + 1].kind != TypeSyntaxKind.MappedKey ||
       nodes[start + 1].optional { return false; }
    let keys .= nodes[start + 2];
    if !keys.keyof || keys.kind != TypeSyntaxKind.Generic || keys.arguments != 1 || keys.end != start + 4 ||
       nodes[start + 3].kind != TypeSyntaxKind.Name || nodes[start + 3].keyof ||
       !spells(source, nodes[start + 3].token, object_member_name(source, nodes[mapped.generic_start].token)) ||
       nodes[start + 4].kind != TypeSyntaxKind.Name || nodes[start + 4].keyof { return false; }
    // Constant mapped values leave only presence and optionality to compare.
    let kind = primitive_type(source, nodes[start + 4].token);
    if kind != TYPE_STRING && kind != TYPE_NUMBER && kind != TYPE_BOOLEAN { return false; }
    let origin = type_view_target(checker, source, site, object_member_name(source, keys.token));
    if origin < 0 { return false; }
    let base .= checker.declarations[origin];
    if !base.alias || base.generic_count != 1 || base.type_start >= base.type_end { return false; }
    let shape = tag_intersection(source, nodes, nodes[base.generic_start].token, base.type_start, base.type_end, true);
    if shape.alias < 0 { return false; }
    let variants = contextual_type_span(checker, source, shape.alias, nodes[shape.alias].end);
    let tag = object_member_name(source, nodes[shape.record + 1].token);
    let input = declared_comparison_operand(checker, source, owner, value);
    if input.start + 1 >= input.end || nodes[input.start].kind != TypeSyntaxKind.Generic ||
       nodes[input.start].arguments != 1 || nodes[input.start].keyof || nodes[input.start].base_end != input.end ||
       nodes[input.start].end != input.end ||
       type_view_declaration(checker, source, TypeView { syntax: input, owner: owner }) != site { return false; }
    var from = Diagnostics {};
    var to = Diagnostics {};
    let actual = mapped_tag_fields(checker, source, variants, tag, input, from);
    let wanted = mapped_tag_fields(checker, source, variants, tag, target, to);
    if actual.start == 0 || wanted.start == 0 || actual.start == wanted.start { return false; }
    var index = wanted.start;
    var missing = -1;
    while index < wanted.end {
        let field .= nodes[index];
        if !field.optional {
            let i, j = own_property_annotation(checker, source, object_member_name(source, field.token), actual.start, actual.end);
            if i >= j {
                if missing >= 0 { return false; }
                missing = index;
            } else if nodes[i - 1].optional { return false; }
        }
        index = field.end;
    }
    if missing < 0 { return false; }
    let token = nodes[missing].token;
    let names = [Span { start: token.start, end: token.end }];
    seek_diagnostic(checker, source, offset);
    report_missing_required_properties(checker.diagnostics, path, checker.position, from.text, to.text,
                                       source, names[..], 0, false, false);
    checker.failed = true;
    return true;
}

// A direct call exposes its annotated return type, not a fresh object
// literal. Overloads and generic functions need a resolved call signature.
fn annotated_call_record(checker: Checker&, source: const u8[:], owner: i64, call: const Expression&) -> AssignmentRecord {
    if owner < 0 || call.construct || call.optional || call.type_arguments > 0 { return AssignmentRecord {}; }
    let expressions = checker.expressions;
    let origin = module_value_reference(checker, source, expressions, owner, call.left);
    if origin < 0 { return AssignmentRecord {}; }
    let binding .= checker.declarations[origin];
    var first = binding.type_start;
    var last = binding.type_end;
    if binding.function_declaration {
        if binding.async_function || binding.generator || binding.generic_count != 0 ||
           checker.values[origin].first_overload >= 0 { return AssignmentRecord {}; }
    } else {
        if !spells(source, binding.keyword, "const") || binding.binding_leaf || binding.initializer < 0 ||
           first < last { return AssignmentRecord {}; }
        let arrow .= expressions[ungroup(expressions, binding.initializer)];
        if arrow.kind != ExpressionKind.Arrow || arrow.async_function || arrow.generator ||
           arrow.generic_start < arrow.generic_end { return AssignmentRecord {}; }
        first = arrow.type_start;
        last = arrow.type_end;
    }
    if first >= last || checker.type_members[first].kind != TypeSyntaxKind.Object { return AssignmentRecord {}; }
    return annotated_record(checker, source, origin, first, last);
}

fn check_record_assignment(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                           target: i64, value: i64, offset: i64, first: i64 = 0, last: i64 = 0, argument: bool = false) -> bool {
    if target >= 0 {
        let binding .= checker.declarations[target];
        let annotation = Span { start: binding.type_start, end: binding.type_end };
        if annotation.start == annotation.end && binding.initializer >= 0 {
            let initial .= checker.expressions[ungroup(checker.expressions, binding.initializer)];
            if initial.kind == ExpressionKind.Arrow {
                return check_inferred_function_target(checker, source, path, owner, target, binding.initializer, value, offset);
            }
            if initial.kind == ExpressionKind.Call && initial.construct {
                return check_inferred_instance_target(checker, source, path, owner, target, initial, value, offset);
            }
        }
        if check_record_signature_target(checker, source, path, owner, annotation, value, offset, argument) { return true; }
    }
    var wanted = if first < last { annotated_record(checker, source, owner, first, last) }
                 else { assignment_record(checker, source, target) };
    if target >= 0 && wanted.site < 0 && wanted.literal < 0 && !wanted.empty_literal {
        wanted = queried_assignment_record(checker, source, target);
    }
    let expression .= checker.expressions[ungroup(checker.expressions, value)];
    var union = Span { start: 0, end: 0 };
    if expression.kind == ExpressionKind.Leaf && expression.token.kind == TokenKind.Identifier && (first < last || target >= 0) {
        let annotation = if first < last { Span { start: first, end: last } }
                         else { Span { start: checker.declarations[target].type_start, end: checker.declarations[target].type_end } };
        if !argument && check_namespace_query_assignment(checker, source, path, owner, annotation, value, offset) {
            return true;
        }
        if check_container_records(checker, source, path, owner, annotation, ungroup(checker.expressions, value), offset, argument) {
            return true;
        }
        if check_mapped_tag_keys(checker, source, path, owner, annotation, value, offset) { return true; }
        if wanted.site < 0 && annotation.start < annotation.end &&
           check_intersection_fields(checker, source, path, owner, annotation, value, offset, argument) { return true; }
    }
    if expression.kind == ExpressionKind.Object && expression.left < 0 && checker.enum_definitions.count > 0 &&
       (first < last || target >= 0) {
        let annotation = if first < last { Span { start: first, end: last } }
                         else { Span { start: checker.declarations[target].type_start, end: checker.declarations[target].type_end } };
        if check_empty_enum_record(checker, source, path, annotation, offset) { return true; }
    }
    if first < last && wanted.fields.start >= wanted.fields.end && expression.kind == ExpressionKind.Object {
        let span = contextual_type_span(checker, source, first, last);
        if expression.left < 0 {
            return all_branches_require_fields(checker, source, owner, span) &&
                   report_union_assignment(checker, source, path, offset, "{}", Span { start: first, end: last }, argument);
        }
        let branch = contextual_object_branch(checker, source, owner, expression.left, span);
        if branch.start < branch.end {
            if !argument { checker.union_site = UnionAssignmentSite { start: expression.token.start, offset: offset }; }
            wanted = annotated_record(checker, source, owner, branch.start, branch.end);
            union = Span { start: first, end: last };
        }
    }
    if wanted.fields.start >= wanted.fields.end && wanted.literal < 0 { return false; }
    if !argument && owner >= 0 && expression.kind == ExpressionKind.Leaf && expression.token.kind == TokenKind.Identifier &&
       check_open_record_source(checker, source, path, owner, ungroup(checker.expressions, value), wanted, offset) { return true; }
    var supplied = AssignmentRecord {};
    if expression.kind == ExpressionKind.Object {
        supplied = AssignmentRecord { literal: expression.left, empty_literal: expression.left < 0, contextual_literal: true };
        // A bad property or an excess property takes precedence over missing
        // fields. The contextual expression check reports it at its own key.
        var index = expression.left;
        while index >= 0 {
            let item .= checker.expressions[index];
            if item.alternate >= 0 || spells(source, item.token, "...") { return false; }
            let start, end = own_property_annotation(checker, source, object_member_name(source, item.token),
                                                      wanted.fields.start, wanted.fields.end);
            if start >= end { return false; }
            let tags = Span { start: start, end: end };
            if discriminant_literals(checker, source, tags) {
                let accepted, known = contextual_tag_matches(checker, source, owner, item.left, tags, false);
                if !accepted || !known { return false; }
                index = item.right;
                continue;
            }
            let expected = assignment_field(checker, source, wanted, start - 1);
            let actual = assignment_field(checker, source, supplied, index);
            if checker.type_members[start].kind == TypeSyntaxKind.Function && item.left >= 0 &&
               checker.expressions[ungroup(checker.expressions, item.left)].kind == ExpressionKind.Arrow {
                // Validate the callback against its signature when rendering
                // the supplied fields, once a missing property is known.
                index = item.right;
                continue;
            }
            if expected.types == TYPE_UNKNOWN || actual.types == TYPE_UNKNOWN || actual.array != expected.array ||
               !assignable(actual.types, expected.types, checker.strict_null_checks) { return false; }
            index = item.right;
        }
        return check_missing_record_fields(checker, source, path, supplied, wanted, offset, union, argument);
    } else if expression.kind == ExpressionKind.Call {
        if wanted.parameters.start < wanted.parameters.end { return false; }
        supplied = annotated_call_record(checker, source, owner, expression);
        if supplied.site < 0 { return false; }
    } else {
        if argument {
            if wanted.parameters.start < wanted.parameters.end { return false; }
            var at = wanted.fields.start;
            var callable = false;
            var primitive_fields = true;
            while at < wanted.fields.end {
                let field .= checker.type_members[at];
                if field.kind != TypeSyntaxKind.ObjectProperty || field.end <= at { return false; }
                if at + 1 < field.end && checker.type_members[at + 1].kind == TypeSyntaxKind.Function { callable = true; }
                if assignment_field(checker, source, wanted, at).types == TYPE_UNKNOWN { primitive_fields = false; }
                at = field.end;
            }
            if !callable {
                // A named literal has already widened. Its extra fields
                // are allowed, but required parameter fields must be present.
                if !primitive_fields || owner < 0 || expression.kind != ExpressionKind.Leaf { return false; }
                let initial = prior_variable_initializer(checker, source, checker.expressions, owner,
                    ungroup(checker.expressions, value), expression.token.start, true, false, false, true);
                if initial < 0 || checker.expressions[initial].kind != ExpressionKind.Object { return false; }
                let fields = checker.expressions[initial].left;
                let given = AssignmentRecord { literal: fields, empty_literal: fields < 0, literal_owner: owner };
                return check_missing_record_fields(checker, source, path, given, wanted, offset);
            }
        }
        let from = assignment_origin(checker, source, owner, value);
        if from < 0 || from == target { return false; }
        supplied = assignment_record(checker, source, from);
        if argument && (supplied.site < 0 || supplied.parameters.start < supplied.parameters.end) { return false; }
        if supplied.site < 0 && supplied.literal < 0 && !supplied.empty_literal { return false; }
        if !argument && target >= 0 && supplied.interface_index >= 0 &&
           direct_record_assignment(checker, source, owner, from, expression.token.start) &&
           check_record_presence(checker, source, path, target, supplied, wanted, offset) { return true; }
        if !argument && supplied.interface_index >= 0 && wanted.interface_index >= 0 &&
           direct_record_assignment(checker, source, owner, from, expression.token.start) {
            var own = interface_assignment_fields(checker, source, supplied, wanted);
            // Only a direct assignment can use the declaration as the
            // source shape. A predicate may have refined a nested use.
            if own.fields.start < own.fields.end && checker.type_members[own.fields.start].kind == TypeSyntaxKind.Name {
                own.compare_inherited = true;
            }
            if own.compare_inherited || own.fields.start != wanted.fields.start {
                return check_missing_record_fields(checker, source, path, supplied, own, offset);
            }
        }
    }
    if !argument && owner >= 0 && wanted.literal >= 0 && supplied.literal >= 0 && !supplied.contextual_literal &&
       check_literal_assignment_path(checker, source, path, owner, supplied.literal, wanted.literal, offset) { return true; }
    // A local augmentation describes only the additional library members.
    let indexed = !argument && (supplied.interface_index < 0 ||
        !standard_type(checker.libraries, object_member_name(source, checker.declarations[supplied.interface_index].name)));
    if check_missing_record_fields(checker, source, path, supplied, wanted, offset,
                                   Span { start: 0, end: 0 }, false, false, true, indexed) { return true; }
    if !argument && supplied.interface_index >= 0 && wanted.interface_index >= 0 &&
       supplied.interface_index != wanted.interface_index {
        let expected = augmented_wrapper(checker, source, wanted.interface_index);
        let from = object_member_name(source, checker.declarations[supplied.interface_index].name);
        if (expected == "String" || expected == "Number") && !standard_type(checker.libraries, from) &&
           interface_heritage_end(checker.type_members, supplied.fields.start, supplied.fields.end) == supplied.fields.start {
            seek_diagnostic(checker, source, offset);
            if missing_wrapper_members(checker, path, from, expected, source, supplied.fields) { return true; }
        }
        if augmented_wrapper(checker, source, supplied.interface_index) == "String" &&
           requires_successful_match(checker, source, wanted) {
            let to = object_member_name(source, checker.declarations[wanted.interface_index].name);
            report_assignment_difference(checker, source, path, offset, from, to, false);
            checker.diagnostics.text.append("  The types returned by 'match(...)' are incompatible between these types.\n");
            checker.diagnostics.text.append("    Type 'RegExpMatchArray | null' is not assignable to type 'RegExpMatchArray'.\n");
            checker.diagnostics.text.append("      Type 'null' is not assignable to type 'RegExpMatchArray'.\n");
            return true;
        }
    }
    let members = checker.type_members;
    let expressions = checker.expressions;
    var signature = -1;
    var item = if wanted.literal >= 0 { wanted.literal } else { wanted.fields.start };
    while item >= 0 && (wanted.literal >= 0 || item < wanted.fields.end) {
        let current = item;
        if wanted.literal >= 0 { item = expressions[current].right; }
        else {
            item = members[current].end;
            if indexed && members[current].kind == TypeSyntaxKind.IndexSignature && item > current {
                if signature >= 0 { return false; }
                signature = current;
                continue;
            }
            if item <= current || members[current].kind != TypeSyntaxKind.ObjectProperty { return false; }
            if current + 1 < item && members[current + 1].kind == TypeSyntaxKind.Function &&
               check_record_method(checker, source, path, supplied, wanted, object_member_name(source, members[current].token),
                                   offset, argument) { return true; }
            if members[current].optional && supplied.literal < 0 { continue; }
        }
        let optional_target = wanted.literal < 0 && members[current].optional;
        let token = if wanted.literal >= 0 { expressions[current].token } else { members[current].token };
        let key = object_member_name(source, token);
        let expected = assignment_field(checker, source, wanted, current);
        if expected.types == TYPE_UNKNOWN && !expected.array {
            if !argument && nested_assignment_difference(checker, source, path, offset, supplied, wanted, key, current) {
                return true;
            }
            continue;
        }
        var index = supplied.literal;
        var optional = false;
        if index >= 0 {
            while index >= 0 && object_member_name(source, expressions[index].token) != key {
                index = expressions[index].right;
            }
            if index < 0 { continue; }
        } else {
            let start, end = own_property_annotation(checker, source, key, supplied.fields.start, supplied.fields.end);
            if start >= end { continue; }
            index = start - 1;
            optional = members[index].optional;
        }
        let actual = assignment_field(checker, source, supplied, index);
        if (actual.types == TYPE_UNKNOWN && !actual.array) || actual.types == TYPE_NEVER { continue; }
        if optional_target && !actual.array && actual.types == TYPE_UNDEFINED { continue; }
        if !actual.array && !checker.strict_null_checks && (actual.types & TYPE_NULLISH) != 0 { continue; }
        let undefined_part = optional && checker.strict_null_checks && !checker.exact_optional_property_types;
        if actual.array == expected.array {
            if actual.array && (actual.types == TYPE_UNKNOWN || expected.types == TYPE_UNKNOWN) { continue; }
            if assignable(actual.types, expected.types, checker.strict_null_checks) &&
               (!undefined_part || expected.types == TYPE_UNDEFINED || expected.types == TYPE_VOID) { continue; }
        }
        var left = Diagnostics {};
        var right = Diagnostics {};
        if !append_assignment_record(checker, source, supplied, right) ||
           !append_assignment_record(checker, source, wanted, left) { return false; }
        report_assignment_difference(checker, source, path, offset, right.text, left.text, argument);
        let nullable_target = optional_target && !checker.exact_optional_property_types && checker.strict_null_checks &&
                              !actual.array && actual.types == TYPE_NULL;
        append_record_field_difference(checker.diagnostics, key, actual, expected, undefined_part, nullable_target);
        return true;
    }
    if supplied.interface_index >= 0 && augmented_wrapper(checker, source, wanted.interface_index) == "Boolean" &&
       supplied.interface_index != wanted.interface_index && supplied.parameters.start == supplied.parameters.end {
        // Without an explicit valueOf, an ordinary record inherits Object.valueOf.
        let part .= checker.declarations[supplied.interface_index];
        let name = object_member_name(source, part.name);
        let start, end = own_property_annotation(checker, source, "valueOf", supplied.fields.start, supplied.fields.end);
        if start == end && !standard_type(checker.libraries, name) &&
           interface_heritage_end(members, supplied.fields.start, supplied.fields.end) == supplied.fields.start {
            report_boolean_value_mismatch(checker, source, path, offset, name, argument);
            return true;
        }
    }
    return signature >= 0 && check_implicit_index(checker, source, path, owner, supplied, wanted, signature, offset);
}

fn append_missing_assignment_index(message: Diagnostics&, key: u8, supplied: const u8[:]) {
    message.text.append("  Index signature for type '");
    append_type(message, key);
    message.text.append("' is missing in type '");
    message.text.append(supplied);
    message.text.append("'.\n");
}

// Object types can supply an implicit index when every applicable property
// satisfies its value type. An interface needs a declared signature instead.
fn check_implicit_index(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                        supplied: AssignmentRecord, wanted: AssignmentRecord, index: i64, offset: i64) -> bool {
    let nodes = checker.type_members;
    let field .= nodes[index];
    if field.arguments != 1 || field.invalid_index_parameter || field.base_end + 1 != field.end ||
       wanted.parameters.start < wanted.parameters.end || supplied.parameters.start < supplied.parameters.end ||
       !signature_atom(checker, Span { start: field.base_end, end: field.end }) { return false; }
    let key = broad_index_keys(source, nodes, index + 1, field.base_end);
    if key != TYPE_NUMBER && key != TYPE_STRING { return false; }
    let target = nodes[field.base_end].token;
    let expected = primitive_type(source, target);
    if key == TYPE_STRING && spells(source, target, "any") { return false; }
    var left = Diagnostics {};
    var right = Diagnostics {};
    if !append_assignment_record(checker, source, wanted, left) { return false; }
    var item = if supplied.literal >= 0 { supplied.literal } else { supplied.fields.start };
    while item >= 0 && (supplied.literal >= 0 || item < supplied.fields.end) {
        let current = item;
        if supplied.literal >= 0 {
            let entry .= checker.expressions[current];
            if entry.left < 0 || entry.alternate >= 0 || spells(source, entry.token, "...") { return false; }
            item = entry.right;
        } else {
            if nodes[current].kind != TypeSyntaxKind.ObjectProperty || nodes[current].end <= current { return false; }
            item = nodes[current].end;
            if supplied.interface_index >= 0 { continue; }
        }
        let token = if supplied.literal >= 0 { checker.expressions[current].token } else { nodes[current].token };
        if key == TYPE_NUMBER && !numeric_index_property(source, token) { continue; }
        var actual = assignment_field(checker, source, supplied, current);
        if actual.array { return false; }
        if actual.types == TYPE_NEVER { continue; }
        if supplied.literal < 0 && expected != TYPE_UNKNOWN && checker.strict_null_checks {
            actual.types = ambient_primitive_type(source, nodes, current + 1, nodes[current].end);
            if actual.types == TYPE_UNKNOWN { return false; }
            // Optional string keys may be absent. A numeric index must also
            // accept undefined when reading an optional numeric property.
            if nodes[current].optional && !checker.exact_optional_property_types {
                if key == TYPE_NUMBER { actual.types |= TYPE_UNDEFINED; }
                else if actual.types != TYPE_UNDEFINED { actual.types &= ~TYPE_UNDEFINED; }
            }
        }
        var nested = -1;
        var display = Diagnostics {};
        if actual.types == TYPE_UNKNOWN {
            if supplied.literal < 0 || (expected != TYPE_STRING && expected != TYPE_NUMBER && expected != TYPE_BOOLEAN) {
                return false;
            }
            nested = checker.expressions[current].left;
            let instance = standard_constructed_type(checker, source, owner, ungroup(checker.expressions, nested));
            if instance.len == 0 { return false; }
            display.text.append(instance);
        } else {
            if expected == TYPE_UNKNOWN {
                let origin, array, _ = assignment_class(checker, source, Span { start: field.base_end, end: field.end });
                if origin < 0 || array { return false; }
                var missing = false;
                for member in origin + 1..origin + 1 + checker.all_declarations[origin].class_member_count {
                    let entry .= checker.all_declarations[member];
                    let name = object_member_name(source, entry.name);
                    if entry.static_member || entry.computed_key >= 0 || name == "constructor" ||
                       scan_spells(source, entry.name.end, "?") || object_prototype_property(name) { continue; }
                    if !contains_sorted_name(primitive_members(actual.types), name) { missing = true; break; }
                }
                if !missing { return false; }
            } else if assignable(actual.types, expected, checker.strict_null_checks) { continue; }
            append_assignment_field(display, actual);
        }
        var property = Diagnostics {};
        if !append_index_property_name(source, token, property) ||
           !append_assignment_record(checker, source, supplied, right, wanted.fields, nested, display.text) { return false; }
        report_assignment_difference(checker, source, path, offset, right.text, left.text, false);
        let message = checker.diagnostics;
        message.text.append("  Property '");
        message.text.append(property.text);
        message.text.append("' is incompatible with index signature.\n    Type '");
        message.text.append(display.text);
        message.text.append("' is not assignable to type '");
        append_token(source, target, message.text);
        message.text.append("'.\n");
        if expected != TYPE_UNKNOWN { append_union_mismatch(message, actual.types, expected, false, "", "    "); }
        return true;
    }
    if supplied.interface_index < 0 || !append_assignment_record(checker, source, supplied, right) { return false; }
    report_assignment_difference(checker, source, path, offset, right.text, left.text, false);
    append_missing_assignment_index(checker.diagnostics, key, right.text);
    return true;
}

fn append_record_field_difference(message: Diagnostics&, key: const u8[:], actual: AssignmentField,
                                  expected: AssignmentField, undefined_part: bool, optional_target: bool = false,
                                  indent: const u8[:] = "") {
    message.text.append(indent);
    message.text.append("  Types of property '");
    message.text.append(key);
    message.text.append("' are incompatible.\n");
    message.text.append(indent);
    message.text.append("    Type '");
    append_assignment_field(message, actual);
    if undefined_part { message.text.append(" | undefined"); }
    message.text.append("' is not assignable to type '");
    append_assignment_field(message, expected);
    if optional_target { message.text.append(" | undefined"); }
    message.text.append("'.\n");
    if undefined_part {
        message.text.append(indent);
        message.text.append("      Type 'undefined' is not assignable to type '");
        append_assignment_field(message, expected);
        message.text.append("'.\n");
    } else if actual.array && expected.array {
        message.text.append(indent);
        message.text.append("      Type '");
        append_type(message, actual.types);
        message.text.append("' is not assignable to type '");
        append_type(message, expected.types);
        message.text.append("'.\n");
    }
}

fn valid_const_assertion(checker: Checker&, source: const u8[:], expressions: const Expression[:],
                         owner: i64, input: i64) -> bool {
    let value .= expressions[ungroup(expressions, input)];
    if value.kind == ExpressionKind.Leaf {
        let types = literal_type(source, value.token);
        return types != TYPE_UNKNOWN && types != TYPE_NULL;
    }
    if value.kind == ExpressionKind.Unary {
        let operand .= expressions[value.left];
        if operand.kind != ExpressionKind.Leaf { return false; }
        let negative = spells(source, value.token, "-");
        return (negative && operand.token.kind == TokenKind.BigInt) ||
               ((negative || spells(source, value.token, "+")) && operand.token.kind == TokenKind.Number);
    }
    if value.kind == ExpressionKind.Property || value.kind == ExpressionKind.Element {
        return checker.has_enum_bindings && enum_value_origin(checker, source, expressions, owner, value.left) >= 0;
    }
    return value.kind == ExpressionKind.Array || value.kind == ExpressionKind.Object || value.kind == ExpressionKind.Template;
}

fn scalar_assertion_type(source: const u8[:], members: const TypeSyntax[:], span: Span) -> u8 {
    var types = TYPE_UNKNOWN;
    for index in span.start..span.end {
        let part .= members[index];
        if part.kind != TypeSyntaxKind.Name || part.end != index + 1 || part.keyof || part.intersection { return TYPE_UNKNOWN; }
        let primitive = primitive_type(source, part.token);
        let item = if primitive == TYPE_UNKNOWN { literal_type(source, part.token) } else { primitive };
        if item == TYPE_UNKNOWN || item == TYPE_NEVER { return TYPE_UNKNOWN; }
        types |= item;
    }
    return types;
}

// Scalar object literals can overlap a target in either direction. Missing
// fields only prevent the forward comparison, extra fields only the reverse.
fn check_record_assertion(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                          literal: const Expression&, target: Span, offset: i64) -> bool {
    if literal.kind != ExpressionKind.Object || literal.left < 0 || target.start >= target.end { return false; }
    let record = annotated_record(checker, source, owner, target.start, target.end);
    let class, _ = class_annotation_origin(checker, source, target.start, target.end);
    let instance = class >= 0 && checker.all_declarations[class].class_declaration;
    if !instance && record.fields.start >= record.fields.end { return false; }
    if instance && (class < checker.declaration_base || class >= checker.declaration_base + checker.declarations.len ||
                    checker.all_declarations[class].initializer >= 0) { return false; }
    let expressions = checker.expressions;
    var display = Diagnostics {};
    display.text.append("{ ");
    var field = literal.left;
    var size = 0;
    while field >= 0 {
        let entry .= expressions[field];
        if entry.alternate >= 0 || entry.left < 0 || entry.token.kind != TokenKind.Identifier { return false; }
        let index = ungroup(expressions, entry.left);
        let node .= expressions[index];
        if node.kind != ExpressionKind.Leaf { return false; }
        let types = literal_type(source, node.token);
        if types == TYPE_UNKNOWN && !undefined_guard(checker, source, checker.declarations[owner], expressions, index) { return false; }
        append_token(source, entry.token, display.text);
        display.text.append(": ");
        append_type(display, if types == TYPE_UNKNOWN { TYPE_UNDEFINED } else { types });
        display.text.append("; ");
        field = entry.right;
        size += 1;
    }
    display.text.push('}');
    var missing: Span[5] = default<Span[5]>();
    var count = 0;
    var shared = 0;
    var conflict = -1;
    var from = TYPE_UNKNOWN;
    var to = TYPE_UNKNOWN;
    var at = if instance { class + 1 } else { record.fields.start };
    let end = if instance { at + checker.all_declarations[class].class_member_count } else { record.fields.end };
    while at < end {
        let name = if instance { checker.all_declarations[at].name } else { checker.type_members[at].token };
        var optional = false;
        var expected = TYPE_UNKNOWN;
        if instance {
            let member .= checker.all_declarations[at];
            at += 1;
            if member.static_member { continue; }
            if member.computed_key >= 0 || member.function_declaration { return false; }
            optional = scan_spells(source, name.end, "?");
            expected = scalar_assertion_type(source, checker.type_members, Span { start: member.type_start, end: member.type_end });
        } else {
            let property .= checker.type_members[at];
            if property.kind != TypeSyntaxKind.ObjectProperty || property.end <= at { return false; }
            optional = property.optional;
            let item = assignment_field(checker, source, record, at);
            if item.array { return false; }
            expected = item.types;
            at = property.end;
        }
        if expected == TYPE_UNKNOWN || name.kind != TokenKind.Identifier { return false; }
        let value = object_literal_property(source, expressions, literal.left, object_member_name(source, name));
        if value < 0 {
            if !optional {
                if count < missing.len { missing[count] = Span { start: name.start, end: name.end }; }
                count += 1;
            }
            continue;
        }
        shared += 1;
        let types = literal_type(source, expressions[ungroup(expressions, value)].token);
        let actual = if types == TYPE_UNKNOWN { TYPE_UNDEFINED } else { types };
        if optional && checker.strict_null_checks && !checker.exact_optional_property_types &&
           (actual & TYPE_NULLISH) != 0 { expected |= TYPE_UNDEFINED; }
        if conflict < 0 && (actual & expected) == 0 && !assignable(actual, expected, checker.strict_null_checks) &&
           !assignable(expected, actual, checker.strict_null_checks) {
            conflict = name.start;
            from = actual;
            to = expected;
        }
    }
    if conflict < 0 && (count == 0 || size == shared) { return true; }
    var wanted = Diagnostics {};
    if !append_jsx_prop_annotation(checker, source, checker.declarations, target, false, wanted) { return false; }
    seek_diagnostic(checker, source, offset);
    let message = checker.diagnostics;
    report_unrelated_assertion(message, path, checker.position, TYPE_UNKNOWN, TYPE_UNKNOWN, display.text, wanted.text);
    checker.failed = true;
    if count > 0 {
        let shown = if count > 5 { 4 } else { count };
        report_missing_required_properties(message, path, checker.position, display.text, wanted.text, source,
                                           missing[..shown], count - shown, true);
    } else {
        message.text.append("  Types of property '");
        let key = scan(source, conflict);
        append_token(source, key, message.text);
        message.text.append("' are incompatible.\n    Type '");
        append_type(message, from);
        message.text.append("' is not comparable to type '");
        append_type(message, to);
        message.text.append("'.\n");
    }
    return true;
}

// Array's named members, excluding the common Object prototype.
fn array_member_count(libraries: i64, readonly: bool) -> i64 {
    var count = if readonly { 13 } else { 20 };
    if (libraries & LIB_ES2015_CORE) != 0 { count += if readonly { 2 } else { 4 }; }
    if (libraries & LIB_ITERABLE) != 0 { count += 4; }
    if (libraries & LIB_SYMBOL) != 0 { count += 1; }
    if (libraries & LIB_ARRAY_INCLUDES) != 0 { count += 1; }
    if (libraries & LIB_ARRAY_FLAT) != 0 { count += 2; }
    if (libraries & LIB_ARRAY_AT) != 0 { count += 1; }
    if (libraries & LIB_ARRAY_COPY) != 0 { count += 6; }
    return count;
}

fn append_missing_array_properties(checker: Checker&, message: Diagnostics&, actual: const u8[:],
                                    wanted: const u8[:], readonly: bool, nested: bool, length: bool = false,
                                    iterable: bool = false, missing_raw: bool = false) {
    message.text.append(if nested { "  Type '" } else { "TS2740: Type '" });
    message.text.append(actual);
    message.text.append("' is missing the following properties from type '");
    message.text.append(wanted);
    if missing_raw {
        message.text.append(if length { "': raw, concat, join, slice, and " } else { "': raw, length, concat, join, and " });
    } else if length {
        message.text.append(if readonly { "': concat, join, slice, indexOf, and " } else { "': pop, push, concat, join, and " });
    } else {
        message.text.append(if readonly { "': length, concat, join, slice, and " } else { "': length, pop, push, concat, and " });
    }
    let shared = (if length { 1 } else { 0 }) + (if iterable && (checker.libraries & LIB_ITERABLE) != 0 { 1 } else { 0 });
    let count = array_member_count(checker.libraries, readonly) + (if missing_raw { 1 } else { 0 });
    format(message.text, count - 4 - shared);
    message.text.append(" more.\n");
}

// A concrete subtype of the constraint is not an arbitrary instantiation of T.
// For an assertion, also require evidence that the reverse assignment fails.
fn named_constraint_source(checker: Checker&, source: const u8[:], owner: i64, target: i64,
                           input: Span, assertion: bool) -> bool {
    let nodes = checker.type_members;
    let bound = Span { start: target + 1, end: nodes[target].base_end };
    if !signature_atom(checker, input) || !signature_atom(checker, bound) ||
       assignment_type_parameter(checker, source, bound.start, bound.end) >= 0 { return false; }
    let actual = type_view_declaration(checker, source, TypeView { syntax: input, owner: owner });
    let base = type_view_declaration(checker, source, TypeView { syntax: bound, owner: owner });
    if actual < 0 || base < 0 { return false; }
    let supplied .= checker.declarations[actual];
    let required .= checker.declarations[base];
    if supplied.generic_count != 0 || required.generic_count != 0 { return false; }
    if supplied.class_declaration && required.class_declaration {
        let derived = checker.declaration_base + actual;
        let parent = checker.declaration_base + base;
        if actual == base { return !assertion; }
        if !derives_from_class(checker, derived, parent) { return false; }
        return !assertion || compare_class_fields(checker, source, parent, derived).count > 0;
    }
    if !supplied.interface_type || !required.interface_type { return false; }
    if actual == base { return !assertion; }
    let fields = declaration_type_shape(nodes, supplied);
    let end = interface_heritage_end(nodes, fields.start, fields.end);
    var index = fields.start;
    while index < end {
        let heritage = Span { start: index, end: nodes[index].end };
        if signature_atom(checker, heritage) &&
           type_view_declaration(checker, source, TypeView { syntax: heritage, owner: actual }) == base { break; }
        index = heritage.end;
    }
    if index == end { return false; }
    if !assertion { return true; }
    index = end;
    while index < fields.end {
        let field .= nodes[index];
        if field.kind == TypeSyntaxKind.ObjectProperty && !field.optional && field.token.kind == TokenKind.Identifier {
            let key = object_member_name(source, field.token);
            let presence, _ = object_property_presence(checker, source, checker.declarations, bound, key, 12);
            if presence == PropertyPresence.Missing && !object_prototype_property(key) { return true; }
        }
        index = field.end;
    }
    return false;
}

// A nullable structural bound accepts only the nullish constituents it
// explicitly includes. Do not infer this from an unresolved type parameter.
fn disjoint_structural_bound(checker: Checker&, source: const u8[:], constraint: Span, value: u8) -> bool {
    if !checker.strict_null_checks || (value != TYPE_NULL && value != TYPE_UNDEFINED) { return false; }
    let nodes = checker.type_members;
    var at = constraint.start;
    var structural = false;
    while at < constraint.end {
        let part .= nodes[at];
        if part.end <= at || part.end > constraint.end || part.intersection { return false; }
        let span = Span { start: at, end: part.end };
        if structural_target(checker, source, span) { structural = true; }
        else {
            if !signature_atom(checker, span) { return false; }
            let mask = primitive_type(source, part.token);
            if (mask & TYPE_NULLISH) == 0 || mask == value { return false; }
        }
        at = part.end;
    }
    return structural;
}

fn check_parameter_assertion(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                             operand: i64, left: u8, target: i64, offset: i64) {
    let nodes = checker.type_members;
    let index = ungroup(checker.expressions, operand);
    let value .= checker.expressions[index];
    if value.kind != ExpressionKind.Leaf && value.kind != ExpressionKind.TypeAssertion &&
       value.kind != ExpressionKind.Object { return; }
    let start, end, initializer = expression_annotation(checker, source, checker.declarations, checker.expressions, owner, index);
    let parameter = assignment_type_parameter(checker, source, start, end);
    let bound, related, simple = assignment_constraint(checker, source, target, parameter);
    if related || bound == "never" { return; }
    let constraint = Span { start: target + 1, end: nodes[target].base_end };
    if parameter < 0 && disjoint_structural_bound(checker, source, constraint, left) {
        let token = nodes[target].token;
        let name = source[token.start..token.end];
        seek_diagnostic(checker, source, offset);
        report_unrelated_assertion(checker.diagnostics, path, checker.position, left, TYPE_UNKNOWN, "", name);
        append_parameter_mismatch(checker.diagnostics, if left == TYPE_NULL { "null" } else { "undefined" }, name, "");
        checker.failed = true;
        return;
    }
    let primitive = scalar_assertion_type(source, nodes, constraint);
    if !simple && primitive == TYPE_UNKNOWN { return; }
    var actual = Diagnostics {};
    var compatible = false;
    if parameter >= 0 {
        let origin, matches, known = assignment_constraint(checker, source, parameter, target);
        if matches || origin == "never" { return; }
        let mask = scalar_assertion_type(source, nodes, Span { start: parameter + 1, end: nodes[parameter].base_end });
        if !known && mask == TYPE_UNKNOWN { return; }
        append_token(source, nodes[parameter].token, actual.text);
        compatible = bound == "unknown" || (origin.len > 0 && origin == bound) ||
                     (primitive != TYPE_UNKNOWN && mask != TYPE_UNKNOWN && assignable(mask, primitive, checker.strict_null_checks)) ||
                     (bound == "{}" && (origin == "object" || origin == "Date" ||
                        (mask != TYPE_UNKNOWN && (mask & TYPE_NULLISH) == 0))) ||
                     (bound == "object" && (origin == "Date" || origin == "{}"));
    } else if left == TYPE_UNKNOWN && value.kind == ExpressionKind.Leaf &&
              named_constraint_source(checker, source, owner, target, Span { start: start, end: end }, true) {
        append_token(source, nodes[start].token, actual.text);
        compatible = true;
    } else {
        if constraint.start >= constraint.end || bound == "unknown" { return; }
        if left != TYPE_UNKNOWN && left != TYPE_NEVER {
            if (left & primitive) != 0 || (!checker.strict_null_checks && (left & TYPE_NULLISH) != 0) { return; }
            if bound == "{}" {
                if left == TYPE_BOOLEAN { return; }
                compatible = (left & TYPE_NULLISH) == 0;
            } else if primitive == TYPE_UNKNOWN && bound != "object" && bound != "Date" { return; }
            append_type(actual, left);
        } else if index < checker.saved_facts.len && checker.saved_facts[index].fact.evolving_elements == TYPE_NEVER {
            if bound == "{}" { compatible = true; }
            else if primitive == TYPE_UNKNOWN && bound != "Date" { return; }
            actual.text.append("any[]");
        } else {
            let literal = if initializer >= 0 { initializer } else if value.kind == ExpressionKind.Leaf {
                prior_variable_initializer(checker, source, checker.expressions, owner, index, value.token.start, false)
            } else { index };
            if literal < 0 || start < end { return; }
            let object .= checker.expressions[ungroup(checker.expressions, literal)];
            if object.kind != ExpressionKind.Object || bound == "object" { return; }
            if object.left < 0 {
                if !checker.strict_null_checks || primitive == TYPE_UNKNOWN || (primitive & ~TYPE_NULLISH) != 0 { return; }
            } else if bound == "{}" { compatible = true; }
            else if primitive == TYPE_UNKNOWN && bound != "Date" { return; }
            if !append_closed_index_object(checker, source, checker.expressions, literal, false, actual, 6) { return; }
        }
    }
    let token = nodes[target].token;
    let name = source[token.start..token.end];
    var display = Diagnostics {};
    if compatible {
        if simple { display.text.append(bound); }
        else { append_type(display, primitive); }
    }
    seek_diagnostic(checker, source, offset);
    report_unrelated_assertion(checker.diagnostics, path, checker.position, left, TYPE_UNKNOWN, actual.text, name);
    append_parameter_mismatch(checker.diagnostics, actual.text, name, display.text);
    checker.failed = true;
}

fn append_tuple_length_difference(message: Diagnostics&, count: i64, required: i64, length: i64) {
    message.text.append("  Source has ");
    format(message.text, count);
    message.text.append(if count < required { " element(s) but target requires " } else { " element(s) but target allows only " });
    format(message.text, if count < required { required } else { length });
    message.text.append(".\n");
}

// A missing member rules out a cast only if the reverse comparison also fails.
fn tuple_class_difference(checker: Checker&, source: const u8[:], from: i64, to: i64, nested: bool,
                          detail: Diagnostics&) -> bool {
    let a, _ = class_annotation_origin(checker, source, from, from + 1);
    let b, _ = class_annotation_origin(checker, source, to, to + 1);
    let base = checker.declaration_base;
    let end = base + checker.declarations.len;
    if a < base || a >= end || b < base || b >= end { return false; }
    let first .= checker.all_declarations[a];
    let second .= checker.all_declarations[b];
    if !first.class_declaration || !second.class_declaration || first.generic_count > 0 || second.generic_count > 0 { return false; }
    let forward = compare_class_fields(checker, source, a, b);
    if forward.count == 0 && forward.incompatible < 0 { return true; }
    let reverse = compare_class_fields(checker, source, b, a);
    if reverse.count == 0 && reverse.incompatible < 0 { return true; }
    let left = source[first.name.start..first.name.end];
    let right = source[second.name.start..second.name.end];
    if forward.count > 0 {
        let shown = if forward.count > 5 { 4 } else { forward.count };
        report_missing_required_properties(detail, "", checker.position, left, right, source,
                                           forward.missing[..shown], forward.count - shown, true);
    } else {
        detail.text.append("  Type '");
        detail.text.append(left);
        detail.text.append("' is not comparable to type '");
        detail.text.append(right);
        detail.text.append("'.\n");
        if nested { detail.text.append("  "); }
        detail.text.append("    Types of property '");
        append_token(source, checker.all_declarations[forward.incompatible].name, detail.text);
        detail.text.append("' are incompatible.\n");
        if nested { detail.text.append("  "); }
        detail.text.append("      Type '");
        append_type(detail, forward.actual);
        detail.text.append("' is not comparable to type '");
        append_type(detail, forward.expected);
        detail.text.append("'.\n");
    }
    return true;
}

fn check_fixed_tuple_assertion(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                                index: i64, target: Span, offset: i64) {
    let expressions = checker.expressions;
    let first, last, _ = expression_annotation(checker, source, checker.declarations, expressions, owner, index);
    var span = Span { start: first, end: last };
    if first >= last {
        let prior, _ = asserted_tuple(checker, source, owner, index);
        span = prior;
    }
    if span.start >= span.end { return; }
    let members = checker.type_members;
    let head .= members[span.start];
    if head.kind != TypeSyntaxKind.Tuple || head.base_end != span.end || head.end != span.end { return; }
    let count = fixed_tuple_length(members, span);
    let length = fixed_tuple_length(members, target);
    if count < 0 || length < 0 { return; }
    var a = span.start + 1;
    var b = target.start + 1;
    var detail = Diagnostics {};
    var position = -1;
    var actual = TYPE_UNKNOWN;
    var expected = TYPE_UNKNOWN;
    for ordinal in max(count, length) {
        if (a < span.end && members[a].optional) || (b < target.end && members[b].optional) { return; }
        if count == length && position < 0 {
            if members[a].end != a + 2 || members[b].end != b + 2 { return; }
            let from = primitive_type(source, members[a + 1].token);
            let to = primitive_type(source, members[b + 1].token);
            if from == TYPE_UNKNOWN || to == TYPE_UNKNOWN {
                if !tuple_class_difference(checker, source, a + 1, b + 1, count > 1, detail) { return; }
                if detail.text.len > 0 { position = ordinal; }
            } else if !assignable(from, to, checker.strict_null_checks) && !assignable(to, from, checker.strict_null_checks) {
                position = ordinal;
                actual = from;
                expected = to;
            }
        }
        if a < span.end { a = members[a].end; }
        if b < target.end { b = members[b].end; }
    }
    if count == length && position < 0 { return; }
    var left = Diagnostics {};
    var right = Diagnostics {};
    if !append_tuple_diagnostic(checker, source, span, left) || !append_tuple_diagnostic(checker, source, target, right) { return; }
    seek_diagnostic(checker, source, offset);
    let message = checker.diagnostics;
    checker.failed = true;
    if spells(source, head.token, "readonly") && !spells(source, members[target.start].token, "readonly") {
        append_diagnostic_position(message, path, checker.position);
        message.text.append("TS4104: The type '");
        message.text.append(left.text);
        message.text.append("' is 'readonly' and cannot be assigned to the mutable type '");
        message.text.append(right.text);
        message.text.append("'.\n");
        return;
    }
    report_unrelated_assertion(message, path, checker.position, actual, expected, left.text, right.text);
    if count != length { append_tuple_length_difference(message, count, length, length); }
    else if detail.text.len > 0 {
        append_tuple_assertion_position(message, count, position);
        message.text.append(detail.text);
    }
    else { append_collection_assertion_difference(message, actual, expected, count, position); }
}

fn assertion_interface(checker: Checker&, source: const u8[:], owner: i64, at: i64) -> AssignmentRecord {
    let token = checker.type_members[at].token;
    let name = source[token.start..token.end];
    let record = annotated_record(checker, source, owner, at, at + 1);
    if record.interface_index < 0 || record.parameters.start != record.parameters.end ||
       other_named_interface(checker, name, checker.declarations[record.interface_index].name.start) {
        return AssignmentRecord {};
    }
    return record;
}

// An assertion can succeed in either direction. A missing source key rules out
// the reverse relation only if no constituent of the target supplies it.
fn check_interface_assertion(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                             index: i64, target: Span, expected: u8, offset: i64) {
    let nodes = checker.type_members;
    let primitive = signature_atom(checker, target) && primitive_type(source, nodes[target.start].token) == expected &&
                      (expected == TYPE_NUMBER || expected == TYPE_STRING || expected == TYPE_BOOLEAN);
    if !primitive && (expected != TYPE_UNKNOWN || nodes[target.start].kind != TypeSyntaxKind.Name) { return; }
    let actual = literal_reference_annotation(checker, source, owner, index);
    if !signature_atom(checker, actual) { return; }
    let record = assertion_interface(checker, source, owner, actual.start);
    if record.interface_index < 0 { return; }
    let token = nodes[actual.start].token;
    let label = source[token.start..token.end];
    var at = interface_heritage_end(nodes, record.fields.start, record.fields.end);
    var reverse_missing = false;
    while at < record.fields.end {
        let field .= nodes[at];
        if field.kind != TypeSyntaxKind.ObjectProperty || field.end <= at { return; }
        at = field.end;
        if field.optional || field.token.kind != TokenKind.Identifier { continue; }
        let name = object_member_name(source, field.token);
        if object_prototype_property(name) { continue; }
        if primitive {
            if contains_sorted_name(primitive_members(expected), name) { continue; }
            seek_diagnostic(checker, source, offset);
            report_unrelated_assertion(checker.diagnostics, path, checker.position, TYPE_UNKNOWN, expected, label);
            checker.failed = true;
            return;
        }
        let presence, _ = object_property_presence(checker, source, checker.declarations, target, name, 12);
        if presence == PropertyPresence.Missing { reverse_missing = true; break; }
    }
    if !reverse_missing { return; }
    var display = Diagnostics {};
    if !append_intersection_property_type(checker, source, checker.declarations, target, display) { return; }
    var missing: Span[5] = default<Span[5]>();
    var count = 0;
    var required = target.start;
    for i in target.start..target.end {
        let part .= nodes[i];
        if part.kind != TypeSyntaxKind.Name || part.end != i + 1 { return; }
        let wanted = assertion_interface(checker, source, owner, i);
        if wanted.interface_index < 0 { return; }
        if count > 0 { continue; }
        required = i;
        at = wanted.fields.start;
        while at < wanted.fields.end {
            let field .= nodes[at];
            if field.kind != TypeSyntaxKind.ObjectProperty || field.end <= at ||
               field.token.kind != TokenKind.Identifier { return; }
            at = field.end;
            if field.optional { continue; }
            let name = object_member_name(source, field.token);
            let presence, _ = object_property_presence(checker, source, checker.declarations, actual, name, 12);
            if presence == PropertyPresence.Unknown { return; }
            if presence != PropertyPresence.Missing { continue; }
            if count < missing.len { missing[count] = Span { start: field.token.start, end: field.token.end }; }
            count += 1;
        }
    }
    if count == 0 { return; }
    let part = nodes[required].token;
    let shown = if count > 5 { 4 } else { count };
    seek_diagnostic(checker, source, offset);
    report_unrelated_assertion(checker.diagnostics, path, checker.position, TYPE_UNKNOWN, TYPE_UNKNOWN, label, display.text);
    report_missing_required_properties(checker.diagnostics, path, checker.position, label, source[part.start..part.end],
                                       source, missing[..shown], count - shown, true);
    checker.failed = true;
}

struct InstantiatedSignatures {
    class_index: i64 = -1,
    callable: bool = false,
    call_first: bool = false,
}

// Follow aliases forwarding one type parameter to a zero-argument call
// or construct signature. Instantiating a value distributes over its
// intersection, so a query can contribute both kinds of signature.
recursive fn collect_instantiated_signatures(checker: Checker&, source: const u8[:], owner: i64,
                                             signatures: InstantiatedSignatures&, remaining: i64) -> bool {
    if remaining == 0 { return false; }
    let nodes = checker.type_members;
    let declaration .= checker.declarations[owner];
    let params = Span { start: declaration.generic_start, end: declaration.generic_end };
    if declaration.alias && (declaration.generic_count != 1 || params.start + 1 != params.end) { return false; }
    var at = declaration.type_start;
    if at >= declaration.type_end { return false; }
    while at < declaration.type_end {
        let index = at;
        let node .= nodes[index];
        at = node.end;
        if at <= index || node.base_end != at || node.keyof || (index > declaration.type_start && !node.intersection) { return false; }
        if declaration.alias {
            if node.arguments != 1 || type_parameter_index(source, nodes, params, Span { start: index + 1, end: at }) != 0 { return false; }
            if node.kind == TypeSyntaxKind.Generic {
                let nested = local_record_declaration(checker, source, Span { start: index, end: at }, owner);
                if nested < 0 || !checker.declarations[nested].alias ||
                   !collect_instantiated_signatures(checker, source, nested, signatures, remaining - 1) { return false; }
                continue;
            }
        } else if node.kind != TypeSyntaxKind.Query {
            let call = callable_annotation(checker, source, index, at);
            if signatures.callable || call.generic_count != 1 || call.generics.start + 1 != call.generics.end ||
               call.parameters.start != call.parameters.end || type_parameter_index(source, nodes, call.generics, call.returns) != 0 { return false; }
            signatures.callable = true;
            signatures.call_first = signatures.class_index < 0;
            continue;
        } else if at != index + 1 { return false; }
        if node.kind != TypeSyntaxKind.Query { return false; }
        let symbol = get(checker.symbols, source[node.token.start..node.token.end]);
        if symbol == null { return false; }
        let item .= checker.declarations[symbol];
        if !item.class_declaration && !item.function_declaration {
            if !declaration.alias || !spells(source, item.keyword, "const") ||
               !collect_instantiated_signatures(checker, source, symbol, signatures, remaining - 1) { return false; }
            continue;
        }
        if item.generic_count != 1 || item.generic_start + 1 != item.generic_end { return false; }
        if item.class_declaration {
            if signatures.class_index >= 0 || item.initializer >= 0 || item.abstract_start >= 0 { return false; }
            for &member in checker.declarations[symbol + 1..symbol + 1 + item.class_member_count] {
                if member.static_member || is_constructor(source, member) { return false; }
            }
            signatures.class_index = symbol;
        } else {
            if signatures.callable || item.parameter_start != item.parameter_end || item.async_function || item.generator ||
               type_parameter_index(source, nodes, Span { start: item.generic_start, end: item.generic_end },
                                    Span { start: item.type_start, end: item.type_end }) != 0 { return false; }
            signatures.callable = true;
            signatures.call_first = signatures.class_index < 0;
        }
    }
    return true;
}

fn append_instantiated_signatures(display: Diagnostics&, name: const u8[:], alias: const u8[:], types: u8,
                                   callable: bool, call_first: bool) {
    if alias.len > 0 { append_collection_type(display, alias, false, TYPE_UNKNOWN, types); return; }
    if callable && name.len > 0 && call_first {
        display.text.append("(() => ");
        append_type(display, types);
        display.text.append(") & ");
    }
    if name.len > 0 {
        display.text.append("{ new (): ");
        append_collection_type(display, name, false, TYPE_UNKNOWN, types);
        display.text.append("; prototype: ");
        display.text.append(name);
        display.text.append("<any>; }");
    }
    if callable && (name.len == 0 || !call_first) {
        if name.len > 0 { display.text.append(" & ("); }
        display.text.append("() => ");
        append_type(display, types);
        if name.len > 0 { display.text.push(')'); }
    }
}

fn append_instance_operand(checker: Checker&, source: const u8[:], origin: i64, input: Span, display: Diagnostics&) -> bool {
    let primitive = instance_primitive_argument(checker, source, input);
    if (primitive & (TYPE_STRING | TYPE_NUMBER | TYPE_BIGINT | TYPE_BOOLEAN)) != 0 {
        append_type(display, primitive);
        return true;
    }
    if input.start + 2 != input.end || checker.type_members[input.start].kind != TypeSyntaxKind.Generic { return false; }
    let nested, args = class_annotation_origin(checker, source, input.start, input.end);
    return nested == origin && assignment_class_label(checker, source, nested, args, display);
}

// An assertion has two independent checks. Its operand must overlap the
// asserted instance, and the destination receives the asserted type.
fn check_instance_conversion(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                             index: i64, target: Span, offset: i64, argument: bool, assertion: bool) -> bool {
    if target.start < 0 || target.start >= target.end { return false; }
    let head .= checker.type_members[target.start];
    if head.kind != TypeSyntaxKind.Generic || head.arguments != 1 || head.base_end != target.end { return false; }
    let origin, wanted = class_annotation_origin(checker, source, target.start, target.end);
    let local = origin - checker.declaration_base;
    if local < 0 || local >= checker.declarations.len { return false; }
    let class .= checker.declarations[local];
    if !class.class_declaration || class.generic_count != 1 || class.initializer >= 0 { return false; }
    let expressions = checker.expressions;
    let node .= expressions[index];
    var annotation = Span { start: 0, end: 0 };
    var initial = -1;
    if node.kind == ExpressionKind.TypeAssertion {
        annotation = Span { start: node.type_start, end: node.type_end };
    } else if node.kind == ExpressionKind.Leaf && node.token.kind == TokenKind.Identifier {
        annotation = literal_reference_annotation(checker, source, owner, index);
        if annotation.start >= annotation.end {
            initial = prior_variable_initializer(checker, source, expressions, owner, index, node.token.start, false);
        }
    } else if node.construct { initial = index; }
    var supplied = Span { start: 0, end: 0 };
    if initial >= 0 {
        let call .= expressions[ungroup(expressions, initial)];
        if !call.construct || call.type_arguments != 1 ||
           class_value_origin(checker, source, expressions, owner, call.left) != origin { return false; }
        supplied = Span { start: call.type_start, end: call.type_end };
    } else {
        if annotation.start < 0 || annotation.start >= annotation.end { return false; }
        let other, inputs = class_annotation_origin(checker, source, annotation.start, annotation.end);
        if other != origin { return false; }
        supplied = inputs;
    }
    // Two nested instances require a recursive comparison of their arguments.
    if supplied.start >= supplied.end || wanted.start >= wanted.end ||
       (supplied.start + 1 != supplied.end && wanted.start + 1 != wanted.end) ||
       !instance_exposes_parameter(checker, source, local) { return false; }
    var a = Diagnostics {};
    var b = Diagnostics {};
    if !append_instance_operand(checker, source, origin, supplied, a) ||
       !append_instance_operand(checker, source, origin, wanted, b) || a.text[..] == b.text[..] { return false; }
    var from = Diagnostics {};
    var to = Diagnostics {};
    append_token(source, class.name, from.text);
    append_token(source, class.name, to.text);
    from.text.push('<'); from.text.append(a.text); from.text.push('>');
    to.text.push('<'); to.text.append(b.text); to.text.push('>');
    if assertion {
        seek_diagnostic(checker, source, offset);
        report_unrelated_assertion(checker.diagnostics, path, checker.position, TYPE_UNKNOWN, TYPE_UNKNOWN, from.text, to.text);
        checker.failed = true;
    } else { report_assignment_difference(checker, source, path, offset, from.text, to.text, argument); }
    checker.diagnostics.text.append("  Type '");
    checker.diagnostics.text.append(a.text);
    checker.diagnostics.text.append(if assertion { "' is not comparable to type '" } else { "' is not assignable to type '" });
    checker.diagnostics.text.append(b.text);
    checker.diagnostics.text.append("'.\n");
    return true;
}

fn check_instantiation_assertion(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                                 index: i64, target: Span, offset: i64) {
    let nodes = checker.type_members;
    let head .= nodes[target.start];
    if head.arguments != 1 || head.base_end != target.end || head.keyof { return; }
    if check_instance_conversion(checker, source, path, owner, index, target, offset, false, true) { return; }
    let actual = literal_reference_annotation(checker, source, owner, index);
    if actual.start >= actual.end { return; }
    let input .= nodes[actual.start];
    if input.kind != TypeSyntaxKind.Generic || input.arguments != 1 || input.base_end != actual.end || input.keyof { return; }
    let alias = local_record_declaration(checker, source, target, owner);
    if alias < 0 || !checker.declarations[alias].alias || local_record_declaration(checker, source, actual, owner) != alias { return; }
    let from = instance_primitive_argument(checker, source, Span { start: actual.start + 1, end: actual.end });
    let to = instance_primitive_argument(checker, source, Span { start: target.start + 1, end: target.end });
    let primitives = TYPE_NUMBER | TYPE_STRING | TYPE_BOOLEAN | TYPE_BIGINT;
    if from == to || (from & primitives) == 0 || (to & primitives) == 0 { return; }
    var signatures = InstantiatedSignatures {};
    if !collect_instantiated_signatures(checker, source, alias, signatures, 8) { return; }
    let class = signatures.class_index;
    let construct = class >= 0 && !signatures.call_first && instance_exposes_parameter(checker, source, class);
    if !construct && !signatures.callable { return; }
    let name = if class >= 0 { object_member_name(source, checker.declarations[class].name) } else { "" };
    let declaration .= checker.declarations[alias];
    let label = if nodes[declaration.type_start].end < declaration.type_end { object_member_name(source, declaration.name) } else { "" };
    var supplied = Diagnostics {};
    var wanted = Diagnostics {};
    append_instantiated_signatures(supplied, name, label, from, signatures.callable, signatures.call_first);
    append_instantiated_signatures(wanted, name, label, to, signatures.callable, signatures.call_first);
    seek_diagnostic(checker, source, offset);
    let message = checker.diagnostics;
    report_unrelated_assertion(message, path, checker.position, TYPE_UNKNOWN, TYPE_UNKNOWN, supplied.text, wanted.text);
    var indent = "  ";
    if class >= 0 && signatures.callable {
        message.text.append("  Type '");
        message.text.append(supplied.text);
        message.text.append("' is not comparable to type '");
        append_instantiated_signatures(message, if construct { name } else { "" }, "", to, !construct, false);
        message.text.append("'.\n");
        indent = "    ";
    }
    if construct {
        message.text.append(indent);
        message.text.append("Type '");
        append_collection_type(message, name, false, TYPE_UNKNOWN, from);
        message.text.append("' is not comparable to type '");
        append_collection_type(message, name, false, TYPE_UNKNOWN, to);
        message.text.append("'.\n  ");
    }
    message.text.append(indent);
    message.text.append("Type '");
    append_type(message, from);
    message.text.append("' is not comparable to type '");
    append_type(message, to);
    message.text.append("'.\n");
    checker.failed = true;
}

// A dictionary can be asserted back to an instance with no required fields.
// For an empty derived class the missing index is reported on its base.
fn dictionary_instance_owner(checker: Checker&, source: const u8[:], origin: i64) -> i64 {
    var current = origin;
    var remaining = checker.class_heritage.count;
    var display = -1;
    while current >= checker.declaration_base && current < checker.declaration_base + checker.declarations.len && remaining > 0 {
        let class .= checker.all_declarations[current];
        if class.generic_count > 0 || class.anonymous { return -1; }
        let first = current + 1;
        for &field in checker.all_declarations[first..first + class.class_member_count] {
            if field.static_member || field.static_block || field.computed_key >= 0 { continue; }
            if display < 0 { display = current; }
            if is_constructor(source, field) {
                for &parameter in checker.parameters[field.parameter_start..field.parameter_end] {
                    if parameter.property && !parameter.optional { return display; }
                }
            } else if !scan_spells(source, field.name.end, "?") && !object_prototype_property(object_member_name(source, field.name)) {
                return display;
            }
        }
        let heritage = get(checker.class_heritage, current);
        if heritage == null { break; }
        current = heritage.base;
        remaining -= 1;
    }
    return -1;
}

fn check_dictionary_assertion(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                              index: i64, target: Span, offset: i64) -> bool {
    let nodes = checker.type_members;
    let head .= nodes[target.start];
    if head.keyof || head.end != target.end || head.base_end != target.end || target.start + 1 >= target.end { return false; }
    let first = target.start + 1;
    let field .= nodes[first];
    let record = builtin_record(checker, source, head);
    var key = TYPE_UNKNOWN;
    if record {
        if first + 2 != target.end || field.argument_end != first + 1 || !signature_atom(checker, Span { start: first, end: first + 1 }) {
            return false;
        }
        key = primitive_type(source, field.token);
    } else if head.kind == TypeSyntaxKind.Object && field.kind == TypeSyntaxKind.IndexSignature &&
              field.end == target.end && field.arguments == 1 && !field.invalid_index_parameter && field.base_end + 1 == field.end {
        key = broad_index_keys(source, nodes, first + 1, field.base_end);
    } else { return false; }
    if (key != TYPE_STRING && key != TYPE_NUMBER) || (key == TYPE_STRING && spells(source, nodes[target.end - 1].token, "any")) {
        return false;
    }
    let shape = class_receiver_shape(checker, source, checker.expressions, owner, index, false);
    if shape.origin < checker.declaration_base || shape.origin >= checker.declaration_base + checker.declarations.len ||
       checker.all_declarations[shape.origin].generic_count > 0 { return false; }
    let _, found, _ = class_index_signature(checker, source, shape.origin, shape.static, key, "", false);
    if found { return false; }
    let required = if shape.static { shape.origin } else { dictionary_instance_owner(checker, source, shape.origin) };
    if required < 0 { return false; }
    var wanted = Diagnostics {};
    if record {
        wanted.text.append("Record<");
        append_type(wanted, key);
        wanted.text.append(", ");
        if !append_signature_atom(checker, source, Span { start: first + 1, end: target.end }, wanted) { return false; }
        wanted.text.push('>');
    } else if !append_index_target(checker, source, field, key, wanted) { return false; }
    var actual = Diagnostics {};
    if shape.static { actual.text.append("typeof "); }
    actual.text.append(class_display_name(checker, shape.origin));
    seek_diagnostic(checker, source, offset);
    report_unrelated_assertion(checker.diagnostics, path, checker.position, TYPE_UNKNOWN, TYPE_UNKNOWN, actual.text, wanted.text);
    append_missing_assignment_index(checker.diagnostics, key, if shape.static { actual.text[..] } else { class_display_name(checker, required) });
    checker.failed = true;
    return true;
}

// The subclass must also fail the reverse comparison. An unused parameter
// or one specialized to a subtype still permits a downcast.
fn incompatible_base_argument(checker: Checker&, source: const u8[:], owner: i64, specialized: Span, original: Span) -> bool {
    if !signature_atom(checker, specialized) || !signature_atom(checker, original) { return false; }
    let a = instance_primitive_argument(checker, source, specialized);
    let b = instance_primitive_argument(checker, source, original);
    let primitives = TYPE_NUMBER | TYPE_STRING | TYPE_BOOLEAN | TYPE_BIGINT;
    if (a & primitives) != 0 && (b & primitives) != 0 { return a != b; }
    let wanted = assertion_interface(checker, source, owner, original.start);
    if wanted.interface_index < 0 { return false; }
    let nodes = checker.type_members;
    var at = interface_heritage_end(nodes, wanted.fields.start, wanted.fields.end);
    while at < wanted.fields.end {
        let field .= nodes[at];
        if field.end <= at || field.kind != TypeSyntaxKind.ObjectProperty { return false; }
        at = field.end;
        if field.optional || field.token.kind != TokenKind.Identifier { continue; }
        let name = object_member_name(source, field.token);
        if object_prototype_property(name) { continue; }
        let presence, _ = object_property_presence(checker, source, checker.declarations, specialized, name, 12);
        if presence == PropertyPresence.Missing { return true; }
    }
    return false;
}

fn check_subclass_assertion(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                            index: i64, target: Span, offset: i64) -> bool {
    if !signature_atom(checker, target) { return false; }
    let annotation = literal_reference_annotation(checker, source, owner, index);
    if annotation.start >= annotation.end || checker.type_members[annotation.start].kind != TypeSyntaxKind.Generic {
        return false;
    }
    let base, args = class_annotation_origin(checker, source, annotation.start, annotation.end);
    let derived, _ = class_annotation_origin(checker, source, target.start, target.end);
    let first = checker.declaration_base;
    let end = first + checker.declarations.len;
    if base < first || base >= end || derived < first || derived >= end { return false; }
    let parent .= checker.all_declarations[base];
    let child .= checker.all_declarations[derived];
    if !parent.class_declaration || !child.class_declaration || parent.generic_count != 1 || parent.initializer >= 0 ||
       child.generic_count != 0 || child.initializer < 0 || direct_class_base(checker, derived, false) != base ||
       contains(checker.augmentation_heads, base) || contains(checker.augmentation_heads, derived) { return false; }
    let reference .= checker.expressions[ungroup(checker.expressions, child.initializer)];
    let specialized = Span { start: reference.type_start, end: reference.type_end };
    if reference.kind != ExpressionKind.Leaf || !incompatible_base_argument(checker, source, owner, specialized, args) {
        return false;
    }
    let generic = Span { start: parent.generic_start, end: parent.generic_end };
    var exposed = false;
    for &member in checker.all_declarations[base + 1..base + 1 + parent.class_member_count] {
        if member.static_member || member.static_block || member.function_declaration { continue; }
        if type_parameter_index(source, checker.type_members, generic,
                                Span { start: member.type_start, end: member.type_end }) == 0 { exposed = true; break; }
    }
    if !exposed { return false; }
    var missing: Span[5] = default<Span[5]>();
    var count = 0;
    for &member in checker.all_declarations[derived + 1..derived + 1 + child.class_member_count] {
        if member.static_member || member.static_block { continue; }
        if member.computed_key >= 0 || member.name.kind != TokenKind.Identifier || is_constructor(source, member) { return false; }
        let name = object_member_name(source, member.name);
        if lookup_class_member_key(checker, source, base, false, name, SymbolSource.None) >= 0 { return false; }
        if scan_spells(source, member.name.end, "?") || object_prototype_property(name) { continue; }
        if count < missing.len { missing[count] = Span { start: member.name.start, end: member.name.end }; }
        count += 1;
    }
    if count == 0 { return false; }
    var from = Diagnostics {};
    if !assignment_class_label(checker, source, base, args, from) { return false; }
    let to = object_member_name(source, child.name);
    let shown = if count > 5 { 4 } else { count };
    seek_diagnostic(checker, source, offset);
    report_unrelated_assertion(checker.diagnostics, path, checker.position, TYPE_UNKNOWN, TYPE_UNKNOWN, from.text, to);
    report_missing_required_properties(checker.diagnostics, path, checker.position, from.text, to,
                                       source, missing[..shown], count - shown, true);
    checker.failed = true;
    return true;
}

fn check_value_assertion(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                         operand: i64, left: u8, target: Span, offset: i64) {
    if target.start >= target.end || left == TYPE_NEVER { return; }
    let expressions = checker.expressions;
    let index = ungroup(expressions, operand);
    let node .= expressions[index];
    let members = checker.type_members;
    let head .= members[target.start];
    if checker.has_class_binding && left == TYPE_UNKNOWN && (node.construct || node.kind == ExpressionKind.Leaf) &&
       check_dictionary_assertion(checker, source, path, owner, index, target, offset) { return; }
    if head.kind == TypeSyntaxKind.Tuple && head.base_end == target.end && head.end == target.end &&
       (node.kind == ExpressionKind.Leaf || node.kind == ExpressionKind.TypeAssertion) {
        check_fixed_tuple_assertion(checker, source, path, owner, index, target, offset);
        return;
    }
    let object = target.start + 1 == target.end && spells(source, head.token, "object");
    let expected = scalar_assertion_type(source, members, target);
    if left == TYPE_UNKNOWN && node.kind == ExpressionKind.Leaf && node.token.kind == TokenKind.Identifier {
        if checker.has_class_binding && check_subclass_assertion(checker, source, path, owner, index, target, offset) { return; }
        if head.kind == TypeSyntaxKind.Generic { check_instantiation_assertion(checker, source, path, owner, index, target, offset); }
        check_interface_assertion(checker, source, path, owner, index, target, expected, offset);
    }
    let array = assignment_array_type(checker, source, target.start, target.end);
    if !array.array && !object && expected == TYPE_UNKNOWN { return; }
    if !checker.strict_null_checks && ((expected & TYPE_NULLISH) != 0 || (left & TYPE_NULLISH) != 0) { return; }
    if left != TYPE_UNKNOWN && ((left & expected) != 0 ||
       ((left | expected) & (TYPE_VOID | TYPE_UNDEFINED)) == (TYPE_VOID | TYPE_UNDEFINED)) { return; }
    var start, end, initializer = expression_annotation(checker, source, checker.declarations, expressions, owner, index);
    if start == end && initializer < 0 && node.kind == ExpressionKind.Leaf && left != TYPE_UNKNOWN {
        initializer = prior_variable_initializer(checker, source, expressions, owner, index, node.token.start, false);
    }
    let first = if node.kind == ExpressionKind.Leaf && initializer >= 0 { ungroup(expressions, initializer) } else { index };
    let value .= expressions[first];
    var supplied = AssignmentArray { types: left };
    if left == TYPE_UNKNOWN {
        if object || node.kind == ExpressionKind.Array && array.array { return; }
        if start < end && node.kind != ExpressionKind.Arrow {
            supplied = assignment_array_type(checker, source, start, end);
        } else if value.kind == ExpressionKind.Array {
            let literal = literal_assignment_field(checker, source, first);
            supplied = AssignmentArray { types: literal.types, array: literal.array };
        }
        if supplied.array && (supplied.types == TYPE_UNKNOWN || (array.array && (supplied.types & array.types) != 0)) { return; }
    } else if start < end {
        if scalar_assertion_type(source, members, Span { start, end }) == TYPE_UNKNOWN { return; }
    } else if value.kind == ExpressionKind.Leaf {
        if literal_type(source, value.token) != left { return; }
    } else if value.kind != ExpressionKind.Binary && value.kind != ExpressionKind.Call && value.kind != ExpressionKind.TypeAssertion &&
              value.kind != ExpressionKind.Conditional && value.kind != ExpressionKind.ConstAssertion &&
              value.kind != ExpressionKind.Template && value.kind != ExpressionKind.Unary { return; }
    var actual = Diagnostics {};
    if supplied.array {
        append_assignment_array(checker, source, actual, supplied);
    } else if left != TYPE_UNKNOWN {
        append_type(actual, left);
    } else if value.kind == ExpressionKind.Object && start == end {
        if (value.left < 0 && (array.array || (expected & ~(TYPE_NULLISH | TYPE_VOID)) != 0)) ||
           !append_closed_index_object(checker, source, expressions, first, false, actual, 6) { return; }
        if array.array {
            var property = value.left;
            while property >= 0 {
                let entry .= expressions[property];
                if contains_sorted_name(ARRAY_MEMBERS, object_member_name(source, entry.token)) { return; }
                property = entry.right;
            }
        }
    } else if (value.kind != ExpressionKind.Leaf && value.kind != ExpressionKind.Arrow) ||
              !append_function_value(checker, source, owner, first, actual) { return; }
    var wanted = Diagnostics {};
    if array.array { append_assignment_array(checker, source, wanted, array); }
    else if object { wanted.text.append("object"); }
    else if target.end == target.start + 1 && primitive_type(source, head.token) == TYPE_UNKNOWN {
        if !append_assignment_literal(source, head.token, wanted) { return; }
    } else { append_type(wanted, expected); }
    seek_diagnostic(checker, source, offset);
    let message = checker.diagnostics;
    report_unrelated_assertion(message, path, checker.position, left, expected, actual.text, wanted.text);
    if supplied.array && array.array {
        message.text.append("  Type '");
        append_type(message, supplied.types);
        message.text.append("' is not comparable to type '");
        append_type(message, array.types);
        message.text.append("'.\n");
    } else if array.array && value.kind == ExpressionKind.Object {
        append_missing_array_properties(checker, message, actual.text, wanted.text, array.frozen, true);
    } else if left != TYPE_UNKNOWN && (left & (left - 1)) != 0 {
        let order: u8[7] = [TYPE_BOOLEAN, TYPE_BIGINT, TYPE_NUMBER, TYPE_STRING, TYPE_VOID, TYPE_NULL, TYPE_UNDEFINED];
        message.text.append("  Type '");
        for part in order {
            if (left & part) == 0 { continue; }
            if part == TYPE_BOOLEAN && ((expected & TYPE_NULLISH) != 0 || literal_type(source, head.token) != TYPE_UNKNOWN) {
                message.text.append("true");
            } else { append_type(message, part); }
            break;
        }
        message.text.append("' is not comparable to type '");
        message.text.append(wanted.text);
        message.text.append("'.\n");
    }
    checker.failed = true;
}

// Compare a fresh singleton record before widening array element types.
// Multiple elements can supply a common type that permits the assertion.
fn check_single_record_array_assertion(checker: Checker&, source: const u8[:], path: const u8[:],
                                       owner: i64, literal: const Expression&, annotation: Span) {
    if literal.left < 0 { return; }
    let expressions = checker.expressions;
    let item .= expressions[literal.left];
    if item.left < 0 || item.right >= 0 || spells(source, item.token, "...") { return; }
    let value .= expressions[ungroup(expressions, item.left)];
    if value.kind != ExpressionKind.Object || value.left < 0 || value.object_spread { return; }
    let element = array_element_annotation(checker, source, annotation.start, annotation.end);
    if element.start >= element.end { return; }
    let members = checker.type_members;
    let record .= members[element.start];
    if record.kind != TypeSyntaxKind.Object || record.keyof || record.base_end != element.end { return; }
    var field = element.start + 1;
    while field < element.end {
        let target .= members[field];
        if target.kind != TypeSyntaxKind.ObjectProperty || target.optional || target.end <= field ||
           target.token.kind != TokenKind.Identifier ||
           scalar_assertion_type(source, members, Span { start: field + 1, end: target.end }) == TYPE_UNKNOWN { return; }
        field = target.end;
    }
    var entry = value.left;
    var excess = -1;
    while entry >= 0 {
        let property .= expressions[entry];
        if property.left < 0 || property.alternate >= 0 || property.token.kind != TokenKind.Identifier { return; }
        let leaf .= expressions[ungroup(expressions, property.left)];
        if leaf.kind != ExpressionKind.Leaf { return; }
        let actual = literal_type(source, leaf.token);
        if actual == TYPE_UNKNOWN { return; }
        let name = object_member_name(source, property.token);
        let start, end = own_property_annotation(checker, source, name, element.start + 1, element.end);
        if start >= end {
            if excess < 0 { excess = entry; }
        } else if !assignable(actual, scalar_assertion_type(source, members, Span { start: start, end: end }),
                              checker.strict_null_checks) { return; }
        entry = property.right;
    }
    if excess >= 0 {
        check_excess_property(checker, source, path, owner, element, expressions[excess].token);
    }
}

fn check_collection_assertion(checker: Checker&, source: const u8[:], path: const u8[:],
                              literal: const Expression&, annotation: Span, offset: i64) {
    let span = contextual_array_type_span(checker, source, annotation.start, annotation.end);
    if span.start >= span.end || literal.left < 0 { return; }
    let members = checker.type_members;
    let head .= members[span.start];
    let tuple = head.kind == TypeSyntaxKind.Tuple && head.base_end == span.end;
    var left = Diagnostics {};
    var right = Diagnostics {};
    var expected = TYPE_UNKNOWN;
    var actual = TYPE_UNKNOWN;
    var position = -1;
    var count = 0;
    if tuple {
        if !append_simple_tuple_type(checker, source, span, right.text) { return; }
        left.text.push('[');
    } else {
        let array = resolved_array_annotation_shape(checker, source, checker.declarations, span, false);
        if array.types == TYPE_UNKNOWN || array.types == TYPE_NEVER { return; }
        expected = array.types;
        if array.kind == InferenceShapeKind.ReadonlyArray { right.text.append("readonly "); }
        append_type(right, expected);
        right.text.append("[]");
    }
    var item = literal.left;
    var at = span.start + 1;
    while item >= 0 {
        let entry .= checker.expressions[item];
        if entry.left < 0 || spells(source, entry.token, "...") { return; }
        let value .= checker.expressions[ungroup(checker.expressions, entry.left)];
        if value.kind != ExpressionKind.Leaf { return; }
        let types = literal_type(source, value.token);
        if types == TYPE_UNKNOWN || (!checker.strict_null_checks && (types & TYPE_NULLISH) != 0) { return; }
        if tuple {
            if at >= span.end { return; }
            if count > 0 { left.text.append(", "); }
            append_type(left, types);
            let target = primitive_type(source, members[at + 1].token);
            if position < 0 && !assignable(types, target) && !assignable(target, types) {
                actual = types;
                expected = target;
                position = count;
            }
            at = members[at].end;
        } else { actual |= types; }
        item = entry.right;
        count += 1;
    }
    if tuple {
        if position < 0 || at != span.end { return; }
        left.text.push(']');
    } else {
        if (actual & expected) != 0 { return; }
        let union = (actual & (actual - 1)) != 0;
        if union { left.text.push('('); }
        append_type(left, actual);
        if union { left.text.push(')'); }
        left.text.append("[]");
    }
    seek_diagnostic(checker, source, offset);
    let message .= checker.diagnostics;
    report_unrelated_assertion(message, path, checker.position, actual, expected, left.text, right.text);
    append_collection_assertion_difference(message, actual, expected, count, position);
    checker.failed = true;
}

fn append_tuple_assertion_position(message: Diagnostics&, count: i64, position: i64) {
    if position >= 0 && count > 1 {
        message.text.append("  Type at position ");
        format(message.text, position);
        message.text.append(" in source is not compatible with type at position ");
        format(message.text, position);
        message.text.append(" in target.\n  ");
    }
}

fn append_collection_assertion_difference(message: Diagnostics&, actual: u8, expected: u8, count: i64, position: i64) {
    append_tuple_assertion_position(message, count, position);
    message.text.append("  Type '");
    append_type(message, actual);
    message.text.append("' is not comparable to type '");
    append_type(message, expected);
    message.text.append("'.\n");
    if (actual & (actual - 1)) != 0 {
        let order: u8[6] = [TYPE_UNDEFINED, TYPE_NULL, TYPE_BOOLEAN, TYPE_BIGINT, TYPE_NUMBER, TYPE_STRING];
        message.text.append("    Type '");
        for member in order {
            if (actual & member) != 0 { append_type(message, member); break; }
        }
        message.text.append("' is not comparable to type '");
        append_type(message, expected);
        message.text.append("'.\n");
    }
}

// Structural types have no primitive mask. Only reject nullish values when
// the outer type is known, since an alias can itself include null or undefined.
// A reference with the wrong argument count is an error type. Its outer
// container, if any, still has a structure to check against the input.
fn invalid_assignment_arity(checker: Checker&, source: const u8[:], span: Span) -> bool {
    if span.start < 0 || span.start >= span.end { return false; }
    let node .= checker.type_members[span.start];
    if node.base_end != span.end || node.keyof { return false; }
    if invalid_local_type_arity(checker, source, span.start, span.end) { return true; }
    if node.kind != TypeSyntaxKind.Name && node.kind != TypeSyntaxKind.Generic { return false; }
    let name = source[node.token.start..node.token.end];
    if !unshadowed_standard_type(checker, source, node.token) || global_binding(checker, name).has_type { return false; }
    let minimum, maximum, _ = standard_type_arity(name);
    return maximum >= 0 && (node.arguments < minimum || node.arguments > maximum);
}

// A nullish assertion against T & Map<K> retains the outer alias in
// the headline. The comparison detail names the substituted first type.
fn check_mapped_intersection_assertion(checker: Checker&, source: const u8[:], path: const u8[:],
                                       owner: i64, syntax: Span, value: u8, offset: i64) -> bool {
    let nodes = checker.type_members;
    var body = syntax;
    while body.start < body.end && nodes[body.start].kind == TypeSyntaxKind.Group &&
          nodes[body.start].base_end == body.end && !nodes[body.start].keyof { body.start += 1; }
    if body.start >= body.end { return false; }
    let head .= nodes[body.start];
    var base = Span { start: body.start, end: head.end };
    let wrapped = head.kind == TypeSyntaxKind.Generic && head.base_end == body.end && head.arguments == 1;
    if wrapped {
        let target = generic_callable_target(checker, source, body);
        if target < 0 { return false; }
        let alias .= checker.declarations[target];
        if !alias.alias || alias.interface_type || alias.generic_count != 1 { return false; }
        base = Span { start: body.start + 1, end: body.end };
        body = contextual_type_span(checker, source, alias.type_start, alias.type_end);
        if body.start >= body.end || nodes[body.start].kind != TypeSyntaxKind.Name ||
           nodes[body.start].end != body.start + 1 || nodes[body.start].keyof ||
           !spells(source, nodes[body.start].token, object_member_name(source, nodes[alias.generic_start].token)) { return false; }
    }
    let right = nodes[body.start].end;
    if right <= body.start || right + 2 != body.end || !nodes[right].intersection ||
       nodes[right].kind != TypeSyntaxKind.Generic || nodes[right].keyof ||
       nodes[right].base_end != body.end || nodes[right + 1].token.kind != TokenKind.String { return false; }
    let target = generic_callable_target(checker, source, Span { start: right, end: body.end });
    if target < 0 { return false; }
    let map .= checker.declarations[target];
    if !map.alias || map.interface_type || map.generic_count != 1 { return false; }
    let mapped = contextual_type_span(checker, source, map.type_start, map.type_end);
    if mapped.start + 3 >= mapped.end || nodes[mapped.start].kind != TypeSyntaxKind.Mapped ||
       nodes[mapped.start].base_end != mapped.end || nodes[mapped.start + 2].keyof ||
       !spells(source, nodes[mapped.start + 2].token, object_member_name(source, nodes[map.generic_start].token)) { return false; }
    if base.start >= base.end || nodes[base.start].base_end != base.end || nodes[base.start].keyof { return false; }
    let input .= nodes[base.start];
    let empty = (input.kind == TypeSyntaxKind.Object && base.start + 1 == base.end) ||
                (input.kind == TypeSyntaxKind.Name && spells(source, input.token, "unknown"));
    var detail = Diagnostics {};
    if !empty {
        let primitive = primitive_type(source, input.token);
        if primitive != TYPE_NUMBER && primitive != TYPE_STRING && primitive != TYPE_BOOLEAN {
            if !structural_target(checker, source, base) { return false; }
            // A conflicting discriminant can reduce the intersection to never.
            let first, last = property_annotation_named(checker, source, checker.declarations,
                object_member_name(source, nodes[right + 1].token), base.start, base.end);
            if first < last { return false; }
        }
        if !append_jsx_prop_annotation(checker, source, checker.declarations, base, false, detail) { return false; }
    }
    var display = Diagnostics {};
    if wrapped && !empty {
        append_token(source, head.token, display.text);
        display.text.push('<');
        display.text.append(detail.text);
    } else {
        if !empty {
            display.text.append(detail.text);
            display.text.append(" & ");
        }
        append_token(source, nodes[right].token, display.text);
        display.text.push('<');
        if !append_assignment_literal(source, nodes[right + 1].token, display) { return false; }
    }
    display.text.push('>');
    seek_diagnostic(checker, source, offset);
    report_unrelated_assertion(checker.diagnostics, path, checker.position, value, TYPE_UNKNOWN, "", display.text);
    if !empty {
        checker.diagnostics.text.append("  Type '");
        append_type(checker.diagnostics, value);
        checker.diagnostics.text.append("' is not comparable to type '");
        checker.diagnostics.text.append(detail.text);
        checker.diagnostics.text.append("'.\n");
    }
    checker.failed = true;
    return true;
}

fn structural_target(checker: Checker&, source: const u8[:], span: Span) -> bool {
    let syntax .= checker.type_members[span.start];
    if syntax.end != span.end || syntax.keyof || syntax.intersection { return false; }
    if syntax.base_end < span.end { return checker.type_members[span.end - 1].kind == TypeSyntaxKind.ArraySuffix; }
    if syntax.kind == TypeSyntaxKind.Object || syntax.kind == TypeSyntaxKind.Tuple ||
       syntax.kind == TypeSyntaxKind.Function || syntax.kind == TypeSyntaxKind.GenericFunction { return true; }
    if syntax.kind != TypeSyntaxKind.Name && syntax.kind != TypeSyntaxKind.Generic &&
       syntax.kind != TypeSyntaxKind.Qualified { return false; }
    if invalid_assignment_arity(checker, source, span) { return false; }
    let name = source[syntax.token.start..syntax.token.end];
    if declared_type_parameter(checker, source, name) || local_type_alias(checker, name, syntax.token.start) >= 0 ||
       contains(checker.imports, name) { return false; }
    let target = local_record_declaration(checker, source, span, checker.type_owner);
    if target >= 0 {
        let declaration .= checker.declarations[target];
        if declaration.interface_type || declaration.class_declaration { return true; }
        if !declaration.alias || declaration.type_start >= declaration.type_end { return false; }
        let body .= checker.type_members[declaration.type_start];
        return body.end == declaration.type_end && body.base_end == body.end && !body.keyof &&
               (body.kind == TypeSyntaxKind.Object || body.kind == TypeSyntaxKind.Tuple || body.kind == TypeSyntaxKind.Function);
    }
    if syntax.kind == TypeSyntaxKind.Generic {
        return (name == "Array" || name == "ReadonlyArray" || name == "Promise" || name == "PromiseLike" ||
                name == "Map" || name == "Set" || name == "Record") && standard_type(checker.libraries, name);
    }
    return name == "object" || ((name == "Date" || name == "RegExp" || name == "Error" || name == "Function" ||
           name == "Object" || name == "String" || name == "Number" || name == "Boolean") &&
           standard_type(checker.libraries, name));
}

fn append_nullish_library_target(checker: Checker&, source: const u8[:], syntax: Span, value: u8,
                                 display: Diagnostics&) -> bool {
    let nodes = checker.type_members;
    let first = syntax.start;
    if first >= syntax.end { return false; }
    var library = -1;
    var nullable = TYPE_UNKNOWN;
    // Keep a single library type and its nullish constituents. A second
    // distinct object type requires full union ordering and reduction.
    for at in first..syntax.end {
        let part .= nodes[at];
        let span = Span { start: at, end: at + 1 };
        if part.intersection || !signature_atom(checker, span) { return false; }
        let primitive = primitive_type(source, part.token);
        if primitive == TYPE_NEVER { continue; }
        if (primitive & TYPE_NULLISH) != 0 { nullable |= primitive; continue; }
        if !unshadowed_standard_type(checker, source, part.token) || !structural_target(checker, source, span) ||
           (library >= 0 && !spells(source, part.token, object_member_name(source, nodes[library].token))) { return false; }
        library = at;
    }
    if library < 0 || (nullable & value) != 0 { return false; }
    append_token(source, nodes[library].token, display.text);
    if nullable != TYPE_UNKNOWN { display.text.append(" | "); append_type(display, nullable); }
    return true;
}

fn append_assertion_target(checker: Checker&, source: const u8[:], owner: i64, syntax: Span, display: Diagnostics&) -> bool {
    let node .= checker.type_members[syntax.start];
    if node.base_end != syntax.end || (node.kind != TypeSyntaxKind.Name && node.kind != TypeSyntaxKind.Generic &&
                                      node.kind != TypeSyntaxKind.Qualified) { return false; }
    let view = TypeView { syntax: syntax, owner: owner };
    let local = type_view_declaration(checker, source, view);
    if local < 0 { return false; }
    let declaration .= checker.declarations[local];
    if node.kind != TypeSyntaxKind.Qualified && node.arguments >= declaration.generic_count { return false; }
    var bindings: TypeViewBinding[>..<] = [];
    let bound = bind_type_view(checker, view, local, bindings);
    let saved = display.text.len;
    append_token(source, declaration.name, display.text);
    for ordinal in declaration.generic_count {
        let value = bindings[bound.bindings.start + ordinal].value;
        let argument = if ordinal < node.arguments { value } else { resolve_type_view(checker, source, value, bindings) };
        display.text.append(if ordinal == 0 { "<" } else { ", " });
        // Earlier parameters have already been substituted. A parameter still
        // referenced in a default is a self or forward reference (TS2744).
        let parameters = Span { start: declaration.generic_start, end: declaration.generic_end };
        if argument.syntax.start >= parameters.start && argument.syntax.end <= parameters.end &&
           type_parameter_index(source, checker.type_members, parameters, argument.syntax) >= 0 {
            display.text.append("any");
            continue;
        }
        if argument.syntax.start + 1 == argument.syntax.end &&
           checker.type_members[argument.syntax.start].kind == TypeSyntaxKind.Object {
            display.text.append("{}");
            continue;
        }
        if !append_assignment_reference(checker, source, argument, display) {
            display.text.resize(saved);
            return false;
        }
    }
    if declaration.generic_count > 0 { display.text.push('>'); }
    return true;
}

// Diagnostics for a local nominal type use the declaration's name, even
// when the annotation qualified it through a namespace.
recursive fn append_assignment_reference(checker: Checker&, source: const u8[:], view: TypeView,
                                         display: Diagnostics&, depth: i64 = 20) -> bool {
    let span = view.syntax;
    if span.start >= span.end || depth == 0 { return false; }
    if append_signature_atom(checker, source, span, display) { return true; }
    let node .= checker.type_members[span.start];
    if node.kind == TypeSyntaxKind.Name && node.end == span.end && node.base_end == span.start + 1 &&
       node.base_end < node.end && !node.keyof && !node.intersection {
        for suffix in checker.type_members[node.base_end..node.end] {
            if suffix.kind != TypeSyntaxKind.ArraySuffix { return false; }
        }
        append_token(source, node.token, display.text);
        for _ in node.end - node.base_end { display.text.append("[]"); }
        return true;
    }
    if node.end != span.end || node.keyof || node.intersection ||
       (node.kind != TypeSyntaxKind.Generic && node.kind != TypeSyntaxKind.Qualified) { return false; }
    let target = type_view_declaration(checker, source, view);
    if target < 0 { return false; }
    let declaration .= checker.declarations[target];
    if !declaration.class_declaration && !declaration.interface_type { return false; }
    let saved = display.text.len;
    append_token(source, declaration.name, display.text);
    for ordinal in node.arguments {
        display.text.append(if ordinal == 0 { "<" } else { ", " });
        if !append_assignment_reference(checker, source, type_argument_view(checker, view, ordinal), display, depth - 1) {
            display.text.resize(saved);
            return false;
        }
    }
    if node.arguments > 0 { display.text.push('>'); }
    for suffix in checker.type_members[node.base_end..node.end] {
        if suffix.kind != TypeSyntaxKind.ArraySuffix { display.text.resize(saved); return false; }
        display.text.append("[]");
    }
    return true;
}

fn tuple_assignment_initializer(expressions: const Expression[:], initial: i64, right: i64) -> bool {
    if initial < 0 { return false; }
    let value .= expressions[ungroup(expressions, initial)];
    return value.kind == ExpressionKind.Assignment && value.right == right;
}

fn check_tuple_widening(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                        right: i64, first: i64) {
    let expressions = checker.expressions;
    let declaration .= checker.declarations[owner];
    var item = first;
    var nullish = false;
    while item >= 0 {
        let entry .= expressions[item];
        if entry.left < 0 { return; }
        let index = ungroup(expressions, entry.left);
        if spells(source, expressions[index].token, "undefined") {
            if !undefined_guard(checker, source, declaration, expressions, index) { return; }
            nullish = true;
        } else if spells(source, expressions[index].token, "null") { nullish = true; }
        item = entry.right;
    }
    if !nullish { return; }
    var name = declaration.name;
    if !declaration.binding_leaf && declaration.type_start == declaration.type_end &&
       tuple_assignment_initializer(expressions, declaration.initializer, right) {
        if !spells(source, declaration.keyword, "var") && !spells(source, declaration.keyword, "let") &&
           !spells(source, declaration.keyword, "const") { return; }
    } else {
        var found = false;
        for index in declaration.local_start..declaration.local_end {
            let local .= checker.locals[index];
            if local.type_start == local.type_end && local.binding_root < 0 &&
               tuple_assignment_initializer(expressions, local.initializer, right) {
                name = local.name;
                found = true;
                break;
            }
        }
        if !found { return; }
    }
    // The receiving variable widens null and undefined even when the assignment fails.
    var widened = Diagnostics {};
    if !append_nested_array(checker, source, first, true, widened, true) { return; }
    seek_diagnostic(checker, source, name.start);
    let message .= checker.diagnostics;
    append_diagnostic_position(message, path, checker.position);
    message.text.append("TS7005: Variable '");
    append_token(source, name, message.text);
    message.text.append("' implicitly has an '");
    message.text.append(widened.text);
    message.text.append("' type.\n");
    checker.failed = true;
}

// Use the same contextual union for element checks and for the tuple
// displayed when the elements fit but the length does not.
fn tuple_literal_field(checker: Checker&, source: const u8[:], at: i64) -> AssignmentField {
    let nodes = checker.type_members;
    let part .= nodes[at];
    let field = assignment_field_type(checker, source, Span { start: at + 1, end: part.end });
    if part.rest || part.optional || part.end <= at + 2 || field.array || field.types != TYPE_UNKNOWN ||
       !primitive_constraint(source, nodes, at + 1, part.end) { return field; }
    var types = ambient_primitive_type(source, nodes, at + 1, part.end);
    if (types & (TYPE_VOID | TYPE_NEVER)) != 0 { return field; }
    if !checker.strict_null_checks { types &= ~TYPE_NULLISH; }
    return AssignmentField { types: types };
}

// A spread in the last position contributes its fixed elements and then
// its rest type. Only the fixed elements can satisfy required positions.
fn check_trailing_tuple_spread(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                               first: i64, spread: i64, span: Span, offset: i64,
                               actual: Diagnostics&, expected: Diagnostics&) -> bool {
    let expressions = checker.expressions;
    let index = ungroup(expressions, expressions[spread].left);
    if expressions[index].kind != ExpressionKind.Leaf || expressions[index].token.kind != TokenKind.Identifier { return false; }
    let annotation = literal_reference_annotation(checker, source, owner, index);
    if annotation.start < 0 || annotation.start >= annotation.end { return false; }
    let row = assignment_tuple(checker, source, annotation, AssignmentArray {});
    let nodes = checker.type_members;
    if row.syntax.start >= row.syntax.end || nodes[row.syntax.start].kind != TypeSyntaxKind.Tuple ||
       row.required != row.fixed || row.fixed == 0 { return false; }
    let target = tuple_shape(checker, source, span, -1, false);
    if target.syntax.start >= target.syntax.end || target.fixed != target.required { return false; }
    var elements: u8[>..] = [];
    var item = first;
    while item != spread {
        let value .= expressions[ungroup(expressions, expressions[item].left)];
        let kind = literal_type(source, value.token);
        if kind == TYPE_UNKNOWN || (kind & TYPE_NULLISH) != 0 { return false; }
        elements.push(kind);
        item = expressions[item].right;
    }
    var at = row.syntax.start + 1;
    while at < row.syntax.end {
        let part .= nodes[at];
        let field = assignment_field_type(checker, source, Span { start: at + 1, end: part.end });
        if field.types == TYPE_UNKNOWN || part.rest != field.array { return false; }
        if elements.len > 0 { actual.text.append(", "); }
        if part.rest { actual.text.append("..."); }
        else { elements.push(field.types); }
        append_assignment_field(actual, field);
        at = part.end;
    }
    actual.text.push(']');
    // Incompatible fixed elements are diagnosed at the element itself.
    at = span.start + 1;
    for pos in target.fixed {
        if pos >= elements.len { break; }
        let kind = tuple_literal_field(checker, source, at).types;
        if !assignable(elements[pos], kind, checker.strict_null_checks) { return false; }
        at = nodes[at].end;
    }
    let from = AssignmentTuple { required: elements.len, fixed: elements.len, unbounded: row.unbounded, rest: row.rest };
    var detail = Diagnostics {};
    if !tuple_assignment_difference(checker, source, from, target, detail, elements) { return false; }
    return report_tuple_difference(checker, source, path, offset, actual, expected, detail, false, false);
}

fn check_tuple_literal(checker: Checker&, source: const u8[:], path: const u8[:], context: Span,
                       first: i64, offset: i64, owner: i64 = -1, right: i64 = -1) -> bool {
    let span = contextual_array_type_span(checker, source, context.start, context.end);
    if span.start >= span.end { return false; }
    let members = checker.type_members;
    let tuple .= members[span.start];
    if tuple.kind != TypeSyntaxKind.Tuple || tuple.base_end != span.end || tuple.keyof { return false; }
    if owner >= 0 && right >= 0 && checker.no_implicit_any && !checker.strict_null_checks {
        check_tuple_widening(checker, source, path, owner, right, first);
    }
    var required = 0;
    var length = 0;
    var rest = TYPE_UNKNOWN;
    var expected = Diagnostics {};
    if tuple.readonly_start >= 0 || spells(source, tuple.token, "readonly") { expected.text.append("readonly "); }
    expected.text.push('[');
    var at = span.start + 1;
    while at < span.end {
        let part .= members[at];
        let field = tuple_literal_field(checker, source, at);
        let any = part.end == at + 2 && spells(source, members[at + 1].token, "any");
        if (field.types == TYPE_UNKNOWN && !any) || part.rest != field.array { return false; }
        if length > 0 { expected.text.append(", "); }
        if part.rest {
            if part.end != span.end { return false; }
            rest = field.types;
            expected.text.append("...");
        } else {
            if !part.optional { required += 1; }
            length += 1;
        }
        let labeled = part.token.start != members[at + 1].token.start && part.token.kind == TokenKind.Identifier;
        if labeled {
            append_token(source, part.token, expected.text);
            expected.text.append(if part.optional { "?: " } else { ": " });
        }
        let undefined_part = !any && part.optional && checker.strict_null_checks && !checker.exact_optional_property_types;
        if undefined_part && !labeled { expected.text.push('('); }
        append_assignment_field(expected, field);
        if undefined_part { expected.text.append(if labeled { " | undefined" } else { " | undefined)" }); }
        if part.optional && !labeled { expected.text.push('?'); }
        at = part.end;
    }
    expected.text.push(']');
    var actual = Diagnostics {};
    actual.text.push('[');
    var count = 0;
    var mismatch = TYPE_UNKNOWN;
    var item = first;
    at = span.start + 1;
    while item >= 0 {
        let entry .= checker.expressions[item];
        if entry.left < 0 { return false; }
        if spells(source, entry.token, "...") {
            return owner >= 0 && entry.right < 0 && mismatch == TYPE_UNKNOWN &&
                   check_trailing_tuple_spread(checker, source, path, owner, first, item, span, offset, actual, expected);
        }
        let value .= checker.expressions[ungroup(checker.expressions, entry.left)];
        if value.kind != ExpressionKind.Leaf { return false; }
        let types = if spells(source, value.token, "undefined") { TYPE_UNDEFINED } else { literal_type(source, value.token) };
        if types == TYPE_UNKNOWN { return false; }
        var target = rest;
        if count < length {
            let part .= members[at];
            target = tuple_literal_field(checker, source, at).types;
            if target != TYPE_UNKNOWN {
                if part.optional { target |= TYPE_UNDEFINED; }
                if !assignable(types, target, checker.strict_null_checks) { return false; }
            }
            at = part.end;
        } else if rest != TYPE_UNKNOWN && mismatch == TYPE_UNKNOWN && !assignable(types, rest, checker.strict_null_checks) {
            mismatch = types;
        }
        if count > 0 { actual.text.append(", "); }
        if types == TYPE_BOOLEAN && (target & TYPE_BOOLEAN) != 0 { append_token(source, value.token, actual.text); }
        else { append_type(actual, types); }
        count += 1;
        item = entry.right;
    }
    if count >= required && (rest != TYPE_UNKNOWN || count <= length) && mismatch == TYPE_UNKNOWN { return false; }
    actual.text.push(']');
    let head .= members[context.start];
    let name = if head.kind == TypeSyntaxKind.Name { source[head.token.start..head.token.end] } else { expected.text[..] };
    seek_diagnostic(checker, source, offset);
    let message .= checker.diagnostics;
    report_named_type_mismatch(message, path, checker.position, actual.text, name);
    if mismatch == TYPE_UNKNOWN {
        append_tuple_length_difference(message, count, required, length);
    } else {
        message.text.append(if count == length + 1 { "  Type at position " } else { "  Type at positions " });
        format(message.text, length);
        if count > length + 1 { message.text.append(" through "); format(message.text, count - 1); }
        message.text.append(" in source is not compatible with type at position ");
        format(message.text, length);
        message.text.append(" in target.\n    Type '");
        append_type(message, mismatch);
        message.text.append("' is not assignable to type '");
        append_type(message, rest);
        message.text.append("'.\n");
    }
    checker.failed = true;
    return true;
}

fn inherited_result_difference(checker: Checker&, source: const u8[:], signature: CallableAnnotation,
                               target: CallableAnnotation, supplied_scope: SignatureScope,
                               expected_scope: SignatureScope, detail: Diagnostics&) -> bool {
    let nodes = checker.type_members;
    let a = signature_binding(checker, source, signature, signature.returns.start, supplied_scope);
    let b = signature_binding(checker, source, target, target.returns.start, expected_scope);
    if a < 0 || b < 0 { return false; }
    if nodes[a].kind != TypeSyntaxKind.TypeParameter && nodes[b].kind != TypeSyntaxKind.TypeParameter {
        return signature_atom_difference(checker, source, a, b, false, false, false, detail);
    }
    if nodes[a].kind == TypeSyntaxKind.TypeParameter && nodes[b].kind == TypeSyntaxKind.TypeParameter &&
       nodes[a].base_end == a + 1 && nodes[b].base_end == b + 1 {
        if signature.generic_count == 0 && a != b {
            variable_mismatch(source, nodes[a].token, nodes[b].token, false, false, "  ", detail);
            return true;
        }
        // Contextually instantiate the source signature. A required input
        // paired with an optional input can infer T | undefined for the result.
        if checker.strict_null_checks && signature.generic_count == 1 && a == signature.generics.start {
            var left = signature.parameters.start;
            var right = target.parameters.start;
            var nullable = false;
            while left < signature.parameters.end && right < target.parameters.end {
                if signature_binding(checker, source, signature, left + 1, supplied_scope) == a {
                    if signature_binding(checker, source, target, right + 1, expected_scope) != b { return false; }
                    if !nodes[left].optional && nodes[right].optional { nullable = true; }
                }
                left = nodes[left].end;
                right = nodes[right].end;
            }
            if nullable {
                variable_mismatch(source, nodes[b].token, nodes[b].token, true, false, "  ", detail);
                return true;
            }
        }
    }
    return signature_result_difference(checker, source, signature, target, detail);
}

fn inherited_signature_difference(checker: Checker&, source: const u8[:], supplied: TypeSyntax, expected: TypeSyntax,
                                  detail: Diagnostics&, supplied_scope: SignatureScope = SignatureScope {},
                                  expected_scope: SignatureScope = SignatureScope {}) -> bool {
    let members = checker.type_members;
    if expected.base_end >= expected.end || members[expected.base_end].kind != TypeSyntaxKind.Object {
        return inherited_signature_pair(checker, source, supplied, expected, detail, supplied_scope, expected_scope, "");
    }
    // A single implementation must satisfy every target overload. Parameter
    // errors display the whole target, even when only one signature fails.
    let first = expected.base_end + 1;
    var index = first;
    var overloads = Diagnostics {};
    while index < expected.end {
        let item .= members[index];
        if item.kind != TypeSyntaxKind.Function && item.kind != TypeSyntaxKind.GenericFunction { return false; }
        let target, construct, abstract = assignment_signature(checker, source, Span { start: index, end: item.end });
        if abstract || target.returns.start >= target.returns.end { return false; }
        if index != first || item.end != expected.end {
            if index == first { overloads.text.append("{ "); }
            if construct { overloads.text.append("new "); }
            let _, count = append_simple_signature(checker, source, target, overloads, true, true, expected_scope);
            if count < 0 { return false; }
            overloads.text.append("; ");
            if item.end == expected.end { overloads.text.push('}'); }
        }
        index = item.end;
    }
    index = first;
    while index < expected.end {
        var target = expected;
        target.base_end = index;
        target.end = members[index].end;
        if inherited_signature_pair(checker, source, supplied, target, detail, supplied_scope, expected_scope,
                                    overloads.text) { return true; }
        index = target.end;
    }
    return false;
}

// Interface method overloads are sibling properties. Collect them in source
// order only after a parameter mismatch, keeping the failing pair for detail.
fn inherited_method_overloads(checker: Checker&, source: const u8[:], declaration: i64, name: const u8[:],
                              display: Diagnostics&) -> bool {
    let members = checker.type_members;
    let span = declaration_type_shape(members, checker.declarations[declaration]);
    var index = interface_heritage_end(members, span.start, span.end);
    var count = 0;
    display.text.append("{ ");
    while index < span.end {
        let item .= members[index];
        index = item.end;
        if item.kind != TypeSyntaxKind.ObjectProperty || object_member_name(source, item.token) != name { continue; }
        if !scan_spells(source, item.token.end, "(") || item.optional { return false; }
        let target = callable_annotation(checker, source, item.base_end, item.end);
        if target.returns.start >= target.returns.end { return false; }
        let _, size = append_simple_signature(checker, source, target, display, true, true);
        if size < 0 { return false; }
        display.text.append("; ");
        count += 1;
    }
    display.text.push('}');
    return count > 1;
}

// The parent signature accepts a fresh type argument on each call.
// The derived interface's own parameter is already fixed. Resolve both
// bindings before comparing them, including inside a callback or record.
fn inherited_outer_parameter(checker: Checker&, source: const u8[:], signature: CallableAnnotation,
                              target: CallableAnnotation, scope: SignatureScope, detail: Diagnostics&) -> bool {
    if scope.outer.start >= scope.outer.end || target.generic_count == 0 ||
       signature.parameters.start >= signature.parameters.end || target.parameters.start >= target.parameters.end {
        return false;
    }
    let nodes = checker.type_members;
    let left = signature.parameters.start;
    let right = target.parameters.start;
    let a .= nodes[left];
    let b .= nodes[right];
    if a.rest || b.rest || a.optional || b.optional || a.end <= left + 1 || b.end <= right + 1 { return false; }
    let _, supplied_count = factory_call_arity(nodes, source, signature.parameters);
    let _, expected_count = factory_call_arity(nodes, source, target.parameters);
    if supplied_count < 1 || supplied_count != expected_count { return false; }
    var x = left + 1;
    var y = right + 1;
    if nodes[x].kind != nodes[y].kind { return false; }
    let record = nodes[x].kind == TypeSyntaxKind.Object;
    let nested = nodes[x].kind == TypeSyntaxKind.Function;
    if record {
        if x + 3 > a.end || y + 3 > b.end || nodes[x + 1].end != x + 3 || nodes[y + 1].end != y + 3 ||
           !spells(source, nodes[x + 1].token, object_member_name(source, nodes[y + 1].token)) { return false; }
        x += 2;
        y += 2;
    } else if nested {
        let u = callable_annotation(checker, source, x, a.end);
        let v = callable_annotation(checker, source, y, b.end);
        if u.parameters.start + 2 != u.parameters.end || v.parameters.start + 2 != v.parameters.end ||
           nodes[u.parameters.start].rest || nodes[v.parameters.start].rest ||
           nodes[u.parameters.start].optional || nodes[v.parameters.start].optional { return false; }
        x = u.parameters.start + 1;
        y = v.parameters.start + 1;
    } else if x + 1 != a.end || y + 1 != b.end { return false; }
    if !signature_atom(checker, Span { start: x, end: x + 1 }) ||
       !signature_atom(checker, Span { start: y, end: y + 1 }) { return false; }
    let fixed = signature_binding(checker, source, signature, x, scope);
    let fresh = signature_binding(checker, source, target, y, SignatureScope {});
    if fixed < 0 || nodes[fixed].kind != TypeSyntaxKind.TypeParameter ||
       (fixed >= signature.generics.start && fixed < signature.generics.end) ||
       fresh < target.generics.start || fresh >= target.generics.end || fresh == fixed { return false; }
    let outer_bound = parameter_constraint(checker, fixed);
    let inner_bound = parameter_constraint(checker, fresh);
    let shared = signature_atom(checker, outer_bound) && signature_atom(checker, inner_bound) &&
                 spells(source, nodes[inner_bound.start].token, object_member_name(source, nodes[outer_bound.start].token));
    let bound = if shared { object_member_name(source, nodes[outer_bound.start].token) } else { "" };
    var actual = Diagnostics {};
    var wanted = Diagnostics {};
    if record && (!append_generic_record(checker, source, target, right, actual) ||
                  !append_generic_record(checker, source, signature, left, wanted, [], scope)) { return false; }
    append_parameter_conflict(source, a.token, b.token, detail);
    if nested {
        // Callback inputs reverse the direction a second time.
        detail.text.append("  ");
        append_parameter_conflict(source, nodes[y - 1].token, nodes[x - 1].token, detail);
        variable_mismatch(source, nodes[fixed].token, nodes[fresh].token, false, false, "      ", detail, bound);
    } else if record {
        detail.text.append("    Type '");
        detail.text.append(actual.text);
        detail.text.append("' is not assignable to type '");
        detail.text.append(wanted.text);
        detail.text.append("'.");
        if actual.text[..] == wanted.text[..] {
            detail.text.append(" Two different types with this name exist, but they are unrelated.");
        }
        detail.text.append("\n      Types of property '");
        append_token(source, nodes[x - 1].token, detail.text);
        detail.text.append("' are incompatible.\n");
        variable_mismatch(source, nodes[fresh].token, nodes[fixed].token, false, false, "        ", detail, bound);
    } else {
        variable_mismatch(source, nodes[fresh].token, nodes[fixed].token, false, false, "    ", detail, bound);
    }
    return true;
}

fn inherited_signature_pair(checker: Checker&, source: const u8[:], supplied: TypeSyntax, expected: TypeSyntax,
                            detail: Diagnostics&, supplied_scope: SignatureScope,
                            expected_scope: SignatureScope, overloads: const u8[:], declaration: i64 = -1) -> bool {
    let signature, creates, abstract_input = assignment_signature(checker, source, Span { start: supplied.base_end, end: supplied.end });
    let target, construct, abstract_target = assignment_signature(checker, source, Span { start: expected.base_end, end: expected.end });
    if abstract_input || abstract_target { return false; }
    if signature.returns.start >= signature.returns.end || target.returns.start >= target.returns.end { return false; }
    var left = Diagnostics {};
    var right = Diagnostics {};
    if creates { left.text.append("new "); }
    if construct { right.text.append("new "); }
    // A required input against a zero-argument method fails by count alone,
    // even if the input or the return type is itself a callback.
    let nested = declaration >= 0 && target.parameters.start == target.parameters.end &&
                 signature.parameters.start < signature.parameters.end &&
                 !checker.type_members[signature.parameters.start].optional &&
                 !checker.type_members[signature.parameters.start].rest;
    var explanation = Diagnostics {};
    let outer = creates == construct && expected_scope.outer.start == expected_scope.outer.end &&
                inherited_outer_parameter(checker, source, signature, target, supplied_scope, explanation);
    let records = outer && checker.type_members[signature.parameters.start + 1].kind == TypeSyntaxKind.Object;
    let minimum, total = append_simple_signature(checker, source, signature, left, false, true, supplied_scope,
                                                records, nested || outer, false, outer);
    let _, count = append_simple_signature(checker, source, target, right, false, true, expected_scope,
                                           records, nested || outer, false, outer);
    if minimum < 0 || count < 0 { return false; }
    let method = scan_spells(source, expected.token.end, "(");
    let name = object_member_name(source, expected.token);
    let parameters = creates != construct || outer || signature_parameter_difference(checker, source, signature, target,
        minimum, total, count, explanation, method, supplied_scope, expected_scope);
    if parameters {
        if creates != construct {
            explanation.text.append("  Type '");
            explanation.text.append(left.text);
            explanation.text.append("' provides no match for the signature '");
            if construct { explanation.text.append("new "); }
            append_simple_signature(checker, source, target, explanation, true, true, expected_scope);
            explanation.text.append("'.\n");
        }
        detail.text.append("Types of property '");
        detail.text.append(name);
        detail.text.append("' are incompatible.\n    Type '");
        detail.text.append(left.text);
        detail.text.append("' is not assignable to type '");
        var methods = Diagnostics {};
        if overloads.len > 0 { detail.text.append(overloads); }
        else if declaration >= 0 && method && inherited_method_overloads(checker, source, declaration, name, methods) {
            detail.text.append(methods.text);
        } else { detail.text.append(right.text); }
        detail.text.append("'.\n");
    } else {
        if !inherited_result_difference(checker, source, signature, target, supplied_scope, expected_scope, explanation) { return false; }
        detail.text.append("The types returned by '");
        if construct { detail.text.append("new "); }
        detail.text.append(name);
        detail.text.append(if total == 0 && count == 0 { "()" } else { "(...)" });
        detail.text.append("' are incompatible between these types.\n");
    }
    var start = true;
    for byte in explanation.text {
        if start { detail.text.append(if parameters { "    " } else { "  " }); }
        detail.text.push(byte);
        start = byte == 10;
    }
    return true;
}

fn append_heritage_reference(checker: Checker&, source: const u8[:], owner: i64, reference: i64, display: Diagnostics&) -> bool {
    let node .= checker.type_members[reference];
    let view = TypeView { syntax: Span { start: reference, end: node.end }, owner: owner };
    if spells(source, node.token, "Partial") && key_preserving_utility(checker, source, node) {
        display.text.append("Partial<");
        if !append_assignment_reference(checker, source, type_argument_view(checker, view, 0), display) { return false; }
        display.text.push('>');
        return true;
    }
    return append_assignment_reference(checker, source, view, display);
}

// Class methods store their parameters on the declaration. Interface
// methods store them in the function type of the property.
fn distinct_inherited_method(checker: Checker&, source: const u8[:], method: InheritedProperty,
                             other: InheritedProperty, right: TypeView, comparison: IdentityComparison&) -> bool {
    if !method.class_field { return false; }
    let a .= checker.declarations[method.index];
    if !a.function_declaration || a.accessor != 0 || a.generic_count != 0 || a.type_start >= a.type_end ||
       checker.values[method.index].first_overload >= 0 { return false; }
    var params = Span { start: 0, end: 0 };
    var returns = params;
    if other.class_field {
        let b .= checker.declarations[other.index];
        if !b.function_declaration || b.accessor != 0 || b.generic_count != 0 || b.type_start >= b.type_end ||
           checker.values[other.index].first_overload >= 0 { return false; }
        params = Span { start: b.parameter_start, end: b.parameter_end };
        returns = Span { start: b.type_start, end: b.type_end };
    } else {
        let signature = callable_annotation(checker, source, right.syntax.start, right.syntax.end);
        if signature.generic_count != 0 || signature.returns.start >= signature.returns.end { return false; }
        params = signature.parameters;
        returns = signature.returns;
    }
    var j = params.start;
    for i in a.parameter_start..a.parameter_end {
        let x .= checker.parameters[i];
        if x.rest || j >= params.end { return false; }
        var parameter = right;
        if other.class_field {
            let y .= checker.parameters[j];
            if y.rest { return false; }
            parameter.syntax = Span { start: y.type_start, end: y.type_end };
            j += 1;
        } else {
            let y .= checker.type_members[j];
            if y.rest { return false; }
            parameter.syntax = Span { start: j + 1, end: y.end };
            j = y.end;
        }
        if distinct_types(checker, source, type_view_slice(method.view, x.type_start, x.type_end),
                          parameter, comparison, 16) { return true; }
    }
    return j == params.end && distinct_types(checker, source, type_view_slice(method.view, a.type_start, a.type_end),
                                              type_view_slice(right, returns.start, returns.end), comparison, 16);
}

fn inherited_view(checker: Checker&, source: const u8[:], property: InheritedProperty) -> TypeView, u8, bool {
    var view = property.view;
    if property.class_field {
        let field .= checker.declarations[property.index];
        let visibility, _ = member_modifiers(source, field.statement_start, field.name.start);
        view.syntax = Span { start: field.type_start, end: if field.function_declaration { field.type_start } else { field.type_end } };
        return view, visibility, scan_spells(source, field.name.end, "?");
    }
    let field .= checker.type_members[property.index];
    view.syntax = Span { start: field.base_end, end: field.end };
    return view, 0, field.optional || property.partial;
}

// Separate base branches must agree on identity, including the declaration
// that introduced a private or protected member. An explicit override only
// needs to be assignable to each inherited property.
fn append_declared_generic_name(checker: Checker&, source: const u8[:], derived: const Declaration&, label: Diagnostics&) {
    if derived.local_class && derived.anonymous { label.text.append("(Anonymous class)"); }
    else { append_token(source, derived.name, label.text); }
    var parameter = derived.generic_start;
    for ordinal in derived.generic_count {
        label.text.append(if ordinal == 0 { "<" } else { ", " });
        append_token(source, checker.type_members[parameter].token, label.text);
        parameter = checker.type_members[parameter].end;
    }
    if derived.generic_count > 0 { label.text.push('>'); }
}

// With strict null checks an unconstrained type parameter can include
// null and undefined. A default type argument does not constrain it.
fn inherited_parameter_difference(checker: Checker&, source: const u8[:], name: const u8[:],
                                  parameter: i64, target: Span, detail: Diagnostics&) -> bool {
    if !checker.strict_null_checks || target.start >= target.end { return false; }
    let nodes = checker.type_members;
    let param .= nodes[parameter];
    if param.base_end != parameter + 1 {
        if param.base_end != parameter + 2 || nodes[parameter + 1].kind != TypeSyntaxKind.Name ||
           (!spells(source, nodes[parameter + 1].token, "unknown") &&
            !spells(source, nodes[parameter + 1].token, "any")) { return false; }
    }
    let head .= nodes[target.start];
    if head.end != target.end || head.base_end != target.end || head.keyof || head.intersection { return false; }
    var required = Diagnostics {};
    if head.kind == TypeSyntaxKind.Object {
        if !append_jsx_object_annotation(checker, source, checker.declarations,
                                         Span { start: target.start + 1, end: target.end }, required, 8, true) { return false; }
    } else if signature_atom(checker, target) &&
              (primitive_type(source, head.token) != TYPE_UNKNOWN || spells(source, head.token, "object")) {
        append_token(source, head.token, required.text);
    } else { return false; }
    detail.text.append("Types of property '");
    detail.text.append(name);
    detail.text.append("' are incompatible.\n    Type '");
    append_token(source, param.token, detail.text);
    detail.text.append("' is not assignable to type '");
    detail.text.append(required.text);
    detail.text.append("'.\n");
    return true;
}

// A primitive mask alone cannot distinguish e.g. 1 from 2 | undefined.
fn optional_union_includes(checker: Checker&, source: const u8[:], left: Span, right: Span, implicit: u8) -> bool {
    let members = checker.type_members;
    for index in right.start..right.end {
        let token = members[index].token;
        if (primitive_type(source, token) & implicit) != 0 { continue; }
        var found = false;
        for other in left.start..left.end {
            if discriminant_literal_equal(source, members[other].token, token) { found = true; break; }
        }
        if !found { return false; }
    }
    return true;
}

fn compare_base_members(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                        name: const u8[:], previous: InheritedProperty, property: InheritedProperty,
                        comparison: IdentityComparison&) -> bool {
    comparison.remaining = 256;
    let left, access, optional = inherited_view(checker, source, previous);
    let right, visibility, accepts_optional = inherited_view(checker, source, property);
    var from = TYPE_UNKNOWN;
    var to = TYPE_UNKNOWN;
    var parameter_target = -1;
    var detail = Diagnostics {};
    if previous.branch >= 0 {
        let hidden = (visibility != 0 || access != 0) && (!previous.class_field || !property.class_field ||
                      previous.index != property.index);
        let method_difference = if previous.class_field {
            distinct_inherited_method(checker, source, previous, property, right, comparison)
        } else { distinct_inherited_method(checker, source, property, previous, left, comparison) };
        if !hidden && optional == accepts_optional && !method_difference &&
           !distinct_types(checker, source, left, right, comparison, 16) {
            let a = resolve_type_view(checker, source, left, comparison.bindings);
            let b = resolve_type_view(checker, source, right, comparison.bindings);
            from = ambient_primitive_type(source, checker.type_members, a.syntax.start, a.syntax.end);
            to = ambient_primitive_type(source, checker.type_members, b.syntax.start, b.syntax.end);
            if from == TYPE_UNKNOWN || to == TYPE_UNKNOWN { return false; }
            // Without exact optionals, both read types already include
            // undefined. In loose mode null also disappears from unions.
            if from != to && optional && !checker.exact_optional_property_types {
                let implicit = if checker.strict_null_checks { TYPE_UNDEFINED } else { TYPE_NULLISH };
                if (from | implicit) == (to | implicit) &&
                   optional_union_includes(checker, source, a.syntax, b.syntax, implicit) &&
                   optional_union_includes(checker, source, b.syntax, a.syntax, implicit) { return false; }
            }
            if from == to {
                if a.syntax.end != a.syntax.start + 1 || b.syntax.end != b.syntax.start + 1 { return false; }
                let x = checker.type_members[a.syntax.start].token;
                let y = checker.type_members[b.syntax.start].token;
                if (literal_type(source, x) == TYPE_UNKNOWN && literal_type(source, y) == TYPE_UNKNOWN) ||
                   discriminant_literal_equal(source, x, y) { return false; }
            }
        }
    } else if !property.class_field && !previous.class_field && !previous.overloaded && !optional && !accepts_optional &&
              left.syntax.start < left.syntax.end && right.syntax.start < right.syntax.end &&
              (checker.type_members[left.syntax.start].kind == TypeSyntaxKind.Function ||
               checker.type_members[left.syntax.start].kind == TypeSyntaxKind.GenericFunction) &&
              (checker.type_members[right.syntax.start].kind == TypeSyntaxKind.Function ||
               checker.type_members[right.syntax.start].kind == TypeSyntaxKind.Object ||
               checker.type_members[right.syntax.start].kind == TypeSyntaxKind.GenericFunction) {
        var bindings: TypeViewBinding[>..] = [];
        for index in left.bindings.start..left.bindings.end { bindings.push(comparison.bindings[index]); }
        let split = bindings.len;
        for index in right.bindings.start..right.bindings.end {
            let binding = comparison.bindings[index];
            let value = resolve_type_view(checker, source, binding.value, comparison.bindings);
            bindings.push(TypeViewBinding { name: binding.name, value: value });
        }
        let a = SignatureScope { bindings: bindings, outer: Span { start: 0, end: split } };
        let b = SignatureScope { bindings: bindings, outer: Span { start: split, end: bindings.len } };
        if !inherited_signature_difference(checker, source, checker.type_members[previous.index],
                                           checker.type_members[property.index], detail, a, b) { return false; }
    } else if visibility == 0 {
        let a = resolve_type_view(checker, source, left, comparison.bindings);
        let b = resolve_type_view(checker, source, right, comparison.bindings);
        from = ambient_primitive_type(source, checker.type_members, a.syntax.start, a.syntax.end);
        to = ambient_primitive_type(source, checker.type_members, b.syntax.start, b.syntax.end);
        if a.generic >= 0 && b.generic < 0 && !optional && !accepts_optional && !property.class_field &&
           signature_atom(checker, left.syntax) && right.owner >= 0 && checker.declarations[right.owner].generic_count == 0 {
            if !inherited_parameter_difference(checker, source, name, a.syntax.start, right.syntax, detail) { return false; }
        } else if from == TYPE_UNKNOWN || from == TYPE_NEVER { return false; }
        else if b.generic >= 0 && checker.type_members[b.syntax.start].base_end == b.syntax.start + 1 &&
           (from & (from - 1)) == 0 {
            parameter_target = b.syntax.start;
        } else if to == TYPE_UNKNOWN || assignable(from, to, checker.strict_null_checks) { return false; }
    }
    let derived .= checker.declarations[owner];
    var label = Diagnostics {};
    append_declared_generic_name(checker, source, derived, label);
    var parent = Diagnostics {};
    var other = Diagnostics {};
    if !append_heritage_reference(checker, source, owner, property.reference, parent) { return false; }
    if previous.branch >= 0 &&
       !append_heritage_reference(checker, source, owner, previous.reference, other) { return false; }
    seek_diagnostic(checker, source, derived.name.start);
    let message = checker.diagnostics;
    append_diagnostic_position(message, path, checker.position);
    checker.failed = true;
    if previous.branch >= 0 {
        message.text.append("TS2320: Interface '");
        message.text.append(label.text);
        message.text.append("' cannot simultaneously extend types '");
        message.text.append(other.text);
        message.text.append("' and '");
        message.text.append(parent.text);
        message.text.append("'.\n  Named property '");
        message.text.append(name);
        message.text.append("' of types '");
        message.text.append(other.text);
        message.text.append("' and '");
        message.text.append(parent.text);
        message.text.append("' are not identical.\n");
        return true;
    }
    message.text.append("TS2430: Interface '");
    message.text.append(label.text);
    message.text.append("' incorrectly extends interface '");
    message.text.append(parent.text);
    if detail.text.len > 0 {
        message.text.append("'.\n  ");
        message.text.append(detail.text);
        return true;
    }
    if visibility == 0 {
        message.text.append("'.\n  Types of property '");
        message.text.append(name);
        message.text.append("' are incompatible.\n    Type '");
        append_type(message, from);
        message.text.append("' is not assignable to type '");
        if parameter_target >= 0 {
            let token = checker.type_members[parameter_target].token;
            append_token(source, token, message.text);
            message.text.append("'.\n    ");
            append_parameter_mismatch(message, primitive_name(from), source[token.start..token.end], "");
            return true;
        }
        append_type(message, to);
    } else {
        message.text.append("'.\n  Property '");
        message.text.append(name);
        if visibility == 1 {
            message.text.append("' is private in type '");
            if property.view.owner != property.branch {
                append_token(source, checker.declarations[property.view.owner].name, message.text);
            } else { message.text.append(parent.text); }
            message.text.append("' but not in type '");
            message.text.append(label.text);
        } else {
            message.text.append("' is protected but type '");
            message.text.append(label.text);
            message.text.append("' is not a class derived from '");
            message.text.append(parent.text);
        }
    }
    message.text.append("'.\n");
    return true;
}

// Compare named interface properties before reducing their types to primitive
// masks. The optional source union changes both the outer and inner error.
fn inherited_named_difference(checker: Checker&, source: const u8[:], owner: i64, base: i64,
                              supplied: TypeSyntax, expected: TypeSyntax, detail: Diagnostics&) -> bool {
    let members = checker.type_members;
    if supplied.base_end + 1 != supplied.end || expected.base_end + 1 != expected.end { return false; }
    let left .= members[supplied.base_end];
    let right .= members[expected.base_end];
    if left.kind != TypeSyntaxKind.Name || right.kind != TypeSyntaxKind.Name || left.keyof || right.keyof { return false; }
    let from = primitive_type(source, left.token);
    let to = primitive_type(source, right.token);
    let scalars = TYPE_STRING | TYPE_NUMBER | TYPE_BOOLEAN;
    if (from & ~scalars) != 0 || (to & ~scalars) != 0 { return false; }
    let a = if from == TYPE_UNKNOWN {
        local_record_declaration(checker, source, Span { start: supplied.base_end, end: supplied.end }, owner)
    } else { -1 };
    let b = if to == TYPE_UNKNOWN {
        local_record_declaration(checker, source, Span { start: expected.base_end, end: expected.end }, base)
    } else { -1 };
    if from == TYPE_UNKNOWN && (a < 0 || checker.declarations[a].generic_count > 0 ||
       !(checker.declarations[a].interface_type || (checker.declarations[a].class_declaration && to != TYPE_UNKNOWN))) { return false; }
    if to == TYPE_UNKNOWN && (b < 0 || checker.declarations[b].generic_count > 0 ||
       !(checker.declarations[b].interface_type || (checker.declarations[b].class_declaration && from != TYPE_UNKNOWN))) { return false; }
    let actual = source[left.token.start..left.token.end];
    let required = source[right.token.start..right.token.end];
    let optional = supplied.optional && !expected.optional;
    let union = supplied.optional && checker.strict_null_checks && !checker.exact_optional_property_types;
    var missing: Span[5] = default<Span[5]>();
    var count = 0;
    var mismatch = to != TYPE_UNKNOWN && from != to;
    if b >= 0 && checker.declarations[b].class_declaration {
        mismatch = primitive_missing_class_field(checker, source, Span { start: expected.base_end, end: expected.end }, from);
    } else if b >= 0 && a != b && !(optional && union) {
        let target = declaration_type_shape(members, checker.declarations[b]);
        let fields = if a >= 0 { declaration_type_shape(members, checker.declarations[a]) } else { Span { start: 0, end: 0 } };
        var at = target.start;
        while at < target.end {
            let field .= members[at];
            let start = at;
            at = field.end;
            if field.kind == TypeSyntaxKind.Name && a >= 0 &&
               local_record_declaration(checker, source, Span { start: start, end: at }, b) == a { continue; }
            if field.kind != TypeSyntaxKind.ObjectProperty { return false; }
            let key = object_member_name(source, field.token);
            if field.optional || object_prototype_property(key) { continue; }
            if a < 0 {
                if !contains_sorted_name(primitive_members(from), key) { mismatch = true; break; }
            } else if !inherited_property_may_exist(checker, source, checker.declarations, key, fields) {
                if count < missing.len { missing[count] = Span { start: field.token.start, end: field.token.end }; }
                count += 1;
            }
        }
    }
    // A pure optionality conflict uses the caller's standard property diagnostic.
    if count == 0 && !mismatch && !(optional && union) { return optional; }
    detail.text.append("Types of property '");
    append_token(source, expected.token, detail.text);
    detail.text.append("' are incompatible.\n    ");
    if union {
        detail.text.append("Type '");
        detail.text.append(actual);
        detail.text.append(" | undefined' is not assignable to type '");
        detail.text.append(required);
        if expected.optional { detail.text.append(" | undefined"); }
        detail.text.append("'.\n      ");
    }
    if count > 0 {
        let shown = if count > 5 { 4 } else { count };
        report_missing_required_properties(detail, "", checker.position, actual, required, source, missing[..shown], count - shown, false, true);
    } else {
        detail.text.append("Type '");
        detail.text.append(if union && optional { "undefined" } else { actual });
        detail.text.append("' is not assignable to type '");
        detail.text.append(required);
        if union && expected.optional && to == TYPE_BOOLEAN { detail.text.append(" | undefined"); }
        detail.text.append("'.\n");
    }
    return true;
}

fn check_inherited_property(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64, base: i64,
                            previous: InheritedProperty, index: i64, key: const u8[:], declaration: i64 = -1) -> bool {
    let members = checker.type_members;
    let supplied .= members[previous.index];
    let expected .= members[index];
    let name = object_member_name(source, expected.token);
    var from = ambient_primitive_type(source, members, supplied.base_end, supplied.end);
    var to = ambient_primitive_type(source, members, expected.base_end, expected.end);
    var detail = Diagnostics {};
    if key.len == 0 && !previous.overloaded && !supplied.optional && !expected.optional &&
       supplied.base_end < supplied.end && expected.base_end < expected.end &&
       (members[supplied.base_end].kind == TypeSyntaxKind.Function || members[supplied.base_end].kind == TypeSyntaxKind.GenericFunction) &&
       (members[expected.base_end].kind == TypeSyntaxKind.Function || members[expected.base_end].kind == TypeSyntaxKind.GenericFunction ||
        members[expected.base_end].kind == TypeSyntaxKind.Object) {
        if declaration >= 0 && members[expected.base_end].kind == TypeSyntaxKind.Function &&
           scan_spells(source, expected.token.end, "(") {
            if !inherited_signature_pair(checker, source, supplied, expected, detail,
                                         SignatureScope {}, SignatureScope {}, "", declaration) { return false; }
        } else if !inherited_signature_difference(checker, source, supplied, expected, detail) { return false; }
    }
    var nested = -1;
    if key.len == 0 && supplied.base_end < supplied.end && expected.base_end < expected.end &&
       members[supplied.base_end].kind == TypeSyntaxKind.Object && members[expected.base_end].kind == TypeSyntaxKind.Object {
        var field = expected.base_end + 1;
        while field < expected.end {
            let part .= members[field];
            if part.kind == TypeSyntaxKind.ObjectProperty {
                let start, end = own_property_annotation(checker, source, object_member_name(source, part.token),
                                                         supplied.base_end + 1, supplied.end);
                let actual = ambient_primitive_type(source, members, start, end);
                let required = ambient_primitive_type(source, members, field + 1, part.end);
                if actual != TYPE_UNKNOWN && required != TYPE_UNKNOWN && !assignable(actual, required, checker.strict_null_checks) {
                    from = actual;
                    to = required;
                    nested = field;
                    break;
                }
            }
            field = part.end;
        }
    }
    let unknown = from == TYPE_UNKNOWN || to == TYPE_UNKNOWN;
    let named = key.len == 0 && !previous.overloaded && detail.text.len == 0 && nested < 0 &&
                (unknown || (supplied.optional && expected.optional)) &&
                inherited_named_difference(checker, source, owner, base, supplied, expected, detail);
    if !named && detail.text.len == 0 && unknown { return false; }
    let optional = supplied.optional && !expected.optional;
    if optional && checker.strict_null_checks && !checker.exact_optional_property_types { from |= TYPE_UNDEFINED; }
    let compatible = named || assignable(from, to, checker.strict_null_checks);
    if compatible && !optional && detail.text.len == 0 { return false; }
    let derived = checker.declarations[owner].name;
    let parent = checker.declarations[base].name;
    seek_diagnostic(checker, source, derived.start);
    let message = checker.diagnostics;
    append_diagnostic_position(message, path, checker.position);
    checker.failed = true;
    message.text.append("TS2430: Interface '");
    append_token(source, derived, message.text);
    message.text.append("' incorrectly extends interface '");
    append_token(source, parent, message.text);
    message.text.append("'.\n  ");
    if detail.text.len > 0 {
        message.text.append(detail.text);
        return true;
    }
    if compatible && optional {
        message.text.append("Property '");
        message.text.append(name);
        message.text.append("' is optional in type '");
        append_token(source, derived, message.text);
        message.text.append("' but required in type '");
        append_token(source, parent, message.text);
        message.text.append("'.\n");
        return true;
    }
    if key.len > 0 {
        message.text.push(39);
        message.text.append(key);
        message.text.append("' index signatures are incompatible.");
    } else if nested >= 0 {
        message.text.append("The types of '");
        message.text.append(name);
        message.text.push('.');
        message.text.append(object_member_name(source, members[nested].token));
        message.text.append("' are incompatible between these types.");
    } else {
        message.text.append("Types of property '");
        append_token(source, expected.token, message.text);
        message.text.append("' are incompatible.");
    }
    message.text.append("\n    Type '");
    append_type(message, from);
    message.text.append("' is not assignable to type '");
    append_type(message, to);
    message.text.append("'.\n");
    if (from & (from - 1)) != 0 {
        message.text.append("    ");
        append_union_mismatch(message, from, to);
    }
    return true;
}

// Return the other operand of a direct intersection or union with object.
// The wrapper type Object also accepts primitives and is deliberately distinct.
fn object_type_operand(source: const u8[:], nodes: const TypeSyntax[:], first: i64, last: i64, intersection: bool) -> i64 {
    if first < 0 || last != first + 2 || nodes[first + 1].intersection != intersection || nodes[first].intersection { return -1; }
    for i in first..last {
        if nodes[i].end != i + 1 || nodes[i].base_end != i + 1 || nodes[i].keyof { return -1; }
    }
    if nodes[first].kind == TypeSyntaxKind.Name && spells(source, nodes[first].token, "object") { return first + 1; }
    if nodes[first + 1].kind == TypeSyntaxKind.Name && spells(source, nodes[first + 1].token, "object") { return first; }
    return -1;
}

fn object_union_primitive(source: const u8[:], nodes: const TypeSyntax[:], first: i64, last: i64) -> u8 {
    let other = object_type_operand(source, nodes, first, last, false);
    if other < 0 || nodes[other].kind != TypeSyntaxKind.Name { return TYPE_UNKNOWN; }
    return primitive_type(source, nodes[other].token) & (TYPE_STRING | TYPE_NUMBER | TYPE_BIGINT | TYPE_BOOLEAN | TYPE_NULLISH);
}

fn check_object_requirement(checker: Checker&, source: const u8[:], path: const u8[:], first: i64, last: i64,
                            actual: u8, offset: i64, argument: bool = false, owner: i64 = -1, value: i64 = -1) -> bool {
    if first < 0 || actual == TYPE_NEVER { return false; }
    var index = first;
    if last != first + 1 {
        let other = object_type_operand(source, checker.type_members, first, last, true);
        if other < 0 || checker.type_members[other].kind != TypeSyntaxKind.Object { return false; }
        if other == first { index += 1; }
    }
    let node .= checker.type_members[index];
    let empty = node.kind == TypeSyntaxKind.Object && node.end == last && !node.keyof;
    if !empty && (node.kind != TypeSyntaxKind.Name || node.keyof || !spells(source, node.token, "object")) { return false; }
    if actual == TYPE_UNKNOWN && !empty && nullable_unknown_object(checker, source, owner, value) {
        report_assignment_difference(checker, source, path, offset, "object | null", "object", argument);
        checker.diagnostics.text.append("  Type 'null' is not assignable to type 'object'.\n");
        return true;
    }
    let types = if checker.strict_null_checks { actual } else { actual & ~TYPE_NULLISH };
    if types == TYPE_UNKNOWN || (empty && (types & (TYPE_NULLISH | TYPE_VOID)) == 0) { return false; }
    let target = if empty { "{}" } else { "object" };
    var display = Diagnostics {};
    append_type(display, types);
    report_assignment_difference(checker, source, path, offset, display.text, target, argument);
    append_union_mismatch(checker.diagnostics, types, TYPE_UNKNOWN, false, target);
    return true;
}

// Keep array-ness distinct from the scalar primitive mask, including when
// comparing a readonly source with a mutable parameter.
struct AssignmentArray {
    types: u8 = TYPE_UNKNOWN,
    array: bool = false,
    frozen: bool = false,
    alias: i64 = -1,
    literal_elements: i64 = -1,
    mapped_call: i64 = -1,
    nested_element: bool = false,
}

fn assignment_array_type(checker: Checker&, source: const u8[:], start: i64, end: i64) -> AssignmentArray {
    if start < 0 || start >= end { return AssignmentArray {}; }
    let members = checker.type_members;
    let outer = contextual_type_span(checker, source, start, end);
    let span = readonly_operand_span(checker, source, outer);
    if span.start >= span.end { return AssignmentArray {}; }
    let projection = inference_projection(checker, source, members, span.start, span.end);
    let frozen = projection.kind == InferenceShapeKind.ReadonlyArray;
    if projection.kind != InferenceShapeKind.Array && !frozen {
        if start + 1 == end && members[start].kind == TypeSyntaxKind.Name && !members[start].keyof {
            return AssignmentArray { types: primitive_type(source, members[start].token) };
        }
        return AssignmentArray {};
    }
    var first = projection.start;
    let last = projection.end;
    while first < last && members[first].kind == TypeSyntaxKind.Group && members[first].base_end == last { first += 1; }
    var types = TYPE_UNKNOWN;
    for index in first..last {
        let part .= members[index];
        let primitive = primitive_type(source, part.token);
        if primitive == TYPE_UNKNOWN || part.kind != TypeSyntaxKind.Name || part.keyof || part.intersection ||
           part.base_end != index + 1 { return AssignmentArray {}; }
        types |= primitive;
    }
    let alias = if start + 1 == end && members[start].kind == TypeSyntaxKind.Name && span.start != start { start } else { -1 };
    return AssignmentArray { types: types, array: true, frozen: frozen || span.start != outer.start, alias: alias };
}

recursive fn primitive_array_input(checker: Checker&, source: const u8[:], owner: i64, input: i64) -> AssignmentArray {
    let expressions = checker.expressions;
    let index = ungroup(expressions, input);
    let node .= expressions[index];
    if node.kind == ExpressionKind.Assignment {
        let op = assignment_operator(source, node.token);
        if !logical_assignment(op) { return AssignmentArray {}; }
        // The truthy branch of &&= produces the right operand. In
        // particular, an empty array there retains its never element type.
        if op == '&' { return primitive_array_input(checker, source, owner, node.right); }
        let start, end, _ = expression_annotation(checker, source, checker.declarations, expressions, owner, node.left);
        let span = contextual_type_span(checker, source, start, end);
        let part = nonnull_union_constituent(checker, source, span);
        if part.start < part.end { return assignment_array_type(checker, source, part.start, part.end); }
        return primitive_array_input(checker, source, owner, node.left);
    }
    var literal = index;
    if node.kind != ExpressionKind.Array {
        let start, end, initializer = expression_annotation(checker, source, checker.declarations, expressions, owner, index);
        if start < end { return assignment_array_type(checker, source, start, end); }
        literal = if initializer >= 0 { initializer } else if node.kind == ExpressionKind.Leaf {
            prior_variable_initializer(checker, source, expressions, owner, index, node.token.start, false)
        } else { -1 };
        if literal < 0 { return AssignmentArray {}; }
        literal = ungroup(expressions, literal);
    }
    let array .= expressions[literal];
    if array.kind != ExpressionKind.Array { return AssignmentArray {}; }
    // An unannotated empty variable can grow with each write, whereas a
    // standalone [] expression in strict mode has element type never.
    if array.left < 0 {
        let evolving = index != literal && node.kind == ExpressionKind.Leaf && checker.no_implicit_any;
        return AssignmentArray { array: true, types: if evolving || !checker.strict_null_checks { TYPE_UNKNOWN } else { TYPE_NEVER } };
    }
    var types = TYPE_UNKNOWN;
    var item = array.left;
    while item >= 0 {
        let entry .= expressions[item];
        if entry.left < 0 || spells(source, entry.token, "...") { return AssignmentArray { array: true }; }
        let element = if owner >= 0 && undefined_guard(checker, source, checker.declarations[owner], expressions, entry.left) {
            TYPE_UNDEFINED
        } else { evolving_element(source, expressions, entry.left) };
        if element == TYPE_ALL || (!checker.strict_null_checks && (element & TYPE_NULLISH) != 0) {
            return AssignmentArray { array: true };
        }
        types |= element;
        item = entry.right;
    }
    return AssignmentArray { array: true, types: types };
}

struct BuiltinMethodSignature {
    first: u8 = TYPE_UNKNOWN,
    second: u8 = TYPE_UNKNOWN,
    rest: u8 = TYPE_UNKNOWN,
    minimum: i32 = 0,
    maximum: i32 = -1,
    result: u8 = TYPE_UNKNOWN,
    overloaded: bool = false,
    prototype_argument: bool = false,
    forwarded_function: i64 = -1,
}

fn check_object_prototype(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                          value: i64, actual: u8) {
    let types = if checker.strict_null_checks { actual } else { actual & ~TYPE_NULLISH };
    if types == TYPE_NULL || types == TYPE_NEVER || (actual != TYPE_UNKNOWN && types == TYPE_UNKNOWN) { return; }
    let expressions = checker.expressions;
    let input = ungroup(expressions, value);
    let symbol = if types == TYPE_UNKNOWN { symbol_source(checker, source, owner, input) } else { SymbolSource.None };
    let unknown = types == TYPE_UNKNOWN && symbol == SymbolSource.None;
    if unknown && unknown_binding_type(checker, source, checker.declarations, expressions, owner, input) != UnknownBindingType.Unknown &&
       !expression_has_unknown_type(checker, source, checker.declarations, expressions, owner, input) { return; }
    var display = Diagnostics {};
    if unknown { display.text.append("unknown"); }
    else { symbol_operand_name(checker, source, input, symbol, types, true, display); }
    let nullable = checker.strict_null_checks && (unknown || (types & (TYPE_UNDEFINED | TYPE_VOID)) != 0 ||
                                                  (types != TYPE_UNKNOWN && (types & (types - 1)) != 0));
    let target = if nullable { "object | null" } else { "object" };
    report_assignment_difference(checker, source, path, expression_start(expressions, input), display.text, target, true);
    append_union_mismatch(checker.diagnostics, types, TYPE_NULL, false,
                          if (types & (TYPE_UNDEFINED | TYPE_VOID)) != 0 { target } else { "object" });
}

fn array_method_signature(checker: Checker&, source: const u8[:], owner: i64,
                          callee: const Expression&, call: const Expression&, name: const u8[:]) -> BuiltinMethodSignature {
    let empty = BuiltinMethodSignature {};
    if !contains_sorted_name("at copyWithin fill includes indexOf join lastIndexOf pop push reverse shift slice splice toReversed toSpliced unshift with", name) ||
       augmented_array(checker) { return empty; }
    if ((name == "fill" || name == "copyWithin") && (checker.libraries & LIB_ES2015_CORE) == 0) ||
       (name == "at" && (checker.libraries & LIB_ARRAY_AT) == 0) ||
       (name == "includes" && (checker.libraries & LIB_ARRAY_INCLUDES) == 0) ||
       ((name == "with" || name == "toSpliced" || name == "toReversed") && (checker.libraries & LIB_ARRAY_COPY) == 0) {
        return empty;
    }
    let array = primitive_array_input(checker, source, owner, callee.left);
    if !array.array || (array.frozen && mutable_array_method(name)) { return empty; }
    let optional = if checker.strict_null_checks { TYPE_UNDEFINED } else { TYPE_UNKNOWN };
    let number = TYPE_NUMBER | optional;
    var item = array.types;
    let input = ungroup(checker.expressions, callee.left);
    if input < checker.saved_facts.len {
        let elements = checker.saved_facts[input].fact.evolving_elements & TYPE_ALL;
        if elements != TYPE_UNKNOWN && elements != TYPE_ALL { item = elements; }
    }
    var signature = empty;
    if name == "push" || name == "unshift" {
        signature = BuiltinMethodSignature { first: array.types, second: array.types, rest: array.types, maximum: -1, result: TYPE_NUMBER };
    } else if name == "splice" || name == "toSpliced" {
        signature = BuiltinMethodSignature { first: TYPE_NUMBER, second: TYPE_NUMBER, rest: item, minimum: 1,
                                           maximum: -1, overloaded: call.alternate == 2 };
    } else if name == "fill" {
        signature = BuiltinMethodSignature { first: item, second: number, rest: number, minimum: 1, maximum: 3 };
    } else if name == "with" {
        signature = BuiltinMethodSignature { first: TYPE_NUMBER, second: item, minimum: 2, maximum: 2 };
    } else if name == "copyWithin" {
        signature = BuiltinMethodSignature { first: TYPE_NUMBER, second: TYPE_NUMBER, rest: number, minimum: 2, maximum: 3 };
    } else if name == "slice" {
        signature = BuiltinMethodSignature { first: number, second: number, maximum: 2 };
    } else if name == "at" || name == "pop" || name == "shift" {
        let count: i32 = if name == "at" { 1 } else { 0 };
        signature = BuiltinMethodSignature { first: TYPE_NUMBER, minimum: count, maximum: count,
                                           result: if checker.strict_null_checks { union_types(item, optional) } else { item } };
    } else if name == "join" {
        signature = BuiltinMethodSignature { first: TYPE_STRING | optional, maximum: 1, result: TYPE_STRING };
    } else if name == "indexOf" || name == "lastIndexOf" || name == "includes" {
        signature = BuiltinMethodSignature { first: item, second: number, minimum: 1, maximum: 2,
                                           result: if name == "includes" { TYPE_BOOLEAN } else { TYPE_NUMBER } };
    }
    return signature;
}

fn builtin_method_signature(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                            index: i64, call: const Expression&, report: bool) -> BuiltinMethodSignature {
    let callee .= checker.expressions[index];
    let key = member_key(checker.expressions, index);
    let name = object_member_name(source, key);
    var signature = BuiltinMethodSignature {};
    if name == "call" && checker.namespace_declarations.count > 0 && callee.kind == ExpressionKind.Property {
        let target = namespace_function_target(checker, source, owner, callee);
        if target < 0 { return signature; }
        // Function.call requires thisArg. Strict calls infer the remaining
        // arguments from the last overload, omitting any explicit this parameter.
        signature.minimum = 1;
        if checker.strict_bind_call_apply && call.alternate > 0 {
            var selected = target;
            for &item, position in checker.declarations {
                if namespace_overload(checker, source, target, item) { selected = position; }
            }
            let function .= checker.declarations[selected];
            let start = runtime_parameters(source, checker.parameters, function);
            signature.minimum += max(0, function.minimum_arguments - (start - function.parameter_start)) as i32;
            if !function.rest_parameter { signature.maximum = 1 + (function.parameter_end - start) as i32; }
            if start > function.parameter_start { signature.first = checker.parameter_types[function.parameter_start]; }
            if call.spread_arguments {
                if report && !function.rest_parameter {
                    check_spread_arguments(checker, source, path, owner, call, callee.token.start, -1,
                                           signature.minimum, signature.maximum, false, Span { start: 0, end: 0 }, CallableArity {});
                }
                return signature;
            }
            signature.forwarded_function = selected;
        }
    } else if name == "charAt" || name == "charCodeAt" {
        if contains(checker.interface_heads, "String") || global_binding(checker, "String").has_type ||
           !string_receiver(checker, source, checker.declarations, checker.expressions, owner, callee.left) {
            return signature;
        }
        signature = BuiltinMethodSignature { first: TYPE_NUMBER, minimum: 1, maximum: 1,
                                             result: if name == "charAt" { TYPE_STRING } else { TYPE_NUMBER } };
    } else if report && name == "defineProperty" && !call.spread_arguments && call.alternate == 3 &&
              !contains(checker.interface_heads, "ObjectConstructor") && !contains(checker.interface_heads, "ThisType") &&
              !global_binding(checker, "ObjectConstructor").has_type &&
              standard_static_receiver(checker, source, checker.declarations, checker.expressions, owner, callee.left, "Object") {
        let args = checker.expressions;
        let descriptor = args[args[call.right].right].right;
        check_descriptor_keys(checker, source, path, args[ungroup(args, args[descriptor].left)], "PropertyDescriptor & ThisType<any>");
    } else if name == "create" && !contains(checker.interface_heads, "ObjectConstructor") &&
              standard_static_receiver(checker, source, checker.declarations, checker.expressions, owner, callee.left, "Object") {
        signature = BuiltinMethodSignature { minimum: 1, maximum: 2, prototype_argument: true };
    } else if callee.kind == ExpressionKind.Property {
        signature = array_method_signature(checker, source, owner, callee, call, name);
    }
    if call.spread_arguments && signature.maximum >= 0 { return BuiltinMethodSignature { result: signature.result }; }
    if report && !call.spread_arguments && (call.alternate < signature.minimum ||
       (signature.maximum >= 0 && call.alternate > signature.maximum)) {
        let extra = call.alternate > signature.maximum && signature.maximum >= 0;
        var arg = call.right;
        if extra { for position in signature.maximum { arg = checker.expressions[arg].right; } }
        let start = if callee.kind == ExpressionKind.Property { callee.token.start } else { expression_start(checker.expressions, index) };
        seek_diagnostic(checker, source, if extra { checker.expressions[arg].token.start } else { start });
        if signature.maximum < 0 {
            report_minimum_argument_count(checker.diagnostics, path, checker.position, signature.minimum, call.alternate);
        } else {
            report_argument_count(checker.diagnostics, path, checker.position, signature.minimum, signature.maximum, call.alternate);
        }
        checker.failed = true;
        return BuiltinMethodSignature { result: signature.result };
    }
    return signature;
}

fn append_assignment_array(checker: Checker&, source: const u8[:], display: Diagnostics&, value: AssignmentArray) {
    if value.alias >= 0 {
        append_token(source, checker.type_members[value.alias].token, display.text);
        return;
    }
    if value.frozen { display.text.append("readonly "); }
    let grouped = value.array && (value.types & (value.types - 1)) != 0;
    if grouped { display.text.push('('); }
    append_type(display, value.types);
    if grouped { display.text.push(')'); }
    if value.array { display.text.append("[]"); }
}

fn assignment_class(checker: Checker&, source: const u8[:], span: Span) -> i64, bool, bool {
    if span.start < 0 || span.start >= span.end { return -1, false, false; }
    let members = checker.type_members;
    let projection = inference_projection(checker, source, members, span.start, span.end);
    let frozen = projection.kind == InferenceShapeKind.ReadonlyArray;
    let array = frozen || projection.kind == InferenceShapeKind.Array;
    let first = if array { projection.start } else { span.start };
    let end = if array { projection.end } else { span.end };
    if first + 1 != end { return -1, false, false; }
    let item .= members[first];
    if item.kind != TypeSyntaxKind.Name || item.keyof || item.base_end != end { return -1, false, false; }
    let name = source[item.token.start..item.token.end];
    let local = get(checker.aliases, name);
    if local == null || !checker.declarations[local].class_declaration || checker.declarations[local].generic_count > 0 ||
       declared_type_parameter(checker, source, name) { return -1, false, false; }
    return checker.declaration_base + local, array, frozen;
}

// Symbol.iterator cannot supply a missing string property. Other unresolved
// keys or an unknown base still make a negative lookup inconclusive.
fn known_instance_keys(checker: Checker&, source: const u8[:], instance: i64) -> bool {
    if checker.class_members_complete { return true; }
    let local = instance - checker.declaration_base;
    if local < 0 || local >= checker.declarations.len || checker.declarations[local].initializer >= 0 { return false; }
    let iterator = class_own_iterator(checker, source, local, false);
    if iterator < 0 { return false; }
    for index in local + 1..local + 1 + checker.declarations[local].class_member_count {
        if index != iterator && checker.declarations[index].computed_key >= 0 { return false; }
    }
    return true;
}

recursive fn append_binding_tuple(source: const u8[:], expressions: const Expression[:], pattern: i64,
                                  display: Diagnostics&) -> bool {
    if pattern < 0 || expressions[pattern].kind != ExpressionKind.Array { return false; }
    var next = expressions[pattern].left;
    // An empty pattern or a lone rest element accepts an iterable.
    if next < 0 || spells(source, expressions[next].token, "...") { return false; }
    display.text.push('[');
    while next >= 0 {
        let part .= expressions[next];
        if part.left < 0 || expressions[part.left].kind == ExpressionKind.Leaf {
            display.text.append(if spells(source, part.token, "...") { "...any[]" } else { "any" });
        } else if !append_binding_tuple(source, expressions, part.left, display) { return false; }
        next = part.right;
        if next >= 0 { display.text.append(", "); }
    }
    display.text.push(']');
    return true;
}

// A Map argument supplies the collection itself. A spread supplies one
// [key, value] tuple per entry, checked against the rest element type.
fn check_map_tuple_argument(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                            call: const Expression&, spread: bool, target: Span, binding: i64, offset: i64) -> bool {
    let expressions = checker.expressions;
    if call.kind != ExpressionKind.Call || !call.construct || call.spread_arguments ||
       !standard_static_receiver(checker, source, checker.declarations, expressions, owner, call.left, "Map") { return false; }
    let empty = call.type_arguments == 0 && call.alternate == 0;
    var key = TYPE_UNKNOWN;
    var value = TYPE_UNKNOWN;
    if call.type_arguments == 2 {
        let args = collection_arguments(checker, CollectionKind.Map, call.type_start, call.type_end);
        key = map_primitive_type(checker, source, args.key);
        value = map_primitive_type(checker, source, args.value);
    } else if call.type_arguments == 0 && call.alternate == 1 && expressions[call.right].left >= 0 {
        key, value = map_entry_types(checker, source, owner, expressions[call.right].left);
    }
    if !empty && (key == TYPE_UNKNOWN || value == TYPE_UNKNOWN) { return false; }
    var wanted = Diagnostics {};
    if target.start == target.end {
        if spread || !append_binding_tuple(source, expressions, binding, wanted) { return false; }
    } else if !append_tuple_diagnostic(checker, source, target, wanted) { return false; }
    var actual = Diagnostics {};
    var detail = Diagnostics {};
    if spread {
        let tuple = tuple_shape(checker, source, target, -1, false);
        if tuple.syntax.start == tuple.syntax.end { return false; }
        let entry: u8[2] = [key, value];
        let pair = AssignmentTuple { required: 2, fixed: 2 };
        if !tuple_assignment_difference(checker, source, pair, tuple, detail, entry) { return false; }
        actual.text.push('[');
        if empty { actual.text.append("any, any"); }
        else {
            append_type(actual, key);
            actual.text.append(", ");
            append_type(actual, value);
        }
        actual.text.push(']');
    } else if empty { actual.text.append("Map<any, any>"); }
    else { append_collection_type(actual, "Map", true, key, value); }
    report_assignment_difference(checker, source, path, offset, actual.text, wanted.text, true);
    checker.diagnostics.text.append(detail.text);
    return true;
}

// A binding pattern gives nested arrays a tuple context. Other array
// elements widen as usual, including arrays past the final fixed slot.
recursive fn append_argument_array(checker: Checker&, source: const u8[:],
                                   index: i64, display: Diagnostics&, depth: i64) -> bool {
    if depth <= 0 { return false; }
    let expressions = checker.expressions;
    let array .= expressions[index];
    var child = array.left;
    if child < 0 || expressions[child].left < 0 ||
       expressions[ungroup(expressions, expressions[child].left)].kind != ExpressionKind.Array {
        return append_nested_array(checker, source, child, false, display);
    }
    let start = display.text.len;
    while child >= 0 {
        let item .= expressions[child];
        if item.left < 0 || spells(source, item.token, "...") { return false; }
        let value = ungroup(expressions, item.left);
        let previous = display.text.len;
        if expressions[value].kind != ExpressionKind.Array ||
           !append_argument_array(checker, source, value, display, depth - 1) { return false; }
        if previous > start {
            if display.text[start..previous] != display.text[previous..] { return false; }
            display.text.resize(previous);
        }
        child = item.right;
    }
    display.text.append("[]");
    return true;
}

recursive fn check_tuple_argument_literal(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                                          index: i64, target: Span, binding: i64, argument: bool,
                                          display: Diagnostics&, annotated: const u8[:], depth: i64 = 12) -> bool, bool {
    if depth <= 0 { return false, false; }
    let expressions = checker.expressions;
    let nodes = checker.type_members;
    let inferred = target.start >= target.end;
    var length = 0;
    var required = 0;
    var rest = false;
    var part = -1;
    if inferred {
        if binding < 0 || expressions[binding].kind != ExpressionKind.Array { return false, false; }
        part = expressions[binding].left;
        var field = part;
        while field >= 0 {
            if spells(source, expressions[field].token, "...") { rest = true; break; }
            length += 1;
            field = expressions[field].right;
        }
        required = length;
    } else {
        if nodes[target.start].kind != TypeSyntaxKind.Tuple || nodes[target.start].base_end != target.end { return false, false; }
        let shape = tuple_shape(checker, source, target, -1, false);
        if shape.syntax.start >= shape.syntax.end { return false, false; }
        length = shape.fixed;
        required = shape.required;
        rest = shape.unbounded;
        part = target.start + 1;
    }
    let array .= expressions[index];
    let start = display.text.len;
    if array.kind != ExpressionKind.Array {
        if argument || array.kind != ExpressionKind.Leaf { return false, false; }
        let types = literal_type(source, array.token);
        if types == TYPE_UNKNOWN { return false, false; }
        var wanted = Diagnostics {};
        if !append_binding_tuple(source, expressions, binding, wanted) { return false, false; }
        append_type(display, types);
        report_assignment_difference(checker, source, path, array.token.start, display.text[start..], wanted.text, false);
        return true, true;
    }
    var item = array.left;
    var count = 0;
    var incompatible = false;
    display.text.push('[');
    while item >= 0 {
        let entry .= expressions[item];
        if entry.left < 0 || spells(source, entry.token, "...") { return false, incompatible; }
        if count > 0 { display.text.append(", "); }
        let child = ungroup(expressions, entry.left);
        let value .= expressions[child];
        let nested = if inferred && part >= 0 { expressions[part].left } else { -1 };
        if nested >= 0 && expressions[nested].kind == ExpressionKind.Array {
            let complete, failed = check_tuple_argument_literal(checker, source, path, owner, child, target,
                                                                  nested, false, display, "", depth - 1);
            incompatible = incompatible || failed;
            if !complete { return false, incompatible; }
        } else if value.kind == ExpressionKind.Array {
            if !inferred && count < length && nodes[part + 1].kind == TypeSyntaxKind.Tuple &&
               nodes[part + 1].base_end == nodes[part].end {
                if !append_nested_array(checker, source, value.left, true, display) { return false, incompatible; }
            } else if !append_argument_array(checker, source, child, display, depth) { return false, incompatible; }
        } else if value.kind == ExpressionKind.Object {
            if !append_closed_index_object(checker, source, expressions, child, false, display, 6, owner) { return false, incompatible; }
        } else {
            let types = evolving_element(source, expressions, child);
            if types == TYPE_ALL { return false, incompatible; }
            if !inferred && count < length && ((types == TYPE_BOOLEAN && spells(source, nodes[part + 1].token, "boolean")) ||
               literal_type(source, nodes[part + 1].token) == types) {
                append_token(source, value.token, display.text);
            } else { append_type(display, types); }
        }
        if inferred && part >= 0 { part = expressions[part].right; }
        else if !inferred && part < target.end { part = nodes[part].end; }
        count += 1;
        item = entry.right;
    }
    display.text.push(']');
    // Element errors take precedence over a length mismatch at the call site.
    if incompatible || (count >= required && (rest || count <= length)) { return true, incompatible; }
    var wanted = Diagnostics {};
    if inferred && !append_binding_tuple(source, expressions, binding, wanted) { return false, false; }
    report_assignment_difference(checker, source, path, array.token.start, display.text[start..],
                                 if inferred { wanted.text[..] } else { annotated }, argument);
    append_tuple_length_difference(checker.diagnostics, count, required, length);
    return true, true;
}

fn default_tuple_length(checker: Checker&, source: const u8[:], path: const u8[:], binding: i64,
                        initial: i64, input: i64, argument: bool) -> bool {
    let expressions = checker.expressions;
    var part = expressions[binding].left;
    var value = expressions[initial].left;
    var length = 0;
    while value >= 0 {
        if part >= 0 {
            if spells(source, expressions[part].token, "...") { return false; }
            part = expressions[part].right;
        }
        length += 1;
        value = expressions[value].right;
    }
    if part >= 0 { return false; }
    var item = expressions[input].left;
    var count = 0;
    while item >= 0 { count += 1; item = expressions[item].right; }
    if count == length { return false; }
    var supplied = Diagnostics {};
    var target = Diagnostics {};
    if !append_nested_array(checker, source, expressions[input].left, true, supplied) ||
       !append_nested_array(checker, source, expressions[initial].left, true, target, true) { return false; }
    report_assignment_difference(checker, source, path, expressions[input].token.start, supplied.text, target.text, argument);
    append_tuple_length_difference(checker.diagnostics, count, length, length);
    return true;
}

// An array default normally widens to a common element type. A destructuring
// pattern instead supplies a tuple context to the corresponding initializer.
recursive fn check_default_array_elements(checker: Checker&, source: const u8[:], path: const u8[:], declaration: i64,
                                          binding: i64, initial: i64, input: i64, argument: bool, depth: i64 = 12) -> bool {
    let expressions = checker.expressions;
    if depth <= 0 || expressions[initial].kind != ExpressionKind.Array { return false; }
    let tuple = binding >= 0 && expressions[binding].kind == ExpressionKind.Array && expressions[binding].left >= 0;
    var part = if tuple { expressions[binding].left } else { -1 };
    var value = expressions[initial].left;
    var expected = if tuple { TYPE_UNKNOWN } else { primitive_array_input(checker, source, declaration, initial).types };
    if !tuple && expected == TYPE_UNKNOWN { return false; }
    var item = expressions[input].left;
    var failed = false;
    while item >= 0 {
        let entry .= expressions[item];
        if entry.left < 0 || spells(source, entry.token, "...") { break; }
        let child = ungroup(expressions, entry.left);
        if tuple {
            if part >= 0 && spells(source, expressions[part].token, "...") { break; }
            if value < 0 {
                // Only the optional parameter itself has an undefined constituent.
                if part >= 0 || !argument || !checker.strict_null_checks { break; }
                expected = TYPE_UNDEFINED;
            } else {
                let element .= expressions[value];
                if element.left < 0 || spells(source, element.token, "...") { break; }
                let index = ungroup(expressions, element.left);
                if expressions[index].kind == ExpressionKind.Array && expressions[child].kind == ExpressionKind.Array {
                    let nested = if part >= 0 { expressions[part].left } else { -1 };
                    if check_default_array_elements(checker, source, path, declaration, nested, index, child, false, depth - 1) {
                        failed = true;
                    }
                }
                expected = if undefined_guard(checker, source, checker.declarations[declaration], expressions, index) {
                    TYPE_UNDEFINED
                } else { evolving_element(source, expressions, index) };
                if !checker.strict_null_checks && (expected & TYPE_NULLISH) != 0 { expected = TYPE_ALL; }
                value = element.right;
            }
            if part >= 0 { part = expressions[part].right; }
        }
        let types = evolving_element(source, expressions, child);
        if expected != TYPE_ALL && types != TYPE_ALL && !assignable(types, expected, checker.strict_null_checks) {
            let token = expressions[child].token;
            let label = if types == TYPE_BOOLEAN && expected == TYPE_UNDEFINED { source[token.start..token.end] } else { "" };
            seek_diagnostic(checker, source, expression_start(expressions, entry.left));
            report_type_mismatch(checker.diagnostics, path, checker.position, types, expected, false, label);
            checker.failed = true;
            failed = true;
        }
        item = entry.right;
    }
    return failed || (tuple && (item >= 0 || value >= 0) &&
                      default_tuple_length(checker, source, path, binding, initial, input, argument));
}

fn check_array_argument_literal(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                                declaration: i64, formal: const Parameter&, input: i64) -> bool {
    let expressions = checker.expressions;
    let target = Span { start: formal.type_start, end: formal.type_end };
    if target.start < target.end || formal.default_value < 0 {
        var wanted = Diagnostics {};
        if target.start < target.end && (checker.type_members[target.start].kind != TypeSyntaxKind.Tuple ||
           checker.type_members[target.start].base_end != target.end || !append_tuple_diagnostic(checker, source, target, wanted)) {
            return false;
        }
        var display = Diagnostics {};
        let _, failed = check_tuple_argument_literal(checker, source, path, owner, input, target, formal.binding,
                                                      true, display, wanted.text);
        return failed;
    }
    if declaration < 0 { return false; }
    let initial = ungroup(expressions, formal.default_value);
    return check_default_array_elements(checker, source, path, declaration, formal.binding, initial, input, true);
}

fn instance_array_members(checker: Checker&, source: const u8[:], instance: i64) -> bool, bool {
    collect_class_members(checker, instance);
    if !known_instance_keys(checker, source, instance) { return false, false; }
    let range = checker.class_members_range;
    var length = false;
    for &member in checker.class_members[range.start..range.end] {
        if member.static_member { continue; }
        if member.name == "length" { length = true; }
        else if contains_sorted_name(ARRAY_MEMBERS, member.name) { return false, false; }
    }
    return true, length;
}

fn check_instance_argument(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                           formal: const Parameter&, argument: const Expression&, spread: bool, position: i64) -> bool {
    let nodes = checker.type_members;
    let expressions = checker.expressions;
    var target = Span { start: formal.type_start, end: formal.type_end };
    var binding = formal.binding;
    if formal.rest && target.start == target.end {
        if spread || binding < 0 || expressions[binding].kind != ExpressionKind.Array { return false; }
        var item = expressions[binding].left;
        for i in position {
            if item < 0 { return false; }
            item = expressions[item].right;
        }
        if item < 0 || spells(source, expressions[item].token, "...") { return false; }
        binding = expressions[item].left;
    } else if formal.rest {
        let list = inference_projection(checker, source, nodes, target.start, target.end);
        if list.kind != InferenceShapeKind.Array && list.kind != InferenceShapeKind.ReadonlyArray { return false; }
        target = Span { start: list.start, end: list.end };
        while target.start < target.end && nodes[target.start].kind == TypeSyntaxKind.Group &&
              nodes[target.start].base_end == target.end { target.start += 1; }
    }
    let inferred = target.start == target.end;
    if inferred && (binding < 0 || formal.default_value >= 0) { return false; }
    let tuple = !inferred && nodes[target.start].kind == TypeSyntaxKind.Tuple && nodes[target.start].base_end == target.end;
    let array = inference_projection(checker, source, nodes, target.start, target.end);
    let frozen = array.kind == InferenceShapeKind.ReadonlyArray;
    let list = array.kind == InferenceShapeKind.Array || frozen;
    if !formal.rest && !inferred && !tuple && !list { return false; }
    let input = ungroup(expressions, argument.left);
    let offset = if spread { argument.token.start } else { expression_start(expressions, argument.left) };
    if (tuple || inferred) &&
       check_map_tuple_argument(checker, source, path, owner, expressions[input], spread, target, binding, offset) {
        return true;
    }
    var instance = -1;
    if spread {
        instance = class_iterator_result(checker, source, expressions, owner, input).instance;
    } else {
        var annotation = Span { start: 0, end: 0 };
        let origin, _ = class_instance_origin(checker, source, expressions, owner, input, annotation);
        instance = origin;
    }
    let local = instance - checker.declaration_base;
    if local < 0 || local >= checker.declarations.len { return false; }
    let declaration .= checker.declarations[local];
    if !declaration.class_declaration || declaration.generic_count > 0 { return false; }
    if !list && !tuple && !inferred {
        let required, _, _ = assignment_class(checker, source, target);
        return required >= 0 && check_instance_assignment(checker, source, path, instance, required, offset, true);
    }
    if declaration.initializer >= 0 || augmented_array(checker) { return false; }
    let known, length = instance_array_members(checker, source, instance);
    if !known { return false; }
    let name = source[declaration.name.start..declaration.name.end];
    var wanted = Diagnostics {};
    if list {
        if !append_jsx_prop_annotation(checker, source, checker.declarations, target, false, wanted) { return false; }
        let iterable = class_own_iterator(checker, source, local, false) >= 0;
        seek_diagnostic(checker, source, offset);
        append_diagnostic_position(checker.diagnostics, path, checker.position);
        append_missing_array_properties(checker, checker.diagnostics, name, wanted.text, frozen, false, length, iterable);
        checker.failed = true;
    } else {
        if inferred {
            if !append_binding_tuple(source, expressions, binding, wanted) { return false; }
        } else if !append_tuple_diagnostic(checker, source, target, wanted) { return false; }
        report_assignment_difference(checker, source, path, offset, name, wanted.text, true);
    }
    return true;
}

// A class instance has no primitive type mask. Keep its identity when
// projecting an iterator into individual destinations and a final rest array.
fn check_iterator_instance_target(checker: Checker&, source: const u8[:], path: const u8[:],
                                  owner: i64, index: i64, instance: i64, rest: bool) {
    let expressions = checker.expressions;
    let item .= expressions[index];
    if item.kind != ExpressionKind.Leaf { return; }
    let name = class_display_name(checker, instance);
    if name.len == 0 || checker.all_declarations[instance].generic_count != 0 { return; }
    let start, end, _ = expression_annotation(checker, source, checker.declarations, expressions, owner, index);
    var target = assignment_array_type(checker, source, start, end);
    let unchecked = !rest && checker.strict_null_checks && checker.no_unchecked_indexed_access;
    var wanted = Diagnostics {};
    if target.types == TYPE_UNKNOWN {
        let required, array, frozen = assignment_class(checker, source, Span { start: start, end: end });
        if required < 0 { return; }
        if !unchecked {
            if rest == array && instance >= checker.declaration_base && instance < checker.declaration_base + checker.declarations.len {
                check_instance_assignment(checker, source, path, instance, required, item.token.start, false, array, false, frozen);
            }
            return;
        }
        if frozen { wanted.text.append("readonly "); }
        append_token(source, checker.all_declarations[required].name, wanted.text);
        if array { wanted.text.append("[]"); }
    } else {
        if (target.types & (TYPE_VOID | TYPE_NEVER | TYPE_NULLISH)) != 0 { return; }
        append_assignment_array(checker, source, wanted, target);
    }
    // Aliases label the outer error. Nested diagnostics use the underlying array.
    let alias = target.alias >= 0;
    target.alias = -1;
    if !rest && !unchecked && target.array {
        if augmented_array(checker) { return; }
        collect_class_members(checker, instance);
        if !checker.class_members_complete { return; }
        let range = checker.class_members_range;
        var length = false;
        var shared = false;
        for &member in checker.class_members[range.start..range.end] {
            if member.static_member { continue; }
            if member.name == "length" { length = true; }
            else if contains_sorted_name(ARRAY_MEMBERS, member.name) { shared = true; }
        }
        if shared { return; }
        if alias {
            report_assignment_difference(checker, source, path, item.token.start, name, wanted.text, false);
            wanted.text.clear();
            append_assignment_array(checker, source, wanted, target);
        } else {
            seek_diagnostic(checker, source, item.token.start);
            append_diagnostic_position(checker.diagnostics, path, checker.position);
        }
        append_missing_array_properties(checker, checker.diagnostics, name, wanted.text, target.frozen, alias, length);
        checker.failed = true;
        return;
    }
    var supplied = Diagnostics {};
    supplied.text.append(name);
    if rest { supplied.text.append("[]"); }
    if unchecked { supplied.text.append(" | undefined"); }
    report_assignment_difference(checker, source, path, item.token.start, supplied.text, wanted.text, false);
    if unchecked || (rest && target.array) {
        let message = checker.diagnostics;
        message.text.append("  Type '");
        message.text.append(if unchecked { "undefined" } else { name });
        message.text.append("' is not assignable to type '");
        if unchecked && alias { append_assignment_array(checker, source, message, target); }
        else if unchecked { message.text.append(wanted.text); }
        else { append_type(message, target.types); }
        message.text.append("'.\n");
    }
}

fn single_instance_method(checker: Checker&, source: const u8[:], parent: i64, name: const u8[:]) -> i64 {
    var found = -1;
    for i in parent + 1..parent + 1 + checker.all_declarations[parent].class_member_count {
        let member .= checker.all_declarations[i];
        if member.static_member || !member.function_declaration || member.computed_key >= 0 ||
           object_member_name(source, member.name) != name { continue; }
        if found >= 0 { return -1; }
        found = i;
    }
    return found;
}

fn method_annotation(checker: Checker&, source: const u8[:], generic: Span, arguments: Span, annotation: Span) -> Span {
    let ordinal = type_parameter_index(source, checker.type_members, generic, annotation);
    if ordinal < 0 || ordinal >= arguments.end - arguments.start { return annotation; }
    return Span { start: arguments.start + ordinal, end: arguments.start + ordinal + 1 };
}

fn assignment_method(checker: Checker&, source: const u8[:], parent: i64, arguments: Span,
                     index: i64, display: Diagnostics&, atoms: i64[>..]&, qualify: bool = false) -> bool {
    let class .= checker.all_declarations[parent];
    let method .= checker.all_declarations[index];
    if !method.function_declaration || method.static_member || method.accessor != 0 || method.computed_key >= 0 ||
       method.generic_count > 0 || method.async_function || method.generator || method.rest_parameter ||
       is_constructor(source, method) { return false; }
    let visibility, _ = member_modifiers(source, method.statement_start, method.name.start);
    if visibility == 1 { return false; }
    let generic = Span { start: class.generic_start, end: class.generic_end };
    display.text.push('(');
    for i in method.parameter_start..method.parameter_end {
        let parameter .= checker.parameters[i];
        let annotation = method_annotation(checker, source, generic, arguments,
                                           Span { start: parameter.type_start, end: parameter.type_end });
        if parameter.binding >= 0 || spells(source, parameter.name, "this") { return false; }
        let origin = qualified_signature_enum(checker, source, annotation);
        if origin < 0 {
            if !signature_atom(checker, annotation) { return false; }
            let kind = annotation_member_type(source, checker.type_members[annotation.start].token);
            if kind != TYPE_NUMBER && kind != TYPE_STRING && kind != TYPE_BOOLEAN { return false; }
        } else if parameter.optional || parameter.default_value >= 0 { return false; }
        atoms.push(annotation.start);
        if i > method.parameter_start { display.text.append(", "); }
        append_token(source, parameter.name, display.text);
        display.text.append(if parameter.optional || parameter.default_value >= 0 { "?: " } else { ": " });
        if origin >= 0 {
            let definition = get(checker.enum_definitions, origin);
            if definition == null { return false; }
            append_enum_display(checker, definition, qualify, display.text, origin);
        } else if !append_signature_atom(checker, source, annotation, display) { return false; }
        if parameter.optional && parameter.default_value < 0 && checker.strict_null_checks { display.text.append(" | undefined"); }
    }
    display.text.append(") => ");
    if method.type_start < method.type_end {
        let result = method_annotation(checker, source, generic, arguments,
                                       Span { start: method.type_start, end: method.type_end });
        return append_signature_atom(checker, source, result, display);
    }
    if method.body < 0 { return false; }
    if checker.statements[method.body].child < 0 { display.text.append("void"); return true; }
    let returned = sole_block_return(checker, method.body);
    if returned < 0 { return false; }
    let literal = literal_assignment_field(checker, source, returned);
    if literal.array || (literal.types != TYPE_NUMBER && literal.types != TYPE_STRING && literal.types != TYPE_BOOLEAN) { return false; }
    append_type(display, literal.types);
    return true;
}

fn assignment_class_label(checker: Checker&, source: const u8[:], origin: i64, arguments: Span, label: Diagnostics&) -> bool {
    if origin < checker.declaration_base || origin >= checker.declaration_base + checker.declarations.len { return false; }
    let class .= checker.all_declarations[origin];
    if !class.class_declaration || class.generic_count != arguments.end - arguments.start { return false; }
    append_token(source, class.name, label.text);
    for i in arguments.start..arguments.end {
        label.text.append(if i == arguments.start { "<" } else { ", " });
        if !append_signature_atom(checker, source, Span { start: i, end: i + 1 }, label) { return false; }
    }
    if arguments.start < arguments.end { label.text.push('>'); }
    return true;
}

fn method_parameter_difference(checker: Checker&, source: const u8[:], instance: i64, target: i64,
                               supplied: i64, expected: i64, inputs: Span, outputs: Span, indent: const u8[:],
                               detail: Diagnostics&) -> bool {
    let actual .= checker.all_declarations[supplied];
    let required .= checker.all_declarations[expected];
    if actual.parameter_start == actual.parameter_end { return false; }
    var left = Diagnostics {};
    var right = Diagnostics {};
    var a: i64[>..] = [];
    var b: i64[>..] = [];
    if !assignment_method(checker, source, instance, inputs, supplied, left, a) ||
       !assignment_method(checker, source, target, outputs, expected, right, b) { return false; }
    var explanation = Diagnostics {};
    if actual.minimum_arguments > b.len {
        explanation.text.append("  Target signature provides too few arguments. Expected ");
        format(explanation.text, actual.minimum_arguments);
        explanation.text.append(" or more, but got ");
        format(explanation.text, b.len);
        explanation.text.append(".\n");
    } else {
        for n in 0..a.len {
            if n >= b.len { break; }
            let input .= checker.parameters[actual.parameter_start + n];
            let output .= checker.parameters[required.parameter_start + n];
            if checker.type_members[a[n]].kind == TypeSyntaxKind.Qualified ||
               checker.type_members[b[n]].kind == TypeSyntaxKind.Qualified {
                let from = qualified_signature_enum(checker, source, Span { start: b[n], end: checker.type_members[b[n]].end });
                let to = qualified_signature_enum(checker, source, Span { start: a[n], end: checker.type_members[a[n]].end });
                if from < 0 || to < 0 { return false; }
                var reason = Diagnostics {};
                if enum_signature_accepts(checker, to, from, false, reason) ||
                   enum_signature_accepts(checker, from, to, true, reason) { continue; }
                let x = get(checker.enum_definitions, from);
                let y = get(checker.enum_definitions, to);
                if x == null || y == null { return false; }
                let qualify = checker.published_sources[x.name.start..x.name.end] == checker.published_sources[y.name.start..y.name.end];
                append_parameter_conflict(source, input.name, output.name, explanation);
                explanation.text.append("    Type '");
                append_enum_display(checker, x, qualify, explanation.text, from);
                explanation.text.append("' is not assignable to type '");
                append_enum_display(checker, y, qualify, explanation.text, to);
                explanation.text.append("'.\n");
                if reason.text.len > 0 {
                    explanation.text.append("    ");
                    explanation.text.append(reason.text);
                }
                break;
            }
            if signature_atom_difference(checker, source, b[n], a[n], output.optional, input.optional,
                                          true, explanation, true, input.name, output.name) { break; }
        }
    }
    if explanation.text.len == 0 { return false; }
    // Disambiguate otherwise identical signatures by qualifying enum names.
    if left.text[..] == right.text[..] && checker.has_enum_bindings {
        left.text.clear();
        right.text.clear();
        a.clear();
        b.clear();
        if !assignment_method(checker, source, instance, inputs, supplied, left, a, true) ||
           !assignment_method(checker, source, target, outputs, expected, right, b, true) { return false; }
    }
    detail.text.append(left.text);
    detail.text.append("' is not assignable to type '");
    detail.text.append(right.text);
    detail.text.append("'.\n");
    var start = true;
    for byte in explanation.text {
        if start { detail.text.append(indent); }
        detail.text.push(byte);
        start = byte == 10;
    }
    return true;
}

fn interface_argument_method(checker: Checker&, source: const u8[:], argument: Span) -> i64 {
    let origin, _ = class_annotation_origin(checker, source, argument.start, argument.end);
    let local = origin - checker.declaration_base;
    if local < 0 || local >= checker.declarations.len || contains(checker.augmentation_heads, origin) { return -1; }
    let decl .= checker.declarations[local];
    if !decl.interface_type || decl.generic_count != 0 { return -1; }
    let fields = declaration_type_shape(checker.type_members, decl);
    if fields.start >= fields.end { return -1; }
    let field .= checker.type_members[fields.start];
    if field.kind != TypeSyntaxKind.ObjectProperty || field.end != fields.end || field.optional { return -1; }
    let signature = callable_annotation(checker, source, fields.start + 1, field.end);
    if signature.generic_count != 0 || signature.parameters.start != signature.parameters.end ||
       !signature_atom(checker, signature.returns) { return -1; }
    return fields.start;
}

// A method may drop a parameter on one override and introduce an optional
// parameter on the next. Compare the two assigned types even along a base chain.
fn check_class_method_assignment(checker: Checker&, source: const u8[:], path: const u8[:], offset: i64,
                                  instance: i64, target: i64, inputs: Span, outputs: Span, argument: bool) -> bool {
    if instance < 0 || target < 0 || (instance == target && inputs.start == inputs.end) { return false; }
    var from = Diagnostics {};
    var to = Diagnostics {};
    if !assignment_class_label(checker, source, instance, inputs, from) ||
       !assignment_class_label(checker, source, target, outputs, to) { return false; }
    // A class that exposes T compares its type arguments before comparing
    // the class members themselves. Preserve the nested method explanation.
    if instance == target && inputs.start + 1 == inputs.end && outputs.start + 1 == outputs.end &&
       instance_exposes_parameter(checker, source, target - checker.declaration_base) {
        let left = interface_argument_method(checker, source, inputs);
        let right = interface_argument_method(checker, source, outputs);
        let nodes = checker.type_members;
        var detail = Diagnostics {};
        if left >= 0 && right >= 0 && left != right &&
           object_member_name(source, nodes[left].token) == object_member_name(source, nodes[right].token) &&
           inherited_signature_difference(checker, source, nodes[left], nodes[right], detail) {
            report_assignment_difference(checker, source, path, offset, from.text, to.text, argument);
            let message = checker.diagnostics;
            message.text.append("  Type '");
            append_token(source, nodes[inputs.start].token, message.text);
            message.text.append("' is not assignable to type '");
            append_token(source, nodes[outputs.start].token, message.text);
            message.text.append("'.\n    ");
            var newline = false;
            for byte in detail.text {
                if newline { message.text.append("  "); }
                message.text.push(byte);
                newline = byte == 10;
            }
            return true;
        }
    }
    for i in target + 1..target + 1 + checker.all_declarations[target].class_member_count {
        let required .= checker.all_declarations[i];
        if !required.function_declaration || required.static_member || required.computed_key >= 0 { continue; }
        let name = object_member_name(source, required.name);
        let found = single_instance_method(checker, source, instance, name);
        if found < 0 || single_instance_method(checker, source, target, name) != i { continue; }
        var detail = Diagnostics {};
        if !method_parameter_difference(checker, source, instance, target, found, i, inputs, outputs, "    ", detail) { continue; }
        report_assignment_difference(checker, source, path, offset, from.text, to.text, argument);
        checker.diagnostics.text.append("  Types of property '");
        checker.diagnostics.text.append(name);
        checker.diagnostics.text.append("' are incompatible.\n    Type '");
        checker.diagnostics.text.append(detail.text);
        return true;
    }
    return false;
}

fn symbol_field_difference(checker: Checker&, source: const u8[:], key: const u8[:], actual: Span, required: Span,
                           optional: bool, accepts_optional: bool, detail: Diagnostics&) -> bool {
    let nodes = checker.type_members;
    let implicit = checker.strict_null_checks && !checker.exact_optional_property_types;
    let nullable = optional && implicit;
    var input = ambient_primitive_type(source, nodes, actual.start, actual.end);
    var target = ambient_primitive_type(source, nodes, required.start, required.end);
    if input != TYPE_UNKNOWN && target != TYPE_UNKNOWN {
        if nullable { input |= TYPE_UNDEFINED; }
        if accepts_optional && implicit { target |= TYPE_UNDEFINED; }
        if assignable(input, target, checker.strict_null_checks) { return false; }
        detail.text.append("  Types of property '");
        detail.text.append(key);
        detail.text.append("' are incompatible.\n    Type '");
        append_type(detail, input);
        detail.text.append("' is not assignable to type '");
        append_type(detail, argument_target(input, target));
        detail.text.append("'.\n");
        let label = if target == (TYPE_BOOLEAN | TYPE_UNDEFINED) { "boolean | undefined" } else { "" };
        append_union_mismatch(detail, input, target, false, label, "    ");
        return true;
    }
    if !plain_object_fields(checker, source, actual) || !plain_object_fields(checker, source, required) { return false; }
    let from = Span { start: actual.start + 1, end: actual.end };
    let to = Span { start: required.start + 1, end: required.end };
    var missing: Span[5] = default<Span[5]>();
    let count, conflict, supplied = compare_plain_fields(checker, source, from, to, missing);
    if nullable && accepts_optional && count == 0 && conflict < 0 { return false; }
    if count > 0 || nullable {
        var a = Diagnostics {};
        var b = Diagnostics {};
        if !append_jsx_object_annotation(checker, source, checker.declarations, from, a, 4) ||
           !append_jsx_object_annotation(checker, source, checker.declarations, to, b, 4) { return false; }
        detail.text.append("  Types of property '");
        detail.text.append(key);
        detail.text.append("' are incompatible.\n    ");
        if nullable {
            detail.text.append("Type '");
            detail.text.append(a.text);
            detail.text.append(" | undefined' is not assignable to type '");
            detail.text.append(b.text);
            if accepts_optional {
                detail.text.append(" | undefined'.\n      ");
                return callback_field_difference(checker, source, from, to, a.text, b.text, detail);
            }
            detail.text.append("'.\n      Type 'undefined' is not assignable to type '");
            detail.text.append(b.text);
            detail.text.append("'.\n");
            return true;
        }
        let shown = if count > 5 { 4 } else { count };
        report_missing_required_properties(detail, "", checker.position, a.text, b.text, source, missing[..shown], count - shown, false, true);
        return true;
    }
    if conflict < 0 { return false; }
    append_nested_field_difference(checker, source, key, supplied, conflict, detail);
    return true;
}

fn append_nested_field_difference(checker: Checker&, source: const u8[:], key: const u8[:], supplied: i64,
                                  conflict: i64, detail: Diagnostics&) {
    let nodes = checker.type_members;
    detail.text.append("  The types of '");
    detail.text.append(key);
    detail.text.push('.');
    append_token(source, nodes[conflict].token, detail.text);
    detail.text.append("' are incompatible between these types.\n    Type '");
    append_token(source, nodes[supplied].token, detail.text);
    detail.text.append("' is not assignable to type '");
    append_token(source, nodes[conflict + 1].token, detail.text);
    detail.text.append("'.\n");
}

// An interface with one base and no own members preserves the identity of
// private and protected members inherited from that base.
fn inherited_assignment_class(checker: Checker&, source: const u8[:], origin: i64) -> i64 {
    var current = origin;
    let limit = checker.declaration_base + checker.declarations.len;
    for step in checker.declarations.len {
        if current < checker.declaration_base || current >= limit { break; }
        let item .= checker.all_declarations[current];
        if item.generic_count != 0 { break; }
        if item.class_declaration { return current; }
        if !item.interface_type { break; }
        let shape = declaration_type_shape(checker.type_members, item);
        if shape.start + 1 != shape.end || checker.type_members[shape.start].kind != TypeSyntaxKind.Name { break; }
        let parent, _ = class_annotation_origin(checker, source, shape.start, shape.end);
        if parent == current { break; }
        current = parent;
    }
    return -1;
}

// A type assertion on an element supplies the asserted instance or interface,
// even when the operand itself is an empty object literal.
fn check_asserted_record_element(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                                 context: Span, input: i64) -> bool {
    let value .= checker.expressions[ungroup(checker.expressions, input)];
    if value.kind != ExpressionKind.TypeAssertion { return false; }
    let offset = if spells(source, value.token, "as") { expression_start(checker.expressions, value.left) }
                 else { value.token.start };
    let asserted = Span { start: value.type_start, end: value.type_end };
    if !signature_atom(checker, asserted) { return false; }
    let target .= checker.type_members[context.start];
    let inline = target.kind == TypeSyntaxKind.Object && target.base_end == context.end && !target.keyof;
    if !inline && !signature_atom(checker, context) { return false; }
    let first, last = object_member_span(checker, source, checker.declarations, context.start, context.end);
    if first >= last { return false; }
    let wanted = AssignmentRecord { fields: Span { start: first, end: last }, site: context.start };
    let instance, _, _ = assignment_class(checker, source, asserted);
    if instance < 0 {
        let supplied = annotated_record(checker, source, owner, asserted.start, asserted.end);
        if supplied.interface_index < 0 || supplied.parameters.start < supplied.parameters.end { return false; }
        return check_missing_record_fields(checker, source, path, supplied, wanted, offset);
    }
    if contains(checker.augmentation_heads, instance) ||
       merged_class_declaration(checker, source, instance - checker.declaration_base, false) { return false; }
    if !inline {
        let local = local_record_declaration(checker, source, context, owner);
        return local >= 0 && check_symbol_field_assignment(checker, source, path, offset, instance,
                                                           checker.declaration_base + local, false, false, true);
    }
    var display = Diagnostics {};
    if !append_assignment_record(checker, source, wanted, display) { return false; }
    return missing_interface_fields(checker, source, path, offset, instance, -1, false,
                                    class_display_name(checker, instance), display.text, wanted.fields);
}

// Substitution changes the types of named interface properties but preserves
// which keys are required. Use the instantiated name in both diagnostics.
fn check_generic_interface_fields(checker: Checker&, source: const u8[:], path: const u8[:],
                                  instance: i64, contract: i64, name: Token, arguments: Span, implementation: bool) -> bool {
    let limit = checker.declaration_base + checker.declarations.len;
    if instance < checker.declaration_base || instance >= limit || contract < checker.declaration_base || contract >= limit ||
       contains(checker.augmentation_heads, contract) { return false; }
    let class .= checker.all_declarations[instance];
    let parent .= checker.all_declarations[contract];
    if !class.class_declaration || class.generic_count != 0 || class.initializer >= 0 || !parent.interface_type ||
       parent.generic_count != 1 || !spells(source, class.name, source[name.start..name.end]) { return false; }
    let fields = declaration_type_shape(checker.type_members, parent);
    if interface_heritage_end(checker.type_members, fields.start, fields.end) != fields.start { return false; }
    var required = Diagnostics {};
    append_token(source, parent.name, required.text);
    required.text.push('<');
    if !append_signature_atom(checker, source, arguments, required) { return false; }
    required.text.push('>');
    return missing_interface_fields(checker, source, path, name.start, instance, contract, false,
                                    source[name.start..name.end], required.text, fields, implementation);
}

enum FieldArrayContext { None, Literal, Mutable, ToReadonly, Readonly }

// The interface's own fields precede inherited ones in a missing-property
// diagnostic, and a redeclaration replaces the corresponding base member.
fn missing_interface_fields(checker: Checker&, source: const u8[:], path: const u8[:], offset: i64,
                            instance: i64, contract: i64, to_class: bool, from: const u8[:], to: const u8[:], shape: Span,
                            implementation: bool = false, context: FieldArrayContext = FieldArrayContext.None,
                            literal: i64 = -1, generic: i64 = -1) -> bool {
    let members = checker.type_members;
    let first = if contract < 0 { shape.start } else { interface_heritage_end(members, shape.start, shape.end) };
    var parent = -1;
    var inherited = Span { start: 0, end: 0 };
    if first > shape.start {
        if first != shape.start + 1 || members[shape.start].kind != TypeSyntaxKind.Name || first == shape.end { return false; }
        let base, _ = class_annotation_origin(checker, source, shape.start, first);
        if base < checker.declaration_base || base >= checker.declaration_base + checker.declarations.len ||
           !checker.all_declarations[base].class_declaration || checker.all_declarations[base].generic_count != 0 { return false; }
        parent = base;
        if to_class {
            collect_class_members(checker, base);
            if !checker.class_members_complete { return false; }
            inherited = checker.class_members_range;
        }
    }
    var result = ClassFieldComparison {};
    collect_class_members(checker, instance, inherited.end > 0);
    if !checker.class_members_complete { return false; }
    let keys = checker.class_members[checker.class_members_range.start..checker.class_members_range.end];
    // Report missing members only after checking every supplied property.
    // Incompatible and excess properties take precedence on fresh literals.
    var property = literal;
    while property >= 0 {
        let item .= checker.expressions[property];
        if item.left < 0 || item.alternate >= 0 || item.token.kind != TokenKind.Identifier { return false; }
        let field = literal_assignment_field(checker, source, item.left);
        if field.array || field.types == TYPE_UNKNOWN { return false; }
        var known = false;
        for &key in keys {
            if key.static_member || !spells(source, item.token, key.name) { continue; }
            let expected = class_field_primitive(checker, source, key.declaration);
            if expected == TYPE_UNKNOWN || !assignable(field.types, expected, checker.strict_null_checks) { return false; }
            known = true;
            break;
        }
        if !known { return false; }
        property = item.right;
    }
    var next = first;
    while next < shape.end {
        let index = next;
        let field .= members[index];
        next = field.end;
        if field.kind != TypeSyntaxKind.ObjectProperty { return false; }
        if to_class || field.optional { continue; }
        let name = object_member_name(source, field.token);
        if object_prototype_property(name) { continue; }
        let prior, _ = own_property_annotation(checker, source, name, first, index);
        var found = prior > 0;
        for &key in keys {
            if !key.static_member && key.name == name { found = true; break; }
        }
        if found { continue; }
        if result.count < result.missing.len {
            let token = type_property_token(source, field);
            result.missing[result.count] = Span { start: token.start, end: token.end };
        }
        result.count += 1;
    }
    if to_class {
        for &key, index in keys {
            if key.static_member || object_prototype_property(key.name) { continue; }
            if context == FieldArrayContext.Literal && contains_sorted_name(ARRAY_MEMBERS, key.name) { continue; }
            if literal >= 0 && object_literal_property(source, checker.expressions, literal, key.name) >= 0 { continue; }
            let present, _ = own_property_annotation(checker, source, key.name, first, shape.end);
            if present > 0 { continue; }
            var found = false;
            for &other in keys[..index] {
                if !other.static_member && other.name == key.name { found = true; break; }
            }
            for &other in checker.class_members[inherited.start..inherited.end] {
                if !other.static_member && other.name == key.name { found = true; break; }
            }
            if found { continue; }
            let origin = key.declaring_class;
            if origin < checker.declaration_base || origin >= checker.declaration_base + checker.declarations.len { return false; }
            var token = checker.all_declarations[origin].name;
            if key.declaration >= 0 {
                token = checker.all_declarations[key.declaration].name;
                if scan_spells(source, token.end, "?") { continue; }
            } else {
                // Parameter properties have no standalone member declaration.
                for &member in checker.all_declarations[origin + 1..origin + 1 + checker.all_declarations[origin].class_member_count] {
                    if !spells(source, member.name, "constructor") { continue; }
                    for &parameter in checker.parameters[member.parameter_start..member.parameter_end] {
                        if parameter.property && !parameter.optional && spells(source, parameter.name, key.name) {
                            token = parameter.name;
                        }
                    }
                }
                if token.start == checker.all_declarations[origin].name.start { continue; }
            }
            if result.count < result.missing.len { result.missing[result.count] = Span { start: token.start, end: token.end }; }
            result.count += 1;
        }
    } else if parent >= 0 {
        let overrides = ContractOverrides { owner: contract - checker.declaration_base, fields: Span { start: first, end: shape.end } };
        let comparison = compare_class_fields(checker, source, instance, parent, false, overrides);
        for i in comparison.count {
            if result.count + i >= result.missing.len { break; }
            result.missing[result.count + i] = comparison.missing[i];
        }
        result.count += comparison.count;
    }
    if result.count == 0 { return false; }
    let shown = if result.count > 5 { 4 } else { result.count };
    // An empty subclass is compared through its base in the nested diagnostic.
    let heritage = get(checker.class_heritage, instance);
    let base = if heritage != null { heritage.base } else { -1 };
    var nested = base >= checker.declaration_base && base < checker.declaration_base + checker.declarations.len;
    if nested {
        for &member in checker.all_declarations[instance + 1..instance + 1 + checker.all_declarations[instance].class_member_count] {
            if !member.static_member && !member.static_block { nested = false; break; }
        }
    }
    let array = context != FieldArrayContext.None && context != FieldArrayContext.Literal;
    if generic >= 0 {
        if nested { return false; }
        let container = RecordContainer { generic: generic };
        var left = Diagnostics {};
        var right = Diagnostics {};
        append_record_container(checker, source, container, from, left, false);
        append_record_container(checker, source, container, to, right, true);
        report_assignment_difference(checker, source, path, offset, left.text, right.text, false);
    } else if array {
        if nested { return false; }
        var left = Diagnostics {};
        var right = Diagnostics {};
        if context == FieldArrayContext.Readonly { left.text.append("readonly "); }
        if context != FieldArrayContext.Mutable { right.text.append("readonly "); }
        left.text.append(from);
        left.text.append("[]");
        right.text.append(to);
        right.text.append("[]");
        report_assignment_difference(checker, source, path, offset, left.text, right.text, false);
    } else if implementation {
        seek_diagnostic(checker, source, offset);
        let message = checker.diagnostics;
        append_diagnostic_position(message, path, checker.position);
        message.text.append("TS2420: Class '");
        message.text.append(from);
        message.text.append("' incorrectly implements interface '");
        message.text.append(to);
        message.text.append("'.\n");
    } else if nested { report_assignment_difference(checker, source, path, offset, from, to, false); }
    else { seek_diagnostic(checker, source, offset); }
    let supplied = if nested && !to_class { class_display_name(checker, base) } else { from };
    let expected = if nested && to_class { class_display_name(checker, base) } else { to };
    report_missing_required_properties(checker.diagnostics, path, checker.position, supplied, expected, source,
                                       result.missing[..shown], result.count - shown, nested || implementation || array || generic >= 0);
    checker.failed = true;
    return true;
}

fn check_symbol_field_assignment(checker: Checker&, source: const u8[:], path: const u8[:], offset: i64,
                                 instance: i64, contract: i64, to_class: bool, argument: bool, report: bool) -> bool {
    let limit = checker.declaration_base + checker.declarations.len;
    if instance < checker.declaration_base || instance >= limit || contract < checker.declaration_base || contract >= limit { return false; }
    let class .= checker.all_declarations[instance];
    let parent .= checker.all_declarations[contract];
    if !parent.interface_type || class.generic_count != 0 || parent.generic_count != 0 { return false; }
    let class_name = source[class.name.start..class.name.end];
    let interface_name = source[parent.name.start..parent.name.end];
    let from = if to_class { interface_name } else { class_name };
    let to = if to_class { class_name } else { interface_name };
    if !to_class && class.class_declaration {
        let shape = declaration_type_shape(checker.type_members, parent);
        if shape.start < shape.end && checker.type_members[shape.start].kind == TypeSyntaxKind.IndexSignature &&
           checker.type_members[shape.start].end == shape.end {
            collect_class_members(checker, instance);
            if checker.class_members_complete &&
               check_instance_index(checker, source, path, instance, contract, shape.start, offset, argument, report) { return true; }
        }
    }
    if report && !argument && class.class_declaration &&
       missing_interface_fields(checker, source, path, offset, instance, contract, to_class, from, to,
                                declaration_type_shape(checker.type_members, parent)) { return true; }
    let inherited = inherited_assignment_class(checker, source, contract);
    if inherited >= 0 {
        let other = inherited_assignment_class(checker, source, instance);
        if other < 0 || other == inherited { return false; }
        let actual = if to_class { inherited } else { other };
        let expected = if to_class { other } else { inherited };
        let comparison = compare_class_fields(checker, source, actual, expected);
        if comparison.count == 0 && comparison.incompatible < 0 && comparison.restriction.supplied < 0 { return false; }
        if report {
            report_assignment_difference(checker, source, path, offset, from, to, argument);
            append_class_field_difference(checker, source, path, comparison, actual, expected, comparison.count > 0);
        }
        return true;
    }
    if !class.class_declaration { return false; }
    let shape = declaration_type_shape(checker.type_members, parent);
    var next = interface_heritage_end(checker.type_members, shape.start, shape.end);
    while next < shape.end {
        let item .= checker.type_members[next];
        next = item.end;
        if item.kind != TypeSyntaxKind.ComputedProperty { continue; }
        let label, symbol = interface_symbol_key(checker, source, item);
        if !unique_symbol_source(symbol) { continue; }
        let name = if symbol == SymbolSource.Unique { object_member_name(source, item.token) } else {
            let property, _ = property_binding_key(source, label);
            property
        };
        let index, _, _ = computed_implementation(checker, source, instance, name, symbol);
        if index <= instance || index > instance + class.class_member_count { continue; }
        let field .= checker.all_declarations[index];
        if field.function_declaration { continue; }
        let class_optional = scan_spells(source, field.name.end, "?");
        let visibility, _ = member_modifiers(source, field.statement_start, field.name.start);
        let key = source[label.start..label.end];
        var detail = Diagnostics {};
        var exact_optional = false;
        if visibility != 0 {
            detail.text.append("  Property '");
            detail.text.append(key);
            if visibility == 2 && to_class {
                detail.text.append("' is protected but type '");
                detail.text.append(interface_name);
                detail.text.append("' is not a class derived from '");
                detail.text.append(class_name);
            } else {
                detail.text.append(if visibility == 1 { "' is private in type '" } else { "' is protected in type '" });
                detail.text.append(class_name);
                detail.text.append(if visibility == 1 { "' but not in type '" } else { "' but public in type '" });
                detail.text.append(interface_name);
            }
            detail.text.append("'.\n");
        } else {
            let optional = if to_class { item.optional } else { class_optional };
            let accepts_optional = if to_class { class_optional } else { item.optional };
            let a = Span { start: field.type_start, end: field.type_end };
            let b = Span { start: item.base_end, end: item.end };
            let actual = if to_class { b } else { a };
            let required = if to_class { a } else { b };
            if !symbol_field_difference(checker, source, key, actual, required, optional, accepts_optional, detail) {
                if !optional || accepts_optional { continue; }
                detail.text.append("  Property '");
                detail.text.append(key);
                detail.text.append("' is optional in type '");
                detail.text.append(from);
                detail.text.append("' but required in type '");
                detail.text.append(to);
                detail.text.append("'.\n");
            } else if accepts_optional && checker.exact_optional_property_types {
                let input = ambient_primitive_type(source, checker.type_members, actual.start, actual.end);
                let target = ambient_primitive_type(source, checker.type_members, required.start, required.end);
                exact_optional = (input & TYPE_UNDEFINED) != 0 && (target & TYPE_UNDEFINED) == 0;
            }
        }
        if report {
            report_assignment_difference(checker, source, path, offset, from, to, argument, exact_optional);
            checker.diagnostics.text.append(detail.text);
        }
        return true;
    }
    return false;
}

// Use the same comparison to choose an overload and to diagnose the final
// argument. A later overload can accept an input rejected by an earlier one.
fn check_symbol_input(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64, value: i64,
                      target: Span, offset: i64, argument: bool, report: bool) -> bool {
    let node .= checker.expressions[value];
    if target.start < 0 || target.start + 1 != target.end || (!node.construct && node.kind != ExpressionKind.Leaf) { return false; }
    let expected, _ = class_annotation_origin(checker, source, target.start, target.end);
    if expected < checker.declaration_base || expected >= checker.declaration_base + checker.declarations.len ||
       (!checker.all_declarations[expected].interface_type && !checker.all_declarations[expected].class_declaration) { return false; }
    let actual = if node.construct {
        class_value_origin(checker, source, checker.expressions, owner, node.left)
    } else {
        let start, end, _ = expression_annotation(checker, source, checker.declarations, checker.expressions, owner, value);
        if start == end {
            var annotation = Span { start: start, end: end };
            let instance, _ = class_instance_origin(checker, source, checker.expressions, owner, value, annotation, false, true);
            instance
        } else {
            if start < 0 || start + 1 != end { return false; }
            let origin, _ = class_annotation_origin(checker, source, start, end);
            origin
        }
    };
    if checker.all_declarations[expected].interface_type {
        return check_symbol_field_assignment(checker, source, path, offset, actual, expected, false, argument, report);
    }
    return check_symbol_field_assignment(checker, source, path, offset, expected, actual, true, argument, report);
}

// A constructor assigned to an instance type is checked against its static
// members. If constructing it would satisfy the target, the diagnostic
// points at the constructor expression instead of the assignment target.
fn constructor_instance_field(checker: Checker&, source: const u8[:], key: const ClassPropertyName&,
                              field: const TypeSyntax&) -> bool {
    if key.visibility != 0 || key.declaring_class < checker.declaration_base ||
       key.declaring_class >= checker.declaration_base + checker.declarations.len { return false; }
    let members = checker.type_members;
    let method = field.base_end < field.end && members[field.base_end].kind == TypeSyntaxKind.Function;
    var result = Span { start: field.base_end, end: field.end };
    if method {
        let signature = callable_annotation(checker, source, field.base_end, field.end);
        if signature.parameters.start != signature.parameters.end { return false; }
        result = signature.returns;
    }
    let unrestricted = result.start + 1 == result.end && (members[result.start].kind == TypeSyntaxKind.ImplicitAny ||
                       spells(source, members[result.start].token, "any") || spells(source, members[result.start].token, "unknown"));
    let expected = ambient_primitive_type(source, members, result.start, result.end);
    if !unrestricted && expected == TYPE_UNKNOWN { return false; }
    if key.declaration >= 0 {
        let member .= checker.all_declarations[key.declaration];
        if !field.optional && scan_spells(source, member.name.end, "?") { return false; }
        if unrestricted && !method { return true; }
        let actual, callable = class_contract_type(checker, source, key.declaration);
        return method == callable && actual != TYPE_UNKNOWN &&
               (unrestricted || (method && expected == TYPE_VOID) || assignable(actual, expected, checker.strict_null_checks));
    }
    if method { return false; }
    let first = key.declaring_class + 1;
    for &member in checker.all_declarations[first..first + checker.all_declarations[key.declaring_class].class_member_count] {
        if !spells(source, member.name, "constructor") { continue; }
        for &parameter in checker.parameters[member.parameter_start..member.parameter_end] {
            if !parameter.property || !spells(source, parameter.name, key.name) { continue; }
            let actual = ambient_primitive_type(source, members, parameter.type_start, parameter.type_end);
            return (field.optional || !parameter.optional) && (unrestricted || (actual != TYPE_UNKNOWN &&
                   assignable(actual, expected, checker.strict_null_checks)));
        }
    }
    return false;
}

fn check_constructor_as_instance(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                                 context: Span, value: i64, offset: i64, inferred: i64) -> bool {
    let origin = class_value_origin(checker, source, checker.expressions, owner, value);
    let limit = checker.declaration_base + checker.declarations.len;
    if origin < checker.declaration_base || origin >= limit { return false; }
    let target = if inferred >= 0 { inferred } else {
        let declared, _ = class_annotation_origin(checker, source, context.start, context.end);
        declared
    };
    if target < checker.declaration_base || target >= limit { return false; }
    let class .= checker.all_declarations[origin];
    let required .= checker.all_declarations[target];
    if class.generic_count != 0 || required.generic_count != 0 || class.namespace_owner >= 0 ||
       (target != origin && !required.interface_type) ||
       get(checker.namespace_declarations, source[class.name.start..class.name.end]) != null { return false; }
    collect_class_members(checker, origin);
    if !checker.class_members_complete { return false; }
    let keys = checker.class_members[checker.class_members_range.start..checker.class_members_range.end];
    var missing: Span[5] = default<Span[5]>();
    var count = 0;
    var compatible = true;
    if target == origin {
        for &key, index in keys {
            if key.static_member || object_prototype_property(key.name) || function_object_property(key.name) { continue; }
            if key.declaration < checker.declaration_base || key.declaration >= limit { return false; }
            let token = checker.all_declarations[key.declaration].name;
            if scan_spells(source, token.end, "?") { continue; }
            var found = false;
            for &other, prior in keys {
                if (other.static_member || prior < index) && other.name == key.name { found = true; break; }
            }
            if found { continue; }
            if count < missing.len { missing[count] = Span { start: token.start, end: token.end }; }
            count += 1;
        }
    } else {
        let shape = declaration_type_shape(checker.type_members, required);
        var next = shape.start;
        while next < shape.end {
            let index = next;
            let field .= checker.type_members[index];
            next = field.end;
            if field.kind != TypeSyntaxKind.ObjectProperty { return false; }
            let name = object_member_name(source, field.token);
            if object_prototype_property(name) || function_object_property(name) { continue; }
            let prior, _ = own_property_annotation(checker, source, name, shape.start, index);
            if prior > 0 { return false; }
            var present = false;
            var matches = field.optional;
            for &key in keys {
                if key.name != name { continue; }
                if key.static_member { present = true; }
                else { matches = constructor_instance_field(checker, source, key, field); }
            }
            if !matches { compatible = false; }
            if present || field.optional { continue; }
            let token = type_property_token(source, field);
            if count < missing.len { missing[count] = Span { start: token.start, end: token.end }; }
            count += 1;
        }
    }
    if count == 0 { return false; }
    var supplied = Diagnostics {};
    supplied.text.append("typeof ");
    append_token(source, class.name, supplied.text);
    let shown = if count > 5 { 4 } else { count };
    seek_diagnostic(checker, source, if compatible { checker.expressions[value].token.start } else { offset });
    report_missing_required_properties(checker.diagnostics, path, checker.position, supplied.text,
                                       source[required.name.start..required.name.end], source, missing[..shown], count - shown);
    checker.failed = true;
    return true;
}

// Optional parameter properties include undefined in their value type even
// when exactOptionalPropertyTypes distinguishes missing fields from undefined.
fn optional_instance_field(checker: Checker&, source: const u8[:], origin: i64, key: const u8[:]) -> Span, bool {
    let absent = Span { start: -1, end: -1 };
    let first = origin - checker.declaration_base + 1;
    for index in first..first + checker.all_declarations[origin].class_member_count {
        let field .= checker.declarations[index];
        if field.static_member || field.static_block { continue; }
        if is_constructor(source, field) {
            for &parameter in checker.parameters[field.parameter_start..field.parameter_end] {
                if !parameter.property || !parameter.optional || !spells(source, parameter.name, key) { continue; }
                let visibility, _ = member_modifiers(source, parameter.property_start, parameter.name.start);
                if visibility != 0 { return absent, false; }
                return Span { start: parameter.type_start, end: parameter.type_end }, true;
            }
        } else if !field.function_declaration && field.computed_key < 0 && object_member_name(source, field.name) == key &&
                  scan_spells(source, field.name.end, "?") && field.initializer < 0 {
            let visibility, _ = member_modifiers(source, field.statement_start, field.name.start);
            if visibility != 0 { return absent, false; }
            return Span { start: field.type_start, end: field.type_end }, false;
        }
    }
    return absent, false;
}

fn check_optional_instance_field(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                                 context: Span, value: i64, offset: i64, argument: bool) -> bool {
    let call .= checker.expressions[ungroup(checker.expressions, value)];
    let nodes = checker.type_members;
    if !call.construct || context.start + 1 >= context.end || nodes[context.start].end != context.end { return false; }
    let field .= nodes[context.start + 1];
    if field.kind != TypeSyntaxKind.ObjectProperty || field.end != context.end || field.object_accessor != 0 ||
       field.token.kind != TokenKind.Identifier { return false; }
    let origin = class_value_origin(checker, source, checker.expressions, owner, call.left);
    if origin < checker.declaration_base || origin >= checker.declaration_base + checker.declarations.len { return false; }
    let class .= checker.all_declarations[origin];
    if !class.class_declaration || class.anonymous || class.generic_count > 0 { return false; }
    let key = object_member_name(source, field.token);
    let span, parameter = optional_instance_field(checker, source, origin, key);
    if span.start < 0 { return false; }
    let target = Span { start: context.start + 2, end: field.end };
    var actual = TYPE_UNKNOWN;
    var expected = TYPE_UNKNOWN;
    for part in [span, target] {
        if part.start == part.end || nodes[part.start].kind == TypeSyntaxKind.ImplicitAny ||
           (signature_atom(checker, part) && spells(source, nodes[part.start].token, "any")) { continue; }
        for i in part.start..part.end {
            let node .= nodes[i];
            let kind = primitive_type(source, node.token);
            if node.kind != TypeSyntaxKind.Name || node.end != i + 1 || node.keyof || node.intersection ||
               (kind != TYPE_NUMBER && kind != TYPE_STRING && kind != TYPE_BOOLEAN && kind != TYPE_UNDEFINED) { return false; }
            if part == span { actual |= kind; } else { expected |= kind; }
        }
    }
    if checker.strict_null_checks {
        if actual != TYPE_UNKNOWN && (parameter || !checker.exact_optional_property_types) { actual |= TYPE_UNDEFINED; }
        if expected != TYPE_UNKNOWN && field.optional && !checker.exact_optional_property_types { expected |= TYPE_UNDEFINED; }
    } else {
        if expected != TYPE_UNDEFINED { expected &= ~TYPE_UNDEFINED; }
        if actual != TYPE_UNDEFINED { actual &= ~TYPE_UNDEFINED; }
    }
    let difference = actual != TYPE_UNKNOWN && expected != TYPE_UNKNOWN && !assignable(actual, expected, checker.strict_null_checks);
    if field.optional && !difference { return false; }
    let from = object_member_name(source, class.name);
    var to = Diagnostics {};
    to.text.append("{ ");
    if field.readonly_property { to.text.append("readonly "); }
    to.text.append(key);
    if field.optional { to.text.push('?'); }
    to.text.append(": ");
    append_assignment_field(to, AssignmentField { types: expected });
    to.text.append("; }");
    report_assignment_difference(checker, source, path, offset, from, to.text, argument,
                                 field.optional && checker.exact_optional_property_types && (expected & TYPE_UNDEFINED) == 0);
    if difference {
        let display = if (actual & (actual - 1)) != 0 { expected } else { argument_target(actual, expected) };
        append_record_field_difference(checker.diagnostics, key, AssignmentField { types: actual },
                                       AssignmentField { types: display }, false);
        append_union_mismatch(checker.diagnostics, actual, expected, false, "", "    ");
    } else {
        let message = checker.diagnostics;
        message.text.append("  Property '");
        message.text.append(key);
        message.text.append("' is optional in type '");
        message.text.append(from);
        message.text.append("' but required in type '");
        message.text.append(to.text);
        message.text.append("'.\n");
    }
    return true;
}

fn check_interface_array_elements(checker: Checker&, source: const u8[:], path: const u8[:], offset: i64,
                                  instance: i64, frozen: bool, annotation: Span, to_class: bool) -> bool {
    let limit = checker.declaration_base + checker.declarations.len;
    if instance < checker.declaration_base || instance >= limit { return false; }
    let list = inference_projection(checker, source, checker.type_members, annotation.start, annotation.end);
    let immutable = list.kind == InferenceShapeKind.ReadonlyArray;
    if (!immutable && list.kind != InferenceShapeKind.Array) || list.start + 1 != list.end ||
       checker.type_members[list.start].kind != TypeSyntaxKind.Name { return false; }
    let readonly_source = if to_class { immutable } else { frozen };
    let readonly_target = if to_class { frozen } else { immutable };
    if readonly_source && !readonly_target { return false; }
    // A suffix array shares its first syntax node with the element.
    let contract, _ = named_annotation_origin(checker, source, list.start, checker.type_members[list.start]);
    if contract < checker.declaration_base || contract >= limit || contains(checker.augmentation_heads, contract) { return false; }
    let item .= checker.all_declarations[contract];
    if !item.interface_type || item.generic_count != 0 { return false; }
    let name = object_member_name(source, item.name);
    let class_name = object_member_name(source, checker.all_declarations[instance].name);
    let context = if readonly_source { FieldArrayContext.Readonly }
                  else if readonly_target { FieldArrayContext.ToReadonly } else { FieldArrayContext.Mutable };
    return missing_interface_fields(checker, source, path, offset, instance, contract, to_class,
        if to_class { name } else { class_name }, if to_class { class_name } else { name },
        declaration_type_shape(checker.type_members, item), false, context);
}

// A literal overload takes priority over an otherwise applicable primitive
// signature, even if the broad signature precedes it in the interface.
fn method_result_class(checker: Checker&, source: const u8[:], owner: i64, call: const Expression&) -> i64 {
    if owner < 0 || call.alternate != 1 || call.optional || call.type_arguments != 0 || call.spread_arguments { return -1; }
    let expressions = checker.expressions;
    let nodes = checker.type_members;
    let method .= expressions[ungroup(expressions, call.left)];
    if method.kind != ExpressionKind.Property || method.optional { return -1; }
    let fields = direct_bound_interface_shape(checker, source, expressions, owner, method.left);
    if fields.start >= fields.end { return -1; }
    let index = overload_literal_input(checker, source, owner, expressions[call.right].left);
    if index < 0 || expressions[index].kind != ExpressionKind.Leaf { return -1; }
    var token = expressions[index].token;
    var types = literal_type(source, token);
    if types == TYPE_UNKNOWN {
        let first, last, _ = expression_annotation(checker, source, checker.declarations, expressions, owner, index);
        if !signature_atom(checker, Span { start: first, end: last }) { return -1; }
        token = nodes[first].token;
        types = primitive_type(source, token);
        if types == TYPE_UNKNOWN { types = literal_type(source, token); }
    }
    if types != TYPE_STRING && types != TYPE_NUMBER && types != TYPE_BOOLEAN { return -1; }
    let literal = plain_discriminant_literal(source, token);
    if !literal && literal_type(source, token) != TYPE_UNKNOWN { return -1; }
    let name = object_member_name(source, method.token);
    var fallback = -1;
    var at = fields.start;
    while at < fields.end {
        let field .= nodes[at];
        let start = at + 1;
        at = field.end;
        if field.kind != TypeSyntaxKind.ObjectProperty || object_member_name(source, field.token) != name { continue; }
        let signature = callable_annotation(checker, source, start, field.end);
        let slot = signature.parameters.start;
        if field.optional || signature.generic_count != 0 || slot + 2 != signature.parameters.end ||
           nodes[slot].rest || nodes[slot].optional || nodes[slot].end != signature.parameters.end ||
           !signature_atom(checker, Span { start: slot + 1, end: nodes[slot].end }) { return -1; }
        let expected = nodes[slot + 1].token;
        let result, array, _ = assignment_class(checker, source, signature.returns);
        if result < 0 || array { return -1; }
        if plain_discriminant_literal(source, expected) {
            if literal && discriminant_literal_equal(source, expected, token) { return result; }
        } else {
            let broad = primitive_type(source, expected);
            if broad != TYPE_STRING && broad != TYPE_NUMBER && broad != TYPE_BOOLEAN { return -1; }
            if broad == types && fallback < 0 { fallback = result; }
        }
    }
    return fallback;
}

// A subclass can fix the base parameter independently of its own type
// arguments. Compare the inherited field against the requested record.
fn check_specialized_base_field(checker: Checker&, source: const u8[:], path: const u8[:], offset: i64,
                                actual: i64, target: i64, inputs: Span, outputs: Span, argument: bool) -> bool {
    let nodes = checker.type_members;
    if outputs.start >= outputs.end || nodes[outputs.start].kind != TypeSyntaxKind.Object ||
       nodes[outputs.start].base_end != outputs.end || outputs.start + 1 == outputs.end { return false; }
    let first = checker.declaration_base;
    let end = first + checker.declarations.len;
    if actual < first || actual >= end || target < first || target >= end || actual == target { return false; }
    let derived .= checker.all_declarations[actual];
    let base .= checker.all_declarations[target];
    if !derived.class_declaration || !base.class_declaration || derived.initializer < 0 ||
       base.generic_count != 1 || base.initializer >= 0 { return false; }
    let heritage = get(checker.class_heritage, actual);
    if heritage == null || heritage.base != target { return false; }
    let reference .= checker.expressions[ungroup(checker.expressions, derived.initializer)];
    if reference.kind != ExpressionKind.Leaf { return false; }
    let input = Span { start: reference.type_start, end: reference.type_end };
    let primitive = instance_primitive_argument(checker, source, input);
    if primitive != TYPE_STRING && primitive != TYPE_NUMBER && primitive != TYPE_BOOLEAN && primitive != TYPE_BIGINT {
        return false;
    }
    let fields = Span { start: outputs.start + 1, end: outputs.end };
    let rejected, weak = incompatible_primitive_fields(checker, source, fields, primitive);
    if rejected == TYPE_UNKNOWN || weak { return false; }
    let generics = Span { start: base.generic_start, end: base.generic_end };
    for index in target + 1..target + 1 + base.class_member_count {
        let field .= checker.all_declarations[index];
        if field.static_member || field.static_block || field.function_declaration || field.computed_key >= 0 { continue; }
        let annotation = Span { start: field.type_start, end: field.type_end };
        if type_parameter_index(source, nodes, generics, annotation) != 0 { continue; }
        let name = object_member_name(source, field.name);
        let key = ClassPropertyName { name: name, declaration: index };
        if class_key_redeclared(checker, source, actual, target, false, key) { continue; }
        // With no new instance members or type parameters the diagnostic
        // compares the base type arguments directly, even with statics.
        var direct = derived.generic_count == 0;
        if direct {
            for &member in checker.all_declarations[actual + 1..actual + 1 + derived.class_member_count] {
                if !member.static_member && !member.static_block { direct = false; break; }
            }
        }
        if !direct && scan_spells(source, field.name.end, "?") { return false; }
        var from = Diagnostics {};
        var to = Diagnostics {};
        var wanted = Diagnostics {};
        if !assignment_class_label(checker, source, actual, inputs, from) ||
           !append_jsx_object_annotation(checker, source, checker.declarations, fields, wanted, 8, true) { return false; }
        append_token(source, base.name, to.text);
        to.text.push('<');
        to.text.append(wanted.text);
        to.text.push('>');
        report_assignment_difference(checker, source, path, offset, from.text, to.text, argument);
        if direct {
            checker.diagnostics.text.append("  Type '");
            append_type(checker.diagnostics, primitive);
            checker.diagnostics.text.append("' is not assignable to type '");
            checker.diagnostics.text.append(wanted.text);
            checker.diagnostics.text.append("'.\n");
        } else {
            var supplied = Diagnostics {};
            append_type(supplied, primitive);
            append_assignment_property_detail(checker, name, supplied.text, wanted.text);
        }
        return true;
    }
    return false;
}

fn check_class_assignment(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                          context: Span, value: i64, offset: i64, argument: bool, inferred: i64 = -1) -> bool {
    if inferred < 0 && context.start >= 0 && context.start < context.end &&
       checker.type_members[context.start].kind == TypeSyntaxKind.Object {
        return check_optional_instance_field(checker, source, path, owner, context, value, offset, argument);
    }
    let declared, array, frozen = assignment_class(checker, source, context);
    let target = if inferred >= 0 { inferred } else { declared };
    if target < 0 && (context.start < 0 || context.start >= context.end ||
                      (checker.type_members[context.start].kind != TypeSyntaxKind.Generic &&
                       checker.type_members[context.start].kind != TypeSyntaxKind.Name)) { return false; }
    let expressions = checker.expressions;
    // The result of a simple assignment has the type of its right operand.
    // Each write in a chain is checked against that same value.
    var index = ungroup(expressions, value);
    while expressions[index].kind == ExpressionKind.Assignment && spells(source, expressions[index].token, "=") {
        index = ungroup(expressions, expressions[index].right);
    }
    let node .= expressions[index];
    if (node.kind == ExpressionKind.TypeAssertion || context.start + 3 == context.end) &&
       check_instance_conversion(checker, source, path, owner, index, context, offset, argument, false) { return true; }
    if node.kind == ExpressionKind.Call && !node.construct && !argument && !array && declared >= 0 && inferred < 0 {
        let actual = method_result_class(checker, source, owner, node);
        if actual >= 0 { return check_instance_assignment(checker, source, path, actual, target, offset, false); }
    }
    if node.kind == ExpressionKind.Call && !node.construct && target < 0 && context.start + 2 == context.end {
        let expected, outputs = class_annotation_origin(checker, source, context.start, context.end);
        return check_instance_argument(checker, source, path, owner, expected,
            instance_primitive_argument(checker, source, outputs), index, offset, argument);
    }
    if node.kind == ExpressionKind.Object && !array && !argument && declared >= 0 && inferred < 0 &&
       !contains(checker.augmentation_heads, declared) && checker.all_declarations[declared].class_index_start < 0 {
        let supplied = AssignmentRecord { literal: node.left, empty_literal: node.left < 0 };
        var from = Diagnostics {};
        if !append_assignment_record(checker, source, supplied, from) { return false; }
        return missing_interface_fields(checker, source, path, offset, declared, -1, true, from.text,
            object_member_name(source, checker.all_declarations[declared].name), Span { start: 0, end: 0 },
            false, FieldArrayContext.None, node.left);
    }
    if node.kind == ExpressionKind.Array && !array && !argument && declared >= 0 && inferred < 0 &&
       !augmented_array(checker) && !contains(checker.augmentation_heads, declared) {
        var from = Diagnostics {};
        if node.left < 0 && !checker.strict_null_checks { from.text.append("undefined[]"); }
        else if !append_nested_array(checker, source, node.left, false, from) { return false; }
        return missing_interface_fields(checker, source, path, offset, declared, -1, true, from.text,
            object_member_name(source, checker.all_declarations[declared].name), Span { start: 0, end: 0 },
            false, FieldArrayContext.Literal);
    }
    if node.kind != ExpressionKind.Leaf && !node.construct { return false; }
    if !argument && !array && !node.construct && (inferred >= 0 || context.start + 1 == context.end) &&
       check_constructor_as_instance(checker, source, path, owner, context, index, offset, inferred) { return true; }
    if target < 0 && context.start + 1 == context.end {
        return check_symbol_input(checker, source, path, owner, index, context, offset, argument, true);
    }
    let start, end, initializer = expression_annotation(checker, source, checker.declarations, expressions, owner, index);
    let supplied = Span { start: start, end: end };
    if target < 0 {
        if !argument && !node.construct && start >= 0 && start < end {
            let actual, many, readonly = assignment_class(checker, source, supplied);
            if many && check_interface_array_elements(checker, source, path, offset, actual, readonly, context, false) { return true; }
        }
        let expected, outputs = class_annotation_origin(checker, source, context.start, context.end);
        if check_instance_argument(checker, source, path, owner, expected,
           instance_primitive_argument(checker, source, outputs), index, offset, argument) { return true; }
        if node.construct || start < 0 || start >= end { return false; }
        let actual, inputs = class_annotation_origin(checker, source, start, end);
        if check_specialized_base_field(checker, source, path, offset, actual, expected, inputs, outputs, argument) {
            return true;
        }
        return check_class_method_assignment(checker, source, path, offset, actual, expected, inputs, outputs, argument);
    }
    var instance, many, readonly = assignment_class(checker, source, supplied);
    if array && instance < 0 && !node.construct && !argument && start >= 0 && start < end &&
       check_interface_array_elements(checker, source, path, offset, target, frozen, supplied, true) { return true; }
    if array && instance < 0 && !node.construct && start >= 0 && start + 2 == end &&
       checker.type_members[start + 1].kind == TypeSyntaxKind.Name {
        let item, immutable = inherited_array_element(checker, source, supplied);
        let element, nested, _ = assignment_class(checker, source, item);
        if element >= 0 && !nested && (!immutable || frozen) {
            return check_instance_assignment(checker, source, path, element, target, offset, argument,
                                             true, immutable, frozen, start);
        }
    }
    if instance < 0 && !array && !node.construct && start >= 0 && start + 1 == end {
        let contract, _ = class_annotation_origin(checker, source, start, end);
        return check_symbol_field_assignment(checker, source, path, offset, target, contract, true, argument, true);
    }
    if node.construct || start == end {
        let origin = if initializer >= 0 { ungroup(expressions, initializer) } else { index };
        let call .= expressions[origin];
        if call.construct && !array {
            instance = class_value_origin(checker, source, expressions, owner, call.left);
        } else if !array && initializer < 0 && node.kind == ExpressionKind.Leaf {
            var annotation = supplied;
            let resolved, _ = class_instance_origin(checker, source, expressions, owner, index, annotation, false, true);
            if resolved >= 0 && checker.all_declarations[resolved].class_declaration { instance = resolved; }
        } else if array && call.kind == ExpressionKind.Call && call.type_arguments == 1 &&
                  unshadowed_standard_value(checker, source, checker.declarations[owner], expressions, owner, call.left, "Array") {
            let item = explicit_call_type_argument(checker.type_members, call, 0);
            let element, nested, _ = assignment_class(checker, source, item);
            if nested { return false; }
            instance = element;
            many = true;
        }
    }
    if instance < checker.declaration_base || instance >= checker.declaration_base + checker.declarations.len ||
       many != array || (readonly && !frozen) || checker.all_declarations[instance].generic_count > 0 { return false; }
    if check_instance_assignment(checker, source, path, instance, target, offset, argument, array, readonly, frozen) { return true; }
    let empty = Span { start: 0, end: 0 };
    if array { return false; }
    if check_class_method_assignment(checker, source, path, offset, instance, target, empty, empty, argument) { return true; }
    let required = checker.all_declarations[target].class_index_start;
    if required < 0 || instance == target || !checker.class_members_complete ||
       checker.type_members[required].argument_end >= 0 { return false; }
    return check_instance_index(checker, source, path, instance, target, required, offset, argument, true);
}

// A class instance needs a declared index signature even if every named
// property fits the index value type. A string index of any is the exception.
fn check_instance_index(checker: Checker&, source: const u8[:], path: const u8[:], instance: i64, target: i64,
                        required: i64, offset: i64, argument: bool, report: bool) -> bool {
    let field .= checker.type_members[required];
    if field.static_index || field.invalid_index_parameter ||
       field.arguments != 1 || field.base_end + 1 != field.end { return false; }
    let key = broad_index_keys(source, checker.type_members, required + 1, field.base_end);
    if key != TYPE_NUMBER && key != TYPE_STRING { return false; }
    if key == TYPE_STRING && spells(source, checker.type_members[field.base_end].token, "any") { return false; }
    let _, found, _ = class_index_signature(checker, source, instance, false, key, "", false);
    if found { return false; }
    if !report { return true; }
    let from = object_member_name(source, checker.all_declarations[instance].name);
    let to = object_member_name(source, checker.all_declarations[target].name);
    report_assignment_difference(checker, source, path, offset, from, to, argument);
    append_missing_assignment_index(checker.diagnostics, key, from);
    return true;
}

fn check_empty_instance(checker: Checker&, source: const u8[:], path: const u8[:], target: i64, offset: i64) -> bool {
    let comparison = compare_instance_members(checker, source, -1, target, Span { start: 0, end: 0 },
                                               false, ContractOverrides {});
    if comparison.count == 0 { return false; }
    let shown = if comparison.count > 5 { 4 } else { comparison.count };
    let name = checker.all_declarations[target].name;
    seek_diagnostic(checker, source, offset);
    report_missing_required_properties(checker.diagnostics, path, checker.position, "{}", source[name.start..name.end],
                                       source, comparison.missing[..shown], comparison.count - shown, false);
    checker.failed = true;
    return true;
}

fn check_instance_assignment(checker: Checker&, source: const u8[:], path: const u8[:],
                             instance: i64, target: i64, offset: i64, argument: bool,
                             array: bool = false, readonly: bool = false, frozen: bool = false,
                             derived: i64 = -1) -> bool {
    let comparison = compare_class_fields(checker, source, instance, target);
    let count = comparison.count;
    if derived >= 0 && count == 0 { return false; }
    let from = checker.all_declarations[instance].name;
    let to = checker.all_declarations[target].name;
    var qualified: u8[>..] = [];
    let local = target - checker.declaration_base;
    if instance != target && local >= 0 && local < checker.declarations.len &&
       checker.declarations[local].namespace_owner >= 0 && spells(source, to, source[from.start..from.end]) {
        append_namespace_path(checker, source, path, local, qualified, true);
    }
    let label = if qualified.len > 0 { qualified[..] } else { object_member_name(source, to) };
    if count == 0 && comparison.incompatible < 0 && comparison.restriction.supplied < 0 {
        if array || comparison.optional_source < 0 { return false; }
        let required = comparison.optional_source;
        let field = AssignmentField { types: class_field_primitive(checker, source, required) };
        report_assignment_difference(checker, source, path, offset, object_member_name(source, from), label, argument);
        append_record_field_difference(checker.diagnostics, object_member_name(source, checker.all_declarations[required].name),
                                       field, field, true);
        return true;
    }
    seek_diagnostic(checker, source, offset);
    let message = checker.diagnostics;
    let source_base = if count > 0 && derived < 0 { instance_comparison_origin(checker, instance) } else { instance };
    let target_base = if count > 0 && derived < 0 { instance_comparison_origin(checker, target) } else { target };
    let through_base = source_base != instance || target_base != target;
    if array || count == 0 || through_base {
        append_diagnostic_position(message, path, checker.position);
        message.text.append(if argument { "TS2345: Argument of type '" } else { "TS2322: Type '" });
        if derived >= 0 {
            append_token(source, checker.type_members[derived].token, message.text);
            message.text.push('<');
            append_token(source, checker.type_members[derived + 1].token, message.text);
            message.text.push('>');
        } else {
            if readonly { message.text.append("readonly "); }
            append_token(source, from, message.text);
            if array { message.text.append("[]"); }
        }
        message.text.append(if argument { "' is not assignable to parameter of type '" } else { "' is not assignable to type '" });
        if frozen { message.text.append("readonly "); }
        message.text.append(label);
        if array { message.text.append("[]"); }
        message.text.append("'.\n");
    }
    if derived >= 0 {
        // A derived object is compared structurally through the first
        // incompatible array method, not as a plain array of its element.
        message.text.append("  The types returned by '");
        message.text.append(if frozen { "concat(...)" } else { "pop()" });
        message.text.append("' are incompatible between these types.\n  ");
        if frozen || checker.strict_null_checks {
            let suffix = if frozen { "[]" } else { " | undefined" };
            message.text.append("  Type '");
            append_token(source, from, message.text);
            message.text.append(suffix);
            message.text.append("' is not assignable to type '");
            append_token(source, to, message.text);
            message.text.append(suffix);
            message.text.append("'.\n    ");
        }
    }
    if array && through_base {
        message.text.append("  Type '");
        append_token(source, from, message.text);
        message.text.append("' is not assignable to type '");
        append_token(source, to, message.text);
        message.text.append("'.\n  ");
    }
    append_class_field_difference(checker, source, path, comparison, source_base, target_base, array || through_base,
                                  if through_base { "" } else { label });
    checker.failed = true;
    return true;
}

fn append_class_field_difference(checker: Checker&, source: const u8[:], path: const u8[:],
                                 comparison: const ClassFieldComparison&, instance: i64, target: i64, nested: bool,
                                 label: const u8[:] = "") {
    let from = checker.all_declarations[instance].name;
    let to = checker.all_declarations[target].name;
    let message = checker.diagnostics;
    let count = comparison.count;
    if count > 0 {
        let shown = if count > 5 { 4 } else { count };
        report_missing_required_properties(message, path, checker.position, source[from.start..from.end],
                                           if label.len > 0 { label } else { source[to.start..to.end] },
                                           source, comparison.missing[..shown], count - shown, nested);
    } else {
        if nested {
            message.text.append("  Type '");
            append_token(source, from, message.text);
            message.text.append("' is not assignable to type '");
            append_token(source, to, message.text);
            message.text.append("'.\n  ");
        }
        if comparison.restriction.supplied >= 0 {
            append_class_restriction(checker, comparison.restriction, instance, target);
            return;
        }
        message.text.append("  Types of property '");
        append_token(source, checker.all_declarations[comparison.incompatible].name, message.text);
        message.text.append("' are incompatible.\n");
        if nested { message.text.append("  "); }
        message.text.append("    Type '");
        append_type(message, comparison.actual);
        message.text.append("' is not assignable to type '");
        append_type(message, comparison.expected);
        message.text.append("'.\n");
    }
}

fn earlier_array_literal(source: const u8[:], a: Token, b: Token) -> bool {
    if a.kind != b.kind { return a.kind == TokenKind.String || (a.kind == TokenKind.Number && b.kind != TokenKind.String); }
    let left = object_member_name(source, a);
    let right = object_member_name(source, b);
    if a.kind == TokenKind.Number && left.len != right.len { return left.len < right.len; }
    return compare(left, right) < 0;
}

fn append_array_literals(source: const u8[:], expressions: const Expression[:], index: i64, display: Diagnostics&) -> bool {
    let origin .= expressions[index];
    var tokens: Token[>..<] = [];
    if origin.kind == ExpressionKind.Conditional {
        for branch in [origin.right, origin.alternate] {
            let item .= expressions[ungroup(expressions, branch)];
            if item.kind != ExpressionKind.Leaf || !plain_discriminant_literal(source, item.token) { return false; }
            tokens.push(item.token);
        }
    } else {
        var item = origin.left;
        while item >= 0 {
            let token = const_tuple_literal(source, expressions, item);
            if token.kind == TokenKind.End { return false; }
            tokens.push(token);
            item = expressions[item].right;
        }
    }
    sort(tokens) { a, b => earlier_array_literal(source, a, b) }
    if tokens.len == 0 { return false; }
    let multiple = !discriminant_literal_equal(source, tokens[0], tokens[tokens.len - 1]);
    if multiple && literal_type(source, tokens[0]) == TYPE_BOOLEAN { return false; }
    if multiple { display.text.push('('); }
    for token, i in tokens {
        if i > 0 && discriminant_literal_equal(source, tokens[i - 1], token) { continue; }
        if i > 0 { display.text.append(" | "); }
        if !append_assignment_literal(source, token, display) {
            display.text.clear();
            return false;
        }
    }
    if multiple { display.text.push(')'); }
    display.text.append("[]");
    return multiple;
}

fn append_mapped_value(checker: Checker&, source: const u8[:], owner: i64, index: i64, display: Diagnostics&) -> bool {
    let expressions = checker.expressions;
    let value .= expressions[ungroup(expressions, index)];
    if value.kind == ExpressionKind.Array {
        let known, types = array_callback_receiver(checker, source, checker.declarations, expressions, owner, index);
        if !known || types == TYPE_UNKNOWN { return false; }
        if types == TYPE_NEVER && !checker.strict_null_checks { display.text.append("any[]"); }
        else { append_assignment_array(checker, source, display, AssignmentArray { types: types, array: true }); }
        return true;
    }
    let types = check_expression(checker, source, "", checker.declarations, expressions, owner, index, false);
    if types == TYPE_UNKNOWN { return false; }
    append_type(display, types);
    return true;
}

fn append_mapped_element(checker: Checker&, source: const u8[:], owner: i64, index: i64, display: Diagnostics&) -> bool {
    let expressions = checker.expressions;
    let call .= expressions[index];
    let callee .= expressions[ungroup(expressions, call.left)];
    let mapper = ungroup(expressions, expressions[call.right].left);
    for active in checker.array_arrow_stack { if active == mapper { return false; } }
    let arrow .= expressions[mapper];
    let result = forwarded_arrow_result(checker, expressions, arrow);
    let literal .= expressions[ungroup(expressions, result)];
    let known, types = array_callback_receiver(checker, source, checker.declarations, expressions, owner, callee.left);
    if !known { return false; }
    checker.array_arrow_stack.push(mapper);
    checker.arrow_scopes.push(ArrowScope { owner: owner, expression: mapper, immediately_called: false,
        first_parameter: arrow.right, self_name: arrow.alternate,
        array_context: ArrayCallbackContext { parameters: 3, element: types } });
    var valid = true;
    if literal.kind == ExpressionKind.Array {
        valid = append_mapped_value(checker, source, owner, result, display);
    } else {
        display.text.push('{');
        var member = literal.left;
        while member >= 0 {
            let entry .= expressions[member];
            display.text.push(' ');
            if entry.left < 0 || entry.alternate >= 0 || !append_index_property_name(source, entry.token, display) {
                valid = false;
                break;
            }
            display.text.append(": ");
            if !append_mapped_value(checker, source, owner, entry.left, display) { valid = false; break; }
            display.text.push(';');
            member = entry.right;
        }
        if literal.left >= 0 { display.text.push(' '); }
        display.text.push('}');
    }
    checker.arrow_scopes.pop();
    checker.array_arrow_stack.pop();
    return valid;
}

// A single literal return is independent of the caller's scope. Do not
// reuse an implementation body when an overload or annotation governs it.
fn inferred_literal_return(checker: Checker&, source: const u8[:], owner: i64, call: const Expression&) -> i64, bool {
    if call.kind != ExpressionKind.Call || call.optional || call.construct || call.type_arguments != 0 { return -1, false; }
    let expressions = checker.expressions;
    let callee = ungroup(expressions, call.left);
    let target = result_function_target(checker, source, expressions, owner, callee);
    if target >= 0 {
        let declaration .= checker.declarations[target];
        if declaration.generator || declaration.type_start < declaration.type_end || declaration.generic_count > 0 ||
           declaration.body < 0 || checker.values[target].first_overload >= 0 { return -1, false; }
        return sole_block_return(checker, declaration.body), declaration.async_function;
    }
    var index = object_literal_callable(checker, source, owner, callee);
    if index < 0 && expressions[callee].kind == ExpressionKind.Leaf {
        index = prior_const_initializer(checker, source, expressions, owner, callee, call.token.start);
    }
    if index < 0 { return -1, false; }
    let arrow .= expressions[index];
    if arrow.kind != ExpressionKind.Arrow || arrow.generator || arrow.type_start < arrow.type_end ||
       arrow.generic_start != arrow.generic_end || arrow.binding >= 0 { return -1, false; }
    return sole_return_expression(checker, arrow), arrow.async_function;
}

fn append_literal_result(checker: Checker&, source: const u8[:], returned: i64, async: bool, display: Diagnostics&) -> bool {
    let result .= checker.expressions[ungroup(checker.expressions, returned)];
    if async { display.text.append("Promise<"); }
    if result.kind == ExpressionKind.Object {
        if !append_closed_index_object(checker, source, checker.expressions, returned, false, display, 12) { return false; }
    } else if async {
        let literal = literal_assignment_field(checker, source, returned);
        if literal.types == TYPE_UNKNOWN { return false; }
        append_assignment_array(checker, source, display, AssignmentArray { types: literal.types, array: literal.array });
    } else { return false; }
    if async { display.text.push('>'); }
    return true;
}

fn check_literal_result_assignment(checker: Checker&, source: const u8[:], path: const u8[:], offset: i64, argument: bool,
                                    returned: i64, async: bool, target: AssignmentArray) -> bool {
    if (target.types & (TYPE_VOID | TYPE_NEVER)) != 0 { return false; }
    var display = Diagnostics {};
    if !append_literal_result(checker, source, returned, async, display) { return false; }
    var length = false;
    if target.array {
        if augmented_array(checker) { return false; }
        if !async {
            var property = checker.expressions[ungroup(checker.expressions, returned)].left;
            while property >= 0 {
                let entry .= checker.expressions[property];
                let name = object_member_name(source, entry.token);
                if name == "length" { length = true; }
                else if contains_sorted_name(ARRAY_MEMBERS, name) { return false; }
                property = entry.right;
            }
        }
    }
    var wanted = Diagnostics {};
    append_assignment_array(checker, source, wanted, target);
    seek_diagnostic(checker, source, offset);
    let message = checker.diagnostics;
    append_diagnostic_position(message, path, checker.position);
    if target.array {
        append_missing_array_properties(checker, message, display.text, wanted.text, target.frozen, false, length);
    } else {
        message.text.append(if argument { "TS2345: Argument of type '" } else { "TS2322: Type '" });
        message.text.append(display.text);
        message.text.append(if argument { "' is not assignable to parameter of type '" } else { "' is not assignable to type '" });
        message.text.append(wanted.text);
        message.text.append("'.\n");
    }
    checker.failed = true;
    return true;
}

fn array_call_assignment(checker: Checker&, source: const u8[:], owner: i64, index: i64) -> AssignmentArray {
    let expressions = checker.expressions;
    let call .= expressions[index];
    if call.kind != ExpressionKind.Call || call.optional { return AssignmentArray {}; }
    let callee .= expressions[ungroup(expressions, call.left)];
    if callee.kind == ExpressionKind.Property {
        if callee.optional { return AssignmentArray {}; }
        let name = source[callee.token.start..callee.token.end];
        if !array_copy_method(name) && name != "map" && name != "flatMap" && name != "flat" &&
           name != "filter" && name != "split" && name != "keys" && name != "values" &&
           name != "getOwnPropertyNames" && name != "from" && name != "of" { return AssignmentArray {}; }
    } else if call.type_arguments != 1 || !spells(source, callee.token, "Array") { return AssignmentArray {}; }
    else if standard_static_receiver(checker, source, checker.declarations, expressions, owner, call.left, "Array") {
        var item = assignment_array_type(checker, source, call.type_start, call.type_end);
        if item.array {
            // A single argument may be a length or an element. If neither
            // overload is applicable the call itself carries the error.
            if call.alternate == 1 && !call.spread_arguments {
                let argument = ungroup(expressions, expressions[call.right].left);
                let value = primitive_array_input(checker, source, owner, argument);
                if value.array {
                    if value.types == TYPE_UNKNOWN || !assignable(value.types, item.types, checker.strict_null_checks) ||
                       (value.frozen && !item.frozen) { return AssignmentArray {}; }
                } else if value.types != TYPE_NUMBER && evolving_element(source, expressions, argument) != TYPE_NUMBER {
                    return AssignmentArray {};
                }
            }
            item.nested_element = true;
            return item;
        }
    }
    let known, types = array_callback_receiver(checker, source, checker.declarations, expressions, owner, index);
    if !known || types == TYPE_NEVER { return AssignmentArray {}; }
    var result = AssignmentArray { types: types, array: true };
    if callee.kind != ExpressionKind.Property || call.type_arguments > 0 { return result; }
    let name = source[callee.token.start..callee.token.end];
    if (name == "map" || name == "flatMap" || name == "filter") && call.right >= 0 && !call.spread_arguments {
        let mapper .= expressions[ungroup(expressions, expressions[call.right].left)];
        if mapper.kind != ExpressionKind.Arrow || mapper.type_start < mapper.type_end || mapper.async_function ||
           mapper.generator { return result; }
        let returned = forwarded_arrow_result(checker, expressions, mapper);
        if returned < 0 { return result; }
        let field = ungroup(expressions, returned);
        let item .= expressions[field];
        if name == "filter" {
            if item.kind != ExpressionKind.Leaf || literal_type(source, item.token) != TYPE_BOOLEAN { return result; }
            if types == TYPE_UNKNOWN {
                let array, element = array_callback_receiver(checker, source, checker.declarations, expressions, owner, callee.left);
                if array { result.types = element; }
            }
        } else if item.kind == ExpressionKind.Object || (item.kind == ExpressionKind.Array && name == "map") {
            result.mapped_call = index;
            return result;
        } else if item.kind == ExpressionKind.Conditional {
            result.literal_elements = field;
            return result;
        } else {
            if mapper.right < 0 { return result; }
            let first .= expressions[mapper.right];
            if item.kind != ExpressionKind.Leaf || first.binding >= 0 || first.left != first.alternate ||
               !spells(source, item.token, source[first.token.start..first.token.end]) { return result; }
        }
    } else if name != "slice" && name != "toReversed" && name != "toSorted" { return result; }
    let original, _, frozen = const_literal_source(checker, source, expressions, owner, callee.left);
    if frozen && expressions[original].kind == ExpressionKind.Array { result.literal_elements = original; }
    return result;
}

fn typed_array_buffer(checker: Checker&, source: const u8[:], view: TypedArraySource) -> const u8[:] {
    if view.buffer.start < view.buffer.end { return source[view.buffer.start..view.buffer.end]; }
    if view.allocated || (checker.libraries & LIB_SHARED_MEMORY) == 0 { return "ArrayBuffer"; }
    return "ArrayBufferLike";
}

fn append_typed_array_type(checker: Checker&, source: const u8[:], display: Diagnostics&, view: TypedArraySource) {
    display.text.append(source[view.name.start..view.name.end]);
    display.text.push('<');
    display.text.append(typed_array_buffer(checker, source, view));
    display.text.push('>');
}

fn append_find_last_parameters(message: Diagnostics&, name: const u8[:], element: u8, abbreviated: bool = false) {
    message.text.append("(value: ");
    append_type(message, element);
    message.text.append(", index: number, array: ");
    message.text.append(name);
    message.text.append(if abbreviated { "<...>)" } else { "<ArrayBuffer>)" });
}

fn append_find_last_overloads(message: Diagnostics&, name: const u8[:], element: u8) {
    message.text.append("{ <S extends ");
    append_type(message, element);
    message.text.append(">(predicate: ");
    append_find_last_parameters(message, name, element);
    message.text.append(" => value is S, thisArg?: any): S | undefined; (predicate: ");
    append_find_last_parameters(message, name, element, true);
    message.text.append(" => unknown, thisArg?: any): ");
    append_type(message, element);
    message.text.append(" | undefined; }");
}

// In 7.1, named members precede symbol keys. ES2023 adds findLast,
// whose predicate parameter exposes the concrete typed array first.
fn append_find_last_difference(message: Diagnostics&, from: const u8[:], to: const u8[:], element: u8, direct: bool) {
    message.text.append(if direct { "  Types of property 'findLast' are incompatible.\n" }
                        else { "  The types returned by 'filter(...).findLast' are incompatible between these types.\n" });
    message.text.append("    Type '");
    append_find_last_overloads(message, from, element);
    message.text.append("' is not assignable to type '");
    append_find_last_overloads(message, to, element);
    message.text.append("'.\n      Types of parameters 'predicate' and 'predicate' are incompatible.\n        Type '");
    append_find_last_parameters(message, to, element);
    message.text.append(" => unknown' is not assignable to type '");
    append_find_last_parameters(message, from, element);
    message.text.append(" => value is any'.\n          Signature '");
    append_find_last_parameters(message, to, element);
    message.text.append(": unknown' must be a type predicate.\n");
}

fn append_tag_difference(message: Diagnostics&, from: const u8[:], to: const u8[:], indent: i64,
                         method: const u8[:] = "") {
    for _ in indent { message.text.append("  "); }
    if method.len == 0 {
        message.text.append("Types of property '[Symbol.toStringTag]' are incompatible.\n");
    } else {
        message.text.append("The types returned by '");
        message.text.append(method);
        message.text.append("(...)[Symbol.toStringTag]' are incompatible between these types.\n");
    }
    for _ in indent { message.text.append("  "); }
    message.text.append("  Type '\"");
    message.text.append(from);
    message.text.append("\"' is not assignable to type '\"");
    message.text.append(to);
    message.text.append("\"'.\n");
}

fn append_buffer_difference(checker: Checker&, supplied: const u8[:], expected: const u8[:], property: bool) {
    let message = checker.diagnostics;
    var depth = 1;
    if property {
        message.text.append("  Types of property 'buffer' are incompatible.\n");
        depth += 1;
    }
    if supplied == "ArrayBufferLike" {
        for _ in depth { message.text.append("  "); }
        message.text.append("Type 'ArrayBufferLike' is not assignable to type '");
        message.text.append(expected);
        message.text.append("'.\n");
        depth += 1;
    }
    let shared = expected == "SharedArrayBuffer";
    let other = if shared { "ArrayBuffer" } else { "SharedArrayBuffer" };
    for _ in depth { message.text.append("  "); }
    message.text.append("Type '");
    message.text.append(other);
    if (checker.libraries & (if shared { LIB_GROWABLE_BUFFER } else { LIB_RESIZABLE_BUFFER })) != 0 {
        message.text.append("' is missing the following properties from type '");
        message.text.append(expected);
        message.text.append(if shared { "': growable, grow\n" } else { "': resizable, resize, detached, transfer, transferToFixedLength\n" });
    } else {
        message.text.append("' is not assignable to type '");
        message.text.append(expected);
        message.text.append("'.\n");
        append_tag_difference(message, other, expected, depth + 1);
    }
}

fn append_array_element_difference(message: Diagnostics&, supplied: const u8[:], expected: const u8[:], bigint: bool) {
    // The first incompatible member depends on the order of the target's library declarations.
    if bigint {
        message.text.append("  Types of property 'every' are incompatible.\n");
        message.text.append("    Type '(predicate: (value: bigint, index: number, array: ");
        message.text.append(supplied);
        message.text.append(") => boolean, thisArg?: any) => boolean' is not assignable to type '(predicate: (value: number, index: number, array: ");
        message.text.append(expected);
        message.text.append(") => unknown, thisArg?: any) => boolean'.\n");
        message.text.append("      Types of parameters 'predicate' and 'predicate' are incompatible.\n");
        message.text.append("        Types of parameters 'value' and 'value' are incompatible.\n");
        message.text.append("          Type 'bigint' is not assignable to type 'number'.\n");
    } else {
        message.text.append("  The types returned by 'entries()' are incompatible between these types.\n");
        message.text.append("    Type 'ArrayIterator<[number, number]>' is not assignable to type 'ArrayIterator<[number, bigint]>'.\n");
        message.text.append("      Type '[number, number]' is not assignable to type '[number, bigint]'.\n");
        message.text.append("        Type at position 1 in source is not compatible with type at position 1 in target.\n");
        message.text.append("          Type 'number' is not assignable to type 'bigint'.\n");
    }
}

fn check_buffer_target(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64, value: i64,
                       offset: i64, target: const u8[:], argument: bool, constructor: bool = false) -> bool {
    if !constructor && target != "ArrayBufferLike" && (checker.libraries & LIB_SHARED_MEMORY) != 0 {
        let span = typed_array_buffer_argument(checker, source, checker.expressions, owner, value, true);
        let declared = source[span.start..span.end];
        let narrowed = if declared == "ArrayBufferLike" {
            narrowed_instance_name(checker, source, owner, ungroup(checker.expressions, value), true)
        } else { "" };
        let buffer = if narrowed.len > 0 { narrowed } else { declared };
        if buffer.len > 0 && buffer != target && (narrowed.len > 0 ||
           unrefined_object_receiver(checker, source, checker.declarations, checker.expressions, owner, value)) {
            let shared = target == "SharedArrayBuffer";
            if buffer == "ArrayBufferLike" {
                report_assignment_difference(checker, source, path, offset, buffer, target, argument);
                append_buffer_difference(checker, if shared { "ArrayBuffer" } else { "SharedArrayBuffer" }, target, false);
                return true;
            }
            if (checker.libraries & (if shared { LIB_GROWABLE_BUFFER } else { LIB_RESIZABLE_BUFFER })) != 0 {
                return missing_library_members(checker, source, path, offset, buffer, target,
                    if shared { "growable grow" } else { "resizable resize detached transfer transferToFixedLength" });
            }
            if (checker.libraries & LIB_WELL_KNOWN_SYMBOLS) != 0 {
                report_assignment_difference(checker, source, path, offset, buffer, target, argument);
                append_tag_difference(checker.diagnostics, buffer, target, 1);
                return true;
            }
        }
    }
    var view = TypedArraySource {};
    typed_array_receiver(checker, source, checker.expressions, owner, value, view);
    if view.name.start == view.name.end { return false; }
    let from = source[view.name.start..view.name.end];
    let data = from == "DataView";
    let union = target == "ArrayBufferLike" && (checker.libraries & LIB_SHARED_MEMORY) != 0;
    let shared = union || target == "SharedArrayBuffer";
    let expected = if shared { "SharedArrayBuffer" } else { "ArrayBuffer" };
    var names = if data { "slice" } else { "" };
    if shared && (checker.libraries & LIB_GROWABLE_BUFFER) != 0 {
        names = if data { "slice growable maxByteLength grow" } else { "growable maxByteLength grow" };
    } else if !shared && (checker.libraries & LIB_RESIZABLE_BUFFER) != 0 {
        names = if data { "slice maxByteLength resizable resize detached transfer transferToFixedLength" }
                else { "maxByteLength resizable resize detached transfer transferToFixedLength" };
    }
    if names.len == 0 && (checker.libraries & LIB_SYMBOL) == 0 { return false; }
    var supplied = Diagnostics {};
    append_typed_array_type(checker, source, supplied, view);
    let outer = if !constructor { if union { target } else { expected } }
                else if union { "ArrayBufferLike & { BYTES_PER_ELEMENT?: undefined; }" }
                else { "ArrayBuffer & { BYTES_PER_ELEMENT?: undefined; }" };
    let nested = constructor || union;
    if nested || names.len == 0 {
        report_assignment_difference(checker, source, path, offset, supplied.text, outer, argument);
    }
    let message = checker.diagnostics;
    var depth = 1;
    if constructor && union {
        message.text.append("  Type '");
        message.text.append(supplied.text);
        message.text.append("' is not assignable to type 'SharedArrayBuffer & { BYTES_PER_ELEMENT?: undefined; }'.\n  ");
        depth += 1;
    }
    if names.len > 0 {
        return missing_library_members(checker, source, path, offset, supplied.text, expected, names, nested);
    }
    if nested {
        message.text.append("  Type '");
        message.text.append(supplied.text);
        message.text.append("' is not assignable to type '");
        message.text.append(expected);
        message.text.append("'.\n");
        depth += 1;
    }
    append_tag_difference(message, from, expected, depth,
                          if typed_array_buffer(checker, source, view) == expected { "" } else { "slice" });
    return true;
}

fn check_typed_array_target(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                            target: TypedArraySource, value: i64, offset: i64, argument: bool) -> bool {
    var actual = TypedArraySource {};
    let element = typed_array_receiver(checker, source, checker.expressions, owner, value, actual);
    if actual.name.start == actual.name.end { return false; }
    let from = source[actual.name.start..actual.name.end];
    let to = source[target.name.start..target.name.end];
    let buffer = typed_array_buffer(checker, source, actual);
    let wanted = typed_array_buffer(checker, source, target);
    if (wanted != "ArrayBuffer" && wanted != "SharedArrayBuffer" && wanted != "ArrayBufferLike") ||
       (buffer != "ArrayBuffer" && buffer != "SharedArrayBuffer" && buffer != "ArrayBufferLike") { return false; }
    let incompatible = wanted != buffer && wanted != "ArrayBufferLike";
    if !incompatible && (from == to || ((checker.libraries & LIB_SYMBOL) == 0 && from != "DataView" && to != "DataView")) {
        return false;
    }
    var supplied = Diagnostics {};
    var expected = Diagnostics {};
    append_typed_array_type(checker, source, supplied, actual);
    append_typed_array_type(checker, source, expected, target);
    let encoded = to == "Uint8Array" && ((checker.libraries & LIB_UINT8_ENCODING) != 0 ||
                  (checker.libraries & LIB_ES2026_BUNDLE) != 0);
    if from == "DataView" && to != from {
        let bigint = typed_array_element(to) == TYPE_BIGINT;
        let names = if bigint { "BYTES_PER_ELEMENT copyWithin entries every" } else { "BYTES_PER_ELEMENT copyWithin every fill" };
        var count = 21;
        if (checker.libraries & LIB_ITERABLE) != 0 { count += 4; }
        if (checker.libraries & LIB_ARRAY_INCLUDES) != 0 { count += 1; }
        if (checker.libraries & LIB_ARRAY_AT) != 0 { count += 1; }
        if (checker.libraries & LIB_ARRAY_COPY) != 0 { count += 5; }
        if encoded { count += 4; }
        return missing_library_members(checker, source, path, offset, supplied.text, expected.text, names, false, count);
    }
    if to == "DataView" && from != to {
        var count = 16;
        if (checker.libraries & LIB_BIGINT) != 0 { count += 4; }
        if (checker.libraries & LIB_FLOAT16) != 0 { count += 2; }
        return missing_library_members(checker, source, path, offset, supplied.text, expected.text,
                                       "getFloat32 getFloat64 getInt8 getInt16", false, count);
    }
    if encoded && from != to {
        return missing_library_members(checker, source, path, offset, supplied.text, expected.text,
                                       "toBase64 setFromBase64 toHex setFromHex");
    }
    report_assignment_difference(checker, source, path, offset, supplied.text, expected.text, argument);
    if incompatible {
        append_buffer_difference(checker, buffer, wanted, from != to);
    } else if element != typed_array_element(to) {
        append_array_element_difference(checker.diagnostics, supplied.text, expected.text, element == TYPE_BIGINT);
    } else if checker.typescript && (checker.libraries & LIB_ARRAY_COPY) != 0 {
        append_find_last_difference(checker.diagnostics, from, to, element, wanted == "ArrayBuffer");
    } else {
        append_tag_difference(checker.diagnostics, from, to, 1, if wanted == "ArrayBuffer" { "" } else { "filter" });
    }
    return true;
}

fn check_typed_array_assignment(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                                target: AssignmentArray, index: i64, offset: i64) -> bool {
    var view = TypedArraySource {};
    typed_array_receiver(checker, source, checker.expressions, owner, index, view);
    if view.name.start == view.name.end { return false; }
    var supplied = Diagnostics {};
    var expected = Diagnostics {};
    append_typed_array_type(checker, source, supplied, view);
    append_assignment_array(checker, source, expected, target);
    if source[view.name.start..view.name.end] == "DataView" {
        let names = if target.frozen { "length concat join slice" } else { "length pop push concat" };
        return missing_library_members(checker, source, path, offset, supplied.text, expected.text, names,
                                       false, array_member_count(checker.libraries, target.frozen));
    }
    // In addition to the readonly members, typed arrays lack five mutating methods.
    let names = if target.frozen && checker.typescript { "concat flatMap flat toSpliced [Symbol.unscopables]" }
                else if target.frozen { "concat [Symbol.unscopables] flatMap flat toSpliced" }
                else { "pop push concat shift splice unshift [Symbol.unscopables] flatMap flat toSpliced" };
    return missing_library_members(checker, source, path, offset, supplied.text, expected.text, names);
}

// A plain function may be callable like Array but lacks the constructor's
// static members. Their declaration order depends on the selected libraries.
fn check_array_constructor_assignment(checker: Checker&, source: const u8[:], path: const u8[:],
                                      owner: i64, offset: i64, value: i64) -> bool {
    let expressions = checker.expressions;
    let index = ungroup(expressions, value);
    let arrow .= expressions[index];
    if arrow.kind != ExpressionKind.Arrow || arrow.generator || (checker.libraries & LIB_ES5) == 0 { return false; }
    var supplied = Diagnostics {};
    if arrow.right < 0 && arrow.body < 0 && arrow.left >= 0 {
        // A parameterless concise arrow is checked against the combined
        // contextual return type of Array's three call signatures.
        let body .= expressions[ungroup(expressions, arrow.left)];
        if body.kind != ExpressionKind.Leaf { return false; }
        let types = literal_type(source, body.token);
        if types == TYPE_UNKNOWN { return false; }
        if (types & TYPE_NULLISH) != 0 && !checker.strict_null_checks {
            if arrow.async_function { return false; }
            supplied.text.append("() => any");
        } else {
            if arrow.async_function { supplied.text.append("Promise<"); }
            append_type(supplied, types);
            if arrow.async_function { supplied.text.push('>'); }
            seek_diagnostic(checker, source, expression_start(expressions, arrow.left));
            report_named_type_mismatch(checker.diagnostics, path, checker.position, supplied.text, "any[] | T[] | T[]");
            checker.failed = true;
            return true;
        }
    } else {
        var result = FunctionResultDisplay {};
        if arrow.async_function || !append_function_value(checker, source, owner, index, supplied, result,
                                                         arrow.generic_start < arrow.generic_end) { return false; }
    }
    let names = if checker.typescript { "isArray from of fromAsync [Symbol.species]" }
                else { "isArray from of [Symbol.species] fromAsync" };
    return missing_library_members(checker, source, path, offset, supplied.text, "ArrayConstructor", names);
}

fn missing_library_members(checker: Checker&, source: const u8[:], path: const u8[:], offset: i64,
                           supplied: const u8[:], expected: const u8[:], names: const u8[:],
                           nested: bool = false, total: i64 = 0) -> bool {
    var missing: Span[5] = default<Span[5]>();
    var count = 0;
    var start = 0;
    for end in names.len + 1 {
        if end < names.len && names[end] != ' ' { continue; }
        let name = names[start..end];
        if (name != "[Symbol.unscopables]" || (checker.libraries & LIB_SYMBOL) != 0) &&
           (expected != "ArrayConstructor" ||
            ((name != "from" || (checker.libraries & (LIB_ES2015_CORE | LIB_ITERABLE)) != 0) &&
             (name != "of" || (checker.libraries & LIB_ES2015_CORE) != 0) &&
             (name != "fromAsync" || (checker.libraries & (LIB_ES2026_BUNDLE | LIB_ARRAY_FROM_ASYNC)) != 0) &&
             (name != "[Symbol.species]" || (checker.libraries & LIB_WELL_KNOWN_SYMBOLS) != 0))) &&
           ((name != "flat" && name != "flatMap") || (checker.libraries & LIB_ARRAY_FLAT) != 0) &&
           (name != "toSpliced" || (checker.libraries & LIB_ARRAY_COPY) != 0) {
            if count < missing.len { missing[count] = Span { start: start, end: end }; }
            count += 1;
        }
        start = end + 1;
    }
    if total > count { count = total; }
    let shown = if count > missing.len { 4 } else { count };
    if !nested { seek_diagnostic(checker, source, offset); }
    report_missing_required_properties(checker.diagnostics, path, checker.position, supplied, expected,
                                       names, missing[..shown], count - shown, nested);
    checker.failed = true;
    return true;
}

fn primitive_missing_class_field(checker: Checker&, source: const u8[:], base: Span, actual: u8) -> bool {
    let origin, _ = class_annotation_origin(checker, source, base.start, base.end);
    if origin < checker.declaration_base || origin >= checker.declaration_base + checker.declarations.len { return false; }
    let declaration .= checker.all_declarations[origin];
    if !declaration.class_declaration || declaration.generic_count > 0 { return false; }
    for index in origin + 1..origin + 1 + declaration.class_member_count {
        let field .= checker.all_declarations[index];
        if field.static_member || field.static_block || field.computed_key >= 0 ||
           scan_spells(source, field.name.end, "?") { continue; }
        let name = object_member_name(source, field.name);
        if name == "constructor" || object_prototype_property(name) { continue; }
        if !contains_sorted_name(primitive_members(actual), name) { return true; }
    }
    return false;
}

// Contextual typing preserves a fresh literal when its primitive kind is
// represented by literals in the target. Boolean literals also survive
// widening when they occur in an object or array literal.
fn check_contextual_literal(checker: Checker&, source: const u8[:], path: const u8[:], input_value: const Expression&,
                            context: Span, actual: u8, offset: i64, optional: bool,
                            write: i64 = -1, owner: i64 = -1, callback_result: bool = false) -> bool {
    let value = satisfies_literal(checker, source, input_value);
    let exact = write >= 0 && optional && checker.exact_optional_property_types;
    let variable = write >= 0 && value.token.kind == TokenKind.Identifier &&
                   literal_type(source, value.token) == TYPE_UNKNOWN && actual != TYPE_UNDEFINED && actual != TYPE_NULL;
    if value.kind != ExpressionKind.Leaf || actual == TYPE_UNKNOWN || actual == TYPE_NEVER ||
       (!variable && actual != TYPE_UNDEFINED && literal_type(source, value.token) != actual) ||
       ((actual & TYPE_NULLISH) != 0 && !checker.strict_null_checks) ||
       (optional && !exact && actual == TYPE_UNDEFINED) { return false; }
    let span = contextual_type_span(checker, source, context.start, context.end);
    let nodes = checker.type_members;
    if span.start < 0 || span.start >= span.end { return false; }
    var annotation = Span { start: 0, end: 0 };
    if variable {
        if !plain_discriminant_literal(source, nodes[span.start].token) { return false; }
        let first, last, _ = expression_annotation(checker, source, checker.declarations, checker.expressions, owner, write);
        annotation = Span { start: first, end: last };
    }
    var input = Diagnostics {};
    if variable {
        var detail = Diagnostics {};
        if !incompatible_literal_source(checker, source, owner, write, actual, annotation, span, input, detail) ||
           detail.text.len > 0 { return false; }
    }
    var types = TYPE_UNKNOWN;
    var options: Token[>..<] = [];
    var explicit_undefined = false;
    var has_true = false;
    var has_false = false;
    for at in span.start..span.end {
        let part .= nodes[at];
        if part.kind != TypeSyntaxKind.Name || part.keyof || part.intersection || part.base_end != at + 1 ||
           part.jsdoc_prefix >= 0 || part.jsdoc_suffix != 0 { return false; }
        if spells(source, part.token, "undefined") {
            if actual == TYPE_UNDEFINED { return false; }
            explicit_undefined = true;
            continue;
        }
        if !plain_discriminant_literal(source, part.token) { return false; }
        if discriminant_literal_equal(source, part.token, value.token) { return false; }
        let kind = literal_type(source, part.token);
        if write >= 0 && kind == TYPE_NULL && actual == TYPE_NULL { return false; }
        if kind == TYPE_BOOLEAN {
            if spells(source, part.token, "true") { has_true = true; } else { has_false = true; }
        }
        types |= kind;
        options.push(part.token);
    }
    if (write >= 0 || callback_result) && (types & ~TYPE_NULLISH) == 0 { return false; }
    let alias = context.start + 1 == context.end && nodes[context.start].kind == TypeSyntaxKind.Name &&
                span.start != context.start && span.start + 1 < span.end;
    // Adding undefined to an optional property creates a new union. Keep the
    // original alias if the annotation already included undefined.
    let added = optional && !exact && checker.strict_null_checks && !explicit_undefined;
    let undef = explicit_undefined || added;
    let narrow = (write >= 0 || callback_result) && (!alias || added) && (actual & TYPE_NULLISH) == 0 &&
                 options.len == (if (types & TYPE_NULL) != 0 { 2 } else { 1 });
    var target = Diagnostics {};
    if alias && !narrow { append_token(source, nodes[context.start].token, target.text); }
    else if has_true && has_false && types == TYPE_BOOLEAN { target.text.append("boolean"); }
    else {
        sort(options) { a, b => earlier_array_literal(source, a, b) }
        for i in options.len {
            if narrow && literal_type(source, options[i]) == TYPE_NULL { continue; }
            if i > 0 && discriminant_literal_equal(source, options[i - 1], options[i]) { continue; }
            if target.text.len > 0 { target.text.append(" | "); }
            if !append_assignment_literal(source, options[i], target) { return false; }
        }
    }
    if undef && (!alias || (write >= 0 && added)) && !narrow &&
       (options.len != 1 || (types & TYPE_NULLISH) != 0 || (actual & TYPE_NULLISH) != 0) {
        if target.text.len > 0 { target.text.append(" | "); }
        target.text.append("undefined");
    }
    if target.text.len == 0 { return false; }
    if exact && actual == TYPE_UNDEFINED {
        seek_diagnostic(checker, source, offset);
        report_exact_optional_write(checker.diagnostics, path, checker.position, actual, TYPE_UNKNOWN, "", target.text);
        checker.failed = true;
        return true;
    }
    if write >= 0 && has_true && has_false && types == TYPE_BOOLEAN && !undef && (actual & TYPE_BOOLEAN) == 0 {
        input.text.resize(0, 0);
        append_type(input, actual);
    } else if !variable {
        if (write >= 0 && actual != TYPE_UNDEFINED) || (actual == TYPE_BOOLEAN && !callback_result) || (types & actual) != 0 {
            if !plain_discriminant_literal(source, value.token) || !append_assignment_literal(source, value.token, input) { return false; }
        } else { append_type(input, actual); }
    }
    report_assignment_difference(checker, source, path, offset, input.text, target.text, false);
    return true;
}

// A union of named records rejects a primitive only if every alternative
// rejects it. In particular, strings already have a numeric length.
fn check_primitive_record_union(checker: Checker&, source: const u8[:], path: const u8[:], context: Span,
                                union: Span, actual: u8, offset: i64, argument: bool) -> bool {
    var names: Token[>..<] = [];
    for i in union.start..union.end {
        let part .= checker.type_members[i];
        if part.kind != TypeSyntaxKind.Name || part.keyof || part.intersection || part.end != i + 1 ||
           part.base_end != part.end || part.token.kind != TokenKind.Identifier { return false; }
        let first, last = object_member_span(checker, source, checker.declarations, i, i + 1, true);
        if first >= last { return false; }
        let rejected, _ = incompatible_primitive_fields(checker, source, Span { start: first, end: last }, actual);
        if rejected == TYPE_UNKNOWN { return false; }
        let name = source[part.token.start..part.token.end];
        var pos = names.len;
        while pos > 0 && compare(name, source[names[pos-1].start..names[pos-1].end]) < 0 { pos -= 1; }
        if pos > 0 && name == source[names[pos-1].start..names[pos-1].end] { continue; }
        names.push(part.token);
        var move = names.len - 1;
        while move > pos { names[move] = names[move-1]; move -= 1; }
        names[pos] = part.token;
    }
    if names.len < 2 { return false; }
    var expected = Diagnostics {};
    if context.start + 1 == context.end && checker.type_members[context.start].kind == TypeSyntaxKind.Name {
        append_token(source, checker.type_members[context.start].token, expected.text);
    } else {
        // The TS node builder charges each symbol twice plus the separator.
        // Keep the final constituent visible when shortening a long list.
        var width = 0;
        var i = 0;
        while i < names.len {
            if i > 0 { expected.text.append(" | "); }
            if width > 160 && names.len - i > 4 {
                expected.text.append("... ");
                format(expected.text, names.len - i - 1);
                expected.text.append(" more ... | ");
                i = names.len - 1;
            }
            append_token(source, names[i], expected.text);
            width += 2 * (names[i].end - names[i].start + 1) + 2;
            i += 1;
        }
    }
    report_assignment_difference(checker, source, path, offset, primitive_name(actual), expected.text, argument);
    return true;
}

// A primitive element mask cannot represent arrays of objects, tuples, or
// records. Compare the outer structure before giving up on an unknown mask.
fn check_primitive_structure(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                             context: Span, value: i64, actual: u8, offset: i64, argument: bool, element: bool = false,
                             optional: bool = false, array_element: Span = Span { start: 0, end: 0 }) -> bool {
    if value < 0 { return false; }
    return check_primitive_result(checker, source, path, owner, context, value, actual, offset, argument,
                                  element, optional, array_element);
}

// A computed result has no source literal or enum member of its own.
fn check_primitive_result(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                          context: Span, value: i64, actual: u8, offset: i64, argument: bool, element: bool = false,
                          optional: bool = false, array_element: Span = Span { start: 0, end: 0 }) -> bool {
    if actual == TYPE_UNKNOWN || actual == TYPE_NEVER || (actual & (actual - 1)) != 0 { return false; }
    let nullish = (actual & TYPE_NULLISH) != 0;
    if nullish && !checker.strict_null_checks { return false; }
    let nodes = checker.type_members;
    if invalid_assignment_arity(checker, source, context) { return false; }
    let resolved = contextual_type_span(checker, source, context.start, context.end);
    if resolved.start < 0 || resolved.start >= resolved.end { return false; }
    if nodes[resolved.start].end < resolved.end && !element && !optional {
        if check_primitive_record_union(checker, source, path, context, resolved, actual, offset, argument) { return true; }
    }
    let part = nonnull_union_constituent(checker, source, resolved);
    let nullable = part.start < part.end;
    let base = if nullable { part } else { resolved };
    let head .= nodes[base.start];
    // A T[] element shares the syntax node of its enclosing array.
    if head.end < base.end || head.base_end > base.end || head.keyof || head.intersection { return false; }
    if head.end > base.end && nodes[base.end].kind != TypeSyntaxKind.ArraySuffix { return false; }
    let jsdoc_nullable = head.jsdoc_suffix == '?' || (head.jsdoc_prefix >= 0 && source[head.jsdoc_prefix] == '?');
    let allowed = if nullable { annotation_nullish_type(checker, source, resolved.start, resolved.end) }
                  else if jsdoc_nullable { TYPE_NULL } else { TYPE_UNKNOWN };
    if nullish && (allowed & actual) != 0 { return false; }
    let array = (head.base_end < base.end && nodes[base.end - 1].kind == TypeSyntaxKind.ArraySuffix) ||
        (head.kind == TypeSyntaxKind.Generic && head.arguments == 1 &&
         (spells(source, head.token, "Array") || spells(source, head.token, "ReadonlyArray")) &&
         unshadowed_standard_type(checker, source, head.token));
    let tuple = head.kind == TypeSyntaxKind.Tuple && head.base_end == base.end;
    var weak = false;
    var signature = -1;
    if !array && !tuple {
        let named = head.kind == TypeSyntaxKind.Name || (head.kind == TypeSyntaxKind.Qualified && head.arguments == 0);
        if head.kind != TypeSyntaxKind.Object && !named && head.kind != TypeSyntaxKind.Generic { return false; }
        let first, last = object_member_span(checker, source, checker.declarations, base.start, base.end, true);
        if first >= last {
            if (!named && !(nullish && head.kind == TypeSyntaxKind.Generic)) ||
               !structural_target(checker, source, base) ||
               (!nullish && !primitive_missing_class_field(checker, source, base, actual)) { return false; }
        } else if nodes[first].kind == TypeSyntaxKind.IndexSignature && nodes[first].end == last &&
                  nodes[first].base_end == first + 2 && nodes[first].base_end < last {
            let key = nodes[first + 1].token;
            if !spells(source, key, "string") && !spells(source, key, "symbol") && !spells(source, key, "number") { return false; }
            // Strings expose a numeric index whose values are strings.
            if actual == TYPE_STRING && spells(source, key, "number") {
                let element = resolve_annotation(checker, source, checker.declarations, nodes, first + 2, last);
                if element == TYPE_UNKNOWN || (element & TYPE_STRING) != 0 { return false; }
            }
            signature = first;
        } else {
            let rejected, no_common_key = incompatible_primitive_fields(checker, source, Span { start: first, end: last }, actual);
            if rejected == TYPE_UNKNOWN { return false; }
            weak = no_common_key;
        }
    }
    let alias = context.start + 1 == context.end && nodes[context.start].kind == TypeSyntaxKind.Name;
    let target = if alias || nullish { context } else { base };
    var expected = Diagnostics {};
    if alias {
        if !append_assertion_target(checker, source, owner, context, expected) {
            append_token(source, nodes[context.start].token, expected.text);
        }
    } else if signature >= 0 && head.kind == TypeSyntaxKind.Object {
        let index .= nodes[signature];
        expected.text.append(if index.readonly_property { "{ readonly [" } else { "{ [" });
        append_token(source, index.token, expected.text);
        expected.text.append(": ");
        append_token(source, nodes[signature + 1].token, expected.text);
        expected.text.append("]: ");
        let element = Span { start: index.base_end, end: index.end };
        if !append_jsx_prop_annotation(checker, source, checker.declarations, element, false, expected) { return false; }
        expected.text.append("; }");
        if nullish && allowed != TYPE_UNKNOWN { expected.text.append(" | "); append_type(expected, allowed); }
    } else if tuple {
        if !append_tuple_diagnostic(checker, source, base, expected) { return false; }
        if nullish && allowed != TYPE_UNKNOWN { expected.text.append(" | "); append_type(expected, allowed); }
    } else if array && array_element.start < array_element.end {
        if !append_signature_atom(checker, source, array_element, expected) { return false; }
        expected.text.append("[]");
    } else if array && spells(source, head.token, "*") {
        expected.text.append("any");
        for suffix in nodes[head.base_end..base.end] {
            if suffix.kind != TypeSyntaxKind.ArraySuffix { return false; }
            expected.text.append("[]");
        }
    } else if head.kind == TypeSyntaxKind.Qualified {
        if !append_assignment_reference(checker, source, TypeView { syntax: target, owner: owner }, expected) { return false; }
    } else if !(array && nullish && append_nullish_array_target(checker, source, owner, target, expected)) &&
              !append_jsx_prop_annotation(checker, source, checker.declarations, target, false, expected) { return false; }
    if optional && nullish && (allowed & TYPE_UNDEFINED) == 0 { expected.text.append(" | undefined"); }
    var supplied = Diagnostics {};
    if value >= 0 && checker.has_enum_bindings && (actual == TYPE_NUMBER || actual == TYPE_STRING) {
        let input = ungroup(checker.expressions, value);
        let annotation = if checker.expressions[input].kind == ExpressionKind.Leaf {
            literal_reference_annotation(checker, source, owner, input)
        } else { Span { start: 0, end: 0 } };
        primitive_enum_display(checker, source, owner, input, annotation, supplied, true);
    }
    if value >= 0 && supplied.text.len == 0 && (weak || (alias && nullable)) && (!element || actual == TYPE_BOOLEAN) {
        append_argument_literal(checker, source, owner, value, actual, supplied);
    }
    if supplied.text.len == 0 { append_type(supplied, actual); }
    if weak {
        report_no_shared_properties(checker, source, path, offset, supplied.text, expected.text);
    } else { report_assignment_difference(checker, source, path, offset, supplied.text, expected.text, argument); }
    return true;
}

fn report_no_shared_properties(checker: Checker&, source: const u8[:], path: const u8[:], offset: i64,
                               supplied: const u8[:], expected: const u8[:]) {
    seek_diagnostic(checker, source, offset);
    append_diagnostic_position(checker.diagnostics, path, checker.position);
    checker.diagnostics.text.append("TS2559: Type '");
    checker.diagnostics.text.append(supplied);
    checker.diagnostics.text.append("' has no properties in common with type '");
    checker.diagnostics.text.append(expected);
    checker.diagnostics.text.append("'.\n");
    checker.failed = true;
}

// A nested array in an array literal is contextually typed as a tuple.
// In a tuple slot, the same expression can infer an ordinary array.
fn append_nested_array(checker: Checker&, source: const u8[:], first: i64, tuple: bool, supplied: Diagnostics&,
                       widened: bool = false) -> bool {
    if tuple { supplied.text.push('['); }
    var types = TYPE_UNKNOWN;
    var item = first;
    while item >= 0 {
        let member .= checker.expressions[item];
        if member.left < 0 || spells(source, member.token, "...") { return false; }
        let value .= checker.expressions[ungroup(checker.expressions, member.left)];
        if value.kind != ExpressionKind.Leaf { return false; }
        let kind = if spells(source, value.token, "undefined") { TYPE_UNDEFINED } else { literal_type(source, value.token) };
        if kind == TYPE_UNKNOWN { return false; }
        types |= kind;
        if tuple {
            if item != first { supplied.text.append(", "); }
            if kind == TYPE_BOOLEAN && !widened { append_token(source, value.token, supplied.text); }
            else if widened && !checker.strict_null_checks && (kind & TYPE_NULLISH) != 0 { supplied.text.append("any"); }
            else { append_type(supplied, kind); }
        }
        item = member.right;
    }
    if tuple { supplied.text.push(']'); }
    else if first < 0 { supplied.text.append(if checker.strict_null_checks { "never[]" } else { "any[]" }); }
    else { append_assignment_array(checker, source, supplied, AssignmentArray { types: types, array: true }); }
    return true;
}

fn nested_record_element(checker: Checker&, source: const u8[:], path: const u8[:], value: const Expression&,
                         context: Span, offset: i64, tuple: bool) -> bool {
    let nodes = checker.type_members;
    let head .= nodes[context.start];
    if head.kind != TypeSyntaxKind.Object || head.keyof || head.base_end != context.end ||
       context.start + 1 >= context.end { return false; }
    let fields = Span { start: context.start + 1, end: context.end };
    if value.kind == ExpressionKind.Object {
        let given = AssignmentRecord { literal: value.left, empty_literal: value.left < 0, contextual_literal: true };
        let wanted = AssignmentRecord { fields: fields, site: context.start };
        var item = value.left;
        while item >= 0 {
            let member .= checker.expressions[item];
            if member.alternate >= 0 || member.left < 0 || spells(source, member.token, "...") { return false; }
            let first, last = own_property_annotation(checker, source, object_member_name(source, member.token), fields.start, fields.end);
            if first >= last { return false; }
            let target = assignment_field_type(checker, source, Span { start: first, end: last });
            let actual = literal_assignment_field(checker, source, member.left);
            if target.types == TYPE_UNKNOWN || actual.types == TYPE_UNKNOWN || target.array != actual.array ||
               !assignable(actual.types, target.types, checker.strict_null_checks) { return false; }
            item = member.right;
        }
        return check_missing_record_fields(checker, source, path, given, wanted, offset);
    }
    return array_literal_to_record(checker, source, path, value, AssignmentRecord { fields: fields, site: context.start },
                                   offset, tuple, false, true);
}

// Rest assignment compares the widened properties left after destructuring.
// The result is a fresh record even when the source has a named type.
fn check_object_rest_record(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                            pattern: i64, target: i64, value: i64) {
    let expressions = checker.expressions;
    let nodes = checker.type_members;
    let binding .= expressions[target];
    if binding.kind != ExpressionKind.Leaf || binding.token.kind != TokenKind.Identifier || value < 0 { return; }
    let name = object_member_name(source, binding.token);
    let start, end, _ = expression_annotation(checker, source, checker.declarations, expressions, owner, target);
    if start >= end { return; }
    let wanted = annotated_record(checker, source, owner, start, end);
    if wanted.fields.start >= wanted.fields.end || merged_assignment_record(checker, source, wanted) { return; }
    var part = expressions[pattern].left;
    while part >= 0 {
        if expressions[part].alternate >= 0 { return; }
        part = expressions[part].right;
    }
    let input = ungroup(expressions, value);
    let first, last, initial = expression_annotation(checker, source, checker.declarations, expressions, owner, input);
    var supplied = AssignmentRecord {};
    if first < last {
        supplied = annotated_record(checker, source, owner, first, last);
        if supplied.fields.start >= supplied.fields.end || merged_assignment_record(checker, source, supplied) { return; }
    } else {
        let literal = if expressions[input].kind == ExpressionKind.Object { input }
                      else if initial >= 0 { ungroup(expressions, initial) }
                      else { prior_variable_initializer(checker, source, expressions, owner, input, binding.token.start, false) };
        if literal < 0 || expressions[literal].kind != ExpressionKind.Object { return; }
        supplied.literal = expressions[literal].left;
        supplied.literal_owner = owner;
    }
    var actual = Diagnostics {};
    var expected = Diagnostics {};
    if !append_assignment_record(checker, source, wanted, expected) { return; }
    actual.text.push('{');
    var at = if supplied.literal >= 0 { supplied.literal } else { supplied.fields.start };
    while at >= 0 && (supplied.literal >= 0 || at < supplied.fields.end) {
        let current = at;
        if supplied.literal >= 0 {
            if expressions[current].alternate >= 0 { return; }
            at = expressions[current].right;
        } else {
            if nodes[current].kind != TypeSyntaxKind.ObjectProperty || nodes[current].optional || nodes[current].end <= at { return; }
            at = nodes[current].end;
        }
        let token = if supplied.literal >= 0 { expressions[current].token } else { nodes[current].token };
        if token.kind != TokenKind.Identifier { return; }
        if !object_rest_keeps_property(source, expressions, pattern, name, object_member_name(source, token)) { continue; }
        let field = assignment_field(checker, source, supplied, current);
        if field.types == TYPE_UNKNOWN || field.array { return; }
        actual.text.push(' ');
        append_token(source, token, actual.text);
        actual.text.append(": ");
        append_assignment_field(actual, field);
        actual.text.push(';');
    }
    let nonempty = actual.text.len > 1;
    actual.text.append(if nonempty { " }" } else { "}" });
    var missing: Span[5] = default<Span[5]>();
    var count = 0;
    var shared = false;
    var mismatch = -1;
    var received = AssignmentField {};
    at = wanted.fields.start;
    while at < wanted.fields.end {
        let current = at;
        let field .= nodes[current];
        if field.kind != TypeSyntaxKind.ObjectProperty || field.end <= at || field.token.kind != TokenKind.Identifier { return; }
        at = field.end;
        let key = object_member_name(source, field.token);
        if object_prototype_property(key) { return; }
        var index = -1;
        if object_rest_keeps_property(source, expressions, pattern, name, key) {
            if supplied.literal >= 0 {
                index = supplied.literal;
                while index >= 0 && object_member_name(source, expressions[index].token) != key { index = expressions[index].right; }
            } else {
                let a, b = own_property_annotation(checker, source, key, supplied.fields.start, supplied.fields.end);
                if a < b { index = a - 1; }
            }
        }
        if index < 0 {
            if !field.optional {
                if count < missing.len { missing[count] = Span { start: field.token.start, end: field.token.end }; }
                count += 1;
            }
            continue;
        }
        shared = true;
        let required = assignment_field(checker, source, wanted, current);
        let given = assignment_field(checker, source, supplied, index);
        if mismatch < 0 && required.types != TYPE_UNKNOWN && !required.array &&
           !assignable(given.types, required.types, checker.strict_null_checks) {
            mismatch = current;
            received = given;
        }
    }
    let offset = binding.token.start;
    if count > 0 {
        seek_diagnostic(checker, source, offset);
        let shown = min(count, missing.len);
        report_missing_required_properties(checker.diagnostics, path, checker.position, actual.text, expected.text,
                                           source, missing[..shown], count - shown);
        checker.failed = true;
    } else if nonempty && !shared {
        report_no_shared_properties(checker, source, path, offset, actual.text, expected.text);
    } else if mismatch >= 0 {
        report_assignment_difference(checker, source, path, offset, actual.text, expected.text, false);
        append_record_field_difference(checker.diagnostics, object_member_name(source, nodes[mismatch].token),
                                       received, assignment_field(checker, source, wanted, mismatch), false);
    }
}

// The sole rest binding receives an array. After a positional binding the
// rest is the widened suffix of the contextually typed tuple.
fn check_array_rest_record(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                           index: i64, tail: const Expression&, tuple: bool) {
    let expressions = checker.expressions;
    let target .= expressions[index];
    if target.kind != ExpressionKind.Leaf || target.token.kind != TokenKind.Identifier { return; }
    let start, end, _ = expression_annotation(checker, source, checker.declarations, expressions, owner, index);
    var record = AssignmentRecord {};
    if start < end {
        record = annotated_record(checker, source, owner, start, end);
    } else {
        let initial = prior_variable_initializer(checker, source, expressions, owner, index, target.token.start, false);
        if initial < 0 { return; }
        let literal .= expressions[ungroup(expressions, initial)];
        if literal.kind != ExpressionKind.Object || literal.left < 0 { return; }
        record.literal = literal.left;
    }
    array_literal_to_record(checker, source, path, tail, record, target.token.start, tuple, false, false, true);
}

fn array_literal_to_record(checker: Checker&, source: const u8[:], path: const u8[:], value: const Expression&,
                           record: AssignmentRecord, offset: i64, tuple: bool, argument: bool, nested: bool,
                           widened: bool = false) -> bool {
    let nodes = checker.type_members;
    let fields = if record.interface_index >= 0 { declaration_type_shape(nodes, checker.declarations[record.interface_index]) }
                 else { record.fields };
    if (fields.start >= fields.end && record.literal < 0) || augmented_array(checker) { return false; }
    var missing: Span[5] = default<Span[5]>();
    var required = 0;
    var shared = false;
    var length_type = -1;
    var missing_index = false;
    var tuple_context = tuple;
    var entry = record.literal;
    while entry >= 0 {
        let property .= checker.expressions[entry];
        let token = property.token;
        if property.left < 0 || property.alternate >= 0 || spells(source, token, "...") ||
           numeric_index_property(source, token) { return false; }
        let name = object_member_name(source, token);
        if object_prototype_property(name) || contains_sorted_name(ARRAY_MEMBERS, name) { shared = true; }
        else {
            if required < missing.len { missing[required] = Span { start: token.start, end: token.end }; }
            required += 1;
        }
        entry = property.right;
    }
    var index = fields.start;
    while index < fields.end {
        let field .= nodes[index];
        if !nested && field.kind == TypeSyntaxKind.IndexSignature && field.end == fields.end && index == fields.start &&
           field.arguments == 1 && field.base_end + 1 == field.end &&
           broad_index_keys(source, nodes, index + 1, field.base_end) == TYPE_STRING {
            let token = nodes[field.base_end].token;
            let expected = primitive_type(source, token);
            if expected == TYPE_UNKNOWN && !spells(source, token, "unknown") { return false; }
            var item = value.left;
            while item >= 0 {
                let entry .= checker.expressions[item];
                if entry.left < 0 { return false; }
                let element = literal_assignment_field(checker, source, entry.left);
                if element.types == TYPE_UNKNOWN || element.array ||
                   (expected != TYPE_UNKNOWN && !assignable(element.types, expected, checker.strict_null_checks)) { return false; }
                item = entry.right;
            }
            missing_index = true;
            break;
        }
        if field.kind != TypeSyntaxKind.ObjectProperty || field.end <= index { return false; }
        let name = object_member_name(source, field.token);
        if !nested && numeric_index_property(source, field.token) {
            let position = tuple_index_position(source, field.token);
            if position < 0 || index != fields.start || field.end != fields.end { return false; }
            tuple_context = position == 0;
            var item = value.left;
            var slot = 0;
            while item >= 0 && slot < position { item = checker.expressions[item].right; slot += 1; }
            if item >= 0 {
                if tuple_context || checker.expressions[item].left < 0 { return false; }
                let expected = assignment_field(checker, source, record, index);
                let actual = literal_assignment_field(checker, source, checker.expressions[item].left);
                if expected.types == TYPE_UNKNOWN || actual.types == TYPE_UNKNOWN || actual.array || expected.array ||
                   !assignable(actual.types, expected.types, checker.strict_null_checks) { return false; }
            }
        }
        if name == "length" && field.end == index + 2 { length_type = index + 1; }
        if object_prototype_property(name) || contains_sorted_name(ARRAY_MEMBERS, name) { shared = true; }
        else if !field.optional {
            if required < missing.len { missing[required] = Span { start: field.token.start, end: field.token.end }; }
            required += 1;
        }
        index = field.end;
    }
    if required == 0 && shared && length_type < 0 { return false; }
    var given = Diagnostics {};
    var target = Diagnostics {};
    if !append_nested_array(checker, source, value.left, tuple_context, given, widened) { return false; }
    if missing_index && nodes[record.site].kind == TypeSyntaxKind.Object {
        if !append_index_target(checker, source, nodes[fields.start], TYPE_STRING, target) { return false; }
    } else if !append_assignment_record(checker, source, record, target) { return false; }
    if missing_index {
        report_assignment_difference(checker, source, path, offset, given.text, target.text, argument);
        checker.diagnostics.text.append("  Index signature for type 'string' is missing in type '");
        checker.diagnostics.text.append(given.text);
        checker.diagnostics.text.append("'.\n");
        return true;
    }
    if required == 0 && length_type >= 0 {
        let token = nodes[length_type].token;
        let kind = primitive_type(source, token);
        let literal = (tuple || !nested) && token.kind == TokenKind.Number && plain_discriminant_literal(source, token);
        if !literal && (kind == TYPE_UNKNOWN || kind == TYPE_NUMBER) { return false; }
        var count = 0;
        var item = value.left;
        while item >= 0 { count += 1; item = checker.expressions[item].right; }
        if literal && tuple && tuple_index_position(source, token) == count { return false; }
        report_assignment_difference(checker, source, path, offset, given.text, target.text, argument);
        let message .= checker.diagnostics;
        message.text.append("  Types of property 'length' are incompatible.\n    Type '");
        if literal && tuple { format(message.text, count); } else { message.text.append("number"); }
        message.text.append("' is not assignable to type '");
        append_token(source, token, message.text);
        message.text.append("'.\n");
    } else if required == 0 {
        report_no_shared_properties(checker, source, path, offset, given.text, target.text);
    } else if required == 1 || !nested {
        let shown = if required > missing.len { 4 } else { required };
        seek_diagnostic(checker, source, offset);
        report_missing_required_properties(checker.diagnostics, path, checker.position, given.text, target.text,
                                           source, missing[..shown], required - shown);
        checker.failed = true;
    } else { report_assignment_difference(checker, source, path, offset, given.text, target.text, false); }
    return true;
}

fn nested_array_target(checker: Checker&, source: const u8[:], path: const u8[:], value: const Expression&,
                       context: Span, offset: i64) -> bool {
    let nodes = checker.type_members;
    let head .= nodes[context.start];
    if head.keyof || head.intersection || head.end < context.end { return false; }
    let tuple = head.kind == TypeSyntaxKind.Tuple && head.base_end == context.end;
    if !tuple && !(head.base_end < context.end && nodes[context.end - 1].kind == TypeSyntaxKind.ArraySuffix) { return false; }
    var length_value = -1;
    var item = value.left;
    var excess = -1;
    var incompatible = false;
    while item >= 0 {
        let member .= checker.expressions[item];
        if member.alternate >= 0 || member.left < 0 || spells(source, member.token, "...") { return false; }
        let key = object_member_name(source, member.token);
        let position = tuple_index_position(source, member.token);
        let numeric = position >= 0;
        if key != "length" && !numeric {
            if object_prototype_property(key) || contains_sorted_name(ARRAY_MEMBERS, key) { return false; }
            excess = item;
            break;
        }
        let literal .= checker.expressions[ungroup(checker.expressions, member.left)];
        if literal.kind != ExpressionKind.Leaf { return false; }
        let actual = literal_type(source, literal.token);
        if actual == TYPE_UNKNOWN { return false; }
        if key == "length" { length_value = member.left; }
        let size = if tuple { fixed_tuple_length(nodes, context) } else { -1 };
        if size >= 0 && key == "length" {
            var required = 0;
            var index = context.start + 1;
            while index < context.end {
                if !nodes[index].optional { required += 1; }
                index = nodes[index].end;
            }
            let count = if actual == TYPE_NUMBER { tuple_index_position(source, literal.token) } else { -1 };
            if count < required || count > size {
                var wanted = Diagnostics {};
                for n in required..size + 1 {
                    if n > required { wanted.text.append(" | "); }
                    format(wanted.text, n);
                }
                var supplied = Diagnostics {};
                if actual == TYPE_NUMBER || actual == TYPE_BOOLEAN { append_token(source, literal.token, supplied.text); }
                else { append_type(supplied, actual); }
                report_assignment_difference(checker, source, path, member.token.start, supplied.text, wanted.text, false);
                incompatible = true;
            }
        } else {
            let target = if key == "length" { TYPE_NUMBER }
                         else if size >= 0 && position >= size { TYPE_UNDEFINED }
                         else if tuple { tuple_element_type(checker, source, checker.declarations, nodes,
                                                           context.start + 1, context.end, member.token, false) }
                         else if head.base_end + 1 == context.end && head.kind == TypeSyntaxKind.Name {
                             primitive_type(source, head.token)
                         } else { TYPE_UNKNOWN };
            if target != TYPE_UNKNOWN && !assignable(actual, target, checker.strict_null_checks) {
                seek_diagnostic(checker, source, member.token.start);
                report_type_mismatch(checker.diagnostics, path, checker.position, actual, target);
                checker.failed = true;
                incompatible = true;
            }
        }
        item = member.right;
    }
    if incompatible { return true; }
    var expected = Diagnostics {};
    if tuple {
        if !append_tuple_diagnostic(checker, source, context, expected) { return false; }
    } else if !append_jsx_prop_annotation(checker, source, checker.declarations, context, false, expected) { return false; }
    if excess >= 0 {
        let token = checker.expressions[excess].token;
        seek_diagnostic(checker, source, token.start);
        report_excess_property(checker.diagnostics, path, checker.position, source[token.start..token.end], expected.text, "");
        checker.failed = true;
        return true;
    }
    var supplied = Diagnostics {};
    let record = AssignmentRecord { literal: value.left, empty_literal: value.left < 0, contextual_literal: true };
    if tuple && length_value >= 0 && fixed_tuple_length(nodes, context) >= 0 {
        let token = checker.expressions[ungroup(checker.expressions, length_value)].token;
        if !append_assignment_record(checker, source, record, supplied, Span { start: 0, end: 0 },
                                      length_value, source[token.start..token.end]) { return false; }
    } else if !append_assignment_record(checker, source, record, supplied) { return false; }
    if tuple { report_assignment_difference(checker, source, path, offset, supplied.text, expected.text, false); }
    else {
        seek_diagnostic(checker, source, offset);
        append_diagnostic_position(checker.diagnostics, path, checker.position);
        append_missing_array_properties(checker, checker.diagnostics, supplied.text, expected.text,
                                        head.readonly_start >= 0 && head.end == context.end, false, length_value >= 0);
        checker.failed = true;
    }
    return true;
}

fn check_nested_literal_element(checker: Checker&, source: const u8[:], path: const u8[:], value: const Expression&,
                                context: Span, expected: u8, offset: i64, tuple: bool) -> bool {
    if expected == TYPE_UNKNOWN {
        if nested_record_element(checker, source, path, value, context, offset, tuple) { return true; }
        if value.kind == ExpressionKind.Array { return check_tuple_literal(checker, source, path, context, value.left, offset); }
        return nested_array_target(checker, source, path, value, context, offset);
    }
    var supplied = Diagnostics {};
    if value.kind == ExpressionKind.Object {
        let record = AssignmentRecord { literal: value.left, empty_literal: value.left < 0, contextual_literal: true };
        if !append_assignment_record(checker, source, record, supplied) { return false; }
    } else if !append_nested_array(checker, source, value.left, tuple, supplied) { return false; }
    var target = Diagnostics {};
    append_type(target, expected);
    report_assignment_difference(checker, source, path, offset, supplied.text, target.text, false);
    return true;
}

// Even if the literal has the requested number of elements, a mutable
// array widens its length to number. The enclosing assignment then fails.
fn check_widened_array_length(checker: Checker&, source: const u8[:], path: const u8[:], context: Span,
                               first: i64, offset: i64, argument: bool) -> bool {
    if first < 0 { return false; }
    let nodes = checker.type_members;
    let shape = inference_projection(checker, source, nodes, context.start, context.end);
    if shape.kind != InferenceShapeKind.Array || shape.start + 3 != shape.end { return false; }
    let head .= nodes[shape.start];
    let field .= nodes[shape.start + 1];
    let length = nodes[shape.start + 2].token;
    if head.kind != TypeSyntaxKind.Object || head.base_end != shape.end || field.kind != TypeSyntaxKind.ObjectProperty ||
       field.optional || field.end != shape.end || !spells(source, field.token, "length") ||
       length.kind != TokenKind.Number || !plain_discriminant_literal(source, length) { return false; }
    let size = tuple_index_position(source, length);
    var item = first;
    var distinct = 0;
    var record = false;
    var seen: bool[256] = default<bool[256]>();
    while item >= 0 {
        let entry .= checker.expressions[item];
        if entry.left < 0 || spells(source, entry.token, "...") { return false; }
        let array .= checker.expressions[ungroup(checker.expressions, entry.left)];
        if array.kind == ExpressionKind.Object && array.left >= 0 {
            let property .= checker.expressions[array.left];
            if property.right >= 0 || property.left < 0 || property.alternate >= 0 ||
               object_member_name(source, property.token) != "length" { return false; }
            let actual .= checker.expressions[ungroup(checker.expressions, property.left)];
            if actual.kind != ExpressionKind.Leaf || !discriminant_literal_equal(source, actual.token, length) { return false; }
            record = true;
            item = entry.right;
            continue;
        }
        if array.kind != ExpressionKind.Array { return false; }
        var part = array.left;
        var count = 0;
        var types = TYPE_UNKNOWN;
        while part >= 0 {
            let element .= checker.expressions[part];
            if element.left < 0 || spells(source, element.token, "...") { return false; }
            let child .= checker.expressions[ungroup(checker.expressions, element.left)];
            let kind = literal_type(source, child.token);
            if child.kind != ExpressionKind.Leaf || kind == TYPE_UNKNOWN { return false; }
            types |= kind;
            count += 1;
            part = element.right;
        }
        if count != size { return false; }
        if !seen[types] { seen[types] = true; distinct += 1; }
        item = entry.right;
    }
    if distinct == 0 { return false; }
    var wanted = Diagnostics {};
    let fields = Span { start: shape.start + 1, end: shape.end };
    if !append_jsx_object_annotation(checker, source, checker.declarations, fields, wanted, 8) { return false; }
    var supplied = Diagnostics {};
    let union = distinct > 1 || record;
    if union { supplied.text.push('('); }
    var end = 0;
    for present, i in seen {
        if !present { continue; }
        let kind = i as u8;
        if end > 0 { supplied.text.append(" | "); }
        if kind == TYPE_UNKNOWN { supplied.text.append(if checker.strict_null_checks { "never[]" } else { "any[]" }); }
        else { append_assignment_array(checker, source, supplied, AssignmentArray { array: true, types: kind }); }
        if end == 0 { end = supplied.text.len; }
    }
    if record { supplied.text.append(" | "); supplied.text.append(wanted.text); }
    let last = supplied.text.len;
    if union { supplied.text.push(')'); }
    supplied.text.append("[]");
    wanted.text.append("[]");
    report_assignment_difference(checker, source, path, offset, supplied.text, wanted.text, argument);
    let message .= checker.diagnostics;
    for i in (if union { 2 } else { 1 }) {
        message.text.append(if i == 0 { "  Type '" } else { "    Type '" });
        message.text.append(supplied.text[(if union { 1 } else { 0 })..(if i == 0 { last } else { end })]);
        message.text.append("' is not assignable to type '");
        message.text.append(wanted.text[..wanted.text.len - 2]);
        message.text.append("'.\n");
    }
    if union { message.text.append("  "); }
    message.text.append("    Types of property 'length' are incompatible.\n");
    if union { message.text.append("  "); }
    message.text.append("      Type 'number' is not assignable to type '");
    append_token(source, length, message.text);
    message.text.append("'.\n");
    return true;
}

fn only_iterator_spreads(checker: Checker&, source: const u8[:], first: i64) -> bool {
    var next = first;
    while next >= 0 {
        let part .= checker.expressions[next];
        if !spells(source, part.token, "...") || part.left < 0 { return false; }
        let value .= checker.expressions[ungroup(checker.expressions, part.left)];
        if value.kind != ExpressionKind.Call || !value.construct { return false; }
        next = part.right;
    }
    return first >= 0;
}

fn spread_type_mismatch(checker: Checker&, item: SpreadElement, target: SpreadElement) -> bool {
    if target.types == TYPE_UNKNOWN && !target.symbol { return false; }
    if item.symbol && !target.symbol { return true; }
    return item.types != TYPE_UNKNOWN && !assignable(item.types, target.types, checker.strict_null_checks);
}

// After an unbounded spread, indexing the inferred array yields a union
// of the remaining element types, including the spread itself.
fn iterator_array_tail(checker: Checker&, source: const u8[:], owner: i64, first: i64) -> SpreadElement {
    var next = first;
    var actual = SpreadElement {};
    while next >= 0 {
        let part .= checker.expressions[next];
        if part.left < 0 { return SpreadElement {}; }
        let item = spread_argument_element(checker, source, owner, ungroup(checker.expressions, part.left),
                                           spells(source, part.token, "..."));
        if !item.symbol && item.types == TYPE_UNKNOWN { return SpreadElement {}; }
        actual.symbol = actual.symbol || item.symbol;
        actual.types |= item.types;
        next = part.right;
    }
    return actual;
}

fn append_spread_union_mismatch(checker: Checker&, actual: SpreadElement, target: SpreadElement,
                                wanted: const u8[:], indent: const u8[:]) {
    let message = checker.diagnostics;
    append_union_mismatch(message, actual.types, target.types, true, wanted, indent);
    if actual.symbol && !target.symbol && assignable(actual.types, target.types, checker.strict_null_checks) {
        message.text.append(indent);
        message.text.append("  Type 'symbol' is not assignable to type '");
        message.text.append(wanted);
        message.text.append("'.\n");
    }
}

// A literal consisting entirely of unbounded spreads is checked as an
// inferred array at the assignment. Mixed literals get element diagnostics.
fn check_iterator_array(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                        context: Span, first: i64, offset: i64, argument: bool) -> bool {
    let element = array_element_annotation(checker, source, context.start, context.end);
    let target = spread_element_annotation(checker, source, element);
    let actual = iterator_array_tail(checker, source, owner, first);
    if !spread_type_mismatch(checker, actual, target) { return false; }
    var left = Diagnostics {};
    var right = Diagnostics {};
    append_spread_type(left, actual.types, actual.symbol);
    append_spread_type(right, target.types, target.symbol);
    var supplied = Diagnostics {};
    var wanted = Diagnostics {};
    let union_left = (actual.symbol && actual.types != TYPE_UNKNOWN) || (actual.types & (actual.types - 1)) != 0;
    let union_right = (target.symbol && target.types != TYPE_UNKNOWN) || (target.types & (target.types - 1)) != 0;
    if union_left { supplied.text.push('('); }
    supplied.text.append(left.text);
    supplied.text.append(if union_left { ")[]" } else { "[]" });
    if union_right { wanted.text.push('('); }
    wanted.text.append(right.text);
    wanted.text.append(if union_right { ")[]" } else { "[]" });
    report_assignment_difference(checker, source, path, offset, supplied.text, wanted.text, argument);
    let message = checker.diagnostics;
    message.text.append("  Type '");
    message.text.append(left.text);
    message.text.append("' is not assignable to type '");
    message.text.append(right.text);
    message.text.append("'.\n");
    if union_left { append_spread_union_mismatch(checker, actual, target, right.text, "  "); }
    return true;
}

struct AssignmentTuple {
    syntax: Span = Span { start: 0, end: 0 },
    alias: i64 = -1,
    literal: i64 = -1,
    required: i64 = 0,
    fixed: i64 = 0,
    rest: u8 = TYPE_UNKNOWN,
    unbounded: bool = false,
    frozen: bool = false,
}

fn assignment_tuple(checker: Checker&, source: const u8[:], annotation: Span, array: AssignmentArray) -> AssignmentTuple {
    let outer = contextual_type_span(checker, source, annotation.start, annotation.end);
    let span = readonly_operand_span(checker, source, outer);
    if span.start >= span.end { return AssignmentTuple {}; }
    let members = checker.type_members;
    let alias = if annotation.start + 1 == annotation.end && annotation.start != span.start { annotation.start } else { -1 };
    if array.array {
        return AssignmentTuple { syntax: span, alias: alias, unbounded: true, rest: array.types, frozen: array.frozen };
    }
    let node .= members[span.start];
    if node.end == span.end && node.base_end + 1 == span.end && !node.keyof &&
       members[node.base_end].kind == TypeSyntaxKind.ArraySuffix {
        return AssignmentTuple { syntax: span, alias: alias, unbounded: true, frozen: node.readonly_start >= 0 };
    }
    if node.kind != TypeSyntaxKind.Tuple || node.base_end != span.end || node.end != span.end || node.keyof {
        return AssignmentTuple {};
    }
    return tuple_shape(checker, source, span, alias, span.start != outer.start || spells(source, node.token, "readonly"));
}

fn tuple_shape(checker: Checker&, source: const u8[:], span: Span, alias: i64, frozen: bool) -> AssignmentTuple {
    let members = checker.type_members;
    var shape = AssignmentTuple { syntax: span, alias: alias, frozen: frozen };
    var at = span.start + 1;
    while at < span.end {
        let part .= members[at];
        if part.rest {
            let field = assignment_field_type(checker, source, Span { start: at + 1, end: part.end });
            if part.end != span.end || !field.array { return AssignmentTuple {}; }
            shape.unbounded = true;
            shape.rest = field.types;
        } else {
            if !part.optional { shape.required += 1; }
            shape.fixed += 1;
        }
        at = part.end;
    }
    return shape;
}

fn append_assignment_tuple(checker: Checker&, source: const u8[:], shape: AssignmentTuple, display: Diagnostics&) -> bool {
    if shape.literal >= 0 {
        return append_frozen_tuple(source, checker.expressions, checker.expressions[shape.literal], display);
    }
    if shape.alias >= 0 {
        append_token(source, checker.type_members[shape.alias].token, display.text);
        return true;
    }
    if shape.fixed == 0 && shape.unbounded {
        if shape.rest == TYPE_UNKNOWN {
            if shape.syntax.start == shape.syntax.end { display.text.append("any[]"); return true; }
            return append_jsx_prop_annotation(checker, source, checker.declarations, shape.syntax, false, display);
        }
        append_assignment_array(checker, source, display, AssignmentArray { types: shape.rest, array: true, frozen: shape.frozen });
        return true;
    }
    if shape.frozen && !spells(source, checker.type_members[shape.syntax.start].token, "readonly") { display.text.append("readonly "); }
    return append_tuple_diagnostic(checker, source, shape.syntax, display);
}

fn tuple_assignment_difference(checker: Checker&, source: const u8[:], from: AssignmentTuple, to: AssignmentTuple,
                               detail: Diagnostics&, inferred: const u8[:] = "") -> bool {
    let bounded = !to.unbounded;
    if !from.unbounded && from.fixed < to.required {
        append_tuple_length_difference(detail, from.fixed, to.required, to.fixed);
        return true;
    }
    if bounded && from.required > to.fixed {
        append_tuple_length_difference(detail, from.required, to.required, to.fixed);
        return true;
    }
    if bounded && (from.unbounded || from.fixed > to.fixed) {
        if from.required < to.required {
            detail.text.append("  Target requires ");
            format(detail.text, to.required);
            detail.text.append(" element(s) but source may have fewer.\n");
        } else {
            detail.text.append("  Target allows only ");
            format(detail.text, to.fixed);
            detail.text.append(" element(s) but source may have more.\n");
        }
        return true;
    }
    var left = if from.literal >= 0 { checker.expressions[from.literal].left } else { from.syntax.start + 1 };
    var right = to.syntax.start + 1;
    let members = checker.type_members;
    let count = if bounded { to.fixed } else { to.fixed + 1 };
    for pos in count {
        if pos >= from.required && pos < to.required {
            detail.text.append("  Source provides no match for required element at position ");
            format(detail.text, pos);
            detail.text.append(" in target.\n");
            return true;
        }
        let tail = pos == to.fixed;
        var target = to.rest;
        if !tail {
            if !primitive_constraint(source, members, right + 1, members[right].end) { return false; }
            target = ambient_primitive_type(source, members, right + 1, members[right].end);
            right = members[right].end;
        }
        var supplied = TYPE_NEVER;
        var distinct = false;
        var first_literal = -1;
        var end = pos;
        while end < from.fixed {
            if inferred.len > 0 {
                if inferred[end] == TYPE_UNKNOWN { return false; }
                supplied = union_types(supplied, inferred[end]);
            } else if from.literal >= 0 {
                let token = const_tuple_literal(source, checker.expressions, left);
                supplied = union_types(supplied, literal_type(source, token));
                if first_literal < 0 { first_literal = left; }
                else if !discriminant_literal_equal(source, token, const_tuple_literal(source, checker.expressions, first_literal)) { distinct = true; }
                left = checker.expressions[left].right;
            } else {
                let part .= members[left];
                let types = ambient_primitive_type(source, members, left + 1, part.end);
                if types == TYPE_UNKNOWN { return false; }
                supplied = union_types(supplied, types);
                if part.end == left + 2 && literal_type(source, members[left + 1].token) != TYPE_UNKNOWN {
                    if first_literal < 0 { first_literal = left + 1; }
                    else if !discriminant_literal_equal(source, members[left + 1].token, members[first_literal].token) { distinct = true; }
                }
                if tail && part.optional && checker.strict_null_checks { supplied = union_types(supplied, TYPE_UNDEFINED); }
                left = part.end;
            }
            end += 1;
            if !tail { break; }
        }
        if (tail || pos >= from.fixed) && from.unbounded {
            supplied = union_types(supplied, from.rest);
            end += 1;
        }
        if supplied == TYPE_UNKNOWN || target == TYPE_UNKNOWN { return false; }
        if supplied == TYPE_NEVER || assignable(supplied, target, checker.strict_null_checks) { continue; }
        if count > 1 && end > pos + 1 {
            detail.text.append("  Type at positions ");
            format(detail.text, pos);
            detail.text.append(" through ");
            format(detail.text, end - 1);
            detail.text.append(" in source is not compatible with type at position ");
            format(detail.text, pos);
            detail.text.append(" in target.\n  ");
        } else { append_tuple_assertion_position(detail, count, pos); }
        detail.text.append("  Type '");
        append_type(detail, supplied);
        detail.text.append("' is not assignable to type '");
        append_type(detail, target);
        detail.text.append("'.\n");
        append_union_mismatch(detail, supplied, target, distinct && supplied != TYPE_BOOLEAN, "", if count > 1 { "    " } else { "  " });
        return true;
    }
    return false;
}

// A variable initialized by an array has no fixed length, even when the
// initializer is empty. Evolving arrays use the writes visible at this read.
fn inferred_tuple_source(checker: Checker&, source: const u8[:], owner: i64, input: i64) -> AssignmentTuple {
    let elements = if input < checker.saved_facts.len { checker.saved_facts[input].fact.evolving_elements } else { TYPE_UNKNOWN };
    if elements != TYPE_UNKNOWN {
        let types = elements & TYPE_ALL;
        if types == TYPE_ALL { return AssignmentTuple {}; }
        return AssignmentTuple { unbounded: true, rest: types };
    }
    let inferred = primitive_array_input(checker, source, owner, input);
    if !inferred.array { return AssignmentTuple {}; }
    if inferred.types == TYPE_UNKNOWN {
        let initial = prior_variable_initializer(checker, source, checker.expressions, owner,
                                                 input, checker.expressions[input].token.start, false);
        if checker.no_implicit_any || !empty_array_initializer(checker.expressions, initial) { return AssignmentTuple {}; }
    }
    return AssignmentTuple { unbounded: true, rest: inferred.types };
}

// Unlike a trailing array rest, each variadic parameter contributes one
// position to the target's minimum length. A single spread simplifies to T.
fn variadic_tuple_target(checker: Checker&, source: const u8[:], context: Span) -> AssignmentTuple {
    let nodes = checker.type_members;
    let start = context.start;
    let head .= nodes[start];
    if start + 5 > context.end || head.kind != TypeSyntaxKind.Tuple || head.keyof ||
       head.base_end != context.end || head.end != context.end { return AssignmentTuple {}; }
    var at = start + 1;
    var count = 0;
    while at < context.end {
        let item .= nodes[at];
        if !item.rest || item.end != at + 2 || item.end > context.end ||
           assignment_type_parameter(checker, source, at + 1, item.end) < 0 ||
           tuple_spread(checker, source, at + 1, item.end) != TupleSpread.Variadic { return AssignmentTuple {}; }
        count += 1;
        at = item.end;
    }
    return AssignmentTuple { syntax: context, required: count, fixed: count, unbounded: true,
                             frozen: spells(source, head.token, "readonly") };
}

fn generic_tuple_shape(checker: Checker&, source: const u8[:], owner: i64, span: Span) -> AssignmentTuple, i64 {
    let nodes = checker.type_members;
    if span.start < 0 || span.start + 2 != span.end { return AssignmentTuple {}, -1; }
    let head .= nodes[span.start];
    if head.kind != TypeSyntaxKind.Generic || head.arguments != 1 || head.base_end != span.end ||
       head.end != span.end || head.keyof || head.intersection || nodes[span.start+1].kind != TypeSyntaxKind.Name ||
       nodes[span.start+1].token.kind != TokenKind.Identifier { return AssignmentTuple {}, -1; }
    let site = type_view_declaration(checker, source, TypeView { syntax: span, owner: owner });
    if site < 0 { return AssignmentTuple {}, -1; }
    let alias .= checker.declarations[site];
    if !alias.alias || alias.generic_count != 1 || alias.type_start >= alias.type_end { return AssignmentTuple {}, -1; }
    let tuple .= nodes[alias.type_start];
    if tuple.kind != TypeSyntaxKind.Tuple || tuple.base_end != alias.type_end || tuple.keyof { return AssignmentTuple {}, -1; }
    let body = Span { start: alias.type_start, end: alias.type_end };
    return tuple_shape(checker, source, body, span.start, spells(source, tuple.token, "readonly")), alias.generic_start;
}

// Compare the prefix before following any recursive tail. A primitive
// mismatch here is conclusive even when the tail grows on each expansion.
fn generic_tuple_difference(checker: Checker&, source: const u8[:], from: AssignmentTuple, to: AssignmentTuple,
                            left_parameter: i64, right_parameter: i64, detail: Diagnostics&) -> bool {
    let nodes = checker.type_members;
    var left = from.syntax.start + 1;
    var right = to.syntax.start + 1;
    for pos in to.fixed {
        let a .= nodes[left];
        let b .= nodes[right];
        if a.optional != b.optional || a.end != left + 2 || b.end != right + 2 ||
           nodes[left+1].kind != TypeSyntaxKind.Name || nodes[right+1].kind != TypeSyntaxKind.Name ||
           nodes[left+1].keyof || nodes[right+1].keyof { return false; }
        let x = if spells(source, nodes[left+1].token, object_member_name(source, nodes[left_parameter].token)) {
            from.alias + 1
        } else { left + 1 };
        let y = if spells(source, nodes[right+1].token, object_member_name(source, nodes[right_parameter].token)) {
            to.alias + 1
        } else { right + 1 };
        let l = nodes[x].token;
        let r = nodes[y].token;
        left = a.end;
        right = b.end;
        if discriminant_literal_equal(source, l, r) || spells(source, l, "any") || spells(source, r, "any") { continue; }
        let actual = annotation_member_type(source, l);
        let expected = annotation_member_type(source, r);
        let supported = TYPE_NUMBER | TYPE_STRING | TYPE_BOOLEAN;
        if (actual & supported) == 0 || (expected & supported) == 0 { return false; }
        let input = Span { start: x, end: x + 1 };
        let target = Span { start: y, end: y + 1 };
        if actual == expected && (primitive_type(source, r) != TYPE_UNKNOWN ||
           literal_target_accepts(checker, source, target, l)) { continue; }
        let optional = a.optional && checker.strict_null_checks && !checker.exact_optional_property_types;
        append_tuple_assertion_position(detail, to.fixed, pos);
        detail.text.append("  ");
        append_signature_mismatch(checker, source, input, target, optional, optional, detail, false);
        if optional {
            detail.text.append(if to.fixed > 1 { "      " } else { "    " });
            // Explain the failing constituent against the optional target.
            append_signature_mismatch(checker, source, input, target, false, true, detail, true);
        }
        return true;
    }
    return false;
}

fn check_generic_tuple_assignment(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                                  context: Span, input: i64, offset: i64, argument: bool) -> bool {
    let to, target = generic_tuple_shape(checker, source, owner, context);
    if target < 0 || to.unbounded || to.fixed == 0 { return false; }
    let first, last, _ = expression_annotation(checker, source, checker.declarations, checker.expressions, owner, input);
    let from, supplied = generic_tuple_shape(checker, source, owner, Span { start: first, end: last });
    if supplied < 0 || supplied == target || from.unbounded || from.fixed != to.fixed ||
       from.required != to.required { return false; }
    let immutable = from.frozen && !to.frozen;
    var detail = Diagnostics {};
    if !immutable && !generic_tuple_difference(checker, source, from, to, supplied, target, detail) { return false; }
    var a = Diagnostics {};
    var b = Diagnostics {};
    append_tuple_projection(source, checker.type_members, first, a);
    append_tuple_projection(source, checker.type_members, context.start, b);
    return report_tuple_difference(checker, source, path, offset, a, b, detail, immutable, argument);
}

fn check_tuple_assignment(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64, context: Span,
                          array: AssignmentArray, input: i64, offset: i64, argument: bool) -> bool {
    var to = assignment_tuple(checker, source, context, array);
    let variadic = to.syntax.start >= to.syntax.end;
    if variadic {
        to = variadic_tuple_target(checker, source, context);
        if to.syntax.start >= to.syntax.end {
            return check_generic_tuple_assignment(checker, source, path, owner, context, input, offset, argument);
        }
    }
    let first, last, _ = expression_annotation(checker, source, checker.declarations, checker.expressions, owner, input);
    var from = AssignmentTuple {};
    let tuple_target = checker.type_members[to.syntax.start].kind == TypeSyntaxKind.Tuple;
    if first >= last {
        if !tuple_target { return false; }
        let _, frozen = asserted_tuple(checker, source, owner, input);
        if frozen < 0 {
            if to.unbounded { return false; }
            from = inferred_tuple_source(checker, source, owner, input);
            if !from.unbounded { return false; }
        } else {
            from.literal = frozen;
            from.frozen = true;
            var item = checker.expressions[frozen].left;
            while item >= 0 {
                if const_tuple_literal(source, checker.expressions, item).kind == TokenKind.End { return false; }
                from.fixed += 1;
                item = checker.expressions[item].right;
            }
            from.required = from.fixed;
        }
    } else {
        from = assignment_tuple(checker, source, Span { start: first, end: last }, assignment_array_type(checker, source, first, last));
        if from.syntax.start >= from.syntax.end ||
           (!tuple_target && checker.type_members[from.syntax.start].kind != TypeSyntaxKind.Tuple) { return false; }
    }
    let immutable = from.frozen && !to.frozen;
    var detail = Diagnostics {};
    if !immutable {
        if variadic && (from.unbounded || from.fixed >= to.required) {
            detail.text.append("  Source provides no match for variadic element at position 0 in target.\n");
        } else if !tuple_assignment_difference(checker, source, from, to, detail) { return false; }
    }
    var supplied = Diagnostics {};
    var target = Diagnostics {};
    if !append_assignment_tuple(checker, source, from, supplied) || !append_assignment_tuple(checker, source, to, target) { return false; }
    return report_tuple_difference(checker, source, path, offset, supplied, target, detail, immutable, argument);
}

fn report_tuple_difference(checker: Checker&, source: const u8[:], path: const u8[:], offset: i64,
                           supplied: Diagnostics&, target: Diagnostics&, detail: Diagnostics&, immutable: bool, argument: bool) -> bool {
    seek_diagnostic(checker, source, offset);
    let message = checker.diagnostics;
    append_diagnostic_position(message, path, checker.position);
    message.text.append(if immutable { "TS4104: The type '" }
                        else if argument { "TS2345: Argument of type '" } else { "TS2322: Type '" });
    message.text.append(supplied.text);
    message.text.append(if immutable { "' is 'readonly' and cannot be assigned to the mutable type '" }
                        else if argument { "' is not assignable to parameter of type '" } else { "' is not assignable to type '" });
    message.text.append(target.text);
    message.text.append("'.\n");
    message.text.append(detail.text);
    checker.failed = true;
    return true;
}

fn template_array_type(checker: Checker&, source: const u8[:], head: TypeSyntax) -> bool {
    let name = "TemplateStringsArray";
    if head.kind != TypeSyntaxKind.Name || head.keyof || !spells(source, head.token, name) ||
       !standard_type(checker.libraries, name) || contains(checker.imports, name) ||
       declared_type_parameter(checker, source, name) || local_class_type_scope(checker, name, head.token.start) >= 0 {
        return false;
    }
    // An empty global class merges with the library interface. A module's
    // declaration instead introduces a separate type.
    let binding = get(checker.aliases, name);
    if binding != null {
        let local .= checker.declarations[binding];
        if checker.is_module || !local.class_declaration || local.class_member_count > 0 ||
           local.initializer >= 0 || local.namespace_owner >= 0 { return false; }
    } else if global_binding(checker, name).has_type { return false; }
    return true;
}

fn string_array_elements(expressions: const Expression[:], first: i64) -> bool {
    var next = first;
    while next >= 0 {
        let member .= expressions[next];
        if member.left < 0 { return false; }
        let item .= expressions[ungroup(expressions, member.left)];
        if item.kind != ExpressionKind.Leaf || item.token.kind != TokenKind.String { return false; }
        next = member.right;
    }
    return true;
}

fn report_missing_template_raw(checker: Checker&, source: const u8[:], path: const u8[:],
                               value: const Expression&, offset: i64, overload: bool) -> bool {
    var supplied = Diagnostics {};
    if !append_nested_array(checker, source, value.left, false, supplied) { return false; }
    let missing: Span[1] = [Span { start: 0, end: 3 }];
    if overload { begin_last_overload_error(checker, source, path, offset); }
    else { seek_diagnostic(checker, source, offset); }
    report_missing_required_properties(checker.diagnostics, path, checker.position, supplied.text,
                                       "TemplateStringsArray", "raw", missing, 0, false, overload);
    checker.failed = true;
    return true;
}

fn check_template_array_literal(checker: Checker&, source: const u8[:], path: const u8[:], head: TypeSyntax,
                                value: const Expression&, offset: i64) -> bool {
    if !template_array_type(checker, source, head) { return false; }
    let name = "TemplateStringsArray";
    var supplied = Diagnostics {};
    let expressions = checker.expressions;
    if value.kind == ExpressionKind.Array {
        return string_array_elements(expressions, value.left) &&
               report_missing_template_raw(checker, source, path, value, offset, false);
    } else {
        var length = false;
        var raw = false;
        var item = value.left;
        supplied.text.push('{');
        while item >= 0 {
            let member .= expressions[item];
            if member.alternate >= 0 || member.left < 0 { return false; }
            let key = object_member_name(source, member.token);
            let child .= expressions[ungroup(expressions, member.left)];
            if key == "length" && !length && child.kind == ExpressionKind.Leaf && child.token.kind == TokenKind.Number {
                length = true;
                supplied.text.append(" length: number;");
            } else if key == "raw" && !raw && child.kind == ExpressionKind.Array {
                raw = true;
                supplied.text.append(" raw: ");
                if !string_array_elements(expressions, child.left) ||
                   !append_nested_array(checker, source, child.left, false, supplied) { return false; }
                supplied.text.push(';');
            } else { return false; }
            item = member.right;
        }
        if value.left >= 0 { supplied.text.push(' '); }
        supplied.text.push('}');
        seek_diagnostic(checker, source, offset);
        append_diagnostic_position(checker.diagnostics, path, checker.position);
        append_missing_array_properties(checker, checker.diagnostics, supplied.text, name, true, false, length, false, !raw);
    }
    checker.failed = true;
    return true;
}

fn report_scalar_union_source(checker: Checker&, source: const u8[:], path: const u8[:], offset: i64,
                              scalar: u8, other: const u8[:], argument: bool, signature: bool = false) {
    let expected = primitive_name(scalar);
    var display = Diagnostics {};
    display.text.append(expected);
    display.text.append(if signature { " | (" } else { " | " });
    display.text.append(other);
    if signature { display.text.push(')'); }
    report_assignment_difference(checker, source, path, offset, display.text, expected, argument);
    checker.diagnostics.text.append("  Type '");
    checker.diagnostics.text.append(other);
    checker.diagnostics.text.append("' is not assignable to type '");
    checker.diagnostics.text.append(expected);
    checker.diagnostics.text.append("'.\n");
}

// An erroneous read before definite assignment retains its declared type.
// So does a tracked ambient union when a comparison, such as typeof x ===
// ("object" as string), supplies no narrowing information.
fn check_module_union_source(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                             target: Span, index: i64, offset: i64, argument: bool) -> bool {
    let nodes = checker.type_members;
    if owner < 0 || !checker.strict_null_checks || target.start + 1 != target.end ||
       nodes[target.start].kind != TypeSyntaxKind.Name || nodes[target.start].keyof { return false; }
    let start, end, _ = expression_annotation(checker, source, checker.declarations, checker.expressions, owner, index);
    if start < 0 || start >= end || checker.declarations[owner].function_declaration ||
       checker.arrow_scopes.len > 0 || !runs_in_current_flow(checker, -1) { return false; }
    let split = nodes[start].end;
    if split <= start || split >= end || nodes[split].end != end || nodes[split].intersection { return false; }
    let input = checker.expressions[index].token;
    let binding = flow_value_binding(checker, source, checker.declarations[owner], source[input.start..input.end]);
    if binding < 0 || checker.declarations[binding].type_start != start { return false; }
    if checker.declarations[binding].ambient {
        if start + 2 != end || !checker.values[binding].tracked_union || checker.declarations[binding].initializer >= 0 ||
           index >= checker.saved_facts.len || checker.saved_facts[index].slot < 0 ||
           !unrefined_object_receiver(checker, source, checker.declarations, checker.expressions, owner, index) { return false; }
        let member, scalar = class_primitive_pair(checker, source, Span { start: start, end: end });
        if member < 0 { return false; }
        if scalar == primitive_type(source, nodes[target.start].token) {
            let instance = object_member_name(source, nodes[member].token);
            report_scalar_union_source(checker, source, path, offset, scalar, instance, argument);
            return true;
        }
    } else if !unassigned_module_read(checker, source, owner, binding, index, binding >= owner, false, false) { return false; }
    else {
        let scalar = primitive_type(source, nodes[target.start].token);
        if scalar == TYPE_STRING || scalar == TYPE_NUMBER || scalar == TYPE_BOOLEAN || scalar == TYPE_BIGINT {
            let first = primitive_type(source, nodes[start].token) == scalar;
            let primitive = if first { start } else { split };
            if nodes[primitive].kind != TypeSyntaxKind.Name || nodes[primitive].keyof ||
               nodes[primitive].end != primitive + 1 || primitive_type(source, nodes[primitive].token) != scalar { return false; }
            var at = if first { split } else { start };
            let limit = nodes[at].end;
            if nodes[at].keyof || nodes[at].base_end != limit { return false; }
            if nodes[at].kind == TypeSyntaxKind.Name && spells(source, nodes[at].token, "Function") &&
               unshadowed_standard_type(checker, source, nodes[at].token) {
                report_scalar_union_source(checker, source, path, offset, scalar, "Function", argument);
                return true;
            }
            // A type literal containing only a call signature prints as an arrow.
            if nodes[at].kind == TypeSyntaxKind.Group || nodes[at].kind == TypeSyntaxKind.Object { at += 1; }
            if at >= limit || nodes[at].kind != TypeSyntaxKind.Function || nodes[at].end != limit ||
               nodes[at].base_end != limit || spells(source, nodes[at].token, "new") { return false; }
            var display = Diagnostics {};
            if !append_jsx_prop_annotation(checker, source, checker.declarations, Span { start: at, end: limit },
                                           false, display) { return false; }
            report_scalar_union_source(checker, source, path, offset, scalar, display.text, argument, true);
            return true;
        }
    }
    if start + 2 != end { return false; }
    for at in start..end {
        let part .= nodes[at];
        if part.kind != TypeSyntaxKind.Name || part.intersection || part.keyof || part.end != at + 1 { return false; }
    }
    let token = nodes[target.start].token;
    let name = source[token.start..token.end];
    let other = if spells(source, nodes[start].token, name) { start + 1 }
                else if spells(source, nodes[start + 1].token, name) { start } else { return false; };
    let primitive = primitive_type(source, nodes[other].token);
    if primitive != TYPE_STRING && primitive != TYPE_NUMBER && primitive != TYPE_BOOLEAN && primitive != TYPE_BIGINT {
        return false;
    }
    let first, last = object_member_span(checker, source, checker.declarations, target.start, target.end);
    var weak = false;
    if first < last {
        let rejected, no_common_key = incompatible_primitive_fields(checker, source, Span { start: first, end: last }, primitive);
        if rejected == TYPE_UNKNOWN { return false; }
        weak = no_common_key;
    } else if !primitive_missing_class_field(checker, source, target, primitive) { return false; }
    var actual = Diagnostics {};
    append_type(actual, primitive);
    actual.text.append(" | ");
    actual.text.append(name);
    report_assignment_difference(checker, source, path, offset, actual.text, name, argument);
    checker.diagnostics.text.append("  Type '");
    // A weak target reports the first failing literal without widening it.
    if weak && primitive == TYPE_BOOLEAN { checker.diagnostics.text.append("false"); }
    else { append_type(checker.diagnostics, primitive); }
    checker.diagnostics.text.append(if weak { "' has no properties in common with type '" }
                                    else { "' is not assignable to type '" });
    checker.diagnostics.text.append(name);
    checker.diagnostics.text.append("'.\n");
    return true;
}

fn simple_interface_record(checker: Checker&, source: const u8[:], owner: i64, span: Span) -> AssignmentRecord {
    if span.start + 1 != span.end { return AssignmentRecord {}; }
    let node .= checker.type_members[span.start];
    if node.kind != TypeSyntaxKind.Name || node.keyof || node.base_end != span.end { return AssignmentRecord {}; }
    let name = source[node.token.start..node.token.end];
    if declared_type_parameter(checker, source, name) || local_type_alias(checker, name, node.token.start) >= 0 {
        return AssignmentRecord {};
    }
    let index = local_record_declaration(checker, source, span, owner);
    if index < 0 { return AssignmentRecord {}; }
    let shape .= checker.declarations[index];
    if !shape.interface_type || shape.generic_count != 0 { return AssignmentRecord {}; }
    return AssignmentRecord { fields: Span { start: shape.type_start, end: shape.type_end },
                              site: span.start, interface_index: index };
}

// Compare the members introduced below a common base. Redeclarations can
// change optionality or narrow a field and need a full inherited shape.
fn independent_interface_fields(checker: Checker&, source: const u8[:], fields: Span, base: Span) -> bool {
    var at = fields.start;
    while at < fields.end {
        let field .= checker.type_members[at];
        if field.kind != TypeSyntaxKind.ObjectProperty || field.end <= at { return false; }
        let key = object_member_name(source, field.token);
        let start, _ = own_property_annotation(checker, source, key, base.start, base.end);
        if start > 0 { return false; }
        at = field.end;
    }
    return true;
}

// Two parameters of the same generic class can contribute different
// candidates for T. A shared base or an unused parameter need not conflict.
fn check_common_class_argument(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                               generic: Span, first: Span, second: Span, left: i64, right: i64, offset: i64) -> bool {
    let nodes = checker.type_members;
    if first.start + 2 != first.end || second.start + 2 != second.end ||
       nodes[first.start].kind != TypeSyntaxKind.Generic || nodes[second.start].kind != TypeSyntaxKind.Generic { return false; }
    let wrapper, a = class_annotation_origin(checker, source, first.start, first.end);
    let other, b = class_annotation_origin(checker, source, second.start, second.end);
    let start = checker.declaration_base;
    let end = start + checker.declarations.len;
    if wrapper < start || wrapper >= end || wrapper != other ||
       type_parameter_index(source, nodes, generic, a) != 0 || type_parameter_index(source, nodes, generic, b) != 0 { return false; }
    let class .= checker.all_declarations[wrapper];
    if !class.class_declaration || class.generic_count != 1 || class.initializer >= 0 ||
       !instance_exposes_parameter(checker, source, wrapper - start) { return false; }
    let expressions = checker.expressions;
    var annotation = Span { start: 0, end: 0 };
    let lhs, wanted = class_instance_origin(checker, source, expressions, owner, ungroup(expressions, left), annotation);
    let rhs, supplied = class_instance_origin(checker, source, expressions, owner, ungroup(expressions, right), annotation);
    if lhs != wrapper || rhs != wrapper || wanted.start + 1 != wanted.end || supplied.start + 1 != supplied.end { return false; }
    let target, array, _ = assignment_class(checker, source, wanted);
    let actual, many, _ = assignment_class(checker, source, supplied);
    if target < start || actual < start || array || many || actual == target { return false; }
    // Either candidate can be the common supertype. When neither works,
    // inference keeps the first and diagnoses the second argument.
    let reverse = compare_class_fields(checker, source, target, actual);
    if reverse.count == 0 && reverse.restriction.supplied < 0 && reverse.incompatible < 0 { return false; }
    let comparison = compare_class_fields(checker, source, actual, target);
    if comparison.count == 0 && comparison.restriction.supplied < 0 && comparison.incompatible < 0 { return false; }
    var from = Diagnostics {};
    var to = Diagnostics {};
    if !assignment_class_label(checker, source, wrapper, supplied, from) ||
       !assignment_class_label(checker, source, wrapper, wanted, to) { return false; }
    report_assignment_difference(checker, source, path, offset, from.text, to.text, true);
    append_class_field_difference(checker, source, path, comparison, actual, target, true);
    return true;
}

// For two candidates of T the constraint is not a third candidate. If
// neither interface covers the other, inference keeps the first argument.
fn check_common_interface_argument(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                                   bound: Span, first: i64, second: i64, offset: i64) -> bool {
    let expressions = checker.expressions;
    let left = ungroup(expressions, first);
    let right = ungroup(expressions, second);
    if expressions[left].kind != ExpressionKind.Leaf || expressions[right].kind != ExpressionKind.Leaf ||
       expressions[left].token.kind != TokenKind.Identifier || expressions[right].token.kind != TokenKind.Identifier ||
       !unrefined_object_receiver(checker, source, checker.declarations, expressions, owner, left) ||
       !unrefined_object_receiver(checker, source, checker.declarations, expressions, owner, right) { return false; }
    // At module scope an 'in' guard can add a Record intersection even
    // when the receiver has no local flow slot.
    if checker.module_property_guard_count > 0 {
        let lhs = module_value_reference(checker, source, expressions, owner, left);
        let rhs = module_value_reference(checker, source, expressions, owner, right);
        for entry in checker.module_property_guards[..checker.module_property_guard_count] {
            if entry.symbol == lhs || entry.symbol == rhs { return false; }
        }
    }
    return common_interface_conflict(checker, source, path, owner, bound,
        literal_reference_annotation(checker, source, owner, left),
        literal_reference_annotation(checker, source, owner, right), offset);
}

fn common_interface_conflict(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                             bound: Span, first: Span, second: Span, offset: i64, detail: Diagnostics? = null) -> bool {
    var wanted = simple_interface_record(checker, source, owner, first);
    let supplied = simple_interface_record(checker, source, owner, second);
    if wanted.interface_index < 0 || supplied.interface_index < 0 || wanted.interface_index == supplied.interface_index ||
       wanted.fields.start >= wanted.fields.end || supplied.fields.start >= supplied.fields.end { return false; }
    let parent = wanted.fields.start;
    let base = simple_interface_record(checker, source, wanted.interface_index, Span { start: parent, end: parent + 1 });
    if base.interface_index < 0 || merged_assignment_record(checker, source, base) ||
       merged_assignment_record(checker, source, wanted) || merged_assignment_record(checker, source, supplied) { return false; }
    if bound.start < bound.end && (!signature_atom(checker, bound) ||
       (!spells(source, checker.type_members[bound.start].token, "object") &&
        local_record_declaration(checker, source, bound, owner) != base.interface_index)) { return false; }
    let own = interface_assignment_fields(checker, source, base, supplied);
    if own.fields.start == supplied.fields.start { return false; }
    wanted.fields.start += 1;
    let empty = Span { start: 0, end: 0 };
    if !independent_interface_fields(checker, source, base.fields, empty) ||
       !independent_interface_fields(checker, source, wanted.fields, base.fields) ||
       !independent_interface_fields(checker, source, own.fields, base.fields) ||
       !check_missing_record_fields(checker, source, path, wanted, own, offset, empty, true, false, false) {
        return false;
    }
    return check_missing_record_fields(checker, source, path, own, wanted, offset, empty, true, false, true,
                                       false, RecordContainer {}, -1, detail);
}

// Without a mapper Array.from preserves the input element type. Keep its
// annotation so a missing property can be reported below the array mismatch.
fn check_array_from_records(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                           context: Span, call: const Expression&, offset: i64, argument: bool) -> bool {
    if call.construct || call.optional || call.spread_arguments || call.type_arguments != 0 ||
       call.alternate != 1 || (checker.libraries & LIB_ITERABLE) == 0 { return false; }
    let expressions = checker.expressions;
    let callee .= expressions[ungroup(expressions, call.left)];
    if callee.kind != ExpressionKind.Property || callee.optional || !spells(source, callee.token, "from") ||
       !standard_static_receiver(checker, source, checker.declarations, expressions, owner, callee.left, "Array") { return false; }
    let target = inference_projection(checker, source, checker.type_members, context.start, context.end);
    if target.kind != InferenceShapeKind.Array && target.kind != InferenceShapeKind.ReadonlyArray { return false; }
    let wanted = simple_interface_record(checker, source, owner, Span { start: target.start, end: target.end });
    if wanted.site < 0 { return false; }
    let input = ungroup(expressions, expressions[call.right].left);
    let value .= expressions[input];
    var element = Span { start: 0, end: 0 };
    if value.kind == ExpressionKind.Call && !value.construct && !value.optional &&
       value.alternate == 0 && value.type_arguments == 0 {
        let method .= expressions[ungroup(expressions, value.left)];
        if method.kind == ExpressionKind.Property && !method.optional && spells(source, method.token, "values") {
            element = array_callback_element_annotation(checker, source, checker.declarations, expressions, owner, method.left);
        }
    }
    if element.start == element.end {
        let annotation = iteration_source_annotation(checker, source, checker.declarations, expressions, owner, input);
        if annotation.start < annotation.end {
            let head .= checker.type_members[annotation.start];
            if head.kind == TypeSyntaxKind.Generic && head.arguments == 1 && !head.keyof &&
               head.base_end == annotation.end && spells(source, head.token, "ArrayLike") &&
               unshadowed_standard_type(checker, source, head.token) {
                element = Span { start: annotation.start + 1, end: annotation.end };
            } else {
                let iterated, _ = iterated_element_annotation(checker, source, checker.declarations, annotation, false);
                element = iterated;
            }
        }
    }
    if element.start == element.end {
        let collection = collection_iteration(checker, source, checker.declarations, expressions, owner, input);
        if collection.second.start < collection.second.end { return false; }
        element = collection.first;
    }
    let given = simple_interface_record(checker, source, owner, element);
    if given.site < 0 || given.interface_index == wanted.interface_index { return false; }
    return check_missing_record_fields(checker, source, path, given, wanted, offset,
                                       Span { start: 0, end: 0 }, argument, false, true, false,
                                       RecordContainer { array: target.kind });
}

fn namespace_parameter_class(checker: Checker&, source: const u8[:], signature: i64, context: Span) -> i64 {
    if signature < 0 || signature >= checker.declarations.len || checker.declarations[signature].namespace_owner < 0 {
        return -1;
    }
    let kind = checker.type_members[context.start].kind;
    if kind != TypeSyntaxKind.Name && kind != TypeSyntaxKind.Qualified { return -1; }
    // Resolve the parameter in its declaring namespace, then the argument at the call site.
    let previous = checker.type_owner;
    checker.type_owner = signature;
    let required, _ = class_annotation_origin(checker, source, context.start, context.end);
    checker.type_owner = previous;
    let index = required - checker.declaration_base;
    if index < 0 || index >= checker.declarations.len { return -1; }
    let item .= checker.declarations[index];
    if item.namespace_owner < 0 || !item.class_declaration || item.generic_count > 0 { return -1; }
    return required;
}

// Remapping keyof E[] through Exclude preserves the numeric index and the
// projected element types, but can remove required members of the array.
fn check_array_exclusions(checker: Checker&, source: const u8[:], path: const u8[:], input: Span,
                          element: Token, wanted: Diagnostics&, offset: i64) -> bool {
    let nodes = checker.type_members;
    let at = input.start;
    let libs = checker.libraries;
    if at < 0 || at + 12 > input.end || nodes[at].kind != TypeSyntaxKind.Mapped ||
       nodes[at].base_end != input.end || nodes[at].end != input.end || nodes[at].keyof ||
       nodes[at+1].kind != TypeSyntaxKind.MappedKey || nodes[at+1].optional ||
       nodes[at+2].kind != TypeSyntaxKind.Name || !nodes[at+2].keyof || nodes[at+2].end != at + 4 ||
       nodes[at+3].kind != TypeSyntaxKind.ArraySuffix || (libs & LIB_ES2015) != LIB_ES2015 ||
       contains(checker.aliases, "Exclude") || contains(checker.imports, "Exclude") ||
       global_binding(checker, "Exclude").has_type { return false; }
    let filter .= nodes[at+4];
    let body = filter.end;
    let parameter = object_member_name(source, nodes[at+1].token);
    let primitive = object_member_name(source, element);
    if filter.kind != TypeSyntaxKind.Generic || !spells(source, filter.token, "Exclude") || filter.arguments != 2 ||
       filter.keyof || filter.base_end != body || body < at + 7 || body + 5 != input.end ||
       nodes[at+5].kind != TypeSyntaxKind.Name || nodes[at+5].keyof || !spells(source, nodes[at+5].token, parameter) ||
       !spells(source, nodes[at+2].token, primitive) || nodes[body].kind != TypeSyntaxKind.Group ||
       nodes[body].base_end != body + 3 || nodes[body].end != input.end ||
       nodes[body+1].kind != TypeSyntaxKind.Name || !spells(source, nodes[body+1].token, primitive) ||
       nodes[body+2].kind != TypeSyntaxKind.ArraySuffix || nodes[body+3].kind != TypeSyntaxKind.IndexSuffix ||
       nodes[body+4].kind != TypeSyntaxKind.Name || !spells(source, nodes[body+4].token, parameter) { return false; }
    for i in at + 6..body {
        let part .= nodes[i];
        if part.kind != TypeSyntaxKind.Name || part.token.kind != TokenKind.String || part.intersection ||
           part.keyof || part.end != i + 1 || object_prototype_property(object_member_name(source, part.token)) { return false; }
    }
    // Missing properties and the tail of a truncated display both follow
    // library declaration order, independent of the order of the excluded keys.
    var missing: Span[5] = default<Span[5]>();
    var count = 0;
    var length = true;
    var last = Diagnostics {};
    for name in ["length", "pop", "push", "concat", "join", "reverse", "shift", "slice", "sort", "splice",
                 "unshift", "indexOf", "lastIndexOf", "every", "some", "forEach", "map", "filter", "reduce",
                 "reduceRight", "find", "findIndex", "fill", "copyWithin", "entries", "keys", "values",
                 "readonly [Symbol.unscopables]", "includes", "flatMap", "flat", "at", "findLast", "findLastIndex",
                 "toReversed", "toSorted", "toSpliced", "with"] {
        let library, _ = array_member_library(name);
        if library != 0 && (libs & library) == 0 { continue; }
        var excluded = false;
        if contains_sorted_name(ARRAY_MEMBERS, name) {
            for i in at + 6..body {
                let token = nodes[i].token;
                if object_member_name(source, token) != name { continue; }
                if count == missing.len { return false; }
                missing[count] = Span { start: token.start + 1, end: token.end - 1 };
                count += 1;
                excluded = true;
                if name == "length" { length = false; }
                break;
            }
        }
        if !excluded {
            last.text.resize(0);
            last.text.append(name);
        }
    }
    if count == 0 { return false; }
    var display = Diagnostics {};
    display.text.append("{ [x: number]: ");
    display.text.append(primitive);
    if length { display.text.append("; length: number"); }
    display.text.append("; toString: () => string; toLocaleString: { (): string; (locales: string | string[], options?: ");
    if checker.strict_null_checks { display.text.push('('); }
    display.text.append("NumberFormatOptions & DateTimeFormatOptions");
    if checker.strict_null_checks { display.text.append(") | undefined"); }
    display.text.append("): string; }; ... ");
    // The Object methods are already omitted by array_member_count.
    format(display.text, array_member_count(libs, false) - count - (if length { 2 } else { 1 }));
    display.text.append(" more ...; ");
    display.text.append(last.text);
    display.text.append(": ...; }");
    seek_diagnostic(checker, source, offset);
    report_missing_required_properties(checker.diagnostics, path, checker.position, display.text, wanted.text, source, missing[..count]);
    checker.failed = true;
    return true;
}

fn check_named_array_source(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                            context: Span, value: i64, offset: i64) -> bool {
    let nodes = checker.type_members;
    let array = inference_projection(checker, source, nodes, context.start, context.end);
    let frozen = array.kind == InferenceShapeKind.ReadonlyArray;
    if (!frozen && array.kind != InferenceShapeKind.Array) || array.start + 1 != array.end ||
       nodes[array.start].kind != TypeSyntaxKind.Name || nodes[array.start].keyof || augmented_array(checker) { return false; }
    let element = nodes[array.start].token;
    if primitive_type(source, element) == TYPE_UNKNOWN && !spells(source, element, "any") &&
       !spells(source, element, "unknown") { return false; }
    var annotation = Span { start: 0, end: 0 };
    let instance, _ = class_instance_origin(checker, source, checker.expressions, owner, value, annotation, false, true);
    var wanted = Diagnostics {};
    if frozen { wanted.text.append("readonly "); }
    append_token(source, element, wanted.text);
    wanted.text.append("[]");
    if !frozen && check_array_exclusions(checker, source, path, annotation, element, wanted, offset) { return true; }
    // A variable initialized from an object no longer undergoes the
    // excess-property check that applies to a fresh literal.
    if instance < 0 && annotation.start == annotation.end && checker.expressions[value].kind == ExpressionKind.Leaf {
        let init = prior_variable_initializer(checker, source, checker.expressions, owner, value,
            checker.expressions[value].token.start, true, false, false, true);
        if init < 0 || checker.expressions[init].kind != ExpressionKind.Object { return false; }
        var display = Diagnostics {};
        if !append_closed_index_object(checker, source, checker.expressions, init, false, display, 8) { return false; }
        var member = checker.expressions[init].left;
        var sized = false;
        while member >= 0 {
            let field .= checker.expressions[member];
            let key = object_member_name(source, field.token);
            if key == "length" { sized = true; }
            else if contains_sorted_name(ARRAY_MEMBERS, key) { return false; }
            member = field.right;
        }
        seek_diagnostic(checker, source, offset);
        append_diagnostic_position(checker.diagnostics, path, checker.position);
        append_missing_array_properties(checker, checker.diagnostics, display.text, wanted.text, frozen, false, sized);
        checker.failed = true;
        return true;
    }
    let local = instance - checker.declaration_base;
    if local < 0 || local >= checker.declarations.len { return false; }
    let declaration .= checker.declarations[local];
    if declaration.generic_count > 0 || declaration.anonymous { return false; }
    var length = false;
    var iterable = false;
    if declaration.class_declaration {
        if declaration.initializer >= 0 && direct_class_base(checker, instance, false) < 0 { return false; }
        let known, sized = instance_array_members(checker, source, instance);
        if !known { return false; }
        length = sized;
        iterable = class_own_iterator(checker, source, local, false) >= 0;
    } else {
        if !declaration.interface_type || !signature_atom(checker, annotation) ||
           interface_heritage_end(nodes, declaration.type_start, declaration.type_end) != declaration.type_start ||
           contains(checker.augmentation_heads, checker.declaration_base + local) { return false; }
        let fields = declaration_type_shape(nodes, declaration);
        var index = fields.start;
        while index < fields.end {
            let field .= nodes[index];
            if field.kind != TypeSyntaxKind.ObjectProperty { return false; }
            let key = object_member_name(source, field.token);
            if key == "length" { length = true; }
            else if contains_sorted_name(ARRAY_MEMBERS, key) { return false; }
            index = field.end;
        }
    }
    let base = instance_comparison_origin(checker, instance);
    if base != instance {
        report_assignment_difference(checker, source, path, offset, object_member_name(source, declaration.name), wanted.text, false);
    } else {
        seek_diagnostic(checker, source, offset);
        append_diagnostic_position(checker.diagnostics, path, checker.position);
    }
    let name = checker.all_declarations[base].name;
    append_missing_array_properties(checker, checker.diagnostics, source[name.start..name.end], wanted.text, frozen, base != instance, length, iterable);
    checker.failed = true;
    return true;
}

// A literal in a (keyof T)[] initializer is checked against the keys
// guaranteed by T's constraint, even though its widened type is string.
fn check_keyof_array(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                     context: Span, first: i64) -> bool {
    if owner < 0 || first < 0 { return false; }
    let declaration .= checker.declarations[owner];
    if declaration.generic_count == 0 { return false; }
    let nodes = checker.type_members;
    let array = inference_projection(checker, source, nodes, context.start, context.end);
    if array.kind != InferenceShapeKind.Array && array.kind != InferenceShapeKind.ReadonlyArray { return false; }
    var at = array.start;
    while at < array.end && nodes[at].kind == TypeSyntaxKind.Group && nodes[at].base_end == array.end { at += 1; }
    if at + 1 != array.end || nodes[at].kind != TypeSyntaxKind.Name || !nodes[at].keyof { return false; }
    let name = object_member_name(source, nodes[at].token);
    let parameter = find_type_parameter(nodes, source, name, declaration.generic_start, declaration.generic_end);
    if parameter < 0 { return false; }
    let bound = parameter_constraint(checker, parameter);
    let start, end = object_member_span(checker, source, checker.declarations, bound.start, bound.end);
    if start >= end { return false; }
    var keys: Token[>..<] = [];
    var field = start;
    while field < end {
        let member .= nodes[field];
        if member.kind != TypeSyntaxKind.ObjectProperty || member.token.kind != TokenKind.Identifier ||
           member.end <= field || member.end > end { return false; }
        keys.push(member.token);
        field = member.end;
    }
    var allowed = Diagnostics {};
    if !append_sorted_string_literals(source, keys, allowed) { return false; }
    var wanted = Diagnostics {};
    wanted.text.append("keyof ");
    wanted.text.append(name);
    var reported = false;
    var item = first;
    while item >= 0 {
        let entry .= checker.expressions[item];
        item = entry.right;
        if entry.left < 0 || spells(source, entry.token, "...") { continue; }
        let literal .= checker.expressions[ungroup(checker.expressions, entry.left)];
        if literal.kind != ExpressionKind.Leaf { continue; }
        let token = literal.token;
        let types = literal_type(source, token);
        var actual = Diagnostics {};
        if types == TYPE_STRING {
            if !append_jsx_string_literal(source, token, actual) { continue; }
            let key = object_member_name(source, token);
            var found = false;
            for candidate in keys {
                if spells(source, candidate, key) { found = true; break; }
            }
            if found { continue; }
        } else if types == TYPE_NUMBER { actual.text.append("number"); }
        else if types == TYPE_BOOLEAN { append_token(source, token, actual.text); }
        else { continue; }
        report_assignment_difference(checker, source, path, token.start, primitive_name(types), wanted.text, false);
        checker.diagnostics.text.append("  Type '");
        checker.diagnostics.text.append(actual.text);
        checker.diagnostics.text.append("' is not assignable to type '");
        checker.diagnostics.text.append(allowed.text);
        checker.diagnostics.text.append("'.\n");
        reported = true;
    }
    return reported;
}

fn predicate_base(checker: Checker&, source: const u8[:], origin: i64) -> i64 {
    if origin < checker.declaration_base || origin >= checker.declaration_base + checker.declarations.len { return -1; }
    let declaration .= checker.all_declarations[origin];
    if declaration.class_declaration { return direct_class_base(checker, origin, false); }
    if !declaration.interface_type { return -1; }
    let fields = declaration_type_shape(checker.type_members, declaration);
    if interface_heritage_end(checker.type_members, fields.start, fields.end) != fields.start + 1 { return -1; }
    let parent, _ = class_annotation_origin(checker, source, fields.start, fields.start + 1);
    return parent;
}

// Require a distinguishing instance property on each side. In particular
// an empty interface accepts false, and structurally identical alternatives
// can both survive a successful predicate.
fn distinct_predicate_field(checker: Checker&, source: const u8[:], origin: i64, other: i64) -> bool {
    let declaration .= checker.all_declarations[origin];
    let name = object_member_name(source, checker.all_declarations[other].name);
    if declaration.class_declaration {
        for &member in checker.all_declarations[origin + 1..origin + 1 + declaration.class_member_count] {
            if member.static_member || member.static_block || member.function_declaration ||
               member.computed_key >= 0 || member.name.kind != TokenKind.Identifier ||
               scan_spells(source, member.name.end, "?") { continue; }
            let key = object_member_name(source, member.name);
            if !object_prototype_property(key) && !type_has_instance_member(checker, source, name, key) { return true; }
        }
    } else if declaration.interface_type {
        let fields = declaration_type_shape(checker.type_members, declaration);
        var index = fields.start;
        while index < fields.end {
            let field .= checker.type_members[index];
            if field.end <= index { return false; }
            index = field.end;
            if field.kind != TypeSyntaxKind.ObjectProperty || field.optional || field.token.kind != TokenKind.Identifier { continue; }
            let key = object_member_name(source, field.token);
            if !object_prototype_property(key) && !type_has_instance_member(checker, source, name, key) { return true; }
        }
    }
    return false;
}

// For a callable interface the prototype determines the instance type.
// The call signature can be inherited and its return type can be unrelated.
fn guard_instance_origin(checker: Checker&, source: const u8[:], owner: i64, right: i64) -> i64 {
    let symbol = module_value_reference(checker, source, checker.expressions, owner, right);
    if symbol < 0 { return -1; }
    let declaration .= checker.declarations[symbol];
    if declaration.class_declaration { return checker.declaration_base + symbol; }
    if declaration.initializer >= 0 || declaration.function_declaration ||
       declaration.type_start + 1 != declaration.type_end { return -1; }
    let origin, _ = class_annotation_origin(checker, source, declaration.type_start, declaration.type_end);
    let limit = checker.declaration_base + checker.declarations.len;
    var current = origin;
    var prototype = -1;
    var callable = false;
    for _ in 24 {
        if current < checker.declaration_base || current >= limit { break; }
        let parent .= checker.all_declarations[current];
        if !parent.interface_type || parent.generic_count != 0 { break; }
        let nodes = checker.type_members;
        let fields = declaration_type_shape(nodes, parent);
        if prototype < 0 {
            let start, end = own_property_annotation(checker, source, "prototype", fields.start, fields.end);
            if start < end {
                if start + 1 != end || nodes[start - 1].optional { return -1; }
                let target, _ = class_annotation_origin(checker, source, start, end);
                if target < checker.declaration_base || target >= limit { return -1; }
                prototype = target;
            }
        }
        var index = interface_heritage_end(nodes, fields.start, fields.end);
        while index < fields.end {
            if nodes[index].kind == TypeSyntaxKind.Function { callable = true; break; }
            if nodes[index].end <= index { return -1; }
            index = nodes[index].end;
        }
        if callable && prototype >= 0 { return prototype; }
        current = predicate_base(checker, source, current);
    }
    return -1;
}

// For isA(v) && v, the false arm is a value, not just a control-flow
// edge. A surviving derived member retains its more specific name.
fn check_guard_and_result(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                          context: Span, value: const Expression&, offset: i64) -> bool {
    if owner < 0 || !spells(source, value.token, "&&") { return false; }
    let expressions = checker.expressions;
    let call .= expressions[ungroup(expressions, value.left)];
    var asserted = -1;
    var operand = call.left;
    if call.kind == ExpressionKind.Binary && spells(source, call.token, "instanceof") {
        asserted = guard_instance_origin(checker, source, owner, call.right);
    } else {
        if call.kind != ExpressionKind.Call || call.construct || call.optional || call.spread_arguments ||
           call.type_arguments != 0 || call.alternate != 1 { return false; }
        let callee = result_function_target(checker, source, expressions, owner, call.left);
        if callee < 0 || checker.values[callee].first_overload >= 0 || checker.declarations[callee].generic_count != 0 { return false; }
        let predicate = get(checker.published_predicates, checker.declaration_base + callee);
        if predicate == null || predicate.assertion || predicate.parameter != 0 { return false; }
        asserted = if predicate.interface_origin >= 0 { predicate.interface_origin as i64 } else { predicate.class_origin as i64 };
        operand = expressions[call.right].left;
    }
    let limit = checker.declaration_base + checker.declarations.len;
    if asserted < checker.declaration_base || asserted >= limit || checker.all_declarations[asserted].generic_count != 0 { return false; }
    let right = ungroup(expressions, value.right);
    let result .= expressions[right];
    let property = result.kind == ExpressionKind.Property;
    let root = if property { result.left } else { right };
    let subject = module_value_reference(checker, source, expressions, owner, root);
    if subject < 0 || subject != module_value_reference(checker, source, expressions, owner, operand) {
        return false;
    }
    let variable .= checker.declarations[subject];
    let first = variable.type_start;
    if variable.initializer >= 0 || first + 2 != variable.type_end || subject >= owner ||
       checker.declarations[owner].function_declaration || checker.arrow_scopes.len > 0 { return false; }
    // A previous write may have narrowed v to a different intersection.
    for &prior in checker.declarations[subject + 1..owner] {
        if !prior.executable_statement { continue; }
        if prior.body < 0 { return false; }
        let statement .= checker.statements[prior.body];
        if statement.kind != StatementKind.Assignment || statement.child < 0 { return false; }
        let written .= expressions[ungroup(expressions, statement.child)];
        if written.kind != ExpressionKind.Leaf ||
           spells(source, written.token, object_member_name(source, variable.name)) { return false; }
    }
    let nodes = checker.type_members;
    var narrowed = -1;
    var a = -1;
    var b = -1;
    for at in first..variable.type_end {
        let origin, _ = class_annotation_origin(checker, source, at, at + 1);
        if origin < checker.declaration_base || origin >= limit || checker.all_declarations[origin].generic_count != 0 ||
           (!checker.all_declarations[origin].interface_type && !checker.all_declarations[origin].class_declaration) { return false; }
        if at == first { a = origin; } else { b = origin; }
        var arm = -1;
        if origin == asserted || predicate_base(checker, source, origin) == asserted { arm = origin; }
        else if predicate_base(checker, source, asserted) == origin { arm = asserted; }
        if arm >= 0 {
            if narrowed >= 0 { return false; }
            narrowed = arm;
        }
    }
    if narrowed < 0 || a == b || !distinct_predicate_field(checker, source, a, b) ||
       !distinct_predicate_field(checker, source, b, a) { return false; }
    var actual = Diagnostics {};
    var expected = Diagnostics {};
    if property {
        if result.optional || !signature_atom(checker, context) { return false; }
        let wanted = primitive_type(source, nodes[context.start].token);
        if wanted != TYPE_NUMBER && wanted != TYPE_STRING { return false; }
        let name = object_member_name(source, result.token);
        var current = narrowed;
        var types = TYPE_UNKNOWN;
        for _ in 24 {
            if current < checker.declaration_base || current >= limit { break; }
            let declaration .= checker.all_declarations[current];
            if declaration.class_declaration {
                collect_class_members(checker, current);
                for &key in checker.class_members[checker.class_members_range.start..checker.class_members_range.end] {
                    if !key.static_member && key.name == name {
                        if key.declaration < 0 || scan_spells(source, checker.all_declarations[key.declaration].name.end, "?") {
                            return false;
                        }
                        types = class_field_primitive(checker, source, key.declaration);
                        break;
                    }
                }
                break;
            }
            let fields = declaration_type_shape(nodes, declaration);
            let start, end = own_property_annotation(checker, source, name, fields.start, fields.end);
            if start < end {
                if nodes[start - 1].optional || !signature_atom(checker, Span { start: start, end: end }) { return false; }
                types = primitive_type(source, nodes[start].token);
                break;
            }
            current = predicate_base(checker, source, current);
        }
        if types != wanted { return false; }
        append_type(actual, types);
        actual.text.append(" | false");
        append_type(expected, wanted);
    } else {
        if context.start + 2 != context.end { return false; }
        let left, _ = class_annotation_origin(checker, source, context.start, context.start + 1);
        let right_arm, _ = class_annotation_origin(checker, source, context.start + 1, context.end);
        if !((left == a && right_arm == b) || (left == b && right_arm == a)) { return false; }
        actual.text.append("false | ");
        append_token(source, checker.all_declarations[narrowed].name, actual.text);
        append_token(source, checker.all_declarations[if a < b { a } else { b }].name, expected.text);
        expected.text.append(" | ");
        append_token(source, checker.all_declarations[if a < b { b } else { a }].name, expected.text);
    }
    report_assignment_difference(checker, source, path, offset, actual.text, expected.text, false);
    checker.diagnostics.text.append("  Type 'boolean' is not assignable to type '");
    checker.diagnostics.text.append(expected.text);
    checker.diagnostics.text.append("'.\n");
    return true;
}

// A homomorphic map preserves the mutability of each tuple in a union
// unless the mapped declaration explicitly adds or removes readonly.
// An identity map also retains the element types for assertion overlap.
fn mapped_tuple_flags(checker: Checker&, source: const u8[:], owner: i64, input: Span) -> bool, bool {
    let nodes = checker.type_members;
    let start = input.start;
    if start < 0 || start + 2 != input.end || nodes[start].kind != TypeSyntaxKind.Generic ||
       nodes[start].arguments != 1 || nodes[start].keyof || nodes[start].base_end != input.end { return false, false; }
    let param = assignment_type_parameter(checker, source, start + 1, input.end);
    if param < 0 { return false, false; }
    let bound = parameter_constraint(checker, param);
    if bound.start >= bound.end { return false, false; }
    var frozen = false;
    var nonempty = false;
    var at = bound.start;
    while at < bound.end {
        let tuple .= nodes[at];
        if tuple.kind != TypeSyntaxKind.Tuple || tuple.keyof || tuple.intersection || tuple.end != tuple.base_end ||
           tuple.end <= at || tuple.end > bound.end { return false, false; }
        frozen = frozen || tuple.readonly_start >= 0 || spells(source, tuple.token, "readonly");
        nonempty = nonempty || tuple.end > at + 1;
        at = tuple.end;
    }
    let site = type_view_declaration(checker, source, TypeView { syntax: input, owner: owner });
    if site < 0 { return false, false; }
    let alias .= checker.declarations[site];
    let first = alias.type_start;
    if !alias.alias || alias.generic_count != 1 || first + 3 >= alias.type_end ||
       nodes[first].kind != TypeSyntaxKind.Mapped || nodes[first].keyof || nodes[first].end != alias.type_end ||
       nodes[first+1].kind != TypeSyntaxKind.MappedKey || nodes[first+1].optional ||
       nodes[first+2].kind != TypeSyntaxKind.Name || !nodes[first+2].keyof || nodes[first+2].end != first + 3 ||
       !scan_spells(source, nodes[first+2].token.end, "]") { return false, false; }
    let name = object_member_name(source, nodes[alias.generic_start].token);
    if !spells(source, nodes[first+2].token, name) { return false, false; }
    let modifier = scan(source, nodes[first].token.end);
    if spells(source, modifier, "-") { frozen = false; }
    else if spells(source, modifier, "+") || spells(source, modifier, "readonly") { frozen = true; }
    let value = TypeView { syntax: Span { start: first + 3, end: alias.type_end }, owner: site };
    let identity = mapped_source_property(checker, source, value, name, object_member_name(source, nodes[first+1].token));
    return frozen, identity && (nonempty || frozen);
}

fn append_tuple_projection(source: const u8[:], nodes: const TypeSyntax[:], first: i64, display: Diagnostics&) {
    append_token(source, nodes[first].token, display.text);
    display.text.push('<');
    append_token(source, nodes[first+1].token, display.text);
    display.text.push('>');
}

fn check_array_assignment(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                          context: Span, value: i64, actual: u8, offset: i64, argument: bool = false,
                          inferred_element: Span = Span { start: 0, end: 0 }, signature: i64 = -1) -> bool {
    if value < 0 || actual == TYPE_NEVER || context.start >= context.end { return false; }
    let index = ungroup(checker.expressions, value);
    let array .= checker.expressions[index];
    if !argument && array.kind == ExpressionKind.TypeAssertion && context.start + 2 == context.end {
        let nodes = checker.type_members;
        let target .= nodes[context.start];
        let element .= nodes[context.start+1];
        if target.readonly_start < 0 && !target.keyof && target.end == context.end &&
           ((spells(source, target.token, "any") && element.kind == TypeSyntaxKind.ArraySuffix) ||
            (target.kind == TypeSyntaxKind.Generic && spells(source, target.token, "Array") &&
             spells(source, element.token, "any") && !global_binding(checker, "Array").has_type)) {
            let frozen, _ = mapped_tuple_flags(checker, source, owner, Span { start: array.type_start, end: array.type_end });
            if frozen {
                var display = Diagnostics {};
                append_tuple_projection(source, nodes, array.type_start, display);
                report_assignment_difference(checker, source, path, offset, display.text, "any[]", false);
                return true;
            }
        }
    }
    if !argument && actual == TYPE_UNKNOWN && array.kind == ExpressionKind.Binary &&
       check_guard_and_result(checker, source, path, owner, context, array, offset) { return true; }
    if !argument && array.kind == ExpressionKind.Array && inferred_element.start == inferred_element.end &&
       check_keyof_array(checker, source, path, owner, context, array.left) { return true; }
    if array.kind == ExpressionKind.Leaf && inferred_element.start == inferred_element.end &&
       check_module_union_source(checker, source, path, owner, context, index, offset, argument) { return true; }
    if !argument && actual == TYPE_UNKNOWN && inferred_element.start == inferred_element.end &&
       (array.kind == ExpressionKind.Leaf || (array.kind == ExpressionKind.Call && array.construct)) &&
       check_named_array_source(checker, source, path, owner, context, index, offset) { return true; }
    if context.start + 1 == context.end && inferred_element.start == inferred_element.end &&
       (array.kind == ExpressionKind.Object || array.kind == ExpressionKind.Array) &&
       check_template_array_literal(checker, source, path, checker.type_members[context.start], array, offset) { return true; }
    if array.kind == ExpressionKind.Array && only_iterator_spreads(checker, source, array.left) &&
       check_iterator_array(checker, source, path, owner, context, array.left, offset, argument) { return true; }
    if actual == TYPE_UNKNOWN && checker.type_members[context.start].kind == TypeSyntaxKind.Generic &&
       check_collection_instance(checker, source, path, owner, context, value, offset, argument) { return true; }
    let target = if inferred_element.start < inferred_element.end {
        let expected = assignment_array_type(checker, source, inferred_element.start, inferred_element.end);
        AssignmentArray { array: true, types: if expected.array { TYPE_UNKNOWN } else { expected.types } }
    } else { assignment_array_type(checker, source, context.start, context.end) };
    if array.kind == ExpressionKind.Leaf && actual == TYPE_UNKNOWN &&
       check_tuple_assignment(checker, source, path, owner, context, target,
                              ungroup(checker.expressions, value), offset, argument) { return true; }
    if target.types == TYPE_UNKNOWN {
        if actual != TYPE_UNKNOWN {
            return check_primitive_structure(checker, source, path, owner, context, value, actual, offset, argument);
        }
        let literal .= checker.expressions[ungroup(checker.expressions, value)];
        if literal.kind == ExpressionKind.Call && inferred_element.start == inferred_element.end &&
           check_array_from_records(checker, source, path, owner, context, literal, offset, argument) { return true; }
        if literal.kind == ExpressionKind.Array &&
           check_widened_array_length(checker, source, path, context, literal.left, offset, argument) { return true; }
        if literal.kind == ExpressionKind.Array {
            let record = annotated_record(checker, source, owner, context.start, context.end);
            if record.site >= 0 && array_literal_to_record(checker, source, path, literal, record, offset, false, argument, false) {
                return true;
            }
        }
        var view = TypedArraySource {};
        if typed_array_descriptor(checker, source, context, view) {
            return check_typed_array_target(checker, source, path, owner, view, value, offset, argument);
        }
        if context.end == context.start + 1 {
            let head .= checker.type_members[context.start];
            let name = source[head.token.start..head.token.end];
            if head.kind == TypeSyntaxKind.Name && head.base_end == head.end && !head.keyof &&
               (name == "ArrayBuffer" || name == "ArrayBufferLike" || name == "SharedArrayBuffer") &&
               unshadowed_standard_type(checker, source, head.token) {
                return check_buffer_target(checker, source, path, owner, value, offset, name, argument);
            }
        }
        let scoped = namespace_parameter_class(checker, source, signature, context);
        return check_class_assignment(checker, source, path, owner, context, value, offset, argument, scoped);
    }
    var supplied = AssignmentArray { types: actual };
    var tuple = -1;
    var distinct_literals = false;
    if actual == TYPE_UNKNOWN {
        let index = ungroup(checker.expressions, value);
        let node .= checker.expressions[index];
        if target.array && check_typed_array_assignment(checker, source, path, owner, target, index, offset) { return true; }
        // Inline arrays get element checks or a single scalar-target diagnostic.
        if node.kind == ExpressionKind.Leaf || node.kind == ExpressionKind.TypeAssertion {
            let start, end, initializer = expression_annotation(checker, source, checker.declarations, checker.expressions, owner, index);
            if start < end {
                supplied = assignment_array_type(checker, source, start, end);
            } else {
                let initial = if initializer >= 0 { initializer } else {
                    prior_variable_initializer(checker, source, checker.expressions, owner, index, node.token.start, false)
                };
                if initial < 0 { return false; }
                let array, _, frozen = const_literal_source(checker, source, checker.expressions, owner, initial);
                if frozen && checker.expressions[array].kind == ExpressionKind.Array {
                    tuple = array;
                    let first = checker.expressions[tuple].left;
                    var item = first;
                    var types = TYPE_UNKNOWN;
                    while item >= 0 {
                        let token = const_tuple_literal(source, checker.expressions, item);
                        if token.kind == TokenKind.End { return false; }
                        types |= literal_type(source, token);
                        if item != first && !discriminant_literal_equal(source, token,
                            const_tuple_literal(source, checker.expressions, first)) { distinct_literals = true; }
                        item = checker.expressions[item].right;
                    }
                    supplied = AssignmentArray { types: types, array: true, frozen: true };
                } else if checker.expressions[array].kind == ExpressionKind.Call {
                    supplied = array_call_assignment(checker, source, owner, array);
                } else if checker.expressions[array].kind == ExpressionKind.Leaf &&
                          checker.expressions[array].token.kind == TokenKind.Identifier {
                    // Follow the alias back to an annotated variable or contextual parameter.
                    let first, last, _ = expression_annotation(checker, source, checker.declarations,
                                                               checker.expressions, owner, array);
                    supplied = assignment_array_type(checker, source, first, last);
                    if !supplied.array { return false; }
                } else if array != initial && checker.expressions[array].kind == ExpressionKind.Array {
                    let literal = literal_assignment_field(checker, source, array);
                    supplied = AssignmentArray { types: literal.types, array: literal.array };
                } else if initializer >= 0 {
                    let literal = literal_assignment_field(checker, source, initializer);
                    supplied = AssignmentArray { types: literal.types, array: literal.array };
                }
            }
        } else if node.kind == ExpressionKind.Call {
            supplied = array_call_assignment(checker, source, owner, index);
            if !supplied.array {
                let returned, async = inferred_literal_return(checker, source, owner, node);
                if returned < 0 { return false; }
                let result .= checker.expressions[ungroup(checker.expressions, returned)];
                let frozen = result.kind == ExpressionKind.ConstAssertion;
                let payload = if frozen { ungroup(checker.expressions, result.left) } else { ungroup(checker.expressions, returned) };
                let literal = literal_assignment_field(checker, source, payload);
                if literal.array && !async {
                    supplied = AssignmentArray { types: literal.types, array: true, frozen: frozen };
                    if frozen { tuple = payload; }
                } else {
                    return check_literal_result_assignment(checker, source, path, offset, argument, returned, async, target);
                }
            }
        }
        if !supplied.array || (supplied.types == TYPE_UNKNOWN && tuple < 0 && supplied.mapped_call < 0) { return false; }
    } else if !target.array || (!checker.strict_null_checks && (actual & TYPE_NULLISH) != 0) { return false; }
    if supplied.nested_element {
        // Array<T[]> adds a mutable outer array even when T[] is readonly.
        var element = Diagnostics {};
        append_assignment_array(checker, source, element, supplied);
        var outer = Diagnostics {};
        let group = supplied.frozen && supplied.alias < 0;
        if group { outer.text.push('('); }
        outer.text.append(element.text);
        if group { outer.text.push(')'); }
        outer.text.append("[]");
        var expected = Diagnostics {};
        append_assignment_array(checker, source, expected, target);
        report_assignment_difference(checker, source, path, offset, outer.text, expected.text, argument);
        if target.array {
            let message = checker.diagnostics;
            message.text.append("  Type '");
            message.text.append(element.text);
            message.text.append("' is not assignable to type '");
            append_type(message, target.types);
            message.text.append("'.\n");
        }
        return true;
    }
    let immutable = supplied.frozen && target.array && !target.frozen;
    if !immutable && supplied.mapped_call < 0 && supplied.array == target.array &&
       assignable(supplied.types, target.types, checker.strict_null_checks) {
        return false;
    }
    // Nested callback inference can re-enter assignment checking.
    let start = checker.mapped_display.text.len;
    if supplied.mapped_call >= 0 && !append_mapped_element(checker, source, owner, supplied.mapped_call, checker.mapped_display) {
        checker.mapped_display.text.resize(start);
        return false;
    }
    var frozen_display = Diagnostics {};
    if supplied.mapped_call >= 0 {
        frozen_display.text.append(checker.mapped_display.text[start..]);
        checker.mapped_display.text.resize(start);
    }
    if tuple >= 0 && !append_frozen_tuple(source, checker.expressions, checker.expressions[tuple], frozen_display) { return false; }
    if supplied.literal_elements >= 0 {
        distinct_literals = append_array_literals(source, checker.expressions, supplied.literal_elements, frozen_display);
    }
    seek_diagnostic(checker, source, offset);
    let message = checker.diagnostics;
    append_diagnostic_position(message, path, checker.position);
    message.text.append(if immutable { "TS4104: The type '" }
                        else if argument { "TS2345: Argument of type '" } else { "TS2322: Type '" });
    if frozen_display.text.len > 0 { message.text.append(frozen_display.text); }
    else { append_assignment_array(checker, source, message, supplied); }
    if supplied.mapped_call >= 0 { message.text.append("[]"); }
    message.text.append(if immutable { "' is 'readonly' and cannot be assigned to the mutable type '" }
                        else if argument { "' is not assignable to parameter of type '" } else { "' is not assignable to type '" });
    append_assignment_array(checker, source, message, target);
    message.text.append("'.\n");
    if !immutable && supplied.array && target.array {
        message.text.append("  Type '");
        if supplied.mapped_call >= 0 { message.text.append(frozen_display.text); }
        else { append_type(message, supplied.types); }
        message.text.append("' is not assignable to type '");
        append_type(message, target.types);
        message.text.append("'.\n");
        if (supplied.types & (supplied.types - 1)) != 0 || (distinct_literals && supplied.types != TYPE_BOOLEAN) {
            let parts: u8[7] = [TYPE_VOID, TYPE_STRING, TYPE_NUMBER, TYPE_BIGINT, TYPE_BOOLEAN, TYPE_NULL, TYPE_UNDEFINED];
            for part in parts {
                if (supplied.types & part) == 0 || assignable(part, target.types, checker.strict_null_checks) { continue; }
                message.text.append("    Type '");
                append_type(message, part);
                message.text.append("' is not assignable to type '");
                append_type(message, target.types);
                message.text.append("'.\n");
                break;
            }
        }
    }
    checker.failed = true;
    return true;
}

fn append_assignment_literal(source: const u8[:], token: Token, display: Diagnostics&) -> bool {
    if token.kind == TokenKind.String { return append_jsx_string_literal(source, token, display); }
    if token.kind != TokenKind.BigInt && !plain_discriminant_literal(source, token) { return false; }
    append_token(source, token, display.text);
    return true;
}

fn assignment_literal_text(source: const u8[:], value: Token, display: Diagnostics&) -> bool {
    if value.kind != TokenKind.Number { return append_assignment_literal(source, value, display); }
    let start = display.text.len;
    append_numeric_or_literal(source, value, false, display);
    return display.text.len > start;
}

fn literal_target_accepts(checker: Checker&, source: const u8[:], target: Span, value: Token) -> bool {
    for i in target.start..target.end {
        if discriminant_literal_equal(source, value, checker.type_members[i].token) { return true; }
        let token = checker.type_members[i].token;
        if token.kind == TokenKind.Number && value.kind == TokenKind.Number {
            var left = Diagnostics {};
            var right = Diagnostics {};
            if assignment_literal_text(source, token, left) && assignment_literal_text(source, value, right) &&
               left.text == right.text { return true; }
        }
    }
    return false;
}

// For a union source, TypeScript includes the first incompatible constituent
// as a nested diagnostic. Keep the alias for the outer message when possible.
fn incompatible_literal_source(checker: Checker&, source: const u8[:], owner: i64, input: i64,
                               actual: u8, annotation: Span, target: Span, supplied: Diagnostics&, detail: Diagnostics&) -> bool {
    if comparison_literal(checker, source, owner, input, annotation, supplied) {
        for i in target.start..target.end {
            var candidate = Diagnostics {};
            if comparison_token(source, checker.type_members[i].token, candidate) && candidate.text == supplied.text { return false; }
        }
        return true;
    }
    if supplied.text.len > 0 || annotation.start < 0 { return false; }
    let slot = saved_flow_slot(checker, source, checker.declarations[owner], checker.expressions, input);
    let fact = if slot >= 0 { flow_at(checker, slot, input) } else { FlowFact {} };
    if actual == TYPE_BOOLEAN && fact.boolean_values == BOOLEAN_BOTH {
        let initial = assigned_literal_initializer(checker, source, owner, input, slot, fact.value);
        if initial >= 0 && literal_type(source, checker.expressions[initial].token) == TYPE_BOOLEAN {
            let token = checker.expressions[initial].token;
            return !literal_target_accepts(checker, source, target, token) && append_assignment_literal(source, token, supplied);
        }
    }
    if actual == TYPE_BOOLEAN && fact.boolean_values != BOOLEAN_BOTH {
        let text = if fact.boolean_values == BOOLEAN_TRUE { "true" } else { "false" };
        if spells(source, checker.type_members[target.start].token, text) { return false; }
        supplied.text.append(text);
        return true;
    }
    let narrowed = fact.literal_start < fact.literal_end;
    if narrowed {
        return incompatible_literal_choices(checker, source, annotation, target, supplied, detail, fact, Span { start: 0, end: 0 });
    }
    if annotation.start == annotation.end {
        let token = checker.expressions[input].token;
        let name = object_member_name(source, token);
        if actual == TYPE_NUMBER && (name == "Infinity" || name == "NaN") &&
           unshadowed_standard_value(checker, source, checker.declarations[owner], checker.expressions, owner, input, name) {
            supplied.text.append("number");
            return true;
        }
        let initial = prior_variable_initializer(checker, source, checker.expressions, owner, input, token.start, false);
        if initial < 0 || checker.expressions[initial].kind != ExpressionKind.Leaf ||
           actual == TYPE_UNKNOWN || literal_type(source, checker.expressions[initial].token) != actual { return false; }
        append_type(supplied, actual);
        return true;
    }
    let span = reduce_numeric_union(checker, source, contextual_type_span(checker, source, annotation.start, annotation.end));
    if span.start >= span.end { return false; }
    if span.end == span.start + 1 {
        let node .= checker.type_members[span.start];
        if node.kind != TypeSyntaxKind.Name || node.keyof { return false; }
        if literal_type(source, node.token) != TYPE_UNKNOWN {
            return !literal_target_accepts(checker, source, target, node.token) &&
                   assignment_literal_text(source, node.token, supplied);
        }
        if actual == TYPE_UNKNOWN || primitive_type(source, node.token) != actual { return false; }
        append_type(supplied, actual);
        return true;
    }
    if !string_literal_union_annotation(source, checker.type_members, span.start, span.end) {
        if !numeric_literal_union(checker, source, span) { return false; }
        // A write or a join can leave a subset of the declared choices.
        // Direct literal initializers were handled by comparison_literal.
        if fact.value >= 0 && checker.flow_values[fact.value].kind != FlowValueKind.Narrow { return false; }
    }
    return incompatible_literal_choices(checker, source, annotation, target, supplied, detail, fact, span);
}

fn numeric_literal_union(checker: Checker&, source: const u8[:], span: Span) -> bool {
    if span.start + 1 >= span.end || !discriminant_literals(checker, source, span) { return false; }
    for i in span.start..span.end {
        if checker.type_members[i].token.kind != TokenKind.Number { return false; }
    }
    return true;
}

// A union of the same literal repeated has no alias in diagnostics.
fn reduce_numeric_union(checker: Checker&, source: const u8[:], span: Span) -> Span {
    if span.start < 0 || span.start + 1 >= span.end || checker.type_members[span.start].token.kind != TokenKind.Number ||
       !numeric_literal_union(checker, source, span) { return span; }
    let first = checker.type_members[span.start].token;
    for i in span.start + 1..span.end {
        if !discriminant_literal_equal(source, first, checker.type_members[i].token) { return span; }
    }
    return Span { start: span.start, end: span.start + 1 };
}

fn incompatible_literal_choices(checker: Checker&, source: const u8[:], annotation: Span, target: Span,
                               supplied: Diagnostics&, detail: Diagnostics&, fact: FlowFact, span: Span) -> bool {
    var options: Token[>..<] = [];
    for token in checker.literal_guards[fact.literal_start..fact.literal_end] {
        if !comparison_excluded(checker, source, fact.value, token) { options.push(token); }
    }
    for i in span.start..span.end {
        let token = checker.type_members[i].token;
        if !comparison_excluded(checker, source, fact.value, token) { options.push(token); }
    }
    if options.len == 0 { return false; }
    sort(options) { a, b =>
        if a.kind == TokenKind.Number && b.kind == TokenKind.Number { read_enum_number(source, a).number < read_enum_number(source, b).number }
        else { compare(object_member_name(source, a), object_member_name(source, b)) < 0 }
    }
    var alias = annotation.end == annotation.start + 1 && options.len == span.end - span.start;
    // A positive guard can select all members of the original alias.
    if annotation.end == annotation.start + 1 && fact.literal_start < fact.literal_end && options.len > 1 {
        let declared = contextual_type_span(checker, source, annotation.start, annotation.end);
        if options.len == declared.end - declared.start &&
           (string_literal_union_annotation(source, checker.type_members, declared.start, declared.end) ||
            numeric_literal_union(checker, source, declared)) {
            alias = true;
            for i in options.len {
                if (i > 0 && discriminant_literal_equal(source, options[i - 1], options[i])) ||
                   !literal_target_accepts(checker, source, declared, options[i]) {
                    alias = false;
                    break;
                }
            }
        }
    }
    if alias { append_token(source, checker.type_members[annotation.start].token, supplied.text); }
    var invalid = false;
    for i in options.len {
        if i > 0 && options[i].kind == TokenKind.Number &&
           discriminant_literal_equal(source, options[i - 1], options[i]) { continue; }
        if !alias {
            if i > 0 { supplied.text.append(" | "); }
            if !append_assignment_literal(source, options[i], supplied) { return false; }
        }
        if !invalid && !literal_target_accepts(checker, source, target, options[i]) {
            invalid = true;
            if options.len > 1 && !append_assignment_literal(source, options[i], detail) { return false; }
        }
    }
    return invalid;
}

// Keep literal identity until after comparing the value against a literal
// annotation. Widening both sides first loses errors such as "no" -> "yes".
fn declared_object_source(checker: Checker&, source: const u8[:], owner: i64, input: i64) -> bool {
    let node .= checker.expressions[input];
    if node.kind == ExpressionKind.Leaf && unknown_binding_type(checker, source, checker.declarations,
       checker.expressions, owner, input) == UnknownBindingType.Object { return true; }
    if node.kind != ExpressionKind.Leaf && node.kind != ExpressionKind.Property &&
       node.kind != ExpressionKind.Call && node.kind != ExpressionKind.TypeAssertion { return false; }
    let first, last, _ = expression_annotation(checker, source, checker.declarations, checker.expressions, owner, input);
    if first >= last { return false; }
    let span = contextual_type_span(checker, source, first, last);
    if span.end != span.start + 1 { return false; }
    let head .= checker.type_members[span.start];
    return head.kind == TypeSyntaxKind.Name && !head.keyof && head.end == span.end && spells(source, head.token, "object");
}

fn append_collection_source(checker: Checker&, source: const u8[:], input: i64, display: Diagnostics&,
                            widen_return: bool = false) -> bool {
    let expression .= checker.expressions[input];
    if expression.kind == ExpressionKind.Object {
        var item = expression.left;
        while item >= 0 {
            let field .= checker.expressions[item];
            if field.left < 0 || field.alternate >= 0 || spells(source, field.token, "...") { return false; }
            item = field.right;
        }
        let record = AssignmentRecord { literal: expression.left, empty_literal: expression.left < 0 };
        return append_assignment_record(checker, source, record, display);
    }
    if expression.kind == ExpressionKind.Array {
        var item = expression.left;
        var types = TYPE_UNKNOWN;
        while item >= 0 {
            let field .= checker.expressions[item];
            if field.left < 0 || spells(source, field.token, "...") { return false; }
            let element .= checker.expressions[ungroup(checker.expressions, field.left)];
            if element.kind != ExpressionKind.Leaf { return false; }
            let literal = literal_type(source, element.token);
            if literal == TYPE_UNKNOWN { return false; }
            types |= literal;
            item = field.right;
        }
        if widen_return && !checker.strict_null_checks && (types & ~TYPE_NULLISH) == 0 {
            display.text.append("any[]");
            return true;
        }
        if !checker.strict_null_checks && (types & ~TYPE_NULLISH) != 0 { types &= ~TYPE_NULLISH; }
        if types == TYPE_UNKNOWN { types = if checker.strict_null_checks { TYPE_NEVER } else { TYPE_UNDEFINED }; }
        append_assignment_array(checker, source, display, AssignmentArray { types: types, array: true });
        return true;
    }
    return false;
}

// Arrays supply a numeric index, but no string index from which to infer T.
// An unconstrained T therefore falls back to unknown. A default of any
// permits the assignment, so check the constraint and default first.
fn check_array_index_argument(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                              context: Span, generics: Span, input: i64, offset: i64) -> bool {
    let nodes = checker.type_members;
    let head .= nodes[context.start];
    if head.base_end != context.end || head.end != context.end || head.keyof { return false; }
    if head.kind == TypeSyntaxKind.Object && context.start + 4 == context.end {
        let field .= nodes[context.start + 1];
        if field.kind != TypeSyntaxKind.IndexSignature || field.arguments != 1 || field.invalid_index_parameter ||
           field.end != context.end || field.base_end + 1 != field.end ||
           broad_index_keys(source, nodes, context.start + 2, field.base_end) != TYPE_STRING { return false; }
        let value = Span { start: field.base_end, end: field.end };
        if !spells(source, nodes[value.start].token, "unknown") {
            if type_parameter_index(source, nodes, generics, value) != 0 { return false; }
            let parameter .= nodes[generics.start];
            for part in generics.start + 1..parameter.end {
                if !spells(source, nodes[part].token, "unknown") { return false; }
            }
        }
    } else if context.start + 3 != context.end || !builtin_record(checker, source, head) ||
              !spells(source, nodes[context.start + 1].token, "string") ||
              !spells(source, nodes[context.start + 2].token, "unknown") { return false; }

    let expressions = checker.expressions;
    var index = ungroup(expressions, input);
    if expressions[index].kind == ExpressionKind.Leaf {
        let start, end, initializer = expression_annotation(checker, source, checker.declarations, expressions, owner, index);
        if start < end { return false; }
        let initial = if initializer >= 0 { initializer } else {
            prior_variable_initializer(checker, source, expressions, owner, index, expressions[index].token.start, false)
        };
        if initial < 0 { return false; }
        index = ungroup(expressions, initial);
        if expressions[index].left < 0 { return false; }
    }
    if expressions[index].kind != ExpressionKind.Array || augmented_array(checker) { return false; }
    var target = Diagnostics {};
    if head.kind == TypeSyntaxKind.Object {
        if !append_index_target(checker, source, nodes[context.start + 1], TYPE_STRING, target, true) { return false; }
    } else { target.text.append("Record<string, unknown>"); }
    var given = Diagnostics {};
    if !append_collection_source(checker, source, index, given) {
        // A homogeneous array of object literals widens each field once.
        var item = expressions[index].left;
        while item >= 0 {
            let entry .= expressions[item];
            if entry.left < 0 || spells(source, entry.token, "...") { return false; }
            let element = ungroup(expressions, entry.left);
            let size = given.text.len;
            if expressions[element].kind != ExpressionKind.Object ||
               !append_collection_source(checker, source, element, given) { return false; }
            if size > 0 {
                if given.text[..size] != given.text[size..] { return false; }
                given.text.resize(size);
            }
            item = entry.right;
        }
        given.text.append("[]");
    }
    report_assignment_difference(checker, source, path, offset, given.text, target.text, true);
    append_missing_assignment_index(checker.diagnostics, TYPE_STRING, given.text);
    return true;
}

fn append_exact_optional_hint(message: Diagnostics&) {
    message.text.append("' with 'exactOptionalPropertyTypes: true'. Consider adding 'undefined' to the types of the target's properties.\n");
}

fn report_assignment_difference(checker: Checker&, source: const u8[:], path: const u8[:], offset: i64,
                                supplied: const u8[:], expected: const u8[:], argument: bool, exact_optional: bool = false) {
    seek_diagnostic(checker, source, offset);
    if exact_optional {
        append_diagnostic_position(checker.diagnostics, path, checker.position);
        checker.diagnostics.text.append(if argument { "TS2379: Argument of type '" } else { "TS2375: Type '" });
        checker.diagnostics.text.append(supplied);
        checker.diagnostics.text.append(if argument { "' is not assignable to parameter of type '" } else { "' is not assignable to type '" });
        checker.diagnostics.text.append(expected);
        append_exact_optional_hint(checker.diagnostics);
    } else if argument {
        append_diagnostic_position(checker.diagnostics, path, checker.position);
        checker.diagnostics.text.append("TS2345: Argument of type '");
        checker.diagnostics.text.append(supplied);
        checker.diagnostics.text.append("' is not assignable to parameter of type '");
        checker.diagnostics.text.append(expected);
        checker.diagnostics.text.append("'.\n");
    } else {
        report_named_type_mismatch(checker.diagnostics, path, checker.position, supplied, expected);
    }
    checker.failed = true;
}

fn inference_literal(checker: Checker&, source: const u8[:], owner: i64, item: InferenceArgument,
                     display: Diagnostics&) {
    var input = ungroup(checker.expressions, item.value);
    if checker.expressions[input].kind == ExpressionKind.ConstAssertion { input = checker.expressions[input].left; }
    append_argument_literal(checker, source, owner, input, item.types, display);
}

struct InferredInput {
    primitive: u8 = TYPE_UNKNOWN,
    instance: i64 = -1,
    empty: bool = false,
    returns: u8 = TYPE_UNKNOWN,
    returned: i64 = -1,
}

fn inferred_input(checker: Checker&, source: const u8[:], owner: i64, value: i64, types: u8) -> InferredInput {
    if types != TYPE_UNKNOWN { return InferredInput { primitive: types }; }
    let index = ungroup(checker.expressions, value);
    let node .= checker.expressions[index];
    if nullish_array_alternative(checker, source, owner, index) {
        return InferredInput { primitive: if spells(source, node.token, "null") { TYPE_NULL } else { TYPE_UNDEFINED } };
    }
    if node.kind == ExpressionKind.Object { return InferredInput { empty: node.left < 0 }; }
    if node.kind == ExpressionKind.Arrow && node.right < 0 && node.type_start == node.type_end &&
       !node.async_function && !node.generator && node.generic_start == node.generic_end {
        let returned = sole_return_expression(checker, node);
        if returned >= 0 {
            let result = literal_assignment_field(checker, source, returned);
            if !result.array { return InferredInput { returns: result.types, returned: returned }; }
        } else if node.body >= 0 && checker.statements[node.body].child < 0 {
            return InferredInput { returns: TYPE_VOID };
        }
    }
    var annotation = Span { start: 0, end: 0 };
    let origin, _ = class_instance_origin(checker, source, checker.expressions, owner, index, annotation, false, true);
    if origin >= checker.declaration_base && origin < checker.declaration_base + checker.declarations.len &&
       checker.all_declarations[origin].generic_count == 0 && class_display_name(checker, origin).len > 0 {
        return InferredInput { instance: origin };
    }
    return InferredInput {};
}

fn append_input_return(checker: Checker&, source: const u8[:], input: InferredInput, literal: bool, display: Diagnostics&) {
    if literal && input.returned >= 0 {
        let node .= checker.expressions[ungroup(checker.expressions, input.returned)];
        if node.kind == ExpressionKind.Leaf && append_assignment_literal(source, node.token, display) { return; }
    }
    append_type(display, input.returns);
}

fn append_inferred_input(checker: Checker&, source: const u8[:], input: InferredInput, literal: bool, display: Diagnostics&) {
    if input.empty { display.text.append("{}"); }
    else if input.instance >= 0 { display.text.append(class_display_name(checker, input.instance)); }
    else if input.returns != TYPE_UNKNOWN {
        display.text.append("() => ");
        append_input_return(checker, source, input, literal, display);
    } else { append_type(display, input.primitive); }
}

fn missing_inferred_member(checker: Checker&, source: const u8[:], target: i64, input: InferredInput) -> bool {
    if (input.primitive & TYPE_NULLISH) != 0 { return true; }
    let fields = compare_instance_members(checker, source, -1, target, Span { start: 0, end: 0 },
                                           false, ContractOverrides {});
    for i in 0..fields.count {
        if i >= fields.missing.len { break; }
        let span = fields.missing[i];
        let key = source[span.start..span.end];
        if !contains_sorted_name(primitive_members(input.primitive), key) &&
           (input.returns == TYPE_UNKNOWN || !function_object_property(key)) { return true; }
    }
    return false;
}

fn dependent_literal_field(checker: Checker&, source: const u8[:], value: i64) -> AssignmentField {
    let node .= checker.expressions[ungroup(checker.expressions, value)];
    if node.kind == ExpressionKind.Array && node.left < 0 && checker.strict_null_checks {
        return AssignmentField { types: TYPE_NEVER, array: true };
    }
    return literal_assignment_field(checker, source, value);
}

// For U extends { key: T }, substitute the earlier argument's inferred T.
// A literal reports its own bad property, while an array is compared as a whole.
fn check_dependent_field(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                         item: InferenceArgument, property: Token, value: i64) -> bool {
    let expressions = checker.expressions;
    let node .= expressions[ungroup(expressions, value)];
    let key = object_member_name(source, property);
    let target = dependent_literal_field(checker, source, item.value);
    if target.types == TYPE_UNKNOWN || (target.types & TYPE_NULLISH) != 0 { return false; }
    var expected = Diagnostics {};
    if item.preserve && !target.array { inference_literal(checker, source, owner, item, expected); }
    let narrow = expected.text.len > 0;
    if !narrow { append_assignment_field(expected, target); }
    var supplied = Diagnostics {};
    if node.kind == ExpressionKind.Object && node.left >= 0 {
        var next = node.left;
        var found = -1;
        while next >= 0 {
            let entry .= expressions[next];
            if entry.left < 0 || entry.alternate >= 0 || spells(source, entry.token, "...") { return false; }
            if object_member_name(source, entry.token) == key {
                if found >= 0 { return false; }
                found = next;
            }
            next = entry.right;
        }
        if found < 0 { return false; }
        let entry .= expressions[found];
        let input .= expressions[ungroup(expressions, entry.left)];
        let field = dependent_literal_field(checker, source, entry.left);
        if input.kind == ExpressionKind.Object && input.left < 0 {
            if target.array {
                seek_diagnostic(checker, source, entry.token.start);
                append_diagnostic_position(checker.diagnostics, path, checker.position);
                append_missing_array_properties(checker, checker.diagnostics, "{}", expected.text, false, false);
                checker.failed = true;
                return true;
            }
            supplied.text.append("{}");
        } else {
            if field.types == TYPE_UNKNOWN || (field.types & TYPE_NULLISH) != 0 { return false; }
            if field.array && target.array {
                if field.types == TYPE_NEVER || field.types == target.types || expressions[input.left].right >= 0 { return false; }
                report_assignment_difference(checker, source, path, expressions[input.left].token.start,
                                             primitive_name(field.types), primitive_name(target.types), false);
                return true;
            }
            if !field.array && !target.array && (field.types == target.types || (narrow && field.types == TYPE_BOOLEAN)) {
                if !narrow || input.kind != ExpressionKind.Leaf { return false; }
                append_argument_literal(checker, source, owner, entry.left, field.types, supplied);
                if supplied.text.len == 0 || supplied.text[..] == expected.text[..] { return false; }
            } else { append_assignment_field(supplied, field); }
        }
        report_assignment_difference(checker, source, path, entry.token.start, supplied.text, expected.text, false);
        return true;
    }
    var wanted = Diagnostics {};
    wanted.text.append("{ ");
    wanted.text.append(key);
    wanted.text.append(": ");
    wanted.text.append(expected.text);
    wanted.text.append("; }");
    let offset = expression_start(expressions, value);
    if node.kind == ExpressionKind.Object && !object_prototype_property(key) {
        let names: Span[1] = [Span { start: property.start, end: property.end }];
        seek_diagnostic(checker, source, offset);
        report_missing_required_properties(checker.diagnostics, path, checker.position, "{}", wanted.text, source, names);
        checker.failed = true;
        return true;
    }
    if key != "length" || (node.kind != ExpressionKind.Array && node.kind != ExpressionKind.Leaf) { return false; }
    let input = dependent_literal_field(checker, source, value);
    if input.types == TYPE_UNKNOWN || (input.types & TYPE_NULLISH) != 0 { return false; }
    if (input.array || input.types == TYPE_STRING) && !target.array && target.types == TYPE_NUMBER && !narrow { return false; }
    append_assignment_field(supplied, input);
    report_assignment_difference(checker, source, path, offset, supplied.text, wanted.text, true);
    if input.array {
        let message = checker.diagnostics;
        message.text.append("  Types of property 'length' are incompatible.\n    Type 'number' is not assignable to type '");
        message.text.append(expected.text);
        message.text.append("'.\n");
    }
    return true;
}

// For U extends T the candidate for U is checked against the inferred T.
// It must not be added as another candidate for T, which would widen the bound.
fn check_dependent_argument(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                            start: i64, dependency: i64, value: i64, actual: u8, property: i64 = -1) -> bool {
    var found = -1;
    for i in start..checker.inference_arguments.len {
        if checker.inference_arguments[i].ordinal != dependency { continue; }
        if found >= 0 { return false; }
        found = i;
    }
    if found < 0 || actual == TYPE_NEVER { return false; }
    let item = checker.inference_arguments[found];
    if item.rejected_by != TYPE_UNKNOWN || item.types == TYPE_NEVER ||
       (!checker.strict_null_checks && ((item.types | actual) & TYPE_NULLISH) != 0) { return false; }
    if property >= 0 {
        return check_dependent_field(checker, source, path, owner, item, checker.type_members[property].token, value);
    }
    let target = inferred_input(checker, source, owner, item.value, item.types);
    let input = inferred_input(checker, source, owner, value, actual);
    let offset = expression_start(checker.expressions, value);
    if target.empty {
        if (actual & TYPE_NULLISH) == 0 { return false; }
    } else if target.instance >= 0 {
        if input.instance >= 0 {
            return check_instance_assignment(checker, source, path, input.instance, target.instance, offset, true);
        }
        if input.empty { return check_empty_instance(checker, source, path, target.instance, offset); }
        if !missing_inferred_member(checker, source, target.instance, input) { return false; }
    } else if target.returns != TYPE_UNKNOWN {
        if input.returns != TYPE_UNKNOWN {
            if target.returns == TYPE_VOID || assignable(input.returns, target.returns, checker.strict_null_checks) { return false; }
            if input.returned >= 0 {
                let at = expression_start(checker.expressions, input.returned);
                report_assignment_difference(checker, source, path, at, primitive_name(input.returns),
                                             primitive_name(target.returns), false);
                return true;
            }
        }
    } else if item.types == TYPE_UNKNOWN { return false; }
    var interface_start = -1;
    if actual == TYPE_UNKNOWN && (item.types == TYPE_STRING || item.types == TYPE_NUMBER || item.types == TYPE_BOOLEAN) &&
       checker.expressions[value].kind == ExpressionKind.Leaf {
        let first, last, _ = expression_annotation(checker, source, checker.declarations, checker.expressions, owner, value);
        if first >= 0 && first + 1 == last {
            let origin, _ = class_annotation_origin(checker, source, first, last);
            if origin >= checker.declaration_base && origin < checker.declaration_base + checker.declarations.len &&
               checker.all_declarations[origin].interface_type && checker.all_declarations[origin].generic_count == 0 {
                interface_start = first;
            }
        }
    }
    var wanted = Diagnostics {};
    var supplied = Diagnostics {};
    if item.preserve && item.types != TYPE_UNKNOWN { inference_literal(checker, source, owner, item, wanted); }
    let narrow = wanted.text.len > 0;
    if (narrow || (item.types & TYPE_NULLISH) != 0) && actual != TYPE_UNKNOWN {
        append_argument_literal(checker, source, owner, value, actual, supplied);
    }
    if actual != TYPE_UNKNOWN && assignable(actual, item.types, checker.strict_null_checks) &&
       (!narrow || supplied.text[..] == wanted.text[..]) { return false; }
    if !narrow { append_inferred_input(checker, source, target, input.returns == TYPE_UNKNOWN, wanted); }
    if interface_start >= 0 { append_token(source, checker.type_members[interface_start].token, supplied.text); }
    if supplied.text.len == 0 { append_inferred_input(checker, source, input, false, supplied); }
    if supplied.text.len == 0 || wanted.text.len == 0 { return false; }
    report_assignment_difference(checker, source, path, offset, supplied.text, wanted.text, true);
    let message = checker.diagnostics;
    if target.returns != TYPE_UNKNOWN && input.returns != TYPE_UNKNOWN {
        message.text.append("  Type '");
        append_type(message, input.returns);
        message.text.append("' is not assignable to type '");
        append_type(message, target.returns);
        message.text.append("'.\n");
    } else if target.returns != TYPE_UNKNOWN && (input.empty || input.instance >= 0) {
        message.text.append("  Type '");
        message.text.append(supplied.text);
        message.text.append("' provides no match for the signature '(): ");
        append_input_return(checker, source, target, true, message);
        message.text.append("'.\n");
    }
    return true;
}

fn instance_assignable(checker: Checker&, source: const u8[:], instance: i64, target: i64) -> bool {
    let diff = compare_class_fields(checker, source, instance, target);
    return diff.count == 0 && diff.incompatible < 0 && diff.restriction.supplied < 0;
}

// A well-known symbol is a distinct key, even when a string field has the
// same spelling. Collect direct inference candidates before naming the target.
fn check_inferred_symbol_excess(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                                shape: Span, generics: Span, value: i64) -> bool {
    let nodes = checker.type_members;
    let head .= nodes[shape.start];
    if head.kind != TypeSyntaxKind.Generic || head.end != shape.end || head.base_end != shape.end ||
       head.keyof || head.arguments < 1 || head.arguments != generics.end - generics.start { return false; }
    let expressions = checker.expressions;
    let first = expressions[ungroup(expressions, value)].left;
    var entry = first;
    var has_symbol = false;
    while entry >= 0 {
        let property .= expressions[entry];
        if property.left < 0 || spells(source, property.token, "...") { return false; }
        if property.alternate >= 0 {
            let key .= expressions[ungroup(expressions, property.alternate)];
            if key.kind != ExpressionKind.Property || key.optional ||
               !standard_static_receiver(checker, source, checker.declarations, expressions, owner, key.left, "Symbol") {
                return false;
            }
            has_symbol = true;
        }
        entry = property.right;
    }
    if !has_symbol { return false; }
    let alias = local_generic_object(checker, source, head);
    if alias < 0 { return false; }
    let declaration .= checker.declarations[alias];
    if declaration.interface_type && merged_assignment_record(checker, source, AssignmentRecord { interface_index: alias }) {
        return false;
    }
    let fields = generic_object_fields(checker, declaration);
    if fields.start < 0 || fields.start >= fields.end { return false; }
    let parameters = Span { start: declaration.generic_start, end: declaration.generic_end };
    var inputs: i64[>..] = [];
    for index in generics.start..generics.end {
        if nodes[index].end != index + 1 || nodes[index].const_parameter { return false; }
        inputs.push(-1);
    }
    var argument = shape.start + 1;
    while argument < shape.end {
        let next = nodes[argument].argument_end;
        let slot = type_parameter_index(source, nodes, generics, Span { start: argument, end: next });
        if slot < 0 || inputs[slot] >= 0 { return false; }
        inputs[slot] = argument;
        argument = next;
    }
    for i in inputs.len { inputs[i] = -1; }
    var excess = -1;
    var missing = 0;
    entry = first;
    while entry >= 0 {
        let property .= expressions[entry];
        let computed = property.alternate >= 0;
        let key = if computed { property_name_token(source, property.token.start) } else { property.token };
        if computed && key.end <= key.start + 1 { return false; }
        let name, symbol = property_binding_key(source, key);
        if symbol != computed { return false; }
        var matched = false;
        var at = fields.start;
        while at < fields.end {
            let field .= nodes[at];
            if field.kind != TypeSyntaxKind.ObjectProperty && field.kind != TypeSyntaxKind.ComputedProperty { return false; }
            if entry == first && !field.optional { missing += 1; }
            let candidate, known = property_binding_key(source, type_property_token(source, field));
            if field.kind == TypeSyntaxKind.ComputedProperty && !known { return false; }
            if known == symbol && candidate == name {
                let slot = type_parameter_index(source, nodes, parameters, Span { start: at + 1, end: field.end });
                if slot < 0 || inputs[slot] >= 0 { return false; }
                inputs[slot] = property.left;
                if !field.optional { missing -= 1; }
                matched = true;
            }
            at = field.end;
        }
        if !matched {
            if !symbol { return false; }
            if excess < 0 { excess = entry; }
        }
        entry = property.right;
    }
    if excess < 0 { return false; }
    var display = Diagnostics {};
    append_token(source, head.token, display.text);
    display.text.push('<');
    for input, ordinal in inputs {
        if ordinal > 0 { display.text.append(", "); }
        // Missing required fields invalidate inference for the whole argument.
        // An absent optional field contributes no candidate for its own slot.
        if missing > 0 || input < 0 { display.text.append("unknown"); continue; }
        let literal .= expressions[ungroup(expressions, input)];
        if literal.kind != ExpressionKind.Leaf { return false; }
        let types = literal_type(source, literal.token);
        if types == TYPE_UNKNOWN || (!checker.strict_null_checks && types == TYPE_NULL) { return false; }
        append_type(display, types);
    }
    display.text.push('>');
    let key = property_name_token(source, expressions[excess].token.start);
    seek_diagnostic(checker, source, key.start);
    report_excess_property(checker.diagnostics, path, checker.position, source[key.start..key.end], display.text, "");
    checker.failed = true;
    return true;
}

// For an object argument, collect all direct candidates before checking
// any property. A later property can supply the common base of earlier ones.
fn check_inferred_properties(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                              shape: Span, generics: Span, value: i64, call: const Expression&, parameter_start: i64) -> bool {
    let members = checker.type_members;
    if members[shape.start].kind != TypeSyntaxKind.Object || members[shape.start].base_end != shape.end ||
       generics.start >= generics.end { return false; }
    let bound = Span { start: generics.start + 1, end: members[generics.start].base_end };
    let base, array, _ = assignment_class(checker, source, bound);
    if bound.start < bound.end && (array || base < 0) { return false; }
    let expressions = checker.expressions;
    let head = expressions[ungroup(expressions, value)].left;
    if head < 0 { return false; }
    var entry = head;
    var target = InferredInput {};
    let explicit = call.type_arguments > 0;
    if explicit {
        let span = explicit_call_type_argument(members, call, 0);
        if span.start + 1 != span.end || members[span.start].kind != TypeSyntaxKind.Name { return false; }
        target.primitive = primitive_type(source, members[span.start].token);
        if target.primitive == TYPE_UNKNOWN || target.primitive == TYPE_NEVER { return false; }
    }
    var seed = -1;
    var nullish = TYPE_UNKNOWN;
    while entry >= 0 {
        let property .= expressions[entry];
        if property.alternate >= 0 || property.left < 0 || spells(source, property.token, "...") { return false; }
        let first, last = own_property_annotation(checker, source, object_member_name(source, property.token),
                                                   shape.start + 1, shape.end);
        if type_parameter_index(source, members, generics, Span { start: first, end: last }) != 0 ||
           members[first - 1].optional { return false; }
        let field = literal_assignment_field(checker, source, property.left);
        if field.array { return false; }
        let input = inferred_input(checker, source, owner, property.left, field.types);
        if input.instance < 0 && !input.empty && input.primitive == TYPE_UNKNOWN { return false; }
        if (input.primitive & TYPE_NULLISH) != 0 { nullish |= input.primitive; }
        else if !explicit && !input.empty {
            if target.instance < 0 && target.primitive == TYPE_UNKNOWN { target = input; seed = property.left; }
            else if target.instance >= 0 && input.instance >= 0 &&
                    instance_assignable(checker, source, target.instance, input.instance) { target = input; }
        }
        entry = property.right;
    }
    if !explicit && base >= 0 && ((nullish != TYPE_UNKNOWN && checker.strict_null_checks) || target.instance < 0 ||
                     !instance_assignable(checker, source, target.instance, base)) {
        target = InferredInput { instance: base };
    }
    // Boolean is itself a union of literals. TypeScript retains the nullable
    // constituents in this diagnostic, including those from later arguments.
    var expected = target.primitive;
    if !explicit && expected == TYPE_BOOLEAN && checker.strict_null_checks {
        expected |= nullish;
        var next = expressions[call.right].right;
        var slot = parameter_start + 1;
        while next >= 0 {
            let arg .= expressions[next];
            let param .= checker.parameters[slot];
            let span = Span { start: param.type_start, end: param.type_end };
            if type_parameter_index(source, members, generics, span) == 0 &&
               nullish_array_alternative(checker, source, owner, ungroup(expressions, arg.left)) {
                let token = expressions[ungroup(expressions, arg.left)].token;
                expected |= if spells(source, token, "null") { TYPE_NULL } else { TYPE_UNDEFINED };
            }
            next = arg.right;
            slot += 1;
        }
    }
    var rejected = false;
    entry = head;
    while entry >= 0 {
        let property .= expressions[entry];
        entry = property.right;
        let offset = property.token.start;
        let field = literal_assignment_field(checker, source, property.left);
        let input = inferred_input(checker, source, owner, property.left, field.types);
        if (input.primitive & TYPE_NULLISH) != 0 && ((!explicit && base < 0) || !checker.strict_null_checks) { continue; }
        if target.instance >= 0 {
            if input.instance >= 0 {
                if check_instance_assignment(checker, source, path, input.instance, target.instance, offset, false) { rejected = true; }
            } else if input.empty {
                if check_empty_instance(checker, source, path, target.instance, offset) { rejected = true; }
            } else if missing_inferred_member(checker, source, target.instance, input) {
                report_assignment_difference(checker, source, path, offset, primitive_name(input.primitive),
                                             class_display_name(checker, target.instance), false);
                rejected = true;
            }
        } else if target.primitive != TYPE_UNKNOWN && (input.primitive == TYPE_UNKNOWN ||
                  !assignable(input.primitive, expected, checker.strict_null_checks)) {
            var display = Diagnostics {};
            var wanted = Diagnostics {};
            append_inferred_input(checker, source, input, false, display);
            append_type(wanted, expected);
            report_assignment_difference(checker, source, path, offset, display.text, wanted.text, false);
            rejected = true;
        }
    }
    if !rejected && seed >= 0 && target.primitive != TYPE_UNKNOWN && call.alternate > 1 {
        checker.inference_arguments.push(InferenceArgument {
            ordinal: 0, value: seed, offset: expression_start(expressions, seed), types: target.primitive, preserve: false,
            property_nullish: nullish,
        });
    }
    return rejected;
}

struct PrimitiveProjection {
    active: bool = false,
    field: i64 = -1,
    element: bool = false,
    nullish: u8 = TYPE_UNKNOWN,
}

// One argument can supply T directly, through an array element or
// through required properties. Preserve nullish return constituents.
fn primitive_projection(checker: Checker&, source: const u8[:], generics: Span, input: Span, output: Span) -> PrimitiveProjection {
    let empty = PrimitiveProjection {};
    let members = checker.type_members;
    if generics.start + 1 != generics.end || input.start >= input.end { return empty; }
    var result = empty;
    for index in output.start..output.end {
        let item .= members[index];
        if item.kind != TypeSyntaxKind.Name || item.end != index + 1 || item.keyof || item.intersection { return empty; }
        if spells(source, item.token, "null") { result.nullish |= TYPE_NULL; }
        else if spells(source, item.token, "undefined") { result.nullish |= TYPE_UNDEFINED; }
        else if type_parameter_index(source, members, generics, Span { start: index, end: index + 1 }) == 0 { result.active = true; }
        else { return empty; }
    }
    if !result.active || type_parameter_index(source, members, generics, input) == 0 { return result; }
    let element = array_element_annotation(checker, source, input.start, input.end);
    if type_parameter_index(source, members, generics, element) == 0 {
        result.element = true;
        return result;
    }
    let shape .= members[input.start];
    if shape.kind != TypeSyntaxKind.Object || shape.base_end != input.end || shape.keyof || input.start + 1 >= input.end { return empty; }
    if members[generics.start].const_parameter && input.start + 3 != input.end { return empty; }
    var index = input.start + 1;
    while index < input.end {
        let field .= members[index];
        if field.kind != TypeSyntaxKind.ObjectProperty || field.optional || field.end != index + 2 ||
           type_parameter_index(source, members, generics, Span { start: index + 1, end: field.end }) != 0 { return empty; }
        index = field.end;
    }
    result.field = input.start + 1;
    return result;
}

fn declaration_projection(checker: Checker&, source: const u8[:], function: const Declaration&) -> PrimitiveProjection {
    let start = runtime_parameters(source, checker.parameters, function);
    if function.generic_count != 1 || start + 1 != function.parameter_end || function.rest_parameter { return PrimitiveProjection {}; }
    let param .= checker.parameters[start];
    let generics = Span { start: function.generic_start, end: function.generic_end };
    if function.type_start == function.type_end && function.body >= 0 {
        return PrimitiveProjection { active: returned_type_parameter(checker, source, function, generics,
                                                                     sole_block_return(checker, function.body), 16) == 0 };
    }
    return primitive_projection(checker, source, generics, Span { start: param.type_start, end: param.type_end },
                                Span { start: function.type_start, end: function.type_end });
}

fn optional_record_call(expressions: const Expression[:], index: i64) -> bool {
    if index < 0 { return false; }
    let call .= expressions[ungroup(expressions, index)];
    if call.kind != ExpressionKind.Call || call.construct || call.spread_arguments ||
       call.type_arguments != 0 || call.alternate != 1 || expressions[call.right].left < 0 { return false; }
    let callee .= expressions[call.left];
    return callee.kind == ExpressionKind.Property && (callee.optional || call.optional) &&
           expressions[ungroup(expressions, expressions[call.right].left)].kind == ExpressionKind.Object;
}

// A nullary factory returning its unconstrained type parameter has no
// argument candidate. Its contextual type can come from the outer call.
fn contextual_factory_primitive(checker: Checker&, source: const u8[:], owner: i64, field: i64, context: Span) -> u8 {
    if owner < 0 || context.start < 0 || context.start + 1 != context.end ||
       !primitive_constraint(source, checker.type_members, context.start, context.end) { return TYPE_UNKNOWN; }
    let expressions = checker.expressions;
    let call .= expressions[ungroup(expressions, field)];
    if call.kind != ExpressionKind.Call || call.optional || call.construct || call.alternate != 0 ||
       call.type_arguments != 0 { return TYPE_UNKNOWN; }
    let target = result_function_target(checker, source, expressions, owner, call.left);
    if target < 0 || checker.values[target].first_overload >= 0 { return TYPE_UNKNOWN; }
    let decl .= checker.declarations[target];
    if decl.generic_count != 1 || decl.generic_end != decl.generic_start + 1 ||
       decl.parameter_start != decl.parameter_end || declaration_generic_result(checker, source, decl).parameter != 0 {
        return TYPE_UNKNOWN;
    }
    let kind = primitive_type(source, checker.type_members[context.start].token);
    return kind & (TYPE_STRING | TYPE_BOOLEAN | TYPE_NUMBER | TYPE_BIGINT);
}

fn projected_argument_primitive(checker: Checker&, source: const u8[:], owner: i64, argument: i64,
                                actual: u8, projection: PrimitiveProjection, context: Span) -> u8 {
    var types = actual;
    if projection.element {
        let array = primitive_array_input(checker, source, owner, argument);
        if !array.array { return TYPE_UNKNOWN; }
        types = array.types;
    } else if projection.field >= 0 {
        let expressions = checker.expressions;
        let literal = prior_const_initializer(checker, source, expressions, owner, argument, 9223372036854775807);
        let object .= expressions[ungroup(expressions, if literal >= 0 { literal } else { argument })];
        if object.kind != ExpressionKind.Object { return TYPE_UNKNOWN; }
        let end = checker.type_members[projection.field - 1].base_end;
        let multiple = checker.type_members[projection.field].end < end;
        if multiple && object.object_spread { return TYPE_UNKNOWN; }
        var index = projection.field;
        types = TYPE_UNKNOWN;
        while index < end {
            let member .= checker.type_members[index];
            let key = object_member_name(source, member.token);
            let field = object_literal_property(source, expressions, object.left, key);
            if field < 0 { return TYPE_UNKNOWN; }
            let value = literal_assignment_field(checker, source, field);
            if value.array { return TYPE_UNKNOWN; }
            if !multiple {
                types = value.types;
                if types == TYPE_UNKNOWN && literal < 0 && checker.strict_null_checks && (projection.nullish & TYPE_UNDEFINED) != 0 {
                    types = contextual_factory_primitive(checker, source, owner, field, context);
                }
                break;
            }
            var candidate = value.types;
            if candidate == TYPE_UNKNOWN && owner >= 0 &&
               nullish_array_alternative(checker, source, owner, ungroup(expressions, field)) {
                candidate = TYPE_UNDEFINED;
            }
            if candidate == TYPE_UNKNOWN || candidate == TYPE_VOID { return TYPE_UNKNOWN; }
            // Infer in parameter declaration order. The first primitive
            // supplies the target for conflicting later fields.
            if (types & ~TYPE_NULLISH) == 0 { types |= candidate & ~TYPE_NULLISH; }
            if checker.strict_null_checks { types |= candidate & TYPE_NULLISH; }
            else if literal >= 0 && (candidate & TYPE_NULLISH) != 0 {
                // A stored nullish property already widened to any.
                return TYPE_UNKNOWN;
            }
            index = member.end;
        }
    }
    if types == TYPE_UNKNOWN || types == TYPE_VOID { return TYPE_UNKNOWN; }
    return if checker.strict_null_checks { types | projection.nullish } else { types };
}

fn inferred_primitive_result(checker: Checker&, source: const u8[:], owner: i64, call: const Expression&,
                             generics: Span, ordinal: i64, base: i64) -> u8 {
    var count = 0;
    var types = TYPE_NEVER;
    var first = -1;
    var distinct = false;
    var literals = true;
    for at in base..checker.inference_arguments.len {
        let item = checker.inference_arguments[at];
        if item.ordinal != ordinal { continue; }
        if item.types == TYPE_UNKNOWN || item.types == TYPE_VOID { return TYPE_UNKNOWN; }
        count += 1;
        if item.types == TYPE_NEVER { continue; }
        let primitive = item.types & ~TYPE_NULLISH;
        if primitive != 0 {
            if first < 0 { first = at; }
            else if (checker.inference_arguments[first].types & primitive) == 0 {
                types = checker.inference_arguments[first].types;
                distinct = false;
                break;
            }
            if literals && (primitive == TYPE_NUMBER || primitive == TYPE_STRING) {
                let node .= checker.expressions[overload_literal_input(checker, source, owner, item.value)];
                if node.kind == ExpressionKind.Call && contains(checker.literal_union_calls, node.left) { distinct = true; }
                else if node.kind != ExpressionKind.Leaf || literal_type(source, node.token) != primitive { literals = false; }
                else if at != first {
                    let initial = overload_literal_input(checker, source, owner, checker.inference_arguments[first].value);
                    if !discriminant_literal_equal(source, checker.expressions[initial].token, node.token) { distinct = true; }
                }
            }
        }
        types = union_types(types, item.types);
    }
    if count < 2 { return TYPE_UNKNOWN; }
    var parameter = generics.start;
    for i in ordinal { parameter = checker.type_members[parameter].end; }
    let end = checker.type_members[parameter].base_end;
    if parameter + 1 < end {
        let constraint = resolve_annotation(checker, source, checker.declarations, checker.type_members, parameter + 1, end);
        if constraint != TYPE_UNKNOWN && !assignable(types, constraint, checker.strict_null_checks) { return constraint; }
    }
    if literals && distinct { insert(checker.literal_union_calls, call.left, true); }
    if !checker.strict_null_checks && (types & ~TYPE_NULLISH) != 0 { types &= ~TYPE_NULLISH; }
    return types;
}

// In a self constraint such as T extends Comparable<T>, the diagnostic
// displays the constraint instantiated with the inferred candidates.
fn check_recursive_call_bound(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                              call: const Expression&, callee: i64) {
    let expressions = checker.expressions;
    let nodes = checker.type_members;
    let first = pipeline_argument(expressions, call, 0);
    if first < 0 { return; }
    let initial .= expressions[first];
    if initial.kind != ExpressionKind.Leaf && initial.kind != ExpressionKind.Unary { return; }
    let binding = module_value_reference(checker, source, expressions, owner, callee);
    if binding < 0 { return; }
    let declaration .= checker.declarations[binding];
    var generics = Span { start: declaration.generic_start, end: declaration.generic_end };
    var result = Span { start: declaration.type_start, end: declaration.type_end };
    if declaration.function_declaration {
        if declaration.generic_count != 1 || declaration.parameter_end - declaration.parameter_start != call.alternate { return; }
        for &formal in checker.parameters[declaration.parameter_start..declaration.parameter_end] {
            if formal.rest || formal.optional || formal.default_value >= 0 ||
               type_parameter_index(source, nodes, generics, Span { start: formal.type_start, end: formal.type_end }) != 0 { return; }
        }
    } else {
        if !signature_atom(checker, result) { return; }
        let start, end = object_member_span(checker, source, checker.declarations, result.start, result.end);
        if start >= end || nodes[start].kind != TypeSyntaxKind.GenericFunction || nodes[start].end != end { return; }
        let signature = callable_annotation(checker, source, start, end);
        if signature.generic_count != 1 { return; }
        generics = signature.generics;
        result = signature.returns;
        var at = signature.parameters.start;
        for i in call.alternate {
            if at >= signature.parameters.end || nodes[at].optional || nodes[at].rest ||
               type_parameter_index(source, nodes, generics, Span { start: at + 1, end: nodes[at].end }) != 0 { return; }
            at = nodes[at].end;
        }
        if at != signature.parameters.end { return; }
    }
    let bound = parameter_constraint(checker, generics.start);
    if bound.start + 2 != bound.end || nodes[generics.start].const_parameter ||
       type_parameter_index(source, nodes, generics, Span { start: bound.start + 1, end: bound.end }) != 0 { return; }
    let target = generic_callable_target(checker, source, bound);
    if target < 0 || !checker.declarations[target].interface_type || checker.declarations[target].generic_count != 1 { return; }
    let fields = declaration_type_shape(nodes, checker.declarations[target]);
    if fields.start >= fields.end { return; }
    let preserve = type_parameter_index(source, nodes, generics, result) == 0;
    if !preserve && (!signature_atom(checker, result) || !spells(source, nodes[result.start].token, "void")) { return; }
    var types = TYPE_UNKNOWN;
    var numbers: f64[>..<] = [];
    var strings: Token[>..<] = [];
    var booleans = 0;
    var input = call.right;
    while input >= 0 {
        let argument .= expressions[input];
        let index = ungroup(expressions, argument.left);
        let item .= expressions[index];
        let negative = item.kind == ExpressionKind.Unary && spells(source, item.token, "-");
        let literal .= expressions[if negative { item.left } else { index }];
        if literal.kind != ExpressionKind.Leaf || (negative && literal.token.kind != TokenKind.Number) { return; }
        let actual = literal_type(source, literal.token);
        if actual != TYPE_STRING && actual != TYPE_NUMBER && actual != TYPE_BOOLEAN { return; }
        if types == TYPE_UNKNOWN { types = actual; }
        if types != actual { break; }
        if actual == TYPE_NUMBER {
            let number = read_enum_number(source, literal.token);
            if !number.known { return; }
            numbers.push(if negative { -number.number } else { number.number });
        } else if actual == TYPE_STRING { strings.push(literal.token); }
        else { booleans |= if spells(source, literal.token, "true") { 1 } else { 2 }; }
        input = argument.right;
    }
    var weak = true;
    var field = fields.start;
    while field < fields.end {
        let member .= nodes[field];
        if member.kind != TypeSyntaxKind.ObjectProperty || member.token.kind != TokenKind.Identifier { return; }
        let name = object_member_name(source, member.token);
        if object_prototype_property(name) || contains_sorted_name(primitive_members(types), name) { return; }
        if !member.optional { weak = false; }
        field = member.end;
    }
    var expected = Diagnostics {};
    append_token(source, nodes[bound.start].token, expected.text);
    expected.text.push('<');
    if !preserve || booleans == 3 { append_type(expected, types); }
    else if types == TYPE_NUMBER {
        sort(numbers) { a, b => a < b }
        for i in numbers.len {
            if i > 0 && numbers[i - 1] == numbers[i] { continue; }
            if i > 0 { expected.text.append(" | "); }
            emit_enum_number(numbers[i], expected.text);
        }
    } else if types == TYPE_STRING {
        if !append_sorted_string_literals(source, strings, expected) { return; }
    } else { append_token(source, initial.token, expected.text); }
    expected.text.push('>');
    let offset = expressions[call.right].token.start;
    if weak {
        var supplied = Diagnostics {};
        append_argument_literal(checker, source, owner, first, types, supplied);
        if supplied.text.len > 0 { report_no_shared_properties(checker, source, path, offset, supplied.text, expected.text); }
    } else { report_assignment_difference(checker, source, path, offset, primitive_name(types), expected.text, true); }
}

// A context-sensitive factory does not contribute a candidate for T.
// Check the returned callback using the two direct arguments. Inference
// failure retains the first literal when T occurs in the result.
fn check_factory_parameter(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                           call: const Expression&, base: i64) {
    let expressions = checker.expressions;
    let nodes = checker.type_members;
    let callback = pipeline_argument(expressions, call, 1);
    let outer .= expressions[callback];
    if outer.kind != ExpressionKind.Arrow || outer.right >= 0 || outer.async_function || outer.generator ||
       outer.type_start < outer.type_end || outer.generic_start < outer.generic_end { return; }
    let body = sole_return_expression(checker, outer);
    if body < 0 { return; }
    let arrow .= expressions[ungroup(expressions, body)];
    if arrow.kind != ExpressionKind.Arrow || arrow.right < 0 || arrow.async_function || arrow.generator ||
       arrow.generic_start < arrow.generic_end { return; }
    let input .= expressions[arrow.right];
    if input.right >= 0 || input.type_start != input.type_end || input.rest || input.binding >= 0 ||
       input.default_value >= 0 || input.optional { return; }
    let left = pipeline_argument(expressions, call, 0);
    let right = pipeline_argument(expressions, call, 2);
    if expressions[left].kind != ExpressionKind.Leaf || expressions[right].kind != ExpressionKind.Leaf { return; }
    let a = literal_type(source, expressions[left].token);
    let b = literal_type(source, expressions[right].token);
    if (a != TYPE_NUMBER && a != TYPE_STRING && a != TYPE_BOOLEAN) ||
       (b != TYPE_NUMBER && b != TYPE_STRING && b != TYPE_BOOLEAN) { return; }
    let target = module_value_reference(checker, source, expressions, owner, call.left);
    if target < 0 || checker.values[target].first_overload >= 0 { return; }
    let declaration .= checker.declarations[target];
    var generics = Span { start: declaration.generic_start, end: declaration.generic_end };
    var result = Span { start: declaration.type_start, end: declaration.type_end };
    var factory = Span { start: 0, end: 0 };
    if declaration.function_declaration {
        if declaration.generic_count != 1 || generics.start + 1 != generics.end ||
           declaration.parameter_start + 3 != declaration.parameter_end || declaration.rest_parameter { return; }
        for i in declaration.parameter_start..declaration.parameter_end {
            let parameter .= checker.parameters[i];
            let span = Span { start: parameter.type_start, end: parameter.type_end };
            if i == declaration.parameter_start + 1 { factory = span; }
            else if type_parameter_index(source, nodes, generics, span) != 0 { return; }
        }
    } else {
        let signature = callable_annotation(checker, source, result.start, result.end);
        generics = signature.generics;
        result = signature.returns;
        if signature.generic_count != 1 || generics.start + 1 != generics.end { return; }
        var index = signature.parameters.start;
        for position in 3 {
            if index >= signature.parameters.end || nodes[index].optional || nodes[index].rest { return; }
            let span = Span { start: index + 1, end: nodes[index].end };
            if position == 1 { factory = span; }
            else if type_parameter_index(source, nodes, generics, span) != 0 { return; }
            index = span.end;
        }
        if index != signature.parameters.end { return; }
    }
    let preserve = type_parameter_index(source, nodes, generics, result) == 0;
    if !preserve && (!signature_atom(checker, result) || !spells(source, nodes[result.start].token, "void")) { return; }
    let producer = callable_annotation(checker, source, factory.start, factory.end);
    if producer.generic_count != 0 || producer.parameters.start != producer.parameters.end { return; }
    let returned = callable_annotation(checker, source, producer.returns.start, producer.returns.end);
    let first = returned.parameters.start;
    if returned.generic_count != 0 || first >= returned.parameters.end || nodes[first].end != returned.parameters.end ||
       type_parameter_index(source, nodes, generics, Span { start: first + 1, end: returned.parameters.end }) != 0 ||
       !signature_atom(checker, returned.returns) || !spells(source, nodes[returned.returns.start].token, "void") { return; }
    if checker.inference_arguments.len == base {
        checker.inference_arguments.push(InferenceArgument { ordinal: 0, value: left,
            offset: expressions[left].token.start, types: a, preserve: preserve });
        checker.inference_arguments.push(InferenceArgument { ordinal: 0, value: right,
            offset: expressions[right].token.start, types: b, preserve: preserve });
    }
    let expression = sole_return_expression(checker, arrow);
    if expression < 0 { return; }
    var access = ungroup(expressions, expression);
    if expressions[access].kind == ExpressionKind.Call { access = ungroup(expressions, expressions[access].left); }
    let member .= expressions[access];
    if member.kind != ExpressionKind.Property || member.optional { return; }
    let receiver .= expressions[ungroup(expressions, member.left)];
    if receiver.kind != ExpressionKind.Leaf || !spells(source, receiver.token, object_member_name(source, input.token)) { return; }
    let name = object_member_name(source, member.token);
    if object_prototype_property(name) || contains_sorted_name(primitive_members(a), name) { return; }
    var display = Diagnostics {};
    if a != b && preserve {
        if !assignment_literal_text(source, expressions[left].token, display) { return; }
    } else { append_type(display, a); }
    seek_diagnostic(checker, source, member.token.start);
    report_missing_property(checker.diagnostics, path, checker.position, name, display.text,
                            primitive_suggestion(name, primitive_members(a)));
    checker.failed = true;
}

// Direct occurrences of T share a candidate set. Different literals of
// one primitive form a union, but mixing primitive kinds makes inference
// fall back to the first non-nullish primitive candidate.
fn check_inference_arguments(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64, base: i64) {
    let end = checker.inference_arguments.len;
    var rejected = end;
    for at in base..end {
        if checker.inference_arguments[at].rejected_by != TYPE_UNKNOWN { rejected = at; break; }
    }
    for seed in base..end {
        if seed >= rejected || end == base + 1 { break; }
        let first = checker.inference_arguments[seed];
        if first.types != TYPE_NUMBER && first.types != TYPE_STRING &&
           first.types != TYPE_BOOLEAN && first.types != TYPE_BIGINT { continue; }
        var mismatch = -1;
        var valid = true;
        var wide = !first.preserve;
        var nullish = first.property_nullish;
        for at in base..end {
            let item = checker.inference_arguments[at];
            if item.ordinal != first.ordinal || item.types == TYPE_NEVER { continue; }
            if item.types == TYPE_UNKNOWN {
                let kind = checker.expressions[ungroup(checker.expressions, item.value)].kind;
                if kind != ExpressionKind.Object && kind != ExpressionKind.Array { valid = false; break; }
                if mismatch < 0 { mismatch = at; }
                continue;
            }
            if (item.types & ~TYPE_NULLISH) == 0 { nullish |= item.types; continue; }
            if at < seed || (item.types & (item.types - 1)) != 0 { valid = false; break; }
            if item.types != first.types {
                if mismatch < 0 { mismatch = at; }
            } else if !wide {
                var literal = Diagnostics {};
                inference_literal(checker, source, owner, item, literal);
                if literal.text.len == 0 { wide = true; }
            }
        }
        if !valid || mismatch < 0 || mismatch > rejected { continue; }
        var wanted = Diagnostics {};
        let nullable_boolean = wide && checker.strict_null_checks && first.types == TYPE_BOOLEAN && nullish != TYPE_UNKNOWN;
        if wide { append_type(wanted, if nullable_boolean { first.types | nullish } else { first.types }); }
        else {
            inference_literal(checker, source, owner, first, wanted);
            if wanted.text.len == 0 { continue; }
            for at in seed + 1..mismatch {
                let item = checker.inference_arguments[at];
                if item.ordinal != first.ordinal || item.types != first.types { continue; }
                var other = Diagnostics {};
                inference_literal(checker, source, owner, item, other);
                if wanted.text[..] != other.text[..] {
                    mismatch = at;
                    break;
                }
            }
        }
        let wrong = checker.inference_arguments[mismatch];
        var supplied = Diagnostics {};
        if wrong.types == TYPE_UNKNOWN {
            if !append_collection_source(checker, source, ungroup(checker.expressions, wrong.value), supplied) { continue; }
        } else {
            if !wide || nullable_boolean { inference_literal(checker, source, owner, wrong, supplied); }
            if supplied.text.len == 0 { append_type(supplied, wrong.types); }
        }
        report_assignment_difference(checker, source, path, wrong.offset, supplied.text, wanted.text, true);
        return;
    }
    if rejected < end {
        let item = checker.inference_arguments[rejected];
        var display = Diagnostics {};
        let fallback = argument_literal_display(checker, source, owner, item.value, item.types, item.rejected_by, display);
        seek_diagnostic(checker, source, item.offset);
        report_argument_type(checker.diagnostics, path, checker.position, item.types, item.rejected_by, display.text[..], false, fallback);
        checker.failed = true;
    }
}

fn append_wrapper_mismatch(message: Diagnostics&, standard: const u8[:], expected: const u8[:], indent: const u8[:]) {
    let primitive = boxed_primitive(standard);
    if primitive.len == 0 || standard == "BigInt" || expected != primitive { return; }
    message.text.append(indent);
    message.text.push('\'');
    message.text.append(primitive);
    message.text.append("' is a primitive, but '");
    message.text.append(standard);
    message.text.append("' is a wrapper object. Prefer using '");
    message.text.append(primitive);
    message.text.append("' when possible.\n");
}

fn boxed_primitive(name: const u8[:]) -> const u8[:] {
    if name == "String" { return "string"; }
    if name == "Number" { return "number"; }
    if name == "Boolean" { return "boolean"; }
    if name == "Symbol" { return "symbol"; }
    if name == "BigInt" { return "bigint"; }
    return "";
}

fn standard_assignment_object(name: const u8[:]) -> bool {
    return boxed_primitive(name).len > 0 || name == "Date" || name == "RegExp" || name == "Error";
}

fn standard_assignment_annotation(checker: Checker&, source: const u8[:], span: Span, element: bool = false) -> const u8[:] {
    if span.start < 0 || span.end != span.start + 1 { return ""; }
    let node .= checker.type_members[span.start];
    if node.kind != TypeSyntaxKind.Name || node.keyof { return ""; }
    // In Date[] the element's name shares its node with the array suffix.
    if node.end != span.end && !(element && node.end > span.end && node.base_end == span.end &&
                                 checker.type_members[span.end].kind == TypeSyntaxKind.ArraySuffix) { return ""; }
    let name = source[node.token.start..node.token.end];
    if !standard_assignment_object(name) || !standard_type(checker.libraries, name) ||
       contains(checker.aliases, name) || contains(checker.imports, name) || declared_type_parameter(checker, source, name) ||
       local_type_alias(checker, name, node.token.start) >= 0 { return ""; }
    return name;
}

fn narrowed_instance_name(checker: Checker&, source: const u8[:], owner: i64, input: i64,
                          buffer_union: bool = false) -> const u8[:] {
    if checker.flow_facts.len == 0 || checker.expressions[input].kind != ExpressionKind.Leaf { return ""; }
    let slot = saved_flow_slot(checker, source, checker.declarations[owner], checker.expressions, input);
    if slot < 0 { return ""; }
    var current = flow_at(checker, slot, input).value;
    while current >= 0 {
        let flow .= checker.flow_values[current];
        if flow.kind != FlowValueKind.Narrow { break; }
        let excluded = buffer_union && flow.instance_constructor < -1;
        let target = if excluded { -2 - flow.instance_constructor } else { flow.instance_constructor };
        if target >= 0 {
            let node .= checker.expressions[target];
            if node.kind != ExpressionKind.Leaf { return ""; }
            let name = source[node.token.start..node.token.end];
            if !unshadowed_standard_value(checker, source, checker.declarations[owner], checker.expressions,
                                          owner, target, name) { return ""; }
            if buffer_union {
                if name == "SharedArrayBuffer" { return if excluded { "ArrayBuffer" } else { name }; }
                if name == "ArrayBuffer" { return if excluded { "SharedArrayBuffer" } else { name }; }
                return "";
            }
            if name == "Array" { return "any[]"; }
            if name == "Function" || name == "Object" || standard_assignment_object(name) { return name; }
            return "";
        }
        current = flow.left;
    }
    return "";
}

fn standard_assignment_source(checker: Checker&, source: const u8[:], owner: i64, input: i64) -> const u8[:] {
    var unused = Span { start: 0, end: 0 };
    return assignment_source_annotation(checker, source, owner, input, unused);
}

fn assignment_source_annotation(checker: Checker&, source: const u8[:], owner: i64, input: i64, annotation: Span&) -> const u8[:] {
    let nodes = checker.expressions;
    var index = input;
    if !nodes[index].construct {
        let first, last, _ = expression_annotation(checker, source, checker.declarations, nodes, owner, index);
        if first < last {
            annotation = Span { start: first, end: last };
            if first + 1 == last && spells(source, checker.type_members[first].token, "unknown") {
                let name = narrowed_instance_name(checker, source, owner, input);
                if standard_assignment_object(name) { return name; }
            }
            return standard_assignment_annotation(checker, source, contextual_type_span(checker, source, first, last));
        }
        index = prior_variable_initializer(checker, source, nodes, owner, index, nodes[index].token.start, false);
        if index < 0 { return ""; }
    }
    return standard_constructed_type(checker, source, owner, index);
}

fn standard_constructed_type(checker: Checker&, source: const u8[:], owner: i64, index: i64) -> const u8[:] {
    let nodes = checker.expressions;
    let call .= nodes[index];
    if call.kind != ExpressionKind.Call || !call.construct || call.type_arguments != 0 { return ""; }
    let callee = nodes[ungroup(nodes, call.left)].token;
    let name = source[callee.start..callee.end];
    if !standard_assignment_object(name) || name == "Symbol" || name == "BigInt" ||
       !unshadowed_standard_value(checker, source, checker.declarations[owner], nodes, owner, call.left, name) { return ""; }
    return name;
}

fn report_boolean_value_mismatch(checker: Checker&, source: const u8[:], path: const u8[:], offset: i64,
                                 supplied: const u8[:], argument: bool) {
    let result = boxed_primitive(supplied);
    report_assignment_difference(checker, source, path, offset, supplied, "Boolean", argument);
    checker.diagnostics.text.append("  The types returned by 'valueOf()' are incompatible between these types.\n");
    checker.diagnostics.text.append("    Type '");
    checker.diagnostics.text.append(if supplied == "Date" { "number" } else if result.len > 0 { result } else { "Object" });
    checker.diagnostics.text.append("' is not assignable to type 'boolean'.\n");
}

fn standard_object_input(checker: Checker&, source: const u8[:], owner: i64, input: i64) -> bool {
    let expressions = checker.expressions;
    let node .= expressions[input];
    if node.kind == ExpressionKind.Call {
        return node.construct && !contains(checker.interface_heads, "ObjectConstructor") &&
               unshadowed_standard_value(checker, source, checker.declarations[owner], expressions, owner, node.left, "Object");
    }
    if node.kind != ExpressionKind.Leaf || node.token.kind != TokenKind.Identifier { return false; }
    let first, last, _ = expression_annotation(checker, source, checker.declarations, expressions, owner, input);
    if first + 1 != last || !signature_atom(checker, Span { start: first, end: last }) { return false; }
    let name = checker.type_members[first].token;
    return spells(source, name, "Object") && unshadowed_standard_type(checker, source, name) &&
           unrefined_object_receiver(checker, source, checker.declarations, expressions, owner, input);
}

fn check_standard_object_target(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                                expected: const u8[:], value: i64, actual: u8, offset: i64, argument: bool) -> bool {
    if expected.len == 0 || actual == TYPE_NEVER || (actual & TYPE_NULLISH) != 0 { return false; }
    let primitive = boxed_primitive(expected);
    if actual == TYPE_UNKNOWN {
        if expected != "Boolean" && expected != "String" && expected != "Number" &&
           expected != "Date" && expected != "RegExp" && expected != "Error" { return false; }
        let input = ungroup(checker.expressions, value);
        let node .= checker.expressions[input];
        let nested = (expected == "Error" || expected == "Date" || expected == "RegExp") &&
                     standard_object_input(checker, source, owner, input);
        let supplied = if nested { "Object" }
                       else if node.kind == ExpressionKind.Object && node.left < 0 { "{}" }
                       else { standard_assignment_source(checker, source, owner, input) };
        if supplied.len == 0 || supplied == expected { return false; }
        if nested {
            report_assignment_difference(checker, source, path, offset, supplied, expected, argument);
            checker.diagnostics.text.append("  The 'Object' type is assignable to very few other types. Did you mean to use the 'any' type instead?\n  ");
        }
        if expected == "Error" {
            return missing_library_members(checker, source, path, offset, supplied, expected, "name message", nested);
        }
        if expected == "Date" {
            // ES5 adds forty methods beyond Object. Later libraries add
            // Symbol.toPrimitive, getVarDate and toTemporalInstant.
            var total = 40;
            for flag in [LIB_WELL_KNOWN_SYMBOLS, LIB_SCRIPT_HOST, LIB_TEMPORAL_DATE] {
                if (checker.libraries & flag) != 0 { total += 1; }
            }
            return missing_library_members(checker, source, path, offset, supplied, expected,
                                           "toDateString toTimeString toLocaleDateString toLocaleTimeString", nested, total);
        }
        if expected == "RegExp" {
            var total = 8;
            if (checker.libraries & LIB_ES2015_CORE) != 0 { total += 3; }
            if (checker.libraries & LIB_WELL_KNOWN_SYMBOLS) != 0 { total += 4; }
            for flag in [LIB_REGEXP_GROUPS, LIB_SYMBOL_MATCH_ALL, LIB_REGEXP_INDICES, LIB_REGEXP_UNICODE_SETS] {
                if (checker.libraries & flag) != 0 { total += 1; }
            }
            return missing_library_members(checker, source, path, offset, supplied, expected, "exec test source global", nested, total);
        }
        if expected != "Boolean" {
            seek_diagnostic(checker, source, offset);
            missing_wrapper_members(checker, path, supplied, expected);
            return true;
        }
        report_boolean_value_mismatch(checker, source, path, offset, supplied, argument);
        return true;
    }
    if primitive_name(actual) == primitive { return false; }
    var supplied = Diagnostics {};
    append_type(supplied, actual);
    report_assignment_difference(checker, source, path, offset, supplied.text, expected, argument);
    if (actual & (actual - 1)) != 0 {
        for part in [TYPE_VOID, TYPE_STRING, TYPE_NUMBER, TYPE_BIGINT, TYPE_BOOLEAN] {
            if (actual & part) == 0 || primitive_name(part) == primitive { continue; }
            checker.diagnostics.text.append("  Type '");
            append_type(checker.diagnostics, part);
            checker.diagnostics.text.append("' is not assignable to type '");
            checker.diagnostics.text.append(expected);
            checker.diagnostics.text.append("'.\n");
            break;
        }
    }
    return true;
}

fn append_structural_source(checker: Checker&, source: const u8[:], owner: i64, input: i64, span: Span, display: Diagnostics&) -> bool {
    let expression .= checker.expressions[input];
    if expression.kind != ExpressionKind.Leaf || expression.token.kind != TokenKind.Identifier { return false; }
    if span.start >= span.end { return false; }
    let nodes = checker.type_members;
    var object = span;
    let projection = inference_projection(checker, source, nodes, span.start, span.end);
    let array = projection.kind == InferenceShapeKind.Array || projection.kind == InferenceShapeKind.ReadonlyArray;
    if array { object = Span { start: projection.start, end: projection.end }; }
    let head .= nodes[object.start];
    if head.kind != TypeSyntaxKind.Object || head.base_end != object.end || head.keyof ||
       !unrefined_object_receiver(checker, source, checker.declarations, checker.expressions, owner, input) { return false; }
    if projection.kind == InferenceShapeKind.ReadonlyArray { display.text.append("readonly "); }
    if !append_jsx_object_annotation(checker, source, checker.declarations,
                                      Span { start: object.start + 1, end: object.end }, display, 24) { return false; }
    if array { display.text.append("[]"); }
    return true;
}

fn map_entry_type(checker: Checker&, source: const u8[:], owner: i64, index: i64) -> u8 {
    let expressions = checker.expressions;
    let item = ungroup(expressions, index);
    let value .= expressions[item];
    if undefined_guard(checker, source, checker.declarations[owner], expressions, item) { return TYPE_UNDEFINED; }
    if value.kind == ExpressionKind.Unary && spells(source, value.token, "-") {
        let operand .= expressions[ungroup(expressions, value.left)];
        if operand.kind == ExpressionKind.Leaf { return literal_type(source, operand.token) & (TYPE_NUMBER | TYPE_BIGINT); }
    }
    if value.kind == ExpressionKind.TypeAssertion {
        return map_primitive_type(checker, source, Span { start: value.type_start, end: value.type_end });
    }
    return if value.kind == ExpressionKind.Leaf { literal_type(source, value.token) } else { TYPE_UNKNOWN };
}

fn map_primitive_type(checker: Checker&, source: const u8[:], span: Span) -> u8 {
    var types = TYPE_UNKNOWN;
    for index in span.start..span.end {
        let node .= checker.type_members[index];
        if node.kind != TypeSyntaxKind.Name || node.keyof || node.intersection || node.end != index + 1 { return TYPE_UNKNOWN; }
        let value = primitive_type(source, node.token);
        if value == TYPE_UNKNOWN || value == TYPE_NEVER { return TYPE_UNKNOWN; }
        types |= value;
    }
    return types;
}

fn append_collection_type(display: Diagnostics&, name: const u8[:], map: bool, keys: u8, values: u8) {
    display.text.append(name);
    display.text.push('<');
    if map {
        append_type(display, keys);
        display.text.append(", ");
    }
    append_type(display, values);
    display.text.push('>');
}

fn append_collection_callback(display: Diagnostics&, collection: const u8[:], map: bool, keys: u8, values: u8) {
    display.text.append("(callbackfn: (value: ");
    append_type(display, values);
    display.text.append(if map { ", key: " } else { ", value2: " });
    append_type(display, keys);
    display.text.append(if map { ", map: " } else { ", set: " });
    display.text.append(collection);
    display.text.append(") => void, thisArg?: any) => void");
}

fn check_collection_instance(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                             context: Span, value: i64, offset: i64, argument: bool) -> bool {
    let expressions = checker.expressions;
    let index = ungroup(expressions, value);
    let call .= expressions[index];
    if call.kind != ExpressionKind.Call || !call.construct || call.spread_arguments { return false; }
    let target = standard_collection_annotation(checker, source, context);
    let map = target.kind == CollectionKind.Map;
    if !map && target.kind != CollectionKind.Set { return false; }
    let name = if map { "Map" } else { "Set" };
    if !standard_static_receiver(checker, source, checker.declarations, expressions, owner, call.left, name) { return false; }
    let key = map_primitive_type(checker, source, target.key);
    let element = map_primitive_type(checker, source, target.value);
    if key == TYPE_UNKNOWN || element == TYPE_UNKNOWN { return false; }
    var keys = TYPE_UNKNOWN;
    var values = TYPE_UNKNOWN;
    if call.type_arguments > 0 {
        if call.type_arguments != (if map { 2 } else { 1 }) { return false; }
        let args = collection_arguments(checker, target.kind, call.type_start, call.type_end);
        keys = map_primitive_type(checker, source, args.key);
        values = map_primitive_type(checker, source, args.value);
    } else if call.alternate == 1 && expressions[call.right].left >= 0 {
        if map {
            keys, values = map_entry_types(checker, source, owner, expressions[call.right].left);
        } else {
            let _, inferred = inferred_set_element(checker, source, expressions, owner, index, 9223372036854775807, false);
            keys = inferred;
            values = inferred;
        }
    }
    if keys == TYPE_UNKNOWN || values == TYPE_UNKNOWN || values == TYPE_NEVER { return false; }
    let wrong_key = map && !assignable(keys, key, checker.strict_null_checks);
    let wrong_value = !assignable(values, element, checker.strict_null_checks);
    if !wrong_key && !wrong_value { return false; }
    let token = checker.type_members[context.start].token;
    let expected = source[token.start..token.end];
    var from = Diagnostics {};
    var to = Diagnostics {};
    append_collection_type(from, name, map, keys, values);
    append_collection_type(to, expected, map, key, element);
    report_assignment_difference(checker, source, path, offset, from.text, to.text, argument);
    // A readonly target compares structurally through forEach, whose callback
    // takes the value first. Matching generic declarations compare keys first.
    let structural = expected != name;
    let compare_key = wrong_key && (!structural || !wrong_value);
    if structural {
        checker.diagnostics.text.append("  Types of property 'forEach' are incompatible.\n    Type '");
        append_collection_callback(checker.diagnostics, from.text, map, keys, values);
        checker.diagnostics.text.append("' is not assignable to type '");
        append_collection_callback(checker.diagnostics, to.text, map, key, element);
        checker.diagnostics.text.append("'.\n      Types of parameters 'callbackfn' and 'callbackfn' are incompatible.\n");
        checker.diagnostics.text.append(if compare_key { "        Types of parameters 'key' and 'key' are incompatible.\n" }
                                        else { "        Types of parameters 'value' and 'value' are incompatible.\n" });
    }
    let actual = if compare_key { keys } else { values };
    let wanted = if compare_key { key } else { element };
    let indent = if structural { "          " } else { "  " };
    checker.diagnostics.text.append(indent);
    checker.diagnostics.text.append("Type '");
    append_type(checker.diagnostics, actual);
    checker.diagnostics.text.append("' is not assignable to type '");
    append_type(checker.diagnostics, wanted);
    checker.diagnostics.text.append("'.\n");
    append_union_mismatch(checker.diagnostics, actual, wanted, false, "", indent);
    return true;
}

fn map_candidate_order(types: u8) -> i64 {
    if types == TYPE_UNDEFINED { return 0; }
    if types == TYPE_NULL { return 1; }
    if types == TYPE_STRING { return 2; }
    if types == TYPE_NUMBER { return 3; }
    if types == TYPE_BIGINT { return 4; }
    return 5;
}

fn include_map_candidate(candidate: u8, order: i64, inferred: u8&, first: i64&) {
    let current = inferred & ~TYPE_NULLISH;
    let base = candidate & ~TYPE_NULLISH;
    inferred |= candidate & TYPE_NULLISH;
    if base == 0 { return; }
    if base == current { first = min(first, order); return; }
    if (base & current) == current || ((base & current) != base && order < first) {
        inferred = (inferred & TYPE_NULLISH) | base;
        first = order;
    }
}

// Inference visits the union of entry tuples in key order, then value order.
// Each column keeps its first widened primitive plus nullish constituents.
fn map_entry_types(checker: Checker&, source: const u8[:], owner: i64, input: i64) -> u8, u8 {
    let expressions = checker.expressions;
    let array .= expressions[ungroup(expressions, input)];
    if array.kind != ExpressionKind.Array { return TYPE_UNKNOWN, TYPE_UNKNOWN; }
    var entry = array.left;
    var keys = TYPE_UNKNOWN;
    var values = TYPE_UNKNOWN;
    var first_key = 100;
    var first_value = 100;
    while entry >= 0 {
        let member .= expressions[entry];
        if member.left < 0 || spells(source, member.token, "...") { return TYPE_UNKNOWN, TYPE_UNKNOWN; }
        let pair .= expressions[ungroup(expressions, member.left)];
        if pair.kind != ExpressionKind.Array || pair.left < 0 { return TYPE_UNKNOWN, TYPE_UNKNOWN; }
        let key .= expressions[pair.left];
        if key.left < 0 || key.right < 0 || spells(source, key.token, "...") { return TYPE_UNKNOWN, TYPE_UNKNOWN; }
        let value .= expressions[key.right];
        if value.left < 0 || value.right >= 0 || spells(source, value.token, "...") { return TYPE_UNKNOWN, TYPE_UNKNOWN; }
        let a = map_entry_type(checker, source, owner, key.left);
        let b = map_entry_type(checker, source, owner, value.left);
        if a == TYPE_UNKNOWN || b == TYPE_UNKNOWN { return TYPE_UNKNOWN, TYPE_UNKNOWN; }
        let order = map_candidate_order(a) * 6 + map_candidate_order(b);
        include_map_candidate(a, order, keys, first_key);
        include_map_candidate(b, order, values, first_value);
        entry = member.right;
    }
    return keys, values;
}

fn check_map_entries(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64, call: const Expression&) {
    let expressions = checker.expressions;
    let input = expressions[call.right].left;
    if input < 0 || !standard_static_receiver(checker, source, checker.declarations, expressions, owner, call.left, "Map") { return; }
    var keys, values = map_entry_types(checker, source, owner, input);
    if keys == TYPE_UNKNOWN { return; }
    if call.type_arguments == 2 {
        let key = explicit_call_type_argument(checker.type_members, call, 0);
        let value = explicit_call_type_argument(checker.type_members, call, 1);
        keys = map_primitive_type(checker, source, key);
        values = map_primitive_type(checker, source, value);
    } else if call.type_arguments > 0 { return; }
    var entry = expressions[ungroup(expressions, input)].left;
    while entry >= 0 {
        let pair .= expressions[ungroup(expressions, expressions[entry].left)];
        var item = pair.left;
        while item >= 0 {
            let field .= expressions[item];
            let actual = map_entry_type(checker, source, owner, field.left);
            let expected = if item == pair.left { keys } else { values };
            if expected != TYPE_UNKNOWN && !assignable(actual, expected, checker.strict_null_checks) {
                let base = expected & ~TYPE_NULLISH;
                let item_value .= expressions[ungroup(expressions, field.left)];
                let start = if item_value.kind == ExpressionKind.TypeAssertion && item_value.left >= 0 &&
                               expressions[item_value.left].token.start < item_value.token.start { item_value.left } else { field.left };
                report_overload_mismatch(checker, source, path, OverloadMismatch {
                    offset: expression_start(expressions, start), actual: actual,
                    expected: if base != 0 && base != TYPE_BOOLEAN { base } else { expected }, nested: true,
                });
            }
            item = field.right;
        }
        entry = expressions[entry].right;
    }
}

fn resolved_promise_input(checker: Checker&, source: const u8[:], owner: i64, input: i64) -> i64 {
    let expressions = checker.expressions;
    var index = input;
    while index >= 0 {
        let node .= expressions[ungroup(expressions, index)];
        if node.kind != ExpressionKind.Call || node.construct || node.spread_arguments || node.type_arguments != 0 ||
           node.alternate != 1 || node.right < 0 { break; }
        let callee .= expressions[ungroup(expressions, node.left)];
        if callee.kind != ExpressionKind.Property || !spells(source, callee.token, "resolve") ||
           !standard_static_receiver(checker, source, checker.declarations, expressions, owner, callee.left, "Promise") { break; }
        index = expressions[node.right].left;
    }
    return index;
}

// An explicit await distributes over a union. When a generic call preserves
// the caller's T in one branch, the other branch can still fail the return
// check. Keep the whole union in the diagnostic for the open target.
fn check_awaited_union_return(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                             result: Span, input: i64, offset: i64) -> bool {
    let target = assignment_type_parameter(checker, source, result.start, result.end);
    if target < 0 { return false; }
    let expressions = checker.expressions;
    var index = ungroup(expressions, input);
    if expressions[index].kind == ExpressionKind.Leaf {
        let local = local_reference(checker, index);
        if local < 0 || flow_at(checker, local, index).value >= 0 { return false; }
        let state .= checker.local_states[local];
        if state.immediate_write >= 0 || state.deferred_write || !runs_in_current_flow(checker, state.function_expression) { return false; }
        let binding .= checker.locals[local];
        if binding.type_start != binding.type_end || binding.binding_source >= 0 || binding.initializer < 0 { return false; }
        index = ungroup(expressions, binding.initializer);
    }
    let awaited .= expressions[index];
    if awaited.kind != ExpressionKind.Unary || !spells(source, awaited.token, "await") { return false; }
    let call .= expressions[ungroup(expressions, awaited.left)];
    if call.kind != ExpressionKind.Call || call.construct || call.optional || call.type_arguments != 0 ||
       call.spread_arguments || call.alternate != 1 || call.right < 0 { return false; }
    let argument = ungroup(expressions, expressions[call.right].left);
    if expressions[argument].kind != ExpressionKind.Leaf { return false; }
    let start, end, _ = expression_annotation(checker, source, checker.declarations, expressions, owner, argument);
    if assignment_type_parameter(checker, source, start, end) != target { return false; }
    let binding = module_value_reference(checker, source, expressions, owner, call.left);
    if binding < 0 || checker.values[binding].first_overload >= 0 { return false; }
    let function .= checker.declarations[binding];
    if !function.function_declaration || function.generic_count != 1 || function.generic_start + 1 != function.generic_end ||
       function.parameter_start + 1 != function.parameter_end || function.rest_parameter { return false; }
    let formal .= checker.parameters[function.parameter_start];
    let nodes = checker.type_members;
    let generic = Span { start: function.generic_start, end: function.generic_end };
    if type_parameter_index(source, nodes, generic, Span { start: formal.type_start, end: formal.type_end }) != 0 { return false; }
    let union = awaited_return_annotation(checker, source, Span { start: function.type_start, end: function.type_end });
    if union.start + 2 != union.end || nodes[union.start].end != union.start + 1 ||
       nodes[union.start].intersection || nodes[union.start + 1].intersection { return false; }
    let left = Span { start: union.start, end: union.start + 1 };
    let right = Span { start: left.end, end: union.end };
    let first = type_parameter_index(source, nodes, generic, left) == 0;
    if first == (type_parameter_index(source, nodes, generic, right) == 0) { return false; }
    let other = if first { right } else { left };
    if !signature_atom(checker, other) { return false; }
    let token = nodes[other.start].token;
    let types = primitive_type(source, token);
    let nullish = (types & TYPE_NULLISH) != 0;
    if types == TYPE_NEVER || types == TYPE_VOID || (nullish && !checker.strict_null_checks) { return false; }
    if types == TYPE_UNKNOWN {
        let record = simple_interface_record(checker, source, binding, other);
        if record.interface_index < 0 || record.fields.start >= record.fields.end ||
           contains(checker.augmentation_heads, checker.declaration_base + record.interface_index) { return false; }
        var at = record.fields.start;
        while at < record.fields.end {
            let field .= nodes[at];
            if field.kind != TypeSyntaxKind.ObjectProperty || object_member_name(source, field.token) == "then" { return false; }
            at = field.end;
        }
    }
    let constraint, _, known = assignment_constraint(checker, source, target, -1);
    if !known || (constraint.len > 0 && constraint != "number" && constraint != "string" && constraint != "boolean") { return false; }
    let open = constraint.len == 0;
    let other_first = !nullish && (open || types != TYPE_UNKNOWN);
    var display = Diagnostics {};
    if other_first { append_token(source, token, display.text); display.text.append(" | "); }
    if open { display.text.append("Awaited<"); }
    append_token(source, nodes[target].token, display.text);
    if open { display.text.push('>'); }
    if !other_first { display.text.append(" | "); append_token(source, token, display.text); }
    let alternative = source[token.start..token.end];
    if !compare_parameter_source(checker, source, path, target, result.start, offset, display.text, alternative) { return false; }
    if alternative == constraint {
        let parameter = nodes[target].token;
        let name = source[parameter.start..parameter.end];
        checker.diagnostics.text.append("    Type '");
        checker.diagnostics.text.append(alternative);
        checker.diagnostics.text.append("' is not assignable to type '");
        checker.diagnostics.text.append(name);
        checker.diagnostics.text.append("'.\n    ");
        append_parameter_mismatch(checker.diagnostics, alternative, name, constraint);
    }
    return true;
}

fn returned_assignment_input(checker: Checker&, source: const u8[:], owner: i64, input: i64, async_function: bool) -> i64 {
    if !async_function || input < 0 { return input; }
    let value = resolved_promise_input(checker, source, owner, input);
    if value < 0 { return -1; }
    let promise, _ = promise_callback_receiver(checker, source, checker.declarations, checker.expressions, owner, value);
    return if promise { -1 } else { value };
}

fn library_instance_input(checker: Checker&, source: const u8[:], owner: i64, input: i64, annotation: Span) -> i64, u8 {
    if annotation.start < annotation.end { return -1, TYPE_UNKNOWN; }
    let expressions = checker.expressions;
    var index = input;
    if expressions[index].kind == ExpressionKind.Leaf {
        index = prior_const_initializer(checker, source, expressions, owner, index, expressions[index].token.start);
        if index < 0 { return -1, TYPE_UNKNOWN; }
    }
    let call .= expressions[index];
    if call.kind != ExpressionKind.Call || call.spread_arguments { return -1, TYPE_UNKNOWN; }
    if call.type_arguments == 0 {
        let callee .= expressions[ungroup(expressions, call.left)];
        if !call.construct && callee.kind == ExpressionKind.Property &&
           (spells(source, callee.token, "resolve") || spells(source, callee.token, "reject")) {
            let _, types = promise_callback_receiver(checker, source, checker.declarations, expressions, owner, index);
            return index, types;
        }
        if call.construct && spells(source, callee.token, "Set") {
            let _, types = inferred_set_element(checker, source, expressions, owner, index, source.len, false);
            return index, types;
        }
    }
    return index, TYPE_UNKNOWN;
}

fn resolved_argument_name(checker: Checker&, source: const u8[:], owner: i64, index: i64, types: u8) -> const u8[:] {
    let expressions = checker.expressions;
    if index < 0 || expressions[index].construct || types != TYPE_UNKNOWN { return ""; }
    let resolved = resolved_promise_input(checker, source, owner, index);
    if resolved < 0 || resolved == index { return ""; }
    let arg = ungroup(expressions, resolved);
    if expressions[arg].construct { return standard_assignment_source(checker, source, owner, arg); }
    let token = expressions[arg].token;
    if expressions[arg].kind != ExpressionKind.Leaf || token.kind != TokenKind.Identifier { return ""; }
    let start, end, _ = expression_annotation(checker, source, checker.declarations, expressions, owner, arg);
    if start < end {
        if !signature_atom(checker, Span { start: start, end: end }) { return ""; }
        let name = checker.type_members[start].token;
        return source[name.start..name.end];
    }
    let key = source[token.start..token.end];
    if local_reference(checker, arg) >= 0 || contains(checker.symbols, key) || contains(checker.imports, key) ||
       standard_value(checker.libraries, key) || global_binding(checker, key).has_value ||
       arrow_parameter(checker, source, expressions, owner, key) >= 0 ||
       find_parameter(checker, source, checker.declarations[owner], key) >= 0 { return ""; }
    return "any";
}

fn append_library_instance(checker: Checker&, source: const u8[:], owner: i64, index: i64, annotation: Span,
                           types: u8, resolved_name: const u8[:], display: Diagnostics&) -> bool {
    let expressions = checker.expressions;
    if annotation.start < annotation.end {
        let head .= checker.type_members[annotation.start];
        if head.kind != TypeSyntaxKind.Generic || head.end != annotation.end || head.base_end != head.end || head.keyof { return false; }
        let name = source[head.token.start..head.token.end];
        if (name != "Map" && name != "Set" && name != "WeakMap" && name != "WeakSet" && name != "Promise") ||
           !standard_type(checker.libraries, name) || contains(checker.imports, name) || contains(checker.aliases, name) ||
           local_type_alias(checker, name, head.token.start) >= 0 { return false; }
        return append_jsx_prop_annotation(checker, source, checker.declarations, annotation, false, display);
    }
    if index < 0 { return false; }
    let call .= expressions[index];
    let callee .= expressions[ungroup(expressions, call.left)];
    let method = source[callee.token.start..callee.token.end];
    let name = if call.construct { method } else { "Promise" };
    if call.construct {
        if (name != "Map" && name != "Set" && name != "WeakMap" && name != "WeakSet" && name != "Promise") ||
           !standard_static_receiver(checker, source, checker.declarations, expressions, owner, call.left, name) { return false; }
    } else if callee.kind != ExpressionKind.Property || (method != "resolve" && method != "reject") ||
              !standard_static_receiver(checker, source, checker.declarations, expressions, owner, callee.left, "Promise") { return false; }
    display.text.append(name);
    display.text.push('<');
    if call.type_arguments > 0 {
        if call.type_arguments != (if name == "Map" || name == "WeakMap" { 2 } else { 1 }) { return false; }
        for ordinal in call.type_arguments {
            if ordinal != 0 { display.text.append(", "); }
            let arg = explicit_call_type_argument(checker.type_members, call, ordinal);
            if !append_signature_atom(checker, source, arg, display) &&
               !append_jsx_prop_annotation(checker, source, checker.declarations, arg, false, display) { return false; }
        }
    } else if !call.construct {
        let resolved = resolved_promise_input(checker, source, owner, index);
        let arg = if resolved >= 0 && resolved != index { ungroup(expressions, resolved) } else { -1 };
        if arg >= 0 && method == "resolve" && expressions[arg].kind == ExpressionKind.ConstAssertion {
            if !append_assignment_literal(source, expressions[expressions[arg].left].token, display) { return false; }
        } else if types != TYPE_UNKNOWN { append_type(display, types); }
        else if arg < 0 { return false; }
        else if resolved_name.len > 0 { display.text.append(resolved_name); }
        else if !append_collection_source(checker, source, arg, display) { return false; }
    } else if name == "Promise" { display.text.append("unknown"); }
    else if call.right < 0 {
        if name == "Map" { display.text.append("any, any"); }
        else if name == "WeakMap" { display.text.append("WeakKey, any"); }
        else if name == "WeakSet" { display.text.append("WeakKey"); }
        else { display.text.append("unknown"); }
    } else {
        if expressions[call.right].left < 0 { return false; }
        let arg .= expressions[ungroup(expressions, expressions[call.right].left)];
        let empty = arg.kind == ExpressionKind.Array && arg.left < 0;
        let absent = arg.kind == ExpressionKind.Leaf && (spells(source, arg.token, "null") ||
            undefined_guard(checker, source, checker.declarations[owner], expressions, ungroup(expressions, expressions[call.right].left)));
        if name == "Set" || name == "WeakSet" {
            if empty { display.text.append(if checker.strict_null_checks { "never" } else { "any" }); }
            else if absent { display.text.append(if name == "Set" { "unknown" } else { "WeakKey" }); }
            else if types != TYPE_UNKNOWN { append_type(display, types); }
            else { return false; }
        } else if name == "WeakMap" && (empty || absent) { display.text.append("WeakKey, any"); }
        else if name == "Map" && (absent || empty) { display.text.append("unknown, unknown"); }
        else if name == "Map" {
            let keys, values = map_entry_types(checker, source, owner, expressions[call.right].left);
            if keys == TYPE_UNKNOWN { return false; }
            append_type(display, keys);
            display.text.append(", ");
            append_type(display, values);
        } else { return false; }
    }
    display.text.push('>');
    return true;
}

fn dom_assignment_name(checker: Checker&, source: const u8[:], annotation: Span) -> const u8[:] {
    if (checker.libraries & LIB_DOM) == 0 || annotation.start + 1 != annotation.end { return ""; }
    let item .= checker.type_members[annotation.start];
    if item.kind != TypeSyntaxKind.Name || item.keyof || item.end != annotation.end { return ""; }
    let name = source[item.token.start..item.token.end];
    // Requiring the value binding excludes string aliases such as RequestMode.
    if !dom_contains_name(name, true) || !dom_contains_name(name, false) ||
       !unshadowed_standard_type(checker, source, item.token) { return ""; }
    // Legacy aliases in lib.dom.d.ts are displayed as the underlying interface.
    if name == "SVGMatrix" || name == "WebKitCSSMatrix" { return "DOMMatrix"; }
    if name == "SVGPoint" { return "DOMPoint"; }
    if name == "SVGRect" { return "DOMRect"; }
    if name == "webkitURL" { return "URL"; }
    return name;
}

fn queried_record_binding(checker: Checker&, source: const u8[:], owner: i64, at: i64) -> i64 {
    let nodes = checker.type_members;
    var query = at;
    if nodes[at].kind == TypeSyntaxKind.Name {
        let alias = local_record_declaration(checker, source, Span { start: at, end: at + 1 }, owner);
        if alias < 0 { return -1; }
        let decl .= checker.declarations[alias];
        if !decl.alias || decl.generic_count != 0 || decl.type_start + 1 != decl.type_end { return -1; }
        query = decl.type_start;
    }
    let item .= nodes[query];
    if item.kind != TypeSyntaxKind.Query || item.keyof || item.base_end != query + 1 || item.arguments != 0 { return -1; }
    let binding = get(checker.symbols, object_member_name(source, item.token));
    if binding == null { return -1; }
    return binding;
}

// A query can refer back to the very union being displayed. Elide only
// constituents on the current expansion path, so siblings remain visible.
recursive fn append_queried_records(checker: Checker&, source: const u8[:], origin: i64,
                                    active: u64, display: Diagnostics&) -> i64 {
    let nodes = checker.type_members;
    let decl .= checker.declarations[origin];
    var at = decl.type_start;
    var ordinal = 0;
    var first_end = -1;
    while at < decl.type_end {
        let part .= nodes[at];
        if ordinal >= 64 || display.text.len > 160 || part.kind != TypeSyntaxKind.Object ||
           part.intersection || part.keyof || part.base_end != part.end || part.end <= at + 1 { return -1; }
        let bit = (1 as u64) << ordinal;
        if ordinal > 0 { display.text.append(" | "); }
        if (active & bit) != 0 { display.text.append("..."); }
        else {
            display.text.append("{ ");
            var field = at + 1;
            while field < part.end {
                let entry .= nodes[field];
                let value = field + 1;
                if entry.kind != TypeSyntaxKind.ObjectProperty || entry.token.kind != TokenKind.Identifier ||
                   entry.optional || entry.readonly_property || entry.end <= value || entry.end > part.end ||
                   nodes[value].keyof || nodes[value].base_end != value + 1 { return -1; }
                display.text.append(object_member_name(source, entry.token));
                display.text.append(": ");
                let kind = primitive_type(source, nodes[value].token);
                if nodes[value].kind == TypeSyntaxKind.Name && entry.end == value + 1 &&
                   (kind == TYPE_STRING || kind == TYPE_BOOLEAN || kind == TYPE_NUMBER || kind == TYPE_BIGINT) {
                    display.text.append(primitive_name(kind));
                } else {
                    if queried_record_binding(checker, source, origin, value) != origin { return -1; }
                    let array = entry.end == value + 2 && nodes[value+1].kind == TypeSyntaxKind.ArraySuffix;
                    let nullable = entry.end == value + 2 && nodes[value].end == value + 1 &&
                                   !nodes[value+1].intersection && spells(source, nodes[value+1].token, "null");
                    if entry.end != value + 1 && !array && !nullable { return -1; }
                    let group = array && nodes[decl.type_start].end < decl.type_end;
                    if group { display.text.push('('); }
                    if append_queried_records(checker, source, origin, active | bit, display) < 0 { return -1; }
                    if group { display.text.push(')'); }
                    if array { display.text.append("[]"); }
                    if nullable && checker.strict_null_checks { display.text.append(" | null"); }
                }
                display.text.append("; ");
                field = entry.end;
            }
            display.text.push('}');
        }
        if ordinal == 0 { first_end = display.text.len; }
        ordinal += 1;
        at = part.end;
    }
    return first_end;
}

fn check_queried_record_source(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                               input: i64, offset: i64, span: Span, types: u8, argument: bool) -> bool {
    if span.start < 0 || span.start >= span.end || checker.declarations[owner].function_declaration ||
       checker.arrow_scopes.len > 0 || checker.namespace_declarations.count > 0 { return false; }
    let nodes = checker.type_members;
    let direct = nodes[span.start].kind == TypeSyntaxKind.Object;
    if !direct && (span.start + 1 != span.end || nodes[span.start].keyof) { return false; }
    let binding = assignment_origin(checker, source, owner, input);
    if binding < 0 || !checker.declarations[binding].ambient ||
       !unrefined_object_receiver(checker, source, checker.declarations, checker.expressions, owner, input) { return false; }
    let origin = if direct { binding } else { queried_record_binding(checker, source, binding, span.start) };
    if origin < 0 { return false; }
    let decl .= checker.declarations[origin];
    if !decl.ambient || decl.type_start >= decl.type_end || nodes[decl.type_start].kind != TypeSyntaxKind.Object { return false; }
    var display = Diagnostics {};
    let first = append_queried_records(checker, source, origin, 0, display);
    if first < 0 { return false; }
    var expected = Diagnostics {};
    append_type(expected, types);
    report_assignment_difference(checker, source, path, offset, display.text, expected.text, argument);
    if first < display.text.len {
        checker.diagnostics.text.append("  Type '");
        checker.diagnostics.text.append(display.text[..first]);
        checker.diagnostics.text.append("' is not assignable to type '");
        checker.diagnostics.text.append(expected.text);
        checker.diagnostics.text.append("'.\n");
    }
    return true;
}

fn check_nonprimitive_source(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                             value: i64, offset: i64, target: Span, inferred: u8, argument: bool, optional: bool = false) -> bool {
    var types = inferred;
    var symbol = false;
    if target.start == target.end {
        if inferred == TYPE_UNKNOWN { return false; }
    } else {
        for index in target.start..target.end {
            let part .= checker.type_members[index];
            if part.kind != TypeSyntaxKind.Name || part.keyof || part.intersection || part.end != index + 1 { return false; }
            let kind = primitive_type(source, part.token);
            if kind == TYPE_UNKNOWN {
                if target.end == target.start + 1 && spells(source, part.token, "symbol") { symbol = true; continue; }
                if target.end != target.start + 1 || literal_type(source, part.token) == TYPE_UNKNOWN { return false; }
            } else { types |= kind; }
        }
    }
    let input = ungroup(checker.expressions, value);
    if argument && types != TYPE_UNKNOWN && checker.expressions[input].kind == ExpressionKind.Leaf {
        let local = local_reference(checker, input);
        if local >= 0 && checker.locals[local].parameter_binding && checker.local_states[local].annotation_unknown &&
           unknown_binding_type(checker, source, checker.declarations, checker.expressions, owner, input) == UnknownBindingType.Unknown {
            var expected = Diagnostics {};
            append_type(expected, if optional && checker.strict_null_checks { types | TYPE_UNDEFINED } else { types });
            report_assignment_difference(checker, source, path, offset, "unknown", expected.text, true);
            return true;
        }
    }
    let object = declared_object_source(checker, source, owner, input);
    var annotation = Span { start: 0, end: 0 };
    var standard = assignment_source_annotation(checker, source, owner, input, annotation);
    let expression .= checker.expressions[input];
    if standard.len == 0 && !object && owner >= 0 && !optional && expression.kind == ExpressionKind.Leaf &&
       expression.token.kind == TokenKind.Identifier && types != TYPE_UNKNOWN &&
       (types & ~(TYPE_STRING | TYPE_NUMBER | TYPE_BOOLEAN | TYPE_BIGINT)) == 0 &&
       check_queried_record_source(checker, source, path, owner, input, offset, annotation, types, argument) { return true; }
    var named = source[..0];
    if standard.len == 0 && owner >= 0 &&
       (types == TYPE_STRING || types == TYPE_BOOLEAN || types == TYPE_NUMBER || types == TYPE_BIGINT) &&
       (expression.kind == ExpressionKind.Leaf || expression.kind == ExpressionKind.Property) {
        standard = dom_assignment_name(checker, source, annotation);
        if standard.len > 0 && narrowed_member_mask(checker, source, checker.expressions, owner, input, TYPE_ALL, true) == types {
            return false;
        }
    }
    if standard.len == 0 && !argument && target.start == target.end &&
       (types == TYPE_STRING || types == TYPE_BOOLEAN || types == TYPE_NUMBER) &&
       expression.kind == ExpressionKind.Leaf && signature_atom(checker, annotation) {
        let binding = assignment_origin(checker, source, owner, input);
        let origin = local_record_declaration(checker, source, annotation, owner);
        if origin >= 0 && checker.declarations[origin].interface_type && checker.declarations[origin].generic_count == 0 &&
           direct_record_assignment(checker, source, owner, binding, expression.token.start) &&
           unrefined_object_receiver(checker, source, checker.declarations, checker.expressions, owner, input) {
            named = object_member_name(source, checker.declarations[origin].name);
            standard = augmented_wrapper(checker, source, origin);
        }
    }
    let instance, element = library_instance_input(checker, source, owner, input, annotation);
    let resolved_name = resolved_argument_name(checker, source, owner, instance, element);
    var supplied = Diagnostics {};
    if standard.len > 0 { supplied.text.append(standard); }
    else if named.len > 0 { supplied.text.append(named); }
    else if expression.kind == ExpressionKind.Leaf && expression.token.kind == TokenKind.RegExp {
        supplied.text.append("RegExp");
    } else if expression.kind == ExpressionKind.Class {
        supplied.text.append("typeof ");
        supplied.text.append(static_constructor_name(checker, source, owner, checker.local_classes[expression.alternate]));
    }
    else if object { supplied.text.append("object"); }
    else if json_reviver_context(checker, source, owner, input) {
        supplied.text.append(if checker.strict_null_checks { "{ source?: string | undefined; }" } else { "{ source?: string; }" });
    }
    else if !append_collection_source(checker, source, input, supplied) {
        supplied.text.clear();
        if !append_structural_source(checker, source, owner, input, annotation, supplied) {
            supplied.text.clear();
            if checker.declared_context_scopes > 0 && owner >= 0 && expression.kind == ExpressionKind.Leaf &&
               expression.token.kind == TokenKind.Identifier && local_reference(checker, input) < 0 &&
               (types == TYPE_NUMBER || types == TYPE_STRING || types == TYPE_BOOLEAN) &&
               unrefined_object_receiver(checker, source, checker.declarations, checker.expressions, owner, input) {
                let formal = arrow_parameter(checker, source, checker.expressions, owner, object_member_name(source, expression.token));
                if formal >= 0 && checker.expressions[formal].binding < 0 {
                    let view = resolve_declared_type(checker, declared_callback_type(checker, formal));
                    if !append_bound_callback_shape(checker, source, view, supplied) { supplied.text.clear(); }
                }
            }
            if supplied.text.len == 0 &&
               !append_library_instance(checker, source, owner, instance, annotation, element, resolved_name, supplied) { return false; }
        }
    }
    var expected = Diagnostics {};
    if symbol { expected.text.append("symbol"); }
    else if types != TYPE_UNKNOWN {
        let defined = types & ~TYPE_NULLISH;
        if argument {
            if optional && checker.strict_null_checks { types |= TYPE_UNDEFINED; }
            types = argument_target(TYPE_UNKNOWN, types);
        } else if standard.len > 0 && defined != 0 && (defined & (defined - 1)) == 0 { types = defined; }
        append_type(expected, types);
    }
    else if !append_assignment_literal(source, checker.type_members[target.start].token, expected) { return false; }
    report_assignment_difference(checker, source, path, offset, supplied.text, expected.text, argument);
    append_wrapper_mismatch(checker.diagnostics, standard, expected.text, "  ");
    if standard == "NodeFilter" {
        checker.diagnostics.text.append("  Type '(node: Node) => number' is not assignable to type '");
        checker.diagnostics.text.append(expected.text);
        checker.diagnostics.text.append("'.\n");
    }
    return true;
}

fn undefined_query_target(checker: Checker&, source: const u8[:], first: i64) -> bool {
    let head = checker.type_members[first];
    return head.kind == TypeSyntaxKind.Query && head.end == first + 1 && !head.keyof &&
           spells(source, head.token, "undefined") &&
           resolve_type_query(checker, source, checker.declarations, checker.type_members, head, first + 1) == TYPE_UNDEFINED;
}

fn check_void_input(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                    value: i64, offset: i64, target: u8) -> bool {
    if owner < 0 || (target != TYPE_VOID && target != TYPE_UNDEFINED) { return false; }
    let expressions = checker.expressions;
    let index = ungroup(expressions, value);
    let node .= expressions[index];
    if check_class_primitive_target(checker, source, path, owner, index, target, offset) { return true; }
    var start = 0;
    var end = 0;
    if node.kind == ExpressionKind.Leaf && node.token.kind == TokenKind.Identifier {
        let first, last, _ = expression_annotation(checker, source, checker.declarations, expressions, owner, index);
        start = first;
        end = last;
    }
    var supplied = Diagnostics {};
    if node.kind == ExpressionKind.Object {
        if !append_closed_index_object(checker, source, expressions, index, false, supplied, 8, owner, "", true) {
            return false;
        }
    } else if node.kind == ExpressionKind.Array && node.left < 0 && checker.strict_null_checks {
        supplied.text.append("never[]");
    } else if node.kind == ExpressionKind.Leaf && node.token.kind == TokenKind.Identifier {
        if start < end {
            let origin, _ = class_annotation_origin(checker, source, start, end);
            if start + 1 != end || origin < 0 || !checker.all_declarations[origin].interface_type ||
               !unrefined_object_receiver(checker, source, checker.declarations, expressions, owner, index) { return false; }
            append_token(source, checker.type_members[start].token, supplied.text);
        } else if enum_value_origin(checker, source, expressions, owner, index) >= 0 {
            supplied.text.append("typeof ");
            append_token(source, node.token, supplied.text);
        } else {
            let space = local_namespace_receiver(checker, source, checker.declarations[owner], expressions, owner, index);
            if space < 0 || !instantiated_namespace(checker, source, space) { return false; }
            supplied.text.append("typeof ");
            append_token(source, node.token, supplied.text);
        }
    } else { return false; }
    report_assignment_difference(checker, source, path, offset, supplied.text, primitive_name(target), false);
    return true;
}

// Object's built-in methods are structural requirements. A declaration can
// hide one of them even when all of its other members are unrelated.
fn object_string_method(checker: Checker&, source: const u8[:], owner: i64, span: Span, name: const u8[:],
                        reverse: bool) -> u8 {
    let class, array, _ = assignment_class(checker, source, span);
    if class >= 0 && !array {
        let method = single_instance_method(checker, source, class, name);
        if method < 0 || (reverse && checker.all_declarations[class].class_member_count != 1) { return TYPE_UNKNOWN; }
        let result, callable = class_contract_type(checker, source, method);
        return if callable { result } else { TYPE_UNKNOWN };
    }
    let record = annotated_record(checker, source, owner, span.start, span.end);
    let field = single_record_method(checker, source, record, name);
    if field < 0 || checker.type_members[field].optional { return TYPE_UNKNOWN; }
    let end = checker.type_members[field].end;
    if reverse && (field != record.fields.start || end != record.fields.end) { return TYPE_UNKNOWN; }
    let signature, construct, _ = assignment_signature(checker, source, Span { start: field + 1, end: end });
    let result = signature.returns;
    if construct || signature.generic_count != 0 || signature.parameters.start < signature.parameters.end ||
       result.start >= result.end { return TYPE_UNKNOWN; }
    return ambient_primitive_type(source, checker.type_members, result.start, result.end);
}

fn check_object_methods(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                        target: Span, value: i64, offset: i64, argument: bool) -> bool {
    let nodes = checker.type_members;
    let head .= nodes[target.start];
    if head.kind != TypeSyntaxKind.Name || head.keyof || head.end != target.end { return false; }
    let reverse = !spells(source, head.token, "Object");
    let expressions = checker.expressions;
    let input = ungroup(expressions, value);
    let direct = expressions[input].kind == ExpressionKind.Object;
    if !direct && expressions[input].kind != ExpressionKind.Leaf { return false; }
    if reverse && (direct || !contains(checker.aliases, source[head.token.start..head.token.end])) { return false; }
    let first, last, _ = expression_annotation(checker, source, checker.declarations, expressions, owner, input);
    if reverse && (first + 1 != last || nodes[first].kind != TypeSyntaxKind.Name ||
                   !spells(source, nodes[first].token, "Object")) { return false; }
    if !unshadowed_standard_type(checker, source, if reverse { nodes[first].token } else { head.token }) { return false; }
    let span = if reverse { target } else { Span { start: first, end: last } };
    var result = TYPE_UNKNOWN;
    var name = "toString";
    var callable = true;
    var display = Diagnostics {};
    if span.start < span.end {
        if span.start + 1 != span.end || nodes[span.start].kind != TypeSyntaxKind.Name { return false; }
        result = object_string_method(checker, source, owner, span, name, reverse);
        if result == TYPE_UNKNOWN { return false; }
        append_token(source, nodes[span.start].token, display.text);
    } else {
        let init = if direct { input } else {
            prior_variable_initializer(checker, source, expressions, owner, input, expressions[input].token.start, true, false, false, true)
        };
        if init < 0 || expressions[init].kind != ExpressionKind.Object || expressions[init].left < 0 { return false; }
        let field .= expressions[expressions[init].left];
        if field.right >= 0 || field.alternate >= 0 || field.left < 0 { return false; }
        let key = object_member_name(source, field.token);
        if key == "toLocaleString" { name = "toLocaleString"; }
        else if key == "valueOf" { name = "valueOf"; }
        else if key != "toString" { return false; }
        let item .= expressions[ungroup(expressions, field.left)];
        if item.kind == ExpressionKind.Arrow && item.right < 0 && !item.async_function &&
           item.type_start == item.type_end && item.generic_start == item.generic_end {
            if direct || name == "valueOf" { return false; }
            result = if item.body >= 0 && checker.statements[item.body].child < 0 { TYPE_VOID }
                     else { simple_arrow_result(checker, source, item) };
        } else if item.kind == ExpressionKind.Leaf {
            callable = false;
            result = literal_type(source, item.token);
        }
        if result == TYPE_UNKNOWN || (!checker.strict_null_checks && (result & TYPE_NULLISH) != 0) { return false; }
        if direct {
            report_assignment_difference(checker, source, path, field.token.start, primitive_name(result),
                                         if name == "valueOf" { "() => Object" } else { "() => string" }, false);
            return true;
        }
        display.text.append("{ ");
        display.text.append(name);
        display.text.append(if callable { ": () => " } else { ": " });
        append_type(display, result);
        display.text.append("; }");
    }
    let from = if reverse { TYPE_STRING } else { result };
    let to = if reverse { result } else { TYPE_STRING };
    if callable && (to == TYPE_VOID || assignable(from, to, checker.strict_null_checks)) { return false; }
    if reverse { report_assignment_difference(checker, source, path, offset, "Object", display.text, argument); }
    else { report_assignment_difference(checker, source, path, offset, display.text, "Object", argument); }
    let message = checker.diagnostics;
    if reverse {
        message.text.append("  The 'Object' type is assignable to very few other types. Did you mean to use the 'any' type instead?\n  ");
    }
    message.text.append(if callable { "  The types returned by '" } else { "  Types of property '" });
    message.text.append(name);
    message.text.append(if callable { "()' are incompatible between these types.\n" } else { "' are incompatible.\n" });
    message.text.append(if reverse { "      Type '" } else { "    Type '" });
    append_type(message, from);
    message.text.append("' is not assignable to type '");
    if !callable { message.text.append(if name == "valueOf" { "() => Object" } else { "() => string" }); }
    else { append_type(message, to); }
    message.text.append("'.\n");
    if callable { append_union_mismatch(message, from, to, false, "", "    "); }
    return true;
}

fn check_function_object(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                         value: i64, offset: i64, argument: bool) -> bool {
    let expressions = checker.expressions;
    let input = ungroup(expressions, value);
    let node .= expressions[input];
    var empty = node.kind == ExpressionKind.Object && node.left < 0;
    if node.kind == ExpressionKind.Leaf && node.token.kind == TokenKind.Identifier {
        let first, last, _ = expression_annotation(checker, source, checker.declarations, expressions, owner, input);
        empty = first + 1 == last && checker.type_members[first].kind == TypeSyntaxKind.Object &&
                checker.type_members[first].end == last && !checker.type_members[first].keyof;
    }
    let empty_array = node.kind == ExpressionKind.Array && node.left < 0;
    if empty || empty_array {
        // Arrays already supply length.
        var total = if empty_array { 6 } else { 7 };
        if (checker.libraries & LIB_ES2015_CORE) != 0 { total += 1; }
        if (checker.libraries & LIB_WELL_KNOWN_SYMBOLS) != 0 { total += 1; }
        if (checker.libraries & LIB_SYMBOL_METADATA) != 0 { total += 1; }
        let display = if empty { "{}" } else if checker.strict_null_checks { "never[]" } else { "undefined[]" };
        return missing_library_members(checker, source, path, offset, display, "Function",
                                       "apply call bind prototype", false, total);
    }
    // A merged namespace can replace properties inherited from Function.
    if node.kind != ExpressionKind.Leaf || node.token.kind != TokenKind.Identifier ||
       checker.namespace_declarations.count == 0 { return false; }
    let context .= checker.declarations[owner];
    let scope = local_namespace_receiver(checker, source, context, expressions, owner, input);
    if scope < 0 { return false; }
    let name = source[node.token.start..node.token.end];
    let binding = flow_value_binding(checker, source, context, name);
    if binding < 0 || !checker.declarations[binding].function_declaration { return false; }
    for key in ["apply", "call", "bind", "length", "name", "toString"] {
        if key == "name" && (checker.libraries & LIB_ES2015_CORE) == 0 { continue; }
        let member = scoped_namespace_member(checker, source, scope, key, false, false, true);
        if member < 0 { continue; }
        let field .= checker.declarations[member];
        if field.function_declaration { continue; }
        var actual = TYPE_UNKNOWN;
        if field.type_start < field.type_end {
            let head .= checker.type_members[field.type_start];
            if field.type_start + 1 != field.type_end || head.kind != TypeSyntaxKind.Name || head.keyof { continue; }
            actual = primitive_type(source, head.token);
            if actual == TYPE_UNKNOWN && !spells(source, head.token, "unknown") { continue; }
        } else if field.initializer >= 0 {
            let item .= expressions[ungroup(expressions, field.initializer)];
            if item.kind != ExpressionKind.Leaf { continue; }
            actual = literal_type(source, item.token);
            if spells(source, item.token, "undefined") && checker.values[member].types == TYPE_UNDEFINED {
                actual = TYPE_UNDEFINED;
            }
            if actual == TYPE_UNKNOWN { continue; }
        } else { continue; }
        if actual == TYPE_NEVER || (!checker.strict_null_checks && (actual & TYPE_NULLISH) != 0) ||
           (key == "name" && actual == TYPE_STRING) || (key == "length" && actual == TYPE_NUMBER) { continue; }
        let expected = if key == "length" { "number" } else if key == "name" { "string" }
                       else if key == "toString" { "() => string" }
                       else if key == "apply" { "(this: Function, thisArg: any, argArray?: any) => any" }
                       else { "(this: Function, thisArg: any, ...argArray: any[]) => any" };
        var supplied = Diagnostics {};
        supplied.text.append("typeof ");
        supplied.text.append(name);
        report_assignment_difference(checker, source, path, offset, supplied.text, "Function", argument);
        let message = checker.diagnostics;
        message.text.append("  Types of property '");
        message.text.append(key);
        message.text.append("' are incompatible.\n    Type '");
        if actual == TYPE_UNKNOWN { message.text.append("unknown"); }
        else { append_type(message, actual); }
        message.text.append("' is not assignable to type '");
        message.text.append(expected);
        message.text.append("'.\n");
        return true;
    }
    return false;
}

// A naked any can select both branches, whereas a singleton tuple is
// compared as a whole and the element follows ordinary assignability.
fn conditional_literal_target(checker: Checker&, source: const u8[:], span: Span) -> Span {
    let nodes = checker.type_members;
    let at = nodes[span.start].end;
    if at >= span.end || at <= span.start { return span; }
    let test .= nodes[at];
    if test.kind != TypeSyntaxKind.Conditional || test.end != span.end ||
       test.base_end + 1 != test.arguments || test.arguments + 1 != test.end { return span; }
    var left = span.start;
    var right = at + 1;
    let tuple = nodes[left].kind == TypeSyntaxKind.Tuple;
    if tuple {
        left = singleton_tuple_argument(nodes, Span { start: left, end: at });
        right = singleton_tuple_argument(nodes, Span { start: right, end: test.base_end });
        if left < 0 || right < 0 || (nodes[span.start].readonly_start >= 0 && nodes[at + 1].readonly_start < 0) { return span; }
    }
    if !signature_atom(checker, Span { start: left, end: at }) ||
       !signature_atom(checker, Span { start: right, end: test.base_end }) { return span; }
    let a = nodes[left].token;
    let b = nodes[right].token;
    let actual = primitive_type(source, a);
    let expected = primitive_type(source, b);
    let top = spells(source, b, "unknown") || spells(source, b, "any");
    if !top && expected == TYPE_UNKNOWN { return span; }
    var yes = top;
    if spells(source, a, "any") {
        if !tuple && !top { return span; }
        yes = expected != TYPE_NEVER;
    } else if actual != TYPE_UNKNOWN {
        yes = top || assignable(actual, expected, checker.strict_null_checks);
    } else if !spells(source, a, "unknown") { return span; }
    let result = if yes { test.base_end } else { test.arguments };
    if !plain_discriminant_literal(source, nodes[result].token) { return span; }
    return Span { start: result, end: result + 1 };
}

// A number placeholder accepts noncanonical numeric strings, including
// exponents and radix prefixes, but not separators or the empty string.
fn numeric_template_text(text: const u8[:]) -> bool {
    if text.len == 0 { return false; }
    var first = 0;
    var end = text.len;
    while first < end && text[first] == ' ' { first += 1; }
    while end > first && text[end - 1] == ' ' { end -= 1; }
    if first == end { return true; }
    let digits = text[first..end];
    for byte in digits { if byte == '_' { return false; } }
    let radix = numeric_radix(digits, 0);
    if radix != 10 {
        if digits.len <= 2 || radix_end(digits, 0, radix) != digits.len { return false; }
        let number = read_enum_number(digits, Token { start: 0, end: digits.len, kind: TokenKind.Number, line_break: false });
        return number.known && number.number - number.number == 0.0;
    }
    let start = if digits[0] == '+' || digits[0] == '-' { 1 } else { 0 };
    if start == digits.len || (!decimal_digit(digits[start]) &&
       (digits[start] != '.' || !decimal_digit(byte_at(digits, start + 1)))) { return false; }
    for byte in digits {
        if !decimal_digit(byte) && byte != '.' && byte != 'e' && byte != 'E' && byte != '+' && byte != '-' { return false; }
    }
    let number, valid = parse_flt(digits[start..]);
    return valid && number - number == 0.0;
}

// Diagnostics widen literal arguments to their primitive types. Distinct
// numeric literals can still need a union detail after that widening.
fn check_string_mapping_constraint(checker: Checker&, source: const u8[:], path: const u8[:], first: i64) {
    let nodes = checker.type_members;
    let end = nodes[first].argument_end;
    if end <= first { return; }
    let token = nodes[first].token;
    if first + 1 == end && !nodes[first].keyof {
        let empty = nodes[first].kind == TypeSyntaxKind.Object;
        if empty || (nodes[first].kind == TypeSyntaxKind.Name &&
           (spells(source, token, "symbol") || spells(source, token, "object") || spells(source, token, "unknown"))) {
            seek_diagnostic(checker, source, token.start);
            append_diagnostic_position(checker.diagnostics, path, checker.position);
            checker.diagnostics.text.append("TS2344: Type '");
            checker.diagnostics.text.append(if empty { "{}" } else { source[token.start..token.end] });
            checker.diagnostics.text.append("' does not satisfy the constraint 'string'.\n");
            checker.failed = true;
            return;
        }
    }
    var types = TYPE_UNKNOWN;
    var distinct = false;
    var numeric = true;
    for i in first..end {
        let node .= nodes[i];
        if node.kind != TypeSyntaxKind.Name || node.keyof || node.intersection || node.end != i + 1 { return; }
        let typ = annotation_member_type(source, node.token);
        if typ == TYPE_UNKNOWN { return; }
        if typ == TYPE_NEVER || (!checker.strict_null_checks && (typ & TYPE_NULLISH) != 0) { continue; }
        if node.token.kind != TokenKind.Number && node.token.kind != TokenKind.BigInt { numeric = false; }
        if !spells(source, node.token, source[token.start..token.end]) { distinct = true; }
        types |= typ;
    }
    if types == TYPE_UNKNOWN || types == TYPE_STRING { return; }
    seek_diagnostic(checker, source, token.start);
    report_primitive_alias_constraint(checker.diagnostics, path, checker.position, types, TYPE_STRING, "", numeric && distinct);
    checker.failed = true;
}

// A string mapping is covariant in its type parameter. A plain string
// need not belong to the result for every possible specialization.
fn check_generic_string_mapping(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                                target: Span, value: i64, offset: i64) -> bool {
    let nodes = checker.type_members;
    let parameter = assignment_type_parameter(checker, source, target.start + 1, target.end);
    if parameter < 0 || owner < 0 { return false; }
    let constraint, _, known = assignment_constraint(checker, source, parameter, -1);
    if !known || constraint != "string" { return false; }
    let index = ungroup(checker.expressions, value);
    let input .= checker.expressions[index];
    if input.kind != ExpressionKind.Leaf { return false; }
    var annotation = Span { start: 0, end: 0 };
    if input.token.kind == TokenKind.Identifier {
        let first, last, _ = expression_annotation(checker, source, checker.declarations, checker.expressions, owner, index);
        if first < 0 || first >= last { return false; }
        annotation = Span { start: first, end: last };
    }
    var wanted = Diagnostics {};
    append_token(source, nodes[target.start].token, wanted.text);
    wanted.text.push('<');
    append_token(source, nodes[target.start+1].token, wanted.text);
    wanted.text.push('>');
    var supplied = Diagnostics {};
    var detail = Diagnostics {};
    if input.token.kind == TokenKind.String { supplied.text.append("string"); }
    else if input.token.kind == TokenKind.Identifier {
        let first = annotation.start;
        let last = annotation.end;
        let head .= nodes[first];
        if first + 1 == last && spells(source, head.token, "string") { supplied.text.append("string"); }
        else if first + 2 == last && head.kind == TypeSyntaxKind.Generic && !head.keyof &&
                spells(source, head.token, object_member_name(source, nodes[target.start].token)) {
            let arg = assignment_type_parameter(checker, source, first+1, last);
            if arg < 0 { return false; }
            let bound, compatible, resolved = assignment_constraint(checker, source, arg, parameter);
            if compatible || !resolved || bound != "string" { return false; }
            let from = object_member_name(source, nodes[arg].token);
            let to = object_member_name(source, nodes[parameter].token);
            append_token(source, head.token, supplied.text);
            supplied.text.push('<');
            supplied.text.append(from);
            supplied.text.push('>');
            append_assignment_detail(detail, from, to);
            detail.text.append("  ");
            append_parameter_mismatch(detail, from, to, constraint);
        } else {
            let arg = assignment_type_parameter(checker, source, first, last);
            if arg < 0 { return false; }
            let bound, _, resolved = assignment_constraint(checker, source, arg, -1);
            if !resolved || bound != "string" { return false; }
            append_token(source, head.token, supplied.text);
            var current = arg;
            for depth in 24 {
                let part = parameter_constraint(checker, current);
                if part.start + 1 != part.end { return false; }
                for _ in depth { detail.text.append("  "); }
                append_assignment_detail(detail, object_member_name(source, nodes[part.start].token), wanted.text);
                current = assignment_type_parameter(checker, source, part.start, part.end);
                if current < 0 { break; }
            }
        }
    } else { return false; }
    report_assignment_difference(checker, source, path, offset, supplied.text, wanted.text, false);
    checker.diagnostics.text.append(detail.text);
    return true;
}

fn check_string_mapping_assignment(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                                  target: Span, value: i64, actual: u8, offset: i64) -> bool {
    let nodes = checker.type_members;
    var at = target.start;
    var initial = 0;
    var rest = 0;
    // The outermost transformation of each character determines its case.
    while at < target.end && nodes[at].kind == TypeSyntaxKind.Generic {
        let node .= nodes[at];
        if node.end != target.end || node.base_end != target.end || node.keyof || node.intersection ||
           node.arguments != 1 { return false; }
        let name = source[node.token.start..node.token.end];
        let upper = name == "Uppercase" || name == "Capitalize";
        if !upper && name != "Lowercase" && name != "Uncapitalize" { return false; }
        if !unshadowed_standard_type(checker, source, node.token) { return false; }
        let mode = if upper { 1 } else { -1 };
        if initial == 0 { initial = mode; }
        if rest == 0 && (name == "Uppercase" || name == "Lowercase") { rest = mode; }
        at += 1;
    }
    if at == target.start || at >= target.end { return false; }
    let base .= nodes[at];
    if at == target.start + 1 && target.end == at + 1 && base.kind == TypeSyntaxKind.Name &&
       !spells(source, base.token, "string") {
        return check_generic_string_mapping(checker, source, path, owner, target, value, offset);
    }
    let numeric = base.kind == TypeSyntaxKind.Template && at + 2 == target.end;
    if numeric {
        let close = scan(source, nodes[at + 1].token.end);
        if template_delimiter(source, base.token.end) != base.token.end || source[base.token.end] != '$' ||
           !spells(source, nodes[at + 1].token, "number") || !spells(source, close, "}") ||
           byte_at(source, close.end) != '`' { return false; }
    } else if !signature_atom(checker, Span { start: at, end: target.end }) || !spells(source, base.token, "string") {
        return false;
    }
    let input = ungroup(checker.expressions, value);
    let node .= checker.expressions[input];
    var annotation = Span { start: 0, end: 0 };
    if actual == TYPE_STRING && node.kind == ExpressionKind.Leaf && node.token.kind == TokenKind.Identifier {
        let first, last, _ = expression_annotation(checker, source, checker.declarations, checker.expressions, owner, input);
        annotation = Span { start: first, end: last };
    }
    var supplied = Diagnostics {};
    if node.kind == ExpressionKind.Object {
        let record = AssignmentRecord { literal: node.left, empty_literal: node.left < 0 };
        if !append_assignment_record(checker, source, record, supplied) { return false; }
    } else if actual == TYPE_STRING {
        var literal = Diagnostics {};
        if comparison_literal(checker, source, owner, input, annotation, literal) {
            if literal.text.len < 2 || literal.text[0] != '"' { return false; }
            let text = literal.text[1..literal.text.len - 1];
            var matches = true;
            for byte, index in text {
                if byte >= 128 || byte == '\\' || byte < 32 { return false; }
                let mode = if index == 0 { initial } else { rest };
                if (mode == 1 && byte >= 'a' && byte <= 'z') ||
                   (mode == -1 && byte >= 'A' && byte <= 'Z') { matches = false; }
            }
            if matches && (!numeric || numeric_template_text(text)) { return false; }
        } else if !signature_atom(checker, annotation) || !spells(source, nodes[annotation.start].token, "string") { return false; }
        supplied.text.append("string");
    } else {
        if actual == TYPE_UNKNOWN || (actual & (actual - 1)) != 0 ||
           (!checker.strict_null_checks && (actual & TYPE_NULLISH) != 0) { return false; }
        append_type(supplied, actual);
    }
    var wanted = Diagnostics {};
    for i in target.start..at {
        append_token(source, nodes[i].token, wanted.text);
        wanted.text.push('<');
    }
    wanted.text.append(if numeric { "`${number}`" } else { "string" });
    for i in target.start..at { wanted.text.push('>'); }
    report_assignment_difference(checker, source, path, offset, supplied.text, wanted.text, false);
    return true;
}

// A typeof expression is a union of string literals even when diagnostics
// widen each constituent to string against a broad primitive target.
fn check_typeof_target(checker: Checker&, source: const u8[:], path: const u8[:], target: Span,
                       offset: i64, argument: bool) -> bool {
    var expected = TYPE_UNKNOWN;
    var wanted = Diagnostics {};
    for i in target.start..target.end {
        let part .= checker.type_members[i];
        if part.kind != TypeSyntaxKind.Name || part.keyof || part.intersection || part.end != i + 1 ||
           part.jsdoc_suffix != 0 || part.jsdoc_prefix >= 0 { return false; }
        let kind = primitive_type(source, part.token);
        if kind == TYPE_STRING { return false; }
        if kind == TYPE_UNKNOWN {
            if target.start + 1 != target.end || !assignment_literal_text(source, part.token, wanted) { return false; }
        } else { expected |= kind; }
    }
    if expected != TYPE_NEVER { expected &= ~TYPE_NEVER; }
    if !checker.strict_null_checks && expected != TYPE_UNKNOWN {
        if (expected & ~TYPE_NULLISH) != 0 { expected &= ~TYPE_NULLISH; }
        else if expected == TYPE_NULLISH { expected = TYPE_NULL; }
    }
    if expected != TYPE_UNKNOWN { append_type(wanted, expected); }
    let expanded = expected == TYPE_UNKNOWN || (expected & (TYPE_NULLISH | TYPE_NEVER)) != 0 ||
                   (expected != TYPE_BOOLEAN && (expected & TYPE_BOOLEAN) != 0);
    report_assignment_difference(checker, source, path, offset, if expanded { TYPEOF_RESULT } else { "string" }, wanted.text, argument);
    let detail = argument_target(TYPE_STRING, expected);
    let first = if expanded && detail == expected {
        if wanted.text == "\"bigint\"" { "\"boolean\"" } else { "\"bigint\"" }
    } else { "string" };
    checker.diagnostics.text.append("  Type '");
    checker.diagnostics.text.append(first);
    checker.diagnostics.text.append("' is not assignable to type '");
    if detail == expected { checker.diagnostics.text.append(wanted.text); }
    else { append_type(checker.diagnostics, detail); }
    checker.diagnostics.text.append("'.\n");
    return true;
}

// A plain substring cannot supply the extra properties in a branded
// string. Leave members already present on strings to structural checking.
fn branded_template_hole(checker: Checker&, source: const u8[:], index: i64) -> bool {
    let span = contextual_type_span(checker, source, index, index + 1);
    let nodes = checker.type_members;
    if span.start >= span.end { return false; }
    let split = nodes[span.start].end;
    if split <= span.start || split >= span.end || !nodes[split].intersection || nodes[split].end != span.end { return false; }
    let reverse = nodes[span.start].kind == TypeSyntaxKind.Object;
    let primitive = if reverse { split } else { span.start };
    let shape = if reverse { span.start } else { split };
    if nodes[primitive].kind != TypeSyntaxKind.Name || nodes[primitive].end != primitive + 1 ||
       nodes[primitive].keyof || !spells(source, nodes[primitive].token, "string") ||
       nodes[shape].kind != TypeSyntaxKind.Object || nodes[shape].keyof || nodes[shape].base_end != nodes[shape].end ||
       contains(checker.interface_heads, "String") { return false; }
    var field = shape + 1;
    while field < nodes[shape].end {
        let item .= nodes[field];
        if item.kind != TypeSyntaxKind.ObjectProperty || item.end <= field { return false; }
        let name = object_member_name(source, item.token);
        if !object_prototype_property(name) && !contains_sorted_name(STRING_MEMBERS, name) { return true; }
        field = item.end;
    }
    return false;
}

enum StringTemplateMatch { Unknown, Accept, Reject }

// Each fixed part of a string template must consume its own part of the input.
// Match the prefix and suffix at their respective ends and take the earliest
// possible intervening separators, leaving the most room for later parts.
fn match_string_template(checker: Checker&, source: const u8[:], target: Span, token: Token,
                         wanted: Diagnostics&) -> StringTemplateMatch {
    let nodes = checker.type_members;
    let head .= nodes[target.start];
    if head.kind != TypeSyntaxKind.Template || head.keyof || head.end != target.end ||
       head.base_end != target.end || target.end <= target.start + 1 { return StringTemplateMatch.Unknown; }
    let text = object_member_name(source, token);
    for byte in text { if byte == '\\' || byte == '"' || byte < 32 { return StringTemplateMatch.Unknown; } }
    var cursor = 0;
    var fixed = false;
    var matches = true;
    var start = head.token.end;
    wanted.text.push('`');
    for part in target.start + 1..target.end + 1 {
        let delimiter = template_delimiter(source, start);
        if delimiter < 0 { return StringTemplateMatch.Unknown; }
        let literal = source[start..delimiter];
        for byte in literal { if byte == '\\' || byte < 32 { return StringTemplateMatch.Unknown; } }
        if literal.len > 0 { fixed = true; }
        wanted.text.append(literal);
        if part == target.end {
            if source[delimiter] != '`' { return StringTemplateMatch.Unknown; }
            if cursor + literal.len > text.len || text[text.len - literal.len..] != literal { matches = false; }
            break;
        }
        let hole .= nodes[part];
        if source[delimiter] != '$' || hole.kind != TypeSyntaxKind.Name || hole.end != part + 1 ||
           hole.keyof { return StringTemplateMatch.Unknown; }
        let close = scan(source, hole.token.end);
        if !spells(source, close, "}") { return StringTemplateMatch.Unknown; }
        if !spells(source, hole.token, "string") {
            if !branded_template_hole(checker, source, part) { return StringTemplateMatch.Unknown; }
            matches = false;
            fixed = true;
        }
        wanted.text.append("${");
        append_token(source, hole.token, wanted.text);
        wanted.text.push('}');
        start = close.end;
        if !matches { continue; }
        if part == target.start + 1 {
            matches = text.len >= literal.len && text[..literal.len] == literal;
        } else if literal.len == 0 {
            // Adjacent holes split off a UTF-16 code unit. Leave multibyte
            // splits to the general checker.
            if cursor < text.len && text[cursor] >= 128 { return StringTemplateMatch.Unknown; }
            cursor += 1;
        } else {
            while cursor + literal.len <= text.len && text[cursor..cursor + literal.len] != literal { cursor += 1; }
        }
        cursor += literal.len;
        if cursor > text.len { matches = false; }
    }
    // A template made entirely of string placeholders reduces to string.
    if !fixed { return StringTemplateMatch.Unknown; }
    wanted.text.push('`');
    return if matches { StringTemplateMatch.Accept } else { StringTemplateMatch.Reject };
}

fn check_string_template_literal(checker: Checker&, source: const u8[:], path: const u8[:], target: Span,
                                 token: Token, offset: i64, argument: bool, original: Span) -> bool {
    let nodes = checker.type_members;
    let split = nodes[target.start].end;
    var wanted = Diagnostics {};
    var detail = Diagnostics {};
    if split == target.end {
        if match_string_template(checker, source, target, token, wanted) != StringTemplateMatch.Reject { return false; }
    } else {
        if split <= target.start || split >= target.end || !nodes[split].intersection || nodes[split].end != target.end {
            return false;
        }
        let left = contextual_type_span(checker, source, target.start, split);
        let right = contextual_type_span(checker, source, split, target.end);
        if left.start >= left.end || right.start >= right.end { return false; }
        var a = Diagnostics {};
        var b = Diagnostics {};
        let x = match_string_template(checker, source, left, token, a);
        let y = match_string_template(checker, source, right, token, b);
        if x == StringTemplateMatch.Unknown || y == StringTemplateMatch.Unknown ||
           (x == StringTemplateMatch.Accept && y == StringTemplateMatch.Accept) { return false; }
        if a.text[..] == b.text[..] { wanted.text.append(a.text); }
        else {
            if original.start + 1 == original.end && nodes[original.start].kind == TypeSyntaxKind.Name {
                append_token(source, nodes[original.start].token, wanted.text);
            } else {
                wanted.text.append(a.text);
                wanted.text.append(" & ");
                wanted.text.append(b.text);
            }
            if x == StringTemplateMatch.Reject { detail.text.append(a.text); }
            else { detail.text.append(b.text); }
        }
    }
    var supplied = Diagnostics {};
    if !append_assignment_literal(source, token, supplied) { return false; }
    report_assignment_difference(checker, source, path, offset, supplied.text, wanted.text, argument);
    if detail.text.len > 0 {
        checker.diagnostics.text.append("  Type '");
        checker.diagnostics.text.append(supplied.text);
        checker.diagnostics.text.append("' is not assignable to type '");
        checker.diagnostics.text.append(detail.text);
        checker.diagnostics.text.append("'.\n");
    }
    return true;
}

// An object constituent cannot be represented in the primitive mask.
// A reaching object literal selects it, while an invalid initializer
// leaves both constituents in the diagnostic.
fn check_object_union_against_never(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                                    value: i64, offset: i64) -> bool {
    let expressions = checker.expressions;
    let input = ungroup(expressions, value);
    let origin = module_value_reference(checker, source, expressions, owner, input);
    if origin < 0 { return false; }
    let binding .= checker.declarations[origin];
    let kind = object_union_primitive(source, checker.type_members, binding.type_start, binding.type_end);
    if kind == TYPE_UNKNOWN || (!checker.strict_null_checks && (kind & TYPE_NULLISH) != 0) { return false; }
    let slot = saved_flow_slot(checker, source, checker.declarations[owner], expressions, input);
    var write = -1;
    if slot >= 0 {
        let fact = flow_at(checker, slot, input);
        if fact.value >= 0 {
            let flow .= checker.flow_values[fact.value];
            if flow.kind == FlowValueKind.Assignment && flow.operator == '=' { write = flow.left; }
            else if flow.kind == FlowValueKind.ModuleInitializer { write = binding.initializer; }
            else { return false; }
        }
    }
    if write >= 0 {
        let node .= expressions[ungroup(expressions, write)];
        if node.kind == ExpressionKind.Object || node.kind == ExpressionKind.Array {
            report_assignment_difference(checker, source, path, offset, "object", "never", false);
            return true;
        }
        if node.kind != ExpressionKind.Leaf || literal_type(source, node.token) == TYPE_UNKNOWN { return false; }
    }
    var display = Diagnostics {};
    if (kind & TYPE_NULLISH) != 0 { display.text.append("object | "); }
    append_type(display, kind);
    if (kind & TYPE_NULLISH) == 0 { display.text.append(" | object"); }
    report_assignment_difference(checker, source, path, offset, display.text, "never", false);
    checker.diagnostics.text.append("  Type '");
    checker.diagnostics.text.append(if kind == TYPE_BOOLEAN { "false" } else { primitive_name(kind) });
    checker.diagnostics.text.append("' is not assignable to type 'never'.\n");
    return true;
}

fn suggest_string_choice(checker: Checker&, source: const u8[:], path: const u8[:], offset: i64,
                         token: Token, choices: const Token[:], supplied: const u8[:], expected: const u8[:]) -> bool {
    let name = object_member_name(source, token);
    var best = (name.len * 2 / 5 + 1) * 10;
    var closest = -1;
    // A tie goes to the first literal in the displayed union.
    for choice, index in choices {
        let distance = property_spelling_distance(name, object_member_name(source, choice), best);
        if distance < best { best = distance; closest = index; }
    }
    if closest < 0 { return false; }
    report_literal_suggestion(checker, source, path, offset, supplied, expected, choices[closest]);
    return true;
}

// Intersect finite string unions before selecting a spelling. A literal
// excluded by any operand cannot be suggested, even when it is the closest.
fn check_string_choices(checker: Checker&, source: const u8[:], path: const u8[:], offset: i64,
                        target: Span, span: Span, token: Token, argument: bool) -> bool {
    let nodes = checker.type_members;
    let split = nodes[span.start].end;
    if split <= span.start || split >= span.end || !plain_discriminant_literal(source, token) { return false; }
    let intersection = nodes[split].intersection;
    var choices: Token[>..<] = [];
    var at = span.start;
    while at < span.end {
        let end = if intersection { nodes[at].end } else { span.end };
        if end <= at || end > span.end || (at != span.start && !nodes[at].intersection) { return false; }
        let part = if intersection { contextual_type_span(checker, source, at, end) } else { span };
        if part.start >= part.end { return false; }
        if part.start + 1 == part.end {
            let item .= nodes[part.start];
            if item.kind != TypeSyntaxKind.Name || item.keyof || item.token.kind != TokenKind.String ||
               !plain_discriminant_literal(source, item.token) { return false; }
        } else if !string_literal_union_annotation(source, nodes, part.start, part.end) { return false; }
        if at == span.start {
            for index in part.start..part.end { choices.push(nodes[index].token); }
        } else {
            var retained = 0;
            for index in choices.len {
                if literal_target_accepts(checker, source, part, choices[index]) {
                    choices[retained] = choices[index];
                    retained += 1;
                }
            }
            while choices.len > retained { choices.pop(); }
        }
        at = end;
    }
    for choice in choices {
        if discriminant_literal_equal(source, choice, token) { return false; }
    }
    var supplied = Diagnostics {};
    if !assignment_literal_text(source, token, supplied) { return false; }
    var expected = Diagnostics {};
    if choices.len == 0 { expected.text.append("never"); }
    else if !append_sorted_string_literals(source, choices, expected) { return false; }
    if !intersection && target.start + 1 == target.end {
        let alias = declared_union_name(checker, source, span);
        if alias.len == 0 { return false; }
        expected.text.clear();
        expected.text.append(alias);
    }
    if !argument && choices.len > 1 && !discriminant_literal_equal(source, choices[0], choices[choices.len - 1]) &&
       suggest_string_choice(checker, source, path, offset, token, choices, supplied.text, expected.text) { return true; }
    report_assignment_difference(checker, source, path, offset, supplied.text, expected.text, argument);
    return true;
}

// An interpolated value stored without a contextual type can widen to
// string. A later template context does not retype its initializer.
recursive fn widened_string_source(checker: Checker&, source: const u8[:], owner: i64, value: i64, depth: i64) -> bool {
    if depth <= 0 || value < 0 { return false; }
    let expressions = checker.expressions;
    let index = ungroup(expressions, value);
    let node .= expressions[index];
    if node.kind == ExpressionKind.Conditional {
        return widened_string_source(checker, source, owner, node.right, depth - 1) ||
               widened_string_source(checker, source, owner, node.alternate, depth - 1);
    }
    if node.kind == ExpressionKind.Template {
        var part = index;
        while part >= 0 && expressions[part].left >= 0 {
            let hole = ungroup(expressions, expressions[part].left);
            let input .= expressions[hole];
            if input.kind == ExpressionKind.Leaf && input.token.kind == TokenKind.Identifier {
                let annotation = literal_reference_annotation(checker, source, owner, hole);
                let kind = instance_primitive_argument(checker, source, annotation);
                if kind == TYPE_STRING || kind == TYPE_NUMBER { return true; }
            }
            part = expressions[part].right;
        }
        return false;
    }
    if node.kind != ExpressionKind.Leaf || node.token.kind != TokenKind.Identifier { return false; }
    let slot = saved_flow_slot(checker, source, checker.declarations[owner], expressions, index);
    if slot >= 0 {
        let fact = flow_at(checker, slot, index);
        if fact.literal_start < fact.literal_end ||
           (fact.value >= 0 && checker.flow_values[fact.value].kind == FlowValueKind.Narrow) { return false; }
    }
    let annotation = literal_reference_annotation(checker, source, owner, index);
    if annotation.start < annotation.end { return instance_primitive_argument(checker, source, annotation) == TYPE_STRING; }
    let initial = prior_variable_initializer(checker, source, expressions, owner, index, node.token.start, false);
    return widened_string_source(checker, source, owner, initial, depth - 1);
}

fn check_widened_template(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                          target: Span, value: i64, offset: i64, argument: bool) -> bool {
    let index = ungroup(checker.expressions, value);
    if checker.expressions[index].kind != ExpressionKind.Leaf ||
       !widened_string_source(checker, source, owner, index, 10) { return false; }
    let nodes = checker.type_members;
    var labels: Span[>..<] = [];
    var text: u8[>..] = [];
    var at = target.start;
    while at < target.end {
        let item .= nodes[at];
        if item.kind != TypeSyntaxKind.Template || item.intersection || item.end <= at + 1 || item.end > target.end {
            return false;
        }
        var label = Diagnostics {};
        if !template_receiver_display(checker, source, owner, index, Span { start: at, end: item.end }, label) { return false; }
        let start = text.len;
        text.append(label.text);
        labels.push(Span { start: start, end: text.len });
        at = item.end;
    }
    sort(labels) { a, b => compare(text[a.start..a.end], text[b.start..b.end]) < 0 }
    var wanted = Diagnostics {};
    for label, i in labels {
        let name = text[label.start..label.end];
        if i > 0 && name == text[labels[i - 1].start..labels[i - 1].end] { continue; }
        if i > 0 { wanted.text.append(" | "); }
        wanted.text.append(name);
    }
    report_assignment_difference(checker, source, path, offset, "string", wanted.text, argument);
    return true;
}

fn check_literal_target(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                        target: Span, value: i64, actual: u8, offset: i64, argument: bool = false, optional: bool = false) -> bool {
    if value < 0 || target.start < 0 || target.start >= target.end || actual == TYPE_NEVER { return false; }
    let nodes = checker.type_members;
    if actual == TYPE_UNKNOWN && !argument && !optional && owner >= 0 &&
       ((target.start + 1 == target.end && spells(source, nodes[target.start].token, "never")) ||
        (object_type_operand(source, nodes, target.start, target.end, true) >= 0 &&
         resolve_annotation(checker, source, checker.declarations, nodes, target.start, target.end) == TYPE_NEVER)) &&
       check_object_union_against_never(checker, source, path, owner, value, offset) { return true; }
    if actual == TYPE_STRING && !optional {
        if owner >= 0 && nodes[target.start].kind == TypeSyntaxKind.Template &&
           check_widened_template(checker, source, path, owner, target, value, offset, argument) { return true; }
        let query .= checker.expressions[ungroup(checker.expressions, value)];
        if query.kind == ExpressionKind.Leaf && query.token.kind == TokenKind.String {
            let pattern = contextual_type_span(checker, source, target.start, target.end);
            if pattern.start < pattern.end &&
               check_string_template_literal(checker, source, path, pattern, query.token, offset, argument, target) { return true; }
            if pattern.start < pattern.end &&
               check_string_choices(checker, source, path, offset, target, pattern, query.token, argument) { return true; }
        }
        if query.kind == ExpressionKind.Unary && spells(source, query.token, "typeof") &&
           check_typeof_target(checker, source, path, target, offset, argument) { return true; }
    }
    if !argument && !optional && nodes[target.start].kind == TypeSyntaxKind.Generic {
        return check_string_mapping_assignment(checker, source, path, owner, target, value, actual, offset);
    }
    if actual == TYPE_UNKNOWN && target.start + 1 == target.end &&
       check_object_methods(checker, source, path, owner, target, value, offset, argument) { return true; }
    if actual == TYPE_UNKNOWN && target.start + 1 == target.end && nodes[target.start].kind == TypeSyntaxKind.Name &&
       !nodes[target.start].keyof && spells(source, nodes[target.start].token, "Function") &&
       unshadowed_standard_type(checker, source, nodes[target.start].token) &&
       check_function_object(checker, source, path, owner, value, offset, argument) { return true; }
    if actual == TYPE_UNKNOWN && !argument && target.start + 1 == target.end {
        let head = nodes[target.start];
        if undefined_query_target(checker, source, target.start) {
            return check_void_input(checker, source, path, owner, value, offset, TYPE_UNDEFINED);
        }
        if head.kind == TypeSyntaxKind.Name && !head.keyof &&
           check_void_input(checker, source, path, owner, value, offset, primitive_type(source, head.token)) { return true; }
    }
    if nodes[target.start].kind != TypeSyntaxKind.Name && nodes[target.start].kind != TypeSyntaxKind.Tuple { return false; }
    let context = contextual_type_span(checker, source, target.start, target.end);
    if context.start >= context.end { return false; }
    let resolved = reduce_numeric_union(checker, source, conditional_literal_target(checker, source, context));
    let head .= nodes[resolved.start];
    if head.kind != TypeSyntaxKind.Name || head.keyof || head.end != resolved.start + 1 { return false; }
    let single = head.end == resolved.end;
    let never = single && spells(source, head.token, "never");
    if never && (head.jsdoc_suffix == '?' || (head.jsdoc_prefix >= 0 && source[head.jsdoc_prefix] == '?')) {
        return false;
    }
    let object = if single { resolved } else { nonnull_union_constituent(checker, source, resolved) };
    if check_standard_object_target(checker, source, path, owner, standard_assignment_annotation(checker, source, object),
                                    value, actual, offset, argument) { return true; }
    if actual == TYPE_UNKNOWN && check_nonprimitive_source(checker, source, path, owner, value, offset,
                                                           resolved, TYPE_UNKNOWN, argument, optional) { return true; }
    if !never {
        if literal_type(source, head.token) == TYPE_UNKNOWN || spells(source, head.token, "null") ||
           (!checker.strict_null_checks && (actual & TYPE_NULLISH) != 0) { return false; }
        if !single && !(target.start + 1 == target.end && numeric_literal_union(checker, source, resolved)) {
            for index in resolved.start..resolved.end {
                let part .= nodes[index];
                if part.kind != TypeSyntaxKind.Name || part.keyof || part.intersection || part.end != index + 1 ||
                   part.token.kind != TokenKind.String || !plain_discriminant_literal(source, part.token) { return false; }
            }
        }
    }
    let input = ungroup(checker.expressions, value);
    var expression = satisfies_literal(checker, source, checker.expressions[input]);
    if single && head.token.kind == TokenKind.String && expression.kind == ExpressionKind.Template {
        var literal = Diagnostics {};
        var wanted = Diagnostics {};
        wanted.text.push('"');
        if !append_comparison_text(object_member_name(source, head.token), wanted, false) ||
           !comparison_template(source, checker.expressions, input, literal) { return false; }
        wanted.text.push('"');
        if literal.text == wanted.text { return false; }
        report_assignment_difference(checker, source, path, offset, literal.text, wanted.text, argument);
        return true;
    }
    if expression.kind == ExpressionKind.Leaf && actual == TYPE_UNKNOWN && never {
        let first, last, _ = expression_annotation(checker, source, checker.declarations, checker.expressions, owner, input);
        if first < 0 || first + 1 != last || !spells(source, nodes[first].token, "any") { return false; }
    }
    var annotation = Span { start: 0, end: 0 };
    var literal_source = !never;
    if expression.kind == ExpressionKind.Leaf && expression.token.kind == TokenKind.Identifier &&
       literal_type(source, expression.token) == TYPE_UNKNOWN && actual != TYPE_UNDEFINED && actual != TYPE_NULL {
        let first, last, _ = expression_annotation(checker, source, checker.declarations, checker.expressions, owner, input);
        annotation = Span { start: first, end: last };
        // A never target rejects each remaining union member. Keep the
        // flow exclusions and first rejected literal in its diagnostic.
        if never && first >= 0 && first < last && (actual == TYPE_STRING || actual == TYPE_NUMBER) {
            let union = contextual_type_span(checker, source, first, last);
            literal_source = string_literal_union_annotation(source, nodes, union.start, union.end) ||
                             numeric_literal_union(checker, source, union);
        }
        let predicate = predicate_flow_annotation(checker, source, checker.declarations[owner], checker.expressions, input);
        let narrowed = contextual_type_span(checker, source, predicate.start, predicate.end);
        if actual != TYPE_NEVER && !discriminant_literals(checker, source, annotation) &&
           discriminant_literals(checker, source, narrowed) &&
           (narrowed.start + 1 == narrowed.end || string_literal_union_annotation(source, nodes, narrowed.start, narrowed.end)) {
            annotation = narrowed;
        }
    }
    var supplied = Diagnostics {};
    var detail = Diagnostics {};
    if expression.kind == ExpressionKind.Leaf {
        if actual == TYPE_UNKNOWN && never {
            supplied.text.append("any");
        } else if actual == TYPE_UNDEFINED || actual == TYPE_NULL {
            append_type(supplied, actual);
        } else if literal_source && literal_type(source, expression.token) == TYPE_UNKNOWN {
            if !incompatible_literal_source(checker, source, owner, input, actual, annotation, resolved, supplied, detail) { return false; }
        } else {
            if literal_type(source, expression.token) == TYPE_UNKNOWN {
                let initial = prior_const_initializer(checker, source, checker.expressions, owner, input, expression.token.start);
                if initial < 0 || checker.expressions[initial].kind != ExpressionKind.Leaf { return false; }
                expression = checker.expressions[initial];
            }
            if !assignment_literal_text(source, expression.token, supplied) ||
               literal_target_accepts(checker, source, resolved, expression.token) { return false; }
        }
    } else if !never && head.token.kind == TokenKind.String && checker.declared_context_scopes > 0 &&
              (expression.kind == ExpressionKind.Property || expression.kind == ExpressionKind.Element) &&
              (actual == TYPE_STRING || actual == TYPE_UNKNOWN) {
        // A contextual callback parameter can expose a literal through a
        // property read, even when the primitive type alone is just string.
        let property = declared_contextual_property(checker, source, owner, input, 12);
        let field = property.annotation;
        if field.file != checker.file_id || property.optional || field.nominal ||
           field.syntax.start + 1 != field.syntax.end { return false; }
        let token = nodes[field.syntax.start].token;
        if token.kind != TokenKind.String || !plain_discriminant_literal(source, token) ||
           literal_target_accepts(checker, source, resolved, token) ||
           !assignment_literal_text(source, token, supplied) { return false; }
    } else if expression.kind == ExpressionKind.Property && single && !never && actual != TYPE_UNKNOWN &&
              (actual & (actual - 1)) == 0 && !assignable(actual, literal_type(source, head.token), checker.strict_null_checks) {
        append_type(supplied, actual);
    } else { return false; }
    var expected = Diagnostics {};
    if never { expected.text.append("never"); }
    else if single {
        if !assignment_literal_text(source, head.token, expected) { return false; }
    } else if target.start + 1 == target.end { append_token(source, nodes[target.start].token, expected.text); }
    else if !append_jsx_union_literals(checker, source, resolved, expected) { return false; }
    report_assignment_difference(checker, source, path, offset, supplied.text, expected.text, argument);
    if detail.text.len > 0 {
        checker.diagnostics.text.append("  Type '");
        checker.diagnostics.text.append(detail.text);
        checker.diagnostics.text.append("' is not assignable to type '");
        checker.diagnostics.text.append(expected.text);
        checker.diagnostics.text.append("'.\n");
    }
    checker.failed = true;
    return true;
}

fn symbol_factory(checker: Checker&, source: const u8[:], owner: i64, value: i64) -> bool {
    let expressions = checker.expressions;
    let call .= expressions[ungroup(expressions, value)];
    if call.kind != ExpressionKind.Call { return false; }
    var base = ungroup(expressions, call.left);
    let callee .= expressions[base];
    if callee.kind == ExpressionKind.Property && spells(source, callee.token, "for") { base = callee.left; }
    return standard_static_receiver(checker, source, checker.declarations, expressions, owner, base, "Symbol");
}

let WELL_KNOWN_SYMBOLS = "asyncDispose asyncIterator dispose hasInstance isConcatSpreadable iterator match matchAll metadata replace search species split toPrimitive toStringTag unscopables";

enum SymbolSource { None, Widened, Unique, WellKnown, Fresh }

// A direct Symbol() or Symbol.for() initializer creates an identity for a
// constant. A copy retains its source identity when checking the assignment.
fn symbol_source(checker: Checker&, source: const u8[:], owner: i64, value: i64) -> SymbolSource {
    let expressions = checker.expressions;
    var index = ungroup(expressions, value);
    // Symbols are always truthy and non-nullish.
    while expressions[index].kind == ExpressionKind.Binary &&
          (spells(source, expressions[index].token, "||") || spells(source, expressions[index].token, "??")) {
        index = ungroup(expressions, expressions[index].left);
    }
    let expression .= expressions[index];
    let token = expression.token;
    var identity = false;
    if expression.kind == ExpressionKind.Call {
        if !symbol_factory(checker, source, owner, index) { return SymbolSource.None; }
        return SymbolSource.Fresh;
    } else if expression.kind == ExpressionKind.Property {
        if !standard_static_receiver(checker, source, checker.declarations, expressions, owner, expression.left, "Symbol") {
            return SymbolSource.None;
        }
        let key = source[token.start..token.end];
        if !contains_sorted_name(WELL_KNOWN_SYMBOLS, key) { return SymbolSource.None; }
        return SymbolSource.WellKnown;
    } else if expression.kind == ExpressionKind.Yield && expression.delegated_yield {
        // The value of yield* is the iterator's return type. Its element
        // and next types do not determine the symbol type of this expression.
        let start, end, _ = expression_annotation(checker, source, checker.declarations, expressions, owner, index);
        if end != start + 1 { return SymbolSource.None; }
        let result .= checker.type_members[start];
        if result.kind == TypeSyntaxKind.Name && !result.keyof && !result.unique_symbol &&
           spells(source, result.token, "symbol") { return SymbolSource.Widened; }
        return SymbolSource.None;
    } else if expression.kind == ExpressionKind.TypeAssertion ||
              (expression.kind == ExpressionKind.Leaf && token.kind == TokenKind.Identifier) {
        let start, end, initializer = expression_annotation(checker, source, checker.declarations, expressions, owner, index);
        if start < end {
            if end != start + 1 || !spells(source, checker.type_members[start].token, "symbol") { return SymbolSource.None; }
            identity = checker.type_members[start].unique_symbol;
        } else {
            let prior = if initializer >= 0 { initializer }
                        else { prior_variable_initializer(checker, source, expressions, owner, index, token.start, false) };
            if prior < 0 || !symbol_factory(checker, source, owner, prior) { return SymbolSource.None; }
            identity = prior_const_initializer(checker, source, expressions, owner, index, token.start) >= 0;
        }
    } else { return SymbolSource.None; }
    return if identity { SymbolSource.Unique } else { SymbolSource.Widened };
}

fn check_symbol_assignment(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                           first: i64, value: i64, actual: u8, offset: i64, constant: bool) -> bool {
    let target .= checker.type_members[first];
    if target.kind != TypeSyntaxKind.Name || target.keyof || target.invalid_unique { return false; }
    let symbol = spells(source, target.token, "symbol");
    if !symbol && (actual != TYPE_UNKNOWN || primitive_type(source, target.token) == TYPE_UNKNOWN) { return false; }
    let index = ungroup(checker.expressions, value);
    let kind = if actual == TYPE_UNKNOWN { symbol_source(checker, source, owner, index) } else { SymbolSource.None };
    let unique_source = kind == SymbolSource.WellKnown || kind == SymbolSource.Unique || (kind == SymbolSource.Fresh && constant);
    var supplied = Diagnostics {};
    var expected = Diagnostics {};
    let expression .= checker.expressions[index];
    if symbol && actual != TYPE_UNKNOWN {
        if actual == TYPE_NEVER || (!checker.strict_null_checks && (actual & ~TYPE_NULLISH) == 0) { return false; }
        if !target.unique_symbol || expression.kind != ExpressionKind.Leaf ||
           !append_assignment_literal(source, expression.token, supplied) { append_type(supplied, actual); }
    } else {
        if kind == SymbolSource.None || (symbol && (!target.unique_symbol || kind == SymbolSource.Fresh)) { return false; }
        if unique_source {
            if !symbol && (primitive_type(source, target.token) & (TYPE_NULLISH | TYPE_NEVER)) != 0 {
                supplied.text.append("unique symbol");
            } else {
                supplied.text.append("typeof ");
                if kind == SymbolSource.WellKnown { supplied.text.append("Symbol."); }
                append_token(source, if kind == SymbolSource.Fresh { scan(source, offset) } else { expression.token }, supplied.text);
            }
        } else { supplied.text.append("symbol"); }
    }
    if target.unique_symbol && unique_source {
        expected.text.append("typeof ");
        append_token(source, scan(source, offset), expected.text);
    } else if target.unique_symbol { expected.text.append("unique symbol"); }
    else { append_token(source, target.token, expected.text); }
    seek_diagnostic(checker, source, offset);
    report_named_type_mismatch(checker.diagnostics, path, checker.position, supplied.text, expected.text);
    checker.failed = true;
    return true;
}

fn class_primitive_source(checker: Checker&, source: const u8[:], owner: i64,
                         value: i64, primitive: u8) -> i64, bool {
    if !checker.has_class_binding || value < 0 || owner < 0 ||
       (primitive != TYPE_STRING && primitive != TYPE_BOOLEAN && primitive != TYPE_NUMBER && primitive != TYPE_BIGINT &&
        primitive != TYPE_UNDEFINED && primitive != TYPE_VOID) {
        return -1, false;
    }
    let expressions = checker.expressions;
    let index = ungroup(expressions, value);
    let expression .= expressions[index];
    var origin = -1;
    var static = false;
    if expression.kind == ExpressionKind.Call && expression.construct {
        origin = class_value_origin(checker, source, expressions, owner, expression.left);
    } else if expression.kind == ExpressionKind.Property && spells(source, expression.token, "prototype") {
        origin = class_value_origin(checker, source, expressions, owner, expression.left);
    } else if expression.kind == ExpressionKind.Leaf || expression.kind == ExpressionKind.Call ||
              expression.kind == ExpressionKind.TypeAssertion {
        origin = class_value_origin(checker, source, expressions, owner, index);
        static = origin >= 0;
        if !static {
            var annotation = Span { start: 0, end: 0 };
            let instance, _ = class_instance_origin(checker, source, expressions, owner, index, annotation, false, true);
            origin = instance;
        }
    }
    if origin < 0 || !checker.all_declarations[origin].class_declaration ||
       (!static && checker.all_declarations[origin].generic_count != 0) ||
       class_display_name(checker, origin).len == 0 { return -1, false; }
    return origin, static;
}

// A field or getter declared as Box<T> on Container<T> is read as
// Box<number> on a Container<number>. Use the receiver's argument only
// when the member actually refers to the enclosing type parameter.
fn generic_member_class(checker: Checker&, source: const u8[:], owner: i64, input: i64) -> IteratorClass {
    let expressions = checker.expressions;
    let access .= expressions[input];
    if !checker.has_class_binding || access.optional ||
       (access.kind != ExpressionKind.Property && access.kind != ExpressionKind.Element) { return IteratorClass {}; }
    let key = member_key(expressions, input);
    if key.kind == TokenKind.End { return IteratorClass {}; }
    let name = object_member_name(source, key);
    let shape = class_receiver_shape(checker, source, expressions, owner, access.left, true);
    if shape.static || shape.origin < checker.declaration_base ||
       shape.origin >= checker.declaration_base + checker.declarations.len { return IteratorClass {}; }
    let parent .= checker.all_declarations[shape.origin];
    if parent.generic_count != 1 || !signature_atom(checker, shape.arguments) { return IteratorClass {}; }
    let first = shape.origin + 1;
    for &member in checker.all_declarations[first..first + parent.class_member_count] {
        if member.static_member || member.computed_key >= 0 || member.accessor == 's' ||
           object_member_name(source, member.name) != name { continue; }
        if (member.function_declaration && member.accessor != 'g') || scan_spells(source, member.name.end, "?") ||
           member.type_start + 2 != member.type_end || checker.type_members[member.type_start].kind != TypeSyntaxKind.Generic {
            return IteratorClass {};
        }
        let origin, argument = class_annotation_origin(checker, source, member.type_start, member.type_end);
        if origin < 0 || !checker.all_declarations[origin].class_declaration || !signature_atom(checker, argument) { return IteratorClass {}; }
        let generic = Span { start: parent.generic_start, end: parent.generic_end };
        let actual = if type_parameter_index(source, checker.type_members, generic, argument) == 0 { shape.arguments } else { argument };
        if primitive_type(source, checker.type_members[actual.start].token) == TYPE_UNKNOWN { return IteratorClass {}; }
        return IteratorClass { origin: origin, arguments: actual };
    }
    return IteratorClass {};
}

fn check_class_primitive_target(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                               value: i64, primitive: u8, offset: i64, argument: bool = false) -> bool {
    let origin, static = class_primitive_source(checker, source, owner, value, primitive);
    var member = IteratorClass {};
    if origin < 0 {
        if value < 0 || owner < 0 || (primitive != TYPE_STRING && primitive != TYPE_NUMBER &&
           primitive != TYPE_BOOLEAN && primitive != TYPE_BIGINT) { return false; }
        let input = ungroup(checker.expressions, value);
        if checker.has_class_binding && checker.expressions[input].kind == ExpressionKind.Property {
            let inherited = class_function_method(checker, source, checker.expressions, owner, checker.expressions[input]);
            if inherited.start < inherited.end {
                let signature = callable_annotation(checker, source, inherited.start, inherited.end);
                var supplied = Diagnostics {};
                let _, count = append_simple_signature(checker, source, signature, supplied, false, true);
                if count < 0 { return false; }
                var target = Diagnostics {};
                append_type(target, primitive);
                // A compatible return type makes the uncalled method the error site.
                let result = signature.returns;
                let compatible = result.start + 1 == result.end &&
                                 primitive_type(source, checker.type_members[result.start].token) == primitive;
                let site = if compatible && !argument { expression_start(checker.expressions, input) } else { offset };
                report_assignment_difference(checker, source, path, site, supplied.text, target.text, argument);
                return true;
            }
        }
        if !standard_object_input(checker, source, owner, input) {
            member = generic_member_class(checker, source, owner, input);
            if member.origin < 0 { return false; }
            let narrowed = narrowed_member_mask(checker, source, checker.expressions, owner, input, TYPE_ALL, true);
            if narrowed == TYPE_STRING || narrowed == TYPE_NUMBER || narrowed == TYPE_BOOLEAN || narrowed == TYPE_BIGINT {
                if narrowed == primitive { return false; }
                seek_diagnostic(checker, source, offset);
                if argument { report_argument_type(checker.diagnostics, path, checker.position, narrowed, primitive); }
                else { report_type_mismatch(checker.diagnostics, path, checker.position, narrowed, primitive); }
                checker.failed = true;
                return true;
            }
        }
    }
    var display = Diagnostics {};
    if member.origin >= 0 {
        if !assignment_class_label(checker, source, member.origin, member.arguments, display) { return false; }
    } else {
        if static { display.text.append("typeof "); }
        display.text.append(if origin < 0 { "Object" } else { class_display_name(checker, origin) });
    }
    seek_diagnostic(checker, source, offset);
    if argument {
        report_argument_type(checker.diagnostics, path, checker.position, TYPE_UNKNOWN, primitive, display.text);
    } else {
        var expected = Diagnostics {};
        append_type(expected, primitive);
        report_named_type_mismatch(checker.diagnostics, path, checker.position, display.text, expected.text);
    }
    checker.failed = true;
    return true;
}

fn unknown_input(checker: Checker&, source: const u8[:], owner: i64, value: i64) -> bool {
    let input = ungroup(checker.expressions, value);
    return unknown_binding_type(checker, source, checker.declarations, checker.expressions, owner, input) == UnknownBindingType.Unknown ||
           expression_has_unknown_type(checker, source, checker.declarations, checker.expressions, owner, input);
}

fn check_unknown_assignment(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                            first: i64, last: i64, value: i64, offset: i64) -> bool {
    let nodes = checker.type_members;
    let node .= nodes[first];
    if node.keyof || node.end != last || node.base_end != first + 1 { return false; }
    let array = last == first + 2 && nodes[last - 1].kind == TypeSyntaxKind.ArraySuffix;
    if !array && last != first + 1 { return false; }
    if node.kind != TypeSyntaxKind.Name && node.kind != TypeSyntaxKind.Object { return false; }
    if !unknown_input(checker, source, owner, value) { return false; }
    let primitive = primitive_type(source, node.token);
    if (array || (primitive & (TYPE_STRING | TYPE_BOOLEAN | TYPE_NUMBER | TYPE_BIGINT)) == 0) &&
       !unrefined_object_receiver(checker, source, checker.declarations, checker.expressions, owner, value) { return false; }
    let name = source[node.token.start..node.token.end];
    var empty = false;
    if node.kind == TypeSyntaxKind.Object {
        if array || !checker.strict_null_checks { return false; }
        empty = true;
    } else if array {
        if primitive == TYPE_UNKNOWN && name != "any" && name != "unknown" { return false; }
    } else if name == "Object" {
        if !checker.strict_null_checks || !unshadowed_standard_type(checker, source, node.token) { return false; }
    } else if primitive == TYPE_UNKNOWN && name != "object" && name != "never" {
        let symbol = get(checker.aliases, name);
        if symbol == null || declared_type_parameter(checker, source, name) { return false; }
        let target .= checker.declarations[symbol];
        if (!target.class_declaration && !target.interface_type) || target.generic_count != 0 { return false; }
        // With null checks off, unknown has the apparent type {}.
        if !checker.strict_null_checks {
            var required = false;
            if target.class_declaration {
                for &member in checker.declarations[symbol + 1..symbol + 1 + target.class_member_count] {
                    let marker = scan(source, member.name.end);
                    if !member.static_member && !spells(source, marker, "?") && !is_constructor(source, member) &&
                       !object_prototype_property(object_member_name(source, member.name)) { required = true; break; }
                }
            } else {
                var at = target.type_start;
                while at < target.type_end {
                    let field .= nodes[at];
                    if field.kind == TypeSyntaxKind.ObjectProperty && !field.optional &&
                       !object_prototype_property(object_member_name(source, field.token)) { required = true; break; }
                    at = field.end;
                }
            }
            if !required { return false; }
        }
    }
    var display = Diagnostics {};
    display.text.append(if empty { "{}" } else { name });
    if array { display.text.append("[]"); }
    report_assignment_difference(checker, source, path, offset, "unknown", display.text, false);
    return true;
}

// For a call returning T & Base, properties supplied by Base are already
// accounted for. Contextually type the remaining property of the argument.
fn check_intersection_call(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                           first: i64, call: const Expression&, offset: i64) -> bool {
    let expressions = checker.expressions;
    if call.optional || call.construct || call.type_arguments != 0 || call.spread_arguments ||
       call.alternate != 1 || expressions[call.right].left < 0 { return false; }
    let object .= expressions[ungroup(expressions, expressions[call.right].left)];
    if object.kind != ExpressionKind.Object || object.left < 0 { return false; }
    let member .= expressions[object.left];
    if member.right >= 0 || member.left < 0 || member.alternate >= 0 || member.token.kind != TokenKind.Identifier { return false; }
    let literal .= expressions[ungroup(expressions, member.left)];
    let actual = literal_type(source, literal.token);
    if literal.kind != ExpressionKind.Leaf || !plain_discriminant_literal(source, literal.token) ||
       (actual != TYPE_STRING && actual != TYPE_BOOLEAN && actual != TYPE_NUMBER) { return false; }
    let index = result_function_target(checker, source, expressions, owner, call.left);
    if index < 0 || checker.values[index].first_overload >= 0 { return false; }
    let function .= checker.declarations[index];
    let nodes = checker.type_members;
    let start = function.type_start;
    if function.generic_count != 1 || function.generic_start + 1 != function.generic_end ||
       nodes[function.generic_start].const_parameter || function.parameter_start + 1 != function.parameter_end ||
       start + 2 != function.type_end || !nodes[start + 1].intersection { return false; }
    let parameter .= checker.parameters[function.parameter_start];
    let token = nodes[function.generic_start].token;
    let name = source[token.start..token.end];
    if parameter.rest || parameter.optional || parameter.type_start + 1 != parameter.type_end ||
       !spells(source, nodes[parameter.type_start].token, name) { return false; }
    let leading = spells(source, nodes[start].token, name);
    if leading == spells(source, nodes[start + 1].token, name) { return false; }
    let base = if leading { start + 1 } else { start };
    let fixed = assertion_interface(checker, source, index, base);
    let target = assertion_interface(checker, source, owner, first);
    if fixed.interface_index < 0 || target.interface_index < 0 { return false; }
    let key = object_member_name(source, member.token);
    var fields: i64[>..<] = [];
    if !constraint_interface_fields(checker, source, checker.declaration_base + target.interface_index, fields) ||
       inherited_property_may_exist(checker, source, checker.declarations, key, fixed.fields) { return false; }
    var property = -1;
    for field in fields {
        let label = object_member_name(source, nodes[field].token);
        if label == key { property = field; }
        else if !nodes[field].optional && !inherited_property_may_exist(checker, source, checker.declarations, label, fixed.fields) {
            return false;
        }
    }
    if property < 0 || nodes[property].optional || nodes[property].end <= property + 1 { return false; }
    let annotation = Span { start: property + 1, end: nodes[property].end };
    let expected = nodes[annotation.start].token;
    var wanted = Diagnostics {};
    var value = Diagnostics {};
    if discriminant_literals(checker, source, annotation) {
        if literal_target_accepts(checker, source, annotation, literal.token) { return false; }
        if literal_type(source, expected) == actual && !append_assignment_literal(source, literal.token, value) { return false; }
        if annotation.start + 1 == annotation.end { append_signature_atom(checker, source, annotation, wanted); }
        else { property_literal_union(checker, source, annotation, wanted); }
        if wanted.text.len == 0 { return false; }
    } else {
        let primitive = primitive_type(source, expected);
        if !signature_atom(checker, annotation) || primitive == actual ||
           (primitive != TYPE_STRING && primitive != TYPE_NUMBER && primitive != TYPE_BOOLEAN) { return false; }
        append_type(wanted, primitive);
    }
    if value.text.len == 0 { append_type(value, actual); }
    var supplied = Diagnostics {};
    if !leading {
        append_token(source, nodes[base].token, supplied.text);
        supplied.text.append(" & ");
    }
    if !append_assignment_record(checker, source, AssignmentRecord { literal: object.left }, supplied,
                                 target.fields, member.left, value.text) { return false; }
    if leading {
        supplied.text.append(" & ");
        append_token(source, nodes[base].token, supplied.text);
    }
    let label = nodes[first].token;
    report_assignment_difference(checker, source, path, offset, supplied.text, source[label.start..label.end], false);
    append_assignment_property_detail(checker, key, value.text, wanted.text);
    return true;
}

// A method taking a callback on T makes distinct primitive instantiations
// incompatible. For a direct reference use its declared instantiation.
// For a call chain use the result of the entire chain, including the final map.
fn check_callback_container_result(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                                   target: Span, value: i64, offset: i64) -> bool {
    let expressions = checker.expressions;
    let input = ungroup(expressions, value);
    let call .= expressions[input];
    let direct = call.kind == ExpressionKind.Leaf && call.token.kind == TokenKind.Identifier;
    var key = call.token;
    if !direct {
        if call.kind != ExpressionKind.Call || call.construct || call.optional || call.spread_arguments ||
           call.alternate != 1 || call.type_arguments != 0 ||
           expressions[ungroup(expressions, expressions[call.right].left)].kind != ExpressionKind.Arrow { return false; }
        let callee .= expressions[ungroup(expressions, call.left)];
        if callee.kind != ExpressionKind.Property || callee.optional { return false; }
        key = callee.token;
    }
    let index = generic_callable_target(checker, source, target);
    if index < 0 { return false; }
    let decl .= checker.declarations[index];
    if !decl.interface_type || decl.generic_count != 1 { return false; }
    let nodes = checker.type_members;
    let required = primitive_type(source, nodes[target.start + 1].token);
    if required != TYPE_NUMBER && required != TYPE_STRING && required != TYPE_BOOLEAN { return false; }
    let fields = declaration_type_shape(nodes, decl);
    if direct {
        if fields.start >= fields.end || nodes[fields.start].end != fields.end { return false; }
        let start, end, _ = expression_annotation(checker, source, checker.declarations, expressions, owner, input);
        if start < 0 || start + 2 != end || generic_callable_target(checker, source, Span { start: start, end: end }) != index ||
           !primitive_constraint(source, nodes, start + 1, end) { return false; }
        key = nodes[fields.start].token;
    }
    let method = single_interface_method(checker, source, fields, object_member_name(source, key));
    let signature = callable_annotation(checker, source, method.start, method.end);
    let first = signature.parameters.start;
    if (signature.generic_count != 1 && !(direct && signature.generic_count == 0)) ||
       first >= signature.parameters.end || nodes[first].end != signature.parameters.end ||
       nodes[first].optional || nodes[first].rest { return false; }
    let callback = callable_annotation(checker, source, first + 1, nodes[first].end);
    let slot = callback.parameters.start;
    if callback.generic_count != 0 || slot >= callback.parameters.end || nodes[slot].end != callback.parameters.end ||
       nodes[slot].optional || nodes[slot].rest ||
       type_parameter_index(source, nodes, Span { start: decl.generic_start, end: decl.generic_end },
                            Span { start: slot + 1, end: nodes[slot].end }) != 0 ||
       type_parameter_index(source, nodes, signature.generics, Span { start: slot + 1, end: nodes[slot].end }) >= 0 {
        return false;
    }
    let view = resolve_declared_type(checker, declared_value_type(checker, source, owner, value, 12));
    if !view.nominal || view.owner != checker.declaration_base + index || view.bindings < 0 { return false; }
    let binding = checker.declared_type_bindings[view.bindings];
    if binding.owner != view.owner { return false; }
    let supplied = declared_primitive_type(checker, binding.argument);
    if supplied == required || (supplied != TYPE_NUMBER && supplied != TYPE_STRING && supplied != TYPE_BOOLEAN) { return false; }
    var from = Diagnostics {};
    var to = Diagnostics {};
    append_token(source, decl.name, from.text);
    from.text.push('<');
    to.text.append(from.text);
    append_type(from, supplied);
    append_type(to, required);
    from.text.push('>');
    to.text.push('>');
    report_assignment_difference(checker, source, path, offset, from.text, to.text, false);
    checker.diagnostics.text.append("  Type '");
    append_type(checker.diagnostics, supplied);
    checker.diagnostics.text.append("' is not assignable to type '");
    append_type(checker.diagnostics, required);
    checker.diagnostics.text.append("'.\n");
    return true;
}

// The annotation of a satisfies expression contextualizes the operand but
// does not replace its type when checking the enclosing assignment.
fn satisfies_literal(checker: Checker&, source: const u8[:], value: const Expression&) -> Expression {
    if value.kind == ExpressionKind.Satisfies && value.left >= 0 {
        let item .= checker.expressions[ungroup(checker.expressions, value.left)];
        if item.kind == ExpressionKind.Leaf && plain_discriminant_literal(source, item.token) &&
           (literal_type(source, item.token) & TYPE_NULLISH) == 0 { return item; }
    }
    return value;
}

fn describe_literal_target(checker: Checker&, source: const u8[:], span: Span, display: Diagnostics&) -> bool {
    if !discriminant_literals(checker, source, span) { return false; }
    if span.start + 1 == span.end { return assignment_literal_text(source, checker.type_members[span.start].token, display); }
    property_literal_union(checker, source, span, display);
    return display.text.len > 0;
}

fn check_satisfies_literal(checker: Checker&, source: const u8[:], path: const u8[:], expression: const Expression&) -> bool {
    let item = satisfies_literal(checker, source, expression);
    if item.kind != ExpressionKind.Leaf || expression.type_start < 0 { return false; }
    let span = Span { start: expression.type_start, end: expression.type_end };
    var target = Diagnostics {};
    var actual = Diagnostics {};
    if !describe_literal_target(checker, source, span, target) || literal_target_accepts(checker, source, span, item.token) ||
       !assignment_literal_text(source, item.token, actual) { return false; }
    seek_diagnostic(checker, source, expression.token.start);
    append_diagnostic_position(checker.diagnostics, path, checker.position);
    checker.diagnostics.text.append("TS1360: Type '");
    checker.diagnostics.text.append(actual.text);
    checker.diagnostics.text.append("' does not satisfy the expected type '");
    checker.diagnostics.text.append(target.text);
    checker.diagnostics.text.append("'.\n");
    checker.failed = true;
    return true;
}

fn append_literal_record(display: Diagnostics&, key: const u8[:], value: const u8[:]) {
    display.text.append("{ ");
    display.text.append(key);
    display.text.append(": ");
    display.text.append(value);
    display.text.append("; }");
}

// A named object has already widened, unlike a fresh return literal which
// receives its context from the generator's return channel.
fn check_generator_record_return(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                                 target: Span, value: i64, offset: i64, asynchronous: bool) -> bool {
    let nodes = checker.type_members;
    if target.start + 3 != target.end || nodes[target.start].kind != TypeSyntaxKind.Object ||
       nodes[target.start].end != target.end || nodes[target.start].base_end != target.end { return false; }
    let member .= nodes[target.start + 1];
    if member.kind != TypeSyntaxKind.ObjectProperty || member.token.kind != TokenKind.Identifier ||
       member.end != target.end || member.optional || member.readonly_property || member.object_accessor != 0 { return false; }
    let expressions = checker.expressions;
    var index = ungroup(expressions, value);
    if asynchronous {
        if expressions[index].kind == ExpressionKind.Unary && spells(source, expressions[index].token, "await") {
            index = ungroup(expressions, expressions[index].left);
        }
        index = resolved_promise_input(checker, source, owner, index);
        if index < 0 { return false; }
        index = ungroup(expressions, index);
    }
    if expressions[index].kind != ExpressionKind.Leaf { return false; }
    let initial = prior_variable_initializer(checker, source, expressions, owner, index, offset, true, false, false, true);
    if initial < 0 || expressions[initial].kind != ExpressionKind.Object { return false; }
    let key = object_member_name(source, member.token);
    var kind = TYPE_UNKNOWN;
    var field = expressions[initial].left;
    while field >= 0 {
        let entry .= expressions[field];
        if entry.left < 0 || entry.alternate >= 0 || entry.token.kind != TokenKind.Identifier { return false; }
        let item .= expressions[ungroup(expressions, entry.left)];
        if item.kind != ExpressionKind.Leaf { return false; }
        let primitive = literal_type(source, item.token);
        if primitive != TYPE_STRING && primitive != TYPE_NUMBER && primitive != TYPE_BOOLEAN { return false; }
        if spells(source, entry.token, key) {
            if kind != TYPE_UNKNOWN { return false; }
            kind = primitive;
        }
        field = entry.right;
    }
    if kind == TYPE_UNKNOWN { return false; }
    let wanted = Span { start: target.start + 2, end: target.end };
    var expected = Diagnostics {};
    if !describe_literal_target(checker, source, wanted, expected) {
        if !signature_atom(checker, wanted) { return false; }
        let primitive = primitive_type(source, nodes[wanted.start].token);
        if primitive == kind || (primitive != TYPE_STRING && primitive != TYPE_NUMBER && primitive != TYPE_BOOLEAN) { return false; }
        append_type(expected, primitive);
    }
    var actual = Diagnostics {};
    var left = Diagnostics {};
    var right = Diagnostics {};
    let given = AssignmentRecord { literal: expressions[initial].left, literal_owner: owner };
    if !append_assignment_record(checker, source, given, left) { return false; }
    append_type(actual, kind);
    append_literal_record(right, key, expected.text);
    report_assignment_difference(checker, source, path, offset, left.text, right.text, false);
    append_assignment_property_detail(checker, key, actual.text, expected.text);
    return true;
}

fn check_satisfies_record(checker: Checker&, source: const u8[:], path: const u8[:],
                          target: Span, value: i64, offset: i64) -> bool {
    let expressions = checker.expressions;
    let nodes = checker.type_members;
    let sat .= expressions[ungroup(expressions, value)];
    if sat.kind != ExpressionKind.Satisfies || sat.left < 0 || sat.type_start < 0 { return false; }
    let object .= expressions[ungroup(expressions, sat.left)];
    if object.kind != ExpressionKind.Object || object.left < 0 { return false; }
    let field .= expressions[object.left];
    if field.right >= 0 || field.left < 0 || field.alternate >= 0 || field.token.kind != TokenKind.Identifier { return false; }
    let key = object_member_name(source, field.token);
    let item .= expressions[ungroup(expressions, field.left)];
    let kind = literal_type(source, item.token);
    if item.kind != ExpressionKind.Leaf || !plain_discriminant_literal(source, item.token) ||
       (kind != TYPE_STRING && kind != TYPE_NUMBER && kind != TYPE_BOOLEAN) { return false; }
    let context = Span { start: sat.type_start, end: sat.type_end };
    for span in [context, target] {
        if span.start + 2 >= span.end || nodes[span.start].kind != TypeSyntaxKind.Object ||
           nodes[span.start].end != span.end || nodes[span.start].base_end != span.end { return false; }
        let member .= nodes[span.start + 1];
        if member.kind != TypeSyntaxKind.ObjectProperty || member.end != span.end || member.object_accessor != 0 ||
           !spells(source, member.token, key) || (span == target && (member.optional || member.readonly_property)) { return false; }
    }
    // Mutable properties widen unless the inner context supplies a
    // corresponding literal type. Boolean is itself a union of literals.
    var preserve = false;
    for i in context.start + 2..context.end {
        let part .= nodes[i];
        if part.kind != TypeSyntaxKind.Name || part.end != i + 1 || part.keyof || part.intersection { return false; }
        if literal_type(source, part.token) == kind || (kind == TYPE_BOOLEAN && spells(source, part.token, "boolean")) {
            preserve = true;
        } else if spells(source, part.token, "unknown") || spells(source, part.token, "any") ||
                  primitive_type(source, part.token) == kind { preserve = false; break; }
        else if primitive_type(source, part.token) == TYPE_UNKNOWN && !plain_discriminant_literal(source, part.token) { return false; }
    }
    let wanted = Span { start: target.start + 2, end: target.end };
    var expected = Diagnostics {};
    var actual = Diagnostics {};
    var wide = Diagnostics {};
    append_type(wide, kind);
    if preserve {
        if !assignment_literal_text(source, item.token, actual) { return false; }
    } else { actual.text.append(wide.text); }
    let literal = describe_literal_target(checker, source, wanted, expected);
    if literal {
        if preserve && literal_target_accepts(checker, source, wanted, item.token) { return false; }
    } else {
        if !signature_atom(checker, wanted) { return false; }
        let primitive = primitive_type(source, nodes[wanted.start].token);
        if primitive == kind || (primitive != TYPE_STRING && primitive != TYPE_NUMBER && primitive != TYPE_BOOLEAN) { return false; }
        append_type(expected, primitive);
    }
    var left = Diagnostics {};
    var right = Diagnostics {};
    append_literal_record(left, key, actual.text);
    append_literal_record(right, key, expected.text);
    report_assignment_difference(checker, source, path, offset, left.text, right.text, false);
    append_assignment_property_detail(checker, key, if literal { actual.text } else { wide.text }, expected.text);
    return true;
}

// keyof sees the public instance surface, even inside the declaring class.
// Only reduce a finite key set when the complete inheritance chain is known.
fn check_class_key_literal(checker: Checker&, source: const u8[:], path: const u8[:], syntax: TypeSyntax,
                           value: i64, offset: i64) -> bool {
    let node .= checker.expressions[ungroup(checker.expressions, value)];
    if node.kind != ExpressionKind.Leaf || (node.token.kind != TokenKind.String && node.token.kind != TokenKind.Number) {
        return false;
    }
    let name = object_member_name(source, syntax.token);
    let local = get(checker.aliases, name);
    if local == null || !checker.declarations[local].class_declaration || checker.declarations[local].generic_count != 0 ||
       declared_type_parameter(checker, source, name) { return false; }
    let origin = checker.declaration_base + local;
    let _, indexed, _ = class_index_signature(checker, source, origin, false, TYPE_NUMBER, "", false);
    if indexed { return false; }
    collect_class_members(checker, origin);
    if !checker.class_members_complete { return false; }
    let input = object_member_name(source, node.token);
    var single = -1;
    var multiple = false;
    var closest = -1;
    var best = (input.len * 2 / 5 + 1) * 10;
    let members = checker.class_members[checker.class_members_range.start..checker.class_members_range.end];
    for &member, index in members {
        if member.static_member || member.visibility != 0 { continue; }
        let key = member.name;
        if key.len == 0 || decimal_index_name(key) { return false; }
        if key[0] == '#' { continue; }
        for byte in key { if byte == '"' || byte == '\\' { return false; } }
        if key == input { return false; }
        if single < 0 { single = index; }
        else if key != members[single].name { multiple = true; }
        if node.token.kind == TokenKind.String {
            let distance = property_spelling_distance(input, key, best);
            if distance < best { best = distance; closest = index; }
        }
    }
    var actual = Diagnostics {};
    if !assignment_literal_text(source, node.token, actual) { return false; }
    var expected = Diagnostics {};
    if single < 0 { expected.text.append("never"); }
    else if !multiple {
        expected.text.push('"'); expected.text.append(members[single].name); expected.text.push('"');
    } else {
        expected.text.append("keyof ");
        expected.text.append(name);
        if closest >= 0 {
            var suggestion = Diagnostics {};
            suggestion.text.push('"'); suggestion.text.append(members[closest].name); suggestion.text.push('"');
            report_spelling_suggestion(checker, source, path, offset, actual.text, expected.text, suggestion.text);
            return true;
        }
    }
    report_assignment_difference(checker, source, path, offset, actual.text, expected.text, false);
    return true;
}

// Recover the widened property of an inferred object or homogeneous array.
// Const assertions instead preserve each readonly field and tuple position.
fn inferred_record_source(checker: Checker&, source: const u8[:], initial: i64, display: Diagnostics&) -> Token, Token, bool, bool {
    let expressions = checker.expressions;
    let assertion .= expressions[ungroup(expressions, initial)];
    let frozen = assertion.kind == ExpressionKind.ConstAssertion;
    let index = ungroup(expressions, if frozen { assertion.left } else { initial });
    let array = expressions[index].kind == ExpressionKind.Array;
    var entry = if array { expressions[index].left } else { index };
    let empty = Token { kind: TokenKind.End, start: 0, end: 0, line_break: false };
    var key = empty;
    var value = empty;
    var count = 0;
    if array && frozen { display.text.append("readonly ["); }
    while entry >= 0 {
        if array && (expressions[entry].left < 0 || spells(source, expressions[entry].token, "...")) { break; }
        let object .= expressions[if array { ungroup(expressions, expressions[entry].left) } else { entry }];
        if object.kind != ExpressionKind.Object || object.left < 0 { break; }
        let field .= expressions[object.left];
        if field.left < 0 || field.right >= 0 || field.alternate >= 0 || field.token.kind != TokenKind.Identifier { break; }
        let item .= expressions[ungroup(expressions, field.left)];
        let kind = literal_type(source, item.token);
        if item.kind != ExpressionKind.Leaf || !plain_discriminant_literal(source, item.token) ||
           (kind != TYPE_STRING && kind != TYPE_NUMBER && kind != TYPE_BOOLEAN) { break; }
        let name = object_member_name(source, field.token);
        if count > 0 && (!spells(source, key, name) || kind != literal_type(source, value)) { break; }
        key = field.token;
        value = item.token;
        if frozen {
            if count > 0 { display.text.append(", "); }
            display.text.append("{ readonly ");
            display.text.append(name);
            display.text.append(": ");
            if !assignment_literal_text(source, value, display) { break; }
            display.text.append("; }");
        } else if count == 0 { append_literal_record(display, name, primitive_name(kind)); }
        count += 1;
        entry = if array { expressions[entry].right } else { -1 };
    }
    if entry >= 0 || count == 0 { return empty, empty, false, false; }
    if array { display.text.append(if frozen { "]" } else { "[]" }); }
    return key, value, frozen, array;
}

fn check_qualified_record(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                          span: Span, value: i64, offset: i64) -> bool {
    let nodes = checker.type_members;
    let head .= nodes[span.start];
    let tuple = head.kind == TypeSyntaxKind.Tuple;
    if !tuple && head.kind != TypeSyntaxKind.Qualified { return false; }
    if head.keyof || head.readonly_start >= 0 || (tuple && (head.base_end != span.end || head.end != span.end ||
       spells(source, head.token, "readonly"))) { return false; }
    if checker.expressions[ungroup(checker.expressions, value)].kind != ExpressionKind.Leaf { return false; }
    var at = if tuple { span.start + 1 } else { span.start };
    var parts = [-1, -1];
    var count = 0;
    while at < span.end {
        if count == 2 { return false; }
        let part .= nodes[at];
        let start = if tuple { at + 1 } else { at };
        if start + 2 != part.end || part.optional || part.rest || part.intersection ||
           nodes[start].kind != TypeSyntaxKind.Qualified || nodes[start].end != part.end ||
           nodes[start].base_end != part.end || nodes[start].arguments != 0 || nodes[start].keyof { return false; }
        parts[count] = start;
        count += 1;
        at = part.end;
    }
    if count == 0 { return false; }
    let input = ungroup(checker.expressions, value);
    let initial = prior_variable_initializer(checker, source, checker.expressions, owner, input,
                                             checker.expressions[input].token.start, true, false, false, true);
    if initial < 0 { return false; }
    var supplied = Diagnostics {};
    let key, literal, frozen, array = inferred_record_source(checker, source, initial, supplied);
    if key.end <= key.start || literal.end <= literal.start { return false; }
    let name = object_member_name(source, key);
    let kind = literal_type(source, literal);
    // Disambiguate only the outer display. A nested property error describes
    // one alias in isolation. Equal alias names retain declaration order
    // in a union. Tuples always retain the written element order.
    var collision = count == 2 && spells(source, nodes[parts[0]+1].token, object_member_name(source, nodes[parts[1]+1].token));
    if count == 2 && !tuple {
        var reverse = false;
        if collision {
            let left = local_record_declaration(checker, source, Span { start: parts[0], end: parts[0]+2 }, owner);
            let right = local_record_declaration(checker, source, Span { start: parts[1], end: parts[1]+2 }, owner);
            if left < 0 || right < 0 { return false; }
            if left == right { count = 1; collision = false; }
            reverse = left > right;
        } else {
            reverse = compare(object_member_name(source, nodes[parts[0]+1].token),
                              object_member_name(source, nodes[parts[1]+1].token)) > 0;
        }
        if reverse {
            let temp = parts[0];
            parts[0] = parts[1];
            parts[1] = temp;
        }
    }
    var target = Diagnostics {};
    var expected = Diagnostics {};
    var booleans: u8 = 0;
    var exact = false;
    if tuple { target.text.append("["); }
    for i in count {
        let start = parts[i];
        let record = annotated_record(checker, source, owner, start, start + 2);
        let field = record.fields.start;
        if field + 2 != record.fields.end || record.parameters.start < record.parameters.end ||
           record.interface_index >= 0 || nodes[field].kind != TypeSyntaxKind.ObjectProperty ||
           nodes[field].optional || nodes[field].object_accessor != 0 || !spells(source, nodes[field].token, name) ||
           !signature_atom(checker, Span { start: field + 1, end: field + 2 }) { return false; }
        if i > 0 { target.text.append(if tuple { ", " } else { " | " }); }
        if collision {
            append_token(source, nodes[start].token, target.text);
            target.text.append(".");
        }
        append_token(source, nodes[start+1].token, target.text);
        if array || tuple { continue; }
        let token = nodes[field+1].token;
        exact = plain_discriminant_literal(source, token);
        if exact {
            if frozen && literal_target_accepts(checker, source, Span { start: field+1, end: field+2 }, literal) { return false; }
            if spells(source, token, "true") { booleans |= BOOLEAN_TRUE; }
            if spells(source, token, "false") { booleans |= BOOLEAN_FALSE; }
            if i + 1 == count && !assignment_literal_text(source, token, expected) { return false; }
        } else {
            let primitive = primitive_type(source, token);
            if primitive == kind || (primitive != TYPE_STRING && primitive != TYPE_NUMBER && primitive != TYPE_BOOLEAN) { return false; }
            if i + 1 == count { append_type(expected, primitive); }
        }
    }
    if tuple {
        target.text.append("]");
        var detail = Diagnostics {};
        if array && !frozen && !tuple_assignment_difference(checker, source, AssignmentTuple { unbounded: true },
            tuple_shape(checker, source, span, -1, false), detail) { return false; }
        return report_tuple_difference(checker, source, path, offset, supplied, target, detail, array && frozen, false);
    }
    if array {
        if contains_sorted_name(ARRAY_MEMBERS, name) || object_prototype_property(name) ||
           contains(checker.aliases, "Array") || contains(checker.aliases, "ReadonlyArray") { return false; }
        if count == 1 {
            seek_diagnostic(checker, source, offset);
            let missing = [Span { start: key.start, end: key.end }];
            report_missing_required_properties(checker.diagnostics, path, checker.position, supplied.text, target.text,
                                               source, missing[..]);
            checker.failed = true;
        } else { report_assignment_difference(checker, source, path, offset, supplied.text, target.text, false); }
        return true;
    }
    if kind == TYPE_BOOLEAN && booleans == BOOLEAN_BOTH { return false; }
    var actual = Diagnostics {};
    if exact && frozen {
        if !assignment_literal_text(source, literal, actual) { return false; }
    } else { append_type(actual, kind); }
    report_assignment_difference(checker, source, path, offset, supplied.text, target.text, false);
    if count > 1 { append_assignment_detail(checker.diagnostics, supplied.text, object_member_name(source, nodes[parts[count-1]+1].token)); }
    append_assignment_property_detail(checker, name, actual.text, expected.text, if count > 1 { "  " } else { "" });
    return true;
}

// An open type parameter leaves the conditional part of the intersection
// deferred, even when the constraint satisfies the test. Compare the fixed
// property first, then explain the unresolved branch with the substituted name.
fn check_deferred_record(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                         first: i64, value: i64, offset: i64) -> bool {
    let expressions = checker.expressions;
    let literal .= expressions[ungroup(expressions, value)];
    let nodes = checker.type_members;
    let target .= nodes[first];
    if literal.kind != ExpressionKind.Object || literal.left < 0 || target.keyof || target.arguments != 1 ||
       target.base_end != first + 2 || target.end != target.base_end { return false; }
    let parameter = assignment_type_parameter(checker, source, first+1, first+2);
    if parameter < 0 { return false; }
    let site = type_view_declaration(checker, source, TypeView { syntax: Span { start: first, end: first+2 }, owner: owner });
    if site < 0 { return false; }
    let alias .= checker.declarations[site];
    let base = alias.type_start;
    let group = base + 3;
    let yes = group + 4;
    let no = yes + 3;
    if !alias.alias || alias.generic_count != 1 || no + 3 != alias.type_end ||
       nodes[base].kind != TypeSyntaxKind.Object || nodes[base].end != group ||
       nodes[group].kind != TypeSyntaxKind.Group || !nodes[group].intersection || nodes[group].end != alias.type_end ||
       nodes[group+2].kind != TypeSyntaxKind.Conditional || nodes[group+2].base_end != yes ||
       nodes[group+2].arguments != no || nodes[group+2].end != alias.type_end { return false; }
    for i in [base, yes, no] {
        if nodes[i].kind != TypeSyntaxKind.Object || nodes[i].base_end != i+3 ||
           nodes[i+1].kind != TypeSyntaxKind.ObjectProperty || nodes[i+1].token.kind != TokenKind.Identifier ||
           nodes[i+1].readonly_property || nodes[i+1].optional != (i == no) ||
           !signature_atom(checker, Span { start: i+2, end: i+3 }) { return false; }
    }
    let variable = object_member_name(source, nodes[alias.generic_start].token);
    let key = object_member_name(source, nodes[base+1].token);
    let field = object_member_name(source, nodes[yes+1].token);
    let fallback = object_member_name(source, nodes[no+2].token);
    let test = object_member_name(source, nodes[group+3].token);
    let required = primitive_type(source, nodes[base+2].token);
    if key == field || !spells(source, nodes[no+1].token, field) ||
       !spells(source, nodes[group+1].token, variable) || !spells(source, nodes[yes+2].token, variable) ||
       (fallback != variable && fallback != "undefined" && fallback != "null" && fallback != "never") ||
       (test != "object" && test != "string" && test != "number" && test != "boolean") ||
       (required != TYPE_STRING && required != TYPE_NUMBER && required != TYPE_BOOLEAN) { return false; }
    let name = object_member_name(source, nodes[first+1].token);
    var actual = Diagnostics {};
    actual.text.push('{');
    var fixed = TYPE_UNKNOWN;
    var at = literal.left;
    while at >= 0 {
        let part .= expressions[at];
        if part.left < 0 || part.alternate >= 0 || part.token.kind != TokenKind.Identifier || actual.text.len > 140 {
            return false;
        }
        let property = object_member_name(source, part.token);
        if object_literal_property(source, expressions, literal.left, property) != part.left { return false; }
        actual.text.push(' ');
        append_token(source, part.token, actual.text);
        actual.text.append(": ");
        let index = ungroup(expressions, part.left);
        let child .= expressions[index];
        if child.kind == ExpressionKind.Leaf {
            let types = literal_type(source, child.token);
            if property == key { fixed = types; }
            if types == TYPE_BOOLEAN && property == key && required == TYPE_BOOLEAN {
                append_token(source, child.token, actual.text);
            } else if types != TYPE_UNKNOWN { append_type(actual, types); }
            else if undefined_guard(checker, source, checker.declarations[owner], expressions, index) {
                actual.text.append("undefined");
            } else {
                let id = object_member_name(source, child.token);
                if child.token.kind != TokenKind.Identifier || local_reference(checker, index) >= 0 ||
                   arrow_parameter(checker, source, expressions, owner, id) >= 0 { return false; }
                let slot = find_parameter(checker, source, checker.declarations[owner], id);
                if slot < 0 { return false; }
                let input .= checker.parameters[slot];
                if input.optional || input.rest || assignment_type_parameter(checker, source, input.type_start, input.type_end) != parameter ||
                   !unrefined_object_receiver(checker, source, checker.declarations, expressions, owner, index) { return false; }
                actual.text.append(name);
            }
        } else if child.kind == ExpressionKind.Object && child.left < 0 { actual.text.append("{}"); }
        else { return false; }
        actual.text.push(';');
        at = part.right;
    }
    if fixed == TYPE_UNKNOWN || (fixed & TYPE_NULLISH) != 0 { return false; }
    actual.text.append(" }");
    var wanted = Diagnostics {};
    append_token(source, target.token, wanted.text);
    wanted.text.push('<'); wanted.text.append(name); wanted.text.push('>');
    report_assignment_difference(checker, source, path, offset, actual.text, wanted.text, false);
    var part = Diagnostics {};
    if fixed != required {
        let expected = object_member_name(source, nodes[base+2].token);
        append_literal_record(part, key, expected);
        append_assignment_detail(checker.diagnostics, actual.text, part.text);
        var found = Diagnostics {};
        append_type(found, fixed);
        append_assignment_property_detail(checker, key, found.text, expected, "  ");
        return true;
    }
    part.text.append(name);
    part.text.append(" extends "); part.text.append(test); part.text.append(" ? ");
    append_literal_record(part, field, name);
    part.text.append(" : { "); part.text.append(field); part.text.append("?: ");
    let optional = checker.strict_null_checks && !checker.exact_optional_property_types;
    if fallback == "never" && optional { part.text.append("undefined"); }
    else {
        part.text.append(if fallback == variable { name } else { fallback });
        if optional && fallback != "undefined" { part.text.append(" | undefined"); }
    }
    part.text.append("; }");
    append_assignment_detail(checker.diagnostics, actual.text, part.text);
    return true;
}

fn check_method_input_assignment(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                                 first: i64, value: i64, offset: i64) -> bool {
    let node .= checker.type_members[first];
    if node.kind != TypeSyntaxKind.Name || node.keyof || node.token.kind != TokenKind.Identifier { return false; }
    let target = local_record_declaration(checker, source, Span { start: first, end: first + 1 }, owner);
    if target < 0 || !checker.declarations[target].interface_type { return false; }
    let expressions = checker.expressions;
    var index = ungroup(expressions, value);
    if expressions[index].kind == ExpressionKind.Leaf && expressions[index].token.kind == TokenKind.Identifier {
        let annotation = literal_reference_annotation(checker, source, owner, index);
        if annotation.start < annotation.end { return false; }
        let initial = prior_variable_initializer(checker, source, expressions, owner, index, expressions[index].token.start, false);
        if initial < 0 { return false; }
        index = ungroup(expressions, initial);
    }
    let call .= expressions[index];
    if !call.construct || call.type_arguments != 1 { return false; }
    let local = class_value_origin(checker, source, expressions, owner, call.left) - checker.declaration_base;
    if local < 0 || local >= checker.declarations.len { return false; }
    return check_generic_method_input(checker, source, path, local, target,
                                      Span { start: call.type_start, end: call.type_end }, offset);
}

// K and `${K}` retain different identities even with a finite string
// constraint. In the reverse direction each value fits the constraint,
// but may be outside the subtype chosen by the caller.
fn check_template_key_assignment(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                                 target: Span, value: i64, offset: i64) -> bool {
    let node .= checker.expressions[ungroup(checker.expressions, value)];
    var input = Span { start: node.type_start, end: node.type_end };
    if node.kind == ExpressionKind.Leaf {
        let start, end, _ = expression_annotation(checker, source, checker.declarations, checker.expressions, owner, value);
        input = Span { start: start, end: end };
    } else if node.kind != ExpressionKind.TypeAssertion { return false; }
    if input.start < 0 || input.start >= input.end { return false; }
    let reverse = target.start + 1 == target.end;
    let plain = if reverse { target } else { input };
    let wrapped = if reverse { input } else { target };
    let nodes = checker.type_members;
    if !signature_atom(checker, plain) ||
       !single_template_parameter(checker, source, wrapped, nodes[plain.start].token) { return false; }
    let parameter = assignment_type_parameter(checker, source, plain.start, plain.end);
    if parameter < 0 { return false; }
    let constraint = parameter_constraint(checker, parameter);
    var domain = Diagnostics {};
    var first = Diagnostics {};
    if signature_atom(checker, constraint) && spells(source, nodes[constraint.start].token, "string") {
        domain.text.append("string");
        first.text.append("string");
    } else {
        var keys: Token[>..<] = [];
        if !template_constraint_keys(checker, source, constraint, keys, domain) { return false; }
        for key in keys { if key.kind != TokenKind.String { return false; } }
        append_jsx_string_literal(source, keys[0], first);
    }
    let name = object_member_name(source, nodes[parameter].token);
    var wrapped_name = Diagnostics {};
    append_parameter_template(source, nodes[parameter].token, wrapped_name);
    let message = checker.diagnostics;
    if !reverse {
        report_assignment_difference(checker, source, path, offset, name, wrapped_name.text, false);
        append_template_key_detail(message, wrapped_name.text, domain.text, first.text, "");
        return true;
    }
    report_assignment_difference(checker, source, path, offset, wrapped_name.text, name, false);
    append_parameter_mismatch(message, wrapped_name.text, name, domain.text);
    message.text.append("  ");
    append_assignment_detail(message, domain.text, name);
    message.text.append("    ");
    append_parameter_mismatch(message, domain.text, name, domain.text);
    if first.text.len < domain.text.len {
        message.text.append("      ");
        append_assignment_detail(message, first.text, name);
        message.text.append("        ");
        append_parameter_mismatch(message, first.text, name, domain.text);
    }
    return true;
}

// Readonly preserves optionality, including when it wraps a Partial.
fn utility_parameter(checker: Checker&, source: const u8[:], syntax: Span, display: Diagnostics&) -> i64, bool {
    var current = syntax;
    var partial = false;
    while current.start + 1 < current.end {
        let head .= checker.type_members[current.start];
        if head.arguments != 1 { return -1, false; }
        let operand = property_utility_operand(checker, source, current, true);
        if operand.start >= operand.end { return -1, false; }
        partial = partial || spells(source, head.token, "Partial");
        append_token(source, head.token, display.text);
        display.text.push('<');
        current = operand;
    }
    let parameter = index_type_parameter(checker, source, current.start, current.end);
    if parameter < 0 { return -1, false; }
    append_token(source, checker.type_members[current.start].token, display.text);
    for _ in current.start - syntax.start { display.text.push('>'); }
    return parameter, partial;
}

fn check_readonly_assignment(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                             target: Span, value: i64, offset: i64) -> bool {
    let input = ungroup(checker.expressions, value);
    let expression .= checker.expressions[input];
    if expression.kind != ExpressionKind.Leaf || expression.token.kind != TokenKind.Identifier { return false; }
    let first, last, _ = expression_annotation(checker, source, checker.declarations, checker.expressions, owner, input);
    if first < 0 || first + 1 >= last { return false; }
    var wanted = Diagnostics {};
    let parameter, optional = utility_parameter(checker, source, target, wanted);
    if parameter < 0 || optional { return false; }
    var supplied = Diagnostics {};
    let other, partial = utility_parameter(checker, source, Span { start: first, end: last }, supplied);
    if other != parameter || !partial { return false; }
    var exact = false;
    if checker.exact_optional_property_types && checker.strict_null_checks {
        let bound = parameter_constraint(checker, parameter);
        let start, end = object_member_span(checker, source, checker.declarations, bound.start, bound.end);
        var at = start;
        while at < end {
            let field .= checker.type_members[at];
            if field.optional && exact_optional_key(checker, source, field) { exact = true; break; }
            at = field.end;
        }
    }
    report_assignment_difference(checker, source, path, offset, supplied.text, wanted.text, false, exact);
    return true;
}

fn check_annotated_assignment(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                              first: i64, last: i64, value: i64, actual: u8, offset: i64, constant: bool = false) -> bool {
    if first < 0 || last <= first { return false; }
    if owner >= 0 && value >= 0 && checker.type_members[first].kind == TypeSyntaxKind.Generic &&
       spells(source, checker.type_members[first].token, "Readonly") &&
       check_readonly_assignment(checker, source, path, owner, Span { start: first, end: last }, value, offset) { return true; }
    if owner >= 0 && value >= 0 && first + 1 == last &&
       (checker.type_members[first].kind == TypeSyntaxKind.Query || actual == TYPE_UNKNOWN) &&
       check_self_return_assignment(checker, source, path, owner, first, value, actual, offset) { return true; }
    if owner >= 0 && value >= 0 &&
       ((first + 2 == last && checker.type_members[first].kind == TypeSyntaxKind.Template) ||
        (first + 1 == last && checker.type_members[first].kind == TypeSyntaxKind.Name &&
         index_type_parameter(checker, source, first, last) >= 0)) &&
       check_template_key_assignment(checker, source, path, owner, Span { start: first, end: last }, value, offset) {
        return true;
    }
    if checker.has_class_binding && owner >= 0 && value >= 0 && first + 1 == last &&
       check_method_input_assignment(checker, source, path, owner, first, value, offset) { return true; }
    if owner >= 0 && value >= 0 && checker.type_members[first].kind == TypeSyntaxKind.Generic &&
       check_indexed_pair(checker, source, path, owner, Span { start: first, end: last }, value, offset) { return true; }
    if owner >= 0 && value >= 0 && first + 2 == last && checker.type_members[first].kind == TypeSyntaxKind.Generic &&
       check_deferred_record(checker, source, path, owner, first, value, offset) { return true; }
    if checker.namespace_declarations.count > 0 && owner >= 0 && value >= 0 &&
       check_qualified_record(checker, source, path, owner, Span { start: first, end: last }, value, offset) { return true; }
    if checker.has_class_binding && value >= 0 && first + 1 == last && checker.type_members[first].keyof &&
       checker.type_members[first].kind == TypeSyntaxKind.Name &&
       check_class_key_literal(checker, source, path, checker.type_members[first], value, offset) { return true; }
    if value >= 0 && checker.type_members[first].kind == TypeSyntaxKind.Object &&
       check_satisfies_record(checker, source, path, Span { start: first, end: last }, value, offset) { return true; }
    if owner >= 0 && value >= 0 && first + 2 == last && checker.type_members[first].kind == TypeSyntaxKind.Generic &&
       check_callback_container_result(checker, source, path, owner, Span { start: first, end: last }, value, offset) {
        return true;
    }
    if owner >= 0 && value >= 0 && actual == TYPE_UNKNOWN && first + 2 == last &&
       checker.type_members[first].kind == TypeSyntaxKind.Generic &&
       check_interface_arguments(checker, source, path, owner, first, value, offset) { return true; }
    if value >= 0 && check_this_type_input(checker, source, path, first, last, actual, offset, false) { return true; }
    if checker.has_class_binding && value >= 0 && actual == TYPE_UNKNOWN && first + 2 == last &&
       checker.expressions[ungroup(checker.expressions, value)].kind == ExpressionKind.Property {
        let parent = class_this_owner(checker, source, checker.expressions, owner);
        let target = member_instance(checker, source, Span { start: first, end: last }, parent, Span { start: 0, end: 0 }, true);
        if check_member_instance_write(checker, source, path, owner, target, value, offset) { return true; }
    }
    if value >= 0 && first + 1 == last && check_symbol_assignment(checker, source, path, owner, first,
                                                                   value, actual, offset, constant) { return true; }
    if check_literal_target(checker, source, path, owner, Span { start: first, end: last }, value, actual, offset) { return true; }
    if check_array_assignment(checker, source, path, owner, Span { start: first, end: last }, value, actual, offset) { return true; }
    if check_signature_assignment(checker, source, path, owner, Span { start: first, end: last }, value, actual, offset) { return true; }
    if actual == TYPE_UNKNOWN && owner >= 0 && value >= 0 && first + 3 <= last &&
       check_dictionary_record(checker, source, path, owner, first, last, value, offset) { return true; }
    if actual == TYPE_STRING && first + 1 == last && checker.strict_null_checks &&
       checker.type_members[first].kind == TypeSyntaxKind.Name {
        let target = annotated_record(checker, source, owner, first, last);
        if requires_successful_match(checker, source, target) {
            report_assignment_difference(checker, source, path, offset, "string",
                object_member_name(source, checker.declarations[target.interface_index].name), false);
            return true;
        }
    }
    if check_object_requirement(checker, source, path, first, last, actual, offset, false, owner, value) { return true; }
    if actual == TYPE_UNKNOWN && value >= 0 {
        if check_unknown_assignment(checker, source, path, owner, first, last, value, offset) { return true; }
        let expression .= checker.expressions[ungroup(checker.expressions, value)];
        if owner >= 0 && expression.kind == ExpressionKind.Object {
            check_index_literal_values(checker, source, path, owner, Span { start: first, end: last }, expression);
        }
        if first + 1 == last && checker.type_members[first].kind == TypeSyntaxKind.Name {
            if expression.kind == ExpressionKind.Call &&
               check_intersection_call(checker, source, path, owner, first, expression, offset) { return true; }
            let target = checker.type_members[first].token;
            let primitive = primitive_type(source, target);
            if owner >= 0 && primitive == TYPE_NEVER && !checker.type_members[first].keyof &&
               expression.kind == ExpressionKind.Leaf && expression.token.kind == TokenKind.Identifier &&
               unrefined_object_receiver(checker, source, checker.declarations, checker.expressions, owner, value) {
                let start, end, _ = expression_annotation(checker, source, checker.declarations, checker.expressions, owner, value);
                if start < end && untyped_annotation(checker, source, start, end, false) {
                    seek_diagnostic(checker, source, offset);
                    report_named_type_mismatch(checker.diagnostics, path, checker.position, "any", "never");
                    checker.failed = true;
                    return true;
                }
            }
            if checker.has_request_context && check_request_assignment(checker, source, path, owner, value, offset,
                                                                         target, primitive) { return true; }
            if (primitive & (TYPE_STRING | TYPE_BOOLEAN | TYPE_NUMBER | TYPE_BIGINT)) != 0 {
                if check_class_primitive_target(checker, source, path, owner, value, primitive, offset) { return true; }
                let instance = awaited_class_instance(checker, source, owner, value);
                if instance.owner >= 0 {
                    let declaration .= checker.all_declarations[instance.owner];
                    if declaration.generic_count == 0 && !declaration.anonymous {
                        let text = declared_type_source(checker, instance.file);
                        seek_diagnostic(checker, source, offset);
                        report_named_type_mismatch(checker.diagnostics, path, checker.position,
                            text[declaration.name.start..declaration.name.end], source[target.start..target.end]);
                        checker.failed = true;
                        return true;
                    }
                }
            }
        }
        if expression.kind == ExpressionKind.Property && last == first + 1 && checker.type_members[first].kind == TypeSyntaxKind.Name {
            let key = guarded_unknown_key(checker, source, owner, expression.left);
            let target = checker.type_members[first].token;
            if key >= 0 && spells(source, expression.token, object_member_name(source, checker.expressions[key].token)) &&
               primitive_type(source, target) != TYPE_UNKNOWN {
                seek_diagnostic(checker, source, offset);
                report_named_type_mismatch(checker.diagnostics, path, checker.position, "unknown", source[target.start..target.end]);
                checker.failed = true;
                return true;
            }
        }
        if expression.kind == ExpressionKind.Array {
            return check_tuple_literal(checker, source, path, Span { start: first, end: last }, expression.left, offset, owner);
        }
        if (expression.kind == ExpressionKind.Leaf || expression.kind == ExpressionKind.Property ||
           expression.kind == ExpressionKind.Object || expression.kind == ExpressionKind.Call) &&
           check_record_assignment(checker, source, path, owner, -1, value, offset, first, last) { return true; }
    }
    if actual == TYPE_UNKNOWN && check_nullable_object_assignment(checker, source, path, owner,
        Span { start: first, end: last }, value, offset) { return true; }
    if check_nullish_structure(checker, source, path, owner, Span { start: first, end: last }, actual, offset) { return true; }
    return check_parameter_assignment(checker, source, path, owner, first, last, value, actual, offset);
}

// A getter describes reads. For writes through an intersection collect the
// setter parameter or writable field from each constituent independently.
fn constituent_write_annotation(checker: Checker&, source: const u8[:], receiver: Span, key: const u8[:]) -> Span {
    let empty = Span { start: 0, end: 0 };
    let first, last = object_member_span(checker, source, checker.declarations, receiver.start, receiver.end);
    if first < last {
        let start, end = own_property_annotation(checker, source, key, first, last);
        if start >= end { return empty; }
        let field .= checker.type_members[start - 1];
        if field.optional || field.readonly_property { return empty; }
        if field.object_accessor == 'g' {
            let setter = field.argument_end;
            if setter <= 0 { return empty; }
            return Span { start: setter, end: checker.type_members[setter - 1].end };
        }
        return Span { start: start, end: end };
    }
    let origin, array, _ = assignment_class(checker, source, receiver);
    if origin < 0 || array { return empty; }
    let parent = origin - checker.declaration_base;
    for i in parent + 1..parent + 1 + checker.declarations[parent].class_member_count {
        let field .= checker.declarations[i];
        if field.static_member || field.static_block || field.computed_key >= 0 || field.accessor == 'g' ||
           object_member_name(source, field.name) != key { continue; }
        let visibility, readonly = member_modifiers(source, field.statement_start, field.name.start);
        if visibility != 0 || readonly || scan_spells(source, field.name.end, "?") { return empty; }
        if field.accessor == 's' {
            let slot = setter_parameter(source, checker.parameters, field);
            if slot >= field.parameter_end { return empty; }
            let parameter .= checker.parameters[slot];
            return Span { start: parameter.type_start, end: parameter.type_end };
        }
        if field.function_declaration { return empty; }
        return Span { start: field.type_start, end: field.type_end };
    }
    return empty;
}

// An intersection permits an undefined write only when every declaration
// of the property permits it. Keep the named object for the diagnostic.
fn check_exact_object_write(checker: Checker&, source: const u8[:], path: const u8[:], receiver: Span,
                            key: const u8[:], dot: bool, actual: u8, offset: i64) -> bool {
    let nodes = checker.type_members;
    var name = source[0..0];
    var optional = true;
    var accepts_undefined = true;
    var at = receiver.start;
    while at < receiver.end {
        let part .= nodes[at];
        if part.end <= at || part.end > receiver.end || (at != receiver.start && !part.intersection) { return false; }
        let first, last = object_member_span(checker, source, checker.declarations, at, part.end);
        if first >= last { return false; }
        let start, end = own_property_annotation(checker, source, key, first, last);
        if start >= end { return false; }
        let field .= nodes[start - 1];
        if field.readonly_property || field.object_accessor != 0 { return false; }
        optional = optional && field.optional;
        var object = -1;
        var undef = false;
        for i in start..end {
            let item .= nodes[i];
            if item.kind != TypeSyntaxKind.Name || item.end != i + 1 || item.base_end != item.end ||
               item.keyof || item.intersection { return false; }
            if spells(source, item.token, "undefined") { undef = true; }
            else if object < 0 { object = i; }
            else { return false; }
        }
        if object < 0 || !structural_target(checker, source, Span { start: object, end: object + 1 }) { return false; }
        let token = nodes[object].token;
        if name.len > 0 && !spells(source, token, name) { return false; }
        name = source[token.start..token.end];
        accepts_undefined = accepts_undefined && undef;
        at = part.end;
    }
    if accepts_undefined || name.len == 0 { return false; }
    seek_diagnostic(checker, source, offset);
    if optional && dot && actual == TYPE_UNDEFINED {
        report_exact_optional_write(checker.diagnostics, path, checker.position, actual, TYPE_UNKNOWN, "", name);
    } else {
        report_named_type_mismatch(checker.diagnostics, path, checker.position, primitive_name(actual), name);
    }
    checker.failed = true;
    return true;
}

fn check_intersection_write(checker: Checker&, source: const u8[:], path: const u8[:], receiver: Span,
                            key: const u8[:], input: const Expression&, actual: u8, offset: i64) -> bool {
    if input.kind != ExpressionKind.Leaf || !plain_discriminant_literal(source, input.token) ||
       actual != literal_type(source, input.token) || actual == TYPE_NULL { return false; }
    let nodes = checker.type_members;
    let second = nodes[receiver.start].end;
    if second <= receiver.start || second >= receiver.end || !nodes[second].intersection { return false; }
    var broad = TYPE_NUMBER | TYPE_STRING | TYPE_BOOLEAN;
    var literals: Token[>..<] = [];
    var parts: Span[>..<] = [];
    var at = receiver.start;
    while at < receiver.end {
        let part .= nodes[at];
        if part.end <= at || part.end > receiver.end || (at != receiver.start && !part.intersection) { return false; }
        let span = constituent_write_annotation(checker, source, Span { start: at, end: part.end }, key);
        if span.start >= span.end { return false; }
        var types = TYPE_UNKNOWN;
        var yes = false;
        var no = false;
        for i in span.start..span.end {
            let item .= nodes[i];
            if item.kind != TypeSyntaxKind.Name || item.end != i + 1 || item.base_end != item.end ||
               item.keyof || item.intersection { return false; }
            let primitive = primitive_type(source, item.token);
            if primitive == TYPE_NUMBER || primitive == TYPE_STRING || primitive == TYPE_BOOLEAN {
                types |= primitive;
            } else if primitive == TYPE_UNKNOWN && plain_discriminant_literal(source, item.token) {
                yes = yes || spells(source, item.token, "true");
                no = no || spells(source, item.token, "false");
                literals.push(item.token);
            } else { return false; }
        }
        if yes && no { types |= TYPE_BOOLEAN; }
        broad &= types;
        parts.push(span);
        at = part.end;
    }
    if (broad & actual) != 0 { return false; }
    // Keep a literal when every other annotation includes it explicitly or
    // contains the corresponding primitive, regardless of constituent order.
    var target = Diagnostics {};
    if broad != TYPE_UNKNOWN { append_type(target, broad); }
    let primitive_length = target.text.len;
    sort(literals) { a, b => earlier_array_literal(source, a, b) }
    for i in literals.len {
        let literal = literals[i];
        let kind = literal_type(source, literal);
        if (broad & kind) != 0 || (i > 0 && discriminant_literal_equal(source, literal, literals[i - 1])) { continue; }
        var accepted = true;
        for part in parts {
            var found = false;
            for index in part.start..part.end {
                let token = nodes[index].token;
                if primitive_type(source, token) == kind || discriminant_literal_equal(source, token, literal) {
                    found = true;
                    break;
                }
            }
            if !found { accepted = false; break; }
        }
        if !accepted { continue; }
        if discriminant_literal_equal(source, literal, input.token) { return false; }
        if target.text.len > 0 { target.text.append(" | "); }
        if !append_assignment_literal(source, literal, target) { return false; }
    }
    // A conflicting discriminant can reduce the entire receiver to never.
    if target.text.len == 0 { return false; }
    var from = Diagnostics {};
    if target.text.len == primitive_length { append_type(from, actual); }
    else if !append_assignment_literal(source, input.token, from) { return false; }
    seek_diagnostic(checker, source, offset);
    report_named_type_mismatch(checker.diagnostics, path, checker.position, from.text, target.text);
    checker.failed = true;
    return true;
}

// Compare the nullish constituents separately when the same structural type
// occurs on both sides. Optional bindings and properties can contribute an
// implicit undefined even when their annotation has no union syntax.
fn freeze_argument(checker: Checker&, source: const u8[:], owner: i64, index: i64) -> i64 {
    let expressions = checker.expressions;
    let call .= expressions[index];
    if owner < 0 || call.kind != ExpressionKind.Call || call.construct || call.optional || call.spread_arguments ||
       call.type_arguments != 0 || call.alternate != 1 { return -1; }
    let callee .= expressions[ungroup(expressions, call.left)];
    if callee.kind != ExpressionKind.Property || callee.optional || !spells(source, callee.token, "freeze") ||
       !standard_static_receiver(checker, source, checker.declarations, expressions, owner, callee.left, "Object") {
        return -1;
    }
    return ungroup(expressions, expressions[call.right].left);
}

// Only the returned reference is readonly. Aliases of the argument and
// objects stored inside it retain their own write permissions.
fn freeze_receiver(checker: Checker&, source: const u8[:], owner: i64, receiver: i64) -> i64, bool {
    if owner < 0 { return -1, false; }
    let base, _, _ = const_literal_source(checker, source, checker.expressions, owner, receiver);
    let input = freeze_argument(checker, source, owner, base);
    if input < 0 { return -1, false; }
    let value, _, tuple = const_literal_source(checker, source, checker.expressions, owner, input);
    return value, tuple;
}

fn frozen_array_elements(source: const u8[:], expressions: const Expression[:], array: i64) -> u8 {
    var types = TYPE_UNKNOWN;
    var item = expressions[array].left;
    while item >= 0 {
        let entry .= expressions[item];
        if entry.left < 0 || spells(source, entry.token, "...") { return TYPE_UNKNOWN; }
        let kind = inferred_literal_kind(source, expressions, entry.left);
        if kind != TYPE_STRING && kind != TYPE_NUMBER && kind != TYPE_BOOLEAN { return TYPE_UNKNOWN; }
        types |= kind;
        item = entry.right;
    }
    return types;
}

// Object.freeze preserves fresh literals when the object is passed directly.
// Freezing an already widened variable does not restore its original values.
fn frozen_property_initializer(checker: Checker&, source: const u8[:], owner: i64, input: i64) -> i64 {
    let expressions = checker.expressions;
    let access .= expressions[ungroup(expressions, input)];
    if access.kind != ExpressionKind.Property || access.optional { return -1; }
    let base, _, frozen = const_literal_source(checker, source, expressions, owner, access.left);
    var object = base;
    if expressions[base].kind == ExpressionKind.Call {
        object = freeze_argument(checker, source, owner, base);
        if object < 0 { return -1; }
        if expressions[object].kind == ExpressionKind.ConstAssertion { object = ungroup(expressions, expressions[object].left); }
    } else if !frozen { return -1; }
    if expressions[object].kind != ExpressionKind.Object { return -1; }
    return object_literal_property(source, expressions, expressions[object].left, object_member_name(source, access.token));
}

fn inferred_literal_kind(source: const u8[:], expressions: const Expression[:], input: i64) -> u8 {
    let initial .= expressions[ungroup(expressions, input)];
    let frozen = initial.kind == ExpressionKind.ConstAssertion;
    let literal .= expressions[ungroup(expressions, if frozen { initial.left } else { input })];
    if literal.kind == ExpressionKind.Unary && (spells(source, literal.token, "-") || spells(source, literal.token, "+")) {
        return TYPE_NUMBER;
    }
    return if literal.kind == ExpressionKind.Leaf { literal_type(source, literal.token) } else { TYPE_UNKNOWN };
}

fn check_inferred_literal_write(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                                initial_owner: i64, initial: i64, value: i64, actual: u8, offset: i64) -> bool {
    let expressions = checker.expressions;
    let kind = inferred_literal_kind(source, expressions, initial);
    if kind != TYPE_NUMBER && kind != TYPE_BOOLEAN && kind != TYPE_STRING { return false; }
    let member = frozen_property_initializer(checker, source, owner, value);
    let input = ungroup(expressions, if member >= 0 { member } else { value });
    let types = if member >= 0 { inferred_literal_kind(source, expressions, input) } else { actual };
    if types == TYPE_UNKNOWN || types == TYPE_NEVER || (types & (types - 1)) != 0 ||
       (!checker.strict_null_checks && (types & TYPE_NULLISH) != 0) { return false; }
    var expected = Diagnostics {};
    append_argument_literal(checker, source, initial_owner, initial, kind, expected);
    if expected.text.len == 0 { return false; }
    var supplied = Diagnostics {};
    append_argument_literal(checker, source, owner, input, types, supplied);
    if supplied.text.len == 0 {
        if expressions[input].kind != ExpressionKind.Leaf { return false; }
        if types != TYPE_UNDEFINED {
            let span = literal_reference_annotation(checker, source, owner, input);
            if !signature_atom(checker, span) || primitive_type(source, checker.type_members[span.start].token) != types {
                return false;
            }
        }
        append_type(supplied, types);
    }
    if supplied.text == expected.text { return false; }
    report_assignment_difference(checker, source, path, offset, supplied.text, expected.text, false);
    return true;
}

fn check_frozen_property_write(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                               target: i64, value: i64, actual: u8) -> bool {
    let offset = checker.expressions[target].token.start;
    let initial = prior_variable_initializer(checker, source, checker.expressions, owner, target, offset, false);
    if initial < 0 { return false; }
    let member = frozen_property_initializer(checker, source, owner, initial);
    return member >= 0 && check_inferred_literal_write(checker, source, path, owner, owner, member, value, actual, offset);
}

// An initialized readonly field retains its literal type in the constructor.
// A parameter property with a default instead uses the widened parameter type.
fn check_constructor_literal_write(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                                   target: i64, value: i64, actual: u8, offset: i64) -> bool {
    if owner < 0 || !is_constructor(source, checker.declarations[owner]) || checker.arrow_scopes.len > 0 { return false; }
    let expressions = checker.expressions;
    let access .= expressions[target];
    let receiver .= expressions[ungroup(expressions, access.left)];
    if receiver.kind != ExpressionKind.Leaf || !spells(source, receiver.token, "this") { return false; }
    let parent = class_this_owner(checker, source, expressions, owner);
    if parent < 0 { return false; }
    let name = object_member_name(source, access.token);
    for i in parent + 1..parent + 1 + checker.declarations[parent].class_member_count {
        let field .= checker.declarations[i];
        if field.static_member || field.static_block || field.function_declaration || field.computed_key >= 0 ||
           field.type_start != field.type_end || field.initializer < 0 ||
           object_member_name(source, field.name) != name { continue; }
        let _, readonly = member_modifiers(source, field.statement_start, field.name.start);
        let initial .= expressions[ungroup(expressions, field.initializer)];
        if !readonly && initial.kind != ExpressionKind.ConstAssertion { return false; }
        return check_inferred_literal_write(checker, source, path, owner, i, field.initializer, value, actual, offset);
    }
    return false;
}

struct MemberInstance {
    origin: i64 = -1,
    argument: const u8[:] = "",
    parameter: bool = false,
}

fn member_instance(checker: Checker&, source: const u8[:], annotation: Span, parent: i64,
                   arguments: Span, on_this: bool) -> MemberInstance {
    let nodes = checker.type_members;
    if annotation.start < 0 || annotation.start + 2 != annotation.end ||
       nodes[annotation.start].kind != TypeSyntaxKind.Generic { return MemberInstance {}; }
    let origin, args = class_annotation_origin(checker, source, annotation.start, annotation.end);
    let local = origin - checker.declaration_base;
    if local < 0 || local >= checker.declarations.len || args.start + 1 != args.end { return MemberInstance {}; }
    let class .= checker.declarations[local];
    if !class.class_declaration || class.generic_count != 1 || class.initializer >= 0 ||
       !instance_exposes_parameter(checker, source, local) { return MemberInstance {}; }
    var argument = args;
    if parent >= 0 {
        let container .= checker.declarations[parent];
        let generics = Span { start: container.generic_start, end: container.generic_end };
        if container.generic_count == 1 && type_parameter_index(source, nodes, generics, args) == 0 {
            // Inside the class the parameter is still universally quantified.
            // Only a concrete receiver substitutes its argument.
            if on_this {
                if nodes[generics.start].base_end != generics.start + 1 { return MemberInstance {}; }
                return MemberInstance { origin: origin, argument: object_member_name(source, nodes[args.start].token),
                                        parameter: true };
            }
            argument = arguments;
            if arguments.start == arguments.end {
                let ctor, known = class_constructor_signature(checker, source, parent);
                if !known || ctor.declared || generics.start + 1 != generics.end { return MemberInstance {}; }
                return MemberInstance { origin: origin, argument: "unknown" };
            }
        }
    }
    if argument.start + 1 != argument.end || nodes[argument.start].keyof ||
       nodes[argument.start].kind != TypeSyntaxKind.Name { return MemberInstance {}; }
    let name = object_member_name(source, nodes[argument.start].token);
    if !contains_sorted_name("bigint boolean number string unknown", name) { return MemberInstance {}; }
    return MemberInstance { origin: origin, argument: name };
}

// Getter reads and setter writes can expose different instantiations of
// the same class. Resolve each access in its own receiver's context.
fn property_instance(checker: Checker&, source: const u8[:], owner: i64, index: i64, writing: bool) -> MemberInstance {
    let expressions = checker.expressions;
    let access .= expressions[index];
    if access.kind != ExpressionKind.Property { return MemberInstance {}; }
    let receiver = ungroup(expressions, access.left);
    let shape = class_property_receiver(checker, source, expressions, owner, receiver);
    let parent = shape.origin - checker.declaration_base;
    if shape.static || parent < 0 || parent >= checker.declarations.len { return MemberInstance {}; }
    let class .= checker.declarations[parent];
    let name = object_member_name(source, access.token);
    let on_this = spells(source, expressions[receiver].token, "this");
    for &field in checker.declarations[parent + 1..parent + 1 + class.class_member_count] {
        if field.static_member || field.computed_key >= 0 || field.static_block ||
           object_member_name(source, field.name) != name { continue; }
        var annotation = Span { start: field.type_start, end: field.type_end };
        if field.accessor == 's' {
            if !writing || field.parameter_start >= field.parameter_end { continue; }
            let input .= checker.parameters[field.parameter_end - 1];
            annotation = Span { start: input.type_start, end: input.type_end };
        } else if field.function_declaration && (writing || field.accessor != 'g') { continue; }
        return member_instance(checker, source, annotation, parent, shape.arguments, on_this);
    }
    return MemberInstance {};
}

fn check_member_instance_write(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                               target: MemberInstance, value: i64, offset: i64) -> bool {
    if target.origin < 0 || target.argument == "unknown" { return false; }
    let expressions = checker.expressions;
    var index = ungroup(expressions, value);
    var supplied = MemberInstance {};
    if expressions[index].kind == ExpressionKind.Leaf {
        let start, end, initial = expression_annotation(checker, source, checker.declarations, expressions, owner, index);
        if start < end {
            let parent = class_this_owner(checker, source, expressions, owner);
            supplied = member_instance(checker, source, Span { start: start, end: end }, parent, Span { start: 0, end: 0 }, true);
        } else {
            let prior = if initial >= 0 { initial } else {
                prior_variable_initializer(checker, source, expressions, owner, index, expressions[index].token.start, false)
            };
            if prior < 0 { return false; }
            index = ungroup(expressions, prior);
        }
    }
    let node .= expressions[index];
    if node.kind == ExpressionKind.Property {
        supplied = property_instance(checker, source, owner, index, false);
    } else if node.construct && node.type_arguments == 1 {
        let origin = class_value_origin(checker, source, expressions, owner, node.left);
        if origin != target.origin { return false; }
        let actual = instance_primitive_argument(checker, source, Span { start: node.type_start, end: node.type_end });
        if actual == TYPE_UNKNOWN || actual == TYPE_NEVER { return false; }
        supplied = MemberInstance { origin: origin, argument: primitive_name(actual) };
    }
    if supplied.origin != target.origin || supplied.argument == target.argument { return false; }
    return report_instance_arguments(checker, source, path, offset, supplied, target, "");
}

// A field or method result exposes the argument in the output position.
// Parameter-only methods are bivariant and do not establish this relation.
fn interface_returns_parameter(checker: Checker&, source: const u8[:], declaration: const Declaration&) -> bool {
    let nodes = checker.type_members;
    let shape = declaration_type_shape(nodes, declaration);
    if shape.start >= shape.end { return false; }
    let field .= nodes[shape.start];
    if field.kind != TypeSyntaxKind.ObjectProperty || field.end != shape.end ||
       field.object_accessor != 0 || field.base_end >= field.end { return false; }
    var result = Span { start: field.base_end, end: field.end };
    if nodes[result.start].kind == TypeSyntaxKind.Function {
        let signature = callable_annotation(checker, source, result.start, result.end);
        if signature.generic_count != 0 || signature.returns.start >= signature.returns.end { return false; }
        if signature.parameters.start < signature.parameters.end && !object_method_follows(source, field.token) {
            return false;
        }
        result = signature.returns;
    }
    let head .= nodes[result.start];
    if head.kind != TypeSyntaxKind.Name || head.keyof || head.end != result.end ||
       head.base_end != result.start + 1 { return false; }
    for suffix in nodes[head.base_end..head.end] {
        if suffix.kind != TypeSyntaxKind.ArraySuffix { return false; }
    }
    return spells(source, head.token, object_member_name(source, nodes[declaration.generic_start].token));
}

// For B<U> extending A<A<U>>, compare the first field exposing the
// substitution before expanding any recursive references to A or B.
fn check_inherited_interface_field(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                                   target: Span, supplied: Span, offset: i64) -> bool {
    let nodes = checker.type_members;
    let argument = object_member_name(source, nodes[target.start + 1].token);
    if nodes[target.start + 1].kind != TypeSyntaxKind.Name || nodes[supplied.start + 1].kind != TypeSyntaxKind.Name ||
       nodes[target.start + 1].keyof || nodes[supplied.start + 1].keyof ||
       !spells(source, nodes[supplied.start + 1].token, argument) { return false; }
    let parameter = assignment_type_parameter(checker, source, target.start + 1, target.end);
    if parameter >= 0 {
        if nodes[parameter].base_end != parameter + 1 ||
           assignment_type_parameter(checker, source, supplied.start + 1, supplied.end) != parameter { return false; }
    } else if argument != "number" && argument != "string" && argument != "boolean" { return false; }
    let left = local_record_declaration(checker, source, target, owner);
    let right = local_record_declaration(checker, source, supplied, owner);
    if left < 0 || right < 0 || left == right { return false; }
    for local in [left, right] {
        let item .= checker.declarations[local];
        if !item.interface_type || item.generic_count != 1 || contains(checker.augmentation_heads, checker.declaration_base + local) {
            return false;
        }
    }
    let shape = declaration_type_shape(nodes, checker.declarations[left]);
    let reverse = interface_heritage_end(nodes, shape.start, shape.end) != shape.start;
    let root = if reverse { right } else { left };
    let derived = if reverse { left } else { right };
    let base .= checker.declarations[root];
    let child .= checker.declarations[derived];
    let fields = declaration_type_shape(nodes, base);
    let members = declaration_type_shape(nodes, child);
    let first = members.start;
    let end = interface_heritage_end(nodes, first, members.end);
    if fields.start == fields.end || interface_heritage_end(nodes, fields.start, fields.end) != fields.start ||
       (end != first + 3 && end != first + 2) { return false; }
    let wrapped = end == first + 3;
    if !wrapped && !reverse { return false; }
    for at in first..end - 1 {
        if nodes[at].kind != TypeSyntaxKind.Generic || nodes[at].keyof || nodes[at].arguments != 1 || nodes[at].base_end != end ||
           local_record_declaration(checker, source, Span { start: at, end: end }, derived) != root { return false; }
    }
    if type_parameter_index(source, nodes, Span { start: child.generic_start, end: child.generic_end },
                            Span { start: end - 1, end: end }) != 0 { return false; }
    if end < members.end && (nodes[end].kind != TypeSyntaxKind.ObjectProperty || nodes[end].end != members.end ||
       nodes[end].optional || nodes[end].object_accessor != 0) { return false; }
    var conflict = -1;
    var index = fields.start;
    while index < fields.end {
        let field .= nodes[index];
        if field.kind != TypeSyntaxKind.ObjectProperty || field.object_accessor != 0 || field.base_end >= field.end ||
           (end < members.end && object_member_name(source, field.token) == object_member_name(source, nodes[end].token)) {
            return false;
        }
        if conflict < 0 {
            let annotation = Span { start: field.base_end, end: field.end };
            if type_parameter_index(source, nodes, Span { start: base.generic_start, end: base.generic_end }, annotation) == 0 {
                conflict = index;
            } else if instance_primitive_argument(checker, source, annotation) == TYPE_UNKNOWN { return false; }
        }
        index = field.end;
    }
    if conflict < 0 { return false; }
    var from = Diagnostics {};
    var to = Diagnostics {};
    if !append_jsx_prop_annotation(checker, source, checker.declarations, supplied, false, from) ||
       !append_jsx_prop_annotation(checker, source, checker.declarations, target, false, to) { return false; }
    if reverse && end < members.end {
        let token = nodes[end].token;
        let missing = [Span { start: token.start, end: token.end }];
        seek_diagnostic(checker, source, offset);
        report_missing_required_properties(checker.diagnostics, path, checker.position, from.text, to.text, source, missing[..]);
        checker.failed = true;
        return true;
    }
    let name = object_member_name(source, nodes[conflict].token);
    if reverse {
        if !wrapped || nodes[conflict].optional { return false; }
        report_assignment_difference(checker, source, path, offset, from.text, to.text, false);
        append_assignment_property_detail(checker, name, argument, from.text);
        return true;
    }
    let optional = nodes[conflict].optional && checker.strict_null_checks;
    if optional && checker.exact_optional_property_types { return false; }
    report_assignment_difference(checker, source, path, offset, from.text, to.text, false);
    if optional {
        var actual = Diagnostics {};
        var expected = Diagnostics {};
        actual.text.append(to.text);
        actual.text.append(" | undefined");
        expected.text.append(argument);
        expected.text.append(" | undefined");
        append_assignment_property_detail(checker, name, actual.text, expected.text);
        checker.diagnostics.text.append("    ");
        append_assignment_detail(checker.diagnostics, to.text, if argument == "boolean" { expected.text } else { argument });
    } else {
        append_assignment_property_detail(checker, name, to.text, argument);
    }
    if parameter >= 0 {
        checker.diagnostics.text.append(if optional { "      " } else { "    " });
        append_parameter_mismatch(checker.diagnostics, to.text, argument, "");
    }
    return true;
}

fn check_interface_arguments(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                             first: i64, value: i64, offset: i64) -> bool {
    let nodes = checker.type_members;
    let expressions = checker.expressions;
    let index = ungroup(expressions, value);
    if expressions[index].kind != ExpressionKind.Leaf || nodes[first].keyof || nodes[first].arguments != 1 ||
       nodes[first].base_end != first + 2 { return false; }
    let start, end, _ = expression_annotation(checker, source, checker.declarations, expressions, owner, index);
    if start < 0 || end != start + 2 || nodes[start].kind != TypeSyntaxKind.Generic ||
       nodes[start].keyof || nodes[start].arguments != 1 || nodes[start].base_end != end { return false; }
    if !spells(source, nodes[first].token, object_member_name(source, nodes[start].token)) {
        return check_inherited_interface_field(checker, source, path, owner, Span { start: first, end: first + 2 },
                                               Span { start: start, end: end }, offset);
    }
    let target = assignment_type_parameter(checker, source, first + 1, first + 2);
    if target < 0 { return false; }
    let supplied = assignment_type_parameter(checker, source, start + 1, end);
    if supplied < 0 || supplied == target { return false; }
    let local = local_record_declaration(checker, source, Span { start: first, end: first + 2 }, owner);
    if local < 0 || local != local_record_declaration(checker, source, Span { start: start, end: end }, owner) { return false; }
    let declaration .= checker.declarations[local];
    let origin = checker.declaration_base + local;
    if !declaration.interface_type || declaration.generic_count != 1 || contains(checker.augmentation_heads, origin) ||
       !interface_returns_parameter(checker, source, declaration) { return false; }
    let bound, matches, known = assignment_constraint(checker, source, supplied, target);
    if matches || !known || bound == "never" { return false; }
    let constraint, _, resolved = assignment_constraint(checker, source, target, -1);
    if !resolved { return false; }
    let left = MemberInstance { origin: origin, argument: object_member_name(source, nodes[supplied].token), parameter: true };
    let right = MemberInstance { origin: origin, argument: object_member_name(source, nodes[target].token), parameter: true };
    return report_instance_arguments(checker, source, path, offset, left, right, if bound == constraint { constraint } else { "" });
}

fn report_instance_arguments(checker: Checker&, source: const u8[:], path: const u8[:], offset: i64,
                             supplied: MemberInstance, target: MemberInstance, constraint: const u8[:]) -> bool {
    let class .= checker.all_declarations[target.origin];
    seek_diagnostic(checker, source, offset);
    let message = checker.diagnostics;
    append_diagnostic_position(message, path, checker.position);
    message.text.append("TS2322: Type '");
    append_token(source, class.name, message.text);
    message.text.push('<');
    message.text.append(supplied.argument);
    message.text.append(">' is not assignable to type '");
    append_token(source, class.name, message.text);
    message.text.push('<');
    message.text.append(target.argument);
    message.text.append(">'.\n  Type '");
    message.text.append(supplied.argument);
    message.text.append("' is not assignable to type '");
    message.text.append(target.argument);
    message.text.append("'.\n");
    if target.parameter {
        message.text.append("  ");
        append_parameter_mismatch(message, supplied.argument, target.argument, constraint);
    }
    checker.failed = true;
    return true;
}

fn check_nullish_class_write(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                             target: i64, actual: u8, offset: i64) -> bool {
    if !checker.strict_null_checks || (actual != TYPE_NULL && actual != TYPE_UNDEFINED) { return false; }
    let expressions = checker.expressions;
    let access .= expressions[target];
    let receiver .= expressions[ungroup(expressions, access.left)];
    if receiver.kind != ExpressionKind.Leaf || !spells(source, receiver.token, "this") { return false; }
    let parent, static = method_this_receiver(checker, source, expressions, owner);
    if parent < 0 { return false; }
    let name = object_member_name(source, access.token);
    for i in parent + 1..parent + 1 + checker.declarations[parent].class_member_count {
        let field .= checker.declarations[i];
        if field.static_member != static || field.static_block || field.function_declaration || field.computed_key >= 0 ||
           field.type_start >= field.type_end || object_member_name(source, field.name) != name { continue; }
        let optional = scan_spells(source, field.name.end, "?");
        if optional && checker.exact_optional_property_types { return false; }
        return check_nullish_structure(checker, source, path, i, Span { start: field.type_start, end: field.type_end },
                                       actual, offset, optional);
    }
    return false;
}

// A read through this retains the field's type parameter. Two fields
// with the same upper bound can still have different instantiations.
fn this_parameter_field(checker: Checker&, source: const u8[:], owner: i64, index: i64, writing: bool) -> i64, i64 {
    let expressions = checker.expressions;
    let access .= expressions[index];
    if access.kind != ExpressionKind.Property { return -1, -1; }
    let base .= expressions[ungroup(expressions, access.left)];
    if base.kind != ExpressionKind.Leaf || !spells(source, base.token, "this") { return -1, -1; }
    let parent = class_this_owner(checker, source, expressions, owner);
    if parent < 0 || checker.declarations[owner].static_member { return -1, -1; }
    let class .= checker.declarations[parent];
    if class.generic_count == 0 { return -1, -1; }
    let name = object_member_name(source, access.token);
    for &field in checker.declarations[parent + 1..parent + 1 + class.class_member_count] {
        if field.static_member || field.computed_key >= 0 || field.static_block || field.function_declaration ||
           field.type_start + 1 != field.type_end || object_member_name(source, field.name) != name ||
           scan_spells(source, field.name.end, "?") { continue; }
        let _, readonly = member_modifiers(source, field.statement_start, field.name.start);
        if writing && readonly { continue; }
        // A method's own generics cannot bind a field's annotation.
        let annotation .= checker.type_members[field.type_start];
        if annotation.kind != TypeSyntaxKind.Name || annotation.keyof || annotation.token.kind != TokenKind.Identifier ||
           keyword_type(source, annotation.token) { continue; }
        let parameter = find_type_parameter(checker.type_members, source, object_member_name(source, annotation.token),
                                            class.generic_start, class.generic_end);
        if parameter >= 0 { return field.type_start, parameter; }
    }
    return -1, -1;
}

fn check_this_parameter_input(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                              target: i64, first: i64, index: i64, offset: i64) -> bool {
    let input, parameter = this_parameter_field(checker, source, owner, index, false);
    if input < 0 { return false; }
    let bound, matches, known = assignment_constraint(checker, source, parameter, target);
    if !known || matches || bound == "never" { return false; }
    let token = checker.type_members[input].token;
    return compare_parameter_source(checker, source, path, target, first, offset, source[token.start..token.end], bound);
}

fn missing_interface_field(checker: Checker&, source: const u8[:], declaration: i64, actual: u8) -> bool {
    let fields = declaration_type_shape(checker.type_members, checker.declarations[declaration]);
    var index = fields.start;
    while index < fields.end {
        let field .= checker.type_members[index];
        if field.kind == TypeSyntaxKind.ObjectProperty && !field.optional && field.token.kind == TokenKind.Identifier {
            let name = object_member_name(source, field.token);
            if !object_prototype_property(name) && !contains_sorted_name(primitive_members(actual), name) { return true; }
        }
        index = field.end;
    }
    return false;
}

// Each member may wrap a previous type argument. Follow only the accesses
// in the assignment, so even mutually recursive interfaces have a finite path.
fn check_bound_member_write(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                           target: i64, actual: u8, offset: i64) -> bool {
    let expressions = checker.expressions;
    let nodes = checker.type_members;
    let nullish = actual == TYPE_NULL || actual == TYPE_UNDEFINED;
    if nullish && !checker.strict_null_checks { return false; }
    if !nullish && actual != TYPE_STRING && actual != TYPE_NUMBER && actual != TYPE_BOOLEAN { return false; }
    var chain: i64[16] = default<i64[16]>();
    var count = 0;
    var root = target;
    while expressions[root].kind == ExpressionKind.Property {
        if count == chain.len { return false; }
        chain[count] = root;
        count += 1;
        root = ungroup(expressions, expressions[root].left);
    }
    if count < 2 || expressions[root].kind != ExpressionKind.Leaf { return false; }
    let first, last, _ = expression_annotation(checker, source, checker.declarations, expressions, owner, root);
    if first < 0 || first >= last || nodes[first].kind != TypeSyntaxKind.Generic { return false; }
    var view = TypeView { syntax: Span { start: first, end: last }, owner: owner };
    var bindings: TypeViewBinding[>..<] = [];
    while count > 0 {
        count -= 1;
        let name = object_member_name(source, expressions[chain[count]].token);
        view = bound_member_view(checker, source, view, name, bindings, 12);
        if view.syntax.start <= 0 || view.syntax.start >= view.syntax.end { return false; }
        let field .= nodes[view.syntax.start - 1];
        if field.kind != TypeSyntaxKind.ObjectProperty || field.object_accessor != 0 || field.optional ||
           (count == 0 && field.readonly_property) { return false; }
    }
    var expected = Diagnostics {};
    for depth in 16 {
        view = resolve_type_view(checker, source, view, bindings);
        if view.syntax.start >= view.syntax.end || view.generic >= 0 { return false; }
        let node .= nodes[view.syntax.start];
        if node.keyof || node.end != view.syntax.end || node.base_end != node.end { return false; }
        if node.kind == TypeSyntaxKind.Name {
            let kind = primitive_type(source, node.token);
            if kind != TYPE_NUMBER && kind != TYPE_STRING && kind != TYPE_BOOLEAN { return false; }
            if depth == 0 && actual == kind { return false; }
            expected.text.append(primitive_name(kind));
            for _ in depth { expected.text.push('>'); }
            seek_diagnostic(checker, source, offset);
            report_named_type_mismatch(checker.diagnostics, path, checker.position, primitive_name(actual), expected.text);
            checker.failed = true;
            return true;
        }
        if node.kind != TypeSyntaxKind.Generic || node.arguments != 1 { return false; }
        let declaration = type_view_declaration(checker, source, view);
        if declaration < 0 || !checker.declarations[declaration].interface_type { return false; }
        if depth == 0 && !nullish && !missing_interface_field(checker, source, declaration, actual) { return false; }
        append_token(source, node.token, expected.text);
        expected.text.push('<');
        view = type_argument_view(checker, view, 0);
    }
    return false;
}

// CallableFunction.call returns the caller's choice of R. A fixed return
// type cannot implement that signature, even on a parameterless function.
fn check_call_method_write(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                           value: i64, offset: i64) -> bool {
    let expressions = checker.expressions;
    let input .= expressions[ungroup(expressions, value)];
    let expected = if checker.strict_bind_call_apply {
        "<T, A extends any[], R>(this: (this: T, ...args: A) => R, thisArg: T, ...args: A) => R"
    } else { "(this: Function, thisArg: any, ...argArray: any[]) => any" };
    var actual = Diagnostics {};
    if input.kind == ExpressionKind.Leaf {
        let kind = literal_type(source, input.token);
        if kind == TYPE_UNKNOWN || kind == TYPE_NULL { return false; }
        append_type(actual, kind);
        seek_diagnostic(checker, source, offset);
        report_named_type_mismatch(checker.diagnostics, path, checker.position, actual.text, expected);
    } else {
        if !checker.strict_bind_call_apply || input.kind != ExpressionKind.Arrow || input.async_function ||
           input.generator || input.right >= 0 || input.type_start != input.type_end ||
           input.generic_start != input.generic_end { return false; }
        if input.body >= 0 {
            if checker.statements[input.body].child >= 0 { return false; }
            seek_diagnostic(checker, source, offset);
            report_named_type_mismatch(checker.diagnostics, path, checker.position, "() => void", expected);
            checker.diagnostics.text.append("  Type 'void' is not assignable to type 'R'.\n  ");
            append_parameter_mismatch(checker.diagnostics, "void", "R", "");
        } else {
            if input.left < 0 { return false; }
            let result = ungroup(expressions, input.left);
            let body .= expressions[result];
            if body.kind != ExpressionKind.Leaf { return false; }
            var kind = literal_type(source, body.token);
            if undefined_guard(checker, source, checker.declarations[owner], expressions, result) { kind = TYPE_UNDEFINED; }
            if kind == TYPE_UNKNOWN || (!checker.strict_null_checks && (kind & TYPE_NULLISH) != 0) { return false; }
            append_type(actual, kind);
            seek_diagnostic(checker, source, body.token.start);
            report_parameter_assignment(checker.diagnostics, path, checker.position, actual.text, "R", "");
        }
    }
    checker.failed = true;
    return true;
}

struct FunctionWriteField { key: Token, value: i64, types: u8 }

// Assignment expressions in initializers and control statements contribute
// properties too. Collect the whole shape before deciding whether a key exists.
fn function_write_fields(checker: Checker&, source: const u8[:], target: i64, name: const u8[:], key: const u8[:],
                         display: Diagnostics&) -> bool {
    let expressions = checker.expressions;
    var fields: FunctionWriteField[>..] = [];
    for &write in expressions {
        if write.kind != ExpressionKind.Assignment || !spells(source, write.token, "=") { continue; }
        let index = ungroup(expressions, write.left);
        if index == target { continue; }
        let field .= expressions[index];
        if field.kind != ExpressionKind.Property && field.kind != ExpressionKind.Element { continue; }
        let receiver .= expressions[ungroup(expressions, field.left)];
        if receiver.kind != ExpressionKind.Leaf || !spells(source, receiver.token, name) { continue; }
        var nested = false;
        for &other in checker.declarations {
            if other.function_declaration && other.body >= 0 && other.name.start < receiver.token.start &&
               receiver.token.start < checker.statements[other.body].scope_end { nested = true; break; }
        }
        if nested { continue; }
        var token = field.token;
        if field.kind == ExpressionKind.Element {
            if field.right < 0 { return false; }
            token = expressions[ungroup(expressions, field.right)].token;
            if token.kind != TokenKind.String && token.kind != TokenKind.Number { return false; }
        }
        let property = object_member_name(source, token);
        if property == key { return false; }
        let value = ungroup(expressions, write.right);
        let node .= expressions[value];
        let types = if node.kind == ExpressionKind.Leaf { literal_type(source, node.token) } else { TYPE_UNKNOWN };
        var prior = -1;
        for &entry, ordinal in fields {
            if object_member_name(source, entry.key) == property { prior = ordinal; break; }
        }
        if prior >= 0 {
            if fields[prior].types == TYPE_UNKNOWN || types == TYPE_UNKNOWN { return false; }
            fields[prior].types |= types;
        } else { fields.push(FunctionWriteField { key: token, value: value, types: types }); }
    }
    // The node builder charges three units for the signature and four for
    // void. Above its default budget it still prints the last property.
    let limit = 160;
    var width = 7;
    var i = 0;
    while i < fields.len {
        if i > 0 { display.text.append("; "); }
        if width > limit && fields.len - i > 4 {
            display.text.append("... ");
            format(display.text, fields.len - i - 1);
            display.text.append(" more ...; ");
            i = fields.len - 1;
        }
        let entry .= fields[i];
        if !append_index_property_name(source, entry.key, display) { return false; }
        display.text.append(": ");
        width += object_member_name(source, entry.key).len + 1;
        let node .= expressions[entry.value];
        if entry.types != TYPE_UNKNOWN {
            let start = display.text.len;
            append_type(display, entry.types);
            width += display.text.len - start;
        } else if width > limit {
            display.text.append("...");
        } else if node.kind == ExpressionKind.Object {
            let record = AssignmentRecord { literal: node.left, empty_literal: node.left < 0 };
            if !append_assignment_record(checker, source, record, display) { return false; }
            width += 2;
            var next = node.left;
            while next >= 0 {
                let member .= expressions[next];
                if member.left < 0 { return false; }
                let kind = literal_type(source, expressions[ungroup(expressions, member.left)].token);
                if kind == TYPE_UNKNOWN { return false; }
                width += object_member_name(source, member.token).len + 1 + primitive_name(kind).len;
                next = member.right;
            }
        } else { return false; }
        i += 1;
    }
    return true;
}

// Only declarations and unannotated const functions acquire properties
// through writes in their own scope. Nested writes see the resulting shape.
fn check_function_property_write(checker: Checker&, source: const u8[:], path: const u8[:],
                                 owner: i64, target: i64, value: i64, offset: i64) -> bool {
    let expressions = checker.expressions;
    let access .= expressions[target];
    if owner < 0 || expressions[access.left].kind != ExpressionKind.Leaf { return false; }
    let origin = module_value_reference(checker, source, expressions, owner, access.left);
    if origin < 0 { return false; }
    let item .= checker.declarations[origin];
    let name = object_member_name(source, item.name);
    let key = object_member_name(source, access.token);
    if item.namespace_owner >= 0 || checker.declarations[owner].namespace_owner >= 0 ||
       contains(checker.namespace_declarations, name) || (key != "call" && function_object_property(key)) ||
       object_prototype_property(key) || checker.values[origin].first_overload >= 0 { return false; }
    let declared = item.function_declaration;
    let variable = !declared && item.initializer >= 0 &&
        (spells(source, item.keyword, "var") || spells(source, item.keyword, "let") || spells(source, item.keyword, "const"));
    if !declared && (!variable || expressions[ungroup(expressions, item.initializer)].kind != ExpressionKind.Arrow) {
        return false;
    }
    let annotated = !declared && item.type_start < item.type_end;
    let expands = declared || (!annotated && spells(source, item.keyword, "const"));
    if key == "call" {
        if expands || (annotated && (checker.type_members[item.type_start].kind != TypeSyntaxKind.Function ||
            checker.type_members[item.type_start].end != item.type_end)) { return false; }
        return check_call_method_write(checker, source, path, owner, value, offset);
    }
    var fields = Diagnostics {};
    if expands {
        if !checker.declarations[owner].function_declaration { return false; }
        if !function_write_fields(checker, source, target, name, key, fields) { return false; }
    }
    var display = Diagnostics {};
    let method = fields.text.len > 0;
    if method { display.text.append("{ "); }
    if declared {
        if !append_local_function_signature(checker, source, item, method, display) { return false; }
    } else if annotated {
        if checker.type_members[item.type_start].kind != TypeSyntaxKind.Function ||
           checker.type_members[item.type_start].end != item.type_end ||
           !append_jsx_prop_annotation(checker, source, checker.declarations,
                Span { start: item.type_start, end: item.type_end }, false, display) { return false; }
    } else {
        let arrow .= expressions[ungroup(expressions, item.initializer)];
        if method {
            if arrow.right >= 0 || arrow.body < 0 || checker.statements[arrow.body].child >= 0 ||
               arrow.type_start < arrow.type_end || arrow.async_function || arrow.generator { return false; }
            display.text.append("(): void");
        } else if !append_function_value(checker, source, origin, item.initializer, display) { return false; }
    }
    if method {
        display.text.append("; ");
        display.text.append(fields.text);
        display.text.append("; }");
    }
    seek_diagnostic(checker, source, access.token.start);
    report_missing_property(checker.diagnostics, path, checker.position, key, display.text);
    checker.failed = true;
    return true;
}

fn check_namespace_object_write(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                                target: i64, value: i64, offset: i64) -> bool {
    let expressions = checker.expressions;
    let object .= expressions[ungroup(expressions, value)];
    if object.kind != ExpressionKind.Object { return false; }
    let declarations = checker.declarations;
    let parent = local_namespace_receiver(checker, source, declarations[owner], expressions, owner, target);
    if parent < 0 || !instantiated_namespace(checker, source, parent) { return false; }
    if object.left < 0 { return missing_namespace_exports(checker, source, path, parent, -1, offset); }
    var failed = false;
    var next = object.left;
    while next >= 0 {
        let member .= expressions[next];
        next = member.right;
        if member.alternate >= 0 || member.left < 0 || spells(source, member.token, "...") { continue; }
        let key = object_member_name(source, member.token);
        let binding = scoped_namespace_member(checker, source, parent, key, false, false, true);
        if binding < 0 { continue; }
        let field .= declarations[binding];
        if field.function_declaration || field.class_declaration || field.type_start + 1 != field.type_end { continue; }
        let syntax .= checker.type_members[field.type_start];
        if syntax.kind != TypeSyntaxKind.Name || syntax.keyof { continue; }
        let expected = primitive_type(source, syntax.token);
        if expected != TYPE_STRING && expected != TYPE_BOOLEAN && expected != TYPE_NUMBER { continue; }
        let given = check_expression(checker, source, "", declarations, expressions, owner, member.left, false);
        if given == TYPE_UNKNOWN || assignable(given, expected, checker.strict_null_checks) { continue; }
        seek_diagnostic(checker, source, member.token.start);
        report_type_mismatch(checker.diagnostics, path, checker.position, given, expected);
        checker.failed = true;
        failed = true;
    }
    return failed;
}

fn check_typed_member_write(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                            target: i64, value: i64, actual: u8, offset: i64, expected_type: u8) -> bool {
    let expressions = checker.expressions;
    if checker.namespace_declarations.count > 0 && expected_type == TYPE_UNKNOWN && owner >= 0 && value >= 0 &&
       check_namespace_object_write(checker, source, path, owner, target, value, offset) { return true; }
    if expected_type == TYPE_UNKNOWN && check_nullish_class_write(checker, source, path, owner, target, actual, offset) {
        return true;
    }
    if expected_type == TYPE_UNKNOWN && value >= 0 &&
       check_function_property_write(checker, source, path, owner, target, value, offset) {
        return true;
    }
    if expected_type == TYPE_UNKNOWN && value >= 0 && actual != TYPE_UNKNOWN &&
       expressions[expressions[target].left].kind == ExpressionKind.Property &&
       check_bound_member_write(checker, source, path, owner, target, actual, offset) { return true; }
    if checker.this_class >= 0 && value >= 0 {
        let field, parameter = this_parameter_field(checker, source, owner, target, true);
        if field >= 0 {
            let index = ungroup(expressions, value);
            if expressions[index].kind == ExpressionKind.Leaf {
                if check_parameter_source(checker, source, path, owner, parameter, field, index, offset, field + 1) { return true; }
            } else if check_this_parameter_input(checker, source, path, owner, parameter, field, index, offset) { return true; }
        }
    }
    if checker.has_class_binding && expected_type == TYPE_UNKNOWN && actual == TYPE_UNKNOWN &&
       check_member_instance_write(checker, source, path, owner, property_instance(checker, source, owner, target, true),
                                   value, offset) { return true; }
    let first, last, _ = expression_annotation(checker, source, checker.declarations, expressions, owner, target);
    if first <= 0 || first >= last {
        return check_constructor_literal_write(checker, source, path, owner, target, value, actual, offset);
    }
    let field .= checker.type_members[first - 1];
    if field.kind != TypeSyntaxKind.ObjectProperty || field.end != last { return false; }
    if field.object_accessor != 0 {
        if actual != TYPE_UNKNOWN || expected_type == TYPE_UNKNOWN { return false; }
        // The property annotation describes reads. For a paired getter use
        // the setter's parameter, even when the value reads the same property.
        let input = if field.object_accessor == 'g' { field.argument_end } else { first };
        if input <= 0 { return false; }
        let setter = Span { start: input, end: checker.type_members[input - 1].end };
        return check_nonprimitive_source(checker, source, path, owner, value, offset, setter, TYPE_UNKNOWN, false);
    }
    let context = Span { start: first, end: last };
    if actual == TYPE_UNKNOWN && expressions[ungroup(expressions, value)].kind == ExpressionKind.Arrow &&
       checker.type_members[first].kind == TypeSyntaxKind.Name &&
       check_noncallable_target(checker, source, path, owner, context, value, offset, false, field.optional) { return true; }
    if actual != TYPE_UNKNOWN && checker.type_members[first].kind == TypeSyntaxKind.Name {
        let input = ungroup(expressions, value);
        if check_contextual_literal(checker, source, path, expressions[input], context, actual, offset, field.optional, input, owner) {
            return true;
        }
    }
    if expected_type != TYPE_UNKNOWN { return false; }
    let array = assignment_array_type(checker, source, first, last);
    let exact = field.optional && checker.exact_optional_property_types;
    let optional_nullish = field.optional && checker.strict_null_checks && (actual == TYPE_NULL || actual == TYPE_UNDEFINED);
    if !array.array && !optional_nullish {
        return actual != TYPE_UNKNOWN && check_signature_assignment(checker, source, path, owner, context, value, actual, offset);
    }
    if actual == TYPE_UNKNOWN && check_nullable_object_assignment(checker, source, path, owner, context, value,
                                                                offset, field.optional && !exact, false, exact) { return true; }
    if optional_nullish {
        if !exact && actual == TYPE_UNDEFINED { return false; }
        var expected = Diagnostics {};
        if array.array {
            append_assignment_array(checker, source, expected, array);
        } else {
            let signature, construct, abstract_target = assignment_signature(checker, source, context);
            if signature.returns.start >= signature.returns.end { return false; }
            if !exact { expected.text.push('('); }
            if construct { expected.text.append(if abstract_target { "abstract new " } else { "new " }); }
            let _, count = append_simple_signature(checker, source, signature, expected, false, true);
            if count < 0 { return false; }
            if !exact { expected.text.push(')'); }
        }
        if !exact { expected.text.append(" | undefined"); }
        seek_diagnostic(checker, source, offset);
        if exact && actual == TYPE_UNDEFINED {
            report_exact_optional_write(checker.diagnostics, path, checker.position, actual, TYPE_UNKNOWN, "", expected.text);
        } else {
            report_named_type_mismatch(checker.diagnostics, path, checker.position, primitive_name(actual), expected.text);
        }
        checker.failed = true;
        return true;
    }
    return check_array_assignment(checker, source, path, owner, context, value, actual, offset);
}

fn required_object_field(checker: Checker&, source: const u8[:], input: Span) -> Span {
    let part = nonnull_union_constituent(checker, source, input);
    let base = if part.start < part.end { part } else { input };
    let empty = Span { start: 0, end: 0 };
    if base.start + 2 >= base.end { return empty; }
    let head .= checker.type_members[base.start];
    let field .= checker.type_members[base.start + 1];
    if head.kind != TypeSyntaxKind.Object || head.keyof || head.base_end != base.end || head.end != base.end ||
       field.kind != TypeSyntaxKind.ObjectProperty || field.end != base.end || field.optional ||
       field.token.kind != TokenKind.Identifier { return empty; }
    return Span { start: base.start + 2, end: field.end };
}

fn nullable_field_primitive(checker: Checker&, source: const u8[:], field: Span) -> u8 {
    var types = TYPE_UNKNOWN;
    for i in field.start..field.end {
        let part .= checker.type_members[i];
        if part.kind != TypeSyntaxKind.Name || part.keyof || part.intersection || part.end != i + 1 { return TYPE_UNKNOWN; }
        let kind = primitive_type(source, part.token);
        if kind == TYPE_UNKNOWN || kind == TYPE_VOID || kind == TYPE_NEVER { return TYPE_UNKNOWN; }
        types |= kind;
    }
    let base = types & ~TYPE_NULLISH;
    return if base != TYPE_UNKNOWN && (base & (base - 1)) == 0 { types } else { TYPE_UNKNOWN };
}

// An incompatible write cannot establish the non-null branch of the
// declared union. Check the previous source before using that assignment.
fn invalid_nested_write(checker: Checker&, source: const u8[:], owner: i64, index: i64, field: Span,
                        key: const u8[:], inner: const u8[:], expected: u8) -> bool {
    let expressions = checker.expressions;
    let slot = flow_slot(checker, source, checker.declarations[owner], expressions, index);
    if slot < 0 { return false; }
    let fact = flow_at(checker, slot, index);
    if fact.value < 0 { return false; }
    let flow .= checker.flow_values[fact.value];
    if flow.kind != FlowValueKind.Assignment || flow.operator != '=' || flow.left < 0 { return false; }
    let previous = ungroup(expressions, flow.left);
    if expressions[previous].kind != ExpressionKind.Leaf { return false; }
    let first, last, _ = expression_annotation(checker, source, checker.declarations, expressions, owner, previous);
    let from = required_object_field(checker, source, Span { start: first, end: last });
    let value = required_object_field(checker, source, from);
    if value.start >= value.end || !spells(source, checker.type_members[from.start - 1].token, key) ||
       !spells(source, checker.type_members[value.start - 1].token, inner) { return false; }
    let actual = nullable_field_primitive(checker, source, value);
    if actual == TYPE_UNKNOWN { return false; }
    return !assignable(actual, expected) || (annotation_nullish_type(checker, source, from.start, from.end) &
                                           ~annotation_nullish_type(checker, source, field.start, field.end)) != 0;
}

// For inline records, report the first failing level. A nullable source may
// fail before either property is compared, unless control flow narrowed it.
fn check_nested_object_write(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                             target: Span, value: i64, offset: i64) -> bool {
    if !checker.strict_null_checks || target.start + 4 >= target.end { return false; }
    let expressions = checker.expressions;
    let index = ungroup(expressions, value);
    if expressions[index].kind != ExpressionKind.Leaf { return false; }
    let to = required_object_field(checker, source, target);
    let right = required_object_field(checker, source, to);
    if right.start >= right.end { return false; }
    let first, last, _ = expression_annotation(checker, source, checker.declarations, expressions, owner, index);
    let input = Span { start: first, end: last };
    let from = required_object_field(checker, source, input);
    let left = required_object_field(checker, source, from);
    if left.start >= left.end { return false; }
    let nodes = checker.type_members;
    let key = object_member_name(source, nodes[to.start - 1].token);
    let inner = object_member_name(source, nodes[right.start - 1].token);
    if !spells(source, nodes[from.start - 1].token, key) || !spells(source, nodes[left.start - 1].token, inner) { return false; }
    let actual = nullable_field_primitive(checker, source, left);
    let expected = nullable_field_primitive(checker, source, right);
    if actual == TYPE_UNKNOWN || expected == TYPE_UNKNOWN { return false; }
    var nullish = expression_nullish_type(checker, source, checker.declarations, expressions, owner, index);
    let declared = annotation_nullish_type(checker, source, first, last);
    if nullish != declared && invalid_nested_write(checker, source, owner, index, from, key, inner, actual) {
        nullish = declared;
    }
    let outer = nullish & ~annotation_nullish_type(checker, source, target.start, target.end);
    let rejected = annotation_nullish_type(checker, source, from.start, from.end) &
                   ~annotation_nullish_type(checker, source, to.start, to.end);
    if outer == 0 && rejected == 0 && assignable(actual, expected) { return false; }
    let origin = Span { start: from.start - 2, end: from.end };
    let goal = Span { start: to.start - 2, end: to.end };
    var supplied = Diagnostics {};
    var wanted = Diagnostics {};
    if !append_jsx_prop_annotation(checker, source, checker.declarations, origin, false, supplied) ||
       !append_jsx_prop_annotation(checker, source, checker.declarations, goal, false, wanted) { return false; }
    if nullish != 0 {
        supplied.text.append(" | ");
        append_type(supplied, nullish);
    }
    var detail = Diagnostics {};
    if outer != 0 {
        detail.text.append("  Type '");
        append_type(detail, if (outer & TYPE_UNDEFINED) != 0 { TYPE_UNDEFINED } else { TYPE_NULL });
        detail.text.append("' is not assignable to type '");
        detail.text.append(wanted.text);
        detail.text.append("'.\n");
    } else if rejected != 0 {
        detail.text.append("  Types of property '");
        detail.text.append(key);
        detail.text.append("' are incompatible.\n    Type '");
        if !append_jsx_prop_annotation(checker, source, checker.declarations, from, false, detail) { return false; }
        detail.text.append("' is not assignable to type '");
        if !append_jsx_prop_annotation(checker, source, checker.declarations, to, false, detail) { return false; }
        detail.text.append("'.\n      Type '");
        append_type(detail, if (rejected & TYPE_UNDEFINED) != 0 { TYPE_UNDEFINED } else { TYPE_NULL });
        detail.text.append("' is not assignable to type '");
        if !append_jsx_prop_annotation(checker, source, checker.declarations, to, false, detail) { return false; }
        detail.text.append("'.\n");
    } else {
        detail.text.append("  The types of '");
        detail.text.append(key);
        detail.text.push('.');
        detail.text.append(inner);
        detail.text.append("' are incompatible between these types.\n    Type '");
        append_type(detail, actual);
        detail.text.append("' is not assignable to type '");
        append_type(detail, argument_target(actual, expected));
        detail.text.append("'.\n");
        append_union_mismatch(detail, actual, expected, false, "", "    ");
    }
    report_assignment_difference(checker, source, path, offset, supplied.text, wanted.text, false);
    checker.diagnostics.text.append(detail.text);
    return true;
}

fn check_nullable_object_assignment(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                                    target: Span, value: i64, offset: i64, optional: bool = false,
                                    argument: bool = false, exact_optional: bool = false) -> bool {
    if !checker.strict_null_checks || target.start >= target.end || value < 0 { return false; }
    let expressions = checker.expressions;
    let index = ungroup(expressions, value);
    let node .= expressions[index];
    if node.kind != ExpressionKind.Leaf && node.kind != ExpressionKind.Property { return false; }
    let part = nonnull_union_constituent(checker, source, target);
    let base = if part.start < part.end { part } else { target };
    if !structural_target(checker, source, base) { return false; }
    var allowed = annotation_nullish_type(checker, source, target.start, target.end);
    if optional { allowed |= TYPE_UNDEFINED; }
    if allowed == TYPE_NULLISH { return false; }
    let nullish = expression_nullish_type(checker, source, checker.declarations, expressions, owner, index);
    let rejected = nullish & ~allowed;
    if rejected == 0 { return false; }
    if node.kind == ExpressionKind.Property && nullish_only_object(checker, source, owner, ungroup(expressions, node.left)) {
        return false;
    }
    let start, end, _ = expression_annotation(checker, source, checker.declarations, expressions, owner, index);
    if start >= end { return false; }
    let input = Span { start: start, end: end };
    let from = nonnull_union_constituent(checker, source, input);
    let actual = if from.start < from.end { from } else { input };
    let object = signature_atom(checker, base) && spells(source, checker.type_members[base.start].token, "object");
    var absent = object && nullish_only_object(checker, source, owner, index);
    var supplied = Diagnostics {};
    var expected = Diagnostics {};
    if object {
        if !signature_atom(checker, actual) || !spells(source, checker.type_members[actual.start].token, "object") { return false; }
        supplied.text.append("object");
        expected.text.append("object");
    } else if !append_jsx_prop_annotation(checker, source, checker.declarations, actual, false, supplied) ||
       !append_jsx_prop_annotation(checker, source, checker.declarations, base, false, expected) ||
       supplied.text != expected.text { return false; }
    if node.kind == ExpressionKind.Property && start > 0 && checker.type_members[start - 1].optional {
        let possible = optional_member_types(checker, source, owner, index, TYPE_ALL);
        let narrowed = narrowed_member_mask(checker, source, expressions, owner, index, possible, true);
        absent = (narrowed & ~(TYPE_NULLISH | TYPE_VOID)) == 0;
    }
    if absent { supplied.text.resize(0); }
    else { supplied.text.append(" | "); }
    append_type(supplied, nullish);
    if allowed != 0 {
        expected.text.append(" | ");
        append_type(expected, allowed);
    }
    if exact_optional && (rejected & TYPE_UNDEFINED) != 0 {
        seek_diagnostic(checker, source, offset);
        report_exact_optional_write(checker.diagnostics, path, checker.position, TYPE_UNKNOWN, TYPE_UNKNOWN,
                                    supplied.text, expected.text);
        checker.failed = true;
    } else {
        report_assignment_difference(checker, source, path, offset, supplied.text, expected.text, argument);
    }
    if absent && (!object || nullish != TYPE_NULLISH) { return true; }
    if argument && node.kind == ExpressionKind.Property && checker.diagnostics.track_entries {
        checker.diagnostics.entries[checker.diagnostics.entries.len - 1].extended_span = true;
    }
    checker.diagnostics.text.append("  Type '");
    append_type(checker.diagnostics, if (rejected & TYPE_UNDEFINED) != 0 { TYPE_UNDEFINED } else { TYPE_NULL });
    checker.diagnostics.text.append("' is not assignable to type '");
    checker.diagnostics.text.append(expected.text);
    checker.diagnostics.text.append("'.\n");
    return true;
}

// Array<T> displays the same element name as T[], including namespace-local
// references whose spelling is shorter than their qualified annotation.
fn append_nullish_array_target(checker: Checker&, source: const u8[:], owner: i64, span: Span, display: Diagnostics&) -> bool {
    let head .= checker.type_members[span.start];
    if head.kind != TypeSyntaxKind.Generic || head.arguments != 1 || head.base_end != span.end ||
       (!spells(source, head.token, "Array") && !spells(source, head.token, "ReadonlyArray")) ||
       !unshadowed_standard_type(checker, source, head.token) { return false; }
    let element = Span { start: span.start + 1, end: span.end };
    let part .= checker.type_members[element.start];
    if part.kind != TypeSyntaxKind.Qualified && part.kind != TypeSyntaxKind.Generic { return false; }
    let saved = display.text.len;
    if spells(source, head.token, "ReadonlyArray") { display.text.append("readonly "); }
    if !append_assignment_reference(checker, source, TypeView { syntax: element, owner: owner }, display) {
        display.text.resize(saved);
        return false;
    }
    display.text.append("[]");
    return true;
}

fn check_nullish_structure(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                           span: Span, actual: u8, offset: i64, optional: bool = false) -> bool {
    if !checker.strict_null_checks || (actual != TYPE_NULL && actual != TYPE_UNDEFINED) ||
       (optional && actual == TYPE_UNDEFINED) || span.start >= span.end || !structural_target(checker, source, span) { return false; }
    var display = Diagnostics {};
    let view = TypeView { syntax: span, owner: owner };
    if checker.type_members[span.start].kind == TypeSyntaxKind.GenericFunction {
        if !append_identity_type(checker, source, view, display) { return false; }
    } else if !append_nullish_array_target(checker, source, owner, span, display) &&
              !append_assertion_target(checker, source, owner, span, display) &&
              !append_assignment_reference(checker, source, view, display) &&
              !append_jsx_prop_annotation(checker, source, checker.declarations, span, false, display) { return false; }
    if optional { display.text.append(" | undefined"); }
    var supplied = Diagnostics {};
    append_type(supplied, actual);
    seek_diagnostic(checker, source, offset);
    report_named_type_mismatch(checker.diagnostics, path, checker.position, supplied.text, display.text);
    checker.failed = true;
    return true;
}

fn assignment_type_parameter(checker: Checker&, source: const u8[:], start: i64, end: i64) -> i64 {
    // Invalid parameter names still produce TS2368, but references to a
    // type keyword keep their usual meaning during error recovery.
    if start >= 0 && start + 1 == end && keyword_type(source, checker.type_members[start].token) { return -1; }
    let index = index_type_parameter(checker, source, start, end);
    let class = checker.static_class_generics;
    if index >= class.start && index < class.end { return -1; }
    if index >= 0 || start < 0 || start + 1 != end { return index; }
    let enclosing = checker.enclosing_class_generics;
    let node .= checker.type_members[start];
    if enclosing.start >= enclosing.end || node.kind != TypeSyntaxKind.Name || node.keyof { return -1; }
    return find_type_parameter(checker.type_members, source, source[node.token.start..node.token.end],
                               enclosing.start, enclosing.end);
}

// Follow a chain such as V extends U extends T before comparing terminal
// constraints. The chain itself proves assignability to each ancestor.
fn assignment_constraint(checker: Checker&, source: const u8[:], start: i64, target: i64) -> const u8[:], bool, bool {
    var index = start;
    for _ in 24 {
        if index == target { return "", true, true; }
        let last = checker.type_members[index].base_end;
        if last == index + 1 { return "", false, true; }
        if last != index + 2 { break; }
        let node .= checker.type_members[index + 1];
        if node.kind == TypeSyntaxKind.Object { return "{}", false, true; }
        if node.kind != TypeSyntaxKind.Name || node.keyof { break; }
        let next = assignment_type_parameter(checker, source, index + 1, last);
        if next < 0 {
            let name = source[node.token.start..node.token.end];
            return if name == "any" { "unknown" } else { name }, false, true;
        }
        // A circular constraint already has TS2313. The parameter still
        // participates in assignments, with no usable upper bound.
        if next == start { return "", false, true; }
        index = next;
    }
    return "", false, false;
}

// A union constraint is widened for a primitive assignment. Boolean is
// represented as a single mask bit, but has two literal constituents.
fn check_constraint_union(checker: Checker&, source: const u8[:], path: const u8[:], first: i64, offset: i64,
                          text: const u8[:], nodes: const TypeSyntax[:], parameter: i64) -> bool {
    if first < 0 { return false; }
    let expected = primitive_type(source, checker.type_members[first].token);
    if expected == TYPE_UNKNOWN || expected == TYPE_NEVER { return false; }
    let end = nodes[parameter].base_end;
    if end <= parameter + 1 { return false; }
    var actual = TYPE_UNKNOWN;
    for index in parameter + 1..end {
        let part .= nodes[index];
        if part.kind != TypeSyntaxKind.Name || part.keyof || part.intersection || part.end != index + 1 { return false; }
        let mask = annotation_member_type(text, part.token);
        if mask == TYPE_UNKNOWN || mask == TYPE_NEVER { return false; }
        actual |= mask;
    }
    if !checker.strict_null_checks { actual &= ~TYPE_NULLISH; }
    if (end == parameter + 2 && actual != TYPE_BOOLEAN) || actual == TYPE_UNKNOWN ||
       assignable(actual, expected, checker.strict_null_checks) { return false; }
    seek_diagnostic(checker, source, offset);
    let distinct = end > parameter + 2 && (actual == TYPE_STRING || actual == TYPE_NUMBER || actual == TYPE_BIGINT);
    report_type_mismatch(checker.diagnostics, path, checker.position, actual, expected, distinct);
    checker.failed = true;
    return true;
}

fn check_callback_parameter_source(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                                    target: i64, first: i64, index: i64, offset: i64) -> bool {
    if checker.declared_context_scopes == 0 || local_reference(checker, index) >= 0 { return false; }
    let token = checker.expressions[index].token;
    let arrow = arrow_parameter(checker, source, checker.expressions, owner, source[token.start..token.end]);
    if arrow < 0 || checker.expressions[arrow].kind != ExpressionKind.ArrowParameter { return false; }
    let view = declared_callback_type(checker, arrow);
    if view.file < 0 || view.signature < 0 || view.syntax.start + 1 != view.syntax.end { return false; }
    let nodes = declared_type_members(checker, view.file);
    let text = declared_type_source(checker, view.file);
    let input .= nodes[view.syntax.start];
    if input.kind != TypeSyntaxKind.Name || input.keyof { return false; }
    let name = text[input.token.start..input.token.end];
    var parameter = view.signature + 1;
    for _ in nodes[view.signature].arguments {
        let formal .= nodes[parameter];
        if spells(text, formal.token, name) {
            if formal.base_end == parameter + 1 {
                return compare_parameter_source(checker, source, path, target, first, offset, name, "");
            }
            if target < 0 && check_constraint_union(checker, source, path, first, offset, text, nodes, parameter) { return true; }
            if formal.base_end != parameter + 2 { return false; }
            if nodes[parameter + 1].kind == TypeSyntaxKind.Object {
                return compare_parameter_source(checker, source, path, target, first, offset, name, "{}");
            }
            let bound = nodes[parameter + 1].token;
            if nodes[parameter + 1].kind != TypeSyntaxKind.Name || spells(text, bound, "never") { return false; }
            return compare_parameter_source(checker, source, path, target, first, offset, name, text[bound.start..bound.end]);
        }
        parameter = formal.end;
    }
    return false;
}

fn parameter_union(checker: Checker&, source: const u8[:], span: Span) -> bool {
    if span.start < 0 || span.start >= span.end { return false; }
    for at in span.start..span.end {
        let part .= checker.type_members[at];
        if part.intersection || part.end != at + 1 || assignment_type_parameter(checker, source, at, at + 1) < 0 {
            return false;
        }
    }
    return true;
}

fn append_parameter_union(checker: Checker&, source: const u8[:], span: Span, display: Diagnostics&) {
    var parts: i64[>..] = [];
    for index in span.start..span.end {
        let token = checker.type_members[index].token;
        let name = source[token.start..token.end];
        var at = parts.len;
        while at > 0 {
            let previous = checker.type_members[parts[at - 1]].token;
            if compare(source[previous.start..previous.end], name) <= 0 { break; }
            at -= 1;
        }
        if at > 0 && spells(source, checker.type_members[parts[at - 1]].token, name) { continue; }
        parts.push(index);
        var i = parts.len - 1;
        while i > at { parts[i] = parts[i - 1]; i -= 1; }
        parts[at] = index;
    }
    for part, ordinal in parts {
        if ordinal > 0 { display.text.append(" | "); }
        append_token(source, checker.type_members[part].token, display.text);
    }
}

// Each source constituent must reach some target constituent. Follow
// parameter bounds transitively, declining cycles or non-parameter bounds.
recursive fn unmatched_parameter(checker: Checker&, source: const u8[:], from: Span, to: Span,
                                 budget: i64&) -> i64, bool {
    let members = checker.type_members;
    var mismatch = -1;
    for i in from.start..from.end {
        if budget <= 0 { return -1, false; }
        budget -= 1;
        let parameter = assignment_type_parameter(checker, source, i, i + 1);
        var accepted = false;
        for j in to.start..to.end {
            if parameter == assignment_type_parameter(checker, source, j, j + 1) { accepted = true; break; }
        }
        if accepted { continue; }
        let bound = Span { start: parameter + 1, end: members[parameter].base_end };
        if bound.start < bound.end {
            if !parameter_union(checker, source, bound) { return -1, false; }
            let other, known = unmatched_parameter(checker, source, bound, to, budget);
            if !known { return -1, false; }
            if other < 0 { continue; }
        }
        if mismatch < 0 { mismatch = i; }
        else {
            let a = members[i].token;
            let b = members[mismatch].token;
            if compare(source[a.start..a.end], source[b.start..b.end]) < 0 { mismatch = i; }
        }
    }
    return mismatch, true;
}

// A target such as U | object accepts T if its constraint supplies either
// constituent. Display the intrinsic type first regardless of source order.
fn check_mixed_parameter_union(checker: Checker&, source: const u8[:], path: const u8[:], offset: i64,
                               from: Span, to: Span) -> bool {
    if from.start < 0 || from.start + 1 != from.end || to.start < 0 || to.start + 2 != to.end { return false; }
    let nodes = checker.type_members;
    for at in to.start..to.end {
        let part .= nodes[at];
        if part.kind != TypeSyntaxKind.Name || part.keyof || part.intersection || part.end != at + 1 { return false; }
    }
    let left = assignment_type_parameter(checker, source, from.start, from.end);
    if left < 0 { return false; }
    let first = assignment_type_parameter(checker, source, to.start, to.start + 1);
    let right = if first >= 0 { first } else { assignment_type_parameter(checker, source, to.start + 1, to.end) };
    if right < 0 || right == left { return false; }
    let token = nodes[if first >= 0 { to.start + 1 } else { to.start }].token;
    let name = source[token.start..token.end];
    if !contains_sorted_name("bigint boolean number object string", name) { return false; }
    let bound, related, known = assignment_constraint(checker, source, left, right);
    if !known || related || bound == name || (name == "object" && bound == "{}") { return false; }
    if bound.len > 0 && !contains_sorted_name("bigint boolean number object string unknown {}", bound) { return false; }
    var detail = bound;
    if nodes[left].base_end == left + 2 && assignment_type_parameter(checker, source, left + 1, left + 2) >= 0 {
        let parent = nodes[left + 1].token;
        if bound.len > 0 { return false; }
        detail = source[parent.start..parent.end];
    }
    var expected = Diagnostics {};
    expected.text.append(name);
    expected.text.append(" | ");
    append_token(source, nodes[right].token, expected.text);
    let input = nodes[left].token;
    report_assignment_difference(checker, source, path, offset, source[input.start..input.end], expected.text, false);
    if detail.len > 0 && detail != "unknown" {
        checker.diagnostics.text.append("  Type '");
        checker.diagnostics.text.append(detail);
        checker.diagnostics.text.append("' is not assignable to type '");
        checker.diagnostics.text.append(expected.text);
        checker.diagnostics.text.append("'.\n");
    }
    return true;
}

fn check_parameter_union(checker: Checker&, source: const u8[:], path: const u8[:], offset: i64,
                         from: Span, to: Span) -> bool {
    if check_mixed_parameter_union(checker, source, path, offset, from, to) { return true; }
    if !parameter_union(checker, source, to) || !parameter_union(checker, source, from) { return false; }
    let nodes = checker.type_members;
    let left = assignment_type_parameter(checker, source, from.start, from.start + 1);
    let right = assignment_type_parameter(checker, source, to.start, to.start + 1);
    let single = to.start + 1 == to.end;
    let bound = Span { start: left + 1, end: nodes[left].base_end };
    if single && from.start + 1 == from.end && bound.end <= bound.start + 1 && nodes[right].base_end <= right + 2 {
        return false;
    }
    if single && nodes[right].base_end > right + 1 &&
       !parameter_union(checker, source, Span { start: right + 1, end: nodes[right].base_end }) { return false; }
    var budget = 64;
    let miss, known = unmatched_parameter(checker, source, from, to, budget);
    if !known || miss < 0 { return false; }
    let expand = !single && from.start + 1 == from.end && bound.start < bound.end;
    var nested = miss;
    if expand {
        let part, complete = unmatched_parameter(checker, source, bound, to, budget);
        if !complete || part < 0 { return false; }
        nested = part;
    }
    var actual = Diagnostics {};
    var expected = Diagnostics {};
    append_parameter_union(checker, source, from, actual);
    append_parameter_union(checker, source, to, expected);
    seek_diagnostic(checker, source, offset);
    let message = checker.diagnostics;
    report_named_type_mismatch(message, path, checker.position, actual.text, expected.text);
    if single {
        append_parameter_mismatch(message, actual.text, expected.text, "");
    } else {
        if expand {
            message.text.append("  Type '");
            append_parameter_union(checker, source, bound, message);
            message.text.append("' is not assignable to type '");
            message.text.append(expected.text);
            message.text.append("'.\n");
        }
        if (expand && bound.start + 1 < bound.end) || from.start + 1 < from.end {
            message.text.append(if expand { "    Type '" } else { "  Type '" });
            append_token(source, nodes[nested].token, message.text);
            message.text.append("' is not assignable to type '");
            message.text.append(expected.text);
            message.text.append("'.\n");
        }
    }
    checker.failed = true;
    return true;
}

fn intersection_interface_fields(checker: Checker&, source: const u8[:], name: const u8[:]) -> Span {
    let empty = Span { start: 0, end: 0 };
    let index = get(checker.aliases, name);
    if index == null { return empty; }
    let declaration .= checker.declarations[index];
    if !declaration.interface_type || declaration.generic_count != 0 ||
       other_named_interface(checker, name, declaration.name.start) { return empty; }
    let nodes = checker.type_members;
    let fields = declaration_type_shape(nodes, declaration);
    var at = fields.start;
    while at < fields.end {
        let field .= nodes[at];
        if field.kind != TypeSyntaxKind.ObjectProperty || field.optional || field.token.kind != TokenKind.Identifier ||
           field.end != at + 2 || (nodes[at + 1].kind != TypeSyntaxKind.ImplicitAny &&
           primitive_type(source, nodes[at + 1].token) == TYPE_UNKNOWN) { return empty; }
        at = field.end;
    }
    return fields;
}

// A constituent may satisfy a constraint without satisfying every possible
// instantiation. A parameter that extends the target itself is sufficient.
fn check_intersection_source(checker: Checker&, source: const u8[:], path: const u8[:], target: i64,
                             first: i64, input: Span, offset: i64) -> bool {
    let nodes = checker.type_members;
    if input.start < 0 || input.start + 1 >= input.end || !nodes[input.start + 1].intersection { return false; }
    var constraint = source[0..0];
    var required = Span { start: 0, end: 0 };
    if target >= 0 {
        let bound, _, known = assignment_constraint(checker, source, target, -1);
        if !known { return false; }
        if bound.len > 0 && bound != "unknown" {
            required = intersection_interface_fields(checker, source, bound);
            if required.start >= required.end { return false; }
            constraint = bound;
        }
    } else {
        let primitive = primitive_type(source, nodes[first].token);
        if primitive != TYPE_NUMBER && primitive != TYPE_STRING && primitive != TYPE_BOOLEAN && primitive != TYPE_BIGINT { return false; }
    }
    var satisfied = false;
    var keys: i64[32] = default<i64[32]>();
    var count = 0;
    var overlap = false;
    for at in input.start..input.end {
        let node .= nodes[at];
        if node.kind != TypeSyntaxKind.Name || node.keyof || node.end != at + 1 ||
           (at > input.start && !node.intersection) { return false; }
        var name = source[node.token.start..node.token.end];
        let parameter = assignment_type_parameter(checker, source, at, at + 1);
        if parameter >= 0 {
            let bound, matches, known = assignment_constraint(checker, source, parameter, target);
            if !known || matches { return false; }
            if bound.len == 0 || bound == "unknown" { continue; }
            name = bound;
        }
        let fields = intersection_interface_fields(checker, source, name);
        if fields.start >= fields.end { return false; }
        if name == constraint { satisfied = true; }
        var field = fields.start;
        while field < fields.end {
            let key = object_member_name(source, nodes[field].token);
            // Conflicting discriminants can reduce the whole source to never.
            for prior in keys[..count] {
                if spells(source, nodes[prior].token, key) { return false; }
            }
            if count == keys.len { return false; }
            keys[count] = field;
            count += 1;
            var wanted = required.start;
            while wanted < required.end {
                if spells(source, nodes[wanted].token, key) { overlap = true; }
                wanted = nodes[wanted].end;
            }
            field = nodes[field].end;
        }
    }
    if count == 0 || (overlap && !satisfied) { return false; }
    var display = Diagnostics {};
    if !append_intersection_property_type(checker, source, checker.declarations, input, display) { return false; }
    return compare_parameter_source(checker, source, path, target, first, offset, display.text,
                                    if satisfied { constraint } else { "" });
}

// A mutable local initialized from an unnarrowed parameter keeps its type T
// across writes, even when both T and its constraint have no scalar mask.
fn check_inferred_parameter_write(checker: Checker&, source: const u8[:], path: const u8[:],
                                  owner: i64, target: i64, value: i64) -> bool {
    if checker.generic_start == checker.generic_end || checker.arrow_scopes.len > 0 { return false; }
    let expressions = checker.expressions;
    let input = ungroup(expressions, value);
    if expressions[input].kind != ExpressionKind.Leaf { return false; }
    let local = local_reference(checker, target);
    if local < 0 { return false; }
    let binding .= checker.locals[local];
    if !binding.mutable || binding.initializer < 0 || binding.binding_root >= 0 ||
       binding.type_start != binding.type_end { return false; }
    let init = ungroup(expressions, binding.initializer);
    let token = expressions[init].token;
    if expressions[init].kind != ExpressionKind.Leaf || token.kind != TokenKind.Identifier ||
       local_reference(checker, init) >= 0 ||
       (init < checker.saved_facts.len && checker.saved_facts[init].fact.value >= 0) { return false; }
    let index = find_parameter(checker, source, checker.declarations[owner], source[token.start..token.end]);
    if index < 0 { return false; }
    let formal .= checker.parameters[index];
    if formal.optional || formal.type_start + 1 != formal.type_end { return false; }
    let parameter = assignment_type_parameter(checker, source, formal.type_start, formal.type_end);
    if parameter < 0 || checker.type_members[parameter].base_end != parameter + 2 { return false; }
    return check_parameter_source(checker, source, path, owner, parameter, formal.type_start, input,
                                  expressions[target].token.start, formal.type_end);
}

// A key filter may discard a property but cannot introduce a new name.
// Only inspect the result branches of a conditional remapping.
recursive fn introduces_mapped_key(checker: Checker&, source: const u8[:], view: TypeView, key: const u8[:],
                                   remaining: i64 = 8) -> bool {
    let nodes = checker.type_members;
    let end = view.syntax.end;
    var at = view.syntax.start;
    if remaining <= 0 || at >= end { return false; }
    let condition = nodes[at].end;
    if condition < end && nodes[condition].kind == TypeSyntaxKind.Conditional && nodes[condition].end == end {
        let branch .= nodes[condition];
        return introduces_mapped_key(checker, source, type_view_slice(view, branch.base_end, branch.arguments), key, remaining - 1) ||
               introduces_mapped_key(checker, source, type_view_slice(view, branch.arguments, end), key, remaining - 1);
    }
    while at < end {
        let part .= nodes[at];
        if part.end <= at || part.end > end || part.keyof || part.intersection ||
           (part.end < end && nodes[part.end].intersection) { return false; }
        let name = object_member_name(source, part.token);
        if part.kind == TypeSyntaxKind.Template { return true; }
        if part.kind == TypeSyntaxKind.Name && part.end == at + 1 {
            if part.token.kind == TokenKind.String || part.token.kind == TokenKind.Number ||
               (name != key && (name == "string" || name == "number" || name == "symbol")) { return true; }
        }
        if part.kind == TypeSyntaxKind.Generic && at + 2 == part.end &&
           (name == "Uppercase" || name == "Lowercase" || name == "Capitalize" || name == "Uncapitalize") &&
           projection_builtin(checker, source, type_view_slice(view, at, part.end), name, 1) &&
           spells(source, nodes[at+1].token, key) { return true; }
        at = part.end;
    }
    return false;
}

fn check_remapped_parameter(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                            first: i64, input: i64, offset: i64) -> bool {
    let nodes = checker.type_members;
    let name .= nodes[first];
    if name.kind != TypeSyntaxKind.Generic || name.arguments != 1 || name.keyof || name.end != first + 2 ||
       name.base_end != name.end || owner < 0 { return false; }
    let parameter = assignment_type_parameter(checker, source, input, input + 1);
    if parameter < 0 || assignment_type_parameter(checker, source, first + 1, first + 2) != parameter { return false; }
    let constrained = nodes[parameter].base_end != parameter + 1;
    if constrained && (nodes[parameter].base_end != parameter + 2 ||
                        !spells(source, nodes[parameter+1].token, "object")) { return false; }
    let site = type_view_declaration(checker, source, TypeView { syntax: Span { start: first, end: name.end }, owner: owner });
    if site < 0 { return false; }
    let alias .= checker.declarations[site];
    let start = alias.type_start;
    let body = alias.type_end - 3;
    if !alias.alias || alias.generic_count != 1 || start + 3 > body ||
       nodes[start].kind != TypeSyntaxKind.Mapped || nodes[start].base_end != alias.type_end ||
       nodes[start+1].kind != TypeSyntaxKind.MappedKey || nodes[start+2].kind != TypeSyntaxKind.Name ||
       !nodes[start+2].keyof || nodes[start+2].end != start + 3 { return false; }
    let object = object_member_name(source, nodes[alias.generic_start].token);
    let key = object_member_name(source, nodes[start+1].token);
    let view = TypeView { syntax: Span { start: start, end: alias.type_end }, owner: site };
    if object == key || !spells(source, nodes[start+2].token, object) ||
       !mapped_source_property(checker, source, type_view_slice(view, body, alias.type_end), object, key) { return false; }
    // The parser marks both +? and -? optional. Read the sign following
    // the closing bracket to tell weakening from requiring properties.
    let optional = nodes[start+1].optional;
    if optional {
        var close = scan(source, nodes[body-1].token.end);
        if spells(source, close, ">") { close = scan(source, close.end); }
        if !spells(source, close, "]") { return false; }
        if !scan_spells(source, close.end, "-") {
            if constrained { return false; }
            let keys = type_view_slice(view, start + 3, body);
            if !bare_view_name(checker, source, keys, "never") && !introduces_mapped_key(checker, source, keys, key) {
                return false;
            }
        }
    } else if !introduces_mapped_key(checker, source, type_view_slice(view, start + 3, body), key) { return false; }
    var expected = Diagnostics {};
    append_token(source, name.token, expected.text);
    expected.text.push('<');
    append_token(source, nodes[input].token, expected.text);
    expected.text.push('>');
    report_assignment_difference(checker, source, path, offset, object_member_name(source, nodes[input].token), expected.text, false);
    if constrained { append_assignment_detail(checker.diagnostics, "object", expected.text); }
    return true;
}

fn check_parameter_source(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                          target: i64, first: i64, index: i64, offset: i64, last: i64 = -1,
                          argument: bool = false) -> bool {
    let token = checker.expressions[index].token;
    if token.kind != TokenKind.Identifier { return false; }
    if checker.saved_facts.len > 0 {
        let fact = checker.saved_facts[index].fact.value;
        if fact >= 0 && checker.flow_values[fact].kind != FlowValueKind.Assignment { return false; }
    }
    let start, end, _ = expression_annotation(checker, source, checker.declarations, checker.expressions, owner, index);
    if !argument && target < 0 && first >= 0 && first + 2 == last && start >= 0 && start + 1 == end &&
       check_remapped_parameter(checker, source, path, owner, first, start, offset) { return true; }
    if !argument && target < 0 && first >= 0 && first + 1 == last && start >= 0 && start + 3 == end &&
       check_indexed_constraint(checker, source, path, start, first, offset) { return true; }
    if !argument && first >= 0 && last == first + 1 &&
       check_intersection_source(checker, source, path, target, first, Span { start: start, end: end }, offset) { return true; }
    if !argument && last > first && (target >= 0 || first + 1 < last) &&
       check_parameter_union(checker, source, path, offset, Span { start: start, end: end },
                             Span { start: first, end: last }) { return true; }
    if last > first + 1 {
        if !argument || target >= 0 || last != first + 3 { return false; }
        let nodes = checker.type_members;
        if !builtin_record(checker, source, nodes[first]) || nodes[first].base_end != last ||
           !spells(source, nodes[first + 1].token, "string") ||
           (!spells(source, nodes[first + 2].token, "any") && !spells(source, nodes[first + 2].token, "unknown")) {
            return false;
        }
    }
    if start == end { return !argument && check_callback_parameter_source(checker, source, path, owner, target, first, index, offset); }
    if start < 0 || start + 1 != end { return false; }
    let input .= checker.type_members[start];
    if target >= 0 && input.kind == TypeSyntaxKind.Object && !input.keyof {
        return compare_parameter_source(checker, source, path, target, first, offset, "{}", "{}", argument);
    }
    if input.kind != TypeSyntaxKind.Name || input.keyof { return false; }
    let parameter = assignment_type_parameter(checker, source, start, end);
    let actual = source[input.token.start..input.token.end];
    // A file-level variable was annotated outside the current generic
    // scope. Its declared type can share the parameter's spelling.
    if !argument && target >= 0 && spells(source, checker.type_members[target].token, actual) {
        let symbol = get(checker.symbols, object_member_name(source, token));
        let type_index = get(checker.aliases, actual);
        if symbol != null && type_index != null {
            let variable .= checker.declarations[symbol];
            let alias .= checker.declarations[type_index];
            if variable.type_start == start && variable.type_end == end && !variable.class_member &&
               variable.namespace_owner < 0 && alias.namespace_owner < 0 && alias.generic_count == 0 {
                let constraint, _, known = assignment_constraint(checker, source, target, -1);
                if !known { return false; }
                if alias.interface_type || alias.class_declaration ||
                   (alias.type_start < alias.type_end && checker.type_members[alias.type_start].kind == TypeSyntaxKind.Object &&
                    checker.type_members[alias.type_start].base_end == alias.type_end) {
                    if constraint.len > 0 && !contains_sorted_name("Object bigint boolean number object string unknown {}", constraint) {
                        return false;
                    }
                    return compare_parameter_source(checker, source, path, target, first, offset, actual, "object");
                }
                let primitive = instance_primitive_argument(checker, source, Span { start: alias.type_start, end: alias.type_end });
                if primitive == TYPE_STRING || primitive == TYPE_NUMBER || primitive == TYPE_BOOLEAN || primitive == TYPE_BIGINT {
                    return compare_parameter_source(checker, source, path, target, first, offset,
                                                    primitive_name(primitive), primitive_name(primitive));
                }
                return false;
            }
        }
    }
    if parameter < 0 && target >= 0 && !argument &&
       named_constraint_source(checker, source, owner, target, Span { start: start, end: end }, false) {
        let constraint = checker.type_members[target + 1].token;
        return compare_parameter_source(checker, source, path, target, first, offset, actual,
                                        source[constraint.start..constraint.end]);
    }
    if parameter < 0 && (target < 0 || (actual != "Object" && actual != "Date" && actual != "object" &&
       (boxed_primitive(actual).len == 0 || !unshadowed_standard_type(checker, source, input.token)))) { return false; }
    var bound = actual;
    if parameter >= 0 {
        if !argument && target < 0 && check_constraint_union(checker, source, path, first, offset, source, checker.type_members, parameter) {
            return true;
        }
        let resolved, matches, known = assignment_constraint(checker, source, parameter, target);
        if matches || !known || resolved == "never" { return false; }
        bound = resolved;
    }
    return compare_parameter_source(checker, source, path, target, first, offset, actual, bound, argument);
}

fn compare_parameter_source(checker: Checker&, source: const u8[:], path: const u8[:], target: i64, first: i64,
                            offset: i64, actual: const u8[:], bound: const u8[:], argument: bool = false) -> bool {
    // The right operand of 'in' has an implicit object requirement.
    let name = if first < 0 { "object" } else {
        let expected .= checker.type_members[first];
        let label = source[expected.token.start..expected.token.end];
        if expected.kind == TypeSyntaxKind.Object && expected.end == first + 1 { "{}" }
        else if argument && target < 0 && expected.kind == TypeSyntaxKind.Generic {
            if spells(source, checker.type_members[first + 2].token, "any") { "Record<string, any>" }
            else { "Record<string, unknown>" }
        }
        else if undefined_query_target(checker, source, first) { "undefined" }
        else if expected.kind != TypeSyntaxKind.Name || expected.keyof || expected.token.kind != TokenKind.Identifier ||
                (target < 0 && label != "object" && label != "Object" && primitive_type(source, expected.token) == TYPE_UNKNOWN) { "" }
        else { label }
    };
    if name.len == 0 { return false; }
    let unconstrained = bound.len == 0 || bound == "unknown";
    let primitive = bound == "string" || bound == "number" || bound == "boolean" || bound == "bigint" || bound == "symbol";
    if target >= 0 {
        let constraint, _, known = assignment_constraint(checker, source, target, -1);
        if !known { return false; }
        let named = get(checker.aliases, bound);
        let instance = bound == "Date" || bound == "RegExp" || bound == "Error" || bound == "Object" ||
                       bound == "{}" || boxed_primitive(bound).len > 0 ||
                       (named != null && (checker.declarations[named].interface_type || checker.declarations[named].class_declaration));
        let compatible = constraint == "unknown" || (!unconstrained && (bound == constraint ||
            ((constraint == "Object" || constraint == "{}") && (primitive || bound == "object" || instance)) ||
            (constraint == "object" && instance) || (primitive && boxed_primitive(constraint) == bound)));
        if !argument && actual == name {
            seek_diagnostic(checker, source, offset);
            append_diagnostic_position(checker.diagnostics, path, checker.position);
            checker.diagnostics.text.append("TS2719: Type '");
            checker.diagnostics.text.append(actual);
            checker.diagnostics.text.append("' is not assignable to type '");
            checker.diagnostics.text.append(name);
            checker.diagnostics.text.append("'. Two different types with this name exist, but they are unrelated.\n");
        } else { report_assignment_difference(checker, source, path, offset, actual, name, argument); }
        append_parameter_mismatch(checker.diagnostics, actual, name, if compatible { constraint } else { "" });
        if compatible && actual == "Object" && bound == actual {
            checker.diagnostics.text.append("    The 'Object' type is assignable to very few other types. Did you mean to use the 'any' type instead?\n");
        }
    } else {
        let object_constraint = name != "object" && (bound == "{}" || bound == "object" || bound == "Date" ||
                                                      bound == "RegExp" || bound == "Error");
        if name == "Record<string, any>" || name == "Record<string, unknown>" {
            if !primitive && (!unconstrained || (!checker.strict_null_checks && name == "Record<string, any>")) { return false; }
        } else if name == "{}" || name == "Object" {
            if !unconstrained || !checker.strict_null_checks { return false; }
        } else if name == bound || (!unconstrained && !primitive && !object_constraint) { return false; }
        report_assignment_difference(checker, source, path, offset, actual, name, argument);
        if primitive || object_constraint {
            checker.diagnostics.text.append("  Type '");
            checker.diagnostics.text.append(bound);
            checker.diagnostics.text.append("' is not assignable to type '");
            checker.diagnostics.text.append(name);
            checker.diagnostics.text.append("'.\n");
        }
    }
    checker.failed = true;
    return true;
}

// Fresh object literals must also pass the constraint's excess property
// check before we can explain the error in terms of a narrower subtype.
fn check_parameter_object_literal(checker: Checker&, source: const u8[:], path: const u8[:],
                                 parameter: i64, index: i64, offset: i64) -> bool {
    let nodes = checker.type_members;
    let formal .= nodes[parameter];
    let start = parameter + 1;
    if start >= formal.base_end { return false; }
    let bound .= nodes[start];
    if bound.kind != TypeSyntaxKind.Object && bound.kind != TypeSyntaxKind.Name { return false; }
    if bound.base_end != formal.base_end || bound.keyof { return false; }
    let name = object_member_name(source, bound.token);
    let broad = bound.kind == TypeSyntaxKind.Name && (name == "object" || name == "unknown");
    let first, last = object_member_span(checker, source, checker.declarations, start, formal.base_end);
    if !broad && first == 0 && last == 0 { return false; }
    let expressions = checker.expressions;
    let fields = expressions[index].left;
    var compatible = true;
    var at = first;
    while at < last {
        let property .= nodes[at];
        if property.kind != TypeSyntaxKind.ObjectProperty || property.end != at + 2 ||
           nodes[at + 1].kind != TypeSyntaxKind.Name || primitive_type(source, nodes[at + 1].token) == TYPE_UNKNOWN {
            return false;
        }
        let key = object_member_name(source, property.token);
        if !property.optional && object_literal_property(source, expressions, fields, key) < 0 { compatible = false; }
        at = property.end;
    }
    var supplied = Diagnostics {};
    supplied.text.push('{');
    var next = fields;
    while next >= 0 {
        let field .= expressions[next];
        if field.left < 0 || field.alternate >= 0 || spells(source, field.token, "...") { return false; }
        let key = object_member_name(source, field.token);
        if object_literal_property(source, expressions, fields, key) != field.left { return false; }
        let value .= expressions[ungroup(expressions, field.left)];
        if value.kind != ExpressionKind.Leaf { return false; }
        let actual = literal_type(source, value.token);
        if actual != TYPE_STRING && actual != TYPE_NUMBER && actual != TYPE_BOOLEAN && actual != TYPE_BIGINT { return false; }
        let left, right = own_property_annotation(checker, source, key, first, last);
        let expected = if left < right { primitive_type(source, nodes[left].token) } else { TYPE_UNKNOWN };
        if first < last && actual != expected { compatible = false; }
        supplied.text.push(' ');
        if !append_index_property_name(source, field.token, supplied) { return false; }
        supplied.text.append(": ");
        if actual == TYPE_BOOLEAN && expected == TYPE_BOOLEAN { append_token(source, value.token, supplied.text); }
        else { append_type(supplied, actual); }
        supplied.text.push(';');
        next = field.right;
    }
    if fields >= 0 { supplied.text.push(' '); }
    supplied.text.push('}');
    var constraint = Diagnostics {};
    if compatible {
        if bound.kind == TypeSyntaxKind.Name { constraint.text.append(name); }
        else if !append_jsx_object_annotation(checker, source, checker.declarations, Span { start: first, end: last },
                                              constraint, 8) { return false; }
    }
    seek_diagnostic(checker, source, offset);
    report_parameter_assignment(checker.diagnostics, path, checker.position, supplied.text,
                                object_member_name(source, formal.token), constraint.text);
    checker.failed = true;
    return true;
}

// The left branch of a fallback is non-nullable. A bare type parameter
// on the right can still supply null or undefined to the empty object type.
fn check_parameter_fallback(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                            index: i64, offset: i64) -> bool {
    let node .= checker.expressions[index];
    if node.kind != ExpressionKind.Binary || (!spells(source, node.token, "||") && !spells(source, node.token, "??")) {
        return false;
    }
    let left = operand_type_parameter(checker, source, owner, node.left);
    if left < 0 { return false; }
    // In x ?? x the second read is narrowed to the nullish branch,
    // but the expression as a whole still has the original type of x.
    let right = if same_key_reference(source, checker.expressions, node.left, node.right) { left }
                else { operand_type_parameter(checker, source, owner, node.right) };
    if right < 0 { return false; }
    let constraint, _, known = assignment_constraint(checker, source, right, -1);
    if !known || (constraint.len > 0 && constraint != "unknown") { return false; }
    let bound, covered, resolved = assignment_constraint(checker, source, left, right);
    if !resolved || (!covered && bound.len > 0 && bound != "unknown") { return false; }
    let nodes = checker.type_members;
    let name = object_member_name(source, nodes[right].token);
    let end = nodes[right].base_end;
    let parent = assignment_type_parameter(checker, source, right + 1, end);
    if parent >= 0 && nodes[parent].base_end != parent + 1 { return false; }
    if covered {
        report_assignment_difference(checker, source, path, offset, name, "{}", false);
    } else {
        var display = Diagnostics {};
        display.text.append(name);
        display.text.append(" | NonNullable<");
        append_token(source, nodes[left].token, display.text);
        display.text.push('>');
        report_assignment_difference(checker, source, path, offset, display.text, "{}", false);
        append_assignment_detail(checker.diagnostics, name, "{}");
    }
    if parent >= 0 {
        if !covered { checker.diagnostics.text.append("  "); }
        append_assignment_detail(checker.diagnostics, object_member_name(source, nodes[parent].token), "{}");
    }
    return true;
}

fn check_parameter_pair(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                        first: i64, index: i64, actual: u8, offset: i64) -> bool {
    let nodes = checker.type_members;
    let intersection = nodes[first + 1].intersection;
    let nullish = actual == TYPE_NULL || actual == TYPE_UNDEFINED;
    if nullish {
        if !checker.strict_null_checks { return false; }
    } else if !intersection || actual != TYPE_UNKNOWN { return false; }
    let left = assignment_type_parameter(checker, source, first, first + 1);
    let right = assignment_type_parameter(checker, source, first + 1, first + 2);
    if left < 0 || right < 0 || left == right { return false; }
    let input = if nullish { -1 } else { operand_type_parameter(checker, source, owner, index) };
    var required = left;
    if !nullish {
        // A value of type T already satisfies the T part of T & U.
        // A constrained source needs a separate comparison of its bound.
        if input != left && input != right { return false; }
        required = if input == left { right } else { left };
        if nodes[input].base_end != input + 1 { return false; }
    }
    if intersection && nodes[required].base_end > required + 1 {
        if nullish || assignment_type_parameter(checker, source, required + 1, nodes[required].base_end) != input {
            return false;
        }
    }
    let supplied = if nullish { if actual == TYPE_NULL { "null" } else { "undefined" } }
                   else { object_member_name(source, nodes[input].token) };
    var expected = Diagnostics {};
    if intersection {
        append_token(source, nodes[first].token, expected.text);
        expected.text.append(" & ");
        append_token(source, nodes[first + 1].token, expected.text);
    } else {
        append_parameter_union(checker, source, Span { start: first, end: first + 2 }, expected);
    }
    report_assignment_difference(checker, source, path, offset, supplied, expected.text, false);
    if intersection {
        let name = object_member_name(source, nodes[required].token);
        append_assignment_detail(checker.diagnostics, supplied, name);
        checker.diagnostics.text.append("  ");
        append_parameter_mismatch(checker.diagnostics, supplied, name, "");
    }
    return true;
}

// A class extending an invalid base does not acquire the intersection
// with the base type parameter that a well-formed mixin would have.
fn check_class_parameter_value(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                               parameter: i64, value: i64, offset: i64) -> bool {
    let expressions = checker.expressions;
    let index = ungroup(expressions, value);
    let input .= expressions[index];
    var local = -1;
    var inferred = source[..0];
    if input.kind == ExpressionKind.Class {
        local = input.alternate;
        // A direct initializer or assignment names its anonymous class.
        // Parenthesized and returned class expressions have no such name.
        if value == index && offset >= 0 {
            let target = scan(source, offset);
            if target.kind == TokenKind.Identifier &&
               (scan_spells(source, target.end, ":") || scan_spells(source, target.end, "=")) {
                inferred = source[target.start..target.end];
            }
        }
    } else if input.kind == ExpressionKind.Leaf && input.token.kind == TokenKind.Identifier {
        let binding = local_reference(checker, index);
        if binding < 0 { return false; }
        let variable .= checker.locals[binding];
        if variable.class_binding {
            for i in checker.local_classes.len {
                let class .= checker.local_classes[i];
                if class.class_declaration && class.name.start == variable.name.start { local = i; break; }
            }
        } else if !variable.mutable && variable.type_start == variable.type_end && variable.initializer >= 0 &&
                  expressions[variable.initializer].kind == ExpressionKind.Class {
            local = expressions[variable.initializer].alternate;
            inferred = source[variable.name.start..variable.name.end];
        }
    }
    if local < 0 || !non_constructor_constraint(checker, source, parameter) { return false; }
    let class .= checker.local_classes[local];
    if class.initializer >= 0 {
        let base = ungroup(expressions, class.initializer);
        if expressions[base].kind != ExpressionKind.Leaf { return false; }
        let binding = local_reference(checker, base);
        if binding >= 0 {
            if !checker.locals[binding].class_binding { return false; }
        } else {
            let generic = mixin_base_parameter(checker, source, owner, expressions[base].token);
            if generic < 0 || !non_constructor_constraint(checker, source, generic) { return false; }
        }
    }
    let bound, _, known = assignment_constraint(checker, source, parameter, -1);
    if !known { return false; }
    var actual = Diagnostics {};
    actual.text.append("typeof ");
    if class.anonymous { actual.text.append(if inferred.len > 0 { inferred } else { "(Anonymous class)" }); }
    else { append_token(source, class.name, actual.text); }
    let compatible = bound == "object" || bound == "{}" || bound == "unknown";
    seek_diagnostic(checker, source, offset);
    report_parameter_assignment(checker.diagnostics, path, checker.position, actual.text,
        object_member_name(source, checker.type_members[parameter].token), if compatible { bound } else { "" });
    checker.failed = true;
    return true;
}

// A concrete value assignable to a constraint need not be assignable to every
// instantiation of its type parameter. Keep these diagnostics distinct from
// ordinary primitive assignments and preserve the type parameter's name.
fn check_parameter_assignment(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                              first: i64, last: i64, value: i64, actual: u8, offset: i64,
                              element: bool = false, argument: bool = false) -> bool {
    if first < 0 || last <= first || (value < 0 && (actual != TYPE_UNDEFINED || !checker.strict_null_checks)) || actual == TYPE_NEVER ||
       (checker.generic_start == checker.generic_end && checker.arrow_scopes.len == 0) { return false; }
    let node .= checker.type_members[first];
    // A contextual element of T[] shares its syntax node with the array.
    let parameter = if element && node.kind == TypeSyntaxKind.Name && node.end > last && !node.keyof &&
                       node.base_end == last && checker.type_members[last].kind == TypeSyntaxKind.ArraySuffix {
        index_parameter_binding(checker, source, source[node.token.start..node.token.end])
    } else { assignment_type_parameter(checker, source, first, last) };
    let index = if value < 0 { -1 } else { ungroup(checker.expressions, value) };
    if !argument && !element && index >= 0 && owner >= 0 && last == first + 3 &&
       check_indexed_target(checker, source, path, owner, first, index, actual, offset) { return true; }
    if !argument && !element && index >= 0 && last == first + 2 && node.kind == TypeSyntaxKind.Name &&
       check_parameter_pair(checker, source, path, owner, first, index, actual, offset) { return true; }
    if !argument && !element && index >= 0 && checker.strict_null_checks && last == first + 1 &&
       node.kind == TypeSyntaxKind.Object && !node.keyof && node.end == last &&
       check_parameter_fallback(checker, source, path, owner, index, offset) { return true; }
    if (!argument || parameter >= 0) && index >= 0 && actual == TYPE_UNKNOWN {
        // Earlier operands have already been checked for reads and side effects.
        // Only the last operand supplies the type parameter of the value.
        let result = sequence_result(source, checker.expressions, index);
        if checker.expressions[result].kind == ExpressionKind.Leaf &&
           check_parameter_source(checker, source, path, owner, parameter, first, result, offset,
                                  last, argument) { return true; }
    }
    if parameter < 0 || last != first + 1 { return false; }
    if !argument && !element && index >= 0 && owner >= 0 && checker.local_classes.len > 0 &&
       check_class_parameter_value(checker, source, path, owner, parameter, value, offset) { return true; }
    if !argument && index >= 0 && checker.this_class >= 0 &&
       check_this_parameter_input(checker, source, path, owner, parameter, first, index, offset) { return true; }
    if index >= 0 && actual == TYPE_UNKNOWN && !checker.expressions[index].construct &&
       symbol_factory(checker, source, owner, index) {
        return compare_parameter_source(checker, source, path, parameter, first, offset, "symbol", "symbol", argument);
    }
    if !argument && index >= 0 && checker.expressions[index].kind == ExpressionKind.Object &&
       check_parameter_object_literal(checker, source, path, parameter, index, offset) { return true; }
    let empty = index >= 0 && checker.expressions[index].kind == ExpressionKind.Object && checker.expressions[index].left < 0;
    if argument && index >= 0 && !empty && actual == TYPE_UNKNOWN {
        var annotation = Span { start: -1, end: -1 };
        let origin, _ = class_instance_origin(checker, source, checker.expressions, owner, index, annotation);
        if origin >= checker.declaration_base && origin < checker.declaration_base + checker.declarations.len &&
           checker.all_declarations[origin].generic_count == 0 {
            let supplied = class_display_name(checker, origin);
            if supplied.len == 0 { return false; }
            let formal .= checker.type_members[parameter];
            let name = source[formal.token.start..formal.token.end];
            var constraint = source[..0];
            var empty_object = false;
            if formal.base_end == parameter + 2 {
                let bound .= checker.type_members[parameter + 1];
                if bound.kind == TypeSyntaxKind.Object { empty_object = true; }
                else if bound.kind == TypeSyntaxKind.Name {
                    if spells(source, bound.token, "object") || spells(source, bound.token, supplied) {
                        constraint = source[bound.token.start..bound.token.end];
                    } else if primitive_type(source, bound.token) == TYPE_UNKNOWN { return false; }
                } else { return false; }
            } else if formal.base_end > parameter + 1 &&
                      !primitive_constraint(source, checker.type_members, parameter + 1, formal.base_end) { return false; }
            report_assignment_difference(checker, source, path, offset, supplied, name, true);
            append_parameter_mismatch(checker.diagnostics, supplied, name, if empty_object { "{}" } else { constraint });
            return true;
        }
    }
    let constructed = index >= 0 && checker.expressions[index].kind == ExpressionKind.Call &&
                      checker.expressions[index].construct && checker.expressions[index].type_arguments == 0;
    if index >= 0 && !empty && !constructed {
        let expression .= checker.expressions[index];
        if actual == TYPE_UNKNOWN || (actual & (actual - 1)) != 0 ||
           (!checker.strict_null_checks && (actual & TYPE_NULLISH) != 0) { return false; }
        // An expression of type T retains its identity when its constraint or
        // flow type happens to have a primitive representation.
        if expression.kind == ExpressionKind.Leaf && expression.token.kind == TokenKind.Identifier &&
           literal_type(source, expression.token) == TYPE_UNKNOWN && !spells(source, expression.token, "undefined") {
            let start, end, _ = expression_annotation(checker, source, checker.declarations, checker.expressions, owner, index);
            if start < end {
                if index_type_parameter(checker, source, start, end) >= 0 { return false; }
            } else {
                // A binding initialized with a primitive literal has an independent
                // type, unlike an unannotated copy of a generic value.
                if (actual & (TYPE_STRING | TYPE_NUMBER | TYPE_BIGINT | TYPE_BOOLEAN)) == 0 { return false; }
                let prior = prior_variable_initializer(checker, source, checker.expressions, owner, index,
                                                       expression.token.start, false);
                if prior < 0 || checker.expressions[prior].kind != ExpressionKind.Leaf ||
                   literal_type(source, checker.expressions[prior].token) != actual { return false; }
            }
        } else if expression.kind == ExpressionKind.TypeAssertion {
            if index_type_parameter(checker, source, expression.type_start, expression.type_end) >= 0 { return false; }
        } else if expression.kind != ExpressionKind.Leaf && expression.kind != ExpressionKind.Binary &&
                  expression.kind != ExpressionKind.Unary { return false; }
    }
    let formal .= checker.type_members[parameter];
    let name = source[formal.token.start..formal.token.end];
    var supplied = Diagnostics {};
    var constraint = Diagnostics {};
    if constructed {
        let expression .= checker.expressions[index];
        let callee .= checker.expressions[ungroup(checker.expressions, expression.left)];
        if callee.kind != ExpressionKind.Leaf { return false; }
        let text = source[callee.token.start..callee.token.end];
        if contains_sorted_name("Boolean Date Error Number Object RegExp String", text) &&
           standard_static_receiver(checker, source, checker.declarations, checker.expressions, owner, expression.left, text) &&
           unshadowed_standard_type(checker, source, callee.token) {
            return compare_parameter_source(checker, source, path, parameter, first, offset, text, text, argument);
        }
        if formal.base_end != parameter + 2 { return false; }
        let bound .= checker.type_members[parameter + 1];
        if bound.kind != TypeSyntaxKind.Name || !spells(source, bound.token, text) ||
           !standard_static_receiver(checker, source, checker.declarations, checker.expressions, owner, expression.left, text) ||
           !unshadowed_standard_type(checker, source, bound.token) { return false; }
        supplied.text.append(text);
        constraint.text.append(text);
    } else if formal.base_end > parameter + 1 {
        let start = parameter + 1;
        let bound .= checker.type_members[start];
        if bound.kind == TypeSyntaxKind.Object && start + 1 == formal.base_end {
            if (actual & TYPE_NULLISH) == 0 { constraint.text.append("{}"); }
        } else if bound.kind == TypeSyntaxKind.Name && start + 1 == formal.base_end &&
                  (spells(source, bound.token, "unknown") || spells(source, bound.token, "any")) {
            constraint.text.append("unknown");
        } else if bound.kind == TypeSyntaxKind.Name && start + 1 == formal.base_end && spells(source, bound.token, "object") {
            if empty { constraint.text.append("object"); }
        } else if bound.kind == TypeSyntaxKind.Name && start + 1 == formal.base_end &&
                  (spells(source, bound.token, "Object") ||
                   boxed_primitive(source[bound.token.start..bound.token.end]) == primitive_name(actual)) &&
                  unshadowed_standard_type(checker, source, bound.token) {
            if (actual & (TYPE_NULLISH | TYPE_VOID)) == 0 { append_token(source, bound.token, constraint.text); }
        } else if bound.kind == TypeSyntaxKind.Name && start + 1 == formal.base_end &&
                  assignment_type_parameter(checker, source, start, formal.base_end) >= 0 {
            let terminal, _, known = assignment_constraint(checker, source, parameter, -1);
            if !known { return false; }
            if terminal.len > 0 && terminal != "number" && terminal != "string" &&
               terminal != "boolean" && terminal != "bigint" {
                let target = named_constraint_target(checker, source, owner, Span { start: start, end: formal.base_end },
                                                     Span { start: 0, end: 0 });
                if empty || target < 0 || !primitive_missing_class_field(checker, source,
                   Span { start: target, end: target + 1 }, actual) { return false; }
            }
            if !empty && terminal == primitive_name(actual) { constraint.text.append(terminal); }
        } else if (argument || !empty) && bound.kind == TypeSyntaxKind.Name && start + 1 == formal.base_end &&
                  primitive_missing_class_field(checker, source, Span { start: start, end: formal.base_end }, actual) {
            // A missing class member also rules out assignment to its subtype.
        } else {
            var types = TYPE_UNKNOWN;
            var literals = TYPE_UNKNOWN;
            var object = false;
            for part in start..formal.base_end {
                let member .= checker.type_members[part];
                if member.kind != TypeSyntaxKind.Name || member.end != part + 1 || member.intersection || member.keyof {
                    // Single structural bounds reject nullish values. Callables,
                    // tuples and arrays also reject the other primitive values.
                    if !empty && part == start && structural_target(checker, source, Span { start: start, end: formal.base_end }) &&
                       ((actual & TYPE_NULLISH) != 0 || bound.kind == TypeSyntaxKind.Function ||
                        bound.kind == TypeSyntaxKind.GenericFunction || bound.kind == TypeSyntaxKind.Tuple ||
                        bound.base_end < bound.end) { break; }
                    return false;
                }
                let primitive = primitive_type(source, member.token);
                if primitive != TYPE_UNKNOWN { types |= primitive; }
                else if literal_type(source, member.token) != TYPE_UNKNOWN { literals |= literal_type(source, member.token); }
                else if spells(source, member.token, "object") { object = true; }
                else if (actual & TYPE_NULLISH) == 0 && !standard_type(checker.libraries, source[member.token.start..member.token.end]) {
                    return false;
                }
            }
            if literals != TYPE_UNKNOWN && index >= 0 {
                let expression .= checker.expressions[index];
                if expression.kind != ExpressionKind.Leaf || (literal_type(source, expression.token) == TYPE_UNKNOWN &&
                   actual != TYPE_UNDEFINED) { return false; }
                var matched = (types & actual) != 0;
                for part in start..formal.base_end {
                    let token = checker.type_members[part].token;
                    if part != start { constraint.text.append(" | "); }
                    if !append_signature_atom(checker, source, Span { start: part, end: part + 1 }, constraint) { return false; }
                    if token.kind == expression.token.kind &&
                       object_member_name(source, token) == object_member_name(source, expression.token) { matched = true; }
                }
                if !matched { constraint.text.clear(); }
            } else if (types & actual) != 0 {
                append_type(constraint, types);
                if object { constraint.text.append(" | object"); }
            }
            // A literal constraint preserves the expression's literal type.
            // Contextually typed members widen unrelated strings and numbers.
            let preserve = literals != TYPE_UNKNOWN || (types & TYPE_NULLISH) != 0 ||
                           ((types & TYPE_BOOLEAN) != 0 && types != TYPE_BOOLEAN);
            if preserve && index >= 0 && (!element || actual == TYPE_BOOLEAN || ((types | literals) & actual) != 0) {
                let expression .= checker.expressions[index];
                if expression.kind == ExpressionKind.Leaf && (actual & TYPE_NULLISH) == 0 &&
                   literal_type(source, expression.token) != TYPE_UNKNOWN &&
                   !append_assignment_literal(source, expression.token, supplied) { return false; }
            }
        }
    }
    if supplied.text.len == 0 {
        if empty { supplied.text.append("{}"); }
        else { append_type(supplied, actual); }
    }
    report_assignment_difference(checker, source, path, offset, supplied.text, name, argument);
    append_parameter_mismatch(checker.diagnostics, supplied.text, name, constraint.text);
    return true;
}
