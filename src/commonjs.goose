// CommonJS exports of JavaScript files.
//
// 'module.exports = value' is the export assignment of the file. 'exports.name = value'
// and Object.defineProperty(exports, "name", ...) declare exported members.

inline fn commonjs_member_named(source: const u8[:], expressions: const Expression[:], index: i64, name: const u8[:]) -> bool {
    let member .= expressions[index];
    if member.kind == ExpressionKind.Property { return spells(source, member.token, name); }
    if member.kind != ExpressionKind.Element || member.right < 0 { return false; }
    let key .= expressions[member.right];
    return key.kind == ExpressionKind.Leaf && key.token.kind == TokenKind.String &&
           key.token.end - key.token.start == name.len + 2 && source[key.token.start + 1..key.token.end - 1] == name;
}

// The text 'module.exports', with either member syntax.
fn module_exports_access(source: const u8[:], expressions: const Expression[:], index: i64) -> bool {
    if index < 0 || !commonjs_member_named(source, expressions, index, "exports") { return false; }
    let receiver .= expressions[expressions[index].left];
    return receiver.kind == ExpressionKind.Leaf && spells(source, receiver.token, "module");
}

fn exports_object(source: const u8[:], expressions: const Expression[:], index: i64) -> bool {
    if index < 0 { return false; }
    let value .= expressions[index];
    return (value.kind == ExpressionKind.Leaf && spells(source, value.token, "exports")) ||
           module_exports_access(source, expressions, index);
}

fn static_member_access(expressions: const Expression[:], index: i64) -> bool {
    let member .= expressions[index];
    if member.kind == ExpressionKind.Property { return true; }
    if member.kind != ExpressionKind.Element || member.right < 0 { return false; }
    let key .= expressions[member.right];
    return key.kind == ExpressionKind.Leaf && (key.token.kind == TokenKind.String || key.token.kind == TokenKind.Number);
}

// Object.defineProperty(exports, "name", descriptor)
fn defines_export(source: const u8[:], expressions: const Expression[:], call: const Expression&) -> bool {
    if call.kind != ExpressionKind.Call || call.construct || call.alternate != 3 || call.spread_arguments { return false; }
    let callee .= expressions[call.left];
    if callee.kind != ExpressionKind.Property || !spells(source, callee.token, "defineProperty") { return false; }
    let receiver .= expressions[callee.left];
    if receiver.kind != ExpressionKind.Leaf || !spells(source, receiver.token, "Object") { return false; }
    let first .= expressions[call.right];
    if !exports_object(source, expressions, first.left) || first.right < 0 { return false; }
    let key .= expressions[expressions[first.right].left];
    return key.kind == ExpressionKind.Leaf && (key.token.kind == TokenKind.String || key.token.kind == TokenKind.Number);
}

// A type alias symbol can stand for a name, a dotted name or a class.
fn aliases_entity(expressions: const Expression[:], index: i64) -> bool {
    var at = index;
    while expressions[at].kind == ExpressionKind.Property && !expressions[at].optional { at = expressions[at].left; }
    return (expressions[at].kind == ExpressionKind.Leaf && expressions[at].token.kind == TokenKind.Identifier) ||
           expressions[index].kind == ExpressionKind.Class;
}

fn declares_commonjs_name(parser: Parser&, source: const u8[:], declarations: const Declaration[:]) -> bool {
    for &declaration in declarations {
        // A top-level expression statement is an unnamed declaration at its first token.
        if declaration.name.start == declaration.statement_start { continue; }
        if spells(source, declaration.name, "module") || spells(source, declaration.name, "exports") { return true; }
    }
    for &local in parser.locals {
        if spells(source, local.name, "module") || spells(source, local.name, "exports") { return true; }
    }
    for &parameter in parser.parameters {
        if spells(source, parameter.name, "module") || spells(source, parameter.name, "exports") { return true; }
    }
    return false;
}

fn bind_commonjs_exports(parser: Parser&, source: const u8[:], declarations: const Declaration[:]) {
    // Speculative parsing can leave a second copy of an assignment, so count positions.
    var assigned = -1;
    var value = -1;
    var alias = false;
    var several = false;
    var members = false;
    for index in parser.expressions.len {
        let expression .= parser.expressions[index];
        if defines_export(source, parser.expressions, expression) { members = true; continue; }
        if expression.kind != ExpressionKind.Assignment || !spells(source, expression.token, "=") { continue; }
        let target = expression.left;
        if module_exports_access(source, parser.expressions, target) {
            let right .= parser.expressions[expression.right];
            if right.kind == ExpressionKind.Leaf && spells(source, right.token, "exports") { continue; }
            let start = expression_start(parser.expressions, target);
            if start == assigned { value = expression.right; continue; }
            several = several || assigned >= 0;
            let entity = aliases_entity(parser.expressions, expression.right);
            // The last alias is the declaration, or else the first assignment.
            let better = assigned < 0 || (entity && (!alias || start > assigned)) || (!entity && !alias && start < assigned);
            if better { assigned = start; value = expression.right; }
            alias = alias || entity;
        } else if static_member_access(parser.expressions, target) &&
                  exports_object(source, parser.expressions, parser.expressions[target].left) {
            members = true;
        }
    }
    if assigned < 0 || !members { return; }
    jsdoc_issue(parser, assigned, "TS2309: An export assignment cannot be used in a module with other exported elements.");
    if several || declares_commonjs_name(parser, source, declarations) { return; }
    // Members are not added to the exported value itself.
    let count = parser.expressions.len;
    for index in count {
        let member = parser.expressions[index];
        if !static_member_access(parser.expressions, index) || !exports_object(source, parser.expressions, member.left) { continue; }
        let start = parser.type_members.len;
        let receiver = parser.expressions[member.left];
        let token = if receiver.kind == ExpressionKind.Leaf { receiver.token } else { parser.expressions[receiver.left].token };
        parser.type_members.push(TypeSyntax {
            kind: TypeSyntaxKind.ImplicitAny, token: token,
            base_end: start + 1, end: start + 1,
        });
        parser.expressions[index].left = add_expression(parser, Expression {
            kind: ExpressionKind.TypeAssertion, token: token, left: member.left, binding: value,
            type_start: start, type_end: start + 1,
        });
    }
}

fn append_closed_class(source: const u8[:], key: const u8[:], class: const Declaration&, members: const Declaration[:],
                       display: Diagnostics&) -> bool {
    if class.initializer >= 0 || function_object_property(key) { return false; }
    for &member in members {
        if member.static_member && (member.static_block || member.computed_key >= 0 ||
            object_member_name(source, member.name) == key) { return false; }
    }
    display.text.append("typeof ");
    if class.anonymous { display.text.append("exports"); } else { append_token(source, class.name, display.text); }
    return true;
}

// Displays a function or an object literal that no assignment extends.
fn append_closed_value(checker: Checker&, source: const u8[:], key: const u8[:], value: i64, display: Diagnostics&) -> bool {
    let expressions = checker.expressions;
    var index = ungroup(expressions, value);
    var node .= expressions[index];
    if node.kind == ExpressionKind.Leaf && node.token.kind == TokenKind.Identifier {
        let name = object_member_name(source, node.token);
        let origin = get(checker.symbols, name);
        if origin == null || contains(checker.namespace_declarations, name) { return false; }
        let item .= checker.declarations[origin];
        if item.namespace_owner >= 0 || checker.values[origin].first_overload >= 0 { return false; }
        var fields = Diagnostics {};
        if !function_write_fields(checker, source, -1, name, key, fields) || fields.text.len > 0 { return false; }
        if item.function_declaration {
            return !function_object_property(key) && append_local_function_signature(checker, source, item, false, display, true);
        }
        if item.class_declaration {
            return append_closed_class(source, key, item, checker.declarations[origin + 1..origin + 1 + item.class_member_count], display);
        }
        if item.initializer < 0 || item.type_start < item.type_end || item.binding_pattern >= 0 ||
           !(spells(source, item.keyword, "const") || spells(source, item.keyword, "let") || spells(source, item.keyword, "var")) { return false; }
        index = ungroup(expressions, item.initializer);
        node .= expressions[index];
    }
    if node.kind == ExpressionKind.Arrow { return !function_object_property(key) && append_function_value(checker, source, -1, index, display); }
    if node.kind == ExpressionKind.Class {
        return append_closed_class(source, key, checker.local_classes[node.alternate], local_class_members(checker, node.alternate), display);
    }
    if node.kind != ExpressionKind.Object { return false; }
    var next = node.left;
    while next >= 0 {
        let field .= expressions[next];
        if field.alternate >= 0 || spells(source, field.token, "...") || object_member_name(source, field.token) == key { return false; }
        next = field.right;
    }
    return append_assignment_record(checker, source, AssignmentRecord { literal: node.left, empty_literal: node.left < 0 }, display);
}

// 'exports.name' where 'module.exports' was assigned a value without that member.
fn check_commonjs_member(checker: Checker&, source: const u8[:], path: const u8[:], index: i64) {
    let access .= checker.expressions[index];
    let receiver .= checker.expressions[access.left];
    if receiver.kind != ExpressionKind.TypeAssertion || receiver.binding < 0 { return; }
    let token = if access.kind == ExpressionKind.Element { checker.expressions[access.right].token } else { access.token };
    let key = object_member_name(source, token);
    if object_prototype_property(key) || global_binding(checker, "Function").has_type || global_binding(checker, "Object").has_type ||
       contains(checker.interface_heads, "Function") || contains(checker.interface_heads, "Object") { return; }
    var display = Diagnostics {};
    if !append_closed_value(checker, source, key, receiver.binding, display) { return; }
    if access.kind == ExpressionKind.Element {
        if !checker.no_implicit_any || token.kind == TokenKind.Number { return; }
        seek_diagnostic(checker, source, expression_start(checker.expressions, access.left));
        report_missing_object_index(checker.diagnostics, path, checker.position, display.text, key, key, true, "");
        checker.failed = true;
    } else { missing_binding_member(checker, source, path, access.token, display.text); }
}
