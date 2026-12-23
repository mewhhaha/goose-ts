// Match only names in the namespace used at the error site. Keep the
// innermost binding on a tie, before looking at library declarations.
struct NameSuggestion {
    name: const u8[:],
    best: const u8[:] = "",
    distance: i64,
}

fn consider_name(search: NameSuggestion&, candidate: const u8[:]) {
    if candidate.len == 0 || search.name == candidate { return; }
    let distance = property_spelling_distance(search.name, candidate, search.distance);
    if distance < search.distance {
        search.best = candidate;
        search.distance = distance;
    }
}

fn consider_names(search: NameSuggestion&, names: const u8[:]) {
    var start = 0;
    while start < names.len {
        var end = start;
        while end < names.len && names[end] != ' ' { end += 1; }
        consider_name(search, names[start..end]);
        start = end + 1;
    }
}

fn suggest_library_name(search: NameSuggestion&, libraries: i64, type_name: bool) {
    if (libraries & LIB_ES5) != 0 {
        consider_names(search, if type_name { ES5_TYPE_NAMES } else { ES5_VALUE_NAMES });
    }
    if (libraries & LIB_COLLECTIONS) != 0 {
        consider_names(search, "Map Set WeakMap WeakSet");
        if type_name { consider_names(search, "ReadonlyMap ReadonlySet"); }
    }
    if (libraries & LIB_PROMISE) != 0 { consider_name(search, "Promise"); }
    if (libraries & LIB_SYMBOL) != 0 { consider_name(search, "Symbol"); }
    if (libraries & LIB_BIGINT) != 0 { consider_names(search, "BigInt BigInt64Array BigUint64Array"); }
    if (libraries & LIB_ES2015_CORE) != 0 && type_name { consider_names(search, ES2015_CORE_TYPE_NAMES); }
    if (libraries & LIB_DOM) != 0 {
        for bucket in DOM_TYPE_NAMES.len {
            consider_names(search, if type_name { DOM_TYPE_NAMES[bucket] } else { DOM_VALUE_NAMES[bucket] });
        }
    }
    if (libraries & LIB_WORKER) != 0 {
        for bucket in WORKER_TYPE_NAMES.len {
            consider_names(search, if type_name { WORKER_TYPE_NAMES[bucket] } else { WORKER_VALUE_NAMES[bucket] });
        }
    }
}

// The current namespace contributes private names as well as exports.
// Other declarations of the same namespace contribute only visible exports.
fn suggest_namespace_names(checker: Checker&, source: const u8[:], search: NameSuggestion&,
                           parent: i64, type_name: bool) {
    var scope = parent;
    while scope >= 0 {
        for &space, index in checker.declarations {
            if !space.namespace_declaration || !same_namespace_scope(source, checker.declarations, scope, index) { continue; }
            var next = index + 1;
            while next < space.namespace_end {
                let current = next;
                let child .= checker.declarations[current];
                next = if child.namespace_declaration { child.namespace_end } else { current + 1 };
                if index != scope && !exported_namespace_child(checker.declarations, child) { continue; }
                if !namespace_child_binding(child) { continue; }
                if type_name {
                    if !child.alias && !child.class_declaration && !child.enum_declaration { continue; }
                } else if child.alias || (child.namespace_declaration && !instantiated_namespace(checker, source, current)) {
                    continue;
                }
                consider_name(search, source[child.name.start..child.name.end]);
            }
        }
        if search.best.len > 0 { return; }
        scope = checker.declarations[scope].namespace_owner;
    }
}

// Check the type namespace only after value lookup has failed. A variable
// with the same name as a type is a normal value reference.
fn type_only_name(checker: Checker&, source: const u8[:], owner: i64, name: const u8[:]) -> bool {
    // The value expression in "class C<T> extends ..." is outside T's scope.
    let heritage = owner >= 0 && checker.declarations[owner].class_declaration;
    return name == "number" || name == "string" || name == "boolean" ||
           name == "any" || name == "unknown" || name == "never" ||
           contains(checker.aliases, name) || local_type_alias(checker, name, checker.position.offset) >= 0 ||
           (owner >= 0 && checker.declarations[owner].namespace_owner >= 0 && lexical_namespace_member(checker, source, name, true) >= 0) ||
           (!heritage && declared_type_parameter(checker, source, name)) || global_binding(checker, name).has_type ||
           standard_type(checker.libraries, name) || (checker.atomics_pause && name == "Atomics");
}

// A local export can name a type or a value. A runtime export also resolves
// the value separately and can get a different spelling suggestion.
fn report_unknown_export(checker: Checker&, path: const u8[:], name: const u8[:], type_only: bool) {
    var search = NameSuggestion { name: name, distance: (name.len * 2 / 5 + 1) * 10 };
    for entry in checker.symbols.slots {
        if entry.tag != 0 { consider_name(search, entry.key); }
    }
    for entry in checker.namespace_declarations.slots {
        if entry.tag != 0 { consider_name(search, entry.key); }
    }
    for entry in checker.imports.slots {
        if entry.tag != 0 { consider_name(search, entry.key); }
    }
    var value = search;
    for entry in checker.aliases.slots {
        if entry.tag != 0 { consider_name(search, entry.key); }
    }
    if value.best.len == 0 { suggest_library_name(value, checker.libraries, false); }
    if search.best.len == 0 {
        search = value;
        suggest_library_name(search, checker.libraries, true);
    }
    if !type_only && value.best != search.best {
        report_unknown_name(checker.diagnostics, path, checker.position, name, value.best);
    }
    report_unknown_name(checker.diagnostics, path, checker.position, name, search.best);
}

fn unresolved_name(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                   name: const u8[:], type_name: bool, shorthand: bool = false, spelling: const u8[:] = "") {
    if resolve_namespace_import(checker, source, path, owner, name) { return; }
    if !type_name && type_only_name(checker, source, owner, name) {
        if name == "Promise" || name == "Symbol" || name == "Map" || name == "Set" ||
           name == "WeakMap" || name == "WeakSet" {
            append_diagnostic_position(checker.diagnostics, path, checker.position);
            checker.diagnostics.text.append("TS2585: '");
            checker.diagnostics.text.append(name);
            checker.diagnostics.text.append("' only refers to a type, but is being used as a value here. Do you need to change your target library? Try changing the 'lib' compiler option to es2015 or later.\n");
        } else {
            report_invalid_import_value(checker.diagnostics, path, checker.position, name, false, false);
        }
        return;
    }
    let display = if spelling.len > 0 { spelling } else { name };
    var search = NameSuggestion { name: name, distance: (name.len * 2 / 5 + 1) * 10 };
    if !type_name {
        var depth = checker.arrow_scopes.len;
        while depth > 0 {
            depth -= 1;
            let frame .= checker.arrow_scopes[depth];
            if frame.owner != owner { break; }
            var next = frame.first_parameter;
            while next >= 0 {
                let parameter .= checker.expressions[next];
                let token = parameter.token;
                if parameter.binding < 0 { consider_name(search, source[token.start..token.end]); }
                next = parameter.right;
            }
        }
        if owner >= 0 && owner < checker.declarations.len {
            let declaration .= checker.declarations[owner];
            // Binding has finished and the live scope table has been unwound.
            if declaration.local_start >= 0 {
                for index in declaration.local_start..declaration.local_end {
                    let scope_index = checker.local_states[index].scope;
                    if scope_index < 0 { continue; }
                    let scope .= checker.statements[scope_index];
                    if scope.token.start <= checker.position.offset && checker.position.offset < scope.scope_end {
                        let token = checker.locals[index].name;
                        consider_name(search, source[token.start..token.end]);
                    }
                }
            }
            for index in declaration.parameter_start..declaration.parameter_end {
                let token = checker.parameters[index].name;
                consider_name(search, source[token.start..token.end]);
            }
        }
    }
    if search.best.len == 0 && owner >= 0 && owner < checker.declarations.len {
        suggest_namespace_names(checker, source, search, checker.declarations[owner].namespace_owner, type_name);
    }
    if search.best.len > 0 {
        report_unknown_name(checker.diagnostics, path, checker.position, display, search.best, shorthand);
        return;
    }
    // Script globals share a scope with the earlier library declarations.
    // Module bindings instead live inside that scope.
    if !checker.is_module { suggest_library_name(search, checker.libraries, type_name); }
    if type_name {
        for entry in checker.aliases.slots {
            if entry.tag != 0 { consider_name(search, entry.key); }
        }
    } else {
        for entry in checker.symbols.slots {
            if entry.tag != 0 { consider_name(search, entry.key); }
        }
        for entry in checker.namespace_declarations.slots {
            if entry.tag == 0 { continue; }
            var candidate = search;
            consider_name(candidate, entry.key);
            if candidate.distance < search.distance && instantiated_namespace(checker, source, entry.value) {
                // Compare decoded names but quote the declaration as written.
                // An import alias keeps its own name, not the target's.
                let token = checker.declarations[entry.value].name;
                if module_export_name(checker, source, token) == entry.key {
                    candidate.best = source[token.start..token.end];
                }
                search = candidate;
            }
        }
    }
    for entry in checker.imports.slots {
        if entry.tag != 0 && ((type_name && entry.value.member.has_type) ||
           (!type_name && !entry.value.type_only && entry.value.member.has_value)) {
            consider_name(search, entry.key);
        }
    }
    for entry in checker.global_bindings.slots {
        if entry.tag != 0 && (if type_name { entry.value.has_type } else { entry.value.has_value }) {
            consider_name(search, entry.key);
        }
    }
    if checker.is_module && search.best.len == 0 { suggest_library_name(search, checker.libraries, type_name); }
    report_unknown_name(checker.diagnostics, path, checker.position, display, search.best, shorthand);
}
