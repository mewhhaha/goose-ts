// A required function or promise in a condition is suspect unless the
// true branch actually uses it. Match the binding as well as the property path.
struct FunctionTest {
    expression: i64,
    parameter: i64,
    promise: i64 = -1,
    used: bool = false,
}

fn function_reference_root(expressions: const Expression[:], index: i64) -> i64 {
    var root = index;
    while expressions[root].kind == ExpressionKind.Property {
        if expressions[root].optional { return -1; }
        root = ungroup(expressions, expressions[root].left);
    }
    if expressions[root].kind != ExpressionKind.Leaf || expressions[root].token.kind != TokenKind.Identifier { return -1; }
    return root;
}

fn callable_variable(checker: Checker&, source: const u8[:], declaration: const Declaration&) -> bool {
    if !checker.strict_null_checks { return false; }
    if declaration.type_start < declaration.type_end {
        let signature = callable_annotation(checker, source, declaration.type_start, declaration.type_end);
        return signature.returns.start < signature.returns.end;
    }
    return declaration.initializer >= 0 &&
           checker.expressions[ungroup(checker.expressions, declaration.initializer)].kind == ExpressionKind.Arrow;
}

fn required_callable(checker: Checker&, source: const u8[:], expressions: const Expression[:],
                     owner: i64, index: i64, parameter: i64) -> bool {
    var annotation = Span { start: 0, end: 0 };
    return required_callable_reference(checker, source, expressions, owner, index, parameter, annotation);
}

fn required_callable_reference(checker: Checker&, source: const u8[:], expressions: const Expression[:],
                               owner: i64, index: i64, parameter: i64, annotation: Span&) -> bool {
    let value .= expressions[index];
    let name = object_member_name(source, value.token);
    if value.kind == ExpressionKind.Leaf {
        if parameter >= 0 {
            let arrow .= expressions[parameter];
            if arrow.optional || arrow.binding >= 0 { return false; }
        } else {
            let binding = local_reference(checker, index);
            if binding >= 0 {
                if checker.locals[binding].function_binding { return true; }
            } else {
                let formal = find_parameter(checker, source, checker.declarations[owner], name);
                if formal >= 0 && checker.parameters[formal].optional { return false; }
                let symbol = module_value_reference(checker, source, expressions, owner, index);
                if symbol >= 0 {
                    let declaration .= checker.declarations[symbol];
                    if declaration.function_declaration { return true; }
                    if callable_variable(checker, source, declaration) { return true; }
                }
            }
        }
    } else {
        var view = DeclaredType {};
        let target = local_method_target(checker, source, expressions, owner, value, view);
        if target >= 0 { return !scan_spells(source, checker.declarations[target].name.end, "?"); }
        if string_returning_method(name) &&
           check_expression(checker, source, "", checker.declarations, expressions, owner, value.left, false) == TYPE_STRING {
            return true;
        }
    }
    let first, last, init = expression_annotation(checker, source, checker.declarations, expressions, owner, index);
    if first < last {
        // Destructuring keeps the property's annotation, including its optional marker.
        if first > 0 && checker.type_members[first - 1].optional && checker.type_members[first - 1].end == last { return false; }
        if value.kind == ExpressionKind.Property {
            if spells(source, expressions[ungroup(expressions, value.left)].token, "this") {
                let parent = class_this_owner(checker, source, expressions, owner);
                if parent >= 0 {
                    for &field in checker.declarations[parent + 1..parent + 1 + checker.declarations[parent].class_member_count] {
                        if field.type_start == first && scan_spells(source, field.name.end, "?") { return false; }
                    }
                }
            }
        }
        // Only a required binding can also be an always-defined promise.
        annotation = Span { start: first, end: last };
        let signature = callable_annotation(checker, source, first, last);
        return signature.returns.start < signature.returns.end;
    }
    if init >= 0 && expressions[ungroup(expressions, init)].kind == ExpressionKind.Arrow { return true; }
    if value.kind == ExpressionKind.Property {
        let receiver = declared_value_type(checker, source, owner, value.left, 6);
        if receiver.file >= 0 {
            let method = declared_member(checker, receiver, name, -1, 8);
            if method.present && method.annotation.file >= 0 {
                if method.optional { return false; }
                let signature, _ = declared_callable_type(checker, method.annotation);
                return signature.file >= 0;
            }
        }
        if (checker.libraries & (LIB_DOM | LIB_WORKER)) != 0 {
            var base = value.left;
            // A short-circuited initializer can only supply its right operand
            // when the receiver is truthy.
            let start, end, initial = expression_annotation(checker, source, checker.declarations, expressions, owner, base);
            if start == end && initial >= 0 {
                let alias .= expressions[ungroup(expressions, initial)];
                if alias.kind == ExpressionKind.Binary && spells(source, alias.token, "&&") { base = alias.right; }
            }
            if dom_required_method(dom_expression_type(checker, source, expressions, owner, base, 8), name) { return true; }
        }
        let scope, selected = inferred_result_expression(checker, source, expressions, owner, index, 12);
        if selected < 0 || selected == index { return false; }
        let member .= expressions[selected];
        if member.kind == ExpressionKind.Arrow || member.kind == ExpressionKind.ObjectMethod { return true; }
        let symbol = module_value_reference(checker, source, expressions, scope, selected);
        return symbol >= 0 && checker.declarations[symbol].function_declaration;
    }
    return false;
}

fn tested_promise(checker: Checker&, source: const u8[:], annotation: Span) -> i64 {
    if annotation.start >= annotation.end || !checker.strict_null_checks { return -1; }
    let nodes = checker.type_members;
    let span = contextual_type_span(checker, source, annotation.start, annotation.end);
    if span.start + 2 != span.end || !promise_annotation(checker, source, checker.declarations, span.start, span.end).known ||
       !unshadowed_standard_type(checker, source, nodes[span.start].token) ||
       !signature_atom(checker, Span { start: span.start + 1, end: span.end }) { return -1; }
    return span.start;
}

fn report_known_condition(checker: Checker&, source: const u8[:], path: const u8[:], offset: i64, truthy: bool) {
    seek_diagnostic(checker, source, offset);
    let message = checker.diagnostics;
    append_diagnostic_position(message, path, checker.position);
    message.text.append(if truthy { "TS2845: This condition will always return 'true'.\n" }
                        else { "TS2845: This condition will always return 'false'.\n" });
    checker.failed = true;
}

fn check_nan_equality(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                      expression: const Expression&) {
    if owner < 0 { return; }
    let expressions = checker.expressions;
    let operands: i64[2] = [expression.left, expression.right];
    for operand in operands {
        let index = ungroup(expressions, operand);
        let value .= expressions[index];
        if value.kind != ExpressionKind.Leaf || !spells(source, value.token, "NaN") { continue; }
        if unshadowed_standard_value(checker, source, checker.declarations[owner], expressions, owner, index, "NaN") &&
           lexical_namespace_member(checker, source, "NaN", false) < 0 {
            report_known_condition(checker, source, path, expression_start(expressions, expression.left),
                                   source[expression.token.start] == '!');
            // This diagnostic covers the whole comparison, like TS2367.
            if checker.diagnostics.track_entries {
                checker.diagnostics.entries[checker.diagnostics.entries.len - 1].extended_span = true;
            }
            return;
        }
    }
}

fn test_condition_reference(checker: Checker&, source: const u8[:], path: const u8[:],
                            expressions: const Expression[:], owner: i64, condition: i64) {
    if condition < 0 || owner < 0 { return; }
    let index = ungroup(expressions, condition);
    let node .= expressions[index];
    if checker.has_enum_bindings && node.kind == ExpressionKind.Property &&
       enum_value_origin(checker, source, expressions, owner, node.left) >= 0 {
        let value = enum_member_reference(checker, source, expressions, owner, index).value;
        if value.known {
            let truthy = if value.types == TYPE_STRING { value.text.start < value.text.end }
                         else { value.number != 0.0 && value.number == value.number };
            report_known_condition(checker, source, path, expression_start(expressions, index), truthy);
            return;
        }
    }
    var annotation = Span { start: 0, end: 0 };
    var parameter = -1;
    if node.kind == ExpressionKind.Call {
        // Each call returns a separate promise for the condition check.
        if node.construct || node.optional { return; }
        let first, last, _ = expression_annotation(checker, source, checker.declarations, expressions, owner, index);
        annotation = Span { start: first, end: last };
    } else {
        let root = function_reference_root(expressions, index);
        if root < 0 { return; }
        let token = expressions[root].token;
        parameter = arrow_parameter(checker, source, expressions, owner, source[token.start..token.end]);
        if required_callable_reference(checker, source, expressions, owner, index, parameter, annotation) {
            checker.function_tests.push(FunctionTest { expression: index, parameter: parameter });
            return;
        }
    }
    let promise = tested_promise(checker, source, annotation);
    if promise >= 0 {
        checker.function_tests.push(FunctionTest { expression: index, parameter: parameter, promise: promise });
    }
}

fn record_tested_reference(checker: Checker&, source: const u8[:], expressions: const Expression[:], owner: i64, index: i64) {
    for test in checker.function_test_floor..checker.function_tests.len {
        if checker.function_tests[test].used { continue; }
        var left = checker.function_tests[test].expression;
        var right = index;
        loop {
            let a .= expressions[left];
            let b .= expressions[right];
            if a.kind != b.kind || !spells(source, b.token, source[a.token.start..a.token.end]) { break; }
            if a.kind == ExpressionKind.Leaf {
                if local_reference(checker, left) == local_reference(checker, right) &&
                   checker.function_tests[test].parameter == arrow_parameter(checker, source, expressions, owner,
                                                                               source[b.token.start..b.token.end]) {
                    checker.function_tests[test].used = true;
                }
                break;
            }
            left = ungroup(expressions, a.left);
            right = ungroup(expressions, b.left);
        }
    }
}

fn finish_function_tests(checker: Checker&, source: const u8[:], path: const u8[:], expressions: const Expression[:], start: i64) {
    while checker.function_tests.len > start {
        let test = checker.function_tests.pop();
        if test.used { continue; }
        seek_diagnostic(checker, source, expression_start(expressions, test.expression));
        append_diagnostic_position(checker.diagnostics, path, checker.position);
        if test.promise >= 0 {
            checker.diagnostics.text.append("TS2801: This condition will always return true since this 'Promise<");
            append_signature_atom(checker, source, Span { start: test.promise + 1, end: test.promise + 2 }, checker.diagnostics);
            checker.diagnostics.text.append(">' is always defined.\n");
        } else {
            checker.diagnostics.text.append("TS2774: This condition will always return true since this function is always defined. Did you mean to call it instead?\n");
        }
        checker.failed = true;
    }
}
