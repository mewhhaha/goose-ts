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
