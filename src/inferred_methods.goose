// Only a single independent value parameter can supply an unambiguous inferred type here.
fn method_type_argument_source(checker: Checker&, source: const u8[:], arrow: const Expression&, callback: i64,
                               signature: CallableAnnotation, generic: Span, target: i64) -> i32 {
    let expressions = checker.expressions;
    let name = checker.type_members[target].token;
    let symbol = source[name.start..name.end];
    var next = arrow.right;
    var position: i32 = 0;
    var candidate: i32 = -1;
    while next >= 0 {
        let parameter .= expressions[next];
        if !spells(source, parameter.token, "this") {
            let span = if next == callback { signature.returns }
                       else { Span { start: parameter.left, end: parameter.alternate } };
            for index in span.start..span.end {
                let node .= checker.type_members[index];
                if node.kind != TypeSyntaxKind.Name || !spells(source, node.token, symbol) { continue; }
                if next == callback || candidate >= 0 || parameter.rest ||
                   type_parameter_index(source, checker.type_members, generic, span) < 0 { return -1; }
                candidate = position;
            }
            position += 1;
        }
        next = parameter.right;
    }
    return candidate;
}

fn publish_method_callback_arguments(program: Program&, checker: Checker&, source: const u8[:], arrow: const Expression&,
                                     owner: i64, parameter: i64, annotation: Span, published: Span) {
    if published.start < 0 || annotation.start >= annotation.end ||
       checker.type_members[annotation.start].kind != TypeSyntaxKind.Function { return; }
    let signature = callable_annotation(checker, source, annotation.start, annotation.end);
    let generic = Span { start: arrow.generic_start, end: arrow.generic_end };
    let declaration .= checker.declarations[owner];
    var outer = Span { start: declaration.generic_start, end: declaration.generic_end };
    var factory = -1;
    if !declaration.function_declaration && declaration.initializer >= 0 {
        let init = ungroup(checker.expressions, declaration.initializer);
        if checker.expressions[init].kind == ExpressionKind.Arrow {
            factory = init;
            outer = Span { start: checker.expressions[init].generic_start, end: checker.expressions[init].generic_end };
        }
    }
    // A module-level function returned by the factory cannot capture its type parameters.
    if arrow.token.start < declaration.keyword.start { outer.end = outer.start; }
    if generic.start == generic.end && outer.start == outer.end { return; }
    var index = signature.parameters.start;
    var output = published.start;
    while index < signature.parameters.end && output < published.end {
        let item .= checker.type_members[index];
        if !spells(source, item.token, "this") {
            let span = Span { start: index + 1, end: item.end };
            var ordinal = type_parameter_index(source, checker.type_members, generic, span);
            var argument: i32 = -1;
            var captured = false;
            if ordinal >= 0 {
                argument = method_type_argument_source(checker, source, arrow, parameter, signature, generic, span.start);
            } else if span.end == span.start + 1 && outer.start < outer.end {
                let token = checker.type_members[span.start].token;
                ordinal = if local_type_alias(checker, source[token.start..token.end], token.start) < 0 {
                    type_parameter_index(source, checker.type_members, outer, span)
                } else { -1 };
                captured = ordinal >= 0;
                if captured && factory >= 0 {
                    argument = method_type_argument_source(checker, source, checker.expressions[factory], -1, signature, outer, span.start);
                } else if captured && declaration.function_declaration {
                    let source_arg = generic_call_result(source, checker.type_members, outer, span,
                        Span { start: declaration.parameter_start, end: declaration.parameter_end }, checker.parameters);
                    if !source_arg.factory { argument = source_arg.argument; }
                }
            }
            if ordinal >= 0 && !item.rest {
                insert(program.callback_argument_templates, output, CallbackArgumentTemplate {
                    origin: if captured { checker.declaration_base + owner } else { -1 },
                    argument: argument, factory: captured,
                    parameter: CallbackTypeParameter { position: ordinal as i32, optional: item.optional },
                });
            }
            output += 1;
        }
        index = item.end;
    }
}

struct ArrayMethodResult {
    shape: InferenceShape = InferenceShape {},
    fields: Span = Span { start: 0, end: 0 },
    generic: GenericCallResult = GenericCallResult {},
    promised: bool = false,
    untyped: UntypedKind = UntypedKind.None,
    unknown_element: bool = false,
}

fn method_array_annotation(program: Program&, checker: Checker&, source: const u8[:], offset: i64,
                           annotation: Span, active: i64[>..<]&, properties: BindingProperty[>..<]&) -> ArrayMethodResult, Span {
    var span = contextual_type_span(checker, source, annotation.start, annotation.end);
    let promised = promise_annotation(checker, source, checker.declarations, span.start, span.end).known;
    if promised { span.start += 1; }
    let known, types = array_receiver_annotation(checker, source, checker.declarations, span.start, span.end);
    if !known { return ArrayMethodResult {}, Span { start: 0, end: 0 }; }
    let element = array_element_annotation(checker, source, span.start, span.end);
    let fields, tuple = publish_binding_properties(program, checker, source, checker.declarations, offset, element, active, properties);
    return ArrayMethodResult { shape: InferenceShape { kind: InferenceShapeKind.Array, types: types },
        fields: if tuple { Span { start: 0, end: 0 } } else { fields }, promised: promised,
        untyped: exported_annotation_kind(checker, source, element.start, element.end),
        unknown_element: annotation_is_unknown(checker, source, element) }, element;
}

fn store_method_array(program: Program&, name: const u8[:], result: ArrayMethodResult) -> i32 {
    insert(program.array_method_names, table_hash(name), true);
    let index = program.method_arrays.len;
    program.method_arrays.push(result);
    return index as i32;
}

fn declared_method_array(program: Program&, checker: Checker&, source: const u8[:], offset: i64,
                         name: const u8[:], callable: CallableAnnotation, active: i64[>..<]&,
                         properties: BindingProperty[>..<]&) -> i32 {
    let previous = Span { start: checker.generic_start, end: checker.generic_end };
    if callable.generic_count > 0 {
        checker.generic_start = callable.generics.start;
        checker.generic_end = callable.generics.end;
    }
    var result, element = method_array_annotation(program, checker, source, offset, callable.returns, active, properties);
    checker.generic_start = previous.start;
    checker.generic_end = previous.end;
    if result.shape.kind == InferenceShapeKind.Unknown { return -1; }
    result.generic = generic_call_result(source, checker.type_members, callable.generics, element,
                                         callable.parameters, checker.parameters[0..0]);
    return store_method_array(program, name, result);
}

// Publish the signature and array result of a function exposed on an inferred object.
fn publish_inferred_method(program: Program&, checker: Checker&, source: const u8[:], offset: i64,
                           owner: i64, value: i64, name: const u8[:]) -> i32 {
    let expressions = checker.expressions;
    let index = ungroup(expressions, value);
    let kind = expressions[index].kind;
    var arrow = -1;
    if kind == ExpressionKind.ObjectMethod {
        let method .= checker.local_classes[expressions[index].alternate];
        if method.accessor == 0 { arrow = method.method_body; }
    } else if kind == ExpressionKind.Leaf || kind == ExpressionKind.Arrow {
        arrow = local_callable_arrow(checker, source, expressions, owner, index);
    }
    if arrow < 0 { return -1; }
    let function .= expressions[arrow];
    let signature = arrow_call_signature(checker, source, checker.declarations, expressions, function);
    if !signature.known { return -1; }
    let previous = Span { start: checker.generic_start, end: checker.generic_end };
    checker.generic_start = function.generic_start;
    checker.generic_end = function.generic_end;
    var result = ArrayMethodResult {};
    if !function.generator && function.type_start < function.type_end {
        var active: i64[>..<] = [];
        var properties: BindingProperty[>..<] = [];
        var element = Span { start: 0, end: 0 };
        result, element = method_array_annotation(program, checker, source, offset,
            Span { start: function.type_start, end: function.type_end }, active, properties);
        let generics = Span { start: function.generic_start, end: function.generic_end };
        let ordinal = type_parameter_index(source, checker.type_members, generics, element);
        if ordinal >= 0 {
            result.generic.parameter = ordinal as i32;
            result.generic.argument = method_type_argument_source(checker, source, function, -1, CallableAnnotation {}, generics, element.start);
        }
    } else if !function.generator {
        result.shape = inferred_arrow_array(checker, source, checker.declarations, expressions, owner, arrow);
    }
    result.promised = result.promised || function.async_function;
    var arguments: CallArgumentContext[>..<] = [];
    var pending: i64[>..<] = [];
    var properties: ObjectCallback[>..<] = [];
    var has_context = false;
    var next = function.right;
    while next >= 0 {
        let parameter .= expressions[next];
        if spells(source, parameter.token, "this") { next = parameter.right; continue; }
        let annotation = Span { start: parameter.left, end: parameter.alternate };
        let callback = publish_callback_parameters(program, checker, source, checker.declarations, offset, annotation);
        publish_method_callback_arguments(program, checker, source, function, owner, next, annotation, callback);
        let object = publish_object_callbacks(program, checker, source, checker.declarations, offset,
                                             annotation, pending, properties);
        has_context = has_context || callback.start >= 0 || object.start < object.end;
        arguments.push(CallArgumentContext { callback: callback, object: object });
        next = parameter.right;
    }
    checker.generic_start = previous.start;
    checker.generic_end = previous.end;
    if !has_context && result.shape.kind == InferenceShapeKind.Unknown { return -1; }
    let array = if result.shape.kind == InferenceShapeKind.Unknown { -1 } else { store_method_array(program, name, result) };
    let first = program.call_argument_contexts.len;
    program.call_argument_contexts.append(arguments[..]);
    let overload = program.call_overloads.len;
    let has_this = function.right >= 0 && spells(source, expressions[function.right].token, "this");
    program.call_overloads.push(CallOverload {
        parameters: Span { start: first, end: program.call_argument_contexts.len },
        minimum: max(0, signature.minimum - (if has_this { 1 } else { 0 })),
        rest: signature.rest, rest_element: signature.rest_element,
        minimum_types: signature.minimum_types, generic_count: signature.type_count, result: TYPE_UNKNOWN,
        method_array: array,
    });
    let slot = program.call_arguments.len;
    program.call_arguments.push(Span { start: overload, end: overload + 1 });
    return -2 - slot as i32;
}

fn array_method_recipe(checker: Checker&, source: const u8[:], expressions: const Expression[:], owner: i64,
                       call: const Expression&, awaited: bool) -> i64 {
    if checker.method_arrays.len == 0 { return -1; }
    let callee = ungroup(expressions, call.left);
    let key = member_key(expressions, callee);
    if key.kind == TokenKind.End || !contains(checker.array_method_names, table_hash(object_member_name(source, key))) { return -1; }
    var slot = imported_expression_property(checker, source, checker.declarations, expressions, owner, callee).call_arguments;
    if slot == -1 { slot = local_method_slot(checker, source, expressions, owner, callee); }
    if slot >= -1 { return -1; }
    let index = -2 - slot as i64;
    if index >= checker.published_call_arguments.len { return -1; }
    let range = checker.published_call_arguments[index];
    if range.end > checker.call_overloads.len { return -1; }
    let selected, _ = matching_call_overload(checker, source, expressions, call, range, false);
    if selected < 0 { return -1; }
    let recipe = checker.call_overloads[selected].method_array;
    if recipe < 0 || recipe >= checker.method_arrays.len { return -1; }
    return if checker.method_arrays[recipe].promised && !awaited { -1 } else { recipe };
}

fn instantiate_method_element(checker: Checker&, source: const u8[:], expressions: const Expression[:], owner: i64,
                              call: const Expression&, recipe: i64) -> u8, ArrayElementProperties {
    let result .= checker.method_arrays[recipe];
    var view = ArrayElementProperties { fields: result.fields, untyped: result.untyped, unknown_element: result.unknown_element };
    if result.generic.parameter < 0 { return result.shape.types, view; }
    let annotation = explicit_call_type_argument(checker.type_members, call, result.generic.parameter);
    if annotation.start < annotation.end {
        view.annotation = annotation;
        view.fields = imported_type_reference(checker, source, annotation).properties;
        view.untyped = exported_annotation_kind(checker, source, annotation.start, annotation.end);
        view.unknown_element = annotation_is_unknown(checker, source, annotation);
        return resolve_annotation(checker, source, checker.declarations, checker.type_members, annotation.start, annotation.end), view;
    }
    let argument = projected_call_operand(expressions, call, result.generic.argument);
    if argument < 0 || call.type_arguments > 0 || call.spread_arguments { return TYPE_UNKNOWN, view; }
    if result.generic.factory {
        var node = call.right;
        for position in result.generic.argument { node = expressions[node].right; }
        return callback_primitive_result(checker, source, checker.declarations, expressions, node, TYPE_UNKNOWN, TYPE_UNKNOWN), view;
    }
    let first, last, _ = expression_annotation(checker, source, checker.declarations, expressions, owner, argument);
    view.annotation = Span { start: first, end: last };
    view.untyped = exported_annotation_kind(checker, source, first, last);
    view.unknown_element = annotation_is_unknown(checker, source, view.annotation);
    if first >= last {
        let literal, _, _ = const_literal_source(checker, source, expressions, owner, argument);
        if expressions[literal].kind == ExpressionKind.Object { view.literal_row = literal as i32; }
    }
    view.fields = imported_expression_property(checker, source, checker.declarations, expressions, owner, argument).properties;
    return check_expression(checker, source, "", checker.declarations, expressions, owner, argument, false), view;
}

fn materialize_method_callback(checker: Checker&, source: const u8[:], expressions: const Expression[:], owner: i64,
                               call: const Expression&, signature: Span) -> Span {
    let context = materialize_callback_context(checker, signature);
    if checker.callback_argument_templates.count == 0 { return context; }
    for i in signature.start..signature.end {
        let template = get(checker.callback_argument_templates, i);
        if template == null || (template.origin >= 0 && !template.factory) { continue; }
        var receiver = -1;
        if template.factory {
            let callee .= expressions[ungroup(expressions, call.left)];
            if callee.kind != ExpressionKind.Property && callee.kind != ExpressionKind.Element { continue; }
            receiver = result_receiver_call(checker, source, expressions, owner, callee.left, callee.token.start);
            if receiver < 0 { continue; }
            let factory .= expressions[receiver];
            if factory.spread_arguments { continue; }
            let member .= imported_value_member(checker, source, checker.declarations, expressions, owner, factory.left);
            if member.value_origin != template.origin {
                let local = local_method_object(checker, source, expressions, owner, factory.left);
                if local < 0 || checker.declaration_base + local != template.origin { continue; }
            }
        }
        let application: const Expression& = if receiver >= 0 { expressions[receiver] } else { call };
        let optional = template.parameter.optional;
        var annotation = explicit_call_type_argument(checker.type_members, application, template.parameter.position);
        let output = context.start + i - signature.start;
        var shape = checker.imported_context_types[output];
        if annotation.start >= annotation.end && application.type_arguments == 0 {
            let input = projected_call_operand(expressions, application, template.argument);
            if input < 0 { continue; }
            let first, end, _ = expression_annotation(checker, source, checker.declarations, expressions, owner, input);
            annotation = Span { start: first, end: end };
            if first >= end {
                shape.types = check_expression(checker, source, "", checker.declarations, expressions, owner, input, false);
                if optional && shape.types != TYPE_UNKNOWN { shape.types |= TYPE_UNDEFINED; }
            }
        }
        if annotation.start < annotation.end {
            set_callback_annotation(checker, source, annotation, shape, optional);
            if !optional { insert(checker.callback_type_arguments, output, annotation); }
        }
        checker.imported_context_types[output] = shape;
    }
    return context;
}

fn callback_parameter_slot(checker: Checker&, expressions: const Expression[:], target: i64) -> i64 {
    for &scope in checker.arrow_scopes {
        var next = scope.first_parameter;
        for slot in scope.imported_context.start..scope.imported_context.end {
            if next < 0 { break; }
            if next == target { return slot; }
            next = expressions[next].right;
        }
    }
    return -1;
}

// Consumer-local type syntax is needed for nested members of a supplied generic argument.
fn method_parameter_annotation(checker: Checker&, expressions: const Expression[:], target: i64) -> Span {
    let slot = callback_parameter_slot(checker, expressions, target);
    let annotation = get(checker.callback_type_arguments, slot);
    return if annotation != null { annotation } else { Span { start: 0, end: 0 } };
}

fn local_method_object(checker: Checker&, source: const u8[:], expressions: const Expression[:], owner: i64, index: i64, published: bool = true) -> i64 {
    let target = ungroup(expressions, index);
    let value .= expressions[target];
    if value.kind != ExpressionKind.Leaf || value.token.kind != TokenKind.Identifier || local_reference(checker, target) >= 0 { return -1; }
    let name = source[value.token.start..value.token.end];
    let binding = get(checker.symbols, name);
    if binding == null || (published && !contains(checker.local_method_objects, binding)) ||
       arrow_parameter(checker, source, expressions, owner, name) >= 0 ||
       find_parameter(checker, source, checker.declarations[owner], name) >= 0 { return -1; }
    return binding;
}

fn local_method_shape(checker: Checker&, source: const u8[:], expressions: const Expression[:],
                      owner: i64, target: i64, invoked: bool, available: i64 = -1) -> Span {
    let empty = Span { start: 0, end: 0 };
    let declaration = local_method_object(checker, source, expressions, owner, target);
    if declaration < 0 { return empty; }
    let binding .= checker.declarations[declaration];
    if binding.async_function || binding.generator { return empty; }
    var callable = binding.function_declaration;
    if !callable {
        if binding.initializer < 0 || !spells(source, binding.keyword, "const") { return empty; }
        let initializer .= expressions[ungroup(expressions, binding.initializer)];
        if initializer.async_function || initializer.generator { return empty; }
        callable = initializer.kind == ExpressionKind.Arrow || checker.values[declaration].indexed_reader;
    }
    if invoked != callable { return empty; }
    let span = get(checker.local_method_objects, declaration);
    let end = if available >= 0 { available } else { checker.published_binding_properties.len };
    return if span != null && span.end <= end { span } else { empty };
}

fn array_mapper_argument(expressions: const Expression[:], call: const Expression&, callee: const Expression&,
                         name: const u8[:]) -> i64 {
    if name != "map" || call.alternate != 1 || call.type_arguments != 0 ||
       call.construct || call.optional || call.spread_arguments || callee.optional { return -1; }
    return ungroup(expressions, expressions[call.right].left);
}

fn mapped_result_properties(checker: Checker&, source: const u8[:], declarations: const Declaration[:],
                            expressions: const Expression[:], owner: i64, argument: i64) -> Span {
    let result = inferred_arrow_return(checker, expressions[argument]);
    if result >= 0 {
        let call .= expressions[ungroup(expressions, result)];
        if call.kind != ExpressionKind.Call || call.optional || call.construct ||
           call.type_arguments > 0 || call.spread_arguments { return Span { start: 0, end: 0 }; }
        open_delegated_callback(checker, expressions, DelegatedValue { owner: owner, callback: argument });
        let fields = mapper_return_fields(checker, source, declarations, expressions, owner, call.left);
        checker.arrow_scopes.pop();
        return fields;
    }
    return mapper_return_fields(checker, source, declarations, expressions, owner, argument);
}

fn mapper_return_fields(checker: Checker&, source: const u8[:], declarations: const Declaration[:],
                        expressions: const Expression[:], owner: i64, argument: i64) -> Span {
    let empty = Span { start: 0, end: 0 };
    let mapper .= imported_value_member(checker, source, declarations, expressions, owner, argument);
    if mapper.has_value {
        if mapper.indexed_reader { return mapper.object_properties; }
        if mapper.parameter_start < 0 || mapper.generic_count > 0 || mapper.generator || mapper.async_function ||
           mapper.awaited_object || mapper.array_shape.kind != InferenceShapeKind.Unknown || mapper.ambient_overloads.start >= 0 ||
           contains(checker.call_overload_ranges, mapper.value_origin) { return empty; }
        return mapper.object_properties;
    }
    let target = module_value_reference(checker, source, expressions, owner, argument);
    if target >= 0 && checker.values[target].indexed_reader {
        return local_method_shape(checker, source, expressions, owner, argument, true);
    }
    if target < 0 || !declarations[target].function_declaration || declarations[target].generic_count > 0 ||
       declarations[target].minimum_arguments > 3 || checker.values[target].first_overload >= 0 { return empty; }
    return local_method_shape(checker, source, expressions, owner, argument, true);
}

fn local_method_slot(checker: Checker&, source: const u8[:], expressions: const Expression[:], owner: i64, callee: i64) -> i32 {
    let method .= expressions[callee];
    let key = member_key(expressions, callee);
    if key.kind == TokenKind.End { return -1; }
    let receiver = result_receiver_call(checker, source, expressions, owner, method.left, method.token.start);
    let target = if receiver >= 0 { expressions[receiver].left } else { method.left };
    let span = local_method_shape(checker, source, expressions, owner, target, receiver >= 0);
    let property = named_binding_property(checker.published_binding_properties, checker.published_sources, span, object_member_name(source, key));
    return if property >= 0 { checker.published_binding_properties[property].parameter.call_arguments } else { -1 };
}

// A factory <S>(schema: S) => (input: unknown) => S["output"] returns
// a function whose result is the same shape as typeof schema.output.
fn indexed_reader_properties(program: Program&, checker: Checker&, source: const u8[:], owner: i64, value: i64) -> Span {
    let empty = Span { start: 0, end: 0 };
    let expressions = checker.expressions;
    let call .= expressions[ungroup(expressions, value)];
    if call.kind != ExpressionKind.Call || call.construct || call.optional || call.type_arguments > 0 ||
       call.spread_arguments || call.alternate != 1 || call.right < 0 || program.value_property_ranges.count == 0 { return empty; }
    let factory .= imported_value_member(checker, source, checker.declarations, expressions, owner, call.left);
    let origin = factory.value_origin;
    if origin < 0 { return empty; }
    let outer .= checker.all_declarations[origin];
    if !outer.function_declaration || outer.generic_count != 1 || outer.type_start >= outer.type_end ||
       outer.parameter_start >= outer.parameter_end || outer.minimum_arguments > 1 || outer.overload_signature { return empty; }
    let file = declaration_source_index(checker, origin);
    if file < 0 { return empty; }
    let nodes = declared_type_members(checker, file);
    let text = declared_type_source(checker, file);
    let parameter .= checker.all_parameters[checker.parsed_files[file].parameters.start + outer.parameter_start];
    let generics = Span { start: outer.generic_start, end: outer.generic_end };
    let input = Span { start: parameter.type_start, end: parameter.type_end };
    let returned = Span { start: outer.type_start, end: outer.type_end };
    if parameter.rest || type_parameter_index(text, nodes, generics, input) != 0 ||
       nodes[returned.start].kind != TypeSyntaxKind.Function || nodes[returned.start].end != returned.end { return empty; }
    let inner = declared_signature_annotation(checker, DeclaredType { file: file, owner: origin, syntax: returned });
    let at = inner.returns.start;
    if inner.generic_count != 0 || at + 3 != returned.end || nodes[at].kind != TypeSyntaxKind.Name ||
       nodes[at].keyof || nodes[at].base_end != at + 1 || nodes[at].end != returned.end ||
       !spells(text, nodes[at].token, text[nodes[generics.start].token.start..nodes[generics.start].token.end]) ||
       nodes[at + 1].kind != TypeSyntaxKind.IndexSuffix || nodes[at + 2].token.kind != TokenKind.String { return empty; }
    let key = object_member_name(text, nodes[at + 2].token);
    var scratch: BindingProperty[>..<] = [];
    let shape, _ = projected_expression_member(program, checker, source, checker.parsed_files[checker.file_id].source.start,
        owner, expressions[call.right].left, key, PUBLISHED_VALUE_DEPTH, scratch);
    if shape.properties.start < shape.properties.end {
        checker.values[owner].indexed_reader = true;
        insert(checker.local_method_objects, owner, shape.properties);
    }
    return shape.properties;
}

recursive fn publish_local_method_object(program: Program&, checker: Checker&, file_id: i64, source: const u8[:],
                                         owner: i64, visited: HashTable<i64, bool>&) {
    let expressions = checker.expressions;
    let decl .= checker.declarations[owner];
    if decl.class_member || decl.namespace_owner >= 0 || decl.ambient || decl.type_start < decl.type_end ||
       decl.generator || decl.async_function || decl.overload_signature || checker.values[owner].first_overload >= 0 ||
       contains(checker.local_method_objects, owner) || contains(visited, owner) { return; }
    var body = decl.body;
    var value = -1;
    if !decl.function_declaration {
        if decl.initializer < 0 || decl.binding_leaf || !spells(source, decl.keyword, "const") { return; }
        value = ungroup(expressions, decl.initializer);
        let arrow .= expressions[value];
        if arrow.kind == ExpressionKind.Call {
            indexed_reader_properties(program, checker, source, owner, value);
            return;
        }
        if arrow.kind == ExpressionKind.Arrow {
            if arrow.type_start < arrow.type_end || arrow.async_function || arrow.generator { return; }
            value = arrow.left;
            body = arrow.body;
        }
    }
    if body >= 0 {
        if checker.controls[body].falls_through { return; }
        value = -1;
        single_value_return(checker, body, value, true);
    }
    if value < 0 || expressions[ungroup(expressions, value)].kind != ExpressionKind.Object { return; }
    insert(visited, owner, true);
    var next = expressions[ungroup(expressions, value)].left;
    while next >= 0 {
        let item .= expressions[next];
        if item.left >= 0 && item.alternate < 0 {
            let call = result_receiver_call(checker, source, expressions, owner, item.left, item.token.end);
            if call >= 0 {
                let factory = local_method_object(checker, source, expressions, owner, expressions[call].left, false);
                if factory >= 0 { publish_local_method_object(program, checker, file_id, source, factory, visited); }
            }
        }
        next = item.right;
    }
    var member = ModuleExport {};
    publish_inferred_object_properties(program, checker, file_id, source, owner, value, member, true);
}

fn publish_local_method_objects(program: Program&, checker: Checker&, file_id: i64, source: const u8[:]) {
    var visited = HashTable<i64, bool> {};
    for owner in checker.declarations.len { publish_local_method_object(program, checker, file_id, source, owner, visited); }
    publish_local_mapper_results(program, checker, file_id, source);
}

fn publish_local_mapper_results(program: Program&, checker: Checker&, file_id: i64, source: const u8[:]) {
    let expressions = checker.expressions;
    for &call in expressions {
        if call.kind != ExpressionKind.Call || call.alternate != 1 { continue; }
        let callee .= expressions[ungroup(expressions, call.left)];
        if callee.kind != ExpressionKind.Property { continue; }
        let argument = array_mapper_argument(expressions, call, callee, source[callee.token.start..callee.token.end]);
        if argument < 0 { continue; }
        let callback .= expressions[argument];
        if callback.kind != ExpressionKind.Leaf || callback.token.kind != TokenKind.Identifier { continue; }
        let target = get(checker.symbols, source[callback.token.start..callback.token.end]);
        if target == null { continue; }
        let declaration .= checker.declarations[target];
        if !declaration.function_declaration || declaration.async_function || declaration.generator ||
           declaration.generic_count > 0 || declaration.minimum_arguments > 3 || checker.values[target].first_overload >= 0 ||
           checker.values[target].mapper_result_published { continue; }
        checker.values[target].mapper_result_published = true;
        let previous = checker.type_owner;
        checker.type_owner = target;
        var member = ModuleExport { has_value: true, value_origin: checker.declaration_base + target };
        publish_exported_object_properties(program, checker, file_id, source, member);
        if member.object_properties.start < member.object_properties.end {
            insert(checker.local_method_objects, target, member.object_properties);
        }
        checker.type_owner = previous;
    }
}
