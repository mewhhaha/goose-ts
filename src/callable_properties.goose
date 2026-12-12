// For (key: K, handler: (value: Table[K]) => ...), a literal first
// argument selects one property of the table as the callback's parameter.
fn publish_keyed_handler(program: Program&, checker: Checker&, source: const u8[:], offset: i64,
                         entry: PendingCallArguments) -> i32 {
    let nodes = checker.type_members;
    let key = entry.key.start;
    let generics = entry.key.generics;
    if generics.start >= generics.end || nodes[generics.start].end != generics.end ||
       nodes[key].end != key + 2 || nodes[key].optional || nodes[key].rest || key + 2 >= entry.end { return -1; }
    let name = object_member_name(source, nodes[generics.start].token);
    if nodes[key + 1].kind != TypeSyntaxKind.Name || nodes[key + 1].keyof ||
       !spells(source, nodes[key + 1].token, name) { return -1; }
    let handler = key + 2;
    if nodes[handler].end != entry.end || nodes[handler].optional || nodes[handler].rest { return -1; }
    let signature = callable_annotation(checker, source, handler + 1, entry.end);
    let input = signature.parameters.start;
    let end = signature.parameters.end;
    if signature.generic_count != 0 || input + 4 > end || nodes[input].end != end || nodes[input].rest ||
       nodes[input].optional || spells(source, nodes[input].token, "this") { return -1; }
    let map .= nodes[input + 1];
    if (map.kind != TypeSyntaxKind.Name && map.kind != TypeSyntaxKind.Qualified) || map.keyof ||
       map.base_end + 2 != end || map.end != end || nodes[end - 2].kind != TypeSyntaxKind.IndexSuffix ||
       nodes[end - 1].kind != TypeSyntaxKind.Name || nodes[end - 1].keyof ||
       !spells(source, nodes[end - 1].token, name) { return -1; }

    let table = Span { start: input + 1, end: map.base_end };
    let imported = imported_type_reference(checker, source, table, false, true).properties;
    let fields = resolve_binding_shape(program.binding_properties, imported);
    var cases: ObjectCallback[>..<] = [];
    if fields.start < fields.end {
        for &field in program.binding_properties[fields.start..fields.end] {
            if field.name.start < 0 || field.optional { continue; }
            let first = program.callback_types.len;
            program.callback_types.push(field.parameter);
            cases.push(ObjectCallback { name: field.name, parameters: Span { start: first, end: first + 1 } });
        }
    } else {
        let first, last = object_member_span(checker, source, checker.declarations, table.start, table.end);
        var active: i64[>..<] = [];
        var properties: BindingProperty[>..<] = [];
        var next = first;
        while next < last {
            let field .= nodes[next];
            let span = Span { start: next + 1, end: field.end };
            next = field.end;
            if field.kind != TypeSyntaxKind.ObjectProperty || field.optional || span.start >= span.end ||
               (field.token.kind != TokenKind.Identifier && !plain_projection_literal(source, field.token)) { continue; }
            let param = publish_binding_parameter(program, checker, source, checker.declarations, offset,
                                                  span, active, properties);
            let start = program.callback_types.len;
            program.callback_types.push(param);
            cases.push(ObjectCallback { name: projected_member_span(offset, field.token),
                                       parameters: Span { start: start, end: start + 1 } });
        }
    }
    if cases.len == 0 { return -1; }
    let slot = program.call_arguments.len as i32;
    let start = program.object_callbacks.len;
    program.object_callbacks.append(cases);
    program.call_arguments.push(Span { start: start, end: program.object_callbacks.len });
    return slot;
}

// Collect own call signatures before inherited ones, preserving overload order.
recursive fn collect_property_signatures(checker: Checker&, source: const u8[:], input: TypeView,
                                         bindings: TypeViewBinding[>..<]&, signatures: TypeView[>..<]&,
                                         visited: i64[>..<]&) {
    let view = resolve_type_view(checker, source, input, bindings);
    if view.generic >= 0 || view.syntax.start >= view.syntax.end { return; }
    let node .= checker.type_members[view.syntax.start];
    if node.keyof || node.end != view.syntax.end || node.base_end != view.syntax.end { return; }
    var fields = view;
    var target = -1;
    if node.kind == TypeSyntaxKind.Object { fields.syntax.start += 1; }
    else {
        if node.kind != TypeSyntaxKind.Name && node.kind != TypeSyntaxKind.Generic && node.kind != TypeSyntaxKind.Qualified { return; }
        target = type_view_declaration(checker, source, view);
        if target < 0 || !checker.declarations[target].interface_type { return; }
        for index in visited { if index == target { return; } }
        visited.push(target);
        fields = bind_type_view(checker, view, target, bindings);
    }
    let first = interface_heritage_end(checker.type_members, fields.syntax.start, fields.syntax.end);
    var index = first;
    while index < fields.syntax.end {
        let field .= checker.type_members[index];
        if (field.kind == TypeSyntaxKind.Function || field.kind == TypeSyntaxKind.GenericFunction) && !spells(source, field.token, "new") {
            signatures.push(type_view_slice(fields, index, field.end));
        }
        index = field.end;
    }
    index = fields.syntax.start;
    while index < first {
        let end = checker.type_members[index].end;
        collect_property_signatures(checker, source, type_view_slice(fields, index, end), bindings, signatures, visited);
        index = end;
    }
    if target >= 0 { visited.pop(); }
}

fn publish_named_property_calls(program: Program&, checker: Checker&, source: const u8[:], annotation: Span) -> i32 {
    let key = Span { start: annotation.start, end: checker.type_owner };
    let prior = get(checker.named_property_calls, key);
    if prior != null { return prior; }
    var bindings: TypeViewBinding[>..<] = [];
    var signatures: TypeView[>..<] = [];
    var visited: i64[>..<] = [];
    let owner = checker.type_owner;
    collect_property_signatures(checker, source, TypeView { syntax: annotation, owner: owner }, bindings, signatures, visited);
    if signatures.len == 0 { insert(checker.named_property_calls, key, -1 as i32); return -1; }
    let first = program.call_overloads.len;
    for view in signatures {
        checker.type_owner = view.owner;
        publish_method_overload(program, checker, source, callable_annotation(checker, source, view.syntax.start, view.syntax.end));
    }
    let end = program.call_overloads.len;
    let first_binding = checker.property_call_bindings.len;
    checker.property_call_bindings.append(bindings);
    let saved = Span { start: first_binding, end: checker.property_call_bindings.len };
    for view, i in signatures {

        checker.type_owner = view.owner;
        let signature = callable_annotation(checker, source, view.syntax.start, view.syntax.end);
        var slot = program.call_overloads[first + i].parameters.start;
        var at = signature.parameters.start;
        while at < signature.parameters.end {
            let formal .= checker.type_members[at];
            if !spells(source, formal.token, "this") {
                let input = type_view_slice(view, at + 1, formal.end);
                if view.bindings.start < view.bindings.end || callback_uses_method_parameters(checker, source, input, signature.generics) {
                    checker.pending_property_callbacks.push(PendingPropertyCallback {
                        view: input, bindings: saved, signature: view.syntax, slot: slot,
                    });
                }
                slot += 1;
            }
            at = formal.end;
        }
    }
    checker.type_owner = owner;
    let slot = -2 - program.call_arguments.len as i32;
    program.call_arguments.push(Span { start: first, end: end });
    insert(checker.named_property_calls, key, slot);
    return slot;
}

struct PendingPropertyCallback {
    view: TypeView,
    bindings: Span,
    signature: Span,
    slot: i64,
}

fn callback_uses_method_parameters(checker: Checker&, source: const u8[:], input: TypeView, generics: Span) -> bool {
    if generics.start == generics.end { return false; }
    let callable = callable_annotation(checker, source, input.syntax.start, input.syntax.end);
    var at = callable.parameters.start;
    while at < callable.parameters.end {
        let end = checker.type_members[at].end;
        if type_parameter_index(source, checker.type_members, generics, Span { start: at + 1, end: end }) >= 0 { return true; }
        at = end;
    }
    return false;
}

fn publish_property_callback(program: Program&, checker: Checker&, source: const u8[:], offset: i64, entry: PendingPropertyCallback) {
    checker.type_owner = entry.view.owner;
    let method = callable_annotation(checker, source, entry.signature.start, entry.signature.end);
    checker.generic_start = method.generics.start;
    checker.generic_end = method.generics.end;
    var bindings: TypeViewBinding[>..<] = [];
    bindings.append(checker.property_call_bindings[entry.bindings.start..entry.bindings.end]);
    var input = entry.view;
    if method.generic_count > 0 {
        // The method's own parameters shadow the enclosing interface's bindings.
        let first = bindings.len;
        var at = method.generics.start;
        while at < method.generics.end {
            let generic .= checker.type_members[at];
            bindings.push(TypeViewBinding { name: generic.token, value: TypeView { syntax: Span { start: 0, end: 0 }, owner: input.owner } });
            at = generic.end;
        }
        for i in input.bindings.start..input.bindings.end { bindings.push(bindings[i]); }
        input.bindings = Span { start: first, end: bindings.len };
    }
    let callback = publish_bound_callback(program, checker, source, offset, input, bindings);
    if callback.start < 0 { return; }
    program.call_argument_contexts[entry.slot].callback = callback;
    if method.generic_count == 0 { return; }
    let signature = callable_annotation(checker, source, input.syntax.start, input.syntax.end);
    if signature.generic_count > 0 { return; }
    var at = signature.parameters.start;
    var slot = callback.start;
    while at < signature.parameters.end && slot < callback.end {
        let formal .= checker.type_members[at];
        if !spells(source, formal.token, "this") {
            let annotation = Span { start: at + 1, end: formal.end };
            let position = type_parameter_index(source, checker.type_members, method.generics, annotation);
            if position >= 0 && !formal.rest {
                let name = object_member_name(source, checker.type_members[annotation.start].token);
                let arg = constructor_inferred_argument(checker, source, method.parameters, name);
                insert(program.callback_argument_templates, slot, CallbackArgumentTemplate {
                    origin: -1, argument: arg as i32, parameter: CallbackTypeParameter { position: position as i32, optional: formal.optional },
                });
            }
            slot += 1;
        }
        at = formal.end;
    }
}

fn record_property_call(program: Program&, source: const u8[:], nodes: const Expression[:], call: const Expression&, file: i64) {
    if call.kind != ExpressionKind.Call || call.right < 0 || call.construct || call.spread_arguments { return; }
    let callee = ungroup(nodes, call.left);
    if nodes[callee].kind != ExpressionKind.Property && nodes[callee].kind != ExpressionKind.Element { return; }
    var argument = call.right;
    while argument >= 0 {
        let value = nodes[ungroup(nodes, nodes[argument].left)].kind;
        if value == ExpressionKind.Arrow || value == ExpressionKind.Object {
            let token = member_key(nodes, callee, true);
            if token.kind == TokenKind.End { return; }
            let name = object_member_name(source, token);
            let key = ScopedMemberName { owner: file, name: name };
            if !contains(program.property_call_names, key) {
                insert(program.property_call_names, key, true);
                insert(program.property_call_names, ScopedMemberName { owner: -1, name: name }, true);
            }
            return;
        }
        argument = nodes[argument].right;
    }
}

fn property_call_slot(program: Program&, checker: Checker&, source: const u8[:], annotation: Span) -> i32 {
    if annotation.start >= annotation.end { return -1; }
    let head .= checker.type_members[annotation.start];
    if head.keyof || head.base_end != annotation.end || head.end != annotation.end { return -1; }
    if head.kind != TypeSyntaxKind.Object && head.kind != TypeSyntaxKind.Group {
        if (head.kind != TypeSyntaxKind.Name && head.kind != TypeSyntaxKind.Generic && head.kind != TypeSyntaxKind.Qualified) ||
           head.token.kind != TokenKind.Identifier || declared_type_parameter(checker, source, object_member_name(source, head.token)) { return -1; }
    }
    return publish_named_property_calls(program, checker, source, annotation);
}

fn publish_local_property_calls(program: Program&, checker: Checker&, source: const u8[:]) {
    let previous = checker.type_owner;
    for &decl, owner in checker.declarations {
        if !decl.alias { continue; }
        let fields = declaration_type_shape(checker.type_members, decl);
        checker.type_owner = owner;
        for i in fields.start..fields.end {
            let field .= checker.type_members[i];
            if field.kind != TypeSyntaxKind.ObjectProperty { continue; }
            let name = object_member_name(source, field.token);
            if !contains(program.property_call_names, ScopedMemberName { owner: checker.file_id, name: name }) { continue; }
            let slot = property_call_slot(program, checker, source, Span { start: i + 1, end: field.end });
            if slot == -1 { continue; }
            insert(checker.local_property_calls, i + 1, slot);
            insert(checker.local_callable_names, name, true);
        }
    }
    checker.type_owner = previous;
    if checker.local_property_calls.count > 0 {
        publish_pending_call_arguments(program, checker, source, program.parsed[checker.file_id].source.start);
        refresh_class_callback_types(program, checker, false);
    }
}

fn local_property_call_slot(checker: Checker&, source: const u8[:], expressions: const Expression[:], owner: i64, callee: i64) -> i32 {
    let key = member_key(expressions, callee, true);
    if key.kind == TokenKind.End || !contains(checker.local_callable_names, object_member_name(source, key)) { return -1; }
    let start, end, _ = expression_annotation(checker, source, checker.declarations, expressions, owner, expressions[callee].left);
    if start >= end { return -1; }
    var bindings: TypeViewBinding[>..<] = [];
    let field = bound_member_view(checker, source, TypeView { syntax: Span { start: start, end: end }, owner: owner },
                                  object_member_name(source, key), bindings, 16);
    if field.syntax.start >= field.syntax.end { return -1; }
    let slot = get(checker.local_property_calls, field.syntax.start);
    return if slot != null { slot } else { -1 };
}

// A literal overload precedes a broad overload when the argument has that literal type.
fn overload_literal_priority(checker: Checker&, source: const u8[:], expressions: const Expression[:],
                             call: const Expression&, signature: const CallOverload&) -> i64 {
    if !signature.literal_specialized { return 0; }
    var rank = -1;
    var arg = call.right;
    var slot = signature.parameters.start;
    while arg >= 0 && slot < signature.parameters.end {
        let literals = checker.published_call_argument_contexts[slot].literals;
        if literals.end == literals.start + 1 && literals.end <= checker.published_property_literals.len {
            var at = ungroup(expressions, expressions[arg].left);
            if checker.type_owner >= 0 {
                let resolved, _, _ = const_literal_source(checker, source, expressions, checker.type_owner, at);
                at = resolved;
            }
            let value .= expressions[at];
            if value.kind != ExpressionKind.Leaf || !plain_discriminant_literal(source, value.token) { return -1; }
            if !switch_has_literal(checker.published_sources, checker.published_property_literals[literals.start..literals.end],
                                   source, value.token) { return -2; }
            rank = 1;
        }
        slot += 1;
        arg = expressions[arg].right;
    }
    return rank;
}
