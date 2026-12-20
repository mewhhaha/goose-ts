// Only a top-level constituent can absorb a union or intersection.
// In particular, substituting any into a field or array preserves its shape.
fn unbounded_alias_constraint(checker: Checker&, source: const u8[:], owner: i64, bound: Span) -> bool {
    let nodes = checker.type_members;
    let head .= nodes[bound.start];
    if head.kind != TypeSyntaxKind.Generic || head.keyof || head.base_end != bound.end { return false; }
    let target = local_record_declaration(checker, source, bound, owner);
    if target < 0 { return false; }
    let alias .= checker.declarations[target];
    if !alias.alias || alias.interface_type || alias.generic_count != head.arguments { return false; }
    let parameters = Span { start: alias.generic_start, end: alias.generic_end };
    let args = TypeView { syntax: bound, owner: owner };
    var any_part = false;
    var unknown_part = false;
    var intersection = false;
    var at = alias.type_start;
    while at < alias.type_end {
        let part .= nodes[at];
        let span = Span { start: at, end: part.end };
        if part.end <= at || part.end > alias.type_end || part.keyof || part.base_end != part.end { return false; }
        intersection = intersection || part.intersection;
        at = part.end;
        if part.kind == TypeSyntaxKind.Object { continue; }
        let ordinal = type_parameter_index(source, nodes, parameters, span);
        let item = if ordinal < 0 { span } else { type_argument_view(checker, args, ordinal).syntax };
        if !signature_atom(checker, item) { return false; }
        let token = nodes[item.start].token;
        if spells(source, token, "any") { any_part = true; }
        else if spells(source, token, "unknown") { unknown_part = true; }
        else if primitive_type(source, token) == TYPE_UNKNOWN || spells(source, token, "never") { return false; }
    }
    return any_part || (unknown_part && !intersection);
}

// A direct circular constraint has already produced TS2313. It cannot
// supply members or signatures to the parameter during error recovery.
fn unbounded_parameter(checker: Checker&, source: const u8[:], owner: i64, parameter: i64, bound: Span) -> bool {
    if bound.start == bound.end { return true; }
    if !signature_atom(checker, bound) { return unbounded_alias_constraint(checker, source, owner, bound); }
    let token = checker.type_members[bound.start].token;
    return spells(source, token, "unknown") || spells(source, token, "any") ||
           spells(source, token, object_member_name(source, checker.type_members[parameter].token));
}

fn check_parameter_invocation(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                              call: const Expression&, callee: i64) {
    if owner < 0 || call.type_arguments > 0 || (checker.generic_start >= checker.generic_end &&
       checker.enclosing_class_generics.start >= checker.enclosing_class_generics.end && checker.arrow_scopes.len == 0) { return; }
    let parameter = operand_type_parameter(checker, source, owner, callee);
    if parameter < 0 { return; }
    let bound = parameter_constraint(checker, parameter);
    let nodes = checker.type_members;
    var display: const u8[:] = "{}";
    if unbounded_parameter(checker, source, owner, parameter, bound) {
        if checker.strict_null_checks && !call.optional && checker.expressions[call.left].kind != ExpressionKind.NonNullAssertion {
            display = "unknown";
        }
    } else {
        if bound.start + 1 != bound.end { return; }
        let head .= nodes[bound.start];
        if head.kind == TypeSyntaxKind.Name && !head.keyof {
            if call.construct && spells(source, head.token, "Function") && unshadowed_standard_type(checker, source, head.token) {
                display = "Function";
            } else if !spells(source, head.token, "object") { return; }
        } else if head.kind != TypeSyntaxKind.Object || head.keyof { return; }
    }
    seek_diagnostic(checker, source, expression_start(checker.expressions, call.left));
    if call.construct { report_not_constructable(checker.diagnostics, path, checker.position, display); }
    else { report_object_not_callable(checker.diagnostics, path, checker.position, display); }
    checker.failed = true;
}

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

// Each side supplies the same ordinary parameters, but its explicit
// receiver is the interface itself. Keep the two signatures for TS2684.
struct UnionMethod {
    fields: Span = Span { start: 0, end: 0 },
    method: i64 = -1,
    arity: i64 = 0,
    name: Token = Token { kind: TokenKind.End, start: 0, end: 0, line_break: false },
}

fn union_method(checker: Checker&, source: const u8[:], owner: i64, at: i64, key: const u8[:]) -> UnionMethod {
    let nodes = checker.type_members;
    let part = Span { start: at, end: at + 1 };
    if !signature_atom(checker, part) { return UnionMethod {}; }
    let target = local_record_declaration(checker, source, part, owner);
    if target < 0 || !checker.declarations[target].interface_type ||
       contains(checker.augmentation_heads, checker.declaration_base + target) { return UnionMethod {}; }
    let first, last = object_member_span(checker, source, checker.declarations, at, at + 1);
    let start, end = own_property_annotation(checker, source, key, first, last);
    if start >= end || nodes[start - 1].optional { return UnionMethod {}; }
    let sig = callable_annotation(checker, source, start, end);
    let p = sig.parameters.start;
    if sig.generic_count != 0 || p >= sig.parameters.end || nodes[p].end != p + 2 ||
       !spells(source, nodes[p].token, "this") || !signature_atom(checker, sig.returns) ||
       !signature_atom(checker, Span { start: p + 1, end: p + 2 }) ||
       (!spells(source, nodes[p + 1].token, "this") &&
        !spells(source, nodes[p + 1].token, object_member_name(source, nodes[at].token))) { return UnionMethod {}; }
    var arity = 0;
    var next = p + 2;
    while next < sig.parameters.end {
        if nodes[next].rest || nodes[next].optional || nodes[next].token.kind != TokenKind.Identifier ||
           !signature_atom(checker, Span { start: next + 1, end: nodes[next].end }) { return UnionMethod {}; }
        arity += 1;
        next = nodes[next].end;
    }
    return UnionMethod { fields: Span { start: first, end: last }, method: start - 1, arity: arity, name: nodes[at].token };
}

fn display_union_method(checker: Checker&, source: const u8[:], side: UnionMethod, out: Diagnostics&) {
    let nodes = checker.type_members;
    out.text.append("(this: ");
    append_token(source, side.name, out.text);
    var next = side.method + 4;
    for i in side.arity {
        out.text.append(", ");
        append_token(source, nodes[next].token, out.text);
        out.text.append(": ");
        append_token(source, nodes[next + 1].token, out.text);
        next += 2;
    }
    out.text.append(") => ");
    append_token(source, nodes[next].token, out.text);
}

// Compare the required fields in target order. Defer shapes with
// overloads, inheritance, or multiple independent conflicts.
fn union_receiver_conflict(checker: Checker&, source: const u8[:], from: UnionMethod, to: UnionMethod) -> i64, i64 {
    let nodes = checker.type_members;
    var actual = -1;
    var required = -1;
    var at = to.fields.start;
    while at < to.fields.end {
        let field .= nodes[at];
        let pos = at;
        at = field.end;
        if pos == to.method { continue; }
        if field.kind != TypeSyntaxKind.ObjectProperty || field.optional || field.token.kind != TokenKind.Identifier ||
           !signature_atom(checker, Span { start: pos + 1, end: at }) { return -2, -2; }
        let name = object_member_name(source, field.token);
        let start, end = own_property_annotation(checker, source, name, from.fields.start, from.fields.end);
        if start >= end {
            if required >= 0 { return -2, -2; }
            required = pos;
            continue;
        }
        if !signature_atom(checker, Span { start: start, end: end }) { return -2, -2; }
        let a = primitive_type(source, nodes[start].token);
        let b = primitive_type(source, nodes[pos + 1].token);
        let allowed = TYPE_NUMBER | TYPE_STRING | TYPE_BIGINT | TYPE_BOOLEAN;
        if (a & allowed) == 0 || (b & allowed) == 0 { return -2, -2; }
        if a == b { continue; }
        if required >= 0 { return -2, -2; }
        actual = start - 1;
        required = pos;
    }
    return actual, required;
}

fn check_union_method_receiver(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64, call: const Expression&,
                               callee: i64, receiver: i64, input: Span, key: const u8[:]) {
    let nodes = checker.type_members;
    let a = union_method(checker, source, owner, input.start, key);
    if a.method < 0 { return; }
    let b = union_method(checker, source, owner, input.start + 1, key);
    if b.method < 0 || a.arity != b.arity || a.method == b.method { return; }
    for i in a.arity {
        if !spells(source, nodes[a.method + 5 + i * 2].token,
                   object_member_name(source, nodes[b.method + 5 + i * 2].token)) { return; }
    }
    let ordered = compare(object_member_name(source, a.name), object_member_name(source, b.name)) < 0;
    let left = if ordered { a } else { b };
    let right = if ordered { b } else { a };
    let x, y = union_receiver_conflict(checker, source, left, right);
    let u, v = union_receiver_conflict(checker, source, right, left);
    if y == -2 || v == -2 { return; }
    if call.alternate != a.arity {
        var offset = checker.expressions[callee].token.start;
        if call.alternate > a.arity {
            var arg = call.right;
            for i in a.arity { arg = checker.expressions[arg].right; }
            offset = checker.expressions[arg].token.start;
        }
        seek_diagnostic(checker, source, offset);
        report_argument_count(checker.diagnostics, path, checker.position, a.arity, a.arity, call.alternate);
        checker.failed = true;
        return;
    }
    if y < 0 && v < 0 { return; }
    let first = object_member_name(source, left.name);
    let second = object_member_name(source, right.name);
    let supplied = if y >= 0 { first } else { second };
    let expected = if y >= 0 { second } else { first };
    let field = if y >= 0 { y } else { v };
    let name = object_member_name(source, nodes[field].token);
    let missing = if y >= 0 { x < 0 } else { u < 0 };
    let reduced = !missing && (spells(source, nodes[x + 1].token, "boolean") || spells(source, nodes[y + 1].token, "boolean"));
    var intersection = Diagnostics {};
    append_token(source, if a.method < b.method { a.name } else { b.name }, intersection.text);
    intersection.text.append(" & ");
    append_token(source, if a.method < b.method { b.name } else { a.name }, intersection.text);
    seek_diagnostic(checker, source, checker.expressions[receiver].token.start);
    checker.failed = true;
    append_diagnostic_position(checker.diagnostics, path, checker.position);
    checker.diagnostics.text.append("TS2684: The 'this' context of type '");
    checker.diagnostics.text.append(first);
    checker.diagnostics.text.append(" | ");
    checker.diagnostics.text.append(second);
    checker.diagnostics.text.append("' is not assignable to method's 'this' of type '");
    if reduced {
        checker.diagnostics.text.append("never'.\n  The intersection '");
        checker.diagnostics.text.append(intersection.text);
        checker.diagnostics.text.append("' was reduced to 'never' because property '");
        checker.diagnostics.text.append(name);
        checker.diagnostics.text.append("' has conflicting types in some constituents.\n  ");
        append_assignment_detail(checker.diagnostics, first, "never");
        return;
    }
    checker.diagnostics.text.append(intersection.text);
    checker.diagnostics.text.append("'.\n");
    append_assignment_detail(checker.diagnostics, supplied, intersection.text);
    checker.diagnostics.text.append("  ");
    if missing {
        let fields: Span[1] = [Span { start: 0, end: name.len }];
        report_missing_required_properties(checker.diagnostics, path, checker.position, supplied, expected, name, fields, 0, true);
        return;
    }
    append_assignment_detail(checker.diagnostics, first, second);
    let actual = object_member_name(source, nodes[x + 1].token);
    let required = object_member_name(source, nodes[y + 1].token);
    if y < right.method {
        append_assignment_property_detail(checker, name, actual, required, "    ");
        return;
    }
    var l = Diagnostics {};
    var r = Diagnostics {};
    display_union_method(checker, source, left, l);
    display_union_method(checker, source, right, r);
    append_assignment_property_detail(checker, key, l.text, r.text, "    ");
    checker.diagnostics.text.append("          The 'this' types of each signature are incompatible.\n          ");
    append_assignment_detail(checker.diagnostics, second, first);
    append_assignment_property_detail(checker, name, required, actual, "            ");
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
    let left = primitive_callback_parameter(checker, source, Span { start: input.start, end: split }, key);
    if left == TYPE_UNKNOWN {
        if method == callee && function.generic_count == 0 && input.start + 1 == split && split + 1 == input.end {
            check_union_method_receiver(checker, source, path, owner, call, callee, receiver, input, key);
        }
        return;
    }
    let right = primitive_callback_parameter(checker, source, Span { start: split, end: input.end }, key);
    if right == TYPE_UNKNOWN || left == right { return; }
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

// Recognize a distributive wrapper rebuilding each callable from Parameters
// and ReturnType. Its false branch determines whether nullish members survive.
fn rebuilt_callable(checker: Checker&, source: const u8[:], factory: i64) -> bool, bool {
    let fn_decl .= checker.declarations[factory];
    let nodes = checker.type_members;
    if !fn_decl.function_declaration || fn_decl.generic_count != 1 || fn_decl.type_start + 2 != fn_decl.type_end ||
       !spells(source, nodes[fn_decl.type_start+1].token, object_member_name(source, nodes[fn_decl.generic_start].token)) {
        return false, false;
    }
    let target = generic_callable_target(checker, source, Span { start: fn_decl.type_start, end: fn_decl.type_end });
    if target < 0 { return false, false; }
    let alias .= checker.declarations[target];
    let at = alias.type_start;
    if !alias.alias || alias.generic_count != 1 || alias.generic_start + 1 != alias.generic_end || at + 13 != alias.type_end {
        return false, false;
    }
    let parameter = object_member_name(source, nodes[alias.generic_start].token);
    let condition .= nodes[at+1];
    if nodes[at].keyof || !spells(source, nodes[at].token, parameter) ||
       condition.kind != TypeSyntaxKind.Conditional || condition.base_end != at + 6 ||
       condition.arguments != at + 12 || condition.end != alias.type_end { return false, false; }
    let test = callable_annotation(checker, source, at + 2, at + 6);
    let yes = callable_annotation(checker, source, at + 6, at + 12);
    if test.parameters.start != at + 3 || test.parameters.end != at + 5 || !nodes[at+3].rest ||
       !spells(source, nodes[at+4].token, "any") || !spells(source, nodes[at+5].token, "any") ||
       yes.parameters.start != at + 7 || yes.parameters.end != at + 10 || !nodes[at+7].rest ||
       !builtin_parameters(checker, source, nodes[at+8]) || !spells(source, nodes[at+9].token, parameter) ||
       nodes[at+10].kind != TypeSyntaxKind.Generic || !spells(source, nodes[at+10].token, "ReturnType") ||
       !unshadowed_standard_type(checker, source, nodes[at+10].token) || !spells(source, nodes[at+11].token, parameter) {
        return false, false;
    }
    let preserve = spells(source, nodes[at+12].token, parameter);
    return preserve || spells(source, nodes[at+12].token, "never"), preserve;
}

fn indexed_union_parameter(checker: Checker&, source: const u8[:], origin: i64, key: const u8[:]) -> i64, u8 {
    let nodes = checker.type_members;
    let shape .= checker.declarations[origin];
    if !shape.interface_type { return -1, 0; }
    var field = shape.type_start;
    while field < shape.type_end {
        let part .= nodes[field];
        if part.end <= field || part.kind != TypeSyntaxKind.ObjectProperty { return -1, 0; }
        if !spells(source, part.token, key) { field = part.end; continue; }
        var nullish = if part.optional { TYPE_UNDEFINED } else { TYPE_UNKNOWN };
        var start = field + 1;
        var parameter = -1;
        while start < part.end {
            let member .= nodes[start];
            if member.end <= start || member.intersection { return -1, 0; }
            if spells(source, member.token, "null") { nullish |= TYPE_NULL; }
            else if spells(source, member.token, "undefined") { nullish |= TYPE_UNDEFINED; }
            else {
                let signature = callable_annotation(checker, source, start, member.end);
                var input = signature.parameters.start;
                let end = signature.parameters.end;
                if input < end && spells(source, nodes[input].token, "this") { input = nodes[input].end; }
                if parameter >= 0 || signature.generic_count != 0 || input + 2 != end || nodes[input].rest ||
                   nodes[input].optional || nodes[input].end != end || nodes[input+1].kind != TypeSyntaxKind.Name { return -1, 0; }
                let class, _ = class_annotation_origin(checker, source, input+1, end);
                if class < checker.declaration_base || class >= checker.declaration_base + checker.declarations.len ||
                   !checker.all_declarations[class].class_declaration { return -1, 0; }
                parameter = class;
            }
            start = member.end;
        }
        return parameter, nullish;
    }
    return -1, 0;
}

fn append_default_class(checker: Checker&, source: const u8[:], origin: i64, label: Diagnostics&) -> bool {
    let class .= checker.all_declarations[origin];
    var args = Span { start: 0, end: 0 };
    if class.generic_count > 0 {
        let start = class.generic_start;
        if class.generic_count != 1 || start + 2 != class.generic_end || checker.type_members[start].base_end != start+1 ||
           !spells(source, checker.type_members[start+1].token, "any") { return false; }
        args = Span { start: start+1, end: start+2 };
    }
    return assignment_class_label(checker, source, origin, args, label);
}

fn indexed_callable_factory(checker: Checker&, source: const u8[:], binding: i64) -> i64 {
    let decl .= checker.declarations[binding];
    if decl.initializer < 0 || !spells(source, decl.keyword, "const") || decl.type_start < decl.type_end ||
       decl.binding_leaf { return -1; }
    let expressions = checker.expressions;
    let init .= expressions[ungroup(expressions, decl.initializer)];
    let nodes = checker.type_members;
    let at = init.type_start;
    if init.kind != ExpressionKind.Call || init.construct || init.optional || init.type_arguments != 1 ||
       at + 3 != init.type_end || nodes[at].kind != TypeSyntaxKind.Name || nodes[at].keyof ||
       nodes[at+1].kind != TypeSyntaxKind.IndexSuffix || nodes[at+2].token.kind != TokenKind.String { return -1; }
    return module_value_reference(checker, source, expressions, binding, init.left);
}

fn check_indexed_union_call(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                           call: const Expression&, binding: i64, callee: i64) {
    if binding >= owner || call.right < 0 { return; }
    let factory = indexed_callable_factory(checker, source, binding);
    if factory < 0 { return; }
    let rebuild, preserve = rebuilt_callable(checker, source, factory);
    if !rebuild { return; }
    let expressions = checker.expressions;
    let nodes = checker.type_members;
    let at = expressions[ungroup(expressions, checker.declarations[binding].initializer)].type_start;
    let target = local_record_declaration(checker, source, Span { start: at, end: at + 1 }, binding);
    if target < 0 { return; }
    let config .= checker.declarations[target];
    if !config.alias || config.generic_count != 0 || config.type_start + 2 > config.type_end { return; }
    var possible: u8 = 0;
    if preserve && checker.strict_null_checks && !call.optional {
        let slot = saved_flow_slot(checker, source, checker.declarations[owner], expressions, callee);
        possible = if slot < 0 { TYPE_NULLISH }
                   else { narrow_nullish_type(checker, source, owner, flow_at(checker, slot, callee).value, TYPE_NULLISH) };
    }
    let key = object_member_name(source, nodes[at+2].token);
    // Resolve the union in declaration order before combining signatures.
    var interfaces: i64[>..<] = [];
    for i in config.type_start..config.type_end {
        if nodes[i].kind != TypeSyntaxKind.Name || nodes[i].keyof || nodes[i].intersection ||
           nodes[i].end != i + 1 { return; }
        let shape = local_record_declaration(checker, source, Span { start: i, end: i+1 }, target);
        if shape < 0 { return; }
        interfaces.push(shape);
    }
    sort(interfaces) { a, b => a < b }
    var parameters: i64[>..<] = [];
    var nullish: u8 = 0;
    var expected = Diagnostics {};
    for shape in interfaces {
        let origin, mask = indexed_union_parameter(checker, source, shape, key);
        if origin < 0 { return; }
        nullish |= mask & possible;
        var duplicate = false;
        for item in parameters { if item == origin { duplicate = true; break; } }
        if duplicate { continue; }
        if parameters.len > 0 { expected.text.append(" & "); }
        if !append_default_class(checker, source, origin, expected) { return; }
        parameters.push(origin);
    }
    if nullish != 0 {
        seek_diagnostic(checker, source, expressions[callee].token.start);
        report_nullish_invocation(checker.diagnostics, path, checker.position, nullish);
        checker.failed = true;
    }
    if expressions[call.right].left < 0 { return; }
    let value = ungroup(expressions, expressions[call.right].left);
    let input = module_value_reference(checker, source, expressions, owner, value);
    if input < 0 || !checker.declarations[input].ambient ||
       !unrefined_object_receiver(checker, source, checker.declarations, expressions, owner, value) { return; }
    let actual .= checker.declarations[input];
    let instance, args = class_annotation_origin(checker, source, actual.type_start, actual.type_end);
    var supplied = Diagnostics {};
    if !assignment_class_label(checker, source, instance, args, supplied) { return; }
    for required in parameters {
        let comparison = compare_class_fields(checker, source, instance, required);
        if comparison.count == 0 { continue; }
        var member = Diagnostics {};
        if !append_default_class(checker, source, required, member) { return; }
        let nested = parameters.len > 1;
        if nested {
            report_assignment_difference(checker, source, path, expressions[value].token.start, supplied.text, expected.text, true);
        } else {
            seek_diagnostic(checker, source, expressions[value].token.start);
            checker.failed = true;
        }
        let count = min(comparison.count, comparison.missing.len);
        report_missing_required_properties(checker.diagnostics, path, checker.position, supplied.text, member.text,
                                           source, comparison.missing[..count], comparison.count - count, nested);
        return;
    }
}

fn rest_tuple_parameters(checker: Checker&, source: const u8[:], start: i64, end: i64, types: u8[>..<]&) -> bool {
    let signature = callable_annotation(checker, source, start, end);
    let nodes = checker.type_members;
    let first = signature.parameters.start;
    let last = signature.parameters.end;
    if signature.generic_count != 0 || first + 2 >= last || !nodes[first].rest || nodes[first].end != last ||
       nodes[first+1].kind != TypeSyntaxKind.Tuple || nodes[first+1].base_end != last { return false; }
    var at = first + 2;
    while at < last {
        let item .= nodes[at];
        if item.optional || item.rest || item.end <= at + 1 || item.end > last { return false; }
        let input = callback_parameter_types(checker, source, at + 1, item.end);
        if input == TYPE_UNKNOWN || (input & (TYPE_VOID | TYPE_NEVER | TYPE_NULLISH)) != 0 { return false; }
        types.push(input);
        at = item.end;
    }
    return true;
}

// Each argument must be accepted by every signature in the union. For
// equal-length fixed tuples this is the intersection at each position.
fn check_rest_intersection(checker: Checker&, source: const u8[:], path: const u8[:], call: const Expression&,
                          left: const u8[:], right: const u8[:]) {
    if left.len != right.len || left.len == 0 { return; }
    let expressions = checker.expressions;
    // Identical signatures retain the tuple's required count. Combining
    // distinct rest signatures leaves no fixed leading parameters.
    var minimum = left.len;
    for i in left.len {
        if left[i] != right[i] { minimum = 0; break; }
    }
    if call.alternate < minimum || call.alternate > left.len {
        let at = if call.alternate < left.len { call.left } else { pipeline_argument(expressions, call, left.len as i32) };
        seek_diagnostic(checker, source, expression_start(expressions, at));
        report_argument_count(checker.diagnostics, path, checker.position, minimum, left.len, call.alternate);
        checker.failed = true;
        return;
    }
    var argument = call.right;
    for i in call.alternate {
        if argument < 0 || expressions[argument].left < 0 { return; }
        let value = ungroup(expressions, expressions[argument].left);
        let input .= expressions[value];
        let common = left[i] & right[i];
        let expected = if common == 0 { TYPE_NEVER } else { common };
        var actual = Diagnostics {};
        if input.kind == ExpressionKind.Array {
            let elements = if input.left < 0 { TYPE_NEVER } else { frozen_array_elements(source, expressions, value) };
            if elements == TYPE_UNKNOWN { return; }
            let group = (elements & (elements - 1)) != 0;
            if group { actual.text.push('('); }
            append_type(actual, elements);
            if group { actual.text.push(')'); }
            actual.text.append("[]");
        } else if input.kind == ExpressionKind.Leaf {
            let types = if spells(source, input.token, "undefined") { TYPE_UNDEFINED } else { literal_type(source, input.token) };
            if types == TYPE_UNKNOWN { return; }
            if assignable(types, expected, checker.strict_null_checks) {
                argument = expressions[argument].right;
                continue;
            }
            if expected != TYPE_NEVER || (types & TYPE_NULLISH) != 0 { append_type(actual, types); }
            else if !assignment_literal_text(source, input.token, actual) { return; }
        } else { return; }
        var target = Diagnostics {};
        append_type(target, expected);
        report_assignment_difference(checker, source, path, expression_start(expressions, value), actual.text, target.text, true);
        return;
    }
}

fn inferred_rest_parameters(checker: Checker&, source: const u8[:], outer: const Expression&, factory: i64,
                           position: i32, types: u8[>..<]&) -> bool {
    let decl .= checker.declarations[factory];
    let formal .= checker.parameters[decl.parameter_start + position];
    let signature = callable_annotation(checker, source, formal.type_start, formal.type_end);
    let at = signature.parameters.start;
    let nodes = checker.type_members;
    if signature.generic_count != 0 || at + 2 != signature.parameters.end || !nodes[at].rest ||
       type_parameter_index(source, nodes, Span { start: decl.generic_start, end: decl.generic_end },
                            Span { start: at + 1, end: at + 2 }) != position { return false; }
    let arrow .= checker.expressions[pipeline_argument(checker.expressions, outer, position)];
    if arrow.kind != ExpressionKind.Arrow || arrow.generic_start < arrow.generic_end { return false; }
    var index = arrow.right;
    while index >= 0 {
        let item .= checker.expressions[index];
        if item.rest || item.optional || item.left < 0 || item.left >= item.alternate { return false; }
        let input = callback_parameter_types(checker, source, item.left, item.alternate);
        if input == TYPE_UNKNOWN || (input & (TYPE_VOID | TYPE_NEVER | TYPE_NULLISH)) != 0 { return false; }
        types.push(input);
        index = item.right;
    }
    return true;
}

// A callback accepting typeof a | typeof b sees the tuples inferred from
// the corresponding rest parameters at the enclosing call site.
fn check_inferred_rest_union(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                            call: const Expression&, callee: i64) {
    let context .= checker.declarations[owner];
    let frame .= checker.arrow_scopes[checker.arrow_scopes.len-1];
    if frame.owner != owner || frame.first_parameter < 0 || !context.executable_statement || context.body < 0 ||
       checker.statements[context.body].kind != StatementKind.Expression { return; }
    let expressions = checker.expressions;
    let input .= expressions[frame.first_parameter];
    if input.kind != ExpressionKind.ArrowParameter || input.right >= 0 || input.binding >= 0 || input.left != input.alternate ||
       !spells(source, expressions[callee].token, object_member_name(source, input.token)) || local_reference(checker, callee) >= 0 {
        return;
    }
    let root = checker.statements[context.body].expression;
    if root < 0 { return; }
    let outer .= expressions[ungroup(expressions, root)];
    if outer.kind != ExpressionKind.Call || outer.construct || outer.alternate != 3 || outer.spread_arguments ||
       outer.type_arguments != 0 || pipeline_argument(expressions, outer, 2) != frame.expression { return; }
    let factory = module_value_reference(checker, source, expressions, owner, outer.left);
    if factory < 0 { return; }
    let decl .= checker.declarations[factory];
    if !decl.function_declaration || decl.generic_count != 2 || decl.parameter_start + 3 != decl.parameter_end { return; }
    let callback .= checker.parameters[decl.parameter_start+2];
    let signature = callable_annotation(checker, source, callback.type_start, callback.type_end);
    let at = signature.parameters.start;
    let nodes = checker.type_members;
    if at + 3 != signature.parameters.end || nodes[at].end != at + 3 || nodes[at].rest { return; }
    for i in 2 {
        let query .= nodes[at+1+i];
        if query.kind != TypeSyntaxKind.Query || query.keyof || query.intersection || query.end != at+2+i ||
           !spells(source, query.token, object_member_name(source, checker.parameters[decl.parameter_start+i].name)) { return; }
    }
    var left: u8[>..<] = [];
    var right: u8[>..<] = [];
    if inferred_rest_parameters(checker, source, outer, factory, 0, left) &&
       inferred_rest_parameters(checker, source, outer, factory, 1, right) {
        check_rest_intersection(checker, source, path, call, left[..], right[..]);
    }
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
    if constant && !call.spread_arguments && call.type_arguments == 0 && checker.type_members[middle].end == binding.type_end {
        var left: u8[>..<] = [];
        var right: u8[>..<] = [];
        if rest_tuple_parameters(checker, source, binding.type_start, middle, left) &&
           rest_tuple_parameters(checker, source, middle, binding.type_end, right) {
            check_rest_intersection(checker, source, path, call, left[..], right[..]);
            return;
        }
    }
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
