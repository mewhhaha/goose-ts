// Members of the boxed primitive interfaces, including the legacy HTML
// string methods. Object.prototype is common to all four interfaces.
let STRING_MEMBERS = "anchor at big blink bold charAt charCodeAt codePointAt concat endsWith fixed fontcolor fontsize includes indexOf isWellFormed italics lastIndexOf length link localeCompare match matchAll normalize padEnd padStart repeat replace replaceAll search slice small split startsWith strike sub substr substring sup toLocaleLowerCase toLocaleUpperCase toLowerCase toUpperCase toWellFormed trim trimEnd trimLeft trimRight trimStart";
let NUMBER_MEMBERS = "toExponential toFixed toPrecision";

// Missing properties are displayed in declaration order. Exclude members
// inherited from Object, and count only augmentations in the selected libs.
fn missing_wrapper_members(checker: Checker&, path: const u8[:], supplied: const u8[:], expected: const u8[:]) {
    let names = if expected == "Number" { "toFixed toExponential toPrecision" } else { "charAt charCodeAt concat indexOf" };
    var missing: Span[4] = default<Span[4]>();
    var count = 0;
    var index = 0;
    while index < names.len {
        let start = index;
        while index < names.len && names[index] != ' ' { index += 1; }
        missing[count] = Span { start: start, end: index };
        count += 1;
        index += 1;
    }
    var remaining = 0;
    if expected == "String" {
        let libraries = checker.libraries;
        remaining = 19 - count;
        if (libraries & LIB_ES2015_CORE) != 0 { remaining += 19; }
        if (libraries & LIB_ITERABLE) != 0 { remaining += 1; }
        if (libraries & LIB_STRING_PAD) != 0 { remaining += 2; }
        if (libraries & LIB_STRING_TRIM) != 0 { remaining += 4; }
        if (libraries & LIB_STRING_MATCH_ALL) != 0 { remaining += 1; }
        if (libraries & LIB_STRING_REPLACE_ALL) != 0 { remaining += 1; }
        if (libraries & LIB_STRING_AT) != 0 { remaining += 1; }
        if (libraries & LIB_STRING_WELL_FORMED) != 0 { remaining += 2; }
    }
    report_missing_required_properties(checker.diagnostics, path, checker.position, supplied, expected, names,
                                       missing[..count], remaining);
    checker.failed = true;
}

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

fn check_parameter_member(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                          root: i64, token: Token, optional: bool) {
    let expressions = checker.expressions;
    let asserted = expressions[root].kind == ExpressionKind.NonNullAssertion;
    let receiver = if asserted { ungroup(expressions, expressions[root].left) } else { root };
    let node .= expressions[receiver];
    if node.kind != ExpressionKind.Leaf || node.token.kind != TokenKind.Identifier { return; }
    var first, last, initial = expression_annotation(checker, source, checker.declarations, expressions, owner, receiver);
    var origin = receiver;
    if first == last && initial >= 0 {
        origin = ungroup(expressions, initial);
        if expressions[origin].kind != ExpressionKind.Leaf || expressions[origin].token.kind != TokenKind.Identifier { return; }
        first, last, initial = expression_annotation(checker, source, checker.declarations, expressions, owner, origin);
    }
    if first >= last { return; }
    // Contextually typed callbacks may refer to a generic signature whose
    // parameter was instantiated by another argument at the call site.
    let subject = expressions[origin].token;
    let formal = arrow_parameter(checker, source, expressions, owner, source[subject.start..subject.end]);
    if formal >= 0 && expressions[formal].left == expressions[formal].alternate { return; }
    let annotation = Span { start: first, end: last };
    let nullable = checker.type_members[first].end < last;
    let selected = if nullable { nonnull_union_constituent(checker, source, annotation) } else { annotation };
    if selected.start + 1 != selected.end { return; }
    let parameter = assignment_type_parameter(checker, source, selected.start, selected.end);
    if parameter < 0 { return; }
    let constraint = Span { start: parameter + 1, end: checker.type_members[parameter].base_end };
    let name = source[token.start..token.end];
    var unconstrained = constraint.start == constraint.end;
    if !unconstrained {
        let head .= checker.type_members[constraint.start];
        let primitive = resolve_annotation(checker, source, checker.declarations, checker.type_members, constraint.start, constraint.end);
        if primitive != TYPE_UNKNOWN {
            check_primitive_member(checker, source, path, owner, receiver, primitive & ~TYPE_NULLISH, token, constraint);
            return;
        }
        if head.kind == TypeSyntaxKind.Object && head.end == constraint.end {
            let presence, _ = object_property_presence(checker, source, checker.declarations, constraint, name, 12);
            if presence != PropertyPresence.Missing { return; }
        } else {
            if head.kind != TypeSyntaxKind.Name || head.keyof || constraint.start + 1 != constraint.end { return; }
            unconstrained = spells(source, head.token, "unknown") || spells(source, head.token, "any");
            if !unconstrained && !spells(source, head.token, "object") { return; }
        }
    }
    // An instanceof guard, user predicate or property test can introduce
    // members beyond those guaranteed by the type parameter's constraint.
    var defined = optional || asserted || nullable;
    var possible = TYPE_NULLISH;
    var intersection = false;
    var object_guard = false;
    let sources: i64[2] = [receiver, origin];
    for i in sources.len {
        if i > 0 && origin == receiver { break; }
        let index = sources[i];
        let slot = saved_flow_slot(checker, source, checker.declarations[owner], expressions, index);
        if slot < 0 { continue; }
        let fact = flow_at(checker, slot, index);
        if fact.array || fact.class_origin >= 0 || fact.discriminant >= 0 { return; }
        var current = fact.value;
        while current >= 0 {
            let flow .= checker.flow_values[current];
            // Narrowings before a branch join need not hold on both paths.
            if flow.kind == FlowValueKind.Join { break; }
            if flow.kind != FlowValueKind.Narrow || flow.right != -1 || flow.guarded_key >= 0 { return; }
            if flow.structural {
                if flow.mask != TYPE_NULL { return; }
                object_guard = true;
                possible &= TYPE_NULL;
            } else if (flow.mask & TYPE_NULLISH) == 0 {
                defined = true;
                intersection = false;
            } else if flow.mask == (TYPE_ALL & ~TYPE_NULL) || flow.mask == (TYPE_ALL & ~(TYPE_UNDEFINED | TYPE_VOID)) {
                possible &= flow.mask;
                intersection = true;
            } else if (flow.mask & ~(TYPE_NULLISH | TYPE_VOID)) != 0 { return; }
            current = flow.left;
        }
    }
    let partial = if checker.strict_null_checks && unconstrained && !defined && possible != TYPE_NULLISH { possible } else { 0 };
    if partial != 0 { report_nullish_access(checker, source, path, expressions, receiver, partial); }
    if object_prototype_property(name) && (!unconstrained || defined || possible != TYPE_NULLISH || !checker.strict_null_checks) { return; }
    let nonnullable = checker.strict_null_checks && defined && unconstrained && !object_guard && !intersection;
    var display = Diagnostics {};
    if nonnullable { display.text.append("NonNullable<"); }
    append_token(source, checker.type_members[parameter].token, display.text);
    if nonnullable { display.text.push('>'); }
    else if object_guard { display.text.append(" & object"); }
    else if intersection && checker.strict_null_checks && unconstrained { display.text.append(" & {}"); }
    seek_diagnostic(checker, source, token.start);
    report_missing_property(checker.diagnostics, path, checker.position, name, display.text);
    checker.failed = true;
}

fn check_primitive_member(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                          receiver: i64, types: u8, token: Token, constraint: Span = Span { start: 0, end: 0 }) {
    let name = source[token.start..token.end];
    if object_prototype_property(name) { return; }
    let expressions = checker.expressions;
    let node .= expressions[receiver];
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
