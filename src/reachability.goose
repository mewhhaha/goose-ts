fn requires_return_value(kind: ReturnEndType) -> bool {
    return kind == ReturnEndType.Required || kind == ReturnEndType.MaybeUndefined || kind == ReturnEndType.Unknown;
}

fn meaningful_return(checker: Checker&, source: const u8[:], owner: i64, index: i64, actual: u8) -> bool {
    if actual != TYPE_UNKNOWN {
        if !checker.strict_null_checks && (actual & ~TYPE_NULLISH) == 0 { return false; }
        return requires_return_value(primitive_return_end(actual));
    }
    let value = ungroup(checker.expressions, index);
    let expression .= checker.expressions[value];
    if expression.kind == ExpressionKind.Object || expression.kind == ExpressionKind.Array ||
       expression.kind == ExpressionKind.Arrow || expression.construct { return true; }
    let first, last, _ = expression_annotation(checker, source, checker.declarations, checker.expressions, owner, value);
    if first + 1 == last && checker.type_members[first].kind == TypeSyntaxKind.Name {
        let token = checker.type_members[first].token;
        let function .= checker.declarations[owner];
        if type_parameter_in(checker.type_members, source, source[token.start..token.end],
                             function.generic_start, function.generic_end) { return true; }
    }
    return requires_return_value(return_end_annotation(checker, source, first, last));
}

fn return_expression_location(checker: Checker&, source: const u8[:], owner: i64, index: i64) -> i64 {
    let expression .= checker.expressions[index];
    if expression.alternate >= 0 { return checker.expressions[expression.alternate].token.start; }
    let token = expression.token;
    if spells(source, token, "function") {
        let declaration .= checker.declarations[owner];
        if declaration.initializer == index { return declaration.name.start; }
        for &local in checker.locals[declaration.local_start..declaration.local_end] {
            if local.initializer == index { return local.name.start; }
        }
    }
    if expression.async_function {
        var end = token.start;
        while end > 0 && (source[end - 1] == ' ' || source[end - 1] == '\t') { end -= 1; }
        if end >= 5 && source[end - 5..end] == "async" { return end - 5; }
    }
    return token.start;
}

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

// A run ends at an erased declaration, a hoisted declaration, or a block
// boundary. A block's first executable statement owns the diagnostic.
recursive fn mark_unreachable(checker: Checker&, source: const u8[:], index: i64, in_run: bool) -> bool {
    let statement .= checker.statements[index];
    let kind = statement.kind;
    if kind == StatementKind.Empty || kind == StatementKind.Function || kind == StatementKind.TypeAlias { return false; }
    if kind == StatementKind.Block {
        var child = statement.child;
        if !spells(source, statement.token, "{") {
            // A misplaced namespace is still a declaration for reachability.
            while child >= 0 {
                let member .= checker.statements[child];
                if member.kind != StatementKind.TypeAlias && member.kind != StatementKind.Empty {
                    checker.controls[index].unreachable_start = !in_run;
                    return true;
                }
                child = member.next;
            }
            return false;
        }
        var marked = false;
        while child >= 0 {
            marked = mark_unreachable(checker, source, child, marked);
            child = checker.statements[child].next;
        }
        return false;
    }
    if kind == StatementKind.Local && spells(source, statement.token, "var") {
        var initialized = false;
        for local in statement.child..statement.alternate {
            if checker.locals[local].initializer >= 0 { initialized = true; break; }
        }
        if !initialized { return false; }
    }
    if kind == StatementKind.Enum && !checker.preserve_const_enums && spells(source, statement.token, "const") { return false; }
    checker.controls[index].unreachable_start = !in_run;
    return true;
}

recursive fn check_unreachable_declarations(checker: Checker&, source: const u8[:], path: const u8[:],
                                             first: i64, end: i64) {
    let declarations = checker.declarations;
    var index = first;
    var reachable = true;
    var in_run = false;
    while index < end {
        let declaration .= declarations[index];
        let current = index;
        index += 1;
        if declaration.class_member || declaration.binding_leaf || !declaration.starts_statement { continue; }
        if declaration.namespace_declaration {
            index = declaration.namespace_end;
            if index <= current || index > end { return; }
            if reachable && !declaration.ambient {
                check_unreachable_declarations(checker, source, path, current + 1, index);
            }
        }
        if reachable {
            if declaration.executable_statement && !checker.controls[declaration.body].falls_through { reachable = false; }
            continue;
        }
        if declaration.executable_statement {
            in_run = mark_unreachable(checker, source, declaration.body, in_run);
            continue;
        }
        if declaration.ambient || declaration.alias || declaration.function_declaration || declaration.module_import ||
           declaration.export_list || (declaration.const_enum && !checker.preserve_const_enums) ||
           (declaration.namespace_declaration && !namespace_has_runtime(declarations, current, checker.preserve_const_enums)) ||
           (spells(source, declaration.keyword, "var") && declaration.initializer < 0 && declaration.ends_statement) {
            in_run = false;
            continue;
        }
        if !in_run { grammar_error_at(checker, source, path, declaration.statement_start, 7027); }
        in_run = true;
    }
}
