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
