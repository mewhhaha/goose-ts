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
        if at < end && source[at] == '\\' { return at, -2; }
    } else if braced {
        if value > 0x10ffff {
            regexp_error(checker, source, path, first, "TS1198: An extended Unicode escape value must be between 0x0 and 0x10FFFF inclusive.");
        }
        if at == end { regexp_error(checker, source, path, at, "TS1126: Unexpected end of text."); }
        else if source[at] != '}' { regexp_error(checker, source, path, at, "TS1199: Unterminated Unicode escape sequence."); }
    }
    if braced && at < end && source[at] == '}' { return at + 1, value; }
    if unicode && !braced && value >= 0xd800 && value <= 0xdbff && at + 6 <= end &&
       source[at] == '\\' && source[at + 1] == 'u' {
        let low, next = escape_digits(source, at + 2, 4);
        if low >= 0xdc00 && low <= 0xdfff {
            return next, 0x10000 + (value - 0xd800) * 1024 + low - 0xdc00;
        }
    }
    return at, value;
}

let REGEXP_SYNTAX = byte_set("^$\\.*+?()[]{}|/");
let REGEXP_SET_ESCAPES = byte_set("!#%&*+,-.:;<=>?@^`~");
let REGEXP_STRING_SET = -3;

// ECMAScript property aliases, sorted for contains_sorted_name. Script
// and General_Category values come from Unicode 15.1 PropertyValueAliases.
// The binary properties use the ECMAScript subset of PropertyAliases.
// Matching is case-sensitive and does not use Unicode loose matching.
// https://www.unicode.org/license.txt
let REGEXP_SCRIPT_NAMES: const u8[:] = "Adlam Adlm Aghb Ahom Anatolian_Hieroglyphs Arab Arabic Armenian Armi Armn Avestan Avst Bali Balinese Bamu Bamum Bass Bassa_Vah Batak Batk Beng Bengali Bhaiksuki Bhks Bopo Bopomofo Brah Brahmi Brai Braille Bugi Buginese Buhd Buhid Cakm Canadian_Aboriginal Cans Cari Carian Caucasian_Albanian Chakma Cham Cher Cherokee Chorasmian Chrs Common Copt Coptic Cpmn Cprt Cuneiform Cypriot Cypro_Minoan Cyrillic Cyrl Deseret Deva Devanagari Diak Dives_Akuru Dogr Dogra Dsrt Dupl Duployan Egyp Egyptian_Hieroglyphs Elba Elbasan Elym Elymaic Ethi Ethiopic Geor Georgian Glag Glagolitic Gong Gonm Goth Gothic Gran Grantha Greek Grek Gujarati Gujr Gunjala_Gondi Gurmukhi Guru Han Hang Hangul Hani Hanifi_Rohingya Hano Hanunoo Hatr Hatran Hebr Hebrew Hira Hiragana Hluw Hmng Hmnp Hrkt Hung Imperial_Aramaic Inherited Inscriptional_Pahlavi Inscriptional_Parthian Ital Java Javanese Kaithi Kali Kana Kannada Katakana Katakana_Or_Hiragana Kawi Kayah_Li Khar Kharoshthi Khitan_Small_Script Khmer Khmr Khoj Khojki Khudawadi Kits Knda Kthi Lana Lao Laoo Latin Latn Lepc Lepcha Limb Limbu Lina Linb Linear_A Linear_B Lisu Lyci Lycian Lydi Lydian Mahajani Mahj Maka Makasar Malayalam Mand Mandaic Mani Manichaean Marc Marchen Masaram_Gondi Medefaidrin Medf Meetei_Mayek Mend Mende_Kikakui Merc Mero Meroitic_Cursive Meroitic_Hieroglyphs Miao Mlym Modi Mong Mongolian Mro Mroo Mtei Mult Multani Myanmar Mymr Nabataean Nag_Mundari Nagm Nand Nandinagari Narb Nbat New_Tai_Lue Newa Nko Nkoo Nshu Nushu Nyiakeng_Puachue_Hmong Ogam Ogham Ol_Chiki Olck Old_Hungarian Old_Italic Old_North_Arabian Old_Permic Old_Persian Old_Sogdian Old_South_Arabian Old_Turkic Old_Uyghur Oriya Orkh Orya Osage Osge Osma Osmanya Ougr Pahawh_Hmong Palm Palmyrene Pau_Cin_Hau Pauc Perm Phag Phags_Pa Phli Phlp Phnx Phoenician Plrd Prti Psalter_Pahlavi Qaac Qaai Rejang Rjng Rohg Runic Runr Samaritan Samr Sarb Saur Saurashtra Sgnw Sharada Shavian Shaw Shrd Sidd Siddham SignWriting Sind Sinh Sinhala Sogd Sogdian Sogo Sora Sora_Sompeng Soyo Soyombo Sund Sundanese Sylo Syloti_Nagri Syrc Syriac Tagalog Tagb Tagbanwa Tai_Le Tai_Tham Tai_Viet Takr Takri Tale Talu Tamil Taml Tang Tangsa Tangut Tavt Telu Telugu Tfng Tglg Thaa Thaana Thai Tibetan Tibt Tifinagh Tirh Tirhuta Tnsa Toto Ugar Ugaritic Unknown Vai Vaii Vith Vithkuqi Wancho Wara Warang_Citi Wcho Xpeo Xsux Yezi Yezidi Yi Yiii Zanabazar_Square Zanb Zinh Zyyy Zzzz";
let REGEXP_CATEGORY_NAMES: const u8[:] = "C Cased_Letter Cc Cf Close_Punctuation Cn Co Combining_Mark Connector_Punctuation Control Cs Currency_Symbol Dash_Punctuation Decimal_Number Enclosing_Mark Final_Punctuation Format Initial_Punctuation L LC Letter Letter_Number Line_Separator Ll Lm Lo Lowercase_Letter Lt Lu M Mark Math_Symbol Mc Me Mn Modifier_Letter Modifier_Symbol N Nd Nl No Nonspacing_Mark Number Open_Punctuation Other Other_Letter Other_Number Other_Punctuation Other_Symbol P Paragraph_Separator Pc Pd Pe Pf Pi Po Private_Use Ps Punctuation S Sc Separator Sk Sm So Space_Separator Spacing_Mark Surrogate Symbol Titlecase_Letter Unassigned Uppercase_Letter Z Zl Zp Zs cntrl digit punct";
let REGEXP_BINARY_NAMES: const u8[:] = "AHex ASCII ASCII_Hex_Digit Alpha Alphabetic Any Assigned Bidi_C Bidi_Control Bidi_M Bidi_Mirrored CI CWCF CWCM CWKCF CWL CWT CWU Case_Ignorable Cased Changes_When_Casefolded Changes_When_Casemapped Changes_When_Lowercased Changes_When_NFKC_Casefolded Changes_When_Titlecased Changes_When_Uppercased DI Dash Default_Ignorable_Code_Point Dep Deprecated Dia Diacritic EBase EComp EMod EPres Emoji Emoji_Component Emoji_Modifier Emoji_Modifier_Base Emoji_Presentation Ext ExtPict Extended_Pictographic Extender Gr_Base Gr_Ext Grapheme_Base Grapheme_Extend Hex Hex_Digit IDC IDS ID_Continue ID_Start Ideo Ideographic Join_C Join_Control LOE Logical_Order_Exception Lower Lowercase Math NChar Noncharacter_Code_Point Pat_Syn Pat_WS Pattern_Syntax Pattern_White_Space QMark Quotation_Mark RI Radical Regional_Indicator SD STerm Sentence_Terminal Soft_Dotted Term Terminal_Punctuation UIdeo Unified_Ideograph Upper Uppercase VS Variation_Selector White_Space XIDC XIDS XID_Continue XID_Start space";
let REGEXP_STRINGS_NAMES: const u8[:] = "Basic_Emoji Emoji_Keycap_Sequence RGI_Emoji RGI_Emoji_Flag_Sequence RGI_Emoji_Modifier_Sequence RGI_Emoji_Tag_Sequence RGI_Emoji_ZWJ_Sequence";

fn regexp_property_end(source: const u8[:], first: i64, end: i64) -> i64 {
    var at = first;
    while at < end && ASCII_IDENTIFIER_PART.members[source[at]] && source[at] != '$' { at += 1; }
    return at;
}

fn regexp_property(checker: Checker&, source: const u8[:], path: const u8[:], first: i64,
                   end: i64, unicode: u8, negated: bool) -> i64, i64 {
    var at = regexp_property_end(source, first, end);
    let name = source[first..at];
    var value = -1;
    var missing = false;
    if at < end && source[at] == '=' {
        let category = name == "gc" || name == "General_Category";
        let script = name == "sc" || name == "scx" || name == "Script" || name == "Script_Extensions";
        if name.len == 0 { regexp_error(checker, source, path, first, "TS1523: Expected a Unicode property name."); }
        else if !category && !script { regexp_error(checker, source, path, first, "TS1524: Unknown Unicode property name."); }
        let start = at + 1;
        at = regexp_property_end(source, start, end);
        if at == start {
            regexp_error(checker, source, path, start, "TS1525: Expected a Unicode property value.");
            missing = true;
        } else if (category || script) &&
                  !contains_sorted_name(if category { REGEXP_CATEGORY_NAMES } else { REGEXP_SCRIPT_NAMES }, source[start..at]) {
            regexp_error(checker, source, path, start, "TS1526: Unknown Unicode property value.");
        }
    } else if name.len == 0 {
        regexp_error(checker, source, path, first, "TS1527: Expected a Unicode property name or value.");
        missing = true;
    } else if contains_sorted_name(REGEXP_STRINGS_NAMES, name) {
        if unicode != 'v' {
            regexp_error(checker, source, path, first, "TS1528: Any Unicode property that would possibly match more than a single character is only available when the Unicode Sets (v) flag is set.");
        } else if negated { regexp_negated_strings(checker, source, path, first); }
        else { value = REGEXP_STRING_SET; }
    } else if !contains_sorted_name(REGEXP_BINARY_NAMES, name) && !contains_sorted_name(REGEXP_CATEGORY_NAMES, name) {
        regexp_error(checker, source, path, first, "TS1529: Unknown Unicode property name or value.");
    }
    if at < end && source[at] == '}' { at += 1; }
    else if !missing { regexp_error(checker, source, path, at, "TS1005: '}' expected."); }
    return at, value;
}

// A malformed hexadecimal escape can end at the next backslash. In
// recovery the scanner has already reported an error at that position.
fn regexp_escape(checker: Checker&, source: const u8[:], path: const u8[:], start: i64,
                 end: i64, unicode: u8, inside: bool, recovering: bool) -> i64, i64 {
    let kind = source[start + 1];
    var at = start + 2;
    if kind == 'x' || kind == 'u' { return regexp_hex_escape(checker, source, path, start, end, unicode != 0); }
    if kind == 'd' || kind == 'D' || kind == 'w' || kind == 'W' || kind == 's' || kind == 'S' {
        return at, -1;
    }
    if kind == 'q' && unicode == 'v' && !inside {
        if !recovering { regexp_error(checker, source, path, start, "TS1511: '\\q' is only available inside character class."); }
        return at, -1;
    }
    if kind == 'p' || kind == 'P' || (unicode == 'v' && kind == 'q') {
        if at < end && source[at] == '{' {
            if unicode == 0 && !recovering {
                regexp_error(checker, source, path, start, "TS1530: Unicode property value expressions are only available when the Unicode (u) flag or the Unicode Sets (v) flag is set.");
            }
            return regexp_property(checker, source, path, at + 1, end, unicode, kind == 'P');
        } else if unicode != 0 && !recovering {
            if kind == 'q' {
                regexp_error(checker, source, path, start, "TS1521: '\\q' must be followed by string alternatives enclosed in braces.");
            } else {
                regexp_error(checker, source, path, start, if kind == 'p' {
                    "TS1531: '\\p' must be followed by a Unicode property value expression enclosed in braces."
                } else { "TS1531: '\\P' must be followed by a Unicode property value expression enclosed in braces." });
            }
        }
        return at, -1;
    }
    if kind == 'b' { return at, 8; }
    if kind == 't' { return at, 9; }
    if kind == 'n' { return at, 10; }
    if kind == 'v' { return at, 11; }
    if kind == 'f' { return at, 12; }
    if kind == 'r' { return at, 13; }
    if kind == 'c' {
        if at < end {
            let upper = source[at] & 0xdf;
            if upper >= 'A' && upper <= 'Z' { return at + 1, (upper & 31) as i64; }
        }
        if unicode != 0 && !recovering {
            regexp_error(checker, source, path, start, "TS1512: '\\c' must be followed by an ASCII letter.");
        }
        return at, kind as i64;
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
    if unicode != 0 && !recovering && !REGEXP_SYNTAX.members[kind] &&
       !(inside && (kind == '-' || (unicode == 'v' && REGEXP_SET_ESCAPES.members[kind]))) &&
       !(!inside && kind == 'B') {
        regexp_error(checker, source, path, start, "TS1535: This character cannot be escaped in a regular expression.");
    }
    if kind >= 128 {
        let value, width = decode_nonascii(source, start + 1);
        return start + 1 + max(1, width), value as i64;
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
    string_start: i64 = -1,
    negated: bool = false,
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

fn regexp_string_alternatives(checker: Checker&, source: const u8[:], path: const u8[:],
                              first: i64, end: i64) -> i64, i64 {
    var at = first;
    var length = 0;
    var strings = false;
    while at < end {
        let byte = source[at];
        if byte == '|' || byte == '}' {
            if length != 1 { strings = true; }
            if byte == '}' { return at + 1, if strings { REGEXP_STRING_SET } else { -1 }; }
            length = 0;
            at += 1;
            continue;
        }
        length += 1;
        if byte == '\\' && at + 1 < end {
            let kind = source[at + 1];
            if kind == 'q' || kind == 'p' || kind == 'P' || kind == 'w' || kind == 'W' ||
               kind == 'd' || kind == 'D' || kind == 's' || kind == 'S' {
                regexp_error(checker, source, path, at, "TS1535: This character cannot be escaped in a regular expression.");
                at += 2;
            } else {
                let next, _ = regexp_escape(checker, source, path, at, end, 'v', true, false);
                at = next;
            }
        } else if byte >= 128 {
            let _, width = decode_nonascii(source, at);
            at += max(1, width);
        } else {
            if REGEXP_SET_SYNTAX.members[byte] || byte == '[' || byte == ']' {
                regexp_unexpected(checker, source, path, at, byte);
            }
            at += 1;
        }
    }
    regexp_error(checker, source, path, end, "TS1005: '}' expected.");
    return end + 1, -1;
}

fn regexp_negated_strings(checker: Checker&, source: const u8[:], path: const u8[:], at: i64) {
    regexp_error(checker, source, path, at, "TS1518: Anything that would possibly match more than a single character is invalid inside a negated character class.");
}

// Each nested Unicode set has its own pending range. A negative value
// denotes a whole class (such as \w), which cannot bound a Unicode range.
fn regexp_character_class(checker: Checker&, source: const u8[:], path: const u8[:], first: i64,
                          end: i64, unicode: u8) -> i64 {
    var stack: RegexpRange[>..<] = [];
    var range = RegexpRange { open: first };
    var recovery = -1;
    var at = first + 1;
    while at < end {
        let byte = source[at];
        var start = at;
        var value = -1;
        if byte == '^' && at == range.open + 1 { range.negated = true; at += 1; continue; }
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
            if range.string_start >= 0 {
                if range.negated { regexp_negated_strings(checker, source, path, range.string_start); }
                else { value = REGEXP_STRING_SET; }
            }
            at += 1;
            if stack.len == 0 { return at; }
            start = range.open;
            range = stack.pop();
        } else if byte == '\\' && unicode == 'v' && at + 2 < end && source[at + 1] == 'q' && source[at + 2] == '{' {
            let next, decoded = regexp_string_alternatives(checker, source, path, at + 3, end);
            if next > end { return end; }
            value = decoded;
            at = next;
        } else if byte == '\\' && at + 1 < end {
            let next, decoded = regexp_escape(checker, source, path, at, end, unicode, true, at == recovery);
            if decoded == -2 { recovery = next; }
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
        // Subtraction preserves the first operand's string capability.
        // An intersection requires a string-capable operand on both sides.
        if range.operation == '&' && value != REGEXP_STRING_SET { range.string_start = -1; }
        if value == REGEXP_STRING_SET {
            if range.operation == 0 { range.string_start = start; }
            else if !checker.typescript && range.negated && range.operation == '|' {
                regexp_negated_strings(checker, source, path, start);
            }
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

struct RegexpGroup {
    name: Span,
    active: bool = true,
}

struct RegexpReference {
    at: i64,
    number: i64 = 0,
    name: Span = Span { start: 0, end: 0 },
}

root struct RegexpCaptures {
    count: i64 = 0,
    named: bool = false,
    missing_at_end: bool = false,
    names: u8[>..] = [],
    groups: RegexpGroup[>..<] = [],
    references: RegexpReference[>..<] = [],
}

fn regexp_has_name(captures: const RegexpCaptures&, key: Span, active_only: bool) -> bool {
    for group in captures.groups {
        if active_only && !group.active { continue; }
        if captures.names[group.name.start..group.name.end] == captures.names[key.start..key.end] { return true; }
    }
    return false;
}

fn regexp_group_name(checker: Checker&, source: const u8[:], path: const u8[:], first: i64, end: i64,
                     captures: RegexpCaptures&, reference: bool) -> i64 {
    var at = first;
    if first < end {
        let byte = source[first];
        if identifier_start(byte) || (byte >= 128 && unicode_identifier_width(source, first, false) > 0) ||
           (!checker.typescript && byte == '\\' && identifier_escape_width(source, first, false) > 0) {
            at = identifier_tail_end(source, first);
        }
    }
    if at == first {
        regexp_error(checker, source, path, first, "TS1514: Expected a capturing group name.");
    } else {
        let start = captures.names.len;
        append_escaped_export_name(source[first..at], captures.names);
        let name = Span { start: start, end: captures.names.len };
        if reference {
            captures.references.push(RegexpReference { at: first, name: name });
        } else {
            if regexp_has_name(captures, name, true) {
                regexp_error(checker, source, path, first, "TS1515: Named capturing groups with the same name must be mutually exclusive to each other.");
            }
            captures.groups.push(RegexpGroup { name: name });
        }
        if at == end || source[at] != '>' { regexp_error(checker, source, path, at, "TS1005: '>' expected."); }
    }
    if at == end { captures.missing_at_end = true; }
    if at < end && source[at] == '>' { return at + 1; }
    return at;
}

// Forward references are legal. Validate both kinds of backreference
// against the complete set of captures after processing all alternatives.
fn check_regexp_references(checker: Checker&, source: const u8[:], path: const u8[:],
                           captures: const RegexpCaptures&, unicode: bool) {
    for item in captures.references {
        if item.number > 0 {
            if item.number <= captures.count { continue; }
            seek_diagnostic(checker, source, item.at);
            append_diagnostic_position(checker.diagnostics, path, checker.position);
            if captures.count == 0 {
                checker.diagnostics.text.append("TS1534: This backreference refers to a group that does not exist. There are no capturing groups in this regular expression.\n");
            } else {
                checker.diagnostics.text.append("TS1533: This backreference refers to a group that does not exist. There are only ");
                format(checker.diagnostics.text, captures.count);
                checker.diagnostics.text.append(" capturing groups in this regular expression.\n");
            }
            checker.failed = true;
        } else if item.name.start < item.name.end {
            if regexp_has_name(captures, item.name, false) { continue; }
            seek_diagnostic(checker, source, item.at);
            append_diagnostic_position(checker.diagnostics, path, checker.position);
            checker.diagnostics.text.append("TS1532: There is no capturing group named '");
            checker.diagnostics.text.append(captures.names[item.name.start..item.name.end]);
            checker.diagnostics.text.append("' in this regular expression.\n");
            checker.failed = true;
        } else if unicode || captures.named {
            regexp_error(checker, source, path, item.at, "TS1510: '\\k' must be followed by a capturing group name enclosed in angle brackets.");
        }
    }
}

// Compare the bounds as decimal strings. The grammar does not impose a
// machine integer limit on the size of either bound.
fn regexp_descending_bounds(source: const u8[:], lower: Span, upper: Span) -> bool {
    var left = lower.start;
    var right = upper.start;
    while left < lower.end && source[left] == '0' { left += 1; }
    while right < upper.end && source[right] == '0' { right += 1; }
    if lower.end - left != upper.end - right { return lower.end - left > upper.end - right; }
    while left < lower.end {
        if source[left] != source[right] { return source[left] > source[right]; }
        left += 1;
        right += 1;
    }
    return false;
}

fn regexp_quantifier(checker: Checker&, source: const u8[:], path: const u8[:], start: i64,
                     end: i64, unicode: bool, available: bool) -> i64 {
    var at = start + 1;
    if source[start] == '{' {
        while at < end && decimal_digit(source[at]) { at += 1; }
        let lower = Span { start: start + 1, end: at };
        let comma = at < end && source[at] == ',';
        if comma { at += 1; }
        let upper_start = at;
        while at < end && decimal_digit(source[at]) { at += 1; }
        let closed = at < end && source[at] == '}';
        if lower.start == lower.end {
            if !unicode || !comma || (upper_start == at && !closed) { return start; }
            regexp_error(checker, source, path, lower.start, "TS1505: Incomplete quantifier. Digit expected.");
        }
        if !unicode && !closed { return start; }
        if upper_start < at && regexp_descending_bounds(source, lower, Span { start: upper_start, end: at }) {
            regexp_error(checker, source, path, lower.start, "TS1506: Numbers out of order in quantifier.");
        }
        if closed { at += 1; }
        else { regexp_error(checker, source, path, at, "TS1005: '}' expected."); }
    }
    if !available { regexp_error(checker, source, path, start, "TS1507: There is nothing available for repetition."); }
    if at < end && source[at] == '?' { at += 1; }
    return at;
}

struct RegexpScope {
    first_group: i64,
    repeatable: bool = true,
}

fn check_regexp_literal(checker: Checker&, source: const u8[:], path: const u8[:], token: Token) {
    var end = token.end - 1;
    while end > token.start && source[end] != '/' { end -= 1; }
    let unicode = regexp_flags(checker, source, path, end + 1, token.end, false);
    var captures = RegexpCaptures {};
    var scopes: RegexpScope[>..<] = [];
    var repeatable = false;
    var recovery = -1;
    var at = token.start + 1;
    while at < end {
        let byte = source[at];
        if byte == '*' || byte == '+' || byte == '?' || byte == '{' {
            let next = regexp_quantifier(checker, source, path, at, end, unicode != 0, repeatable);
            if next != at {
                repeatable = false;
                at = next;
                continue;
            }
            if unicode != 0 { regexp_unexpected(checker, source, path, at, byte); }
        }
        repeatable = byte != '^' && byte != '$' && byte != '|' && byte != '(';
        if byte == '\\' {
            if at + 1 == end { break; }
            let kind = source[at + 1];
            repeatable = kind != 'b' && kind != 'B';
            if kind != 'k' && (kind == '0' || !decimal_digit(kind)) {
                let next, decoded = regexp_escape(checker, source, path, at, end, unicode, false, at == recovery);
                if decoded == -2 { recovery = next; }
                at = next;
            } else if kind == 'k' && at + 2 < end && source[at + 2] == '<' {
                at = regexp_group_name(checker, source, path, at + 3, end, captures, true);
            } else if kind == 'k' {
                if at != recovery { captures.references.push(RegexpReference { at: at }); }
                at += 2;
            } else {
                at += 1;
                let first = at;
                var number = 0;
                while at < end && decimal_digit(source[at]) {
                    if number <= end { number = number * 10 + (source[at] - '0') as i64; }
                    at += 1;
                }
                captures.references.push(RegexpReference { at: first, number: number });
            }
            continue;
        }
        if byte == '[' {
            at = regexp_character_class(checker, source, path, at, end, unicode);
            continue;
        }
        if (byte == '}' || byte == ']') && unicode != 0 { regexp_unexpected(checker, source, path, at, byte); }
        if byte == '|' {
            let start = if scopes.len == 0 { 0 } else { scopes[scopes.len - 1].first_group };
            for index in start..captures.groups.len { captures.groups[index].active = false; }
        } else if byte == ')' {
            if scopes.len == 0 { regexp_unexpected(checker, source, path, at, byte); }
            else {
                let scope = scopes.pop();
                repeatable = scope.repeatable;
                // TypeScript 7 checks duplicate names in enclosing alternatives.
                // ts-rust also retains names from completed sibling groups.
                for index in scope.first_group..captures.groups.len { captures.groups[index].active = !checker.typescript; }
            }
        } else if byte == '(' {
            let first = at + 2;
            if at + 1 >= end || source[at + 1] != '?' {
                captures.count += 1;
            } else if first == end {
                regexp_error(checker, source, path, end, "TS1005: ':' expected.");
                captures.missing_at_end = true;
            } else if source[first] == '<' && source[first + 1] != '=' && source[first + 1] != '!' {
                if checker.target_year < 2018 {
                    regexp_error(checker, source, path, first, "TS1503: Named capturing groups are only available when targeting 'ES2018' or later.");
                }
                captures.count += 1;
                captures.named = true;
                at = regexp_group_name(checker, source, path, first + 1, end, captures, false);
                scopes.push(RegexpScope { first_group: captures.groups.len });
                continue;
            } else if source[first] == '<' || source[first] == '=' || source[first] == '!' {
                let behind = source[first] == '<';
                scopes.push(RegexpScope { first_group: captures.groups.len, repeatable: !behind && unicode == 0 });
                at = first + (if behind { 2 } else { 1 });
                continue;
            } else {
                var last = first;
                while last < end && (source[last] == '-' || source[last] >= 128 || ASCII_IDENTIFIER_PART.members[source[last]]) { last += 1; }
                if last > first {
                    if !checker.typescript && checker.target_year < 2025 {
                        regexp_error(checker, source, path, first, "TS18062: Regular expression pattern modifiers are only available when targeting 'es2025' or later.");
                    }
                    regexp_flags(checker, source, path, first, last, true);
                    if last == end || source[last] != ':' { regexp_error(checker, source, path, last, "TS1005: ':' expected."); }
                    if last == end { captures.missing_at_end = true; }
                }
                at = last;
                if at < end && source[at] == ':' { at += 1; }
                scopes.push(RegexpScope { first_group: captures.groups.len });
                continue;
            }
            scopes.push(RegexpScope { first_group: captures.groups.len });
            at = if captures.missing_at_end { end } else { at + 1 };
            continue;
        }
        at += 1;
    }
    if scopes.len > 0 && !captures.missing_at_end { regexp_error(checker, source, path, end, "TS1005: ')' expected."); }
    check_regexp_references(checker, source, path, captures, unicode != 0);
}
