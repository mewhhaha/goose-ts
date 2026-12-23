import paths;

// Byte offsets are used throughout, including for UTF-8 source.
struct Trivia {
    end: i64,
    line_break: bool,
    unterminated_comment: bool,
    comment_start: i64,
}

let LINE_BREAK_BYTES = byte_set([10 as u8, 13 as u8, 0xe2 as u8]);

inline fn line_break_width(source: const u8[:], at: i64, byte: u8) -> i64 {
    if byte == 10 || byte == 13 { return 1; }
    if byte == 0xe2 && source.len - at >= 3 && source[at + 1] == 0x80 {
        let tail = source[at + 2];
        if tail == 0xa8 || tail == 0xa9 { return 3; }
    }
    return 0;
}

inline fn line_break_width(source: const u8[:], at: i64) -> i64 {
    return line_break_width(source, at, source[at]);
}

fn next_line_break(source: const u8[:], start: i64) -> i64 {
    var at = start;
    while at < source.len {
        let candidate = find_any(source[at..], LINE_BREAK_BYTES);
        if candidate < 0 { return source.len; }
        at += candidate;
        if line_break_width(source, at) > 0 { return at; }
        at += 1;
    }
    return source.len;
}

inline fn whitespace_width(source: const u8[:], at: i64) -> i64 {
    let byte = source[at];
    if byte == 32 || byte == 9 || byte == 11 || byte == 12 { return 1; }
    if byte < 128 || source.len - at < 2 { return 0; }
    let second = source[at + 1];
    if byte == 0xc2 && (second == 0x85 || second == 0xa0) { return 2; }
    if source.len - at < 3 { return 0; }
    let third = source[at + 2];
    if byte == 0xe2 {
        if second == 0x80 && ((third >= 0x80 && third <= 0x8b) || third == 0xaf) {
            return 3;
        }
        if second == 0x81 && third == 0x9f { return 3; }
    }
    if (byte == 0xe1 && second == 0x9a && third == 0x80) ||
       (byte == 0xe3 && second == 0x80 && third == 0x80) ||
       (byte == 0xef && second == 0xbb && third == 0xbf) {
        return 3;
    }
    return 0;
}

fn skip_trivia(source: const u8[:], start: i64) -> Trivia {
    var at = start;
    var line_break = false;
    while at < source.len {
        let first = source[at];
        if first <= 32 {
            if first == 10 || first == 13 {
                line_break = true;
            } else if first != 32 && first != 9 && first != 11 && first != 12 {
                break;
            }
            at += 1;
            continue;
        }
        if first >= 128 {
            let width = whitespace_width(source, at);
            if width > 0 {
                at += width;
                continue;
            }
            let newline = line_break_width(source, at, first);
            if newline > 0 {
                line_break = true;
                at += newline;
                continue;
            }
            break;
        }
        if (first != '/' && !(at == 0 && first == '#')) || source.len - at < 2 { break; }
        let second = source[at + 1];
        if (first == 47 && second == 47) || (at == 0 && first == 35 && second == 33) {
            at = next_line_break(source, at + 2);
            continue;
        }
        if first != 47 || second != 42 { break; }
        let comment_start = at;
        at += 2;
        while at < source.len {
            let byte = source[at];
            if byte == 42 && source.len - at >= 2 && source[at + 1] == 47 {
                break;
            }
            let comment_newline = line_break_width(source, at, byte);
            if comment_newline > 0 {
                line_break = true;
                at += comment_newline;
            } else {
                at += 1;
            }
        }
        if at == source.len {
            return Trivia { end: at, line_break: line_break, unterminated_comment: true, comment_start: comment_start };
        }
        at += 2;
    }
    return Trivia { end: at, line_break: line_break, unterminated_comment: false, comment_start: at };
}

struct CommentDirective {
    offset: i64,
    expect_error: bool,
}

fn collect_comment_directives(source: const u8[:], start: i64, end: i64, directives: CommentDirective[>..]&) {
    var at = start;
    while at < end {
        if source[at] != '/' || at + 1 >= end || (source[at + 1] != '/' && source[at + 1] != '*') {
            at += 1;
            continue;
        }
        let block_comment = source[at + 1] == '*';
        var line = at;
        at += 2;
        var content = at;
        while at < end {
            let width = line_break_width(source, at);
            if width > 0 {
                if !block_comment { break; }
                at += width;
                if source[at - 1] == 13 && at < end && source[at] == 10 { at += 1; }
                line = at;
                content = at;
                continue;
            }
            if block_comment && source[at] == '*' && at + 1 < end && source[at + 1] == '/' { break; }
            at += 1;
        }
        var marker = content;
        while marker < at {
            let width = whitespace_width(source, marker);
            if width > 0 { marker += width; }
            else if source[marker] == '/' || source[marker] == '*' { marker += 1; }
            else { break; }
        }
        let text = source[marker..at];
        let ignore = "@ts-ignore";
        let expect = "@ts-expect-error";
        if text.len >= ignore.len && text[..ignore.len] == ignore {
            directives.push(CommentDirective { offset: line, expect_error: false });
        } else if text.len >= expect.len && text[..expect.len] == expect {
            directives.push(CommentDirective { offset: line, expect_error: true });
        }
        if block_comment { at = min(at + 2, end); }
    }
}


struct SourceReference {
    span: Span = Span { start: -1, end: -1 },
    path: bool = false,
    library: bool = false,
    require_mode: i64 = -1,
    invalid_mode: i64 = -1,
}

fn parse_source_reference(text: const u8[:], start: i64) -> SourceReference {
    let absent = SourceReference {};
    let prefix = "<reference";
    if text.len <= prefix.len || text[..prefix.len] != prefix ||
       whitespace_width(text, prefix.len) == 0 { return absent; }
    var at = prefix.len;
    var result = absent;
    while at < text.len {
        while at < text.len && whitespace_width(text, at) > 0 { at += whitespace_width(text, at); }
        let name_start = at;
        while at < text.len && whitespace_width(text, at) == 0 &&
              text[at] != '=' && text[at] != '/' && text[at] != '>' { at += 1; }
        let name = text[name_start..at];
        while at < text.len && whitespace_width(text, at) > 0 { at += whitespace_width(text, at); }
        if at == text.len || text[at] != '=' { break; }
        at += 1;
        while at < text.len && whitespace_width(text, at) > 0 { at += whitespace_width(text, at); }
        if at == text.len || (text[at] != '"' && text[at] != 39) { break; }
        let quote = text[at];
        at += 1;
        let value_start = at;
        while at < text.len && text[at] != quote { at += 1; }
        if at == text.len { break; }
        if (name == "types" || name == "path" || name == "lib") && result.span.start < 0 {
            result.span = Span { start: start + value_start, end: start + at };
            result.path = name == "path";
            result.library = name == "lib";
        } else if name == "resolution-mode" {
            let mode = text[value_start..at];
            if mode == "require" { result.require_mode = 1; }
            if mode == "import" { result.require_mode = 0; }
            if result.require_mode < 0 { result.invalid_mode = start + value_start; }
        }
        at += 1;
    }
    return result;
}

struct JsxPragmas {
    package: Span = Span { start: -1, end: -1 },
    classic: bool = false,
    automatic: bool = false,
    factory: Span = Span { start: -1, end: -1 },
    fragment: Span = Span { start: -1, end: -1 },
}

// Only leading block comments supply JSX pragmas. Each line contributes
// at most one directive, and a later directive replaces the earlier value.
fn read_jsx_pragmas(source: const u8[:], start: i64, end: i64, jsx: JsxPragmas&) {
    var at = start;
    while at < end {
        if source[at] != '@' { at += 1; continue; }
        at += 1;
        let name = at;
        while at < end && source[at] != ' ' && source[at] != 9 && line_break_width(source, at) == 0 { at += 1; }
        if at == name { continue; }
        let package = ascii_equal_folded(source[name..at], "jsxImportSource");
        let runtime = ascii_equal_folded(source[name..at], "jsxRuntime");
        let factory = ascii_equal_folded(source[name..at], "jsx");
        let fragment = ascii_equal_folded(source[name..at], "jsxFrag");
        if (!package && !runtime && !factory && !fragment) || at == end || (source[at] != ' ' && source[at] != 9) {
            while at < end && line_break_width(source, at) == 0 { at += 1; }
            continue;
        }
        while at < end && (source[at] == ' ' || source[at] == 9) { at += 1; }
        let value = at;
        while at < end && source[at] != ' ' && source[at] != 9 && line_break_width(source, at) == 0 { at += 1; }
        if at == value { continue; }
        if package { jsx.package = Span { start: value, end: at }; }
        else if factory || fragment {
            // Only the root of a dotted factory name has to be in scope.
            let root = scan(source[..at], value);
            if root.kind == TokenKind.Identifier {
                let span = Span { start: root.start, end: root.end };
                if factory { jsx.factory = span; } else { jsx.fragment = span; }
            }
        }
        else {
            jsx.classic = source[value..at] == "classic";
            jsx.automatic = source[value..at] == "automatic";
        }
        while at < end && line_break_width(source, at) == 0 { at += 1; }
    }
}

fn leading_check_pragma(source: const u8[:], end: i64, references: SourceReference[>..]&, jsx: JsxPragmas&) -> i64 {
    var check = -1;
    var at = 0;
    while at < end {
        if source[at] == '/' && at + 1 < end {
            if source[at + 1] == '*' {
                at += 2;
                let start = at;
                while at + 1 < end && !(source[at] == '*' && source[at + 1] == '/') { at += 1; }
                read_jsx_pragmas(source, start, at, jsx);
                at += 2;
                continue;
            }
            if source[at + 1] == '/' {
                let slash_start = at;
                at += 2;
                while at < end && source[at] == '/' { at += 1; }
                let triple_slash = at == slash_start + 3;
                while at < end && whitespace_width(source, at) > 0 { at += whitespace_width(source, at); }
                let start = at;
                while at < end && line_break_width(source, at) == 0 { at += 1; }
                let text = source[start..at];
                if triple_slash {
                    let reference = parse_source_reference(text, start);
                    if reference.span.start >= 0 { references.push(reference); }
                }
                if text.len >= 9 && text[..9] == "@ts-check" &&
                   (text.len == 9 || whitespace_width(text, 9) > 0) { check = 1; }
                if text.len >= 11 && text[..11] == "@ts-nocheck" &&
                   (text.len == 11 || whitespace_width(text, 11) > 0) { check = 0; }
                continue;
            }
        }
        if at == 0 && source[at] == '#' && at + 1 < end && source[at + 1] == '!' {
            while at < end && line_break_width(source, at) == 0 { at += 1; }
        } else { at += 1; }
    }
    return check;
}

fn ascii_equal_folded(left: const u8[:], right: const u8[:]) -> bool {
    if left.len != right.len { return false; }
    for byte, index in left {
        let other = right[index];
        if byte != other && !(byte >= 'A' && byte <= 'Z' && byte + 32 == other) &&
           !(other >= 'A' && other <= 'Z' && other + 32 == byte) { return false; }
    }
    return true;
}
