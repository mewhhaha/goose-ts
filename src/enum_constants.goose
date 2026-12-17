import json;
import math;
import parser;
import std;

struct EnumConstant {
    types: u8 = TYPE_UNKNOWN,
    number: f64 = 0.0,
    text: Span = Span { start: 0, end: 0 },
    known: bool = false,
}

struct EnumMemberValue {
    name: Span,
    value: EnumConstant,
}

struct EnumDefinition {
    members: Span,
    name: Span,
    path: Span,
    exported: bool = false,
    types: u8 = TYPE_UNKNOWN,
    inlined: bool = false,
    ambient: bool = false,
}

struct EnumReference {
    origin: i64 = -1,
    member: i64 = -1,
    choices: Span = Span { start: 0, end: 0 },
    alias: i64 = -1,
    joined: i64 = 0,
    value: EnumConstant = EnumConstant {},
    found: bool = false,
    reverse: bool = false,
}

fn numeric_enum_constant(value: f64) -> EnumConstant {
    return EnumConstant { types: TYPE_NUMBER, number: value, known: true };
}

fn read_enum_number(source: const u8[:], token: Token) -> EnumConstant {
    let radix = numeric_radix(source, token.start);
    if radix != 10 {
        // Round the complete integer once. Repeated floating-point additions
        // can discard the low bits that distinguish a tie from rounding up.
        var significand = 0;
        var scale = 1.0;
        var halfway = false;
        var trailing = false;
        for byte in source[token.start + 2..token.end] {
            if byte == '_' { continue; }
            let digit = radix_digit(byte);
            if digit >= radix { return EnumConstant {}; }
            var mask = radix >> 1;
            while mask > 0 {
                let set = (digit & mask) != 0;
                if significand < 4503599627370496 {
                    significand = significand * 2 + (if set { 1 } else { 0 });
                } else {
                    if scale == 1.0 { halfway = set; }
                    else if set { trailing = true; }
                    scale *= 2.0;
                }
                mask >>= 1;
            }
        }
        if halfway && (trailing || (significand & 1) != 0) { significand += 1; }
        return numeric_enum_constant((significand as f64) * scale);
    }
    var decimal: u8[>..] = [];
    for byte in source[token.start..token.end] {
        if byte != '_' { decimal.push(byte); }
    }
    let value, valid = parse_flt(decimal[..]);
    return if valid { numeric_enum_constant(value) } else { EnumConstant {} };
}

fn enum_int32(value: f64) -> i32 {
    if value != value || value == INF || value == -INF { return 0; }
    return (enum_remainder(value, 4294967296.0) as i64) as! i32;
}

fn enum_remainder(left: f64, right: f64) -> f64 {
    if left != left || right != right || left == INF || left == -INF || right == 0.0 { return NAN; }
    var rest = if left < 0.0 { -left } else { left };
    let divisor = if right < 0.0 { -right } else { right };
    var scaled = divisor;
    while scaled <= rest * 0.5 { scaled *= 2.0; }
    while scaled >= divisor && rest >= divisor {
        if rest >= scaled { rest -= scaled; }
        scaled *= 0.5;
    }
    return if left < 0.0 { -rest } else { rest };
}

fn enum_power(base: f64, exponent: f64) -> EnumConstant {
    if exponent < -2147483648.0 || exponent > 2147483647.0 || exponent != exponent { return EnumConstant {}; }
    let integral = exponent as i64;
    if (integral as f64) != exponent { return EnumConstant {}; }
    var count = if integral < 0 { -integral } else { integral };
    var power = if integral < 0 { 1.0 / base } else { base };
    var value = 1.0;
    while count > 0 {
        if (count & 1) != 0 { value *= power; }
        count >>= 1;
        if count > 0 { power *= power; }
    }
    return numeric_enum_constant(value);
}

fn enum_binary_number(operator: const u8[:], left: f64, right: f64) -> EnumConstant {
    if operator == "+" { return numeric_enum_constant(left + right); }
    if operator == "-" { return numeric_enum_constant(left - right); }
    if operator == "*" { return numeric_enum_constant(left * right); }
    if operator == "/" { return numeric_enum_constant(left / right); }
    if operator == "%" { return numeric_enum_constant(enum_remainder(left, right)); }
    if operator == "**" { return enum_power(left, right); }
    let a = enum_int32(left);
    let b = enum_int32(right);
    let shift = b & 31;
    if operator == "|" { return numeric_enum_constant((a | b) as f64); }
    if operator == "^" { return numeric_enum_constant((a ^ b) as f64); }
    if operator == "&" { return numeric_enum_constant((a & b) as f64); }
    if operator == "<<" { return numeric_enum_constant((((a as! u32) << (shift as u32)) as! i32) as f64); }
    if operator == ">>" { return numeric_enum_constant((a >> shift) as f64); }
    if operator == ">>>" { return numeric_enum_constant(((a as! u32) >> (shift as u32)) as f64); }
    return EnumConstant {};
}

fn emit_enum_number(value: f64, output: u8[>..]&) {
    if value != value { output.append("NaN"); }
    else if value == INF { output.append("Infinity"); }
    else if value == -INF { output.append("-Infinity"); }
    else if value >= -9007199254740991.0 && value <= 9007199254740991.0 && value == ((value as i64) as f64) {
        format(output, value as i64);
    } else {
        var rendered: u8[>..] = [];
        json::format_number(rendered, value);
        let number = rendered[..];
        var exponent_at = 0;
        while exponent_at < number.len && number[exponent_at] != 'e' { exponent_at += 1; }
        if exponent_at == number.len {
            let end = if number.len >= 2 && number[number.len - 2..] == ".0" { number.len - 2 } else { number.len };
            output.append(number[..end]);
            return;
        }
        var at = exponent_at + 1;
        let negative_exponent = number[at] == '-';
        if negative_exponent || number[at] == '+' { at += 1; }
        var exponent = 0;
        for byte in number[at..] { exponent = exponent * 10 + (byte - '0'); }
        if negative_exponent { exponent = -exponent; }
        if exponent < -6 || exponent >= 21 {
            output.append(number[..exponent_at + 1]);
            if exponent >= 0 { output.push('+'); }
            format(output, exponent);
            return;
        }
        let first = if number[0] == '-' { 1 } else { 0 };
        if first > 0 { output.push('-'); }
        let point = 1 + exponent;
        if point <= 0 {
            output.append("0.");
            for zero in -point { output.push('0'); }
        }
        var digits = 0;
        for byte in number[first..exponent_at] {
            if byte == '.' { continue; }
            if point > 0 && digits == point { output.push('.'); }
            output.push(byte);
            digits += 1;
        }
        while digits < point {
            output.push('0');
            digits += 1;
        }
    }
}

fn emit_enum_constant(constant: EnumConstant, text: const u8[:], output: u8[>..]&) {
    if constant.types == TYPE_STRING { json::format_string(output, text[constant.text.start..constant.text.end]); }
    else { emit_enum_number(constant.number, output); }
}
