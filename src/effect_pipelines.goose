// Effect.all selects a tuple, iterable, or record through All.Return. Check
// the resolved export and branded interface independently of lint settings.
fn effect_all_signature(checker: Checker&, origin: i64) -> bool {
    let file = declaration_source_index(checker, origin);
    if file < 0 { return false; }
    let declaration .= checker.all_declarations[origin];
    let source = declared_type_source(checker, file);
    if !spells(source, declaration.name, "all") || declaration.type_start >= declaration.type_end { return false; }
    let nodes = declared_type_members(checker, file);
    if nodes[declaration.type_start].kind != TypeSyntaxKind.GenericFunction { return false; }
    let signature = declared_signature_annotation(checker, DeclaredType { file: file,
        syntax: Span { start: declaration.type_start, end: declaration.type_end } });
    let start = signature.returns.start;
    if start + 1 >= signature.returns.end || !spells(source, nodes[start].token, "All") ||
       !spells(source, nodes[start + 1].token, "Return") { return false; }
    let effect = declared_export_origin(checker, file, "Effect", true);
    let range = checker.parsed_files[file].declarations;
    return effect >= range.start && effect < range.end && effect_type_declaration(source,
        checker.all_declarations[range.start..range.end], nodes, checker.all_declarations[effect]);
}

recursive fn collected_item_type(checker: Checker&, source: const u8[:], owner: i64, operation: i64) -> u8 {
    let expressions = checker.expressions;
    let inferred = inferred_delegated_value(checker, source, expressions, owner, operation, 12);
    if inferred.array { return TYPE_UNKNOWN; }
    if inferred.annotation.start < inferred.annotation.end {
        return resolve_annotation(checker, source, checker.declarations, checker.type_members,
                                  inferred.annotation.start, inferred.annotation.end);
    }
    if inferred.expression >= 0 {
        let scoped = open_delegated_callback(checker, expressions, inferred);
        let types = check_expression(checker, source, "", checker.declarations, expressions,
                                     inferred.owner, inferred.expression, false);
        if scoped { checker.arrow_scopes.pop(); }
        return types;
    }
    let payload = imported_delegated_return(checker, source, expressions, owner, operation);
    return payload.types;
}

recursive fn collected_mapper_type(checker: Checker&, source: const u8[:], owner: i64, call: const Expression&) -> u8 {
    if call.kind != ExpressionKind.Call || call.right < 0 || call.construct || call.spread_arguments ||
       call.optional || call.type_arguments > 0 { return TYPE_UNKNOWN; }
    let expressions = checker.expressions;
    let callee .= expressions[ungroup(expressions, call.left)];
    if callee.kind != ExpressionKind.Property || callee.optional { return TYPE_UNKNOWN; }
    var argument = call.right;
    var input = TYPE_UNKNOWN;
    if spells(source, callee.token, "map") && call.alternate == 1 {
        let known, types = array_callback_receiver(checker, source, checker.declarations, expressions, owner,
                                                   callee.left, callee.token.start);
        if !known { return TYPE_UNKNOWN; }
        input = types;
    } else if spells(source, callee.token, "from") && call.alternate == 2 &&
              standard_static_receiver(checker, source, checker.declarations, expressions, owner, callee.left, "Array") {
        argument = expressions[argument].right;
    } else { return TYPE_UNKNOWN; }
    let mapper = ungroup(expressions, expressions[argument].left);
    let arrow .= expressions[mapper];
    let returned = forwarded_arrow_result(checker, expressions, arrow);
    if returned < 0 || arrow.async_function { return TYPE_UNKNOWN; }
    for active in checker.array_arrow_stack { if active == mapper { return TYPE_UNKNOWN; } }
    checker.array_arrow_stack.push(mapper);
    checker.arrow_scopes.push(ArrowScope { owner: owner, expression: mapper, immediately_called: false,
        first_parameter: arrow.right, self_name: arrow.alternate,
        array_context: ArrayCallbackContext { parameters: 3, element: input } });
    let result = collected_item_type(checker, source, owner, returned);
    checker.arrow_scopes.pop();
    checker.array_arrow_stack.pop();
    return result;
}

fn effect_all_input(checker: Checker&, source: const u8[:], owner: i64, operand: i64) -> i64, bool, bool {
    let expressions = checker.expressions;
    let call .= expressions[ungroup(expressions, operand)];
    if call.kind != ExpressionKind.Call || call.construct || call.spread_arguments || call.optional ||
       call.type_arguments != 0 || call.right < 0 || call.alternate < 1 || call.alternate > 2 { return -1, false, false; }
    let member .= imported_value_member(checker, source, checker.declarations, expressions, owner, call.left);
    if member.value_origin < 0 || !effect_all_signature(checker, member.value_origin) { return -1, false, false; }
    if expressions[call.right].left < 0 { return -1, false, false; }
    var wrapped = false;
    var discard = false;
    if call.alternate == 2 {
        let second = expressions[call.right].right;
        if second < 0 || expressions[second].left < 0 { return -1, false, false; }
        let options .= expressions[ungroup(expressions, expressions[second].left)];
        if options.kind != ExpressionKind.Object || options.object_spread { return -1, false, false; }
        var at = options.left;
        while at >= 0 {
            let option .= expressions[at];
            if option.alternate >= 0 || option.left < 0 { return -1, false, false; }
            let name = object_member_name(source, option.token);
            let setting .= expressions[ungroup(expressions, option.left)];
            if name == "discard" {
                if setting.kind != ExpressionKind.Leaf { return -1, false, false; }
                discard = spells(source, setting.token, "true");
                if !discard && !spells(source, setting.token, "false") { return -1, false, false; }
            }
            if name == "mode" {
                if setting.token.kind != TokenKind.String { return -1, false, false; }
                wrapped = object_member_name(source, setting.token) == "result";
            }
            at = option.right;
        }
    }
    let input = ungroup(expressions, expressions[call.right].left);
    return input, wrapped, discard;
}

recursive fn collected_record_member(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                                     root: i64, index: i64, token: Token, report: bool) -> u8 {
    let expressions = checker.expressions;
    let yielded .= expressions[index];
    if yielded.kind != ExpressionKind.Yield || !yielded.delegated_yield || yielded.left < 0 { return TYPE_UNKNOWN; }
    let input, wrapped, discard = effect_all_input(checker, source, owner, yielded.left);
    if input < 0 || wrapped || discard || expressions[input].kind != ExpressionKind.Object ||
       expressions[input].object_spread { return TYPE_UNKNOWN; }
    if root != index && !unrefined_object_receiver(checker, source, checker.declarations, expressions, owner, root) {
        return TYPE_UNKNOWN;
    }
    let name = source[token.start..token.end];
    var closest = -1;
    var distance = (name.len * 2 / 5 + 1) * 10;
    var at = expressions[input].left;
    while at >= 0 {
        let field .= expressions[at];
        if field.left < 0 || field.alternate >= 0 || spells(source, field.token, "...") { return TYPE_UNKNOWN; }
        let key = object_member_name(source, field.token);
        if key == name { return collected_item_type(checker, source, owner, field.left); }
        let score = property_spelling_distance(name, key, distance);
        if score < distance { distance = score; closest = at; }
        at = field.right;
    }
    if !report || object_prototype_property(name) { return TYPE_UNKNOWN; }
    let base = checker.collected_record_types.len;
    at = expressions[input].left;
    while at >= 0 {
        let field .= expressions[at];
        let types = collected_item_type(checker, source, owner, field.left);
        if types == TYPE_UNKNOWN {
            checker.collected_record_types.resize(base, 0);
            return TYPE_UNKNOWN;
        }
        checker.collected_record_types.push(types);
        at = field.right;
    }
    var offset = base;
    var display = Diagnostics {};
    display.text.append("{");
    at = expressions[input].left;
    while at >= 0 {
        let field .= expressions[at];
        display.text.append(" ");
        display.text.append(source[field.token.start..field.token.end]);
        display.text.append(": ");
        append_type(display, checker.collected_record_types[offset]);
        offset += 1;
        display.text.append(";");
        at = field.right;
    }
    checker.collected_record_types.resize(base, 0);
    if expressions[input].left >= 0 { display.text.append(" "); }
    display.text.append("}");
    seek_diagnostic(checker, source, token.start);
    report_missing_property(checker.diagnostics, path, checker.position, name, display.text,
                            if closest >= 0 { object_member_name(source, expressions[closest].token) } else { "" });
    checker.failed = true;
    return TYPE_UNKNOWN;
}

recursive fn collected_effect_element(checker: Checker&, source: const u8[:], owner: i64, expression: i64) -> DeclaredType {
    let empty = DeclaredType {};
    let expressions = checker.expressions;
    let index = ungroup(expressions, expression);
    let value .= expressions[index];
    let initializer = if value.kind == ExpressionKind.Leaf {
        prior_const_initializer(checker, source, expressions, owner, index, value.token.start)
    } else { index };
    if initializer < 0 { return empty; }
    let yielded .= expressions[initializer];
    if yielded.kind != ExpressionKind.Yield || !yielded.delegated_yield || yielded.left < 0 { return empty; }
    let input, wrapped, discard = effect_all_input(checker, source, owner, yielded.left);
    if input < 0 || discard { return empty; }
    let array .= expressions[input];
    var element = DeclaredType { file: checker.file_id };
    if array.kind == ExpressionKind.Array {
        if wrapped { return element; }
        element.combined = TYPE_NEVER;
        var at = array.left;
        while at >= 0 {
            let item .= expressions[at];
            if item.left < 0 || spells(source, item.token, "...") { return DeclaredType { file: checker.file_id }; }
            element.combined = union_types(element.combined, collected_item_type(checker, source, owner, item.left));
            at = item.right;
        }
        return element;
    }
    let actual = declared_array_annotation(checker, declared_value_type(checker, source, owner, input, 8));
    if actual.file >= 0 {
        if wrapped { return element; }
        let payload = declared_iterator_payload(checker, actual);
        if payload.file >= 0 { return payload; }
    }
    let known, _ = array_callback_receiver(checker, source, checker.declarations, expressions, owner, input, yielded.token.start);
    if !known { return empty; }
    if !wrapped { element.combined = collected_mapper_type(checker, source, owner, array); }
    return element;
}

fn single_delegated_statement(checker: Checker&, expressions: const Expression[:], generator: const Expression&) -> bool {
    if generator.body < 0 || generator.async_function { return false; }
    let body .= checker.statements[generator.body];
    if body.kind != StatementKind.Block || body.child < 0 { return false; }
    let statement .= checker.statements[body.child];
    if statement.next >= 0 || statement.expression < 0 ||
       (statement.kind != StatementKind.Return && statement.kind != StatementKind.Expression) { return false; }
    let yielded .= expressions[statement.expression];
    if yielded.kind != ExpressionKind.Yield || !yielded.delegated_yield || yielded.left < 0 { return false; }
    var pending: i64[>..<] = [];
    pending.push(yielded.left);
    while pending.len > 0 {
        let value .= expressions[pending.pop()];
        if value.kind == ExpressionKind.Yield && value.delegated_yield { return false; }
        if value.kind == ExpressionKind.Arrow || value.kind == ExpressionKind.Class || value.kind == ExpressionKind.ObjectMethod { continue; }
        if value.left >= 0 { pending.push(value.left); }
        if value.right >= 0 { pending.push(value.right); }
        if (value.kind == ExpressionKind.Conditional || value.kind == ExpressionKind.ObjectMember) && value.alternate >= 0 {
            pending.push(value.alternate);
        }
    }
    return true;
}

fn effect_pipe_subject(checker: Checker&, source: const u8[:], expressions: const Expression[:], owner: i64,
                       call: const Expression&) -> i64, bool {
    if call.construct || call.spread_arguments { return -1, false; }
    let callee .= expressions[call.left];
    if callee.kind == ExpressionKind.Property && !spells(source, callee.token, "pipe") { return -1, false; }
    if callee.kind != ExpressionKind.Property && callee.kind != ExpressionKind.Leaf { return -1, false; }
    if resolved_effect_api(checker, source, checker.declarations, expressions, owner, call.left) == EffectApi.Pipe {
        return if call.right < 0 { -1 } else { expressions[call.right].left }, true;
    }
    return if callee.kind == ExpressionKind.Property { callee.left } else { -1 }, false;
}

fn pipe_accepts_arguments(checker: Checker&, member: const ModuleExport&, count: i64) -> bool {
    var range = member.ambient_overloads;
    if range.start < 0 {
        let slots = get(checker.call_overload_ranges, member.value_origin);
        if slots != null { range = slots; }
    }
    if range.start >= 0 && range.end <= checker.call_overloads.len {
        for &entry in checker.call_overloads[range.start..range.end] {
            if count >= entry.minimum && (entry.rest || count <= entry.parameters.end - entry.parameters.start) { return true; }
        }
        return false;
    }
    return member.parameter_start >= 0 && count >= member.minimum_arguments &&
           (member.rest_parameter || count <= member.parameter_end - member.parameter_start);
}

fn chained_effect_pipe(checker: Checker&, source: const u8[:], expressions: const Expression[:], owner: i64, call: const Expression&) -> bool {
    let subject, standalone = effect_pipe_subject(checker, source, expressions, owner, call);
    if subject < 0 || expressions[subject].kind != ExpressionKind.Call { return false; }
    let inner .= expressions[subject];
    let value, free = effect_pipe_subject(checker, source, expressions, owner, inner);
    if value < 0 { return false; }
    let arity = inner.alternate + call.alternate - (if standalone { 1 } else { 0 });
    if free {
        let member .= imported_value_member(checker, source, checker.declarations, expressions, owner, inner.left);
        return pipe_accepts_arguments(checker, member, arity);
    }
    if arity >= 32 { return false; }
    let state = wrapping_operand(checker, source, expressions, owner, value, 24);
    let arities = get(checker.pipe_arities, state.payload.pipe_origin as i64);
    return arities != null && (arities & ((1 as i64) << arity)) != 0;
}
