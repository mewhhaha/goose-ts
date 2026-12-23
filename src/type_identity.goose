// TS2403 compares types for identity. In particular, signature parameter
// names can change, but references to different type parameters cannot.
root struct IdentityComparison {
    remaining: i64 = 256,
    bindings: TypeViewBinding[>..<] = [],
}

fn bind_identity_signature(checker: Checker&, view: TypeView, signature: CallableAnnotation,
                           base: i32, comparison: IdentityComparison&) -> TypeView {
    if signature.generic_count == 0 { return view; }
    let start = comparison.bindings.len;
    var index = signature.generics.start;
    for ordinal in signature.generic_count {
        let parameter .= checker.type_members[index];
        let value = TypeView { syntax: Span { start: index, end: parameter.end }, owner: view.owner,
                               generic: base + ordinal as i32 };
        comparison.bindings.push(TypeViewBinding { name: parameter.token, value: value });
        index = parameter.end;
    }
    // The innermost signature shadows outer bindings with the same name.
    for index in view.bindings.start..view.bindings.end {
        let binding = comparison.bindings[index];
        comparison.bindings.push(binding);
    }
    var result = view;
    result.bindings = Span { start: start, end: comparison.bindings.len };
    return result;
}

recursive fn distinct_signatures(checker: Checker&, source: const u8[:], left: TypeView, right: TypeView,
                                 comparison: IdentityComparison&, depth: i64) -> bool {
    let a = callable_annotation(checker, source, left.syntax.start, left.syntax.end);
    let b = callable_annotation(checker, source, right.syntax.start, right.syntax.end);
    if a.returns.start >= a.returns.end || b.returns.start >= b.returns.end { return false; }
    if a.generic_count != b.generic_count { return true; }
    let base = comparison.bindings.len as i32;
    let l = bind_identity_signature(checker, left, a, base, comparison);
    let r = bind_identity_signature(checker, right, b, base, comparison);
    var i = a.generics.start;
    var j = b.generics.start;
    while i < a.parameters.end && j < b.parameters.end {
        let x .= checker.type_members[i];
        let y .= checker.type_members[j];
        if x.rest || y.rest { return false; }
        if x.optional != y.optional { return true; }
        let generic = i < a.generics.end;
        let end_i = if generic { x.base_end } else { x.end };
        let end_j = if generic { y.base_end } else { y.end };
        if generic && (end_i == i + 1) != (end_j == j + 1) { return true; }
        if distinct_types(checker, source, type_view_slice(l, i + 1, end_i),
                          type_view_slice(r, j + 1, end_j), comparison, depth - 1) { return true; }
        i = x.end;
        j = y.end;
    }
    if i != a.parameters.end || j != b.parameters.end { return true; }
    return distinct_types(checker, source, type_view_slice(l, a.returns.start, a.returns.end),
                          type_view_slice(r, b.returns.start, b.returns.end), comparison, depth - 1);
}

fn plain_call_signatures(checker: Checker&, source: const u8[:], fields: Span) -> bool {
    var at = fields.start;
    while at < fields.end {
        let member .= checker.type_members[at];
        if member.kind != TypeSyntaxKind.Function || spells(source, member.token, "new") ||
           member.end <= at || member.end > fields.end { return false; }
        at = member.end;
    }
    return fields.start < fields.end;
}

recursive fn distinct_interfaces(checker: Checker&, source: const u8[:], left: TypeView, right: TypeView,
                                 comparison: IdentityComparison&, depth: i64) -> bool {
    let a = type_view_declaration(checker, source, left);
    let b = type_view_declaration(checker, source, right);
    if a < 0 || b < 0 { return false; }
    if checker.declarations[a].class_declaration && checker.declarations[b].class_declaration {
        let x = checker.declaration_base + a;
        let y = checker.declaration_base + b;
        let forward = compare_class_fields(checker, source, x, y);
        let reverse = compare_class_fields(checker, source, y, x);
        return forward.count > 0 || reverse.count > 0 || forward.incompatible >= 0 || reverse.incompatible >= 0;
    }
    if !checker.declarations[a].interface_type || !checker.declarations[b].interface_type { return false; }
    let l = bind_type_view(checker, left, a, comparison.bindings);
    let r = bind_type_view(checker, right, b, comparison.bindings);
    // Overload priority is part of the type. Only compare complete groups
    // here, since merging and inheritance can supply additional signatures.
    if plain_call_signatures(checker, source, l.syntax) && plain_call_signatures(checker, source, r.syntax) &&
       !multiple_named_interfaces(checker, object_member_name(source, checker.declarations[a].name)) &&
       !multiple_named_interfaces(checker, object_member_name(source, checker.declarations[b].name)) {
        var i = l.syntax.start;
        var j = r.syntax.start;
        while i < l.syntax.end && j < r.syntax.end {
            let x = checker.type_members[i].end;
            let y = checker.type_members[j].end;
            if distinct_signatures(checker, source, type_view_slice(l, i, x), type_view_slice(r, j, y),
                                   comparison, depth) { return true; }
            i = x;
            j = y;
        }
        return i != l.syntax.end || j != r.syntax.end;
    }
    return distinct_fields(checker, source, l, r, comparison, depth);
}

recursive fn distinct_fields(checker: Checker&, source: const u8[:], l: TypeView, r: TypeView,
                             comparison: IdentityComparison&, depth: i64, closed: bool = false) -> bool {
    // An object literal type lists all its properties. Interface declarations
    // may supply additional members through merging and inheritance.
    var unmatched = 0;
    if closed {
        var at = r.syntax.start;
        while at < r.syntax.end {
            let field .= checker.type_members[at];
            if field.kind != TypeSyntaxKind.ObjectProperty { return false; }
            unmatched += 1;
            at = field.end;
        }
    }
    var i = l.syntax.start;
    while i < l.syntax.end {
        let x .= checker.type_members[i];
        if x.kind != TypeSyntaxKind.ObjectProperty { return false; }
        let name = object_member_name(source, x.token);
        var j = r.syntax.start;
        var found = -1;
        while j < r.syntax.end {
            let y .= checker.type_members[j];
            if y.kind != TypeSyntaxKind.ObjectProperty { return false; }
            if object_member_name(source, y.token) == name {
                if found >= 0 { return false; }
                found = j;
            }
            j = y.end;
        }
        if found >= 0 {
            unmatched -= 1;
            let y .= checker.type_members[found];
            if x.optional != y.optional ||
               distinct_types(checker, source, type_view_slice(l, i + 1, x.end),
                              type_view_slice(r, found + 1, y.end), comparison, depth - 1) { return true; }
        } else if closed { return true; }
        i = x.end;
    }
    return closed && unmatched > 0;
}

recursive fn distinct_types(checker: Checker&, source: const u8[:], left: TypeView, right: TypeView,
                            comparison: IdentityComparison&, depth: i64) -> bool {
    // Recursive interfaces may refer to a new instantiation of themselves.
    // Stop without reporting a difference unless a member proves one.
    if depth <= 0 || comparison.remaining == 0 { return false; }
    comparison.remaining -= 1;
    let a = resolve_type_view(checker, source, left, comparison.bindings);
    let b = resolve_type_view(checker, source, right, comparison.bindings);
    if a.syntax.start >= a.syntax.end || b.syntax.start >= b.syntax.end { return false; }
    if a.generic >= 0 || b.generic >= 0 { return a.generic != b.generic; }
    let x .= checker.type_members[a.syntax.start];
    let y .= checker.type_members[b.syntax.start];
    if x.end != a.syntax.end || y.end != b.syntax.end || x.base_end != x.end || y.base_end != y.end ||
       x.keyof || y.keyof { return false; }
    if x.kind == TypeSyntaxKind.Function || x.kind == TypeSyntaxKind.GenericFunction {
        return distinct_signatures(checker, source, a, b, comparison, depth);
    }
    if x.kind == TypeSyntaxKind.Object && y.kind == TypeSyntaxKind.Object {
        return distinct_fields(checker, source, type_view_slice(a, a.syntax.start + 1, x.end),
                                type_view_slice(b, b.syntax.start + 1, y.end), comparison, depth, true);
    }
    if (x.kind != TypeSyntaxKind.Name && x.kind != TypeSyntaxKind.Generic) ||
       (y.kind != TypeSyntaxKind.Name && y.kind != TypeSyntaxKind.Generic) { return false; }
    if x.kind == TypeSyntaxKind.Name && y.kind == TypeSyntaxKind.Name {
        let l = annotation_member_type(source, x.token);
        let r = annotation_member_type(source, y.token);
        if l != TYPE_UNKNOWN && r != TYPE_UNKNOWN { return l != r; }
        if spells(source, x.token, "any") != spells(source, y.token, "any") ||
           spells(source, x.token, "unknown") != spells(source, y.token, "unknown") { return true; }
        if l != r && unshadowed_standard_type(checker, source, if l == TYPE_UNKNOWN { x.token } else { y.token }) { return true; }
    }
    return distinct_interfaces(checker, source, a, b, comparison, depth);
}

fn redeclared_type_view(checker: Checker&, index: i64) -> TypeView {
    let declaration .= checker.declarations[index];
    var span = Span { start: declaration.type_start, end: declaration.type_end };
    if span.start + 1 < span.end && checker.type_members[span.start].kind == TypeSyntaxKind.Object &&
       checker.type_members[span.start].end == span.end && checker.type_members[span.start + 1].end == span.end {
        let kind = checker.type_members[span.start + 1].kind;
        if kind == TypeSyntaxKind.GenericFunction || kind == TypeSyntaxKind.Function { span.start += 1; }
    }
    return TypeView { syntax: span, owner: index };
}

fn append_identity_type(checker: Checker&, source: const u8[:], view: TypeView, display: Diagnostics&) -> bool {
    if append_assignment_reference(checker, source, view, display) { return true; }
    let signature = callable_annotation(checker, source, view.syntax.start, view.syntax.end);
    if signature.returns.start >= signature.returns.end { return false; }
    let _, count = append_simple_signature(checker, source, signature, display);
    return count >= 0;
}

fn local_identity(checker: Checker&, source: const u8[:], owner: i64, local: i64, parameter: i64 = -1)
    -> Span, u8, const u8[:] {
    var span = Span { start: 0, end: 0 };
    var types = TYPE_UNKNOWN;
    if local >= 0 {
        let binding .= checker.locals[local];
        span = Span { start: binding.type_start, end: binding.type_end };
        if binding.bare_variable { return span, TYPE_UNKNOWN, "any"; }
        infer_local(checker, source, checker.declarations, checker.expressions, owner, local);
        let state .= checker.local_states[local];
        types = if span.start < span.end { state.annotation } else { state.inferred };
        if span.start == span.end && (types == TYPE_NULL || types == TYPE_UNDEFINED) { return span, TYPE_UNKNOWN, "any"; }
    } else if parameter >= 0 {
        let binding .= checker.parameters[parameter];
        span = Span { start: binding.type_start, end: binding.type_end };
        types = checker.parameter_types[parameter];
    } else {
        let arrow = -2 - parameter;
        let binding .= checker.expressions[arrow];
        span = Span { start: binding.type_start, end: binding.type_end };
        types = arrow_parameter_primitive(checker, source, checker.declarations, checker.expressions, arrow);
    }
    if span.start + 1 == span.end {
        let token = checker.type_members[span.start].token;
        if spells(source, token, "any") { return span, TYPE_UNKNOWN, "any"; }
        if spells(source, token, "unknown") { return span, TYPE_UNKNOWN, "unknown"; }
    }
    return span, types, "";
}

enum VariableKind { Unresolved, Primitive, Literal, Array, InstanceArray, Record, Function, Instance, Constructor, Namespace, Enum, This, Keys }

struct VariableIdentity {
    view: TypeView,
    initializer: i64,
    types: u8,
    label: const u8[:],
    property_source: i64 = -1,
}

fn implicit_this_class(checker: Checker&, source: const u8[:], owner: i64) -> i64 {
    if find_parameter(checker, source, checker.declarations[owner], "this") >= 0 { return -1; }
    return class_this_owner(checker, source, checker.expressions, owner);
}

fn variable_key_parameter(checker: Checker&, source: const u8[:], owner: i64, input: i64) -> const u8[:] {
    let index = ungroup(checker.expressions, input);
    let value .= checker.expressions[index];
    if value.kind != ExpressionKind.Leaf { return ""; }
    if spells(source, value.token, "this") && !checker.declarations[owner].static_member &&
       implicit_this_class(checker, source, owner) >= 0 { return "this"; }
    if local_reference(checker, index) >= 0 { return ""; }
    let parameter = find_parameter(checker, source, checker.declarations[owner], source[value.token.start..value.token.end]);
    if parameter < 0 { return ""; }
    let binding .= checker.parameters[parameter];
    if binding.type_start + 1 != binding.type_end { return ""; }
    let head .= checker.type_members[binding.type_start];
    let name = source[head.token.start..head.token.end];
    return if head.kind == TypeSyntaxKind.Name && declared_type_parameter(checker, source, name) { name } else { "" };
}

fn variable_array_annotation(checker: Checker&, source: const u8[:], input: VariableIdentity) -> Span {
    let expressions = checker.expressions;
    let span = input.view.syntax;
    if span.start < span.end || input.initializer < 0 { return span; }
    let index = ungroup(expressions, input.initializer);
    let value .= expressions[index];
    if value.kind == ExpressionKind.TypeAssertion {
        return Span { start: value.type_start, end: value.type_end };
    }
    if value.kind == ExpressionKind.Leaf && value.token.kind == TokenKind.Identifier {
        let first, last, _ = expression_annotation(checker, source, checker.declarations, expressions, input.view.owner, index);
        if first < last && checker.type_members[first].kind == TypeSyntaxKind.Tuple {
            return Span { start: first, end: last };
        }
    }
    return span;
}

// A different type argument alone is not a witness: a class can leave
// the parameter unused. Look for the parameter in an instance field or
// method result, including an array of the parameter.
fn distinct_class_arguments(checker: Checker&, source: const u8[:], origin: i64, left: Span, right: Span) -> bool {
    if origin < checker.declaration_base || origin >= checker.declaration_base + checker.declarations.len { return false; }
    let declaration .= checker.all_declarations[origin];
    if !declaration.class_declaration || declaration.generic_count == 0 ||
       declaration.generic_count != left.end - left.start || declaration.generic_count != right.end - right.start { return false; }
    let nodes = checker.type_members;
    var parameter = declaration.generic_start;
    for slot in declaration.generic_count {
        let name = nodes[parameter].token;
        parameter = nodes[parameter].end;
        let a = primitive_type(source, nodes[left.start + slot].token);
        let b = primitive_type(source, nodes[right.start + slot].token);
        if a == TYPE_UNKNOWN || b == TYPE_UNKNOWN || a == b { continue; }
        for &field in checker.all_declarations[origin + 1..origin + 1 + declaration.class_member_count] {
            if field.static_member || field.generic_count > 0 || field.type_start >= field.type_end { continue; }
            let annotation .= nodes[field.type_start];
            if annotation.kind != TypeSyntaxKind.Name || annotation.keyof || annotation.end != field.type_end ||
               !spells(source, annotation.token, source[name.start..name.end]) { continue; }
            if annotation.base_end == annotation.end ||
               (annotation.base_end + 1 == annotation.end && nodes[annotation.base_end].kind == TypeSyntaxKind.ArraySuffix) {
                return true;
            }
        }
    }
    return false;
}

fn constructed_array(checker: Checker&, source: const u8[:], owner: i64, first: i64,
                     display: Diagnostics&, arguments: Span&) -> i64, bool {
    var items: IteratorClass[>..<] = [];
    var next = first;
    while next >= 0 {
        let part .= checker.expressions[next];
        if part.left < 0 || spells(source, part.token, "...") { return -1, false; }
        let call .= checker.expressions[ungroup(checker.expressions, part.left)];
        if !call.construct { return -1, false; }
        let local = module_value_reference(checker, source, checker.expressions, owner, call.left);
        if local < 0 || !checker.declarations[local].class_declaration { return -1, false; }
        let origin = checker.declaration_base + local;
        let args = Span { start: call.type_start, end: call.type_end };
        var covered = false;
        var kept = 0;
        for old in items {
            if old.origin == origin {
                if !distinct_class_arguments(checker, source, origin, old.arguments, args) { covered = true; }
            } else if derives_from_class(checker, origin, old.origin) { covered = true; }
            else if derives_from_class(checker, old.origin, origin) { continue; }
            items[kept] = old;
            kept += 1;
        }
        items.resize(kept);
        if !covered {
            // Plain class types precede instantiations in the inferred union.
            var at = kept;
            items.push(IteratorClass { origin: origin, arguments: args });
            while at > 0 && args.start == args.end && items[at - 1].arguments.start < items[at - 1].arguments.end {
                items[at] = items[at - 1];
                at -= 1;
            }
            items[at] = IteratorClass { origin: origin, arguments: args };
        }
        next = part.right;
    }
    if items.len == 0 { return -1, false; }
    if items.len > 1 { display.text.push('('); }
    for item, i in items {
        if i > 0 { display.text.append(" | "); }
        if !assignment_class_label(checker, source, item.origin, item.arguments, display) { return -1, false; }
    }
    if items.len > 1 { display.text.push(')'); }
    display.text.append("[]");
    if items.len != 1 { return -1, true; }
    arguments = items[0].arguments;
    return items[0].origin, true;
}

// A direct self-call contributes no new return candidate. Only reduce the
// remaining constructed instances when a returned class covers the others.
fn constructed_iife_instance(checker: Checker&, source: const u8[:], owner: i64, call: const Expression&) -> i64 {
    if call.construct || call.optional || call.type_arguments != 0 || call.alternate != 0 { return -1; }
    let expressions = checker.expressions;
    let function .= expressions[ungroup(expressions, call.left)];
    if function.kind != ExpressionKind.Arrow || function.body < 0 || function.right >= 0 ||
       function.async_function || function.generator || function.generic_start != function.generic_end ||
       function.type_start != function.type_end { return -1; }
    var result = -1;
    var next = checker.statements[function.body].child;
    while next >= 0 {
        let statement .= checker.statements[next];
        if statement.kind != StatementKind.Return || statement.expression < 0 { return -1; }
        next = statement.next;
        let value .= expressions[statement.expression];
        if value.kind != ExpressionKind.Call || value.optional || value.type_arguments != 0 || value.alternate != 0 { return -1; }
        let target .= expressions[value.left];
        if target.kind != ExpressionKind.Leaf || target.token.kind != TokenKind.Identifier { return -1; }
        if function.alternate >= 0 && spells(source, expressions[function.alternate].token, source[target.token.start..target.token.end]) {
            if value.construct { return -1; }
            continue;
        }
        if !value.construct { return -1; }
        let local = module_value_reference(checker, source, expressions, owner, value.left);
        if local < 0 || !checker.declarations[local].class_declaration || checker.declarations[local].generic_count != 0 { return -1; }
        let origin = checker.declaration_base + local;
        if result < 0 || derives_from_class(checker, result, origin) { result = origin; }
        else if !derives_from_class(checker, origin, result) { return -1; }
    }
    return result;
}

// Classify inferred values separately from their display. In particular,
// different class names or signature parameter names do not prove a conflict.
fn describe_variable(checker: Checker&, source: const u8[:], input: VariableIdentity, array: Span, display: Diagnostics&, arguments: Span&)
    -> VariableKind, i64 {
    let span = input.view.syntax;
    let owner = input.view.owner;
    let nodes = checker.type_members;
    let expressions = checker.expressions;
    if array.start < array.end {
        let head .= nodes[array.start];
        if head.kind == TypeSyntaxKind.Tuple && !head.keyof && head.base_end == array.end && head.end == array.end {
            if append_simple_tuple_type(checker, source, array, display.text) { return VariableKind.Array, -1; }
            display.text.clear();
        }
        let shape = inference_projection(checker, source, nodes, array.start, array.end);
        if shape.kind == InferenceShapeKind.Array && shape.start < shape.end &&
           nodes[shape.start].kind == TypeSyntaxKind.Generic && nodes[shape.start].base_end == shape.end {
            let origin, args = named_annotation_origin(checker, source, shape.start, nodes[shape.start]);
            if assignment_class_label(checker, source, origin, args, display) {
                arguments = args;
                display.text.append("[]");
                return VariableKind.InstanceArray, origin;
            }
            display.text.clear();
        }
        if (shape.kind == InferenceShapeKind.Array || shape.kind == InferenceShapeKind.ReadonlyArray) &&
           shape.end == shape.start + 1 {
            let atom .= nodes[shape.start];
            let empty = atom.kind == TypeSyntaxKind.Object;
            let element = primitive_type(source, atom.token);
            if empty || element != TYPE_UNKNOWN || spells(source, atom.token, "any") || spells(source, atom.token, "unknown") {
                if shape.kind == InferenceShapeKind.ReadonlyArray { display.text.append("readonly "); }
                if empty { display.text.append("{}"); }
                else { append_token(source, atom.token, display.text); }
                display.text.append("[]");
                return VariableKind.Array, element as i64;
            }
        }
    }
    if input.property_source >= 0 && span.start == span.end {
        let key = variable_key_parameter(checker, source, owner, input.property_source);
        if key.len > 0 {
            display.text.append("Extract<keyof ");
            display.text.append(key);
            display.text.append(", string>");
            return VariableKind.Keys, -1;
        }
    }
    if span.start < span.end {
        let head .= nodes[span.start];
        if span.start + 1 == span.end && head.kind == TypeSyntaxKind.Name && spells(source, head.token, "this") {
            display.text.append("this");
            return VariableKind.This, -1;
        }
        if span.start + 1 == span.end && head.kind == TypeSyntaxKind.Query {
            let target = get(checker.symbols, source[head.token.start..head.token.end]);
            if target != null && (checker.declarations[target].class_declaration || checker.declarations[target].enum_declaration) {
                display.text.append("typeof ");
                append_token(source, head.token, display.text);
                return VariableKind.Constructor, checker.declaration_base + target;
            }
            let space = lexical_namespace_member(checker, source, source[head.token.start..head.token.end], false, true);
            if space >= 0 && instantiated_namespace(checker, source, space) {
                display.text.append("typeof ");
                append_token(source, head.token, display.text);
                return VariableKind.Namespace, space;
            }
        }
        if span.start + 1 == span.end && head.kind == TypeSyntaxKind.Name &&
           append_assignment_literal(source, head.token, display) { return VariableKind.Literal, -1; }
        let reference = enum_annotation_reference(checker, source, span);
        let definition = get(checker.enum_definitions, reference.origin);
        if definition != null && !reference.found {
            append_enum_display(checker, definition, false, display.text, reference.origin);
            return VariableKind.Enum, reference.origin;
        }
        if head.kind == TypeSyntaxKind.Function && head.end == span.end &&
           append_jsx_prop_annotation(checker, source, checker.declarations, span, false, display) {
            return VariableKind.Function, -1;
        }
        let nullable = if checker.strict_null_checks && head.end + 1 == span.end && !nodes[head.end].intersection {
            annotation_member_type(source, nodes[head.end].token) & TYPE_NULLISH
        } else { TYPE_UNKNOWN };
        if (head.kind == TypeSyntaxKind.Name || head.kind == TypeSyntaxKind.Generic) && head.base_end == head.end &&
           (head.end == span.end || nullable != TYPE_UNKNOWN) && input.types == TYPE_UNKNOWN {
            let origin, args = class_annotation_origin(checker, source, span.start, head.end);
            if origin >= 0 && (checker.all_declarations[origin].class_declaration || checker.all_declarations[origin].interface_type) {
                arguments = args;
                let instance = type_view_slice(input.view, span.start, head.end);
                if !append_assignment_reference(checker, source, instance, display) { return VariableKind.Unresolved, -1; }
                if nullable != TYPE_UNKNOWN { display.text.append(" | "); append_type(display, nullable); }
                return VariableKind.Instance, origin;
            }
            if standard_assignment_annotation(checker, source, span).len > 0 {
                append_token(source, head.token, display.text);
                return VariableKind.Instance, -1;
            }
        }
    } else if input.initializer >= 0 {
        let index = ungroup(expressions, input.initializer);
        let value .= expressions[index];
        if value.kind == ExpressionKind.Leaf && spells(source, value.token, "this") {
            let parent = implicit_this_class(checker, source, owner);
            if parent >= 0 {
                if checker.declarations[owner].static_member {
                    display.text.append("typeof ");
                    append_token(source, checker.declarations[parent].name, display.text);
                    return VariableKind.Constructor, checker.declaration_base + parent;
                }
                display.text.append("this");
                return VariableKind.This, -1;
            }
        }
        if value.kind == ExpressionKind.Property || value.kind == ExpressionKind.Element {
            let member = enum_member_reference(checker, source, expressions, owner, index);
            if member.found && !member.reverse {
                let definition = get(checker.enum_definitions, member.origin);
                if definition != null {
                    append_enum_display(checker, definition, false, display.text, member.origin);
                    return VariableKind.Enum, member.origin;
                }
            }
            if value.kind == ExpressionKind.Property && checker.namespace_declarations.count > 0 {
                let parent = local_namespace_receiver(checker, source, checker.declarations[owner], expressions, owner, value.left);
                if parent >= 0 {
                    let name = source[value.token.start..value.token.end];
                    let member = scoped_namespace_member(checker, source, parent, name, false, false, true);
                    if member >= 0 && checker.declarations[member].class_declaration {
                        display.text.append("typeof ");
                        display.text.append(name);
                        return VariableKind.Constructor, checker.declaration_base + member;
                    }
                }
            }
        }
        if value.kind == ExpressionKind.Array {
            var array = literal_assignment_field(checker, source, index);
            if !array.array && value.left >= 0 {
                var next = value.left;
                var element = TYPE_NEVER;
                while next >= 0 {
                    let item .= expressions[next];
                    if item.left < 0 || spells(source, item.token, "...") { break; }
                    let leaf = ungroup(expressions, item.left);
                    if expressions[leaf].kind != ExpressionKind.Leaf { break; }
                    let slot = local_reference(checker, leaf);
                    if slot < 0 || checker.locals[slot].iteration_source < 0 ||
                       !checker.local_states[slot].resolved { break; }
                    element = union_types(element, checker.local_states[slot].inferred);
                    if element == TYPE_UNKNOWN || (element & (element - 1)) != 0 { break; }
                    next = item.right;
                }
                if next < 0 { array = AssignmentField { array: true, types: element }; }
            }
            if array.array && !checker.strict_null_checks && (array.types & ~TYPE_NULLISH) == 0 {
                array.types = TYPE_UNKNOWN;
            }
            if array.array || value.left < 0 {
                if array.array { append_assignment_field(display, array); } else { display.text.append("any[]"); }
                return VariableKind.Array, array.types as i64;
            }
            let origin, known = constructed_array(checker, source, owner, value.left, display, arguments);
            if known { return VariableKind.InstanceArray, origin; }
            return VariableKind.Unresolved, -1;
        }
        if value.kind == ExpressionKind.Object {
            let record = AssignmentRecord { literal: value.left, empty_literal: value.left < 0 };
            if append_assignment_record(checker, source, record, display) { return VariableKind.Record, -1; }
            return VariableKind.Unresolved, -1;
        }
        if value.kind == ExpressionKind.Leaf && value.token.kind == TokenKind.Identifier {
            let origin = enum_value_origin(checker, source, expressions, owner, index);
            let definition = get(checker.enum_definitions, origin);
            if definition != null {
                display.text.append("typeof ");
                append_enum_display(checker, definition, false, display.text, origin);
                return VariableKind.Constructor, origin;
            }
        }
        if value.kind == ExpressionKind.Call && owner >= 0 && checker.declarations[owner].initializer == input.initializer &&
           checker.declarations[owner].namespace_owner < 0 {
            let origin = constructed_iife_instance(checker, source, owner, value);
            if origin >= 0 && assignment_class_label(checker, source, origin, arguments, display) {
                return VariableKind.Instance, origin;
            }
        }
        if value.construct || value.kind == ExpressionKind.Leaf {
            let target = if value.construct { value.left } else { index };
            let symbol = module_value_reference(checker, source, expressions, owner, target);
            if symbol >= 0 && checker.declarations[symbol].class_declaration {
                let origin = checker.declaration_base + symbol;
                if !value.construct {
                    display.text.append("typeof ");
                    append_token(source, expressions[target].token, display.text);
                    return VariableKind.Constructor, origin;
                }
                arguments = Span { start: value.type_start, end: value.type_end };
                if assignment_class_label(checker, source, origin, arguments, display) { return VariableKind.Instance, origin; }
                return VariableKind.Unresolved, -1;
            }
            if !value.construct && value.token.kind == TokenKind.Identifier && checker.namespace_declarations.count > 0 &&
               local_reference(checker, index) < 0 {
                let name = source[value.token.start..value.token.end];
                let space = lexical_namespace_member(checker, source, name, false, true);
                if space >= 0 && instantiated_namespace(checker, source, space) &&
                   find_parameter(checker, source, checker.declarations[owner], name) < 0 &&
                   arrow_parameter(checker, source, expressions, owner, name) < 0 {
                    display.text.append("typeof ");
                    display.text.append(name);
                    return VariableKind.Namespace, space;
                }
            }
            if value.construct && value.type_arguments == 1 &&
               standard_static_receiver(checker, source, checker.declarations, expressions, owner, target, "Array") {
                let origin, args = class_annotation_origin(checker, source, value.type_start, value.type_end);
                if !assignment_class_label(checker, source, origin, args, display) { return VariableKind.Unresolved, -1; }
                arguments = args;
                display.text.append("[]");
                return VariableKind.InstanceArray, origin;
            }
            if value.construct && standard_static_receiver(checker, source, checker.declarations, expressions, owner, target, "Date") {
                display.text.append("Date");
                return VariableKind.Instance, -1;
            }
        }
        if value.kind == ExpressionKind.Arrow || (value.kind == ExpressionKind.Leaf && input.types == TYPE_UNKNOWN &&
           value.token.kind == TokenKind.Identifier && result_function_target(checker, source, expressions, owner, index) >= 0) {
            if append_function_value(checker, source, owner, index, display) { return VariableKind.Function, -1; }
            return VariableKind.Unresolved, -1;
        }
    }
    if input.label.len > 0 { display.text.append(input.label); }
    else if input.types != TYPE_UNKNOWN { append_type(display, input.types); }
    else { return VariableKind.Unresolved, -1; }
    return VariableKind.Primitive, -1;
}

// A primitive mask on a call, property read or narrowed variable may be
// the underlying representation of an enum or the result of a signature.
fn definite_primitive(checker: Checker&, source: const u8[:], input: VariableIdentity) -> bool {
    let span = input.view.syntax;
    if input.label.len > 0 || input.property_source >= 0 || input.types == TYPE_NEVER { return true; }
    if span.start < span.end {
        for index in span.start..span.end {
            let part .= checker.type_members[index];
            if part.intersection || part.end != index + 1 || part.kind != TypeSyntaxKind.Name ||
               primitive_type(source, part.token) == TYPE_UNKNOWN { return false; }
        }
        return true;
    }
    if input.initializer < 0 { return false; }
    let value .= checker.expressions[ungroup(checker.expressions, input.initializer)];
    return value.kind == ExpressionKind.Leaf && literal_type(source, value.token) != TYPE_UNKNOWN;
}

fn distinct_instances(checker: Checker&, source: const u8[:], first: i64, second: i64) -> bool {
    let start = checker.declaration_base;
    let end = start + checker.declarations.len;
    if first == second || first < start || second < start || first >= end || second >= end { return false; }
    let a .= checker.all_declarations[first];
    let b .= checker.all_declarations[second];
    if a.class_declaration && b.class_declaration {
        let forward = compare_class_fields(checker, source, first, second);
        let reverse = compare_class_fields(checker, source, second, first);
        return forward.count > 0 || reverse.count > 0 || forward.incompatible >= 0 || reverse.incompatible >= 0 ||
               forward.restriction.supplied >= 0 || reverse.restriction.supplied >= 0;
    }
    if a.class_declaration == b.class_declaration { return false; }
    let origin = if a.class_declaration { first } else { second };
    let parent = if a.class_declaration { b } else { a };
    if !parent.interface_type || parent.generic_count != 0 { return false; }
    let fields = declaration_type_shape(checker.type_members, parent);
    if interface_heritage_end(checker.type_members, fields.start, fields.end) != fields.start { return false; }
    collect_class_members(checker, origin);
    if !checker.class_members_complete { return false; }
    var at = fields.start;
    while at < fields.end {
        let item .= checker.type_members[at];
        if item.kind != TypeSyntaxKind.ObjectProperty { return false; }
        let name = object_member_name(source, item.token);
        var found = false;
        for &member in checker.class_members[checker.class_members_range.start..checker.class_members_range.end] {
            if member.static_member || member.name != name { continue; }
            found = true;
            if member.declaration < start || member.declaration >= end { break; }
            let field .= checker.all_declarations[member.declaration];
            if scan_spells(source, field.name.end, "?") != item.optional { return true; }
            let expected = ambient_primitive_type(source, checker.type_members, item.base_end, item.end);
            let actual = class_field_primitive(checker, source, member.declaration);
            if actual != TYPE_UNKNOWN && expected != TYPE_UNKNOWN && actual != expected { return true; }
            break;
        }
        if !found { return true; }
        at = item.end;
    }
    for &member in checker.class_members[checker.class_members_range.start..checker.class_members_range.end] {
        if member.static_member { continue; }
        let first_type, last_type = own_property_annotation(checker, source, member.name, fields.start, fields.end);
        if first_type == last_type { return true; }
    }
    return false;
}

// The value side of an enum has readonly member types, plus a reverse
// index for numeric values. Equal constants share a single member type.
fn enum_record_difference(checker: Checker&, source: const u8[:], origin: i64, shape: Span, display: Diagnostics&) -> bool {
    let definition = get(checker.enum_definitions, origin);
    let nodes = checker.type_members;
    if definition == null || definition.inlined || shape.start >= shape.end || nodes[shape.start].kind != TypeSyntaxKind.Object ||
       nodes[shape.start].base_end != shape.end || definition.members.start == definition.members.end { return false; }
    let members = definition.members;
    let first = checker.enum_values[members.start].value;
    var single = true;
    for entry in checker.enum_values[members.start..members.end] {
        if !entry.value.known { return false; }
        if !equal_enum_constants(checker, first, entry.value) { single = false; }
    }
    var different = false;
    var indexed = false;
    display.text.push('{');
    var at = shape.start + 1;
    while at < shape.end {
        let item .= nodes[at];
        at = item.end;
        if item.kind != TypeSyntaxKind.IndexSignature { continue; }
        if item.arguments != 1 || !spells(source, nodes[item.base_end - 1].token, "number") ||
           item.base_end + 1 != item.end { return false; }
        if indexed { continue; }
        indexed = true;
        let value = primitive_type(source, nodes[item.base_end].token);
        if value == TYPE_UNKNOWN { return false; }
        if value != TYPE_STRING || !item.readonly_property { different = true; }
        display.text.append(if item.readonly_property { " readonly [" } else { " [" });
        append_token(source, item.token, display.text);
        display.text.append(": number]: ");
        append_type(display, value);
        display.text.push(';');
    }
    if indexed != enum_reverse_index(definition) { different = true; }
    var properties = 0;
    at = shape.start + 1;
    while at < shape.end {
        let item .= nodes[at];
        at = item.end;
        if item.kind == TypeSyntaxKind.IndexSignature { continue; }
        if item.kind != TypeSyntaxKind.ObjectProperty || item.optional || item.arguments > 0 { return false; }
        let named = find_enum_member(checker.enum_values, checker.published_sources, members, object_member_name(source, item.token));
        if named < 0 { return false; }
        properties += 1;
        let reference = enum_annotation_reference(checker, source, Span { start: item.base_end, end: item.end });
        let other = get(checker.enum_definitions, reference.origin);
        if other == null || other.members.start != members.start || reference.choices.start < reference.choices.end { return false; }
        if !item.readonly_property || (!single && (!reference.found ||
           !equal_enum_constants(checker, checker.enum_values[named].value, reference.value))) { different = true; }
        display.text.append(if item.readonly_property { " readonly " } else { " " });
        append_token(source, item.token, display.text);
        display.text.append(": ");
        append_enum_display(checker, definition, false, display.text, origin);
        if reference.found && !single {
            let name = checker.enum_values[reference.member].name;
            display.text.push('.');
            display.text.append(checker.published_sources[name.start..name.end]);
        }
        display.text.push(';');
    }
    display.text.append(if indexed || properties > 0 { " }" } else { "}" });
    return different || properties < members.end - members.start;
}

// Compare inferred, single-call signatures by their types and arity. Names
// appear in the diagnostic but do not participate in signature identity.
fn variable_signature(checker: Checker&, source: const u8[:], input: VariableIdentity, display: Diagnostics&,
                      types: u8[>..]&) -> i64, i64 {
    let expressions = checker.expressions;
    let nodes = checker.type_members;
    let index = ungroup(expressions, input.initializer);
    let value .= expressions[index];
    let arrow = value.kind == ExpressionKind.Arrow;
    var generics = Span { start: value.generic_start, end: value.generic_end };
    var result = Span { start: value.type_start, end: value.type_end };
    var next = value.right;
    var end = -1;
    if arrow {
        if value.generator || value.async_function { return -1, 0; }
    } else {
        let target = result_function_target(checker, source, expressions, input.view.owner, index);
        if target < 0 { return -1, 0; }
        let fn_decl .= checker.declarations[target];
        if fn_decl.generator || fn_decl.async_function || checker.values[target].first_overload >= 0 { return -1, 0; }
        next = fn_decl.parameter_start;
        end = fn_decl.parameter_end;
        generics = Span { start: fn_decl.generic_start, end: fn_decl.generic_end };
        result = Span { start: fn_decl.type_start, end: fn_decl.type_end };
    }
    for parameter in nodes[generics.start..generics.end] {
        if parameter.kind != TypeSyntaxKind.TypeParameter || parameter.const_parameter { return -1, 0; }
    }
    if !append_signature_generics(checker, source, generics, display) { return -1, 0; }
    display.text.push('(');
    let start = types.len;
    var required = 0;
    while next != end {
        var param: Parameter;
        if arrow {
            let item .= expressions[next];
            param = Parameter { name: item.token, type_start: item.left, type_end: item.alternate,
                                rest: item.rest, binding: item.binding, optional: item.optional, default_value: item.default_value };
            next = item.right;
        } else {
            param = checker.parameters[next];
            next += 1;
        }
        if param.rest || param.binding >= 0 || param.optional || spells(source, param.name, "this") { return -1, 0; }
        let optional = param.default_value >= 0;
        var kind = TYPE_UNKNOWN;
        if param.type_start < param.type_end {
            if param.type_start + 1 != param.type_end { return -1, 0; }
            let token = nodes[param.type_start].token;
            kind = primitive_type(source, token);
            if kind == TYPE_UNKNOWN && !spells(source, token, "any") { return -1, 0; }
        } else if optional {
            let initial .= expressions[ungroup(expressions, param.default_value)];
            if initial.kind != ExpressionKind.Leaf { return -1, 0; }
            kind = literal_type(source, initial.token);
            if kind == TYPE_UNKNOWN || (kind & TYPE_NULLISH) != 0 { return -1, 0; }
        }
        if !optional {
            if required != types.len - start { return -1, 0; }
            required += 1;
        }
        if types.len > start { display.text.append(", "); }
        append_token(source, param.name, display.text);
        display.text.append(if optional { "?: " } else { ": " });
        if kind == TYPE_UNKNOWN { display.text.append("any"); }
        else { append_type(display, kind); }
        types.push(kind);
    }
    var returned = TYPE_UNKNOWN;
    if result.start + 1 == result.end {
        returned = primitive_type(source, nodes[result.start].token);
    } else if arrow && result.start == result.end {
        let at = if value.body >= 0 { sole_block_return(checker, value.body) } else { value.left };
        if at >= 0 {
            let body .= expressions[ungroup(expressions, at)];
            if body.kind == ExpressionKind.Leaf { returned = literal_type(source, body.token); }
        }
        if (returned & TYPE_NULLISH) != 0 && !checker.strict_null_checks { return -1, 0; }
    }
    if returned == TYPE_UNKNOWN { return -1, 0; }
    types.push(returned);
    display.text.append(") => ");
    append_type(display, returned);
    return generics.end - generics.start, required;
}

// Primitive masks alone lose the class constituent when a typeof guard splits
// a union. Only compare complementary narrowings of the same original binding.
fn compare_typeof_variables(checker: Checker&, source: const u8[:], path: const u8[:], token: Token,
                            name: const u8[:], left: VariableIdentity, right: VariableIdentity) -> bool {
    let owner = left.view.owner;
    if owner < 0 || owner != right.view.owner || checker.saved_facts.len == 0 { return false; }
    let expressions = checker.expressions;
    let x = ungroup(expressions, left.initializer);
    let y = ungroup(expressions, right.initializer);
    if expressions[x].kind != ExpressionKind.Leaf || expressions[y].kind != ExpressionKind.Leaf ||
       expressions[x].token.kind != TokenKind.Identifier || expressions[y].token.kind != TokenKind.Identifier { return false; }
    let a .= checker.saved_facts[x];
    let b .= checker.saved_facts[y];
    if a.slot < 0 || a.slot != b.slot || a.fact.value < 0 || b.fact.value < 0 { return false; }
    let first .= checker.flow_values[a.fact.value];
    let second .= checker.flow_values[b.fact.value];
    let test_id = first.typeof_guard as i64;
    if test_id == -1 || test_id != -2 - (second.typeof_guard as i64) || first.left >= 0 || second.left >= 0 { return false; }
    let start, end, initial = expression_annotation(checker, source, checker.declarations, expressions, owner, x);
    if initial >= 0 { return false; }
    let member, scalar = class_primitive_pair(checker, source, Span { start: start, end: end });
    if member < 0 { return false; }
    let tag = expressions[if test_id >= 0 { test_id } else { -2 - test_id }].token;
    let mask = typeof_mask(source, tag);
    var positive = Diagnostics {};
    var negative = Diagnostics {};
    let instance = checker.type_members[member].token;
    if mask == scalar {
        append_type(positive, scalar);
        append_token(source, instance, negative.text);
    } else if mask == TYPE_NULL || invalid_typeof_tag(source, tag) {
        append_token(source, instance, positive.text);
        append_type(negative, scalar);
    } else {
        positive.text.append("never");
        append_type(negative, scalar);
        negative.text.append(" | ");
        append_token(source, instance, negative.text);
    }
    report_redeclared_variable_type(checker, source, path, token, name, TYPE_UNKNOWN, TYPE_UNKNOWN,
        if test_id >= 0 { positive.text } else { negative.text }, if test_id >= 0 { negative.text } else { positive.text });
    return true;
}

struct SpreadIdentityField {
    token: Token,
    types: u8,
    optional: bool,
}

// Spreading a nullable record makes its fields optional. The result is a
// single object, distinct from a union of required records and the empty type.
fn nullable_spread_identity(checker: Checker&, source: const u8[:], owner: i64, object: const Expression&,
                            annotation: Span, before: Diagnostics&, after: Diagnostics&) -> bool {
    let nodes = checker.type_members;
    let expressions = checker.expressions;
    if owner < 0 || object.left < 0 || !spells(source, expressions[object.left].token, "...") { return false; }
    var empty = false;
    var part = annotation.start;
    while part < annotation.end {
        let branch .= nodes[part];
        if branch.kind != TypeSyntaxKind.Object || branch.intersection || branch.end != branch.base_end ||
           branch.end <= part || branch.end > annotation.end { return false; }
        if part + 1 == branch.end { empty = true; }
        else {
            if before.text.len > 0 { before.text.append(" | "); }
            if !append_jsx_object_annotation(checker, source, checker.declarations,
                    Span { start: part + 1, end: branch.end }, before, 8) { return false; }
        }
        part = branch.end;
    }
    if !empty { return false; }
    if before.text.len > 0 { before.text.append(" | "); }
    before.text.append("{}");
    var fields: SpreadIdentityField[>..<] = [];
    var item = object.left;
    while item >= 0 {
        let spread .= expressions[item];
        if spread.left < 0 || !spells(source, spread.token, "...") { return false; }
        let binding = module_const_reference(checker, source, expressions, owner, spread.left);
        if binding < 0 { return false; }
        let declaration .= checker.declarations[binding];
        let first = declaration.type_start;
        let last = declaration.type_end;
        if declaration.initializer >= 0 || first >= last { return false; }
        var record = -1;
        var nullable = false;
        var at = first;
        while at < last {
            let member .= nodes[at];
            if member.intersection || member.end <= at || member.end > last || member.base_end != member.end { return false; }
            if member.kind == TypeSyntaxKind.Object && record < 0 { record = at; }
            else if member.end == at + 1 && (annotation_member_type(source, member.token) & TYPE_NULLISH) != 0 {
                nullable = true;
            } else { return false; }
            at = member.end;
        }
        if record < 0 || !nullable { return false; }
        at = record + 1;
        while at < nodes[record].end {
            let field .= nodes[at];
            if field.kind != TypeSyntaxKind.ObjectProperty || field.token.kind != TokenKind.Identifier ||
               field.end != at + 2 || nodes[at + 1].kind != TypeSyntaxKind.Name { return false; }
            let types = primitive_type(source, nodes[at + 1].token);
            if types != TYPE_STRING && types != TYPE_NUMBER && types != TYPE_BOOLEAN { return false; }
            let optional = checker.strict_null_checks || field.optional;
            let key = object_member_name(source, field.token);
            var found = false;
            for &prior in fields {
                if !spells(source, prior.token, key) { continue; }
                prior.types = if optional { prior.types | types } else { types };
                prior.optional = prior.optional && optional;
                prior.token = field.token;
                found = true;
                break;
            }
            if !found { fields.push(SpreadIdentityField { token: field.token, types: types, optional: optional }); }
            at = field.end;
        }
        item = spread.right;
    }
    if fields.len == 0 { return false; }
    // The diagnostic orders the surviving properties by declaration.
    sort(fields) { a, b => a.token.start < b.token.start }
    after.text.push('{');
    for &field in fields {
        after.text.push(' ');
        append_token(source, field.token, after.text);
        if field.optional { after.text.push('?'); }
        after.text.append(": ");
        append_type(after, field.types);
        if field.optional && checker.strict_null_checks && !checker.exact_optional_property_types {
            after.text.append(" | undefined");
        }
        after.text.push(';');
    }
    after.text.append(" }");
    return true;
}

// A union key reads both index signatures. Even when the numeric
// result extends the string result, the resulting union has its own
// identity for a subsequent declaration of the same variable.
fn indexed_variable_union(checker: Checker&, source: const u8[:], left: VariableIdentity,
                          right: VariableIdentity) -> i64, i64, i64, i64 {
    let owner = left.view.owner;
    if owner < 0 || right.view.owner < 0 || left.initializer < 0 ||
       left.view.syntax.start != left.view.syntax.end || !signature_atom(checker, right.view.syntax) ||
       (checker.strict_null_checks && checker.no_unchecked_indexed_access) { return -1, -1, -1, -1; }
    let declarations = checker.declarations;
    let expressions = checker.expressions;
    let nodes = checker.type_members;
    if declarations[owner].initializer != left.initializer || declarations[owner].namespace_owner >= 0 ||
       checker.values[right.view.owner].redeclared_from != owner || !spells(source, declarations[owner].keyword, "var") ||
       !spells(source, declarations[right.view.owner].keyword, "var") { return -1, -1, -1, -1; }
    let read .= expressions[ungroup(expressions, left.initializer)];
    if read.kind != ExpressionKind.Element || read.optional || read.right < 0 { return -1, -1, -1, -1; }
    let key = module_value_reference(checker, source, expressions, owner, read.right);
    let receiver = module_value_reference(checker, source, expressions, owner, read.left);
    if key < 0 || receiver < 0 || !unrefined_object_receiver(checker, source, declarations, expressions, owner, read.right) {
        return -1, -1, -1, -1;
    }
    let input .= declarations[key];
    let object .= declarations[receiver];
    if !input.ambient || input.type_end != input.type_start + 2 ||
       broad_index_keys(source, nodes, input.type_start, input.type_end) != (TYPE_STRING | TYPE_NUMBER) ||
       !object.ambient || object.type_start >= object.type_end ||
       nodes[object.type_start].kind != TypeSyntaxKind.Object || nodes[object.type_start].end != object.type_end { return -1, -1, -1, -1; }
    let text = index_read_annotation(checker, source, declarations, object.type_start, object.type_end, TYPE_STRING, false, "");
    let number = index_read_annotation(checker, source, declarations, object.type_start, object.type_end, TYPE_NUMBER, false, "");
    if !signature_atom(checker, text) || !signature_atom(checker, number) { return -1, -1, -1, -1; }
    let a, _ = class_annotation_origin(checker, source, text.start, text.end);
    let b, _ = class_annotation_origin(checker, source, number.start, number.end);
    if a == b || !plain_instanceof_class(checker, source, a, true) ||
       !plain_instanceof_class(checker, source, b, true) || !derives_from_class(checker, b, a) { return -1, -1, -1, -1; }
    for origin in [a, b] {
        let item .= checker.all_declarations[origin];
        if item.anonymous || item.namespace_owner >= 0 || item.generic_count > 0 ||
           contains(checker.augmentation_heads, origin) ||
           contains(checker.namespace_declarations, object_member_name(source, item.name)) { return -1, -1, -1, -1; }
    }
    if !distinct_instances(checker, source, a, b) { return -1, -1, -1, -1; }
    return text.start, number.start, a, b;
}

// In a widened pair of object literals, fields absent from one branch
// are optional there. Keep each property's original declaration order.
fn append_tag_object_branch(checker: Checker&, source: const u8[:], owner: i64, pair: TemplateCandidates,
                            selected: i64, display: Diagnostics&) -> bool {
    let expressions = checker.expressions;
    if checker.exact_optional_property_types { return false; }
    display.text.push('{');
    for row in [pair.first, pair.second] {
        let object .= expressions[row];
        if object.object_spread || object.left < 0 { return false; }
        var field = object.left;
        while field >= 0 {
            let item .= expressions[field];
            field = item.right;
            if item.alternate >= 0 || item.left < 0 || item.token.kind != TokenKind.Identifier { return false; }
            let name = object_member_name(source, item.token);
            if name == "__proto__" || object_literal_property(source, expressions, object.left, name) != item.left { return false; }
            if row != selected && object_literal_property(source, expressions, expressions[selected].left, name) >= 0 { continue; }
            display.text.push(' ');
            display.text.append(name);
            if row != selected {
                display.text.append("?: undefined;");
                continue;
            }
            display.text.append(": ");
            let value .= expressions[ungroup(expressions, item.left)];
            if value.kind == ExpressionKind.Leaf {
                let types = literal_type(source, value.token);
                if types == TYPE_UNKNOWN || types == TYPE_NULL { return false; }
                append_type(display, types);
            } else if value.kind == ExpressionKind.Call && value.construct && value.alternate == 0 &&
                      value.type_arguments == 0 && !contains(checker.aliases, "Date") &&
                      standard_static_receiver(checker, source, checker.declarations, expressions, owner, value.left, "Date") {
                display.text.append("Date");
            } else { return false; }
            display.text.push(';');
        }
    }
    display.text.append(" }");
    return true;
}

fn template_variable_difference(checker: Checker&, source: const u8[:], owner: i64, tag: const Expression&,
                                annotation: Span, before: Diagnostics&, after: Diagnostics&) -> bool {
    let nodes = checker.type_members;
    let empty = annotation.start + 1 == annotation.end && nodes[annotation.start].kind == TypeSyntaxKind.Object;
    let array = inference_projection(checker, source, nodes, annotation.start, annotation.end);
    if !empty && !(array.kind == InferenceShapeKind.Array && array.start + 1 == array.end &&
                   spells(source, nodes[array.start].token, "any")) { return false; }
    let candidates = template_candidates(checker, source, owner, tag);
    if candidates.first < 0 { return false; }
    let first .= checker.expressions[candidates.first];
    if candidates.conflict >= 0 && empty && candidates.nullish == TYPE_UNKNOWN {
        append_type(before, literal_type(source, first.token));
    } else if first.kind == ExpressionKind.Array && !empty && candidates.nullish != TYPE_UNKNOWN {
        before.text.append("never[]");
    } else if candidates.second >= 0 && empty {
        if !append_tag_object_branch(checker, source, owner, candidates, candidates.first, before) { return false; }
        var other = Diagnostics {};
        if !append_tag_object_branch(checker, source, owner, candidates, candidates.second, other) { return false; }
        if before.text[..before.text.len] != other.text[..other.text.len] {
            before.text.append(" | ");
            before.text.append(other.text);
        }
    } else { return false; }
    if candidates.nullish != TYPE_UNKNOWN {
        before.text.append(" | ");
        append_type(before, candidates.nullish);
    }
    after.text.append(if empty { "{}" } else { "any[]" });
    return true;
}

// In an inferred array a concrete class absorbs its polymorphic this
// subtype. A separate var declaration still requires identical types.
fn receiver_array_redeclaration(checker: Checker&, source: const u8[:], path: const u8[:], token: Token,
                                name: const u8[:], annotation: Span, value: VariableIdentity) -> bool {
    let owner = value.view.owner;
    if checker.this_class < 0 || owner < 0 || !checker.declarations[owner].class_member ||
       checker.declarations[owner].static_member || checker.arrow_scopes.len > 0 ||
       annotation.start < 0 || annotation.start + 2 != annotation.end || value.initializer < 0 { return false; }
    let head .= checker.type_members[annotation.start];
    if head.kind != TypeSyntaxKind.Name || head.keyof || head.end != annotation.end ||
       checker.type_members[annotation.start + 1].kind != TypeSyntaxKind.ArraySuffix { return false; }
    let origin = checker.declaration_base + checker.this_class;
    let class = class_display_name(checker, origin);
    let expected = object_member_name(source, head.token);
    if class.len == 0 || (expected != "this" && expected != class) || checker.declarations[checker.this_class].generic_count != 0 {
        return false;
    }
    let expressions = checker.expressions;
    let array .= expressions[ungroup(expressions, value.initializer)];
    if array.kind != ExpressionKind.Array { return false; }
    var next = array.left;
    var concrete = false;
    var instance = false;
    var nullish = TYPE_UNKNOWN;
    while next >= 0 {
        let item .= expressions[next];
        if item.left < 0 || spells(source, item.token, "...") { return false; }
        let index = ungroup(expressions, item.left);
        let element .= expressions[index];
        if element.kind == ExpressionKind.Leaf && spells(source, element.token, "null") {
            nullish |= TYPE_NULL;
        } else if element.kind == ExpressionKind.Leaf && spells(source, element.token, "undefined") &&
                  check_expression(checker, source, "", checker.declarations, expressions, owner, index, false) == TYPE_UNDEFINED {
            nullish |= TYPE_UNDEFINED;
        } else {
            let actual, receiver = receiver_field_instance(checker, source, owner, index);
            if actual != origin { return false; }
            instance = true;
            if !receiver { concrete = true; }
        }
        next = item.right;
    }
    if !instance { return false; }
    if !checker.strict_null_checks { nullish = TYPE_UNKNOWN; }
    let element = if concrete { class } else { "this" };
    if element == expected && nullish == TYPE_UNKNOWN { return false; }
    var before = Diagnostics {};
    before.text.append(expected);
    before.text.append("[]");
    var after = Diagnostics {};
    if nullish != TYPE_UNKNOWN { after.text.push('('); }
    after.text.append(element);
    if (nullish & TYPE_NULL) != 0 { after.text.append(" | null"); }
    if (nullish & TYPE_UNDEFINED) != 0 { after.text.append(" | undefined"); }
    if nullish != TYPE_UNKNOWN { after.text.push(')'); }
    after.text.append("[]");
    report_redeclared_variable_type(checker, source, path, token, name, TYPE_UNKNOWN, TYPE_UNKNOWN, before.text, after.text);
    return true;
}

fn compare_variables(checker: Checker&, source: const u8[:], path: const u8[:], token: Token,
                     name: const u8[:], left: VariableIdentity, right: VariableIdentity) {
    let first = variable_array_annotation(checker, source, left);
    let second = variable_array_annotation(checker, source, right);
    if second.start == second.end && receiver_array_redeclaration(checker, source, path, token, name, first, right) { return; }
    if first.start == first.end && left.initializer >= 0 && second.start < second.end && right.initializer < 0 {
        let tag .= checker.expressions[ungroup(checker.expressions, left.initializer)];
        if tag.kind == ExpressionKind.TaggedTemplate {
            var previous = Diagnostics {};
            var current = Diagnostics {};
            if template_variable_difference(checker, source, left.view.owner, tag, second, previous, current) {
                report_redeclared_variable_type(checker, source, path, token, name, left.types, right.types, previous.text, current.text);
                return;
            }
        }
    }
    if first.start < first.end && second.start == second.end && right.initializer >= 0 {
        let call .= checker.expressions[ungroup(checker.expressions, right.initializer)];
        if call.kind == ExpressionKind.Object && checker.type_members[first.start].kind == TypeSyntaxKind.Object &&
           right.view.owner >= 0 && checker.declarations[right.view.owner].initializer == right.initializer {
            var previous = Diagnostics {};
            var current = Diagnostics {};
            if nullable_spread_identity(checker, source, right.view.owner, call, first, previous, current) {
                report_redeclared_variable_type(checker, source, path, token, name, left.types, right.types, previous.text, current.text);
                return;
            }
        }
        let shape = inference_projection(checker, source, checker.type_members, first.start, first.end);
        if call.kind == ExpressionKind.Call && shape.kind == InferenceShapeKind.Array &&
           signature_atom(checker, Span { start: shape.start, end: shape.end }) {
            let result = dictionary_array_call(checker, source, right.view.owner, call, second);
            let element = checker.type_members[shape.start].token;
            if result.element.len > 0 && !spells(source, element, result.element) &&
               (result.missing != TYPE_UNKNOWN || primitive_type(source, element) != TYPE_UNKNOWN ||
                spells(source, element, "unknown")) {
                var previous = Diagnostics {};
                var current = Diagnostics {};
                append_token(source, element, previous.text);
                previous.text.append("[]");
                current.text.append(result.element);
                current.text.append("[]");
                report_redeclared_variable_type(checker, source, path, token, name, left.types, right.types, previous.text, current.text);
                return;
            }
        }
    }
    let inferred = left.initializer >= 0 && right.initializer >= 0 && first.start == first.end && second.start == second.end;
    if inferred && compare_typeof_variables(checker, source, path, token, name, left, right) { return; }
    let text_index, numeric_index, text_class, numeric_class = indexed_variable_union(checker, source, left, right);
    var before = Diagnostics {};
    var after = Diagnostics {};
    if inferred {
        var types: u8[>..] = [];
        let left_count, left_min = variable_signature(checker, source, left, before, types);
        if left_count >= 0 {
            let split = types.len;
            let right_count, right_min = variable_signature(checker, source, right, after, types);
            if right_count >= 0 {
                if left_count != right_count || left_min != right_min || types[..split] != types[split..] {
                    report_redeclared_variable_type(checker, source, path, token, name, left.types, right.types, before.text, after.text);
                }
                return;
            }
        }
        before.text.clear();
        after.text.clear();
    }
    var left_args = Span { start: 0, end: 0 };
    var right_args = Span { start: 0, end: 0 };
    let a, x = describe_variable(checker, source, left, first, before, left_args);
    let b, y = describe_variable(checker, source, right, second, after, right_args);
    if a == VariableKind.Unresolved && b == VariableKind.Instance && text_index >= 0 &&
       (y == text_class || y == numeric_class) {
        append_token(source, checker.type_members[text_index].token, before.text);
        before.text.append(" | ");
        append_token(source, checker.type_members[numeric_index].token, before.text);
        report_redeclared_variable_type(checker, source, path, token, name, left.types, right.types, before.text, after.text);
        return;
    }
    if (a == VariableKind.Constructor && b == VariableKind.Unresolved &&
        enum_record_difference(checker, source, x, right.view.syntax, after)) ||
       (b == VariableKind.Constructor && a == VariableKind.Unresolved &&
        enum_record_difference(checker, source, y, left.view.syntax, before)) {
        report_redeclared_variable_type(checker, source, path, token, name, left.types, right.types, before.text, after.text);
        return;
    }
    if a != b && ((a == VariableKind.Primitive && !definite_primitive(checker, source, left)) ||
                   (b == VariableKind.Primitive && !definite_primitive(checker, source, right))) {
        if (left.types != TYPE_UNKNOWN || left.label.len > 0) && (right.types != TYPE_UNKNOWN || right.label.len > 0) &&
           (left.types != right.types || left.label != right.label) {
            report_redeclared_variable_type(checker, source, path, token, name, left.types, right.types, left.label, right.label);
        }
        return;
    }
    if (a == VariableKind.Instance && b == VariableKind.Record) || (b == VariableKind.Instance && a == VariableKind.Record) { return; }
    if a == VariableKind.Namespace && b == VariableKind.Namespace { return; }
    if a == VariableKind.InstanceArray && b == VariableKind.InstanceArray &&
       (x != y || !distinct_class_arguments(checker, source, x, left_args, right_args)) { return; }
    if a == VariableKind.Unresolved || b == VariableKind.Unresolved ||
       (a == b && (a == VariableKind.Function || a == VariableKind.Record ||
        (a == VariableKind.Instance && !distinct_instances(checker, source, x, y) &&
         (x != y || !distinct_class_arguments(checker, source, x, left_args, right_args))))) {
        check_redeclared_structure(checker, source, path, left.view, right.view, token, name);
        return;
    }
    if a == b && x == y && before.text[..] == after.text[..] { return; }
    report_redeclared_variable_type(checker, source, path, token, name, left.types, right.types, before.text, after.text);
}

// Top-level statements store their var declarations in the local table.
// Link them to ordinary file declarations before resolving identifier reads.
fn merge_file_variables(checker: Checker&, source: const u8[:]) {
    for &declaration, index in checker.declarations {
        if declaration.namespace_owner >= 0 || declaration.class_member || declaration.executable_statement { continue; }
        let callable = !checker.javascript && (declaration.function_declaration || declaration.class_declaration);
        if !callable && !spells(source, declaration.keyword, "var") { continue; }
        let name = module_export_name(checker, source, declaration.name);
        var local = visible_local(checker, name);
        if local < 0 || !checker.local_states[local].file_variable { continue; }
        // A var inside a top-level block shares the file's value scope.
        // Mark each declaration, including repeated vars and overloads.
        if callable {
            checker.values[index].variable_conflicts |= VARIABLE_DUPLICATE;
            while local >= 0 {
                checker.local_states[local].conflict = LocalConflict.Duplicate;
                local = checker.local_states[local].next_variable;
            }
            continue;
        }
        if checker.local_states[local].merged_module >= 0 { continue; }
        if checker.locals[local].name.start < declaration.name.start {
            checker.values[index].earlier_file_local = local as i32;
        } else {
            while local >= 0 {
                checker.local_states[local].merged_module = index as i32;
                local = checker.local_states[local].next_variable;
            }
        }
    }
}

fn variable_write_slot(checker: Checker&, expressions: const Expression[:], local: i64) -> i64 {
    let state .= checker.local_states[local];
    if state.merged_module >= 0 {
        let slot = checker.values[state.merged_module].module_flow_slot as i64;
        return if slot >= 0 && mutable_module_slot(checker, slot) { slot } else { -1 };
    }
    let parameter = state.merged_parameter;
    if parameter >= 0 { return checker.locals.len + parameter; }
    if parameter < -1 { return arrow_flow_slot(checker, expressions, -2 - parameter); }
    return if state.merged_variable >= 0 { state.merged_variable as i64 } else { local };
}

fn check_file_redeclaration(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                            local: i64, module: i64, module_first: bool, token: Token, name: const u8[:]) {
    let span, types, label = local_identity(checker, source, owner, local);
    let declared, text = declared_variable_primitive(checker, source, module);
    let nested = VariableIdentity { view: TypeView { syntax: span, owner: owner },
        initializer: if checker.locals[local].binding_root < 0 { checker.locals[local].initializer } else { -1 },
        types: types, label: label };
    let top = VariableIdentity { view: redeclared_type_view(checker, module),
        initializer: if checker.declarations[module].binding_leaf { -1 } else { checker.declarations[module].initializer },
        types: declared, label: text };
    if module_first { compare_variables(checker, source, path, token, name, top, nested); }
    else { compare_variables(checker, source, path, token, name, nested, top); }
}

fn check_redeclared_local(checker: Checker&, source: const u8[:], path: const u8[:],
                          owner: i64, index: i64, token: Token, name: const u8[:]) {
    let state .= checker.local_states[index];
    if state.merged_module >= 0 {
        check_file_redeclaration(checker, source, path, owner, index, state.merged_module, true, token, name);
        return;
    }
    let a, before, first = local_identity(checker, source, owner, state.merged_variable, state.merged_parameter);
    let b, after, second = local_identity(checker, source, owner, index);
    let initial = if state.merged_variable >= 0 && checker.locals[state.merged_variable].binding_root < 0 {
        checker.locals[state.merged_variable].initializer
    } else if state.merged_parameter >= 0 { checker.parameters[state.merged_parameter].default_value } else { -1 };
    let prior_source = if state.merged_variable >= 0 && checker.locals[state.merged_variable].property_iteration {
        checker.locals[state.merged_variable].iteration_source
    } else { -1 };
    let current = if checker.locals[index].binding_root < 0 { checker.locals[index].initializer } else { -1 };
    compare_variables(checker, source, path, token, name,
        VariableIdentity { view: TypeView { syntax: a, owner: owner }, initializer: initial, types: before, label: first,
                           property_source: prior_source },
        VariableIdentity { view: TypeView { syntax: b, owner: owner }, initializer: current,
                           types: after, label: second,
                           property_source: if checker.locals[index].property_iteration { checker.locals[index].iteration_source } else { -1 } });
}

// Explicit unions keep distinct instance types even when one derives from the other.
// Repetition of the same declaration, however, leaves just one constituent.
fn named_union_identity(checker: Checker&, source: const u8[:], view: TypeView, display: Diagnostics&) -> i64 {
    var tokens: Token[>..<] = [];
    for i in view.syntax.start..view.syntax.end {
        let part .= checker.type_members[i];
        if part.kind != TypeSyntaxKind.Name || part.keyof || part.intersection || part.end != i + 1 ||
           part.base_end != part.end || assignment_type_parameter(checker, source, i, i + 1) >= 0 { return 0; }
        let index = type_view_declaration(checker, source, type_view_slice(view, i, i + 1));
        if index < 0 { return 0; }
        let target .= checker.declarations[index];
        if target.generic_count > 0 || (!target.class_declaration && !target.interface_type) { return 0; }
        tokens.push(part.token);
    }
    sort(tokens) { a, b => compare(object_member_name(source, a), object_member_name(source, b)) < 0 }
    var count = 0;
    for token, i in tokens {
        if i > 0 && object_member_name(source, tokens[i - 1]) == object_member_name(source, token) { continue; }
        if count > 0 { display.text.append(" | "); }
        append_token(source, token, display.text);
        count += 1;
    }
    return count;
}

fn unmatched_union_type(checker: Checker&, source: const u8[:], left: TypeView, right: TypeView,
                        comparison: IdentityComparison&) -> bool {
    for i in left.syntax.start..left.syntax.end {
        var matched = false;
        for j in right.syntax.start..right.syntax.end {
            if comparison.remaining == 0 { return false; }
            if !distinct_types(checker, source, type_view_slice(left, i, i + 1),
                               type_view_slice(right, j, j + 1), comparison, 16) {
                matched = true;
                break;
            }
        }
        if !matched { return true; }
    }
    return false;
}

// A union of signatures retains its outer union even when the signatures have
// identical shapes. Compare the shapes as a set, but display them in source order.
fn signature_union_identity(checker: Checker&, source: const u8[:], syntax: Span,
                            display: Diagnostics&, keys: bool[512]&) -> bool {
    let nodes = checker.type_members;
    let multiple = nodes[syntax.start].end < syntax.end;
    var i = syntax.start;
    while i < syntax.end {
        let next = nodes[i].end;
        if nodes[i].intersection || next <= i || next > syntax.end { return false; }
        var start = i;
        while start < next && nodes[start].kind == TypeSyntaxKind.Group && !nodes[start].keyof &&
              nodes[start].base_end == next { start += 1; }
        if start >= next || nodes[start].keyof || nodes[start].base_end != next { return false; }
        if nodes[start].kind == TypeSyntaxKind.Object { start += 1; }
        if start + 1 >= next { return false; }
        let sig .= nodes[start];
        if sig.kind != TypeSyntaxKind.Function || sig.keyof || sig.end != next || sig.base_end != next { return false; }
        let construct = spells(source, sig.token, "new");
        var types = TYPE_UNKNOWN;
        for k in start + 1..next {
            let item .= nodes[k];
            if item.kind != TypeSyntaxKind.Name || item.intersection || item.keyof || item.end != k + 1 ||
               item.base_end != item.end { return false; }
            let mask = primitive_type(source, item.token);
            if mask == TYPE_UNKNOWN || (mask & (TYPE_NULLISH | TYPE_NEVER)) != 0 { return false; }
            types |= mask;
        }
        // Each signature kind has one slot per possible primitive result mask.
        keys[(types as i64) + (if construct { 256 } else { 0 })] = true;
        if i > syntax.start { display.text.append(" | "); }
        if multiple { display.text.push('('); }
        if construct { display.text.append("new "); }
        display.text.append("() => ");
        append_type(display, types);
        if multiple { display.text.push(')'); }
        i = next;
    }
    return true;
}

// A homomorphic map retains its source parameter even if its value type
// doesn't mention the parameter. Primitive arguments can reduce the map.
fn mapped_variable_label(checker: Checker&, source: const u8[:], view: TypeView, display: Diagnostics&) -> i64 {
    let nodes = checker.type_members;
    let span = view.syntax;
    if span.end != span.start + 2 { return -1; }
    let head .= nodes[span.start];
    let arg .= nodes[span.start + 1];
    if head.kind != TypeSyntaxKind.Generic || head.arguments != 1 || head.keyof ||
       head.end != span.end || head.base_end != span.end || arg.kind != TypeSyntaxKind.Name ||
       arg.keyof || arg.end != span.end || arg.base_end != span.end { return -1; }
    let target = type_view_declaration(checker, source, view);
    if target < 0 { return -1; }
    if !checker.declarations[target].alias { return -1; }
    if spells(source, arg.token, "number") || spells(source, arg.token, "string") || spells(source, arg.token, "never") {
        append_token(source, arg.token, display.text);
    } else {
        if !spells(source, arg.token, "any") && !spells(source, arg.token, "unknown") &&
           !spells(source, arg.token, "boolean") && assignment_type_parameter(checker, source, span.start + 1, span.end) < 0 {
            return -1;
        }
        append_token(source, head.token, display.text);
        display.text.push('<');
        append_token(source, arg.token, display.text);
        display.text.push('>');
    }
    return target;
}

fn homomorphic_key_end(checker: Checker&, source: const u8[:], target: i64) -> i64 {
    let nodes = checker.type_members;
    let alias .= checker.declarations[target];
    let first = alias.type_start;
    if alias.generic_count != 1 || first + 3 >= alias.type_end { return -1; }
    let map .= nodes[first];
    let key .= nodes[first + 1];
    let keys .= nodes[first + 2];
    let param = nodes[alias.generic_start].token;
    if map.kind != TypeSyntaxKind.Mapped || map.keyof || map.end != alias.type_end || map.base_end != map.end ||
       key.kind != TypeSyntaxKind.MappedKey || keys.kind != TypeSyntaxKind.Name || !keys.keyof ||
       keys.end != first + 3 || !spells(source, keys.token, source[param.start..param.end]) { return -1; }
    var close = scan(source, keys.token.end);
    if spells(source, close, "as") {
        let rename = scan(source, close.end);
        if !spells(source, rename, source[key.token.start..key.token.end]) { return -1; }
        close = scan(source, rename.end);
    }
    if !spells(source, close, "]") { return -1; }
    return close.end;
}

fn check_redeclared_structure(checker: Checker&, source: const u8[:], path: const u8[:],
                             a: TypeView, b: TypeView, token: Token, name: const u8[:]) {
    if a.syntax.start >= a.syntax.end || b.syntax.start >= b.syntax.end { return; }
    var comparison = IdentityComparison {};
    var before = Diagnostics {};
    var after = Diagnostics {};
    let mapped = mapped_variable_label(checker, source, a, before);
    if mapped >= 0 {
        let end = homomorphic_key_end(checker, source, mapped);
        if end >= 0 && mapped_variable_label(checker, source, b, after) == mapped {
            let modifier = scan(source, end);
            // An optional map of unknown has no required keys. A later
            // open map can satisfy that declaration. The syntax node
            // records the question mark even when '-?' removes optionality.
            if (spells(source, modifier, "?") || spells(source, modifier, "+")) &&
               spells(source, checker.type_members[a.syntax.start + 1].token, "unknown") &&
               (spells(source, checker.type_members[b.syntax.start + 1].token, "any") ||
                assignment_type_parameter(checker, source, b.syntax.start + 1, b.syntax.end) >= 0) { return; }
            if before.text[..] != after.text[..] {
                report_redeclared_variable_type(checker, source, path, token, name, TYPE_UNKNOWN, TYPE_UNKNOWN, before.text, after.text);
            }
            return;
        }
        before.text.clear();
        after.text.clear();
    }
    if checker.type_members[a.syntax.start].end < a.syntax.end || checker.type_members[b.syntax.start].end < b.syntax.end {
        let x = named_union_identity(checker, source, a, before);
        let y = named_union_identity(checker, source, b, after);
        if x > 0 && y > 0 {
            if before.text[..] != after.text[..] && ((x == 1) != (y == 1) ||
               unmatched_union_type(checker, source, a, b, comparison) || unmatched_union_type(checker, source, b, a, comparison)) {
                report_redeclared_variable_type(checker, source, path, token, name, TYPE_UNKNOWN, TYPE_UNKNOWN, before.text, after.text);
            }
            return;
        }
        before.text.clear();
        after.text.clear();
        var left: bool[512] = [false; 512];
        var right: bool[512] = [false; 512];
        if signature_union_identity(checker, source, a.syntax, before, left) &&
           signature_union_identity(checker, source, b.syntax, after, right) {
            if checker.type_members[a.syntax.start].end == a.syntax.end ||
               checker.type_members[b.syntax.start].end == b.syntax.end || left[..] != right[..] {
                report_redeclared_variable_type(checker, source, path, token, name, TYPE_UNKNOWN, TYPE_UNKNOWN, before.text, after.text);
            }
            return;
        }
        before.text.clear();
        after.text.clear();
    }
    if !distinct_types(checker, source, a, b, comparison, 16) { return; }
    if append_identity_type(checker, source, a, before) && append_identity_type(checker, source, b, after) {
        report_redeclared_variable_type(checker, source, path, token, name, TYPE_UNKNOWN, TYPE_UNKNOWN, before.text, after.text);
    }
}

fn different_parameter_types(checker: Checker&, source: const u8[:], owner: i64, a: Span, b: Span) -> bool {
    // A constraint or default supplied in just one declaration is shared.
    if a.start >= a.end || b.start >= b.end { return false; }
    let members = checker.type_members;
    var comparison = IdentityComparison {};
    let left = resolve_type_view(checker, source, TypeView { syntax: a, owner: owner }, comparison.bindings);
    let right = resolve_type_view(checker, source, TypeView { syntax: b, owner: owner }, comparison.bindings);
    let x = left.syntax;
    let y = right.syntax;
    if x.start >= x.end || y.start >= y.end { return false; }
    if primitive_constraint(source, members, x.start, x.end) && primitive_constraint(source, members, y.start, y.end) {
        var first = TYPE_UNKNOWN;
        var second = TYPE_UNKNOWN;
        for index in x.start..x.end { first |= primitive_type(source, members[index].token); }
        for index in y.start..y.end { second |= primitive_type(source, members[index].token); }
        return first != second;
    }
    let kind = members[x.start].kind;
    if kind == members[y.start].kind && (kind == TypeSyntaxKind.Function || kind == TypeSyntaxKind.Object ||
       kind == TypeSyntaxKind.GenericFunction) {
        return distinct_types(checker, source, left, right, comparison, 16);
    }
    if x.end - x.start != y.end - y.start { return true; }
    for offset in x.end - x.start {
        let l .= members[x.start + offset];
        let r .= members[y.start + offset];
        if l.kind != r.kind || l.keyof != r.keyof || l.intersection != r.intersection ||
           object_member_name(source, l.token) != object_member_name(source, r.token) { return true; }
    }
    return false;
}

// Repeated infer declarations share a type parameter within one extends
// clause. Omitted constraints inherit the first explicit constraint.
fn check_infer_constraints(checker: Checker&, source: const u8[:], path: const u8[:], conditional: i64, end: i64) {
    let nodes = checker.type_members;
    for i in conditional + 1..end {
        if nodes[i].kind != TypeSyntaxKind.Infer || nodes[i].conditional_start != conditional { continue; }
        let token = nodes[i + 1].token;
        let name = source[token.start..token.end];
        var bound = Span { start: 0, end: 0 };
        var conflict = false;
        var count = 0;
        for j in conditional + 1..end {
            let item .= nodes[j];
            if item.kind != TypeSyntaxKind.Infer || item.conditional_start != conditional ||
               !spells(source, nodes[j + 1].token, name) { continue; }
            if j < i { break; }
            count += 1;
            let next = Span { start: j + 2, end: item.base_end };
            if next.start >= next.end { continue; }
            if bound.start == bound.end {
                bound = next;
                // The effective constraint for explicit any is unknown.
                let resolved = contextual_type_span(checker, source, next.start, next.end);
                conflict = resolved.start + 1 == resolved.end && spells(source, nodes[resolved.start].token, "any");
            } else if different_parameter_types(checker, source, checker.type_owner, bound, next) {
                conflict = true;
            }
        }
        if count < 2 || !conflict { continue; }
        for j in i..end {
            if nodes[j].kind != TypeSyntaxKind.Infer || nodes[j].conditional_start != conditional { continue; }
            let declaration = nodes[j + 1].token;
            if !spells(source, declaration, name) { continue; }
            seek_diagnostic(checker, source, declaration.start);
            report_name_error(checker.diagnostics, path, checker.position, name, 2838);
            checker.failed = true;
        }
    }
}

struct MergedParameter {
    constraint: Span,
    fallback: Span,
}

fn parameter_constraint(checker: Checker&, index: i64) -> Span {
    if checker.merged_parameters.count > 0 {
        let merged = get(checker.merged_parameters, index);
        if merged != null { return merged.constraint; }
    }
    return Span { start: index + 1, end: checker.type_members[index].base_end };
}

// A parameter used as a default is checked through its constraint. In
// the other direction the default must work for every instantiation.
fn check_parameter_fallback(checker: Checker&, source: const u8[:], path: const u8[:], first: i64, at: i64) {
    let nodes = checker.type_members;
    let bound = parameter_constraint(checker, at);
    let fallback = Span { start: nodes[at].base_end, end: nodes[at].end };
    if bound.start >= bound.end || !signature_atom(checker, fallback) { return; }
    let token = nodes[fallback.start].token;
    let primitive = primitive_type(source, token);
    let input = primitive == TYPE_UNKNOWN;
    if input && !primitive_constraint(source, nodes, bound.start, bound.end) { return; }
    if !input && (!signature_atom(checker, bound) || primitive == TYPE_NEVER) { return; }
    let name = object_member_name(source, if input { token } else { nodes[bound.start].token });
    let previous = find_type_parameter(nodes, source, name, first, at);
    if previous < 0 { return; }
    let prior = parameter_constraint(checker, previous);
    if prior.start < prior.end && !primitive_constraint(source, nodes, prior.start, prior.end) { return; }
    let constraint = resolve_annotation(checker, source, checker.declarations, nodes, prior.start, prior.end);
    let target = if input { resolve_annotation(checker, source, checker.declarations, nodes, bound.start, bound.end) }
                 else { TYPE_UNKNOWN };
    if input && (target == TYPE_UNKNOWN || (constraint != TYPE_UNKNOWN &&
       assignable(constraint, target, checker.strict_null_checks))) { return; }
    seek_diagnostic(checker, source, token.start);
    let message = checker.diagnostics;
    append_diagnostic_position(message, path, checker.position);
    message.text.append("TS2344: Type '");
    if input { message.text.append(name); } else { append_type(message, primitive); }
    message.text.append("' does not satisfy the constraint '");
    if input { append_type(message, target); } else { message.text.append(name); }
    message.text.append("'.\n");
    if !input {
        var display = Diagnostics {};
        if constraint != TYPE_UNKNOWN && assignable(primitive, constraint, checker.strict_null_checks) {
            append_type(display, constraint);
        }
        append_parameter_mismatch(message, primitive_name(primitive), name, display.text);
    } else if constraint != TYPE_UNKNOWN {
        message.text.append("  Type '");
        append_type(message, constraint);
        message.text.append("' is not assignable to type '");
        append_type(message, target);
        message.text.append("'.\n");
        append_union_mismatch(message, constraint, target, false, "", "  ");
    }
    checker.failed = true;
}

fn check_dependent_defaults(checker: Checker&, source: const u8[:], path: const u8[:], declaration: const Declaration&) {
    let nodes = checker.type_members;
    let parameters = Span { start: declaration.generic_start, end: declaration.generic_end };
    var at = parameters.start;
    var ordinal = 0;
    while at < parameters.end {
        let parameter .= nodes[at];
        if parameter.base_end < parameter.end {
            let value .= nodes[parameter.base_end];
            // A reference to the enclosing type only needs this default
            // when its arity is valid and it omits the current argument.
            if (declaration.alias || declaration.class_declaration) &&
               (value.kind == TypeSyntaxKind.Name || value.kind == TypeSyntaxKind.Generic) &&
               value.arguments <= ordinal && value.arguments >= required_type_arguments(nodes, parameters) &&
               spells(source, value.token, object_member_name(source, declaration.name)) &&
               !type_parameter_in(nodes, source, object_member_name(source, value.token), parameters.start, parameters.end) {
                seek_diagnostic(checker, source, value.token.start);
                append_diagnostic_position(checker.diagnostics, path, checker.position);
                checker.diagnostics.text.append("TS2716: Type parameter '");
                append_token(source, parameter.token, checker.diagnostics.text);
                checker.diagnostics.text.append("' has a circular default.\n");
                checker.failed = true;
            } else if at > parameters.start {
                check_parameter_fallback(checker, source, path, parameters.start, at);
            }
        }
        at = parameter.end;
        ordinal += 1;
    }
}

fn merge_parameter_group(checker: Checker&, source: const u8[:], group: const i64[:]) {
    var longest = group[0];
    var shortest = checker.declarations[longest].generic_count;
    var interfaces = false;
    for index in group {
        let part .= checker.declarations[index];
        interfaces = interfaces || part.interface_type;
        if part.generic_count > checker.declarations[longest].generic_count { longest = index; }
        if part.generic_count < shortest { shortest = part.generic_count; }
    }
    let maximum = checker.declarations[longest].generic_count;
    if !interfaces || maximum == 0 { return; }
    var parameters: i64[>..] = [];
    for index in group { parameters.push(checker.declarations[index].generic_start); }
    var required = 0;
    var conflict = false;
    for ordinal in maximum {
        var constraint = Span { start: 0, end: 0 };
        var fallback = Span { start: 0, end: 0 };
        var name = Span { start: 0, end: 0 };
        for index, slot in group {
            if ordinal >= checker.declarations[index].generic_count { continue; }
            let at = parameters[slot];
            let node .= checker.type_members[at];
            let bound = Span { start: at + 1, end: node.base_end };
            let value = Span { start: node.base_end, end: node.end };
            if (name.start < name.end && !spells(source, node.token, source[name.start..name.end])) ||
               different_parameter_types(checker, source, index, constraint, bound) ||
               different_parameter_types(checker, source, index, fallback, value) { conflict = true; }
            name = Span { start: node.token.start, end: node.token.end };
            if bound.start < bound.end { constraint = bound; }
            if value.start < value.end { fallback = value; }
        }
        // The group is in reverse source order. TypeScript uses the first
        // explicit constraint and default, including on later declarations.
        for index, slot in group {
            if ordinal >= checker.declarations[index].generic_count { continue; }
            let at = parameters[slot];
            insert(checker.merged_parameters, at, MergedParameter { constraint: constraint, fallback: fallback });
            parameters[slot] = checker.type_members[at].end;
        }
        if fallback.start == fallback.end { required = ordinal + 1; }
    }
    for index in group {
        checker.alias_states[index].parameter_source = longest as i32;
        checker.alias_states[index].merged_required = required as i32;
        if conflict || shortest < required { checker.alias_states[index].merge_error = 2428; }
    }
}

fn property_literal_union(checker: Checker&, source: const u8[:], span: Span, display: Diagnostics&) {
    let kind = checker.type_members[span.start].token.kind;
    if kind != TokenKind.Number && kind != TokenKind.String { return; }
    var tokens: Token[>..<] = [];
    for i in span.start..span.end {
        let part .= checker.type_members[i];
        if part.kind != TypeSyntaxKind.Name || part.end != i + 1 || part.intersection || part.keyof ||
           part.token.kind != kind || (kind == TokenKind.Number && tuple_index_position(source, part.token) < 0) { return; }
        tokens.push(part.token);
    }
    if kind == TokenKind.String { append_sorted_string_literals(source, tokens, display); return; }
    sort(tokens) { a, b => tuple_index_position(source, a) < tuple_index_position(source, b) }
    var previous = -1;
    for token in tokens {
        let number = tuple_index_position(source, token);
        if number == previous { continue; }
        if previous >= 0 { display.text.append(" | "); }
        append_numeric_or_literal(source, token, false, display);
        previous = number;
    }
}

fn describe_repeated_property(checker: Checker&, source: const u8[:], index: i64, owner: i64,
                              display: Diagnostics&) -> bool {
    let field .= checker.type_members[index];
    let span = Span { start: index + 1, end: field.end };
    if span.start >= span.end { return false; }
    let node .= checker.type_members[span.start];
    if node.kind == TypeSyntaxKind.ImplicitAny { display.text.append("any"); return true; }
    // TS2717 compares property reads, including undefined for optional properties.
    let optional = field.optional && checker.strict_null_checks;
    if signature_atom(checker, span) {
        let token = node.token;
        if spells(source, token, "any") || spells(source, token, "unknown") {
            append_token(source, token, display.text);
            return true;
        }
        let generics = if owner >= 0 { Span { start: checker.declarations[owner].generic_start,
                                               end: checker.declarations[owner].generic_end } }
                       else { Span { start: 0, end: 0 } };
        if spells(source, token, "object") || spells(source, token, "symbol") ||
           type_parameter_index(source, checker.type_members, generics, span) >= 0 {
            append_token(source, token, display.text);
        } else if primitive_type(source, token) == TYPE_UNKNOWN {
            append_assignment_literal(source, token, display);
        }
    } else if span.start + 1 < span.end {
        property_literal_union(checker, source, span, display);
    }
    if display.text.len == 0 {
        var types = resolve_annotation(checker, source, checker.declarations, checker.type_members, span.start, span.end);
        if types != TYPE_UNKNOWN {
            if optional { types = union_types(types, TYPE_UNDEFINED); }
            append_type(display, types);
            return true;
        }
        if node.kind != TypeSyntaxKind.Object && !assignment_array_type(checker, source, span.start, span.end).array {
            return false;
        }
        if !append_jsx_prop_annotation(checker, source, checker.declarations, span, false, display) { return false; }
    }
    if optional { display.text.append(" | undefined"); }
    return true;
}

fn check_property_redeclaration(checker: Checker&, source: const u8[:], path: const u8[:],
                                previous: i64, current: i64, owner: i64 = -1) {
    var before = Diagnostics {};
    var after = Diagnostics {};
    if !describe_repeated_property(checker, source, previous, owner, before) ||
       !describe_repeated_property(checker, source, current, owner, after) ||
       before.text[..] == after.text[..] { return; }
    let first .= checker.type_members[previous];
    let next .= checker.type_members[current];
    if first.optional == next.optional &&
       !different_parameter_types(checker, source, owner, Span { start: previous + 1, end: first.end },
                                  Span { start: current + 1, end: next.end }) { return; }
    let token = resolved_property_label(source, next);
    seek_diagnostic(checker, source, token.start);
    report_repeated_property(checker.diagnostics, path, checker.position, source[token.start..token.end],
                             TYPE_UNKNOWN, TYPE_UNKNOWN, before.text, after.text);
    checker.failed = true;
}

struct MergedMemberKinds {
    method: i64 = -1,
    property: i64 = -1,
}

fn check_merged_member_kinds(checker: Checker&, source: const u8[:], path: const u8[:], group: const i64[:]) {
    var kinds = HashTable<const u8[:], MergedMemberKinds> {};
    var names: Token[>..] = [];
    var bytes: u8[>..] = [];
    for offset in group.len {
        let owner = group[group.len - 1 - offset];
        let part .= checker.declarations[owner];
        if !part.interface_type { continue; }
        var next = interface_heritage_end(checker.type_members, part.type_start, part.type_end);
        while next < part.type_end {
            let index = next;
            let field .= checker.type_members[index];
            next = field.end;
            if field.kind != TypeSyntaxKind.ObjectProperty || field.object_accessor != 0 { continue; }
            let token = type_property_token(source, field);
            var separator = scan(source, token.end);
            if spells(source, separator, "?") { separator = scan(source, separator.end); }
            let method = spells(source, separator, "(") || spells(source, separator, "<");
            if !method && !spells(source, separator, ":") &&
               !(index + 1 < field.end && checker.type_members[index + 1].kind == TypeSyntaxKind.ImplicitAny) { continue; }
            let name, symbol = member_binding_key(source, token, bytes);
            if symbol { continue; }
            names.push(token);
            let kind: MergedMemberKinds& = get_or_insert(kinds, name, MergedMemberKinds {});
            if method {
                if kind.method < 0 { kind.method = owner; }
                continue;
            }
            if kind.property < 0 { kind.property = owner; }
        }
    }
    // Include all overloads that preceded a conflicting property declaration.
    for token in names {
        let name, _ = member_binding_key(source, token, bytes);
        let kind = get(kinds, name);
        if kind == null || kind.method < 0 || kind.property < 0 || kind.method == kind.property { continue; }
        seek_diagnostic(checker, source, token.start);
        report_name_error(checker.diagnostics, path, checker.position, source[token.start..token.end], 2300);
        checker.failed = true;
    }
}

struct MergedProperty {
    first: i64 = -1,
    owner: i64 = -1,
    modifiers: PropertyModifiers = PropertyModifiers {},
}

fn check_merged_modifiers(checker: Checker&, source: const u8[:], path: const u8[:],
                          fields: HashTable<const u8[:], MergedProperty>&, owner: i64, token: Token, flags: u8) {
    let name = object_member_name(source, token);
    let binding: MergedProperty& = get_or_insert(fields, name, MergedProperty {});
    // Duplicates inside one declaration are checked by the parser.
    if binding.owner == owner { return; }
    if binding.owner < 0 { binding.owner = owner; }
    else if !checker.declarations[binding.owner].interface_type && !checker.declarations[owner].interface_type { return; }
    let original, conflict = conflicting_modifiers(binding.modifiers, token.start, flags);
    if !conflict { return; }
    let first = binding.modifiers.start;
    for position in [first, token.start] {
        if position == first && !original { continue; }
        seek_diagnostic(checker, source, position);
        report_grammar_issue(checker.diagnostics, path, checker.position, source,
                             GrammarIssue { start: position, code: 2687, first_name: first });
    }
    checker.failed = true;
}

fn check_merged_properties(checker: Checker&, source: const u8[:], path: const u8[:], group: const i64[:],
                           merged: HashTable<i64, bool>&) {
    var fields = HashTable<const u8[:], MergedProperty> {};
    for offset in group.len {
        let owner = group[group.len - 1 - offset];
        let part .= checker.declarations[owner];
        if part.class_declaration {
            for &member in checker.declarations[owner + 1..owner + 1 + part.class_member_count] {
                if member.static_member || member.static_block || member.computed_key >= 0 { continue; }
                if !member.function_declaration {
                    let flags = class_field_modifiers(source, member.statement_start, member.name);
                    check_merged_modifiers(checker, source, path, fields, owner, member.name, flags);
                } else if is_constructor(source, member) {
                    for &parameter in checker.parameters[member.parameter_start..member.parameter_end] {
                        if !parameter.property || parameter.binding >= 0 { continue; }
                        let flags = class_field_modifiers(source, parameter.property_start, parameter.name);
                        check_merged_modifiers(checker, source, path, fields, owner, parameter.name, flags);
                    }
                }
            }
            continue;
        }
        var next = interface_heritage_end(checker.type_members, part.type_start, part.type_end);
        while next < part.type_end {
            let index = next;
            let field .= checker.type_members[index];
            next = field.end;
            if field.kind != TypeSyntaxKind.ObjectProperty || field.object_accessor != 0 { continue; }
            let token = type_property_token(source, field);
            var separator = scan(source, token.end);
            if spells(source, separator, "?") { separator = scan(source, separator.end); }
            if !spells(source, separator, ":") &&
               !(index + 1 < field.end && checker.type_members[index + 1].kind == TypeSyntaxKind.ImplicitAny) { continue; }
            var flags: u8 = if field.optional { 1 } else { 0 };
            if field.readonly_property { flags |= 2; }
            check_merged_modifiers(checker, source, path, fields, owner, token, flags);
            let name = object_member_name(source, token);
            let binding: MergedProperty& = get_or_insert(fields, name, MergedProperty {});
            if binding.first < 0 { binding.first = index; continue; }
            if binding.first >= part.type_start { continue; }
            insert(merged, index, true);
            check_property_redeclaration(checker, source, path, binding.first, index, owner);
        }
    }
}

// Bind constant identifier keys after ordinary names. The first declaration
// supplies the duplicate label, but TS2717 quotes the later field's spelling.
fn resolved_property_literal(checker: Checker&, source: const u8[:], field: const TypeSyntax&) -> Token {
    if field.kind == TypeSyntaxKind.ObjectProperty { return field.token; }
    if field.kind != TypeSyntaxKind.ComputedProperty || field.arguments <= 0 ||
       field.token.kind != TokenKind.Identifier { return default<Token>(); }
    let close = scan(source, field.token.end);
    if !spells(source, close, "]") { return default<Token>(); }
    let origin = get(checker.symbols, object_member_name(source, field.token));
    if origin == null { return default<Token>(); }
    let decl .= checker.declarations[origin];
    if !spells(source, decl.keyword, "const") || decl.type_start != decl.type_end ||
       decl.initializer < 0 || decl.namespace_owner >= 0 { return default<Token>(); }
    let value .= checker.expressions[ungroup(checker.expressions, decl.initializer)];
    if value.kind != ExpressionKind.Leaf || (value.token.kind != TokenKind.String && value.token.kind != TokenKind.Number) {
        return default<Token>();
    }
    return value.token;
}

fn resolved_property_label(source: const u8[:], field: const TypeSyntax&) -> Token {
    var label = type_property_token(source, field);
    if field.kind == TypeSyntaxKind.ComputedProperty && spells(source, label, "[") {
        let close = scan(source, field.token.end);
        if spells(source, close, "]") { label.end = close.end; }
    }
    return label;
}

fn check_late_properties(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64) {
    let part .= checker.declarations[owner];
    let members = checker.type_members;
    let first = interface_heritage_end(members, part.type_start, part.type_end);
    if first >= part.type_end || members[first].end == part.type_end { return; }
    var cursor = first;
    while cursor < part.type_end && members[cursor].kind != TypeSyntaxKind.ComputedProperty {
        cursor = members[cursor].end;
    }
    if cursor == part.type_end { return; }
    var seen = HashTable<const u8[:], PropertyBinding> {};
    var bytes: u8[>..] = [];
    for late in [false, true] {
        cursor = first;
        while cursor < part.type_end {
            let index = cursor;
            let field .= members[index];
            cursor = field.end;
            if field.object_accessor != 0 || (field.kind == TypeSyntaxKind.ComputedProperty) != late { continue; }
            let key = resolved_property_literal(checker, source, field);
            if key.kind == TokenKind.End { continue; }
            let token = resolved_property_label(source, field);
            var sep = scan(source, token.end);
            if spells(source, sep, "?") { sep = scan(source, sep.end); }
            if !spells(source, sep, ":") { continue; }
            let name, _ = member_binding_key(source, key, bytes);
            let binding: PropertyBinding& = get_or_insert(seen, name, PropertyBinding { first: index });
            if binding.first == index { continue; }
            if late {
                let prior = resolved_property_label(source, members[binding.first]);
                let label = source[prior.start..prior.end];
                if !binding.duplicate { export_error(checker, source, path, prior.start, label, 2300); }
                export_error(checker, source, path, token.start, label, 2300);
                check_property_redeclaration(checker, source, path, binding.first, index, owner);
            }
            binding.duplicate = true;
        }
    }
}

fn merge_interface_declarations(checker: Checker&, source: const u8[:], path: const u8[:],
                                merged: HashTable<i64, bool>&) {
    var heads = HashTable<const u8[:], i64> {};
    var previous: i64[>..<] = [];
    for &part, index in checker.declarations {
        if (!part.interface_type && !part.class_declaration) || part.anonymous || part.default_export ||
           part.global_augmentation { continue; }
        let name = source[part.name.start..part.name.end];
        if part.interface_type && part.namespace_owner < 0 { check_late_properties(checker, source, path, index); }
        let head: i64& = get_or_insert(heads, name, -1);
        if head >= 0 {
            if previous.len == 0 { previous.resize(checker.declarations.len, -1); }
            previous[index] = head;
        }
        head = index;
    }
    if previous.len == 0 { return; }
    var group: i64[>..] = [];
    for &entry in heads.slots {
        if entry.tag == 0 { continue; }
        var head = entry.value;
        while head >= 0 && previous[head] >= 0 {
            let part .= checker.declarations[head];
            group.resize(0, 0);
            group.push(head);
            var tail = head;
            var prior = previous[head];
            while prior >= 0 {
                let other .= checker.declarations[prior];
                if part.namespace_owner == other.namespace_owner || (part.exported && other.exported &&
                   same_namespace_scope(source, checker.declarations, part.namespace_owner, other.namespace_owner)) {
                    group.push(prior);
                    previous[tail] = previous[prior];
                } else { tail = prior; }
                prior = previous[prior];
            }
            if group.len > 1 {
                merge_parameter_group(checker, source, group);
                check_merged_member_kinds(checker, source, path, group);
                check_merged_properties(checker, source, path, group, merged);
            }
            head = previous[head];
        }
    }
}
