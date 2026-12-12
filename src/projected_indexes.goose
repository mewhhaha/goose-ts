// An indexed mapped type may choose its modifiers from literal properties of a type argument.
struct ProjectedIndex {
    key_argument: i32,
    key_member: Span,
    value_argument: i32 = -1,
    value_member: Span = Span { start: 0, end: 0 },
    yes: i32 = -1,
    no: i32 = -1,
    optional: bool = false,
    readonly: bool = false,
}

fn projected_member_span(offset: i64, token: Token) -> Span {
    let quoted = if token.kind == TokenKind.String { 1 } else { 0 };
    return Span { start: offset + token.start + quoted, end: offset + token.end - quoted };
}

fn projected_index_operand(checker: Checker&, source: const u8[:], offset: i64, view: TypeView,
                           bindings: TypeViewBinding[>..<]&) -> i32, Span {
    let absent = Span { start: 0, end: 0 };
    let head .= checker.type_members[view.syntax.start];
    if head.kind != TypeSyntaxKind.Name || head.keyof || head.base_end + 2 != view.syntax.end ||
       head.end != view.syntax.end { return -1, absent; }
    let token = literal_type_index(checker, head.base_end, head.end);
    if !plain_projection_literal(source, token) { return -1, absent; }
    let base = resolve_type_view(checker, source, type_view_slice(view, view.syntax.start, head.base_end), bindings);
    return base.generic, projected_member_span(offset, token);
}

recursive fn project_index_annotation(program: Program&, checker: Checker&, source: const u8[:], offset: i64,
                                      input: TypeView, bindings: TypeViewBinding[>..<]&, signature: CallableAnnotation,
                                      declared: bool, result: TypeView, arrow: i64, remaining: i64, plans: ProjectedIndex[>..<]&) -> i32 {
    if remaining == 0 { return -1; }
    let view = resolve_type_view(checker, source, input, bindings);
    let start = view.syntax.start;
    let end = view.syntax.end;
    if view.generic >= 0 || start >= end { return -1; }
    let nodes = checker.type_members;
    let head .= nodes[start];
    var plan = ProjectedIndex { key_argument: -1, key_member: Span { start: 0, end: 0 } };
    if head.kind == TypeSyntaxKind.Mapped {
        if end - start != 8 || head.base_end != end || nodes[start + 1].kind != TypeSyntaxKind.MappedKey { return -1; }
        let key, key_member = projected_index_operand(checker, source, offset, type_view_slice(view, start + 2, start + 5), bindings);
        let value, value_member = projected_index_operand(checker, source, offset, type_view_slice(view, start + 5, end), bindings);
        if key < 0 || value < 0 { return -1; }
        plan.key_member = key_member;
        plan.value_member = value_member;
        plan.key_argument = projection_argument(checker, source, signature, declared, result, bindings, key, arrow);
        plan.value_argument = projection_argument(checker, source, signature, declared, result, bindings, value, arrow);
        if plan.value_argument < 0 { return -1; }
        var modifier = scan(source, head.token.end);
        if spells(source, modifier, "+") { modifier = scan(source, modifier.end); }
        plan.readonly = spells(source, modifier, "readonly");
        let close_index = scan(source, nodes[start + 4].token.end);
        let close_key = scan(source, close_index.end);
        if !spells(source, close_index, "]") || !spells(source, close_key, "]") { return -1; }
        plan.optional = nodes[start + 1].optional && !scan_spells(source, close_key.end, "-");
    } else {
        let test = type_view_condition(nodes, view.syntax);
        if test < 0 || !literal_object_predicate(nodes, test + 1, nodes[test].base_end) { return -1; }
        let generic = resolve_type_view(checker, source, type_view_slice(view, start, test), bindings);
        if generic.generic < 0 { return -1; }
        plan.key_argument = projection_argument(checker, source, signature, declared, result, bindings, generic.generic, arrow);
        plan.key_member = projected_member_span(offset, nodes[test + 2].token);
        plan.value_member = projected_member_span(offset, nodes[test + 3].token);
        let condition .= nodes[test];
        plan.yes = project_index_annotation(program, checker, source, offset, type_view_slice(view, condition.base_end, condition.arguments),
                                             bindings, signature, declared, result, arrow, remaining - 1, plans);
        if plan.yes < 0 { return -1; }
        plan.no = project_index_annotation(program, checker, source, offset, type_view_slice(view, condition.arguments, end),
                                            bindings, signature, declared, result, arrow, remaining - 1, plans);
        if plan.no < 0 { return -1; }
    }
    if plan.key_argument < 0 { return -1; }
    let index = program.projected_indexes.len + plans.len;
    plans.push(plan);
    return index as i32;
}

// A factory can prepend a fixed property to the fields of a mapped type.
// Follow the property's indexed accesses to prove it forwards a type parameter.
fn projected_tag_parameter(program: Program&, checker: Checker&, source: const u8[:], input: TypeView,
                           key: Span, bindings: TypeViewBinding[>..<]&) -> i32 {
    let nodes = checker.type_members;
    var subject = input;
    for step in 8 {
        var properties: ValuePropertyView[>..<] = [];
        collect_value_property_views(program, checker, source, subject, bindings, properties, 12);
        var found = false;
        for &property in properties {
            if !same_projection_text(program, property.name, key) { continue; }
            let view = resolve_type_view(checker, source, property.annotation, bindings);
            if view.generic >= 0 { return view.generic; }
            if view.syntax.start >= view.syntax.end { return -1; }
            let base = nodes[view.syntax.start].base_end;
            if base + 2 != view.syntax.end { return -1; }
            let token = literal_type_index(checker, base, view.syntax.end);
            if token.kind != TokenKind.String || object_member_name(source, token) != program.sources[key.start..key.end] {
                return -1;
            }
            subject = type_view_slice(view, view.syntax.start, base);
            found = true;
            break;
        }
        if !found { break; }
    }
    return -1;
}

fn preserves_string_literal(checker: Checker&, source: const u8[:], signature: CallableAnnotation, generic: i32) -> bool {
    var parameter = signature.generics.start;
    for ordinal in generic { parameter = checker.type_members[parameter].end; }
    let node .= checker.type_members[parameter];
    return node.const_parameter || (parameter + 1 < node.base_end &&
        (resolve_annotation(checker, source, checker.declarations, checker.type_members, parameter + 1, node.base_end) & TYPE_STRING) != 0);
}

fn tagged_record_plan(program: Program&, checker: Checker&, source: const u8[:], offset: i64,
                      annotation: TypeView, bindings: TypeViewBinding[>..<]&, signature: CallableAnnotation,
                      declared: bool, result: TypeView, arrow: i64, projection: ValuePropertyProjection&) -> i32 {
    if annotation.bindings.end != annotation.bindings.start + 1 { return -1; }
    let binding = bindings[annotation.bindings.start];
    let fields = resolve_projection_view(program, checker, source, binding.value, bindings);
    if fields.generic >= 0 || fields.syntax.end <= fields.syntax.start + 3 { return -1; }
    let nodes = checker.type_members;
    let head .= nodes[fields.syntax.start];
    if head.kind != TypeSyntaxKind.Object || head.end >= fields.syntax.end || head.end <= fields.syntax.start + 2 ||
       !nodes[head.end].intersection { return -1; }
    let tag .= nodes[fields.syntax.start + 1];
    if tag.kind != TypeSyntaxKind.ObjectProperty || tag.optional || tag.end != head.end { return -1; }
    let rest = resolve_type_view(checker, source, type_view_slice(fields, head.end, fields.syntax.end), bindings);
    if rest.generic < 0 { return -1; }
    var mapped = annotation;
    mapped.bindings = Span { start: bindings.len, end: bindings.len + 1 };
    bindings.push(TypeViewBinding { name: binding.name, value: rest });
    var candidate = ValuePropertyProjection { name: projection.name, call: true, pipe_origin: projection.pipe_origin };
    let ordinal = projected_record_plan(program, checker, source, offset, mapped, bindings, candidate, 12);
    if ordinal != rest.generic || !candidate.mapped || candidate.optional || candidate.union_elements { return -1; }
    let field = type_view_slice(fields, fields.syntax.start + 2, tag.end);
    let generic = projected_tag_parameter(program, checker, source, field, candidate.member, bindings);
    if generic < 0 || generic == ordinal { return -1; }
    candidate.literal_tag = preserves_string_literal(checker, source, signature, generic);
    candidate.tag_argument = projection_argument(checker, source, signature, declared, result, bindings, generic, arrow);
    if candidate.tag_argument < 0 { return -1; }
    candidate.tag_name = projected_member_span(offset, tag.token);
    projection = candidate;
    return ordinal;
}

fn append_projected_tag(program: Program&, checker: Checker&, source: const u8[:], offset: i64,
                        call: const Expression&, recipe: const ValuePropertyProjection&, fields: Span) -> Span {
    let argument = projected_call_operand(checker.expressions, call, recipe.tag_argument);
    if argument < 0 { return fields; }
    let value .= checker.expressions[ungroup(checker.expressions, argument)];
    if value.kind != ExpressionKind.Leaf || value.token.kind != TokenKind.String { return fields; }
    let name = program.sources[recipe.tag_name.start..recipe.tag_name.end];
    if named_binding_property(program.binding_properties[..], program.sources[..], fields, name) >= 0 { return fields; }
    let literal = program.property_literals.len;
    if recipe.literal_tag {
        var token = value.token;
        token.start += offset;
        token.end += offset;
        program.property_literals.push(token);
    }
    var start = fields.start;
    if fields.start >= fields.end { start = program.binding_properties.len; }
    else if fields.end != program.binding_properties.len {
        start = program.binding_properties.len;
        for index in fields.start..fields.end {
            let copy = program.binding_properties[index];
            program.binding_properties.push(copy);
        }
    }
    program.binding_properties.push(BindingProperty {
        name: recipe.tag_name, parameter: CallbackParameter { types: TYPE_STRING },
        literals: Span { start: literal, end: program.property_literals.len }, readonly_property: recipe.readonly_fields,
        object_nullish: 0,
    });
    return Span { start: start, end: program.binding_properties.len };
}

fn projected_call_operand(expressions: const Expression[:], call: const Expression&, position: i32) -> i64 {
    if position < 0 || position >= call.alternate { return -1; }
    var argument = call.right;
    for earlier in position { argument = expressions[argument].right; }
    return expressions[argument].left;
}

recursive fn evaluate_projected_index(program: Program&, checker: Checker&, source: const u8[:], offset: i64, owner: i64,
                                      call: const Expression&, initial: i32, remaining: i64,
                                      scratch: BindingProperty[>..<]&) -> CallbackParameter {
    var current = initial;
    while current >= 0 {
        let plan = program.projected_indexes[current];
        let key = projected_call_operand(checker.expressions, call, plan.key_argument);
        if key < 0 { break; }
        let shape, literal = projected_expression_member(program, checker, source, offset, owner, key,
                    program.sources[plan.key_member.start..plan.key_member.end], remaining - 1, scratch);
        if plan.yes >= 0 {
            if literal.multiple || literal.text.start >= literal.text.end { break; }
            current = if same_projection_text(program, literal.text, plan.value_member) { plan.yes } else { plan.no };
            continue;
        }
        if !literal.broad_index || (shape.types != TYPE_STRING && shape.types != TYPE_NUMBER) { break; }
        let value = projected_call_operand(checker.expressions, call, plan.value_argument);
        if value < 0 { break; }
        var field, _ = projected_expression_member(program, checker, source, offset, owner, value,
                         program.sources[plan.value_member.start..plan.value_member.end], remaining - 1, scratch);
        if field.types == TYPE_UNKNOWN && !field.unknown_type && !field.array && field.properties.start >= field.properties.end { break; }
        if plan.optional && field.types != TYPE_UNKNOWN {
            field.types |= TYPE_UNDEFINED;
            field.exact_nullish = true;
        }
        let name = if shape.types == TYPE_STRING { BINDING_STRING_INDEX } else { BINDING_NUMBER_INDEX };
        let first = program.binding_properties.len;
        program.binding_properties.push(BindingProperty { name: Span { start: name, end: name }, parameter: field,
                                                         readonly_property: plan.readonly });
        return CallbackParameter { properties: Span { start: first, end: first + 1 }, instance: true };
    }
    return CallbackParameter {};
}

// A wrapper may add null or undefined directly to an indexed type parameter.
fn project_nullable_index(checker: Checker&, source: const u8[:], offset: i64,
                          view: TypeView, bindings: TypeViewBinding[>..<]&, signature: CallableAnnotation,
                          declared: bool, result: TypeView, arrow: i64, projection: ValuePropertyProjection&) {
    let selected = nonnull_union_constituent(checker, source, view.syntax);
    if selected.start >= selected.end { return; }
    let argument, key = projected_index_operand(checker, source, offset,
                                                type_view_slice(view, selected.start, selected.end), bindings);
    if argument < 0 { return; }
    var nullish: u8 = 0;
    var at = view.syntax.start;
    while at < view.syntax.end {
        let part .= checker.type_members[at];
        if at != selected.start {
            if spells(source, part.token, "null") { nullish |= TYPE_NULL; }
            else if spells(source, part.token, "undefined") { nullish |= TYPE_UNDEFINED; }
            else { return; }
        }
        at = part.end;
    }
    let position = projection_argument(checker, source, signature, declared, result, bindings, argument, arrow);
    if position < 0 { return; }
    projection.argument = position;
    projection.member = key;
    projection.nullish_members = nullish;
}

// A mapped tuple can project one generic member together with fixed null or undefined members.
fn project_nullish_tuple_member(program: Program&, checker: Checker&, source: const u8[:], offset: i64,
                                mapped: TypeView, bindings: TypeViewBinding[>..<]&, signature: CallableAnnotation,
                                declared: bool, result: TypeView, arrow: i64, projection: ValuePropertyProjection&) {
    let nodes = checker.type_members;
    var candidate = ValuePropertyProjection { name: projection.name };
    let tuple = mapped_member_source(program, checker, source, offset, mapped, bindings, candidate);
    if !candidate.union_elements || tuple.generic >= 0 || tuple.syntax.start >= tuple.syntax.end ||
       (nodes[tuple.syntax.start].kind != TypeSyntaxKind.Tuple || nodes[tuple.syntax.start].keyof ||
        nodes[tuple.syntax.start].base_end != tuple.syntax.end) { return; }
    var ordinal: i32 = -1;
    var nullish: u8 = 0;
    var next = tuple.syntax.start + 1;
    while next < tuple.syntax.end {
        let element .= nodes[next];
        if element.kind != TypeSyntaxKind.TupleElement || element.optional || element.rest { return; }
        let argument = resolve_type_view(checker, source, type_view_slice(tuple, next + 1, element.end), bindings);
        if argument.generic >= 0 {
            if ordinal >= 0 && ordinal != argument.generic { return; }
            ordinal = argument.generic;
        } else {
            var parts: ValuePropertyView[>..<] = [];
            collect_value_property_views(program, checker, source, argument, bindings, parts, 10);
            var types: u8 = 0;
            for &part in parts {
                if part.name != candidate.member && !same_projection_text(program, part.name, candidate.member) { continue; }
                let annotation = resolve_type_view(checker, source, part.annotation, bindings);
                if bare_view_name(checker, source, annotation, "undefined") { types = TYPE_UNDEFINED; }
                if bare_view_name(checker, source, annotation, "null") { types = TYPE_NULL; }
                break;
            }
            if types == 0 { return; }
            nullish |= types;
        }
        next = element.end;
    }
    if ordinal < 0 || nullish == 0 { return; }
    let position = projection_argument(checker, source, signature, declared, result, bindings, ordinal, arrow);
    if position >= 0 {
        projection.argument = position;
        projection.member = candidate.member;
        projection.nullish_members = nullish;
    }
}

fn project_wrapped_indexed_member(program: Program&, checker: Checker&, source: const u8[:], offset: i64,
                                   view: TypeView, bindings: TypeViewBinding[>..<]&, signature: CallableAnnotation,
                                   declared: bool, result: TypeView, arrow: i64, projection: ValuePropertyProjection&) {
    let nodes = checker.type_members;
    let head .= nodes[view.syntax.start];
    let key = literal_type_index(checker, head.base_end, view.syntax.end);
    if key.kind != TokenKind.String || !plain_projection_literal(source, key) { return; }
    let base = resolve_type_view(checker, source, type_view_slice(view, view.syntax.start, head.base_end), bindings);
    if base.generic >= 0 || base.syntax.start >= base.syntax.end { return; }
    var properties: ValuePropertyView[>..<] = [];
    collect_value_property_views(program, checker, source, base, bindings, properties, 10);
    for &property in properties {
        if program.sources[property.name.start..property.name.end] != object_member_name(source, key) { continue; }
        let mapped = resolve_type_view(checker, source, property.annotation, bindings);
        var literal = property.literal;
        if !literal.multiple && literal.text.start == literal.text.end && mapped.generic < 0 && mapped.syntax.start < mapped.syntax.end {
            literal = projected_string_literal(checker, source, offset, mapped.syntax);
        }
        if literal.multiple || literal.text.start < literal.text.end {
            projection.literal = literal;
            projection.types = TYPE_STRING;
            return;
        }
        if mapped.generic >= 0 || mapped.syntax.start >= mapped.syntax.end || nodes[mapped.syntax.start].kind != TypeSyntaxKind.Mapped { return; }
        project_nullish_tuple_member(program, checker, source, offset, mapped, bindings, signature, declared, result, arrow, projection);
        return;
    }
}

// Collect only the literal selectors used by conditional aliases that actually contain an indexed map.
fn collect_index_projection_names(program: Program&, source: const u8[:], offset: i64, nodes: const TypeSyntax[:],
                                  first: i64, end: i64) {
    var indexed = false;
    for i in first..end {
        if nodes[i].kind == TypeSyntaxKind.Mapped && nodes[i].base_end == i + 8 &&
           nodes[i + 2].kind == TypeSyntaxKind.Name && !nodes[i + 2].keyof &&
           nodes[i + 3].kind == TypeSyntaxKind.IndexSuffix && nodes[i + 6].kind == TypeSyntaxKind.IndexSuffix {
            indexed = true; break;
        }
    }
    if !indexed { return; }
    for i in first..end {
        let condition .= nodes[i];
        if condition.kind != TypeSyntaxKind.Conditional || !literal_object_predicate(nodes, i + 1, condition.base_end) { continue; }
        let token = nodes[i + 2].token;
        let name = object_member_name(source, token);
        if !contains(program.value_query_names, name) { insert(program.value_query_names, name, projected_member_span(offset, token)); }
    }
}
