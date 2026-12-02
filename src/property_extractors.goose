// A distributive conditional can select a required property and discard the other union members.
fn conditional_property_key(source: const u8[:], nodes: const TypeSyntax[:], span: Span) -> Token {
    let missing = Token { kind: TokenKind.End, start: 0, end: 0, line_break: false };
    let at = span.start;
    if span.end != at + 8 { return missing; }
    let subject .= nodes[at];
    let condition .= nodes[at + 1];
    let object .= nodes[at + 2];
    let field .= nodes[at + 3];
    let inferred .= nodes[at + 4];
    let variable .= nodes[at + 5];
    let yes .= nodes[at + 6];
    let no .= nodes[at + 7];
    if subject.kind != TypeSyntaxKind.Name || subject.keyof || subject.end != at + 1 ||
       condition.kind != TypeSyntaxKind.Conditional || condition.base_end != at + 6 ||
       condition.arguments != at + 7 || condition.end != span.end ||
       object.kind != TypeSyntaxKind.Object || object.keyof || object.end != condition.base_end ||
       field.kind != TypeSyntaxKind.ObjectProperty || field.optional || field.end != object.end ||
       (field.token.kind != TokenKind.Identifier && !plain_projection_literal(source, field.token)) ||
       inferred.kind != TypeSyntaxKind.Infer || inferred.conditional_start != at + 1 || inferred.end != field.end ||
       variable.kind != TypeSyntaxKind.TypeParameter ||
       yes.kind != TypeSyntaxKind.Name || yes.keyof || !spells(source, yes.token, source[variable.token.start..variable.token.end]) ||
       no.kind != TypeSyntaxKind.Name || no.keyof || !spells(source, no.token, "never") { return missing; }
    return field.token;
}

fn extracted_member(program: Program&, checker: Checker&, source: const u8[:], offset: i64, view: TypeView,
                    bindings: TypeViewBinding[>..<]&) -> TypeView, Span {
    let absent = Span { start: 0, end: 0 };
    if view.generic >= 0 || view.syntax.start >= view.syntax.end { return view, absent; }
    let nodes = checker.type_members;
    let head .= nodes[view.syntax.start];
    let key = conditional_property_key(source, nodes, view.syntax);
    if key.kind != TokenKind.End {
        let subject = type_view_slice(view, view.syntax.start, head.end);
        return resolve_type_view(checker, source, subject, bindings), projected_member_span(offset, key);
    }
    if head.arguments != 1 || head.base_end != view.syntax.end || head.keyof ||
       (head.kind != TypeSyntaxKind.Qualified && head.kind != TypeSyntaxKind.Generic) { return view, absent; }
    let local = type_view_declaration(checker, source, view);
    let origin = if local >= 0 { checker.declaration_base + local }
                 else { imported_named_type(checker, source, view.syntax, true).origin };
    let property = get(program.property_extractors, origin);
    if property == null { return view, absent; }
    let argument = type_argument_view(checker, view, 0);
    return resolve_type_view(checker, source, argument, bindings), property;
}

fn store_extracted_query(program: Program&, checker: Checker&, source: const u8[:], offset: i64,
                         start: i64, end: i64, scratch: BindingProperty[>..<]&) -> bool {
    var known = false;
    for index in start..end {
        let node .= checker.type_members[index];
        if node.arguments != 1 || (node.kind != TypeSyntaxKind.Generic && node.kind != TypeSyntaxKind.Qualified) ||
           node.base_end != node.end || node.end > end { continue; }
        let shape, _ = projected_type_query(program, checker, source, offset, Span { start: index, end: node.end },
                                            checker.type_owner, scratch);
        if !shape.array && shape.properties.start == shape.properties.end && shape.types == TYPE_UNKNOWN { continue; }
        var value = ExportedType { types: shape.types, properties: shape.properties, array_element_properties: shape.array_element_properties };
        if shape.array {
            value.array = InferenceShape { kind: if shape.readonly_array { InferenceShapeKind.ReadonlyArray } else { InferenceShapeKind.Array },
                                           types: shape.array_element };
        }
        stored_import_type(checker, -1 - index, value);
        checker.has_extracted_queries = true;
        known = true;
    }
    return known;
}

fn publish_extracted_queries(program: Program&, checker: Checker&, source: const u8[:], offset: i64) {
    if program.property_extractors.count == 0 || !checker.is_module { return; }
    let previous = checker.type_owner;
    var scratch: BindingProperty[>..<] = [];
    let generics = Span { start: checker.generic_start, end: checker.generic_end };
    for &declaration, owner in checker.declarations {
        checker.type_owner = owner;
        checker.generic_start = declaration.generic_start;
        checker.generic_end = declaration.generic_end;
        store_extracted_query(program, checker, source, offset, declaration.type_start, declaration.type_end, scratch);
        for index in declaration.parameter_start..declaration.parameter_end {
            let parameter .= checker.parameters[index];
            if store_extracted_query(program, checker, source, offset, parameter.type_start, parameter.type_end, scratch) {
                let types = resolve_annotation(checker, source, checker.declarations, checker.type_members, parameter.type_start, parameter.type_end);
                if types != TYPE_UNKNOWN { checker.parameter_types[index] = if parameter.optional { types | TYPE_UNDEFINED } else { types }; }
            }
        }
        for index in declaration.local_start..declaration.local_end {
            let local .= checker.locals[index];
            store_extracted_query(program, checker, source, offset, local.type_start, local.type_end, scratch);
        }
    }
    checker.type_owner = previous;
    checker.generic_start = generics.start;
    checker.generic_end = generics.end;
    if checker.has_extracted_queries { checker.published_binding_properties = program.binding_properties[..]; }
}

// Distribute the conditional over the published alternatives. An optional property
// does not satisfy a conditional that requires that property.
recursive fn extract_required_property(bindings: const BindingProperty[:], source: const u8[:], span: Span,
                                      key: const u8[:], remaining: i64) -> CallbackParameter {
    let fields = resolve_binding_shape(bindings, span);
    if remaining == 0 || fields.start >= fields.end { return CallbackParameter {}; }
    if bindings[fields.start].name.start != BINDING_UNION_ALTERNATIVE {
        let index = named_binding_property(bindings, source, fields, key);
        if index >= 0 && !bindings[index].optional { return bindings[index].parameter; }
        return CallbackParameter { types: TYPE_NEVER };
    }
    var result = CallbackParameter { types: TYPE_NEVER };
    for &alternative in bindings[fields.start..fields.end] {
        if alternative.name.start != BINDING_UNION_ALTERNATIVE { return CallbackParameter {}; }
        let branch = extract_required_property(bindings, source, alternative.parameter.properties, key, remaining - 1);
        if branch.types == TYPE_NEVER { continue; }
        result = if result.types == TYPE_NEVER { branch } else { union_property_parameter(bindings, result, branch) };
    }
    return result;
}
