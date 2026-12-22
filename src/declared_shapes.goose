// A type annotation keeps the file whose syntax and names it uses. Type
// arguments can point back to a different file, including the caller's.
struct DeclaredType {
    file: i64 = -1,
    syntax: Span = Span { start: 0, end: 0 },
    owner: i64 = -1,
    enclosing: i64 = -1,
    bindings: i64 = -1,
    signature: i64 = -1,
    nominal: bool = false,
    distributed: bool = false,
    combined: u8 = TYPE_UNKNOWN,
    array: bool = false,
    mapped_key: i32 = -1,
    inferred_literal: i32 = -1,
    callback_expression: i64 = -1,
    callback_declaration: i64 = -1,
}

struct DeclaredTypeBinding {
    owner: i64,
    name: Token,
    argument: DeclaredType,
    previous: i64,
}

fn declared_type_members(checker: Checker&, file: i64) -> const TypeSyntax[:] {
    let span = checker.parsed_files[file].members;
    return checker.all_type_members[span.start..span.end];
}

fn declared_type_source(checker: Checker&, file: i64) -> const u8[:] {
    let span = checker.parsed_files[file].source;
    return checker.published_sources[span.start..span.end];
}

fn declared_type_slice(view: DeclaredType, start: i64, end: i64) -> DeclaredType {
    if start >= end { return DeclaredType {}; }
    var result = view;
    result.syntax = Span { start: start, end: end };
    result.nominal = false;
    result.distributed = false;
    return result;
}

fn declared_export_origin(checker: Checker&, file: i64, name: const u8[:], type_name: bool) -> i64 {
    let slot = get(checker.module_export_indices, ScopedMemberName { owner: file, name: name });
    if slot == null || slot >= checker.published_exports.len { return -1; }
    let member .= checker.published_exports[slot].member;
    return if type_name && member.has_type { member.alias.origin }
           else if !type_name && member.has_value { member.value_origin }
           else { -1 };
}

fn declared_type_origin(checker: Checker&, file: i64, syntax: i64, name: const u8[:], qualifier: const u8[:] = "") -> i64 {
    let parsed .= checker.parsed_files[file];
    // The local binder has already indexed unqualified names. Imported and
    // merged declarations still need their original source-order lookup.
    if file == checker.file_id && qualifier.len == 0 && checker.type_bindings_complete &&
       !contains(checker.imports, name) {
        let local = get(checker.aliases, name);
        if local == null { return -1; }
        let declaration .= checker.declarations[local];
        if declaration.alias && !checker.alias_states[local].duplicate_name {
            return parsed.declarations.start + local;
        }
    }
    // Keep source-order resolution for imports and declaration merging. Cache
    // both hits and misses only for this file check, while exports are stable.
    if qualifier.len > 0 { return scan_declared_origin(checker, file, name, qualifier); }
    let key = parsed.members.start + syntax;
    let cached = get(checker.declared_origins, key);
    if cached != null { return cached; }
    let origin = scan_declared_origin(checker, file, name, qualifier);
    insert(checker.declared_origins, key, origin);
    return origin;
}

fn scan_declared_origin(checker: Checker&, file: i64, name: const u8[:], qualifier: const u8[:],
                        type_name: bool = true) -> i64 {
    let parsed .= checker.parsed_files[file];
    let source = declared_type_source(checker, file);
    for &declaration, local in checker.all_declarations[parsed.declarations.start..parsed.declarations.end] {
        let matches = if type_name { declaration.alias || declaration.class_declaration }
                      else { !declaration.class_member && (declaration.function_declaration ||
                             (declaration.type_start < declaration.type_end && module_variable_declaration(source, declaration))) };
        if declaration.namespace_owner >= 0 {
            if qualifier.len > 0 && matches && spells(source, declaration.name, qualifier) {
                let scope .= checker.all_declarations[parsed.declarations.start + declaration.namespace_owner];
                if scope.namespace_owner < 0 && spells(source, scope.name, name) { return parsed.declarations.start + local; }
            }
            continue;
        }
        if qualifier.len == 0 && matches &&
           spells(source, declaration.name, name) { return parsed.declarations.start + local; }
        if !declaration.named_import || declaration.dependency < 0 { continue; }
        for &specifier in checker.all_specifiers[parsed.specifiers.start + declaration.export_start..parsed.specifiers.start + declaration.export_end] {
            if !spells(source, specifier.public_name, name) { continue; }
            let imported = if specifier.default_import { "default" } else { object_member_name(source, specifier.local) };
            if qualifier.len > 0 {
                var file = declaration.dependency;
                if !specifier.namespace_specifier {
                    // A named import can refer to an export * as namespace.
                    let slot = get(checker.module_export_indices, ScopedMemberName { owner: file, name: imported });
                    if slot == null || slot >= checker.published_exports.len { return -1; }
                    let exported .= checker.published_exports[slot].member;
                    if exported.namespace_file < 0 || exported.namespace_exports.start >= 0 { return -1; }
                    file = exported.namespace_file;
                }
                return declared_export_origin(checker, file, qualifier, type_name);
            }
            if specifier.namespace_specifier { return -1; }
            return declared_export_origin(checker, declaration.dependency, imported, type_name);
        }
    }
    return -1;
}

fn imported_namespace_type(checker: Checker&, file: i64, root: const u8[:], scope: const u8[:], name: const u8[:]) -> i64 {
    let parsed .= checker.parsed_files[file];
    let source = declared_type_source(checker, file);
    for &declaration in checker.all_declarations[parsed.declarations.start..parsed.declarations.end] {
        if !declaration.named_import || declaration.dependency < 0 { continue; }
        for &specifier in checker.all_specifiers[parsed.specifiers.start + declaration.export_start..parsed.specifiers.start + declaration.export_end] {
            if specifier.namespace_specifier && spells(source, specifier.public_name, root) {
                return scan_declared_origin(checker, declaration.dependency, scope, name);
            }
        }
    }
    return -1;
}

fn declared_namespace_type(checker: Checker&, view: DeclaredType, name: const u8[:]) -> i64 {
    if view.owner < 0 { return -1; }
    let scope = checker.all_declarations[view.owner].namespace_owner;
    if scope < 0 { return -1; }
    let span = checker.parsed_files[view.file].declarations;
    let source = declared_type_source(checker, view.file);
    for &declaration, local in checker.all_declarations[span.start..span.end] {
        if declaration.namespace_owner == scope && (declaration.alias || declaration.class_declaration) &&
           spells(source, declaration.name, name) { return span.start + local; }
    }
    return -1;
}

fn declared_type_parameter(checker: Checker&, view: DeclaredType, name: const u8[:], owner: i64) -> i64 {
    if owner < 0 { return -1; }
    let declaration .= checker.all_declarations[owner];
    if declaration.generic_count == 0 { return -1; }
    let members = declared_type_members(checker, view.file);
    let source = declared_type_source(checker, view.file);
    var index = declaration.generic_start;
    while index < declaration.generic_end {
        if spells(source, members[index].token, name) { return index; }
        index = members[index].end;
    }
    return -1;
}

fn declared_generic_argument(checker: Checker&, view: DeclaredType, name: const u8[:]) -> DeclaredType, bool {
    let source = declared_type_source(checker, view.file);
    var owner = -1;
    if view.signature >= 0 {
        let members = declared_type_members(checker, view.file);
        var parameter = view.signature + 1;
        for _ in members[view.signature].arguments {
            if spells(source, members[parameter].token, name) {
                owner = -2 - checker.parsed_files[view.file].members.start - parameter;
                break;
            }
            parameter = members[parameter].end;
        }
    }
    if owner == -1 {
        if declared_type_parameter(checker, view, name, view.owner) >= 0 { owner = view.owner; }
        else if declared_type_parameter(checker, view, name, view.enclosing) >= 0 { owner = view.enclosing; }
        else { return DeclaredType {}, false; }
    }
    var index = view.bindings;
    while index >= 0 {
        let binding .= checker.declared_type_bindings[index];
        if binding.owner == owner && spells(source, binding.name, name) { return binding.argument, true; }
        index = binding.previous;
    }
    return DeclaredType {}, true;
}

fn bind_declared_type(checker: Checker&, parent: DeclaredType, origin: i64, arguments: Span,
                      contextual: bool = false) -> DeclaredType {
    let file = declaration_source_index(checker, origin);
    if file < 0 { return DeclaredType {}; }
    let declaration .= checker.all_declarations[origin];
    let members = declared_type_members(checker, file);
    let caller = declared_type_members(checker, parent.file);
    var binding = parent.bindings;
    var actual = arguments.start;
    var formal = declaration.generic_start;
    while formal < declaration.generic_end {
        let parameter .= members[formal];
        let next = if actual < arguments.end { caller[actual].argument_end } else { arguments.end };
        if actual < arguments.end && (next <= actual || next > arguments.end) { return DeclaredType {}; }
        let argument = if actual < arguments.end { declared_type_slice(parent, actual, next) }
                       else if contextual && parameter.base_end == parameter.end && formal + 1 < parameter.base_end {
                           // Before inference, the bound supplies the contextual
                           // signature for an argument with no default type.
                           DeclaredType { file: file, syntax: Span { start: formal + 1, end: parameter.base_end },
                                          owner: origin, bindings: binding }
                       }
                       else { DeclaredType { file: file, syntax: Span { start: parameter.base_end, end: parameter.end },
                                             owner: origin, bindings: binding } };
        checker.declared_type_bindings.push(DeclaredTypeBinding { owner: origin, name: parameter.token,
                                                               argument: argument, previous: binding });
        binding = checker.declared_type_bindings.len - 1;
        formal = parameter.end;
        actual = next;
    }
    let shape = declaration_type_shape(members, declaration);
    return DeclaredType { file: file, syntax: shape, owner: origin, bindings: binding,
                          nominal: declaration.class_declaration || declaration.interface_type };
}

// A naked type parameter distributes over its argument. Return 2 if both
// branches contribute, and -1 when the condition is still unresolved.
fn primitive_condition(checker: Checker&, subject: DeclaredType, bound: u8) -> i64 {
    if subject.file < 0 { return -1; }
    if subject.nominal { return 0; }
    let nodes = declared_type_members(checker, subject.file);
    let source = declared_type_source(checker, subject.file);
    var index = subject.syntax.start;
    var result = -1;
    while index < subject.syntax.end {
        let node .= nodes[index];
        if node.end <= index || node.end > subject.syntax.end || node.keyof || node.intersection { return -1; }
        var matches = false;
        if node.kind == TypeSyntaxKind.Name && node.base_end == node.end {
            let types = annotation_member_type(source, node.token);
            if types == TYPE_NEVER { return -1; }
            if types == TYPE_UNKNOWN {
                let name = source[node.token.start..node.token.end];
                if name == "any" { return 2; }
                if name != "object" && name != "unknown" &&
                   !(standard_assignment_object(name) && standard_type(checker.libraries, name)) { return -1; }
            } else { matches = assignable(types, bound, checker.strict_null_checks); }
        } else if node.kind != TypeSyntaxKind.Object && node.kind != TypeSyntaxKind.Function &&
                  node.kind != TypeSyntaxKind.Tuple && nodes[node.end - 1].kind != TypeSyntaxKind.ArraySuffix {
            return -1;
        }
        let branch = if matches { 1 } else { 0 };
        result = if result >= 0 && result != branch { 2 } else { branch };
        index = node.end;
    }
    return result;
}

recursive fn resolve_declared_type(checker: Checker&, input: DeclaredType, depth: i64 = 4) -> DeclaredType {
    var conditions = depth;
    var view = input;
    for step in 20 {
        if view.file < 0 || view.nominal || view.distributed || view.syntax.start >= view.syntax.end { return view; }
        let members = declared_type_members(checker, view.file);
        let source = declared_type_source(checker, view.file);
        let node .= members[view.syntax.start];
        if conditions > 0 && node.kind == TypeSyntaxKind.Name && node.end == view.syntax.start + 1 &&
           node.end < view.syntax.end && members[node.end].kind == TypeSyntaxKind.Conditional {
            let test .= members[node.end];
            if test.end != view.syntax.end || node.keyof { return view; }
            var bound = TYPE_UNKNOWN;
            for index in node.end + 1..test.base_end {
                let part .= members[index];
                if part.kind != TypeSyntaxKind.Name || part.end != index + 1 || part.intersection || part.keyof { return view; }
                let item = primitive_type(source, part.token);
                if item == TYPE_UNKNOWN || item == TYPE_NEVER { return view; }
                bound |= item;
            }
            if bound == TYPE_UNKNOWN { return view; }
            let argument, parameter = declared_generic_argument(checker, view, source[node.token.start..node.token.end]);
            if !parameter || argument.file < 0 { return view; }
            conditions -= 1;
            let subject = resolve_declared_type(checker, argument, conditions);
            let branch = primitive_condition(checker, subject, bound);
            if branch < 0 { return view; }
            if branch == 2 { view.distributed = true; return view; }
            view = if branch == 1 { declared_type_slice(view, test.base_end, test.arguments) }
                   else { declared_type_slice(view, test.arguments, test.end) };
            continue;
        }
        if node.base_end != view.syntax.end || node.keyof { return view; }
        if node.kind == TypeSyntaxKind.Group {
            view.syntax.start += 1;
            continue;
        }
        if node.kind == TypeSyntaxKind.ImportType && view.file == checker.file_id {
            let origin = inline_imported_type(checker, node, view.syntax, true, false).origin;
            if origin < 0 { return view; }
            var first = view.syntax.start + 2;
            while first < view.syntax.end && members[first].kind == TypeSyntaxKind.QueryProperty { first += 1; }
            view = bind_declared_type(checker, view, origin, Span { start: first, end: view.syntax.end });
            continue;
        }
        if node.kind != TypeSyntaxKind.Name && node.kind != TypeSyntaxKind.Generic && node.kind != TypeSyntaxKind.Qualified {
            return view;
        }
        if node.token.kind != TokenKind.Identifier || annotation_member_type(source, node.token) != TYPE_UNKNOWN {
            return view;
        }
        let name = source[node.token.start..node.token.end];
        if node.kind == TypeSyntaxKind.Name {
            let argument, parameter = declared_generic_argument(checker, view, name);
            if parameter { view = argument; continue; }
        }
        if view.file == checker.file_id && checker.local_type_aliases.len > 0 &&
           local_type_alias(checker, name, node.token.start) >= 0 { return view; }
        var arguments = view.syntax.start + 1;
        var qualifier = Span { start: 0, end: 0 };
        var origin = -1;
        if node.kind == TypeSyntaxKind.Qualified {
            let property = members[arguments].token;
            qualifier = Span { start: property.start, end: property.end };
            arguments += 1;
            if arguments < view.syntax.end && members[arguments].kind == TypeSyntaxKind.QueryProperty {
                let nested = members[arguments].token;
                while arguments < view.syntax.end && members[arguments].kind == TypeSyntaxKind.QueryProperty { arguments += 1; }
                if view.file == checker.file_id {
                    let local = local_qualified_member(checker, source, members, node.token, view.syntax.start + 1, arguments, true);
                    if local >= 0 { origin = checker.declaration_base + local; }
                }
                if origin < 0 && arguments == view.syntax.start + 3 {
                    origin = imported_namespace_type(checker, view.file, name, source[property.start..property.end], source[nested.start..nested.end]);
                }
                if origin < 0 { return view; }
            }
        }
        if qualifier.start == qualifier.end { origin = declared_namespace_type(checker, view, name); }
        if origin < 0 { origin = declared_type_origin(checker, view.file, view.syntax.start, name, source[qualifier.start..qualifier.end]); }
        if origin < 0 && node.kind == TypeSyntaxKind.Qualified && view.file == checker.file_id {
            origin = imported_named_type(checker, source, view.syntax, true).origin;
        }
        if origin < 0 { return view; }
        view = bind_declared_type(checker, view, origin, Span { start: arguments, end: view.syntax.end });
        if view.file < 0 || checker.all_declarations[origin].interface_type || checker.all_declarations[origin].class_declaration {
            return view;
        }
    }
    return DeclaredType {};
}

struct DeclaredMember {
    annotation: DeclaredType = DeclaredType {},
    method: i64 = -1,
    field: i64 = -1,
    optional: bool = false,
    present: bool = false,
    ambiguous_parameters: bool = false,
}

fn equivalent_declared_syntax(checker: Checker&, first: DeclaredType, second: DeclaredType) -> bool {
    if first.file != second.file || first.syntax.start >= first.syntax.end || second.syntax.start >= second.syntax.end { return false; }
    let members = declared_type_members(checker, first.file);
    let source = declared_type_source(checker, first.file);
    let a = first.syntax;
    let b = second.syntax;
    return source[members[a.start].token.start..members[a.end - 1].token.end] ==
           source[members[b.start].token.start..members[b.end - 1].token.end];
}

fn matches_overload_key(checker: Checker&, file: i64, first: i64, last: i64, key: i64) -> bool {
    if first < 0 || last != first + 1 { return false; }
    let node .= declared_type_members(checker, file)[first];
    let source = declared_type_source(checker, file);
    let actual = checker.expressions[key].token;
    return node.kind == TypeSyntaxKind.Name && node.token.kind == actual.kind && plain_discriminant_literal(source, node.token) &&
           object_member_name(source, node.token) == object_member_name(declared_type_source(checker, checker.file_id), actual);
}

fn declared_class_member(checker: Checker&, view: DeclaredType, name: const u8[:], arity: i64,
                         static: bool = false, key: i64 = -1) -> DeclaredMember {
    let declaration .= checker.all_declarations[view.owner];
    let parsed .= checker.parsed_files[view.file];
    let source = declared_type_source(checker, view.file);
    var selected = DeclaredMember {};
    var has_overload = false;
    for index in view.owner + 1..view.owner + 1 + declaration.class_member_count {
        let member .= checker.all_declarations[index];
        if member.static_member != static || member.computed_key >= 0 || member.accessor == 's' { continue; }
        if arity < 0 && member.function_declaration && member.accessor == 0 && spells(source, member.name, "constructor") {
            for &parameter in checker.all_parameters[parsed.parameters.start + member.parameter_start..parsed.parameters.start + member.parameter_end] {
                if parameter.property && spells(source, parameter.name, name) {
                    return DeclaredMember { annotation: declared_type_slice(view, parameter.type_start, parameter.type_end),
                                            optional: parameter.optional, present: true };
                }
            }
        }
        if object_member_name(source, member.name) != name { continue; }
        let method = member.function_declaration && member.accessor == 0;
        if method && arity < 0 { return DeclaredMember { present: true }; }
        if key < 0 { selected.present = true; }
        if method {
            if has_overload && !member.overload_signature { break; }
            has_overload = has_overload || member.overload_signature;
            let parameters = checker.all_parameters[parsed.parameters.start + member.parameter_start..parsed.parameters.start + member.parameter_end];
            let first = if parameters.len > 0 && spells(source, parameters[0].name, "this") { 1 } else { 0 };
            if arity < max(0, member.minimum_arguments - first) || (!member.rest_parameter && arity > parameters.len - first) {
                continue;
            }
            if key >= 0 && (first >= parameters.len || parameters[first].rest ||
               !matches_overload_key(checker, view.file, parameters[first].type_start, parameters[first].type_end, key)) {
                continue;
            }
        }
        var annotation = declared_type_slice(view, member.type_start, member.type_end);
        if method {
            // Parameter types still close over the class arguments when the
            // method has no explicit return type.
            annotation.bindings = view.bindings;
            annotation.owner = index;
            annotation.enclosing = view.owner;
        }
        if selected.method >= 0 && !equivalent_declared_syntax(checker, selected.annotation, annotation) {
            return DeclaredMember { present: true };
        }
        selected = DeclaredMember { annotation: annotation, method: if method { index } else { -1 },
                                    field: if !member.function_declaration { index } else { -1 },
                                    optional: !method && member.accessor == 0 && scan_spells(source, member.name.end, "?"),
                                    present: true, ambiguous_parameters: selected.method >= 0 };
        if !method { break; }
    }
    return selected;
}

fn nonnull_declared_type(checker: Checker&, view: DeclaredType) -> DeclaredType {
    return single_declared_constituent(checker, view, TYPE_NULLISH);
}

fn single_declared_constituent(checker: Checker&, view: DeclaredType, exclude: u8) -> DeclaredType {
    if view.file < 0 || view.nominal || view.syntax.start >= view.syntax.end { return view; }
    let nodes = declared_type_members(checker, view.file);
    if nodes[view.syntax.start].end >= view.syntax.end { return view; }
    let source = declared_type_source(checker, view.file);
    var result = DeclaredType {};
    var index = view.syntax.start;
    while index < view.syntax.end {
        let node .= nodes[index];
        if node.intersection { return view; }
        let types = if node.kind == TypeSyntaxKind.Name && node.end == index + 1 && !node.keyof {
            annotation_member_type(source, node.token)
        } else { TYPE_UNKNOWN };
        if types == TYPE_UNKNOWN || (types & ~exclude) != 0 {
            if result.file >= 0 { return view; }
            result = declared_type_slice(view, index, node.end);
        }
        index = node.end;
    }
    return result;
}

// Follow the instance side of a constructor returned from a generic
// factory. Preserve bindings from the outer call through a curried call.
fn declared_factory_instance(checker: Checker&, view: DeclaredType) -> DeclaredType {
    let empty = DeclaredType {};
    let declaration .= checker.all_declarations[view.owner];
    if declaration.initializer < 0 { return empty; }
    let parsed .= checker.parsed_files[view.file];
    let expressions = checker.all_expressions[parsed.expressions.start..parsed.expressions.end];
    let outer .= expressions[ungroup(expressions, declaration.initializer)];
    if outer.kind != ExpressionKind.Call || outer.construct { return empty; }
    let curried = outer.type_arguments == 0;
    let call = if curried { expressions[ungroup(expressions, outer.left)] } else { outer };
    if call.kind != ExpressionKind.Call || call.construct || call.type_arguments == 0 { return empty; }
    let source = declared_type_source(checker, view.file);
    let factory .= expressions[ungroup(expressions, call.left)];
    var origin = -1;
    if factory.kind == ExpressionKind.Leaf {
        origin = scan_declared_origin(checker, view.file, source[factory.token.start..factory.token.end], "", false);
    } else if factory.kind == ExpressionKind.Property && !factory.optional {
        let parent .= expressions[ungroup(expressions, factory.left)];
        if parent.kind == ExpressionKind.Leaf {
            origin = scan_declared_origin(checker, view.file, source[parent.token.start..parent.token.end],
                                          source[factory.token.start..factory.token.end], false);
        }
    }
    let file = declaration_source_index(checker, origin);
    if file < 0 { return empty; }
    let definition .= checker.all_declarations[origin];
    let arguments = Span { start: call.type_start, end: call.type_end };
    var result = DeclaredType { file: file, syntax: Span { start: definition.type_start, end: definition.type_end }, owner: origin };
    if definition.function_declaration {
        if definition.generic_count != call.type_arguments || definition.overload_signature { return empty; }
        result = bind_declared_type(checker, view, origin, arguments);
    } else {
        let signature, _ = select_declared_signature(checker, result, DeclaredCallSite {
            arity: call.alternate, type_arguments: call.type_arguments,
        }, 8);
        if signature.file < 0 { return empty; }
        let bound = instantiate_declared_signature(checker, signature, view, arguments);
        if bound.file < 0 { return empty; }
        let output = declared_signature_annotation(checker, bound).returns;
        result = declared_type_slice(bound, output.start, output.end);
    }
    if curried {
        let inner, signature = declared_callable_type(checker, result, outer.alternate);
        if inner.file < 0 { return empty; }
        result = declared_type_slice(inner, signature.returns.start, signature.returns.end);
    }
    if result.file < 0 { return empty; }
    let parts = declared_type_members(checker, result.file);
    let first = parts[result.syntax.start].end;
    if first < result.syntax.end {
        if !parts[first].intersection { return empty; }
        result = declared_type_slice(result, result.syntax.start, first);
    }
    let constructor = resolve_declared_type(checker, result);
    if constructor.file < 0 || constructor.syntax.start >= constructor.syntax.end { return empty; }
    let nodes = declared_type_members(checker, constructor.file);
    let text = declared_type_source(checker, constructor.file);
    var at = constructor.syntax.start;
    if !constructor.nominal && nodes[at].kind == TypeSyntaxKind.Object { at += 1; }
    var instance = empty;
    while at < constructor.syntax.end {
        let member .= nodes[at];
        if member.end <= at || member.end > constructor.syntax.end { return empty; }
        if member.kind == TypeSyntaxKind.Function && spells(text, member.token, "new") {
            if instance.file >= 0 { return empty; }
            let signature = declared_type_slice(constructor, at, member.end);
            let output = declared_signature_annotation(checker, signature).returns;
            instance = declared_type_slice(signature, output.start, output.end);
        }
        at = member.end;
    }
    return instance;
}

// Resolve a chain of literal indexes in the declaration's own file. Keep
// the generic bindings on the receiver while following each selected field.
recursive fn declared_index_target(checker: Checker&, view: DeclaredType, remaining: i64) -> DeclaredType {
    let nodes = declared_type_members(checker, view.file);
    let source = declared_type_source(checker, view.file);
    let root .= nodes[view.syntax.start];
    if view.nominal || root.keyof || root.end != view.syntax.end || root.base_end <= view.syntax.start ||
       root.base_end >= view.syntax.end { return DeclaredType {}; }
    var target = declared_type_slice(view, view.syntax.start, root.base_end);
    var suffix = root.base_end;
    var depth = remaining;
    if depth > 1 && suffix + 2 <= view.syntax.end && nodes[suffix].kind == TypeSyntaxKind.IndexSuffix &&
       nodes[suffix].end == suffix + 2 && nodes[suffix + 1].token.kind == TokenKind.Number {
        let argument = declared_wrapper_argument(checker, target, "Parameters");
        if argument.file < 0 { return DeclaredType {}; }
        let part .= nodes[argument.syntax.start];
        let callable = if part.base_end < argument.syntax.end {
            declared_index_target(checker, argument, depth - 1)
        } else { argument };
        let signature, annotation = declared_callable_type(checker, callable);
        if signature.file < 0 { return DeclaredType {}; }
        let params = declared_type_members(checker, signature.file);
        let text = declared_type_source(checker, signature.file);
        var position = tuple_index_position(source, nodes[suffix + 1].token);
        var at = annotation.parameters.start;
        target = DeclaredType {};
        while at < annotation.parameters.end {
            let parameter .= params[at];
            if parameter.rest { break; }
            if !spells(text, parameter.token, "this") {
                if position == 0 {
                    target = declared_type_slice(signature, at + 1, parameter.end);
                    break;
                }
                position -= 1;
            }
            at = parameter.end;
        }
        if target.file < 0 { return target; }
        suffix += 2;
        depth -= 1;
    }
    while suffix < view.syntax.end {
        if depth <= 1 || suffix + 2 > view.syntax.end || nodes[suffix].kind != TypeSyntaxKind.IndexSuffix ||
           nodes[suffix].end != suffix + 2 || nodes[suffix + 1].token.kind != TokenKind.String { return DeclaredType {}; }
        depth -= 1;
        let key = object_member_name(source, nodes[suffix + 1].token);
        var field = declared_member(checker, target, key, -1, depth);
        if !field.present {
            let receiver = resolve_declared_type(checker, target);
            if receiver.nominal && checker.all_declarations[receiver.owner].class_declaration {
                let instance = declared_factory_instance(checker, receiver);
                field = declared_member(checker, instance, key, -1, depth - 1);
            }
        }
        if field.optional || field.annotation.file < 0 { return DeclaredType {}; }
        target = field.annotation;
        suffix += 2;
    }
    return target;
}

fn combine_declared_types(checker: Checker&, left: DeclaredType, right: DeclaredType) -> DeclaredType {
    if left.file < 0 || right.file < 0 { return DeclaredType {}; }
    let a = declared_primitive_type(checker, left);
    let b = declared_primitive_type(checker, right);
    if a != TYPE_UNKNOWN && b != TYPE_UNKNOWN {
        return DeclaredType { file: left.file, combined: union_types(a, b) };
    }
    let x = declared_primitive_type(checker, declared_array_annotation(checker, left));
    let y = declared_primitive_type(checker, declared_array_annotation(checker, right));
    if x == TYPE_UNKNOWN || y == TYPE_UNKNOWN { return DeclaredType {}; }
    return DeclaredType { file: left.file, combined: union_types(x, y), array: true };
}

recursive fn declared_member(checker: Checker&, input: DeclaredType, name: const u8[:], arity: i64,
                             remaining: i64, key: i64 = -1) -> DeclaredMember {
    if remaining <= 0 { return DeclaredMember {}; }
    var view = resolve_declared_type(checker, input);
    if view.distributed && arity < 0 {
        let test .= declared_type_members(checker, view.file)[view.syntax.start + 1];
        let yes = declared_type_slice(view, test.base_end, test.arguments);
        let no = declared_type_slice(view, test.arguments, test.end);
        let a = declared_member(checker, yes, name, arity, remaining - 1, key);
        if !a.present { return DeclaredMember {}; }
        let b = declared_member(checker, no, name, arity, remaining - 1, key);
        if !b.present { return DeclaredMember {}; }
        return DeclaredMember { annotation: combine_declared_types(checker, a.annotation, b.annotation),
                                optional: a.optional || b.optional, present: true };
    }
    let nonnull = nonnull_declared_type(checker, view);
    if nonnull.file != view.file || nonnull.syntax.start != view.syntax.start || nonnull.syntax.end != view.syntax.end {
        view = resolve_declared_type(checker, nonnull);
    }
    if view.file < 0 { return DeclaredMember {}; }
    if view.inferred_literal >= 0 && view.file == checker.file_id && view.syntax.start + 5 == view.syntax.end {
        let text = declared_type_source(checker, view.file);
        if object_member_name(text, checker.type_members[view.syntax.start + 1].token) != name { return DeclaredMember {}; }
        let literal = scan(text, view.inferred_literal);
        let value = DeclaredType { file: view.file, combined: literal_type(text, literal), inferred_literal: view.inferred_literal };
        return DeclaredMember { annotation: value, present: true };
    }
    if view.mapped_key >= 0 && view.file == checker.file_id && view.syntax.start + 3 == view.syntax.end {
        let field = checker.type_members[view.syntax.start + 1].token;
        if object_member_name(declared_type_source(checker, view.file), field) != name { return DeclaredMember {}; }
        let value = DeclaredType { file: view.file, combined: TYPE_STRING, mapped_key: view.mapped_key };
        return DeclaredMember { annotation: value, present: true };
    }
    if view.nominal && checker.all_declarations[view.owner].class_declaration {
        let member = declared_class_member(checker, view, name, arity, false, key);
        if member.present { return member; }
        let constructor = get(checker.class_constructor_results, view.owner);
        if constructor != null {
            let signature = declared_type_slice(view, constructor.signature, constructor.returned.end);
            let base = checker.all_declarations[view.owner].initializer;
            let heritage .= checker.all_expressions[checker.parsed_files[view.file].expressions.start + base];
            let arguments = Span { start: heritage.type_start, end: heritage.type_end };
            let instance = instantiate_declared_signature(checker, signature, view, arguments);
            let returned = declared_type_slice(instance, constructor.returned.start, constructor.returned.end);
            let inherited = declared_member(checker, returned, name, arity, remaining - 1, key);
            if inherited.present { return inherited; }
        }
        let heritage = get(checker.class_heritage, view.owner);
        if heritage == null || heritage.base < 0 { return member; }
        // The extends arguments live in the derived class's file and can
        // reference parameters already bound by a more derived class.
        var arguments = Span { start: 0, end: 0 };
        let init = checker.all_declarations[view.owner].initializer;
        if init >= 0 && checker.all_declarations[heritage.base].generic_count > 0 {
            let target .= checker.all_expressions[checker.parsed_files[view.file].expressions.start + init];
            arguments = Span { start: target.type_start, end: target.type_end };
        }
        let base = bind_declared_type(checker, view, heritage.base, arguments);
        return declared_member(checker, base, name, arity, remaining - 1, key);
    }
    if view.syntax.start >= view.syntax.end { return DeclaredMember {}; }
    let nodes = declared_type_members(checker, view.file);
    let source = declared_type_source(checker, view.file);
    let root .= nodes[view.syntax.start];
    if !view.nominal && root.base_end == view.syntax.end &&
       (root.kind == TypeSyntaxKind.Name || root.kind == TypeSyntaxKind.Generic) {
        let info = get(checker.ambient_name_types, checker.parsed_files[view.file].members.start + view.syntax.start);
        if info != null && info.definition >= 0 { return ambient_record_property(checker, view, info.definition, name); }
    }
    if !view.nominal && root.kind == TypeSyntaxKind.Generic && spells(source, root.token, "Readonly") {
        let operand = declared_wrapper_argument(checker, view, "Readonly");
        if operand.file >= 0 { return declared_member(checker, operand, name, arity, remaining - 1, key); }
    }
    if !view.nominal && root.kind == TypeSyntaxKind.Generic && root.base_end == view.syntax.end &&
       spells(source, root.token, "InstanceType") {
        return ambient_instance_property(checker, view, name);
    }
    if !view.nominal && !root.keyof && root.end == view.syntax.end &&
       root.base_end > view.syntax.start && root.base_end + 2 <= view.syntax.end &&
       nodes[root.base_end].kind == TypeSyntaxKind.IndexSuffix {
        let target = declared_index_target(checker, view, remaining);
        return declared_member(checker, target, name, arity, remaining - 1, key);
    }
    if !view.nominal && root.end < view.syntax.end && nodes[root.end].intersection {
        var next = root.end;
        while next < view.syntax.end {
            if !nodes[next].intersection { return DeclaredMember {}; }
            next = nodes[next].end;
        }
        var selected = DeclaredMember {};
        var at = view.syntax.start;
        while at < view.syntax.end {
            let end = nodes[at].end;
            let piece = declared_member(checker, declared_type_slice(view, at, end), name, arity, remaining - 1, key);
            if piece.present {
                if selected.present { return DeclaredMember { present: true }; }
                selected = piece;
            }
            at = end;
        }
        return selected;
    }
    let interface = view.nominal && checker.all_declarations[view.owner].interface_type;
    let object = root.kind == TypeSyntaxKind.Object && root.base_end == view.syntax.end;
    if !interface && !object { return DeclaredMember {}; }
    var index = view.syntax.start + (if object { 1 } else { 0 });
    var selected = DeclaredMember {};
    while index < view.syntax.end {
        let field .= nodes[index];
        if field.kind == TypeSyntaxKind.ObjectProperty && field.object_accessor != 's' &&
           object_member_name(source, field.token) == name {
            var annotation = declared_type_slice(view, index + 1, field.end);
            if key >= 0 {
                let signature, _ = declared_call_signature(checker, annotation, 12, arity, key);
                if signature.file < 0 { index = field.end; continue; }
                annotation = signature;
            }
            if selected.present { return DeclaredMember { present: true }; }
            selected = DeclaredMember { annotation: annotation,
                                        optional: field.optional, present: true };
        }
        index = field.end;
    }
    if selected.present { return selected; }
    if interface {
        var base = view.syntax.start;
        while base < view.syntax.end && (nodes[base].kind == TypeSyntaxKind.Name ||
                 nodes[base].kind == TypeSyntaxKind.Generic || nodes[base].kind == TypeSyntaxKind.Qualified) {
            let inherited = declared_member(checker, declared_type_slice(view, base, nodes[base].end), name, arity, remaining - 1, key);
            if inherited.present { return inherited; }
            base = nodes[base].end;
        }
    }
    return DeclaredMember {};
}

// An arrow shares no properties with this weak object type.
fn declared_weak_object(checker: Checker&, owner: i64, syntax: Span) -> bool {
    let declared = resolve_declared_type(checker, DeclaredType {
        file: checker.file_id, syntax: syntax, owner: checker.declaration_base + owner,
    });
    let view = nonnull_declared_type(checker, declared);
    if view.file < 0 || view.syntax.start >= view.syntax.end { return false; }
    let nodes = declared_type_members(checker, view.file);
    let source = declared_type_source(checker, view.file);
    let root .= nodes[view.syntax.start];
    let interface = view.nominal && checker.all_declarations[view.owner].interface_type;
    if !interface && (root.kind != TypeSyntaxKind.Object || root.base_end != view.syntax.end || root.end != view.syntax.end) {
        return false;
    }
    var index = view.syntax.start + (if interface { 0 } else { 1 });
    if index >= view.syntax.end { return false; }
    while index < view.syntax.end {
        let item .= nodes[index];
        if item.kind != TypeSyntaxKind.ObjectProperty || !item.optional { return false; }
        let name = object_member_name(source, item.token);
        if object_prototype_property(name) || function_object_property(name) { return false; }
        index = item.end;
    }
    return true;
}

fn declared_signature_fits(checker: Checker&, view: DeclaredType, arity: i64, key: i64 = -1) -> bool {
    if arity < 0 { return true; }
    let nodes = declared_type_members(checker, view.file);
    let source = declared_type_source(checker, view.file);
    let head .= nodes[view.syntax.start];
    var index = view.syntax.start + 1;
    // A generic signature can compete even when the call has no explicit type arguments.
    for parameter in head.arguments { index = nodes[index].end; }
    var count = 0;
    var minimum = 0;
    while index < view.syntax.end && nodes[index].kind == TypeSyntaxKind.SignatureParameter {
        let parameter .= nodes[index];
        if !spells(source, parameter.token, "this") {
            if key >= 0 && count == 0 && (parameter.rest ||
               !matches_overload_key(checker, view.file, index + 1, parameter.end, key)) { return false; }
            if parameter.rest { return minimum <= arity; }
            count += 1;
            if !parameter.optional { minimum = count; }
        }
        index = parameter.end;
    }
    return minimum <= arity && arity <= count;
}

// Unsupported or competing call signatures cannot provide parameter context.
recursive fn declared_call_signature(checker: Checker&, input: DeclaredType, remaining: i64, arity: i64,
                                     key: i64 = -1) -> DeclaredType, bool {
    if remaining == 0 { return DeclaredType {}, true; }
    let view = resolve_declared_type(checker, input);
    if view.file < 0 || view.syntax.start >= view.syntax.end { return DeclaredType {}, false; }
    let nodes = declared_type_members(checker, view.file);
    let source = declared_type_source(checker, view.file);
    let syntax .= nodes[view.syntax.start];
    let interface = view.nominal && checker.all_declarations[view.owner].interface_type;
    if !interface {
        if syntax.base_end != view.syntax.end || syntax.end != view.syntax.end || syntax.keyof || syntax.intersection {
            return DeclaredType {}, true;
        }
        if syntax.kind == TypeSyntaxKind.Function || syntax.kind == TypeSyntaxKind.GenericFunction {
            return if !spells(source, syntax.token, "new") && declared_signature_fits(checker, view, arity, key) { view } else { DeclaredType {} }, false;
        }
        if syntax.kind != TypeSyntaxKind.Object { return DeclaredType {}, true; }
    }
    var selected = DeclaredType {};
    var index = view.syntax.start + (if interface { 0 } else { 1 });
    while index < view.syntax.end {
        let node .= nodes[index];
        let field = declared_type_slice(view, index, node.end);
        let inherited = interface && (node.kind == TypeSyntaxKind.Name || node.kind == TypeSyntaxKind.Generic ||
                                      node.kind == TypeSyntaxKind.Qualified);
        var signature = DeclaredType {};
        if inherited {
            let base, ambiguous = declared_call_signature(checker, field, remaining - 1, arity, key);
            if ambiguous { return DeclaredType {}, true; }
            signature = base;
        } else if (node.kind == TypeSyntaxKind.Function || node.kind == TypeSyntaxKind.GenericFunction) &&
                  !spells(source, node.token, "new") && declared_signature_fits(checker, field, arity, key) {
            signature = field;
        }
        if selected.file >= 0 && signature.file >= 0 &&
           (!checker.no_implicit_any || selected.bindings != signature.bindings ||
            !equivalent_declared_syntax(checker, selected, signature)) {
            return DeclaredType {}, true;
        }
        if signature.file >= 0 { selected = signature; }
        index = node.end;
    }
    return selected, false;
}

// An overloaded function value can have a predicate on only one arity.
// The selected signature owns its type syntax, including imported annotations.
fn declared_call_predicate(checker: Checker&, origin: i64, arity: i64) -> PublishedPredicate {
    let empty = PublishedPredicate {};
    if origin < 0 || origin >= checker.all_declarations.len { return empty; }
    let declaration .= checker.all_declarations[origin];
    if declaration.function_declaration || declaration.class_declaration ||
       declaration.type_start >= declaration.type_end { return empty; }
    let file = declaration_source_index(checker, origin);
    if file < 0 { return empty; }
    let input = DeclaredType { file: file, owner: origin,
        syntax: Span { start: declaration.type_start, end: declaration.type_end } };
    let view, signature = declared_callable_type(checker, input, arity);
    let start = signature.returns.start;
    if view.file < 0 || start + 1 >= signature.returns.end { return empty; }
    let nodes = declared_type_members(checker, view.file);
    let marker .= nodes[start];
    if marker.kind != TypeSyntaxKind.Predicate || marker.assertion_predicate || marker.arguments <= 0 ||
       marker.end != signature.returns.end { return empty; }
    let asserted .= nodes[start + 1];
    if asserted.keyof || asserted.end != marker.end || asserted.base_end != marker.end { return empty; }
    let text = declared_type_source(checker, view.file);
    if asserted.kind == TypeSyntaxKind.Mapped || asserted.kind == TypeSyntaxKind.Object {
        var result = PublishedPredicate { parameter: marker.arguments - 1, nonnull: true, structural: true };
        // For { [K in P]: unknown }, bind P to the corresponding argument at the call site.
        if asserted.kind == TypeSyntaxKind.Mapped && asserted.end == start + 5 &&
           nodes[start + 2].kind == TypeSyntaxKind.MappedKey && nodes[start + 3].kind == TypeSyntaxKind.Name &&
           nodes[start + 4].kind == TypeSyntaxKind.Name && spells(text, nodes[start + 4].token, "unknown") {
            let key = nodes[start + 3].token;
            let name = text[key.start..key.end];
            var generic = signature.generics.start;
            while generic < signature.generics.end && !spells(text, nodes[generic].token, name) { generic = nodes[generic].end; }
            if generic == signature.generics.end { return result; }
            var field = signature.parameters.start;
            var position: i32 = 0;
            while field < signature.parameters.end {
                if nodes[field].end == field + 2 && nodes[field + 1].kind == TypeSyntaxKind.Name &&
                   spells(text, nodes[field + 1].token, name) { result.key_parameter = position; }
                field = nodes[field].end;
                position += 1;
            }
        }
        return result;
    }
    let origin = predicate_interface_origin(checker, declared_type_slice(view, start + 1, marker.end));
    if origin >= 0 { return PublishedPredicate { parameter: marker.arguments - 1, interface_origin: origin }; }
    if asserted.kind != TypeSyntaxKind.Name { return empty; }
    let types = primitive_type(text, asserted.token);
    if types == TYPE_UNKNOWN || types == TYPE_NEVER { return empty; }
    return PublishedPredicate { parameter: marker.arguments - 1, typed_guard: true, types: types, exact: true };
}

fn declared_callable_type(checker: Checker&, input: DeclaredType, arity: i64 = -1) -> DeclaredType, CallableAnnotation {
    let view, _ = declared_call_signature(checker, input, 12, arity);
    return view, declared_signature_annotation(checker, view);
}

fn declared_signature_annotation(checker: Checker&, view: DeclaredType) -> CallableAnnotation {
    if view.file < 0 { return CallableAnnotation {}; }
    let nodes = declared_type_members(checker, view.file);
    let syntax .= nodes[view.syntax.start];
    let generic = view.syntax.start + 1;
    var first = generic;
    for parameter in syntax.arguments { first = nodes[first].end; }
    var returned = first;
    while returned < view.syntax.end && nodes[returned].kind == TypeSyntaxKind.SignatureParameter { returned = nodes[returned].end; }
    return CallableAnnotation { parameters: Span { start: first, end: returned },
        generics: Span { start: generic, end: first }, returns: Span { start: returned, end: view.syntax.end }, generic_count: syntax.arguments };
}

fn instantiate_declared_signature(checker: Checker&, input: DeclaredType, caller: DeclaredType,
                                  arguments: Span) -> DeclaredType {
    var view = input;
    let members = declared_type_members(checker, view.file);
    let count = members[view.syntax.start].arguments;
    if count == 0 { return view; }
    let types = declared_type_members(checker, caller.file);
    view.signature = view.syntax.start;
    var formal = view.signature + 1;
    var actual = arguments.start;
    for _ in count {
        let parameter .= members[formal];
        let constraint = formal + 1;
        var argument = declared_type_slice(view, constraint, parameter.base_end);
        if parameter.base_end < parameter.end {
            argument = declared_type_slice(view, parameter.base_end, parameter.end);
        }
        if actual < arguments.end {
            let next = types[actual].argument_end;
            if next <= actual || next > arguments.end { return DeclaredType {}; }
            argument = declared_type_slice(caller, actual, next);
            actual = next;
        }
        checker.declared_type_bindings.push(DeclaredTypeBinding {
            owner: -2 - checker.parsed_files[view.file].members.start - formal,
            name: parameter.token, argument: argument, previous: view.bindings,
        });
        view.bindings = checker.declared_type_bindings.len - 1;
        formal = parameter.end;
    }
    return view;
}

struct DeclaredCallSite {
    arity: i64,
    type_arguments: i64,
    first_type: u8 = TYPE_UNKNOWN,
    template: bool = false,
}

fn declared_template_strings(checker: Checker&, input: DeclaredType) -> bool {
    let view = resolve_declared_type(checker, input);
    if view.file < 0 || view.nominal || view.syntax.end != view.syntax.start + 1 { return false; }
    let node .= declared_type_members(checker, view.file)[view.syntax.start];
    let source = declared_type_source(checker, view.file);
    return node.kind == TypeSyntaxKind.Name && !node.keyof && spells(source, node.token, "TemplateStringsArray") &&
           standard_type(checker.libraries, "TemplateStringsArray") && !global_binding(checker, "TemplateStringsArray").has_type;
}

fn declared_call_rank(checker: Checker&, signature: DeclaredType, call: DeclaredCallSite) -> i64 {
    let nodes = declared_type_members(checker, signature.file);
    let text = declared_type_source(checker, signature.file);
    let head .= nodes[signature.syntax.start];
    if (head.kind != TypeSyntaxKind.Function && head.kind != TypeSyntaxKind.GenericFunction) ||
       spells(text, head.token, "new") || call.type_arguments > head.arguments ||
       !declared_signature_fits(checker, signature, call.arity) { return 0; }
    if !call.template && call.first_type == TYPE_UNKNOWN { return 2; }
    let annotation = declared_signature_annotation(checker, signature);
    var at = annotation.parameters.start;
    if at < annotation.parameters.end && spells(text, nodes[at].token, "this") { at = nodes[at].end; }
    if at >= annotation.parameters.end { return 0; }
    let parameter .= nodes[at];
    let input = declared_type_slice(signature, at + 1, parameter.end);
    if call.template {
        return if !parameter.rest && declared_template_strings(checker, input) { 2 } else { 0 };
    }
    var view = input;
    let formal .= nodes[at + 1];
    if formal.kind == TypeSyntaxKind.Name && formal.end == parameter.end {
        var generic = annotation.generics.start;
        while generic < annotation.generics.end {
            if spells(text, nodes[generic].token, text[formal.token.start..formal.token.end]) {
                view = declared_type_slice(signature, generic + 1, nodes[generic].base_end);
                break;
            }
            generic = nodes[generic].end;
        }
    }
    view = resolve_declared_type(checker, view);
    if view.file < 0 { return 1; }
    if view.nominal { return 0; }
    let node .= declared_type_members(checker, view.file)[view.syntax.start];
    if node.keyof { return if (call.first_type & (TYPE_STRING | TYPE_NUMBER)) != 0 { 2 } else { 0 }; }
    let primitive = declared_primitive_type(checker, view);
    return if primitive == TYPE_UNKNOWN { 1 } else if assignable(call.first_type, primitive) { 2 } else { 0 };
}

recursive fn select_declared_signature(checker: Checker&, input: DeclaredType, call: DeclaredCallSite,
                                       remaining: i64) -> DeclaredType, i64 {
    if remaining == 0 { return DeclaredType {}, 0; }
    let view = resolve_declared_type(checker, input);
    if view.file < 0 || view.syntax.start >= view.syntax.end { return DeclaredType {}, 0; }
    let nodes = declared_type_members(checker, view.file);
    let head .= nodes[view.syntax.start];
    let interface = view.nominal && checker.all_declarations[view.owner].interface_type;
    let object = !view.nominal && head.kind == TypeSyntaxKind.Object && head.end == view.syntax.end;
    if !interface && !object {
        if view.nominal || head.end != view.syntax.end { return DeclaredType {}, 0; }
        let rank = declared_call_rank(checker, view, call);
        return if rank > 0 { view } else { DeclaredType {} }, rank;
    }
    var fallback = DeclaredType {};
    var at = view.syntax.start + (if object { 1 } else { 0 });
    while at < view.syntax.end {
        let node .= nodes[at];
        let member = declared_type_slice(view, at, node.end);
        let inherited = interface && (node.kind == TypeSyntaxKind.Name || node.kind == TypeSyntaxKind.Generic ||
                                      node.kind == TypeSyntaxKind.Qualified);
        var selected = member;
        var rank = 0;
        if inherited { selected, rank = select_declared_signature(checker, member, call, remaining - 1); }
        else { rank = declared_call_rank(checker, member, call); }
        if rank == 2 { return selected, rank; }
        if rank == 1 && fallback.file < 0 { fallback = selected; }
        at = node.end;
    }
    return fallback, if fallback.file >= 0 { 1 } else { 0 };
}

fn declared_wrapper_argument(checker: Checker&, view: DeclaredType, wrapper: const u8[:]) -> DeclaredType {
    if view.file < 0 || view.syntax.start >= view.syntax.end { return DeclaredType {}; }
    let nodes = declared_type_members(checker, view.file);
    let source = declared_type_source(checker, view.file);
    let node .= nodes[view.syntax.start];
    if node.kind != TypeSyntaxKind.Generic || node.arguments != 1 || node.base_end != view.syntax.end ||
       !spells(source, node.token, wrapper) || declared_namespace_type(checker, view, wrapper) >= 0 ||
       declared_type_origin(checker, view.file, view.syntax.start, wrapper) >= 0 ||
       (view.file == checker.file_id && local_type_alias(checker, wrapper, node.token.start) >= 0) {
        return DeclaredType {};
    }
    return declared_type_slice(view, view.syntax.start + 1, view.syntax.end);
}

fn imported_declared_value(checker: Checker&, source: const u8[:], owner: i64, expression: i64, called: bool,
                           call: i64 = -1) -> DeclaredType {
    let imported .= imported_value_member(checker, source, checker.declarations, checker.expressions, owner, expression);
    if !imported.has_value { return DeclaredType {}; }
    if call >= 0 && imported.ambient_overloads.start >= 0 {
        let selected = matching_ambient_overload(checker, source, checker.expressions, checker.expressions[call], imported.ambient_overloads);
        if selected >= 0 {
            let signature .= checker.call_overloads[selected];
            if signature.ambient_factory >= 0 && signature.generic_count == 0 {
                let origin = signature.ambient_members.start + signature.ambient_factory;
                let node .= checker.all_type_members[origin];
                if contains(checker.ambient_name_types, signature.ambient_members.start + node.base_end + 1) {
                    return DeclaredType { file: declaration_source_index(checker, origin, true),
                                          syntax: Span { start: node.base_end, end: node.end } };
                }
            }
        }
    }
    var origin = imported.value_origin;
    if called && imported.call_declaration >= 0 {
        let range = get(checker.call_overload_ranges, origin);
        if range == null || range.end != range.start + 1 { return DeclaredType {}; }
        origin = imported.call_declaration;
    }
    let file = declaration_source_index(checker, origin);
    if file < 0 { return DeclaredType {}; }
    let declaration .= checker.all_declarations[origin];
    if !called && !declaration.function_declaration && declaration.type_start == declaration.type_end {
        let factory = get(checker.factory_result_types, -1 - origin);
        if factory != null { return factory; }
    }
    if declaration.function_declaration != called || declaration.class_declaration || declaration.generator ||
       declaration.generic_count > 0 || declaration.type_start >= declaration.type_end { return DeclaredType {}; }
    return DeclaredType { file: file, syntax: Span { start: declaration.type_start, end: declaration.type_end },
                          owner: origin };
}

fn declared_callback_type(checker: Checker&, formal: i64) -> DeclaredType {
    let expressions = checker.expressions;
    if formal < 0 || expressions[formal].left != expressions[formal].alternate ||
       contains(checker.guard_binding_writes, expressions[formal].token.start) { return DeclaredType {}; }
    if checker.declared_callback_parameters.count > 0 {
        let slot = callback_parameter_slot(checker, expressions, formal);
        let imported = get(checker.declared_callback_parameters, slot);
        if imported != null { return checker.declared_types[imported]; }
    }
    for &scope in checker.arrow_scopes {
        let context .= scope.array_context;
        let first = scope.first_parameter;
        if context.declared_element < 0 || first < 0 { continue; }
        let second = expressions[first].right;
        if (formal == first && context.parameters != 4) ||
           (formal == second && (context.parameters == 4 || context.compare_elements)) {
            return checker.declared_types[context.declared_element];
        }
    }
    return DeclaredType {};
}

recursive fn constructor_returns_parameter(checker: Checker&, input: DeclaredType, parameter_owner: i64,
                                           remaining: i64) -> bool {
    if remaining <= 0 { return false; }
    let view = resolve_declared_type(checker, input);
    if view.file < 0 || view.syntax.start >= view.syntax.end { return false; }
    let nodes = declared_type_members(checker, view.file);
    let head .= nodes[view.syntax.start];
    if !view.nominal && head.end < view.syntax.end {
        var at = view.syntax.start;
        var matched = false;
        while at < view.syntax.end {
            let item .= nodes[at];
            if item.intersection || item.end <= at { return false; }
            if constructor_returns_parameter(checker, declared_type_slice(view, at, item.end), parameter_owner, remaining - 1) {
                matched = true;
            }
            at = item.end;
        }
        return matched;
    }
    let interface = view.nominal && checker.all_declarations[view.owner].interface_type;
    if interface || (!view.nominal && head.kind == TypeSyntaxKind.Object && head.base_end == view.syntax.end && !head.keyof) {
        var at = view.syntax.start + (if interface { 0 } else { 1 });
        var matched = false;
        while at < view.syntax.end {
            let item .= nodes[at];
            if item.end <= at { return false; }
            if (item.kind == TypeSyntaxKind.Function || item.kind == TypeSyntaxKind.GenericFunction) &&
               spells(declared_type_source(checker, view.file), item.token, "new") {
                if !constructor_returns_parameter(checker, declared_type_slice(view, at, item.end), parameter_owner, remaining - 1) {
                    return false;
                }
                matched = true;
            }
            at = item.end;
        }
        return matched;
    }
    if view.nominal || head.kind != TypeSyntaxKind.Function || head.base_end != view.syntax.end || head.keyof ||
       !spells(declared_type_source(checker, view.file), head.token, "new") { return false; }
    let signature = declared_signature_annotation(checker, view);
    let result = resolve_declared_type(checker, declared_type_slice(view, signature.returns.start, signature.returns.end));
    return result.nominal && result.owner == parameter_owner;
}

fn infer_constructor_argument(checker: Checker&, source: const u8[:], expressions: const Expression[:],
                              owner: i64, call: const Expression&, returned: DeclaredType) -> DeclaredType {
    if call.right < 0 { return returned; }
    let origin = class_value_origin(checker, source, expressions, owner, expressions[call.right].left);
    if origin < 0 || origin >= checker.all_declarations.len { return returned; }
    let class .= checker.all_declarations[origin];
    if !class.class_declaration || class.generic_count != 0 { return returned; }
    let method .= checker.all_declarations[returned.owner];
    let parsed .= checker.parsed_files[returned.file];
    let text = declared_type_source(checker, returned.file);
    let parameters = checker.all_parameters[parsed.parameters.start..parsed.parameters.end];
    let first = runtime_parameters(text, parameters, method);
    if first >= method.parameter_end || parameters[first].rest { return returned; }
    let nodes = declared_type_members(checker, returned.file);
    let generic = nodes[method.generic_start].token;
    let name = text[generic.start..generic.end];
    for &other in parameters[first + 1..method.parameter_end] {
        for &item in nodes[other.type_start..other.type_end] {
            if item.kind == TypeSyntaxKind.Name && spells(text, item.token, name) { return returned; }
        }
    }
    let binding = checker.declared_type_bindings.len;
    // Follow aliases with a distinct type identity for this parameter. The
    // constructor's result must resolve to that identity before it is bound.
    let marker = DeclaredType { file: returned.file, owner: returned.owner, nominal: true };
    checker.declared_type_bindings.push(DeclaredTypeBinding {
        owner: returned.owner, name: generic, argument: marker, previous: returned.bindings,
    });
    var result = returned;
    result.bindings = binding;
    let formal .= parameters[first];
    let matches = constructor_returns_parameter(checker, declared_type_slice(result, formal.type_start, formal.type_end),
                                                returned.owner, 12);
    if !matches { return returned; }
    let argument = bind_declared_type(checker, DeclaredType { file: checker.file_id }, origin, Span { start: 0, end: 0 });
    checker.declared_type_bindings[binding].argument = argument;
    return result;
}

// Compare the declarations behind Box<T> and ns.Box<Value> before using
// their argument positions. Different imports can spell the same name.
fn declared_generic_reference(checker: Checker&, view: DeclaredType) -> i64, i64 {
    let at = view.syntax.start;
    if view.file < 0 || view.nominal || at >= view.syntax.end { return -1, -1; }
    let nodes = declared_type_members(checker, view.file);
    let head .= nodes[at];
    if head.keyof || head.base_end != view.syntax.end || head.arguments < 1 { return -1, -1; }
    let text = declared_type_source(checker, view.file);
    let name = text[head.token.start..head.token.end];
    if head.kind == TypeSyntaxKind.Generic {
        return declared_type_origin(checker, view.file, at, name), at + 1;
    }
    if head.kind == TypeSyntaxKind.Qualified && at + 2 < view.syntax.end &&
       nodes[at + 2].kind != TypeSyntaxKind.QueryProperty {
        let property = nodes[at + 1].token;
        return declared_type_origin(checker, view.file, at, name, text[property.start..property.end]), at + 2;
    }
    return -1, -1;
}

// Infer one parameter from matching single-argument type constructors.
fn declared_wrapper_payload(checker: Checker&, formal: DeclaredType, generics: Span,
                            ordinal: i64, actual: DeclaredType) -> DeclaredType {
    let empty = DeclaredType {};
    let origin, first = declared_generic_reference(checker, formal);
    if origin < 0 { return empty; }
    let text = declared_type_source(checker, formal.file);
    let nodes = declared_type_members(checker, formal.file);
    if type_parameter_index(text, nodes, generics, Span { start: first, end: formal.syntax.end }) != ordinal { return empty; }
    let other, start = declared_generic_reference(checker, actual);
    if other != origin || start >= actual.syntax.end ||
       declared_type_members(checker, actual.file)[start].argument_end != actual.syntax.end { return empty; }
    return declared_type_slice(actual, start, actual.syntax.end);
}

// For <T>(box: Box<T>) => T | undefined, recover the non-null part of
// the result from the argument, keeping each annotation in its own file.
fn declared_reader_value(checker: Checker&, source: const u8[:], owner: i64, call: const Expression&) -> DeclaredType {
    let empty = DeclaredType {};
    if call.alternate != 1 || call.type_arguments != 0 || call.optional || call.spread_arguments || call.right < 0 { return empty; }
    let expressions = checker.expressions;
    let callee = ungroup(expressions, call.left);
    var reader = imported_declared_value(checker, source, owner, callee, false);
    if reader.file < 0 && expressions[callee].kind == ExpressionKind.Leaf {
        reader = declared_value_type(checker, source, owner, callee, 4);
    }
    if reader.file < 0 || reader.syntax.start >= reader.syntax.end { return empty; }
    let nodes = declared_type_members(checker, reader.file);
    if nodes[reader.syntax.start].kind != TypeSyntaxKind.GenericFunction ||
       nodes[reader.syntax.start].end != reader.syntax.end { return empty; }
    let signature = declared_signature_annotation(checker, reader);
    let at = signature.parameters.start;
    if signature.generic_count != 1 || at >= signature.parameters.end || nodes[at].end != signature.parameters.end ||
       nodes[at].rest || nodes[at].optional { return empty; }
    let text = declared_type_source(checker, reader.file);
    let result = nonnull_declared_type(checker, declared_type_slice(reader, signature.returns.start, signature.returns.end));
    if result.file < 0 || type_parameter_index(text, nodes, signature.generics, result.syntax) != 0 { return empty; }
    let input = declared_type_slice(reader, at + 1, nodes[at].end);
    let value = expressions[call.right].left;
    if value < 0 { return empty; }
    let argument = declared_value_type(checker, source, owner, value, 8);
    return declared_wrapper_payload(checker, input, signature.generics, 0, argument);
}

recursive fn infer_wrapped_result(checker: Checker&, source: const u8[:], owner: i64, call: const Expression&,
                                 target: i64, remaining: i64) -> DeclaredType {
    let empty = DeclaredType {};
    if target < 0 || remaining <= 0 { return empty; }
    let function .= checker.declarations[target];
    if function.generic_count == 0 || function.async_function || function.generator ||
       function.parameter_start + 1 != function.parameter_end || checker.values[target].first_overload >= 0 { return empty; }
    let generics = Span { start: function.generic_start, end: function.generic_end };
    let result = type_parameter_index(source, checker.type_members, generics,
                                      Span { start: function.type_start, end: function.type_end });
    if result < 0 { return empty; }
    let parameter .= checker.parameters[function.parameter_start];
    let input = DeclaredType { file: checker.file_id, syntax: Span { start: parameter.type_start, end: parameter.type_end },
                               owner: checker.declaration_base + target };
    let origin, first = declared_generic_reference(checker, input);
    if origin < 0 { return empty; }
    let actual = declared_value_type(checker, source, owner, checker.expressions[call.right].left, remaining - 1);
    let other, start = declared_generic_reference(checker, actual);
    if other != origin { return empty; }
    let members = declared_type_members(checker, actual.file);
    var formal = first;
    var argument = start;
    var selected = empty;
    while formal < input.syntax.end && argument < actual.syntax.end {
        let next = checker.type_members[formal].argument_end;
        let end = members[argument].argument_end;
        if next <= formal || next > input.syntax.end || end <= argument || end > actual.syntax.end { return empty; }
        if type_parameter_index(source, checker.type_members, generics, Span { start: formal, end: next }) == result {
            if selected.file >= 0 { return empty; }
            selected = declared_type_slice(actual, argument, end);
        }
        formal = next;
        argument = end;
    }
    return selected;
}

fn accepts_any_callback(checker: Checker&, input: DeclaredType) -> bool {
    let view = resolve_declared_type(checker, input);
    if view.file < 0 || view.nominal || view.syntax.start + 5 != view.syntax.end { return false; }
    let nodes = declared_type_members(checker, view.file);
    let source = declared_type_source(checker, view.file);
    let start = view.syntax.start;
    return nodes[start].kind == TypeSyntaxKind.Function && nodes[start].end == view.syntax.end &&
           !spells(source, nodes[start].token, "new") && nodes[start + 1].rest &&
           spells(source, nodes[start + 2].token, "any") && nodes[start + 3].kind == TypeSyntaxKind.ArraySuffix &&
           spells(source, nodes[start + 4].token, "any");
}

// Match T[K] and Required<T>[K] using the positions of the two inferred parameters.
fn keyed_projection(checker: Checker&, view: DeclaredType, generics: Span) -> bool {
    if view.syntax.start + 3 > view.syntax.end { return false; }
    let nodes = declared_type_members(checker, view.file);
    let source = declared_type_source(checker, view.file);
    let suffix = nodes[view.syntax.start].base_end;
    if suffix + 2 != view.syntax.end || nodes[suffix].kind != TypeSyntaxKind.IndexSuffix ||
       type_parameter_index(source, nodes, generics, Span { start: suffix + 1, end: suffix + 2 }) != 1 { return false; }
    let base = declared_type_slice(view, view.syntax.start, suffix);
    let required = declared_wrapper_argument(checker, base, "Required");
    let receiver = if required.file >= 0 { required } else { base };
    return type_parameter_index(source, nodes, generics, receiver.syntax) == 0;
}

fn keyed_callback_wrapper(checker: Checker&, file: i64, origin: i64) -> i64 {
    let function .= checker.all_declarations[origin];
    if function.generic_count != 2 || function.type_start >= function.type_end ||
       function.parameter_start + 2 != function.parameter_end { return -1; }
    let nodes = declared_type_members(checker, file);
    let source = declared_type_source(checker, file);
    let generics = Span { start: function.generic_start, end: function.generic_end };
    for i in 2 {
        let param .= checker.all_parameters[checker.parsed_files[file].parameters.start + function.parameter_start + i];
        if param.rest || type_parameter_index(source, nodes, generics,
            Span { start: param.type_start, end: param.type_end }) != i { return -1; }
    }
    var view = DeclaredType { file: file, owner: origin,
                              syntax: Span { start: function.type_start, end: function.type_end } };
    let end = nodes[view.syntax.start].end;
    if end < view.syntax.end {
        let test .= nodes[end];
        if test.kind != TypeSyntaxKind.Conditional || test.end != view.syntax.end ||
           !keyed_projection(checker, declared_type_slice(view, view.syntax.start, end), generics) { return -1; }
        var index = end + 1;
        var accepts = false;
        while index < test.base_end {
            let next = nodes[index].end;
            if next <= index || next > test.base_end || nodes[index].intersection { return -1; }
            if accepts_any_callback(checker, declared_type_slice(view, index, next)) { accepts = true; }
            index = next;
        }
        if !accepts { return -1; }
        view = declared_type_slice(view, test.base_end, test.arguments);
    }
    if view.syntax.start >= view.syntax.end { return -1; }
    let wrapper .= nodes[view.syntax.start];
    if wrapper.kind != TypeSyntaxKind.Generic || wrapper.arguments != 1 || wrapper.base_end != view.syntax.end ||
       !keyed_projection(checker, declared_type_slice(view, view.syntax.start + 1, view.syntax.end), generics) { return -1; }
    let result = declared_type_origin(checker, file, view.syntax.start, source[wrapper.token.start..wrapper.token.end]);
    if result < 0 || checker.all_declarations[result].generic_count != 1 { return -1; }
    return result;
}

// Preserve the declaring file for a simple class method selected by key.
fn keyed_class_callback(checker: Checker&, source: const u8[:], owner: i64,
                        object: i64, receiver: DeclaredType, name: const u8[:]) -> DeclaredType {
    let expressions = checker.expressions;
    let expression .= expressions[object];
    var view = resolve_declared_type(checker, receiver);
    if view.file < 0 && expression.kind == ExpressionKind.Property && spells(source, expression.token, "prototype") {
        let origin = class_value_origin(checker, source, expressions, owner, expression.left);
        if origin < 0 || !checker.all_declarations[origin].class_declaration { return DeclaredType {}; }
        view = bind_declared_type(checker, DeclaredType { file: checker.file_id }, origin, Span { start: 0, end: 0 });
    }
    if view.file < 0 || !view.nominal || !checker.all_declarations[view.owner].class_declaration ||
       checker.all_declarations[view.owner].generic_count != 0 || name == "constructor" { return DeclaredType {}; }
    let text = declared_type_source(checker, view.file);
    let offset = checker.parsed_files[view.file].parameters.start;
    var method = -1;
    for index in view.owner + 1..view.owner + 1 + checker.all_declarations[view.owner].class_member_count {
        let member .= checker.all_declarations[index];
        if member.static_member || member.computed_key >= 0 || object_member_name(text, member.name) != name { continue; }
        if method >= 0 || !member.function_declaration || member.accessor != 0 || member.generic_count != 0 ||
           member.overload_signature || member.rest_parameter { return DeclaredType {}; }
        for &parameter in checker.all_parameters[offset + member.parameter_start..offset + member.parameter_end] {
            if parameter.binding >= 0 || parameter.type_start >= parameter.type_end { return DeclaredType {}; }
        }
        method = index;
    }
    if method < 0 { return DeclaredType {}; }
    return DeclaredType { file: view.file, owner: method, enclosing: view.owner, callback_declaration: method };
}

recursive fn keyed_factory_result(checker: Checker&, source: const u8[:], owner: i64, origin: i64,
                                  call: const Expression&, key: i64, remaining: i64) -> DeclaredType {
    if origin < 0 || origin >= checker.all_declarations.len || remaining <= 1 { return DeclaredType {}; }
    let function .= checker.all_declarations[origin];
    if !function.function_declaration || function.generic_count != 2 { return DeclaredType {}; }
    let file = declaration_source_index(checker, origin);
    if file < 0 { return DeclaredType {}; }
    let text = declared_type_source(checker, file);
    let span = checker.parsed_files[file].declarations;
    var wrapper = -1;
    for other in span.start..span.end {
        let candidate .= checker.all_declarations[other];
        if candidate.function_declaration && candidate.namespace_owner == function.namespace_owner &&
           spells(text, candidate.name, text[function.name.start..function.name.end]) {
            wrapper = keyed_callback_wrapper(checker, file, other);
            if wrapper >= 0 { break; }
        }
    }
    if wrapper < 0 { return DeclaredType {}; }
    let expressions = checker.expressions;
    let name = object_member_name(source, expressions[key].token);
    let object = ungroup(expressions, expressions[call.right].left);
    let receiver = declared_value_type(checker, source, owner, object, remaining - 1);
    let field = declared_member(checker, receiver, name, -1, 12);
    let caller = DeclaredType { file: checker.file_id, owner: checker.declaration_base + owner };
    var actual = field.annotation;
    let method = keyed_class_callback(checker, source, owner, object, receiver, name);
    if method.callback_declaration >= 0 {
        actual = method;
    } else if receiver.file < 0 {
        var literal = object;
        if expressions[object].kind == ExpressionKind.Leaf {
            literal = prior_const_initializer(checker, source, expressions, owner, object, expressions[object].token.start);
        }
        if literal < 0 { return DeclaredType {}; }
        literal = ungroup(expressions, literal);
        if expressions[literal].kind != ExpressionKind.Object { return DeclaredType {}; }
        let value = object_literal_property(source, expressions, expressions[literal].left, name);
        if value < 0 { return DeclaredType {}; }
        actual = caller;
        actual.callback_expression = ungroup(expressions, value);
        let member .= expressions[actual.callback_expression];
        if member.kind == ExpressionKind.ObjectMethod {
            let method .= checker.local_classes[member.alternate];
            if method.accessor != 0 { return DeclaredType {}; }
            actual.callback_expression = method.method_body;
        }
        if actual.callback_expression < 0 ||
           expressions[actual.callback_expression].kind != ExpressionKind.Arrow { return DeclaredType {}; }
    } else {
        let callable, _ = declared_callable_type(checker, actual);
        if callable.file < 0 { return DeclaredType {}; }
    }
    let bound = bind_declared_type(checker, caller, wrapper, Span { start: 0, end: 0 });
    if bound.bindings >= 0 { checker.declared_type_bindings[bound.bindings].argument = actual; }
    return bound;
}

fn declared_factory_result(checker: Checker&, owner: i64, origin: i64, call: const Expression&) -> DeclaredType {
    if origin < 0 || origin >= checker.all_declarations.len || contains(checker.call_overload_ranges, origin) {
        return DeclaredType {};
    }
    let function .= checker.all_declarations[origin];
    if !function.function_declaration || function.generic_count == 0 ||
       function.type_start >= function.type_end || function.generator { return DeclaredType {}; }
    let caller = DeclaredType { file: checker.file_id, owner: checker.declaration_base + owner };
    if call.type_arguments == 0 && function.generic_count == 1 && function.parameter_start + 1 == function.parameter_end {
        let file = declaration_source_index(checker, origin);
        if file < 0 { return DeclaredType {}; }
        let parameter .= checker.all_parameters[checker.parsed_files[file].parameters.start + function.parameter_start];
        let nodes = declared_type_members(checker, file);
        let formal .= nodes[function.generic_start];
        let source = declared_type_source(checker, file);
        if parameter.rest || parameter.type_start + 1 != parameter.type_end ||
           nodes[parameter.type_start].kind != TypeSyntaxKind.Name ||
           !spells(source, nodes[parameter.type_start].token, source[formal.token.start..formal.token.end]) { return DeclaredType {}; }
        if call.alternate == 0 && parameter.optional && formal.base_end < formal.end {
            return bind_declared_type(checker, caller, origin, Span { start: 0, end: 0 });
        }
        if call.alternate != 1 || call.right < 0 || checker.expressions[call.right].left < 0 { return DeclaredType {}; }
        let index = ungroup(checker.expressions, checker.expressions[call.right].left);
        if checker.expressions[index].kind != ExpressionKind.Arrow { return DeclaredType {}; }
        var bound = bind_declared_type(checker, caller, origin, Span { start: 0, end: 0 });
        if bound.bindings >= 0 {
            var actual = caller;
            actual.callback_expression = index;
            checker.declared_type_bindings[bound.bindings].argument = actual;
        }
        return bound;
    }
    if function.generic_count != call.type_arguments { return DeclaredType {}; }
    return bind_declared_type(checker, caller, origin, Span { start: call.type_start, end: call.type_end });
}

fn predicate_interface_origin(checker: Checker&, target: DeclaredType) -> i32 {
    let node .= declared_type_members(checker, target.file)[target.syntax.start];
    if node.kind != TypeSyntaxKind.Name && node.kind != TypeSyntaxKind.Generic && node.kind != TypeSyntaxKind.Qualified {
        return -1;
    }
    let view = resolve_declared_type(checker, target);
    if !view.nominal || !checker.all_declarations[view.owner].interface_type { return -1; }
    return view.owner as i32;
}

// A declared predicate excludes structural subtypes. An instanceof test
// instead depends on the constructor and does not contribute these facts.
fn class_predicate_covers(checker: Checker&, source: const u8[:], actual: i64, expected: i64) -> bool {
    if actual == expected { return checker.all_declarations[actual].generic_count == 0; }
    let required = literal_class_shape(checker, source, expected, true);
    if required.start >= required.end { return false; }
    let supplied = literal_class_shape(checker, source, actual, true);
    if supplied.start >= supplied.end { return false; }
    for &field in checker.all_declarations[required.start..required.end] {
        if field.static_member || field.static_block { continue; }
        let syntax = Span { start: field.type_start, end: field.type_end };
        let wanted = instance_primitive_argument(checker, source, syntax);
        if wanted == TYPE_UNKNOWN || wanted == TYPE_NEVER { return false; }
        var found = false;
        for &member in checker.all_declarations[supplied.start..supplied.end] {
            if member.static_member || member.static_block ||
               !spells(source, member.name, object_member_name(source, field.name)) { continue; }
            if scan_spells(source, member.name.end, "?") && !scan_spells(source, field.name.end, "?") { return false; }
            let value = Span { start: member.type_start, end: member.type_end };
            if instance_primitive_argument(checker, source, value) != wanted { return false; }
            found = true;
        }
        if !found { return false; }
    }
    return true;
}

fn exhausted_class_predicates(checker: Checker&, source: const u8[:], owner: i64, expression: i64) -> bool {
    if owner < 0 || !checker.has_class_binding || checker.saved_facts.len == 0 { return false; }
    let index = ungroup(checker.expressions, expression);
    if index >= checker.saved_facts.len || checker.expressions[index].kind != ExpressionKind.Leaf { return false; }
    var flow = checker.saved_facts[index].fact.value;
    var excluded: i32[24] = default<i32[24]>();
    var count = 0;
    // Stop at assignments and joins. A guard on just one path cannot
    // exclude a constituent on every path reaching this read.
    for depth in excluded.len {
        if flow < 0 { break; }
        let value .= checker.flow_values[flow];
        if value.kind != FlowValueKind.Narrow { break; }
        flow = value.left;
        if value.interface_guard >= -1 { continue; }
        let origin = -2 - value.interface_guard;
        if origin < checker.declaration_base || origin >= checker.declaration_base + checker.declarations.len ||
           !checker.all_declarations[origin].class_declaration { continue; }
        excluded[count] = origin;
        count += 1;
    }
    if count == 0 { return false; }
    let span = literal_reference_annotation(checker, source, owner, index);
    if span.start + 1 >= span.end { return false; }
    for at in span.start..span.end {
        let node .= checker.type_members[at];
        if node.kind != TypeSyntaxKind.Name || node.end != at + 1 || node.keyof || node.intersection { return false; }
        let arm, _ = class_annotation_origin(checker, source, at, at + 1);
        if arm < checker.declaration_base || arm >= checker.declaration_base + checker.declarations.len ||
           !checker.all_declarations[arm].class_declaration { return false; }
        var covered = false;
        for excluded_class in excluded[..count] {
            if class_predicate_covers(checker, source, arm, excluded_class) { covered = true; break; }
        }
        if !covered { return false; }
    }
    return true;
}

fn guarded_interface_arm(checker: Checker&, expression: i64, receiver: DeclaredType) -> DeclaredType {
    let index = ungroup(checker.expressions, expression);
    if index >= checker.saved_facts.len || checker.expressions[index].kind != ExpressionKind.Leaf { return receiver; }
    var flow = checker.saved_facts[index].fact.value;
    for depth in 24 {
        if flow < 0 { break; }
        let value .= checker.flow_values[flow];
        if value.kind != FlowValueKind.Narrow && value.kind != FlowValueKind.MemberNarrow { break; }
        flow = value.left;
        let tested = value.interface_guard;
        if tested == -1 { continue; }
        let origin = if tested >= 0 { tested } else { -2 - tested };
        if checker.all_declarations[origin].class_declaration { continue; }
        let union = resolve_declared_type(checker, receiver);
        if union.file < 0 || union.nominal || union.distributed || union.syntax.start >= union.syntax.end { break; }
        let nodes = declared_type_members(checker, union.file);
        if nodes[union.syntax.start].end >= union.syntax.end { break; }
        var selected = DeclaredType {};
        var matched = false;
        var at = union.syntax.start;
        while at < union.syntax.end {
            let node .= nodes[at];
            if node.intersection || node.end <= at || node.end > union.syntax.end { return receiver; }
            let arm = resolve_declared_type(checker, declared_type_slice(union, at, node.end));
            if !arm.nominal { return receiver; }
            let same = arm.owner == origin;
            matched = matched || same;
            if same == (tested >= 0) {
                if selected.file >= 0 { return receiver; }
                selected = arm;
            }
            at = node.end;
        }
        if matched && selected.file >= 0 { return selected; }
    }
    return receiver;
}

// Preserve the declaration's generic bindings when a guard selects one
// alternative. A property available on just one arm is insufficient evidence.
fn narrowed_declared_receiver(checker: Checker&, source: const u8[:], owner: i64,
                              expression: i64, receiver: DeclaredType, remaining: i64) -> DeclaredType {
    if receiver.file < 0 || receiver.nominal || owner < 0 || remaining <= 1 { return receiver; }
    let guarded = guarded_interface_arm(checker, expression, receiver);
    if guarded.nominal || checker.flow_discriminants.len == 0 { return guarded; }
    let fact = flow_discriminant_for_expression(checker, source, checker.declarations[owner], checker.expressions, expression);
    if fact < 0 { return receiver; }
    let filter = checker.flow_discriminants[fact];
    if filter.property_presence { return receiver; }
    let view = resolve_declared_type(checker, receiver);
    if view.file < 0 || view.nominal || view.distributed || view.syntax.start >= view.syntax.end { return view; }
    let nodes = declared_type_members(checker, view.file);
    if nodes[view.syntax.start].end >= view.syntax.end { return view; }
    var selected = DeclaredType {};
    var budget = 64;
    if !select_declared_arm(checker, source, filter, view, selected, remaining, budget) { return view; }
    return if selected.file >= 0 { selected } else { view };
}

recursive fn select_declared_arm(checker: Checker&, source: const u8[:], filter: DiscriminantFilter,
                                 view: DeclaredType, selected: DeclaredType&, remaining: i64, budget: i64&) -> bool {
    if remaining <= 0 { return false; }
    let nodes = declared_type_members(checker, view.file);
    let key = object_member_name(source, filter.key);
    var at = view.syntax.start;
    while at < view.syntax.end {
        if budget <= 0 { return false; }
        budget -= 1;
        let end = nodes[at].end;
        if nodes[at].intersection || end <= at || end > view.syntax.end { return false; }
        let arm = resolve_declared_type(checker, declared_type_slice(view, at, end));
        if arm.file < 0 || arm.distributed || arm.syntax.start >= arm.syntax.end { return false; }
        at = end;
        if !arm.nominal && declared_type_members(checker, arm.file)[arm.syntax.start].end < arm.syntax.end {
            if !select_declared_arm(checker, source, filter, arm, selected, remaining - 1, budget) { return false; }
            continue;
        }
        let tag = declared_member(checker, arm, key, -1, remaining - 1);
        if !tag.present || tag.optional { return false; }
        let label = resolve_declared_type(checker, tag.annotation);
        if label.file < 0 || label.nominal || label.syntax.end != label.syntax.start + 1 { return false; }
        let field .= declared_type_members(checker, label.file)[label.syntax.start];
        let text = declared_type_source(checker, label.file);
        if field.kind != TypeSyntaxKind.Name || field.keyof || !plain_discriminant_literal(text, field.token) { return false; }
        let literals: Token[1] = [field.token];
        if published_flow_discriminant_matches(checker, source, filter, text, literals) {
            if selected.file >= 0 { return false; }
            selected = arm;
        }
    }
    return true;
}

fn declared_argument_at(checker: Checker&, value: DeclaredType, first: i64, ordinal: i32) -> DeclaredType {
    let empty = DeclaredType {};
    if first < 0 || ordinal < 0 { return empty; }
    let nodes = declared_type_members(checker, value.file);
    var index = first;
    for position in (ordinal as i64) {
        if index >= value.syntax.end || nodes[index].argument_end <= index { return empty; }
        index = nodes[index].argument_end;
    }
    if index >= value.syntax.end || nodes[index].argument_end > value.syntax.end { return empty; }
    return declared_type_slice(value, index, nodes[index].argument_end);
}

fn declared_iterator_payload(checker: Checker&, value: DeclaredType) -> DeclaredType {
    let empty = DeclaredType {};
    let origin, first = declared_generic_reference(checker, value);
    if origin < 0 { return empty; }
    let file = declaration_source_index(checker, origin);
    if file < 0 { return empty; }
    let source = declared_type_source(checker, file);
    let name = checker.all_declarations[origin].name;
    let slot = get(checker.module_export_indices, ScopedMemberName { owner: file, name: source[name.start..name.end] });
    if slot == null || slot >= checker.published_exports.len { return empty; }
    let alias .= checker.published_exports[slot].member.alias;
    if alias.origin != origin || alias.iterator_return_array { return empty; }
    return declared_argument_at(checker, value, first, alias.iterator_return_parameter);
}

// For a collection overload such as (items: Iterable<T>, order: Order<U>)
// => T[], the first argument alone can supply T. Only infer across competing
// overloads when all of them preserve that element type.
fn collection_element_parameter(checker: Checker&, view: DeclaredType) -> i64 {
    let signature = declared_signature_annotation(checker, view);
    if signature.generic_count == 0 || signature.parameters.start >= signature.parameters.end { return -1; }
    let nodes = declared_type_members(checker, view.file);
    let text = declared_type_source(checker, view.file);
    let parameter .= nodes[signature.parameters.start];
    if parameter.rest || spells(text, parameter.token, "this") { return -1; }
    let input = declared_type_slice(view, signature.parameters.start + 1, parameter.end);
    let result = declared_type_slice(view, signature.returns.start, signature.returns.end);
    let element = resolve_declared_type(checker, declared_array_annotation(checker, result));
    if element.file != view.file { return -1; }
    let ordinal = type_parameter_index(text, nodes, signature.generics, element.syntax);
    if ordinal < 0 { return -1; }
    var item = declared_wrapper_argument(checker, input, "Iterable");
    if item.file < 0 { item = resolve_declared_type(checker, declared_array_annotation(checker, input)); }
    if item.file != view.file || type_parameter_index(text, nodes, signature.generics, item.syntax) != ordinal { return -1; }
    var formal = signature.generics.start;
    for _ in ordinal { formal = nodes[formal].end; }
    let name = nodes[formal].token;
    for &part in nodes[parameter.end..signature.parameters.end] {
        if part.kind == TypeSyntaxKind.Name && spells(text, part.token, text[name.start..name.end]) { return -1; }
    }
    return formal;
}

recursive fn infer_collection_result(checker: Checker&, source: const u8[:], owner: i64, call: const Expression&,
                                     variable: DeclaredType, remaining: i64) -> DeclaredType {
    let empty = DeclaredType {};
    if remaining < 2 || call.type_arguments > 0 || call.right < 0 || checker.expressions[call.right].left < 0 { return empty; }
    let view = resolve_declared_type(checker, variable);
    if view.file < 0 || view.syntax.start >= view.syntax.end || view.nominal { return empty; }
    let nodes = declared_type_members(checker, view.file);
    let head .= nodes[view.syntax.start];
    if head.end != view.syntax.end || head.base_end != head.end || head.keyof { return empty; }
    if head.kind != TypeSyntaxKind.Object && head.kind != TypeSyntaxKind.GenericFunction { return empty; }
    var index = view.syntax.start + (if head.kind == TypeSyntaxKind.Object { 1 } else { 0 });
    var selected = empty;
    var formal = -1;
    while index < view.syntax.end {
        let node .= nodes[index];
        let item = declared_type_slice(view, index, node.end);
        index = node.end;
        if node.kind != TypeSyntaxKind.GenericFunction && node.kind != TypeSyntaxKind.Function { continue; }
        if !declared_signature_fits(checker, item, call.alternate) { continue; }
        formal = collection_element_parameter(checker, item);
        if formal < 0 { return empty; }
        selected = item;
    }
    if formal < 0 { return empty; }
    let argument = declared_value_type(checker, source, owner, checker.expressions[call.right].left, remaining - 1);
    let element = declared_array_annotation(checker, argument);
    if element.file < 0 { return empty; }
    checker.declared_type_bindings.push(DeclaredTypeBinding {
        owner: -2 - checker.parsed_files[view.file].members.start - formal,
        name: nodes[formal].token, argument: element, previous: selected.bindings,
    });
    selected.bindings = checker.declared_type_bindings.len - 1;
    selected.signature = selected.syntax.start;
    selected.syntax = declared_signature_annotation(checker, selected).returns;
    return selected;
}

// ReturnType<typeof instance.method> retains the declaring module and the
// type arguments of the receiver, including an awaited factory result.
recursive fn declared_method_query(checker: Checker&, source: const u8[:], start: i64, remaining: i64) -> DeclaredType {
    let query .= checker.type_members[start + 1];
    let key .= checker.type_members[start + 2];
    if query.kind != TypeSyntaxKind.Query || query.keyof || query.base_end != start + 3 ||
       key.kind != TypeSyntaxKind.QueryProperty { return DeclaredType {}; }
    let name = source[query.token.start..query.token.end];
    let target = get(checker.symbols, name);
    if target == null || lexical_value_in_type(checker, source, query.token, name) { return DeclaredType {}; }
    let declaration .= checker.declarations[target];
    if declaration.function_declaration || declaration.class_declaration || declaration.binding_leaf { return DeclaredType {}; }
    var instance = DeclaredType {};
    if declaration.type_start < declaration.type_end {
        instance = DeclaredType { file: checker.file_id, syntax: Span { start: declaration.type_start, end: declaration.type_end },
                                  owner: checker.declaration_base + target };
    } else if declaration.initializer >= 0 && spells(source, declaration.keyword, "const") {
        instance = declared_value_type(checker, source, target, declaration.initializer, remaining - 1);
    }
    let member = declared_member(checker, instance, object_member_name(source, key.token), -1, remaining - 1);
    if member.method >= 0 || member.optional { return DeclaredType {}; }
    return declared_return_projection(checker, member.annotation);
}

fn declared_return_projection(checker: Checker&, annotation: DeclaredType) -> DeclaredType {
    let view, signature = declared_callable_type(checker, annotation);
    if view.file < 0 || signature.generic_count != 0 { return DeclaredType {}; }
    return declared_type_slice(view, signature.returns.start, signature.returns.end);
}

// A factory member such as <F = Default>(fn?: F) => Wrapper<F> binds
// the callback itself, including its tuple of parameters.
fn declared_callback_factory_result(checker: Checker&, owner: i64, call: const Expression&,
                                   view: DeclaredType, signature: CallableAnnotation) -> DeclaredType {
    let empty = DeclaredType {};
    let first = signature.parameters.start;
    if first + 2 != signature.parameters.end || call.spread_arguments || call.alternate > 1 { return empty; }
    let nodes = declared_type_members(checker, view.file);
    let parameter .= nodes[first];
    let argument = Span { start: first + 1, end: parameter.end };
    if parameter.rest || type_parameter_index(declared_type_source(checker, view.file), nodes, signature.generics, argument) != 0 {
        return empty;
    }
    var caller = DeclaredType { file: checker.file_id, owner: checker.declaration_base + owner };
    if call.alternate == 0 {
        let formal .= nodes[signature.generics.start];
        if !parameter.optional || formal.end <= signature.generics.start + 1 { return empty; }
    } else {
        if call.right < 0 || checker.expressions[call.right].left < 0 { return empty; }
        let index = ungroup(checker.expressions, checker.expressions[call.right].left);
        if checker.expressions[index].kind != ExpressionKind.Arrow { return empty; }
        caller.callback_expression = index;
    }
    let bound = instantiate_declared_signature(checker, view, caller, Span { start: 0, end: 0 });
    if caller.callback_expression >= 0 { checker.declared_type_bindings[bound.bindings].argument = caller; }
    return declared_type_slice(bound, signature.returns.start, signature.returns.end);
}

recursive fn declared_value_type(checker: Checker&, source: const u8[:], owner: i64, expression: i64, remaining: i64) -> DeclaredType {
    if remaining <= 0 { return DeclaredType {}; }
    let expressions = checker.expressions;
    let index = ungroup(expressions, expression);
    let node .= expressions[index];
    if node.kind == ExpressionKind.Satisfies || node.kind == ExpressionKind.NonNullAssertion || node.kind == ExpressionKind.ConstAssertion {
        return declared_value_type(checker, source, owner, node.left, remaining - 1);
    }
    if node.kind == ExpressionKind.TypeAssertion {
        return DeclaredType { file: checker.file_id, syntax: Span { start: node.type_start, end: node.type_end },
                              owner: checker.declaration_base + owner };
    }
    if node.kind == ExpressionKind.Yield && node.delegated_yield && node.left >= 0 {
        let value = inferred_delegated_value(checker, source, expressions, owner, node.left, remaining - 1);
        if !value.array && value.annotation.start < value.annotation.end {
            return DeclaredType { file: checker.file_id, syntax: value.annotation,
                                  owner: checker.declaration_base + value.owner };
        }
        let operand = ungroup(expressions, node.left);
        let operation .= expressions[operand];
        if checker.factory_result_types.count > 0 && operation.kind == ExpressionKind.Call &&
           !operation.construct && !operation.optional && !operation.spread_arguments && operation.type_arguments == 0 {
            let member .= imported_value_member(checker, source, checker.declarations, expressions, owner, operation.left);
            if member.has_value && member.parameter_start >= 0 && operation.alternate >= member.minimum_arguments &&
               (member.rest_parameter || operation.alternate <= member.parameter_end - member.parameter_start) {
                let slot = get(checker.delegated_return_shapes, member.value_origin);
                if slot != null {
                    let result = get(checker.factory_result_types, slot as i64);
                    if result != null { return result; }
                }
            }
        }
        let imported = imported_declared_value(checker, source, owner, operand, false);
        let iterator = if imported.file >= 0 { imported }
                       else { declared_value_type(checker, source, owner, operand, remaining - 1) };
        return declared_iterator_payload(checker, iterator);
    }
    if node.kind == ExpressionKind.Binary && (spells(source, node.token, "??") || spells(source, node.token, "||")) {
        let fallback .= expressions[ungroup(expressions, node.right)];
        if fallback.kind == ExpressionKind.Array && fallback.left < 0 {
            // An empty fallback adds no element types. Follow it here so
            // const aliases and subsequent method calls see the same array.
            let left = declared_value_type(checker, source, owner, node.left, remaining - 1);
            let array = nonnull_declared_type(checker, resolve_declared_type(checker, left));
            if declared_array_annotation(checker, array).file >= 0 { return array; }
        }
        return DeclaredType {};
    }
    if node.kind == ExpressionKind.Conditional {
        // Nullish alternatives contribute no members to optional chains.
        if nullish_array_alternative(checker, source, owner, ungroup(expressions, node.right)) {
            return declared_value_type(checker, source, owner, node.alternate, remaining - 1);
        }
        if nullish_array_alternative(checker, source, owner, ungroup(expressions, node.alternate)) {
            return declared_value_type(checker, source, owner, node.right, remaining - 1);
        }
        let left = resolve_declared_type(checker, declared_value_type(checker, source, owner, node.right, remaining - 1));
        if !left.nominal || left.bindings >= 0 { return DeclaredType {}; }
        let right = resolve_declared_type(checker, declared_value_type(checker, source, owner, node.alternate, remaining - 1));
        if right.nominal && right.bindings < 0 && left.owner == right.owner { return left; }
        return DeclaredType {};
    }
    if node.kind == ExpressionKind.Leaf && node.token.kind == TokenKind.Identifier {
        if index < checker.saved_facts.len {
            let origin = checker.saved_facts[index].fact.class_origin as i64;
            if origin >= 0 && checker.all_declarations[origin].generic_count == 0 {
                return bind_declared_type(checker, DeclaredType { file: checker.file_id }, origin, Span { start: 0, end: 0 });
            }
        }
        if spells(source, node.token, "this") && !checker.declarations[owner].static_member {
            let parent = class_this_owner(checker, source, expressions, owner);
            if parent >= 0 {
                let origin = checker.declaration_base + parent;
                return bind_declared_type(checker, DeclaredType { file: checker.file_id }, origin, Span { start: 0, end: 0 });
            }
        }
        if checker.declared_context_scopes > 0 {
            let name = source[node.token.start..node.token.end];
            let formal = arrow_parameter(checker, source, expressions, owner, name);
            let contextual = declared_callback_binding(checker, source, formal, name);
            if contextual.file >= 0 { return contextual; }
        }
        let start, end, _ = expression_annotation(checker, source, checker.declarations, expressions, owner, index);
        if start < end {
            let query .= checker.type_members[start];
            if end >= start + 3 && remaining > 1 && builtin_return_type(checker, source, query, end) {
                let argument = DeclaredType { file: checker.file_id, syntax: Span { start: start + 1, end: end },
                                              owner: checker.declaration_base + owner };
                let returned = if end == start + 3 { declared_method_query(checker, source, start, remaining) }
                               else { declared_return_projection(checker, declared_index_target(checker, argument, remaining - 1)) };
                if returned.file >= 0 { return returned; }
            }
            if end == start + 1 && query.kind == TypeSyntaxKind.Query && !query.keyof && local_reference(checker, index) >= 0 {
                let name = source[query.token.start..query.token.end];
                let parameter = find_parameter(checker, source, checker.declarations[owner], name);
                if parameter >= 0 && arrow_parameter(checker, source, expressions, owner, name) < 0 {
                    let input .= checker.parameters[parameter];
                    if input.type_start < input.type_end && input.binding < 0 {
                        return DeclaredType { file: checker.file_id, syntax: Span { start: input.type_start, end: input.type_end },
                                              owner: checker.declaration_base + owner };
                    }
                }
            }
            return DeclaredType { file: checker.file_id, syntax: Span { start: start, end: end },
                                  owner: checker.declaration_base + owner };
        }
        let initializer = prior_variable_initializer(checker, source, expressions, owner, index, node.token.start, true, false, true);
        if initializer >= 0 { return declared_value_type(checker, source, owner, initializer, remaining - 1); }
        let binding = local_reference(checker, index);
        if binding >= 0 {
            let local .= checker.locals[binding];
            if local.mutable && local.binding_source < 0 && local.initializer >= 0 &&
               local.initialization_end <= node.token.start {
                let view = resolve_declared_type(checker,
                    declared_value_type(checker, source, owner, local.initializer, remaining - 1));
                if view.nominal { return view; }
            }
        } else {
            // Like local variables, mutable module bindings retain the
            // interface and type arguments inferred from a method result.
            let symbol = module_value_reference(checker, source, expressions, owner, index);
            if symbol >= 0 {
                let decl .= checker.declarations[symbol];
                if decl.initializer >= 0 && !decl.binding_leaf && decl.type_start == decl.type_end &&
                   (spells(source, decl.keyword, "var") || spells(source, decl.keyword, "let")) {
                    let init = ungroup(expressions, decl.initializer);
                    let call .= expressions[init];
                    if call.kind == ExpressionKind.Call && !call.construct && !call.optional &&
                       expressions[ungroup(expressions, call.left)].kind == ExpressionKind.Property &&
                       expression_start(expressions, init) < node.token.start {
                        let view = resolve_declared_type(checker,
                            declared_value_type(checker, source, symbol, init, remaining - 1));
                        if view.nominal && view.bindings >= 0 && checker.all_declarations[view.owner].interface_type {
                            return view;
                        }
                    }
                }
            }
        }
        return imported_declared_value(checker, source, owner, index, false);
    }
    if node.kind == ExpressionKind.Property || node.kind == ExpressionKind.Element {
        let key = member_key(expressions, index, true);
        if key.kind == TokenKind.End { return DeclaredType {}; }
        if checker.factory_result_types.count > 0 && node.kind == ExpressionKind.Property {
            let exported .= imported_value_member(checker, source, checker.declarations, expressions, owner, index);
            if exported.has_value && exported.value_origin >= 0 {
                let result = get(checker.factory_result_types, -1 - exported.value_origin);
                if result != null { return result; }
            }
        }
        let input = declared_value_type(checker, source, owner, node.left, remaining - 1);
        let receiver = narrowed_declared_receiver(checker, source, owner, node.left, input, remaining);
        let member = declared_member(checker, receiver, object_member_name(source, key), -1, remaining - 1);
        if !member.present && node.kind == ExpressionKind.Element && !node.optional &&
           tuple_index_position(source, key) >= 0 {
            return declared_array_annotation(checker, receiver);
        }
        if !member.present && checker.global_namespaces.len > 0 && node.kind == ExpressionKind.Property &&
           (receiver.file < 0 || (!receiver.nominal && receiver.syntax.end == receiver.syntax.start + 2 &&
            declared_type_members(checker, receiver.file)[receiver.syntax.start].kind == TypeSyntaxKind.Qualified)) {
            let base .= expressions[ungroup(expressions, node.left)];
            if base.kind == ExpressionKind.Leaf && (receiver.file >= 0 ||
               global_binding(checker, source[base.token.start..base.token.end]).has_value) {
                let property = ambient_property_receiver(checker, source, expressions, owner, index, remaining);
                if property.file >= 0 && property.syntax.start < property.syntax.end {
                    // The ambient lookup returns a single field. Leave method
                    // overload selection to the call checker.
                    let field = DeclaredType { file: property.file, syntax: property.syntax };
                    if declared_array_annotation(checker, field).file >= 0 { return field; }
                }
            }
        }
        if !member.present && receiver.file < 0 {
            let callback, selected = factory_object_member(checker, source, checker.declarations, expressions, owner,
                                                            node.left, object_member_name(source, key), key.start);
            if selected >= 0 {
                open_delegated_callback(checker, expressions, DelegatedValue { owner: owner, callback: callback });
                let result = declared_value_type(checker, source, owner, selected, remaining - 1);
                checker.arrow_scopes.pop();
                return result;
            }
        }
        return member.annotation;
    }
    if node.kind == ExpressionKind.Unary && spells(source, node.token, "await") {
        let value = declared_value_type(checker, source, owner, node.left, remaining - 1);
        let view = resolve_declared_type(checker, value);
        return declared_wrapper_argument(checker, view, "Promise");
    }
    if node.kind != ExpressionKind.Call || node.spread_arguments || node.optional { return DeclaredType {}; }
    if node.construct {
        let origin = class_value_origin(checker, source, expressions, owner, node.left);
        return bind_declared_type(checker, DeclaredType { file: checker.file_id }, origin,
                                  Span { start: node.type_start, end: node.type_end });
    }
    let callee_index = ungroup(expressions, node.left);
    let callee .= expressions[callee_index];
    var literal_key = -1;
    if node.type_arguments == 0 && node.alternate == 2 && node.right >= 0 && expressions[node.right].left >= 0 {
        let second = expressions[node.right].right;
        if second >= 0 && expressions[second].left >= 0 {
            let value = ungroup(expressions, expressions[second].left);
            if expressions[value].kind == ExpressionKind.Leaf && expressions[value].token.kind == TokenKind.String {
                literal_key = value;
            }
        }
    }
    if callee.kind == ExpressionKind.Property || callee.kind == ExpressionKind.Element {
        let key = member_key(expressions, callee_index, true);
        if key.kind == TokenKind.End { return DeclaredType {}; }
        let receiver = declared_value_type(checker, source, owner, callee.left, remaining - 1);
        let method_name = object_member_name(source, key);
        if node.alternate == 1 && contains(checker.factory_method_names, method_name) {
            let slot = factory_method_result(checker, source, owner, index);
            if slot >= 0 {
                let result = get(checker.factory_result_types, slot as i64);
                if result != null { return result; }
            }
        }
        if node.type_arguments == 0 && (method_name == "slice" || method_name == "filter" ||
           method_name == "sort" || method_name == "toSorted" || method_name == "reverse" || method_name == "toReversed") {
            let array = nonnull_declared_type(checker, resolve_declared_type(checker, receiver));
            if declared_array_annotation(checker, array).file >= 0 { return array; }
        }
        if (method_name == "find" || method_name == "findLast" || method_name == "at") && node.alternate > 0 {
            let item = declared_array_annotation(checker, nonnull_declared_type(checker, receiver));
            if item.file >= 0 { return item; }
        }
        let method = declared_member(checker, receiver, method_name, node.alternate, remaining - 1);
        if method.method >= 0 {
            let returned = method.annotation;
            if !callee.optional && returned.syntax.end == returned.syntax.start + 1 {
                let part .= declared_type_members(checker, returned.file)[returned.syntax.start];
                if part.kind == TypeSyntaxKind.Name && !part.keyof &&
                   spells(declared_type_source(checker, returned.file), part.token, "this") {
                    return receiver;
                }
            }
            let generics = checker.all_declarations[method.method].generic_count;
            if !method.ambiguous_parameters && node.type_arguments > 0 && node.type_arguments == generics {
                let caller = DeclaredType { file: checker.file_id, owner: checker.declaration_base + owner,
                                            bindings: returned.bindings };
                var instantiated = bind_declared_type(checker, caller, method.method,
                                                       Span { start: node.type_start, end: node.type_end });
                instantiated.enclosing = returned.enclosing;
                return instantiated;
            }
            if !method.ambiguous_parameters && node.type_arguments == 0 && generics == 1 {
                return infer_constructor_argument(checker, source, expressions, owner, node, returned);
            }
            return returned;
        }
        let field = method.annotation;
        if field.file >= 0 && field.syntax.start + 1 == field.syntax.end {
            let query .= declared_type_members(checker, field.file)[field.syntax.start];
            if query.kind == TypeSyntaxKind.Query && !query.keyof {
                let text = declared_type_source(checker, field.file);
                let origin = scan_declared_origin(checker, field.file, text[query.token.start..query.token.end], "", false);
                if literal_key >= 0 { return keyed_factory_result(checker, source, owner, origin, node, literal_key, remaining); }
                return declared_factory_result(checker, owner, origin, node);
            }
        }
        let view, signature = declared_callable_type(checker, field);
        if view.file >= 0 && signature.generic_count == 0 { return declared_type_slice(view, signature.returns.start, signature.returns.end); }
        if view.file >= 0 && signature.generic_count == 1 && node.type_arguments == 0 && !method.ambiguous_parameters {
            let result = declared_callback_factory_result(checker, owner, node, view, signature);
            if result.file >= 0 { return result; }
        }
        if method.present && node.type_arguments == 0 && node.alternate == 1 && node.right >= 0 && expressions[node.right].left >= 0 {
            let callback = ungroup(expressions, expressions[node.right].left);
            if expressions[callback].kind == ExpressionKind.Arrow {
                return callback_method_type(checker, receiver, method_name, owner, node, 0, -1, callback);
            }
        }
        if view.file >= 0 && signature.generic_count == node.type_arguments {
            let caller = DeclaredType { file: checker.file_id, owner: checker.declaration_base + owner };
            let bound = instantiate_declared_signature(checker, view, caller, Span { start: node.type_start, end: node.type_end });
            return declared_type_slice(bound, signature.returns.start, signature.returns.end);
        }
    }
    if literal_key >= 0 || node.type_arguments > 0 || node.alternate == 0 || (node.alternate == 1 && node.right >= 0 &&
       expressions[node.right].left >= 0 && expressions[ungroup(expressions, expressions[node.right].left)].kind == ExpressionKind.Arrow) {
        let member .= imported_value_member(checker, source, checker.declarations, expressions, owner, callee_index);
        var origin = member.value_origin;
        if origin < 0 {
            let local = result_function_target(checker, source, expressions, owner, callee_index);
            if local >= 0 && (literal_key >= 0 || checker.values[local].first_overload < 0) { origin = checker.declaration_base + local; }
        }
        if literal_key >= 0 {
            let keyed = keyed_factory_result(checker, source, owner, origin, node, literal_key, remaining);
            if keyed.file >= 0 { return keyed; }
        }
        let returned = declared_factory_result(checker, owner, origin, node);
        if returned.file >= 0 { return returned; }
    }
    let imported = imported_declared_value(checker, source, owner, callee_index, true, index);
    if imported.file >= 0 { return imported; }
    // A callable variable owns a signature inside its annotation, unlike a
    // function declaration whose annotation already denotes its result.
    let variable = imported_declared_value(checker, source, owner, callee_index, false);
    if variable.file >= 0 {
        let result = declared_signature_result(checker, source, owner, node, variable, remaining, true);
        if result.file >= 0 { return result; }
        let collection = infer_collection_result(checker, source, owner, node, variable, remaining);
        if collection.file >= 0 { return collection; }
    }
    if callee.kind != ExpressionKind.Leaf || callee.token.kind != TokenKind.Identifier ||
       !contains(checker.symbols, source[callee.token.start..callee.token.end]) { return DeclaredType {}; }
    if node.type_arguments == 0 && node.alternate == 1 && node.right >= 0 {
        let target = result_function_target(checker, source, expressions, owner, callee_index);
        let result = infer_wrapped_result(checker, source, owner, node, target, remaining);
        if result.file >= 0 { return result; }
    }
    let first, last, _ = expression_annotation(checker, source, checker.declarations, expressions, owner, index);
    return if first < last { DeclaredType { file: checker.file_id, syntax: Span { start: first, end: last },
                                              owner: checker.declaration_base + owner } } else { DeclaredType {} };
}

fn rest_array_element(checker: Checker&, source: const u8[:], owner: i64, index: i64) -> DeclaredType {
    let expressions = checker.expressions;
    let pattern, input = const_binding_source(checker, source, checker.declarations, expressions, owner, index);
    if pattern < 0 || expressions[pattern].kind != ExpressionKind.Array { return DeclaredType {}; }
    let name = expressions[index].token;
    var last = expressions[pattern].left;
    var skip = 0;
    while last >= 0 && expressions[last].right >= 0 {
        last = expressions[last].right;
        skip += 1;
    }
    if last < 0 || !spells(source, expressions[last].token, "...") { return DeclaredType {}; }
    let leaf = expressions[last].left;
    if leaf < 0 || expressions[leaf].kind != ExpressionKind.Leaf ||
       !spells(source, expressions[leaf].token, source[name.start..name.end]) { return DeclaredType {}; }

    let array = resolve_declared_type(checker, declared_value_type(checker, source, owner, input, 12));
    if array.file >= 0 && array.syntax.start < array.syntax.end {
        let nodes = declared_type_members(checker, array.file);
        let head .= nodes[array.syntax.start];
        if head.kind == TypeSyntaxKind.Tuple && head.base_end == array.syntax.end {
            return declared_tuple_element(checker, array, skip);
        }
    }
    let element = declared_array_annotation(checker, array);
    if element.file >= 0 { return element; }
    let root = ungroup(expressions, input);
    let value = if expressions[root].kind == ExpressionKind.Leaf {
        prior_variable_initializer(checker, source, expressions, owner, root, name.start, true)
    } else { root };
    if value >= 0 && expressions[value].kind == ExpressionKind.Array {
        let literal = literal_assignment_field(checker, source, value);
        if literal.array { return DeclaredType { file: checker.file_id, combined: literal.types }; }
    }
    return DeclaredType {};
}

fn declared_array_element(checker: Checker&, source: const u8[:], owner: i64, expression: i64) -> DeclaredType {
    let index = ungroup(checker.expressions, expression);
    if checker.expressions[index].kind == ExpressionKind.Leaf {
        let rest = rest_array_element(checker, source, owner, index);
        if rest.file >= 0 { return rest; }
    }
    let declared = resolve_declared_type(checker, declared_value_type(checker, source, owner, expression, 12));
    let item = declared_array_annotation(checker, nonnull_declared_type(checker, declared));
    if item.file >= 0 || declared.file >= 0 { return item; }
    return collected_effect_element(checker, source, owner, expression);
}

// A homogeneous tuple, including [T, ...T[]], has a single element view.
// Keep its declaring file and generic bindings for nested property access.
fn declared_tuple_element(checker: Checker&, view: DeclaredType, skip: i64 = -1) -> DeclaredType {
    let nodes = declared_type_members(checker, view.file);
    let source = declared_type_source(checker, view.file);
    var first = DeclaredType {};
    var at = view.syntax.start + 1;
    for _ in max(skip, 0) {
        if at >= view.syntax.end { return DeclaredType {}; }
        if nodes[at].rest { break; }
        at = nodes[at].end;
    }
    if skip >= 0 && at < view.syntax.end && view.file == checker.file_id && view.bindings < 0 {
        let types = tuple_element_type(checker, source, checker.declarations, nodes, at, view.syntax.end, nodes[at].token, true);
        if types != TYPE_UNKNOWN { return DeclaredType { file: view.file, combined: types }; }
    }
    while at < view.syntax.end {
        let entry .= nodes[at];
        if entry.kind != TypeSyntaxKind.TupleElement || entry.optional ||
           entry.end <= at + 1 || entry.end > view.syntax.end { return DeclaredType {}; }
        var element = declared_type_slice(view, at + 1, entry.end);
        if entry.rest {
            if nodes[entry.end - 1].kind == TypeSyntaxKind.ArraySuffix {
                element = declared_type_slice(view, at + 1, entry.end - 1);
            } else {
                element = declared_wrapper_argument(checker, element, "Array");
            }
        }
        if element.file < 0 || element.syntax.start + 1 != element.syntax.end ||
           nodes[element.syntax.start].kind != TypeSyntaxKind.Name || nodes[element.syntax.start].keyof {
            return DeclaredType {};
        }
        if first.file < 0 { first = element; }
        else {
            let name = nodes[element.syntax.start].token;
            if !spells(source, nodes[first.syntax.start].token, source[name.start..name.end]) { return DeclaredType {}; }
        }
        at = entry.end;
    }
    return first;
}

fn declared_array_annotation(checker: Checker&, input: DeclaredType) -> DeclaredType {
    let view = resolve_declared_type(checker, input);
    if view.array { return DeclaredType { file: view.file, combined: view.combined }; }
    if view.file < 0 || view.syntax.start >= view.syntax.end { return DeclaredType {}; }
    let syntax = declared_type_members(checker, view.file);
    let node .= syntax[view.syntax.start];
    if node.end < view.syntax.end || node.keyof || node.intersection { return DeclaredType {}; }
    let last = view.syntax.end - 1;
    if node.base_end <= last && syntax[last].kind == TypeSyntaxKind.ArraySuffix {
        return declared_type_slice(view, view.syntax.start, last);
    }
    if node.end != view.syntax.end { return DeclaredType {}; }
    if node.kind == TypeSyntaxKind.Tuple && node.base_end == node.end { return declared_tuple_element(checker, view); }
    let standard = declared_wrapper_argument(checker, view, "Array");
    return if standard.file >= 0 { standard } else { declared_wrapper_argument(checker, view, "ReadonlyArray") };
}

// A method reached through an imported factory can return a class declared
// in a different file. Retain the declaration and its bound type arguments
// when unwrapping the promise, even for an inferred mutable local.
fn awaited_class_instance(checker: Checker&, source: const u8[:], owner: i64, input: i64) -> DeclaredType {
    let expressions = checker.expressions;
    var index = ungroup(expressions, input);
    if expressions[index].kind == ExpressionKind.Leaf {
        let binding = local_reference(checker, index);
        if binding < 0 { return DeclaredType {}; }
        let local .= checker.locals[binding];
        if local.initializer < 0 || local.binding_source >= 0 || local.type_start < local.type_end ||
           local.initialization_end > expressions[index].token.start { return DeclaredType {}; }
        index = ungroup(expressions, local.initializer);
    }
    if expressions[index].kind != ExpressionKind.Unary || !spells(source, expressions[index].token, "await") {
        return DeclaredType {};
    }
    let instance = resolve_declared_type(checker, declared_value_type(checker, source, owner, index, 12));
    if instance.nominal && instance.owner >= 0 && checker.all_declarations[instance.owner].class_declaration {
        return instance;
    }
    return DeclaredType {};
}

fn declared_primitive_type(checker: Checker&, input: DeclaredType) -> u8 {
    let view = resolve_declared_type(checker, input);
    if !view.array && view.combined != TYPE_UNKNOWN { return view.combined; }
    // A class's syntax span may contain only the type argument of its base.
    // That argument describes the heritage, not the instance.
    if view.file < 0 || view.nominal || view.syntax.start >= view.syntax.end { return TYPE_UNKNOWN; }
    let syntax = declared_type_members(checker, view.file);
    let source = declared_type_source(checker, view.file);
    if view.syntax.end == view.syntax.start + 1 && syntax[view.syntax.start].kind == TypeSyntaxKind.Name &&
       !syntax[view.syntax.start].keyof {
        return annotation_member_type(source, syntax[view.syntax.start].token);
    }
    return ambient_primitive_type(source, syntax, view.syntax.start, view.syntax.end);
}

// Select a parameter tuple from a conditional on callability. Only an
// unrestricted rest signature can establish the positive branch here.
fn declared_parameter_tuple(checker: Checker&, input: DeclaredType) -> DeclaredType {
    var view = resolve_declared_type(checker, input);
    for _ in 4 {
        if view.file < 0 || view.nominal || view.syntax.start >= view.syntax.end { break; }
        let nodes = declared_type_members(checker, view.file);
        let head .= nodes[view.syntax.start];
        if head.end >= view.syntax.end || head.end <= view.syntax.start { break; }
        let test .= nodes[head.end];
        if test.kind != TypeSyntaxKind.Conditional || test.end != view.syntax.end { break; }
        let subject = resolve_declared_type(checker, declared_type_slice(view, view.syntax.start, head.end));
        if subject.file < 0 { break; }
        if subject.callback_expression < 0 && subject.callback_declaration < 0 {
            if subject.nominal || subject.syntax.start >= subject.syntax.end { break; }
            let value .= declared_type_members(checker, subject.file)[subject.syntax.start];
            if value.kind != TypeSyntaxKind.Function || value.base_end != subject.syntax.end ||
               spells(declared_type_source(checker, subject.file), value.token, "new") { break; }
        }
        let constraint = resolve_declared_type(checker, declared_type_slice(view, head.end + 1, test.base_end));
        if constraint.file < 0 || constraint.syntax.start >= constraint.syntax.end { break; }
        let pattern = declared_type_members(checker, constraint.file);
        let start = constraint.syntax.start;
        let signature .= pattern[start];
        if signature.kind != TypeSyntaxKind.Function || signature.end != constraint.syntax.end { break; }
        let text = declared_type_source(checker, constraint.file);
        if spells(text, signature.token, "new") {
            view = resolve_declared_type(checker, declared_type_slice(view, test.arguments, test.end));
        } else {
            if !accepts_any_callback(checker, constraint) { break; }
            view = resolve_declared_type(checker, declared_type_slice(view, test.base_end, test.arguments));
        }
    }
    return view;
}

// Parameters<F> preserves the names and optionality of a finite signature.
// A rest parameter can supply further positions, so it has no fixed bound.
fn check_parameter_tuple_pattern(checker: Checker&, source: const u8[:], path: const u8[:], formal: i64, first: i64) {
    let input = declared_parameter_tuple(checker, declared_callback_type(checker, formal));
    let argument = resolve_declared_type(checker, declared_wrapper_argument(checker, input, "Parameters"));
    if argument.file < 0 { return; }
    let inferred = argument.callback_expression >= 0;
    let declaration = argument.callback_declaration;
    var view = argument;
    view.callback_declaration = -1;
    var next = -1;
    var end = -1;
    if inferred {
        next = checker.expressions[argument.callback_expression].right;
    } else if declaration >= 0 {
        let method .= checker.all_declarations[declaration];
        let base = checker.parsed_files[view.file].parameters.start;
        next = base + method.parameter_start;
        end = base + method.parameter_end;
    } else {
        let callable, signature = declared_callable_type(checker, argument);
        if callable.file < 0 || signature.generic_count > 0 { return; }
        view = callable;
        next = signature.parameters.start;
        end = signature.parameters.end;
    }
    let text = declared_type_source(checker, view.file);
    let members = declared_type_members(checker, view.file);
    var display = Diagnostics {};
    display.text.push('[');
    var length = 0;
    var slot = first;
    while next >= 0 && next != end {
        if slot < 0 { return; }
        let name = if inferred { checker.expressions[next].token }
                   else if declaration >= 0 { checker.all_parameters[next].name }
                   else { members[next].token };
        if name.kind != TokenKind.Identifier { return; }
        var optional = false;
        var element = view;
        if inferred {
            let item .= checker.expressions[next];
            if item.rest || item.binding >= 0 || item.default_value >= 0 { return; }
            optional = item.optional;
            element = DeclaredType { file: view.file, owner: view.owner, syntax: Span { start: item.left, end: item.alternate } };
            next = item.right;
        } else if declaration >= 0 {
            let item .= checker.all_parameters[next];
            optional = item.optional || item.default_value >= 0;
            element = declared_type_slice(view, item.type_start, item.type_end);
            next += 1;
        } else {
            let item .= members[next];
            if item.rest || item.end <= next || item.end > end { return; }
            optional = item.optional;
            element = declared_type_slice(view, next + 1, item.end);
            next = item.end;
        }
        if spells(text, name, "this") { continue; }
        if element.syntax.start < 0 || element.syntax.start + 1 != element.syntax.end { return; }
        let types = primitive_type(text, members[element.syntax.start].token);
        if types == TYPE_UNKNOWN { return; }
        if length > 0 { display.text.append(", "); }
        append_token(text, name, display.text);
        display.text.append(if optional { "?: " } else { ": " });
        append_type(display, types);
        if optional && checker.strict_null_checks && types != TYPE_UNDEFINED { display.text.append(" | undefined"); }
        length += 1;
        slot = checker.expressions[slot].right;
    }
    if slot < 0 { return; }
    display.text.push(']');
    report_tuple_pattern_bounds(checker, source, path, first, length, display);
}

// Preserve the declaring file and substitutions when a callback reads an
// individual tuple slot, either by index or through a binding pattern.
fn declared_tuple_slot(checker: Checker&, input: DeclaredType, position: i64) -> DeclaredMember {
    var view = declared_parameter_tuple(checker, input);
    if position < 0 || view.file < 0 || view.nominal || view.syntax.start >= view.syntax.end { return DeclaredMember {}; }
    let node .= declared_type_members(checker, view.file)[view.syntax.start];
    if node.base_end != view.syntax.end || node.keyof { return DeclaredMember {}; }
    var start = view.syntax.start + 1;
    var end = view.syntax.end;
    if node.kind != TypeSyntaxKind.Tuple {
        let argument = resolve_declared_type(checker, declared_wrapper_argument(checker, view, "Parameters"));
        if argument.file < 0 { return DeclaredMember {}; }
        if argument.callback_expression >= 0 {
            var parameter = checker.expressions[argument.callback_expression].right;
            var ordinal = 0;
            while parameter >= 0 {
                let item .= checker.expressions[parameter];
                if item.rest { return DeclaredMember {}; }
                if ordinal == position {
                    let slot = DeclaredType { file: argument.file, syntax: Span { start: item.left, end: item.alternate },
                                              owner: argument.owner };
                    return DeclaredMember { annotation: slot, optional: item.optional || item.default_value >= 0 };
                }
                parameter = item.right;
                ordinal += 1;
            }
            return DeclaredMember { annotation: DeclaredType { file: argument.file, combined: TYPE_UNDEFINED } };
        }
        if argument.callback_declaration >= 0 {
            let method .= checker.all_declarations[argument.callback_declaration];
            let base = checker.parsed_files[argument.file].parameters.start;
            let source = declared_type_source(checker, argument.file);
            var ordinal = 0;
            var annotation = argument;
            annotation.callback_declaration = -1;
            for &item in checker.all_parameters[base + method.parameter_start..base + method.parameter_end] {
                if spells(source, item.name, "this") { continue; }
                if ordinal == position {
                    return DeclaredMember { annotation: declared_type_slice(annotation, item.type_start, item.type_end),
                                            optional: item.optional || item.default_value >= 0 };
                }
                ordinal += 1;
            }
            return DeclaredMember { annotation: DeclaredType { file: argument.file, combined: TYPE_UNDEFINED } };
        }
        let callable, signature = declared_callable_type(checker, argument);
        if callable.file < 0 || signature.generic_count > 0 { return DeclaredMember {}; }
        view = callable;
        start = signature.parameters.start;
        end = signature.parameters.end;
    }
    let members = declared_type_members(checker, view.file);
    var index = start;
    var ordinal = 0;
    while index < end {
        let item .= members[index];
        if item.end <= index + 1 || item.end > end { break; }
        if item.kind == TypeSyntaxKind.SignatureParameter && spells(declared_type_source(checker, view.file), item.token, "this") {
            index = item.end;
            continue;
        }
        let element = declared_type_slice(view, index + 1, item.end);
        if item.rest {
            if item.end != end { break; }
            return DeclaredMember { annotation: declared_array_annotation(checker, element) };
        }
        if ordinal == position { return DeclaredMember { annotation: element, optional: item.optional }; }
        ordinal += 1;
        index = item.end;
    }
    if index == end && node.kind != TypeSyntaxKind.Tuple {
        return DeclaredMember { annotation: DeclaredType { file: view.file, combined: TYPE_UNDEFINED } };
    }
    return DeclaredMember {};
}

fn declared_binding(checker: Checker&, source: const u8[:], binding: i64, name: const u8[:],
                    input: DeclaredType) -> DeclaredMember, i64 {
    let expressions = checker.expressions;
    var member = DeclaredMember { annotation: input };
    var target = binding;
    while target >= 0 && member.annotation.file >= 0 {
        let pattern .= expressions[target];
        if pattern.kind == ExpressionKind.Leaf { return member, -1; }
        if pattern.kind == ExpressionKind.BindingDefault && expressions[pattern.left].kind == ExpressionKind.Leaf {
            return member, pattern.right;
        }
        let array = pattern.kind == ExpressionKind.Array;
        if (!array && pattern.kind != ExpressionKind.Object) || member.optional { break; }
        var field = pattern.left;
        var position = 0;
        target = -1;
        while field >= 0 {
            let item .= expressions[field];
            if array && spells(source, item.token, "...") { break; }
            if item.left >= 0 && (array || item.alternate < 0) && !spells(source, item.token, "...") &&
               binding_contains(source, expressions, item.left, name) {
                member = if array { declared_tuple_slot(checker, member.annotation, position) }
                         else { declared_member(checker, member.annotation, object_member_name(source, item.token), -1, 12) };
                target = item.left;
                break;
            }
            position += 1;
            field = item.right;
        }
    }
    return DeclaredMember {}, -1;
}

fn declared_callback_binding(checker: Checker&, source: const u8[:], formal: i64, name: const u8[:]) -> DeclaredType {
    let view = declared_callback_type(checker, formal);
    if view.file < 0 || checker.expressions[formal].binding < 0 { return view; }
    let member, fallback = declared_binding(checker, source, checker.expressions[formal].binding, name, view);
    return if !member.optional && fallback < 0 { member.annotation } else { DeclaredType {} };
}

fn declared_binding_type(checker: Checker&, source: const u8[:], formal: i64, name: const u8[:]) -> u8 {
    let view = declared_callback_type(checker, formal);
    if view.file < 0 { return TYPE_UNKNOWN; }
    let member, fallback = declared_binding(checker, source, checker.expressions[formal].binding, name, view);
    let types = declared_primitive_type(checker, member.annotation);
    let actual = if member.optional && checker.strict_null_checks && types != TYPE_UNKNOWN { types | TYPE_UNDEFINED } else { types };
    return if fallback >= 0 { binding_default_type(source, checker.expressions, fallback, actual) } else { actual };
}

// Published callback fields describe known reads. Retain the declared interface
// as well, so a missing property can be checked against the complete declaration.
fn retain_method_callback_interface(checker: Checker&, source: const u8[:], owner: i64,
                                    callee: const Expression&, slot: i64) -> bool {
    let fields = checker.imported_context_types[slot].properties;
    if fields.start >= fields.end || contains(checker.declared_callback_parameters, slot) { return false; }
    let receiver = imported_declared_value(checker, source, owner, callee.left, false);
    if receiver.file < 0 { return false; }
    let method = declared_member(checker, receiver, object_member_name(source, callee.token), 1, 12);
    let input = signature_argument(checker, method.annotation, 1, 0);
    let callback, signature = declared_callable_type(checker, input);
    let first = signature.parameters.start;
    if callback.file < 0 || signature.generic_count != 0 || first >= signature.parameters.end { return false; }
    let param .= declared_type_members(checker, callback.file)[first];
    if param.end != signature.parameters.end || param.rest || param.optional { return false; }
    let view = resolve_declared_type(checker, declared_type_slice(callback, first + 1, param.end));
    if !view.nominal || !checker.all_declarations[view.owner].interface_type { return false; }
    insert(checker.declared_callback_parameters, slot, remember_declared_type(checker, view));
    return true;
}

fn distinct_computed_field(checker: Checker&, file: i64, token: Token, name: const u8[:]) -> bool {
    let parsed .= checker.parsed_files[file];
    let text = declared_type_source(checker, file);
    if token.kind != TokenKind.Identifier || !scan_spells(text, token.end, "]") { return false; }
    for &decl in checker.all_declarations[parsed.declarations.start..parsed.declarations.end] {
        if decl.namespace_owner >= 0 || decl.class_member || decl.initializer < 0 ||
           !spells(text, decl.keyword, "const") || !spells(text, decl.name, text[token.start..token.end]) { continue; }
        let value .= checker.all_expressions[parsed.expressions.start + decl.initializer];
        return value.kind == ExpressionKind.Leaf && value.token.kind == TokenKind.String &&
               plain_discriminant_literal(text, value.token) && object_member_name(text, value.token) != name;
    }
    return false;
}

fn append_bound_callback_value(checker: Checker&, source: const u8[:], view: DeclaredType,
                               span: Span, display: Diagnostics&) -> bool {
    let nodes = checker.type_members;
    if span.start >= span.end { return false; }
    let part .= nodes[span.start];
    if part.kind != TypeSyntaxKind.Name || part.keyof || part.readonly_start >= 0 ||
       part.base_end != span.start + 1 || part.end != span.end { return false; }
    for i in part.base_end..part.end {
        if nodes[i].kind != TypeSyntaxKind.ArraySuffix { return false; }
    }
    let arg, _ = declared_generic_argument(checker, view, object_member_name(source, part.token));
    if arg.file < 0 { return false; }
    let kind = declared_primitive_type(checker, arg);
    if kind != TYPE_STRING && kind != TYPE_BOOLEAN && kind != TYPE_NUMBER { return false; }
    append_type(display, kind);
    for _ in part.base_end..part.end { display.text.append("[]"); }
    return true;
}

// Use the original syntax for member lookup, and the instantiated type
// arguments for the diagnostic shared by reads and assignments.
fn append_bound_callback_shape(checker: Checker&, source: const u8[:], view: DeclaredType, display: Diagnostics&) -> bool {
    if view.file != checker.file_id || view.nominal || view.bindings < 0 || view.syntax.start >= view.syntax.end { return false; }
    let nodes = checker.type_members;
    let part .= nodes[view.syntax.start];
    if part.kind == TypeSyntaxKind.Name && part.base_end < part.end {
        return append_bound_callback_value(checker, source, view, view.syntax, display);
    }
    if part.kind != TypeSyntaxKind.Object || part.base_end != view.syntax.end || part.keyof { return false; }
    var at = view.syntax.start + 1;
    display.text.push('{');
    while at < view.syntax.end {
        let field .= nodes[at];
        if field.kind != TypeSyntaxKind.ObjectProperty || field.token.kind != TokenKind.Identifier ||
           field.readonly_property || field.optional { return false; }
        display.text.push(' ');
        append_token(source, field.token, display.text);
        display.text.append(": ");
        if !append_bound_callback_value(checker, source, view, Span { start: at + 1, end: field.end }, display) { return false; }
        display.text.push(';');
        at = field.end;
    }
    display.text.append(" }");
    return at > view.syntax.start + 1;
}

fn append_mapped_key(source: const u8[:], offset: i32, display: Diagnostics&) {
    let token = scan(source, offset);
    display.text.push('"');
    for byte in object_member_name(source, token) {
        if byte == '"' { display.text.push('\\'); }
        display.text.push(byte);
    }
    display.text.push('"');
}

fn check_mapped_key_field(checker: Checker&, source: const u8[:], path: const u8[:],
                          formal: i64, token: Token, annotation: Span) -> bool {
    if formal < 0 || checker.declared_context_scopes == 0 { return false; }
    let view = declared_callback_type(checker, formal);
    if view.file != checker.file_id || view.syntax != annotation ||
       !((view.mapped_key >= 0 && annotation.start + 3 == annotation.end) ||
         (view.inferred_literal >= 0 && annotation.start + 5 == annotation.end)) { return false; }
    let field = checker.type_members[annotation.start + 1].token;
    let name = object_member_name(source, token);
    if name == object_member_name(source, field) || object_prototype_property(name) { return true; }
    var display = Diagnostics {};
    display.text.append("{ ");
    append_token(source, field, display.text);
    display.text.append(": ");
    if view.inferred_literal >= 0 {
        if !assignment_literal_text(source, scan(source, view.inferred_literal), display) { return false; }
    } else { append_mapped_key(source, view.mapped_key, display); }
    display.text.append("; }");
    missing_binding_member(checker, source, path, token, display.text);
    return true;
}

fn check_callback_interface_property(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                                     receiver: i64, token: Token) {
    let expressions = checker.expressions;
    let index = ungroup(expressions, receiver);
    let base .= expressions[index];
    if base.kind != ExpressionKind.Leaf || base.token.kind != TokenKind.Identifier || local_reference(checker, index) >= 0 { return; }
    let formal = arrow_parameter(checker, source, expressions, owner, source[base.token.start..base.token.end]);
    if formal < 0 || expressions[formal].binding >= 0 || expressions[formal].rest { return; }
    let input = declared_callback_type(checker, formal);
    let present = if input.bindings >= 0 { nonnull_declared_type(checker, input) } else { input };
    let view = resolve_declared_type(checker, present);
    if view.file < 0 || view.syntax.start >= view.syntax.end { return; }
    if (view.mapped_key >= 0 || view.inferred_literal >= 0) &&
       unrefined_object_receiver(checker, source, checker.declarations, expressions, owner, index) &&
       check_mapped_key_field(checker, source, path, formal, token, view.syntax) { return; }
    if !view.nominal {
        if view.file != checker.file_id { return; }
        let part .= checker.type_members[view.syntax.start];
        if view.syntax.start + 1 == view.syntax.end && !part.keyof &&
           (part.kind == TypeSyntaxKind.Query || (part.kind == TypeSyntaxKind.Name && spells(source, part.token, "symbol"))) {
            if part.kind == TypeSyntaxKind.Query {
                let local = get(checker.symbols, object_member_name(source, part.token));
                if local == null { return; }
                let declaration .= checker.declarations[local];
                if !declared_symbol_key(checker, checker.declaration_base + local) &&
                   (declaration.initializer < 0 || !spells(source, declaration.keyword, "const") ||
                    !symbol_factory(checker, source, local, declaration.initializer)) { return; }
            }
            let name = source[token.start..token.end];
            if object_prototype_property(name) || contains(checker.interface_heads, "Symbol") ||
               global_binding(checker, "Symbol").has_type { return; }
            let unique = part.kind == TypeSyntaxKind.Query || part.unique_symbol;
            let label = if unique { "unique symbol" } else { "symbol" };
            let description = (checker.libraries & LIB_SYMBOL_DESCRIPTION) != 0;
            if name == "description" && description { return; }
            seek_diagnostic(checker, source, token.start);
            if name == "description" {
                report_library_member(checker.diagnostics, path, checker.position, name, label, "es2019");
            } else {
                let members = if description { "description toString valueOf" } else { "toString valueOf" };
                report_missing_property(checker.diagnostics, path, checker.position, name, label, primitive_suggestion(name, members));
            }
            checker.failed = true;
            return;
        }
        if view.bindings >= 0 {
            var display = Diagnostics {};
            if append_bound_callback_shape(checker, source, view, display) {
                check_structural_member(checker, source, path, owner, receiver, view.syntax, token, display.text);
            }
            return;
        }
        if part.kind != TypeSyntaxKind.Object && part.base_end == part.end { return; }
        let named = view.owner >= 0 && checker.all_declarations[view.owner].alias &&
                    checker.all_declarations[view.owner].type_start == view.syntax.start &&
                    checker.all_declarations[view.owner].type_end == view.syntax.end;
        let alias = if named { checker.all_declarations[view.owner].name } else { token };
        check_structural_member(checker, source, path, owner, receiver, view.syntax, token,
                                if named { source[alias.start..alias.end] } else { "" });
        return;
    }
    let declaration .= checker.all_declarations[view.owner];
    if !declaration.interface_type || declaration.generic_count != 0 { return; }
    let name = object_member_name(source, token);
    if object_prototype_property(name) { return; }
    if !unrefined_object_receiver(checker, source, checker.declarations, expressions, owner, index) {
        // Removing null alone retains the interface. An in, instanceof or
        // predicate guard can also introduce properties that it lacks.
        if input.syntax == present.syntax { return; }
        let slot = saved_flow_slot(checker, source, checker.declarations[owner], expressions, index);
        if slot < 0 { return; }
        let fact = flow_at(checker, slot, index);
        if fact.value < 0 || fact.discriminant >= 0 || fact.guarded_members || fact.class_origin >= 0 { return; }
        let flow .= checker.flow_values[fact.value];
        if flow.kind != FlowValueKind.Narrow || flow.instance_constructor != -1 || flow.guarded_key >= 0 ||
           flow.interface_guard != -1 || flow.right >= 0 { return; }
    }
    let text = declared_type_source(checker, view.file);
    let nodes = declared_type_members(checker, view.file);
    var at = view.syntax.start;
    var best = (name.len * 2 / 5 + 1) * 10;
    var suggestion = -1;
    while at < view.syntax.end {
        let field .= nodes[at];
        if field.kind == TypeSyntaxKind.ComputedProperty && distinct_computed_field(checker, view.file, field.token, name) {
            at = field.end;
            continue;
        }
        if field.kind != TypeSyntaxKind.ObjectProperty { return; }
        let key = object_member_name(text, field.token);
        if key == name { return; }
        let distance = property_spelling_distance(name, key, best);
        if distance < best { best = distance; suggestion = at; }
        at = field.end;
    }
    seek_diagnostic(checker, source, token.start);
    report_missing_property(checker.diagnostics, path, checker.position, name,
        text[declaration.name.start..declaration.name.end], if suggestion >= 0 { object_member_name(text, nodes[suggestion].token) } else { "" });
    checker.failed = true;
}

recursive fn declared_contextual_property(checker: Checker&, source: const u8[:], owner: i64, index: i64, remaining: i64) -> DeclaredMember {
    if remaining <= 0 { return DeclaredMember {}; }
    let expressions = checker.expressions;
    let expression .= expressions[index];
    let root = ungroup(expressions, expression.left);
    let receiver .= expressions[root];
    let key = member_key(expressions, index, true);
    if key.kind == TokenKind.End { return DeclaredMember {}; }
    var view = DeclaredType {};
    if receiver.kind == ExpressionKind.Leaf && receiver.token.kind == TokenKind.Identifier && local_reference(checker, root) < 0 {
        let name = source[receiver.token.start..receiver.token.end];
        view = declared_callback_binding(checker, source, arrow_parameter(checker, source, expressions, owner, name), name);
    } else if receiver.kind == ExpressionKind.Property || receiver.kind == ExpressionKind.Element {
        let parent = declared_contextual_property(checker, source, owner, root, remaining - 1);
        if parent.optional && checker.strict_null_checks { return DeclaredMember {}; }
        view = parent.annotation;
    }
    if expression.kind == ExpressionKind.Element && view.file >= 0 {
        let item = declared_tuple_slot(checker, view, tuple_index_position(source, key));
        if item.annotation.file >= 0 { return item; }
    }
    return declared_member(checker, view, object_member_name(source, key), -1, remaining - 1);
}

fn remember_declared_type(checker: Checker&, view: DeclaredType) -> i32 {
    if view.file < 0 { return -1; }
    let index = checker.declared_types.len as i32;
    checker.declared_types.push(view);
    return index;
}

fn ambient_class_view(checker: Checker&, origin: i64, caller: DeclaredType, types: Span,
                      factory: i64 = -1) -> DeclaredType {
    let file = declaration_source_index(checker, origin, true);
    if file < 0 { return DeclaredType {}; }
    let members = declared_type_members(checker, file);
    let start = origin - checker.parsed_files[file].members.start;
    let view = DeclaredType { file: file, syntax: Span { start: start, end: members[start].end } };
    if members[start].arguments == 0 { return view; }
    if factory < 0 { return instantiate_declared_signature(checker, view, caller, types); }
    let function = declared_type_slice(view, factory, members[factory].end);
    let bound = instantiate_declared_signature(checker, function, caller, types);
    let returned = members[factory].base_end;
    let source = declared_type_source(checker, file);
    if bound.file < 0 || !spells(source, members[returned].token, object_member_name(source, members[start].token)) { return view; }
    return instantiate_declared_signature(checker, view, bound, Span { start: returned + 1, end: members[returned].end });
}

recursive fn ambient_receiver_type(checker: Checker&, source: const u8[:], owner: i64, index: i64,
                                   view: DeclaredType, remaining: i64 = 8) -> DeclaredType {
    if remaining <= 0 { return DeclaredType {}; }
    if view.file == checker.file_id && view.syntax.start < view.syntax.end {
        let node .= checker.type_members[view.syntax.start];
        if node.keyof || node.base_end != view.syntax.end { return DeclaredType {}; }
        let name = source[node.token.start..node.token.end];
        if node.kind == TypeSyntaxKind.Name {
            let formal = declared_type_parameter(checker, view, name, view.owner);
            if formal >= 0 {
                let constraint = declared_type_slice(view, formal + 1, checker.type_members[formal].base_end);
                if constraint.file < 0 { return DeclaredType {}; }
                return ambient_receiver_type(checker, source, owner, index, constraint, remaining - 1);
            }
        }
        let binding = get(checker.imports, name);
        if binding == null || local_type_alias(checker, name, node.token.start) >= 0 { return DeclaredType {}; }
        var first = view.syntax.start + 1;
        if node.kind == TypeSyntaxKind.Qualified {
            while first < view.syntax.end && checker.type_members[first].kind == TypeSyntaxKind.QueryProperty { first += 1; }
            let scope = Span { start: binding.namespace_start, end: binding.namespace_end };
            let member, found .= qualified_namespace_member(checker, source, checker.type_members, scope, view.syntax.start + 1, first);
            if found && member.has_type {
                return ambient_class_view(checker, member.ambient_instance, view, Span { start: first, end: view.syntax.end });
            }
        } else if (node.kind == TypeSyntaxKind.Name || node.kind == TypeSyntaxKind.Generic) && binding.member.has_type {
            return ambient_class_view(checker, binding.member.ambient_instance, view, Span { start: first, end: view.syntax.end });
        }
        return DeclaredType {};
    }
    let expressions = checker.expressions;
    var at = ungroup(expressions, index);
    while expressions[at].kind == ExpressionKind.Leaf {
        let initializer = prior_const_initializer(checker, source, expressions, owner, at, expressions[at].token.start);
        if initializer < 0 { return DeclaredType {}; }
        at = ungroup(expressions, initializer);
    }
    let call .= expressions[at];
    if call.kind != ExpressionKind.Call { return DeclaredType {}; }
    let member = imported_value_member(checker, source, checker.declarations, expressions, owner, call.left);
    if member.ambient_instance < 0 && !call.construct {
        let argument, invoked = inferred_generic_argument(checker, source, checker.declarations, expressions, owner, call);
        if argument >= 0 && !invoked {
            let argument_type = declared_value_type(checker, source, owner, argument, remaining - 1);
            return ambient_receiver_type(checker, source, owner, argument, argument_type, remaining - 1);
        }
    }
    if member.ambient_instance < 0 || member.construct_only != call.construct { return DeclaredType {}; }
    var factory = member.ambient_factory;
    if factory >= 0 && member.ambient_overloads.start >= 0 && checker.all_type_members[member.ambient_instance].arguments > 0 {
        let selected = matching_ambient_overload(checker, source, expressions, call, member.ambient_overloads);
        if selected >= 0 { factory = checker.call_overloads[selected].ambient_factory; }
    }
    let caller = DeclaredType { file: checker.file_id, owner: checker.declaration_base + owner };
    return ambient_class_view(checker, member.ambient_instance, caller, Span { start: call.type_start, end: call.type_end }, factory);
}

fn ambient_method_argument(checker: Checker&, view: DeclaredType, name: const u8[:], arity: i64,
                           key: i64, position: i64) -> DeclaredType {
    let file = view.file;
    if file < 0 { return DeclaredType {}; }
    let parsed .= checker.parsed_files[file];
    let source = declared_type_source(checker, file);
    let members = declared_type_members(checker, file);
    let start = view.syntax.start;
    var at = start + 1;
    while at < members[start].end {
        let method .= members[at];
        at = max(at + 1, method.end);
        if method.kind != TypeSyntaxKind.AmbientClassMember || method.ambient_static || method.base_end < 0 ||
           method.arguments > 0 || object_member_name(source, method.token) != name { continue; }
        let parameters = checker.all_parameters[parsed.parameters.start + method.base_end..parsed.parameters.start + method.argument_end];
        let first = if parameters.len > 0 && spells(source, parameters[0].name, "this") { 1 } else { 0 };
        if position + first >= parameters.len || arity + first > parameters.len ||
           !matches_overload_key(checker, file, parameters[first].type_start, parameters[first].type_end, key) { continue; }
        var fits = true;
        for &extra in parameters[arity + first..] {
            if !extra.optional && !extra.rest { fits = false; }
        }
        if !fits { continue; }
        let parameter .= parameters[first + position];
        let input = declared_type_slice(view, parameter.type_start, parameter.type_end);
        return ambient_listener_type(checker, input);
    }
    return DeclaredType {};
}

// For map<U>(fn: (value: T) => U): Container<U>, keep the method's U
// separate from the receiver's T when instantiating the next receiver.
fn infer_callback_method_result(checker: Checker&, method: DeclaredType, input: DeclaredType,
                                caller: DeclaredType, callback: i64) -> DeclaredType {
    let signature = declared_signature_annotation(checker, method);
    if signature.generic_count != 1 { return DeclaredType {}; }
    let nodes = declared_type_members(checker, method.file);
    let text = declared_type_source(checker, method.file);
    let formal = signature.generics.start;
    let name = nodes[formal].token;
    if nodes[formal].end != formal + 1 || nodes[input.syntax.start].kind != TypeSyntaxKind.Function { return DeclaredType {}; }
    var dependent = false;
    for &part in nodes[signature.returns.start..signature.returns.end] {
        if part.kind == TypeSyntaxKind.Name && spells(text, part.token, text[name.start..name.end]) { dependent = true; break; }
    }
    if !dependent { return declared_type_slice(method, signature.returns.start, signature.returns.end); }
    let fn_type = declared_signature_annotation(checker, input);
    let result = fn_type.returns;
    if result.start + 1 != result.end || nodes[result.start].kind != TypeSyntaxKind.Name ||
       !spells(text, nodes[result.start].token, text[name.start..name.end]) { return DeclaredType {}; }
    let expressions = checker.expressions;
    let arrow .= expressions[callback];
    if arrow.generator || (arrow.async_function && arrow.type_start >= arrow.type_end) { return DeclaredType {}; }
    let source = declared_type_source(checker, caller.file);
    let annotation = arrow_return_annotation(checker, source, expressions, arrow);
    var actual = declared_type_slice(caller, annotation.start, annotation.end);
    if actual.file < 0 {
        let primitive = simple_arrow_result(checker, source, arrow);
        if primitive != TYPE_UNKNOWN {
            actual = DeclaredType { file: caller.file, combined: primitive };
        } else if arrow.right >= 0 && fn_type.parameters.start < fn_type.parameters.end {
            let returned = sole_return_expression(checker, arrow);
            if returned < 0 { return DeclaredType {}; }
            let body .= expressions[ungroup(expressions, returned)];
            let first .= expressions[arrow.right];
            let parameter .= nodes[fn_type.parameters.start];
            if first.binding < 0 && !first.rest && first.default_value < 0 && !parameter.rest && !parameter.optional {
                let value = declared_type_slice(input, fn_type.parameters.start + 1, parameter.end);
                let key = source[first.token.start..first.token.end];
                if body.kind == ExpressionKind.Leaf && spells(source, body.token, key) {
                    actual = value;
                } else if first.left == first.alternate && (body.kind == ExpressionKind.Property ||
                          (body.kind == ExpressionKind.Call && !body.construct && !body.optional && body.alternate == 0 &&
                           body.type_arguments == 0)) {
                    let member .= expressions[ungroup(expressions, if body.kind == ExpressionKind.Call { body.left } else { returned })];
                    if member.kind == ExpressionKind.Property && !member.optional {
                        let base .= expressions[ungroup(expressions, member.left)];
                        if base.kind == ExpressionKind.Leaf && spells(source, base.token, key) {
                            let kind = declared_primitive_type(checker, value);
                            if kind == TYPE_STRING && body.kind == ExpressionKind.Property && spells(source, member.token, "length") {
                                actual = DeclaredType { file: caller.file, combined: TYPE_NUMBER };
                            } else if (kind == TYPE_STRING || kind == TYPE_NUMBER || kind == TYPE_BOOLEAN) &&
                                      body.kind == ExpressionKind.Call && spells(source, member.token, "toString") {
                                actual = DeclaredType { file: caller.file, combined: TYPE_STRING };
                            }
                        }
                    }
                }
            }
        }
    }
    if actual.file < 0 { return DeclaredType {}; }
    var bound = method;
    bound.signature = method.syntax.start;
    checker.declared_type_bindings.push(DeclaredTypeBinding {
        owner: -2 - checker.parsed_files[method.file].members.start - formal,
        name: name, argument: actual, previous: bound.bindings,
    });
    bound.bindings = checker.declared_type_bindings.len - 1;
    return declared_type_slice(bound, signature.returns.start, signature.returns.end);
}

// For an overloaded method, the first applicable signature supplies context
// to an arrow argument. A preceding scalar overload cannot take the arrow,
// but an any or unknown parameter can and must stop the search.
fn callback_method_type(checker: Checker&, receiver: DeclaredType, name: const u8[:],
                        owner: i64, call: const Expression&, position: i64, key: i64 = -1, callback: i64 = -1) -> DeclaredType {
    let view = resolve_declared_type(checker, receiver);
    if view.file < 0 || view.syntax.start >= view.syntax.end { return DeclaredType {}; }
    let nodes = declared_type_members(checker, view.file);
    let source = declared_type_source(checker, view.file);
    let interface = view.nominal && checker.all_declarations[view.owner].interface_type;
    let root .= nodes[view.syntax.start];
    if !interface && (root.kind != TypeSyntaxKind.Object || root.end != view.syntax.end) { return DeclaredType {}; }
    let caller = DeclaredType { file: checker.file_id, owner: checker.declaration_base + owner };
    var at = view.syntax.start + (if interface { 0 } else { 1 });
    while at < view.syntax.end {
        let field .= nodes[at];
        let first = at + 1;
        at = field.end;
        if field.kind != TypeSyntaxKind.ObjectProperty || field.object_accessor != 0 ||
           object_member_name(source, field.token) != name || first >= at { continue; }
        let method = declared_type_slice(view, first, at);
        let marker .= nodes[first];
        if marker.kind != TypeSyntaxKind.Function && marker.kind != TypeSyntaxKind.GenericFunction { return DeclaredType {}; }
        if marker.arguments < call.type_arguments || !declared_signature_fits(checker, method, call.alternate, key) { continue; }
        let arg = signature_argument(checker, method, call.alternate, position, caller,
                                     Span { start: call.type_start, end: call.type_end });
        if arg.file < 0 || arg.syntax.start >= arg.syntax.end { return DeclaredType {}; }
        let parameter .= nodes[arg.syntax.start];
        if parameter.kind == TypeSyntaxKind.Name && parameter.end == arg.syntax.end &&
           annotation_member_type(source, parameter.token) != TYPE_UNKNOWN { continue; }
        if callback >= 0 {
            let result = infer_callback_method_result(checker, method, arg, caller, callback);
            if result.file >= 0 { return result; }
            continue;
        }
        return arg;
    }
    return DeclaredType {};
}

// Identical parameter text in two aliases can refer to different types.
// If a non-predicate overload precedes the guard, require the same bindings
// before using the guard's inputs in its place.
fn matching_predicate_inputs(checker: Checker&, source: const u8[:], left: DeclaredType, right: DeclaredType) -> bool {
    if !equivalent_declared_syntax(checker, left, right) { return false; }
    for &node in checker.type_members[left.syntax.start..left.syntax.end] {
        if node.kind != TypeSyntaxKind.Name { continue; }
        let name = source[node.token.start..node.token.end];
        let a, first = declared_generic_argument(checker, left, name);
        let b, second = declared_generic_argument(checker, right, name);
        if first != second || (first && (a.file < 0 || !equivalent_declared_syntax(checker, a, b))) { return false; }
    }
    return true;
}

// The contextual receiver must be the same method type parameter as the
// sibling argument, including when a callback alias renames that parameter.
fn callback_receiver_parameter(checker: Checker&, source: const u8[:], method: i64,
                               callable: DeclaredType, slot: i64, sibling: Span) -> bool {
    let nodes = checker.type_members;
    let declaration .= checker.all_declarations[method];
    let generics = Span { start: declaration.generic_start, end: declaration.generic_end };
    let expected = type_parameter_index(source, nodes, generics, sibling);
    if expected < 0 || nodes[slot].end != slot + 2 { return false; }
    var receiver = Span { start: slot + 1, end: slot + 2 };
    if callable.owner != method {
        let token = nodes[slot + 1].token;
        let argument, found = declared_generic_argument(checker, callable, source[token.start..token.end]);
        if !found || argument.file != checker.file_id || argument.owner != method { return false; }
        receiver = argument.syntax;
    }
    return type_parameter_index(source, nodes, generics, receiver) == expected;
}

// Recover callback context without selecting a return type for the call.
fn predicate_method_callback(checker: Checker&, source: const u8[:], owner: i64, callee: const Expression&,
                             call: const Expression&, node: Expression) -> DeclaredType {
    if owner < 0 || callee.kind != ExpressionKind.Property || callee.optional || call.optional || call.type_arguments != 0 ||
       node.type_start >= node.type_end || node.right < 0 || !spells(source, node.token, "function") ||
       spells(source, checker.expressions[node.right].token, "this") { return DeclaredType {}; }
    let predicate .= checker.type_members[node.type_start];
    if predicate.kind != TypeSyntaxKind.Predicate || predicate.assertion_predicate { return DeclaredType {}; }
    let subject = expression_predicate_argument(source, checker.expressions, node, predicate.token);
    if subject < 0 || call.alternate != 2 { return DeclaredType {}; }
    let literal = pipeline_argument(checker.expressions, call, 1);
    if literal < 0 || checker.expressions[literal].kind != ExpressionKind.Object ||
       checker.expressions[literal].object_spread { return DeclaredType {}; }
    let receiver = declared_value_type(checker, source, owner, callee.left, 12);
    let view = resolve_declared_type(checker, receiver);
    if view.file != checker.file_id || !view.nominal || view.owner < 0 { return DeclaredType {}; }
    let declaration .= checker.all_declarations[view.owner];
    if !declaration.class_declaration || !declaration.ambient { return DeclaredType {}; }
    let name = object_member_name(source, callee.token);
    var inputs = DeclaredType {};
    var selected = DeclaredType {};
    for index in view.owner + 1..view.owner + 1 + declaration.class_member_count {
        let method .= checker.all_declarations[index];
        if method.static_member || method.computed_key >= 0 || !method.function_declaration || method.accessor != 0 ||
           object_member_name(source, method.name) != name { continue; }
        let parameters = checker.parameters[method.parameter_start..method.parameter_end];
        let first = if parameters.len > 0 && spells(source, parameters[0].name, "this") { 1 } else { 0 };
        if call.alternate < max(0, method.minimum_arguments - first) ||
           (!method.rest_parameter && call.alternate > parameters.len - first) { continue; }
        if first + 1 >= parameters.len || parameters[first].rest || parameters[first + 1].rest { return DeclaredType {}; }
        let parameter .= parameters[first];
        var annotation = declared_type_slice(view, parameter.type_start, parameter.type_end);
        if annotation.file < 0 { return DeclaredType {}; }
        annotation.owner = index;
        annotation.enclosing = view.owner;
        let callable, signature = declared_callable_type(checker, annotation);
        if callable.file != checker.file_id || signature.generic_count != 0 || signature.returns.start >= signature.returns.end ||
           signature.parameters.start >= signature.parameters.end ||
           !spells(source, checker.type_members[signature.parameters.start].token, "this") { return DeclaredType {}; }
        let sibling .= parameters[first + 1];
        if !callback_receiver_parameter(checker, source, index, callable, signature.parameters.start,
                                        Span { start: sibling.type_start, end: sibling.type_end }) { return DeclaredType {}; }
        let current = declared_type_slice(callable, signature.parameters.start, signature.parameters.end);
        if inputs.file >= 0 && selected.file < 0 && !matching_predicate_inputs(checker, source, inputs, current) {
            return DeclaredType {};
        }
        inputs = current;
        let result .= checker.type_members[signature.returns.start];
        if result.kind != TypeSyntaxKind.Predicate { continue; }
        if result.assertion_predicate || result.arguments != subject + 1 || selected.file >= 0 { return DeclaredType {}; }
        selected = callable;
    }
    return selected;
}

fn contextual_method_argument(checker: Checker&, source: const u8[:], owner: i64, callee: i64, call: const Expression&,
                              position: i64, arrow: bool) -> DeclaredType {
    let expressions = checker.expressions;
    let property = member_key(expressions, callee, true);
    if property.kind == TokenKind.End { return DeclaredType {}; }
    let receiver = declared_value_type(checker, source, owner, expressions[callee].left, 12);
    let name = object_member_name(source, property);
    var member = DeclaredMember {};
    if position > 0 && call.type_arguments == 0 {
        let key = overload_literal_input(checker, source, owner, pipeline_argument(expressions, call, 0));
        if key >= 0 && expressions[key].kind == ExpressionKind.Leaf && plain_discriminant_literal(source, expressions[key].token) {
            member = declared_member(checker, receiver, name, call.alternate, 12, key);
            if !member.present && checker.imports.count > 0 {
                let origin = ambient_receiver_type(checker, source, owner, expressions[callee].left, receiver);
                let argument = ambient_method_argument(checker, origin, name, call.alternate, key, position);
                if argument.file >= 0 { return argument; }
            }
            if arrow && !member.present && checker.global_namespaces.len > 0 {
                let parent = ambient_property_receiver(checker, source, expressions, owner, expressions[callee].left, 12);
                let method = resolve_ambient_property(checker, parent, name, false, 12, call.alternate, key);
                if method.file >= 0 {
                    let signature = DeclaredType { file: method.file, syntax: method.syntax };
                    let argument = signature_argument(checker, signature, call.alternate, position);
                    return ambient_listener_type(checker, argument, method.namespace_head);
                }
            }
            if member.method < 0 && member.annotation.file >= 0 {
                return signature_argument(checker, member.annotation, call.alternate, position);
            }
            if arrow && member.present && member.method < 0 && !member.ambiguous_parameters {
                return callback_method_type(checker, receiver, name, owner, call, position, key);
            }
        }
    }
    if !member.present { member = declared_member(checker, receiver, name, call.alternate, 12); }
    if member.ambiguous_parameters { return DeclaredType {}; }
    if arrow && member.present && member.method < 0 && member.annotation.file < 0 {
        return callback_method_type(checker, receiver, name, owner, call, position);
    }
    let file = declaration_source_index(checker, member.method);
    if file < 0 { return DeclaredType {}; }
    let parsed .= checker.parsed_files[file];
    let method .= checker.all_declarations[member.method];
    let parameters = checker.all_parameters[parsed.parameters.start + method.parameter_start..parsed.parameters.start + method.parameter_end];
    let text = declared_type_source(checker, file);
    let first = if parameters.len > 0 && spells(text, parameters[0].name, "this") { 1 } else { 0 };
    if position + first >= parameters.len || parameters[position + first].rest { return DeclaredType {}; }
    let param .= parameters[position + first];
    var annotation = member.annotation;
    annotation.file = file;
    annotation.syntax = Span { start: param.type_start, end: param.type_end };
    if annotation.syntax.start >= annotation.syntax.end { return DeclaredType {}; }
    let nodes = declared_type_members(checker, file);
    let root .= nodes[annotation.syntax.start];
    if root.kind == TypeSyntaxKind.Name && root.base_end == annotation.syntax.end {
        let name = text[root.token.start..root.token.end];
        let generic = declared_type_parameter(checker, annotation, name, member.method);
        if generic >= 0 {
            if call.type_arguments > 0 { return DeclaredType {}; }
            return declared_type_slice(annotation, generic + 1, nodes[generic].base_end);
        }
    }
    return annotation;
}

// Parameterless methods contribute no contextual parameters. For methods
// with one required primitive parameter we can compare that parameter to
// the callback declared on the other branch of the union.
fn builtin_callback_parameter(checker: Checker&, part: DeclaredType, text: const u8[:], token: Token,
                              name: const u8[:]) -> u8, bool {
    let primitive = annotation_member_type(text, token);
    let object = text[token.start..token.end];
    if primitive == TYPE_UNKNOWN {
        if !standard_assignment_object(object) || !standard_type(checker.libraries, object) ||
           declared_type_origin(checker, part.file, part.syntax.start, object) >= 0 { return TYPE_UNKNOWN, false; }
    } else if (primitive & (TYPE_STRING | TYPE_NUMBER | TYPE_BOOLEAN)) == 0 { return TYPE_UNKNOWN, false; }
    if name == "hasOwnProperty" || name == "propertyIsEnumerable" || name == "isPrototypeOf" { return TYPE_UNKNOWN, true; }
    if primitive == TYPE_STRING || object == "String" {
        if contains_sorted_name("at charAt charCodeAt codePointAt repeat", name) { return TYPE_NUMBER, true; }
        if contains_sorted_name("anchor fontcolor fontsize link", name) { return TYPE_STRING, true; }
        if contains_sorted_name("big blink bold fixed italics length small strike sub sup toLowerCase toUpperCase trim trimEnd trimLeft trimRight trimStart", name) {
            return TYPE_UNKNOWN, false;
        }
        return TYPE_UNKNOWN, contains_sorted_name(STRING_MEMBERS, name);
    }
    if primitive == TYPE_NUMBER || object == "Number" {
        return TYPE_UNKNOWN, name == "toString" || name == "toLocaleString" || contains_sorted_name(NUMBER_MEMBERS, name);
    }
    if object == "RegExp" {
        if name == "exec" || name == "test" { return TYPE_STRING, true; }
        return TYPE_UNKNOWN, name == "compile";
    }
    if object == "Date" && name.len >= 3 && name[..3] == "set" && contains_sorted_name(DATE_MEMBERS, name) {
        if name == "setTime" || name == "setDate" || name == "setUTCDate" || name == "setMilliseconds" ||
           name == "setUTCMilliseconds" { return TYPE_NUMBER, true; }
        return TYPE_UNKNOWN, true;
    }
    return TYPE_UNKNOWN, false;
}

// A named property takes precedence over an index signature in each constituent.
fn contextual_index_member(checker: Checker&, view: DeclaredType, name: const u8[:]) -> DeclaredType {
    if view.file < 0 || view.syntax.start >= view.syntax.end { return DeclaredType {}; }
    let nodes = declared_type_members(checker, view.file);
    let source = declared_type_source(checker, view.file);
    var i = view.syntax.start;
    if view.nominal {
        if !checker.all_declarations[view.owner].interface_type { return DeclaredType {}; }
    } else {
        if nodes[i].kind != TypeSyntaxKind.Object || nodes[i].base_end != view.syntax.end { return DeclaredType {}; }
        i += 1;
    }
    var fallback = DeclaredType {};
    while i < view.syntax.end {
        let field .= nodes[i];
        if field.kind == TypeSyntaxKind.IndexSignature && field.arguments == 1 {
            let keys = broad_index_keys(source, nodes, i + 1, field.base_end);
            let value = declared_type_slice(view, field.base_end, field.end);
            if keys & TYPE_NUMBER != 0 && decimal_index_name(name) { return value; }
            if keys & TYPE_STRING != 0 { fallback = value; }
        }
        i = field.end;
    }
    return fallback;
}

fn contextual_parameter_primitive(checker: Checker&, input: DeclaredType) -> u8 {
    let view = resolve_declared_type(checker, input);
    if view.file < 0 || view.nominal || view.array || view.syntax.start + 1 != view.syntax.end { return TYPE_UNKNOWN; }
    let node .= declared_type_members(checker, view.file)[view.syntax.start];
    if node.kind != TypeSyntaxKind.Name || node.keyof { return TYPE_UNKNOWN; }
    return primitive_type(declared_type_source(checker, view.file), node.token);
}

// Compare after binding interface type arguments. Return types need not agree.
fn matching_declared_callbacks(checker: Checker&, left: DeclaredType, right: DeclaredType) -> bool {
    let a, x = declared_callable_type(checker, contextual_callback_member(checker, left));
    let b, y = declared_callable_type(checker, contextual_callback_member(checker, right));
    if a.file < 0 || b.file < 0 || x.generic_count != 0 || y.generic_count != 0 { return false; }
    var i = x.parameters.start;
    var j = y.parameters.start;
    while i < x.parameters.end && j < y.parameters.end {
        let l = declared_type_members(checker, a.file)[i];
        let r = declared_type_members(checker, b.file)[j];
        if l.rest || r.rest || l.optional != r.optional ||
           spells(declared_type_source(checker, a.file), l.token, "this") ||
           spells(declared_type_source(checker, b.file), r.token, "this") { return false; }
        let t = contextual_parameter_primitive(checker, declared_type_slice(a, i + 1, l.end));
        if t == TYPE_UNKNOWN || t != contextual_parameter_primitive(checker, declared_type_slice(b, j + 1, r.end)) {
            return false;
        }
        i = l.end;
        j = r.end;
    }
    return i == x.parameters.end && j == y.parameters.end;
}

// Look up the value signature only for keys admitted by the mapped type.
// A keyof constraint on an inferred object includes the current property.
recursive fn mapped_context_key(checker: Checker&, source: const u8[:], view: DeclaredType,
                                keys: Span, name: const u8[:], depth: i64 = 6) -> bool {
    if depth == 0 { return false; }
    let nodes = checker.type_members;
    for index in keys.start..keys.end {
        let key .= nodes[index];
        if key.kind != TypeSyntaxKind.Name || key.end != index + 1 || key.intersection { return false; }
        let text = object_member_name(source, key.token);
        if key.token.kind == TokenKind.String || key.token.kind == TokenKind.Number {
            if !key.keyof && text == name { return true; }
            continue;
        }
        let parameter = declared_type_parameter(checker, view, text, view.owner);
        if key.keyof {
            if text == "any" || parameter >= 0 ||
               projected_key_constituent(checker, source, index, name, depth) == PropertyPresence.Present { return true; }
        } else if text == "string" || (text == "number" && numeric_index_name(name)) {
            return true;
        } else if parameter >= 0 && mapped_context_key(checker, source, view, parameter_constraint(checker, parameter), name, depth - 1) {
            return true;
        }
    }
    return false;
}

fn mapped_context_member(checker: Checker&, view: DeclaredType, name: const u8[:]) -> DeclaredType {
    if view.file != checker.file_id || view.nominal { return DeclaredType {}; }
    let source = declared_type_source(checker, view.file);
    let nodes = checker.type_members;
    let first = view.syntax.start;
    let end = view.syntax.end;
    if first + 3 >= end || nodes[first].kind != TypeSyntaxKind.Mapped || nodes[first].base_end != end ||
       nodes[first + 1].kind != TypeSyntaxKind.MappedKey { return DeclaredType {}; }
    var at = first + 2;
    while at + 1 < end {
        let key .= nodes[at];
        if key.kind != TypeSyntaxKind.Name || key.end != at + 1 { break; }
        at += 1;
        if scan_spells(source, key.token.end, "]") {
            if mapped_context_key(checker, source, view, Span { start: first + 2, end: at }, name) {
                // A bare mapped parameter needs the particular key literal as its type.
                // It cannot be resolved as an ordinary name in the enclosing scope.
                let parameter = object_member_name(source, nodes[first + 1].token);
                for index in at..end - 1 {
                    let field .= nodes[index];
                    if field.kind == TypeSyntaxKind.SignatureParameter && field.end == index + 2 &&
                       spells(source, nodes[index + 1].token, parameter) { return DeclaredType {}; }
                }
                return declared_type_slice(view, at, end);
            }
            break;
        }
        if !scan_spells(source, key.token.end, "|") { break; }
    }
    return DeclaredType {};
}

recursive fn contextual_declared_member(checker: Checker&, input: DeclaredType, name: const u8[:],
                                       callback: bool, indexed: bool&, remaining: i64 = 12) -> DeclaredType {
    if remaining <= 0 { return DeclaredType {}; }
    let view = resolve_declared_type(checker, input);
    if view.file < 0 || view.syntax.start >= view.syntax.end { return DeclaredType {}; }
    if !view.nominal {
        let partial = declared_wrapper_argument(checker, view, "Partial");
        if partial.file >= 0 && standard_type(checker.libraries, "Partial") {
            return contextual_declared_member(checker, partial, name, callback, indexed, remaining - 1);
        }
        let nodes = declared_type_members(checker, view.file);
        if callback && nodes[view.syntax.start].kind == TypeSyntaxKind.Mapped && nodes[view.syntax.start].end == view.syntax.end {
            return mapped_context_member(checker, view, name);
        }
        if nodes[view.syntax.start].end < view.syntax.end {
            var found = DeclaredType {};
            var constraint = TYPE_UNKNOWN;
            let union = !nodes[nodes[view.syntax.start].end].intersection;
            var index = view.syntax.start;
            while index < view.syntax.end {
                let node .= nodes[index];
                // An explicit any absorbs the other members of an intersection
                // or union, so there is no signature to contextually type a callback.
                let part = resolve_declared_type(checker, declared_type_slice(view, index, node.end));
                if part.file >= 0 && !part.nominal && part.syntax.start + 1 == part.syntax.end {
                    let text = declared_type_source(checker, part.file);
                    let token = declared_type_members(checker, part.file)[part.syntax.start].token;
                    if spells(text, token, "any") || (union && spells(text, token, "unknown")) { return DeclaredType {}; }
                    if union {
                        let types, competing = builtin_callback_parameter(checker, part, text, token, name);
                        if competing {
                            if types == TYPE_UNKNOWN || (constraint != TYPE_UNKNOWN && types != constraint) { return DeclaredType {}; }
                            constraint = types;
                        }
                    }
                }
                let before = checker.union_callback_targets.len;
                var child = contextual_declared_member(checker, part, name, callback, indexed, remaining - 1);
                // A competing index signature can also accept this object.
                // A named property from another branch is no longer unique.
                if union && !callback && child.file < 0 && contextual_index_member(checker, part, name).file >= 0 {
                    return DeclaredType {};
                }
                // In an intersection, {} adds no call signature to the
                // property's contextual type. Keep a callable sibling.
                if !union && callback && child.file >= 0 && !child.nominal &&
                   child.syntax.start + 1 == child.syntax.end &&
                   declared_type_members(checker, child.file)[child.syntax.start].kind == TypeSyntaxKind.Object {
                    index = node.end;
                    continue;
                }
                if union && callback {
                    if child.file < 0 {
                        if checker.union_callback_targets.len != before { return DeclaredType {}; }
                        // An ambiguous member (such as an overload set) isn't absent.
                        if declared_member(checker, part, name, -1, remaining - 1).present { return DeclaredType {}; }
                        child = contextual_index_member(checker, part, name);
                        if child.file >= 0 { indexed = true; }
                    }
                    if child.file >= 0 && contextual_parameter_primitive(checker, child) != TYPE_UNKNOWN {
                        index = node.end;
                        continue;
                    }
                }
                if child.file >= 0 {
                    if found.file >= 0 && (!union || !callback || !matching_declared_callbacks(checker, found, child)) {
                        return DeclaredType {};
                    }
                    // Multiple signatures can agree on inputs but disagree on the result.
                    if union && callback && checker.union_callback_targets.len == before {
                        checker.union_callback_targets.push(child);
                    }
                    found = child;
                }
                index = node.end;
            }
            if constraint != TYPE_UNKNOWN && found.file >= 0 {
                let callable, signature = declared_callable_type(checker, contextual_callback_member(checker, found));
                let first = signature.parameters.start;
                if callable.file < 0 || first + 2 != signature.parameters.end { return DeclaredType {}; }
                let fields = declared_type_members(checker, callable.file);
                if fields[first].optional || fields[first].rest ||
                   primitive_type(declared_type_source(checker, callable.file), fields[first + 1].token) != constraint {
                    return DeclaredType {};
                }
            }
            return found;
        }
    }
    return declared_member(checker, view, name, -1, remaining).annotation;
}

// Resolve conditional wrappers when the type argument is a plain call
// signature. Such a value cannot satisfy a construct signature, and always
// satisfies a function accepting arbitrary arguments and returning any.
fn callback_branch(checker: Checker&, input: DeclaredType) -> DeclaredType {
    var view = resolve_declared_type(checker, input);
    for step in 8 {
        let at = view.syntax.start;
        if view.file < 0 || view.nominal || at + 2 >= view.syntax.end { break; }
        let nodes = declared_type_members(checker, view.file);
        let condition .= nodes[at + 1];
        if nodes[at].kind != TypeSyntaxKind.Name || condition.kind != TypeSyntaxKind.Conditional ||
           condition.end != view.syntax.end { break; }
        let subject = resolve_declared_type(checker, declared_type_slice(view, at, at + 1));
        if subject.file < 0 || subject.nominal || subject.syntax.start >= subject.syntax.end { break; }
        let value .= declared_type_members(checker, subject.file)[subject.syntax.start];
        if value.kind != TypeSyntaxKind.Function || value.base_end != subject.syntax.end ||
           spells(declared_type_source(checker, subject.file), value.token, "new") { break; }
        let bound = resolve_declared_type(checker, declared_type_slice(view, at + 2, condition.base_end));
        if bound.file < 0 || bound.syntax.start >= bound.syntax.end { break; }
        let pattern = declared_type_members(checker, bound.file);
        let source = declared_type_source(checker, bound.file);
        let start = bound.syntax.start;
        let end = bound.syntax.end;
        if pattern[start].kind != TypeSyntaxKind.Function || pattern[start].end != end { break; }
        if spells(source, pattern[start].token, "new") {
            view = resolve_declared_type(checker, declared_type_slice(view, condition.arguments, condition.end));
        } else if start + 5 == end && pattern[start + 1].rest && spells(source, pattern[start + 2].token, "any") &&
                  pattern[start + 3].kind == TypeSyntaxKind.ArraySuffix && spells(source, pattern[start + 4].token, "any") {
            view = resolve_declared_type(checker, declared_type_slice(view, condition.base_end, condition.arguments));
        } else { break; }
    }
    return view;
}

fn contextual_declared_callback(checker: Checker&, input: DeclaredType) -> Span {
    // Scalar alternatives cannot supply the type of a function expression.
    let candidate = single_declared_constituent(checker, callback_branch(checker, input),
        TYPE_NULLISH | TYPE_STRING | TYPE_NUMBER | TYPE_BOOLEAN | TYPE_BIGINT | TYPE_VOID | TYPE_NEVER);
    let view, signature = declared_callable_type(checker, candidate);
    if view.file >= 0 && signature.parameters.start < signature.parameters.end {
        let first = signature.parameters.start;
        let parameter .= declared_type_members(checker, view.file)[first];
        if parameter.rest && parameter.end == signature.parameters.end {
            let tuple = declared_type_slice(view, first + 1, parameter.end);
            let target = declared_wrapper_argument(checker, tuple, "Parameters");
            if target.file >= 0 {
                let original, original_signature = declared_callable_type(checker, target);
                if original.file >= 0 && original_signature.generic_count == 0 {
                    return contextual_declared_signature_callback(checker, original, original_signature);
                }
            }
        }
    }
    return contextual_declared_signature_callback(checker, view, signature);
}

fn push_declared_callback_parameter(checker: Checker&, annotation: DeclaredType, rest: bool, optional: bool) {
    let types = declared_primitive_type(checker, annotation);
    let slot = if (types == TYPE_UNKNOWN || annotation.mapped_key >= 0) && !rest {
        remember_declared_type(checker, annotation)
    } else { -1 };
    let resolved = if types == TYPE_UNKNOWN { resolve_declared_type(checker, annotation) } else { DeclaredType {} };
    let unknown = resolved.file >= 0 && !resolved.nominal && resolved.syntax.start + 1 == resolved.syntax.end &&
                  spells(declared_type_source(checker, resolved.file),
                         declared_type_members(checker, resolved.file)[resolved.syntax.start].token, "unknown");
    let nullable = optional && checker.strict_null_checks && types != TYPE_UNKNOWN;
    if slot >= 0 { insert(checker.declared_callback_parameters, checker.imported_context_types.len, slot); }
    checker.imported_context_types.push(CallbackParameter { types: if nullable { types | TYPE_UNDEFINED } else { types },
                                                            rest: rest, unknown_type: unknown });
}

// Context comes from signatures that can supply all required parameters.
// Assignment compatibility still checks the shorter signatures too.
fn assigned_overload_context(checker: Checker&, expected: CallbackArityError&, required: i64) -> Span {
    let view = expected.callable;
    let text = declared_type_source(checker, view.file);
    let offset = checker.parsed_files[view.file].parameters.start;
    let first = checker.imported_context_types.len;
    let empty = Span { start: -1, end: -1 };
    for index in expected.method..expected.method_end {
        let method .= checker.all_declarations[index];
        let count = method.parameter_end - method.parameter_start;
        if method.generic_count > 0 || method.rest_parameter { return empty; }
        if count < required {
            if expected.minimum == 0 {
                expected.minimum = required;
                expected.maximum = count;
            }
            continue;
        }
        for &parameter, slot in checker.all_parameters[offset + method.parameter_start..offset + method.parameter_end] {
            if spells(text, parameter.name, "this") { return empty; }
            let input = declared_type_slice(view, parameter.type_start, parameter.type_end);
            var types = declared_primitive_type(checker, input);
            if types == TYPE_UNKNOWN { return empty; }
            if parameter.optional && checker.strict_null_checks { types |= TYPE_UNDEFINED; }
            if first + slot >= checker.imported_context_types.len {
                checker.imported_context_types.push(CallbackParameter { types: types });
            } else {
                let current .= checker.imported_context_types[first + slot];
                current.types = union_types(current.types, types);
            }
        }
    }
    return if first < checker.imported_context_types.len { Span { start: first, end: checker.imported_context_types.len } } else { empty };
}

fn assigned_member_callback(checker: Checker&, source: const u8[:], owner: i64, target: i64, expected: CallbackArityError&, required: i64) -> Span {
    let empty = Span { start: -1, end: -1 };
    let expressions = checker.expressions;
    let key = member_key(expressions, target, true);
    if key.kind == TokenKind.End { return empty; }
    let name = object_member_name(source, key);
    let base = ungroup(expressions, expressions[target].left);
    let receiver .= expressions[base];
    var view = DeclaredType {};
    var static_side = false;
    if receiver.kind == ExpressionKind.Property && spells(source, receiver.token, "prototype") {
        let origin = class_value_origin(checker, source, expressions, owner, receiver.left);
        if origin < 0 || !checker.all_declarations[origin].class_declaration { return empty; }
        view = bind_declared_type(checker, DeclaredType { file: checker.file_id }, origin, Span { start: 0, end: 0 });
    } else {
        var origin = -1;
        if receiver.kind == ExpressionKind.Leaf && spells(source, receiver.token, "this") {
            let parent, constructor = method_this_receiver(checker, source, expressions, owner);
            if parent >= 0 && constructor { origin = checker.declaration_base + parent; }
        } else {
            origin = class_value_origin(checker, source, expressions, owner, base);
        }
        static_side = origin >= 0 && checker.all_declarations[origin].class_declaration;
        if static_side {
            view = bind_declared_type(checker, DeclaredType { file: checker.file_id }, origin, Span { start: 0, end: 0 });
        } else {
            view = resolve_declared_type(checker, declared_value_type(checker, source, owner, base, 12));
        }
    }
    let parameters = declared_member_callback(checker, view, name, expected, required, static_side);
    if parameters.start < 0 && dom_required_method(DomLibraryType.Console, name) &&
       dom_expression_type(checker, source, expressions, owner, base, 8) == DomLibraryType.Console {
        return console_rest_callback(checker, name);
    }
    return parameters;
}

fn check_member_callback_arity(checker: Checker&, parameters: Span, arity: CallbackArityError&, required: i64) -> Span {
    if parameters.start >= 0 && required > parameters.end - parameters.start &&
       (parameters.start == parameters.end || !checker.imported_context_types[parameters.end - 1].rest) {
        arity.minimum = required;
        arity.maximum = parameters.end - parameters.start;
        return Span { start: -1, end: -1 };
    }
    return parameters;
}

fn declared_member_callback(checker: Checker&, view: DeclaredType, name: const u8[:],
                            expected: CallbackArityError&, required: i64, static_side: bool = false) -> Span {
    let empty = Span { start: -1, end: -1 };
    if view.file < 0 { return empty; }
    if view.nominal && checker.all_declarations[view.owner].class_declaration {
        let text = declared_type_source(checker, view.file);
        let offset = checker.parsed_files[view.file].parameters.start;
        for index in view.owner + 1..view.owner + 1 + checker.all_declarations[view.owner].class_member_count {
            let method .= checker.all_declarations[index];
            if method.static_member != static_side || method.computed_key >= 0 || method.accessor == 'g' ||
               object_member_name(text, method.name) != name || !method.function_declaration { continue; }
            if method.generic_count > 0 || spells(text, method.name, "constructor") { return empty; }
            // Only supply a static method context when we can also check
            // the replacement's return against its signature.
            if static_side && method.accessor == 0 &&
               (method.overload_signature || assigned_method_result(checker, view, index) == TYPE_UNKNOWN) { return empty; }
            if method.accessor == 0 && method.body < 0 {
                var end = index + 1;
                while end < view.owner + 1 + checker.all_declarations[view.owner].class_member_count {
                    let next .= checker.all_declarations[end];
                    if next.static_member != static_side || next.computed_key >= 0 || next.accessor != 0 || next.body >= 0 ||
                       !next.function_declaration || object_member_name(text, next.name) != name { break; }
                    end += 1;
                }
                if end > index + 1 {
                    expected.callable = view;
                    expected.method = index;
                    expected.method_end = end;
                    return assigned_overload_context(checker, expected, required);
                }
            }
            let first = checker.imported_context_types.len;
            for &parameter in checker.all_parameters[offset + method.parameter_start..offset + method.parameter_end] {
                if spells(text, parameter.name, "this") { continue; }
                let annotation = declared_type_slice(view, parameter.type_start, parameter.type_end);
                if method.accessor == 's' {
                    expected.callable = annotation;
                    return contextual_declared_callback(checker, annotation);
                }
                push_declared_callback_parameter(checker, annotation, parameter.rest, parameter.optional || parameter.default_value >= 0);
            }
            expected.callable = view;
            expected.method = index;
            return Span { start: first, end: checker.imported_context_types.len };
        }
    }
    // The structural fallback looks up instance properties only.
    if static_side { return empty; }
    expected.callable = declared_member(checker, view, name, -1, 12).annotation;
    return contextual_declared_callback(checker, expected.callable);
}

// In { [K in keyof R]: (x: R[K]) => R[K] }, a known property selects
// the same member of R for the parameter and for the callback result.
fn mapped_callback_annotation(checker: Checker&, callable: DeclaredType, span: Span, name: const u8[:],
                              key_offset: i64 = -1) -> DeclaredType {
    let start = callable.syntax.start;
    if name.len == 0 || callable.file != checker.file_id || start < 3 || span.start + 3 != span.end { return DeclaredType {}; }
    let nodes = checker.type_members;
    let source = declared_type_source(checker, callable.file);
    let record .= nodes[start - 3];
    let key .= nodes[start - 2];
    let domain .= nodes[start - 1];
    if record.kind != TypeSyntaxKind.Mapped || record.base_end != callable.syntax.end ||
       key.kind != TypeSyntaxKind.MappedKey || domain.kind != TypeSyntaxKind.Name || !domain.keyof ||
       domain.end != start || !scan_spells(source, domain.token.end, "]") ||
       nodes[start].kind != TypeSyntaxKind.Function || nodes[start].arguments != 0 { return DeclaredType {}; }
    let input .= nodes[span.start];
    let index .= nodes[span.start + 2];
    // A parameter such as { key: K } carries the literal key itself.
    if key_offset >= 0 && input.kind == TypeSyntaxKind.Object && input.base_end == span.end &&
       nodes[span.start + 1].kind == TypeSyntaxKind.ObjectProperty && !nodes[span.start + 1].optional &&
       nodes[span.start + 1].token.kind == TokenKind.Identifier && nodes[span.start + 1].end == span.end &&
       index.kind == TypeSyntaxKind.Name && !index.keyof && spells(source, index.token, object_member_name(source, key.token)) {
        var object = declared_type_slice(callable, span.start, span.end);
        object.mapped_key = key_offset as i32;
        return object;
    }
    if input.kind != TypeSyntaxKind.Name || input.keyof || input.end != span.end ||
       nodes[span.start + 1].kind != TypeSyntaxKind.IndexSuffix || index.kind != TypeSyntaxKind.Name || index.keyof ||
       !spells(source, input.token, object_member_name(source, domain.token)) ||
       !spells(source, index.token, object_member_name(source, key.token)) { return DeclaredType {}; }
    let target = declared_type_slice(callable, span.start, span.start + 1);
    let member = declared_member(checker, target, name, -1, 12);
    if !member.optional && contextual_parameter_primitive(checker, member.annotation) != TYPE_UNKNOWN { return member.annotation; }
    return DeclaredType {};
}

fn contextual_declared_signature_callback(checker: Checker&, view: DeclaredType, signature: CallableAnnotation,
                                          name: const u8[:] = "", key_offset: i64 = -1) -> Span {
    if view.file < 0 { return Span { start: -1, end: -1 }; }
    // Keep method type parameters scoped to the signature. A method can
    // shadow a parameter of the same name on its enclosing interface.
    var callable = view;
    if signature.generic_count > 0 { callable.signature = view.syntax.start; }
    let nodes = declared_type_members(checker, view.file);
    let text = declared_type_source(checker, view.file);
    let start = checker.imported_context_types.len;
    var index = signature.parameters.start;
    while index < signature.parameters.end {
        let parameter .= nodes[index];
        if !spells(text, parameter.token, "this") {
            let mapped = mapped_callback_annotation(checker, callable, Span { start: index + 1, end: parameter.end }, name, key_offset);
            let annotation = if mapped.file >= 0 { mapped } else { declared_type_slice(callable, index + 1, parameter.end) };
            push_declared_callback_parameter(checker, annotation, parameter.rest, parameter.optional);
        }
        index = parameter.end;
    }
    return Span { start: start, end: checker.imported_context_types.len };
}

recursive fn declared_tag_value(checker: Checker&, source: const u8[:], owner: i64,
                                expression: i64, remaining: i64) -> DeclaredType {
    if remaining == 0 { return DeclaredType {}; }
    let inferred = declared_value_type(checker, source, owner, expression, remaining);
    if inferred.file >= 0 { return inferred; }
    let expressions = checker.expressions;
    let call .= expressions[ungroup(expressions, expression)];
    if call.kind != ExpressionKind.Call || call.construct || call.optional || call.spread_arguments { return DeclaredType {}; }
    let value = declared_tag_value(checker, source, owner, call.left, remaining - 1);
    return declared_signature_result(checker, source, owner, call, value, remaining, false);
}

fn declared_signature_result(checker: Checker&, source: const u8[:], owner: i64, call: const Expression&,
                             value: DeclaredType, remaining: i64, require_arguments: bool) -> DeclaredType {
    if value.file < 0 { return value; }
    let expressions = checker.expressions;
    var first = TYPE_UNKNOWN;
    var literal = -1;
    if call.right >= 0 && expressions[call.right].left >= 0 {
        let index = ungroup(expressions, expressions[call.right].left);
        let argument .= expressions[index];
        if argument.kind == ExpressionKind.Leaf {
            first = literal_type(source, argument.token);
            if plain_discriminant_literal(source, argument.token) { literal = index; }
        }
    }
    var view = DeclaredType {};
    if require_arguments && (first == TYPE_UNKNOWN || literal >= 0) {
        let selected, _ = declared_call_signature(checker, value, remaining - 1, call.alternate, literal);
        view = selected;
    }
    if view.file < 0 && (!require_arguments || first != TYPE_UNKNOWN) {
        let selected, _ = select_declared_signature(checker, value, DeclaredCallSite {
            arity: call.alternate, type_arguments: call.type_arguments, first_type: first,
        }, remaining - 1);
        view = selected;
    }
    if view.file < 0 { return view; }
    let arity = declared_type_members(checker, view.file)[view.syntax.start].arguments;
    if require_arguments && call.type_arguments > 0 && arity != call.type_arguments {
        if call.type_arguments > arity { return DeclaredType {}; }
        let nodes = declared_type_members(checker, view.file);
        var at = view.syntax.start + 1;
        for ordinal in arity {
            let param .= nodes[at];
            if ordinal >= call.type_arguments && param.base_end >= param.end { return DeclaredType {}; }
            at = param.end;
        }
    }
    if require_arguments && call.type_arguments == 0 && arity > 0 {
        // When only the parameters are generic, no substitution is needed
        // to use the declared return type (for example <T>(x: T) => number[]).
        let signature = declared_signature_annotation(checker, view);
        let nodes = declared_type_members(checker, view.file);
        let text = declared_type_source(checker, view.file);
        for &part in nodes[signature.returns.start..signature.returns.end] {
            let token = part.token;
            if token.kind == TokenKind.Identifier && type_parameter_in(nodes, text, text[token.start..token.end],
                                                                        signature.generics.start, signature.generics.end) {
                return DeclaredType {};
            }
        }
        return declared_type_slice(view, signature.returns.start, signature.returns.end);
    }
    let caller = DeclaredType { file: checker.file_id, owner: checker.declaration_base + owner };
    let bound = instantiate_declared_signature(checker, view, caller, Span { start: call.type_start, end: call.type_end });
    let signature = declared_signature_annotation(checker, bound);
    return declared_type_slice(bound, signature.returns.start, signature.returns.end);
}

// A tag whose runtime substitutions and result are all the same bare
// type parameter can forward one argument or infer from several.
fn identity_tag_arity(checker: Checker&, source: const u8[:], owner: i64, tag: const Expression&) -> i64 {
    if owner < 0 || tag.kind != ExpressionKind.TaggedTemplate || tag.type_arguments > 0 || tag.optional { return 0; }
    let expressions = checker.expressions;
    let target = result_function_target(checker, source, expressions, owner, tag.left);
    if target < 0 || checker.values[target].first_overload >= 0 { return 0; }
    let function .= checker.declarations[target];
    let nodes = checker.type_members;
    if function.generic_count != 1 || !plain_generic_parameters(checker, function) || nodes[function.generic_start].const_parameter ||
       function.parameter_start + 1 >= function.parameter_end || function.overload_signature { return 0; }
    let generic = Span { start: function.generic_start, end: function.generic_end };
    let strings .= checker.parameters[function.parameter_start];
    if strings.type_start + 1 != strings.type_end || !template_array_type(checker, source, nodes[strings.type_start]) ||
       type_parameter_index(source, nodes, generic, Span { start: function.type_start, end: function.type_end }) != 0 { return 0; }
    var chunk = tag.right;
    for &parameter in checker.parameters[function.parameter_start + 1..function.parameter_end] {
        let span = Span { start: parameter.type_start, end: parameter.type_end };
        if expressions[chunk].left < 0 || parameter.rest || parameter.optional || parameter.default_value >= 0 ||
           type_parameter_index(source, nodes, generic, span) != 0 { return 0; }
        chunk = expressions[chunk].right;
    }
    return if expressions[chunk].left < 0 { function.parameter_end - function.parameter_start - 1 } else { 0 };
}

struct TemplateCandidates {
    first: i64 = -1,
    second: i64 = -1,
    conflict: i64 = -1,
    nullish: u8 = TYPE_UNKNOWN,
}

fn template_candidates(checker: Checker&, source: const u8[:], owner: i64, tag: const Expression&) -> TemplateCandidates {
    let empty = TemplateCandidates {};
    if identity_tag_arity(checker, source, owner, tag) < 2 { return empty; }
    let expressions = checker.expressions;
    var result = empty;
    var chunk = tag.right;
    while expressions[chunk].left >= 0 {
        let index = ungroup(expressions, expressions[chunk].left);
        chunk = expressions[chunk].right;
        let item .= expressions[index];
        if item.kind == ExpressionKind.Leaf {
            let types = literal_type(source, item.token);
            if types == TYPE_NULL || spells(source, item.token, "undefined") {
                if types != TYPE_NULL {
                    if local_reference(checker, index) >= 0 || contains(checker.symbols, "undefined") ||
                       contains(checker.imports, "undefined") || find_parameter(checker, source, checker.declarations[owner], "undefined") >= 0 ||
                       arrow_parameter(checker, source, expressions, owner, "undefined") >= 0 { return empty; }
                }
                if checker.strict_null_checks {
                    result.nullish |= if types == TYPE_NULL { TYPE_NULL } else { TYPE_UNDEFINED };
                }
                continue;
            }
            if types == TYPE_UNKNOWN { return empty; }
        } else if item.kind != ExpressionKind.Object && !(item.kind == ExpressionKind.Array && item.left < 0) { return empty; }
        if result.first < 0 { result.first = index; continue; }
        let first .= expressions[result.first];
        if first.kind == ExpressionKind.Leaf && item.kind == ExpressionKind.Leaf &&
           literal_type(source, first.token) != literal_type(source, item.token) {
            if result.conflict < 0 { result.conflict = index; }
        } else if first.kind == ExpressionKind.Object && item.kind == first.kind && result.second < 0 {
            result.second = index;
        } else if !(result.conflict >= 0 && item.kind == ExpressionKind.Array) { return empty; }
    }
    return result;
}

struct DeclaredTemplateContext {
    view: DeclaredType = DeclaredType {},
    parameters: Span = Span { start: 0, end: 0 },
    function: bool = false,
}

fn declared_template_context(checker: Checker&, source: const u8[:], owner: i64, tag: const Expression&,
                             arity: i64) -> DeclaredTemplateContext {
    let caller = DeclaredType { file: checker.file_id, owner: checker.declaration_base + owner };
    let member .= imported_value_member(checker, source, checker.declarations, checker.expressions, owner, tag.left);
    var origin = member.value_origin;
    let callee = ungroup(checker.expressions, tag.left);
    let root .= checker.expressions[callee];
    if origin < 0 && root.kind == ExpressionKind.Leaf && root.token.kind == TokenKind.Identifier {
        let name = source[root.token.start..root.token.end];
        if local_reference(checker, callee) < 0 && arrow_parameter(checker, source, checker.expressions, owner, name) < 0 &&
           find_parameter(checker, source, checker.declarations[owner], name) < 0 {
            let local = get(checker.symbols, name);
            if local != null { origin = checker.declaration_base + local; }
        }
    }
    let file = declaration_source_index(checker, origin);
    if file == checker.file_id && root.kind == ExpressionKind.Leaf && !checker.all_declarations[origin].function_declaration {
        let local = origin - checker.declaration_base;
        let binding .= checker.declarations[local];
        if binding.initializer >= 0 && binding.type_start == binding.type_end && !binding.binding_leaf &&
           binding.name.start < root.token.start {
            let init .= checker.expressions[ungroup(checker.expressions, binding.initializer)];
            if identity_tag_arity(checker, source, local, init) == 1 {
                let forwarded = result_function_target(checker, source, checker.expressions, local, checker.expressions[init.right].left);
                if forwarded >= 0 { origin = checker.declaration_base + forwarded; }
            }
        }
    }
    let arguments = Span { start: tag.type_start, end: tag.type_end };
    if file >= 0 && checker.all_declarations[origin].function_declaration {
        // When arity alone selects an overload, take the callback types
        // from that signature. The implementation may just take ...any[].
        var selected = -1;
        if file == checker.file_id {
            let local = origin - checker.declaration_base;
            let first = checker.values[local].first_overload;
            if first >= 0 {
                let implementation .= checker.declarations[local];
                let end = if implementation.ambient { local + 1 } else { local };
                for index in first..end {
                    let signature .= checker.declarations[index];
                    if !signature.function_declaration || signature.namespace_owner != implementation.namespace_owner ||
                       !spells(source, signature.name, source[implementation.name.start..implementation.name.end]) {
                        return DeclaredTemplateContext {};
                    }
                    let start = runtime_parameters(source, checker.parameters, signature);
                    if arity < signature.minimum_arguments || tag.type_arguments > signature.generic_count ||
                       (!signature.rest_parameter && arity > signature.parameter_end - start) { continue; }
                    if selected >= 0 {
                        // For a single untyped callback, overload resolution
                        // starts with the first compatible contextual signature.
                        if arity != 2 || tag.right < 0 { return DeclaredTemplateContext {}; }
                        let input = checker.expressions[tag.right].left;
                        if input < 0 { return DeclaredTemplateContext {}; }
                        let arrow .= checker.expressions[ungroup(checker.expressions, input)];
                        if arrow.kind != ExpressionKind.Arrow || arrow.right < 0 { return DeclaredTemplateContext {}; }
                        let formal .= checker.expressions[arrow.right];
                        if formal.left < formal.alternate || formal.right >= 0 { return DeclaredTemplateContext {}; }
                        let choices: i64[2] = [selected, index];
                        for choice in choices {
                            let candidate .= checker.declarations[choice];
                            let slot = candidate.parameter_start + 1;
                            if candidate.generic_count > 0 || candidate.rest_parameter || slot + 1 != candidate.parameter_end {
                                return DeclaredTemplateContext {};
                            }
                            let parameter .= checker.parameters[slot];
                            let callback = callable_annotation(checker, source, parameter.type_start, parameter.type_end);
                            if callback.generic_count > 0 || callback.parameters.start >= callback.parameters.end ||
                               checker.type_members[callback.parameters.start].end != callback.parameters.end {
                                return DeclaredTemplateContext {};
                            }
                        }
                        continue;
                    }
                    selected = index;
                }
                if selected >= 0 { origin = checker.declaration_base + selected; }
            }
        }
        let declaration .= checker.all_declarations[origin];
        if tag.type_arguments > declaration.generic_count || (selected < 0 && (declaration.overload_signature ||
           contains(checker.call_overload_ranges, origin))) { return DeclaredTemplateContext {}; }
        let parsed .= checker.parsed_files[file];
        let parameters = checker.all_parameters[parsed.parameters.start..parsed.parameters.end];
        let first = runtime_parameters(declared_type_source(checker, file), parameters, declaration);
        let view = bind_declared_type(checker, caller, origin, arguments);
        return DeclaredTemplateContext { view: view, parameters: Span { start: first, end: declaration.parameter_end }, function: true };
    }
    let value = declared_tag_value(checker, source, owner, tag.left, 12);
    let signature, _ = select_declared_signature(checker, value, DeclaredCallSite {
        arity: arity, type_arguments: tag.type_arguments, template: true,
    }, 12);
    if signature.file < 0 { return DeclaredTemplateContext {}; }
    let view = instantiate_declared_signature(checker, signature, caller, arguments);
    return DeclaredTemplateContext { view: view, parameters: declared_signature_annotation(checker, view).parameters };
}

fn declared_template_argument(checker: Checker&, tag: DeclaredTemplateContext, position: i64) -> DeclaredType, bool {
    let view = tag.view;
    if view.file < 0 { return DeclaredType {}, false; }
    if tag.function {
        let file .= checker.parsed_files[view.file];
        let index = min(tag.parameters.start + position, tag.parameters.end - 1);
        if index < tag.parameters.start { return DeclaredType {}, false; }
        let parameter .= checker.all_parameters[file.parameters.start + index];
        let annotation = declared_type_slice(view, parameter.type_start, parameter.type_end);
        if parameter.rest { return declared_array_annotation(checker, annotation), true; }
        return if index == tag.parameters.start + position { annotation } else { DeclaredType {} }, false;
    }
    let nodes = declared_type_members(checker, view.file);
    let text = declared_type_source(checker, view.file);
    var at = tag.parameters.start;
    var argument = 0;
    while at < tag.parameters.end {
        let parameter .= nodes[at];
        if !spells(text, parameter.token, "this") {
            let annotation = declared_type_slice(view, at + 1, parameter.end);
            if parameter.rest { return declared_array_annotation(checker, annotation), true; }
            if argument == position { return annotation, false; }
            argument += 1;
        }
        at = parameter.end;
    }
    return DeclaredType {}, false;
}

recursive fn unique_interpolation_signature(checker: Checker&, input: DeclaredType, remaining: i64) -> DeclaredType, bool {
    if remaining == 0 { return DeclaredType {}, true; }
    let view = resolve_declared_type(checker, input);
    if view.file < 0 || view.syntax.start >= view.syntax.end { return DeclaredType {}, false; }
    let nodes = declared_type_members(checker, view.file);
    if view.nominal || nodes[view.syntax.start].end == view.syntax.end {
        let signature, ambiguous = declared_call_signature(checker, view, remaining, -1);
        if ambiguous {
            let interface = view.nominal && checker.all_declarations[view.owner].interface_type;
            let object = !view.nominal && nodes[view.syntax.start].kind == TypeSyntaxKind.Object;
            if interface || object {
                var at = view.syntax.start + (if object { 1 } else { 0 });
                while at < view.syntax.end {
                    let member .= nodes[at];
                    if member.kind == TypeSyntaxKind.Function || member.kind == TypeSyntaxKind.GenericFunction {
                        return DeclaredType {}, true;
                    }
                    at = member.end;
                }
            }
        }
        return signature, false;
    }
    var selected = DeclaredType {};
    var at = view.syntax.start;
    while at < view.syntax.end {
        let next = nodes[at].end;
        let alternative, ambiguous = unique_interpolation_signature(checker, declared_type_slice(view, at, next), remaining - 1);
        if ambiguous { return DeclaredType {}, true; }
        if alternative.file >= 0 {
            if selected.file >= 0 { return DeclaredType {}, true; }
            selected = alternative;
        }
        at = next;
    }
    return selected, false;
}

// Follow the return annotation of a single call signature through chained
// template tags. Leave overloads and generic instantiation to the call checker.
recursive fn template_receiver_type(checker: Checker&, source: const u8[:], owner: i64, input: i64, depth: i64) -> Span {
    let empty = Span { start: 0, end: 0 };
    if depth <= 0 { return empty; }
    let expressions = checker.expressions;
    let index = ungroup(expressions, input);
    let node .= expressions[index];
    if node.kind == ExpressionKind.Leaf {
        let start, end, _ = expression_annotation(checker, source, checker.declarations, expressions, owner, index);
        return if start >= 0 { Span { start: start, end: end } } else { empty };
    }
    if node.kind != ExpressionKind.TaggedTemplate && node.kind != ExpressionKind.Property &&
       node.kind != ExpressionKind.Element { return empty; }
    let base = template_receiver_type(checker, source, owner, node.left, depth - 1);
    if base.start >= base.end { return empty; }
    let first, last = object_member_span(checker, source, checker.declarations, base.start, base.end);
    if first >= last { return empty; }
    if node.kind == ExpressionKind.TaggedTemplate {
        let field = single_object_call_signature(checker, source, Span { start: first, end: last });
        if field.start >= field.end || node.type_arguments > 0 { return empty; }
        let call = callable_annotation(checker, source, field.start, field.end);
        return if call.generic_count == 0 { call.returns } else { empty };
    }
    let key = member_key(expressions, index, true);
    if key.kind == TokenKind.End { return empty; }
    let name = object_member_name(source, key);
    let start, end = own_property_annotation(checker, source, name, first, last);
    if start < end { return Span { start: start, end: end }; }
    if node.kind != ExpressionKind.Element { return empty; }
    let kind = if key.kind == TokenKind.Number { TYPE_NUMBER } else { TYPE_STRING };
    return index_read_annotation(checker, source, checker.declarations, base.start, base.end, kind, true, name);
}

fn template_tag_rest(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                     tag: const Expression&) -> u8 {
    let expressions = checker.expressions;
    let input = ungroup(expressions, tag.left);
    let node .= expressions[input];
    let span = template_receiver_type(checker, source, owner, input, 16);
    var origin = -1;
    var token = node.token;
    if node.kind == ExpressionKind.Leaf && node.token.kind == TokenKind.Identifier {
        origin = class_value_origin(checker, source, expressions, owner, input);
        if origin < 0 && span.start + 1 == span.end {
            origin = queried_class_origin(checker, source, expressions, owner, span, false);
            token = checker.type_members[span.start].token;
        }
    }
    var name = Diagnostics {};
    if origin >= checker.declaration_base && origin < checker.declaration_base + checker.declarations.len &&
       checker.all_declarations[origin].class_declaration {
        name.text.append("typeof ");
        append_token(source, token, name.text);
    } else {
        if span.start + 1 != span.end { return TYPE_UNKNOWN; }
        let nodes = checker.type_members;
        let head .= nodes[span.start];
        if head.kind != TypeSyntaxKind.Name || head.keyof { return TYPE_UNKNOWN; }
        let target = local_record_declaration(checker, source, span, owner);
        if target < 0 { return TYPE_UNKNOWN; }
        let declaration .= checker.declarations[target];
        if declaration.generic_count > 0 { return TYPE_UNKNOWN; }
        if declaration.interface_type {
            let fields = declaration_type_shape(nodes, declaration);
            let signature = single_object_call_signature(checker, source, fields);
            if signature.start < signature.end {
                if tag.type_arguments > 0 { return TYPE_UNKNOWN; }
                let call = callable_annotation(checker, source, signature.start, signature.end);
                let first = call.parameters.start;
                let end = call.parameters.end;
                if call.generic_count > 0 || first >= end || nodes[first].end != first + 2 ||
                   !template_array_type(checker, source, nodes[first + 1]) { return TYPE_UNKNOWN; }
                let rest = nodes[first].end;
                if rest >= end || nodes[rest].end != end || !nodes[rest].rest { return TYPE_UNKNOWN; }
                let element = array_element_annotation(checker, source, rest + 1, end);
                if element.start + 1 != element.end { return TYPE_UNKNOWN; }
                return primitive_type(source, nodes[element.start].token);
            }
            var at = fields.start;
            while at < fields.end {
                let part .= nodes[at];
                if part.kind != TypeSyntaxKind.ObjectProperty && part.kind != TypeSyntaxKind.IndexSignature &&
                   !((part.kind == TypeSyntaxKind.Function || part.kind == TypeSyntaxKind.GenericFunction) &&
                     spells(source, part.token, "new")) { return TYPE_UNKNOWN; }
                at = part.end;
            }
        } else if !declaration.class_declaration || declaration.initializer >= 0 { return TYPE_UNKNOWN; }
        append_token(source, head.token, name.text);
    }
    seek_diagnostic(checker, source, expression_start(expressions, tag.left));
    report_object_not_callable(checker.diagnostics, path, checker.position, name.text);
    checker.failed = true;
    return TYPE_UNKNOWN;
}

// A non-callable substitution contributes no callback input candidates.
// Recover a shared input only from a single bare, widening literal position.
fn append_tag_callback(checker: Checker&, source: const u8[:], context: DeclaredTemplateContext,
                       tag: const Expression&, slot: i64, callback: CallableAnnotation, display: Diagnostics&) -> bool {
    let function .= checker.all_declarations[context.view.owner];
    let nodes = checker.type_members;
    let at = callback.parameters.start;
    if !plain_generic_parameters(checker, function) || callback.generic_count != 0 || at >= callback.parameters.end ||
       nodes[at].end != callback.parameters.end || nodes[at].rest || nodes[at].optional ||
       spells(source, nodes[at].token, "this") { return false; }
    let generic = Span { start: function.generic_start, end: function.generic_end };
    let input = Span { start: at + 1, end: nodes[at].end };
    let variable = type_parameter_index(source, nodes, generic, input);
    if variable < 0 || (type_parameter_index(source, nodes, generic, callback.returns) != variable &&
       !(callback.returns.start + 1 == callback.returns.end && spells(source, nodes[callback.returns.start].token, "void"))) {
        return false;
    }
    let name = object_member_name(source, nodes[input.start].token);
    var shared = false;
    for index in context.parameters.start..context.parameters.end {
        if index == slot { continue; }
        let parameter .= checker.parameters[index];
        for &part in nodes[parameter.type_start..parameter.type_end] {
            if spells(source, part.token, name) { shared = true; }
        }
    }
    var inferred = TYPE_UNKNOWN;
    if shared || tag.type_arguments > 0 {
        let start = context.parameters.start;
        if slot != start + 2 || context.parameters.end != slot + 1 || function.type_start + 1 != function.type_end ||
           !spells(source, nodes[function.type_start].token, "void") || function.overload_signature { return false; }
        let strings .= checker.parameters[start];
        let value .= checker.parameters[start + 1];
        if strings.type_start + 1 != strings.type_end || !template_array_type(checker, source, nodes[strings.type_start]) ||
           value.rest || value.optional || value.default_value >= 0 { return false; }
        let other = type_parameter_index(source, nodes, generic, Span { start: value.type_start, end: value.type_end });
        let expressions = checker.expressions;
        let first .= expressions[tag.right];
        if other < 0 || first.left < 0 || expressions[first.right].left < 0 ||
           expressions[expressions[first.right].right].left >= 0 { return false; }
        let actual .= expressions[ungroup(expressions, first.left)];
        if actual.kind != ExpressionKind.Leaf { return false; }
        let supplied = literal_type(source, actual.token);
        if supplied != TYPE_NUMBER && supplied != TYPE_STRING && supplied != TYPE_BOOLEAN && supplied != TYPE_BIGINT { return false; }
        if tag.type_arguments > 0 {
            if tag.type_arguments != function.generic_count { return false; }
            let argument = explicit_call_type_argument(nodes, tag, variable);
            let sibling = explicit_call_type_argument(nodes, tag, other);
            if !signature_atom(checker, argument) || !signature_atom(checker, sibling) ||
               primitive_type(source, nodes[sibling.start].token) != supplied { return false; }
            inferred = primitive_type(source, nodes[argument.start].token);
            if inferred == TYPE_UNKNOWN { return false; }
        } else {
            if other != variable || nodes[generic.start + variable].const_parameter { return false; }
            inferred = supplied;
        }
    }
    display.text.push('(');
    append_token(source, nodes[at].token, display.text);
    display.text.append(": ");
    if inferred != TYPE_UNKNOWN { append_type(display, inferred); }
    else if !append_inferred_signature_atom(checker, source, generic, input, display) { return false; }
    display.text.append(") => ");
    if inferred != TYPE_UNKNOWN && type_parameter_index(source, nodes, generic, callback.returns) == variable {
        append_type(display, inferred);
        return true;
    }
    return append_inferred_signature_atom(checker, source, generic, callback.returns, display);
}

fn check_template_callback_value(checker: Checker&, source: const u8[:], path: const u8[:],
                                 context: DeclaredTemplateContext, tag: const Expression&, position: i64,
                                 actual: u8, offset: i64) -> bool {
    let slot = context.parameters.start + position;
    if !context.function || context.view.file != checker.file_id || slot >= context.parameters.end { return false; }
    let param .= checker.parameters[slot];
    let optional = param.optional || param.default_value >= 0;
    if param.rest || (optional && actual == TYPE_UNDEFINED) || param.type_start >= param.type_end { return false; }
    let head .= checker.type_members[param.type_start];
    if head.keyof || (actual == TYPE_NUMBER && head.kind != TypeSyntaxKind.Function) { return false; }
    let signature = callable_annotation(checker, source, param.type_start, param.type_end);
    if signature.returns.start == signature.returns.end { return false; }
    var expected = Diagnostics {};
    if head.kind == TypeSyntaxKind.Name && param.type_start + 1 == param.type_end {
        append_token(source, head.token, expected.text);
        if optional { expected.text.append(" | undefined"); }
    } else if optional || head.kind != TypeSyntaxKind.Function || head.end != param.type_end ||
              !append_tag_callback(checker, source, context, tag, slot, signature, expected) { return false; }
    report_assignment_difference(checker, source, path, offset, primitive_name(actual), expected.text, true);
    return true;
}

fn check_template_interpolations(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                                  tag: const Expression&) {
    let expressions = checker.expressions;
    let expected = template_tag_rest(checker, source, path, owner, tag);
    var context = DeclaredTemplateContext {};
    var found_context = false;
    var mismatch = false;
    var rest = false;
    var rest_callback = Span { start: -1, end: -1 };
    var chunk = tag.right;
    var position = 1;
    while expressions[chunk].left >= 0 {
        let substitution = expressions[chunk].left;
        let root = ungroup(expressions, substitution);
        var callback = Span { start: -1, end: -1 };
        let arrow = expressions[root].kind == ExpressionKind.Arrow;
        let nullish = checker.strict_null_checks && expressions[root].kind == ExpressionKind.Leaf &&
                      (spells(source, expressions[root].token, "null") || spells(source, expressions[root].token, "undefined"));
        let numeric = expressions[root].kind == ExpressionKind.Leaf && expressions[root].token.kind == TokenKind.Number;
        if !found_context && (arrow || nullish || numeric) {
            var arity = position;
            var cursor = chunk;
            while expressions[cursor].left >= 0 {
                arity += 1;
                cursor = expressions[cursor].right;
            }
            context = declared_template_context(checker, source, owner, tag, arity);
            found_context = true;
        }
        if arrow {
            if rest {
                callback = rest_callback;
            } else {
                let annotation, variadic = declared_template_argument(checker, context, position);
                let signature, _ = unique_interpolation_signature(checker, annotation, 12);
                callback = contextual_declared_signature_callback(checker, signature, declared_signature_annotation(checker, signature));
                if variadic {
                    rest = true;
                    rest_callback = callback;
                }
            }
        }
        let contextual = ContextualTypeArguments { declared_callback: callback.start >= 0 };
        let input = if contextual.declared_callback { root } else { substitution };
        let actual = check_expression(checker, source, path, checker.declarations, expressions, owner, input, true,
                                      Span { start: 0, end: 0 }, EMPTY_ARRAY_CALLBACK_CONTEXT, callback,
                                      Span { start: 0, end: 0 }, contextual);
        if !mismatch && ((nullish && (actual == TYPE_NULL || actual == TYPE_UNDEFINED)) || (numeric && actual == TYPE_NUMBER)) {
            mismatch = check_template_callback_value(checker, source, path, context, tag, position, actual,
                                                       expression_start(expressions, substitution));
        }
        if !mismatch && expected != TYPE_UNKNOWN && actual != TYPE_UNKNOWN && !assignable(actual, expected, checker.strict_null_checks) {
            seek_diagnostic(checker, source, expression_start(expressions, substitution));
            report_argument_type(checker.diagnostics, path, checker.position, actual, expected);
            checker.failed = true;
            mismatch = true;
        }
        chunk = expressions[chunk].right;
        position += 1;
    }
    if !mismatch && position > 2 {
        let candidates = template_candidates(checker, source, owner, tag);
        if candidates.conflict >= 0 && candidates.nullish == TYPE_UNKNOWN {
            var supplied = Diagnostics {};
            var wanted = Diagnostics {};
            if assignment_literal_text(source, expressions[candidates.conflict].token, supplied) &&
               assignment_literal_text(source, expressions[candidates.first].token, wanted) {
                report_assignment_difference(checker, source, path, expressions[candidates.conflict].token.start,
                                             supplied.text, wanted.text, true);
            }
        }
    }
}

fn annotated_declared_callback(checker: Checker&, owner: i64, syntax: Span, declared: bool&) -> Span {
    let callback = contextual_declared_callback(checker, DeclaredType {
        file: checker.file_id, syntax: syntax, owner: checker.declaration_base + owner,
    });
    declared = declared || callback.start >= 0;
    return callback;
}

// In a factory (input: T) => { ... }, an explicit input annotation
// supplies T to the handlers in the returned object, even through an alias.
fn factory_object_context(checker: Checker&, source: const u8[:], owner: i64, target: i64,
                          annotation: Span, arrow: const Expression&) -> i32 {
    let expressions = checker.expressions;
    if arrow.right < 0 || arrow.body >= 0 || arrow.left < 0 || arrow.async_function || arrow.generator ||
       arrow.generic_start < arrow.generic_end || arrow.type_start < arrow.type_end ||
       expressions[ungroup(expressions, arrow.left)].kind != ExpressionKind.Object { return -1; }
    let input .= expressions[arrow.right];
    if input.left >= input.alternate || input.rest || input.optional || input.right >= 0 { return -1; }
    let declaration .= checker.declarations[target];
    let outer = Span { start: declaration.generic_start, end: declaration.generic_end };
    let formal = DeclaredType { file: checker.file_id, syntax: annotation, owner: checker.declaration_base + target };
    let callable, signature = declared_callable_type(checker, formal);
    if callable.file != checker.file_id || callable.owner < 0 || signature.generic_count > 0 ||
       signature.parameters.start >= signature.parameters.end || signature.returns.start >= signature.returns.end { return -1; }
    let nodes = checker.type_members;
    let head .= nodes[signature.returns.start];
    if (head.kind != TypeSyntaxKind.Mapped && head.kind != TypeSyntaxKind.Object) ||
       head.base_end != signature.returns.end { return -1; }
    // Only an open key set infers its result from the returned handlers.
    // A finite key set also needs a return compatibility check.
    if head.kind == TypeSyntaxKind.Mapped &&
       (signature.returns.start + 2 >= signature.returns.end || !nodes[signature.returns.start + 2].keyof) { return -1; }
    let slot = signature.parameters.start;
    if nodes[slot].rest || nodes[slot].optional || slot + 2 != signature.parameters.end ||
       nodes[slot].end != signature.parameters.end { return -1; }
    let token = nodes[slot + 1].token;
    let name = source[token.start..token.end];
    let parameter = declared_type_parameter(checker, callable, name, callable.owner);
    if parameter < 0 { return -1; }
    var actual = Span { start: slot + 1, end: signature.parameters.end };
    if callable.owner != formal.owner {
        let argument, found = declared_generic_argument(checker, callable, name);
        if !found || argument.file != formal.file || argument.owner != formal.owner { return -1; }
        actual = argument.syntax;
    }
    if type_parameter_index(source, nodes, outer, actual) < 0 { return -1; }
    var result = declared_type_slice(callable, signature.returns.start, signature.returns.end);
    let value = DeclaredType { file: checker.file_id, syntax: Span { start: input.left, end: input.alternate },
                               owner: checker.declaration_base + owner };
    checker.declared_type_bindings.push(DeclaredTypeBinding { owner: callable.owner, name: nodes[parameter].token,
                                                             argument: value, previous: result.bindings });
    result.bindings = checker.declared_type_bindings.len - 1;
    return remember_declared_type(checker, result);
}

fn contextual_function_argument(checker: Checker&, owner: i64, origin: i64, call: const Expression&,
                                position: i64) -> DeclaredType {
    if contains(checker.call_overload_ranges, origin) { return DeclaredType {}; }
    let file = declaration_source_index(checker, origin);
    if file < 0 { return DeclaredType {}; }
    let function .= checker.all_declarations[origin];
    if !function.function_declaration || function.generic_count < call.type_arguments { return DeclaredType {}; }
    let parsed .= checker.parsed_files[file];
    let parameters = checker.all_parameters[parsed.parameters.start..parsed.parameters.end];
    let first = runtime_parameters(declared_type_source(checker, file), parameters, function);
    let index = first + position;
    if index >= function.parameter_end || parameters[index].rest { return DeclaredType {}; }
    let caller = DeclaredType { file: checker.file_id, owner: checker.declaration_base + owner };
    let signature = bind_declared_type(checker, caller, origin, Span { start: call.type_start, end: call.type_end }, true);
    let parameter .= parameters[index];
    return declared_type_slice(signature, parameter.type_start, parameter.type_end);
}

fn contextual_callable_argument(checker: Checker&, source: const u8[:], owner: i64, callee: i64,
                                call: const Expression&, position: i64) -> DeclaredType {
    var value = imported_declared_value(checker, source, owner, callee, false);
    if value.file < 0 { value = declared_value_type(checker, source, owner, callee, 12); }
    if value.file < 0 { return DeclaredType {}; }
    if !value.nominal && value.syntax.start + 1 == value.syntax.end {
        let query .= declared_type_members(checker, value.file)[value.syntax.start];
        if query.kind == TypeSyntaxKind.Query && !query.keyof {
            // Resolve typeof in the declaring module, where the queried
            // function may itself be an import.
            let text = declared_type_source(checker, value.file);
            let origin = scan_declared_origin(checker, value.file, text[query.token.start..query.token.end], "", false);
            return contextual_function_argument(checker, owner, origin, call, position);
        }
    }
    let caller = DeclaredType { file: checker.file_id, owner: checker.declaration_base + owner };
    return signature_argument(checker, value, call.alternate, position, caller,
                              Span { start: call.type_start, end: call.type_end });
}

fn signature_argument(checker: Checker&, value: DeclaredType, arity: i64, position: i64,
                      caller: DeclaredType = DeclaredType {}, arguments: Span = Span { start: 0, end: 0 }) -> DeclaredType {
    let view, signature = declared_callable_type(checker, value, arity);
    if view.file < 0 { return DeclaredType {}; }
    let nodes = declared_type_members(checker, view.file);
    let text = declared_type_source(checker, view.file);
    var index = signature.parameters.start;
    var slot = 0;
    while index < signature.parameters.end {
        let parameter .= nodes[index];
        if parameter.rest { break; }
        if !spells(text, parameter.token, "this") {
            if slot == position {
                let argument = declared_type_slice(view, index + 1, parameter.end);
                if signature.generic_count == 0 { return argument; }
                if caller.file >= 0 && (arguments.start < arguments.end ||
                   (index + 2 == parameter.end && nodes[index + 1].kind == TypeSyntaxKind.Name)) {
                    let bound = instantiate_declared_signature(checker, view, caller, arguments);
                    return declared_type_slice(bound, index + 1, parameter.end);
                }
                // A callback can have concrete inputs even when its result
                // participates in inference for the enclosing signature.
                if argument.file < 0 || nodes[index + 1].kind != TypeSyntaxKind.Function { return DeclaredType {}; }
                let callback = declared_signature_annotation(checker, argument);
                for &part in nodes[callback.parameters.start..callback.parameters.end] {
                    if (part.kind == TypeSyntaxKind.Name || part.kind == TypeSyntaxKind.Generic) &&
                       type_parameter_in(nodes, text, text[part.token.start..part.token.end],
                                         signature.generics.start, signature.generics.end) { return DeclaredType {}; }
                }
                return argument;
            }
            slot += 1;
        }
        index = parameter.end;
    }
    return DeclaredType {};
}

struct CallbackArityError {
    callable: DeclaredType = DeclaredType {},
    minimum: i64 = 0,
    maximum: i64 = 0,
    method: i64 = -1,
    method_end: i64 = -1,
}

// Every possible receiver supplies a callback. Its input is the union of
// their inputs, even when only some methods infer a callback result.
fn union_method_callback(checker: Checker&, source: const u8[:], owner: i64, callee: const Expression&,
                         arrow: const Expression&, context: ContextualTypeArguments&) -> Span {
    let empty = Span { start: -1, end: -1 };
    if callee.kind != ExpressionKind.Property || callee.optional || arrow.generic_start != arrow.generic_end ||
       arrow.right < 0 || checker.aliases.count == 0 { return empty; }
    let parameter .= checker.expressions[arrow.right];
    if parameter.right >= 0 || parameter.binding >= 0 || parameter.rest || parameter.optional ||
       parameter.default_value >= 0 || parameter.left != parameter.alternate { return empty; }
    let first, last, _ = expression_annotation(checker, source, checker.declarations, checker.expressions, owner, callee.left);
    let nodes = checker.type_members;
    if first >= last || nodes[first].end >= last { return empty; }
    let name = object_member_name(source, callee.token);
    var kinds = TYPE_UNKNOWN;
    var numeric = false;
    var broad_number = false;
    var at = first;
    while at < last {
        let part .= nodes[at];
        if part.intersection || part.end != at + 2 || part.end > last { return empty; }
        let target = generic_callable_target(checker, source, Span { start: at, end: part.end });
        if target < 0 { return empty; }
        let decl .= checker.declarations[target];
        if !decl.interface_type || decl.generic_count != 1 { return empty; }
        let field = single_interface_method(checker, source, declaration_type_shape(nodes, decl), name);
        let method = callable_annotation(checker, source, field.start, field.end);
        let arg = method.parameters.start;
        if method.generic_count > 1 || method.generics.end - method.generics.start != method.generic_count ||
           arg >= method.parameters.end || nodes[arg].end != method.parameters.end ||
           nodes[arg].rest || nodes[arg].optional { return empty; }
        let callback = callable_annotation(checker, source, arg + 1, nodes[arg].end);
        let slot = callback.parameters.start;
        if callback.generic_count != 0 || slot >= callback.parameters.end || nodes[slot].end != callback.parameters.end ||
           nodes[slot].rest || nodes[slot].optional || !signature_atom(checker, callback.returns) { return empty; }
        let result = nodes[callback.returns.start].token;
        if !spells(source, result, "void") && !spells(source, result, "unknown") &&
           type_parameter_index(source, nodes, method.generics, callback.returns) != 0 { return empty; }
        let input = Span { start: slot + 1, end: nodes[slot].end };
        if type_parameter_index(source, nodes, Span { start: decl.generic_start, end: decl.generic_end }, input) != 0 ||
           type_parameter_index(source, nodes, method.generics, input) >= 0 { return empty; }
        let item = nodes[at + 1].token;
        if item.kind == TokenKind.Number && tuple_index_position(source, item) >= 0 {
            numeric = true;
            kinds |= TYPE_NUMBER;
        } else if spells(source, item, "number") {
            broad_number = true;
            kinds |= TYPE_NUMBER;
        } else if spells(source, item, "string") { kinds |= TYPE_STRING; }
        else { return empty; }
        at = part.end;
    }
    if numeric && !broad_number {
        if kinds != TYPE_NUMBER { return empty; }
        context.numeric_method_inputs = Span { start: first, end: last };
    }
    let start = checker.imported_context_types.len;
    checker.imported_context_types.push(CallbackParameter { types: kinds });
    return Span { start: start, end: start + 1 };
}

fn apply_declared_call_context(checker: Checker&, source: const u8[:], owner: i64, callee: i64, call: const Expression&,
                               position: i64, argument: i64, origin: i64, callback: Span&,
                               context: ContextualTypeArguments&, method_input: DeclaredType,
                               predicate_context: Span&) -> CallbackArityError {
    let node .= checker.expressions[ungroup(checker.expressions, argument)];
    let kind = node.kind;
    if kind != ExpressionKind.Object && kind != ExpressionKind.Arrow { return CallbackArityError {}; }
    var annotation = method_input;
    if origin >= 0 {
        annotation = contextual_function_argument(checker, owner, origin, call, position);
    }
    if annotation.file < 0 && (position > 0 || checker.has_class_binding || checker.class_heritage.count > 0 ||
       checker.aliases.count > 0 || checker.namespace_declarations.count > 0) &&
       (checker.expressions[callee].kind == ExpressionKind.Property || checker.expressions[callee].kind == ExpressionKind.Element) {
        annotation = contextual_method_argument(checker, source, owner, callee, call, position, kind == ExpressionKind.Arrow);
    }
    if annotation.file < 0 {
        annotation = contextual_callable_argument(checker, source, owner, callee, call, position);
    }
    if kind == ExpressionKind.Object {
        context.declared_object = remember_declared_type(checker, annotation);
    } else {
        if annotation.file < 0 && position == 0 {
            annotation = predicate_method_callback(checker, source, owner, checker.expressions[callee], call, node);
            if annotation.file >= 0 { predicate_context = annotation.syntax; }
        }
        callback = contextual_declared_callback(checker, annotation);
        if callback.start < 0 && position == 0 && call.alternate == 1 && call.type_arguments == 0 &&
           !call.construct && !call.optional && !call.spread_arguments {
            callback = union_method_callback(checker, source, owner, checker.expressions[callee], node, context);
        }
        if callback.start >= 0 && node.right >= 0 {
            let supplied = arrow_call_signature(checker, source, checker.declarations, checker.expressions, node);
            if supplied.known && supplied.minimum > callback.end - callback.start {
                let callable, signature = declared_callable_type(checker, nonnull_declared_type(checker, callback_branch(checker, annotation)));
                if callable.file >= 0 {
                    let _, maximum = factory_call_arity(declared_type_members(checker, callable.file),
                                                       declared_type_source(checker, callable.file), signature.parameters);
                    if maximum >= 0 && supplied.minimum > maximum {
                        callback = Span { start: -1, end: -1 };
                        return CallbackArityError { callable: callable, minimum: supplied.minimum, maximum: maximum };
                    }
                }
            }
        }
        context.declared_callback = callback.start >= 0;
    }
    return CallbackArityError {};
}

// A union can contextualize an arrow when exactly one constituent has a
// call signature. This does not make the union itself callable.
fn contextual_callback_member(checker: Checker&, property: DeclaredType) -> DeclaredType {
    let view = resolve_declared_type(checker, property);
    if view.file < 0 || view.nominal || view.syntax.start >= view.syntax.end { return property; }
    let nodes = declared_type_members(checker, view.file);
    if nodes[view.syntax.start].end >= view.syntax.end { return property; }
    var chosen = DeclaredType {};
    var index = view.syntax.start;
    while index < view.syntax.end {
        let node .= nodes[index];
        if node.intersection || node.kind == TypeSyntaxKind.Conditional || node.end <= index || node.end > view.syntax.end {
            return DeclaredType {};
        }
        let part = resolve_declared_type(checker, declared_type_slice(view, index, node.end));
        index = node.end;
        if part.file < 0 || part.syntax.start >= part.syntax.end { return DeclaredType {}; }
        if !part.nominal && part.syntax.start + 1 == part.syntax.end {
            let text = declared_type_source(checker, part.file);
            let token = declared_type_members(checker, part.file)[part.syntax.start].token;
            let name = text[token.start..token.end];
            if annotation_member_type(text, token) != TYPE_UNKNOWN ||
               (standard_assignment_object(name) && standard_type(checker.libraries, name) &&
                declared_type_origin(checker, part.file, part.syntax.start, name) < 0) { continue; }
        }
        let signature, ambiguous = declared_call_signature(checker, part, 12, -1);
        if ambiguous || (signature.file >= 0 && chosen.file >= 0) { return DeclaredType {}; }
        if signature.file >= 0 { chosen = signature; }
    }
    return chosen;
}

// A local value of type Component<P> can supply a parameter such as
// P & { children?: string }. Keep its bindings as we descend into the literal.
fn local_callable_object_input(checker: Checker&, source: const u8[:], owner: i64, callee: i64, first: i64) -> i32 {
    // A sibling may select a different union branch. Project one fresh
    // object property here and leave whole-object selection to the caller.
    if first < 0 { return -1; }
    let field .= checker.expressions[first];
    if field.right >= 0 || field.left < 0 || field.alternate >= 0 || spells(source, field.token, "...") ||
       checker.expressions[ungroup(checker.expressions, field.left)].kind != ExpressionKind.Object { return -1; }
    let value = declared_value_type(checker, source, owner, callee, 12);
    if value.file != checker.file_id || value.nominal || value.syntax.start >= value.syntax.end { return -1; }
    let node .= checker.type_members[value.syntax.start];
    if node.kind != TypeSyntaxKind.Generic || node.base_end != value.syntax.end || node.keyof { return -1; }
    let input = signature_argument(checker, value, 1, 0);
    if input.file != checker.file_id || input.bindings < 0 { return -1; }
    return remember_declared_type(checker, input);
}

// Use a bound interface as a local checking context only if its name
// resolves to the same declaration at the object literal.
fn bound_object_context(checker: Checker&, source: const u8[:], owner: i64, property: DeclaredType) -> Span {
    let empty = Span { start: 0, end: 0 };
    if property.file != checker.file_id || property.nominal || property.bindings < 0 ||
       !signature_atom(checker, property.syntax) { return empty; }
    let key = checker.type_members[property.syntax.start].token;
    let argument, parameter = declared_generic_argument(checker, property, source[key.start..key.end]);
    if !parameter || argument.file != checker.file_id || argument.nominal ||
       !signature_atom(checker, argument.syntax) { return empty; }
    let target = resolve_declared_type(checker, argument);
    if target.file != checker.file_id || !target.nominal { return empty; }
    let record = annotated_record(checker, source, owner, argument.syntax.start, argument.syntax.end);
    if record.interface_index < 0 || checker.declaration_base + record.interface_index != target.owner ||
       record.parameters.start != record.parameters.end { return empty; }
    return argument.syntax;
}

// For a constructor (item: T, options: Options<T>), bind T before looking up
// callbacks in the options. An explicit type argument wins over the item.
fn constructor_object_input(checker: Checker&, source: const u8[:], owner: i64, call: const Expression&,
                            target: i64, first: i64, context: Span) -> i32 {
    let class .= checker.declarations[target];
    let nodes = checker.type_members;
    let outer = Span { start: class.generic_start, end: class.generic_end };
    let head .= nodes[context.start];
    let input .= checker.parameters[first];
    if class.generic_count != 1 || call.type_arguments > 1 || head.kind != TypeSyntaxKind.Generic ||
       head.arguments != 1 || head.end != context.end || head.base_end != context.end ||
       type_parameter_index(source, nodes, outer, Span { start: input.type_start, end: input.type_end }) != 0 ||
       type_parameter_index(source, nodes, outer, Span { start: context.start + 1, end: context.end }) != 0 { return -1; }
    let origin = checker.declaration_base + target;
    var view = DeclaredType { file: checker.file_id, syntax: context, owner: origin };
    if call.type_arguments == 1 {
        let caller = DeclaredType { file: checker.file_id, owner: checker.declaration_base + owner };
        let instance = bind_declared_type(checker, caller, origin, Span { start: call.type_start, end: call.type_end });
        if instance.file < 0 { return -1; }
        view.bindings = instance.bindings;
    } else {
        let index = pipeline_argument(checker.expressions, call, 0);
        if index < 0 || checker.expressions[index].kind != ExpressionKind.Call || !checker.expressions[index].construct { return -1; }
        let actual = declared_value_type(checker, source, owner, index, 4);
        if actual.file != checker.file_id || !actual.nominal || actual.owner < 0 ||
           !checker.all_declarations[actual.owner].class_declaration || checker.all_declarations[actual.owner].generic_count != 0 { return -1; }
        checker.declared_type_bindings.push(DeclaredTypeBinding {
            owner: origin, name: nodes[outer.start].token, argument: actual, previous: -1,
        });
        view.bindings = checker.declared_type_bindings.len - 1;
    }
    return remember_declared_type(checker, view);
}

fn callback_class_receiver(checker: Checker&, source: const u8[:], owner: i64, index: i64) -> i64 {
    if checker.arrow_scopes.len < 2 { return -1; }
    let outer .= checker.arrow_scopes[checker.arrow_scopes.len - 2].contextual_types;
    if !outer.declared_callback || outer.declared_object < 0 || local_reference(checker, index) >= 0 { return -1; }
    let expressions = checker.expressions;
    let token = expressions[index].token;
    let formal = arrow_parameter(checker, source, expressions, owner, source[token.start..token.end]);
    if formal < 0 || expressions[formal].binding >= 0 || expressions[formal].rest ||
       !unrefined_object_receiver(checker, source, checker.declarations, expressions, owner, index) { return -1; }
    let view = resolve_declared_type(checker, declared_callback_type(checker, formal));
    if view.file != checker.file_id || !view.nominal || view.owner < 0 ||
       !checker.all_declarations[view.owner].class_declaration || checker.all_declarations[view.owner].generic_count != 0 { return -1; }
    return view.owner;
}

// A callback returning an array of records supplies a context for callbacks
// in each record. Keep the bindings from the outer signature on its element.
fn callback_result_element(checker: Checker&, source: const u8[:], arrow: const Expression&,
                           callable: DeclaredType, signature: CallableAnnotation) -> i32 {
    if callable.file != checker.file_id || signature.generic_count != 0 || arrow.async_function ||
       arrow.generator || arrow.body >= 0 || arrow.left < 0 || arrow.type_start != arrow.type_end { return -1; }
    let expressions = checker.expressions;
    let body .= expressions[ungroup(expressions, arrow.left)];
    if body.kind != ExpressionKind.Array || body.left < 0 { return -1; }
    let result = declared_type_slice(callable, signature.returns.start, signature.returns.end);
    if result.file < 0 || checker.type_members[result.syntax.start].kind == TypeSyntaxKind.Tuple { return -1; }
    let element = declared_array_annotation(checker, result);
    if element.file != checker.file_id || element.syntax.start >= element.syntax.end { return -1; }
    let view = resolve_declared_type(checker, element);
    if view.file != checker.file_id || !view.nominal || !checker.all_declarations[view.owner].interface_type { return -1; }
    var item = body.left;
    while item >= 0 {
        let entry .= expressions[item];
        if entry.left < 0 || spells(source, entry.token, "...") { return -1; }
        let record .= expressions[ungroup(expressions, entry.left)];
        if record.kind != ExpressionKind.Object { return -1; }
        var field = record.left;
        while field >= 0 {
            let member .= expressions[field];
            field = member.right;
            if member.left < 0 || member.alternate >= 0 || spells(source, member.token, "...") { return -1; }
            let child .= expressions[ungroup(expressions, member.left)];
            if child.kind != ExpressionKind.Arrow { continue; }
            // A callback requiring more arguments than the context provides
            // gets no contextual parameters. Its mismatch belongs to the return.
            let property = declared_member(checker, view, object_member_name(source, member.token), -1, 12);
            let target, expected = declared_callable_type(checker, contextual_callback_member(checker, property.annotation));
            if target.file != checker.file_id { return -1; }
            let _, maximum = factory_call_arity(checker.type_members, source, expected.parameters);
            let supplied = arrow_call_signature(checker, source, checker.declarations, expressions, child);
            if maximum >= 0 && (!supplied.known || supplied.minimum > maximum) { return -1; }
        }
        item = entry.right;
    }
    return remember_declared_type(checker, view);
}

fn check_declared_object_child(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                               child: i64, offset: i64, name: const u8[:], object: Span, report: bool, context: Span,
                               array: const ArrayCallbackContext&, callback: Span, imported_object: Span,
                               contextual_types: const ContextualTypeArguments&, nested_array: bool, key_offset: i64) -> u8 {
    var types = contextual_types;
    types.declared_object = -1;
    types.bound_object = -1;
    types.declared_callback = false;
    var parameters = callback;
    var child_context = context;
    if report && name.len > 0 && context.start == context.end && callback.start < 0 &&
       imported_object.start == imported_object.end {
        let value = ungroup(checker.expressions, child);
        let kind = checker.expressions[value].kind;
        if kind == ExpressionKind.Arrow || kind == ExpressionKind.Object || kind == ExpressionKind.ObjectMethod {
            let view = if contextual_types.declared_object >= 0 { checker.declared_types[contextual_types.declared_object] }
                       else { DeclaredType { file: checker.file_id, syntax: object, owner: checker.declaration_base + owner } };
            // A nested object in Wrapper<T> needs the function's binding
            // for T before resolving Wrapper's own type parameters.
            if kind == ExpressionKind.Object && contextual_types.declared_object < 0 &&
               contextual_types.object_function >= 0 && object.start < object.end &&
               checker.type_members[object.start].kind == TypeSyntaxKind.Generic {
                let wrapper = contextual_object_argument(checker, source, owner, object, contextual_types, true);
                if wrapper.file == checker.file_id {
                    let member = declared_member(checker, wrapper, name, -1, 12);
                    types.bound_object = remember_declared_type(checker, member.annotation);
                }
            }
            if kind != ExpressionKind.Object {
                let instance = resolve_declared_type(checker, view);
                let index = if kind == ExpressionKind.ObjectMethod {
                    checker.local_classes[checker.expressions[value].alternate].method_body
                } else { value };
                if index >= 0 && instance.file >= 0 && instance.nominal && checker.all_declarations[instance.owner].class_declaration {
                    let supplied = arrow_call_signature(checker, source, checker.declarations, checker.expressions, checker.expressions[index]);
                    var arity = CallbackArityError {};
                    let required = if supplied.known { supplied.minimum } else { 0 };
                    parameters = declared_member_callback(checker, instance, name, arity, required);
                    parameters = check_member_callback_arity(checker, parameters, arity, required);
                    types.declared_callback = parameters.start >= 0 || arity.minimum > arity.maximum;
                    let actual = check_expression(checker, source, path, checker.declarations, checker.expressions, owner, child,
                                                  report, context, array, parameters, imported_object, types, true, nested_array);
                    // Assertions are checked for overlap at the enclosing expression.
                    if types.declared_callback && (object.start < checker.asserted_context.start ||
                                                   object.start >= checker.asserted_context.end) {
                        check_assigned_member_result(checker, source, path, index, offset, arity, parameters);
                    }
                    return actual;
                }
            }
            var indexed = false;
            let start = checker.union_callback_targets.len;
            var property = contextual_declared_member(checker, view, name, kind == ExpressionKind.Arrow, indexed);
            // A concrete callback declared by the wrapper takes precedence
            // over inference from a constraint on its type argument.
            if property.file < 0 && kind == ExpressionKind.Arrow && contextual_types.bound_object >= 0 &&
               checker.union_callback_targets.len == start {
                let bound = checker.declared_types[contextual_types.bound_object];
                property = contextual_declared_member(checker, bound, name, true, indexed);
            }
            if property.file < 0 && kind == ExpressionKind.Arrow && contextual_types.object_function >= 0 &&
               object.start < object.end && checker.union_callback_targets.len == start {
                var formal = contextual_object_argument(checker, source, owner, object, contextual_types);
                if formal.file == checker.file_id && signature_atom(checker, formal.syntax) {
                    let key = object_member_name(source, checker.type_members[formal.syntax.start].token);
                    let parameter = declared_type_parameter(checker, formal, key, formal.owner);
                    if parameter >= 0 { formal.syntax = parameter_constraint(checker, parameter); }
                }
                if formal.file == checker.file_id && formal.syntax.start < formal.syntax.end {
                    let node .= checker.type_members[formal.syntax.start];
                    if node.kind == TypeSyntaxKind.Mapped || (node.end < formal.syntax.end && checker.type_members[node.end].intersection) {
                        property = contextual_declared_member(checker, formal, name, true, indexed);
                    }
                }
            }
            let targets = checker.union_callback_targets[start..];
            if kind == ExpressionKind.Arrow {
                let callable, signature = declared_callable_type(checker, contextual_callback_member(checker, property));
                let index = ungroup(checker.expressions, child);
                if callable.file >= 0 {
                    let nodes = declared_type_members(checker, callable.file);
                    let text = declared_type_source(checker, callable.file);
                    let _, maximum = factory_call_arity(nodes, text, signature.parameters);
                    let supplied = arrow_call_signature(checker, source, checker.declarations, checker.expressions, checker.expressions[index]);
                    if maximum >= 0 && supplied.known && supplied.minimum > maximum {
                        // No contextual parameter types are available when
                        // the caller cannot supply all required arguments.
                        let actual = check_expression(checker, source, path, checker.declarations, checker.expressions, owner,
                                                      child, report, context, array, parameters, imported_object, types, true, nested_array);
                        report_declared_callback_arity(checker, source, path, index, offset, callable, signature, supplied.minimum, maximum);
                        return actual;
                    }
                }
                let key = if !indexed && targets.len == 0 { name } else { "" };
                parameters = contextual_declared_signature_callback(checker, callable, signature, key, key_offset);
                types.declared_callback = parameters.start >= 0;
                let result = mapped_callback_annotation(checker, callable, signature.returns, key);
                if types.declared_callback && !indexed && targets.len == 0 {
                    types.declared_object = callback_result_element(checker, source, checker.expressions[index], callable, signature);
                }
                if (indexed || targets.len > 1 || result.file >= 0) && types.declared_callback && property.file == checker.file_id &&
                   (object.start < checker.asserted_context.start || object.start >= checker.asserted_context.end) {
                    let actual = check_expression(checker, source, path, checker.declarations, checker.expressions, owner,
                                                  child, report, context, array, parameters, imported_object, types, true, nested_array);
                    if targets.len > 1 {
                        check_union_callback_result(checker, source, path, index, offset, parameters, targets);
                    } else {
                        check_assigned_member_result(checker, source, path, index, offset,
                                                     CallbackArityError { callable: property }, parameters, true, result);
                    }
                    return actual;
                }
            } else if kind == ExpressionKind.Object {
                types.declared_object = remember_declared_type(checker, property);
                if contextual_types.declared_object >= 0 && !indexed {
                    child_context = bound_object_context(checker, source, owner, property);
                }
            }
        }
    }
    return check_expression(checker, source, path, checker.declarations, checker.expressions, owner, child, report,
                            child_context, array, parameters, imported_object, types, true, nested_array);
}
