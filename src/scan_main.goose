import os;
import scanner;

fn token_kind_name(kind: TokenKind) -> const u8[:] {
    const for <name, field> in fields<TokenKindValues> {
        if kind == TokenKind.field { return name; }
    }
    abort("unknown token kind");
}

fn main() {
    if arg_count() != 2 { abort("usage: ts-goose-scan <source-file>"); }
    var path: u8[>..] = [];
    arg(1, path);
    var source: u8[>..] = [];
    if !read_file(path, source) { abort("could not read source file"); }
    var offset: i64 = 0;
    while true {
        let token = scan(source, offset);
        print("TokenKind.", token_kind_name(token.kind), " ", token.start, " ", token.end, " ", token.line_break);
        if token.kind == TokenKind.End { break; }
        offset = token.end;
    }
}
