// Recover a mapper returning an object through aliases, filters and
// generic callbacks that forward their result. Keep the original syntax
// so property reads and destructuring use the same projection.
fn object_mapper_call(checker: Checker&, source: const u8[:], expressions: const Expression[:],
                      owner: i64, receiver: i64) -> i64 {
    var index = ungroup(expressions, receiver);
    for _ in 16 {
        let call .= expressions[index];
        if call.kind == ExpressionKind.Leaf {
            let init = prior_const_initializer(checker, source, expressions, owner, index, call.token.start);
            if init < 0 { return -1; }
            index = ungroup(expressions, init);
            continue;
        }
        if call.kind != ExpressionKind.Call || call.construct || call.optional || call.type_arguments > 0 ||
           call.spread_arguments { return -1; }
        let callee .= expressions[ungroup(expressions, call.left)];
        if callee.kind == ExpressionKind.Property && !callee.optional {
            let method = object_member_name(source, callee.token);
            if method == "map" && call.alternate >= 1 && call.alternate <= 2 {
                let arrow .= expressions[pipeline_argument(expressions, call, 0)];
                if arrow.kind != ExpressionKind.Arrow || arrow.right < 0 || arrow.async_function { return -1; }
                let param .= expressions[arrow.right];
                if param.binding >= 0 || param.rest || param.left < param.alternate { return -1; }
                let result = forwarded_arrow_result(checker, expressions, arrow);
                if result < 0 || expressions[ungroup(expressions, result)].kind != ExpressionKind.Object { return -1; }
                return index;
            }
            if method == "filter" || array_copy_method(method) {
                index = ungroup(expressions, callee.left);
                continue;
            }
        }
        let _, returned = inferred_factory_expression(checker, source, checker.declarations, expressions, owner, call);
        if returned >= 0 {
            index = ungroup(expressions, returned);
            continue;
        }
        if call.alternate != 1 { return -1; }
        let reader .= imported_value_member(checker, source, checker.declarations, expressions, owner, call.left);
        if !reader.generic_result.reads_carrier { return -1; }
        let payload = read_carrier_payload(checker, source, expressions, owner, call, reader);
        if payload.owner != owner || payload.expression < 0 || !payload.callback { return -1; }
        let result = forwarded_arrow_result(checker, expressions, expressions[payload.expression]);
        if result < 0 { return -1; }
        index = ungroup(expressions, result);
    }
    return -1;
}

fn mapped_row_field(checker: Checker&, source: const u8[:], expressions: const Expression[:],
                    owner: i64, index: i64, key: const u8[:], nested: const u8[:]) -> u8 {
    let call .= expressions[index];
    let callee .= expressions[ungroup(expressions, call.left)];
    let arrow .= expressions[pipeline_argument(expressions, call, 0)];
    let result = forwarded_arrow_result(checker, expressions, arrow);
    let literal .= expressions[ungroup(expressions, result)];
    let value = object_literal_property(source, expressions, literal.left, key);
    if value < 0 { return TYPE_UNKNOWN; }
    let field .= expressions[ungroup(expressions, value)];
    let input = array_callback_element_annotation(checker, source, checker.declarations, expressions, owner, callee.left);
    if input.start >= input.end { return TYPE_UNKNOWN; }
    if field.kind == ExpressionKind.Leaf && nested.len == 0 {
        let constant = literal_type(source, field.token);
        if constant != TYPE_UNKNOWN { return constant; }
    }
    let access = field.kind == ExpressionKind.Property || field.kind == ExpressionKind.Element;
    let base = ungroup(expressions, if access { field.left } else { value });
    let param = expressions[arrow.right].token;
    if expressions[base].kind != ExpressionKind.Leaf ||
       !spells(source, expressions[base].token, source[param.start..param.end]) { return TYPE_UNKNOWN; }
    var span = input;
    if access {
        let token = member_key(expressions, ungroup(expressions, value), true);
        if token.kind == TokenKind.End || field.optional { return TYPE_UNKNOWN; }
        let start, end = property_annotation(checker, source, checker.declarations, token, input.start, input.end);
        span = Span { start, end };
    }
    if nested.len > 0 {
        let start, end = property_annotation_named(checker, source, checker.declarations, nested, span.start, span.end);
        span = Span { start, end };
    }
    return resolve_annotation(checker, source, checker.declarations, checker.type_members, span.start, span.end);
}

// Keep the mapper's parameter in scope while checking the array it returns.
recursive fn mapped_nested_array(checker: Checker&, source: const u8[:], expressions: const Expression[:],
                                 owner: i64, call: const Expression&, receiver: i64, limit: i64,
                                 context: ArrayCallbackContext?) -> InferenceShape {
    if call.optional || call.spread_arguments || call.right < 0 || call.alternate > 2 ||
       (checker.libraries & LIB_ES5) == 0 { return InferenceShape {}; }
    let mapper = ungroup(expressions, expressions[call.right].left);
    let arrow .= expressions[mapper];
    if arrow.kind != ExpressionKind.Arrow {
        let known, _ = array_callback_receiver(checker, source, checker.declarations, expressions, owner, receiver, limit);
        if !known { return InferenceShape {}; }
        let target = result_function_target(checker, source, expressions, owner, mapper);
        var shape = InferenceShape {};
        var element = ArrayElementProperties {};
        if target >= 0 {
            let function .= checker.declarations[target];
            if function.generic_count != 0 || function.generator || function.async_function ||
               checker.values[target].first_overload >= 0 { return shape; }
            shape = array_annotation_shape(checker, source, checker.declarations, function.type_start, function.type_end);
            element.annotation = array_element_annotation(checker, source, function.type_start, function.type_end);
        } else {
            let member .= imported_value_member(checker, source, checker.declarations, expressions, owner, mapper);
            if !member.array_return || member.awaited_array || member.generator || member.generic_count != 0 ||
               contains(checker.call_overload_ranges, member.value_origin) { return shape; }
            shape = member.array_shape;
            element.fields = member.array_element_properties;
        }
        return store_nested_array_view(checker, shape, element, context);
    }
    if arrow.async_function || arrow.generator { return InferenceShape {}; }
    let returned = forwarded_arrow_result(checker, expressions, arrow);
    if returned < 0 && arrow.type_start == arrow.type_end { return InferenceShape {}; }
    if returned >= 0 && arrow.type_start == arrow.type_end {
        let item .= expressions[ungroup(expressions, returned)];
        if item.kind != ExpressionKind.Array && item.kind != ExpressionKind.Call && item.kind != ExpressionKind.Property &&
           item.kind != ExpressionKind.Element && item.kind != ExpressionKind.Leaf && item.kind != ExpressionKind.TypeAssertion &&
           item.kind != ExpressionKind.NonNullAssertion {
            return InferenceShape {};
        }
    }
    for active in checker.array_arrow_stack { if active == mapper { return InferenceShape {}; } }
    checker.array_arrow_stack.push(mapper);
    let declarations = checker.declarations;
    let known, types = array_callback_receiver(checker, source, declarations, expressions, owner, receiver, limit);
    var result = InferenceShape {};
    var view = ArrayElementProperties {};
    if known && arrow.type_start < arrow.type_end {
        result = array_annotation_shape(checker, source, declarations, arrow.type_start, arrow.type_end);
        view.annotation = array_element_annotation(checker, source, arrow.type_start, arrow.type_end);
    } else if known {
        var input = ArrayCallbackContext { parameters: 3, element: types };
        if types == TYPE_UNKNOWN {
            input.element_annotation = array_callback_element_annotation(checker, source, declarations, expressions, owner, receiver, limit);
            let fields = imported_array_element_properties(checker, source, declarations, expressions, owner, receiver, limit);
            apply_element_properties(input, fields);
        }
        checker.arrow_scopes.push(ArrowScope { owner: owner, expression: mapper, immediately_called: false,
            first_parameter: arrow.right, self_name: arrow.alternate, array_context: input });
        let array, element = array_callback_receiver(checker, source, declarations, expressions, owner, returned);
        if array {
            result = InferenceShape { kind: InferenceShapeKind.Array, types: element };
            let item .= expressions[ungroup(expressions, returned)];
            if item.kind == ExpressionKind.Property || item.kind == ExpressionKind.Element || item.kind == ExpressionKind.Leaf ||
               item.kind == ExpressionKind.TypeAssertion || item.kind == ExpressionKind.NonNullAssertion {
                let start, end, _ = expression_annotation(checker, source, declarations, expressions, owner, returned);
                if standard_readonly_array(checker, source, Span { start: start, end: end }) {
                    result.kind = InferenceShapeKind.ReadonlyArray;
                }
            }
            if context != null && element == TYPE_UNKNOWN {
                view = imported_array_element_properties(checker, source, declarations, expressions, owner, returned, 9223372036854775807);
                if view.annotation.start == view.annotation.end {
                    view.annotation = array_callback_element_annotation(checker, source, declarations, expressions, owner, returned);
                }
            }
        }
        checker.arrow_scopes.pop();
    }
    checker.array_arrow_stack.pop();
    return store_nested_array_view(checker, result, view, context);
}

fn store_nested_array_view(checker: Checker&, result: InferenceShape, view: const ArrayElementProperties&,
                           context: ArrayCallbackContext?) -> InferenceShape {
    if context != null && result.kind != InferenceShapeKind.Unknown &&
       (view.fields.start < view.fields.end || view.annotation.start < view.annotation.end || view.untyped != UntypedKind.None || view.unknown_element) {
        context.nested_view = checker.nested_array_views.len as i32;
        checker.nested_array_views.push(view);
    }
    return result;
}

fn nested_parameter_context(checker: Checker&, expressions: const Expression[:], target: i64) -> const ArrayCallbackContext? {
    for &scope in checker.arrow_scopes {
        let context .= scope.array_context;
        if context.nested_element.kind == InferenceShapeKind.Unknown || scope.first_parameter < 0 { continue; }
        let second = expressions[scope.first_parameter].right;
        if (context.parameters != 4 && target == scope.first_parameter) ||
           ((context.compare_elements || context.parameters == 4) && target == second) { return context; }
    }
    return null;
}

fn nested_parameter_view(checker: Checker&, source: const u8[:], expressions: const Expression[:], owner: i64, index: i64) -> ArrayElementProperties {
    if checker.nested_array_views.len == 0 || expressions[index].kind != ExpressionKind.Leaf ||
       expressions[index].token.kind != TokenKind.Identifier || local_reference(checker, index) >= 0 { return ArrayElementProperties {}; }
    let token = expressions[index].token;
    let target = arrow_parameter(checker, source, expressions, owner, source[token.start..token.end]);
    if target < 0 { return ArrayElementProperties {}; }
    let parameter .= expressions[target];
    if parameter.kind != ExpressionKind.ArrowParameter || parameter.binding >= 0 || parameter.left != parameter.alternate ||
       parameter.default_value >= 0 { return ArrayElementProperties {}; }
    let context = nested_parameter_context(checker, expressions, target);
    if context != null && context.nested_view >= 0 { return checker.nested_array_views[context.nested_view]; }
    return ArrayElementProperties {};
}
