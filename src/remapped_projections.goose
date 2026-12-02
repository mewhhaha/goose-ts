struct RemappedInput {
    container: i64 = -1,
    slot: i32 = -1,
    field: Span = Span { start: 0, end: 0 },
}

struct RemappedTransform {
    container: i64,
    preserved: u64,
    names: Span,
}

struct RemappedSource {
    container: i64,
    slot: i32,
    parameter: i32,
    field: Span,
    conditional: bool,
}

fn remapped_container_projection(program: Program&, checker: Checker&, source: const u8[:], offset: i64, owner: i64,
                                  annotation: Span) {
    let decl .= checker.declarations[owner];
    if decl.interface_type || decl.generic_count == 0 { return; }
    let nodes = checker.type_members;
    let view = TypeView { syntax: annotation, owner: owner };
    let callable = callable_annotation(checker, source, annotation.start, annotation.end);
    if callable.parameters.start < callable.parameters.end {
        // The first formal can project an inferred slot of the current operation into a payload.
        let first = callable.parameters.start + 1;
        let param = type_view_slice(view, first, nodes[first - 1].end);
        let supplied = type_argument_view(checker, param, 0);
        if type_parameter_index(source, nodes, Span { start: decl.generic_start, end: decl.generic_end }, supplied.syntax) != 0 { return; }
        let helper = type_view_declaration(checker, source, param);
        if helper < 0 { return; }
        let recipe = remapped_extracted_input(checker, source, offset, helper);
        if recipe.container >= 0 { insert(program.remapped_inputs, checker.declaration_base + owner, recipe); }
        return;
    }
    let c = type_view_condition(nodes, annotation);
    if c < 0 || type_parameter_index(source, nodes, Span { start: decl.generic_start, end: decl.generic_end },
                                    Span { start: annotation.start, end: c }) != 0 { return; }
    let cond .= nodes[c];
    if !bare_view_name(checker, source, type_view_slice(view, cond.arguments, cond.end), "never") { return; }
    let pattern = type_view_slice(view, c + 1, cond.base_end);
    let result = type_view_slice(view, cond.base_end, cond.arguments);
    let target = type_view_declaration(checker, source, pattern);
    if target < 0 || !checker.declarations[target].interface_type || delegation_container_origin(checker, source, result) != checker.declaration_base + target ||
       nodes[result.syntax.start].arguments != nodes[pattern.syntax.start].arguments || nodes[pattern.syntax.start].arguments > 63 { return; }
    var preserved: u64 = 0;
    for ordinal in nodes[pattern.syntax.start].arguments {
        let matched = type_argument_view(checker, pattern, ordinal);
        if matched.syntax.end != matched.syntax.start + 2 || nodes[matched.syntax.start].kind != TypeSyntaxKind.Infer { return; }
        let inferred = nodes[matched.syntax.start + 1].token;
        if bare_view_name(checker, source, type_argument_view(checker, result, ordinal), source[inferred.start..inferred.end]) {
            preserved |= (1 as u64) << ordinal;
        }
    }
    if preserved == 0 { return; }
    let schema .= checker.declarations[target];
    let members = declaration_type_shape(nodes, schema);
    let start = program.remapped_forwarders.len;
    var i = members.start;
    while i < members.end {
        let field .= nodes[i];
        if field.kind == TypeSyntaxKind.ObjectProperty && !field.optional {
            let slot = type_parameter_index(source, nodes, Span { start: schema.generic_start, end: schema.generic_end }, Span { start: i + 1, end: field.end });
            if slot >= 0 && (preserved & ((1 as u64) << slot)) != 0 { program.remapped_forwarders.push(projected_member_span(offset, field.token)); }
        }
        i = field.end;
    }
    insert(program.remapped_transforms, checker.declaration_base + owner, RemappedTransform {
        container: checker.declaration_base + target, preserved: preserved, names: Span { start: start, end: program.remapped_forwarders.len }
    });
}

fn remapped_extracted_input(checker: Checker&, source: const u8[:], offset: i64, owner: i64) -> RemappedInput {
    let absent = RemappedInput {};
    let decl .= checker.declarations[owner];
    if !decl.alias || decl.interface_type || decl.generic_count != 1 { return absent; }
    let view = TypeView { syntax: declaration_type_shape(checker.type_members, decl), owner: owner };
    let nodes = checker.type_members;
    let c = type_view_condition(nodes, view.syntax);
    if c < 0 || type_parameter_index(source, nodes, Span { start: decl.generic_start, end: decl.generic_end }, Span { start: view.syntax.start, end: c }) != 0 { return absent; }
    let cond .= nodes[c];
    if cond.arguments != cond.base_end + 3 || !bare_view_name(checker, source, type_view_slice(view, cond.arguments, cond.end), "never") { return absent; }
    let projected .= nodes[cond.base_end];
    let literal = literal_type_index(checker, projected.base_end, projected.end);
    if projected.kind != TypeSyntaxKind.Name || !plain_projection_literal(source, literal) { return absent; }
    let pattern = type_view_slice(view, c + 1, cond.base_end);
    let container = delegation_container_origin(checker, source, pattern);
    if container < 0 { return absent; }
    for ordinal in nodes[pattern.syntax.start].arguments {
        let matched = type_argument_view(checker, pattern, ordinal);
        if matched.syntax.end == matched.syntax.start + 2 && nodes[matched.syntax.start].kind == TypeSyntaxKind.Infer &&
           spells(source, nodes[matched.syntax.start + 1].token, source[projected.token.start..projected.token.end]) {
            return RemappedInput { container: container, slot: ordinal as i32, field: projected_member_span(offset, literal) };
        }
    }
    return absent;
}

// Track which object argument supplies a generic slot, including a conditional normalization of fields.
fn publish_remapped_sources(program: Program&, checker: Checker&, source: const u8[:], offset: i64, owner: i64) {
    let decl .= checker.declarations[owner];
    if decl.type_start >= decl.type_end || decl.function_declaration || checker.values[owner].first_overload >= 0 { return; }
    let signature = callable_annotation(checker, source, decl.type_start, decl.type_end);
    if signature.generic_count < 2 || signature.returns.start >= signature.returns.end { return; }
    let result = TypeView { syntax: signature.returns, owner: owner };
    let container = delegation_container_origin(checker, source, result);
    if container < 0 { return; }
    let nodes = checker.type_members;
    var found: RemappedSource[>..<] = [];
    for ordinal in nodes[result.syntax.start].arguments {
        let operand = type_argument_view(checker, result, ordinal);
        let c = type_view_condition(nodes, operand.syntax);
        var base = operand.syntax;
        if c >= 0 {
            let cond .= nodes[c];
            if cond.arguments >= operand.syntax.end { continue; }
            if !remapped_dictionary(program, checker, source, owner, type_view_slice(operand, c + 1, cond.base_end)) { continue; }
            base.end = c;
            let generic = type_parameter_index(source, nodes, signature.generics, base);
            if generic < 0 || type_parameter_index(source, nodes, signature.generics, Span { start: cond.arguments, end: cond.end }) != generic { continue; }
            let wrapper = type_view_slice(operand, cond.base_end, cond.arguments);
            let arg = type_argument_view(checker, wrapper, 0);
            if type_parameter_index(source, nodes, signature.generics, arg.syntax) != generic { continue; }
        }
        let generic = type_parameter_index(source, nodes, signature.generics, base);
        if generic < 0 { continue; }
        var at = signature.parameters.start;
        var position: i32 = 0;
        while at < signature.parameters.end {
            let param .= nodes[at];
            if at + 1 < param.end && !param.rest && nodes[at + 1].kind == TypeSyntaxKind.Object && nodes[at + 1].end == param.end {
                var field = at + 2;
                while field < param.end {
                    let member .= nodes[field];
                    if member.kind == TypeSyntaxKind.ObjectProperty &&
                       type_parameter_index(source, nodes, signature.generics, Span { start: field + 1, end: member.end }) == generic {
                        found.push(RemappedSource { container: container, slot: ordinal as i32, parameter: position,
                                                    field: projected_member_span(offset, member.token), conditional: c >= 0 });
                    }
                    field = member.end;
                }
            }
            position += 1;
            at = param.end;
        }
    }
    if found.len == 0 { return; }
    let origin = checker.declaration_base + owner;
    if contains(program.remapped_source_ranges, origin) { return; }
    let start = program.remapped_sources.len;
    program.remapped_sources.append(found[..]);
    insert(program.remapped_source_ranges, origin, Span { start: start, end: program.remapped_sources.len });
}

// Interfaces without a string index do not satisfy an object-valued string index constraint.
recursive fn remapped_no_index(program: Program&, checker: Checker&, source: const u8[:], owner: i64, depth: i64) -> bool {
    if depth == 0 { return false; }
    let origin = checker.declaration_base + owner;
    let known = get(program.remapped_nonindexed, origin);
    if known != null { return known; }
    let decl .= checker.declarations[owner];
    if !decl.interface_type || contains(program.augmentation_heads, origin) { return false; }
    let nodes = checker.type_members;
    let members = declaration_type_shape(nodes, decl);
    var i = members.start;
    while i < members.end {
        let item .= nodes[i];
        if item.kind == TypeSyntaxKind.IndexSignature { return false; }
        if item.kind == TypeSyntaxKind.Name || item.kind == TypeSyntaxKind.Qualified || item.kind == TypeSyntaxKind.Generic {
            let view = TypeView { syntax: Span { start: i, end: item.end }, owner: owner };
            let base = type_view_declaration(checker, source, view);
            if base >= 0 {
                if !remapped_no_index(program, checker, source, base, depth - 1) { return false; }
            } else {
                let inherited = imported_type_reference(checker, source, view.syntax, true);
                if !contains(program.remapped_nonindexed, inherited.origin) { return false; }
            }
        }
        i = item.end;
    }
    insert(program.remapped_nonindexed, origin, true);
    return true;
}

fn remapped_dictionary(program: Program&, checker: Checker&, source: const u8[:], owner: i64, view: TypeView) -> bool {
    let target = type_view_declaration(checker, source, view);
    let origin = if target >= 0 { checker.declaration_base + target } else { imported_type_reference(checker, source, view.syntax, true).origin };
    let file = declaration_source_index(checker, origin);
    if file < 0 { return false; }
    let decl .= program.declarations[origin];
    let parsed .= program.parsed[file];
    let nodes = program.members[parsed.members.start..parsed.members.end];
    let text = program.sources[parsed.source.start..parsed.source.end];
    let at = decl.type_start;
    if !decl.alias || decl.interface_type || decl.generic_count != 0 || decl.type_end != at + 4 ||
       nodes[at].kind != TypeSyntaxKind.Object || nodes[at + 1].kind != TypeSyntaxKind.IndexSignature ||
       nodes[at + 1].end != decl.type_end || nodes[at + 1].base_end != at + 3 || nodes[at + 2].kind != TypeSyntaxKind.Name ||
       !(spells(text, nodes[at + 2].token, "string") || spells(text, nodes[at + 2].token, "PropertyKey")) ||
       nodes[at + 3].kind != TypeSyntaxKind.Name { return false; }
    let custom = nodes[at + 3].token;
    var has_value = false;
    let key = nodes[at + 2].token;
    for &candidate in program.declarations[parsed.declarations.start..parsed.declarations.end] {
        if (candidate.alias || candidate.class_declaration || candidate.module_import) && candidate.namespace_owner < 0 && spells(text, candidate.name, text[key.start..key.end]) { return false; }
        if candidate.interface_type && candidate.namespace_owner < 0 && spells(text, candidate.name, text[custom.start..custom.end]) {
            // A required declared member makes the value stricter than any/unknown.
            let fields = declaration_type_shape(nodes, candidate);
            var i = fields.start;
            while i < fields.end {
                let field .= nodes[i];
                if (field.kind == TypeSyntaxKind.ObjectProperty || field.kind == TypeSyntaxKind.ComputedProperty) && !field.optional {
                    has_value = true;
                    break;
                }
                i = field.end;
            }
        }
    }
    return has_value;
}

fn publish_remapped_nominal_value(program: Program&, checker: Checker&, source: const u8[:], owner: i64) {
    let decl .= checker.declarations[owner];
    let origin = checker.declaration_base + owner;
    if decl.type_start >= decl.type_end || !contains(program.value_property_ranges, origin) || checker.values[owner].first_overload >= 0 { return; }
    var view = TypeView { syntax: Span { start: decl.type_start, end: decl.type_end }, owner: owner };
    var callable = decl.function_declaration;
    if !callable {
        let signature = callable_annotation(checker, source, view.syntax.start, view.syntax.end);
        if signature.returns.start < signature.returns.end {
            view.syntax = signature.returns;
            callable = true;
        }
    }
    let head .= checker.type_members[view.syntax.start];
    if head.end != view.syntax.end || head.base_end != view.syntax.end ||
       (head.kind != TypeSyntaxKind.Name && head.kind != TypeSyntaxKind.Generic && head.kind != TypeSyntaxKind.Qualified) { return; }
    let target = type_view_declaration(checker, source, view);
    if target >= 0 && remapped_no_index(program, checker, source, target, 20) {
        insert(program.remapped_nominal_values, origin, callable);
    }
}
