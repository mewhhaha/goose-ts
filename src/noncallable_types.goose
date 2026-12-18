// Zero means every constituent lacks a call signature. A positive mask names
// the type arguments that must also lack one. A negative result is unresolved.
recursive fn noncallable_arguments(checker: Checker&, source: const u8[:], input: TypeView,
                                   bindings: TypeViewBinding[>..<]&, work: i64&) -> i64 {
    if work <= 0 { return -1; }
    work -= 1;
    let view = resolve_type_view(checker, source, input, bindings);
    if view.generic >= 0 { return if view.generic < 32 { 1 << view.generic } else { -1 }; }
    if view.syntax.start >= view.syntax.end { return -1; }
    let nodes = checker.type_members;
    let head .= nodes[view.syntax.start];
    if head.end < view.syntax.end {
        var mask = 0;
        var index = view.syntax.start;
        while index < view.syntax.end {
            let node .= nodes[index];
            if node.end <= index || node.end > view.syntax.end || node.kind == TypeSyntaxKind.Conditional { return -1; }
            let part = noncallable_arguments(checker, source, type_view_slice(view, index, node.end), bindings, work);
            if part < 0 { return -1; }
            mask |= part;
            index = node.end;
        }
        return mask;
    }
    if head.end != view.syntax.end { return -1; }
    if head.keyof { return 0; }
    if head.base_end < head.end {
        var suffix = head.base_end;
        while suffix < head.end {
            let node .= nodes[suffix];
            if node.end == head.end { return if node.kind == TypeSyntaxKind.ArraySuffix { 0 } else { -1 }; }
            if node.end <= suffix || node.end > head.end { break; }
            suffix = node.end;
        }
        return -1;
    }
    if head.kind == TypeSyntaxKind.Tuple || head.kind == TypeSyntaxKind.Mapped { return 0; }
    if head.kind == TypeSyntaxKind.Object {
        return if object_members_without_call_signature(nodes, Span { start: view.syntax.start + 1, end: head.end }) { 0 } else { -1 };
    }
    if head.kind != TypeSyntaxKind.Name && head.kind != TypeSyntaxKind.Generic && head.kind != TypeSyntaxKind.Qualified { return -1; }
    let token = head.token;
    if head.kind == TypeSyntaxKind.Name &&
       (primitive_type(source, token) != TYPE_UNKNOWN || literal_type(source, token) != TYPE_UNKNOWN) { return 0; }
    let target = type_view_declaration(checker, source, view);
    if target >= 0 {
        let decl .= checker.declarations[target];
        if decl.interface_type && !contains(checker.augmentation_heads, checker.declaration_base + target) &&
           object_members_without_call_signature(nodes, declaration_type_shape(nodes, decl)) { return 0; }
        return -1;
    }
    let name = source[token.start..token.end];
    if head.kind == TypeSyntaxKind.Name && standard_assignment_annotation(checker, source, view.syntax).len > 0 { return 0; }
    if head.kind == TypeSyntaxKind.Generic && head.arguments == 1 && (name == "Promise" || name == "PromiseLike") &&
       unshadowed_standard_type(checker, source, token) { return 0; }
    if head.kind == TypeSyntaxKind.Generic && !contains(checker.imports, name) && standard_type(checker.libraries, name) &&
       ((head.arguments == 1 && (name == "Array" || name == "ReadonlyArray" || name == "Readonly" ||
         name == "Required" || name == "Partial")) || (head.arguments == 2 && (name == "Record" || name == "Pick" || name == "Omit"))) {
        return 0;
    }
    let imported .= imported_named_type(checker, source, view.syntax, true);
    if imported.call_parameters == NON_CALLABLE_TYPE { return 0; }
    var required = imported.noncallable_parameters;
    if required == 0 { return -1; }
    var result = 0;
    var ordinal = 0;
    while required != 0 {
        if (required & 1) != 0 {
            let argument = type_argument_view(checker, view, ordinal);
            let mask = noncallable_arguments(checker, source, argument, bindings, work);
            if mask < 0 { return -1; }
            result |= mask;
        }
        required >>= 1;
        ordinal += 1;
    }
    return result;
}

fn alias_noncallable_arguments(checker: Checker&, source: const u8[:], annotation: Span, owner: i64) -> i64 {
    let declaration .= checker.declarations[owner];
    var bindings: TypeViewBinding[>..<] = [];
    var generic = declaration.generic_start;
    for ordinal in declaration.generic_count {
        let node .= checker.type_members[generic];
        bindings.push(TypeViewBinding { name: node.token, value: TypeView {
            syntax: Span { start: 0, end: 0 }, owner: owner, generic: ordinal as i32,
        } });
        generic = node.end;
    }
    var work = 128;
    return noncallable_arguments(checker, source, TypeView { syntax: annotation, owner: owner,
                                bindings: Span { start: 0, end: bindings.len } }, bindings, work);
}

fn noncallable_union_member(checker: Checker&, source: const u8[:], span: Span, imported: const ExportedType&) -> bool {
    if imported.call_parameters == NON_CALLABLE_TYPE { return true; }
    if imported.origin >= 0 && imported.noncallable_parameters == 0 { return false; }
    var bindings: TypeViewBinding[>..<] = [];
    var work = 128;
    return noncallable_arguments(checker, source, TypeView { syntax: span, owner: checker.type_owner }, bindings, work) == 0;
}

fn other_union_members_noncallable(checker: Checker&, source: const u8[:], union: Span, selected: i64) -> bool {
    var index = union.start;
    while index < union.end {
        let end = checker.type_members[index].end;
        if index != selected {
            let part = contextual_type_span(checker, source, index, end);
            if part.start >= part.end { return false; }
            let imported .= imported_named_type(checker, source, part, true);
            if !noncallable_union_member(checker, source, part, imported) { return false; }
        }
        index = end;
    }
    return true;
}
