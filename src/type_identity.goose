// TS2403 compares types for identity. In particular, signature parameter
// names can change, but references to different type parameters cannot.
root struct IdentityComparison {
    remaining: i64 = 256,
    bindings: TypeViewBinding[>..<] = [],
}

fn bind_identity_signature(checker: Checker&, view: TypeView, signature: CallableAnnotation,
                           base: i32, comparison: IdentityComparison&) -> TypeView {
    if signature.generic_count == 0 { return view; }
    let start = comparison.bindings.len;
    var index = signature.generics.start;
    for ordinal in signature.generic_count {
        let parameter .= checker.type_members[index];
        let value = TypeView { syntax: Span { start: index, end: parameter.end }, owner: view.owner,
                               generic: base + ordinal as i32 };
        comparison.bindings.push(TypeViewBinding { name: parameter.token, value: value });
        index = parameter.end;
    }
    // The innermost signature shadows outer bindings with the same name.
    for index in view.bindings.start..view.bindings.end {
        let binding = comparison.bindings[index];
        comparison.bindings.push(binding);
    }
    var result = view;
    result.bindings = Span { start: start, end: comparison.bindings.len };
    return result;
}

recursive fn distinct_signatures(checker: Checker&, source: const u8[:], left: TypeView, right: TypeView,
                                 comparison: IdentityComparison&, depth: i64) -> bool {
    let a = callable_annotation(checker, source, left.syntax.start, left.syntax.end);
    let b = callable_annotation(checker, source, right.syntax.start, right.syntax.end);
    if a.returns.start >= a.returns.end || b.returns.start >= b.returns.end { return false; }
    if a.generic_count != b.generic_count { return true; }
    let base = comparison.bindings.len as i32;
    let l = bind_identity_signature(checker, left, a, base, comparison);
    let r = bind_identity_signature(checker, right, b, base, comparison);
    var i = a.generics.start;
    var j = b.generics.start;
    while i < a.parameters.end && j < b.parameters.end {
        let x .= checker.type_members[i];
        let y .= checker.type_members[j];
        if x.rest || y.rest { return false; }
        if x.optional != y.optional { return true; }
        let generic = i < a.generics.end;
        let end_i = if generic { x.base_end } else { x.end };
        let end_j = if generic { y.base_end } else { y.end };
        if generic && (end_i == i + 1) != (end_j == j + 1) { return true; }
        if distinct_types(checker, source, type_view_slice(l, i + 1, end_i),
                          type_view_slice(r, j + 1, end_j), comparison, depth - 1) { return true; }
        i = x.end;
        j = y.end;
    }
    if i != a.parameters.end || j != b.parameters.end { return true; }
    return distinct_types(checker, source, type_view_slice(l, a.returns.start, a.returns.end),
                          type_view_slice(r, b.returns.start, b.returns.end), comparison, depth - 1);
}

recursive fn distinct_interfaces(checker: Checker&, source: const u8[:], left: TypeView, right: TypeView,
                                 comparison: IdentityComparison&, depth: i64) -> bool {
    let a = type_view_declaration(checker, source, left);
    let b = type_view_declaration(checker, source, right);
    if a < 0 || b < 0 { return false; }
    if checker.declarations[a].class_declaration && checker.declarations[b].class_declaration {
        let x = checker.declaration_base + a;
        let y = checker.declaration_base + b;
        let forward = compare_class_fields(checker, source, x, y);
        let reverse = compare_class_fields(checker, source, y, x);
        return forward.count > 0 || reverse.count > 0 || forward.incompatible >= 0 || reverse.incompatible >= 0;
    }
    if !checker.declarations[a].interface_type || !checker.declarations[b].interface_type { return false; }
    let l = bind_type_view(checker, left, a, comparison.bindings);
    let r = bind_type_view(checker, right, b, comparison.bindings);
    var i = l.syntax.start;
    while i < l.syntax.end {
        let x .= checker.type_members[i];
        if x.kind != TypeSyntaxKind.ObjectProperty { return false; }
        let name = object_member_name(source, x.token);
        var j = r.syntax.start;
        var found = -1;
        while j < r.syntax.end {
            let y .= checker.type_members[j];
            if y.kind != TypeSyntaxKind.ObjectProperty { return false; }
            if object_member_name(source, y.token) == name {
                if found >= 0 { return false; }
                found = j;
            }
            j = y.end;
        }
        if found >= 0 {
            let y .= checker.type_members[found];
            if x.optional != y.optional ||
               distinct_types(checker, source, type_view_slice(l, i + 1, x.end),
                              type_view_slice(r, found + 1, y.end), comparison, depth - 1) { return true; }
        }
        i = x.end;
    }
    return false;
}

recursive fn distinct_types(checker: Checker&, source: const u8[:], left: TypeView, right: TypeView,
                            comparison: IdentityComparison&, depth: i64) -> bool {
    // Recursive interfaces may refer to a new instantiation of themselves.
    // Stop without reporting a difference unless a member proves one.
    if depth <= 0 || comparison.remaining == 0 { return false; }
    comparison.remaining -= 1;
    let a = resolve_type_view(checker, source, left, comparison.bindings);
    let b = resolve_type_view(checker, source, right, comparison.bindings);
    if a.syntax.start >= a.syntax.end || b.syntax.start >= b.syntax.end { return false; }
    if a.generic >= 0 || b.generic >= 0 { return a.generic != b.generic; }
    let x .= checker.type_members[a.syntax.start];
    let y .= checker.type_members[b.syntax.start];
    if x.end != a.syntax.end || y.end != b.syntax.end || x.base_end != x.end || y.base_end != y.end ||
       x.keyof || y.keyof { return false; }
    if x.kind == TypeSyntaxKind.Function || x.kind == TypeSyntaxKind.GenericFunction {
        return distinct_signatures(checker, source, a, b, comparison, depth);
    }
    if (x.kind != TypeSyntaxKind.Name && x.kind != TypeSyntaxKind.Generic) ||
       (y.kind != TypeSyntaxKind.Name && y.kind != TypeSyntaxKind.Generic) { return false; }
    if x.kind == TypeSyntaxKind.Name && y.kind == TypeSyntaxKind.Name {
        let l = annotation_member_type(source, x.token);
        let r = annotation_member_type(source, y.token);
        if l != TYPE_UNKNOWN && r != TYPE_UNKNOWN { return l != r; }
        if spells(source, x.token, "any") != spells(source, y.token, "any") ||
           spells(source, x.token, "unknown") != spells(source, y.token, "unknown") { return true; }
        if l != r && unshadowed_standard_type(checker, source, if l == TYPE_UNKNOWN { x.token } else { y.token }) { return true; }
    }
    return distinct_interfaces(checker, source, a, b, comparison, depth);
}

fn redeclared_type_view(checker: Checker&, index: i64) -> TypeView {
    let declaration .= checker.declarations[index];
    var span = Span { start: declaration.type_start, end: declaration.type_end };
    if span.start + 1 < span.end && checker.type_members[span.start].kind == TypeSyntaxKind.Object &&
       checker.type_members[span.start].end == span.end && checker.type_members[span.start + 1].end == span.end {
        let kind = checker.type_members[span.start + 1].kind;
        if kind == TypeSyntaxKind.GenericFunction || kind == TypeSyntaxKind.Function { span.start += 1; }
    }
    return TypeView { syntax: span, owner: index };
}

fn append_identity_type(checker: Checker&, source: const u8[:], view: TypeView, display: Diagnostics&) -> bool {
    if append_assignment_reference(checker, source, view, display) { return true; }
    let signature = callable_annotation(checker, source, view.syntax.start, view.syntax.end);
    if signature.returns.start >= signature.returns.end { return false; }
    var i = signature.generics.start;
    for ordinal in signature.generic_count {
        let generic .= checker.type_members[i];
        if generic.base_end != generic.end { return false; }
        display.text.append(if ordinal == 0 { "<" } else { ", " });
        append_token(source, generic.token, display.text);
        if i + 1 < generic.base_end {
            display.text.append(" extends ");
            if !append_signature_atom(checker, source, Span { start: i + 1, end: generic.base_end }, display) { return false; }
        }
        i = generic.end;
    }
    if signature.generic_count > 0 { display.text.push('>'); }
    let _, count = append_simple_signature(checker, source, signature, display);
    return count >= 0;
}

fn local_identity(checker: Checker&, source: const u8[:], owner: i64, local: i64, parameter: i64 = -1)
    -> Span, u8, const u8[:] {
    var span = Span { start: 0, end: 0 };
    var types = TYPE_UNKNOWN;
    if local >= 0 {
        let binding .= checker.locals[local];
        span = Span { start: binding.type_start, end: binding.type_end };
        if binding.bare_variable { return span, TYPE_UNKNOWN, "any"; }
        infer_local(checker, source, checker.declarations, checker.expressions, owner, local);
        let state .= checker.local_states[local];
        types = if span.start < span.end { state.annotation } else { state.inferred };
        if span.start == span.end && (types == TYPE_NULL || types == TYPE_UNDEFINED) { return span, TYPE_UNKNOWN, "any"; }
    } else if parameter >= 0 {
        let binding .= checker.parameters[parameter];
        span = Span { start: binding.type_start, end: binding.type_end };
        types = checker.parameter_types[parameter];
    } else {
        let arrow = -2 - parameter;
        let binding .= checker.expressions[arrow];
        span = Span { start: binding.type_start, end: binding.type_end };
        types = arrow_parameter_primitive(checker, source, checker.declarations, checker.expressions, arrow);
    }
    if span.start + 1 == span.end {
        let token = checker.type_members[span.start].token;
        if spells(source, token, "any") { return span, TYPE_UNKNOWN, "any"; }
        if spells(source, token, "unknown") { return span, TYPE_UNKNOWN, "unknown"; }
    }
    return span, types, "";
}

fn check_redeclared_local(checker: Checker&, source: const u8[:], path: const u8[:],
                          owner: i64, index: i64, token: Token, name: const u8[:]) {
    let state .= checker.local_states[index];
    let a, before, first = local_identity(checker, source, owner, state.merged_variable, state.merged_parameter);
    let b, after, second = local_identity(checker, source, owner, index);
    if before == TYPE_UNKNOWN && after == TYPE_UNKNOWN && first.len == 0 && second.len == 0 {
        check_redeclared_structure(checker, source, path, TypeView { syntax: a, owner: owner },
                                   TypeView { syntax: b, owner: owner }, token, name);
    } else if (before != TYPE_UNKNOWN || first.len > 0) && (after != TYPE_UNKNOWN || second.len > 0) &&
              (before != after || first != second) {
        report_redeclared_variable_type(checker, source, path, token, name, before, after, first, second);
    }
}

fn check_redeclared_structure(checker: Checker&, source: const u8[:], path: const u8[:],
                             a: TypeView, b: TypeView, token: Token, name: const u8[:]) {
    if a.syntax.start >= a.syntax.end || b.syntax.start >= b.syntax.end { return; }
    var comparison = IdentityComparison {};
    if !distinct_types(checker, source, a, b, comparison, 16) { return; }
    var before = Diagnostics {};
    var after = Diagnostics {};
    if append_identity_type(checker, source, a, before) && append_identity_type(checker, source, b, after) {
        report_redeclared_variable_type(checker, source, path, token, name, TYPE_UNKNOWN, TYPE_UNKNOWN, before.text, after.text);
    }
}
