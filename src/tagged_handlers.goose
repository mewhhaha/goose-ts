// A distributed union, a factory returning a mapped handler method, and
// the instantiated method have separate declaration origins.
struct TaggedMatcher {
    tag: Span,
    method: Span = Span { start: 0, end: 0 },
    cases: Span = Span { start: 0, end: 0 },
    direct: bool = false,
    curried: bool = false,
}

fn matcher_shape(checker: Checker&, source: const u8[:], owner: i64, syntax: Span) -> Span {
    if syntax.start >= syntax.end { return syntax; }
    let node .= checker.type_members[syntax.start];
    if (node.kind != TypeSyntaxKind.Generic && node.kind != TypeSyntaxKind.Qualified) ||
       node.arguments != 1 || node.end != syntax.end || node.base_end != syntax.end { return syntax; }
    let view = TypeView { syntax: syntax, owner: owner };
    let target = type_view_declaration(checker, source, view);
    let identity = if target >= 0 {
        callback_preserving_alias(checker, source, target, declaration_type_shape(checker.type_members, checker.declarations[target]))
    } else { imported_named_type(checker, source, syntax, true).preserves_object_callbacks };
    return if identity { type_argument_view(checker, view, 0).syntax } else { syntax };
}

// keyof A extends infer T ? T extends keyof A ?
//   { readonly tag: T } & { readonly [K in keyof A[T]]: A[T][K] } : never : never
fn publish_distributed_tag(program: Program&, checker: Checker&, source: const u8[:], offset: i64, owner: i64) {
    let alias .= checker.declarations[owner];
    let nodes = checker.type_members;
    let at = alias.type_start;
    let end = alias.type_end;
    if at + 22 > end || !nodes[at].keyof || nodes[at + 1].kind != TypeSyntaxKind.Conditional ||
       nodes[at + 2].kind != TypeSyntaxKind.Infer || nodes[at + 3].kind != TypeSyntaxKind.TypeParameter ||
       nodes[at + 5].kind != TypeSyntaxKind.Conditional || !nodes[at + 6].keyof ||
       !spells(source, nodes[end - 1].token, "never") || !spells(source, nodes[end - 2].token, "never") { return; }
    let input = object_member_name(source, nodes[alias.generic_start].token);
    let key = object_member_name(source, nodes[at + 3].token);
    if !spells(source, nodes[at].token, input) || !spells(source, nodes[at + 4].token, key) ||
       !spells(source, nodes[at + 6].token, input) { return; }
    let body = matcher_shape(checker, source, owner, Span { start: at + 7, end: end - 2 });
    let shape = body.start;
    if shape + 13 != body.end || nodes[shape].kind != TypeSyntaxKind.Object || nodes[shape].end != shape + 3 ||
       nodes[shape + 1].kind != TypeSyntaxKind.ObjectProperty || !nodes[shape + 1].readonly_property ||
       !spells(source, nodes[shape + 2].token, key) || !nodes[shape + 3].intersection ||
       nodes[shape + 3].kind != TypeSyntaxKind.Mapped || nodes[shape + 3].end != end - 2 ||
       !scan_spells(source, nodes[shape + 3].token.end, "readonly") ||
       nodes[shape + 4].kind != TypeSyntaxKind.MappedKey || !nodes[shape + 5].keyof ||
       nodes[shape + 6].kind != TypeSyntaxKind.IndexSuffix || nodes[shape + 9].kind != TypeSyntaxKind.IndexSuffix ||
       nodes[shape + 11].kind != TypeSyntaxKind.IndexSuffix ||
       !spells(source, nodes[shape + 5].token, input) || !spells(source, nodes[shape + 7].token, key) ||
       !spells(source, nodes[shape + 8].token, input) || !spells(source, nodes[shape + 10].token, key) ||
       !spells(source, nodes[shape + 12].token, object_member_name(source, nodes[shape + 4].token)) { return; }
    insert(program.tagged_matchers, checker.declaration_base + owner,
           TaggedMatcher { tag: projected_member_span(offset, nodes[shape + 1].token) });
}

// In a returned object the payload parameter belongs to the enclosing
// alias, while the cases parameter belongs to the method overload.
fn matcher_overload(checker: Checker&, source: const u8[:], owner: i64, signature: CallableAnnotation) -> i64, Token {
    let empty = Token { kind: TokenKind.End, start: 0, end: 0, line_break: false };
    let alias .= checker.declarations[owner];
    let nodes = checker.type_members;
    let mapped = signature.generics.start + 1;
    if signature.generic_count != 1 || mapped + 5 >= signature.generics.end ||
       nodes[mapped].kind != TypeSyntaxKind.Mapped || nodes[mapped].end != signature.generics.end ||
       nodes[mapped + 1].kind != TypeSyntaxKind.MappedKey || nodes[mapped + 2].kind != TypeSyntaxKind.Name ||
       nodes[mapped + 2].end != mapped + 5 || !spells(source, nodes[mapped + 2].token,
           object_member_name(source, nodes[alias.generic_start].token)) { return 0, empty; }
    let key = literal_type_index(checker, mapped + 3, mapped + 5);
    if key.kind != TokenKind.String { return 0, empty; }
    let callback = callable_annotation(checker, source, mapped + 5, nodes[mapped].end);
    if callback.parameters.start >= callback.parameters.end || callback.generic_count > 0 { return 0, empty; }
    let arg, last = required_object_parameter(checker, source, callback.parameters.start, false);
    if arg.start >= arg.end || last != callback.parameters.end || nodes[arg.start].base_end != arg.end { return 0, empty; }
    let generics = Span { start: alias.generic_start, end: alias.generic_end };
    let slot, tag = extract_discriminator(checker, source, arg.start, owner, generics, nodes[mapped + 1].token);
    if slot != 0 || object_member_name(source, key) != object_member_name(source, tag) ||
       signature.parameters.start >= signature.parameters.end { return 0, empty; }
    let first, next = required_object_parameter(checker, source, signature.parameters.start, false);
    if first.start >= first.end { return 0, empty; }
    if next == signature.parameters.end {
        if type_parameter_index(source, nodes, signature.generics, first) != 0 { return 0, empty; }
        return 1, tag;
    }
    let second, end = required_object_parameter(checker, source, next, false);
    if end != signature.parameters.end || type_parameter_index(source, nodes, generics, first) != 0 ||
       type_parameter_index(source, nodes, signature.generics, second) != 0 { return 0, empty; }
    return 2, tag;
}

fn publish_tagged_matcher_factory(program: Program&, checker: Checker&, source: const u8[:], offset: i64,
                                  owner: i64, signature: CallableAnnotation) {
    let result = TypeView { syntax: signature.returns, owner: owner };
    let nodes = checker.type_members;
    if nodes[result.syntax.start].arguments != 1 ||
       type_parameter_index(source, nodes, signature.generics, type_argument_view(checker, result, 0).syntax) != 0 { return; }
    let target = type_view_declaration(checker, source, result);
    if target < 0 { return; }
    let alias .= checker.declarations[target];
    if !alias.alias || alias.generic_count != 1 { return; }
    let shape = matcher_shape(checker, source, target, declaration_type_shape(nodes, alias));
    if shape.start >= shape.end { return; }
    var object = shape.start;
    if nodes[object].kind == TypeSyntaxKind.Mapped { object = nodes[object].end; }
    if object >= shape.end || nodes[object].kind != TypeSyntaxKind.Object || nodes[object].end != shape.end ||
       (object != shape.start && !nodes[object].intersection) { return; }
    var member = object + 1;
    while member < shape.end {
        let at = member;
        member = nodes[at].end;
        if member <= at { return; }
        if nodes[at].kind != TypeSyntaxKind.ObjectProperty || at + 2 >= nodes[at].end ||
           nodes[at + 1].kind != TypeSyntaxKind.Object || nodes[at + 1].end != nodes[at].end { continue; }
        var matcher = TaggedMatcher { tag: Span { start: 0, end: 0 }, method: projected_member_span(offset, nodes[at].token) };
        var index = at + 2;
        while index < nodes[at].end && nodes[index].kind == TypeSyntaxKind.GenericFunction {
            let method = callable_annotation(checker, source, index, nodes[index].end);
            let arity, field = matcher_overload(checker, source, target, method);
            if arity == 0 || (matcher.tag.start < matcher.tag.end &&
               object_member_name(source, field) != source[matcher.tag.start - offset..matcher.tag.end - offset]) { break; }
            matcher.tag = projected_member_span(offset, field);
            if arity == 1 { matcher.curried = true; } else { matcher.direct = true; }
            index = nodes[index].end;
        }
        if index == nodes[at].end {
            insert(program.tagged_matchers, checker.declaration_base + owner, matcher);
            return;
        }
    }
}

fn matcher_value_reference(checker: Checker&, source: const u8[:], expressions: const Expression[:], owner: i64, value: i64) -> i64 {
    let member .= imported_value_member(checker, source, checker.declarations, expressions, owner, value);
    if member.has_value { return member.value_origin; }
    let local = module_value_reference(checker, source, expressions, owner, value);
    return if local >= 0 { checker.declaration_base + local } else { -1 };
}

fn publish_tagged_matcher(program: Program&, checker: Checker&, source: const u8[:], offset: i64, owner: i64) {
    let declaration .= checker.declarations[owner];
    if declaration.type_start != declaration.type_end || declaration.binding_leaf || !spells(source, declaration.keyword, "const") ||
       contains(program.tagged_matchers, checker.declaration_base + owner) { return; }
    let call .= checker.expressions[ungroup(checker.expressions, declaration.initializer)];
    if call.kind != ExpressionKind.Call || call.type_arguments != 1 || call.alternate != 0 ||
       call.optional || call.construct || call.type_start >= call.type_end { return; }
    let origin = matcher_value_reference(checker, source, checker.expressions, owner, call.left);
    let factory = get(program.tagged_matchers, origin);
    if factory == null || factory.method.start == factory.method.end || factory.cases.start < factory.cases.end { return; }
    var matcher = factory;
    let nodes = checker.type_members;
    let alias = type_view_declaration(checker, source, TypeView { syntax: Span { start: call.type_start, end: call.type_end }, owner: owner });
    if alias < 0 || !checker.declarations[alias].alias || checker.declarations[alias].generic_count > 0 { return; }
    let view = TypeView { syntax: declaration_type_shape(nodes, checker.declarations[alias]), owner: alias };
    let distributed = get(program.tagged_matchers, delegation_container_origin(checker, source, view));
    if distributed == null || distributed.method.start < distributed.method.end ||
       program.sources[distributed.tag.start..distributed.tag.end] != program.sources[matcher.tag.start..matcher.tag.end] { return; }
    let table = type_argument_view(checker, view, 0).syntax;
    if table.start >= table.end || nodes[table.start].kind != TypeSyntaxKind.Object || nodes[table.start].end != table.end { return; }
    var active: i64[>..<] = [];
    var properties: BindingProperty[>..<] = [];
    var cases: BindingProperty[>..<] = [];
    var index = table.start + 1;
    while index < table.end {
        let entry .= nodes[index];
        if entry.kind != TypeSyntaxKind.ObjectProperty || entry.optional || index + 1 >= entry.end ||
           nodes[index + 1].kind != TypeSyntaxKind.Object || nodes[index + 1].end != entry.end { return; }
        let fields, _ = publish_binding_properties(program, checker, source, checker.declarations, offset,
                                                    Span { start: index + 1, end: entry.end }, active, properties);
        let start = program.binding_properties.len;
        var name = entry.token;
        name.start += offset;
        name.end += offset;
        let literal = program.property_literals.len;
        program.property_literals.push(name);
        program.binding_properties.push(BindingProperty { projected_start: start as i32, name: matcher.tag,
            parameter: CallbackParameter { types: TYPE_STRING }, literals: Span { start: literal, end: literal + 1 },
            readonly_property: true });
        for i in fields.start..fields.end {
            var field = program.binding_properties[i];
            field.readonly_property = true;
            program.binding_properties.push(field);
        }
        cases.push(BindingProperty { name: projected_member_span(offset, entry.token),
                   parameter: CallbackParameter { properties: Span { start: start, end: program.binding_properties.len } } });
        index = entry.end;
    }
    let first = program.binding_properties.len;
    program.binding_properties.append(cases[..]);
    matcher.cases = Span { start: first, end: program.binding_properties.len };
    insert(program.tagged_matchers, checker.declaration_base + owner, matcher);
}

fn apply_tagged_matcher(checker: Checker&, source: const u8[:], expressions: const Expression[:], owner: i64, call: const Expression&) {
    if call.optional || call.construct || call.spread_arguments || call.type_arguments > 0 { return; }
    let method .= expressions[ungroup(expressions, call.left)];
    if method.kind != ExpressionKind.Property { return; }
    let index = pipeline_argument(expressions, call, (call.alternate - 1) as i32);
    if index < 0 || expressions[index].kind != ExpressionKind.Object { return; }
    let origin = matcher_value_reference(checker, source, expressions, owner, method.left);
    let matcher = get(checker.tagged_matchers, origin);
    if matcher == null || matcher.cases.start >= matcher.cases.end || (call.alternate == 1 && !matcher.curried) ||
       (call.alternate == 2 && !matcher.direct) ||
       !spells(source, method.token, checker.published_sources[matcher.method.start..matcher.method.end]) { return; }
    var item = expressions[index].left;
    while item >= 0 {
        let field .= expressions[item];
        item = field.right;
        if field.left < 0 || field.alternate >= 0 || expressions[field.left].kind != ExpressionKind.Arrow { continue; }
        let entry, found = json_named_property(checker, matcher.cases, object_member_name(source, field.token));
        if found {
            checker.has_imported_binding_properties = true;
            insert(checker.tagged_handler_inputs, field.left, ArrayCallbackContext { parameters: 1, element_properties: entry.properties });
        }
    }
}

// A mapped handler gets the member of the input union whose discriminator
// equals the handler's property name. Keep the carrier slot and discriminator
// from the declaration so namespace imports and renamed exports work alike.
struct TaggedHandler {
    container: DelegationContainer = DelegationContainer {},
    discriminator: Span = Span { start: 0, end: 0 },
    minimum: i32 = 0,
    maximum: i32 = 0,
}

struct TaggedClassBase {
    signature: i64,
    returned: Span,
    fields: Span,
}

fn publish_tagged_class_base(program: Program&, checker: Checker&, source: const u8[:], offset: i64,
                             owner: i64, signature: i64, returned: Span) {
    let origin = checker.declaration_base + owner;
    if contains(program.class_constructor_results, origin) { return; }
    let start = program.binding_properties.len;
    let declaration .= checker.declarations[owner];
    for &field in checker.declarations[owner + 1..owner + 1 + declaration.class_member_count] {
        if field.static_member || field.computed_key >= 0 || field.function_declaration ||
           field.type_start >= field.type_end || field.name.kind != TokenKind.Identifier { continue; }
        let types = ambient_primitive_type(source, checker.type_members, field.type_start, field.type_end);
        let next = scan(source, field.name.end);
        if types != TYPE_UNKNOWN && !spells(source, next, "?") {
            program.binding_properties.push(BindingProperty { name: projected_member_span(offset, field.name),
                                                              parameter: CallbackParameter { types: types } });
        }
    }
    insert(program.class_constructor_results, origin, TaggedClassBase { signature: signature, returned: returned,
           fields: Span { start: start, end: program.binding_properties.len } });
}

struct TaggedHandlerOverloads {
    direct: TaggedHandler = TaggedHandler {},
    curried: TaggedHandler = TaggedHandler {},
}

fn extract_discriminator(checker: Checker&, source: const u8[:], start: i64, owner: i64,
                         generics: Span, expected: Token) -> i64, Token {
    let nodes = checker.type_members;
    let root .= nodes[start];
    let missing = Token { kind: TokenKind.End, start: 0, end: 0, line_break: false };
    if root.kind != TypeSyntaxKind.Generic || root.keyof || root.arguments != 2 || root.base_end != start + 5 ||
       !spells(source, root.token, "Extract") || !standard_type(checker.libraries, "Extract") ||
       type_view_target(checker, source, owner, "Extract") >= 0 || contains(checker.imports, "Extract") { return -1, missing; }
    let shape .= nodes[start + 2];
    let field .= nodes[start + 3];
    let value .= nodes[start + 4];
    if nodes[start + 1].argument_end != start + 2 || shape.kind != TypeSyntaxKind.Object || shape.end != root.base_end ||
       field.kind != TypeSyntaxKind.ObjectProperty || field.optional || field.end != root.base_end ||
       value.kind != TypeSyntaxKind.Name || value.keyof || value.end != root.base_end { return -1, missing; }
    if expected.kind == TokenKind.End {
        if !spells(source, value.token, "string") { return -1, missing; }
    } else if !spells(source, value.token, object_member_name(source, expected)) { return -1, missing; }
    let ordinal = type_parameter_index(source, nodes, generics, Span { start: start + 1, end: start + 2 });
    return ordinal, field.token;
}

// An intersection may reject extra keys. Accept the guard only when its
// false branch maps the complement of the same discriminator keys to never.
fn tagged_key_guard(checker: Checker&, source: const u8[:], owner: i64, generics: Span, cases: i64,
                    slot: i64, tag: Token) -> bool {
    let nodes = checker.type_members;
    let at = nodes[cases + 1].end;
    let end = nodes[cases].base_end;
    if at == end { return true; }
    if at + 17 != end || !nodes[at].intersection || nodes[at].kind != TypeSyntaxKind.Group || nodes[at].end != end ||
       !spells(source, nodes[at + 1].token, "unknown") || nodes[at + 2].kind != TypeSyntaxKind.Conditional ||
       type_parameter_index(source, nodes, generics, Span { start: at + 3, end: at + 4 }) != slot ||
       nodes[at + 4].kind != TypeSyntaxKind.Object || nodes[at + 4].end != at + 5 ||
       nodes[at + 5].kind != TypeSyntaxKind.Mapped || nodes[at + 6].kind != TypeSyntaxKind.MappedKey ||
       !nodes[at + 8].keyof || !spells(source, nodes[at + 8].token, object_member_name(source, nodes[cases].token)) ||
       !spells(source, nodes[end - 1].token, "never") { return false; }
    let exclude = TypeView { syntax: Span { start: at + 7, end: end - 1 }, owner: owner };
    if !projection_builtin(checker, source, exclude, "Exclude", 2) { return false; }
    let filter = at + 9;
    let missing = Token { kind: TokenKind.End, start: 0, end: 0, line_break: false };
    let argument, field = extract_discriminator(checker, source, filter, owner, generics, missing);
    if argument != slot || object_member_name(source, field) != object_member_name(source, tag) { return false; }
    let key = literal_type_index(checker, nodes[filter].base_end, nodes[filter].end);
    return key.kind == TokenKind.String && object_member_name(source, key) == object_member_name(source, tag);
}

fn tagged_handler_signature(checker: Checker&, source: const u8[:], offset: i64, owner: i64,
                            outer: CallableAnnotation) -> TaggedHandler, bool {
    let empty = TaggedHandler {};
    let nodes = checker.type_members;
    var generic = outer.generics.start;
    while generic < outer.generics.end {
        if generic + 1 < nodes[generic].base_end && nodes[generic + 1].kind == TypeSyntaxKind.Mapped { break; }
        generic = nodes[generic].end;
    }
    if generic >= outer.generics.end || outer.parameters.start >= outer.parameters.end { return empty, false; }
    let mapped = generic + 1;
    let domain = mapped + 2;
    if domain >= nodes[mapped].end || nodes[mapped + 1].kind != TypeSyntaxKind.MappedKey { return empty, false; }
    if nodes[domain].kind != TypeSyntaxKind.Generic { return empty, false; }
    let key = literal_type_index(checker, nodes[domain].base_end, nodes[domain].end);
    if key.kind != TokenKind.String || nodes[domain].base_end + 2 != nodes[domain].end { return empty, false; }
    let missing = Token { kind: TokenKind.End, start: 0, end: 0, line_break: false };
    let slot, tag = extract_discriminator(checker, source, domain, owner, outer.generics, missing);
    if slot < 0 || object_member_name(source, key) != object_member_name(source, tag) ||
       !tagged_key_guard(checker, source, owner, outer.generics, generic, slot, tag) { return empty, false; }
    let callback = callable_annotation(checker, source, nodes[domain].end, nodes[mapped].end);
    if callback.generic_count != 0 || callback.parameters.start >= callback.parameters.end { return empty, false; }
    let input, end = required_object_parameter(checker, source, callback.parameters.start, false);
    if end != callback.parameters.end || input.start >= input.end || nodes[input.start].base_end != input.end { return empty, false; }
    let selected, label = extract_discriminator(checker, source, input.start, owner, outer.generics, nodes[mapped + 1].token);
    if selected != slot || object_member_name(source, label) != object_member_name(source, tag) { return empty, false; }
    let inner = callable_annotation(checker, source, outer.returns.start, outer.returns.end);
    let curried = inner.returns.start < inner.returns.end;
    let signature = if curried { inner } else { outer };
    if signature.parameters.start >= signature.parameters.end { return empty, false; }
    let operand, next = required_object_parameter(checker, source, signature.parameters.start, false);
    if operand.start >= operand.end || (curried && next != inner.parameters.end) { return empty, false; }
    let cases = if curried { outer.parameters.start } else { next };
    if cases >= outer.parameters.end { return empty, false; }
    let handlers, _ = required_object_parameter(checker, source, cases, false);
    if handlers.end != handlers.start + 1 || nodes[handlers.start].kind != TypeSyntaxKind.Name ||
       !spells(source, nodes[handlers.start].token, object_member_name(source, nodes[generic].token)) { return empty, false; }
    let carrier = TypeView { syntax: operand, owner: owner };
    let origin = delegation_container_origin(checker, source, carrier);
    if origin < 0 { return empty, false; }
    var index: i32 = -1;
    for i in nodes[operand.start].arguments {
        let arg = type_argument_view(checker, carrier, i);
        if type_parameter_index(source, nodes, outer.generics, arg.syntax) == slot {
            if index >= 0 || (curried && type_parameter_in(nodes, source, object_member_name(source, nodes[arg.syntax.start].token),
                                                         inner.generics.start, inner.generics.end)) { return empty, false; }
            index = i as i32;
        }
    }
    if index < 0 { return empty, false; }
    let arity = delegated_method_arity(checker, source, outer);
    return TaggedHandler { container: DelegationContainer { origin: origin, parameter: index },
                           discriminator: projected_member_span(offset, tag), minimum: arity.minimum, maximum: arity.maximum }, curried;
}

// Look through required object members of a constructor's intersection return.
// The annotation belongs to the file declaring the base constructor.
fn constructor_literal_tag(nodes: const TypeSyntax[:], text: const u8[:], returned: Span,
                           tag: const u8[:], name: const u8[:]) -> bool {
    var found = false;
    var at = returned.start;
    while at < returned.end {
        let head .= nodes[at];
        if at != returned.start && !head.intersection { return false; }
        if head.kind == TypeSyntaxKind.Object && head.base_end == head.end {
            var index = at + 1;
            while index < head.end {
                let field .= nodes[index];
                if field.kind == TypeSyntaxKind.ObjectProperty && object_member_name(text, field.token) == tag {
                    if field.optional || field.end != index + 2 || nodes[index + 1].token.kind != TokenKind.String ||
                       object_member_name(text, nodes[index + 1].token) != name { return false; }
                    found = true;
                }
                index = field.end;
            }
        }
        at = head.end;
    }
    return found;
}

fn named_arm_tag(checker: Checker&, source: const u8[:], syntax: TypeView, tag: const u8[:], name: const u8[:]) -> bool {
    let imported .= imported_type_reference(checker, source, syntax.syntax, true);
    if imported.properties.end > imported.properties.start {
        let field = named_binding_property(checker.published_binding_properties, checker.published_sources, imported.properties, tag);
        if field >= 0 {
            let entry .= checker.published_binding_properties[field];
            if !entry.optional && entry.literals.end == entry.literals.start + 1 {
                let literal = checker.published_property_literals[entry.literals.start];
                return literal.kind == TokenKind.String && object_member_name(checker.published_sources, literal) == name;
            }
        }
    }
    let local = type_view_declaration(checker, source, syntax);
    let origin = if local >= 0 { checker.declaration_base + local } else { imported.origin };
    if origin < 0 || !checker.all_declarations[origin].class_declaration { return false; }
    let declaration .= checker.all_declarations[origin];
    let file = declaration_source_index(checker, origin);
    if file < 0 { return false; }
    let parsed .= checker.parsed_files[file];
    let text = checker.published_sources[parsed.source.start..parsed.source.end];
    let nodes = checker.all_type_members[parsed.members.start..parsed.members.end];
    for &field in checker.all_declarations[origin + 1..origin + 1 + declaration.class_member_count] {
        if field.static_member { continue; }
        if field.computed_key >= 0 { continue; }
        if object_member_name(text, field.name) == tag {
            return field.type_end == field.type_start + 1 && nodes[field.type_start].token.kind == TokenKind.String &&
                   object_member_name(text, nodes[field.type_start].token) == name;
        }
    }
    let returned = get(checker.class_constructor_results, origin);
    return returned != null && constructor_literal_tag(nodes, text, returned.returned, tag, name);
}

recursive fn select_tagged_binding(checker: Checker&, shape: Span, tag: const u8[:], name: const u8[:],
                                   remaining: i64 = 24) -> Span, bool {
    let empty = Span { start: 0, end: 0 };
    if remaining == 0 { return empty, false; }
    let properties = checker.published_binding_properties;
    let fields = resolve_binding_shape(properties, shape);
    let index = named_binding_property(properties, checker.published_sources, fields, tag);
    if index >= 0 {
        let field .= properties[index];
        if field.optional || field.literals.end != field.literals.start + 1 { return empty, false; }
        let literal .= checker.published_property_literals[field.literals.start];
        if literal.kind != TokenKind.String { return empty, false; }
        let same = object_member_name(checker.published_sources, literal) == name;
        return if same { fields } else { empty }, true;
    }
    var selected = empty;
    var alternatives = false;
    for &field in properties[fields.start..fields.end] {
        if field.name.start != BINDING_UNION_ALTERNATIVE { continue; }
        alternatives = true;
        let branch, known = select_tagged_binding(checker, field.parameter.properties, tag, name, remaining - 1);
        if !known { return empty, false; }
        if branch.start < branch.end {
            if selected.start < selected.end && selected != branch { return empty, false; }
            selected = branch;
        }
    }
    return selected, alternatives;
}

// A wrapper <E>(error: E) => Job<never, E> carries the actual class
// instance into a handler even when the call has no explicit annotation.
fn wrapped_instance_fields(checker: Checker&, source: const u8[:], expressions: const Expression[:], owner: i64,
                           operand: i64, container: DelegationContainer) -> Span {
    let empty = Span { start: 0, end: 0 };
    let call .= expressions[ungroup(expressions, operand)];
    if call.kind != ExpressionKind.Call || call.construct || call.spread_arguments || call.optional ||
       call.type_arguments != 0 || call.alternate != 1 || container.parameter < 0 { return empty; }
    let member .= imported_value_member(checker, source, checker.declarations, expressions, owner, call.left);
    let origin = member.value_origin;
    let file = declaration_source_index(checker, origin);
    if file < 0 { return empty; }
    let declaration .= checker.all_declarations[origin];
    if declaration.function_declaration || declaration.type_start >= declaration.type_end { return empty; }
    let view, signature = declared_callable_type(checker, DeclaredType { file: file, owner: origin,
        syntax: Span { start: declaration.type_start, end: declaration.type_end } }, 1);
    let first = signature.returns.start;
    let input = signature.parameters.start;
    if view.file < 0 || first >= signature.returns.end || signature.parameters.end != input + 2 ||
       signature.generic_count != 1 { return empty; }
    let nodes = declared_type_members(checker, view.file);
    let text = declared_type_source(checker, view.file);
    let result .= nodes[first];
    if result.kind != TypeSyntaxKind.Generic || result.arguments <= container.parameter ||
       result.base_end != signature.returns.end || result.end != result.base_end ||
       declared_type_origin(checker, view.file, first, object_member_name(text, result.token)) != container.origin { return empty; }
    var arg = first + 1;
    for i in container.parameter { arg = nodes[arg].argument_end; }
    let name = object_member_name(text, nodes[signature.generics.start].token);
    if nodes[arg].argument_end != arg + 1 || nodes[arg].kind != TypeSyntaxKind.Name || nodes[arg].keyof ||
       !spells(text, nodes[arg].token, name) || nodes[input].rest || nodes[input + 1].kind != TypeSyntaxKind.Name ||
       nodes[input + 1].keyof || !spells(text, nodes[input + 1].token, name) { return empty; }
    let value = pipeline_argument(expressions, call, 0);
    if value < 0 { return empty; }
    var annotation = empty;
    let instance, _ = class_instance_origin(checker, source, expressions, owner, value, annotation);
    let heritage = get(checker.class_heritage, instance);
    return if heritage != null { heritage.interface_properties } else { empty };
}

// The receiver can be a method whose return type lives in another file.
// Keep its declaration bindings when projecting the handled channel.
fn declared_handler_argument(checker: Checker&, source: const u8[:], owner: i64, operand: i64,
                              container: DelegationContainer) -> DeclaredType {
    let empty = DeclaredType {};
    if container.parameter < 0 { return empty; }
    var value = declared_value_type(checker, source, owner, operand, 16);
    let forwarded = value.file < 0;
    if forwarded {
        // An unannotated, parameterless arrow can forward the concrete
        // carrier from a declared call without synthesizing a function type.
        let expressions = checker.expressions;
        let call .= expressions[ungroup(expressions, operand)];
        if call.kind == ExpressionKind.Call && !call.construct && !call.optional && !call.spread_arguments &&
           call.type_arguments == 0 && call.alternate == 0 {
            let at = ungroup(expressions, call.left);
            let arrow = prior_const_initializer(checker, source, expressions, owner, at, expressions[at].token.start);
            if arrow >= 0 {
                let function .= expressions[ungroup(expressions, arrow)];
                if function.kind == ExpressionKind.Arrow && function.right < 0 && function.body < 0 &&
                   !function.async_function && !function.generator && function.type_start == function.type_end &&
                   function.generic_start == function.generic_end &&
                   expressions[ungroup(expressions, function.left)].kind == ExpressionKind.Call {
                    value = declared_value_type(checker, source, owner, function.left, 12);
                }
            }
        }
    }
    let origin, first = declared_generic_reference(checker, value);
    if origin != container.origin { return empty; }
    let argument = declared_argument_at(checker, value, first, container.parameter);
    if forwarded {
        // Only use inferred wrappers with structural payloads. A nominal
        // class passed through this route may lose its constructor identity.
        let view = resolve_declared_type(checker, argument);
        if view.file < 0 || view.nominal || view.distributed || view.syntax.start >= view.syntax.end { return empty; }
        let nodes = declared_type_members(checker, view.file);
        var at = view.syntax.start;
        while at < view.syntax.end {
            let node .= nodes[at];
            if node.kind != TypeSyntaxKind.Object || node.intersection || node.end <= at || node.end > view.syntax.end {
                return empty;
            }
            at = node.end;
        }
    }
    return argument;
}

// In { [K in keyof T]: { value: T[K], handle: (v: T[K]) => void } }
// each row supplies its own inference candidate. Keep intersected maps
// independent so a sibling callback cannot borrow the wrong input type.
struct MappedHandler {
    parameter: i64 = -1,
    value: const u8[:] = "",
    callback: const u8[:] = "",
}

fn mapped_handler(checker: Checker&, source: const u8[:], owner: i64, parameters: Span, at: i64) -> MappedHandler {
    let nodes = checker.type_members;
    let head .= nodes[at];
    if head.kind != TypeSyntaxKind.Generic || head.arguments != 1 || head.end != at + 2 ||
       head.keyof || head.base_end != head.end { return MappedHandler {}; }
    let parameter = type_parameter_index(source, nodes, parameters, Span { start: at + 1, end: head.end });
    if parameter < 0 { return MappedHandler {}; }
    let target = type_view_declaration(checker, source, TypeView { syntax: Span { start: at, end: head.end }, owner: owner });
    if target < 0 { return MappedHandler {}; }
    let alias .= checker.declarations[target];
    let first = alias.type_start;
    let end = alias.type_end;
    if !alias.alias || alias.interface_type || alias.generic_count != 1 || first + 4 >= end ||
       nodes[first].kind != TypeSyntaxKind.Mapped || nodes[first].base_end != end ||
       nodes[first + 1].kind != TypeSyntaxKind.MappedKey || nodes[first + 1].optional ||
       !nodes[first + 2].keyof || nodes[first + 2].end != first + 3 ||
       nodes[first + 3].kind != TypeSyntaxKind.Object || nodes[first + 3].base_end != end { return MappedHandler {}; }
    let object = object_member_name(source, nodes[alias.generic_start].token);
    if !spells(source, nodes[first + 2].token, object) { return MappedHandler {}; }
    let key = object_member_name(source, nodes[first + 1].token);
    var handler = MappedHandler { parameter: parameter };
    var index = first + 4;
    while index < end {
        let field .= nodes[index];
        let annotation = Span { start: index + 1, end: field.end };
        index = field.end;
        if field.kind != TypeSyntaxKind.ObjectProperty || field.optional { return MappedHandler {}; }
        let name = object_member_name(source, field.token);
        if mapped_source_property(checker, source, TypeView { syntax: annotation, owner: target }, object, key) {
            if handler.value.len > 0 { return MappedHandler {}; }
            handler.value = name;
        } else {
            let signature = callable_annotation(checker, source, annotation.start, annotation.end);
            let args = signature.parameters;
            if handler.callback.len > 0 || signature.generic_count != 0 || args.start + 4 != args.end ||
               nodes[args.start].end != args.end || nodes[args.start].rest || nodes[args.start].optional ||
               !signature_atom(checker, signature.returns) || !spells(source, nodes[signature.returns.start].token, "void") ||
               !mapped_source_property(checker, source, TypeView {
                    syntax: Span { start: args.start + 1, end: args.end }, owner: target }, object, key) { return MappedHandler {}; }
            handler.callback = name;
        }
    }
    if handler.callback.len == 0 || handler.value.len == 0 { return MappedHandler {}; }
    return handler;
}

// Look through a projection only when the requested key survives it. A
// trailing type parameter with an empty default can add unrelated fields.
fn projected_handler_record(checker: Checker&, source: const u8[:], owner: i64, parameters: Span,
                            part: Span, key: const u8[:]) -> i64 {
    let span = projected_property_receiver(checker, source, part.start, part.end, key, true);
    if span.start >= span.end { return -1; }
    let nodes = checker.type_members;
    let head .= nodes[span.start];
    if head.kind != TypeSyntaxKind.Generic || head.keyof || head.arguments != 1 || head.base_end != head.end ||
       head.end > span.end || type_parameter_index(source, nodes, parameters, Span { start: span.start + 1, end: head.end }) != 0 {
        return -1;
    }
    if head.end < span.end {
        let extra = nodes[parameters.start].end;
        if extra >= parameters.end || !nodes[head.end].intersection ||
           type_parameter_index(source, nodes, parameters, Span { start: head.end, end: span.end }) != 1 ||
           nodes[extra].base_end != extra + 1 || nodes[extra].end != extra + 2 ||
           nodes[extra + 1].kind != TypeSyntaxKind.Object { return -1; }
    }
    return local_record_declaration(checker, source, Span { start: span.start, end: head.end }, owner);
}

// For Pick<Config<T>, ...> infer T from a required sibling before checking
// the callback. In a conditional both branches must expose the same pair.
fn prepare_projected_handler(checker: Checker&, source: const u8[:], owner: i64, parameters: Span,
                             formal: const Parameter&, first: i64) {
    let nodes = checker.type_members;
    if first < 0 || parameters.start >= parameters.end || nodes[parameters.start].base_end != parameters.start + 1 { return; }
    let span = contextual_type_span(checker, source, formal.type_start, formal.type_end);
    if span.start >= span.end { return; }
    let cond = type_view_condition(nodes, span);
    let start = if cond >= 0 { nodes[cond].arguments } else { span.start };
    if start >= span.end || nodes[start].kind != TypeSyntaxKind.Generic ||
       (!spells(source, nodes[start].token, "Pick") && !spells(source, nodes[start].token, "Partial")) { return; }
    let primary = Span { start: start, end: nodes[start].end };
    let other = if cond >= 0 { Span { start: nodes[cond].base_end, end: start } } else { primary };
    if primary.end < span.end && (!nodes[primary.end].intersection || nodes[primary.end].end != span.end ||
       !spells(source, nodes[primary.end].token, "Partial")) { return; }
    let expressions = checker.expressions;
    var arrow = -1;
    var config = -1;
    var item = first;
    while item >= 0 {
        let field .= expressions[item];
        item = field.right;
        if field.left < 0 || field.alternate >= 0 { return; }
        let key = object_member_name(source, field.token);
        if object_literal_property(source, expressions, first, key) != field.left { return; }
        if expressions[field.left].kind != ExpressionKind.Arrow { continue; }
        if arrow >= 0 || contains(checker.tagged_handler_inputs, field.left) { return; }
        arrow = field.left;
        config = projected_handler_record(checker, source, owner, parameters, primary, key);
        if config < 0 || projected_handler_record(checker, source, owner, parameters, other, key) != config { return; }
    }
    if arrow < 0 || expressions[arrow].right < 0 { return; }
    let parameter .= expressions[expressions[arrow].right];
    if parameter.right >= 0 || parameter.rest || parameter.binding >= 0 || parameter.left != parameter.alternate ||
       parameter.default_value >= 0 { return; }
    let decl .= checker.declarations[config];
    if !decl.interface_type || decl.generic_count != 1 || multiple_named_interfaces(checker, object_member_name(source, decl.name)) { return; }
    if primary.end < span.end {
        let tail = Span { start: primary.end, end: span.end };
        let pick = property_utility_operand(checker, source, tail, true);
        if pick.start >= pick.end || !spells(source, nodes[pick.start].token, "Pick") { return; }
        let base = property_utility_operand(checker, source, pick);
        if base.start >= base.end || projected_handler_record(checker, source, owner, parameters, base, "") != config { return; }
    }
    let generic = Span { start: decl.generic_start, end: decl.generic_end };
    let shape = declaration_type_shape(nodes, decl);
    var seed = -1;
    item = first;
    while item >= 0 {
        let field .= expressions[item];
        item = field.right;
        let key = object_member_name(source, field.token);
        let a, b = own_property_annotation(checker, source, key, shape.start, shape.end);
        if a >= b { return; }
        let annotation = Span { start: a, end: b };
        if field.left == arrow {
            let input = unary_callback_formal(checker, source, TypeView { syntax: annotation, owner: config });
            if type_parameter_index(source, nodes, generic, input.syntax) != 0 { return; }
        } else if type_parameter_index(source, nodes, generic, annotation) == 0 {
            if seed >= 0 || nodes[a - 1].optional ||
               projected_handler_record(checker, source, owner, parameters, primary, key) != config ||
               projected_handler_record(checker, source, owner, parameters, other, key) != config { return; }
            seed = ungroup(expressions, field.left);
        } else {
            let expected = assignment_field_type(checker, source, annotation);
            let actual = literal_assignment_field(checker, source, field.left);
            if expected.array || actual.array || expected.types == TYPE_UNKNOWN || expected.types != actual.types { return; }
        }
    }
    if seed < 0 { return; }
    let value .= expressions[seed];
    var context = ArrayCallbackContext { parameters: 1 };
    if value.kind == ExpressionKind.Object && !value.object_spread {
        // Literal row lookup and the displayed record must agree on every
        // widened member. Nested records need their own structure.
        item = value.left;
        while item >= 0 {
            let field .= expressions[item];
            item = field.right;
            if field.left < 0 || field.alternate >= 0 ||
               object_literal_property(source, expressions, value.left, object_member_name(source, field.token)) != field.left { return; }
            let member = iteration_expression(expressions, field.left);
            if member.kind != ExpressionKind.Leaf { return; }
            let types = literal_type(source, member.token);
            if types != TYPE_STRING && types != TYPE_NUMBER && types != TYPE_BOOLEAN { return; }
        }
        context.literal_rows = seed;
    } else if value.kind == ExpressionKind.Leaf {
        context.element = literal_type(source, value.token);
        if context.element != TYPE_STRING && context.element != TYPE_NUMBER && context.element != TYPE_BOOLEAN { return; }
    } else { return; }
    insert(checker.tagged_handler_inputs, arrow, context);
}

// A factory taking () => Generator<Y, A> can pass a contextual Box<A>
// through to the generator's return expression. Check both uses of A.
fn generator_result_container(checker: Checker&, source: const u8[:], owner: i64,
                              call: const Expression&) -> i64 {
    let index = result_function_target(checker, source, checker.expressions, owner, call.left);
    if index < 0 || checker.values[index].first_overload >= 0 { return -1; }
    let factory .= checker.declarations[index];
    if factory.generic_count == 0 || factory.parameter_start + 1 != factory.parameter_end ||
       factory.generator || factory.async_function || factory.overload_signature { return -1; }
    let parameter .= checker.parameters[factory.parameter_start];
    if parameter.rest || parameter.optional { return -1; }
    let callback = callable_annotation(checker, source, parameter.type_start, parameter.type_end);
    if callback.generic_count != 0 || callback.parameters.start != callback.parameters.end ||
       callback.returns.start >= callback.returns.end { return -1; }
    let channels = generator_channels(checker, source, callback.returns);
    let generics = Span { start: factory.generic_start, end: factory.generic_end };
    let slot = type_parameter_index(source, checker.type_members, generics, channels.returned);
    if slot < 0 { return -1; }
    let container, argument = result_container(checker, source, Span { start: factory.type_start, end: factory.type_end });
    return if type_parameter_index(source, checker.type_members, generics, argument) == slot { container } else { -1 };
}

// For [C in R as C["tag"]], select the key on the instantiated record,
// then substitute that same record into the handler's parameter type.
fn mapped_generator_input(checker: Checker&, source: const u8[:], mapping: TypeView,
                          name: const u8[:], bindings: TypeViewBinding[>..<]&) -> u8 {
    let nodes = checker.type_members;
    let at = mapping.syntax.start;
    let end = mapping.syntax.end;
    if at + 6 >= end || nodes[at].kind != TypeSyntaxKind.Mapped || nodes[at].base_end != end ||
       nodes[at + 1].kind != TypeSyntaxKind.MappedKey || nodes[at + 1].optional ||
       nodes[at + 2].kind != TypeSyntaxKind.Name || nodes[at + 2].keyof || nodes[at + 2].end != at + 3 ||
       nodes[at + 3].kind != TypeSyntaxKind.Name || nodes[at + 3].keyof || nodes[at + 3].end != at + 6 ||
       !spells(source, nodes[at + 3].token, object_member_name(source, nodes[at + 1].token)) ||
       nodes[at + 4].kind != TypeSyntaxKind.IndexSuffix || !plain_projection_literal(source, nodes[at + 5].token) {
        return TYPE_UNKNOWN;
    }
    let record = resolve_type_view(checker, source, type_view_slice(mapping, at + 2, at + 3), bindings);
    if record.syntax.start >= record.syntax.end || nodes[record.syntax.start].kind != TypeSyntaxKind.Generic ||
       nodes[record.syntax.start].base_end != record.syntax.end { return TYPE_UNKNOWN; }
    let target = type_view_declaration(checker, source, record);
    if target < 0 || !checker.declarations[target].interface_type { return TYPE_UNKNOWN; }
    let shape = bind_type_view(checker, record, target, bindings);
    let key = object_member_name(source, nodes[at + 5].token);
    let first, last = own_property_annotation(checker, source, key, shape.syntax.start, shape.syntax.end);
    if first >= last || nodes[first - 1].optional { return TYPE_UNKNOWN; }
    let tag = resolve_type_view(checker, source, type_view_slice(shape, first, last), bindings).syntax;
    if !signature_atom(checker, tag) || !plain_projection_literal(source, nodes[tag.start].token) ||
       object_member_name(source, nodes[tag.start].token) != name { return TYPE_UNKNOWN; }
    var value = type_view_slice(mapping, at + 6, end);
    value.bindings.start = bindings.len;
    bindings.push(TypeViewBinding { name: nodes[at + 1].token, value: record });
    value.bindings.end = bindings.len;
    let handler = resolve_type_view(checker, source, value, bindings);
    let formal = unary_callback_formal(checker, source, handler);
    let input = resolve_type_view(checker, source, formal, bindings);
    if type_view_condition(nodes, input.syntax) < 0 { return TYPE_UNKNOWN; }
    let payload = conditional_type_projection(checker, source, input, bindings, true).syntax;
    if !signature_atom(checker, payload) { return TYPE_UNKNOWN; }
    return primitive_type(source, nodes[payload.start].token);
}

fn prepare_generator_handler(checker: Checker&, source: const u8[:], owner: i64,
                             method: const Expression&, argument: i64) {
    let expressions = checker.expressions;
    let call .= expressions[argument];
    if call.kind != ExpressionKind.Call || call.construct || call.optional || call.spread_arguments ||
       call.type_arguments != 0 || call.alternate != 1 { return; }
    let generator .= expressions[pipeline_argument(expressions, call, 0)];
    if generator.kind != ExpressionKind.Arrow || !generator.generator || generator.async_function ||
       generator.type_start != generator.type_end || generator.body < 0 { return; }
    let returned = sole_return_expression(checker, generator);
    if returned < 0 { return; }
    let object .= expressions[ungroup(expressions, returned)];
    if object.kind != ExpressionKind.Object || object.object_spread || object.left < 0 { return; }
    let field .= expressions[object.left];
    if field.right >= 0 || field.left < 0 || field.alternate >= 0 || contains(checker.tagged_handler_inputs, field.left) { return; }
    let handler .= expressions[field.left];
    if handler.kind != ExpressionKind.Arrow || handler.right < 0 || handler.generic_start != handler.generic_end { return; }
    let param .= expressions[handler.right];
    if param.kind != ExpressionKind.ArrowParameter || param.right >= 0 || param.left != param.alternate { return; }
    let container = generator_result_container(checker, source, owner, call);
    if container < 0 { return; }
    let receiver = generic_method_receiver(checker, source, owner, method.left);
    let target = generic_callable_target(checker, source, receiver);
    if target < 0 { return; }
    let decl .= checker.declarations[target];
    if !decl.interface_type || decl.generic_count != 1 { return; }
    let nodes = checker.type_members;
    let member = single_interface_method(checker, source, declaration_type_shape(nodes, decl), object_member_name(source, method.token));
    if member.start >= member.end { return; }
    let signature = callable_annotation(checker, source, member.start, member.end);
    let first = signature.parameters.start;
    if signature.generic_count != 1 || first >= signature.parameters.end || nodes[first].end != signature.parameters.end ||
       nodes[first].rest || nodes[first].optional { return; }
    let expected, slot = result_container(checker, source, Span { start: first + 1, end: nodes[first].end });
    if expected != container || type_parameter_index(source, nodes, signature.generics, slot) != 0 { return; }
    var bindings: TypeViewBinding[>..<] = [];
    let group = bind_type_view(checker, TypeView { syntax: receiver, owner: owner }, target, bindings);
    let bound = parameter_constraint(checker, signature.generics.start);
    let mapping = resolve_type_view(checker, source, type_view_slice(group, bound.start, bound.end), bindings);
    let types = mapped_generator_input(checker, source, mapping, object_member_name(source, field.token), bindings);
    if types == TYPE_STRING || types == TYPE_NUMBER || types == TYPE_BOOLEAN {
        insert(checker.tagged_handler_inputs, field.left, ArrayCallbackContext { parameters: 1, element: types });
    }
}

fn prepare_mapped_handlers(checker: Checker&, source: const u8[:], owner: i64, parameters: Span,
                           formal: const Parameter&, input: i64) {
    let expressions = checker.expressions;
    let collection .= expressions[input];
    if (collection.kind != ExpressionKind.Object && collection.kind != ExpressionKind.Array) ||
       collection.object_spread || formal.type_start >= formal.type_end { return; }
    let nodes = checker.type_members;
    if collection.kind == ExpressionKind.Object {
        prepare_projected_handler(checker, source, owner, parameters, formal, collection.left);
    }
    var handlers: MappedHandler[2] = default<MappedHandler[2]>();
    var count = 0;
    var at = formal.type_start;
    while at < formal.type_end {
        if count == handlers.len || (count > 0 && !nodes[at].intersection) { return; }
        let handler = mapped_handler(checker, source, owner, parameters, at);
        if handler.parameter < 0 || (count > 0 && (handler.parameter == handlers[0].parameter ||
           handler.callback == handlers[0].callback || handler.value == handlers[0].value)) { return; }
        handlers[count] = handler;
        count += 1;
        at = nodes[at].end;
    }
    var next = collection.left;
    while next >= 0 {
        let item .= expressions[next];
        next = item.right;
        if item.left < 0 || item.alternate >= 0 || spells(source, item.token, "...") { continue; }
        let row .= expressions[ungroup(expressions, item.left)];
        if row.kind != ExpressionKind.Object || row.object_spread { continue; }
        for handler in handlers[..count] {
            let value = object_literal_property(source, expressions, row.left, handler.value);
            let arrow = object_literal_property(source, expressions, row.left, handler.callback);
            if value < 0 || arrow < 0 || expressions[arrow].kind != ExpressionKind.Arrow ||
               contains(checker.tagged_handler_inputs, arrow) { continue; }
            let literal .= expressions[ungroup(expressions, value)];
            if literal.kind != ExpressionKind.Leaf { continue; }
            let types = literal_type(source, literal.token);
            if types != TYPE_STRING && types != TYPE_NUMBER && types != TYPE_BOOLEAN { continue; }
            insert(checker.tagged_handler_inputs, arrow, ArrayCallbackContext { parameters: 1, element: types });
        }
    }
}

fn apply_tagged_handlers(checker: Checker&, source: const u8[:], expressions: const Expression[:], owner: i64,
                         call: const Expression&, signature: TaggedHandler, operand: i64, cases: i32) {
    if signature.container.origin < 0 || operand < 0 || call.construct || call.optional || call.spread_arguments ||
       call.type_arguments != 0 || call.alternate < signature.minimum || call.alternate > signature.maximum { return; }
    let index = pipeline_argument(expressions, call, cases);
    if index < 0 || expressions[index].kind != ExpressionKind.Object { return; }
    let first, last, _ = expression_annotation(checker, source, checker.declarations, expressions, owner, operand);
    var published = if first == last {
        published_pipe_argument(checker, source, expressions, owner, operand, signature.container).properties
    } else { Span { start: 0, end: 0 } };
    if first == last && published.start >= published.end {
        published = wrapped_instance_fields(checker, source, expressions, owner, operand, signature.container);
        if published.start >= published.end {
            let argument = declared_handler_argument(checker, source, owner, operand, signature.container);
            apply_declared_handler(checker, source, expressions, call, signature, argument, cases);
            return;
        }
    }
    var bindings: TypeViewBinding[>..<] = [];
    let view = resolve_type_view(checker, source, TypeView { syntax: Span { start: first, end: last }, owner: owner }, bindings);
    let union = if delegation_container_origin(checker, source, view) == signature.container.origin {
        resolve_type_view(checker, source, type_argument_view(checker, view, signature.container.parameter), bindings)
    } else { TypeView { syntax: Span { start: 0, end: 0 }, owner: owner } };
    if union.syntax.start >= union.syntax.end && published.start >= published.end { return; }
    let tag = checker.published_sources[signature.discriminator.start..signature.discriminator.end];
    let nodes = checker.type_members;
    var item = expressions[index].left;
    while item >= 0 {
        let field .= expressions[item];
        item = field.right;
        if field.left < 0 || field.alternate >= 0 { continue; }
        let arrow = ungroup(expressions, field.left);
        if expressions[arrow].kind != ExpressionKind.Arrow { continue; }
        let name = object_member_name(source, field.token);
        if published.start < published.end {
            let fields, known = select_tagged_binding(checker, published, tag, name);
            if known && fields.start < fields.end {
                insert(checker.tagged_handler_inputs, arrow, ArrayCallbackContext { parameters: 1, element_properties: fields });
            }
            continue;
        }
        var arm = union.syntax.start;
        var matched = Span { start: 0, end: 0 };
        while arm < union.syntax.end {
            let syntax = type_view_slice(union, arm, nodes[arm].end);
            arm = syntax.syntax.end;
            if nodes[syntax.syntax.start].intersection { matched.end = matched.start; break; }
            let key = bound_member_view(checker, source, syntax, tag, bindings, 12);
            let value = resolve_type_view(checker, source, key, bindings);
            let any = nodes[syntax.syntax.start].kind == TypeSyntaxKind.Name && syntax.syntax.start + 1 == arm &&
                      spells(source, nodes[syntax.syntax.start].token, "any");
            if !any && (value.syntax.start + 1 != value.syntax.end || nodes[value.syntax.start].token.kind != TokenKind.String ||
               object_member_name(source, nodes[value.syntax.start].token) != name) &&
               !named_arm_tag(checker, source, syntax, tag, name) { continue; }
            if matched.start < matched.end { matched.end = matched.start; break; }
            matched = syntax.syntax;
        }
        if matched.start < matched.end {
            let origin, _ = class_annotation_origin(checker, source, matched.start, matched.end);
            let base = get(checker.class_constructor_results, origin);
            let fields = if base == null { imported_type_reference(checker, source, matched, true).properties } else { base.fields };
            insert(checker.tagged_handler_inputs, arrow, ArrayCallbackContext { parameters: 1, element_properties: fields, element_annotation: matched });
        }
    }
}

fn stage_union_arm(checker: Checker&, first: i32, container: DelegationContainer, count: i64) -> DeclaredType {
    var next = first;
    var selected = DeclaredType {};
    while next >= 0 && next < checker.container_argument_rules.len {
        let rule .= checker.container_argument_rules[next];
        next = rule.previous;
        if !rule.curried || rule.container != container || count < rule.minimum ||
           (rule.maximum >= 0 && count > rule.maximum) { continue; }
        if selected.file >= 0 || rule.added_owner < 0 { return DeclaredType {}; }
        let file = declaration_source_index(checker, rule.added_owner);
        selected = DeclaredType { file: file, owner: rule.added_owner, syntax: rule.added_arm };
    }
    return selected;
}

// A declared union can live in another source file. Carry its bindings
// into the uniquely identified arm rather than selecting a callback by name.
fn apply_declared_handler(checker: Checker&, source: const u8[:], expressions: const Expression[:],
                          call: const Expression&, signature: TaggedHandler, argument: DeclaredType, position: i32) {
    let union = resolve_declared_type(checker, argument);
    if union.file < 0 || union.distributed { return; }
    if union.nominal || union.syntax.start >= union.syntax.end ||
       declared_type_members(checker, union.file)[union.syntax.start].end >= union.syntax.end {
        apply_added_handler(checker, source, expressions, call, signature, union, position);
        return;
    }
    let cases = pipeline_argument(expressions, call, position);
    if cases < 0 || expressions[cases].kind != ExpressionKind.Object || expressions[cases].object_spread { return; }
    let nodes = declared_type_members(checker, union.file);
    let tag = checker.published_sources[signature.discriminator.start..signature.discriminator.end];
    var item = expressions[cases].left;
    while item >= 0 {
        let field .= expressions[item];
        item = field.right;
        if field.left < 0 || field.alternate >= 0 { continue; }
        let arrow = ungroup(expressions, field.left);
        if expressions[arrow].kind != ExpressionKind.Arrow { continue; }
        let name = object_member_name(source, field.token);
        var selected = DeclaredType {};
        var at = union.syntax.start;
        while at < union.syntax.end {
            let node .= nodes[at];
            if node.intersection || node.end <= at || node.end > union.syntax.end { selected = DeclaredType {}; break; }
            let arm = declared_type_slice(union, at, node.end);
            at = node.end;
            let key = declared_member(checker, arm, tag, -1, 12);
            let literal = resolve_declared_type(checker, key.annotation);
            if key.optional || literal.file < 0 || literal.syntax.end != literal.syntax.start + 1 {
                selected = DeclaredType {};
                break;
            }
            let token = declared_type_members(checker, literal.file)[literal.syntax.start].token;
            if token.kind != TokenKind.String { selected = DeclaredType {}; break; }
            if object_member_name(declared_type_source(checker, literal.file), token) != name { continue; }
            if selected.file >= 0 { selected = DeclaredType {}; break; }
            selected = arm;
        }
        if selected.file >= 0 && !contains(checker.tagged_handler_inputs, arrow) {
            let context = remember_declared_type(checker, selected);
            insert(checker.tagged_handler_inputs, arrow, ArrayCallbackContext { parameters: 1, declared_element: context });
        }
    }
}

fn apply_added_handler(checker: Checker&, source: const u8[:], expressions: const Expression[:],
                       call: const Expression&, signature: TaggedHandler, added: DeclaredType, position: i32 = 0) {
    if added.file < 0 || call.construct || call.optional || call.spread_arguments || call.type_arguments != 0 ||
       call.alternate < signature.minimum || call.alternate > signature.maximum { return; }
    let tag = checker.published_sources[signature.discriminator.start..signature.discriminator.end];
    let key = declared_member(checker, added, tag, -1, 12);
    if key.optional || key.annotation.file < 0 { return; }
    let literal = resolve_declared_type(checker, key.annotation);
    if literal.file < 0 || literal.syntax.end != literal.syntax.start + 1 { return; }
    let token = declared_type_members(checker, literal.file)[literal.syntax.start].token;
    if token.kind != TokenKind.String { return; }
    let name = object_member_name(declared_type_source(checker, literal.file), token);
    let cases = pipeline_argument(expressions, call, position);
    if cases < 0 || expressions[cases].kind != ExpressionKind.Object { return; }
    let handler = object_literal_property(source, expressions, expressions[cases].left, name);
    if handler < 0 { return; }
    let arrow = ungroup(expressions, handler);
    if expressions[arrow].kind != ExpressionKind.Arrow { return; }
    // Two arms sharing a tag cannot be narrowed to just the new one.
    if contains(checker.tagged_handler_inputs, arrow) {
        remove(checker.tagged_handler_inputs, arrow);
        return;
    }
    let context = remember_declared_type(checker, added);
    insert(checker.tagged_handler_inputs, arrow, ArrayCallbackContext { parameters: 1, declared_element: context });
}

fn prepare_tagged_stage(checker: Checker&, source: const u8[:], expressions: const Expression[:], owner: i64,
                        call: const Expression&, receiver: i64) {
    var arg = call.right;
    while arg >= 0 {
        let stage_index = ungroup(expressions, expressions[arg].left);
        let stage .= expressions[stage_index];
        if stage.kind == ExpressionKind.Call && stage.right >= 0 &&
           expressions[ungroup(expressions, expressions[stage.right].left)].kind == ExpressionKind.Object {
            let member .= imported_value_member(checker, source, checker.declarations, expressions, owner, stage.left);
            let overloads = get(checker.tagged_handlers, member.value_origin);
            if overloads != null {
                let signature = overloads.curried;
                let mask = get(checker.pipe_arities, signature.container.origin);
                if mask == null || (mask & ((1 as i64) << call.alternate)) == 0 { return; }
                var preceding = call.right;
                var added = DeclaredType {};
                var forwarded = true;
                while preceding != arg {
                    let index = ungroup(expressions, expressions[preceding].left);
                    let step .= expressions[index];
                    let bare = step.kind != ExpressionKind.Call;
                    if !bare && (step.spread_arguments || step.construct || step.optional || step.type_arguments > 0) { return; }
                    let fn_value .= imported_value_member(checker, source, checker.declarations, expressions, owner, if bare { index } else { step.left });
                    let marker = InferredContainerArgument { container: signature.container,
                        input: ContainerArgumentSource { container: signature.container, position: -2 }, known: true };
                    let result = infer_container_call(checker, source, expressions, owner, index, fn_value.container_rule,
                        signature.container, marker, true, bare, checker.container_argument_rules, 8);
                    if result != marker {
                        let arm = if bare { DeclaredType {} } else {
                            stage_union_arm(checker, fn_value.container_rule, signature.container, step.alternate)
                        };
                        if arm.file < 0 { forwarded = false; }
                        else if added.file >= 0 { return; }
                        added = arm;
                    }
                    preceding = expressions[preceding].right;
                }
                if forwarded { apply_tagged_handlers(checker, source, expressions, owner, stage, signature, receiver, 0); }
                apply_added_handler(checker, source, expressions, stage, signature, added);
                return;
            }
        }
        arg = expressions[arg].right;
    }
}
