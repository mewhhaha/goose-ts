fn regexp_error(checker: Checker&, source: const u8[:], path: const u8[:], at: i64, message: const u8[:]) {
    seek_diagnostic(checker, source, at);
    append_diagnostic_position(checker.diagnostics, path, checker.position);
    checker.diagnostics.text.append(message);
    checker.diagnostics.text.push('\n');
    checker.failed = true;
}

fn regexp_flags(checker: Checker&, source: const u8[:], path: const u8[:], start: i64, end: i64,
                modifiers: bool) -> u8 {
    var seen = 0;
    var unicode: u8 = 0;
    for at in start..end {
        let flag = source[at];
        if (flag & 0xc0) == 0x80 || (modifiers && flag == '-') { continue; }
        if flag != 'd' && flag != 'g' && flag != 'i' && flag != 'm' &&
           flag != 's' && flag != 'u' && flag != 'v' && flag != 'y' {
            regexp_error(checker, source, path, at, "TS1499: Unknown regular expression flag.");
            continue;
        }
        let bit = 1 << ((flag - 'a') as i64);
        if (seen & bit) != 0 {
            regexp_error(checker, source, path, at, "TS1500: Duplicate regular expression flag.");
            continue;
        }
        if modifiers && flag != 'i' && flag != 'm' && flag != 's' {
            regexp_error(checker, source, path, at, "TS1509: This regular expression flag cannot be toggled within a subpattern.");
            continue;
        }
        if flag == 'u' || flag == 'v' {
            if unicode != 0 {
                regexp_error(checker, source, path, at, "TS1502: The Unicode (u) flag and the Unicode Sets (v) flag cannot be set simultaneously.");
                continue;
            }
            unicode = flag;
        }
        seen |= bit;
        if flag == 'v' && checker.target_year < 2024 {
            regexp_error(checker, source, path, at, "TS1501: This regular expression flag is only available when targeting 'es2024' or later.");
        } else if flag == 'd' && checker.target_year < 2022 {
            regexp_error(checker, source, path, at, "TS1501: This regular expression flag is only available when targeting 'es2022' or later.");
        } else if flag == 's' && checker.target_year < 2018 && !modifiers {
            regexp_error(checker, source, path, at, "TS1501: This regular expression flag is only available when targeting 'es2018' or later.");
        }
    }
    return unicode;
}

fn regexp_hex_escape(checker: Checker&, source: const u8[:], path: const u8[:], start: i64, end: i64, unicode: bool) -> i64, i64 {
    let wide = source[start + 1] == 'u';
    let braced = wide && start + 2 < end && source[start + 2] == '{';
    if braced && !unicode {
        regexp_error(checker, source, path, start, "TS1538: Unicode escape sequences are only available when the Unicode (u) flag or the Unicode Sets (v) flag is set.");
    }
    let first = start + (if braced { 3 } else { 2 });
    let count = if wide { 4 } else { 2 };
    var at = first;
    var value = 0;
    while at < end && (braced || at - first < count) {
        let digit = escape_hex_value(source[at]);
        if digit < 0 { break; }
        if value <= 0x10ffff { value = value * 16 + digit; }
        at += 1;
    }
    if at == first || (!braced && at - first < count) {
        regexp_error(checker, source, path, at, "TS1125: Hexadecimal digit expected.");
    } else if braced {
        if value > 0x10ffff {
            regexp_error(checker, source, path, first, "TS1198: An extended Unicode escape value must be between 0x0 and 0x10FFFF inclusive.");
        }
        if at == end { regexp_error(checker, source, path, at, "TS1126: Unexpected end of text."); }
        else if source[at] != '}' { regexp_error(checker, source, path, at, "TS1199: Unterminated Unicode escape sequence."); }
    }
    if braced && at < end {
        if source[at] == '}' { return at + 1, value; }
        if unicode {
            var tail = at;
            while tail < end && ASCII_IDENTIFIER_PART.members[source[tail]] || (tail < end && source[tail] == '-') { tail += 1; }
            if tail < end && source[tail] == '}' {
                regexp_error(checker, source, path, tail, "TS1508: Unexpected '}'. Did you mean to escape it with backslash?");
            }
        }
    }
    if unicode && !braced && value >= 0xd800 && value <= 0xdbff && at + 6 <= end &&
       source[at] == '\\' && source[at + 1] == 'u' {
        let low, next = escape_digits(source, at + 2, 4);
        if low >= 0xdc00 && low <= 0xdfff {
            return next, 0x10000 + (value - 0xd800) * 1024 + low - 0xdc00;
        }
    }
    return at, value;
}

fn regexp_class_escape(checker: Checker&, source: const u8[:], path: const u8[:], start: i64,
                       end: i64, unicode: u8) -> i64, i64 {
    let kind = source[start + 1];
    var at = start + 2;
    if kind == 'x' || kind == 'u' { return regexp_hex_escape(checker, source, path, start, end, unicode != 0); }
    if kind == 'd' || kind == 'D' || kind == 'w' || kind == 'W' || kind == 's' || kind == 'S' {
        return at, -1;
    }
    if ((unicode != 0 && (kind == 'p' || kind == 'P')) || (unicode == 'v' && kind == 'q')) &&
       at < end && source[at] == '{' {
        while at < end && source[at] != '}' && source[at] != ']' { at += 1; }
        if at < end && source[at] == '}' { at += 1; }
        return at, -1;
    }
    if kind == 'b' { return at, 8; }
    if kind == 't' { return at, 9; }
    if kind == 'n' { return at, 10; }
    if kind == 'v' { return at, 11; }
    if kind == 'f' { return at, 12; }
    if kind == 'r' { return at, 13; }
    if kind == 'c' && at < end {
        let upper = source[at] & 0xdf;
        if upper >= 'A' && upper <= 'Z' { return at + 1, (upper & 31) as i64; }
    }
    if decimal_digit(kind) {
        if kind == '0' && (at == end || !decimal_digit(source[at])) { return at, 0; }
        if kind >= '8' {
            regexp_error(checker, source, path, start, "TS1537: Decimal escape sequences and backreferences are not allowed in a character class.");
            return at, kind as i64;
        }
        var value = (kind - '0') as i64;
        while at < end && at - start < 4 && value < 32 && source[at] >= '0' && source[at] <= '7' {
            value = value * 8 + (source[at] - '0') as i64;
            at += 1;
        }
        let hex = "0123456789abcdef";
        seek_diagnostic(checker, source, start);
        append_diagnostic_position(checker.diagnostics, path, checker.position);
        if kind == '0' {
            checker.diagnostics.text.append("TS1487: Octal escape sequences are not allowed. Use the syntax '\\x");
        } else {
            checker.diagnostics.text.append("TS1536: Octal escape sequences and backreferences are not allowed in a character class. If this was intended as an escape sequence, use the syntax '\\x");
        }
        checker.diagnostics.text.push(hex[value / 16]);
        checker.diagnostics.text.push(hex[value % 16]);
        checker.diagnostics.text.append(if kind == '0' { "'.\n" } else { "' instead.\n" });
        checker.failed = true;
        return at, value;
    }
    return at, kind as i64;
}

struct RegexpRange {
    open: i64,
    start: i64 = -1,
    value: i64 = -1,
    operation: u8 = 0,
    has_operand: bool = false,
    after_range: bool = false,
}

let REGEXP_DOUBLE_PUNCTUATORS = byte_set("!#%*+,.:;<=>?@~");
let REGEXP_SET_SYNTAX = byte_set("(){}|/-");

fn regexp_unexpected(checker: Checker&, source: const u8[:], path: const u8[:], at: i64, byte: u8) {
    seek_diagnostic(checker, source, at);
    append_diagnostic_position(checker.diagnostics, path, checker.position);
    checker.diagnostics.text.append("TS1508: Unexpected '");
    append_export_codepoint(byte as i64, checker.diagnostics.text);
    checker.diagnostics.text.append("'. Did you mean to escape it with backslash?\n");
    checker.failed = true;
}

// A set can contain a union of atoms and ranges, an intersection, or a
// subtraction. The first operator chooses the grammar for the entire set.
fn regexp_set_operator(checker: Checker&, source: const u8[:], path: const u8[:], at: i64,
                       end: i64, range: RegexpRange&) -> i64 {
    let byte = source[at];
    let doubled = at + 1 < end && source[at + 1] == byte;
    let missing = "TS1520: Expected a class set operand.";
    let mixed = "TS1519: Operators must not be mixed within a character class. Wrap it in a nested class instead.";
    if byte == ']' {
        if !range.has_operand && (range.operation == '&' || range.operation == '-') {
            regexp_error(checker, source, path, at, missing);
        }
        return at;
    }
    if doubled && (byte == '-' || byte == '&') {
        if !range.has_operand { regexp_error(checker, source, path, at, missing); }
        if range.operation == 0 { range.operation = byte; }
        if range.operation != byte { regexp_error(checker, source, path, at, mixed); }
        range.has_operand = false;
        if byte == '&' && at + 2 < end && source[at + 2] == '&' {
            regexp_unexpected(checker, source, path, at + 2, '&');
            return at + 3;
        }
        return at + 2;
    }
    if range.has_operand && range.start < 0 {
        if range.operation == '&' || range.operation == '-' {
            if byte == '-' || byte == '&' {
                if byte == '-' { regexp_error(checker, source, path, at, mixed); }
                else { regexp_unexpected(checker, source, path, at, byte); }
                range.has_operand = false;
                return at + 1;
            }
            regexp_error(checker, source, path, at, if range.operation == '&' { "TS1005: '&&' expected." }
                                                    else { "TS1005: '--' expected." });
        } else {
            if byte == '&' && checker.typescript && !range.after_range {
                // TypeScript uses the first atom's leading byte for the first separator.
                let first = range.open + (if source[range.open + 1] == '^' { 2 } else { 1 });
                regexp_unexpected(checker, source, path, at, if range.operation == 0 { source[first] } else { byte });
            }
            range.operation = '|';
        }
    }
    range.after_range = false;
    range.has_operand = true;
    if REGEXP_SET_SYNTAX.members[byte] {
        regexp_unexpected(checker, source, path, at, byte);
    } else if doubled && REGEXP_DOUBLE_PUNCTUATORS.members[byte] {
        regexp_error(checker, source, path, at, "TS1522: A character class must not contain a reserved double punctuator. Did you mean to escape it with backslash?");
        return at + 2;
    }
    return at;
}

// Each nested Unicode set has its own pending range. A negative value
// denotes a whole class (such as \w), which cannot bound a Unicode range.
fn regexp_character_class(checker: Checker&, source: const u8[:], path: const u8[:], first: i64,
                          end: i64, unicode: u8) -> i64 {
    var stack: RegexpRange[>..<] = [];
    var range = RegexpRange { open: first };
    var at = first + 1;
    while at < end {
        let byte = source[at];
        var start = at;
        var value = -1;
        if byte == '^' && at == range.open + 1 { at += 1; continue; }
        if unicode == 'v' {
            let next = regexp_set_operator(checker, source, path, at, end, range);
            if next != at { at = next; continue; }
        }
        if byte == '[' && unicode == 'v' {
            stack.push(range);
            range = RegexpRange { open: at };
            at += 1;
            continue;
        }
        if byte == ']' {
            at += 1;
            if stack.len == 0 { return at; }
            start = range.open;
            range = stack.pop();
        } else if byte == '\\' && at + 1 < end {
            let next, decoded = regexp_class_escape(checker, source, path, at, end, unicode);
            value = decoded;
            at = next;
        } else if byte >= 128 {
            let decoded, width = decode_nonascii(source, at);
            at += max(1, width);
            value = decoded as i64;
            // Legacy patterns operate on UTF-16 code units. A literal pair
            // ends a preceding range with its high surrogate and can start
            // a following range with its low surrogate.
            if unicode == 0 && value > 0xffff {
                if range.start >= 0 && range.value > 0xd800 + (value - 0x10000) / 1024 {
                    regexp_error(checker, source, path, range.start, "TS1517: Range out of order in character class.");
                }
                range.start = -1;
                value = 0xdc00 + (value & 1023);
            }
        } else {
            value = byte as i64;
            at += 1;
        }
        if range.start >= 0 {
            if range.value < 0 || value < 0 {
                if unicode != 0 {
                    let message = "TS1516: A character class range must not be bounded by another character class.";
                    if range.value < 0 { regexp_error(checker, source, path, range.start, message); }
                    if value < 0 { regexp_error(checker, source, path, start, message); }
                }
            } else if range.value > value {
                regexp_error(checker, source, path, range.start, "TS1517: Range out of order in character class.");
            }
            range.start = -1;
            range.after_range = true;
        } else if at + 1 < end && source[at] == '-' && range.operation != '&' && range.operation != '-' &&
                  (unicode == 'v' || source[at + 1] != ']') {
            if unicode == 'v' {
                if source[at + 1] == '-' { continue; }
                range.operation = '|';
                if source[at + 1] == ']' { at += 1; continue; }
            }
            range.start = start;
            range.value = value;
            at += 1;
        }
    }
    regexp_error(checker, source, path, end, "TS1005: ']' expected.");
    return end;
}

fn check_regexp_literal(checker: Checker&, source: const u8[:], path: const u8[:], token: Token) {
    var end = token.end - 1;
    while end > token.start && source[end] != '/' { end -= 1; }
    let unicode = regexp_flags(checker, source, path, end + 1, token.end, false);
    var at = token.start + 1;
    while at < end {
        let byte = source[at];
        if byte == '\\' {
            if at + 1 < end && (source[at + 1] == 'u' || source[at + 1] == 'x') {
                let next, _ = regexp_hex_escape(checker, source, path, at, end, unicode != 0);
                at = next;
            } else { at += 2; }
            continue;
        }
        if byte == '[' {
            at = regexp_character_class(checker, source, path, at, end, unicode);
            continue;
        }
        if byte == '(' && at + 2 < end && source[at + 1] == '?' {
            let first = at + 2;
            if source[first] == '<' {
                if checker.target_year < 2018 && source[first + 1] != '=' && source[first + 1] != '!' {
                    regexp_error(checker, source, path, first, "TS1503: Named capturing groups are only available when targeting 'ES2018' or later.");
                }
            } else {
                var last = first;
                while last < end && (source[last] == '-' || source[last] >= 128 || ASCII_IDENTIFIER_PART.members[source[last]]) { last += 1; }
                if last > first {
                    if !checker.typescript && checker.target_year < 2025 {
                        regexp_error(checker, source, path, first, "TS18062: Regular expression pattern modifiers are only available when targeting 'es2025' or later.");
                    }
                    regexp_flags(checker, source, path, first, last, true);
                    if last == end || source[last] != ':' { regexp_error(checker, source, path, last, "TS1005: ':' expected."); }
                    at = last;
                    continue;
                }
            }
        }
        at += 1;
    }
}
