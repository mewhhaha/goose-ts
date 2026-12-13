enum TupleSpread { Unknown, Invalid, Variadic, Array }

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

fn binding_tuple_literal(checker: Checker&, source: const u8[:], owner: i64, array: const Expression&,
                         exact: bool, display: Diagnostics&) -> i64 {
    let expressions = checker.expressions;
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
            if value.kind != ExpressionKind.Leaf { return -1; }
            if nullish_array_alternative(checker, source, owner, index) {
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
    }
    display.text.push(']');
    return length;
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

fn check_tuple_pattern(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                       pattern: i64, input: i64, context: Span) -> i64 {
    let expressions = checker.expressions;
    let root .= expressions[pattern];
    if root.left < 0 || input < 0 { return -1; }
    var annotation = context;
    var frozen = -1;
    if annotation.start == annotation.end {
        let first, last, _ = expression_annotation(checker, source, checker.declarations, expressions, owner, input);
        if first < last { annotation = Span { start: first, end: last }; }
        else { annotation, frozen = asserted_tuple(checker, source, owner, input); }
    }
    var display = Diagnostics {};
    var length = -1;
    if annotation.start < annotation.end {
        let tuple, positional, _ = indexed_collection_annotation(checker, source, checker.declarations, annotation.start, annotation.end);
        if !positional { return -1; }
        length = fixed_tuple_length(checker.type_members, tuple);
        if length < 0 { return -1; }
        let head .= checker.type_members[annotation.start];
        if head.kind == TypeSyntaxKind.Name {
            append_token(source, head.token, display.text);
        } else if !append_simple_tuple_type(checker, source, tuple, display.text) { return -1; }
    } else {
        let index = ungroup(expressions, input);
        let array .= expressions[if frozen >= 0 { frozen } else { index }];
        if array.kind != ExpressionKind.Array { return -1; }
        if frozen >= 0 && expressions[index].kind == ExpressionKind.Leaf { display.text.append("readonly "); }
        length = binding_tuple_literal(checker, source, owner, array, frozen >= 0, display);
        if length < 0 { return -1; }
    }
    var next = root.left;
    var position = 0;
    while next >= 0 {
        let part .= expressions[next];
        if spells(source, part.token, "...") { break; }
        if part.left >= 0 && position >= length {
            let target .= expressions[part.left];
            if target.kind != ExpressionKind.BindingDefault && !assignment_default(source, target) {
                seek_diagnostic(checker, source, expression_start(expressions, part.left));
                if target.kind == ExpressionKind.Array {
                    report_non_iterable(checker.diagnostics, path, checker.position, "undefined", false);
                }
                report_tuple_index_out_of_bounds(checker.diagnostics, path, checker.position, display.text, length, position);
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
    return length;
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

fn invalid_tuple_question(checker: Checker&, source: const u8[:], path: const u8[:], first: i64, last: i64) {
    let token = checker.type_members[first].token;
    let bare = first + 1 == last && (spells(source, token, "any") || spells(source, token, "unknown") ||
                                    spells(source, token, "never") || spells(source, token, "undefined"));
    var display = Diagnostics {};
    let annotation = Span { start: first, end: last };
    let printed = append_jsx_prop_annotation(checker, source, checker.declarations, annotation, false, display);
    seek_diagnostic(checker, source, token.start);
    let message = checker.diagnostics;
    append_diagnostic_position(message, path, checker.position);
    message.text.append("TS17019: '?' at the end of a type is not valid TypeScript syntax. Did you mean to write '");
    if printed { message.text.append(display.text); }
    else {
        append_token(source, token, message.text);
        for index in first + 1..last {
            if checker.type_members[index].kind == TypeSyntaxKind.ArraySuffix { message.text.append("[]"); }
        }
    }
    if !bare && checker.strict_null_checks { message.text.append(" | undefined"); }
    message.text.append("'?\n");
    checker.failed = true;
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
    } else if tuple_spread(checker, source, first, last) != TupleSpread.Invalid { return; }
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
        if item.arguments == 17019 { invalid_tuple_question(checker, source, path, index + 1, item.end); }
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
