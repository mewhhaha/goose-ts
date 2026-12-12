// The parser appends each pattern member after its default and the whole
// pattern before the RHS. Only completed bindings can supply later defaults.
recursive fn completed_binding(expressions: const Expression[:], pattern: i64, name: i64, read: i64) -> bool {
    let node .= expressions[pattern];
    if node.kind == ExpressionKind.Leaf { return node.token.start == name && pattern < read; }
    if node.kind == ExpressionKind.BindingDefault {
        if expressions[node.left].kind == ExpressionKind.Leaf && pattern >= read { return false; }
        return completed_binding(expressions, node.left, name, read);
    }
    var member = node.left;
    while member >= 0 {
        let part .= expressions[member];
        if part.left >= 0 && completed_binding(expressions, part.left, name, read) { return true; }
        member = part.right;
    }
    return false;
}

fn earlier_binding(expressions: const Expression[:], pattern: i64, name: i64, read: i64) -> bool {
    return read < pattern && name < expressions[read].token.start && completed_binding(expressions, pattern, name, read);
}

fn binding_key_token(expressions: const Expression[:], item: const Expression&) -> Token {
    if item.alternate < 0 { return item.token; }
    let key .= expressions[ungroup(expressions, item.alternate)];
    if key.kind == ExpressionKind.Leaf && (key.token.kind == TokenKind.String || key.token.kind == TokenKind.Number) {
        return key.token;
    }
    return Token { kind: TokenKind.End, start: 0, end: 0, line_break: false };
}

fn missing_binding_member(checker: Checker&, source: const u8[:], path: const u8[:], token: Token, display: const u8[:]) {
    seek_diagnostic(checker, source, token.start);
    report_missing_property(checker.diagnostics, path, checker.position, object_member_name(source, token), display);
    checker.failed = true;
}

fn primitive_binding_member(checker: Checker&, source: const u8[:], path: const u8[:], token: Token, primitive: u8) {
    let name = object_member_name(source, token);
    if primitive == TYPE_NULL || primitive == TYPE_UNDEFINED {
        missing_binding_member(checker, source, path, token, primitive_name(primitive));
        return;
    }
    if object_prototype_property(name) || contains_sorted_name(primitive_members(primitive), name) { return; }
    let boxed = if primitive == TYPE_STRING { "String" } else if primitive == TYPE_NUMBER { "Number" }
                else if primitive == TYPE_BOOLEAN { "Boolean" } else { "" };
    if boxed.len == 0 || global_binding(checker, boxed).has_type || contains(checker.aliases, boxed) { return; }
    if primitive == TYPE_STRING && numeric_index_property(source, token) { return; }
    missing_binding_member(checker, source, path, token, boxed);
}

fn check_binding_member(checker: Checker&, source: const u8[:], path: const u8[:], annotation: Span, token: Token) {
    let name = object_member_name(source, token);
    let nodes = checker.type_members;
    let head .= nodes[annotation.start];
    if head.kind == TypeSyntaxKind.Name && annotation.start + 1 == annotation.end && !head.keyof {
        let primitive = annotation_member_type(source, head.token);
        if primitive != TYPE_UNKNOWN {
            primitive_binding_member(checker, source, path, token, primitive);
            return;
        }
        if spells(source, head.token, "unknown") {
            missing_binding_member(checker, source, path, token, if checker.strict_null_checks { "unknown" } else { "{}" });
            return;
        }
        if spells(source, head.token, "object") {
            if !object_prototype_property(name) { missing_binding_member(checker, source, path, token, "{}"); }
            return;
        }
    }
    if object_prototype_property(name) { return; }
    if head.kind == TypeSyntaxKind.Name && (head.end == annotation.end ||
       (head.end > annotation.start && head.end < annotation.end && nodes[head.end].intersection)) {
        check_composite_object_property(checker, source, path, checker.declarations, annotation, token, true);
        return;
    }
    var at = annotation.start;
    var missing = false;
    while at < annotation.end {
        let part .= nodes[at];
        if part.intersection || part.end <= at || part.end > annotation.end || part.base_end != part.end { return; }
        if part.kind == TypeSyntaxKind.Name && (spells(source, part.token, "undefined") || spells(source, part.token, "null")) {
            if !checker.strict_null_checks { return; }
            missing = true;
        } else {
            if part.kind != TypeSyntaxKind.Object && part.kind != TypeSyntaxKind.Name { return; }
            let presence, _ = object_property_presence(checker, source, checker.declarations,
                Span { start: at, end: part.end }, name, 12);
            if presence == PropertyPresence.Unknown { return; }
            if presence == PropertyPresence.Missing { missing = true; }
        }
        at = part.end;
    }
    if missing {
        var display = Diagnostics {};
        if append_jsx_prop_annotation(checker, source, checker.declarations, annotation, false, display) {
            missing_binding_member(checker, source, path, token, display.text);
        }
    }
}

fn check_binding_initializer(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                             pattern: i64, input: i64, context: Span) {
    let expressions = checker.expressions;
    if pattern < 0 || expressions[pattern].kind != ExpressionKind.Object { return; }
    var annotation = context;
    if annotation.start == annotation.end && input >= 0 {
        if !unrefined_object_receiver(checker, source, checker.declarations, expressions, owner, input) { return; }
        let receiver = ungroup(expressions, input);
        let kind = expressions[receiver].kind;
        let narrowed = (kind == ExpressionKind.Property || kind == ExpressionKind.Element) &&
                       narrowed_member_mask(checker, source, expressions, owner, receiver, TYPE_ALL, true) != TYPE_ALL;
        let first, last, _ = expression_annotation(checker, source, checker.declarations, expressions, owner, input);
        annotation = Span { start: first, end: last };
        if first == last {
            let value, named, frozen = const_literal_source(checker, source, expressions, owner, input);
            check_literal_binding(checker, source, path, owner, pattern, value, !named, frozen, kind != ExpressionKind.Satisfies, 16);
            return;
        }
        if narrowed && annotation_is_unknown(checker, source, annotation) { return; }
        if (!checker.strict_null_checks || narrowed) && checker.type_members[first].end < last {
            let single = nonnull_union_constituent(checker, source, annotation);
            if single.start < single.end { annotation = single; }
        }
    }
    check_object_binding_properties(checker, source, path, checker.declarations, expressions, pattern, annotation);
}

// For a fresh literal the binding pattern supplies an implied object type.
// Each default makes that property optional, and rest accepts additional keys.
recursive fn append_binding_target(checker: Checker&, source: const u8[:], pattern: i64,
                                   display: Diagnostics&, remaining: i64) -> bool {
    let expressions = checker.expressions;
    var next = expressions[pattern].left;
    if remaining == 0 || next < 0 { return false; }
    display.text.push('{');
    while next >= 0 {
        let item .= expressions[next];
        let key = binding_key_token(expressions, item);
        if key.kind == TokenKind.End || item.left < 0 || spells(source, item.token, "...") { return false; }
        display.text.push(' ');
        if !append_index_property_name(source, key, display) { return false; }
        let value .= expressions[item.left];
        if value.kind == ExpressionKind.BindingDefault {
            display.text.append("?: ");
            let initial .= expressions[ungroup(expressions, value.right)];
            if initial.kind != ExpressionKind.Leaf || !append_assignment_literal(source, initial.token, display) { return false; }
            if checker.strict_null_checks && !checker.exact_optional_property_types { display.text.append(" | undefined"); }
        } else if value.kind == ExpressionKind.Object {
            display.text.append(": ");
            if !append_binding_target(checker, source, item.left, display, remaining - 1) { return false; }
        } else if value.kind == ExpressionKind.Leaf { display.text.append(": any"); }
        else { return false; }
        display.text.push(';');
        next = item.right;
    }
    display.text.append(" }");
    return true;
}

fn append_binding_source(checker: Checker&, source: const u8[:], input: i64, frozen: bool, display: Diagnostics&) -> bool {
    let expressions = checker.expressions;
    if !frozen || expressions[input].left < 0 { return append_collection_source(checker, source, input, display); }
    var next = expressions[input].left;
    display.text.push('{');
    while next >= 0 {
        let item .= expressions[next];
        if item.left < 0 || item.alternate >= 0 { return false; }
        let value .= expressions[ungroup(expressions, item.left)];
        display.text.append(" readonly ");
        if !append_index_property_name(source, item.token, display) { return false; }
        display.text.append(": ");
        if value.kind != ExpressionKind.Leaf || !append_assignment_literal(source, value.token, display) { return false; }
        display.text.push(';');
        next = item.right;
    }
    display.text.append(" }");
    return true;
}

fn binding_contains_key(source: const u8[:], expressions: const Expression[:], pattern: i64, name: const u8[:]) -> bool {
    var next = expressions[pattern].left;
    while next >= 0 {
        let field .= expressions[next];
        let key = binding_key_token(expressions, field);
        if key.kind == TokenKind.End || object_member_name(source, key) == name { return true; }
        next = field.right;
    }
    return false;
}

recursive fn check_literal_binding(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                                   pattern: i64, input: i64, fresh: bool, frozen: bool, excess: bool, remaining: i64) {
    if remaining == 0 { return; }
    let expressions = checker.expressions;
    let value .= expressions[input];
    if value.kind != ExpressionKind.Object && value.kind != ExpressionKind.Leaf { return; }
    var next = expressions[pattern].left;
    while next >= 0 {
        let item .= expressions[next];
        next = item.right;
        if item.left < 0 || spells(source, item.token, "...") { continue; }
        let key = binding_key_token(expressions, item);
        if key.kind == TokenKind.End { continue; }
        if value.kind == ExpressionKind.Leaf {
            let primitive = if spells(source, value.token, "undefined") &&
                condition_truthiness(checker, source, expressions, owner, input) == 0 { TYPE_UNDEFINED }
                else { literal_type(source, value.token) };
            primitive_binding_member(checker, source, path, key, primitive);
            continue;
        }
        let name = object_member_name(source, key);
        let field = object_literal_property(source, expressions, value.left, name);
        let binding .= expressions[item.left];
        if field < 0 {
            if (fresh && binding.kind == ExpressionKind.BindingDefault) || object_prototype_property(name) { continue; }
            var display = Diagnostics {};
            if !append_binding_source(checker, source, input, frozen, display) { return; }
            missing_binding_member(checker, source, path, key, display.text);
        } else if binding.kind == ExpressionKind.Object {
            check_literal_binding(checker, source, path, owner, item.left, ungroup(expressions, field), fresh, frozen, excess, remaining - 1);
        }
    }
    if !fresh || !excess || value.kind != ExpressionKind.Object || value.left < 0 || has_object_rest_binding(source, expressions, pattern) { return; }
    var target = Diagnostics {};
    next = value.left;
    while next >= 0 {
        let item .= expressions[next];
        next = item.right;
        if item.alternate >= 0 || spells(source, item.token, "...") { continue; }
        let name = object_member_name(source, item.token);
        if binding_contains_key(source, expressions, pattern, name) { continue; }
        if target.text.len == 0 && !append_binding_target(checker, source, pattern, target, remaining) { return; }
        seek_diagnostic(checker, source, item.token.start);
        report_excess_property(checker.diagnostics, path, checker.position, name, target.text, "");
        checker.failed = true;
    }
}
