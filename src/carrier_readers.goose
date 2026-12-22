// Keep the declaration identity so unrelated generic types cannot supply the payload.
fn single_carrier(checker: Checker&, source: const u8[:], owner: i64, span: Span) -> i32, Span {
    let empty = Span { start: 0, end: 0 };
    if span.start >= span.end { return -1, empty; }
    if checker.type_members[span.start].arguments != 1 { return -1, empty; }
    let view = TypeView { syntax: span, owner: owner };
    let origin = delegation_container_origin(checker, source, view);
    if origin < 0 || !checker.all_declarations[origin].interface_type { return -1, empty; }
    return origin as i32, type_argument_view(checker, view, 0).syntax;
}

// A phantom argument cannot be inferred by matching the interface name.
fn exposes_carrier_argument(checker: Checker&, source: const u8[:], origin: i32) -> bool {
    if origin < checker.declaration_base || origin >= checker.declaration_base + checker.declarations.len { return false; }
    let decl .= checker.all_declarations[origin];
    if !decl.interface_type || decl.generic_count != 1 ||
       multiple_named_interfaces(checker, object_member_name(source, decl.name)) { return false; }
    let nodes = checker.type_members;
    let fields = declaration_type_shape(nodes, decl);
    if fields.start + 2 != fields.end || nodes[fields.start].kind != TypeSyntaxKind.ObjectProperty ||
       nodes[fields.start].optional { return false; }
    let generic = Span { start: decl.generic_start, end: decl.generic_end };
    return type_parameter_index(source, nodes, generic, Span { start: fields.start + 1, end: fields.end }) == 0;
}

// Resolve the true branch of F extends { result: unknown }
// ? (F & { input: A })["result"] : ... . The concrete F must expose
// result as a carrier of this["input"], with an unknown input slot.
fn type_lambda_carrier(checker: Checker&, source: const u8[:], owner: i64,
                       application: Span, instance: Span) -> i32 {
    if !signature_atom(checker, instance) { return -1; }
    let index = local_record_declaration(checker, source, application, owner);
    let concrete = local_record_declaration(checker, source, instance, owner);
    if index < 0 || concrete < 0 { return -1; }
    let alias .= checker.declarations[index];
    let nodes = checker.type_members;
    let start = alias.type_start;
    if !alias.alias || alias.generic_count != 2 || start + 5 >= alias.type_end ||
       nodes[start].kind != TypeSyntaxKind.Name || nodes[start].keyof ||
       !spells(source, nodes[start].token, object_member_name(source, nodes[alias.generic_start].token)) ||
       nodes[start + 1].kind != TypeSyntaxKind.Conditional || nodes[start + 1].end != alias.type_end ||
       nodes[start + 1].base_end != start + 5 || nodes[start + 2].kind != TypeSyntaxKind.Object ||
       nodes[start + 3].kind != TypeSyntaxKind.ObjectProperty || nodes[start + 3].optional ||
       !spells(source, nodes[start + 4].token, "unknown") { return -1; }
    let result = object_member_name(source, nodes[start + 3].token);
    let group = start + 5;
    let suffix = nodes[group].base_end;
    if nodes[group].kind != TypeSyntaxKind.Group || nodes[group].keyof || suffix <= group + 1 ||
       suffix + 2 != nodes[group].end || nodes[group].end != nodes[start + 1].arguments ||
       nodes[suffix].kind != TypeSyntaxKind.IndexSuffix || nodes[suffix + 1].token.kind != TokenKind.String ||
       object_member_name(source, nodes[suffix + 1].token) != result { return -1; }
    let second = nodes[alias.generic_start].end;
    let shape = tag_intersection(source, nodes, nodes[second].token, group + 1, suffix);
    if shape.alias < 0 || !spells(source, nodes[shape.alias].token, object_member_name(source, nodes[start].token)) { return -1; }
    let slot = object_member_name(source, nodes[shape.record + 1].token);
    var fields: i64[>..<] = [];
    if slot == result || multiple_named_interfaces(checker, object_member_name(source, checker.declarations[concrete].name)) ||
       !constraint_interface_fields(checker, source, checker.declaration_base + concrete, fields) { return -1; }
    var input = false;
    var output: i32 = -1;
    for field in fields {
        let member .= nodes[field];
        if member.optional { continue; }
        let name = object_member_name(source, member.token);
        if name == slot && field + 2 == member.end && spells(source, nodes[field + 1].token, "unknown") { input = true; }
        if name != result { continue; }
        let origin, payload = single_carrier(checker, source, concrete, Span { start: field + 1, end: member.end });
        let at = payload.start;
        if origin < 0 || at + 3 != payload.end || !spells(source, nodes[at].token, "this") ||
           nodes[at + 1].kind != TypeSyntaxKind.IndexSuffix || nodes[at + 2].token.kind != TokenKind.String ||
           object_member_name(source, nodes[at + 2].token) != slot { return -1; }
        output = origin;
    }
    return if input { output } else { -1 };
}

fn carrier_reference(checker: Checker&, source: const u8[:], owner: i64, value: i64) -> Span {
    let index = ungroup(checker.expressions, value);
    let item .= checker.expressions[index];
    if item.kind != ExpressionKind.Leaf || item.token.kind != TokenKind.Identifier { return Span { start: 0, end: 0 }; }
    return literal_reference_annotation(checker, source, owner, index);
}

// For (Record<string, A>, (value: A) => B), infer A from the first
// argument before checking the callback, including on overloaded values.
fn record_input_callback(checker: Checker&, source: const u8[:], owner: i64, call: const Expression&) -> Span {
    let empty = Span { start: -1, end: -1 };
    if owner < 0 || call.optional || call.construct || call.spread_arguments || call.type_arguments != 0 ||
       call.alternate != 2 { return empty; }
    let expressions = checker.expressions;
    let object .= expressions[pipeline_argument(expressions, call, 0)];
    if object.kind != ExpressionKind.Object || object.left < 0 { return empty; }
    let arrow .= expressions[pipeline_argument(expressions, call, 1)];
    if arrow.kind != ExpressionKind.Arrow || arrow.right < 0 || arrow.generic_start != arrow.generic_end { return empty; }
    let param .= expressions[arrow.right];
    if param.right >= 0 || param.rest || param.binding >= 0 || param.default_value >= 0 ||
       param.left != param.alternate { return empty; }
    let syntax = carrier_reference(checker, source, owner, call.left);
    if syntax.start >= syntax.end { return empty; }
    let target = DeclaredType { file: checker.file_id, syntax: syntax, owner: checker.declaration_base + owner };
    let view, signature = declared_callable_type(checker, target, 2);
    if view.file != checker.file_id || signature.generic_count == 0 ||
       signature.generics.end - signature.generics.start != signature.generic_count ||
       signature.parameters.start >= signature.parameters.end { return empty; }
    let input, second = required_object_parameter(checker, source, signature.parameters.start, false);
    let nodes = checker.type_members;
    if second >= signature.parameters.end || !required_record_map(checker, source, owner, input) ||
       !spells(source, nodes[input.start + 1].token, "string") { return empty; }
    let callback, last = required_object_parameter(checker, source, second, false);
    if last != signature.parameters.end || callback.start >= callback.end { return empty; }
    let item = unary_callback_formal(checker, source, TypeView { syntax: callback, owner: owner });
    let value = Span { start: input.start + 2, end: input.end };
    let parameter = type_parameter_index(source, nodes, signature.generics, value);
    if parameter < 0 || type_parameter_index(source, nodes, signature.generics, item.syntax) != parameter { return empty; }
    var inferred = TYPE_UNKNOWN;
    var next = object.left;
    while next >= 0 {
        let member .= expressions[next];
        if member.left < 0 || member.alternate >= 0 || spells(source, member.token, "...") { return empty; }
        let literal .= expressions[ungroup(expressions, member.left)];
        if literal.kind != ExpressionKind.Leaf { return empty; }
        let types = literal_type(source, literal.token);
        if types != TYPE_NUMBER && types != TYPE_STRING && types != TYPE_BOOLEAN { return empty; }
        if inferred != TYPE_UNKNOWN && inferred != types { return empty; }
        inferred = types;
        next = member.right;
    }
    let context = CallbackParameter { types: inferred };
    return pipeline_callback_context(checker, context);
}

// In make(instance)(container, callback), the outer call binds the type
// constructor. Its projection tells us which input supplies the callback type.
fn curried_carrier_callback(checker: Checker&, source: const u8[:], owner: i64, call: const Expression&) -> Span {
    let empty = Span { start: -1, end: -1 };
    let expressions = checker.expressions;
    if owner < 0 || call.optional || call.construct || call.spread_arguments || call.type_arguments != 0 ||
       call.alternate != 2 { return empty; }
    let callee = ungroup(expressions, call.left);
    let init = if expressions[callee].kind == ExpressionKind.Call { callee }
               else { prior_const_initializer(checker, source, expressions, owner, callee, call.token.start) };
    if init < 0 { return empty; }
    let factory .= expressions[init];
    if factory.kind != ExpressionKind.Call || factory.optional || factory.construct || factory.spread_arguments ||
       factory.alternate != 1 || factory.type_arguments != 0 { return empty; }
    let syntax = carrier_reference(checker, source, owner, factory.left);
    let outer = callable_annotation(checker, source, syntax.start, syntax.end);
    if outer.generic_count != 1 || outer.parameters.start >= outer.parameters.end { return empty; }
    let formal, next = required_object_parameter(checker, source, outer.parameters.start, false);
    if next != outer.parameters.end { return empty; }
    let expected, parameter = single_carrier(checker, source, owner, formal);
    if !exposes_carrier_argument(checker, source, expected) ||
       type_parameter_index(source, checker.type_members, outer.generics, parameter) != 0 { return empty; }
    let argument = carrier_reference(checker, source, owner, pipeline_argument(expressions, factory, 0));
    let actual, instance = single_carrier(checker, source, owner, argument);
    if actual != expected { return empty; }
    let inner = callable_annotation(checker, source, outer.returns.start, outer.returns.end);
    if inner.generic_count != 2 || inner.parameters.start >= inner.parameters.end { return empty; }
    let input, second = required_object_parameter(checker, source, inner.parameters.start, false);
    let nodes = checker.type_members;
    if second >= inner.parameters.end || input.start >= input.end || nodes[input.start].kind != TypeSyntaxKind.Generic ||
       nodes[input.start].arguments != 2 || nodes[input.start].base_end != input.end || nodes[input.start].keyof { return empty; }
    let callback, last = required_object_parameter(checker, source, second, false);
    if last != inner.parameters.end || callback.start >= callback.end { return empty; }
    let view = TypeView { syntax: input, owner: owner };
    let item = unary_callback_formal(checker, source, TypeView { syntax: callback, owner: owner });
    if type_parameter_index(source, nodes, outer.generics, type_argument_view(checker, view, 0).syntax) != 0 ||
       type_parameter_index(source, nodes, inner.generics, type_argument_view(checker, view, 1).syntax) != 0 ||
       type_parameter_index(source, nodes, inner.generics, item.syntax) != 0 { return empty; }
    let container = carrier_reference(checker, source, owner, pipeline_argument(expressions, call, 0));
    let origin, payload = single_carrier(checker, source, owner, container);
    if !exposes_carrier_argument(checker, source, origin) || payload.start >= payload.end ||
       type_lambda_carrier(checker, source, owner, input, instance) != origin { return empty; }
    let value = DeclaredType { file: checker.file_id, syntax: payload, owner: checker.declaration_base + owner };
    let offset = checker.imported_context_types.len;
    push_declared_callback_parameter(checker, value, false, false);
    insert(checker.callback_type_arguments, offset, payload);
    return Span { start: offset, end: offset + 1 };
}

fn signature_reader_carrier(checker: Checker&, source: const u8[:], owner: i64, syntax: Span) -> i32 {
    if syntax.start >= syntax.end || checker.type_members[syntax.start].kind != TypeSyntaxKind.GenericFunction { return -1; }
    let call = callable_annotation(checker, source, syntax.start, syntax.end);
    let first = call.parameters.start;
    if call.generic_count != 1 || first >= call.parameters.end ||
       type_parameter_index(source, checker.type_members, call.generics, call.returns) != 0 { return -1; }
    let param .= checker.type_members[first];
    if param.end != call.parameters.end || param.optional || param.rest { return -1; }
    let carrier, payload = single_carrier(checker, source, owner, Span { start: first + 1, end: param.end });
    return if carrier >= 0 && type_parameter_index(source, checker.type_members, call.generics, payload) == 0 { carrier } else { -1 };
}

// Only use a reader overload when no other signature accepts one argument.
fn unary_carrier_reader(checker: Checker&, source: const u8[:], owner: i64, span: Span) -> i32 {
    var index = span.start;
    var selected = -1;
    while index < span.end {
        let item .= checker.type_members[index];
        if item.kind == TypeSyntaxKind.Function || item.kind == TypeSyntaxKind.GenericFunction {
            let call = callable_annotation(checker, source, index, item.end);
            if call.parameters.start < call.parameters.end {
                let next = checker.type_members[call.parameters.start].end;
                if next == call.parameters.end || checker.type_members[next].optional || checker.type_members[next].rest {
                    if selected >= 0 { return -1; }
                    selected = index;
                }
            }
        }
        index = item.end;
    }
    if selected < 0 { return -1; }
    return signature_reader_carrier(checker, source, owner, Span { start: selected, end: checker.type_members[selected].end });
}

// Recognize the callback overload <T>(make: (...) => T): Container<T>
// and curried identity transformations returning <U extends Container<any>>(u: U) => U.
fn record_carrier_factory(checker: Checker&, source: const u8[:], owner: i64, span: Span, result: GenericCallResult&) {
    let nodes = checker.type_members;
    if nodes[span.start].base_end != span.end || nodes[span.start].keyof { return; }
    let group = nodes[span.start].kind == TypeSyntaxKind.Object;
    var at = if group { span.start + 1 } else { span.start };
    var factory: i32 = -1;
    var identity: i32 = -1;
    while at < span.end {
        let item .= nodes[at];
        let first = at;
        at = item.end;
        if item.kind != TypeSyntaxKind.Function && item.kind != TypeSyntaxKind.GenericFunction { continue; }
        let call = callable_annotation(checker, source, first, at);
        let input = call.parameters.start;
        if input >= call.parameters.end || nodes[input].end != call.parameters.end || nodes[input].optional ||
           nodes[input].rest || call.returns.start >= call.returns.end { continue; }
        // A wrapper <A, T>(f: (a: A) => T) => (a: A) => T keeps the
        // callback result intact when the returned function is applied.
        if !group && call.generic_count == 2 && input + 1 < call.parameters.end &&
           nodes[input + 1].kind == TypeSyntaxKind.Function && nodes[call.returns.start].kind == TypeSyntaxKind.Function {
            let before = callable_annotation(checker, source, input + 1, call.parameters.end);
            let after = callable_annotation(checker, source, call.returns.start, call.returns.end);
            let a = before.parameters.start;
            let b = after.parameters.start;
            if a < before.parameters.end && b < after.parameters.end && nodes[a].end == before.parameters.end &&
               nodes[b].end == after.parameters.end && !nodes[a].optional && !nodes[b].optional && !nodes[a].rest && !nodes[b].rest {
                let key = type_parameter_index(source, nodes, call.generics, Span { start: a + 1, end: before.parameters.end });
                let value = type_parameter_index(source, nodes, call.generics, before.returns);
                result.forwards_callback = key >= 0 && value >= 0 && key != value &&
                    type_parameter_index(source, nodes, call.generics, Span { start: b + 1, end: after.parameters.end }) == key &&
                    type_parameter_index(source, nodes, call.generics, after.returns) == value;
            }
        } else if call.generic_count == 1 && input + 1 < call.parameters.end && nodes[input + 1].kind == TypeSyntaxKind.Function {
            let fn_type = callable_annotation(checker, source, input + 1, call.parameters.end);
            if type_parameter_index(source, nodes, call.generics, fn_type.returns) != 0 { continue; }
            let carrier, payload = single_carrier(checker, source, owner, call.returns);
            if carrier < 0 || type_parameter_index(source, nodes, call.generics, payload) != 0 { continue; }
            if factory >= 0 && factory != carrier { return; }
            factory = carrier;
        } else if nodes[call.returns.start].kind == TypeSyntaxKind.GenericFunction {
            let inner = callable_annotation(checker, source, call.returns.start, call.returns.end);
            let param = inner.parameters.start;
            if inner.generic_count != 1 || param >= inner.parameters.end || nodes[param].end != inner.parameters.end ||
               nodes[param].optional || nodes[param].rest ||
               type_parameter_index(source, nodes, inner.generics, inner.returns) != 0 ||
               type_parameter_index(source, nodes, inner.generics, Span { start: param + 1, end: inner.parameters.end }) != 0 { continue; }
            let bound = Span { start: inner.generics.start + 1, end: nodes[inner.generics.start].base_end };
            let carrier, _ = single_carrier(checker, source, owner, bound);
            if carrier < 0 { continue; }
            if identity >= 0 && identity != carrier { return; }
            identity = carrier;
        }
    }
    if factory >= 0 && identity < 0 { result.annotated_factory = factory; }
    if identity >= 0 && factory < 0 { result.identity_stage = identity; }
}

fn callback_carrier_array(checker: Checker&, source: const u8[:], owner: i64, index: i64) -> i32, Span {
    let empty = Span { start: 0, end: 0 };
    let expressions = checker.expressions;
    let root = ungroup(expressions, index);
    let call .= expressions[root];
    if call.kind != ExpressionKind.Call { return -1, empty; }
    let receiver = pipeline_method_receiver(checker, source, expressions, call);
    let base .= expressions[if receiver >= 0 { ungroup(expressions, receiver) } else { root }];
    if base.kind != ExpressionKind.Call || base.alternate != 1 || base.construct || base.optional ||
       base.type_arguments != 0 || base.spread_arguments { return -1, empty; }
    let arrow .= expressions[pipeline_argument(expressions, base, 0)];
    if arrow.kind != ExpressionKind.Arrow || arrow.generator || arrow.async_function ||
       arrow.type_start >= arrow.type_end { return -1, empty; }
    let factory .= imported_value_member(checker, source, checker.declarations, expressions, owner, base.left);
    let carrier = factory.generic_result.annotated_factory;
    if carrier < 0 { return -1, empty; }
    if receiver >= 0 {
        let mask = get(checker.pipe_arities, carrier as i64);
        if mask == null || (mask & ((1 as i64) << call.alternate)) == 0 { return -1, empty; }
        var step = call.right;
        while step >= 0 {
            let stage .= expressions[ungroup(expressions, expressions[step].left)];
            if stage.kind != ExpressionKind.Call || stage.construct || stage.optional || stage.type_arguments != 0 ||
               stage.alternate != 1 || stage.spread_arguments { return -1, empty; }
            let transform .= imported_value_member(checker, source, checker.declarations, expressions, owner, stage.left);
            if transform.generic_result.identity_stage != carrier { return -1, empty; }
            step = expressions[step].right;
        }
    }
    let element = array_element_annotation(checker, source, arrow.type_start, arrow.type_end);
    if element.start >= element.end { return -1, empty; }
    return carrier, Span { start: arrow.type_start, end: arrow.type_end };
}

fn annotated_reader_carrier(checker: Checker&, source: const u8[:], owner: i64, span: Span) -> i32 {
    if span.start >= span.end { return -1; }
    let head .= checker.type_members[span.start];
    if head.kind == TypeSyntaxKind.GenericFunction { return signature_reader_carrier(checker, source, owner, span); }
    if head.kind == TypeSyntaxKind.Object && head.base_end == span.end {
        return unary_carrier_reader(checker, source, owner, Span { start: span.start + 1, end: span.end });
    }
    if (head.kind != TypeSyntaxKind.Name && head.kind != TypeSyntaxKind.Qualified) || head.keyof ||
       head.base_end != span.end || head.end != span.end || head.arguments > 0 { return -1; }
    let name = source[head.token.start..head.token.end];
    if declared_type_parameter(checker, source, name) || local_type_alias(checker, name, head.token.start) >= 0 { return -1; }
    let local = type_view_declaration(checker, source, TypeView { syntax: span, owner: owner });
    if local < 0 { return imported_type_reference(checker, source, span).reader_carrier; }
    let declaration .= checker.declarations[local];
    if !declaration.alias || declaration.generic_count > 0 { return -1; }
    let shape = declaration_type_shape(checker.type_members, declaration);
    if declaration.interface_type { return unary_carrier_reader(checker, source, local, shape); }
    return signature_reader_carrier(checker, source, local, shape);
}

// Record how a unary generic function relates its argument to the wrapped value.
fn record_generic_carrier(checker: Checker&, source: const u8[:], owner: i64, result: GenericCallResult&) {
    if owner < 0 || owner >= checker.declarations.len { return; }
    let declaration .= checker.declarations[owner];
    if declaration.generic_count != 1 || declaration.async_function || declaration.generator ||
       declaration.parameter_end != declaration.parameter_start + 1 || declaration.rest_parameter { return; }
    if checker.values[owner].first_overload >= 0 || declaration.overload_signature { return; }
    let parameter .= checker.parameters[declaration.parameter_start];
    if parameter.optional || parameter.default_value >= 0 || spells(source, parameter.name, "this") { return; }
    let generics = Span { start: declaration.generic_start, end: declaration.generic_end };
    let returns = Span { start: declaration.type_start, end: declaration.type_end };
    let input = Span { start: parameter.type_start, end: parameter.type_end };
    let read = type_parameter_index(source, checker.type_members, generics, returns) == 0;
    let carrier = if read { input } else { returns };
    let origin, payload = single_carrier(checker, source, owner, carrier);
    if origin < 0 || type_parameter_index(source, checker.type_members, generics, payload) != 0 { return; }
    result.carrier = origin;
    if !read {
        result.carrier_value = type_parameter_index(source, checker.type_members, generics, input) == 0;
        let callback = callable_annotation(checker, source, input.start, input.end);
        result.carrier_callback = callback.generic_count == 0 &&
            type_parameter_index(source, checker.type_members, generics, callback.returns) == 0;
    }
    result.reads_carrier = read;
}

struct PublishedCarrierArray {
    carrier: i32,
    element: u8,
    fields: Span,
    untyped: UntypedKind,
    unknown_element: bool,
}

struct CarrierPayload {
    published: i64 = -1,
    annotation: Span = Span { start: 0, end: 0 },
    expression: i64 = -1,
    owner: i64 = -1,
    callback: bool = false,
    local_context: i64 = -1,
    context: Span = Span { start: -1, end: -1 },
}

fn reader_carrier(checker: Checker&, source: const u8[:], expressions: const Expression[:], owner: i64,
                  call: const Expression&, reader: const ModuleExport&, annotated: Span) -> i32 {
    if reader.has_value { return if reader.generic_result.reads_carrier { reader.generic_result.carrier } else { -1 }; }
    let callee = ungroup(expressions, call.left);
    let name .= expressions[callee];
    if name.kind != ExpressionKind.Leaf || name.token.kind != TokenKind.Identifier { return -1; }
    var span = annotated;
    if span.start < 0 {
        let first, last, _ = expression_annotation(checker, source, checker.declarations, expressions, owner, callee);
        span = Span { start: first, end: last };
    }
    if span.start < span.end { return annotated_reader_carrier(checker, source, owner, span); }
    let param = arrow_parameter(checker, source, expressions, owner, source[name.token.start..name.token.end]);
    if param >= 0 {
        return if expressions[param].binding < 0 { imported_callback_parameter(checker, expressions, param).reader_carrier } else { -1 };
    }
    let local = result_function_target(checker, source, expressions, owner, callee);
    var shape = GenericCallResult {};
    record_generic_carrier(checker, source, local, shape);
    return if shape.reads_carrier { shape.carrier } else { -1 };
}

fn read_carrier_payload(checker: Checker&, source: const u8[:], expressions: const Expression[:], owner: i64,
                        call: const Expression&, reader: const ModuleExport&,
                        annotated: Span = Span { start: -1, end: -1 }) -> CarrierPayload {
    if call.construct || call.optional || call.spread_arguments || call.alternate != 1 || call.type_arguments > 1 {
        return CarrierPayload {};
    }
    let carrier = reader_carrier(checker, source, expressions, owner, call, reader, annotated);
    if carrier < 0 { return CarrierPayload {}; }
    if call.type_arguments == 1 { return CarrierPayload { annotation: explicit_call_type_argument(checker.type_members, call, 0) }; }
    var index = pipeline_argument(expressions, call, 0);
    var scope = owner;
    loop {
        let value .= expressions[index];
        if value.kind == ExpressionKind.Call {
            // A nullary factory such as memo(() => make(...), deps) forwards
            // the returned call unchanged when its signature returns T.
            let _, returned = inferred_factory_expression(checker, source, checker.declarations, expressions, scope, value);
            if returned < 0 { break; }
            let inner = ungroup(expressions, returned);
            if expressions[inner].kind != ExpressionKind.Call { break; }
            index = inner;
            continue;
        }
        let first, last, _ = expression_annotation(checker, source, checker.declarations, expressions, scope, index);
        if first < last {
            let origin, payload = single_carrier(checker, source, scope, Span { start: first, end: last });
            return if origin == carrier { CarrierPayload { annotation: payload } } else { CarrierPayload {} };
        }
        if checker.carrier_arrays.count > 0 {
            let member .= imported_value_member(checker, source, checker.declarations, expressions, scope, index);
            let stored = get(checker.carrier_arrays, member.value_origin);
            if stored != null && member.parameter_start < 0 && stored.carrier == carrier {
                return CarrierPayload { published: member.value_origin };
            }
        }
        let prior = prior_const_initializer(checker, source, expressions, scope, index, value.token.start);
        if prior < 0 { return CarrierPayload {}; }
        if local_reference(checker, index) < 0 {
            let symbol = get(checker.symbols, source[value.token.start..value.token.end]);
            if symbol != null { scope = symbol; }
        }
        index = prior;
    }
    let origin, annotation = callback_carrier_array(checker, source, scope, index);
    if origin == carrier { return CarrierPayload { annotation: annotation }; }
    return factory_carrier_payload(checker, source, expressions, scope, expressions[index], carrier);
}

fn applied_callback_array(checker: Checker&, source: const u8[:], expressions: const Expression[:],
                          owner: i64, call: const Expression&, carrier: i32) -> Span {
    let empty = Span { start: 0, end: 0 };
    let target = ungroup(expressions, call.left);
    let init = if expressions[target].kind == ExpressionKind.Call { target }
               else { prior_const_initializer(checker, source, expressions, owner, target, call.token.start) };
    if init < 0 { return empty; }
    let wrapper .= expressions[init];
    if wrapper.kind != ExpressionKind.Call || wrapper.alternate != 1 || wrapper.construct || wrapper.optional ||
       wrapper.spread_arguments || wrapper.type_arguments != 0 { return empty; }
    let callback = pipeline_argument(expressions, wrapper, 0);
    let arrow .= expressions[callback];
    let body = forwarded_arrow_result(checker, expressions, arrow);
    if body < 0 || arrow.async_function { return empty; }
    let factory .= imported_value_member(checker, source, checker.declarations, expressions, owner, wrapper.left);
    if !factory.generic_result.forwards_callback { return empty; }
    open_delegated_callback(checker, expressions, DelegatedValue { owner: owner, callback: callback });
    let wrapped, payload = callback_carrier_array(checker, source, owner, body);
    checker.arrow_scopes.pop();
    return if wrapped == carrier { payload } else { empty };
}

fn factory_carrier_payload(checker: Checker&, source: const u8[:], expressions: const Expression[:], scope: i64,
                           created: const Expression&, carrier: i32) -> CarrierPayload {
    if created.construct || created.optional || created.spread_arguments || created.type_arguments > 1 {
        return CarrierPayload {};
    }
    if created.alternate == 1 && created.type_arguments == 0 {
        let payload = applied_callback_array(checker, source, expressions, scope, created, carrier);
        if payload.start < payload.end { return CarrierPayload { annotation: payload }; }
    }
    let factory .= imported_value_member(checker, source, checker.declarations, expressions, scope, created.left);
    if factory.generic_result.annotated_factory == carrier && created.alternate == 1 && created.type_arguments == 0 {
        let callback = pipeline_argument(expressions, created, 0);
        let arrow .= expressions[callback];
        if arrow.kind != ExpressionKind.Arrow || arrow.generator || arrow.async_function ||
           arrow.type_start < arrow.type_end || arrow.generic_start < arrow.generic_end { return CarrierPayload {}; }
        let returned = forwarded_arrow_result(checker, expressions, arrow);
        if returned < 0 { return CarrierPayload {}; }
        let body = ungroup(expressions, returned);
        if expressions[body].kind == ExpressionKind.Leaf && arrow.right < 0 {
            let first, last, _ = expression_annotation(checker, source, checker.declarations, expressions, scope, body);
            let element = array_element_annotation(checker, source, first, last);
            if element.start < element.end {
                return CarrierPayload { annotation: Span { start: first, end: last } };
            }
        }
        return CarrierPayload { expression: callback, owner: scope, callback: true };
    }
    if factory.has_value && factory.parameter_start >= 0 && checker.carrier_arrays.count > 0 {
        let stored = get(checker.carrier_arrays, factory.value_origin);
        if stored != null && stored.carrier == carrier { return CarrierPayload { published: factory.value_origin }; }
    }
    let local = if factory.has_value { -1 } else { result_function_target(checker, source, expressions, scope, created.left) };
    var shape = factory.generic_result;
    if local >= 0 { record_generic_carrier(checker, source, local, shape); }
    if shape.reads_carrier || shape.carrier != carrier {
        let callee = ungroup(expressions, created.left);
        if local >= 0 && checker.declarations[local].generic_count == 0 && !checker.declarations[local].async_function &&
           !checker.declarations[local].generator && checker.values[local].first_overload < 0 &&
           !checker.declarations[local].overload_signature {
            let function .= checker.declarations[local];
            let origin, payload = single_carrier(checker, source, local, Span { start: function.type_start, end: function.type_end });
            if origin == carrier { return CarrierPayload { annotation: payload }; }
        }
        if expressions[callee].kind == ExpressionKind.Property && !factory.has_value && created.type_arguments == 0 {
            let start, end, _ = expression_annotation(checker, source, checker.declarations, expressions, scope, callee);
            let signature = callable_annotation(checker, source, start, end);
            if signature.generic_count == 0 {
                let origin, payload = single_carrier(checker, source, scope, signature.returns);
                if origin == carrier { return CarrierPayload { annotation: payload }; }
            }
        }
        return CarrierPayload {};
    }
    if created.alternate != 1 { return CarrierPayload {}; }
    if created.type_arguments == 1 {
        return CarrierPayload { annotation: explicit_call_type_argument(checker.type_members, created, 0) };
    }
    if !shape.carrier_value && !shape.carrier_callback { return CarrierPayload {}; }
    let context = if shape.carrier_callback && factory.parameter_start >= 0 &&
                     factory.parameter_start < checker.published_signature_callbacks.len {
        checker.published_signature_callbacks[factory.parameter_start]
    } else { Span { start: -1, end: -1 } };
    var local_context = -1;
    if shape.carrier_callback && local >= 0 {
        let param .= checker.parameters[checker.declarations[local].parameter_start];
        local_context = contextual_signature(checker, source, param.type_start, param.type_end);
    }
    return CarrierPayload { expression: pipeline_argument(expressions, created, 0), owner: scope, callback: shape.carrier_callback,
                            local_context: local_context, context: context };
}

fn publish_carrier_array(program: Program&, checker: Checker&, file_id: i64,
                        source: const u8[:], member: const ModuleExport&) {
    let owner = member.value_origin - checker.declaration_base;
    if !member.has_value || owner < 0 || owner >= checker.declarations.len || contains(program.carrier_arrays, member.value_origin) { return; }
    let declaration .= checker.declarations[owner];
    if declaration.generic_count > 0 || declaration.async_function || declaration.generator ||
       checker.values[owner].first_overload >= 0 || declaration.overload_signature { return; }
    let declared = Span { start: declaration.type_start, end: declaration.type_end };
    var carrier, payload = single_carrier(checker, source, owner, declared);
    if declared.start == declared.end && declaration.initializer >= 0 && !declaration.function_declaration {
        let origin, annotation = callback_carrier_array(checker, source, owner, declaration.initializer);
        carrier = origin;
        payload = annotation;
    }
    if carrier < 0 || payload.start >= payload.end { return; }
    let annotation = array_element_annotation(checker, source, payload.start, payload.end);
    if annotation.start >= annotation.end { return; }
    var active: i64[>..<] = [];
    var scratch: BindingProperty[>..<] = [];
    let properties, tuple = publish_binding_properties(program, checker, source, checker.declarations,
        program.parsed[file_id].source.start, annotation, active, scratch);
    let known, types = array_receiver_annotation(checker, source, checker.declarations, payload.start, payload.end, 0);
    if !known { return; }
    insert(program.carrier_arrays, member.value_origin, PublishedCarrierArray {
        carrier: carrier, element: types, fields: if tuple { Span { start: 0, end: 0 } } else { properties },
        untyped: exported_annotation_kind(checker, source, annotation.start, annotation.end),
        unknown_element: annotation_is_unknown(checker, source, annotation),
    });
}
