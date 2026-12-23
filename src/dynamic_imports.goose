fn check_import_syntax(checker: Checker&, source: const u8[:], path: const u8[:], token: Token, call: const Expression&) {
    let expressions = checker.expressions;
    var start = token.start;
    var code = 0;
    if call.kind != ExpressionKind.Instantiation && unsupported_import_call(checker, source, path, start) { return; }
    if call.type_arguments > 0 || call.kind == ExpressionKind.Instantiation {
        code = 1326;
    } else if call.alternate >= 2 && !checker.import_options {
        code = 1324;
        start = expressions[expressions[call.right].right].token.start;
    } else if call.alternate < 1 || call.alternate > 2 {
        seek_diagnostic(checker, source, start);
        append_diagnostic_position(checker.diagnostics, path, checker.position, true, if checker.typescript { "error" } else { "message" });
        checker.diagnostics.text.append("TS1450: Dynamic imports can only accept a module specifier and an optional set of attributes as arguments\n");
        checker.failed = true;
        return;
    } else if call.spread_arguments {
        code = 1325;
        let first .= expressions[call.right];
        start = if spells(source, first.token, "...") { first.token.start } else { expressions[first.right].token.start };
    }
    if code != 0 {
        seek_diagnostic(checker, source, start);
        report_grammar_issue(checker.diagnostics, path, checker.position, source, GrammarIssue { start: start, code: code });
        checker.failed = true;
    }
    // A type-argument error takes precedence; otherwise the trailing comma
    // can be diagnosed alongside an unsupported second argument or a spread.
    let comma = call.trailing_comma_offset;
    if code != 1326 && !checker.import_options && comma >= 0 {
        seek_diagnostic(checker, source, comma);
        report_grammar_issue(checker.diagnostics, path, checker.position, source, GrammarIssue { start: comma, code: 1009 });
        checker.failed = true;
    }
}

fn append_import_union(source: const u8[:], expressions: const Expression[:], value: const Expression&,
                       actual: u8, display: Diagnostics&) {
    let yes .= expressions[ungroup(expressions, value.right)];
    let no .= expressions[ungroup(expressions, value.alternate)];
    let first = if yes.kind == ExpressionKind.Leaf { literal_type(source, yes.token) } else { TYPE_UNKNOWN };
    let second = if no.kind == ExpressionKind.Leaf { literal_type(source, no.token) } else { TYPE_UNKNOWN };
    if first == TYPE_UNKNOWN && second == TYPE_UNKNOWN { return; }
    if first == second && first == actual {
        if first == TYPE_BOOLEAN && !discriminant_literal_equal(source, yes.token, no.token) { return; }
        let swap = earlier_array_literal(source, no.token, yes.token);
        if !append_assignment_literal(source, if swap { no.token } else { yes.token }, display) { return; }
        if !discriminant_literal_equal(source, yes.token, no.token) {
            display.text.append(" | ");
            if !append_assignment_literal(source, if swap { yes.token } else { no.token }, display) { display.text.clear(); }
        }
        return;
    }
    if (actual & (actual - 1)) == 0 { return; }
    for member in [TYPE_STRING, TYPE_NUMBER, TYPE_BIGINT, TYPE_BOOLEAN, TYPE_NULL, TYPE_UNDEFINED] {
        if (actual & member) == 0 { continue; }
        if display.text.len > 0 { display.text.append(" | "); }
        if (first == member || second == member) &&
           append_assignment_literal(source, if first == member { yes.token } else { no.token }, display) { continue; }
        append_type(display, member);
    }
}

fn check_import_input(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                      argument: const Expression&, index: i64, actual: u8) {
    if index > 1 || actual == TYPE_NEVER || spells(source, argument.token, "...") { return; }
    let input = ungroup(checker.expressions, argument.left);
    let value .= checker.expressions[input];
    let array = if index == 0 && actual == TYPE_UNKNOWN && value.kind == ExpressionKind.Array {
        primitive_array_input(checker, source, owner, input)
    } else { AssignmentArray {} };
    var object = false;
    if index == 0 && actual == TYPE_UNKNOWN && value.kind == ExpressionKind.Leaf {
        let start, end, _ = expression_annotation(checker, source, checker.declarations, checker.expressions, owner, input);
        object = end == start + 1 && checker.type_members[start].kind == TypeSyntaxKind.Name &&
                 !checker.type_members[start].keyof && spells(source, checker.type_members[start].token, "object");
    }
    var display = Diagnostics {};
    if actual != TYPE_UNKNOWN {
        if index == 0 && assignable(actual, TYPE_STRING, checker.strict_null_checks) { return; }
        if index == 1 && (actual & TYPE_NULLISH) != 0 && (actual != TYPE_NULL || !checker.strict_null_checks) { return; }
        if value.kind == ExpressionKind.Conditional { append_import_union(source, checker.expressions, value, actual, display); }
        else { append_argument_literal(checker, source, owner, input, actual, display); }
        if display.text.len == 0 { append_type(display, actual); }
    } else if object {
        display.text.append("object");
    } else if array.array && array.types != TYPE_UNKNOWN {
        append_assignment_array(checker, source, display, array);
    } else if index == 0 && value.kind == ExpressionKind.Arrow {
        if !append_function_value(checker, source, owner, input, display) { return; }
    } else if index == 0 && value.kind == ExpressionKind.Object {
        if !append_closed_index_object(checker, source, checker.expressions, input, false, display, 8) { return; }
    } else if index == 1 && value.kind == ExpressionKind.Object {
        check_import_attributes(checker, source, path, owner, input);
        return;
    } else { return; }
    seek_diagnostic(checker, source, argument.token.start);
    let message .= checker.diagnostics;
    append_diagnostic_position(message, path, checker.position);
    if index == 0 {
        message.text.append("TS7036: Dynamic import's specifier must be of type 'string', but here has type '");
        message.text.append(display.text);
        message.text.append("'.\n");
    } else if actual == TYPE_NULL {
        message.text.append("TS2322: Type 'null' is not assignable to type 'ImportCallOptions | undefined'.\n");
    } else {
        message.text.append("TS2559: Type '");
        message.text.append(display.text);
        message.text.append("' has no properties in common with type 'ImportCallOptions'.\n");
    }
    checker.failed = true;
}

// ImportCallOptions has two optional dictionaries with string-valued entries.
// Preserve the outer object and nested property path in the diagnostic.
fn check_import_attributes(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64, input: i64) {
    let expressions = checker.expressions;
    var next = expressions[input].left;
    var legacy = -1;
    while next >= 0 {
        let member .= expressions[next];
        if member.alternate >= 0 || member.left < 0 || spells(source, member.token, "...") { return; }
        let name = object_member_name(source, member.token);
        if name != "with" && name != "assert" {
            var distance = (name.len * 2 / 5 + 1) * 10;
            var suggestion: const u8[:] = "";
            for candidate in ["with", "assert"] {
                let cost = property_spelling_distance(name, candidate, distance);
                if cost < distance { distance = cost; suggestion = candidate; }
            }
            seek_diagnostic(checker, source, member.token.start);
            report_excess_property(checker.diagnostics, path, checker.position, name, "ImportCallOptions", suggestion);
            checker.failed = true;
            return;
        }
        if name == "assert" { legacy = member.token.start; }
        let child = ungroup(expressions, member.left);
        let value .= expressions[child];
        var bad = -1;
        var types = TYPE_UNKNOWN;
        if value.kind == ExpressionKind.Leaf {
            types = literal_type(source, value.token);
        } else if value.kind == ExpressionKind.Object {
            var entry = value.left;
            while entry >= 0 {
                let field .= expressions[entry];
                if field.left < 0 || field.alternate >= 0 || spells(source, field.token, "...") { return; }
                let index = ungroup(expressions, field.left);
                let item .= expressions[index];
                if item.kind == ExpressionKind.Leaf {
                    let actual = if undefined_guard(checker, source, checker.declarations[owner], expressions, index) {
                        TYPE_UNDEFINED
                    } else { literal_type(source, item.token) };
                    if actual != TYPE_UNKNOWN && !assignable(actual, TYPE_STRING, checker.strict_null_checks) {
                        types = actual;
                        bad = entry;
                        break;
                    }
                }
                entry = field.right;
            }
        }
        if types != TYPE_UNKNOWN && (types != TYPE_NULL || checker.strict_null_checks) {
            var outer = Diagnostics {};
            var inner = Diagnostics {};
            let frozen = "with";
            if !append_closed_index_object(checker, source, expressions, input, false, outer, 4, owner, frozen) { return; }
            if bad < 0 { append_type(inner, types); }
            else if !append_closed_index_object(checker, source, expressions, child, name == frozen, inner, 3, owner) { return; }
            seek_diagnostic(checker, source, expressions[input].token.start);
            let message .= checker.diagnostics;
            append_diagnostic_position(message, path, checker.position);
            message.text.append("TS2322: Type '");
            message.text.append(outer.text);
            message.text.append("' is not assignable to type 'ImportCallOptions'.\n  Types of property '");
            message.text.append(name);
            message.text.append("' are incompatible.\n    Type '");
            message.text.append(inner.text);
            message.text.append("' is not assignable to type '");
            message.text.append(if name == "with" { "ImportAttributes" } else { "ImportAssertions" });
            if bad < 0 && types == TYPE_NULL { message.text.append(" | undefined"); }
            message.text.append("'.\n");
            if bad >= 0 {
                message.text.append("      Property '");
                append_token(source, expressions[bad].token, message.text);
                message.text.append("' is incompatible with index signature.\n        Type '");
                append_type(message, types);
                message.text.append("' is not assignable to type 'string'.\n");
            }
            checker.failed = true;
            break;
        }
        next = member.right;
    }
    if legacy >= 0 {
        seek_diagnostic(checker, source, legacy);
        report_legacy_import_assertion(checker.diagnostics, path, checker.position);
        checker.failed = true;
    }
}
