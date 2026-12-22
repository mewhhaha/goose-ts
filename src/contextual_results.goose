// A generic callback factory can infer T from the expected result Container<T>.
// Keep declaration identities so independent libraries can reuse the same names.
struct ResultMethod {
    owner: i64,
    method: i64,
    field: Span,
    container: i64,
    position: i64,
    rest: bool,
    next: i64,
}

struct ResultInput {
    parameter: CallbackParameter = CallbackParameter {},
    annotation: Span = Span { start: 0, end: 0 },
}

fn result_container(checker: Checker&, source: const u8[:], annotation: Span) -> i64, Span {
    let empty = Span { start: 0, end: 0 };
    if annotation.start >= annotation.end { return -1, empty; }
    let node .= checker.type_members[annotation.start];
    if node.arguments != 1 || node.keyof || node.base_end != annotation.end || node.end != annotation.end {
        return -1, empty;
    }
    return named_annotation_origin(checker, source, annotation.start, node);
}

// Recognize a unary transform (x: C<A>) => C<B> by declaration identity
// and the positions of A and B in the enclosing generic signature.
fn transform_container(checker: Checker&, source: const u8[:], generics: Span, annotation: Span,
                       input: i64, output: i64) -> i64 {
    let signature = callable_annotation(checker, source, annotation.start, annotation.end);
    if signature.generic_count != 0 || signature.parameters.start >= signature.parameters.end { return -1; }
    let first, next = required_object_parameter(checker, source, signature.parameters.start, false);
    if next != signature.parameters.end { return -1; }
    let origin, from = result_container(checker, source, first);
    if origin < 0 || type_parameter_index(source, checker.type_members, generics, from) != input { return -1; }
    let result, to = result_container(checker, source, signature.returns);
    if origin != result || type_parameter_index(source, checker.type_members, generics, to) != output { return -1; }
    return origin;
}

fn transform_callback(checker: Checker&, source: const u8[:], owner: i64, container: i64, index: i64) -> i64 {
    let expressions = checker.expressions;
    let call .= expressions[index];
    if call.kind != ExpressionKind.Call || call.construct || call.optional || call.spread_arguments ||
       call.type_arguments > 0 || call.alternate != 1 || call.right < 0 { return -1; }
    let target = result_function_target(checker, source, expressions, owner, call.left);
    if target < 0 || checker.values[target].first_overload >= 0 { return -1; }
    let factory .= checker.declarations[target];
    if factory.generic_count != 2 || factory.generic_end != factory.generic_start + 2 ||
       factory.parameter_end != factory.parameter_start + 1 || factory.overload_signature ||
       factory.async_function || factory.generator || factory.class_member { return -1; }
    let signature = declared_generic_signature(factory);
    if transform_container(checker, source, signature.generics, signature.returns, 0, 1) != container { return -1; }
    let param, _ = required_object_parameter(checker, source, factory.parameter_start, true);
    let callback = callable_annotation(checker, source, param.start, param.end);
    let arrow = pipeline_argument(expressions, call, 0);
    if arrow < 0 || contextual_arrow_input(checker, source, signature.generics, callback, expressions[arrow]) != 0 ||
       type_parameter_index(source, checker.type_members, signature.generics, callback.returns) != 1 { return -1; }
    return arrow;
}

// In a composition, each intermediate type is both the output of one
// transform and the input to the next. Only use an independent literal
// return, so typing the callback never depends on its own inferred input.
fn prepare_composed_inputs(checker: Checker&, source: const u8[:], owner: i64,
                           function: const Declaration&, call: const Expression&) {
    if owner < 0 || call.optional || function.generic_end != function.generic_start + function.generic_count ||
       function.parameter_end - function.parameter_start != call.alternate { return; }
    let signature = declared_generic_signature(function);
    let container = transform_container(checker, source, signature.generics, signature.returns, 0, call.alternate);
    let local = container - checker.declaration_base;
    if local < 0 || local >= checker.declarations.len { return; }
    let class .= checker.declarations[local];
    if !class.class_declaration || class.generic_count != 1 { return; }
    let generics = Span { start: class.generic_start, end: class.generic_end };
    var carried = false;
    for member in local + 1..local + 1 + class.class_member_count {
        let field .= checker.declarations[member];
        if field.static_member || field.function_declaration || field.type_start == field.type_end { continue; }
        let element = array_element_annotation(checker, source, field.type_start, field.type_end);
        if type_parameter_index(source, checker.type_members, generics, element) == 0 { carried = true; break; }
    }
    if !carried { return; }
    for i in call.alternate {
        let parameter, _ = required_object_parameter(checker, source, function.parameter_start + i, true);
        if transform_container(checker, source, signature.generics, parameter, i, i + 1) != container { return; }
    }
    let expressions = checker.expressions;
    var argument = call.right;
    var previous = TYPE_UNKNOWN;
    while argument >= 0 {
        let entry .= expressions[argument];
        if entry.left < 0 { return; }
        let arrow = transform_callback(checker, source, owner, container, ungroup(expressions, entry.left));
        if arrow >= 0 && previous != TYPE_UNKNOWN && !contains(checker.result_inputs, arrow) {
            insert(checker.result_inputs, arrow, ResultInput { parameter: CallbackParameter { types: previous } });
        }
        previous = TYPE_UNKNOWN;
        if arrow >= 0 && entry.right >= 0 {
            let body = inferred_arrow_return(checker, expressions[arrow]);
            if body >= 0 {
                let result = literal_assignment_field(checker, source, body);
                if !result.array && (result.types == TYPE_STRING || result.types == TYPE_NUMBER || result.types == TYPE_BOOLEAN) {
                    previous = result.types;
                }
            }
        }
        argument = entry.right;
    }
}

fn publish_result_factory(program: Program&, checker: Checker&, source: const u8[:], owner: i64) {
    let decl .= checker.declarations[owner];
    if decl.type_start >= decl.type_end || decl.overload_signature || checker.values[owner].first_overload >= 0 ||
       decl.async_function || decl.generator || decl.class_member || decl.alias || decl.binding_leaf { return; }
    var signature = declared_generic_signature(decl);
    if !decl.function_declaration {
        if checker.type_members[decl.type_start].kind != TypeSyntaxKind.GenericFunction { return; }
        signature = callable_annotation(checker, source, decl.type_start, decl.type_end);
    }
    if signature.generic_count != 1 || signature.generics.end != signature.generics.start + 1 ||
       signature.parameters.start >= signature.parameters.end { return; }
    let result, argument = result_container(checker, source, signature.returns);
    if result < 0 || type_parameter_index(source, checker.type_members, signature.generics, argument) != 0 { return; }
    let param, _ = required_object_parameter(checker, source, signature.parameters.start, decl.function_declaration);
    let callback = callable_annotation(checker, source, param.start, param.end);
    if callback.generic_count != 0 || callback.parameters.start >= callback.parameters.end { return; }
    let first, _ = required_object_parameter(checker, source, callback.parameters.start, false);
    if type_parameter_index(source, checker.type_members, signature.generics, first) != 0 { return; }
    insert(program.result_factories, checker.declaration_base + owner, result);
}

// Check<T> = Filter<T> | Group<T> accepts either returned container with the same argument.
fn publish_result_union(program: Program&, checker: Checker&, source: const u8[:], owner: i64) {
    let decl .= checker.declarations[owner];
    if !decl.alias || decl.interface_type || decl.generic_count != 1 || decl.type_start >= decl.type_end ||
       checker.type_members[decl.type_start].end >= decl.type_end { return; }
    var alternatives: i64[>..<] = [];
    var at = decl.type_start;
    while at < decl.type_end {
        let node .= checker.type_members[at];
        if node.intersection { return; }
        let target, arg = result_container(checker, source, Span { start: at, end: node.end });
        if target < 0 || type_parameter_index(source, checker.type_members,
            Span { start: decl.generic_start, end: decl.generic_end }, arg) != 0 { return; }
        alternatives.push(target);
        at = node.end;
    }
    for alternative in alternatives {
        insert(program.result_union_members, Span { start: checker.declaration_base + owner, end: alternative }, true);
    }
}

fn register_result_method(program: Program&, checker: Checker&, source: const u8[:], owner: i64,
                          method: Token, annotation: Span, position: i64, rest: bool) {
    let container, argument = result_container(checker, source, annotation);
    if container < 0 || argument.end != argument.start + 3 { return; }
    let subject .= checker.type_members[argument.start];
    if !spells(source, subject.token, "this") || subject.base_end != argument.start + 1 { return; }
    let field = literal_type_index(checker, subject.base_end, argument.end);
    if field.kind != TokenKind.String { return; }
    let offset = program.parsed[checker.file_id].source.start;
    let name = object_member_name(source, method);
    let head = get(program.result_method_heads, name);
    let previous: i64 = if head == null { -1 } else { head };
    let id = offset + method.start + (if method.kind == TokenKind.String { 1 } else { 0 });
    var other = previous;
    while other >= 0 {
        let item .= program.result_methods[other];
        if item.method == id && item.position == position { return; }
        other = item.next;
    }
    insert(program.result_method_heads, name, program.result_methods.len);
    program.result_methods.push(ResultMethod { owner: checker.declaration_base + owner, method: id,
        field: Span { start: offset + field.start + 1, end: offset + field.end - 1 }, container: container,
        position: position, rest: rest, next: previous });
}

fn publish_result_methods(program: Program&, checker: Checker&, source: const u8[:], owner: i64) {
    let decl .= checker.declarations[owner];
    let nodes = checker.type_members;
    if !decl.interface_type || contains(program.augmentation_heads, checker.declaration_base + owner) { return; }
    let shape = declaration_type_shape(nodes, decl);
    var at = shape.start;
    while at < shape.end {
        let field = at;
        let item .= nodes[field];
        at = item.end;
        if item.kind != TypeSyntaxKind.ObjectProperty || item.optional || field + 1 >= at ||
           nodes[field + 1].kind != TypeSyntaxKind.Function { continue; }
        let signature = callable_annotation(checker, source, field + 1, at);
        var param = signature.parameters.start;
        var position = 0;
        while param < signature.parameters.end {
            let parameter .= nodes[param];
            var annotation = Span { start: param + 1, end: parameter.end };
            param = parameter.end;
            if parameter.rest && annotation.start < annotation.end && nodes[annotation.start].kind == TypeSyntaxKind.Tuple {
                var n = annotation.start + 1;
                while n < annotation.end && nodes[n].kind == TypeSyntaxKind.TupleElement {
                    let element .= nodes[n];
                    var part = Span { start: n + 1, end: element.end };
                    if element.rest { part = array_element_annotation(checker, source, part.start, part.end); }
                    register_result_method(program, checker, source, owner, item.token, part, position, element.rest);
                    position += 1;
                    n = element.end;
                }
            } else {
                if parameter.rest { annotation = array_element_annotation(checker, source, annotation.start, annotation.end); }
                register_result_method(program, checker, source, owner, item.token, annotation, position, parameter.rest);
                position += 1;
            }
        }
    }
}

fn result_factory_call(checker: Checker&, source: const u8[:], owner: i64, call: const Expression&) -> i64, i64 {
    if call.kind != ExpressionKind.Call || call.construct || call.optional || call.type_arguments > 0 ||
       call.spread_arguments || call.alternate != 1 { return -1, -1; }
    let nodes = checker.expressions;
    let arrow = ungroup(nodes, nodes[call.right].left);
    let callback .= nodes[arrow];
    if callback.kind != ExpressionKind.Arrow || callback.right < 0 || callback.generic_start != callback.generic_end { return -1, -1; }
    let param .= nodes[callback.right];
    if param.left != param.alternate || param.rest || param.default_value >= 0 { return -1, -1; }
    let callee = ungroup(nodes, call.left);
    let exported .= imported_value_member(checker, source, checker.declarations, nodes, owner, callee);
    var origin = exported.value_origin;
    if !exported.has_value && nodes[callee].kind == ExpressionKind.Leaf {
        let local = module_value_reference(checker, source, nodes, owner, callee);
        if local >= 0 { origin = checker.declaration_base + local; }
    }
    let container = get(checker.result_factories, origin);
    return if container != null { container } else { -1 }, arrow;
}

fn accepts_result(checker: Checker&, container: i64, result: i64) -> bool {
    return container == result || contains(checker.result_union_members, Span { start: container, end: result });
}

fn expect_result_annotation(checker: Checker&, source: const u8[:], owner: i64, call: const Expression&, context: Span) {
    let expected, annotation = result_container(checker, source, context);
    if expected < 0 { return; }
    let result, arrow = result_factory_call(checker, source, owner, call);
    if result < 0 || !accepts_result(checker, expected, result) { return; }
    var input = ResultInput { annotation: annotation };
    set_callback_annotation(checker, source, annotation, input.parameter);
    insert(checker.result_inputs, arrow, input);
}

fn expect_method_result(program: Program&, checker: Checker&, source: const u8[:], owner: i64, callee: const Expression&, position: i64,
                        argument: const Expression&) {
    let method = object_member_name(source, callee.token);
    let head = get(program.result_method_heads, method);
    if head == null { return; }
    var next: i64 = head;
    let result, arrow = result_factory_call(checker, source, owner, argument);
    if result < 0 { return; }
    while next >= 0 {
        let plan = program.result_methods[next];
        next = plan.next;
        if position != plan.position && (!plan.rest || position < plan.position) { continue; }
        if !accepts_result(checker, plan.container, result) { continue; }
        let key = program.sources[plan.field.start..plan.field.end];
        let start, end, _ = expression_annotation(checker, source, checker.declarations, checker.expressions, owner, callee.left);
        var input = ResultInput {};
        if start < end {
            let _, origin = generic_type_declaration(checker, source, TypeView { syntax: Span { start: start, end: end }, owner: owner });
            if origin != plan.owner { continue; }
            input.annotation = instantiated_field(checker, source, Span { start: start, end: end }, key);
            if input.annotation.start >= input.annotation.end { continue; }
            set_callback_annotation(checker, source, input.annotation, input.parameter);
        } else {
            var scratch: BindingProperty[>..<] = [];
            let offset = program.parsed[checker.file_id].source.start;
            let _, method_result = projected_expression_member(program, checker, source, offset, owner, callee.left, key, 24, scratch, false, method);
            if method_result.method_declaration != plan.method { continue; }
            let payload, marker = projected_expression_member(program, checker, source, offset, owner, callee.left, key, 24, scratch);
            input.parameter = payload;
            checker.published_binding_properties = program.binding_properties[..];
            checker.published_property_literals = program.property_literals[..];
            if !input.parameter.array && !input.parameter.instance && input.parameter.types == TYPE_UNKNOWN &&
               input.parameter.properties.start >= input.parameter.properties.end && !input.parameter.unknown_type { continue; }
        }
        insert(checker.result_inputs, arrow, input);
        return;
    }
}

// An explicit argument to f<S>(init: () => S) supplies context before the
// initializer body is checked, even if it references a binding of the call.
fn local_initializer_result(checker: Checker&, source: const u8[:], owner: i64, call: const Expression&) {
    let expressions = checker.expressions;
    let input = ungroup(expressions, expressions[call.right].left);
    let arrow .= expressions[input];
    if arrow.kind != ExpressionKind.Arrow || arrow.generator || arrow.async_function || arrow.right >= 0 ||
       arrow.type_start < arrow.type_end || arrow.generic_start < arrow.generic_end || arrow.left < 0 ||
       expressions[ungroup(expressions, arrow.left)].kind != ExpressionKind.Object ||
       contains(checker.initializer_contexts, input) { return; }
    let target = result_function_target(checker, source, expressions, owner, call.left);
    if target < 0 || checker.values[target].first_overload >= 0 { return; }
    let declaration .= checker.declarations[target];
    if declaration.parameter_start + 1 != declaration.parameter_end || declaration.rest_parameter ||
       declaration.generic_count != call.type_arguments { return; }
    let parameter .= checker.parameters[declaration.parameter_start];
    let initializer = callable_annotation(checker, source, parameter.type_start, parameter.type_end);
    if initializer.generic_count != 0 || initializer.parameters.start != initializer.parameters.end { return; }
    let generics = Span { start: declaration.generic_start, end: declaration.generic_end };
    let slot = type_parameter_index(source, checker.type_members, generics, initializer.returns);
    let argument = explicit_call_type_argument(checker.type_members, call, slot);
    var result = contextual_type_span(checker, source, argument.start, argument.end);
    while result.start < result.end && checker.type_members[result.start].arguments == 1 {
        let operand = property_utility_operand(checker, source, result);
        if operand.start >= operand.end { break; }
        result = operand;
    }
    if result.start >= result.end || checker.type_members[result.start].kind != TypeSyntaxKind.Object ||
       checker.type_members[result.start].base_end != result.end { return; }
    // The inferred object can have additional fields beyond the return type.
    insert(checker.initializer_contexts, input, InitializerContext {
        result: result, constraint: result, parameters: Span { start: -1, end: -1 }
    });
}

// In make = factory<Data>(), make(args => row => ...), the type of row
// can be fixed by Data before the argument tuple and result are inferred.
fn returned_factory_input(checker: Checker&, source: const u8[:], owner: i64, call: const Expression&,
                          value: i64) -> Span {
    let empty = Span { start: 0, end: 0 };
    let expressions = checker.expressions;
    let outer .= expressions[ungroup(expressions, value)];
    if outer.kind != ExpressionKind.Arrow || outer.left < 0 || outer.body >= 0 || outer.async_function ||
       outer.generator || outer.generic_start < outer.generic_end || outer.type_start < outer.type_end { return empty; }
    let inner .= expressions[ungroup(expressions, outer.left)];
    if inner.kind != ExpressionKind.Arrow || inner.right < 0 || inner.generic_start < inner.generic_end { return empty; }
    let input .= expressions[inner.right];
    if input.rest || input.binding >= 0 || input.right >= 0 || input.left < input.alternate { return empty; }
    let initializer = prior_const_initializer(checker, source, expressions, owner, ungroup(expressions, call.left), call.token.start);
    if initializer < 0 { return empty; }
    let factory .= expressions[ungroup(expressions, initializer)];
    if factory.kind != ExpressionKind.Call || factory.type_arguments == 0 || factory.construct ||
       factory.optional || factory.alternate != 0 { return empty; }
    let target = result_function_target(checker, source, expressions, owner, factory.left);
    if target < 0 || checker.values[target].first_overload >= 0 { return empty; }
    let declaration .= checker.declarations[target];
    let nodes = checker.type_members;
    let make = callable_annotation(checker, source, declaration.type_start, declaration.type_end);
    let first = make.parameters.start;
    if first >= make.parameters.end || nodes[first].end != make.parameters.end || nodes[first].rest { return empty; }
    let callback = Span { start: first + 1, end: make.parameters.end };
    if callback.start >= callback.end { return empty; }
    let head .= nodes[callback.start];
    if head.kind != TypeSyntaxKind.Generic || head.keyof || head.base_end != callback.end { return empty; }
    let name = source[head.token.start..head.token.end];
    let binding = type_view_target(checker, source, annotation_scope(checker, head.token), name);
    if binding < 0 || local_type_alias(checker, name, head.token.start) >= 0 { return empty; }
    let alias .= checker.declarations[binding];
    if !alias.alias || alias.generic_count != head.arguments { return empty; }
    let signature = callable_annotation(checker, source, alias.type_start, alias.type_end);
    let returned = callable_annotation(checker, source, signature.returns.start, signature.returns.end);
    let args = returned.parameters;
    if signature.generic_count != 0 || returned.generic_count != 0 || args.start >= args.end ||
       nodes[args.start].end != args.end || nodes[args.start].rest || nodes[args.start].optional { return empty; }
    let slot = type_parameter_index(source, nodes, Span { start: alias.generic_start, end: alias.generic_end },
                                    Span { start: args.start + 1, end: args.end });
    if slot < 0 { return empty; }
    var at = callback.start + 1;
    for _ in slot { at = nodes[at].argument_end; }
    let actual = Span { start: at, end: nodes[at].argument_end };
    if type_parameter_index(source, nodes, make.generics, actual) >= 0 { return empty; }
    let generics = Span { start: declaration.generic_start, end: declaration.generic_end };
    return explicit_call_type_argument(nodes, factory, type_parameter_index(source, nodes, generics, actual));
}

struct ResultCallSite { call: i64, owner: i64, scopes: Span }

fn nested_callback_argument(nodes: const Expression[:], call: const Expression&) -> bool {
    var next = call.right;
    while next >= 0 {
        let inner .= nodes[ungroup(nodes, nodes[next].left)];
        if inner.kind == ExpressionKind.Call && inner.alternate == 1 && !inner.construct && !inner.optional &&
           !inner.spread_arguments && inner.type_arguments == 0 && nodes[ungroup(nodes, nodes[inner.right].left)].kind == ExpressionKind.Arrow { return true; }
        next = nodes[next].right;
    }
    return false;
}

fn nested_method_call(nodes: const Expression[:], call: const Expression&) -> bool {
    if call.kind != ExpressionKind.Call || call.right < 0 || call.construct || call.optional || call.spread_arguments { return false; }
    let callee .= nodes[ungroup(nodes, call.left)];
    return callee.kind == ExpressionKind.Property && !callee.optional && nested_callback_argument(nodes, call);
}

fn prepare_result_inputs(program: Program&, checker: Checker&, source: const u8[:]) {
    let nodes = checker.expressions;
    let previous = checker.type_owner;
    for &site in checker.result_sites {
        let call .= nodes[site.call];
        let callee .= nodes[ungroup(nodes, call.left)];
        checker.arrow_scopes.append(checker.result_scopes[site.scopes.start..site.scopes.end]);
        checker.type_owner = site.owner;
        var next = call.right;
        var position = 0;
        while next >= 0 {
            let argument .= nodes[ungroup(nodes, nodes[next].left)];
            if argument.kind == ExpressionKind.Call {
                expect_method_result(program, checker, source, site.owner, callee, position, argument);
            }
            next = nodes[next].right;
            position += 1;
        }
        for frame in site.scopes.end - site.scopes.start { checker.arrow_scopes.pop(); }
    }
    checker.type_owner = previous;
}
