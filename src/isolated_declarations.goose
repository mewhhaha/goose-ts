// Declaration diagnostics run only after the project has passed semantic
// checking. They inspect source syntax even when --noEmit is in effect.
struct IsolatedIssue { offset: i64, code: i64, key_identifier: i64 = -1 }

fn isolated_function_result(statements: const Statement[:], body: i64) -> i64 {
    if body < 0 { return -1; }
    let root_statement .= statements[body];
    if root_statement.kind != StatementKind.Block { return -1; }
    var child = root_statement.child;
    var result = -1;
    while child >= 0 {
        let statement .= statements[child];
        if statement.kind == StatementKind.Return {
            if result >= 0 || statement.expression < 0 { return -1; }
            result = statement.expression;
        } else if statement.kind == StatementKind.If || statement.kind == StatementKind.Block ||
                  statement.kind == StatementKind.Try || statement.kind == StatementKind.Switch ||
                  loop_statement(statement.kind) {
            // A nested return needs control-flow analysis.
            return -2;
        }
        child = statement.next;
    }
    return result;
}

fn isolated_literal_key(source: const u8[:], expressions: const Expression[:], index: i64) -> bool {
    // The emitter can copy literal syntax, but cannot resolve a name even
    // when the checker has narrowed it to a single literal.
    let node .= expressions[index];
    if node.kind == ExpressionKind.Leaf {
        return node.token.kind == TokenKind.Number || node.token.kind == TokenKind.String;
    }
    if node.kind == ExpressionKind.Template { return node.left < 0 && node.right < 0; }
    if node.kind != ExpressionKind.Unary || (!spells(source, node.token, "-") && !spells(source, node.token, "+")) {
        return false;
    }
    let operand .= expressions[node.left];
    return operand.kind == ExpressionKind.Leaf && operand.token.kind == TokenKind.Number;
}

recursive fn isolated_inference(source: const u8[:], expressions: const Expression[:], classes: const Declaration[:],
                                value: i64, issues: IsolatedIssue[>..]&,
                                parameter: bool = false, constant: bool = false) {
    let node .= expressions[ungroup(expressions, value)];
    if node.kind == ExpressionKind.Class {
        issues.push(IsolatedIssue { offset: classes[node.alternate].name.start, code: 9022 });
    } else if node.kind == ExpressionKind.ConstAssertion {
        isolated_inference(source, expressions, classes, node.left, issues, parameter, true);
    } else if node.kind == ExpressionKind.Array && !constant {
        issues.push(IsolatedIssue { offset: node.token.start, code: 9017 });
    } else if node.kind == ExpressionKind.Object || node.kind == ExpressionKind.Array {
        var index = node.left;
        while index >= 0 {
            let member .= expressions[index];
            if member.kind == ExpressionKind.ObjectMember && member.alternate >= 0 &&
               !isolated_literal_key(source, expressions, member.alternate) {
                let key .= expressions[member.alternate];
                let direct = key.kind == ExpressionKind.Leaf && key.token.kind == TokenKind.Identifier;
                issues.push(IsolatedIssue { offset: member.token.start, code: 9038,
                                             key_identifier: if direct { member.alternate } else { -1 } });
            } else if (member.kind == ExpressionKind.ObjectMember || member.kind == ExpressionKind.ArrayElement) &&
                      member.left >= 0 && !member.object_spread {
                isolated_inference(source, expressions, classes, member.left, issues, false, constant);
            }
            index = member.right;
        }
    } else if node.kind == ExpressionKind.Binary || node.kind == ExpressionKind.Call {
        issues.push(IsolatedIssue { offset: expression_start(expressions, value), code: if parameter { 9011 } else { 9013 } });
    }
}

fn isolated_function_issues(source: const u8[:], statements: const Statement[:], expressions: const Expression[:],
                            parameters: const Parameter[:], classes: const Declaration[:], item: const Declaration&, arrow: i64,
                            issues: IsolatedIssue[>..]&) {
    var name = if item.anonymous { item.statement_start } else { item.name.start };
    var annotated = item.type_start < item.type_end;
    var body = item.body;
    var result = -1;
    if arrow >= 0 {
        let node .= expressions[arrow];
        annotated = node.type_start < node.type_end;
        body = node.body;
        result = node.left;
        if node.alternate >= 0 { name = expressions[node.alternate].token.start; }
        else if !spells(source, node.token, "function") {
            name = node.token.start;
            if node.async_function {
                let assignment = scan(source, item.name.end);
                if spells(source, assignment, "=") { name = scan(source, assignment.end).start; }
            }
        }
    }
    if !annotated {
        if body >= 0 { result = isolated_function_result(statements, body); }
        if result == -1 { issues.push(IsolatedIssue { offset: name, code: 9007 }); }
        else if result >= 0 { isolated_inference(source, expressions, classes, result, issues); }
    }
    if arrow < 0 {
        for &parameter in parameters[item.parameter_start..item.parameter_end] {
            if parameter.type_start < parameter.type_end { continue; }
            if parameter.default_value >= 0 { isolated_inference(source, expressions, classes, parameter.default_value, issues, true); }
            else {
                let offset = if parameter.rest_start >= 0 { parameter.rest_start } else { parameter.name.start };
                issues.push(IsolatedIssue { offset: offset, code: 9011 });
            }
        }
    }
}

// Follow references in the enum constant expression grammar. A call may
// compute a number at runtime, but its arguments are not constant operands.
recursive fn isolated_enum_external(source: const u8[:], expressions: const Expression[:], index: i64,
                                    enum_name: const u8[:], members: HashTable<const u8[:], bool>&,
                                    bindings: HashTable<const u8[:], bool>&, depth: i64 = 32) -> bool {
    if index < 0 || depth == 0 { return false; }
    let root = ungroup(expressions, index);
    let node .= expressions[root];
    if node.kind == ExpressionKind.Leaf && node.token.kind == TokenKind.Identifier {
        let name = object_member_name(source, node.token);
        let member = get(members, name);
        if member != null { return member; }
        let binding = get(bindings, name);
        if binding == null { return false; }
        let is_enum: bool = binding;
        return !is_enum;
    }
    if node.kind == ExpressionKind.Element || node.kind == ExpressionKind.Property {
        let key = member_key(expressions, root);
        let base .= expressions[ungroup(expressions, node.left)];
        if key.kind == TokenKind.End || base.kind != ExpressionKind.Leaf ||
           base.token.kind != TokenKind.Identifier { return false; }
        let name = object_member_name(source, base.token);
        if contains(members, name) { return false; }
        if name == enum_name {
            let member = get(members, object_member_name(source, key));
            if member != null { return member; }
            return false;
        }
        let binding = get(bindings, name);
        if binding != null { return binding; }
        return false;
    }
    if node.kind == ExpressionKind.Unary || node.kind == ExpressionKind.Binary {
        let op = source[node.token.start..node.token.end];
        if node.kind == ExpressionKind.Unary && op != "+" && op != "-" && op != "~" { return false; }
        if node.kind == ExpressionKind.Binary && !contains_sorted_name("% & * ** + - / << >> >>> ^ |", op) { return false; }
        return isolated_enum_external(source, expressions, node.left, enum_name, members, bindings, depth - 1) ||
               (node.kind == ExpressionKind.Binary &&
                isolated_enum_external(source, expressions, node.right, enum_name, members, bindings, depth - 1));
    }
    return false;
}

fn isolated_enum_issues(source: const u8[:], expressions: const Expression[:], item: const Declaration&,
                        bindings: HashTable<const u8[:], bool>&, issues: IsolatedIssue[>..]&) {
    let name = object_member_name(source, item.name);
    var members = HashTable<const u8[:], bool> {};
    var index = item.member_start;
    while index >= 0 {
        let member .= expressions[index];
        insert(members, object_member_name(source, member.token), false);
        index = member.right;
    }
    index = item.member_start;
    while index >= 0 {
        let member .= expressions[index];
        if isolated_enum_external(source, expressions, member.left, name, members, bindings) {
            insert(members, object_member_name(source, member.token), true);
            issues.push(IsolatedIssue { offset: member.token.start, code: 9020 });
        }
        index = member.right;
    }
}

struct ExpandoKey { owner: i64, key: Token }

fn isolated_file_issues(program: Program&, parsed: const ParsedFile&, source: const u8[:], issues: IsolatedIssue[>..]&) {
    let declarations = program.declarations[parsed.declarations.start..parsed.declarations.end];
    let statements = program.statements[parsed.statements.start..parsed.statements.end];
    let expressions = program.expressions[parsed.expressions.start..parsed.expressions.end];
    let parameters = program.parameters[parsed.parameters.start..parsed.parameters.end];
    let classes = program.local_classes[parsed.local_classes.start..parsed.local_classes.end];
    let specifiers = program.specifiers[parsed.specifiers.start..parsed.specifiers.end];
    var exports = HashTable<const u8[:], i64> {};
    var signatures = HashTable<const u8[:], i64> {};
    var functions = HashTable<const u8[:], i64> {};
    // Enum references are qualified, initialized constants are bare names.
    var enum_bindings = HashTable<const u8[:], bool> {};
    for &item, index in declarations {
        if item.namespace_owner >= 0 || item.class_member { continue; }
        if item.enum_declaration || (item.initializer >= 0 && !item.ambient && spells(source, item.keyword, "const")) {
            insert(enum_bindings, object_member_name(source, item.name), item.enum_declaration);
        }
        if item.export_list && !item.reexport {
            for &specifier in specifiers[item.export_start..item.export_end] {
                if !specifier.type_only { insert(exports, object_member_name(source, specifier.local), index); }
            }
        } else if item.function_declaration && item.overload_signature {
            insert(signatures, object_member_name(source, item.name), index);
        }
    }
    for &item, index in declarations {
        if item.namespace_owner >= 0 || item.class_member || item.executable_statement || item.export_list { continue; }
        let name = object_member_name(source, item.name);
        if parsed.is_module && !item.exported && !item.default_export && !contains(exports, name) { continue; }
        if item.enum_declaration {
            isolated_enum_issues(source, expressions, item, enum_bindings, issues);
        } else if item.class_declaration {
            if item.initializer < 0 { continue; }
            // Only a bare or dotted name can be copied to the declaration
            // without evaluating the base. Parentheses are significant here.
            var base = item.initializer;
            while expressions[base].kind == ExpressionKind.Property && !expressions[base].optional {
                base = expressions[base].left;
            }
            if expressions[base].kind != ExpressionKind.Leaf || expressions[base].token.kind != TokenKind.Identifier {
                issues.push(IsolatedIssue { offset: expression_start(expressions, item.initializer), code: 9021 });
            }
        } else if item.function_declaration {
            if !item.overload_signature && contains(signatures, name) { continue; }
            isolated_function_issues(source, statements, expressions, parameters, classes, item, -1, issues);
            insert(functions, name, index);
        } else if item.initializer >= 0 && item.type_start == item.type_end &&
                  !item.enum_declaration && !item.alias && !item.module_import && !item.namespace_declaration {
            let value = ungroup(expressions, item.initializer);
            let kind = expressions[value].kind;
            if kind == ExpressionKind.Class || kind == ExpressionKind.Array || kind == ExpressionKind.Object ||
               kind == ExpressionKind.ConstAssertion {
                isolated_inference(source, expressions, classes, value, issues);
            }
            if kind != ExpressionKind.Arrow { continue; }
            isolated_function_issues(source, statements, expressions, parameters, classes, item, value, issues);
            if spells(source, item.keyword, "const") { insert(functions, name, index); }
        }
    }
    // A direct computed name can pull a private variable into the declaration.
    // Check each such variable once, independent of the order of its uses.
    for issue in issues {
        if issue.key_identifier >= 0 {
            let key = expressions[issue.key_identifier].token;
            insert(exports, object_member_name(source, key), issue.key_identifier);
        }
    }
    for &item in declarations {
        if item.namespace_owner >= 0 || item.class_member || item.executable_statement || item.initializer < 0 ||
           item.type_start != item.type_end || item.binding_leaf || item.binding_pattern >= 0 { continue; }
        if !spells(source, item.keyword, "const") && !spells(source, item.keyword, "let") &&
           !spells(source, item.keyword, "var") { continue; }
        if parsed.is_module && !item.exported && !contains(exports, object_member_name(source, item.name)) { continue; }
        let value .= expressions[ungroup(expressions, item.initializer)];
        if value.kind == ExpressionKind.Binary || value.kind == ExpressionKind.Call {
            issues.push(IsolatedIssue { offset: item.name.start, code: 9010 });
        }
    }
    if functions.count == 0 { return; }
    // The declaration emitter creates one property per symbol, at its first write.
    var seen: ExpandoKey[>..] = [];
    for &item in declarations {
        if !item.executable_statement || item.namespace_owner >= 0 || item.body < 0 { continue; }
        let statement .= statements[item.body];
        if statement.kind != StatementKind.Assignment || statement.assignment_operator != '=' { continue; }
        let target .= expressions[ungroup(expressions, statement.child)];
        if target.kind != ExpressionKind.Property && target.kind != ExpressionKind.Element { continue; }
        let receiver .= expressions[ungroup(expressions, target.left)];
        if receiver.kind != ExpressionKind.Leaf || receiver.token.kind != TokenKind.Identifier { continue; }
        let owner = get(functions, object_member_name(source, receiver.token));
        if owner == null { continue; }
        var key = target.token;
        if target.kind == ExpressionKind.Element {
            if target.right < 0 { continue; }
            key = expressions[ungroup(expressions, target.right)].token;
            if key.kind != TokenKind.String && key.kind != TokenKind.Number { continue; }
        }
        var duplicate = false;
        for &prior in seen {
            if prior.owner == owner && object_member_name(source, prior.key) == object_member_name(source, key) {
                duplicate = true;
                break;
            }
        }
        if !duplicate {
            issues.push(IsolatedIssue { offset: receiver.token.start, code: 9023 });
            seen.push(ExpandoKey { owner: owner, key: key });
        }
        if key.kind == TokenKind.String { issues.push(IsolatedIssue { offset: receiver.token.start, code: 9013 }); }
    }
}

fn check_isolated_declarations(program: Program&) {
    for &parsed, index in program.parsed {
        let file = program.files[index];
        if !parsed.check_diagnostics || !emitted_input(program.paths, file) { continue; }
        let source = program.sources[parsed.source.start..parsed.source.end];
        var issues: IsolatedIssue[>..] = [];
        isolated_file_issues(program, parsed, source, issues);
        if issues.len == 0 { continue; }
        sort(issues) { a, b => a.offset < b.offset || (a.offset == b.offset && a.code > b.code) }
        let path = program.paths[file.start..file.end];
        var position = DiagnosticPosition { offset: 0, line: 1, column: 1 };
        var message = Diagnostics {};
        for issue in issues {
            advance_position(position, source, issue.offset);
            append_diagnostic_position(message, path, position);
            if issue.code == 9007 {
                message.text.append("TS9007: Function must have an explicit return type annotation with --isolatedDeclarations.\n");
            } else if issue.code == 9010 {
                message.text.append("TS9010: Variable must have an explicit type annotation with --isolatedDeclarations.\n");
            } else if issue.code == 9011 {
                message.text.append("TS9011: Parameter must have an explicit type annotation with --isolatedDeclarations.\n");
            } else if issue.code == 9013 {
                message.text.append("TS9013: Expression type can't be inferred with --isolatedDeclarations.\n");
            } else if issue.code == 9017 {
                message.text.append("TS9017: Only const arrays can be inferred with --isolatedDeclarations.\n");
            } else if issue.code == 9020 {
                message.text.append("TS9020: Enum member initializers must be computable without references to external symbols with --isolatedDeclarations.\n");
            } else if issue.code == 9021 {
                message.text.append("TS9021: Extends clause can't contain an expression with --isolatedDeclarations.\n");
            } else if issue.code == 9022 {
                message.text.append("TS9022: Inference from class expressions is not supported with --isolatedDeclarations.\n");
            } else if issue.code == 9038 {
                message.text.append("TS9038: Computed property names on class or object literals cannot be inferred with --isolatedDeclarations.\n");
            } else {
                message.text.append("TS9023: Assigning properties to functions without declaring them is not supported with --isolatedDeclarations. Add an explicit declaration for the properties assigned to this function.\n");
            }
        }
        let start = program.diagnostics.len;
        program.diagnostics.append(message.text);
        program.reports.push(FileReport { path: file, start: start, end: program.diagnostics.len });
        program.failed = true;
    }
}
