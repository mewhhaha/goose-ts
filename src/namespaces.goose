// Lower nonambient namespace declarations into ordinary JavaScript.
struct NamespaceBindings {
    next_temp: i64 = 0,
    started: bool = false,
    temp_start: i64 = 0,
}

root struct NamespaceScratch {
    temps: u8[>..<] = [],
    values: u8[>..<] = [],
    keys: u8[>..<] = [],
}

fn source_uses_identifier(source: const u8[:], name: const u8[:]) -> bool {
    var token = scan(source, 0);
    while token.kind != TokenKind.End {
        if token.kind == TokenKind.Identifier && spells(source, token, name) { return true; }
        token = scan(source, token.end);
    }
    return false;
}

fn emit_namespace_separator(bindings: NamespaceBindings&, output: u8[>..]&) {
    if bindings.started { output.append(", "); }
    bindings.started = true;
}

fn cache_namespace_binding(source: const u8[:], bindings: NamespaceBindings&, scratch: NamespaceScratch&,
                           value: Span, output: u8[>..]&) -> Span {
    var name: u8[>..] = [];
    loop {
        let next = bindings.next_temp;
        bindings.next_temp += 1;
        if next == 8 || next == 13 { continue; }
        name.resize(0);
        name.push('_');
        if next < 26 { name.push(('a' + next) as u8); }
        else { format(name, next - 26); }
        if !source_uses_identifier(source, name) { break; }
    }
    if scratch.temps.len > bindings.temp_start { scratch.temps.append(", "); }
    scratch.temps.append(name);
    emit_namespace_separator(bindings, output);
    output.append(name);
    output.append(" = ");
    output.append(scratch.values[value.start..value.end]);
    let start = scratch.values.len;
    scratch.values.append(name);
    return Span { start: start, end: scratch.values.len };
}

fn append_binding_value(values: u8[>..<]&, value: Span) {
    for index in value.start..value.end { values.push(values[index]); }
}

fn append_binding_expression(source: const u8[:], body: BodySyntax, index: i64, indent: i64, values: u8[>..<]&) {
    var text: u8[>..] = [];
    emit_expression(source, body, index, indent, text);
    values.append(text);
}

fn namespace_binding_key(source: const u8[:], token: Token, output: u8[>..<]&) {
    if token.kind == TokenKind.String {
        output.append(source[token.start..token.end]);
    } else {
        output.push('"');
        output.append(source[token.start..token.end]);
        output.push('"');
    }
}

recursive fn namespace_binding_needs_cache(source: const u8[:], expressions: const Expression[:],
                                           index: i64, initializer: Token) -> bool {
    if index < 0 { return false; }
    let node .= expressions[index];
    if node.kind == ExpressionKind.Leaf {
        return initializer.kind == TokenKind.Identifier &&
               spells(source, node.token, source[initializer.start..initializer.end]);
    }
    if node.kind == ExpressionKind.BindingDefault {
        return namespace_binding_needs_cache(source, expressions, node.left, initializer);
    }
    var next = node.left;
    while next >= 0 {
        let item .= expressions[next];
        if item.alternate >= 0 || namespace_binding_needs_cache(source, expressions, item.left, initializer) { return true; }
        next = item.right;
    }
    return false;
}

recursive fn emit_namespace_binding(source: const u8[:], body: BodySyntax, index: i64, name: const u8[:],
                                     indent: i64, input: Span, identifier: bool, bindings: NamespaceBindings&,
                                     scratch: NamespaceScratch&, output: u8[>..]&) {
    let pattern .= body.expressions[index];
    var value = input;
    if pattern.kind == ExpressionKind.Leaf {
        emit_namespace_separator(bindings, output);
        output.append(name);
        output.push('.');
        append_token(source, pattern.token, output);
        output.append(" = ");
        output.append(scratch.values[value.start..value.end]);
        return;
    }
    if pattern.kind == ExpressionKind.BindingDefault {
        let saved = scratch.values.len;
        if !identifier { value = cache_namespace_binding(source, bindings, scratch, value, output); }
        let fallback .= body.expressions[pattern.right];
        let binding .= body.expressions[pattern.left];
        let nested = binding.kind == ExpressionKind.Object || binding.kind == ExpressionKind.Array;
        let cache = nested && fallback.kind != ExpressionKind.Leaf;
        let start = scratch.values.len;
        if nested && !cache { scratch.values.push('('); }
        append_binding_value(scratch.values, value);
        scratch.values.append(" === void 0 ? ");
        append_binding_expression(source, body, pattern.right, indent, scratch.values);
        scratch.values.append(" : ");
        append_binding_value(scratch.values, value);
        if nested && !cache { scratch.values.push(')'); }
        var selected = Span { start: start, end: scratch.values.len };
        if cache { selected = cache_namespace_binding(source, bindings, scratch, selected, output); }
        emit_namespace_binding(source, body, pattern.left, name, indent, selected, cache, bindings, scratch, output);
        scratch.values.resize(saved);
        return;
    }
    let object = pattern.kind == ExpressionKind.Object;
    var count = 0;
    var tail = pattern.left;
    var empty = true;
    while tail >= 0 {
        count += 1;
        let member .= body.expressions[tail];
        empty = empty && member.left < 0;
        if member.right < 0 { break; }
        tail = member.right;
    }
    let saved = scratch.values.len;
    if (!identifier && count != 1) || empty {
        value = cache_namespace_binding(source, bindings, scratch, value, output);
    }
    let object_rest = object && tail >= 0 && spells(source, body.expressions[tail].token, "...");
    let keys = scratch.keys.len;
    var next = pattern.left;
    var ordinal = 0;
    while next >= 0 {
        let member .= body.expressions[next];
        let rest = spells(source, member.token, "...");
        if member.left >= 0 {
            let start = scratch.values.len;
            if rest && object {
                scratch.values.append("__rest(");
                append_binding_value(scratch.values, value);
                scratch.values.append(", [");
                scratch.values.append(scratch.keys[keys..]);
                scratch.values.append("])");
            } else {
                append_binding_value(scratch.values, value);
                if !object {
                    scratch.values.append(if rest { ".slice(" } else { "[" });
                    format(scratch.values, ordinal);
                    scratch.values.push(if rest { ')' } else { ']' });
                } else if member.alternate >= 0 {
                    let key .= body.expressions[member.alternate];
                    let literal = key.kind == ExpressionKind.Leaf &&
                        (key.token.kind == TokenKind.String || key.token.kind == TokenKind.Number);
                    let key_start = scratch.values.len;
                    append_binding_expression(source, body, member.alternate, indent, scratch.values);
                    var key_text = Span { start: key_start, end: scratch.values.len };
                    if !literal { key_text = cache_namespace_binding(source, bindings, scratch, key_text, output); }
                    if object_rest {
                        if scratch.keys.len > keys { scratch.keys.append(", "); }
                        if literal { namespace_binding_key(source, key.token, scratch.keys); }
                        else {
                            let text = scratch.values[key_text.start..key_text.end];
                            scratch.keys.append("typeof ");
                            scratch.keys.append(text);
                            scratch.keys.append(" === \"symbol\" ? ");
                            scratch.keys.append(text);
                            scratch.keys.append(" : ");
                            scratch.keys.append(text);
                            scratch.keys.append(" + \"\"");
                        }
                    }
                    // Insert the key after the receiver, keeping the source bytes in
                    // scratch until the temporary assignment has been emitted.
                    let computed_start = scratch.values.len;
                    append_binding_value(scratch.values, value);
                    scratch.values.push('[');
                    append_binding_value(scratch.values, key_text);
                    scratch.values.push(']');
                    let element = Span { start: computed_start, end: scratch.values.len };
                    emit_namespace_binding(source, body, member.left, name, indent, element, false, bindings, scratch, output);
                    scratch.values.resize(start);
                    next = member.right;
                    ordinal += 1;
                    continue;
                } else {
                    if member.token.kind == TokenKind.Identifier {
                        scratch.values.push('.');
                        scratch.values.append(source[member.token.start..member.token.end]);
                    } else {
                        scratch.values.push('[');
                        scratch.values.append(source[member.token.start..member.token.end]);
                        scratch.values.push(']');
                    }
                    if object_rest {
                        if scratch.keys.len > keys { scratch.keys.append(", "); }
                        namespace_binding_key(source, member.token, scratch.keys);
                    }
                }
            }
            let element = Span { start: start, end: scratch.values.len };
            emit_namespace_binding(source, body, member.left, name, indent, element, false, bindings, scratch, output);
            scratch.values.resize(start);
        }
        next = member.right;
        ordinal += 1;
    }
    scratch.keys.resize(keys);
    scratch.values.resize(saved);
}

recursive fn namespace_pattern_has_rest(source: const u8[:], expressions: const Expression[:], index: i64) -> bool {
    if index < 0 { return false; }
    let node .= expressions[index];
    if node.kind == ExpressionKind.BindingDefault {
        return namespace_pattern_has_rest(source, expressions, node.left);
    }
    if node.kind != ExpressionKind.Object && node.kind != ExpressionKind.Array { return false; }
    var next = node.left;
    while next >= 0 {
        let member .= expressions[next];
        if (node.kind == ExpressionKind.Object && spells(source, member.token, "...")) ||
           namespace_pattern_has_rest(source, expressions, member.left) { return true; }
        next = member.right;
    }
    return false;
}

fn emit_namespace_rest_helper(output: u8[>..]&) {
    output.append("var __rest = (this && this.__rest) || function (s, e) {\n");
    output.append("    var t = {};\n");
    output.append("    for (var p in s) if (Object.prototype.hasOwnProperty.call(s, p) && e.indexOf(p) < 0)\n");
    output.append("        t[p] = s[p];\n");
    output.append("    if (s != null && typeof Object.getOwnPropertySymbols === \"function\")\n");
    output.append("        for (var i = 0, p = Object.getOwnPropertySymbols(s); i < p.length; i++) {\n");
    output.append("            if (e.indexOf(p[i]) < 0 && Object.prototype.propertyIsEnumerable.call(s, p[i]))\n");
    output.append("                t[p[i]] = s[p[i]];\n");
    output.append("        }\n");
    output.append("    return t;\n");
    output.append("};\n");
}

fn emit_namespace_invocation(name: const u8[:], parent_name: const u8[:], output: u8[>..]&,
                             newline: bool = true) {
    output.append("})(");
    if parent_name.len > 0 {
        output.append(name);
        output.append(" = ");
        output.append(parent_name);
        output.push('.');
    }
    output.append(name);
    output.append(" || (");
    if parent_name.len > 0 {
        output.append(parent_name);
        output.push('.');
    }
    output.append(name);
    output.append(" = {}));");
    if newline { output.push('\n'); }
}

recursive fn namespace_has_runtime(declarations: const Declaration[:], start: i64, preserve_const_enums: bool) -> bool {
    var index = start + 1;
    while index < declarations[start].namespace_end {
        let declaration .= declarations[index];
        if declaration.namespace_declaration {
            if !declaration.ambient && namespace_has_runtime(declarations, index, preserve_const_enums) { return true; }
            index = declaration.namespace_end;
            continue;
        }
        if !declaration.ambient && !declaration.alias && !declaration.class_member && !declaration.binding_leaf &&
           (!declaration.const_enum || preserve_const_enums) &&
           (!declaration.module_import || declaration.exported) &&
           (!declaration.export_list || !declaration.type_only_reference) { return true; }
        index += 1;
    }
    return false;
}

fn namespace_needs_declaration(source: const u8[:], declarations: const Declaration[:], index: i64,
                               preserve_const_enums: bool) -> bool {
    let declaration .= declarations[index];
    let parent = declaration.namespace_owner;
    let name = source[declaration.name.start..declaration.name.end];
    var previous = parent + 1;
    while previous < index {
        let sibling .= declarations[previous];
        if sibling.namespace_owner == parent && !sibling.ambient && spells(source, sibling.name, name) &&
           (sibling.class_declaration || sibling.function_declaration ||
            (sibling.enum_declaration && (!sibling.const_enum || preserve_const_enums)) ||
            (sibling.namespace_declaration && namespace_has_runtime(declarations, previous, preserve_const_enums))) {
            return false;
        }
        previous = if sibling.namespace_declaration { sibling.namespace_end } else { previous + 1 };
    }
    return true;
}

fn namespace_parameter_conflict(source: const u8[:], declarations: const Declaration[:], index: i64,
                                parameters: const Parameter[:], locals: const LocalDeclaration[:]) -> bool {
    let declaration .= declarations[index];
    let name = source[declaration.name.start..declaration.name.end];
    for &child in declarations[index + 1..declaration.namespace_end] {
        if child.alias || child.ambient { continue; }
        if !child.class_member && spells(source, child.name, name) { return true; }
        for &parameter in parameters[child.parameter_start..child.parameter_end] {
            if spells(source, parameter.name, name) { return true; }
        }
        for &local in locals[child.local_start..child.local_end] {
            if spells(source, local.name, name) { return true; }
        }
    }
    return false;
}

fn reserve_namespace_parameters(source: const u8[:], declarations: const Declaration[:],
                                parameters: const Parameter[:], locals: const LocalDeclaration[:],
                                preserve_const_enums: bool, spans: Span[>..]&, text: u8[>..]&) {
    var reserved = HashTable<const u8[:], i64> {};
    for &declaration, index in declarations {
        if !declaration.namespace_declaration || declaration.ambient ||
           !namespace_has_runtime(declarations, index, preserve_const_enums) { continue; }
        if spans.len == 0 { spans.resize(declarations.len, Span { start: 0, end: 0 }); }
        if !namespace_parameter_conflict(source, declarations, index, parameters, locals) { continue; }
        let name = source[declaration.name.start..declaration.name.end];
        let last = get(reserved, name);
        var suffix = if last == null { 0 } else { last };
        let start = text.len;
        loop {
            suffix += 1;
            text.resize(start);
            text.append(name);
            text.push('_');
            format(text, suffix);
            if !source_uses_identifier(source, text[start..text.len]) { break; }
        }
        insert(reserved, name, suffix);
        spans[index] = Span { start: start, end: text.len };
    }
}

recursive fn emit_namespace(source: const u8[:], body: BodySyntax, index: i64, indent: i64,
                            preserve_const_enums: bool, scratch: NamespaceScratch&, output: u8[>..]&,
                            binding_emitted: bool = false) {
    let declarations = body.namespace_declarations;
    let declaration .= declarations[index];
    let name = source[declaration.name.start..declaration.name.end];
    let parent = declaration.namespace_owner;
    let parameter_name = namespace_parameter(source, body, index);
    if !binding_emitted && namespace_needs_declaration(source, declarations, index, preserve_const_enums) {
        for _ in indent { output.append("    "); }
        if declaration.exported && indent == 0 { output.append("export "); }
        output.append(if parent < 0 || declarations[parent].namespace_dotted { "var " } else { "let " });
        output.append(name);
        output.append(";\n");
    }
    for _ in indent { output.append("    "); }
    output.append("(function (");
    output.append(parameter_name);
    output.append(") {\n");
    let scope_indent = indent + 1;
    let start = output.len;
    var resource = ResourceKind.None;
    if body.resources.active {
        for &member in declarations[index + 1..declaration.namespace_end] {
            if member.namespace_owner != index || member.ambient || member.exported { continue; }
            if member.resource == ResourceKind.Async { resource = ResourceKind.Async; break; }
            if member.resource == ResourceKind.Sync { resource = ResourceKind.Sync; }
        }
    }
    let environment = if resource != ResourceKind.None { reserve_resource_environment(source, body.resources) } else { 0 };
    var member_indent = scope_indent;
    if environment > 0 {
        for _ in scope_indent { output.append("    "); }
        emit_resource_scope_start(output, scope_indent, environment);
        output.push('\n');
        member_indent += 1;
    }
    var bindings = NamespaceBindings { temp_start: scratch.temps.len };
    var next = index + 1;
    while next < declaration.namespace_end {
        var child = declarations[next];
        let current = next;
        next = if child.namespace_declaration { child.namespace_end } else { next + 1 };
        if child.ambient || child.alias || child.class_member || child.binding_leaf { continue; }
        if child.namespace_declaration {
            if namespace_has_runtime(declarations, current, preserve_const_enums) {
                emit_namespace(source, body, current, member_indent, preserve_const_enums, scratch, output);
            }
        } else if child.enum_declaration {
            if !child.const_enum || preserve_const_enums {
                emit_enum_declaration(source, child, body, output, member_indent, parameter_name);
            }
        } else if child.function_declaration || child.class_declaration {
            let exported = child.exported;
            child.exported = false;
            for _ in member_indent { output.append("    "); }
            if child.function_declaration {
                emit_function(source, child, body.parameters, body, member_indent, output);
                output.push(10);
            } else {
                let members = declarations[current + 1..current + 1 + child.class_member_count];
                emit_class_header(source, child, members, body, member_indent, output);
                for &member in members { emit_class_member(source, member, body, member_indent + 1, output); }
                for _ in member_indent { output.append("    "); }
                output.append("}\n");
            }
            if exported {
                let member_name = source[child.name.start..child.name.end];
                for _ in member_indent { output.append("    "); }
                output.append(parameter_name);
                output.push('.');
                output.append(member_name);
                output.append(" = ");
                output.append(member_name);
                output.append(";\n");
            }
        } else if child.executable_statement {
            if environment > 0 { for _ in member_indent { output.append("    "); } }
            emit_statement(source, body, child.body, member_indent, true, output);
            output.push(10);
        } else if !child.export_list && !child.module_import {
            if child.exported {
                var variable = current;
                bindings.started = false;
                loop {
                    let part .= declarations[variable];
                    if part.initializer >= 0 {
                        if !bindings.started { for _ in member_indent { output.append("    "); } }
                        if part.binding_pattern >= 0 {
                            let target = ungroup(body.expressions, part.initializer);
                            let input .= body.expressions[target];
                            let saved = scratch.values.len;
                            let grouped = target == part.initializer &&
                                (input.kind == ExpressionKind.Binary || input.kind == ExpressionKind.Conditional ||
                                 input.kind == ExpressionKind.Assignment || input.kind == ExpressionKind.Arrow ||
                                 input.kind == ExpressionKind.Unary);
                            if grouped { scratch.values.push('('); }
                            append_binding_expression(source, body, part.initializer, member_indent, scratch.values);
                            if grouped { scratch.values.push(')'); }
                            var value = Span { start: saved, end: scratch.values.len };
                            var identifier = input.kind == ExpressionKind.Leaf && input.token.kind == TokenKind.Identifier &&
                                             target == part.initializer && emitted_namespace_scope(body, target) < 0;
                            if namespace_binding_needs_cache(source, body.expressions, part.binding_pattern, input.token) {
                                value = cache_namespace_binding(source, bindings, scratch, value, output);
                                identifier = true;
                            }
                            emit_namespace_binding(source, body, part.binding_pattern, parameter_name, member_indent,
                                                   value, identifier, bindings, scratch, output);
                            scratch.values.resize(saved);
                        } else {
                            emit_namespace_separator(bindings, output);
                            output.append(parameter_name);
                            output.push('.');
                            append_token(source, part.name, output);
                            output.append(" = ");
                            emit_expression(source, body, part.initializer, member_indent, output);
                        }
                    }
                    if part.ends_statement { break; }
                    variable += 1;
                    while variable < declaration.namespace_end && declarations[variable].binding_leaf { variable += 1; }
                    if variable >= declaration.namespace_end { break; }
                }
                if bindings.started { output.append(";\n"); }
                next = variable + 1;
            } else {
                if child.starts_statement { for _ in member_indent { output.append("    "); } }
                let registration = if child.resource != ResourceKind.None { environment } else { 0 };
                emit_declaration(source, child, body, output, member_indent, registration);
            }
        }
    }
    if environment > 0 {
        let error, result = reserve_resource_cleanup(source, body.resources, resource == ResourceKind.Async);
        emit_resource_scope_end(output, scope_indent, environment, error, result, true);
        output.push('\n');
    }
    if scratch.temps.len > bindings.temp_start {
        let temps = scratch.temps[bindings.temp_start..];
        let width = 4 * scope_indent + 4 + temps.len + 2;
        let end = output.len;
        for _ in width { output.push(' '); }
        var cursor = end;
        while cursor > start {
            cursor -= 1;
            output[cursor + width] = output[cursor];
        }
        let declaration = output[start..start + width];
        let prefix = 4 * scope_indent;
        for i in prefix { declaration[i] = ' '; }
        for byte, i in "var " { declaration[prefix + i] = byte; }
        for byte, i in temps { declaration[prefix + 4 + i] = byte; }
        declaration[width - 2] = ';';
        declaration[width - 1] = '\n';
    }
    scratch.temps.resize(bindings.temp_start);
    for _ in indent { output.append("    "); }
    emit_namespace_invocation(name, if declaration.exported && parent >= 0 { namespace_parameter(source, body, parent) } else { "" }, output);
}
