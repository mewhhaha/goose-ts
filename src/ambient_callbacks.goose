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
