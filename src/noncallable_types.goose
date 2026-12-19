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

fn union_call_part(checker: Checker&, source: const u8[:], span: Span, display: Diagnostics&) -> bool, CallableAnnotation {
    let node .= checker.type_members[span.start];
    if node.keyof || node.intersection || node.base_end != span.end { return false, CallableAnnotation {}; }
    if node.kind == TypeSyntaxKind.Object {
        let fields = Span { start: span.start + 1, end: span.end };
        let ok = object_members_without_call_signature(checker.type_members, fields) &&
                 append_jsx_object_annotation(checker, source, checker.declarations, fields, display, 12);
        return ok, CallableAnnotation {};
    }
    if node.kind != TypeSyntaxKind.Group { return false, CallableAnnotation {}; }
    let signature = callable_annotation(checker, source, span.start, span.end);
    if signature.returns.start >= signature.returns.end { return false, signature; }
    display.text.push('(');
    let _, count = append_simple_signature(checker, source, signature, display);
    display.text.push(')');
    return count >= 0, signature;
}

fn union_call_constraint(checker: Checker&, source: const u8[:], signature: CallableAnnotation) -> i64 {
    if signature.generic_count != 1 { return -1; }
    let bound = parameter_constraint(checker, signature.generics.start);
    if bound.start == bound.end { return 0; }
    if !signature_atom(checker, bound) { return -1; }
    let token = checker.type_members[bound.start].token;
    if spells(source, token, "unknown") || spells(source, token, "any") { return 0; }
    let kind = primitive_type(source, token);
    return if kind == TYPE_UNKNOWN { -1 } else { kind as i64 };
}

// A bare call supplies void as its receiver. Each callable constituent
// must accept it, so explicit this parameters combine by intersection.
fn union_receiver_requirement(checker: Checker&, source: const u8[:], binding: const Declaration&,
                              call: const Expression&) -> const u8[:] {
    if call.spread_arguments || call.type_arguments > 0 { return ""; }
    let nodes = checker.type_members;
    var required = Token { kind: TokenKind.End, start: 0, end: 0, line_break: false };
    var disjoint = false;
    var has_any = false;
    var at = binding.type_start;
    while at < binding.type_end {
        let part .= nodes[at];
        if part.intersection || !signature_atom(checker, Span { start: at, end: part.end }) { return ""; }
        let name = source[part.token.start..part.token.end];
        let target = type_view_target(checker, source, annotation_scope(checker, part.token), name);
        if target < 0 || contains(checker.augmentation_heads, checker.declaration_base + target) { return ""; }
        let declaration .= checker.declarations[target];
        if !declaration.interface_type || declaration.generic_count != 0 { return ""; }
        let signature = single_object_call_signature(checker, source, declaration_type_shape(nodes, declaration));
        if signature.start >= signature.end || nodes[signature.start].kind != TypeSyntaxKind.Function { return ""; }
        let arity = annotated_callable_arity(checker, source, signature);
        if arity.minimum < 0 || call.alternate < arity.minimum || call.alternate > arity.maximum { return ""; }
        at = part.end;
        let first = signature.start + 1;
        if first >= signature.end || nodes[first].kind != TypeSyntaxKind.SignatureParameter ||
           !spells(source, nodes[first].token, "this") { continue; }
        if !signature_atom(checker, Span { start: first + 1, end: nodes[first].end }) { return ""; }
        let token = nodes[first + 1].token;
        let receiver = source[token.start..token.end];
        if receiver == "unknown" { continue; }
        if receiver == "any" { has_any = true; continue; }
        if receiver != "object" && receiver != "symbol" &&
           (primitive_type(source, token) == TYPE_UNKNOWN || receiver == "null") { return ""; }
        if required.start == required.end || (spells(source, required, "void") && receiver == "undefined") {
            required = token;
        } else if !spells(source, required, receiver) && !(spells(source, required, "undefined") && receiver == "void") {
            disjoint = true;
        }
    }
    if disjoint || spells(source, required, "never") { return "never"; }
    if has_any || spells(source, required, "void") { return ""; }
    return source[required.start..required.end];
}

fn check_declared_union_call(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                             call: const Expression&, binding: const Declaration&, offset: i64) {
    if !binding.ambient || !spells(source, binding.keyword, "const") || binding.type_start >= binding.type_end { return; }
    let middle = checker.type_members[binding.type_start].end;
    if middle <= binding.type_start || middle >= binding.type_end { return; }
    // Inside a conditional the callee can already be narrowed to one constituent.
    let context .= checker.declarations[owner];
    let root = if context.executable_statement && context.body >= 0 &&
                  checker.statements[context.body].kind == StatementKind.Expression {
        checker.statements[context.body].expression
    } else { context.initializer };
    if root < 0 || checker.expressions[ungroup(checker.expressions, root)].token.start != call.token.start { return; }
    if checker.type_members[binding.type_start].kind == TypeSyntaxKind.Name {
        let required = union_receiver_requirement(checker, source, binding, call);
        if required.len > 0 {
            seek_diagnostic(checker, source, offset);
            report_bare_call_receiver(checker.diagnostics, path, checker.position, required);
            checker.failed = true;
        }
        return;
    }
    if checker.type_members[middle].end != binding.type_end { return; }
    var left = Diagnostics {};
    var right = Diagnostics {};
    let ok, a = union_call_part(checker, source, Span { start: binding.type_start, end: middle }, left);
    if !ok { return; }
    let valid, b = union_call_part(checker, source, Span { start: middle, end: binding.type_end }, right);
    if !valid { return; }
    let first = a.returns.start < a.returns.end;
    let second = b.returns.start < b.returns.end;
    if first && second {
        // Two generic signatures need matching type parameter lists.
        // A single generic signature can still combine with a non-generic one.
        if a.generic_count == 0 || b.generic_count == 0 { return; }
        if a.generic_count == b.generic_count {
            let x = union_call_constraint(checker, source, a);
            let y = union_call_constraint(checker, source, b);
            if x < 0 || y < 0 || x == y { return; }
        }
    }
    seek_diagnostic(checker, source, offset);
    report_union_call(checker.diagnostics, path, checker.position, left.text, right.text, first, second);
    checker.failed = true;
}
