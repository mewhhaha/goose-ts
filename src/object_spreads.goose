enum SpreadField { Unknown, Required, Optional, Missing, Untyped, Never }

// Falsy constituents can be ignored in a union with a spreadable type.
// On their own they do not supply an object.
enum SpreadType { Object, Falsy, Primitive, Any, Unknown }

fn combine_spread_types(left: SpreadType, right: SpreadType, intersection: bool) -> SpreadType {
    if left == SpreadType.Any || right == SpreadType.Any { return SpreadType.Any; }
    if intersection {
        if left == SpreadType.Unknown { return right; }
        if right == SpreadType.Unknown { return left; }
        if left == SpreadType.Falsy || right == SpreadType.Falsy { return SpreadType.Falsy; }
    } else {
        if left == SpreadType.Unknown || right == SpreadType.Unknown { return SpreadType.Unknown; }
        if left == SpreadType.Falsy { return right; }
        if right == SpreadType.Falsy { return left; }
    }
    if left == SpreadType.Primitive || right == SpreadType.Primitive { return SpreadType.Primitive; }
    return SpreadType.Object;
}

recursive fn spread_annotation(checker: Checker&, source: const u8[:], input: Span, depth: i64,
                               allowed: u8 = TYPE_ALL) -> SpreadType {
    if depth <= 0 || input.start >= input.end { return SpreadType.Object; }
    let span = contextual_array_type_span(checker, source, input.start, input.end);
    if span.start >= span.end { return SpreadType.Object; }
    let head .= checker.type_members[span.start];
    if head.end < span.end {
        var result = SpreadType.Falsy;
        var term = SpreadType.Object;
        var at = span.start;
        while at < span.end {
            let part .= checker.type_members[at];
            if part.end <= at || part.end > span.end || part.kind == TypeSyntaxKind.Conditional { return SpreadType.Object; }
            let next = spread_annotation(checker, source, Span { start: at, end: part.end }, depth - 1, allowed);
            if part.intersection { term = combine_spread_types(term, next, true); }
            else {
                if at != span.start { result = combine_spread_types(result, term, false); }
                term = next;
            }
            at = part.end;
        }
        return combine_spread_types(result, term, false);
    }
    if head.keyof { return SpreadType.Primitive; }
    if head.kind == TypeSyntaxKind.Template && head.base_end == span.end {
        return if byte_at(source, head.token.end) == '`' { SpreadType.Falsy } else { SpreadType.Primitive };
    }
    if head.kind != TypeSyntaxKind.Name { return SpreadType.Object; }
    let token = head.token;
    if head.base_end < span.end {
        let key = literal_type_index(checker, head.base_end, span.end);
        if key.kind == TokenKind.End || head.base_end + 2 != span.end { return SpreadType.Object; }
        let parameter = index_parameter_binding(checker, source, source[token.start..token.end]);
        if parameter < 0 { return SpreadType.Object; }
        let constraint = parameter_constraint(checker, parameter);
        let start, end = property_annotation(checker, source, checker.declarations, key, constraint.start, constraint.end);
        return spread_annotation(checker, source, Span { start: start, end: end }, depth - 1, allowed);
    }
    if spells(source, token, "any") { return SpreadType.Any; }
    if spells(source, token, "unknown") { return SpreadType.Unknown; }
    let types = annotation_member_type(source, token);
    if (types != TYPE_UNKNOWN && (types & allowed) == 0) || (types & (TYPE_VOID | TYPE_NULLISH | TYPE_NEVER)) != 0 ||
       literal_token_truthiness(source, token) == 0 {
        return SpreadType.Falsy;
    }
    if types != TYPE_UNKNOWN || spells(source, token, "symbol") { return SpreadType.Primitive; }
    let parameter = index_type_parameter(checker, source, span.start, span.end);
    if parameter >= 0 {
        let constraint = spread_annotation(checker, source, parameter_constraint(checker, parameter), depth - 1, allowed);
        return if constraint == SpreadType.Any { SpreadType.Unknown } else { constraint };
    }
    if checker.has_enum_bindings && enum_annotation_reference(checker, source, span).origin >= 0 {
        return SpreadType.Primitive;
    }
    return SpreadType.Object;
}

fn object_spread_initializer(expressions: const Expression[:], index: i64) -> bool {
    if index < 0 { return false; }
    let init .= expressions[ungroup(expressions, index)];
    return init.kind == ExpressionKind.Object || init.kind == ExpressionKind.Array ||
           init.kind == ExpressionKind.Arrow || init.construct;
}

// A class instance contributes its own public fields to a spread. Methods
// and accessors on the prototype are absent, unlike methods in an object
// literal. Keep the constructor's shape separate from the instance shape.
fn check_class_copy_property(checker: Checker&, source: const u8[:], path: const u8[:],
                             owner: i64, receiver: i64, token: Token) {
    let expressions = checker.expressions;
    let name = object_member_name(source, token);
    if object_prototype_property(name) || !unrefined_object_receiver(checker, source, checker.declarations,
                                                                    expressions, owner, receiver) { return; }
    let initial = prior_variable_initializer(checker, source, expressions, owner, receiver, token.start, false);
    var input = -1;
    var next = -1;
    if initial >= 0 {
        if expressions[initial].kind != ExpressionKind.Object { return; }
        next = expressions[initial].left;
    } else {
        let pattern, value = object_rest_source(checker, source, checker.declarations, expressions, owner, receiver, name);
        if pattern < 0 || expressions[expressions[pattern].left].right >= 0 { return; }
        input = value;
    }
    var origin = -1;
    var static = false;
    // Repeated spreads of the same class have the same set of keys.
    while input >= 0 || next >= 0 {
        if next >= 0 {
            let member .= expressions[next];
            if !spells(source, member.token, "...") || member.left < 0 { return; }
            input = member.left;
            next = member.right;
        }
        let index = ungroup(expressions, input);
        var target = class_value_origin(checker, source, expressions, owner, index);
        let constructor = target >= 0;
        if !constructor {
            var annotation = Span { start: 0, end: 0 };
            let instance, _ = class_instance_origin(checker, source, expressions, owner, index, annotation, false, true);
            target = instance;
        }
        if target < checker.declaration_base || target >= checker.declaration_base + checker.declarations.len ||
           (origin >= 0 && (target != origin || static != constructor)) { return; }
        origin = target;
        static = constructor;
        input = -1;
    }
    if origin < 0 || (static && name == "prototype") { return; }
    let class .= checker.all_declarations[origin];
    if !class.class_declaration || class.generic_count > 0 || class.initializer >= 0 || class.class_index_start >= 0 ||
       class.anonymous || contains(checker.augmentation_heads, origin) ||
       merged_class_declaration(checker, source, origin - checker.declaration_base, false) { return; }
    var display = Diagnostics {};
    display.text.push('{');
    var closest = source[..0];
    var limit = (name.len * 2 / 5 + 1) * 10;
    for &field in checker.all_declarations[origin + 1..origin + 1 + class.class_member_count] {
        if field.static_block || field.static_member != static { continue; }
        if field.computed_key >= 0 || field.name.kind != TokenKind.Identifier { return; }
        if field.function_declaration || field.accessor != 0 {
            if spells(source, field.name, "constructor") && field.parameter_start < field.parameter_end { return; }
            continue;
        }
        let visibility, readonly = member_modifiers(source, field.statement_start, field.name.start);
        if visibility != 0 || source[field.name.start] == '#' { continue; }
        let key = object_member_name(source, field.name);
        if key == name { return; }
        let score = property_spelling_distance(name, key, limit);
        if score < limit { limit = score; closest = key; }
        var value = Diagnostics {};
        if readonly && field.type_start == field.type_end && field.initializer >= 0 {
            let literal .= expressions[ungroup(expressions, field.initializer)];
            if literal.kind != ExpressionKind.Leaf || !append_assignment_literal(source, literal.token, value) { return; }
        } else if !repeated_field_type(checker, source, field, value) { return; }
        display.text.push(' ');
        display.text.append(key);
        display.text.append(if scan_spells(source, field.name.end, "?") { "?: " } else { ": " });
        display.text.append(value.text);
        display.text.push(';');
    }
    if static {
        display.text.append(" prototype: ");
        append_token(source, class.name, display.text);
        display.text.push(';');
    }
    if display.text.len > 1 { display.text.push(' '); }
    display.text.push('}');
    seek_diagnostic(checker, source, token.start);
    report_missing_property(checker.diagnostics, path, checker.position, name, display.text, closest);
    checker.failed = true;
}

// A typeof object test and an equality test against null both retain the
// null bit. Only the former also retains the nonprimitive constituents.
fn spread_object_guard(checker: Checker&, source: const u8[:], index: i64, flow: i64) -> bool {
    var at = flow;
    while at >= 0 {
        let fact .= checker.flow_values[at];
        if fact.kind == FlowValueKind.MemberNarrow {
            if fact.mask == TYPE_NULL && same_guarded_path(checker, source, checker.expressions, fact.right, index) {
                return fact.structural;
            }
        } else if fact.kind != FlowValueKind.Narrow { break; }
        at = fact.left;
    }
    return false;
}

fn invalid_object_spread(checker: Checker&, source: const u8[:], owner: i64, index: i64, actual: u8) -> bool {
    let expressions = checker.expressions;
    let value .= expressions[index];
    let start, end, initial = expression_annotation(checker, source, checker.declarations, expressions, owner, index);
    let annotation = Span { start: start, end: end };
    let member = value.kind == ExpressionKind.Property || value.kind == ExpressionKind.Element;
    let flow = if member { member_flow_value(checker, source, expressions, owner, index) } else { -1 };
    let allowed = narrow_member_nullish_type(checker, source, expressions, index, flow, TYPE_ALL, 32, false, true);
    let kind = spread_annotation(checker, source, annotation, 16, allowed);
    if kind == SpreadType.Any { return false; }
    if unknown_binding_type(checker, source, checker.declarations, expressions, owner, index) == UnknownBindingType.Unknown ||
       symbol_source(checker, source, owner, index) != SymbolSource.None { return true; }
    // For a declared unknown, the binding check already consulted the guards.
    // Reapplying its annotation would discard a successful object narrowing.
    if value.kind == ExpressionKind.Leaf && kind == SpreadType.Unknown &&
       annotation_is_unknown(checker, source, annotation) { return actual != TYPE_UNKNOWN; }
    if member {
        if enum_member_reference(checker, source, expressions, owner, index).found { return true; }
        if allowed == TYPE_NULL || allowed == 0 { return !spread_object_guard(checker, source, index, flow); }
        if (allowed & ~(TYPE_NULLISH | TYPE_VOID)) == 0 ||
           allowed == TYPE_STRING || allowed == TYPE_NUMBER || allowed == TYPE_BOOLEAN || allowed == TYPE_BIGINT { return true; }
        if kind == SpreadType.Unknown && (allowed & TYPE_NULLISH) != TYPE_NULLISH { return false; }
    }
    if start >= end { return actual != TYPE_UNKNOWN; }
    if value.kind == ExpressionKind.Leaf && kind != SpreadType.Unknown {
        var slot = saved_flow_slot(checker, source, checker.declarations[owner], expressions, index);
        if slot < 0 { slot = module_binding_flow_slot(checker, source, checker.declarations[owner], expressions, index); }
        if slot >= 0 {
            let flow = flow_at(checker, slot, index);
            if flow.value >= 0 {
                let write .= checker.flow_values[flow.value];
                if write.kind == FlowValueKind.Assignment && write.operator == '=' &&
                   object_spread_initializer(expressions, write.left) { return false; }
                if actual != TYPE_UNKNOWN { return true; }
                let narrowed = narrow_nullish_type(checker, source, owner, flow.value, TYPE_ALL);
                if narrowed != TYPE_ALL && narrowed != 0 {
                    return narrowed == TYPE_NUMBER || narrowed == TYPE_STRING || narrowed == TYPE_BOOLEAN || narrowed == TYPE_BIGINT;
                }
                return kind != SpreadType.Object;
            }
        }
        let init = if initial >= 0 { ungroup(expressions, initial) }
                   else { prior_variable_initializer(checker, source, expressions, owner, index, value.token.start, false) };
        if object_spread_initializer(expressions, init) { return false; }
    }
    return actual != TYPE_UNKNOWN || kind != SpreadType.Object;
}

// Rest assignment writes a target. A literal on the right also asks the
// pattern for a contextual type, which rejects a nested binding pattern.
recursive fn check_object_rest_target(checker: Checker&, source: const u8[:], path: const u8[:],
                                     owner: i64, target: i64, value: i64, whole: bool) -> bool {
    let expressions = checker.expressions;
    let index = assignment_operand(expressions, target);
    let operand .= expressions[index];
    if assignment_default(source, operand) || assignment_assertion(operand.kind) { return false; }
    let position = expression_start(expressions, target);
    if assignment_pattern(operand.kind) {
        var input = if value >= 0 { ungroup(expressions, value) } else { -1 };
        if input >= 0 && assignment_pattern(expressions[input].kind) {
            grammar_error_at(checker, source, path, position, 2501);
        }
        if target == index {
            if whole && input >= 0 && operand.kind == ExpressionKind.Array {
                if expressions[input].kind == ExpressionKind.Leaf {
                    input = prior_variable_initializer(checker, source, expressions, owner, input, position, true, false, false, true);
                }
                var display = Diagnostics {};
                if input >= 0 && append_closed_index_object(checker, source, expressions, input, false, display, 8, owner) {
                    seek_diagnostic(checker, source, position);
                    report_non_iterable(checker.diagnostics, path, checker.position, display.text, false);
                    checker.failed = true;
                }
            }
            return false;
        }
    }
    let optional = optional_assignment_target(expressions, index);
    if !optional && valid_assignment_target(source, expressions, target) { return false; }
    check_expression(checker, source, path, checker.declarations, expressions, owner, target, true);
    grammar_error_at(checker, source, path, position, if optional { 2778 } else { 2701 });
    return true;
}

let MERGED_SPREAD_PROPERTY: i64 = -2;

struct MergedSpreadArray {
    object: i32 = -1,
    access: i32 = -1,
}

fn object_literal_member_key(expressions: const Expression[:], member: const Expression&) -> Token {
    if member.alternate < 0 { return member.token; }
    let key .= expressions[ungroup(expressions, member.alternate)];
    if key.kind == ExpressionKind.Leaf && (key.token.kind == TokenKind.String || key.token.kind == TokenKind.Number) {
        return key.token;
    }
    return Token { kind: TokenKind.End, start: 0, end: 0, line_break: false };
}

// Data properties, methods, getters and setters have different rules for
// repeated names. In particular a getter plus a setter is a single property.
let LITERAL_DATA: u8 = 1;
let LITERAL_METHOD: u8 = 2;
let LITERAL_GET: u8 = 4;
let LITERAL_SET: u8 = 8;

struct LiteralBinding {
    first: i64,
    second: i64 = -1,
    kinds: u8 = 0,
    conflict: bool = false,
    reported: bool = false,
}

// Only keys whose value differs from their spelling need temporary storage.
fn append_literal_name(checker: Checker&, source: const u8[:], owner: i64,
                       member: const Expression&, bytes: u8[>..]&) -> bool {
    var token = member.token;
    var negative = false;
    if member.alternate >= 0 {
        let expressions = checker.expressions;
        let key, _, _ = const_literal_source(checker, source, expressions, owner, member.alternate);
        let value .= expressions[key];
        if value.kind == ExpressionKind.Property || value.kind == ExpressionKind.Element {
            let item = enum_member_reference(checker, source, expressions, owner, key);
            if !item.found || !item.value.known { return false; }
            if item.value.types == TYPE_STRING {
                bytes.append(checker.enum_text[item.value.text.start..item.value.text.end]);
            } else if item.value.types == TYPE_NUMBER {
                emit_enum_number(item.value.number, bytes);
            } else { return false; }
            return true;
        }
        if value.kind == ExpressionKind.Unary && (spells(source, value.token, "-") || spells(source, value.token, "+")) {
            let operand .= expressions[ungroup(expressions, value.left)];
            if operand.kind != ExpressionKind.Leaf || operand.token.kind != TokenKind.Number { return false; }
            negative = spells(source, value.token, "-");
            token = operand.token;
        } else if (value.kind == ExpressionKind.Leaf && value.token.kind != TokenKind.Identifier) ||
                  (value.kind == ExpressionKind.Template && value.right < 0) {
            token = value.token;
        } else { return false; }
    }
    if token.kind == TokenKind.Number {
        let number = read_enum_number(source, token);
        if !number.known { return false; }
        if negative { bytes.push('-'); }
        emit_enum_number(number.number, bytes);
        return true;
    }
    let name = object_member_name(source, token);
    for byte in name {
        if byte == '\\' { return append_escaped_export_name(name, bytes); }
    }
    return false;
}

// A unique symbol is identified by its declaration, even when two
// receivers refer to the same readonly field or a function returns typeof it.
fn symbol_key_origin(checker: Checker&, source: const u8[:], owner: i64, input: i64) -> i64 {
    if input < 0 || owner < 0 || owner >= checker.declarations.len { return -1; }
    let expressions = checker.expressions;
    let index = ungroup(expressions, input);
    let key .= expressions[index];
    var target = -1;
    if key.kind == ExpressionKind.Property && !key.optional {
        let name = object_member_name(source, key.token);
        let parent = local_namespace_receiver(checker, source, checker.declarations[owner], expressions, owner, key.left);
        if parent >= 0 {
            target = scoped_namespace_member(checker, source, parent, name, false, false, true);
        } else {
            let root = ungroup(expressions, key.left);
            let receiver .= expressions[root];
            if receiver.kind != ExpressionKind.Leaf || local_reference(checker, root) >= 0 { return -1; }
            let symbol = get(checker.symbols, object_member_name(source, receiver.token));
            if symbol == null { return -1; }
            let variable .= checker.declarations[symbol];
            if variable.type_start >= variable.type_end { return -1; }
            let view = DeclaredType { file: checker.file_id, syntax: Span { start: variable.type_start, end: variable.type_end },
                                      owner: checker.declaration_base + symbol };
            let field = declared_member(checker, view, name, -1, 12);
            let value = field.annotation;
            if !field.present || value.file != checker.file_id || value.syntax.start + 1 != value.syntax.end { return -1; }
            let annotation .= checker.type_members[value.syntax.start];
            return if annotation.unique_symbol { annotation.token.start } else { -1 };
        }
    } else if key.kind == ExpressionKind.Call && !key.construct && !key.optional {
        let callee = ungroup(expressions, key.left);
        if expressions[callee].kind != ExpressionKind.Leaf || local_reference(checker, callee) >= 0 { return -1; }
        let symbol = get(checker.symbols, object_member_name(source, expressions[callee].token));
        if symbol == null { return -1; }
        let function .= checker.declarations[symbol];
        if !function.function_declaration || function.overload_signature || function.type_start + 1 != function.type_end { return -1; }
        let query .= checker.type_members[function.type_start];
        if query.kind != TypeSyntaxKind.Query || query.keyof || query.arguments != 0 { return -1; }
        let result = get(checker.symbols, object_member_name(source, query.token));
        if result == null { return -1; }
        target = result;
    } else if key.kind == ExpressionKind.Leaf && key.token.kind == TokenKind.Identifier && local_reference(checker, index) < 0 {
        let symbol = get(checker.symbols, object_member_name(source, key.token));
        if symbol == null { return -1; }
        target = symbol;
    }
    if target < 0 { return -1; }
    let declaration .= checker.declarations[target];
    if !spells(source, declaration.keyword, "const") { return -1; }
    if declaration.type_start < declaration.type_end {
        if declaration.type_start + 1 != declaration.type_end || !checker.type_members[declaration.type_start].unique_symbol { return -1; }
    } else if declaration.initializer < 0 || !symbol_factory(checker, source, target, declaration.initializer) { return -1; }
    return declaration.name.start;
}

fn literal_binding_key(checker: Checker&, source: const u8[:], owner: i64,
                       member: const Expression&, bytes: const u8[:], span: const Span&?) -> const u8[:], bool, bool {
    if span != null { return bytes[span.start..span.end], false, true; }
    let expressions = checker.expressions;
    let token = object_literal_member_key(expressions, member);
    if token.kind != TokenKind.End { return object_member_name(source, token), false, true; }
    return constant_property_key(checker, source, owner, member.alternate);
}

fn constant_property_key(checker: Checker&, source: const u8[:], owner: i64, input: i64) -> const u8[:], bool, bool {
    let expressions = checker.expressions;
    let key, named, _ = const_literal_source(checker, source, expressions, owner, input);
    let value .= expressions[key];
    if value.kind == ExpressionKind.Template && value.left < 0 && value.right < 0 {
        let literal = presence_key(value);
        return object_member_name(source, literal), false, true;
    }
    if value.kind == ExpressionKind.Leaf && (value.token.kind == TokenKind.String || value.token.kind == TokenKind.Number) {
        return object_member_name(source, value.token), false, true;
    }
    if value.kind == ExpressionKind.Unary && (spells(source, value.token, "+") || spells(source, value.token, "-")) {
        let number .= expressions[ungroup(expressions, value.left)];
        if number.kind == ExpressionKind.Leaf && number.token.kind == TokenKind.Number {
            let text = object_member_name(source, number.token);
            if spells(source, value.token, "+") || text == "0" { return text, false, true; }
            if value.token.end == number.token.start {
                return source[value.token.start..number.token.start + text.len], false, true;
            }
        }
    }
    if value.kind == ExpressionKind.Property && contains_sorted_name(WELL_KNOWN_SYMBOLS, source[value.token.start..value.token.end]) &&
       standard_static_receiver(checker, source, checker.declarations, expressions, owner, value.left, "Symbol") {
        return source[value.token.start..value.token.end], true, true;
    }
    if named && symbol_factory(checker, source, owner, key) {
        let ref = expressions[ungroup(expressions, input)].token;
        return source[ref.start..ref.end], true, true;
    }
    if value.kind == ExpressionKind.Leaf && value.token.kind == TokenKind.Identifier {
        let name = source[value.token.start..value.token.end];
        let item = get(checker.symbols, name);
        if item != null && local_reference(checker, key) < 0 {
            let declaration .= checker.declarations[item];
            if declaration.type_end == declaration.type_start + 1 {
                let annotation .= checker.type_members[declaration.type_start];
                if annotation.unique_symbol { return name, true, true; }
                if annotation.token.kind == TokenKind.String || annotation.token.kind == TokenKind.Number {
                    return object_member_name(source, annotation.token), false, true;
                }
            }
        }
    }
    return "", false, false;
}

fn duplicate_literal_name(checker: Checker&, source: const u8[:], path: const u8[:], index: i64) {
    let member .= checker.expressions[index];
    var token = member.token;
    if member.alternate >= 0 {
        let key .= checker.expressions[ungroup(checker.expressions, member.alternate)];
        let close = scan(source, key.token.end);
        if spells(source, close, "]") { token.end = close.end; }
    }
    seek_diagnostic(checker, source, token.start);
    report_name_error(checker.diagnostics, path, checker.position, source[token.start..token.end], 2300);
    checker.failed = true;
}

fn check_literal_names(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64, first: i64) {
    let expressions = checker.expressions;
    if first < 0 || expressions[first].right < 0 { return; }
    // Finish growing the buffer before borrowing its slices as table keys.
    var normalized = HashTable<i64, Span> {};
    var bytes: u8[>..] = [];
    var cursor = first;
    while cursor >= 0 {
        let member .= expressions[cursor];
        let start = bytes.len;
        if member.left >= 0 && !spells(source, member.token, "...") &&
           append_literal_name(checker, source, owner, member, bytes) {
            insert(normalized, cursor, Span { start: start, end: bytes.len });
        }
        cursor = member.right;
    }
    var names = HashTable<const u8[:], LiteralBinding> {};
    var symbols = HashTable<const u8[:], LiteralBinding> {};
    var unique = HashTable<i64, LiteralBinding> {};
    var next = first;
    while next >= 0 {
        let index = next;
        let member .= expressions[index];
        next = member.right;
        if member.left < 0 || spells(source, member.token, "...") { continue; }
        let name, symbol, bound = literal_binding_key(checker, source, owner, member, bytes, get(normalized, index));
        let origin = if symbol || !bound { symbol_key_origin(checker, source, owner, member.alternate) } else { -1 };
        if !bound && origin < 0 { continue; }
        let group: LiteralBinding& = if origin >= 0 { get_or_insert(unique, origin, LiteralBinding { first: index }) }
                                     else if symbol { get_or_insert(symbols, name, LiteralBinding { first: index }) }
                                     else { get_or_insert(names, name, LiteralBinding { first: index }) };
        let value .= expressions[member.left];
        var kind = LITERAL_DATA;
        if value.kind == ExpressionKind.ObjectMethod {
            let accessor = checker.local_classes[value.alternate].accessor;
            kind = if accessor == 'g' { LITERAL_GET } else if accessor == 's' { LITERAL_SET } else { LITERAL_METHOD };
        }
        let prior = group.kinds;
        group.kinds |= kind;
        if prior == 0 { continue; }
        if !group.conflict {
            var code = 0;
            let accessors = LITERAL_GET | LITERAL_SET;
            if prior == LITERAL_DATA && kind == LITERAL_DATA { code = 1117; }
            else if (prior & kind & accessors) != 0 { code = 1118; }
            else if (prior & kind) == 0 && ((prior & accessors) == 0 || (kind & accessors) == 0) { code = 1119; }
            if code != 0 { grammar_error_at(checker, source, path, member.token.start, code); }
            if code == 1118 || (group.kinds & LITERAL_METHOD) != 0 {
                // Methods with a late-bound key conflict at the later declaration.
                let late_method = prior == LITERAL_METHOD && kind == LITERAL_METHOD &&
                                   object_literal_member_key(expressions, member).kind == TokenKind.End;
                if !group.reported && !late_method {
                    duplicate_literal_name(checker, source, path, group.first);
                    if group.second >= 0 { duplicate_literal_name(checker, source, path, group.second); }
                }
                duplicate_literal_name(checker, source, path, index);
                group.reported = true;
            }
            if code == 1119 { group.conflict = true; }
        }
        group.second = index;
    }
}

enum SpreadRequirement { Required, OtherObject, MayOmit, Never, Untyped, Nullish }

// An overwrite requires a key on every possible object, independently
// of the key's value type. Combine intersections before union alternatives.
recursive fn spread_requirement(checker: Checker&, source: const u8[:], input: Span,
                                name: const u8[:], depth: i64) -> SpreadRequirement {
    if depth <= 0 || input.start >= input.end { return SpreadRequirement.Untyped; }
    let span = contextual_type_span(checker, source, input.start, input.end);
    if span.start >= span.end { return SpreadRequirement.Untyped; }
    let nodes = checker.type_members;
    let head .= nodes[span.start];
    if head.end == span.end {
        if head.kind == TypeSyntaxKind.Name && head.base_end == span.end && !head.keyof {
            if spells(source, head.token, "any") { return SpreadRequirement.Untyped; }
            if spells(source, head.token, "never") { return SpreadRequirement.Never; }
            if spells(source, head.token, "null") || spells(source, head.token, "undefined") {
                return SpreadRequirement.Nullish;
            }
        }
        if untyped_annotation(checker, source, span.start, span.end, false) { return SpreadRequirement.Untyped; }
        let start, end = object_member_span(checker, source, checker.declarations, span.start, span.end);
        let field, stop = object_member_annotation(checker, source, checker.declarations, name, start, end);
        if field < stop && !nodes[field - 1].optional { return SpreadRequirement.Required; }
        return if start < end { SpreadRequirement.OtherObject } else { SpreadRequirement.MayOmit };
    }
    var possible = false;
    var omitted = false;
    var at = span.start;
    while at < span.end {
        var term = SpreadRequirement.MayOmit;
        while at < span.end {
            let part .= nodes[at];
            if part.end <= at || part.end > span.end || part.kind == TypeSyntaxKind.Conditional {
                return SpreadRequirement.Untyped;
            }
            let next = spread_requirement(checker, source, Span { start: at, end: part.end }, name, depth - 1);
            if next == SpreadRequirement.Untyped { return next; }
            let object = term == SpreadRequirement.Required || term == SpreadRequirement.OtherObject;
            let next_object = next == SpreadRequirement.Required || next == SpreadRequirement.OtherObject;
            if next == SpreadRequirement.Never || (object && next == SpreadRequirement.Nullish) ||
               (next_object && term == SpreadRequirement.Nullish) { term = SpreadRequirement.Never; }
            else if term != SpreadRequirement.Never {
                if next == SpreadRequirement.Nullish || term == SpreadRequirement.Nullish { term = SpreadRequirement.Nullish; }
                else if next == SpreadRequirement.Required { term = next; }
                else if !object { term = next; }
            }
            at = part.end;
            if at == span.end || !nodes[at].intersection { break; }
        }
        // A later 'any' also absorbs a union nested in an intersection.
        omitted = omitted || (term != SpreadRequirement.Never && term != SpreadRequirement.Required);
        possible = possible || term == SpreadRequirement.Required;
    }
    if omitted { return SpreadRequirement.MayOmit; }
    return if possible { SpreadRequirement.Required } else { SpreadRequirement.Never };
}

// A spread of a nullable object can contribute no keys. The copy keeps
// optional fields, but a separate explicit writer can make a key required.
fn optional_spread_read(checker: Checker&, source: const u8[:], owner: i64, index: i64) -> u8 {
    let expressions = checker.expressions;
    let receiver = ungroup(expressions, expressions[index].left);
    if expressions[receiver].kind != ExpressionKind.Leaf { return TYPE_UNKNOWN; }
    let slot = local_reference(checker, receiver);
    if slot < 0 { return TYPE_UNKNOWN; }
    let local .= checker.locals[slot];
    if local.initializer < 0 || local.type_start != local.type_end || local.binding_root >= 0 { return TYPE_UNKNOWN; }
    let object .= expressions[ungroup(expressions, local.initializer)];
    if object.kind != ExpressionKind.Object || !object.object_spread { return TYPE_UNKNOWN; }
    let key = member_key(expressions, index);
    if key.kind == TokenKind.End { return TYPE_UNKNOWN; }
    let name = object_member_name(source, key);
    var types = TYPE_UNKNOWN;
    var at = object.left;
    while at >= 0 {
        let entry .= expressions[at];
        if spells(source, entry.token, "...") {
            let input = ungroup(expressions, entry.left);
            if expressions[input].kind != ExpressionKind.Leaf { return TYPE_UNKNOWN; }
            let first, last, _ = expression_annotation(checker, source, checker.declarations, expressions, owner, input);
            let field, end = property_annotation_named(checker, source, checker.declarations, name, first, last);
            if field >= end || field < 1 || checker.type_members[field - 1].kind != TypeSyntaxKind.ObjectProperty {
                return TYPE_UNKNOWN;
            }
            if !checker.type_members[field - 1].optional &&
               expression_nullish_type(checker, source, checker.declarations, expressions, owner, input) == 0 { return TYPE_UNKNOWN; }
            let part = ambient_primitive_type(source, checker.type_members, field, end);
            if part == TYPE_UNKNOWN || (types != TYPE_UNKNOWN && types != part) { return TYPE_UNKNOWN; }
            types = part;
        } else if entry.alternate >= 0 || object_member_name(source, entry.token) == name { return TYPE_UNKNOWN; }
        at = entry.right;
    }
    if types == TYPE_UNKNOWN { return TYPE_UNKNOWN; }
    let read = optional_member_types(checker, source, owner, index, types);
    return member_value_after_narrowing(checker, source, expressions, owner, index, read, true);
}

recursive fn spread_field_presence(checker: Checker&, source: const u8[:], declarations: const Declaration[:],
                                   expressions: const Expression[:], owner: i64, operand: i64, name: const u8[:],
                                   check_overwrite: bool = false, branch_depth: i64 = 0) -> SpreadField {
    if branch_depth > 12 || operand < 0 { return SpreadField.Unknown; }
    let first, last, initializer = expression_annotation(checker, source, declarations, expressions, owner, operand);
    if first < last {
        let span = contextual_type_span(checker, source, first, last);
        if span.start >= span.end { return SpreadField.Unknown; }
        if branch_depth > 0 && span.start + 1 == span.end && spells(source, checker.type_members[span.start].token, "never") {
            return SpreadField.Never;
        }
        if checker.type_members[span.start].end != span.end {
            if check_overwrite && spread_requirement(checker, source, span, name, 12) == SpreadRequirement.Required {
                return SpreadField.Required;
            }
            return SpreadField.Unknown;
        }
        if untyped_annotation(checker, source, span.start, span.end, false) { return SpreadField.Untyped; }
        let start, end = object_member_span(checker, source, declarations, span.start, span.end);
        let field, stop = object_member_annotation(checker, source, declarations, name, start, end);
        if field < stop {
            return if checker.type_members[field - 1].optional { SpreadField.Optional } else { SpreadField.Required };
        }
        let imported .= imported_type_reference(checker, source, span);
        let fields = resolve_binding_shape(checker.published_binding_properties, imported.properties);
        let index = named_binding_property(checker.published_binding_properties, checker.published_sources, fields, name);
        if index >= 0 {
            return if checker.published_binding_properties[index].optional { SpreadField.Optional } else { SpreadField.Required };
        }
        let presence, _ = object_property_presence(checker, source, declarations, span, name, 16);
        return if presence == PropertyPresence.Missing { SpreadField.Missing } else { SpreadField.Unknown };
    }
    let object .= expressions[ungroup(expressions, if initializer >= 0 { initializer } else { operand })];
    if check_overwrite && object.kind == ExpressionKind.Conditional {
        let yes = spread_field_presence(checker, source, declarations, expressions, owner, object.right, name, true, branch_depth + 1);
        let no = spread_field_presence(checker, source, declarations, expressions, owner, object.alternate, name, true, branch_depth + 1);
        if yes == SpreadField.Never { return no; }
        if no == SpreadField.Never || yes == no { return yes; }
        if yes == SpreadField.Untyped || no == SpreadField.Untyped { return SpreadField.Untyped; }
        return SpreadField.Unknown;
    }
    if branch_depth > 0 && (object.kind == ExpressionKind.ConstAssertion || object.kind == ExpressionKind.Satisfies) {
        return spread_field_presence(checker, source, declarations, expressions, owner, object.left, name, true, branch_depth + 1);
    }
    if object.kind == ExpressionKind.Object {
        var presence = SpreadField.Missing;
        var next = object.left;
        while next >= 0 {
            let member .= expressions[next];
            let key = object_literal_member_key(expressions, member);
            if branch_depth > 0 && spells(source, member.token, "...") {
                // An any spread makes the entire branch untyped, even when
                // an explicit field appeared earlier in the object.
                let part = spread_field_presence(checker, source, declarations, expressions, owner, member.left, name, true, branch_depth + 1);
                if part == SpreadField.Untyped || part == SpreadField.Unknown { return part; }
                if part == SpreadField.Required { presence = part; }
            } else if key.kind == TokenKind.End || spells(source, member.token, "...") {
                if presence != SpreadField.Required { presence = SpreadField.Unknown; }
            } else if object_member_name(source, key) == name {
                if branch_depth == 0 { return SpreadField.Required; }
                presence = SpreadField.Required;
            }
            next = member.right;
        }
        return presence;
    }
    return SpreadField.Unknown;
}

recursive fn spread_property_writer(checker: Checker&, source: const u8[:], declarations: const Declaration[:],
                                    expressions: const Expression[:], owner: i64, object: i64, name: const u8[:]) -> i64 {
    // A sole candidate needs no type lookup. Most updates spread one object
    // and assign a different member.
    var candidate = -1;
    var entry = expressions[object].left;
    while entry >= 0 {
        let member .= expressions[entry];
        let key = object_literal_member_key(expressions, member);
        if spells(source, member.token, "...") || (key.kind != TokenKind.End && object_member_name(source, key) == name) {
            if candidate >= 0 { break; }
            candidate = entry;
        }
        entry = member.right;
    }
    if entry < 0 { return candidate; }
    var writer = -1;
    var next = expressions[object].left;
    while next >= 0 {
        let member .= expressions[next];
        if spells(source, member.token, "...") {
            let presence = spread_field_presence(checker, source, declarations, expressions, owner, member.left, name);
            if presence == SpreadField.Untyped { return -1; }
            if presence == SpreadField.Optional && writer != -1 { writer = MERGED_SPREAD_PROPERTY; }
            else if presence != SpreadField.Missing { writer = next; }
        } else {
            let key = object_literal_member_key(expressions, member);
            if key.kind != TokenKind.End && object_member_name(source, key) == name { writer = next; }
        }
        next = member.right;
    }
    return writer;
}

// An optional write keeps the old value when the operand omits the field.
recursive fn merged_spread_array(checker: Checker&, source: const u8[:], expressions: const Expression[:],
                                 owner: i64, object: i64, name: const u8[:], field: const u8[:] = "", remaining: i64 = 16) -> bool, u8 {
    if remaining == 0 { return false, TYPE_UNKNOWN; }
    let declarations = checker.declarations;
    var found = false;
    var known = false;
    var types = TYPE_UNKNOWN;
    var next = expressions[object].left;
    while next >= 0 {
        let member .= expressions[next];
        next = member.right;
        let spread = spells(source, member.token, "...");
        let key = object_literal_member_key(expressions, member);
        if !spread && (key.kind == TokenKind.End || object_member_name(source, key) != name) { continue; }
        let presence = if spread { spread_field_presence(checker, source, declarations, expressions, owner, member.left, name) }
                       else { SpreadField.Required };
        if presence == SpreadField.Missing { continue; }
        var first, last, initializer = expression_annotation(checker, source, declarations, expressions, owner, member.left);
        let nested = if initializer >= 0 && initializer < member.left { ungroup(expressions, initializer) } else { ungroup(expressions, member.left) };
        let inferred = spread && first == last && expressions[nested].kind == ExpressionKind.Object;
        if spread { first, last = property_annotation_named(checker, source, declarations, name, first, last); }
        var array = false;
        var value = TYPE_UNKNOWN;
        if first < last {
            array, value = array_receiver_annotation(checker, source, declarations, first, last);
            if field.len > 0 {
                let element = array_element_annotation(checker, source, first, last);
                let start, end = property_annotation_named(checker, source, declarations, field, element.start, element.end);
                if start < end { value = resolve_annotation(checker, source, declarations, checker.type_members, start, end); }
                else {
                    let item .= imported_type_reference(checker, source, element);
                    let property, _ = json_named_property(checker, item.properties, field);
                    value = property.types;
                }
            }
        } else if inferred {
            array, value = merged_spread_array(checker, source, expressions, owner, nested, name, field, remaining - 1);
        } else {
            var result = imported_expression_property(checker, source, declarations, expressions, owner, member.left,
                                                       expressions[object].token.start, if spread { name } else { "" });
            if spread {
                let property, _ = json_named_property(checker, result.properties, name);
                result = property;
            }
            array = result.array;
            value = result.array_element;
            if !array && !spread { array, value = array_callback_receiver(checker, source, declarations, expressions, owner, member.left); }
            if field.len > 0 {
                let property, _ = json_named_property(checker, result.array_element_properties, field);
                value = property.types;
            }
        }
        if presence == SpreadField.Optional && found {
            known = known && array;
            types = union_types(types, value);
        } else {
            found = true;
            known = array;
            types = value;
        }
    }
    return known, types;
}

// Resolve a guaranteed later write to a contextual property. A setter with
// no matching getter contributes undefined when the spread reads its value.
recursive fn spread_overwrite_type(checker: Checker&, source: const u8[:], owner: i64,
                                   next: i64, name: const u8[:]) -> u8 {
    let expressions = checker.expressions;
    let declarations = checker.declarations;
    var writer = -1;
    var at = next;
    while at >= 0 {
        let entry .= expressions[at];
        if spells(source, entry.token, "...") {
            let presence = spread_field_presence(checker, source, declarations, expressions, owner, entry.left, name);
            if presence == SpreadField.Required { writer = entry.left; }
            else if presence != SpreadField.Missing { writer = -1; }
        } else if entry.alternate >= 0 || object_member_name(source, entry.token) == name { writer = -1; }
        at = entry.right;
    }
    if writer < 0 { return TYPE_UNKNOWN; }
    let first, last, initializer = expression_annotation(checker, source, declarations, expressions, owner, writer);
    if first < last {
        let start, end = property_annotation_named(checker, source, declarations, name, first, last);
        if start >= end { return TYPE_UNKNOWN; }
        return resolve_annotation(checker, source, declarations, checker.type_members, start, end);
    }
    let object .= expressions[ungroup(expressions, if initializer >= 0 { initializer } else { writer })];
    if object.kind != ExpressionKind.Object || object.object_spread { return TYPE_UNKNOWN; }
    var result = TYPE_UNKNOWN;
    at = object.left;
    while at >= 0 {
        let member .= expressions[at];
        if member.alternate >= 0 { return TYPE_UNKNOWN; }
        if object_member_name(source, member.token) == name {
            let value .= expressions[ungroup(expressions, member.left)];
            if value.kind == ExpressionKind.ObjectMethod {
                if checker.local_classes[value.alternate].accessor != 's' { return TYPE_UNKNOWN; }
                result = TYPE_UNDEFINED;
            } else if value.kind == ExpressionKind.Leaf {
                result = literal_type(source, value.token);
                if spells(source, value.token, "undefined") {
                    result = check_expression(checker, source, "", declarations, expressions, owner, member.left, false);
                }
            } else { return TYPE_UNKNOWN; }
        }
        at = member.right;
    }
    return result;
}

// An optional spread field keeps the earlier value in a union. Reducing
// that union can ask for the type of the very getter being inferred.
recursive fn infer_getter_spread(checker: Checker&, source: const u8[:], owner: i64, input: i64) {
    let getter .= checker.declarations[owner];
    let stack = checker.values[owner].stack_index;
    if stack < 0 || !getter.class_member || getter.type_start < getter.type_end { return; }
    let expressions = checker.expressions;
    var index = ungroup(expressions, input);
    while expressions[index].kind == ExpressionKind.TypeAssertion || expressions[index].kind == ExpressionKind.ConstAssertion ||
          expressions[index].kind == ExpressionKind.Satisfies {
        index = ungroup(expressions, expressions[index].left);
    }
    if expressions[index].kind != ExpressionKind.Object || !expressions[index].object_spread { return; }
    let pair = paired_accessor(checker, source, query_class_owner(checker, owner), getter);
    if pair >= 0 && checker.declarations[pair].parameter_start < checker.declarations[pair].parameter_end {
        let param .= checker.parameters[checker.declarations[pair].parameter_end - 1];
        if param.type_start < param.type_end || param.default_value >= 0 { return; }
    }
    var next = expressions[index].left;
    while next >= 0 {
        let member .= expressions[next];
        next = member.right;
        if member.left < 0 || spells(source, member.token, "...") { continue; }
        let value .= expressions[ungroup(expressions, member.left)];
        if value.kind != ExpressionKind.Leaf || !spells(source, value.token, "this") { continue; }
        let key = object_literal_member_key(expressions, member);
        if key.kind == TokenKind.End { continue; }
        let name = object_member_name(source, key);
        var later = next;
        while later >= 0 {
            let entry .= expressions[later];
            later = entry.right;
            if !spells(source, entry.token, "...") {
                let other = object_literal_member_key(expressions, entry);
                if other.kind != TokenKind.End && object_member_name(source, other) == name { break; }
                continue;
            }
            let first, last, _ = expression_annotation(checker, source, checker.declarations, expressions, owner, entry.left);
            if first >= last { continue; }
            let span = contextual_type_span(checker, source, first, last);
            if span.start >= span.end || checker.type_members[span.start].end != span.end { continue; }
            let start, end = object_member_span(checker, source, checker.declarations, span.start, span.end);
            let field, stop = object_member_annotation(checker, source, checker.declarations, name, start, end);
            if field >= stop { continue; }
            if !checker.type_members[field - 1].optional { break; }
            let annotation = contextual_type_span(checker, source, field, stop);
            if annotation.start + 1 == annotation.end {
                let token = checker.type_members[annotation.start].token;
                if spells(source, token, "any") || spells(source, token, "unknown") { break; }
                if spells(source, token, "undefined") || spells(source, token, "never") { continue; }
            }
            mark_inference_cycle(checker, stack);
            return;
        }
    }
}

recursive fn check_spread_overwrites(checker: Checker&, source: const u8[:], path: const u8[:],
                                     declarations: const Declaration[:], expressions: const Expression[:], owner: i64,
                                     first: i64) {
    var last_spread = -1;
    var next = first;
    while next >= 0 {
        if spells(source, expressions[next].token, "...") { last_spread = next; }
        next = expressions[next].right;
    }
    if last_spread < 0 { return; }
    next = first;
    while next != last_spread {
        let member .= expressions[next];
        let key = object_literal_member_key(expressions, member);
        if !spells(source, member.token, "...") && key.kind != TokenKind.End {
            let name = object_member_name(source, key);
            var later = member.right;
            while later >= 0 {
                let entry .= expressions[later];
                if spells(source, entry.token, "...") &&
                   spread_field_presence(checker, source, declarations, expressions, owner, entry.left, name, true) == SpreadField.Required {
                    seek_diagnostic(checker, source, member.token.start);
                    report_spread_overwrite(checker.diagnostics, path, checker.position, name);
                    checker.failed = true;
                    break;
                }
                if later == last_spread { break; }
                later = entry.right;
            }
        }
        next = member.right;
    }
}
