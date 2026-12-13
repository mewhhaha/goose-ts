// Resolve Table[K] for a local call before checking a context-sensitive input.
// A direct K argument takes precedence over a default, even when it is
// nonliteral or introduces several possible keys.
fn indexed_argument_context(checker: Checker&, source: const u8[:], owner: i64, call: const Expression&,
                            generics: Span, annotation: Span, parameter_start: i64, parameter_count: i64) -> Span {
    let empty = Span { start: 0, end: 0 };
    if annotation.start >= annotation.end { return empty; }
    let nodes = checker.type_members;
    let table .= nodes[annotation.start];
    if table.kind != TypeSyntaxKind.Name || table.keyof || table.base_end + 2 != annotation.end ||
       nodes[table.base_end].kind != TypeSyntaxKind.IndexSuffix ||
       type_parameter_index(source, nodes, generics, Span { start: annotation.start, end: table.base_end }) >= 0 {
        return empty;
    }
    let ordinal = type_parameter_index(source, nodes, generics, Span { start: table.base_end + 1, end: annotation.end });
    if ordinal < 0 { return empty; }
    var key = table.token;
    var inferred = false;
    if call.type_arguments == 0 {
        var next = call.right;
        for i in parameter_count {
            if next < 0 { break; }
            let argument .= checker.expressions[next];
            next = argument.right;
            let formal .= checker.parameters[parameter_start + i];
            let syntax = Span { start: formal.type_start, end: formal.type_end };
            if type_parameter_index(source, nodes, generics, syntax) != ordinal { continue; }
            let input = overload_literal_input(checker, source, owner, argument.left);
            if input < 0 { return empty; }
            let value .= checker.expressions[input];
            if value.kind != ExpressionKind.Leaf ||
               (value.token.kind != TokenKind.String && value.token.kind != TokenKind.Number) { return empty; }
            if inferred && (value.token.kind != key.kind ||
               object_member_name(source, value.token) != object_member_name(source, key)) { return empty; }
            key = value.token;
            inferred = true;
        }
    }
    if !inferred {
        let supplied, fallback = indexed_parameter_default(source, nodes, generics, ordinal as i32, call.type_arguments);
        let syntax = if supplied >= 0 { explicit_call_type_argument(nodes, call, supplied) } else { fallback };
        let literal = contextual_type_span(checker, source, syntax.start, syntax.end);
        if literal.start + 1 != literal.end { return empty; }
        key = nodes[literal.start].token;
        if key.kind != TokenKind.String && key.kind != TokenKind.Number { return empty; }
    }
    let start, end = property_annotation_named(checker, source, checker.declarations, object_member_name(source, key),
                                                annotation.start, table.base_end);
    return Span { start: start, end: end };
}

fn indexed_parameter_element(checker: Checker&, source: const u8[:], input: TypeView, bindings: TypeViewBinding[>..<]&) -> TypeView {
    let element = array_element_annotation(checker, source, input.syntax.start, input.syntax.end);
    return resolve_type_view(checker, source, type_view_slice(input, element.start, element.end), bindings);
}

fn set_indexed_element(checker: Checker&, source: const u8[:], annotation: Span, payload: CallbackParameter&, slot: i64) {
    var element = CallbackParameter {};
    set_callback_annotation(checker, source, annotation, element);
    payload.array = true;
    payload.array_element = element.types;
    payload.array_element_properties = element.properties;
    if slot >= 0 { insert(checker.indexed_callback_elements, slot, annotation); }
}

// Each node is one literal key in an indexed access observed in checked source.
struct IndexedSignaturePath { terminal: bool = false, children: bool = false }

fn collect_indexed_signature_paths(program: Program&, file: const ParsedFile&, file_id: i64) {
    let nodes = program.members[file.members.start..file.members.end];
    let source = program.sources[file.source.start..file.source.end];
    for &head, i in nodes {
        if head.arguments == 0 || head.keyof || head.base_end + 2 > head.end ||
           (head.kind != TypeSyntaxKind.Generic && head.kind != TypeSyntaxKind.Qualified) { continue; }
        var parent: i64 = -1;
        var at = head.base_end;
        while at < head.end {
            let suffix .= nodes[at];
            if suffix.kind != TypeSyntaxKind.IndexSuffix || suffix.end != at + 2 { break; }
            let token = nodes[at + 1].token;
            if token.kind != TokenKind.String && token.kind != TokenKind.Number { break; }
            let key = ScopedMemberName { owner: parent, name: object_member_name(source, token) };
            let child = get(program.indexed_signature_paths, key);
            let index: i64 = if child != null { child } else { program.indexed_signature_nodes.len };
            if child == null {
                insert(program.indexed_signature_paths, key, index);
                program.indexed_signature_nodes.push(IndexedSignaturePath {});
            }
            if parent >= 0 { program.indexed_signature_nodes[parent].children = true; }
            at = suffix.end;
            if at == head.end {
                program.indexed_signature_nodes[index].terminal = true;
                program.parsed[file_id].has_indexed_signature = true;
                var name = i;
                while name + 1 < head.base_end && nodes[name + 1].kind == TypeSyntaxKind.QueryProperty { name += 1; }
                insert(program.indexed_local_types, ScopedMemberName { owner: file_id, name: object_member_name(source, nodes[name].token) }, true);
            }
            parent = index;
        }
    }
}

fn indexed_signature_slot(checker: Checker&, source: const u8[:], span: Span) -> i32 {
    let nodes = checker.type_members;
    let head .= nodes[span.start];
    if head.arguments == 0 || head.keyof || head.end != span.end || head.base_end + 2 > span.end { return -1; }
    var parent: i64 = -1;
    var at = head.base_end;
    while at < span.end {
        let key = literal_type_index(checker, at, span.end);
        if key.kind != TokenKind.String && key.kind != TokenKind.Number { return -1; }
        let node = get(checker.indexed_signature_paths, ScopedMemberName { owner: parent, name: object_member_name(source, key) });
        if node == null { return -1; }
        parent = node;
        at += 2;
    }
    let name = object_member_name(source, head.token);
    if local_type_alias(checker, name, head.token.start) >= 0 || declared_type_parameter(checker, source, name) { return -1; }
    let local = type_view_declaration(checker, source, TypeView { syntax: span, owner: checker.type_owner });
    var origin = checker.declaration_base + local;
    if local < 0 {
        let imported, _ = named_annotation_origin(checker, source, span.start, head);
        origin = imported;
    }
    let slot = get(checker.indexed_signature_slots, Span { start: origin, end: parent });
    return if slot != null && slot + 1 < checker.published_call_arguments.len { slot } else { -1 };
}

// Follow only the property paths a consumer indexed. The declaring module resolves
// inherited fields and aliases, and the consuming module supplies its type arguments.
recursive fn publish_indexed_signatures(program: Program&, checker: Checker&, source: const u8[:], owner: i64,
                                        input: TypeView, fields: Span, bindings: TypeViewBinding[>..<]&,
                                        parent: i64 = -1, interface_members: bool = false) {
    let origin = checker.declaration_base + owner;
    let saved = bindings.len;
    for index in fields.start..fields.end {
        let field = program.object_callbacks[index];
        if field.discriminant >= 0 { continue; }
        let name = program.sources[field.name.start..field.name.end];
        let node = get(program.indexed_signature_paths, ScopedMemberName { owner: parent, name: name });
        if node == null { continue; }
        let path: i64 = node;
        let flags = program.indexed_signature_nodes[path];
        let terminal = flags.terminal && field.parameters.start >= 0;
        let children = flags.children && !field.optional && field.properties.start < field.properties.end;
        if !terminal && !children { continue; }
        bindings.resize(saved);
        var view = input;
        var end = -1;
        if interface_members {
            view, end = bound_field_group(checker, source, input, name, bindings, 16, true);
        } else {
            view, end = bound_member_group(checker, source, input, name, bindings, 16);
        }
        if view.syntax.start >= view.syntax.end { continue; }
        let key = Span { start: origin, end: path };
        if terminal && !contains(program.indexed_signature_slots, key) {
            let slot = publish_indexed_member_group(program, checker, source, origin, view, end, name, bindings);
            if slot >= 0 { insert(program.indexed_signature_slots, key, slot); }
        }
        if children { publish_indexed_signatures(program, checker, source, owner, view, field.properties, bindings, path); }
    }
    bindings.resize(saved);
}

fn publish_local_indexed_signatures(program: Program&, checker: Checker&, source: const u8[:], file: i64) {
    let previous = checker.type_owner;
    let start = program.call_arguments.len;
    let offset = program.parsed[file].source.start;
    for &decl, i in checker.declarations {
        if !decl.alias || decl.generic_count == 0 || !contains(program.indexed_local_types,
            ScopedMemberName { owner: file, name: object_member_name(source, decl.name) }) ||
           contains(program.augmentation_heads, checker.declaration_base + i) { continue; }
        checker.type_owner = i;
        let shape = declaration_type_shape(checker.type_members, decl);
        var active: i64[>..<] = [];
        var properties: ObjectCallback[>..<] = [];
        let fields = publish_object_callbacks(program, checker, source, checker.declarations, offset, shape, active, properties, decl.interface_type);
        var bindings: TypeViewBinding[>..<] = [];
        let view = generic_parameter_view(checker, i, shape, decl.generic_start, decl.generic_count, bindings);
        publish_indexed_signatures(program, checker, source, i, view, fields, bindings, -1, decl.interface_type);
    }
    checker.type_owner = previous;
    if start < program.call_arguments.len { refresh_class_callback_types(program, checker, false); }
}

fn publish_indexed_member_group(program: Program&, checker: Checker&, source: const u8[:], origin: i64,
                                first: TypeView, end: i64, name: const u8[:], bindings: TypeViewBinding[>..<]&) -> i32 {
    let offset = program.parsed[checker.file_id].source.start;
    let saved = bindings.len;
    var next = first.syntax.start - 1;
    var slots: i32[>..<] = [];
    while next < end {
        let at = next;
        let field .= checker.type_members[at];
        next = field.end;
        if field.kind != TypeSyntaxKind.ObjectProperty || object_member_name(source, field.token) != name { continue; }
        let view = type_view_slice(first, at + 1, next);
        bindings.resize(saved);
        let parameters = publish_bound_callback(program, checker, source, offset, view, bindings, origin, true);
        if parameters.start < 0 { return -1; }
        slots.push(store_callback_signature(program, parameters));
    }
    if slots.len == 0 { return -1; }
    let slot = slots[0];
    if slots.len > 1 {
        let start = program.indexed_overload_slots.len;
        program.indexed_overload_slots.append(slots);
        insert(program.indexed_overload_groups, slot, Span { start: start, end: program.indexed_overload_slots.len });
    }
    return slot;
}

// Follow defaults that name earlier parameters until reaching a supplied argument
// or a concrete default in the declaring module.
fn indexed_parameter_default(source: const u8[:], nodes: const TypeSyntax[:], generics: Span,
                             position: i32, supplied: i64) -> i32, Span {
    var current = position;
    let empty = Span { start: 0, end: 0 };
    while current >= supplied {
        var at = generics.start;
        for i in current { at = nodes[at].end; }
        let node .= nodes[at];
        let fallback = Span { start: node.base_end, end: node.end };
        if fallback.start >= fallback.end { return -1, empty; }
        let prior = type_parameter_index(source, nodes, Span { start: generics.start, end: at }, fallback);
        if prior < 0 { return -1, fallback; }
        current = prior as i32;
    }
    return current, empty;
}

fn specialize_indexed_overloads(checker: Checker&, source: const u8[:], group: Span, annotation: Span,
                                result: CallbackParameter[>..<]&) -> Span {
    let absent = Span { start: -1, end: -1 };
    var common: CallbackParameter[>..<] = [];
    var parameters = absent;
    for index in group.start..group.end {
        var formals: CallbackParameter[>..<] = [];
        parameters = specialize_callback_parameters(checker, source, checker.indexed_overload_slots[index], annotation, formals, -1);
        if formals.len == 0 { formals.append(checker.published_callback_types[parameters.start..parameters.end]); }
        if index != group.start && formals.len != common.len { return absent; }
        for formal, i in formals {
            if !merge_callback_parameter(checker, common, i, formal, index == group.start) { return absent; }
        }
    }
    result.append(common);
    return parameters;
}
