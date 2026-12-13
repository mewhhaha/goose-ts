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
    let value = declared_value_type(checker, source, owner, operand, 16);
    let origin, first = declared_generic_reference(checker, value);
    if origin != container.origin { return empty; }
    return declared_argument_at(checker, value, first, container.parameter);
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
            apply_added_handler(checker, source, expressions, call, signature, argument, cases);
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
