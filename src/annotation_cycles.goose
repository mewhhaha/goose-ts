// A function declaration can name its own type. Serializing an inferred
// function expression instead expands the returned signature again.
fn self_returning_initializer(checker: Checker&, source: const u8[:], declaration: const Declaration&) -> bool {
    if declaration.initializer < 0 || declaration.type_start != declaration.type_end ||
       declaration.binding_leaf || declaration.class_member || declaration.namespace_owner >= 0 ||
       (checker.is_module && !declaration.exported) || !module_variable_declaration(source, declaration) { return false; }
    let expressions = checker.expressions;
    let root = ungroup(expressions, declaration.initializer);
    let outer .= expressions[root];
    if outer.kind != ExpressionKind.Arrow { return false; }
    var next = root;
    for _ in 24 {
        let function .= expressions[next];
        if function.type_start != function.type_end || function.async_function || function.generator { return false; }
        let returned = sole_return_expression(checker, function);
        if returned < 0 { return false; }
        next = ungroup(expressions, returned);
        let result .= expressions[next];
        if result.kind == ExpressionKind.Arrow {
            if function.right >= 0 || result.alternate >= 0 { return false; }
            continue;
        }
        if result.kind != ExpressionKind.Leaf || result.token.kind != TokenKind.Identifier { return false; }
        let name = object_member_name(source, result.token);
        var param = function.right;
        while param >= 0 {
            let argument .= expressions[param];
            if argument.binding >= 0 || spells(source, argument.token, name) { return false; }
            param = argument.right;
        }
        return spells(source, declaration.name, name) ||
               (outer.alternate >= 0 && spells(source, expressions[outer.alternate].token, name));
    }
    return false;
}

fn report_declaration_cycle(checker: Checker&, source: const u8[:], path: const u8[:], token: Token) {
    seek_diagnostic(checker, source, token.start);
    append_diagnostic_position(checker.diagnostics, path, checker.position);
    checker.diagnostics.text.append("TS5088: The inferred type of '");
    checker.diagnostics.text.append(object_member_name(source, token));
    checker.diagnostics.text.append("' references a type with a cyclic structure which cannot be trivially serialized. A type annotation is necessary.\n");
    checker.failed = true;
}

fn circular_annotation(checker: Checker&, source: const u8[:], path: const u8[:], token: Token) {
    seek_diagnostic(checker, source, token.start);
    append_diagnostic_position(checker.diagnostics, path, checker.position);
    checker.diagnostics.text.append("TS2502: '");
    checker.diagnostics.text.append(object_member_name(source, token));
    checker.diagnostics.text.append("' is referenced directly or indirectly in its own type annotation.\n");
    checker.failed = true;
}

// The checker can defer object members and function signatures while it
// resolves an enclosing type. A value query needs the referenced type now.
fn next_annotation_query(members: const TypeSyntax[:], first: i64, end: i64) -> i64 {
    var at = first;
    while at < end {
        let item .= members[at];
        if item.kind == TypeSyntaxKind.Query { return at; }
        if item.kind == TypeSyntaxKind.Object || item.kind == TypeSyntaxKind.Function ||
           item.kind == TypeSyntaxKind.GenericFunction || item.kind == TypeSyntaxKind.Mapped {
            at = max(at + 1, item.base_end);
        } else { at += 1; }
    }
    return -1;
}

fn query_dependency(checker: Checker&, source: const u8[:], owner: i64, local: i64, name: const u8[:]) -> Span {
    let empty = Span { start: 0, end: 0 };
    if owner == -2 { return empty; }
    if owner < 0 {
        let index = get(checker.symbols, name);
        if index == null { return empty; }
        let value .= checker.declarations[index];
        if value.namespace_owner >= 0 || !module_variable_declaration(source, value) { return empty; }
        return Span { start: value.type_start, end: value.type_end };
    }
    let function .= checker.declarations[owner];
    if local < 0 {
        let index = find_parameter(checker, source, function, name);
        if index < 0 { return empty; }
        let parameter .= checker.parameters[index];
        return Span { start: parameter.type_start, end: parameter.type_end };
    }
    if function.local_start < 0 { return empty; }
    for index in function.local_start..function.local_end {
        let item .= checker.locals[index];
        if checker.local_states[index].scope == checker.local_states[local].scope && spells(source, item.name, name) {
            return Span { start: item.type_start, end: item.type_end };
        }
    }
    return empty;
}

// Test reachability back to the original declaration. A variable that only
// depends on an unrelated cycle does not receive its own diagnostic.
fn has_query_cycle(checker: Checker&, source: const u8[:], token: Token, first: i64, end: i64,
                   owner: i64 = -1, local: i64 = -1) -> bool {
    if first < 0 || first >= end { return false; }
    let members = checker.type_members;
    var at = next_annotation_query(members, first, end);
    if at < 0 { return false; }
    var pending: Span[>..<] = [];
    var cursor = 0;
    var limit = end;
    loop {
        while at >= 0 {
            let key = members[at].token;
            let name = source[key.start..key.end];
            if spells(source, token, name) { return true; }
            let dependency = query_dependency(checker, source, owner, local, name);
            if dependency.start < dependency.end {
                var seen = false;
                for item in pending {
                    if item.start == dependency.start { seen = true; break; }
                }
                if !seen { pending.push(dependency); }
            }
            at = next_annotation_query(members, at + 1, limit);
        }
        if cursor == pending.len { break; }
        limit = pending[cursor].end;
        at = next_annotation_query(members, pending[cursor].start, limit);
        cursor += 1;
    }
    return false;
}

fn check_query_cycle(checker: Checker&, source: const u8[:], path: const u8[:], token: Token, first: i64, end: i64,
                     owner: i64 = -1, local: i64 = -1) {
    if has_query_cycle(checker, source, token, first, end, owner, local) {
        circular_annotation(checker, source, path, token);
    }
}

// Both a property query and an indexed access may depend on the very
// property whose annotation is being resolved.
fn annotation_property_key(source: const u8[:], members: const TypeSyntax[:], span: Span,
                           container: Token, instance: bool, static: bool, value: bool) -> const u8[:] {
    if span.start < 0 || span.start + 1 >= span.end { return ""; }
    let head .= members[span.start];
    let same = spells(source, head.token, source[container.start..container.end]);
    if head.kind == TypeSyntaxKind.Query {
        if !((instance && spells(source, head.token, "this")) || ((static || value) && same)) { return ""; }
        let property .= members[span.start + 1];
        if property.kind == TypeSyntaxKind.QueryProperty { return object_member_name(source, property.token); }
    } else if (head.kind != TypeSyntaxKind.Name && head.kind != TypeSyntaxKind.Generic) ||
              !same || static || value { return ""; }
    let suffix = head.base_end;
    if suffix > span.start && suffix + 1 < span.end && members[suffix].kind == TypeSyntaxKind.IndexSuffix &&
       members[suffix].end == suffix + 2 && members[suffix + 1].token.kind == TokenKind.String {
        return object_member_name(source, members[suffix + 1].token);
    }
    return "";
}

fn check_object_annotation_cycles(checker: Checker&, source: const u8[:], path: const u8[:], declaration: const Declaration&) {
    let members = checker.type_members;
    var shape = declaration_type_shape(members, declaration);
    if !declaration.interface_type {
        if shape.start >= shape.end || members[shape.start].kind != TypeSyntaxKind.Object ||
           members[shape.start].base_end != shape.end { return; }
        shape.start += 1;
    }
    var index = shape.start;
    while index < shape.end {
        let item .= members[index];
        index = max(index + 1, item.end);
        if item.kind != TypeSyntaxKind.ObjectProperty { continue; }
        let key = annotation_property_key(source, members, Span { start: item.base_end, end: item.end },
                                          declaration.name, false, false, !declaration.alias);
        if key.len > 0 && key == object_member_name(source, item.token) {
            circular_annotation(checker, source, path, item.token);
        }
    }
}

fn check_class_annotation_cycle(checker: Checker&, source: const u8[:], path: const u8[:], parent: i64,
                                declaration: const Declaration&) -> bool {
    let class .= checker.declarations[parent];
    var field = declaration;
    let key = object_member_name(source, declaration.name);
    for step in class.class_member_count {
        if field.function_declaration && field.accessor == 0 { return false; }
        var annotation = Span { start: field.type_start, end: field.type_end };
        if field.accessor == 's' {
            let slot = setter_parameter(source, checker.parameters, field);
            if slot >= field.parameter_end || paired_accessor(checker, source, parent, field) >= 0 { return false; }
            let parameter .= checker.parameters[slot];
            annotation = Span { start: parameter.type_start, end: parameter.type_end };
        }
        let target = annotation_property_key(source, checker.type_members, annotation, class.name,
                                             true, field.static_member, false);
        if target.len == 0 { return false; }
        if target == key {
            circular_annotation(checker, source, path, declaration.name);
            return true;
        }
        var next = -1;
        for index in parent + 1..parent + 1 + class.class_member_count {
            let other .= checker.declarations[index];
            if other.static_member == field.static_member && other.computed_key < 0 &&
               object_member_name(source, other.name) == target {
                next = index;
                if other.accessor != 's' { break; }
            }
        }
        if next < 0 { return false; }
        field = checker.declarations[next];
    }
    return false;
}
