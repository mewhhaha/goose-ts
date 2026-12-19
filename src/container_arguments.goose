// A component can be callable or constructable. For inference from its
// input, every signature must take the same type parameter directly.
struct ComponentInputs {
    call_result: Span = Span { start: 0, end: 0 },
    construct_result: Span = Span { start: 0, end: 0 },
}

fn component_inputs(checker: Checker&, source: const u8[:], syntax: Span, inputs: ComponentInputs&) -> bool {
    let target = generic_callable_target(checker, source, syntax);
    if target < 0 { return false; }
    let declaration .= checker.declarations[target];
    if declaration.generic_count != 1 || (!declaration.alias && !declaration.interface_type) { return false; }
    let generics = Span { start: declaration.generic_start, end: declaration.generic_end };
    let nodes = checker.type_members;
    let fields = declaration_type_shape(nodes, declaration);
    var at = fields.start;
    while at < fields.end {
        let part .= nodes[at];
        if part.intersection || part.end <= at || part.end > fields.end { return false; }
        let start = if part.kind == TypeSyntaxKind.Group { at + 1 } else { at };
        if start + 3 >= part.end || nodes[start].kind != TypeSyntaxKind.Function ||
           nodes[start].base_end != part.end || nodes[start].end != part.end { return false; }
        let parameter .= nodes[start + 1];
        if parameter.kind != TypeSyntaxKind.SignatureParameter || parameter.end >= part.end || parameter.optional || parameter.rest ||
           spells(source, parameter.token, "this") || nodes[parameter.end].kind == TypeSyntaxKind.SignatureParameter ||
           type_parameter_index(source, nodes, generics, Span { start: start + 2, end: parameter.end }) != 0 { return false; }
        let result = Span { start: parameter.end, end: part.end };
        if spells(source, nodes[start].token, "new") {
            if inputs.construct_result.end > 0 { return false; }
            inputs.construct_result = result;
        } else {
            if inputs.call_result.end > 0 { return false; }
            inputs.call_result = result;
        }
        at = part.end;
    }
    return fields.start < fields.end;
}

fn component_result_matches(checker: Checker&, source: const u8[:], actual: Span, expected: Span) -> bool {
    if actual.start >= actual.end { return true; }
    if expected.start >= expected.end { return false; }
    let nodes = checker.type_members;
    if signature_atom(checker, expected) && (spells(source, nodes[expected.start].token, "any") ||
       spells(source, nodes[expected.start].token, "unknown") || spells(source, nodes[expected.start].token, "void")) { return true; }
    if signature_atom(checker, actual) && spells(source, nodes[actual.start].token, "any") { return true; }
    if actual.end - actual.start != expected.end - expected.start { return false; }
    for i in actual.end - actual.start {
        let a .= nodes[actual.start + i];
        let b .= nodes[expected.start + i];
        let any_argument = i == 1 && actual.start + 2 == actual.end && nodes[actual.start].kind == TypeSyntaxKind.Generic &&
                           a.kind == TypeSyntaxKind.Name && spells(source, a.token, "any");
        if a.kind != b.kind || (!any_argument && !spells(source, a.token, source[b.token.start..b.token.end])) { return false; }
    }
    return true;
}

// For (component: F<P> | G<P>, props: P | null), the contravariant
// candidate from the component gives the literal its contextual type.
fn component_argument_context(checker: Checker&, source: const u8[:], owner: i64, call: const Expression&,
                              generics: Span, first: i64, props: Span, literal: i64) -> Span {
    let empty = Span { start: 0, end: 0 };
    let nodes = checker.type_members;
    if !checker.strict_function_types || nodes[generics.start].end != generics.end ||
       props.start >= props.end || first < 0 || first >= checker.parameters.len { return empty; }
    let head .= nodes[props.start];
    if type_parameter_index(source, nodes, generics, Span { start: props.start, end: head.end }) != 0 { return empty; }
    if head.end != props.end && (head.end + 1 != props.end || nodes[head.end].intersection ||
       !spells(source, nodes[head.end].token, "null")) { return empty; }
    let parameter .= checker.parameters[first];
    var expected = ComponentInputs {};
    var at = parameter.type_start;
    while at < parameter.type_end {
        let part .= nodes[at];
        if part.intersection || part.end <= at || part.end > parameter.type_end { return empty; }
        if !spells(source, part.token, "string") {
            let syntax = Span { start: at, end: part.end };
            let arg = type_argument_view(checker, TypeView { syntax: syntax, owner: owner }, 0).syntax;
            if type_parameter_index(source, nodes, generics, arg) != 0 ||
               !component_inputs(checker, source, syntax, expected) { return empty; }
        }
        at = part.end;
    }
    if expected.call_result.end == 0 || expected.construct_result.end == 0 { return empty; }
    let expressions = checker.expressions;
    let start, end, _ = expression_annotation(checker, source, checker.declarations, expressions, owner,
                                             pipeline_argument(expressions, call, 0));
    let syntax = Span { start: start, end: end };
    var actual = ComponentInputs {};
    if !component_inputs(checker, source, syntax, actual) ||
       !component_result_matches(checker, source, actual.call_result, expected.call_result) ||
       !component_result_matches(checker, source, actual.construct_result, expected.construct_result) { return empty; }
    let arg = type_argument_view(checker, TypeView { syntax: syntax, owner: owner }, 0).syntax;
    if !signature_atom(checker, arg) { return empty; }
    // With a broad string field the widened literal can itself be the
    // inferred type, including extra keys. Only project a literal union.
    let fields = annotated_record(checker, source, owner, arg.start, arg.end).fields;
    var member = fields.start;
    while member < fields.end {
        let property .= nodes[member];
        if property.kind == TypeSyntaxKind.ObjectProperty &&
           string_literal_union_annotation(source, nodes, member + 1, property.end) { break; }
        member = property.end;
    }
    if member >= fields.end { return empty; }
    // An overwritten property does not contribute to the inferred props.
    var seen = HashTable<const u8[:], bool> {};
    var next = expressions[literal].left;
    while next >= 0 {
        let field .= expressions[next];
        if field.alternate >= 0 || spells(source, field.token, "...") { return empty; }
        let key = object_member_name(source, field.token);
        if contains(seen, key) { return empty; }
        insert(seen, key, true);
        next = field.right;
    }
    return arg;
}

struct ContainerArgumentSource {
    container: DelegationContainer = DelegationContainer {},
    position: i32 = -1,
    property: Span = Span { start: 0, end: 0 },
    rest: bool = false,
}

// A known argument with no class or input represents never.
struct InferredContainerArgument {
    container: DelegationContainer = DelegationContainer {},
    name: Span = Span { start: 0, end: 0 },
    input: ContainerArgumentSource = ContainerArgumentSource {},
    known: bool = false,
}

struct ContainerArgumentRule {
    previous: i32 = -1,
    container: DelegationContainer,
    name: Span = Span { start: 0, end: 0 },
    first_input: ContainerArgumentSource = ContainerArgumentSource {},
    second_input: ContainerArgumentSource = ContainerArgumentSource {},
    minimum: i32 = 0,
    maximum: i32 = 0,
    curried: bool = false,
    unknown: bool = false,
    self_origin: i64 = -1,
    added_arm: Span = Span { start: 0, end: 0 },
    added_owner: i64 = -1,
}

fn publish_container_arguments(program: Program&, checker: Checker&, source: const u8[:], owner: i64, member: ModuleExport&) {
    let decl .= checker.declarations[owner];
    if decl.type_start >= decl.type_end || member.container_rule >= 0 { return; }
    let annotation = Span { start: decl.type_start, end: decl.type_end };
    if !decl.function_declaration {
        let root .= checker.type_members[annotation.start];
        if root.kind == TypeSyntaxKind.Object || root.kind == TypeSyntaxKind.GenericFunction || root.kind == TypeSyntaxKind.Function {
            if root.kind == TypeSyntaxKind.Object && (annotation.start + 1 >= annotation.end ||
               (checker.type_members[annotation.start + 1].kind != TypeSyntaxKind.GenericFunction &&
                checker.type_members[annotation.start + 1].kind != TypeSyntaxKind.Function)) { return; }
            var at = annotation.start + (if root.kind == TypeSyntaxKind.Object { 1 } else { 0 });
            while at < annotation.end {
                let node .= checker.type_members[at];
                let sig = callable_annotation(checker, source, at, node.end);
                if sig.returns.start < sig.returns.end {
                    var eligible = true;
                    var validate_first = false;
                    if root.kind == TypeSyntaxKind.Object {
                        eligible, validate_first = applicable_container_overload(checker, source, owner,
                            Span { start: annotation.start + 1, end: annotation.end }, at, sig);
                    }
                    if eligible { publish_container_signature(program, checker, source, owner, member, sig, false, false, validate_first); }
                }
                at = node.end;
            }
        } else {
            publish_container_signature(program, checker, source, owner, member, CallableAnnotation { returns: annotation }, false, true);
        }
        return;
    }
    publish_container_signature(program, checker, source, owner, member, declared_generic_signature(decl), true, false);
    let view = TypeView { syntax: Span { start: decl.type_start, end: decl.type_end }, owner: owner };
    let container = delegation_container_origin(checker, source, view);
    if container < 0 { return; }
    for slot in checker.type_members[view.syntax.start].arguments {
        let returned = DelegationContainer { origin: container, parameter: slot as i32 };
        if !declared_covariant_slot(checker, returned) { continue; }
        let arg = type_argument_view(checker, view, slot as i32);
        if !signature_atom(checker, arg.syntax) || type_parameter_index(source, checker.type_members,
           Span { start: decl.generic_start, end: decl.generic_end }, arg.syntax) >= 0 { continue; }
        let local = type_view_declaration(checker, source, arg);
        var origin = if local >= 0 { checker.declaration_base + local } else { imported_type_reference(checker, source, arg.syntax, true).origin };
        if local >= 0 && checker.declarations[local].alias && checker.declarations[local].generic_count == 0 {
            let alias .= checker.declarations[local];
            var fields: BindingProperty[>..<] = [];
            let _, identity = projected_type_query(program, checker, source, program.parsed[checker.file_id].source.start,
                Span { start: alias.type_start, end: alias.type_end }, local, fields);
            origin = identity.nominal;
        }
        if origin < 0 || !checker.all_declarations[origin].class_declaration || checker.all_declarations[origin].generic_count > 0 { continue; }
        let file = callable_origin_file(checker, origin);
        if file < 0 { continue; }
        let name = callable_source_token(checker.parsed_files[file].source.start, checker.all_declarations[origin].name);
        record_container_rule(program, member, ContainerArgumentRule { container: returned, name: name,
            minimum: decl.minimum_arguments as i32, maximum: (decl.parameter_end - decl.parameter_start) as i32 });
    }
}

fn declared_covariant_slot(checker: Checker&, container: DelegationContainer) -> bool {
    let file = callable_origin_file(checker, container.origin);
    if file < 0 || container.parameter < 0 { return false; }
    let parsed .= checker.parsed_files[file];
    let decl .= checker.all_declarations[container.origin];
    if !decl.interface_type || container.parameter >= decl.generic_count { return false; }
    let nodes = checker.all_type_members[parsed.members.start..parsed.members.end];
    var at = decl.generic_start;
    for prior in container.parameter { at = nodes[at].end; }
    return nodes[at].covariant;
}

fn sibling_result_argument(checker: Checker&, source: const u8[:], offset: i64, decl: const Declaration&,
                          first: TypeView, callbacks: TypeView, selected: i64, peer: Span, expected: TypeView,
                          seed: i32, bindings: TypeViewBinding[>..<]&) -> DelegationContainer, i32 {
    let empty = DelegationContainer {};
    if peer.start >= peer.end || checker.type_members[expected.syntax.start].arguments != 2 { return empty, -1; }
    let value = resolve_type_view(checker, source, type_argument_view(checker, expected, 1), bindings);
    let generic = value.generic;
    if generic < 0 || generic >= decl.generic_count || generic == seed { return empty, -1; }
    let independent, _ = independent_result_fields(checker, source, offset, first, -1, bindings, generic, false);
    if !independent { return empty, -1; }
    for &other in checker.parameters[decl.parameter_start + 2..decl.parameter_end] {
        if type_parameter_uses(checker, source, Span { start: other.type_start, end: other.type_end }, bindings[generic].name) > 0 { return empty, -1; }
    }
    let nodes = checker.type_members;
    let supplied = callable_annotation(checker, source, selected + 1, nodes[selected].end);
    if inferred_result_occurs(checker, source, callbacks, bindings, supplied.parameters, generic) { return empty, -1; }
    var output = empty;
    var field = callbacks.syntax.start;
    while field < callbacks.syntax.end {
        let i = field;
        let item .= nodes[field];
        field = item.end;
        if i == selected || !inferred_result_occurs(checker, source, callbacks, bindings, Span { start: i, end: field }, generic) { continue; }
        if item.kind != TypeSyntaxKind.ObjectProperty || callable_source_token(offset, item.token) != peer { return empty, -1; }
        let signature = callable_annotation(checker, source, i + 1, field);
        if signature.generic_count != 0 || signature.returns.start >= signature.returns.end ||
           inferred_result_occurs(checker, source, callbacks, bindings, signature.parameters, generic) { return empty, -1; }
        var returned = callbacks;
        returned.syntax = signature.returns;
        let container = delegation_container_origin(checker, source, returned);
        if container < 0 { return empty, -1; }
        for pos in nodes[returned.syntax.start].arguments {
            let argument = type_argument_view(checker, returned, pos);
            let parameter = resolve_type_view(checker, source, argument, bindings);
            if parameter.generic == generic {
                if output.origin >= 0 { return empty, -1; }
                output = DelegationContainer { origin: container, parameter: pos as i32 };
            } else if inferred_result_occurs(checker, source, callbacks, bindings, argument.syntax, generic) { return empty, -1; }
        }
    }
    if output.origin < 0 || !declared_covariant_slot(checker, output) { return empty, -1; }
    let target = delegation_container_origin(checker, source, expected);
    if !declared_covariant_slot(checker, DelegationContainer { origin: target, parameter: 1 }) { return empty, -1; }
    return output, 1;
}

fn generic_argument_source(checker: Checker&, source: const u8[:], owner: i64, signature: CallableAnnotation,
                   generic: Token, declared: bool, pipe_self: bool) -> ContainerArgumentSource {
    let missing = ContainerArgumentSource {};
    let name = source[generic.start..generic.end];
    var at = signature.parameters.start;
    var ordinal: i32 = 0;
    var result = missing;
    while at < signature.parameters.end {
        var span = Span { start: 0, end: 0 };
        if declared {
            let parameter .= checker.parameters[at];
            if parameter.rest || parameter.optional || parameter.default_value >= 0 { return missing; }
            span = Span { start: parameter.type_start, end: parameter.type_end };
            at += 1;
        } else {
            let parameter .= checker.type_members[at];
            if parameter.rest || parameter.optional || spells(source, parameter.token, "this") { return missing; }
            span = Span { start: at + 1, end: parameter.end };
            at = parameter.end;
        }
        let uses = type_parameter_uses(checker, source, span, generic);
        if uses == 1 && result.container.origin < 0 {
            let view = TypeView { syntax: span, owner: owner };
            let container = delegation_container_origin(checker, source, view);
            if container < 0 { return missing; }
            for i in checker.type_members[span.start].arguments {
                let arg = type_argument_view(checker, view, i);
                if signature_atom(checker, arg.syntax) && spells(source, checker.type_members[arg.syntax.start].token, name) {
                    result = ContainerArgumentSource { container: DelegationContainer { origin: container, parameter: i as i32 },
                        position: if pipe_self { -2 } else { ordinal } };
                }
            }
            if result.container.origin < 0 { return missing; }
        } else if uses > 0 { return missing; }
        ordinal += 1;
    }
    return result;
}

fn rest_argument_source(checker: Checker&, source: const u8[:], owner: i64, signature: CallableAnnotation, arg: TypeView) -> ContainerArgumentSource {
    let missing = ContainerArgumentSource {};
    let nodes = checker.type_members;
    if arg.syntax.start >= arg.syntax.end || nodes[arg.syntax.start].kind != TypeSyntaxKind.Generic ||
       nodes[arg.syntax.start].end != arg.syntax.end || nodes[arg.syntax.start].base_end != arg.syntax.end ||
       nodes[arg.syntax.start].keyof || signature.parameters.start >= signature.parameters.end || !nodes[signature.parameters.start].rest ||
       nodes[signature.parameters.start].end != signature.parameters.end || signature.generic_count != 1 ||
       !signature_atom(checker, Span { start: signature.parameters.start + 1, end: signature.parameters.end }) { return missing; }
    let sequence = nodes[signature.generics.start].token;
    let key = source[sequence.start..sequence.end];
    if !spells(source, nodes[signature.parameters.start + 1].token, key) { return missing; }
    let indexed = type_argument_view(checker, arg, 0);
    let j = indexed.syntax.start;
    if indexed.syntax.end != j + 3 || nodes[j].kind != TypeSyntaxKind.Name || !spells(source, nodes[j].token, key) ||
       nodes[j + 1].kind != TypeSyntaxKind.IndexSuffix || !spells(source, nodes[j + 2].token, "number") ||
       nodes[arg.syntax.start].arguments != 1 { return missing; }
    let alias = type_view_declaration(checker, source, arg);
    if alias < 0 { return missing; }
    let declaration .= checker.declarations[alias];
    if !declaration.alias || declaration.interface_type || declaration.generic_count != 1 ||
       declaration.type_start + 2 >= declaration.type_end { return missing; }
    let head .= nodes[declaration.type_start];
    let conditional .= nodes[declaration.type_start + 1];
    let t = nodes[declaration.generic_start].token;
    if head.kind != TypeSyntaxKind.Name || head.keyof || !spells(source, head.token, source[t.start..t.end]) ||
       conditional.kind != TypeSyntaxKind.Conditional || conditional.end != declaration.type_end ||
       conditional.base_end + 1 != conditional.arguments || conditional.arguments + 1 != conditional.end ||
       !signature_atom(checker, Span { start: conditional.base_end, end: conditional.arguments }) ||
       !signature_atom(checker, Span { start: conditional.arguments, end: conditional.end }) ||
       !spells(source, nodes[conditional.arguments].token, "never") { return missing; }
    let result = nodes[conditional.base_end].token;
    let view = TypeView { syntax: Span { start: declaration.type_start + 2, end: conditional.base_end }, owner: alias };
    let container = delegation_container_origin(checker, source, view);
    if container < 0 { return missing; }
    var slot: i32 = -1;
    for i in nodes[view.syntax.start].arguments {
        let binding = type_argument_view(checker, view, i);
        if binding.syntax.start + 2 != binding.syntax.end || nodes[binding.syntax.start].kind != TypeSyntaxKind.Infer { return missing; }
        if spells(source, nodes[binding.syntax.start + 1].token, source[result.start..result.end]) {
            if slot >= 0 { return missing; }
            slot = i as i32;
        }
    }
    if slot < 0 { return missing; }
    let projected = DelegationContainer { origin: container, parameter: slot };
    return if declared_covariant_slot(checker, projected) {
        ContainerArgumentSource { container: projected, position: 0, rest: true }
    } else { missing };
}

fn container_never_default(checker: Checker&, container: DelegationContainer) -> Span {
    let empty = Span { start: 0, end: 0 };
    let file = callable_origin_file(checker, container.origin);
    if file < 0 || container.parameter < 0 { return empty; }
    let parsed .= checker.parsed_files[file];
    let decl .= checker.all_declarations[container.origin];
    if container.parameter >= decl.generic_count { return empty; }
    let nodes = checker.all_type_members[parsed.members.start..parsed.members.end];
    var at = decl.generic_start;
    for prior in container.parameter { at = nodes[at].end; }
    let parameter .= nodes[at];
    if parameter.base_end + 1 != parameter.end { return empty; }
    let atom .= nodes[parameter.base_end];
    if atom.kind != TypeSyntaxKind.Name || atom.keyof || atom.base_end != atom.end ||
       !spells(checker.published_sources[parsed.source.start..parsed.source.end], atom.token, "never") { return empty; }
    return callable_source_token(parsed.source.start, atom.token);
}

fn record_container_rule(program: Program&, member: ModuleExport&, rule: ContainerArgumentRule) {
    var saved = rule;
    saved.previous = member.container_rule;
    member.container_rule = program.container_argument_rules.len as i32;
    program.container_argument_rules.push(saved);
}

fn publish_container_signature(program: Program&, checker: Checker&, source: const u8[:], owner: i64, member: ModuleExport&,
                             outer: CallableAnnotation, declared: bool, is_value: bool, validate_first: bool = false) {
    let nodes = checker.type_members;
    if outer.returns.start >= outer.returns.end { return; }
    let nested = callable_annotation(checker, source, outer.returns.start, outer.returns.end);
    let curried = !is_value && nested.returns.start < nested.returns.end;
    let ret = if curried { nested.returns } else { outer.returns };
    let view = TypeView { syntax: ret, owner: owner };
    let carrier = delegation_container_origin(checker, source, view);
    if carrier < 0 { return; }
    let decl .= checker.all_declarations[carrier];
    if decl.generic_count < 2 || !decl.interface_type { return; }
    let arity = if declared || is_value { DelegatedCall { result: CallbackParameter {}, minimum: 0, maximum: 0 } }
                else { delegated_method_arity(checker, source, outer) };
    let minimum = if is_value { -1 } else if declared { checker.declarations[owner].minimum_arguments as i32 } else { arity.minimum };
    let maximum = if declared { (outer.parameters.end - outer.parameters.start) as i32 } else { arity.maximum };
    // Only project a parameter declared covariant. Contravariant inference intersects candidates.
    for pos in decl.generic_count {
        let container = DelegationContainer { origin: carrier, parameter: pos as i32 };
        if !declared_covariant_slot(checker, container) { continue; }
        var rule = ContainerArgumentRule { container: container, minimum: minimum, maximum: maximum, curried: curried };
        if curried || (!is_value && !declared) {
            let sign = if curried { nested } else { outer };
            if sign.parameters.start < sign.parameters.end {
                let first = sign.parameters.start;
                let parameter .= nodes[first];
                rule.self_origin = delegation_container_origin(checker, source, TypeView {
                    syntax: Span { start: first + 1, end: parameter.end }, owner: owner });
            }
        }
        if declared {
            var unknown = rule;
            unknown.unknown = true;
            record_container_rule(program, member, unknown);
        }
        let arg = type_argument_view(checker, view, pos);
        if arg.syntax.start >= arg.syntax.end {
            let absent = container_never_default(checker, container);
            if !validate_first && absent.start < absent.end { record_container_rule(program, member, rule); }
            continue;
        }
        let head .= nodes[arg.syntax.start];
        if head.kind == TypeSyntaxKind.Generic && !declared && !curried && !is_value {
            let rest = rest_argument_source(checker, source, owner, outer, arg);
            if rest.container.origin >= 0 { rule.first_input = rest; record_container_rule(program, member, rule); }
            continue;
        }
        if signature_atom(checker, arg.syntax) && spells(source, head.token, "never") {
            if !validate_first { record_container_rule(program, member, rule); }
            continue;
        }
        // A stage may preserve its input and introduce a concrete union arm.
        // Keep the declaration's syntax for tagged handlers. A projection
        // expecting a single forwarded argument cannot represent that union.
        if curried && !validate_first && rule.self_origin == carrier && head.end == arg.syntax.start + 1 &&
           head.end < arg.syntax.end && type_parameter_index(source, nodes, nested.generics,
               Span { start: arg.syntax.start, end: head.end }) >= 0 {
            let other .= nodes[head.end];
            let added = Span { start: head.end, end: arg.syntax.end };
            if other.end == added.end && !other.intersection && !other.keyof &&
               (other.kind == TypeSyntaxKind.Qualified || other.kind == TypeSyntaxKind.Name) &&
               type_parameter_index(source, nodes, outer.generics, added) < 0 &&
               type_parameter_index(source, nodes, nested.generics, added) < 0 {
                let input = generic_argument_source(checker, source, owner, nested, head.token, false, true);
                if input.container == container && input.position == -2 {
                    rule.first_input = input;
                    rule.added_owner = checker.declaration_base + owner;
                    rule.added_arm = added;
                    rule.unknown = true;
                    record_container_rule(program, member, rule);
                    continue;
                }
            }
        }
        if is_value || arg.syntax.end - arg.syntax.start > 2 { continue; }
        var ok = true;
        for j in arg.syntax.start..arg.syntax.end {
            let atom .= nodes[j];
            let one = Span { start: j, end: j + 1 };
            if !signature_atom(checker, one) || atom.intersection { ok = false; break; }
            let outer_generic = type_parameter_index(source, nodes, outer.generics, one) >= 0;
            let inner_generic = curried && type_parameter_index(source, nodes, nested.generics, one) >= 0;
            if outer_generic == inner_generic { ok = false; break; }
            let signature = if inner_generic { nested } else { outer };
            let input = generic_argument_source(checker, source, owner, signature, atom.token, declared && !inner_generic, inner_generic);
            if input.container.origin < 0 || !declared_covariant_slot(checker, input.container) { ok = false; break; }
            if j == arg.syntax.start { rule.first_input = input; } else { rule.second_input = input; }
        }
        if ok && (!validate_first || rule.first_input.position == 0 || rule.second_input.position == 0) { record_container_rule(program, member, rule); }
    }
}

fn merge_container_arguments(left: InferredContainerArgument, right: InferredContainerArgument) -> InferredContainerArgument {
    var result = left;
    result.known = left.known && right.known;
    if !result.known { return result; }
    if left.input.container.origin >= 0 && right.input.container.origin >= 0 && left.input != right.input { result.known = false; }
    if left.input.container.origin < 0 { result.input = right.input; }
    if left.name.start < left.name.end && right.name.start < right.name.end && left.name != right.name { result.known = false; }
    if left.name.start == left.name.end { result.name = right.name; }
    return result;
}

fn parameter_container_argument(checker: Checker&, source: const u8[:], expressions: const Expression[:], owner: i64,
                     index: i64, wanted: DelegationContainer) -> InferredContainerArgument {
    let empty = InferredContainerArgument {};
    let value .= expressions[index];
    if value.kind != ExpressionKind.Property || value.optional { return empty; }
    let left = ungroup(expressions, value.left);
    let root .= expressions[left];
    if root.kind != ExpressionKind.Leaf || local_reference(checker, left) >= 0 { return empty; }
    let name = source[root.token.start..root.token.end];
    if arrow_parameter(checker, source, expressions, owner, name) >= 0 { return empty; }
    let declaration .= checker.declarations[owner];
    let param = find_parameter(checker, source, declaration, name);
    if param < 0 { return empty; }
    let formal .= checker.parameters[param];
    if formal.type_start >= formal.type_end || checker.type_members[formal.type_start].kind != TypeSyntaxKind.Object ||
       checker.type_members[formal.type_start].end != formal.type_end { return empty; }
    let first, last = object_member_span(checker, source, checker.declarations, formal.type_start, formal.type_end);
    let key = object_member_name(source, value.token);
    let start, end = own_property_annotation(checker, source, key, first, last);
    if start >= end || checker.type_members[start - 1].optional { return empty; }
    let view = TypeView { syntax: Span { start: start, end: end }, owner: owner };
    let origin = delegation_container_origin(checker, source, view);
    if origin < 0 || (wanted.origin >= 0 && origin != wanted.origin) { return empty; }
    let container = DelegationContainer { origin: origin, parameter: wanted.parameter };
    let argument = type_argument_view(checker, view, container.parameter);
    if !signature_atom(checker, argument.syntax) { return empty; }
    let generic = type_parameter_index(source, checker.type_members, Span { start: declaration.generic_start, end: declaration.generic_end }, argument.syntax);
    if generic < 0 { return empty; }
    let parameter_name = checker.type_members[argument.syntax.start].token;
    var uses = 0;
    for &formal in checker.parameters[declaration.parameter_start..declaration.parameter_end] {
        uses += type_parameter_uses(checker, source, Span { start: formal.type_start, end: formal.type_end }, parameter_name);
    }
    if uses != 1 { return empty; }
    let offset = checker.parsed_files[checker.file_id].source.start;
    return InferredContainerArgument { container: container, input: ContainerArgumentSource { container: container,
        position: (param - declaration.parameter_start) as i32, property: callable_source_token(offset, value.token) }, known: true };
}

recursive fn infer_container_input(checker: Checker&, source: const u8[:], expressions: const Expression[:], owner: i64,
                                   node: i64, input: ContainerArgumentSource, previous: InferredContainerArgument, bare: bool,
                                   rules: const ContainerArgumentRule[:], remaining: i64) -> InferredContainerArgument {
    let empty = InferredContainerArgument {};
    if input.container.origin < 0 { return InferredContainerArgument { known: true }; }
    if input.position == -2 || bare {
        return if (!bare || input.position == 0) && previous.container == input.container { previous } else { empty };
    }
    if node < 0 || input.position < 0 { return empty; }
    let call .= expressions[node];
    if input.rest {
        if call.alternate == 0 { return empty; }
        var result = InferredContainerArgument { known: true };
        var next = call.right;
        while next >= 0 && result.known {
            result = merge_container_arguments(result, infer_expression_argument(checker, source, expressions, owner, expressions[next].left,
                input.container, rules, remaining));
            next = expressions[next].right;
        }
        return result;
    }
    var arg = pipeline_argument(expressions, call, input.position);
    if arg < 0 { return empty; }
    if input.property.start < input.property.end {
        let obj .= expressions[arg];
        if obj.kind != ExpressionKind.Object { return empty; }
        arg = object_literal_property(source, expressions, obj.left, checker.published_sources[input.property.start..input.property.end]);
        if arg < 0 { return empty; }
    }
    return infer_expression_argument(checker, source, expressions, owner, arg, input.container, rules, remaining);
}

recursive fn infer_container_call(checker: Checker&, source: const u8[:], expressions: const Expression[:], owner: i64,
                             node: i64, first: i32, wanted: DelegationContainer, previous: InferredContainerArgument,
                             is_stage: bool, bare: bool, rules: const ContainerArgumentRule[:], remaining: i64) -> InferredContainerArgument {
    let empty = InferredContainerArgument {};
    if remaining <= 0 { return empty; }
    let count = if bare { 1 } else if node >= 0 { expressions[node].alternate } else { -1 };
    var next = first;
    var result = empty;
    while next >= 0 && next < rules.len {
        let rule .= rules[next];
        next = rule.previous;
        if rule.curried != (is_stage && !bare) || rule.container.parameter != wanted.parameter ||
           (wanted.origin >= 0 && rule.container.origin != wanted.origin) ||
           (count < 0) != (rule.minimum < 0) || count < rule.minimum ||
           (rule.maximum >= 0 && count > rule.maximum) { continue; }
        if result.container.origin >= 0 && result.container != rule.container { return empty; }
        result.container = rule.container;
        if is_stage && previous.container.origin < 0 { continue; }
        if rule.self_origin >= 0 && is_stage && previous.container.origin != rule.self_origin { continue; }
        let first_argument = infer_container_input(checker, source, expressions, owner, node, rule.first_input, previous, bare, rules, remaining - 1);
        if !first_argument.known { continue; }
        let second_argument = infer_container_input(checker, source, expressions, owner, node, rule.second_input, previous, bare, rules, remaining - 1);
        if !second_argument.known { continue; }
        let initial = InferredContainerArgument { container: rule.container, name: rule.name, known: !rule.unknown };
        let combined = merge_container_arguments(merge_container_arguments(initial, first_argument), second_argument);
        if result.known && combined.known && result != combined { return empty; }
        if combined.known { result = combined; }
    }
    return result;
}

recursive fn infer_expression_argument(checker: Checker&, source: const u8[:], expressions: const Expression[:], owner: i64,
                                input: i64, wanted: DelegationContainer, rules: const ContainerArgumentRule[:], remaining: i64) -> InferredContainerArgument {
    let empty = InferredContainerArgument {};
    if remaining <= 0 || input < 0 { return empty; }
    let index = ungroup(expressions, input);
    let exp .= expressions[index];
    if exp.kind == ExpressionKind.Leaf || exp.kind == ExpressionKind.Property {
        let value .= imported_value_member(checker, source, checker.declarations, expressions, owner, index);
        if value.has_value {
            return infer_container_call(checker, source, expressions, owner, -1, value.container_rule, wanted, empty, false, false, rules, remaining);
        }
        if exp.kind == ExpressionKind.Property { return parameter_container_argument(checker, source, expressions, owner, index, wanted); }
        let init = prior_const_initializer(checker, source, expressions, owner, index, exp.token.start);
        return infer_expression_argument(checker, source, expressions, owner, init, wanted, rules, remaining - 1);
    }
    if exp.kind != ExpressionKind.Call || exp.construct || exp.spread_arguments || exp.optional || exp.type_arguments > 0 { return empty; }
    let target .= imported_value_member(checker, source, checker.declarations, expressions, owner, exp.left);
    if target.has_value {
        return infer_container_call(checker, source, expressions, owner, index, target.container_rule,
                                    wanted, empty, false, false, rules, remaining);
    }
    let receiver = pipeline_method_receiver(checker, source, expressions, exp);
    if receiver < 0 { return empty; }
    let position = DelegationContainer { parameter: wanted.parameter };
    var value = infer_expression_argument(checker, source, expressions, owner, receiver, position, rules, remaining - 1);
    let arities = get(checker.pipe_arities, value.container.origin);
    if arities == null || (arities & ((1 as i64) << exp.alternate)) == 0 { return empty; }
    var next = exp.right;
    while next >= 0 {
        let step_index = ungroup(expressions, expressions[next].left);
        let step .= expressions[step_index];
        let bare = step.kind != ExpressionKind.Call;
        if !bare && (step.construct || step.optional || step.spread_arguments || step.type_arguments > 0) { return empty; }
        let callable .= imported_value_member(checker, source, checker.declarations, expressions, owner, if bare { step_index } else { step.left });
        if !callable.has_value { return empty; }
        value = infer_container_call(checker, source, expressions, owner, step_index, callable.container_rule,
            DelegationContainer { parameter: wanted.parameter }, value, true, bare, rules, remaining - 1);
        next = expressions[next].right;
    }
    return if wanted.origin < 0 || value.container.origin == wanted.origin { value } else { empty };
}

fn publish_forwarded_container_argument(program: Program&, checker: Checker&, source: const u8[:], owner: i64, member: ModuleExport&) {
    let decl .= checker.declarations[owner];
    let expressions = checker.expressions;
    if !decl.function_declaration || decl.body < 0 || member.container_rule >= 0 { return; }
    let body .= checker.statements[decl.body];
    if body.kind != StatementKind.Block || body.child < 0 { return; }
    var last = body.child;
    while checker.statements[last].next >= 0 { last = checker.statements[last].next; }
    if checker.statements[last].kind != StatementKind.Return { return; }
    let returned = checker.statements[last].expression;
    if returned < 0 { return; }
    let call .= expressions[ungroup(expressions, returned)];
    if call.kind != ExpressionKind.Call { return; }
    let receiver = pipeline_method_receiver(checker, source, expressions, call);
    if receiver < 0 { return; }
    let base .= expressions[ungroup(expressions, receiver)];
    if base.kind != ExpressionKind.Call { return; }
    let target .= imported_value_member(checker, source, checker.declarations, expressions, owner, base.left);
    if target.container_rule < 0 { return; }
    var unique = -1;
    single_value_return(checker, decl.body, unique, false);
    if unique != returned { return; }
    var next = target.container_rule;
    while next >= 0 && next < program.container_argument_rules.len {
        let seed = program.container_argument_rules[next];
        next = seed.previous;
        if seed.name.start >= seed.name.end || !declared_covariant_slot(checker, seed.container) { continue; }
        let inferred = infer_expression_argument(checker, source, expressions, owner, returned, seed.container, program.container_argument_rules[..], 40);
        if inferred.known {
            record_container_rule(program, member, ContainerArgumentRule { container: inferred.container, name: inferred.name, first_input: inferred.input,
                minimum: decl.minimum_arguments as i32, maximum: (decl.parameter_end - decl.parameter_start) as i32 });
        }
    }
}

// An earlier same-arity overload can change the selected result. A first unary
// overload taking just the complete generic container is applicable whenever
// that container's covariant argument can be recovered from the call.
fn applicable_container_overload(checker: Checker&, source: const u8[:], owner: i64, fields: Span, selected: i64,
                             signature: CallableAnnotation) -> bool, bool {
    let nodes = checker.type_members;
    let arity = delegated_method_arity(checker, source, signature);
    var overlap = false;
    var at = fields.start;
    while at < fields.end {
        let i = at;
        at = nodes[at].end;
        if i == selected { continue; }
        let other = callable_annotation(checker, source, i, at);
        if other.returns.start >= other.returns.end { return false, false; }
        let range = delegated_method_arity(checker, source, other);
        if (range.maximum >= 0 && range.maximum < arity.minimum) || (arity.maximum >= 0 && arity.maximum < range.minimum) { continue; }
        if i < selected { return false, false; }
        overlap = true;
    }
    if !overlap { return true, false; }
    if arity.minimum != 1 || arity.maximum != 1 || signature.parameters.start >= signature.parameters.end { return false, false; }
    let first = signature.parameters.start;
    let view = TypeView { syntax: Span { start: first + 1, end: nodes[first].end }, owner: owner };
    let origin = delegation_container_origin(checker, source, view);
    if origin < 0 || nodes[view.syntax.start].arguments != signature.generic_count ||
       checker.all_declarations[origin].generic_count != signature.generic_count { return false, false; }
    var generic = signature.generics.start;
    for ordinal in signature.generic_count {
        let parameter .= nodes[generic];
        if parameter.end != generic + 1 || type_parameter_uses(checker, source, view.syntax, parameter.token) != 1 { return false, false; }
        generic = parameter.end;
        let arg = type_argument_view(checker, view, ordinal);
        if type_parameter_index(source, nodes, signature.generics, arg.syntax) < 0 { return false, false; }
    }
    return true, true;
}

fn same_container_rules(rules: const ContainerArgumentRule[:], first: i32, second: i32) -> bool {
    var i = first;
    var j = second;
    while i != j {
        if i < 0 || j < 0 { return false; }
        let left = rules[i];
        var right = rules[j];
        i = left.previous;
        j = right.previous;
        right.previous = left.previous;
        if left != right { return false; }
    }
    return true;
}
fn supplied_sibling_type(checker: Checker&, source: const u8[:], expressions: const Expression[:], owner: i64,
                         first: i64, template: CallableResultTemplate) -> Span {
    let empty = Span { start: 0, end: 0 };
    if template.sibling.origin < 0 || template.other_callback.start >= template.other_callback.end { return empty; }
    let object .= expressions[ungroup(expressions, expressions[expressions[first].right].left)];
    let key = checker.published_sources[template.other_callback.start..template.other_callback.end];
    let property = object_literal_property(source, expressions, object.left, key);
    if property < 0 { return empty; }
    let arrow = ungroup(expressions, property);
    let callback .= expressions[arrow];
    if callback.kind != ExpressionKind.Arrow || callback.async_function || callback.generator || callback.right >= 0 { return empty; }
    let index = forwarded_arrow_result(checker, expressions, callback);
    if index < 0 { return empty; }
    let call .= expressions[ungroup(expressions, index)];
    if call.kind != ExpressionKind.Call || call.construct || call.optional || call.spread_arguments || call.type_arguments > 0 { return empty; }
    let value .= imported_value_member(checker, source, checker.declarations, expressions, owner, call.left);
    if !value.has_value || value.parameter_start < 0 || call.alternate < value.minimum_arguments ||
       (!value.rest_parameter && call.alternate > value.parameter_end - value.parameter_start) ||
       contains(checker.call_overload_ranges, value.value_origin) { return empty; }
    let channel = infer_expression_argument(checker, source, expressions, owner, index, template.sibling, checker.container_argument_rules, 40);
    if !channel.known || channel.input.container.origin >= 0 { return empty; }
    if channel.name.start < channel.name.end { return channel.name; }
    return container_never_default(checker, DelegationContainer { origin: template.container.origin, parameter: template.destination });
}
