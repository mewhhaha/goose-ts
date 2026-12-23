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
    let exported = parser.expressions[value].token;
    if parser.expressions[value].kind != ExpressionKind.Leaf || exported.kind != TokenKind.Identifier { return; }
    var known = false;
    for &declaration in declarations {
        known = known || (declaration.namespace_owner < 0 && (declaration.function_declaration || declaration.class_declaration) &&
                          spells(source, declaration.name, source[exported.start..exported.end]));
    }
    if !known { return; }
    let count = parser.expressions.len;
    for index in count {
        let member = parser.expressions[index];
        if !static_member_access(parser.expressions, index) || !exports_object(source, parser.expressions, member.left) { continue; }
        let start = parser.type_members.len;
        parser.type_members.push(TypeSyntax {
            kind: TypeSyntaxKind.Query, token: exported, base_end: start + 1, end: start + 1,
        });
        parser.expressions[index].left = add_expression(parser, Expression {
            kind: ExpressionKind.TypeAssertion, token: exported, left: member.left, type_start: start, type_end: start + 1,
        });
    }
}
