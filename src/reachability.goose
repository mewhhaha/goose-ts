// Only an explicit return annotation makes a call an exit in control flow.
// A function inferred to throw may acquire other return paths during checking.
fn never_returning_call(checker: Checker&, source: const u8[:], expressions: const Expression[:],
                        owner: i64, index: i64) -> bool {
    if owner < 0 || index < 0 { return false; }
    let call .= expressions[ungroup(expressions, index)];
    if call.kind != ExpressionKind.Call || call.construct || call.optional { return false; }
    let target = module_value_reference(checker, source, expressions, owner, call.left);
    if target < 0 { return false; }
    let declaration .= checker.declarations[target];
    if declaration.type_start >= declaration.type_end { return false; }
    if declaration.function_declaration {
        if declaration.overload_signature || checker.values[target].first_overload >= 0 { return false; }
        return return_end_annotation(checker, source, declaration.type_start, declaration.type_end) == ReturnEndType.Never;
    }
    let signature = callable_annotation(checker, source, declaration.type_start, declaration.type_end);
    return return_end_annotation(checker, source, signature.returns.start, signature.returns.end) == ReturnEndType.Never;
}
