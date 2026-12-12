// Members of the boxed primitive interfaces, including the legacy HTML
// string methods. Object.prototype is common to all four interfaces.
let STRING_MEMBERS = "anchor at big blink bold charAt charCodeAt codePointAt concat endsWith fixed fontcolor fontsize includes indexOf isWellFormed italics lastIndexOf length link localeCompare match matchAll normalize padEnd padStart repeat replace replaceAll search slice small split startsWith strike sub substr substring sup toLocaleLowerCase toLocaleUpperCase toLowerCase toUpperCase toWellFormed trim trimEnd trimLeft trimRight trimStart";
let NUMBER_MEMBERS = "toExponential toFixed toPrecision";

fn primitive_members(types: u8) -> const u8[:] {
    if types == TYPE_STRING { return STRING_MEMBERS; }
    if types == TYPE_NUMBER { return NUMBER_MEMBERS; }
    return "";
}

fn primitive_suggestion(name: const u8[:], members: const u8[:]) -> const u8[:] {
    var closest = "";
    var distance = (name.len * 2 / 5 + 1) * 10;
    var index = 0;
    while index < members.len {
        let first = index;
        while index < members.len && members[index] != ' ' { index += 1; }
        let member = members[first..index];
        let score = property_spelling_distance(name, member, distance);
        if score < distance { distance = score; closest = member; }
        index += 1;
    }
    return closest;
}

fn primitive_enum_display(checker: Checker&, source: const u8[:], owner: i64, receiver: i64,
                          annotation: Span, display: Diagnostics&) -> bool {
    let expressions = checker.expressions;
    let node .= expressions[receiver];
    let init = if node.kind == ExpressionKind.Leaf {
        prior_variable_initializer(checker, source, expressions, owner, receiver, node.token.start, false)
    } else { receiver };
    if init >= 0 && (expressions[init].kind == ExpressionKind.Property || expressions[init].kind == ExpressionKind.Element) {
        let member = enum_member_reference(checker, source, expressions, owner, init);
        if member.found && !member.reverse {
            let definition = get(checker.enum_definitions, member.origin);
            if definition == null { return false; }
            append_enum_display(checker, definition, false, display.text, member.origin);
            display.text.push('.');
            let key = member_key(expressions, init);
            display.text.append(object_member_name(source, key));
            return true;
        }
    }
    let reference = enum_annotation_reference(checker, source, annotation);
    let definition = get(checker.enum_definitions, reference.origin);
    if definition == null { return false; }
    append_enum_display(checker, definition, false, display.text, reference.origin);
    return true;
}

fn check_primitive_member(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                          receiver: i64, actual: u8, token: Token) {
    let name = source[token.start..token.end];
    if object_prototype_property(name) { return; }
    let expressions = checker.expressions;
    let node .= expressions[receiver];
    var types = actual;
    var constraint = Span { start: 0, end: 0 };
    if types == TYPE_UNKNOWN {
        if node.kind != ExpressionKind.Leaf || node.token.kind != TokenKind.Identifier { return; }
        let first, last, _ = expression_annotation(checker, source, checker.declarations, expressions, owner, receiver);
        let parameter = if first < last { assignment_type_parameter(checker, source, first, last) } else { -1 };
        if parameter < 0 { return; }
        constraint = Span { start: parameter + 1, end: checker.type_members[parameter].base_end };
        if constraint.start >= constraint.end { return; }
        types = resolve_annotation(checker, source, checker.declarations, checker.type_members, constraint.start, constraint.end);
    }
    if types == TYPE_UNKNOWN || (types & ~(TYPE_STRING | TYPE_BOOLEAN | TYPE_NUMBER | TYPE_BIGINT)) != 0 { return; }
    let kinds: u8[4] = [TYPE_STRING, TYPE_NUMBER, TYPE_BIGINT, TYPE_BOOLEAN];
    let wrappers: const u8[:][4] = ["String", "Number", "BigInt", "Boolean"];
    var missing = TYPE_UNKNOWN;
    for i in kinds.len {
        let kind = kinds[i];
        if (types & kind) == 0 || contains_sorted_name(primitive_members(kind), name) { continue; }
        if global_binding(checker, wrappers[i]).has_type || contains(checker.aliases, wrappers[i]) { return; }
        missing = kind;
        break;
    }
    if missing == TYPE_UNKNOWN { return; }
    if node.kind == ExpressionKind.Leaf && node.token.kind == TokenKind.Identifier {
        let local = local_reference(checker, receiver);
        if local >= 0 && checker.locals[local].catch_parameter && !checker.unknown_catch { return; }
        if checker.has_enum_bindings {
            let init = prior_variable_initializer(checker, source, expressions, owner, receiver, node.token.start, false);
            if init >= 0 && contains(checker.enum_definitions, enum_value_origin(checker, source, expressions, owner, init)) { return; }
        }
    }
    // For composite receivers, the primitive mask can still include siblings
    // eliminated by an element or property guard.
    if missing != types {
        if node.kind != ExpressionKind.Leaf || node.token.kind != TokenKind.Identifier ||
           find_parameter(checker, source, checker.declarations[owner], source[node.token.start..node.token.end]) < 0 ||
           !unrefined_object_receiver(checker, source, checker.declarations, expressions, owner, receiver) { return; }
    }
    let first, last, _ = expression_annotation(checker, source, checker.declarations, expressions, owner, receiver);
    let annotation = Span { start: first, end: last };
    var display = Diagnostics {};
    let parameter = if first < last { assignment_type_parameter(checker, source, first, last) } else { -1 };
    let enum_type = checker.has_enum_bindings && primitive_enum_display(checker, source, owner, receiver,
                          if constraint.start < constraint.end { constraint } else { annotation }, display);
    if !enum_type && parameter >= 0 && missing == types {
        append_token(source, checker.type_members[parameter].token, display.text);
        if checker.type_members[parameter].base_end == parameter + 1 {
            display.text.append(" & ");
            append_type(display, types);
        }
    } else if !enum_type && !comparison_literal(checker, source, owner, receiver, annotation, display) {
        display.text.clear();
        append_type(display, types);
    }
    let suggestion = if missing == types { primitive_suggestion(name, primitive_members(missing)) } else { "" };
    seek_diagnostic(checker, source, token.start);
    report_missing_property(checker.diagnostics, path, checker.position, name, display.text, suggestion);
    if missing != types {
        checker.diagnostics.text.append("  Property '");
        checker.diagnostics.text.append(name);
        checker.diagnostics.text.append("' does not exist on type '");
        append_type(checker.diagnostics, missing);
        checker.diagnostics.text.append("'.\n");
    }
    checker.failed = true;
}
