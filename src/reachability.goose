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
recursive fn never_returning_call(checker: Checker&, source: const u8[:], expressions: const Expression[:],
                                  owner: i64, statement: i64) -> bool {
    if owner < 0 || statement < 0 { return false; }
    // A comma evaluates each operand as a statement. Parenthesizing
    // a call on its own removes it from statement position.
    var current = statement;
    loop {
        let item .= expressions[ungroup(expressions, current)];
        if item.kind != ExpressionKind.Binary || !spells(source, item.token, ",") { break; }
        if never_returning_call(checker, source, expressions, owner, item.right) { return true; }
        current = item.left;
    }
    let call .= expressions[current];
    if call.kind != ExpressionKind.Call || call.construct { return false; }
    let index = ungroup(expressions, call.left);
    let callee .= expressions[index];
    if !qualified_assertion_target(source, expressions, index) &&
       !(callee.kind == ExpressionKind.Property && callee.optional &&
         qualified_assertion_target(source, expressions, callee.left)) { return false; }
    var target = module_value_reference(checker, source, expressions, owner, index);
    if callee.kind == ExpressionKind.Property {
        let base = ungroup(expressions, callee.left);
        let receiver .= expressions[base];
        let key = object_member_name(source, callee.token);
        let binding = module_value_reference(checker, source, expressions, owner, base);
        var space = -1;
        if receiver.kind == ExpressionKind.Leaf && checker.namespace_declarations.count > 0 &&
           local_reference(checker, base) < 0 {
            let name = source[receiver.token.start..receiver.token.end];
            if find_parameter(checker, source, checker.declarations[owner], name) < 0 &&
               arrow_parameter(checker, source, expressions, owner, name) < 0 {
                space = lexical_namespace_member(checker, source, name, false, true);
            }
        }
        if space >= 0 {
            target = scoped_namespace_member(checker, source, space, key, false, false, true);
        } else {
            var view = DeclaredType {};
            var static = false;
            if receiver.kind == ExpressionKind.Leaf &&
               (spells(source, receiver.token, "this") || spells(source, receiver.token, "super")) {
                let class = class_this_owner(checker, source, expressions, owner);
                if class < 0 { return false; }
                var origin = checker.declaration_base + class;
                if spells(source, receiver.token, "super") {
                    let heritage = get(checker.class_heritage, origin);
                    if heritage == null || heritage.base < 0 { return false; }
                    origin = heritage.base;
                }
                static = checker.declarations[owner].static_member;
                view = bind_declared_type(checker, DeclaredType { file: checker.file_id }, origin, Span { start: 0, end: 0 });
            } else if binding >= 0 && checker.declarations[binding].class_declaration {
                static = true;
                view = bind_declared_type(checker, DeclaredType { file: checker.file_id }, checker.declaration_base + binding,
                                          Span { start: 0, end: 0 });
            } else {
                let start, end, _ = expression_annotation(checker, source, checker.declarations, expressions, owner, base);
                if start >= end || expression_nullish_type(checker, source, checker.declarations, expressions,
                                                           owner, base, false, 16, true) != 0 { return false; }
                view = DeclaredType { file: checker.file_id, syntax: projected_property_receiver(checker, source, start, end, key),
                                      owner: checker.declaration_base + owner };
            }
            if view.file < 0 { return false; }
            let member = if static { declared_class_member(checker, view, key, call.alternate, true) }
                         else { declared_member(checker, view, key, call.alternate, 10) };
            if !member.present || member.optional || member.annotation.file != checker.file_id { return false; }
            let span = member.annotation.syntax;
            if member.method >= 0 {
                return return_end_annotation(checker, source, span.start, span.end) == ReturnEndType.Never;
            }
            return never_signature(checker, source, span.start, span.end);
        }
    }
    if target < 0 {
        if callee.kind != ExpressionKind.Leaf { return false; }
        let local = local_reference(checker, index);
        if local >= 0 && checker.locals[local].function_binding {
            let function .= expressions[checker.locals[local].initializer];
            return function.binding < 0 &&
                   return_end_annotation(checker, source, function.type_start, function.type_end) == ReturnEndType.Never;
        }
        let first, last, _ = expression_annotation(checker, source, checker.declarations, expressions, owner, index);
        return first < last && never_signature(checker, source, first, last) &&
               expression_nullish_type(checker, source, checker.declarations, expressions, owner, index, false, 16, true) == 0;
    }
    let declaration .= checker.declarations[target];
    if declaration.type_start >= declaration.type_end { return false; }
    if declaration.function_declaration {
        if declaration.overload_signature || checker.values[target].first_overload >= 0 { return false; }
        return return_end_annotation(checker, source, declaration.type_start, declaration.type_end) == ReturnEndType.Never;
    }
    return never_signature(checker, source, declaration.type_start, declaration.type_end);
}

fn never_signature(checker: Checker&, source: const u8[:], start: i64, end: i64) -> bool {
    let signature = callable_annotation(checker, source, start, end);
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
