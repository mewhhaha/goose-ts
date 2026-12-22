import binary;
import os;
import parser;
import std;

// Parser arenas contain fixed-size records with file-local offsets. Cache
// them before resolving imports, so the next check can resolve against its
// current project configuration and filesystem.
struct FileSyntax {
    is_module: bool,
    has_global_augmentation: bool = false,
    script_jsx_intrinsics: bool = false,
    global_jsx_intrinsics: bool = false,
    script_jsx_attributes: bool = false,
    global_jsx_attributes: bool = false,
    script_jsx_element: bool = false,
    global_jsx_element: bool = false,
}

fn append_cache_word(output: u8[>..]&, word: u64) {
    for byte in 8 { output.push((word >> (byte * 8)) as! u8); }
}

fn cache_word(bytes: const u8[:]) -> u64 {
    var value: u64 = 0;
    for index in 8 { value |= (bytes[index] as u64) << (index * 8); }
    return value;
}

fn parse_cache_path(directory: const u8[:], path: const u8[:], output: u8[>..]&) {
    let digits = "0123456789abcdef";
    output.append(directory);
    if directory[directory.len - 1] != '/' { output.push('/'); }
    let key = hash(path);
    for index in 16 { output.push(digits[((key >> (index * 4)) & 15) as i64]); }
    output.append(".ast");
}

fn encode_parse_array<T>(values: const T[:], image: u8[>..]&) {
    let bytes = to_bytes(values);
    append_cache_word(image, bytes.len as u64);
    image.append(bytes);
}

fn decode_parse_array<T>(input: binary::Reader&) -> T[u64], bool {
    let width, ok = binary::read_bytes(input, 8);
    if !ok { return [], false; }
    let size = cache_word(width);
    if size > input.data.len as u64 { return [], false; }
    let bytes, present = binary::read_bytes(input, size as i64);
    if !present { return [], false; }
    return from_bytes<T[u64]>(bytes);
}

// The header identifies the compiler, dialect, parse flags, and exact source
// bytes. Check the checksum and decode all arenas before publishing any of them.
fn read_parse_cache(path: const u8[:], compiler: u64, source: const u8[:], dialect: u8,
                    parser: Parser&, declarations: Declaration[>..]&, syntax: FileSyntax&) -> bool {
    var image: u8[>..] = [];
    if !read_file(path, image) || image.len < 32 { return false; }
    if image[..4] != "TSP2" || cache_word(image[4..12]) != compiler || image[12] != dialect { return false; }
    let checksum_at = image.len - 8;
    if cache_word(image[16..24]) != source.len as u64 ||
       checksum_at - 24 < source.len || image[24..24 + source.len] != source { return false; }
    if hash(image[..checksum_at]) != cache_word(image[checksum_at..]) { return false; }

    var input = binary::reader(image[24 + source.len..checksum_at]);
    let top_level, top_level_valid = decode_parse_array<Declaration>(input);
    if !top_level_valid { return false; }
    let expressions, expressions_valid = decode_parse_array<Expression>(input);
    if !expressions_valid { return false; }
    let statements, statements_valid = decode_parse_array<Statement>(input);
    if !statements_valid { return false; }
    let locals, locals_valid = decode_parse_array<LocalDeclaration>(input);
    if !locals_valid { return false; }
    let parameters, parameters_valid = decode_parse_array<Parameter>(input);
    if !parameters_valid { return false; }
    let type_members, type_members_valid = decode_parse_array<TypeSyntax>(input);
    if !type_members_valid { return false; }
    let export_specifiers, export_specifiers_valid = decode_parse_array<ExportSpecifier>(input);
    if !export_specifiers_valid { return false; }
    let local_classes, local_classes_valid = decode_parse_array<Declaration>(input);
    if !local_classes_valid { return false; }
    let local_type_aliases, local_type_aliases_valid = decode_parse_array<LocalTypeAlias>(input);
    if !local_type_aliases_valid { return false; }
    let directives, directives_valid = decode_parse_array<CommentDirective>(input);
    if !directives_valid { return false; }
    if input.pos != input.data.len { return false; }

    parser.has_flow = (image[13] & 1) != 0;
    parser.has_exponent = (image[13] & 64) != 0;
    parser.has_jsx = (image[13] & 2) != 0;
    parser.has_import_expression = (image[13] & 16) != 0;
    parser.has_bare_variable = (image[14] & 4) != 0;
    parser.has_decorator_syntax = (image[14] & 8) != 0;
    parser.has_resource_syntax = (image[14] & 16) != 0;
    syntax.is_module = (image[13] & 4) != 0;
    syntax.has_global_augmentation = (image[13] & 8) != 0;
    syntax.script_jsx_intrinsics = (image[13] & 32) != 0;
    syntax.global_jsx_intrinsics = (image[13] & 128) != 0;
    syntax.script_jsx_attributes = (image[14] & 1) != 0;
    syntax.global_jsx_attributes = (image[14] & 2) != 0;
    syntax.script_jsx_element = (image[14] & 32) != 0;
    syntax.global_jsx_element = (image[14] & 64) != 0;
    declarations.append(top_level);
    parser.expressions.append(expressions);
    parser.statements.append(statements);
    parser.locals.append(locals);
    parser.parameters.append(parameters);
    parser.type_members.append(type_members);
    parser.export_specifiers.append(export_specifiers);
    parser.local_classes.append(local_classes);
    parser.local_type_aliases.append(local_type_aliases);
    parser.directives.append(directives);
    return true;
}

fn write_parse_cache(path: const u8[:], compiler: u64, source: const u8[:], dialect: u8,
                     parser: Parser&, declarations: const Declaration[:], syntax: FileSyntax) {
    var image: u8[>..] = [];
    image.append("TSP2");
    append_cache_word(image, compiler);
    image.push(dialect);
    let flags: u8 = (if parser.has_flow { 1 } else { 0 }) |
                    (if parser.has_jsx { 2 } else { 0 }) |
                    (if syntax.is_module { 4 } else { 0 }) |
                    (if syntax.has_global_augmentation { 8 } else { 0 }) |
                    (if parser.has_import_expression { 16 } else { 0 }) |
                    (if syntax.script_jsx_intrinsics { 32 } else { 0 }) |
                    (if parser.has_exponent { 64 } else { 0 }) |
                    (if syntax.global_jsx_intrinsics { 128 } else { 0 });
    image.push(flags);
    image.push((if syntax.script_jsx_attributes { 1 } else { 0 }) |
               (if syntax.global_jsx_attributes { 2 } else { 0 }) |
               (if parser.has_bare_variable { 4 } else { 0 }) |
               (if parser.has_decorator_syntax { 8 } else { 0 }) |
               (if parser.has_resource_syntax { 16 } else { 0 }) |
               (if syntax.script_jsx_element { 32 } else { 0 }) |
               (if syntax.global_jsx_element { 64 } else { 0 }));
    image.push(0);
    append_cache_word(image, source.len as u64);
    image.append(source);
    encode_parse_array(declarations, image);
    encode_parse_array(parser.expressions[..], image);
    encode_parse_array(parser.statements[..], image);
    encode_parse_array(parser.locals[..], image);
    encode_parse_array(parser.parameters[..], image);
    encode_parse_array(parser.type_members[..], image);
    encode_parse_array(parser.export_specifiers[..], image);
    encode_parse_array(parser.local_classes[..], image);
    encode_parse_array(parser.local_type_aliases[..], image);
    encode_parse_array(parser.directives[..], image);
    let checksum = hash(image[..]);
    append_cache_word(image, checksum);
    write_file_atomic(path, image);
}
