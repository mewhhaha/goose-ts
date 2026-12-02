// A string literal cannot satisfy a union whose members all require a call or construct signature.
recursive fn callable_only_type(checker: Checker&, source: const u8[:], view: TypeView, remaining: i64) -> bool {
    if remaining == 0 || view.syntax.start >= view.syntax.end { return false; }
    let nodes = checker.type_members;
    var index = view.syntax.start;
    while index < view.syntax.end {
        let head .= nodes[index];
        if head.keyof || head.base_end != head.end { return false; }
        if head.kind == TypeSyntaxKind.Group {
            if !callable_only_type(checker, source, type_view_slice(view, index + 1, head.end), remaining - 1) { return false; }
        } else if head.kind != TypeSyntaxKind.Function && head.kind != TypeSyntaxKind.GenericFunction {
            let part = type_view_slice(view, index, head.end);
            let local = type_view_declaration(checker, source, part);
            if local < 0 { return false; }
            let decl .= checker.declarations[local];
            if !decl.alias || decl.interface_type || !callable_only_type(checker, source,
                TypeView { syntax: Span { start: decl.type_start, end: decl.type_end }, owner: local }, remaining - 1) { return false; }
        }
        index = head.end;
    }
    return true;
}

recursive fn intrinsic_index_selector(checker: Checker&, source: const u8[:], owner: i64, remaining: i64 = 8) -> i64 {
    if remaining == 0 { return -1; }
    let decl .= checker.declarations[owner];
    if !decl.alias || decl.interface_type || decl.generic_count != 1 { return -1; }
    let nodes = checker.type_members;
    let parameter = nodes[decl.generic_start].token;
    let name = source[parameter.start..parameter.end];
    var view = TypeView { syntax: Span { start: decl.type_start, end: decl.type_end }, owner: owner };
    for depth in 4 {
        let test = type_view_condition(nodes, view.syntax);
        if test < 0 { break; }
        let branch .= nodes[test];
        if !bare_view_name(checker, source, type_view_slice(view, view.syntax.start, test), name) { return -1; }
        let wanted = type_view_slice(view, test + 1, branch.base_end);
        if wanted.syntax.start >= wanted.syntax.end { return -1; }
        let head .= nodes[wanted.syntax.start];
        if head.keyof {
            if head.end != wanted.syntax.end || head.base_end != head.end || head.arguments != 0 { return -1; }
            let table = type_view_declaration(checker, source, wanted);
            if table < 0 { return -1; }
            let yes = type_view_slice(view, branch.base_end, branch.arguments);
            if yes.syntax.start >= yes.syntax.end || type_view_declaration(checker, source, yes) != table { return -1; }
            view = yes;
            break;
        }
        if !callable_only_type(checker, source, wanted, 8) { return -1; }
        view.syntax.start = branch.arguments;
    }
    if view.syntax.start >= view.syntax.end { return -1; }
    let head .= nodes[view.syntax.start];
    if !head.keyof && head.arguments == 1 && head.end == view.syntax.end && head.base_end == head.end {
        let arg = type_argument_view(checker, view, 0);
        if !bare_view_name(checker, source, arg, name) { return -1; }
        let target = type_view_declaration(checker, source, view);
        return if target >= 0 { intrinsic_index_selector(checker, source, target, remaining - 1) } else { -1 };
    }
    if head.keyof || head.end != view.syntax.end || head.base_end + 2 != head.end ||
       nodes[head.base_end].kind != TypeSyntaxKind.IndexSuffix ||
       !bare_view_name(checker, source, type_view_slice(view, head.base_end + 1, head.end), name) { return -1; }
    let table = type_view_declaration(checker, source, view);
    return if table >= 0 && checker.declarations[table].interface_type { checker.declaration_base + table } else { -1 };
}

fn record_jsx_query(program: Program&, tag: const u8[:], attribute: Span) {
    let name = program.sources[attribute.start..attribute.end];
    let head = get(program.jsx_query_heads, tag);
    var entry = if head != null { head } else { -1 };
    while entry >= 0 {
        let query .= program.jsx_queries[entry];
        if program.sources[query.name.start..query.name.end] == name { return; }
        entry = query.next;
    }
    program.jsx_queries.push(JsxAttributeQuery { name: attribute, next: if head != null { head } else { -1 } });
    insert(program.jsx_query_heads, tag, program.jsx_queries.len - 1);
}

fn collect_literal_jsx_queries(program: Program&) {
    let attributes = get(program.jsx_query_heads, "");
    if attributes == null { return; }
    let first: i64 = attributes;
    // Literal tags without their own JSX attributes all use the same query list.
    var shared = -1;
    var next = first;
    while next >= 0 {
        let query = program.jsx_queries[next];
        program.jsx_queries.push(JsxAttributeQuery { name: query.name, next: shared });
        shared = program.jsx_queries.len - 1;
        next = query.next;
    }
    var seen = HashTable<const u8[:], bool> {};
    for &file in program.parsed {
        let source = program.sources[file.source.start..file.source.end];
        let nodes = program.members[file.members.start..file.members.end];
        for &part, i in nodes {
            if part.arguments == 0 || (part.kind != TypeSyntaxKind.Generic && part.kind != TypeSyntaxKind.Qualified) { continue; }
            var j = i + 1;
            while j < part.end && nodes[j].kind == TypeSyntaxKind.QueryProperty { j += 1; }
            if j >= part.end || nodes[j].kind != TypeSyntaxKind.Name || nodes[j].argument_end != j + 1 ||
               nodes[j].token.kind != TokenKind.String || !plain_projection_literal(source, nodes[j].token) { continue; }
            let tag = object_member_name(source, nodes[j].token);
            if !jsx_intrinsic_name(tag) || contains(seen, tag) { continue; }
            insert(seen, tag, true);
            if !contains(program.jsx_query_heads, tag) {
                insert(program.jsx_query_heads, tag, shared);
                continue;
            }
            var at = first;
            while at >= 0 {
                let query = program.jsx_queries[at];
                record_jsx_query(program, tag, query.name);
                at = query.next;
            }
        }
    }
}

fn intrinsic_selector_context(program: Program&, checker: Checker&, source: const u8[:], syntax: Span, selector: i64) -> Span {
    let empty = Span { start: 0, end: 0 };
    if selector < 0 || syntax.start >= syntax.end { return empty; }
    let nodes = checker.type_members;
    let head .= nodes[syntax.start];
    if head.arguments != 1 || head.keyof || head.end != syntax.end || head.base_end != head.end { return empty; }
    let view = TypeView { syntax: syntax, owner: checker.type_owner };
    let arg = type_argument_view(checker, view, 0);
    if !signature_atom(checker, arg.syntax) || !plain_projection_literal(source, nodes[arg.syntax.start].token) { return empty; }
    return intrinsic_tag_callbacks(program, selector, object_member_name(source, nodes[arg.syntax.start].token));
}

fn intrinsic_tag_callbacks(program: Program&, selector: i64, name: const u8[:]) -> Span {
    let empty = Span { start: 0, end: 0 };
    let entries = get(program.jsx_tag_contexts, selector);
    if entries == null || entries.end > program.object_callbacks.len { return empty; }
    for &tag in program.object_callbacks[entries.start..entries.end] {
        if program.sources[tag.name.start..tag.name.end] == name { return tag.properties; }
    }
    return empty;
}

// These keys do not depend on the type arguments. An index signature or an
// unresolved/augmented base could contribute another key at instantiation.
recursive fn fixed_interface_property_names(checker: Checker&, source: const u8[:], owner: i64,
                                           names: Token[>..<]&, remaining: i64) -> bool {
    if remaining == 0 { return false; }
    let decl .= checker.declarations[owner];
    if !decl.interface_type || contains(checker.augmentation_heads, checker.declaration_base + owner) ||
       other_named_interface(checker, source[decl.name.start..decl.name.end], decl.name.start, decl.member_start) { return false; }
    var index = decl.type_start;
    while index < decl.type_end {
        let node .= checker.type_members[index];
        if node.kind == TypeSyntaxKind.ObjectProperty {
            if node.token.kind != TokenKind.Identifier { return false; }
            names.push(node.token);
        } else if node.kind == TypeSyntaxKind.Name && !node.keyof && node.end == index + 1 {
            let base = type_view_declaration(checker, source, TypeView { owner: owner, syntax: Span { start: index, end: node.end } });
            if base < 0 || !fixed_interface_property_names(checker, source, base, names, remaining - 1) { return false; }
        } else { return false; }
        index = node.end;
    }
    return true;
}
