// Recognize a factory whose instance copies a type argument, or a property
// of that argument, directly or through { [K in keyof T]: T[K] }.
fn factory_instance_argument(checker: Checker&, source: const u8[:], call: const Expression&,
                             text: const u8[:], nodes: const TypeSyntax[:], generics: Span, first: i64) -> Span {
    let empty = Span { start: 0, end: 0 };
    var at = first;
    let part .= nodes[first];
    if part.kind == TypeSyntaxKind.Mapped {
        if first + 6 > part.end || nodes[first + 1].optional { return empty; }
        at += 2;
        let value = nodes[at].end;
        if !nodes[at].keyof || value <= at || value + 3 > part.end || nodes[value].keyof ||
           nodes[value].end != part.end || part.end != value + (value - at) + 2 ||
           nodes[part.end - 2].kind != TypeSyntaxKind.IndexSuffix ||
           nodes[part.end - 1].kind != TypeSyntaxKind.Name ||
           !spells(text, nodes[part.end - 1].token, object_member_name(text, nodes[first + 1].token)) { return empty; }
        for offset in value - at {
            let token = nodes[at + offset].token;
            if nodes[at + offset].kind != nodes[value + offset].kind ||
               !spells(text, nodes[value + offset].token, text[token.start..token.end]) { return empty; }
        }
    } else if part.keyof { return empty; }
    let root .= nodes[at];
    if root.kind != TypeSyntaxKind.Name || root.base_end != at + 1 { return empty; }
    var parameter = generics.start;
    var ordinal = 0;
    while parameter < generics.end {
        if spells(text, nodes[parameter].token, text[root.token.start..root.token.end]) { break; }
        parameter = nodes[parameter].end;
        ordinal += 1;
    }
    if parameter >= generics.end { return empty; }
    let argument = explicit_call_type_argument(checker.type_members, call, ordinal);
    if argument.start >= argument.end || root.end == at + 1 { return argument; }
    if root.end != at + 3 || nodes[at + 1].kind != TypeSyntaxKind.IndexSuffix ||
       nodes[at + 2].token.kind != TokenKind.String { return empty; }
    let key = object_member_name(text, nodes[at + 2].token);
    let start, end = property_annotation_named(checker, source, checker.declarations, key, argument.start, argument.end);
    return Span { start: start, end: end };
}

// In make("kind")<Fields>, the tag is inferred by the outer call and the
// payload is supplied to the returned constructor. Resolve both scopes before
// publishing a discriminator for an intersection like { kind: K } & Readonly<F>.
fn tagged_constructor_projection(checker: Checker&, source: const u8[:], part: const Declaration&) -> ValuePropertyProjection {
    let empty = ValuePropertyProjection { name: Span { start: 0, end: 0 } };
    let call .= checker.expressions[ungroup(checker.expressions, part.initializer)];
    if call.kind != ExpressionKind.Call || call.construct || call.optional || call.spread_arguments ||
       call.type_arguments != 0 || call.alternate != 1 { return empty; }
    let factory, _ = class_factory_import(checker, source, call.left);
    let file = declaration_source_index(checker, factory.value_origin);
    if file < 0 { return empty; }
    let declaration .= checker.all_declarations[factory.value_origin];
    let nodes = declared_type_members(checker, file);
    let text = declared_type_source(checker, file);
    var view = DeclaredType { file: file, syntax: Span { start: declaration.type_start, end: declaration.type_end } };
    if view.syntax.start >= view.syntax.end || nodes[view.syntax.start].kind != TypeSyntaxKind.GenericFunction ||
       nodes[view.syntax.start].end != view.syntax.end || spells(text, nodes[view.syntax.start].token, "new") { return empty; }
    let outer = declared_signature_annotation(checker, view);
    let key = outer.generics.start;
    let arg = outer.parameters.start;
    if outer.generic_count != 1 || outer.parameters.end != arg + 2 || nodes[arg + 1].kind != TypeSyntaxKind.Name ||
       !spells(text, nodes[arg + 1].token, object_member_name(text, nodes[key].token)) ||
       (!nodes[key].const_parameter && (nodes[key].base_end != key + 2 || !spells(text, nodes[key + 1].token, "string"))) {
        return empty;
    }
    view.syntax = outer.returns;
    if view.syntax.start >= view.syntax.end || nodes[view.syntax.start].kind != TypeSyntaxKind.GenericFunction ||
       nodes[view.syntax.start].end != view.syntax.end || !spells(text, nodes[view.syntax.start].token, "new") { return empty; }
    let inner = declared_signature_annotation(checker, view);
    if inner.generic_count != 1 { return empty; }
    let payload = object_member_name(text, nodes[inner.generics.start].token);
    if spells(text, nodes[key].token, payload) { return empty; }
    var result = empty;
    var fields = false;
    var i = inner.returns.start;
    while i < inner.returns.end {
        let item .= nodes[i];
        if (i > inner.returns.start && !item.intersection) || item.end <= i || item.end > inner.returns.end { return empty; }
        if item.kind == TypeSyntaxKind.Object && item.end == i + 3 && nodes[i + 1].kind == TypeSyntaxKind.ObjectProperty &&
           !nodes[i + 1].optional && nodes[i + 2].kind == TypeSyntaxKind.Name && !nodes[i + 2].keyof &&
           spells(text, nodes[i + 2].token, object_member_name(text, nodes[key].token)) {
            result.tag_name = projected_member_span(checker.parsed_files[file].source.start, nodes[i + 1].token);
            result.readonly_fields = nodes[i + 1].readonly_property;
            result.tag_argument = 0;
            result.literal_tag = true;
        } else if !item.keyof && ((item.kind == TypeSyntaxKind.Name && item.end == i + 1 && spells(text, item.token, payload)) ||
                  (item.kind == TypeSyntaxKind.Generic && item.end == i + 2 && spells(text, item.token, "Readonly") &&
                   nodes[i + 1].kind == TypeSyntaxKind.Name && !nodes[i + 1].keyof && spells(text, nodes[i + 1].token, payload))) {
            fields = true;
        }
        i = item.end;
    }
    return if fields { result } else { empty };
}

fn factory_instance_record(checker: Checker&, source: const u8[:], index: i64) -> Span, bool {
    let empty = Span { start: 0, end: 0 };
    let expressions = checker.expressions;
    let heritage .= expressions[ungroup(expressions, index)];
    if heritage.kind != ExpressionKind.Call || heritage.construct { return empty, false; }
    let curried = heritage.type_arguments == 0;
    let call = if curried { expressions[ungroup(expressions, heritage.left)] } else { heritage };
    if call.kind != ExpressionKind.Call || call.construct || call.type_arguments == 0 { return empty, false; }
    let factory, _ = class_factory_import(checker, source, call.left);
    var origin = factory.value_origin;
    let target .= expressions[ungroup(expressions, call.left)];
    if origin < 0 && target.kind == ExpressionKind.Leaf {
        let local = get(checker.symbols, source[target.token.start..target.token.end]);
        if local != null { origin = checker.declaration_base + local; }
    }
    let file = declaration_source_index(checker, origin);
    if file < 0 { return empty, false; }
    let declaration .= checker.all_declarations[origin];
    let nodes = declared_type_members(checker, file);
    let text = declared_type_source(checker, file);
    var generics = Span { start: declaration.generic_start, end: declaration.generic_end };
    var view = DeclaredType { file: file, syntax: Span { start: declaration.type_start, end: declaration.type_end } };
    let calls = (if curried { 1 } else { 0 }) + (if declaration.function_declaration { 0 } else { 1 });
    for level in 0..calls + 1 {
        if view.syntax.start >= view.syntax.end { return empty, false; }
        let node .= nodes[view.syntax.start];
        if node.end != view.syntax.end || node.base_end != node.end ||
           (node.kind != TypeSyntaxKind.Function && node.kind != TypeSyntaxKind.GenericFunction) ||
           spells(text, node.token, "new") != (level == calls) { return empty, false; }
        let signature = declared_signature_annotation(checker, view);
        if level == 0 && !declaration.function_declaration { generics = signature.generics; }
        view.syntax = signature.returns;
    }
    var first = view.syntax.start;
    var selected = empty;
    while first < view.syntax.end {
        let part .= nodes[first];
        if (first > view.syntax.start && !part.intersection) || part.end <= first || part.end > view.syntax.end {
            return empty, false;
        }
        let argument = factory_instance_argument(checker, source, call, text, nodes, generics, first);
        if argument.start < argument.end {
            if selected.start < selected.end { return empty, false; }
            selected = argument;
        }
        first = part.end;
    }
    if selected.start >= selected.end { return empty, false; }
    let actual = contextual_type_span(checker, source, selected.start, selected.end);
    if actual.start >= actual.end || checker.type_members[actual.start].kind != TypeSyntaxKind.Object ||
       checker.type_members[actual.start].end != actual.end { return empty, false; }
    return actual, nodes[view.syntax.start].end == view.syntax.end;
}

fn class_contract_type(checker: Checker&, source: const u8[:], index: i64) -> u8, bool {
    let field .= checker.all_declarations[index];
    if !field.function_declaration { return class_field_primitive(checker, source, index), false; }
    let method = field.accessor == 0;
    if field.parameter_start != field.parameter_end || field.generator || field.async_function ||
       field.generic_count != 0 { return TYPE_UNKNOWN, method; }
    if field.type_start < field.type_end {
        return ambient_primitive_type(source, checker.type_members, field.type_start, field.type_end), method;
    }
    if field.body < 0 { return TYPE_UNKNOWN, method; }
    if checker.statements[field.body].child < 0 { return TYPE_VOID, method; }
    let returned = sole_block_return(checker, field.body);
    if returned < 0 { return TYPE_UNKNOWN, method; }
    let result .= checker.expressions[ungroup(checker.expressions, returned)];
    if method && result.kind == ExpressionKind.TypeAssertion && result.type_start + 1 < result.type_end {
        let members = checker.type_members;
        let types = ambient_primitive_type(source, members, result.type_start, result.type_end);
        if types != TYPE_UNKNOWN {
            for i in result.type_start..result.type_end {
                if primitive_type(source, members[i].token) == TYPE_UNKNOWN { return TYPE_UNKNOWN, method; }
            }
            return types, method;
        }
    }
    let literal = literal_assignment_field(checker, source, returned);
    return if literal.array { TYPE_UNKNOWN } else { literal.types }, method;
}

struct ContractDifference {
    index: i64 = -1,
    actual: u8 = TYPE_UNKNOWN,
    expected: u8 = TYPE_UNKNOWN,
    callable: bool = false,
    method: bool = false,
}

fn contract_difference(checker: Checker&, source: const u8[:], index: i64,
                       expected: u8, method: bool, optional: bool) -> ContractDifference {
    if expected == TYPE_UNKNOWN { return ContractDifference {}; }
    var actual, callable = class_contract_type(checker, source, index);
    let name = checker.all_declarations[index].name;
    if source[name.start] == '#' { return ContractDifference {}; }
    if !optional && !callable && actual != TYPE_UNKNOWN && checker.strict_null_checks &&
       !checker.exact_optional_property_types && scan_spells(source, name.end, "?") { actual |= TYPE_UNDEFINED; }
    if actual == TYPE_UNKNOWN || (method == callable && ((method && expected == TYPE_VOID) ||
       assignable(actual, expected, checker.strict_null_checks))) { return ContractDifference {}; }
    return ContractDifference { index: index, actual: actual, expected: expected, callable: callable, method: method };
}

fn begin_contract_error(checker: Checker&, source: const u8[:], path: const u8[:], name: Token, owner: Token,
                        parent: Token, derived: i64 = -1, arguments: const u8[:] = "", type_detail: bool = true) {
    seek_diagnostic(checker, source, name.start);
    let message = checker.diagnostics;
    append_diagnostic_position(message, path, checker.position);
    message.text.append("TS2416: Property '");
    append_token(source, name, message.text);
    message.text.append("' in type '");
    if derived >= 0 { append_declared_generic_name(checker, source, checker.declarations[derived], message); }
    else { append_token(source, owner, message.text); }
    message.text.append("' is not assignable to the same property in base type '");
    append_token(source, parent, message.text);
    message.text.append(arguments);
    message.text.append("'.\n");
    if type_detail { message.text.append("  Type '"); }
    checker.failed = true;
}

// A boolean result alone cannot implement a method that narrows its receiver.
fn check_receiver_predicate(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                            base: i64, index: i64, result: Span) -> bool {
    if result.start + 1 >= result.end { return false; }
    let marker .= checker.type_members[result.start];
    if marker.kind != TypeSyntaxKind.Predicate || marker.assertion_predicate ||
       !spells(source, marker.token, "this") { return false; }
    let method .= checker.all_declarations[index];
    if !method.function_declaration || method.static_member || method.computed_key >= 0 ||
       method.parameter_start != method.parameter_end || method.accessor != 0 || method.generic_count != 0 ||
       method.body < 0 || method.async_function || method.generator || source[method.name.start] == '#' { return false; }
    let name = object_member_name(source, method.name);
    if single_instance_method(checker, source, checker.declaration_base + owner, name) != index { return false; }
    let parent .= checker.declarations[base];
    if parent.class_declaration {
        if single_instance_method(checker, source, checker.declaration_base + base, name) < 0 { return false; }
    } else {
        let shape = declaration_type_shape(checker.type_members, parent);
        var at = interface_heritage_end(checker.type_members, shape.start, shape.end);
        while at < shape.end {
            let member .= checker.type_members[at];
            if member.kind == TypeSyntaxKind.ObjectProperty && object_member_name(source, member.token) == name &&
               (result.start < at || result.start >= member.end) { return false; }
            at = member.end;
        }
    }
    var actual = Diagnostics {};
    if method.type_start < method.type_end {
        let annotation = Span { start: method.type_start, end: method.type_end };
        if checker.type_members[annotation.start].kind == TypeSyntaxKind.Predicate ||
           !append_jsx_prop_annotation(checker, source, checker.declarations, annotation, false, actual, 8) { return false; }
    } else {
        let types = simple_method_return(checker, source, method);
        if types == TYPE_UNKNOWN { return false; }
        append_type(actual, types);
    }
    var target = Diagnostics {};
    let narrowed = Span { start: result.start + 1, end: result.end };
    if !append_jsx_prop_annotation(checker, source, checker.declarations, narrowed, false, target, 8) { return false; }
    begin_contract_error(checker, source, path, method.name, checker.declarations[owner].name, parent.name, owner);
    let message = checker.diagnostics;
    message.text.append("() => ");
    message.text.append(actual.text);
    message.text.append("' is not assignable to type '() => this is ");
    message.text.append(target.text);
    message.text.append("'.\n    Signature '(): ");
    message.text.append(actual.text);
    message.text.append("' must be a type predicate.\n");
    return true;
}

fn check_object_result(checker: Checker&, source: const u8[:], path: const u8[:], owner: Token,
                       parent: Token, index: i64, result: Span) -> bool {
    if result.start >= result.end { return false; }
    let node .= checker.type_members[result.start];
    if node.kind != TypeSyntaxKind.Object || node.base_end != result.end || node.keyof { return false; }
    let actual, callable = class_contract_type(checker, source, index);
    if !callable || actual == TYPE_UNKNOWN || actual == TYPE_NEVER ||
       (!checker.strict_null_checks && (actual & TYPE_NULLISH) != 0) { return false; }
    let fields = Span { start: result.start + 1, end: result.end };
    if fields.start == fields.end && (actual & (TYPE_NULLISH | TYPE_VOID)) == 0 { return false; }
    let failed, weak = incompatible_primitive_fields(checker, source, fields, actual);
    if failed == TYPE_UNKNOWN { return false; }
    let field .= checker.all_declarations[index];
    let union = (actual & (actual - 1)) != 0;
    if field.type_start + 1 < field.type_end {
        for part in checker.type_members[field.type_start..field.type_end] {
            if primitive_type(source, part.token) == TYPE_UNKNOWN { return false; }
        }
    }
    var target = Diagnostics {};
    if !append_jsx_object_annotation(checker, source, checker.declarations, fields, target, 24) { return false; }
    begin_contract_error(checker, source, path, field.name, owner, parent);
    let message = checker.diagnostics;
    message.text.append("() => ");
    let literal = field.type_start + 1 == field.type_end &&
                  append_assignment_literal(source, checker.type_members[field.type_start].token, message);
    if !literal { append_type(message, actual); }
    message.text.append("' is not assignable to type '() => ");
    message.text.append(target.text);
    message.text.append("'.\n    Type '");
    if union {
        append_type(message, actual);
        message.text.append("' is not assignable to type '");
        message.text.append(target.text);
        message.text.append("'.\n      Type '");
    }
    if weak && literal { append_assignment_literal(source, checker.type_members[field.type_start].token, message); }
    else { append_type(message, failed); }
    message.text.append(if weak { "' has no properties in common with type '" } else { "' is not assignable to type '" });
    message.text.append(target.text);
    message.text.append("'.\n");
    return true;
}

// A base expression can supply a constructor signature without naming a class.
// The instance members come from its return type, not its static properties.
fn annotated_base_instance(checker: Checker&, source: const u8[:], owner: i64) -> Span {
    let empty = Span { start: 0, end: 0 };
    let declaration .= checker.declarations[owner];
    if !declaration.class_declaration || declaration.initializer < 0 { return empty; }
    let index = ungroup(checker.expressions, declaration.initializer);
    let base .= checker.expressions[index];
    var span = Span { start: base.type_start, end: base.type_end };
    if base.kind != ExpressionKind.TypeAssertion {
        let target = module_value_reference(checker, source, checker.expressions, owner, index);
        if target < 0 || declaration.namespace_owner >= 0 { return empty; }
        let binding .= checker.declarations[target];
        if binding.class_declaration || binding.function_declaration || binding.binding_leaf { return empty; }
        span = Span { start: binding.type_start, end: binding.type_end };
    }
    if span.start >= span.end { return empty; }
    let signature = annotated_constructor(checker, source, checker.declarations, span.start, span.end);
    if signature.marker < 0 || signature.generic_count > 0 { return empty; }
    return signature.returned;
}

fn check_annotated_base_fields(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64) {
    let result = annotated_base_instance(checker, source, owner);
    if !signature_atom(checker, result) { return; }
    let parent = local_record_declaration(checker, source, result, owner);
    if parent < 0 || !checker.declarations[parent].interface_type || checker.declarations[parent].generic_count > 0 { return; }
    let fields = declaration_type_shape(checker.type_members, checker.declarations[parent]);
    let derived .= checker.declarations[owner];
    for i in owner + 1..owner + 1 + derived.class_member_count {
        let field .= checker.declarations[i];
        if field.static_member || field.static_block || field.function_declaration || field.computed_key >= 0 ||
           field.name.kind != TokenKind.Identifier { continue; }
        let name = object_member_name(source, field.name);
        let start, end = own_property_annotation(checker, source, name, fields.start, fields.end);
        if start >= end || checker.type_members[start - 1].optional { continue; }
        let expected = ambient_primitive_type(source, checker.type_members, start, end);
        if expected == TYPE_UNKNOWN { continue; }
        check_contract_member(checker, source, path, derived.name, checker.declarations[parent].name,
                              checker.declaration_base + i, expected, false, false, owner);
    }
}

fn check_contract_member(checker: Checker&, source: const u8[:], path: const u8[:], owner: Token,
                         parent: Token, index: i64, expected: u8, method: bool, optional: bool = false,
                         derived: i64 = -1, suffix: const u8[:] = "") -> bool {
    let difference = contract_difference(checker, source, index, expected, method, optional);
    if difference.index < 0 { return false; }
    let actual = difference.actual;
    let callable = difference.callable;
    begin_contract_error(checker, source, path, checker.all_declarations[index].name, owner, parent, derived, suffix);
    let message = checker.diagnostics;
    if callable { message.text.append("() => "); }
    append_type(message, actual);
    message.text.append("' is not assignable to type '");
    if method { message.text.append("() => "); }
    append_type(message, expected);
    message.text.append("'.\n");
    if method && callable {
        message.text.append("    Type '");
        append_type(message, actual);
        message.text.append("' is not assignable to type '");
        append_type(message, expected);
        message.text.append("'.\n");
        append_union_mismatch(message, actual, expected, false, "", "    ");
    } else if !method && !callable && (actual & (actual - 1)) != 0 {
        message.text.append("  ");
        append_union_mismatch(message, actual, expected);
    }
    return true;
}

// Computed keys do not appear in the shared class-member list. Compare
// their identities along the local base chain before declaring a key absent.
fn computed_implementation(checker: Checker&, source: const u8[:], origin: i64,
                           name: const u8[:], symbol: SymbolSource) -> i64, bool, bool {
    var base = origin;
    var known = true;
    var instance = false;
    for step in checker.declarations.len {
        let local = base - checker.declaration_base;
        if local < 0 || local >= checker.declarations.len { break; }
        let declaration .= checker.declarations[local];
        for index in local + 1..local + 1 + declaration.class_member_count {
            let member .= checker.declarations[index];
            if member.static_member || member.computed_key < 0 { continue; }
            instance = true;
            let key, kind = contract_member_key(checker, source, index);
            if kind == SymbolSource.Widened { known = false; }
            else if kind == symbol && key == name { return checker.declaration_base + index, true, true; }
        }
        let heritage = get(checker.class_heritage, base);
        if heritage == null { break; }
        if heritage.ends_chain || heritage.unresolved_base { return -1, known, instance; }
        base = heritage.base;
    }
    return -1, false, instance;
}

fn interface_symbol_key(checker: Checker&, source: const u8[:], item: const TypeSyntax&) -> Token, SymbolSource {
    var key = type_property_token(source, item);
    if key.end > key.start + 1 && source[key.start] == '[' { return key, SymbolSource.WellKnown; }
    let close = scan(source, item.token.end);
    if !spells(source, close, "]") { return key, SymbolSource.Widened; }
    let index = get(checker.symbols, source[item.token.start..item.token.end]);
    if index == null { return key, SymbolSource.Widened; }
    let declaration .= checker.declarations[index];
    if (declaration.type_start < declaration.type_end && checker.type_members[declaration.type_start].unique_symbol) ||
       (spells(source, declaration.keyword, "const") && declaration.initializer >= 0 &&
        symbol_factory(checker, source, index, declaration.initializer)) {
        key.end = close.end;
        return key, SymbolSource.Unique;
    }
    return key, SymbolSource.Widened;
}

// A method returning its own type parameter must accept every instantiation
// of the interface method. Compare the interface bound to the implementation
// bound first. The reverse relation determines the explanation on failure.
fn generic_method_result_difference(checker: Checker&, source: const u8[:], owner: i64, base: i64,
                                    method: const Declaration&, expected: CallableAnnotation,
                                    actual: Diagnostics&, detail: Diagnostics&) -> bool {
    let nodes = checker.type_members;
    let provided = Span { start: method.generic_start, end: method.generic_end };
    let required = expected.generics;
    let result = Span { start: method.type_start, end: method.type_end };
    if method.generic_count != 1 || expected.generic_count != 1 ||
       method.parameter_start != method.parameter_end || expected.parameters.start != expected.parameters.end ||
       provided.end != provided.start + 2 || required.end > required.start + 2 ||
       nodes[provided.start].base_end != provided.end || nodes[required.start].base_end != required.end ||
       type_parameter_index(source, nodes, provided, result) != 0 ||
       type_parameter_index(source, nodes, required, expected.returns) != 0 { return false; }
    let bound = Span { start: provided.start + 1, end: provided.end };
    let target = Span { start: required.start + 1, end: required.end };
    if !signature_atom(checker, bound) { return false; }
    let token = nodes[bound.start].token;
    let name = object_member_name(source, token);
    let primitive = primitive_type(source, token);
    if primitive == TYPE_NEVER { return false; }
    let origin = local_record_declaration(checker, source, bound, owner);
    if primitive == TYPE_UNKNOWN &&
       (origin < 0 || !checker.declarations[origin].class_declaration || checker.declarations[origin].generic_count != 0) {
        return false;
    }
    var subtype = false;
    if target.start < target.end {
        if !signature_atom(checker, target) { return false; }
        let wanted = nodes[target.start].token;
        if spells(source, wanted, name) { return false; }
        if primitive != TYPE_UNKNOWN {
            let other = primitive_type(source, wanted);
            if other == TYPE_UNKNOWN || assignable(other, primitive, checker.strict_null_checks) { return false; }
            subtype = assignable(primitive, other, checker.strict_null_checks);
        } else {
            let input = local_record_declaration(checker, source, target, base);
            if input < 0 || !checker.declarations[input].class_declaration || checker.declarations[input].generic_count != 0 {
                return false;
            }
            let a = checker.declaration_base + input;
            let b = checker.declaration_base + origin;
            let forward = compare_class_fields(checker, source, a, b);
            let reverse = compare_class_fields(checker, source, b, a);
            collect_class_members(checker, checker.declaration_base + owner);
            if forward.count == 0 && forward.incompatible < 0 && forward.optional_source < 0 &&
               forward.restriction.supplied < 0 { return false; }
            subtype = reverse.count == 0 && reverse.incompatible < 0 && reverse.optional_source < 0 &&
                      reverse.restriction.supplied < 0;
        }
    }
    let signature = CallableAnnotation { parameters: expected.parameters, generics: provided, returns: result, generic_count: 1 };
    let _, size = append_simple_signature(checker, source, signature, actual);
    if size < 0 { return false; }
    let parameter = object_member_name(source, nodes[required.start].token);
    detail.text.append("  Type '");
    detail.text.append(name);
    detail.text.append("' is not assignable to type '");
    detail.text.append(parameter);
    detail.text.append("'.\n    ");
    append_parameter_mismatch(detail, name, parameter, if subtype { object_member_name(source, nodes[target.start].token) } else { "" });
    return true;
}

fn check_implemented_method(checker: Checker&, source: const u8[:], path: const u8[:],
                            owner: i64, base: i64, property: i64, supplied: i64,
                            expected: CallableAnnotation) -> bool {
    let method .= checker.all_declarations[supplied];
    if !method.function_declaration || method.body < 0 || method.accessor != 0 || method.computed_key >= 0 ||
       expected.returns.start >= expected.returns.end { return false; }
    let generic = method.generic_count > 0 || expected.generic_count > 0;
    if !generic && (method.minimum_arguments == 0 ||
       spells(source, checker.parameters[method.parameter_start].name, "this")) { return false; }
    var wanted = Diagnostics {};
    let _, count = append_simple_signature(checker, source, expected, wanted, false, true);
    var detail = Diagnostics {};
    if count < 0 { return false; }
    if !generic && !signature_count_difference(checker, expected, minimum_callback_arguments(checker, source, method), count, detail) {
        return false;
    }
    // An overload set must be compared as a whole.
    let class .= checker.declarations[owner];
    let parent .= checker.declarations[base];
    let name = source[method.name.start..method.name.end];
    for i in owner + 1..owner + 1 + class.class_member_count {
        let other .= checker.declarations[i];
        if checker.declaration_base + i != supplied && !other.static_member && spells(source, other.name, name) { return false; }
    }
    let shape = declaration_type_shape(checker.type_members, parent);
    var i = interface_heritage_end(checker.type_members, shape.start, shape.end);
    while i < shape.end {
        let other .= checker.type_members[i];
        if i != property && other.kind == TypeSyntaxKind.ObjectProperty &&
           object_member_name(source, other.token) == name { return false; }
        i = other.end;
    }
    var actual = Diagnostics {};
    if generic {
        if checker.type_members[property].optional ||
           !generic_method_result_difference(checker, source, owner, base, method, expected, actual, detail) { return false; }
    } else if !append_local_function_signature(checker, source, method, false, actual, true) { return false; }
    begin_contract_error(checker, source, path, method.name, class.name, parent.name);
    let message = checker.diagnostics;
    message.text.append(actual.text);
    message.text.append("' is not assignable to type '");
    message.text.append(wanted.text);
    message.text.append("'.\n  ");
    message.text.append(detail.text);
    return true;
}

fn check_implemented_interface(checker: Checker&, source: const u8[:], path: const u8[:],
                               owner: i64, base: i64) {
    let declaration .= checker.declarations[owner];
    let parent .= checker.declarations[base];
    let members = checker.type_members;
    let shape = declaration_type_shape(members, parent);
    let origin = checker.declaration_base + owner;
    collect_class_members(checker, origin);
    var missing: Span[5] = default<Span[5]>();
    var count = 0;
    var restricted = -1;
    var restricted_class = -1;
    var private = false;
    var incompatible = false;
    var missing_index = TYPE_UNKNOWN;
    let heritage_end = interface_heritage_end(members, shape.start, shape.end);
    var index = heritage_end;
    var weak = index == shape.start && index < shape.end;
    var common = false;
    var complete = true;
    var instance = false;
    while index < shape.end {
        let property = index;
        let item .= members[index];
        index = item.end;
        let computed = item.kind == TypeSyntaxKind.ComputedProperty;
        if (!computed && item.kind != TypeSyntaxKind.ObjectProperty) || !item.optional { weak = false; }
        if item.kind == TypeSyntaxKind.IndexSignature {
            let key = broad_index_keys(source, members, item.base_end - item.arguments, item.base_end);
            if key == TYPE_NUMBER || key == TYPE_STRING {
                let _, found = class_index_type(checker, source, origin, false, key, "");
                if !found && missing_index == TYPE_UNKNOWN { missing_index = key; }
            }
            continue;
        }
        if !computed && item.kind != TypeSyntaxKind.ObjectProperty { continue; }
        var display = type_property_token(source, item);
        var symbol = SymbolSource.None;
        var name = object_member_name(source, item.token);
        if computed {
            let key, kind = interface_symbol_key(checker, source, item);
            if kind == SymbolSource.Widened { weak = false; continue; }
            display = key;
            symbol = kind;
            if kind == SymbolSource.WellKnown {
                let property, _ = property_binding_key(source, key);
                name = property;
            }
        } else if object_prototype_property(name) { continue; }
        var found = false;
        var supplied = -1;
        for &member in checker.class_members[checker.class_members_range.start..checker.class_members_range.end] {
            if member.static_member { continue; }
            instance = true;
            if computed || member.name != name { continue; }
            found = true;
            if restricted < 0 && member.visibility != 0 && member.declaring_class >= 0 {
                restricted = property;
                restricted_class = member.declaring_class;
                private = member.visibility == 1;
            }
            supplied = member.declaration;
            break;
        }
        var known = checker.class_members_complete;
        if !found && !known {
            let match_index, resolved, has_instance = computed_implementation(checker, source, origin, name, symbol);
            supplied = match_index;
            found = supplied >= 0;
            known = resolved;
            instance = instance || has_instance;
        }
        complete = complete && known;
        if supplied > origin && supplied <= origin + declaration.class_member_count {
            var expected = ambient_primitive_type(source, members, item.base_end, item.end);
            let method = item.base_end < item.end && members[item.base_end].kind == TypeSyntaxKind.Function;
            if method || (item.base_end < item.end && members[item.base_end].kind == TypeSyntaxKind.GenericFunction) {
                let signature = callable_annotation(checker, source, item.base_end, item.end);
                if !computed && restricted < 0 &&
                   check_implemented_method(checker, source, path, owner, base, property, supplied, signature) {
                    incompatible = true;
                    common = true;
                    continue;
                }
                if method && signature.parameters.start == signature.parameters.end {
                    if !computed && restricted < 0 &&
                       check_receiver_predicate(checker, source, path, owner, base, supplied, signature.returns) {
                        incompatible = true;
                        common = true;
                        continue;
                    }
                    expected = ambient_primitive_type(source, members, signature.returns.start, signature.returns.end);
                    if expected == TYPE_UNKNOWN && check_object_result(checker, source, path, declaration.name,
                                                                       parent.name, supplied, signature.returns) {
                        incompatible = true;
                    }
                }
            }
            if check_contract_member(checker, source, path, declaration.name, parent.name, supplied, expected, method, item.optional) {
                incompatible = true;
            }
        }
        common = common || found;
        if !found && !item.optional && known {
            if count < missing.len { missing[count] = Span { start: display.start, end: display.end }; }
            count += 1;
        }
    }
    if weak && !common && complete && instance && declaration.initializer < 0 {
        seek_diagnostic(checker, source, declaration.name.start);
        let message = checker.diagnostics;
        append_diagnostic_position(message, path, checker.position);
        message.text.append("TS2559: Type '");
        append_token(source, declaration.name, message.text);
        message.text.append("' has no properties in common with type '");
        append_token(source, parent.name, message.text);
        message.text.append("'.\n");
        checker.failed = true;
        return;
    }
    if heritage_end > shape.start && !incompatible {
        var requirements: i64[>..<] = [];
        if inherited_requirements(checker, source, base, shape, requirements) {
            collect_class_members(checker, origin);
            if checker.class_members_complete {
                for requirement in requirements {
                    let field .= members[requirement];
                    let name = object_member_name(source, field.token);
                    var found = false;
                    for &member in checker.class_members[checker.class_members_range.start..checker.class_members_range.end] {
                        if member.static_member || member.name != name { continue; }
                        found = true;
                        let supplied = member.declaration;
                        if supplied > origin && supplied <= origin + declaration.class_member_count {
                            var expected = ambient_primitive_type(source, members, field.base_end, field.end);
                            if expected != TYPE_UNKNOWN && field.optional && checker.strict_null_checks &&
                               !checker.exact_optional_property_types { expected |= TYPE_UNDEFINED; }
                            if check_contract_member(checker, source, path, declaration.name, parent.name, supplied,
                                                     expected, false, field.optional) { incompatible = true; }
                        }
                        break;
                    }
                    if found || field.optional { continue; }
                    if count < missing.len { missing[count] = Span { start: field.token.start, end: field.token.end }; }
                    count += 1;
                }
            }
        }
    }
    // A class used as an interface base contributes its instance side,
    // including the original identity of private and protected members.
    var conflict = -1;
    var sole_base = -1;
    var overrides = ContractOverrides { owner: base, fields: Span { start: heritage_end, end: shape.end } };
    var conflict_start = -1;
    var entry = shape.start;
    while entry < heritage_end {
        let start = entry;
        entry = members[start].end;
        let target = local_record_declaration(checker, source, Span { start: start, end: entry }, base);
        if target < 0 || !checker.declarations[target].class_declaration || checker.declarations[target].generic_count != 0 { continue; }
        let inherited = checker.declaration_base + target;
        if start == shape.start && entry == shape.end { sole_base = inherited; }
        overrides.previous = Span { start: shape.start, end: start };
        let comparison = compare_class_fields(checker, source, origin, inherited, false, overrides);
        if comparison.incompatible >= 0 && check_implemented_field(checker, source, path, owner, parent.name, comparison) {
            incompatible = true;
        }
        for i in comparison.count {
            if count + i >= missing.len { break; }
            missing[count + i] = comparison.missing[i];
        }
        count += comparison.count;
        if conflict < 0 && comparison.restriction.supplied >= 0 {
            conflict = inherited;
            conflict_start = start;
        }
    }
    if incompatible || (count == 0 && restricted < 0 && conflict < 0 && missing_index == TYPE_UNKNOWN) { return; }
    let class_name = source[declaration.name.start..declaration.name.end];
    let interface_name = source[parent.name.start..parent.name.end];
    let required = if sole_base >= 0 { class_display_name(checker, sole_base) } else { interface_name };
    seek_diagnostic(checker, source, declaration.name.start);
    let message = checker.diagnostics;
    append_diagnostic_position(message, path, checker.position);
    message.text.append("TS2420: Class '");
    message.text.append(class_name);
    message.text.append("' incorrectly implements interface '");
    message.text.append(interface_name);
    message.text.append("'.\n");
    if count > 0 {
        let shown = if count > 5 { 4 } else { count };
        let heritage = get(checker.class_heritage, origin);
        let inherited = if declaration.class_member_count == 0 && heritage != null && heritage.base >= 0 {
            class_display_name(checker, heritage.base)
        } else { "" };
        report_missing_required_properties(message, path, checker.position, if inherited.len > 0 { inherited } else { class_name }, required,
                                           source, missing[..shown], count - shown, true);
    } else if restricted >= 0 {
        message.text.append("  Property '");
        message.text.append(object_member_name(source, members[restricted].token));
        message.text.append(if private { "' is private in type '" } else { "' is protected in type '" });
        message.text.append(class_display_name(checker, restricted_class));
        message.text.append(if private { "' but not in type '" } else { "' but public in type '" });
        message.text.append(interface_name);
        message.text.append("'.\n");
    } else if conflict >= 0 {
        overrides.previous.end = conflict_start;
        let restriction = class_restriction(checker, origin, conflict, false, source, overrides);
        append_class_restriction(checker, restriction, origin, conflict, if sole_base >= 0 { "" } else { interface_name });
    } else {
        message.text.append("  Index signature for type '");
        append_type(message, missing_index);
        message.text.append("' is missing in type '");
        message.text.append(class_name);
        message.text.append("'.\n");
    }
    checker.failed = true;
}

// Indices into the two collected member lists, consumed before the next collection.
struct ClassRestriction {
    supplied: i64 = -1,
    required: i64 = -1,
}

struct ContractOverrides {
    owner: i64 = -1,
    fields: Span = Span { start: 0, end: 0 },
    previous: Span = Span { start: 0, end: 0 },
}

// An interface keeps the first inherited property even when another base
// conflicts with it. The conflict is reported at the interface declaration.
fn contract_redeclares(checker: Checker&, source: const u8[:], overrides: ContractOverrides, name: const u8[:]) -> bool {
    if overrides.owner < 0 { return false; }
    let first, _ = own_property_annotation(checker, source, name, overrides.fields.start, overrides.fields.end);
    if first > 0 { return true; }
    var entry = overrides.previous.start;
    while entry < overrides.previous.end {
        let start = entry;
        entry = checker.type_members[start].end;
        let base = local_record_declaration(checker, source, Span { start: start, end: entry }, overrides.owner);
        if base < 0 || !checker.declarations[base].class_declaration { continue; }
        for &field in checker.declarations[base + 1..base + 1 + checker.declarations[base].class_member_count] {
            if !field.static_member && field.computed_key < 0 && object_member_name(source, field.name) == name { return true; }
        }
    }
    return false;
}

// Compare the bound property keys, but quote the original spelling of the
// required declaration in an accessibility diagnostic.
fn class_key_text(checker: Checker&, member: const ClassPropertyName&, bytes: u8[>..]&, raw: bool) -> const u8[:] {
    if member.declaration < 0 { return member.name; }
    let token = checker.all_declarations[member.declaration].name;
    if token.kind != TokenKind.String && token.kind != TokenKind.Number { return member.name; }
    let file = declaration_source_index(checker, member.declaration);
    if file < 0 { return member.name; }
    let span = checker.parsed_files[file].source;
    let text = checker.published_sources[span.start..span.end];
    if raw { return text[token.start..token.end]; }
    let key, _ = member_binding_key(text, token, bytes);
    return key;
}

fn same_class_key(checker: Checker&, left: const ClassPropertyName&, right: const ClassPropertyName&) -> bool {
    let a = if left.declaration >= 0 { checker.all_declarations[left.declaration].name.kind } else { TokenKind.Identifier };
    let b = if right.declaration >= 0 { checker.all_declarations[right.declaration].name.kind } else { TokenKind.Identifier };
    if a != TokenKind.Number && a != TokenKind.String && b != TokenKind.Number && b != TokenKind.String {
        return left.name == right.name;
    }
    var bytes: u8[>..] = [];
    let x = class_key_text(checker, left, bytes, false);
    let y = class_key_text(checker, right, bytes, false);
    return x == y;
}

fn class_restriction(checker: Checker&, actual: i64, target: i64, static_side: bool,
                     source: const u8[:] = "", overrides: ContractOverrides = ContractOverrides {}) -> ClassRestriction {
    collect_class_members(checker, actual);
    let from = checker.class_members_range;
    collect_class_members(checker, target, true);
    let to = checker.class_members_range;
    for i in to.start..to.end {
        let expected .= checker.class_members[i];
        if expected.static_member != static_side || expected.declaring_class < 0 || expected.name.len == 0 { continue; }
        if contract_redeclares(checker, source, overrides, expected.name) { continue; }
        for j in from.start..from.end {
            let member .= checker.class_members[j];
            if member.static_member != static_side || !same_class_key(checker, member, expected) { continue; }
            if member.declaring_class == expected.declaring_class || member.declaring_class < 0 { break; }
            var conflict = expected.visibility == 1 || member.visibility == 1;
            if expected.name[0] == '#' || (!conflict && expected.visibility == 2) {
                conflict = !derives_from_class(checker, actual, expected.declaring_class);
            } else if member.visibility == 2 {
                conflict = true;
            }
            if !conflict { break; }
            // A nearer declaration in the target can hide this inherited member.
            var hidden = false;
            for k in to.start..i {
                let prior .= checker.class_members[k];
                if prior.static_member == static_side && same_class_key(checker, prior, expected) { hidden = true; break; }
            }
            if !hidden { return ClassRestriction { supplied: j, required: i }; }
            break;
        }
    }
    return ClassRestriction {};
}

// Two distinct declarations of the same instance key cannot coexist if
// either is private. Inherited copies of one declaration still share it.
fn private_intersection_key(checker: Checker&, source: const u8[:], annotation: Span) -> const u8[:] {
    let nodes = checker.type_members;
    if !checker.has_class_binding || annotation.start < 0 || annotation.start >= annotation.end ||
       annotation.end > annotation.start + 2 || nodes[annotation.start].kind != TypeSyntaxKind.Name { return ""; }
    let span = contextual_type_span(checker, source, annotation.start, annotation.end);
    if span.start + 2 != span.end || !nodes[span.start + 1].intersection { return ""; }
    var left = -1;
    for i in span.start..span.end {
        let part .= nodes[i];
        if part.kind != TypeSyntaxKind.Name || part.keyof || part.base_end != i + 1 || part.end != i + 1 { return ""; }
        let name = object_member_name(source, part.token);
        if local_type_alias(checker, name, part.token.start) >= 0 { return ""; }
        let origin, _ = named_annotation_origin(checker, source, i, part);
        if origin < checker.declaration_base || origin >= checker.declaration_base + checker.declarations.len ||
           !checker.all_declarations[origin].class_declaration || checker.all_declarations[origin].generic_count != 0 { return ""; }
        if i == span.start { left = origin; continue; }
        if left == origin { return ""; }
        let conflict = class_restriction(checker, origin, left, false);
        if conflict.supplied < 0 { return ""; }
        let required .= checker.class_members[conflict.required];
        if required.name[0] == '#' || (required.visibility != 1 && checker.class_members[conflict.supplied].visibility != 1) {
            return "";
        }
        return required.name;
    }
    return "";
}

fn explain_reduced_intersection(checker: Checker&, source: const u8[:], annotation: Span, key: const u8[:],
                                private_conflict: bool) {
    let message = checker.diagnostics;
    message.text.append("  The intersection '");
    for i in annotation.start..annotation.end {
        if i != annotation.start { message.text.append(" & "); }
        append_token(source, checker.type_members[i].token, message.text);
    }
    message.text.append("' was reduced to 'never' because property '");
    message.text.append(key);
    if private_conflict { message.text.append("' exists in multiple constituents and is private in some.\n"); }
    else { message.text.append("' has conflicting types in some constituents.\n"); }
    checker.failed = true;
}

fn append_class_restriction(checker: Checker&, conflict: ClassRestriction, actual: i64, target: i64,
                            contract: const u8[:] = "") {
    let member .= checker.class_members[conflict.supplied];
    let expected .= checker.class_members[conflict.required];
    let message = checker.diagnostics;
    var bytes: u8[>..] = [];
    let name = class_key_text(checker, expected, bytes, true);
    if member.visibility == 1 && expected.visibility == 1 {
        message.text.append("  Types have separate declarations of a private property '");
        message.text.append(name);
    } else {
        message.text.append("  Property '");
        message.text.append(name);
        if member.name[0] == '#' {
            message.text.append("' in type '");
            message.text.append(class_display_name(checker, actual));
            message.text.append("' refers to a different member that cannot be accessed from within type '");
            message.text.append(class_display_name(checker, target));
        } else if expected.visibility == 2 && member.visibility != 1 {
            message.text.append("' is protected but type '");
            message.text.append(class_display_name(checker, member.declaring_class));
            message.text.append("' is not a class derived from '");
            message.text.append(class_display_name(checker, expected.declaring_class));
        } else {
            let protected = member.visibility == 2 && expected.visibility == 0;
            // Instance conflicts name the declaring classes. Static sides and
            // interfaces with their own members keep the types being compared.
            let supplied = class_display_name(checker, if expected.static_member || contract.len > 0 {
                actual
            } else { member.declaring_class });
            let required = if contract.len > 0 { contract }
                           else { class_display_name(checker, if expected.static_member { target } else { expected.declaring_class }) };
            message.text.append(if protected { "' is protected in type '" } else { "' is private in type '" });
            if expected.static_member { message.text.append("typeof "); }
            message.text.append(if expected.visibility == 1 { required } else { supplied });
            message.text.append(if protected { "' but public in type '" } else { "' but not in type '" });
            if expected.static_member { message.text.append("typeof "); }
            message.text.append(if expected.visibility == 1 { supplied } else { required });
        }
    }
    message.text.append("'.\n");
}

fn check_implemented_field(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                           target: Token, comparison: const ClassFieldComparison&) -> bool {
    let origin = checker.declaration_base + owner;
    let declaration .= checker.declarations[owner];
    let expected = checker.all_declarations[comparison.incompatible].name;
    for index in origin + 1..origin + 1 + declaration.class_member_count {
        let field .= checker.all_declarations[index];
        if field.static_member || field.computed_key >= 0 ||
           object_member_name(source, field.name) != object_member_name(source, expected) { continue; }
        if check_contract_member(checker, source, path, declaration.name, target, index, comparison.expected, false) { return true; }
    }
    return false;
}

// A class and its interface declarations contribute to a single instance
// contract. Keep the missing names in declaration order, even when the
// interface precedes the class, and count a repeated property only once.
fn check_merged_class_contract(checker: Checker&, source: const u8[:], path: const u8[:],
                              owner: i64, base: i64, comparison: ClassFieldComparison&) -> bool {
    let target .= checker.declarations[base];
    if !checker.has_class_interface_merges || target.namespace_owner >= 0 || target.initializer >= 0 ||
       target.anonymous || owner == base { return false; }
    let heritage = get(checker.class_heritage, checker.declaration_base + base);
    if heritage == null || heritage.merged_interface_base ||
       heritage.interface_properties.start == heritage.interface_properties.end { return false; }
    let origin = checker.declaration_base + owner;
    let actual = get(checker.class_heritage, origin);
    if actual == null || actual.interface_properties.start < actual.interface_properties.end { return false; }
    collect_class_members(checker, origin, true);
    if !checker.class_members_complete { return false; }
    let supplied = checker.class_members_range;
    var seen = HashTable<const u8[:], bool> {};
    for i in base + 1..base + 1 + target.class_member_count {
        let field .= checker.declarations[i];
        if !field.static_member && field.computed_key < 0 {
            insert(seen, object_member_name(source, field.name), true);
        }
    }
    let nodes = checker.type_members;
    let declaration .= checker.declarations[owner];
    var incompatible = false;
    for &part in checker.declarations {
        if !part.interface_type || part.namespace_owner >= 0 || part.global_augmentation ||
           part.generic_count != 0 || part.exported != target.exported ||
           !spells(source, part.name, source[target.name.start..target.name.end]) { continue; }
        let shape = declaration_type_shape(nodes, part);
        var at = interface_heritage_end(nodes, shape.start, shape.end);
        while at < shape.end {
            let item .= nodes[at];
            at = item.end;
            if item.kind != TypeSyntaxKind.ObjectProperty { continue; }
            let name = object_member_name(source, item.token);
            if object_prototype_property(name) || contains(seen, name) { continue; }
            insert(seen, name, true);
            var found = false;
            for &member in checker.class_members[supplied.start..supplied.end] {
                if member.static_member || member.name != name { continue; }
                found = true;
                let slot = member.declaration;
                if slot <= origin || slot > origin + declaration.class_member_count { break; }
                var expected = ambient_primitive_type(source, nodes, item.base_end, item.end);
                let method = item.base_end < item.end && nodes[item.base_end].kind == TypeSyntaxKind.Function;
                if method {
                    let signature = callable_annotation(checker, source, item.base_end, item.end);
                    if signature.parameters.start != signature.parameters.end { break; }
                    expected = ambient_primitive_type(source, nodes, signature.returns.start, signature.returns.end);
                }
                if check_contract_member(checker, source, path, declaration.name, target.name, slot, expected, method, item.optional) {
                    incompatible = true;
                }
                break;
            }
            if found || item.optional { continue; }
            let token = type_property_token(source, item);
            var position = min(comparison.count, comparison.missing.len);
            while position > 0 && comparison.missing[position - 1].start > token.start {
                if position < comparison.missing.len { comparison.missing[position] = comparison.missing[position - 1]; }
                position -= 1;
            }
            if position < comparison.missing.len {
                comparison.missing[position] = Span { start: token.start, end: token.end };
            }
            comparison.count += 1;
        }
    }
    return incompatible;
}

fn begin_class_implementation_error(checker: Checker&, source: const u8[:], path: const u8[:], name: Token, target: const u8[:]) {
    seek_diagnostic(checker, source, name.start);
    let message = checker.diagnostics;
    append_diagnostic_position(message, path, checker.position);
    message.text.append("TS2720: Class '");
    append_token(source, name, message.text);
    message.text.append("' incorrectly implements class '");
    message.text.append(target);
    message.text.append("'. Did you mean to extend '");
    message.text.append(target);
    message.text.append("' and inherit its members as a subclass?\n");
    checker.failed = true;
}

fn required_public_member(source: const u8[:], field: const Declaration&) -> bool {
    if field.static_member || field.computed_key >= 0 || field.name.kind != TokenKind.Identifier ||
       source[field.name.start] == '#' { return false; }
    // Readonly is immaterial here. Exclude optional, private and protected members.
    return (class_field_modifiers(source, field.statement_start, field.name) & (1 | 4 | 8)) == 0;
}

fn self_union_primitive(checker: Checker&, source: const u8[:], field: const Declaration&, owner: i64) -> u8 {
    if field.function_declaration || field.type_start + 2 != field.type_end || !required_public_member(source, field) {
        return TYPE_UNKNOWN;
    }
    let nodes = checker.type_members;
    for i in field.type_start..field.type_end {
        let part .= nodes[i];
        if part.kind != TypeSyntaxKind.Name || part.keyof || part.intersection || part.end != i + 1 { return TYPE_UNKNOWN; }
    }
    let first = primitive_type(source, nodes[field.type_start].token);
    let arm = if first == TYPE_UNKNOWN { field.type_start } else { field.type_start + 1 };
    let other = if first == TYPE_UNKNOWN { primitive_type(source, nodes[arm + 1].token) } else { first };
    if other != TYPE_STRING && other != TYPE_NUMBER { return TYPE_UNKNOWN; }
    let name = checker.all_declarations[owner].name;
    if !spells(source, nodes[arm].token, source[name.start..name.end]) { return TYPE_UNKNOWN; }
    let origin, _ = class_annotation_origin(checker, source, arm, arm + 1);
    return if origin == owner { other } else { TYPE_UNKNOWN };
}

// A method result can also explain why a field of type Self | Primitive
// fails. Reuse that mismatch instead of recursively comparing the classes.
fn check_class_method_results(checker: Checker&, source: const u8[:], path: const u8[:],
                              owner: i64, base: i64, implementation: bool) {
    let origin = checker.declaration_base + owner;
    let derived .= checker.declarations[owner];
    let parent .= checker.all_declarations[base];
    if derived.generic_count != 0 || parent.generic_count != 0 || derived.anonymous || parent.anonymous ||
       derived.namespace_owner >= 0 || parent.namespace_owner >= 0 || checker.has_class_interface_merges { return; }
    var mismatch = ContractDifference {};
    var ambiguous = false;
    for i in origin + 1..origin + 1 + derived.class_member_count {
        let member .= checker.all_declarations[i];
        if !member.function_declaration || member.accessor != 0 || member.parameter_start != member.parameter_end ||
           member.generic_count != 0 || !required_public_member(source, member) || is_constructor(source, member) { continue; }
        let key = object_member_name(source, member.name);
        let prior = single_instance_method(checker, source, base, key);
        if prior < 0 || single_instance_method(checker, source, origin, key) != i { continue; }
        let required .= checker.all_declarations[prior];
        if !required_public_member(source, required) { continue; }
        let expected, method = class_contract_type(checker, source, prior);
        if !method { continue; }
        let difference = contract_difference(checker, source, i, expected, true, false);
        if difference.index < 0 { continue; }
        if implementation {
            check_contract_member(checker, source, path, derived.name, parent.name, i, expected, true);
        }
        if mismatch.index >= 0 { ambiguous = true; }
        mismatch = difference;
    }
    if ambiguous || mismatch.index < 0 { return; }
    for i in origin + 1..origin + 1 + derived.class_member_count {
        let field .= checker.all_declarations[i];
        let other = self_union_primitive(checker, source, field, origin);
        if other == TYPE_UNKNOWN { continue; }
        let prior = lookup_class_member_key(checker, source, base, false, object_member_name(source, field.name), SymbolSource.None);
        if prior <= base || prior > base + parent.class_member_count ||
           self_union_primitive(checker, source, checker.all_declarations[prior], base) != other { continue; }
        begin_contract_error(checker, source, path, field.name, derived.name, parent.name);
        let message = checker.diagnostics;
        append_type(message, other);
        message.text.append(" | ");
        append_token(source, derived.name, message.text);
        message.text.append("' is not assignable to type '");
        append_type(message, other);
        message.text.append(" | ");
        append_token(source, parent.name, message.text);
        message.text.append("'.\n    Type '");
        append_token(source, derived.name, message.text);
        message.text.append("' is not assignable to type '");
        append_type(message, other);
        message.text.append(" | ");
        append_token(source, parent.name, message.text);
        message.text.append("'.\n      Type '");
        append_token(source, derived.name, message.text);
        message.text.append("' is not assignable to type '");
        append_token(source, parent.name, message.text);
        message.text.append("'.\n");
        append_contract_difference(message, source, mismatch, checker.all_declarations[mismatch.index].name, true);
    }
}

fn check_implemented_class(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64, base: i64) {
    let origin = checker.declaration_base + owner;
    let parent = checker.declaration_base + base;
    var comparison = compare_class_fields(checker, source, origin, parent);
    let declaration .= checker.declarations[owner];
    let name = declaration.name;
    let target = checker.declarations[base].name;
    let incompatible = comparison.incompatible >= 0 && check_implemented_field(checker, source, path, owner, target, comparison);
    if check_merged_class_contract(checker, source, path, owner, base, comparison) || incompatible { return; }
    if comparison.count == 0 && comparison.restriction.supplied < 0 {
        check_class_method_results(checker, source, path, owner, parent, true);
        return;
    }
    begin_class_implementation_error(checker, source, path, name, source[target.start..target.end]);
    let message = checker.diagnostics;
    if comparison.count > 0 {
        let shown = if comparison.count > 5 { 4 } else { comparison.count };
        report_missing_required_properties(message, path, checker.position, source[name.start..name.end], source[target.start..target.end],
                                           source, comparison.missing[..shown], comparison.count - shown, true);
    } else {
        append_class_restriction(checker, comparison.restriction, origin, parent);
    }
}

fn append_contract_difference(message: Diagnostics&, source: const u8[:], difference: ContractDifference,
                              name: Token, nested: bool = false) {
    let returned = difference.callable && difference.method;
    if nested { message.text.append("      "); }
    message.text.append(if returned { "  The types returned by '" } else { "  Types of property '" });
    let brackets = returned && (name.kind == TokenKind.String || name.kind == TokenKind.Number);
    if brackets { message.text.push('['); }
    append_token(source, name, message.text);
    if brackets { message.text.push(']'); }
    message.text.append(if returned { "()' are incompatible between these types.\n" } else { "' are incompatible.\n" });
    if nested { message.text.append("      "); }
    message.text.append("    Type '");
    if difference.callable && !returned { message.text.append("() => "); }
    append_type(message, difference.actual);
    message.text.append("' is not assignable to type '");
    if difference.method && !returned { message.text.append("() => "); }
    append_type(message, difference.expected);
    message.text.append("'.\n");
    if difference.method == difference.callable {
        append_union_mismatch(message, difference.actual, difference.expected, false, "", if nested { "          " } else { "    " });
    }
}

// A named alias or parameter can hide a primitive or a union. Intersections
// of object types still have statically known members.
fn invalid_contract_type(checker: Checker&, source: const u8[:], start: i64, end: i64) -> bool {
    if start >= end { return true; }
    let span = contextual_type_span(checker, source, start, end);
    if span.start >= span.end { return false; }
    let first .= checker.type_members[span.start];
    if first.end < span.end {
        return !checker.type_members[first.end].intersection && !jsx_union_is_any(checker, source, span);
    }
    if first.kind != TypeSyntaxKind.Name || first.base_end != span.end { return false; }
    return annotation_member_type(source, first.token) != TYPE_UNKNOWN ||
           spells(source, first.token, "unknown") || spells(source, first.token, "symbol");
}

fn check_contract_types(checker: Checker&, source: const u8[:], path: const u8[:],
                        declaration: const Declaration&, start: i64, end: i64) {
    let members = checker.type_members;
    let contract = declaration.interface_type;
    var next = start;
    while next >= 0 && next < end {
        let index = next;
        let part .= members[index];
        next = part.end;
        if part.kind != TypeSyntaxKind.Name || part.base_end != next { continue; }
        let token = part.token;
        let name = source[token.start..token.end];
        let parameter = find_type_parameter(members, source, name, declaration.generic_start, declaration.generic_end);
        let primitive = name == "string" || name == "number" || name == "boolean" ||
                        name == "any" || name == "unknown" || name == "never";
        if primitive {
            seek_diagnostic(checker, source, token.start);
            append_diagnostic_position(checker.diagnostics, path, checker.position);
            checker.diagnostics.text.append(if contract { "TS2840: An interface cannot extend a primitive type like '" }
                                            else { "TS2864: A class cannot implement a primitive type like '" });
            checker.diagnostics.text.append(name);
            checker.diagnostics.text.append(if contract { "'. It can only extend other named object types.\n" }
                                            else { "'. It can only implement other named object types.\n" });
        } else if name == "undefined" {
            seek_diagnostic(checker, source, token.start);
            report_value_as_type(checker.diagnostics, path, checker.position, name);
        } else if name == "object" || name == "bigint" || name == "symbol" {
            seek_diagnostic(checker, source, token.start);
            unresolved_name(checker, source, path, -1, name, true);
        } else {
            if parameter >= 0 {
                let last = members[parameter].base_end;
                if !invalid_contract_type(checker, source, parameter + 1, last) &&
                   !(parameter + 2 == last && spells(source, members[parameter + 1].token, "any")) { continue; }
            } else if !invalid_contract_type(checker, source, index, next) { continue; }
            seek_diagnostic(checker, source, token.start);
            append_diagnostic_position(checker.diagnostics, path, checker.position);
            checker.diagnostics.text.append(if contract { "TS2312: An interface can only extend" } else { "TS2422: A class can only implement" });
            checker.diagnostics.text.append(" an object type or intersection of object types with statically known members.\n");
        }
        checker.failed = true;
    }
}

fn report_interface_base(checker: Checker&, path: const u8[:], name: const u8[:]) {
    append_diagnostic_position(checker.diagnostics, path, checker.position);
    checker.diagnostics.text.append("TS2689: Cannot extend an interface '");
    checker.diagnostics.text.append(name);
    checker.diagnostics.text.append("'. Did you mean 'implements'?\n");
}

// Look up the type side even if the namespace has no runtime representation.
recursive fn base_namespace(checker: Checker&, source: const u8[:], index: i64) -> i64, Token {
    let part .= checker.expressions[index];
    let name = source[part.token.start..part.token.end];
    if part.kind == ExpressionKind.Leaf {
        return lexical_namespace_member(checker, source, name, false, true), part.token;
    }
    if part.kind != ExpressionKind.Property { return -1, part.token; }
    let parent, root = base_namespace(checker, source, part.left);
    if parent < 0 { return -1, root; }
    return scoped_namespace_member(checker, source, parent, name, false, true, true), root;
}

// A different type argument alone does not distinguish two instantiations
// of an interface. Require an observable difference in a required field.
fn different_base_result_fields(checker: Checker&, source: const u8[:], left: Span, right: Span) -> bool {
    if left.start >= left.end || right.start >= right.end { return false; }
    let members = checker.type_members;
    let a .= members[left.start];
    let b .= members[right.start];
    if a.kind != TypeSyntaxKind.Generic || b.kind != TypeSyntaxKind.Generic ||
       a.base_end != left.end || b.base_end != right.end || a.end != left.end || b.end != right.end ||
       a.keyof || b.keyof || a.arguments != b.arguments { return false; }
    let name = source[a.token.start..a.token.end];
    if !spells(source, b.token, name) { return false; }
    let origin = type_view_target(checker, source, annotation_scope(checker, a.token), name);
    if origin < 0 || origin != type_view_target(checker, source, annotation_scope(checker, b.token), name) {
        return false;
    }
    let declaration .= checker.declarations[origin];
    if !declaration.interface_type || declaration.generic_count != a.arguments { return false; }
    let shape = declaration_type_shape(members, declaration);
    let params = Span { start: declaration.generic_start, end: declaration.generic_end };
    let primitives = TYPE_STRING | TYPE_NUMBER | TYPE_BOOLEAN | TYPE_BIGINT;
    var index = shape.start;
    while index < shape.end {
        let field .= members[index];
        if field.kind == TypeSyntaxKind.ObjectProperty && !field.optional {
            let ordinal = type_parameter_index(source, members, params, Span { start: index + 1, end: field.end });
            if ordinal >= 0 {
                let x = type_argument_view(checker, TypeView { syntax: left, owner: annotation_scope(checker, a.token) }, ordinal).syntax;
                let y = type_argument_view(checker, TypeView { syntax: right, owner: annotation_scope(checker, b.token) }, ordinal).syntax;
                if signature_atom(checker, x) && signature_atom(checker, y) {
                    let one = annotation_member_type(source, members[x.start].token);
                    let two = annotation_member_type(source, members[y.start].token);
                    if one != two && (one & primitives) != 0 && (two & primitives) != 0 { return true; }
                }
            }
        }
        index = field.end;
    }
    return false;
}

fn report_base_signature_error(checker: Checker&, source: const u8[:], path: const u8[:], offset: i64, arity: bool) {
    seek_diagnostic(checker, source, offset);
    append_diagnostic_position(checker.diagnostics, path, checker.position);
    checker.diagnostics.text.append(if arity {
        "TS2508: No base constructor has the specified number of type arguments.\n"
    } else {
        "TS2510: Base constructors must all have the same return type.\n"
    });
    checker.failed = true;
}

fn check_factory_class_arity(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                             base: const Expression&, count: i64, offset: i64) {
    let expressions = checker.expressions;
    let factory = module_value_reference(checker, source, expressions, owner, base.left);
    let arrow, value = sole_factory_result(checker, source, factory);
    if value < 0 { return; }
    let result .= expressions[value];
    let local = result.kind == ExpressionKind.Class;
    if !local && (result.kind != ExpressionKind.Leaf || (arrow >= 0 && expressions[arrow].right >= 0)) { return; }
    let index = if local { result.alternate } else { module_value_reference(checker, source, expressions, factory, value) };
    if index < 0 || (!local && !checker.declarations[index].class_declaration) { return; }
    let target = if local { checker.local_classes[index] } else { checker.declarations[index] };
    let minimum, maximum = type_argument_limits(checker, target.generic_start, target.generic_end, -1);
    if count >= minimum && count <= maximum { return; }
    // A class expression inside a generic factory has an instantiated
    // constructor signature. Returning a module class preserves its identity.
    if local && (checker.declarations[factory].generic_count > 0 ||
                 (arrow >= 0 && expressions[arrow].generic_start != expressions[arrow].generic_end)) {
        report_base_signature_error(checker, source, path, offset, true);
    } else {
        var label = Diagnostics {};
        append_declared_generic_name(checker, source, target, label);
        seek_diagnostic(checker, source, offset);
        report_alias_argument_count(checker.diagnostics, path, checker.position, label.text, minimum, maximum);
        checker.failed = true;
    }
    // The base spans the whole factory call. An argument count error
    // on just the callee sorts first when both start at the same offset.
    if checker.diagnostics.track_entries {
        checker.diagnostics.entries[checker.diagnostics.entries.len - 1].extended_span = true;
    }
}

// Type arguments after a factory call instantiate the returned constructors,
// not the factory. Check known own signatures without assuming missing bases
// or merged interface declarations have no other overloads.
fn check_base_constructor_type_arity(checker: Checker&, source: const u8[:], path: const u8[:],
                                     owner: i64, base: const Expression&, count: i64, offset: i64) {
    if checker.javascript || base.kind != ExpressionKind.Call || base.construct || base.optional { return; }
    let declarations = checker.declarations;
    let first, last, _ = expression_annotation(checker, source, declarations, checker.expressions,
                                                owner, declarations[owner].initializer);
    let annotation = contextual_type_span(checker, source, first, last);
    if annotation.start >= annotation.end {
        check_factory_class_arity(checker, source, path, owner, base, count, offset);
        return;
    }
    let syntax .= checker.type_members[annotation.start];
    if syntax.kind != TypeSyntaxKind.Object && syntax.kind != TypeSyntaxKind.Name { return; }
    if syntax.kind == TypeSyntaxKind.Name {
        let name = source[syntax.token.start..syntax.token.end];
        let index = type_view_target(checker, source, annotation_scope(checker, syntax.token), name);
        if index < 0 { return; }
        let declaration .= declarations[index];
        if declaration.interface_type {
            let shape = declaration_type_shape(checker.type_members, declaration);
            if shape.start != declaration.type_start || shape.start >= shape.end { return; }
            let leading = checker.type_members[shape.start].kind;
            if leading == TypeSyntaxKind.Name || leading == TypeSyntaxKind.Generic ||
               leading == TypeSyntaxKind.Qualified { return; }
            for &part, other in declarations {
                if other != index && part.interface_type &&
                   part.namespace_owner == declaration.namespace_owner && spells(source, part.name, name) { return; }
            }
        }
    }
    let start, end = object_member_span(checker, source, declarations, annotation.start, annotation.end);
    var index = start;
    var signatures = 0;
    var first_result = Span { start: 0, end: 0 };
    var different_result = false;
    while index < end {
        let signature = construct_signature_at(checker, source, index);
        if signature.marker >= 0 {
            signatures += 1;
            if count > 0 {
                if count >= signature.minimum_types && count <= signature.generic_count { return; }
            } else {
                if signature.generic_count > 0 { return; }
                if signatures == 1 { first_result = signature.returned; }
                else if !different_result {
                    different_result = different_base_result_fields(checker, source, first_result, signature.returned);
                }
            }
        }
        index = checker.type_members[index].end;
    }
    if signatures == 0 || (count == 0 && !different_result) { return; }
    report_base_signature_error(checker, source, path, offset, count > 0);
}

// The type arguments of a factory call are evaluated in the base
// expression, unlike the arguments of a named base class.
fn check_base_call_type_parameters(checker: Checker&, source: const u8[:], path: const u8[:],
                                   declaration: const Declaration&, base: const Expression&) {
    if base.kind != ExpressionKind.Call || base.construct || base.type_arguments == 0 ||
       declaration.generic_start >= declaration.generic_end { return; }
    let members = checker.type_members;
    var index = base.type_start;
    while index < base.type_end {
        let argument .= members[index];
        let next = argument.argument_end;
        if next <= index || next > base.type_end { return; }
        if argument.kind == TypeSyntaxKind.Name && !argument.keyof && argument.end == index + 1 &&
           next == index + 1 &&
           find_type_parameter(members, source, source[argument.token.start..argument.token.end],
                               declaration.generic_start, declaration.generic_end) >= 0 {
            seek_diagnostic(checker, source, argument.token.start);
            append_diagnostic_position(checker.diagnostics, path, checker.position);
            checker.diagnostics.text.append("TS2562: Base class expressions cannot reference class type parameters.\n");
            checker.failed = true;
        }
        index = next;
    }
}

fn check_constructor_overload_visibility(checker: Checker&, source: const u8[:], path: const u8[:],
                                         members: const Declaration[:], ambient: bool) {
    if checker.javascript { return; }
    var first = -1;
    var last = -1;
    var implementation = -1;
    for index in members.len {
        let member .= members[index];
        if !is_constructor(source, member) { continue; }
        if first < 0 { first = index; }
        // Only handle one contiguous overload group.
        if implementation >= 0 || (last >= 0 && index != last + 1) { return; }
        last = index;
        if member.body >= 0 { implementation = index; }
    }
    if first < 0 || first == last || (implementation < 0 && !ambient) { return; }
    check_overload_modifiers(checker, source, path, members[first..last + 1], true);
}

fn check_method_overload_visibility(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64) {
    if checker.javascript { return; }
    let declarations = checker.declarations;
    var next = owner + 1;
    let end = next + declarations[owner].class_member_count;
    while next < end {
        let first = next;
        let method .= declarations[first];
        next += 1;
        if !method.function_declaration || method.body >= 0 || method.accessor != 0 || is_constructor(source, method) { continue; }
        let name, bound = overload_property_name(checker, source, first);
        if !bound { continue; }
        while next < end {
            let other .= declarations[next];
            if !other.function_declaration || other.accessor != 0 || other.static_member != method.static_member ||
               is_constructor(source, other) { break; }
            let key, known = overload_property_name(checker, source, next);
            if !known || key != name { break; }
            next += 1;
            if other.body >= 0 { break; }
        }
        if next > first + 1 { check_overload_modifiers(checker, source, path, declarations[first..next], false); }
    }
}

fn check_overload_modifiers(checker: Checker&, source: const u8[:], path: const u8[:],
                            group: const Declaration[:], constructor: bool) {
    // Without an implementation the first overload sets the modifiers.
    let last = group.len - 1;
    let canonical .= group[if group[last].body >= 0 { last } else { 0 }];
    let expected, _ = member_modifiers(source, canonical.statement_start, canonical.name.start);
    let optional = !constructor && scan_spells(source, canonical.name.end, "?");
    for &member in group {
        let visibility, _ = member_modifiers(source, member.statement_start, member.name.start);
        if visibility != expected {
            seek_diagnostic(checker, source, if constructor { member.statement_start } else { member.name.start });
            append_diagnostic_position(checker.diagnostics, path, checker.position);
            checker.diagnostics.text.append("TS2385: Overload signatures must all be public, private or protected.\n");
            checker.failed = true;
        }
        if !constructor && scan_spells(source, member.name.end, "?") != optional {
            grammar_error_at(checker, source, path, member.name.start, 2386);
        }
    }
}

// An implicit constructor inherits signatures from the instantiated base.
// If the base arguments have the wrong arity there are no signatures to inherit.
fn invalid_implicit_base(checker: Checker&, source: const u8[:], local: i64) -> i64 {
    let expressions = checker.expressions;
    let derived .= checker.declarations[local];
    if derived.initializer < 0 || derived.anonymous || derived.namespace_owner >= 0 { return -1; }
    let base .= expressions[ungroup(expressions, derived.initializer)];
    if base.kind != ExpressionKind.Leaf { return -1; }
    let parent = direct_class_base(checker, checker.declaration_base + local, false) - checker.declaration_base;
    if parent < 0 || parent >= checker.declarations.len || parent == local { return -1; }
    let class_decl .= checker.declarations[parent];
    if !class_decl.class_declaration || class_decl.namespace_owner >= 0 { return -1; }
    var count = 0;
    var at = base.type_start;
    while at < base.type_end {
        let next = checker.type_members[at].argument_end;
        if next <= at || next > base.type_end { return -1; }
        count += 1;
        at = next;
    }
    let params = Span { start: class_decl.generic_start, end: class_decl.generic_end };
    if count <= class_decl.generic_count && count >= required_type_arguments(checker.type_members, params) { return -1; }
    if merged_class_declaration(checker, source, parent, false) { return -1; }
    for member in checker.declarations[local + 1..local + 1 + derived.class_member_count] {
        if is_constructor(source, member) { return -1; }
    }
    return parent;
}

fn invalid_implicit_constructor(checker: Checker&, source: const u8[:], owner: i64, callee: i64) -> i64 {
    if checker.javascript || owner < 0 || checker.expressions[callee].kind != ExpressionKind.Leaf { return -1; }
    let origin = class_value_origin(checker, source, checker.expressions, owner, callee);
    let local = origin - checker.declaration_base;
    if local < 0 || local >= checker.declarations.len { return -1; }
    let parent = invalid_implicit_base(checker, source, local);
    // A base without construct signatures is itself an invalid heritage
    // expression. Its type arguments cannot invalidate this constructor.
    if parent < 0 || invalid_implicit_base(checker, source, parent) >= 0 { return -1; }
    return local;
}

// Imported and inherited constructors need their own visibility metadata.
// A direct overload set has one access level only when its signatures agree.
fn check_direct_constructor_access(checker: Checker&, source: const u8[:], path: const u8[:],
                                   owner: i64, target: i64, constructor: i64, signatures: Span,
                                   offset: i64) -> bool {
    if checker.javascript || checker.local_class_scopes.len > 0 || checker.static_local_class >= 0 { return false; }
    let first = if signatures.start >= 0 { signatures.start } else { constructor };
    let last = if signatures.start >= 0 { signatures.end } else { constructor + 1 };
    if first < 0 || first >= last { return false; }
    // An implicit constructor inherits the access modifier and declaring
    // class of the constructor selected by local_constructor.
    let declaring = query_class_owner(checker, first);
    if declaring < 0 { return false; }
    if declaring != target {
        let derived .= checker.declarations[target];
        if derived.anonymous || derived.namespace_owner != checker.declarations[declaring].namespace_owner ||
           merged_class_declaration(checker, source, target, false) ||
           !derives_from_class(checker, checker.declaration_base + target, checker.declaration_base + declaring) { return false; }
    }
    let class_decl .= checker.declarations[declaring];
    if class_decl.anonymous ||
       (class_decl.namespace_owner >= 0 &&
        checker.declarations[owner].namespace_owner != class_decl.namespace_owner) ||
       last > declaring + 1 + class_decl.class_member_count ||
       merged_class_declaration(checker, source, declaring, false) { return false; }
    let member .= checker.declarations[first];
    let visibility, _ = member_modifiers(source, member.statement_start, member.name.start);
    if visibility != 1 && visibility != 2 { return false; }
    for index in first + 1..last {
        let overload .= checker.declarations[index];
        let modifier, _ = member_modifiers(source, overload.statement_start, overload.name.start);
        if modifier != visibility { return false; }
    }
    let enclosing = query_class_owner(checker, owner);
    if enclosing == declaring || (visibility == 2 && enclosing >= 0 &&
       derives_from_class(checker, checker.declaration_base + enclosing, checker.declaration_base + declaring)) { return false; }
    seek_diagnostic(checker, source, offset);
    append_diagnostic_position(checker.diagnostics, path, checker.position);
    if visibility == 1 {
        checker.diagnostics.text.append("TS2673: Constructor of class '");
    } else {
        checker.diagnostics.text.append("TS2674: Constructor of class '");
    }
    append_token(source, class_decl.name, checker.diagnostics.text);
    if class_decl.generic_start < class_decl.generic_end {
        checker.diagnostics.text.push('<');
        var parameter = class_decl.generic_start;
        while parameter < class_decl.generic_end {
            if parameter > class_decl.generic_start { checker.diagnostics.text.append(", "); }
            let syntax .= checker.type_members[parameter];
            append_token(source, syntax.token, checker.diagnostics.text);
            parameter = syntax.end;
        }
        checker.diagnostics.text.push('>');
    }
    if visibility == 1 {
        checker.diagnostics.text.append("' is private and only accessible within the class declaration.\n");
    } else {
        checker.diagnostics.text.append("' is protected and only accessible within the class declaration.\n");
    }
    checker.failed = true;
    return true;
}

fn check_private_base_constructor(checker: Checker&, source: const u8[:], path: const u8[:],
                                  index: i64, root: Token, end: i64) {
    let declaration .= checker.declarations[index];
    var private_constructor = false;
    for offset in declaration.class_member_count {
        let member .= checker.declarations[index + 1 + offset];
        if !is_constructor(source, member) { continue; }
        let visibility, _ = member_modifiers(source, member.statement_start, member.name.start);
        if visibility != 1 { return; }
        private_constructor = true;
    }
    if !private_constructor { return; }
    var name: u8[>..] = [];
    var token = root;
    while token.start < end && token.end <= end && token.end > token.start {
        name.append(source[token.start..token.end]);
        if token.end == end { break; }
        token = scan(source, token.end);
    }
    seek_diagnostic(checker, source, root.start);
    append_diagnostic_position(checker.diagnostics, path, checker.position);
    checker.diagnostics.text.append("TS2675: Cannot extend a class '");
    checker.diagnostics.text.append(name);
    checker.diagnostics.text.append("'. Class constructor is marked as private.\n");
    checker.failed = true;
}

fn empty_record_class_base(checker: Checker&, source: const u8[:], base: const Expression&) -> bool {
    if checker.javascript || base.kind != ExpressionKind.Leaf ||
       base.token.kind != TokenKind.Identifier || base.type_start != base.type_end { return false; }
    let name = source[base.token.start..base.token.end];
    if lexical_namespace_member(checker, source, name, false) >= 0 ||
       contains(checker.imports, name) || contains(checker.namespace_declarations, name) { return false; }
    let binding = get(checker.symbols, name);
    if binding == null { return false; }
    let declaration .= checker.declarations[binding];
    if declaration.namespace_owner >= 0 || declaration.binding_leaf ||
       (!spells(source, declaration.keyword, "var") && !spells(source, declaration.keyword, "let") &&
        !spells(source, declaration.keyword, "const")) { return false; }
    let start = declaration.type_start;
    return declaration.type_end == start + 1 &&
           checker.type_members[start].kind == TypeSyntaxKind.Object;
}

// An extends clause parses its base as an expression. Its type arguments
// still need the same count and constraint checks as a type reference.
fn check_named_base(checker: Checker&, source: const u8[:], path: const u8[:],
                    base: const Expression&, origin: i64, top_level: bool = false) -> bool {
    if (base.kind != ExpressionKind.Leaf && base.kind != ExpressionKind.Property) ||
       base.token.kind != TokenKind.Identifier { return false; }
    let token = base.token;
    let name = source[token.start..token.end];
    var count = 0;
    var index = base.type_start;
    while index < base.type_end {
        let next = checker.type_members[index].argument_end;
        if next <= index || next > base.type_end { return false; }
        count += 1;
        index = next;
    }
    let usage = TypeSyntax { kind: TypeSyntaxKind.Generic, token: token, arguments: count, base_end: base.type_end };
    if base.kind == ExpressionKind.Property {
        let parent, root = base_namespace(checker, source, base.left);
        if parent < 0 { return false; }
        let target = scoped_namespace_member(checker, source, parent, name, true, false, true);
        if target >= 0 && checker.declarations[target].class_declaration {
            check_alias_arguments(checker, source, path, checker.declarations[target], usage, base.type_start, target, root.start);
            if top_level { check_private_base_constructor(checker, source, path, target, root, token.end); }
            return false;
        }
        if target >= 0 && checker.declarations[target].interface_type {
            seek_diagnostic(checker, source, root.start);
            report_interface_base(checker, path, source[root.start..token.end]);
        } else if checker.expressions[base.left].kind == ExpressionKind.Leaf && !instantiated_namespace(checker, source, parent) {
            seek_diagnostic(checker, source, root.start);
            report_namespace_as_value(checker.diagnostics, path, checker.position, source[root.start..root.end]);
        } else { return false; }
        checker.failed = true;
        return true;
    }
    let scope, local = local_type_declaration(checker, name, token.start);
    if local >= 0 && checker.local_classes[local].class_declaration {
        check_alias_arguments(checker, source, path, checker.local_classes[local], usage, base.type_start);
        return false;
    }
    let scoped = lexical_namespace_member(checker, source, name, true);
    let resolved = if scoped >= 0 { scoped + checker.declaration_base } else { origin };
    if resolved >= checker.declaration_base && resolved - checker.declaration_base < checker.declarations.len &&
       checker.all_declarations[resolved].class_declaration {
        let declaration .= checker.all_declarations[resolved];
        check_alias_arguments(checker, source, path, declaration, usage, base.type_start, resolved - checker.declaration_base);
        if top_level {
            check_private_base_constructor(checker, source, path, resolved - checker.declaration_base, token, token.end);
        }
        return false;
    }
    if origin >= 0 || contains(checker.imports, name) || contains(checker.namespace_declarations, name) { return false; }
    let binding = get(checker.symbols, name);
    if binding != null {
        let declaration .= checker.declarations[binding];
        if top_level && !checker.javascript && count == 0 && scoped < 0 &&
           declaration.function_declaration && !declaration.class_member && !declaration.ambient &&
           !declaration.async_function && !declaration.generator && declaration.body >= 0 &&
           declaration.parameter_start == declaration.parameter_end && declaration.generic_count == 0 &&
           !declaration.overload_signature && checker.values[binding].first_overload < 0 {
            // Call signatures do not make a declaration a valid class base,
            // even where non-strict new expressions accept legacy functions.
            let types = infer_value(checker, source, checker.declarations, checker.expressions, binding);
            if types == TYPE_VOID &&
               (declaration.type_start == declaration.type_end ||
                (declaration.type_end == declaration.type_start + 1 &&
                 spells(source, checker.type_members[declaration.type_start].token, "void"))) {
                seek_diagnostic(checker, source, token.start);
                report_invalid_class_base(checker.diagnostics, path, checker.position, "() => void");
                checker.failed = true;
                return true;
            }
        }
        if !declaration.enum_declaration { return false; }
        var display: u8[>..] = [];
        display.append("typeof ");
        display.append(name);
        seek_diagnostic(checker, source, token.start);
        report_invalid_class_base(checker.diagnostics, path, checker.position, display);
        checker.failed = true;
        return false;
    }
    let alias = get(checker.aliases, name);
    var interface = false;
    if alias != null {
        interface = checker.declarations[alias].interface_type;
    } else {
        if !standard_type(checker.libraries, name) || global_binding(checker, name).has_value { return false; }
        let minimum, maximum, parameters = standard_type_arity(name);
        if maximum < 0 { return false; }
        if standard_value(checker.libraries, name) {
            // Some library constructors also provide non-generic overloads.
            if count == 0 && (name == "Array" || name == "Map" || name == "Set" || name == "WeakMap" || name == "WeakSet") { return false; }
            if name == "WeakMap" && count == 1 { return false; }
            if count < minimum || count > maximum {
                seek_diagnostic(checker, source, token.start);
                append_diagnostic_position(checker.diagnostics, path, checker.position);
                checker.diagnostics.text.append("TS2508: No base constructor has the specified number of type arguments.\n");
                checker.failed = true;
            }
            return false;
        }
        interface = parameters.len > 0 || name == "GeneratorFunction" || name == "AsyncGeneratorFunction";
    }
    seek_diagnostic(checker, source, token.start);
    if interface {
        report_interface_base(checker, path, name);
    } else {
        report_invalid_import_value(checker.diagnostics, path, checker.position, name, false, false);
    }
    checker.failed = true;
    return true;
}

fn contract_member_key(checker: Checker&, source: const u8[:], index: i64) -> const u8[:], SymbolSource {
    let field .= checker.declarations[index];
    if field.computed_key < 0 { return object_member_name(source, field.name), SymbolSource.None; }
    let key = ungroup(checker.expressions, field.computed_key);
    let symbol = symbol_source(checker, source, index, key);
    if unique_symbol_source(symbol) { return object_member_name(source, checker.expressions[key].token), symbol; }
    let literal, _, _ = const_literal_source(checker, source, checker.expressions, index, key);
    let node .= checker.expressions[literal];
    if node.kind == ExpressionKind.Template && node.left < 0 && node.right < 0 && node.token.end >= node.token.start + 2 {
        return source[node.token.start + 1..node.token.end - 1], SymbolSource.None;
    }
    if node.kind == ExpressionKind.Leaf && (node.token.kind == TokenKind.String || node.token.kind == TokenKind.Number) {
        return object_member_name(source, node.token), SymbolSource.None;
    }
    return "", SymbolSource.Widened;
}

fn overridden_member(checker: Checker&, source: const u8[:], index: i64, base: i64) -> i64 {
    let field .= checker.declarations[index];
    let name, symbol = contract_member_key(checker, source, index);
    if symbol == SymbolSource.Widened { return -1; }
    if checker.class_members_complete {
        if symbol != SymbolSource.None { return -1; }
        for &prior in checker.class_members[checker.class_members_range.start..checker.class_members_range.end] {
            if prior.static_member == field.static_member && prior.name == name { return prior.declaration; }
        }
        return -1;
    }
    return lookup_class_member_key(checker, source, base, field.static_member, name, symbol);
}

fn lookup_class_member_key(checker: Checker&, source: const u8[:], base: i64, static: bool,
                           name: const u8[:], symbol: SymbolSource) -> i64 {
    // The shared name list omits computed keys. Walk in declaration order
    // so a computed override can shadow a plain name on an earlier base.
    var current = base;
    var remaining = checker.declarations.len;
    while current >= checker.declaration_base && current < checker.declaration_base + checker.declarations.len && remaining > 0 {
        let first = current - checker.declaration_base + 1;
        for prior in first..first + checker.all_declarations[current].class_member_count {
            let member .= checker.declarations[prior];
            if member.static_block || member.static_member != static { continue; }
            let key, kind = contract_member_key(checker, source, prior);
            if kind == symbol && key == name { return checker.declaration_base + prior; }
        }
        let heritage = get(checker.class_heritage, current);
        if heritage == null { break; }
        current = heritage.base;
        remaining -= 1;
    }
    return -1;
}

fn append_override_arguments(checker: Checker&, source: const u8[:], start: i64, end: i64) {
    var at = start;
    while at < end {
        checker.diagnostics.text.append(if at == start { "<" } else { ", " });
        let node .= checker.type_members[at];
        append_token(source, node.token, checker.diagnostics.text);
        at = node.end;
    }
    if start < end { checker.diagnostics.text.push('>'); }
}

// A field creates an own property while an accessor installs a descriptor on
// the prototype. Check the distinction even when the value types agree.
fn check_override_kind(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64, base: i64,
                       key: const u8[:], position: i64, accessor: bool, visibility: u8, index: i64 = -1) {
    if visibility == 1 || key.len == 0 || key[0] == '#' { return; }
    let field_index = if index >= 0 && checker.declarations[index].computed_key < 0 {
        checker.declaration_base + index
    } else { -1 };
    let current = ClassPropertyName { name: key, declaration: field_index };
    for &prior in checker.class_members[checker.class_members_range.start..checker.class_members_range.end] {
        if prior.static_member || !same_class_key(checker, prior, current) { continue; }
        if prior.visibility == 1 || prior.declaring_class < 0 { return; }
        var previous_accessor = false;
        if prior.declaration >= 0 {
            let previous .= checker.all_declarations[prior.declaration];
            if previous.abstract_start >= 0 && previous.initializer < 0 { return; }
            if previous.function_declaration && previous.accessor == 0 { return; }
            previous_accessor = previous.accessor != 0 || previous.auto_accessor;
        }
        // An assignment to an inherited property does not redeclare it.
        if index >= 0 && checker.declarations[index].assigned_field { return; }
        let derived .= checker.declarations[owner];
        let heritage .= checker.expressions[derived.initializer];
        if previous_accessor == accessor {
            // Defining a field without an initializer overwrites the value
            // installed by super(). Parameter properties assign their value.
            if accessor || index < 0 || !checker.define_class_fields || checker.javascript { return; }
            let field .= checker.declarations[index];
            if field.initializer >= 0 || field.ambient || field.abstract_start >= 0 { return; }
            if checker.strict_null_checks {
                for &member in checker.declarations[owner + 1..owner + 1 + derived.class_member_count] {
                    if member.body < 0 || !decorated_constructor(source, member) { continue; }
                    let flow = constructor_field_flow(source, checker, checker.expressions, member.body, key, field.computed_key);
                    if flow == FieldFlow.Initialized || flow == FieldFlow.Unsupported { return; }
                }
            }
            seek_diagnostic(checker, source, position);
            let message = checker.diagnostics;
            append_diagnostic_position(message, path, checker.position);
            message.text.append("TS2612: Property '");
            var bytes: u8[>..] = [];
            message.text.append(class_key_text(checker, prior, bytes, true));
            message.text.append("' will overwrite the base property in '");
            message.text.append(class_display_name(checker, base));
            append_override_arguments(checker, source, heritage.type_start, heritage.type_end);
            message.text.append("'. If this is intentional, add an initializer. Otherwise, add a 'declare' modifier or remove the redundant declaration.\n");
            checker.failed = true;
            return;
        }
        seek_diagnostic(checker, source, position);
        let message = checker.diagnostics;
        append_diagnostic_position(message, path, checker.position);
        message.text.append(if accessor { "TS2611: '" } else { "TS2610: '" });
        var bytes: u8[>..] = [];
        message.text.append(class_key_text(checker, prior, bytes, true));
        message.text.append(if accessor { "' is defined as a property in class '" } else { "' is defined as an accessor in class '" });
        message.text.append(class_display_name(checker, base));
        append_override_arguments(checker, source, heritage.type_start, heritage.type_end);
        message.text.append("', but is overridden here in '");
        append_token(source, derived.name, message.text);
        append_override_arguments(checker, source, derived.generic_start, derived.generic_end);
        message.text.append(if accessor { "' as an accessor.\n" } else { "' as an instance property.\n" });
        checker.failed = true;
        return;
    }
}

fn check_accessor_overrides(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64, base: i64) {
    let derived .= checker.declarations[owner];
    if derived.initializer < 0 || derived.anonymous || class_display_name(checker, base).len == 0 { return; }
    collect_class_members(checker, base);
    let first = owner + 1;
    for index in first..first + derived.class_member_count {
        let field .= checker.declarations[index];
        if field.static_member || field.static_block { continue; }
        if decorated_constructor(source, field) {
            for &parameter in checker.parameters[field.parameter_start..field.parameter_end] {
                if !parameter.property { continue; }
                let visibility, _ = member_modifiers(source, parameter.property_start, parameter.name.start);
                check_override_kind(checker, source, path, owner, base, object_member_name(source, parameter.name),
                                    parameter.name.start, false, visibility);
            }
            continue;
        }
        if field.function_declaration && field.accessor == 0 { continue; }
        let key, symbol = contract_member_key(checker, source, index);
        if symbol != SymbolSource.None { continue; }
        if field.accessor != 0 {
            var paired = false;
            for other in first..index {
                let earlier .= checker.declarations[other];
                if earlier.static_member || earlier.accessor == 0 { continue; }
                let name, kind = contract_member_key(checker, source, other);
                if kind == symbol && name == key { paired = true; break; }
            }
            if paired { continue; }
        }
        let visibility, _ = member_modifiers(source, field.statement_start, field.name.start);
        check_override_kind(checker, source, path, owner, base, key, field.name.start,
                            field.accessor != 0 || field.auto_accessor, visibility, index);
    }
}

// The intersection retains the argument's constructor, including its
// abstractness. The second constructor contributes only the instance shape.
fn abstract_mixin_base(checker: Checker&, source: const u8[:], owner: i64,
                       value: i64) -> i64, i64 {
    if checker.javascript || checker.declarations[owner].namespace_owner >= 0 { return -1, -1; }
    let expressions = checker.expressions;
    let alias = module_const_reference(checker, source, expressions, owner, value);
    if alias < 0 { return -1, -1; }
    let binding .= checker.declarations[alias];
    if binding.initializer < 0 || binding.binding_leaf || binding.type_start != binding.type_end ||
       binding.namespace_owner >= 0 { return -1, -1; }
    let call .= expressions[ungroup(expressions, binding.initializer)];
    if call.kind != ExpressionKind.Call || call.construct || call.optional || call.type_arguments != 0 ||
       call.alternate != 1 || call.right < 0 || call.spread_arguments { return -1, -1; }
    let factory_index = module_value_reference(checker, source, expressions, alias, call.left);
    if factory_index < 0 { return -1, -1; }
    let factory .= checker.declarations[factory_index];
    if !factory.function_declaration || factory.generic_count != 1 || factory.namespace_owner >= 0 ||
       factory.async_function || factory.generator || checker.values[factory_index].first_overload >= 0 ||
       factory.parameter_end != factory.parameter_start + 1 || factory.type_start >= factory.type_end {
        return -1, -1;
    }
    let generic = Span { start: factory.generic_start, end: factory.generic_end };
    let param .= checker.parameters[factory.parameter_start];
    let nodes = checker.type_members;
    if param.binding >= 0 || param.optional || param.rest ||
       type_parameter_index(source, nodes, generic, Span { start: param.type_start, end: param.type_end }) != 0 {
        return -1, -1;
    }
    let bound = annotated_constructor(checker, source, checker.declarations, generic.start + 1, nodes[generic.start].base_end);
    if bound.marker < 0 || !bound.abstract || bound.maximum >= 0 || bound.minimum != 0 { return -1, -1; }
    let end = factory.type_end;
    let first = Span { start: factory.type_start, end: factory.type_start + 1 };
    if first.end >= end || type_parameter_index(source, nodes, generic, first) != 0 ||
       !nodes[first.end].intersection || nodes[first.end].kind != TypeSyntaxKind.Group ||
       nodes[first.end].end != end || nodes[first.end].base_end != end { return -1, -1; }
    let extra = construct_signature_at(checker, source, first.end + 1);
    if extra.marker < 0 || !extra.abstract || extra.maximum >= 0 || extra.minimum != 0 ||
       extra.generic_count != 0 || extra.returned.start + 1 != end || extra.returned.end != end {
        return -1, -1;
    }
    let added .= nodes[extra.returned.start];
    if added.kind != TypeSyntaxKind.Name || added.keyof || added.token.kind != TokenKind.Identifier { return -1, -1; }
    let extra_name = source[added.token.start..added.token.end];
    let mixin = type_view_target(checker, source, factory_index, extra_name);
    if mixin < 0 { return -1, -1; }
    let shape .= checker.declarations[mixin];
    if !shape.interface_type || shape.generic_count != 0 || shape.namespace_owner >= 0 ||
       interface_heritage_end(nodes, shape.type_start, shape.type_end) != shape.type_start { return -1, -1; }
    let argument = module_value_reference(checker, source, expressions, alias, expressions[call.right].left);
    if argument < 0 { return -1, -1; }
    let base .= checker.declarations[argument];
    if !base.class_declaration || base.anonymous || base.abstract_start < 0 ||
       base.generic_count != 0 || base.namespace_owner >= 0 { return -1, -1; }
    return checker.declaration_base + argument, mixin;
}

fn own_mixin_accessor_mask(source: const u8[:], members: const Declaration[:], key: const u8[:]) -> u8 {
    var mask: u8 = 0;
    for &member in members {
        if member.static_member || member.static_block { continue; }
        if member.computed_key >= 0 { return 0; }
        if object_member_name(source, member.name) != key { continue; }
        let visibility, _ = member_modifiers(source, member.statement_start, member.name.start);
        if visibility != 0 || member.abstract_start >= 0 || member.accessor == 0 { return 0; }
        mask |= if member.accessor == 'g' { 1 } else { 2 };
    }
    return mask;
}

// Resolve a single construct signature with a known set of instance members.
// Inherited, merged and overloaded signatures need full overload resolution.
fn constructor_instance_fields(checker: Checker&, source: const u8[:], at: i64) -> Span, Token, bool {
    let nodes = checker.type_members;
    let empty = Span { start: 0, end: 0 };
    let item .= nodes[at];
    if item.kind != TypeSyntaxKind.Name || item.end != at + 1 ||
       multiple_named_interfaces(checker, object_member_name(source, item.token)) { return empty, item.token, false; }
    let first, last = object_member_span(checker, source, checker.declarations, at, item.end);
    if first >= last || nodes[first].end != last { return empty, item.token, false; }
    let signature = construct_signature_at(checker, source, first);
    let result = signature.returned;
    if signature.marker < 0 || signature.generic_count != 0 || result.start + 1 != result.end ||
       nodes[result.start].kind != TypeSyntaxKind.Name { return empty, item.token, false; }
    let name = nodes[result.start].token;
    if multiple_named_interfaces(checker, object_member_name(source, name)) { return empty, name, false; }
    let start, end = object_member_span(checker, source, checker.declarations, result.start, result.end);
    var index = start;
    while index < end {
        let field .= nodes[index];
        if field.kind != TypeSyntaxKind.ObjectProperty || field.token.kind != TokenKind.Identifier ||
           field.end <= index || field.end > end { return empty, name, false; }
        index = field.end;
    }
    var mixin = false;
    if signature.maximum < 0 && signature.parameters.start < signature.parameters.end {
        let parameter .= nodes[signature.parameters.start];
        if parameter.rest && parameter.end == signature.parameters.end {
            let array = inference_projection(checker, source, nodes, signature.parameters.start + 1, parameter.end);
            mixin = array.kind == InferenceShapeKind.Array && array.start + 1 == array.end &&
                    spells(source, nodes[array.start].token, "any");
        }
    }
    return Span { start: start, end: end }, name, mixin;
}

fn has_distinct_instance_key(checker: Checker&, source: const u8[:], left: Span, right: Span) -> bool {
    var at = left.start;
    while at < left.end {
        let field .= checker.type_members[at];
        let first, last = own_property_annotation(checker, source, object_member_name(source, field.token),
                                                  right.start, right.end);
        if first >= last { return true; }
        at = field.end;
    }
    return false;
}

fn check_constructor_overrides(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64) {
    let derived .= checker.declarations[owner];
    if checker.javascript || derived.base_call_type_arguments > 0 { return; }
    let binding = module_const_reference(checker, source, checker.expressions, owner, derived.initializer);
    if binding < 0 { return; }
    let value .= checker.declarations[binding];
    let span = contextual_type_span(checker, source, value.type_start, value.type_end);
    if span.start >= span.end { return; }
    let next = checker.type_members[span.start].end;
    if next < span.end && (!checker.type_members[next].intersection || checker.type_members[next].end != span.end) { return; }
    let fields, name, mixin = constructor_instance_fields(checker, source, span.start);
    if fields.start >= fields.end { return; }
    var other = Span { start: 0, end: 0 };
    var display = Diagnostics {};
    append_token(source, name, display.text);
    if next < span.end {
        let second, target, variadic = constructor_instance_fields(checker, source, next);
        if second.start >= second.end { return; }
        // Mixin constructors add their instance members. Ordinary overloads
        // must agree on one instance type, and recovery uses the first.
        if mixin || variadic {
            if fields.start != second.start {
                other = second;
                display.text.append(" & ");
                append_token(source, target, display.text);
            }
        } else if has_distinct_instance_key(checker, source, fields, second) ||
                  has_distinct_instance_key(checker, source, second, fields) {
            report_base_signature_error(checker, source, path, expression_start(checker.expressions, derived.initializer), false);
        }
    }
    for index in owner + 1..owner + 1 + derived.class_member_count {
        let member .= checker.declarations[index];
        if member.static_member || member.static_block || member.computed_key >= 0 ||
           member.name.kind != TokenKind.Identifier || is_constructor(source, member) ||
           (!member.override_member && (!checker.no_implicit_override || derived.ambient || member.ambient)) { continue; }
        let key = object_member_name(source, member.name);
        if object_prototype_property(key) { continue; }
        let a, b = own_property_annotation(checker, source, key, fields.start, fields.end);
        let c, d = own_property_annotation(checker, source, key, other.start, other.end);
        if member.override_member == (a < b || c < d) { continue; }
        var closest = -1;
        if member.override_member {
            closest = field_suggestion(checker, source, fields, key);
            if closest < 0 { closest = field_suggestion(checker, source, other, key); }
        }
        seek_diagnostic(checker, source, member.name.start);
        report_base_override(checker.diagnostics, path, checker.position, display.text, member.override_member,
                             false, false, if closest < 0 { "" } else { object_member_name(source, checker.type_members[closest].token) });
        checker.failed = true;
    }
}

// Resolve the class arguments of a factory returning a constructor
// intersected with a mixin that exposes an instance of another argument.
fn check_factory_overrides(program: Program&, checker: Checker&, source: const u8[:], path: const u8[:],
                           owner: i64, call: const Expression&) {
    let derived .= checker.declarations[owner];
    if checker.javascript || derived.anonymous || derived.base_call_type_arguments > 0 ||
       call.construct || call.optional || call.type_arguments > 0 || call.alternate != 2 || call.spread_arguments ||
       contains(checker.aliases, "InstanceType") || global_binding(checker, "InstanceType").has_type { return; }
    let expressions = checker.expressions;
    let origin = result_function_target(checker, source, expressions, owner, call.left);
    if origin < 0 || checker.values[origin].first_overload >= 0 { return; }
    let factory .= checker.declarations[origin];
    if factory.generic_count != 2 || factory.parameter_end != factory.parameter_start + 2 ||
       factory.async_function || factory.generator || factory.type_start >= factory.type_end { return; }
    let nodes = checker.type_members;
    let generic = Span { start: factory.generic_start, end: factory.generic_end };
    let first = factory.type_start;
    let second = nodes[first].end;
    if second >= factory.type_end || !nodes[second].intersection || nodes[second].end != factory.type_end { return; }
    let reversed = nodes[first].kind == TypeSyntaxKind.Object;
    let ref = if reversed { second } else { first };
    let base_param = type_parameter_index(source, nodes, generic, Span { start: ref, end: nodes[ref].end });
    let mix = if reversed { first } else { second };
    if base_param < 0 || nodes[mix].kind != TypeSyntaxKind.Object || mix + 1 >= nodes[mix].end ||
       nodes[mix + 1].end != nodes[mix].end { return; }
    let ctor = construct_signature_at(checker, source, mix + 1);
    let result = ctor.returned;
    if ctor.marker < 0 || ctor.generic_count != 0 || ctor.maximum >= 0 || ctor.minimum != 0 ||
       result.start + 4 != result.end || nodes[result.start].kind != TypeSyntaxKind.Object { return; }
    let rest = ctor.parameters.start;
    if !nodes[rest].rest || nodes[rest].end != ctor.parameters.end ||
       invalid_mixin_rest(checker, source, rest + 1, nodes[rest].end, nodes[rest].optional) { return; }
    let field .= nodes[result.start + 1];
    let instance .= nodes[result.start + 2];
    if field.kind != TypeSyntaxKind.ObjectProperty || field.end != result.end || field.optional ||
       field.token.kind != TokenKind.Identifier || instance.kind != TypeSyntaxKind.Generic ||
       !spells(source, instance.token, "InstanceType") ||
       type_parameter_index(source, nodes, generic, Span { start: result.start + 3, end: result.end }) != 1 - base_param { return; }
    var base = -1;
    var context = -1;
    var arg = call.right;
    for i in factory.parameter_start..factory.parameter_end {
        let param .= checker.parameters[i];
        let ordinal = type_parameter_index(source, nodes, generic, Span { start: param.type_start, end: param.type_end });
        if ordinal < 0 || param.optional || param.rest || arg < 0 || expressions[arg].left < 0 { return; }
        let target = module_value_reference(checker, source, expressions, owner, expressions[arg].left);
        if target < 0 { return; }
        let cls .= checker.declarations[target];
        if !cls.class_declaration || cls.anonymous || cls.generic_count != 0 || cls.namespace_owner >= 0 { return; }
        if ordinal == base_param { base = target; } else { context = target; }
        arg = expressions[arg].right;
    }
    if base < 0 || context < 0 { return; }
    var display = Diagnostics {};
    if !reversed {
        append_token(source, checker.declarations[base].name, display.text);
        display.text.append(" & ");
    }
    display.text.append("{ ");
    append_token(source, field.token, display.text);
    display.text.append(": ");
    append_token(source, checker.declarations[context].name, display.text);
    display.text.append("; }");
    if reversed {
        display.text.append(" & ");
        append_token(source, checker.declarations[base].name, display.text);
    }
    let added = object_member_name(source, field.token);
    for index in owner + 1..owner + 1 + derived.class_member_count {
        let member .= checker.declarations[index];
        if member.static_block || member.computed_key >= 0 || member.name.kind != TokenKind.Identifier ||
           is_constructor(source, member) { continue; }
        let name = object_member_name(source, member.name);
        var suggested = Span { start: 0, end: 0 };
        let inherited = inherited_class_member(checker, name, SymbolSource.None, checker.declaration_base + base,
                                               member.static_member, member.override_member, suggested);
        let own = !member.static_member && name == added;
        if own && member.function_declaration && member.accessor == 0 {
            seek_diagnostic(checker, source, member.name.start);
            report_inherited_member_form(checker.diagnostics, path, checker.position, 2425, display.text,
                                         object_member_name(source, derived.name), name);
            checker.failed = true;
        }
        if inherited == InheritedMember.Unknown || inherited == InheritedMember.Abstract ||
           (!member.override_member && (!checker.no_implicit_override || derived.ambient || member.ambient)) { continue; }
        let present = own || inherited == InheritedMember.Present || object_prototype_property(name);
        if present == member.override_member { continue; }
        let hint = program.sources[suggested.start..suggested.end];
        let limit = (name.len * 2 / 5 + 1) * 10;
        let best = if hint.len > 0 { property_spelling_distance(name, hint, limit) } else { limit };
        let use_field = member.override_member && !member.static_member && property_spelling_distance(name, added, best) < best;
        seek_diagnostic(checker, source, member.name.start);
        report_base_override(checker.diagnostics, path, checker.position, display.text, member.override_member,
                             false, false, if use_field { added } else { hint });
        checker.failed = true;
    }
}

// In a mixin intersection, incompatible read/write accessor forms combine
// as a property. A later accessor cannot override that property.
fn check_mixin_accessor_overrides(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                                  call: const Expression&) {
    let derived .= checker.declarations[owner];
    if checker.javascript || derived.anonymous || derived.base_call_type_arguments > 0 ||
       call.kind != ExpressionKind.Call || call.construct || call.optional || call.type_arguments > 0 ||
       call.alternate != 1 || call.right < 0 || call.spread_arguments { return; }
    let expressions = checker.expressions;
    let factory_index = module_value_reference(checker, source, expressions, owner, call.left);
    if factory_index < 0 { return; }
    let factory .= checker.declarations[factory_index];
    if !factory.function_declaration || factory.body < 0 || factory.generic_count != 1 ||
       factory.async_function || factory.generator || factory.type_start != factory.type_end ||
       checker.values[factory_index].first_overload >= 0 || factory.parameter_end != factory.parameter_start + 1 { return; }
    let parameter .= checker.parameters[factory.parameter_start];
    let params = Span { start: factory.generic_start, end: factory.generic_end };
    if type_parameter_index(source, checker.type_members, params,
                            Span { start: parameter.type_start, end: parameter.type_end }) != 0 { return; }
    let generic .= checker.type_members[params.start];
    let construct = annotated_constructor(checker, source, checker.declarations, params.start + 1, generic.base_end);
    if construct.marker < 0 || construct.maximum >= 0 || construct.minimum != 0 { return; }
    let result = sole_block_return(checker, factory.body);
    if result < 0 { return; }
    let returned .= expressions[ungroup(expressions, result)];
    if returned.kind != ExpressionKind.Class { return; }
    let mixin .= checker.local_classes[returned.alternate];
    if !mixin.anonymous || mixin.initializer < 0 { return; }
    let heritage .= expressions[ungroup(expressions, mixin.initializer)];
    if heritage.kind != ExpressionKind.Leaf || heritage.type_start < heritage.type_end ||
       !spells(source, heritage.token, source[parameter.name.start..parameter.name.end]) { return; }
    let base_index = module_value_reference(checker, source, expressions, owner, expressions[call.right].left);
    if base_index < 0 { return; }
    let base .= checker.declarations[base_index];
    if !base.class_declaration || base.anonymous || base.initializer >= 0 || base.generic_count != 0 { return; }
    let base_members = checker.declarations[base_index + 1..base_index + 1 + base.class_member_count];
    let mixin_members = local_class_members(checker, returned.alternate);
    let first = owner + 1;
    for index in first..first + derived.class_member_count {
        let field .= checker.declarations[index];
        if field.static_member || field.computed_key >= 0 || (field.accessor == 0 && !field.auto_accessor) { continue; }
        let key = object_member_name(source, field.name);
        let visibility, _ = member_modifiers(source, field.statement_start, field.name.start);
        if visibility != 0 || key.len == 0 || key[0] == '#' { continue; }
        var first_accessor = true;
        for &earlier in checker.declarations[first..index] {
            if !earlier.static_member && earlier.accessor != 0 && spells(source, earlier.name, key) {
                first_accessor = false;
                break;
            }
        }
        if !first_accessor { continue; }
        let one = own_mixin_accessor_mask(source, mixin_members, key);
        let two = own_mixin_accessor_mask(source, base_members, key);
        if one == 0 || two == 0 || one == two { continue; }
        seek_diagnostic(checker, source, field.name.start);
        let message = checker.diagnostics;
        append_diagnostic_position(message, path, checker.position);
        message.text.append("TS2611: '");
        message.text.append(key);
        message.text.append("' is defined as a property in class '");
        append_token(source, factory.name, message.text);
        message.text.append(".(Anonymous class) & ");
        append_token(source, base.name, message.text);
        message.text.append("', but is overridden here in '");
        append_token(source, derived.name, message.text);
        append_override_arguments(checker, source, derived.generic_start, derived.generic_end);
        message.text.append("' as an accessor.\n");
        checker.failed = true;
    }
}

struct OverrideType {
    types: u8 = TYPE_UNKNOWN,
    name: const u8[:] = "",
    parameter: i64 = -1,
}

fn override_type(checker: Checker&, source: const u8[:], owner: i64, span: Span,
                 parameter_target: bool = false) -> OverrideType {
    if span.start >= span.end { return OverrideType {}; }
    let node .= checker.type_members[span.start];
    if node.kind == TypeSyntaxKind.Object && span.start + 1 == span.end { return OverrideType { name: "{}" }; }
    if primitive_constraint(source, checker.type_members, span.start, span.end) {
        return OverrideType { types: ambient_primitive_type(source, checker.type_members, span.start, span.end) };
    }
    if !signature_atom(checker, span) { return OverrideType {}; }
    let name = source[node.token.start..node.token.end];
    let class .= checker.declarations[owner];
    let parameter = find_type_parameter(checker.type_members, source, name, class.generic_start, class.generic_end);
    if parameter >= 0 { return OverrideType { name: name, parameter: parameter }; }
    let builtin = parameter_target && (name == "Date" || name == "RegExp");
    if name == "object" || ((builtin || boxed_primitive(name).len > 0) && unshadowed_standard_type(checker, source, node.token)) {
        return OverrideType { name: name };
    }
    return OverrideType {};
}

fn append_override_type(display: Diagnostics&, value: OverrideType) -> bool {
    if value.types != TYPE_UNKNOWN { append_type(display, value.types); }
    else if value.name.len > 0 { display.text.append(value.name); }
    else { return false; }
    return true;
}

fn override_accepts(checker: Checker&, actual: OverrideType, target: OverrideType) -> bool {
    if actual.types == TYPE_NEVER { return true; }
    if target.name == "{}" { return !checker.strict_null_checks || (actual.types & TYPE_NULLISH) == 0; }
    if target.name == "object" { return actual.name.len > 0 && actual.name != "{}"; }
    if target.name.len > 0 {
        if actual.name.len > 0 { return target.name == actual.name; }
        var display = Diagnostics {};
        append_type(display, actual.types);
        return boxed_primitive(target.name) == display.text[..];
    }
    return actual.types != TYPE_UNKNOWN && assignable(actual.types, target.types, checker.strict_null_checks);
}

// Substitute the direct base's type parameters before comparing the field.
// The derived class's own parameters stay free and are checked via their bounds.
fn plain_object_fields(checker: Checker&, source: const u8[:], input: Span) -> bool {
    let nodes = checker.type_members;
    if input.start < 0 || input.start >= input.end || nodes[input.start].kind != TypeSyntaxKind.Object ||
       nodes[input.start].base_end != input.end || nodes[input.start].keyof { return false; }
    var at = input.start + 1;
    while at < input.end {
        let member .= nodes[at];
        if member.kind != TypeSyntaxKind.ObjectProperty || member.token.kind != TokenKind.Identifier ||
           member.end != at + 2 || (nodes[at + 1].kind != TypeSyntaxKind.ImplicitAny &&
           primitive_type(source, nodes[at + 1].token) == TYPE_UNKNOWN) { return false; }
        at = member.end;
    }
    return true;
}

fn callback_field_input(checker: Checker&, source: const u8[:], field: const Declaration&,
                        display: Diagnostics&, object: Diagnostics&) -> Span, i64 {
    let empty = Span { start: 0, end: 0 };
    let nodes = checker.type_members;
    if field.type_start >= field.type_end || nodes[field.type_start].kind != TypeSyntaxKind.Function { return empty, -1; }
    let signature, creates, _ = assignment_signature(checker, source, Span { start: field.type_start, end: field.type_end });
    let index = signature.parameters.start;
    if creates || signature.generic_count > 0 || index >= signature.parameters.end ||
       nodes[index].token.kind != TokenKind.Identifier || !signature_atom(checker, signature.returns) { return empty, -1; }
    var input, next = required_object_parameter(checker, source, index, false);
    if next != signature.parameters.end || input.start >= input.end { return empty, -1; }
    let head .= nodes[input.start];
    if head.kind == TypeSyntaxKind.Query && input.start + 1 == input.end && !head.keyof {
        let name = source[head.token.start..head.token.end];
        let local = get(checker.symbols, name);
        if local == null || lexical_value_in_type(checker, source, head.token, name) { return empty, -1; }
        let value .= checker.declarations[local];
        if value.function_declaration || value.class_declaration { return empty, -1; }
        input = Span { start: value.type_start, end: value.type_end };
    }
    if !plain_object_fields(checker, source, input) { return empty, -1; }
    let fields = Span { start: input.start + 1, end: input.end };
    if !append_jsx_object_annotation(checker, source, checker.declarations, fields, object, 4) { return empty, -1; }
    display.text.push('(');
    append_token(source, nodes[index].token, display.text);
    display.text.append(": ");
    display.text.append(object.text);
    display.text.append(") => ");
    append_signature_atom(checker, source, signature.returns, display);
    return fields, index;
}

fn compare_plain_fields(checker: Checker&, source: const u8[:], from: Span, to: Span, missing: Span[5]&) -> i64, i64, i64 {
    let nodes = checker.type_members;
    var count = 0;
    var conflict = -1;
    var supplied = -1;
    var at = to.start;
    while at < to.end {
        let member .= nodes[at];
        let token = member.token;
        let start, end = own_property_annotation(checker, source, object_member_name(source, token), from.start, from.end);
        if start == end {
            if !member.optional && !object_prototype_property(object_member_name(source, token)) {
                if count < missing.len { missing[count] = Span { start: token.start, end: token.end }; }
                count += 1;
            }
        } else if conflict < 0 && !member.optional && !nodes[start - 1].optional &&
                  nodes[start].kind != TypeSyntaxKind.ImplicitAny && nodes[at + 1].kind != TypeSyntaxKind.ImplicitAny &&
                  !assignable(primitive_type(source, nodes[start].token), primitive_type(source, nodes[at + 1].token),
                              checker.strict_null_checks) {
            conflict = at;
            supplied = start;
        }
        at = member.end;
    }
    return count, conflict, supplied;
}

fn callback_field_difference(checker: Checker&, source: const u8[:], from: Span, to: Span,
                             actual: const u8[:], required: const u8[:], detail: Diagnostics&) -> bool {
    let nodes = checker.type_members;
    var missing: Span[5] = default<Span[5]>();
    let count, conflict, supplied = compare_plain_fields(checker, source, from, to, missing);
    if count > 0 {
        let shown = if count > 5 { 4 } else { count };
        report_missing_required_properties(detail, "", checker.position, actual, required, source, missing[..shown], count - shown, false, true);
        return true;
    }
    if conflict < 0 { return false; }
    detail.text.append("Type '");
    detail.text.append(actual);
    detail.text.append("' is not assignable to type '");
    detail.text.append(required);
    detail.text.append("'.\n        Types of property '");
    append_token(source, nodes[conflict].token, detail.text);
    detail.text.append("' are incompatible.\n          Type '");
    append_token(source, nodes[supplied].token, detail.text);
    detail.text.append("' is not assignable to type '");
    append_token(source, nodes[conflict + 1].token, detail.text);
    detail.text.append("'.\n");
    return true;
}

fn method_input_shape(checker: Checker&, source: const u8[:], input: Span, display: Diagnostics&) -> bool {
    let nodes = checker.type_members;
    if input.start < 0 || input.start >= input.end { return false; }
    if input.start + 1 == input.end {
        let value = assignment_field_type(checker, source, input);
        if value.types != TYPE_NUMBER && value.types != TYPE_STRING && value.types != TYPE_BOOLEAN { return false; }
        append_type(display, value.types);
        return true;
    }
    if !plain_object_fields(checker, source, input) { return false; }
    var i = input.start + 1;
    while i < input.end {
        let item .= nodes[i];
        let key = object_member_name(source, item.token);
        if item.optional || object_prototype_property(key) || key == "length" ||
           nodes[i + 1].kind != TypeSyntaxKind.Name { return false; }
        i = item.end;
    }
    return append_jsx_object_annotation(checker, source, checker.declarations,
                                         Span { start: input.start + 1, end: input.end }, display, 4);
}

fn method_input_difference(checker: Checker&, source: const u8[:], from: Span, to: Span,
                           actual: const u8[:], required: const u8[:], detail: Diagnostics&) -> bool {
    if from.start + 1 < from.end && to.start + 1 < to.end {
        return callback_field_difference(checker, source, Span { start: from.start + 1, end: from.end },
            Span { start: to.start + 1, end: to.end }, actual, required, detail);
    }
    if actual == required { return false; }
    detail.text.append("Type '");
    detail.text.append(actual);
    detail.text.append("' is not assignable to type '");
    detail.text.append(required);
    detail.text.append("'.\n");
    return true;
}

// Check the open class against its constraint, then use the concrete input
// instead when an instance is assigned to the interface.
fn check_generic_method_input(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                              base: i64, argument: Span, offset: i64) -> bool {
    let class .= checker.declarations[owner];
    let parent .= checker.declarations[base];
    if !class.class_declaration || class.generic_count != 1 || !parent.interface_type || parent.generic_count != 0 ||
       contains(checker.augmentation_heads, checker.declaration_base + base) { return false; }
    let nodes = checker.type_members;
    let shape = declaration_type_shape(nodes, parent);
    if !single_record_field(checker, AssignmentRecord { fields: shape }) || nodes[shape.start].optional { return false; }
    let property = nodes[shape.start].token;
    let key = object_member_name(source, property);
    let found = single_instance_method(checker, source, checker.declaration_base + owner, key);
    if found < 0 { return false; }
    let method .= checker.all_declarations[found];
    let visibility, _ = member_modifiers(source, method.statement_start, method.name.start);
    if visibility != 0 || method.parameter_start + 1 != method.parameter_end || method.minimum_arguments != 1 ||
       method.generic_count != 0 || method.rest_parameter || method.accessor != 0 || method.body < 0 ||
       method.async_function || method.generator || is_constructor(source, method) { return false; }
    if method.type_start < method.type_end {
        if method.type_start + 1 != method.type_end || !spells(source, nodes[method.type_start].token, "void") { return false; }
    } else if checker.statements[method.body].child >= 0 { return false; }
    let input .= checker.parameters[method.parameter_start];
    let generic = Span { start: class.generic_start, end: class.generic_end };
    if input.binding >= 0 || type_parameter_index(source, nodes, generic,
       Span { start: input.type_start, end: input.type_end }) != 0 { return false; }
    let expected = callable_annotation(checker, source, shape.start + 1, shape.end);
    let index = expected.parameters.start;
    if expected.generic_count != 0 || index >= expected.parameters.end || nodes[index].end != expected.parameters.end ||
       nodes[index].optional || nodes[index].rest || nodes[index].token.kind != TokenKind.Identifier ||
       spells(source, nodes[index].token, "this") || expected.returns.start + 1 != expected.returns.end ||
       !spells(source, nodes[expected.returns.start].token, "void") { return false; }
    let open = offset < 0;
    let wanted = Span { start: index + 1, end: expected.parameters.end };
    let supplied = if open { parameter_constraint(checker, class.generic_start) } else { argument };
    var left = Diagnostics {};
    var right = Diagnostics {};
    if !method_input_shape(checker, source, supplied, left) || !method_input_shape(checker, source, wanted, right) { return false; }
    let bivariant = !checker.strict_function_types || scan_spells(source, property.end, "(");
    if bivariant {
        var reverse = Diagnostics {};
        if !method_input_difference(checker, source, supplied, wanted, left.text, right.text, reverse) { return false; }
    }
    var detail = Diagnostics {};
    let difference = method_input_difference(checker, source, wanted, supplied, right.text, left.text, detail);
    if !open && !difference { return false; }
    let name = object_member_name(source, nodes[class.generic_start].token);
    let actual = if open { name } else { left.text[..] };
    let message = checker.diagnostics;
    if open {
        begin_contract_error(checker, source, path, method.name, class.name, parent.name, owner);
    } else {
        var label = Diagnostics {};
        append_token(source, class.name, label.text);
        label.text.push('<');
        label.text.append(left.text);
        label.text.push('>');
        report_assignment_difference(checker, source, path, offset, label.text, object_member_name(source, parent.name), false);
        message.text.append("  Types of property '");
        message.text.append(key);
        message.text.append("' are incompatible.\n    Type '");
    }
    message.text.push('(');
    append_token(source, input.name, message.text);
    message.text.append(": ");
    message.text.append(actual);
    message.text.append(") => void' is not assignable to type '(");
    append_token(source, nodes[index].token, message.text);
    message.text.append(": ");
    message.text.append(right.text);
    message.text.append(") => void'.\n");
    message.text.append(if open { "  " } else { "    " });
    append_parameter_conflict(source, input.name, nodes[index].token, message);
    if open {
        message.text.append("      Type '");
        message.text.append(right.text);
        message.text.append("' is not assignable to type '");
        message.text.append(name);
        message.text.append("'.\n      ");
        append_parameter_mismatch(message, right.text, name, if difference { "" } else { left.text[..] });
    } else {
        message.text.append("      ");
        var newline = true;
        for byte in detail.text {
            if newline { message.text.append("  "); }
            message.text.push(byte);
            newline = byte == 10;
        }
    }
    return true;
}

fn check_callback_field_override(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                                 base: i64, field: const Declaration&, original: const Declaration&) -> bool {
    var left = Diagnostics {};
    var right = Diagnostics {};
    var derived_input = Diagnostics {};
    var base_input = Diagnostics {};
    let target, input = callback_field_input(checker, source, field, left, derived_input);
    if input < 0 { return false; }
    let actual, expected = callback_field_input(checker, source, original, right, base_input);
    if expected < 0 { return false; }
    // Callers can pass any object accepted by the base field. A method
    // declaration is bivariant, but a function-valued field follows strictFunctionTypes.
    var detail = Diagnostics {};
    if !callback_field_difference(checker, source, actual, target, base_input.text, derived_input.text, detail) { return false; }
    if !checker.strict_function_types {
        var reverse = Diagnostics {};
        if !callback_field_difference(checker, source, target, actual, derived_input.text, base_input.text, reverse) { return false; }
    }
    begin_contract_error(checker, source, path, field.name, checker.declarations[owner].name,
                         checker.all_declarations[base].name, owner);
    let message = checker.diagnostics;
    message.text.append(left.text);
    message.text.append("' is not assignable to type '");
    message.text.append(right.text);
    message.text.append("'.\n  ");
    append_parameter_conflict(source, checker.type_members[input].token, checker.type_members[expected].token, message);
    message.text.append("      ");
    message.text.append(detail.text);
    return true;
}

// Only infer a relation between class arguments when a required instance
// field exposes the parameter directly. A phantom argument proves nothing.
fn field_constraint_class(checker: Checker&, source: const u8[:], owner: i64, bound: Span) -> i64, OverrideType {
    let none = OverrideType {};
    if bound.start >= bound.end { return -1, none; }
    let head .= checker.type_members[bound.start];
    if head.kind != TypeSyntaxKind.Name && head.kind != TypeSyntaxKind.Generic { return -1, none; }
    let enclosing .= checker.declarations[owner];
    if find_type_parameter(checker.type_members, source, source[head.token.start..head.token.end],
                           enclosing.generic_start, enclosing.generic_end) >= 0 { return -1, none; }
    let origin, argument = class_annotation_origin(checker, source, bound.start, bound.end);
    let local = origin - checker.declaration_base;
    if local < 0 || local >= checker.declarations.len { return -1, none; }
    let instance .= checker.declarations[local];
    if !instance.class_declaration || instance.class_member_count != 1 || instance.initializer >= 0 ||
       instance.class_index_start >= 0 || !spells(source, instance.name, source[head.token.start..head.token.end]) {
        return -1, none;
    }
    let member .= checker.declarations[local + 1];
    if member.function_declaration || !required_public_member(source, member) ||
       object_prototype_property(object_member_name(source, member.name)) { return -1, none; }
    if instance.generic_count == 0 && signature_atom(checker, bound) { return local, none; }
    if instance.generic_count != 1 || head.arguments != 1 || !signature_atom(checker, argument) { return -1, none; }
    let generic = Span { start: instance.generic_start, end: instance.generic_end };
    let field = Span { start: member.type_start, end: member.type_end };
    if type_parameter_index(source, checker.type_members, generic, field) != 0 { return -1, none; }
    let value = override_type(checker, source, owner, argument);
    if value.parameter < 0 { return -1, none; }
    return local, value;
}

fn unbounded_field_mismatch(checker: Checker&, source: const u8[:], owner: i64, actual: OverrideType, target: Span) -> bool {
    if actual.parameter < 0 || !signature_atom(checker, target) { return false; }
    let bound = parameter_constraint(checker, actual.parameter);
    if bound.start != bound.end { return false; }
    let local, _ = field_constraint_class(checker, source, owner, target);
    return local >= 0;
}

// A field typed as C<T> can reference the derived class itself. To
// disprove a primitive override it suffices to find one required instance
// member absent from the primitive, without expanding the recursive type.
fn incompatible_instance_field(checker: Checker&, source: const u8[:], owner: i64, required: Span,
                               generics: Span, heritage: const Expression&, actual: OverrideType,
                               display: Diagnostics&, detail: Diagnostics&) -> bool {
    if required.start >= required.end || checker.type_members[required.start].kind != TypeSyntaxKind.Generic { return false; }
    let origin, argument = class_annotation_origin(checker, source, required.start, required.end);
    let local = origin - checker.declaration_base;
    if local < 0 || local >= checker.declarations.len || !signature_atom(checker, argument) { return false; }
    let instance .= checker.declarations[local];
    if !instance.class_declaration || instance.generic_count != 1 { return false; }
    var incompatible = checker.strict_null_checks && (actual.types == TYPE_NULL || actual.types == TYPE_UNDEFINED);
    if actual.parameter >= 0 {
        let bound = parameter_constraint(checker, actual.parameter);
        incompatible = checker.strict_null_checks && bound.start == bound.end;
    } else if actual.types == TYPE_STRING || actual.types == TYPE_NUMBER || actual.types == TYPE_BOOLEAN {
        for i in local + 1..local + 1 + instance.class_member_count {
            let member .= checker.declarations[i];
            if member.static_member || member.static_block || member.function_declaration || member.computed_key >= 0 ||
               member.name.kind != TokenKind.Identifier || scan_spells(source, member.name.end, "?") { continue; }
            let key = object_member_name(source, member.name);
            if !object_prototype_property(key) && !contains_sorted_name(primitive_members(actual.types), key) {
                incompatible = true;
                break;
            }
        }
    }
    if !incompatible && actual.parameter < 0 { return false; }
    let ordinal = type_parameter_index(source, checker.type_members, generics, argument);
    var substituted = argument;
    if ordinal >= 0 {
        var start = heritage.type_start;
        for i in ordinal { start = checker.type_members[start].end; }
        substituted = Span { start: start, end: checker.type_members[start].end };
    } else if primitive_type(source, checker.type_members[argument.start].token) == TYPE_UNKNOWN { return false; }
    append_token(source, instance.name, display.text);
    display.text.push('<');
    let target = override_type(checker, source, owner, substituted);
    if !append_override_type(display, target) { return false; }
    display.text.push('>');
    if incompatible { return true; }
    if target.parameter < 0 { return false; }
    let wrapper, supplied = field_constraint_class(checker, source, owner, parameter_constraint(checker, actual.parameter));
    var constraint = Diagnostics {};
    if wrapper != local || !parameter_field_mismatch(checker, source, owner, supplied, target.parameter, constraint) {
        return false;
    }
    detail.text.append("    Type '");
    append_token(source, instance.name, detail.text);
    detail.text.push('<');
    detail.text.append(supplied.name);
    detail.text.append(">' is not assignable to type '");
    detail.text.append(display.text);
    detail.text.append("'.\n      Type '");
    detail.text.append(supplied.name);
    detail.text.append("' is not assignable to type '");
    detail.text.append(target.name);
    detail.text.append("'.\n      ");
    append_parameter_mismatch(detail, supplied.name, target.name, constraint.text);
    return true;
}

// Check a field of type T after the heritage clause instantiates T with
// an object type. Missing required members take priority over type errors.
fn check_record_override(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64, base: i64,
                         field: const Declaration&, target: Span) -> bool {
    let nodes = checker.type_members;
    let actual = Span { start: field.type_start, end: field.type_end };
    for shape in [actual, target] {
        if shape.start >= shape.end || nodes[shape.start].kind != TypeSyntaxKind.Object ||
           nodes[shape.start].base_end != shape.end || nodes[shape.start].keyof { return false; }
        var index = shape.start + 1;
        while index < shape.end {
            let member .= nodes[index];
            if member.kind != TypeSyntaxKind.ObjectProperty || member.token.kind != TokenKind.Identifier ||
               member.end < index + 2 || !signature_atom(checker, Span { start: index + 1, end: index + 2 }) ||
               nodes[index + 1].end != index + 2 || nodes[index + 1].intersection { return false; }
            if member.end != index + 2 && (!checker.strict_null_checks || member.end != index + 3 ||
               nodes[index + 2].intersection || !spells(source, nodes[index + 2].token, "undefined")) { return false; }
            let types = primitive_type(source, nodes[index + 1].token);
            if (types & (TYPE_STRING | TYPE_NUMBER | TYPE_BOOLEAN | TYPE_BIGINT)) == 0 { return false; }
            index = member.end;
        }
    }
    let left = Span { start: actual.start + 1, end: actual.end };
    let right = Span { start: target.start + 1, end: target.end };
    var missing: Span[5] = default<Span[5]>();
    var count = 0;
    var difference = -1;
    var shared = false;
    var exact = false;
    var supplied = TYPE_UNKNOWN;
    var required = TYPE_UNKNOWN;
    let nullable = checker.strict_null_checks && !checker.exact_optional_property_types;
    var at = right.start;
    while at < right.end {
        let wanted .= nodes[at];
        let first, last = own_property_annotation(checker, source, object_member_name(source, wanted.token), left.start, left.end);
        if first >= last {
            if !wanted.optional {
                if count >= missing.len { return false; }
                missing[count] = Span { start: wanted.token.start, end: wanted.token.end };
                count += 1;
            }
        } else {
            shared = true;
            let optional = nodes[first - 1].optional;
            // The exact-optional hint considers all common properties, even
            // when the first incompatible value is on a different property.
            if checker.exact_optional_property_types && wanted.optional && wanted.end == at + 2 &&
               (optional || first + 1 < last) { exact = true; }
            if difference < 0 {
                supplied = primitive_type(source, nodes[first].token);
                required = primitive_type(source, nodes[at + 1].token);
                if (nullable && optional) || first + 1 < last { supplied |= TYPE_UNDEFINED; }
                if (nullable && wanted.optional) || wanted.end > at + 2 { required |= TYPE_UNDEFINED; }
                if (optional && !wanted.optional) || !assignable(supplied, required, checker.strict_null_checks) { difference = at; }
            }
        }
        at = wanted.end;
    }
    let weak = !shared && left.start < left.end && right.start < right.end;
    if count == 0 && difference < 0 && !weak { return false; }
    var from = Diagnostics {};
    var to = Diagnostics {};
    if !append_jsx_object_annotation(checker, source, checker.declarations, left, from, 8) ||
       !append_jsx_object_annotation(checker, source, checker.declarations, right, to, 8) { return false; }
    var arguments = Diagnostics {};
    arguments.text.push('<');
    arguments.text.append(to.text);
    arguments.text.push('>');
    begin_contract_error(checker, source, path, field.name, checker.declarations[owner].name,
                         checker.all_declarations[base].name, owner, arguments.text, count == 0);
    let message = checker.diagnostics;
    if count > 0 {
        report_missing_required_properties(message, path, checker.position, from.text, to.text, source, missing[..count], 0, true);
        return true;
    }
    message.text.append(from.text);
    message.text.append(if weak { "' has no properties in common with type '" } else { "' is not assignable to type '" });
    message.text.append(to.text);
    if exact { append_exact_optional_hint(message); }
    else { message.text.append("'.\n"); }
    if weak { return true; }
    let key = object_member_name(source, nodes[difference].token);
    if assignable(supplied, required, checker.strict_null_checks) {
        message.text.append("    Property '");
        message.text.append(key);
        message.text.append("' is optional in type '");
        message.text.append(from.text);
        message.text.append("' but required in type '");
        message.text.append(to.text);
        message.text.append("'.\n");
    } else {
        let display = if (supplied & TYPE_UNDEFINED) != 0 { required } else { argument_target(supplied, required) };
        append_record_field_difference(message, key, AssignmentField { types: supplied },
                                       AssignmentField { types: display }, false, false, "  ");
        // A shared undefined branch leaves a primitive to compare. Reduce
        // the target only when there is a single non-nullish constituent.
        var target_name = Diagnostics {};
        if (supplied & required & TYPE_UNDEFINED) != 0 {
            append_type(target_name, argument_target(supplied & ~TYPE_UNDEFINED, required));
        }
        append_union_mismatch(message, supplied, required, false, target_name.text, "      ");
    }
    return true;
}

// Distinct parameters can share a class constraint. For C<U> and C<T>,
// compare the exposed arguments once, without expanding recursive bounds.
fn class_bound_mismatch(checker: Checker&, source: const u8[:], owner: i64, actual: i64,
                        target: i64, constraint: Diagnostics&) -> bool {
    let bound = parameter_constraint(checker, target);
    let expected, required = field_constraint_class(checker, source, owner, bound);
    if expected < 0 { return false; }
    let input = parameter_constraint(checker, actual);
    if input.start == input.end { return true; }
    let instance, supplied = field_constraint_class(checker, source, owner, input);
    if instance != expected { return false; }
    if supplied.parameter != required.parameter {
        // Only conclude that the arguments are unrelated for independent
        // parameters or another direct class bound, never for U extends T.
        let nested = parameter_constraint(checker, supplied.parameter);
        if nested.start == nested.end { return true; }
        let inner, _ = field_constraint_class(checker, source, owner, nested);
        return inner == instance;
    }
    append_token(source, checker.declarations[expected].name, constraint.text);
    if required.parameter >= 0 {
        constraint.text.push('<');
        constraint.text.append(required.name);
        constraint.text.push('>');
    }
    return true;
}

// A field must be assignable to the index or inherited parameter itself.
// Its terminal constraint determines the explanation for a failed assignment.
fn parameter_field_mismatch(checker: Checker&, source: const u8[:], owner: i64, actual: OverrideType,
                            target: i64, constraint: Diagnostics&) -> bool {
    if actual.types == TYPE_NEVER || (actual.types == TYPE_UNKNOWN && actual.name.len == 0) { return false; }
    if actual.parameter >= 0 {
        // U extends T (possibly transitively) proves assignability. Sharing
        // a bound only explains the error: T and U can be different subtypes.
        let from, reaches, known_from = assignment_constraint(checker, source, actual.parameter, target);
        if reaches || from == "never" { return false; }
        let to, _, known_to = assignment_constraint(checker, source, target, -1);
        if known_from && known_to {
            let supported = "Date RegExp bigint boolean never number object string symbol unknown";
            if (from.len > 0 && !contains_sorted_name(supported, from)) ||
               (to.len > 0 && !contains_sorted_name(supported, to)) {
                return class_bound_mismatch(checker, source, owner, actual.parameter, target, constraint);
            }
            if to == from || to == "unknown" { constraint.text.append(to); }
        } else {
            let supplied = override_type(checker, source, owner, parameter_constraint(checker, actual.parameter));
            let required = override_type(checker, source, owner, parameter_constraint(checker, target));
            if supplied.types == TYPE_NEVER { return false; }
            if supplied.types == TYPE_UNKNOWN || required.types == TYPE_UNKNOWN {
                return class_bound_mismatch(checker, source, owner, actual.parameter, target, constraint);
            }
            if override_accepts(checker, supplied, required) { append_override_type(constraint, required); }
        }
        return true;
    }
    var parameter = target;
    for _ in 24 {
        let bound = parameter_constraint(checker, parameter);
        if bound.start >= bound.end { return true; }
        let value = override_type(checker, source, owner, bound, true);
        if value.parameter >= 0 {
            parameter = value.parameter;
            continue;
        }
        if !append_override_type(constraint, value) { return false; }
        if !override_accepts(checker, actual, value) { constraint.text.clear(); }
        return true;
    }
    return false;
}

fn parameter_index_mismatch(checker: Checker&, source: const u8[:], owner: i64, signature: i64,
                            field: Span, display: Diagnostics&) -> bool {
    let class .= checker.declarations[owner];
    if class.generic_count == 0 { return false; }
    // An inherited signature uses the base's parameter bindings.
    var at = class.class_index_start;
    while at >= 0 && at != signature { at = checker.type_members[at].argument_end; }
    if at < 0 { return false; }
    let item .= checker.type_members[at];
    let required = Span { start: item.base_end, end: item.end };
    let target = override_type(checker, source, owner, required);
    let actual = override_type(checker, source, owner, field, true);
    if target.parameter < 0 {
        return unbounded_field_mismatch(checker, source, owner, actual, required) && append_override_type(display, actual);
    }
    let previous = checker.enclosing_class_generics;
    checker.enclosing_class_generics = Span { start: class.generic_start, end: class.generic_end };
    var constraint = Diagnostics {};
    let mismatch = parameter_field_mismatch(checker, source, owner, actual, target.parameter, constraint);
    checker.enclosing_class_generics = previous;
    return mismatch && append_override_type(display, actual);
}

// A type query for the global undefined value denotes the singleton
// type under strict null checking. Keep aliases, bounded type parameters
// and unresolved names out of this direct comparison.
fn incompatible_undefined_field(checker: Checker&, source: const u8[:], owner: i64,
                                 input: Span, display: Diagnostics&) -> bool {
    if input.start >= input.end || !checker.strict_null_checks { return false; }
    let node .= checker.type_members[input.start];
    if node.end != input.end || node.keyof || node.intersection { return false; }
    let name = object_member_name(source, node.token);
    if node.kind == TypeSyntaxKind.Query && input.start + 1 == input.end {
        let target = get(checker.symbols, name);
        if target == null || name == "undefined" { return false; }
        let value .= checker.declarations[target];
        if value.function_declaration && !contains(checker.namespace_declarations, name) {
            return append_local_function_signature(checker, source, value, false, display);
        }
        if !value.class_declaration && !value.function_declaration && !value.enum_declaration { return false; }
        display.text.append("typeof ");
        display.text.append(name);
        return true;
    }
    if signature_atom(checker, input) {
        if name == "undefined" || name == "never" || name == "any" { return false; }
        let derived .= checker.declarations[owner];
        let parameter = find_type_parameter(checker.type_members, source, name, derived.generic_start, derived.generic_end);
        if parameter >= 0 {
            let bound = parameter_constraint(checker, parameter);
            if bound.start < bound.end { return false; }
        } else if primitive_type(source, node.token) == TYPE_UNKNOWN && name != "unknown" && name != "object" &&
                  !unshadowed_standard_type(checker, source, node.token) {
            let target = type_view_declaration(checker, source, TypeView { syntax: input, owner: owner });
            if target < 0 { return false; }
            let value .= checker.declarations[target];
            if !value.class_declaration && !value.interface_type && !value.enum_declaration { return false; }
        }
        display.text.append(name);
        return true;
    }
    if node.kind != TypeSyntaxKind.Object && node.kind != TypeSyntaxKind.Function &&
       inference_projection(checker, source, checker.type_members, input.start, input.end).kind != InferenceShapeKind.Array {
        return false;
    }
    return append_jsx_prop_annotation(checker, source, checker.declarations, input, false, display);
}

fn check_override_field(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64, base: i64,
                        index: i64, prior: i64) -> bool {
    let field .= checker.declarations[index];
    let original .= checker.all_declarations[prior];
    let parent .= checker.all_declarations[base];
    let derived .= checker.declarations[owner];
    if field.function_declaration || original.function_declaration || field.static_member ||
       prior <= base || prior > base + parent.class_member_count || source[field.name.start] == '#' ||
       scan_spells(source, field.name.end, "?") || scan_spells(source, original.name.end, "?") { return false; }
    if parent.generic_count == 0 && check_callback_field_override(checker, source, path, owner, base, field, original) { return true; }
    if parent.generic_count == 0 && derived.generic_count == 0 &&
       check_index_field_override(checker, source, path, owner, derived.name, base, field, original) { return true; }
    var actual = if field.type_start < field.type_end {
        override_type(checker, source, owner, Span { start: field.type_start, end: field.type_end })
    } else { OverrideType { types: class_field_primitive(checker, source, checker.declaration_base + index) } };
    let required = Span { start: original.type_start, end: original.type_end };
    var target = override_type(checker, source, owner, required);
    if parent.generic_count == 0 && required.start + 1 == required.end {
        let node .= checker.type_members[required.start];
        if node.kind == TypeSyntaxKind.Query && spells(source, node.token, "undefined") &&
           !contains(checker.symbols, "undefined") && undefined_query_type(checker, source, node.token) == TYPE_UNDEFINED {
            var display = Diagnostics {};
            let input = Span { start: field.type_start, end: field.type_end };
            if incompatible_undefined_field(checker, source, owner, input, display) {
                begin_contract_error(checker, source, path, field.name, derived.name, parent.name, owner);
                checker.diagnostics.text.append(display.text);
                checker.diagnostics.text.append("' is not assignable to type 'undefined'.\n");
                return true;
            }
        }
        if signature_atom(checker, required) && (actual.types == TYPE_STRING || actual.types == TYPE_NUMBER ||
           actual.types == TYPE_BOOLEAN) && primitive_missing_class_field(checker, source, required, actual.types) {
            target.name = object_member_name(source, node.token);
        }
    }
    var arguments = Diagnostics {};
    if parent.generic_count > 0 {
        if derived.initializer < 0 { return false; }
        let heritage .= checker.expressions[derived.initializer];
        let generics = Span { start: parent.generic_start, end: parent.generic_end };
        let ordinal = type_parameter_index(source, checker.type_members, generics, required);
        var start = heritage.type_start;
        if ordinal == 0 && parent.generic_count == 1 && start < heritage.type_end &&
           checker.type_members[start].kind == TypeSyntaxKind.Object {
            return check_record_override(checker, source, path, owner, base, field, Span { start: start, end: heritage.type_end });
        }
        for i in parent.generic_count {
            if start >= heritage.type_end { return false; }
            let span = Span { start: start, end: checker.type_members[start].end };
            var argument = override_type(checker, source, owner, span);
            if i == ordinal {
                if argument.parameter < 0 && argument.name.len == 0 && argument.types == TYPE_UNKNOWN &&
                   unbounded_field_mismatch(checker, source, owner, actual, span) {
                    let token = checker.type_members[start].token;
                    argument.name = source[token.start..token.end];
                }
                target = argument;
            }
            arguments.text.append(if i == 0 { "<" } else { ", " });
            if !append_override_type(arguments, argument) { return false; }
            start = span.end;
        }
        if start != heritage.type_end { return false; }
        arguments.text.push('>');
        if ordinal < 0 && !primitive_constraint(source, checker.type_members, required.start, required.end) {
            var instance = Diagnostics {};
            var detail = Diagnostics {};
            if !incompatible_instance_field(checker, source, owner, required, generics, heritage, actual, instance, detail) {
                return false;
            }
            begin_contract_error(checker, source, path, field.name, derived.name, parent.name, owner, arguments.text);
            let message = checker.diagnostics;
            append_override_type(message, actual);
            message.text.append("' is not assignable to type '");
            message.text.append(instance.text);
            message.text.append("'.\n");
            message.text.append(detail.text);
            return true;
        }
    }
    if target.parameter >= 0 && field.type_start < field.type_end {
        actual = override_type(checker, source, owner, Span { start: field.type_start, end: field.type_end }, true);
    }
    // Let the ordinary contract check retain its union and optional-property details.
    if parent.generic_count == 0 && target.types != TYPE_UNKNOWN && actual.types != TYPE_UNKNOWN { return false; }
    var before = Diagnostics {};
    var after = Diagnostics {};
    if !append_override_type(before, actual) || !append_override_type(after, target) ||
       before.text[..] == after.text[..] || actual.types == TYPE_NEVER { return false; }
    var constraint = Diagnostics {};
    if target.parameter >= 0 {
        if !parameter_field_mismatch(checker, source, owner, actual, target.parameter, constraint) { return false; }
    } else if actual.parameter >= 0 {
        let bound = parameter_constraint(checker, actual.parameter);
        if bound.start < bound.end {
            let value = override_type(checker, source, owner, bound);
            if value.parameter >= 0 || !append_override_type(constraint, value) || override_accepts(checker, value, target) {
                return false;
            }
        } else if target.name == "{}" && !checker.strict_null_checks { return false; }
    } else if override_accepts(checker, actual, target) { return false; }
    begin_contract_error(checker, source, path, field.name, derived.name, parent.name, owner, arguments.text);
    let message = checker.diagnostics;
    message.text.append(before.text);
    message.text.append("' is not assignable to type '");
    message.text.append(after.text);
    message.text.append("'.\n");
    if target.parameter >= 0 {
        message.text.append("  ");
        append_parameter_mismatch(message, before.text, after.text, constraint.text);
    } else if constraint.text.len > 0 {
        message.text.append("    Type '");
        message.text.append(constraint.text);
        message.text.append("' is not assignable to type '");
        message.text.append(after.text);
        message.text.append("'.\n");
        append_wrapper_mismatch(message, constraint.text, after.text, "      ");
    } else { append_wrapper_mismatch(message, before.text, after.text, "    "); }
    return true;
}

// A conflicting property takes precedence over the missing-member diagnostic.
// Only count a method when its signature supplies the relevant array operation.
fn array_contract_member(checker: Checker&, source: const u8[:], field: const Declaration&,
                         name: const u8[:], element: const u8[:]) -> bool {
    let nodes = checker.type_members;
    let start = field.type_start;
    let end = field.type_end;
    if start >= end { return false; }
    if !field.function_declaration {
        return start + 1 == end && (spells(source, nodes[start].token, "any") ||
               (name == "length" && spells(source, nodes[start].token, "number")));
    }
    if name == "pop" {
        return field.parameter_start == field.parameter_end && spells(source, nodes[start].token, element) &&
               (end == start + 1 || (end == start + 2 && spells(source, nodes[start + 1].token, "undefined")));
    }
    if name == "join" && start + 1 == end && spells(source, nodes[start].token, "string") {
        if field.parameter_start == field.parameter_end { return true; }
        let separator .= checker.parameters[field.parameter_start];
        return field.parameter_start + 1 == field.parameter_end && separator.optional &&
               separator.type_start + 1 == separator.type_end && spells(source, nodes[separator.type_start].token, "string");
    }
    if (name != "concat" && name != "push") || field.parameter_start + 1 != field.parameter_end { return false; }
    let parameter .= checker.parameters[field.parameter_start];
    if !parameter.rest { return false; }
    let input = array_element_annotation(checker, source, parameter.type_start, parameter.type_end);
    if input.start >= input.end { return false; }
    if name == "push" {
        return start + 1 == end && spells(source, nodes[start].token, "number") && signature_atom(checker, input) &&
               (spells(source, nodes[input.start].token, element) || spells(source, nodes[input.start].token, "any"));
    }
    let result = array_element_annotation(checker, source, start, end);
    if !signature_atom(checker, result) || !spells(source, nodes[result.start].token, element) { return false; }
    if signature_atom(checker, input) {
        if spells(source, nodes[input.start].token, "any") { return true; }
        if field.generic_count != 1 || !spells(source, nodes[input.start].token,
            object_member_name(source, nodes[field.generic_start].token)) { return false; }
        let constraint = parameter_constraint(checker, field.generic_start);
        let bound = array_element_annotation(checker, source, constraint.start, constraint.end);
        return signature_atom(checker, bound) && spells(source, nodes[bound.start].token, element);
    }
    for i in input.start..input.end {
        if nodes[i].kind == TypeSyntaxKind.Generic && spells(source, nodes[i].token, "ConcatArray") &&
           nodes[i].end == i + 2 && spells(source, nodes[i + 1].token, element) { return true; }
    }
    return false;
}

// The first every overload narrows the receiver. Its predicate callback
// must be assignable before a plain boolean result can be rejected.
fn check_array_every_contract(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                              element: const u8[:], readonly: bool) -> bool {
    let origin = checker.declaration_base + owner;
    let index = single_instance_method(checker, source, origin, "every");
    if index < 0 { return false; }
    let method .= checker.all_declarations[index];
    let nodes = checker.type_members;
    let count = method.parameter_end - method.parameter_start;
    if method.generic_count != 0 || method.accessor != 0 || method.generator || method.async_function ||
       count > 2 || method.type_start + 1 != method.type_end ||
       !spells(source, nodes[method.type_start].token, "boolean") { return false; }
    var parameters = Diagnostics {};
    parameters.text.push('(');
    var arity = 3;
    var callback = Diagnostics {};
    var array_name = method.name;
    var incompatible_array = false;
    if count > 0 {
        let input .= checker.parameters[method.parameter_start];
        if input.binding >= 0 || input.optional || input.rest || input.type_start >= input.type_end ||
           nodes[input.type_start].kind != TypeSyntaxKind.Function || nodes[input.type_start].end != input.type_end { return false; }
        append_token(source, input.name, parameters.text);
        parameters.text.append(": ");
        var next = input.type_start + 1;
        arity = 0;
        callback.text.push('(');
        while next < input.type_end && nodes[next].kind == TypeSyntaxKind.SignatureParameter {
            let param .= nodes[next];
            if arity >= 3 || param.rest || param.optional || param.end <= next + 1 ||
               spells(source, param.token, "this") { return false; }
            let atom .= nodes[next + 1];
            if atom.kind != TypeSyntaxKind.Name || atom.keyof || atom.base_end != next + 2 ||
               !spells(source, atom.token, if arity == 1 { "number" } else { element }) { return false; }
            if arity > 0 { callback.text.append(", "); }
            append_token(source, param.token, callback.text);
            callback.text.append(": ");
            if arity == 2 {
                if param.end != next + 3 || nodes[next + 2].kind != TypeSyntaxKind.ArraySuffix { return false; }
                array_name = param.token;
                if atom.readonly_start >= 0 {
                    callback.text.append("readonly ");
                    incompatible_array = !readonly && checker.strict_function_types;
                }
            } else if param.end != next + 2 { return false; }
            append_token(source, atom.token, callback.text);
            if arity == 2 { callback.text.append("[]"); }
            arity += 1;
            next = param.end;
        }
        if next + 1 != input.type_end ||
           (!spells(source, nodes[next].token, "boolean") && !spells(source, nodes[next].token, "unknown")) { return false; }
        callback.text.append(") => ");
        append_token(source, nodes[next].token, callback.text);
        parameters.text.append(callback.text);
    }
    if count == 2 {
        let context .= checker.parameters[method.parameter_start + 1];
        if !context.optional || context.binding >= 0 || context.type_start + 1 != context.type_end ||
           !spells(source, nodes[context.type_start].token, "any") { return false; }
        parameters.text.append(", ");
        append_token(source, context.name, parameters.text);
        parameters.text.append("?: any");
    }
    parameters.text.push(')');
    var array = Diagnostics {};
    if readonly { array.text.append("readonly "); }
    array.text.append(element);
    array.text.append("[]");
    var predicate = Diagnostics {};
    predicate.text.append("(value: ");
    predicate.text.append(element);
    predicate.text.append(", index: number, array: ");
    predicate.text.append(array.text);
    predicate.text.append(") => ");
    seek_diagnostic(checker, source, method.name.start);
    let message = checker.diagnostics;
    append_diagnostic_position(message, path, checker.position);
    message.text.append("TS2416: Property 'every' in type '");
    append_visibility_class(checker, origin, message.text);
    message.text.append("' is not assignable to the same property in base type '");
    message.text.append(array.text);
    message.text.append("'.\n  Type '");
    message.text.append(parameters.text);
    message.text.append(" => boolean' is not assignable to type '{ <S extends ");
    message.text.append(element);
    message.text.append(">(predicate: ");
    message.text.append(predicate.text);
    message.text.append("value is S, thisArg?: any): this is ");
    if readonly { message.text.append("readonly "); }
    message.text.append("S[]; (predicate: ");
    message.text.append(predicate.text);
    message.text.append("unknown, thisArg?: any): boolean; }'.\n");
    if arity < 3 || incompatible_array {
        message.text.append("    Types of parameters '");
        append_token(source, checker.parameters[method.parameter_start].name, message.text);
        message.text.append("' and 'predicate' are incompatible.\n      Type '");
        message.text.append(predicate.text);
        message.text.append("value is any' is not assignable to type '");
        message.text.append(callback.text);
        message.text.append("'.\n");
        if arity < 3 {
            message.text.append("        Target signature provides too few arguments. Expected 3 or more, but got ");
            format(message.text, arity);
            message.text.append(".\n");
        } else {
            message.text.append("        Types of parameters 'array' and '");
            append_token(source, array_name, message.text);
            message.text.append("' are incompatible.\n          The type 'readonly ");
            message.text.append(array.text);
            message.text.append("' is 'readonly' and cannot be assigned to the mutable type '");
            message.text.append(array.text);
            message.text.append("'.\n");
        }
    } else {
        message.text.append("    Signature '");
        message.text.append(parameters.text);
        message.text.append(": boolean' must be a type predicate.\n");
    }
    checker.failed = true;
    return true;
}

fn check_builtin_array_contract(checker: Checker&, source: const u8[:], path: const u8[:],
                                owner: i64, entry: i64, next: i64) {
    let declaration .= checker.declarations[owner];
    let node .= checker.type_members[entry];
    let readonly = spells(source, node.token, "ReadonlyArray");
    if (!readonly && !spells(source, node.token, "Array")) || declaration.initializer >= 0 ||
       (checker.libraries & LIB_ES5) == 0 || node.kind != TypeSyntaxKind.Generic || node.arguments != 1 ||
       node.keyof || node.intersection || next != entry + 2 { return; }
    let target = object_member_name(source, node.token);
    if contains(checker.imports, target) || global_binding(checker, target).has_type ||
       type_view_target(checker, source, owner, target) >= 0 || local_type_alias(checker, target, node.token.start) >= 0 { return; }
    let input = Span { start: entry + 1, end: next };
    if !signature_atom(checker, input) { return; }
    let element = object_member_name(source, checker.type_members[input.start].token);
    if check_array_every_contract(checker, source, path, owner, element, readonly) { return; }
    let fields = ["length", "pop", "push", "concat", "join", "reverse", "shift", "slice", "sort", "splice",
                  "unshift", "indexOf", "lastIndexOf", "every", "some", "forEach", "map", "filter", "reduce", "reduceRight"];
    var missing: Span[4] = default<Span[4]>();
    var names = Diagnostics {};
    var shown = 0;
    var count = array_member_count(checker.libraries, readonly);
    let members = checker.declarations[owner + 1..owner + 1 + declaration.class_member_count];
    for &field in members {
        if field.static_member { continue; }
        if field.computed_key >= 0 { return; }
        let name = object_member_name(source, field.name);
        if contains_sorted_name(ARRAY_MEMBERS, name) &&
           !contains_sorted_name("concat every filter forEach indexOf join lastIndexOf length map pop push reduce reduceRight reverse shift slice some sort splice unshift", name) { return; }
    }
    for name in fields {
        if readonly && contains_sorted_name("pop push reverse shift sort splice unshift", name) { continue; }
        var found = false;
        var compatible = false;
        for &field in members {
            if field.static_member || object_member_name(source, field.name) != name { continue; }
            found = true;
            compatible = compatible || array_contract_member(checker, source, field, name, element);
        }
        if found && !compatible { return; }
        if found { count -= 1; }
        else if shown < 4 {
            let start = names.text.len;
            names.text.append(name);
            missing[shown] = Span { start: start, end: names.text.len };
            shown += 1;
        }
    }
    if shown != 4 || count <= 5 { return; }
    var actual = Diagnostics {};
    append_visibility_class(checker, checker.declaration_base + owner, actual.text);
    var expected = Diagnostics {};
    if readonly { expected.text.append("readonly "); }
    if !append_signature_atom(checker, source, input, expected) { return; }
    expected.text.append("[]");
    seek_diagnostic(checker, source, declaration.name.start);
    let message = checker.diagnostics;
    append_diagnostic_position(message, path, checker.position);
    message.text.append("TS2420: Class '");
    message.text.append(actual.text);
    message.text.append("' incorrectly implements interface '");
    message.text.append(expected.text);
    message.text.append("'.\n");
    report_missing_required_properties(message, path, checker.position, actual.text, expected.text, names.text,
                                       missing[..shown], count - shown, true);
    checker.failed = true;
}

fn check_wrapper_contract(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64, entry: i64) {
    let node .= checker.type_members[entry];
    if node.kind != TypeSyntaxKind.Name || node.keyof || node.intersection { return; }
    let target = object_member_name(source, node.token);
    if (target != "String" && target != "Number") || !unshadowed_standard_type(checker, source, node.token) ||
       global_binding(checker, target).has_type { return; }
    let declaration .= checker.declarations[owner];
    if declaration.anonymous || declaration.initializer >= 0 ||
       find_type_parameter(checker.type_members, source, target, declaration.generic_start, declaration.generic_end) >= 0 { return; }
    let origin = checker.declaration_base + owner;
    collect_class_members(checker, origin);
    if !checker.class_members_complete { return; }
    // A conflicting member takes precedence over the list of missing ones.
    var incompatible = false;
    for index in origin + 1..origin + 1 + declaration.class_member_count {
        let member .= checker.all_declarations[index];
        if member.static_member || member.static_block || member.computed_key >= 0 { continue; }
        let key = object_member_name(source, member.name);
        let length = target == "String" && key == "length";
        if !length && key != "valueOf" && key != "toString" { continue; }
        let expected = if length || (key == "valueOf" && target == "Number") { TYPE_NUMBER } else { TYPE_STRING };
        if check_contract_member(checker, source, path, declaration.name, node.token, index, expected, !length, false, owner) {
            incompatible = true;
        }
    }
    if incompatible { return; }
    var supplied = Diagnostics {};
    append_declared_generic_name(checker, source, declaration, supplied);
    missing_wrapper_members(checker, path, supplied.text, target, source, Span { start: 0, end: 0 }, owner);
}

// Missing members of the standard Function shape. Defer cases that would
// need signature compatibility or an unresolved inherited/computed member.
fn check_builtin_function_contract(checker: Checker&, source: const u8[:], path: const u8[:],
                                   owner: i64, entry: i64, next: i64) {
    let declaration .= checker.declarations[owner];
    let node .= checker.type_members[entry];
    if declaration.initializer >= 0 || declaration.class_index_start >= 0 ||
       (checker.libraries & LIB_ES5) == 0 || node.kind != TypeSyntaxKind.Name ||
       next != entry + 1 || node.keyof || node.intersection || !spells(source, node.token, "Function") ||
       contains(checker.imports, "Function") || global_binding(checker, "Function").has_type ||
       type_view_target(checker, source, owner, "Function") >= 0 ||
       local_type_alias(checker, "Function", node.token.start) >= 0 { return; }

    let names = "apply call bind prototype length arguments caller name [Symbol.hasInstance]";
    let fields = ["apply", "call", "bind", "prototype", "length", "arguments", "caller", "name", "[Symbol.hasInstance]"];
    var missing: Span[9] = default<Span[9]>();
    var count = 0;
    var start = 0;
    let origin = checker.declaration_base + owner;
    collect_class_members(checker, origin);
    if !checker.class_members_complete { return; }
    for index in owner + 1..owner + 1 + declaration.class_member_count {
        let field .= checker.declarations[index];
        if !field.static_member && field.computed_key >= 0 { return; }
    }
    for name, position in fields {
        let end = start + name.len;
        let enabled = (position != 7 || (checker.libraries & LIB_ES2015_CORE) != 0) &&
                      (position != 8 || (checker.libraries & LIB_WELL_KNOWN_SYMBOLS) != 0);
        if enabled {
            var found = false;
            for &member in checker.class_members[checker.class_members_range.start..checker.class_members_range.end] {
                if member.static_member || member.name != name { continue; }
                if position < 3 || member.visibility != 0 || member.declaration < checker.declaration_base ||
                   member.declaration >= checker.declaration_base + checker.declarations.len { return; }
                let field .= checker.all_declarations[member.declaration];
                if scan_spells(source, field.name.end, "?") { return; }
                if position == 4 || position == 7 {
                    let actual, method = class_contract_type(checker, source, member.declaration);
                    let expected = if position == 4 { TYPE_NUMBER } else { TYPE_STRING };
                    if method || ((actual != expected) &&
                       !untyped_annotation(checker, source, field.type_start, field.type_end, false)) { return; }
                }
                if position == 6 && !field.function_declaration &&
                   !untyped_annotation(checker, source, field.type_start, field.type_end, false) {
                    if field.initializer < 0 { return; }
                    let value .= checker.expressions[ungroup(checker.expressions, field.initializer)];
                    if value.kind != ExpressionKind.Arrow &&
                       (checker.strict_null_checks || !spells(source, value.token, "null")) { return; }
                }
                found = true;
                break;
            }
            if !found {
                missing[count] = Span { start: start, end: end };
                count += 1;
            }
        }
        start = end + 1;
    }
    if count == 0 { return; }
    seek_diagnostic(checker, source, declaration.name.start);
    let message = checker.diagnostics;
    append_diagnostic_position(message, path, checker.position);
    message.text.append("TS2420: Class '");
    append_token(source, declaration.name, message.text);
    message.text.append("' incorrectly implements interface 'Function'.\n");
    let shown = if count > 5 { 4 } else { count };
    report_missing_required_properties(message, path, checker.position, source[declaration.name.start..declaration.name.end],
                                       "Function", names, missing[..shown], count - shown, true);
    checker.failed = true;
}

// A method's own type parameters take precedence over substitutions from
// the implements clause, including when both declarations use the same name.
fn contract_atom(checker: Checker&, source: const u8[:], span: Span, method: Span,
                 outer: Span, arguments: Span) -> i64, bool {
    if !signature_atom(checker, span) { return -1, false; }
    if !keyword_type(source, checker.type_members[span.start].token) &&
       type_parameter_index(source, checker.type_members, method, span) >= 0 { return span.start, true; }
    let resolved = method_annotation(checker, source, outer, arguments, span);
    let kind = primitive_type(source, checker.type_members[resolved.start].token);
    if kind == TYPE_STRING || kind == TYPE_NUMBER || kind == TYPE_BOOLEAN || kind == TYPE_BIGINT {
        return resolved.start, false;
    }
    if resolved.start != span.start { return resolved.start, true; }
    return -1, false;
}

fn append_contract_method(checker: Checker&, source: const u8[:], generic: Span, parameter: Token,
                          input: i64, result: i64, display: Diagnostics&) {
    append_signature_generics(checker, source, generic, display);
    display.text.push('(');
    append_token(source, parameter, display.text);
    display.text.append(": ");
    append_token(source, checker.type_members[input].token, display.text);
    display.text.append(") => ");
    append_token(source, checker.type_members[result].token, display.text);
}

// Compare single-parameter signatures with primitive or unconstrained type
// arguments. A generic implementation can specialize to the required input.
// The instance inherits the specialization in the extends clause. An
// implements clause can independently request a different specialization.
fn primitive_base_argument(checker: Checker&, source: const u8[:], origin: i64, base: i64) -> Span {
    let empty = Span { start: 0, end: 0 };
    let start = checker.declaration_base;
    let end = start + checker.declarations.len;
    if origin < start || origin >= end || base < start || base >= end || origin == base { return empty; }
    let child .= checker.all_declarations[origin];
    let parent .= checker.all_declarations[base];
    if !child.class_declaration || child.generic_count != 0 || child.initializer < 0 ||
       !parent.class_declaration || parent.generic_count != 1 || direct_class_base(checker, origin, false) != base { return empty; }
    let reference .= checker.expressions[ungroup(checker.expressions, child.initializer)];
    if reference.kind != ExpressionKind.Leaf { return empty; }
    let argument = Span { start: reference.type_start, end: reference.type_end };
    let kind = instance_primitive_argument(checker, source, argument);
    return if kind == TYPE_STRING || kind == TYPE_NUMBER || kind == TYPE_BOOLEAN || kind == TYPE_BIGINT {
        argument
    } else { empty };
}

fn check_inherited_implementation(checker: Checker&, source: const u8[:], path: const u8[:],
                                   origin: i64, base: i64, arguments: Span) -> bool {
    let inputs = primitive_base_argument(checker, source, origin, base);
    if inputs.start >= inputs.end { return false; }
    let actual = instance_primitive_argument(checker, source, inputs);
    let expected = instance_primitive_argument(checker, source, arguments);
    if actual == expected { return false; }
    let child .= checker.all_declarations[origin];
    let parent .= checker.all_declarations[base];
    let generic = Span { start: parent.generic_start, end: parent.generic_end };
    var direct = true;
    for &member in checker.all_declarations[origin + 1..origin + 1 + child.class_member_count] {
        if !member.static_member && !member.static_block { direct = false; break; }
    }
    for index in base + 1..base + 1 + parent.class_member_count {
        let member .= checker.all_declarations[index];
        if member.static_member || member.static_block || member.computed_key >= 0 || member.accessor != 0 ||
           member.generic_count != 0 || is_constructor(source, member) { continue; }
        let result = Span { start: member.type_start, end: member.type_end };
        if type_parameter_index(source, checker.type_members, generic, result) != 0 { continue; }
        let key = object_member_name(source, member.name);
        let property = ClassPropertyName { name: key, declaration: index };
        if class_key_redeclared(checker, source, origin, base, false, property) ||
           scan_spells(source, member.name.end, "?") { return false; }
        let method = member.function_declaration;
        if method && single_instance_method(checker, source, base, key) != index { return false; }
        var target = Diagnostics {};
        if !assignment_class_label(checker, source, base, arguments, target) { return false; }
        var detail = Diagnostics {};
        if !direct && method && member.parameter_start < member.parameter_end &&
           !method_parameter_difference(checker, source, base, base, index, index, inputs, arguments, "    ", detail) { return false; }
        begin_class_implementation_error(checker, source, path, child.name, target.text);
        let message = checker.diagnostics;
        if direct {
            message.text.append("  Type '");
            append_type(message, actual);
            message.text.append("' is not assignable to type '");
            append_type(message, expected);
            message.text.append("'.\n");
        } else if detail.text.len > 0 {
            message.text.append("  Types of property '");
            message.text.append(key);
            message.text.append("' are incompatible.\n    Type '");
            message.text.append(detail.text);
        } else {
            append_contract_difference(message, source, ContractDifference {
                actual: actual, expected: expected, callable: method, method: method
            }, member.name);
        }
        return true;
    }
    return false;
}

fn check_generic_methods(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                         target: i64, arguments: Span) {
    let parent .= checker.declarations[target];
    let class .= checker.declarations[owner];
    let nodes = checker.type_members;
    let outer = Span { start: parent.generic_start, end: parent.generic_end };
    let generics = Span { start: class.generic_start, end: class.generic_end };
    if parent.generic_count != 1 || !signature_atom(checker, arguments) { return; }
    let arg = nodes[arguments.start].token;
    let parameter = type_parameter_index(source, nodes, generics, arguments);
    if parameter < 0 {
        let kind = primitive_type(source, arg);
        if kind != TYPE_STRING && kind != TYPE_NUMBER && kind != TYPE_BOOLEAN && kind != TYPE_BIGINT { return; }
        if parent.class_declaration && check_inherited_implementation(checker, source, path,
            checker.declaration_base + owner, checker.declaration_base + target, arguments) { return; }
    } else if generics.end - generics.start != class.generic_count { return; }
    let empty = Span { start: 0, end: 0 };
    let shape = if parent.interface_type { declaration_type_shape(nodes, parent) } else { empty };
    let start = interface_heritage_end(nodes, shape.start, shape.end);
    let origin = checker.declaration_base + owner;
    for index in origin + 1..origin + 1 + class.class_member_count {
        let method .= checker.all_declarations[index];
        // A conflicting implementation takes precedence over missing keys.
        if parent.interface_type && parameter < 0 && class.generic_count == 0 && !method.function_declaration &&
           !method.static_member && !method.static_block && method.computed_key < 0 {
            let key = object_member_name(source, method.name);
            let first, last = own_property_annotation(checker, source, key, start, shape.end);
            if type_parameter_index(source, nodes, outer, Span { start: first, end: last }) != 0 { continue; }
            let supplied = class_field_primitive(checker, source, index);
            if (supplied == TYPE_NUMBER || supplied == TYPE_STRING || supplied == TYPE_BOOLEAN || supplied == TYPE_BIGINT) &&
               supplied != primitive_type(source, arg) && !scan_spells(source, method.name.end, "?") {
                var args = Diagnostics {};
                args.text.push('<');
                append_token(source, arg, args.text);
                args.text.push('>');
                begin_contract_error(checker, source, path, method.name, class.name, parent.name, owner, args.text);
                let message = checker.diagnostics;
                append_type(message, supplied);
                message.text.append("' is not assignable to type '");
                append_token(source, arg, message.text);
                message.text.append("'.\n");
            }
            continue;
        }
        if !method.function_declaration || method.static_member || method.computed_key >= 0 ||
           method.accessor != 0 || method.parameter_end != method.parameter_start + 1 ||
           method.generic_count > 1 || (method.generic_count == 1 && method.generic_end != method.generic_start + 1) { continue; }
        let name = object_member_name(source, method.name);
        if single_instance_method(checker, source, origin, name) != index { continue; }
        var required = empty;
        var parameter_type_span = empty;
        var return_type_span = empty;
        var expected_name = method.name;
        if parent.class_declaration {
            let member = single_instance_method(checker, source, checker.declaration_base + target, name);
            if member < 0 { continue; }
            let expected .= checker.all_declarations[member];
            if expected.accessor != 0 || expected.parameter_end != expected.parameter_start + 1 ||
               expected.generic_count > 1 || (expected.generic_count == 1 && expected.generic_end != expected.generic_start + 1) { continue; }
            let wanted .= checker.parameters[expected.parameter_start];
            if wanted.optional || wanted.rest || wanted.binding >= 0 || wanted.default_value >= 0 { continue; }
            if expected.generic_count > 0 { required = Span { start: expected.generic_start, end: expected.generic_end }; }
            expected_name = wanted.name;
            parameter_type_span = Span { start: wanted.type_start, end: wanted.type_end };
            return_type_span = Span { start: expected.type_start, end: expected.type_end };
        } else {
            let first, last = own_property_annotation(checker, source, name, start, shape.end);
            if first >= last { continue; }
            let next, end = own_property_annotation(checker, source, name, last, shape.end);
            if next < end { continue; }
            let expected = callable_annotation(checker, source, first, last);
            required = expected.generics;
            if expected.parameters.end != expected.parameters.start + 2 ||
               required.end - required.start != expected.generic_count || expected.generic_count > 1 { continue; }
            let wanted .= nodes[expected.parameters.start];
            if wanted.optional || wanted.rest { continue; }
            expected_name = wanted.token;
            parameter_type_span = Span { start: expected.parameters.start + 1, end: expected.parameters.end };
            return_type_span = expected.returns;
        }
        let actual .= checker.parameters[method.parameter_start];
        if actual.optional || actual.rest || actual.binding >= 0 || actual.default_value >= 0 ||
           spells(source, actual.name, "this") || spells(source, expected_name, "this") { continue; }
        // A non-generic method inherits the class span for name lookup.
        let provided = if method.generic_count == 0 { empty } else { Span { start: method.generic_start, end: method.generic_end } };
        let input, flexible = contract_atom(checker, source, Span { start: actual.type_start, end: actual.type_end },
                                            provided, empty, empty);
        var result, inferred = contract_atom(checker, source, Span { start: method.type_start, end: method.type_end },
                                             provided, empty, empty);
        let formal, abstract_input = contract_atom(checker, source, parameter_type_span, required, outer, arguments);
        let returned, abstract_result = contract_atom(checker, source, return_type_span, required, outer, arguments);
        // Reuse the contract's primitive spelling for an inferred literal
        // return of that type, so parameter incompatibilities are still checked.
        if returned >= 0 && !abstract_result && method.type_start == method.type_end && method.body >= 0 &&
           !method.async_function && !method.generator && parent.interface_type {
            let value = sole_block_return(checker, method.body);
            if value >= 0 {
                let literal = literal_assignment_field(checker, source, value);
                if !literal.array && literal.types == primitive_type(source, nodes[returned].token) { result = returned; }
            }
        }
        if input < 0 || result < 0 || formal < 0 || returned < 0 { continue; }
        let parameter_type = source[nodes[formal].token.start..nodes[formal].token.end];
        let result_type = source[nodes[returned].token.start..nodes[returned].token.end];
        let incompatible = !flexible && (abstract_input || !spells(source, nodes[input].token, parameter_type));
        if !incompatible && (inferred || (!abstract_result && spells(source, nodes[result].token, result_type))) { continue; }
        var args = Diagnostics {};
        args.text.push('<');
        append_token(source, arg, args.text);
        args.text.push('>');
        begin_contract_error(checker, source, path, method.name, class.name, parent.name, owner, args.text);
        let message = checker.diagnostics;
        append_contract_method(checker, source, provided, actual.name, input, result, message);
        message.text.append("' is not assignable to type '");
        append_contract_method(checker, source, required, expected_name, formal, returned, message);
        message.text.append("'.\n  ");
        if incompatible {
            append_parameter_conflict(source, actual.name, expected_name, message);
            message.text.append("      ");
        } else { message.text.append("  "); }
        let from = if incompatible { formal } else { result };
        let to = if incompatible { input } else { returned };
        append_signature_mismatch(checker, source, Span { start: from, end: from + 1 },
                                  Span { start: to, end: to + 1 }, false, false, message, false);
        if !incompatible && abstract_result {
            message.text.append("    ");
            append_parameter_mismatch(message, source[nodes[result].token.start..nodes[result].token.end], result_type, "");
        }
    }
}

fn missing_static_exports(checker: Checker&, source: const u8[:], child: i64, parent: i64, detail: Diagnostics&) {
    let declarations = checker.declarations;
    if !declared_namespace_has_value(checker, source, child) { return; }
    var missing: Span[5] = default<Span[5]>();
    var count = 0;
    for index in parent + 1..declarations[parent].namespace_end {
        let field .= declarations[index];
        if field.namespace_owner != parent || field.class_member || field.executable_statement || field.module_import ||
           field.alias || field.export_list || !exported_namespace_child(declarations, field) { continue; }
        if field.namespace_declaration && !declared_namespace_has_value(checker, source, index) { continue; }
        let key = source[field.name.start..field.name.end];
        if own_namespace_member(checker, source, parent, key, false, field.namespace_declaration, true) != index ||
           scoped_namespace_member(checker, source, child, key, false, false, true) >= 0 { continue; }
        let nested = scoped_namespace_member(checker, source, child, key, false, true, true);
        if nested >= 0 && declared_namespace_has_value(checker, source, nested) { continue; }
        if count < 5 { missing[count] = Span { start: field.name.start, end: field.name.end }; }
        count += 1;
    }
    if count == 0 { return; }
    let name = declarations[child].name;
    detail.text.append("  Types of property '");
    append_token(source, name, detail.text);
    detail.text.append("' are incompatible.\n    ");
    var actual = Diagnostics {};
    var required = Diagnostics {};
    actual.text.append("typeof ");
    append_token(source, declarations[declarations[child].namespace_owner].name, actual.text);
    actual.text.push('.');
    append_token(source, name, actual.text);
    required.text.append("typeof ");
    append_token(source, declarations[declarations[parent].namespace_owner].name, required.text);
    required.text.push('.');
    append_token(source, name, required.text);
    let shown = if count > 5 { 4 } else { count };
    report_missing_required_properties(detail, "", checker.position, actual.text, required.text, source,
                                       missing[..shown], count - shown, false, true);
}

// An exported value in a class's merged namespace can shadow an inherited static member.
fn merged_static_difference(checker: Checker&, source: const u8[:], owner: i64, base: i64, detail: Diagnostics&) {
    let derived .= checker.declarations[owner];
    let parent .= checker.all_declarations[base];
    if derived.namespace_owner >= 0 || parent.namespace_owner >= 0 { return; }
    let child = get(checker.namespace_declarations, source[derived.name.start..derived.name.end]);
    if child == null { return; }
    let inherited = get(checker.namespace_declarations, source[parent.name.start..parent.name.end]);
    for index in child + 1..checker.declarations[child].namespace_end {
        let member .= checker.declarations[index];
        if member.namespace_owner != child || member.class_member ||
           !exported_namespace_child(checker.declarations, member) { continue; }
        let key = source[member.name.start..member.name.end];
        if member.namespace_declaration && inherited != null {
            let previous = scoped_namespace_member(checker, source, inherited, key, false, true, true);
            if previous >= 0 && checker.declarations[previous].namespace_owner >= 0 {
                missing_static_exports(checker, source, index, previous, detail);
                if detail.text.len > 0 { return; }
            }
        } else if member.function_declaration {
            if own_namespace_member(checker, source, child, key, false, false, true) != index { continue; }
            var prior = lookup_class_member_key(checker, source, base, true, key, SymbolSource.None);
            if prior < 0 && inherited != null {
                let previous = scoped_namespace_member(checker, source, inherited, key, false, false, true);
                if previous >= 0 { prior = checker.declaration_base + previous; }
            }
            if prior < 0 { continue; }
            let expected, method = class_contract_type(checker, source, prior);
            var difference = contract_difference(checker, source, checker.declaration_base + index, expected, method, false);
            // Any matching public overload satisfies the inherited signature.
            // The implementation signature is not part of the exported type.
            if member.body < 0 && difference.index >= 0 {
                for next in index + 1..checker.declarations[child].namespace_end {
                    let other .= checker.declarations[next];
                    if other.namespace_owner != child || !other.function_declaration || other.class_member ||
                       other.body >= 0 || !spells(source, other.name, key) { break; }
                    let alternative = contract_difference(checker, source, checker.declaration_base + next, expected, method, false);
                    if alternative.index < 0 { difference = alternative; break; }
                }
            }
            if difference.index >= 0 {
                append_contract_difference(detail, source, difference, member.name);
                return;
            }
        }
    }
}

fn base_property_contract(checker: Checker&, source: const u8[:], base: i64, name: const u8[:]) -> u8, bool {
    let first = base - checker.declaration_base + 1;
    for index in first..first + checker.all_declarations[base].class_member_count {
        let field .= checker.declarations[index];
        if field.static_member || field.static_block { continue; }
        if is_constructor(source, field) {
            for &parameter in checker.parameters[field.parameter_start..field.parameter_end] {
                if !parameter.property || !spells(source, parameter.name, name) { continue; }
                var expected = ambient_primitive_type(source, checker.type_members, parameter.type_start, parameter.type_end);
                if parameter.optional && checker.strict_null_checks && expected != TYPE_UNKNOWN { expected |= TYPE_UNDEFINED; }
                return expected, parameter.optional;
            }
        } else if field.computed_key < 0 && object_member_name(source, field.name) == name {
            return class_field_primitive(checker, source, checker.declaration_base + index), scan_spells(source, field.name.end, "?");
        }
    }
    return TYPE_UNKNOWN, false;
}

// A parameter property is compared as part of the instance, so a conflict
// belongs on the derived class rather than on the constructor parameter.
fn parameter_property_difference(checker: Checker&, source: const u8[:], owner: i64, base: i64, detail: Diagnostics&) {
    let derived .= checker.declarations[owner];
    for index in owner + 1..owner + 1 + derived.class_member_count {
        let constructor .= checker.declarations[index];
        if !is_constructor(source, constructor) { continue; }
        for &parameter in checker.parameters[constructor.parameter_start..constructor.parameter_end] {
            if !parameter.property { continue; }
            var actual = ambient_primitive_type(source, checker.type_members, parameter.type_start, parameter.type_end);
            if actual == TYPE_UNKNOWN { continue; }
            let name = object_member_name(source, parameter.name);
            var expected, optional = base_property_contract(checker, source, base, name);
            if expected == TYPE_UNKNOWN { continue; }
            if parameter.optional && checker.strict_null_checks { actual |= TYPE_UNDEFINED; }
            if optional && checker.strict_null_checks && !checker.exact_optional_property_types &&
               (actual & TYPE_UNDEFINED) != 0 { expected |= TYPE_UNDEFINED; }
            if !assignable(actual, expected, checker.strict_null_checks) {
                append_contract_difference(detail, source, ContractDifference { actual: actual, expected: expected }, parameter.name);
                return;
            }
            if parameter.optional && !optional {
                detail.text.append("  Property '");
                detail.text.append(name);
                detail.text.append("' is optional in type '");
                append_token(source, derived.name, detail.text);
                detail.text.append("' but required in type '");
                append_token(source, checker.all_declarations[base].name, detail.text);
                detail.text.append("'.\n");
                return;
            }
        }
    }
}

// An intersection has one contract per property. For example, the shared
// property of { x: string } & { x: number } must have type never.
fn check_intersection_contract(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64, alias: i64) {
    let contract .= checker.declarations[alias];
    let first = contract.type_start;
    let end = contract.type_end;
    let nodes = checker.type_members;
    if !contract.alias || contract.generic_count != 0 || first < 0 || first + 1 >= end { return; }
    var bases: i64[>..] = [];
    var expand = false;
    var suffix = Diagnostics {};
    for at in first..end {
        let part .= nodes[at];
        if part.kind != TypeSyntaxKind.Name || part.keyof || part.end != at + 1 || part.intersection != (at != first) { return; }
        let base = local_record_declaration(checker, source, Span { start: at, end: at + 1 }, alias);
        if base < 0 || contains(checker.augmentation_heads, checker.declaration_base + base) { return; }
        let parent .= checker.declarations[base];
        if (!parent.class_declaration && !parent.interface_type) || parent.generic_count != 0 { return; }
        expand = expand || parent.class_declaration;
        bases.push(base);
    }
    // A class contributes its instance type. Pure interface intersections
    // retain the alias in the diagnostic.
    let label = if expand { nodes[first].token } else { contract.name };
    if expand {
        for at in first + 1..end {
            suffix.text.append(" & ");
            append_token(source, nodes[at].token, suffix.text);
        }
    }
    let declaration .= checker.declarations[owner];
    for index in owner + 1..owner + 1 + declaration.class_member_count {
        let member .= checker.declarations[index];
        if member.static_member || member.static_block || member.function_declaration || member.computed_key >= 0 { continue; }
        let key = object_member_name(source, member.name);
        var expected = TYPE_UNKNOWN;
        var optional = true;
        for base in bases {
            let parent .= checker.declarations[base];
            var types = TYPE_UNKNOWN;
            var partial = false;
            if parent.class_declaration {
                types, partial = base_property_contract(checker, source, checker.declaration_base + base, key);
            } else {
                let fields = declaration_type_shape(nodes, parent);
                let start, last = own_property_annotation(checker, source, key, fields.start, fields.end);
                if start >= last { continue; }
                types = ambient_primitive_type(source, nodes, start, last);
                partial = nodes[start - 1].optional;
            }
            if types == TYPE_UNKNOWN { continue; }
            if partial && checker.strict_null_checks && !checker.exact_optional_property_types { types |= TYPE_UNDEFINED; }
            optional = optional && partial;
            expected = if expected == TYPE_UNKNOWN { types } else { expected & types };
            if expected == TYPE_UNKNOWN { expected = TYPE_NEVER; break; }
        }
        if expected != TYPE_UNKNOWN {
            check_contract_member(checker, source, path, declaration.name, label,
                                  checker.declaration_base + index, expected, false, optional, -1, suffix.text);
        }
    }
}

fn check_class_contracts(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64, base: i64) {
    let declaration .= checker.declarations[owner];
    var entry = declaration.implements_start;
    while entry >= 0 && entry < declaration.type_end {
        let next = checker.type_members[entry].end;
        let target = local_record_declaration(checker, source, Span { start: entry, end: next }, owner);
        if target < 0 && checker.type_members[entry].kind == TypeSyntaxKind.Generic {
            check_builtin_array_contract(checker, source, path, owner, entry, next);
        } else if target < 0 && entry + 1 == next {
            check_wrapper_contract(checker, source, path, owner, entry);
        }
        if declaration.class_index_start >= 0 && target >= 0 && checker.declarations[target].interface_type {
            check_index_contract(checker, source, path, owner, target, Span { start: entry + 1, end: next });
        }
        let node .= checker.type_members[entry];
        let qualified = node.kind == TypeSyntaxKind.Qualified && node.arguments == 1 && node.base_end == next &&
                        declaration.generic_count > 0 && target >= 0 && checker.declarations[target].interface_type;
        if qualified || (target >= 0 && node.kind == TypeSyntaxKind.Generic &&
                         (checker.declarations[target].interface_type || checker.declarations[target].class_declaration)) {
            // A qualified reference stores its namespace path before the arguments.
            let arguments = if qualified {
                type_argument_view(checker, TypeView { syntax: Span { start: entry, end: next }, owner: owner }, 0).syntax
            } else { Span { start: entry + 1, end: next } };
            let before = checker.diagnostics.text.len;
            check_generic_methods(checker, source, path, owner, target, arguments);
            if before == checker.diagnostics.text.len {
                check_generic_interface_fields(checker, source, path, checker.declaration_base + owner,
                                               checker.declaration_base + target, declaration.name, arguments, true);
            }
        }
        if declaration.generic_count > 0 {
            if target >= 0 && entry + 1 == next {
                check_generic_method_input(checker, source, path, owner, target, Span { start: 0, end: 0 }, -1);
            }
            entry = next;
            continue;
        }
        if target >= 0 && checker.declarations[target].interface_type && checker.declarations[target].generic_count == 0 {
            check_implemented_interface(checker, source, path, owner, target);
        } else if target >= 0 && checker.declarations[target].class_declaration && checker.declarations[target].generic_count == 0 {
            check_implemented_class(checker, source, path, owner, target);
        } else if target >= 0 && entry + 1 == next {
            check_intersection_contract(checker, source, path, owner, target);
        } else if target < 0 {
            check_builtin_function_contract(checker, source, path, owner, entry, next);
        }
        entry = next;
    }
    if base < checker.declaration_base || base >= checker.declaration_base + checker.declarations.len { return; }
    if declaration.class_index_start >= 0 && declaration.initializer >= 0 {
        let heritage .= checker.expressions[ungroup(checker.expressions, declaration.initializer)];
        check_index_contract(checker, source, path, owner, base - checker.declaration_base,
                             Span { start: heritage.type_start, end: heritage.type_end });
    }
    let generic = checker.all_declarations[base].generic_count != 0;
    collect_class_members(checker, base);
    var incompatible = false;
    var difference = ContractDifference {};
    var static_name = declaration.name;
    for index in owner + 1..owner + 1 + declaration.class_member_count {
        let field .= checker.declarations[index];
        if field.static_block || spells(source, field.name, "constructor") { continue; }
        let prior = overridden_member(checker, source, index, base);
        if prior < checker.declaration_base || prior >= checker.declaration_base + checker.declarations.len { continue; }
        if check_override_field(checker, source, path, owner, base, index, prior) {
            incompatible = true;
            continue;
        }
        if generic { continue; }
        if field.function_declaration && !field.static_member && field.accessor == 0 && field.computed_key < 0 &&
           field.parameter_start < field.parameter_end && source[field.name.start] != '#' {
            let name = object_member_name(source, field.name);
            let instance = checker.declaration_base + owner;
            let actual = checker.declaration_base + index;
            let empty = Span { start: 0, end: 0 };
            var detail = Diagnostics {};
            if single_instance_method(checker, source, instance, name) == actual &&
               single_instance_method(checker, source, base, name) == prior &&
               method_parameter_difference(checker, source, instance, base, actual, prior, empty, empty, "  ", detail) {
                begin_contract_error(checker, source, path, field.name, declaration.name, checker.all_declarations[base].name, owner);
                checker.diagnostics.text.append(detail.text);
                incompatible = true;
                continue;
            }
        }
        let expected, method = class_contract_type(checker, source, prior);
        let original .= checker.all_declarations[prior];
        if method && original.parameter_start == original.parameter_end && original.generic_count == 0 &&
           check_receiver_predicate(checker, source, path, owner, base - checker.declaration_base,
                                    checker.declaration_base + index, Span { start: original.type_start, end: original.type_end }) {
            incompatible = true;
            continue;
        }
        let optional = scan_spells(source, original.name.end, "?");
        if field.static_member {
            if difference.index < 0 {
                difference = contract_difference(checker, source, checker.declaration_base + index, expected, method, optional);
                static_name = checker.all_declarations[prior].name;
            }
        } else if check_contract_member(checker, source, path, declaration.name, checker.all_declarations[base].name,
                                        checker.declaration_base + index, expected, method, optional, owner) {
            incompatible = true;
        }
    }
    if incompatible {
        check_class_method_results(checker, source, path, owner, base, false);
        return;
    }
    if generic || declaration.generic_count > 0 { return; }
    let actual = checker.declaration_base + owner;
    var conflict = class_restriction(checker, actual, base, false);
    let key, supplied, required = class_index_difference(checker, source, actual, base);
    var detail = Diagnostics {};
    if conflict.supplied < 0 && key.len == 0 { parameter_property_difference(checker, source, owner, base, detail); }
    let static_side = conflict.supplied < 0 && key.len == 0 && detail.text.len == 0;
    if static_side { conflict = class_restriction(checker, actual, base, true); }
    if static_side && conflict.supplied < 0 && difference.index < 0 {
        if checker.namespace_declarations.count == 0 { return; }
        merged_static_difference(checker, source, owner, base, detail);
        if detail.text.len == 0 { return; }
    }
    seek_diagnostic(checker, source, declaration.name.start);
    let message = checker.diagnostics;
    append_diagnostic_position(message, path, checker.position);
    message.text.append(if static_side { "TS2417: Class static side 'typeof " } else { "TS2415: Class '" });
    append_token(source, declaration.name, message.text);
    message.text.append(if static_side { "' incorrectly extends base class static side 'typeof " } else { "' incorrectly extends base class '" });
    append_token(source, checker.all_declarations[base].name, message.text);
    message.text.append("'.\n");
    if conflict.supplied >= 0 {
        append_class_restriction(checker, conflict, actual, base);
    } else if key.len > 0 {
        message.text.append("  '");
        message.text.append(key);
        message.text.append("' index signatures are incompatible.\n    Type '");
        append_type(message, supplied);
        message.text.append("' is not assignable to type '");
        append_type(message, required);
        message.text.append("'.\n");
        append_union_mismatch(message, supplied, required, false, "", "    ");
    } else if detail.text.len > 0 {
        message.text.append(detail.text);
    } else {
        append_contract_difference(message, source, difference, static_name);
    }
    checker.failed = true;
}
