import json;
import os;
import parser;
import libraries;

struct DiagnosticEntry {
    position: DiagnosticPosition,
    code_start: i64 = 0,
    consumes_expect_error: bool = true,
    effect: bool = false,
    affects_exit: bool = true,
    extended_span: bool = false,
    start: i64,
}

root struct Diagnostics {
    text: u8[>..] = [],
    entries: DiagnosticEntry[>..] = [],
    track_entries: bool = false,
    // With `types: ["*"]`, installing a type package is enough to use it.
    wildcard_types: bool = false,
}

struct DiagnosticPosition {
    offset: i64,
    line: i64,
    column: i64,
}

// TypeScript reports one-based lines and UTF-16 columns.
fn advance_position(position: DiagnosticPosition&, source: const u8[:], end: i64) {
    var offset = position.offset;
    var line = position.line;
    var column = position.column;
    while offset < end {
        let byte = source[offset];
        let newline = line_break_width(source, offset, byte);
        if newline != 0 {
            line += 1;
            column = 1;
            offset += newline;
            if byte == 13 && offset < end && source[offset] == 10 { offset += 1; }
        } else {
            if byte < 0x80 || byte >= 0xc0 { column += if byte >= 0xf0 { 2 } else { 1 }; }
            offset += 1;
        }
    }
    position = DiagnosticPosition { offset: offset, line: line, column: column };
}

fn index_diagnostic_lines(source: const u8[:], starts: i64[>..]&) {
    starts.push(0);
    var offset = 0;
    while offset < source.len {
        offset = next_line_break(source, offset);
        if offset == source.len { break; }
        let byte = source[offset];
        let width = line_break_width(source, offset, byte);
        let crlf = byte == 13 && offset + 1 < source.len && source[offset + 1] == 10;
        offset += if crlf { 2 } else { width };
        starts.push(offset);
    }
}

fn indexed_diagnostic_position(source: const u8[:], starts: const i64[:], offset: i64) -> DiagnosticPosition {
    var first = 0;
    var end = starts.len;
    while first + 1 < end {
        let middle = first + (end - first) / 2;
        if starts[middle] <= offset { first = middle; }
        else { end = middle; }
    }
    var position = DiagnosticPosition { offset: starts[first], line: first + 1, column: 1 };
    advance_position(position, source, offset);
    return position;
}

fn primitive_name(kind: u8) -> const u8[:] {
    if kind == TYPE_NUMBER { return "number"; }
    if kind == TYPE_BIGINT { return "bigint"; }
    if kind == TYPE_STRING { return "string"; }
    if kind == TYPE_BOOLEAN { return "boolean"; }
    if kind == TYPE_VOID { return "void"; }
    if kind == TYPE_UNDEFINED { return "undefined"; }
    if kind == TYPE_NULL { return "null"; }
    if kind == TYPE_NEVER { return "never"; }
    return "unknown";
}

fn append_type(message: Diagnostics&, types: u8, boolean_label: const u8[:] = "") {
    var first = true;
    let members: u8[8] = [TYPE_VOID, TYPE_STRING, TYPE_NUMBER, TYPE_BIGINT, TYPE_BOOLEAN, TYPE_NULL, TYPE_UNDEFINED, TYPE_NEVER];
    for member in members {
        if (types & member) == 0 { continue; }
        if !first { message.text.append(" | "); }
        if member == TYPE_BOOLEAN && boolean_label.len > 0 { message.text.append(boolean_label); }
        else { message.text.append(primitive_name(member)); }
        first = false;
    }
}

fn append_concat_mismatch(message: Diagnostics&, actual: const u8[:], wanted: const u8[:], union: bool, bottom: bool) {
    message.text.append("Argument of type '");
    message.text.append(actual);
    message.text.append("[]' is not assignable to parameter of type '");
    if !bottom {
        message.text.append(wanted);
        message.text.append(" | ConcatArray<");
        message.text.append(wanted);
        message.text.append(">'.\n      Type '");
        message.text.append(actual);
        message.text.append("[]' is not assignable to type '");
    }
    message.text.append("ConcatArray<");
    message.text.append(wanted);
    message.text.append(">'.\n");
    let indent = if bottom { "      " } else { "        " };
    message.text.append(indent);
    message.text.append("The types returned by 'slice(...)' are incompatible between these types.\n");
    message.text.append(indent);
    message.text.append("  Type '");
    message.text.append(actual);
    message.text.append("[]' is not assignable to type '");
    if union { message.text.push('('); }
    message.text.append(wanted);
    if union { message.text.push(')'); }
    message.text.append("[]'.\n");
    message.text.append(indent);
    message.text.append("    Type '");
    message.text.append(actual);
    message.text.append("' is not assignable to type '");
    message.text.append(wanted);
    message.text.append("'.\n");
}

fn append_source_type(message: Diagnostics&, actual: u8, literal: const u8[:], fallback: u8,
                      boolean_label: const u8[:] = "") {
    if literal.len == 0 { append_type(message, actual, boolean_label); return; }
    if fallback == TYPE_UNKNOWN { message.text.append(literal); return; }
    // Broad primitive types precede fresh literals, then boolean and nullish constituents.
    let before = actual & ~(fallback | TYPE_BOOLEAN | TYPE_NULLISH);
    let after = actual & ~fallback & (TYPE_BOOLEAN | TYPE_NULLISH);
    if before != 0 { append_type(message, before); message.text.append(" | "); }
    message.text.append(literal);
    if after != 0 { message.text.append(" | "); append_type(message, after); }
}

fn append_union_mismatch(message: Diagnostics&, actual: u8, expected: u8, distinct_literals: bool = false,
                         named_target: const u8[:] = "", indent: const u8[:] = "",
                         fallback: u8 = TYPE_UNKNOWN, literal: const u8[:] = "") {
    if distinct_literals || (actual & (actual - 1)) != 0 {
        let members: u8[9] = [TYPE_UNDEFINED, TYPE_NULL, TYPE_VOID, TYPE_STRING & ~fallback,
                               TYPE_NUMBER & ~fallback, TYPE_BIGINT & ~fallback, fallback, TYPE_BOOLEAN, TYPE_NEVER];
        for member in members {
            if (actual & member) != 0 && !assignable(member, expected) {
                message.text.append(indent);
                message.text.append("  Type '");
                if member == fallback && (expected & (TYPE_NULLISH | TYPE_NEVER)) != 0 {
                    message.text.append(literal);
                } else { append_type(message, member); }
                message.text.append("' is not assignable to type '");
                if named_target.len > 0 { message.text.append(named_target); }
                else if (member & TYPE_NULLISH) == 0 && (expected & ~TYPE_NULLISH) != 0 {
                    append_type(message, expected & ~TYPE_NULLISH);
                } else { append_type(message, expected); }
                message.text.append("'.\n");
                break;
            }
        }
    }
}

fn report_type_mismatch(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition,
                        actual: u8, expected: u8, distinct_literals: bool = false, boolean_label: const u8[:] = "",
                        literal: const u8[:] = "", fallback: u8 = TYPE_UNKNOWN) {
    append_diagnostic_position(message, path, position);
    message.text.append("TS2322: Type '");
    append_source_type(message, actual, literal, fallback, boolean_label);
    message.text.append("' is not assignable to type '");
    append_type(message, argument_target(actual, expected));
    message.text.append("'.\n");
    append_union_mismatch(message, actual, expected, distinct_literals, "", "", fallback, literal);
}

fn report_exact_optional_write(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition,
                               actual: u8, expected: u8, input: const u8[:] = "", target: const u8[:] = "") {
    append_diagnostic_position(message, path, position);
    message.text.append("TS2412: Type '");
    if input.len > 0 { message.text.append(input); } else { append_type(message, actual); }
    message.text.append("' is not assignable to type '");
    if target.len > 0 { message.text.append(target); } else { append_type(message, expected); }
    message.text.append("' with 'exactOptionalPropertyTypes: true'. Consider adding 'undefined' to the type of the target.\n");
    if input.len == 0 { append_union_mismatch(message, actual, expected, false, target); }
}

fn report_named_type_mismatch(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition,
                              actual: const u8[:], expected: const u8[:]) {
    append_diagnostic_position(message, path, position);
    message.text.append("TS2322: Type '");
    message.text.append(actual);
    message.text.append("' is not assignable to type '");
    message.text.append(expected);
    message.text.append("'.\n");
}

fn report_parameter_assignment(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition,
                               actual: const u8[:], name: const u8[:], constraint: const u8[:]) {
    report_named_type_mismatch(message, path, position, actual, name);
    append_parameter_mismatch(message, actual, name, constraint);
}

fn append_parameter_mismatch(message: Diagnostics&, actual: const u8[:], name: const u8[:], constraint: const u8[:]) {
    message.text.append("  '");
    if constraint.len == 0 {
        message.text.append(name);
        message.text.append("' could be instantiated with an arbitrary type which could be unrelated to '");
        message.text.append(actual);
    } else {
        message.text.append(actual);
        message.text.append("' is assignable to the constraint of type '");
        message.text.append(name);
        message.text.append("', but '");
        message.text.append(name);
        message.text.append("' could be instantiated with a different subtype of constraint '");
        message.text.append(constraint);
    }
    message.text.append("'.\n");
}

fn report_unrelated_assertion(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition,
                              actual: u8, expected: u8, left: const u8[:] = "", right: const u8[:] = "") {
    append_diagnostic_position(message, path, position);
    if message.track_entries { message.entries[message.entries.len - 1].extended_span = true; }
    message.text.append("TS2352: Conversion of type '");
    if left.len > 0 { message.text.append(left); } else { append_type(message, actual); }
    message.text.append("' to type '");
    if right.len > 0 { message.text.append(right); } else { append_type(message, expected); }
    message.text.append("' may be a mistake because neither type sufficiently overlaps with the other. If this was intentional, convert the expression to 'unknown' first.\n");
}

fn report_generator_annotation(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition,
                               expected: u8, asynchronous: bool) {
    append_diagnostic_position(message, path, position);
    if expected == TYPE_VOID {
        message.text.append("TS2505: A generator cannot have a 'void' type annotation.\n");
        return;
    }
    message.text.append(if asynchronous { "TS2322: Type 'AsyncGenerator<any, any, unknown>'" }
                        else { "TS2322: Type 'Generator<any, any, unknown>'" });
    message.text.append(" is not assignable to type '");
    append_type(message, expected);
    message.text.append("'.\n");
}

fn report_jsx_excess_attribute(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition,
                               name: const u8[:], supplied: const u8[:], expected: const u8[:],
                               suggestion: const u8[:] = "") {
    append_diagnostic_position(message, path, position);
    message.text.append("TS2322: Type '");
    message.text.append(supplied);
    message.text.append("' is not assignable to type '");
    message.text.append(expected);
    message.text.append("'.\n  Property '");
    message.text.append(name);
    message.text.append("' does not exist on type '");
    message.text.append(expected);
    message.text.append("'.");
    if suggestion.len > 0 {
        message.text.append(" Did you mean '");
        message.text.append(suggestion);
        message.text.append("'?");
    }
    message.text.push('\n');
}

fn report_missing_required_properties(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition,
                                      supplied: const u8[:], expected: const u8[:],
                                      names: const u8[:], missing: const Span[:], remaining: i64 = 0,
                                      nested: bool = false, overload: bool = false) {
    if !nested && !overload { append_diagnostic_position(message, path, position); }
    if missing.len == 1 {
        let name = missing[0];
        message.text.append(if overload { "Property '" } else if nested { "  Property '" } else { "TS2741: Property '" });
        message.text.append(names[name.start..name.end]);
        message.text.append("' is missing in type '");
        message.text.append(supplied);
        message.text.append("' but required in type '");
        message.text.append(expected);
        message.text.append("'.\n");
        return;
    }
    message.text.append(if overload { "Type '" } else if nested { "  Type '" } else if remaining > 0 { "TS2740: Type '" } else { "TS2739: Type '" });
    message.text.append(supplied);
    message.text.append("' is missing the following properties from type '");
    message.text.append(expected);
    message.text.append("': ");
    for index in missing.len {
        if index > 0 { message.text.append(", "); }
        let name = missing[index];
        message.text.append(names[name.start..name.end]);
    }
    if remaining > 0 {
        message.text.append(", and ");
        format(message.text, remaining);
        message.text.append(" more.");
    }
    message.text.push(10);
}

fn append_diagnostic_position(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition,
                              consumes_expect_error: bool = true, severity: const u8[:] = "error", effect: bool = false,
                              affects_exit: bool = true) {
    if message.track_entries {
        message.entries.push(DiagnosticEntry { position: position, start: message.text.len,
                                               consumes_expect_error: consumes_expect_error, effect: effect, affects_exit: affects_exit });
    }
    message.text.append(path);
    message.text.push('(');
    format(message.text, position.line);
    message.text.push(',');
    format(message.text, position.column);
    message.text.append("): ");
    message.text.append(severity);
    message.text.push(' ');
    if message.track_entries { message.entries[message.entries.len - 1].code_start = message.text.len; }
}

fn append_types_field(message: Diagnostics&, packages: const u8[:]) {
    if !message.wildcard_types {
        message.text.append(" and then add ");
        message.text.append(packages);
        message.text.append(" to the types field in your tsconfig");
    }
    message.text.append(".\n");
}

fn report_missing_node_types(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition,
                             name: const u8[:]) {
    append_diagnostic_position(message, path, position);
    message.text.append(if message.wildcard_types { "TS2580: Cannot find name '" } else { "TS2591: Cannot find name '" });
    message.text.append(name);
    message.text.append("'. Do you need to install type definitions for node? Try `npm i --save-dev @types/node`");
    append_types_field(message, "'node'");
}

fn spelling_lower(byte: u8) -> u8 {
    return if byte >= 'A' && byte <= 'Z' { byte + 32 } else { byte };
}

// Costs are in tenths so case-only changes can cost less than other edits.
fn property_spelling_distance(name: const u8[:], candidate: const u8[:], limit: i64) -> i64 {
    let length_gap = max(name.len, candidate.len) - min(name.len, candidate.len);
    if length_gap > max(2, name.len * 34 / 100) || length_gap * 10 >= limit { return limit; }
    if candidate.len < 3 {
        if length_gap != 0 { return limit; }
        var distance = 0;
        for index in name.len {
            if spelling_lower(name[index]) != spelling_lower(candidate[index]) { return limit; }
            if name[index] != candidate[index] { distance += 1; }
        }
        return distance;
    }
    var row: i64[>..<] = [];
    for column in candidate.len + 1 { row.push(column * 10); }
    for index in name.len {
        var diagonal = row[0];
        row[0] = (index + 1) * 10;
        var cheapest = row[0];
        for column in candidate.len {
            let prior = row[column + 1];
            let a = name[index];
            let b = candidate[column];
            let replace = if a == b { 0 } else if spelling_lower(a) == spelling_lower(b) { 1 } else { 20 };
            let distance = min(diagonal + replace, min(prior, row[column]) + 10);
            row[column + 1] = distance;
            cheapest = min(cheapest, distance);
            diagonal = prior;
        }
        if cheapest >= limit { return limit; }
    }
    return row[candidate.len];
}

fn report_spread_overwrite(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition, name: const u8[:]) {
    append_diagnostic_position(message, path, position);
    message.text.append("TS2783: '");
    message.text.append(name);
    message.text.append("' is specified more than once, so this usage will be overwritten.\n");
}

fn report_repeated_property(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition,
                            name: const u8[:], previous: u8, current: u8,
                            first_label: const u8[:] = "", next_label: const u8[:] = "") {
    append_diagnostic_position(message, path, position);
    message.text.append("TS2717: Subsequent property declarations must have the same type.  Property '");
    message.text.append(name);
    message.text.append("' must be of type '");
    if first_label.len > 0 { message.text.append(first_label); } else { append_type(message, previous); }
    message.text.append("', but here has type '");
    if next_label.len > 0 { message.text.append(next_label); } else { append_type(message, current); }
    message.text.append("'.\n");
}

fn report_strict_identifier(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition,
                            name: const u8[:], class_scope: bool, module_scope: bool, restricted: bool) {
    append_diagnostic_position(message, path, position);
    if restricted {
        if class_scope {
            message.text.append("TS1210: Code contained in a class is evaluated in JavaScript's strict mode which does not allow this use of '");
            message.text.append(name);
            message.text.append("'. For more information, see https://developer.mozilla.org/en-US/docs/Web/JavaScript/Reference/Strict_mode.\n");
        } else {
            message.text.append(if module_scope { "TS1215: Invalid use of '" } else { "TS1100: Invalid use of '" });
            message.text.append(name);
            message.text.append(if module_scope { "'. Modules are automatically in strict mode.\n" } else { "' in strict mode.\n" });
        }
        return;
    }
    message.text.append(if class_scope { "TS1213" } else if module_scope { "TS1214" } else { "TS1212" });
    message.text.append(": Identifier expected. '");
    message.text.append(name);
    message.text.append("' is a reserved word in strict mode.");
    if class_scope { message.text.append(" Class definitions are automatically in strict mode."); }
    else if module_scope { message.text.append(" Modules are automatically in strict mode."); }
    message.text.push(10);
}

fn report_grammar_issue(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition,
                        source: const u8[:], issue: GrammarIssue) {
    if issue.code == 2669 {
        report_invalid_global_augmentation(message, path, position);
        return;
    }
    if issue.code == 1255 || issue.code == 1264 {
        report_assignment_assertion(message, path, position, issue.code);
        return;
    }
    if issue.code == 2300 {
        let name = property_name_token(source, issue.first_name);
        report_name_error(message, path, position, source[name.start..name.end], 2300);
        return;
    }
    append_diagnostic_position(message, path, position);
    match issue.code {
        1106 => { message.text.append("TS1106: The left-hand side of a 'for...of' statement may not be 'async'.\n"); },
        1005 => {
            if issue.first_name >= 0 { message.text.append("TS1005: 'symbol' expected.\n"); }
            else { message.text.append("TS1005: '{' expected.\n"); }
        },
        2313 => {
            if issue.property >= 0 && message.track_entries { message.entries[message.entries.len - 1].extended_span = true; }
            message.text.append("TS2313: Type parameter '");
            append_token(source, scan(source, issue.first_name), message.text);
            message.text.append("' has a circular constraint.\n");
        },
        2706 => { message.text.append("TS2706: Required type parameters may not follow optional type parameters.\n"); },
        2744 => { message.text.append("TS2744: Type parameter defaults can only reference previously declared type parameters.\n"); },
        2368, 2414, 2427, 2431, 2457 => {
            if issue.code == 2368 { message.text.append("TS2368: Type parameter"); }
            else if issue.code == 2414 { message.text.append("TS2414: Class"); }
            else if issue.code == 2427 { message.text.append("TS2427: Interface"); }
            else if issue.code == 2431 { message.text.append("TS2431: Enum"); }
            else { message.text.append("TS2457: Type alias"); }
            message.text.append(" name cannot be '");
            let name = scan(source, issue.start);
            message.text.append(object_member_name(source, name));
            message.text.append("'.\n");
        },
        1009 => { message.text.append("TS1009: Trailing comma not allowed.\n"); },
        1035 => { message.text.append("TS1035: Only ambient modules can use quoted names.\n"); },
        1036 => { message.text.append("TS1036: Statements are not allowed in ambient contexts.\n"); },
        1038 => { message.text.append("TS1038: A 'declare' modifier cannot be used in an already ambient context.\n"); },
        1540 => { message.text.append("TS1540: A 'namespace' declaration should not be declared using the 'module' keyword. Please use the 'namespace' keyword instead.\n"); },
        2435 => { message.text.append("TS2435: Ambient modules cannot be nested in other modules or namespaces.\n"); },
        2436 => { message.text.append("TS2436: Ambient module declaration cannot specify relative module name.\n"); },
        2439 => { message.text.append("TS2439: Import or export declaration in an ambient module declaration cannot reference module through relative module name.\n"); },
        2667 => { message.text.append("TS2667: Imports are not permitted in module augmentations. Consider moving them to the enclosing external module.\n"); },
        2668 => { message.text.append("TS2668: 'export' modifier cannot be applied to ambient modules and module augmentations since they are always visible.\n"); },
        2670 => { message.text.append("TS2670: Augmentations for the global scope should have 'declare' modifier unless they appear in already ambient context.\n"); },
        1079 => { message.text.append("TS1079: A 'declare' modifier cannot be used with an import declaration.\n"); },
        1120 => { message.text.append("TS1120: An export assignment cannot have modifiers.\n"); },
        1191 => { message.text.append("TS1191: An import declaration cannot have modifiers.\n"); },
        18058 => { message.text.append("TS18058: Default imports are not allowed in a deferred import.\n"); },
        18059 => { message.text.append("TS18059: Named imports are not allowed in a deferred import.\n"); },
        18060 => { message.text.append("TS18060: Deferred imports are only supported when the '--module' flag is set to 'esnext' or 'preserve'.\n"); },
        1193 => { message.text.append("TS1193: An export declaration cannot have modifiers.\n"); },
        1063 => { message.text.append("TS1063: An export assignment cannot be used in a namespace.\n"); },
        1194 => { message.text.append("TS1194: Export declarations are not permitted in a namespace.\n"); },
        1200 => { message.text.append("TS1200: Line terminator not permitted before arrow.\n"); },
        1211 => { message.text.append("TS1211: A class declaration without the 'default' modifier must have a name.\n"); },
        1324 => { message.text.append("TS1324: Dynamic imports only support a second argument when the '--module' option is set to 'esnext', 'node16', 'node18', 'node20', 'nodenext', or 'preserve'.\n"); },
        1325 => { message.text.append("TS1325: Argument of dynamic import cannot be spread element.\n"); },
        1326 => { message.text.append("TS1326: This use of 'import' is invalid. 'import()' calls can be written, but they must have parentheses and cannot have type arguments.\n"); },
        1330 => { message.text.append("TS1330: A property of an interface or type literal whose type is a 'unique symbol' type must be 'readonly'.\n"); },
        1331 => { message.text.append("TS1331: A property of a class whose type is a 'unique symbol' type must be both 'static' and 'readonly'.\n"); },
        1332 => { message.text.append("TS1332: A variable whose type is a 'unique symbol' type must be 'const'.\n"); },
        1333 => { message.text.append("TS1333: 'unique symbol' types may not be used on a variable declaration with a binding name.\n"); },
        1335 => { message.text.append("TS1335: 'unique symbol' types are not allowed here.\n"); },
        1346 => { message.text.append("TS1346: This parameter is not allowed with 'use strict' directive.\n"); },
        1347 => { message.text.append("TS1347: 'use strict' directive cannot be used with non-simple parameter list.\n"); },
        1354 => { message.text.append("TS1354: 'readonly' type modifier is only permitted on array and tuple literal types.\n"); },
        17012 => {
            message.text.append("TS17012: '");
            append_token(source, scan(source, issue.start), message.text);
            if issue.first_name >= 0 {
                message.text.append("' is not a valid meta-property for keyword 'import'. Did you mean 'meta'?\n");
            } else {
                message.text.append("' is not a valid meta-property for keyword 'new'. Did you mean 'target'?\n");
            }
        },
        2335 => { message.text.append("TS2335: 'super' can only be referenced in a derived class.\n"); },
        2336 => { message.text.append("TS2336: 'super' cannot be referenced in constructor arguments.\n"); },
        2337 => { message.text.append("TS2337: Super calls are not permitted outside constructors or in nested functions inside constructors.\n"); },
        2376 => { message.text.append("TS2376: A 'super' call must be the first statement in the constructor to refer to 'super' or 'this' when a derived class contains initialized properties, parameter properties, or private identifiers.\n"); },
        2377 => { message.text.append("TS2377: Constructors for derived classes must contain a 'super' call.\n"); },
        2401 => { message.text.append("TS2401: A 'super' call must be a root-level statement within a constructor of a derived class that contains initialized properties, parameter properties, or private identifiers.\n"); },
        2409 => { message.text.append("TS2409: Return type of constructor signature must be assignable to the instance type of the class.\n"); },
        2331 => { message.text.append("TS2331: 'this' cannot be referenced in a module or namespace body.\n"); },
        2332 => { message.text.append("TS2332: 'this' cannot be referenced in current location.\n"); },
        1166 => { message.text.append("TS1166: A computed property name in a class property declaration must have a simple literal type or a 'unique symbol' type.\n"); },
        7061 => { message.text.append("TS7061: A mapped type may not declare properties or methods.\n"); },
        2465 => { message.text.append("TS2465: 'this' cannot be referenced in a computed property name.\n"); },
        2466 => { message.text.append("TS2466: 'super' cannot be referenced in a computed property name.\n"); },
        2467 => { message.text.append("TS2467: A computed property name cannot reference a type parameter from its containing type.\n"); },
        2660 => { message.text.append("TS2660: 'super' can only be referenced in members of derived classes or object literal expressions.\n"); },
        2754 => { message.text.append("TS2754: 'super' may not use type arguments.\n"); },
        2816 => { message.text.append("TS2816: Cannot use 'this' in a static property initializer of a decorated class.\n"); },
        17000 => { message.text.append("TS17000: JSX attributes must only be assigned a non-empty 'expression'.\n"); },
        17001 => { message.text.append("TS17001: JSX elements cannot have multiple attributes with the same name.\n"); },
        17005 => { message.text.append("TS17005: A constructor cannot contain a 'super' call when its class extends 'null'.\n"); },
        17009 => { message.text.append("TS17009: 'super' must be called before accessing 'this' in the constructor of a derived class.\n"); },
        17011 => { message.text.append("TS17011: 'super' must be called before accessing a property of 'super' in the constructor of a derived class.\n"); },
        1097 => {
            message.text.append("TS1097: '");
            append_token(source, scan(source, issue.first_name), message.text);
            message.text.append("' list cannot be empty.\n");
        },
        1113 => { message.text.append("TS1113: A 'default' clause cannot appear more than once in a 'switch' statement.\n"); },
        1117 => { message.text.append("TS1117: An object literal cannot have multiple properties with the same name.\n"); },
        1118 => { message.text.append("TS1118: An object literal cannot have multiple get/set accessors with the same name.\n"); },
        1119 => { message.text.append("TS1119: An object literal cannot have property and accessor with the same name.\n"); },
        1172 => { message.text.append("TS1172: 'extends' clause already seen.\n"); },
        1173 => { message.text.append("TS1173: 'extends' clause must precede 'implements' clause.\n"); },
        1174 => { message.text.append("TS1174: Classes can only extend a single class.\n"); },
        1175 => { message.text.append("TS1175: 'implements' clause already seen.\n"); },
        1176 => { message.text.append("TS1176: Interface declaration cannot have 'implements' clause.\n"); },
        2386 => { message.text.append("TS2386: Overload signatures must all be optional or required.\n"); },
        2499 => { message.text.append("TS2499: An interface can only extend an identifier/qualified-name with optional type arguments.\n"); },
        2500 => { message.text.append("TS2500: A class can only implement an identifier/qualified-name with optional type arguments.\n"); },
        2687 => {
            let name = property_name_token(source, issue.first_name);
            message.text.append("TS2687: All declarations of '");
            append_token(source, name, message.text);
            message.text.append("' must have identical modifiers.\n");
        },
        1013 => { message.text.append("TS1013: A rest parameter or binding pattern may not have a trailing comma.\n"); },
        1014 => { message.text.append("TS1014: A rest parameter must be last in a parameter list.\n"); },
        2680 => { message.text.append("TS2680: A 'this' parameter must be the first parameter.\n"); },
        1070, 1090 => {
            message.text.append(if issue.code == 1070 { "TS1070: '" } else { "TS1090: '" });
            append_token(source, scan(source, issue.start), message.text);
            message.text.append(if issue.code == 1070 { "' modifier cannot appear on a type member.\n" }
                                else { "' modifier cannot appear on a parameter.\n" });
        },
        1102 => { message.text.append("TS1102: 'delete' cannot be called on an identifier in strict mode.\n"); },
        1098 => { message.text.append("TS1098: Type parameter list cannot be empty.\n"); },
        1099 => { message.text.append("TS1099: Type argument list cannot be empty.\n"); },
        1141 => { message.text.append("TS1141: String literal expected.\n"); },
        1142 => { message.text.append("TS1142: Line break not permitted here.\n"); },
        1147 => { message.text.append("TS1147: Import declarations in a namespace cannot reference a module.\n"); },
        1169, 1170 => {
            message.text.append(if issue.code == 1169 { "TS1169: A computed property name in an interface" }
                                else { "TS1170: A computed property name in a type literal" });
            message.text.append(" must refer to an expression whose type is a literal type or a 'unique symbol' type.\n");
        },
        1182 => { message.text.append("TS1182: A destructuring declaration must have an initializer.\n"); },
        1197 => { message.text.append("TS1197: Catch clause variable cannot have an initializer.\n"); },
        1242 => { message.text.append("TS1242: 'abstract' modifier can only appear on a class, method, or property declaration.\n"); },
        1246 => { message.text.append("TS1246: An interface property cannot have an initializer.\n"); },
        1247 => { message.text.append("TS1247: A type literal property cannot have an initializer.\n"); },
        1248 => { message.text.append("TS1248: A class member cannot have the 'const' keyword.\n"); },
        1275 => { message.text.append("TS1275: 'accessor' modifier can only appear on a property declaration.\n"); },
        1276 => { message.text.append("TS1276: An 'accessor' property cannot be declared optional.\n"); },
        1277 => { message.text.append("TS1277: 'const' modifier can only appear on a type parameter of a function, method or class\n"); },
        1030 => {
            let modifier = scan(source, issue.start);
            message.text.append("TS1030: '");
            append_token(source, modifier, message.text);
            message.text.append("' modifier already seen.\n");
        },
        1029 => {
            let modifier = scan(source, issue.start);
            if spells(source, modifier, "default") {
                message.text.append("TS1029: 'export' modifier must precede 'default' modifier.\n");
                return;
            }
            message.text.append("TS1029: '");
            message.text.append(source[modifier.start..modifier.end]);
            message.text.append("' modifier must precede '");
            append_token(source, scan(source, issue.first_name), message.text);
            message.text.append("' modifier.\n");
        },
        1040 => {
            message.text.append("TS1040: '");
            append_token(source, scan(source, issue.first_name), message.text);
            message.text.append("' modifier cannot be used in an ambient context.\n");
        },
        1243 => {
            message.text.append("TS1243: '");
            append_token(source, scan(source, issue.start), message.text);
            message.text.append("' modifier cannot be used with '");
            append_token(source, scan(source, issue.first_name), message.text);
            message.text.append("' modifier.\n");
        },
        1031 => {
            let modifier = scan(source, issue.start);
            message.text.append("TS1031: '");
            message.text.append(source[modifier.start..modifier.end]);
            message.text.append("' modifier cannot appear on class elements of this kind.\n");
        },
        1042 => {
            let modifier = scan(source, issue.start);
            message.text.append("TS1042: '");
            message.text.append(source[modifier.start..modifier.end]);
            message.text.append("' modifier cannot be used here.\n");
        },
        1044 => {
            let modifier = scan(source, issue.start);
            message.text.append("TS1044: '");
            message.text.append(source[modifier.start..modifier.end]);
            message.text.append("' modifier cannot appear on a module or namespace element.\n");
        },
        1024 => { message.text.append("TS1024: 'readonly' modifier can only appear on a property declaration or index signature.\n"); },
        1244 => { message.text.append("TS1244: Abstract methods can only appear within an abstract class.\n"); },
        1028 => { message.text.append("TS1028: Accessibility modifier already seen.\n"); },
        1049 => { message.text.append("TS1049: A 'set' accessor must have exactly one parameter.\n"); },
        1051 => { message.text.append("TS1051: A 'set' accessor cannot have an optional parameter.\n"); },
        1052 => { message.text.append("TS1052: A 'set' accessor parameter cannot have an initializer.\n"); },
        1053 => { message.text.append("TS1053: A 'set' accessor cannot have rest parameter.\n"); },
        1054 => { message.text.append("TS1054: A 'get' accessor cannot have parameters.\n"); },
        1089 => {
            message.text.append("TS1089: '");
            append_token(source, scan(source, issue.start), message.text);
            message.text.append("' modifier cannot appear on a constructor declaration.\n");
        },
        1092 => { message.text.append("TS1092: Type parameters cannot appear on a constructor declaration.\n"); },
        1094 => { message.text.append("TS1094: An accessor cannot have type parameters.\n"); },
        1095 => { message.text.append("TS1095: A 'set' accessor cannot have a return type annotation.\n"); },
        1341 => { message.text.append("TS1341: Class constructor may not be an accessor.\n"); },
        1368 => { message.text.append("TS1368: Class constructor may not be a generator.\n"); },
        2408 => { message.text.append("TS2408: Setters cannot return a value.\n"); },
        2784 => { message.text.append("TS2784: 'get' and 'set' accessors cannot declare 'this' parameters.\n"); },
        18006 => { message.text.append("TS18006: Classes may not have a field named 'constructor'.\n"); },
        1093 => { message.text.append("TS1093: Type annotation cannot appear on a constructor declaration.\n"); },
        1101 => { message.text.append("TS1101: 'with' statements are not allowed in strict mode.\n"); },
        2410 => { message.text.append("TS2410: The 'with' statement is not supported. All symbols in a 'with' block will have type 'any'.\n"); },
        1123 => { message.text.append("TS1123: Variable declaration list cannot be empty.\n"); },
        1039 => { message.text.append("TS1039: Initializers are not allowed in ambient contexts.\n"); },
        1491, 1495 => {
            let token = scan(source, issue.start);
            message.text.append(if issue.code == 1495 { "TS1495: '" } else { "TS1491: '" });
            append_token(source, token, message.text);
            message.text.append(if issue.code == 1495 { "' modifier cannot appear on an 'await using' declaration.\n" }
                                else { "' modifier cannot appear on a 'using' declaration.\n" });
        },
        1545, 1546 => {
            message.text.append(if issue.code == 1546 { "TS1546: 'await using'" } else { "TS1545: 'using'" });
            message.text.append(" declarations are not allowed in ambient contexts.\n");
        },
        1254 => { message.text.append("TS1254: A 'const' initializer in an ambient context must be a string or numeric literal or literal enum reference.\n"); },
        1316 => { message.text.append("TS1316: Global module exports may only appear at top level.\n"); },
        1184 => { message.text.append("TS1184: Modifiers cannot appear here.\n"); },
        1231 => { message.text.append("TS1231: An export assignment must be at the top level of a file or module declaration.\n"); },
        1232 => { message.text.append("TS1232: An import declaration can only be used at the top level of a namespace or module.\n"); },
        1233 => { message.text.append("TS1233: An export declaration can only be used at the top level of a namespace or module.\n"); },
        1234 => { message.text.append("TS1234: An ambient module declaration is only allowed at the top level in a file.\n"); },
        1235 => { message.text.append("TS1235: A namespace declaration is only allowed at the top level of a namespace or module.\n"); },
        1258 => { message.text.append("TS1258: A default export must be at the top level of a file or module declaration.\n"); },
        1294 => { message.text.append("TS1294: This syntax is not allowed when 'erasableSyntaxOnly' is enabled.\n"); },
        1344 => { message.text.append("TS1344: A label is not allowed here.\n"); },
        7027 => { message.text.append("TS7027: Unreachable code detected.\n"); },
        1114 => {
            let token = scan(source, issue.start);
            let name = source[token.start..token.end];
            message.text.append("TS1114: Duplicate label '");
            if token.escaped {
                var decoded: u8[>..] = [];
                if append_escaped_export_name(name, decoded) { message.text.append(decoded[..]); }
                else { message.text.append(name); }
            } else { message.text.append(name); }
            message.text.append("'.\n");
        },
        7028 => { message.text.append("TS7028: Unused label.\n"); },
        7029 => { message.text.append("TS7029: Fallthrough case in switch.\n"); },
        7030 => { message.text.append("TS7030: Not all code paths return a value.\n"); },
        1155 => { message.text.append("TS1155: 'const' declarations must be initialized.\n"); },
        1156 => {
            message.text.append("TS1156: '");
            let keyword = scan(source, issue.first_name);
            append_token(source, keyword, message.text);
            if spells(source, keyword, "await") { message.text.append(" using"); }
            message.text.append("' declarations can only be declared inside a block.\n");
        },
        1162 => { message.text.append("TS1162: An object member cannot be declared optional.\n"); },
        1164 => { message.text.append("TS1164: Computed property names are not allowed in enums.\n"); },
        1171 => { message.text.append("TS1171: A comma expression is not allowed in a computed property name.\n"); },
        1015 => { message.text.append("TS1015: Parameter cannot have question mark and initializer.\n"); },
        1016 => { message.text.append("TS1016: A required parameter cannot follow an optional parameter.\n"); },
        1017 => { message.text.append("TS1017: An index signature cannot have a rest parameter.\n"); },
        1018 => { message.text.append("TS1018: An index signature parameter cannot have an accessibility modifier.\n"); },
        1019 => { message.text.append("TS1019: An index signature parameter cannot have a question mark.\n"); },
        1020 => { message.text.append("TS1020: An index signature parameter cannot have an initializer.\n"); },
        7062 => { message.text.append("TS7062: Index signature, which lacks type annotation, implicitly has an 'any' type.\n"); },
        1021 => { message.text.append("TS1021: An index signature must have a type annotation.\n"); },
        1025 => { message.text.append("TS1025: An index signature cannot have a trailing comma.\n"); },
        1096 => { message.text.append("TS1096: An index signature must have exactly one parameter.\n"); },
        1047 => { message.text.append("TS1047: A rest parameter cannot be optional.\n"); },
        1048 => { message.text.append("TS1048: A rest parameter cannot have an initializer.\n"); },
        1186 => { message.text.append("TS1186: A rest element cannot have an initializer.\n"); },
        2370 => { message.text.append("TS2370: A rest parameter must be of an array type.\n"); },
        2462 => { message.text.append("TS2462: A rest element must be last in a destructuring pattern.\n"); },
        2463 => { message.text.append("TS2463: A binding pattern parameter cannot be optional in an implementation signature.\n"); },
        2501 => { message.text.append("TS2501: A rest element cannot contain a binding pattern.\n"); },
        2701 => { message.text.append("TS2701: The target of an object rest assignment must be a variable or a property access.\n"); },
        2778 => { message.text.append("TS2778: The target of an object rest assignment may not be an optional property access.\n"); },
        2566 => { message.text.append("TS2566: A rest element cannot have a property name.\n"); },
        5085 => { message.text.append("TS5085: A tuple member cannot be both optional and rest.\n"); },
        5086 => { message.text.append("TS5086: A labeled tuple element is declared as optional with a question mark after the name and before the colon, rather than after the type.\n"); },
        5087 => { message.text.append("TS5087: A labeled tuple element is declared as rest with a '...' before the name, rather than before the type.\n"); },
        1257 => { message.text.append("TS1257: A required element cannot follow an optional element.\n"); },
        1265 => { message.text.append("TS1265: A rest element cannot follow another rest element.\n"); },
        1266 => { message.text.append("TS1266: An optional element cannot follow a rest element.\n"); },
        2574 => { message.text.append("TS2574: A rest element type must be an array type.\n"); },
        1163 => { message.text.append("TS1163: A 'yield' expression is only allowed in a generator body.\n"); },
        1221 => { message.text.append("TS1221: Generators are not allowed in an ambient context.\n"); },
        1222 => { message.text.append("TS1222: An overload signature cannot be declared as a generator.\n"); },
        1228 => { message.text.append("TS1228: A type predicate is only allowed in return type position for functions and methods.\n"); },
        1183 => { message.text.append("TS1183: An implementation cannot be declared in ambient contexts.\n"); },
        1187 => { message.text.append("TS1187: A parameter property may not be declared using a binding pattern.\n"); },
        1317 => { message.text.append("TS1317: A parameter property cannot be declared using a rest parameter.\n"); },
        2369 => { message.text.append("TS2369: A parameter property is only allowed in a constructor implementation.\n"); },
        2371 => { message.text.append("TS2371: A parameter initializer is only allowed in a function or constructor implementation.\n"); },
        2392 => { message.text.append("TS2392: Multiple constructor implementations are not allowed.\n"); },
        2393 => { message.text.append("TS2393: Duplicate function implementation.\n"); },
        2398 => { message.text.append("TS2398: 'constructor' cannot be used as a parameter property name.\n"); },
        1262 => { message.text.append("TS1262: Identifier expected. 'await' is a reserved word at the top-level of a module.\n"); },
        2819 => {
            message.text.append("TS2819: Namespace name cannot be '");
            append_token(source, scan(source, issue.start), message.text);
            message.text.append("'.\n");
        },
        1359 => {
            message.text.append("TS1359: Identifier expected. '");
            append_token(source, scan(source, issue.start), message.text);
            message.text.append("' is a reserved word that cannot be used here.\n");
        },
        1390 => {
            message.text.append("TS1390: '");
            append_token(source, scan(source, issue.start), message.text);
            message.text.append("' is not allowed as a parameter name.\n");
        },
        1308 => { message.text.append("TS1308: 'await' expressions are only allowed within async functions and at the top levels of modules.\n"); },
        2523 => { message.text.append("TS2523: 'yield' expressions cannot be used in a parameter initializer.\n"); },
        2524 => { message.text.append("TS2524: 'await' expressions cannot be used in a parameter initializer.\n"); },
        2737 => { message.text.append("TS2737: BigInt literals are not available when targeting lower than ES2020.\n"); },
        2791 => {
            message.text.append("TS2791: Exponentiation cannot be performed on 'bigint' values unless the 'target' option is set to 'es2016' or later.\n");
        },
        18019 => {
            message.text.append("TS18019: '");
            append_token(source, scan(source, issue.start), message.text);
            message.text.append("' modifier cannot be used with a private identifier.\n");
        },
        1071 => {
            message.text.append("TS1071: '");
            append_token(source, scan(source, issue.start), message.text);
            message.text.append("' modifier cannot appear on an index signature.\n");
        },
        1451 => { message.text.append("TS1451: Private identifiers are only allowed in class bodies and may only be used as part of a class member declaration, property access, or on the left-hand-side of an 'in' expression\n"); },
        18010 => { message.text.append("TS18010: An accessibility modifier cannot be used with a private identifier.\n"); },
        18012 => { message.text.append("TS18012: '#constructor' is a reserved word.\n"); },
        18016 => { message.text.append("TS18016: Private identifiers are not allowed outside class bodies.\n"); },
        2804 => {
            message.text.append("TS2804: Duplicate identifier '");
            append_token(source, scan(source, issue.start), message.text);
            message.text.append("'. Static and instance elements cannot share the same private name.\n");
        },
        1363 => { message.text.append("TS1363: A type-only import can specify a default import or named bindings, but not both.\n"); },
        2206 => { message.text.append("TS2206: The 'type' modifier cannot be used on a named import when 'import type' is used on its import statement.\n"); },
        2207 => { message.text.append("TS2207: The 'type' modifier cannot be used on a named export when 'export type' is used on its export statement.\n"); },
        2714 => { message.text.append("TS2714: The expression of an export assignment must be an identifier or qualified name in an ambient context.\n"); },
        2858 => { message.text.append("TS2858: Import attribute values must be string literal expressions.\n"); },
        18061 => {
            message.text.append("TS18061: '");
            append_token(source, scan(source, issue.start), message.text);
            message.text.append("' is not a valid meta-property for keyword 'import'. Did you mean 'meta', 'defer', or 'source'?\n");
        },
        1319 => { message.text.append("TS1319: A default export can only be used in an ECMAScript-style module.\n"); },
        2378 => { message.text.append("TS2378: A 'get' accessor must return a value.\n"); },
        _ => { abort("unknown grammar diagnostic"); },
    }
}

fn report_static_conflict(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition,
                          name: const u8[:], constructor: const u8[:]) {
    append_diagnostic_position(message, path, position);
    message.text.append("TS2699: Static property '");
    message.text.append(name);
    message.text.append("' conflicts with built-in property 'Function.");
    message.text.append(name);
    message.text.append("' of constructor function '");
    message.text.append(constructor);
    message.text.append("'.\n");
}

fn report_excess_property(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition,
                          name: const u8[:], target: const u8[:], suggestion: const u8[:]) {
    append_diagnostic_position(message, path, position);
    if suggestion.len == 0 { message.text.append("TS2353: Object literal may only specify known properties, and '"); }
    else { message.text.append("TS2561: Object literal may only specify known properties, but '"); }
    message.text.append(name);
    message.text.append("' does not exist in type '");
    message.text.append(target);
    message.text.append("'.");
    if suggestion.len > 0 {
        message.text.append(" Did you mean to write '");
        message.text.append(suggestion);
        message.text.append("'?");
    }
    message.text.push(10);
}

fn report_member_visibility(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition,
                            code: i64, name: const u8[:], class_name: const u8[:], instance: const u8[:]) {
    append_diagnostic_position(message, path, position);
    if code == 18013 {
        message.text.append("TS18013: Property '");
        message.text.append(name);
        message.text.append("' is not accessible outside class '");
        message.text.append(class_name);
        message.text.append("' because it has a private identifier.\n");
        return;
    }
    if code == 18014 {
        message.text.append("TS18014: The property '");
        message.text.append(name);
        message.text.append("' cannot be accessed on type '");
        message.text.append(class_name);
        message.text.append("' within this class because it is shadowed by another private identifier with the same spelling.\n");
        return;
    }
    if code == 2445 || code == 2446 {
        message.text.append(if code == 2445 { "TS2445: Property '" } else { "TS2446: Property '" });
        message.text.append(name);
        message.text.append("' is protected and only accessible ");
        message.text.append(if code == 2445 { "within class '" } else { "through an instance of class '" });
        message.text.append(class_name);
        if code == 2445 { message.text.append("' and its subclasses.\n"); }
        else {
            message.text.append("'. This is an instance of class '");
            message.text.append(instance);
            message.text.append("'.\n");
        }
        return;
    }
    if code == 2855 {
        message.text.append("TS2855: Class field '");
        message.text.append(name);
        message.text.append("' defined by the parent class is not accessible in the child class via super.\n");
        return;
    }
    message.text.append(if code == 2513 { "TS2513: Abstract method '" } else { "TS2341: Property '" });
    message.text.append(name);
    message.text.append(if code == 2513 { "' in class '" } else { "' is private and only accessible within class '" });
    message.text.append(class_name);
    message.text.append(if code == 2513 { "' cannot be accessed via super expression.\n" } else { "'.\n" });
}

fn report_missing_property(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition,
                           name: const u8[:], type_name: const u8[:], suggestion: const u8[:] = "",
                           missing_dom: bool = false) {
    append_diagnostic_position(message, path, position);
    message.text.append(if missing_dom { "TS2812: Property '" }
                        else if suggestion.len == 0 { "TS2339: Property '" } else { "TS2551: Property '" });
    message.text.append(name);
    message.text.append("' does not exist on type '");
    message.text.append(type_name);
    message.text.append("'.");
    if missing_dom {
        message.text.append(" Try changing the 'lib' compiler option to include 'dom'.");
    } else if suggestion.len > 0 {
        message.text.append(" Did you mean '");
        message.text.append(suggestion);
        message.text.append("'?");
    }
    message.text.push(10);
}

fn report_instance_access_to_static(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition,
                                    name: const u8[:], type_name: const u8[:], class_name: const u8[:],
                                    index: const u8[:] = "") {
    append_diagnostic_position(message, path, position);
    message.text.append("TS2576: Property '");
    message.text.append(name);
    message.text.append("' does not exist on type '");
    message.text.append(type_name);
    message.text.append("'. Did you mean to access the static member '");
    message.text.append(class_name);
    if index.len > 0 {
        message.text.push('[');
        message.text.append(index);
        message.text.push(']');
    } else {
        message.text.push('.');
        message.text.append(name);
    }
    message.text.append("' instead?\n");
}

fn report_implicit_global_property(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition) {
    append_diagnostic_position(message, path, position);
    message.text.append("TS7017: Element implicitly has an 'any' type because type 'typeof globalThis' has no index signature.\n");
}

fn report_missing_global_index(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition,
                               key_type: const u8[:], property: const u8[:], quoted: bool, parameter: const u8[:]) {
    report_missing_object_index(message, path, position, "typeof globalThis", key_type, property, quoted, parameter);
}

fn report_missing_object_index(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition,
                               receiver: const u8[:], key_type: const u8[:], property: const u8[:],
                               quoted: bool, parameter: const u8[:]) {
    append_diagnostic_position(message, path, position);
    message.text.append("TS7053: Element implicitly has an 'any' type because expression of type '");
    if quoted {
        var literal: u8[>..] = [];
        json::format_string(literal, key_type);
        append_diagnostic_type(message, literal[..]);
    } else { message.text.append(key_type); }
    message.text.append("' can't be used to index type '");
    message.text.append(receiver);
    message.text.append("'.\n");
    if property.len > 0 || quoted {
        message.text.append("  Property '");
        message.text.append(property);
        message.text.append("' does not exist on type '");
        message.text.append(receiver);
        message.text.append("'.\n");
    } else if parameter.len > 0 {
        message.text.append("  No index signature with a parameter of type '");
        message.text.append(parameter);
        message.text.append("' was found on type '");
        message.text.append(receiver);
        message.text.append("'.\n");
    }
}

fn report_restricted_parameter_member(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition,
                                      name: const u8[:]) {
    append_diagnostic_position(message, path, position);
    message.text.append("TS4105: Private or protected member '");
    message.text.append(name);
    message.text.append("' cannot be accessed on a type parameter.\n");
}

fn report_generic_object_index(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition,
                               key: const u8[:], receiver: const u8[:]) {
    append_diagnostic_position(message, path, position);
    message.text.append("TS2536: Type '");
    message.text.append(key);
    message.text.append("' cannot be used to index type '");
    message.text.append(receiver);
    message.text.append("'.\n");
}

fn report_invalid_index_type(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition,
                             name: const u8[:]) {
    append_diagnostic_position(message, path, position);
    message.text.append("TS2538: Type '");
    message.text.append(name);
    message.text.append("' cannot be used as an index type.\n");
}

fn report_invalid_object_rest(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition) {
    append_diagnostic_position(message, path, position);
    message.text.append("TS2700: Rest types may only be created from object types.\n");
}

fn report_unknown_receiver(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition) {
    append_diagnostic_position(message, path, position);
    message.text.append("TS2571: Object is of type 'unknown'.\n");
}

fn report_unknown_binding(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition, name: const u8[:]) {
    append_diagnostic_position(message, path, position);
    message.text.append("TS18046: '");
    message.text.append(name);
    message.text.append("' is of type 'unknown'.\n");
}

fn missing_name_library(name: const u8[:]) -> const u8[:] {
    if name == "Map" || name == "Set" || name == "WeakMap" || name == "WeakSet" ||
       name == "Reflect" || name == "Iterator" || name == "AsyncIterator" { return "es2015"; }
    if name == "Atomics" || name == "SharedArrayBuffer" { return "es2017"; }
    if name == "AsyncIterable" || name == "AsyncIterableIterator" || name == "AsyncGenerator" ||
       name == "AsyncGeneratorFunction" { return "es2018"; }
    if name == "BigInt" || name == "BigInt64Array" || name == "BigUint64Array" { return "es2020"; }
    return "";
}

fn report_unknown_name(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition, name: const u8[:],
                       suggestion: const u8[:] = "", shorthand: bool = false) {
    if name == "document" || name == "console" {
        append_diagnostic_position(message, path, position);
        message.text.append("TS2584: Cannot find name '");
        message.text.append(name);
        message.text.append("'. Do you need to change your target library? Try changing the 'lib' compiler option to include 'dom'.\n");
        return;
    }
    if name == "Buffer" || name == "module" || name == "process" || name == "require" {
        report_missing_node_types(message, path, position, name);
        return;
    }
    let library = missing_name_library(name);
    if library.len > 0 {
        append_diagnostic_position(message, path, position);
        message.text.append("TS2583: Cannot find name '");
        message.text.append(name);
        message.text.append("'. Do you need to change your target library? Try changing the 'lib' compiler option to '");
        message.text.append(library);
        message.text.append("' or later.\n");
        return;
    }
    append_diagnostic_position(message, path, position);
    if suggestion.len > 0 {
        message.text.append("TS2552: Cannot find name '");
        message.text.append(name);
        message.text.append("'. Did you mean '");
        message.text.append(suggestion);
        message.text.append("'?\n");
        return;
    }
    if name == "$" {
        message.text.append(if message.wildcard_types { "TS2581" } else { "TS2592" });
        message.text.append(": Cannot find name '$'. Do you need to install type definitions for jQuery? ");
        message.text.append("Try `npm i --save-dev @types/jquery`");
        append_types_field(message, "'jquery'");
        return;
    }
    if name == "Bun" {
        message.text.append(if message.wildcard_types { "TS2867" } else { "TS2868" });
        message.text.append(": Cannot find name 'Bun'. Do you need to install type definitions for Bun? ");
        message.text.append("Try `npm i --save-dev @types/bun`");
        append_types_field(message, "'bun'");
        return;
    }
    if name == "describe" || name == "it" || name == "suite" || name == "test" || name == "beforeEach" {
        message.text.append(if message.wildcard_types { "TS2582: Cannot find name '" } else { "TS2593: Cannot find name '" });
        message.text.append(name);
        message.text.append("'. Do you need to install type definitions for a test runner? ");
        message.text.append("Try `npm i --save-dev @types/jest` or `npm i --save-dev @types/mocha`");
        append_types_field(message, "'jest' or 'mocha'");
        return;
    }
    if shorthand {
        message.text.append("TS18004: No value exists in scope for the shorthand property '");
        message.text.append(name);
        message.text.append("'. Either declare one or provide an initializer.\n");
        return;
    }
    message.text.append("TS2304: Cannot find name '");
    message.text.append(name);
    message.text.append("'.\n");
}

fn report_implicit_this(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition, global_capture: bool) {
    append_diagnostic_position(message, path, position);
    if global_capture { message.text.append("TS7041: The containing arrow function captures the global value of 'this'.\n"); }
    else { message.text.append("TS2683: 'this' implicitly has type 'any' because it does not have a type annotation.\n"); }
}

fn report_unnamed_parameter(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition,
                            name: const u8[:], ordinal: i64, rest: bool) {
    append_diagnostic_position(message, path, position);
    message.text.append("TS7051: Parameter has a name but no type. Did you mean 'arg");
    format(message.text, ordinal);
    message.text.append(": ");
    message.text.append(name);
    if rest { message.text.append("[]"); }
    message.text.append("'?\n");
}

fn report_implicit_any_parameter(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition,
                                 name: const u8[:], rest: bool) {
    append_diagnostic_position(message, path, position);
    message.text.append(if rest { "TS7019: Rest parameter '" } else { "TS7006: Parameter '" });
    message.text.append(name);
    message.text.append(if rest { "' implicitly has an 'any[]' type.\n" } else { "' implicitly has an 'any' type.\n" });
}

fn report_implicit_any_binding(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition,
                               name: const u8[:]) {
    append_diagnostic_position(message, path, position);
    message.text.append("TS7031: Binding element '");
    message.text.append(name);
    message.text.append("' implicitly has an 'any' type.\n");
}

fn report_implicit_any_variable(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition,
                                name: const u8[:], indeterminate: bool = false, array: bool = false) {
    append_diagnostic_position(message, path, position);
    message.text.append(if indeterminate { "TS7034: Variable '" } else { "TS7005: Variable '" });
    message.text.append(name);
    message.text.append(if indeterminate { "' implicitly has type 'any" } else { "' implicitly has an 'any" });
    if array { message.text.append("[]"); }
    message.text.append(if indeterminate { "' in some locations where its type cannot be determined.\n" }
                        else { "' type.\n" });
}

fn report_return_outside_function(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition) {
    append_diagnostic_position(message, path, position);
    message.text.append("TS1108: A 'return' statement can only be used within a function body.\n");
}

fn report_static_block_return(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition) {
    append_diagnostic_position(message, path, position);
    message.text.append("TS18041: A 'return' statement cannot be used inside a class static block.\n");
}

fn report_static_block_await(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition,
                             iteration: bool = false) {
    append_diagnostic_position(message, path, position);
    message.text.append(if iteration { "TS18038: 'for await' loops cannot be used inside a class static block.\n" }
                        else { "TS18037: 'await' expression cannot be used inside a class static block.\n" });
}

fn report_static_block_arguments(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition,
                                 class_name: const u8[:]) {
    append_diagnostic_position(message, path, position);
    if class_name.len == 0 {
        message.text.append("TS2815: 'arguments' cannot be referenced in property initializers or class static initialization blocks.\n");
    } else {
        message.text.append("TS2662: Cannot find name 'arguments'. Did you mean the static member '");
        message.text.append(class_name);
        message.text.append(".arguments'?\n");
    }
}

fn report_static_block_modifier(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition) {
    append_diagnostic_position(message, path, position);
    message.text.append("TS1184: Modifiers cannot appear here.\n");
}

fn report_decorator_placement(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition, code: i64) {
    append_diagnostic_position(message, path, position);
    if code == 1249 {
        message.text.append("TS1249: A decorator can only decorate a method implementation, not an overload.\n");
    } else if code == 1207 {
        message.text.append("TS1207: Decorators cannot be applied to multiple get/set accessors of the same name.\n");
    } else if code == 8038 {
        message.text.append("TS8038: Decorators may not appear after 'export' or 'export default' if they also appear before 'export'.\n");
    } else {
        message.text.append("TS1206: Decorators are not valid here.\n");
    }
}

fn report_static_type_parameter(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition) {
    append_diagnostic_position(message, path, position);
    message.text.append("TS2302: Static members cannot reference class type parameters.\n");
}

fn report_computed_property_key(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition) {
    append_diagnostic_position(message, path, position);
    message.text.append("TS2464: A computed property name must be of type 'string', 'number', 'symbol', or 'any'.\n");
}

fn report_shorthand_initializer(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition) {
    append_diagnostic_position(message, path, position);
    message.text.append("TS1312: Did you mean to use a ':'? An '=' can only follow a property name when the containing object literal is part of a destructuring pattern.\n");
}

fn report_duplicate_default_export(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition) {
    append_diagnostic_position(message, path, position);
    message.text.append("TS2528: A module cannot have multiple default exports.\n");
}

fn report_script_await(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition, iteration: bool = false) {
    append_diagnostic_position(message, path, position);
    message.text.append(if iteration { "TS1431: 'for await' loops" } else { "TS1375: 'await' expressions" });
    message.text.append(" are only allowed at the top level of a file when that file is a module, but this file has no imports or exports. Consider adding an empty 'export {}' to make this file a module.\n");
}

fn report_target_await(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition, iteration: bool = false) {
    append_diagnostic_position(message, path, position);
    message.text.append(if iteration { "TS1432: Top-level 'for await' loops" } else { "TS1378: Top-level 'await' expressions" });
    message.text.append(" are only allowed when the 'module' option is set to 'es2022', 'esnext', 'system', 'node16', 'node18', 'node20', 'nodenext', or 'preserve', and the 'target' option is set to 'es2017' or higher.\n");
}

fn report_for_await_context(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition) {
    append_diagnostic_position(message, path, position);
    message.text.append("TS1103: 'for await' loops are only allowed within async functions and at the top levels of modules.\n");
}

fn report_commonjs_await(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition) {
    append_diagnostic_position(message, path, position);
    message.text.append("TS1309: The current file is a CommonJS module and cannot use 'await' at the top level.\n");
}

fn report_invalid_global_augmentation(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition) {
    append_diagnostic_position(message, path, position);
    message.text.append("TS2669: Augmentations for the global scope can only be directly nested in external modules or ambient module declarations.\n");
}

fn report_missing_augmentation_target(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition,
                                      name: const u8[:]) {
    append_diagnostic_position(message, path, position);
    message.text.append("TS2664: Invalid module name in augmentation, module '");
    message.text.append(name);
    message.text.append("' cannot be found.\n");
}

fn report_augmentation_of_untyped_module(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition,
                                        name: const u8[:], target: const u8[:]) {
    append_diagnostic_position(message, path, position);
    message.text.append("TS2665: Invalid module name in augmentation. Module '");
    message.text.append(name);
    message.text.append("' resolves to an untyped module at '");
    message.text.append(target);
    message.text.append("', which cannot be augmented.\n");
}

fn report_augmentation_of_script(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition,
                                 target: const u8[:]) {
    append_diagnostic_position(message, path, position);
    message.text.append("TS2306: File '");
    message.text.append(target);
    message.text.append("' is not a module.\n");
}

fn report_type_as_namespace(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition, name: const u8[:]) {
    append_diagnostic_position(message, path, position);
    message.text.append("TS2702: '");
    message.text.append(name);
    message.text.append("' only refers to a type, but is being used as a namespace here.\n");
}

fn report_unknown_namespace(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition,
                            name: const u8[:], suggestion: const u8[:]) {
    append_diagnostic_position(message, path, position);
    message.text.append(if suggestion.len > 0 { "TS2833" } else { "TS2503" });
    message.text.append(": Cannot find namespace '");
    message.text.append(name);
    if suggestion.len > 0 {
        message.text.append("'. Did you mean '");
        message.text.append(suggestion);
        message.text.append("'?\n");
    } else { message.text.append("'.\n"); }
}

fn report_missing_namespace_member(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition,
                                    scope: const u8[:], name: const u8[:], suggestion: const u8[:] = "") {
    append_diagnostic_position(message, path, position);
    if suggestion.len > 0 {
        message.text.append("TS2724: '");
        message.text.append(scope);
        message.text.append("' has no exported member named '");
        message.text.append(name);
        message.text.append("'. Did you mean '");
        message.text.append(suggestion);
        message.text.append("'?\n");
        return;
    }
    message.text.append("TS2694: Namespace '");
    message.text.append(scope);
    message.text.append("' has no exported member '");
    message.text.append(name);
    message.text.append("'.\n");
}

fn report_type_as_namespace(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition,
                            name: const u8[:], property: const u8[:]) {
    append_diagnostic_position(message, path, position);
    message.text.append("TS2713: Cannot access '");
    message.text.append(name);
    message.text.push('.');
    message.text.append(property);
    message.text.append("' because '");
    message.text.append(name);
    message.text.append("' is a type, but not a namespace. Did you mean to retrieve the type of the property '");
    message.text.append(property);
    message.text.append("' in '");
    message.text.append(name);
    message.text.append("' with '");
    message.text.append(name);
    message.text.append("[\"");
    message.text.append(property);
    message.text.append("\"]'?\n");
}

fn report_namespace_as_type(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition,
                            name: const u8[:]) {
    append_diagnostic_position(message, path, position);
    message.text.append("TS2709: Cannot use namespace '");
    message.text.append(name);
    message.text.append("' as a type.\n");
}

fn report_namespace_as_value(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition,
                              name: const u8[:]) {
    append_diagnostic_position(message, path, position);
    message.text.append("TS2708: Cannot use namespace '");
    message.text.append(name);
    message.text.append("' as a value.\n");
}

fn report_default_export_merge(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition,
                               name: const u8[:]) {
    append_diagnostic_position(message, path, position);
    message.text.append("TS2652: Merged declaration '");
    message.text.append(name);
    message.text.append("' cannot include a default export declaration. Consider adding a separate 'export default ");
    message.text.append(name);
    message.text.append("' declaration instead.\n");
}

fn report_namespace_merge_export(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition,
                                 name: const u8[:]) {
    append_diagnostic_position(message, path, position);
    message.text.append("TS2395: Individual declarations in merged declaration '");
    message.text.append(name);
    message.text.append("' must be all exported or all local.\n");
}

fn report_satisfies_mismatch(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition,
                             actual: u8, expected: u8) {
    append_diagnostic_position(message, path, position);
    message.text.append("TS1360: Type '");
    append_type(message, actual);
    message.text.append("' does not satisfy the expected type '");
    append_type(message, expected);
    message.text.append("'.\n");
}

fn report_instanceof_operand(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition, left: bool) {
    append_diagnostic_position(message, path, position);
    if left {
        message.text.append("TS2358: The left-hand side of an 'instanceof' expression must be of type 'any', an object type or a type parameter.\n");
    } else {
        message.text.append("TS2359: The right-hand side of an 'instanceof' expression must be either of type 'any', a class, function, or other type assignable to the 'Function' interface type, or an object type with a 'Symbol.hasInstance' method.\n");
    }
}

fn report_inherited_member_form(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition,
                                code: i64, parent: const u8[:], child: const u8[:], name: const u8[:]) {
    append_diagnostic_position(message, path, position);
    message.text.append(if code == 2423 { "TS2423: Class '" } else if code == 2426 { "TS2426: Class '" } else { "TS2425: Class '" });
    message.text.append(parent);
    message.text.append("' defines instance member ");
    message.text.append(if code == 2423 { "function '" } else if code == 2426 { "accessor '" } else { "property '" });
    message.text.append(name);
    message.text.append("', but extended class '");
    message.text.append(child);
    message.text.append(if code == 2423 { "' defines it as instance member accessor.\n" } else { "' defines it as instance member function.\n" });
}

fn report_override_without_base(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition,
                                name: const u8[:]) {
    append_diagnostic_position(message, path, position);
    message.text.append("TS4112: This member cannot have an 'override' modifier because its containing class '");
    message.text.append(name);
    message.text.append("' does not extend another class.\n");
}

fn report_base_override(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition,
                        base: const u8[:], modifier: bool, parameter: bool, abstract: bool, suggestion: const u8[:]) {
    append_diagnostic_position(message, path, position);
    if modifier {
        message.text.append(if suggestion.len > 0 { "TS4117" } else { "TS4113" });
        message.text.append(": This member cannot have an 'override' modifier because it is not declared in the base class '");
    } else if parameter {
        message.text.append("TS4115: This parameter property must have an 'override' modifier because it overrides a member in base class '");
    } else if abstract {
        message.text.append("TS4116: This member must have an 'override' modifier because it overrides an abstract method that is declared in the base class '");
    } else {
        message.text.append("TS4114: This member must have an 'override' modifier because it overrides a member in the base class '");
    }
    message.text.append(base);
    message.text.append("'.");
    if suggestion.len > 0 {
        message.text.append(" Did you mean '");
        message.text.append(suggestion);
        message.text.append("'?");
    }
    message.text.append("\n");
}

fn report_invalid_class_base(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition, display: const u8[:]) {
    append_diagnostic_position(message, path, position);
    message.text.append("TS2507: Type '");
    message.text.append(display);
    message.text.append("' is not a constructor function type.\n");
}

fn report_invalid_delete(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition, code: i64) {
    append_diagnostic_position(message, path, position);
    if code == 2703 {
        message.text.append("TS2703: The operand of a 'delete' operator must be a property reference.\n");
    } else if code == 2704 {
        message.text.append("TS2704: The operand of a 'delete' operator cannot be a read-only property.\n");
    } else if code == 18011 {
        message.text.append("TS18011: The operand of a 'delete' operator cannot be a private identifier.\n");
    } else {
        message.text.append("TS2790: The operand of a 'delete' operator must be optional.\n");
    }
}

fn report_uninitialized_field(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition, name: const u8[:]) {
    append_diagnostic_position(message, path, position);
    message.text.append("TS2564: Property '");
    message.text.append(name);
    message.text.append("' has no initializer and is not definitely assigned in the constructor.\n");
}

fn report_assignment_assertion(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition, code: i64) {
    append_diagnostic_position(message, path, position);
    if code == 1155 { message.text.append("TS1155: 'const' declarations must be initialized.\n"); }
    else if code == 1255 {
        message.text.append("TS1255: A definite assignment assertion '!' is not permitted in this context.\n");
    }
    else if code == 1263 {
        message.text.append("TS1263: Declarations with initializers cannot also have definite assignment assertions.\n");
    } else {
        message.text.append("TS1264: Declarations with definite assignment assertions must also have type annotations.\n");
    }
}

fn report_invalid_predicate_parameter(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition,
                                      name: const u8[:], binding: bool = false) {
    append_diagnostic_position(message, path, position);
    if binding {
        message.text.append("TS1230: A type predicate cannot reference element '");
        message.text.append(name);
        message.text.append("' in a binding pattern.\n");
        return;
    }
    message.text.append("TS1225: Cannot find parameter '");
    message.text.append(name);
    message.text.append("'.\n");
}

fn report_assertion_target(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition, qualified: bool) {
    append_diagnostic_position(message, path, position);
    if qualified {
        message.text.append("TS2775: Assertions require every name in the call target to be declared with an explicit type annotation.\n");
    } else {
        message.text.append("TS2776: Assertions require the call target to be an identifier or qualified name.\n");
    }
}

fn report_incomparable_case(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition,
                            actual: const u8[:], expected: const u8[:], detail: const u8[:] = "", compound: bool = false) {
    append_diagnostic_position(message, path, position);
    if message.track_entries && compound { message.entries[message.entries.len - 1].extended_span = true; }
    message.text.append("TS2678: Type '");
    message.text.append(actual);
    message.text.append("' is not comparable to type '");
    message.text.append(expected);
    message.text.append("'.\n");
    if detail.len > 0 {
        message.text.append("  Type '");
        message.text.append(detail);
        message.text.append("' is not comparable to type '");
        message.text.append(expected);
        message.text.append("'.\n");
    }
}

fn report_disjoint_comparison(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition,
                                left: const u8[:], right: const u8[:]) {
    append_diagnostic_position(message, path, position);
    message.text.append("TS2367: This comparison appears to be unintentional because the types '");
    message.text.append(left);
    message.text.append("' and '");
    message.text.append(right);
    message.text.append("' have no overlap.\n");
}

fn report_reference_equality(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition, unequal: bool) {
    append_diagnostic_position(message, path, position);
    message.text.append("TS2839: This condition will always return '");
    message.text.append(if unequal { "true" } else { "false" });
    message.text.append("' since JavaScript compares objects by reference, not value.\n");
}

fn report_constant_condition(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition, truthy: bool) {
    append_diagnostic_position(message, path, position);
    message.text.append(if truthy { "TS2872: This kind of expression is always truthy.\n" }
                        else { "TS2873: This kind of expression is always falsy.\n" });
}

fn report_void_condition(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition) {
    append_diagnostic_position(message, path, position);
    message.text.append("TS1345: An expression of type 'void' cannot be tested for truthiness.\n");
}

fn report_expected_identifier(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition) {
    append_diagnostic_position(message, path, position);
    message.text.append("TS1003: Identifier expected.\n");
}

fn report_incompatible_predicate(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition,
                                  actual: u8, expected: u8, parameter: const u8[:] = "",
                                  target: const u8[:] = "", constraint: const u8[:] = "") {
    append_diagnostic_position(message, path, position);
    message.text.append("TS2677: A type predicate's type must be assignable to its parameter's type.\n  Type '");
    if parameter.len > 0 { message.text.append(parameter); }
    else { append_type(message, actual); }
    message.text.append("' is not assignable to type '");
    if target.len > 0 {
        message.text.append(target);
        if (expected & TYPE_UNDEFINED) != 0 { message.text.append(" | undefined"); }
    } else if parameter.len > 0 { append_type(message, expected); }
    else { append_type(message, argument_target(actual, expected)); }
    message.text.append("'.\n");
    if constraint.len > 0 {
        message.text.append("    Type '");
        message.text.append(constraint);
        message.text.append("' is not assignable to type '");
        if target.len > 0 { message.text.append(target); }
        else { append_type(message, argument_target(actual, expected)); }
        message.text.append("'.\n");
    } else if parameter.len == 0 { append_union_mismatch(message, actual, expected, false, "", "  "); }
}

fn report_invalid_readonly_type(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition) {
    append_diagnostic_position(message, path, position);
    message.text.append("TS1354: 'readonly' type modifier is only permitted on array and tuple literal types.\n");
}

fn report_catch_annotation(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition) {
    append_diagnostic_position(message, path, position);
    message.text.append("TS1196: Catch clause variable type annotation must be 'any' or 'unknown' if specified.\n");
}

fn report_primitive_alias_constraint(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition,
                                     actual: u8, expected: u8, named_target: const u8[:] = "", distinct: bool = false) {
    append_diagnostic_position(message, path, position);
    message.text.append("TS2344: Type '");
    append_type(message, actual);
    message.text.append("' does not satisfy the constraint '");
    if named_target.len > 0 { message.text.append(named_target); } else { append_type(message, expected); }
    message.text.append("'.\n");
    append_union_mismatch(message, actual, expected, distinct, named_target);
}

fn report_alias_argument_count(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition,
                               name: const u8[:], required: i64, maximum: i64) {
    append_diagnostic_position(message, path, position);
    if maximum == 0 {
        message.text.append("TS2315: Type '");
        message.text.append(name);
        message.text.append("' is not generic.\n");
    } else if required == maximum {
        message.text.append("TS2314: Generic type '");
        message.text.append(name);
        message.text.append("' requires ");
        format(message.text, maximum);
        message.text.append(" type argument(s).\n");
    } else {
        message.text.append("TS2707: Generic type '");
        message.text.append(name);
        message.text.append("' requires between ");
        format(message.text, required);
        message.text.append(" and ");
        format(message.text, maximum);
        message.text.append(" type arguments.\n");
    }
}

fn report_untyped_type_arguments(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition) {
    append_diagnostic_position(message, path, position);
    message.text.append("TS2347: Untyped function calls may not accept type arguments.\n");
}

fn report_iterator_method(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition,
                          name: const u8[:], non_callable: bool, asynchronous: bool = false) {
    append_diagnostic_position(message, path, position);
    if asynchronous {
        message.text.append("TS2547: The type returned by the '");
        message.text.append(name);
        message.text.append("()' method of an async iterator must be a promise for a type with a 'value' property.\n");
        return;
    }
    message.text.append(if non_callable { "TS2767: The '" } else { "TS2490: The type returned by the '" });
    message.text.append(name);
    message.text.append(if non_callable { "' property of an iterator must be a method.\n" }
                        else { "()' method of an iterator must have a 'value' property.\n" });
}

fn report_iterator_input(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition, code: i64, types: u8) {
    append_diagnostic_position(message, path, position);
    message.text.append(if code == 2763 { "TS2763" } else if code == 2764 { "TS2764" } else { "TS2765" });
    message.text.append(": Cannot iterate value because the 'next' method of its iterator expects type '");
    append_type(message, types);
    message.text.append("', but ");
    message.text.append(if code == 2763 { "for-of" } else if code == 2764 { "array spread" } else { "array destructuring" });
    message.text.append(" will always send 'undefined'.\n");
}

fn report_delegated_input(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition,
                          actual: u8, expected: u8) {
    append_diagnostic_position(message, path, position);
    message.text.append("TS2766: Cannot delegate iteration to value because the 'next' method of its iterator expects type '");
    append_type(message, argument_target(actual, expected));
    message.text.append("', but the containing generator will always send '");
    append_type(message, actual);
    message.text.append("'.\n");
    let fallback = if (expected & ~TYPE_NULLISH) == 0 { TYPE_BOOLEAN } else { TYPE_UNKNOWN };
    append_union_mismatch(message, actual, expected, false, "", "", fallback, "false");
}

fn report_non_iterable(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition,
                       type_name: const u8[:], asynchronous: bool, legacy_code: i64 = 0) {
    append_diagnostic_position(message, path, position);
    if legacy_code != 0 {
        message.text.append(if legacy_code == 2495 { "TS2495: Type '" } else { "TS2461: Type '" });
        message.text.append(type_name);
        message.text.append("' is not an array type");
        if legacy_code == 2495 { message.text.append(" or a string type"); }
        message.text.append(".\n");
        return;
    }
    message.text.append(if asynchronous { "TS2504: Type '" } else { "TS2488: Type '" });
    message.text.append(type_name);
    if asynchronous {
        message.text.append("' must have a '[Symbol.asyncIterator]()' method that returns an async iterator.\n");
    } else {
        message.text.append("' must have a '[Symbol.iterator]()' method that returns an iterator.\n");
    }
}

fn report_iteration_head(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition,
                         code: i64, property_iteration: bool = true) {
    append_diagnostic_position(message, path, position);
    if code == 2405 {
        message.text.append("TS2405: The left-hand side of a 'for...in' statement must be of type 'string' or 'any'.\n");
    } else if code == 2406 || code == 2780 {
        if code == 2780 { message.text.append(if property_iteration { "TS2780" } else { "TS2781" }); }
        else { message.text.append(if property_iteration { "TS2406" } else { "TS2487" }); }
        message.text.append(if property_iteration { ": The left-hand side of a 'for...in'" }
                            else { ": The left-hand side of a 'for...of'" });
        message.text.append(if code == 2780 { " statement may not be an optional property access.\n" }
                            else { " statement must be a variable or a property access.\n" });
    } else if code == 2404 {
        message.text.append(if property_iteration { "TS2404: The left-hand side of a 'for...in'" }
                            else { "TS2483: The left-hand side of a 'for...of'" });
        message.text.append(" statement cannot use a type annotation.\n");
    } else if code == 2491 {
        message.text.append("TS2491: The left-hand side of a 'for...in' statement cannot be a destructuring pattern.\n");
    } else if code == 1189 {
        message.text.append(if property_iteration { "TS1189: The variable declaration of a 'for...in'" }
                            else { "TS1190: The variable declaration of a 'for...of'" });
        message.text.append(" statement cannot have an initializer.\n");
    } else {
        message.text.append(if property_iteration { "TS1091: Only a single variable declaration is allowed in a 'for...in'" }
                            else { "TS1188: Only a single variable declaration is allowed in a 'for...of'" });
        message.text.append(" statement.\n");
    }
}

fn report_for_in_operand(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition,
                          types: u8, label: const u8[:]) {
    append_diagnostic_position(message, path, position);
    message.text.append("TS2407: The right-hand side of a 'for...in' statement must be of type 'any', an object type or a type parameter, but here has type '");
    if label.len > 0 { message.text.append(label); }
    else { append_type(message, types); }
    message.text.append("'.\n");
}

fn report_for_in_generic_key(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition,
                              parameter: const u8[:], expected: u8) {
    append_diagnostic_position(message, path, position);
    message.text.append("TS2322: Type 'Extract<keyof ");
    message.text.append(parameter);
    message.text.append(", string>' is not assignable to type '");
    append_type(message, expected);
    message.text.append("'.\n  Type 'string' is not assignable to type '");
    append_type(message, expected);
    message.text.append("'.\n");
}

fn report_generic_call_argument_count(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition,
                                      minimum: i64, maximum: i64, actual: i64) {
    append_diagnostic_position(message, path, position);
    message.text.append("TS2558: Expected ");
    format(message.text, minimum);
    if minimum != maximum {
        message.text.push('-');
        format(message.text, maximum);
    }
    message.text.append(" type arguments, but got ");
    format(message.text, actual);
    message.text.append(".\n");
}

fn report_type_argument_gap(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition,
                            count: i64, lower: i64, upper: i64) {
    append_diagnostic_position(message, path, position);
    message.text.append("TS2743: No overload expects ");
    format(message.text, count);
    message.text.append(" type arguments, but overloads do exist that expect either ");
    format(message.text, lower);
    message.text.append(" or ");
    format(message.text, upper);
    message.text.append(" type arguments.\n");
}

fn report_type_argument_count(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition,
                              count: i64, builtin_map: bool) {
    if builtin_map { report_type_argument_gap(message, path, position, count, 0, 2); }
    else { report_generic_call_argument_count(message, path, position, 0, 0, count); }
}

fn report_invalid_then(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition, awaited: bool) {
    append_diagnostic_position(message, path, position);
    message.text.append(if awaited { "TS1320: Type of 'await' operand" }
                         else { "TS1058: The return type of an async function" });
    message.text.append(" must either be a valid promise or must not contain a callable 'then' member.\n");
}

fn report_async_return_type(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition, types: u8,
                            suggestion: const u8[:] = "") {
    append_diagnostic_position(message, path, position);
    message.text.append("TS1064: The return type of an async function or method must be the global Promise<T> type. Did you mean to write 'Promise<");
    if suggestion.len > 0 { message.text.append(suggestion); }
    else { append_type(message, types); }
    message.text.append(">'?\n");
}

fn report_in_operand_type(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition,
                          actual: u8, invalid: u8, expected: const u8[:]) {
    append_diagnostic_position(message, path, position);
    message.text.append("TS2322: Type '");
    append_type(message, actual);
    message.text.append("' is not assignable to type '");
    message.text.append(expected);
    message.text.append("'.\n");
    if (actual & (actual - 1)) != 0 {
        let first_invalid = invalid & (~invalid + 1);
        message.text.append("  Type '");
        append_type(message, first_invalid);
        message.text.append("' is not assignable to type '");
        message.text.append(expected);
        message.text.append("'.\n");
    }
}

fn report_nullish_literal(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition,
                             name: const u8[:]) {
    append_diagnostic_position(message, path, position);
    message.text.append("TS18050: The value '");
    message.text.append(name);
    message.text.append("' cannot be used here.\n");
}

fn report_unary_exponent_base(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition,
                              operator: const u8[:]) {
    append_diagnostic_position(message, path, position);
    message.text.append("TS17006: An unary expression with the '");
    message.text.append(operator);
    message.text.append("' operator is not allowed in the left-hand side of an exponentiation expression. Consider enclosing the expression in parentheses.\n");
}

fn report_assertion_exponent_base(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition) {
    append_diagnostic_position(message, path, position);
    message.text.append("TS17007: A type assertion expression is not allowed in the left-hand side of an exponentiation expression. Consider enclosing the expression in parentheses.\n");
}

fn report_new_target_scope(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition) {
    append_diagnostic_position(message, path, position);
    message.text.append("TS17013: Meta-property 'new.target' is only allowed in the body of a function declaration, function expression, or constructor.\n");
}

fn report_jsx_spread_child(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition) {
    append_diagnostic_position(message, path, position);
    message.text.append("TS2609: JSX spread child must be an array type.\n");
}

fn report_optional_tagged_template(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition) {
    append_diagnostic_position(message, path, position);
    message.text.append("TS1358: Tagged template expressions are not permitted in an optional chain.\n");
}

fn report_tuple_write_literal(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition,
                              source: const u8[:], token: Token) {
    append_diagnostic_position(message, path, position);
    message.text.append("TS2322: Type '");
    if token.kind == TokenKind.String {
        message.text.push('"');
        message.text.append(source[token.start + 1..token.end - 1]);
        message.text.push('"');
    } else {
        message.text.append(source[token.start..token.end]);
    }
    message.text.append("' is not assignable to type 'undefined'.\n");
}

fn report_tuple_index_out_of_bounds(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition,
                                    name: const u8[:], length: i64, index: i64, label: const u8[:] = "") {
    append_diagnostic_position(message, path, position);
    message.text.append("TS2493: Tuple type '");
    message.text.append(name);
    message.text.append("' of length '");
    format(message.text, length);
    message.text.append("' has no element at index '");
    if label.len > 0 { message.text.append(label); } else { format(message.text, index); }
    message.text.append("'.\n");
}

fn report_index_signature_dot_access(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition,
                                     name: const u8[:]) {
    append_diagnostic_position(message, path, position);
    message.text.append("TS4111: Property '");
    message.text.append(name);
    message.text.append("' comes from an index signature, so it must be accessed with ['");
    message.text.append(name);
    message.text.append("'].\n");
}

fn report_non_numeric_index(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition) {
    append_diagnostic_position(message, path, position);
    message.text.append("TS7015: Element implicitly has an 'any' type because index expression is not of type 'number'.\n");
}

fn report_negative_tuple_index(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition) {
    append_diagnostic_position(message, path, position);
    message.text.append("TS2514: A tuple type cannot be indexed with a negative value.\n");
}

fn report_readonly_tuple_element(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition, index: i64) {
    append_diagnostic_position(message, path, position);
    message.text.append("TS2540: Cannot assign to '");
    format(message.text, index);
    message.text.append("' because it is a read-only property.\n");
}

fn report_readonly_property(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition,
                            index: bool, name: const u8[:]) {
    append_diagnostic_position(message, path, position);
    if index { message.text.append("TS2542: Index signature in type 'String' only permits reading.\n"); }
    else {
        message.text.append("TS2540: Cannot assign to '");
        message.text.append(name);
        message.text.append("' because it is a read-only property.\n");
    }
}

fn report_generic_index_write(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition, receiver: const u8[:]) {
    append_diagnostic_position(message, path, position);
    message.text.append("TS2862: Type '");
    message.text.append(receiver);
    message.text.append("' is generic and can only be indexed for reading.\n");
}

fn report_readonly_index_signature(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition,
                                   name: const u8[:], key: const u8[:], key_type: u8, value_type: u8) {
    append_diagnostic_position(message, path, position);
    message.text.append("TS2542: Index signature in type '");
    if name.len > 0 {
        message.text.append(name);
    } else {
        message.text.append("{ readonly [");
        message.text.append(key);
        message.text.append(": ");
        append_type(message, key_type);
        message.text.append("]: ");
        append_type(message, value_type);
        message.text.append("; }");
    }
    message.text.append("' only permits reading.\n");
}

fn report_invalid_infer(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition) {
    append_diagnostic_position(message, path, position);
    message.text.append("TS1338: 'infer' declarations are only permitted in the 'extends' clause of a conditional type.\n");
}

fn report_invalid_index_signature_key(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition,
                                      restricted: bool) {
    append_diagnostic_position(message, path, position);
    if restricted {
        message.text.append("TS1337: An index signature parameter type cannot be a literal type or generic type. Consider using a mapped object type instead.\n");
    } else {
        message.text.append("TS1268: An index signature parameter type must be 'string', 'number', 'symbol', or a template literal type.\n");
    }
}

fn report_duplicate_index_signature(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition,
                                    key: const u8[:]) {
    append_diagnostic_position(message, path, position);
    message.text.append("TS2374: Duplicate index signature for type '");
    message.text.append(key);
    message.text.append("'.\n");
}

fn report_incompatible_number_index(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition,
                                    actual: const u8[:], expected: const u8[:]) {
    append_diagnostic_position(message, path, position);
    message.text.append("TS2413: 'number' index type '");
    message.text.append(actual);
    message.text.append("' is not assignable to 'string' index type '");
    message.text.append(expected);
    message.text.append("'.\n");
}

fn report_incompatible_index_property(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition,
                                       name: const u8[:], key: const u8[:], actual: u8, expected: u8,
                                       actual_name: const u8[:] = "", expected_name: const u8[:] = "") {
    append_diagnostic_position(message, path, position);
    message.text.append("TS2411: Property '");
    message.text.append(name);
    message.text.append("' of type '");
    if actual_name.len > 0 { message.text.append(actual_name); } else { append_type(message, actual); }
    message.text.append("' is not assignable to '");
    message.text.append(key);
    message.text.append("' index type '");
    if expected_name.len > 0 { message.text.append(expected_name); } else { append_type(message, expected); }
    message.text.append("'.\n");
}

fn report_circular_alias(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition, name: const u8[:]) {
    append_diagnostic_position(message, path, position);
    message.text.append("TS2456: Type alias '");
    message.text.append(name);
    message.text.append("' circularly references itself.\n");
}

fn report_early_reference(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition, name: const u8[:],
                          block_scoped: bool, needs_assignment: bool, class: bool = false, enumeration: bool = false) {
    if block_scoped {
        append_diagnostic_position(message, path, position);
        if class { message.text.append("TS2449: Class '"); }
        else if enumeration { message.text.append("TS2450: Enum '"); }
        else { message.text.append("TS2448: Block-scoped variable '"); }
        message.text.append(name);
        message.text.append("' used before its declaration.\n");
    }
    if needs_assignment {
        append_diagnostic_position(message, path, position);
        message.text.append("TS2454: Variable '");
        message.text.append(name);
        message.text.append("' is used before being assigned.\n");
    }
}

fn report_circular_value(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition,
                         name: const u8[:], function_declaration: bool) {
    append_diagnostic_position(message, path, position);
    if function_declaration && name.len == 0 { message.text.append("TS7024: Function"); }
    else {
        message.text.append(if function_declaration { "TS7023: '" } else { "TS7022: '" });
        message.text.append(name);
        message.text.push(39);
    }
    if function_declaration {
        message.text.append(" implicitly has return type 'any' because it does not have a return type annotation and is referenced directly or indirectly in one of its return expressions.\n");
    } else {
        message.text.append(" implicitly has type 'any' because it does not have a type annotation and is referenced directly or indirectly in its own initializer.\n");
    }
}

fn report_enum_error(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition,
                     code: i64, types: u8 = TYPE_UNKNOWN, display: const u8[:] = "", fallback: u8 = TYPE_UNKNOWN) {
    append_diagnostic_position(message, path, position);
    if code == 1061 { message.text.append("TS1061: Enum member must have initializer.\n"); }
    else if code == 1066 { message.text.append("TS1066: In ambient enum declarations member initializer must be constant expression.\n"); }
    else if code == 2432 { message.text.append("TS2432: In an enum with multiple declarations, only one declaration can omit an initializer for its first enum element.\n"); }
    else if code == 2452 { message.text.append("TS2452: An enum member cannot have a numeric name.\n"); }
    else if code == 18024 { message.text.append("TS18024: An enum member cannot be named with a private identifier.\n"); }
    else if code == 2474 { message.text.append("TS2474: const enum member initializers must be constant expressions.\n"); }
    else if code == 2475 { message.text.append("TS2475: 'const' enums can only be used in property or index access expressions or the right hand side of an import declaration or export assignment or type query.\n"); }
    else if code == 2476 { message.text.append("TS2476: A const enum member can only be accessed using a string literal.\n"); }
    else if code == 2477 { message.text.append("TS2477: 'const' enum member initializer was evaluated to a non-finite value.\n"); }
    else if code == 2478 { message.text.append("TS2478: 'const' enum member initializer was evaluated to disallowed value 'NaN'.\n"); }
    else if code == 2651 { message.text.append("TS2651: A member initializer in a enum declaration cannot reference members declared after it, including members defined in other enums.\n"); }
    else {
        message.text.append("TS18033: Type '");
        append_source_type(message, types, display, fallback);
        message.text.append("' is not assignable to type 'number' as required for computed enum member values.\n");
        if types != TYPE_UNKNOWN { append_union_mismatch(message, types, TYPE_NUMBER, false, "", "", fallback, display); }
    }
}

fn report_value_augmentation(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition, name: const u8[:]) {
    append_diagnostic_position(message, path, position);
    message.text.append("TS2649: Cannot augment module '");
    message.text.append(name);
    message.text.append("' with value exports because it resolves to a non-module entity.\n");
}

fn report_circular_module_alias(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition,
                                name: const u8[:]) {
    append_diagnostic_position(message, path, position);
    message.text.append("TS2303: Circular definition of import alias '");
    message.text.append(name);
    message.text.append("'.\n");
}

fn report_name_error(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition,
                       name: const u8[:], code: i64) {
    append_diagnostic_position(message, path, position);
    message.text.append("TS");
    format(message.text, code);
    if code == 2300 { message.text.append(": Duplicate identifier '"); }
    else if code == 2323 { message.text.append(": Cannot redeclare exported variable '"); }
    else if code == 2383 { message.text.append(": Overload signatures must all be exported or non-exported.\n"); return; }
    else if code == 2384 { message.text.append(": Overload signatures must all be ambient or non-ambient.\n"); return; }
    else if code == 2393 { message.text.append(": Duplicate function implementation.\n"); return; }
    else if code == 2397 { message.text.append(": Declaration name conflicts with built-in global identifier '"); }
    else if code == 2428 || code == 2838 {
        message.text.append(": All declarations of '");
        message.text.append(name);
        message.text.append(if code == 2838 { "' must have identical constraints.\n" }
                            else { "' must have identical type parameters.\n" });
        return;
    }
    else if code == 2433 { message.text.append(": A namespace declaration cannot be in a different file from a class or function with which it is merged.\n"); return; }
    else if code == 2434 { message.text.append(": A namespace declaration cannot be located prior to a class or function with which it is merged.\n"); return; }
    else if code == 2437 {
        message.text.append(": Module '");
        message.text.append(name);
        message.text.append("' is hidden by a local declaration with the same name.\n");
        return;
    }
    else if code == 2438 { message.text.append(": Import name cannot be '"); }
    else if code == 2440 { message.text.append(": Import declaration conflicts with local declaration of '"); }
    else if code == 2451 { message.text.append(": Cannot redeclare block-scoped variable '"); }
    else if code == 2492 {
        message.text.append(": Cannot redeclare identifier '");
        message.text.append(name);
        message.text.append("' in catch clause.\n");
        return;
    }
    else if code == 2567 { message.text.append(": Enum declarations can only merge with namespace or other enum declarations.\n"); return; }
    else if code == 2661 {
        message.text.append(": Cannot export '");
        message.text.append(name);
        message.text.append("'. Only local declarations can be exported from a module.\n");
        return;
    }
    else if code == 2666 { message.text.append(": Exports and export assignments are not permitted in module augmentations.\n"); return; }
    else if code == 2813 { message.text.append(": Class declaration cannot implement overload list for '"); }
    else if code == 2814 { message.text.append(": Function with bodies can only merge with classes that are ambient.\n"); return; }
    else { message.text.append(": Export declaration conflicts with exported declaration of '"); }
    message.text.append(name);
    message.text.append("'.\n");
}

fn report_module_assignment(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition,
                            importing: bool) {
    append_diagnostic_position(message, path, position);
    if importing {
        message.text.append("TS1202: Import assignment cannot be used when targeting ECMAScript modules. Consider using 'import * as ns from \"mod\"', 'import {a} from \"mod\"', 'import d from \"mod\"', or another module format instead.\n");
    } else {
        message.text.append("TS1203: Export assignment cannot be used when targeting ECMAScript modules. Consider using 'export default' or another module format instead.\n");
    }
}

fn report_mixed_export_assignment(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition) {
    append_diagnostic_position(message, path, position);
    message.text.append("TS2309: An export assignment cannot be used in a module with other exported elements.\n");
}

fn report_global_module_export(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition,
                               is_module: bool) {
    append_diagnostic_position(message, path, position);
    if is_module { message.text.append("TS1315: Global module exports may only appear in declaration files.\n"); }
    else { message.text.append("TS1314: Global module exports may only appear in module files.\n"); }
}

fn report_legacy_import_assertion(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition) {
    append_diagnostic_position(message, path, position);
    message.text.append("TS2880: Import assertions have been replaced by import attributes. Use 'with' instead of 'assert'.\n");
}

fn report_missing_side_effect_import(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition,
                                     specifier: const u8[:]) {
    append_diagnostic_position(message, path, position);
    message.text.append("TS2882: Cannot find module or type declarations for side-effect import of '");
    message.text.append(specifier);
    message.text.append("'.\n");
}

fn report_bare_import_type(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition,
                           specifier: const u8[:]) {
    append_diagnostic_position(message, path, position);
    message.text.append("TS1340: Module '");
    message.text.append(specifier);
    message.text.append("' does not refer to a type, but is used as a type here. Did you mean 'typeof import('");
    message.text.append(specifier);
    message.text.append("')'?\n");
}

fn report_missing_jsx_intrinsics(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition) {
    append_diagnostic_position(message, path, position);
    message.text.append("TS7026: JSX element implicitly has type 'any' because no interface 'JSX.IntrinsicElements' exists.\n");
}

fn report_missing_jsx_runtime(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition,
                              specifier: const u8[:], paired: bool) {
    append_diagnostic_position(message, path, position);
    // The runtime error covers the full element, whereas TS7026 covers
    // only the opening tag. Self-closing tags have equal spans.
    if message.track_entries && paired { message.entries[message.entries.len - 1].extended_span = true; }
    message.text.append("TS2875: This JSX tag requires the module path '");
    message.text.append(specifier);
    message.text.append("' to exist, but none could be found. Make sure you have types for the appropriate package installed.\n");
}

fn report_json_module_option(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition,
                             module: const u8[:]) {
    append_diagnostic_position(message, path, position);
    message.text.append("TS2732: Cannot find module '");
    message.text.append(module);
    message.text.append("'. Consider using '--resolveJsonModule' to import module with '.json' extension.\n");
}

fn report_missing_module(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition,
                         specifier: const u8[:]) {
    if node_builtin_module(specifier) {
        report_missing_node_types(message, path, position, specifier);
        return;
    }
    append_diagnostic_position(message, path, position);
    message.text.append("TS2307: Cannot find module '");
    message.text.append(specifier);
    message.text.append("' or its corresponding type declarations.\n");
}

fn report_missing_export(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition,
                         specifier: const u8[:], name: const u8[:], suggest_default: bool = false) {
    append_diagnostic_position(message, path, position);
    message.text.append(if suggest_default { "TS2614: Module '\"" } else { "TS2305: Module '\"" });
    message.text.append(specifier);
    message.text.append("\"' has no exported member '");
    message.text.append(name);
    message.text.append("'.");
    if suggest_default {
        message.text.append(" Did you mean to use 'import ");
        message.text.append(name);
        message.text.append(" from \"");
        message.text.append(specifier);
        message.text.append("\"' instead?");
    }
    message.text.push('\n');
}

fn report_no_default_export(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition,
                            module: const u8[:], name: const u8[:], named: bool) {
    append_diagnostic_position(message, path, position);
    message.text.append(if named { "TS2613: Module '" } else { "TS1192: Module '" });
    message.text.append(module);
    message.text.append("' has no default export.");
    if named {
        message.text.append(" Did you mean to use 'import { ");
        message.text.append(name);
        message.text.append(" } from ");
        message.text.append(module);
        message.text.append("' instead?");
    }
    message.text.push('\n');
}

fn report_module_spelling(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition,
                          module: const u8[:], name: const u8[:], suggestion: const u8[:]) {
    append_diagnostic_position(message, path, position);
    message.text.append("TS2724: '\"");
    message.text.append(module);
    message.text.append("\"' has no exported member named '");
    message.text.append(name);
    message.text.append("'. Did you mean '");
    message.text.append(suggestion);
    message.text.append("'?\n");
}

fn report_local_module_member(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition,
                              module: const u8[:], name: const u8[:], renamed: const u8[:]) {
    append_diagnostic_position(message, path, position);
    message.text.append(if renamed.len > 0 { "TS2460: Module '\"" } else { "TS2459: Module '\"" });
    message.text.append(module);
    message.text.append("\"' declares '");
    message.text.append(name);
    message.text.append("' locally, but it is ");
    if renamed.len > 0 {
        message.text.append("exported as '");
        message.text.append(renamed);
        message.text.append("'.\n");
    } else { message.text.append("not exported.\n"); }
}

fn report_assigned_member(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition,
                          name: const u8[:], module: const u8[:], commonjs: bool, javascript: bool) {
    append_diagnostic_position(message, path, position);
    message.text.append(if !commonjs { "TS2595: '" } else if javascript { "TS2597: '" } else { "TS2616: '" });
    message.text.append(name);
    message.text.append("' can only be imported by using ");
    if !commonjs { message.text.append("a default import.\n"); }
    else if javascript { message.text.append("a 'require' call or by using a default import.\n"); }
    else {
        message.text.append("'import ");
        message.text.append(name);
        message.text.append(" = require(\"");
        message.text.append(module);
        message.text.append("\")' or a default import.\n");
    }
}

fn report_named_json_import(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition, module_kind: const u8[:]) {
    append_diagnostic_position(message, path, position);
    message.text.append("TS1544: Named imports from a JSON file into an ECMAScript module are not allowed when 'module' is set to '");
    message.text.append(module_kind);
    message.text.append("'.\n");
}

fn report_type_as_value(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition,
                        name: const u8[:], mapped: bool) {
    append_diagnostic_position(message, path, position);
    if mapped { message.text.append("TS2690: '"); }
    else { message.text.append("TS2693: '"); }
    message.text.append(name);
    message.text.append("' only refers to a type, but is being used as a value here.");
    if mapped {
        message.text.append(" Did you mean to use '");
        if name == "K" { message.text.append("P in "); }
        else { message.text.append("K in "); }
        message.text.append(name);
        message.text.append("'?");
    }
    message.text.append("\n");
}

fn report_invalid_import_value(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition,
                               name: const u8[:], is_type_import: bool, is_type_export: bool) {
    if !is_type_import && !is_type_export {
        report_type_as_value(message, path, position, name, false);
        return;
    }
    append_diagnostic_position(message, path, position);
    if is_type_import {
        message.text.append("TS1361: '");
        message.text.append(name);
        message.text.append("' cannot be used as a value because it was imported using 'import type'.\n");
    } else {
        message.text.append("TS1362: '");
        message.text.append(name);
        message.text.append("' cannot be used as a value because it was exported using 'export type'.\n");
    }
}

fn report_value_as_type(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition,
                        name: const u8[:]) {
    append_diagnostic_position(message, path, position);
    message.text.append("TS2749: '");
    message.text.append(name);
    message.text.append("' refers to a value, but is being used as a type here. Did you mean 'typeof ");
    message.text.append(name);
    message.text.append("'?\n");
}

fn report_import_extension(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition) {
    append_diagnostic_position(message, path, position);
    message.text.append("TS5097: An import path can only end with a '.ts' extension when 'allowImportingTsExtensions' is enabled.\n");
}

fn report_star_conflict(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition,
                        module: const u8[:], name: const u8[:]) {
    append_diagnostic_position(message, path, position);
    message.text.append("TS2308: Module \"");
    message.text.append(module);
    message.text.append("\" has already exported a member named '");
    message.text.append(name);
    message.text.append("'. Consider explicitly re-exporting to resolve the ambiguity.\n");
}

fn report_star_of_export_assignment(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition,
                                    module: const u8[:]) {
    append_diagnostic_position(message, path, position);
    message.text.append("TS2498: Module '\"");
    message.text.append(module);
    message.text.append("\"' uses 'export =' and cannot be used with 'export *'.\n");
}

fn report_argument_count(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition,
                         minimum: i64, maximum: i64, actual: i64) {
    append_diagnostic_position(message, path, position);
    message.text.append("TS2554: Expected ");
    format(message.text, minimum);
    if minimum != maximum {
        message.text.push('-');
        format(message.text, maximum);
    }
    message.text.append(" arguments, but got ");
    format(message.text, actual);
    message.text.append(".\n");
}

fn report_minimum_argument_count(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition,
                                 minimum: i64, actual: i64) {
    append_diagnostic_position(message, path, position);
    message.text.append("TS2555: Expected at least ");
    format(message.text, minimum);
    message.text.append(" arguments, but got ");
    format(message.text, actual);
    message.text.append(".\n");
}

fn report_overload_arity_gap(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition,
                             lower: i64, upper: i64, actual: i64) {
    append_diagnostic_position(message, path, position);
    message.text.append("TS2575: No overload expects ");
    format(message.text, actual);
    message.text.append(" arguments, but overloads do exist that expect either ");
    format(message.text, lower);
    message.text.append(" or ");
    format(message.text, upper);
    message.text.append(" arguments.\n");
}

fn argument_target(actual: u8, expected: u8) -> u8 {
    let non_nullable = expected & ~TYPE_NULLISH;
    let single_target = non_nullable != TYPE_UNKNOWN && non_nullable != TYPE_BOOLEAN && (non_nullable & (non_nullable - 1)) == 0;
    return if (actual & (TYPE_NULLISH | TYPE_VOID)) == 0 && single_target { non_nullable } else { expected };
}

fn report_argument_type(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition,
                        actual: u8, expected: u8, literal: const u8[:] = "", preserve_nullish: bool = false,
                        fallback: u8 = TYPE_UNKNOWN, named_target: const u8[:] = "") {
    append_diagnostic_position(message, path, position);
    message.text.append("TS2345: Argument of type '");
    append_source_type(message, actual, literal, fallback);
    message.text.append("' is not assignable to parameter of type '");
    if named_target.len > 0 { message.text.append(named_target); }
    else { append_type(message, if preserve_nullish { expected } else { argument_target(actual, expected) }); }
    message.text.append("'.\n");
    append_union_mismatch(message, actual, expected, false, named_target, "", fallback, literal);
}

enum InvocationKind { Call, Getter, Construct, Tag, ArrayTag }

fn report_not_callable(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition, actual: u8,
                       kind: InvocationKind = InvocationKind.Call) {
    append_diagnostic_position(message, path, position);
    if kind == InvocationKind.ArrayTag {
        message.text.append("TS2796: It is likely that you are missing a comma to separate these two template expressions. ");
        message.text.append("They form a tagged template expression which cannot be invoked.\n");
        return;
    }
    let construct = kind == InvocationKind.Construct;
    if construct {
        message.text.append("TS2351: This expression is not constructable.\n  ");
    } else if kind == InvocationKind.Getter {
        message.text.append("TS6234: This expression is not callable because it is a 'get' accessor. Did you mean to use it without '()'?\n  ");
    } else { message.text.append("TS2349: This expression is not callable.\n  "); }
    if (actual & (actual - 1)) != 0 && (kind == InvocationKind.Tag || (actual & TYPE_NULLISH) == 0) {
        message.text.append("No constituent of type '");
        append_type(message, actual);
        message.text.append(if construct { "' is constructable.\n" } else { "' is callable.\n" });
        return;
    }
    message.text.append("Type '");
    append_not_callable_type(message, actual, construct);
}

fn append_not_callable_type(message: Diagnostics&, actual: u8, construct: bool = false) {
    if actual == TYPE_STRING { message.text.append("String"); }
    else if actual == TYPE_NUMBER { message.text.append("Number"); }
    else if actual == TYPE_BOOLEAN { message.text.append("Boolean"); }
    else if actual == TYPE_BIGINT { message.text.append("BigInt"); }
    else { append_type(message, actual); }
    message.text.append(if construct { "' has no construct signatures.\n" } else { "' has no call signatures.\n" });
}

fn append_decorator_signature(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition, code: i64) {
    append_diagnostic_position(message, path, position);
    message.text.append(if code == 1238 { "TS1238: Unable to resolve signature of class" }
                        else if code == 1239 { "TS1239: Unable to resolve signature of parameter" }
                        else if code == 1240 { "TS1240: Unable to resolve signature of property" }
                        else { "TS1241: Unable to resolve signature of method" });
    message.text.append(" decorator when called as an expression.\n");
}

fn report_primitive_decorator(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition,
                              code: i64, actual: u8) {
    append_decorator_signature(message, path, position, code);
    message.text.append("  This expression is not callable.\n    Type '");
    append_not_callable_type(message, actual);
}

fn report_decorator_arity(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition,
                          code: i64, arguments: i64, expected: i64, rest: bool) {
    append_decorator_signature(message, path, position, code);
    message.text.append("  The runtime will invoke the decorator with ");
    format(message.text, arguments);
    message.text.append(" arguments, but the decorator expects ");
    if rest { message.text.append("at least "); }
    format(message.text, expected);
    message.text.append(".\n");
}

fn report_decorator_factory(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition,
                            name: const u8[:]) {
    append_diagnostic_position(message, path, position);
    message.text.append("TS1329: '");
    message.text.append(name);
    message.text.append("' accepts too few arguments to be used as a decorator here. Did you mean to call it first and write '@");
    message.text.append(name);
    message.text.append("()'?\n");
}

fn report_object_not_callable(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition,
                               name: const u8[:] = "{}") {
    append_diagnostic_position(message, path, position);
    message.text.append("TS2349: This expression is not callable.\n  Type '");
    message.text.append(name);
    message.text.append("' has no call signatures.\n");
}

fn report_bare_call_receiver(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition,
                             required: const u8[:]) {
    append_diagnostic_position(message, path, position);
    message.text.append("TS2684: The 'this' context of type 'void' is not assignable to method's 'this' of type '");
    message.text.append(required);
    message.text.append("'.\n");
}

fn report_union_call(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition,
                     left: const u8[:], right: const u8[:], first: bool, second: bool) {
    append_diagnostic_position(message, path, position);
    message.text.append("TS2349: This expression is not callable.\n  ");
    if first && second { message.text.append("Each member of the union type '"); }
    else if first || second { message.text.append("Not all constituents of type '"); }
    else { message.text.append("No constituent of type '"); }
    message.text.append(left);
    message.text.append(" | ");
    message.text.append(right);
    if first && second {
        message.text.append("' has signatures, but none of those signatures are compatible with each other.\n");
    } else if first || second {
        message.text.append("' are callable.\n    Type '");
        message.text.append(if first { right } else { left });
        message.text.append("' has no call signatures.\n");
    } else { message.text.append("' is callable.\n"); }
}

fn report_not_constructable(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition, actual: const u8[:]) {
    append_diagnostic_position(message, path, position);
    message.text.append("TS2351: This expression is not constructable.\n  Type '");
    message.text.append(actual);
    message.text.append("' has no construct signatures.\n");
}

fn report_function_construction(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition, implicit: bool) {
    append_diagnostic_position(message, path, position);
    if implicit {
        message.text.append("TS7009: 'new' expression, whose target lacks a construct signature, implicitly has an 'any' type.\n");
    } else {
        message.text.append("TS2350: Only a void function can be called with the 'new' keyword.\n");
    }
}

fn report_nonobject_spread(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition) {
    append_diagnostic_position(message, path, position);
    message.text.append("TS2698: Spread types may only be created from object types.\n");
}

fn report_class_call(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition, name: const u8[:]) {
    append_diagnostic_position(message, path, position);
    message.text.append("TS2348: Value of type 'typeof ");
    message.text.append(name);
    message.text.append("' is not callable. Did you mean to include 'new'?\n");
}

fn report_constructor_as_function(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition,
                                   annotation: const u8[:]) {
    append_diagnostic_position(message, path, position);
    if message.track_entries { message.entries[message.entries.len - 1].extended_span = true; }
    message.text.append("TS2348: Value of type '");
    message.text.append(annotation);
    message.text.append("' is not callable. Did you mean to include 'new'?\n");
}

fn report_abstract_construction(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition) {
    append_diagnostic_position(message, path, position);
    message.text.append("TS2511: Cannot create an instance of an abstract class.\n");
}

fn report_abstract_member_modifier(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition,
                                  modifier: const u8[:], method: bool) {
    append_diagnostic_position(message, path, position);
    if modifier == "constructor" {
        message.text.append("TS1242: 'abstract' modifier can only appear on a class, method, or property declaration.\n");
    } else if modifier.len > 0 {
        message.text.append("TS1243: '");
        message.text.append(modifier);
        message.text.append("' modifier cannot be used with 'abstract' modifier.\n");
    } else if method {
        message.text.append("TS1244: Abstract methods can only appear within an abstract class.\n");
    } else {
        message.text.append("TS1253: Abstract properties can only appear within an abstract class.\n");
    }
}

fn report_abstract_member_body(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition,
                              name: const u8[:], method: bool, accessor: bool) {
    append_diagnostic_position(message, path, position);
    if accessor {
        message.text.append("TS1318: An abstract accessor cannot have an implementation.\n");
        return;
    }
    message.text.append(if method { "TS1245: Method '" } else { "TS1267: Property '" });
    message.text.append(name);
    message.text.append(if method { "' cannot have an implementation because it is marked abstract.\n" }
                        else { "' cannot have an initializer because it is marked abstract.\n" });
}

fn report_unannotated_setter(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition,
                             name: const u8[:]) {
    append_diagnostic_position(message, path, position);
    message.text.append("TS7032: Property '");
    message.text.append(name);
    message.text.append("' implicitly has type 'any', because its set accessor lacks a parameter type annotation.\n");
}

fn report_unannotated_ambient_getter(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition,
                                   name: const u8[:]) {
    append_diagnostic_position(message, path, position);
    message.text.append("TS7033: Property '");
    message.text.append(name);
    message.text.append("' implicitly has type 'any', because its get accessor lacks a return type annotation.\n");
}

fn report_abstract_accessor_pair(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition) {
    append_diagnostic_position(message, path, position);
    message.text.append("TS2676: Accessors must both be abstract or non-abstract.\n");
}

fn report_implicit_any_return(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition,
                               name: const u8[:], result: const u8[:] = "any") {
    append_diagnostic_position(message, path, position);
    if name.len > 0 {
        message.text.append("TS7010: '");
        message.text.append(name);
        message.text.push('\'');
    } else { message.text.append("TS7011: Function expression"); }
    message.text.append(", which lacks return-type annotation, implicitly has an '");
    message.text.append(result);
    message.text.append("' return type.\n");
}

fn report_implicit_any_member(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition,
                              name: const u8[:], code: i64) {
    if code == 7010 {
        report_implicit_any_return(message, path, position, name);
        return;
    }
    append_diagnostic_position(message, path, position);
    if code == 7039 {
        message.text.append("TS7039: Mapped object type implicitly has an 'any' template type.\n");
        return;
    }
    if code == 7008 {
        message.text.append("TS7008: Member '");
        message.text.append(name);
        message.text.append("' implicitly has an 'any' type.\n");
        return;
    }
    message.text.append(if code == 7013 { "TS7013: Construct signature" } else { "TS7020: Call signature" });
    message.text.append(", which lacks return-type annotation, implicitly has an 'any' return type.\n");
}

fn report_missing_abstract_members(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition,
                                   class_name: const u8[:], base_name: const u8[:], names: const u8[:],
                                   multiple: bool, class_expression: bool, remaining: i64) {
    append_diagnostic_position(message, path, position);
    if class_expression {
        message.text.append(if remaining > 0 { "TS2650: Non-abstract class expression" }
                            else if multiple { "TS2656: Non-abstract class expression" }
                            else { "TS2653: Non-abstract class expression" });
    } else {
        message.text.append(if remaining > 0 { "TS2655: Non-abstract class '" }
                            else if multiple { "TS2654: Non-abstract class '" } else { "TS2515: Non-abstract class '" });
        message.text.append(class_name);
        message.text.push('\'');
    }
    if multiple {
        message.text.append(" is missing implementations for the following members of '");
        message.text.append(base_name);
        message.text.append("': ");
        message.text.append(names);
        if remaining > 0 {
            message.text.append(" and ");
            format(message.text, remaining);
            message.text.append(" more");
        }
    } else {
        message.text.append(" does not implement inherited abstract member ");
        if class_expression { message.text.push('\''); }
        message.text.append(names);
        if class_expression { message.text.push('\''); }
        message.text.append(" from class '");
        message.text.append(base_name);
        message.text.push('\'');
    }
    message.text.append(".\n");
}

fn report_incompatible_overload(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition) {
    append_diagnostic_position(message, path, position);
    message.text.append("TS2394: This overload signature is not compatible with its implementation signature.\n");
}

fn report_missing_overload_implementation(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition) {
    append_diagnostic_position(message, path, position);
    message.text.append("TS2391: Function implementation is missing or not immediately following the declaration.\n");
}

fn report_missing_return(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition,
                         missing_value: bool) {
    append_diagnostic_position(message, path, position);
    if missing_value {
        message.text.append("TS2355: A function whose declared type is neither 'undefined', 'void', nor 'any' must return a value.\n");
    } else {
        message.text.append("TS2366: Function lacks ending return statement and return type does not include 'undefined'.\n");
    }
}

fn report_reachable_never_end(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition) {
    append_diagnostic_position(message, path, position);
    message.text.append("TS2534: A function returning 'never' cannot have a reachable end point.\n");
}

fn report_invalid_assignment(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition,
                             name: const u8[:], code: i64) {
    append_diagnostic_position(message, path, position);
    message.text.append("TS");
    format(message.text, code);
    message.text.append(": Cannot assign to '");
    message.text.append(name);
    if code == 2588 { message.text.append("' because it is a constant.\n"); }
    else if code == 2539 { message.text.append("' because it is not a variable.\n"); }
    else if code == 2628 { message.text.append("' because it is an enum.\n"); }
    else if code == 2629 { message.text.append("' because it is a class.\n"); }
    else if code == 2631 { message.text.append("' because it is a namespace.\n"); }
    else if code == 2632 { message.text.append("' because it is an import.\n"); }
    else { message.text.append("' because it is a function.\n"); }
}

fn report_coalesce_operand(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition,
                           always_nullish: bool) {
    append_diagnostic_position(message, path, position);
    if always_nullish {
        message.text.append("TS2871: This expression is always nullish.\n");
    } else {
        message.text.append("TS2869: Right operand of ?? is unreachable because the left operand is never nullish.\n");
    }
}

fn report_mixed_logical(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition,
                        left: const u8[:], right: const u8[:]) {
    append_diagnostic_position(message, path, position);
    message.text.append("TS5076: '");
    message.text.append(left);
    message.text.append("' and '");
    message.text.append(right);
    message.text.append("' operations cannot be mixed without parentheses.\n");
}

fn report_invalid_labeled_jump(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition, repeat: bool) {
    append_diagnostic_position(message, path, position);
    if repeat {
        message.text.append("TS1115: A 'continue' statement can only jump to a label of an enclosing iteration statement.\n");
    } else {
        message.text.append("TS1116: A 'break' statement can only jump to a label of an enclosing statement.\n");
    }
}

fn report_static_suggestion(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition,
                            class: const u8[:], name: const u8[:]) {
    append_diagnostic_position(message, path, position);
    message.text.append("TS2662: Cannot find name '");
    message.text.append(name);
    message.text.append("'. Did you mean the static member '");
    message.text.append(class);
    message.text.push('.');
    message.text.append(name);
    message.text.append("'?\n");
}

fn report_instance_suggestion(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition, name: const u8[:]) {
    append_diagnostic_position(message, path, position);
    message.text.append("TS2663: Cannot find name '");
    message.text.append(name);
    message.text.append("'. Did you mean the instance member 'this.");
    message.text.append(name);
    message.text.append("'?\n");
}

fn report_constructor_shadow(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition,
                             field: const u8[:], name: const u8[:], query: bool) {
    append_diagnostic_position(message, path, position);
    message.text.append(if query { "TS2844: Type of instance member variable '" }
                        else { "TS2301: Initializer of instance member variable '" });
    message.text.append(field);
    message.text.append("' cannot reference identifier '");
    message.text.append(name);
    message.text.append("' declared in the constructor.\n");
}

fn report_invalid_jump(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition, code: i64) {
    append_diagnostic_position(message, path, position);
    if code == 1104 {
        message.text.append("TS1104: A 'continue' statement can only be used within an enclosing iteration statement.\n");
    } else if code == 1105 {
        message.text.append("TS1105: A 'break' statement can only be used within an enclosing iteration or switch statement.\n");
    } else {
        message.text.append("TS1107: Jump target cannot cross function boundary.\n");
    }
}

fn report_empty_if(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition) {
    append_diagnostic_position(message, path, position);
    message.text.append("TS1313: The body of an 'if' statement cannot be the empty statement.\n");
}

fn report_bigint_unary_plus(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition) {
    append_diagnostic_position(message, path, position);
    message.text.append("TS2736: Operator '+' cannot be applied to type 'bigint'.\n");
}

fn report_incompatible_operator(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition,
                                operator: const u8[:], left: const u8[:], right: const u8[:]) {
    append_diagnostic_position(message, path, position);
    message.text.append("TS2365: Operator '");
    message.text.append(operator);
    message.text.append("' cannot be applied to types '");
    message.text.append(left);
    message.text.append("' and '");
    message.text.append(right);
    message.text.append("'.\n");
}

fn report_boolean_bitwise(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition,
                          operator: const u8[:]) {
    append_diagnostic_position(message, path, position);
    message.text.append("TS2447: The '");
    message.text.append(operator);
    message.text.append("' operator is not allowed for boolean types. Consider using '");
    message.text.append(if operator[0] == '&' { "&&" } else if operator[0] == '|' { "||" } else { "!==" });
    message.text.append("' instead.\n");
}

fn report_invalid_write(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition,
                        update: bool, optional: bool) {
    append_diagnostic_position(message, path, position);
    if update {
        message.text.append(if optional { "TS2777" } else { "TS2357" });
        message.text.append(": The operand of an increment or decrement operator");
    } else {
        message.text.append(if optional { "TS2779" } else { "TS2364" });
        message.text.append(": The left-hand side of an assignment expression");
    }
    if optional { message.text.append(" may not be an optional property access.\n"); }
    else { message.text.append(" must be a variable or a property access.\n"); }
}

fn report_symbol_operator(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition, operator: const u8[:]) {
    append_diagnostic_position(message, path, position);
    message.text.append("TS2469: The '");
    message.text.append(operator);
    message.text.append("' operator cannot be applied to type 'symbol'.\n");
}

fn report_arithmetic_operand(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition,
                             code: i64) {
    append_diagnostic_position(message, path, position);
    if code == 2356 { message.text.append("TS2356: An arithmetic operand"); }
    else if code == 2362 { message.text.append("TS2362: The left-hand side of an arithmetic operation"); }
    else { message.text.append("TS2363: The right-hand side of an arithmetic operation"); }
    message.text.append(" must be of type 'any', 'number', 'bigint' or an enum type.\n");
}

fn report_nullish_operand(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition,
                          name: const u8[:], types: u8) {
    append_diagnostic_position(message, path, position);
    if types == TYPE_NULL { message.text.append("TS18047: '"); }
    else if types == TYPE_UNDEFINED { message.text.append("TS18048: '"); }
    else { message.text.append("TS18049: '"); }
    message.text.append(name);
    message.text.append("' is possibly ");
    if (types & TYPE_NULL) != 0 { message.text.append("'null'"); }
    if types == TYPE_NULLISH { message.text.append(" or "); }
    if (types & TYPE_UNDEFINED) != 0 { message.text.append("'undefined'"); }
    message.text.append(".\n");
}

fn report_nullish_invocation(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition, types: u8) {
    append_diagnostic_position(message, path, position);
    if types == TYPE_NULL { message.text.append("TS2721: Cannot invoke an object which is possibly 'null'.\n"); }
    else if types == TYPE_UNDEFINED { message.text.append("TS2722: Cannot invoke an object which is possibly 'undefined'.\n"); }
    else { message.text.append("TS2723: Cannot invoke an object which is possibly 'null' or 'undefined'.\n"); }
}

fn report_nullish_object(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition, types: u8) {
    append_diagnostic_position(message, path, position);
    if types == TYPE_NULL { message.text.append("TS2531: Object is possibly 'null'.\n"); }
    else if types == TYPE_UNDEFINED { message.text.append("TS2532: Object is possibly 'undefined'.\n"); }
    else { message.text.append("TS2533: Object is possibly 'null' or 'undefined'.\n"); }
}

fn report_compound_plus(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition,
                        left: u8, right: u8) {
    append_diagnostic_position(message, path, position);
    message.text.append("TS2365: Operator '+=' cannot be applied to types '");
    append_type(message, left);
    message.text.append("' and '");
    append_type(message, right);
    message.text.append("'.\n");
}


fn diagnostic_sort_key(text: const u8[:], entry: const DiagnosticEntry&) -> i64 {
    let start = entry.code_start;
    if entry.effect || start + 2 >= text.len || text[start] != 'T' || text[start + 1] != 'S' { return 0; }
    var code = 0;
    var at = start + 2;
    while at < text.len && decimal_digit(text[at]) {
        code = code * 10 + (text[at] - '0');
        at += 1;
    }
    // Checks on nested ?? operands run from shortest to longest. Give
    // both outcomes equal sort priority to preserve that order on ties.
    if code == 2869 || code == 2871 { return 2869; }
    // At a shared start, TypeScript puts the shorter span first, then
    // orders by code. Character ranges, binary expressions and invalid
    // heritage clauses extend beyond the first atom or identifier.
    let extended = code == 1517 || code == 2365 || code == 2367 || code == 2791 ||
                   code == 1171 || code == 2499 || code == 2500;
    return if extended || entry.extended_span { (1 << 32) + code } else { code };
}

// A property may violate several base types at the same source location.
fn contract_message_precedes(messages: const u8[:], entries: const DiagnosticEntry[:], a: i64, b: i64) -> bool {
    var left = entries[a].code_start;
    var right = entries[b].code_start;
    let end = if a + 1 < entries.len { entries[a + 1].start } else { messages.len };
    let last = if b + 1 < entries.len { entries[b + 1].start } else { messages.len };
    while left < end && right < last {
        if messages[left] != messages[right] { return messages[left] < messages[right]; }
        left += 1;
        right += 1;
    }
    return right < last || (left == end && a < b);
}

fn finish_directive_diagnostics(diagnostics: Diagnostics&, path: const u8[:], source: const u8[:],
                                 directives: const CommentDirective[:], lines: const i64[:],
                                 report_unused: bool) -> bool {
    var by_line: i64[>..] = [];
    if directives.len > 0 { by_line.resize(lines.len, -1); }
    var used: bool[>..] = [];
    used.resize(directives.len, false);
    for index in directives.len {
        let position = indexed_diagnostic_position(source, lines, directives[index].offset);
        let prior = by_line[position.line - 1];
        if prior >= 0 { used[prior] = true; }
        by_line[position.line - 1] = index;
    }

    let original_count = diagnostics.entries.len;
    var retained: i64[>..] = [];
    for index in original_count {
        var line = diagnostics.entries[index].position.line - 2;
        var suppressed = false;
        while line >= 0 && directives.len > 0 {
            let directive = by_line[line];
            if directive >= 0 {
                if diagnostics.entries[index].consumes_expect_error { used[directive] = true; }
                suppressed = !diagnostics.entries[index].effect;
                break;
            }
            var at = lines[line];
            let end = lines[line + 1];
            while at < end {
                let width = whitespace_width(source, at);
                if width == 0 { break; }
                at += width;
            }
            if at < end && line_break_width(source, at) == 0 &&
               !(at + 1 < end && source[at] == '/' && source[at + 1] == '/') { break; }
            line -= 1;
        }
        if !suppressed { retained.push(index); }
    }
    for index in directives.len {
        let directive = directives[index];
        if !report_unused || used[index] || !directive.expect_error { continue; }
        let position = indexed_diagnostic_position(source, lines, directive.offset);
        retained.push(diagnostics.entries.len);
        append_diagnostic_position(diagnostics, path, position);
        diagnostics.text.append("TS2578: Unused '@ts-expect-error' directive.\n");
    }

    let entries = diagnostics.entries[..];
    let messages = diagnostics.text[..];
    sort(retained) { a, b =>
        let left = entries[a].position.offset;
        let right = entries[b].position.offset;
        let first = if left == right { diagnostic_sort_key(messages, entries[a]) } else { 0 };
        let second = if left == right { diagnostic_sort_key(messages, entries[b]) } else { 0 };
        let tied = if first == second && (first == 2300 || first == 2411 || first == 2416 || first == 2420 || first == 2430) {
            contract_message_precedes(messages, entries, a, b)
        } else { a < b };
        left < right || (left == right && (first < second || (first == second && tied)))
    }
    var text: u8[>..] = [];
    var failed = false;
    for index in retained {
        failed = failed || entries[index].affects_exit;
        let end = if index + 1 < entries.len { entries[index + 1].start } else { diagnostics.text.len };
        text.append(diagnostics.text[entries[index].start..end]);
    }
    diagnostics.text.resize(0, 0);
    diagnostics.text.append(text);
    return failed;
}
