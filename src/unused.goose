// Key reads by the declaration position so a shadowing name does not keep an
// outer binding alive. Only the reporting pass records expression reads.
fn record_type_parameter_read(checker: Checker&, source: const u8[:], name: const u8[:]) {
    let nodes = checker.type_members;
    var depth = checker.arrow_scopes.len;
    while depth > 0 {
        depth -= 1;
        let scope .= checker.arrow_scopes[depth];
        let index = find_type_parameter(nodes, source, name, scope.generic_start, scope.generic_end);
        if index >= 0 { insert(checker.read_bindings, nodes[index].token.start, true); return; }
    }
    var index = find_type_parameter(nodes, source, name, checker.generic_start, checker.generic_end);
    if index < 0 {
        let span = checker.local_alias_generics;
        index = find_type_parameter(nodes, source, name, span.start, span.end);
    }
    if index < 0 {
        let span = checker.enclosing_class_generics;
        index = find_type_parameter(nodes, source, name, span.start, span.end);
    }
    if index >= 0 { insert(checker.read_bindings, nodes[index].token.start, true); }
}

fn unused_binding(checker: Checker&, source: const u8[:], path: const u8[:], token: Token,
                  type_only: bool, allow_underscore: bool = false) {
    if token.start >= token.end || contains(checker.read_bindings, token.start) { return; }
    let name = source[token.start..token.end];
    if allow_underscore && (name[0] == '_' || name == "this") { return; }
    seek_diagnostic(checker, source, token.start);
    append_diagnostic_position(checker.diagnostics, path, checker.position, true);
    checker.diagnostics.text.append(if type_only { "TS6196: '" } else { "TS6133: '" });
    checker.diagnostics.text.append(name);
    checker.diagnostics.text.append(if type_only { "' is declared but never used.\n" }
                                    else { "' is declared but its value is never read.\n" });
    checker.failed = true;
}

fn unused_generics(checker: Checker&, source: const u8[:], path: const u8[:], start: i64, end: i64) {
    if start >= end { return; }
    var at = start;
    var count = 0;
    var all_unused = true;
    while at < end {
        let node .= checker.type_members[at];
        if node.end <= at || node.end > end { return; }
        if source[node.token.start] == '_' || contains(checker.read_bindings, node.token.start) { all_unused = false; }
        count += 1;
        at = node.end;
    }
    if count > 1 && all_unused {
        var offset = checker.type_members[start].token.start;
        while offset > 0 && source[offset - 1] <= ' ' { offset -= 1; }
        if offset > 0 && source[offset - 1] == '<' { offset -= 1; }
        seek_diagnostic(checker, source, offset);
        append_diagnostic_position(checker.diagnostics, path, checker.position, true);
        checker.diagnostics.text.append("TS6205: All type parameters are unused.\n");
        checker.failed = true;
        return;
    }
    at = start;
    while at < end {
        let node .= checker.type_members[at];
        unused_binding(checker, source, path, node.token, true, true);
        at = node.end;
    }
}

fn record_declaration_read(checker: Checker&, owner: i64, target: i64) {
    let decl .= checker.declarations[target];
    if target == owner || (decl.class_declaration && target < owner && owner <= target + decl.class_member_count) ||
       (decl.namespace_declaration && target < owner && owner < decl.namespace_end) { return; }
    insert(checker.read_bindings, decl.name.start, true);
}

// Calls may resolve a signature without checking the callee as a leaf.
fn record_name_read(checker: Checker&, source: const u8[:], owner: i64, token: Token, expression: i64) {
    let name = source[token.start..token.end];
    if owner >= 0 {
        let arrow = arrow_parameter(checker, source, checker.expressions, owner, name);
        if arrow >= 0 { record_arrow_read(checker, source, arrow, name); return; }
        let local = if expression >= 0 { local_reference(checker, expression) } else { visible_local(checker, name) };
        if local >= 0 { record_local_read(checker, local); return; }
        let parameter = find_parameter(checker, source, checker.declarations[owner], name);
        if parameter >= 0 { insert(checker.read_bindings, checker.parameters[parameter].name.start, true); return; }
        if checker.declarations[owner].namespace_owner >= 0 {
            let scoped = lexical_namespace_member(checker, source, name, false);
            if scoped >= 0 { record_declaration_read(checker, owner, scoped); return; }
        }
    }
    let symbol = get(checker.symbols, name);
    if symbol != null { record_declaration_read(checker, owner, symbol); }
}

fn record_local_read(checker: Checker&, local: i64) {
    let binding .= checker.locals[local];
    if binding.function_binding {
        for &scope in checker.arrow_scopes {
            if scope.expression == binding.initializer { return; }
        }
    }
    insert(checker.read_bindings, binding.name.start, true);
}

fn record_pattern_reads(checker: Checker&, source: const u8[:], owner: i64, pattern: const Expression&, value: i64) {
    if pattern.kind != ExpressionKind.Object || value < 0 { return; }
    var next = pattern.left;
    while next >= 0 {
        let item .= checker.expressions[next];
        if item.alternate < 0 && !spells(source, item.token, "...") {
            record_named_member_read(checker, source, owner, value, item.token);
        }
        next = item.right;
    }
}

fn record_member_read(checker: Checker&, source: const u8[:], owner: i64, access: const Expression&, write: bool = false) {
    let expressions = checker.expressions;
    var key = access.token;
    if access.kind == ExpressionKind.Element {
        if access.right < 0 { return; }
        key = expressions[ungroup(expressions, access.right)].token;
        if key.kind != TokenKind.String && key.kind != TokenKind.Number {
            if expressions[access.right].kind == ExpressionKind.Leaf && key.kind == TokenKind.Identifier {
                record_named_member_read(checker, source, owner, access.left, key, write, true);
            }
            let first, last, _ = expression_annotation(checker, source, checker.declarations, expressions, owner, access.right);
            for &node in checker.type_members[first..last] {
                if node.kind == TypeSyntaxKind.Name && node.token.kind == TokenKind.String {
                    record_named_member_read(checker, source, owner, access.left, node.token, write);
                }
            }
            return;
        }
    }
    record_named_member_read(checker, source, owner, access.left, key, write);
}

fn record_named_member_read(checker: Checker&, source: const u8[:], owner: i64, value: i64, key: Token,
                            write: bool = false, computed: bool = false) {
    let expressions = checker.expressions;
    let receiver = ungroup(expressions, value);
    var parent = -1;
    var static = false;
    if expressions[receiver].kind == ExpressionKind.Leaf && spells(source, expressions[receiver].token, "this") {
        parent = class_this_owner(checker, source, expressions, owner);
        static = checker.declarations[owner].static_member;
    } else {
        let shape = iterator_class_type(checker, source, expressions, owner, receiver);
        parent = shape.origin - checker.declaration_base;
        static = shape.static;
        if parent < 0 && expressions[receiver].kind == ExpressionKind.Leaf {
            let local = local_reference(checker, receiver);
            if local >= 0 && checker.locals[local].initializer >= 0 {
                let initializer .= expressions[ungroup(expressions, checker.locals[local].initializer)];
                if initializer.kind == ExpressionKind.Call && initializer.construct {
                    parent = class_value_origin(checker, source, expressions, owner, initializer.left) - checker.declaration_base;
                }
            }
        }
    }
    if parent < 0 || parent >= checker.declarations.len { return; }
    let name = object_member_name(source, key);
    for index in parent + 1..parent + 1 + checker.declarations[parent].class_member_count {
        let member .= checker.declarations[index];
        if member.static_member != static || member.static_block { continue; }
        if write && member.accessor != 's' { continue; }
        if computed {
            if member.computed_key >= 0 && spells(source, expressions[member.computed_key].token, name) {
                insert(checker.read_bindings, member.name.start, true);
            }
            continue;
        }
        if member.computed_key < 0 && object_member_name(source, member.name) == name && index != owner {
            insert(checker.read_bindings, member.name.start, true);
        }
        if spells(source, member.name, "constructor") {
            for &formal in checker.parameters[member.parameter_start..member.parameter_end] {
                if formal.property && spells(source, formal.name, name) {
                    // Property usage is independent of reads of the constructor argument.
                    insert(checker.read_bindings, formal.property_start, true);
                }
            }
        }
    }
}

fn private_binding(source: const u8[:], start: i64, name: Token) -> bool {
    if source[name.start] == '#' { return true; }
    if start < 0 { return false; }
    var modifier = scan(source, start);
    while modifier.start < name.start {
        if spells(source, modifier, "private") { return true; }
        if modifier.end <= modifier.start { break; }
        modifier = scan(source, modifier.end);
    }
    return false;
}

fn unused_private_members(checker: Checker&, source: const u8[:], path: const u8[:], start: i64, end: i64) {
    for index in start..end {
        let member .= checker.declarations[index];
        if member.static_block || member.ambient || member.overload_signature { continue; }
        if spells(source, member.name, "constructor") {
            for &formal in checker.parameters[member.parameter_start..member.parameter_end] {
                if !formal.property || !private_binding(source, formal.property_start, formal.name) ||
                   contains(checker.read_bindings, formal.property_start) { continue; }
                seek_diagnostic(checker, source, formal.name.start);
                append_diagnostic_position(checker.diagnostics, path, checker.position, true);
                checker.diagnostics.text.append("TS6138: Property '");
                checker.diagnostics.text.append(source[formal.name.start..formal.name.end]);
                checker.diagnostics.text.append("' is declared but its value is never read.\n");
                checker.failed = true;
            }
            continue;
        }
        if !private_binding(source, member.statement_start, member.name) { continue; }
        if member.computed_key >= 0 {
            let key .= checker.expressions[member.computed_key];
            if key.kind != ExpressionKind.Leaf { continue; }
            let close = scan(source, key.token.end);
            if spells(source, close, "]") {
                var name = member.name;
                name.end = close.end;
                unused_binding(checker, source, path, name, false);
            }
            continue;
        }
        var paired = false;
        if member.accessor != 0 {
            for &other in checker.declarations[start..index] {
                if other.accessor != 0 && other.static_member == member.static_member &&
                   spells(source, other.name, source[member.name.start..member.name.end]) { paired = true; break; }
            }
        }
        if !paired { unused_binding(checker, source, path, member.name, false); }
    }
}

fn record_arrow_read(checker: Checker&, source: const u8[:], arrow: i64, name: const u8[:]) {
    let node .= checker.expressions[arrow];
    if node.kind == ExpressionKind.Leaf { return; }
    if node.binding < 0 { insert(checker.read_bindings, node.token.start, true); return; }
    var pattern = node.binding;
    loop {
        let binding .= checker.expressions[pattern];
        if binding.kind == ExpressionKind.Leaf { insert(checker.read_bindings, binding.token.start, true); return; }
        if binding.kind == ExpressionKind.BindingDefault { pattern = binding.left; continue; }
        var next = binding.left;
        while next >= 0 {
            let item .= checker.expressions[next];
            if item.left >= 0 && binding_contains(source, checker.expressions, item.left, name) { pattern = item.left; break; }
            next = item.right;
        }
        if next < 0 { return; }
    }
}

fn unused_group(checker: Checker&, source: const u8[:], path: const u8[:], token: Token, pattern: bool) {
    seek_diagnostic(checker, source, token.start);
    append_diagnostic_position(checker.diagnostics, path, checker.position, true);
    checker.diagnostics.text.append(if pattern { "TS6198: All destructured elements are unused.\n" }
                                    else { "TS6199: All variables are unused.\n" });
    checker.failed = true;
}

recursive fn all_pattern_elements_unused(checker: Checker&, source: const u8[:], index: i64) -> bool {
    let nodes = checker.expressions;
    let pattern .= nodes[index];
    if has_object_rest_binding(source, nodes, index) { return false; }
    var next = pattern.left;
    while next >= 0 {
        let item .= nodes[next];
        next = item.right;
        if item.left < 0 { continue; }
        let element .= nodes[item.left];
        let child = if element.kind == ExpressionKind.BindingDefault { element.left } else { item.left };
        let leaf .= nodes[child];
        if leaf.kind != ExpressionKind.Leaf {
            if !all_pattern_elements_unused(checker, source, child) { return false; }
        } else if contains(checker.read_bindings, leaf.token.start) ||
                  ((pattern.kind == ExpressionKind.Array || item.token.start != leaf.token.start) &&
                   source[leaf.token.start] == '_') { return false; }
    }
    return true;
}

recursive fn unused_pattern(checker: Checker&, source: const u8[:], path: const u8[:], index: i64,
                            allow_underscore: bool = false) {
    let nodes = checker.expressions;
    let pattern .= nodes[index];
    if pattern.kind == ExpressionKind.Leaf {
        unused_binding(checker, source, path, pattern.token, false, allow_underscore);
        return;
    }
    if pattern.kind == ExpressionKind.BindingDefault {
        unused_pattern(checker, source, path, pattern.left, allow_underscore);
        return;
    }
    let rest = has_object_rest_binding(source, nodes, index);
    let array = pattern.kind == ExpressionKind.Array;
    var next = pattern.left;
    var count = 0;
    while next >= 0 {
        let item .= nodes[next];
        next = item.right;
        if item.left >= 0 { count += 1; }
    }
    if count > 1 && all_pattern_elements_unused(checker, source, index) {
        unused_group(checker, source, path, pattern.token, true);
        return;
    }
    next = pattern.left;
    while next >= 0 {
        let item .= nodes[next];
        if item.left >= 0 && (!rest || spells(source, item.token, "...")) {
            unused_pattern(checker, source, path, item.left, array || item.token.start != nodes[item.left].token.start);
        }
        next = item.right;
    }
}

fn check_signature_generics(checker: Checker&, source: const u8[:], path: const u8[:]) {
    let nodes = checker.type_members;
    for index in nodes.len {
        let node .= nodes[index];
        if node.kind == TypeSyntaxKind.GenericFunction && node.arguments > 0 {
            var end = index + 1;
            for count in node.arguments { end = nodes[end].end; }
            unused_generics(checker, source, path, index + 1, end);
        } else if node.kind == TypeSyntaxKind.Infer && index + 1 < nodes.len {
            unused_binding(checker, source, path, nodes[index + 1].token, true, true);
        }
    }
}

// Merged interfaces share type parameter symbols, including interfaces
// augmenting a class. A read in any fragment counts for the whole group.
fn merge_generic_reads(checker: Checker&, source: const u8[:]) {
    var groups = HashTable<const u8[:], i64> {};
    for index in checker.declarations.len {
        let decl .= checker.declarations[index];
        if (!decl.interface_type && !decl.class_declaration) || decl.generic_count == 0 { continue; }
        let name = source[decl.name.start..decl.name.end];
        let head: i64 = get_or_insert(groups, name, index);
        if head == index { continue; }
        let first .= checker.declarations[head];
        if decl.namespace_owner != first.namespace_owner { continue; }
        var at = decl.generic_start;
        while at < decl.generic_end {
            let token = checker.type_members[at].token;
            let other = find_type_parameter(checker.type_members, source, source[token.start..token.end],
                                            first.generic_start, first.generic_end);
            if other >= 0 {
                if contains(checker.read_bindings, token.start) {
                    insert(checker.read_bindings, checker.type_members[other].token.start, true);
                }
                insert(checker.read_bindings, token.start, true);
            }
            at = checker.type_members[at].end;
        }
    }
}

fn unused_variable_list(checker: Checker&, source: const u8[:], start: i64) -> i64 {
    var index = start;
    while index < checker.declarations.len {
        let decl .= checker.declarations[index];
        index += 1;
        if decl.binding_leaf { continue; }
        if decl.binding_pattern >= 0 {
            if !all_pattern_elements_unused(checker, source, decl.binding_pattern) { return start; }
        } else if contains(checker.read_bindings, decl.name.start) { return start; }
        if decl.ends_statement { return index; }
    }
    return start;
}

fn identifier_byte(byte: u8) -> bool {
    return identifier_start(byte) || (byte >= '0' && byte <= '9') || byte >= 128;
}

// Any other mention of an imported name counts as a use, even in a comment, so
// a shadowed or commented name can hide an unused import but never invent one.
// Comments ahead of the first statement use no names, unless they link one.
fn unlinked_header(checker: Checker&, source: const u8[:]) -> i64 {
    if checker.javascript { return 0; }
    let end = scan(source, 0).start;
    for at in end {
        if source[at] == '@' && ((at > 0 && source[at - 1] == '{') || source[at..min(at + 4, end)] == "@see") { return 0; }
    }
    return end;
}

fn import_mentioned(checker: Checker&, source: const u8[:], name: const u8[:]) -> bool {
    var next = 0;
    var skip_start = -1;
    var skip_end = -1;
    var at = unlinked_header(checker, source);
    while at + name.len <= source.len {
        if at > skip_end {
            skip_start = source.len;
            skip_end = source.len;
            while next < checker.declarations.len {
                let decl .= checker.declarations[next];
                next += 1;
                if !decl.module_import || decl.qualified_import || decl.name.end <= at { continue; }
                skip_start = decl.statement_start;
                skip_end = decl.name.end;
                break;
            }
        }
        if at >= skip_start && at < skip_end { at = skip_end; continue; }
        if source[at] == name[0] && source[at..at + name.len] == name &&
           (at == 0 || !identifier_byte(source[at - 1])) && !identifier_byte(byte_at(source, at + name.len)) {
            let member = at > 0 && source[at - 1] == '.' && (at < 2 || source[at - 2] != '.');
            if !member { return true; }
        }
        at += 1;
    }
    return false;
}

fn check_unused_imports(checker: Checker&, source: const u8[:], path: const u8[:], specifiers: const ExportSpecifier[:],
                        jsx_name: const u8[:], fragment_name: const u8[:]) {
    var has_fragment = false;
    for &expression in checker.expressions {
        if expression.kind == ExpressionKind.Jsx && byte_at(source, expression.token.start + 1) == '>' { has_fragment = true; break; }
    }
    for &decl in checker.declarations {
        if !decl.module_import || decl.qualified_import || !decl.named_import || decl.ambient || decl.exported ||
           decl.reexport || decl.namespace_owner >= 0 { continue; }
        var unused: i64[>..] = [];
        for index in decl.export_start..decl.export_end {
            let local = specifiers[index].public_name;
            let name = source[local.start..local.end];
            if name.len == 0 || name == jsx_name || (has_fragment && name == fragment_name) ||
               (name[0] == '_' && !decl.import_equals) { continue; }
            if !import_mentioned(checker, source, name) { unused.push(index); }
        }
        if unused.len > 1 && unused.len == decl.export_end - decl.export_start {
            seek_diagnostic(checker, source, decl.statement_start);
            append_diagnostic_position(checker.diagnostics, path, checker.position, true);
            checker.diagnostics.text.append("TS6192: All imports in import declaration are unused.\n");
            checker.failed = true;
            continue;
        }
        for index in unused { unused_binding(checker, source, path, specifiers[index].public_name, decl.type_only_reference); }
    }
}

// A type parameter of a global class or interface may be used by a merged
// declaration in another file, so tsc leaves it alone.
fn merged_across_files(program: Program&, checker: Checker&, source: const u8[:], decl: const Declaration&) -> bool {
    if checker.is_module || decl.namespace_owner >= 0 || (!decl.class_declaration && !decl.interface_type) { return false; }
    let name = source[decl.name.start..decl.name.end];
    for &file, index in program.parsed {
        if index == checker.file_id || file.is_module { continue; }
        let text = program.sources[file.source.start..file.source.end];
        for &other in program.declarations[file.declarations.start..file.declarations.end] {
            if other.namespace_owner < 0 && (other.class_declaration || other.interface_type) &&
               text[other.name.start..other.name.end] == name { return true; }
        }
    }
    return false;
}

fn check_unused_bindings(program: Program&, checker: Checker&, source: const u8[:], path: const u8[:], exports: const ExportSpecifier[:],
                         locals: bool, parameters: bool, jsx_name: const u8[:],
                         fragment_name: const u8[:]) {
    if locals { check_unused_imports(checker, source, path, exports, jsx_name, fragment_name); }
    if parameters {
        check_signature_generics(checker, source, path);
        merge_generic_reads(checker, source);
    }
    if locals {
        for &decl in checker.declarations {
            if !decl.export_list || decl.reexport { continue; }
            for specifier in exports[decl.export_start..decl.export_end] {
                let name = source[specifier.local.start..specifier.local.end];
                let value = get(checker.symbols, name);
                if value != null { insert(checker.read_bindings, checker.declarations[value].name.start, true); }
                let alias = get(checker.aliases, name);
                if alias != null { insert(checker.read_bindings, checker.declarations[alias].name.start, true); }
            }
        }
        for &alias in checker.local_type_aliases { unused_binding(checker, source, path, alias.name, true); }
    }
    var grouped_end = 0;
    for index in checker.declarations.len {
        let decl .= checker.declarations[index];
        if decl.ambient || decl.overload_signature || (decl.module_import && !decl.qualified_import) || decl.export_list ||
           decl.executable_statement || decl.static_block { continue; }
        if locals && decl.class_declaration {
            unused_private_members(checker, source, path, index + 1, index + 1 + decl.class_member_count);
        }
        if parameters {
            if decl.generic_count > 0 && !merged_across_files(program, checker, source, decl) { unused_generics(checker, source, path, decl.generic_start, decl.generic_end); }
            if decl.function_declaration && decl.body >= 0 {
                for &formal in checker.parameters[decl.parameter_start..decl.parameter_end] {
                    if !formal.property && formal.binding < 0 {
                        unused_binding(checker, source, path, formal.name, false, true);
                    }
                }
            }
        }
        if locals && (checker.is_module || decl.namespace_owner >= 0) && !decl.exported && !decl.class_member &&
           !decl.anonymous && !decl.local_class && !decl.binding_leaf {
            if index < grouped_end { continue; }
            if decl.starts_statement && !decl.ends_statement && module_variable_declaration(source, decl) {
                grouped_end = unused_variable_list(checker, source, index);
                if grouped_end > index {
                    unused_group(checker, source, path, decl.keyword, false);
                    continue;
                }
            }
            if decl.binding_pattern >= 0 { unused_pattern(checker, source, path, decl.binding_pattern); }
            else {
                unused_binding(checker, source, path, decl.name, decl.alias || decl.class_declaration || decl.enum_declaration,
                               decl.resource != ResourceKind.None);
            }
        }
    }
    var grouped = HashTable<i64, bool> {};
    if locals {
        for &statement in checker.statements {
            if statement.kind != StatementKind.Local || statement.alternate <= statement.child + 1 { continue; }
            var count = 0;
            var unused = true;
            for &binding in checker.locals[statement.child..statement.alternate] {
                if binding.binding_owner != statement.token.start { continue; }
                if binding.binding_root >= 0 || contains(checker.read_bindings, binding.name.start) { unused = false; break; }
                count += 1;
            }
            if unused && count > 1 {
                unused_group(checker, source, path, statement.token, false);
                insert(grouped, statement.token.start, true);
            }
        }
    }
    var previous_pattern = -1;
    for &binding, index in checker.locals {
        if !checker.is_module && checker.local_states[index].file_variable { continue; }
        if binding.catch_parameter || contains(grouped, binding.binding_owner) { continue; }
        if (binding.parameter_binding && parameters) || (!binding.parameter_binding && locals) {
            if binding.binding_root >= 0 {
                if previous_pattern != binding.binding_root { unused_pattern(checker, source, path, binding.binding_root); }
                previous_pattern = binding.binding_root;
                continue;
            }
            unused_binding(checker, source, path, binding.name, binding.class_binding || binding.enum_binding >= 0,
                           binding.parameter_binding || binding.binding_source >= 0 || binding.iteration_source >= 0);
        }
    }
    if parameters {
        for &node in checker.expressions {
            if node.kind == ExpressionKind.ArrowParameter {
                if node.binding >= 0 { unused_pattern(checker, source, path, node.binding); }
                else { unused_binding(checker, source, path, node.token, false, true); }
            } else if node.kind == ExpressionKind.Arrow {
                unused_generics(checker, source, path, node.generic_start, node.generic_end);
            }
        }
    }
}
