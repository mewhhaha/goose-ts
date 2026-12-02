// Resolve literal indexed accesses after substituting the mapped member's union arm.
fn remapped_parameter_view(checker: Checker&, source: const u8[:], input: TypeView,
                            bindings: TypeViewBinding[>..<]&) -> TypeView {
    let view = resolve_type_view(checker, source, input, bindings);
    if view.syntax.start >= view.syntax.end { return view; }
    let head .= checker.type_members[view.syntax.start];
    if head.base_end >= view.syntax.end || head.end != view.syntax.end { return view; }
    let key = literal_type_index(checker, head.base_end, view.syntax.end);
    if !plain_projection_literal(source, key) { return view; }
    let base = type_view_slice(view, view.syntax.start, head.base_end);
    let member = bound_member_view(checker, source, base, object_member_name(source, key), bindings, 8);
    return resolve_type_view(checker, source, member, bindings);
}

fn publish_remapped_parameters(program: Program&, checker: Checker&, source: const u8[:], offset: i64,
                               callable: TypeView, bindings: TypeViewBinding[>..<]&) -> Span {
    let empty = Span { start: 0, end: 0 };
    let view = resolve_type_view(checker, source, callable, bindings);
    if view.syntax.start >= view.syntax.end { return empty; }
    let signature = callable_annotation(checker, source, view.syntax.start, view.syntax.end);
    if signature.generic_count != 0 || signature.parameters.start >= signature.parameters.end { return empty; }
    var parameters: CallbackParameter[>..<] = [];
    var active: i64[>..<] = [];
    var fields: BindingProperty[>..<] = [];
    var i = signature.parameters.start;
    while i < signature.parameters.end {
        let formal .= checker.type_members[i];
        if formal.rest || spells(source, formal.token, "this") { return empty; }
        let annotation = remapped_parameter_view(checker, source, type_view_slice(view, i + 1, formal.end), bindings);
        if annotation.syntax.start >= annotation.syntax.end { return empty; }
        let owner = checker.type_owner;
        checker.type_owner = annotation.owner;
        var field = publish_binding_parameter(program, checker, source, checker.declarations, offset, annotation.syntax, active, fields);
        checker.type_owner = owner;
        if formal.optional && field.types != TYPE_UNKNOWN { field.types |= TYPE_UNDEFINED; }
        parameters.push(field);
        i = formal.end;
    }
    let start = program.callback_types.len;
    program.callback_types.append(parameters[..]);
    return Span { start: start, end: program.callback_types.len };
}

fn publish_remapped_callbacks(program: Program&, checker: Checker&, source: const u8[:], offset: i64,
                              annotation: Span) -> Span {
    let empty = Span { start: 0, end: 0 };
    let input = TypeView { syntax: annotation, owner: checker.type_owner };
    let target = type_view_declaration(checker, source, input);
    if target < 0 { return empty; }
    let alias .= checker.declarations[target];
    let nodes = checker.type_members;
    if !alias.alias || alias.interface_type || alias.generic_count != nodes[annotation.start].arguments ||
       alias.type_end <= alias.type_start + 6 || nodes[alias.type_start].kind != TypeSyntaxKind.Mapped { return empty; }
    var bindings: TypeViewBinding[>..<] = [];
    var mapped = bind_type_view(checker, input, target, bindings);
    let first = mapped.syntax.start;
    let last = mapped.syntax.end;
    let key .= nodes[first + 1];
    let domain .= nodes[first + 2];
    if key.kind != TypeSyntaxKind.MappedKey || domain.kind != TypeSyntaxKind.Name || domain.end != first + 3 ||
       !scan_spells(source, domain.token.end, "as") { return empty; }
    let projection .= nodes[first + 3];
    if projection.kind != TypeSyntaxKind.Name || projection.base_end != first + 4 || projection.end != first + 6 ||
       !spells(source, key.token, source[projection.token.start..projection.token.end]) { return empty; }
    let name = literal_type_index(checker, projection.base_end, projection.end);
    if !plain_projection_literal(source, name) { return empty; }
    let union = resolve_type_view(checker, source, type_view_slice(mapped, first + 2, domain.end), bindings);
    if union.syntax.start >= union.syntax.end { return empty; }
    var fields: ObjectCallback[>..<] = [];
    var i = union.syntax.start;
    while i < union.syntax.end {
        let arm .= nodes[i];
        if arm.intersection || arm.end <= i || arm.end > union.syntax.end { return empty; }
        let member = type_view_slice(union, i, arm.end);
        let index = bound_member_view(checker, source, member, object_member_name(source, name), bindings, 12);
        let scalar = resolve_type_view(checker, source, index, bindings);
        if scalar.syntax.end != scalar.syntax.start + 1 { return empty; }
        let literal = nodes[scalar.syntax.start].token;
        if !plain_projection_literal(source, literal) { return empty; }
        let text = projected_member_span(offset, literal);
        for field in fields {
            if program.sources[field.name.start..field.name.end] == program.sources[text.start..text.end] { return empty; }
        }
        var body = type_view_slice(mapped, projection.end, last);
        let base = bindings.len;
        for n in mapped.bindings.start..mapped.bindings.end { bindings.push(bindings[n]); }
        bindings.push(TypeViewBinding { name: key.token, value: member });
        body.bindings = Span { start: base, end: bindings.len };
        let parameters = publish_remapped_parameters(program, checker, source, offset, body, bindings);
        if parameters.start >= parameters.end { return empty; }
        fields.push(ObjectCallback { optional: key.optional, name: text, parameters: parameters });
        i = arm.end;
    }
    let start = program.object_callbacks.len;
    program.object_callbacks.append(fields[..]);
    return Span { start: start, end: program.object_callbacks.len };
}
