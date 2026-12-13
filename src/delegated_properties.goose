// A local storing the result of yield* has the iterator's return type.
// Only follow earlier initializers while looking through a returned object.
fn declared_yield_annotation(checker: Checker&, source: const u8[:], expressions: const Expression[:],
                            owner: i64, input: i64) -> Span {
    let empty = Span { start: 0, end: 0 };
    if input < 0 { return empty; }
    let yielded .= expressions[ungroup(expressions, input)];
    if yielded.kind != ExpressionKind.Yield || !yielded.delegated_yield || yielded.left < 0 { return empty; }
    let operand .= expressions[ungroup(expressions, yielded.left)];
    if operand.kind != ExpressionKind.Leaf && (operand.kind != ExpressionKind.Call || operand.construct ||
       expressions[ungroup(expressions, operand.left)].kind != ExpressionKind.Leaf) { return empty; }
    let annotation = iteration_source_annotation(checker, source, checker.declarations, expressions, owner, yielded.left);
    return delegated_return_annotation(checker, source, annotation, owner);
}

// Return the annotation of a member assigned from a typed local inside a delegated generator.
fn delegated_property_annotation(checker: Checker&, source: const u8[:], expressions: const Expression[:],
                                  owner: i64, receiver: i64, key: Token) -> Span {
    let empty = Span { start: 0, end: 0 };
    if key.kind == TokenKind.End { return empty; }
    if checker.delegation_signatures.len == 0 && checker.callback_wrappers.count == 0 &&
       !checker.declarations[owner].generator && checker.arrow_scopes.len == 0 { return empty; }
    var i = ungroup(expressions, receiver);
    for level in 12 {
        let value .= expressions[i];
        if value.kind != ExpressionKind.Leaf { break; }
        var origin = prior_const_initializer(checker, source, expressions, owner, i, value.token.start);
        if origin < 0 { origin = reaching_yield_initializer(checker, source, expressions, owner, i, value.token.start); }
        if origin < 0 { return empty; }
        i = origin;
    }
    let value .= expressions[i];
    if value.kind != ExpressionKind.Yield || !value.delegated_yield || value.left < 0 { return empty; }
    let returned = declared_yield_annotation(checker, source, expressions, owner, i);
    if returned.start < returned.end {
        let first, last = property_annotation(checker, source, checker.declarations, key, returned.start, returned.end);
        return Span { start: first, end: last };
    }
    var operand = ungroup(expressions, value.left);
    for level in 12 {
        let expression .= expressions[operand];
        if expression.kind != ExpressionKind.Leaf { break; }
        let origin = prior_const_initializer(checker, source, expressions, owner, operand, expression.token.start);
        if origin < 0 { return empty; }
        operand = origin;
    }
    let call .= expressions[operand];
    var wrapper = -1;
    var scope = owner;
    if call.kind == ExpressionKind.Call && !call.construct && !call.optional && !call.spread_arguments && call.type_arguments == 0 {
        let callee = ungroup(expressions, call.left);
        if expressions[callee].kind == ExpressionKind.Leaf {
            let found = prior_const_initializer(checker, source, expressions, owner, callee, call.token.start);
            if found >= 0 && expressions[found].kind == ExpressionKind.Arrow {
                let arrow .= expressions[found];
                let returned = forwarded_arrow_result(checker, expressions, arrow);
                if returned < 0 || arrow.async_function || expressions[ungroup(expressions, returned)].kind != ExpressionKind.Call { return empty; }
                let declared = module_const_reference(checker, source, expressions, owner, callee);
                scope = if declared >= 0 { declared } else { owner };
                let signature = arrow_call_signature(checker, source, checker.declarations, expressions, arrow);
                if !signature.known || call.alternate < signature.minimum || (!signature.rest && call.alternate > signature.count) { return empty; }
                wrapper = found;
                operand = returned;
            }
        }
    }
    let entered = open_delegated_callback(checker, expressions, DelegatedValue { owner: scope, callback: wrapper });
    let result = inferred_delegated_value(checker, source, expressions, scope, operand, 16);
    var annotation = empty;
    if result.expression >= 0 && !result.array {
        let object .= expressions[ungroup(expressions, result.expression)];
        if object.kind == ExpressionKind.Object {
            let member = object_literal_property(source, expressions, object.left, object_member_name(source, key));
            if member >= 0 {
                let index = ungroup(expressions, member);
                let scoped = open_delegated_callback(checker, expressions, result);
                if expressions[index].kind == ExpressionKind.Leaf {
                    let local = local_reference(checker, index);
                    if local >= 0 {
                        let declaration .= checker.locals[local];
                        annotation = Span { start: declaration.type_start, end: declaration.type_end };
                        if annotation.start == annotation.end && !declaration.mutable &&
                           declaration.initialization_end <= expressions[index].token.start {
                            annotation = declared_yield_annotation(checker, source, expressions, result.owner, declaration.initializer);
                        }
                    }
                }
                if scoped { checker.arrow_scopes.pop(); }
            }
        }
    }
    if entered { checker.arrow_scopes.pop(); }
    return annotation;
}

fn instance_iterator_key(origin: i64) -> i64 { return -origin - 2; }

fn constructed_delegated_return(checker: Checker&, source: const u8[:], expressions: const Expression[:],
                               owner: i64, call: const Expression&) -> CallbackParameter {
    if call.type_arguments != 0 || call.spread_arguments { return CallbackParameter {}; }
    let origin = class_value_origin(checker, source, expressions, owner, call.left);
    if origin < 0 { return CallbackParameter {}; }
    let shape = get(checker.delegated_return_shapes, instance_iterator_key(origin));
    return if shape != null && shape < checker.published_callback_types.len { checker.published_callback_types[shape] }
           else { CallbackParameter {} };
}

fn yields_never(checker: Checker&, source: const u8[:], owner: i64, index: i64) -> bool {
    let expressions = checker.expressions;
    let value .= expressions[ungroup(expressions, index)];
    if value.kind != ExpressionKind.Yield || !value.delegated_yield || value.left < 0 { return false; }
    let call .= expressions[ungroup(expressions, value.left)];
    if call.kind != ExpressionKind.Call || call.optional || call.spread_arguments || call.type_arguments > 0 {
        return false;
    }
    if call.construct {
        return constructed_delegated_return(checker, source, expressions, owner, call).types == TYPE_NEVER;
    }
    let member .= imported_value_member(checker, source, checker.declarations, expressions, owner, call.left);
    if !member.has_value || member.parameter_start < 0 || member.generic_count != 0 ||
       contains(checker.call_overload_ranges, member.value_origin) || call.alternate < member.minimum_arguments ||
       (!member.rest_parameter && call.alternate > member.parameter_end - member.parameter_start) { return false; }
    let shape = get(checker.delegated_return_shapes, member.value_origin);
    return shape != null && shape < checker.published_callback_types.len && checker.published_callback_types[shape].types == TYPE_NEVER;
}

fn guarded_lookup_return(checker: Checker&, source: const u8[:], owner: i64, branch: const Statement&,
                         container: DelegationContainer) -> Span {
    let empty = Span { start: 0, end: 0 };
    if branch.kind != StatementKind.If || branch.alternate >= 0 || branch.expression < 0 || branch.child < 0 { return empty; }
    let expressions = checker.expressions;
    let condition .= expressions[ungroup(expressions, branch.expression)];
    if condition.kind != ExpressionKind.Binary || !spells(source, condition.token, "!==") ||
       !undefined_guard(checker, source, checker.declarations[owner], expressions, condition.right) { return empty; }
    let local = local_reference(checker, ungroup(expressions, condition.left));
    if local < 0 { return empty; }
    var child = branch.child;
    if checker.statements[child].kind == StatementKind.Block {
        child = checker.statements[child].child;
        if child < 0 || checker.statements[child].next >= 0 { return empty; }
    }
    let ret .= checker.statements[child];
    if ret.kind != StatementKind.Return || ret.expression < 0 { return empty; }
    let index = ungroup(expressions, ret.expression);
    if expressions[index].kind != ExpressionKind.Leaf || local_reference(checker, index) != local { return empty; }
    let init = prior_const_initializer(checker, source, expressions, owner, index, expressions[index].token.start);
    if init < 0 { return empty; }
    let call .= expressions[init];
    if call.kind != ExpressionKind.Call || call.alternate != 1 || call.optional || call.construct || call.spread_arguments { return empty; }
    let method .= expressions[ungroup(expressions, call.left)];
    if method.kind != ExpressionKind.Property || method.optional || !spells(source, method.token, "get") { return empty; }
    let lookup = map_lookup_signature(checker, source, checker.declarations, expressions, owner, method);
    let view = TypeView { owner: owner, syntax: lookup.value };
    if delegation_container_origin(checker, source, view) != container.origin { return empty; }
    return type_argument_view(checker, view, container.parameter).syntax;
}

// Only combine early returns with a final result when every path supplies
// the same named payload. A different or unresolved branch stays unknown.
recursive fn generator_container_result(checker: Checker&, source: const u8[:], owner: i64, arrow: const Expression&,
                                       container: DelegationContainer, remaining: i64) -> DelegatedValue {
    let empty = DelegatedValue { owner: owner };
    if remaining <= 0 || arrow.body < 0 { return empty; }
    var next = checker.statements[arrow.body].child;
    var prior = Span { start: 0, end: 0 };
    while next >= 0 {
        let statement .= checker.statements[next];
        if statement.next < 0 {
            if statement.kind != StatementKind.Return || statement.expression < 0 { return empty; }
            let result = delegated_container_argument(checker, source, checker.expressions, owner,
                                                      statement.expression, container, remaining);
            if prior.start >= prior.end { return result; }
            if result.array || result.annotation.start + 1 != result.annotation.end { return empty; }
            let key = checker.type_members[prior.start].token;
            let target .= checker.type_members[result.annotation.start];
            if target.kind != TypeSyntaxKind.Name || !spells(source, target.token, source[key.start..key.end]) { return empty; }
            return result;
        }
        var returned = -1;
        single_value_return(checker, next, returned, false, source, owner);
        if returned != -1 {
            let early = guarded_lookup_return(checker, source, owner, statement, container);
            if early.start + 1 != early.end || checker.type_members[early.start].kind != TypeSyntaxKind.Name { return empty; }
            if prior.start < prior.end {
                let key = checker.type_members[prior.start].token;
                if !spells(source, checker.type_members[early.start].token, source[key.start..key.end]) { return empty; }
            }
            prior = early;
        }
        next = statement.next;
    }
    return empty;
}

// Follow transformations that preserve the same iterator payload, then
// inspect the value returned from the generator in its own lexical scope.
recursive fn nested_generator_container(checker: Checker&, source: const u8[:], expressions: const Expression[:],
                                        owner: i64, input: i64, container: DelegationContainer,
                                        remaining: i64) -> DelegatedValue {
    let empty = DelegatedValue { owner: owner };
    var operand = ungroup(expressions, input);
    var expected = -1;
    for depth in remaining {
        let call .= expressions[operand];
        if call.kind != ExpressionKind.Call || call.construct || call.optional || call.spread_arguments ||
           call.type_arguments != 0 || call.alternate != 1 { return empty; }
        let member .= imported_value_member(checker, source, checker.declarations, expressions, owner, call.left);
        if !member.has_value { return empty; }
        let slot = call_delegation_signature(checker, source, expressions, call, member);
        if slot < 0 || slot >= checker.delegation_signatures.len { return empty; }
        let signature .= checker.delegation_signatures[slot];
        if signature.input != 0 || signature.array || signature.output_container.origin >= 0 ||
           (expected >= 0 && signature.pipe_origin != expected) { return empty; }
        operand = pipeline_argument(expressions, call, 0);
        if operand < 0 { return empty; }
        if signature.inference != DelegationInference.GeneratorReturn {
            if signature.input_container.origin < 0 || signature.input_container.origin != signature.pipe_origin { return empty; }
            expected = signature.input_container.origin;
            continue;
        }
        let arrow .= expressions[operand];
        if arrow.kind != ExpressionKind.Arrow || !arrow.generator || arrow.async_function ||
           arrow.type_start < arrow.type_end || arrow.generic_start < arrow.generic_end { return empty; }
        for scope in checker.arrow_scopes { if scope.expression == operand { return empty; } }
        open_delegated_callback(checker, expressions, DelegatedValue { owner: owner, callback: operand });
        let result = generator_container_result(checker, source, owner, arrow, container, remaining - depth - 1);
        checker.arrow_scopes.pop();
        return result;
    }
    return empty;
}

fn successful_generator_return(checker: Checker&, source: const u8[:], owner: i64, arrow: const Expression&) -> i64 {
    if arrow.body < 0 || checker.delegated_return_shapes.count == 0 { return -1; }
    let body .= checker.statements[arrow.body];
    if body.kind != StatementKind.Block || body.child < 0 { return -1; }
    var last = body.child;
    while checker.statements[last].next >= 0 { last = checker.statements[last].next; }
    if checker.statements[last].kind != StatementKind.Return { return -1; }
    var result = -1;
    single_value_return(checker, arrow.body, result, false, source, owner);
    return result;
}

fn record_delegated_property(program: Program&, source: const u8[:], expressions: const Expression[:], expression: const Expression&) {
    if !expression.delegated_yield || expression.left < 0 { return; }
    let key = member_key(expressions, ungroup(expressions, expression.left), true);
    if key.kind != TokenKind.End { insert(program.delegated_value_names, table_hash(object_member_name(source, key)), true); }
}

// Look up the selected field while the returning generator's locals are
// in scope. Its value may itself come from an imported iterator method.
recursive fn yielded_object_field(checker: Checker&, source: const u8[:], expressions: const Expression[:],
                                  owner: i64, input: i64, name: const u8[:], limit: i64) -> CallbackParameter {
    let empty = CallbackParameter {};
    if name.len == 0 || checker.callback_wrappers.count == 0 { return empty; }
    var index = ungroup(expressions, input);
    if expressions[index].kind == ExpressionKind.Leaf {
        index = prior_const_initializer(checker, source, expressions, owner, index, limit);
        if index < 0 { return empty; }
    }
    let value .= expressions[index];
    if value.kind != ExpressionKind.Yield || !value.delegated_yield || value.left < 0 { return empty; }
    let result = inferred_delegated_value(checker, source, expressions, owner, value.left, 16);
    if result.expression < 0 || result.array || result.callback < 0 { return empty; }
    let object .= expressions[ungroup(expressions, result.expression)];
    if object.kind != ExpressionKind.Object || object.object_spread { return empty; }
    let field = object_literal_property(source, expressions, object.left, name);
    if field < 0 { return empty; }
    for &scope in checker.arrow_scopes {
        if scope.expression == result.callback { return empty; }
    }
    let scoped = open_delegated_callback(checker, expressions, result);
    let payload = declared_generator_payload(checker, source, expressions, result.owner, ungroup(expressions, field));
    if scoped { checker.arrow_scopes.pop(); }
    return payload;
}

recursive fn yielded_object_properties(checker: Checker&, source: const u8[:], expressions: const Expression[:],
                                      owner: i64, operand: i64, selected: const u8[:]) -> CallbackParameter {
    var result = imported_delegated_return(checker, source, expressions, owner, operand, selected);
    if result.properties.start < result.properties.end || result.array || result.types != TYPE_UNKNOWN { return result; }
    let target .= expressions[ungroup(expressions, operand)];
    // Methods on a locally declared interface can return an iterator whose
    // payload is an indexed type from a different file.
    let method = target.kind == ExpressionKind.Call && !target.construct && !target.optional &&
                 !target.spread_arguments && target.type_arguments == 0 &&
                 expressions[ungroup(expressions, target.left)].kind == ExpressionKind.Property;
    if target.kind == ExpressionKind.Leaf || target.kind == ExpressionKind.TypeAssertion || method {
        let start, end, _ = expression_annotation(checker, source, checker.declarations, expressions, owner, operand);
        let view = delegated_return_view(checker, source, Span { start: start, end: end }, owner);
        if !view.array {
            let indexed = imported_indexed_binding(checker, source, view.syntax);
            if indexed.properties.start < indexed.properties.end || indexed.array || indexed.types != TYPE_UNKNOWN {
                return indexed;
            }
            result.properties = imported_type_reference(checker, source, view.syntax, true).properties;
        }
    }
    if target.kind == ExpressionKind.Call && !target.construct && !target.optional && !target.spread_arguments &&
       result.properties.start >= result.properties.end {
        let callee = ungroup(expressions, target.left);
        if expressions[callee].kind != ExpressionKind.Leaf {
            if expressions[callee].kind != ExpressionKind.Property { return result; }
            let member .= imported_value_member(checker, source, checker.declarations, expressions, owner, callee);
            if !member.has_value || call_delegation_signature(checker, source, expressions, target, member) < 0 { return result; }
        }
        let inferred = inferred_delegated_value(checker, source, expressions, owner, operand, 20);
        if !inferred.array && inferred.annotation.start < inferred.annotation.end {
            result.properties = imported_type_reference(checker, source, inferred.annotation, true).properties;
            if result.properties.start >= result.properties.end && checker.local_query_properties_ready {
                let resolved = contextual_type_span(checker, source, inferred.annotation.start, inferred.annotation.end);
                result.properties = imported_type_reference(checker, source, resolved, true).properties;
            }
        }
    }
    return result;
}

fn generator_call_argument(expressions: const Expression[:], call: const Expression&, include_callbacks: bool = false) -> bool {
    var item = call.right;
    while item >= 0 {
        let argument .= expressions[ungroup(expressions, expressions[item].left)];
        if argument.kind == ExpressionKind.Arrow && (argument.generator || include_callbacks) && !argument.async_function { return true; }
        item = expressions[item].right;
    }
    return false;
}

fn promised_callback_payload(checker: Checker&, source: const u8[:], expressions: const Expression[:],
                            owner: i64, index: i64) -> CallbackParameter {
    let empty = CallbackParameter {};
    let call .= expressions[index];
    if call.kind != ExpressionKind.Call || call.construct || call.optional || call.spread_arguments { return empty; }
    let callee .= expressions[ungroup(expressions, call.left)];
    if callee.kind == ExpressionKind.Property && call.alternate == 1 && call.type_arguments == 0 &&
       spells(source, callee.token, "resolve") &&
       standard_static_receiver(checker, source, checker.declarations, expressions, owner, callee.left, "Promise") {
        let known, types = array_callback_receiver(checker, source, checker.declarations, expressions, owner, expressions[call.right].left);
        return CallbackParameter { array: known, array_element: types };
    }
    let member .= imported_value_member(checker, source, checker.declarations, expressions, owner, call.left);
    let shape = if member.ambient_overloads.start >= 0 {
        ambient_promised_array(checker, source, expressions, call, member.ambient_overloads)
    } else if member.awaited_array && member.array_return { member.array_shape } else { InferenceShape {} };
    if shape.kind == InferenceShapeKind.Unknown { return empty; }
    let promise = declared_value_type(checker, source, owner, index, 12);
    let array = declared_wrapper_argument(checker, promise, "Promise");
    return CallbackParameter { declared_payload: remember_declared_type(checker, array),
                               array: true, array_element: shape.types };
}

// For a method taking (service: S) => Job<A, E> and returning Job<A, ...>,
// project the same iterator result from both signatures before following the callback.
recursive fn delegated_method_callback(checker: Checker&, source: const u8[:], expressions: const Expression[:],
                                       owner: i64, call: const Expression&, callback: i64, remaining: i64) -> CallbackParameter {
    let empty = CallbackParameter {};
    let arrow .= expressions[callback];
    let returned = forwarded_arrow_result(checker, expressions, arrow);
    if returned < 0 || arrow.async_function || expressions[ungroup(expressions, returned)].kind != ExpressionKind.Call { return empty; }
    for scope in checker.arrow_scopes { if scope.expression == callback { return empty; } }
    let callee = ungroup(expressions, call.left);
    let key = member_key(expressions, callee, true);
    if key.kind == TokenKind.End { return empty; }
    var receiver = imported_declared_value(checker, source, owner, expressions[callee].left, false);
    if receiver.file < 0 { receiver = declared_value_type(checker, source, owner, expressions[callee].left, 12); }
    let member = declared_member(checker, receiver, object_member_name(source, key), 1, 12);
    let method, signature = declared_callable_type(checker, member.annotation, 1);
    if method.file < 0 || signature.generic_count == 0 || signature.parameters.start >= signature.parameters.end { return empty; }
    let nodes = declared_type_members(checker, method.file);
    let first = signature.parameters.start;
    if nodes[first].rest || nodes[first].end != signature.parameters.end { return empty; }
    let input = declared_type_slice(method, first + 1, nodes[first].end);
    let fn_type, fn_signature = declared_callable_type(checker, input);
    if fn_type.file != method.file || fn_signature.generic_count != 0 { return empty; }
    let output = declared_type_slice(method, signature.returns.start, signature.returns.end);
    let inner = declared_type_slice(fn_type, fn_signature.returns.start, fn_signature.returns.end);
    let carrier, _ = declared_generic_reference(checker, output);
    let nested, _ = declared_generic_reference(checker, inner);
    if carrier < 0 || nested != carrier { return empty; }
    let text = declared_type_source(checker, method.file);
    let generic = type_parameter_index(text, nodes, signature.generics, declared_iterator_payload(checker, output).syntax);
    if generic < 0 || generic != type_parameter_index(text, nodes, signature.generics, declared_iterator_payload(checker, inner).syntax) {
        return empty;
    }
    let context = contextual_declared_callback(checker, input);
    if context.start < 0 { return empty; }
    checker.arrow_scopes.push(ArrowScope {
        owner: owner, expression: callback, immediately_called: false, first_parameter: arrow.right,
        contextual_types: ContextualTypeArguments { declared_callback: true }, imported_context: context,
    });
    checker.declared_context_scopes += 1;
    var result = imported_delegated_return(checker, source, expressions, owner, returned, "", remaining - 1);
    if result.pipe_origin < 0 {
        let actual = declared_value_type(checker, source, owner, returned, 12);
        let origin, _ = declared_generic_reference(checker, actual);
        if origin == carrier {
            let payload = declared_iterator_payload(checker, actual);
            let element = declared_array_annotation(checker, payload);
            result = CallbackParameter { declared_payload: remember_declared_type(checker, payload), pipe_origin: carrier as i32,
                array: element.file >= 0, types: declared_primitive_type(checker, payload),
                array_element: declared_primitive_type(checker, element) };
        }
    }
    checker.declared_context_scopes -= 1;
    checker.arrow_scopes.pop();
    return if result.pipe_origin == carrier { result } else { empty };
}

recursive fn delegated_callback_payload(checker: Checker&, source: const u8[:], expressions: const Expression[:], owner: i64,
                                    call: const Expression&, member: const ModuleExport&, remaining: i64) -> CallbackParameter {
    let empty = CallbackParameter {};
    let slot = call_delegation_signature(checker, source, expressions, call, member);
    if slot < 0 || slot >= checker.delegation_signatures.len { return empty; }
    let signature .= checker.delegation_signatures[slot];
    let promised = signature.inference == DelegationInference.PromiseReturn;
    if (!promised && signature.inference != DelegationInference.GeneratorReturn) || signature.array || signature.input_container.origin >= 0 ||
       signature.output_container.origin >= 0 || signature.input < 0 || signature.input >= call.alternate { return empty; }
    let input = pipeline_argument(expressions, call, signature.input);
    let arrow .= expressions[input];
    if arrow.kind != ExpressionKind.Arrow || arrow.generator == promised || arrow.async_function ||
       arrow.type_start < arrow.type_end || arrow.generic_start < arrow.generic_end { return empty; }
    for scope in checker.arrow_scopes { if scope.expression == input { return empty; } }
    var terminal = forwarded_arrow_result(checker, expressions, arrow, !promised);
    if terminal < 0 && !promised { terminal = successful_generator_return(checker, source, owner, arrow); }
    if terminal < 0 { return empty; }
    let index = ungroup(expressions, terminal);
    let returned .= expressions[index];
    open_delegated_callback(checker, expressions, DelegatedValue { owner: owner, callback: input });
    var result = if promised {
        promised_callback_payload(checker, source, expressions, owner, index)
    } else if returned.kind == ExpressionKind.Yield && returned.delegated_yield && returned.left >= 0 {
        wrapping_operand(checker, source, expressions, owner, returned.left, remaining - 1).payload
    } else {
        declared_generator_payload(checker, source, expressions, owner, index)
    };
    checker.arrow_scopes.pop();
    if result.types == TYPE_UNKNOWN && !result.array && result.properties.start == result.properties.end { return empty; }
    result.pipe_origin = signature.pipe_origin;
    return result;
}

// An array alias may preserve non-emptiness with a conditional tuple branch.
// In either case the contextual element must be the same type parameter.
fn collected_element(checker: Checker&, input: DeclaredType) -> DeclaredType {
    let view = resolve_declared_type(checker, input);
    if view.file < 0 || view.syntax.start >= view.syntax.end { return DeclaredType {}; }
    let nodes = declared_type_members(checker, view.file);
    let at = nodes[view.syntax.start].end;
    if at > view.syntax.start && at < view.syntax.end && nodes[at].kind == TypeSyntaxKind.Conditional {
        let test .= nodes[at];
        let yes = declared_type_slice(view, test.base_end, test.arguments);
        let no = declared_type_slice(view, test.arguments, test.end);
        let left = resolve_declared_type(checker, declared_array_annotation(checker, yes));
        let right = resolve_declared_type(checker, declared_array_annotation(checker, no));
        if left.file == right.file && left.syntax == right.syntax { return left; }
        return DeclaredType {};
    }
    return resolve_declared_type(checker, declared_array_annotation(checker, view));
}

// Match (items, mapper, options?) => Carrier<Flag extends false ? Rows<B> : void>
// where mapper returns Carrier<B> and the optional flag defaults to false.
fn publish_conditional_collection(program: Program&, checker: Checker&, source: const u8[:], owner: i64,
                                   signature: const CallableAnnotation&, returns: TypeView, result: TypeView,
                                   bindings: TypeViewBinding[>..<]&) -> i32 {
    let nodes = checker.type_members;
    let start = result.syntax.start;
    if start + 5 > result.syntax.end || nodes[start + 1].kind != TypeSyntaxKind.Conditional { return -1; }
    let condition .= nodes[start + 1];
    if condition.base_end != start + 3 || !spells(source, nodes[start + 2].token, "false") ||
       condition.arguments + 1 != result.syntax.end || !spells(source, nodes[condition.arguments].token, "void") { return -1; }
    let flag = type_parameter_index(source, nodes, signature.generics, Span { start: start, end: start + 1 });
    if flag < 0 { return -1; }
    var generic = signature.generics.start;
    for skip in flag { generic = nodes[generic].end; }
    if nodes[generic].base_end + 1 != nodes[generic].end || !spells(source, nodes[nodes[generic].base_end].token, "false") { return -1; }
    let minimum, maximum = factory_call_arity(nodes, source, signature.parameters);
    if minimum != 2 || maximum != 3 { return -1; }
    let mapper = nodes[signature.parameters.start].end;
    let options = nodes[mapper].end;
    if options + 1 >= signature.parameters.end || nodes[options + 1].kind != TypeSyntaxKind.Object ||
       nodes[mapper + 1].kind != TypeSyntaxKind.Function { return -1; }
    let callback = callable_annotation(checker, source, mapper + 1, options);
    if callback.generic_count != 0 || callback.returns.start >= callback.returns.end { return -1; }
    let element = collected_element(checker, DeclaredType { file: checker.file_id,
        syntax: Span { start: condition.base_end, end: condition.arguments }, owner: checker.declaration_base + owner });
    if element.file != checker.file_id { return -1; }
    let payload = type_parameter_index(source, nodes, signature.generics, element.syntax);
    if payload < 0 || payload == flag { return -1; }
    let returned = type_view_slice(returns, callback.returns.start, callback.returns.end);
    let container, _ = delegation_container_parameter(checker, source, returned, bindings, payload as i32);
    if container.origin < 0 || container.origin != delegation_container_origin(checker, source, returns) ||
       type_argument_view(checker, returns, container.parameter).syntax != result.syntax { return -1; }
    var field = options + 2;
    while field < nodes[options + 1].base_end {
        let property .= nodes[field];
        if property.kind != TypeSyntaxKind.ObjectProperty || property.end <= field { return -1; }
        if property.optional && field + 1 < property.end &&
           spells(source, nodes[field + 1].token, source[nodes[generic].token.start..nodes[generic].token.end]) &&
           (field + 2 == property.end || (field + 3 == property.end && spells(source, nodes[field + 2].token, "undefined"))) {
            let offset = checker.parsed_files[checker.file_id].source.start;
            let slot = program.delegation_signatures.len as i32;
            program.delegation_signatures.push(GenericDelegation {
                discard_option: Span { start: offset + property.token.start, end: offset + property.token.end },
                parameter: payload as i32, input: 1, array: true, minimum_arguments: minimum, maximum_arguments: maximum,
                generic_count: signature.generic_count as i32, input_container: container,
            });
            return slot;
        }
        field = property.end;
    }
    return -1;
}

recursive fn inferred_collection(checker: Checker&, source: const u8[:], expressions: const Expression[:], owner: i64,
                                 call: const Expression&, signature: GenericDelegation, remaining: i64) -> DelegatedValue {
    let empty = DelegatedValue { owner: owner };
    if call.type_arguments != 0 || call.alternate < 2 || call.alternate > 3 { return empty; }
    if call.alternate == 3 {
        let options .= expressions[pipeline_argument(expressions, call, 2)];
        if options.kind != ExpressionKind.Object { return empty; }
        let key = checker.published_sources[signature.discard_option.start..signature.discard_option.end];
        var field = options.left;
        var discard = false;
        while field >= 0 {
            let entry .= expressions[field];
            if entry.alternate >= 0 || spells(source, entry.token, "...") { return empty; }
            if object_member_name(source, entry.token) == key {
                if entry.left < 0 { return empty; }
                let flag .= expressions[ungroup(expressions, entry.left)];
                discard = spells(source, flag.token, "true");
                if flag.kind != ExpressionKind.Leaf || (!discard && !spells(source, flag.token, "false")) { return empty; }
            }
            field = entry.right;
        }
        if discard { return DelegatedValue { owner: owner, discarded: true }; }
    }
    var result = DelegatedValue { owner: owner, array: true };
    let mapper = pipeline_argument(expressions, call, 1);
    let arrow .= expressions[mapper];
    var annotation = Span { start: arrow.type_start, end: arrow.type_end };
    if arrow.kind == ExpressionKind.Leaf {
        let target = module_value_reference(checker, source, expressions, owner, mapper);
        if target < 0 { return result; }
        let declaration .= checker.declarations[target];
        if !declaration.function_declaration || declaration.generic_count > 0 { return result; }
        annotation = Span { start: declaration.type_start, end: declaration.type_end };
    } else if arrow.kind != ExpressionKind.Arrow || arrow.generator || arrow.async_function { return result; }
    let returned = forwarded_arrow_result(checker, expressions, arrow);
    if returned >= 0 {
        result.callback = mapper;
        open_delegated_callback(checker, expressions, result);
        annotation = iteration_source_annotation(checker, source, checker.declarations, expressions, owner, returned);
        if annotation.start == annotation.end {
            let nested = inferred_delegated_value(checker, source, expressions, owner, returned, remaining - 1);
            if !nested.array {
                result.expression = nested.expression;
                result.annotation = nested.annotation;
                if nested.callback >= 0 { result.callback = nested.callback; }
            }
        }
        checker.arrow_scopes.pop();
        if result.expression >= 0 && result.callback == mapper && arrow.right >= 0 &&
           expressions[arrow.right].binding < 0 && expressions[arrow.right].type_start == expressions[arrow.right].type_end {
            let parameter = expressions[arrow.right].token;
            if callback_returned_element(source, expressions, result.expression, source[parameter.start..parameter.end], false) >= 0 {
                result.expression = -1;
                result.annotation = array_callback_element_annotation(checker, source, checker.declarations, expressions, owner,
                                                                        pipeline_argument(expressions, call, 0));
            }
        }
    }
    if annotation.start < annotation.end {
        let value = delegated_container_type_argument(checker, source, owner, annotation, signature.input_container);
        if !value.array { result.annotation = value.syntax; }
    }
    return result;
}

recursive fn declared_generator_payload(checker: Checker&, source: const u8[:], expressions: const Expression[:],
                              owner: i64, index: i64) -> CallbackParameter {
    let value .= expressions[index];
    var annotation = Span { start: 0, end: 0 };
    if value.kind == ExpressionKind.TypeAssertion {
        annotation = Span { start: value.type_start, end: value.type_end };
    } else if value.kind == ExpressionKind.Leaf {
        let local = local_reference(checker, index);
        if local >= 0 {
            let declaration .= checker.locals[local];
            if declaration.binding_source < 0 {
                annotation = Span { start: declaration.type_start, end: declaration.type_end };
            }
        }
    } else if value.kind == ExpressionKind.Call && !value.construct && !value.optional &&
              !value.spread_arguments && value.type_arguments == 0 {
        let target .= imported_value_member(checker, source, checker.declarations, expressions, owner, value.left);
        if target.has_value && target.parameter_start >= 0 && target.generic_count == 0 && !target.generator &&
           !target.async_function && !target.awaited_object && !contains(checker.call_overload_ranges, target.value_origin) &&
           value.alternate >= target.minimum_arguments &&
           (target.rest_parameter || value.alternate <= target.parameter_end - target.parameter_start) {
            return CallbackParameter { properties: target.object_properties };
        }
    }
    var shape = CallbackParameter {};
    if annotation.start < annotation.end { set_callback_annotation(checker, source, annotation, shape); }
    else if value.kind == ExpressionKind.NonNullAssertion || value.kind == ExpressionKind.Property ||
            value.kind == ExpressionKind.Element || value.kind == ExpressionKind.Call ||
            (value.kind == ExpressionKind.Leaf && local_reference(checker, index) >= 0) {
        // The generator scope is still active, so a returned local can be
        // resolved through its initializer, including a lookup on a yielded map.
        shape = imported_expression_property(checker, source, checker.declarations, expressions, owner, index);
    }
    return shape;
}

struct PendingValueDelegate {
    payload: TypeView,
    key: CallArgumentKey,
    carrier: i32,
    slot: i32,
}

fn defer_value_delegate(program: Program&, checker: Checker&, source: const u8[:], owner: i64, span: Span) -> i32 {
    let key = CallArgumentKey { start: span.start, owner: owner, generics: Span { start: checker.generic_start, end: checker.generic_end } };
    let saved = get(checker.value_delegate_slots, key);
    if saved != null { return saved; }
    let returned = delegated_return_view(checker, source, span, owner);
    if returned.syntax.start >= returned.syntax.end { insert(checker.value_delegate_slots, key, -1 as i32); return -1; }
    let slot = program.value_delegate_types.len as i32;
    program.value_delegate_types.push(CallbackParameter {});
    checker.pending_value_delegates.push(PendingValueDelegate { payload: returned, key: key,
        carrier: published_pipe_carrier(checker, source, span, owner), slot: slot });
    insert(checker.value_delegate_slots, key, slot);
    return slot;
}

fn publish_value_delegates(program: Program&, checker: Checker&, source: const u8[:], offset: i64) {
    let owner = checker.type_owner;
    let generics = Span { start: checker.generic_start, end: checker.generic_end };
    var active: i64[>..<] = [];
    var properties: BindingProperty[>..<] = [];
    while checker.published_value_delegates < checker.pending_value_delegates.len {
        let entry = checker.pending_value_delegates[checker.published_value_delegates];
        checker.published_value_delegates += 1;
        checker.type_owner = entry.key.owner;
        checker.generic_start = entry.key.generics.start;
        checker.generic_end = entry.key.generics.end;
        var value = publish_delegated_payload(program, checker, source, checker.declarations, offset, entry.payload, active, properties);
        value.pipe_origin = entry.carrier;
        program.value_delegate_types[entry.slot] = value;
    }
    checker.type_owner = owner;
    checker.generic_start = generics.start;
    checker.generic_end = generics.end;
    checker.value_delegate_types = program.value_delegate_types[..];
}

struct GeneratorCallback {
    container: DelegationContainer,
    parameters: Span,
}

fn publish_generator_callback(program: Program&, checker: Checker&, source: const u8[:], owner: i64,
                              arrow: const Expression&, container: DelegationContainer) {
    let origin = checker.declaration_base + owner;
    if arrow.generic_start != arrow.generic_end || contains(program.generator_callbacks, origin) { return; }
    let expressions = checker.expressions;
    var index = runtime_arrow_parameters(source, expressions, arrow.right);
    var parameters: CallbackParameter[>..<] = [];
    var active: i64[>..<] = [];
    var fields: BindingProperty[>..<] = [];
    let offset = checker.parsed_files[checker.file_id].source.start;
    while index >= 0 {
        let param .= expressions[index];
        if param.left >= param.alternate || param.rest { return; }
        let span = Span { start: param.left, end: param.alternate };
        var binding = publish_binding_parameter(program, checker, source, checker.declarations, offset, span, active, fields);
        if param.optional && binding.types != TYPE_UNKNOWN { binding.types |= TYPE_UNDEFINED; }
        parameters.push(binding);
        index = param.right;
    }
    let first = program.callback_types.len;
    program.callback_types.append(parameters);
    insert(program.generator_callbacks, origin, GeneratorCallback { container: container,
        parameters: Span { start: first, end: program.callback_types.len } });
}

// For a conditional alias of typeof value, require it to select the same type
// argument as the generator's return in the actual container declaration.
fn projected_generator_callback(program: Program&, checker: Checker&, source: const u8[:], annotation: Span) -> Span {
    let empty = Span { start: -1, end: -1 };
    if program.generator_callbacks.count == 0 || annotation.start >= annotation.end ||
       checker.type_members[annotation.start].arguments != 1 { return empty; }
    let argument = type_argument_view(checker, TypeView { syntax: annotation, owner: checker.type_owner }, 0).syntax;
    if argument.start >= argument.end || checker.type_members[argument.start].kind != TypeSyntaxKind.Query { return empty; }
    let member .= imported_type_query_member(checker, source, argument.start, argument.end);
    var origin = if member.has_value { member.value_origin } else { -1 };
    if !member.has_value && argument.end == argument.start + 1 {
        let token = checker.type_members[argument.start].token;
        let local = get(checker.symbols, source[token.start..token.end]);
        if local != null { origin = checker.declaration_base + local; }
    }
    let callback = get(program.generator_callbacks, origin);
    if callback == null { return empty; }
    let alias, _ = declared_generic_reference(checker, DeclaredType { file: checker.file_id, syntax: annotation });
    let file = declaration_source_index(checker, alias);
    if file < 0 { return empty; }
    let decl .= checker.all_declarations[alias];
    let nodes = declared_type_members(checker, file);
    let text = declared_type_source(checker, file);
    let first = decl.type_start;
    if decl.generic_count != 1 || first + 2 >= decl.type_end || nodes[first].end != first + 1 ||
       !spells(text, nodes[first].token, object_member_name(text, nodes[decl.generic_start].token)) { return empty; }
    let condition .= nodes[first + 1];
    if condition.kind != TypeSyntaxKind.Conditional || condition.end != decl.type_end ||
       condition.arguments != condition.base_end + 1 || condition.arguments + 1 != condition.end ||
       !spells(text, nodes[condition.arguments].token, "never") { return empty; }
    let pattern = DeclaredType { file: file, syntax: Span { start: first + 2, end: condition.base_end } };
    let container, start = declared_generic_reference(checker, pattern);
    if container != callback.container.origin || start < 0 { return empty; }
    var at = start;
    var selected = -1;
    for i in nodes[first + 2].arguments {
        if at + 1 >= condition.base_end || nodes[at].kind != TypeSyntaxKind.Infer || nodes[at].argument_end != at + 2 { return empty; }
        if spells(text, nodes[at + 1].token, object_member_name(text, nodes[condition.base_end].token)) {
            if selected >= 0 { return empty; }
            selected = i;
        }
        at += 2;
    }
    return if selected == callback.container.parameter { callback.parameters } else { empty };
}

fn generator_method_payload(program: Program&, checker: Checker&, source: const u8[:], offset: i64,
                            result: TypeView) -> CallbackParameter {
    var active: i64[>..<] = [];
    var scratch: BindingProperty[>..<] = [];
    let resolved = contextual_type_span(checker, source, result.syntax.start, result.syntax.end);
    let previous = checker.type_owner;
    publish_inline_query(program, checker, source, offset, result.owner, resolved.start, resolved.end, scratch);
    checker.type_owner = previous;
    return publish_delegated_payload(program, checker, source, checker.declarations, offset, result, active, scratch);
}

fn publish_generator_method(program: Program&, checker: Checker&, source: const u8[:], owner: i64,
                            value: i64, offset: i64) -> i32 {
    let expressions = checker.expressions;
    let init = prior_const_initializer(checker, source, expressions, owner, value, expressions[value].token.start);
    if init < 0 { return -1; }
    var callback = init;
    let wrapped .= expressions[init];
    if wrapped.kind == ExpressionKind.Call {
        if !forwards_contextual_callback(checker, source, expressions, owner, wrapped, true) { return -1; }
        callback = ungroup(expressions, expressions[wrapped.right].left);
    }
    let arrow .= expressions[callback];
    if arrow.kind != ExpressionKind.Arrow || arrow.async_function || arrow.generic_start != arrow.generic_end ||
       (callback != init && !arrow.generator) { return -1; }
    let signature = arrow_call_signature(checker, source, checker.declarations, expressions, arrow);
    if !signature.known { return -1; }
    var payload = CallbackParameter {};
    if arrow.type_start < arrow.type_end {
        let span = Span { start: arrow.type_start, end: arrow.type_end };
        let result = delegated_return_view(checker, source, span, owner);
        if result.syntax.start >= result.syntax.end { return -1; }
        payload = generator_method_payload(program, checker, source, offset, result);
        payload.pipe_origin = published_pipe_carrier(checker, source, span, owner);
    } else if arrow.generator {
        var returned = forwarded_arrow_result(checker, expressions, arrow, true);
        if returned < 0 { returned = successful_generator_return(checker, source, owner, arrow); }
        if returned < 0 { return -1; }
        let terminal .= expressions[ungroup(expressions, returned)];
        open_delegated_callback(checker, expressions, DelegatedValue { owner: owner, callback: callback });
        if terminal.kind == ExpressionKind.Yield && terminal.delegated_yield && terminal.left >= 0 {
            let inferred = inferred_delegated_value(checker, source, expressions, owner, terminal.left, 16);
            if inferred.annotation.start < inferred.annotation.end {
                let result = TypeView { syntax: inferred.annotation, owner: inferred.owner, array: inferred.array };
                payload = generator_method_payload(program, checker, source, offset, result);
            } else {
                payload = wrapping_operand(checker, source, expressions, owner, terminal.left, 16).payload;
            }
        } else if terminal.kind == ExpressionKind.Object {
            var shape = ModuleExport {};
            publish_inferred_object_properties(program, checker, checker.file_id, source, owner, returned, shape);
            payload.properties = shape.object_properties;
        }
        checker.arrow_scopes.pop();
    }
    if payload.types == TYPE_UNKNOWN && !payload.array && payload.properties.start >= payload.properties.end { return -1; }
    let id = program.delegated_calls.len as i32;
    program.delegated_calls.push(DelegatedCall { result: payload, minimum: signature.minimum as i32,
        maximum: if signature.rest { -1 } else { signature.count as i32 } });
    return id;
}

fn publish_generator_object(program: Program&, checker: Checker&, source: const u8[:], owner: i64,
                            callback: i64, offset: i64) -> Span {
    let empty = Span { start: 0, end: 0 };
    let expressions = checker.expressions;
    let arrow .= expressions[callback];
    var result = forwarded_arrow_result(checker, expressions, arrow, true);
    if result < 0 { result = successful_generator_return(checker, source, owner, arrow); }
    if result < 0 { return empty; }
    var object = ungroup(expressions, result);
    while expressions[object].kind == ExpressionKind.Satisfies || expressions[object].kind == ExpressionKind.ConstAssertion {
        object = ungroup(expressions, expressions[object].left);
    }
    if expressions[object].kind != ExpressionKind.Object { return empty; }
    var fields: BindingProperty[>..<] = [];
    var active: i64[>..<] = [];
    var scratch: BindingProperty[>..<] = [];
    var index = expressions[object].left;
    while index >= 0 {
        let field .= expressions[index];
        index = field.right;
        let name = object_member_name(source, field.token);
        if field.alternate >= 0 || field.left < 0 || name == "..." || name == "__proto__" ||
           object_literal_property(source, expressions, expressions[object].left, name) != field.left { continue; }
        let value = ungroup(expressions, field.left);
        if expressions[value].kind != ExpressionKind.Leaf { continue; }
        open_delegated_callback(checker, expressions, DelegatedValue { owner: owner, callback: callback });
        let first, last, _ = expression_annotation(checker, source, checker.declarations, expressions, owner, value);
        let method = if first >= last { publish_generator_method(program, checker, source, owner, value, offset) } else { -1 };
        checker.arrow_scopes.pop();
        if method >= 0 {
            fields.push(BindingProperty { name: projected_member_span(offset, field.token),
                parameter: CallbackParameter { call_delegate: method } });
            continue;
        }
        if first >= last { continue; }
        var span = Span { start: first, end: last };
        let head .= checker.type_members[first];
        if head.end == last && head.base_end < last && !head.keyof {
            let selected, optional = local_indexed_type(checker, source, checker.declarations, first, last);
            if optional { continue; }
            if selected.start < selected.end { span = selected; }
        }
        var parameter = publish_binding_parameter(program, checker, source, checker.declarations, offset, span, active, scratch, name);
        if parameter.value_delegate < 0 {
            parameter.value_delegate = defer_value_delegate(program, checker, source, owner, span);
        }
        if parameter.value_delegate >= 0 {
            insert(program.delegated_value_names, table_hash(name), true);
        }
        if parameter != (CallbackParameter {}) {
            fields.push(BindingProperty { name: projected_member_span(offset, field.token), parameter: parameter });
        }
    }
    let start = program.binding_properties.len;
    program.binding_properties.append(fields);
    return Span { start: start, end: program.binding_properties.len };
}

// Result type of a callback supplies the delegated return of a generic factory.
// Both application arities matter for a factory that returns another function.
struct IteratorCallbackFactory {
    argument: i32,
    array: bool,
    minimum: i32,
    maximum: i32,
    inner_minimum: i32,
    inner_maximum: i32,
}

fn publish_iterator_callback_factory(program: Program&, checker: Checker&, source: const u8[:], owner: i64,
                                     signature: const CallableAnnotation&, declared: bool, payload: TypeView,
                                     bindings: TypeViewBinding[>..<]&, inner_minimum: i32, inner_maximum: i32) {
    var first = signature.parameters.start;
    var argument: i32 = -1;
    var minimum: i32 = 0;
    var count: i32 = 0;
    let generic = bindings[payload.generic].name;
    let environment = Span { start: 0, end: signature.generic_count };
    while first < signature.parameters.end {
        var annotation = Span { start: 0, end: 0 };
        var optional = false;
        var token = generic;
        if declared {
            let item .= checker.parameters[first];
            if item.rest { return; }
            token = item.name;
            optional = item.optional || item.default_value >= 0;
            annotation = Span { start: item.type_start, end: item.type_end };
            first += 1;
        } else {
            let item .= checker.type_members[first];
            if item.rest { return; }
            token = item.token;
            optional = item.optional;
            annotation = Span { start: first + 1, end: item.end };
            first = item.end;
        }
        if spells(source, token, "this") { continue; }
        if type_parameter_uses(checker, source, annotation, generic) > 0 {
            if argument >= 0 || annotation.start >= annotation.end || checker.type_members[annotation.start].kind != TypeSyntaxKind.Function { return; }
            let callback = callable_annotation(checker, source, annotation.start, annotation.end);
            if callback.generic_count != 0 || callback.returns.start >= callback.returns.end ||
               type_parameter_uses(checker, source, callback.parameters, generic) > 0 { return; }
            let inner = project_iterator_return(checker, source, TypeView {
                syntax: callback.returns, owner: owner, bindings: environment }, bindings, false, 20);
            if inner.generic != payload.generic || inner.array { return; }
            argument = count;
        }
        count += 1;
        if !optional { minimum = count; }
    }
    if argument >= 0 {
        insert(program.iterator_callback_factories, checker.declaration_base + owner, IteratorCallbackFactory {
            argument: argument, array: payload.array, minimum: minimum, maximum: count,
            inner_minimum: inner_minimum, inner_maximum: inner_maximum });
    }
}

fn callable_value_origin(checker: Checker&, source: const u8[:], expressions: const Expression[:], owner: i64, index: i64) -> i64 {
    let member .= imported_value_member(checker, source, checker.declarations, expressions, owner, index);
    if member.has_value { return if member.parameter_start >= 0 && member.generic_count == 0 { member.value_origin } else { -1 }; }
    let symbol = module_value_reference(checker, source, expressions, owner, index);
    return if symbol >= 0 { checker.declaration_base + symbol } else { -1 };
}

fn iterator_callback_result(checker: Checker&, source: const u8[:], expressions: const Expression[:],
                            owner: i64, call: const Expression&) -> CallbackParameter {
    let callee .= expressions[ungroup(expressions, call.left)];
    if callee.kind == ExpressionKind.Call { return applied_iterator_callback(checker, source, expressions, owner, callee, call.alternate); }
    return applied_iterator_callback(checker, source, expressions, owner, call, -1);
}

fn applied_iterator_callback(checker: Checker&, source: const u8[:], expressions: const Expression[:],
                             owner: i64, applied: const Expression&, outer_arguments: i64) -> CallbackParameter {
    let empty = CallbackParameter {};
    let curried = outer_arguments >= 0;
    if applied.optional || applied.construct || applied.spread_arguments || applied.type_arguments > 0 { return empty; }
    let member .= imported_value_member(checker, source, checker.declarations, expressions, owner, applied.left);
    var origin = member.value_origin;
    if !member.has_value {
        let local = module_value_reference(checker, source, expressions, owner, applied.left);
        if local < 0 { return empty; }
        origin = checker.declaration_base + local;
    }
    let recipe = get(checker.iterator_callback_factories, origin);
    if recipe == null || curried != (recipe.inner_minimum >= 0) || applied.alternate < recipe.minimum ||
       applied.alternate > recipe.maximum || recipe.argument >= applied.alternate ||
       (curried && (outer_arguments < recipe.inner_minimum || (recipe.inner_maximum >= 0 && outer_arguments > recipe.inner_maximum))) ||
       contains(checker.call_overload_ranges, origin) { return empty; }
    let input = pipeline_argument(expressions, applied, recipe.argument);
    let actual = callable_value_origin(checker, source, expressions, owner, input);
    if actual < 0 { return empty; }
    let stored = get(checker.delegated_return_shapes, actual);
    if stored == null || stored >= checker.published_callback_types.len { return empty; }
    let element .= checker.published_callback_types[stored];
    if !recipe.array { return element; }
    if element.array { return empty; }
    return CallbackParameter { array_element_properties: element.properties, array: true, array_element: element.types };
}

struct IndexedDelegateFactory {
    argument: i32,
    member: Span,
    minimum: i32,
    maximum: i32,
}

struct AppliedDelegate {
    result: i32,
    minimum: i32,
    maximum: i32,
}

fn collect_indexed_delegate_names(program: Program&, source: const u8[:], offset: i64,
                                  nodes: const TypeSyntax[:], declaration: const Declaration&) {
    let start = declaration.type_start;
    let end = declaration.type_end;
    if !declaration.function_declaration || declaration.generic_count == 0 ||
       start >= end || nodes[start].kind != TypeSyntaxKind.Function { return; }
    for index in start + 1..end {
        let head .= nodes[index];
        if head.kind != TypeSyntaxKind.Name || head.base_end + 2 != head.end || head.end > end ||
           nodes[head.base_end].kind != TypeSyntaxKind.IndexSuffix { continue; }
        let token = nodes[head.base_end + 1].token;
        if token.kind != TokenKind.String || !plain_projection_literal(source, token) { continue; }
        let parameter = source[head.token.start..head.token.end];
        var slot = declaration.generic_start;
        while slot < declaration.generic_end {
            if spells(source, nodes[slot].token, parameter) {
                let key = object_member_name(source, token);
                if !contains(program.value_query_names, key) {
                    insert(program.value_query_names, key, projected_member_span(offset, token));
                }
                if !contains(program.extracted_member_names, key) { insert(program.extracted_member_names, key, true); }
                break;
            }
            slot = nodes[slot].end;
        }
    }
}

fn publish_indexed_delegate_factory(program: Program&, checker: Checker&, source: const u8[:], owner: i64,
                                    outer: const CallableAnnotation&, inner: const CallableAnnotation&, declared: bool,
                                    view: TypeView, payload: TypeView, bindings: TypeViewBinding[>..<]&) {
    if payload.array { return; }
    let offset = checker.parsed_files[checker.file_id].source.start;
    let generic, key = projected_index_operand(checker, source, offset, payload, bindings);
    if generic < 0 || key.start >= key.end || type_parameter_uses(checker, source, inner.parameters, bindings[generic].name) > 0 { return; }
    let argument = projection_argument(checker, source, outer, declared, view, bindings, generic);
    if argument < 0 { return; }
    let low, high = factory_call_arity(checker.type_members, source, inner.parameters);
    let origin = checker.declaration_base + owner;
    program.import_features[origin] |= IMPORT_INDEXED_DELEGATE;
    insert(program.indexed_delegate_factories, origin, IndexedDelegateFactory {
        argument: argument, member: key, minimum: low, maximum: high });
}

fn prepare_indexed_delegate(program: Program&, checker: Checker&, source: const u8[:], owner: i64,
                            initializer: i64, origin: i64, scratch: BindingProperty[>..<]&) -> bool {
    if initializer < 0 { return false; }
    let nodes = checker.expressions;
    let call .= nodes[ungroup(nodes, initializer)];
    if call.kind != ExpressionKind.Call || call.construct || call.optional || call.spread_arguments ||
       call.type_arguments > 0 || call.right < 0 { return false; }
    let member .= imported_value_member(checker, source, checker.declarations, nodes, owner, call.left);
    if !member.has_value || call.alternate < member.minimum_arguments ||
       (!member.rest_parameter && call.alternate > member.parameter_end - member.parameter_start) { return false; }
    let factory = get(program.indexed_delegate_factories, member.value_origin);
    if factory == null || factory.argument >= call.alternate || contains(checker.call_overload_ranges, member.value_origin) { return false; }
    let argument = pipeline_argument(nodes, call, factory.argument);
    let shape, _ = projected_expression_member(program, checker, source, checker.parsed_files[checker.file_id].source.start,
        owner, argument, program.sources[factory.member.start..factory.member.end], 20, scratch);
    if !shape.array && shape.properties.start >= shape.properties.end && shape.types == TYPE_UNKNOWN { return false; }
    let saved = AppliedDelegate { result: program.callback_types.len as i32, minimum: factory.minimum, maximum: factory.maximum };
    program.callback_types.push(shape);
    insert(program.indexed_delegate_results, origin, saved);
    if origin >= 0 { program.import_features[origin] |= IMPORT_INDEXED_DELEGATE; }
    return true;
}

fn prepare_indexed_delegates(program: Program&, checker: Checker&, source: const u8[:], file: i64) {
    var scratch: BindingProperty[>..<] = [];
    var changed = false;
    let previous = checker.type_owner;
    let local_base = program.parsed[file].locals.start;
    for &declaration, owner in checker.declarations {
        checker.type_owner = owner;
        if declaration.initializer >= 0 && declaration.type_start == declaration.type_end &&
           declaration.binding_pattern < 0 && !declaration.binding_leaf &&
           spells(source, declaration.keyword, "const") {
            if prepare_indexed_delegate(program, checker, source, owner, declaration.initializer, checker.declaration_base + owner, scratch) {
                changed = true;
            }
        }
        for index in declaration.local_start..declaration.local_end {
            let local .= checker.locals[index];
            if !local.mutable && local.binding_root < 0 && local.type_start == local.type_end && local.initializer >= 0 &&
               prepare_indexed_delegate(program, checker, source, owner, local.initializer, -1 - local_base - index, scratch) { changed = true; }
        }
    }
    checker.type_owner = previous;
    if changed {
        checker.has_indexed_delegate_result = true;
        refresh_class_callback_types(program, checker);
    }
}

fn applied_delegate_result(checker: Checker&, source: const u8[:], nodes: const Expression[:], owner: i64,
                           call: const Expression&) -> i32 {
    let callee = ungroup(nodes, call.left);
    let target .= nodes[callee];
    var origin = -1;
    if target.kind == ExpressionKind.Leaf && local_reference(checker, callee) >= 0 {
        origin = -1 - checker.parsed_files[checker.file_id].locals.start - local_reference(checker, callee);
    } else {
        let imported .= imported_value_member(checker, source, checker.declarations, nodes, owner, callee);
        if imported.has_value { origin = imported.value_origin; }
        else {
            let local = module_value_reference(checker, source, nodes, owner, callee);
            if local < 0 { return -1; }
            origin = checker.declaration_base + local;
        }
    }
    let entry = get(checker.indexed_delegate_results, origin);
    if entry == null || entry.result >= checker.published_callback_types.len || call.alternate < entry.minimum ||
       (entry.maximum >= 0 && call.alternate > entry.maximum) { return -1; }
    return entry.result;
}
