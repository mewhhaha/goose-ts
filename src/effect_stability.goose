import project;
import std;

fn unstable_jsdoc(source: const u8[:], statement: i64) -> bool {
    var end = statement;
    while end > 0 && source[end - 1] <= ' ' { end -= 1; }
    if end < 5 || source[end - 2..end] != "*/" { return false; }
    let start = rfind(source[..end - 2], "/*");
    if start < 0 || source[start + 2] != '*' { return false; }
    var at = start + 3;
    while at < end - 2 {
        while at < end - 2 && (source[at] <= ' ' || source[at] == '*') { at += 1; }
        let line = min(next_line_break(source, at), end - 2);
        let tag = "@stability";
        if starts_with(source[at..line], tag) && at + tag.len < line && source[at + tag.len] <= ' ' {
            at += tag.len;
            while at < line && source[at] <= ' ' { at += 1; }
            var last = line;
            while last > at && source[last - 1] <= ' ' { last -= 1; }
            return source[at..last] == "unstable";
        }
        at = line + 1;
    }
    return false;
}

fn append_stability_module(package: const u8[:], path: const u8[:], output: u8[>..]&) {
    var relative = path;
    let prefixes: const u8[:][5] = ["dist/dts/", "dist/esm/", "dist/cjs/", "src/", "dist/"];
    for prefix in prefixes {
        if starts_with(relative, prefix) { relative = relative[prefix.len..]; break; }
    }
    let extensions: const u8[:][11] = [".d.ts", ".d.mts", ".d.cts", ".ts", ".mts", ".cts",
                                       ".tsx", ".js", ".mjs", ".cjs", ".jsx"];
    for extension in extensions {
        if has_suffix(relative, extension) { relative = relative[..relative.len - extension.len]; break; }
    }
    if relative == "index" { relative = relative[..0]; }
    else if has_suffix(relative, "/index") { relative = relative[..relative.len - 6]; }
    output.append(package);
    if relative.len > 0 { output.push('/'); output.append(relative); }
}

fn allowed_stability_api(module_name: const u8[:], member: const u8[:], names: const u8[:], entries: const Span[:]) -> bool {
    for span in entries {
        let entry = names[span.start..span.end];
        if entry.len == 0 { continue; }
        let separator = find(entry, "#");
        if separator >= 0 {
            if entry[..separator] == module_name && entry[separator + 1..] == member { return true; }
        } else if starts_with(module_name, entry) && (entry.len == module_name.len || module_name[entry.len] == '/') {
            return true;
        }
    }
    return false;
}

fn effect_variance_fields(source: const u8[:], members: const TypeSyntax[:], start: i64, end: i64) -> bool {
    var success = false;
    var error = false;
    var environment = false;
    for index in start..end {
        let field .= members[index];
        if field.kind != TypeSyntaxKind.ObjectProperty || index + 1 >= field.end { continue; }
        let value .= members[index + 1];
        if value.kind != TypeSyntaxKind.Function && value.kind != TypeSyntaxKind.Generic && value.kind != TypeSyntaxKind.Qualified { continue; }
        success = success || spells(source, field.token, "_A");
        error = error || spells(source, field.token, "_E");
        environment = environment || spells(source, field.token, "_R");
    }
    return success && error && environment;
}

fn effect_type_declaration(source: const u8[:], declarations: const Declaration[:], members: const TypeSyntax[:],
                           declaration: const Declaration&) -> bool {
    for index in declaration.type_start..declaration.type_end {
        let field .= members[index];
        let computed = field.kind == TypeSyntaxKind.ComputedProperty &&
            (spells(source, field.token, "TypeId") || spells(source, field.token, "EffectTypeId"));
        let literal = field.kind == TypeSyntaxKind.ObjectProperty && field.token.kind == TokenKind.String &&
            source[field.token.start + 1..field.token.end - 1] == "~effect/Effect";
        if (!computed && !literal) || index + 1 >= field.end { continue; }
        if effect_variance_fields(source, members, index + 1, field.end) { return true; }
        var name = members[index + 1].token;
        var part = index + 2;
        while part < field.end && members[part].kind == TypeSyntaxKind.QueryProperty {
            name = members[part].token;
            part += 1;
        }
        for variance in declarations {
            if (variance.interface_type || variance.alias) && spells(source, variance.name, source[name.start..name.end]) &&
               effect_variance_fields(source, members, variance.type_start, variance.type_end) { return true; }
        }
    }
    return false;
}
