fn signature_atom(checker: Checker&, span: Span) -> bool {
    if span.start < 0 || span.start + 1 != span.end { return false; }
    let syntax .= checker.type_members[span.start];
    return syntax.kind == TypeSyntaxKind.Name && syntax.base_end == span.end && !syntax.keyof;
}

fn append_signature_atom(checker: Checker&, source: const u8[:], span: Span, display: Diagnostics&) -> bool {
    if !signature_atom(checker, span) { return false; }
    let token = checker.type_members[span.start].token;
    if token.kind == TokenKind.String { return append_jsx_string_literal(source, token, display); }
    append_token(source, token, display.text);
    return true;
}

fn append_signature_generics(checker: Checker&, source: const u8[:], generics: Span, display: Diagnostics&,
                             last_constraint: const u8[:] = "") -> bool {
    let nodes = checker.type_members;
    var at = generics.start;
    while at < generics.end {
        let item .= nodes[at];
        if item.kind != TypeSyntaxKind.TypeParameter || item.base_end != item.end { return false; }
        display.text.append(if at == generics.start { "<" } else { ", " });
        if item.const_parameter { display.text.append("const "); }
        append_token(source, item.token, display.text);
        if at + 1 < item.base_end {
            display.text.append(" extends ");
            if item.end == generics.end && last_constraint.len > 0 { display.text.append(last_constraint); }
            else if at + 2 == item.base_end && spells(source, nodes[at + 1].token, "any") { display.text.append("unknown"); }
            else if !append_signature_atom(checker, source, Span { start: at + 1, end: item.base_end }, display) { return false; }
        }
        at = item.end;
    }
    if generics.start < generics.end { display.text.push('>'); }
    return true;
}

struct SignatureScope {
    bindings: const TypeViewBinding[:] = [],
    outer: Span = Span { start: 0, end: 0 },
    uninferred: Span = Span { start: 0, end: 0 },
    callback_generic: i64 = -1,
    callback_inference: i64 = -1,
    callback_names: bool = false,
}

// A local namespace member prints its declaration name. An unresolved
// reference still contributes the full path to the callback signature.
fn append_callback_qualified_name(checker: Checker&, source: const u8[:], span: Span, display: Diagnostics&) -> bool {
    let nodes = checker.type_members;
    if span.start + 1 >= span.end { return false; }
    let root .= nodes[span.start];
    if root.kind != TypeSyntaxKind.Qualified || root.keyof || root.base_end != span.end ||
       root.end != span.end || root.arguments != 0 { return false; }
    for i in span.start + 1..span.end {
        if nodes[i].kind != TypeSyntaxKind.QueryProperty { return false; }
    }
    let local = local_qualified_member(checker, source, nodes, root.token, span.start + 1, span.end, true);
    if local >= 0 {
        let declaration .= checker.declarations[local];
        if declaration.alias && !declaration.interface_type && declaration.type_start + 1 == declaration.type_end &&
           signature_atom(checker, Span { start: declaration.type_start, end: declaration.type_end }) &&
           primitive_type(source, nodes[declaration.type_start].token) != TYPE_UNKNOWN {
            append_token(source, nodes[declaration.type_start].token, display.text);
        } else { append_token(source, declaration.name, display.text); }
    } else {
        for i in span.start..span.end {
            if i != span.start { display.text.push('.'); }
            append_token(source, nodes[i].token, display.text);
        }
    }
    return true;
}

// Signature parameters shadow interface parameters. Keep the declaration
// index so equal spellings in different scopes do not establish identity.
fn signature_binding(checker: Checker&, source: const u8[:], signature: CallableAnnotation,
                     index: i64, scope: SignatureScope) -> i64 {
    let nodes = checker.type_members;
    let token = nodes[index].token;
    let name = source[token.start..token.end];
    let local = find_type_parameter(nodes, source, name, signature.generics.start, signature.generics.end);
    if local >= 0 { return local; }
    for binding in scope.bindings[scope.outer.start..scope.outer.end] {
        if spells(source, binding.name, name) {
            if binding.value.generic >= 0 || signature_atom(checker, binding.value.syntax) { return binding.value.syntax.start; }
            return -1;
        }
    }
    return index;
}

fn append_bound_atom(checker: Checker&, source: const u8[:], index: i64, display: Diagnostics&) -> bool {
    if index < 0 { return false; }
    if checker.type_members[index].kind == TypeSyntaxKind.TypeParameter {
        append_token(source, checker.type_members[index].token, display.text);
        return true;
    }
    return append_signature_atom(checker, source, Span { start: index, end: index + 1 }, display);
}

fn append_generic_record(checker: Checker&, source: const u8[:], signature: CallableAnnotation, parameter: i64,
                         display: Diagnostics&, inferred: const i64[:] = [],
                         scope: SignatureScope = SignatureScope {}) -> bool {
    let nodes = checker.type_members;
    let param .= nodes[parameter];
    if param.optional || param.rest || parameter + 1 >= param.end { return false; }
    let object .= nodes[parameter + 1];
    if object.kind != TypeSyntaxKind.Object || object.base_end != param.end || object.keyof { return false; }
    display.text.push('{');
    var at = parameter + 2;
    while at < param.end {
        let field .= nodes[at];
        if field.kind != TypeSyntaxKind.ObjectProperty || field.optional || field.token.kind != TokenKind.Identifier ||
           !signature_atom(checker, Span { start: at + 1, end: field.end }) { return false; }
        let variable = signature_binding(checker, source, signature, at + 1, scope);
        if variable < 0 || nodes[variable].kind != TypeSyntaxKind.TypeParameter { return false; }
        display.text.append(if field.readonly_property { " readonly " } else { " " });
        append_token(source, field.token, display.text);
        display.text.append(": ");
        let bound = if inferred.len > 0 { inferred[variable - signature.generics.start] } else { variable };
        if !append_bound_atom(checker, source, bound, display) { return false; }
        display.text.push(';');
        at = field.end;
    }
    display.text.append(" }");
    return true;
}

recursive fn append_simple_signature(checker: Checker&, source: const u8[:], signature: CallableAnnotation,
                                     display: Diagnostics&, declaration: bool = false, allow_rest: bool = false,
                                     scope: SignatureScope = SignatureScope {}, records: bool = false,
                                     nested: bool = false, explicit_optional: bool = false,
                                     reference_result: bool = false) -> i64, i64 {
    let nodes = checker.type_members;
    var required = 0;
    var count = 0;
    var index = signature.parameters.start;
    if !append_signature_generics(checker, source, signature.generics, display) { return -1, -1; }
    display.text.push('(');
    while index < signature.parameters.end {
        let param .= nodes[index];
        if param.token.kind != TokenKind.Identifier || spells(source, param.token, "this") { return -1, -1; }
        if param.rest && (!allow_rest || param.end != signature.parameters.end || param.end != index + 3 ||
           nodes[index + 2].kind != TypeSyntaxKind.ArraySuffix) { return -1, -1; }
        if count > 0 { display.text.append(", "); }
        if param.rest { display.text.append("..."); }
        append_token(source, param.token, display.text);
        if param.optional { display.text.push('?'); } else if !param.rest { required = count + 1; }
        display.text.append(": ");
        if records {
            if !append_generic_record(checker, source, signature, index, display, [], scope) { return -1, -1; }
            count += 1;
            index = param.end;
            continue;
        }
        let end = if param.rest { param.end - 1 } else { param.end };
        let atom = Span { start: index + 1, end: end };
        if scope.callback_names && !param.rest && !param.optional &&
           append_callback_qualified_name(checker, source, atom, display) {
            count += 1;
            index = param.end;
            continue;
        }
        if nested && !param.optional && !param.rest && atom.start < atom.end &&
           nodes[atom.start].kind == TypeSyntaxKind.Function {
            let callback = callable_annotation(checker, source, atom.start, atom.end);
            if callback.returns.start >= callback.returns.end { return -1, -1; }
            let _, size = append_simple_signature(checker, source, callback, display, false, true, scope);
            if size < 0 { return -1, -1; }
            count += 1;
            index = param.end;
            continue;
        }
        if !signature_atom(checker, atom) { return -1, -1; }
        var bound = signature_binding(checker, source, signature, atom.start, scope);
        let substituted = scope.callback_generic >= 0 &&
            spells(source, nodes[scope.callback_generic].token, object_member_name(source, nodes[atom.start].token));
        if substituted {
            if scope.callback_inference < 0 {
                display.text.append("any");
                count += 1;
                index = param.end;
                continue;
            }
            bound = scope.callback_inference;
        }
        if type_parameter_index(source, nodes, scope.uninferred, atom) >= 0 {
            let formal .= nodes[scope.uninferred.start];
            if formal.base_end != formal.end { return -1, -1; }
            if formal.end == scope.uninferred.start + 1 {
                display.text.append("unknown");
                count += 1;
                index = param.end;
                continue;
            }
            if formal.end != scope.uninferred.start + 2 { return -1, -1; }
            bound = scope.uninferred.start + 1;
        }
        if !append_bound_atom(checker, source, bound, display) { return -1, -1; }
        if param.rest { display.text.append("[]"); }
        let types = annotation_member_type(source, nodes[bound].token);
        if param.optional && !param.initialized && checker.strict_null_checks &&
           (substituted || nodes[bound].kind == TypeSyntaxKind.TypeParameter || types != TYPE_UNKNOWN ||
            (explicit_optional && !spells(source, nodes[bound].token, "any") &&
             !spells(source, nodes[bound].token, "unknown"))) && types != TYPE_UNDEFINED {
            display.text.append(" | undefined");
        }
        count += 1;
        index = param.end;
    }
    display.text.append(if declaration { "): " } else { ") => " });
    if records || reference_result {
        let result = TypeView { syntax: signature.returns, owner: -1 };
        if !append_assignment_reference(checker, source, result, display) { return -1, -1; }
        return required, count;
    }
    if signature.returns.start + 1 == signature.returns.end && nodes[signature.returns.start].kind == TypeSyntaxKind.ImplicitAny {
        display.text.append("any");
        return required, count;
    }
    if signature.returns.start < signature.returns.end && nodes[signature.returns.start].kind == TypeSyntaxKind.Object {
        let record = annotated_record(checker, source, -1, signature.returns.start, signature.returns.end);
        if record.site < 0 || !append_assignment_record(checker, source, record, display) { return -1, -1; }
        return required, count;
    }
    if nested && signature.returns.start < signature.returns.end && nodes[signature.returns.start].kind == TypeSyntaxKind.Function {
        let callback = callable_annotation(checker, source, signature.returns.start, signature.returns.end);
        if callback.returns.start >= callback.returns.end { return -1, -1; }
        let _, size = append_simple_signature(checker, source, callback, display, false, true, scope);
        if size < 0 { return -1, -1; }
        return required, count;
    }
    if !signature_atom(checker, signature.returns) { return -1, -1; }
    let result = signature_binding(checker, source, signature, signature.returns.start, scope);
    if !append_bound_atom(checker, source, result, display) { return -1, -1; }
    return required, count;
}

fn append_signature_mismatch(checker: Checker&, source: const u8[:], a: Span, b: Span,
                             optional_left: bool, optional_right: bool, detail: Diagnostics&, member: bool) {
    let l = checker.type_members[a.start].token;
    let r = checker.type_members[b.start].token;
    let left = annotation_member_type(source, l);
    let right = annotation_member_type(source, r);
    let missing = member && !optional_right && right != TYPE_UNDEFINED && right != TYPE_VOID;
    let union_left = !member && optional_left && left != TYPE_UNDEFINED;
    let union_right = optional_right && right != TYPE_UNDEFINED &&
                      (union_left || (left & (TYPE_NULLISH | TYPE_VOID)) != 0 || right == TYPE_NULL || spells(source, r, "boolean"));
    // Narrow a nullable target when the failing constituent cannot be null.
    // For broad primitive targets, TypeScript displays widened source literals.
    let widen = !union_right && (right & TYPE_NULLISH) == 0 && primitive_type(source, r) != TYPE_UNKNOWN;
    detail.text.append("Type '");
    if missing { detail.text.append("undefined"); }
    else if widen && literal_type(source, l) != TYPE_UNKNOWN { append_type(detail, left); }
    else if member && spells(source, l, "boolean") && !widen {
        detail.text.append(if spells(source, r, "false") { "true" } else { "false" });
    } else { append_signature_atom(checker, source, a, detail); }
    if union_left { detail.text.append(" | undefined"); }
    detail.text.append("' is not assignable to type '");
    append_signature_atom(checker, source, b, detail);
    if union_right { detail.text.append(" | undefined"); }
    detail.text.append("'.\n");
}

// Function properties consume their parameter types contravariantly
// under strictFunctionTypes. Method declarations remain bivariant.
fn check_output_parameter(checker: Checker&, source: const u8[:], path: const u8[:], declaration: const Declaration&) {
    let nodes = checker.type_members;
    if !checker.strict_function_types || declaration.generic_count != 1 ||
       !nodes[declaration.generic_start].covariant || declaration.type_start >= declaration.type_end { return; }
    let open = scan(source, declaration.name.end);
    let modifier = scan(source, open.end);
    if !spells(source, open, "<") || !spells(source, modifier, "out") { return; }
    var fields = declaration_type_shape(nodes, declaration);
    if !declaration.interface_type {
        if nodes[fields.start].kind != TypeSyntaxKind.Object || nodes[fields.start].base_end != fields.end { return; }
        fields.start += 1;
    }
    let parameter = object_member_name(source, nodes[declaration.generic_start].token);
    var at = fields.start;
    while at < fields.end {
        let field .= nodes[at];
        let start = at + 1;
        at = field.end;
        if field.kind != TypeSyntaxKind.ObjectProperty || field.optional || field.token.kind != TokenKind.Identifier ||
           !scan_spells(source, field.token.end, ":") || start >= at || nodes[start].kind != TypeSyntaxKind.Function { continue; }
        let signature = callable_annotation(checker, source, start, at);
        let arg = signature.parameters.start;
        if signature.generic_count != 0 || arg + 2 != signature.parameters.end || nodes[arg].rest || nodes[arg].optional ||
           nodes[arg].token.kind != TokenKind.Identifier || spells(source, nodes[arg].token, "this") ||
           !signature_atom(checker, Span { start: arg + 1, end: arg + 2 }) ||
           !spells(source, nodes[arg+1].token, parameter) || !signature_atom(checker, signature.returns) { continue; }
        let result = nodes[signature.returns.start].token;
        if primitive_type(source, result) == TYPE_UNKNOWN { continue; }
        let name = object_member_name(source, declaration.name);
        let input = object_member_name(source, nodes[arg].token);
        seek_diagnostic(checker, source, modifier.start);
        let message = checker.diagnostics;
        append_diagnostic_position(message, path, checker.position);
        message.text.append("TS2636: Type '");
        message.text.append(name);
        message.text.append("<sub-");
        message.text.append(parameter);
        message.text.append(">' is not assignable to type '");
        message.text.append(name);
        message.text.append("<super-");
        message.text.append(parameter);
        message.text.append(">' as implied by variance annotation.\n  Types of property '");
        append_token(source, field.token, message.text);
        message.text.append("' are incompatible.\n    Type '(");
        message.text.append(input);
        message.text.append(": sub-");
        message.text.append(parameter);
        message.text.append(") => ");
        append_token(source, result, message.text);
        message.text.append("' is not assignable to type '(");
        message.text.append(input);
        message.text.append(": super-");
        message.text.append(parameter);
        message.text.append(") => ");
        append_token(source, result, message.text);
        message.text.append("'.\n    ");
        append_parameter_conflict(source, nodes[arg].token, nodes[arg].token, message);
        message.text.append("        Type 'super-");
        message.text.append(parameter);
        message.text.append("' is not assignable to type 'sub-");
        message.text.append(parameter);
        message.text.append("'.\n");
        checker.failed = true;
        return;
    }
}

fn append_parameter_conflict(source: const u8[:], supplied: Token, expected: Token, detail: Diagnostics&) {
    detail.text.append("  Types of parameters '");
    append_token(source, supplied, detail.text);
    detail.text.append("' and '");
    append_token(source, expected, detail.text);
    detail.text.append("' are incompatible.\n");
}

// Compare the value passed at one argument position. A rest parameter
// consumes one array dimension, so ...xs: number[][] accepts number[] here.
fn parameter_element(checker: Checker&, source: const u8[:], param: const Parameter&) -> AssignmentField, bool {
    if param.binding >= 0 || param.default_value >= 0 || param.type_start >= param.type_end ||
       spells(source, param.name, "this") { return AssignmentField {}, false; }
    let node .= checker.type_members[param.type_start];
    if node.kind != TypeSyntaxKind.Name || node.keyof || node.readonly_start >= 0 || node.end != param.type_end {
        return AssignmentField {}, false;
    }
    let kind = primitive_type(source, node.token);
    if kind != TYPE_STRING && kind != TYPE_NUMBER && kind != TYPE_BOOLEAN && !spells(source, node.token, "any") {
        return AssignmentField {}, false;
    }
    for i in node.base_end..node.end {
        if checker.type_members[i].kind != TypeSyntaxKind.ArraySuffix { return AssignmentField {}, false; }
    }
    let depth = node.end - node.base_end - (if param.rest { 1 } else { 0 });
    return AssignmentField { types: kind, array: depth == 1 }, depth == 0 || depth == 1;
}

fn declared_parameter_difference(checker: Checker&, source: const u8[:], supplied: const Declaration&,
                                  expected: const Declaration&, detail: Diagnostics&) -> bool {
    let count = expected.parameter_end - expected.parameter_start;
    let minimum = minimum_callback_arguments(checker, source, supplied);
    if count < minimum && (count == 0 || !checker.parameters[expected.parameter_end - 1].rest) {
        detail.text.append("  Target signature provides too few arguments. Expected ");
        format(detail.text, minimum);
        detail.text.append(" or more, but got ");
        format(detail.text, count);
        detail.text.append(".\n");
        return true;
    }
    var left = supplied.parameter_start;
    var right = expected.parameter_start;
    while left < supplied.parameter_end && right < expected.parameter_end {
        let a .= checker.parameters[left];
        let b .= checker.parameters[right];
        let input, known_input = parameter_element(checker, source, b);
        let output, known_output = parameter_element(checker, source, a);
        if !known_input || !known_output || a.optional { return false; }
        let any_input = input.types == TYPE_UNKNOWN;
        let any_output = output.types == TYPE_UNKNOWN;
        let nullable = b.optional && checker.strict_null_checks;
        let compatible = (any_input && !input.array) || (any_output && !output.array) ||
                         (input.array == output.array && (any_input || any_output || input.types == output.types));
        if !compatible || (nullable && checker.strict_function_types && !(any_input && !input.array) &&
                            !(any_output && !output.array)) {
            append_parameter_conflict(source, a.name, b.name, detail);
            detail.text.append("    Type '");
            append_assignment_field(detail, input);
            if nullable { detail.text.append(" | undefined"); }
            detail.text.append("' is not assignable to type '");
            append_assignment_field(detail, output);
            detail.text.append("'.\n");
            if nullable || (input.array && output.array) {
                detail.text.append("      Type '");
                if nullable { detail.text.append("undefined"); } else { append_type(detail, input.types); }
                detail.text.append("' is not assignable to type '");
                if nullable { append_assignment_field(detail, output); } else { append_type(detail, output.types); }
                detail.text.append("'.\n");
            }
            return true;
        }
        if a.rest && b.rest { break; }
        if !a.rest { left += 1; }
        if !b.rest { right += 1; }
    }
    return false;
}

fn generic_function_initializer(checker: Checker&, source: const u8[:], owner: i64, input: i64) -> i64 {
    let expressions = checker.expressions;
    let binding = module_value_reference(checker, source, expressions, owner, input);
    if binding < 0 { return -1; }
    let variable .= checker.declarations[binding];
    if variable.binding_leaf || variable.initializer < 0 || variable.type_start != variable.type_end ||
       variable.name.start >= expressions[ungroup(expressions, input)].token.start { return -1; }
    let index = ungroup(expressions, variable.initializer);
    let function .= expressions[index];
    if function.kind != ExpressionKind.Arrow || function.generic_start >= function.generic_end ||
       function.async_function || function.generator { return -1; }
    return index;
}

// With corresponding input types, each argument infers the target's type
// parameter. The source constraint must then accept that parameter.
fn constrained_input(checker: Checker&, source: const u8[:], target: const Expression&,
                     supplied: const Expression&) -> i64, i64, i64, i64 {
    let nodes = checker.type_members;
    var left = target.generic_start;
    var right = supplied.generic_start;
    while left < target.generic_end && right < supplied.generic_end {
        let a .= nodes[left];
        let b .= nodes[right];
        let name = source[a.token.start..a.token.end];
        if a.kind != TypeSyntaxKind.TypeParameter || b.kind != TypeSyntaxKind.TypeParameter ||
           a.base_end != a.end || b.base_end != b.end || a.const_parameter || b.const_parameter ||
           !spells(source, b.token, name) { break; }
        var x = target.right;
        var y = supplied.right;
        var first = -1;
        var second = -1;
        while x >= 0 && y >= 0 {
            let p .= checker.expressions[x];
            let q .= checker.expressions[y];
            if !signature_atom(checker, Span { start: p.left, end: p.alternate }) ||
               !signature_atom(checker, Span { start: q.left, end: q.alternate }) { return -1, -1, -1, -1; }
            let token = nodes[p.left].token;
            if !spells(source, nodes[q.left].token, source[token.start..token.end]) { return -1, -1, -1, -1; }
            if first < 0 && spells(source, token, name) { first = x; second = y; }
            x = p.right;
            y = q.right;
        }
        if x >= 0 || y >= 0 || first < 0 { break; }
        if a.end == target.generic_end && b.end == supplied.generic_end && right + 1 < b.end {
            return left, right, first, second;
        }
        if a.end != left + 1 || b.end != right + 1 { break; }
        left = a.end;
        right = b.end;
    }
    return -1, -1, -1, -1;
}

fn append_input_constraint(checker: Checker&, source: const u8[:], parameter: i64, display: Diagnostics&) -> bool {
    let nodes = checker.type_members;
    let end = nodes[parameter].end;
    let start = parameter + 1;
    if start == end { return true; }
    if signature_atom(checker, Span { start: start, end: end }) {
        append_token(source, nodes[start].token, display.text);
        return true;
    }
    if nodes[start].kind != TypeSyntaxKind.Object || nodes[start].base_end != end || start + 1 == end { return false; }
    var at = start + 1;
    display.text.push('{');
    while at < end {
        let field .= nodes[at];
        if field.kind != TypeSyntaxKind.ObjectProperty || field.optional || field.readonly_property ||
           field.token.kind != TokenKind.Identifier || !signature_atom(checker, Span { start: at + 1, end: field.end }) {
            return false;
        }
        display.text.push(' ');
        append_token(source, field.token, display.text);
        display.text.append(": ");
        append_token(source, nodes[at + 1].token, display.text);
        display.text.push(';');
        at = field.end;
    }
    display.text.append(" }");
    return true;
}

// The callback consumes its input and is itself consumed by the outer
// function. Compare the input covariantly, even for an optional callback.
fn append_callback_input(checker: Checker&, source: const u8[:], item: const Expression&,
                         generic: Token, display: Diagnostics&) -> i64, u8 {
    if item.rest || item.binding >= 0 || item.default_value >= 0 || item.left >= item.alternate ||
       spells(source, item.token, "this") { return -1, TYPE_UNKNOWN; }
    let cb = callable_annotation(checker, source, item.left, item.alternate);
    let nodes = checker.type_members;
    let index = cb.parameters.start;
    if cb.generic_count != 0 || index + 1 >= cb.parameters.end || nodes[index].end != cb.parameters.end ||
       nodes[index].rest || nodes[index].optional || spells(source, nodes[index].token, "this") ||
       !signature_atom(checker, cb.returns) ||
       !spells(source, nodes[cb.returns.start].token, source[generic.start..generic.end]) { return -1, TYPE_UNKNOWN; }
    append_token(source, item.token, display.text);
    display.text.append(if item.optional { "?: (" } else { ": (" });
    append_token(source, nodes[index].token, display.text);
    display.text.append(": ");
    var types = TYPE_UNKNOWN;
    for at in index + 1..cb.parameters.end {
        let part .= nodes[at];
        if part.intersection || !signature_atom(checker, Span { start: at, end: at + 1 }) { return -1, TYPE_UNKNOWN; }
        let primitive = primitive_type(source, part.token);
        if primitive == TYPE_UNKNOWN {
            if cb.parameters.end != index + 2 || (!spells(source, part.token, "any") &&
               !spells(source, part.token, "unknown")) { return -1, TYPE_UNKNOWN; }
            append_token(source, part.token, display.text);
        } else if (primitive & (TYPE_VOID | TYPE_NULLISH | TYPE_NEVER)) != 0 { return -1, TYPE_UNKNOWN; }
        types |= primitive;
    }
    if types != TYPE_UNKNOWN { append_type(display, types); }
    display.text.append(") => ");
    append_token(source, generic, display.text);
    return index, types;
}

fn append_callback_result(checker: Checker&, source: const u8[:], arrow: const Expression&,
                          generic: Token, display: Diagnostics&) -> bool {
    let nodes = checker.type_members;
    let at = arrow.type_start;
    if at >= arrow.type_end { return false; }
    display.text.append(") => ");
    if at + 2 == arrow.type_end && nodes[at].kind == TypeSyntaxKind.Generic &&
       nodes[at].base_end == arrow.type_end && !nodes[at].keyof &&
       spells(source, nodes[at + 1].token, source[generic.start..generic.end]) {
        append_token(source, nodes[at].token, display.text);
        display.text.push('<');
        append_token(source, generic, display.text);
        display.text.push('>');
        return true;
    }
    return append_signature_atom(checker, source, Span { start: at, end: arrow.type_end }, display);
}

fn check_callback_inputs(checker: Checker&, source: const u8[:], path: const u8[:], offset: i64,
                         target: const Expression&, supplied: const Expression&) -> bool {
    let nodes = checker.type_members;
    if target.generic_start + 1 != target.generic_end || supplied.generic_start + 1 != supplied.generic_end ||
       target.right < 0 || supplied.right < 0 { return false; }
    let generic = nodes[target.generic_start].token;
    let name = source[generic.start..generic.end];
    if !spells(source, nodes[supplied.generic_start].token, name) { return false; }
    var expected = Diagnostics {};
    var actual = Diagnostics {};
    if !append_signature_generics(checker, source, Span { start: target.generic_start, end: target.generic_end }, expected) ||
       !append_signature_generics(checker, source, Span { start: supplied.generic_start, end: supplied.generic_end }, actual) {
        return false;
    }
    var x = target.right;
    var y = supplied.right;
    var detail = Diagnostics {};
    while x >= 0 && y >= 0 {
        let a .= checker.expressions[x];
        let b .= checker.expressions[y];
        if a.optional != b.optional { return false; }
        expected.text.append(if x == target.right { "(" } else { ", " });
        actual.text.append(if y == supplied.right { "(" } else { ", " });
        let i, to = append_callback_input(checker, source, a, generic, expected);
        let j, from = append_callback_input(checker, source, b, generic, actual);
        if i < 0 || j < 0 { return false; }
        if detail.text.len == 0 && to != TYPE_UNKNOWN &&
           (if from == TYPE_UNKNOWN { spells(source, nodes[j + 1].token, "unknown") } else { !assignable(from, to) }) {
            append_parameter_conflict(source, b.token, a.token, detail);
            detail.text.append("  ");
            append_parameter_conflict(source, nodes[i].token, nodes[j].token, detail);
            detail.text.append("      Type '");
            if from == TYPE_UNKNOWN { detail.text.append("unknown"); } else { append_type(detail, from); }
            detail.text.append("' is not assignable to type '");
            append_type(detail, to);
            detail.text.append("'.\n");
            if from != TYPE_UNKNOWN { append_union_mismatch(detail, from, to, false, "", "      "); }
        }
        x = a.right;
        y = b.right;
    }
    if x >= 0 || y >= 0 || detail.text.len == 0 { return false; }
    if !append_callback_result(checker, source, target, generic, expected) ||
       !append_callback_result(checker, source, supplied, generic, actual) { return false; }
    report_assignment_difference(checker, source, path, offset, actual.text, expected.text, false);
    checker.diagnostics.text.append(detail.text);
    return true;
}

fn check_generic_function_write(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                                target: i64, value: i64) -> bool {
    let expressions = checker.expressions;
    let lhs = generic_function_initializer(checker, source, owner, target);
    if lhs < 0 { return false; }
    let rhs = generic_function_initializer(checker, source, owner, value);
    if rhs < 0 || lhs == rhs { return false; }
    let left, right, x, y = constrained_input(checker, source, expressions[lhs], expressions[rhs]);
    if left < 0 {
        return check_callback_inputs(checker, source, path, expressions[target].token.start, expressions[lhs], expressions[rhs]);
    }
    let nodes = checker.type_members;
    var from = Diagnostics {};
    var to = Diagnostics {};
    if !append_input_constraint(checker, source, left, from) ||
       !append_input_constraint(checker, source, right, to) || from.text == to.text { return false; }
    let param = nodes[left].token;
    let name = source[param.start..param.end];
    let dependent = find_type_parameter(nodes, source, to.text, expressions[lhs].generic_start, left) >= 0;
    var conflict = -1;
    var required = -1;
    if nodes[right + 1].kind == TypeSyntaxKind.Object {
        if from.text.len > 0 {
            if nodes[left + 1].kind != TypeSyntaxKind.Object { return false; }
            var a = left + 2;
            var b = right + 2;
            while a < nodes[left].end && b < nodes[right].end {
                let key = nodes[a].token;
                let field = nodes[a + 1].token;
                if !spells(source, nodes[b].token, source[key.start..key.end]) { return false; }
                if !spells(source, nodes[b + 1].token, source[field.start..field.end]) {
                    let other = nodes[b + 1].token;
                    if !contains_sorted_name("bigint boolean number string symbol", source[field.start..field.end]) ||
                       !contains_sorted_name("bigint boolean number string symbol", source[other.start..other.end]) { return false; }
                    conflict = a;
                    required = b;
                    break;
                }
                a = nodes[a].end;
                b = nodes[b].end;
            }
            if conflict < 0 { return false; }
        }
    } else if dependent {
        if from.text.len > 0 { return false; }
    } else if !contains_sorted_name("bigint boolean number string symbol", to.text) ||
              (from.text.len > 0 && !contains_sorted_name("bigint boolean number string symbol", from.text)) {
        return false;
    }
    var actual = Diagnostics {};
    var expected = Diagnostics {};
    var result = FunctionResultDisplay {};
    if !append_function_value(checker, source, owner, lhs, expected, result, true, false, from.text) ||
       !append_function_value(checker, source, owner, rhs, actual, result, true, false, to.text) { return false; }
    report_assignment_difference(checker, source, path, expressions[target].token.start, actual.text, expected.text, false);
    let message = checker.diagnostics;
    append_parameter_conflict(source, expressions[y].token, expressions[x].token, message);
    message.text.append("    Type '");
    message.text.append(name);
    message.text.append("' is not assignable to type '");
    message.text.append(to.text);
    message.text.append("'.\n");
    if dependent {
        message.text.append("    ");
        append_parameter_mismatch(message, name, to.text, "");
    } else if from.text.len > 0 {
        message.text.append("      Type '");
        message.text.append(from.text);
        message.text.append("' is not assignable to type '");
        message.text.append(to.text);
        message.text.append("'.\n");
        if conflict >= 0 {
            message.text.append("        Types of property '");
            append_token(source, nodes[conflict].token, message.text);
            message.text.append("' are incompatible.\n          Type '");
            append_token(source, nodes[conflict + 1].token, message.text);
            message.text.append("' is not assignable to type '");
            append_token(source, nodes[required + 1].token, message.text);
            message.text.append("'.\n");
        }
    }
    return true;
}

fn check_declared_function_write(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                                 target: i64, value: i64) -> bool {
    let expressions = checker.expressions;
    let actual = result_function_target(checker, source, expressions, owner, value);
    if actual < 0 || checker.values[actual].first_overload >= 0 { return false; }
    let binding = module_value_reference(checker, source, expressions, owner, target);
    if binding < 0 { return false; }
    let alias .= checker.declarations[binding];
    if alias.binding_leaf || alias.initializer < 0 || alias.type_start != alias.type_end { return false; }
    let wanted = result_function_target(checker, source, expressions, binding, alias.initializer);
    if wanted < 0 || wanted == actual || checker.values[wanted].first_overload >= 0 { return false; }
    let supplied .= checker.declarations[actual];
    let expected .= checker.declarations[wanted];
    if supplied.generic_count != 0 || expected.generic_count != 0 ||
       (supplied.parameter_start < supplied.parameter_end && spells(source, checker.parameters[supplied.parameter_start].name, "this")) ||
       (expected.parameter_start < expected.parameter_end && spells(source, checker.parameters[expected.parameter_start].name, "this")) {
        return false;
    }
    var detail = Diagnostics {};
    if !declared_parameter_difference(checker, source, supplied, expected, detail) { return false; }
    var left = Diagnostics {};
    var right = Diagnostics {};
    if !append_local_function_signature(checker, source, supplied, false, left) ||
       !append_local_function_signature(checker, source, expected, false, right) { return false; }
    report_assignment_difference(checker, source, path, expressions[target].token.start, left.text, right.text, false);
    checker.diagnostics.text.append(detail.text);
    return true;
}

// Inferred aliases expose the overload declarations, never the implementation
// signature. Restrict the comparison to a common result and one string input.
fn string_overloads(checker: Checker&, source: const u8[:], owner: i64, value: i64) -> Span {
    let none = Span { start: -1, end: -1 };
    let binding = module_value_reference(checker, source, checker.expressions, owner, value);
    if binding < 0 { return none; }
    let alias .= checker.declarations[binding];
    if alias.binding_leaf || alias.initializer < 0 || alias.type_start != alias.type_end { return none; }
    let index = result_function_target(checker, source, checker.expressions, binding, alias.initializer);
    if index < 0 { return none; }
    let function .= checker.declarations[index];
    let first = checker.values[index].first_overload;
    let end = if function.ambient { index + 1 } else { index };
    if first < 0 || first >= end { return none; }
    for i in first..end {
        let item .= checker.declarations[i];
        if !item.function_declaration || item.class_member || item.namespace_owner != function.namespace_owner ||
           !spells(source, item.name, source[function.name.start..function.name.end]) || item.generic_count != 0 ||
           item.parameter_start + 1 != item.parameter_end ||
           !signature_atom(checker, Span { start: item.type_start, end: item.type_end }) { return none; }
        let result = checker.type_members[item.type_start].token;
        if !discriminant_literal_equal(source, result, checker.type_members[checker.declarations[first].type_start].token) { return none; }
        let param .= checker.parameters[item.parameter_start];
        if param.rest || param.optional || param.default_value >= 0 || param.binding >= 0 || spells(source, param.name, "this") ||
           !signature_atom(checker, Span { start: param.type_start, end: param.type_end }) { return none; }
        let token = checker.type_members[param.type_start].token;
        if token.kind != TokenKind.String && !spells(source, token, "string") { return none; }
    }
    return Span { start: first, end: end };
}

// A return query on the function itself denotes the callable value. Keep
// the recursive edge as typeof and expose only the public overloads.
fn self_return_query(checker: Checker&, source: const u8[:], function: const Declaration&) -> bool {
    if !function.function_declaration || function.class_member || function.namespace_owner >= 0 ||
       function.generic_count != 0 || function.generator || function.async_function ||
       function.type_start + 1 != function.type_end { return false; }
    let query .= checker.type_members[function.type_start];
    return query.kind == TypeSyntaxKind.Query && !query.keyof && query.base_end == function.type_end &&
           spells(source, query.token, object_member_name(source, function.name));
}

fn append_self_return_signature(checker: Checker&, source: const u8[:], index: i64,
                                display: Diagnostics&, returning: bool) -> bool {
    if index < 0 || !self_return_query(checker, source, checker.declarations[index]) { return false; }
    let function .= checker.declarations[index];
    let name = object_member_name(source, function.name);
    if get(checker.namespace_declarations, name) != null {
        if !returning { return false; }
        display.text.append("typeof ");
        display.text.append(name);
        return true;
    }
    var fields = Diagnostics {};
    if !function_write_fields(checker, source, -1, name, "", fields) || (!returning && fields.text.len > 0) {
        return false;
    }
    let overload = checker.values[index].first_overload;
    let first = if overload >= 0 { overload } else { index };
    let last = if overload >= 0 && !function.ambient { index } else { index + 1 };
    if first >= last { return false; }
    let object = first + 1 < last || fields.text.len > 0;
    if object { display.text.append("{ "); }
    for i in first..last {
        let part .= checker.declarations[i];
        if !spells(source, part.name, name) || !self_return_query(checker, source, part) ||
           !append_local_function_signature(checker, source, part, object, display, false, true) { return false; }
        if object { display.text.append("; "); }
    }
    if fields.text.len > 0 { display.text.append(fields.text); display.text.append("; "); }
    if object { display.text.push('}'); }
    return true;
}

fn callable_missing_class_field(checker: Checker&, source: const u8[:], origin: i64) -> bool {
    var current = origin;
    for _ in 24 {
        if current < checker.declaration_base || current >= checker.declaration_base + checker.declarations.len {
            return false;
        }
        let class .= checker.all_declarations[current];
        for &member in checker.all_declarations[current + 1..current + 1 + class.class_member_count] {
            if member.static_member || member.static_block || member.computed_key >= 0 || member.function_declaration ||
               member.name.kind != TokenKind.Identifier || scan_spells(source, member.name.end, "?") { continue; }
            let key = object_member_name(source, member.name);
            if !function_library_property(checker.libraries, key) && !object_prototype_property(key) { return true; }
        }
        current = direct_class_base(checker, current, false);
    }
    return false;
}

fn check_self_return_assignment(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                                target: i64, value: i64, actual: u8, offset: i64) -> bool {
    let annotation .= checker.type_members[target];
    if annotation.kind == TypeSyntaxKind.Query {
        if checker.declarations[owner].type_start != target || actual == TYPE_UNKNOWN ||
           (actual & (actual - 1)) != 0 || (!checker.strict_null_checks && (actual & TYPE_NULLISH) != 0) ||
           (actual & (TYPE_STRING | TYPE_NUMBER | TYPE_BOOLEAN | TYPE_NULLISH | TYPE_BIGINT)) == 0 { return false; }
        var expected = Diagnostics {};
        if !append_self_return_signature(checker, source, owner, expected, true) { return false; }
        report_assignment_difference(checker, source, path, offset, primitive_name(actual), expected.text, false);
        return true;
    }
    if annotation.kind != TypeSyntaxKind.Name || annotation.keyof || annotation.token.kind != TokenKind.Identifier {
        return false;
    }
    let expressions = checker.expressions;
    let input = ungroup(expressions, value);
    let node .= expressions[input];
    if node.kind != ExpressionKind.Leaf && (node.kind != ExpressionKind.Call || node.construct || node.optional ||
       node.type_arguments != 0) { return false; }
    let callee = if node.kind == ExpressionKind.Call { node.left } else { input };
    let index = result_function_target(checker, source, expressions, owner, callee);
    if index < 0 || !self_return_query(checker, source, checker.declarations[index]) { return false; }
    let name = object_member_name(source, annotation.token);
    if !contains_sorted_name("boolean number string", name) {
        let class, _, _ = assignment_class(checker, source, Span { start: target, end: target + 1 });
        if !callable_missing_class_field(checker, source, class) { return false; }
    }
    var supplied = Diagnostics {};
    if !append_self_return_signature(checker, source, index, supplied, false) { return false; }
    report_assignment_difference(checker, source, path, offset, supplied.text, name, false);
    return true;
}

fn append_declared_overloads(checker: Checker&, source: const u8[:], signatures: Span, display: Diagnostics&) -> bool {
    let multiple = signatures.start + 1 < signatures.end;
    if multiple { display.text.append("{ "); }
    for i in signatures.start..signatures.end {
        if !append_local_function_signature(checker, source, checker.declarations[i], multiple, display) { return false; }
        if multiple { display.text.append("; "); }
    }
    if multiple { display.text.push('}'); }
    return true;
}

fn check_string_overload_write(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                               target: i64, value: i64) -> bool {
    let wanted = string_overloads(checker, source, owner, target);
    if wanted.start < 0 { return false; }
    let supplied = string_overloads(checker, source, owner, value);
    if supplied.start < 0 { return false; }
    let nodes = checker.type_members;
    if !discriminant_literal_equal(source, nodes[checker.declarations[wanted.start].type_start].token,
                                  nodes[checker.declarations[supplied.start].type_start].token) { return false; }
    for i in wanted.start..wanted.end {
        let expected .= checker.parameters[checker.declarations[i].parameter_start];
        let input = nodes[expected.type_start].token;
        if !checker.strict_function_types && spells(source, input, "string") { continue; }
        var accepted = false;
        for j in supplied.start..supplied.end {
            let parameter .= checker.parameters[checker.declarations[j].parameter_start];
            let token = nodes[parameter.type_start].token;
            if spells(source, token, "string") || discriminant_literal_equal(source, input, token) {
                accepted = true;
                break;
            }
        }
        if accepted { continue; }
        var left = Diagnostics {};
        var right = Diagnostics {};
        if !append_declared_overloads(checker, source, supplied, left) ||
           !append_declared_overloads(checker, source, wanted, right) { return false; }
        let actual .= checker.parameters[checker.declarations[supplied.start].parameter_start];
        report_assignment_difference(checker, source, path, checker.expressions[target].token.start, left.text, right.text, false);
        append_parameter_conflict(source, actual.name, expected.name, checker.diagnostics);
        checker.diagnostics.text.append("    ");
        append_signature_mismatch(checker, source, Span { start: expected.type_start, end: expected.type_end },
                                  Span { start: actual.type_start, end: actual.type_end }, false, false, checker.diagnostics, false);
        return true;
    }
    return false;
}

fn signature_atom_difference(checker: Checker&, source: const u8[:], left: i64, right: i64,
                             optional_left: bool, optional_right: bool, parameter: bool,
                             detail: Diagnostics&, method: bool = false,
                             source_name: Token = Token { kind: TokenKind.End, start: 0, end: 0, line_break: false },
                             target_name: Token = Token { kind: TokenKind.End, start: 0, end: 0, line_break: false }) -> bool {
    let a = Span { start: left, end: left + 1 };
    let b = Span { start: right, end: right + 1 };
    let l = checker.type_members[left].token;
    let r = checker.type_members[right].token;
    var from = annotation_member_type(source, l);
    var to = annotation_member_type(source, r);
    if !parameter && to == TYPE_VOID { return false; }
    let generic = assignment_type_parameter(checker, source, right, right + 1);
    if from == TYPE_UNKNOWN || to == TYPE_UNKNOWN {
        let input = assignment_type_parameter(checker, source, left, left + 1);
        let unknown_result = !parameter && generic >= 0 && spells(source, l, "unknown");
        if (from == TYPE_UNKNOWN && input < 0 && !unknown_result) || (to == TYPE_UNKNOWN && generic < 0) ||
           (input >= 0 && (input == generic || checker.type_members[input].base_end != input + 1)) ||
           (generic >= 0 && checker.type_members[generic].base_end != generic + 1) || from == TYPE_NEVER { return false; }
    } else {
        if optional_left && checker.strict_null_checks { from |= TYPE_UNDEFINED; }
        if optional_right && checker.strict_null_checks { to |= TYPE_UNDEFINED; }
        if signature_accepts(checker, source, a, b, from, to) ||
           (parameter && (method || !checker.strict_function_types) &&
            signature_accepts(checker, source, b, a, to, from)) { return false; }
    }
    let indent = if parameter { "    " } else { "  " };
    if parameter {
        let supplied = if source_name.end > 0 { source_name } else { checker.type_members[right - 1].token };
        let expected = if target_name.end > 0 { target_name } else { checker.type_members[left - 1].token };
        append_parameter_conflict(source, supplied, expected, detail);
    }
    detail.text.append(indent);
    let union_left = optional_left && checker.strict_null_checks && from != TYPE_UNDEFINED;
    let union_right = optional_right && checker.strict_null_checks;
    append_signature_mismatch(checker, source, a, b, union_left, union_right, detail, false);
    if generic >= 0 {
        detail.text.append(indent);
        detail.text.append("  '");
        append_token(source, r, detail.text);
        detail.text.append("' could be instantiated with an arbitrary type which could be unrelated to '");
        append_signature_atom(checker, source, a, detail);
        detail.text.append("'.\n");
    } else if union_left && from != TYPE_UNKNOWN {
        detail.text.append(indent);
        detail.text.append("  ");
        append_signature_mismatch(checker, source, a, b, union_left, union_right, detail, true);
    }
    return true;
}

// When a generic signature is contextually instantiated, a parameter can
// supply the element type of its result. Uninferred variables fall back to
// their constraint or unknown. Keep the written signature for the headline.
fn signature_array_difference(checker: Checker&, source: const u8[:], signature: CallableAnnotation,
                              target: CallableAnnotation, depth: i64, detail: Diagnostics&) -> bool {
    let nodes = checker.type_members;
    let result = signature_binding(checker, source, target, target.returns.start, SignatureScope {});
    if nodes[result].kind != TypeSyntaxKind.TypeParameter { return false; }
    let constrained = nodes[result].base_end > result + 1;
    if constrained && !spells(source, nodes[result + 1].token, "object") { return false; }
    let element = signature_binding(checker, source, signature, signature.returns.start, SignatureScope {});
    var inferred = if nodes[element].kind != TypeSyntaxKind.TypeParameter { element }
                   else if nodes[element].base_end > element + 1 { element + 1 } else { -1 };
    var left = signature.parameters.start;
    var right = target.parameters.start;
    while left < signature.parameters.end && right < target.parameters.end {
        let a .= nodes[left];
        let b .= nodes[right];
        if a.rest || b.rest || b.optional { return false; }
        let param = signature_binding(checker, source, signature, left + 1, SignatureScope {});
        let variable = nodes[param].kind == TypeSyntaxKind.TypeParameter;
        if variable && nodes[param].base_end == param + 1 {
            if param == element {
                if inferred >= 0 && !spells(source, nodes[inferred].token, object_member_name(source, nodes[right + 1].token)) {
                    return false;
                }
                inferred = right + 1;
            }
        } else {
            let accepted = if variable { param + 1 } else { param };
            let required = signature_binding(checker, source, target, right + 1, SignatureScope {});
            let required_generic = nodes[required].kind == TypeSyntaxKind.TypeParameter;
            let from = annotation_member_type(source, nodes[required].token);
            let to = annotation_member_type(source, nodes[accepted].token);
            if required_generic && nodes[required].base_end > required + 1 { return false; }
            if to != TYPE_UNKNOWN && (required_generic || (from != TYPE_UNKNOWN && !assignable(from, to))) {
                append_parameter_conflict(source, a.token, b.token, detail);
                detail.text.append("    ");
                append_signature_mismatch(checker, source, Span { start: right + 1, end: b.end },
                                          Span { start: accepted, end: accepted + 1 }, false, false, detail, false);
                return true;
            }
        }
        left = a.end;
        right = b.end;
    }
    var actual = Diagnostics {};
    if inferred < 0 { actual.text.append("unknown"); }
    else if !append_bound_atom(checker, source, inferred, actual) { return false; }
    for _ in depth { actual.text.append("[]"); }
    let token = nodes[result].token;
    let name = source[token.start..token.end];
    detail.text.append("  Type '");
    detail.text.append(actual.text);
    detail.text.append("' is not assignable to type '");
    detail.text.append(name);
    detail.text.append("'.\n  ");
    append_parameter_mismatch(detail, actual.text, name, if constrained { "object" } else { "" });
    return true;
}

fn returns_simple_callback(checker: Checker&, signature: CallableAnnotation) -> bool {
    let result = signature.returns;
    if signature.generic_count != 0 || result.start >= result.end ||
       checker.type_members[result.start].kind != TypeSyntaxKind.Function { return false; }
    var index = signature.parameters.start;
    while index < signature.parameters.end {
        let next = checker.type_members[index].end;
        if !signature_atom(checker, Span { start: index + 1, end: next }) { return false; }
        index = next;
    }
    return true;
}

// A returned function producing any or never can itself satisfy the
// callback target, provided that it accepts the target's arguments.
fn returned_callback_fits(checker: Checker&, source: const u8[:], result: Span,
                          expected: CallableAnnotation, count: i64) -> bool {
    let callback = callable_annotation(checker, source, result.start, result.end);
    if callback.generic_count != 0 || !signature_atom(checker, callback.returns) { return false; }
    let token = checker.type_members[callback.returns.start].token;
    if !spells(source, token, "any") && !spells(source, token, "never") { return false; }
    var scratch = Diagnostics {};
    let minimum, total = append_simple_signature(checker, source, callback, scratch, false, true);
    return total >= 0 && !signature_parameter_difference(checker, source, callback, expected, minimum, total, count, scratch);
}

// Compare the returned signatures only after the outer parameters agree.
// The inner comparison supplies the same detail as a direct assignment,
// one level deeper in the diagnostic.
fn returned_signature_difference(checker: Checker&, source: const u8[:], left: Span, right: Span,
                                 detail: Diagnostics&) -> bool {
    let a = callable_annotation(checker, source, left.start, left.end);
    let b = callable_annotation(checker, source, right.start, right.end);
    if a.generic_count != 0 || b.generic_count != 0 ||
       !signature_atom(checker, a.returns) || !signature_atom(checker, b.returns) { return false; }
    var actual = Diagnostics {};
    var wanted = Diagnostics {};
    let minimum, total = append_simple_signature(checker, source, a, actual, false, true);
    let _, count = append_simple_signature(checker, source, b, wanted, false, true);
    if total < 0 || count < 0 { return false; }
    var inner = Diagnostics {};
    if !signature_parameter_difference(checker, source, a, b, minimum, total, count, inner) &&
       !signature_result_difference(checker, source, a, b, inner) { return false; }
    detail.text.append("  Type '");
    detail.text.append(actual.text);
    detail.text.append("' is not assignable to type '");
    detail.text.append(wanted.text);
    detail.text.append("'.\n");
    var line = true;
    for ch in inner.text {
        if line { detail.text.append("  "); }
        detail.text.push(ch);
        line = ch == '\n';
    }
    return true;
}

fn signature_result_difference(checker: Checker&, source: const u8[:], signature: CallableAnnotation,
                               target: CallableAnnotation, detail: Diagnostics&) -> bool {
    let nodes = checker.type_members;
    let a = signature.returns;
    let b = target.returns;
    let input = type_parameter_index(source, nodes, signature.generics, a);
    let expected = type_parameter_index(source, nodes, target.generics, b);
    if input < 0 && expected < 0 {
        return signature_atom_difference(checker, source, a.start, b.start, false, false, false, detail);
    }
    if input == expected || signature.generic_count != target.generic_count { return false; }
    if signature.generics.end - signature.generics.start != signature.generic_count ||
       target.generics.end - target.generics.start != target.generic_count { return false; }
    // Match type variables by the parameter positions they occupy. A
    // different arrangement requires inference before comparing returns.
    var left = signature.parameters.start;
    var right = target.parameters.start;
    while left < signature.parameters.end && right < target.parameters.end {
        let l = Span { start: left + 1, end: nodes[left].end };
        let r = Span { start: right + 1, end: nodes[right].end };
        if type_parameter_index(source, nodes, signature.generics, l) !=
           type_parameter_index(source, nodes, target.generics, r) { return false; }
        left = l.end;
        right = r.end;
    }
    if left != signature.parameters.end || right != target.parameters.end { return false; }
    let from = annotation_member_type(source, nodes[a.start].token);
    let to = annotation_member_type(source, nodes[b.start].token);
    if (input < 0 && (from == TYPE_UNKNOWN || from == TYPE_NEVER)) ||
       (expected < 0 && (to == TYPE_UNKNOWN || to == TYPE_VOID)) { return false; }
    detail.text.append("  Type '");
    if input >= 0 { append_token(source, nodes[target.generics.start + input].token, detail.text); }
    else { append_type(detail, from); }
    detail.text.append("' is not assignable to type '");
    append_signature_atom(checker, source, b, detail);
    detail.text.append("'.\n");
    if expected >= 0 {
        detail.text.append("    '");
        append_signature_atom(checker, source, b, detail);
        detail.text.append("' could be instantiated with an arbitrary type which could be unrelated to '");
        if input >= 0 { append_token(source, nodes[target.generics.start + input].token, detail.text); }
        else { append_type(detail, from); }
        detail.text.append("'.\n");
    }
    return true;
}

fn variable_mismatch(source: const u8[:], from: Token, to: Token, nullable: bool, accepts: bool,
                     indent: const u8[:], detail: Diagnostics&, constraint: const u8[:] = "") {
    let name = source[to.start..to.end];
    var actual = Diagnostics {};
    append_token(source, from, actual.text);
    if nullable { actual.text.append(" | undefined"); }
    detail.text.append(indent);
    detail.text.append("Type '");
    detail.text.append(actual.text);
    detail.text.append("' is not assignable to type '");
    detail.text.append(name);
    if accepts { detail.text.append(" | undefined"); }
    detail.text.append("'.");
    if nullable == accepts && spells(source, from, name) {
        detail.text.append(" Two different types with this name exist, but they are unrelated.");
    }
    detail.text.push(10);
    if !accepts {
        detail.text.append(indent);
        append_parameter_mismatch(detail, actual.text, name, constraint);
    } else if nullable {
        detail.text.append(indent);
        detail.text.append("  Type '");
        append_token(source, from, detail.text);
        detail.text.append("' is not assignable to type '");
        detail.text.append(name);
        detail.text.append(" | undefined'.\n");
    }
}

fn signature_count_difference(checker: Checker&, expected: CallableAnnotation, minimum: i64, count: i64,
                              detail: Diagnostics&) -> bool {
    let last = expected.parameters.end - 3;
    let variadic = count > 0 && last >= expected.parameters.start &&
                   checker.type_members[last].kind == TypeSyntaxKind.SignatureParameter && checker.type_members[last].rest;
    if minimum > count && !variadic {
        detail.text.append("  Target signature provides too few arguments. Expected ");
        format(detail.text, minimum);
        detail.text.append(" or more, but got ");
        format(detail.text, count);
        detail.text.append(".\n");
        return true;
    }
    return false;
}

fn signature_parameter_difference(checker: Checker&, source: const u8[:], signature: CallableAnnotation,
                                  expected: CallableAnnotation, minimum: i64, total: i64, count: i64,
                                  detail: Diagnostics&, method: bool = false,
                                  supplied_scope: SignatureScope = SignatureScope {},
                                  expected_scope: SignatureScope = SignatureScope {}) -> bool {
    if signature_count_difference(checker, expected, minimum, count, detail) { return true; }
    var left = signature.parameters.start;
    var right = expected.parameters.start;
    // Match each remaining fixed parameter against the opposite rest
    // element. Two rest parameters only need a single comparison.
    while total > 0 && left < signature.parameters.end && right < expected.parameters.end {
        let a .= checker.type_members[left];
        let b .= checker.type_members[right];
        // The caller supplies the target's arguments to the source.
        var input = right + 1;
        var output = left + 1;
        if supplied_scope.outer.end > 0 || expected_scope.outer.end > 0 {
            let from = signature_binding(checker, source, expected, input, expected_scope);
            let to = signature_binding(checker, source, signature, output, supplied_scope);
            if from < 0 || to < 0 { return false; }
            let variable_from = checker.type_members[from].kind == TypeSyntaxKind.TypeParameter;
            let variable_to = checker.type_members[to].kind == TypeSyntaxKind.TypeParameter;
            if !variable_from { input = from; }
            if !variable_to { output = to; }
            let nullable = b.optional && checker.strict_null_checks;
            let accepts = a.optional && checker.strict_null_checks;
            if signature.generic_count == 0 && variable_from && variable_to && checker.type_members[from].base_end == from + 1 &&
               checker.type_members[to].base_end == to + 1 &&
               (from != to || (nullable && !accepts && !method && checker.strict_function_types)) {
                append_parameter_conflict(source, a.token, b.token, detail);
                variable_mismatch(source, checker.type_members[from].token, checker.type_members[to].token,
                                  nullable, accepts, "    ", detail);
                return true;
            }
        }
        if signature_atom_difference(checker, source, input, output, b.optional, a.optional, true, detail, method, a.token, b.token) {
            return true;
        }
        if a.rest && b.rest { break; }
        if !a.rest { left = a.end; }
        if !b.rest { right = b.end; }
    }
    return false;
}

fn json_reviver_context(checker: Checker&, source: const u8[:], owner: i64, input: i64) -> bool {
    if (checker.libraries & LIB_JSON_CONTEXT) == 0 || checker.arrow_scopes.len == 0 { return false; }
    let expressions = checker.expressions;
    let leaf .= expressions[input];
    if leaf.kind != ExpressionKind.Leaf || local_reference(checker, input) >= 0 { return false; }
    for &scope in checker.arrow_scopes {
        if scope.array_context.static_callback != StaticCallback.JsonParse ||
           scope.array_context.parameters != 3 || scope.first_parameter < 0 { continue; }
        let second = expressions[scope.first_parameter].right;
        if second < 0 || expressions[second].right < 0 { continue; }
        let third = expressions[second].right;
        let formal .= expressions[third];
        if formal.left == formal.alternate && formal.binding < 0 && !formal.rest &&
           arrow_parameter(checker, source, expressions, owner, source[leaf.token.start..leaf.token.end]) == third { return true; }
    }
    return false;
}

fn static_callback_kind(checker: Checker&, source: const u8[:], owner: i64, callee: const Expression&) -> StaticCallback {
    let name = source[callee.token.start..callee.token.end];
    if name == "groupBy" {
        if (checker.libraries & LIB_OBJECT_GROUP_BY) != 0 &&
           standard_static_receiver(checker, source, checker.declarations, checker.expressions, owner, callee.left, "Object") {
            return StaticCallback.ObjectGroup;
        }
        if (checker.libraries & LIB_MAP_GROUP_BY) != 0 &&
           standard_static_receiver(checker, source, checker.declarations, checker.expressions, owner, callee.left, "Map") {
            return StaticCallback.MapGroup;
        }
    } else if (name == "parse" || name == "stringify") &&
              standard_static_receiver(checker, source, checker.declarations, checker.expressions, owner, callee.left, "JSON") {
        return if name == "parse" { StaticCallback.JsonParse } else { StaticCallback.JsonStringify };
    }
    return StaticCallback.None;
}

fn append_group_input(checker: Checker&, source: const u8[:], context: const ArrayCallbackContext&, display: Diagnostics&) -> bool {
    if context.element == TYPE_UNKNOWN {
        let span = context.element_annotation;
        if span.start < 0 || span.start + 1 != span.end { return false; }
        // For T[] the element span stops before the suffix on the same node.
        let node .= checker.type_members[span.start];
        if node.kind != TypeSyntaxKind.Name || node.base_end != span.end || node.keyof { return false; }
        append_token(source, node.token, display.text);
        return true;
    }
    append_type(display, context.element);
    return true;
}

fn check_static_callback_arity(checker: Checker&, source: const u8[:], path: const u8[:], arrow: const Expression&,
                               context: const ArrayCallbackContext&, required: i64) {
    if arrow.async_function || arrow.type_start != arrow.type_end { return; }
    var result = arrow.left;
    if arrow.body >= 0 {
        result = -1;
        single_value_return(checker, arrow.body, result, false);
        if result < 0 { return; }
    }
    let body .= checker.expressions[ungroup(checker.expressions, result)];
    if body.kind != ExpressionKind.Leaf { return; }
    var returns = Diagnostics {};
    let kind = annotation_member_type(source, body.token);
    if kind == TYPE_UNKNOWN {
        var index = arrow.right;
        while index >= 0 && !spells(source, checker.expressions[index].token, source[body.token.start..body.token.end]) {
            index = checker.expressions[index].right;
        }
        if index < 0 { return; }
        returns.text.append("any");
    } else { append_type(returns, kind); }
    var supplied = Diagnostics {};
    if !append_query_arrow(checker, source, arrow, QueryCallbackResult { required: required }, returns.text, supplied) { return; }
    let message = checker.diagnostics;
    if context.static_callback == StaticCallback.JsonStringify {
        begin_last_overload_error(checker, source, path, arrow.token.start);
        message.text.append("Argument of type '");
        message.text.append(supplied.text);
        message.text.append("' is not assignable to parameter of type '(string | number)[]'.\n");
        return;
    }
    var expected = Diagnostics {};
    if context.static_callback == StaticCallback.JsonParse {
        expected.text.append("(this: any, key: string, value: any) => any");
    } else {
        expected.text.append("(item: ");
        if !append_group_input(checker, source, context, expected) { return; }
        expected.text.append(", index: number) => ");
        expected.text.append(returns.text);
    }
    if context.static_callback == StaticCallback.JsonParse && context.parameters == 3 {
        begin_last_overload_error(checker, source, path, arrow.token.start);
        message.text.append("Argument of type '");
        message.text.append(supplied.text);
        message.text.append("' is not assignable to parameter of type '");
        message.text.append(expected.text);
        message.text.append("'.\n    ");
    } else { report_assignment_difference(checker, source, path, arrow.token.start, supplied.text, expected.text, true); }
    message.text.append("  Target signature provides too few arguments. Expected ");
    format(message.text, required);
    message.text.append(" or more, but got 2.\n");
}

fn check_group_types(checker: Checker&, source: const u8[:], path: const u8[:], call: const Expression&,
                     context: const ArrayCallbackContext&, input: i64, element: u8) -> bool {
    let message = checker.diagnostics;
    if context.static_callback == StaticCallback.ObjectGroup && context.group_key != TYPE_UNKNOWN &&
       !assignable(context.group_key, TYPE_STRING | TYPE_NUMBER, checker.strict_null_checks) {
        seek_diagnostic(checker, source, checker.type_members[call.type_start].token.start);
        report_primitive_alias_constraint(message, path, checker.position, context.group_key,
                                          TYPE_STRING | TYPE_NUMBER, "PropertyKey");
        checker.failed = true;
        return true;
    }
    let expected = context.element;
    if element == TYPE_UNKNOWN || expected == TYPE_UNKNOWN || (element & (element - 1)) != 0 ||
       (expected & (expected - 1)) != 0 || assignable(element, expected, checker.strict_null_checks) ||
       checker.expressions[ungroup(checker.expressions, input)].kind != ExpressionKind.Array { return false; }
    var supplied = Diagnostics {};
    append_type(supplied, element);
    supplied.text.append("[]");
    var wanted = Diagnostics {};
    wanted.text.append("Iterable<");
    append_type(wanted, expected);
    wanted.text.push('>');
    report_assignment_difference(checker, source, path, expression_start(checker.expressions, input),
                                 supplied.text, wanted.text, true);
    message.text.append("  The types returned by '[Symbol.iterator]().next(...)' are incompatible between these types.\n");
    append_iterator_yield_difference(message, element, expected, "undefined");
    return true;
}

fn append_iterator_yield_difference(message: Diagnostics&, element: u8, expected: u8, returned: const u8[:]) {
    var actual = Diagnostics {};
    var wanted = Diagnostics {};
    append_type(actual, element);
    append_type(wanted, expected);
    append_iterator_result_difference(message, actual.text, wanted.text, returned, "any", false);
}

fn append_iterator_result_difference(message: Diagnostics&, element: const u8[:], expected: const u8[:],
                                      returned: const u8[:], result: const u8[:], returning: bool,
                                      nested: bool = false, describe_element: bool = true) {
    let variant = if returning { "IteratorReturnResult<" } else { "IteratorYieldResult<" };
    let from = if returning { returned } else { element };
    let to = if returning { result } else { expected };
    for level in 3 {
        if returning || nested { message.text.append("  "); }
        message.text.append("    ");
        for i in level { message.text.append("  "); }
        message.text.append("Type '");
        message.text.append(if level == 0 { "IteratorResult<" } else { variant });
        message.text.append(if level == 0 { element } else { from });
        if level == 0 {
            message.text.append(", ");
            message.text.append(returned);
        }
        message.text.append(">' is not assignable to type '");
        message.text.append(if level == 2 { variant } else { "IteratorResult<" });
        message.text.append(if level == 2 { to } else { expected });
        if level != 2 {
            message.text.append(", ");
            message.text.append(result);
        }
        message.text.append(">'.\n");
    }
    if !describe_element { return; }
    if returning || nested { message.text.append("  "); }
    message.text.append("          Type '");
    message.text.append(from);
    message.text.append("' is not assignable to type '");
    message.text.append(to);
    message.text.append("'.\n");
}

// A contextually typed generator still infers its own yield union. A bare
// yield adds undefined, and delegating to an array contributes its element
// type and an unknown next input.
fn check_iterable_generator(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                            signature: CallableAnnotation, arrow: const Expression&, offset: i64) -> bool {
    if arrow.async_function || arrow.body < 0 || arrow.right >= 0 || arrow.type_start < arrow.type_end ||
       arrow.generic_start < arrow.generic_end || signature.generic_count != 0 ||
       signature.parameters.start != signature.parameters.end || signature.returns.start >= signature.returns.end ||
       checker.type_members[signature.returns.start].arguments != 1 ||
       !spells(source, checker.type_members[signature.returns.start].token, "Iterable") { return false; }
    let target = generator_channels(checker, source, signature.returns).yielded;
    let optional = target.start + 2 == target.end && !checker.type_members[target.start + 1].intersection &&
                   spells(source, checker.type_members[target.start + 1].token, "undefined");
    let base = Span { start: target.start, end: if optional { target.end - 1 } else { target.end } };
    if !signature_atom(checker, base) { return false; }
    let required, _ = class_annotation_origin(checker, source, base.start, base.end);
    let first = checker.declaration_base;
    let end = first + checker.declarations.len;
    if required < first || required >= end || !checker.all_declarations[required].class_declaration ||
       checker.all_declarations[required].generic_count != 0 { return false; }
    let expressions = checker.expressions;
    let body .= checker.statements[arrow.body];
    if body.kind != StatementKind.Block { return false; }
    var delegated = false;
    var bare = false;
    var returned = TYPE_VOID;
    var classes: i64[>..<] = [];
    var next = body.child;
    while next >= 0 {
        let statement .= checker.statements[next];
        next = statement.next;
        if statement.kind == StatementKind.Return && next < 0 && statement.expression >= 0 {
            let result .= expressions[ungroup(expressions, statement.expression)];
            if result.kind != ExpressionKind.Leaf { return false; }
            returned = literal_type(source, result.token);
            if returned == TYPE_UNKNOWN || (returned & TYPE_NULLISH) != 0 { return false; }
            break;
        }
        if statement.kind != StatementKind.Expression || statement.expression < 0 { return false; }
        let item .= expressions[statement.expression];
        if item.kind != ExpressionKind.Yield { return false; }
        if item.left < 0 { bare = checker.strict_null_checks; continue; }
        var index = ungroup(expressions, item.left);
        if item.delegated_yield {
            let array .= expressions[index];
            if array.kind != ExpressionKind.Array || array.left < 0 || expressions[array.left].right >= 0 ||
               expressions[array.left].left < 0 || spells(source, expressions[array.left].token, "...") { return false; }
            index = ungroup(expressions, expressions[array.left].left);
            delegated = true;
        }
        let value .= expressions[index];
        var binding = -1;
        if value.kind == ExpressionKind.Call && value.construct && value.type_arguments == 0 {
            binding = module_value_reference(checker, source, expressions, owner, value.left);
        } else if value.kind == ExpressionKind.Leaf {
            let site = module_value_reference(checker, source, expressions, owner, index);
            if site < 0 { return false; }
            let declaration .= checker.declarations[site];
            if declaration.function_declaration || declaration.type_start + 1 != declaration.type_end ||
               checker.type_members[declaration.type_start].kind != TypeSyntaxKind.Name { return false; }
            let key = checker.type_members[declaration.type_start].token;
            binding = type_view_target(checker, source, site, object_member_name(source, key));
        }
        if binding < 0 || !checker.declarations[binding].class_declaration ||
           checker.declarations[binding].generic_count != 0 { return false; }
        let origin = first + binding;
        // Keep a stable order and eliminate duplicate constituents.
        var at = 0;
        while at < classes.len && classes[at] < origin { at += 1; }
        if at < classes.len && classes[at] == origin { continue; }
        classes.push(origin);
        var move = classes.len - 1;
        while move > at { classes[move] = classes[move - 1]; move -= 1; }
        classes[at] = origin;
    }
    var yielded = Diagnostics {};
    var incompatible = -1;
    let undefined_error = bare && !optional;
    var count = 0;
    for origin in classes {
        var absorbed = false;
        for other in classes {
            if other != origin && instance_assignable(checker, source, origin, other) &&
               !instance_assignable(checker, source, other, origin) { absorbed = true; break; }
        }
        if absorbed { continue; }
        if count > 0 { yielded.text.append(" | "); }
        append_token(source, checker.all_declarations[origin].name, yielded.text);
        count += 1;
        if !undefined_error && incompatible < 0 && !instance_assignable(checker, source, origin, required) { incompatible = origin; }
    }
    if bare {
        if count > 0 { yielded.text.append(" | "); }
        yielded.text.append("undefined");
        count += 1;
    }
    let difference = compare_class_fields(checker, source, incompatible, required);
    if !undefined_error && difference.count == 0 { return false; }
    let wanted = class_display_name(checker, required);
    var element = Diagnostics {};
    element.text.append(wanted);
    if optional && checker.strict_null_checks { element.text.append(" | undefined"); }
    let prefix = "() => ";
    var actual = Diagnostics {};
    actual.text.append(prefix);
    actual.text.append("Generator<");
    actual.text.append(yielded.text);
    actual.text.append(", ");
    append_type(actual, returned);
    actual.text.append(if delegated { ", unknown>" } else { ", any>" });
    var expected = Diagnostics {};
    expected.text.append(prefix);
    expected.text.append("Iterable<");
    expected.text.append(element.text);
    expected.text.push('>');
    report_assignment_difference(checker, source, path, offset, actual.text, expected.text, false);
    let message = checker.diagnostics;
    message.text.append("  Type '");
    message.text.append(actual.text[prefix.len..]);
    message.text.append("' is not assignable to type '");
    message.text.append(expected.text[prefix.len..]);
    message.text.append("'.\n    The types returned by '[Symbol.iterator]().next(...)' are incompatible between these types.\n");
    append_iterator_result_difference(message, yielded.text, element.text, primitive_name(returned), "any",
                                      false, true, undefined_error || count > 1);
    if count > 1 { message.text.append("  "); }
    if undefined_error && count > 1 {
        message.text.append("            Type 'undefined' is not assignable to type '");
        message.text.append(wanted);
        message.text.append("'.\n");
    } else if !undefined_error {
        message.text.append("          ");
        let shown = if difference.count > 5 { 4 } else { difference.count };
        report_missing_required_properties(message, "", checker.position, class_display_name(checker, incompatible),
                                           wanted, source, difference.missing[..shown], difference.count - shown, true);
    }
    return true;
}

// A generator callback returns an iterator. Its final return value must
// satisfy the iterator's TReturn even when the caller ignores yielded values.
fn check_generator_callback_return(checker: Checker&, source: const u8[:], path: const u8[:], generics: Span,
                                   context: Span, arrow: const Expression&, offset: i64) -> bool {
    if !arrow.generator || arrow.async_function || arrow.body < 0 || arrow.right < 0 ||
       arrow.type_start < arrow.type_end || arrow.generic_start < arrow.generic_end || !checker.strict_null_checks {
        return false;
    }
    let expressions = checker.expressions;
    let nodes = checker.type_members;
    let input .= expressions[arrow.right];
    if input.right >= 0 || input.binding >= 0 || input.optional || input.rest || input.default_value >= 0 ||
       !signature_atom(checker, Span { start: input.left, end: input.alternate }) { return false; }
    let token = nodes[input.left].token;
    let name = object_member_name(source, token);
    if token.kind != TokenKind.Identifier || name == "any" || name == "unknown" || name == "void" ||
       name == "never" || name == "undefined" || name == "null" { return false; }
    let signature = callable_annotation(checker, source, context.start, context.end);
    let start = signature.parameters.start;
    if start < 0 || signature.generic_count != 0 || start + 2 != signature.parameters.end ||
       nodes[start].optional || nodes[start].rest || nodes[start].end != start + 2 { return false; }
    let param = Span { start: start + 1, end: start + 2 };
    if !signature_atom(checker, param) || (type_parameter_index(source, nodes, generics, param) < 0 &&
       !spells(source, nodes[start + 1].token, name)) { return false; }
    let channels = generator_channels(checker, source, signature.returns);
    if !signature_atom(checker, channels.returned) || !spells(source, nodes[channels.returned.start].token, "void") ||
       (channels.next.start < channels.next.end && (!signature_atom(checker, channels.next) ||
        !spells(source, nodes[channels.next.start].token, "any"))) { return false; }
    let iterator = object_member_name(source, nodes[signature.returns.start].token);
    if iterator != "IterableIterator" && iterator != "Generator" { return false; }
    let yield_type = channels.yielded;
    let optional = yield_type.start + 2 == yield_type.end;
    if yield_type.start < 0 || (!optional && yield_type.start + 1 != yield_type.end) ||
       !signature_atom(checker, Span { start: yield_type.start, end: yield_type.start + 1 }) ||
       !spells(source, nodes[yield_type.start].token, object_member_name(source, nodes[start + 1].token)) ||
       (optional && (nodes[yield_type.start + 1].intersection || !spells(source, nodes[yield_type.start + 1].token, "undefined"))) {
        return false;
    }
    let body .= checker.statements[arrow.body];
    if body.kind != StatementKind.Block { return false; }
    var yielded = Diagnostics {};
    var returned = Diagnostics {};
    var next = body.child;
    while next >= 0 {
        let statement .= checker.statements[next];
        next = statement.next;
        var index = statement.expression;
        let returning = statement.kind == StatementKind.Return;
        if returning {
            if next >= 0 || index < 0 { return false; }
        } else {
            if statement.kind != StatementKind.Expression || index < 0 || yielded.text.len > 0 { return false; }
            let item .= expressions[index];
            if item.kind != ExpressionKind.Yield || item.delegated_yield { return false; }
            index = item.left;
            if index < 0 { yielded.text.append("undefined"); continue; }
        }
        let value .= expressions[ungroup(expressions, index)];
        if value.kind != ExpressionKind.Leaf { return false; }
        let parameter = spells(source, value.token, object_member_name(source, input.token));
        let literal = literal_type(source, value.token);
        if !parameter && literal == TYPE_UNKNOWN { return false; }
        let text = if parameter { name } else { primitive_name(literal) };
        if returning { returned.text.append(text); } else { yielded.text.append(text); }
    }
    if returned.text.len == 0 || returned.text == "undefined" { return false; }
    if yielded.text.len == 0 { yielded.text.append("never"); }
    var expected = Diagnostics {};
    expected.text.append(name);
    if optional { expected.text.append(" | undefined"); }
    var actual = Diagnostics {};
    actual.text.append("Generator<");
    actual.text.append(yielded.text);
    actual.text.append(", ");
    actual.text.append(returned.text);
    actual.text.append(", any>");
    var wanted = Diagnostics {};
    wanted.text.append(iterator);
    wanted.text.push('<');
    wanted.text.append(expected.text);
    wanted.text.append(if iterator == "Generator" { ", void, any>" } else { ", void>" });
    var supplied = Diagnostics {};
    var target = Diagnostics {};
    supplied.text.push('(');
    append_token(source, input.token, supplied.text);
    target.text.push('(');
    append_token(source, nodes[start].token, target.text);
    supplied.text.append(": ");
    supplied.text.append(name);
    supplied.text.append(") => ");
    supplied.text.append(actual.text);
    target.text.append(": ");
    target.text.append(name);
    target.text.append(") => ");
    target.text.append(wanted.text);
    report_assignment_difference(checker, source, path, offset, supplied.text, target.text, true);
    let message = checker.diagnostics;
    message.text.append("  Type '");
    message.text.append(actual.text);
    message.text.append("' is not assignable to type '");
    message.text.append(wanted.text);
    message.text.append("'.\n    The types returned by 'next(...)' are incompatible between these types.\n");
    append_iterator_result_difference(message, yielded.text, expected.text, returned.text, "void", true);
    return true;
}

fn check_group_key(checker: Checker&, source: const u8[:], path: const u8[:], arrow: const Expression&,
                   context: const ArrayCallbackContext&, actual: u8) {
    let inferred = context.group_key == TYPE_UNKNOWN;
    let allowed = if inferred { TYPE_STRING | TYPE_NUMBER } else { context.group_key };
    var target = Diagnostics {};
    if inferred { target.text.append("PropertyKey"); } else { append_type(target, allowed); }
    var supplied = Diagnostics {};
    let expressions = checker.expressions;
    if actual != TYPE_UNKNOWN {
        if assignable(actual, allowed, checker.strict_null_checks) { return; }
        append_type(supplied, actual);
    } else {
        if arrow.body >= 0 { return; }
        let value = ungroup(expressions, arrow.left);
        let node .= expressions[value];
        if node.kind == ExpressionKind.Leaf && arrow.right >= 0 &&
           spells(source, expressions[arrow.right].token, source[node.token.start..node.token.end]) {
            let span = context.element_annotation;
            if span.start < 0 || span.start >= span.end { return; }
            let first, last = object_member_span(checker, source, checker.declarations, span.start, span.end, true);
            if first >= last || !append_group_input(checker, source, context, supplied) { return; }
        } else if !append_collection_source(checker, source, value, supplied) { return; }
    }
    if arrow.body < 0 {
        report_assignment_difference(checker, source, path, expression_start(expressions, arrow.left),
                                     supplied.text, target.text, false);
        append_union_mismatch(checker.diagnostics, actual, allowed, false, target.text);
        return;
    }
    var signature = Diagnostics {};
    signature.text.push('(');
    var next = arrow.right;
    while next >= 0 {
        let item .= expressions[next];
        if item.binding >= 0 || item.rest || item.left != item.alternate || item.optional || item.default_value >= 0 { return; }
        if next != arrow.right { signature.text.append(", "); }
        append_token(source, item.token, signature.text);
        signature.text.append(": ");
        if next == arrow.right {
            if !append_group_input(checker, source, context, signature) { return; }
        } else { signature.text.append("number"); }
        next = item.right;
    }
    signature.text.append(") => ");
    signature.text.append(supplied.text);
    var expected = Diagnostics {};
    expected.text.append("(item: ");
    if !append_group_input(checker, source, context, expected) { return; }
    expected.text.append(", index: number) => ");
    expected.text.append(target.text);
    report_assignment_difference(checker, source, path, arrow.token.start, signature.text, expected.text, true);
    checker.diagnostics.text.append("  Type '");
    checker.diagnostics.text.append(supplied.text);
    checker.diagnostics.text.append("' is not assignable to type '");
    checker.diagnostics.text.append(target.text);
    checker.diagnostics.text.append("'.\n");
    append_union_mismatch(checker.diagnostics, actual, allowed, false, target.text, "  ");
}

fn append_declared_atom(checker: Checker&, view: DeclaredType, span: Span, display: Diagnostics&) -> bool {
    if span.start + 1 != span.end { return false; }
    let node .= declared_type_members(checker, view.file)[span.start];
    if node.kind != TypeSyntaxKind.Name || node.keyof { return false; }
    let text = declared_type_source(checker, view.file);
    let name = text[node.token.start..node.token.end];
    let argument, _ = declared_generic_argument(checker, view, name);
    if argument.file >= 0 {
        let types = declared_primitive_type(checker, argument);
        if types == TYPE_UNKNOWN { return false; }
        append_type(display, types);
    } else { display.text.append(name); }
    return true;
}

fn report_declared_callback_arity(checker: Checker&, source: const u8[:], path: const u8[:], index: i64, offset: i64,
                                   callable: DeclaredType, signature: CallableAnnotation, minimum: i64, maximum: i64,
                                   argument: bool = false) {
    let arrow .= checker.expressions[index];
    if arrow.async_function || arrow.generator || arrow.generic_start != arrow.generic_end { return; }
    let actual = checker.arrow_return_types[index].types;
    let nodes = declared_type_members(checker, callable.file);
    let text = declared_type_source(checker, callable.file);
    var view = callable;
    if signature.generic_count > 0 { view.signature = view.syntax.start; }
    var result = Diagnostics {};
    if !append_declared_atom(checker, view, signature.returns, result) { return; }
    if !argument && arrow.body < 0 && actual != TYPE_UNKNOWN && actual != TYPE_NEVER {
        let expected = declared_primitive_type(checker, declared_type_slice(view, signature.returns.start, signature.returns.end));
        let target = find_type_parameter(nodes, text, result.text[..], signature.generics.start, signature.generics.end);
        if target >= 0 && nodes[target].base_end == target + 1 && (actual & (actual - 1)) == 0 {
            seek_diagnostic(checker, source, expression_start(checker.expressions, arrow.left));
            report_parameter_assignment(checker.diagnostics, path, checker.position, primitive_name(actual), result.text[..], "");
            checker.failed = true;
            return;
        }
        if expected != TYPE_UNKNOWN && !assignable(actual, expected, checker.strict_null_checks) {
            seek_diagnostic(checker, source, expression_start(checker.expressions, arrow.left));
            report_type_mismatch(checker.diagnostics, path, checker.position, actual, expected);
            checker.failed = true;
            return;
        }
    }
    var wanted = Diagnostics {};
    var at = signature.generics.start;
    while at < signature.generics.end {
        let parameter .= nodes[at];
        if at == signature.generics.start { wanted.text.push('<'); } else { wanted.text.append(", "); }
        append_token(text, parameter.token, wanted.text);
        if parameter.base_end > at + 1 {
            wanted.text.append(" extends ");
            if !append_declared_atom(checker, view, Span { start: at + 1, end: parameter.base_end }, wanted) { return; }
        }
        at = parameter.end;
    }
    if signature.generic_count > 0 { wanted.text.push('>'); }
    wanted.text.push('(');
    at = signature.parameters.start;
    while at < signature.parameters.end {
        let parameter .= nodes[at];
        if spells(text, parameter.token, "this") || parameter.rest || parameter.optional { return; }
        if at != signature.parameters.start { wanted.text.append(", "); }
        append_token(text, parameter.token, wanted.text);
        wanted.text.append(": ");
        if !append_declared_atom(checker, view, Span { start: at + 1, end: parameter.end }, wanted) { return; }
        at = parameter.end;
    }
    wanted.text.append(") => ");
    wanted.text.append(result.text);
    report_callback_count_difference(checker, source, path, index, offset, wanted.text, minimum, maximum, argument);
}

fn assigned_parameter_conflict(checker: Checker&, source: const u8[:], arrow: const Expression&, method: i64,
                               signature: CallableAnnotation, detail: Diagnostics&) -> bool {
    var at = signature.parameters.start;
    var end = signature.parameters.end;
    if method >= 0 {
        at = checker.all_declarations[method].parameter_start;
        end = checker.all_declarations[method].parameter_end;
    }
    var next = arrow.right;
    while next >= 0 && at < end {
        let item .= checker.expressions[next];
        var name = item.token;
        var input = Span { start: 0, end: 0 };
        if method >= 0 {
            let formal .= checker.parameters[at];
            if formal.rest || formal.optional || formal.binding >= 0 || spells(source, formal.name, "this") { return false; }
            input = Span { start: formal.type_start, end: formal.type_end };
            name = formal.name;
            at += 1;
        } else {
            let formal .= checker.type_members[at];
            if formal.rest || formal.optional || spells(source, formal.token, "this") { return false; }
            input = Span { start: at + 1, end: formal.end };
            name = formal.token;
            at = formal.end;
        }
        if item.binding < 0 && !item.rest && !item.optional && signature_atom(checker, input) &&
           signature_atom(checker, Span { start: item.left, end: item.alternate }) &&
           signature_atom_difference(checker, source, input.start, item.left, false, false, true, detail,
                                     method >= 0, item.token, name) { return true; }
        next = item.right;
    }
    return false;
}

// A callback must fit one complete signature. A union of its possible results
// can fit the combined return type without fitting any individual branch.
fn check_union_callback_result(checker: Checker&, source: const u8[:], path: const u8[:], index: i64, offset: i64,
                               context: Span, targets: const DeclaredType[:]) {
    let arrow .= checker.expressions[index];
    let actual = checker.arrow_return_types[index].types;
    if arrow.generator || arrow.async_function || arrow.generic_start < arrow.generic_end ||
       actual == TYPE_UNKNOWN || actual == TYPE_NEVER { return; }
    var expected = TYPE_NEVER;
    for target in targets {
        if target.file != checker.file_id { return; }
        let view, signature = declared_callable_type(checker, contextual_callback_member(checker, target));
        if view.file != checker.file_id || signature.generic_count > 0 { return; }
        let result = declared_primitive_type(checker, declared_type_slice(view, signature.returns.start, signature.returns.end));
        if result == TYPE_UNKNOWN || result == TYPE_VOID || assignable(actual, result, checker.strict_null_checks) { return; }
        expected = union_types(expected, result);
    }
    if arrow.body < 0 && arrow.type_start == arrow.type_end && !assignable(actual, expected, checker.strict_null_checks) {
        seek_diagnostic(checker, source, expression_start(checker.expressions, arrow.left));
        report_type_mismatch(checker.diagnostics, path, checker.position, actual, expected);
        checker.failed = true;
        return;
    }
    // Show local signatures in declaration order, including for a reversed union.
    var ordered: DeclaredType[>..<] = [];
    ordered.append(targets);
    sort(ordered) { a, b => a.syntax.start < b.syntax.start }
    var wanted = Diagnostics {};
    var first = TYPE_UNKNOWN;
    var label = Span { start: 0, end: 0 };
    for target in ordered {
        let view, signature = declared_callable_type(checker, contextual_callback_member(checker, target));
        if wanted.text.len > 0 { wanted.text.append(" | "); }
        let node .= checker.type_members[target.syntax.start];
        let named = node.kind == TypeSyntaxKind.Name && target.syntax.start + 1 == target.syntax.end;
        if !named { wanted.text.push('('); }
        let start = wanted.text.len;
        if named { append_token(source, node.token, wanted.text); }
        else {
            let _, count = append_simple_signature(checker, source, signature, wanted);
            if count < 0 { return; }
        }
        if first == TYPE_UNKNOWN {
            first = declared_primitive_type(checker, declared_type_slice(view, signature.returns.start, signature.returns.end));
            label = Span { start: start, end: wanted.text.len };
        }
        if !named { wanted.text.push(')'); }
    }
    var supplied = Diagnostics {};
    let attribute = JsxAttributeType { part: -1, types: TYPE_UNKNOWN, result: actual };
    if !append_jsx_inferred_arrow(checker, source, checker.declarations, checker.expressions, index, attribute, supplied, context) { return; }
    report_assignment_difference(checker, source, path, offset, supplied.text, wanted.text, false);
    let message = checker.diagnostics;
    message.text.append("  Type '");
    message.text.append(supplied.text);
    message.text.append("' is not assignable to type '");
    message.text.append(wanted.text[label.start..label.end]);
    message.text.append("'.\n    Type '");
    append_type(message, actual);
    message.text.append("' is not assignable to type '");
    append_type(message, first);
    message.text.append("'.\n");
    append_union_mismatch(message, actual, first, false, "", "    ");
}

// A write to a variable initialized with a function gets its contextual
// parameters from the original signature, even after intervening writes.
fn inferred_write_callback(checker: Checker&, source: const u8[:], owner: i64, target: i64,
                           arrow: const Expression&) -> Span, i64 {
    let nodes = checker.expressions;
    let index = prior_variable_initializer(checker, source, nodes, owner, target, nodes[target].token.start, false);
    return initializer_callback(checker, source, index, arrow);
}

fn deferred_binding_return(checker: Checker&, source: const u8[:], arrow: const Expression&, fallback: bool = false) -> bool {
    if arrow.type_start < arrow.type_end || arrow.generator { return false; }
    let result = sole_return_expression(checker, arrow);
    if result < 0 { return fallback && arrow.body >= 0 && checker.statements[arrow.body].child < 0; }
    var index = ungroup(checker.expressions, result);
    if checker.expressions[index].kind == ExpressionKind.ConstAssertion {
        index = ungroup(checker.expressions, checker.expressions[index].left);
    }
    let value .= checker.expressions[index];
    if value.kind == ExpressionKind.Template && value.left < 0 && value.right < 0 { return true; }
    if value.kind == ExpressionKind.Unary && (spells(source, value.token, "-") || spells(source, value.token, "+")) {
        return checker.expressions[value.left].token.kind == TokenKind.Number;
    }
    return value.kind == ExpressionKind.Leaf &&
           (literal_type(source, value.token) != TYPE_UNKNOWN || spells(source, value.token, "undefined"));
}

fn binding_default_callback(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64, object: const Expression&,
                            property: Token, name: const u8[:], arrow: const Expression&) -> Span {
    let absent = Span { start: -1, end: -1 };
    let nodes = checker.expressions;
    let declaration .= checker.declarations[owner];
    let pattern = declaration.binding_pattern;
    if pattern < 0 || declaration.initializer < 0 || declaration.type_start != declaration.type_end ||
       nodes[pattern].kind != ExpressionKind.Object { return absent; }
    // Context can pass through a generic identity parameter, but cannot
    // flow into unrelated argument objects or nested literals.
    var input = ungroup(nodes, declaration.initializer);
    let direct = nodes[input].kind == ExpressionKind.Object;
    if nodes[input].kind == ExpressionKind.Call {
        input = generic_result_input(checker, source, nodes, owner, nodes[input]);
        if input < 0 { return absent; }
        input = ungroup(nodes, input);
    }
    if nodes[input].kind == ExpressionKind.ConstAssertion { input = ungroup(nodes, nodes[input].left); }
    if nodes[input].kind != ExpressionKind.Object || nodes[input].left != object.left { return absent; }
    var next = nodes[pattern].left;
    while next >= 0 {
        let item .= nodes[next];
        let key = binding_key_token(nodes, item);
        if key.kind != TokenKind.End && object_member_name(source, key) == name &&
           item.left >= 0 && nodes[item.left].kind == ExpressionKind.BindingDefault {
            let initial = ungroup(nodes, nodes[item.left].right);
            let context, _ = initializer_callback(checker, source, initial, arrow);
            if context.start < 0 || !checker.no_implicit_any { return context; }
            let fallback .= nodes[initial];
            if !deferred_binding_return(checker, source, fallback, true) { return context; }
            // Resolving the paired return types can re-enter the binding
            // initializer, as can formatting its type for an excess property.
            let cycle = deferred_binding_return(checker, source, arrow) &&
                        arrow_call_signature(checker, source, checker.declarations, nodes, arrow).count == context.end - context.start;
            var excess = false;
            if direct && !cycle && !has_object_rest_binding(source, nodes, pattern) {
                var field = object.left;
                while field >= 0 {
                    let entry .= nodes[field];
                    if entry.alternate < 0 && !spells(source, entry.token, "...") &&
                       !binding_contains_key(checker, source, owner, pattern, object_member_name(source, entry.token)) {
                        excess = true;
                        break;
                    }
                    field = entry.right;
                }
            }
            if cycle || excess {
                let binding = nodes[item.left].token;
                seek_diagnostic(checker, source, binding.start);
                report_circular_value(checker.diagnostics, path, checker.position, object_member_name(source, binding), true);
                if cycle {
                    seek_diagnostic(checker, source, property.start);
                    report_circular_value(checker.diagnostics, path, checker.position, name, true);
                }
                checker.failed = true;
            }
            return context;
        }
        next = item.right;
    }
    return absent;
}

fn initializer_callback(checker: Checker&, source: const u8[:], index: i64, arrow: const Expression&) -> Span, i64 {
    let empty = Span { start: -1, end: -1 };
    let nodes = checker.expressions;
    if index < 0 || nodes[index].kind != ExpressionKind.Arrow { return empty, -1; }
    let initial .= nodes[index];
    if initial.generic_start != initial.generic_end || initial.generator || arrow.generic_start != arrow.generic_end ||
       arrow.generator || initial.hoisted_function { return empty, -1; }
    let first = runtime_arrow_parameters(source, nodes, initial.right);
    var next = first;
    var count = 0;
    while next >= 0 {
        let param .= nodes[next];
        if param.rest || param.left == param.alternate || param.default_value >= 0 { return empty, -1; }
        count += 1;
        next = param.right;
    }
    let supplied = arrow_call_signature(checker, source, checker.declarations, nodes, arrow);
    if !supplied.known { return empty, -1; }
    if supplied.minimum > count { return empty, index; }
    let start = checker.imported_context_types.len;
    next = first;
    while next >= 0 {
        let param .= nodes[next];
        let annotation = Span { start: param.left, end: param.alternate };
        var value = CallbackParameter {};
        set_callback_annotation(checker, source, annotation, value, param.optional && checker.strict_null_checks);
        if !param.optional { insert(checker.callback_type_arguments, checker.imported_context_types.len, annotation); }
        checker.imported_context_types.push(value);
        next = param.right;
    }
    return Span { start: start, end: checker.imported_context_types.len }, index;
}

fn check_inferred_write_result(checker: Checker&, source: const u8[:], path: const u8[:], index: i64,
                               initial: i64, offset: i64, context: Span) {
    let arrow .= checker.expressions[index];
    let target .= checker.expressions[initial];
    if arrow.async_function || target.async_function || arrow.type_start < arrow.type_end { return; }
    var detail = Diagnostics {};
    var param = arrow.right;
    var formal = target.right;
    var typed = false;
    while param >= 0 && formal >= 0 {
        let item .= checker.expressions[param];
        let other .= checker.expressions[formal];
        if item.left != item.alternate {
            typed = true;
            if item.left + 1 != item.alternate || other.left + 1 != other.alternate { return; }
            if signature_atom_difference(checker, source, other.left, item.left, other.optional, item.optional,
                                         true, detail, false, item.token, other.token) { break; }
        }
        param = item.right;
        formal = other.right;
    }
    let expected = if target.type_start < target.type_end {
        resolve_annotation(checker, source, checker.declarations, checker.type_members, target.type_start, target.type_end)
    } else { checker.arrow_return_types[initial].types };
    let actual = checker.arrow_return_types[index].types;
    if expected == TYPE_UNKNOWN { return; }
    if context.start >= 0 && detail.text.len == 0 {
        if expected == TYPE_VOID || actual == TYPE_UNKNOWN || actual == TYPE_NEVER ||
           assignable(actual, expected, checker.strict_null_checks) { return; }
        if !typed && arrow.body < 0 {
            seek_diagnostic(checker, source, expression_start(checker.expressions, arrow.left));
            report_type_mismatch(checker.diagnostics, path, checker.position, actual, expected);
            checker.failed = true;
            return;
        }
        detail.text.append("  Type '");
        append_type(detail, actual);
        detail.text.append("' is not assignable to type '");
        append_type(detail, expected);
        detail.text.append("'.\n");
    }
    var wanted = Diagnostics {};
    let output = JsxAttributeType { part: -1, types: TYPE_UNKNOWN, result: expected };
    if !append_jsx_inferred_arrow(checker, source, checker.declarations, checker.expressions, initial, output, wanted) { return; }
    if context.start < 0 {
        let from = arrow_call_signature(checker, source, checker.declarations, checker.expressions, arrow);
        let to = arrow_call_signature(checker, source, checker.declarations, checker.expressions, target);
        report_callback_count_difference(checker, source, path, index, offset, wanted.text, from.minimum, to.count, false);
        return;
    }
    var supplied = Diagnostics {};
    let attribute = JsxAttributeType { part: -1, types: TYPE_UNKNOWN, result: actual, result_any: actual == TYPE_UNKNOWN };
    if !append_jsx_inferred_arrow(checker, source, checker.declarations, checker.expressions, index, attribute, supplied, context) { return; }
    report_assignment_difference(checker, source, path, offset, supplied.text, wanted.text, false);
    checker.diagnostics.text.append(detail.text);
}

fn assigned_method_result(checker: Checker&, view: DeclaredType, index: i64) -> u8 {
    let method .= checker.all_declarations[index];
    if method.type_start < method.type_end {
        return declared_primitive_type(checker, declared_type_slice(view, method.type_start, method.type_end));
    }
    if !method.static_member || view.file != checker.file_id || method.body < 0 ||
       method.async_function || method.generator { return TYPE_UNKNOWN; }
    let inferred = checker.values[index - checker.declaration_base].types;
    let types = if checker.strict_null_checks { inferred } else { inferred & ~TYPE_NULLISH };
    // A union result needs contextual selection among its constituents.
    if types == TYPE_UNKNOWN || (types & (types - 1)) != 0 { return TYPE_UNKNOWN; }
    return types;
}

fn check_assigned_member_result(checker: Checker&, source: const u8[:], path: const u8[:], index: i64, offset: i64,
                                arity: CallbackArityError, context: Span, indexed: bool = false,
                                mapped_result: DeclaredType = DeclaredType {}) {
    let arrow .= checker.expressions[index];
    if arrow.generator || arrow.generic_start < arrow.generic_end { return; }
    let view = arity.callable;
    let overloaded = arity.method_end > arity.method + 1;
    let too_many = arity.minimum > arity.maximum;
    var signature = CallableAnnotation {};
    var expected = TYPE_UNKNOWN;
    if arity.method < 0 {
        let callable, target = declared_callable_type(checker, view);
        if callable.file < 0 { return; }
        if too_many && !arrow.async_function {
            report_declared_callback_arity(checker, source, path, index, offset, callable, target, arity.minimum, arity.maximum);
            return;
        }
        if callable.file != checker.file_id || target.generic_count > 0 { return; }
        signature = target;
        let result = if mapped_result.file >= 0 { mapped_result }
                     else { declared_type_slice(callable, target.returns.start, target.returns.end) };
        expected = declared_primitive_type(checker, result);
    } else if !overloaded {
        expected = assigned_method_result(checker, view, arity.method);
    }
    let actual = checker.arrow_return_types[index].types;
    let mismatch = expected != TYPE_UNKNOWN && (too_many || expected != TYPE_VOID) && actual != TYPE_UNKNOWN &&
                   actual != TYPE_NEVER && (arrow.async_function || !assignable(actual, expected, checker.strict_null_checks));
    var detail = Diagnostics {};
    let conflict = !too_many && !overloaded && view.file == checker.file_id &&
                   assigned_parameter_conflict(checker, source, arrow, arity.method, signature, detail);
    if !too_many && !mismatch && !conflict { return; }
    var returned = Diagnostics {};
    var target_result = Diagnostics {};
    if mismatch && !conflict {
        append_type(target_result, expected);
        if arrow.async_function { returned.text.append("Promise<"); }
        append_type(returned, actual);
        if arrow.async_function { returned.text.push('>'); }
        if arrow.body < 0 && arrow.type_start == arrow.type_end {
            report_assignment_difference(checker, source, path, expression_start(checker.expressions, arrow.left),
                                         returned.text, target_result.text, false);
            return;
        }
    }
    var wanted = Diagnostics {};
    if indexed && view.syntax.start + 1 == view.syntax.end && checker.type_members[view.syntax.start].kind == TypeSyntaxKind.Name {
        let token = checker.type_members[view.syntax.start].token;
        wanted.text.append(source[token.start..token.end]);
    } else if arity.method < 0 {
        let _, count = append_simple_signature(checker, source, signature, wanted);
        if count < 0 { return; }
    } else {
        if overloaded { wanted.text.append("{ "); }
        for method in arity.method..max(arity.method_end, arity.method + 1) {
            if !append_assigned_method(checker, view, method, overloaded, wanted) { return; }
            if overloaded { wanted.text.append("; "); }
        }
        if overloaded { wanted.text.push('}'); }
    }
    if too_many {
        report_callback_count_difference(checker, source, path, index, offset, wanted.text, arity.minimum, arity.maximum, false, context);
        return;
    }
    var supplied = Diagnostics {};
    let attribute = JsxAttributeType { part: -1, types: TYPE_UNKNOWN, result: actual, result_any: actual == TYPE_UNKNOWN };
    if !append_jsx_inferred_arrow(checker, source, checker.declarations, checker.expressions, index, attribute, supplied, context) { return; }
    report_assignment_difference(checker, source, path, offset, supplied.text, wanted.text, false);
    if conflict { checker.diagnostics.text.append(detail.text); return; }
    checker.diagnostics.text.append("  Type '");
    checker.diagnostics.text.append(returned.text);
    checker.diagnostics.text.append("' is not assignable to type '");
    checker.diagnostics.text.append(target_result.text);
    checker.diagnostics.text.append("'.\n");
}

fn append_assigned_method(checker: Checker&, view: DeclaredType, index: i64, overloaded: bool, wanted: Diagnostics&) -> bool {
    let method .= checker.all_declarations[index];
    let text = declared_type_source(checker, view.file);
    let base = checker.parsed_files[view.file].parameters.start;
    wanted.text.push('(');
    for &parameter, i in checker.all_parameters[base + method.parameter_start..base + method.parameter_end] {
        if parameter.optional || parameter.rest || parameter.binding >= 0 || parameter.default_value >= 0 ||
           spells(text, parameter.name, "this") { return false; }
        if i > 0 { wanted.text.append(", "); }
        append_token(text, parameter.name, wanted.text);
        wanted.text.append(": ");
        if !append_declared_atom(checker, view, Span { start: parameter.type_start, end: parameter.type_end }, wanted) { return false; }
    }
    wanted.text.append(if overloaded { "): " } else { ") => " });
    if method.type_start == method.type_end {
        let result = assigned_method_result(checker, view, index);
        if result == TYPE_UNKNOWN { return false; }
        append_type(wanted, result);
        return true;
    }
    return append_declared_atom(checker, view, Span { start: method.type_start, end: method.type_end }, wanted);
}

fn report_callback_count_difference(checker: Checker&, source: const u8[:], path: const u8[:], index: i64, offset: i64,
                                     wanted: const u8[:], minimum: i64, maximum: i64, argument: bool,
                                     context: Span = Span { start: -1, end: -1 }) {
    let actual = checker.arrow_return_types[index].types;
    var supplied = Diagnostics {};
    let attribute = JsxAttributeType { part: -1, types: TYPE_UNKNOWN, result: actual, result_any: actual == TYPE_UNKNOWN };
    if !append_jsx_inferred_arrow(checker, source, checker.declarations, checker.expressions, index, attribute, supplied, context) { return; }
    report_assignment_difference(checker, source, path, offset, supplied.text, wanted, argument);
    append_callback_count_difference(checker, minimum, maximum);
}

fn append_callback_count_difference(checker: Checker&, minimum: i64, maximum: i64) {
    checker.diagnostics.text.append("  Target signature provides too few arguments. Expected ");
    format(checker.diagnostics.text, minimum);
    checker.diagnostics.text.append(" or more, but got ");
    format(checker.diagnostics.text, maximum);
    checker.diagnostics.text.append(".\n");
}

fn collect_callback_binding(source: const u8[:], expressions: const Expression[:], first: i64,
                            object: bool, type_only: bool, order: i64[>..<]&) -> bool {
    var members: i64[>..<] = [];
    var next = first;
    while next >= 0 {
        let item .= expressions[next];
        if item.left < 0 || spells(source, item.token, "...") ||
           (object && (item.alternate >= 0 || item.token.kind != TokenKind.Identifier)) { return false; }
        members.push(next);
        next = item.right;
    }
    if object && type_only {
        sort(members) { a, b => compare(object_member_name(source, expressions[a].token),
                                        object_member_name(source, expressions[b].token)) < 0 }
    }
    order.append(members);
    return true;
}

// The binding name keeps source order, while its anonymous object type
// displays sorted keys. A default makes the corresponding property optional.
recursive fn append_callback_binding(checker: Checker&, source: const u8[:], pattern: i64, order: i64[>..<]&,
                                     display: Diagnostics&, type_only: bool, remaining: i64) -> bool {
    if remaining <= 0 { return false; }
    let expressions = checker.expressions;
    let binding .= expressions[pattern];
    if binding.kind == ExpressionKind.Leaf {
        if type_only { display.text.append("any"); }
        else { append_token(source, binding.token, display.text); }
        return true;
    }
    let object = binding.kind == ExpressionKind.Object;
    if !object && (binding.kind != ExpressionKind.Array || binding.left < 0) { return false; }
    let start = order.len;
    if !collect_callback_binding(source, expressions, binding.left, object, type_only, order) { return false; }
    let count = order.len - start;
    display.text.push(if object { '{' } else { '[' });
    for i in count {
        let item .= expressions[order[start + i]];
        let node .= expressions[item.left];
        let optional = node.kind == ExpressionKind.BindingDefault;
        let child = if optional { node.left } else { item.left };
        if object {
            if i > 0 && !type_only { display.text.push(','); }
            display.text.push(' ');
            append_token(source, item.token, display.text);
            if !type_only && expressions[child].kind == ExpressionKind.Leaf &&
               spells(source, expressions[child].token, object_member_name(source, item.token)) { continue; }
            if type_only && optional { display.text.push('?'); }
            display.text.append(": ");
        } else if i > 0 { display.text.append(", "); }
        if type_only && optional {
            let types = binding_default_type(source, expressions, node.right, TYPE_UNKNOWN);
            if types != TYPE_STRING && types != TYPE_BOOLEAN && types != TYPE_NUMBER { return false; }
            let nullable = checker.strict_null_checks && !checker.exact_optional_property_types;
            if !object && nullable { display.text.push('('); }
            append_type(display, types);
            if nullable { display.text.append(" | undefined"); }
            if !object { display.text.append(if nullable { ")?" } else { "?" }); }
        } else if !append_callback_binding(checker, source, child, order, display, type_only, remaining - 1) { return false; }
        if object && type_only { display.text.push(';'); }
    }
    order.resize(start);
    if object && count > 0 { display.text.push(' '); }
    display.text.push(if object { '}' } else { ']' });
    return true;
}

fn callback_rest_fields(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                        base: Span, element: Span, detail: Diagnostics&) -> bool {
    let nodes = checker.type_members;
    let a, _ = named_annotation_origin(checker, source, base.start, nodes[base.start]);
    let b, _ = named_annotation_origin(checker, source, element.start, nodes[element.start]);
    if a == b { return false; }
    if comparison_class(checker, source, a, base) >= 0 && comparison_class(checker, source, b, element) >= 0 {
        let fields = compare_class_fields(checker, source, a, b);
        if fields.count == 0 || fields.restriction.supplied >= 0 || fields.incompatible >= 0 { return false; }
        let shown = if fields.count > 5 { 4 } else { fields.count };
        detail.text.append("  ");
        report_missing_required_properties(detail, path, checker.position, class_display_name(checker, a),
            class_display_name(checker, b), source, fields.missing[..shown], fields.count - shown, true);
        return true;
    }
    let supplied = simple_interface_record(checker, source, owner, base);
    let required = simple_interface_record(checker, source, owner, element);
    if supplied.interface_index < 0 || required.interface_index < 0 ||
       merged_assignment_record(checker, source, supplied) || merged_assignment_record(checker, source, required) {
        return false;
    }
    let wanted = interface_assignment_fields(checker, source, supplied, required);
    return check_missing_record_fields(checker, source, path, supplied, wanted, -1, Span { start: 0, end: 0 },
                                       true, false, true, false, RecordContainer {}, -1, detail);
}

// A union of arrays of keys and arrays of records containing keys has two
// possible element projections. Adding undefined to the target prevents a
// direct match between the source and target instantiations of the alias.
fn ambiguous_key_arrays(checker: Checker&, source: const u8[:], index: i64) -> bool {
    let alias .= checker.declarations[index];
    if !alias.alias || alias.generic_count != 1 { return false; }
    let nodes = checker.type_members;
    let generic = Span { start: alias.generic_start, end: alias.generic_end };
    var plain = false;
    var wrapped = false;
    var at = alias.type_start;
    while at < alias.type_end {
        let next = nodes[at].end;
        if nodes[at].intersection || next <= at || next > alias.type_end { return false; }
        let element = array_element_annotation(checker, source, at, next);
        if type_parameter_index(source, nodes, generic, element) == 0 {
            if plain { return false; }
            plain = true;
        } else {
            let first = element.start;
            if wrapped || first + 3 != element.end || nodes[first].kind != TypeSyntaxKind.Object ||
               nodes[first + 1].kind != TypeSyntaxKind.ObjectProperty || nodes[first + 1].optional ||
               type_parameter_index(source, nodes, generic, Span { start: first + 2, end: element.end }) != 0 {
                return false;
            }
            wrapped = true;
        }
        at = next;
    }
    return plain && wrapped;
}

// With no covariant key candidate, a nullable callback parameter infers
// a type outside the constraint. Check the callback against the fallback
// constraint, retaining the supplied parameter names and literal union.
fn check_constrained_callback_record(checker: Checker&, source: const u8[:], path: const u8[:],
                                     owner: i64, target: i64, generic: Span, context: Span, value: i64) -> bool {
    let nodes = checker.type_members;
    let expressions = checker.expressions;
    let object .= expressions[ungroup(expressions, value)];
    if owner < 0 || !checker.strict_null_checks || object.kind != ExpressionKind.Object || object.object_spread ||
       generic.start + 2 != generic.end || nodes[generic.start].base_end != generic.end ||
       !signature_atom(checker, Span { start: generic.start + 1, end: generic.end }) ||
       context.start + 2 != context.end || nodes[context.start].kind != TypeSyntaxKind.Generic ||
       nodes[context.start].base_end != context.end || nodes[context.start].keyof ||
       type_parameter_index(source, nodes, generic, Span { start: context.start + 1, end: context.end }) != 0 {
        return false;
    }
    let bound = primitive_type(source, nodes[generic.start + 1].token);
    if bound != TYPE_STRING && bound != TYPE_NUMBER { return false; }
    let index = local_record_declaration(checker, source, context, target);
    if index < 0 { return false; }
    let props .= checker.declarations[index];
    if props.generic_count != 1 || (!props.alias && !props.interface_type) ||
       multiple_named_interfaces(checker, object_member_name(source, props.name)) { return false; }
    let params = Span { start: props.generic_start, end: props.generic_end };
    var fields = declaration_type_shape(nodes, props);
    if !props.interface_type {
        if fields.start >= fields.end || nodes[fields.start].kind != TypeSyntaxKind.Object ||
           nodes[fields.start].base_end != fields.end { return false; }
        fields.start += 1;
    }
    var callback = -1;
    var options = -1;
    var at = fields.start;
    while at < fields.end {
        let item .= nodes[at];
        if item.kind != TypeSyntaxKind.ObjectProperty || item.end <= at + 1 ||
           item.token.kind != TokenKind.Identifier { return false; }
        if nodes[at + 1].kind == TypeSyntaxKind.Function {
            if callback >= 0 || item.optional || !scan_spells(source, item.token.end, ":") { return false; }
            callback = at;
        } else {
            if options >= 0 { return false; }
            options = at;
        }
        at = item.end;
    }
    if callback < 0 || options < 0 { return false; }
    var entry = -1;
    var supplied = Span { start: 0, end: 0 };
    var data = Span { start: 0, end: 0 };
    var next = object.left;
    while next >= 0 {
        let item .= expressions[next];
        if item.left < 0 || item.alternate >= 0 || item.token.kind != TokenKind.Identifier { return false; }
        let input = ungroup(expressions, item.left);
        if expressions[input].kind != ExpressionKind.Leaf || expressions[input].token.kind != TokenKind.Identifier {
            return false;
        }
        let annotation = literal_reference_annotation(checker, source, owner, input);
        if annotation.start >= annotation.end { return false; }
        let name = object_member_name(source, item.token);
        if spells(source, nodes[callback].token, name) && entry < 0 {
            supplied = annotation;
            entry = next;
        } else if spells(source, nodes[options].token, name) && data.start == data.end {
            data = annotation;
        } else { return false; }
        next = item.right;
    }
    if entry < 0 || nodes[supplied.start].kind != TypeSyntaxKind.Function ||
       nodes[supplied.start].end != supplied.end { return false; }
    let expected = Span { start: callback + 1, end: nodes[callback].end };
    let from = unary_callback_formal(checker, source, TypeView { syntax: supplied, owner: owner }).syntax;
    let to = unary_callback_formal(checker, source, TypeView { syntax: expected, owner: index }).syntax;
    if from.start >= from.end || type_parameter_index(source, nodes, params, to) != 0 ||
       from.end + 1 != supplied.end || to.end + 1 != expected.end ||
       !spells(source, nodes[from.end].token, "void") || !spells(source, nodes[to.end].token, "void") { return false; }
    let null_only = from.start + 1 == from.end && spells(source, nodes[from.start].token, "null");
    var nullish: u8 = 0;
    if !null_only {
        if from.start + 1 >= from.end || nodes[from.start].end != from.start + 1 || nodes[from.start].keyof ||
           nodes[from.start].kind != TypeSyntaxKind.Name { return false; }
        for i in from.start + 1..from.end {
            let kind = primitive_type(source, nodes[i].token);
            if nodes[i].intersection || nodes[i].end != i + 1 || nodes[i].keyof ||
               (kind != TYPE_NULL && kind != TYPE_UNDEFINED) { return false; }
            nullish |= kind;
        }
    }
    if data.start < data.end {
        let option = options + 1;
        let end = nodes[options].end;
        let nullable = option + 3 == end && !nodes[option + 2].intersection &&
                       spells(source, nodes[option + 2].token, "undefined");
        if (!nullable && (option + 2 != end || !nodes[options].optional || checker.exact_optional_property_types)) ||
           nodes[option].kind != TypeSyntaxKind.Generic || nodes[option].base_end != option + 2 ||
           type_parameter_index(source, nodes, params, Span { start: option + 1, end: option + 2 }) != 0 ||
           data.start + 2 != data.end || nodes[data.start].kind != TypeSyntaxKind.Generic ||
           nodes[data.start].base_end != data.end || nodes[data.start + 1].kind != TypeSyntaxKind.Name ||
           (!null_only && !spells(source, nodes[data.start + 1].token, object_member_name(source, nodes[from.start].token))) {
            return false;
        }
        let collection = local_record_declaration(checker, source, data, owner);
        if collection < 0 || collection != local_record_declaration(checker, source, Span { start: option, end: option + 2 }, index) ||
           !ambiguous_key_arrays(checker, source, collection) { return false; }
    } else if !nodes[options].optional { return false; }
    // A single literal key is inferred directly from the array. Without
    // that argument the callback alone still falls back to the constraint.
    var literal = Diagnostics {};
    if !null_only || data.start < data.end {
        let site = if null_only { data.start + 1 } else { from.start };
        let key = local_record_declaration(checker, source, Span { start: site, end: site + 1 }, owner);
        if key < 0 { return false; }
        let alias .= checker.declarations[key];
        let domain = Span { start: alias.type_start, end: alias.type_end };
        if !alias.alias || alias.generic_count != 0 || domain.start >= domain.end { return false; }
        if domain.start + 1 == domain.end {
            let token = nodes[domain.start].token;
            if literal_type(source, token) == bound {
                if (!null_only && data.start < data.end) || !append_assignment_literal(source, token, literal) { return false; }
            } else if !null_only || primitive_type(source, token) != bound { return false; }
        } else if bound == TYPE_STRING {
            if !string_literal_union_annotation(source, nodes, domain.start, domain.end) { return false; }
        } else if !numeric_literal_union(checker, source, domain) || reduce_numeric_union(checker, source, domain) != domain {
            return false;
        }
    }
    var input = Diagnostics {};
    if !null_only && literal.text.len > 0 { input.text.append(literal.text); }
    else { append_token(source, nodes[from.start].token, input.text); }
    if (nullish & TYPE_NULL) != 0 { input.text.append(" | null"); }
    if (nullish & TYPE_UNDEFINED) != 0 { input.text.append(" | undefined"); }
    let inferred: const u8[:] = if null_only && literal.text.len > 0 { literal.text[..] } else { primitive_name(bound) };
    let rejected: const u8[:] = if !null_only && literal.text.len > 0 { literal.text[..] } else { input.text[..] };
    var actual = Diagnostics {};
    var required = Diagnostics {};
    let a = nodes[from.start - 1].token;
    let b = nodes[to.start - 1].token;
    append_unary_candidate(source, a, input.text, "void", actual);
    append_unary_candidate(source, b, inferred, "void", required);
    report_assignment_difference(checker, source, path, expressions[entry].token.start, actual.text, required.text, false);
    append_parameter_conflict(source, a, b, checker.diagnostics);
    checker.diagnostics.text.append("  ");
    append_assignment_detail(checker.diagnostics, inferred, rejected);
    return true;
}

// A contextual rest drawn from an enclosing array parameter can be
// empty. Required callback positions beyond the fixed prefix therefore
// cannot be guaranteed, even though their indexed types are known.
fn check_open_callback_tail(checker: Checker&, source: const u8[:], path: const u8[:], context: Span,
                            value: i64, offset: i64) -> bool {
    let nodes = checker.type_members;
    let expressions = checker.expressions;
    let arrow .= expressions[value];
    if !checker.strict_function_types || context.start < 0 || context.start >= context.end ||
       nodes[context.start].kind != TypeSyntaxKind.Function || nodes[context.start].end != context.end ||
       arrow.body < 0 || arrow.right < 0 || arrow.async_function || arrow.generator ||
       arrow.type_start != arrow.type_end || arrow.generic_start != arrow.generic_end ||
       checker.statements[arrow.body].child >= 0 { return false; }
    let signature = callable_annotation(checker, source, context.start, context.end);
    let at = signature.parameters.start;
    if signature.generic_count != 0 || at + 4 != signature.parameters.end || nodes[at].end != at + 2 ||
       nodes[at].rest || nodes[at].optional || !nodes[at + 2].rest || spells(source, nodes[at].token, "this") ||
       !signature_atom(checker, signature.returns) || !spells(source, nodes[signature.returns.start].token, "void") ||
       !signature_atom(checker, Span { start: at + 1, end: at + 2 }) { return false; }
    let generic = assignment_type_parameter(checker, source, at + 3, at + 4);
    if generic < 0 { return false; }
    let bound = parameter_constraint(checker, generic);
    if bound.start + 2 != bound.end || nodes[bound.start].kind != TypeSyntaxKind.Name ||
       nodes[bound.start + 1].kind != TypeSyntaxKind.ArraySuffix { return false; }
    let head .= expressions[arrow.right];
    if head.right < 0 || head.rest || head.optional || head.binding >= 0 || head.default_value >= 0 ||
       head.left != head.alternate { return false; }
    var tail = Diagnostics {};
    let name = nodes[at + 3].token;
    var next = head.right;
    var required = 0;
    var rest = false;
    while next >= 0 {
        let param .= expressions[next];
        if param.optional || param.binding >= 0 || param.default_value >= 0 ||
           param.left != param.alternate || param.token.kind != TokenKind.Identifier { return false; }
        if required > 0 { tail.text.append(", "); }
        if param.rest { tail.text.append("..."); }
        append_token(source, param.token, tail.text);
        tail.text.append(": ");
        append_token(source, name, tail.text);
        if param.rest {
            if next != head.right && param.right < 0 { rest = true; }
            else { return false; }
            tail.text.append("[number][]");
        } else {
            tail.text.push('[');
            format(tail.text, required);
            tail.text.push(']');
            required += 1;
        }
        next = param.right;
    }
    if required == 0 { return false; }
    var supplied = Diagnostics {};
    var expected = Diagnostics {};
    supplied.text.push('(');
    append_token(source, head.token, supplied.text);
    supplied.text.append(": ");
    append_token(source, nodes[at + 1].token, supplied.text);
    supplied.text.append(", ");
    supplied.text.append(tail.text);
    supplied.text.append(") => void");
    expected.text.push('(');
    append_token(source, nodes[at].token, expected.text);
    expected.text.append(": ");
    append_token(source, nodes[at + 1].token, expected.text);
    expected.text.append(", ...");
    append_token(source, nodes[at + 2].token, expected.text);
    expected.text.append(": ");
    append_token(source, name, expected.text);
    expected.text.append(") => void");
    report_assignment_difference(checker, source, path, offset, supplied.text, expected.text, true);
    let message = checker.diagnostics;
    append_parameter_conflict(source, expressions[head.right].token, nodes[at + 2].token, message);
    message.text.append("    Type '");
    append_token(source, name, message.text);
    message.text.append("' is not assignable to type '[");
    message.text.append(tail.text);
    message.text.append("]'.\n      Type '");
    append_token(source, nodes[bound.start].token, message.text);
    message.text.append("[]' is not assignable to type '[");
    message.text.append(tail.text);
    message.text.append("]'.\n");
    if rest { message.text.append("        Source provides no match for required element at position 0 in target.\n"); }
    else {
        message.text.append("        Target requires ");
        format(message.text, required);
        message.text.append(" element(s) but source may have fewer.\n");
    }
    return true;
}

// When a fixed parameter still needs contextual typing, a trailing rest
// annotation does not infer a narrower element type for the entire callback.
// Check it against the first remaining parameter, including a repeated rest.
fn check_partial_rest_callback(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                               generic: Span, context: Span, value: i64, offset: i64) -> bool {
    let nodes = checker.type_members;
    let index = ungroup(checker.expressions, value);
    let arrow .= checker.expressions[index];
    if !checker.strict_function_types || arrow.kind != ExpressionKind.Arrow || arrow.generator || arrow.async_function ||
       arrow.body < 0 || arrow.right < 0 || arrow.type_start != arrow.type_end || arrow.generic_start != arrow.generic_end ||
       index >= checker.arrow_return_types.len || checker.arrow_return_types[index].types != TYPE_VOID ||
       generic.start + 2 != generic.end || nodes[generic.start].end != generic.end ||
       context.start >= context.end || nodes[context.start].kind != TypeSyntaxKind.Function ||
       nodes[context.start].end != context.end || spells(source, nodes[context.start].token, "new") { return false; }
    let bound = parameter_constraint(checker, generic.start);
    if !signature_atom(checker, bound) { return false; }
    let signature = callable_annotation(checker, source, context.start, context.end);
    if !signature_atom(checker, signature.returns) || !spells(source, nodes[signature.returns.start].token, "void") {
        return false;
    }
    var formal = signature.parameters.start;
    while formal < signature.parameters.end {
        let param .= nodes[formal];
        let end = if param.rest { param.end - 1 } else { param.end };
        if param.optional || type_parameter_index(source, nodes, generic, Span { start: formal + 1, end: end }) != 0 ||
           (param.rest && (param.end != signature.parameters.end || nodes[end].kind != TypeSyntaxKind.ArraySuffix)) {
            return false;
        }
        formal = param.end;
    }
    formal = signature.parameters.start;
    var supplied = Diagnostics {};
    supplied.text.push('(');
    var untyped = false;
    var next = arrow.right;
    while next >= 0 && formal < signature.parameters.end {
        let item .= checker.expressions[next];
        if item.optional || item.binding >= 0 || item.default_value >= 0 || spells(source, item.token, "this") { return false; }
        if item.rest { break; }
        if item.left == item.alternate { untyped = true; }
        else if item.left + 1 != item.alternate ||
                !spells(source, nodes[item.left].token, object_member_name(source, nodes[bound.start].token)) { return false; }
        append_token(source, item.token, supplied.text);
        supplied.text.append(": ");
        append_token(source, nodes[bound.start].token, supplied.text);
        supplied.text.append(", ");
        next = item.right;
        if !nodes[formal].rest { formal = nodes[formal].end; }
    }
    if !untyped || next < 0 || formal >= signature.parameters.end { return false; }
    let rest .= checker.expressions[next];
    let element = Span { start: rest.left, end: rest.left + 1 };
    if !rest.rest || rest.right >= 0 || rest.left + 2 != rest.alternate ||
       nodes[element.end].kind != TypeSyntaxKind.ArraySuffix || !signature_atom(checker, element) { return false; }
    var detail = Diagnostics {};
    if !callback_rest_fields(checker, source, path, owner, bound, element, detail) { return false; }
    supplied.text.append("...");
    append_token(source, rest.token, supplied.text);
    supplied.text.append(": ");
    append_token(source, nodes[element.start].token, supplied.text);
    supplied.text.append("[]) => void");
    var wanted = Diagnostics {};
    let _, count = append_simple_signature(checker, source, signature, wanted, false, true,
                                           SignatureScope { uninferred: generic });
    if count < 0 { return false; }
    report_assignment_difference(checker, source, path, offset, supplied.text, wanted.text, true);
    append_parameter_conflict(source, rest.token, nodes[formal].token, checker.diagnostics);
    checker.diagnostics.text.append(detail.text);
    return true;
}

fn unary_candidate(checker: Checker&, source: const u8[:], syntax: Span, display: Diagnostics&) -> u8, u8 {
    let nodes = checker.type_members;
    if syntax.start >= syntax.end || nodes[syntax.start].kind != TypeSyntaxKind.Function {
        return TYPE_UNKNOWN, TYPE_UNKNOWN;
    }
    let signature = callable_annotation(checker, source, syntax.start, syntax.end);
    let p = signature.parameters.start;
    if p + 2 != signature.parameters.end || nodes[p].optional || nodes[p].rest ||
       !signature_atom(checker, Span { start: p+1, end: nodes[p].end }) ||
       !signature_atom(checker, signature.returns) { return TYPE_UNKNOWN, TYPE_UNKNOWN; }
    let input = primitive_type(source, nodes[p+1].token);
    let result = primitive_type(source, nodes[signature.returns.start].token);
    if (input != TYPE_NUMBER && input != TYPE_STRING && input != TYPE_BOOLEAN) ||
       (result != TYPE_NUMBER && result != TYPE_STRING && result != TYPE_BOOLEAN) { return TYPE_UNKNOWN, TYPE_UNKNOWN; }
    let _, count = append_simple_signature(checker, source, signature, display);
    if count != 1 { return TYPE_UNKNOWN, TYPE_UNKNOWN; }
    return input, result;
}

fn unary_arrow_parameter(expressions: const Expression[:], arrow: const Expression&) -> i64 {
    if arrow.kind != ExpressionKind.Arrow || arrow.generator || arrow.async_function || arrow.right < 0 ||
       arrow.generic_start != arrow.generic_end || arrow.type_start != arrow.type_end || arrow.body >= 0 ||
       arrow.left < 0 { return -1; }
    let parameter .= expressions[arrow.right];
    if parameter.right >= 0 || parameter.optional || parameter.rest || parameter.default_value >= 0 ||
       parameter.binding >= 0 || parameter.left >= parameter.alternate { return -1; }
    return arrow.right;
}

fn append_unary_candidate(source: const u8[:], parameter: Token, input: const u8[:], output: const u8[:],
                          display: Diagnostics&) {
    display.text.push('(');
    append_token(source, parameter, display.text);
    display.text.append(": ");
    display.text.append(input);
    display.text.append(") => ");
    display.text.append(output);
}

// For (A, (A) => B, (A) => B), the seed and the two annotated callback
// inputs contribute candidates for A. Compare those before checking B.
fn check_paired_callback_candidates(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                                    call: const Expression&, first_formal: Token, last_formal: Token) {
    let expressions = checker.expressions;
    let seed = pipeline_argument(expressions, call, 0);
    if expressions[seed].kind != ExpressionKind.Leaf || expressions[seed].token.kind != TokenKind.Identifier { return; }
    let left .= expressions[pipeline_argument(expressions, call, 1)];
    let right .= expressions[pipeline_argument(expressions, call, 2)];
    let a = unary_arrow_parameter(expressions, left);
    let b = unary_arrow_parameter(expressions, right);
    if a < 0 || b < 0 { return; }
    let first .= expressions[a];
    let last .= expressions[b];
    var direct = Diagnostics {};
    var earlier = Diagnostics {};
    var later = Diagnostics {};
    let domain, initial = unary_candidate(checker, source, literal_reference_annotation(checker, source, owner, seed), direct);
    if domain == TYPE_UNKNOWN { return; }
    let domain_a, one = unary_candidate(checker, source, Span { start: first.left, end: first.alternate }, earlier);
    let domain_b, two = unary_candidate(checker, source, Span { start: last.left, end: last.alternate }, later);
    if domain_a != domain || domain_b != domain { return; }
    let returned .= expressions[ungroup(expressions, left.left)];
    let other .= expressions[ungroup(expressions, right.left)];
    if other.kind != ExpressionKind.Leaf { return; }
    let output = literal_type(source, other.token);
    if output != TYPE_NUMBER && output != TYPE_STRING && output != TYPE_BOOLEAN { return; }
    var inferred = Diagnostics {};
    if returned.kind == ExpressionKind.Arrow {
        // A callback returned as the candidate for B retains its literal result.
        let inner = unary_arrow_parameter(expressions, returned);
        if inner < 0 { return; }
        let item .= expressions[inner];
        let result .= expressions[ungroup(expressions, returned.left)];
        if result.kind != ExpressionKind.Leaf { return; }
        let types = literal_type(source, result.token);
        if types != TYPE_NUMBER && types != TYPE_STRING && types != TYPE_BOOLEAN { return; }
        var parameter = Diagnostics {};
        if !append_signature_atom(checker, source, Span { start: item.left, end: item.alternate }, parameter) { return; }
        var literal = Diagnostics {};
        append_numeric_or_literal(source, result.token, false, literal);
        if literal.text.len == 0 { return; }
        append_unary_candidate(source, item.token, parameter.text, literal.text, inferred);
    } else {
        if returned.kind != ExpressionKind.Leaf { return; }
        let types = literal_type(source, returned.token);
        if types != TYPE_NUMBER && types != TYPE_STRING && types != TYPE_BOOLEAN { return; }
        if one == initial && two == initial && types == output { return; }
        append_type(inferred, types);
    }
    if checker.strict_function_types && initial != one && initial != two {
        let expected: const u8[:] = if one == two { later.text[..] } else { earlier.text[..] };
        report_assignment_difference(checker, source, path, expressions[call.right].token.start, direct.text, expected, true);
        append_assignment_detail(checker.diagnostics, primitive_name(initial), primitive_name(one));
        return;
    }
    // Bivariant inference retains the last equivalent candidate, including
    // its parameter names. Strict inference prefers the direct argument.
    let input: const u8[:] = if checker.strict_function_types { direct.text[..] } else if two == initial { later.text[..] }
                             else if one == initial { earlier.text[..] } else { direct.text[..] };
    let use_first = one != initial;
    let supplied_input: const u8[:] = if use_first { earlier.text[..] } else { later.text[..] };
    let name = if use_first { first.token } else { last.token };
    let formal = if use_first { first_formal } else { last_formal };
    let arg = expressions[call.right].right;
    let offset = expressions[if use_first { arg } else { expressions[arg].right }].token.start;
    var actual = Diagnostics {};
    var expected = Diagnostics {};
    append_unary_candidate(source, name, supplied_input, if use_first { inferred.text[..] } else { primitive_name(output) }, actual);
    append_unary_candidate(source, formal, input, inferred.text, expected);
    report_assignment_difference(checker, source, path, offset, actual.text, expected.text, true);
    if use_first || two != initial {
        append_parameter_conflict(source, name, formal, checker.diagnostics);
        checker.diagnostics.text.append("  ");
        append_assignment_detail(checker.diagnostics, input, supplied_input);
        checker.diagnostics.text.append("    ");
        append_assignment_detail(checker.diagnostics, primitive_name(initial), primitive_name(if use_first { one } else { two }));
    } else {
        append_assignment_detail(checker.diagnostics, primitive_name(output), inferred.text);
    }
}

// For (x: A, f: (p: A) => B, y: B), a context-sensitive callback is
// checked after the direct arguments have supplied their candidates.
// An explicit callback parameter can instead fix A contravariantly.
fn check_direct_callback_candidates(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                                    call: const Expression&, start: i64, generic: Span) {
    let nodes = checker.type_members;
    if generic.start + 2 != generic.end || nodes[generic.start].end != generic.start + 1 { return; }
    let left .= checker.parameters[start];
    let middle .= checker.parameters[start+1];
    if left.optional || middle.optional || left.default_value >= 0 || middle.default_value >= 0 ||
       type_parameter_index(source, nodes, generic, Span { start: left.type_start, end: left.type_end }) != 0 ||
       middle.type_start >= middle.type_end || nodes[middle.type_start].kind != TypeSyntaxKind.Function { return; }
    let signature = callable_annotation(checker, source, middle.type_start, middle.type_end);
    let p = signature.parameters.start;
    if p >= signature.parameters.end || nodes[p].optional || nodes[p].rest || nodes[p].end != signature.parameters.end ||
       type_parameter_index(source, nodes, generic, Span { start: p+1, end: signature.parameters.end }) != 0 ||
       type_parameter_index(source, nodes, generic, signature.returns) != 1 { return; }
    if call.alternate == 3 {
        let last .= checker.parameters[start+2];
        if last.optional || last.default_value >= 0 { return; }
        if last.type_start < last.type_end && nodes[last.type_start].kind == TypeSyntaxKind.Function {
            let other = callable_annotation(checker, source, last.type_start, last.type_end);
            let q = other.parameters.start;
            if q < other.parameters.end && !nodes[q].optional && !nodes[q].rest && nodes[q].end == other.parameters.end &&
               type_parameter_index(source, nodes, generic, Span { start: q+1, end: other.parameters.end }) == 0 &&
               type_parameter_index(source, nodes, generic, other.returns) == 1 {
                check_paired_callback_candidates(checker, source, path, owner, call, nodes[p].token, nodes[q].token);
            }
            return;
        }
        if type_parameter_index(source, nodes, generic, Span { start: last.type_start, end: last.type_end }) != 1 { return; }
    }
    let expressions = checker.expressions;
    let first = pipeline_argument(expressions, call, 0);
    let arrow .= expressions[pipeline_argument(expressions, call, 1)];
    if expressions[first].kind != ExpressionKind.Leaf || arrow.kind != ExpressionKind.Arrow ||
       arrow.async_function || arrow.generator || arrow.right < 0 || arrow.type_start != arrow.type_end ||
       arrow.generic_start != arrow.generic_end { return; }
    let input = literal_type(source, expressions[first].token);
    if input != TYPE_NUMBER && input != TYPE_STRING && input != TYPE_BOOLEAN { return; }
    let parameter .= expressions[arrow.right];
    if parameter.right >= 0 || parameter.binding >= 0 || parameter.rest || parameter.optional ||
       parameter.default_value >= 0 { return; }
    if parameter.left < parameter.alternate {
        if checker.strict_function_types && assignment_type_parameter(checker, source, parameter.left, parameter.alternate) >= 0 {
            check_parameter_assignment(checker, source, path, owner, parameter.left, parameter.alternate,
                                       first, input, expressions[call.right].token.start, false, true);
        }
        return;
    }
    if call.alternate != 3 { return; }
    let result = sole_return_expression(checker, arrow);
    if result < 0 { return; }
    let returned .= expressions[ungroup(expressions, result)];
    let candidate .= expressions[pipeline_argument(expressions, call, 2)];
    if returned.kind != ExpressionKind.Leaf || candidate.kind != ExpressionKind.Leaf { return; }
    let output = literal_type(source, returned.token);
    let target = literal_type(source, candidate.token);
    if output == target || (output != TYPE_NUMBER && output != TYPE_STRING && output != TYPE_BOOLEAN) ||
       (target != TYPE_NUMBER && target != TYPE_STRING && target != TYPE_BOOLEAN) { return; }
    var literal = Diagnostics {};
    append_numeric_or_literal(source, candidate.token, false, literal);
    if literal.text.len == 0 { return; }
    if arrow.body < 0 {
        report_assignment_difference(checker, source, path, expression_start(expressions, result), primitive_name(output), literal.text, false);
        return;
    }
    var supplied = Diagnostics {};
    var expected = Diagnostics {};
    supplied.text.push('(');
    append_token(source, parameter.token, supplied.text);
    supplied.text.append(": ");
    append_type(supplied, input);
    supplied.text.append(") => ");
    append_type(supplied, output);
    expected.text.push('(');
    append_token(source, nodes[p].token, expected.text);
    expected.text.append(": ");
    append_type(expected, input);
    expected.text.append(") => ");
    expected.text.append(literal.text);
    let offset = expressions[expressions[call.right].right].token.start;
    report_assignment_difference(checker, source, path, offset, supplied.text, expected.text, true);
    append_assignment_detail(checker.diagnostics, primitive_name(output), literal.text);
}

// An unannotated binding pattern does not supply an inference candidate
// for a naked type parameter in the callback's input position.
fn check_binding_callback_input(checker: Checker&, source: const u8[:], path: const u8[:], generic: Span,
                                context: Span, value: i64, offset: i64) -> bool {
    let expressions = checker.expressions;
    let nodes = checker.type_members;
    let index = ungroup(expressions, value);
    let arrow .= expressions[index];
    if arrow.kind != ExpressionKind.Arrow || arrow.generator || arrow.async_function || arrow.body >= 0 ||
       arrow.type_start != arrow.type_end || arrow.generic_start != arrow.generic_end || arrow.right < 0 ||
       arrow.left < 0 || generic.start >= generic.end || context.start >= context.end ||
       nodes[context.start].kind != TypeSyntaxKind.Function { return false; }
    let parameter .= expressions[arrow.right];
    if parameter.right >= 0 || parameter.binding < 0 || parameter.left != parameter.alternate ||
       parameter.optional || parameter.rest || parameter.default_value >= 0 { return false; }
    let signature = callable_annotation(checker, source, context.start, context.end);
    let start = signature.parameters.start;
    if start >= signature.parameters.end || nodes[start].end != signature.parameters.end ||
       nodes[start].rest || nodes[start].optional || !signature_atom(checker, signature.returns) { return false; }
    let input = Span { start: start + 1, end: signature.parameters.end };
    let ordinal = type_parameter_index(source, nodes, generic, input);
    if ordinal != 0 || nodes[generic.start].end != nodes[generic.start].base_end { return false; }
    let bound = parameter_constraint(checker, generic.start);
    if bound.start < bound.end && (!signature_atom(checker, bound) || !spells(source, nodes[bound.start].token, "any")) {
        return false;
    }
    let body .= expressions[ungroup(expressions, arrow.left)];
    if body.kind != ExpressionKind.Leaf { return false; }
    var result = literal_type(source, body.token);
    if result == TYPE_UNKNOWN {
        if body.token.kind != TokenKind.Identifier { return false; }
        let leaf = binding_leaf_index(source, expressions, parameter.binding, object_member_name(source, body.token));
        if leaf < 0 { return false; }
        if index < checker.arrow_return_types.len { result = checker.arrow_return_types[index].types; }
        // A binding default follows its bound leaf and precedes the
        // containing pattern in the expression arena.
        if result == TYPE_UNKNOWN {
            for at in leaf + 1..parameter.binding {
                let part .= expressions[at];
                if part.kind == ExpressionKind.BindingDefault && part.left == leaf {
                    result = binding_default_type(source, expressions, part.right, TYPE_UNKNOWN);
                    break;
                }
            }
        }
    }
    if result != TYPE_UNKNOWN && result != TYPE_STRING && result != TYPE_NUMBER && result != TYPE_BOOLEAN { return false; }
    let returned = if result == TYPE_UNKNOWN { "any" } else { primitive_name(result) };
    let target = nodes[signature.returns.start].token;
    let output = type_parameter_index(source, nodes, generic, signature.returns);
    if output > 0 && nodes[generic.start].end + 1 != generic.end { return false; }
    let expected = if output == ordinal { "unknown" } else if output > 0 { returned }
                   else { object_member_name(source, target) };
    if output < 0 && expected != "any" && expected != "unknown" {
        let types = primitive_type(source, target);
        if types != TYPE_STRING && types != TYPE_NUMBER && types != TYPE_BOOLEAN && types != TYPE_VOID { return false; }
        if result != TYPE_UNKNOWN && types != result {
            report_assignment_difference(checker, source, path, body.token.start, returned, expected, false);
            return true;
        }
    }
    if !checker.strict_function_types { return false; }
    var supplied = Diagnostics {};
    var shape = Diagnostics {};
    var order: i64[>..<] = [];
    supplied.text.push('(');
    if !append_callback_binding(checker, source, parameter.binding, order, supplied, false, 12) ||
       !append_callback_binding(checker, source, parameter.binding, order, shape, true, 12) { return false; }
    var required: Span[>..<] = [];
    let pattern .= expressions[parameter.binding];
    if !checker.strict_null_checks && pattern.kind == ExpressionKind.Object {
        // Without strict null checks, unknown can satisfy an object
        // containing only optional properties.
        if !collect_callback_binding(source, expressions, pattern.left, true, true, order) { return false; }
        for field in order {
            let member .= expressions[field];
            if expressions[member.left].kind != ExpressionKind.BindingDefault {
                required.push(Span { start: member.token.start, end: member.token.end });
            }
        }
        if required.len == 0 { return false; }
    }
    supplied.text.append(": ");
    supplied.text.append(shape.text);
    supplied.text.append(") => ");
    supplied.text.append(returned);
    var wanted = Diagnostics {};
    wanted.text.push('(');
    append_token(source, nodes[start].token, wanted.text);
    wanted.text.append(": unknown) => ");
    wanted.text.append(expected);
    report_assignment_difference(checker, source, path, offset, supplied.text, wanted.text, true);
    checker.diagnostics.text.append("  Types of parameters '__0' and '");
    append_token(source, nodes[start].token, checker.diagnostics.text);
    checker.diagnostics.text.append("' are incompatible.\n  ");
    append_assignment_detail(checker.diagnostics, "unknown", shape.text);
    if required.len > 0 {
        checker.diagnostics.text.append("    ");
        let shown = if required.len > 5 { 4 } else { required.len };
        report_missing_required_properties(checker.diagnostics, path, checker.position, "{}", shape.text, source,
                                           required[..shown], required.len - shown, true);
    }
    return true;
}

// For a map from K to Selector<S, T[K]>, reverse inference takes the
// callback result for T[K]. The independent input S defaults to unknown.
fn check_mapped_selector(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                         generic: Span, context: Span, field: Token, index: i64) -> bool {
    let nodes = checker.type_members;
    let start = context.start;
    let ref = start + 3;
    if owner < 0 || start + 8 != context.end || nodes[start].keyof || nodes[start+1].optional ||
       nodes[start+2].kind != TypeSyntaxKind.Name || !nodes[start+2].keyof || nodes[start+2].end != ref ||
       nodes[ref].kind != TypeSyntaxKind.Generic || nodes[ref].arguments != 2 || nodes[ref].end != context.end ||
       nodes[ref].keyof || nodes[ref+1].keyof { return false; }
    let output = object_member_name(source, nodes[generic.start+1].token);
    let key = object_member_name(source, nodes[start+1].token);
    let result = TypeView { syntax: Span { start: ref+2, end: context.end }, owner: owner };
    if !spells(source, nodes[start+2].token, output) ||
       !spells(source, nodes[ref+1].token, object_member_name(source, nodes[generic.start].token)) ||
       !mapped_source_property(checker, source, result, output, key) { return false; }
    let site = type_view_declaration(checker, source, type_view_slice(result, ref, context.end));
    if site < 0 { return false; }
    let alias .= checker.declarations[site];
    if !alias.alias || alias.generic_count != 2 || alias.generic_start + 2 != alias.generic_end { return false; }
    let target = callable_annotation(checker, source, alias.type_start, alias.type_end);
    let at = target.parameters.start;
    let params = Span { start: alias.generic_start, end: alias.generic_end };
    if target.generic_count != 0 || at + 2 != target.parameters.end || nodes[at].optional || nodes[at].rest ||
       type_parameter_index(source, nodes, params, Span { start: at+1, end: at+2 }) != 0 ||
       type_parameter_index(source, nodes, params, target.returns) != 1 { return false; }
    let expressions = checker.expressions;
    let arrow .= expressions[index];
    let first .= expressions[arrow.right];
    if arrow.generic_start != arrow.generic_end || first.left + 1 != first.alternate || first.optional { return false; }
    let signature = arrow_call_signature(checker, source, checker.declarations, expressions, arrow);
    let input = primitive_type(source, nodes[first.left].token);
    if !signature.known || (signature.minimum <= 1 && (!checker.strict_function_types ||
       (input != TYPE_STRING && input != TYPE_NUMBER && input != TYPE_BOOLEAN))) { return false; }
    var supplied = Diagnostics {};
    var returned = FunctionResultDisplay {};
    if !append_function_value(checker, source, owner, index, supplied, returned, true, true, "", true) {
        // A call to an earlier zero-argument arrow can provide a structural
        // result without recursively checking the selector being inferred.
        if returned.start < 0 || supplied.text.len != returned.start || arrow.left < 0 ||
           arrow.body >= 0 || arrow.type_start != arrow.type_end { return false; }
        let call .= expressions[ungroup(expressions, arrow.left)];
        if call.kind != ExpressionKind.Call || call.alternate != 0 || call.construct || call.optional ||
           call.type_arguments != 0 { return false; }
        let binding = module_value_reference(checker, source, expressions, owner, call.left);
        if binding < 0 { return false; }
        let variable .= checker.declarations[binding];
        if variable.initializer < 0 || variable.binding_leaf || variable.name.start >= field.start ||
           variable.type_start != variable.type_end || !spells(source, variable.keyword, "const") { return false; }
        let init = ungroup(expressions, variable.initializer);
        let function .= expressions[init];
        if function.kind != ExpressionKind.Arrow || function.right >= 0 || function.generic_start != function.generic_end {
            return false;
        }
        var callee = Diagnostics {};
        var value = FunctionResultDisplay {};
        if !append_function_value(checker, source, binding, init, callee, value, true, true) ||
           value.start < 0 || value.literal_union { return false; }
        supplied.text.append(callee.text[value.start..]);
    }
    if returned.start < 0 || returned.literal_union { return false; }
    var wanted = Diagnostics {};
    append_token(source, nodes[ref].token, wanted.text);
    wanted.text.append("<unknown, ");
    wanted.text.append(supplied.text[returned.start..]);
    wanted.text.push('>');
    report_assignment_difference(checker, source, path, field.start, supplied.text, wanted.text, false);
    if signature.minimum > 1 { append_callback_count_difference(checker, signature.minimum, 1); }
    else {
        append_parameter_conflict(source, first.token, nodes[at].token, checker.diagnostics);
        checker.diagnostics.text.append("  ");
        append_assignment_detail(checker.diagnostics, "unknown", primitive_name(input));
    }
    return true;
}

// Type variables owned by the supplied signature are instantiated at their
// bounds for inference, but remain generic in the source of the diagnostic.
fn append_inferred_signature_atom(checker: Checker&, source: const u8[:], generic: Span, atom: Span,
                                  display: Diagnostics&) -> bool {
    let nodes = checker.type_members;
    if !signature_atom(checker, atom) { return false; }
    let variable = find_type_parameter(nodes, source, object_member_name(source, nodes[atom.start].token),
                                       generic.start, generic.end);
    if variable < 0 { return append_signature_atom(checker, source, atom, display); }
    if nodes[variable].base_end == variable + 1 {
        display.text.append("unknown");
        return true;
    }
    let bound = Span { start: variable + 1, end: nodes[variable].base_end };
    if type_parameter_index(source, nodes, generic, bound) >= 0 { return false; }
    return append_signature_atom(checker, source, bound, display);
}

fn append_callback_record(source: const u8[:], field: const TypeSyntax&, signature: const u8[:],
                          undefined: bool, display: Diagnostics&) {
    display.text.append(if field.readonly_property { "{ readonly " } else { "{ " });
    append_token(source, field.token, display.text);
    if field.optional { display.text.push('?'); }
    display.text.append(if undefined { ": (" } else { ": " });
    display.text.append(signature);
    if undefined { display.text.append(") | undefined"); }
    display.text.append("; }");
}

fn check_declared_callback_arity(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                                generic: Span, context: Span, value: i64) -> bool {
    let nodes = checker.type_members;
    let annotation = literal_reference_annotation(checker, source, owner, value);
    if annotation.start + 2 >= annotation.end || nodes[annotation.start].kind != TypeSyntaxKind.Object ||
       nodes[annotation.start].base_end != annotation.end || nodes[annotation.start].keyof { return false; }
    let field .= nodes[annotation.start + 1];
    let formal .= nodes[context.start + 1];
    if field.kind != TypeSyntaxKind.ObjectProperty || field.end != annotation.end || field.optional ||
       formal.kind != TypeSyntaxKind.ObjectProperty || formal.token.kind != TokenKind.Identifier ||
       field.token.kind != TokenKind.Identifier || !spells(source, field.token, object_member_name(source, formal.token)) ||
       nodes[context.start + 2].kind != TypeSyntaxKind.Function { return false; }
    let actual, construct, abstract = assignment_signature(checker, source,
        Span { start: annotation.start + 2, end: field.end });
    let target, wanted_constructor, wanted_abstract = assignment_signature(checker, source,
        Span { start: context.start + 2, end: formal.end });
    let first = actual.parameters.start;
    let param = target.parameters.start;
    if construct != wanted_constructor || abstract || wanted_abstract || first >= actual.parameters.end ||
       param >= target.parameters.end || nodes[param].end != target.parameters.end || nodes[param].optional ||
       nodes[param].rest || spells(source, nodes[param].token, "this") { return false; }
    let input = type_parameter_index(source, nodes, generic, Span { start: param + 1, end: nodes[param].end });
    let output = type_parameter_index(source, nodes, generic, target.returns);
    if input < 0 || output < 0 || input == output { return false; }
    var supplied = Diagnostics {};
    var wanted = Diagnostics {};
    if construct {
        supplied.text.append("new ");
        wanted.text.append("new ");
    }
    let minimum, _ = append_simple_signature(checker, source, actual, supplied, false, true);
    if minimum <= 1 { return false; }
    wanted.text.push('(');
    append_token(source, nodes[param].token, wanted.text);
    wanted.text.append(": ");
    if !append_inferred_signature_atom(checker, source, actual.generics,
        Span { start: first + 1, end: nodes[first].end }, wanted) { return false; }
    wanted.text.append(") => ");
    if !append_inferred_signature_atom(checker, source, actual.generics, actual.returns, wanted) { return false; }
    var record = Diagnostics {};
    var expected = Diagnostics {};
    append_callback_record(source, field, supplied.text, false, record);
    append_callback_record(source, formal, wanted.text,
        formal.optional && checker.strict_null_checks && !checker.exact_optional_property_types, expected);
    report_assignment_difference(checker, source, path, checker.expressions[value].token.start, record.text, expected.text, true);
    append_assignment_property_detail(checker, object_member_name(source, field.token), supplied.text, wanted.text);
    checker.diagnostics.text.append("    ");
    append_callback_count_difference(checker, minimum, 1);
    return true;
}

// Infer the input and result independently for a single callback property.
// A generic arrow's own type parameters cannot escape into the target.
fn check_inferred_callback_arity(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                                generic: Span, context: Span, value: i64) -> bool {
    let nodes = checker.type_members;
    let expressions = checker.expressions;
    let object .= expressions[ungroup(expressions, value)];
    if generic.start + 2 != generic.end || nodes[generic.start].end != generic.start + 1 ||
       context.start + 2 >= context.end || (nodes[context.start].kind != TypeSyntaxKind.Object &&
       nodes[context.start].kind != TypeSyntaxKind.Mapped) ||
       nodes[context.start].base_end != context.end || nodes[context.start + 1].end != context.end { return false; }
    if object.kind == ExpressionKind.Leaf && object.token.kind == TokenKind.Identifier &&
       nodes[context.start].kind == TypeSyntaxKind.Object && !nodes[context.start].keyof {
        return check_declared_callback_arity(checker, source, path, owner, generic, context, ungroup(expressions, value));
    }
    if object.kind != ExpressionKind.Object || object.left < 0 || object.object_spread { return false; }
    let field .= expressions[object.left];
    if field.right >= 0 || field.left < 0 || field.alternate >= 0 || field.token.kind != TokenKind.Identifier { return false; }
    let index = ungroup(expressions, field.left);
    let arrow .= expressions[index];
    if arrow.kind != ExpressionKind.Arrow || arrow.generator || arrow.async_function || arrow.right < 0 { return false; }
    if nodes[context.start].kind == TypeSyntaxKind.Mapped {
        return check_mapped_selector(checker, source, path, owner, generic, context, field.token, index);
    }
    let start, end = property_annotation_named(checker, source, checker.declarations, object_member_name(source, field.token),
                                                context.start, context.end);
    if start >= end || nodes[start].kind != TypeSyntaxKind.Function || nodes[start].end != end ||
       spells(source, nodes[start].token, "new") { return false; }
    let target = callable_annotation(checker, source, start, end);
    let result = type_parameter_index(source, nodes, generic, target.returns);
    if result < 0 || !callback_arity_mismatch(checker, source, arrow, target) { return false; }
    let inner = Span { start: arrow.generic_start, end: arrow.generic_end };
    for at in inner.start..inner.end { if nodes[at].end != at + 1 { return false; } }
    var supplied = Diagnostics {};
    var returned = FunctionResultDisplay {};
    if !append_function_value(checker, source, owner, index, supplied, returned, true) ||
       returned.start < 0 || returned.literal_union { return false; }
    var inferred = Diagnostics {};
    let first .= expressions[arrow.right];
    let annotation = Span { start: first.left, end: first.alternate };
    if annotation.start == annotation.end { inferred.text.append("any"); }
    else if type_parameter_index(source, nodes, inner, annotation) >= 0 { inferred.text.append("unknown"); }
    else if !append_signature_atom(checker, source, annotation, inferred) { return false; }
    var wanted = Diagnostics {};
    wanted.text.push('(');
    var at = target.parameters.start;
    while at < target.parameters.end {
        let formal .= nodes[at];
        let input = Span { start: at + 1, end: formal.end };
        let parameter = type_parameter_index(source, nodes, generic, input);
        if formal.rest || formal.optional || parameter < 0 || parameter == result || spells(source, formal.token, "this") {
            return false;
        }
        if at != target.parameters.start { wanted.text.append(", "); }
        append_token(source, formal.token, wanted.text);
        wanted.text.append(": ");
        wanted.text.append(inferred.text);
        at = formal.end;
    }
    wanted.text.append(") => ");
    let output = supplied.text[returned.start..];
    if find_type_parameter(nodes, source, output, inner.start, inner.end) >= 0 { wanted.text.append("unknown"); }
    else { wanted.text.append(output); }
    let signature = arrow_call_signature(checker, source, checker.declarations, expressions, arrow);
    let _, maximum = factory_call_arity(nodes, source, target.parameters);
    report_assignment_difference(checker, source, path, field.token.start, supplied.text, wanted.text, false);
    append_callback_count_difference(checker, signature.minimum, maximum);
    return true;
}

fn callback_arity_mismatch(checker: Checker&, source: const u8[:], arrow: const Expression&,
                           expected: const CallableAnnotation&) -> bool {
    if expected.generic_count != 0 || expected.returns.start >= expected.returns.end { return false; }
    let _, maximum = factory_call_arity(checker.type_members, source, expected.parameters);
    if maximum < 0 { return false; }
    let signature = arrow_call_signature(checker, source, checker.declarations, checker.expressions, arrow);
    return signature.known && signature.minimum > maximum;
}

recursive fn callback_return_literals(checker: Checker&, source: const u8[:], index: i64, literals: Token[>..<]&) -> bool {
    let node .= checker.statements[index];
    // Switch clauses track fallthrough. Their child statements track reachable returns.
    if node.kind != StatementKind.Case && !checker.controls[index].reachable_return { return true; }
    if node.kind == StatementKind.Return {
        if node.expression < 0 { return true; }
        let value .= checker.expressions[ungroup(checker.expressions, node.expression)];
        if value.kind != ExpressionKind.Leaf ||
           (!plain_discriminant_literal(source, value.token) && !spells(source, value.token, "undefined")) { return false; }
        literals.push(value.token);
        return true;
    }
    if node.kind == StatementKind.If {
        return callback_return_literals(checker, source, node.child, literals) &&
               (node.alternate < 0 || callback_return_literals(checker, source, node.alternate, literals));
    }
    if node.kind != StatementKind.Block && node.kind != StatementKind.Switch && node.kind != StatementKind.Case { return false; }
    var child = node.child;
    while child >= 0 {
        if !callback_return_literals(checker, source, child, literals) { return false; }
        child = checker.statements[child].next;
    }
    return true;
}

// The signature retains a union of fresh literals even when the nested
// diagnostic widens each member to its primitive type.
fn callback_literal_union(checker: Checker&, source: const u8[:], body: i64, actual: u8, display: Diagnostics&,
                          returned_type: FunctionResultDisplay? = null) -> bool {
    var literals: Token[>..<] = [];
    if !callback_return_literals(checker, source, body, literals) || literals.len == 0 ||
       (literals.len == 1 && (actual & TYPE_UNDEFINED) == 0) { return false; }
    var types = TYPE_UNKNOWN;
    var count = 0;
    let members: u8[5] = [TYPE_STRING, TYPE_NUMBER, TYPE_BOOLEAN, TYPE_NULL, TYPE_UNDEFINED];
    for member in members {
        if (actual & member) == 0 { continue; }
        // A bare return or fallthrough contributes undefined without a literal token.
        if member == TYPE_UNDEFINED {
            if count > 0 { display.text.append(" | "); }
            display.text.append("undefined");
            types |= member;
            count += 1;
            continue;
        }
        var group: Token[>..<] = [];
        for token in literals {
            if annotation_member_type(source, token) == member { group.push(token); }
        }
        if group.len == 0 { return false; }
        types |= member;
        sort(group) { a, b =>
            if member == TYPE_NUMBER && a.end - a.start != b.end - b.start { a.end - a.start < b.end - b.start }
            else { compare(object_member_name(source, a), object_member_name(source, b)) < 0 }
        }
        if member == TYPE_BOOLEAN && !spells(source, group[0], source[group[group.len - 1].start..group[group.len - 1].end]) {
            if count > 0 { display.text.append(" | "); }
            display.text.append("boolean");
            if returned_type { returned_type.primitive |= TYPE_BOOLEAN; }
            count += 1;
            continue;
        }
        for i in group.len {
            let token = group[i];
            if i > 0 && object_member_name(source, token) == object_member_name(source, group[i - 1]) { continue; }
            if count > 0 { display.text.append(" | "); }
            if !append_assignment_literal(source, token, display) { return false; }
            count += 1;
        }
    }
    return types == actual && count > 1;
}

// A duplicate key has one effective value, but each declaration of the key
// is a diagnostic site when that value has incompatible parameters.
fn check_callback_property(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                           first: i64, name: const u8[:], index: i64, target: Span) {
    let expressions = checker.expressions;
    let arrow .= expressions[index];
    if arrow.right < 0 || arrow.async_function || arrow.generator || arrow.generic_start != arrow.generic_end { return; }
    let expected = callable_annotation(checker, source, target.start, target.end);
    if expected.generic_count != 0 || !signature_atom(checker, expected.returns) ||
       !spells(source, checker.type_members[expected.returns.start].token, "void") ||
       callback_arity_mismatch(checker, source, arrow, expected) ||
       !incompatible_callback_parameters(checker, source, arrow, target) ||
       object_literal_property(source, expressions, first, name) != index { return; }
    var at = first;
    while at >= 0 {
        let member .= expressions[at];
        if member.left >= 0 && member.alternate < 0 && object_member_name(source, member.token) == name {
            // Prefer a more specific error on a conflicting earlier initializer.
            let value .= expressions[member.left];
            var selected = index;
            if member.left != index && value.kind == ExpressionKind.Arrow &&
               incompatible_callback_parameters(checker, source, value, target) {
                selected = member.left;
            }
            let context = ContextualTypeArguments { assignment_target: at, assignment_value: selected };
            check_contextual_arrow(checker, source, path, owner, selected, target, expected, context, false,
                                   checker.arrow_return_types[selected].types);
        }
        at = member.right;
    }
}

// Too many required parameters prevent contextual typing of the arrow.
// For one inferred type parameter, use the matching input annotations
// when displaying the target. An implicit any participates in covariant
// inference but is ignored alongside a concrete contravariant candidate.
fn callback_arity_scope(checker: Checker&, source: const u8[:], generic: Span,
                        signature: CallableAnnotation, arrow: const Expression&) -> i64, i64 {
    let nodes = checker.type_members;
    if generic.start >= generic.end || nodes[generic.start].end != generic.end ||
       nodes[generic.start].base_end != generic.end || generic.end > generic.start + 2 { return -1, -1; }
    var inferred = -1;
    var any = false;
    var at = signature.parameters.start;
    var next = arrow.right;
    while at < signature.parameters.end && next >= 0 {
        let formal .= nodes[at];
        let supplied .= checker.expressions[next];
        if formal.rest { return -1, -1; }
        if type_parameter_index(source, nodes, generic, Span { start: at + 1, end: formal.end }) == 0 {
            let input = Span { start: supplied.left, end: supplied.alternate };
            if input.start == input.end || (input.start + 1 == input.end && spells(source, nodes[input.start].token, "any")) {
                any = true;
            } else if !signature_atom(checker, input) || nodes[input.start].token.kind != TokenKind.Identifier { return -1, -1; }
            else if inferred < 0 { inferred = input.start; }
            else if !spells(source, nodes[inferred].token, object_member_name(source, nodes[input.start].token)) {
                let a = get(checker.aliases, object_member_name(source, nodes[inferred].token));
                let b = get(checker.aliases, object_member_name(source, nodes[input.start].token));
                if a == null || b == null || !checker.declarations[a].class_declaration || !checker.declarations[b].class_declaration {
                    return -1, -1;
                }
                let sub = derives_from_class(checker, checker.declaration_base + b, checker.declaration_base + a);
                let sup = derives_from_class(checker, checker.declaration_base + a, checker.declaration_base + b);
                if !sub && !sup { return -1, -1; }
                if (if checker.strict_function_types { sub } else { sup }) { inferred = input.start; }
            }
        }
        next = supplied.right;
        at = formal.end;
    }
    if !any && inferred < 0 { return -1, -1; }
    if any && !checker.strict_function_types { inferred = -1; }
    if inferred >= 0 && generic.end == generic.start + 2 {
        let constraint = generic.start + 1;
        if nodes[constraint].kind != TypeSyntaxKind.Name { return -1, -1; }
        let actual = primitive_type(source, nodes[inferred].token);
        let expected = primitive_type(source, nodes[constraint].token);
        if actual != TYPE_UNKNOWN && (expected == TYPE_UNKNOWN || !assignable(actual, expected, checker.strict_null_checks)) {
            return -1, -1;
        }
    }
    return generic.start, inferred;
}

// The caller chooses a generic factory's result type. A fixed value
// captured by the factory cannot supply an arbitrary type parameter.
fn check_factory_result(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                        index: i64, expected: CallableAnnotation) {
    let nodes = checker.type_members;
    let expressions = checker.expressions;
    let arrow .= expressions[index];
    if owner < 0 || arrow.body >= 0 || arrow.left < 0 || arrow.right >= 0 || arrow.async_function ||
       arrow.type_start != arrow.type_end || expected.parameters.start != expected.parameters.end ||
       expected.returns.start + 1 != expected.returns.end || nodes[expected.returns.start].kind != TypeSyntaxKind.Name ||
       nodes[expected.returns.start].keyof { return; }
    let parameter = object_member_name(source, nodes[expected.returns.start].token);
    var generic = expected.generics.start;
    while generic < expected.generics.end && !spells(source, nodes[generic].token, parameter) {
        generic = nodes[generic].end;
    }
    if generic >= expected.generics.end || nodes[generic].end != generic + 1 { return; }
    let body = ungroup(expressions, arrow.left);
    if expressions[body].kind != ExpressionKind.Leaf || expressions[body].token.kind != TokenKind.Identifier { return; }
    let binding = module_value_reference(checker, source, expressions, owner, body);
    if binding < 0 { return; }
    let value .= checker.declarations[binding];
    if value.type_start + 1 != value.type_end || value.initializer >= 0 ||
       !spells(source, value.keyword, "const") || nodes[value.type_start].kind != TypeSyntaxKind.Name { return; }
    let span = contextual_type_span(checker, source, value.type_start, value.type_end);
    if span.start >= span.end { return; }
    var display = nodes[value.type_start].token;
    var widen = TYPE_UNKNOWN;
    var at = span.start;
    var count = 0;
    var sole = at;
    while at < span.end {
        let item .= nodes[at];
        if item.end <= at || item.end > span.end || item.intersection { return; }
        if item.end == at + 1 && item.kind == TypeSyntaxKind.Name {
            if spells(source, item.token, "any") { return; }
            if spells(source, item.token, "unknown") { sole = at; count = 1; break; }
            if spells(source, item.token, "never") { at = item.end; continue; }
        }
        count += 1;
        sole = at;
        at = item.end;
    }
    if count == 0 { return; }
    if count == 1 {
        let item .= nodes[sole];
        if item.kind == TypeSyntaxKind.Name && item.end == sole + 1 && keyword_type(source, item.token) {
            display = item.token;
        } else if plain_discriminant_literal(source, item.token) {
            widen = literal_type(source, item.token);
        } else if item.kind != TypeSyntaxKind.Object { return; }
    }
    let name = if widen != TYPE_UNKNOWN { primitive_name(widen) } else { object_member_name(source, display) };
    if !checker.strict_null_checks && (name == "undefined" || name == "null") { return; }
    seek_diagnostic(checker, source, expressions[body].token.start);
    report_parameter_assignment(checker.diagnostics, path, checker.position, name, parameter, "");
    checker.failed = true;
}

// A concise callback with inferred parameters reports a bad result on the
// expression. Explicitly typed callbacks compare signatures at the assignment.
fn check_contextual_arrow(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                          index: i64, target: Span, expected: CallableAnnotation, context: const ContextualTypeArguments&,
                          arity: bool, inferred: u8, property_offset: i64 = -1) {
    if expected.generic_count != 0 {
        if !arity && context.callback_argument != index {
            check_factory_result(checker, source, path, owner, index, expected);
        }
        return;
    }
    if expected.returns.start >= expected.returns.end { return; }
    let nodes = checker.type_members;
    let expressions = checker.expressions;
    let arrow .= expressions[index];
    if !arity && arrow.right < 0 && arrow.body < 0 && arrow.left >= 0 && !arrow.async_function &&
       !arrow.generator && arrow.type_start == arrow.type_end && arrow.generic_start == arrow.generic_end &&
       (plain_discriminant_literal(source, nodes[expected.returns.start].token) ||
        spells(source, nodes[expected.returns.start].token, "undefined")) {
        var body = ungroup(expressions, arrow.left);
        if expressions[body].kind == ExpressionKind.ConstAssertion { body = ungroup(expressions, expressions[body].left); }
        if check_contextual_literal(checker, source, path, expressions[body], expected.returns, inferred,
                                    expression_start(expressions, arrow.left), false, -1, -1, true) { return; }
    }
    if !signature_atom(checker, expected.returns) { return; }
    let result = primitive_type(source, nodes[expected.returns.start].token);
    if result == TYPE_UNKNOWN || result == TYPE_NEVER { return; }
    var actual = inferred;
    if arrow.type_start != arrow.type_end {
        if arrow.type_start + 1 != arrow.type_end || arrow.async_function { return; }
        actual = primitive_type(source, nodes[arrow.type_start].token);
    }
    let mismatch = result != TYPE_VOID && actual != TYPE_UNKNOWN && actual != TYPE_NEVER &&
                     (arrow.async_function || !assignable(actual, result, checker.strict_null_checks));
    var next = arrow.right;
    var at = expected.parameters.start;
    var conflict = Diagnostics {};
    var variable_parameters = false;
    var typed_parameters = arrow.right >= 0;
    var count = 0;
    while next >= 0 {
        let item .= expressions[next];
        if item.left == item.alternate { typed_parameters = false; }
        if item.binding >= 0 || item.default_value >= 0 || (arity && (item.optional || item.rest)) ||
           spells(source, item.token, "this") { return; }
        if item.rest && (item.alternate != item.left + 2 || nodes[item.left + 1].kind != TypeSyntaxKind.ArraySuffix) { return; }
        if item.rest || item.optional { variable_parameters = true; }
        if !arity && at >= expected.parameters.end && !item.optional && !item.rest { return; }
        if !arity && at < expected.parameters.end {
            let formal .= nodes[at];
            if formal.rest || formal.optional { variable_parameters = true; }
            let qualified = context.callback_argument == index && item.left == item.alternate &&
                            !formal.optional && at + 1 < formal.end && nodes[at + 1].kind == TypeSyntaxKind.Qualified;
            if spells(source, formal.token, "this") || (if formal.rest {
                formal.end != at + 3 || nodes[at + 2].kind != TypeSyntaxKind.ArraySuffix
            } else { formal.end != at + 2 && !qualified }) { return; }
            if item.left < item.alternate {
                if !item.rest && item.left + 1 != item.alternate { return; }
                let supplied = annotation_member_type(source, nodes[item.left].token);
                let required = annotation_member_type(source, nodes[at + 1].token);
                if supplied == TYPE_UNKNOWN || required == TYPE_UNKNOWN {
                    if !spells(source, nodes[item.left].token, "any") || !spells(source, nodes[at + 1].token, "any") { return; }
                } else if conflict.text.len == 0 {
                    signature_atom_difference(checker, source, at + 1, item.left, formal.optional, item.optional,
                                              true, conflict, false, item.token, formal.token);
                }
            }
            // Compare a rest element with every remaining fixed parameter on the other side.
            if !formal.rest { at = formal.end; }
            if item.rest && !formal.rest && at < expected.parameters.end { continue; }
        }
        count += 1;
        next = item.right;
    }
    if !arity && conflict.text.len == 0 && !mismatch { return; }
    var returned = Diagnostics {};
    if arrow.async_function { returned.text.append("Promise<"); }
    if actual == TYPE_UNKNOWN {
        if !arity || arrow.body >= 0 { return; }
        let body .= expressions[ungroup(expressions, arrow.left)];
        if body.kind != ExpressionKind.Leaf { return; }
        let name = source[body.token.start..body.token.end];
        let parameter = arrow_parameter(checker, source, expressions, owner, name);
        if parameter < 0 || expressions[parameter].left != expressions[parameter].alternate { return; }
        returned.text.append("any");
    } else { append_type(returned, actual); }
    if arrow.async_function { returned.text.push('>'); }
    let argument = context.callback_argument == index;
    var offset = expression_start(expressions, index);
    // The arrow expression starts after the async modifier.
    if argument && arrow.async_function && context.callback_offset >= 0 { offset = context.callback_offset; }
    var selected = -1;
    var logical = false;
    if !argument {
        if context.assignment_target >= 0 {
            selected = context.assignment_value;
            offset = expression_start(expressions, context.assignment_target);
        } else if context.callback_local >= 0 {
            let local .= checker.locals[context.callback_local];
            selected = local.initializer;
            offset = local.name.start;
        } else {
            let declaration .= checker.declarations[owner];
            selected = declaration.initializer;
            offset = declaration.name.start;
        }
        // The comma expression forwards only its final operand. A logical
        // expression is compared as a whole, including a concise arrow body.
        while selected >= 0 {
            selected = ungroup(expressions, selected);
            let value .= expressions[selected];
            if value.kind != ExpressionKind.Binary { break; }
            if spells(source, value.token, ",") { selected = value.right; continue; }
            let operator = logical_operator(source, value.token);
            if operator == LogicalOperator.None { break; }
            logical = true;
            let left = ungroup(expressions, value.left);
            selected = if operator != LogicalOperator.And && expressions[left].kind == ExpressionKind.Arrow { left }
                       else { value.right };
        }
    }
    // An optional property context includes undefined. Compare the whole
    // signature even for a concise arrow with an inferred parameter.
    let property = property_offset >= 0 && !argument && !arity && mismatch && conflict.text.len == 0 &&
                   !variable_parameters && count == 1 && expected.parameters.start + 2 == expected.parameters.end &&
                   !arrow.async_function && arrow.type_start == arrow.type_end;
    let optional = property && checker.strict_null_checks && !checker.exact_optional_property_types && target.start > 0 &&
                   nodes[target.start - 1].kind == TypeSyntaxKind.ObjectProperty && nodes[target.start - 1].optional;
    if property {
        selected = index;
        offset = if optional && actual == TYPE_UNDEFINED { expression_start(expressions, index) } else { property_offset };
    }
    if !optional && !logical && !arity && !variable_parameters && !typed_parameters && conflict.text.len == 0 &&
       arrow.body < 0 && arrow.type_start == arrow.type_end {
        if selected >= 0 && expressions[selected].kind == ExpressionKind.Conditional &&
           check_contextual_choice(checker, source, path, expected, expressions[selected], index, offset, result) { return; }
        report_assignment_difference(checker, source, path, expression_start(expressions, arrow.left),
                                     returned.text, primitive_name(result), false);
        if !arrow.async_function { append_union_mismatch(checker.diagnostics, actual, result); }
        return;
    }
    if !argument && selected != index { return; }
    var wanted = Diagnostics {};
    var generic = -1;
    var inferred = -1;
    if arity && argument {
        generic, inferred = callback_arity_scope(checker, source, context.parameters, expected, arrow);
    }
    let _, maximum = append_simple_signature(checker, source, expected, wanted, false, true,
        SignatureScope { callback_generic: generic, callback_inference: inferred, callback_names: argument && !arity });
    if maximum < 0 { return; }
    if signature_atom(checker, target) {
        wanted.text.clear();
        append_token(source, nodes[target.start].token, wanted.text);
    }
    var supplied = Diagnostics {};
    supplied.text.push('(');
    next = arrow.right;
    at = expected.parameters.start;
    while next >= 0 {
        let item .= expressions[next];
        if next != arrow.right { supplied.text.append(", "); }
        if item.rest { supplied.text.append("..."); }
        append_token(source, item.token, supplied.text);
        if item.optional { supplied.text.push('?'); }
        supplied.text.append(": ");
        if item.left < item.alternate {
            let end = if item.rest { item.alternate - 1 } else { item.alternate };
            if item.left + 1 == end && nodes[item.left].token.kind == TokenKind.String {
                append_token(source, nodes[item.left].token, supplied.text);
            } else if !append_signature_atom(checker, source, Span { start: item.left, end: end }, supplied) { return; }
            if item.rest { supplied.text.append("[]"); }
        } else if arity { supplied.text.append("any"); }
        else if at < expected.parameters.end && nodes[at + 1].kind == TypeSyntaxKind.Qualified {
            let span = Span { start: at + 1, end: nodes[at].end };
            if !append_callback_qualified_name(checker, source, span, supplied) { return; }
        }
        else if at < expected.parameters.end { append_token(source, nodes[at + 1].token, supplied.text); }
        else { return; }
        if !arity && at < expected.parameters.end && !nodes[at].rest { at = nodes[at].end; }
        next = item.right;
    }
    supplied.text.append(") => ");
    var literals = Diagnostics {};
    let distinct = arrow.body >= 0 && !arrow.async_function && arrow.type_start == arrow.type_end &&
                   callback_literal_union(checker, source, arrow.body, actual, literals);
    if distinct { supplied.text.append(literals.text); }
    else { supplied.text.append(returned.text); }
    let message = checker.diagnostics;
    let overloaded = argument && context.local_overload;
    if overloaded {
        begin_last_overload_error(checker, source, path, offset);
        message.text.append("Argument of type '");
        message.text.append(supplied.text);
        message.text.append("' is not assignable to parameter of type '");
        message.text.append(wanted.text);
        message.text.append("'.\n    ");
    } else { report_assignment_difference(checker, source, path, offset, supplied.text, wanted.text, argument); }
    if arity {
        message.text.append("  Target signature provides too few arguments. Expected ");
        format(message.text, count);
        message.text.append(" or more, but got ");
        format(message.text, maximum);
        message.text.append(".\n");
    } else if conflict.text.len > 0 {
        if overloaded {
            for byte, i in conflict.text {
                message.text.push(byte);
                if byte == 10 && i + 1 < conflict.text.len { message.text.append("    "); }
            }
        } else { message.text.append(conflict.text); }
    } else {
        message.text.append("  Type '");
        message.text.append(returned.text);
        message.text.append("' is not assignable to type '");
        message.text.append(primitive_name(result));
        message.text.append("'.\n");
        if !arrow.async_function { append_union_mismatch(message, actual, result, distinct, "", if overloaded { "      " } else { "  " }); }
    }
}

// A single call or construct signature in a type literal has the same
// assignment rules as a function or constructor type. Overload sets need
// comparison against each target signature and cannot be reduced this way.
fn assignment_signature(checker: Checker&, source: const u8[:], annotation: Span) -> CallableAnnotation, bool, bool {
    var span = contextual_type_span(checker, source, annotation.start, annotation.end);
    if span.start >= span.end { return CallableAnnotation {}, false, false; }
    let head .= checker.type_members[span.start];
    if head.kind == TypeSyntaxKind.Object || head.kind == TypeSyntaxKind.Name {
        let first, last = object_member_span(checker, source, checker.declarations, span.start, span.end);
        if first >= last { return CallableAnnotation {}, false, false; }
        span = Span { start: first, end: last };
    }
    let marker .= checker.type_members[span.start];
    if (marker.kind != TypeSyntaxKind.Function && marker.kind != TypeSyntaxKind.GenericFunction) ||
       marker.end != span.end { return CallableAnnotation {}, false, false; }
    if spells(source, marker.token, "new") {
        let constructor = construct_signature_at(checker, source, span.start);
        return CallableAnnotation { parameters: constructor.parameters, returns: constructor.returned,
                                    generics: constructor.generics, generic_count: constructor.generic_count },
               true, constructor.abstract;
    }
    return callable_annotation(checker, source, span.start, span.end), false, false;
}

fn append_asserted_signature(checker: Checker&, source: const u8[:], syntax: Span, display: Diagnostics&) -> bool {
    let node .= checker.type_members[syntax.start];
    if node.kind != TypeSyntaxKind.Object || node.base_end != syntax.end { return false; }
    let signature, construct, abstract_target = assignment_signature(checker, source, syntax);
    if signature.returns.start >= signature.returns.end || abstract_target { return false; }
    var text = Diagnostics {};
    if construct { text.text.append("new "); }
    let _, count = append_simple_signature(checker, source, signature, text, false, true);
    if count < 0 { return false; }
    display.text.append(text.text);
    return true;
}

struct FunctionResultDisplay {
    start: i64 = -1,
    primitive: u8 = TYPE_UNKNOWN,
    literal_union: bool = false,
}

fn append_function_parameters(checker: Checker&, source: const u8[:], fn_decl: const Declaration&,
                              display: Diagnostics&, implicit: bool = false) -> bool {
    if fn_decl.generic_count != 0 && !append_signature_generics(checker, source,
        Span { start: fn_decl.generic_start, end: fn_decl.generic_end }, display) { return false; }
    display.text.push('(');
    for slot in fn_decl.parameter_start..fn_decl.parameter_end {
        let item .= checker.parameters[slot];
        if item.rest || item.binding >= 0 || item.default_value >= 0 || item.optional { return false; }
        if slot != fn_decl.parameter_start { display.text.append(", "); }
        append_token(source, item.name, display.text);
        display.text.append(": ");
        if implicit && item.type_start == item.type_end { display.text.append("any"); continue; }
        if !append_signature_atom(checker, source, Span { start: item.type_start, end: item.type_end }, display) { return false; }
    }
    display.text.append(") => ");
    return true;
}

fn append_function_value(checker: Checker&, source: const u8[:], owner: i64, value: i64, display: Diagnostics&,
                         returned_type: FunctionResultDisplay? = null, inferred_target: bool = false,
                         record_result: bool = false, last_constraint: const u8[:] = "", allow_optional: bool = false) -> bool {
    let expressions = checker.expressions;
    let index = ungroup(expressions, value);
    let arrow .= expressions[index];
    if arrow.kind == ExpressionKind.Arrow && arrow.generic_start < arrow.generic_end {
        if !inferred_target || !append_signature_generics(checker, source,
            Span { start: arrow.generic_start, end: arrow.generic_end }, display, last_constraint) { return false; }
    }
    var result = TYPE_UNKNOWN;
    if arrow.kind == ExpressionKind.Arrow {
        display.text.push('(');
        if arrow.generator || (arrow.async_function && (!returned_type || inferred_target || arrow.type_start < arrow.type_end)) {
            return false;
        }
        var next = arrow.right;
        while next >= 0 {
            let item .= expressions[next];
            if item.rest || item.binding >= 0 || item.default_value >= 0 || (item.optional && !allow_optional) { return false; }
            if next != arrow.right { display.text.append(", "); }
            append_token(source, item.token, display.text);
            display.text.append(if item.optional { "?: " } else { ": " });
            if item.left == item.alternate { display.text.append("any"); }
            else if !append_signature_atom(checker, source, Span { start: item.left, end: item.alternate }, display) { return false; }
            next = item.right;
        }
        display.text.append(") => ");
        if returned_type { returned_type.start = display.text.len; }
        if arrow.type_start < arrow.type_end {
            if record_result && checker.type_members[arrow.type_start].kind == TypeSyntaxKind.Object {
                let record = annotated_record(checker, source, owner, arrow.type_start, arrow.type_end);
                return record.site >= 0 && append_assignment_record(checker, source, record, display);
            }
            return append_signature_atom(checker, source, Span { start: arrow.type_start, end: arrow.type_end }, display);
        }
        if index < checker.arrow_return_types.len { result = checker.arrow_return_types[index].types; }
        if inferred_target && arrow.body >= 0 && result != TYPE_UNKNOWN {
            var literals = Diagnostics {};
            if callback_literal_union(checker, source, arrow.body, result, literals, returned_type) {
                display.text.append(literals.text);
                if returned_type { returned_type.literal_union = true; }
                return true;
            }
        }
        // Declarations and returns can be compared before their initializer
        // is visited. Read a single literal result without checking the body twice.
        if result == TYPE_UNKNOWN {
            var returned = arrow.left;
            if arrow.body >= 0 {
                let child = checker.statements[arrow.body].child;
                if child >= 0 && checker.statements[child].kind != StatementKind.Return { return false; }
                returned = if child < 0 { -1 } else { checker.statements[child].expression };
                if returned < 0 { result = TYPE_VOID; }
            }
            if returned >= 0 {
                let body .= expressions[ungroup(expressions, returned)];
                if owner >= 0 && body.kind == ExpressionKind.Call && body.construct && !arrow.async_function &&
                   body.type_arguments == 0 && expressions[body.left].kind == ExpressionKind.Leaf {
                    let origin = module_value_reference(checker, source, expressions, owner, body.left);
                    if origin >= 0 {
                        let class .= checker.declarations[origin];
                        if class.class_declaration && class.generic_count == 0 && !class.anonymous {
                            append_token(source, class.name, display.text);
                            return true;
                        }
                    }
                }
                if record_result && body.kind == ExpressionKind.Object && !arrow.async_function {
                    let record = AssignmentRecord { literal: body.left, empty_literal: body.left < 0 };
                    return append_assignment_record(checker, source, record, display);
                }
                if body.kind == ExpressionKind.Leaf { result = literal_type(source, body.token); }
                if body.kind == ExpressionKind.Template { result = TYPE_STRING; }
                if owner >= 0 && arrow.right < 0 &&
                   undefined_guard(checker, source, checker.declarations[owner], expressions, ungroup(expressions, returned)) {
                    result = TYPE_UNDEFINED;
                }
                if returned_type && result == TYPE_UNKNOWN && !arrow.async_function &&
                   (body.kind == ExpressionKind.Leaf || body.kind == ExpressionKind.Property || body.kind == ExpressionKind.Binary) {
                    let receiver .= expressions[ungroup(expressions, if body.kind == ExpressionKind.Leaf { returned } else { body.left })];
                    if receiver.kind != ExpressionKind.Leaf || receiver.token.kind != TokenKind.Identifier { return false; }
                    var formal = arrow.right;
                    while formal >= 0 {
                        let parameter .= expressions[formal];
                        if spells(source, parameter.token, source[receiver.token.start..receiver.token.end]) {
                            if body.kind == ExpressionKind.Binary {
                                if parameter.left + 1 != parameter.alternate || !spells(source, body.token, "+") { return false; }
                                let right .= expressions[ungroup(expressions, body.right)];
                                if right.kind != ExpressionKind.Leaf { return false; }
                                let left = primitive_type(source, checker.type_members[parameter.left].token);
                                let other = literal_type(source, right.token);
                                if other == TYPE_STRING || left == TYPE_STRING { result = TYPE_STRING; }
                                else if left == TYPE_NUMBER && other == TYPE_NUMBER { result = TYPE_NUMBER; }
                                break;
                            }
                            if parameter.left == parameter.alternate { display.text.append("any"); return true; }
                            if body.kind == ExpressionKind.Property { return false; }
                            if parameter.left + 1 == parameter.alternate {
                                returned_type.primitive = primitive_type(source, checker.type_members[parameter.left].token);
                            }
                            return append_signature_atom(checker, source,
                                Span { start: parameter.left, end: parameter.alternate }, display);
                        }
                        formal = parameter.right;
                    }
                }
            }
        }
    } else {
        let target = result_function_target(checker, source, expressions, owner, index);
        if target < 0 { return false; }
        let fn_decl .= checker.declarations[target];
        if fn_decl.generator || fn_decl.async_function || checker.values[target].first_overload >= 0 { return false; }
        if !append_function_parameters(checker, source, fn_decl, display) { return false; }
        if returned_type { returned_type.start = display.text.len; }
        if fn_decl.type_start < fn_decl.type_end {
            let span = Span { start: fn_decl.type_start, end: fn_decl.type_end };
            if append_signature_atom(checker, source, span, display) { return true; }
            return append_jsx_prop_annotation(checker, source, checker.declarations, span, false, display);
        }
        result = checker.values[target].inferred;
    }
    if result == TYPE_UNKNOWN { return false; }
    // Explicit return annotations were rendered above. Only an inferred
    // nullish result widens to any outside strict null checking.
    if !checker.strict_null_checks && (result == TYPE_NULL || result == TYPE_UNDEFINED) {
        display.text.append(if arrow.kind == ExpressionKind.Arrow && arrow.async_function { "Promise<any>" } else { "any" });
        return true;
    }
    if arrow.kind == ExpressionKind.Arrow && arrow.async_function {
        display.text.append("Promise<");
        append_type(display, result);
        display.text.push('>');
        return true;
    }
    if returned_type { returned_type.primitive = result; }
    append_type(display, result);
    return true;
}

// Compare callback returns after the object has supplied contextual parameter
// types. A void result in either direction allows the caller to discard it.
fn check_object_callback_assertion(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                                   literal: const Expression&, target: Span, offset: i64) {
    if literal.left < 0 || target.start >= target.end { return; }
    let expressions = checker.expressions;
    var next = literal.left;
    while next >= 0 {
        let item .= expressions[next];
        if item.left < 0 { return; }
        let kind = expressions[ungroup(expressions, item.left)].kind;
        if kind == ExpressionKind.Arrow || kind == ExpressionKind.ObjectMethod { break; }
        next = item.right;
    }
    if next < 0 { return; }
    let instance = resolve_declared_type(checker, DeclaredType {
        file: checker.file_id, syntax: target, owner: checker.declaration_base + owner
    });
    if instance.file < 0 { return; }
    var display = Diagnostics {};
    var conflict = -1;
    var actual = TYPE_UNKNOWN;
    var expected = TYPE_UNKNOWN;
    display.text.append("{ ");
    var field = literal.left;
    while field >= 0 {
        let member .= expressions[field];
        if member.alternate >= 0 || member.left < 0 || member.token.kind != TokenKind.Identifier { return; }
        let name = object_member_name(source, member.token);
        display.text.append(name);
        let value = ungroup(expressions, member.left);
        let node .= expressions[value];
        let method = node.kind == ExpressionKind.ObjectMethod;
        if !method { display.text.append(": "); }
        if method || node.kind == ExpressionKind.Arrow {
            let index = if method { checker.local_classes[node.alternate].method_body } else { value };
            if index < 0 || expressions[index].generator || expressions[index].async_function { return; }
            let result = checker.arrow_return_types[index].types;
            if result == TYPE_UNKNOWN || result == TYPE_NEVER { return; }
            var arity = CallbackArityError {};
            let context = declared_member_callback(checker, instance, name, arity, 0);
            if arity.method_end > arity.method + 1 { return; }
            var wanted = TYPE_UNKNOWN;
            if arity.method >= 0 {
                let declaration .= checker.all_declarations[arity.method];
                wanted = declared_primitive_type(checker, declared_type_slice(instance, declaration.type_start, declaration.type_end));
            } else if arity.callable.file >= 0 {
                let view, signature = declared_callable_type(checker, arity.callable);
                if view.file >= 0 {
                    wanted = declared_primitive_type(checker, declared_type_slice(view, signature.returns.start, signature.returns.end));
                }
            }
            if conflict < 0 && wanted != TYPE_UNKNOWN && wanted != TYPE_VOID && result != TYPE_VOID &&
               (wanted & result) == 0 && !assignable(result, wanted, checker.strict_null_checks) &&
               !assignable(wanted, result, checker.strict_null_checks) {
                conflict = field;
                actual = result;
                expected = wanted;
            }
            let attribute = JsxAttributeType { part: -1, types: TYPE_UNKNOWN, result: result };
            if !append_jsx_inferred_arrow(checker, source, checker.declarations, expressions, index, attribute,
                                          display, context, Span { start: 0, end: 0 }, method, wanted) { return; }
        } else {
            if node.kind != ExpressionKind.Leaf { return; }
            let types = literal_type(source, node.token);
            if types == TYPE_UNKNOWN { return; }
            append_type(display, types);
        }
        display.text.append("; ");
        field = member.right;
    }
    if conflict < 0 { return; }
    display.text.push('}');
    var wanted = Diagnostics {};
    if !append_jsx_prop_annotation(checker, source, checker.declarations, target, false, wanted) { return; }
    seek_diagnostic(checker, source, offset);
    let message = checker.diagnostics;
    report_unrelated_assertion(message, path, checker.position, TYPE_UNKNOWN, TYPE_UNKNOWN, display.text, wanted.text);
    checker.failed = true;
    if instance.nominal && checker.all_declarations[instance.owner].class_declaration {
        let text = declared_type_source(checker, instance.file);
        var missing: Span[5] = default<Span[5]>();
        var count = 0;
        for index in instance.owner + 1..instance.owner + 1 + checker.all_declarations[instance.owner].class_member_count {
            let member .= checker.all_declarations[index];
            if member.static_member || member.computed_key >= 0 || member.name.kind != TokenKind.Identifier ||
               member.accessor == 's' || member.overload_signature || spells(text, member.name, "constructor") { continue; }
            let marker = scan(text, member.name.end);
            if spells(text, marker, "?") { continue; }
            if object_literal_property(source, expressions, literal.left, object_member_name(text, member.name)) < 0 {
                if count < 5 { missing[count] = Span { start: member.name.start, end: member.name.end }; }
                count += 1;
            }
        }
        if count > 0 {
            let shown = if count > 5 { 4 } else { count };
            report_missing_required_properties(message, path, checker.position, display.text, wanted.text, text,
                                               missing[..shown], count - shown, true);
            return;
        }
    }
    message.text.append("  The types returned by '");
    append_token(source, expressions[conflict].token, message.text);
    message.text.append("(...)' are incompatible between these types.\n    Type '");
    append_type(message, actual);
    message.text.append("' is not comparable to type '");
    append_type(message, expected);
    message.text.append("'.\n");
}

// An assertion can succeed in either direction. A single compatible overload
// suffices in reverse, while the function must implement every overload forward.
fn check_function_assertion(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                            index: i64, target: Span, offset: i64) {
    let nodes = checker.type_members;
    let expressions = checker.expressions;
    let arrow .= expressions[index];
    if arrow.async_function || arrow.generator || arrow.generic_start != arrow.generic_end { return; }
    let actual = if arrow.type_start < arrow.type_end {
        scalar_assertion_type(source, nodes, Span { start: arrow.type_start, end: arrow.type_end })
    } else { checker.arrow_return_types[index].types };
    if actual == TYPE_UNKNOWN || actual == TYPE_NEVER { return; }
    var span = contextual_type_span(checker, source, target.start, target.end);
    if span.start >= span.end { return; }
    let named = nodes[span.start].kind == TypeSyntaxKind.Name;
    if named || nodes[span.start].kind == TypeSyntaxKind.Object {
        let first, last = object_member_span(checker, source, checker.declarations, span.start, span.end);
        if first >= last { return; }
        span = Span { start: first, end: last };
    }
    let overloads = nodes[span.start].end < span.end;
    var display = Diagnostics {};
    var detail = Diagnostics {};
    var inferred = false;
    var context = Span { start: -1, end: -1 };
    if overloads { display.text.append("{ "); }
    var at = span.start;
    while at < span.end {
        let marker .= nodes[at];
        if marker.kind != TypeSyntaxKind.Function || marker.end <= at || marker.end > span.end { return; }
        let signature = callable_annotation(checker, source, at, marker.end);
        if !signature_atom(checker, signature.returns) { return; }
        let result = primitive_type(source, nodes[signature.returns.start].token);
        if result == TYPE_UNKNOWN || result == TYPE_NEVER { return; }
        let required, maximum = append_simple_signature(checker, source, signature, display, overloads);
        if required < 0 { return; }
        if overloads { display.text.append("; "); }
        var count = 0;
        var next = arrow.right;
        var formal = signature.parameters.start;
        var incompatible = -1;
        var parameter = -1;
        while next >= 0 {
            let item .= expressions[next];
            let implicit = item.left == item.alternate;
            if (implicit && overloads) || (!implicit && item.left + 1 != item.alternate) ||
               item.rest || item.optional || item.binding >= 0 ||
               item.default_value >= 0 || spells(source, item.token, "this") { return; }
            inferred = inferred || implicit;
            if formal < signature.parameters.end {
                let b = primitive_type(source, nodes[formal + 1].token);
                let a = if implicit { b } else { primitive_type(source, nodes[item.left].token) };
                if a == TYPE_UNKNOWN || b == TYPE_UNKNOWN { return; }
                if incompatible < 0 && !assignable(a, b, checker.strict_null_checks) &&
                   !assignable(b, a, checker.strict_null_checks) {
                    incompatible = next;
                    parameter = formal;
                }
                formal = nodes[formal].end;
            }
            count += 1;
            next = item.right;
        }
        at = marker.end;
        let overlap = (result & actual) != 0 || assignable(result, actual, checker.strict_null_checks) ||
                      assignable(actual, result, checker.strict_null_checks);
        if incompatible < 0 && required <= count && (actual == TYPE_VOID || overlap) { return; }
        if detail.text.len > 0 { continue; }
        if inferred && count <= maximum {
            let view = DeclaredType { file: checker.file_id, syntax: span, owner: checker.declaration_base + owner };
            context = contextual_declared_signature_callback(checker, view, signature);
        }
        if count > maximum {
            detail.text.append("  Target signature provides too few arguments. Expected ");
            format(detail.text, count);
            detail.text.append(" or more, but got ");
            format(detail.text, maximum);
            detail.text.append(".\n");
        } else if incompatible >= 0 {
            let item .= expressions[incompatible];
            detail.text.append("  Types of parameters '");
            append_token(source, item.token, detail.text);
            detail.text.append("' and '");
            append_token(source, nodes[parameter].token, detail.text);
            detail.text.append("' are incompatible.\n    Type '");
            append_token(source, nodes[parameter + 1].token, detail.text);
            detail.text.append("' is not comparable to type '");
            append_token(source, nodes[item.left].token, detail.text);
            detail.text.append("'.\n");
        } else if !overlap && result != TYPE_VOID {
            detail.text.append("  Type '");
            append_type(detail, actual);
            detail.text.append("' is not comparable to type '");
            append_type(detail, result);
            detail.text.append("'.\n");
        }
    }
    if detail.text.len == 0 { return; }
    if overloads { display.text.push('}'); }
    var supplied = Diagnostics {};
    if inferred {
        let attribute = JsxAttributeType { part: -1, types: TYPE_UNKNOWN, result: actual };
        if !append_jsx_inferred_arrow(checker, source, checker.declarations, expressions, index, attribute, supplied, context) { return; }
    } else if !append_function_value(checker, source, owner, index, supplied) { return; }
    if named {
        display.text.resize(0);
        append_token(source, nodes[target.start].token, display.text);
    }
    seek_diagnostic(checker, source, offset);
    report_unrelated_assertion(checker.diagnostics, path, checker.position, TYPE_UNKNOWN, TYPE_UNKNOWN,
                               supplied.text, display.text);
    checker.diagnostics.text.append(detail.text);
    checker.failed = true;
}

struct FunctionTarget {
    weak: bool = false,
    index_type: u8 = TYPE_UNKNOWN,
    primitives: u8 = TYPE_UNKNOWN,
}

// A plain call signature cannot satisfy a primitive, an array or a record
// requiring members absent from Function. Exclude callable intersections.
fn append_noncallable_target(checker: Checker&, source: const u8[:], owner: i64, target: Span,
                             display: Diagnostics&, info: FunctionTarget&, literal: bool) -> bool {
    let nodes = checker.type_members;
    let head .= nodes[target.start];
    if head.end < target.end {
        for i in target.start..target.end {
            let part .= nodes[i];
            let kind = primitive_type(source, part.token);
            if kind == TYPE_UNKNOWN || part.kind != TypeSyntaxKind.Name || part.end != i + 1 ||
               part.intersection || part.keyof { return false; }
            info.primitives |= kind;
        }
        let defined = info.primitives & ~TYPE_NULLISH;
        // Only the display drops nullish constituents. The full target
        // determines whether calling the supplied function would succeed.
        append_type(display, if defined != 0 && (defined & (defined - 1)) == 0 { defined } else { info.primitives });
        return true;
    }
    if head.end != target.end || head.keyof { return false; }
    if undefined_query_target(checker, source, target.start) {
        info.primitives = TYPE_UNDEFINED;
        display.text.append("undefined");
        return true;
    }
    if head.kind == TypeSyntaxKind.Tuple && head.base_end == target.end {
        if target.start + 1 < target.end && nodes[target.start + 1].rest && nodes[target.start + 1].end == target.end {
            let rest = assignment_array_type(checker, source, target.start + 2, target.end);
            if !rest.array { return false; }
            append_assignment_array(checker, source, display, rest);
            return true;
        }
        return append_tuple_diagnostic(checker, source, target, display);
    }
    let array = assignment_array_type(checker, source, target.start, target.end);
    if array.array {
        append_assignment_array(checker, source, display, array);
        return true;
    }
    // any and unknown have no primitive mask, but an array of either
    // still requires the array members.
    let list = inference_projection(checker, source, nodes, target.start, target.end);
    if (list.kind == InferenceShapeKind.Array || list.kind == InferenceShapeKind.ReadonlyArray) &&
       list.start + 1 == list.end && !nodes[list.start].keyof &&
       (spells(source, nodes[list.start].token, "any") || spells(source, nodes[list.start].token, "unknown")) {
        if list.kind == InferenceShapeKind.ReadonlyArray { display.text.append("readonly "); }
        append_token(source, nodes[list.start].token, display.text);
        display.text.append("[]");
        return true;
    }
    if signature_atom(checker, target) && primitive_type(source, head.token) != TYPE_UNKNOWN {
        append_token(source, head.token, display.text);
        return true;
    }
    if head.kind == TypeSyntaxKind.Name && target.start + 1 == target.end && plain_discriminant_literal(source, head.token) {
        return append_assignment_literal(source, head.token, display);
    }
    if head.kind == TypeSyntaxKind.Generic && head.base_end == target.end && head.arguments == 2 &&
       spells(source, head.token, "Record") && unshadowed_standard_type(checker, source, head.token) {
        if target.end != target.start + 3 { return false; }
        let key = primitive_type(source, nodes[target.start + 1].token);
        if key != TYPE_NUMBER && key != TYPE_STRING { return false; }
        if key == TYPE_STRING && spells(source, nodes[target.start + 2].token, "any") { return false; }
        info.index_type = key;
        display.text.append("Record");
        return append_jsx_type_arguments(checker, source, checker.declarations, target.start + 1, target.end, display, 8);
    }
    if head.kind == TypeSyntaxKind.Generic && head.base_end == target.end && head.arguments == 1 {
        let name = source[head.token.start..head.token.end];
        if !contains_sorted_name("ArrayLike Iterable Promise PromiseLike ReadonlySet Set", name) ||
           !unshadowed_standard_type(checker, source, head.token) { return false; }
        if name == "ArrayLike" { info.index_type = TYPE_NUMBER; }
        display.text.append(name);
        return append_jsx_type_arguments(checker, source, checker.declarations, target.start + 1, target.end, display, 8);
    }
    if head.kind != TypeSyntaxKind.Name && head.kind != TypeSyntaxKind.Object { return false; }
    let record = annotated_record(checker, source, owner, target.start, target.end);
    var at = record.fields.start;
    if head.kind == TypeSyntaxKind.Object && at < record.fields.end && nodes[at].kind == TypeSyntaxKind.IndexSignature {
        let field .= nodes[at];
        if field.end != record.fields.end || field.arguments != 1 || field.invalid_index_parameter ||
           field.base_end + 1 != field.end || primitive_type(source, nodes[field.base_end].token) == TYPE_UNKNOWN { return false; }
        let key = broad_index_keys(source, nodes, at + 1, field.base_end);
        if key != TYPE_NUMBER && key != TYPE_STRING { return false; }
        info.index_type = key;
        return append_jsx_prop_annotation(checker, source, checker.declarations, target, false, display);
    }
    var required = false;
    var weak = at < record.fields.end;
    // A fresh function already shares the built-in members of its target.
    // Named functions may have acquired extra properties through assignments.
    if literal && record.interface_index >= 0 && at < record.fields.end {
        let base .= nodes[at];
        if base.kind == TypeSyntaxKind.Name && base.end == at + 1 &&
           contains_sorted_name("CallableFunction Function NewableFunction", source[base.token.start..base.token.end]) &&
           unshadowed_standard_type(checker, source, base.token) {
            at = base.end;
            weak = false;
        }
    }
    while at < record.fields.end {
        let field .= nodes[at];
        if field.kind != TypeSyntaxKind.ObjectProperty || field.end <= at + 1 { return false; }
        let key = object_member_name(source, field.token);
        let shared = function_object_property(key) || object_prototype_property(key);
        if shared || !field.optional { weak = false; }
        if !field.optional && !shared { required = true; }
        at = field.end;
    }
    info.weak = weak;
    return (required || weak) && append_assignment_record(checker, source, record, display);
}

fn append_computed_callback(checker: Checker&, source: const u8[:], owner: i64, arrow: const Expression&,
                            index: i64, display: Diagnostics&) -> bool {
    let nodes = checker.expressions;
    let result = inferred_arrow_return(checker, arrow);
    if result < 0 || arrow.right < 0 || arrow.generic_start != arrow.generic_end { return false; }
    let parameter .= nodes[arrow.right];
    if parameter.right >= 0 || parameter.rest || parameter.default_value >= 0 ||
       parameter.left != parameter.alternate { return false; }
    let item .= nodes[index];
    let binding = nodes[item.left].token;
    let key .= nodes[item.alternate];
    if key.token.kind != TokenKind.Identifier || (key.kind == ExpressionKind.Property &&
       (key.optional || nodes[key.left].kind != ExpressionKind.Leaf || nodes[key.left].token.kind != TokenKind.Identifier)) {
        return false;
    }
    let body = ungroup(nodes, result);
    if nodes[body].kind != ExpressionKind.Leaf { return false; }
    let token = nodes[body].token;
    var types = literal_type(source, token);
    if undefined_guard(checker, source, checker.declarations[owner], nodes, body) { types = TYPE_UNDEFINED; }
    else if types == TYPE_UNKNOWN && !spells(source, token, source[binding.start..binding.end]) { return false; }
    display.text.append("({ [");
    if key.kind == ExpressionKind.Property {
        append_token(source, nodes[key.left].token, display.text);
        display.text.push('.');
    }
    append_token(source, key.token, display.text);
    display.text.append("]: ");
    append_token(source, binding, display.text);
    display.text.append(" }: {}) => ");
    if types == TYPE_UNKNOWN || (!checker.strict_null_checks && (types & TYPE_NULLISH) != 0) {
        display.text.append("any");
    } else { append_type(display, types); }
    return true;
}

fn check_noncallable_target(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                            target: Span, input: i64, offset: i64, argument: bool, optional: bool = false) -> bool {
    if input < 0 || owner < 0 { return false; }
    let expressions = checker.expressions;
    let value = ungroup(expressions, input);
    let node .= expressions[value];
    var arrow = value;
    var annotation = Span { start: 0, end: 0 };
    var signature = CallableAnnotation {};
    var construct = false;
    var abstract_source = false;
    if node.kind != ExpressionKind.Arrow {
        if node.kind != ExpressionKind.Leaf || node.token.kind != TokenKind.Identifier { return false; }
        let function = result_function_target(checker, source, expressions, owner, value);
        if function < 0 {
            let first, last, init = expression_annotation(checker, source, checker.declarations, expressions, owner, value);
            if first < last {
                annotation = Span { start: first, end: last };
                signature, construct, abstract_source = assignment_signature(checker, source, annotation);
                if signature.returns.start >= signature.returns.end { return false; }
            } else {
                let assigned = if init >= 0 { init } else {
                    prior_variable_initializer(checker, source, expressions, owner, value, node.token.start, false)
                };
                if assigned < 0 { return false; }
                arrow = ungroup(expressions, assigned);
                if expressions[arrow].kind != ExpressionKind.Arrow { return false; }
            }
        }
    }
    let computed = if argument && node.kind == ExpressionKind.Arrow && node.right >= 0 &&
                      signature_atom(checker, target) && primitive_type(source, checker.type_members[target.start].token) != TYPE_UNKNOWN {
        dynamic_binding_element(checker, source, owner, expressions[node.right].binding)
    } else { -1 };
    var expected = Diagnostics {};
    var info = FunctionTarget {};
    if !append_noncallable_target(checker, source, owner, target, expected, info, node.kind == ExpressionKind.Arrow) {
        return false;
    }
    // Primitive targets are disjoint from constructor values. Structural targets
    // also need a comparison against the constructed instance for weak types.
    if construct && info.primitives == TYPE_UNKNOWN &&
       !(signature_atom(checker, target) && primitive_type(source, checker.type_members[target.start].token) != TYPE_UNKNOWN) {
        return false;
    }
    var actual = Diagnostics {};
    var returned = FunctionResultDisplay {};
    if annotation.start < annotation.end {
        if signature_atom(checker, annotation) { append_token(source, checker.type_members[annotation.start].token, actual.text); }
        else {
            if construct { actual.text.append(if abstract_source { "abstract new " } else { "new " }); }
            let _, count = append_simple_signature(checker, source, signature, actual);
            if count < 0 { return false; }
        }
        if signature_atom(checker, signature.returns) {
            returned.primitive = primitive_type(source, checker.type_members[signature.returns.start].token);
        }
    } else if computed >= 0 {
        if !append_computed_callback(checker, source, owner, node, computed, actual) { return false; }
    } else if !append_function_value(checker, source, owner, arrow, actual, returned) { return false; }
    let accepts_undefined = optional && checker.strict_null_checks && !checker.exact_optional_property_types;
    let defined = info.primitives & ~TYPE_NULLISH;
    if accepts_undefined && (info.primitives & TYPE_UNDEFINED) == 0 && (defined & (defined - 1)) != 0 {
        expected.text.append(" | undefined");
    }
    if info.weak {
        seek_diagnostic(checker, source, offset);
        let message = checker.diagnostics;
        append_diagnostic_position(message, path, checker.position);
        message.text.append("TS2559: Type '");
        message.text.append(actual.text);
        message.text.append("' has no properties in common with type '");
        message.text.append(expected.text);
        message.text.append("'.\n");
        checker.failed = true;
        return true;
    }
    // Outside strict null checking, an explicitly nullish result can
    // satisfy the target by calling the function. Highlight the function.
    let nullish_result = !checker.strict_null_checks &&
        (returned.primitive == TYPE_NULL || returned.primitive == TYPE_UNDEFINED ||
         (returned.start >= 0 && (actual.text[returned.start..] == "null" || actual.text[returned.start..] == "undefined")));
    let call_result = if nullish_result || (accepts_undefined && returned.primitive == TYPE_UNDEFINED) { true }
                      else if info.primitives != TYPE_UNKNOWN && returned.primitive != TYPE_UNKNOWN {
                          assignable(returned.primitive, info.primitives, checker.strict_null_checks)
                      } else if returned.start >= 0 { actual.text[returned.start..] == expected.text }
                      else { signature_atom(checker, signature.returns) &&
                             spells(source, checker.type_members[signature.returns.start].token, expected.text) };
    let position = if call_result && !argument { expression_start(expressions, input) } else { offset };
    report_assignment_difference(checker, source, path, position, actual.text, expected.text, argument);
    // A bare parameter shares the arrow's start but has a shorter span.
    if argument && node.kind == ExpressionKind.Arrow && checker.diagnostics.track_entries {
        checker.diagnostics.entries[checker.diagnostics.entries.len - 1].extended_span = true;
    }
    if info.index_type != TYPE_UNKNOWN {
        checker.diagnostics.text.append("  Index signature for type '");
        append_type(checker.diagnostics, info.index_type);
        checker.diagnostics.text.append("' is missing in type '");
        checker.diagnostics.text.append(actual.text);
        checker.diagnostics.text.append("'.\n");
    }
    return true;
}

struct ClassConstructor {
    parameters: Span = Span { start: 0, end: 0 },
    minimum: i64 = 0,
    visibility: u8 = 0,
    declared: bool = false,
    rest: bool = false,
}

fn class_constructor_signature(checker: Checker&, source: const u8[:], local: i64) -> ClassConstructor, bool {
    let index, _, _ = local_constructor(checker, source, checker.declarations, checker.expressions, local);
    if index < 0 { return ClassConstructor {}, index == -1; }
    let ctor .= checker.declarations[index];
    let visibility, _ = member_modifiers(source, ctor.statement_start, ctor.name.start);
    return ClassConstructor { parameters: Span { start: ctor.parameter_start, end: ctor.parameter_end },
                              minimum: ctor.minimum_arguments, visibility: visibility, declared: true, rest: ctor.rest_parameter }, true;
}

fn constructor_value_difference(checker: Checker&, source: const u8[:], param: const Parameter&, name: Token,
                                left: Span, right: Span, optional: bool, query: bool, detail: Diagnostics&) -> bool {
    let from = assignment_array_type(checker, source, left.start, left.end);
    var to = assignment_array_type(checker, source, right.start, right.end);
    if right.start == right.end && param.default_value >= 0 && !param.rest {
        let inferred = literal_assignment_field(checker, source, param.default_value);
        to = AssignmentArray { types: inferred.types, array: inferred.array };
    }
    if from.types == TYPE_UNKNOWN || to.types == TYPE_UNKNOWN { return false; }
    let union = optional && checker.strict_null_checks;
    let nullable = (param.optional || param.default_value >= 0) && checker.strict_null_checks;
    let bivariant = query || !checker.strict_function_types;
    let missing = union && !nullable && !bivariant;
    let frozen = from.frozen && !to.frozen;
    if from.array == to.array && !missing &&
       ((!frozen && assignable(from.types, to.types, checker.strict_null_checks)) ||
        (bivariant && (!to.frozen || from.frozen) && assignable(to.types, from.types, checker.strict_null_checks))) {
        return false;
    }
    append_parameter_conflict(source, param.name, name, detail);
    if frozen && to.array && !union {
        detail.text.append("    The type '");
        append_assignment_array(checker, source, detail, from);
        detail.text.append("' is 'readonly' and cannot be assigned to the mutable type '");
        append_assignment_array(checker, source, detail, to);
        detail.text.append("'.\n");
        return true;
    }
    detail.text.append("    Type '");
    append_assignment_array(checker, source, detail, from);
    if union { detail.text.append(" | undefined"); }
    detail.text.append("' is not assignable to type '");
    append_assignment_array(checker, source, detail, to);
    if nullable && (union || (!to.array && to.types == TYPE_BOOLEAN)) { detail.text.append(" | undefined"); }
    detail.text.append("'.\n");
    if union {
        detail.text.append("      Type '");
        if missing { detail.text.append("undefined"); } else { append_assignment_array(checker, source, detail, from); }
        detail.text.append("' is not assignable to type '");
        append_assignment_array(checker, source, detail, to);
        detail.text.append("'.\n");
    } else if from.array && to.array {
        detail.text.append("      Type '");
        append_type(detail, from.types);
        detail.text.append("' is not assignable to type '");
        append_type(detail, to.types);
        detail.text.append("'.\n");
    }
    return true;
}

fn constructor_parameter_difference(checker: Checker&, source: const u8[:], supplied: ClassConstructor,
                                    target: ClassConstructor, expected: CallableAnnotation, query: bool,
                                    detail: Diagnostics&) -> bool {
    let _, maximum = factory_call_arity(checker.type_members, source, expected.parameters);
    let count = if query { target.parameters.end - target.parameters.start } else { maximum as i64 };
    if count >= 0 && !target.rest && supplied.minimum > count {
        return signature_parameter_difference(checker, source, CallableAnnotation {}, expected, supplied.minimum, 0, count, detail);
    }
    // Class declarations use Parameter entries. Explicit construct signatures use type nodes.
    var at = if query { target.parameters.start } else { expected.parameters.start };
    let end = if query { target.parameters.end } else { expected.parameters.end };
    var index = supplied.parameters.start;
    while index < supplied.parameters.end && at < end {
        let param .= checker.parameters[index];
        let name = if query { checker.parameters[at].name } else { checker.type_members[at].token };
        let optional = if query { checker.parameters[at].optional } else { checker.type_members[at].optional };
        let rest = if query { checker.parameters[at].rest } else { checker.type_members[at].rest };
        var left = if query { Span { start: checker.parameters[at].type_start, end: checker.parameters[at].type_end } }
                   else { Span { start: at + 1, end: checker.type_members[at].end } };
        var right = Span { start: param.type_start, end: param.type_end };
        if !param.rest || rest { index += 1; }
        if !rest { at = if query { at + 1 } else { left.end }; }
        if rest { left = array_element_annotation(checker, source, left.start, left.end); }
        if param.rest { right = array_element_annotation(checker, source, right.start, right.end); }
        if !signature_atom(checker, left) || !signature_atom(checker, right) {
            if constructor_value_difference(checker, source, param, name, left, right, optional, query, detail) { return true; }
            continue;
        }
        if signature_atom_difference(checker, source, left.start, right.start, optional,
                                     param.optional || param.default_value >= 0, true, detail, query, param.name, name) {
            return true;
        }
    }
    return false;
}

fn check_static_assignment(checker: Checker&, source: const u8[:], path: const u8[:], origin: i64, target: i64,
                           offset: i64, argument: bool) -> bool {
    let comparison = compare_class_fields(checker, source, origin, target, true);
    let count = comparison.count;
    if count == 0 && comparison.incompatible < 0 && comparison.restriction.supplied < 0 { return false; }
    var supplied = Diagnostics {};
    supplied.text.append("typeof ");
    append_token(source, checker.all_declarations[origin].name, supplied.text);
    var wanted = Diagnostics {};
    wanted.text.append("typeof ");
    append_token(source, checker.all_declarations[target].name, wanted.text);
    if count > 0 {
        seek_diagnostic(checker, source, offset);
        let shown = if count > 5 { 4 } else { count };
        report_missing_required_properties(checker.diagnostics, path, checker.position, supplied.text, wanted.text,
                                           source, comparison.missing[..shown], count - shown);
        checker.failed = true;
    } else {
        report_assignment_difference(checker, source, path, offset, supplied.text, wanted.text, argument);
        append_class_field_difference(checker, source, path, comparison, origin, target, false);
    }
    return true;
}

// A plain module binding can carry an abstract constructor type without
// itself being a class value. Resolve the declared query at its source.
fn assigned_abstract_constructor(checker: Checker&, source: const u8[:], owner: i64, value: i64) -> i64 {
    if checker.has_assertion_signatures || checker.has_imported_predicates { return -1; }
    let context .= checker.declarations[owner];
    if context.namespace_owner >= 0 || context.initializer != value || context.binding_leaf ||
       context.class_declaration || context.function_declaration || checker.arrow_scopes.len > 0 { return -1; }
    let index = ungroup(checker.expressions, value);
    let expression .= checker.expressions[index];
    if expression.kind != ExpressionKind.Leaf || expression.token.kind != TokenKind.Identifier ||
       local_reference(checker, index) >= 0 { return -1; }
    let name = source[expression.token.start..expression.token.end];
    if find_parameter(checker, source, context, name) >= 0 ||
       arrow_parameter(checker, source, checker.expressions, owner, name) >= 0 { return -1; }
    let binding = get(checker.symbols, name);
    if binding == null { return -1; }
    let input .= checker.declarations[binding];
    if input.namespace_owner >= 0 || input.binding_leaf || input.name.start >= expression.token.start ||
       input.type_start + 1 != input.type_end ||
       !(spells(source, input.keyword, "const") || spells(source, input.keyword, "let") ||
         spells(source, input.keyword, "var")) { return -1; }
    let query .= checker.type_members[input.type_start];
    if query.kind != TypeSyntaxKind.Query || query.keyof || query.intersection ||
       query.end != input.type_end || query.base_end != input.type_end { return -1; }
    let queried = source[query.token.start..query.token.end];
    let origin = get(checker.symbols, queried);
    if origin == null || lexical_value_in_type(checker, source, query.token, queried) { return -1; }
    let class .= checker.declarations[origin];
    return if class.class_declaration && class.namespace_owner < 0 && class.abstract_start >= 0 {
        checker.declaration_base + origin
    } else { -1 };
}

// A type query can name an ambient value with a constructor interface,
// rather than naming the class value itself.
fn queried_constructor_interface(checker: Checker&, source: const u8[:], owner: i64,
                                 annotation: Span) -> i64 {
    let span = contextual_type_span(checker, source, annotation.start, annotation.end);
    if span.end != span.start + 1 { return -1; }
    let query .= checker.type_members[span.start];
    if query.kind != TypeSyntaxKind.Query || query.keyof || query.intersection || query.base_end != span.end { return -1; }
    let name = source[query.token.start..query.token.end];
    if visible_local(checker, name) >= 0 || checker.declarations[owner].namespace_owner >= 0 ||
       arrow_parameter(checker, source, checker.expressions, owner, name) >= 0 ||
       find_parameter(checker, source, checker.declarations[owner], name) >= 0 { return -1; }
    let binding = get(checker.symbols, name);
    if binding == null { return -1; }
    let value .= checker.declarations[binding];
    if !value.ambient || value.namespace_owner >= 0 || value.type_end != value.type_start + 1 ||
       !(spells(source, value.keyword, "var") || spells(source, value.keyword, "let") ||
         spells(source, value.keyword, "const")) { return -1; }
    let node .= checker.type_members[value.type_start];
    if node.kind != TypeSyntaxKind.Name || node.keyof || node.base_end != value.type_end { return -1; }
    let alias = type_view_declaration(checker, source,
        TypeView { syntax: Span { start: value.type_start, end: value.type_end }, owner: binding });
    if alias < 0 { return -1; }
    let target .= checker.declarations[alias];
    if !target.interface_type || target.generic_count != 0 || target.namespace_owner >= 0 { return -1; }
    let shape = declaration_type_shape(checker.type_members, target);
    let first = interface_heritage_end(checker.type_members, shape.start, shape.end);
    var index = first;
    while index < shape.end {
        let signature = construct_signature_at(checker, source, index);
        if signature.marker >= 0 && !signature.abstract { return alias; }
        index = checker.type_members[index].end;
    }
    return -1;
}

// A write checks the asserted type of the initializer even when the binding
// has no annotation. A lone call or construct member acts as a function type.
fn check_asserted_signature_write(checker: Checker&, source: const u8[:], path: const u8[:],
                                  owner: i64, index: i64, value: i64) -> bool {
    let expressions = checker.expressions;
    let offset = expressions[index].token.start;
    let initializer = prior_variable_initializer(checker, source, expressions, owner, index, offset, false);
    if initializer < 0 { return false; }
    let initial .= expressions[initializer];
    if initial.kind != ExpressionKind.TypeAssertion || initial.type_start >= initial.type_end { return false; }
    var target = Span { start: initial.type_start, end: initial.type_end };
    let nodes = checker.type_members;
    let head .= nodes[target.start];
    if head.base_end != target.end { return false; }
    if head.kind == TypeSyntaxKind.Object {
        let first, last = object_member_span(checker, source, checker.declarations, target.start, target.end);
        if first >= last || nodes[first].end != last { return false; }
        if nodes[first].kind == TypeSyntaxKind.Function { target = Span { start: first, end: last }; }
        else if nodes[first].kind != TypeSyntaxKind.IndexSignature { return false; }
    } else if head.kind != TypeSyntaxKind.Function { return false; }
    return check_signature_assignment(checker, source, path, owner, target, value, TYPE_UNKNOWN, offset);
}

// A mutable binding keeps the inferred constructor or instance type across
// writes. Resolve the initializer in its declaration's scope.
fn check_inferred_constructor_write(checker: Checker&, source: const u8[:], path: const u8[:],
                                   owner: i64, index: i64, value: i64) -> bool {
    let expressions = checker.expressions;
    let token = expressions[index].token;
    let initializer = prior_variable_initializer(checker, source, expressions, owner, index, token.start, false);
    if initializer < 0 { return false; }
    let initial .= expressions[initializer];
    if !initial.construct && initial.kind != ExpressionKind.Leaf { return false; }
    var scope = owner;
    if local_reference(checker, index) < 0 {
        let binding = get(checker.symbols, source[token.start..token.end]);
        if binding == null || checker.declarations[owner].namespace_owner >= 0 { return false; }
        scope = binding;
    }
    let origin = class_value_origin(checker, source, expressions, scope, if initial.construct { initial.left } else { initializer });
    let local = origin - checker.declaration_base;
    if local < 0 || local >= checker.declarations.len || !checker.declarations[local].class_declaration { return false; }
    if initial.construct {
        if checker.declarations[local].generic_count != 0 { return false; }
        return check_class_assignment(checker, source, path, owner, Span { start: 0, end: 0 }, value, token.start, false, origin);
    }
    return check_constructor_assignment(checker, source, path, owner, Span { start: 0, end: 0 }, value,
                                        CallableAnnotation {}, true, false, token.start, false, local);
}

fn check_constructor_assignment(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                                annotation: Span, value: i64, expected: CallableAnnotation, query: bool,
                                abstract_target: bool, offset: i64, argument: bool, inferred: i64 = -1) -> bool {
    var origin = class_value_origin(checker, source, checker.expressions, owner, value);
    let direct = origin >= 0;
    if !direct && query && !argument {
        origin = assigned_abstract_constructor(checker, source, owner, value);
    }
    let local = origin - checker.declaration_base;
    if local < 0 || local >= checker.declarations.len || !checker.declarations[local].class_declaration { return false; }
    let input, known = class_constructor_signature(checker, source, local);
    if !known { return false; }
    var required = -1;
    var target = ClassConstructor {};
    var abstract = abstract_target;
    if query {
        required = if inferred >= 0 { inferred } else {
            queried_class_origin(checker, source, checker.expressions, owner, annotation, false) - checker.declaration_base
        };
        if required < 0 || required >= checker.declarations.len || required == local {
            if !direct || checker.declarations[local].abstract_start < 0 { return false; }
            let target_interface = queried_constructor_interface(checker, source, owner, annotation);
            if target_interface < 0 { return false; }
            var supplied = Diagnostics {};
            supplied.text.append("typeof ");
            append_token(source, checker.declarations[local].name, supplied.text);
            let name = checker.declarations[target_interface].name;
            report_assignment_difference(checker, source, path, offset, supplied.text, source[name.start..name.end], argument);
            checker.diagnostics.text.append("  Cannot assign an abstract constructor type to a non-abstract constructor type.\n");
            return true;
        }
        if !direct && checker.declarations[required].abstract_start >= 0 { return false; }
        if check_static_assignment(checker, source, path, origin, required + checker.declaration_base, offset, argument) { return true; }
        let ctor, resolved = class_constructor_signature(checker, source, required);
        if !resolved { return false; }
        target = ctor;
        abstract = checker.declarations[required].abstract_start >= 0;
    }
    var detail = Diagnostics {};
    var result = -1;
    var comparison = ClassFieldComparison {};
    if !abstract && checker.declarations[local].abstract_start >= 0 {
        detail.text.append("  Cannot assign an abstract constructor type to a non-abstract constructor type.\n");
    } else if (!query || target.declared) &&
              ((input.visibility == 1 && target.visibility != 1) || (input.visibility == 2 && target.visibility == 0)) {
        detail.text.append("  Cannot assign a '");
        detail.text.append(if input.visibility == 1 { "private" } else { "protected" });
        detail.text.append("' constructor type to a '");
        detail.text.append(if target.visibility == 2 { "protected" } else { "public" });
        detail.text.append("' constructor type.\n");
    } else if !constructor_parameter_difference(checker, source, input, target, expected, query, detail) {
        if checker.declarations[local].generic_count != 0 { return false; }
        let instance, array, _ = assignment_class(checker, source, expected.returns);
        result = if query { checker.declaration_base + required } else { instance };
        if result >= 0 && !array {
            if checker.all_declarations[result].generic_count != 0 { return false; }
            comparison = compare_class_fields(checker, source, origin, result);
            if comparison.count == 0 && comparison.incompatible < 0 && comparison.restriction.supplied < 0 { return false; }
        } else if signature_atom(checker, expected.returns) {
            result = -1;
            let types = annotation_member_type(source, checker.type_members[expected.returns.start].token);
            if types == TYPE_UNKNOWN || types == TYPE_VOID { return false; }
            detail.text.append("  Type '");
            append_token(source, checker.declarations[local].name, detail.text);
            detail.text.append("' is not assignable to type '");
            append_signature_atom(checker, source, expected.returns, detail);
            detail.text.append("'.\n");
        } else {
            result = -1;
            let list = assignment_array_type(checker, source, expected.returns.start, expected.returns.end);
            if !list.array || checker.declarations[local].initializer >= 0 || checker.declarations[local].class_member_count != 0 { return false; }
            let name = checker.declarations[local].name;
            var display = Diagnostics {};
            append_assignment_array(checker, source, display, list);
            append_missing_array_properties(checker, detail, source[name.start..name.end], display.text, list.frozen, true);
        }
    }
    var supplied = Diagnostics {};
    supplied.text.append("typeof ");
    append_token(source, checker.declarations[local].name, supplied.text);
    var wanted = Diagnostics {};
    if query {
        wanted.text.append("typeof ");
        append_token(source, checker.declarations[required].name, wanted.text);
    } else if signature_atom(checker, annotation) {
        append_token(source, checker.type_members[annotation.start].token, wanted.text);
    } else {
        wanted.text.append(if abstract { "abstract new " } else { "new " });
        let _, count = append_simple_signature(checker, source, expected, wanted);
        if count < 0 {
            wanted.text.clear();
            let span = Span { start: expected.parameters.start - 1, end: expected.returns.end };
            if expected.generic_count != 0 || !append_jsx_prop_annotation(checker, source, checker.declarations, span, false, wanted) { return false; }
        }
    }
    report_assignment_difference(checker, source, path, offset, supplied.text, wanted.text, argument);
    if result >= 0 { append_class_field_difference(checker, source, path, comparison, origin, result, true); }
    checker.diagnostics.text.append(detail.text);
    return true;
}

// A class instance inherits Object's Function-valued constructor unless an
// instance member shadows it. Function does not supply a typed call signature.
fn check_instance_constructor_signature(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                                        value: i64, expected: CallableAnnotation, offset: i64) -> bool {
    let expressions = checker.expressions;
    let expression .= expressions[ungroup(expressions, value)];
    if expression.kind == ExpressionKind.Property {
        if !spells(source, expression.token, "constructor") { return false; }
    } else if expression.kind == ExpressionKind.Element {
        let key .= expressions[ungroup(expressions, expression.right)];
        if key.kind != ExpressionKind.Leaf || key.token.kind != TokenKind.String ||
           object_member_name(source, key.token) != "constructor" { return false; }
    } else { return false; }
    let shape = class_receiver_shape(checker, source, expressions, owner, expression.left, true);
    if shape.origin < 0 || shape.static { return false; }
    collect_class_members(checker, shape.origin);
    if !checker.class_members_complete { return false; }
    for member in checker.class_members[checker.class_members_range.start..checker.class_members_range.end] {
        if !member.static_member && member.name == "constructor" { return false; }
    }
    var wanted = Diagnostics {};
    let _, count = append_simple_signature(checker, source, expected, wanted, false, true);
    if count < 0 { return false; }
    var signature = Diagnostics {};
    let _, size = append_simple_signature(checker, source, expected, signature, true, true);
    if size < 0 { return false; }
    report_assignment_difference(checker, source, path, offset, "Function", wanted.text, false);
    checker.diagnostics.text.append("  Type 'Function' provides no match for the signature '");
    checker.diagnostics.text.append(signature.text);
    checker.diagnostics.text.append("'.\n");
    return true;
}

// Function permits calls, but it does not promise a particular call or
// construct signature. The standard object types promise neither.
fn standard_signature_input(checker: Checker&, source: const u8[:], owner: i64, value: i64, input: Span) -> const u8[:] {
    if !signature_atom(checker, input) { return ""; }
    let token = checker.type_members[input.start].token;
    let name = source[token.start..token.end];
    if name != "object" && (!(name == "Object" || name == "Function" || standard_assignment_object(name)) ||
                            !unshadowed_standard_type(checker, source, token)) { return ""; }
    if owner >= 0 && value >= 0 && checker.flow_facts.len > 0 {
        let target = ungroup(checker.expressions, value);
        let slot = discriminant_flow_slot(checker, source, checker.declarations[owner], checker.expressions, target);
        if slot >= 0 {
            var at = flow_at(checker, slot, target).value;
            while at >= 0 {
                let flow .= checker.flow_values[at];
                if flow.kind != FlowValueKind.Narrow { break; }
                if flow.function_guard {
                    return if standard_assignment_object(name) { "" } else { "Function" };
                }
                if flow.structural { return ""; }
                at = flow.left;
            }
        }
    }
    return name;
}

fn record_parameter_bound(checker: Checker&, source: const u8[:], signature: CallableAnnotation,
                          output: i64, input: i64, inferred: const i64[:]) -> i64 {
    let nodes = checker.type_members;
    if nodes[output].base_end == output + 1 { return input; }
    let index = output + 1;
    let constraint = signature_binding(checker, source, signature, index, SignatureScope {});
    if nodes[constraint].kind == TypeSyntaxKind.TypeParameter {
        return inferred[constraint - signature.generics.start];
    }
    let resolved = contextual_type_span(checker, source, index, index + 1);
    if signature_atom(checker, resolved) {
        let token = nodes[resolved.start].token;
        if spells(source, token, "unknown") || spells(source, token, "any") { return input; }
        let primitive = primitive_type(source, token);
        if primitive != TYPE_UNKNOWN {
            if !checker.strict_function_types && (primitive == TYPE_NEVER || (primitive & TYPE_NULLISH) != 0) { return -1; }
            return resolved.start;
        }
        if spells(source, token, "object") || spells(source, token, "symbol") { return resolved.start; }
        if unshadowed_standard_type(checker, source, token) {
            if !checker.strict_null_checks && spells(source, token, "Object") { return input; }
            return resolved.start;
        }
    }
    let token = nodes[index].token;
    let target = type_view_target(checker, source, annotation_scope(checker, token), source[token.start..token.end]);
    if target < 0 { return -1; }
    let declaration .= checker.declarations[target];
    if declaration.class_declaration {
        if !checker.strict_null_checks && declaration.class_member_count == 0 { return -1; }
    } else {
        let shape = declaration_type_shape(nodes, declaration);
        if !declaration.interface_type && (shape.start >= shape.end || nodes[shape.start].kind != TypeSyntaxKind.Object) {
            return -1;
        }
        if !checker.strict_null_checks && shape.start == shape.end { return -1; }
    }
    return index;
}

// Infer a source type parameter once, in source property order. Later occurrences
// must accept the same type even when they belong to another parameter.
fn generic_record_conflict(checker: Checker&, source: const u8[:], signature: CallableAnnotation,
                           expected: CallableAnnotation, detail: Diagnostics&) -> bool {
    let nodes = checker.type_members;
    var inferred: i64[>..<] = [];
    for _ in signature.generics.end - signature.generics.start { inferred.push(-1); }
    var left = signature.parameters.start;
    var right = expected.parameters.start;
    while left < signature.parameters.end && right < expected.parameters.end {
        let a .= nodes[left];
        let b .= nodes[right];
        var mismatch = -1;
        var from = -1;
        var to = -1;
        var at = left + 2;
        while at < a.end {
            let field .= nodes[at];
            let key = object_member_name(source, field.token);
            let first, last = own_property_annotation(checker, source, key, right + 2, b.end);
            if first >= last { return false; }
            let input = signature_binding(checker, source, expected, first, SignatureScope {});
            let output = signature_binding(checker, source, signature, at + 1, SignatureScope {});
            if nodes[input].base_end != input + 1 { return false; }
            let slot = output - signature.generics.start;
            if inferred[slot] < 0 {
                let bound = record_parameter_bound(checker, source, signature, output, input, inferred);
                if bound < 0 { return false; }
                inferred[slot] = bound;
            }
            if input != inferred[slot] && mismatch < 0 {
                mismatch = at;
                from = input;
                to = inferred[slot];
            }
            at = field.end;
        }
        if mismatch >= 0 {
            append_parameter_conflict(source, a.token, b.token, detail);
            detail.text.append("    Type '");
            if !append_generic_record(checker, source, expected, right, detail) { return false; }
            detail.text.append("' is not assignable to type '");
            if !append_generic_record(checker, source, signature, left, detail, inferred) { return false; }
            detail.text.append("'.\n      Types of property '");
            append_token(source, nodes[mismatch].token, detail.text);
            detail.text.append("' are incompatible.\n");
            if nodes[to].kind == TypeSyntaxKind.TypeParameter {
                variable_mismatch(source, nodes[from].token, nodes[to].token, false, false, "        ", detail);
            } else {
                detail.text.append("        Type '");
                append_token(source, nodes[from].token, detail.text);
                detail.text.append("' is not assignable to type '");
                append_token(source, nodes[to].token, detail.text);
                detail.text.append("'.\n");
            }
            return true;
        }
        left = a.end;
        right = b.end;
    }
    return false;
}

fn callback_parameter_types(checker: Checker&, source: const u8[:], first: i64, end: i64) -> u8 {
    var types = TYPE_UNKNOWN;
    for index in first..end {
        let part .= checker.type_members[index];
        let kind = primitive_type(source, part.token);
        if part.kind != TypeSyntaxKind.Name || part.end != index + 1 || part.keyof || part.intersection ||
           kind == TYPE_UNKNOWN { return TYPE_UNKNOWN; }
        types |= kind;
    }
    return types;
}

fn minimum_callback_arguments(checker: Checker&, source: const u8[:], declaration: const Declaration&) -> i64 {
    var minimum = declaration.minimum_arguments;
    // Trailing parameters accepting void can be omitted by the caller.
    while minimum > 0 {
        let parameter .= checker.parameters[declaration.parameter_start + minimum - 1];
        let span = contextual_type_span(checker, source, parameter.type_start, parameter.type_end);
        if (callback_parameter_types(checker, source, span.start, span.end) & TYPE_VOID) == 0 { break; }
        minimum -= 1;
    }
    return minimum;
}

// For a concise arrow the diagnostic can point at the returned function
// when it also fails to match the contextual callback signature directly.
fn check_returned_callback_argument(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                                    value: i64, expected: CallableAnnotation, offset: i64) -> bool {
    if owner < 0 || value < 0 || expected.generic_count != 0 || !signature_atom(checker, expected.returns) { return false; }
    let target = primitive_type(source, checker.type_members[expected.returns.start].token);
    if target != TYPE_STRING && target != TYPE_NUMBER && target != TYPE_BOOLEAN && target != TYPE_BIGINT { return false; }
    let expressions = checker.expressions;
    let input = ungroup(expressions, value);
    let direct = expressions[input].kind == ExpressionKind.Arrow;
    let arrow = if direct { input } else {
        prior_variable_initializer(checker, source, expressions, owner, input, expressions[input].token.start, false)
    };
    if arrow < 0 { return false; }
    let wrapper .= expressions[arrow];
    if wrapper.kind != ExpressionKind.Arrow || wrapper.right >= 0 || wrapper.async_function || wrapper.generator ||
       wrapper.generic_start < wrapper.generic_end || wrapper.type_start < wrapper.type_end { return false; }
    let returned = sole_return_expression(checker, wrapper);
    if returned < 0 { return false; }
    var index = ungroup(expressions, returned);
    if expressions[index].kind == ExpressionKind.Leaf {
        let first, last, _ = expression_annotation(checker, source, checker.declarations, expressions, owner, index);
        if first < last { return false; }
        index = prior_variable_initializer(checker, source, expressions, owner, index, expressions[index].token.start, false);
        if index < 0 { return false; }
    }
    let inner .= expressions[index];
    if inner.kind != ExpressionKind.Arrow || inner.generator || inner.async_function { return false; }
    var supplied = Diagnostics {};
    var result = FunctionResultDisplay {};
    if !append_function_value(checker, source, owner, index, supplied, result) { return false; }
    if direct && wrapper.body < 0 {
        if inner.type_start + 1 == inner.type_end {
            result.primitive = annotation_member_type(source, checker.type_members[inner.type_start].token);
        }
        if result.primitive == TYPE_UNKNOWN { return false; }
        var matches = result.primitive == target || result.primitive == TYPE_NEVER;
        var formal = inner.right;
        var context = expected.parameters.start;
        while matches && formal >= 0 {
            let item .= expressions[formal];
            if context >= expected.parameters.end { matches = false; break; }
            let parameter .= checker.type_members[context];
            if parameter.rest || parameter.optional || parameter.end != context + 2 || item.left + 1 != item.alternate { return false; }
            let a = primitive_type(source, checker.type_members[item.left].token);
            let b = primitive_type(source, checker.type_members[context + 1].token);
            if a == TYPE_UNKNOWN || b == TYPE_UNKNOWN { return false; }
            matches = a == b;
            context = parameter.end;
            formal = item.right;
        }
        if !matches {
            report_assignment_difference(checker, source, path, expression_start(expressions, returned),
                                         supplied.text, primitive_name(target), false);
            return true;
        }
    }
    var wanted = Diagnostics {};
    let _, count = append_simple_signature(checker, source, expected, wanted, false, true);
    if count < 0 { return false; }
    var actual = Diagnostics {};
    actual.text.append("() => ");
    actual.text.append(supplied.text);
    report_assignment_difference(checker, source, path, offset, actual.text, wanted.text, true);
    checker.diagnostics.text.append("  Type '");
    checker.diagnostics.text.append(supplied.text);
    checker.diagnostics.text.append("' is not assignable to type '");
    checker.diagnostics.text.append(primitive_name(target));
    checker.diagnostics.text.append("'.\n");
    return true;
}

fn callback_returns_undefined(checker: Checker&, source: const u8[:], callback: const CallableAnnotation&) -> bool {
    return callback.generic_count == 0 && signature_atom(checker, callback.returns) &&
           primitive_type(source, checker.type_members[callback.returns.start].token) == TYPE_UNDEFINED;
}

// A separately declared callback already has a return type. Passing it by
// name does not give its body the receiving signature's contextual type.
fn check_named_void_callback(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                            index: i64, fn_index: i64, expected: CallableAnnotation, offset: i64,
                            argument: bool) -> bool {
    let expressions = checker.expressions;
    let token = expressions[index].token;
    var value = index;
    var annotation = Span { start: 0, end: 0 };
    if fn_index >= 0 {
        let declaration .= checker.declarations[fn_index];
        if declaration.generic_count != 0 || declaration.parameter_start != declaration.parameter_end ||
           lexical_namespace_member(checker, source, source[token.start..token.end], false) >= 0 { return false; }
        annotation = Span { start: declaration.type_start, end: declaration.type_end };
    } else {
        value = prior_const_initializer(checker, source, expressions, owner, index, token.start);
        if value < 0 { return false; }
        let arrow .= expressions[value];
        if arrow.kind != ExpressionKind.Arrow || arrow.right >= 0 || arrow.async_function { return false; }
        annotation = Span { start: arrow.type_start, end: arrow.type_end };
    }
    var supplied = Diagnostics {};
    var result = FunctionResultDisplay {};
    if !append_function_value(checker, source, owner, value, supplied, result) { return false; }
    if annotation.start < annotation.end {
        if !signature_atom(checker, annotation) ||
           primitive_type(source, checker.type_members[annotation.start].token) != TYPE_VOID { return false; }
    } else if result.primitive != TYPE_VOID { return false; }
    var wanted = Diagnostics {};
    let _, count = append_simple_signature(checker, source, expected, wanted, false, true);
    if count != 0 { return false; }
    report_assignment_difference(checker, source, path, offset, supplied.text, wanted.text, argument);
    append_assignment_detail(checker.diagnostics, "void", "undefined");
    return true;
}

fn check_named_callback(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                        value: i64, initializer: i64, expected: CallableAnnotation, offset: i64,
                        argument: bool) -> bool {
    if expected.generic_count != 0 { return false; }
    let expressions = checker.expressions;
    let index = ungroup(expressions, value);
    let fn_index = result_function_target(checker, source, expressions, owner, index);
    if expected.parameters.start == expected.parameters.end && callback_returns_undefined(checker, source, expected) &&
       check_named_void_callback(checker, source, path, owner, index, fn_index, expected, offset, argument) { return true; }
    var minimum = 0;
    var arrow = -1;
    if fn_index >= 0 {
        let declaration .= checker.declarations[fn_index];
        if declaration.generic_count != 0 || checker.values[fn_index].first_overload >= 0 ||
           declaration.parameter_start >= declaration.parameter_end ||
           spells(source, checker.parameters[declaration.parameter_start].name, "this") { return false; }
        minimum = minimum_callback_arguments(checker, source, declaration);
    } else if initializer >= 0 {
        arrow = ungroup(expressions, initializer);
        if expressions[arrow].kind != ExpressionKind.Arrow { return false; }
        let signature = arrow_call_signature(checker, source, checker.declarations, expressions, expressions[arrow]);
        if !signature.known || signature.type_count != 0 { return false; }
        var next = expressions[arrow].right;
        var position = 0;
        while next >= 0 && position < signature.minimum {
            let item .= expressions[next];
            position += 1;
            let span = contextual_type_span(checker, source, item.left, item.alternate);
            if (callback_parameter_types(checker, source, span.start, span.end) & TYPE_VOID) == 0 { minimum = position; }
            next = item.right;
        }
    } else { return false; }
    if minimum == 0 { return false; }
    var wanted = Diagnostics {};
    let _, count = append_simple_signature(checker, source, expected, wanted, false, true);
    var detail = Diagnostics {};
    if count < 0 || !signature_count_difference(checker, expected, minimum, count, detail) { return false; }
    var supplied = Diagnostics {};
    if arrow >= 0 {
        if !append_function_value(checker, source, owner, arrow, supplied) { return false; }
    } else if !append_local_function_signature(checker, source, checker.declarations[fn_index], false, supplied, true) {
        return false;
    }
    report_assignment_difference(checker, source, path, offset, supplied.text, wanted.text, argument);
    checker.diagnostics.text.append(detail.text);
    return true;
}

// A generic callback must accept every call in the target overload set. Its
// own type parameters provide no concrete candidate for an outer parameter.
fn check_overloaded_callback_count(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                                   target: Span, generics: Span, input: i64, offset: i64) -> bool {
    let nodes = checker.type_members;
    let first = target.start + 1;
    if first >= target.end || nodes[target.start].kind != TypeSyntaxKind.Object ||
       nodes[target.start].base_end != target.end || nodes[first].end >= target.end ||
       nodes[first].kind != TypeSyntaxKind.Function { return false; }
    let expressions = checker.expressions;
    let index = ungroup(expressions, input);
    let node .= expressions[index];
    var annotation = Span { start: 0, end: 0 };
    if node.kind == ExpressionKind.Leaf {
        let start, end, _ = expression_annotation(checker, source, checker.declarations, expressions, owner, index);
        if start >= end || nodes[start].kind == TypeSyntaxKind.Name { return false; }
        annotation = Span { start: start, end: end };
    }
    var supplied = Diagnostics {};
    var minimum = 0;
    var construct = false;
    if node.kind == ExpressionKind.Arrow {
        let params = Span { start: node.generic_start, end: node.generic_end };
        var at = node.right;
        while at >= 0 {
            let param .= expressions[at];
            if type_parameter_index(source, nodes, params, Span { start: param.left, end: param.alternate }) < 0 { return false; }
            minimum += 1;
            at = param.right;
        }
        if !append_function_value(checker, source, owner, index, supplied, null, true) { return false; }
    } else if node.kind == ExpressionKind.Leaf {
        let signature, creates, abstract_source = assignment_signature(checker, source, annotation);
        if abstract_source || signature.generic_count == 0 { return false; }
        construct = creates;
        if construct { supplied.text.append("new "); }
        var at = signature.parameters.start;
        while at < signature.parameters.end {
            let param .= nodes[at];
            if type_parameter_index(source, nodes, signature.generics, Span { start: at + 1, end: param.end }) < 0 { return false; }
            at = param.end;
        }
        let required, _ = append_simple_signature(checker, source, signature, supplied);
        minimum = required;
    } else { return false; }
    if minimum <= 0 { return false; }
    var wanted = Diagnostics {};
    var detail = Diagnostics {};
    wanted.text.append("{ ");
    var at = first;
    while at < target.end {
        let member .= nodes[at];
        if member.kind != TypeSyntaxKind.Function || member.end <= at || member.end > target.end { return false; }
        let expected, creates, _ = assignment_signature(checker, source, Span { start: at, end: member.end });
        if creates != construct || expected.returns.start >= expected.returns.end ||
           type_parameter_index(source, nodes, generics, expected.returns) >= 0 { return false; }
        if construct { wanted.text.append("new "); }
        let _, count = append_simple_signature(checker, source, expected, wanted, true, false, SignatureScope { uninferred: generics });
        if count < 0 { return false; }
        if detail.text.len == 0 { signature_count_difference(checker, expected, minimum, count, detail); }
        wanted.text.append("; ");
        at = member.end;
    }
    if detail.text.len == 0 { return false; }
    wanted.text.push('}');
    report_assignment_difference(checker, source, path, offset, supplied.text, wanted.text, true);
    checker.diagnostics.text.append(detail.text);
    return true;
}

// A class-valued default infers from the constructor's instance type.
// A static member with the same name cannot supply the type argument.
fn default_class_result(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                        call: const Expression&, report: bool) -> u8, bool {
    let expressions = checker.expressions;
    if owner < 0 || call.construct || call.optional || call.type_arguments != 0 || call.spread_arguments ||
       call.alternate > 1 || checker.local_classes.len == 0 { return TYPE_UNKNOWN, false; }
    let target = result_function_target(checker, source, expressions, owner, call.left);
    if target < 0 || checker.values[target].first_overload >= 0 { return TYPE_UNKNOWN, false; }
    let fn_decl .= checker.declarations[target];
    if fn_decl.generic_start + 1 != fn_decl.generic_end || fn_decl.parameter_start + 1 != fn_decl.parameter_end ||
       fn_decl.async_function || fn_decl.generator || fn_decl.type_start + 1 != fn_decl.type_end {
        return TYPE_UNKNOWN, false;
    }
    let param .= checker.parameters[fn_decl.parameter_start];
    if param.default_value < 0 || param.type_start != param.type_end || param.rest || param.binding >= 0 {
        return TYPE_UNKNOWN, false;
    }
    let initial .= expressions[ungroup(expressions, param.default_value)];
    if initial.kind != ExpressionKind.Class { return TYPE_UNKNOWN, false; }
    let expected .= checker.local_classes[initial.alternate];
    if expected.initializer >= 0 || expected.generic_count != 0 || expected.class_member_count != 1 { return TYPE_UNKNOWN, false; }
    let field .= checker.local_classes[initial.alternate + 1];
    let nodes = checker.type_members;
    let generic = object_member_name(source, nodes[fn_decl.generic_start].token);
    if field.static_member || field.computed_key >= 0 || field.function_declaration ||
       field.name.kind != TokenKind.Identifier || scan_spells(source, field.name.end, "?") ||
       field.type_start + 1 != field.type_end || !spells(source, nodes[field.type_start].token, generic) ||
       !spells(source, nodes[fn_decl.type_start].token, generic) { return TYPE_UNKNOWN, false; }
    if call.right < 0 { return TYPE_UNKNOWN, true; }
    let index = ungroup(expressions, expressions[call.right].left);
    let arg .= expressions[index];
    if undefined_guard(checker, source, checker.declarations[owner], expressions, index) {
        return TYPE_UNKNOWN, true;
    }
    if arg.kind != ExpressionKind.Class { return TYPE_UNKNOWN, false; }
    let supplied .= checker.local_classes[arg.alternate];
    if supplied.initializer >= 0 || supplied.generic_count != 0 { return TYPE_UNKNOWN, false; }
    let key = object_member_name(source, field.name);
    for &member in local_class_members(checker, arg.alternate) {
        if member.computed_key >= 0 || is_constructor(source, member) { return TYPE_UNKNOWN, false; }
        if member.static_member || object_member_name(source, member.name) != key { continue; }
        if member.function_declaration || scan_spells(source, member.name.end, "?") { return TYPE_UNKNOWN, false; }
        if member.type_start < member.type_end {
            return ambient_primitive_type(source, nodes, member.type_start, member.type_end), false;
        }
        if member.initializer < 0 { return TYPE_UNKNOWN, false; }
        let literal = literal_assignment_field(checker, source, member.initializer);
        return if literal.array { TYPE_UNKNOWN } else { literal.types }, false;
    }
    if report {
        let from = if supplied.anonymous { "(Anonymous class)" } else { object_member_name(source, supplied.name) };
        let to = if expected.anonymous { "(Anonymous class)" } else { object_member_name(source, expected.name) };
        var actual = Diagnostics {};
        actual.text.append("typeof ");
        actual.text.append(from);
        var wanted = Diagnostics {};
        wanted.text.append("typeof ");
        wanted.text.append(to);
        let offset = if supplied.anonymous { arg.token.start } else { supplied.name.start };
        report_assignment_difference(checker, source, path, offset, actual.text, wanted.text, true);
        var qualified = Diagnostics {};
        append_token(source, fn_decl.name, qualified.text);
        qualified.text.push('.');
        qualified.text.append(to);
        let missing: Span[1] = [Span { start: field.name.start, end: field.name.end }];
        report_missing_required_properties(checker.diagnostics, path, checker.position, from, qualified.text,
                                           source, missing[..], 0, true);
    }
    return TYPE_UNKNOWN, true;
}

// A class expression lives in local_classes, even when assigned to a
// top-level variable. Compare its instance members to the construct result.
fn check_class_expression_result(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                                target: Span, value: i64, expected: CallableAnnotation, abstract: bool,
                                offset: i64, argument: bool, union_label: const u8[:] = "",
                                weak_alternative: bool = false) -> bool {
    let node .= checker.expressions[ungroup(checker.expressions, value)];
    if node.kind != ExpressionKind.Class || expected.generic_count != 0 ||
       (union_label.len == 0 && !signature_atom(checker, expected.returns)) { return false; }
    let parent .= checker.local_classes[node.alternate];
    if parent.initializer >= 0 || parent.generic_count != 0 { return false; }
    let first, last = object_member_span(checker, source, checker.declarations, expected.returns.start, expected.returns.end);
    if first >= last { return false; }
    let members = local_class_members(checker, node.alternate);
    var instance_members = false;
    for &member in members {
        if is_constructor(source, member) || member.computed_key >= 0 { return false; }
        if !member.static_member { instance_members = true; }
    }
    var missing: Span[5] = default<Span[5]>();
    var total = 0;
    var next = first;
    while next < last {
        let index = next;
        let field .= checker.type_members[index];
        next = field.end;
        if field.kind != TypeSyntaxKind.ObjectProperty || field.token.kind != TokenKind.Identifier { return false; }
        let name = object_member_name(source, field.token);
        if field.optional || object_prototype_property(name) { continue; }
        let prior, _ = own_property_annotation(checker, source, name, first, index);
        var found = prior > 0;
        for &member in members {
            if !member.static_member && object_member_name(source, member.name) == name { found = true; break; }
        }
        if found { continue; }
        if total < missing.len {
            missing[total] = Span { start: field.token.start, end: field.token.end };
        }
        total += 1;
    }
    if total == 0 { return false; }
    var name = static_constructor_name(checker, source, owner, parent);
    if parent.anonymous {
        if checker.expressions[value].kind != ExpressionKind.Class { name = "(Anonymous class)"; }
        else if !argument && offset < node.token.start {
            let binding = scan(source, offset);
            let op = scan(source, binding.end);
            if binding.kind == TokenKind.Identifier && spells(source, op, "=") && scan(source, op.end).start == node.token.start {
                name = source[binding.start..binding.end];
            }
        }
    }
    var supplied = Diagnostics {};
    supplied.text.append("typeof ");
    supplied.text.append(name);
    var wanted = Diagnostics {};
    if !append_signature_atom(checker, source, target, wanted) {
        wanted.text.append(if abstract { "abstract new " } else { "new " });
        let _, count = append_simple_signature(checker, source, expected, wanted);
        if count < 0 { return false; }
    }
    // With a weak alternative, TypeScript points at the class expression
    // when the instance has no members to compare.
    let at_class = argument || (weak_alternative && !instance_members);
    let position = if !at_class { offset } else if parent.anonymous { node.token.start } else { parent.name.start };
    var result = Diagnostics {};
    if !append_callable_payload(checker, source, expected.returns, result) { return false; }
    if union_label.len > 0 {
        report_assignment_difference(checker, source, path, position, supplied.text, union_label, argument);
        append_assignment_detail(checker.diagnostics, supplied.text, wanted.text);
        checker.diagnostics.text.append("  ");
    } else {
        report_assignment_difference(checker, source, path, position, supplied.text, wanted.text, argument);
    }
    let shown = if total > 5 { 4 } else { total };
    report_missing_required_properties(checker.diagnostics, path, checker.position, name, result.text,
                                       source, missing[..shown], total - shown, true);
    return true;
}

// Collect the contextual return types, keeping the first incompatible
// signature for the explanation when the whole callback is rejected.
fn callback_object_results(checker: Checker&, source: const u8[:], fields: Span, actual: u8) -> u8, u8 {
    let nodes = checker.type_members;
    var at = fields.start;
    var results = TYPE_UNKNOWN;
    var rejected = TYPE_UNKNOWN;
    while at < fields.end {
        let member .= nodes[at];
        if member.kind != TypeSyntaxKind.Function || member.end <= at || member.end > fields.end ||
           spells(source, member.token, "new") { return TYPE_UNKNOWN, TYPE_UNKNOWN; }
        let signature = callable_annotation(checker, source, at, member.end);
        if !signature_atom(checker, signature.returns) { return TYPE_UNKNOWN, TYPE_UNKNOWN; }
        let kind = primitive_type(source, nodes[signature.returns.start].token);
        if kind == TYPE_UNKNOWN || kind == TYPE_NEVER { return TYPE_UNKNOWN, TYPE_UNKNOWN; }
        results |= kind;
        if rejected == TYPE_UNKNOWN && kind != TYPE_VOID && !assignable(actual, kind, checker.strict_null_checks) {
            rejected = kind;
        }
        at = member.end;
    }
    return results, rejected;
}

// When the callback's inferred result fails, explain the comparison from
// the property through the array and record to the incompatible field.
// Explicit return annotations instead check the returned value directly.
fn report_callback_record_return(checker: Checker&, source: const u8[:], path: const u8[:],
                                  field: const Expression&, target: Span, actual: u8) -> bool {
    if checker.arrow_scopes.len == 0 || field.right >= 0 || field.alternate >= 0 || field.left < 0 ||
       !signature_atom(checker, target) || actual == TYPE_UNKNOWN || (actual & (actual - 1)) != 0 { return false; }
    let scope .= checker.arrow_scopes[checker.arrow_scopes.len - 1];
    if scope.property_offset < 0 || scope.contextual_start < 1 { return false; }
    let expressions = checker.expressions;
    let nodes = checker.type_members;
    let arrow .= expressions[scope.expression];
    if arrow.async_function || arrow.generator || arrow.type_start != arrow.type_end ||
       arrow.generic_start != arrow.generic_end { return false; }
    let start = scope.contextual_start - 1;
    if nodes[start].kind != TypeSyntaxKind.Function || (arrow.body < 0 && (start == 0 || !nodes[start - 1].optional)) {
        return false;
    }
    let signature = callable_annotation(checker, source, start, nodes[start].end);
    let result = signature.returns;
    if result.start + 2 != result.end || nodes[result.start].kind != TypeSyntaxKind.Name ||
       nodes[result.start + 1].kind != TypeSyntaxKind.ArraySuffix { return false; }
    let returned = sole_return_expression(checker, arrow);
    if returned < 0 { return false; }
    let array .= expressions[ungroup(expressions, returned)];
    if array.kind != ExpressionKind.Array || array.left < 0 { return false; }
    let element .= expressions[array.left];
    if element.right >= 0 || element.left < 0 || spells(source, element.token, "...") { return false; }
    let record .= expressions[ungroup(expressions, element.left)];
    if record.kind != ExpressionKind.Object || record.left < 0 || expressions[record.left].left != field.left { return false; }
    let indexed = target.start >= 2 && nodes[target.start - 2].kind == TypeSyntaxKind.IndexSignature &&
                  nodes[target.start - 2].base_end == target.start;
    if !indexed && (target.start < 1 || nodes[target.start - 1].kind != TypeSyntaxKind.ObjectProperty ||
       nodes[target.start - 1].optional) { return false; }
    var left = Diagnostics {};
    var right = Diagnostics {};
    left.text.push('(');
    right.text.push('(');
    var next = arrow.right;
    var at = signature.parameters.start;
    while at < signature.parameters.end {
        let formal .= nodes[at];
        if formal.optional || formal.rest || formal.end != at + 2 ||
           primitive_type(source, nodes[at + 1].token) == TYPE_UNKNOWN { return false; }
        if at != signature.parameters.start { right.text.append(", "); }
        append_token(source, formal.token, right.text);
        right.text.append(": ");
        append_token(source, nodes[at + 1].token, right.text);
        if next >= 0 {
            let param .= expressions[next];
            if param.optional || param.rest || param.binding >= 0 || param.default_value >= 0 ||
               (param.left < param.alternate && (param.left + 1 != param.alternate ||
                !spells(source, nodes[param.left].token, object_member_name(source, nodes[at + 1].token)))) { return false; }
            if next != arrow.right { left.text.append(", "); }
            append_token(source, param.token, left.text);
            left.text.append(": ");
            append_token(source, nodes[at + 1].token, left.text);
            next = param.right;
        }
        at = formal.end;
    }
    if next >= 0 { return false; }
    left.text.append(") => ");
    right.text.append(") => ");
    let from = left.text.len;
    let to = right.text.len;
    left.text.append("{ ");
    if !append_index_property_name(source, field.token, left) { return false; }
    left.text.append(": ");
    append_type(left, actual);
    left.text.append("; }[]");
    append_token(source, nodes[result.start].token, right.text);
    right.text.append("[]");
    report_assignment_difference(checker, source, path, scope.property_offset, left.text, right.text, false);
    let message = checker.diagnostics;
    message.text.append("  Type '");
    message.text.append(left.text[from..]);
    message.text.append("' is not assignable to type '");
    message.text.append(right.text[to..]);
    message.text.append("'.\n    Type '");
    message.text.append(left.text[from..left.text.len - 2]);
    message.text.append("' is not assignable to type '");
    append_token(source, nodes[result.start].token, message.text);
    message.text.append("'.\n      ");
    if indexed {
        message.text.append("Property '");
        append_token(source, field.token, message.text);
        message.text.append("' is incompatible with index signature.");
    } else {
        message.text.append("Types of property '");
        message.text.append(object_member_name(source, field.token));
        message.text.append("' are incompatible.");
    }
    message.text.append("\n        Type '");
    append_type(message, actual);
    message.text.append("' is not assignable to type '");
    append_token(source, nodes[target.start].token, message.text);
    message.text.append("'.\n");
    return true;
}

fn check_callback_array_results(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                                target: Span, value: i64) -> bool {
    let nodes = checker.type_members;
    let shape .= nodes[target.start];
    if shape.end != target.end || shape.base_end + 1 != target.end ||
       nodes[shape.base_end].kind != TypeSyntaxKind.ArraySuffix { return false; }
    let expressions = checker.expressions;
    let array .= expressions[ungroup(expressions, value)];
    if array.kind != ExpressionKind.Array { return false; }
    let fields = Span { start: target.start + 1, end: shape.base_end };
    var failed = false;
    var next = array.left;
    while next >= 0 {
        let item .= expressions[next];
        next = item.right;
        if item.left < 0 || spells(source, item.token, "...") { continue; }
        let index = ungroup(expressions, item.left);
        let arrow .= expressions[index];
        if arrow.kind != ExpressionKind.Arrow || arrow.right >= 0 || arrow.async_function || arrow.generator ||
           arrow.generic_start < arrow.generic_end { continue; }
        var actual = TYPE_UNKNOWN;
        if arrow.type_start < arrow.type_end {
            if !signature_atom(checker, Span { start: arrow.type_start, end: arrow.type_end }) { continue; }
            actual = primitive_type(source, nodes[arrow.type_start].token);
        } else if index < checker.arrow_return_types.len { actual = checker.arrow_return_types[index].types; }
        if actual == TYPE_UNKNOWN || actual == TYPE_NEVER || (actual & (actual - 1)) != 0 { continue; }
        let results, rejected = callback_object_results(checker, source, fields, actual);
        if rejected == TYPE_UNKNOWN { continue; }
        // A concise body can be diagnosed directly when it fails every
        // contextual return type. Otherwise show the complete function.
        if arrow.body < 0 && arrow.type_start == arrow.type_end && !assignable(actual, results, checker.strict_null_checks) {
            seek_diagnostic(checker, source, expression_start(expressions, arrow.left));
            report_type_mismatch(checker.diagnostics, path, checker.position, actual, results);
            checker.failed = true;
        } else {
            var wanted = Diagnostics {};
            if !append_jsx_object_annotation(checker, source, checker.declarations, fields, wanted, 8, true) { continue; }
            var supplied = Diagnostics {};
            supplied.text.append("() => ");
            append_type(supplied, actual);
            report_assignment_difference(checker, source, path, expression_start(expressions, index), supplied.text, wanted.text, false);
            let message = checker.diagnostics;
            message.text.append("  Type '");
            append_type(message, actual);
            message.text.append("' is not assignable to type '");
            append_type(message, rejected);
            message.text.append("'.\n");
        }
        failed = true;
    }
    return failed;
}

fn check_callable_parameter_write(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                                   expected: CallableAnnotation, value: i64, offset: i64) -> bool {
    let nodes = checker.type_members;
    let at = expected.parameters.start;
    if expected.generic_count != 0 || at + 1 >= expected.parameters.end || nodes[at].end != expected.parameters.end ||
       nodes[at].rest || nodes[at].optional || spells(source, nodes[at].token, "this") ||
       nodes[at + 1].kind != TypeSyntaxKind.Object || nodes[at + 1].base_end != expected.parameters.end ||
       !signature_atom(checker, expected.returns) { return false; }
    let expressions = checker.expressions;
    let arrow .= expressions[ungroup(expressions, value)];
    var input = arrow.right;
    if input >= 0 && spells(source, expressions[input].token, "this") { input = expressions[input].right; }
    if input < 0 || arrow.async_function || arrow.generator { return false; }
    let parameter .= expressions[input];
    if parameter.right >= 0 || !signature_atom(checker, Span { start: parameter.left, end: parameter.alternate }) { return false; }
    let kind = primitive_type(source, nodes[parameter.left].token);
    if kind != TYPE_STRING && kind != TYPE_NUMBER && kind != TYPE_BOOLEAN { return false; }
    let fields = Span { start: at + 2, end: expected.parameters.end };
    let results, _ = callback_object_results(checker, source, fields, kind);
    if results == TYPE_UNKNOWN { return false; }
    var callable = Diagnostics {};
    var supplied = Diagnostics {};
    if !append_jsx_object_annotation(checker, source, checker.declarations, fields, callable, 8, true) ||
       !append_function_value(checker, source, owner, value, supplied) { return false; }
    var wanted = Diagnostics {};
    wanted.text.push('(');
    append_token(source, nodes[at].token, wanted.text);
    wanted.text.append(": ");
    wanted.text.append(callable.text);
    wanted.text.append(") => ");
    append_token(source, nodes[expected.returns.start].token, wanted.text);
    report_assignment_difference(checker, source, path, offset, supplied.text, wanted.text, false);
    let message = checker.diagnostics;
    append_parameter_conflict(source, parameter.token, nodes[at].token, message);
    message.text.append("    Type '");
    message.text.append(callable.text);
    message.text.append("' is not assignable to type '");
    append_type(message, kind);
    message.text.append("'.\n");
    return true;
}

fn parameter_array_depth(checker: Checker&, source: const u8[:], index: i64, name: const u8[:]) -> i64 {
    let nodes = checker.type_members;
    let param .= nodes[index];
    if param.optional || param.initialized || param.end <= index + 1 || spells(source, param.token, "this") { return -1; }
    let base .= nodes[index + 1];
    if base.kind != TypeSyntaxKind.Name || base.keyof || base.readonly_start >= 0 ||
       base.base_end != index + 2 || base.end != param.end || !spells(source, base.token, name) { return -1; }
    for at in index + 2..param.end {
        if nodes[at].kind != TypeSyntaxKind.ArraySuffix { return -1; }
    }
    return param.end - index - 2;
}

struct ConditionalField { types: u8, optional: bool, readonly: bool }

// For a deferred T extends { ... } test, the record must be identical after
// renaming T. Optionality and readonly are part of that identity. The order
// of the properties and of the primitive union members is immaterial.
fn conditional_record_test(checker: Checker&, source: const u8[:], signature: CallableAnnotation,
                           fields: HashTable<const u8[:], ConditionalField>&, display: Diagnostics&) -> bool {
    let nodes = checker.type_members;
    let start = signature.returns.start;
    let end = signature.returns.end;
    if signature.generics.start + 1 != signature.generics.end ||
       signature.parameters.start != signature.parameters.end || start + 5 > end ||
       !signature_atom(checker, Span { start: start, end: start + 1 }) ||
       !spells(source, nodes[start].token, object_member_name(source, nodes[signature.generics.start].token)) {
        return false;
    }
    let test .= nodes[start + 1];
    let record .= nodes[start + 2];
    if test.kind != TypeSyntaxKind.Conditional || test.end != end || test.base_end != end - 2 ||
       test.arguments != end - 1 || record.kind != TypeSyntaxKind.Object ||
       record.base_end != test.base_end || record.keyof ||
       !signature_atom(checker, Span { start: end - 2, end: end - 1 }) ||
       !signature_atom(checker, Span { start: end - 1, end: end }) { return false; }
    display.text.append(" extends {");
    var index = start + 3;
    while index < test.base_end {
        let field .= nodes[index];
        if field.kind != TypeSyntaxKind.ObjectProperty || field.end > test.base_end ||
           field.end <= index + 1 || field.token.kind != TokenKind.Identifier || field.token.escaped { return false; }
        let name = object_member_name(source, field.token);
        if contains(fields, name) { return false; }
        var types = TYPE_UNKNOWN;
        for i in index + 1..field.end {
            if nodes[i].intersection || !signature_atom(checker, Span { start: i, end: i + 1 }) { return false; }
            let primitive = primitive_type(source, nodes[i].token);
            if primitive == TYPE_UNKNOWN || primitive == TYPE_NEVER || primitive == TYPE_VOID { return false; }
            types |= primitive;
        }
        if field.optional && !checker.exact_optional_property_types { types |= TYPE_UNDEFINED; }
        insert(fields, name, ConditionalField { types: types, optional: field.optional, readonly: field.readonly_property });
        display.text.append(if field.readonly_property { " readonly " } else { " " });
        display.text.append(name);
        display.text.append(if field.optional { "?: " } else { ": " });
        append_type(display, types);
        display.text.push(';');
        index = field.end;
    }
    display.text.append(if fields.count > 0 { " } ? " } else { "} ? " });
    if !append_assignment_literal(source, nodes[end - 2].token, display) { return false; }
    display.text.append(" : ");
    return append_assignment_literal(source, nodes[end - 1].token, display);
}

// Recognize a single parameter constrained by repeated applications of the
// same interface. Each layer must expose its argument in a covariant field.
fn signature_wrapper_depth(checker: Checker&, source: const u8[:], signature: CallableAnnotation,
                           wrapper: const u8[:]) -> i64 {
    let nodes = checker.type_members;
    let first = signature.parameters.start;
    let last = signature.parameters.end;
    if first + 2 != last || nodes[first].end != last || nodes[first].rest || nodes[first].optional ||
       nodes[first].token.kind != TokenKind.Identifier || spells(source, nodes[first].token, "this") ||
       type_parameter_index(source, nodes, signature.generics, Span { start: first + 1, end: last }) != 0 ||
       !signature_atom(checker, signature.returns) || !spells(source, nodes[signature.returns.start].token, "void") { return 0; }
    let bound = parameter_constraint(checker, signature.generics.start);
    if bound.end != signature.generics.end || bound.start + 1 >= bound.end { return 0; }
    for i in bound.start..bound.end - 1 {
        let item .= nodes[i];
        if item.kind != TypeSyntaxKind.Generic || item.arguments != 1 || item.keyof ||
           item.base_end != bound.end || item.end != bound.end || !spells(source, item.token, wrapper) { return 0; }
    }
    let leaf = Span { start: bound.end - 1, end: bound.end };
    if type_parameter_index(source, nodes, signature.generics, leaf) != 0 { return 0; }
    return bound.end - bound.start - 1;
}

fn covariant_wrapper_fields(checker: Checker&, source: const u8[:], owner: i64, wrapper: const u8[:]) -> bool {
    let target = type_view_target(checker, source, owner, wrapper);
    if target < 0 || multiple_named_interfaces(checker, wrapper) { return false; }
    let declaration .= checker.declarations[target];
    if !declaration.interface_type || declaration.generic_count != 1 { return false; }
    let nodes = checker.type_members;
    let parameter = object_member_name(source, nodes[declaration.generic_start].token);
    let fields = declaration_type_shape(nodes, declaration);
    var found = false;
    var i = fields.start;
    while i < fields.end {
        let field .= nodes[i];
        if field.kind != TypeSyntaxKind.ObjectProperty || i + 1 >= field.end || field.object_accessor != 0 { return false; }
        let annotation .= nodes[i + 1];
        if annotation.kind != TypeSyntaxKind.Name || annotation.keyof || annotation.end != field.end ||
           (field.end != i + 2 && (field.end != i + 3 || nodes[i + 2].kind != TypeSyntaxKind.ArraySuffix)) { return false; }
        if spells(source, annotation.token, parameter) { found = true; }
        else if primitive_type(source, annotation.token) == TYPE_UNKNOWN { return false; }
        i = field.end;
    }
    return found;
}

fn append_wrapper_layers(display: Diagnostics&, wrapper: const u8[:], name: const u8[:], depth: i64) {
    for _ in depth {
        display.text.append(wrapper);
        display.text.push('<');
    }
    display.text.append(name);
    for _ in depth { display.text.push('>'); }
}

fn append_wrapper_signature(checker: Checker&, source: const u8[:], signature: CallableAnnotation,
                             wrapper: const u8[:], depth: i64, display: Diagnostics&) -> bool {
    let nodes = checker.type_members;
    let generic = nodes[signature.generics.start].token;
    var bound = Diagnostics {};
    append_wrapper_layers(bound, wrapper, object_member_name(source, generic), depth);
    if !append_signature_generics(checker, source, signature.generics, display, bound.text) { return false; }
    display.text.push('(');
    append_token(source, nodes[signature.parameters.start].token, display.text);
    display.text.append(": ");
    append_token(source, generic, display.text);
    display.text.append(") => void");
    return display.text.len <= 160;
}

fn check_recursive_signature(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64, offset: i64,
                             signature: CallableAnnotation, expected: CallableAnnotation) -> bool {
    let nodes = checker.type_members;
    let start = expected.generics.start + 1;
    if start >= expected.generics.end || nodes[start].kind != TypeSyntaxKind.Generic { return false; }
    let wrapper = object_member_name(source, nodes[start].token);
    let left = signature_wrapper_depth(checker, source, signature, wrapper);
    let right = signature_wrapper_depth(checker, source, expected, wrapper);
    // At each occurrence of T on the target side, expand its bound again.
    // Whole repetitions end in T versus T. A remainder leaves a wrapper
    // facing the unexpanded parameter, which can be a narrower subtype.
    if left == 0 || right == 0 || left % right == 0 || !covariant_wrapper_fields(checker, source, owner, wrapper) {
        return false;
    }
    var actual = Diagnostics {};
    var wanted = Diagnostics {};
    if !append_wrapper_signature(checker, source, signature, wrapper, left, actual) ||
       !append_wrapper_signature(checker, source, expected, wrapper, right, wanted) { return false; }
    report_assignment_difference(checker, source, path, offset, actual.text, wanted.text, false);
    let message = checker.diagnostics;
    append_parameter_conflict(source, nodes[signature.parameters.start].token, nodes[expected.parameters.start].token, message);
    let name = object_member_name(source, nodes[expected.generics.start].token);
    var from = 0;
    var to = left;
    var indent = 4;
    while true {
        for _ in indent { message.text.push(' '); }
        message.text.append("Type '");
        append_wrapper_layers(message, wrapper, name, from);
        message.text.append("' is not assignable to type '");
        append_wrapper_layers(message, wrapper, name, to);
        message.text.append("'.\n");
        if to == 0 { break; }
        if from == 0 { from = right; }
        else { from -= 1; to -= 1; }
        indent += 2;
    }
    var remainder = Diagnostics {};
    append_wrapper_layers(remainder, wrapper, name, from);
    for _ in indent { message.text.push(' '); }
    append_parameter_mismatch(message, remainder.text, name, "");
    return true;
}

fn check_conditional_signature(checker: Checker&, source: const u8[:], path: const u8[:], offset: i64,
                               signature: CallableAnnotation, expected: CallableAnnotation) -> bool {
    if !checker.strict_null_checks || signature.returns.start + 5 > signature.returns.end ||
       expected.returns.start + 5 > expected.returns.end { return false; }
    let nodes = checker.type_members;
    var first = nodes[signature.returns.end - 2].token;
    var second = nodes[signature.returns.end - 1].token;
    let kind = literal_type(source, first);
    if (kind != TYPE_STRING && kind != TYPE_BOOLEAN && kind != TYPE_NUMBER) || literal_type(source, second) != kind ||
       discriminant_literal_equal(source, first, second) ||
       !discriminant_literal_equal(source, first, nodes[expected.returns.end - 2].token) ||
       !discriminant_literal_equal(source, second, nodes[expected.returns.end - 1].token) { return false; }
    var left = HashTable<const u8[:], ConditionalField> {};
    var right = HashTable<const u8[:], ConditionalField> {};
    var actual = Diagnostics {};
    var wanted = Diagnostics {};
    if !append_signature_generics(checker, source, signature.generics, actual) ||
       !append_signature_generics(checker, source, expected.generics, wanted) { return false; }
    actual.text.append("() => ");
    wanted.text.append("() => ");
    let result_start = wanted.text.len;
    append_token(source, nodes[signature.generics.start].token, actual.text);
    append_token(source, nodes[expected.generics.start].token, wanted.text);
    let suffix = actual.text.len;
    if !conditional_record_test(checker, source, signature, left, actual) ||
       !conditional_record_test(checker, source, expected, right, wanted) { return false; }
    var distinct = left.count != right.count;
    var index = signature.returns.start + 3;
    while !distinct && index < signature.returns.end - 2 {
        let field .= nodes[index];
        let name = object_member_name(source, field.token);
        let x = get(left, name);
        let y = get(right, name);
        if x == null { return false; }
        distinct = y == null || x.types != y.types || x.optional != y.optional || x.readonly != y.readonly;
        index = field.end;
    }
    if !distinct { return false; }
    var result = Diagnostics {};
    append_token(source, nodes[expected.generics.start].token, result.text);
    result.text.append(actual.text[suffix..]);
    var branches = Diagnostics {};
    var split = 0;
    if kind == TYPE_BOOLEAN {
        branches.text.append("boolean");
    } else {
        let a = object_member_name(source, first);
        let b = object_member_name(source, second);
        let reversed = if kind == TYPE_NUMBER && a.len != b.len { a.len > b.len } else { compare(a, b) > 0 };
        if reversed {
            let swap = first;
            first = second;
            second = swap;
        }
        if !append_assignment_literal(source, first, branches) { return false; }
        split = branches.text.len;
        branches.text.append(" | ");
        if !append_assignment_literal(source, second, branches) { return false; }
    }
    report_assignment_difference(checker, source, path, offset, actual.text, wanted.text, false);
    let target = wanted.text[result_start..];
    append_assignment_detail(checker.diagnostics, result.text, target);
    checker.diagnostics.text.append("  ");
    append_assignment_detail(checker.diagnostics, branches.text, target);
    if split > 0 {
        checker.diagnostics.text.append("    ");
        append_assignment_detail(checker.diagnostics, branches.text[..split], target);
    }
    return true;
}

// A context-sensitive (p: T) => T argument fixes T from the preceding
// input. Retrying overloads can widen it to the returned base interface
// only when the callback parameter is bivariant.
fn fixed_identity_call(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                       call: const Expression&, report: bool) -> i64, bool {
    if owner < 0 || call.kind != ExpressionKind.Call || call.construct || call.optional ||
       call.type_arguments != 0 || call.spread_arguments || call.alternate != 2 { return -1, false; }
    let expressions = checker.expressions;
    let nodes = checker.type_members;
    let arrow .= expressions[pipeline_argument(expressions, call, 1)];
    if arrow.kind != ExpressionKind.Arrow || arrow.body >= 0 ||
       expressions[call.left].kind != ExpressionKind.Leaf { return -1, false; }
    let target = module_value_reference(checker, source, expressions, owner, call.left);
    if target < 0 { return -1, false; }
    let first = checker.values[target].first_overload;
    let overloaded = first >= 0;
    let start = if overloaded { first } else { target };
    let name = checker.declarations[target].name;
    for index in start..target + 1 {
        let fn_decl .= checker.declarations[index];
        if !fn_decl.function_declaration || !fn_decl.ambient || fn_decl.generic_count != 1 ||
           fn_decl.generic_start + 1 != fn_decl.generic_end || !spells(source, fn_decl.name, source[name.start..name.end]) ||
           fn_decl.parameter_start + 2 != fn_decl.parameter_end { return -1, false; }
        let generics = Span { start: fn_decl.generic_start, end: fn_decl.generic_end };
        let input .= checker.parameters[fn_decl.parameter_start];
        let callback .= checker.parameters[fn_decl.parameter_start + 1];
        let signature = callable_annotation(checker, source, callback.type_start, callback.type_end);
        if input.optional || input.rest || callback.optional || callback.rest ||
           type_parameter_index(source, nodes, generics, Span { start: input.type_start, end: input.type_end }) != 0 ||
           type_parameter_index(source, nodes, generics, Span { start: fn_decl.type_start, end: fn_decl.type_end }) != 0 ||
           contextual_arrow_input(checker, source, generics, signature, arrow) != 0 ||
           type_parameter_index(source, nodes, generics, signature.returns) != 0 { return -1, false; }
    }
    let actual = pipeline_argument(expressions, call, 0);
    let a, b, _ = expression_annotation(checker, source, checker.declarations, expressions, owner, actual);
    if !signature_atom(checker, Span { start: a, end: b }) { return -1, false; }
    var wanted = annotated_record(checker, source, owner, a, b);
    if wanted.interface_index < 0 || wanted.parameters.start < wanted.parameters.end { return -1, false; }
    let body = inferred_arrow_return(checker, arrow);
    if body < 0 { return -1, false; }
    let value = ungroup(expressions, body);
    let result .= expressions[value];
    let p = expressions[arrow.right].token;
    var returned = Span { start: 0, end: 0 };
    if result.kind == ExpressionKind.Leaf && result.token.kind == TokenKind.Identifier {
        if spells(source, result.token, source[p.start..p.end]) { return a, false; }
        let x, y, _ = expression_annotation(checker, source, checker.declarations, expressions, owner, value);
        returned = Span { start: x, end: y };
    } else if result.kind == ExpressionKind.Call && !result.optional && !result.construct &&
              result.alternate == 0 && result.type_arguments == 0 {
        let method .= expressions[result.left];
        if method.kind != ExpressionKind.Property || method.optional || expressions[method.left].kind != ExpressionKind.Leaf ||
           !spells(source, expressions[method.left].token, source[p.start..p.end]) { return -1, false; }
        let field = single_interface_method(checker, source, wanted.fields, source[method.token.start..method.token.end]);
        let signature = callable_annotation(checker, source, field.start, field.end);
        if signature.generic_count != 0 || signature.parameters.start != signature.parameters.end { return -1, false; }
        returned = signature.returns;
    }
    if !signature_atom(checker, returned) { return -1, false; }
    let supplied = annotated_record(checker, source, owner, returned.start, returned.end);
    if supplied.interface_index < 0 || supplied.parameters.start < supplied.parameters.end { return -1, false; }
    if supplied.interface_index == wanted.interface_index { return a, false; }
    let parent = wanted.fields.start;
    let fields = interface_heritage_end(nodes, parent, wanted.fields.end);
    if fields != parent + 1 || nodes[parent].kind != TypeSyntaxKind.Name ||
       local_record_declaration(checker, source, Span { start: parent, end: fields }, wanted.interface_index) !=
       supplied.interface_index { return -1, false; }
    wanted.fields.start = fields;
    let widen = overloaded && !checker.strict_function_types;
    if !check_missing_record_fields(checker, source, path, supplied, wanted, expression_start(expressions, value),
                                    Span { start: 0, end: 0 }, false, overloaded, report && !widen) { return -1, false; }
    if widen { return returned.start, false; }
    return a, report;
}

// In select<T>(xs: T[], f: (item: T) => R), a generic selector
// <U>(arg: { key: U }) => U gets its result from the element's key.
// Keep the original generic signature in the argument diagnostic.
fn check_array_selector_result(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                               call: const Expression&, generic: Span, first: i64, param: Token,
                               result: u8, value: i64, offset: i64) -> bool {
    let nodes = checker.type_members;
    let input .= checker.parameters[first];
    if generic.start + 1 != generic.end || nodes[generic.start].const_parameter || input.optional ||
       input.type_start + 2 != input.type_end || nodes[input.type_start + 1].kind != TypeSyntaxKind.ArraySuffix ||
       type_parameter_index(source, nodes, generic, Span { start: input.type_start, end: input.type_start + 1 }) != 0 ||
       (result != TYPE_NUMBER && result != TYPE_STRING && result != TYPE_BOOLEAN && result != TYPE_BIGINT) { return false; }
    let expressions = checker.expressions;
    let array = module_value_reference(checker, source, expressions, owner, expressions[call.right].left);
    let callback = module_value_reference(checker, source, expressions, owner, value);
    if array < 0 || callback < 0 || checker.values[callback].first_overload >= 0 { return false; }
    let list .= checker.declarations[array];
    let element = Span { start: list.type_start, end: list.type_start + 1 };
    if list.binding_leaf || list.type_start + 2 != list.type_end || !signature_atom(checker, element) ||
       nodes[element.end].kind != TypeSyntaxKind.ArraySuffix ||
       (nodes[list.type_start].readonly_start >= 0 && nodes[input.type_start].readonly_start < 0) { return false; }
    let target = local_record_declaration(checker, source, element, array);
    if target < 0 || !checker.declarations[target].interface_type || checker.declarations[target].generic_count != 0 ||
       contains(checker.augmentation_heads, checker.declaration_base + target) { return false; }
    let selector .= checker.declarations[callback];
    let inner = Span { start: selector.generic_start, end: selector.generic_end };
    if !selector.function_declaration || selector.generator || selector.async_function ||
       selector.generic_count != 1 || inner.start + 1 != inner.end || nodes[inner.start].const_parameter ||
       selector.parameter_start + 1 != selector.parameter_end ||
       type_parameter_index(source, nodes, inner, Span { start: selector.type_start, end: selector.type_end }) != 0 {
        return false;
    }
    let item .= checker.parameters[selector.parameter_start];
    let at = item.type_start;
    if item.rest || item.optional || item.default_value >= 0 || item.binding >= 0 || spells(source, item.name, "this") ||
       at + 3 != item.type_end || nodes[at].kind != TypeSyntaxKind.Object || nodes[at].base_end != item.type_end ||
       nodes[at].keyof || type_parameter_index(source, nodes, inner, Span { start: at + 2, end: item.type_end }) != 0 {
        return false;
    }
    let field .= nodes[at + 1];
    if field.kind != TypeSyntaxKind.ObjectProperty || field.optional || field.token.kind != TokenKind.Identifier ||
       field.end != item.type_end { return false; }
    let shape = declaration_type_shape(nodes, checker.declarations[target]);
    let start, end = own_property_annotation(checker, source, object_member_name(source, field.token), shape.start, shape.end);
    if start >= end || nodes[start - 1].optional { return false; }
    let actual = instance_primitive_argument(checker, source, Span { start: start, end: end });
    if actual == result || (actual != TYPE_NUMBER && actual != TYPE_STRING &&
       actual != TYPE_BOOLEAN && actual != TYPE_BIGINT) { return false; }

    var supplied = Diagnostics {};
    if !append_signature_generics(checker, source, inner, supplied) { return false; }
    supplied.text.push('(');
    append_token(source, item.name, supplied.text);
    supplied.text.append(if field.readonly_property { ": { readonly " } else { ": { " });
    append_token(source, field.token, supplied.text);
    supplied.text.append(": ");
    append_token(source, nodes[inner.start].token, supplied.text);
    supplied.text.append("; }) => ");
    append_token(source, nodes[inner.start].token, supplied.text);
    var wanted = Diagnostics {};
    wanted.text.push('(');
    append_token(source, param, wanted.text);
    wanted.text.append(": ");
    append_token(source, nodes[element.start].token, wanted.text);
    wanted.text.append(") => ");
    append_type(wanted, result);
    report_assignment_difference(checker, source, path, offset, supplied.text, wanted.text, true);
    append_assignment_detail(checker.diagnostics, primitive_name(actual), primitive_name(result));
    return true;
}

// Check a callback once its input type parameter has been fixed. A
// mismatched parameter takes precedence over a mismatched return type.
fn check_instantiated_unary_callback(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                                     call: const Expression&, generic: Span, first: i64, position: i64,
                                     context: Span, value: i64, offset: i64) -> bool {
    let nodes = checker.type_members;
    if first < 0 || checker.parameters[first + position].optional ||
       nodes[context.start].kind != TypeSyntaxKind.Function { return false; }
    let outer = module_value_reference(checker, source, checker.expressions, owner, call.left);
    if outer < 0 || checker.values[outer].first_overload >= 0 { return false; }
    let signature = callable_annotation(checker, source, context.start, context.end);
    let p = signature.parameters.start;
    if signature.generic_count != 0 || p + 2 != signature.parameters.end || nodes[p].optional ||
       nodes[p].rest || nodes[p].end != p + 2 || spells(source, nodes[p].token, "this") { return false; }
    let ordinal = type_parameter_index(source, nodes, generic, Span { start: p + 1, end: p + 2 });
    if ordinal < 0 { return false; }
    let index = ungroup(checker.expressions, value);
    let callback .= checker.expressions[index];
    if call.type_arguments == 0 {
        if callback.kind != ExpressionKind.Leaf || position != 1 || call.alternate != 2 { return false; }
        return check_array_selector_result(checker, source, path, owner, call, generic, first, nodes[p].token,
            instance_primitive_argument(checker, source, signature.returns), index, offset);
    }
    if callback.kind != ExpressionKind.Arrow || callback.generic_start != callback.generic_end || callback.right < 0 ||
       callback.async_function || callback.generator { return false; }
    let item .= checker.expressions[callback.right];
    if item.right >= 0 || item.rest || item.binding >= 0 || item.default_value >= 0 ||
       item.optional || spells(source, item.token, "this") { return false; }
    let input = instance_primitive_argument(checker, source, explicit_call_type_argument(nodes, call, ordinal));
    let actual = instance_primitive_argument(checker, source, Span { start: item.left, end: item.alternate });
    let scalars = TYPE_STRING | TYPE_NUMBER | TYPE_BOOLEAN | TYPE_BIGINT;
    if input == actual || (input & scalars) == 0 || (actual & scalars) == 0 { return false; }
    let returned = type_parameter_index(source, nodes, generic, signature.returns);
    let result = instance_primitive_argument(checker, source,
        if returned < 0 { signature.returns } else { explicit_call_type_argument(nodes, call, returned) });
    if result != TYPE_VOID && (result & scalars) == 0 { return false; }
    var supplied = Diagnostics {};
    var detail = FunctionResultDisplay {};
    if !append_function_value(checker, source, owner, index, supplied, detail) { return false; }
    var wanted = Diagnostics {};
    wanted.text.push('(');
    append_token(source, nodes[p].token, wanted.text);
    wanted.text.append(": ");
    append_type(wanted, input);
    wanted.text.append(") => ");
    append_type(wanted, result);
    report_assignment_difference(checker, source, path, offset, supplied.text, wanted.text, true);
    append_parameter_conflict(source, item.token, nodes[p].token, checker.diagnostics);
    checker.diagnostics.text.append("  ");
    append_assignment_detail(checker.diagnostics, primitive_name(input), primitive_name(actual));
    return true;
}

struct ContextualPair {
    callback: i64 = -1,
    parameters: i64 = -1,
    first: u8 = TYPE_UNKNOWN,
    second: u8 = TYPE_UNKNOWN,
    result: u8 = TYPE_UNKNOWN,
    conflict: bool = false,
}

// Contextual inputs may be fixed in the callback annotation, or inferred
// from the preceding arguments. Keep the failed instantiation for the
// argument diagnostic even though the outer result falls back to unknown.
fn contextual_pair(checker: Checker&, source: const u8[:], owner: i64, call: const Expression&) -> ContextualPair {
    let none = ContextualPair {};
    if owner < 0 || call.kind != ExpressionKind.Call || call.construct || call.spread_arguments ||
       call.type_arguments != 0 || (call.alternate != 1 && call.alternate != 3) { return none; }
    let expressions = checker.expressions;
    let last = call.alternate - 1;
    let argument = pipeline_argument(expressions, call, last as i32);
    if argument < 0 || expressions[argument].kind != ExpressionKind.Leaf ||
       expressions[call.left].kind != ExpressionKind.Leaf { return none; }
    let outer = module_value_reference(checker, source, expressions, owner, call.left);
    let callback = module_value_reference(checker, source, expressions, owner, argument);
    if outer < 0 || callback < 0 || checker.values[outer].first_overload >= 0 ||
       checker.values[callback].first_overload >= 0 { return none; }
    let factory .= checker.declarations[outer];
    let fn_decl .= checker.declarations[callback];
    if !factory.function_declaration || factory.generic_count != call.alternate ||
       factory.parameter_end - factory.parameter_start != call.alternate ||
       factory.generic_end - factory.generic_start != call.alternate || !fn_decl.function_declaration ||
       (fn_decl.generic_count != 1 && fn_decl.generic_count != 2) ||
       fn_decl.generic_end - fn_decl.generic_start != fn_decl.generic_count ||
       fn_decl.parameter_end != fn_decl.parameter_start + 2 { return none; }
    let nodes = checker.type_members;
    let generic = Span { start: factory.generic_start, end: factory.generic_end };
    let formal .= checker.parameters[factory.parameter_start + last];
    let expected = callable_annotation(checker, source, formal.type_start, formal.type_end);
    let p = expected.parameters.start;
    if formal.optional || formal.rest || expected.generic_count != 0 || p + 4 != expected.parameters.end ||
       type_parameter_index(source, nodes, generic, expected.returns) != last ||
       type_parameter_index(source, nodes, generic, Span { start: factory.type_start, end: factory.type_end }) != last {
        return none;
    }
    let inner = Span { start: fn_decl.generic_start, end: fn_decl.generic_end };
    var inputs: u8[2] = [TYPE_UNKNOWN, TYPE_UNKNOWN];
    for i in 2 {
        let param .= checker.parameters[fn_decl.parameter_start+i];
        let item = p + i*2;
        if param.optional || param.rest || param.binding >= 0 || param.default_value >= 0 ||
           type_parameter_index(source, nodes, inner, Span { start: param.type_start, end: param.type_end }) !=
               (if fn_decl.generic_count == 1 { 0 } else { i }) ||
           nodes[item].optional || nodes[item].rest || nodes[item].end != item+2 ||
           !signature_atom(checker, Span { start: item+1, end: item+2 }) { return none; }
        if last == 0 { inputs[i] = primitive_type(source, nodes[item+1].token); }
        else {
            let slot .= checker.parameters[factory.parameter_start+i];
            if slot.optional || slot.rest ||
               type_parameter_index(source, nodes, generic, Span { start: slot.type_start, end: slot.type_end }) != i ||
               type_parameter_index(source, nodes, generic, Span { start: item+1, end: item+2 }) != i { return none; }
            let index = pipeline_argument(expressions, call, i as i32);
            if index < 0 || expressions[index].kind != ExpressionKind.Leaf { return none; }
            inputs[i] = literal_type(source, expressions[index].token);
        }
        if inputs[i] != TYPE_NUMBER && inputs[i] != TYPE_STRING && inputs[i] != TYPE_BOOLEAN { return none; }
    }
    let returned = type_parameter_index(source, nodes, inner, Span { start: fn_decl.type_start, end: fn_decl.type_end });
    if returned < 0 { return none; }
    return ContextualPair { callback: callback, parameters: p, first: inputs[0], second: inputs[1],
                            result: inputs[returned], conflict: fn_decl.generic_count == 1 && inputs[0] != inputs[1] };
}

fn check_contextual_pair(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                         call: const Expression&, offset: i64) -> bool {
    let pair = contextual_pair(checker, source, owner, call);
    if !pair.conflict { return false; }
    let fn_decl .= checker.declarations[pair.callback];
    let nodes = checker.type_members;
    var actual = Diagnostics {};
    var expected = Diagnostics {};
    if !append_signature_generics(checker, source, Span { start: fn_decl.generic_start, end: fn_decl.generic_end }, actual) {
        return false;
    }
    for i in 2 {
        let param .= checker.parameters[fn_decl.parameter_start+i];
        let separator = if i == 0 { "(" } else { ", " };
        actual.text.append(separator);
        append_token(source, param.name, actual.text);
        actual.text.append(": ");
        append_token(source, nodes[param.type_start].token, actual.text);
        expected.text.append(separator);
        append_token(source, nodes[pair.parameters + 2*i].token, expected.text);
        expected.text.append(": ");
        append_type(expected, if i == 0 { pair.first } else { pair.second });
    }
    actual.text.append(") => ");
    append_token(source, nodes[fn_decl.type_start].token, actual.text);
    expected.text.append(") => ");
    append_type(expected, pair.result);
    report_assignment_difference(checker, source, path, offset, actual.text, expected.text, true);
    append_parameter_conflict(source, checker.parameters[fn_decl.parameter_start+1].name,
                              nodes[pair.parameters+2].token, checker.diagnostics);
    actual.text.clear(); expected.text.clear();
    append_type(actual, pair.second); append_type(expected, pair.first);
    checker.diagnostics.text.append("  ");
    append_assignment_detail(checker.diagnostics, actual.text, expected.text);
    return true;
}

// Contextually instantiating (x: T, y: T) uses the target parameters
// as inference candidates, just as a call with two arguments would.
fn repeated_parameter_conflict(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                               signature: CallableAnnotation, expected: CallableAnnotation, detail: Diagnostics&) -> bool {
    let nodes = checker.type_members;
    let a = signature.parameters.start;
    let b = expected.parameters.start;
    if owner < 0 || signature.generic_count != 1 || expected.generic_count != 0 ||
       a + 4 != signature.parameters.end || b + 4 != expected.parameters.end ||
       !signature_atom(checker, expected.returns) || !spells(source, nodes[expected.returns.start].token, "void") {
        return false;
    }
    let variable .= nodes[signature.generics.start];
    if variable.base_end != signature.generics.end { return false; }
    for i in [a, a+2, b, b+2] {
        if nodes[i].end != i+2 || nodes[i].rest || nodes[i].optional ||
           !signature_atom(checker, Span { start: i+1, end: i+2 }) { return false; }
    }
    let name = object_member_name(source, variable.token);
    if !spells(source, nodes[a+1].token, name) || !spells(source, nodes[a+3].token, name) { return false; }
    var reason = Diagnostics {};
    if !common_interface_conflict(checker, source, path, owner,
            Span { start: signature.generics.start + 1, end: variable.base_end },
            Span { start: b+1, end: b+2 }, Span { start: b+3, end: b+4 }, 0, reason) { return false; }
    append_parameter_conflict(source, nodes[a+2].token, nodes[b+2].token, detail);
    detail.text.append(reason.text);
    return true;
}

// Recognize a single parameter mapped over the function's type variable.
// Return the value node, which is either a scalar or an indexed access.
fn signature_map_value(checker: Checker&, source: const u8[:], signature: CallableAnnotation) -> i64 {
    let nodes = checker.type_members;
    let p = signature.parameters.start;
    let end = signature.parameters.end;
    if (p + 5 != end && p + 7 != end) || nodes[p].end != end || nodes[p].rest || nodes[p].optional ||
       nodes[p+1].kind != TypeSyntaxKind.Mapped || nodes[p+1].base_end != end ||
       !scan_spells(source, nodes[p+1].token.end, "[") || nodes[p+2].kind != TypeSyntaxKind.MappedKey ||
       nodes[p+2].optional || nodes[p+3].kind != TypeSyntaxKind.Name || !nodes[p+3].keyof ||
       !spells(source, nodes[p+3].token, object_member_name(source, nodes[signature.generics.start].token)) ||
       nodes[p+4].kind != TypeSyntaxKind.Name || nodes[p+4].keyof || nodes[p+4].end != end { return -1; }
    if p + 7 == end && (nodes[p+5].kind != TypeSyntaxKind.IndexSuffix ||
       !signature_atom(checker, Span { start: p+6, end: end }) ||
       !spells(source, nodes[p+6].token, object_member_name(source, nodes[p+2].token))) { return -1; }
    return p + 4;
}

fn append_signature_map(display: Diagnostics&, key: const u8[:], domain: const u8[:], value: const u8[:], indexed: bool) {
    display.text.append("{ [");
    display.text.append(key);
    display.text.append(" in keyof ");
    display.text.append(domain);
    display.text.append("]: ");
    display.text.append(value);
    if indexed { display.text.push('['); display.text.append(key); display.text.push(']'); }
    display.text.append("; }");
}

// An identity map can be instantiated with the other signature's type
// variable. In reverse, the array constraint supplies the apparent type.
fn check_mapped_signature_assignment(checker: Checker&, source: const u8[:], path: const u8[:], offset: i64,
                                    argument: bool, input: Span, target: Span, signature: CallableAnnotation,
                                    expected: CallableAnnotation) -> bool {
    if !signature_atom(checker, input) || !signature_atom(checker, target) { return false; }
    let reverse = signature.generics.start + 1 != signature.generics.end;
    let identity = if reverse { expected } else { signature };
    let mapped = if reverse { signature } else { expected };
    let bound = mapped.generics.start + 1;
    let nodes = checker.type_members;
    if identity.generics.start + 1 != identity.generics.end || bound + 2 != mapped.generics.end ||
       nodes[bound-1].base_end != mapped.generics.end || nodes[bound].kind != TypeSyntaxKind.Name ||
       nodes[bound].keyof || nodes[bound+1].kind != TypeSyntaxKind.ArraySuffix ||
       primitive_type(source, nodes[bound].token) == TYPE_UNKNOWN { return false; }
    let a = signature_map_value(checker, source, identity);
    let b = signature_map_value(checker, source, mapped);
    if a < 0 || b < 0 || a + 3 != identity.parameters.end ||
       !spells(source, nodes[a].token, object_member_name(source, nodes[identity.generics.start].token)) { return false; }
    let indexed = b + 3 == mapped.parameters.end;
    let variable = object_member_name(source, nodes[expected.generics.start].token);
    let value = object_member_name(source, nodes[b].token);
    var element = b;
    if indexed {
        if spells(source, nodes[bound-1].token, value) {
            if !reverse { return false; }
            element = bound;
        } else {
            let record = contextual_type_span(checker, source, b, b + 1);
            let slot, keys = assignment_index_value(checker, source, record);
            if slot < 0 || keys != TYPE_STRING { return false; }
            element = slot;
        }
    }
    let item = object_member_name(source, nodes[element].token);
    let top = item == "any" || item == "unknown";
    if !top && item != "never" && primitive_type(source, nodes[element].token) == TYPE_UNKNOWN { return false; }
    if !reverse && ((!indexed && (item == "any" || item == "never")) || (top && !checker.strict_function_types)) {
        return false;
    }
    let key = object_member_name(source, nodes[a-2].token);
    var general = Diagnostics {};
    append_signature_map(general, key, variable, variable, true);
    var specific = Diagnostics {};
    report_assignment_difference(checker, source, path, offset, object_member_name(source, nodes[input.start].token),
                                 object_member_name(source, nodes[target.start].token), argument);
    let message = checker.diagnostics;
    append_parameter_conflict(source, nodes[signature.parameters.start].token, nodes[expected.parameters.start].token, message);
    message.text.append("  ");
    if reverse {
        let readonly = nodes[bound].readonly_start >= 0;
        if readonly { specific.text.append("readonly "); }
        specific.text.append(item);
        specific.text.append("[]");
        append_missing_array_properties(checker, message, general.text, specific.text, readonly, true);
        return true;
    }
    append_signature_map(specific, object_member_name(source, nodes[b-2].token), variable, value, indexed);
    append_assignment_detail(message, specific.text, general.text);
    // Both indexed accesses use the identity map's key after substitution.
    general.text.clear();
    general.text.append(variable);
    general.text.push('['); general.text.append(key); general.text.push(']');
    specific.text.clear();
    specific.text.append(value);
    if indexed { specific.text.push('['); specific.text.append(key); specific.text.push(']'); }
    message.text.append("    ");
    append_assignment_detail(message, specific.text, general.text);
    message.text.append("      ");
    if indexed {
        append_assignment_detail(message, value, variable);
        message.text.append("        ");
        append_parameter_mismatch(message, value, variable, "");
    } else { append_parameter_mismatch(message, value, general.text, ""); }
    return true;
}

// A matching fixed input instantiates the source variable with the target
// variable. Compare the rest elements after consuming the outer array.
fn check_generic_rest_assignment(checker: Checker&, source: const u8[:], path: const u8[:], offset: i64,
                                 argument: bool, input: Span, target: Span, signature: CallableAnnotation,
                                 expected: CallableAnnotation) -> bool {
    if !signature_atom(checker, input) || !signature_atom(checker, target) ||
       signature.generics.end != signature.generics.start + 1 ||
       expected.generics.end != expected.generics.start + 1 { return false; }
    let nodes = checker.type_members;
    let a = nodes[signature.generics.start].token;
    let b = nodes[expected.generics.start].token;
    let supplied = source[a.start..a.end];
    let required = source[b.start..b.end];
    var left = signature.parameters.start;
    var right = expected.parameters.start;
    while left < signature.parameters.end && right < expected.parameters.end {
        let x .= nodes[left];
        let y .= nodes[right];
        var to = parameter_array_depth(checker, source, left, supplied);
        var from = parameter_array_depth(checker, source, right, required);
        if to < 0 || from < 0 || x.rest != y.rest { return false; }
        if !x.rest {
            if from != to { return false; }
            left = x.end;
            right = y.end;
            continue;
        }
        if left == signature.parameters.start || x.end != signature.parameters.end ||
           y.end != expected.parameters.end || to == 0 || from == 0 || from == to { return false; }
        let actual = nodes[input.start].token;
        let wanted = nodes[target.start].token;
        report_assignment_difference(checker, source, path, offset, source[actual.start..actual.end],
                                     source[wanted.start..wanted.end], argument);
        let message = checker.diagnostics;
        append_parameter_conflict(source, x.token, y.token, message);
        var indent = 4;
        while from > 0 && to > 0 {
            from -= 1;
            to -= 1;
            for _ in indent { message.text.push(' '); }
            message.text.append("Type '");
            let start = message.text.len;
            message.text.append(required);
            for _ in from { message.text.append("[]"); }
            let end = message.text.len;
            message.text.append("' is not assignable to type '");
            message.text.append(required);
            for _ in to { message.text.append("[]"); }
            message.text.append("'.\n");
            if to == 0 {
                for _ in indent { message.text.push(' '); }
                var element = Diagnostics {};
                element.text.append(message.text[start..end]);
                append_parameter_mismatch(message, element.text, required, "");
            }
            indent += 2;
        }
        return true;
    }
    return false;
}

// Calling a generator expression produces an iterator, even if its yielded
// values are themselves callable. Infer the two output channels separately.
fn check_generator_call_assignment(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                                    target: Span, call: const Expression&, offset: i64, argument: bool) -> bool {
    let expressions = checker.expressions;
    let generator .= expressions[ungroup(expressions, call.left)];
    if generator.kind != ExpressionKind.Arrow || !generator.generator || generator.async_function ||
       generator.body < 0 || generator.type_start != generator.type_end || generator.right >= 0 ||
       call.construct || call.alternate != 0 || call.type_arguments != 0 { return false; }
    let body .= checker.statements[generator.body];
    if body.kind != StatementKind.Block { return false; }
    var child = body.child;
    var supplied = Diagnostics {};
    supplied.text.append("Generator<");
    if child >= 0 && checker.statements[child].kind == StatementKind.Expression {
        let statement .= checker.statements[child];
        if statement.expression < 0 { return false; }
        let yielded .= expressions[ungroup(expressions, statement.expression)];
        if yielded.kind != ExpressionKind.Yield || yielded.delegated_yield { return false; }
        child = statement.next;
        if yielded.left < 0 {
            supplied.text.append(if checker.strict_null_checks { "undefined" } else { "any" });
        } else {
            let value .= expressions[ungroup(expressions, yielded.left)];
            if value.kind == ExpressionKind.Arrow && !value.async_function {
                var result = FunctionResultDisplay {};
                if !append_function_value(checker, source, owner, yielded.left, supplied, result) { return false; }
            } else if value.kind == ExpressionKind.Leaf {
                let types = literal_type(source, value.token);
                if types == TYPE_UNKNOWN { return false; }
                if !checker.strict_null_checks && (types & TYPE_NULLISH) != 0 { supplied.text.append("any"); }
                else { append_type(supplied, types); }
            } else { return false; }
        }
    } else { supplied.text.append("never"); }
    var returned = TYPE_VOID;
    if child >= 0 {
        let statement .= checker.statements[child];
        if statement.kind != StatementKind.Return || statement.next >= 0 || statement.expression < 0 { return false; }
        let value .= expressions[ungroup(expressions, statement.expression)];
        if value.kind != ExpressionKind.Leaf { return false; }
        returned = literal_type(source, value.token);
        if returned == TYPE_UNKNOWN || (returned & TYPE_NULLISH) != 0 { return false; }
    }
    supplied.text.append(", ");
    append_type(supplied, returned);
    supplied.text.append(", unknown>");
    var wanted = Diagnostics {};
    var signature = Diagnostics {};
    if !append_jsx_prop_annotation(checker, source, checker.declarations, target, false, wanted) ||
       !append_jsx_prop_annotation(checker, source, checker.declarations, target, false, signature, 24, true) { return false; }
    report_assignment_difference(checker, source, path, offset, supplied.text, wanted.text, argument);
    checker.diagnostics.text.append("  Type '");
    checker.diagnostics.text.append(supplied.text);
    checker.diagnostics.text.append("' provides no match for the signature '");
    checker.diagnostics.text.append(signature.text);
    checker.diagnostics.text.append("'.\n");
    return true;
}

// F<T> = () => T keeps its alias in diagnostics. An indexed property
// such as { get: () => T }["get"] instead displays the underlying signature.
fn callback_result_prefix(checker: Checker&, source: const u8[:], alias: const Declaration&,
                          prefix: Diagnostics&) -> bool {
    let nodes = checker.type_members;
    var body = Span { start: alias.type_start, end: alias.type_end };
    if !alias.alias || alias.interface_type || alias.generic_count != 1 || body.start >= body.end { return false; }
    let head .= nodes[body.start];
    let indexed = head.kind == TypeSyntaxKind.Object && head.base_end + 2 == body.end;
    if indexed {
        let selected, optional = local_indexed_type(checker, source, checker.declarations, body.start, body.end);
        if optional || selected.start >= selected.end { return false; }
        body = selected;
    }
    let signature = callable_annotation(checker, source, body.start, body.end);
    let formal = Span { start: alias.generic_start, end: alias.generic_end };
    if signature.generic_count != 0 || !signature_atom(checker, signature.returns) ||
       type_parameter_index(source, nodes, formal, signature.returns) != 0 { return false; }
    // The type argument must occur only in the result.
    var at = signature.parameters.start;
    while at < signature.parameters.end {
        let parameter .= nodes[at];
        if parameter.rest || parameter.optional || at + 2 != parameter.end ||
           primitive_type(source, nodes[at + 1].token) == TYPE_UNKNOWN { return false; }
        at = parameter.end;
    }
    if !indexed {
        append_token(source, alias.name, prefix.text);
        prefix.text.push('<');
    } else {
        let _, count = append_simple_signature(checker, source, signature, prefix);
        if count < 0 { return false; }
        let result = nodes[signature.returns.start].token;
        prefix.text.resize(prefix.text.len - (result.end - result.start));
    }
    return true;
}

fn check_callback_alias_result(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                               target: Span, value: i64, offset: i64) -> bool {
    let nodes = checker.type_members;
    let token = nodes[target.start].token;
    let name = object_member_name(source, token);
    let index = type_view_target(checker, source, owner, name);
    if index < 0 || checker.expressions[ungroup(checker.expressions, value)].kind != ExpressionKind.Leaf { return false; }
    let first, last, _ = expression_annotation(checker, source, checker.declarations, checker.expressions, owner, value);
    if first >= last || last - first != target.end - target.start { return false; }
    let depth = last - first - 1;
    if depth < 1 || depth > 12 { return false; }
    for span in [Span { start: first, end: last }, target] {
        for i in span.start..span.end - 1 {
            let part .= nodes[i];
            if part.kind != TypeSyntaxKind.Generic || part.arguments != 1 || part.keyof ||
               part.base_end != span.end || part.end != span.end || !spells(source, part.token, name) { return false; }
        }
    }
    let a = Span { start: last - 1, end: last };
    let b = Span { start: target.end - 1, end: target.end };
    if !signature_atom(checker, a) || !signature_atom(checker, b) { return false; }
    let from = annotation_member_type(source, nodes[a.start].token);
    let to = annotation_member_type(source, nodes[b.start].token);
    if to == TYPE_UNKNOWN || to == TYPE_VOID || from == TYPE_NEVER { return false; }
    if from == TYPE_UNKNOWN {
        if !spells(source, nodes[a.start].token, "unknown") { return false; }
    } else if signature_accepts(checker, source, a, b, from, to) { return false; }
    var prefix = Diagnostics {};
    if !callback_result_prefix(checker, source, checker.declarations[index], prefix) { return false; }
    let named = has_suffix(prefix.text, "<");
    var supplied = Diagnostics {};
    var wanted = Diagnostics {};
    for i in depth {
        supplied.text.append(prefix.text);
        wanted.text.append(prefix.text);
    }
    if !append_signature_atom(checker, source, a, supplied) || !append_signature_atom(checker, source, b, wanted) { return false; }
    if named {
        for i in depth { supplied.text.push('>'); wanted.text.push('>'); }
    }
    report_assignment_difference(checker, source, path, offset, supplied.text, wanted.text, false);
    for level in 1..depth + 1 {
        for indent in level { checker.diagnostics.text.append("  "); }
        if level == depth {
            append_signature_mismatch(checker, source, a, b, false, false, checker.diagnostics, false);
            break;
        }
        let start = prefix.text.len * level;
        let trim = if named { level } else { 0 };
        checker.diagnostics.text.append("Type '");
        checker.diagnostics.text.append(supplied.text[start..supplied.text.len - trim]);
        checker.diagnostics.text.append("' is not assignable to type '");
        checker.diagnostics.text.append(wanted.text[start..wanted.text.len - trim]);
        checker.diagnostics.text.append("'.\n");
    }
    return true;
}

// For a target with both signatures the call result is compared first.
// Only diagnose the missing constructor once the factory result fits.
fn factory_result_fits(checker: Checker&, source: const u8[:], owner: i64, value: i64, result: Span) -> bool {
    let expressions = checker.expressions;
    var index = ungroup(expressions, value);
    if expressions[index].kind == ExpressionKind.Leaf {
        let first, last, initializer = expression_annotation(checker, source, checker.declarations, expressions, owner, index);
        if first != last || initializer < 0 { return false; }
        index = ungroup(expressions, initializer);
    }
    let arrow .= expressions[index];
    if arrow.kind != ExpressionKind.Arrow || arrow.generator || arrow.async_function ||
       arrow.right >= 0 || arrow.generic_start != arrow.generic_end { return false; }
    let name = object_member_name(source, checker.type_members[result.start].token);
    if arrow.type_start < arrow.type_end {
        return signature_atom(checker, Span { start: arrow.type_start, end: arrow.type_end }) &&
               spells(source, checker.type_members[arrow.type_start].token, name);
    }
    let returned = sole_return_expression(checker, arrow);
    if returned < 0 { return false; }
    let body .= expressions[ungroup(expressions, returned)];
    if body.kind != ExpressionKind.Call || !body.construct || body.type_arguments > 0 { return false; }
    let origin = module_value_reference(checker, source, expressions, owner, body.left);
    if origin < 0 { return false; }
    let class .= checker.declarations[origin];
    if !class.class_declaration || class.anonymous || class.generic_count != 0 { return false; }
    if spells(source, class.name, name) { return true; }
    let first, last = object_member_span(checker, source, checker.declarations, result.start, result.end);
    if first >= last { return false; }
    collect_class_members(checker, checker.declaration_base + origin);
    let fields = checker.class_members_range;
    var at = first;
    while at < last {
        let required .= checker.type_members[at];
        if required.kind != TypeSyntaxKind.ObjectProperty || required.token.kind != TokenKind.Identifier ||
           required.optional { return false; }
        let expected = ambient_primitive_type(source, checker.type_members, at + 1, required.end);
        if expected != TYPE_NUMBER && expected != TYPE_STRING && expected != TYPE_BOOLEAN { return false; }
        var found = false;
        for &field in checker.class_members[fields.start..fields.end] {
            if field.static_member || !spells(source, required.token, field.name) { continue; }
            if field.visibility != 0 || field.declaration < checker.declaration_base ||
               field.declaration >= checker.declaration_base + checker.declarations.len ||
               scan_spells(source, checker.all_declarations[field.declaration].name.end, "?") ||
               class_field_primitive(checker, source, field.declaration) != expected { return false; }
            found = true;
            break;
        }
        if !found { return false; }
        at = required.end;
    }
    return true;
}

fn factory_constructor(checker: Checker&, source: const u8[:], owner: i64, target: Span, value: i64) -> Span {
    let empty = Span { start: 0, end: 0 };
    let first, last = object_member_span(checker, source, checker.declarations, target.start, target.end);
    var call = empty;
    var construct = empty;
    var at = first;
    while at < last {
        let item .= checker.type_members[at];
        if item.kind == TypeSyntaxKind.Function {
            if spells(source, item.token, "new") {
                if construct.start < construct.end { return empty; }
                construct = Span { start: at, end: item.end };
            } else {
                if call.start < call.end { return empty; }
                call = Span { start: at, end: item.end };
            }
        } else if item.kind != TypeSyntaxKind.IndexSignature || item.arguments != 1 ||
                  broad_index_keys(source, checker.type_members, at + 1, item.base_end) != TYPE_NUMBER { return empty; }
        at = item.end;
    }
    if call.start == call.end || construct.start == construct.end { return empty; }
    let signature = callable_annotation(checker, source, call.start, call.end);
    if signature.parameters.start != signature.parameters.end || !signature_atom(checker, signature.returns) ||
       !factory_result_fits(checker, source, owner, value, signature.returns) { return empty; }
    return construct;
}

// For an interface F<T> with one call signature <U extends T>(x: U),
// keep the declared parameter and its array depth until comparison.
fn outer_bound_parameter(checker: Checker&, source: const u8[:], span: Span) -> i64, i64, bool {
    let nodes = checker.type_members;
    if span.start + 2 != span.end || !signature_atom(checker, Span { start: span.start + 1, end: span.end }) {
        return -1, 0, false;
    }
    let kind = primitive_type(source, nodes[span.start + 1].token);
    if kind != TYPE_STRING && kind != TYPE_NUMBER && kind != TYPE_BOOLEAN && kind != TYPE_BIGINT {
        return -1, 0, false;
    }
    let index = generic_callable_target(checker, source, span);
    if index < 0 { return -1, 0, false; }
    let decl .= checker.declarations[index];
    if !decl.interface_type || decl.generic_count != 1 || decl.generic_start + 1 != decl.generic_end ||
       interface_heritage_end(nodes, decl.type_start, decl.type_end) > decl.type_start { return -1, 0, false; }
    let fields = declaration_type_shape(nodes, decl);
    let signature = callable_annotation(checker, source, fields.start, fields.end);
    let at = signature.parameters.start;
    if signature.generic_count != 1 || at >= signature.parameters.end || nodes[at].rest ||
       nodes[at].end != signature.parameters.end { return -1, 0, false; }
    let outer = Span { start: decl.generic_start, end: decl.generic_end };
    let constraint = parameter_constraint(checker, signature.generics.start);
    if type_parameter_index(source, nodes, outer, constraint) != 0 { return -1, 0, false; }
    let inner = nodes[signature.generics.start].token;
    let name = source[inner.start..inner.end];
    if spells(source, nodes[outer.start].token, name) { return -1, 0, false; }
    let depth = parameter_array_depth(checker, source, at, name);
    if depth >= 0 { return at, depth, true; }
    let token = nodes[outer.start].token;
    let direct = parameter_array_depth(checker, source, at, source[token.start..token.end]);
    if direct < 0 { return -1, 0, false; }
    return at, direct, false;
}

fn check_outer_bound_assignment(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                                target: Span, value: i64, offset: i64) -> bool {
    if target.start + 2 != target.end || checker.expressions[ungroup(checker.expressions, value)].kind != ExpressionKind.Leaf {
        return false;
    }
    let right, from, constrained = outer_bound_parameter(checker, source, target);
    if right < 0 { return false; }
    let first, last, _ = expression_annotation(checker, source, checker.declarations, checker.expressions, owner, value);
    if first < 0 || first >= last { return false; }
    let input = Span { start: first, end: last };
    let left, to, _ = outer_bound_parameter(checker, source, input);
    if left < 0 { return false; }
    let nodes = checker.type_members;
    let a = nodes[first + 1].token;
    let b = nodes[target.start + 1].token;
    if from == to && spells(source, a, source[b.start..b.end]) { return false; }
    var supplied = Diagnostics {};
    var required = Diagnostics {};
    if !append_jsx_prop_annotation(checker, source, checker.declarations, input, false, supplied) ||
       !append_jsx_prop_annotation(checker, source, checker.declarations, target, false, required) { return false; }
    report_assignment_difference(checker, source, path, offset, supplied.text, required.text, false);
    let message = checker.diagnostics;
    append_parameter_conflict(source, nodes[left].token, nodes[right].token, message);
    // The target's parameter flows into the source signature. Preserve U
    // in the first failure, then show its bound once the arrays are peeled.
    let shared = if from < to { from } else { to };
    let lines = if constrained && from == shared { shared + 2 } else { shared + 1 };
    for line in lines {
        let level = if line > shared { shared } else { line };
        for _ in 4 + line * 2 { message.text.push(' '); }
        message.text.append("Type '");
        append_token(source, if constrained && line <= shared { nodes[right + 1].token } else { b }, message.text);
        for _ in from - level { message.text.append("[]"); }
        message.text.append("' is not assignable to type '");
        append_token(source, a, message.text);
        for _ in to - level { message.text.append("[]"); }
        message.text.append("'.\n");
    }
    return true;
}

// A single target signature can match any public overload. If every
// overload fails, the first one supplies the diagnostic detail.
fn check_declared_signature_assignment(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                                       value: i64, target: CallableAnnotation, construct: bool, offset: i64) -> bool {
    let nodes = checker.type_members;
    let at = target.parameters.start;
    if target.generic_count != 0 || at >= target.parameters.end || nodes[at].end != target.parameters.end ||
       nodes[at].optional || nodes[at].rest || spells(source, nodes[at].token, "this") ||
       !signature_atom(checker, Span { start: at + 1, end: target.parameters.end }) ||
       !signature_atom(checker, target.returns) || primitive_type(source, nodes[at + 1].token) == TYPE_UNKNOWN {
        return false;
    }
    let expressions = checker.expressions;
    var signatures = Span { start: -1, end: -1 };
    var local = -1;
    if construct {
        local = class_value_origin(checker, source, expressions, owner, value) - checker.declaration_base;
        if local < 0 || local >= checker.declarations.len { return false; }
        let class .= checker.declarations[local];
        if !class.class_declaration || class.anonymous || class.generic_count != 0 || class.abstract_start >= 0 { return false; }
        let _, _, overloads = local_constructor(checker, source, checker.declarations, expressions, local);
        signatures = overloads;
    } else {
        let index = result_function_target(checker, source, expressions, owner, value);
        if index < 0 || primitive_type(source, nodes[target.returns.start].token) == TYPE_UNKNOWN { return false; }
        let first = checker.values[index].first_overload;
        signatures.start = if first < 0 { index } else { first };
        signatures.end = if first < 0 || checker.declarations[index].ambient { index + 1 } else { index };
    }
    if signatures.start < 0 || signatures.start >= signatures.end { return false; }
    let first .= checker.declarations[signatures.start];
    var detail = Diagnostics {};
    for i in signatures.start..signatures.end {
        let decl .= checker.declarations[i];
        if !decl.function_declaration || decl.generic_count != 0 || decl.generator || decl.async_function ||
           decl.class_member != construct || decl.namespace_owner != first.namespace_owner ||
           !spells(source, decl.name, source[first.name.start..first.name.end]) ||
           decl.parameter_start + 1 != decl.parameter_end { return false; }
        if construct {
            let visibility, _ = member_modifiers(source, decl.statement_start, decl.name.start);
            if visibility != 0 { return false; }
        } else if !signature_atom(checker, Span { start: decl.type_start, end: decl.type_end }) ||
                  primitive_type(source, nodes[decl.type_start].token) == TYPE_UNKNOWN { return false; }
        let param .= checker.parameters[decl.parameter_start];
        if param.optional || param.rest || param.binding >= 0 || param.default_value >= 0 ||
           spells(source, param.name, "this") || !signature_atom(checker, Span { start: param.type_start, end: param.type_end }) ||
           (primitive_type(source, nodes[param.type_start].token) == TYPE_UNKNOWN &&
            !spells(source, nodes[param.type_start].token, "any")) { return false; }
        var failure = Diagnostics {};
        if !signature_atom_difference(checker, source, at + 1, param.type_start, false, false, true,
                                      failure, false, param.name, nodes[at].token) &&
           (construct || !signature_atom_difference(checker, source, decl.type_start, target.returns.start,
                                                    false, false, false, failure)) { return false; }
        if i == signatures.start { detail.text.append(failure.text); }
    }
    var supplied = Diagnostics {};
    var wanted = Diagnostics {};
    if construct {
        supplied.text.append("typeof ");
        append_token(source, checker.declarations[local].name, supplied.text);
        wanted.text.append("new ");
    } else if !append_declared_overloads(checker, source, signatures, supplied) { return false; }
    let _, count = append_simple_signature(checker, source, target, wanted);
    if count < 0 { return false; }
    report_assignment_difference(checker, source, path, offset, supplied.text, wanted.text, false);
    checker.diagnostics.text.append(detail.text);
    return true;
}

fn conditional_arrow_arm(checker: Checker&, source: const u8[:], index: i64,
                         contextual: i64 = -1) -> i64, u8 {
    let expressions = checker.expressions;
    let arrow .= expressions[index];
    if arrow.kind != ExpressionKind.Arrow || arrow.right < 0 || arrow.async_function ||
       arrow.generic_start != arrow.generic_end || arrow.type_start < arrow.type_end { return -1, TYPE_UNKNOWN; }
    let input .= expressions[arrow.right];
    if contextual >= 0 && (input.left != input.alternate || arrow.body >= 0) { return -1, TYPE_UNKNOWN; }
    let span = if contextual >= 0 { Span { start: contextual, end: contextual + 1 } }
               else { Span { start: input.left, end: input.alternate } };
    if input.right >= 0 || input.rest || input.optional || input.default_value >= 0 || input.binding >= 0 ||
       !signature_atom(checker, span) { return -1, TYPE_UNKNOWN; }
    if arrow.body >= 0 && checker.statements[arrow.body].child < 0 { return span.start, TYPE_VOID; }
    if contextual < 0 {
        let inferred = simple_arrow_result(checker, source, arrow);
        if inferred != TYPE_UNKNOWN { return span.start, inferred; }
    }
    let returned = sole_return_expression(checker, arrow);
    if returned < 0 { return -1, TYPE_UNKNOWN; }
    let value .= expressions[ungroup(expressions, returned)];
    if value.kind != ExpressionKind.Property || value.optional { return -1, TYPE_UNKNOWN; }
    let root .= expressions[ungroup(expressions, value.left)];
    if root.kind != ExpressionKind.Leaf || !spells(source, root.token, object_member_name(source, input.token)) {
        return -1, TYPE_UNKNOWN;
    }
    let origin, _ = class_annotation_origin(checker, source, span.start, span.end);
    if comparison_class(checker, source, origin, span) < 0 { return -1, TYPE_UNKNOWN; }
    collect_class_members(checker, origin);
    for &member in checker.class_members[checker.class_members_range.start..checker.class_members_range.end] {
        if member.static_member || !spells(source, value.token, member.name) { continue; }
        let types = class_field_primitive(checker, source, member.declaration);
        if types == TYPE_UNKNOWN || scan_spells(source, checker.all_declarations[member.declaration].name.end, "?") { break; }
        return span.start, types;
    }
    return -1, TYPE_UNKNOWN;
}

fn append_choice_signature(source: const u8[:], parameter: Token, input: Token, result: u8, out: Diagnostics&) {
    out.text.push('(');
    append_token(source, parameter, out.text);
    out.text.append(": ");
    append_token(source, input, out.text);
    out.text.append(") => ");
    append_type(out, result);
}

// For two contextually typed projections the assigning expression is
// the union of the arrow signatures. Elaborate just the first failing
// signature, collapsing equal results to one function type.
fn check_contextual_choice(checker: Checker&, source: const u8[:], path: const u8[:], target: CallableAnnotation,
                           choice: const Expression&, index: i64, offset: i64, expected: u8) -> bool {
    let at = target.parameters.start;
    if at + 2 != target.parameters.end || checker.type_members[at].end != at + 2 { return false; }
    let expressions = checker.expressions;
    let a = ungroup(expressions, choice.right);
    let b = ungroup(expressions, choice.alternate);
    if a != index && b != index { return false; }
    let _, first = conditional_arrow_arm(checker, source, a, at + 1);
    let _, second = conditional_arrow_arm(checker, source, b, at + 1);
    if first == TYPE_UNKNOWN || second == TYPE_UNKNOWN || first == TYPE_NEVER || second == TYPE_NEVER { return false; }
    let left = !assignable(first, expected, checker.strict_null_checks);
    if !left && assignable(second, expected, checker.strict_null_checks) { return false; }
    let input = checker.type_members[at + 1].token;
    var wanted = Diagnostics {};
    let _, size = append_simple_signature(checker, source, target, wanted);
    if size != 1 { return false; }
    if index != (if left { a } else { b }) { return true; }
    var lhs = Diagnostics {};
    var rhs = Diagnostics {};
    append_choice_signature(source, expressions[expressions[a].right].token, input, first, lhs);
    append_choice_signature(source, expressions[expressions[b].right].token, input, second, rhs);
    let message = checker.diagnostics;
    if first == second {
        report_assignment_difference(checker, source, path, offset, lhs.text, wanted.text, false);
    } else {
        var union = Diagnostics {};
        union.text.push('(');
        union.text.append(lhs.text);
        union.text.append(") | (");
        union.text.append(rhs.text);
        union.text.push(')');
        report_assignment_difference(checker, source, path, offset, union.text, wanted.text, false);
        message.text.append("  Type '");
        message.text.append(if left { lhs.text[..] } else { rhs.text[..] });
        message.text.append("' is not assignable to type '");
        message.text.append(wanted.text);
        message.text.append("'.\n  ");
    }
    message.text.append("  Type '");
    append_type(message, if left { first } else { second });
    message.text.append("' is not assignable to type '");
    append_type(message, expected);
    message.text.append("'.\n");
    return true;
}

// Disjoint input domains keep both signatures in the conditional's
// union. A void target ignores return values for assignability but the
// diagnostic still displays each arm's inferred return type.
fn check_conditional_arrows(checker: Checker&, source: const u8[:], path: const u8[:], target: CallableAnnotation,
                            value: const Expression&, offset: i64) -> bool {
    let nodes = checker.type_members;
    let at = target.parameters.start;
    if value.kind != ExpressionKind.Conditional || target.generic_count != 0 ||
       !signature_atom(checker, target.returns) || !spells(source, nodes[target.returns.start].token, "void") ||
       at >= target.parameters.end || nodes[at].end != target.parameters.end || nodes[at].optional || nodes[at].rest ||
       spells(source, nodes[at].token, "this") || !signature_atom(checker, Span { start: at + 1, end: target.parameters.end }) {
        return false;
    }
    let expressions = checker.expressions;
    let a = ungroup(expressions, value.right);
    let b = ungroup(expressions, value.alternate);
    let x, first = conditional_arrow_arm(checker, source, a);
    if x < 0 { return false; }
    let y, second = conditional_arrow_arm(checker, source, b);
    if y < 0 { return false; }
    let expected = at + 1;
    // A numeric callback cannot consume an arbitrary Object. Under
    // strict parameter checking the wider sibling does not repair it.
    let wide = if spells(source, nodes[x].token, "number") { y } else { x };
    let numeric = checker.strict_function_types && spells(source, nodes[wide].token, "Object") &&
                  unshadowed_standard_type(checker, source, nodes[wide].token) &&
                  spells(source, nodes[if wide == x { y } else { x }].token, "number") &&
                  (spells(source, nodes[expected].token, "Object") || spells(source, nodes[expected].token, "object"));
    if !numeric && (!incompatible_signature_atom(checker, source, x, y) ||
       !incompatible_signature_atom(checker, source, y, x)) { return false; }
    let left = if numeric { spells(source, nodes[x].token, "number") }
               else { incompatible_signature_atom(checker, source, expected, x) &&
                      (checker.strict_function_types || incompatible_signature_atom(checker, source, x, expected)) };
    if !left && !numeric && (!incompatible_signature_atom(checker, source, expected, y) ||
       (!checker.strict_function_types && !incompatible_signature_atom(checker, source, y, expected))) { return false; }
    let failed = if left { x } else { y };
    var fields = ClassFieldComparison {};
    if primitive_type(source, nodes[failed].token) == TYPE_UNKNOWN {
        let from, _ = class_annotation_origin(checker, source, expected, expected + 1);
        let to, _ = class_annotation_origin(checker, source, failed, failed + 1);
        if from < 0 || to < 0 { return false; }
        fields = compare_class_fields(checker, source, from, to);
        if fields.count != 1 { return false; }
    }
    var lhs = Diagnostics {};
    var rhs = Diagnostics {};
    var wanted = Diagnostics {};
    var supplied = Diagnostics {};
    let _, size = append_simple_signature(checker, source, target, wanted);
    if size != 1 { return false; }
    append_choice_signature(source, expressions[expressions[a].right].token, nodes[x].token, first, lhs);
    append_choice_signature(source, expressions[expressions[b].right].token, nodes[y].token, second, rhs);
    supplied.text.push('(');
    supplied.text.append(lhs.text);
    supplied.text.append(") | (");
    supplied.text.append(rhs.text);
    supplied.text.push(')');
    report_assignment_difference(checker, source, path, offset, supplied.text, wanted.text, false);
    checker.diagnostics.text.append("  Type '");
    checker.diagnostics.text.append(if left { lhs.text[..] } else { rhs.text[..] });
    checker.diagnostics.text.append("' is not assignable to type '");
    checker.diagnostics.text.append(wanted.text);
    checker.diagnostics.text.append("'.\n  ");
    let input = expressions[if left { a } else { b }].right;
    append_parameter_conflict(source, expressions[input].token, nodes[at].token, checker.diagnostics);
    let actual_name = object_member_name(source, nodes[expected].token);
    let required_name = object_member_name(source, nodes[failed].token);
    if fields.count == 1 {
        checker.diagnostics.text.append("    ");
        report_missing_required_properties(checker.diagnostics, path, checker.position, actual_name, required_name,
                                           source, fields.missing[..1], 0, true);
    } else {
        checker.diagnostics.text.append("      Type '");
        checker.diagnostics.text.append(actual_name);
        checker.diagnostics.text.append("' is not assignable to type '");
        checker.diagnostics.text.append(required_name);
        checker.diagnostics.text.append("'.\n");
    }
    return true;
}

fn single_template_parameter(checker: Checker&, source: const u8[:], span: Span, name: Token) -> bool {
    if span.start + 2 != span.end { return false; }
    let head .= checker.type_members[span.start];
    let hole .= checker.type_members[span.start + 1];
    if head.kind != TypeSyntaxKind.Template || head.keyof || head.base_end != span.end ||
       !signature_atom(checker, Span { start: span.start + 1, end: span.end }) ||
       !spells(source, hole.token, object_member_name(source, name)) ||
       template_delimiter(source, head.token.end) != head.token.end { return false; }
    let close = scan(source, hole.token.end);
    return spells(source, close, "}") && close.end < source.len && source[close.end] == '`';
}

fn template_signature_keys(checker: Checker&, source: const u8[:], signature: CallableAnnotation,
                           keys: Token[>..<]&, display: Diagnostics&) -> bool {
    let nodes = checker.type_members;
    let p = signature.parameters.start;
    let g = signature.generics.start;
    if p + 3 != signature.parameters.end || nodes[p].end != p + 3 || nodes[p].optional || nodes[p].rest ||
       spells(source, nodes[p].token, "this") || nodes[g].base_end != nodes[g].end ||
       !single_template_parameter(checker, source, Span { start: p + 1, end: p + 3 }, nodes[g].token) { return false; }
    return template_constraint_keys(checker, source, parameter_constraint(checker, g), keys, display);
}

fn template_constraint_keys(checker: Checker&, source: const u8[:], constraint: Span,
                            keys: Token[>..<]&, display: Diagnostics&) -> bool {
    let nodes = checker.type_members;
    for at in constraint.start..constraint.end {
        let item .= nodes[at];
        if item.intersection || item.end != at + 1 || item.kind != TypeSyntaxKind.Name || item.keyof ||
           (item.token.kind != TokenKind.Number && item.token.kind != TokenKind.String) ||
           !plain_discriminant_literal(source, item.token) { return false; }
        keys.push(item.token);
    }
    return keys.len > 0 && append_sorted_string_literals(source, keys, display);
}

fn append_parameter_template(source: const u8[:], name: Token, display: Diagnostics&) {
    display.text.append("`${");
    append_token(source, name, display.text);
    display.text.append("}`");
}

fn template_index_includes_any(checker: Checker&, source: const u8[:], at: i64, keys: const Token[:]) -> bool {
    let first, last = object_member_span(checker, source, checker.declarations, at, at + 1);
    for key in keys {
        let start, end = own_property_annotation(checker, source, object_member_name(source, key), first, last);
        if signature_atom(checker, Span { start: start, end: end }) &&
           spells(source, checker.type_members[start].token, "any") { return true; }
    }
    return false;
}

// Comparing M[K] with M[`${K}`] only needs a key relation when selecting
// a different property can actually change the result.
fn template_index_depends_on_key(checker: Checker&, source: const u8[:], input: Span, output: Span,
                                 parameter: Token, keys: const Token[:]) -> bool {
    let nodes = checker.type_members;
    let at = output.start;
    if input.start + 3 != input.end || at + 4 != output.end || keys.len < 2 ||
       nodes[at].kind != TypeSyntaxKind.Name || nodes[at].keyof || nodes[at].base_end != at + 1 ||
       !spells(source, nodes[at].token, object_member_name(source, nodes[input.start].token)) ||
       nodes[at + 1].kind != TypeSyntaxKind.IndexSuffix ||
       !single_template_parameter(checker, source, Span { start: at + 2, end: output.end }, parameter) { return false; }
    let first, last = object_member_span(checker, source, checker.declarations, at, at + 1);
    var prior = -1;
    var different = false;
    for key in keys {
        if key.kind != TokenKind.String { return false; }
        let start, end = own_property_annotation(checker, source, object_member_name(source, key), first, last);
        if !signature_atom(checker, Span { start: start, end: end }) { return false; }
        let token = nodes[start].token;
        if spells(source, token, "any") { continue; }
        let literal = plain_discriminant_literal(source, token);
        if !literal && !contains_sorted_name("boolean number string", object_member_name(source, token)) { return false; }
        if prior >= 0 {
            let other = nodes[prior].token;
            if literal != plain_discriminant_literal(source, other) { return false; }
            if literal {
                if !discriminant_literal_equal(source, token, other) { different = true; }
            } else if !spells(source, other, object_member_name(source, token)) { different = true; }
        }
        prior = start;
    }
    return different;
}

fn append_template_key_detail(message: Diagnostics&, template: const u8[:], domain: const u8[:],
                               first: const u8[:], indent: const u8[:]) {
    message.text.append(indent);
    append_assignment_detail(message, domain, template);
    if first.len < domain.len {
        message.text.append(indent);
        message.text.append("  ");
        append_assignment_detail(message, first, template);
    }
}

// Contextual instantiation uses the target parameter when its bound fits.
// Otherwise the source falls back to its own constraint. Compare the resulting
// string keys, retaining the declared constraint order in the outer signature.
fn check_template_signature(checker: Checker&, source: const u8[:], path: const u8[:], offset: i64, value: i64,
                            target: Span, signature: CallableAnnotation, expected: CallableAnnotation) -> bool {
    var accepted: Token[>..<] = [];
    var required: Token[>..<] = [];
    var left = Diagnostics {};
    var right = Diagnostics {};
    if !template_signature_keys(checker, source, signature, accepted, left) ||
       !template_signature_keys(checker, source, expected, required, right) { return false; }
    var missing = Diagnostics {};
    for key in required {
        var found = false;
        for item in accepted {
            if object_member_name(source, item) == object_member_name(source, key) { found = true; break; }
        }
        if !found {
            if !append_jsx_string_literal(source, key, missing) { return false; }
            break;
        }
    }
    let nodes = checker.type_members;
    let generic = nodes[expected.generics.start].token;
    if missing.text.len == 0 {
        for key in accepted { if key.kind != TokenKind.String { return false; } }
        if !template_index_depends_on_key(checker, source, signature.returns, expected.returns, generic, required) {
            return false;
        }
    }
    let constraint = parameter_constraint(checker, signature.generics.start);
    var bound = Diagnostics {};
    for at in constraint.start..constraint.end {
        if at > constraint.start { bound.text.append(" | "); }
        if !append_signature_atom(checker, source, Span { start: at, end: at + 1 }, bound) { return false; }
    }
    var supplied = Diagnostics {};
    if !append_signature_generics(checker, source, signature.generics, supplied, bound.text) { return false; }
    let param = nodes[signature.parameters.start].token;
    let name = nodes[signature.generics.start].token;
    supplied.text.push('(');
    append_token(source, param, supplied.text);
    supplied.text.append(": ");
    append_parameter_template(source, name, supplied);
    supplied.text.append(") => ");
    let ret = signature.returns.start;
    if ret + 3 == signature.returns.end && nodes[ret].kind == TypeSyntaxKind.Name && !nodes[ret].keyof &&
       nodes[ret].base_end == ret + 1 && nodes[ret + 1].kind == TypeSyntaxKind.IndexSuffix &&
       signature_atom(checker, Span { start: ret + 2, end: ret + 3 }) &&
       spells(source, nodes[ret + 2].token, object_member_name(source, name)) {
        append_token(source, nodes[ret].token, supplied.text);
        supplied.text.push('[');
        append_token(source, name, supplied.text);
        supplied.text.push(']');
    } else if !append_signature_atom(checker, source, signature.returns, supplied) { return false; }
    var argument = Diagnostics {};
    append_parameter_template(source, generic, argument);
    // An any-valued source index makes the signature's erased return any.
    // In this case TypeScript attaches the error to the function expression.
    let erased_any = missing.text.len == 0 && template_index_includes_any(checker, source, ret, accepted);
    let position = if erased_any && value >= 0 { checker.expressions[value].token.start } else { offset };
    report_assignment_difference(checker, source, path, position, supplied.text,
                                 object_member_name(source, nodes[target.start].token), false);
    let message = checker.diagnostics;
    if missing.text.len == 0 {
        let key = object_member_name(source, generic);
        let map_name = object_member_name(source, nodes[ret].token);
        var from = Diagnostics {};
        var to = Diagnostics {};
        from.text.append(map_name);
        from.text.push('[');
        from.text.append(key);
        from.text.push(']');
        to.text.append(map_name);
        to.text.push('[');
        to.text.append(argument.text);
        to.text.push(']');
        append_assignment_detail(message, from.text, to.text);
        message.text.append("  ");
        if erased_any && template_index_includes_any(checker, source, ret, required) {
            append_assignment_detail(message, from.text, "never");
            message.text.append("    ");
            append_assignment_detail(message, "any", "never");
            return true;
        }
        append_assignment_detail(message, key, argument.text);
        var first = Diagnostics {};
        append_jsx_string_literal(source, required[0], first);
        append_template_key_detail(message, argument.text, right.text, first.text, "    ");
        return true;
    }
    append_parameter_conflict(source, param, nodes[expected.parameters.start].token, message);
    message.text.append("  ");
    append_assignment_detail(message, argument.text, left.text);
    message.text.append("    ");
    append_assignment_detail(message, right.text, left.text);
    if right.text.len != missing.text.len {
        message.text.append("      ");
        append_assignment_detail(message, missing.text, left.text);
    }
    return true;
}

// A rest parameter of type never rejects the entire parameter tuple.
// A single array rest supplies the array itself, without a tuple wrapper.
fn append_rest_tuple(checker: Checker&, source: const u8[:], parameters: Span, tuple: Diagnostics&) -> bool {
    let nodes = checker.type_members;
    if parameters.start >= parameters.end { return false; }
    if nodes[parameters.start].rest {
        let item = Span { start: parameters.start + 1, end: parameters.end };
        return item.start < item.end && nodes[item.end - 1].kind == TypeSyntaxKind.ArraySuffix &&
               append_jsx_prop_annotation(checker, source, checker.declarations, item, false, tuple);
    }
    tuple.text.push('[');
    var at = parameters.start;
    while at < parameters.end {
        let param .= nodes[at];
        let item = Span { start: at + 1, end: param.end };
        if param.initialized || spells(source, param.token, "this") || item.start >= item.end { return false; }
        if at != parameters.start { tuple.text.append(", "); }
        if param.rest && (param.end != parameters.end || never_rest_type(checker, source, item.start, item.end)) {
            return false;
        }
        if !append_signature_parameter(checker, source, checker.declarations, at, tuple, 24) { return false; }
        at = param.end;
    }
    tuple.text.push(']');
    return true;
}

fn check_never_rest_assignment(checker: Checker&, source: const u8[:], path: const u8[:], offset: i64,
                               argument: bool, input: Span, target: Span, signature: CallableAnnotation,
                               expected: CallableAnnotation) -> bool {
    let nodes = checker.type_members;
    let x = signature.parameters.start;
    let y = expected.parameters.start;
    if x >= signature.parameters.end || y >= expected.parameters.end ||
       nodes[input.start].kind != TypeSyntaxKind.Function || nodes[target.start].kind != TypeSyntaxKind.Function {
        return false;
    }
    // Callback inputs reverse the parameter comparison once more. Even
    // bivariant outer signatures must accept the callback's full argument list.
    let nested = !nodes[x].rest && !nodes[y].rest && !nodes[x].optional && !nodes[y].optional &&
                 nodes[x].end == signature.parameters.end && nodes[y].end == expected.parameters.end &&
                 x + 1 < nodes[x].end && y + 1 < nodes[y].end &&
                 nodes[x + 1].kind == TypeSyntaxKind.Function && nodes[y + 1].kind == TypeSyntaxKind.Function &&
                 !spells(source, nodes[x + 1].token, "new") && !spells(source, nodes[y + 1].token, "new");
    var accepts = signature.parameters;
    var supplied = expected.parameters;
    if nested {
        accepts = callable_annotation(checker, source, y + 1, nodes[y].end).parameters;
        supplied = callable_annotation(checker, source, x + 1, nodes[x].end).parameters;
    } else if !checker.strict_function_types { return false; }
    let rest = accepts.start;
    if rest + 2 != accepts.end || !nodes[rest].rest || nodes[rest].end != accepts.end ||
       !signature_atom(checker, Span { start: rest + 1, end: accepts.end }) ||
       !spells(source, nodes[rest + 1].token, "never") { return false; }
    var tuple = Diagnostics {};
    var left = Diagnostics {};
    var right = Diagnostics {};
    if !append_rest_tuple(checker, source, supplied, tuple) ||
       !append_jsx_prop_annotation(checker, source, checker.declarations, input, false, left) ||
       !append_jsx_prop_annotation(checker, source, checker.declarations, target, false, right) { return false; }
    report_assignment_difference(checker, source, path, offset, left.text, right.text, argument);
    let message = checker.diagnostics;
    if nested {
        append_parameter_conflict(source, nodes[x].token, nodes[y].token, message);
        message.text.append("  ");
    }
    append_parameter_conflict(source, nodes[rest].token, nodes[supplied.start].token, message);
    message.text.append(if nested { "    " } else { "  " });
    append_assignment_detail(message, tuple.text, "never");
    return true;
}

// A class expression can satisfy the construct signature and an arrow can
// satisfy the call signature. Select the corresponding explanation only
// when no other constituent could accept the value.
fn check_invokable_union(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                         target: Span, value: i64, offset: i64) -> bool {
    let expressions = checker.expressions;
    let node .= expressions[ungroup(expressions, value)];
    if node.kind != ExpressionKind.Class && node.kind != ExpressionKind.Arrow { return false; }
    let nodes = checker.type_members;
    var parts: AssignmentRecord[>..<] = [];
    var call = AssignmentRecord {};
    var construct = AssignmentRecord {};
    var next = target.start;
    while next < target.end {
        let part .= nodes[next];
        if part.intersection || part.end <= next || part.end > target.end ||
           (part.kind != TypeSyntaxKind.Name && part.kind != TypeSyntaxKind.Generic) { return false; }
        let record = annotated_record(checker, source, owner, next, part.end);
        if record.interface_index < 0 || record.fields.start >= record.fields.end ||
           merged_assignment_record(checker, source, record) { return false; }
        let member .= nodes[record.fields.start];
        if member.kind == TypeSyntaxKind.Function && member.end == record.fields.end {
            if spells(source, member.token, "new") {
                if construct.site >= 0 || part.kind != TypeSyntaxKind.Name { return false; }
                construct = record;
            } else {
                if call.site >= 0 { return false; }
                call = record;
            }
        } else {
            if !declared_weak_object(checker, owner, Span { start: next, end: part.end }) { return false; }
            var at = record.fields.start;
            while at < record.fields.end {
                let field .= nodes[at];
                if field.kind != TypeSyntaxKind.ObjectProperty || !field.optional { return false; }
                let name = object_member_name(source, field.token);
                if object_prototype_property(name) || contains_sorted_name("apply arguments bind call caller length name prototype", name) {
                    return false;
                }
                if node.kind == ExpressionKind.Class {
                    for &item in local_class_members(checker, node.alternate) {
                        if item.static_member && object_member_name(source, item.name) == name { return false; }
                    }
                }
                at = field.end;
            }
        }
        parts.push(record);
        next = part.end;
    }
    if call.site < 0 || construct.site < 0 { return false; }
    sort(parts) { a, b => compare(object_member_name(source, nodes[a.site].token), object_member_name(source, nodes[b.site].token)) < 0 }
    var display = Diagnostics {};
    for &part in parts {
        if display.text.len > 0 { display.text.append(" | "); }
        if !append_assignment_record(checker, source, part, display) { return false; }
    }
    if node.kind == ExpressionKind.Class {
        let expected, constructor, abstract = assignment_signature(checker, source, construct.fields);
        if !constructor || abstract || expected.parameters.start != expected.parameters.end { return false; }
        return check_class_expression_result(checker, source, path, owner,
            Span { start: construct.site, end: construct.site + 1 }, value, expected, false, offset, false,
            display.text, parts.len > 2);
    }
    if node.right < 0 || node.generic_start < node.generic_end { return false; }
    let item .= expressions[node.right];
    if item.right >= 0 || item.optional || item.rest || item.binding >= 0 || item.default_value >= 0 ||
       !signature_atom(checker, Span { start: item.left, end: item.alternate }) { return false; }
    let signature = callable_annotation(checker, source, call.fields.start, call.fields.end);
    if signature.generic_count != 0 || signature.parameters.start >= signature.parameters.end ||
       !signature_atom(checker, signature.returns) || !spells(source, nodes[signature.returns.start].token, "void") { return false; }
    let formal .= nodes[signature.parameters.start];
    if formal.end != signature.parameters.end || formal.rest || formal.optional { return false; }
    var input = Span { start: signature.parameters.start + 1, end: formal.end };
    let ordinal = type_parameter_index(source, nodes, call.parameters, input);
    if ordinal >= 0 { input = ambient_callback_alias_argument(nodes, call.site, call.parameters, ordinal); }
    var detail = Diagnostics {};
    if !signature_atom(checker, input) ||
       !signature_atom_difference(checker, source, input.start, item.left, false, false, true, detail, false,
                                  item.token, formal.token) { return false; }
    var actual = Diagnostics {};
    var wanted = Diagnostics {};
    if !append_function_value(checker, source, owner, value, actual) ||
       !append_assignment_record(checker, source, call, wanted) { return false; }
    report_assignment_difference(checker, source, path, offset, actual.text, display.text, false);
    append_assignment_detail(checker.diagnostics, actual.text, wanted.text);
    var line = true;
    for ch in detail.text {
        if line { checker.diagnostics.text.append("  "); }
        checker.diagnostics.text.push(ch);
        line = ch == '\n';
    }
    return true;
}

fn check_signature_assignment(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                               target: Span, value: i64, actual: u8, offset: i64, argument: bool = false,
                               element: Span = Span { start: 0, end: 0 }) -> bool {
    if target.start >= target.end { return false; }
    if !argument && actual == TYPE_UNKNOWN && owner >= 0 && value >= 0 && element.start == element.end &&
       checker.type_members[target.start].end < target.end &&
       check_invokable_union(checker, source, path, owner, target, value, offset) { return true; }
    if !argument && actual == TYPE_UNKNOWN && owner >= 0 && value >= 0 && element.start == element.end &&
       checker.type_members[target.start].kind == TypeSyntaxKind.Generic {
        if check_callback_alias_result(checker, source, path, owner, target, value, offset) ||
           check_outer_bound_assignment(checker, source, path, owner, target, value, offset) { return true; }
    }
    if argument && actual == TYPE_UNKNOWN && value >= 0 && owner >= 0 && checker.type_members[target.start].kind == TypeSyntaxKind.Object &&
       check_callback_array_results(checker, source, path, owner, target, value) { return true; }
    if actual == TYPE_UNKNOWN && value >= 0 && owner >= 0 && element.start == element.end &&
       check_record_signature_target(checker, source, path, owner, target, value, offset, argument) { return true; }
    var expected, construct, abstract_target = assignment_signature(checker, source, target);
    if !argument && !construct && actual == TYPE_UNKNOWN && owner >= 0 && value >= 0 && element.start == element.end &&
       checker.type_members[target.start].kind == TypeSyntaxKind.Function &&
       check_conditional_arrows(checker, source, path, expected, checker.expressions[ungroup(checker.expressions, value)], offset) {
        return true;
    }
    if !argument && actual == TYPE_UNKNOWN && owner >= 0 && value >= 0 && element.start == element.end &&
       checker.type_members[target.start].kind == TypeSyntaxKind.Function && !abstract_target &&
       checker.expressions[ungroup(checker.expressions, value)].kind == ExpressionKind.Leaf &&
       check_declared_signature_assignment(checker, source, path, owner, value, expected, construct, offset) { return true; }
    if expected.returns.start == expected.returns.end && !argument && actual == TYPE_UNKNOWN &&
       value >= 0 && owner >= 0 && element.start == element.end && signature_atom(checker, target) {
        let missing = factory_constructor(checker, source, owner, target, value);
        if missing.start < missing.end {
            expected, construct, abstract_target = assignment_signature(checker, source, missing);
        }
    }
    if construct && actual == TYPE_UNKNOWN && value >= 0 && owner >= 0 &&
       check_class_expression_result(checker, source, path, owner, target, value, expected,
                                     abstract_target, offset, argument) { return true; }
    if actual == TYPE_UNKNOWN && value >= 0 && owner >= 0 && checker.has_class_binding &&
       (construct || checker.type_members[target.start].kind == TypeSyntaxKind.Query) &&
       check_constructor_assignment(checker, source, path, owner, target, value, expected, !construct,
                                    abstract_target, offset, argument) { return true; }
    if expected.returns.start >= expected.returns.end {
        return actual == TYPE_UNKNOWN && check_noncallable_target(checker, source, path, owner, target, value, offset, argument);
    }
    if actual == TYPE_UNKNOWN && value >= 0 && owner >= 0 && checker.has_class_binding &&
       !argument && !construct && element.start == element.end &&
       checker.type_members[target.start].kind == TypeSyntaxKind.Function &&
       check_instance_constructor_signature(checker, source, path, owner, value, expected, offset) { return true; }
    var signature = CallableAnnotation {};
    var constructor = false;
    var abstract_source = false;
    var input = element;
    var function_value = -1;
    if actual == TYPE_UNKNOWN {
        if input.start >= input.end {
            if value < 0 { return false; }
            let expression .= checker.expressions[ungroup(checker.expressions, value)];
            if !construct && expression.kind == ExpressionKind.Call && checker.type_members[target.start].kind == TypeSyntaxKind.Function {
                return check_generator_call_assignment(checker, source, path, owner, target, expression, offset, argument);
            }
            if construct && expression.kind == ExpressionKind.Arrow { function_value = value; }
            else if argument && expression.kind == ExpressionKind.Arrow && checker.type_members[target.start].kind == TypeSyntaxKind.Function {
                return check_returned_callback_argument(checker, source, path, owner, value, expected, offset);
            }
            else if !argument && expression.kind == ExpressionKind.Arrow && checker.type_members[target.start].kind == TypeSyntaxKind.Function {
                if expression.generator && owner >= 0 && check_iterable_generator(checker, source, path, owner, expected,
                                                                                expression, offset) { return true; }
                return check_callable_parameter_write(checker, source, path, owner, expected, value, offset);
            }
            else {
                if expression.kind != ExpressionKind.Leaf && expression.kind != ExpressionKind.Property { return false; }
                let first, last, initializer = expression_annotation(checker, source, checker.declarations, checker.expressions, owner, value);
                input = Span { start: first, end: last };
                if !construct && first == last && expression.kind == ExpressionKind.Leaf &&
                   checker.type_members[target.start].kind == TypeSyntaxKind.Function &&
                   (check_named_callback(checker, source, path, owner, value, initializer, expected, offset, argument) ||
                    (argument && check_returned_callback_argument(checker, source, path, owner, value, expected, offset))) {
                    return true;
                }
                if construct && first == last { function_value = if initializer >= 0 { initializer } else { value }; }
            }
        }
    }
    let without_signature = if actual == TYPE_UNKNOWN && function_value < 0 {
        standard_signature_input(checker, source, owner, value, input)
    } else { "" };
    if actual == TYPE_UNKNOWN && function_value < 0 {
        let resolved, creates, abstract_input = assignment_signature(checker, source, input);
        if resolved.returns.start >= resolved.returns.end && without_signature.len == 0 { return false; }
        signature = resolved;
        constructor = creates;
        abstract_source = abstract_input;
        if !construct && !constructor && signature.generic_count == 0 && expected.generic_count == 0 &&
           check_never_rest_assignment(checker, source, path, offset, argument, input, target, signature, expected) {
            return true;
        }
        if !argument && !construct && !constructor && signature.generic_count == 1 && expected.generic_count == 1 &&
           checker.type_members[input.start].kind == TypeSyntaxKind.GenericFunction &&
           checker.type_members[target.start].kind == TypeSyntaxKind.GenericFunction &&
           (check_recursive_signature(checker, source, path, owner, offset, signature, expected) ||
            check_conditional_signature(checker, source, path, offset, signature, expected)) { return true; }
        if !construct && !constructor && signature.generic_count == 1 && expected.generic_count == 1 &&
           ((!argument && signature_atom(checker, target) && checker.type_members[input.start].kind == TypeSyntaxKind.GenericFunction &&
             check_template_signature(checker, source, path, offset, value, target, signature, expected)) ||
            check_generic_rest_assignment(checker, source, path, offset, argument, input, target, signature, expected) ||
            check_mapped_signature_assignment(checker, source, path, offset, argument, input, target, signature, expected)) {
            return true;
        }
    }
    if checker.has_enum_bindings && value >= 0 && (actual == TYPE_NUMBER || actual == TYPE_STRING) {
        let first, last, _ = expression_annotation(checker, source, checker.declarations, checker.expressions, owner, value);
        input = Span { start: first, end: last };
    }
    var wanted = Diagnostics {};
    if construct { wanted.text.append(if abstract_target { "abstract new " } else { "new " }); }
    let records = signature.generic_count > 0 && expected.generic_count > 0 &&
                  construct == constructor && abstract_source == abstract_target &&
                  expected.parameters.start + 1 < expected.parameters.end &&
                  checker.type_members[expected.parameters.start + 1].kind == TypeSyntaxKind.Object;
    let callbacks = !construct && !constructor && returns_simple_callback(checker, expected) &&
                    returns_simple_callback(checker, signature);
    let _, count = append_simple_signature(checker, source, expected, wanted, false, true, SignatureScope {}, records, callbacks);
    if count < 0 { return false; }
    var supplied = Diagnostics {};
    var detail = Diagnostics {};
    if actual != TYPE_UNKNOWN {
        if actual == TYPE_NEVER || (!checker.strict_null_checks && (actual & ~TYPE_NULLISH) == 0) { return false; }
        if !checker.has_enum_bindings || value < 0 || (actual != TYPE_NUMBER && actual != TYPE_STRING) ||
           !primitive_enum_display(checker, source, owner, ungroup(checker.expressions, value), input, supplied, true) {
            append_type(supplied, actual);
        }
    } else if without_signature.len > 0 {
        supplied.text.append(without_signature);
        if without_signature == "Object" {
            detail.text.append("  The 'Object' type is assignable to very few other types. Did you mean to use the 'any' type instead?\n  ");
        }
        detail.text.append("  Type '");
        detail.text.append(if without_signature == "object" { "{}" } else { without_signature });
        detail.text.append("' provides no match for the signature '");
        if construct { detail.text.append("new "); }
        append_simple_signature(checker, source, expected, detail, true, true);
        detail.text.append("'.\n");
    } else {
        if constructor { supplied.text.append(if abstract_source { "abstract new " } else { "new " }); }
        var minimum = 0;
        var total = 0;
        var depth = 0;
        if function_value >= 0 {
            if !append_function_value(checker, source, owner, function_value, supplied, null, false, construct) { return false; }
        } else {
            if !records && type_parameter_index(source, checker.type_members, expected.generics, expected.returns) >= 0 {
                while !signature_atom(checker, signature.returns) {
                    let result = inference_projection(checker, source, checker.type_members, signature.returns.start, signature.returns.end);
                    if result.kind != InferenceShapeKind.Array { return false; }
                    signature.returns = Span { start: result.start, end: result.end };
                    depth += 1;
                }
            }
            minimum, total = append_simple_signature(checker, source, signature, supplied, false, true, SignatureScope {}, records, callbacks);
            if minimum < 0 { return false; }
            for _ in depth { supplied.text.append("[]"); }
        }
        if signature_atom(checker, input) {
            supplied.text.clear();
            append_token(source, checker.type_members[input.start].token, supplied.text);
        }
        if construct != constructor {
            detail.text.append("  Type '");
            detail.text.append(supplied.text);
            detail.text.append("' provides no match for the signature '");
            if construct { detail.text.append("new "); }
            append_simple_signature(checker, source, expected, detail, true, true);
            detail.text.append("'.\n");
        } else if abstract_source && !abstract_target {
            detail.text.append("  Cannot assign an abstract constructor type to a non-abstract constructor type.\n");
        } else if records {
            if minimum > count || !generic_record_conflict(checker, source, signature, expected, detail) { return false; }
        } else if !signature_parameter_difference(checker, source, signature, expected, minimum, total, count, detail) &&
                  (construct || !repeated_parameter_conflict(checker, source, path, owner, signature, expected, detail)) {
            if callbacks {
                if !returned_signature_difference(checker, source, signature.returns, expected.returns, detail) { return false; }
            } else if depth > 0 {
                if !signature_array_difference(checker, source, signature, expected, depth, detail) { return false; }
            } else if !signature_result_difference(checker, source, signature, expected, detail) { return false; }
        }
    }
    if signature_atom(checker, target) {
        wanted.text.clear();
        append_token(source, checker.type_members[target.start].token, wanted.text);
    }
    // When calling the source would produce the target, point at the
    // function reference, where a missing call can be corrected.
    let returns_target = value >= 0 && !constructor &&
        ((signature_atom(checker, target) && signature_atom(checker, signature.returns) &&
          spells(source, checker.type_members[signature.returns.start].token, wanted.text)) ||
         (callbacks && returned_callback_fits(checker, source, signature.returns, expected, count)));
    let position = if returns_target { expression_start(checker.expressions, value) } else { offset };
    report_assignment_difference(checker, source, path, position, supplied.text, wanted.text, argument);
    checker.diagnostics.text.append(detail.text);
    return true;
}

fn callable_primitive_mismatch(checker: Checker&, source: const u8[:], actual: Span, expected: Span) -> bool {
    if !signature_atom(checker, actual) || !signature_atom(checker, expected) { return false; }
    let a = checker.type_members[actual.start].token;
    let b = checker.type_members[expected.start].token;
    let at = annotation_member_type(source, a);
    let bt = annotation_member_type(source, b);
    if at == TYPE_UNKNOWN || bt == TYPE_UNKNOWN || at == TYPE_NEVER || bt == TYPE_VOID { return false; }
    if !checker.strict_null_checks && (at & TYPE_NULLISH) != 0 { return false; }
    if !assignable(at, bt) { return true; }
    // Widened primitives cannot implement a literal return contract.
    return primitive_type(source, a) != TYPE_UNKNOWN &&
           (b.kind == TokenKind.String || b.kind == TokenKind.Number || spells(source, b, "true") || spells(source, b, "false"));
}

fn append_callable_payload(checker: Checker&, source: const u8[:], span: Span, display: Diagnostics&) -> bool {
    if signature_atom(checker, span) { return append_signature_atom(checker, source, span, display); }
    if span.start < 0 || span.start >= span.end { return false; }
    let syntax .= checker.type_members[span.start];
    if syntax.kind != TypeSyntaxKind.Object || syntax.end != span.end || syntax.base_end != span.end { return false; }
    return append_jsx_object_annotation(checker, source, checker.declarations,
                                        Span { start: span.start + 1, end: span.end }, display, 4);
}

fn append_callable_relation(checker: Checker&, source: const u8[:], actual: Span, expected: Span,
                            indent: const u8[:], detail: Diagnostics&) -> bool {
    detail.text.append(indent);
    detail.text.append("Type '");
    if !append_signature_atom(checker, source, actual, detail) { return false; }
    detail.text.append("' is not assignable to type '");
    if !append_callable_payload(checker, source, expected, detail) { return false; }
    detail.text.append("'.\n");
    return true;
}

fn callable_result_difference(checker: Checker&, source: const u8[:], actual: Span, expected: Span,
                              detail: Diagnostics&) -> bool {
    if callable_primitive_mismatch(checker, source, actual, expected) {
        return append_callable_relation(checker, source, actual, expected, "  ", detail);
    }
    if !signature_atom(checker, actual) || expected.start >= expected.end { return false; }
    let left, left_end = object_member_span(checker, source, checker.declarations, actual.start, actual.end);
    let right, right_end = object_member_span(checker, source, checker.declarations, expected.start, expected.end);
    if left >= left_end || right >= right_end { return false; }
    var index = right;
    while index < right_end {
        let member .= checker.type_members[index];
        if member.kind != TypeSyntaxKind.ObjectProperty || member.optional { return false; }
        let name = object_member_name(source, member.token);
        let first, last = own_property_annotation(checker, source, name, left, left_end);
        if first >= last || checker.type_members[first - 1].optional { return false; }
        let property = Span { start: first, end: last };
        let target = Span { start: index + 1, end: member.end };
        let part = primitive_intersection_failure(checker, source, primitive_type(source, checker.type_members[first].token), target);
        if part.kind != TokenKind.End || callable_primitive_mismatch(checker, source, property, target) {
            if !append_callable_relation(checker, source, actual, expected, "  ", detail) { return false; }
            detail.text.append("    Types of property '");
            detail.text.append(name);
            detail.text.append("' are incompatible.\n");
            if !append_callable_relation(checker, source, property, target, "      ", detail) { return false; }
            if part.kind != TokenKind.End {
                detail.text.append("        Type '");
                append_token(source, checker.type_members[first].token, detail.text);
                detail.text.append("' is not assignable to type '");
                append_token(source, part, detail.text);
                detail.text.append("'.\n");
            }
            return true;
        }
        index = member.end;
    }
    return false;
}

// A required field carrying the type parameter supplies a covariant witness.
// A phantom parameter or a callback consuming it provides no such relationship.
fn callable_result_payload(checker: Checker&, source: const u8[:], outer: Span) -> Span {
    if outer.start + 2 != outer.end { return outer; }
    let outer_type .= checker.type_members[outer.start];
    if outer_type.kind != TypeSyntaxKind.Generic || outer_type.end != outer.end || outer_type.base_end != outer.end ||
       outer_type.arguments != 1 || outer_type.keyof { return outer; }
    let token = outer_type.token;
    let name = source[token.start..token.end];
    let binding = get(checker.aliases, name);
    if binding == null || contains(checker.imports, name) || local_type_alias(checker, name, token.start) >= 0 { return outer; }
    let declaration .= checker.declarations[binding];
    if declaration.generic_count != 1 { return outer; }
    let parameter = checker.type_members[declaration.generic_start].token;
    let first, last = object_member_span(checker, source, checker.declarations, outer.start, outer.end, true);
    var index = first;
    while index < last {
        let field .= checker.type_members[index];
        if field.kind == TypeSyntaxKind.ObjectProperty && !field.optional && field.end == index + 2 &&
           spells(source, checker.type_members[index + 1].token, source[parameter.start..parameter.end]) {
            return Span { start: outer.start + 1, end: outer.end };
        }
        index = field.end;
    }
    return outer;
}

fn append_callable_type(checker: Checker&, source: const u8[:], wrapper: Token, wrapped: bool,
                        inner: Span, substitution: const u8[:], text: Diagnostics&) -> bool {
    if wrapped {
        append_token(source, wrapper, text.text);
        text.text.push('<');
    }
    if substitution.len > 0 { text.text.append(substitution); }
    else if !append_callable_payload(checker, source, inner, text) { return false; }
    if wrapped { text.text.push('>'); }
    return true;
}

// A primitive intersection needs every constituent. Check for a required field
// absent from the primitive before emitting the constituent's incompatibility.
fn primitive_intersection_failure(checker: Checker&, source: const u8[:], primitive: u8, annotation: Span) -> Token {
    let empty = Token { kind: TokenKind.End, start: 0, end: 0, line_break: false };
    if !signature_atom(checker, annotation) || primitive != TYPE_STRING { return empty; }
    let token = checker.type_members[annotation.start].token;
    let name = source[token.start..token.end];
    let entry = get(checker.aliases, name);
    if entry == null || contains(checker.imports, name) || local_type_alias(checker, name, token.start) >= 0 { return empty; }
    let alias .= checker.declarations[entry];
    let start = alias.type_start;
    if !alias.alias || alias.generic_count != 0 || start + 2 != alias.type_end { return empty; }
    let part .= checker.type_members[start + 1];
    if !part.intersection || part.kind != TypeSyntaxKind.Name ||
       primitive_type(source, checker.type_members[start].token) != primitive { return empty; }
    let first, last = object_member_span(checker, source, checker.declarations, start + 1, alias.type_end);
    var index = first;
    while index < last {
        let field .= checker.type_members[index];
        if field.kind == TypeSyntaxKind.ObjectProperty && !field.optional && index + 1 < field.end &&
           spells(source, checker.type_members[index + 1].token, "symbol") { return part.token; }
        index = field.end;
    }
    return empty;
}

// A variable used as the first inference candidate has already lost object-literal
// freshness. Strict subtype inference counts missing optional properties in that
// comparison, so the broader callback result cannot replace this candidate.
fn callable_seed_expression(checker: Checker&, source: const u8[:], expressions: const Expression[:],
                            owner: i64, context: const ContextualTypeArguments&, result: Span, callback: i64) -> i64 {
    if context.callable_source < 0 || context.callable_seed < 0 || !signature_atom(checker, result) { return -1; }
    let function .= checker.declarations[context.callable_source];
    let formal .= checker.parameters[function.parameter_start];
    let generic = checker.type_members[function.generic_start].token;
    let name = source[generic.start..generic.end];
    if !spells(source, checker.type_members[result.start].token, name) { return -1; }
    let first_argument .= expressions[context.callable_seed];
    let second .= expressions[ungroup(expressions, expressions[first_argument.right].left)];
    if second.kind != ExpressionKind.Object { return -1; }
    let harness .= checker.parameters[function.parameter_start + 1];
    var found = false;
    var attribute = second.left;
    while attribute >= 0 {
        let member .= expressions[attribute];
        if member.left < 0 || member.alternate >= 0 || spells(source, member.token, "...") { return -1; }
        if member.left == callback { found = true; }
        else {
            let start, end = property_annotation(checker, source, checker.declarations, member.token,
                                                 harness.type_start, harness.type_end);
            if start >= end || possible_type_inferences(checker, source, expressions,
                    Span { start: function.generic_start, end: function.generic_end },
                    Span { start: start, end: end }, member.left, 12) != 0 { return -1; }
        }
        attribute = member.right;
    }
    if !found { return -1; }
    var value = first_argument.left;
    let first = formal.type_start;
    let end = formal.type_end;
    if first >= end { return -1; }
    let shape .= checker.type_members[first];
    if shape.kind == TypeSyntaxKind.Object && shape.end == end && expressions[value].kind == ExpressionKind.Object {
        let field = first + 1;
        if field + 2 != end || checker.type_members[field].kind != TypeSyntaxKind.ObjectProperty ||
           !spells(source, checker.type_members[field + 1].token, name) { return -1; }
        value = object_literal_property(source, expressions, expressions[value].left,
                                        object_member_name(source, checker.type_members[field].token));
    } else if first + 1 != end || !spells(source, shape.token, name) { return -1; }
    if value < 0 { return -1; }
    var initializer = prior_const_initializer(checker, source, expressions, owner, value, expressions[callback].token.start);
    if initializer < 0 { return -1; }
    if expressions[initializer].kind == ExpressionKind.Satisfies { initializer = ungroup(expressions, expressions[initializer].left); }
    return if expressions[initializer].kind == ExpressionKind.Object { initializer } else { -1 };
}

fn callable_seed_difference(checker: Checker&, source: const u8[:], expressions: const Expression[:],
                            owner: i64, object: i64, actual: Span, seed: Diagnostics&, detail: Diagnostics&) -> bool {
    let first, end = object_member_span(checker, source, checker.declarations, actual.start, actual.end);
    if first >= end { return false; }
    var field = first;
    var missing_optional = false;
    while field < end {
        let declared .= checker.type_members[field];
        if declared.kind != TypeSyntaxKind.ObjectProperty { return false; }
        if object_literal_property(source, expressions, expressions[object].left, object_member_name(source, declared.token)) < 0 {
            if !declared.optional { return false; }
            missing_optional = true;
        }
        field = declared.end;
    }
    if !missing_optional { return false; }
    var incompatible_key = Diagnostics {};
    var actual_field = Diagnostics {};
    var expected_field = Diagnostics {};
    var constituent = Diagnostics {};
    seed.text.push('{');
    var next = expressions[object].left;
    while next >= 0 {
        let member .= expressions[next];
        if member.left < 0 || member.alternate >= 0 || member.token.kind != TokenKind.Identifier { return false; }
        let name = object_member_name(source, member.token);
        let start, last = own_property_annotation(checker, source, name, first, end);
        if start >= last || !signature_atom(checker, Span { start: start, end: last }) { return false; }
        var index = ungroup(expressions, member.left);
        let frozen = expressions[index].kind == ExpressionKind.ConstAssertion;
        if frozen { index = ungroup(expressions, expressions[index].left); }
        let value .= expressions[index];
        if value.kind != ExpressionKind.Leaf { return false; }
        let literal = literal_type(source, value.token);
        let declared = checker.type_members[start].token;
        let primitive = primitive_type(source, declared);
        var narrowed = frozen;
        var shown = Diagnostics {};
        if literal != TYPE_UNKNOWN {
            if primitive != literal { return false; }
            if frozen && value.token.kind == TokenKind.String {
                if !append_jsx_string_literal(source, value.token, shown) { return false; }
            } else if frozen { append_token(source, value.token, shown.text); }
            else { append_type(shown, literal); }
        } else {
            let binding = module_const_reference(checker, source, expressions, owner, index);
            if binding < 0 || frozen { return false; }
            let variable .= checker.declarations[binding];
            let annotation = Span { start: variable.type_start, end: variable.type_end };
            if !append_signature_atom(checker, source, annotation, shown) { return false; }
            let part = primitive_intersection_failure(checker, source, primitive, annotation);
            if part.kind == TokenKind.End {
                if !spells(source, checker.type_members[annotation.start].token, source[declared.start..declared.end]) { return false; }
            } else {
                narrowed = true;
                if incompatible_key.text.len == 0 { append_token(source, part, constituent.text); }
            }
        }
        seed.text.push(' ');
        seed.text.append(name);
        seed.text.append(": ");
        seed.text.append(shown.text);
        seed.text.push(';');
        if narrowed && incompatible_key.text.len == 0 {
            incompatible_key.text.append(name);
            append_token(source, declared, actual_field.text);
            expected_field.text.append(shown.text);
        }
        next = member.right;
    }
    if incompatible_key.text.len == 0 { return false; }
    seed.text.append(" }");
    detail.text.append("  Type '");
    if !append_signature_atom(checker, source, actual, detail) { return false; }
    detail.text.append("' is not assignable to type '");
    detail.text.append(seed.text);
    detail.text.append("'.\n    Types of property '");
    detail.text.append(incompatible_key.text);
    detail.text.append("' are incompatible.\n      Type '");
    detail.text.append(actual_field.text);
    detail.text.append("' is not assignable to type '");
    detail.text.append(expected_field.text);
    detail.text.append("'.\n");
    if constituent.text.len > 0 {
        detail.text.append("        Type '");
        detail.text.append(actual_field.text);
        detail.text.append("' is not assignable to type '");
        detail.text.append(constituent.text);
        detail.text.append("'.\n");
    }
    return true;
}

fn append_callable_parameter(checker: Checker&, source: const u8[:], name: Token, input: Span,
                             output: Diagnostics&) -> bool {
    output.text.push('(');
    append_token(source, name, output.text);
    output.text.append(": ");
    if !append_signature_atom(checker, source, input, output) { return false; }
    output.text.append(") => ");
    return true;
}

// concat produces an ordinary array even when its receiver is a literal
// with a known first element. A spread tuple keeps that prefix.
fn applied_array_element(checker: Checker&, source: const u8[:], owner: i64, input: i64) -> Span {
    let empty = Span { start: 0, end: 0 };
    let nodes = checker.expressions;
    var index = input;
    var singleton = false;
    if nodes[index].kind == ExpressionKind.Call {
        let call .= nodes[index];
        let method .= nodes[call.left];
        if method.kind != ExpressionKind.Property || !spells(source, method.token, "concat") ||
           call.optional || method.optional || call.type_arguments > 0 || augmented_array(checker) { return empty; }
        index = ungroup(nodes, method.left);
        if nodes[index].kind == ExpressionKind.Array {
            let first = nodes[index].left;
            if first < 0 || nodes[first].right >= 0 || nodes[first].left < 0 ||
               spells(source, nodes[first].token, "...") { return empty; }
            index = ungroup(nodes, nodes[first].left);
            singleton = true;
        }
    }
    if nodes[index].kind != ExpressionKind.Leaf { return empty; }
    let start, end, _ = expression_annotation(checker, source, checker.declarations, nodes, owner, index);
    if start < 0 || start >= end { return empty; }
    var element = Span { start: start, end: end };
    if !singleton {
        let shape = inference_projection(checker, source, checker.type_members, start, end);
        if shape.kind != InferenceShapeKind.Array { return empty; }
        element = Span { start: shape.start, end: shape.end };
    }
    if !signature_atom(checker, element) { return empty; }
    let token = checker.type_members[element.start].token;
    if primitive_type(source, token) == TYPE_UNKNOWN && !spells(source, token, "any") { return empty; }
    return element;
}

fn check_apply_parameter_tuple(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                               receiver: i64, input: i64, empty: bool) -> bool {
    let nodes = checker.expressions;
    if nodes[receiver].kind != ExpressionKind.Leaf || local_reference(checker, receiver) >= 0 { return false; }
    let name = object_member_name(source, nodes[receiver].token);
    let slot = find_parameter(checker, source, checker.declarations[owner], name);
    if slot < 0 || arrow_parameter(checker, source, nodes, owner, name) >= 0 { return false; }
    let binding .= checker.parameters[slot];
    let signature = callable_annotation(checker, source, binding.type_start, binding.type_end);
    if signature.generic_count != 0 || signature.parameters.start >= signature.parameters.end { return false; }
    let element = if empty { Span { start: 0, end: 0 } } else { applied_array_element(checker, source, owner, input) };
    var supplied = Diagnostics {};
    if !empty && !append_signature_atom(checker, source, element, supplied) { return false; }
    supplied.text.append("[]");
    var tuple = Diagnostics {};
    tuple.text.push('[');
    var required = 0;
    var rest = false;
    var at = signature.parameters.start;
    while at < signature.parameters.end {
        let parameter .= checker.type_members[at];
        let span = Span { start: at + 1, end: parameter.end };
        at = parameter.end;
        if parameter.optional || parameter.initialized { return false; }
        if spells(source, parameter.token, "this") {
            if !signature_atom(checker, span) || !spells(source, checker.type_members[span.start].token, "any") { return false; }
            continue;
        }
        if required > 0 { tuple.text.append(", "); }
        if parameter.rest {
            if at != signature.parameters.end || span.start + 2 != span.end ||
               checker.type_members[span.start + 1].kind != TypeSyntaxKind.ArraySuffix { return false; }
            rest = true;
            tuple.text.append("...");
        } else { required += 1; }
        append_token(source, parameter.token, tuple.text);
        tuple.text.append(": ");
        if !append_jsx_prop_annotation(checker, source, checker.declarations, span, false, tuple) { return false; }
    }
    if required == 0 { return false; }
    tuple.text.push(']');
    report_assignment_difference(checker, source, path, expression_start(nodes, input), supplied.text, tuple.text, true);
    if empty { append_tuple_length_difference(checker.diagnostics, 0, required, required); }
    else if rest { checker.diagnostics.text.append("  Source provides no match for required element at position 0 in target.\n"); }
    else {
        checker.diagnostics.text.append("  Target requires ");
        format(checker.diagnostics.text, required);
        checker.diagnostics.text.append(" element(s) but source may have fewer.\n");
    }
    return true;
}

// Function.apply expects a tuple of the receiver's runtime parameters.
// The implicit arguments object has a numeric index but no fixed length.
fn check_apply_arguments(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                         receiver: i64, call: const Expression&) {
    let expressions = checker.expressions;
    if call.spread_arguments || call.right < 0 { return; }
    let second = expressions[call.right].right;
    if second < 0 || expressions[second].right >= 0 { return; }
    let index = ungroup(expressions, expressions[second].left);
    let input .= expressions[index];
    let empty = input.kind == ExpressionKind.Array && input.left < 0;
    let enclosing .= checker.declarations[owner];
    if enclosing.function_declaration && check_apply_parameter_tuple(checker, source, path, owner, receiver, index, empty) {
        return;
    }
    if !empty && (input.kind != ExpressionKind.Leaf || !spells(source, input.token, "arguments") ||
       local_reference(checker, index) >= 0 || find_parameter(checker, source, enclosing, "arguments") >= 0 ||
       arrow_parameter(checker, source, expressions, owner, "arguments") >= 0 ||
       (!enclosing.function_declaration && this_function_scope(checker, source, expressions, owner) < 0)) { return; }

    let target = result_function_target(checker, source, expressions, owner, receiver);
    var arrow = -1;
    var first = 0;
    var end = 0;
    if target >= 0 {
        let declaration .= checker.declarations[target];
        if declaration.generic_count > 0 || checker.values[target].first_overload >= 0 { return; }
        first = declaration.parameter_start;
        end = declaration.parameter_end;
    } else {
        let local = local_callable_arrow(checker, source, expressions, owner, receiver);
        if local < 0 { return; }
        let function .= expressions[local];
        if function.kind != ExpressionKind.Arrow || function.generic_start < function.generic_end || function.binding >= 0 { return; }
        arrow = function.right;
    }
    var tuple = Diagnostics {};
    tuple.text.push('[');
    var count = 0;
    var required = 0;
    while arrow >= 0 || first < end {
        var parameter: Parameter;
        if arrow >= 0 {
            let node .= expressions[arrow];
            parameter = Parameter { name: node.token, type_start: node.left, type_end: node.alternate,
                                    optional: node.optional, default_value: node.default_value,
                                    binding: node.binding, rest: node.rest };
            arrow = node.right;
        } else {
            parameter = checker.parameters[first];
            first += 1;
        }
        if parameter.binding >= 0 { return; }
        let span = Span { start: parameter.type_start, end: parameter.type_end };
        if spells(source, parameter.name, "this") {
            if !signature_atom(checker, span) { return; }
            let token = checker.type_members[span.start].token;
            if spells(source, token, "any") || spells(source, token, "unknown") { continue; }
            let actual .= expressions[ungroup(expressions, expressions[call.right].left)];
            if actual.kind != ExpressionKind.Leaf { return; }
            let given = literal_type(source, actual.token);
            let wanted = primitive_type(source, token);
            if given == TYPE_UNKNOWN || wanted == TYPE_UNKNOWN { return; }
            if !assignable(given, wanted, checker.strict_null_checks) {
                report_assignment_difference(checker, source, path, actual.token.start, primitive_name(given), primitive_name(wanted), true);
                return;
            }
            continue;
        }
        if parameter.rest {
            var array = Diagnostics {};
            if count > 0 || empty || span.start + 2 != span.end ||
               checker.type_members[span.start + 1].kind != TypeSyntaxKind.ArraySuffix ||
               !append_signature_atom(checker, source, Span { start: span.start, end: span.start + 1 }, array) { return; }
            array.text.append("[]");
            seek_diagnostic(checker, source, input.token.start);
            append_diagnostic_position(checker.diagnostics, path, checker.position);
            append_missing_array_properties(checker, checker.diagnostics, "IArguments", array.text, false, false, true, true);
            checker.failed = true;
            return;
        }
        if count > 0 { tuple.text.append(", "); }
        append_token(source, parameter.name, tuple.text);
        let optional = parameter.optional || parameter.default_value >= 0;
        tuple.text.append(if optional { "?: " } else { ": " });
        var nullable = optional && checker.strict_null_checks;
        if span.start < span.end {
            if !append_signature_atom(checker, source, span, tuple) { return; }
            let token = checker.type_members[span.start].token;
            if spells(source, token, "any") || spells(source, token, "unknown") || spells(source, token, "undefined") { nullable = false; }
        } else if parameter.default_value >= 0 {
            let initial .= expressions[parameter.default_value];
            let types = literal_type(source, initial.token);
            if initial.kind != ExpressionKind.Leaf || types == TYPE_UNKNOWN || (types & TYPE_NULLISH) != 0 { return; }
            append_type(tuple, types);
        } else { return; }
        if nullable { tuple.text.append(" | undefined"); }
        count += 1;
        if !optional { required = count; }
    }
    if empty && required == 0 { return; }
    tuple.text.push(']');
    report_assignment_difference(checker, source, path, input.token.start, if empty { "[]" } else { "IArguments" }, tuple.text, true);
    if empty { append_tuple_length_difference(checker.diagnostics, 0, required, count); }
}

fn check_callable_result(checker: Checker&, source: const u8[:], path: const u8[:],
                         expressions: const Expression[:], owner: i64, value: i64,
                         property: Span, offset: i64, context: const ContextualTypeArguments&) -> bool {
    if value < 0 || property.start >= property.end || expressions[value].kind != ExpressionKind.Leaf { return false; }
    let expected = callable_annotation(checker, source, property.start, property.end);
    if expected.generic_count != 0 || expected.parameters.start >= expected.parameters.end { return false; }
    let parameter .= checker.type_members[expected.parameters.start];
    if parameter.end != expected.parameters.end || parameter.optional || parameter.rest { return false; }
    let input = Span { start: expected.parameters.start + 1, end: parameter.end };
    if !signature_atom(checker, input) || expected.returns.start >= expected.returns.end { return false; }
    let target = result_function_target(checker, source, expressions, owner, value);
    if target < 0 || checker.values[target].first_overload >= 0 { return false; }
    let function .= checker.declarations[target];
    if function.parameter_start + 1 != function.parameter_end || function.generic_count > 1 || function.rest_parameter { return false; }
    let argument .= checker.parameters[function.parameter_start];
    if argument.optional || argument.default_value >= 0 || argument.binding >= 0 { return false; }
    let from = Span { start: argument.type_start, end: argument.type_end };
    let result = Span { start: function.type_start, end: function.type_end };
    if result.start >= result.end { return false; }
    let returned = callable_result_payload(checker, source, result);
    var wanted = callable_result_payload(checker, source, expected.returns);
    let wrapped = returned.start != result.start;
    let wrapper = checker.type_members[result.start].token;
    if wrapped != (wanted.start != expected.returns.start) ||
       (wrapped && !spells(source, checker.type_members[expected.returns.start].token, source[wrapper.start..wrapper.end])) ||
       !signature_atom(checker, from) || !signature_atom(checker, returned) || !signature_atom(checker, wanted) { return false; }
    let input_token = checker.type_members[input.start].token;
    let from_token = checker.type_members[from.start].token;
    let generic = function.generic_count == 1;
    var actual = returned;
    if generic {
        if function.generic_start + 1 != function.generic_end { return false; }
        let name = checker.type_members[function.generic_start].token;
        if !spells(source, from_token, source[name.start..name.end]) { return false; }
        if spells(source, checker.type_members[returned.start].token, source[name.start..name.end]) { actual = input; }
    } else if !spells(source, from_token, source[input_token.start..input_token.end]) { return false; }
    if context.callable_source >= 0 && context.explicit_arguments.start < context.explicit_arguments.end {
        let callee .= checker.declarations[context.callable_source];
        let name = checker.type_members[callee.generic_start].token;
        if spells(source, checker.type_members[wanted.start].token, source[name.start..name.end]) {
            for formal in checker.parameters[callee.parameter_start..callee.parameter_end] {
                if formal.type_start <= wanted.start && wanted.end <= formal.type_end {
                    wanted = context.explicit_arguments;
                    break;
                }
            }
        }
    }
    var detail = Diagnostics {};
    var seed = Diagnostics {};
    let object = callable_seed_expression(checker, source, expressions, owner, context, wanted, value);
    if object >= 0 {
        if actual.start != input.start || !callable_seed_difference(checker, source, expressions, owner, object, actual, seed, detail) { return false; }
    } else if !callable_result_difference(checker, source, actual, wanted, detail) { return false; }
    var supplied = Diagnostics {};
    if generic {
        supplied.text.push('<');
        append_token(source, from_token, supplied.text);
        supplied.text.push('>');
    }
    if !append_callable_parameter(checker, source, argument.name, from, supplied) { return false; }
    if !append_callable_type(checker, source, wrapper, wrapped, returned, "", supplied) { return false; }
    var required = Diagnostics {};
    if !append_callable_parameter(checker, source, parameter.token, input, required) { return false; }
    var required_result = Diagnostics {};
    if !append_callable_type(checker, source, wrapper, wrapped, wanted, seed.text, required_result) { return false; }
    required.text.append(required_result.text);
    var actual_result = Diagnostics {};
    if wrapped && !append_callable_type(checker, source, wrapper, true, actual, "", actual_result) { return false; }
    seek_diagnostic(checker, source, offset);
    report_named_type_mismatch(checker.diagnostics, path, checker.position, supplied.text, required.text);
    if wrapped {
        checker.diagnostics.text.append("  Type '");
        checker.diagnostics.text.append(actual_result.text);
        checker.diagnostics.text.append("' is not assignable to type '");
        checker.diagnostics.text.append(required_result.text);
        checker.diagnostics.text.append("'.\n");
        var line = true;
        for byte in detail.text {
            if line { checker.diagnostics.text.append("  "); }
            checker.diagnostics.text.push(byte);
            line = byte == 10;
        }
    } else { checker.diagnostics.text.append(detail.text); }
    checker.failed = true;
    return true;
}

struct CallableResultTemplate {
    sibling: DelegationContainer = DelegationContainer {},
    destination: i32 = -1,
    seed: Span,
    callback: Span,
    other_callback: Span,
    input: Span,
    parameter: Span,
    container: DelegationContainer,
    container_name: Span,
    input_origin: i64,
}

fn callable_source_token(offset: i64, token: Token) -> Span {
    return Span { start: offset + token.start, end: offset + token.end };
}

fn callable_object_view(checker: Checker&, source: const u8[:], input: TypeView,
                        bindings: TypeViewBinding[>..<]&) -> TypeView {
    var result = resolve_type_view(checker, source, input, bindings);
    if result.generic >= 0 || result.syntax.start >= result.syntax.end { return result; }
    let root .= checker.type_members[result.syntax.start];
    if root.kind == TypeSyntaxKind.Object && root.end == result.syntax.end {
        result.syntax.start += 1;
        return result;
    }
    let target = type_view_declaration(checker, source, result);
    if target >= 0 && checker.declarations[target].interface_type {
        return bind_type_view(checker, result, target, bindings);
    }
    result.syntax.end = result.syntax.start;
    return result;
}

fn inferred_result_occurs(checker: Checker&, source: const u8[:], fields: TypeView,
                          bindings: TypeViewBinding[>..<]&, span: Span, generic: i32) -> bool {
    for index in fields.bindings.start..fields.bindings.end {
        let binding = bindings[index];
        if type_parameter_uses(checker, source, span, binding.name) == 0 { continue; }
        let value = resolve_type_view(checker, source, binding.value, bindings);
        if value.generic == generic { return true; }
        if value.generic < 0 && value.bindings.start < value.bindings.end { return true; }
    }
    return false;
}

fn independent_result_fields(checker: Checker&, source: const u8[:], offset: i64, fields: TypeView, selected: i64,
                             bindings: TypeViewBinding[>..<]&, generic: i32, allow_callback: bool) -> bool, Span {
    var passive = Span { start: 0, end: 0 };
    var next = fields.syntax.start;
    while next < fields.syntax.end {
        let index = next;
        let field .= checker.type_members[index];
        next = field.end;
        if selected == index || !inferred_result_occurs(checker, source, fields, bindings,
                                                        Span { start: index, end: next }, generic) { continue; }
        if !allow_callback || passive.start < passive.end || field.kind != TypeSyntaxKind.ObjectProperty { return false, passive; }
        let signature = callable_annotation(checker, source, index + 1, next);
        if signature.parameters.start >= signature.parameters.end || signature.returns.start >= signature.returns.end ||
           inferred_result_occurs(checker, source, fields, bindings, signature.returns, generic) { return false, passive; }
        passive = callable_source_token(offset, field.token);
    }
    return true, passive;
}

fn publish_callable_return_templates(program: Program&, checker: Checker&, source: const u8[:], owner: i64, origin: i64) {
    let decl .= checker.declarations[owner];
    if decl.generic_count == 0 || decl.parameter_start + 1 >= decl.parameter_end || decl.rest_parameter ||
       contains(program.callable_return_ranges, origin) { return; }
    let first .= checker.parameters[decl.parameter_start];
    let second .= checker.parameters[decl.parameter_start + 1];
    if first.type_start >= first.type_end || second.type_start >= second.type_end { return; }
    let first_kind = checker.type_members[first.type_start].kind;
    let second_kind = checker.type_members[second.type_start].kind;
    if (first_kind != TypeSyntaxKind.Generic && first_kind != TypeSyntaxKind.Object) ||
       (second_kind != TypeSyntaxKind.Generic && second_kind != TypeSyntaxKind.Object) { return; }
    var bindings: TypeViewBinding[>..<] = [];
    var at = decl.generic_start;
    for ordinal in decl.generic_count {
        let parameter .= checker.type_members[at];
        bindings.push(TypeViewBinding { name: parameter.token,
            value: TypeView { syntax: Span { start: 0, end: 0 }, owner: owner, generic: ordinal as i32 } });
        at = parameter.end;
    }
    let env = Span { start: 0, end: bindings.len };
    let first_fields = callable_object_view(checker, source, TypeView { owner: owner, bindings: env,
        syntax: Span { start: first.type_start, end: first.type_end } }, bindings);
    let second_fields = callable_object_view(checker, source, TypeView { owner: owner, bindings: env,
        syntax: Span { start: second.type_start, end: second.type_end } }, bindings);
    if first_fields.syntax.start >= first_fields.syntax.end || second_fields.syntax.start >= second_fields.syntax.end { return; }
    let offset = program.parsed[checker.file_id].source.start;
    let start = program.callable_return_templates.len;
    var key = first_fields.syntax.start;
    while key < first_fields.syntax.end {
        let seed .= checker.type_members[key];
        let index = key;
        key = seed.end;
        if seed.kind != TypeSyntaxKind.ObjectProperty || seed.optional || index + 2 != key { continue; }
        var field = first_fields;
        field.syntax = Span { start: index + 1, end: key };
        let wanted = resolve_type_view(checker, source, field, bindings).generic;
        if wanted < 0 { continue; }
        let independent, _ = independent_result_fields(checker, source, offset, first_fields, index, bindings, wanted, false);
        if !independent { continue; }
        var competing = false;
        for &other in checker.parameters[decl.parameter_start + 2..decl.parameter_end] {
            if type_parameter_uses(checker, source, Span { start: other.type_start, end: other.type_end }, bindings[wanted].name) > 0 {
                competing = true;
                break;
            }
        }
        if competing { continue; }
        var attr = second_fields.syntax.start;
        while attr < second_fields.syntax.end {
            let property .= checker.type_members[attr];
            let member = attr;
            attr = property.end;
            if property.kind != TypeSyntaxKind.ObjectProperty || member + 1 >= attr { continue; }
            let target = callable_annotation(checker, source, member + 1, attr);
            if target.generic_count != 0 || target.parameters.start >= target.parameters.end || target.returns.start >= target.returns.end { continue; }
            let param .= checker.type_members[target.parameters.start];
            if param.end != target.parameters.end || param.optional || param.rest || target.parameters.start + 2 != param.end { continue; }
            var returned = second_fields;
            returned.syntax = target.returns;
            let container = delegation_container_origin(checker, source, returned);
            if container < 0 { continue; }
            let outer .= checker.type_members[returned.syntax.start];
            for position in outer.arguments {
                let item = resolve_type_view(checker, source, type_argument_view(checker, returned, position), bindings);
                if item.generic != wanted { continue; }
                let independent, passive = independent_result_fields(checker, source, offset, second_fields, member, bindings, wanted, true);
                if !independent { continue; }
                let input = Span { start: target.parameters.start + 1, end: param.end };
                let local_input = type_view_declaration(checker, source, TypeView { syntax: input, owner: owner });
                let input_origin = if local_input >= 0 { checker.declaration_base + local_input }
                                   else { imported_type_reference(checker, source, input, true).origin };
                let head = if outer.kind == TypeSyntaxKind.Qualified { checker.type_members[returned.syntax.start + 1].token }
                           else { outer.token };
                let sibling, destination = sibling_result_argument(checker, source, offset, decl, first_fields, second_fields, member,
                    passive, returned, wanted, bindings);
                program.callable_return_templates.push(CallableResultTemplate { sibling: sibling, destination: destination,
                    seed: callable_source_token(offset, seed.token), callback: callable_source_token(offset, property.token),
                    other_callback: passive, input: callable_source_token(offset, checker.type_members[input.start].token),
                    parameter: callable_source_token(offset, param.token),
                    container: DelegationContainer { origin: container, parameter: position as i32 },
                    container_name: callable_source_token(offset, head), input_origin: input_origin,
                });
            }
        }
    }
    if start < program.callable_return_templates.len {
        insert(program.callable_return_ranges, origin, Span { start: start, end: program.callable_return_templates.len });
    }
}

fn declared_symbol_key(checker: Checker&, origin: i64) -> bool {
    if origin < 0 { return false; }
    let file = callable_origin_file(checker, origin);
    if file < 0 { return false; }
    let declaration .= checker.all_declarations[origin];
    let range = checker.parsed_files[file].source;
    let source = checker.published_sources[range.start..range.end];
    let colon = scan(source, declaration.name.end);
    let modifier = scan(source, colon.end);
    return spells(source, declaration.keyword, "const") && spells(source, colon, ":") &&
           spells(source, modifier, "unique") && scan_spells(source, modifier.end, "symbol");
}

fn exact_optional_key(checker: Checker&, source: const u8[:], field: const TypeSyntax&) -> bool {
    if field.kind == TypeSyntaxKind.ObjectProperty { return true; }
    if field.kind != TypeSyntaxKind.ComputedProperty { return false; }
    let token = field.token;
    let name = source[token.start..token.end];
    let next = scan(source, token.end);
    let imported = get(checker.imports, name);
    if spells(source, next, "]") {
        if imported != null { return declared_symbol_key(checker, imported.member.value_origin); }
        let local = get(checker.symbols, name);
        return local != null && declared_symbol_key(checker, checker.declaration_base + local);
    }
    if !spells(source, next, ".") || imported == null || imported.namespace_start < 0 { return false; }
    let child = scan(source, next.end);
    if child.kind != TokenKind.Identifier || !scan_spells(source, child.end, "]") { return false; }
    let member = bound_namespace_index(checker, Span { start: imported.namespace_start, end: imported.namespace_end }, source[child.start..child.end]);
    return member >= 0 && declared_symbol_key(checker, checker.namespace_members[member].member.value_origin);
}

fn has_exact_optional_field(checker: Checker&, source: const u8[:], origin: i64) -> bool {
    if !checker.exact_optional_property_types || !checker.strict_null_checks || origin < checker.declaration_base ||
       origin >= checker.declaration_base + checker.declarations.len { return false; }
    let declaration .= checker.all_declarations[origin];
    if !declaration.interface_type { return false; }
    let members = checker.type_members;
    let range = declaration_type_shape(members, declaration);
    var at = range.start;
    while at < range.end {
        let i = at;
        let field .= members[at];
        at = field.end;
        if !field.optional || i + 1 >= at { continue; }
        let value .= members[i + 1];
        if value.end != at || value.base_end != at || value.keyof { continue; }
        let types = if value.kind == TypeSyntaxKind.Name { annotation_member_type(source, value.token) } else { TYPE_UNKNOWN };
        let defined = types != TYPE_UNKNOWN && types != TYPE_UNDEFINED;
        if (defined || value.kind == TypeSyntaxKind.Object || value.kind == TypeSyntaxKind.Function) &&
           exact_optional_key(checker, source, field) { return true; }
    }
    return false;
}

struct PublishedUnaryResult {
    exact_optional: bool = false,
    parameter: Span,
    generic: Span,
    container: DelegationContainer,
    name: Span,
}

fn publish_unary_result(program: Program&, checker: Checker&, source: const u8[:], owner: i64, origin: i64) {
    let decl .= checker.declarations[owner];
    if decl.type_start >= decl.type_end { return; }
    let declared = decl.function_declaration;
    if declared && (decl.generic_count != 1 || decl.parameter_start + 1 != decl.parameter_end) { return; }
    let signature = if declared { declared_generic_signature(decl) }
                    else { callable_annotation(checker, source, decl.type_start, decl.type_end) };
    if signature.generic_count != 1 || signature.generics.start + 1 != signature.generics.end ||
       signature.parameters.start >= signature.parameters.end || signature.returns.start >= signature.returns.end { return; }
    let first = signature.parameters.start;
    var name = decl.name;
    var value = Span { start: 0, end: 0 };
    if declared {
        let param .= checker.parameters[first];
        if param.optional || param.rest || param.default_value >= 0 { return; }
        name = param.name;
        value = Span { start: param.type_start, end: param.type_end };
    } else {
        let param .= checker.type_members[first];
        if param.end != signature.parameters.end || param.optional || param.rest { return; }
        name = param.token;
        value = Span { start: first + 1, end: param.end };
    }
    if !signature_atom(checker, value) { return; }
    let generic = checker.type_members[signature.generics.start].token;
    if !spells(source, checker.type_members[value.start].token, source[generic.start..generic.end]) { return; }
    let view = TypeView { syntax: signature.returns, owner: owner };
    let container = delegation_container_origin(checker, source, view);
    let root .= checker.type_members[view.syntax.start];
    if container < 0 || root.arguments != 1 { return; }
    let argument = type_argument_view(checker, view, 0);
    if !signature_atom(checker, argument.syntax) ||
       !spells(source, checker.type_members[argument.syntax.start].token, source[generic.start..generic.end]) { return; }
    let name_token = if root.kind == TypeSyntaxKind.Qualified { checker.type_members[view.syntax.start + 1].token } else { root.token };
    let offset = program.parsed[checker.file_id].source.start;
    insert(program.unary_result_types, origin, PublishedUnaryResult {
        exact_optional: has_exact_optional_field(checker, source, container),
        parameter: callable_source_token(offset, name), generic: callable_source_token(offset, generic),
        container: DelegationContainer { origin: container, parameter: 0 }, name: callable_source_token(offset, name_token),
    });
}

fn callable_origin_file(checker: Checker&, origin: i64) -> i64 {
    var first = 0;
    var last = checker.parsed_files.len;
    while first < last {
        let mid = first + (last - first) / 2;
        let file .= checker.parsed_files[mid];
        if file.declarations.end <= origin { first = mid + 1; } else { last = mid; }
    }
    return if first < checker.parsed_files.len && checker.parsed_files[first].declarations.start <= origin { first } else { -1 };
}

fn container_exposes_result(checker: Checker&, origin: i64) -> bool {
    let file_id = callable_origin_file(checker, origin);
    if file_id < 0 { return false; }
    let file .= checker.parsed_files[file_id];
    let declaration .= checker.all_declarations[origin];
    if declaration.generic_count == 0 { return false; }
    let members = checker.all_type_members[file.members.start..file.members.end];
    let source = checker.published_sources[file.source.start..file.source.end];
    let opening = scan(source, declaration.name.end);
    let modifier = scan(source, opening.end);
    if spells(source, opening, "<") && spells(source, modifier, "out") { return true; }
    let parameter = members[declaration.generic_start].token;
    let range = declaration_type_shape(members, declaration);
    var index = range.start;
    if !declaration.interface_type && index < range.end && members[index].kind == TypeSyntaxKind.Object { index += 1; }
    while index < range.end {
        let field .= members[index];
        if field.kind == TypeSyntaxKind.ObjectProperty && !field.optional && field.end == index + 2 &&
           spells(source, members[index + 1].token, source[parameter.start..parameter.end]) { return true; }
        index = field.end;
    }
    return false;
}

fn append_published_container(checker: Checker&, result: PublishedUnaryResult, value: const u8[:], text: Diagnostics&, replacement: Span = Span { start: 0, end: 0 }, slot: i32 = -1) -> bool {
    let origin = result.container.origin;
    let file_id = callable_origin_file(checker, origin);
    if file_id < 0 { return false; }
    let file .= checker.parsed_files[file_id];
    let members = checker.all_type_members[file.members.start..file.members.end];
    let declaration .= checker.all_declarations[origin];
    if declaration.generic_count < 1 { return false; }
    text.text.append(checker.published_sources[result.name.start..result.name.end]);
    text.text.push('<');
    text.text.append(value);
    let syntax = checker.published_sources[file.source.start..file.source.end];
    var at = members[declaration.generic_start].end;
    var i: i32 = 1;
    while at < declaration.generic_end {
        let parameter .= members[at];
        if parameter.base_end + 1 != parameter.end || members[parameter.base_end].kind != TypeSyntaxKind.Name { return false; }
        text.text.append(", ");
        if i == slot && replacement.start < replacement.end {
            if !spells(syntax, members[parameter.base_end].token, "never") { return false; }
            text.text.append(checker.published_sources[replacement.start..replacement.end]);
        } else { append_token(syntax, members[parameter.base_end].token, text.text); }
        i += 1;
        at = parameter.end;
    }
    text.text.push('>');
    return true;
}

fn published_seed_expression(checker: Checker&, source: const u8[:], expressions: const Expression[:], owner: i64,
                             first: i64, callback: i64, template: CallableResultTemplate) -> i64, i64 {
    let scenario .= expressions[ungroup(expressions, expressions[first].left)];
    let harness .= expressions[ungroup(expressions, expressions[expressions[first].right].left)];
    if scenario.kind != ExpressionKind.Object || harness.kind != ExpressionKind.Object { return -1, -1; }
    let text = checker.published_sources;
    if object_literal_property(source, expressions, harness.left, text[template.callback.start..template.callback.end]) != callback {
        return -1, -1;
    }
    if template.other_callback.start < template.other_callback.end {
        let sibling = object_literal_property(source, expressions, harness.left, text[template.other_callback.start..template.other_callback.end]);
        if sibling < 0 { return -1, -1; }
        let factory .= expressions[ungroup(expressions, sibling)];
        if factory.kind != ExpressionKind.Arrow || factory.right >= 0 { return -1, -1; }
    }
    let seed = object_literal_property(source, expressions, scenario.left, text[template.seed.start..template.seed.end]);
    if seed < 0 { return -1, -1; }
    var initializer = prior_const_initializer(checker, source, expressions, owner, seed, expression_start(expressions, callback));
    if initializer < 0 { return -1, -1; }
    if expressions[initializer].kind == ExpressionKind.Satisfies { initializer = ungroup(expressions, expressions[initializer].left); }
    if expressions[initializer].kind != ExpressionKind.Object { return -1, -1; }
    return seed, initializer;
}

fn imported_scalar_intersection(checker: Checker&, source: const u8[:], expressions: const Expression[:], owner: i64,
                               index: i64, display: Diagnostics&) -> bool {
    let item .= expressions[ungroup(expressions, index)];
    if item.kind != ExpressionKind.Leaf || item.token.kind != TokenKind.Identifier { return false; }
    let name = source[item.token.start..item.token.end];
    let binding = get(checker.imports, name);
    if binding == null || binding.type_only || local_reference(checker, index) >= 0 ||
       arrow_parameter(checker, source, expressions, owner, name) >= 0 || find_parameter(checker, source, checker.declarations[owner], name) >= 0 { return false; }
    let value .= binding.member;
    let recipe = find_value_property_recipe(checker.value_property_ranges, checker.value_property_projections,
        checker.published_sources, value.value_origin, "", false);
    if recipe == null || recipe.intersection_origin < 0 || recipe.types != TYPE_STRING || recipe.literal.text.start >= recipe.literal.text.end { return false; }
    let origin = recipe.intersection_origin as i64;
    let file_id = callable_origin_file(checker, origin);
    if file_id < 0 { return false; }
    let file .= checker.parsed_files[file_id];
    let text = checker.published_sources[file.source.start..file.source.end];
    let nodes = checker.all_type_members[file.members.start..file.members.end];
    let declarations = checker.all_declarations[file.declarations.start..file.declarations.end];
    let marker .= checker.all_declarations[origin];
    let shape = declaration_type_shape(nodes, marker);
    var field = shape.start;
    while field < shape.end {
        let member .= nodes[field];
        if member.kind == TypeSyntaxKind.ComputedProperty && !member.optional {
            for &decl in declarations {
                if !spells(text, decl.keyword, "const") || !spells(text, decl.name, text[member.token.start..member.token.end]) { continue; }
                let eq = scan(text, decl.name.end);
                let key = scan(text, eq.end);
                let symbol = scan(text, key.end);
                let unique = spells(text, eq, ":") && spells(text, key, "unique") && spells(text, symbol, "symbol");
                // Built-in string member names are identifiers or numeric indices.
                let first = if key.kind == TokenKind.String && key.end > key.start + 2 { text[key.start + 1] } else { 'a' };
                let punctuation = first > 32 && first < 127 && !identifier_start(first) && !(first >= '0' && first <= '9') &&
                    first != '+' && first != '-' && first != '.';
                if !unique && (!spells(text, eq, "=") || !plain_projection_literal(text, key) || !punctuation ||
                    !spells(text, symbol, ";")) { continue; }
                let augmented = get(checker.global_bindings, "String");
                if augmented != null && augmented.has_type { return false; }
                append_token(text, marker.name, display.text);
                display.text.append("<\"");
                display.text.append(checker.published_sources[recipe.literal.text.start..recipe.literal.text.end]);
                display.text.append("\">");
                return true;
            }
        }
        field = member.end;
    }
    return false;
}

fn published_seed_mismatch(checker: Checker&, source: const u8[:], expressions: const Expression[:], object: i64,
                            fields: Span, owner: i64, constituent: Diagnostics&) -> i64 {
    var omitted_optional = false;
    var mismatch = -1;
    for index in fields.start..fields.end {
        let field .= checker.published_binding_properties[index];
        if field.name.start < 0 { return -1; }
        let name = checker.published_sources[field.name.start..field.name.end];
        let property = object_literal_property(source, expressions, expressions[object].left, name);
        if property < 0 {
            if !field.optional { return -1; }
            omitted_optional = true;
        } else if mismatch < 0 && !field.optional && field.parameter.types == TYPE_STRING &&
                  imported_scalar_intersection(checker, source, expressions, owner, property, constituent) {
            mismatch = index;
        } else if mismatch < 0 && field.parameter.array &&
                  ((field.parameter.array_element != TYPE_UNKNOWN && field.parameter.array_element != TYPE_NEVER) ||
                   field.parameter.array_element_properties.start < field.parameter.array_element_properties.end) {
            let value .= expressions[ungroup(expressions, property)];
            if value.kind == ExpressionKind.Array && value.left < 0 { mismatch = index; }
        }
    }
    return if omitted_optional { mismatch } else { -1 };
}

fn seed_scalar_type(checker: Checker&, source: const u8[:], expressions: const Expression[:], owner: i64, index: i64) -> u8 {
    if index < 0 { return TYPE_UNKNOWN; }
    let value .= expressions[ungroup(expressions, index)];
    if value.kind == ExpressionKind.Property && !value.optional {
        let receiver = imported_expression_property(checker, source, checker.declarations, expressions, owner, value.left);
        let field = named_binding_property(checker.published_binding_properties, checker.published_sources, receiver.properties,
                                           object_member_name(source, value.token));
        if field >= 0 && checker.published_binding_properties[field].plain_string { return TYPE_STRING; }
        return TYPE_UNKNOWN;
    }
    if value.kind != ExpressionKind.Leaf { return TYPE_UNKNOWN; }
    let scalar = literal_type(source, value.token);
    if scalar != TYPE_UNKNOWN || value.token.kind != TokenKind.Identifier { return scalar; }
    let local = local_reference(checker, index);
    if local >= 0 {
        let binding .= checker.locals[local];
        if binding.mutable || binding.type_start < binding.type_end || binding.initializer < 0 { return TYPE_UNKNOWN; }
        let init .= expressions[ungroup(expressions, binding.initializer)];
        if init.kind != ExpressionKind.Yield || !init.delegated_yield || init.left < 0 { return TYPE_UNKNOWN; }
        let result = inferred_delegated_value(checker, source, expressions, owner, init.left, 20);
        if result.expression < 0 { return TYPE_UNKNOWN; }
        let call .= expressions[ungroup(expressions, result.expression)];
        if call.kind != ExpressionKind.Call || call.construct || call.optional || call.type_arguments > 0 || call.alternate != 0 { return TYPE_UNKNOWN; }
        let accessed .= expressions[ungroup(expressions, call.left)];
        if accessed.kind != ExpressionKind.Property || accessed.optional || !nullary_string_result(source[accessed.token.start..accessed.token.end]) { return TYPE_UNKNOWN; }
        let scoped = open_delegated_callback(checker, expressions, result);
        let primitive = (checker.libraries & LIB_ES5) != 0 && !global_binding(checker, "String").has_type &&
            string_receiver(checker, source, checker.declarations, expressions, result.owner, accessed.left);
        if scoped { checker.arrow_scopes.pop(); }
        return if primitive { TYPE_STRING } else { TYPE_UNKNOWN };
    }
    let imported .= imported_value_member(checker, source, checker.declarations, expressions, owner, index);
    let origin = imported.value_origin;
    if origin < 0 { return TYPE_UNKNOWN; }
    let file_id = callable_origin_file(checker, origin);
    if file_id < 0 { return TYPE_UNKNOWN; }
    let decl .= checker.all_declarations[origin];
    let file .= checker.parsed_files[file_id];
    let remote = checker.published_sources[file.source.start..file.source.end];
    if !spells(remote, decl.keyword, "const") || decl.type_start < decl.type_end || decl.initializer < 0 || decl.binding_leaf { return TYPE_UNKNOWN; }
    let nodes = checker.all_expressions[file.expressions.start..file.expressions.end];
    if decl.initializer >= nodes.len { return TYPE_UNKNOWN; }
    let initial .= nodes[ungroup(nodes, decl.initializer)];
    return if initial.kind == ExpressionKind.Leaf { literal_type(remote, initial.token) } else { TYPE_UNKNOWN };
}

fn append_inferred_seed_type(checker: Checker&, source: const u8[:], expressions: const Expression[:],
                             seed: i64, object: i64, owner: i64, values: i64, text: Diagnostics&) {
    text.text.push('{');
    var i = values;
    var next = expressions[object].left;
    while next >= 0 {
        let property .= expressions[next];
        if property.left < 0 || property.alternate >= 0 || property.token.kind != TokenKind.Identifier { break; }
        let value .= expressions[ungroup(expressions, property.left)];
        let empty_array = value.kind == ExpressionKind.Array && value.left < 0;
        let types = checker.seed_value_types[i];
        i += 1;
        var constituent = Diagnostics {};
        let tagged = types == TYPE_UNKNOWN && imported_scalar_intersection(checker, source, expressions, owner, property.left, constituent);
        if !empty_array && !tagged && types == TYPE_UNKNOWN { break; }
        text.text.push(' ');
        append_token(source, property.token, text.text);
        text.text.append(": ");
        if tagged { text.text.append("string & "); text.text.append(constituent.text); }
        else if empty_array { text.text.append("never[]"); }
        else { append_type(text, types); }
        text.text.push(';');
        next = property.right;
    }
    if next < 0 { text.text.append(" }"); }
    else {
        text.text.resize(0, 0);
        text.text.append("typeof ");
        append_token(source, expressions[seed].token, text.text);
    }
}

fn published_array_field_type(checker: Checker&, template: CallableResultTemplate, key: const u8[:],
                              element: u8, display: Diagnostics&) -> bool {
    if template.input_origin < 0 || element == TYPE_UNKNOWN { return false; }
    let file_id = callable_origin_file(checker, template.input_origin);
    if file_id < 0 { return false; }
    let file .= checker.parsed_files[file_id];
    let members = checker.all_type_members[file.members.start..file.members.end];
    let source = checker.published_sources[file.source.start..file.source.end];
    let declaration .= checker.all_declarations[template.input_origin];
    let range = declaration_type_shape(members, declaration);
    var index = range.start;
    while index < range.end {
        let field .= members[index];
        if field.kind == TypeSyntaxKind.ObjectProperty && object_member_name(source, field.token) == key && index + 1 < field.end {
            let annotation .= members[index + 1];
            let readonly = annotation.readonly_start >= 0 ||
                           (annotation.kind == TypeSyntaxKind.Generic && spells(source, annotation.token, "ReadonlyArray"));
            if readonly { display.text.append("readonly "); }
            append_type(display, element);
            display.text.append("[]");
            return readonly;
        }
        index = field.end;
    }
    return false;
}

recursive fn append_projected_elements(checker: Checker&, fields: Span, display: Diagnostics&, depth: i64, cost: i64&, detailed: bool) -> bool {
    let alternatives = checker.published_binding_properties[fields.start..fields.end];
    if alternatives.len > 1 && alternatives[0].name.start == BINDING_UNION_ALTERNATIVE {
        display.text.push('(');
        let abbreviated = !detailed && display.text.len > 160;
        for &alternative, index in alternatives {
            if alternative.name.start != BINDING_UNION_ALTERNATIVE || alternative.parameter.properties.start >= alternative.parameter.properties.end { return false; }
            if index > 0 { display.text.append(" | "); }
            cost += 2;
            if abbreviated || (detailed && cost > 160) { display.text.append("..."); }
            else if !append_projected_fields(checker, alternative.parameter.properties, display, depth, cost, detailed) { return false; }
        }
        display.text.push(')');
    } else if !append_projected_fields(checker, fields, display, depth, cost, detailed) { return false; }
    return true;
}

recursive fn append_projected_fields(checker: Checker&, fields: Span, display: Diagnostics&, depth: i64, cost: i64&, detailed: bool) -> bool {
    if depth == 0 || fields.start >= fields.end { return false; }
    display.text.append("{ ");
    for &field in checker.published_binding_properties[fields.start..fields.end] {
        if field.readonly_property { display.text.append("readonly "); }
        if field.name.start == BINDING_STRING_INDEX { display.text.append("[x: string]"); }
        else if field.name.start == BINDING_NUMBER_INDEX { display.text.append("[x: number]"); }
        else if field.name.start < 0 { return false; }
        else { display.text.append(checker.published_sources[field.name.start..field.name.end]); }
        if field.optional && field.name.start >= 0 { display.text.push('?'); }
        display.text.append(": ");
        if field.name.start >= 0 { cost += field.name.end - field.name.start + 1; }
        else { cost += 11; }
        let shape .= field.parameter;
        if shape.array {
            if shape.readonly_array { display.text.append("readonly "); }
            if shape.array_element_properties.start < shape.array_element_properties.end {
                if !append_projected_elements(checker, shape.array_element_properties, display, depth - 1, cost, detailed) { return false; }
            } else if shape.array_element != TYPE_UNKNOWN { append_type(display, shape.array_element); }
            else { return false; }
            display.text.append("[]");
        } else if shape.properties.start < shape.properties.end {
            if !append_projected_fields(checker, shape.properties, display, depth - 1, cost, detailed) { return false; }
        } else if field.literals.end == field.literals.start + 1 {
            let literal = checker.published_property_literals[field.literals.start];
            if literal.kind != TokenKind.String && literal.kind != TokenKind.Identifier { return false; }
            let name = projected_member_span(0, literal);
            cost += name.end - name.start + 2;
            display.text.push('"'); display.text.append(checker.published_sources[name.start..name.end]); display.text.push('"');
        } else if shape.unknown_type { display.text.append("unknown"); }
        else if shape.types != TYPE_UNKNOWN {
            let before = display.text.len;
            append_type(display, shape.types);
            cost += display.text.len - before;
        }
        else { return false; }
        if (shape.array || shape.properties.start < shape.properties.end) &&
           (shape.exact_nullish || (field.optional && !checker.exact_optional_property_types)) { display.text.append(" | undefined"); cost += 11; }
        if field.readonly_property && field.name.start >= 0 { cost += 9; }
        display.text.append("; ");
    }
    cost += 2;
    display.text.push('}');
    return true;
}

fn projected_callable_input(checker: Checker&, origin: i64, fields: Span, display: Diagnostics&) -> bool {
    let file_id = callable_origin_file(checker, origin);
    if file_id < 0 { return false; }
    let declaration .= checker.all_declarations[origin];
    if !declaration.alias || declaration.interface_type || declaration.type_end != declaration.type_start + 2 { return false; }
    let file .= checker.parsed_files[file_id];
    let nodes = checker.all_type_members[file.members.start..file.members.end];
    if nodes[declaration.type_start].kind != TypeSyntaxKind.Query ||
       nodes[declaration.type_start + 1].kind != TypeSyntaxKind.QueryProperty { return false; }
    var cost = 0;
    return append_projected_fields(checker, fields, display, 6, cost, false);
}

// TypeScript bounds each independently rendered diagnostic type at twice its 160-character display budget.
fn append_diagnostic_type(text: Diagnostics&, data: const u8[:]) {
    if data.len <= 320 { text.text.append(data); return; }
    var end = 317;
    while end > 0 && (data[end] & 192) == 128 { end -= 1; }
    text.text.append(data[..end]);
    text.text.append("...");
}

fn check_published_callable_result(checker: Checker&, source: const u8[:], path: const u8[:],
                                   expressions: const Expression[:], owner: i64, member: const Expression&,
                                   remote: Span, context: const ContextualTypeArguments&) {
    if !checker.strict_null_checks || member.left < 0 || member.alternate >= 0 { return; }
    let published = get(checker.callable_return_ranges, -2 - context.callable_source);
    if published == null { return; }
    let range: Span = published;
    let name = object_member_name(source, member.token);
    let text = checker.published_sources;
    for template in checker.callable_return_templates[range.start..range.end] {
        if text[template.callback.start..template.callback.end] != name { continue; }
        let seed, object = published_seed_expression(checker, source, expressions, owner, context.callable_seed, member.left, template);
        if object < 0 { return; }
        let field = imported_object_property(checker, name, remote);
        if field.parameters.start < 0 || field.parameters.start + 1 != field.parameters.end { return; }
        let fields = checker.published_callback_types[field.parameters.start].properties;
        let value = imported_value_member(checker, source, checker.declarations, expressions, owner, member.left);
        let supplied = get(checker.unary_result_types, value.value_origin);
        if supplied == null || supplied.container != template.container || !container_exposes_result(checker, template.container.origin) { return; }
        let values = checker.seed_value_count;
        var next = expressions[object].left;
        while next >= 0 {
            let shape = seed_scalar_type(checker, source, expressions, owner, expressions[next].left);
            if checker.seed_value_count == checker.seed_value_types.len { checker.seed_value_types.push(shape); }
            else { checker.seed_value_types[checker.seed_value_count] = shape; }
            checker.seed_value_count += 1;
            next = expressions[next].right;
        }
        let sibling = supplied_sibling_type(checker, source, expressions, owner, context.callable_seed, template);
        var constituent = Diagnostics {};
        let mismatch = published_seed_mismatch(checker, source, expressions, object, fields, owner, constituent);
        if mismatch < 0 { checker.seed_value_count = values; return; }
        let generic = text[supplied.generic.start..supplied.generic.end];
        let input = text[template.input.start..template.input.end];
        var actual = Diagnostics {};
        actual.text.push('<'); actual.text.append(generic); actual.text.append(">(");
        actual.text.append(text[supplied.parameter.start..supplied.parameter.end]);
        actual.text.append(": "); actual.text.append(generic); actual.text.append(") => ");
        if !append_published_container(checker, supplied, generic, actual) { checker.seed_value_count = values; return; }
        var inferred = Diagnostics {};
        append_inferred_seed_type(checker, source, expressions, seed, object, owner, values, inferred);
        checker.seed_value_count = values;
        var expected = Diagnostics {};
        expected.text.push('('); expected.text.append(text[template.parameter.start..template.parameter.end]);
        expected.text.append(": ");
        var expanded = Diagnostics {};
        let projected = projected_callable_input(checker, template.input_origin, fields, expanded);
        if projected { expected.text.append(expanded.text); }
        else { expected.text.append(input); }
        expected.text.append(") => ");
        var returned = Diagnostics {};
        let has_sibling = sibling.start < sibling.end &&
            append_published_container(checker, supplied, inferred.text, returned, sibling, template.destination);
        if !has_sibling {
            returned.text.resize(0, 0);
            returned.text.append(text[template.container_name.start..template.container_name.end]);
            returned.text.push('<');
            if checker.all_declarations[template.container.origin].generic_count == 1 { returned.text.append(inferred.text); }
            else { returned.text.append("..."); }
            returned.text.push('>');
        }
        let abbreviated_result = projected && expanded.text.len > 160 && (has_sibling || checker.all_declarations[template.container.origin].generic_count == 1);
        if abbreviated_result { expected.text.append(text[template.container_name.start..template.container_name.end]); expected.text.append("<...>"); }
        else { expected.text.append(returned.text); }
        seek_diagnostic(checker, source, member.token.start);
        report_named_type_mismatch(checker.diagnostics, path, checker.position, actual.text, expected.text);
        checker.diagnostics.text.append("  Type '");
        var detail = Diagnostics {};
        var cost = 0;
        if projected && expanded.text.len > 160 && !append_projected_fields(checker, fields, detail, 6, cost, true) { detail.text.resize(0, 0); }
        let detailed_input: const u8[:] = if detail.text.len > 0 { detail.text[..] }
                                          else if projected { expanded.text[..] } else { input };
        var detail_container = Diagnostics {};
        append_published_container(checker, supplied, detailed_input, detail_container);
        append_diagnostic_type(checker.diagnostics, detail_container.text[..]);
        checker.diagnostics.text.append("' is not assignable to type '");
        checker.diagnostics.text.append(returned.text);
        if supplied.exact_optional {
            checker.diagnostics.text.append("' with 'exactOptionalPropertyTypes: true'. Consider adding 'undefined' to the types of the target's properties.");
        } else { checker.diagnostics.text.append("'."); }
        checker.diagnostics.text.append("\n    Type '");
        append_diagnostic_type(checker.diagnostics, detailed_input);
        checker.diagnostics.text.append("' is not assignable to type '");
        checker.diagnostics.text.append(inferred.text);
        checker.diagnostics.text.append("'.\n      Types of property '");
        let key = checker.published_binding_properties[mismatch].name;
        let property = text[key.start..key.end];
        checker.diagnostics.text.append(property);
        checker.diagnostics.text.append("' are incompatible.\n        ");
        if constituent.text.len > 0 {
            checker.diagnostics.text.append("Type 'string' is not assignable to type 'string & ");
            checker.diagnostics.text.append(constituent.text);
            checker.diagnostics.text.append("'.\n          Type 'string' is not assignable to type '");
            checker.diagnostics.text.append(constituent.text);
            checker.diagnostics.text.append("'.\n");
            checker.failed = true;
            return;
        }
        var array = Diagnostics {};
        let element .= checker.published_binding_properties[mismatch].parameter;
        var readonly = published_array_field_type(checker, template, property, element.array_element, array);
        if projected && array.text.len == 0 {
            readonly = element.readonly_array;
            if readonly { array.text.append("readonly "); }
            if element.array_element != TYPE_UNKNOWN { append_type(array, element.array_element); }
            else {
                var element_cost = 0;
                if !append_projected_elements(checker, element.array_element_properties, array, 4, element_cost, true) { array.text.resize(0, 0); }
            }
            if array.text.len > 0 { array.text.append("[]"); }
        }
        if array.text.len == 0 {
            array.text.append(input); array.text.append("[\""); array.text.append(property); array.text.append("\"]");
        }
        checker.diagnostics.text.append(if readonly { "The type '" } else { "Type '" });
        checker.diagnostics.text.append(array.text);
        checker.diagnostics.text.append(if readonly { "' is 'readonly' and cannot be assigned to the mutable type 'never[]'.\n" }
                                        else { "' is not assignable to type 'never[]'.\n" });
        checker.failed = true;
        return;
    }
}
