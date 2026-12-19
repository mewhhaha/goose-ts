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

// A callback selected from a union must accept the argument in every
// constituent. Disjoint primitive parameters intersect to never.
fn primitive_callback_parameter(checker: Checker&, source: const u8[:], part: Span, key: const u8[:]) -> u8 {
    let first, last = object_member_span(checker, source, checker.declarations, part.start, part.end);
    if first >= last { return TYPE_UNKNOWN; }
    let start, end = own_property_annotation(checker, source, key, first, last);
    let nodes = checker.type_members;
    if start >= end || nodes[start - 1].optional { return TYPE_UNKNOWN; }
    let signature = callable_annotation(checker, source, start, end);
    let p = signature.parameters;
    if signature.generic_count != 0 || p.start + 2 != p.end ||
       nodes[p.start].end != p.end || nodes[p.start].optional || nodes[p.start].rest ||
       spells(source, nodes[p.start].token, "this") ||
       !signature_atom(checker, Span { start: p.start + 1, end: p.end }) { return TYPE_UNKNOWN; }
    let kind = primitive_type(source, nodes[p.start + 1].token);
    return if kind == TYPE_NUMBER || kind == TYPE_STRING || kind == TYPE_BOOLEAN || kind == TYPE_BIGINT {
        kind
    } else { TYPE_UNKNOWN };
}

fn check_union_property_call(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                             call: const Expression&, callee: i64) {
    if owner < 0 || call.construct || call.spread_arguments || call.optional || call.type_arguments > 0 ||
       checker.arrow_scopes.len > 0 { return; }
    let nodes = checker.expressions;
    let members = checker.type_members;
    let function .= checker.declarations[owner];
    var method = callee;
    var annotation = Span { start: 0, end: 0 };
    if nodes[callee].kind == ExpressionKind.Leaf {
        let local = local_reference(checker, callee);
        if local < 0 || checker.locals[local].initializer < 0 { return; }
        let binding .= checker.locals[local];
        method = ungroup(nodes, binding.initializer);
        annotation = Span { start: binding.type_start, end: binding.type_end };
    }
    if nodes[method].kind != ExpressionKind.Property || nodes[method].optional { return; }
    let receiver = ungroup(nodes, nodes[method].left);
    if nodes[receiver].kind != ExpressionKind.Leaf || local_reference(checker, receiver) >= 0 { return; }
    let name = object_member_name(source, nodes[receiver].token);
    var input = Span { start: 0, end: 0 };
    if function.function_declaration {
        let slot = find_parameter(checker, source, function, name);
        if slot < 0 || checker.parameters[slot].optional || function.body < 0 { return; }
        input = Span { start: checker.parameters[slot].type_start, end: checker.parameters[slot].type_end };
    } else if function.executable_statement {
        let origin = assignment_origin(checker, source, owner, receiver);
        if origin < 0 || !checker.declarations[origin].ambient { return; }
        input = Span { start: checker.declarations[origin].type_start, end: checker.declarations[origin].type_end };
    } else { return; }
    if input.start >= input.end || function.body < 0 { return; }
    let key = object_member_name(source, nodes[method].token);
    if annotation.start < annotation.end {
        // A projected local must retain exactly the receiver's property type.
        let at = annotation.start;
        if !signature_atom(checker, input) || at + 3 != annotation.end || members[at].base_end != at + 1 ||
           !spells(source, members[at].token, object_member_name(source, members[input.start].token)) ||
           members[at + 1].kind != TypeSyntaxKind.IndexSuffix || members[at + 2].token.kind != TokenKind.String ||
           object_member_name(source, members[at + 2].token) != key { return; }
    }
    if signature_atom(checker, input) && function.generic_count == 1 &&
       type_parameter_index(source, members, Span { start: function.generic_start, end: function.generic_end }, input) == 0 {
        input = parameter_constraint(checker, function.generic_start);
    }
    if input.start >= input.end { return; }
    let split = members[input.start].end;
    if split <= input.start || split >= input.end || members[split].intersection || members[split].end != input.end { return; }
    let left = primitive_callback_parameter(checker, source, Span { start: input.start, end: split }, key);
    if left == TYPE_UNKNOWN { return; }
    let right = primitive_callback_parameter(checker, source, Span { start: split, end: input.end }, key);
    if right == TYPE_UNKNOWN || left == right { return; }
    // Restrict the declared union to straight-line calls. Branches or writes
    // can narrow the receiver or change a captured property.
    var step = if function.function_declaration { checker.statements[function.body].child } else { function.body };
    while step >= 0 {
        let statement .= checker.statements[step];
        if statement.kind == StatementKind.Expression && statement.expression >= 0 &&
           nodes[statement.expression].kind == ExpressionKind.Call {
            if nodes[statement.expression].token.start == call.token.start { break; }
        } else if statement.kind != StatementKind.Local { return; }
        step = statement.next;
    }
    if step < 0 { return; }
    if call.alternate != 1 {
        let offset = if call.alternate == 0 { nodes[callee].token.start } else { nodes[nodes[call.right].right].token.start };
        seek_diagnostic(checker, source, offset);
        report_argument_count(checker.diagnostics, path, checker.position, 1, 1, call.alternate);
        checker.failed = true;
        return;
    }
    let arg .= nodes[call.right];
    let value .= nodes[ungroup(nodes, arg.left)];
    if value.kind != ExpressionKind.Leaf { return; }
    var display = Diagnostics {};
    if spells(source, value.token, "null") { display.text.append("null"); }
    else if !assignment_literal_text(source, value.token, display) { return; }
    report_assignment_difference(checker, source, path, arg.token.start, display.text, "never", true);
}

// When every parameter has the same primitive type, the signatures with
// the most required parameters determine the minimum. Among those matches,
// retain the longest optional tail or an unbounded rest parameter.
fn homogeneous_union_arity(checker: Checker&, source: const u8[:], binding: const Declaration&) -> CallableArity {
    let nodes = checker.type_members;
    var result = CallableArity {};
    var common = TYPE_UNKNOWN;
    for i in binding.type_start..binding.type_end {
        let part .= nodes[i];
        if part.kind != TypeSyntaxKind.Name || part.keyof || part.intersection || part.end != i + 1 { return CallableArity {}; }
        let span = contextual_callable_span(checker, source, i, i + 1);
        if span.start >= span.end || nodes[span.start].kind != TypeSyntaxKind.Function { return CallableArity {}; }
        var index = span.start + 1;
        while index < span.end && nodes[index].kind == TypeSyntaxKind.SignatureParameter {
            let parameter .= nodes[index];
            if spells(source, parameter.token, "this") { return CallableArity {}; }
            let input = if parameter.rest { array_element_annotation(checker, source, index + 1, parameter.end) }
                        else { Span { start: index + 1, end: parameter.end } };
            if !signature_atom(checker, input) { return CallableArity {}; }
            let types = primitive_type(source, nodes[input.start].token);
            if types == TYPE_UNKNOWN || (types & (TYPE_VOID | TYPE_NULLISH | TYPE_NEVER)) != 0 ||
               (common != TYPE_UNKNOWN && common != types) { return CallableArity {}; }
            common = types;
            index = parameter.end;
        }
        let range = annotated_callable_arity(checker, source, span);
        if range.minimum < 0 { return CallableArity {}; }
        if range.minimum > result.minimum || (range.minimum == result.minimum && result.maximum >= 0 &&
           (range.maximum < 0 || range.maximum > result.maximum)) { result = range; }
    }
    return result;
}

fn check_declared_union_call(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                             call: const Expression&, binding: const Declaration&, offset: i64, arity: CallableArity&) {
    if !binding.ambient || binding.type_start >= binding.type_end { return; }
    let constant = spells(source, binding.keyword, "const");
    if !constant && !spells(source, binding.keyword, "var") && !spells(source, binding.keyword, "let") { return; }
    let middle = checker.type_members[binding.type_start].end;
    if middle <= binding.type_start || middle >= binding.type_end { return; }
    // Inside a conditional the callee can already be narrowed to one constituent.
    let context .= checker.declarations[owner];
    let root = if context.executable_statement && context.body >= 0 &&
                  checker.statements[context.body].kind == StatementKind.Expression {
        checker.statements[context.body].expression
    } else { context.initializer };
    if root < 0 || checker.expressions[ungroup(checker.expressions, root)].token.start != call.token.start { return; }
    if !call.spread_arguments && call.type_arguments == 0 && checker.type_members[binding.type_start].kind == TypeSyntaxKind.Name {
        arity = homogeneous_union_arity(checker, source, binding);
    }
    if !constant { return; }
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
