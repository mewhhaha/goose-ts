import parser;
import std;

// JavaScript files take their types from JSDoc comments. The tags are read
// after the file is parsed: each type is parsed in place inside its comment,
// so its tokens keep their real source offsets, and the declaration that the
// comment documents then points at the resulting type nodes.

struct JsdocTag {
    at: i64,
    label: Token,
    // The type expression between braces, or an unbraced type (type_close < 0).
    type_open: i64 = -1,
    type_close: i64 = -1,
    name: Token,
    // The object path before the last name in 'options.name'.
    path_start: i64 = 0,
    path_end: i64 = 0,
    bracketed: bool = false,
    comment: i64 = 0,
    // Part of the preceding @typedef, @callback or @overload.
    child: bool = false,
}

struct JsdocComment {
    start: i64,
    end: i64,
    // Whether a line break separates the comment from the previous token.
    fresh_line: bool = false,
}

struct JsdocType {
    start: i64,
    end: i64,
    variadic: bool = false,
    optional: bool = false,
    valid: bool = true,
}

// One documented parameter. A method expression mirrors its declaration's
// parameters, so both copies are updated together.
struct JsdocParameter {
    name: Token,
    parameter: i64 = -1,
    expression: i64 = -1,
}

// A function's declaration or its function expression.
struct JsdocFunction {
    // 0: no declaration, 1: file declaration, 2: local class or object method.
    table: i64 = 0,
    declaration: i64 = -1,
    expression: i64 = -1,
}

root struct JsdocFile {
    comments: JsdocComment[>..<] = [],
    tags: JsdocTag[>..<] = [],
    parameters: JsdocParameter[>..<] = [],
    defined: i64[>..] = [],
    aliases: Declaration[>..] = [],
    top_level_only: bool = false,
    implicit_any: bool = true,
}

fn jsdoc_space(byte: u8) -> bool { return byte == ' ' || (byte >= 9 && byte <= 13); }

// Skip white space and the asterisk that decorates each following line.
fn skip_jsdoc(source: const u8[:], start: i64, end: i64) -> i64 {
    var at = start;
    var line = false;
    while at < end {
        if source[at] == 10 || source[at] == 13 { line = true; }
        else if line && source[at] == '*' { line = false; }
        else if !jsdoc_space(source[at]) { break; }
        at += 1;
    }
    return at;
}

// The offset of the brace closing the one at open, or -1.
fn jsdoc_close_brace(source: const u8[:], open: i64, end: i64) -> i64 {
    var depth = 0;
    var at = open;
    while at < end {
        let byte = source[at];
        if byte == '"' || byte == 39 {
            var close = at + 1;
            while close < end && source[close] != byte && source[close] != 10 { close += 1; }
            if close < end && source[close] == byte { at = close; }
        } else if byte == '{' { depth += 1; }
        else if byte == '}' {
            depth -= 1;
            if depth == 0 { return at; }
        }
        at += 1;
    }
    return -1;
}

fn jsdoc_link(source: const u8[:], open: i64, end: i64) -> bool {
    let at = skip_jsdoc(source, open + 1, end);
    return at < end && source[at] == '@' && starts_with(source[at + 1..end], "link");
}

// Read an entity name such as 'name', 'options.name' or 'list[].name'.
fn read_jsdoc_name(source: const u8[:], tag: JsdocTag&, start: i64, end: i64) -> i64 {
    var at = start;
    tag.path_start = start;
    tag.path_end = start;
    loop {
        let token = scan(source, at);
        if token.start != at || token.kind != TokenKind.Identifier || token.end > end { return at; }
        tag.name = token;
        at = token.end;
        if at + 1 < end && source[at] == '[' && source[at + 1] == ']' { at += 2; }
        if at >= end || source[at] != '.' { return at; }
        tag.path_end = token.end;
        at += 1;
    }
}

fn jsdoc_label(source: const u8[:], tag: const JsdocTag&, name: const u8[:]) -> bool {
    return source[tag.label.start..tag.label.end] == name;
}

fn jsdoc_parameter_tag(source: const u8[:], tag: const JsdocTag&) -> bool {
    return jsdoc_label(source, tag, "param") || jsdoc_label(source, tag, "arg") || jsdoc_label(source, tag, "argument");
}

fn jsdoc_property_tag(source: const u8[:], tag: const JsdocTag&) -> bool {
    return jsdoc_label(source, tag, "property") || jsdoc_label(source, tag, "prop");
}

// Collect the comment's block tags. An '@' starts a tag at the beginning of
// a word, outside code spans and fences.
fn read_jsdoc_tags(source: const u8[:], comment: JsdocComment, tags: JsdocTag[>..<]&) {
    let end = comment.end - 2;
    var at = comment.start + 3;
    var code = false;
    var fence = false;
    while at < end {
        let byte = source[at];
        if byte == '`' {
            var count = 1;
            while at + count < end && source[at + count] == '`' { count += 1; }
            if count >= 3 { fence = !fence; code = false; }
            else if !fence && count == 1 { code = !code; }
            at += count;
            continue;
        }
        if byte == 10 || byte == 13 { code = false; }
        if byte != '@' || code || fence || !(jsdoc_space(source[at - 1]) || source[at - 1] == '*') ||
           !(identifier_start(source[at + 1]) || source[at + 1] >= 128) { at += 1; continue; }
        let label = scan(source, at + 1);
        var tag = JsdocTag {
            at: at, label: label, comment: comment.start,
            name: Token { kind: TokenKind.Identifier, start: label.end, end: label.end, line_break: false },
        };
        at = skip_jsdoc(source, label.end, end);
        let parameter = jsdoc_parameter_tag(source, tag) || jsdoc_property_tag(source, tag);
        let alias = jsdoc_label(source, tag, "typedef");
        let typed = parameter || alias || jsdoc_label(source, tag, "type") || jsdoc_label(source, tag, "returns") ||
                    jsdoc_label(source, tag, "return") || jsdoc_label(source, tag, "template") ||
                    jsdoc_label(source, tag, "satisfies") || jsdoc_label(source, tag, "this");
        if typed && at < end && source[at] == '{' && !jsdoc_link(source, at, end) {
            let close = jsdoc_close_brace(source, at, end);
            if close >= 0 {
                tag.type_open = at + 1;
                tag.type_close = close;
                at = close + 1;
            }
        } else if at < end && (jsdoc_label(source, tag, "type") || jsdoc_label(source, tag, "this") ||
                               jsdoc_label(source, tag, "satisfies")) {
            tag.type_open = at;
        }
        if parameter || alias || jsdoc_label(source, tag, "callback") {
            at = skip_jsdoc(source, at, end);
            if at < end && source[at] == '[' && !alias {
                tag.bracketed = true;
                at = skip_jsdoc(source, at + 1, end);
            }
            if at < end && source[at] == '`' { at += 1; }
            tag.name.start = at;
            tag.name.end = at;
            if at < end { at = read_jsdoc_name(source, tag, at, end); }
            if tag.bracketed {
                var depth = 0;
                while at < end && (source[at] != ']' || depth > 0) && source[at] != 10 {
                    if source[at] == '[' { depth += 1; }
                    else if source[at] == ']' { depth -= 1; }
                    at += 1;
                }
                if at < end { at += 1; }
            }
            // The type may also follow the name.
            if parameter && tag.type_open < 0 {
                let next = skip_jsdoc(source, at, end);
                if next < end && source[next] == '{' && !jsdoc_link(source, next, end) {
                    let close = jsdoc_close_brace(source, next, end);
                    if close >= 0 {
                        tag.type_open = next + 1;
                        tag.type_close = close;
                        at = close + 1;
                    }
                }
            }
        }
        tags.push(tag);
    }
    mark_jsdoc_children(source, comment, tags[..]);
}

// The tags that describe a type definition's members or signature do not
// document the declaration after the comment.
fn mark_jsdoc_children(source: const u8[:], comment: JsdocComment, tags: JsdocTag[:]) {
    var definition = false;
    var signature = false;
    for &tag in tags {
        if tag.comment != comment.start { continue; }
        if jsdoc_label(source, tag, "typedef") {
            let object, _ = jsdoc_object_type(source, tag);
            definition = object || tag.type_open < 0;
            signature = false;
            continue;
        }
        if jsdoc_label(source, tag, "callback") || jsdoc_label(source, tag, "overload") {
            signature = true;
            definition = false;
            continue;
        }
        let result = jsdoc_label(source, tag, "returns") || jsdoc_label(source, tag, "return");
        let template = jsdoc_label(source, tag, "template");
        if definition { definition = template || jsdoc_property_tag(source, tag) || jsdoc_label(source, tag, "type"); }
        if signature { signature = template || result || jsdoc_parameter_tag(source, tag) || jsdoc_label(source, tag, "this"); }
        tag.child = definition || signature;
        if result { signature = false; }
    }
}

// Collect the JSDoc comments directly before the token at position, in order.
fn leading_jsdoc(source: const u8[:], position: i64, comments: JsdocComment[>..<]&) {
    comments.clear();
    var at = position;
    loop {
        while at > 0 && jsdoc_space(source[at - 1]) { at -= 1; }
        if at >= 4 && source[at - 1] == '/' && source[at - 2] == '*' {
            var start = at - 4;
            while start > 0 && !(source[start] == '/' && source[start + 1] == '*') { start -= 1; }
            if source[start] != '/' || source[start + 1] != '*' { break; }
            // The text of a comment can contain '/*', as in 'dist/*'. A '/**' that opens a line further back, with no
            // comment end in between, is where the comment starts.
            var outer = start - 1;
            while outer >= 0 && !(source[outer] == '*' && source[outer + 1] == '/') {
                if source[outer] == '/' && source[outer + 1] == '*' && source[outer + 2] == '*' {
                    var first = outer;
                    while first > 0 && (source[first - 1] == 32 || source[first - 1] == 9) { first -= 1; }
                    if first == 0 || source[first - 1] == 10 || source[first - 1] == 13 { start = outer; break; }
                }
                outer -= 1;
            }
            if at - start > 5 && source[start + 2] == '*' {
                comments.push(JsdocComment { start: start, end: at });
            }
            at = start;
            continue;
        }
        // Step over a line that only holds a line comment.
        var line = at;
        while line > 0 && source[line - 1] != 10 && source[line - 1] != 13 { line -= 1; }
        var first = line;
        while first < at && jsdoc_space(source[first]) { first += 1; }
        if first + 1 >= at || source[first] != '/' || source[first + 1] != '/' { break; }
        at = line;
    }
    let count = comments.len;
    for index in 0..count / 2 {
        let other = comments[count - 1 - index];
        comments[count - 1 - index] = comments[index];
        comments[index] = other;
    }
    var fresh = at == 0;
    for &comment in comments {
        while at < comment.start {
            if source[at] == 10 || source[at] == 13 { fresh = true; break; }
            at += 1;
        }
        comment.fresh_line = fresh;
        at = comment.end;
    }
}

// Overwrite the decoration of continued lines so types can span them, and
// the period of a 'Name.<Argument>' reference.
fn clear_jsdoc_margin(source: u8[:], start: i64, end: i64) {
    var line = false;
    for at in start..end {
        let byte = source[at];
        if byte == 10 || byte == 13 { line = true; }
        else if line && byte == '*' { source[at] = ' '; line = false; }
        else if !jsdoc_space(byte) { line = false; }
        if byte == '.' && at + 1 < end && source[at + 1] == '<' && at > start &&
           (identifier_start(source[at - 1]) || decimal_digit(source[at - 1])) { source[at] = ' '; }
    }
}

// JSDoc gives the wrapper object names their primitive meaning.
fn normalize_jsdoc_names(parser: Parser&, source: u8[:], first: i64, implicit_any: bool) {
    for index in first..parser.type_members.len {
        let node .= parser.type_members[index];
        if node.kind == TypeSyntaxKind.Name && spells(source, node.token, "*") { node.kind = TypeSyntaxKind.ImplicitAny; }
        if node.token.kind != TokenKind.Identifier { continue; }
        let name = source[node.token.start..node.token.end];
        if node.kind == TypeSyntaxKind.Generic {
            if name == "Object" && node.arguments == 2 { copy_text(source, node.token.start, "Record"); }
            continue;
        }
        if node.kind != TypeSyntaxKind.Name { continue; }
        if name == "String" || name == "Number" || name == "Boolean" || name == "Void" ||
           name == "Undefined" || name == "Null" {
            source[node.token.start] += 32;
        } else if name == "BigInt" { copy_text(source, node.token.start, "bigint"); }
        else if name == "function" { source[node.token.start] = 'F'; }
        else if name == "Object" && !implicit_any {
            copy_text(source, node.token.start, "any   ");
            parser.type_members[index].token.end = node.token.start + 3;
        }
    }
}

fn copy_text(source: u8[:], start: i64, text: const u8[:]) {
    for byte, index in text { source[start + index] = byte; }
}

fn restore_types(parser: Parser&, first: i64) {
    while parser.type_members.len > first { parser.type_members.pop(); }
}

// Parse the tag's type expression onto the end of the type node arena.
fn parse_jsdoc_type(parser: Parser&, source: u8[:], tag: const JsdocTag&, implicit_any: bool,
                    predicate: bool = false, unique_error: i64 = -1) -> JsdocType {
    let first = parser.type_members.len;
    var result = JsdocType { start: first, end: first };
    if tag.type_open < 0 { result.valid = false; return result; }
    let current = parser.current;
    let recovered = parser.recovered.len;
    let grammar = parser.grammar.len;
    let previous_end = parser.previous_end;
    clear_jsdoc_margin(source, tag.type_open, if tag.type_close >= 0 { tag.type_close } else { tag.type_open });
    parser.current = scan(source, tag.type_open);
    result.variadic = spells(source, parser.current, "...");
    if result.variadic { advance(parser, source); }
    let group = result.variadic;
    let marker = parser.current;
    if group { parser.type_members.push(TypeSyntax { kind: TypeSyntaxKind.Group, token: marker }); }
    var valid = if predicate { parse_return_type(parser, source) }
                else if unique_error >= 0 { parse_declared_type(parser, source, tag.name, unique_error) }
                else { parse_type_members(parser, source) };
    if valid && spells(source, parser.current, "=") {
        result.optional = true;
        advance(parser, source);
    }
    if parser.error_start >= 0 || parser.recovered.len > recovered { valid = false; }
    for issue in parser.recovered[recovered..] {
        if issue.message.len > 0 { jsdoc_issue(parser, issue.start, issue.message); }
    }
    if parser.error_start >= 0 { jsdoc_issue(parser, parser.error_start, parser.error_message); }
    if valid && tag.type_close >= 0 && parser.current.start != tag.type_close {
        // The type ends here, as in a Closure function type.
        jsdoc_issue(parser, parser.current.start, "TS1005: '}' expected.");
    }
    if valid && group {
        let end = parser.type_members.len;
        parser.type_members[first].base_end = end;
        parser.type_members.push(TypeSyntax { kind: TypeSyntaxKind.ArraySuffix, token: marker, end: end + 1 });
        parser.type_members[first].end = end + 1;
    }
    parser.error_start = -1;
    parser.recovered.resize(recovered, ParseIssue { start: 0, message: "" });
    parser.current = current;
    parser.previous_end = previous_end;
    result.valid = valid;
    if valid { normalize_jsdoc_names(parser, source, first, implicit_any); }
    else {
        restore_types(parser, first);
        parser.grammar.resize(grammar, GrammarIssue { start: 0, code: 0 });
        push_any_type(parser, tag.label, 0);
    }
    result.end = parser.type_members.len;
    return result;
}

fn jsdoc_issue(parser: Parser&, start: i64, message: const u8[:],
               name: Span = Span { start: 0, end: 0 }, suffix: const u8[:] = "") {
    // One type can serve several declarations, but is only wrong once.
    for issue in parser.jsdoc_issues { if issue.start == start { return; } }
    parser.jsdoc_issues.push(JsdocIssue { start: start, message: message, name: name, suffix: suffix });
}

fn push_any_type(parser: Parser&, token: Token, code: i64) {
    let end = parser.type_members.len + 1;
    parser.type_members.push(TypeSyntax {
        kind: TypeSyntaxKind.ImplicitAny, token: token, base_end: end, end: end, arguments: code,
    });
}

// An object type (or an array of them) whose members are listed by later tags.
fn jsdoc_object_type(source: const u8[:], tag: const JsdocTag&) -> bool, bool {
    if tag.type_open < 0 || tag.type_close < 0 { return false, false; }
    let name = scan(source, tag.type_open);
    if !spells(source, name, "object") && !spells(source, name, "Object") { return false, false; }
    let next = scan(source, name.end);
    if next.start == tag.type_close { return true, false; }
    if !spells(source, next, "[") { return false, false; }
    let close = scan(source, next.end);
    return spells(source, close, "]") && scan(source, close.end).start == tag.type_close, true;
}

fn jsdoc_path_matches(source: const u8[:], parent: const JsdocTag&, child: const JsdocTag&) -> bool {
    return child.path_end > child.path_start &&
           source[child.path_start..child.path_end] == source[parent.path_start..parent.name.end];
}

// Build a type literal from the tags in first..end that describe the members
// of parent (or every tag without a path when parent is negative).
// Returns the first tag that is not a member.
recursive fn parse_jsdoc_members(parser: Parser&, source: u8[:], tags: const JsdocTag[:], first: i64, parent: i64,
                                 array: bool, implicit_any: bool) -> i64 {
    let marker = parser.type_members.len;
    parser.type_members.push(TypeSyntax { kind: TypeSyntaxKind.Object, token: tags[first].label });
    var index = first;
    while index < tags.len && tags[index].comment == tags[first].comment {
        let tag = tags[index];
        if parent >= 0 && (!(jsdoc_parameter_tag(source, tag) || jsdoc_property_tag(source, tag)) ||
                           !jsdoc_path_matches(source, tags[parent], tag)) { break; }
        if parent < 0 {
            if jsdoc_label(source, tag, "type") || jsdoc_label(source, tag, "template") { index += 1; continue; }
            if !jsdoc_property_tag(source, tag) { break; }
        }
        let property = parser.type_members.len;
        parser.type_members.push(TypeSyntax {
            kind: TypeSyntaxKind.ObjectProperty, token: tag.name, base_end: property + 1,
            index_signature_start: tag.name.start,
        });
        let next, optional = parse_jsdoc_tag_type(parser, source, tags, index, 7008, implicit_any);
        parser.type_members[property].optional = tag.bracketed || optional;
        parser.type_members[property].end = parser.type_members.len;
        index = next;
    }
    parser.type_members[marker].base_end = parser.type_members.len;
    if array {
        let end = parser.type_members.len + 1;
        parser.type_members.push(TypeSyntax { kind: TypeSyntaxKind.ArraySuffix, token: tags[first].label, end: end });
    }
    parser.type_members[marker].end = parser.type_members.len;
    return index;
}

// Parse a parameter or property tag's type, including the members that
// following tags give it. Returns the next tag and whether it is optional.
recursive fn parse_jsdoc_tag_type(parser: Parser&, source: u8[:], tags: const JsdocTag[:], index: i64, missing: i64,
                                  implicit_any: bool) -> i64, bool {
    let tag = tags[index];
    let object, array = jsdoc_object_type(source, tag);
    if object && index + 1 < tags.len && tags[index + 1].comment == tag.comment &&
       (jsdoc_parameter_tag(source, tags[index + 1]) || jsdoc_property_tag(source, tags[index + 1])) &&
       jsdoc_path_matches(source, tag, tags[index + 1]) {
        return parse_jsdoc_members(parser, source, tags, index + 1, index, array, implicit_any), false;
    }
    if tag.type_open < 0 {
        push_any_type(parser, tag.name, missing);
        return index + 1, false;
    }
    let parsed = parse_jsdoc_type(parser, source, tag, implicit_any);
    return index + 1, parsed.optional;
}

// Collect the type parameters of every @template tag in the comment.
fn parse_jsdoc_templates(parser: Parser&, source: u8[:], tags: const JsdocTag[:], comment: i64, alias: bool,
                         implicit_any: bool) -> i64 {
    var count = 0;
    if !alias {
        for tag in tags {
            if tag.comment == comment && (jsdoc_label(source, tag, "typedef") || jsdoc_label(source, tag, "callback")) { return 0; }
        }
    }
    for tag in tags {
        if tag.comment != comment || tag.child || !jsdoc_label(source, tag, "template") { continue; }
        let end = rfind_comment_end(source, tag.at);
        var at = if tag.type_close >= 0 { tag.type_close + 1 } else { tag.label.end };
        var first = true;
        loop {
            at = skip_jsdoc(source, at, end);
            let bracketed = at < end && source[at] == '[';
            if bracketed { at = skip_jsdoc(source, at + 1, end); }
            var name = scan(source, at);
            var constant = false;
            while spells(source, name, "const") && name.end < end {
                constant = true;
                name = scan(source, name.end);
            }
            if name.kind != TokenKind.Identifier || name.end > end { break; }
            at = name.end;
            let index = parser.type_members.len;
            parser.type_members.push(TypeSyntax { kind: TypeSyntaxKind.TypeParameter, token: name, const_parameter: constant });
            if first && tag.type_open >= 0 { parse_jsdoc_type(parser, source, tag, implicit_any); }
            parser.type_members[index].base_end = parser.type_members.len;
            parser.type_members[index].arguments = parser.type_members.len - index - 1;
            first = false;
            count += 1;
            if bracketed {
                at = skip_jsdoc(source, at, end);
                if at < end && source[at] == '=' {
                    let current = parser.current;
                    let recovered = parser.recovered.len;
                    parser.current = scan(source, at + 1);
                    let start = parser.type_members.len;
                    let valid = parse_type_members(parser, source) && parser.recovered.len == recovered &&
                                parser.error_start < 0;
                    if valid { normalize_jsdoc_names(parser, source, start, implicit_any); }
                    else { restore_types(parser, start); }
                    parser.error_start = -1;
                    parser.recovered.resize(recovered, ParseIssue { start: 0, message: "" });
                    at = parser.current.start;
                    parser.current = current;
                }
                if at < end && source[at] == ']' { at += 1; }
            }
            parser.type_members[index].end = parser.type_members.len;
            at = skip_jsdoc(source, at, end);
            if at >= end || source[at] != ',' { break; }
            at += 1;
        }
    }
    return count;
}

fn rfind_comment_end(source: const u8[:], start: i64) -> i64 {
    let length = find(source[start..], "*/");
    return if length < 0 { source.len } else { start + length };
}

fn jsdoc_defined(offsets: const i64[:], at: i64) -> bool {
    for offset in offsets { if offset == at { return true; } }
    return false;
}

fn add_jsdoc_aliases(parser: Parser&, source: u8[:], file: JsdocFile&, comment: JsdocComment) {
    let tags = file.tags[..];
    // The innermost block around the comment owns its declarations.
    var scope_start = -1;
    var scope_end = -1;
    for index in tags.len {
        let tag = tags[index];
        if tag.comment != comment.start { continue; }
        let callback = jsdoc_label(source, tag, "callback");
        let alias = callback || jsdoc_label(source, tag, "typedef");
        let import_tag = jsdoc_label(source, tag, "import");
        if !alias && !import_tag { continue; }
        // Several nodes can start after the same comment.
        if jsdoc_defined(file.defined[..], tag.at) { continue; }
        file.defined.push(tag.at);
        if scope_start < 0 {
            for &statement in parser.statements {
                if statement.kind != StatementKind.Block || statement.token.start > tag.at || statement.scope_end <= tag.at ||
                   statement.token.start <= scope_start { continue; }
                scope_start = statement.token.start;
                scope_end = statement.scope_end;
            }
        }
        if import_tag {
            if scope_start < 0 { add_jsdoc_import(parser, source, file, tag, comment.end); }
            continue;
        }
        if tag.name.start == tag.name.end {
            if callback || tag.type_open < 0 { jsdoc_issue(parser, tag.name.start, "TS1003: Identifier expected."); }
            else {
                // The definition's missing name is a syntax error of the file.
                parser.recovered.push(ParseIssue { start: tag.type_close, message: "TS1003: Identifier expected." });
            }
            continue;
        }
        // A namespace-qualified definition declares nothing here.
        if  tag.path_end > tag.path_start { continue; }
        let generic_start = parser.type_members.len;
        let count = parse_jsdoc_templates(parser, source, tags, comment.start, true, file.implicit_any);
        let generic_end = parser.type_members.len;
        if callback { parse_jsdoc_callback(parser, source, tags, index, file.implicit_any); }
        else {
            var child = -1;
            var nested = -1;
            var first_type = true;
            let object, array = jsdoc_object_type(source, tag);
            if tag.type_open < 0 || object {
                var next = index + 1;
                while next < tags.len && tags[next].comment == comment.start &&
                      tags[next].child {
                    if jsdoc_label(source, tags[next], "type") {
                        let plain, _ = jsdoc_object_type(source, tags[next]);
                        if first_type { if !plain { nested = next; } }
                        else {
                            jsdoc_issue(parser, tags[next].type_close + 1,
                                        "TS8033: A JSDoc '@typedef' comment may not contain multiple '@type' tags.");
                        }
                        first_type = false;
                        if child < 0 { child = next; }
                    } else if jsdoc_property_tag(source, tags[next]) {
                        if tags[next].name.start == tags[next].name.end {
                            jsdoc_issue(parser, tags[next].name.start, "TS1003: Identifier expected.");
                        }
                        if child < 0 { child = next; }
                    }
                    next += 1;
                }
            }
            if nested >= 0 { parse_jsdoc_type(parser, source, tags[nested], file.implicit_any); }
            else if child >= 0 { parse_jsdoc_members(parser, source, tags, child, -1, array, file.implicit_any); }
            else if tag.type_open < 0 { restore_types(parser, generic_start); continue; }
            else { parse_jsdoc_type(parser, source, tag, file.implicit_any); }
        }
        if scope_start >= 0 {
            parser.local_type_aliases.push(LocalTypeAlias {
                name: tag.name, type_start: generic_end, type_end: parser.type_members.len, generic_start: generic_start,
                scope_start: scope_start, scope_end: scope_end,
            });
            continue;
        }
        file.aliases.push(Declaration {
            keyword: tag.label, name: tag.name, type_start: generic_end, type_end: parser.type_members.len,
            alias: true, exported: true, export_list: false, module_import: false, statement_start: tag.at,
            starts_statement: true, ends_statement: true, initializer: -1,
            generic_start: generic_start, generic_end: generic_end, generic_count: count,
        });
    }
}

// '@import' takes the clauses of an import declaration, and imports only types.
fn add_jsdoc_import(parser: Parser&, source: u8[:], file: JsdocFile&, tag: const JsdocTag&, end: i64) {
    let current = parser.current;
    let recovered = parser.recovered.len;
    let grammar = parser.grammar.len;
    let specifiers = parser.export_specifiers.len;
    let previous_end = parser.previous_end;
    clear_jsdoc_margin(source, tag.label.end, end - 2);
    parser.current = scan(source, tag.label.start);
    parser.continuing_list = false;
    parser.declaration_file = false;
    let keyword = advance(parser, source);
    let name = advance(parser, source);
    var declaration = Declaration {
        keyword: keyword, name: name, type_start: parser.type_members.len, type_end: parser.type_members.len,
        alias: false, exported: false, export_list: false, module_import: true, named_import: true,
        statement_start: tag.at, type_only_reference: true, export_start: specifiers,
        starts_statement: true, ends_statement: true, initializer: -1,
    };
    let module, valid, _ = parse_import_clause(parser, source, name, true, name.start);
    declaration.name = module;
    declaration.export_end = parser.export_specifiers.len;
    if valid && module.kind == TokenKind.String && module.end < end && parser.error_start < 0 &&
       parser.recovered.len == recovered {
        file.aliases.push(declaration);
    } else {
        jsdoc_issue(parser, parser.previous_end, "TS1109: Expression expected.");
        while parser.export_specifiers.len > specifiers { parser.export_specifiers.pop(); }
    }
    parser.error_start = -1;
    parser.recovered.resize(recovered, ParseIssue { start: 0, message: "" });
    parser.grammar.resize(grammar, GrammarIssue { start: 0, code: 0 });
    parser.current = current;
    parser.previous_end = previous_end;
}

// Build a function type from the @param, @this and @returns tags that follow.
fn parse_jsdoc_callback(parser: Parser&, source: u8[:], tags: const JsdocTag[:], owner: i64, implicit_any: bool) {
    let head = parser.type_members.len;
    parser.type_members.push(TypeSyntax { kind: TypeSyntaxKind.Function, token: tags[owner].label });
    var index = owner + 1;
    var ordinal = 0;
    while index < tags.len && tags[index].comment == tags[owner].comment {
        let tag = tags[index];
        let this_tag = jsdoc_label(source, tag, "this");
        if jsdoc_label(source, tag, "template") { index += 1; continue; }
        if !this_tag && !jsdoc_parameter_tag(source, tag) { break; }
        if tag.path_end > tag.path_start { index += 1; continue; }
        let parameter = parser.type_members.len;
        parser.type_members.push(TypeSyntax {
            kind: TypeSyntaxKind.SignatureParameter, token: if this_tag { tag.label } else { tag.name },
            optional: tag.bracketed,
        });
        var next = index + 1;
        var optional = false;
        if this_tag && tag.type_open >= 0 { parse_jsdoc_type(parser, source, tag, implicit_any); }
        else {
            let following, marked = parse_jsdoc_tag_type(parser, source, tags, index, 7006, implicit_any);
            next = following;
            optional = marked;
        }
        if tag.type_open < 0 { parser.type_members[parser.type_members.len - 1].argument_end = ordinal; }
        parser.type_members[parameter].optional = tag.bracketed || optional;
        if tag.type_open >= 0 && scan_spells(source, tag.type_open, "...") {
            parser.type_members[parameter].rest = true;
            parser.type_members[parameter].arguments = tag.type_open;
        }
        parser.type_members[parameter].end = parser.type_members.len;
        ordinal += 1;
        index = next;
    }
    var typed = false;
    if index < tags.len && tags[index].comment == tags[owner].comment && tags[index].type_open >= 0 &&
       (jsdoc_label(source, tags[index], "returns") || jsdoc_label(source, tags[index], "return")) {
        parse_jsdoc_type(parser, source, tags[index], implicit_any, true);
        typed = true;
    }
    if !typed { push_any_type(parser, tags[owner].label, 0); }
    parser.type_members[head].base_end = parser.type_members.len;
    parser.type_members[head].end = parser.type_members.len;
}

fn collect_jsdoc_parameters(parser: Parser&, function: JsdocFunction, declaration: const Declaration&,
                            output: JsdocParameter[>..<]&) {
    output.clear();
    if function.declaration >= 0 {
        for index in declaration.parameter_start..declaration.parameter_end {
            output.push(JsdocParameter { name: parser.parameters[index].name, parameter: index });
        }
    }
    if function.expression < 0 { return; }
    var next = parser.expressions[function.expression].right;
    var position = 0;
    while next >= 0 {
        let parameter .= parser.expressions[next];
        if position < output.len { output[position].expression = next; }
        else { output.push(JsdocParameter { name: parameter.token, expression: next }); }
        position += 1;
        next = parameter.right;
    }
}

fn jsdoc_parameter_typed(parser: Parser&, parameter: JsdocParameter) -> bool {
    if parameter.parameter >= 0 {
        let item .= parser.parameters[parameter.parameter];
        return item.type_start < item.type_end;
    }
    let item .= parser.expressions[parameter.expression];
    return item.left < item.alternate;
}

fn set_jsdoc_parameter(parser: Parser&, declaration: const Declaration&, parameter: JsdocParameter,
                       start: i64, end: i64, optional: bool) {
    if parameter.parameter >= 0 {
        let item .= parser.parameters[parameter.parameter];
        if start < end {
            item.type_start = start;
            item.type_end = end;
            for &local in parser.locals[declaration.local_start..declaration.local_end] {
                if local.parameter_binding && local.binding_owner == item.name.start {
                    local.type_start = start;
                    local.type_end = end;
                }
            }
        }
        item.optional = item.optional || optional;
    }
    if parameter.expression >= 0 {
        let item .= parser.expressions[parameter.expression];
        if start < end {
            item.left = start;
            item.alternate = end;
        }
        item.optional = item.optional || optional;
    }
}

// Give a function the annotations of its documenting comment.
fn document_function(parser: Parser&, source: u8[:], file: JsdocFile&, function: JsdocFunction,
                     declaration: Declaration&, comment: i64, variable: bool) {
    let tags = file.tags[..];
    collect_jsdoc_parameters(parser, function, declaration, file.parameters);
    let parameters = file.parameters[..];
    let has_declaration = function.declaration >= 0;
    var generic = if has_declaration { declaration.generic_count > 0 }
                  else { parser.expressions[function.expression].generic_start < parser.expressions[function.expression].generic_end };
    var returned = if has_declaration { declaration.type_start < declaration.type_end }
                   else { parser.expressions[function.expression].type_start < parser.expressions[function.expression].type_end };
    let constructor = has_declaration && declaration.class_member && spells(source, declaration.name, "constructor");
    var full = false;
    var has_this = jsdoc_this_parameter(source, parameters);
    var receiver = JsdocType { start: 0, end: 0 };
    var receiver_name = declaration.name;
    var ordinal = 0;
    for index in tags.len {
        let tag = tags[index];
        if tag.comment != comment || tag.child { continue; }
        if jsdoc_label(source, tag, "template") {
            if generic || full { continue; }
            let start = parser.type_members.len;
            let count = parse_jsdoc_templates(parser, source, tags, comment, false, file.implicit_any);
            generic = true;
            if count == 0 { continue; }
            if has_declaration {
                declaration.generic_start = start;
                declaration.generic_end = parser.type_members.len;
                declaration.generic_count = count;
            }
            if function.expression >= 0 {
                parser.expressions[function.expression].generic_start = start;
                parser.expressions[function.expression].generic_end = parser.type_members.len;
            }
        } else if jsdoc_parameter_tag(source, tag) {
            let position = ordinal;
            ordinal += 1;
            if full || tag.path_end > tag.path_start { continue; }
            for parameter, slot in parameters {
                let pattern = spells(source, parameter.name, "{") || spells(source, parameter.name, "[");
                let matches = if pattern { slot == position }
                              else { source[parameter.name.start..parameter.name.end] == source[tag.name.start..tag.name.end] ||
                                     (slot == position && tag.name.start == tag.name.end) };
                if !matches { continue; }
                if tag.type_open < 0 || jsdoc_parameter_typed(parser, parameter) {
                    set_jsdoc_parameter(parser, declaration, parameter, 0, 0, tag.bracketed);
                    break;
                }
                let start = parser.type_members.len;
                let _, optional = parse_jsdoc_tag_type(parser, source, tags, index, 0, file.implicit_any);
                set_jsdoc_parameter(parser, declaration, parameter, start, parser.type_members.len, tag.bracketed || optional);
                break;
            }
        } else if (jsdoc_label(source, tag, "returns") || jsdoc_label(source, tag, "return")) && tag.type_open >= 0 {
            if returned || full || constructor { continue; }
            let parsed = parse_jsdoc_type(parser, source, tag, file.implicit_any, true);
            returned = true;
            set_jsdoc_return(parser, function, declaration, parsed.start, parsed.end);
        } else if jsdoc_label(source, tag, "type") && has_declaration && declaration.accessor != 0 {
            // An accessor's type is its getter's return type.
            if tag.type_open < 0 || returned || declaration.accessor != 'g' { continue; }
            let parsed = parse_jsdoc_type(parser, source, tag, file.implicit_any);
            returned = true;
            set_jsdoc_return(parser, function, declaration, parsed.start, parsed.end);
        } else if jsdoc_label(source, tag, "type") && !variable && tag.type_open >= 0 && !generic && !returned && !full {
            var typed = false;
            for parameter in parameters { typed = typed || jsdoc_parameter_typed(parser, parameter); }
            if typed { continue; }
            let start = parser.type_members.len;
            let parsed = parse_jsdoc_type(parser, source, tag, file.implicit_any);
            if !parsed.valid { restore_types(parser, start); continue; }
            full = true;
            if !apply_jsdoc_signature(parser, source, file, function, declaration, start, parsed.end) {
                jsdoc_issue(parser, scan(source, tag.type_open).start,
                    "TS8030: A JSDoc '@type' tag on a function must have a signature with the correct number of arguments.");
            }
        } else if jsdoc_label(source, tag, "this") && tag.type_open >= 0 && !has_this {
            receiver = parse_jsdoc_type(parser, source, tag, file.implicit_any);
            receiver_name = tag.label;
            has_this = true;
        }
    }
    let body = if has_declaration { declaration.body } else { parser.expressions[function.expression].body };
    check_jsdoc_parameters(parser, source, file, body, comment);
    // The new parameter moves the others, so it comes last.
    if receiver.start < receiver.end {
        add_jsdoc_this(parser, function, declaration, receiver_name, receiver.start, receiver.end);
    }
}

fn set_jsdoc_return(parser: Parser&, function: JsdocFunction, declaration: Declaration&, start: i64, end: i64) {
    if function.declaration >= 0 {
        declaration.type_start = start;
        declaration.type_end = end;
    }
    if function.expression >= 0 {
        parser.expressions[function.expression].type_start = start;
        parser.expressions[function.expression].type_end = end;
    }
}

// The type nodes of an annotation, following a reference to a definition in
// this file.
fn resolve_jsdoc_type(parser: Parser&, source: const u8[:], file: JsdocFile&, start: i64, end: i64) -> i64, i64 {
    let reference .= parser.type_members[start];
    if reference.kind != TypeSyntaxKind.Name || reference.end != end || reference.keyof { return start, end; }
    for &alias in file.aliases {
        if alias.alias && alias.generic_count == 0 &&
           source[alias.name.start..alias.name.end] == source[reference.token.start..reference.token.end] {
            return alias.type_start, alias.type_end;
        }
    }
    return start, end;
}

// Spread one function type, or an alias of one, over the function it documents.
// Returns false when the type cannot describe the function.
fn apply_jsdoc_signature(parser: Parser&, source: const u8[:], file: JsdocFile&, function: JsdocFunction,
                         declaration: Declaration&, start: i64, end: i64) -> bool {
    var head, last = resolve_jsdoc_type(parser, source, file, start, end);
    if head == last || parser.type_members[head].end != last { return true; }
    if parser.type_members[head].kind == TypeSyntaxKind.Object && parser.type_members[head].base_end == last {
        var member = head + 1;
        var call = -1;
        var calls = 0;
        while member < last {
            let kind = parser.type_members[member].kind;
            if (kind == TypeSyntaxKind.Function || kind == TypeSyntaxKind.GenericFunction) &&
               !spells(source, parser.type_members[member].token, "new") { call = member; calls += 1; }
            member = parser.type_members[member].end;
        }
        if calls != 1 { return calls > 0; }
        head = call;
    }
    let signature = parser.type_members[head];
    if signature.kind == TypeSyntaxKind.Name && !signature.keyof {
        let name = source[signature.token.start..signature.token.end];
        return annotation_member_type(source, signature.token) == TYPE_UNKNOWN && name != "any" && name != "unknown" &&
               name != "object" && name != "Function";
    }
    if signature.kind != TypeSyntaxKind.Function || spells(source, signature.token, "new") { return true; }
    var next = head + 1;
    var count = 0;
    var rest = false;
    while next < signature.end && parser.type_members[next].kind == TypeSyntaxKind.SignatureParameter {
        rest = rest || parser.type_members[next].rest;
        if !spells(source, parser.type_members[next].token, "this") { count += 1; }
        next = parser.type_members[next].end;
    }
    for parameter, position in file.parameters {
        if position < count || rest { continue; }
        let required = if parameter.parameter >= 0 {
            let item .= parser.parameters[parameter.parameter];
            !item.optional && !item.rest && item.default_value < 0
        } else {
            let item .= parser.expressions[parameter.expression];
            !item.optional && !item.rest && item.default_value < 0
        };
        if required { return false; }
    }
    next = head + 1;
    var receiver = -1;
    var position = 0;
    while next < signature.end && parser.type_members[next].kind == TypeSyntaxKind.SignatureParameter {
        let parameter = parser.type_members[next];
        if spells(source, parameter.token, "this") {
            receiver = next;
            next = parameter.end;
            continue;
        }
        if position < file.parameters.len {
            let target = file.parameters[position];
            let spread = if target.parameter >= 0 { parser.parameters[target.parameter].rest }
                         else { parser.expressions[target.expression].rest };
            if spread == parameter.rest {
                set_jsdoc_parameter(parser, declaration, target, next + 1, parameter.end, parameter.optional);
            }
        }
        position += 1;
        next = parameter.end;
    }
    set_jsdoc_return(parser, function, declaration, next, signature.end);
    if receiver >= 0 {
        let parameter = parser.type_members[receiver];
        add_jsdoc_this(parser, function, declaration, parameter.token, receiver + 1, parameter.end);
    }
    return true;
}

// Declare the type of 'this' with a leading parameter.
fn add_jsdoc_this(parser: Parser&, function: JsdocFunction, declaration: Declaration&, name: Token, start: i64, end: i64) {
    if function.declaration >= 0 {
        let first = parser.parameters.len;
        parser.parameters.push(Parameter { name: name, type_start: start, type_end: end });
        for index in declaration.parameter_start..declaration.parameter_end {
            let parameter = parser.parameters[index];
            parser.parameters.push(parameter);
        }
        if declaration.minimum_arguments > 0 { declaration.minimum_arguments += 1; }
        declaration.parameter_start = first;
        declaration.parameter_end = parser.parameters.len;
    }
    if function.expression >= 0 {
        let head = parser.expressions[function.expression].right;
        let parameter = add_expression(parser, Expression {
            kind: ExpressionKind.ArrowParameter, token: name, left: start, right: head, alternate: end,
            parameter_start: name.start,
        });
        parser.expressions[function.expression].right = parameter;
    }
}

fn jsdoc_this_parameter(source: const u8[:], parameters: const JsdocParameter[:]) -> bool {
    return parameters.len > 0 && spells(source, parameters[0].name, "this");
}

// Report @param tags that name no parameter.
fn check_jsdoc_parameters(parser: Parser&, source: const u8[:], file: JsdocFile&, body: i64, comment: i64) {
    let tags = file.tags[..];
    var last = -1;
    var ordinal = 0;
    var uses_arguments = false;
    if body >= 0 {
        let scope .= parser.statements[body];
        var at = scope.token.start;
        while !uses_arguments && at < scope.scope_end {
            let next = find(source[at..scope.scope_end], "arguments");
            if next < 0 { break; }
            at += next;
            uses_arguments = source[at - 1] != '.' && !identifier_start(source[at - 1]) && scan(source, at).end == at + 9;
            at += 9;
        }
    }
    var index = 0;
    while index < tags.len {
        let tag = tags[index];
        index += 1;
        if tag.comment != comment || tag.child || !jsdoc_parameter_tag(source, tag) || tag.name.start == tag.name.end { continue; }
        let position = ordinal;
        ordinal += 1;
        let object, _ = jsdoc_object_type(source, tag);
        while object && index < tags.len && tags[index].comment == comment && jsdoc_parameter_tag(source, tags[index]) &&
              nested_jsdoc_path(source, tag, tags[index]) { index += 1; }
        last = index - 1;
        var known = false;
        for parameter, slot in file.parameters {
            let pattern = spells(source, parameter.name, "{") || spells(source, parameter.name, "[");
            known = known || (if pattern { slot == position }
                              else { tag.path_end == tag.path_start &&
                                     source[parameter.name.start..parameter.name.end] == source[tag.name.start..tag.name.end] });
        }
        if known { last = -1; continue; }
        if uses_arguments {
            if tag.path_end > tag.path_start || tag.type_open < 0 || scan_spells(source, tag.type_open, "...") ||
               (tag.type_close >= 1 && source[tag.type_close - 1] == ']') || scan_spells(source, tag.type_open, "Array") { last = -1; }
            else { last = index; }
            continue;
        }
        let name = Span { start: tag.path_start, end: tag.name.end };
        if tag.path_end > tag.path_start {
            // The leading tag's name is the qualified name up to its last period.
            jsdoc_issue(parser, tag.path_start, "TS8032: Qualified name '", name, "");
            parser.jsdoc_issues[parser.jsdoc_issues.len - 1].parent = Span { start: tag.path_start, end: tag.path_end };
        } else if tag.type_open >= 0 && tag.type_open < tag.name.start {
            jsdoc_issue(parser, tag.name.start, "TS8024: JSDoc '@param' tag has name '", name,
                        "', but there is no parameter with that name.");
        }
        last = -1;
    }
    if !uses_arguments || last < 0 { return; }
    var end = tags.len;
    while end > 0 && !(tags[end - 1].comment == comment && jsdoc_parameter_tag(source, tags[end - 1])) { end -= 1; }
    if end == 0 { return; }
    let tag = tags[end - 1];
    jsdoc_issue(parser, tag.name.start, "TS8029: JSDoc '@param' tag has name '", Span { start: tag.name.start, end: tag.name.end },
                "', but there is no parameter with that name. It would match 'arguments' if it had an array type.");
}

fn nested_jsdoc_path(source: const u8[:], parent: const JsdocTag&, child: const JsdocTag&) -> bool {
    let name = source[parent.path_start..parent.name.end];
    let path = source[child.path_start..child.path_end];
    return starts_with(path, name) && (path.len == name.len || path[name.len] == '.');
}

// Load the comments before a node. Declarations and statements only take
// comments that start on a line after the previous token.
fn load_jsdoc(parser: Parser&, source: u8[:], file: JsdocFile&, position: i64, expression: bool) -> i64 {
    file.tags.clear();
    leading_jsdoc(source, position, file.comments);
    var last = -1;
    for index in file.comments.len {
        let comment = file.comments[index];
        if !expression && !comment.fresh_line { continue; }
        read_jsdoc_tags(source, comment, file.tags);
        last = comment.start;
    }
    if file.tags.len == 0 { return -1; }
    for tag in file.tags {
        if tag.child && jsdoc_label(source, tag, "template") {
            jsdoc_issue(parser, tag.label.start,
                        "TS8039: A JSDoc '@template' tag may not follow a '@typedef', '@callback', or '@overload' tag");
        } else if jsdoc_label(source, tag, "satisfies") && tag.type_close < 0 && tag.type_open >= 0 {
            jsdoc_issue(parser, tag.type_open, "TS1005: '{' expected.");
        }
    }
    for index in file.comments.len {
        let comment = file.comments[index];
        if expression || comment.fresh_line { add_jsdoc_aliases(parser, source, file, comment); }
    }
    return last;
}

fn jsdoc_type_tag(source: const u8[:], tags: const JsdocTag[:], comment: i64, name: const u8[:]) -> i64 {
    for index in tags.len {
        if tags[index].comment == comment && !tags[index].child && tags[index].type_open >= 0 && jsdoc_label(source, tags[index], name) { return index; }
    }
    return -1;
}

fn jsdoc_has_tag(source: const u8[:], tags: const JsdocTag[:], comment: i64, name: const u8[:]) -> bool {
    for tag in tags { if tag.comment == comment && !tag.child && jsdoc_label(source, tag, name) { return true; } }
    return false;
}

fn skip_satisfies(parser: Parser&, expression: i64) -> i64 {
    var index = expression;
    while index >= 0 && parser.expressions[index].kind == ExpressionKind.Satisfies { index = parser.expressions[index].left; }
    return index;
}

fn document_expression(parser: Parser&, source: u8[:], file: JsdocFile&, expression: i64, comment: i64, variable: bool) {
    let index = skip_satisfies(parser, expression);
    if index < 0 || parser.expressions[index].kind != ExpressionKind.Arrow { return; }
    var unused = empty_declaration(parser.expressions[index].token);
    document_function(parser, source, file, JsdocFunction { expression: index }, unused, comment, variable);
}

fn empty_declaration(token: Token) -> Declaration {
    return Declaration {
        keyword: token, name: token, type_start: 0, type_end: 0, alias: false, exported: false, export_list: false,
        module_import: false, starts_statement: true, ends_statement: true, initializer: -1,
    };
}

// Callers may omit every argument of a JavaScript function without parameter
// types. Otherwise the last parameter that is not optional sets the arity.
fn set_javascript_arity(parser: Parser&, declarations: Declaration[:]) {
    for &declaration in declarations {
        if !declaration.function_declaration { continue; }
        var typed = false;
        var minimum = 0;
        for index in declaration.parameter_start..declaration.parameter_end {
            let parameter .= parser.parameters[index];
            typed = typed || parameter.type_start < parameter.type_end;
            if !parameter.optional && !parameter.rest && parameter.default_value < 0 {
                minimum = index + 1 - declaration.parameter_start;
            }
        }
        declaration.minimum_arguments = if typed { minimum } else { 0 };
    }
}

// The start of an object member, including the modifiers before its name.
fn object_member_start(source: const u8[:], name: i64) -> i64 {
    var start = name;
    loop {
        var at = start;
        while at > 0 && jsdoc_space(source[at - 1]) { at -= 1; }
        if at > 0 && source[at - 1] == '*' && !(at > 1 && source[at - 2] == '/') { start = at - 1; continue; }
        var word = at;
        while word > 0 && identifier_start(source[word - 1]) { word -= 1; }
        let text = source[word..at];
        if at == start || (text != "async" && text != "get" && text != "set") { return start; }
        start = word;
    }
}

// Document one declaration from a declaration table, with its members' types.
fn document_declaration(parser: Parser&, source: u8[:], file: JsdocFile&, declaration: Declaration&, table: i64, index: i64) {
    if declaration.statement_start < 4 || declaration.module_import || declaration.alias { return; }
    let first = declaration.starts_statement;
    let callable = declaration.function_declaration;
    let comment = load_jsdoc(parser, source, file,
                             if first { declaration.statement_start } else { declaration.name.start }, !first);
    if comment < 0 { return; }
    if callable {
        document_function(parser, source, file, JsdocFunction {
            table: table, declaration: index, expression: declaration.method_body,
        }, declaration, comment, false);
        return;
    }
    if declaration.class_declaration {
        if declaration.generic_count == 0 {
            let start = parser.type_members.len;
            let count = parse_jsdoc_templates(parser, source, file.tags[..], comment, false, file.implicit_any);
            if count > 0 {
                declaration.generic_start = start;
                declaration.generic_end = parser.type_members.len;
                declaration.generic_count = count;
            }
        }
        return;
    }
    if declaration.executable_statement || declaration.export_list { return; }
    let tag = jsdoc_type_tag(source, file.tags[..], comment, "type");
    if tag >= 0 && declaration.type_start == declaration.type_end && !declaration.default_export {
        let constant = if declaration.class_member {
            declaration.static_member && jsdoc_has_tag(source, file.tags[..], comment, "readonly")
        } else { spells(source, declaration.keyword, "const") };
        let parsed = parse_jsdoc_type(parser, source, file.tags[tag], file.implicit_any, false,
                                      if constant { 0 } else if declaration.class_member { 1331 } else { 1332 });
        declaration.type_start = parsed.start;
        declaration.type_end = parsed.end;
        declaration.bare_variable = false;
    }
    if declaration.initializer >= 0 {
        document_expression(parser, source, file, declaration.initializer, comment, true);
        if jsdoc_type_tag(source, file.tags[..], comment, "satisfies") >= 0 {
            declaration.initializer = wrap_jsdoc_cast(parser, source, file, declaration.initializer, comment, true);
        }
    }
}

fn wrap_jsdoc_cast(parser: Parser&, source: u8[:], file: JsdocFile&, expression: i64, comment: i64,
                    satisfies_only: bool = false) -> i64 {
    var result = expression;
    for index in file.tags.len {
        let tag = file.tags[index];
        let satisfies = jsdoc_label(source, tag, "satisfies");
        if tag.comment != comment || tag.child || tag.type_open < 0 || (!satisfies && (satisfies_only || !jsdoc_label(source, tag, "type"))) { continue; }
        // The assertion starts at its type, inside the comment.
        let token = scan(source, tag.type_open);
        let constant = !satisfies && scan_spells(source, tag.type_open, "const");
        let start = parser.type_members.len;
        if !constant {
            let parsed = parse_jsdoc_type(parser, source, tag, file.implicit_any);
            if !parsed.valid { restore_types(parser, start); continue; }
        }
        result = add_expression(parser, Expression {
            kind: if satisfies { ExpressionKind.Satisfies }
                  else if constant { ExpressionKind.ConstAssertion } else { ExpressionKind.TypeAssertion },
            token: token, left: result, type_start: start, type_end: parser.type_members.len,
        });
    }
    return result;
}

fn document_statement(parser: Parser&, source: u8[:], file: JsdocFile&, index: i64) {
    let statement = parser.statements[index];
    if statement.kind != StatementKind.Local && statement.kind != StatementKind.Function &&
       statement.kind != StatementKind.Return && statement.kind != StatementKind.Assignment &&
       statement.kind != StatementKind.Expression && statement.kind != StatementKind.Empty { return; }
    let comment = load_jsdoc(parser, source, file, statement.token.start, false);
    if comment < 0 || statement.kind == StatementKind.Empty { return; }
    if statement.kind == StatementKind.Local {
        if statement.child >= statement.alternate { return; }
        let local .= parser.locals[statement.child];
        let tag = jsdoc_type_tag(source, file.tags[..], comment, "type");
        if tag >= 0 && local.type_start == local.type_end && local.binding_pattern < 0 {
            let parsed = parse_jsdoc_type(parser, source, file.tags[tag], file.implicit_any, false,
                                          if spells(source, statement.token, "const") { 0 } else { 1332 });
            local.type_start = parsed.start;
            local.type_end = parsed.end;
            local.bare_variable = false;
        }
        if local.initializer >= 0 {
            document_expression(parser, source, file, local.initializer, comment, true);
            if jsdoc_type_tag(source, file.tags[..], comment, "satisfies") >= 0 {
                local.initializer = wrap_jsdoc_cast(parser, source, file, local.initializer, comment, true);
            }
        }
        return;
    }
    var value = statement.expression;
    if statement.kind == StatementKind.Return {
        if value < 0 { return; }
        parser.statements[index].expression = wrap_jsdoc_cast(parser, source, file, value, comment);
    } else if statement.kind != StatementKind.Function {
        while value >= 0 && parser.expressions[value].kind == ExpressionKind.Assignment { value = parser.expressions[value].right; }
    }
    document_expression(parser, source, file, value, comment, statement.kind == StatementKind.Return);
}

fn document_nested(parser: Parser&, source: u8[:], file: JsdocFile&, index: i64) {
    let node = parser.expressions[index];
    if node.kind == ExpressionKind.Arrow {
        if node.generator_method { return; }
        let comment = load_jsdoc(parser, source, file, node.token.start, true);
        if comment >= 0 { document_expression(parser, source, file, index, comment, false); }
    } else if node.kind == ExpressionKind.ArrowParameter {
        let comment = load_jsdoc(parser, source, file, if node.parameter_start >= 0 { node.parameter_start } else { node.token.start }, true);
        if comment < 0 || node.left < node.alternate { return; }
        let tag = jsdoc_type_tag(source, file.tags[..], comment, "type");
        if tag < 0 { return; }
        let parsed = parse_jsdoc_type(parser, source, file.tags[tag], file.implicit_any);
        parser.expressions[index].left = parsed.start;
        parser.expressions[index].alternate = parsed.end;
        parser.expressions[index].optional = node.optional || parsed.optional;
    } else if node.kind == ExpressionKind.Group {
        let comment = load_jsdoc(parser, source, file, node.token.start, true);
        if comment < 0 { return; }
        let inner = wrap_jsdoc_cast(parser, source, file, node.left, comment);
        if inner == node.left { return; }
        parser.expressions[index].left = inner;
    } else if node.kind == ExpressionKind.ObjectMember {
        let value = node.left;
        if value < 0 || spells(source, node.token, "...") { return; }
        let comment = load_jsdoc(parser, source, file, object_member_start(source, node.token.start), false);
        if comment < 0 { return; }
        if parser.expressions[value].kind == ExpressionKind.ObjectMethod {
            let method_index = parser.expressions[value].alternate;
            var method = parser.local_classes[method_index];
            document_function(parser, source, file, JsdocFunction {
                table: 2, declaration: method_index, expression: method.method_body,
            }, method, comment, false);
            parser.local_classes[method_index] = method;
            return;
        }
        if value == index || parser.expressions[value].token.start == node.token.start { return; }
        if jsdoc_type_tag(source, file.tags[..], comment, "type") >= 0 ||
           jsdoc_type_tag(source, file.tags[..], comment, "satisfies") >= 0 {
            let annotated = wrap_jsdoc_cast(parser, source, file, value, comment);
            if annotated != value && parser.expressions[annotated].kind == ExpressionKind.TypeAssertion {
                parser.expressions[annotated].optional = true;
                parser.expressions[annotated].token = node.token;
            }
            parser.expressions[index].left = annotated;
        }
        document_expression(parser, source, file, value, comment, true);
    }
}

// Attach the types of a JavaScript file's JSDoc comments to its declarations.
fn attach_jsdoc(parser: Parser&, source: u8[:], declarations: Declaration[>..]&, first: i64, implicit_any: bool) {
    if find(source, "/**") < 0 {
        set_javascript_arity(parser, declarations[first..]);
        set_javascript_arity(parser, parser.local_classes[..]);
        return;
    }
    let javascript = parser.javascript;
    let declaration_file = parser.declaration_file;
    let directives = parser.track_directives;
    parser.javascript = false;
    parser.jsdoc_comment = true;
    parser.track_directives = false;
    var file = JsdocFile { implicit_any: implicit_any };
    let count = declarations.len;
    // Definitions come first so that @type can refer to a later callback.
    for index in first..count { load_declaration_aliases(parser, source, file, declarations[index]); }
    load_jsdoc(parser, source, file, source.len, false);
    for index in first..count { load_class_separators(parser, source, file, declarations[index]); }
    for index in parser.local_classes.len { load_class_separators(parser, source, file, parser.local_classes[index]); }
    for index in first..count { document_declaration(parser, source, file, declarations[index], 1, index); }
    for index in parser.local_classes.len {
        var declaration = parser.local_classes[index];
        document_declaration(parser, source, file, declaration, 2, index);
        parser.local_classes[index] = declaration;
    }
    for index in parser.parameters.len {
        let parameter = parser.parameters[index];
        if parameter.type_start < parameter.type_end { continue; }
        let start = if parameter.rest_start >= 0 { parameter.rest_start } else { parameter.name.start };
        let comment = load_jsdoc(parser, source, file, start, true);
        let tag = if comment >= 0 { jsdoc_type_tag(source, file.tags[..], comment, "type") } else { -1 };
        if tag < 0 { continue; }
        let parsed = parse_jsdoc_type(parser, source, file.tags[tag], implicit_any);
        parser.parameters[index].type_start = parsed.start;
        parser.parameters[index].type_end = parsed.end;
        parser.parameters[index].optional = parameter.optional || parsed.optional;
        for &local in parser.locals {
            if local.parameter_binding && local.binding_owner == parameter.name.start {
                local.type_start = parsed.start;
                local.type_end = parsed.end;
            }
        }
    }
    for index in parser.statements.len { document_statement(parser, source, file, index); }
    let expressions = parser.expressions.len;
    for index in expressions { document_nested(parser, source, file, index); }
    // Members without their own type parameters see those of their class.
    inherit_class_generics(declarations[first..]);
    inherit_class_generics(parser.local_classes[..]);
    set_javascript_arity(parser, declarations[first..]);
    set_javascript_arity(parser, parser.local_classes[..]);
    declarations.append(file.aliases);
    parser.javascript = javascript;
    parser.jsdoc_comment = false;
    parser.declaration_file = declaration_file;
    parser.track_directives = directives;
}

fn load_declaration_aliases(parser: Parser&, source: u8[:], file: JsdocFile&, declaration: const Declaration&) {
    if declaration.statement_start >= 4 && declaration.starts_statement && !declaration.class_member {
        load_jsdoc(parser, source, file, declaration.statement_start, false);
    }
}

// A semicolon in a class body is an element that can carry definitions.
fn load_class_separators(parser: Parser&, source: u8[:], file: JsdocFile&, class: Declaration) {
    if !class.class_declaration || class.class_body_start < 0 { return; }
    var at = class.class_body_start;
    loop {
        let next = find(source[at..class.class_body_end], "*/");
        if next < 0 { return; }
        at += next + 2;
        let token = scan(source, at);
        if spells(source, token, ";") { load_jsdoc(parser, source, file, token.start, false); }
    }
}

fn inherit_class_generics(declarations: Declaration[:]) {
    var owner = -1;
    for index in declarations.len {
        if declarations[index].class_declaration { owner = index; continue; }
        if owner < 0 || !declarations[index].class_member || declarations[index].generic_count > 0 ||
           index > owner + declarations[owner].class_member_count { continue; }
        declarations[index].generic_start = declarations[owner].generic_start;
        declarations[index].generic_end = declarations[owner].generic_end;
    }
}
