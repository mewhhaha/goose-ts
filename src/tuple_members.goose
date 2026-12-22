enum TupleSpread { Unknown, Invalid, Variadic, Array }

recursive fn append_tuple_diagnostic(checker: Checker&, source: const u8[:], tuple: Span,
                                      display: Diagnostics&, remaining: i64 = 20) -> bool {
    if remaining <= 0 { return false; }
    let nodes = checker.type_members;
    if nodes[tuple.start].end == tuple.end && spells(source, nodes[tuple.start].token, "readonly") { display.text.append("readonly "); }
    display.text.push('[');
    var at = tuple.start + 1;
    while at < tuple.end {
        let item .= nodes[at];
        if item.end <= at + 1 { return false; }
        if at > tuple.start + 1 { display.text.append(", "); }
        if item.rest { display.text.append("..."); }
        let member .= nodes[at + 1];
        let labeled = item.token.start != member.token.start && item.token.kind == TokenKind.Identifier;
        if labeled {
            append_token(source, item.token, display.text);
            display.text.append(if item.optional { "?: " } else { ": " });
        }
        let optional = item.optional && checker.strict_null_checks && !checker.exact_optional_property_types;
        if !labeled && optional { display.text.push('('); }
        let span = Span { start: at + 1, end: item.end };
        let named = if member.kind == TypeSyntaxKind.Name && member.end == item.end {
            get(checker.aliases, source[member.token.start..member.token.end])
        } else { null };
        if member.kind == TypeSyntaxKind.Tuple && member.base_end == item.end {
            if !append_tuple_diagnostic(checker, source, span, display, remaining - 1) { return false; }
            if optional { display.text.append(" | undefined"); }
        } else if named != null && checker.declarations[named].enum_declaration {
            append_token(source, member.token, display.text);
            if optional { display.text.append(" | undefined"); }
        } else if primitive_constraint(source, nodes, span.start, span.end) {
            let types = resolve_annotation(checker, source, checker.declarations, nodes, span.start, span.end);
            if types == TYPE_UNKNOWN { return false; }
            append_type(display, if optional { union_types(types, TYPE_UNDEFINED) } else { types });
        } else if !append_jsx_prop_annotation(checker, source, checker.declarations, span, optional, display, remaining - 1) {
            return false;
        }
        if !labeled && optional { display.text.push(')'); }
        if !labeled && item.optional { display.text.push('?'); }
        at = item.end;
    }
    display.text.push(']');
    return true;
}

// A numeric property is absent from a tuple union only when every
// arm is fixed and the position is beyond even the longest one.
fn fixed_tuple_union_length(checker: Checker&, source: const u8[:], annotation: Span, resolved: Span) -> i64 {
    let members = checker.type_members;
    if annotation.start + 1 != annotation.end || members[annotation.start].kind != TypeSyntaxKind.Name ||
       members[annotation.start].token.kind != TokenKind.Identifier || resolved.start >= resolved.end ||
       members[resolved.start].end >= resolved.end { return -1; }
    var length = 0;
    var at = resolved.start;
    while at < resolved.end {
        let arm .= members[at];
        if arm.intersection || arm.keyof || arm.end <= at || arm.end > resolved.end { return -1; }
        let tuple = contextual_type_span(checker, source, at, arm.end);
        if tuple.start >= tuple.end || members[tuple.start].kind != TypeSyntaxKind.Tuple ||
           members[tuple.start].base_end != tuple.end || members[tuple.start].keyof { return -1; }
        let size = fixed_tuple_length(members, tuple);
        if size < 0 { return -1; }
        length = max(length, size);
        at = arm.end;
    }
    return length;
}

// An initializer or a guard may narrow a union to a single tuple, which
// requires a tuple-length diagnostic instead of a missing property.
fn unrefined_tuple_union(checker: Checker&, source: const u8[:], owner: i64, input: i64) -> bool {
    if input < 0 || owner < 0 { return false; }
    let expressions = checker.expressions;
    let root = ungroup(expressions, input);
    let read .= expressions[root];
    if read.kind != ExpressionKind.Leaf || read.token.kind != TokenKind.Identifier ||
       local_reference(checker, root) >= 0 ||
       !unrefined_object_receiver(checker, source, checker.declarations, expressions, owner, root) { return false; }
    let name = source[read.token.start..read.token.end];
    if find_parameter(checker, source, checker.declarations[owner], name) >= 0 { return true; }
    let symbol = module_value_reference(checker, source, expressions, owner, root);
    return symbol >= 0 && checker.declarations[symbol].ambient;
}

fn report_tuple_union_index(checker: Checker&, path: const u8[:], name: const u8[:], position: i64) {
    var label = Diagnostics {};
    format(label.text, position);
    report_missing_property(checker.diagnostics, path, checker.position, label.text, name);
    checker.failed = true;
}

struct TupleKeyError { label: Span, missing: bool }

fn check_tuple_type_index(checker: Checker&, source: const u8[:], path: const u8[:], index: i64) {
    let members = checker.type_members;
    let head .= members[index];
    let suffix = head.base_end;
    if head.keyof || suffix <= index || suffix + 2 > head.end || members[suffix].kind != TypeSyntaxKind.IndexSuffix { return; }
    let keys = members[suffix].end;
    var numeric = false;
    var literal = false;
    for at in suffix + 1..keys {
        let item .= members[at];
        if item.kind != TypeSyntaxKind.Name || item.end != at + 1 || item.intersection || spells(source, item.token, "any") { return; }
        numeric = numeric || spells(source, item.token, "number");
        literal = literal || item.token.kind == TokenKind.Number || item.token.kind == TokenKind.String;
    }
    if !literal { return; }
    let tuple = contextual_type_span(checker, source, index, suffix);
    if keys == suffix + 2 {
        let bound = fixed_tuple_union_length(checker, source, Span { start: index, end: suffix }, tuple);
        let key = members[suffix + 1].token;
        let position = tuple_index_position(source, key);
        if bound >= 0 && position >= bound {
            seek_diagnostic(checker, source, key.start);
            report_tuple_union_index(checker, path, object_member_name(source, head.token), position);
            return;
        }
    }
    if tuple.start >= tuple.end || members[tuple.start].kind != TypeSyntaxKind.Tuple ||
       members[tuple.start].base_end != tuple.end { return; }
    let length = fixed_tuple_length(members, tuple);
    if length < 0 { return; }
    var display = Diagnostics {};
    if head.kind == TypeSyntaxKind.Name { append_token(source, head.token, display.text); }
    else if !append_tuple_diagnostic(checker, source, tuple, display) { return; }
    var labels: u8[>..] = [];
    var errors: TupleKeyError[>..<] = [];
    var negative = false;
    for at in suffix + 1..keys {
        var key = members[at].token;
        let start = labels.len;
        if key.kind == TokenKind.String {
            let name = object_member_name(source, key);
            if !decimal_index_name(name) {
                if name == "-Infinity" { negative = true; continue; }
                if object_prototype_property(name) || contains_sorted_name(ARRAY_MEMBERS, name) || augmented_array(checker) { continue; }
                labels.append(name);
                errors.push(TupleKeyError { label: Span { start: start, end: labels.len }, missing: name != "NaN" && name != "Infinity" });
                continue;
            }
            key.start += 1;
            key.end -= 1;
        } else if key.kind != TokenKind.Number || numeric { continue; }
        let minus = source[key.start] == '-';
        if minus { key = scan(source, key.start + 1); }
        let number = read_enum_number(source, key);
        if !number.known { continue; }
        if minus && number.number > 0 { negative = true; continue; }
        if number.number < (length as f64) && number.number == ((number.number as i64) as f64) { continue; }
        emit_enum_number(number.number, labels);
        errors.push(TupleKeyError { label: Span { start: start, end: labels.len }, missing: false });
    }
    if !negative && errors.len == 0 { return; }
    let text = labels[..];
    sort(errors) { a, b =>
        (a.missing && !b.missing) || (a.missing == b.missing &&
            compare(text[a.label.start..a.label.end], text[b.label.start..b.label.end]) < 0)
    }
    seek_diagnostic(checker, source, members[suffix + 1].token.start);
    var previous = Span { start: 0, end: 0 };
    for error, ordinal in errors {
        let label = text[error.label.start..error.label.end];
        if ordinal > 0 && text[previous.start..previous.end] == label { continue; }
        previous = error.label;
        if error.missing { report_missing_property(checker.diagnostics, path, checker.position, label, display.text); }
        else { report_tuple_index_out_of_bounds(checker.diagnostics, path, checker.position, display.text, length, -1, label); }
    }
    if negative { report_negative_tuple_index(checker.diagnostics, path, checker.position); }
    checker.failed = true;
}

// A tuple assertion on a mutable initializer still fixes the declared length.
fn asserted_tuple(checker: Checker&, source: const u8[:], owner: i64, input: i64) -> Span, i64 {
    let expressions = checker.expressions;
    let index = ungroup(expressions, input);
    let value .= expressions[index];
    let prior = prior_variable_initializer(checker, source, expressions, owner, index, value.token.start, false);
    if prior >= 0 && expressions[prior].kind == ExpressionKind.TypeAssertion {
        let assertion .= expressions[prior];
        let tuple = contextual_type_span(checker, source, assertion.type_start, assertion.type_end);
        if tuple.start < tuple.end && checker.type_members[tuple.start].kind == TypeSyntaxKind.Tuple {
            return Span { start: assertion.type_start, end: assertion.type_end }, -1;
        }
    }
    let assertion .= expressions[if prior >= 0 { prior } else { index }];
    if assertion.kind == ExpressionKind.ConstAssertion {
        let array = ungroup(expressions, assertion.left);
        if expressions[array].kind == ExpressionKind.Array { return Span { start: 0, end: 0 }, array; }
    }
    return Span { start: 0, end: 0 }, -1;
}

recursive fn binding_tuple_literal(checker: Checker&, source: const u8[:], owner: i64, array: const Expression&,
                                   exact: bool, display: Diagnostics&, pattern: i64 = -1) -> i64 {
    let expressions = checker.expressions;
    var part = if pattern >= 0 { expressions[pattern].left } else { -1 };
    var length = 0;
    var next = array.left;
    display.text.push('[');
    while next >= 0 {
        let item .= expressions[next];
        if spells(source, item.token, "...") { return -1; }
        if length > 0 { display.text.append(", "); }
        if item.left < 0 {
            display.text.append("undefined");
        } else {
            let original .= expressions[ungroup(expressions, item.left)];
            let constant = original.kind == ExpressionKind.ConstAssertion;
            let index = ungroup(expressions, if constant { original.left } else { item.left });
            let value .= expressions[index];
            if value.kind == ExpressionKind.Array {
                let nested = if part >= 0 { expressions[part].left } else { -1 };
                let destructured = nested >= 0 && expressions[nested].kind == ExpressionKind.Array;
                if !destructured && !constant && !exact { return -1; }
                if !destructured { display.text.append("readonly "); }
                if binding_tuple_literal(checker, source, owner, value, exact || constant, display,
                                         if destructured { nested } else { -1 }) < 0 { return -1; }
            } else if value.kind != ExpressionKind.Leaf {
                return -1;
            } else if nullish_array_alternative(checker, source, owner, index) {
                append_token(source, value.token, display.text);
            } else if exact || constant {
                if !append_assignment_literal(source, value.token, display) { return -1; }
            } else {
                let types = literal_type(source, value.token);
                if types == TYPE_UNKNOWN { return -1; }
                append_type(display, types);
            }
        }
        length += 1;
        next = item.right;
        if part >= 0 { part = expressions[part].right; }
    }
    display.text.push(']');
    return length;
}

// Promise.all infers a mutable tuple for an inline array or a const
// assertion. A previously widened array instead has a union element type.
fn promise_result_index(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                        context: const ArrayCallbackContext&, token: Token, position: i64, report: bool) -> u8 {
    let expressions = checker.expressions;
    var next = expressions[context.promise_array].left;
    var length = 0;
    var selected = TYPE_UNDEFINED;
    var types = TYPE_NEVER;
    var display = Diagnostics {};
    display.text.push('[');
    while next >= 0 {
        let part .= expressions[next];
        if part.left < 0 || spells(source, part.token, "...") { return TYPE_UNKNOWN; }
        let item .= expressions[ungroup(expressions, part.left)];
        var value = item.token;
        if item.kind == ExpressionKind.Call && !item.construct && !item.optional && item.alternate == 1 &&
           item.type_arguments == 0 && !item.spread_arguments {
            let method .= expressions[ungroup(expressions, item.left)];
            if method.kind != ExpressionKind.Property || method.optional || !spells(source, method.token, "resolve") ||
               !standard_static_receiver(checker, source, checker.declarations, expressions, owner, method.left, "Promise") {
                return TYPE_UNKNOWN;
            }
            let operand .= expressions[ungroup(expressions, expressions[item.right].left)];
            if operand.kind != ExpressionKind.Leaf { return TYPE_UNKNOWN; }
            value = operand.token;
        } else if item.kind != ExpressionKind.Leaf { return TYPE_UNKNOWN; }
        let actual = literal_type(source, value);
        if actual == TYPE_UNKNOWN || (actual == TYPE_NULL && !checker.strict_null_checks) { return TYPE_UNKNOWN; }
        if length == position { selected = actual; }
        types = union_types(types, actual);
        if length > 0 { display.text.append(", "); }
        if context.promise_frozen && item.kind == ExpressionKind.Leaf {
            if !assignment_literal_text(source, value, display) { return TYPE_UNKNOWN; }
        } else { append_type(display, actual); }
        length += 1;
        next = part.right;
    }
    if !context.promise_tuple {
        if length == 0 { return TYPE_UNKNOWN; }
        return if checker.no_unchecked_indexed_access { types | TYPE_UNDEFINED } else { types };
    }
    if report && position >= length {
        display.text.push(']');
        seek_diagnostic(checker, source, token.start);
        report_tuple_index_out_of_bounds(checker.diagnostics, path, checker.position, display.text, length, position);
        checker.failed = true;
    }
    return selected;
}

fn check_frozen_tuple_index(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                           array: i64, key: i64) {
    let expressions = checker.expressions;
    let index .= expressions[key];
    let negative = negative_tuple_index(source, expressions, index);
    let position = tuple_index_position(source, index.token);
    if !negative && (index.kind != ExpressionKind.Leaf || position < 0) { return; }
    var display = Diagnostics {};
    display.text.append("readonly ");
    let length = binding_tuple_literal(checker, source, owner, expressions[array], true, display);
    if length < 0 || (!negative && position < length) { return; }
    seek_diagnostic(checker, source, expression_start(expressions, key));
    if negative {
        report_negative_tuple_index(checker.diagnostics, path, checker.position);
    } else {
        report_tuple_index_out_of_bounds(checker.diagnostics, path, checker.position, display.text, length, position);
    }
    checker.failed = true;
}

fn check_widened_binding(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                         target: i64, value: i64) {
    let expressions = checker.expressions;
    if value >= 0 {
        var index = ungroup(expressions, value);
        while expressions[index].kind == ExpressionKind.NonNullAssertion {
            index = ungroup(expressions, expressions[index].left);
        }
        if !nullish_array_alternative(checker, source, owner, index) { return; }
    }
    var binding = target;
    if expressions[target].kind == ExpressionKind.BindingDefault {
        if !nullish_array_alternative(checker, source, owner, ungroup(expressions, expressions[target].right)) { return; }
        binding = expressions[target].left;
    }
    if expressions[binding].kind != ExpressionKind.Leaf { return; }
    let name = expressions[binding].token;
    seek_diagnostic(checker, source, name.start);
    report_implicit_any_binding(checker.diagnostics, path, checker.position, source[name.start..name.end]);
    checker.failed = true;
}

fn check_array_rest_object(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                           pattern: i64, input: i64, annotation: Span, frozen: i64) {
    let inferred = if frozen < 0 && annotation.start == annotation.end && input >= 0 {
        primitive_array_input(checker, source, owner, input)
    } else { AssignmentArray {} };
    let expressions = checker.expressions;
    var display = Diagnostics {};
    var length = -1;
    if frozen >= 0 {
        length = binding_tuple_literal(checker, source, owner, expressions[frozen], true, display);
        if length < 0 { return; }
    } else if annotation.start < annotation.end {
        let tuple, positional, _ = indexed_collection_annotation(checker, source, checker.declarations,
                                                                  annotation.start, annotation.end);
        if positional {
            length = fixed_tuple_length(checker.type_members, tuple);
            if length < 0 || !append_tuple_diagnostic(checker, source, tuple, display) { return; }
        }
    }
    if length < 0 {
        let array = if annotation.start < annotation.end {
            assignment_array_type(checker, source, annotation.start, annotation.end)
        } else { inferred };
        if !array.array || array.types == TYPE_UNKNOWN { return; }
        append_assignment_array(checker, source, display, AssignmentArray { array: true, types: array.types });
    }
    // The rest value is a new mutable array, even for a readonly source.
    let skip = if display.text.len >= 9 && display.text[..9] == "readonly " { 9 } else { 0 };
    let text = display.text[skip..];
    var next = expressions[pattern].left;
    while next >= 0 {
        let member .= expressions[next];
        next = member.right;
        if spells(source, member.token, "...") { continue; }
        let key = binding_key_token(expressions, member);
        if key.kind == TokenKind.End { continue; }
        let position = tuple_index_position(source, key);
        if length >= 0 && position >= length {
            seek_diagnostic(checker, source, key.start);
            report_tuple_index_out_of_bounds(checker.diagnostics, path, checker.position, text, length, position, "");
            checker.failed = true;
        } else if !numeric_index_property(source, key) && !augmented_array(checker) {
            let name = object_member_name(source, key);
            if !contains_sorted_name(ARRAY_MEMBERS, name) && !object_prototype_property(name) {
                missing_binding_member(checker, source, path, key, text);
            }
        }
    }
}

recursive fn check_tuple_pattern(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                                 pattern: i64, input: i64, context: Span, binding: bool = false,
                                 exact: bool = false, widen: bool = false) -> i64 {
    let expressions = checker.expressions;
    let root .= expressions[pattern];
    if root.left < 0 || (input < 0 && context.start >= context.end) { return -1; }
    var annotation = context;
    var frozen = -1;
    if annotation.start == annotation.end {
        let first, last, _ = expression_annotation(checker, source, checker.declarations, expressions, owner, input);
        if first < last { annotation = Span { start: first, end: last }; }
        else { annotation, frozen = asserted_tuple(checker, source, owner, input); }
    }
    let first .= expressions[root.left];
    if first.right < 0 && first.left >= 0 && spells(source, first.token, "...") &&
       expressions[first.left].kind == ExpressionKind.Object {
        check_array_rest_object(checker, source, path, owner, first.left, input, annotation, frozen);
        return -1;
    }
    // Assignment patterns already recurse in check_assignment_pattern.
    // For declarations, project each nested binding from the same slot.
    if binding {
        let annotated = annotation.start < annotation.end;
        let literal = if annotated { -1 } else if frozen >= 0 { frozen } else { ungroup(expressions, input) };
        var item = if literal >= 0 && expressions[literal].kind == ExpressionKind.Array { expressions[literal].left } else { -1 };
        var part = root.left;
        var position = 0;
        while part >= 0 {
            let member .= expressions[part];
            if spells(source, member.token, "...") || (item >= 0 && spells(source, expressions[item].token, "...")) { break; }
            if member.left >= 0 && expressions[member.left].kind == ExpressionKind.Array {
                let span = if annotated { indexed_element_annotation(checker, source, annotation.start, annotation.end, position) }
                           else { Span { start: 0, end: 0 } };
                let value = if item >= 0 { expressions[item].left } else { -1 };
                check_tuple_pattern(checker, source, path, owner, member.left, value, span, true, exact || frozen >= 0, widen);
            } else if member.left >= 0 && expressions[member.left].kind == ExpressionKind.Object {
                if annotated {
                    let span = indexed_element_annotation(checker, source, annotation.start, annotation.end, position);
                    check_object_binding_properties(checker, source, path, checker.declarations, expressions, owner, member.left, span);
                } else if item >= 0 && expressions[item].left >= 0 {
                    let value = ungroup(expressions, expressions[item].left);
                    check_literal_binding(checker, source, path, owner, member.left, value, true, frozen >= 0, true, 16);
                }
            } else if widen && member.left >= 0 && item >= 0 {
                check_widened_binding(checker, source, path, owner, member.left, expressions[item].left);
            }
            part = member.right;
            if item >= 0 { item = expressions[item].right; }
            position += 1;
        }
    }
    var display = Diagnostics {};
    var length = -1;
    var multiple = false;
    if annotation.start < annotation.end {
        let tuple, positional, _ = indexed_collection_annotation(checker, source, checker.declarations, annotation.start, annotation.end);
        if positional { length = fixed_tuple_length(checker.type_members, tuple); }
        else {
            length = fixed_tuple_union_length(checker, source, annotation, tuple);
            if length < 0 || !unrefined_tuple_union(checker, source, owner, input) { return -1; }
            multiple = true;
        }
        if length < 0 { return -1; }
        let head .= checker.type_members[annotation.start];
        if head.kind == TypeSyntaxKind.Name {
            append_token(source, head.token, display.text);
        } else if !append_tuple_diagnostic(checker, source, tuple, display) { return -1; }
    } else {
        let index = ungroup(expressions, input);
        let array .= expressions[if frozen >= 0 { frozen } else { index }];
        if array.kind != ExpressionKind.Array { return -1; }
        // An assignment with a spread at both ends gives an ordinary
        // array literal no fixed prefix or suffix for tuple inference.
        if !binding && frozen < 0 && !exact && spells(source, expressions[root.left].token, "...") {
            var last = root.left;
            while expressions[last].right >= 0 { last = expressions[last].right; }
            if spells(source, expressions[last].token, "...") { return -1; }
        }
        if frozen >= 0 && expressions[index].kind == ExpressionKind.Leaf { display.text.append("readonly "); }
        length = binding_tuple_literal(checker, source, owner, array, exact || frozen >= 0, display, pattern);
        if length < 0 { return -1; }
    }
    report_tuple_pattern_bounds(checker, source, path, expressions, root.left, length, display, multiple);
    return length;
}

fn report_tuple_pattern_bounds(checker: Checker&, source: const u8[:], path: const u8[:], first: i64,
                               length: i64, display: Diagnostics&) {
    report_tuple_pattern_bounds(checker, source, path, checker.expressions, first, length, display);
}

fn report_tuple_pattern_bounds(checker: Checker&, source: const u8[:], path: const u8[:],
                               expressions: const Expression[:], first: i64, length: i64, display: Diagnostics&,
                               multiple: bool = false) {
    var next = first;
    var position = 0;
    while next >= 0 {
        let part .= expressions[next];
        // A misplaced rest element still occupies a position before later targets.
        if !spells(source, part.token, "...") && part.left >= 0 && position >= length {
            let target .= expressions[part.left];
            if target.kind != ExpressionKind.BindingDefault && !assignment_default(source, target) {
                seek_diagnostic(checker, source, expression_start(expressions, part.left));
                if target.kind == ExpressionKind.Array {
                    report_non_iterable(checker.diagnostics, path, checker.position, "undefined", false);
                }
                if multiple { report_tuple_union_index(checker, path, display.text, position); }
                else { report_tuple_index_out_of_bounds(checker.diagnostics, path, checker.position, display.text, length, position); }
                // A member target spans the entire access. Diagnostics on
                // just its receiver sort before the tuple bounds error.
                if checker.diagnostics.track_entries &&
                   (target.kind == ExpressionKind.Property || target.kind == ExpressionKind.Element) {
                    checker.diagnostics.entries[checker.diagnostics.entries.len - 1].extended_span = true;
                }
                checker.failed = true;
                if target.kind == ExpressionKind.Object {
                    var field = target.left;
                    while field >= 0 {
                        let key = binding_key_token(expressions, expressions[field]);
                        if key.kind != TokenKind.End && !spells(source, key, "...") {
                            missing_binding_member(checker, source, path, key, "undefined");
                        }
                        field = expressions[field].right;
                    }
                }
            }
        }
        position += 1;
        next = part.right;
    }
}

// A variadic parameter may expand to a fixed tuple. Only a known open-ended
// array consumes the one rest position available in the flattened tuple.
recursive fn tuple_spread(checker: Checker&, source: const u8[:], first: i64, last: i64,
                          depth: i64 = 20) -> TupleSpread {
    if first >= last || depth == 0 { return TupleSpread.Unknown; }
    let nodes = checker.type_members;
    let head .= nodes[first];
    if head.keyof || head.end <= first { return TupleSpread.Unknown; }
    if head.end < last {
        var index = first;
        var invalid = false;
        while index < last {
            let item .= nodes[index];
            if item.end <= index || item.intersection || item.kind == TypeSyntaxKind.Conditional {
                return TupleSpread.Unknown;
            }
            if tuple_spread(checker, source, index, item.end, depth - 1) == TupleSpread.Invalid { invalid = true; }
            index = item.end;
        }
        return if invalid { TupleSpread.Invalid } else { TupleSpread.Variadic };
    }
    if head.base_end < last {
        if nodes[last - 1].kind == TypeSyntaxKind.ArraySuffix { return TupleSpread.Array; }
        return TupleSpread.Unknown;
    }
    if head.kind == TypeSyntaxKind.Group { return tuple_spread(checker, source, first + 1, last, depth - 1); }
    if head.kind == TypeSyntaxKind.Tuple {
        var index = first + 1;
        while index < last {
            let item .= nodes[index];
            if item.end <= index { return TupleSpread.Unknown; }
            if item.rest && tuple_spread(checker, source, index + 1, item.end, depth - 1) == TupleSpread.Array {
                return TupleSpread.Array;
            }
            index = item.end;
        }
        return TupleSpread.Variadic;
    }
    let name = source[head.token.start..head.token.end];
    if head.kind == TypeSyntaxKind.Generic && (name == "Array" || name == "ReadonlyArray") { return TupleSpread.Array; }
    if head.kind == TypeSyntaxKind.Object && head.number_index < 0 { return TupleSpread.Invalid; }
    if head.kind != TypeSyntaxKind.Name { return TupleSpread.Unknown; }
    if name == "any" || name == "never" { return TupleSpread.Variadic; }
    if annotation_member_type(source, head.token) != TYPE_UNKNOWN || name == "unknown" ||
       name == "object" || name == "symbol" { return TupleSpread.Invalid; }
    let parameter = assignment_type_parameter(checker, source, first, last);
    if parameter >= 0 {
        let end = nodes[parameter].base_end;
        if end == parameter + 1 ||
           tuple_spread(checker, source, parameter + 1, end, depth - 1) == TupleSpread.Invalid {
            return TupleSpread.Invalid;
        }
        return TupleSpread.Variadic;
    }
    let resolved = contextual_type_span(checker, source, first, last);
    if resolved.start != first { return tuple_spread(checker, source, resolved.start, resolved.end, depth - 1); }
    return TupleSpread.Unknown;
}

fn invalid_jsdoc_modifier(checker: Checker&, source: const u8[:], path: const u8[:], first: i64, last: i64,
                          modifier: u8, prefix: i64 = -1) {
    let token = checker.type_members[first].token;
    var display = Diagnostics {};
    let annotation = Span { start: first, end: last };
    let name = source[token.start..token.end];
    let missing = modifier == '?' && first + 1 == last && token.kind == TokenKind.Identifier &&
                  !keyword_type(source, token) && !declared_type_parameter(checker, source, name) &&
                  !contains(checker.aliases, name) && !contains(checker.imports, name) &&
                  !standard_type(checker.libraries, name) && !global_binding(checker, name).has_type &&
                  local_type_alias(checker, name, token.start) < 0;
    if missing { display.text.append("any"); }
    let primitive = first + 1 == last && keyword_type(source, token);
    if primitive { append_token(source, token, display.text); }
    let printed = missing || primitive || append_jsx_prop_annotation(checker, source, checker.declarations, annotation, false, display);
    if !printed {
        display.text.clear();
        append_token(source, token, display.text);
        if checker.type_members[first].kind == TypeSyntaxKind.Tuple && first + 1 == last { display.text.push(']'); }
        for index in first + 1..last {
            if checker.type_members[index].kind == TypeSyntaxKind.ArraySuffix { display.text.append("[]"); }
        }
    }
    seek_diagnostic(checker, source, if prefix >= 0 { prefix } else { token.start });
    let message = checker.diagnostics;
    append_diagnostic_position(message, path, checker.position);
    message.text.append(if prefix >= 0 { "TS17020: '" } else { "TS17019: '" });
    message.text.push(modifier);
    message.text.append(if prefix >= 0 { "' at the start" } else { "' at the end" });
    message.text.append(" of a type is not valid TypeScript syntax. Did you mean to write '");
    let text = if checker.type_members[first].readonly_start >= 0 && display.text.len >= 9 &&
                  display.text[..9] == "readonly " { display.text[9..] } else { display.text[..] };
    if modifier != '?' || !checker.strict_null_checks || text == "any" || text == "unknown" ||
       text == "void" || text == "never" {
        message.text.append(text);
        if prefix >= 0 && modifier == '!' && scan_spells(source, prefix + 1, "?") &&
           checker.strict_null_checks && text != "any" && text != "unknown" { message.text.append(" | null"); }
    } else if text == "undefined" {
        message.text.append(if prefix >= 0 { "null | undefined" } else { "undefined" });
    } else {
        let base = if has_suffix(text, " | undefined") { text[..text.len - 12] } else { text };
        message.text.append(base);
        if prefix >= 0 && base != "null" && !has_suffix(base, " | null") { message.text.append(" | null"); }
        message.text.append(" | undefined");
    }
    message.text.append("'?\n");
    checker.failed = true;
}

fn non_array_rest_type(checker: Checker&, source: const u8[:], first: i64, last: i64) -> bool {
    let span = contextual_type_span(checker, source, first, last);
    if span.start >= span.end { return false; }
    let head .= checker.type_members[span.start];
    if head.base_end != span.end || head.keyof || head.intersection ||
       (head.kind != TypeSyntaxKind.Name && head.kind != TypeSyntaxKind.Generic) { return false; }
    let name = source[head.token.start..head.token.end];
    if declared_type_parameter(checker, source, name) || contains(checker.interface_heads, name) { return false; }
    let origin, _ = class_annotation_origin(checker, source, span.start, span.end);
    if origin >= 0 {
        // Inherited or merged members may supply the array shape.
        let class .= checker.all_declarations[origin];
        return class.class_declaration && class.initializer < 0 && class.class_index_start < 0;
    }
    if !unshadowed_standard_type(checker, source, head.token) || global_binding(checker, name).has_type { return false; }
    // Iteration or a numeric index alone does not satisfy a rest parameter.
    return typed_array_element(name) != TYPE_UNKNOWN ||
           contains_sorted_name("ArrayBuffer ArrayLike Boolean DataView Date Error EvalError Function IArguments Map Number Object Promise RangeError ReadonlyMap ReadonlySet ReferenceError RegExp Set String SyntaxError TypeError URIError WeakMap WeakSet", name);
}

fn check_rest_annotation(checker: Checker&, source: const u8[:], path: const u8[:], start: i64,
                         first: i64, last: i64, optional: bool, local_parameter: i64 = -1) {
    if first >= last || start < 0 || (optional && checker.strict_null_checks) { return; }
    let head .= checker.type_members[first];
    // The parser already reports primitive annotations, even on malformed signatures.
    if first + 1 == last && head.kind == TypeSyntaxKind.Name &&
       (annotation_member_type(source, head.token) != TYPE_UNKNOWN ||
        spells(source, head.token, "unknown") || spells(source, head.token, "object")) { return; }
    if local_parameter >= 0 {
        let bound = checker.type_members[local_parameter].base_end;
        if bound > local_parameter + 1 &&
           tuple_spread(checker, source, local_parameter + 1, bound) != TupleSpread.Invalid { return; }
    } else {
        let shape = tuple_spread(checker, source, first, last);
        if shape != TupleSpread.Invalid &&
           (shape != TupleSpread.Unknown || !non_array_rest_type(checker, source, first, last)) { return; }
    }
    grammar_error_at(checker, source, path, start, 2370);
}

fn check_tuple_members(checker: Checker&, source: const u8[:], path: const u8[:], first: i64, last: i64) {
    var optional = false;
    var rest = false;
    var reported = false;
    var index = first + 1;
    while index < last {
        let item .= checker.type_members[index];
        if item.kind != TypeSyntaxKind.TupleElement || item.end <= index + 1 { return; }
        if item.arguments == 17019 { invalid_jsdoc_modifier(checker, source, path, index + 1, item.end, '?'); }
        var code = 0;
        if !reported {
            if item.optional {
                if rest { code = 1266; }
                optional = true;
            } else if item.rest {
                let spread = tuple_spread(checker, source, index + 1, item.end);
                let nullable = item.arguments != 0 && checker.strict_null_checks &&
                               !(index + 2 == item.end && spells(source, checker.type_members[index + 1].token, "any"));
                if spread == TupleSpread.Invalid || nullable || item.arguments == 5087 { code = 2574; }
                else if spread == TupleSpread.Array {
                    if rest { code = 1265; }
                    rest = true;
                }
            } else if optional { code = 1257; }
        }
        if code != 0 {
            grammar_error_at(checker, source, path, item.token.start, code);
            reported = true;
        }
        index = item.end;
    }
}
