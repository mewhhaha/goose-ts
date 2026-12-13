import trivia;
import unicode_identifiers;

// Token classification compares the byte tag directly on the parser's hot path.
type TokenKind = u8;
struct TokenKindValues {
    End: TokenKind = 0,
    Identifier: TokenKind = 1,
    Number: TokenKind = 2,
    BigInt: TokenKind = 3,
    String: TokenKind = 4,
    RegExp: TokenKind = 5,
    Punctuation: TokenKind = 6,
    Invalid: TokenKind = 7,
}
let TokenKind = TokenKindValues {};

struct Token {
    kind: TokenKind,
    start: i64,
    end: i64,
    line_break: bool,
    escaped: bool = false,
}

inline fn decimal_digit(byte: u8) -> bool {
    return byte >= 48 && byte <= 57;
}

inline fn identifier_start(byte: u8) -> bool {
    let lower = byte | 32;
    return (lower >= 'a' && lower <= 'z') || byte == '_' || byte == '$';
}

fn in_unicode_ranges(value: u32, ranges: const u32[:]) -> bool {
    var first = 0;
    var end = ranges.len / 2;
    while first < end {
        let middle = first + (end - first) / 2;
        let at = middle * 2;
        if value < ranges[at] { end = middle; }
        else if value >= ranges[at + 1] { first = middle + 1; }
        else { return true; }
    }
    return false;
}

fn decode_nonascii(source: const u8[:], at: i64) -> u32, i64 {
    let first = source[at];
    let width = if first >= 0xc2 && first <= 0xdf { 2 }
                else if first >= 0xe0 && first <= 0xef { 3 }
                else if first >= 0xf0 && first <= 0xf4 { 4 }
                else { 0 };
    if width == 0 || source.len - at < width { return 0, 0; }
    let second = source[at + 1];
    // Reject overlong encodings, surrogate code points, and values beyond U+10FFFF.
    if (first == 0xe0 && second < 0xa0) || (first == 0xed && second >= 0xa0) ||
       (first == 0xf0 && second < 0x90) || (first == 0xf4 && second >= 0x90) { return 0, 0; }
    let mask: u8 = if width == 2 { 0x1f } else if width == 3 { 0x0f } else { 0x07 };
    var value = (first & mask) as u32;
    for index in at + 1..at + width {
        let byte = source[index];
        if (byte & 0xc0) != 0x80 { return 0, 0; }
        value = (value << 6) | ((byte & 0x3f) as u32);
    }
    return value, width;
}

fn unicode_identifier_width(source: const u8[:], at: i64, continuing: bool) -> i64 {
    let value, width = decode_nonascii(source, at);
    if in_unicode_ranges(value, UNICODE_IDENTIFIER_START) ||
       (continuing && in_unicode_ranges(value, UNICODE_IDENTIFIER_PART_ONLY)) { return width; }
    return 0;
}

let ASCII_IDENTIFIER_PART = byte_set("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_$");

fn escape_hex_value(byte: u8) -> i64 {
    if byte >= '0' && byte <= '9' { return byte - '0'; }
    let lower = byte | 32;
    if lower >= 'a' && lower <= 'f' { return lower - 'a' + 10; }
    return -1;
}

fn escape_digits(input: const u8[:], start: i64, count: i64) -> i64, i64 {
    var index = start;
    var value = 0;
    while index < input.len && (count == 0 || index - start < count) {
        let digit = escape_hex_value(input[index]);
        if digit < 0 { break; }
        value = value * 16 + digit;
        if value > 0x10ffff { return -1, index; }
        index += 1;
    }
    if count != 0 { return if index - start == count { value } else { -1 }, index; }
    return if start < index && index < input.len && input[index] == '}' { value } else { -1 }, index + 1;
}

fn identifier_escape_width(source: const u8[:], at: i64, continuing: bool) -> i64 {
    if at + 2 >= source.len || source[at + 1] != 'u' { return 0; }
    let braced = source[at + 2] == '{';
    let value, end = escape_digits(source, at + (if braced { 3 } else { 2 }), if braced { 0 } else { 4 });
    if value < 0 { return 0; }
    if value < 128 {
        let byte = value as u8;
        if identifier_start(byte) || (continuing && decimal_digit(byte)) { return end - at; }
    } else if in_unicode_ranges(value as u32, UNICODE_IDENTIFIER_START) ||
              (continuing && in_unicode_ranges(value as u32, UNICODE_IDENTIFIER_PART_ONLY)) { return end - at; }
    return 0;
}

fn identifier_tail_end(source: const u8[:], start: i64) -> i64 {
    let end, _ = identifier_tail(source, start);
    return end;
}

fn identifier_tail(source: const u8[:], start: i64) -> i64, bool {
    var at = start;
    var escaped = false;
    while at < source.len {
        let byte = source[at];
        if ASCII_IDENTIFIER_PART.members[byte] { at += 1; }
        else if byte >= 128 || byte == '\\' {
            let width = if byte == '\\' { identifier_escape_width(source, at, true) }
                        else { unicode_identifier_width(source, at, true) };
            if width == 0 { break; }
            if byte == '\\' { escaped = true; }
            at += width;
        } else { break; }
    }
    return at, escaped;
}

// Compare escaped identifiers to ASCII keywords without changing offsets.
fn escaped_spelling(input: const u8[:], expected: const u8[:]) -> bool {
    var i = 0;
    for byte in expected {
        if i >= input.len { return false; }
        if input[i] == '\\' {
            if i + 2 >= input.len || input[i + 1] != 'u' { return false; }
            let braced = input[i + 2] == '{';
            let value, end = escape_digits(input, i + (if braced { 3 } else { 2 }), if braced { 0 } else { 4 });
            if value != byte { return false; }
            i = end;
        } else {
            if input[i] != byte { return false; }
            i += 1;
        }
    }
    return i == input.len;
}

fn regexp_end(source: const u8[:], start: i64) -> i64 {
    var at = start + 1;
    var in_class = false;
    while at < source.len && line_break_width(source, at) == 0 {
        let byte = source[at];
        if byte == '\\' {
            at += 1;
            if at >= source.len || line_break_width(source, at) != 0 { return -1; }
        } else if byte == '[' {
            in_class = true;
        } else if byte == ']' {
            in_class = false;
        } else if byte == '/' && !in_class {
            return identifier_tail_end(source, at + 1);
        }
        at += 1;
    }
    return -1;
}

inline fn byte_at(source: const u8[:], at: i64) -> u8 {
    if at >= source.len { return 0; }
    return source[at];
}

fn numeric_radix(source: const u8[:], start: i64) -> i64 {
    if byte_at(source, start) != '0' { return 10; }
    let prefix = byte_at(source, start + 1);
    if prefix == 'x' || prefix == 'X' { return 16; }
    if prefix == 'o' || prefix == 'O' { return 8; }
    if prefix == 'b' || prefix == 'B' { return 2; }
    return 10;
}

fn radix_digit(byte: u8) -> i64 {
    if decimal_digit(byte) { return byte - '0'; }
    if byte >= 'a' && byte <= 'f' { return byte - 'a' + 10; }
    if byte >= 'A' && byte <= 'F' { return byte - 'A' + 10; }
    return 16;
}

fn decimal_digits_end(source: const u8[:], start: i64) -> i64 {
    var at = start;
    while decimal_digit(byte_at(source, at)) {
        at += 1;
        if byte_at(source, at) == '_' && decimal_digit(byte_at(source, at + 1)) { at += 1; }
    }
    return at;
}

fn decimal_end(source: const u8[:], start: i64) -> i64 {
    var at = decimal_digits_end(source, start);
    if byte_at(source, at) == 46 {
        // A dot after an octal integer can introduce a property access.
        if source[start] == '0' && at > start + 1 && !decimal_digit(byte_at(source, at + 1)) {
            var digit = start + 1;
            while digit < at && source[digit] >= '0' && source[digit] <= '7' { digit += 1; }
            if digit == at { return at; }
        }
        at = decimal_digits_end(source, at + 1);
    }
    let exponent = byte_at(source, at);
    if exponent == 69 || exponent == 101 {
        var digits = at + 1;
        let sign = byte_at(source, digits);
        if sign == 43 || sign == 45 { digits += 1; }
        if decimal_digit(byte_at(source, digits)) {
            at = decimal_digits_end(source, digits);
        }
    }
    return at;
}

fn radix_end(source: const u8[:], start: i64, radix: i64) -> i64 {
    var at = start + 2;
    while radix_digit(byte_at(source, at)) < radix {
        at += 1;
        if byte_at(source, at) == '_' && radix_digit(byte_at(source, at + 1)) < radix { at += 1; }
    }
    return at;
}

fn template_delimiter(source: const u8[:], start: i64) -> i64 {
    var at = start;
    while at < source.len {
        let byte = source[at];
        if byte == '`' || (byte == '$' && byte_at(source, at + 1) == '{') { return at; }
        at += if byte == '\\' { 2 } else { 1 };
    }
    return -1;
}

let COMPOUND_PUNCTUATION_PREFIX = byte_set("!%&*+-./<=>?^|");

fn punctuation_end(source: const u8[:], start: i64, first: u8) -> i64 {
    let second = byte_at(source, start + 1);
    if first == '?' && second == '.' && !decimal_digit(byte_at(source, start + 2)) {
        return start + 2;
    }
    if second == '=' {
        if first == '=' || first == '!' {
            if byte_at(source, start + 2) == '=' { return start + 3; }
            return start + 2;
        }
        if first == '<' || first == '>' || first == '+' || first == '-' ||
           first == '*' || first == '/' || first == '%' ||
           first == '&' || first == '|' || first == '^' { return start + 2; }
    }
    if first == '=' && second == '>' { return start + 2; }
    if first == '.' && second == '.' && byte_at(source, start + 2) == '.' { return start + 3; }
    if first == second && (first == '&' || first == '|' || first == '?' || first == '*') &&
       byte_at(source, start + 2) == '=' { return start + 3; }
    if first == second && (first == '+' || first == '-' || first == '&' ||
                           first == '|' || first == '?' || first == '*') { return start + 2; }
    return start + 1;
}

fn scan(source: const u8[:], offset: i64) -> Token {
    if offset == source.len {
        return Token { kind: TokenKind.End, start: offset, end: offset, line_break: false };
    }
    var start = offset;
    var byte = source[start];
    var line_break = false;
    while byte == 32 || (byte >= 9 && byte <= 13) {
        line_break = line_break || byte == 10 || byte == 13;
        start += 1;
        if start == source.len {
            return Token { kind: TokenKind.End, start: start, end: start, line_break: line_break };
        }
        byte = source[start];
    }
    if byte >= 128 || byte == '/' || (start == 0 && byte == '#') {
        let trivia = skip_trivia(source, start);
        if trivia.unterminated_comment {
            return Token { kind: TokenKind.Invalid, start: trivia.comment_start, end: trivia.end, line_break: line_break || trivia.line_break };
        }
        start = trivia.end;
        line_break = line_break || trivia.line_break;
        if start == source.len {
            return Token { kind: TokenKind.End, start: start, end: start, line_break: line_break };
        }
        byte = source[start];
    }
    var token = Token { kind: TokenKind.End, start: start, end: start, line_break: line_break };
    var at = start + 1;
    var initial_width = if identifier_start(byte) { 1 }
                        else if byte >= 128 { unicode_identifier_width(source, start, false) }
                        else if byte == '\\' { identifier_escape_width(source, start, false) }
                        else { 0 };
    if byte == '#' && at < source.len {
        let next = source[at];
        if identifier_start(next) { initial_width = 2; }
        else if next >= 128 {
            let width = unicode_identifier_width(source, at, false);
            if width > 0 { initial_width = width + 1; }
        } else if next == '\\' {
            let width = identifier_escape_width(source, at, false);
            if width > 0 { initial_width = width + 1; }
        }
    }
    if initial_width != 0 {
        token.kind = TokenKind.Identifier;
        let end, escaped = identifier_tail(source, start + initial_width);
        at = end;
        token.escaped = byte == '\\' || escaped || (byte == '#' && source[start + 1] == '\\');
    } else if byte == '#' && byte_at(source, at) != '!' {
        // Keep the empty private identifier as a token for parser recovery.
        token.kind = TokenKind.Identifier;
    } else if decimal_digit(byte) || (byte == 46 && decimal_digit(byte_at(source, at))) {
        token.kind = TokenKind.Number;
        let radix = numeric_radix(source, start);
        if radix == 10 { at = decimal_end(source, start); }
        else {
            at = radix_end(source, start, radix);
            if at == start + 2 { token.kind = TokenKind.Invalid; }
        }
        if token.kind == TokenKind.Number && byte_at(source, at) == 'n' &&
           (radix != 10 || (at == decimal_digits_end(source, start) &&
                            (byte != '0' || at == start + 1))) {
            token.kind = TokenKind.BigInt;
            at += 1;
        }
    } else if byte == 34 || byte == 39 {
        token.kind = TokenKind.Invalid;
        while at < source.len {
            let next = source[at];
            if next == byte {
                token.kind = TokenKind.String;
                at += 1;
                break;
            }
            if next == 10 || next == 13 { break; }
            at += 1;
            if next == 92 && at < source.len {
                if source[at] == 13 && byte_at(source, at + 1) == 10 { at += 1; }
                at += 1;
            }
        }
    } else if (byte >= 33 && byte <= 47) || (byte >= 58 && byte <= 64) ||
              (byte == 91 || byte == 93 || byte == 94 || byte == 96) || (byte >= 123 && byte <= 126) {
        token.kind = TokenKind.Punctuation;
        if COMPOUND_PUNCTUATION_PREFIX.members[byte] { at = punctuation_end(source, start, byte); }
    } else {
        token.kind = TokenKind.Invalid;
    }
    token.end = at;
    return token;
}
