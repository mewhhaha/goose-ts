// Ambient signatures are published before an ordinary Checker exists.
// Preserve callback parameters in the same arena used by source declarations.
fn ambient_callback_annotation(source: const u8[:], members: const TypeSyntax[:], annotation: Span) -> i64 {
    var at = annotation.start;
    var callable = -1;
    while at < annotation.end {
        var head = at;
        let branch .= members[head];
        if branch.end <= head || branch.end > annotation.end || branch.intersection || branch.keyof { return -1; }
        while members[head].kind == TypeSyntaxKind.Group && members[head].base_end == members[head].end &&
              members[head + 1].end == members[head].end && !members[head + 1].intersection {
            head += 1;
        }
        let syntax .= members[head];
        let primitive = annotation_member_type(source, syntax.token);
        let nullish = syntax.kind == TypeSyntaxKind.Name && syntax.base_end == syntax.end &&
                      (primitive & TYPE_NULLISH) != 0;
        if !nullish {
            if callable >= 0 || primitive != TYPE_UNKNOWN || syntax.keyof || syntax.base_end != syntax.end ||
               ((syntax.kind == TypeSyntaxKind.Function || syntax.kind == TypeSyntaxKind.GenericFunction) &&
                spells(source, syntax.token, "new")) { return -1; }
            callable = head;
        }
        at = branch.end;
    }
    return callable;
}

fn ambient_callback_alias_argument(members: const TypeSyntax[:], site: i64, generics: Span, ordinal: i64) -> Span {
    let syntax .= members[site];
    if ordinal < syntax.arguments && syntax.kind == TypeSyntaxKind.Generic {
        var argument = site + 1;
        for _ in ordinal { argument = members[argument].argument_end; }
        return Span { start: argument, end: members[argument].argument_end };
    }
    var parameter = generics.start;
    for _ in ordinal { parameter = members[parameter].end; }
    return Span { start: members[parameter].base_end, end: members[parameter].end };
}

fn publish_ambient_callback(program: Program&, source: const u8[:], members: const TypeSyntax[:],
                           annotation: Span, aliases: HashTable<const u8[:], i64>? = null) -> Span {
    let none = Span { start: -1, end: -1 };
    let site = ambient_callback_annotation(source, members, annotation);
    if site < 0 { return none; }
    var function = site;
    var generics = Span { start: 0, end: 0 };
    let syntax .= members[site];
    if (syntax.kind == TypeSyntaxKind.Name || syntax.kind == TypeSyntaxKind.Generic) && aliases != null {
        let name = source[syntax.token.start..syntax.token.end];
        let entry = get(aliases, name);
        if entry == null { return none; }
        let alias: i64 = entry;
        let item .= members[alias];
        generics = Span { start: alias + 1, end: item.base_end };
        function = ambient_callback_annotation(source, members, Span { start: item.base_end, end: item.end });
        if function < 0 { return none; }
    }
    let signature .= members[function];
    if signature.kind != TypeSyntaxKind.Function && signature.kind != TypeSyntaxKind.GenericFunction { return none; }
    let start = program.callback_types.len;
    var at = function + 1;
    for _ in signature.arguments { at = members[at].end; }
    while at < signature.end && members[at].kind == TypeSyntaxKind.SignatureParameter {
        let parameter .= members[at];
        var input = Span { start: at + 1, end: parameter.end };
        at = parameter.end;
        if spells(source, parameter.token, "this") { continue; }
        if signature.arguments == 0 {
            let ordinal = type_parameter_index(source, members, generics, input);
            if ordinal >= 0 { input = ambient_callback_alias_argument(members, site, generics, ordinal); }
        }
        let types = ambient_primitive_type(source, members, input.start, input.end);
        let unknown = input.start + 1 == input.end && spells(source, members[input.start].token, "unknown");
        program.callback_types.push(CallbackParameter {
            types: if parameter.optional && program.strict_null_checks && types != TYPE_UNKNOWN { types | TYPE_UNDEFINED } else { types },
            rest: parameter.rest, unknown_type: unknown,
        });
    }
    return Span { start: start, end: program.callback_types.len };
}

// Ambient modules in one .d.ts file can have unrelated aliases with the
// same name. Restrict lookup to the body containing the annotation.
fn ambient_sibling(checker: Checker&, view: DeclaredType, kind: TypeSyntaxKind, token: Token) -> i64 {
    let members = declared_type_members(checker, view.file);
    let source = declared_type_source(checker, view.file);
    let name = source[token.start..token.end];
    let declarations = checker.parsed_files[view.file].declarations;
    var scope = Span { start: -1, end: -1 };
    for &declaration in checker.all_declarations[declarations.start..declarations.end] {
        if declaration.ambient_module_body && declaration.type_start <= view.syntax.start && view.syntax.start < declaration.type_end {
            scope = Span { start: declaration.type_start, end: declaration.type_end };
            break;
        }
    }
    if scope.start < 0 { return -1; }
    var at = scope.start;
    while at < view.syntax.start {
        let item .= members[at];
        if item.kind == TypeSyntaxKind.AmbientNamespace && item.end > view.syntax.start {
            scope = Span { start: at + 1, end: item.end };
            at += 1;
        } else { at = max(at + 1, item.end); }
    }
    at = scope.start;
    while at < scope.end {
        let item .= members[at];
        if item.kind == kind && spells(source, item.token, name) { return at; }
        at = max(at + 1, item.end);
    }
    return -1;
}

fn ambient_listener_type(checker: Checker&, input: DeclaredType, namespace_head: i64 = -1) -> DeclaredType {
    if input.file < 0 { return input; }
    let members = declared_type_members(checker, input.file);
    let source = declared_type_source(checker, input.file);
    let site = ambient_callback_annotation(source, members, input.syntax);
    if site < 0 { return input; }
    let node .= members[site];
    if node.kind != TypeSyntaxKind.Name && node.kind != TypeSyntaxKind.Generic { return input; }
    if node.kind == TypeSyntaxKind.Name && namespace_head >= 0 {
        let name = source[node.token.start..node.token.end];
        var scope = namespace_head;
        while scope >= 0 {
            let fragment .= checker.global_namespaces[scope];
            let syntax, _ = ambient_namespace_type(checker, fragment, name, 0, true);
            if syntax.start < syntax.end { return DeclaredType { file: fragment.file, syntax: syntax }; }
            scope = fragment.previous;
        }
    }
    let alias = ambient_sibling(checker, input, TypeSyntaxKind.AmbientAlias, node.token);
    if alias < 0 { return input; }
    let item .= members[alias];
    let declaration = DeclaredType { file: input.file, syntax: Span { start: alias, end: item.end } };
    let bound = instantiate_declared_signature(checker, declaration, input, Span { start: site + 1, end: node.end });
    return declared_type_slice(bound, item.base_end, item.end);
}

fn awaited_record_property(checker: Checker&, source: const u8[:], owner: i64, access: const Expression&) -> DeclaredMember {
    let expressions = checker.expressions;
    var at = ungroup(expressions, access.left);
    if expressions[at].kind == ExpressionKind.Leaf {
        at = prior_const_initializer(checker, source, expressions, owner, at, expressions[at].token.start);
        if at < 0 { return DeclaredMember {}; }
        at = ungroup(expressions, at);
    }
    if expressions[at].kind != ExpressionKind.Unary || !spells(source, expressions[at].token, "await") {
        return DeclaredMember {};
    }
    let view = declared_value_type(checker, source, owner, at, 8);
    if view.file < 0 || view.syntax.start >= view.syntax.end ||
       !contains(checker.ambient_name_types, checker.parsed_files[view.file].members.start + view.syntax.start) {
        return DeclaredMember {};
    }
    return declared_member(checker, view, object_member_name(source, access.token), -1, 8);
}

fn ambient_record_property(checker: Checker&, view: DeclaredType, origin: i64, name: const u8[:]) -> DeclaredMember {
    let file = declaration_source_index(checker, origin, true);
    if file < 0 { return DeclaredMember {}; }
    let members = declared_type_members(checker, file);
    let source = declared_type_source(checker, file);
    let start = origin - checker.parsed_files[file].members.start;
    let record .= members[start];
    var at = start + 1;
    for _ in record.arguments { at = members[at].end; }
    let generics = Span { start: start + 1, end: at };
    while at < record.end {
        let item .= members[at];
        at = max(at + 1, item.end);
        let field = item.kind == TypeSyntaxKind.AmbientClassMember && !item.ambient_static && item.base_end < 0;
        if !field && item.kind != TypeSyntaxKind.ObjectProperty { continue; }
        if object_member_name(source, item.token) != name { continue; }
        let annotation = Span { start: if field { item.argument_end } else { item.base_end }, end: item.end };
        if annotation.start < 0 || annotation.start >= annotation.end { break; }
        var result = DeclaredType { file: file, syntax: annotation };
        let ordinal = type_parameter_index(source, members, generics, annotation);
        if ordinal >= 0 {
            let site = declared_type_members(checker, view.file);
            if ordinal < site[view.syntax.start].arguments {
                var arg = view.syntax.start + 1;
                for _ in ordinal { arg = site[arg].argument_end; }
                result = declared_type_slice(view, arg, site[arg].argument_end);
            } else {
                var param = generics.start;
                for _ in ordinal { param = members[param].end; }
                result.syntax = Span { start: members[param].base_end, end: members[param].end };
            }
        }
        return DeclaredMember { annotation: result, present: true, optional: item.optional };
    }
    return DeclaredMember {};
}

fn ambient_instance_property(checker: Checker&, view: DeclaredType, name: const u8[:]) -> DeclaredMember {
    let argument = declared_wrapper_argument(checker, view, "InstanceType");
    let constructor = resolve_declared_type(checker, argument);
    if constructor.file < 0 || constructor.nominal || constructor.syntax.start + 1 != constructor.syntax.end {
        return DeclaredMember {};
    }
    let members = declared_type_members(checker, constructor.file);
    let query .= members[constructor.syntax.start];
    if query.kind != TypeSyntaxKind.Query || query.keyof { return DeclaredMember {}; }
    let origin = ambient_sibling(checker, constructor, TypeSyntaxKind.AmbientClass, query.token);
    if origin < 0 { return DeclaredMember {}; }
    let source = declared_type_source(checker, constructor.file);
    var at = origin + 1;
    while at < members[origin].end {
        let item .= members[at];
        let start = at;
        at = max(at + 1, item.end);
        if item.kind != TypeSyntaxKind.AmbientClassMember || item.ambient_static || item.base_end >= 0 ||
           item.argument_end <= start || item.argument_end >= item.end || object_member_name(source, item.token) != name {
            continue;
        }
        let field = DeclaredType { file: constructor.file, syntax: Span { start: item.argument_end, end: item.end } };
        return DeclaredMember { annotation: field, present: true, optional: item.optional };
    }
    return DeclaredMember {};
}
