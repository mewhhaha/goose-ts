// A method taking (fields: F) => U and returning the same container over U can
// reuse the container's field projection for the object returned by the callback.
struct FieldMapperMethod {
    name: Span,
    arity: i32,
    returns_input: bool,
}

struct FieldMappingPlan {
    methods: Span,
    projection: ValuePropertyProjection,
}

fn mapped_result_parameter(program: Program&, checker: Checker&, source: const u8[:], view: TypeView,
                           generics: Span) -> bool {
    var item = view;
    for depth in 12 {
        if type_parameter_index(source, checker.type_members, generics, item.syntax) == 0 { return true; }
        if item.syntax.start >= item.syntax.end { return false; }
        let node .= checker.type_members[item.syntax.start];
        if node.arguments != 1 || node.keyof || node.base_end != item.syntax.end || node.end != item.syntax.end { return false; }
        if !projection_builtin(checker, source, item, "Readonly", 1) {
            let target = type_view_declaration(checker, source, item);
            if target >= 0 {
                let alias .= checker.declarations[target];
                if alias.generic_count != 1 || !alias.alias || alias.interface_type ||
                   !homomorphic_identity(checker, source, alias, declaration_type_shape(checker.type_members, alias)) { return false; }
            } else if !contains(program.homomorphic_aliases, imported_named_type(checker, source, item.syntax, true).origin) {
                return false;
            }
        }
        item = type_argument_view(checker, item, 0);
    }
    return false;
}

fn field_mapping_methods(program: Program&, checker: Checker&, source: const u8[:], offset: i64,
                         container: TypeView) -> Span {
    let start = program.field_mapper_methods.len;
    let empty = Span { start: start, end: start };
    let owner = type_view_declaration(checker, source, container);
    if owner < 0 { return empty; }
    let decl .= checker.declarations[owner];
    if !decl.interface_type || decl.generic_count != 1 || contains(program.augmentation_heads, checker.declaration_base + owner) { return empty; }
    let fields = declaration_type_shape(checker.type_members, decl);
    let nodes = checker.type_members;
    let receiver = Span { start: decl.generic_start, end: decl.generic_end };
    var at = fields.start;
    while at < fields.end {
        let index = at;
        let field .= nodes[index];
        at = field.end;
        if field.kind != TypeSyntaxKind.ObjectProperty || field.optional || field.end <= index + 1 ||
           nodes[index + 1].kind != TypeSyntaxKind.GenericFunction { continue; }
        let method = callable_annotation(checker, source, index + 1, field.end);
        if method.generic_count != 1 || method.parameters.start >= method.parameters.end ||
           spells(source, nodes[method.generics.start].token, object_member_name(source, nodes[decl.generic_start].token)) { continue; }
        let first, next = required_object_parameter(checker, source, method.parameters.start, false);
        if first.start >= first.end { continue; }
        var optional = true;
        var arity: i32 = 1;
        var arg = next;
        while arg < method.parameters.end {
            if !nodes[arg].optional || type_parameter_uses(checker, source, Span { start: arg + 1, end: nodes[arg].end },
                                                           nodes[method.generics.start].token) > 0 { optional = false; break; }
            arity += 1;
            arg = nodes[arg].end;
        }
        if !optional { continue; }
        let callback = callable_annotation(checker, source, first.start, first.end);
        if callback.generic_count != 0 || callback.parameters.start >= callback.parameters.end { continue; }
        let input, end = required_object_parameter(checker, source, callback.parameters.start, false);
        if end != callback.parameters.end || type_parameter_index(source, nodes, receiver, input) != 0 ||
           type_parameter_index(source, nodes, method.generics, callback.returns) != 0 { continue; }
        let returns = TypeView { syntax: method.returns, owner: owner };
        if returns.syntax.start >= returns.syntax.end || nodes[returns.syntax.start].arguments != 1 ||
           nodes[returns.syntax.start].base_end != returns.syntax.end || nodes[returns.syntax.start].keyof ||
           type_view_declaration(checker, source, returns) != owner { continue; }
        let argument = type_argument_view(checker, returns, 0);
        let returns_input = mapped_result_parameter(program, checker, source, argument, receiver);
        if !returns_input && !mapped_result_parameter(program, checker, source, argument, method.generics) { continue; }
        let name = object_member_name(source, field.token);
        var unique = true;
        var other = fields.start;
        while other < fields.end {
            let part .= nodes[other];
            if other != index && part.kind == TypeSyntaxKind.ObjectProperty && object_member_name(source, part.token) == name { unique = false; break; }
            other = part.end;
        }
        if unique { program.field_mapper_methods.push(FieldMapperMethod { name: projected_member_span(offset, field.token), arity: arity, returns_input: returns_input }); }
    }
    return Span { start: start, end: program.field_mapper_methods.len };
}

fn field_mapping_method(program: Program&, methods: Span, name: const u8[:], arguments: i64 = 0) -> i64 {
    for index in methods.start..methods.end {
        let method .= program.field_mapper_methods[index];
        if arguments <= method.arity && program.sources[method.name.start..method.name.end] == name { return index; }
    }
    return -1;
}

fn callback_field_name(source: const u8[:], expressions: const Expression[:], parameter: const Expression&,
                       value: const Expression&) -> const u8[:] {
    if parameter.binding < 0 && value.kind == ExpressionKind.Property && !value.optional {
        let receiver .= expressions[ungroup(expressions, value.left)];
        if receiver.kind == ExpressionKind.Leaf && spells(source, receiver.token, object_member_name(source, parameter.token)) {
            return object_member_name(source, value.token);
        }
    } else if value.kind == ExpressionKind.Leaf && parameter.binding >= 0 {
        let bound = direct_object_binding_member(source, expressions, parameter.binding, object_member_name(source, value.token));
        if bound >= 0 && expressions[bound].alternate < 0 { return object_member_name(source, expressions[bound].token); }
    }
    return "";
}

fn field_mapping_body(checker: Checker&, expressions: const Expression[:], arrow: const Expression&) -> i64 {
    if arrow.kind != ExpressionKind.Arrow || arrow.async_function || arrow.generator ||
       arrow.generic_start != arrow.generic_end || arrow.type_start != arrow.type_end { return -1; }
    if arrow.right >= 0 {
        let param .= expressions[arrow.right];
        if param.right >= 0 || param.rest || param.optional || param.default_value >= 0 || param.left != param.alternate { return -1; }
    }
    var body = arrow.left;
    if arrow.body >= 0 {
        let statements .= checker.statements[arrow.body];
        if statements.kind != StatementKind.Block || statements.child < 0 { return -1; }
        let ret .= checker.statements[statements.child];
        if ret.kind != StatementKind.Return || ret.next >= 0 { return -1; }
        body = ret.expression;
    }
    return if body >= 0 && expressions[ungroup(expressions, body)].kind == ExpressionKind.Object { body } else { -1 };
}

// Each output field records one known property of its original field descriptor.
// Reconstruct those properties to contextually type the mapper's input parameter.
fn field_mapper_input(program: Program&, properties: Span, descriptor_key: Span) -> CallbackParameter {
    var inputs: BindingProperty[>..<] = [];
    for index in properties.start..properties.end {
        let field = program.binding_properties[index];
        if field.name.start < 0 { continue; }
        let first = program.binding_properties.len;
        // An optional output adds undefined independently of the descriptor type.
        if !field.optional {
            program.binding_properties.push(BindingProperty { name: descriptor_key, parameter: field.parameter, literals: field.literals });
        }
        inputs.push(BindingProperty { name: field.name,
            parameter: CallbackParameter { properties: Span { start: first, end: program.binding_properties.len }, instance: true } });
    }
    let first = program.binding_properties.len;
    program.binding_properties.append(inputs);
    return CallbackParameter { properties: Span { start: first, end: program.binding_properties.len }, instance: true };
}

fn publish_field_mapping_context(program: Program&, origin: i64, projections: const ValuePropertyProjection[:]) {
    if program.field_mapping_plans.len == 0 || contains(program.factory_method_contexts, origin) { return; }
    for &value in projections {
        if value.literal.field_mapping_plan < 0 || (!value.instance && value.properties.start >= value.properties.end) { continue; }
        let plan = program.field_mapping_plans[value.literal.field_mapping_plan];
        let input = field_mapper_input(program, value.properties, plan.projection.member);
        let parameter = program.callback_types.len;
        program.callback_types.push(input);
        let methods = program.object_callbacks.len;
        for &method in program.field_mapper_methods[plan.methods.start..plan.methods.end] {
            let key = method.name;
            program.object_callbacks.push(ObjectCallback { mapper_arity: method.arity, name: key, parameters: Span { start: parameter, end: parameter + 1 } });
            insert(program.factory_method_names, program.sources[key.start..key.end], true);
        }
        insert(program.factory_method_contexts, origin, Span { start: methods, end: program.object_callbacks.len });
        return;
    }
}

fn prepare_field_mapping_contexts(program: Program&, checker: Checker&, source: const u8[:], file: i64) {
    if program.field_mapping_plans.len == 0 { return; }
    let expressions = checker.expressions;
    let all_methods = Span { start: 0, end: program.field_mapper_methods.len };
    let sites = program.parsed[file].arrow_method_calls;
    for index in program.arrow_method_calls[sites.start..sites.end] {
        let call .= expressions[index];
        let callee .= expressions[ungroup(expressions, call.left)];
        if field_mapping_method(program, all_methods, object_member_name(source, callee.token)) < 0 { continue; }
        let value .= expressions[ungroup(expressions, callee.left)];
        var origin = -1;
        if value.kind == ExpressionKind.Leaf {
            let name = object_member_name(source, value.token);
            let imported = get(checker.imports, name);
            if imported != null { origin = imported.member.value_origin; }
            else {
                let local = get(checker.symbols, name);
                if local == null { continue; }
                origin = checker.declaration_base + local;
                if !contains(program.value_property_ranges, origin) {
                    let member = ModuleExport { has_value: true, value_origin: origin };
                    publish_inferred_value_properties(program, checker, source, program.parsed[file].source.start, member);
                }
            }
        } else if value.kind == ExpressionKind.Property {
            let base .= expressions[ungroup(expressions, value.left)];
            if base.kind != ExpressionKind.Leaf { continue; }
            let imported = get(checker.imports, object_member_name(source, base.token));
            if imported == null || imported.namespace_start < 0 { continue; }
            let entry = bound_namespace_value(checker, source, Span { start: imported.namespace_start, end: imported.namespace_end }, value.token);
            if entry != null { origin = entry.member.value_origin; }
        }
        if origin < 0 || contains(program.factory_method_contexts, origin) { continue; }
        let range = get(program.value_property_ranges, origin);
        if range != null { publish_field_mapping_context(program, origin, program.value_property_projections[range.start..range.end]); }
    }
    if program.factory_method_contexts.count > 0 { refresh_class_callback_types(program, checker, false); }
}

recursive fn mapped_call_result(program: Program&, checker: Checker&, source: const u8[:], offset: i64, owner: i64,
                                call: const Expression&, name: const u8[:], remaining: i64,
                                scratch: BindingProperty[>..<]&) -> CallbackParameter, ProjectedLiteral {
    let empty = CallbackParameter {};
    let absent = ProjectedLiteral {};
    let expressions = checker.expressions;
    let callee .= expressions[ungroup(expressions, call.left)];
    if callee.kind != ExpressionKind.Property || callee.optional { return empty, absent; }
    let arrow = pipeline_argument(expressions, call, 0);
    let callback .= expressions[arrow];
    if callback.kind != ExpressionKind.Arrow { return empty, absent; }
    let key = object_member_name(source, callee.token);
    let methods = Span { start: 0, end: program.field_mapper_methods.len };
    if field_mapping_method(program, methods, key, call.alternate) < 0 { return empty, absent; }
    let receiver, marker = projected_expression_member(program, checker, source, offset, owner, callee.left,
                                                       name, remaining - 1, scratch);
    if marker.field_mapping_plan < 0 || (!receiver.instance && receiver.properties.start >= receiver.properties.end) { return empty, absent; }
    let plan = program.field_mapping_plans[marker.field_mapping_plan];
    let method = field_mapping_method(program, plan.methods, key, call.alternate);
    if method < 0 { return empty, absent; }
    if expressions[ungroup(expressions, callee.left)].kind == ExpressionKind.Call && checker.arrow_scopes.len == 0 &&
       !contains(checker.field_mapper_inputs, arrow) {
        let input = field_mapper_input(program, receiver.properties, plan.projection.member);
        insert(checker.field_mapper_inputs, arrow, input);
    }
    if program.field_mapper_methods[method].returns_input { return receiver, marker; }
    let body = field_mapping_body(checker, expressions, callback);
    if body < 0 { return empty, absent; }
    checker.arrow_scopes.push(ArrowScope { owner: owner, expression: arrow, first_parameter: callback.right,
                                          self_name: callback.alternate, immediately_called: false });
    let fields, known = projected_object_properties(program, checker, source, offset, owner, body, plan.projection,
                                                    remaining - 1, scratch, true, callback.right, receiver.properties);
    checker.arrow_scopes.pop();
    if !known { return empty, absent; }
    return CallbackParameter { properties: fields, instance: true }, marker;
}
