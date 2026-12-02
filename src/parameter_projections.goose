// A conditional can infer a function's first parameter. A restricted return
// type leaves the match uncertain, but an empty fallback cannot add properties.
let PARAMETER_MATCH_POSSIBLE: u8 = 1;
let PARAMETER_MATCH_ALWAYS: u8 = 2;

fn inferred_parameter_name(checker: Checker&, source: const u8[:], span: Span, name: const u8[:]) -> bool {
    let nodes = checker.type_members;
    return span.end == span.start + 2 && nodes[span.start].kind == TypeSyntaxKind.Infer &&
           !nodes[span.start].keyof && nodes[span.start].base_end == span.end &&
           nodes[span.start + 1].kind == TypeSyntaxKind.TypeParameter && spells(source, nodes[span.start + 1].token, name);
}

recursive fn first_parameter_pattern(checker: Checker&, source: const u8[:], view: TypeView,
                                     name: const u8[:], infer: bool, remaining: i64) -> u8 {
    if remaining == 0 || view.syntax.start >= view.syntax.end { return 0; }
    let nodes = checker.type_members;
    var result: u8 = 0;
    var index = view.syntax.start;
    while index < view.syntax.end {
        let part .= nodes[index];
        if part.end <= index || part.end > view.syntax.end || part.end != part.base_end || part.keyof ||
           (index > view.syntax.start && part.intersection) { return 0; }
        var match_kind: u8 = 0;
        if part.kind == TypeSyntaxKind.Group {
            match_kind = first_parameter_pattern(checker, source, type_view_slice(view, index + 1, part.end),
                                                  name, infer, remaining - 1);
        } else if part.kind == TypeSyntaxKind.Function && index + 1 < part.end {
            let param .= nodes[index + 1];
            if param.kind != TypeSyntaxKind.SignatureParameter || param.optional || param.rest ||
               spells(source, param.token, "this") { return 0; }
            let annotation = type_view_slice(view, index + 2, param.end);
            if infer {
                if !inferred_parameter_name(checker, source, annotation.syntax, name) { return 0; }
            } else if !bare_view_name(checker, source, annotation, name) { return 0; }
            for &node in nodes[param.end..part.end] {
                if node.kind == TypeSyntaxKind.Infer || spells(source, node.token, name) { return 0; }
            }
            let returns = type_view_slice(view, param.end, part.end);
            match_kind = if !spells(source, part.token, "new") &&
                            (bare_view_name(checker, source, returns, "unknown") ||
                             bare_view_name(checker, source, returns, "any") ||
                             bare_view_name(checker, source, returns, "void")) { PARAMETER_MATCH_ALWAYS }
                         else { PARAMETER_MATCH_POSSIBLE };
        } else if part.arguments == 1 && (part.kind == TypeSyntaxKind.Generic || part.kind == TypeSyntaxKind.Qualified) {
            let ref = type_view_slice(view, index, part.end);
            let argument = type_argument_view(checker, ref, 0);
            if infer {
                if !inferred_parameter_name(checker, source, argument.syntax, name) { return 0; }
            } else if !bare_view_name(checker, source, argument, name) { return 0; }
            let target = type_view_declaration(checker, source, ref);
            if target < 0 { return 0; }
            let decl .= checker.declarations[target];
            if !decl.alias || decl.interface_type || decl.generic_count != 1 { return 0; }
            let formal = nodes[decl.generic_start].token;
            match_kind = first_parameter_pattern(checker, source, TypeView {
                owner: target, syntax: Span { start: decl.type_start, end: decl.type_end },
            }, source[formal.start..formal.end], false, remaining - 1);
        }
        if match_kind == 0 { return 0; }
        if match_kind > result { result = match_kind; }
        index = part.end;
    }
    return result;
}

fn conditional_first_parameter(checker: Checker&, source: const u8[:], owner: i64) -> u8 {
    let decl .= checker.declarations[owner];
    let nodes = checker.type_members;
    let at = decl.type_start;
    if decl.generic_count != 1 || at + 1 >= decl.type_end || nodes[at + 1].kind != TypeSyntaxKind.Conditional { return 0; }
    let view = TypeView { owner: owner, syntax: Span { start: at, end: decl.type_end } };
    let branch .= nodes[at + 1];
    let parameter = nodes[decl.generic_start].token;
    let subject = source[parameter.start..parameter.end];
    if branch.end != decl.type_end || !bare_view_name(checker, source, type_view_slice(view, at, at + 1), subject) ||
       branch.arguments != branch.base_end + 1 { return 0; }
    let result = nodes[branch.base_end].token;
    let name = source[result.start..result.end];
    if !bare_view_name(checker, source, type_view_slice(view, branch.base_end, branch.arguments), name) { return 0; }
    let pattern = first_parameter_pattern(checker, source, type_view_slice(view, at + 2, branch.base_end), name, true, 8);
    if pattern != PARAMETER_MATCH_POSSIBLE { return pattern; }
    var fallback = branch.arguments;
    // A function value cannot be a property key, so skip the true arm of this guard.
    if fallback + 2 < branch.end && nodes[fallback + 1].kind == TypeSyntaxKind.Conditional {
        let test .= nodes[fallback + 1];
        let bound .= nodes[fallback + 2];
        if test.end != branch.end || !bound.keyof || bound.end != test.base_end ||
           !bare_view_name(checker, source, type_view_slice(view, fallback, fallback + 1), subject) { return 0; }
        fallback = test.arguments;
    }
    return if fallback + 1 == branch.end && nodes[fallback].kind == TypeSyntaxKind.Object &&
              !nodes[fallback].keyof && nodes[fallback].base_end == branch.end { pattern } else { 0 };
}

struct ProjectedFunctionParameter {
    match_kind: u8 = 0,
    slot: i64 = -1,
    local: Span = Span { start: 0, end: 0 },
}

fn projected_function_parameter(checker: Checker&, source: const u8[:], span: Span,
                                alias: const ExportedType&) -> ProjectedFunctionParameter {
    let absent = ProjectedFunctionParameter {};
    let nodes = checker.type_members;
    let head .= nodes[span.start];
    if head.arguments != 1 || head.base_end != span.end || head.end != span.end || head.keyof ||
       (head.kind != TypeSyntaxKind.Generic && head.kind != TypeSyntaxKind.Qualified) { return absent; }
    var first = span.start + 1;
    while first < span.end && nodes[first].kind == TypeSyntaxKind.QueryProperty { first += 1; }
    if first >= span.end || nodes[first].kind != TypeSyntaxKind.Query || nodes[first].end != span.end { return absent; }
    var projection = alias.first_parameter_match;
    if alias.origin < 0 {
        let name = source[head.token.start..head.token.end];
        if local_type_alias(checker, name, head.token.start) >= 0 || declared_type_parameter(checker, source, name) { return absent; }
        let target = type_view_declaration(checker, source, TypeView { syntax: span, owner: checker.type_owner });
        if target >= 0 && checker.declarations[target].alias && !checker.declarations[target].interface_type {
            projection = conditional_first_parameter(checker, source, target);
        }
    }
    if projection == 0 { return absent; }
    let member .= imported_type_query_member(checker, source, first, span.end);
    if member.value_origin < 0 {
        let query .= nodes[first];
        if first + 1 != span.end { return absent; }
        let local = get(checker.symbols, source[query.token.start..query.token.end]);
        if local == null { return absent; }
        let decl .= checker.declarations[local];
        if !decl.function_declaration || decl.generic_count > 0 || decl.minimum_arguments > 1 ||
           decl.rest_parameter || decl.overload_signature || checker.values[local].first_overload >= 0 { return absent; }
        let parameter = local_parameters_element(checker, source, first, span.end, 0);
        return if parameter.start < parameter.end { ProjectedFunctionParameter { match_kind: projection, local: parameter } }
               else { absent };
    }
    if !checker.all_declarations[member.value_origin].function_declaration || member.generic_count > 0 ||
       member.rest_parameter || member.minimum_arguments > 1 || member.parameter_start < 0 ||
       member.ambient_overloads.start < member.ambient_overloads.end || contains(checker.call_overload_ranges, member.value_origin) {
        return absent;
    }
    let override = get(checker.parameter_tuple_signatures, member.value_origin);
    let arguments = if override != null { override } else { Span { start: member.parameter_start, end: member.parameter_end } };
    return if arguments.start >= 0 && arguments.start < arguments.end {
        ProjectedFunctionParameter { match_kind: projection, slot: arguments.start }
    } else { absent };
}
