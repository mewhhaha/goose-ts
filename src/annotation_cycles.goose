fn collect_restricted_members(checker: Checker&, source: const u8[:], members: const Declaration[:],
                              instances_only: bool, names: Token[>..<]&) {
    for &member in members {
        if member.static_block || member.computed_key >= 0 || (instances_only && member.static_member) { continue; }
        if is_constructor(source, member) {
            for i in member.parameter_start..member.parameter_end {
                let parameter .= checker.parameters[i];
                if parameter.property_start < 0 { continue; }
                let access, _ = member_modifiers(source, parameter.property_start, parameter.name.start);
                if access != 0 { names.push(parameter.name); }
            }
            continue;
        }
        let access, _ = member_modifiers(source, member.statement_start, member.name.start);
        if access != 0 || source[member.name.start] == '#' { names.push(member.name); }
    }
}

// A mixin inherits the instance members of its constructor constraint, not
// private members contributed only by a particular argument at a call site.
fn constrained_instance_origin(checker: Checker&, source: const u8[:], owner: i64, parameter: i64) -> i64 {
    let nodes = checker.type_members;
    let function .= checker.declarations[owner];
    let input .= checker.parameters[parameter];
    if input.type_start + 1 != input.type_end { return -1; }
    let name = object_member_name(source, nodes[input.type_start].token);
    let generic = find_type_parameter(nodes, source, name, function.generic_start, function.generic_end);
    if generic < 0 { return -1; }
    let bound = parameter_constraint(checker, generic);
    if bound.start >= bound.end { return -1; }
    let head .= nodes[bound.start];
    if head.end != bound.end || head.base_end != bound.end { return -1; }
    var instance = Span { start: 0, end: 0 };
    if head.kind == TypeSyntaxKind.Generic && head.arguments == 1 {
        let target = type_view_target(checker, source, owner, object_member_name(source, head.token));
        if target < 0 { return -1; }
        let alias .= checker.declarations[target];
        if !alias.alias || alias.generic_count != 1 || alias.type_start >= alias.type_end { return -1; }
        let signature = construct_signature_at(checker, source, alias.type_start);
        let params = Span { start: alias.generic_start, end: alias.generic_end };
        if signature.marker < 0 || signature.returned.end != alias.type_end ||
           type_parameter_index(source, nodes, params, signature.returned) != 0 { return -1; }
        instance = Span { start: bound.start + 1, end: bound.end };
    } else {
        let signature = construct_signature_at(checker, source, bound.start);
        if signature.marker < 0 || signature.returned.end != bound.end { return -1; }
        instance = signature.returned;
    }
    let origin, _ = class_annotation_origin(checker, source, instance.start, instance.end);
    return origin;
}

fn check_exposed_class(checker: Checker&, source: const u8[:], path: const u8[:], index: i64, parent: i64) {
    let binding .= checker.declarations[index];
    if binding.namespace_owner >= 0 || binding.binding_leaf || binding.ambient || binding.anonymous { return; }
    let expressions = checker.expressions;
    var owner = index;
    if binding.class_member {
        if parent < 0 || (checker.is_module && !checker.declarations[parent].exported) ||
           binding.computed_key >= 0 || source[binding.name.start] == '#' { return; }
        let access, _ = member_modifiers(source, binding.statement_start, binding.name.start);
        if access == 1 { return; }
    } else if checker.is_module && !binding.exported { return; }
    if binding.class_declaration {
        if binding.initializer < 0 { return; }
        let base .= expressions[ungroup(expressions, binding.initializer)];
        if base.kind != ExpressionKind.Call || base.construct { return; }
        owner = result_function_target(checker, source, expressions, index, base.left);
        if owner < 0 { return; }
    } else if !binding.class_member && !binding.function_declaration && !module_variable_declaration(source, binding) {
        return;
    }
    let declaration .= checker.declarations[owner];
    if declaration.type_start < declaration.type_end { return; }
    var result = declaration.initializer;
    if declaration.function_declaration {
        if declaration.body < 0 { return; }
        result = sole_block_return(checker, declaration.body);
    }
    if result < 0 { return; }
    let value .= expressions[ungroup(expressions, result)];
    if value.kind == ExpressionKind.Arrow && value.type_start == value.type_end {
        result = sole_return_expression(checker, value);
        if result < 0 { return; }
    }
    let expression .= expressions[ungroup(expressions, result)];
    if expression.kind != ExpressionKind.Class { return; }
    let class .= checker.local_classes[expression.alternate];
    var names: Token[>..<] = [];
    collect_restricted_members(checker, source, local_class_members(checker, expression.alternate), false, names);
    if class.initializer >= 0 {
        let base .= expressions[ungroup(expressions, class.initializer)];
        if base.kind == ExpressionKind.Leaf && base.token.kind == TokenKind.Identifier {
            let parameter = find_parameter(checker, source, declaration, object_member_name(source, base.token));
            var origin = if parameter >= 0 { constrained_instance_origin(checker, source, owner, parameter) }
                         else { class_value_origin(checker, source, expressions, owner, class.initializer) };
            for _ in 24 {
                let local = origin - checker.declaration_base;
                if local < 0 || local >= checker.declarations.len || !checker.declarations[local].class_declaration { break; }
                let end = local + 1 + checker.declarations[local].class_member_count;
                collect_restricted_members(checker, source, checker.declarations[local + 1..end], parameter >= 0, names);
                origin = direct_class_base(checker, origin, false);
            }
        }
    }
    if names.len == 0 { return; }
    sort(names) { a, b => compare(object_member_name(source, a), object_member_name(source, b)) < 0 }
    seek_diagnostic(checker, source, binding.name.start);
    for name, i in names {
        let text = object_member_name(source, name);
        if i > 0 && text == object_member_name(source, names[i - 1]) { continue; }
        append_diagnostic_position(checker.diagnostics, path, checker.position);
        checker.diagnostics.text.append("TS4094: Property '");
        checker.diagnostics.text.append(text);
        checker.diagnostics.text.append("' of exported anonymous class type may not be private or protected.\n");
        checker.failed = true;
    }
}

fn class_instance_reference(checker: Checker&, source: const u8[:], name: const u8[:], start: i64, end: i64) -> bool {
    if start >= end { return false; }
    let head .= checker.type_members[start];
    if head.kind != TypeSyntaxKind.Name || head.keyof || head.end != end ||
       !spells(source, head.token, name) { return false; }
    for suffix in checker.type_members[start + 1..end] {
        if suffix.kind != TypeSyntaxKind.ArraySuffix { return false; }
    }
    return true;
}

fn cyclic_class_expression(checker: Checker&, source: const u8[:], owner: i64, index: i64, parent: i64) -> bool {
    let binding .= checker.declarations[owner];
    let class .= checker.local_classes[index];
    let members = local_class_members(checker, index);
    if binding.class_member {
        // An inferred field whose base is the enclosing class inherits the
        // field again. An explicit type or an override breaks this expansion.
        if parent < 0 || class.initializer < 0 || binding.computed_key >= 0 ||
           (checker.is_module && !checker.declarations[parent].exported) { return false; }
        let visibility, _ = member_modifiers(source, binding.statement_start, binding.name.start);
        if visibility == 1 || source[binding.name.start] == '#' ||
           class_value_origin(checker, source, checker.expressions, owner, class.initializer) != checker.declaration_base + parent {
            return false;
        }
        if !class.anonymous && spells(source, class.name, object_member_name(source, checker.declarations[parent].name)) {
            return false;
        }
        for &member in members {
            if member.static_member == binding.static_member &&
               spells(source, member.name, object_member_name(source, binding.name)) { return false; }
        }
        return true;
    }
    // The instance side of a class expression has no external name.
    if class.anonymous || class.generic_count != 0 { return false; }
    let name = object_member_name(source, class.name);
    for &member in members {
        if member.static_member || is_constructor(source, member) ||
           find_type_parameter(checker.type_members, source, name, member.generic_start, member.generic_end) >= 0 { continue; }
        if class_instance_reference(checker, source, name, member.type_start, member.type_end) { return true; }
        for at in member.parameter_start..member.parameter_end {
            let p .= checker.parameters[at];
            if class_instance_reference(checker, source, name, p.type_start, p.type_end) { return true; }
        }
    }
    return false;
}

// An anonymous returned object has no name to use when a method's
// inferred result refers back to the receiver during declaration emit.
fn cyclic_object_result(checker: Checker&, source: const u8[:], function: const Declaration&) -> bool {
    if !checker.no_implicit_this || function.body < 0 || function.class_member || function.namespace_owner >= 0 ||
       function.generator || function.async_function || function.type_start != function.type_end ||
       (checker.is_module && !function.exported) { return false; }
    let returned = sole_block_return(checker, function.body);
    if returned < 0 { return false; }
    let expressions = checker.expressions;
    let object .= expressions[ungroup(expressions, returned)];
    if object.kind != ExpressionKind.Object { return false; }
    var field = object.left;
    while field >= 0 {
        let property .= expressions[field];
        field = property.right;
        if property.left < 0 { continue; }
        let value .= expressions[property.left];
        if value.kind != ExpressionKind.ObjectMethod || value.alternate < 0 { continue; }
        let method .= checker.local_classes[value.alternate];
        if method.body < 0 || method.async_function || method.generator || method.type_start != method.type_end ||
           (method.parameter_start < method.parameter_end &&
            spells(source, checker.parameters[method.parameter_start].name, "this")) { continue; }
        let result = sole_block_return(checker, method.body);
        if result < 0 { continue; }
        let read .= expressions[ungroup(expressions, result)];
        if read.kind == ExpressionKind.Leaf && spells(source, read.token, "this") { return true; }
    }
    return false;
}

fn cyclic_declaration_initializer(checker: Checker&, source: const u8[:], owner: i64, parent: i64) -> bool {
    let declaration .= checker.declarations[owner];
    if declaration.function_declaration { return cyclic_object_result(checker, source, declaration); }
    if declaration.initializer < 0 || declaration.type_start != declaration.type_end ||
       declaration.binding_leaf || declaration.namespace_owner >= 0 ||
       (!declaration.class_member && ((checker.is_module && !declaration.exported) ||
                                       !module_variable_declaration(source, declaration))) { return false; }
    let expressions = checker.expressions;
    let root = ungroup(expressions, declaration.initializer);
    let outer .= expressions[root];
    if outer.kind == ExpressionKind.Class { return cyclic_class_expression(checker, source, owner, outer.alternate, parent); }
    // A function declaration can name its own type. Serializing an inferred
    // function expression instead expands the returned signature again.
    if declaration.class_member || outer.kind != ExpressionKind.Arrow { return false; }
    var next = root;
    for _ in 24 {
        let function .= expressions[next];
        if function.type_start != function.type_end || function.async_function || function.generator { return false; }
        let returned = sole_return_expression(checker, function);
        if returned < 0 { return false; }
        next = ungroup(expressions, returned);
        let result .= expressions[next];
        if result.kind == ExpressionKind.Arrow {
            if function.right >= 0 || result.alternate >= 0 { return false; }
            continue;
        }
        if result.kind != ExpressionKind.Leaf || result.token.kind != TokenKind.Identifier { return false; }
        let name = object_member_name(source, result.token);
        var param = function.right;
        while param >= 0 {
            let argument .= expressions[param];
            if argument.binding >= 0 || spells(source, argument.token, name) { return false; }
            param = argument.right;
        }
        return spells(source, declaration.name, name) ||
               (outer.alternate >= 0 && spells(source, expressions[outer.alternate].token, name));
    }
    return false;
}

fn report_declaration_cycle(checker: Checker&, source: const u8[:], path: const u8[:], token: Token) {
    seek_diagnostic(checker, source, token.start);
    append_diagnostic_position(checker.diagnostics, path, checker.position);
    checker.diagnostics.text.append("TS5088: The inferred type of '");
    checker.diagnostics.text.append(object_member_name(source, token));
    checker.diagnostics.text.append("' references a type with a cyclic structure which cannot be trivially serialized. A type annotation is necessary.\n");
    checker.failed = true;
}

fn circular_annotation(checker: Checker&, source: const u8[:], path: const u8[:], token: Token) {
    seek_diagnostic(checker, source, token.start);
    append_diagnostic_position(checker.diagnostics, path, checker.position);
    checker.diagnostics.text.append("TS2502: '");
    checker.diagnostics.text.append(object_member_name(source, token));
    checker.diagnostics.text.append("' is referenced directly or indirectly in its own type annotation.\n");
    checker.failed = true;
}

fn circular_return_annotation(checker: Checker&, source: const u8[:], path: const u8[:], result: i64) {
    seek_diagnostic(checker, source, checker.type_members[result].token.start);
    append_diagnostic_position(checker.diagnostics, path, checker.position);
    checker.diagnostics.text.append("TS2577: Return type annotation circularly references itself.\n");
    checker.failed = true;
}

// Indexing through an outer array or tuple only demands the selected
// element. A further access into the tuple being built demands its arguments.
fn reaches_tuple_arguments(source: const u8[:], nodes: const TypeSyntax[:], first: i64,
                           tuple: i64, reference: i64) -> bool {
    var container = first;
    var key = nodes[reference].base_end;
    let end = nodes[reference].end;
    while container <= tuple {
        let head .= nodes[container];
        var suffix = head.base_end;
        while suffix < head.end {
            if nodes[suffix].kind != TypeSyntaxKind.ArraySuffix || key >= end ||
               nodes[key].kind != TypeSyntaxKind.IndexSuffix || nodes[key].end != key + 2 { return false; }
            let token = nodes[key + 1].token;
            if !spells(source, token, "number") && tuple_index_position(source, token) < 0 { return false; }
            key = nodes[key].end;
            suffix = nodes[suffix].end;
        }
        if key >= end || nodes[key].kind != TypeSyntaxKind.IndexSuffix { return false; }
        if container == tuple { return true; }
        if head.kind != TypeSyntaxKind.Tuple || nodes[key].end != key + 2 { return false; }
        var element = container + 1;
        var position = 0;
        while element < head.base_end && nodes[element].end <= tuple {
            if nodes[element].rest { return false; }
            element = nodes[element].end;
            position += 1;
        }
        if element >= head.base_end || nodes[element].rest || element + 1 > tuple { return false; }
        let token = nodes[key + 1].token;
        if !spells(source, token, "number") && tuple_index_position(source, token) != position { return false; }
        container = element + 1;
        key = nodes[key].end;
    }
    return false;
}

// An indexed mapped type forces its property type. A function return or
// object field defers that evaluation and can safely refer to the alias.
fn mapped_cycle_value(checker: Checker&, source: const u8[:], alias: const Declaration&, parameters: Span,
                      start: i64, end: i64, other: i64) -> const u8[:] {
    let nodes = checker.type_members;
    var at = start;
    var display = "any";
    if nodes[at].kind == TypeSyntaxKind.Generic && nodes[at].arguments == 1 && nodes[at].base_end == end &&
       nodes[at].end == end && !nodes[at].keyof {
        let name = object_member_name(source, nodes[at].token);
        if !standard_type(checker.libraries, name) || contains(checker.aliases, name) || contains(checker.imports, name) {
            return "";
        }
        if name == "Array" { display = "any[]"; }
        else if name == "ReadonlyArray" { display = "readonly any[]"; }
        else if name == "Promise" { display = "Promise<any>"; }
        else { return ""; }
        at += 1;
    }
    let call .= nodes[at];
    if call.kind != TypeSyntaxKind.Generic || call.arguments != 2 || call.keyof || call.base_end != at + 3 ||
       !spells(source, call.token, object_member_name(source, alias.name)) { return ""; }
    for i in 2 {
        if type_parameter_index(source, nodes, parameters, Span { start: at + 1 + i, end: at + 2 + i }) != i { return ""; }
    }
    if call.base_end == end { return display; }
    if at != start || call.base_end + 1 != end { return ""; }
    if nodes[end - 1].kind == TypeSyntaxKind.ArraySuffix { return "any[]"; }
    if type_parameter_index(source, nodes, parameters, Span { start: end - 1, end: end }) == other { return "any"; }
    return "";
}

fn check_mapped_property_cycle(checker: Checker&, source: const u8[:], path: const u8[:],
                               alias: const Declaration&, usage: i64) {
    let nodes = checker.type_members;
    let first = alias.type_start;
    if first < 0 || first + 9 > alias.type_end || usage + 2 >= nodes.len { return; }
    let mapped = if nodes[first].kind == TypeSyntaxKind.Mapped { first } else { first + 1 };
    let map .= nodes[mapped];
    let end = map.base_end;
    if map.kind != TypeSyntaxKind.Mapped || map.keyof || map.intersection || end < mapped + 6 ||
       map.end != end + 2 || nodes[end].kind != TypeSyntaxKind.IndexSuffix ||
       nodes[mapped + 1].kind != TypeSyntaxKind.MappedKey || !scan_spells(source, nodes[mapped + 2].token.end, "]") { return; }
    let parameters = Span { start: alias.generic_start, end: alias.generic_end };
    let key = type_parameter_index(source, nodes, parameters, Span { start: mapped + 2, end: mapped + 3 });
    if key < 0 || type_parameter_index(source, nodes, parameters, Span { start: end + 1, end: map.end }) != key { return; }
    let value = if mapped == first { map.end } else { first };
    if alias.type_end != map.end + (if mapped == first { 1 } else { 0 }) || nodes[value].intersection ||
       type_parameter_index(source, nodes, parameters, Span { start: value, end: value + 1 }) != 1 - key { return; }
    let split = nodes[usage + 1].argument_end;
    let limit = nodes[usage].base_end;
    if split <= usage + 1 || split >= limit || limit > nodes.len { return; }
    let keys = if key == 0 { Span { start: usage + 1, end: split } } else { Span { start: split, end: limit } };
    let item = if key == 0 { split } else { usage + 1 };
    if nodes[item].kind != TypeSyntaxKind.Name || nodes[item].keyof || nodes[item].argument_end != item + 1 ||
       !keyword_type(source, nodes[item].token) { return; }
    var literals: Token[>..<] = [];
    for index in keys.start..keys.end {
        let part .= nodes[index];
        if part.kind != TypeSyntaxKind.Name || part.keyof || part.intersection || part.end != index + 1 ||
           part.token.kind != TokenKind.String { return; }
        literals.push(part.token);
    }
    let marker .= nodes[mapped + 1];
    let member = mapped_cycle_value(checker, source, alias, parameters, mapped + 3, end, 1 - key);
    // Passing the mapped parameter back specializes the cycle to one
    // key at a time, even when the caller supplied a union.
    let call = mapped + 3;
    let other = call + 2 - key;
    let projected = member.len == 0 && end == call + 3 && nodes[call].kind == TypeSyntaxKind.Generic &&
        nodes[call].arguments == 2 && !nodes[call].keyof && nodes[call].base_end == end &&
        spells(source, nodes[call].token, object_member_name(source, alias.name)) &&
        type_parameter_index(source, nodes, parameters, Span { start: other, end: other + 1 }) == 1 - key &&
        nodes[call + 1 + key].kind == TypeSyntaxKind.Name && !nodes[call + 1 + key].keyof &&
        spells(source, nodes[call + 1 + key].token, object_member_name(source, marker.token));
    if member.len == 0 && !projected { return; }
    let modifier = scan(source, map.token.end);
    let readonly = spells(source, modifier, "readonly");
    if !readonly && !spells(source, modifier, "[") { return; }
    var labels = Diagnostics {};
    if !append_sorted_string_literals(source, literals, labels) { return; }
    if !first_circular_instantiation(checker, source, usage, 2615) { return; }
    seek_diagnostic(checker, source, nodes[usage].token.start);
    let message = checker.diagnostics;
    for i in literals.len {
        let name = object_member_name(source, literals[i]);
        if i > 0 && name == object_member_name(source, literals[i - 1]) { continue; }
        append_diagnostic_position(message, path, checker.position);
        message.text.append("TS2615: Type of property '");
        let token = scan(name, 0);
        let quote = !(token.kind == TokenKind.Identifier && token.start == 0 && token.end == name.len) &&
                    !numeric_index_name(name);
        if quote { message.text.push('"'); }
        message.text.append(name);
        if quote { message.text.push('"'); }
        message.text.append("' circularly references itself in mapped type '");
        message.text.append(if readonly { "{ readonly [" } else { "{ [" });
        append_token(source, marker.token, message.text);
        message.text.append(" in ");
        if projected {
            message.text.push('"');
            message.text.append(name);
            message.text.push('"');
        } else { message.text.append(labels.text); }
        message.text.append(if marker.optional { "]?: " } else { "]: " });
        if projected {
            append_token(source, alias.name, message.text);
            message.text.push('<');
            append_token(source, if key == 0 { marker.token } else { nodes[item].token }, message.text);
            message.text.append(", ");
            append_token(source, if key == 1 { marker.token } else { nodes[item].token }, message.text);
            message.text.push('>');
        } else { message.text.append(member); }
        message.text.append("; }'.\n");
    }
    checker.failed = true;
}

fn check_alias_argument_cycle(checker: Checker&, source: const u8[:], path: const u8[:], name: Token, first: i64, last: i64) {
    if first >= last || checker.javascript { return; }
    let nodes = checker.type_members;
    let head .= nodes[first];
    if head.end != last || head.keyof { return; }
    let alias = source[name.start..name.end];
    if head.kind == TypeSyntaxKind.Tuple {
        for tuple in first..head.base_end {
            if nodes[tuple].kind != TypeSyntaxKind.Tuple { continue; }
            var element = tuple + 1;
            while element < nodes[tuple].base_end {
                let argument = element + 1;
                if argument < nodes[element].end && nodes[argument].kind == TypeSyntaxKind.Name &&
                   nodes[argument].end == nodes[element].end && nodes[argument].base_end < nodes[argument].end &&
                   !nodes[argument].keyof && spells(source, nodes[argument].token, alias) &&
                   reaches_tuple_arguments(source, nodes, first, tuple, argument) {
                    seek_diagnostic(checker, source, nodes[tuple].token.start);
                    append_diagnostic_position(checker.diagnostics, path, checker.position);
                    checker.diagnostics.text.append("TS4110: Tuple type arguments circularly reference themselves.\n");
                    checker.failed = true;
                    break;
                }
                element = nodes[element].end;
            }
        }
        return;
    }
    if head.kind != TypeSyntaxKind.Generic || head.base_end != last { return; }
    let target = source[head.token.start..head.token.end];
    let local = local_type_alias(checker, target, head.token.start);
    var parameter = -1;
    var limit = -1;
    if local >= 0 {
        let declaration = checker.local_type_aliases[local];
        if declaration.type_start >= declaration.type_end ||
           !spells(source, nodes[declaration.type_start].token, "interface") { return; }
        parameter = declaration.generic_start;
        limit = declaration.type_start;
    } else {
        let index = type_view_target(checker, source, annotation_scope(checker, head.token), target);
        if index < 0 { return; }
        let declaration .= checker.declarations[index];
        if !declaration.interface_type && !declaration.class_declaration { return; }
        parameter = declaration.generic_start;
        limit = declaration.generic_end;
    }
    var argument = first + 1;
    while argument < last && parameter >= 0 && parameter < limit {
        let part .= nodes[argument];
        if part.argument_end <= argument || part.argument_end > last { return; }
        let alias_reference = part.kind == TypeSyntaxKind.Name && !part.keyof && spells(source, part.token, alias);
        var circular = alias_reference && part.base_end < part.end && nodes[part.base_end].kind == TypeSyntaxKind.IndexSuffix;
        // A bound forces the conditional argument to be resolved. Structural
        // comparisons need the instance members even with identical branches.
        if nodes[parameter].base_end > parameter + 1 && part.end == part.base_end && part.end + 1 < part.argument_end &&
           nodes[part.end].kind == TypeSyntaxKind.Conditional {
            let other .= nodes[part.end + 1];
            if other.end == nodes[part.end].base_end && !other.keyof && other.end == other.base_end {
                circular = (alias_reference && other.kind == TypeSyntaxKind.Object) ||
                    (other.kind == TypeSyntaxKind.Name && spells(source, other.token, alias) &&
                     (part.kind == TypeSyntaxKind.Object || primitive_type(source, part.token) == TYPE_NUMBER));
            }
        }
        if circular {
            seek_diagnostic(checker, source, head.token.start);
            append_diagnostic_position(checker.diagnostics, path, checker.position);
            checker.diagnostics.text.append("TS4109: Type arguments for '");
            checker.diagnostics.text.append(target);
            checker.diagnostics.text.append("' circularly reference themselves.\n");
            checker.failed = true;
            return;
        }
        parameter = nodes[parameter].end;
        argument = part.argument_end;
    }
}

// Applying a callable default to a conditional with inferred parameters
// requires its signature's return annotation. A recursive application that
// omits the same default asks for that annotation again.
fn check_conditional_return_cycle(checker: Checker&, source: const u8[:], path: const u8[:], alias: const Declaration&) {
    if alias.interface_type || alias.generic_count < 2 || alias.namespace_owner >= 0 ||
       alias.type_start + 2 >= alias.type_end || checker.javascript { return; }
    let nodes = checker.type_members;
    let subject .= nodes[alias.type_start];
    let condition .= nodes[alias.type_start + 1];
    if subject.kind != TypeSyntaxKind.Name || subject.keyof || subject.end != alias.type_start + 1 ||
       condition.kind != TypeSyntaxKind.Conditional || condition.end != alias.type_end ||
       nodes[alias.type_start + 2].kind != TypeSyntaxKind.Function { return; }
    var last = alias.generic_start;
    while last < alias.generic_end && nodes[last].end < alias.generic_end { last = nodes[last].end; }
    if last >= alias.generic_end { return; }
    let parameter .= nodes[last];
    if parameter.base_end >= parameter.end || !spells(source, subject.token, source[parameter.token.start..parameter.token.end]) ||
       nodes[parameter.base_end].kind != TypeSyntaxKind.Function { return; }
    let pattern = callable_annotation(checker, source, alias.type_start + 2, condition.base_end);
    if pattern.parameters.start >= pattern.parameters.end || pattern.returns.start >= pattern.returns.end { return; }
    var at = pattern.parameters.start;
    while at < pattern.parameters.end {
        if at + 1 >= nodes[at].end || nodes[at + 1].kind != TypeSyntaxKind.Infer { return; }
        at = nodes[at].end;
    }
    at = pattern.returns.start;
    while at < pattern.returns.end {
        let part .= nodes[at];
        if part.kind == TypeSyntaxKind.Object || part.kind == TypeSyntaxKind.Mapped ||
           part.kind == TypeSyntaxKind.Function || part.kind == TypeSyntaxKind.GenericFunction ||
           part.kind == TypeSyntaxKind.Conditional {
            at = max(at + 1, part.end);
            continue;
        }
        if part.kind == TypeSyntaxKind.Generic && part.arguments == alias.generic_count - 1 &&
           spells(source, part.token, source[alias.name.start..alias.name.end]) {
            circular_return_annotation(checker, source, path, pattern.returns.start);
            return;
        }
        at += 1;
    }
}

// Resolving a variable's type needs its union constituents and array or
// tuple elements immediately. Object properties and function results can
// defer the reference until after the type query has resolved.
recursive fn query_needs_alias(checker: Checker&, source: const u8[:], name: const u8[:],
                               first: i64, last: i64, remaining: i64) -> bool {
    if remaining == 0 { return false; }
    let nodes = checker.type_members;
    var at = first;
    while at < last {
        let part .= nodes[at];
        if part.end <= at || part.end > last || part.base_end > part.end || part.keyof { return false; }
        if part.kind == TypeSyntaxKind.Name && spells(source, part.token, name) { return true; }
        if part.kind == TypeSyntaxKind.Group || (part.kind == TypeSyntaxKind.Generic && part.arguments == 1 &&
           (spells(source, part.token, "Array") || spells(source, part.token, "ReadonlyArray")) &&
           unshadowed_standard_type(checker, source, part.token)) {
            if query_needs_alias(checker, source, name, at + 1, part.base_end, remaining - 1) { return true; }
        } else if part.kind == TypeSyntaxKind.Tuple {
            var item = at + 1;
            while item < part.base_end {
                let element .= nodes[item];
                if element.kind != TypeSyntaxKind.TupleElement || element.end <= item || element.end > part.base_end { return false; }
                if query_needs_alias(checker, source, name, item + 1, element.end, remaining - 1) { return true; }
                item = element.end;
            }
        }
        at = part.end;
    }
    return false;
}

// Resolve a direct alias-to-value cycle in either declaration order. A query
// on a function alone can defer its return type. ReturnType or a call needs
// that type while the alias is still being resolved.
fn check_alias_query_cycle(checker: Checker&, source: const u8[:], path: const u8[:], alias: const Declaration&) -> bool {
    if alias.interface_type || alias.generic_count != 0 || alias.namespace_owner >= 0 ||
       alias.type_start >= alias.type_end || checker.javascript { return false; }
    let nodes = checker.type_members;
    var at = alias.type_start;
    while at < alias.type_end && nodes[at].kind == TypeSyntaxKind.Group &&
          nodes[at].end == alias.type_end && nodes[at].base_end == alias.type_end { at += 1; }
    if at == alias.type_end { return false; }
    let head .= nodes[at];
    if head.keyof || head.end != head.base_end { return false; }
    let utility = head.kind == TypeSyntaxKind.Generic;
    if utility {
        if head.base_end != at + 2 || !spells(source, head.token, "ReturnType") ||
           !unshadowed_standard_type(checker, source, head.token) { return false; }
        at += 1;
    }
    let query .= nodes[at];
    if query.kind != TypeSyntaxKind.Query || query.keyof || query.end != at + 1 { return false; }
    let binding = get(checker.symbols, source[query.token.start..query.token.end]);
    if binding == null { return false; }
    let value .= checker.declarations[binding];
    if value.namespace_owner >= 0 || value.class_member || value.binding_pattern >= 0 { return false; }
    var target: i64 = binding;
    let variable = module_variable_declaration(source, value);
    if variable && value.type_start == value.type_end {
        if value.initializer < 0 { return false; }
        let call .= checker.expressions[ungroup(checker.expressions, value.initializer)];
        if call.kind != ExpressionKind.Call || call.construct || call.optional { return false; }
        let callee .= checker.expressions[ungroup(checker.expressions, call.left)];
        if callee.kind != ExpressionKind.Leaf { return false; }
        let function = get(checker.symbols, source[callee.token.start..callee.token.end]);
        if function == null { return false; }
        target = function;
    } else if variable == utility { return false; }
    let declaration .= checker.declarations[target];
    let start = declaration.type_start;
    let name = source[alias.name.start..alias.name.end];
    if !declaration.function_declaration {
        if !variable || target != binding || !query_needs_alias(checker, source, name, start, declaration.type_end, 24) { return false; }
        circular_annotation(checker, source, path, value.name);
        return true;
    }
    if declaration.type_end != start + 1 || nodes[start].kind != TypeSyntaxKind.Name || nodes[start].keyof ||
       !spells(source, nodes[start].token, name) { return false; }
    if declaration.namespace_owner >= 0 || declaration.class_member || checker.values[target].first_overload >= 0 ||
       type_parameter_index(source, nodes, Span { start: declaration.generic_start, end: declaration.generic_end },
                            Span { start: start, end: declaration.type_end }) >= 0 { return false; }
    circular_return_annotation(checker, source, path, start);
    if variable && checker.no_implicit_any && !checker.values[binding].circular {
        seek_diagnostic(checker, source, value.name.start);
        report_circular_value(checker.diagnostics, path, checker.position, source[value.name.start..value.name.end], false);
    }
    return true;
}

// The checker can defer object members and function signatures while it
// resolves an enclosing type. A value query needs the referenced type now.
fn next_annotation_query(members: const TypeSyntax[:], first: i64, end: i64) -> i64 {
    var at = first;
    while at < end {
        let item .= members[at];
        if item.kind == TypeSyntaxKind.Query { return at; }
        if item.kind == TypeSyntaxKind.Object || item.kind == TypeSyntaxKind.Function ||
           item.kind == TypeSyntaxKind.GenericFunction || item.kind == TypeSyntaxKind.Mapped {
            at = max(at + 1, item.base_end);
        } else { at += 1; }
    }
    return -1;
}

fn query_dependency(checker: Checker&, source: const u8[:], owner: i64, local: i64, name: const u8[:]) -> Span {
    let empty = Span { start: 0, end: 0 };
    if owner == -2 { return empty; }
    if owner < 0 {
        let index = get(checker.symbols, name);
        if index == null { return empty; }
        let value .= checker.declarations[index];
        if value.namespace_owner >= 0 || !module_variable_declaration(source, value) { return empty; }
        return Span { start: value.type_start, end: value.type_end };
    }
    let function .= checker.declarations[owner];
    if local < 0 {
        let index = find_parameter(checker, source, function, name);
        if index < 0 { return empty; }
        let parameter .= checker.parameters[index];
        return Span { start: parameter.type_start, end: parameter.type_end };
    }
    if function.local_start < 0 { return empty; }
    for index in function.local_start..function.local_end {
        let item .= checker.locals[index];
        if checker.local_states[index].scope == checker.local_states[local].scope && spells(source, item.name, name) {
            return Span { start: item.type_start, end: item.type_end };
        }
    }
    return empty;
}

// Test reachability back to the original declaration. A variable that only
// depends on an unrelated cycle does not receive its own diagnostic.
fn has_query_cycle(checker: Checker&, source: const u8[:], token: Token, first: i64, end: i64,
                   owner: i64 = -1, local: i64 = -1) -> bool {
    if first < 0 || first >= end { return false; }
    let members = checker.type_members;
    var at = next_annotation_query(members, first, end);
    if at < 0 { return false; }
    var pending: Span[>..<] = [];
    var cursor = 0;
    var limit = end;
    loop {
        while at >= 0 {
            let key = members[at].token;
            let name = source[key.start..key.end];
            if spells(source, token, name) { return true; }
            let dependency = query_dependency(checker, source, owner, local, name);
            if dependency.start < dependency.end {
                var seen = false;
                for item in pending {
                    if item.start == dependency.start { seen = true; break; }
                }
                if !seen { pending.push(dependency); }
            }
            at = next_annotation_query(members, at + 1, limit);
        }
        if cursor == pending.len { break; }
        limit = pending[cursor].end;
        at = next_annotation_query(members, pending[cursor].start, limit);
        cursor += 1;
    }
    return false;
}

fn check_query_cycle(checker: Checker&, source: const u8[:], path: const u8[:], token: Token, first: i64, end: i64,
                     owner: i64 = -1, local: i64 = -1) {
    if has_query_cycle(checker, source, token, first, end, owner, local) {
        circular_annotation(checker, source, path, token);
    }
}

// Both a property query and an indexed access may depend on the very
// property whose annotation is being resolved.
fn annotation_property_key(source: const u8[:], members: const TypeSyntax[:], span: Span,
                           container: Token, instance: bool, static: bool, value: bool) -> const u8[:] {
    if span.start < 0 || span.start + 1 >= span.end { return ""; }
    let head .= members[span.start];
    let same = spells(source, head.token, source[container.start..container.end]);
    if head.kind == TypeSyntaxKind.Query {
        if !((instance && spells(source, head.token, "this")) || ((static || value) && same)) { return ""; }
        let property .= members[span.start + 1];
        if property.kind == TypeSyntaxKind.QueryProperty { return object_member_name(source, property.token); }
    } else if (head.kind != TypeSyntaxKind.Name && head.kind != TypeSyntaxKind.Generic) ||
              !same || static || value { return ""; }
    let suffix = head.base_end;
    if suffix > span.start && suffix + 1 < span.end && members[suffix].kind == TypeSyntaxKind.IndexSuffix &&
       members[suffix].end == suffix + 2 && members[suffix + 1].token.kind == TokenKind.String {
        return object_member_name(source, members[suffix + 1].token);
    }
    return "";
}

fn own_instance_key(checker: Checker&, source: const u8[:], owner: i64, name: const u8[:]) -> i64 {
    let first = owner + 1;
    for index in first..first + checker.declarations[owner].class_member_count {
        let member .= checker.declarations[index];
        if !member.static_member && !member.static_block && member.computed_key < 0 &&
           object_member_name(source, member.name) == name { return index; }
    }
    return -1;
}

// TypeScript 7.1 can resolve an indexed access from the derived class's
// own members before finishing its bases. A keyof lookup needs all bases.
fn needs_inherited_keys(checker: Checker&, source: const u8[:], owner: i64, parameter: Token, key: Span) -> bool {
    let nodes = checker.type_members;
    let item .= nodes[key.start];
    if item.end != key.end { return false; }
    if item.token.kind == TokenKind.String {
        return !checker.typescript || own_instance_key(checker, source, owner, object_member_name(source, item.token)) < 0;
    }
    if item.kind != TypeSyntaxKind.Name || !spells(source, item.token, source[parameter.start..parameter.end]) { return false; }
    if item.keyof { return item.base_end == item.end; }
    let property = annotation_property_key(source, nodes, key, parameter, true, false, false);
    if property.len == 0 { return false; }
    if !checker.typescript { return true; }
    let field = own_instance_key(checker, source, owner, property);
    if field < 0 { return true; }
    let member .= checker.declarations[field];
    var at = member.type_start;
    while at < member.type_end {
        let token = nodes[at].token;
        if token.kind != TokenKind.String { return false; }
        if own_instance_key(checker, source, owner, object_member_name(source, token)) < 0 { return true; }
        at = nodes[at].end;
    }
    return false;
}

// Instantiating a base can require the derived interface's own members.
// Follow a direct argument alias, but leave references nested in an
// object or array deferred until that member is actually requested.
fn check_interface_argument_cycle(checker: Checker&, source: const u8[:], path: const u8[:],
                                  owner: i64, base: i64, reference: Span) -> bool {
    let derived .= checker.declarations[owner];
    let parent .= checker.declarations[base];
    let nodes = checker.type_members;
    if parent.generic_count != 1 || !parent.alias || derived.generic_count != 0 ||
       reference.end != reference.start + 2 || nodes[reference.start].kind != TypeSyntaxKind.Generic { return false; }
    let argument = Span { start: reference.start + 1, end: reference.end };
    if !signature_atom(checker, argument) { return false; }
    let origin = local_record_declaration(checker, source, argument, owner);
    if origin < 0 { return false; }
    if origin != owner {
        let alias .= checker.declarations[origin];
        let first = alias.type_start;
        if !alias.alias || alias.interface_type || alias.generic_count != 0 || first >= alias.type_end ||
           nodes[first].kind != TypeSyntaxKind.Name || nodes[first].end != alias.type_end ||
           local_record_declaration(checker, source, Span { start: first, end: first + 1 }, origin) != owner { return false; }
        let indexed = first + 3 == alias.type_end && nodes[first + 1].kind == TypeSyntaxKind.IndexSuffix &&
                        nodes[first + 2].kind == TypeSyntaxKind.Name;
        if indexed || (nodes[first].keyof && first + 1 == alias.type_end) {
            report_recursive_base(checker, source, path, derived);
            if !checker.alias_states[origin].circular {
                seek_diagnostic(checker, source, alias.name.start);
                report_circular_alias(checker.diagnostics, path, checker.position, object_member_name(source, alias.name));
            }
            if indexed && !parent.interface_type && nodes[first + 2].token.kind == TokenKind.String {
                // A circular base contributes no inherited properties.
                let key = nodes[first + 2].token;
                let shape = declaration_type_shape(nodes, derived);
                let own = Span { start: reference.end, end: shape.end };
                let name = object_member_name(source, key);
                if shape.start == reference.start && interface_heritage_end(nodes, shape.start, shape.end) == reference.end &&
                   keyof_fields_presence(checker, source, own, name) == PropertyPresence.Missing {
                    seek_diagnostic(checker, source, key.start);
                    report_missing_property(checker.diagnostics, path, checker.position, name, object_member_name(source, derived.name));
                }
            }
            return true;
        }
        if first + 1 != alias.type_end { return false; }
    }
    // Passing the interface itself is legal unless a top-level mapped
    // constituent must enumerate its keys to form the base.
    if parent.interface_type { return false; }
    var i = parent.type_start;
    while i < parent.type_end {
        let part .= nodes[i];
        if part.end <= i || (i != parent.type_start && !part.intersection) { return false; }
        if part.kind == TypeSyntaxKind.Mapped && part.base_end == part.end && i + 3 < part.end &&
           nodes[i + 1].kind == TypeSyntaxKind.MappedKey && nodes[i + 2].kind == TypeSyntaxKind.Name &&
           nodes[i + 2].keyof && nodes[i + 2].end == i + 3 &&
           spells(source, nodes[i + 2].token, object_member_name(source, nodes[parent.generic_start].token)) {
            let key = nodes[i + 1].token;
            let separator = scan(source, key.end);
            let bound = scan(source, separator.end);
            seek_diagnostic(checker, source, bound.start);
            report_grammar_issue(checker.diagnostics, path, checker.position, source,
                GrammarIssue { start: bound.start, code: 2313, first_name: key.start });
            report_recursive_base(checker, source, path, derived);
            return true;
        }
        i = part.end;
    }
    return false;
}

// Instantiating C<[...T, X]> inside C<T> recursively substitutes the
// enclosing T into an inline homomorphic rest parameter. A named mapping
// has its own parameter binding and does not create that dependency.
fn check_mapped_rest_instantiation(checker: Checker&, source: const u8[:], path: const u8[:],
                                   owner: i64, call: const Expression&) {
    let nodes = checker.type_members;
    let start = call.type_start;
    if start + 3 > call.type_end || nodes[start].kind != TypeSyntaxKind.Tuple ||
       nodes[start].base_end != call.type_end || nodes[start].keyof { return; }
    let class = implicit_this_class(checker, source, owner);
    if class < 0 || checker.declarations[class].generic_count != 1 ||
       class_value_origin(checker, source, checker.expressions, owner, call.left) != checker.declaration_base + class { return; }
    let enclosing = Span { start: checker.declarations[class].generic_start, end: checker.declarations[class].generic_end };
    var i = start + 1;
    while i < call.type_end {
        let part .= nodes[i];
        if part.kind != TypeSyntaxKind.TupleElement || part.end <= i { return; }
        if part.rest && type_parameter_index(source, nodes, enclosing, Span { start: i + 1, end: part.end }) == 0 {
            let binding = index_type_parameter(checker, source, i + 1, part.end);
            if binding < 0 || binding == enclosing.start { break; }
        }
        i = part.end;
    }
    if i >= call.type_end { return; }
    let ctor, _, _ = local_constructor(checker, source, checker.declarations, checker.expressions, class);
    if ctor <= class || ctor > class + checker.declarations[class].class_member_count { return; }
    let signature .= checker.declarations[ctor];
    if !signature.rest_parameter || signature.parameter_end != signature.parameter_start + 1 { return; }
    let rest .= checker.parameters[signature.parameter_start];
    let first = rest.type_start;
    if first + 3 >= rest.type_end { return; }
    let map .= nodes[first];
    let keys .= nodes[first + 2];
    if map.kind != TypeSyntaxKind.Mapped || map.base_end != rest.type_end || map.keyof ||
       nodes[first + 1].kind != TypeSyntaxKind.MappedKey || keys.kind != TypeSyntaxKind.Name || !keys.keyof ||
       keys.end != first + 3 || !spells(source, keys.token, object_member_name(source, nodes[enclosing.start].token)) { return; }
    let close = scan(source, keys.token.end);
    if !spells(source, close, "]") { return; }
    report_instantiation_depth(checker, source, path, call.token.start);
}

// A field of type R<K>[K] forces its own instantiation only if the
// selected key is in the actual argument. Other fields remain usable.
fn check_recursive_index_read(checker: Checker&, source: const u8[:], path: const u8[:],
                              receiver: Span, key: Token, offset: i64) {
    let nodes = checker.type_members;
    let head .= nodes[receiver.start];
    if head.kind != TypeSyntaxKind.Generic || head.keyof || head.arguments != 1 ||
       head.end != receiver.end || head.base_end != receiver.end { return; }
    let name = object_member_name(source, key);
    var selected = false;
    for i in receiver.start + 1..receiver.end {
        let part .= nodes[i];
        if part.kind != TypeSyntaxKind.Name || part.keyof || part.intersection || part.end != i + 1 ||
           part.token.kind != TokenKind.String { return; }
        if object_member_name(source, part.token) == name { selected = true; }
    }
    if !selected { return; }
    let origin = local_record_declaration(checker, source, receiver, checker.type_owner);
    if origin < 0 { return; }
    let alias .= checker.declarations[origin];
    if alias.generic_count != 1 || (!alias.alias && !alias.interface_type) { return; }
    let shape = declaration_type_shape(nodes, alias);
    var i = shape.start;
    if !alias.interface_type {
        if i >= shape.end || nodes[i].kind != TypeSyntaxKind.Object || nodes[i].base_end != shape.end { return; }
        i += 1;
    }
    while i < shape.end {
        let field .= nodes[i];
        i = field.end;
        if field.kind != TypeSyntaxKind.ObjectProperty || object_member_name(source, field.token) != name { continue; }
        let first = field.base_end;
        if first + 4 != field.end || field.object_accessor != 0 { return; }
        let value .= nodes[first];
        if value.kind != TypeSyntaxKind.Generic || value.arguments != 1 || value.keyof ||
           value.base_end != first + 2 || value.end != field.end || nodes[first + 2].kind != TypeSyntaxKind.IndexSuffix ||
           !spells(source, value.token, object_member_name(source, alias.name)) { return; }
        let parameters = Span { start: alias.generic_start, end: alias.generic_end };
        if type_parameter_index(source, nodes, parameters, Span { start: first + 1, end: first + 2 }) == 0 &&
           type_parameter_index(source, nodes, parameters, Span { start: first + 3, end: field.end }) == 0 &&
           first_circular_instantiation(checker, source, receiver.start, 2589) {
            report_instantiation_depth(checker, source, path, offset);
        }
        return;
    }
}

// A circular instantiation is diagnosed at the first use of its argument
// list. Uses with invalid arguments still get their own constraint errors.
fn first_circular_instantiation(checker: Checker&, source: const u8[:], usage: i64, code: i64) -> bool {
    let nodes = checker.type_members;
    let site = InferenceDiagnostic { code: code, slot: usage };
    if contains(checker.reported_inferences, site) { return false; }
    let size = nodes[usage].base_end - usage;
    if checker.reported_inferences.count > 0 {
        for prior in 0..nodes.len {
            if nodes[prior].kind != TypeSyntaxKind.Generic || nodes[prior].base_end - prior != size ||
               !spells(source, nodes[prior].token, object_member_name(source, nodes[usage].token)) ||
               !contains(checker.reported_inferences, InferenceDiagnostic { code: code, slot: prior }) { continue; }
            var same = true;
            for i in 1..size {
                let a .= nodes[prior + i];
                let b .= nodes[usage + i];
                if a.kind != b.kind || !discriminant_literal_equal(source, a.token, b.token) { same = false; break; }
            }
            if same { return false; }
        }
    }
    insert(checker.reported_inferences, site, true);
    return true;
}

// Selecting a required field whose type immediately reinstantiates the
// same alias with the same key cannot terminate, even if its payload grows.
fn check_indexed_alias_cycle(checker: Checker&, source: const u8[:], path: const u8[:],
                             alias: const Declaration&, usage: i64) {
    let nodes = checker.type_members;
    let first = alias.type_start;
    if first < 0 || first + 7 > alias.type_end || nodes[first].kind != TypeSyntaxKind.Object ||
       nodes[first].keyof || nodes[first].end != alias.type_end || usage + 2 >= nodes.len { return; }
    let end = nodes[first].base_end;
    if end + 2 != alias.type_end || nodes[end].kind != TypeSyntaxKind.IndexSuffix { return; }
    let parameters = Span { start: alias.generic_start, end: alias.generic_end };
    let key = Span { start: end + 1, end: end + 2 };
    if type_parameter_index(source, nodes, parameters, key) != 0 { return; }
    let bound = parameter_constraint(checker, parameters.start);
    let argument .= nodes[usage + 1];
    if bound.end != bound.start + 1 || nodes[bound.start].token.kind != TokenKind.String ||
       argument.kind != TypeSyntaxKind.Name || argument.keyof || argument.argument_end != usage + 2 ||
       !plain_discriminant_literal(source, argument.token) ||
       !discriminant_literal_equal(source, argument.token, nodes[bound.start].token) { return; }
    let payload .= nodes[usage + 2];
    if payload.end != usage + 3 || nodes[usage].base_end != payload.end ||
       (payload.kind != TypeSyntaxKind.Object && (payload.kind != TypeSyntaxKind.Name ||
        payload.keyof || !keyword_type(source, payload.token))) { return; }
    let field .= nodes[first + 1];
    if field.kind != TypeSyntaxKind.ObjectProperty || field.end != end || field.optional || field.object_accessor != 0 ||
       field.base_end >= end || object_member_name(source, field.token) != object_member_name(source, argument.token) { return; }
    let call .= nodes[field.base_end];
    if call.kind != TypeSyntaxKind.Generic || call.arguments != 2 || call.keyof || call.base_end != end ||
       !spells(source, call.token, object_member_name(source, alias.name)) { return; }
    let next = field.base_end + 1;
    if nodes[next].argument_end != next + 1 ||
       type_parameter_index(source, nodes, parameters, Span { start: next, end: next + 1 }) != 0 { return; }
    if first_circular_instantiation(checker, source, usage, 5114) {
        report_base_instantiation_cycle(checker, source, path, nodes[usage].token, alias.name, "");
    }
}

fn report_base_instantiation_cycle(checker: Checker&, source: const u8[:], path: const u8[:], derived: Token,
                                   base: Token, utility: const u8[:], exclude: bool = false) {
    seek_diagnostic(checker, source, derived.start);
    append_diagnostic_position(checker.diagnostics, path, checker.position);
    checker.diagnostics.text.append(if utility.len > 0 { "TS5115: Instantiations of the following types appear infinitely circular: '" }
                                    else { "TS5114: Instantiations of type '" });
    append_token(source, base, checker.diagnostics.text);
    if utility.len > 0 {
        checker.diagnostics.text.append("', '");
        checker.diagnostics.text.append(utility);
        checker.diagnostics.text.append(if exclude { "', 'Exclude'.\n" } else { "'.\n" });
    } else { checker.diagnostics.text.append("' appear infinitely circular.\n"); }
    checker.failed = true;
}

// Pick and Omit retain the displayed alias of the mapped type. Omit
// also instantiates Exclude when it forms the remaining set of keys.
fn check_base_utility_cycle(checker: Checker&, source: const u8[:], path: const u8[:], derived: Token, root: Token,
                            parameter: Token, argument: Span) {
    let nodes = checker.type_members;
    let site .= nodes[argument.start];
    if site.base_end != argument.end || site.keyof { return; }
    let name = source[site.token.start..site.token.end];
    var span = argument;
    var generic = parameter;
    if site.arguments == 1 {
        let actual .= nodes[argument.start + 1];
        if actual.kind != TypeSyntaxKind.Name || actual.keyof || actual.base_end != argument.end ||
           !spells(source, actual.token, source[parameter.start..parameter.end]) ||
           (!checker.is_module && standard_type(checker.libraries, name)) { return; }
        let index = type_view_target(checker, source, annotation_scope(checker, site.token), name);
        if index < 0 { return; }
        let alias .= checker.declarations[index];
        if !alias.alias || alias.interface_type || alias.generic_count != 1 || alias.type_start >= alias.type_end { return; }
        generic = nodes[alias.generic_start].token;
        span = declaration_type_shape(nodes, alias);
    }
    let utility .= nodes[span.start];
    if utility.kind != TypeSyntaxKind.Generic || utility.arguments != 2 || utility.keyof ||
       utility.base_end != span.end || !unshadowed_standard_type(checker, source, utility.token) { return; }
    let first .= nodes[span.start + 1];
    let second = first.argument_end;
    if first.kind != TypeSyntaxKind.Name || first.base_end != second || second >= span.end ||
       !spells(source, first.token, source[generic.start..generic.end]) { return; }
    let omit = spells(source, utility.token, "Omit");
    let pick = spells(source, utility.token, "Pick");
    let exclude = spells(source, utility.token, "Exclude");
    if (!omit && !pick && !exclude) || first.keyof != exclude { return; }
    let keys .= nodes[second];
    if pick && (!keys.keyof || !spells(source, keys.token, source[generic.start..generic.end])) { return; }
    if keys.base_end != span.end || (!keys.keyof && keys.token.kind != TokenKind.String &&
       !spells(source, keys.token, "never")) { return; }
    report_base_instantiation_cycle(checker, source, path, derived, root, if exclude { "Exclude" } else { name }, omit);
}

// In D extends B<D>, instantiating B<T>'s own base A<...> can ask for
// D's inherited keys while the instantiation of A is still pending.
fn check_base_instantiation(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64, origin: i64) {
    let local = origin - checker.declaration_base;
    let derived .= checker.declarations[owner];
    if local < 0 || local >= checker.declarations.len || local == owner || derived.initializer < 0 { return; }
    let base .= checker.declarations[local];
    if !base.class_declaration || base.generic_count != 1 || base.initializer < 0 { return; }
    let site .= checker.expressions[derived.initializer];
    if site.kind != ExpressionKind.Leaf || site.type_start >= site.type_end { return; }
    let actual, _ = class_annotation_origin(checker, source, site.type_start, site.type_end);
    if actual != checker.declaration_base + owner { return; }
    let outer = direct_class_base(checker, origin, false) - checker.declaration_base;
    if outer < 0 || outer >= checker.declarations.len || outer == local || outer == owner { return; }
    let root .= checker.declarations[outer];
    let parent .= checker.expressions[base.initializer];
    if !root.class_declaration || root.generic_count != 1 || parent.kind != ExpressionKind.Leaf ||
       parent.type_start >= parent.type_end { return; }
    let nodes = checker.type_members;
    let parameter = nodes[base.generic_start].token;
    let input .= nodes[parent.type_start];
    if input.kind == TypeSyntaxKind.Generic {
        check_base_utility_cycle(checker, source, path, derived.name, root.name, parameter,
                                 Span { start: parent.type_start, end: parent.type_end });
        return;
    }
    if input.kind != TypeSyntaxKind.Name || input.end != parent.type_end ||
       !spells(source, input.token, source[parameter.start..parameter.end]) { return; }
    var array = false;
    if input.keyof {
        if input.base_end != input.end { return; }
    } else {
        let suffix = input.base_end;
        if suffix + 1 >= input.end || nodes[suffix].kind != TypeSyntaxKind.IndexSuffix { return; }
        let end = nodes[suffix].end;
        array = end + 1 == input.end && nodes[end].kind == TypeSyntaxKind.ArraySuffix;
        if (!array && end != input.end) ||
           !needs_inherited_keys(checker, source, owner, parameter, Span { start: suffix + 1, end: end }) { return; }
    }
    report_base_instantiation_cycle(checker, source, path, derived.name, root.name, if array { "Array" } else { "" });
}

fn check_object_annotation_cycles(checker: Checker&, source: const u8[:], path: const u8[:], declaration: const Declaration&) {
    let members = checker.type_members;
    var shape = declaration_type_shape(members, declaration);
    if !declaration.interface_type {
        if shape.start >= shape.end || members[shape.start].kind != TypeSyntaxKind.Object ||
           members[shape.start].base_end != shape.end { return; }
        shape.start += 1;
    }
    var index = shape.start;
    while index < shape.end {
        let item .= members[index];
        index = max(index + 1, item.end);
        if item.kind != TypeSyntaxKind.ObjectProperty { continue; }
        let key = annotation_property_key(source, members, Span { start: item.base_end, end: item.end },
                                          declaration.name, false, false, !declaration.alias);
        if key.len > 0 && key == object_member_name(source, item.token) {
            circular_annotation(checker, source, path, item.token);
        }
    }
}

fn check_class_annotation_cycle(checker: Checker&, source: const u8[:], path: const u8[:], parent: i64,
                                declaration: const Declaration&) -> bool {
    let class .= checker.declarations[parent];
    var field = declaration;
    let key = object_member_name(source, declaration.name);
    for step in class.class_member_count {
        if field.function_declaration && field.accessor == 0 { return false; }
        var annotation = Span { start: field.type_start, end: field.type_end };
        if field.accessor == 's' {
            let slot = setter_parameter(source, checker.parameters, field);
            if slot >= field.parameter_end || paired_accessor(checker, source, parent, field) >= 0 { return false; }
            let parameter .= checker.parameters[slot];
            annotation = Span { start: parameter.type_start, end: parameter.type_end };
        }
        let target = annotation_property_key(source, checker.type_members, annotation, class.name,
                                             true, field.static_member, false);
        if target.len == 0 { return false; }
        if target == key {
            circular_annotation(checker, source, path, declaration.name);
            return true;
        }
        var next = -1;
        for index in parent + 1..parent + 1 + class.class_member_count {
            let other .= checker.declarations[index];
            if other.static_member == field.static_member && other.computed_key < 0 &&
               object_member_name(source, other.name) == target {
                next = index;
                if other.accessor != 's' { break; }
            }
        }
        if next < 0 { return false; }
        field = checker.declarations[next];
    }
    return false;
}
