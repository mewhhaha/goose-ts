// Follow a declared transformation such as Box<A> -> Box<Option<A>>.
// Keep the outer signature's bindings when extracting the nested argument.
fn declared_pipe_transform(checker: Checker&, stage: DeclaredType, input: DeclaredType) -> DeclaredType {
    let empty = DeclaredType {};
    let view, signature = declared_callable_type(checker, stage, 1);
    if view.file < 0 || signature.generic_count != 1 { return empty; }
    let nodes = declared_type_members(checker, view.file);
    let at = signature.parameters.start;
    if at >= signature.parameters.end || nodes[at].end != signature.parameters.end || nodes[at].rest || nodes[at].optional { return empty; }
    let formal = declared_type_slice(view, at + 1, nodes[at].end);
    let payload = declared_wrapper_payload(checker, formal, signature.generics, 0, input);
    if payload.file < 0 { return empty; }
    let bound = instantiate_declared_signature(checker, view, input, payload.syntax);
    if bound.file < 0 { return empty; }
    return declared_type_slice(bound, signature.returns.start, signature.returns.end);
}

// The curried signature (f: (a: A) => B) => (self: Box<A>) => Box<B>
// relates the callback's first parameter to the receiver by declaration identity.
fn declared_pipe_mapper(checker: Checker&, stage: DeclaredType, input: DeclaredType) -> Span {
    let empty = Span { start: -1, end: -1 };
    let view, signature = declared_callable_type(checker, stage, 1);
    if view.file < 0 || signature.generic_count < 1 { return empty; }
    let nodes = declared_type_members(checker, view.file);
    let text = declared_type_source(checker, view.file);
    let at = signature.parameters.start;
    if at >= signature.parameters.end || nodes[at].end != signature.parameters.end || nodes[at].rest { return empty; }
    let cb, callback = declared_callable_type(checker, declared_type_slice(view, at + 1, nodes[at].end), 1);
    let output, transform = declared_callable_type(checker, declared_type_slice(view, signature.returns.start, signature.returns.end), 1);
    if cb.file != view.file || output.file != view.file || callback.generic_count != 0 || transform.generic_count != 0 { return empty; }
    let parameter = callback.parameters.start;
    let receiver = transform.parameters.start;
    if parameter >= callback.parameters.end || receiver >= transform.parameters.end || nodes[parameter].rest || nodes[receiver].rest ||
       nodes[parameter].end != callback.parameters.end || nodes[receiver].end != transform.parameters.end { return empty; }
    let generic = type_parameter_index(text, nodes, signature.generics, Span { start: parameter + 1, end: nodes[parameter].end });
    if generic < 0 { return empty; }
    let formal = declared_type_slice(view, receiver + 1, nodes[receiver].end);
    let payload = declared_wrapper_payload(checker, formal, signature.generics, generic, input);
    let slot = remember_declared_type(checker, payload);
    if slot < 0 { return empty; }
    let item = CallbackParameter { types: declared_primitive_type(checker, payload) };
    let context = pipeline_callback_context(checker, item);
    insert(checker.declared_callback_parameters, context.start, slot);
    return context;
}

// A curried stage preserves the input only if every generic argument returns in the same slot.
fn record_preserved_pipe_arguments(checker: Checker&, source: const u8[:], outer: CallableAnnotation, signature: CallableAnnotation,
                                   result: TypeView, bindings: TypeViewBinding[>..<]&, carrier: i32, entry: PipelineTransform&) {
    let formal .= checker.type_members[signature.parameters.start];
    if formal.optional || formal.rest || formal.end != signature.parameters.end || spells(source, formal.token, "this") { return; }
    let input = type_view_slice(result, signature.parameters.start + 1, formal.end);
    if pipe_carrier(checker, source, input, bindings) != carrier { return; }
    let arity = checker.type_members[result.syntax.start].arguments;
    if arity <= 0 || checker.type_members[input.syntax.start].arguments != arity { return; }
    for slot in arity {
        let before = resolve_type_view(checker, source, type_argument_view(checker, input, slot), bindings);
        let after = resolve_type_view(checker, source, type_argument_view(checker, result, slot), bindings);
        if before.generic < 0 || before.array || after.array || before.generic != after.generic { return; }
        if before.generic >= outer.generic_count { continue; }
        let generic = bindings[before.generic].name;
        var position: i32 = 0;
        var at = outer.parameters.start;
        while at < outer.parameters.end {
            let end = checker.type_members[at].end;
            let count = type_parameter_uses(checker, source, Span { start: at + 1, end: end }, generic);
            if count > 0 {
                let fn_type = callable_annotation(checker, source, at + 1, end);
                if count != 1 || fn_type.generic_count > 0 || fn_type.parameters.start >= fn_type.parameters.end { return; }
                let first = fn_type.parameters.start;
                let input = type_view_slice(result, first + 1, checker.type_members[first].end);
                let imported .= imported_named_type(checker, source, input.syntax, true);
                if imported.deferred_identity || projection_builtin(checker, source, input, "NoInfer", 1) {
                    let blocked = type_argument_view(checker, input, 0);
                    if !bare_view_name(checker, source, blocked, source[generic.start..generic.end]) { return; }
                } else {
                    if entry.predicate_argument >= 0 || !bare_view_name(checker, source, input, source[generic.start..generic.end]) { return; }
                    entry.predicate_argument = position;
                    entry.predicate_slot = slot as i32;
                }
            }
            position += 1;
            at = end;
        }
    }
    entry.preserves_carrier = carrier;
}

struct PipeValueArguments {
    arguments: Span,
    minimum: i32 = -1,
    maximum: i32 = -1,
}

struct PendingPipeArguments {
    view: TypeView,
    generics: Span,
    key: i64,
    carrier: i32,
    minimum: i32,
    maximum: i32,
}

// Defer expansion so nested fields cannot split a signature's contiguous callback parameters.
fn defer_pipe_arguments(program: Program&, checker: Checker&, source: const u8[:], owner: i64, span: Span,
                        key: i64, minimum: i32 = -1, maximum: i32 = -1) -> bool {
    if span.start >= span.end { return false; }
    let head .= checker.type_members[span.start];
    if (head.kind != TypeSyntaxKind.Generic && head.kind != TypeSyntaxKind.Qualified) || head.arguments <= 0 { return false; }
    if contains(program.pipe_value_arguments, key) { return true; }
    let view = TypeView { syntax: span, owner: owner };
    let carrier = delegation_container_origin(checker, source, view);
    let mask = get(checker.pipe_arities, carrier);
    if mask == null || mask == 0 { return false; }
    insert(program.pipe_value_arguments, key, PipeValueArguments { arguments: Span { start: 0, end: 0 } });
    checker.pending_pipe_arguments.push(PendingPipeArguments { view: view,
        generics: Span { start: checker.generic_start, end: checker.generic_end }, key: key,
        carrier: carrier as i32, minimum: minimum, maximum: maximum });
    return true;
}

fn publish_pending_pipe_arguments(program: Program&, checker: Checker&, source: const u8[:]) {
    if checker.pending_pipe_arguments.len == 0 { return; }
    let previous = checker.type_owner;
    let generics = Span { start: checker.generic_start, end: checker.generic_end };
    var active: i64[>..<] = [];
    var fields: BindingProperty[>..<] = [];
    var args: CallbackParameter[>..<] = [];
    var i = 0;
    while i < checker.pending_pipe_arguments.len {
        let item = checker.pending_pipe_arguments[i];
        i += 1;
        checker.type_owner = item.view.owner;
        checker.generic_start = item.generics.start;
        checker.generic_end = item.generics.end;
        args.resize(0, CallbackParameter {});
        for slot in checker.type_members[item.view.syntax.start].arguments {
            let argument = type_argument_view(checker, item.view, slot);
            var shape = publish_delegated_payload(program, checker, source, checker.declarations,
                checker.parsed_files[checker.file_id].source.start, argument, active, fields);
            shape.pipe_origin = item.carrier;
            args.push(shape);
        }
        let first = program.callback_types.len;
        program.callback_types.append(args[..]);
        insert(program.pipe_value_arguments, item.key, PipeValueArguments { arguments: Span { start: first, end: program.callback_types.len },
            minimum: item.minimum, maximum: item.maximum });
    }

    checker.type_owner = previous;
    checker.generic_start = generics.start;
    checker.generic_end = generics.end;
}

fn first_pipeline_value(expressions: const Expression[:], call: const Expression&) -> i64 {
    var step = call.right;
    while step >= 0 {
        let stage .= expressions[ungroup(expressions, expressions[step].left)];
        if stage.kind == ExpressionKind.Leaf || stage.kind == ExpressionKind.Property { return step; }
        if stage.kind != ExpressionKind.Call { break; }
        step = expressions[step].right;
    }
    return -1;
}

recursive fn published_pipe_argument(checker: Checker&, source: const u8[:], expressions: const Expression[:], owner: i64,
                                     receiver: i64, expected: DelegationContainer) -> CallbackParameter {
    let empty = CallbackParameter {};
    if checker.pipe_value_arguments.count == 0 { return empty; }
    let base .= expressions[ungroup(expressions, receiver)];
    let called = base.kind == ExpressionKind.Call;
    if called && (base.optional || base.construct || base.spread_arguments || base.type_arguments > 0) { return empty; }
    let target = if called { base.left } else { receiver };
    let value .= imported_value_member(checker, source, checker.declarations, expressions, owner, target);
    var key = value.value_origin;
    if !value.has_value {
        let field = imported_expression_property(checker, source, checker.declarations, expressions, owner, target);
        if field.pipe_site < 0 { return empty; }
        key = -1 - (field.pipe_site as i64);
    }
    let stored = get(checker.pipe_value_arguments, key);
    if stored == null || called != (stored.minimum >= 0) ||
       (called && (base.alternate < stored.minimum || (stored.maximum >= 0 && base.alternate > stored.maximum))) { return empty; }
    let args = stored.arguments;
    if args.start + expected.parameter >= args.end || args.end > checker.published_callback_types.len { return empty; }
    let shape .= checker.published_callback_types[args.start + expected.parameter];
    return if shape.pipe_origin == expected.origin { shape } else { empty };
}

recursive fn piped_array_payload(checker: Checker&, source: const u8[:], expressions: const Expression[:], owner: i64,
                       call: const Expression&, receiver: i64, collector: i64) -> CallbackParameter, Span {
    let empty = CallbackParameter {};
    var annotation = Span { start: 0, end: 0 };
    if collector < 0 || checker.generic_delegations.count == 0 { return empty, annotation; }
    let last = ungroup(expressions, expressions[collector].left);
    let fn_value .= imported_value_member(checker, source, checker.declarations, expressions, owner, last);
    if !fn_value.has_value || contains(checker.call_overload_ranges, fn_value.value_origin) { return empty, annotation; }
    let slot = get(checker.generic_delegations, fn_value.value_origin);
    if slot == null || slot >= checker.delegation_signatures.len { return empty, annotation; }
    let signature .= checker.delegation_signatures[slot];
    let expected = signature.input_container;
    if !signature.array || signature.output_container.origin >= 0 || expected.origin < 0 || signature.input != 0 ||
       signature.minimum_arguments != 1 || signature.maximum_arguments != 1 { return empty, annotation; }
    let mask = get(checker.pipe_arities, expected.origin);
    if mask == null || (mask & ((1 as i64) << call.alternate)) == 0 { return empty, annotation; }
    var inferred = Span { start: 0, end: 0 };
    var step = call.right;
    while step != collector {
        let stage .= expressions[ungroup(expressions, expressions[step].left)];
        if stage.kind != ExpressionKind.Call || stage.type_arguments > 0 { return empty, annotation; }
        let func .= imported_value_member(checker, source, checker.declarations, expressions, owner, stage.left);
        let transform = pipeline_call_signature(checker, func.value_origin, stage);
        if transform.preserves_carrier != expected.origin { return empty, annotation; }
        if transform.predicate_slot == expected.parameter {
            let argument = pipeline_argument(expressions, stage, transform.predicate_argument);
            if argument >= 0 {
                let callback .= expressions[argument];
                if callback.kind != ExpressionKind.Arrow { return empty, annotation; }
                if callback.right >= 0 {
                    let parameter .= expressions[callback.right];
                    if parameter.rest { return empty, annotation; }
                    if parameter.left >= 0 && parameter.left < parameter.alternate {
                        inferred = Span { start: parameter.left, end: parameter.alternate };
                    }
                }
            }
        }
        step = expressions[step].right;
    }
    return collected_payload(checker, source, expressions, owner, receiver, expected, inferred, signature.pipe_origin);
}

recursive fn collected_payload(checker: Checker&, source: const u8[:], expressions: const Expression[:], owner: i64,
                               receiver: i64, expected: DelegationContainer, inferred: Span, carrier: i32) -> CallbackParameter, Span {
    let empty = CallbackParameter {};
    var annotation = Span { start: 0, end: 0 };
    let first, limit, _ = expression_annotation(checker, source, checker.declarations, expressions, owner, receiver);
    var element = CallbackParameter {};
    if first < limit {
        let payload = delegated_container_type_argument(checker, source, owner, Span { start: first, end: limit }, expected);
        if payload.syntax.start >= payload.syntax.end { return empty, annotation; }
        annotation = payload.syntax;
        set_callback_annotation(checker, source, annotation, element);
    } else {
        element = published_pipe_argument(checker, source, expressions, owner, receiver, expected);
        if element.pipe_origin < 0 { return empty, annotation; }
    }
    if inferred.start < inferred.end {
        annotation = inferred;
        element = CallbackParameter {};
        set_callback_annotation(checker, source, annotation, element);
    }
    return CallbackParameter { array_element_properties: element.properties, pipe_origin: carrier, array: true, array_element: element.types }, annotation;
}

recursive fn finish_pipeline(checker: Checker&, source: const u8[:], expressions: const Expression[:], owner: i64,
                             input: PipelineInput, next: i64, remaining: i64, stop: i64 = -1) -> PipelineInput {
    var state = input;
    var step = next;
    while step != stop {
        if state.payload.pipe_origin < 0 { return PipelineInput {}; }
        let argument = ungroup(expressions, expressions[step].left);
        let transform, stage = pipeline_stage(checker, source, expressions, owner, argument);
        if transform.carrier != state.payload.pipe_origin { return PipelineInput {}; }
        if transform.callback >= 0 {
            let callback = if stage == argument { pipeline_argument(expressions, expressions[stage], transform.callback) } else { -1 };
            state = mapped_pipeline_result(checker, source, expressions, owner, state, callback, transform, remaining);
        }
        step = expressions[step].right;
    }
    return state;
}

struct PipeWrapperSlot { function: i64, parameter: i32 }
fn hash(slot: PipeWrapperSlot) -> u64 { return hash_combine(hash(slot.function), hash(slot.parameter)); }

struct PipeWrapper { input: i32, output: i64, fixed: bool, value: CallbackParameter = CallbackParameter {} }

fn conditional_wrapper_input(checker: Checker&, source: const u8[:], input: TypeView&, output: TypeView&,
                             bindings: TypeViewBinding[>..<]&) -> i64 {
    let nodes = checker.type_members;
    let head .= nodes[output.syntax.start];
    // Match [Arg] extends [Carrier<infer ...>] against the supplied operand.
    if head.keyof || head.end != output.syntax.start + 3 || head.end >= output.syntax.end ||
       head.base_end != head.end || nodes[output.syntax.start + 1].kind != TypeSyntaxKind.TupleElement ||
       nodes[output.syntax.start + 1].optional || nodes[output.syntax.start + 1].rest { return -1; }
    let subject = type_view_slice(output, output.syntax.start + 2, head.end);
    let variable = resolve_type_view(checker, source, subject, bindings);
    if variable.generic < 0 || !bare_view_name(checker, source, input,
        source[nodes[subject.syntax.start].token.start..nodes[subject.syntax.start].token.end]) { return -1; }
    let condition .= nodes[head.end];
    let tuple = head.end + 1;
    if condition.kind != TypeSyntaxKind.Conditional || condition.end != output.syntax.end ||
       tuple + 2 >= condition.base_end || nodes[tuple].kind != TypeSyntaxKind.Tuple || nodes[tuple].keyof ||
       nodes[tuple].end != condition.base_end || nodes[tuple].base_end != condition.base_end ||
       nodes[tuple + 1].kind != TypeSyntaxKind.TupleElement || nodes[tuple + 1].optional ||
       nodes[tuple + 1].rest || nodes[tuple + 1].end != condition.base_end { return -1; }
    input = type_view_slice(output, tuple + 2, condition.base_end);
    if delegation_container_origin(checker, source, input) < 0 { return -1; }
    // A readonly tuple cannot satisfy a mutable tuple pattern.
    let mutable_target = spells(source, head.token, "readonly") && !spells(source, nodes[tuple].token, "readonly");
    output.syntax = if mutable_target { Span { start: condition.arguments, end: condition.end } }
                    else { Span { start: condition.base_end, end: condition.arguments } };
    let names = bindings.len;
    for position in nodes[input.syntax.start].arguments {
        let argument = type_argument_view(checker, input, position);
        if argument.syntax.end != argument.syntax.start + 2 || nodes[argument.syntax.start].kind != TypeSyntaxKind.Infer ||
           nodes[argument.syntax.start].end != argument.syntax.end { return -1; }
        let name = nodes[argument.syntax.start + 1].token;
        for &bound in bindings {
            if spells(source, name, source[bound.name.start..bound.name.end]) { return -1; }
        }
        bindings.push(TypeViewBinding { name: name, value: TypeView { syntax: Span { start: 0, end: 0 },
            owner: output.owner, generic: bindings.len as i32 } });
    }
    if !mutable_target { output.bindings.end = bindings.len; }
    let names_end = bindings.len;
    let yielded = project_iterator_return(checker, source, input, bindings, false, 20);
    if yielded.array || yielded.syntax.end != yielded.syntax.start + 2 ||
       nodes[yielded.syntax.start].kind != TypeSyntaxKind.Infer { return -1; }
    for position in names..names_end {
        if bindings[position].name.start == nodes[yielded.syntax.start + 1].token.start { return position; }
    }
    return -1;
}

// Project the iterator result of the input and locate the same type parameter
// inside the container returned by the output iterator.
fn publish_pipe_wrapper(program: Program&, checker: Checker&, source: const u8[:], signature: const CallableAnnotation&,
                        declared: bool, returns: TypeView, result: TypeView, bindings: TypeViewBinding[>..<]&) {
    let nodes = checker.type_members;
    let first = signature.parameters.start;
    if first >= signature.parameters.end { return; }
    let head .= nodes[returns.syntax.start];
    var input = returns;
    if declared {
        let formal .= checker.parameters[first];
        if formal.rest || spells(source, formal.name, "this") { return; }
        for &other in checker.parameters[first + 1..signature.parameters.end] {
            if (!other.optional && other.default_value < 0) || other.rest { return; }
        }
        input.syntax = Span { start: formal.type_start, end: formal.type_end };
    } else {
        let formal .= nodes[first];
        if formal.rest || spells(source, formal.token, "this") { return; }
        var next = formal.end;
        while next < signature.parameters.end {
            if !nodes[next].optional || nodes[next].rest { return; }
            next = nodes[next].end;
        }
        input.syntax = Span { start: first + 1, end: formal.end };
    }
    if input.syntax.start >= input.syntax.end { return; }
    var output = returns;
    var wrapped = result;
    var inferred = -1;
    if head.kind == TypeSyntaxKind.Tuple {
        inferred = conditional_wrapper_input(checker, source, input, output, bindings);
        if inferred >= 0 { wrapped = project_iterator_return(checker, source, output, bindings, false, 20); }
    } else {
        if delegation_container_origin(checker, source, input) < 0 { return; }
        let yielded = project_iterator_return(checker, source, input, bindings, false, 20);
        if yielded.array { return; }
        inferred = yielded.generic;
    }
    if inferred < 0 { return; }
    var carrier = pipe_carrier(checker, source, input, bindings, true);
    if carrier < 0 { carrier = delegation_container_origin(checker, source, input) as i32; }
    if carrier < 0 { return; }
    let container = delegation_container_origin(checker, source, wrapped);
    if wrapped.array || container < 0 { return; }
    for position in nodes[wrapped.syntax.start].arguments {
        let argument = type_argument_view(checker, wrapped, position);
        let field = resolve_type_view(checker, source, argument, bindings);
        let key = PipeWrapperSlot { function: checker.declaration_base + returns.owner, parameter: position as i32 };
        if field.generic == inferred && !field.array {
            insert(program.pipe_wrappers, key, PipeWrapper { input: carrier, output: container, fixed: false });
        } else if field.generic < 0 && field.syntax.start < field.syntax.end {
            var independent = true;
            for &binding in bindings[argument.bindings.start..argument.bindings.end] {
                if type_parameter_uses(checker, source, argument.syntax, binding.name) > 0 { independent = false; break; }
            }
            if !independent { continue; }
            var value = CallbackParameter {};
            set_callback_annotation(checker, source, field.syntax, value);
            if value.types != TYPE_UNKNOWN || value.array || value.properties.start < value.properties.end {
                insert(program.pipe_wrappers, key, PipeWrapper { input: carrier, output: container, fixed: true, value: value });
            }
        }
    }
}

recursive fn wrapping_operand(checker: Checker&, source: const u8[:], expressions: const Expression[:],
                              owner: i64, operand: i64, remaining: i64) -> PipelineInput {
    if remaining == 0 { return PipelineInput {}; }
    let start, end, _ = expression_annotation(checker, source, checker.declarations, expressions, owner, operand);
    if start < end {
        let annotation = Span { start: start, end: end };
        let carrier = published_pipe_carrier(checker, source, annotation, owner);
        let yielded = delegated_return_view(checker, source, annotation, owner);
        if yielded.syntax.start >= yielded.syntax.end { return PipelineInput {}; }
        var shape = CallbackParameter {};
        set_callback_annotation(checker, source, yielded.syntax, shape);
        if yielded.array {
            return PipelineInput { element_annotation: yielded.syntax, payload: CallbackParameter {
                array_element_properties: shape.properties, pipe_origin: carrier, array: true, array_element: shape.types } };
        }
        shape.pipe_origin = carrier;
        let element = if shape.array { array_element_annotation(checker, source, yielded.syntax.start, yielded.syntax.end) }
                      else { Span { start: 0, end: 0 } };
        return PipelineInput { element_annotation: element, payload: shape, receiver: operand };
    }
    let call .= expressions[ungroup(expressions, operand)];
    if call.kind == ExpressionKind.Call {
        let receiver = pipeline_method_receiver(checker, source, expressions, call);
        if receiver >= 0 {
            return pipeline_before_wrapper(checker, source, expressions, owner, call, receiver, -1, remaining - 1);
        }
        if call.alternate == 1 && !call.construct && !call.optional && !call.spread_arguments && call.type_arguments == 0 {
            let member .= imported_value_member(checker, source, checker.declarations, expressions, owner, call.left);
            let slot = if member.has_value { call_delegation_signature(checker, source, expressions, call, member) } else { -1 };
            if slot >= 0 && slot < checker.delegation_signatures.len {
                let signature .= checker.delegation_signatures[slot];
                if signature.array && signature.input == 0 && signature.input_container.origin >= 0 &&
                   signature.output_container.origin < 0 && signature.pipe_origin >= 0 {
                    let payload, element = collected_payload(checker, source, expressions, owner, expressions[call.right].left,
                        signature.input_container, Span { start: 0, end: 0 }, signature.pipe_origin);
                    if payload.array { return PipelineInput { payload: payload, element_annotation: element }; }
                }
            }
        }
    }
    return PipelineInput { payload: imported_delegated_return(checker, source, expressions, owner, operand, "", remaining - 1),
                           receiver: operand };
}

recursive fn pipeline_before_wrapper(checker: Checker&, source: const u8[:], expressions: const Expression[:], owner: i64,
                                     call: const Expression&, receiver: i64, stop: i64, remaining: i64) -> PipelineInput {
    if remaining == 0 { return PipelineInput {}; }
    let collector = first_pipeline_value(expressions, call);
    if collector >= 0 && collector != stop {
        let payload, annotation = piped_array_payload(checker, source, expressions, owner, call, receiver, collector);
        if payload.array {
            let state = PipelineInput { element_annotation: annotation, payload: payload };
            return finish_pipeline(checker, source, expressions, owner, state, expressions[collector].right, remaining, stop);
        }
    }
    let state = wrapping_operand(checker, source, expressions, owner, receiver, remaining - 1);
    if initial_pipeline_input(checker, receiver, state.payload, call.alternate).payload.pipe_origin < 0 { return PipelineInput {}; }
    return finish_pipeline(checker, source, expressions, owner, state, call.right, remaining, stop);
}

recursive fn wrapped_pipeline_input(checker: Checker&, source: const u8[:], expressions: const Expression[:],
                                    owner: i64, call: const Expression&, container: DelegationContainer,
                                    remaining: i64) -> PipelineInput {
    if remaining == 0 || call.alternate < 1 || call.optional || call.construct || call.type_arguments != 0 ||
       call.spread_arguments { return PipelineInput {}; }
    let receiver = pipeline_method_receiver(checker, source, expressions, call);
    var stage = call.left;
    var last = call.right;
    if receiver >= 0 {
        while expressions[last].right >= 0 { last = expressions[last].right; }
        stage = expressions[last].left;
    } else if call.alternate != 1 { return PipelineInput {}; }
    let member .= imported_value_member(checker, source, checker.declarations, expressions, owner, stage);
    let wrapper = get(checker.pipe_wrappers, PipeWrapperSlot { function: member.value_origin, parameter: container.parameter });
    if !member.has_value || wrapper == null || wrapper.output != container.origin ||
       contains(checker.call_overload_ranges, member.value_origin) { return PipelineInput {}; }
    let result = if receiver >= 0 { pipeline_before_wrapper(checker, source, expressions, owner, call, receiver, last, remaining) }
                 else { wrapping_operand(checker, source, expressions, owner, expressions[call.right].left, remaining) };
    if result.payload.pipe_origin != wrapper.input { return PipelineInput {}; }
    if wrapper.fixed {
        var fixed = wrapper.value;
        fixed.pipe_origin = wrapper.input;
        return PipelineInput { payload: fixed };
    }
    return result;
}

recursive fn joined_pipeline_input(checker: Checker&, source: const u8[:], expressions: const Expression[:],
                                   owner: i64, call: const Expression&, member: const ModuleExport&,
                                   remaining: i64, result: PipelineInput&) -> bool {
    if remaining <= 1 || !member.has_value || call.construct || call.optional || call.spread_arguments { return false; }
    let slot = call_delegation_signature(checker, source, expressions, call, member);
    if slot < 0 || slot >= checker.delegation_signatures.len { return false; }
    let signature .= checker.delegation_signatures[slot];
    if signature.array || signature.input != 0 || signature.input_container.origin < 0 ||
       signature.output_container.origin >= 0 { return false; }
    var index = ungroup(expressions, expressions[call.right].left);
    for depth in remaining - 1 {
        let value .= expressions[index];
        if value.kind == ExpressionKind.Yield && value.delegated_yield && value.left >= 0 {
            let pipeline .= expressions[ungroup(expressions, value.left)];
            if pipeline.kind != ExpressionKind.Call { return false; }
            result = wrapped_pipeline_input(checker, source, expressions, owner, pipeline,
                                            signature.input_container, remaining - depth - 1);
            if result.payload.pipe_origin < 0 { return false; }
            result.payload.pipe_origin = signature.pipe_origin;
            return true;
        }
        let initializer = prior_const_initializer(checker, source, expressions, owner, index, value.token.start);
        if initializer < 0 { return false; }
        index = ungroup(expressions, initializer);
    }
    return false;
}
