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

fn regexp_hex_escape(checker: Checker&, source: const u8[:], path: const u8[:], start: i64, end: i64, unicode: bool) -> i64 {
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
        if source[at] == '}' { return at + 1; }
        if unicode {
            var tail = at;
            while tail < end && ASCII_IDENTIFIER_PART.members[source[tail]] || (tail < end && source[tail] == '-') { tail += 1; }
            if tail < end && source[tail] == '}' {
                regexp_error(checker, source, path, tail, "TS1508: Unexpected '}'. Did you mean to escape it with backslash?");
            }
        }
    }
    return at;
}

fn check_regexp_literal(checker: Checker&, source: const u8[:], path: const u8[:], token: Token) {
    var end = token.end - 1;
    while end > token.start && source[end] != '/' { end -= 1; }
    let unicode = regexp_flags(checker, source, path, end + 1, token.end, false);
    var depth = 0;
    var at = token.start + 1;
    while at < end {
        let byte = source[at];
        if byte == '\\' {
            if at + 1 < end && (source[at + 1] == 'u' || source[at + 1] == 'x') {
                at = regexp_hex_escape(checker, source, path, at, end, unicode != 0);
            } else { at += 2; }
            continue;
        }
        if byte == '[' && (depth == 0 || unicode == 'v') { depth += 1; }
        else if byte == ']' && depth > 0 { depth -= 1; }
        else if depth == 0 && byte == '(' && at + 2 < end && source[at + 1] == '?' {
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
    if depth > 0 { regexp_error(checker, source, path, end, "TS1005: ']' expected."); }
}
