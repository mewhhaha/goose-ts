// Preserve the nominal alias and its primitive union when a phantom property marks each arm.
struct PrimitiveIntersection {
    types: u8 = TYPE_UNKNOWN,
    domain: i32 = -1,
    tag: i32 = -1,
    name: Span = Span { start: 0, end: 0 },
    marker: Span = Span { start: 0, end: 0 },
    literal: Span = Span { start: 0, end: 0 },
}

fn publish_primitive_intersection(program: Program&, checker: Checker&, source: const u8[:], offset: i64,
                                   owner: i64, annotation: Span) {
    let decl .= checker.declarations[owner];
    if decl.interface_type || !decl.alias || annotation.start >= annotation.end { return; }
    let origin = checker.declaration_base + owner;
    if contains(program.primitive_intersections, origin) { return; }
    let nodes = checker.type_members;
    let first .= nodes[annotation.start];
    let input = TypeView { syntax: annotation, owner: owner };
    if decl.generic_count == 2 && first.end < annotation.end && nodes[first.end].intersection {
        let right = type_view_slice(input, first.end, annotation.end);
        let form .= nodes[first.end];
        if form.kind != TypeSyntaxKind.Generic || form.arguments != 1 || form.end != annotation.end || form.base_end != form.end { return; }
        let marker = type_view_declaration(checker, source, right);
        if marker < 0 { return; }
        let iface .= checker.declarations[marker];
        if !iface.interface_type || iface.generic_count != 1 || contains(program.augmentation_heads, checker.declaration_base + marker) { return; }
        let members = declaration_type_shape(nodes, iface);
        if members.start >= members.end || nodes[members.start].end != members.end || nodes[members.start].optional ||
           nodes[members.start].kind != TypeSyntaxKind.ComputedProperty { return; }
        let generics = Span { start: decl.generic_start, end: decl.generic_end };
        let base = type_parameter_index(source, nodes, generics, Span { start: annotation.start, end: first.end });
        let tag = type_parameter_index(source, nodes, generics, type_argument_view(checker, right, 0).syntax);
        if base < 0 || tag < 0 || base == tag { return; }
        insert(program.primitive_intersections, origin, PrimitiveIntersection { domain: base as i32, tag: tag as i32,
               marker: projected_member_span(offset, form.token) });
        return;
    }
    if decl.generic_count != 0 || first.arguments != 2 || first.end != annotation.end || first.base_end != annotation.end { return; }
    let constructor = delegation_container_origin(checker, source, input);
    let generic = get(program.primitive_intersections, constructor);
    if generic == null || generic.domain < 0 { return; }
    let literal = type_argument_view(checker, input, generic.tag);
    if literal.syntax.end != literal.syntax.start + 1 || !plain_projection_literal(source, nodes[literal.syntax.start].token) { return; }
    let value = type_argument_view(checker, input, generic.domain);
    var i = value.syntax.start;
    var types: u8 = TYPE_UNKNOWN;
    while i < value.syntax.end {
        let item .= nodes[i];
        if item.end != i + 1 || item.kind != TypeSyntaxKind.Name || item.intersection { return; }
        let primitive = primitive_type(source, item.token);
        if primitive == TYPE_UNKNOWN || (primitive & (TYPE_NUMBER | TYPE_STRING | TYPE_BOOLEAN | TYPE_BIGINT)) == 0 { return; }
        types |= primitive;
        i = item.end;
    }
    if types == TYPE_UNKNOWN { return; }
    insert(program.primitive_intersections, origin, PrimitiveIntersection { types: types, name: projected_member_span(offset, decl.name),
           marker: generic.marker, literal: projected_member_span(offset, nodes[literal.syntax.start].token) });
}

fn intersection_property_origin(checker: Checker&, source: const u8[:], annotation: Span) -> i64 {
    if annotation.end != annotation.start + 1 || checker.type_members[annotation.start].kind != TypeSyntaxKind.Name { return -1; }
    let view = TypeView { syntax: annotation, owner: checker.type_owner };
    let target = type_view_declaration(checker, source, view);
    return if target >= 0 { checker.declaration_base + target } else { imported_type_reference(checker, source, annotation).origin };
}

fn report_intersection_initializer(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64, value: i64, actual: u8, expected: u8) -> bool {
    if checker.primitive_intersection_fields.count == 0 || value < 0 { return false; }
    let expressions = checker.expressions;
    let expression .= expressions[ungroup(expressions, value)];
    var token = expression.token;
    var fields = Span { start: 0, end: 0 };
    if expression.kind == ExpressionKind.Leaf {
        let variable = source[expression.token.start..expression.token.end];
        let p = arrow_parameter(checker, source, expressions, owner, variable);
        if p < 0 || expressions[p].kind != ExpressionKind.ArrowParameter || expressions[p].binding < 0 ||
           expressions[p].left != expressions[p].alternate { return false; }
        let entry = direct_object_binding_member(source, expressions, expressions[p].binding, variable);
        if entry < 0 { return false; }
        token = expressions[entry].token;
        fields = imported_callback_parameter(checker, expressions, p).properties;
    } else if expression.kind == ExpressionKind.Property {
        let name = object_member_name(source, expression.token);
        fields = imported_expression_property(checker, source, checker.declarations, expressions, owner, expression.left,
                                               9223372036854775807, name).properties;
    } else { return false; }
    let field = named_binding_property(checker.published_binding_properties, checker.published_sources, fields, object_member_name(source, token));
    if field < 0 { return false; }
    let origin = get(checker.primitive_intersection_fields, checker.published_binding_properties[field].name);
    if origin == null { return false; }
    let info = get(checker.primitive_intersections, origin);
    if info == null || info.types != actual { return false; }
    append_diagnostic_position(checker.diagnostics, path, checker.position);
    checker.diagnostics.text.append("TS2322: Type '");
    checker.diagnostics.text.append(checker.published_sources[info.name.start..info.name.end]);
    checker.diagnostics.text.append("' is not assignable to type '");
    append_type(checker.diagnostics, expected);
    checker.diagnostics.text.append("'.\n");
    if (actual & (actual - 1)) == 0 && actual != TYPE_BOOLEAN { return true; }
    let primitives: u8[4] = [TYPE_STRING, TYPE_NUMBER, TYPE_BIGINT, TYPE_BOOLEAN];
    for member in primitives {
        if (actual & member) != 0 && !assignable(member, expected) {
            checker.diagnostics.text.append("  Type '");
            if member == TYPE_BOOLEAN { checker.diagnostics.text.append("false"); }
            else { append_type(checker.diagnostics, member); }
            checker.diagnostics.text.append(" & ");
            checker.diagnostics.text.append(checker.published_sources[info.marker.start..info.marker.end]);
            checker.diagnostics.text.append("<\"");
            for byte in checker.published_sources[info.literal.start..info.literal.end] {
                if byte == '"' { checker.diagnostics.text.push('\\'); }
                checker.diagnostics.text.push(byte);
            }
            checker.diagnostics.text.append("\">' is not assignable to type '");
            append_type(checker.diagnostics, expected);
            checker.diagnostics.text.append("'.\n");
            return true;
        }
    }
    return true;
}
