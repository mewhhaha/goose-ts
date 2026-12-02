// The rest tuple becomes the union supplying the tag-remapped handler keys.
struct RemappedFactory {
    method: Span,
    key: Span,
    parameters: Span,
    forwarders: Span,
    payload: RemappedInput = RemappedInput {},
    argument_member: Span = Span { start: 0, end: 0 },
}

struct RemappedInstance {
    factory: i64 = -1,
    fields: Span = Span { start: 0, end: 0 },
}

fn remapped_tuple_element(checker: Checker&, source: const u8[:], generics: Span, span: Span) -> bool {
    if span.end != span.start + 3 { return false; }
    let head .= checker.type_members[span.start];
    let nodes = checker.type_members;
    return head.base_end == span.start + 1 && head.end == span.end &&
           nodes[span.start + 1].kind == TypeSyntaxKind.IndexSuffix && nodes[span.start + 2].kind == TypeSyntaxKind.Name &&
           spells(source, nodes[span.start + 2].token, "number") &&
           type_parameter_index(source, nodes, generics, Span { start: span.start, end: head.base_end }) == 0;
}

fn remapped_handler_factory(program: Program&, checker: Checker&, source: const u8[:], offset: i64, owner: i64) {
    let declaration .= checker.declarations[owner];
    if declaration.type_start >= declaration.type_end || checker.values[owner].first_overload >= 0 { return; }
    let declared = declaration.function_declaration;
    let signature = if declared { declared_generic_signature(declaration) }
                    else { callable_annotation(checker, source, declaration.type_start, declaration.type_end) };
    if signature.generic_count != 1 || signature.parameters.start >= signature.parameters.end { return; }
    let span, next = required_object_parameter(checker, source, signature.parameters.start, declared);
    let rest = if declared { checker.parameters[signature.parameters.start].rest } else { checker.type_members[signature.parameters.start].rest };
    if !rest || next != signature.parameters.end { return; }
    let position = signature.parameters.start;
    let parameter = if declared { Span { start: checker.parameters[position].type_start, end: checker.parameters[position].type_end } }
                    else { Span { start: position + 1, end: checker.type_members[position].end } };
    if type_parameter_index(source, checker.type_members, signature.generics, parameter) != 0 { return; }
    let returned = TypeView { syntax: signature.returns, owner: owner };
    let indexed = type_argument_view(checker, returned, 0);
    if !remapped_tuple_element(checker, source, signature.generics, indexed.syntax) { return; }
    let group = type_view_declaration(checker, source, returned);
    if group < 0 { return; }
    let schema .= checker.declarations[group];
    if !schema.interface_type || schema.generic_count != 1 || contains(program.augmentation_heads, checker.declaration_base + group) { return; }
    let fields = declaration_type_shape(checker.type_members, schema);
    var forwards: Span[>..<] = [];
    var transforms: i64[>..<] = [];
    var names: Span[>..<] = [];
    var plan = RemappedFactory { method: Span { start: 0, end: 0 }, key: Span { start: 0, end: 0 },
                                 parameters: Span { start: 0, end: 0 }, forwarders: Span { start: 0, end: 0 } };
    let nodes = checker.type_members;
    var index = fields.start;
    while index < fields.end {
        let i = index;
        let field .= nodes[index];
        index = field.end;
        if field.kind != TypeSyntaxKind.ObjectProperty || field.optional { continue; }
        let method = callable_annotation(checker, source, i + 1, field.end);
        if method.parameters.start >= method.parameters.end || method.returns.start >= method.returns.end { continue; }
        let result = TypeView { syntax: method.returns, owner: group };
        let argument = type_argument_view(checker, result, 0);
        let generics = Span { start: schema.generic_start, end: schema.generic_end };
        if argument.syntax.start < argument.syntax.end && type_view_declaration(checker, source, result) == group &&
           type_parameter_index(source, nodes, generics, argument.syntax) == 0 {
            forwards.push(projected_member_span(offset, field.token));
        }
        if argument.syntax.start < argument.syntax.end && type_view_declaration(checker, source, result) == group &&
           type_parameter_index(source, nodes, generics, type_argument_view(checker, argument, 0).syntax) == 0 {
            let origin = delegation_container_origin(checker, source, argument);
            if contains(program.remapped_transforms, origin) {
                transforms.push(origin);
                names.push(projected_member_span(offset, field.token));
            }
        }
        let formal .= nodes[method.parameters.start];
        if formal.end != method.parameters.end || formal.optional || formal.rest { continue; }
        let bound = sole_object_parameter_bound(checker, source, method, Span { start: method.parameters.start + 1, end: formal.end });
        if bound.start >= bound.end { continue; }
        let input = TypeView { syntax: bound, owner: group };
        let used = type_argument_view(checker, input, 0);
        if type_parameter_index(source, nodes, generics, used.syntax) != 0 { continue; }
        let lookup = type_view_declaration(checker, source, input);
        if lookup < 0 { continue; }
        let alias .= checker.declarations[lookup];
        let first = alias.type_start;
        if !alias.alias || alias.interface_type || alias.generic_count != 1 || alias.type_end < first + 7 ||
           nodes[first].kind != TypeSyntaxKind.Mapped || nodes[first].end != alias.type_end { continue; }
        let key .= nodes[first + 1];
        let domain .= nodes[first + 2];
        let tag .= nodes[first + 3];
        if key.kind != TypeSyntaxKind.MappedKey || domain.end != first + 3 ||
           type_parameter_index(source, nodes, Span { start: alias.generic_start, end: alias.generic_end },
                                Span { start: first + 2, end: domain.end }) != 0 || !scan_spells(source, domain.token.end, "as") ||
           tag.kind != TypeSyntaxKind.Name || tag.base_end != first + 4 || tag.end != first + 6 ||
           !spells(source, key.token, source[tag.token.start..tag.token.end]) { continue; }
        let literal = literal_type_index(checker, tag.base_end, tag.end);
        if !plain_projection_literal(source, literal) { continue; }
        let value = TypeView { syntax: Span { start: tag.end, end: alias.type_end }, owner: lookup };
        let actual = type_argument_view(checker, value, 0);
        if actual.syntax.end != actual.syntax.start + 1 || !spells(source, key.token, source[nodes[actual.syntax.start].token.start..nodes[actual.syntax.start].token.end]) { continue; }
        let saved = checker.type_owner;
        checker.type_owner = lookup;
        var params = publish_callback_parameters(program, checker, source, checker.declarations, offset, value.syntax);
        var bindings: TypeViewBinding[>..<] = [];
        let resolved = resolve_type_view(checker, source, value, bindings);
        if params.start < 0 && resolved.syntax.start < resolved.syntax.end {
            checker.type_owner = resolved.owner;
            params = publish_callback_parameters(program, checker, source, checker.declarations, offset, resolved.syntax);
        }
        checker.type_owner = saved;
        if params.start < 0 || params.start >= params.end { continue; }
        if plan.method.start < plan.method.end { return; }
        plan.method = projected_member_span(offset, field.token);
        plan.key = projected_member_span(offset, literal);
        plan.parameters = params;
        let handler = delegation_container_origin(checker, source, value);
        let payload = get(program.remapped_inputs, handler);
        if payload != null { plan.payload = payload; }
        if resolved.syntax.start < resolved.syntax.end {
            let callback = callable_annotation(checker, source, resolved.syntax.start, resolved.syntax.end);
            if callback.parameters.start < callback.parameters.end {
                let at = callback.parameters.start + 1;
                let p .= nodes[at];
                let payload = literal_type_index(checker, p.base_end, p.end);
                if p.kind == TypeSyntaxKind.Name && p.base_end == at + 1 && p.end == nodes[at - 1].end && plain_projection_literal(source, payload) &&
                   resolved.bindings.start < resolved.bindings.end && spells(source, bindings[resolved.bindings.start].name, source[p.token.start..p.token.end]) {
                    plan.argument_member = projected_member_span(offset, payload);
                }
            }
        }
    }
    if plan.method.start >= plan.method.end { return; }
    if plan.payload.container >= 0 && plan.payload.slot >= 0 && plan.payload.slot < 64 {
        for origin, index in transforms {
            let recipe = get(program.remapped_transforms, origin);
            if recipe != null && recipe.container == plan.payload.container && (recipe.preserved & ((1 as u64) << plan.payload.slot)) != 0 {
                for name in program.remapped_forwarders[recipe.names.start..recipe.names.end] {
                    if same_projection_text(program, name, plan.key) { forwards.push(names[index]); break; }
                }
            }
        }
    }
    let start = program.remapped_forwarders.len;
    program.remapped_forwarders.append(forwards[..]);
    plan.forwarders = Span { start: start, end: program.remapped_forwarders.len };
    insert(program.remapped_factories, checker.declaration_base + owner, plan);
}

fn remapped_forwarder(checker: Checker&, factory: i64, name: const u8[:]) -> bool {
    let plan = get(checker.remapped_factories, factory);
    if plan == null { return false; }
    for key in checker.remapped_forwarders[plan.forwarders.start..plan.forwarders.end] {
        if checker.published_sources[key.start..key.end] == name { return true; }
    }
    return false;
}

recursive fn remapped_receiver(checker: Checker&, source: const u8[:], owner: i64, at: i64, remaining: i64) -> RemappedInstance {
    if remaining == 0 { return RemappedInstance {}; }
    let nodes = checker.expressions;
    let i = ungroup(nodes, at);
    let expr .= nodes[i];
    if expr.kind == ExpressionKind.Call && !expr.optional && !expr.construct && !expr.spread_arguments {
        let callee .= nodes[ungroup(nodes, expr.left)];
        if callee.kind != ExpressionKind.Property || callee.optional { return RemappedInstance {}; }
        let inner = remapped_receiver(checker, source, owner, callee.left, remaining - 1);
        if inner.factory >= 0 && remapped_forwarder(checker, inner.factory, object_member_name(source, callee.token)) { return inner; }
        return RemappedInstance {};
    }
    let imported .= imported_value_member(checker, source, checker.declarations, nodes, owner, i);
    if imported.has_value {
        let instance = get(checker.remapped_instances, imported.value_origin);
        if instance != null { return instance; }
    }
    if expr.kind == ExpressionKind.Leaf {
        let local = prior_const_initializer(checker, source, nodes, owner, i, expr.token.start);
        if local >= 0 { return remapped_receiver(checker, source, owner, local, remaining - 1); }
    }
    return RemappedInstance {};
}

fn remapped_operation_field(program: Program&, checker: Checker&, source: const u8[:], offset: i64, owner: i64,
                             original: i64, factory: RemappedFactory) -> ObjectCallback {
    let nodes = checker.expressions;
    var i = ungroup(nodes, original);
    for depth in 8 {
        let next = prior_const_initializer(checker, source, nodes, owner, i, nodes[i].token.start);
        if next < 0 { break; }
        i = next;
    }
    let call = nodes[i];
    if call.kind != ExpressionKind.Call || call.construct || call.optional || call.spread_arguments || call.type_arguments != 0 { return ObjectCallback {}; }
    var operation = call;
    var formal = -1;
    var wrapper = -1;
    let leaf = ungroup(nodes, call.left);
    if call.alternate == 1 && nodes[leaf].kind == ExpressionKind.Leaf {
        let local = prior_const_initializer(checker, source, nodes, owner, leaf, call.token.start);
        if local >= 0 {
            let arrow .= nodes[local];
            let returned = inferred_arrow_return(checker, arrow);
            if returned < 0 || arrow.generic_start >= arrow.generic_end { return ObjectCallback {}; }
            formal = arrow.right;
            if formal < 0 || nodes[formal].right >= 0 || nodes[formal].binding >= 0 || nodes[formal].rest ||
               type_parameter_index(source, checker.type_members, Span { start: arrow.generic_start, end: arrow.generic_end },
                                    Span { start: nodes[formal].left, end: nodes[formal].alternate }) != 0 { return ObjectCallback {}; }
            let generic .= checker.type_members[arrow.generic_start];
            if generic.end != arrow.generic_end || (!generic.const_parameter &&
               (generic.base_end != arrow.generic_start + 2 || !spells(source, checker.type_members[arrow.generic_start + 1].token, "string"))) { return ObjectCallback {}; }
            operation = nodes[ungroup(nodes, returned)];
            if operation.kind != ExpressionKind.Call || operation.optional || operation.construct || operation.spread_arguments || operation.type_arguments != 0 { return ObjectCallback {}; }
            wrapper = local;
        }
    }
    let creator .= imported_value_member(checker, source, checker.declarations, nodes, owner, operation.left);
    if !creator.has_value { return ObjectCallback {}; }
    let tag = value_property_recipe(program, creator.value_origin, program.sources[factory.key.start..factory.key.end], false, "");
    if tag == null || !tag.call || !tag.literal_argument || tag.argument < 0 || tag.argument >= operation.alternate { return ObjectCallback {}; }
    var at = operation.right;
    for n in tag.argument { at = nodes[at].right; }
    var tag_value = nodes[at].left;
    if formal >= 0 {
        let forwarded .= nodes[ungroup(nodes, tag_value)];
        let token = nodes[formal].token;
        if forwarded.kind != ExpressionKind.Leaf || !spells(source, forwarded.token, source[token.start..token.end]) { return ObjectCallback {}; }
        tag_value = nodes[call.right].left;
    }
    let name = computed_context_span(checker, source, nodes, owner, tag_value);
    if name.start >= name.end { return ObjectCallback {}; }
    if wrapper >= 0 {
        let self_name = nodes[wrapper].alternate;
        checker.arrow_scopes.push(ArrowScope { owner: owner, expression: wrapper, first_parameter: formal, self_name: self_name, immediately_called: false });
    }
    var params = factory.parameters;
    if factory.argument_member.start < factory.argument_member.end {
        let recipe = value_property_recipe(program, creator.value_origin, program.sources[factory.argument_member.start..factory.argument_member.end], false, "");
        if recipe != null && recipe.call && recipe.argument >= 0 && recipe.argument < operation.alternate && recipe.member.start == recipe.member.end {
            var p = operation.right;
            for n in recipe.argument { p = nodes[p].right; }
            let value = nodes[p].left;
            var member = ModuleExport {};
            if nodes[ungroup(nodes, value)].kind == ExpressionKind.Object {
                publish_inferred_object_properties(program, checker, checker.file_id, source, owner, value, member);
            }
            let types = check_expression(checker, source, "", checker.declarations, nodes, owner, value, false);
            let start = program.callback_types.len;
            program.callback_types.push(CallbackParameter { properties: member.object_properties, types: types });
            for other in params.start + 1..params.end { program.callback_types.push(program.callback_types[other]); }
            params = Span { start: start, end: program.callback_types.len };
        }
    }
    if factory.payload.container >= 0 {
        let ranges = get(program.remapped_source_ranges, creator.value_origin);
        if ranges != null {
            let range: Span = ranges;
            for n in range.start..range.end {
                let recipe = program.remapped_sources[n];
                if recipe.slot != factory.payload.slot || recipe.container != factory.payload.container || recipe.parameter >= operation.alternate { continue; }
                var arg = operation.right;
                for ordinal in recipe.parameter { arg = nodes[arg].right; }
                let options .= nodes[ungroup(nodes, nodes[arg].left)];
                if options.kind != ExpressionKind.Object { continue; }
                let value = object_literal_property(source, nodes, options.left, program.sources[recipe.field.start..recipe.field.end]);
                if value < 0 { continue; }
                if recipe.conditional {
                    let schema .= nodes[ungroup(nodes, value)];
                    let call = schema.kind == ExpressionKind.Call;
                    let target = if call { schema.left } else { ungroup(nodes, value) };
                    let member .= imported_value_member(checker, source, checker.declarations, nodes, owner, target);
                    let nominal = get(program.remapped_nominal_values, member.value_origin);
                    if nominal == null || nominal != call { continue; }
                }
                var scratch: BindingProperty[>..<] = [];
                let key = factory.payload.field;
                let shape, _ = projected_expression_member(program, checker, source, offset, owner, value, program.sources[key.start..key.end], 12, scratch);
                if shape.types == TYPE_UNKNOWN && shape.properties.start >= shape.properties.end { continue; }
                let start = program.callback_types.len;
                program.callback_types.push(shape);
                for other in params.start + 1..params.end { program.callback_types.push(program.callback_types[other]); }
                params = Span { start: start, end: program.callback_types.len };
                break;
            }
        }
    }
    if wrapper >= 0 { checker.arrow_scopes.pop(); }
    return ObjectCallback { name: name, parameters: params };
}

recursive fn publish_remapped_instance(program: Program&, checker: Checker&, source: const u8[:], offset: i64,
                                        owner: i64, at: i64, depth: i64) -> RemappedInstance {
    if depth == 0 { return RemappedInstance {}; }
    let nodes = checker.expressions;
    let call .= nodes[ungroup(nodes, at)];
    if call.kind != ExpressionKind.Call || call.optional || call.construct || call.spread_arguments || call.type_arguments != 0 { return RemappedInstance {}; }
    let creator .= imported_value_member(checker, source, checker.declarations, nodes, owner, call.left);
    let plan = get(program.remapped_factories, creator.value_origin);
    if plan == null {
        let callee .= nodes[ungroup(nodes, call.left)];
        if callee.kind != ExpressionKind.Property || callee.optional { return RemappedInstance {}; }
        let inner = publish_remapped_instance(program, checker, source, offset, owner, callee.left, depth - 1);
        if inner.factory >= 0 && remapped_forwarder(checker, inner.factory, object_member_name(source, callee.token)) { return inner; }
        return RemappedInstance {};
    }
    var fields: ObjectCallback[>..<] = [];
    var next = call.right;
    while next >= 0 {
        let field = remapped_operation_field(program, checker, source, offset, owner, nodes[next].left, plan);
        if field.name.start >= field.name.end { return RemappedInstance {}; }
        for previous in fields { if same_projection_text(program, field.name, previous.name) { return RemappedInstance {}; } }
        fields.push(field);
        next = nodes[next].right;
    }
    if fields.len == 0 { return RemappedInstance {}; }
    let first = program.object_callbacks.len;
    program.object_callbacks.append(fields[..]);
    return RemappedInstance { factory: creator.value_origin, fields: Span { start: first, end: program.object_callbacks.len } };
}
