// Resolve Table[K] for a local call before checking a context-sensitive input.
// A direct K argument takes precedence over a default, even when it is
// nonliteral or introduces several possible keys.
fn indexed_argument_context(checker: Checker&, source: const u8[:], owner: i64, call: const Expression&,
                            generics: Span, annotation: Span, parameter_start: i64, parameter_count: i64) -> Span {
    let empty = Span { start: 0, end: 0 };
    if annotation.start >= annotation.end { return empty; }
    let nodes = checker.type_members;
    let table .= nodes[annotation.start];
    if table.kind != TypeSyntaxKind.Name || table.keyof || table.base_end + 2 != annotation.end ||
       nodes[table.base_end].kind != TypeSyntaxKind.IndexSuffix ||
       type_parameter_index(source, nodes, generics, Span { start: annotation.start, end: table.base_end }) >= 0 {
        return empty;
    }
    let ordinal = type_parameter_index(source, nodes, generics, Span { start: table.base_end + 1, end: annotation.end });
    if ordinal < 0 { return empty; }
    var key = table.token;
    var inferred = false;
    if call.type_arguments == 0 {
        var next = call.right;
        for i in parameter_count {
            if next < 0 { break; }
            let argument .= checker.expressions[next];
            next = argument.right;
            let formal .= checker.parameters[parameter_start + i];
            let syntax = Span { start: formal.type_start, end: formal.type_end };
            if type_parameter_index(source, nodes, generics, syntax) != ordinal { continue; }
            let input = overload_literal_input(checker, source, owner, argument.left);
            if input < 0 { return empty; }
            let value .= checker.expressions[input];
            if value.kind != ExpressionKind.Leaf ||
               (value.token.kind != TokenKind.String && value.token.kind != TokenKind.Number) { return empty; }
            if inferred && (value.token.kind != key.kind ||
               object_member_name(source, value.token) != object_member_name(source, key)) { return empty; }
            key = value.token;
            inferred = true;
        }
    }
    if !inferred {
        let supplied, fallback = indexed_parameter_default(source, nodes, generics, ordinal as i32, call.type_arguments);
        let syntax = if supplied >= 0 { explicit_call_type_argument(nodes, call, supplied) } else { fallback };
        let literal = contextual_type_span(checker, source, syntax.start, syntax.end);
        if literal.start + 1 != literal.end { return empty; }
        key = nodes[literal.start].token;
        if key.kind != TokenKind.String && key.kind != TokenKind.Number { return empty; }
    }
    let start, end = property_annotation_named(checker, source, checker.declarations, object_member_name(source, key),
                                                annotation.start, table.base_end);
    return Span { start: start, end: end };
}

fn indexed_key_pair(checker: Checker&, source: const u8[:], generic: Span) -> bool {
    let nodes = checker.type_members;
    if generic.start + 3 != generic.end || nodes[generic.start].end != generic.start + 1 { return false; }
    let constraint = parameter_constraint(checker, generic.start + 1);
    let name = nodes[generic.start].token;
    return constraint.start + 1 == constraint.end && nodes[constraint.start].keyof &&
           spells(source, nodes[constraint.start].token, source[name.start..name.end]);
}

fn indexed_key_parameter(checker: Checker&, source: const u8[:], start: i64) -> i64 {
    let nodes = checker.type_members;
    let root .= nodes[start];
    let key .= nodes[start + 2];
    if root.kind != TypeSyntaxKind.Name || root.keyof || root.base_end != start + 1 || root.end != start + 3 ||
       nodes[start+1].kind != TypeSyntaxKind.IndexSuffix || key.kind != TypeSyntaxKind.Name { return -1; }
    let name = object_member_name(source, root.token);
    let parameter = index_parameter_binding(checker, source, name);
    if parameter < 0 { return -1; }
    if key.keyof {
        if !spells(source, key.token, name) { return -1; }
    } else {
        let index = index_parameter_binding(checker, source, object_member_name(source, key.token));
        if index < 0 { return -1; }
        let keys = parameter_constraint(checker, index);
        if keys.start + 1 != keys.end || nodes[keys.start].kind != TypeSyntaxKind.Name ||
           !nodes[keys.start].keyof || !spells(source, nodes[keys.start].token, name) { return -1; }
    }
    return parameter;
}

// Satisfying the index signature's constraint is insufficient for a write.
// The selected property can have a narrower type in a particular instance.
fn check_indexed_target(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64, start: i64,
                        value: i64, actual: u8, offset: i64) -> bool {
    let parameter = indexed_key_parameter(checker, source, start);
    if parameter < 0 || checker.expressions[value].kind != ExpressionKind.Leaf { return false; }
    if actual == TYPE_UNKNOWN {
        if !unknown_input(checker, source, owner, value) { return false; }
    } else if actual != TYPE_STRING && actual != TYPE_NUMBER && actual != TYPE_BOOLEAN &&
              !(checker.strict_null_checks && (actual == TYPE_UNDEFINED || actual == TYPE_NULL)) { return false; }
    let nodes = checker.type_members;
    let bound = parameter_constraint(checker, parameter);
    var constraint = TYPE_UNKNOWN;
    if bound.start < bound.end {
        let at = bound.start;
        let head .= nodes[at];
        if head.keyof || head.end != bound.end || head.base_end != bound.end { return false; }
        if at + 3 == bound.end && builtin_record(checker, source, head) &&
           spells(source, nodes[at+1].token, "string") && !nodes[at+1].keyof && !nodes[at+2].keyof {
            constraint = primitive_type(source, nodes[at+2].token);
            if constraint == TYPE_UNKNOWN { return false; }
        } else if head.kind == TypeSyntaxKind.Object {
            var field = at + 1;
            while field < bound.end {
                let part .= nodes[field];
                if part.end <= field || part.end > bound.end { return false; }
                if part.kind == TypeSyntaxKind.IndexSignature {
                    if part.arguments != 1 || part.invalid_index_parameter || part.base_end + 1 != part.end ||
                       broad_index_keys(source, nodes, field + 1, part.base_end) != TYPE_STRING ||
                       !signature_atom(checker, Span { start: part.base_end, end: part.end }) { return false; }
                    constraint = primitive_type(source, nodes[part.base_end].token);
                    if constraint == TYPE_UNKNOWN { return false; }
                } else if part.kind != TypeSyntaxKind.ObjectProperty { return false; }
                field = part.end;
            }
        } else if head.kind != TypeSyntaxKind.Name || (!spells(source, head.token, "object") &&
                  !spells(source, head.token, "unknown") && primitive_type(source, head.token) == TYPE_UNKNOWN) { return false; }
    }
    var target = Diagnostics {};
    append_token(source, nodes[start].token, target.text);
    target.text.append(if nodes[start+2].keyof { "[keyof " } else { "[" });
    append_token(source, nodes[start+2].token, target.text);
    target.text.push(']');
    let supplied = primitive_name(actual);
    report_assignment_difference(checker, source, path, offset, supplied, target.text, false);
    append_parameter_mismatch(checker.diagnostics, supplied, target.text,
                              if constraint != TYPE_UNKNOWN && constraint == actual { supplied } else { "" });
    return true;
}

// A structural constraint on T does not close its key set. Comparing
// T[keyof T] to a concrete type considers every property key domain.
fn check_indexed_constraint(checker: Checker&, source: const u8[:], path: const u8[:], start: i64,
                             target: i64, offset: i64) -> bool {
    let parameter = indexed_key_parameter(checker, source, start);
    if parameter < 0 || !signature_atom(checker, Span { start: target, end: target + 1 }) { return false; }
    let nodes = checker.type_members;
    let name = object_member_name(source, nodes[start].token);
    let key .= nodes[start + 2];
    let expected = object_member_name(source, nodes[target].token);
    if expected != "object" && expected != "string" && expected != "number" && expected != "boolean" { return false; }
    let constraint = parameter_constraint(checker, parameter);
    var indexed = TYPE_UNKNOWN;
    if constraint.start < constraint.end {
        let at = constraint.start;
        let bound .= nodes[at];
        if bound.end != constraint.end || bound.base_end != constraint.end || bound.keyof { return false; }
        if bound.kind == TypeSyntaxKind.Object {
            var field = at + 1;
            while field < constraint.end {
                if nodes[field].kind != TypeSyntaxKind.ObjectProperty || nodes[field].end <= field { return false; }
                field = nodes[field].end;
            }
        } else if bound.kind == TypeSyntaxKind.Name {
            if !spells(source, bound.token, "object") && !spells(source, bound.token, "unknown") { return false; }
        } else if at + 3 == constraint.end && builtin_record(checker, source, bound) &&
                  spells(source, nodes[at + 1].token, "string") && !nodes[at+1].keyof && !nodes[at+2].keyof {
            indexed = primitive_type(source, nodes[at + 2].token);
            if indexed == primitive_type(source, nodes[target].token) ||
               (indexed != TYPE_NUMBER && indexed != TYPE_STRING && indexed != TYPE_BOOLEAN) { return false; }
        } else { return false; }
    }
    var projection = Diagnostics {};
    projection.text.append(name);
    projection.text.append("[keyof ");
    projection.text.append(name);
    projection.text.push(']');
    var union = Diagnostics {};
    var first = 0;
    for domain in ["string", "number", "symbol"] {
        if union.text.len > 0 { union.text.append(" | "); }
        union.text.append(name);
        union.text.push('[');
        union.text.append(domain);
        union.text.push(']');
        if first == 0 { first = union.text.len; }
    }
    let message = checker.diagnostics;
    if key.keyof {
        report_assignment_difference(checker, source, path, offset, projection.text, expected, false);
    } else {
        var actual = Diagnostics {};
        actual.text.append(name);
        actual.text.push('[');
        append_token(source, key.token, actual.text);
        actual.text.push(']');
        report_assignment_difference(checker, source, path, offset, actual.text, expected, false);
        append_assignment_detail(message, projection.text, expected);
        message.text.append("  ");
    }
    append_assignment_detail(message, union.text, expected);
    message.text.append(if key.keyof { "  " } else { "    " });
    append_assignment_detail(message, union.text[..first], expected);
    if indexed != TYPE_UNKNOWN {
        message.text.append(if key.keyof { "    " } else { "      " });
        append_assignment_detail(message, primitive_name(indexed), expected);
    }
    return true;
}

// Extract<K, string> filters a key after inference, whereas a constraint
// of Extract<keyof T, string> filters the candidates before inference.
// In either case the return type is T[K], including on a rejected call.
fn extracted_key_result(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                        call: const Expression&, declaration: i64, report: bool) -> u8 {
    let nodes = checker.type_members;
    let method .= checker.declarations[declaration];
    let start = method.generic_start;
    let generic = Span { start: start, end: method.generic_end };
    let result = method.type_start;
    if start + 3 > generic.end || nodes[start].end != start + 1 || result + 3 != method.type_end ||
       nodes[result].kind != TypeSyntaxKind.Name || nodes[result].keyof || nodes[result].end != result + 3 ||
       nodes[result+1].kind != TypeSyntaxKind.IndexSuffix || nodes[result+2].kind != TypeSyntaxKind.Name ||
       nodes[result+2].keyof || method.parameter_start + 2 != method.parameter_end { return TYPE_UNKNOWN; }
    let record = object_member_name(source, nodes[start].token);
    let key = object_member_name(source, nodes[start+1].token);
    if !spells(source, nodes[result].token, record) || !spells(source, nodes[result+2].token, key) { return TYPE_UNKNOWN; }
    let first .= checker.parameters[method.parameter_start];
    let second .= checker.parameters[method.parameter_start+1];
    if second.optional || first.optional || type_parameter_index(source, nodes, generic,
       Span { start: first.type_start, end: first.type_end }) != 0 { return TYPE_UNKNOWN; }
    let parameter = Span { start: second.type_start, end: second.type_end };
    let bound = parameter_constraint(checker, start + 1);
    let constrained = type_parameter_index(source, nodes, generic, parameter) == 1;
    let filter = if constrained { bound } else { parameter };
    let at = filter.start;
    if at + 3 != filter.end || nodes[at].kind != TypeSyntaxKind.Generic || nodes[at].arguments != 2 ||
       nodes[at].keyof || nodes[at].base_end != filter.end || !spells(source, nodes[at].token, "Extract") ||
       !unshadowed_standard_type(checker, source, nodes[at].token) ||
       nodes[at+1].kind != TypeSyntaxKind.Name || nodes[at+1].keyof != constrained ||
       !spells(source, nodes[at+1].token, if constrained { record } else { key }) ||
       nodes[at+2].kind != TypeSyntaxKind.Name || nodes[at+2].keyof || !spells(source, nodes[at+2].token, "string") ||
       (!constrained && !indexed_key_pair(checker, source, generic)) { return TYPE_UNKNOWN; }
    let expressions = checker.expressions;
    let input = expressions[call.right].left;
    let argument .= expressions[expressions[call.right].right];
    let index = ungroup(expressions, argument.left);
    let actual .= expressions[index];
    if actual.kind != ExpressionKind.Leaf { return TYPE_UNKNOWN; }
    let symbol = actual.token.kind == TokenKind.Identifier && symbol_source(checker, source, owner, index) == SymbolSource.Unique;
    let numeric = actual.token.kind == TokenKind.Number;
    if !symbol && !numeric && actual.token.kind != TokenKind.String { return TYPE_UNKNOWN; }
    let a, b, _ = expression_annotation(checker, source, checker.declarations, expressions, owner, input);
    if !signature_atom(checker, Span { start: a, end: b }) { return TYPE_UNKNOWN; }
    let shape = annotated_record(checker, source, owner, a, b);
    if shape.parameters.start < shape.parameters.end { return TYPE_UNKNOWN; }
    let name = object_member_name(source, actual.token);
    var strings: Token[>..<] = [];
    var selected = TYPE_UNKNOWN;
    var all = TYPE_UNKNOWN;
    var filtered = TYPE_UNKNOWN;
    var nonstring = false;
    var i = shape.fields.start;
    while i < shape.fields.end {
        let field .= nodes[i];
        if field.end != i + 2 || field.optional || field.object_accessor != 0 ||
           !signature_atom(checker, Span { start: i + 1, end: field.end }) { return TYPE_UNKNOWN; }
        let types = primitive_type(source, nodes[i+1].token);
        if types != TYPE_BOOLEAN && types != TYPE_STRING && types != TYPE_NUMBER { return TYPE_UNKNOWN; }
        all |= types;
        if field.kind == TypeSyntaxKind.ComputedProperty {
            let _, kind = interface_symbol_key(checker, source, field);
            if kind != SymbolSource.Unique { return TYPE_UNKNOWN; }
            if symbol && spells(source, field.token, name) && local_reference(checker, index) < 0 { selected = types; }
            nonstring = true;
        } else if field.kind != TypeSyntaxKind.ObjectProperty { return TYPE_UNKNOWN; }
        else if field.token.kind == TokenKind.Number {
            if numeric && spells(source, field.token, name) { selected = types; }
            nonstring = true;
        } else if field.token.kind == TokenKind.Identifier {
            if !symbol && !numeric && spells(source, field.token, name) { selected = types; }
            strings.push(field.token);
            filtered |= types;
        } else { return TYPE_UNKNOWN; }
        i = field.end;
    }
    if strings.len < 2 { return TYPE_UNKNOWN; }
    if !symbol && !numeric && selected != TYPE_UNKNOWN { return selected; }
    if report {
        var supplied = Diagnostics {};
        if symbol { supplied.text.append("unique symbol"); }
        else if !assignment_literal_text(source, actual.token, supplied) { return TYPE_UNKNOWN; }
        var expected = Diagnostics {};
        if !constrained && selected != TYPE_UNKNOWN { expected.text.append("never"); }
        else if !nonstring {
            expected.text.append("keyof ");
            append_token(source, nodes[a].token, expected.text);
        } else if !append_sorted_string_literals(source, strings, expected) { return TYPE_UNKNOWN; }
        report_assignment_difference(checker, source, path, argument.token.start, supplied.text, expected.text, true);
    }
    if constrained { return filtered; }
    return if selected == TYPE_UNKNOWN { all } else { selected };
}

// Infer a homogeneous element type even if another property of the
// argument is absent. Contextual boolean literals survive on the source
// side, while the inferred element type widens them.
fn indexed_object_array(checker: Checker&, source: const u8[:], array: const Expression&,
                        element: Diagnostics&, supplied: Diagnostics&) -> bool {
    if array.kind != ExpressionKind.Array { return false; }
    if array.left < 0 {
        if !checker.strict_null_checks { return false; }
        element.text.append("never");
        supplied.text.append("never");
        return true;
    }
    let expressions = checker.expressions;
    var at = array.left;
    while at >= 0 {
        let item .= expressions[at];
        if item.left < 0 || spells(source, item.token, "...") || expressions[item.left].kind != ExpressionKind.Object { return false; }
        var inferred = Diagnostics {};
        var given = Diagnostics {};
        if !append_closed_index_object(checker, source, expressions, item.left, false, inferred, 8) ||
           !append_closed_index_object(checker, source, expressions, item.left, false, given, 8, -1, "", false, -1, true) { return false; }
        if at == array.left {
            element.text.append(inferred.text);
            supplied.text.append(given.text);
        } else if element.text != inferred.text || supplied.text != given.text { return false; }
        at = item.right;
    }
    return true;
}

// Recognize M<T>[keyof T], including a named alias around the access.
// The mapped record must pair the same key K with its projection T[K].
fn indexed_pair_fields(checker: Checker&, source: const u8[:], owner: i64, target: Span) -> i64, i64 {
    let nodes = checker.type_members;
    var site = target.start;
    let direct = site + 4 == target.end;
    if (!direct && site + 2 != target.end) || nodes[site].arguments != 1 || nodes[site].keyof ||
       nodes[site].base_end != site + 2 || nodes[site].end != target.end ||
       !signature_atom(checker, Span { start: site + 1, end: site + 2 }) { return -1, -1; }
    var scope = owner;
    if !direct {
        scope = local_record_declaration(checker, source, target, owner);
        if scope < 0 { return -1, -1; }
        let alias .= checker.declarations[scope];
        site = alias.type_start;
        if !alias.alias || alias.generic_count != 1 || site + 4 != alias.type_end ||
           !spells(source, nodes[site+1].token, object_member_name(source, nodes[alias.generic_start].token)) { return -1, -1; }
    }
    if nodes[site].kind != TypeSyntaxKind.Generic || nodes[site].arguments != 1 || nodes[site].keyof ||
       nodes[site].base_end != site + 2 || nodes[site].end != site + 4 ||
       nodes[site+1].kind != TypeSyntaxKind.Name || nodes[site+1].keyof ||
       nodes[site+2].kind != TypeSyntaxKind.IndexSuffix || nodes[site+3].kind != TypeSyntaxKind.Name ||
       !nodes[site+3].keyof || !spells(source, nodes[site+3].token, object_member_name(source, nodes[site+1].token)) {
        return -1, -1;
    }
    let mapped = local_record_declaration(checker, source, Span { start: site, end: site + 2 }, scope);
    if mapped < 0 { return -1, -1; }
    let alias .= checker.declarations[mapped];
    let at = alias.type_start;
    if !alias.alias || alias.generic_count != 1 || at + 10 != alias.type_end ||
       nodes[at].kind != TypeSyntaxKind.Mapped || nodes[at].base_end != alias.type_end ||
       nodes[at+1].kind != TypeSyntaxKind.MappedKey || nodes[at+1].optional ||
       nodes[at+2].kind != TypeSyntaxKind.Name || !nodes[at+2].keyof ||
       nodes[at+3].kind != TypeSyntaxKind.Object || nodes[at+3].base_end != alias.type_end { return -1, -1; }
    let argument = object_member_name(source, nodes[alias.generic_start].token);
    let key = object_member_name(source, nodes[at+1].token);
    let first = at + 4;
    let second = nodes[first].end;
    if (second != first + 2 && second != first + 4) || nodes[second].end != alias.type_end { return -1, -1; }
    for field in [first, second] {
        if nodes[field].kind != TypeSyntaxKind.ObjectProperty || nodes[field].optional ||
           nodes[field].token.kind != TokenKind.Identifier || nodes[field].readonly_property ||
           nodes[field+1].kind != TypeSyntaxKind.Name || nodes[field+1].keyof { return -1, -1; }
    }
    let tag = if second == first + 2 { first } else { second };
    let data = if tag == first { second } else { first };
    if !spells(source, nodes[at+2].token, argument) || !spells(source, nodes[tag+1].token, key) ||
       !spells(source, nodes[data+1].token, argument) || nodes[data+2].kind != TypeSyntaxKind.IndexSuffix ||
       nodes[data+3].kind != TypeSyntaxKind.Name || nodes[data+3].keyof || !spells(source, nodes[data+3].token, key) {
        return -1, -1;
    }
    return tag, data;
}

fn append_indexed_pair(display: Diagnostics&, tag: const u8[:], key: const u8[:], data: const u8[:], value: const u8[:],
                       data_first: bool) {
    display.text.append("{ ");
    for first in [true, false] {
        display.text.append(if first == data_first { data } else { tag });
        display.text.append(": ");
        display.text.append(if first == data_first { value } else { key });
        display.text.append("; ");
    }
    display.text.push('}');
}

fn check_indexed_pair(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                      target: Span, value: i64, offset: i64) -> bool {
    let expressions = checker.expressions;
    let object .= expressions[ungroup(expressions, value)];
    if object.kind != ExpressionKind.Object || object.left < 0 { return false; }
    let tag, data = indexed_pair_fields(checker, source, owner, target);
    if tag < 0 { return false; }
    let nodes = checker.type_members;
    let name = object_member_name(source, nodes[tag].token);
    let property = object_member_name(source, nodes[data].token);
    let first = object.left;
    let second = expressions[first].right;
    if second < 0 || expressions[second].right >= 0 { return false; }
    for field in [first, second] {
        if expressions[field].left < 0 || expressions[field].alternate >= 0 ||
           expressions[field].token.kind != TokenKind.Identifier { return false; }
    }
    let reversed = spells(source, expressions[first].token, property);
    let a = if reversed { second } else { first };
    let b = if reversed { first } else { second };
    if !spells(source, expressions[a].token, name) || !spells(source, expressions[b].token, property) { return false; }
    let key .= expressions[ungroup(expressions, expressions[a].left)];
    let item .= expressions[ungroup(expressions, expressions[b].left)];
    if key.kind != ExpressionKind.Leaf || key.token.kind != TokenKind.String || item.kind != ExpressionKind.Leaf { return false; }
    let actual = literal_type(source, item.token);
    if actual == TYPE_UNKNOWN || (actual == TYPE_NULL && !checker.strict_null_checks) { return false; }
    let shape = annotated_record(checker, source, owner, target.start + 1, target.start + 2);
    if shape.parameters.start < shape.parameters.end { return false; }
    var fields: i64[>..<] = [];
    var choices: Token[>..<] = [];
    var at = shape.fields.start;
    var types = TYPE_UNKNOWN;
    var expected = TYPE_UNKNOWN;
    var matching = -1;
    while at < shape.fields.end {
        let field .= nodes[at];
        if field.kind != TypeSyntaxKind.ObjectProperty || field.end != at + 2 || field.optional ||
           field.token.kind != TokenKind.Identifier || !signature_atom(checker, Span { start: at + 1, end: field.end }) {
            return false;
        }
        let kind = primitive_type(source, nodes[at+1].token);
        if kind != TYPE_BOOLEAN && kind != TYPE_NUMBER && kind != TYPE_STRING { return false; }
        if spells(source, field.token, object_member_name(source, key.token)) { expected = kind; }
        if kind == actual { matching = if matching == -1 { at } else { -2 }; }
        types |= kind;
        fields.push(at);
        choices.push(field.token);
        at = field.end;
    }
    if fields.len < 2 || expected == actual { return false; }
    var selected = Diagnostics {};
    if !append_jsx_string_literal(source, key.token, selected) { return false; }
    // Report independent property errors before considering the relation
    // between keys and values. The latter is a failure of the whole object.
    if expected == TYPE_UNKNOWN || (types & actual) == 0 {
        var allowed = Diagnostics {};
        if !append_sorted_string_literals(source, choices, allowed) { return false; }
        var values = Diagnostics {};
        append_type(values, types);
        for field in [first, second] {
            if field == a && expected == TYPE_UNKNOWN {
                report_assignment_difference(checker, source, path, expressions[a].token.start, selected.text, allowed.text, false);
            } else if field == b && (types & actual) == 0 {
                report_assignment_difference(checker, source, path, expressions[b].token.start, primitive_name(actual), values.text, false);
            }
        }
        return true;
    }
    var wanted = Diagnostics {};
    if target.start + 2 == target.end {
        append_token(source, nodes[target.start].token, wanted.text);
        wanted.text.push('<');
        append_token(source, nodes[target.start+1].token, wanted.text);
        wanted.text.push('>');
    } else {
        sort(fields) { x, y => compare(object_member_name(source, nodes[x].token), object_member_name(source, nodes[y].token)) < 0 }
        for field in fields {
            var label = Diagnostics {};
            if !append_jsx_string_literal(source, nodes[field].token, label) { return false; }
            if wanted.text.len > 0 { wanted.text.append(" | "); }
            append_indexed_pair(wanted, name, label.text, property, primitive_name(primitive_type(source, nodes[field+1].token)), data < tag);
        }
    }
    var supplied = Diagnostics {};
    if reversed && actual == TYPE_BOOLEAN && matching >= 0 {
        var other = Diagnostics {};
        if !append_jsx_string_literal(source, nodes[matching].token, other) { return false; }
        append_indexed_pair(supplied, name, selected.text, property, object_member_name(source, item.token), true);
        report_assignment_difference(checker, source, path, offset, supplied.text, wanted.text, false);
        append_assignment_property_detail(checker, name, selected.text, other.text);
    } else {
        append_indexed_pair(supplied, name, selected.text, property, primitive_name(actual), reversed);
        report_assignment_difference(checker, source, path, offset, supplied.text, wanted.text, false);
        append_assignment_property_detail(checker, property, primitive_name(actual), primitive_name(expected));
    }
    return true;
}

// For a common-property check, Partial makes every property optional without
// changing the set of names. Index signatures and empty objects are not weak.
fn common_check_fields(checker: Checker&, source: const u8[:], owner: i64, syntax: Span, weak: bool) -> Span {
    let empty = Span { start: 0, end: 0 };
    if syntax.start < 0 || syntax.start >= syntax.end { return empty; }
    let partial = projection_builtin(checker, source, TypeView { syntax: syntax, owner: owner }, "Partial", 1);
    let first = if partial { syntax.start + 1 } else { syntax.start };
    let nodes = checker.type_members;
    if first + 1 >= syntax.end || nodes[first].kind != TypeSyntaxKind.Object ||
       nodes[first].end != syntax.end || nodes[first].base_end != syntax.end || nodes[first].keyof { return empty; }
    var at = first + 1;
    while at < syntax.end {
        let field .= nodes[at];
        if field.kind != TypeSyntaxKind.ObjectProperty || field.end <= at + 1 ||
           (weak && !partial && !field.optional) { return empty; }
        at = field.end;
    }
    return Span { start: first + 1, end: syntax.end };
}

fn append_common_check_type(checker: Checker&, source: const u8[:], syntax: Span, fields: Span, display: Diagnostics&) -> bool {
    let partial = checker.type_members[syntax.start].kind == TypeSyntaxKind.Generic;
    if partial { display.text.append("Partial<"); }
    if !append_jsx_object_annotation(checker, source, checker.declarations, fields, display, 8, true) { return false; }
    if partial { display.text.push('>'); }
    return true;
}

// Recognize the object or factory alternatives of a non-inference parameter.
// The position of NoInfer determines which parts retain the wrapper in errors.
fn no_infer_record_target(checker: Checker&, source: const u8[:], target: i64, generic: Span,
                           syntax: Span, record: const u8[:], display: Diagnostics&) -> bool {
    let nodes = checker.type_members;
    let outer = projection_builtin(checker, source, TypeView { syntax: syntax, owner: target }, "NoInfer", 1);
    var at = if outer { syntax.start + 1 } else { syntax.start };
    var direct = false;
    var factory = false;
    var wrapped_factory = false;
    while at < syntax.end {
        let part .= nodes[at];
        if part.intersection || part.end <= at || part.end > syntax.end { return false; }
        var binding = contextual_type_span(checker, source, at, part.end);
        let wrapped = !outer && projection_builtin(checker, source, TypeView { syntax: binding, owner: target }, "NoInfer", 1);
        if wrapped { binding.start += 1; }
        if type_parameter_index(source, nodes, generic, binding) == 0 {
            if direct || (!outer && !wrapped) { return false; }
            direct = true;
        } else {
            let signature = callable_annotation(checker, source, binding.start, binding.end);
            if factory || signature.generic_count != 0 || signature.parameters.start != signature.parameters.end ||
               signature.returns.start >= signature.returns.end { return false; }
            var result = signature.returns;
            if !outer && !wrapped {
                if !projection_builtin(checker, source, TypeView { syntax: result, owner: target }, "NoInfer", 1) { return false; }
                result.start += 1;
            }
            if type_parameter_index(source, nodes, generic, result) != 0 { return false; }
            wrapped_factory = wrapped;
            factory = true;
        }
        at = part.end;
    }
    if !direct { return false; }
    if factory {
        display.text.append(if wrapped_factory { "NoInfer<() => " } else if outer { "(() => " } else { "(() => NoInfer<" });
        display.text.append(record);
        display.text.append(if wrapped_factory { "> | " } else if outer { ") | " } else { ">) | " });
    }
    if !outer { display.text.append("NoInfer<"); }
    display.text.append(record);
    if !outer { display.text.push('>'); }
    return true;
}

fn check_no_infer_record(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                          call: const Expression&, start: i64, target: i64, syntax: Span) {
    let nodes = checker.type_members;
    let function .= checker.declarations[target];
    let generic = Span { start: function.generic_start, end: function.generic_end };
    let first .= checker.parameters[start];
    if function.generic_count != 1 || nodes[generic.start].const_parameter ||
       type_parameter_index(source, nodes, generic, Span { start: first.type_start, end: first.type_end }) != 0 { return; }
    let expressions = checker.expressions;
    let argument .= expressions[pipeline_argument(expressions, call, 1)];
    let initial, _, frozen = const_literal_source(checker, source, expressions, owner, pipeline_argument(expressions, call, 0));
    let input .= expressions[initial];
    if frozen || input.kind != ExpressionKind.Object || input.left < 0 { return; }
    // Literal constraints can preserve narrower types than the widened record.
    let bound = parameter_constraint(checker, generic.start);
    if bound.start < bound.end && !(bound.start + 1 == bound.end && spells(source, nodes[bound.start].token, "object")) {
        if nodes[bound.start].kind != TypeSyntaxKind.Object || nodes[bound.start].base_end != bound.end { return; }
        var at = bound.start + 1;
        while at < bound.end {
            let field .= nodes[at];
            if field.kind != TypeSyntaxKind.ObjectProperty || field.end != at + 2 { return; }
            let expected = primitive_type(source, nodes[at + 1].token);
            let value = object_literal_property(source, expressions, input.left, object_member_name(source, field.token));
            if value < 0 || (expected != TYPE_STRING && expected != TYPE_NUMBER) { return; }
            let actual = literal_assignment_field(checker, source, value);
            if actual.array || actual.types != expected { return; }
            at = field.end;
        }
    }
    var record = Diagnostics {};
    if !append_assignment_record(checker, source, AssignmentRecord { literal: input.left }, record) { return; }
    var display = Diagnostics {};
    if !no_infer_record_target(checker, source, target, generic, syntax, record.text, display) { return; }
    // Wrapping the whole union prevents contextual property elaboration.
    // Compare that argument as a record and keep the first failing key.
    let whole = nodes[syntax.start].end == syntax.end && nodes[syntax.start + 1].end < syntax.end;
    var extra = -1;
    var next = argument.left;
    while next >= 0 {
        let field .= expressions[next];
        if field.left < 0 || field.alternate >= 0 || field.token.kind != TokenKind.Identifier { return; }
        let property = object_member_name(source, field.token);
        let value = object_literal_property(source, expressions, input.left, property);
        if value < 0 {
            if extra < 0 { extra = next; }
            if whole { break; }
        } else {
            let expected = literal_assignment_field(checker, source, value);
            let actual = literal_assignment_field(checker, source, field.left);
            if expected.array || actual.array || (expected.types != TYPE_STRING && expected.types != TYPE_NUMBER) ||
               (actual.types != TYPE_STRING && actual.types != TYPE_NUMBER && actual.types != TYPE_BOOLEAN) { return; }
            if expected.types != actual.types {
                if whole {
                    var supplied = Diagnostics {};
                    if !append_assignment_record(checker, source, AssignmentRecord { literal: argument.left }, supplied) { return; }
                    report_assignment_difference(checker, source, path, argument.token.start, supplied.text, display.text, true);
                    append_assignment_property_detail(checker, property, primitive_name(actual.types), primitive_name(expected.types));
                } else {
                    report_assignment_difference(checker, source, path, field.token.start,
                                                 primitive_name(actual.types), primitive_name(expected.types), false);
                }
                return;
            }
        }
        next = field.right;
    }
    if extra < 0 { return; }
    let token = expressions[extra].token;
    let key = object_member_name(source, token);
    var suggestion = source[0..0];
    var best = (key.len * 2 / 5 + 1) * 10;
    next = input.left;
    while next >= 0 {
        let item .= expressions[next];
        let name = object_member_name(source, item.token);
        let score = property_spelling_distance(key, name, best);
        if score < best { suggestion = name; best = score; }
        next = item.right;
    }
    seek_diagnostic(checker, source, token.start);
    report_excess_property(checker.diagnostics, path, checker.position, key, display.text, suggestion);
    checker.failed = true;
}

// Only direct parameters supply candidates. A trailing NoInfer parameter
// checks those candidates after substitution, including all intersection keys.
fn check_no_infer_argument(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                            call: const Expression&, start: i64, target: i64) {
    let last = call.alternate - 1;
    let formal .= checker.parameters[start + last];
    let nodes = checker.type_members;
    var syntax = Span { start: formal.type_start, end: formal.type_end };
    if last == 1 && syntax.start < syntax.end &&
       (nodes[syntax.start].kind == TypeSyntaxKind.Generic || nodes[syntax.start].kind == TypeSyntaxKind.Group) &&
       checker.expressions[pipeline_argument(checker.expressions, call, 1)].kind == ExpressionKind.Object {
        check_no_infer_record(checker, source, path, owner, call, start, target, syntax);
        return;
    }
    if syntax.start >= syntax.end || (nodes[syntax.start].kind != TypeSyntaxKind.Generic &&
       nodes[syntax.start].kind != TypeSyntaxKind.Object) { return; }
    let function .= checker.declarations[target];
    if function.generic_count != last || !plain_generic_parameters(checker, function) { return; }
    let generic = Span { start: function.generic_start, end: function.generic_end };
    for slot in 0..last {
        let parameter .= checker.parameters[start + slot];
        if type_parameter_index(source, nodes, generic, Span { start: parameter.type_start, end: parameter.type_end }) != slot {
            return;
        }
    }
    let expressions = checker.expressions;
    let value = pipeline_argument(expressions, call, last as i32);
    if expressions[value].kind != ExpressionKind.Leaf { return; }
    let actual = literal_reference_annotation(checker, source, owner, value);
    let fields = common_check_fields(checker, source, owner, actual, false);
    if fields.start >= fields.end { return; }
    let outer = projection_builtin(checker, source, TypeView { syntax: syntax, owner: target }, "NoInfer", 1);
    if outer { syntax.start += 1; }
    var expected = Diagnostics {};
    var substituted = false;
    var at = syntax.start;
    while at < syntax.end {
        let part .= nodes[at];
        if at != syntax.start {
            if !part.intersection { return; }
            expected.text.append(" & ");
        }
        var binding = Span { start: at, end: part.end };
        let wrapped = !outer && projection_builtin(checker, source, TypeView { syntax: binding, owner: target }, "NoInfer", 1);
        if wrapped { binding.start += 1; }
        let slot = type_parameter_index(source, nodes, generic, binding);
        if slot >= 0 {
            if !outer && !wrapped { return; }
            let candidate = pipeline_argument(expressions, call, slot as i32);
            if expressions[candidate].kind != ExpressionKind.Leaf { return; }
            binding = literal_reference_annotation(checker, source, owner, candidate);
            substituted = true;
        } else if part.kind != TypeSyntaxKind.Object { return; }
        let wanted = common_check_fields(checker, source, owner, binding, true);
        if wanted.start >= wanted.end { return; }
        var item = fields.start;
        while item < fields.end {
            let key = object_member_name(source, nodes[item].token);
            let first, end = own_property_annotation(checker, source, key, wanted.start, wanted.end);
            if first < end { return; }
            item = nodes[item].end;
        }
        if wrapped { expected.text.append("NoInfer<"); }
        if !append_common_check_type(checker, source, binding, wanted, expected) { return; }
        if wrapped { expected.text.push('>'); }
        at = part.end;
    }
    if !substituted { return; }
    var supplied = Diagnostics {};
    if !append_common_check_type(checker, source, actual, fields, supplied) { return; }
    report_no_shared_properties(checker, source, path, expressions[value].token.start, supplied.text, expected.text);
}

// In { [P in K]: Identity<T>[] }, inference through a homomorphic map
// has lower priority than a direct T argument. Check the selected property
// against the widened value after both arguments have been inferred.
fn check_mapped_array_argument(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                               call: const Expression&, start: i64, generic: Span) {
    let nodes = checker.type_members;
    let object .= checker.parameters[start];
    let first = object.type_start;
    if first + 5 >= object.type_end || nodes[first].kind != TypeSyntaxKind.Mapped ||
       nodes[first].keyof || nodes[first].base_end != object.type_end ||
       nodes[first+1].kind != TypeSyntaxKind.MappedKey || !scan_spells(source, nodes[first].token.end, "[") { return; }
    let key .= checker.parameters[start+1];
    let value .= checker.parameters[start+2];
    if type_parameter_index(source, nodes, generic, Span { start: key.type_start, end: key.type_end }) != 0 ||
       type_parameter_index(source, nodes, generic, Span { start: value.type_start, end: value.type_end }) != 1 ||
       type_parameter_index(source, nodes, generic, Span { start: first+2, end: first+3 }) != 0 ||
       nodes[generic.start].end + 1 != generic.end { return; }
    let close = scan(source, nodes[first+2].token.end);
    if !spells(source, close, "]") || scan_spells(source, close.end, "-") { return; }
    let element = inference_projection(checker, source, nodes, first+3, object.type_end);
    if element.kind != InferenceShapeKind.Array || element.start + 2 != element.end ||
       nodes[element.start].kind != TypeSyntaxKind.Generic || nodes[element.start].arguments != 1 ||
       type_parameter_index(source, nodes, generic, Span { start: element.start+1, end: element.end }) != 1 { return; }
    let target = type_view_declaration(checker, source, TypeView {
        syntax: Span { start: element.start, end: element.end }, owner: owner,
    });
    if target < 0 { return; }
    let alias .= checker.declarations[target];
    if !alias.alias || alias.generic_count != 1 ||
       !homomorphic_identity(checker, source, alias, declaration_type_shape(nodes, alias)) { return; }
    let expressions = checker.expressions;
    let input = pipeline_argument(expressions, call, 0);
    let property .= expressions[pipeline_argument(expressions, call, 1)];
    let item .= expressions[pipeline_argument(expressions, call, 2)];
    if expressions[input].kind != ExpressionKind.Leaf || property.kind != ExpressionKind.Leaf ||
       property.token.kind != TokenKind.String || item.kind != ExpressionKind.Leaf { return; }
    let inferred = literal_type(source, item.token);
    if inferred != TYPE_NUMBER && inferred != TYPE_STRING && inferred != TYPE_BOOLEAN { return; }
    let name = object_member_name(source, property.token);
    // A key outside its constraint fails at the key argument. It cannot
    // select a property for inference from the object.
    var accepted = false;
    for i in generic.start+1..nodes[generic.start].base_end {
        let part .= nodes[i];
        if part.kind != TypeSyntaxKind.Name || part.keyof || part.intersection || part.end != i+1 { return; }
        if spells(source, part.token, "string") ||
           (part.token.kind == TokenKind.String && object_member_name(source, part.token) == name) ||
           (spells(source, part.token, "PropertyKey") && unshadowed_standard_type(checker, source, part.token)) {
            accepted = true;
        }
    }
    if !accepted { return; }
    let begin, end, _ = expression_annotation(checker, source, checker.declarations, expressions, owner, input);
    let left, right = object_member_span(checker, source, checker.declarations, begin, end);
    if left >= right { return; }
    let named = nodes[begin].kind == TypeSyntaxKind.Name && begin + 1 == end;
    if !named && nodes[begin].kind != TypeSyntaxKind.Object { return; }
    let implicit = checker.strict_null_checks && !checker.exact_optional_property_types;
    var supplied = Diagnostics {};
    if named { append_token(source, nodes[begin].token, supplied.text); }
    else { supplied.text.append("{ "); }
    var selected = -1;
    var at = left;
    while at < right {
        let field .= nodes[at];
        if field.kind != TypeSyntaxKind.ObjectProperty || field.end != at + 3 || field.token.kind != TokenKind.Identifier ||
           nodes[at+1].kind != TypeSyntaxKind.Name || nodes[at+1].keyof || nodes[at+2].kind != TypeSyntaxKind.ArraySuffix ||
           !keyword_type(source, nodes[at+1].token) || field.readonly_start >= 0 { return; }
        if spells(source, field.token, name) { selected = at; }
        if !named {
            append_token(source, field.token, supplied.text);
            supplied.text.append(if field.optional { "?: " } else { ": " });
            append_token(source, nodes[at+1].token, supplied.text);
            supplied.text.append("[]");
            if field.optional && implicit { supplied.text.append(" | undefined"); }
            supplied.text.append("; ");
        }
        at = field.end;
    }
    if selected < 0 { return; }
    if !named { supplied.text.push('}'); }
    let actual = nodes[selected+1].token;
    let optional = nodes[selected].optional;
    let wanted_optional = nodes[first+1].optional;
    let missing = optional && !wanted_optional;
    let primitive = primitive_type(source, actual);
    let same = spells(source, actual, "any") ||
               (primitive != TYPE_UNKNOWN && assignable(primitive, inferred, checker.strict_null_checks));
    if same && !missing { return; }
    var from = Diagnostics {};
    var to = Diagnostics {};
    append_token(source, actual, from.text);
    if inferred == TYPE_BOOLEAN {
        append_token(source, nodes[element.start].token, to.text);
        to.text.append("<boolean>");
    } else { append_type(to, inferred); }
    let a = from.text.len;
    let b = to.text.len;
    from.text.append("[]");
    to.text.append("[]");
    if implicit && optional { from.text.append(" | undefined"); }
    if implicit && wanted_optional { to.text.append(" | undefined"); }
    var expected = Diagnostics {};
    expected.text.append("{ ");
    expected.text.append(name);
    expected.text.append(if wanted_optional { "?: " } else { ": " });
    expected.text.append(to.text);
    expected.text.append("; }");
    report_assignment_difference(checker, source, path, expressions[call.right].token.start, supplied.text, expected.text,
                                 true, optional && wanted_optional && checker.exact_optional_property_types);
    if same && !implicit {
        checker.diagnostics.text.append("  Property '");
        checker.diagnostics.text.append(name);
        checker.diagnostics.text.append("' is optional in type '");
        checker.diagnostics.text.append(supplied.text);
        checker.diagnostics.text.append("' but required in type '");
        checker.diagnostics.text.append(expected.text);
        checker.diagnostics.text.append("'.\n");
        return;
    }
    // The target label includes its optional read type, but a required
    // source compares directly with the defined array constituent.
    if !optional { to.text.resize(b+2); }
    append_assignment_property_detail(checker, name, from.text, to.text);
    checker.diagnostics.text.append("    ");
    if implicit && missing {
        append_assignment_detail(checker.diagnostics, "undefined", to.text);
        return;
    }
    if implicit && optional {
        append_assignment_detail(checker.diagnostics, from.text[..a+2], to.text[..b+2]);
        checker.diagnostics.text.append("      ");
    }
    append_assignment_detail(checker.diagnostics, from.text[..a], to.text[..b]);
}

// Evaluate keyof a conditional key remapping for primitive property types.
// With strict null checks an optional read includes undefined, so the two
// directions of the extends test can select different keys.
fn check_filtered_key_argument(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                               input: Span, value: Token, offset: i64) -> bool {
    let nodes = checker.type_members;
    let start = input.start;
    if start + 3 != input.end || nodes[start].kind != TypeSyntaxKind.Generic || nodes[start].keyof ||
       nodes[start].arguments != 2 || nodes[start].end != input.end ||
       nodes[start+1].kind != TypeSyntaxKind.Name || nodes[start+1].keyof ||
       nodes[start+2].kind != TypeSyntaxKind.Name || nodes[start+2].keyof { return false; }
    let test = primitive_type(source, nodes[start+2].token);
    if test != TYPE_STRING && test != TYPE_NUMBER && test != TYPE_BOOLEAN && test != TYPE_BIGINT { return false; }
    let site = type_view_declaration(checker, source, TypeView { syntax: input, owner: owner });
    if site < 0 { return false; }
    let alias .= checker.declarations[site];
    if !alias.alias || alias.generic_count != 2 || alias.generic_start + 2 != alias.generic_end ||
       alias.type_start + 13 != alias.type_end { return false; }
    let object = object_member_name(source, nodes[alias.generic_start].token);
    let view = TypeView { syntax: Span { start: alias.type_start, end: alias.type_end }, owner: site };
    let bound_first = nodes[alias.type_start+4].kind == TypeSyntaxKind.Conditional;
    let filter, keep = filtered_object_keys(checker, source, view, object, true, bound_first);
    if filter.len == 0 || !spells(source, nodes[alias.generic_start+1].token, filter) { return false; }
    let first, last = object_member_span(checker, source, checker.declarations, start+1, start+2);
    if first >= last { return false; }
    var keys: Token[>..<] = [];
    var at = first;
    var total = 0;
    let supplied = object_member_name(source, value);
    while at < last {
        let field .= nodes[at];
        if field.kind != TypeSyntaxKind.ObjectProperty || field.end != at + 2 || field.base_end != at + 1 ||
           field.token.kind != TokenKind.Identifier || nodes[at+1].keyof { return false; }
        let typ = primitive_type(source, nodes[at+1].token);
        if typ != TYPE_STRING && typ != TYPE_NUMBER && typ != TYPE_BOOLEAN && typ != TYPE_BIGINT { return false; }
        let matches = typ == test && (bound_first || !field.optional || !checker.strict_null_checks);
        if matches == keep {
            if spells(source, field.token, supplied) { return false; }
            keys.push(field.token);
        }
        total += 1;
        at = field.end;
    }
    var expected = Diagnostics {};
    if keys.len == 0 { expected.text.append("never"); }
    else if keys.len == total && total > 1 {
        expected.text.append("keyof ");
        append_token(source, nodes[start+1].token, expected.text);
    } else if !append_sorted_string_literals(source, keys, expected) { return false; }
    var actual = Diagnostics {};
    if !append_jsx_string_literal(source, value, actual) { return false; }
    report_assignment_difference(checker, source, path, offset, actual.text, expected.text, true);
    return true;
}

// Reverse mapping over keyof U & keyof Bound infers only the keys in
// Bound. A missing required key makes inference fall back to the bound.
fn limited_identity_bound(checker: Checker&, source: const u8[:], owner: i64, callee: i64) -> Span {
    let empty = Span { start: 0, end: 0 };
    let expressions = checker.expressions;
    let nodes = checker.type_members;
    let target .= expressions[ungroup(expressions, callee)];
    var generic = -1;
    var input = empty;
    var bound = empty;
    if target.kind == ExpressionKind.Leaf {
        let index = result_function_target(checker, source, expressions, owner, callee);
        if index < 0 || checker.values[index].first_overload >= 0 { return empty; }
        let declaration .= checker.declarations[index];
        if declaration.generic_count != 1 || declaration.parameter_start + 1 != declaration.parameter_end ||
           declaration.rest_parameter { return empty; }
        let param .= checker.parameters[declaration.parameter_start];
        input = Span { start: param.type_start, end: param.type_end };
        generic = declaration.generic_start;
        bound = parameter_constraint(checker, generic);
    } else if target.kind == ExpressionKind.Call && !target.construct && !target.optional &&
              target.type_arguments == 1 && target.alternate == 0 {
        let index = module_const_reference(checker, source, expressions, owner, target.left);
        if index < 0 || checker.declarations[index].initializer < 0 { return empty; }
        let outer .= expressions[ungroup(expressions, checker.declarations[index].initializer)];
        if outer.kind != ExpressionKind.Arrow || outer.right >= 0 || outer.generic_start + 1 != outer.generic_end { return empty; }
        let returned = sole_return_expression(checker, outer);
        if returned < 0 { return empty; }
        let arrow .= expressions[ungroup(expressions, returned)];
        if arrow.kind != ExpressionKind.Arrow || arrow.right < 0 || arrow.generic_start + 2 != arrow.generic_end { return empty; }
        let param .= expressions[arrow.right];
        if param.right >= 0 || param.rest || !spells(source, nodes[arrow.generic_start + 1].token,
           object_member_name(source, nodes[outer.generic_start].token)) { return empty; }
        generic = arrow.generic_start;
        input = Span { start: param.left, end: param.alternate };
        bound = explicit_call_type_argument(nodes, target, 0);
    } else { return empty; }
    let at = input.start;
    let constraint = parameter_constraint(checker, generic);
    if at < 0 || at + 7 != input.end || constraint.start + 1 != constraint.end ||
       nodes[at].kind != TypeSyntaxKind.Mapped || nodes[at].end != input.end ||
       nodes[at + 1].kind != TypeSyntaxKind.MappedKey || nodes[at + 1].optional ||
       !nodes[at + 2].keyof || !nodes[at + 3].keyof || !nodes[at + 3].intersection ||
       nodes[at + 5].kind != TypeSyntaxKind.IndexSuffix ||
       !spells(source, nodes[at + 6].token, object_member_name(source, nodes[at + 1].token)) { return empty; }
    let name = object_member_name(source, nodes[generic].token);
    let limit = object_member_name(source, nodes[constraint.start].token);
    if !spells(source, nodes[at + 4].token, name) ||
       !((spells(source, nodes[at + 2].token, name) && spells(source, nodes[at + 3].token, limit)) ||
         (spells(source, nodes[at + 2].token, limit) && spells(source, nodes[at + 3].token, name))) { return empty; }
    let first, last = object_member_span(checker, source, checker.declarations, bound.start, bound.end);
    return Span { start: first, end: last };
}

fn check_limited_identity(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                          call: const Expression&, object: const Expression&) -> bool {
    if owner < 0 || call.construct || call.optional || call.type_arguments != 0 || call.spread_arguments ||
       object.object_spread || object.left < 0 { return false; }
    let fields = limited_identity_bound(checker, source, owner, call.left);
    if fields.start >= fields.end { return false; }
    let expressions = checker.expressions;
    let nodes = checker.type_members;
    var extra = -1;
    var invalid = -1;
    var expected = TYPE_UNKNOWN;
    var supplied = TYPE_UNKNOWN;
    var entry = object.left;
    var actual = Diagnostics {};
    actual.text.append("{ ");
    while entry >= 0 {
        let member .= expressions[entry];
        if member.token.kind != TokenKind.Identifier || member.alternate >= 0 || member.left < 0 { return false; }
        let name = object_member_name(source, member.token);
        let start, end = own_property_annotation(checker, source, name, fields.start, fields.end);
        if start >= end {
            if extra < 0 { extra = entry; }
        } else {
            let want = assignment_field_type(checker, source, Span { start: start, end: end });
            let have = literal_assignment_field(checker, source, member.left);
            if want.array || have.array || want.types == TYPE_UNKNOWN || have.types == TYPE_UNKNOWN { return false; }
            if invalid < 0 && want.types != have.types {
                invalid = entry;
                expected = want.types;
                supplied = have.types;
            }
            actual.text.append(name);
            actual.text.append(": ");
            append_type(actual, have.types);
            actual.text.append("; ");
        }
        entry = member.right;
    }
    actual.text.push('}');
    var inferred = Diagnostics {};
    var fallback = Diagnostics {};
    inferred.text.append("{ ");
    fallback.text.append("{ ");
    var missing: Span[5] = default<Span[5]>();
    var count = 0;
    // The intersected keyof union supplies the display order for both
    // inferred members and the fallback to the constraint.
    var keys: i64[>..<] = [];
    var next = fields.start;
    while next < fields.end {
        let field .= nodes[next];
        if field.kind != TypeSyntaxKind.ObjectProperty || field.token.kind != TokenKind.Identifier ||
           field.end != next + 2 || field.base_end != next + 1 { return false; }
        keys.push(next);
        next = field.end;
    }
    sort(keys) { x, y => compare(object_member_name(source, nodes[x].token), object_member_name(source, nodes[y].token)) < 0 }
    for at in keys {
        let field .= nodes[at];
        let name = object_member_name(source, field.token);
        let typ = primitive_type(source, nodes[at + 1].token);
        if typ != TYPE_STRING && typ != TYPE_NUMBER && typ != TYPE_BOOLEAN { return false; }
        fallback.text.append(name);
        fallback.text.append(": ");
        append_type(fallback, typ);
        if field.optional && checker.strict_null_checks { fallback.text.append(" | undefined"); }
        fallback.text.append("; ");
        let value = object_literal_property(source, expressions, object.left, name);
        if value >= 0 {
            let literal .= expressions[ungroup(expressions, value)];
            inferred.text.append(name);
            inferred.text.append(": ");
            if literal.kind == ExpressionKind.TypeAssertion { append_type(inferred, typ); }
            else if literal.kind != ExpressionKind.Leaf || !assignment_literal_text(source, literal.token, inferred) { return false; }
            inferred.text.append("; ");
        } else if !field.optional {
            if count < missing.len { missing[count] = Span { start: field.token.start, end: field.token.end }; }
            count += 1;
        }
    }
    fallback.text.push('}');
    inferred.text.push('}');
    if invalid >= 0 {
        report_assignment_difference(checker, source, path, expressions[invalid].token.start,
                                     primitive_name(supplied), primitive_name(expected), false);
        return true;
    }
    if extra >= 0 {
        let token = expressions[extra].token;
        seek_diagnostic(checker, source, token.start);
        report_excess_property(checker.diagnostics, path, checker.position, object_member_name(source, token),
                               if count > 0 { fallback.text[..] } else { inferred.text[..] }, "");
    } else if count > 0 {
        seek_diagnostic(checker, source, object.token.start);
        let shown = min(count, missing.len);
        report_missing_required_properties(checker.diagnostics, path, checker.position, actual.text, fallback.text,
                                           source, missing[..shown], count - shown);
    } else { return false; }
    checker.failed = true;
    return true;
}

// Indexing { [K in U]: T } by the same U exposes T. When inference falls
// back to its constraint, contextually check array elements at their own sites.
fn check_mapped_value_bound(checker: Checker&, source: const u8[:], path: const u8[:], call: const Expression&,
                           generic: Span, input: Span, value: i64, offset: i64, actual: u8) -> bool {
    let at = input.start;
    if at + 6 != input.end || generic.start >= generic.end || call.type_arguments != 0 { return false; }
    let nodes = checker.type_members;
    let head .= nodes[at];
    let key .= nodes[at + 1];
    if head.kind != TypeSyntaxKind.Mapped || head.keyof || head.base_end != at + 4 || head.end != input.end ||
       key.kind != TypeSyntaxKind.MappedKey || key.optional || key.end != head.base_end ||
       nodes[at + 4].kind != TypeSyntaxKind.IndexSuffix ||
       spells(source, nodes[at + 3].token, source[key.token.start..key.token.end]) { return false; }
    let domain = type_parameter_index(source, nodes, generic, Span { start: at + 2, end: at + 3 });
    let template = Span { start: at + 3, end: at + 4 };
    let result = type_parameter_index(source, nodes, generic, template);
    if domain < 0 || result < 0 || domain == result ||
       type_parameter_index(source, nodes, generic, Span { start: at + 5, end: input.end }) != domain { return false; }
    var next = generic.start;
    while next < generic.end {
        if nodes[next].base_end < nodes[next].end { return false; }
        next = nodes[next].end;
    }
    let bound = call_parameter_bound(checker, source, generic, call, template);
    let target = assignment_field_type(checker, source, bound);
    if target.types != TYPE_STRING && target.types != TYPE_NUMBER && target.types != TYPE_BOOLEAN { return false; }
    let expressions = checker.expressions;
    let input_value .= expressions[ungroup(expressions, value)];
    var supplied = Diagnostics {};
    if input_value.kind == ExpressionKind.Array {
        var item = input_value.left;
        var types = TYPE_UNKNOWN;
        while item >= 0 {
            let entry .= expressions[item];
            if entry.left < 0 || spells(source, entry.token, "...") { return false; }
            let element .= expressions[ungroup(expressions, entry.left)];
            if element.kind != ExpressionKind.Leaf { return false; }
            let kind = literal_type(source, element.token);
            if kind == TYPE_UNKNOWN { return false; }
            types |= kind;
            item = entry.right;
        }
        if types == TYPE_UNKNOWN { return false; }
        if target.array {
            if assignable(types, target.types, checker.strict_null_checks) { return false; }
            item = input_value.left;
            while item >= 0 {
                let entry .= expressions[item];
                let element .= expressions[ungroup(expressions, entry.left)];
                let kind = literal_type(source, element.token);
                if !assignable(kind, target.types, checker.strict_null_checks) {
                    seek_diagnostic(checker, source, element.token.start);
                    report_type_mismatch(checker.diagnostics, path, checker.position, kind, target.types);
                    checker.failed = true;
                }
                item = entry.right;
            }
            return true;
        }
        let union = (types & (types - 1)) != 0;
        if union { supplied.text.push('('); }
        append_type(supplied, types);
        if union { supplied.text.push(')'); }
        supplied.text.append("[]");
    } else {
        if actual == TYPE_UNKNOWN || actual == TYPE_NEVER || (actual & (actual - 1)) != 0 ||
           assignable(actual, if target.array { TYPE_UNKNOWN } else { target.types }, checker.strict_null_checks) {
            return false;
        }
        append_type(supplied, actual);
    }
    var wanted = Diagnostics {};
    append_assignment_field(wanted, target);
    report_assignment_difference(checker, source, path, offset, supplied.text, wanted.text, true);
    return true;
}

// For a homomorphic map, M<primitive> preserves the primitive. Resolve
// the selected field of M<Input>[key] with both the key and the original
// type arguments in scope, including a recursive application of M.
fn mapped_record_read(checker: Checker&, source: const u8[:], owner: i64, receiver: i64, field: const u8[:]) -> u8 {
    let access .= checker.expressions[receiver];
    if owner < 0 || access.kind != ExpressionKind.Property || access.optional { return TYPE_UNKNOWN; }
    let input = declared_collection_receiver(checker, source, checker.expressions, owner, access.left);
    let nodes = checker.type_members;
    if input.start >= input.end || nodes[input.start].kind != TypeSyntaxKind.Generic ||
       nodes[input.start].base_end != input.end || nodes[input.start].keyof { return TYPE_UNKNOWN; }
    let target = local_record_declaration(checker, source, input, owner);
    if target < 0 { return TYPE_UNKNOWN; }
    let alias .= checker.declarations[target];
    let at = alias.type_start;
    if !alias.alias || alias.generic_count != nodes[input.start].arguments || at + 4 >= alias.type_end ||
       nodes[at].kind != TypeSyntaxKind.Mapped || nodes[at].base_end != alias.type_end ||
       nodes[at + 1].kind != TypeSyntaxKind.MappedKey || nodes[at + 1].optional ||
       nodes[at + 2].kind != TypeSyntaxKind.Name || !nodes[at + 2].keyof || nodes[at + 2].end != at + 3 ||
       nodes[at + 3].kind != TypeSyntaxKind.Object || nodes[at + 3].base_end != alias.type_end { return TYPE_UNKNOWN; }
    let close = scan(source, nodes[at + 2].token.end);
    let colon = scan(source, close.end);
    if !spells(source, close, "]") || !spells(source, colon, ":") { return TYPE_UNKNOWN; }
    let object = object_member_name(source, nodes[at + 2].token);
    let key = object_member_name(source, nodes[at + 1].token);
    var param = alias.generic_start;
    var slot = 0;
    while param < alias.generic_end && !spells(source, nodes[param].token, object) {
        param = nodes[param].end;
        slot += 1;
    }
    if param >= alias.generic_end || object == key { return TYPE_UNKNOWN; }
    let args = TypeView { syntax: input, owner: owner };
    let record = type_argument_view(checker, args, slot).syntax;
    let start, end = object_member_span(checker, source, checker.declarations, record.start, record.end);
    let first, last = own_property_annotation(checker, source, object_member_name(source, access.token), start, end);
    if first >= last || nodes[first - 1].optional { return TYPE_UNKNOWN; }
    let a, b = own_property_annotation(checker, source, field, at + 4, alias.type_end);
    if a >= b || nodes[a - 1].optional { return TYPE_UNKNOWN; }
    let parameters = Span { start: alias.generic_start, end: alias.generic_end };
    var result = TypeView { syntax: Span { start: a, end: b }, owner: target };
    if nodes[a].kind == TypeSyntaxKind.Generic && !nodes[a].keyof && nodes[a].base_end == b &&
       nodes[a].arguments == alias.generic_count && local_record_declaration(checker, source, result.syntax, target) == target {
        // A bare parameter in the homomorphic slot passes through the
        // recursive alias's mapper once before the outer substitution.
        let nested = type_argument_view(checker, result, slot);
        let inner = type_parameter_index(source, nodes, parameters, nested.syntax);
        if inner >= 0 && spells(source, nodes[nested.syntax.start].token, key) { return TYPE_UNKNOWN; }
        result = if inner >= 0 { type_argument_view(checker, result, inner) } else { nested };
    }
    if mapped_source_property(checker, source, result, object, key) {
        return ambient_primitive_type(source, nodes, first, last);
    }
    let ordinal = type_parameter_index(source, nodes, parameters, result.syntax);
    if ordinal < 0 { return ambient_primitive_type(source, nodes, result.syntax.start, result.syntax.end); }
    if spells(source, nodes[result.syntax.start].token, key) { return TYPE_UNKNOWN; }
    let argument = type_argument_view(checker, args, ordinal).syntax;
    return ambient_primitive_type(source, nodes, argument.start, argument.end);
}

// Reverse mapping cannot infer T[K] from a non-function. Keep the
// surrounding signature and instantiate that indexed access with unknown.
fn append_mapped_callback_atom(checker: Checker&, source: const u8[:], syntax: Span, map: i64,
                               display: Diagnostics&) -> bool {
    let nodes = checker.type_members;
    let at = syntax.start;
    if signature_atom(checker, syntax) && primitive_type(source, nodes[at].token) != TYPE_UNKNOWN {
        return append_signature_atom(checker, source, syntax, display);
    }
    if (at + 3 != syntax.end && (at + 4 != syntax.end || !spells(source, nodes[at + 3].token, "undefined"))) ||
       nodes[at].kind != TypeSyntaxKind.Name || nodes[at].keyof || nodes[at].end != at + 3 ||
       nodes[at + 1].kind != TypeSyntaxKind.IndexSuffix ||
       !spells(source, nodes[at].token, object_member_name(source, nodes[map + 2].token)) ||
       !spells(source, nodes[at + 2].token, object_member_name(source, nodes[map + 1].token)) { return false; }
    display.text.append("unknown");
    return true;
}

fn mapped_callback_signature(checker: Checker&, source: const u8[:], owner: i64, syntax: Span,
                             display: Diagnostics&) -> bool, bool {
    let target = local_record_declaration(checker, source, syntax, owner);
    if target < 0 { return false, false; }
    let alias .= checker.declarations[target];
    let nodes = checker.type_members;
    let at = alias.type_start;
    if !alias.alias || alias.interface_type || alias.generic_count != 1 || alias.generic_start + 1 != alias.generic_end ||
       at + 4 >= alias.type_end || nodes[at].kind != TypeSyntaxKind.Mapped || nodes[at].base_end != alias.type_end ||
       nodes[at + 1].kind != TypeSyntaxKind.MappedKey || nodes[at + 2].kind != TypeSyntaxKind.Name ||
       !nodes[at + 2].keyof || nodes[at + 2].end != at + 3 ||
       !spells(source, nodes[at + 2].token, object_member_name(source, nodes[alias.generic_start].token)) ||
       nodes[at + 3].kind != TypeSyntaxKind.Function || nodes[at + 3].end != alias.type_end { return false, false; }
    let signature = callable_annotation(checker, source, at + 3, alias.type_end);
    if signature.returns.start >= signature.returns.end { return false, false; }
    display.text.push('(');
    var next = signature.parameters.start;
    while next < signature.parameters.end {
        let param .= nodes[next];
        if param.rest || param.optional || param.token.kind != TokenKind.Identifier { return false, false; }
        if next > signature.parameters.start { display.text.append(", "); }
        append_token(source, param.token, display.text);
        display.text.append(": ");
        if !append_mapped_callback_atom(checker, source, Span { start: next + 1, end: param.end }, at, display) {
            return false, false;
        }
        next = param.end;
    }
    display.text.append(") => ");
    return append_mapped_callback_atom(checker, source, signature.returns, at, display), nodes[at + 1].optional;
}

fn check_mapped_callback_inputs(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                                generic: Span, input: Span, value: i64) -> bool {
    let nodes = checker.type_members;
    let expressions = checker.expressions;
    let object .= expressions[ungroup(expressions, value)];
    if object.kind != ExpressionKind.Object || object.object_spread || generic.start + 2 != generic.end ||
       input.start >= input.end || nodes[input.start].kind != TypeSyntaxKind.Object { return false; }
    let end = nodes[input.start].end;
    if end < input.end && (nodes[end].kind != TypeSyntaxKind.Generic || !nodes[end].intersection ||
       nodes[end].end != input.end || !spells(source, nodes[end].token, "ThisType") ||
       !unshadowed_standard_type(checker, source, nodes[end].token)) { return false; }
    var direct = -1;
    var mapped = -1;
    var start = -1;
    var next = input.start + 1;
    while next < end {
        let field .= nodes[next];
        if field.kind != TypeSyntaxKind.ObjectProperty || field.optional { return false; }
        let at = next + 1;
        next = field.end;
        if at + 1 == next && direct < 0 {
            direct = type_parameter_index(source, nodes, generic, Span { start: at, end: next });
            if direct < 0 { return false; }
        } else if at + 2 == next && nodes[at].kind == TypeSyntaxKind.Generic && mapped < 0 {
            mapped = type_parameter_index(source, nodes, generic, Span { start: at + 1, end: next });
            if mapped < 0 { return false; }
            start = at;
        } else { return false; }
    }
    if direct < 0 || mapped < 0 || direct == mapped { return false; }
    let key = object_member_name(source, nodes[start - 1].token);
    let property = object_literal_property(source, expressions, object.left, key);
    if property < 0 { return false; }
    let members .= expressions[ungroup(expressions, property)];
    if members.kind != ExpressionKind.Object || members.object_spread { return false; }
    var wanted = Diagnostics {};
    let known, optional = mapped_callback_signature(checker, source, owner, Span { start: start, end: start + 2 }, wanted);
    if !known { return false; }
    var rejected = false;
    next = members.left;
    while next >= 0 {
        let entry .= expressions[next];
        next = entry.right;
        if entry.alternate >= 0 || entry.left < 0 || spells(source, entry.token, "...") { continue; }
        let index = ungroup(expressions, entry.left);
        let literal .= expressions[index];
        if literal.kind != ExpressionKind.Leaf { continue; }
        let actual = if undefined_guard(checker, source, checker.declarations[owner], expressions, index) {
            TYPE_UNDEFINED
        } else { literal_type(source, literal.token) };
        if actual == TYPE_UNKNOWN || (!checker.strict_null_checks && (actual & TYPE_NULLISH) != 0) { continue; }
        if optional && actual == TYPE_UNDEFINED {
            if !checker.exact_optional_property_types || members.left < 0 || expressions[members.left].right >= 0 ||
               entry.token.kind != TokenKind.Identifier { continue; }
            var parent = object.left;
            while parent >= 0 && expressions[parent].left != property { parent = expressions[parent].right; }
            if parent < 0 { continue; }
            let name = object_member_name(source, entry.token);
            var provided = Diagnostics {};
            provided.text.append("{ ");
            provided.text.append(name);
            provided.text.append(": undefined; }");
            var target = Diagnostics {};
            append_token(source, nodes[start].token, target.text);
            target.text.append("<{ ");
            target.text.append(name);
            target.text.append(": unknown; }>");
            report_assignment_difference(checker, source, path, expressions[parent].token.start,
                                         provided.text, target.text, false, true);
            append_assignment_property_detail(checker, name, "undefined", wanted.text);
            return true;
        }
        var supplied = Diagnostics {};
        append_type(supplied, actual);
        if optional && actual == TYPE_NULL && !checker.exact_optional_property_types {
            var union = Diagnostics {};
            union.text.push('(');
            union.text.append(wanted.text);
            union.text.append(") | undefined");
            report_assignment_difference(checker, source, path, entry.token.start, supplied.text, union.text, false);
        } else {
            report_assignment_difference(checker, source, path, entry.token.start, supplied.text, wanted.text, false);
        }
        rejected = true;
    }
    return rejected;
}

// A method taking Pick<X, K> infers K from the fresh argument. When X
// is S & Props<T>, the key still needs to satisfy the unknown S[K].
fn inherits_key_pick(checker: Checker&, source: const u8[:], child: i64, base: i64, name: const u8[:]) -> bool {
    let derived .= checker.all_declarations[child];
    for &member in checker.all_declarations[child + 1..child + 1 + derived.class_member_count] {
        if !member.static_member && (member.computed_key >= 0 || object_member_name(source, member.name) == name) {
            return false;
        }
    }
    let index = unique_instance_method(checker, source, IteratorClass { origin: base }, name);
    if index < 0 { return false; }
    let parent .= checker.all_declarations[base];
    let method .= checker.all_declarations[index];
    if parent.generic_count != 1 || method.generic_count != 1 || method.parameter_start + 1 != method.parameter_end ||
       method.rest_parameter { return false; }
    let nodes = checker.type_members;
    let bound = parameter_constraint(checker, method.generic_start);
    let parameter .= checker.parameters[method.parameter_start];
    let at = parameter.type_start;
    let receiver = object_member_name(source, nodes[parent.generic_start].token);
    return bound.start + 1 == bound.end && nodes[bound.start].kind == TypeSyntaxKind.Name &&
           nodes[bound.start].keyof && spells(source, nodes[bound.start].token, receiver) &&
           at + 3 == parameter.type_end && nodes[at].kind == TypeSyntaxKind.Generic && nodes[at].arguments == 2 &&
           nodes[at].base_end == parameter.type_end && !nodes[at].keyof && spells(source, nodes[at].token, "Pick") &&
           unshadowed_standard_type(checker, source, nodes[at].token) && spells(source, nodes[at + 1].token, receiver) &&
           spells(source, nodes[at + 2].token, object_member_name(source, nodes[method.generic_start].token));
}

fn append_pick_intersection(display: Diagnostics&, index: const u8[:], type_name: const u8[:],
                            leading: bool, optional: bool) {
    if leading { display.text.append(index); display.text.append(" & "); }
    if optional { display.text.push('('); }
    display.text.append(type_name);
    if optional { display.text.append(" | undefined)"); }
    if !leading { display.text.append(" & "); display.text.append(index); }
}

fn append_pick_failure(message: Diagnostics&, type_name: const u8[:], bound: const u8[:],
                       index: const u8[:], intersection: const u8[:], leading: bool, property_error: bool) {
    var depth = if property_error && bound.len == 0 { 1 } else { 2 };
    if bound.len > 0 {
        message.text.append("    ");
        append_assignment_detail(message, bound, intersection);
        depth += 1;
        if !leading {
            message.text.append("      ");
            append_assignment_detail(message, bound, type_name);
            message.text.append("        ");
            append_parameter_mismatch(message, bound, type_name, bound);
            depth += 2;
        }
    }
    let from = if leading && bound.len > 0 { bound } else { type_name };
    for _ in depth { message.text.append("  "); }
    append_assignment_detail(message, from, index);
    for _ in depth + 1 { message.text.append("  "); }
    append_parameter_mismatch(message, from, index, "");
}

fn check_inherited_pick_argument(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                                 callee: const Expression&, object: const Expression&) {
    let expressions = checker.expressions;
    let root = ungroup(expressions, callee.left);
    if object.left < 0 || expressions[root].kind != ExpressionKind.Leaf ||
       !spells(source, expressions[root].token, "this") { return; }
    let member .= expressions[object.left];
    if member.right >= 0 || member.left < 0 || member.alternate >= 0 || member.token.kind != TokenKind.Identifier { return; }
    let value = ungroup(expressions, member.left);
    if expressions[value].kind != ExpressionKind.Leaf || expressions[value].token.kind != TokenKind.Identifier { return; }
    let shape = class_property_receiver(checker, source, expressions, owner, root);
    let child = shape.origin;
    if shape.static || child < checker.declaration_base || child >= checker.declaration_base + checker.declarations.len { return; }
    let local .= checker.all_declarations[child];
    if !local.class_declaration || local.initializer < 0 || local.generic_count < 2 { return; }
    let reference .= expressions[ungroup(expressions, local.initializer)];
    let at = reference.type_start;
    let nodes = checker.type_members;
    if reference.kind != ExpressionKind.Leaf || at + 3 != reference.type_end ||
       nodes[at].argument_end != reference.type_end { return; }
    let leading = nodes[at].kind == TypeSyntaxKind.Name;
    let state = if leading { at } else { at + 2 };
    let props = if leading { at + 1 } else { at };
    if !nodes[if leading { props } else { state }].intersection ||
       !signature_atom(checker, Span { start: state, end: state + 1 }) ||
       nodes[props].kind != TypeSyntaxKind.Generic || nodes[props].keyof || nodes[props].base_end != props + 2 ||
       !signature_atom(checker, Span { start: props + 1, end: props + 2 }) { return; }
    let base = direct_class_base(checker, child, false);
    if base < 0 || !inherits_key_pick(checker, source, child, base, object_member_name(source, callee.token)) { return; }
    let state_name = object_member_name(source, nodes[state].token);
    let type_name = object_member_name(source, nodes[props + 1].token);
    let open = find_type_parameter(nodes, source, state_name, local.generic_start, local.generic_end);
    let param = find_type_parameter(nodes, source, type_name, local.generic_start, local.generic_end);
    if open < 0 || param < 0 || open == param || nodes[open].base_end != open + 1 { return; }
    let first, last, _ = expression_annotation(checker, source, checker.declarations, expressions, owner, value);
    if first < 0 || first + 1 != last || assignment_type_parameter(checker, source, first, last) != param { return; }
    let key = object_member_name(source, member.token);
    let prop_name = object_member_name(source, nodes[props].token);
    let declaration = type_view_target(checker, source, annotation_scope(checker, nodes[props].token), prop_name);
    if declaration < 0 { return; }
    let record .= checker.declarations[declaration];
    if !record.interface_type || record.generic_count != 1 { return; }
    let fields = declaration_type_shape(nodes, record);
    let start, end = own_property_annotation(checker, source, key, fields.start, fields.end);
    if !signature_atom(checker, Span { start: start, end: end }) ||
       !spells(source, nodes[start].token, object_member_name(source, nodes[record.generic_start].token)) { return; }
    let constraint = parameter_constraint(checker, param);
    var bound = Diagnostics {};
    if constraint.start < constraint.end {
        if !signature_atom(checker, constraint) { return; }
        let token = nodes[constraint.start].token;
        let name = object_member_name(source, token);
        if !contains_sorted_name("number string", name) {
            let origin = type_view_target(checker, source, annotation_scope(checker, token), name);
            if origin < 0 || !checker.declarations[origin].class_declaration ||
               checker.declarations[origin].class_member_count != 0 || checker.declarations[origin].initializer >= 0 { return; }
        }
        bound.text.append(name);
    }
    var domain = Diagnostics {};
    if leading { domain.text.append(state_name); domain.text.append(" & "); }
    domain.text.append(prop_name);
    domain.text.push('<');
    domain.text.append(type_name);
    domain.text.push('>');
    if !leading { domain.text.append(" & "); domain.text.append(state_name); }
    var index = Diagnostics {};
    index.text.append(state_name);
    index.text.append("[\"");
    index.text.append(key);
    index.text.append("\"]");
    var intersection = Diagnostics {};
    append_pick_intersection(intersection, index.text, type_name, leading, false);
    var wanted = Diagnostics {};
    let message = checker.diagnostics;
    let property_error = nodes[start - 1].optional && checker.strict_null_checks;
    if property_error {
        var optional = Diagnostics {};
        append_pick_intersection(optional, index.text, type_name, leading, true);
        if checker.exact_optional_property_types { wanted.text.append(optional.text); }
        else {
            wanted.text.push('(');
            wanted.text.append(domain.text);
            wanted.text.append(")[\"");
            wanted.text.append(key);
            wanted.text.append("\"] | undefined");
        }
        report_assignment_difference(checker, source, path, member.token.start, type_name, wanted.text, false);
        if bound.text.len > 0 { append_assignment_detail(message, bound.text, optional.text); }
        if !checker.exact_optional_property_types { return; }
        if bound.text.len > 0 { message.text.append("  "); }
        append_assignment_detail(message, type_name, intersection.text);
    } else {
        var supplied = Diagnostics {};
        supplied.text.append("{ ");
        supplied.text.append(key);
        supplied.text.append(": ");
        supplied.text.append(type_name);
        supplied.text.append("; }");
        wanted.text.append("Pick<");
        wanted.text.append(domain.text);
        wanted.text.append(", \"");
        wanted.text.append(key);
        wanted.text.append("\">");
        report_assignment_difference(checker, source, path, object.token.start, supplied.text, wanted.text, true);
        append_assignment_property_detail(checker, key, type_name, intersection.text);
    }
    append_pick_failure(message, type_name, bound.text, index.text, intersection.text, leading, property_error);
}

// A single object argument can supply both T (from T[]) and K (from
// K extends keyof T). Check the inferred key before reporting missing
// fields on the instantiated interface.
fn check_indexed_object_argument(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                                 generic: Span, input: Span, value: i64, offset: i64) -> bool {
    let nodes = checker.type_members;
    let expressions = checker.expressions;
    let object .= expressions[ungroup(expressions, value)];
    if object.kind != ExpressionKind.Object || object.object_spread || input.start + 3 != input.end ||
       !indexed_key_pair(checker, source, generic) { return false; }
    let head .= nodes[input.start];
    if head.kind != TypeSyntaxKind.Generic || head.arguments != 2 || head.keyof || head.base_end != input.end { return false; }
    for i in 2 {
        let start = input.start + 1 + i;
        if type_parameter_index(source, nodes, generic, Span { start: start, end: start + 1 }) != i { return false; }
    }
    let target = local_record_declaration(checker, source, input, owner);
    if target < 0 { return false; }
    let contract .= checker.declarations[target];
    let parameters = Span { start: contract.generic_start, end: contract.generic_end };
    if !contract.interface_type || contract.generic_count != 2 || !indexed_key_pair(checker, source, parameters) ||
       interface_heritage_end(nodes, contract.type_start, contract.type_end) != contract.type_start { return false; }
    let fields = declaration_type_shape(nodes, contract);
    var missing: Span[>..] = [];
    var array = -1;
    var key = -1;
    var count = 0;
    var at = fields.start;
    while at < fields.end {
        let field .= nodes[at];
        let annotation = Span { start: at + 1, end: field.end };
        at = field.end;
        if field.kind != TypeSyntaxKind.ObjectProperty || field.token.kind != TokenKind.Identifier { return false; }
        let name = object_member_name(source, field.token);
        let actual = object_literal_property(source, expressions, object.left, name);
        if actual < 0 {
            if !field.optional { missing.push(Span { start: field.token.start, end: field.token.end }); }
            continue;
        }
        count += 1;
        if type_parameter_index(source, nodes, parameters, annotation) == 1 {
            if key >= 0 { return false; }
            key = actual;
        } else {
            let item = array_element_annotation(checker, source, annotation.start, annotation.end);
            if type_parameter_index(source, nodes, parameters, item) == 0 {
                if array >= 0 { return false; }
                array = actual;
            } else if !signature_atom(checker, annotation) || primitive_type(source, nodes[annotation.start].token) == TYPE_UNKNOWN {
                return false;
            }
        }
    }
    if array < 0 || key < 0 || expressions[key].kind != ExpressionKind.Leaf ||
       !plain_projection_literal(source, expressions[key].token) { return false; }
    var element = Diagnostics {};
    var items = Diagnostics {};
    if !indexed_object_array(checker, source, expressions[array], element, items) { return false; }
    var literal = Diagnostics {};
    if !append_assignment_literal(source, expressions[key].token, literal) { return false; }
    var given = Diagnostics {};
    given.text.push('{');
    var next = object.left;
    while next >= 0 {
        let member .= expressions[next];
        next = member.right;
        if member.left < 0 || member.alternate >= 0 || member.token.kind != TokenKind.Identifier || count <= 0 { return false; }
        let name = object_member_name(source, member.token);
        let first, last = own_property_annotation(checker, source, name, fields.start, fields.end);
        if first >= last { return false; }
        count -= 1;
        given.text.push(' ');
        given.text.append(name);
        given.text.append(": ");
        if member.left == array {
            given.text.append(items.text);
            given.text.append("[]");
        } else if member.left == key {
            given.text.append(literal.text);
            let list .= expressions[array];
            if list.left >= 0 {
                let row .= expressions[expressions[list.left].left];
                if object_literal_property(source, expressions, row.left, object_member_name(source, expressions[key].token)) < 0 {
                    var keys = Diagnostics {};
                    var field = row.left;
                    while field >= 0 {
                        let entry .= expressions[field];
                        if entry.token.kind != TokenKind.Identifier { return false; }
                        if keys.text.len > 0 { keys.text.append(" | "); }
                        keys.text.push('"');
                        append_token(source, entry.token, keys.text);
                        keys.text.push('"');
                        field = entry.right;
                    }
                    if keys.text.len == 0 { return false; }
                    seek_diagnostic(checker, source, member.token.start);
                    report_named_type_mismatch(checker.diagnostics, path, checker.position, literal.text, keys.text);
                    checker.failed = true;
                    return true;
                }
            }
        } else {
            let actual .= expressions[member.left];
            if actual.kind != ExpressionKind.Leaf { return false; }
            let types = literal_type(source, actual.token);
            let expected = primitive_type(source, nodes[first].token);
            if types == TYPE_UNKNOWN || expected == TYPE_UNKNOWN { return false; }
            if !assignable(types, expected, checker.strict_null_checks) {
                seek_diagnostic(checker, source, member.token.start);
                report_type_mismatch(checker.diagnostics, path, checker.position, types, expected);
                checker.failed = true;
                return true;
            }
            if types == TYPE_BOOLEAN { append_token(source, actual.token, given.text); }
            else { append_type(given, types); }
        }
        given.text.push(';');
    }
    if count != 0 || missing.len == 0 { return false; }
    given.text.append(" }");
    var expected = Diagnostics {};
    append_token(source, head.token, expected.text);
    expected.text.push('<');
    expected.text.append(element.text);
    expected.text.append(", ");
    expected.text.append(literal.text);
    expected.text.push('>');
    let shown = if missing.len > 5 { 4 } else { missing.len };
    seek_diagnostic(checker, source, offset);
    report_missing_required_properties(checker.diagnostics, path, checker.position, given.text, expected.text,
                                       source, missing[..shown], missing.len - shown);
    checker.failed = true;
    return true;
}

// In <T, K extends keyof T>(obj: T, key: K, create: () => T[K]),
// the first two arguments can supply the factory result before its body
// is checked. Keep the full property type, including array element unions.
fn indexed_factory_context(checker: Checker&, source: const u8[:], owner: i64, call: const Expression&,
                           signature: CallableAnnotation) {
    if call.construct || call.spread_arguments || call.type_arguments != 0 || call.alternate != 3 ||
       signature.generic_count != 2 { return; }
    let nodes = checker.type_members;
    let parameters = signature.parameters;
    let generics = signature.generics;
    let constraint = parameter_constraint(checker, nodes[generics.start].end);
    if constraint.start + 1 != constraint.end || !nodes[constraint.start].keyof { return; }
    let table = nodes[generics.start].token;
    if !spells(source, nodes[constraint.start].token, source[table.start..table.end]) { return; }
    var at = parameters.start;
    for i in 2 {
        if at >= parameters.end || nodes[at].rest || nodes[at].optional ||
           type_parameter_index(source, nodes, generics, Span { start: at + 1, end: nodes[at].end }) != i { return; }
        at = nodes[at].end;
    }
    if at >= parameters.end || nodes[at].rest || nodes[at].end != parameters.end { return; }
    let factory = callable_annotation(checker, source, at + 1, parameters.end);
    let result = factory.returns;
    if factory.generic_count != 0 || factory.parameters.start != factory.parameters.end ||
       result.start + 3 != result.end || nodes[result.start + 1].kind != TypeSyntaxKind.IndexSuffix ||
       type_parameter_index(source, nodes, generics, Span { start: result.start, end: result.start + 1 }) != 0 ||
       type_parameter_index(source, nodes, generics, Span { start: result.start + 2, end: result.end }) != 1 { return; }
    let expressions = checker.expressions;
    let value = pipeline_argument(expressions, call, 2);
    let arrow .= expressions[value];
    if arrow.kind != ExpressionKind.Arrow || arrow.async_function || arrow.generator || arrow.right >= 0 || arrow.left < 0 ||
       arrow.type_start < arrow.type_end || arrow.generic_start < arrow.generic_end ||
       contains(checker.initializer_contexts, value) { return; }
    let body .= expressions[ungroup(expressions, arrow.left)];
    if body.kind != ExpressionKind.Array && body.kind != ExpressionKind.Object { return; }
    let key .= expressions[pipeline_argument(expressions, call, 1)];
    if key.kind != ExpressionKind.Leaf || key.token.kind != TokenKind.String { return; }
    let first, last, _ = expression_annotation(checker, source, checker.declarations, expressions, owner,
                                               pipeline_argument(expressions, call, 0));
    let start, end = property_annotation_named(checker, source, checker.declarations,
                                               object_member_name(source, key.token), first, last);
    if start >= end { return; }
    // The inferred result can have additional fields. Its members still get
    // context from the constraint, unlike an explicit return annotation.
    let context = Span { start: start, end: end };
    var constraint = context;
    if body.kind == ExpressionKind.Array {
        let element, _ = iterated_element_annotation(checker, source, checker.declarations, context, false);
        constraint = element;
    }
    insert(checker.initializer_contexts, value, InitializerContext {
        result: context, constraint: constraint, parameters: Span { start: -1, end: -1 }
    });
}

fn indexed_parameter_element(checker: Checker&, source: const u8[:], input: TypeView, bindings: TypeViewBinding[>..<]&) -> TypeView {
    let element = array_element_annotation(checker, source, input.syntax.start, input.syntax.end);
    return resolve_type_view(checker, source, type_view_slice(input, element.start, element.end), bindings);
}

fn set_indexed_element(checker: Checker&, source: const u8[:], annotation: Span, payload: CallbackParameter&, slot: i64) {
    var element = CallbackParameter {};
    set_callback_annotation(checker, source, annotation, element);
    payload.array = true;
    payload.array_element = element.types;
    payload.array_element_properties = element.properties;
    if slot >= 0 { insert(checker.indexed_callback_elements, slot, annotation); }
}

// Each node is one literal key in an indexed access observed in checked source.
struct IndexedSignaturePath { terminal: bool = false, children: bool = false }

fn collect_indexed_signature_paths(program: Program&, file: const ParsedFile&, file_id: i64) {
    let nodes = program.members[file.members.start..file.members.end];
    let source = program.sources[file.source.start..file.source.end];
    for &head, i in nodes {
        if head.arguments == 0 || head.keyof || head.base_end + 2 > head.end ||
           (head.kind != TypeSyntaxKind.Generic && head.kind != TypeSyntaxKind.Qualified) { continue; }
        var parent: i64 = -1;
        var at = head.base_end;
        while at < head.end {
            let suffix .= nodes[at];
            if suffix.kind != TypeSyntaxKind.IndexSuffix || suffix.end != at + 2 { break; }
            let token = nodes[at + 1].token;
            if token.kind != TokenKind.String && token.kind != TokenKind.Number { break; }
            let key = ScopedMemberName { owner: parent, name: object_member_name(source, token) };
            let child = get(program.indexed_signature_paths, key);
            let index: i64 = if child != null { child } else { program.indexed_signature_nodes.len };
            if child == null {
                insert(program.indexed_signature_paths, key, index);
                program.indexed_signature_nodes.push(IndexedSignaturePath {});
            }
            if parent >= 0 { program.indexed_signature_nodes[parent].children = true; }
            at = suffix.end;
            if at == head.end {
                program.indexed_signature_nodes[index].terminal = true;
                program.parsed[file_id].has_indexed_signature = true;
                var name = i;
                while name + 1 < head.base_end && nodes[name + 1].kind == TypeSyntaxKind.QueryProperty { name += 1; }
                insert(program.indexed_local_types, ScopedMemberName { owner: file_id, name: object_member_name(source, nodes[name].token) }, true);
            }
            parent = index;
        }
    }
}

fn indexed_signature_slot(checker: Checker&, source: const u8[:], span: Span) -> i32 {
    let nodes = checker.type_members;
    let head .= nodes[span.start];
    if head.arguments == 0 || head.keyof || head.end != span.end || head.base_end + 2 > span.end { return -1; }
    var parent: i64 = -1;
    var at = head.base_end;
    while at < span.end {
        let key = literal_type_index(checker, at, span.end);
        if key.kind != TokenKind.String && key.kind != TokenKind.Number { return -1; }
        let node = get(checker.indexed_signature_paths, ScopedMemberName { owner: parent, name: object_member_name(source, key) });
        if node == null { return -1; }
        parent = node;
        at += 2;
    }
    let name = object_member_name(source, head.token);
    if local_type_alias(checker, name, head.token.start) >= 0 || declared_type_parameter(checker, source, name) { return -1; }
    let local = type_view_declaration(checker, source, TypeView { syntax: span, owner: checker.type_owner });
    var origin = checker.declaration_base + local;
    if local < 0 {
        let imported, _ = named_annotation_origin(checker, source, span.start, head);
        origin = imported;
    }
    let slot = get(checker.indexed_signature_slots, Span { start: origin, end: parent });
    return if slot != null && slot + 1 < checker.published_call_arguments.len { slot } else { -1 };
}

// Follow only the property paths a consumer indexed. The declaring module resolves
// inherited fields and aliases, and the consuming module supplies its type arguments.
recursive fn publish_indexed_signatures(program: Program&, checker: Checker&, source: const u8[:], owner: i64,
                                        input: TypeView, fields: Span, bindings: TypeViewBinding[>..<]&,
                                        parent: i64 = -1, interface_members: bool = false) {
    let origin = checker.declaration_base + owner;
    let saved = bindings.len;
    for index in fields.start..fields.end {
        let field = program.object_callbacks[index];
        if field.discriminant >= 0 { continue; }
        let name = program.sources[field.name.start..field.name.end];
        let node = get(program.indexed_signature_paths, ScopedMemberName { owner: parent, name: name });
        if node == null { continue; }
        let path: i64 = node;
        let flags = program.indexed_signature_nodes[path];
        let terminal = flags.terminal && field.parameters.start >= 0;
        let children = flags.children && !field.optional && field.properties.start < field.properties.end;
        if !terminal && !children { continue; }
        bindings.resize(saved);
        var view = input;
        var end = -1;
        if interface_members {
            view, end = bound_field_group(checker, source, input, name, bindings, 16, true);
        } else {
            view, end = bound_member_group(checker, source, input, name, bindings, 16);
        }
        if view.syntax.start >= view.syntax.end { continue; }
        let key = Span { start: origin, end: path };
        if terminal && !contains(program.indexed_signature_slots, key) {
            let slot = publish_indexed_member_group(program, checker, source, origin, view, end, name, bindings);
            if slot >= 0 { insert(program.indexed_signature_slots, key, slot); }
        }
        if children { publish_indexed_signatures(program, checker, source, owner, view, field.properties, bindings, path); }
    }
    bindings.resize(saved);
}

fn publish_local_indexed_signatures(program: Program&, checker: Checker&, source: const u8[:], file: i64) {
    let previous = checker.type_owner;
    let start = program.call_arguments.len;
    let offset = program.parsed[file].source.start;
    for &decl, i in checker.declarations {
        if !decl.alias || decl.generic_count == 0 || !contains(program.indexed_local_types,
            ScopedMemberName { owner: file, name: object_member_name(source, decl.name) }) ||
           contains(program.augmentation_heads, checker.declaration_base + i) { continue; }
        checker.type_owner = i;
        let shape = declaration_type_shape(checker.type_members, decl);
        var active: i64[>..<] = [];
        var properties: ObjectCallback[>..<] = [];
        let fields = publish_object_callbacks(program, checker, source, checker.declarations, offset, shape, active, properties, decl.interface_type);
        var bindings: TypeViewBinding[>..<] = [];
        let view = generic_parameter_view(checker, i, shape, decl.generic_start, decl.generic_count, bindings);
        publish_indexed_signatures(program, checker, source, i, view, fields, bindings, -1, decl.interface_type);
    }
    checker.type_owner = previous;
    if start < program.call_arguments.len { refresh_class_callback_types(program, checker, false); }
}

fn publish_indexed_member_group(program: Program&, checker: Checker&, source: const u8[:], origin: i64,
                                first: TypeView, end: i64, name: const u8[:], bindings: TypeViewBinding[>..<]&) -> i32 {
    let offset = program.parsed[checker.file_id].source.start;
    let saved = bindings.len;
    var next = first.syntax.start - 1;
    var slots: i32[>..<] = [];
    while next < end {
        let at = next;
        let field .= checker.type_members[at];
        next = field.end;
        if field.kind != TypeSyntaxKind.ObjectProperty || object_member_name(source, field.token) != name { continue; }
        let view = type_view_slice(first, at + 1, next);
        bindings.resize(saved);
        let parameters = publish_bound_callback(program, checker, source, offset, view, bindings, origin, true);
        if parameters.start < 0 { return -1; }
        slots.push(store_callback_signature(program, parameters));
    }
    if slots.len == 0 { return -1; }
    let slot = slots[0];
    if slots.len > 1 {
        let start = program.indexed_overload_slots.len;
        program.indexed_overload_slots.append(slots);
        insert(program.indexed_overload_groups, slot, Span { start: start, end: program.indexed_overload_slots.len });
    }
    return slot;
}

// Follow defaults that name earlier parameters until reaching a supplied argument
// or a concrete default in the declaring module.
fn indexed_parameter_default(source: const u8[:], nodes: const TypeSyntax[:], generics: Span,
                             position: i32, supplied: i64) -> i32, Span {
    var current = position;
    let empty = Span { start: 0, end: 0 };
    while current >= supplied {
        var at = generics.start;
        for i in current { at = nodes[at].end; }
        let node .= nodes[at];
        let fallback = Span { start: node.base_end, end: node.end };
        if fallback.start >= fallback.end { return -1, empty; }
        let prior = type_parameter_index(source, nodes, Span { start: generics.start, end: at }, fallback);
        if prior < 0 { return -1, fallback; }
        current = prior as i32;
    }
    return current, empty;
}

fn specialize_indexed_overloads(checker: Checker&, source: const u8[:], group: Span, annotation: Span,
                                result: CallbackParameter[>..<]&) -> Span {
    let absent = Span { start: -1, end: -1 };
    var common: CallbackParameter[>..<] = [];
    var parameters = absent;
    for index in group.start..group.end {
        var formals: CallbackParameter[>..<] = [];
        parameters = specialize_callback_parameters(checker, source, checker.indexed_overload_slots[index], annotation, formals, -1);
        if formals.len == 0 { formals.append(checker.published_callback_types[parameters.start..parameters.end]); }
        if index != group.start && formals.len != common.len { return absent; }
        for formal, i in formals {
            if !merge_callback_parameter(checker, common, i, formal, index == group.start) { return absent; }
        }
    }
    result.append(common);
    return parameters;
}
