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

// A default on a nested property cannot make the containing object defined.
// Only a default on the object pattern itself removes that possibility.
fn optional_binding_record(checker: Checker&, source: const u8[:], binding: i64, annotation: Span) -> bool {
    let nodes = checker.type_members;
    if !checker.strict_null_checks || annotation.start <= 0 || annotation.start >= annotation.end ||
       nodes[annotation.start - 1].kind != TypeSyntaxKind.ObjectProperty || !nodes[annotation.start - 1].optional ||
       checker.expressions[binding].kind != ExpressionKind.Object || checker.expressions[binding].left < 0 { return false; }
    let span = contextual_type_span(checker, source, annotation.start, annotation.end);
    if span.start >= span.end || nodes[span.start].end != span.end || nodes[span.start].base_end != span.end { return false; }
    if nodes[span.start].kind == TypeSyntaxKind.Object { return true; }
    if nodes[span.start].kind != TypeSyntaxKind.Name { return false; }
    let first, last = object_member_span(checker, source, checker.declarations, span.start, span.end, true);
    return first < last;
}

fn boxed_binding_name(checker: Checker&, primitive: u8) -> const u8[:] {
    if primitive == TYPE_STRING { return "String"; }
    if primitive == TYPE_NUMBER { return "Number"; }
    if primitive == TYPE_BOOLEAN { return "Boolean"; }
    if primitive == TYPE_BIGINT { return if standard_type(checker.libraries, "BigInt") { "BigInt" } else { "{}" }; }
    return "";
}

fn primitive_binding_member(checker: Checker&, source: const u8[:], path: const u8[:], token: Token, primitive: u8) {
    let name = object_member_name(source, token);
    if primitive == TYPE_NULL || primitive == TYPE_UNDEFINED || primitive == TYPE_VOID {
        missing_binding_member(checker, source, path, token, primitive_name(primitive));
        return;
    }
    if object_prototype_property(name) || contains_sorted_name(primitive_members(primitive), name) { return; }
    let boxed = boxed_binding_name(checker, primitive);
    if boxed.len == 0 || global_binding(checker, boxed).has_type || contains(checker.aliases, boxed) { return; }
    if primitive == TYPE_STRING && numeric_index_property(source, token) { return; }
    missing_binding_member(checker, source, path, token, boxed);
}

fn check_primitive_loop_pattern(checker: Checker&, source: const u8[:], path: const u8[:], first: i64, types: u8) {
    if types == TYPE_UNKNOWN || types == TYPE_ALL || types == TYPE_NEVER { return; }
    var actual = types;
    if !checker.strict_null_checks {
        actual &= ~TYPE_NULLISH;
        if actual == TYPE_UNKNOWN { actual = if (types & TYPE_NULL) != 0 { TYPE_NULL } else { TYPE_UNDEFINED }; }
    }
    var next = first;
    while next >= 0 {
        let item .= checker.expressions[next];
        next = item.right;
        if item.left < 0 || spells(source, item.token, "...") { continue; }
        let key = binding_key_token(checker.expressions, item);
        if key.kind == TokenKind.End { continue; }
        if (actual & (actual - 1)) == 0 {
            primitive_binding_member(checker, source, path, key, actual);
            continue;
        }
        let name = object_member_name(source, key);
        if (actual & (TYPE_NULLISH | TYPE_VOID)) == 0 && object_prototype_property(name) { continue; }
        var display = Diagnostics {};
        append_type(display, actual);
        missing_binding_member(checker, source, path, key, display.text);
    }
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

// Module bindings need a flow slot for typeof guards at rest reads.
fn mark_object_rest_source(checker: Checker&, source: const u8[:], pattern: i64, input: i64) {
    if input < 0 || !has_object_rest_binding(source, checker.expressions, pattern) { return; }
    let index = ungroup(checker.expressions, input);
    let value .= checker.expressions[index];
    if value.kind != ExpressionKind.Leaf || local_reference(checker, index) >= 0 { return; }
    let symbol = get(checker.symbols, source[value.token.start..value.token.end]);
    if symbol == null { return; }
    let declaration .= checker.declarations[symbol];
    if declaration.ambient || declaration.assignment_assertion >= 0 {
        checker.values[symbol].object_rest_source = true;
    }
}

fn invalid_declared_rest_source(checker: Checker&, source: const u8[:], owner: i64, index: i64) -> bool {
    let value .= checker.expressions[index];
    if value.kind != ExpressionKind.Leaf { return false; }
    let name = source[value.token.start..value.token.end];
    if local_reference(checker, index) < 0 && find_parameter(checker, source, checker.declarations[owner], name) < 0 {
        let symbol = get(checker.symbols, name);
        if symbol == null { return false; }
        let declaration .= checker.declarations[symbol];
        // A module variable with an initializer or a pending assignment
        // gets its current type from the write, not the declared union.
        if !declaration.ambient && declaration.assignment_assertion < 0 { return false; }
    }
    return unrefined_object_receiver(checker, source, checker.declarations, checker.expressions, owner, index) &&
           invalid_object_spread(checker, source, owner, index, TYPE_UNKNOWN);
}

fn binding_input_is_any(checker: Checker&, source: const u8[:], owner: i64, input: i64) -> bool {
    let start, end, _ = expression_annotation(checker, source, checker.declarations, checker.expressions, owner, input);
    return start < end && untyped_annotation(checker, source, start, end, false);
}

fn check_class_pattern(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                       pattern: const Expression&, input: i64, annotation: Span, abstract_only: bool = false) {
    if !checker.has_class_binding || pattern.left < 0 || owner < 0 { return; }
    let expressions = checker.expressions;
    var origin = -1;
    var static = false;
    let index = if input >= 0 { ungroup(expressions, input) } else { -1 };
    let this_receiver = index >= 0 && expressions[index].kind == ExpressionKind.Leaf &&
                        spells(source, expressions[index].token, "this");
    if abstract_only && (!this_receiver || class_this_owner(checker, source, expressions, owner) < 0) { return; }
    if annotation.start < annotation.end {
        let annotated, _ = class_annotation_origin(checker, source, annotation.start, annotation.end);
        origin = annotated;
    } else if input >= 0 {
        if this_receiver {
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
    if (interface && abstract_only) || (!interface && (!checker.all_declarations[origin].class_declaration ||
       checker.all_declarations[origin].anonymous || !contains(checker.class_heritage, origin))) { return; }
    var next = pattern.left;
    while next >= 0 {
        let item .= expressions[next];
        next = item.right;
        if item.left < 0 || spells(source, item.token, "...") { continue; }
        let name = if item.alternate >= 0 { computed_context_name(checker, source, expressions, owner, item.alternate) }
                   else { object_member_name(source, item.token) };
        let prototype = object_prototype_property(name);
        if name.len == 0 || (prototype && (!this_receiver || static || interface)) { continue; }
        if interface {
            var budget = 32;
            check_interface_visibility(checker, source, path, item.token, owner, origin, name, budget);
            continue;
        }
        collect_class_members(checker, origin);
        var found = false;
        for member in checker.class_members[checker.class_members_range.start..checker.class_members_range.end] {
            if member.static_member != static || (member.name != name && !escaped_member_match(member.name, name)) { continue; }
            if this_receiver {
                check_abstract_instance_property(checker, source, path, owner, item.token, member);
            }
            if !abstract_only && !prototype && member.visibility != 0 {
                check_member_visibility(checker, source, path, item.token, owner, origin, member, false);
            }
            found = true;
            break;
        }
        if found || static || prototype || abstract_only || !checker.class_members_complete || checker.all_declarations[origin].generic_count != 0 { continue; }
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

// An object arm can erase the primitive mask of a conditional expression.
// Combine just the nullish parts for destructuring, respecting the union
// rules for any and unknown before testing object coercibility.
recursive fn empty_object_input(checker: Checker&, source: const u8[:], owner: i64,
                                input: i64, remaining: i64) -> u8, bool {
    let expressions = checker.expressions;
    let index = ungroup(expressions, input);
    let item .= expressions[index];
    if item.kind == ExpressionKind.Conditional && remaining > 0 {
        let left, unknown_left = empty_object_input(checker, source, owner, item.right, remaining - 1);
        let right, unknown_right = empty_object_input(checker, source, owner, item.alternate, remaining - 1);
        if left == TYPE_ALL || right == TYPE_ALL { return TYPE_ALL, false; }
        if unknown_left || unknown_right { return TYPE_UNKNOWN, true; }
        return left | right, false;
    }
    let first, last, _ = expression_annotation(checker, source, checker.declarations, expressions, owner, index);
    if first < last && (untyped_annotation(checker, source, first, last, false) ||
       jsx_union_is_any(checker, source, contextual_type_span(checker, source, first, last))) { return TYPE_ALL, false; }
    if expression_has_unknown_type(checker, source, checker.declarations, expressions, owner, index) ||
       unknown_binding_type(checker, source, checker.declarations, expressions, owner, index) == UnknownBindingType.Unknown {
        return TYPE_UNKNOWN, true;
    }
    let types = check_expression(checker, source, "", checker.declarations, expressions, owner, index, false);
    if types == TYPE_VOID { return TYPE_UNDEFINED, false; }
    if types == TYPE_ALL { return TYPE_ALL, false; }
    if types != TYPE_UNKNOWN { return types & TYPE_NULLISH, false; }
    // A concrete object initializer narrows a nullable annotation without
    // adding a primitive bit. Check the reaching value before the annotation.
    if item.kind == ExpressionKind.Leaf && item.token.kind == TokenKind.Identifier && first < last {
        let slot = saved_flow_slot(checker, source, checker.declarations[owner], expressions, index);
        var flow = if slot >= 0 { flow_at(checker, slot, index).value } else { -1 };
        while flow >= 0 && checker.flow_values[flow].kind == FlowValueKind.Narrow { flow = checker.flow_values[flow].left; }
        let initial = reaching_initializer(checker, source, owner, index, slot, flow);
        if initial >= 0 && (expressions[initial].kind == ExpressionKind.Object ||
                            expressions[initial].kind == ExpressionKind.Array) { return TYPE_UNKNOWN, false; }
    }
    return expression_nullish_type(checker, source, checker.declarations, expressions, owner, index, true), false;
}

fn check_empty_object_input(checker: Checker&, source: const u8[:], path: const u8[:],
                            owner: i64, offset: i64, input: i64) {
    if !checker.strict_null_checks { return; }
    let types, unknown = empty_object_input(checker, source, owner, input, 16);
    check_empty_binding(checker, source, path, offset, types, unknown);
}

// Async iteration also accepts a synchronous iterator. A plain Iterator
// promises a next method, but need not itself be iterable.
fn non_iterable_annotation(checker: Checker&, source: const u8[:], annotation: Span, asynchronous: bool) -> bool {
    if annotation.start >= annotation.end { return false; }
    let nodes = checker.type_members;
    let head .= nodes[annotation.start];
    if head.keyof || head.end != annotation.end || head.base_end != head.end { return false; }
    if head.kind == TypeSyntaxKind.Generic {
        let name = source[head.token.start..head.token.end];
        return (contains_sorted_name("AsyncIterator Iterator Promise PromiseLike", name) ||
                (!asynchronous && contains_sorted_name("AsyncGenerator AsyncIterable AsyncIterableIterator", name))) &&
               unshadowed_standard_type(checker, source, head.token);
    }
    if head.kind != TypeSyntaxKind.Object { return false; }
    var index = annotation.start + 1;
    while index < annotation.end {
        let field .= nodes[index];
        if iterator_member(checker, source, field) || (asynchronous && iterator_member(checker, source, field, true)) {
            if !field.optional {
                let method = callable_annotation(checker, source, index + 1, field.end);
                if method.returns.start >= method.returns.end { return false; }
                var required = false;
                var parameter = method.parameters.start;
                while parameter < method.parameters.end {
                    let item .= nodes[parameter];
                    if !item.optional && !item.rest && !spells(source, item.token, "this") { required = true; }
                    parameter = item.end;
                }
                if !required && resolve_annotation(checker, source, checker.declarations, nodes,
                                                   method.returns.start, method.returns.end) == TYPE_UNKNOWN { return false; }
            }
        }
        index = field.end;
    }
    return true;
}

fn check_array_binding_annotation(checker: Checker&, source: const u8[:], path: const u8[:],
                                  offset: i64, annotation: Span, ambient: bool = false) {
    if (checker.libraries & LIB_ITERABLE) == 0 || annotation.start >= annotation.end { return; }
    let nodes = checker.type_members;
    let head .= nodes[annotation.start];
    var types = resolve_annotation(checker, source, checker.declarations, nodes, annotation.start, annotation.end);
    if ambient && types != TYPE_UNKNOWN && checker.strict_null_checks {
        types &= ~(TYPE_NULLISH | TYPE_VOID);
        if types == TYPE_UNKNOWN { types = TYPE_NEVER; }
    }
    var invalid = (types & ~(TYPE_STRING | TYPE_NULLISH)) != 0 ||
                  (checker.strict_null_checks && (types & TYPE_NULLISH) != 0);
    if non_iterable_annotation(checker, source, annotation, false) {
        invalid = true;
    } else if annotation.start + 1 == annotation.end && head.kind == TypeSyntaxKind.Name {
        let name = source[head.token.start..head.token.end];
        invalid = invalid || contains_sorted_name("Boolean Number Object Symbol object symbol unknown", name);
    } else if checker.strict_null_checks && !ambient {
        let part = nonnull_union_constituent(checker, source, annotation);
        if part.start < part.end && !untyped_annotation(checker, source, part.start, part.end, false) { invalid = true; }
    }
    if !invalid { return; }
    var display = Diagnostics {};
    if types != TYPE_UNKNOWN && (ambient || literal_type(source, head.token) == TYPE_UNKNOWN) { append_type(display, types); }
    else if head.kind == TypeSyntaxKind.Name && annotation.start + 1 == annotation.end && types == TYPE_UNKNOWN {
        if ambient && spells(source, head.token, "unknown") { display.text.append("{}"); }
        else { append_token(source, head.token, display.text); }
    } else if !append_jsx_prop_annotation(checker, source, checker.declarations, annotation, false, display) { return; }
    seek_diagnostic(checker, source, offset);
    report_non_iterable(checker.diagnostics, path, checker.position, display.text, false);
    checker.failed = true;
}

fn check_undefined_pattern(checker: Checker&, source: const u8[:], path: const u8[:], pattern: i64) {
    let expressions = checker.expressions;
    let target .= expressions[pattern];
    if target.kind == ExpressionKind.Array {
        if (checker.libraries & LIB_ITERABLE) == 0 { return; }
        seek_diagnostic(checker, source, target.token.start);
        report_non_iterable(checker.diagnostics, path, checker.position, "undefined", false);
        checker.failed = true;
    } else if target.kind == ExpressionKind.Object {
        var index = target.left;
        if index < 0 { check_empty_binding(checker, source, path, target.token.start, TYPE_UNDEFINED, false); }
        while index >= 0 {
            let part .= expressions[index];
            let key = binding_key_token(expressions, part);
            if key.kind != TokenKind.End && !spells(source, key, "...") {
                missing_binding_member(checker, source, path, key, "undefined");
            }
            index = part.right;
        }
    }
}

fn check_binding_initializer(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                             pattern: i64, input: i64, context: Span, argument: bool = false) {
    let expressions = checker.expressions;
    if pattern < 0 { return; }
    let array = expressions[pattern].kind == ExpressionKind.Array;
    if !array && expressions[pattern].kind != ExpressionKind.Object { return; }
    if array && context.start < context.end {
        check_array_binding_annotation(checker, source, path, expressions[pattern].token.start, context);
        if !argument && input >= 0 {
            let value .= expressions[ungroup(expressions, input)];
            if value.kind == ExpressionKind.Array {
                check_tuple_literal(checker, source, path, context, value.left, expressions[pattern].token.start, owner);
            }
        }
    }
    // An empty binding still requires an object-coercible initializer.
    if expressions[pattern].left < 0 && input >= 0 {
        if !array && context.start < context.end {
            let types = resolve_annotation(checker, source, checker.declarations, checker.type_members, context.start, context.end);
            check_empty_binding(checker, source, path, expressions[pattern].token.start, types, annotation_is_unknown(checker, source, context));
            return;
        }
        if !array {
            check_empty_object_input(checker, source, path, owner, expressions[pattern].token.start, input);
            return;
        }
        if binding_input_is_any(checker, source, owner, input) { return; }
        let types = check_expression(checker, source, "", checker.declarations, expressions, owner, input, false);
        let unknown = expression_has_unknown_type(checker, source, checker.declarations, expressions, owner, input) ||
                      unknown_binding_type(checker, source, checker.declarations, expressions,
                                           owner, ungroup(expressions, input)) == UnknownBindingType.Unknown;
        check_empty_binding(checker, source, path, expressions[pattern].token.start, types, unknown);
        return;
    }
    if array {
        let widen = !argument && context.start == context.end && checker.no_implicit_any && !checker.strict_null_checks;
        check_tuple_pattern(checker, source, path, owner, pattern, input, context, true, false, widen);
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
        // The primitive mask alone cannot distinguish an object from a
        // mixed union, an intersection or a constrained indexed access.
        // Consult the spread rules for unrefined bindings only. A guard
        // or assignment may already have removed the non-object members.
        let value = ungroup(expressions, input);
        if (types != TYPE_UNKNOWN && types != TYPE_ALL) ||
           (annotated && annotation_is_unknown(checker, source, context)) ||
           (!annotated && unknown_input(checker, source, owner, input)) ||
           (!annotated && types == TYPE_UNKNOWN && invalid_declared_rest_source(checker, source, owner, value)) {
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
            check_literal_binding(checker, source, path, owner, pattern, value, !named && !argument,
                                  frozen, !argument && kind != ExpressionKind.Satisfies, 16);
            return;
        }
        if narrowed && annotation_is_unknown(checker, source, annotation) { return; }
        if (!checker.strict_null_checks || narrowed) && checker.type_members[first].end < last {
            let single = nonnull_union_constituent(checker, source, annotation);
            if single.start < single.end { annotation = single; }
        }
    }
    if context.start < context.end && input >= 0 {
        check_class_pattern(checker, source, path, owner, expressions[pattern], input, context, true);
    }
    check_object_binding_properties(checker, source, path, checker.declarations, expressions, owner, pattern, annotation);
}

fn resolved_binding_key(checker: Checker&, source: const u8[:], owner: i64, item: const Expression&) -> Token {
    let expressions = checker.expressions;
    let direct = binding_key_token(expressions, item);
    if direct.kind != TokenKind.End { return direct; }
    let input = ungroup(expressions, item.alternate);
    var value, _, _ = const_literal_source(checker, source, expressions, owner, input);
    if value == input && expressions[input].kind == ExpressionKind.Leaf {
        let prior = prior_variable_initializer(checker, source, expressions, owner, input, expressions[input].token.start, false);
        if prior >= 0 && expressions[prior].kind == ExpressionKind.ConstAssertion {
            value = ungroup(expressions, expressions[prior].left);
        }
    }
    let literal .= expressions[value];
    if literal.kind == ExpressionKind.Leaf &&
       (literal.token.kind == TokenKind.String || literal.token.kind == TokenKind.Number) { return literal.token; }
    return direct;
}

// Assignment patterns use the write type of the existing variable. A
// default makes the key optional without changing that write type.
fn append_assignment_binding_type(checker: Checker&, source: const u8[:], owner: i64,
                                  destination: i64, display: Diagnostics&) -> bool {
    let index = assignment_operand(checker.expressions, destination);
    let leaf .= checker.expressions[index];
    if leaf.kind != ExpressionKind.Leaf || leaf.token.kind != TokenKind.Identifier { return false; }
    let name = source[leaf.token.start..leaf.token.end];
    let local = local_reference(checker, index);
    var span = Span { start: 0, end: 0 };
    var initializer = -1;
    if local >= 0 {
        let binding .= checker.locals[local];
        if binding.binding_root >= 0 { return false; }
        if binding.mutable {
            span = Span { start: binding.type_start, end: binding.type_end };
            initializer = binding.initializer;
        }
    } else {
        if arrow_parameter(checker, source, checker.expressions, owner, name) >= 0 { return false; }
        let parameter = find_parameter(checker, source, checker.declarations[owner], name);
        if parameter >= 0 {
            let formal .= checker.parameters[parameter];
            if formal.optional || formal.rest { return false; }
            span = Span { start: formal.type_start, end: formal.type_end };
            initializer = formal.default_value;
        } else {
            let symbol = flow_value_binding(checker, source, checker.declarations[owner], name);
            if symbol < 0 { return false; }
            let binding .= checker.declarations[symbol];
            if !spells(source, binding.keyword, "var") && !spells(source, binding.keyword, "let") { return false; }
            span = Span { start: binding.type_start, end: binding.type_end };
            initializer = binding.initializer;
        }
    }
    if span.start >= span.end {
        if initializer < 0 { display.text.append("any"); return true; }
        let value .= checker.expressions[ungroup(checker.expressions, initializer)];
        if value.kind != ExpressionKind.Leaf { return false; }
        let types = literal_type(source, value.token);
        if types == TYPE_UNKNOWN || (types & TYPE_NULLISH) != 0 { return false; }
        append_type(display, types);
        return true;
    }
    if signature_atom(checker, span) {
        let token = checker.type_members[span.start].token;
        if literal_type(source, token) != TYPE_UNKNOWN { return append_assignment_literal(source, token, display); }
        if primitive_type(source, token) == TYPE_UNKNOWN && !spells(source, token, "unknown") &&
           !spells(source, token, "any") && !spells(source, token, "object") { return false; }
        append_token(source, token, display.text);
        return true;
    }
    var types = TYPE_UNKNOWN;
    for i in span.start..span.end {
        let part .= checker.type_members[i];
        let primitive = primitive_type(source, part.token);
        if part.kind != TypeSyntaxKind.Name || part.end != i + 1 || part.keyof || part.intersection ||
           primitive == TYPE_UNKNOWN || (!checker.strict_null_checks && (primitive & TYPE_NULLISH) != 0) { return false; }
        types |= primitive;
    }
    append_type(display, types);
    return true;
}

// For a fresh literal the binding pattern supplies an implied object type.
// Each default makes that property optional, and rest accepts additional keys.
recursive fn append_binding_target(checker: Checker&, source: const u8[:], owner: i64, pattern: i64,
                                   display: Diagnostics&, remaining: i64, assignment: bool = false,
                                   parameter: bool = false) -> bool {
    let expressions = checker.expressions;
    var next = expressions[pattern].left;
    if assignment && next < 0 { display.text.append("{}"); return true; }
    if remaining == 0 || next < 0 { return false; }
    display.text.push('{');
    while next >= 0 {
        let item .= expressions[next];
        let key = resolved_binding_key(checker, source, owner, item);
        if key.kind == TokenKind.End || item.left < 0 || spells(source, item.token, "...") { return false; }
        if assignment {
            var prior = expressions[pattern].left;
            while prior >= 0 && prior != next {
                let earlier .= expressions[prior];
                if object_member_name(source, earlier.token) == object_member_name(source, key) { break; }
                prior = earlier.right;
            }
            if prior != next { next = item.right; continue; }
        }
        display.text.push(' ');
        if !append_index_property_name(source, key, display) { return false; }
        let value .= expressions[item.left];
        if assignment {
            let optional = assignment_default(source, value);
            display.text.append(if optional { "?: " } else { ": " });
            let target = if optional { value.left } else { item.left };
            if !append_assignment_binding_type(checker, source, owner, target, display) { return false; }
        } else if value.kind == ExpressionKind.BindingDefault {
            display.text.append("?: ");
            let index = ungroup(expressions, value.right);
            let initial .= expressions[index];
            let optional = checker.strict_null_checks && !checker.exact_optional_property_types;
            if initial.kind == ExpressionKind.Arrow {
                if index >= checker.arrow_return_types.len { return false; }
                if optional { display.text.push('('); }
                let attribute = JsxAttributeType { part: index, types: TYPE_UNKNOWN,
                    result: checker.arrow_return_types[index].types,
                    result_any: deferred_binding_return(checker, source, initial, true) };
                if !append_jsx_inferred_arrow(checker, source, checker.declarations, expressions, index, attribute, display) { return false; }
                if optional { display.text.push(')'); }
            } else if parameter && initial.kind == ExpressionKind.Leaf {
                let types = literal_type(source, initial.token);
                if types == TYPE_UNKNOWN || (types & TYPE_NULLISH) != 0 { return false; }
                append_type(display, types);
            } else if initial.kind != ExpressionKind.Leaf || !append_assignment_literal(source, initial.token, display) { return false; }
            if optional { display.text.append(" | undefined"); }
        } else if value.kind == ExpressionKind.Object {
            display.text.append(": ");
            if !append_binding_target(checker, source, owner, item.left, display, remaining - 1) { return false; }
        } else if value.kind == ExpressionKind.Leaf { display.text.append(": any"); }
        else { return false; }
        display.text.push(';');
        next = item.right;
    }
    display.text.append(" }");
    return true;
}

fn binding_source_property(checker: Checker&, source: const u8[:], owner: i64, input: i64, key: const u8[:]) -> i64 {
    let expressions = checker.expressions;
    let object .= expressions[input];
    var next = object.left;
    while next >= 0 {
        if spells(source, expressions[next].token, "...") {
            var fields: PickLiteralMember[>..<] = [];
            if !collect_pick_members(checker, source, expressions, owner, object, fields) { return -1; }
            for field in fields {
                if object_member_name(source, field.token) == key { return field.value; }
            }
            return -1;
        }
        next = expressions[next].right;
    }
    return object_literal_property(source, expressions, object.left, key);
}

fn append_binding_source(checker: Checker&, source: const u8[:], owner: i64, input: i64, frozen: bool,
                         display: Diagnostics&, assignment: i64 = -1) -> bool {
    let expressions = checker.expressions;
    if !frozen || expressions[input].left < 0 {
        if assignment < 0 && append_collection_source(checker, source, input, display) { return true; }
        if display.text.len != 0 { return false; }
        var fields: PickLiteralMember[>..<] = [];
        if !collect_pick_members(checker, source, expressions, owner, expressions[input], fields) { return false; }
        display.text.push('{');
        for field in fields {
            let value = literal_assignment_field(checker, source, field.value);
            if value.types == TYPE_UNKNOWN { return false; }
            display.text.push(' ');
            if !append_index_property_name(source, field.token, display) { return false; }
            // A default on the left also makes a matching literal property
            // optional in the source type shown for a missing sibling.
            if assignment >= 0 {
                let key = object_member_name(source, field.token);
                let target = object_literal_property(source, expressions, expressions[assignment].left, key);
                if target >= 0 && assignment_default(source, expressions[target]) { display.text.push('?'); }
            }
            display.text.append(": ");
            append_assignment_array(checker, source, display, AssignmentArray { types: value.types, array: value.array });
            display.text.push(';');
        }
        if fields.len > 0 { display.text.push(' '); }
        display.text.push('}');
        return true;
    }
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

fn binding_contains_key(checker: Checker&, source: const u8[:], owner: i64, pattern: i64, name: const u8[:]) -> bool {
    let expressions = checker.expressions;
    var next = expressions[pattern].left;
    while next >= 0 {
        let field .= expressions[next];
        let key = resolved_binding_key(checker, source, owner, field);
        if key.kind == TokenKind.End || object_member_name(source, key) == name { return true; }
        next = field.right;
    }
    return false;
}

// An invalid call or addition can yield the error type (displayed as any).
// Do not treat every unknown expression as an error: valid calls can have
// results that are not represented by the primitive mask.
fn binding_key_is_any(checker: Checker&, source: const u8[:], owner: i64, input: i64) -> bool {
    let nodes = checker.expressions;
    let key .= nodes[input];
    if key.kind == ExpressionKind.Binary && spells(source, key.token, "+") {
        let left = check_expression(checker, source, "", checker.declarations, nodes, owner, key.left, false);
        let right = check_expression(checker, source, "", checker.declarations, nodes, owner, key.right, false);
        return object_addend(checker, source, owner, key, left, right) >= 0;
    }
    if key.kind != ExpressionKind.Call || key.construct { return false; }
    let target = ungroup(nodes, key.left);
    let callee .= nodes[target];
    let actual = check_expression(checker, source, "", checker.declarations, nodes, owner, target, false);
    if actual == TYPE_STRING || actual == TYPE_NUMBER || actual == TYPE_BOOLEAN { return true; }
    if untyped_call_value(checker, source, checker.declarations, nodes, owner, target, 16, false, false) { return true; }
    if callee.kind != ExpressionKind.Property { return false; }
    let receiver = check_expression(checker, source, "", checker.declarations, nodes, owner, callee.left, false);
    if receiver != TYPE_STRING && receiver != TYPE_NUMBER { return false; }
    let boxed = if receiver == TYPE_STRING { "String" } else { "Number" };
    let name = object_member_name(source, callee.token);
    return !global_binding(checker, boxed).has_type && !contains(checker.aliases, boxed) &&
           !object_prototype_property(name) && !contains_sorted_name(primitive_members(receiver), name);
}

fn check_symbol_binding(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                        annotation: Span, key: i64) -> bool {
    let input = ungroup(checker.expressions, key);
    let symbol = symbol_source(checker, source, owner, input);
    if symbol == SymbolSource.None { return false; }
    let view = resolve_declared_type(checker, DeclaredType {
        file: checker.file_id, syntax: annotation, owner: checker.declaration_base + owner,
    });
    if view.file < 0 || view.syntax.start >= view.syntax.end { return false; }
    if view.nominal {
        if !checker.all_declarations[view.owner].interface_type { return false; }
    } else {
        let head .= declared_type_members(checker, view.file)[view.syntax.start];
        if head.kind != TypeSyntaxKind.Object || head.base_end != view.syntax.end { return false; }
    }
    // Neither a number nor a string index accepts a symbol. Look up the
    // specific symbol property and inherited symbol indexes first.
    let name = object_member_name(source, checker.expressions[input].token);
    if contextual_symbol_member(checker, view, symbol, name).file < 0 {
        invalid_index_key(checker, source, path, expression_start(checker.expressions, key),
                          if unique_symbol_source(symbol) { "unique symbol" } else { "symbol" });
    }
    return true;
}

// A widened computed name contributes no known property to an inferred
// binding pattern. A lone such element therefore indexes the empty type.
fn dynamic_binding_element(checker: Checker&, source: const u8[:], owner: i64, pattern: i64) -> i64 {
    let nodes = checker.expressions;
    if pattern < 0 || nodes[pattern].kind != ExpressionKind.Object || nodes[pattern].left < 0 { return -1; }
    let index = nodes[pattern].left;
    let item .= nodes[index];
    if item.right >= 0 || item.alternate < 0 || item.left < 0 ||
       nodes[item.left].kind != ExpressionKind.Leaf { return -1; }
    let input = ungroup(nodes, item.alternate);
    let key .= nodes[input];
    if key.kind != ExpressionKind.Leaf && key.kind != ExpressionKind.Property { return -1; }
    if resolved_binding_key(checker, source, owner, item).kind != TokenKind.End ||
       computed_context_name(checker, source, nodes, owner, input).len > 0 { return -1; }
    let first, last, _ = expression_annotation(checker, source, checker.declarations, nodes, owner, input);
    if first + 1 == last {
        let token = checker.type_members[first].token;
        if token.kind == TokenKind.String || token.kind == TokenKind.Number { return -1; }
    }
    return index;
}

fn check_inferred_binding_index(checker: Checker&, source: const u8[:], path: const u8[:],
                                owner: i64, pattern: i64) -> bool {
    let index = dynamic_binding_element(checker, source, owner, pattern);
    if index < 0 { return false; }
    let before = checker.diagnostics.text.len;
    check_computed_binding(checker, source, path, owner, checker.expressions[index],
                           Span { start: 0, end: 0 }, -1, false, "{}");
    return before < checker.diagnostics.text.len;
}

fn check_computed_binding(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                          item: const Expression&, annotation: Span, value: i64, frozen: bool = false,
                          catch_receiver: const u8[:] = "") {
    let expressions = checker.expressions;
    let input = ungroup(expressions, item.alternate);
    var types = check_expression(checker, source, "", checker.declarations, expressions, owner, input, false);
    if types == TYPE_UNKNOWN && expressions[input].kind == ExpressionKind.Property && !expressions[input].optional {
        let access .= expressions[input];
        let first, last, _ = expression_annotation(checker, source, checker.declarations, expressions, owner, input);
        if first + 1 == last && spells(source, checker.type_members[first].token, "any") &&
           (catch_receiver.len > 0 || (annotation.start + 1 == annotation.end &&
            checker.type_members[annotation.start].kind == TypeSyntaxKind.Object)) {
            invalid_index_key(checker, source, path, expression_start(expressions, input), "any");
            return;
        }
        let prior = prior_variable_initializer(checker, source, expressions, owner, access.left, access.token.start, false);
        if first == last && prior >= 0 && expressions[prior].kind == ExpressionKind.Object {
            let property = object_literal_property(source, expressions, expressions[prior].left, object_member_name(source, access.token));
            if property >= 0 && expressions[property].kind == ExpressionKind.Leaf {
                types = literal_type(source, expressions[property].token);
            }
        }
    }
    if types == TYPE_UNKNOWN && expressions[input].kind == ExpressionKind.Call {
        let callee = ungroup(expressions, expressions[input].left);
        let prior = prior_variable_initializer(checker, source, expressions, owner, callee, expressions[callee].token.start, false);
        if prior >= 0 && expressions[prior].kind == ExpressionKind.Arrow && !expressions[prior].async_function {
            types = simple_arrow_result(checker, source, expressions[prior]);
        }
    }
    if types == TYPE_UNKNOWN {
        let fields = checker.type_members;
        if annotation.start < annotation.end {
            if check_symbol_binding(checker, source, path, owner, annotation, item.alternate) { return; }
            if fields[annotation.start].kind != TypeSyntaxKind.Object || fields[annotation.start].end != annotation.end ||
               select_object_index(checker, source, checker.declarations, fields, TYPE_STRING, false, "",
                                   annotation.start + 1, annotation.end) >= 0 { return; }
        } else if value < 0 || expressions[value].kind != ExpressionKind.Object { return; }
        if binding_key_is_any(checker, source, owner, input) {
            invalid_index_key(checker, source, path, expression_start(expressions, item.alternate), "any");
        }
        return;
    }
    if (types & ~(TYPE_STRING | TYPE_NUMBER)) != 0 { return; }
    var resolved = resolved_binding_key(checker, source, owner, item);
    if resolved.kind == TokenKind.End {
        let first, last, _ = expression_annotation(checker, source, checker.declarations, expressions, owner, input);
        if first + 1 == last {
            let token = checker.type_members[first].token;
            if token.kind == TokenKind.String || token.kind == TokenKind.Number { resolved = token; }
        }
    }
    let key = if resolved.kind != TokenKind.End { object_member_name(source, resolved) }
              else { computed_context_name(checker, source, expressions, owner, input) };
    let annotated = annotation.start < annotation.end;
    let offset = expression_start(expressions, item.alternate);
    if catch_receiver.len > 0 && (resolved.kind != TokenKind.End || key.len > 0) {
        if checker.strict_null_checks || !object_prototype_property(key) {
            seek_diagnostic(checker, source, offset);
            report_missing_property(checker.diagnostics, path, checker.position, key, catch_receiver);
            checker.failed = true;
        }
        return;
    }
    if key.len > 0 {
        if !annotated && value >= 0 && expressions[value].kind == ExpressionKind.Object &&
           binding_source_property(checker, source, owner, value, key) < 0 && !object_prototype_property(key) {
            var display = Diagnostics {};
            if !append_binding_source(checker, source, owner, value, frozen, display) { return; }
            seek_diagnostic(checker, source, offset);
            report_missing_property(checker.diagnostics, path, checker.position, key, display.text);
            checker.failed = true;
        }
        return;
    }
    var object_type = false;
    var numeric = false;
    var boxed: u8[>..] = [];
    if annotated {
        let head .= checker.type_members[annotation.start];
        if head.end != annotation.end || head.keyof { return; }
        object_type = head.kind == TypeSyntaxKind.Object && head.base_end == head.end;
        if !object_type {
            let array = array_annotation_shape(checker, source, checker.declarations, annotation.start, annotation.end);
            if array.kind != InferenceShapeKind.Unknown {
                if augmented_array(checker, array.kind) { return; }
                numeric = true;
            } else {
                if head.kind != TypeSyntaxKind.Name || annotation.start + 1 != annotation.end { return; }
                let primitive = boxed_binding_name(checker, annotation_member_type(source, head.token));
                if primitive.len == 0 {
                    let name = source[head.token.start..head.token.end];
                    if boxed_primitive(name).len == 0 || !unshadowed_standard_type(checker, source, head.token) { return; }
                    boxed.append(name);
                } else { boxed.append(primitive); }
                if global_binding(checker, boxed[..]).has_type || contains(checker.aliases, boxed[..]) { return; }
                numeric = boxed[..] == "String";
            }
        }
    } else if catch_receiver.len == 0 && value >= 0 && expressions[ungroup(expressions, value)].kind == ExpressionKind.Leaf {
        let primitive = literal_type(source, expressions[ungroup(expressions, value)].token);
        let name = boxed_binding_name(checker, primitive);
        if name.len == 0 || global_binding(checker, name).has_type || contains(checker.aliases, name) { return; }
        boxed.append(name);
        numeric = primitive == TYPE_STRING;
    } else if catch_receiver.len == 0 && (value < 0 || expressions[value].kind != ExpressionKind.Object) { return; }
    for kind in [TYPE_NUMBER, TYPE_STRING] {
        if (types & kind) == 0 || (numeric && kind == TYPE_NUMBER) { continue; }
        if object_type && select_object_index(checker, source, checker.declarations, checker.type_members,
                                               kind, false, "", annotation.start + 1, annotation.end) >= 0 { continue; }
        var display = Diagnostics {};
        if catch_receiver.len > 0 { display.text.append(catch_receiver); }
        else if boxed.len > 0 { display.text.append(boxed); }
        else if annotated {
            if !append_jsx_prop_annotation(checker, source, checker.declarations, annotation, false, display) { return; }
        } else if !append_binding_source(checker, source, owner, value, frozen, display) { return; }
        seek_diagnostic(checker, source, offset);
        append_diagnostic_position(checker.diagnostics, path, checker.position);
        checker.diagnostics.text.append("TS2537: Type '");
        checker.diagnostics.text.append(display.text);
        checker.diagnostics.text.append("' has no matching index signature for type '");
        append_type(checker.diagnostics, kind);
        checker.diagnostics.text.append("'.\n");
        checker.failed = true;
    }
}

// A single spread distributes over a union. The binding must be present
// on every branch, and the diagnostic displays the copied object types.
fn check_union_spread_binding(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                              input: i64, key: Token) -> bool {
    let expressions = checker.expressions;
    let object .= expressions[input];
    if object.kind != ExpressionKind.Object || object.left < 0 { return false; }
    let spread .= expressions[object.left];
    if spread.right >= 0 || spread.left < 0 || !spells(source, spread.token, "...") { return false; }
    let receiver = ungroup(expressions, spread.left);
    if expressions[receiver].kind != ExpressionKind.Leaf ||
       !unrefined_object_receiver(checker, source, checker.declarations, expressions, owner, receiver) { return false; }
    let first, last, initial = expression_annotation(checker, source, checker.declarations, expressions, owner, receiver);
    if first < 0 || first >= last || initial >= 0 { return false; }
    let union = contextual_type_span(checker, source, first, last);
    let nodes = checker.type_members;
    if union.start >= union.end || nodes[union.start].end >= union.end { return false; }
    let name = object_member_name(source, key);
    var missing = false;
    var branches: i64[>..<] = [];
    var index = union.start;
    while index < union.end {
        let branch .= nodes[index];
        if branch.intersection || branch.end <= index || branch.end > union.end ||
           (branch.kind != TypeSyntaxKind.Object && branch.kind != TypeSyntaxKind.Name) { return false; }
        branches.push(index);
        index = branch.end;
    }
    // Named constituents precede anonymous objects in the displayed union.
    // The latter retain their source order after the spread.
    sort(branches) { a, b =>
        if nodes[a].kind != nodes[b].kind { nodes[a].kind == TypeSyntaxKind.Name }
        else if nodes[a].kind == TypeSyntaxKind.Object { a < b }
        else { compare(object_member_name(source, nodes[a].token), object_member_name(source, nodes[b].token)) < 0 }
    }
    var display = Diagnostics {};
    for at in branches {
        let branch .= nodes[at];
        let start, end = object_member_span(checker, source, checker.declarations, at, branch.end);
        if start >= end { return false; }
        var found = false;
        var next = start;
        while next < end {
            let field .= nodes[next];
            if field.kind != TypeSyntaxKind.ObjectProperty || field.end <= next || field.end > end { return false; }
            if object_member_name(source, field.token) == name { found = true; }
            next = field.end;
        }
        if !found { missing = true; }
        if display.text.len > 0 { display.text.append(" | "); }
        if !append_jsx_object_annotation(checker, source, checker.declarations, Span { start: start, end: end },
                                         display, 8, false, true) { return false; }
    }
    if missing { missing_binding_member(checker, source, path, key, display.text); }
    return true;
}

// The diagnostic names the property's declaration, preferring a static
// spelling when the same key also occurs as a computed property.
fn binding_excess_name(checker: Checker&, source: const u8[:], owner: i64, first: i64,
                       item: const Expression&) -> const u8[:] {
    let expressions = checker.expressions;
    var selected = item.token;
    let key, symbol, known = literal_binding_key(checker, source, owner, item, "", null);
    if known && !symbol {
        var cursor = first;
        while cursor >= 0 {
            let other .= expressions[cursor];
            cursor = other.right;
            if spells(source, other.token, "...") { continue; }
            let name, unique, bound = literal_binding_key(checker, source, owner, other, "", null);
            if !bound || unique || name != key { continue; }
            if other.alternate < 0 { return source[other.token.start..other.token.end]; }
            if other.token.start < selected.start { selected = other.token; }
        }
    }
    var depth = 1;
    var token = selected;
    let value .= expressions[item.left];
    while depth > 0 {
        token = scan(source, token.end);
        if token.kind == TokenKind.End ||
           (value.kind != ExpressionKind.ObjectMethod && token.start >= value.token.start) { return ""; }
        if spells(source, token, "[") { depth += 1; }
        if spells(source, token, "]") { depth -= 1; }
    }
    return source[selected.start..token.end];
}

recursive fn check_literal_binding(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                                   pattern: i64, input: i64, fresh: bool, frozen: bool, excess: bool, remaining: i64,
                                   assignment: bool = false) {
    if remaining == 0 { return; }
    let expressions = checker.expressions;
    let value .= expressions[input];
    if value.kind == ExpressionKind.Array && fresh && !frozen && !assignment &&
       expressions[pattern].kind == ExpressionKind.Object && !augmented_array(checker) {
        // An object binding selects named members from the array. Numeric
        // keys use its index signature, independently of the array length.
        var display = Diagnostics {};
        if value.left < 0 && !checker.strict_null_checks { display.text.append("undefined[]"); }
        else if !append_nested_array(checker, source, value.left, false, display, false, true) { return; }
        var part = expressions[pattern].left;
        while part >= 0 {
            let item .= expressions[part];
            part = item.right;
            if item.left < 0 || item.alternate >= 0 || item.token.kind != TokenKind.Identifier ||
               assignment_default(source, expressions[item.left]) { continue; }
            let name = object_member_name(source, item.token);
            if object_prototype_property(name) || contains_sorted_name(ARRAY_MEMBERS, name) { continue; }
            missing_binding_member(checker, source, path, item.token, display.text);
        }
        return;
    }
    if value.kind != ExpressionKind.Object && value.kind != ExpressionKind.Leaf { return; }
    // check_assignment_pattern already projects primitives and checks
    // computed keys while validating each write, including nested ones.
    if assignment && value.kind != ExpressionKind.Object { return; }
    var next = expressions[pattern].left;
    while next >= 0 {
        let item .= expressions[next];
        next = item.right;
        if item.left < 0 || spells(source, item.token, "...") { continue; }
        let key = binding_key_token(expressions, item);
        if key.kind == TokenKind.End {
            if !assignment && (!fresh || !assignment_default(source, expressions[item.left])) {
                check_computed_binding(checker, source, path, owner, item, Span { start: 0, end: 0 }, input, frozen);
            }
            continue;
        }
        if value.kind == ExpressionKind.Leaf {
            let primitive = if spells(source, value.token, "undefined") &&
                condition_truthiness(checker, source, expressions, owner, input) == 0 { TYPE_UNDEFINED }
                else { literal_type(source, value.token) };
            primitive_binding_member(checker, source, path, key, primitive);
            continue;
        }
        let name = object_member_name(source, key);
        let field = binding_source_property(checker, source, owner, input, name);
        let binding .= expressions[item.left];
        if field < 0 {
            if object_prototype_property(name) { continue; }
            if !frozen && check_union_spread_binding(checker, source, path, owner, input, key) { continue; }
            if fresh && assignment_default(source, binding) { continue; }
            var display = Diagnostics {};
            // A spread or computed key can prevent rendering the source type.
            // Excess properties still have a target supplied by the pattern.
            if !append_binding_source(checker, source, owner, input, frozen, display,
                                      if assignment { pattern } else { -1 }) { continue; }
            missing_binding_member(checker, source, path, key, display.text);
        } else if binding.kind == ExpressionKind.Object {
            check_literal_binding(checker, source, path, owner, item.left, ungroup(expressions, field),
                                  fresh, frozen, excess, remaining - 1, assignment);
        }
    }
    if !fresh || !excess || value.kind != ExpressionKind.Object || value.left < 0 || has_object_rest_binding(source, expressions, pattern) { return; }
    var target = Diagnostics {};
    next = value.left;
    while next >= 0 {
        let item .= expressions[next];
        next = item.right;
        if item.left < 0 || spells(source, item.token, "...") { continue; }
        var name = source[item.token.start..item.token.end];
        if item.alternate >= 0 {
            var normalized: u8[>..] = [];
            if append_literal_name(checker, source, owner, item, normalized) {
                if binding_contains_key(checker, source, owner, pattern, normalized) { continue; }
            } else {
                let key, symbol, known = constant_property_key(checker, source, owner, item.alternate);
                if known && !symbol && binding_contains_key(checker, source, owner, pattern, key) { continue; }
            }
            name = binding_excess_name(checker, source, owner, value.left, item);
            if name.len == 0 { continue; }
        } else if binding_contains_key(checker, source, owner, pattern, object_member_name(source, item.token)) { continue; }
        if target.text.len == 0 && !append_binding_target(checker, source, owner, pattern, target, remaining, assignment) { return; }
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
                                       expressions: const Expression[:], root: i64, scope: const TypeSyntax[:],
                                       implicit: bool, owner: i64 = -1) {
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
            check_signature_elements(checker, source, path, expressions, index, scope, implicit, owner);
            continue;
        }
        let name = value.token;
        if owner >= 0 { check_strict_identifier(checker, source, path, owner, name, true); }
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
    let annotation = Span { start: index + 1, end: parameter.end };
    let setter = parameter.setter_binding_start >= 0;
    let token = if setter { scan(source, parameter.setter_binding_start) } else { parameter.token };
    if source[token.start] == '[' {
        check_array_binding_annotation(checker, source, path, token.start, annotation);
    }
    var parser = Parser { current: token, list_keyword: token };
    let pattern = signature_pattern(parser, source, token);
    if pattern < 0 { return; }
    var end = parameter.end;
    for at in start..index {
        let parent .= members[at];
        if (parent.kind == TypeSyntaxKind.Function || parent.kind == TypeSyntaxKind.GenericFunction) &&
           parent.base_end >= parameter.end { end = parent.base_end; }
    }
    let scope = if setter { members[annotation.start..annotation.end] } else { members[parameter.end..end] };
    let implicit = checker.no_implicit_any && parameter.kind != TypeSyntaxKind.PairedSetter &&
                   index + 1 < parameter.end && members[index + 1].kind == TypeSyntaxKind.ImplicitAny &&
                   (checker.typescript || !all_unused_renames(source, parser.expressions, pattern, scope));
    check_signature_elements(checker, source, path, parser.expressions, pattern, scope, implicit);
    if annotation.start >= annotation.end { return; }
    if parser.expressions[pattern].kind == ExpressionKind.Array && members[annotation.start].kind == TypeSyntaxKind.Tuple {
        let length = fixed_tuple_length(members, annotation);
        var display = Diagnostics {};
        if length >= 0 && append_tuple_diagnostic(checker, source, annotation, display) {
            report_tuple_pattern_bounds(checker, source, path, parser.expressions, parser.expressions[pattern].left, length, display);
        }
    }
    if parser.expressions[pattern].kind == ExpressionKind.Object {
        var element = parser.expressions[pattern].left;
        while element >= 0 {
            let member .= parser.expressions[element];
            if member.alternate < 0 && !spells(source, member.token, "...") {
                check_binding_member(checker, source, path, annotation, member.token);
            }
            element = member.right;
        }
    }
}
