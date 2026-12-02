// A wrapper can omit or redeclare keys while preserving the argument of each
// unary handler. The mapping may add fields to that argument under a condition.
struct IntrinsicWrapper {
    selector: i64,
    parameter: i32,
    excluded: Span,
    added: Span,
}

struct IntrinsicContextKey {
    origin: i64,
    attributes: Span,
    own: Span,
}

fn hash(key: IntrinsicContextKey) -> u64 {
    return hash_combine(hash(key.origin), hash_combine(hash(key.attributes), hash(key.own)));
}

fn intrinsic_extension_fields(program: Program&, checker: Checker&, source: const u8[:], offset: i64, owner: i64) -> Span {
    let absent = Span { start: -1, end: -1 };
    let declaration .= checker.declarations[owner];
    if !declaration.alias || declaration.interface_type || declaration.generic_count != 1 ||
       declaration.type_start + 1 >= declaration.type_end { return absent; }
    let nodes = checker.type_members;
    let first = declaration.type_start;
    let view = TypeView { syntax: Span { start: first, end: first + 1 }, owner: owner };
    let formal = nodes[declaration.generic_start].token;
    if !bare_view_name(checker, source, view, source[formal.start..formal.end]) { return absent; }
    let object .= nodes[first + 1];
    if !object.intersection || object.keyof || object.kind != TypeSyntaxKind.Object || object.end != declaration.type_end ||
       object.base_end != object.end { return absent; }
    var names: Span[>..<] = [];
    var i = first + 2;
    while i < object.end {
        let field .= nodes[i];
        if field.kind != TypeSyntaxKind.ObjectProperty || field.token.kind != TokenKind.Identifier { return absent; }
        names.push(projected_member_span(offset, field.token));
        i = field.end;
    }
    let start = program.signature_field_names.len;
    program.signature_field_names.append(names);
    return Span { start: start, end: program.signature_field_names.len };
}

fn unary_callback_formal(checker: Checker&, source: const u8[:], function: TypeView) -> TypeView {
    let signature = callable_annotation(checker, source, function.syntax.start, function.syntax.end);
    let first = signature.parameters.start;
    if signature.generic_count == 0 && first < signature.parameters.end {
        let parameter .= checker.type_members[first];
        if parameter.end == signature.parameters.end && !parameter.optional && !parameter.rest && !spells(source, parameter.token, "this") {
            return type_view_slice(function, first + 1, parameter.end);
        }
    }
    return type_view_slice(function, 0, 0);
}

fn handler_extension(program: Program&, checker: Checker&, source: const u8[:], offset: i64, owner: i64) -> Span {
    let absent = Span { start: -1, end: -1 };
    let decl .= checker.declarations[owner];
    if !decl.alias || decl.interface_type || decl.generic_count != 1 { return absent; }
    let nodes = checker.type_members;
    let view = TypeView { syntax: Span { start: decl.type_start, end: decl.type_end }, owner: owner };
    let c = type_view_condition(nodes, view.syntax);
    if c < 0 { return absent; }
    let input = nodes[decl.generic_start].token;
    let name = source[input.start..input.end];
    if !bare_view_name(checker, source, type_view_slice(view, view.syntax.start, c), name) { return absent; }
    let cond .= nodes[c];
    let constraint = type_view_slice(view, c + 1, cond.base_end);
    let signature = callable_annotation(checker, source, constraint.syntax.start, constraint.syntax.end);
    if !bare_view_name(checker, source, type_view_slice(view, signature.returns.start, signature.returns.end), "any") { return absent; }
    let inferred = unary_callback_formal(checker, source, constraint);
    if inferred.syntax.start + 2 != inferred.syntax.end || nodes[inferred.syntax.start].kind != TypeSyntaxKind.Infer { return absent; }
    let event = nodes[inferred.syntax.start + 1].token;
    let event_name = source[event.start..event.end];
    if event_name == name { return absent; }
    let yes = type_view_slice(view, cond.base_end, cond.arguments);
    let test = type_view_condition(nodes, yes.syntax);
    if test < 0 || !bare_view_name(checker, source, type_view_slice(view, yes.syntax.start, test), event_name) { return absent; }
    let branch .= nodes[test];
    if test + 1 >= branch.base_end { return absent; }
    let bound .= nodes[test + 1];
    if (bound.kind != TypeSyntaxKind.Name && bound.kind != TypeSyntaxKind.Generic && bound.kind != TypeSyntaxKind.Qualified) ||
       bound.end != branch.base_end || bound.base_end != bound.end || bound.keyof { return absent; }
    for node in nodes[test + 1..branch.base_end] {
        if node.kind == TypeSyntaxKind.Infer || node.kind == TypeSyntaxKind.Conditional { return absent; }
    }
    if !bare_view_name(checker, source, type_view_slice(view, branch.arguments, branch.end), name) { return absent; }
    let output = unary_callback_formal(checker, source, type_view_slice(view, branch.base_end, branch.arguments));
    if output.syntax.start >= output.syntax.end { return absent; }
    let head .= nodes[output.syntax.start];
    if head.end != output.syntax.end || head.base_end != head.end || head.keyof || head.arguments != 1 ||
       !bare_view_name(checker, source, type_argument_view(checker, output, 0), event_name) { return absent; }
    // This branch is unreachable for a known unary function. Checking the
    // ordinary identity fallback also keeps optional and untyped fields intact.
    let no = type_view_slice(view, cond.arguments, cond.end);
    if !bare_view_name(checker, source, no, name) {
        let t = type_view_condition(nodes, no.syntax);
        if t < 0 { return absent; }
        let n .= nodes[t];
        if !bare_view_name(checker, source, type_view_slice(view, no.syntax.start, t), name) ||
           !bare_view_name(checker, source, type_view_slice(view, t + 1, n.base_end), "undefined") ||
           !bare_view_name(checker, source, type_view_slice(view, n.base_end, n.arguments), "undefined") ||
           !bare_view_name(checker, source, type_view_slice(view, n.arguments, n.end), name) { return absent; }
    }
    let local = type_view_declaration(checker, source, output);
    if local >= 0 { return intrinsic_extension_fields(program, checker, source, offset, local); }
    let imported = imported_type_reference(checker, source, output.syntax, true);
    let fields = get(program.intrinsic_extensions, imported.origin);
    return if fields != null { fields } else { absent };
}

fn mapped_handler_extension(program: Program&, checker: Checker&, source: const u8[:], offset: i64, view: TypeView) -> Span {
    let absent = Span { start: -1, end: -1 };
    let owner = type_view_declaration(checker, source, view);
    if owner < 0 { return absent; }
    let nodes = checker.type_members;
    let decl .= checker.declarations[owner];
    let i = decl.type_start;
    if !decl.alias || decl.interface_type || decl.generic_count != 1 || i + 4 > decl.type_end { return absent; }
    let map .= nodes[i];
    let key .= nodes[i + 1];
    let domain .= nodes[i + 2];
    let body .= nodes[i + 3];
    let formal = nodes[decl.generic_start].token;
    let name = source[formal.start..formal.end];
    let close = scan(source, domain.token.end);
    if map.kind != TypeSyntaxKind.Mapped || map.end != decl.type_end || map.keyof || map.base_end != map.end ||
       !scan_spells(source, map.token.end, "[") || key.kind != TypeSyntaxKind.MappedKey || key.optional ||
       domain.kind != TypeSyntaxKind.Name || !domain.keyof || domain.end != i + 3 || !spells(source, domain.token, name) ||
       !spells(source, close, "]") || !scan_spells(source, close.end, ":") || body.arguments != 1 || body.keyof ||
       body.end != decl.type_end || body.base_end != body.end { return absent; }
    let transform = TypeView { syntax: Span { start: i + 3, end: decl.type_end }, owner: owner };
    if !mapped_source_property(checker, source, type_argument_view(checker, transform, 0), name, source[key.token.start..key.token.end]) { return absent; }
    let target = type_view_declaration(checker, source, transform);
    return if target >= 0 { handler_extension(program, checker, source, offset, target) } else { absent };
}

recursive fn register_intrinsic_wrapper(program: Program&, checker: Checker&, source: const u8[:], offset: i64, owner: i64, remaining: i64 = 8) {
    if remaining == 0 { return; }
    let decl .= checker.declarations[owner];
    let origin = checker.declaration_base + owner;
    if decl.type_start >= decl.type_end || decl.interface_type || decl.generic_count == 0 || !decl.alias { return; }
    let nodes = checker.type_members;
    let first = decl.type_start;
    let outer = TypeView { syntax: Span { start: first, end: nodes[first].end }, owner: owner };
    if contains(program.intrinsic_wrappers, origin) { return; }
    let omitted = projection_builtin(checker, source, outer, "Omit", 2);
    let first_node .= nodes[first];
    if !omitted && (first_node.arguments == 0 || first_node.keyof || first_node.base_end != outer.syntax.end) {
        if !contains(program.intrinsic_extensions, origin) {
            let fields = intrinsic_extension_fields(program, checker, source, offset, owner);
            if fields.start >= 0 { insert(program.intrinsic_extensions, origin, fields); }
        }
        return;
    }
    var added = Span { start: -1, end: -1 };
    var selected = outer;
    var keys = Span { start: 0, end: 0 };
    if omitted {
        let mapper = type_argument_view(checker, outer, 0);
        if mapper.syntax.start >= mapper.syntax.end || nodes[mapper.syntax.start].arguments != 1 ||
           nodes[mapper.syntax.start].end != mapper.syntax.end || nodes[mapper.syntax.start].base_end != mapper.syntax.end { return; }
        selected = type_argument_view(checker, mapper, 0);
        if selected.syntax.start >= selected.syntax.end || nodes[selected.syntax.start].arguments != 1 ||
           nodes[selected.syntax.start].end != selected.syntax.end || nodes[selected.syntax.start].base_end != selected.syntax.end { return; }
        added = mapped_handler_extension(program, checker, source, offset, mapper);
        if added.start < 0 { return; }
        keys = type_argument_view(checker, outer, 1).syntax;
    }
    let generics = Span { start: decl.generic_start, end: decl.generic_end };
    var tag = type_parameter_index(source, nodes, generics, type_argument_view(checker, selected, 0).syntax);
    var target = -1;
    var inherited = Span { start: 0, end: 0 };
    let local = type_view_declaration(checker, source, selected);
    if local >= 0 && !omitted {
        if local == owner || first_node.arguments != checker.declarations[local].generic_count { return; }
        for ordinal in first_node.arguments {
            let argument = type_argument_view(checker, selected, ordinal);
            if type_parameter_index(source, nodes, generics, argument.syntax) < 0 { return; }
        }
        if !contains(program.intrinsic_wrappers, checker.declaration_base + local) {
            let previous = checker.type_owner;
            checker.type_owner = local;
            register_intrinsic_wrapper(program, checker, source, offset, local, remaining - 1);
            checker.type_owner = previous;
        }
        let base = get(program.intrinsic_wrappers, checker.declaration_base + local);
        if base == null { return; }
        target = base.selector;
        added = base.added;
        inherited = base.excluded;
        tag = type_parameter_index(source, nodes, generics, type_argument_view(checker, selected, base.parameter).syntax);
    } else { target = imported_type_reference(checker, source, selected.syntax, true).intrinsic_selector; }
    if tag < 0 || target < 0 { return; }
    var names: Span[>..<] = [];
    var i = keys.start;
    while i < keys.end {
        let node .= nodes[i];
        if node.kind != TypeSyntaxKind.Name || node.keyof || node.intersection || node.end != i + 1 || !plain_projection_literal(source, node.token) { return; }
        names.push(projected_member_span(offset, node.token));
        i = node.end;
    }
    if outer.syntax.end < decl.type_end {
        let object .= nodes[outer.syntax.end];
        if object.kind != TypeSyntaxKind.Object || !object.intersection || object.keyof ||
           object.end != decl.type_end || object.base_end != object.end { return; }
        i = outer.syntax.end + 1;
        while i < decl.type_end {
            let member .= nodes[i];
            if member.kind != TypeSyntaxKind.ObjectProperty || member.token.kind != TokenKind.Identifier { return; }
            names.push(projected_member_span(offset, member.token));
            i = member.end;
        }
    }
    let excluded = program.signature_field_names.len;
    for key in program.signature_field_names[inherited.start..inherited.end] { program.signature_field_names.push(key); }
    program.signature_field_names.append(names);
    insert(program.intrinsic_wrappers, origin, IntrinsicWrapper { selector: target, parameter: tag as i32,
        excluded: Span { start: excluded, end: program.signature_field_names.len }, added: added });
}

fn wrapped_intrinsic_context(program: Program&, checker: Checker&, source: const u8[:], syntax: Span, origin: i64, own: Span) -> Span {
    let empty = Span { start: 0, end: 0 };
    let wrapper = get(program.intrinsic_wrappers, origin);
    if wrapper == null || syntax.start >= syntax.end { return empty; }
    let head .= checker.type_members[syntax.start];
    if head.end != syntax.end || head.base_end != syntax.end || head.keyof { return empty; }
    let view = TypeView { owner: checker.type_owner, syntax: syntax };
    let tag = type_argument_view(checker, view, wrapper.parameter);
    if !signature_atom(checker, tag.syntax) { return empty; }
    let literal = checker.type_members[tag.syntax.start].token;
    if !plain_projection_literal(source, literal) { return empty; }
    let attrs = intrinsic_tag_callbacks(program, wrapper.selector, object_member_name(source, literal));
    if attrs.start >= attrs.end { return empty; }
    let cache_key = IntrinsicContextKey { origin: origin, attributes: attrs, own: own };
    let previous = get(program.intrinsic_contexts, cache_key);
    if previous != null { return previous; }
    let first = program.object_callbacks.len;
    for field in program.object_callbacks[attrs.start..attrs.end] {
        let name = program.sources[field.name.start..field.name.end];
        var excluded = false;
        for key in program.signature_field_names[wrapper.excluded.start..wrapper.excluded.end] {
            if name == program.sources[key.start..key.end] { excluded = true; break; }
        }
        if excluded { continue; }
        // The decorator preserves the event or intersects it with these keys.
        // Leave any overlapping property to the normal contextual checker.
        if wrapper.added.start < 0 { program.object_callbacks.push(field); continue; }
        if field.parameters.end != field.parameters.start + 1 || field.parameters.start < 0 { continue; }
        let parameter = program.callback_types[field.parameters.start];
        if parameter.rest || parameter.properties.start >= parameter.properties.end { continue; }
        let fields = resolve_binding_shape(program.binding_properties, parameter.properties);
        for key in program.signature_field_names[wrapper.added.start..wrapper.added.end] {
            if named_binding_property(program.binding_properties, program.sources, fields, program.sources[key.start..key.end]) >= 0 { excluded = true; break; }
        }
        if !excluded { program.object_callbacks.push(field); }
    }
    if first == program.object_callbacks.len { insert(program.intrinsic_contexts, cache_key, empty); return empty; }
    for field in program.object_callbacks[own.start..own.end] { program.object_callbacks.push(field); }
    let result = Span { start: first, end: program.object_callbacks.len };
    insert(program.intrinsic_contexts, cache_key, result);
    return result;
}
