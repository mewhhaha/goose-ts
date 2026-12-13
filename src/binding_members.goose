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
    if primitive == TYPE_NULL || primitive == TYPE_UNDEFINED || primitive == TYPE_VOID {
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

fn binding_input_is_any(checker: Checker&, source: const u8[:], owner: i64, input: i64) -> bool {
    let start, end, _ = expression_annotation(checker, source, checker.declarations, checker.expressions, owner, input);
    return start < end && untyped_annotation(checker, source, start, end, false);
}

fn check_class_pattern(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                       pattern: const Expression&, input: i64, annotation: Span) {
    if !checker.has_class_binding || pattern.left < 0 || owner < 0 { return; }
    let expressions = checker.expressions;
    var origin = -1;
    var static = false;
    if annotation.start < annotation.end {
        let annotated, _ = class_annotation_origin(checker, source, annotation.start, annotation.end);
        origin = annotated;
    } else if input >= 0 {
        let index = ungroup(expressions, input);
        let receiver .= expressions[index];
        if receiver.kind == ExpressionKind.Leaf && spells(source, receiver.token, "this") {
            let parent = class_this_owner(checker, source, expressions, owner);
            if parent < 0 { return; }
            origin = checker.declaration_base + parent;
            static = checker.declarations[owner].static_member;
        } else {
            origin = class_value_origin(checker, source, expressions, owner, index);
            static = origin >= 0;
            if !static {
                var context = annotation;
                let instance, _ = class_instance_origin(checker, source, expressions, owner, index, context, false, true);
                origin = instance;
            }
        }
    }
    if origin < 0 { return; }
    let interface = !static && checker.all_declarations[origin].interface_type;
    if !interface && (!checker.all_declarations[origin].class_declaration ||
       checker.all_declarations[origin].anonymous || !contains(checker.class_heritage, origin)) { return; }
    var next = pattern.left;
    while next >= 0 {
        let item .= expressions[next];
        next = item.right;
        if item.left < 0 || spells(source, item.token, "...") { continue; }
        let name = if item.alternate >= 0 { computed_context_name(checker, source, expressions, owner, item.alternate) }
                   else { object_member_name(source, item.token) };
        if name.len == 0 || object_prototype_property(name) { continue; }
        if interface {
            var budget = 32;
            check_interface_visibility(checker, source, path, item.token, owner, origin, name, budget);
            continue;
        }
        collect_class_members(checker, origin);
        var found = false;
        for member in checker.class_members[checker.class_members_range.start..checker.class_members_range.end] {
            if member.static_member != static || (member.name != name && !escaped_member_match(member.name, name)) { continue; }
            if member.visibility != 0 {
                check_member_visibility(checker, source, path, item.token, owner, origin, member, false);
            }
            found = true;
            break;
        }
        if found || static || !checker.class_members_complete || checker.all_declarations[origin].generic_count != 0 { continue; }
        if checker.has_class_indexes {
            let _, covered = class_index_type(checker, source, origin, static, TYPE_STRING, name);
            if covered { continue; }
        }
        seek_diagnostic(checker, source, item.token.start);
        report_missing_property(checker.diagnostics, path, checker.position, name, class_display_name(checker, origin));
        checker.failed = true;
    }
}

fn check_empty_binding(checker: Checker&, source: const u8[:], path: const u8[:],
                       offset: i64, types: u8, unknown: bool) {
    let nullish = if types == TYPE_VOID { TYPE_UNDEFINED } else { types & TYPE_NULLISH };
    if checker.strict_null_checks && nullish != 0 && types != TYPE_ALL {
        seek_diagnostic(checker, source, offset);
        report_nullish_object(checker.diagnostics, path, checker.position, nullish);
        checker.failed = true;
    } else if unknown {
        seek_diagnostic(checker, source, offset);
        report_unknown_receiver(checker.diagnostics, path, checker.position);
        checker.failed = true;
    }
}

fn check_binding_initializer(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                             pattern: i64, input: i64, context: Span) {
    let expressions = checker.expressions;
    if pattern < 0 { return; }
    let array = expressions[pattern].kind == ExpressionKind.Array;
    if !array && expressions[pattern].kind != ExpressionKind.Object { return; }
    // An empty binding still requires an object-coercible initializer.
    if expressions[pattern].left < 0 && input >= 0 {
        if binding_input_is_any(checker, source, owner, input) { return; }
        let types = check_expression(checker, source, "", checker.declarations, expressions, owner, input, false);
        let unknown = expression_has_unknown_type(checker, source, checker.declarations, expressions, owner, input) ||
                      unknown_binding_type(checker, source, checker.declarations, expressions,
                                           owner, ungroup(expressions, input)) == UnknownBindingType.Unknown;
        check_empty_binding(checker, source, path, expressions[pattern].token.start, types, unknown);
        return;
    }
    if array {
        check_tuple_pattern(checker, source, path, owner, pattern, input, context, true);
        return;
    }
    var part = expressions[pattern].left;
    while part >= 0 {
        let item .= expressions[part];
        part = item.right;
        if item.left < 0 || !spells(source, item.token, "...") || input < 0 { continue; }
        let annotated = context.start < context.end;
        if !annotated && binding_input_is_any(checker, source, owner, input) { continue; }
        let types = if annotated {
            resolve_annotation(checker, source, checker.declarations, checker.type_members, context.start, context.end)
        } else { check_expression(checker, source, "", checker.declarations, expressions, owner, input, false) };
        if (types != TYPE_UNKNOWN && types != TYPE_ALL) ||
           (annotated && annotation_is_unknown(checker, source, context)) ||
           (!annotated && expression_has_unknown_type(checker, source, checker.declarations, expressions, owner, input)) {
            seek_diagnostic(checker, source, expressions[item.left].token.start);
            report_invalid_object_rest(checker.diagnostics, path, checker.position);
            checker.failed = true;
        }
    }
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
            check_class_pattern(checker, source, path, owner, expressions[pattern], input, annotation);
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
    check_object_binding_properties(checker, source, path, checker.declarations, expressions, owner, pattern, annotation);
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

// Function types retain the source span of a binding pattern. Parse the
// pattern in isolation so its names remain local to the type signature.
fn signature_pattern(parser: Parser&, source: const u8[:], token: Token) -> i64 {
    let open = scan(source, token.start);
    parser.current = scan(source, open.end);
    if spells(source, open, "{") { return parse_object_binding(parser, source, open, false, false); }
    if spells(source, open, "[") { return parse_array_binding(parser, source, open, false, false); }
    return -1;
}

fn signature_uses_binding(source: const u8[:], members: const TypeSyntax[:], name: Token) -> bool {
    for &item in members {
        if item.kind == TypeSyntaxKind.Query && spells(source, item.token, source[name.start..name.end]) { return true; }
    }
    return false;
}

fn all_unused_renames(source: const u8[:], expressions: const Expression[:], root: i64, scope: const TypeSyntax[:]) -> bool {
    if expressions[root].kind != ExpressionKind.Object { return false; }
    var next = expressions[root].left;
    while next >= 0 {
        let item .= expressions[next];
        if item.left < 0 || spells(source, item.token, "...") { return false; }
        let target .= expressions[item.left];
        let value .= expressions[if target.kind == ExpressionKind.BindingDefault { target.left } else { item.left }];
        if value.kind != ExpressionKind.Leaf || value.token.start == item.token.start ||
           signature_uses_binding(source, scope, value.token) { return false; }
        next = item.right;
    }
    return true;
}

recursive fn check_signature_elements(checker: Checker&, source: const u8[:], path: const u8[:],
                                       expressions: const Expression[:], root: i64, scope: const TypeSyntax[:], implicit: bool) {
    let pattern .= expressions[root];
    var next = pattern.left;
    while next >= 0 {
        let item .= expressions[next];
        next = item.right;
        if item.left < 0 || spells(source, item.token, "...") { continue; }
        let target .= expressions[item.left];
        let initialized = target.kind == ExpressionKind.BindingDefault;
        let index = if initialized { target.left } else { item.left };
        let value .= expressions[index];
        if value.kind != ExpressionKind.Leaf {
            check_signature_elements(checker, source, path, expressions, index, scope, implicit);
            continue;
        }
        let name = value.token;
        let rename = pattern.kind == ExpressionKind.Object && item.token.start != name.start;
        if rename && !signature_uses_binding(source, scope, name) {
            var key = item.token;
            if item.alternate >= 0 {
                var part = scan(source, key.end);
                while part.start < name.start && part.kind != TokenKind.End {
                    if spells(source, part, "]") { key.end = part.end; }
                    part = scan(source, part.end);
                }
            }
            seek_diagnostic(checker, source, name.start);
            append_diagnostic_position(checker.diagnostics, path, checker.position);
            checker.diagnostics.text.append("TS2842: '");
            append_token(source, name, checker.diagnostics.text);
            checker.diagnostics.text.append("' is an unused renaming of '");
            append_token(source, key, checker.diagnostics.text);
            checker.diagnostics.text.append("'. Did you intend to use it as a type annotation?\n");
            checker.failed = true;
        } else if initialized {
            grammar_error_at(checker, source, path, name.start, 2371);
        }
        if implicit && !initialized {
            seek_diagnostic(checker, source, name.start);
            report_implicit_any_binding(checker.diagnostics, path, checker.position, source[name.start..name.end]);
            checker.failed = true;
        }
    }
}

fn check_signature_pattern(checker: Checker&, source: const u8[:], path: const u8[:], start: i64, index: i64) {
    let members = checker.type_members;
    let parameter .= members[index];
    var parser = Parser { current: parameter.token, list_keyword: parameter.token };
    let pattern = signature_pattern(parser, source, parameter.token);
    if pattern < 0 { return; }
    var end = parameter.end;
    for at in start..index {
        let parent .= members[at];
        if (parent.kind == TypeSyntaxKind.Function || parent.kind == TypeSyntaxKind.GenericFunction) &&
           parent.base_end >= parameter.end { end = parent.base_end; }
    }
    let scope = members[parameter.end..end];
    let implicit = checker.no_implicit_any && index + 1 < parameter.end && members[index + 1].kind == TypeSyntaxKind.ImplicitAny &&
                   !all_unused_renames(source, parser.expressions, pattern, scope);
    check_signature_elements(checker, source, path, parser.expressions, pattern, scope, implicit);
}
