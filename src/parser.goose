import scanner;
import hash_table;

// A primitive union stores one bit per member. Zero represents an unknown result.
let TYPE_UNKNOWN: u8 = 0;
let TYPE_STRING: u8 = 1;
let TYPE_NUMBER: u8 = 2;
let TYPE_BOOLEAN: u8 = 4;
let TYPE_VOID: u8 = 8;
let TYPE_UNDEFINED: u8 = 16;
let TYPE_NULL: u8 = 32;
let TYPE_NEVER: u8 = 64;
let TYPE_BIGINT: u8 = 128;
let INDEX_SYMBOL_KEY: u8 = 4;
let TYPE_NULLISH: u8 = TYPE_UNDEFINED | TYPE_NULL;
let TYPE_ALL: u8 = TYPE_STRING | TYPE_NUMBER | TYPE_BOOLEAN | TYPE_VOID | TYPE_NULLISH | TYPE_BIGINT;

let PRECEDENCE_OR = 1;
let PRECEDENCE_AND = 2;
let PRECEDENCE_BITWISE_OR = 3;
let PRECEDENCE_BITWISE_XOR = 4;
let PRECEDENCE_BITWISE_AND = 5;
let PRECEDENCE_EQUALITY = 6;
let PRECEDENCE_RELATIONAL = 7;
let PRECEDENCE_SHIFT = 8;
let PRECEDENCE_ADDITIVE = 9;
let PRECEDENCE_MULTIPLICATIVE = 10;
let PRECEDENCE_EXPONENT = 11;
let PRECEDENCE_UNARY = 12;
let PRECEDENCE_CONSTRUCTOR_TARGET = 13;
let PRECEDENCE_FUNCTION_DECLARATION = 14;
let PRECEDENCE_DECORATOR = 15;
let ASSIGNMENT_EXPONENT: u8 = 1;
let ASSIGNMENT_BITWISE_AND: u8 = 2;
let ASSIGNMENT_BITWISE_OR: u8 = 3;
let ASSIGNMENT_SHIFT_LEFT: u8 = 4;
let ASSIGNMENT_SHIFT_RIGHT: u8 = 5;
let ASSIGNMENT_SHIFT_UNSIGNED: u8 = 6;

enum LogicalOperator { None, And, Or, Coalesce }
enum ResourceKind { None, Sync, Async }

struct Declaration {
    keyword: Token,
    name: Token,
    type_start: i64,
    type_end: i64,
    alias: bool,
    exported: bool,
    resource: ResourceKind = ResourceKind.None,
    export_list: bool,
    module_import: bool,
    named_import: bool = false,
    import_equals: bool = false,
    qualified_import: bool = false,
    export_assignment: bool = false,
    namespace_global_export: bool = false,
    reexport: bool = false,
    invalid_module_name: bool = false,
    star_export: bool = false,
    statement_start: i64 = 0,
    trailing_comment: i32 = -1,
    type_only_reference: bool = false,
    dependency: i64 = -1,
    export_start: i64 = 0,
    export_end: i64 = 0,
    export_trailing_comma: bool = false,
    import_attributes: i64 = -1,
    starts_statement: bool,
    ends_statement: bool,
    initializer: i64,
    bare_variable: bool = false,
    binding_pattern: i64 = -1,
    binding_leaf: bool = false,
    assignment_assertion: i64 = -1,
    executable_statement: bool = false,
    default_export: bool = false,
    anonymous: bool = false,
    function_declaration: bool = false,
    overload_signature: bool = false,
    generator: bool = false,
    class_declaration: bool = false,
    local_class: bool = false,
    class_member: bool = false,
    // A JavaScript class member declared by an assignment to 'this'.
    assigned_field: bool = false,
    previous_field: i32 = -1,
    decorators: i64 = -1,
    auto_accessor: bool = false,
    computed_key: i64 = -1,
    static_member: bool = false,
    static_block: bool = false,
    override_member: bool = false,
    abstract_start: i64 = -1,
    class_member_count: i64 = 0,
    class_body_start: i64 = -1,
    class_body_end: i64 = -1,
    class_index_start: i64 = -1,
    base_call_type_arguments: i64 = 0,
    implements_start: i64 = -1,
    accessor: u8 = 0,
    async_function: bool = false,
    ambient: bool = false,
    ambient_signature: bool = false,
    namespace_declaration: bool = false,
    namespace_dotted: bool = false,
    namespace_explicit_exports: bool = false,
    namespace_owner: i64 = -1,
    namespace_end: i64 = -1,
    global_augmentation: bool = false,
    global_augmentation_marker: bool = false,
    ambient_module: bool = false,
    ambient_module_body: bool = false,
    ambient_default: bool = false,
    ambient_default_type: u8 = TYPE_UNKNOWN,
    interface_type: bool = false,
    parameter_start: i64 = 0,
    parameter_end: i64 = 0,
    minimum_arguments: i64 = 0,
    generic_start: i64 = 0,
    generic_end: i64 = 0,
    generic_count: i64 = 0,
    rest_parameter: bool = false,
    body: i64 = -1,
    method_body: i64 = -1,
    local_start: i64 = 0,
    local_end: i64 = 0,
    enum_declaration: bool = false,
    const_enum: bool = false,
    // First enum expression or the merged interface's type syntax marker.
    member_start: i64 = -1,
}

struct Parameter {
    name: Token,
    type_start: i64,
    type_end: i64,
    optional: bool = false,
    default_value: i64 = -1,
    binding: i64 = -1,
    binding_start: i64 = 0,
    binding_end: i64 = 0,
    rest: bool = false,
    rest_start: i64 = -1,
    property: bool = false,
    property_start: i64 = -1,
    override_start: i64 = -1,
    decorators: i64 = -1,
}

// Keep parser node tags scalar so kind checks compile to byte comparisons.
type TypeSyntaxKind = u8;
struct TypeSyntaxKindValues {
    Name: TypeSyntaxKind = 0,
    Qualified: TypeSyntaxKind = 1,
    Group: TypeSyntaxKind = 2,
    Generic: TypeSyntaxKind = 3,
    TypeParameter: TypeSyntaxKind = 4,
    Tuple: TypeSyntaxKind = 5,
    TupleElement: TypeSyntaxKind = 6,
    Object: TypeSyntaxKind = 7,
    ObjectProperty: TypeSyntaxKind = 8,
    ComputedProperty: TypeSyntaxKind = 9,
    IndexSignature: TypeSyntaxKind = 10,
    Mapped: TypeSyntaxKind = 11,
    MappedKey: TypeSyntaxKind = 12,
    Function: TypeSyntaxKind = 13,
    SignatureParameter: TypeSyntaxKind = 14,
    Predicate: TypeSyntaxKind = 15,
    Query: TypeSyntaxKind = 16,
    QueryProperty: TypeSyntaxKind = 17,
    ImportType: TypeSyntaxKind = 18,
    ImportTypeQuery: TypeSyntaxKind = 19,
    ImportSpecifier: TypeSyntaxKind = 20,
    Template: TypeSyntaxKind = 21,
    Conditional: TypeSyntaxKind = 22,
    Infer: TypeSyntaxKind = 23,
    ArraySuffix: TypeSyntaxKind = 24,
    IndexSuffix: TypeSyntaxKind = 25,
    GenericFunction: TypeSyntaxKind = 26,
    AmbientNamespace: TypeSyntaxKind = 27,
    AmbientInterface: TypeSyntaxKind = 28,
    AmbientAlias: TypeSyntaxKind = 29,
    AmbientGlobal: TypeSyntaxKind = 30,
    AmbientVariable: TypeSyntaxKind = 31,
    AmbientFunction: TypeSyntaxKind = 32,
    AmbientImportEquals: TypeSyntaxKind = 33,
    AmbientClass: TypeSyntaxKind = 34,
    AmbientClassMember: TypeSyntaxKind = 35,
    AmbientExportList: TypeSyntaxKind = 36,
    AmbientExportAssignment: TypeSyntaxKind = 37,
    AmbientModuleImport: TypeSyntaxKind = 38,
    AmbientStarExport: TypeSyntaxKind = 39,
    AmbientQualifiedImport: TypeSyntaxKind = 40,
    AmbientNamedReexport: TypeSyntaxKind = 41,
    PairedSetter: TypeSyntaxKind = 42,
    MergedInterface: TypeSyntaxKind = 43,
    ImplicitAny: TypeSyntaxKind = 44,
    AmbientEnum: TypeSyntaxKind = 45,
    AmbientEnumMember: TypeSyntaxKind = 46,
    InvalidImport: TypeSyntaxKind = 47,
    WidenedLiteral: TypeSyntaxKind = 48,
    Intrinsic: TypeSyntaxKind = 49,
}
let TypeSyntaxKind = TypeSyntaxKindValues {};

struct TypeSyntax {
    kind: TypeSyntaxKind,
    token: Token,
    // Predicate markers use this slot for a function-type parameter's syntax index.
    base_end: i64 = 0,
    end: i64 = 0,
    // An omitted annotation stores the diagnostic required by noImplicitAny.
    arguments: i64 = 0,
    keyof: bool = false,
    unique_symbol: bool = false,
    invalid_unique: bool = false,
    optional: bool = false,
    initialized: bool = false,
    ambient_exported: bool = false,
    ambient_static: bool = false,
    rest: bool = false,
    intersection: bool = false,
    readonly_start: i64 = -1,
    readonly_property: bool = false,
    const_parameter: bool = false,
    covariant: bool = false,
    implicit_return: bool = false,
    // A paired accessor's argument_end points to its counterpart's value type.
    object_accessor: u8 = 0,
    static_index: bool = false,
    override_index: bool = false,
    abstract_constructor: bool = false,
    assertion_predicate: bool = false,
    index_signature_start: i64 = -1,
    membership_key: bool = false,
    invalid_index_parameter: bool = false,
    duplicate_index_keys: u8 = 0,
    jsdoc_suffix: u8 = 0,
    jsdoc_prefix: i32 = -1,
    jsdoc_bangs: i32 = 0,
    setter_binding_start: i32 = -1,
    string_index: i64 = -1,
    number_index: i64 = -1,
    argument_end: i64 = 0,
    conditional_start: i64 = -1,
}

struct ExportSpecifier {
    start: i64,
    local: Token,
    public_name: Token,
    type_only: bool,
    default_import: bool = false,
    namespace_specifier: bool = false,
}

type ExpressionKind = u8;
struct ExpressionKindValues {
    Leaf: ExpressionKind = 0,
    Group: ExpressionKind = 1,
    Unary: ExpressionKind = 2,
    Yield: ExpressionKind = 3,
    Update: ExpressionKind = 4,
    Binary: ExpressionKind = 5,
    Assignment: ExpressionKind = 6,
    Conditional: ExpressionKind = 7,
    Property: ExpressionKind = 8,
    Element: ExpressionKind = 9,
    Call: ExpressionKind = 10,
    Argument: ExpressionKind = 11,
    Arrow: ExpressionKind = 12,
    ArrowParameter: ExpressionKind = 13,
    Class: ExpressionKind = 14,
    ObjectMethod: ExpressionKind = 15,
    Template: ExpressionKind = 16,
    TaggedTemplate: ExpressionKind = 17,
    Jsx: ExpressionKind = 18,
    JsxPart: ExpressionKind = 19,
    JsxComment: ExpressionKind = 20,
    JsxAttribute: ExpressionKind = 21,
    Object: ExpressionKind = 22,
    ObjectMember: ExpressionKind = 23,
    Array: ExpressionKind = 24,
    ArrayElement: ExpressionKind = 25,
    BindingDefault: ExpressionKind = 26,
    ConstAssertion: ExpressionKind = 27,
    TypeAssertion: ExpressionKind = 28,
    Satisfies: ExpressionKind = 29,
    NonNullAssertion: ExpressionKind = 30,
    Instantiation: ExpressionKind = 31,
    EnumMember: ExpressionKind = 32,
    NewTarget: ExpressionKind = 33,
    JsxSpreadChild: ExpressionKind = 34,
}
let ExpressionKind = ExpressionKindValues {};

struct Expression {
    kind: ExpressionKind,
    token: Token,
    left: i64 = -1,
    right: i64 = -1,
    alternate: i64 = -1,
    optional: bool = false,
    body: i64 = -1,
    default_value: i64 = -1,
    binding: i64 = -1,
    type_start: i64 = 0,
    type_end: i64 = 0,
    type_arguments: i64 = 0,
    generic_start: i64 = 0,
    generic_end: i64 = 0,
    construct: bool = false,
    bare_constructor: bool = false,
    async_function: bool = false,
    top_level_await: bool = false,
    hoisted_function: bool = false,
    generator: bool = false,
    generator_method: bool = false,
    type_accessor: bool = false,
    delegated_yield: bool = false,
    // Yield and new.target each carry the scope check for their own kind.
    invalid_scope: bool = false,
    rest: bool = false,
    parameter_start: i64 = -1,
    spread_arguments: bool = false,
    trailing_comma_offset: i64 = -1,
    object_spread: bool = false,
    prefix_update: bool = false,
    multiline: bool = false,
    trailing_comma: bool = false,
    leading_space: bool = false,
    trailing_space: bool = false,
    indirect_call: bool = false,
}

struct LocalDeclaration {
    name: Token,
    type_start: i64,
    type_end: i64,
    initializer: i64 = -1,
    assignment_assertion: i64 = -1,
    initialization_end: i64 = 0,
    mutable: bool = true,
    function_scoped: bool = false,
    bare_variable: bool = false,
    iteration_source: i64 = -1,
    await_iteration: bool = false,
    property_iteration: bool = false,
    catch_parameter: bool = false,
    parameter_binding: bool = false,
    class_binding: bool = false,
    function_binding: bool = false,
    enum_binding: i32 = -1,
    namespace_block: i32 = -1,
    binding_pattern: i64 = -1,
    binding_source: i64 = -1,
    binding_root: i64 = -1,
    binding_owner: i64 = -1,
}

type StatementKind = u8;
struct StatementKindValues {
    Block: StatementKind = 0,
    If: StatementKind = 1,
    Switch: StatementKind = 2,
    Case: StatementKind = 3,
    Try: StatementKind = 4,
    While: StatementKind = 5,
    DoWhile: StatementKind = 6,
    For: StatementKind = 7,
    ForOf: StatementKind = 8,
    Return: StatementKind = 9,
    Throw: StatementKind = 10,
    Break: StatementKind = 11,
    Continue: StatementKind = 12,
    Empty: StatementKind = 13,
    Expression: StatementKind = 14,
    Local: StatementKind = 15,
    Assignment: StatementKind = 16,
    Class: StatementKind = 17,
    Function: StatementKind = 18,
    TypeAlias: StatementKind = 19,
    Labeled: StatementKind = 20,
    ForIn: StatementKind = 21,
    Enum: StatementKind = 22,
    Debugger: StatementKind = 23,
    With: StatementKind = 24,
}
let StatementKind = StatementKindValues {};

enum IterationAwait { None, Function, TopLevel, Invalid, StaticBlock }

struct LocalTypeAlias {
    name: Token,
    type_start: i64,
    type_end: i64,
    generic_start: i64 = 0,
    scope_start: i64 = -1,
    scope_end: i64 = -1,
}

struct Statement {
    kind: StatementKind,
    has_function_variables: bool = false,
    ambient_function: bool = false,
    misplaced_modifier: bool = false,
    namespace_export: bool = false,
    namespace_binding: i32 = -1,
    resource: ResourceKind = ResourceKind.None,
    token: Token,
    jump_label: i64 = -1,
    expression: i64 = -1,
    child: i64 = -1,
    alternate: i64 = -1,
    next: i64 = -1,
    multiline: bool = false,
    for_initializer: i64 = -1,
    for_update: i64 = -1,
    assignment_operator: u8 = '=',
    assignment_operator_start: i64 = -1,
    prefix_update: bool = false,
    loop_statement_start: i64 = 0,
    loop_expression_start: i64 = 0,
    loop_expression_end: i64 = 0,
    iteration_pattern: i64 = -1,
    iteration_target: i64 = -1,
    iteration_await: IterationAwait = IterationAwait.None,
    catch_binding: i64 = -1,
    finally_body: i64 = -1,
    scope_end: i64 = -1,
}

struct GrammarIssue {
    start: i64,
    code: i64,
    strict_null_only: bool = false,
    first_name: i64 = -1,
    previous_property: i64 = -1,
    property: i64 = -1,
    checked_expression: i64 = -1,
}
struct ParseIssue {
    start: i64,
    message: const u8[:],
    grammar_code: i64 = 0,
    octal: const u8[:] = "",
    constructor_target: const u8[:] = "",
    suggested_keyword: const u8[:] = "",
    keyword_suffix: const u8[:] = "",
    jsx_name: const u8[:] = "",
    jsx_unclosed: bool = false,
    escape: i64 = -1,
    reserved_end: i64 = -1,
    // The syntax named by a "can only be used in TypeScript files" error.
    typescript_syntax: const u8[:] = "",
}

// An error inside a JSDoc comment. The checker reports it with the file's
// other semantic errors. The named source text goes between message and suffix.
struct JsdocIssue {
    start: i64,
    message: const u8[:],
    name: Span = Span { start: 0, end: 0 },
    suffix: const u8[:] = "",
    // The missing leading parameter of a qualified name.
    parent: Span = Span { start: 0, end: 0 },
}

root struct Parser {
    typescript: bool = false,
    // JavaScript files reject type syntax outside their JSDoc comments.
    javascript: bool = false,
    jsdoc_comment: bool = false,
    javascript_issues: ParseIssue[>..] = [],
    jsdoc_issues: JsdocIssue[>..] = [],
    recovered: ParseIssue[>..] = [],
    module_await_issues: ParseIssue[>..] = [],
    // Expression ranges of module statements where 'await' could also be a name.
    reparsed_awaits: Span[>..] = [],
    await_statement: i64 = 0,
    ambiguous_await: bool = false,
    grammar: GrammarIssue[>..] = [],
    error_start: i64 = -1,
    error_message: const u8[:] = "",
    current: Token,
    previous_end: i64 = 0,
    previous_minus: bool = false,
    previous_equals: bool = false,
    list_keyword: Token,
    continuing_list: bool = false,
    list_exported: bool = false,
    list_ambient: bool = false,
    list_resource: ResourceKind = ResourceKind.None,
    declaration_file: bool = false,
    global_augmentation: bool = false,
    namespace_body: bool = false,
    file_statement: bool = false,
    with_body: bool = false,
    // Set for the next expression when a following ':' ends the true branch of a conditional.
    colon_ends_expression: bool = false,
    array_literal: bool = false,
    ambient_namespace: bool = false,
    consumed_line_breaks: i64 = 0,
    has_flow: bool = false,
    has_import_meta: bool = false,
    has_exponent: bool = false,
    await_allowed: bool = false,
    in_parameter_initializer: bool = false,
    top_level_await: bool = false,
    yield_allowed: bool = false,
    new_target_allowed: bool = false,
    function_variable_scope: bool = false,
    has_function_variables: bool = false,
    class_static_block: bool = false,
    has_bare_variable: bool = false,
    jsx_allowed: bool = false,
    has_jsx: bool = false,
    has_decorator_syntax: bool = false,
    has_resource_syntax: bool = false,
    has_import_expression: bool = false,
    track_directives: bool = false,
    directives: CommentDirective[>..] = [],
    expressions: Expression[>..] = [],
    statements: Statement[>..] = [],
    locals: LocalDeclaration[>..] = [],
    parameters: Parameter[>..] = [],
    type_members: TypeSyntax[>..] = [],
    export_specifiers: ExportSpecifier[>..] = [],
    class_members: Declaration[>..] = [],
    binding_declarations: Declaration[>..] = [],
    local_classes: Declaration[>..] = [],
    local_type_aliases: LocalTypeAlias[>..] = [],
}

fn conflict_marker(source: const u8[:], at: i64) -> bool {
    if at + 7 > source.len || (at > 0 && source[at - 1] != 10 && source[at - 1] != 13) { return false; }
    let c = source[at];
    if c != '<' && c != '>' && c != '=' && c != '|' { return false; }
    if c != '=' && (at + 7 == source.len || source[at + 7] != ' ') { return false; }
    for i in 1..7 { if source[at + i] != c { return false; } }
    return true;
}

// Keep the first side of a conflict for parser recovery. The ancestor and
// incoming sections may have different brace nesting or invalid syntax.
fn recover_conflict(parser: Parser&, source: const u8[:]) {
    var at = parser.current.start;
    while conflict_marker(source, at) {
        parser.recovered.push(ParseIssue { start: at, message: "TS1185: Merge conflict marker encountered." });
        let skip = source[at] == '|' || source[at] == '=';
        at += 7;
        loop {
            while at < source.len && source[at] != 10 && source[at] != 13 { at += 1; }
            if !skip || at == source.len { break; }
            at += 1;
            if conflict_marker(source, at) { break; }
        }
        parser.current = scan(source, at);
        parser.current.line_break = true;
        at = parser.current.start;
    }
}

inline fn scan_next(parser: Parser&, source: const u8[:], start: i64) {
    parser.current = scan(source, start);
    if parser.track_directives && start < parser.current.start {
        collect_comment_directives(source, start, parser.current.start, parser.directives);
    }
    if parser.current.line_break { recover_conflict(parser, source); }
}

fn recover_syntax(parser: Parser&, message: const u8[:]) {
    // The enclosing production may resume at the same offending token.
    // Keep the first parse error there, as TypeScript does.
    if parser.recovered.len > 0 && parser.recovered[parser.recovered.len - 1].start == parser.current.start { return; }
    parser.recovered.push(ParseIssue { start: parser.current.start, message: message });
}

fn typescript_only(parser: Parser&, start: i64, message: const u8[:], syntax: const u8[:] = "") {
    if parser.javascript {
        parser.javascript_issues.push(ParseIssue { start: start, message: message, typescript_syntax: syntax });
    }
}

fn typescript_only_annotation(parser: Parser&) {
    typescript_only(parser, parser.current.start, "TS8010: Type annotations can only be used in TypeScript files.");
}

fn typescript_only_parameters(parser: Parser&, source: const u8[:]) {
    typescript_only(parser, scan(source, parser.current.end).start,
                    "TS8004: Type parameter declarations can only be used in TypeScript files.");
}

fn typescript_only_question(parser: Parser&, start: i64) {
    typescript_only(parser, start, "TS8009: The '", "?");
}

// Check the modifiers before a class, function, variable or class member.
fn typescript_only_modifiers(parser: Parser&, source: const u8[:], start: i64, end: i64) {
    if !parser.javascript { return; }
    let modifiers: const u8[:][8] = ["public", "private", "protected", "readonly", "declare", "abstract", "override", "const"];
    var token = scan(source, start);
    while token.start < end && token.kind != TokenKind.End {
        for modifier in modifiers {
            if spells(source, token, modifier) { typescript_only(parser, token.start, "TS8009: The '", modifier); }
        }
        token = scan(source, token.end);
    }
}

// A TypeScript declaration is an error at its name, wherever it appears.
fn typescript_only_declaration(parser: Parser&, name: Token, kind: const u8[:]) {
    if kind == "type" {
        typescript_only(parser, name.start, "TS8008: Type aliases can only be used in TypeScript files.");
    } else { typescript_only(parser, name.start, "TS8006: '", kind); }
}

fn insert_javascript_issues(parser: Parser&) {
    for issue in parser.javascript_issues {
        var insertion = parser.recovered.len;
        while insertion > 0 && parser.recovered[insertion - 1].start > issue.start { insertion -= 1; }
        parser.recovered.push(issue);
        insert_last_parse_issue(parser, insertion);
    }
}

fn syntax_error(parser: Parser&, start: i64, message: const u8[:]) -> i64 {
    parser.error_start = start;
    parser.error_message = message;
    return -1;
}

fn missing_identifier(parser: Parser&, token: Token, previous_end: i64) -> i64 {
    let offset = if token.kind == TokenKind.End { previous_end } else { token.start };
    return syntax_error(parser, offset, "TS1003: Identifier expected.");
}

fn check_literal_escapes(parser: Parser&, source: const u8[:], start: i64, end: i64) {
    var at = start;
    while at + 1 < end {
        if source[at] != '\\' { at += 1; continue; }
        let kind = source[at + 1];
        at += 2;
        if decimal_digit(kind) {
            if kind == '0' && (at == end || !decimal_digit(source[at])) { continue; }
            let offset = at - 2;
            if kind >= '8' {
                parser.recovered.push(ParseIssue { start: offset, message: if kind == '8' {
                    "TS1488: Escape sequence '\\8' is not allowed."
                } else { "TS1488: Escape sequence '\\9' is not allowed." } });
                continue;
            }
            var value = (kind - '0') as i64;
            while at < end && at - offset < 4 && value < 32 && source[at] >= '0' && source[at] <= '7' {
                value = value * 8 + (source[at] - '0') as i64;
                at += 1;
            }
            parser.recovered.push(ParseIssue { start: offset, escape: value,
                message: "TS1487: Octal escape sequences are not allowed. Use the syntax '\\x" });
            continue;
        }
        if kind != 'u' && kind != 'x' { continue; }
        let braced = kind == 'u' && at < end && source[at] == '{';
        if braced { at += 1; }
        let first = at;
        let count = if kind == 'u' { 4 } else { 2 };
        var value = 0;
        while at < end && (braced || at - first < count) {
            let digit = escape_hex_value(source[at]);
            if digit < 0 { break; }
            if value <= 0x10ffff { value = value * 16 + digit; }
            at += 1;
        }
        if at == first || (!braced && at - first != count) {
            parser.recovered.push(ParseIssue { start: at, message: "TS1125: Hexadecimal digit expected." });
        } else if braced {
            if value > 0x10ffff {
                parser.recovered.push(ParseIssue { start: first,
                    message: "TS1198: An extended Unicode escape value must be between 0x0 and 0x10FFFF inclusive." });
            }
            if at == end || source[at] != '}' {
                parser.recovered.push(ParseIssue { start: at, message: "TS1199: Unterminated Unicode escape sequence." });
            } else { at += 1; }
        }
    }
    // Paired backslashes were consumed above. Only a dangling escape at
    // the end of the source takes precedence over an unterminated string.
    if end == source.len && at < end && source[at] == '\\' {
        parser.recovered.push(ParseIssue { start: end, message: "TS1126: Unexpected end of text." });
    }
}

fn check_leading_zero(parser: Parser&, source: const u8[:], number: Token) {
    let start = number.start;
    if source[start + 1] == '_' {
        parser.recovered.push(ParseIssue { start: start + 1, message: "TS6188: Numeric separators are not allowed here." });
        return;
    }
    if !decimal_digit(source[start + 1]) { return; }
    var end = start + 1;
    while end < number.end && source[end] >= '0' && source[end] <= '7' { end += 1; }
    if end < number.end && decimal_digit(source[end]) {
        parser.recovered.push(ParseIssue { start: start, message: "TS1489: Decimals with leading zeros are not allowed." });
        while end < number.end && decimal_digit(source[end]) { end += 1; }
        if end < number.end && source[end] == '_' {
            parser.recovered.push(ParseIssue { start: end,
                message: if parser.previous_equals { "TS1005: ',' expected." } else { "TS1005: ';' expected." } });
        }
        return;
    }
    var first = start + 1;
    while first + 1 < end && source[first] == '0' { first += 1; }
    // The scanner includes a preceding minus in the suggested octal spelling.
    parser.recovered.push(ParseIssue {
        start: if parser.previous_minus { start - 1 } else { start },
        message: if parser.previous_minus { "TS1121: Octal literals are not allowed. Use the syntax '-0o" }
                 else { "TS1121: Octal literals are not allowed. Use the syntax '0o" },
        octal: source[first..end],
    });
    // Legacy octal stops at the last digit, before a fraction or exponent.
    if end < number.end {
        parser.recovered.push(ParseIssue { start: end,
            message: if parser.previous_equals { "TS1005: ',' expected." } else { "TS1005: ';' expected." } });
    }
}

// A malformed digit sequence can continue past a separator. Keep the
// scanner's normal token boundaries for lookahead and recover on consumption.
fn recover_digits(parser: Parser&, source: const u8[:], start: i64, radix: i64, has_digit: bool) -> i64, bool {
    var at = start;
    var seen = has_digit;
    while at < source.len {
        if radix_digit(source[at]) < radix {
            seen = true;
        } else if source[at] == '_' {
            if seen && at > start && source[at - 1] == '_' {
                parser.recovered.push(ParseIssue { start: at, message: "TS6189: Multiple consecutive numeric separators are not permitted." });
            } else if !seen || (byte_at(source, at + 1) != '_' && radix_digit(byte_at(source, at + 1)) >= radix) {
                parser.recovered.push(ParseIssue { start: at, message: "TS6188: Numeric separators are not allowed here." });
            }
        } else { break; }
        at += 1;
    }
    return at, seen;
}

fn recover_numeric_identifier(parser: Parser&, source: const u8[:], next: Token) -> i64 {
    parser.recovered.push(ParseIssue { start: next.start,
        message: "TS1351: An identifier or keyword cannot immediately follow a numeric literal." });
    if spells(source, next, "in") || spells(source, next, "instanceof") || spells(source, next, "as") ||
       spells(source, next, "satisfies") { return next.start; }
    let tail = scan(source, next.end);
    if parser.previous_equals && !tail.line_break &&
       (spells(source, tail, "(") || spells(source, tail, "[") || spells(source, tail, ".")) {
        parser.recovered.push(ParseIssue { start: tail.start, message: "TS1005: ',' expected." });
        if spells(source, tail, "(") {
            let argument = scan(source, tail.end);
            if spells(source, argument, ")") {
                parser.recovered.push(ParseIssue { start: argument.start, message: "TS1109: Expression expected." });
            }
        }
    }
    if spells(source, tail, "[") {
        let element = scan(source, tail.end);
        if spells(source, element, "]") {
            if !parser.previous_equals {
                parser.recovered.push(ParseIssue { start: element.start, message: "TS1011: An element access expression should take an argument." });
            }
            return element.end;
        }
        if parser.previous_equals && (element.kind == TokenKind.Number || element.kind == TokenKind.String ||
           reserved_binding_name(source, element)) {
            parser.recovered.push(ParseIssue { start: element.start, message: "TS1181: Array element destructuring pattern expected." });
            let close = scan(source, element.end);
            if spells(source, close, "]") {
                parser.recovered.push(ParseIssue { start: close.start, message: "TS1005: ';' expected." });
            }
        }
    }
    return next.end;
}

fn recover_numeric_tail(parser: Parser&, source: const u8[:], number: Token) -> i64 {
    let start = number.start;
    let radix = numeric_radix(source, start);
    let legacy = source[start] == '0' && decimal_digit(byte_at(source, start + 1));
    var at = number.end;
    let initial = parser.recovered.len;
    if number.kind != TokenKind.BigInt && !legacy {
        let integer = if radix == 10 { decimal_digits_end(source, start) } else { at };
        var fractional = integer < at && source[integer] == '.';
        var exponential = false;
        if radix == 10 {
            for i in integer..at {
                if source[i] == 'e' || source[i] == 'E' { exponential = true; break; }
            }
        }
        if byte_at(source, at) == '_' {
            if source[start] == '0' && at == start + 1 && byte_at(source, at + 1) == '_' {
                parser.recovered.push(ParseIssue { start: at, message: "TS6188: Numeric separators are not allowed here." });
            }
            let end, _ = recover_digits(parser, source, at, radix, source[at - 1] != '.');
            at = end;
        }
        if radix == 10 && !fractional && !exponential && byte_at(source, at) == '.' {
            fractional = true;
            let end, _ = recover_digits(parser, source, at + 1, 10, false);
            at = end;
        }
        if radix == 10 && !exponential && (byte_at(source, at) == 'e' || byte_at(source, at) == 'E') {
            exponential = true;
            at += 1;
            if byte_at(source, at) == '+' || byte_at(source, at) == '-' { at += 1; }
            let end, seen = recover_digits(parser, source, at, 10, false);
            at = end;
            if !seen { parser.recovered.push(ParseIssue { start: at, message: "TS1124: Digit expected." }); }
        }
        if byte_at(source, at) == 'n' {
            if fractional || exponential {
                if identifier_tail_end(source, at + 1) == at + 1 {
                    // This diagnostic belongs before any errors within the literal.
                    parser.recovered.push(ParseIssue { start: start, message: if exponential {
                        "TS1352: A bigint literal cannot use exponential notation."
                    } else { "TS1353: A bigint literal must be an integer." } });
                    var i = parser.recovered.len - 1;
                    while i > initial {
                        let previous = parser.recovered[i - 1];
                        parser.recovered[i - 1] = parser.recovered[i];
                        parser.recovered[i] = previous;
                        i -= 1;
                    }
                    return at + 1;
                }
            } else { at += 1; }
        }
    }
    let suffix = byte_at(source, at);
    if decimal_digit(suffix) || identifier_start(suffix) || (suffix >= 128 && unicode_identifier_width(source, at, false) > 0) {
        let next = scan(source, at);
        if parser.recovered.len > initial && parser.recovered[parser.recovered.len - 1].start == at { return next.end; }
        if decimal_digit(suffix) || radix != 10 || legacy {
            parser.recovered.push(ParseIssue { start: at, message: if parser.previous_equals {
                "TS1005: ',' expected."
            } else { "TS1005: ';' expected." } });
        } else { return recover_numeric_identifier(parser, source, next); }
        return next.end;
    }
    return at;
}

inline fn advance(parser: Parser&, source: const u8[:]) -> Token {
    let previous = parser.current;
    parser.previous_end = previous.end;
    var following = previous.end;
    if previous.kind == TokenKind.Identifier && previous.end == previous.start + 1 && source[previous.start] == '#' {
        // The scanner error takes precedence over a missing separator here.
        let last = parser.recovered.len - 1;
        if last >= 0 && parser.recovered[last].start == previous.start &&
           parser.recovered[last].message == "TS1005: ';' expected." { parser.recovered.pop(); }
        recover_syntax(parser, "TS1127: Invalid character.");
    } else if previous.kind == TokenKind.String && previous.end > previous.start + 1 &&
       source[previous.end - 1] == source[previous.start] {
        check_literal_escapes(parser, source, previous.start + 1, previous.end - 1);
    } else if previous.kind == TokenKind.Number || previous.kind == TokenKind.BigInt {
        if previous.kind == TokenKind.Number && previous.end > previous.start + 1 && source[previous.start] == '0' {
            check_leading_zero(parser, source, previous);
        }
        let tail = byte_at(source, previous.end);
        if identifier_start(tail) || decimal_digit(tail) || tail >= 128 {
            following = recover_numeric_tail(parser, source, previous);
        }
    }
    parser.previous_minus = spells(source, previous, "-");
    parser.previous_equals = spells(source, previous, "=");
    if previous.line_break { parser.consumed_line_breaks += 1; }
    if spells(source, previous, "`") {
        parser.current = scan(source, previous.end);
    } else {
        scan_next(parser, source, following);
    }
    return previous;
}

inline fn spells(source: const u8[:], token: const Token&, expected: const u8[:]) -> bool {
    let start = token.start;
    let end = token.end;
    if end - start != expected.len {
        return token.escaped && end - start > expected.len && escaped_spelling(source[start..end], expected);
    }
    if expected.len == 1 { return source[start] == expected[0]; }
    return source[start..end] == expected;
}

fn scan_spells(source: const u8[:], offset: i64, expected: const u8[:]) -> bool {
    let token = scan(source, offset);
    return spells(source, token, expected);
}

fn primitive_type(source: const u8[:], token: const Token&) -> u8 {
    if token.start >= token.end { return TYPE_UNKNOWN; }
    match source[token.start] {
        'n' => {
            if spells(source, token, "number") { return TYPE_NUMBER; }
            if spells(source, token, "null") { return TYPE_NULL; }
            if spells(source, token, "never") { return TYPE_NEVER; }
        },
        's' => { if spells(source, token, "string") { return TYPE_STRING; } },
        'b' => {
            if spells(source, token, "boolean") { return TYPE_BOOLEAN; }
            if spells(source, token, "bigint") { return TYPE_BIGINT; }
        },
        'v' => { if spells(source, token, "void") { return TYPE_VOID; } },
        'u' => { if spells(source, token, "undefined") { return TYPE_UNDEFINED; } },
        _ => {},
    }
    return TYPE_UNKNOWN;
}

fn literal_type(source: const u8[:], token: const Token&) -> u8 {
    if spells(source, token, "null") { return TYPE_NULL; }
    if token.kind == TokenKind.Number { return TYPE_NUMBER; }
    if token.kind == TokenKind.BigInt { return TYPE_BIGINT; }
    if token.kind == TokenKind.String { return TYPE_STRING; }
    if spells(source, token, "true") || spells(source, token, "false") {
        return TYPE_BOOLEAN;
    }
    return TYPE_UNKNOWN;
}

fn annotation_member_type(source: const u8[:], token: const Token&) -> u8 {
    let primitive = primitive_type(source, token);
    if primitive != TYPE_UNKNOWN { return primitive; }
    return literal_type(source, token);
}

fn logical_operator(source: const u8[:], token: const Token&) -> LogicalOperator {
    if token.kind != TokenKind.Punctuation || token.end - token.start != 2 {
        return LogicalOperator.None;
    }
    let first = source[token.start];
    if source[token.start + 1] == first {
        if first == '&' { return LogicalOperator.And; }
        if first == '|' { return LogicalOperator.Or; }
        if first == '?' { return LogicalOperator.Coalesce; }
    }
    return LogicalOperator.None;
}

fn binary_precedence(source: const u8[:], token: const Token&) -> i64 {
    if token.kind == TokenKind.Identifier &&
       (spells(source, token, "in") || spells(source, token, "instanceof")) { return PRECEDENCE_RELATIONAL; }
    if token.kind != TokenKind.Punctuation { return 0; }
    let first = source[token.start];
    let width = token.end - token.start;
    if width == 2 && source[token.start + 1] == first {
        if first == '*' { return PRECEDENCE_EXPONENT; }
        if first == '|' || first == '?' { return PRECEDENCE_OR; }
        if first == '&' { return PRECEDENCE_AND; }
    }
    if (first == '=' || first == '!') && width >= 2 && source[token.start + 1] == '=' {
        return PRECEDENCE_EQUALITY;
    }
    if first == '<' || first == '>' {
        if width == 1 || (width == 2 && source[token.start + 1] == '=') { return PRECEDENCE_RELATIONAL; }
        return if source[token.end - 1] == '=' { 0 } else { PRECEDENCE_SHIFT };
    }
    if width != 1 { return 0; }
    if first == '|' { return PRECEDENCE_BITWISE_OR; }
    if first == '^' { return PRECEDENCE_BITWISE_XOR; }
    if first == '&' { return PRECEDENCE_BITWISE_AND; }
    if first == '+' || first == '-' { return PRECEDENCE_ADDITIVE; }
    if first == '*' || first == '/' || first == '%' { return PRECEDENCE_MULTIPLICATIVE; }
    return 0;
}

// Merge shifts only in expressions, where adjacent angle brackets are operators.
fn expression_operator(source: const u8[:], token: Token) -> Token {
    if token.kind != TokenKind.Punctuation || token.end - token.start != 1 { return token; }
    let byte = source[token.start];
    if byte != '<' && byte != '>' { return token; }
    if byte_at(source, token.end) != byte { return token; }
    var end = token.end + 1;
    if byte == '>' && byte_at(source, end) == '>' { end += 1; }
    if byte_at(source, end) == '=' { end += 1; }
    return Token { kind: token.kind, start: token.start, end: end, line_break: token.line_break };
}

// A comma or constraint after the first name requires type-parameter
// recovery before the enclosing variable list can resume.
fn simple_shift_operand(source: const u8[:], offset: i64) -> bool {
    let operand = scan(source, offset);
    if operand.kind != TokenKind.Identifier { return operand.kind == TokenKind.Number; }
    let next = scan(source, operand.end);
    return !spells(source, next, ",") && !spells(source, next, "extends");
}

fn unary_operator(source: const u8[:], token: const Token&) -> bool {
    if spells(source, token, "typeof") || spells(source, token, "void") ||
       spells(source, token, "delete") { return true; }
    if token.kind != TokenKind.Punctuation || token.end - token.start != 1 { return false; }
    let byte = source[token.start];
    return byte == '+' || byte == '-' || byte == '!' || byte == '~';
}

// Outside an async context, a call or index may refer to an identifier
// named await. Recover an await expression only for an adjacent operand.
fn unambiguous_await_operand(source: const u8[:], token: Token, allow_in: bool) -> bool {
    if token.line_break { return false; }
    if token.kind == TokenKind.Identifier {
        return allow_in || (!spells(source, token, "in") && !spells(source, token, "of"));
    }
    return token.kind == TokenKind.Number || token.kind == TokenKind.String || token.kind == TokenKind.BigInt;
}

fn await_operand_follows(source: const u8[:], token: Token) -> bool {
    if token.kind == TokenKind.Identifier || token.kind == TokenKind.Number ||
       token.kind == TokenKind.BigInt || token.kind == TokenKind.String { return true; }
    return spells(source, token, "(") || spells(source, token, "[") || spells(source, token, "{") ||
           spells(source, token, "`") || spells(source, token, "/") || spells(source, token, "/=") ||
           unary_operator(source, token) || update_operator(source, token);
}

fn add_expression(parser: Parser&, expression: Expression) -> i64 {
    let index = parser.expressions.len;
    parser.expressions.push(expression);
    return index;
}

fn store_local_class(parser: Parser&, declaration: Declaration, start: i64) -> i64 {
    let index = parser.local_classes.len;
    parser.local_classes.push(declaration);
    parser.local_classes.append(parser.class_members[start..]);
    while parser.class_members.len > start { parser.class_members.pop(); }
    return index;
}

fn parenthesis_stops() -> ByteSet {
    var stops: bool[256] = [true; 256];
    for byte in 32..127 { stops[byte] = false; }
    for byte in 9..14 { stops[byte] = false; }
    for byte in "()/'\"\\" { stops[byte] = true; }
    return byte_set(stops);
}

let PARENTHESIS_STOPS = parenthesis_stops();

fn token_after_parentheses(source: const u8[:], first: Token) -> Token {
    var token = first;
    var depth = 1;
    var lexical_end = first.end;
    while token.kind != TokenKind.End && token.kind != TokenKind.Invalid {
        if spells(source, token, "(") { depth += 1; }
        if spells(source, token, ")") {
            depth -= 1;
            if depth == 0 { return scan(source, token.end); }
        }
        let start = token.end;
        if start >= lexical_end {
            let distance = find_any(source[start..], PARENTHESIS_STOPS);
            lexical_end = if distance < 0 { source.len } else { start + distance };
            if lexical_end < source.len && (source[lexical_end] == '(' || source[lexical_end] == ')') {
                // Plain ASCII tokens cannot contain a parenthesis. Only its position matters until the group closes.
                token = Token { kind: TokenKind.Punctuation, start: lexical_end, end: lexical_end + 1, line_break: false };
                continue;
            }
        }
        // Scan through quotes, comments, Unicode and invalid bytes from a token boundary.
        token = scan(source, start);
    }
    return token;
}

struct ParameterListGrammar {
    optional: bool = false,
    failed: bool = false,
}

fn check_rest_default(parser: Parser&, source: const u8[:], start: i64, token: Token) {
    let nullish = spells(source, token, "null") || spells(source, token, "undefined");
    if nullish || literal_type(source, token) != TYPE_UNKNOWN || spells(source, token, "{") {
        parser.grammar.push(GrammarIssue { start: start, code: 2370, strict_null_only: nullish });
    }
}

fn check_rest_parameter(parser: Parser&, source: const u8[:], start: i64, question: i64, first: i64, last: i64,
                        default_value: i64 = -1, expression_parameter: bool = false) {
    let another = spells(source, parser.current, ",") && !scan_spells(source, parser.current.end, ")");
    if question >= 0 && !another { parser.grammar.push(GrammarIssue { start: question, code: 1047 }); }
    if first >= last {
        if default_value >= 0 {
            let value .= parser.expressions[ungroup(parser.expressions, default_value)];
            if value.kind == ExpressionKind.Leaf || value.kind == ExpressionKind.Object {
                check_rest_default(parser, source, start, value.token);
            }
        } else if expression_parameter && question >= 0 {
            parser.grammar.push(GrammarIssue { start: start, code: 2370, strict_null_only: true });
        }
        return;
    }
    let head .= parser.type_members[first];
    if head.kind == TypeSyntaxKind.ImplicitAny || (first + 1 == last && spells(source, head.token, "any")) { return; }
    let invalid = first + 1 == last && head.kind == TypeSyntaxKind.Name &&
                  ((annotation_member_type(source, head.token) & ~TYPE_NEVER) != 0 ||
                   spells(source, head.token, "unknown") || spells(source, head.token, "object"));
    // With strict null checks an optional rest annotation also includes undefined.
    if invalid || question >= 0 {
        parser.grammar.push(GrammarIssue { start: start, code: 2370, strict_null_only: !invalid });
    }
}

fn check_parameter_order(parser: Parser&, list: ParameterListGrammar&, name: Token, rest: bool,
                         optional: bool, initialized: bool) {
    if list.failed { return; }
    if rest && optional { return; }
    if initialized && (rest || optional) {
        parser.grammar.push(GrammarIssue { start: name.start, code: if rest { 1048 } else { 1015 } });
        list.failed = true;
    } else if optional {
        list.optional = true;
    } else if list.optional && !rest && !initialized {
        parser.grammar.push(GrammarIssue { start: name.start, code: 1016 });
        list.failed = true;
    }
}

fn modifier_order_issue(source: const u8[:], first: i64, token: Token) -> GrammarIssue {
    let name = source[token.start..token.end];
    let access = name == "public" || name == "protected" || name == "private";
    var offset = first;
    while offset < token.start {
        let previous = scan(source, offset);
        if previous.start >= token.start || previous.end <= offset { break; }
        let prior = source[previous.start..previous.end];
        offset = previous.end;
        var code = 0;
        if access && (prior == "public" || prior == "protected" || prior == "private") { code = 1028; }
        else if prior == name && name != "static" { code = 1030; }
        else if prior == "override" && name == "declare" { code = 1040; }
        else if (prior == "declare" && name == "override") ||
                (prior == "accessor" && (name == "readonly" || name == "declare")) ||
                ((prior == "readonly" || prior == "declare") && name == "accessor") { code = 1243; }
        else if (access && (prior == "static" || (prior == "abstract" && name != "private"))) ||
                ((access || name == "static" || name == "abstract") && prior == "override") ||
                (name == "abstract" && prior == "accessor") ||
                ((access || name == "static" || name == "override") &&
                 (prior == "readonly" || prior == "async" || prior == "accessor")) { code = 1029; }
        if code != 0 { return GrammarIssue { start: token.start, code: code, first_name: previous.start }; }
    }
    return GrammarIssue { start: -1, code: 0 };
}

fn parameter_modifier(source: const u8[:], token: Token) -> bool {
    return spells(source, token, "public") || spells(source, token, "private") ||
           spells(source, token, "protected") || spells(source, token, "readonly") ||
           spells(source, token, "override");
}

fn invalid_parameter_modifier(parser: Parser&, source: const u8[:], name: Token) -> bool {
    if spells(source, name, "const") && parser.current.kind == TokenKind.Identifier {
        parser.recovered.push(ParseIssue { start: name.start,
            message: "TS1359: Identifier expected. 'const' is a reserved word that cannot be used here." });
        recover_syntax(parser, "TS1005: ',' expected.");
        return true;
    }
    let code = if spells(source, name, "abstract") { 1242 }
               else if spells(source, name, "accessor") { 1275 }
               else if spells(source, name, "static") || spells(source, name, "declare") ||
                       spells(source, name, "export") || spells(source, name, "async") { 1090 }
               else { return false; };
    parser.grammar.push(GrammarIssue { start: name.start, code: code });
    return true;
}

fn non_constructor_parameter(parser: Parser&, source: const u8[:], first: Token) -> Token {
    var name = first;
    while parser.current.kind == TokenKind.Identifier &&
          (parameter_modifier(source, name) || invalid_parameter_modifier(parser, source, name)) {
        name = advance(parser, source);
    }
    if name.start != first.start && parameter_modifier(source, first) {
        // Signatures and arrows do not retain parameter property metadata.
        parser.grammar.push(GrammarIssue { start: first.start, code: 1294 });
        parser.grammar.push(GrammarIssue { start: first.start, code: 2369 });
    }
    return name;
}

fn arrow_parameters_follow(source: const u8[:], first: Token) -> bool {
    if literal_type(source, first) != TYPE_UNKNOWN { return false; }
    let arrow = token_after_parentheses(source, first);
    if spells(source, arrow, "=>") { return true; }
    // A parameter annotation rules out a parenthesized expression even
    // when the closing parenthesis or the arrow itself is missing.
    if first.kind == TokenKind.Identifier {
        let next = scan(source, first.end);
        if spells(source, next, ":") || (spells(source, next, "?") && scan_spells(source, next.end, ":")) { return true; }
    }
    if !spells(source, arrow, ":") && !spells(source, arrow, "{") && !spells(source, arrow, ";") { return false; }
    let typed = spells(source, first, "...");
    if spells(source, arrow, ":") {
        var probe = Parser { current: scan(source, arrow.end), list_keyword: arrow };
        if !parse_return_type(probe, source) { return false; }
        return spells(source, probe.current, "=>") || spells(source, probe.current, "{") ||
               ((typed || spells(source, first, ")")) && spells(source, probe.current, ";"));
    }
    if spells(source, arrow, "{") {
        if first.kind != TokenKind.Identifier {
            return typed || spells(source, first, ")") || spells(source, first, "{") || spells(source, first, "[");
        }
        let next = scan(source, first.end);
        return typed || spells(source, next, ")") || spells(source, next, ",") ||
               spells(source, next, "?") || spells(source, next, "=");
    }
    return typed;
}

// In 'a ? (b) : c => d' the colon separates the branches. It starts a return type
// only if the whole arrow function is followed by another colon.
fn arrow_type_is_branch(source: const u8[:], first: Token) -> bool {
    if spells(source, first, ")") || spells(source, first, "...") { return false; }
    if first.kind == TokenKind.Identifier {
        let next = scan(source, first.end);
        if spells(source, next, ":") { return false; }
        if spells(source, next, "?") {
            let after = scan(source, next.end);
            if spells(source, after, ":") || spells(source, after, ",") || spells(source, after, "=") || spells(source, after, ")") { return false; }
        }
    }
    let separator = token_after_parentheses(source, first);
    if !spells(source, separator, ":") { return false; }
    var probe = Parser { current: scan(source, separator.end), list_keyword: separator };
    if !parse_return_type(probe, source) || !spells(source, probe.current, "=>") { return true; }
    var token = scan(source, probe.current.end);
    var depth = 0;
    var branches = 0;
    var operand = false;
    while token.kind != TokenKind.End && token.kind != TokenKind.Invalid {
        let opening = spells(source, token, "(") || spells(source, token, "[") || spells(source, token, "{");
        let closing = spells(source, token, ")") || spells(source, token, "]") || spells(source, token, "}");
        if depth == 0 {
            if closing || spells(source, token, ",") || spells(source, token, ";") { return true; }
            if token.line_break && operand && (token.kind != TokenKind.Punctuation || spells(source, token, "{")) &&
               !spells(source, token, "in") && !spells(source, token, "instanceof") { return true; }
            if spells(source, token, "?") { branches += 1; }
            else if spells(source, token, ":") {
                if branches == 0 { return false; }
                branches -= 1;
            }
        }
        if opening { depth += 1; }
        if closing { depth -= 1; }
        operand = closing || token.kind != TokenKind.Punctuation;
        token = scan(source, token.end);
    }
    return true;
}

fn generic_arrow_follows(source: const u8[:], opening: Token, jsx: bool) -> bool {
    let name = scan(source, opening.end);
    if name.kind != TokenKind.Identifier { return false; }
    let separator = scan(source, name.end);
    if jsx && spells(source, separator, ">") { return false; }
    var probe = Parser { current: opening, list_keyword: opening };
    if parse_type_parameters(probe, source) < 0 || !spells(source, probe.current, "(") { return false; }
    return arrow_parameters_follow(source, scan(source, probe.current.end));
}

fn type_arguments_followed_by_expression_end(source: const u8[:], token: Token) -> bool {
    if token.line_break && token.kind == TokenKind.Identifier { return true; }
    if spells(source, token, "?.") || spells(source, token, ".") { return true; }
    if spells(source, token, "as") || spells(source, token, "satisfies") { return true; }
    // Keep an instantiation intact on the left of a simple or logical
    // assignment. The checker validates the reference and the write.
    if spells(source, token, "=") || spells(source, token, "&&=") ||
       spells(source, token, "||=") || spells(source, token, "??=") { return true; }
    if binary_precedence(source, token) > 0 {
        return !spells(source, token, "+") && !spells(source, token, "-") &&
               !spells(source, token, "<") && !spells(source, token, ">");
    }
    return token.kind == TokenKind.End || spells(source, token, ")") || spells(source, token, "]") ||
           spells(source, token, "}") || spells(source, token, ",") || spells(source, token, ";") ||
           spells(source, token, "?") || spells(source, token, ":");
}

fn parse_call_type_arguments(parser: Parser&, source: const u8[:], allow_instantiation: bool = false,
                             bare_constructor: bool = false, await_assertion: bool = false) -> i64 {
    // In JavaScript an angle bracket after an expression is always an operator.
    if parser.javascript { return 0; }
    let opening = parser.current;
    let line_breaks = parser.consumed_line_breaks;
    let start = parser.type_members.len;
    let grammar = parser.grammar.len;
    let recovered = parser.recovered.len;
    let deferred = parser.module_await_issues.len;
    let error_start = parser.error_start;
    let error_message = parser.error_message;
    advance(parser, source);
    if spells(source, parser.current, ">") && scan_spells(source, parser.current.end, "(") {
        parser.grammar.push(GrammarIssue { start: opening.start, code: 1099 });
        advance(parser, source);
        return 0;
    }
    var count = 0;
    loop {
        let argument = parser.type_members.len;
        if spells(source, parser.current, ",") {
            recover_syntax(parser, "TS1110: Type expected.");
            let end = argument + 1;
            parser.type_members.push(TypeSyntax {
                kind: TypeSyntaxKind.ImplicitAny, token: parser.current, base_end: end, end: end,
            });
        } else if !parse_type_argument(parser, source, TypeContext.Other) { break; }
        parser.type_members[argument].argument_end = parser.type_members.len;
        count += 1;
        if spells(source, parser.current, ">") {
            advance(parser, source);
            if spells(source, parser.current, "(") || spells(source, parser.current, "`") ||
               (allow_instantiation && type_arguments_followed_by_expression_end(source, parser.current)) ||
               (bare_constructor && parser.current.line_break) { return count; }
            break;
        }
        if !spells(source, parser.current, ",") { break; }
        // In a module, await<T, U>(x) starts a type assertion. The
        // assertion needs a closing angle bracket after its first type.
        if await_assertion && count == 1 {
            parser.module_await_issues.push(ParseIssue { start: parser.current.start, message: "TS1005: '>' expected." });
        }
        advance(parser, source);
        if spells(source, parser.current, ">") {
            if await_assertion && count == 1 {
                parser.module_await_issues.push(ParseIssue { start: parser.current.start, message: "TS1109: Expression expected." });
            }
            advance(parser, source);
            if spells(source, parser.current, "(") || spells(source, parser.current, "`") ||
               (allow_instantiation && type_arguments_followed_by_expression_end(source, parser.current)) ||
               (bare_constructor && parser.current.line_break) { return count; }
            break;
        }
    }
    // A failed lookahead may have parsed part of a generic function type
    // inside a comparison or shift. Discard its diagnostics with its nodes.
    parser.current = opening;
    parser.consumed_line_breaks = line_breaks;
    parser.error_start = error_start;
    parser.error_message = error_message;
    while parser.grammar.len > grammar { parser.grammar.pop(); }
    while parser.recovered.len > recovered { parser.recovered.pop(); }
    while parser.module_await_issues.len > deferred { parser.module_await_issues.pop(); }
    while parser.type_members.len > start { parser.type_members.pop(); }
    return 0;
}

fn jsx_name_end(source: const u8[:], start: i64) -> i64 {
    var at = start;
    while at < source.len {
        let byte = source[at];
        if identifier_start(byte) || decimal_digit(byte) || byte == '.' || byte == '-' || byte == ':' {
            at += 1;
        } else if byte >= 128 {
            let width = unicode_identifier_width(source, at, at > start);
            if width == 0 { break; }
            at += width;
        } else if byte == 92 {
            // Escapes are reported by the parser, but still name the element.
            let width = identifier_escape_width(source, at, at > start);
            if width == 0 { break; }
            at += width;
        } else if byte <= ' ' && at > start {
            // Whitespace can surround the separators of a name.
            var next = at;
            while next < source.len && source[next] <= ' ' { next += 1; }
            let separator = byte_at(source, next) == ':' || (byte_at(source, next) == '.' && byte_at(source, next + 1) != '.');
            if !separator && source[at - 1] != ':' && source[at - 1] != '.' { break; }
            if !separator && !identifier_start(byte_at(source, next)) { break; }
            at = next;
        } else { break; }
    }
    return at;
}

// Compares names without the whitespace around separators, and with escapes read.
fn same_jsx_name(a: const u8[:], b: const u8[:]) -> bool {
    var left = 0;
    var right = 0;
    loop {
        let first, first_end = jsx_name_unit(a, left);
        let second, second_end = jsx_name_unit(b, right);
        if first != second { return false; }
        if first < 0 { return true; }
        left = first_end;
        right = second_end;
    }
}

fn jsx_name_unit(name: const u8[:], start: i64) -> i64, i64 {
    var at = start;
    while at < name.len && name[at] <= ' ' { at += 1; }
    if at >= name.len { return -1, at; }
    if name[at] != 92 { return name[at] as i64, at + 1; }
    let braced = byte_at(name, at + 2) == '{';
    let value, end = escape_digits(name, at + (if braced { 3 } else { 2 }), if braced { 0 } else { 4 });
    return value, end;
}

// Each part of a name is reported at its start if it holds an escape.
fn check_jsx_name_escapes(parser: Parser&, source: const u8[:], start: i64, end: i64) {
    var part = start;
    var escaped = false;
    for at in start..end {
        let byte = source[at];
        if byte == 92 { escaped = true; }
        let separator = byte == '.' || byte == ':';
        if escaped && (separator || at + 1 == end) {
            parser.recovered.push(ParseIssue { start: part, message: "TS17021: Unicode escape sequence cannot appear here." });
            escaped = false;
        }
        if separator { part = at + 1; while part < end && source[part] <= ' ' { part += 1; } }
    }
}

fn jsx_attribute_start(source: const u8[:], first: i64, brace: i64) -> i64 {
    var end = brace;
    while end > first && source[end - 1] <= ' ' { end -= 1; }
    if end == first || source[end - 1] != '=' { return -1; }
    end -= 1;
    while end > first && source[end - 1] <= ' ' { end -= 1; }
    var start = end;
    while start > first {
        let byte = source[start - 1];
        if byte < 128 && !identifier_start(byte) && !decimal_digit(byte) && byte != '-' && byte != ':' { break; }
        start -= 1;
    }
    if start < end && (identifier_start(source[start]) ||
       (source[start] >= 128 && jsx_name_end(source, start) == end)) { return start; }
    return -1;
}

fn add_jsx_part(parser: Parser&, first: i64&, last: i64&, start: i64, end: i64, expression: i64) {
    let part = add_expression(parser, Expression {
        kind: ExpressionKind.JsxPart,
        token: Token { kind: TokenKind.String, start: start, end: end, line_break: false },
        left: expression,
    });
    if first < 0 { first = part; }
    else { parser.expressions[last].right = part; }
    last = part;
}

fn add_jsx_literal_attribute(parser: Parser&, first: i64&, last: i64&, start: i64, end: i64, kind: TokenKind) {
    let attribute = add_expression(parser, Expression {
        kind: ExpressionKind.JsxAttribute,
        token: Token { kind: kind, start: start, end: end, line_break: false },
        alternate: start,
    });
    if first < 0 { first = attribute; }
    else { parser.expressions[last].right = attribute; }
    last = attribute;
}

fn jsx_comment_at(source: const u8[:], at: i64) -> bool {
    return byte_at(source, at) == '/' && (byte_at(source, at + 1) == '/' || byte_at(source, at + 1) == '*');
}

fn parse_jsx_comments(parser: Parser&, source: const u8[:], first: i64&, last: i64&,
                      start: i64, opening: i64, attribute_start: i64) -> i64 {
    let trivia = skip_trivia(source, opening);
    if trivia.unterminated_comment { return -1; }
    if parser.track_directives { collect_comment_directives(source, opening, trivia.end, parser.directives); }
    var prefix_end = opening;
    var line_break = false;
    while prefix_end > start && source[prefix_end - 1] <= ' ' {
        prefix_end -= 1;
        line_break = line_break || source[prefix_end] == 10 || source[prefix_end] == 13;
    }
    let closing = byte_at(source, trivia.end) == '>' ||
                  (byte_at(source, trivia.end) == '/' && byte_at(source, trivia.end + 1) == '>');
    let has_attributes = prefix_end > attribute_start;
    add_jsx_part(parser, first, last, start, prefix_end, -1);
    var at = opening;
    var first_comment = true;
    while at < trivia.end {
        let line_comment = source[at + 1] == '/';
        var end = at + 2;
        if line_comment {
            while end < source.len && line_break_width(source, end) == 0 { end += 1; }
        } else {
            while source[end] != '*' || byte_at(source, end + 1) != '/' { end += 1; }
            end += 2;
        }
        var next = end;
        var next_line = false;
        while next < trivia.end && !jsx_comment_at(source, next) {
            let newline = line_break_width(source, next);
            next_line = next_line || newline > 0;
            next += if newline > 0 { newline } else { whitespace_width(source, next) };
        }
        if !(line_comment && closing && has_attributes) {
            let part = add_expression(parser, Expression {
                kind: ExpressionKind.JsxComment,
                token: Token { kind: TokenKind.String, start: at, end: end, line_break: line_break },
                multiline: next == trivia.end && next_line && (!closing || line_comment),
                leading_space: first_comment || !line_break,
                trailing_space: next == trivia.end && (line_comment && !line_break || (!closing && !next_line)),
            });
            parser.expressions[last].right = part;
            last = part;
            first_comment = false;
        }
        at = next;
        line_break = next_line;
    }
    return trivia.end;
}

fn jsx_intrinsic_name(name: const u8[:]) -> bool {
    if name.len == 0 { return false; }
    let initial = name[0];
    var intrinsic = initial >= 'a' && initial <= 'z';
    for byte in name {
        if byte == '.' { return false; }
        if byte == '-' || byte == ':' { intrinsic = true; }
    }
    return intrinsic;
}

fn jsx_name_start(source: const u8[:], offset: i64) -> i64 {
    return skip_trivia(source, offset).end;
}

// Consume a private identifier in a tag path for recovery. The diagnostic
// points just past it, and the full path still participates in tag matching.
fn jsx_tag_name_end(parser: Parser&, source: const u8[:], start: i64) -> i64 {
    var end = jsx_name_end(source, start);
    while end > start && source[end - 1] == '.' {
        let name = scan(source, end);
        if name.kind != TokenKind.Identifier || source[name.start] != '#' { break; }
        if name.end == name.start + 1 {
            parser.recovered.push(ParseIssue { start: name.start, message: "TS1127: Invalid character." });
        }
        parser.recovered.push(ParseIssue { start: name.end, message: "TS1003: Identifier expected." });
        end = jsx_name_end(source, name.end);
    }
    return end;
}

// A JSX name is either a property path or a namespace and a local name.
// Return the end of the valid prefix for matching a recovered closing tag.
fn jsx_name_prefix(parser: Parser&, source: const u8[:], start: i64, end: i64, closing: bool) -> i64 {
    var prefix = end;
    var namespaced = false;
    var path = false;
    for i in start..end {
        let separator = source[i];
        if separator != ':' && separator != '.' { continue; }
        if namespaced || (path && separator == ':') {
            if closing { return i; }
            prefix = min(prefix, i);
            parser.recovered.push(ParseIssue { start: i, message: "TS1003: Identifier expected." });
        }
        namespaced = namespaced || separator == ':';
        path = path || separator == '.';
        if i + 1 == end && !closing {
            let next = scan(source, end);
            if next.kind != TokenKind.Identifier {
                parser.recovered.push(ParseIssue { start: next.start, message: "TS1003: Identifier expected." });
            }
        }
    }
    return prefix;
}

fn jsx_namespace_suffix(parser: Parser&, source: const u8[:], end: i64) {
    let equals = scan(source, end);
    if !spells(source, equals, "=") { return; }
    parser.recovered.push(ParseIssue { start: equals.start, message: "TS1003: Identifier expected." });
    let value = scan(source, equals.end);
    if spells(source, value, "{") {
        parser.recovered.push(ParseIssue { start: scan(source, value.end).start, message: "TS1005: '...' expected." });
    }
}

// Keep diagnostics in source order so the position scanner only moves forward.
fn insert_last_parse_issue(parser: Parser&, first_issue: i64) {
    var i = parser.recovered.len - 1;
    while i > first_issue {
        let previous = parser.recovered[i - 1];
        parser.recovered[i - 1] = parser.recovered[i];
        parser.recovered[i] = previous;
        i -= 1;
    }
}

recursive fn parse_jsx(parser: Parser&, source: const u8[:], opening: Token, nested: bool,
                       parent: const u8[:] = "") -> i64 {
    var attribute_error = false;
    let name_start = jsx_name_start(source, opening.end);
    let name_end = jsx_tag_name_end(parser, source, name_start);
    let fragment = name_end == name_start;
    check_jsx_name_escapes(parser, source, name_start, name_end);
    if fragment && byte_at(source, name_end) != '>' { return -1; }
    let prefix = jsx_name_prefix(parser, source, name_start, name_end, false);
    let tag = source[name_start..prefix];
    let missing_prefix = !fragment && source[name_start] == ':';
    if missing_prefix {
        parser.recovered.push(ParseIssue { start: opening.start, message: "TS1109: Expression expected." });
        parser.recovered.push(ParseIssue { start: name_start, message: "TS1109: Expression expected." });
        let after = scan(source, name_end);
        parser.recovered.push(ParseIssue { start: after.start, message: "TS1005: ',' expected." });
    } else if !fragment && source[name_end - 1] == ':' {
        let suffix = scan(source, name_end);
        if suffix.kind == TokenKind.Identifier { jsx_namespace_suffix(parser, source, suffix.end); }
    } else if !fragment { jsx_namespace_suffix(parser, source, name_end); }
    let first_issue = parser.recovered.len;
    var at = name_end;
    var start = opening.start;
    var first = -1;
    var last = -1;
    var in_tag = true;
    var closed = false;
    var closing_tag = -1;
    var children_start = -1;
    let component = !fragment && !jsx_intrinsic_name(source[name_start..name_end]);
    if component {
        let root = scan(source, name_start);
        let name = add_expression(parser, Expression { kind: ExpressionKind.Leaf, token: root });
        add_jsx_part(parser, first, last, start, name_start, name);
        start = root.end;
    }
    let argument_start = parser.type_members.len;
    if !fragment {
        let arguments = scan(source, name_end);
        if spells(source, arguments, "<") {
            parser.current = arguments;
            let end = parse_generic_type_arguments(parser, source, -1);
            if end < 0 { return -1; }
            add_jsx_part(parser, first, last, start, name_end, -1);
            at = end;
            start = at;
        }
    }
    let argument_end = parser.type_members.len;
    let attribute_start = at;
    while at < source.len {
        let byte = source[at];
        if !in_tag && conflict_marker(source, at) {
            parser.recovered.push(ParseIssue { start: max(start, children_start), message: "TS1005: '</' expected." });
            closed = true;
            break;
        }
        if in_tag && (byte == '"' || byte == 39) {
            if !fragment {
                let attribute = jsx_attribute_start(source, start, at);
                if attribute >= 0 {
                    add_jsx_literal_attribute(parser, first, last, attribute, jsx_name_end(source, attribute), TokenKind.String);
                }
            }
            at += 1;
            while at < source.len && source[at] != byte { at += 1; }
            if at >= source.len { return -1; }
            at += 1;
        } else if in_tag && at > attribute_start && source[at - 1] <= ' ' && (identifier_start(byte) ||
                  byte == ':' || (byte == 92 && jsx_name_end(source, at) > at) || (byte >= 128 && unicode_identifier_width(source, at, false) > 0)) {
            let end = jsx_name_end(source, at);
            check_jsx_name_escapes(parser, source, at, end);
            if byte == ':' { jsx_namespace_suffix(parser, source, end); }
            else { jsx_name_prefix(parser, source, at, end, false); }
            // Only check earlier attributes of this opening tag. Nested
            // elements and spread expressions have their own parts.
            if !attribute_error {
                var previous = first;
                while previous >= 0 {
                    let name = parser.expressions[previous].alternate;
                    if name >= 0 && source[name..jsx_name_end(source, name)] == source[at..end] {
                        parser.grammar.push(GrammarIssue { start: at, code: 17001 });
                        attribute_error = true;
                        break;
                    }
                    previous = parser.expressions[previous].right;
                }
            }
            let following = scan(source, end);
            if spells(source, following, "=") && byte != ':' {
                // JSX strings may span lines. Leave their contents to the tag scanner.
                let trivia = skip_trivia(source, following.end);
                let delimiter = byte_at(source, trivia.end);
                if !attribute_error && delimiter == '{' && scan_spells(source, trivia.end + 1, "}") {
                    parser.grammar.push(GrammarIssue { start: trivia.end, code: 17000 });
                    attribute_error = true;
                }
                if !trivia.unterminated_comment && delimiter != '"' && delimiter != 39 && delimiter != '{' && delimiter != '<' {
                    parser.recovered.push(ParseIssue { start: trivia.end, message: "TS1145: '{' or JSX element expected." });
                }
            } else if !spells(source, following, "=") {
                add_jsx_literal_attribute(parser, first, last, at, end, TokenKind.Identifier);
            }
            at = end;
        } else if in_tag && jsx_comment_at(source, at) {
            at = parse_jsx_comments(parser, source, first, last, start, at, attribute_start);
            if at < 0 { return -1; }
            start = at;
        } else if in_tag && (byte == '>' || (byte == '/' && byte_at(source, at + 1) == '>')) {
            var end = at;
            while end > start && source[end - 1] <= ' ' { end -= 1; }
            if end < at && end > attribute_start {
                add_jsx_part(parser, first, last, start, end, -1);
                start = at;
            }
            if byte == '/' {
                if fragment { return -1; }
                if missing_prefix && scan(source, name_end).start != at {
                    parser.recovered.push(ParseIssue { start: at + 1, message: "TS1109: Expression expected." });
                    parser.recovered.push(ParseIssue { start: at + 2, message: "TS1109: Expression expected." });
                }
                at += 2;
                closed = true;
                break;
            }
            in_tag = false;
            at += 1;
            children_start = at;
        } else if byte == '{' {
            scan_next(parser, source, at + 1);
            var prefix_end = at + 1;
            let spread = spells(source, parser.current, "...");
            if in_tag && missing_prefix && parser.current.kind == TokenKind.String {
                parser.recovered.push(ParseIssue { start: parser.current.end, message: "TS1005: ':' expected." });
            }
            if spread {
                let ellipsis = advance(parser, source);
                if in_tag { prefix_end = ellipsis.end; }
            }
            if !in_tag && !spread && spells(source, parser.current, "<") && byte_at(source, parser.current.end) == '/' {
                // A closing tag cannot start the expression. It still closes the element.
                recover_syntax(parser, "TS1109: Expression expected.");
                at = parser.current.start;
                continue;
            }
            if !spells(source, parser.current, "}") {
                var value = parse_expression(parser, source, 1);
                if value < 0 { return -1; }
                if spread && !in_tag {
                    value = add_expression(parser, Expression {
                        kind: ExpressionKind.JsxSpreadChild,
                        token: Token { kind: TokenKind.Punctuation, start: at, end: at + 1, line_break: false },
                        left: value,
                    });
                }
                add_jsx_part(parser, first, last, start, prefix_end, value);
                if in_tag && prefix_end == at + 1 {
                    parser.expressions[last].alternate = jsx_attribute_start(source, start, at);
                }
                start = parser.current.start;
                if !spells(source, parser.current, "}") {
                    // Rescan the offending token as JSX text or as the next attribute.
                    recover_syntax(parser, "TS1005: '}' expected.");
                    at = start;
                    if in_tag && (spells(source, parser.current, ";") || spells(source, parser.current, ",") ||
                                  parser.current.kind == TokenKind.End) {
                        closed = true;
                        break;
                    }
                    continue;
                }
            } else if spread {
                return -1;
            }
            at = parser.current.end;
        } else if !in_tag && (byte == '>' || byte == '}') {
            let message = if byte == '>' { "TS1382: Unexpected token. Did you mean `{'>'}` or `&gt;`?" }
                          else { "TS1381: Unexpected token. Did you mean `{'}'}` or `&rbrace;`?" };
            parser.recovered.push(ParseIssue { start: at, message: message });
            at += 1;
        } else if byte == '<' && (!in_tag || jsx_attribute_start(source, start, at) >= 0) {
            if !in_tag && byte_at(source, at + 1) == '/' {
                let close_start = jsx_name_start(source, at + 2);
                let close_issues = parser.recovered.len;
                let close_end = jsx_tag_name_end(parser, source, close_start);
                let private_path = parser.recovered.len > close_issues;
                check_jsx_name_escapes(parser, source, close_start, close_end);
                let close_prefix = jsx_name_prefix(parser, source, close_start, close_end, true);
                let closing = source[close_start..close_prefix];
                if !same_jsx_name(closing, tag) && nested && closing.len > 0 && same_jsx_name(closing, parent) {
                    while parser.recovered.len > close_issues { parser.recovered.pop(); }
                    break;
                }
                let close = scan(source, close_end);
                if close_prefix < close_end {
                    parser.recovered.push(ParseIssue { start: close_prefix, message: "TS1005: '>' expected." });
                    var before = opening.start;
                    while before > 0 && source[before - 1] <= ' ' { before -= 1; }
                    if before > 0 && source[before - 1] == '=' {
                        parser.recovered.push(ParseIssue { start: close.start, message: "TS1005: ',' expected." });
                    }
                    if spells(source, close, ">") {
                        parser.recovered.push(ParseIssue { start: close.end, message: "TS1109: Expression expected." });
                    }
                }
                if fragment && (closing.len > 0 || close.kind == TokenKind.End) {
                    parser.recovered.push(ParseIssue { start: close_start, message: "TS17015: Expected corresponding closing tag for JSX fragment." });
                    if closing.len > 0 && spells(source, close, ">") {
                        parser.recovered.push(ParseIssue { start: close.start, message: "TS1005: ',' expected." });
                        let after = scan(source, close.end);
                        if after.kind == TokenKind.End || spells(source, after, ";") {
                            parser.recovered.push(ParseIssue { start: close.end, message: "TS1109: Expression expected." });
                        }
                    }
                }
                if closing.len == 0 && !fragment && close.kind == TokenKind.End {
                    parser.recovered.push(ParseIssue { start: at + 2, message: "TS1003: Identifier expected." });
                }
                if !same_jsx_name(closing, tag) && !fragment && (closing.len > 0 || close.kind == TokenKind.End || close_start > at + 2) {
                    parser.recovered.push(ParseIssue { start: at + 2, message: "TS17002: Expected corresponding JSX closing tag for '", jsx_name: tag });
                    if private_path { insert_last_parse_issue(parser, close_issues); }
                }
                if closing.len == 0 && !fragment && close.kind != TokenKind.End {
                    parser.recovered.push(ParseIssue { start: close_start, message: "TS1003: Identifier expected." });
                }
                if close.kind == TokenKind.End {
                    if !fragment { parser.recovered.push(ParseIssue { start: close.start, message: "TS1005: '>' expected." }); }
                } else if !spells(source, close, ">") { return -1; }
                if component && same_jsx_name(closing, tag) {
                    let root = scan(source, close_start);
                    let name = add_expression(parser, Expression { kind: ExpressionKind.Leaf, token: root });
                    add_jsx_part(parser, first, last, start, close_start, name);
                    start = root.end;
                }
                closing_tag = at;
                at = close.end;
                closed = true;
                break;
            }
            let child = parse_jsx(parser, source, Token {
                kind: TokenKind.Punctuation, start: at, end: at + 1, line_break: false,
            }, true, tag);
            if child < 0 { return -1; }
            add_jsx_part(parser, first, last, start, at, child);
            if in_tag { parser.expressions[last].alternate = jsx_attribute_start(source, start, at); }
            at = parser.expressions[child].token.end;
            start = at;
        } else {
            at += 1;
        }
    }
    if !closed {
        if in_tag { return -1; }
        if fragment {
            parser.recovered.push(ParseIssue { start: opening.start, message: "TS17014: JSX fragment has no corresponding closing tag." });
        } else {
            parser.recovered.push(ParseIssue { start: name_start, message: "TS17008: JSX element '", jsx_name: tag, jsx_unclosed: true });
        }
        insert_last_parse_issue(parser, first_issue);
        if !nested {
            let previous = parser.recovered[parser.recovered.len - 1];
            // Nested JSX expressions can reach the same end of input.
            if previous.start != at || previous.message != "TS1005: '</' expected." {
                parser.recovered.push(ParseIssue { start: at, message: "TS1005: '</' expected." });
                if previous.start == at && previous.message == "TS1005: '}' expected." {
                    insert_last_parse_issue(parser, parser.recovered.len - 2);
                }
            }
        }
    }
    add_jsx_part(parser, first, last, start, at, -1);
    if !nested {
        scan_next(parser, source, at);
        if conflict_marker(source, at) { recover_conflict(parser, source); }
        else if spells(source, parser.current, "<") && (jsx_name_end(source, jsx_name_start(source, parser.current.end)) >
                jsx_name_start(source, parser.current.end) || byte_at(source, jsx_name_start(source, parser.current.end)) == '>') {
            // An adjacent element is parsed with this one, but only one value can result.
            let next = advance(parser, source);
            if parse_jsx(parser, source, next, false) < 0 { return -1; }
            let last_issue = parser.recovered.len - 1;
            if last_issue < first_issue || parser.recovered[first_issue].message != "TS2657: JSX expressions must have one parent element." {
                parser.recovered.push(ParseIssue { start: opening.start, message: "TS2657: JSX expressions must have one parent element." });
                insert_last_parse_issue(parser, first_issue);
            } else { parser.recovered[first_issue].start = opening.start; }
        }
    }
    parser.has_jsx = true;
    return add_expression(parser, Expression {
        kind: ExpressionKind.Jsx,
        token: Token { kind: TokenKind.Punctuation, start: opening.start, end: at, line_break: opening.line_break },
        left: first, alternate: closing_tag,
        body: children_start,
        type_start: argument_start, type_end: argument_end,
    });
}

fn parse_parameter_initializer(parser: Parser&, source: const u8[:], async_function: bool, generator: bool) -> i64 {
    let enclosing = parser.await_allowed;
    let enclosing_yield = parser.yield_allowed;
    let parameter = parser.in_parameter_initializer;
    parser.await_allowed = async_function;
    // Parse yield in the parameter's own function scope before reporting TS2523.
    parser.yield_allowed = generator;
    parser.in_parameter_initializer = true;
    let value = parse_expression(parser, source, 1);
    parser.await_allowed = enclosing;
    parser.yield_allowed = enclosing_yield;
    parser.in_parameter_initializer = parameter;
    return value;
}

// A failed async arrow parameter list is parsed as a call to async.
// The return annotation then looks like another variable declaration.
fn recover_async_arrow_tail(parser: Parser&, source: const u8[:]) -> bool {
    if !spells(source, parser.current, ":") { return false; }
    recover_syntax(parser, "TS1005: ',' expected.");
    let name = scan(source, parser.current.end);
    if spells(source, name, "void") {
        parser.recovered.push(ParseIssue { start: name.start, message: "TS1389: '", reserved_end: name.end });
        return true;
    }
    if name.kind != TokenKind.Identifier { return false; }
    let next = scan(source, name.end);
    if spells(source, next, "<") || spells(source, next, "[") || spells(source, next, ".") {
        parser.recovered.push(ParseIssue { start: next.start, message: "TS1005: ',' expected." });
    }
    return spells(source, next, "<");
}

recursive fn check_async_binding(parser: Parser&, source: const u8[:], name: Token, pattern: i64 = -1) {
    if pattern < 0 {
        if spells(source, name, "await") { parser.grammar.push(GrammarIssue { start: name.start, code: 1359 }); }
        return;
    }
    let binding = parser.expressions[pattern];
    if binding.kind == ExpressionKind.Leaf {
        check_async_binding(parser, source, binding.token);
    } else if binding.kind == ExpressionKind.BindingDefault {
        check_async_binding(parser, source, name, binding.left);
    } else {
        var next = binding.left;
        while next >= 0 {
            let member = parser.expressions[next];
            if member.left >= 0 { check_async_binding(parser, source, name, member.left); }
            next = member.right;
        }
    }
}

recursive fn parse_binding_default(parser: Parser&, source: const u8[:], binding: i64, rest: bool) -> i64 {
    if !spells(source, parser.current, "=") { return binding; }
    if rest { parser.grammar.push(GrammarIssue { start: parser.current.start, code: 1186 }); }
    advance(parser, source);
    let initializer = parse_expression(parser, source, 1);
    if initializer < 0 { return -1; }
    let token = parser.expressions[binding].token;
    return add_expression(parser, Expression {
        kind: ExpressionKind.BindingDefault, token: token, left: binding, right: initializer,
    });
}

fn condition_keyword(source: const u8[:], token: Token) -> bool {
    return spells(source, token, "if") || spells(source, token, "while") ||
           spells(source, token, "for") || spells(source, token, "with");
}

// A statement keyword terminates an array binding list. Follow the
// statement recovery through comma-separated names up to the stray ']'.
fn recover_binding_statement(parser: Parser&, source: const u8[:]) {
    recover_syntax(parser, "TS1181: Array element destructuring pattern expected.");
    var condition = false;
    var separator = false;
    while parser.current.kind == TokenKind.Identifier {
        let word = advance(parser, source);
        if condition_keyword(source, word) || spells(source, word, "debugger") {
            if condition {
                parser.recovered.push(ParseIssue { start: word.start, message: "TS1109: Expression expected." });
            }
            condition = condition_keyword(source, word);
            separator = spells(source, word, "for");
            recover_syntax(parser, if condition { "TS1005: '(' expected." } else { "TS1005: ';' expected." });
        }
        if !spells(source, parser.current, ",") { break; }
        advance(parser, source);
    }
    if spells(source, parser.current, "]") {
        recover_syntax(parser, if condition && !separator { "TS1005: ')' expected." } else { "TS1005: ';' expected." });
    }
}

recursive fn parse_array_binding(parser: Parser&, source: const u8[:], open: Token,
                                local: bool, mutable: bool, binding_owner: i64 = -1, property: bool = false) -> i64 {
    var first = -1;
    var tail = -1;
    var invalid_element = false;
    var trailing_comma = false;
    let multiline = parser.current.line_break;
    while !spells(source, parser.current, "]") {
        let token = parser.current;
        let rest = spells(source, token, "...");
        var value = -1;
        if !spells(source, token, ",") {
            if rest { advance(parser, source); }
            if !rest && (condition_keyword(source, token) || spells(source, token, "debugger")) {
                recover_binding_statement(parser, source);
                invalid_element = true;
                break;
            }
            if literal_type(source, parser.current) != TYPE_UNKNOWN {
                recover_syntax(parser, "TS1181: Array element destructuring pattern expected.");
                if parse_sequence(parser, source) < 0 || !spells(source, parser.current, "]") { return -1; }
                invalid_element = true;
                let parameter = binding_owner == open.start;
                recover_syntax(parser, if property { "TS1005: ':' expected." }
                                       else if parameter { "TS1005: ')' expected." } else { "TS1005: ';' expected." });
                break;
            }
            let item = advance(parser, source);
            if spells(source, item, "[") {
                value = parse_array_binding(parser, source, item, local, mutable, binding_owner);
            } else if spells(source, item, "{") {
                value = parse_object_binding(parser, source, item, local, mutable, binding_owner);
            } else if item.kind == TokenKind.Identifier {
                if local {
                    parser.locals.push(LocalDeclaration { name: item, type_start: 0, type_end: 0, mutable: mutable, binding_owner: binding_owner });
                }
                value = add_expression(parser, Expression { kind: ExpressionKind.Leaf, token: item });
            }
            if value < 0 { return -1; }
            value = parse_binding_default(parser, source, value, rest);
            if value < 0 { return -1; }
        }
        let element = add_expression(parser, Expression {
            kind: ExpressionKind.ArrayElement, token: token, left: value,
        });
        if first < 0 { first = element; }
        else { parser.expressions[tail].right = element; }
        tail = element;
        if !spells(source, parser.current, ",") { break; }
        let comma = advance(parser, source);
        trailing_comma = spells(source, parser.current, "]");
        if rest {
            parser.grammar.push(GrammarIssue { start: if trailing_comma { comma.start } else { parser.expressions[value].token.start },
                                              code: if trailing_comma { 1013 } else { 2462 } });
        }
    }
    if !spells(source, parser.current, "]") { return -1; }
    let close = advance(parser, source);
    if invalid_element {
        // The stray closing bracket ends the declaration. Resume at the
        // following expression unless the caller consumes the initializer.
        let next = parser.current;
        let assignment = assignment_operator(source, next) != 0;
        if assignment || spells(source, next, ".") || (binding_owner == open.start && spells(source, next, ")")) {
            recover_syntax(parser, "TS1128: Declaration or statement expected.");
        }
        if (assignment && !spells(source, next, "=")) || spells(source, next, ".") {
            advance(parser, source);
            parse_expression(parser, source, 1);
        } else if unary_operator(source, next) || spells(source, next, "[") {
            parse_expression(parser, source, 1);
        } else if binary_precedence(source, next) > 0 {
            recover_syntax(parser, "TS1109: Expression expected.");
            advance(parser, source);
            parse_expression(parser, source, 1);
        }
    }
    return add_expression(parser, Expression {
        kind: ExpressionKind.Array, token: open, left: first,
        multiline: multiline || close.line_break, trailing_comma: trailing_comma,
    });
}

enum ExpressionEnd { Statement, Argument, Variable, Group, ForUpdate }

fn list_expression(terminator: ExpressionEnd) -> bool {
    return terminator == ExpressionEnd.Argument || terminator == ExpressionEnd.Variable;
}

recursive fn parse_sequence(parser: Parser&, source: const u8[:], terminator: ExpressionEnd = ExpressionEnd.Statement) -> i64 {
    // Keep the comma for the sequence parser so it can still consume the
    // following expression and recover at the next separator.
    let missing = spells(source, parser.current, ",");
    if missing { recover_syntax(parser, "TS1109: Expression expected."); }
    var left = if missing { add_expression(parser, Expression { kind: ExpressionKind.Leaf, token: parser.current }) }
               else { parse_expression(parser, source, 1, true, terminator) };
    while left >= 0 && spells(source, parser.current, ",") {
        let comma = advance(parser, source);
        if spells(source, parser.current, ",") || spells(source, parser.current, ")") ||
           spells(source, parser.current, ";") || spells(source, parser.current, "]") {
            recover_syntax(parser, "TS1109: Expression expected.");
            continue;
        }
        let right = parse_expression(parser, source, 1, true, terminator);
        if right < 0 { return -1; }
        left = add_expression(parser, Expression { kind: ExpressionKind.Binary, token: comma, left: left, right: right });
    }
    return left;
}

fn mark_indirect_call(parser: Parser&, source: const u8[:], callee: i64) {
    let group .= parser.expressions[callee];
    if group.kind != ExpressionKind.Group { return; }
    let sequence .= parser.expressions[group.left];
    if sequence.kind != ExpressionKind.Binary || !spells(source, sequence.token, ",") { return; }
    let left .= parser.expressions[sequence.left];
    let right .= parser.expressions[sequence.right];
    if left.kind == ExpressionKind.Leaf && left.token.kind == TokenKind.Number && spells(source, left.token, "0") &&
       (right.kind == ExpressionKind.Property || right.kind == ExpressionKind.Element ||
        (right.kind == ExpressionKind.Leaf && spells(source, right.token, "eval"))) {
        parser.expressions[group.left].indirect_call = true;
    }
}

recursive fn parse_template(parser: Parser&, source: const u8[:], first: Token, tagged: bool = false) -> i64 {
    var head = -1;
    var start = first.start;
    var at = first.end;
    var tail = -1;
    loop {
        at = template_delimiter(source, at);
        if at < 0 { return syntax_error(parser, source.len, "TS1160: Unterminated template literal."); }
        // A tag receives the raw segment and an undefined cooked value for invalid escapes.
        if !tagged { check_literal_escapes(parser, source, start + 1, at); }
        let substitution = source[at] == '$';
        let end = if substitution { at + 2 } else { at + 1 };
        let chunk = add_expression(parser, Expression {
            kind: ExpressionKind.Template,
            token: Token { kind: TokenKind.String, start: start, end: end, line_break: false },
        });
        if head < 0 { head = chunk; }
        else { parser.expressions[tail].right = chunk; }
        tail = chunk;
        parser.previous_end = end;
        scan_next(parser, source, end);
        if !substitution { break; }
        if spells(source, parser.current, "}") {
            recover_syntax(parser, "TS1109: Expression expected.");
            start = parser.current.start;
            at = parser.current.end;
            continue;
        }
        let value = parse_sequence(parser, source);
        if value < 0 {
            // Trailing trivia separates a missing operand from the missing brace.
            if parser.current.kind == TokenKind.End && parser.error_start >= 0 &&
               parser.error_start < parser.current.start && parser.error_message == "TS1109: Expression expected." {
                parser.recovered.push(ParseIssue { start: parser.error_start, message: parser.error_message });
                return syntax_error(parser, parser.current.start, "TS1005: '}' expected.");
            }
            return -1;
        }
        if !spells(source, parser.current, "}") {
            return syntax_error(parser, parser.current.start, "TS1005: '}' expected.");
        }
        parser.expressions[chunk].left = value;
        start = parser.current.start;
        at = parser.current.end;
    }
    return head;
}

// Return a linked list of decorator expressions, or -2 for a malformed decorator.
recursive fn parse_decorators(parser: Parser&, source: const u8[:], head: i64 = -1) -> i64 {
    var first = head;
    var tail = head;
    var repeated = head >= 0;
    while tail >= 0 && parser.expressions[tail].right >= 0 {
        tail = parser.expressions[tail].right;
    }
    while spells(source, parser.current, "@") {
        parser.has_decorator_syntax = true;
        var token = advance(parser, source);
        if spells(source, parser.current, "enum") || spells(source, parser.current, "class") ||
           spells(source, parser.current, "export") || spells(source, parser.current, "<") {
            recover_syntax(parser, "TS1109: Expression expected.");
            break;
        }
        if parser.current.kind != TokenKind.Identifier && !spells(source, parser.current, "(") { return -2; }
        // A decorator starts with a left-hand-side expression. An unparenthesized
        // await cannot take the following computed member name as its operand.
        if spells(source, parser.current, "await") {
            if parser.await_allowed { recover_syntax(parser, "TS1109: Expression expected."); }
            else if parser.top_level_await && !parser.namespace_body {
                parser.module_await_issues.push(ParseIssue { start: parser.current.start, message: "TS1109: Expression expected." });
            }
        } else if parser.top_level_await && !parser.namespace_body && !parser.await_allowed {
            var inner = parser.current;
            while spells(source, inner, "(") { inner = scan(source, inner.end); }
            if spells(source, inner, "await") {
                let operand = scan(source, inner.end);
                if spells(source, operand, ")") {
                    parser.module_await_issues.push(ParseIssue { start: operand.start, message: "TS1109: Expression expected." });
                }
            }
        }
        let value = parse_expression(parser, source, PRECEDENCE_DECORATOR);
        if value < 0 { return -2; }
        // Keep the full spelling for decorator factory suggestions.
        token.end = parser.previous_end;
        // A second list can only come from the other side of an export modifier.
        let node = add_expression(parser, Expression {
            kind: ExpressionKind.Argument, token: token, left: value, alternate: if repeated { head } else { -1 },
        });
        repeated = false;
        if tail < 0 { first = node; }
        else { parser.expressions[tail].right = node; }
        tail = node;
    }
    return first;
}

fn recover_literal(parser: Parser&, source: const u8[:]) {
    let token = parser.current;
    let first = source[token.start];
    if first == 34 || first == 39 {
        check_literal_escapes(parser, source, token.start + 1, token.end);
        if parser.recovered.len == 0 || parser.recovered[parser.recovered.len - 1].start != token.end {
            parser.recovered.push(ParseIssue { start: token.end, message: "TS1002: Unterminated string literal." });
        }
        parser.current.kind = TokenKind.String;
    } else if first == '0' {
        let radix = numeric_radix(source, token.start);
        let end, seen = recover_digits(parser, source, token.end, radix, false);
        parser.current.kind = TokenKind.Number;
        parser.current.end = end;
        if !seen {
            parser.recovered.push(ParseIssue { start: end, message:
                if radix == 2 { "TS1177: Binary digit expected." }
                else if radix == 8 { "TS1178: Octal digit expected." }
                else { "TS1125: Hexadecimal digit expected." } });
            if identifier_start(byte_at(source, end)) || decimal_digit(byte_at(source, end)) {
                parser.current.end = identifier_tail_end(source, end);
            }
        }
    }
}

// Decorator calls consume a following parenthesized parameter list. If no
// class follows, report the missing expression at the end of the decorators
// and resume parsing the body at the enclosing expression's boundary.
fn recover_decorated_expression(parser: Parser&, source: const u8[:], terminator: ExpressionEnd) -> bool {
    if spells(source, parser.current, "async") && scan_spells(source, parser.current.end, "function") {
        advance(parser, source);
    }
    let end = parser.previous_end;
    parser.recovered.push(ParseIssue { start: end, message: "TS1109: Expression expected." });
    let token = parser.current;
    if token.kind == TokenKind.End || spells(source, token, ";") || spells(source, token, "}") ||
       spells(source, token, ")") || spells(source, token, ",") || spells(source, token, "]") { return false; }
    let arrow = spells(source, token, "=>");
    let grouped = terminator == ExpressionEnd.Group;
    if !token.line_break && token.start != end && !(parser.typescript && arrow) {
        recover_syntax(parser, if grouped { "TS1005: ')' expected." }
                       else if !arrow && list_expression(terminator) { "TS1005: ',' expected." }
                       else { "TS1005: ';' expected." });
    }
    if arrow { advance(parser, source); }
    else {
        if spells(source, token, "function") {
            var name = scan(source, token.end);
            if spells(source, name, "*") { name = scan(source, name.end); }
            if name.kind != TokenKind.Identifier {
                parser.recovered.push(ParseIssue { start: name.start, message: "TS1003: Identifier expected." });
            }
        } else if list_expression(terminator) && token.kind == TokenKind.Identifier {
            let next = scan(source, token.end);
            if spells(source, next, "=>") {
                parser.recovered.push(ParseIssue { start: next.start, message: "TS1005: ';' expected." });
            }
        }
    }
    return true;
}

fn literal_separator(source: const u8[:], token: Token) -> bool {
    return spells(source, token, ",") || spells(source, token, "}") || spells(source, token, "]");
}

recursive fn parse_literal_spread(parser: Parser&, source: const u8[:]) -> i64 {
    if spells(source, parser.current, "*") || spells(source, parser.current, "**") {
        recover_syntax(parser, "TS1109: Expression expected.");
        advance(parser, source);
    }
    // Leave the separator for the enclosing literal on a missing operand.
    if literal_separator(source, parser.current) {
        recover_syntax(parser, "TS1109: Expression expected.");
        return add_expression(parser, Expression { kind: ExpressionKind.Leaf, token: parser.current });
    }
    return parse_expression(parser, source, 1);
}

recursive fn parse_expression(parser: Parser&, source: const u8[:], minimum: i64, allow_in: bool = true,
                              terminator: ExpressionEnd = ExpressionEnd.Statement, heritage: bool = false) -> i64 {
    let start_position = parser.current.start;
    let colon_ends = parser.colon_ends_expression;
    parser.colon_ends_expression = false;
    let decorators = if spells(source, parser.current, "@") { parse_decorators(parser, source) } else { -1 };
    if decorators == -2 { return -1; }
    if decorators >= 0 && !spells(source, parser.current, "class") {
        if recover_decorated_expression(parser, source, terminator) {
            if spells(source, parser.current, "{") {
                if parse_function_body(parser, source) < 0 { return -1; }
            } else if parse_expression(parser, source, 1, allow_in, terminator) < 0 { return -1; }
            if terminator == ExpressionEnd.Group && spells(source, parser.current, ")") {
                recover_syntax(parser, "TS1128: Declaration or statement expected.");
            }
        }
        return parser.expressions[decorators].left;
    }
    if parser.current.kind == TokenKind.Punctuation && source[parser.current.start] == '/' {
        let end = regexp_end(source, parser.current.start);
        if end < 0 { return syntax_error(parser, parser.current.start, "TS1161: Unterminated regular expression literal."); }
        parser.current.end = end;
        parser.current.kind = TokenKind.RegExp;
    }
    if parser.current.kind == TokenKind.Invalid { recover_literal(parser, source); }
    // Missing operands are anchored before any trailing whitespace or comments.
    if parser.current.kind == TokenKind.End {
        return syntax_error(parser, parser.previous_end, "TS1109: Expression expected.");
    }
    var first = advance(parser, source);
    if first.escaped {
        if spells(source, first, "var") || spells(source, first, "const") {
            parser.recovered.push(ParseIssue { start: first.start, message: "TS1109: Expression expected." });
        } else if literal_type(source, first) != TYPE_UNKNOWN || spells(source, first, "this") ||
                  spells(source, first, "super") || spells(source, first, "new") || spells(source, first, "function") ||
                  spells(source, first, "class") || unary_operator(source, first) {
            parser.recovered.push(ParseIssue { start: first.start, message: "TS1260: Keywords cannot contain escape characters." });
        }
    }
    if (minimum == 1 || parser.yield_allowed) && spells(source, first, "yield") && (parser.yield_allowed ||
       (!parser.current.line_break && (parser.current.kind == TokenKind.Identifier ||
        parser.current.kind == TokenKind.String || parser.current.kind == TokenKind.Number) &&
        !spells(source, parser.current, "as") && !spells(source, parser.current, "satisfies") &&
        !spells(source, parser.current, "in") && !spells(source, parser.current, "instanceof"))) {
        let next = parser.current;
        if minimum > 1 {
            parser.recovered.push(ParseIssue { start: first.start, message: "TS1109: Expression expected." });
        }
        if !parser.yield_allowed { parser.grammar.push(GrammarIssue { start: first.start, code: 1163 }); }
        if parser.in_parameter_initializer { parser.grammar.push(GrammarIssue { start: first.start, code: 2523 }); }
        let delegated = !next.line_break && spells(source, next, "*");
        if delegated { advance(parser, source); }
        var operand = -1;
        if delegated || (!next.line_break && next.kind != TokenKind.End &&
            !(parser.in_parameter_initializer && spells(source, next, "=>")) &&
            !spells(source, next, ";") && !spells(source, next, "}") && !spells(source, next, ")") &&
            !spells(source, next, "]") && !spells(source, next, ",") && !spells(source, next, ":")) {
            operand = parse_expression(parser, source, 1);
            if operand < 0 { return -1; }
        }
        return add_expression(parser, Expression {
            kind: ExpressionKind.Yield, token: first, left: operand, delegated_yield: delegated,
            invalid_scope: !parser.yield_allowed,
        });
    }
    var left = -1;
    var async_function = false;
    if spells(source, first, "async") && !parser.current.line_break {
        let parameter = parser.current;
        let next = scan(source, parameter.end);
        async_function = spells(source, parameter, "function") ||
                         (minimum == 1 && ((spells(source, parameter, "(") &&
                           arrow_parameters_follow(source, next)) ||
                          (spells(source, parameter, "<") && generic_arrow_follows(source, parameter, parser.jsx_allowed)) ||
                          (parameter.kind == TokenKind.Identifier && !next.line_break &&
                           spells(source, next, "=>"))));
        if async_function { first = advance(parser, source); }
    }
    let generic_arrow = minimum == 1 && spells(source, first, "<") &&
                        (async_function || generic_arrow_follows(source, first, parser.jsx_allowed));
    let generic_start = parser.type_members.len;
    if generic_arrow {
        if first.line_break { parser.consumed_line_breaks -= 1; }
        parser.current = first;
        typescript_only_parameters(parser, source);
        if parse_type_parameters(parser, source) < 0 { return -1; }
        advance(parser, source);
    }
    var generic_end = parser.type_members.len;
    var constructing = spells(source, first, "new");
    let constructor_start = parser.current.start;
    var constructor_end = constructor_start;
    let function_expression = spells(source, first, "function");
    let parenthesized_arrow = generic_arrow || (minimum == 1 && spells(source, first, "(") &&
                              arrow_parameters_follow(source, parser.current) &&
                              !(colon_ends && arrow_type_is_branch(source, parser.current)));
    let bare_arrow = minimum == 1 && first.kind == TokenKind.Identifier &&
                     spells(source, parser.current, "=>") &&
                     !(parser.in_parameter_initializer && parser.await_allowed && spells(source, first, "await")) &&
                     literal_type(source, first) == TYPE_UNKNOWN;
    if constructing && spells(source, parser.current, ".") {
        advance(parser, source);
        if parser.current.kind != TokenKind.Identifier { return missing_identifier(parser, parser.current, first.end + 1); }
        let property = advance(parser, source);
        if !spells(source, property, "target") {
            parser.grammar.push(GrammarIssue { start: property.start, code: 17012 });
        }
        constructing = false;
        left = add_expression(parser, Expression {
            kind: ExpressionKind.NewTarget, token: first, invalid_scope: !parser.new_target_allowed,
        });
    } else if constructing {
        if !parser.jsx_allowed && spells(source, parser.current, "<") {
            // A type assertion cannot be the bare operand of new. Recover
            // new <T>() as an argument list with a missing constructor.
            recover_syntax(parser, "TS1109: Expression expected.");
            var probe = Parser { current: parser.current, list_keyword: parser.current };
            if parse_call_type_arguments(probe, source, true, true) > 0 &&
               (spells(source, probe.current, "(") || type_arguments_followed_by_expression_end(source, probe.current)) {
                left = add_expression(parser, Expression { kind: ExpressionKind.Leaf, token: first });
            }
        }
        if left < 0 {
            left = parse_expression(parser, source, PRECEDENCE_CONSTRUCTOR_TARGET);
            if left < 0 { return -1; }
            constructor_end = parser.previous_end;
        }
    } else if parenthesized_arrow || bare_arrow || function_expression {
        let previous_top_level_await = parser.top_level_await;
        let previous_static_block = parser.class_static_block;
        let previous_new_target = parser.new_target_allowed;
        parser.top_level_await = false;
        parser.class_static_block = false;
        parser.new_target_allowed = function_expression || previous_new_target;
        var self_name = -1;
        let generator = function_expression && spells(source, parser.current, "*");
        if generator { advance(parser, source); }
        if function_expression {
            if parser.current.kind == TokenKind.Identifier {
                // Static block declarations are checked with their local binding.
                let check_name = if previous_static_block { minimum != PRECEDENCE_FUNCTION_DECLARATION } else { async_function };
                if check_name {
                    check_async_binding(parser, source, parser.current);
                }
                self_name = add_expression(parser, Expression {
                    kind: ExpressionKind.Leaf, token: advance(parser, source),
                });
            }
            if spells(source, parser.current, "<") {
                typescript_only_parameters(parser, source);
                if parse_type_parameters(parser, source) < 0 { return -1; }
                generic_end = parser.type_members.len;
            }
            if !spells(source, parser.current, "(") { return -1; }
            advance(parser, source);
        }
        var head = -1;
        var tail = -1;
        var order = ParameterListGrammar {};
        var grouped_parameter = false;
        var missing_comma = false;
        var invalid_async_arrow = false;
        while bare_arrow || !spells(source, parser.current, ")") {
            if !bare_arrow && recover_empty_parameter(parser, source) { continue; }
            if parenthesized_arrow && spells(source, parser.current, "(") {
                // This is a grouped expression. The following arrow cannot start its body.
                grouped_parameter = true;
                advance(parser, source);
                parser.current = token_after_parentheses(source, parser.current);
                if !spells(source, parser.current, ",") { break; }
                advance(parser, source);
                continue;
            }
            let rest = !bare_arrow && spells(source, parser.current, "...");
            let parameter_start = if bare_arrow { first.start } else { parser.current.start };
            if rest { advance(parser, source); }
            let name = if bare_arrow { first } else { non_constructor_parameter(parser, source, advance(parser, source)) };
            // In a static block a leading await is parsed as an expression
            // before the arrow can introduce a new function boundary.
            let leading_await = previous_static_block && !function_expression && !async_function &&
                                head < 0 && !rest && spells(source, name, "await");
            if leading_await {
                recover_syntax(parser, "TS1109: Expression expected.");
                grouped_parameter = parenthesized_arrow;
                missing_comma = spells(source, parser.current, ":") || spells(source, parser.current, "=");
            }
            if rest && spells(source, name, ")") { return missing_identifier(parser, name, parameter_start + 3); }
            var binding = -1;
            if spells(source, name, "[") {
                binding = parse_array_binding(parser, source, name, false, false);
                if binding < 0 { return -1; }
            } else if spells(source, name, "{") {
                binding = parse_object_binding(parser, source, name, false, false);
                if binding < 0 { return -1; }
            } else if name.kind != TokenKind.Identifier { return -1; }
            if async_function && !bare_arrow { check_async_binding(parser, source, name, binding); }
            let optional = !bare_arrow && spells(source, parser.current, "?");
            let question = if optional { parser.current.start } else { -1 };
            if optional {
                typescript_only_question(parser, question);
                advance(parser, source);
            }
            if optional && leading_await { recover_syntax(parser, "TS1109: Expression expected."); }
            let start = parser.type_members.len;
            if !bare_arrow && spells(source, parser.current, ":") {
                advance(parser, source);
                typescript_only_annotation(parser);
                if !parse_type_members(parser, source) { return -1; }
            }
            let end = parser.type_members.len;
            var default_value = -1;
            if !bare_arrow && spells(source, parser.current, "=") {
                advance(parser, source);
                var input = parser.current;
                if async_function && parenthesized_arrow {
                    while spells(source, input, "(") { input = scan(source, input.end); }
                    if spells(source, input, "await") && scan_spells(source, input.end, "=>") { invalid_async_arrow = true; }
                }
                default_value = parse_parameter_initializer(parser, source, async_function && !invalid_async_arrow, generator);
                if default_value < 0 { return -1; }
            }
            if rest { check_rest_parameter(parser, source, parameter_start, question, start, end, default_value, true); }
            check_parameter_order(parser, order, name, rest, optional, default_value >= 0);
            let parameter = add_expression(parser, Expression {
                kind: ExpressionKind.ArrowParameter, token: name,
                left: start, alternate: end, optional: optional, default_value: default_value, binding: binding,
                rest: rest, parameter_start: parameter_start,
            });
            if head < 0 { head = parameter; }
            else { parser.expressions[tail].right = parameter; }
            tail = parameter;
            if parenthesized_arrow && start < end && spells(source, parser.current, "=>") {
                recover_syntax(parser, "TS1005: ',' expected.");
                if terminator == ExpressionEnd.Variable { break; }
                advance(parser, source);
                if parser.current.kind == TokenKind.End { break; }
                continue;
            }
            if !bare_arrow && spells(source, parser.current, "=>") {
                if function_expression { recover_syntax(parser, "TS1005: ',' expected."); }
                else { invalid_async_arrow = true; }
                advance(parser, source);
                let operand = parser.current;
                let identifier = operand.kind == TokenKind.Identifier && literal_type(source, operand) == TYPE_UNKNOWN &&
                                 scan_spells(source, operand.end, ")");
                if identifier {
                    if function_expression { recover_syntax(parser, "TS1434: Unexpected keyword or identifier."); }
                    advance(parser, source);
                } else if function_expression && spells(source, operand, "{") {
                    if parse_function_body(parser, source) < 0 { return -1; }
                } else if !spells(source, operand, ")") {
                    if parse_sequence(parser, source, ExpressionEnd.Group) < 0 { return -1; }
                }
                if function_expression {
                    recover_syntax(parser, if identifier || spells(source, operand, "{") || spells(source, operand, ")") {
                        "TS1128: Declaration or statement expected."
                    } else { "TS1005: ';' expected." });
                }
                break;
            }
            if bare_arrow || !spells(source, parser.current, ",") { break; }
            if rest && !order.failed {
                let trailing = scan_spells(source, parser.current.end, ")");
                parser.grammar.push(GrammarIssue { start: if trailing { parser.current.start } else { parameter_start },
                                                  code: if trailing { 1013 } else { 1014 } });
                order.failed = true;
            }
            advance(parser, source);
        }
        if parenthesized_arrow || function_expression {
            if parenthesized_arrow && spells(source, parser.current, ";") {
                recover_syntax(parser, "TS1005: ',' expected.");
                advance(parser, source);
            }
            if parenthesized_arrow && parser.current.kind == TokenKind.End {
                return syntax_error(parser, parser.previous_end, "TS1005: ')' expected.");
            }
            if missing_comma { recover_syntax(parser, "TS1005: ',' expected."); }
            if spells(source, parser.current, ")") { advance(parser, source); }
            else if !parenthesized_arrow || !spells(source, parser.current, "=>") { return -1; }
            if head >= 0 && (head != tail || parser.expressions[head].binding >= 0) {
                check_expression_parameter_names(parser, source, head);
            }
            if grouped_parameter { recover_syntax(parser, "TS1005: ';' expected."); }
        }
        let missing_expression = invalid_async_arrow && recover_async_arrow_tail(parser, source);
        let start = parser.type_members.len;
        if (parenthesized_arrow || function_expression) && spells(source, parser.current, ":") {
            advance(parser, source);
            typescript_only_annotation(parser);
            if !parse_return_type(parser, source) { return -1; }
        }
        let end = parser.type_members.len;
        let missing_arrow = parenthesized_arrow && !spells(source, parser.current, "=>");
        if missing_arrow {
            // A malformed default cannot establish an arrow parameter list.
            // Resume as an expression statement at the closing parenthesis.
            if parser.recovered.len > 0 && parser.recovered[parser.recovered.len - 1].start > first.start &&
               parser.recovered[parser.recovered.len - 1].message == "TS1109: Expression expected." &&
               parser.previous_end > 0 && source[parser.previous_end - 1] == ')' && spells(source, parser.current, "{") {
                parser.recovered.push(ParseIssue { start: parser.previous_end - 1, message: "TS1005: ';' expected." });
            } else { recover_syntax(parser, "TS1005: '=>' expected."); }
        } else if !function_expression {
            if !spells(source, parser.current, "=>") { return -1; }
            if parser.current.line_break {
                parser.grammar.push(GrammarIssue { start: parser.current.start, code: 1200 });
            }
            if invalid_async_arrow {
                recover_syntax(parser, if missing_expression { "TS1109: Expression expected." } else { "TS1005: ';' expected." });
            }
            advance(parser, source);
        }
        let previous_await = parser.await_allowed;
        let previous_parameter = parser.in_parameter_initializer;
        parser.in_parameter_initializer = false;
        let previous_yield = parser.yield_allowed;
        parser.await_allowed = async_function;
        parser.yield_allowed = generator;
        let missing_brace = !function_expression && (spells(source, parser.current, "var") ||
                            spells(source, parser.current, "const") || spells(source, parser.current, "return") ||
                            spells(source, parser.current, "if") || spells(source, parser.current, "throw"));
        if missing_brace { recover_syntax(parser, "TS1005: '{' expected."); }
        let block_body = missing_brace || spells(source, parser.current, "{");
        let signature = function_expression && !block_body;
        if signature && (minimum != PRECEDENCE_FUNCTION_DECLARATION || self_name < 0 ||
                         !finish_statement(parser, source)) { return -1; }
        let empty_body = !function_expression && (spells(source, parser.current, "}") || spells(source, parser.current, ";"));
        if empty_body && !missing_arrow { recover_syntax(parser, "TS1109: Expression expected."); }
        parser.colon_ends_expression = colon_ends && !signature && !block_body && !empty_body && !missing_arrow;
        let body = if signature { -1 } else if block_body { parse_function_body(parser, source, false, missing_brace) }
                   else if empty_body || missing_arrow { add_expression(parser, Expression { kind: ExpressionKind.Leaf, token: first }) }
                   else { parse_expression(parser, source, 1, allow_in) };
        parser.await_allowed = previous_await;
        parser.in_parameter_initializer = previous_parameter;
        parser.yield_allowed = previous_yield;
        parser.top_level_await = previous_top_level_await;
        parser.class_static_block = previous_static_block;
        parser.new_target_allowed = previous_new_target;
        if body < 0 && !signature { return -1; }
        if !signature {
            if block_body && head >= 0 { check_strict_parameters(parser, source, body, head, -1); }
            var next = head;
            while next >= 0 {
                let parameter .= parser.expressions[next];
                if parameter.binding >= 0 && parameter.optional && parameter.default_value < 0 {
                    parser.grammar.push(GrammarIssue { start: parameter.parameter_start, code: 2463 });
                }
                next = parameter.right;
            }
        }
        left = add_expression(parser, Expression {
            kind: ExpressionKind.Arrow, token: first, left: if block_body { -1 } else { body },
            right: head, alternate: self_name, body: if block_body { body } else { -1 },
            type_start: start, type_end: end, async_function: async_function,
            hoisted_function: minimum == PRECEDENCE_FUNCTION_DECLARATION, generator: generator,
            generic_start: generic_start, generic_end: generic_end,
        });
        let next_operator = expression_operator(source, parser.current);
        let assignment = assignment_operator(source, next_operator);
        if !function_expression && block_body && terminator == ExpressionEnd.Statement &&
           !next_operator.line_break && assignment != 0 && assignment != '=' {
            recover_syntax(parser, "TS1005: ';' expected.");
            parser.current = next_operator;
            advance(parser, source);
            if parser.current.kind != TokenKind.End && !spells(source, parser.current, ";") &&
               !spells(source, parser.current, "}") && parse_expression(parser, source, 1, allow_in, terminator) < 0 {
                return -1;
            }
            return left;
        }
        if !function_expression && block_body && terminator == ExpressionEnd.Group { return left; }
        if !function_expression && block_body && (logical_operator(source, parser.current) != LogicalOperator.None ||
           spells(source, parser.current, "?")) {
            let conditional = spells(source, parser.current, "?");
            let message = if list_expression(terminator) { "TS1005: ',' expected." }
                          else { "TS1005: ';' expected." };
            recover_syntax(parser, message);
            advance(parser, source);
            if parse_expression(parser, source, 1, allow_in, terminator) < 0 { return -1; }
            if conditional && spells(source, parser.current, ":") {
                recover_syntax(parser, message);
                advance(parser, source);
                if parse_expression(parser, source, 1, allow_in, terminator) < 0 { return -1; }
            }
        }
        if (!function_expression && !missing_arrow) || minimum == PRECEDENCE_FUNCTION_DECLARATION { return left; }
    } else if spells(source, first, "class") {
        let start = parser.class_members.len;
        var name = first;
        if parser.current.kind == TokenKind.Identifier && !spells(source, parser.current, "extends") &&
           !spells(source, parser.current, "implements") {
            name = advance(parser, source);
            if parser.class_static_block { check_async_binding(parser, source, name); }
        }
        var declaration = Declaration {
            keyword: first, name: name, type_start: 0, type_end: 0, alias: false,
            exported: false, export_list: false, module_import: false,
            statement_start: start_position, starts_statement: true, ends_statement: true, initializer: -1,
            anonymous: name.start == first.start, local_class: true, decorators: decorators,
        };
        if !parse_class(parser, source, declaration) { return -1; }
        let class_index = store_local_class(parser, declaration, start);
        left = add_expression(parser, Expression { kind: ExpressionKind.Class, token: first, alternate: class_index });
    } else if spells(source, first, "<") {
        let shift = !parser.jsx_allowed && byte_at(source, first.end) == '<';
        if shift {
            parser.recovered.push(ParseIssue { start: first.start, message: "TS1109: Expression expected." });
        }
        if parser.jsx_allowed {
            left = parse_jsx(parser, source, first, false);
            if left < 0 { return -1; }
        } else if shift && terminator == ExpressionEnd.Variable && simple_shift_operand(source, parser.current.end) {
            // Leave the operator for binary parsing after the missing operand.
            parser.current = expression_operator(source, first);
            parser.current.line_break = false;
            left = add_expression(parser, Expression { kind: ExpressionKind.Leaf, token: first });
        } else {
            let start = parser.type_members.len;
            let is_const = spells(source, parser.current, "const");
            if is_const { advance(parser, source); }
            else if !parse_type_members(parser, source) {
                // In an incomplete import type inside an assertion, the
                // operand is missing at the end of the last consumed token.
                // At the same offset, retain the earlier options error only.
                if parser.current.kind == TokenKind.End && parser.error_start == parser.current.start &&
                   parser.error_message == "TS1005: '{' expected." && parser.previous_end < parser.error_start &&
                   byte_at(source, parser.previous_end - 1) == ',' {
                    parser.recovered.push(ParseIssue { start: parser.previous_end, message: "TS1109: Expression expected." });
                }
                return -1;
            }
            if type_list_close(parser, source) { advance(parser, source); }
            else if parser.current.kind == TokenKind.Identifier {
                // A type predicate is not a type here. The first identifier
                // after the asserted type starts the operand instead.
                recover_syntax(parser, "TS1005: '>' expected.");
            } else { return -1; }
            let end = parser.type_members.len;
            if spells(source, parser.current, ";") {
                recover_syntax(parser, "TS1109: Expression expected.");
                return add_expression(parser, Expression { kind: ExpressionKind.Leaf, token: first });
            }
            let operand = parse_expression(parser, source, PRECEDENCE_UNARY, allow_in);
            if operand < 0 { return -1; }
            left = add_expression(parser, Expression {
                kind: if is_const { ExpressionKind.ConstAssertion } else { ExpressionKind.TypeAssertion },
                token: first, left: operand, type_start: start, type_end: end,
            });
        }
    } else if spells(source, first, "[") {
        let starts_multiline = parser.current.line_break;
        var head = -1;
        var tail = -1;
        var comma_offset = -1;
        while parser.current.kind != TokenKind.End && !spells(source, parser.current, "]") {
            let token = parser.current;
            if spells(source, token, "}") || spells(source, token, ")") || spells(source, token, ";") {
                return syntax_error(parser, token.start, "TS1137: Expression or comma expected.");
            }
            var value = -1;
            if !spells(source, token, ",") {
                let spread = spells(source, token, "...");
                if spread { advance(parser, source); }
                let enclosing_array = parser.array_literal;
                parser.array_literal = true;
                value = if spread { parse_literal_spread(parser, source) } else { parse_expression(parser, source, 1) };
                parser.array_literal = enclosing_array;
                if value < 0 { return -1; }
            }
            let element = add_expression(parser, Expression {
                kind: ExpressionKind.ArrayElement, token: token, left: value,
            });
            if head < 0 { head = element; }
            else { parser.expressions[tail].right = element; }
            tail = element;
            if !spells(source, parser.current, ",") {
                if spells(source, parser.current, ":") && scan(source, parser.current.end).kind == TokenKind.Identifier {
                    recover_syntax(parser, "TS1005: ',' expected.");
                    advance(parser, source);
                    continue;
                }
                if parser.current.kind == TokenKind.Number || parser.current.kind == TokenKind.String ||
                   parser.current.kind == TokenKind.Identifier {
                    recover_syntax(parser, "TS1005: ',' expected.");
                    continue;
                }
                break;
            }
            let comma = advance(parser, source);
            if spells(source, parser.current, "]") { comma_offset = comma.start; }
        }
        let interrupted = terminator == ExpressionEnd.Variable && spells(source, parser.current, ";");
        if interrupted {
            recover_syntax(parser, "TS1005: ',' expected.");
        } else if !spells(source, parser.current, "]") {
            return syntax_error(parser, parser.current.start, if parser.current.kind == TokenKind.End {
                "TS1005: ']' expected."
            } else { "TS1005: ',' expected." });
        }
        let multiline = starts_multiline || parser.current.line_break;
        if !interrupted { advance(parser, source); }
        left = add_expression(parser, Expression {
            kind: ExpressionKind.Array, token: first, left: head,
            multiline: multiline, trailing_comma: comma_offset >= 0, trailing_comma_offset: comma_offset,
        });
    } else if spells(source, first, "{") {
        let starts_multiline = parser.current.line_break;
        var head = -1;
        var tail = -1;
        var comma_offset = -1;
        var object_spread = false;
        while !spells(source, parser.current, "}") && parser.current.kind != TokenKind.End {
            if spells(source, parser.current, ",") {
                recover_syntax(parser, "TS1136: Property assignment expected.");
                advance(parser, source);
                continue;
            }
            if spells(source, parser.current, "`") || spells(source, parser.current, ";") { break; }
            var name = advance(parser, source);
            let line_break = name.line_break;
            let first_modifier = name;
            var async_conflict = false;
            while !parser.current.line_break && (class_modifier(source, name) || spells(source, name, "declare")) &&
                  (parser.current.kind == TokenKind.Identifier || spells(source, parser.current, "[")) {
                // An async method is legal. Leave its prefix to the method parser.
                if spells(source, name, "async") && (spells(source, parser.current, "[") ||
                   object_method_follows(source, parser.current)) {
                    if spells(source, first_modifier, "declare") {
                        parser.grammar.push(GrammarIssue { start: name.start, first_name: name.start, code: 1040 });
                        async_conflict = true;
                    }
                    break;
                }
                if spells(source, name, "async") && spells(source, parser.current, "async") {
                    parser.grammar.push(GrammarIssue { start: parser.current.start, code: 1030 });
                    async_conflict = true;
                } else {
                    parser.grammar.push(GrammarIssue { start: name.start, code: 1042 });
                }
                name = advance(parser, source);
            }
            let modified = !async_conflict && first_modifier.start != name.start;
            var missing_bracket = false;
            var key = -1;
            var value = -1;
            var accessor: u8 = 0;
            var async_method = false;
            let async_prefix = spells(source, name, "async");
            let following = parser.current;
            if (spells(source, name, "get") || spells(source, name, "set") || async_prefix) &&
               (spells(source, following, "[") || (async_prefix && spells(source, following, "*")) ||
                ((following.kind == TokenKind.Identifier || following.kind == TokenKind.String ||
                  following.kind == TokenKind.Number) &&
                 (!async_prefix || object_method_follows(source, following)))) {
                async_method = async_prefix;
                if async_method && parser.current.line_break { return -1; }
                if !async_method { accessor = if spells(source, name, "get") { 'g' } else { 's' }; }
                name = advance(parser, source);
            }
            let generator = spells(source, name, "*");
            if generator {
                if !valid_method_name(source, parser.current) { return missing_identifier(parser, parser.current, name.end); }
                name = advance(parser, source);
            }
            name.line_break = line_break;
            if name.kind == TokenKind.Identifier && source[name.start] == '#' {
                parser.grammar.push(GrammarIssue { start: name.start, code: 18016 });
            }
            if spells(source, name, "...") {
                object_spread = true;
                value = parse_literal_spread(parser, source);
            } else {
                if spells(source, name, "[") {
                    key = parse_sequence(parser, source);
                    if key < 0 { return -1; }
                    if spells(source, parser.current, ":") {
                        missing_bracket = true;
                        recover_syntax(parser, "TS1005: ']' expected.");
                    } else if spells(source, parser.current, "]") { advance(parser, source); }
                    else { return -1; }
                } else if name.kind != TokenKind.Identifier && name.kind != TokenKind.String &&
                          name.kind != TokenKind.Number {
                    return -1;
                }
                if spells(source, parser.current, "?") {
                    parser.grammar.push(GrammarIssue { start: parser.current.start, code: 1162 });
                    advance(parser, source);
                } else if accessor == 0 && spells(source, parser.current, "!") {
                    parser.grammar.push(GrammarIssue { start: parser.current.start, code: 1255 });
                    advance(parser, source);
                }
                if spells(source, parser.current, "(") || spells(source, parser.current, "<") {
                    if modified {
                        let code = if spells(source, first_modifier, "readonly") { 1024 }
                                   else if spells(source, first_modifier, "abstract") { 1244 }
                                   else if accessor == 0 { 1184 } else { 0 };
                        if code != 0 { parser.grammar.push(GrammarIssue { start: first_modifier.start, code: code }); }
                    }
                    let start = parser.type_members.len;
                    var method = Declaration {
                        keyword: name, name: name, type_start: start, type_end: start,
                        alias: false, exported: false, export_list: false, module_import: false,
                        starts_statement: true, ends_statement: true, initializer: -1,
                        generator: generator, class_member: true, computed_key: key,
                        async_function: async_method, accessor: accessor,
                    };
                    if !parse_function(parser, source, method, false, true) { return -1; }
                    method.method_body = method_function_expression(parser, method);
                    let method_index = parser.local_classes.len;
                    parser.local_classes.push(method);
                    value = add_expression(parser, Expression {
                        kind: ExpressionKind.ObjectMethod, token: name, alternate: method_index,
                    });
                } else if missing_bracket {
                    advance(parser, source);
                    value = parse_expression(parser, source, 1);
                    if spells(source, parser.current, "]") {
                        recover_syntax(parser, if accessor != 0 { "TS1005: '{' expected." } else { "TS1005: ',' expected." });
                        advance(parser, source);
                        if spells(source, parser.current, ":") {
                            recover_syntax(parser, "TS1136: Property assignment expected.");
                            advance(parser, source);
                            continue;
                        }
                    }
                } else if accessor != 0 {
                    recover_syntax(parser, "TS1005: '(' expected.");
                    if spells(source, parser.current, ":") {
                        advance(parser, source);
                        value = parse_expression(parser, source, 1);
                    } else { value = add_expression(parser, Expression { kind: ExpressionKind.Leaf, token: name }); }
                } else if generator || async_method {
                    return syntax_error(parser, parser.current.start, "TS1005: '(' expected.");
                }
                else if spells(source, parser.current, ":") {
                    advance(parser, source);
                    // A statement keyword cannot start the value, but it can name the next property.
                    if statement_keyword(source, parser.current) {
                        recover_syntax(parser, "TS1109: Expression expected.");
                        continue;
                    }
                    value = parse_expression(parser, source, 1);
                } else if name.kind == TokenKind.Identifier && !reserved_binding_name(source, name) {
                    if parser.class_static_block && spells(source, name, "await") {
                        recover_syntax(parser, "TS1005: ':' expected.");
                    }
                    value = add_expression(parser, Expression { kind: ExpressionKind.Leaf, token: name });
                    value = parse_binding_default(parser, source, value, false);
                } else if spells(source, parser.current, ",") || spells(source, parser.current, "}") ||
                          spells(source, parser.current, ";") {
                    recover_syntax(parser, "TS1005: ':' expected.");
                    value = add_expression(parser, Expression { kind: ExpressionKind.Leaf, token: name });
                } else if parser.current.kind == TokenKind.Number || parser.current.kind == TokenKind.String ||
                          parser.current.kind == TokenKind.Identifier {
                    recover_syntax(parser, "TS1005: ':' expected.");
                    value = parse_expression(parser, source, 1);
                } else {
                    return syntax_error(parser, parser.current.start, "TS1005: ':' expected.");
                }
            }
            if value < 0 { return -1; }
            let member = add_expression(parser, Expression {
                kind: ExpressionKind.ObjectMember, token: name, left: value, alternate: key,
            });
            if head < 0 { head = member; }
            else { parser.expressions[tail].right = member; }
            tail = member;
            // A missing operand may leave a colon at the end of the value.
            // Resume the property list after that misplaced separator.
            if spells(source, parser.current, ":") && parser.recovered.len > 0 &&
               parser.recovered[parser.recovered.len - 1].start == parser.current.start {
                advance(parser, source);
                continue;
            }
            if spells(source, parser.current, ";") {
                if parser.current.line_break { break; }
                recover_syntax(parser, "TS1005: ',' expected.");
                advance(parser, source);
                continue;
            }
            if spells(source, parser.current, ".") {
                recover_syntax(parser, "TS1005: ',' expected.");
                advance(parser, source);
                if parser.current.kind != TokenKind.Identifier { recover_syntax(parser, "TS1003: Identifier expected."); }
                else if parse_expression(parser, source, 1) < 0 { return -1; }
                if spells(source, parser.current, ":") {
                    recover_syntax(parser, "TS1005: ',' expected.");
                    advance(parser, source);
                    continue;
                }
            }
            if !spells(source, parser.current, ",") {
                if parser.current.kind == TokenKind.Number || parser.current.kind == TokenKind.String ||
                   parser.current.kind == TokenKind.Identifier || spells(source, parser.current, "[") ||
                   spells(source, parser.current, "*") {
                    recover_syntax(parser, "TS1005: ',' expected.");
                    continue;
                }
                break;
            }
            let comma = advance(parser, source);
            if spells(source, parser.current, "}") { comma_offset = comma.start; }
        }
        let multiline = starts_multiline || parser.current.line_break;
        if spells(source, parser.current, ";") {
            recover_syntax(parser, if parser.current.line_break && head >= 0 { "TS1005: ',' expected." }
                           else { "TS1136: Property assignment expected." });
        } else if spells(source, parser.current, "`") {
            // End the object here so the postfix parser consumes the complete
            // template, including any substitutions, as a tagged expression.
            recover_syntax(parser, "TS1136: Property assignment expected.");
        } else if head >= 0 && (terminator == ExpressionEnd.Statement || terminator == ExpressionEnd.Variable) &&
                  spells(source, parser.current, "{") && scan_spells(source, parser.current.end, "}") {
            // An empty block cannot start another member. Leave both braces
            // for the enclosing statement list to recover.
            recover_syntax(parser, "TS1005: ',' expected.");
        } else if !spells(source, parser.current, "}") {
            return syntax_error(parser, parser.current.start, if parser.current.kind == TokenKind.End {
                "TS1005: '}' expected."
            } else { "TS1005: ',' expected." });
        } else { advance(parser, source); }
        left = add_expression(parser, Expression {
            kind: ExpressionKind.Object, token: first, left: head, object_spread: object_spread,
            multiline: multiline, trailing_comma: comma_offset >= 0, trailing_comma_offset: comma_offset,
        });
    } else if spells(source, first, "`") {
        left = parse_template(parser, source, first);
        if left < 0 { return -1; }
    } else if spells(source, first, "(") {
        let empty = spells(source, parser.current, ")");
        if empty { recover_syntax(parser, "TS1109: Expression expected."); }
        let inner = if empty { add_expression(parser, Expression { kind: ExpressionKind.Leaf, token: first }) }
                    else { parse_sequence(parser, source, ExpressionEnd.Group) };
        if inner < 0 { return -1; }
        if spells(source, parser.current, ")") {
            advance(parser, source);
        } else if spells(source, parser.current, "{") && parser.recovered.len > 0 &&
                  parser.recovered[parser.recovered.len - 1].start == first.start {
            // A group following a missing variable name can end at a block.
            recover_syntax(parser, "TS1005: ')' expected.");
        } else if minimum > 1 && terminator == ExpressionEnd.Variable && spells(source, parser.current, ":") {
            // A binary operand cannot be an unparenthesized arrow. Resume
            // the variable list at the closing parenthesis before the arrow.
            let arrow = token_after_parentheses(source, parser.current);
            if !spells(source, arrow, "=>") { return syntax_error(parser, parser.current.start, "TS1005: ')' expected."); }
            recover_syntax(parser, "TS1005: ')' expected.");
            while parser.current.start < arrow.start {
                if spells(source, parser.current, ")") && scan(source, parser.current.end).start == arrow.start {
                    recover_syntax(parser, "TS1005: ',' expected.");
                }
                advance(parser, source);
            }
        } else if parser.expressions[inner].kind == ExpressionKind.Arrow && parser.expressions[inner].body >= 0 &&
                  (binary_precedence(source, parser.current) > 0 || spells(source, parser.current, "?") ||
                   spells(source, parser.current, "as") || spells(source, parser.current, "satisfies")) {
            // Close the group before the operator so the outer expression
            // can still parse the right operand and its terminator.
            recover_syntax(parser, "TS1005: ')' expected.");
        } else {
            return syntax_error(parser, parser.current.start, "TS1005: ')' expected.");
        }
        left = add_expression(parser, Expression {
            kind: ExpressionKind.Group, token: first, left: inner,
        });
    } else if update_operator(source, first) {
        // A prefix update requires a left-hand-side expression. Keep a
        // following unary keyword available to start the next statement.
        let keyword = parser.current.kind == TokenKind.Identifier &&
                       (unary_operator(source, parser.current) ||
                        (spells(source, parser.current, "await") &&
                         (parser.await_allowed || (parser.top_level_await && !parser.namespace_body))));
        let operand = if keyword {
            recover_syntax(parser, "TS1109: Expression expected.");
            let missing = Token { kind: TokenKind.Identifier, start: first.end, end: first.end, line_break: false };
            add_expression(parser, Expression { kind: ExpressionKind.Leaf, token: missing })
        } else { parse_expression(parser, source, PRECEDENCE_UNARY) };
        if operand < 0 { return -1; }
        let nested .= parser.expressions[operand];
        if nested.kind == ExpressionKind.Update {
            if nested.prefix_update {
                parser.recovered.push(ParseIssue { start: nested.token.start, message: "TS1109: Expression expected." });
            } else { recover_update_operator(parser, source, nested.token, terminator); }
        }
        left = add_expression(parser, Expression {
            kind: ExpressionKind.Update, token: first, left: operand, prefix_update: true,
        });
    } else if parser.class_static_block && spells(source, first, "await") &&
              (parser.current.kind == TokenKind.End || spells(source, parser.current, ";") ||
               spells(source, parser.current, ",") || spells(source, parser.current, ")") ||
               spells(source, parser.current, "]") || spells(source, parser.current, "}")) {
        recover_syntax(parser, "TS1109: Expression expected.");
        return add_expression(parser, Expression { kind: ExpressionKind.Leaf, token: first });
    } else if unary_operator(source, first) || (minimum != PRECEDENCE_DECORATOR && spells(source, first, "await") &&
              (parser.await_allowed || unambiguous_await_operand(source, parser.current, allow_in) ||
               (((parser.top_level_await && !parser.namespace_body) || parser.class_static_block) &&
                await_operand_follows(source, parser.current)))) {
        if !parser.await_allowed && (!parser.top_level_await || parser.namespace_body) &&
           !parser.class_static_block && spells(source, first, "await") {
            if spells(source, parser.current, "in") || spells(source, parser.current, "instanceof") {
                recover_syntax(parser, "TS1109: Expression expected.");
                advance(parser, source);
            }
            parser.grammar.push(GrammarIssue { start: first.start, code: 1308 });
        }
        if parser.in_parameter_initializer && spells(source, first, "await") {
            parser.grammar.push(GrammarIssue { start: first.start, code: 2524 });
        }
        if spells(source, parser.current, ";") || (parser.in_parameter_initializer && spells(source, parser.current, "=>")) {
            recover_syntax(parser, "TS1109: Expression expected.");
            return add_expression(parser, Expression { kind: ExpressionKind.Leaf, token: first });
        }
        if !parser.await_allowed && parser.top_level_await && spells(source, first, "await") &&
           !unambiguous_await_operand(source, parser.current, true) { parser.ambiguous_await = true; }
        let operand = parse_expression(parser, source, PRECEDENCE_UNARY);
        if operand < 0 { return -1; }
        left = add_expression(parser, Expression {
            kind: ExpressionKind.Unary, token: first, left: operand,
            top_level_await: parser.top_level_await && !parser.namespace_body && spells(source, first, "await"),
        });
    } else if first.kind == TokenKind.Identifier || first.kind == TokenKind.String ||
              first.kind == TokenKind.Number || first.kind == TokenKind.BigInt || first.kind == TokenKind.RegExp {
        if first.kind == TokenKind.Number && first.end == parser.current.start &&
           (spells(source, parser.current, "e") || spells(source, parser.current, "E")) &&
           numeric_radix(source, first.start) == 10 {
            var end = parser.current.end;
            if byte_at(source, end) == '+' || byte_at(source, end) == '-' { end += 1; }
            parser.recovered.push(ParseIssue { start: end, message: "TS1124: Digit expected." });
            scan_next(parser, source, end);
        }
        if minimum != PRECEDENCE_CONSTRUCTOR_TARGET && spells(source, first, "super") && !spells(source, parser.current, "(") &&
           !spells(source, parser.current, "[") && !spells(source, parser.current, ".") &&
           !spells(source, parser.current, "<") {
            parser.recovered.push(ParseIssue { start: parser.current.start,
                message: "TS1034: 'super' must be followed by an argument list or member access." });
        }
        if spells(source, first, "import") {
            parser.has_import_expression = true;
            if !spells(source, parser.current, "(") && !spells(source, parser.current, ".") && !spells(source, parser.current, "<") {
                parser.recovered.push(ParseIssue { start: first.start, message: "TS1109: Expression expected." });
                if terminator == ExpressionEnd.Variable || terminator == ExpressionEnd.Statement {
                    // The keyword starts the next declaration.
                    parser.current = first;
                    return add_expression(parser, Expression { kind: ExpressionKind.Leaf, token: first });
                }
            }
        }
        left = add_expression(parser, Expression { kind: ExpressionKind.Leaf, token: first });
    } else {
        if first.kind == TokenKind.Invalid && first.end == first.start + 1 {
            return syntax_error(parser, first.start, "TS1127: Invalid character.");
        }
        if spells(source, first, ">") || spells(source, first, "=") ||
           spells(source, first, "||") || spells(source, first, "&&") || spells(source, first, "*") ||
           spells(source, first, ")") || spells(source, first, "]") ||
           spells(source, first, ";") || spells(source, first, "}") || spells(source, first, ",") {
            return syntax_error(parser, first.start, "TS1109: Expression expected.");
        }
        return -1;
    }
    loop {
        if minimum == PRECEDENCE_DECORATOR &&
           (spells(source, parser.current, "[") || spells(source, parser.current, "?.") ||
            spells(source, parser.current, "`") || spells(source, parser.current, "!") ||
            update_operator(source, parser.current)) { return left; }
        if minimum == PRECEDENCE_CONSTRUCTOR_TARGET &&
           (spells(source, parser.current, "(") || spells(source, parser.current, "?.") ||
            spells(source, parser.current, "<")) &&
           !constructing { return left; }
        let argument_start = parser.type_members.len;
        var type_arguments = 0;
        if spells(source, parser.current, "<") {
            let opening = parser.current;
            let module_await = parser.top_level_await && !parser.namespace_body && !parser.await_allowed &&
                               minimum != PRECEDENCE_DECORATOR && parser.expressions[left].kind == ExpressionKind.Leaf &&
                               spells(source, parser.expressions[left].token, "await");
            type_arguments = parse_call_type_arguments(parser, source, true, constructing, module_await && !heritage);
            // A direct super reference cannot be instantiated. Report this
            // during parsing, once the type argument lookahead has committed.
            if !constructing && parser.current.start != opening.start &&
               parser.expressions[left].kind == ExpressionKind.Leaf && spells(source, parser.expressions[left].token, "super") {
                // TypeScript 7.1 reports only the missing member access
                // before a tagged template. TS-Rust also reports TS2754.
                if !parser.typescript || !spells(source, parser.current, "`") {
                    parser.recovered.push(ParseIssue { start: parser.expressions[left].token.end,
                        message: "TS2754: 'super' may not use type arguments." });
                }
                if !spells(source, parser.current, "(") && !spells(source, parser.current, ".") &&
                   !spells(source, parser.current, "[") {
                    recover_syntax(parser, "TS1034: 'super' must be followed by an argument list or member access.");
                }
                continue;
            }
            if module_await && heritage && type_arguments > 0 {
                parser.module_await_issues.push(ParseIssue { start: parser.previous_end - 1, message: "TS1005: ',' expected." });
                if spells(source, parser.current, "(") {
                    let argument = scan(source, parser.current.end);
                    if spells(source, argument, ")") {
                        parser.module_await_issues.push(ParseIssue { start: argument.start, message: "TS1109: Expression expected." });
                    }
                }
            }
            if !constructing && type_arguments > 0 && type_arguments_followed_by_expression_end(source, parser.current) {
                if spells(source, parser.current, ".") || (spells(source, parser.current, "?.") &&
                   scan(source, parser.current.end).kind == TokenKind.Identifier) {
                    parser.recovered.push(ParseIssue { start: opening.start,
                        message: "TS1477: An instantiation expression cannot be followed by a property access." });
                }
                left = add_expression(parser, Expression {
                    kind: ExpressionKind.Instantiation, token: opening, left: left,
                    type_start: argument_start, type_end: parser.type_members.len, type_arguments: type_arguments,
                });
                continue;
            }
        }
        if constructing && !spells(source, parser.current, "(") && !spells(source, parser.current, "`") {
            if spells(source, parser.current, "?.") && constructor_end > constructor_start {
                parser.recovered.push(ParseIssue { start: parser.current.start,
                    message: "TS1209: Invalid optional chain from new expression. Did you mean to call '",
                    constructor_target: source[constructor_start..constructor_end] });
            }
            left = add_expression(parser, Expression {
                kind: ExpressionKind.Call, token: first, left: left, alternate: 0, construct: true, bare_constructor: true,
                type_start: argument_start, type_end: parser.type_members.len, type_arguments: type_arguments,
            });
            constructing = false;
            type_arguments = 0;
        }
        if !parser.current.line_break && spells(source, parser.current, "!") {
            let assertion = advance(parser, source);
            typescript_only(parser, expression_start(parser.expressions, left),
                            "TS8013: Non-null assertions can only be used in TypeScript files.");
            left = add_expression(parser, Expression {
                kind: ExpressionKind.NonNullAssertion, token: assertion, left: left,
            });
            continue;
        }
        let optional = spells(source, parser.current, "?.");
        let separator_end = parser.current.end;
        var missing_open = false;
        if optional { advance(parser, source); }
        if optional && spells(source, parser.current, "<") {
            type_arguments = parse_call_type_arguments(parser, source, true);
            if type_arguments > 0 && !spells(source, parser.current, "(") && !spells(source, parser.current, "`") {
                // Optional type arguments start a call. Recover the argument
                // list unless the surrounding expression already ended.
                recover_syntax(parser, "TS1005: '(' expected.");
                if parser.current.kind == TokenKind.End || spells(source, parser.current, ";") ||
                   spells(source, parser.current, "]") {
                    return left;
                }
                missing_open = true;
                if spells(source, parser.current, ".") || spells(source, parser.current, "?.") ||
                   spells(source, parser.current, "}") || binary_precedence(source, parser.current) > 0 {
                    advance(parser, source);
                }
            }
        }
        let argument_end = parser.type_members.len;
        if spells(source, parser.current, "`") {
            let opening = advance(parser, source);
            let template = parse_template(parser, source, opening, true);
            if template < 0 { return -1; }
            mark_indirect_call(parser, source, left);
            left = add_expression(parser, Expression {
                kind: ExpressionKind.TaggedTemplate, token: opening, left: left, right: template,
                optional: optional, type_start: argument_start, type_end: argument_end, type_arguments: type_arguments,
            });
            continue;
        }
        if spells(source, parser.current, "[") {
            let open = advance(parser, source);
            if spells(source, parser.current, "]") {
                parser.recovered.push(ParseIssue { start: open.end,
                    message: "TS1011: An element access expression should take an argument." });
                advance(parser, source);
                continue;
            }
            let key = parse_sequence(parser, source);
            if key < 0 || !spells(source, parser.current, "]") { return -1; }
            advance(parser, source);
            left = add_expression(parser, Expression {
                kind: ExpressionKind.Element, token: open, left: left, right: key, optional: optional,
            });
            continue;
        }
        if !missing_open && (spells(source, parser.current, ".") || (optional && !spells(source, parser.current, "("))) {
            if !optional { advance(parser, source); }
            // Leave a declaration on the next line for the statement parser.
            if parser.current.line_break && declaration_after_dot(source, parser.current, scan(source, parser.current.end)) {
                parser.recovered.push(ParseIssue { start: separator_end, message: "TS1003: Identifier expected." });
                return left;
            }
            let name = advance(parser, source);
            if name.kind != TokenKind.Identifier { return missing_identifier(parser, name, separator_end); }
            // A plain dot can continue an optional receiver chain. Grouping
            // ends that chain, even if the inner expression uses '?.'.
            if source[name.start] == '#' && (optional || optional_assignment_target(parser.expressions, left)) {
                parser.recovered.push(ParseIssue { start: name.start,
                    message: "TS18030: An optional chain cannot contain private identifiers." });
            }
            if !optional && parser.expressions[left].kind == ExpressionKind.Leaf &&
               spells(source, parser.expressions[left].token, "import") {
                if spells(source, name, "meta") { parser.has_import_meta = true; }
                if spells(source, name, "defer") {
                    // A deferred call has the same type as the ordinary dynamic import.
                    if !spells(source, parser.current, "(") {
                        recover_syntax(parser, "TS1005: '(' expected.");
                        return left;
                    }
                    parser.grammar.push(GrammarIssue { start: parser.expressions[left].token.start, code: 18060 });
                    continue;
                }
            }
            left = add_expression(parser, Expression {
                kind: ExpressionKind.Property, token: name, left: left, optional: optional,
            });
            continue;
        }
        if missing_open || spells(source, parser.current, "(") {
            let open = if missing_open { parser.current } else { advance(parser, source) };
            var head = -1;
            var tail = -1;
            var count = 0;
            var spread_arguments = false;
            var comma_offset = -1;
            while !spells(source, parser.current, ")") {
                if recover_invalid_character(parser, source) { continue; }
                let start = parser.current;
                if spells(source, start, ",") {
                    recover_syntax(parser, "TS1135: Argument expression expected.");
                    if parser.array_literal && terminator != ExpressionEnd.Argument { return left; }
                    advance(parser, source);
                    continue;
                }
                if spells(source, start, "}") || spells(source, start, "]") {
                    if spells(source, start, "]") && !parser.array_literal {
                        return syntax_error(parser, start.start, "TS1135: Argument expression expected.");
                    }
                    // Let the enclosing block, object or array consume its delimiter.
                    recover_syntax(parser, "TS1135: Argument expression expected.");
                    return left;
                }
                if statement_keyword(source, start) {
                    if spells(source, start, "var") {
                        // Resume at the declaration instead of consuming it as an argument.
                        recover_syntax(parser, "TS1135: Argument expression expected.");
                        return left;
                    }
                    return syntax_error(parser, start.start, "TS1135: Argument expression expected.");
                }
                if spells(source, start, ";") || start.kind == TokenKind.End {
                    return syntax_error(parser, start.start, "TS1005: ')' expected.");
                }
                if spells(source, start, "...") {
                    advance(parser, source);
                    spread_arguments = true;
                }
                let argument = parse_expression(parser, source, 1, true, ExpressionEnd.Argument);
                if argument < 0 { return -1; }
                let next = add_expression(parser, Expression {
                    kind: ExpressionKind.Argument, token: start, left: argument,
                });
                if head < 0 { head = next; }
                else { parser.expressions[tail].right = next; }
                tail = next;
                count += 1;
                let invalid = recover_invalid_character(parser, source);
                if invalid { while recover_invalid_character(parser, source) {} }
                if statement_keyword(source, parser.current) { break; }
                if parser.current.kind == TokenKind.Identifier || parser.current.kind == TokenKind.Number ||
                   parser.current.kind == TokenKind.String || spells(source, parser.current, "{") {
                    if !invalid { recover_syntax(parser, "TS1005: ',' expected."); }
                    continue;
                }
                if spells(source, parser.current, "=>") ||
                   (spells(source, parser.current, ":") && scan(source, parser.current.end).kind == TokenKind.Identifier) {
                    recover_syntax(parser, "TS1005: ',' expected.");
                    advance(parser, source);
                    continue;
                }
                if !spells(source, parser.current, ",") { break; }
                let comma = advance(parser, source);
                if spells(source, parser.current, ")") { comma_offset = comma.start; }
            }
            if !spells(source, parser.current, ")") {
                if spells(source, parser.current, "}") || (parser.array_literal && spells(source, parser.current, "]")) {
                    recover_syntax(parser, "TS1005: ',' expected.");
                    return left;
                }
                return syntax_error(parser, parser.current.start, if parser.current.kind == TokenKind.End ||
                    spells(source, parser.current, ";") {
                    "TS1005: ')' expected."
                } else { "TS1005: ',' expected." });
            }
            advance(parser, source);
            if !constructing { mark_indirect_call(parser, source, left); }
            left = add_expression(parser, Expression {
                kind: ExpressionKind.Call, token: if constructing { first } else { open }, left: left, right: head,
                alternate: count, optional: optional, type_start: argument_start, type_end: argument_end,
                type_arguments: type_arguments, construct: constructing, spread_arguments: spread_arguments,
                trailing_comma_offset: comma_offset,
            });
            constructing = false;
            continue;
        }
        if minimum <= PRECEDENCE_RELATIONAL && !parser.current.line_break &&
           (spells(source, parser.current, "as") || spells(source, parser.current, "satisfies")) {
            let assertion = advance(parser, source);
            let satisfies = spells(source, assertion, "satisfies");
            let is_const = !satisfies && spells(source, parser.current, "const");
            typescript_only(parser, parser.current.start, if satisfies {
                "TS8037: Type satisfaction expressions can only be used in TypeScript files."
            } else { "TS8016: Type assertion expressions can only be used in TypeScript files." });
            let start = parser.type_members.len;
            if is_const { advance(parser, source); }
            else if !parse_type_members(parser, source) { return -1; }
            let kind = if satisfies { ExpressionKind.Satisfies }
                       else if is_const { ExpressionKind.ConstAssertion } else { ExpressionKind.TypeAssertion };
            left = add_expression(parser, Expression {
                kind: kind,
                token: assertion, left: left, type_start: start, type_end: parser.type_members.len,
            });
            continue;
        }
        if !parser.current.line_break && update_operator(source, parser.current) {
            let operator = advance(parser, source);
            if parser.expressions[left].kind == ExpressionKind.Update { recover_update_operator(parser, source, operator, terminator); }
            left = add_expression(parser, Expression { kind: ExpressionKind.Update, token: operator, left: left });
            if recover_postfix_property(parser, source, terminator) { return left; }
            // An ungrouped postfix update cannot be the receiver of an
            // element access. Leave the bracket for the next statement or
            // computed member, including enum separator recovery.
            if parser.current.line_break && spells(source, parser.current, "[") { return left; }
            continue;
        }
        let candidate = expression_operator(source, parser.current);
        if !allow_in && spells(source, candidate, "in") { return left; }
        let precedence = binary_precedence(source, candidate);
        if precedence < minimum {
            if minimum != 1 { return left; }
            if assignment_operator(source, candidate) != 0 {
                parser.current = candidate;
                let operator = advance(parser, source);
                parser.colon_ends_expression = colon_ends;
                let right = parse_expression(parser, source, 1, allow_in, terminator);
                if right < 0 { return -1; }
                parser.has_flow = true;
                return add_expression(parser, Expression {
                    kind: ExpressionKind.Assignment, token: operator, left: left, right: right,
                });
            }
            if !spells(source, parser.current, "?") { return left; }
            let question = advance(parser, source);
            parser.has_flow = true;
            if literal_separator(source, parser.current) {
                recover_syntax(parser, "TS1109: Expression expected.");
                return left;
            }
            if spells(source, parser.current, ":") {
                recover_syntax(parser, "TS1109: Expression expected.");
                advance(parser, source);
                return parse_expression(parser, source, 1, allow_in);
            }
            parser.colon_ends_expression = true;
            let consequent = parse_expression(parser, source, 1);
            if consequent < 0 { return -1; }
            if !spells(source, parser.current, ":") {
                if parser.expressions[consequent].kind != ExpressionKind.Jsx &&
                   !literal_separator(source, parser.current) && !spells(source, parser.current, ")") { return -1; }
                recover_syntax(parser, "TS1005: ':' expected.");
                return left;
            }
            advance(parser, source);
            if literal_separator(source, parser.current) {
                recover_syntax(parser, "TS1109: Expression expected.");
                return left;
            }
            parser.colon_ends_expression = colon_ends;
            let alternate = parse_expression(parser, source, 1, allow_in);
            if alternate < 0 { return -1; }
            return add_expression(parser, Expression {
                kind: ExpressionKind.Conditional, token: question, left: left,
                right: consequent, alternate: alternate,
            });
        }
        parser.current = candidate;
        let operator = advance(parser, source);
        if logical_operator(source, operator) != LogicalOperator.None { parser.has_flow = true; }
        if precedence == PRECEDENCE_EXPONENT { parser.has_exponent = true; }
        let right_minimum = if precedence == PRECEDENCE_EXPONENT { precedence } else { precedence + 1 };
        // A stray assignment operator cannot begin the right operand.
        // Consume it so we can still parse the value and enclosing group.
        if spells(source, parser.current, "=") {
            recover_syntax(parser, "TS1109: Expression expected.");
            advance(parser, source);
        }
        // A statement keyword cannot supply the missing operand. Leave it
        // for the next statement, just as we leave delimiters for the caller.
        if statement_keyword(source, parser.current) || spells(source, parser.current, ":") ||
           spells(source, parser.current, ",") || spells(source, parser.current, ";") ||
           spells(source, parser.current, ")") || spells(source, parser.current, "]") || spells(source, parser.current, "}") {
            recover_syntax(parser, "TS1109: Expression expected.");
            return left;
        }
        let end = if terminator == ExpressionEnd.Variable && spells(source, parser.current, "(") {
            ExpressionEnd.Variable
        } else { ExpressionEnd.Statement };
        let right = parse_expression(parser, source, right_minimum, allow_in, end);
        if right < 0 { return -1; }
        left = add_expression(parser, Expression {
            kind: ExpressionKind.Binary, token: operator, left: left, right: right,
        });
    }
}

fn declaration_after_dot(source: const u8[:], name: Token, next: Token) -> bool {
    return name.line_break && !next.line_break && next.kind == TokenKind.Identifier &&
           (spells(source, name, "var") || spells(source, name, "let") || spells(source, name, "const") ||
            spells(source, name, "function") || spells(source, name, "namespace") || spells(source, name, "class") ||
            spells(source, name, "enum") || spells(source, name, "interface"));
}

fn parse_type_property(parser: Parser&, source: const u8[:]) -> bool {
    let dot = advance(parser, source);
    let property = advance(parser, source);
    if declaration_after_dot(source, property, parser.current) {
        syntax_error(parser, dot.end, "TS1003: Identifier expected.");
        return false;
    }
    if property.kind != TokenKind.Identifier {
        missing_identifier(parser, property, dot.end);
        return false;
    }
    parser.type_members.push(TypeSyntax { kind: TypeSyntaxKind.QueryProperty, token: property });
    return true;
}

enum TypeContext { Other, Alias, Variable, Parameter, Argument, Property, Field }

fn keyword_type(source: const u8[:], token: Token) -> bool {
    return primitive_type(source, token) != TYPE_UNKNOWN || spells(source, token, "object") ||
           spells(source, token, "symbol") || spells(source, token, "any") || spells(source, token, "unknown") ||
           spells(source, token, "this") ||
           spells(source, token, "true") || spells(source, token, "false");
}

fn check_type_declaration_name(parser: Parser&, source: const u8[:], name: Token, code: i64) {
    if parser.class_static_block && (code == 2457 || code == 2427) && spells(source, name, "await") {
        parser.recovered.push(ParseIssue { start: name.start, message: "", grammar_code: code });
        return;
    }
    if !keyword_type(source, name) { return; }
    // These reserved words also start expressions. A following brace starts
    // a new statement in recovery, except when it is the operand of void.
    let unary = spells(source, name, "void");
    let reserved = unary || spells(source, name, "true") || spells(source, name, "false") ||
                   spells(source, name, "null") || spells(source, name, "this");
    if reserved && code == 2368 {
        parser.recovered.push(ParseIssue { start: name.start, message: "TS1139: Type parameter declaration expected." });
        return;
    }
    if reserved {
        let error = if code == 2414 { 1005 } else if code == 2431 { 1359 } else { 2427 };
        parser.recovered.push(ParseIssue { start: name.start, message: "", grammar_code: if code == 2457 { code } else { error } });
        if unary && code == 2457 && spells(source, parser.current, "=") {
            recover_syntax(parser, "TS1109: Expression expected.");
        } else if !unary && !parser.current.line_break && spells(source, parser.current, "{") {
            recover_syntax(parser, "TS1005: ';' expected.");
        }
        return;
    }
    parser.grammar.push(GrammarIssue { start: name.start, code: code });
}

// A keyword ends the type. The following angle brackets start a misplaced
// assertion, with a different missing delimiter in each enclosing list.
recursive fn recover_keyword_arguments(parser: Parser&, source: const u8[:], context: TypeContext) -> bool {
    if context == TypeContext.Alias {
        if !parser.current.line_break { recover_syntax(parser, "TS1005: ';' expected."); }
    } else if context == TypeContext.Argument { recover_syntax(parser, "TS1005: '>' expected."); }
    else { recover_syntax(parser, "TS1005: ',' expected."); }
    advance(parser, source);
    if type_list_close(parser, source) { recover_syntax(parser, "TS1110: Type expected."); }
    else {
        if !parse_type_members(parser, source) { return false; }
        if !type_list_close(parser, source) {
            recover_syntax(parser, "TS1005: '>' expected.");
            while spells(source, parser.current, ",") {
                advance(parser, source);
                if !parse_type_members(parser, source) { return false; }
            }
            if !type_list_close(parser, source) { return true; }
        }
    }
    if context == TypeContext.Parameter { recover_syntax(parser, "TS1005: ',' expected."); }
    let close = advance(parser, source);
    if context == TypeContext.Argument && type_list_close(parser, source) {
        recover_syntax(parser, "TS1109: Expression expected.");
        let next = scan(source, parser.current.end);
        if next.kind == TokenKind.End || spells(source, next, ";") {
            let start = if next.kind == TokenKind.End { parser.current.end } else { next.start };
            parser.recovered.push(ParseIssue { start: start, message: "TS1109: Expression expected." });
        }
    } else if parser.current.kind == TokenKind.End {
        parser.recovered.push(ParseIssue { start: close.end, message: "TS1109: Expression expected." });
    } else if spells(source, parser.current, ";") ||
              spells(source, parser.current, ")") || spells(source, parser.current, "=") ||
              spells(source, parser.current, "|") || spells(source, parser.current, "&") {
        recover_syntax(parser, "TS1109: Expression expected.");
    } else if context == TypeContext.Alias && parser.current.kind == TokenKind.Identifier && !parser.current.line_break {
        advance(parser, source);
    }
    return true;
}

// A unique symbol can be the entire declared type (including parentheses).
// Nested occurrences in unions, type arguments and signatures keep TS1335.
recursive fn parse_declared_type(parser: Parser&, source: const u8[:], name: Token, unique_error: i64,
                                 context: TypeContext = TypeContext.Other) -> bool {
    let before = parser.grammar.len;
    var first = parser.type_members.len;
    if !parse_type_members(parser, source, true, context) { return false; }
    if parser.grammar.len != before + 1 || parser.grammar[before].code != 1335 { return true; }
    let end = parser.type_members.len;
    while first < end && parser.type_members[first].kind == TypeSyntaxKind.Group &&
          parser.type_members[first].base_end == end && !parser.type_members[first].keyof { first += 1; }
    if first + 1 != end || parser.type_members[first].keyof ||
       !spells(source, parser.type_members[first].token, "symbol") { return true; }
    if unique_error == 0 {
        parser.type_members[first].unique_symbol = true;
        parser.grammar.resize(before, GrammarIssue { start: 0, code: 0 });
    } else {
        parser.grammar[before].code = unique_error;
        if unique_error != 1333 { parser.grammar[before].start = name.start; }
    }
    return true;
}

// A question mark before an expression may belong to a conditional after
// an 'as' or 'satisfies' type. Only take it at an unambiguous type boundary.
fn trailing_type_question(source: const u8[:], question: Token) -> bool {
    let next = scan(source, question.end);
    return next.kind == TokenKind.End || spells(source, next, ";") || spells(source, next, ",") ||
           spells(source, next, ")") || spells(source, next, "}") || spells(source, next, "]") ||
           spells(source, next, "=") || spells(source, next, "=>") || spells(source, next, ":") ||
           byte_at(source, next.start) == '>';
}

// A query expects an entity name. Consume an invalid expression as one
// unit so the following type or variable declaration can still be parsed.
fn recover_query_target(parser: Parser&, source: const u8[:], context: TypeContext) -> bool {
    let token = parser.current;
    let named = token.kind == TokenKind.Identifier;
    let variable = context == TypeContext.Variable;
    if !named {
        recover_syntax(parser, "TS1003: Identifier expected.");
        if token.kind == TokenKind.End || spells(source, token, ";") || spells(source, token, ",") ||
           spells(source, token, ")") || spells(source, token, "}") || spells(source, token, "]") { return true; }
        if spells(source, token, "/") {
            let end = regexp_end(source, token.start);
            if end < 0 { return false; }
            scan_next(parser, source, end);
            return true;
        }
    } else {
        advance(parser, source);
        if !variable || parser.current.line_break { return true; }
        if parser.current.kind == TokenKind.Identifier &&
           (spells(source, token, "function") || spells(source, token, "class") || spells(source, token, "new")) {
            recover_syntax(parser, "TS1005: ',' expected.");
            advance(parser, source);
        }
        if spells(source, parser.current, "?.") {
            recover_syntax(parser, "TS1005: ',' expected.");
            advance(parser, source);
            if parser.current.kind == TokenKind.Identifier { advance(parser, source); }
        }
        if !spells(source, parser.current, "(") && !spells(source, parser.current, "{") { return true; }
        recover_syntax(parser, "TS1005: ',' expected.");
    }
    let start = advance(parser, source);
    if spells(source, start, "(") {
        let empty = spells(source, parser.current, ")");
        let close = parser.current;
        if signature_binding_end(parser, source, ')') < 0 { return false; }
        let annotation = spells(source, parser.current, ":");
        if annotation {
            advance(parser, source);
            if parser.current.kind == TokenKind.Identifier { advance(parser, source); }
        }
        if spells(source, parser.current, "=>") {
            advance(parser, source);
            if parser.current.kind == TokenKind.Identifier { advance(parser, source); }
        } else if spells(source, parser.current, "{") || annotation {
            recover_syntax(parser, "TS1005: '=>' expected.");
            if spells(source, parser.current, "{") {
                advance(parser, source);
                return signature_binding_end(parser, source, '}') >= 0;
            }
        } else if empty {
            parser.recovered.push(ParseIssue { start: close.start, message: "TS1109: Expression expected." });
        }
    } else if spells(source, start, "{") || spells(source, start, "[") {
        return signature_binding_end(parser, source, if spells(source, start, "{") { '}' } else { ']' }) >= 0;
    } else if spells(source, start, "-") || spells(source, start, "+") {
        if parser.current.kind == TokenKind.Number || parser.current.kind == TokenKind.BigInt { advance(parser, source); }
    }
    return true;
}

fn parse_type_argument(parser: Parser&, source: const u8[:], context: TypeContext) -> bool {
    if spells(source, parser.current, "?") &&
       (scan_spells(source, parser.current.end, ">") || scan_spells(source, parser.current.end, ",")) {
        let token = advance(parser, source);
        recover_syntax(parser, "TS1110: Type expected.");
        let end = parser.type_members.len + 1;
        parser.type_members.push(TypeSyntax { kind: TypeSyntaxKind.ImplicitAny, token: token, base_end: end, end: end });
        return true;
    }
    return parse_type_members(parser, source, true, context);
}

fn starts_assertion_predicate(source: const u8[:], token: Token, next: Token) -> bool {
    return spells(source, token, "asserts") && next.kind == TokenKind.Identifier &&
           !next.line_break && !spells(source, next, "is");
}

// A private identifier cannot start an index type. The parser expects the
// array suffix to close before the name, then resumes in the enclosing list.
fn recover_private_type_index(parser: Parser&, source: const u8[:], context: TypeContext) {
    let variable = context == TypeContext.Variable;
    recover_syntax(parser, if variable { "TS1005: ',' expected." }
                           else if context == TypeContext.Parameter { "TS1005: ')' expected." }
                           else { "TS1005: ';' expected." });
    let next = scan(source, parser.current.end);
    if variable && (spells(source, next, "=") || spells(source, next, ",")) {
        parser.recovered.push(ParseIssue { start: next.start, message: "TS1134: Variable declaration expected." });
        if spells(source, next, ",") { return; }
        let value = scan(source, next.end);
        if value.kind == TokenKind.Identifier {
            if reserved_binding_name(source, value) {
                parser.recovered.push(ParseIssue { start: value.start, message: "TS1389: '", reserved_end: value.end });
            } else {
                let after = scan(source, value.end);
                if spells(source, after, "(") || spells(source, after, ".") {
                    parser.recovered.push(ParseIssue { start: after.start, message: "TS1005: ',' expected." });
                    let end = scan(source, after.end);
                    if spells(source, end, ")") {
                        parser.recovered.push(ParseIssue { start: end.start, message: "TS1109: Expression expected." });
                    }
                }
            }
        } else if !spells(source, value, "{") && !spells(source, value, "[") && value.kind != TokenKind.End {
            parser.recovered.push(ParseIssue { start: value.start, message: "TS1134: Variable declaration expected." });
        }
    } else if context == TypeContext.Field && spells(source, next, "=") {
        parser.recovered.push(ParseIssue { start: next.start, message: "TS1068: Unexpected token. A constructor, method, accessor, or property was expected." });
    } else if context == TypeContext.Parameter && spells(source, next, ")") {
        parser.recovered.push(ParseIssue { start: next.start, message: "TS1128: Declaration or statement expected." });
    } else if context == TypeContext.Property {
        let end = if spells(source, next, ";") { scan(source, next.end) } else { next };
        if spells(source, end, "}") {
            parser.recovered.push(ParseIssue { start: end.start, message: "TS1128: Declaration or statement expected." });
        }
    }
}

fn recover_bare_callable(parser: Parser&, start: i64, separator: u8, constructor: bool) {
    let message = if separator == '&' {
        if constructor { "TS1388: Constructor type notation must be parenthesized when used in an intersection type." }
        else { "TS1387: Function type notation must be parenthesized when used in an intersection type." }
    } else {
        if constructor { "TS1386: Constructor type notation must be parenthesized when used in a union type." }
        else { "TS1385: Function type notation must be parenthesized when used in a union type." }
    };
    parser.recovered.push(ParseIssue { start: start, message: message });
}

// Only an unqualified intrinsic at the start of an alias RHS is a
// keyword. Parentheses and nested references use ordinary name lookup.
recursive fn parse_alias_rhs(parser: Parser&, source: const u8[:]) -> bool {
    let first = parser.type_members.len;
    let keyword = spells(source, parser.current, "intrinsic");
    if keyword {
        let next = scan(source, parser.current.end);
        if spells(source, next, "|") || spells(source, next, "&") ||
           (!next.line_break && (spells(source, next, "[") || spells(source, next, "extends"))) {
            parser.recovered.push(ParseIssue { start: next.start,
                message: if next.line_break { "TS1109: Expression expected." } else { "TS1005: ';' expected." } });
        }
    }
    if !parse_type_members(parser, source, true, TypeContext.Alias) { return false; }
    if keyword && parser.type_members.len == first + 1 && parser.type_members[first].kind == TypeSyntaxKind.Name {
        parser.type_members[first].kind = TypeSyntaxKind.Intrinsic;
    }
    return true;
}

recursive fn parse_type_members(parser: Parser&, source: const u8[:], allow_conditional: bool = true,
                               context: TypeContext = TypeContext.Other, heritage: bool = false,
                               tuple_element: bool = false) -> bool {
    // Outside a return type only 'this is' and 'asserts' introduce predicates.
    // Keep the predicate node so the checker still sees its result and asserted type.
    if parser.current.kind == TokenKind.Identifier &&
       (spells(source, parser.current, "this") || spells(source, parser.current, "asserts")) {
        let next = scan(source, parser.current.end);
        if (spells(source, parser.current, "this") && !next.line_break && spells(source, next, "is")) ||
           starts_assertion_predicate(source, parser.current, next) {
            parser.grammar.push(GrammarIssue { start: parser.current.start, code: 1228 });
            return parse_return_type(parser, source);
        }
    }
    // A leading separator also requires parentheses, but does not join
    // the first member to a preceding node in the type arena.
    var separator: u8 = 0;
    if spells(source, parser.current, "|") || spells(source, parser.current, "&") {
        separator = source[parser.current.start];
        advance(parser, source);
    }
    let first_type = parser.type_members.len;
    loop {
        if spells(source, parser.current, "*=") { parser.current.end = parser.current.start + 1; }
        // The callable's diagnostic span includes all trivia after the separator.
        let full_start = parser.previous_end;
        var member = advance(parser, source);
        let start = member.start;
        var prefix: i32 = -1;
        while spells(source, member, "?") || spells(source, member, "!") || spells(source, member, "??") {
            if prefix < 0 { prefix = member.start as! i32; }
            member = advance(parser, source);
            if spells(source, member, "|") || spells(source, member, "&") {
                syntax_error(parser, member.start, "TS1110: Type expected.");
                return false;
            }
        }
        if spells(source, member, ")") || spells(source, member, ",") || spells(source, member, ";") ||
           member.kind == TokenKind.End {
            syntax_error(parser, member.start, "TS1110: Type expected.");
            return false;
        }
        var keyof = false;
        // A readonly operator applied to another operator cannot directly
        // qualify a tuple or array. Leave the innermost operator to the checker.
        loop {
            if spells(source, member, "keyof") {
                keyof = true;
            } else if spells(source, member, "readonly") && (spells(source, parser.current, "readonly") ||
                      spells(source, parser.current, "keyof") || spells(source, parser.current, "unique")) {
                parser.grammar.push(GrammarIssue { start: member.start, code: 1354 });
            } else { break; }
            member = advance(parser, source);
        }
        let unique = spells(source, member, "unique");
        var valid_symbol = false;
        if unique {
            if parser.current.kind != TokenKind.Identifier && !spells(source, parser.current, "(") {
                syntax_error(parser, parser.current.start, "TS1110: Type expected.");
                return false;
            }
            let next = scan(source, parser.current.end);
            valid_symbol = spells(source, parser.current, "symbol") && !spells(source, next, ".") &&
                           (next.line_break || !spells(source, next, "["));
            if valid_symbol { parser.grammar.push(GrammarIssue { start: member.start, code: 1335 }); }
            else { parser.grammar.push(GrammarIssue { start: parser.current.start, code: 1005, first_name: member.start }); }
            member = advance(parser, source);
        }
        if spells(source, member, "-") {
            let minus = member;
            member = advance(parser, source);
            if member.kind != TokenKind.Number && member.kind != TokenKind.BigInt { return false; }
            member.start = minus.start;
        }
        let abstract_constructor = spells(source, member, "abstract") && spells(source, parser.current, "new");
        if abstract_constructor { member = advance(parser, source); }
        let readonly_start = member.start;
        let readonly_array = spells(source, member, "readonly") &&
                             (parser.current.kind == TokenKind.Identifier || spells(source, parser.current, "(") ||
                              spells(source, parser.current, "{"));
        if readonly_array { member = advance(parser, source); }
        let index = parser.type_members.len;
        parser.type_members.push(TypeSyntax {
            kind: TypeSyntaxKind.Name, token: member, keyof: keyof, intersection: separator == '&' && index != first_type,
            invalid_unique: unique && !valid_symbol,
            readonly_start: if readonly_array { readonly_start } else { -1 },
            abstract_constructor: abstract_constructor,
            jsdoc_prefix: prefix,
        });
        if spells(source, member, "infer") && parser.current.kind == TokenKind.Identifier {
            let name = advance(parser, source);
            parser.type_members[index].kind = TypeSyntaxKind.Infer;
            parser.type_members.push(TypeSyntax { kind: TypeSyntaxKind.TypeParameter, token: name,
                                                  base_end: index + 2, end: index + 2 });
            if spells(source, parser.current, "extends") {
                let extends_token = parser.current;
                let constraint_start = parser.type_members.len;
                advance(parser, source);
                if !parse_type_members(parser, source, false) { return false; }
                // With a following question mark, this extends belongs to the
                // conditional type. The constraint is parsed with that branch.
                if allow_conditional && spells(source, parser.current, "?") {
                    parser.type_members.resize(constraint_start, TypeSyntax { kind: TypeSyntaxKind.Name, token: name });
                    parser.current = extends_token;
                }
            }
        } else if spells(source, member, "`") {
            parser.type_members[index].kind = TypeSyntaxKind.Template;
            var at = member.end;
            loop {
                let delimiter = template_delimiter(source, at);
                if delimiter < 0 {
                    syntax_error(parser, source.len, "TS1160: Unterminated template literal.");
                    return false;
                }
                if source[delimiter] == '`' {
                    scan_next(parser, source, delimiter + 1);
                    break;
                }
                scan_next(parser, source, delimiter + 2);
                if !parse_type_members(parser, source) || !spells(source, parser.current, "}") { return false; }
                at = parser.current.end;
            }
        } else if (spells(source, member, "import") && spells(source, parser.current, "(")) ||
                  (spells(source, member, "typeof") && spells(source, parser.current, "import") &&
                   scan_spells(source, parser.current.end, "(")) {
            let query = spells(source, member, "typeof");
            if query { advance(parser, source); }
            advance(parser, source);
            let specifier = parser.current;
            let valid = specifier.kind == TokenKind.String && !scan_spells(source, specifier.end, "|") &&
                        !scan_spells(source, specifier.end, "&");
            if valid { advance(parser, source); }
            else {
                parser.grammar.push(GrammarIssue { start: specifier.start, code: 1141 });
                if !parse_type_members(parser, source) { return false; }
            }
            let mode = if spells(source, parser.current, ",") { parse_import_type_options(parser, source) } else { 0 };
            if mode < 0 { return false; }
            expect_token(parser, source, ")", "TS1005: ')' expected.");
            if valid {
                parser.type_members[index].kind = if query { TypeSyntaxKind.ImportTypeQuery } else { TypeSyntaxKind.ImportType };
                parser.type_members.push(TypeSyntax { kind: TypeSyntaxKind.ImportSpecifier, token: specifier, arguments: mode });
            } else { parser.type_members[index].kind = TypeSyntaxKind.InvalidImport; }
            while spells(source, parser.current, ".") {
                if !parse_type_property(parser, source) { return false; }
            }
            if spells(source, parser.current, "<") &&
               parse_generic_type_arguments(parser, source, index) < 0 { return false; }
            if !valid {
                // The type is an error type whatever follows the invalid argument.
                while parser.type_members.len > index + 1 { parser.type_members.pop(); }
            }
        } else if spells(source, member, "typeof") {
            let name = parser.current;
            if !recover_query_target(parser, source, context) { return false; }
            parser.type_members[index].kind = TypeSyntaxKind.Query;
            parser.type_members[index].token = name;
            while spells(source, parser.current, ".") {
                if !parse_type_property(parser, source) { return false; }
            }
            if !parser.current.line_break && spells(source, parser.current, "<") &&
               parse_generic_type_arguments(parser, source, index) < 0 { return false; }
            if context == TypeContext.Variable && !parser.current.line_break && spells(source, parser.current, "(") {
                recover_syntax(parser, "TS1005: ',' expected.");
                advance(parser, source);
                if spells(source, parser.current, ")") { recover_syntax(parser, "TS1109: Expression expected."); }
                if signature_binding_end(parser, source, ')') < 0 { return false; }
            }
        } else if spells(source, member, "[") ||
           (spells(source, member, "readonly") && spells(source, parser.current, "[")) {
            if spells(source, member, "readonly") { advance(parser, source); }
            parser.type_members[index].kind = TypeSyntaxKind.Tuple;
            while !spells(source, parser.current, "]") {
                if parser.current.kind == TokenKind.End { break; }
                if spells(source, parser.current, ";") {
                    recover_syntax(parser, "TS1110: Type expected.");
                    if context != TypeContext.Alias { break; }
                    advance(parser, source);
                    continue;
                }
                let token = parser.current;
                let rest = spells(source, token, "...");
                if rest { advance(parser, source); }
                var optional = false;
                var labeled = false;
                if parser.current.kind == TokenKind.Identifier {
                    let next = scan(source, parser.current.end);
                    let label_optional = spells(source, next, "?");
                    let colon = if label_optional { scan(source, next.end) } else { next };
                    if spells(source, colon, ":") {
                        advance(parser, source);
                        if label_optional { advance(parser, source); }
                        advance(parser, source);
                        optional = label_optional;
                        labeled = true;
                    }
                }
                let misplaced_rest = labeled && spells(source, parser.current, "...");
                if misplaced_rest {
                    parser.grammar.push(GrammarIssue { start: parser.current.start, code: 5087 });
                    advance(parser, source);
                }
                if parser.current.kind == TokenKind.End {
                    parser.recovered.push(ParseIssue { start: parser.previous_end, message: "TS1110: Type expected." });
                    break;
                }
                let element = parser.type_members.len;
                parser.type_members.push(TypeSyntax { kind: TypeSyntaxKind.TupleElement, token: token });
                if !parse_type_members(parser, source, true, TypeContext.Other, false, true) { return false; }
                if misplaced_rest { parser.type_members[element].arguments = 5087; }
                if spells(source, parser.current, "?") {
                    // After a misplaced spread the '?' belongs to the inner
                    // type, so report its modifier as well as the spread.
                    if labeled && !misplaced_rest {
                        parser.grammar.push(GrammarIssue { start: parser.type_members[element + 1].token.start, code: 5086 });
                        parser.type_members[element].arguments = 5086;
                    } else if rest || misplaced_rest {
                        parser.type_members[element].arguments = 17019;
                    } else {
                        optional = true;
                    }
                    advance(parser, source);
                }
                if optional && rest { parser.grammar.push(GrammarIssue { start: token.start, code: 5085 }); }
                parser.type_members[element].end = parser.type_members.len;
                parser.type_members[element].optional = optional;
                parser.type_members[element].rest = rest;
                if spells(source, parser.current, ",") {
                    advance(parser, source);
                } else if parser.current.kind == TokenKind.Identifier || parser.current.kind == TokenKind.String ||
                          parser.current.kind == TokenKind.Number || spells(source, parser.current, "...") {
                    recover_syntax(parser, "TS1005: ',' expected.");
                } else if spells(source, parser.current, ";") {
                    recover_syntax(parser, "TS1005: ',' expected.");
                    if context != TypeContext.Alias { break; }
                    advance(parser, source);
                } else { break; }
            }
            if spells(source, parser.current, "]") { advance(parser, source); }
            else { recover_syntax(parser, "TS1005: ']' expected."); }
        } else if spells(source, member, "{") {
            if mapped_type_follows(source, parser.current) {
                parser.type_members[index].kind = TypeSyntaxKind.Mapped;
                if !parse_mapped_type(parser, source) { return false; }
            } else {
                parser.type_members[index].kind = TypeSyntaxKind.Object;
                if !parse_property_types(parser, source) { return false; }
            }
        } else if spells(source, member, "<") ||
                  (spells(source, member, "new") && (spells(source, parser.current, "(") || spells(source, parser.current, "<"))) {
            let constructor = spells(source, member, "new");
            if separator != 0 && (start == member.start || abstract_constructor) {
                recover_bare_callable(parser, full_start, separator, constructor);
            }
            let count = if !constructor || spells(source, parser.current, "<") {
                parse_type_parameters(parser, source, !constructor)
            } else { 0 };
            if count < 0 || !spells(source, parser.current, "(") { return false; }
            advance(parser, source);
            parser.type_members[index].kind = if count > 0 { TypeSyntaxKind.GenericFunction } else { TypeSyntaxKind.Function };
            parser.type_members[index].arguments = count;
            if !parse_signature_parameters(parser, source) || !spells(source, parser.current, "=>") { return false; }
            advance(parser, source);
            if constructor {
                if !parse_type_members(parser, source) { return false; }
            } else if !parse_return_type(parser, source, index) { return false; }
        } else if spells(source, member, "(") {
            let first = if spells(source, parser.current, "...") { scan(source, parser.current.end) } else { parser.current };
            var parameter = spells(source, first, ")") || spells(source, first, "{") || spells(source, first, "[");
            var grouped_readonly = false;
            if first.kind == TokenKind.Identifier {
                let next = scan(source, first.end);
                grouped_readonly = spells(source, first, "readonly") && next.kind == TokenKind.Identifier &&
                                   !scan_spells(source, next.end, ":");
                parameter = (parameter_modifier(source, first) && next.kind == TokenKind.Identifier) ||
                            spells(source, next, "=") ||
                            spells(source, next, ":") || spells(source, next, "?") || spells(source, next, ",") ||
                            (spells(source, next, ")") && scan_spells(source, next.end, "=>"));
            }
            let following = if parameter { token_after_parentheses(source, parser.current) } else { first };
            let wrong_colon = parameter && spells(source, following, ":") &&
                              (spells(source, first, ")") || scan_spells(source, first.end, ":"));
            // A record, tuple or readonly array may be a grouped type until we see the arrow.
            if parameter && ((first.kind == TokenKind.Identifier && !grouped_readonly) || spells(source, first, ")") ||
                             spells(source, following, "=>") || wrong_colon) {
                if separator != 0 && start == member.start { recover_bare_callable(parser, full_start, separator, false); }
                parser.type_members[index].kind = TypeSyntaxKind.Function;
                if !parse_signature_parameters(parser, source) { return false; }
                if wrong_colon { recover_syntax(parser, "TS1005: '=>' expected."); }
                else if !spells(source, parser.current, "=>") {
                    syntax_error(parser, parser.current.start, "TS1005: '=>' expected.");
                    return false;
                }
                advance(parser, source);
                if !parse_return_type(parser, source, index, context == TypeContext.Property) { return false; }
            } else {
                parser.type_members[index].kind = TypeSyntaxKind.Group;
                if !parse_type_members(parser, source) || !spells(source, parser.current, ")") { return false; }
                advance(parser, source);
            }
        } else {
            if member.kind != TokenKind.Identifier && !spells(source, member, "*") &&
               annotation_member_type(source, member) == TYPE_UNKNOWN { return false; }
            var qualified = false;
            if (spells(source, member, "void") || spells(source, member, "this")) && spells(source, parser.current, ".") {
                if context == TypeContext.Field {
                    recover_syntax(parser, "TS1442: Expected '=' for property initializer.");
                } else if context == TypeContext.Variable {
                    recover_syntax(parser, "TS1005: ',' expected.");
                } else if context == TypeContext.Alias || context == TypeContext.Property {
                    recover_syntax(parser, "TS1005: ';' expected.");
                }
            }
            while member.kind == TokenKind.Identifier && (spells(source, parser.current, ".") ||
                  (heritage && spells(source, parser.current, "?."))) {
                if !parse_type_property(parser, source) { return false; }
                qualified = true;
            }
            if qualified { parser.type_members[index].kind = TypeSyntaxKind.Qualified; }
            else if member.escaped && keyword_type(source, member) {
                parser.recovered.push(ParseIssue { start: member.start, message: "TS1260: Keywords cannot contain escape characters." });
            }
            // A new line can separate a property type and a generic call signature.
            if member.kind == TokenKind.Identifier && spells(source, parser.current, "<") &&
               !(context == TypeContext.Property && parser.current.line_break) {
                if !qualified && context != TypeContext.Other && context != TypeContext.Field && context != TypeContext.Property &&
                   (keyword_type(source, member) || (context == TypeContext.Alias && spells(source, member, "intrinsic"))) {
                    if !recover_keyword_arguments(parser, source, context) { return false; }
                } else {
                    if !qualified { parser.type_members[index].kind = TypeSyntaxKind.Generic; }
                    if parse_generic_type_arguments(parser, source, index) < 0 { return false; }
                }
            }
        }
        parser.type_members[index].base_end = parser.type_members.len;
        while !parser.current.line_break && spells(source, parser.current, "!") {
            parser.type_members[index].jsdoc_bangs += 1;
            advance(parser, source);
        }
        while !parser.current.line_break && spells(source, parser.current, "[") {
            let bracket = advance(parser, source);
            let suffix = parser.type_members.len;
            let empty = spells(source, parser.current, "]");
            let kind = if empty { TypeSyntaxKind.ArraySuffix } else { TypeSyntaxKind.IndexSuffix };
            parser.type_members.push(TypeSyntax { kind: kind, token: bracket });
            let private_index = suffix == parser.type_members[index].base_end && parser.current.kind == TokenKind.Identifier &&
                                source[parser.current.start] == '#' && scan_spells(source, parser.current.end, "]") &&
                                (context == TypeContext.Alias || context == TypeContext.Variable || context == TypeContext.Parameter ||
                                 context == TypeContext.Property || context == TypeContext.Field);
            if private_index { recover_syntax(parser, "TS1005: ']' expected."); }
            if !empty && !parse_type_members(parser, source) { return false; }
            if !spells(source, parser.current, "]") { return false; }
            if private_index { recover_private_type_index(parser, source, context); }
            advance(parser, source);
            parser.type_members[suffix].end = parser.type_members.len;
        }
        parser.type_members[index].end = parser.type_members.len;
        if !parser.current.line_break && (spells(source, parser.current, "!") ||
           (allow_conditional && (!tuple_element || index != first_type) && spells(source, parser.current, "?") &&
            trailing_type_question(source, parser.current))) {
            let suffix = advance(parser, source);
            parser.type_members[index].jsdoc_suffix = source[suffix.start];
        } else if context == TypeContext.Variable && spells(source, parser.current, "!=") {
            recover_syntax(parser, "TS1005: ',' expected.");
            parser.current.start += 1;
        } else if context == TypeContext.Alias && allow_conditional &&
                  (spells(source, parser.current, "?") || spells(source, parser.current, "??")) {
            let question = parser.current;
            if question.line_break {
                syntax_error(parser, question.start, "TS1128: Declaration or statement expected.");
                return false;
            }
            recover_syntax(parser, "TS1005: ';' expected.");
            advance(parser, source);
            if spells(source, parser.current, "!") { advance(parser, source); }
            if spells(source, parser.current, "|") || spells(source, parser.current, "&") ||
               spells(source, parser.current, ";") {
                syntax_error(parser, parser.current.start, "TS1109: Expression expected.");
                return false;
            }
            return true;
        }
        if !spells(source, parser.current, "&") && !spells(source, parser.current, "|") { break; }
        separator = source[parser.current.start];
        advance(parser, source);
    }
    if !allow_conditional || parser.current.line_break || !spells(source, parser.current, "extends") { return true; }
    let token = advance(parser, source);
    let conditional = parser.type_members.len;
    parser.type_members.push(TypeSyntax { kind: TypeSyntaxKind.Conditional, token: token, conditional_start: conditional });
    if !parse_type_members(parser, source, false) || !spells(source, parser.current, "?") { return false; }
    parser.type_members[conditional].base_end = parser.type_members.len;
    for index in conditional + 1..parser.type_members.len {
        if parser.type_members[index].kind == TypeSyntaxKind.Infer && parser.type_members[index].conditional_start < 0 {
            parser.type_members[index].conditional_start = conditional;
        }
    }
    advance(parser, source);
    if !parse_type_members(parser, source) || !spells(source, parser.current, ":") { return false; }
    parser.type_members[conditional].arguments = parser.type_members.len;
    advance(parser, source);
    if !parse_type_members(parser, source) { return false; }
    parser.type_members[conditional].end = parser.type_members.len;
    return true;
}

// In a type list the closing angle can abut an initializer or an arrow.
// Leave the following bytes for advance to scan in their enclosing context.
fn type_list_close(parser: Parser&, source: const u8[:]) -> bool {
    if parser.current.kind != TokenKind.Punctuation || source[parser.current.start] != '>' { return false; }
    parser.current.end = parser.current.start + 1;
    return true;
}

recursive fn parse_generic_type_arguments(parser: Parser&, source: const u8[:], index: i64) -> i64 {
    let opening = advance(parser, source);
    if index < 0 { typescript_only(parser, parser.current.start, "TS8011: Type arguments can only be used in TypeScript files."); }
    if type_list_close(parser, source) {
        parser.grammar.push(GrammarIssue { start: opening.start, code: 1099 });
        if index >= 0 && parser.type_members[index].kind == TypeSyntaxKind.Generic {
            parser.type_members[index].kind = TypeSyntaxKind.Name;
        }
        return advance(parser, source).end;
    }
    while parser.current.kind != TokenKind.End {
        let argument = parser.type_members.len;
        if !parse_type_argument(parser, source, TypeContext.Argument) { return -1; }
        parser.type_members[argument].argument_end = parser.type_members.len;
        if index >= 0 { parser.type_members[index].arguments += 1; }
        if !spells(source, parser.current, ",") { break; }
        advance(parser, source);
        if type_list_close(parser, source) { break; }
    }
    if parser.current.kind == TokenKind.End {
        return syntax_error(parser, parser.current.start, "TS1005: '>' expected.");
    }
    if !type_list_close(parser, source) { return -1; }
    return advance(parser, source).end;
}

recursive fn signature_binding_end(parser: Parser&, source: const u8[:], close: u8) -> i64 {
    loop {
        let token = advance(parser, source);
        if token.kind == TokenKind.End || token.kind == TokenKind.Invalid { return -1; }
        if token.kind != TokenKind.Punctuation || token.end != token.start + 1 { continue; }
        let byte = source[token.start];
        if byte == close { return token.end; }
        if byte == ')' || byte == ']' || byte == '}' { return -1; }
        if byte == '(' || byte == '[' || byte == '{' {
            let end: u8 = if byte == '(' { ')' } else if byte == '[' { ']' } else { '}' };
            if signature_binding_end(parser, source, end) < 0 { return -1; }
        }
    }
}

fn recover_empty_parameter(parser: Parser&, source: const u8[:]) -> bool {
    if !spells(source, parser.current, ",") { return false; }
    recover_syntax(parser, "TS1138: Parameter declaration expected.");
    advance(parser, source);
    return true;
}

fn recover_parameter_start(parser: Parser&, source: const u8[:]) -> bool {
    let token = parser.current;
    if token.kind == TokenKind.Invalid {
        return recover_invalid_character(parser, source, "TS1138: Parameter declaration expected.");
    }
    if spells(source, token, "#") { advance(parser, source); return true; }
    if token.kind != TokenKind.Punctuation { return false; }
    if spells(source, token, "?") || spells(source, token, "*") {
        recover_syntax(parser, "TS1003: Identifier expected.");
        advance(parser, source);
        if spells(source, parser.current, ":") { advance(parser, source); }
        return true;
    }
    let unary = unary_operator(source, token);
    let slash = spells(source, token, "/");
    if !unary && !slash && !spells(source, token, ":") && !spells(source, token, "=") &&
       !spells(source, token, "=>") && !spells(source, token, ";") { return false; }
    recover_syntax(parser, "TS1138: Parameter declaration expected.");
    advance(parser, source);
    if spells(source, parser.current, ")") {
        if unary { recover_syntax(parser, "TS1109: Expression expected."); }
        if slash { recover_syntax(parser, "TS1005: ';' expected."); }
    }
    return true;
}

fn check_signature_parameter_names(parser: Parser&, source: const u8[:], first: i64) {
    var seen = HashTable<const u8[:], PropertyBinding> {};
    var at = first;
    while at < parser.type_members.len {
        let parameter .= parser.type_members[at];
        if parameter.token.kind == TokenKind.Identifier { record_parameter_name(parser, source, seen, parameter.token); }
        at = parameter.end;
    }
}

recursive fn parse_signature_parameters(parser: Parser&, source: const u8[:]) -> bool {
    let first_parameter = parser.type_members.len;
    var ordinal = 0;
    while !spells(source, parser.current, ")") {
        if recover_empty_parameter(parser, source) { continue; }
        let first = parser.current;
        let rest = spells(source, parser.current, "...");
        if rest { advance(parser, source); }
        var name = non_constructor_parameter(parser, source, advance(parser, source));
        let binding = spells(source, name, "{") || spells(source, name, "[");
        if binding {
            // A function type has no runtime bindings to add to the expression arena.
            name.end = signature_binding_end(parser, source, if spells(source, name, "{") { '}' } else { ']' });
            if name.end < 0 { return false; }
        } else if name.kind != TokenKind.Identifier { return false; }
        let optional = spells(source, parser.current, "?");
        let question = if optional { parser.current.start } else { -1 };
        if optional { advance(parser, source); }
        let index = parser.type_members.len;
        parser.type_members.push(TypeSyntax {
            kind: TypeSyntaxKind.SignatureParameter, token: name, optional: optional, rest: rest,
            arguments: if rest { first.start } else { 0 },
        });
        let annotated = spells(source, parser.current, ":");
        if annotated {
            advance(parser, source);
            if !parse_type_members(parser, source) { return false; }
        }
        let initialized = spells(source, parser.current, "=");
        if initialized {
            advance(parser, source);
            if optional || rest { parser.grammar.push(GrammarIssue { start: name.start, code: if rest { 1048 } else { 1015 } }); }
            parser.grammar.push(GrammarIssue { start: first.start, code: 2371 });
            parser.type_members[index].optional = true;
            parser.type_members[index].initialized = true;
            // Recover at the next parameter without adding runtime expressions
            // or type arguments to the signature's annotation.
            let token = parser.current;
            var count = 0;
            while !spells(source, parser.current, ",") && !spells(source, parser.current, ")") {
                let part = advance(parser, source);
                if part.kind == TokenKind.End || part.kind == TokenKind.Invalid { return false; }
                if spells(source, part, "(") || spells(source, part, "[") || spells(source, part, "{") {
                    let end: u8 = if spells(source, part, "(") { ')' } else if spells(source, part, "[") { ']' } else { '}' };
                    if signature_binding_end(parser, source, end) < 0 { return false; }
                }
                count += 1;
            }
            if count == 0 { recover_syntax(parser, "TS1109: Expression expected."); }
            if rest && !annotated && count == 1 { check_rest_default(parser, source, first.start, token); }
            if !annotated && count == 1 &&
               literal_type(source, token) != TYPE_UNKNOWN && !spells(source, token, "null") {
                let end = parser.type_members.len + 1;
                parser.type_members.push(TypeSyntax { kind: TypeSyntaxKind.WidenedLiteral, token: token, base_end: end, end: end });
            }
        }
        if parser.type_members.len == index + 1 {
            let end = parser.type_members.len + 1;
            parser.type_members.push(TypeSyntax {
                kind: TypeSyntaxKind.ImplicitAny, token: first, base_end: end, end: end,
                arguments: if initialized || binding { 0 } else if rest { 7019 } else { 7006 },
                // No type arguments are present here. Keep the parameter's
                // position for the suggested name in TS7051.
                argument_end: ordinal,
            });
        }
        parser.type_members[index].end = parser.type_members.len;
        ordinal += 1;
        if rest {
            check_rest_parameter(parser, source, first.start, question, index + 1, parser.type_members.len);
        }
        if !spells(source, parser.current, ",") { break; }
        if rest {
            let trailing = scan_spells(source, parser.current.end, ")");
            parser.grammar.push(GrammarIssue { start: if trailing { parser.current.start } else { first.start },
                                              code: if trailing { 1013 } else { 1014 } });
        }
        advance(parser, source);
    }
    if !spells(source, parser.current, ")") { return false; }
    if ordinal > 1 { check_signature_parameter_names(parser, source, first_parameter); }
    advance(parser, source);
    return true;
}

fn object_member_name(source: const u8[:], token: const Token&) -> const u8[:] {
    if token.kind == TokenKind.String { return source[token.start + 1..token.end - 1]; }
    // Decimal numeric keys share a property with their canonical string name.
    if token.kind == TokenKind.Number {
        var dot = token.start;
        while dot < token.end && source[dot] >= '0' && source[dot] <= '9' { dot += 1; }
        if dot > token.start && dot < token.end && source[dot] == '.' {
            for index in dot + 1..token.end {
                if source[index] < '0' || source[index] > '9' { return source[token.start..token.end]; }
            }
            var end = token.end;
            while end > dot + 1 && source[end - 1] == '0' { end -= 1; }
            if end == dot + 1 { end = dot; }
            return source[token.start..end];
        }
    }
    return source[token.start..token.end];
}

fn mapped_type_follows(source: const u8[:], first: Token) -> bool {
    var token = first;
    if spells(source, token, "+") || spells(source, token, "-") { token = scan(source, token.end); }
    if spells(source, token, "readonly") { token = scan(source, token.end); }
    if !spells(source, token, "[") { return false; }
    let key = scan(source, token.end);
    return key.kind == TokenKind.Identifier && scan_spells(source, key.end, "in");
}

recursive fn parse_mapped_type(parser: Parser&, source: const u8[:]) -> bool {
    if spells(source, parser.current, "+") || spells(source, parser.current, "-") {
        advance(parser, source);
        if !spells(source, parser.current, "readonly") { return false; }
    }
    if spells(source, parser.current, "readonly") { advance(parser, source); }
    advance(parser, source); // [
    let key = advance(parser, source);
    advance(parser, source); // in
    let index = parser.type_members.len;
    parser.type_members.push(TypeSyntax { kind: TypeSyntaxKind.MappedKey, token: key, base_end: index + 1 });
    if !parse_type_members(parser, source) { return false; }
    if spells(source, parser.current, "as") {
        advance(parser, source);
        if !parse_type_members(parser, source) { return false; }
    }
    if !spells(source, parser.current, "]") { return false; }
    advance(parser, source);
    if spells(source, parser.current, "+") || spells(source, parser.current, "-") {
        advance(parser, source);
        if !spells(source, parser.current, "?") { return false; }
    }
    let optional = spells(source, parser.current, "?");
    if optional { advance(parser, source); }
    if spells(source, parser.current, ":") {
        advance(parser, source);
        if spells(source, parser.current, "}") || spells(source, parser.current, ";") {
            syntax_error(parser, parser.current.start, "TS1110: Type expected.");
            return false;
        }
        if !parse_type_members(parser, source) { return false; }
    } else {
        let end = parser.type_members.len + 1;
        parser.type_members.push(TypeSyntax {
            kind: TypeSyntaxKind.ImplicitAny, token: parser.type_members[index - 1].token,
            base_end: end, end: end, arguments: 7039,
        });
    }
    if spells(source, parser.current, ";") { advance(parser, source); }
    else if spells(source, parser.current, ",") {
        recover_syntax(parser, "TS1005: ';' expected.");
        advance(parser, source);
    }
    parser.type_members[index].optional = optional;
    parser.type_members[index].end = parser.type_members.len;
    if spells(source, parser.current, "}") { advance(parser, source); }
    else {
        // Recover the trailing declarations without adding them to the mapped
        // template's type or resolving names inside invalid members.
        let first = parser.current;
        let name = if spells(source, first, "readonly") { scan(source, first.end) } else { first };
        let at = if scan_spells(source, name.end, "(") { first } else { name };
        let grammar = parser.grammar.len;
        let end = parser.type_members.len;
        if !parse_property_types(parser, source) { return false; }
        parser.type_members.resize(end, TypeSyntax { kind: TypeSyntaxKind.Name, token: first });
        parser.grammar.resize(grammar, GrammarIssue { start: 0, code: 0 });
        parser.grammar.push(GrammarIssue { start: at.start, code: 7061 });
    }
    return true;
}

fn broad_index_keys(source: const u8[:], members: const TypeSyntax[:], first: i64, end: i64) -> u8 {
    var keys: u8 = 0;
    var index = first;
    while index < end {
        let key = members[index];
        let intersects = key.intersection || (key.end < end && members[key.end].intersection);
        if key.kind == TypeSyntaxKind.Name && key.end == key.base_end && !key.keyof && !intersects {
            if spells(source, key.token, "string") { keys |= TYPE_STRING; }
            else if spells(source, key.token, "number") { keys |= TYPE_NUMBER; }
            else if spells(source, key.token, "symbol") { keys |= INDEX_SYMBOL_KEY; }
        }
        index = key.end;
    }
    return keys;
}

// Keep the original spelling for diagnostics, but bind a literal key to
// its ordinary property and a well-known symbol to a separate namespace.
fn property_name_token(source: const u8[:], start: i64) -> Token {
    var token = scan(source, start);
    if !spells(source, token, "[") { return token; }
    let base = scan(source, token.end);
    var close = scan(source, base.end);
    if spells(source, base, "Symbol") && spells(source, close, ".") {
        let property = scan(source, close.end);
        if !contains_sorted_name(WELL_KNOWN_SYMBOLS, source[property.start..property.end]) { return token; }
        close = scan(source, property.end);
    } else if base.kind != TokenKind.String && base.kind != TokenKind.Number { return token; }
    if spells(source, close, "]") { token.end = close.end; }
    return token;
}

fn property_binding_key(source: const u8[:], token: Token) -> const u8[:], bool {
    if source[token.start] != '[' { return object_member_name(source, token), false; }
    let base = scan(source, token.start + 1);
    if base.kind != TokenKind.Identifier { return object_member_name(source, base), false; }
    let property = scan(source, scan(source, base.end).end);
    return source[property.start..property.end], true;
}

// Avoid the arbitrary-precision decimal parser on the recursive grammar path.
// With both operands exact, scaling below needs just one floating-point rounding.
fn numeric_member_key(source: const u8[:], key: Token, bytes: u8[>..]&) -> bool {
    let integer = tuple_index_position(source, key);
    if integer >= 0 { format(bytes, integer); return true; }
    if numeric_radix(source, key.start) != 10 { return false; }
    var digits = 0;
    var fraction = false;
    var places = 0;
    var at = key.start;
    while at < key.end {
        let byte = source[at];
        at += 1;
        if byte == '_' { continue; }
        if byte == '.' { fraction = true; continue; }
        if byte == 'e' || byte == 'E' { break; }
        if !decimal_digit(byte) || digits > 900719925474099 { return false; }
        digits = digits * 10 + (byte - '0');
        if fraction { places += 1; }
    }
    if digits > 9007199254740991 { return false; }
    let negative = at < key.end && source[at] == '-';
    if negative || (at < key.end && source[at] == '+') { at += 1; }
    var exponent = 0;
    while at < key.end {
        let byte = source[at];
        at += 1;
        if byte == '_' { continue; }
        if !decimal_digit(byte) || exponent > 100000 { return false; }
        exponent = exponent * 10 + (byte - '0');
    }
    let power = (if negative { -exponent } else { exponent }) - places;
    if power < -22 || power > 22 { return false; }
    var scale = 1.0;
    for _ in (if power < 0 { -power } else { power }) { scale *= 10.0; }
    let value = digits as f64;
    emit_enum_number(if power < 0 { value / scale } else { value * scale }, bytes);
    return true;
}

// Compare property values but keep the original tokens for diagnostics.
fn member_binding_key(source: const u8[:], token: Token, bytes: u8[>..]&) -> const u8[:], bool {
    let name, symbol = property_binding_key(source, token);
    if symbol { return name, true; }
    let key = if source[token.start] == '[' { scan(source, token.start + 1) } else { token };
    let start = bytes.len;
    if key.kind == TokenKind.Number {
        if numeric_member_key(source, key, bytes) { return bytes[start..], false; }
    } else {
        for byte in name {
            if byte == '\\' {
                if append_escaped_export_name(name, bytes) { return bytes[start..], false; }
                break;
            }
        }
    }
    return name, false;
}

fn type_property_token(source: const u8[:], field: const TypeSyntax&) -> Token {
    if field.arguments > 0 { return property_name_token(source, field.token.start - field.arguments); }
    return field.token;
}

struct PropertyBinding {
    first: i64,
    duplicate: bool = false,
    modifiers: bool = false,
}

fn check_duplicate_properties(parser: Parser&, source: const u8[:], first: i64) {
    let members = parser.type_members[..];
    if first >= members.len || members[first].end == members.len { return; }
    var seen = HashTable<const u8[:], PropertyBinding> {};
    var symbols = HashTable<const u8[:], PropertyBinding> {};
    var bytes: u8[>..] = [];
    var next = first;
    while next < members.len {
        let index = next;
        let field .= members[index];
        next = field.end;
        if field.kind != TypeSyntaxKind.ObjectProperty && field.kind != TypeSyntaxKind.ComputedProperty { continue; }
        let token = type_property_token(source, field);
        if spells(source, token, "[") { continue; }
        let name, symbol = member_binding_key(source, token, bytes);
        let binding: PropertyBinding& = if symbol { get_or_insert(symbols, name, PropertyBinding { first: index }) }
                                        else { get_or_insert(seen, name, PropertyBinding { first: index }) };
        let original = binding.first;
        if original == index { continue; }
        let other .= members[original];
        if other.object_accessor != 0 && field.object_accessor != 0 &&
           other.object_accessor != field.object_accessor { continue; }
        let original_token = type_property_token(source, other);
        let a = scan(source, original_token.end);
        let b = scan(source, token.end);
        let method_a = if spells(source, a, "?") { scan(source, a.end) } else { a };
        let method_b = if spells(source, b, "?") { scan(source, b.end) } else { b };
        let first_method = other.object_accessor == 0 && (spells(source, method_a, "(") || spells(source, method_a, "<"));
        let next_method = field.object_accessor == 0 && (spells(source, method_b, "(") || spells(source, method_b, "<"));
        if first_method && next_method {
            if other.optional != field.optional {
                parser.grammar.push(GrammarIssue { start: token.start, code: 2386 });
            }
            continue;
        }
        // A method and a property collide but do not share property modifiers.
        let modifiers = !first_method && !next_method &&
                        (other.optional != field.optional || other.readonly_property != field.readonly_property);
        if !binding.duplicate {
            parser.grammar.push(GrammarIssue { start: original_token.start, code: 2300, first_name: original_token.start });
            binding.duplicate = true;
        }
        if modifiers && !binding.modifiers {
            parser.grammar.push(GrammarIssue { start: original_token.start, code: 2687, first_name: original_token.start });
            binding.modifiers = true;
        }
        parser.grammar.push(GrammarIssue { start: token.start, code: 2300, first_name: original_token.start });
        if modifiers {
            parser.grammar.push(GrammarIssue { start: token.start, code: 2687, first_name: original_token.start });
        }
        if other.object_accessor == 0 && field.object_accessor == 0 &&
           spells(source, method_a, ":") && spells(source, method_b, ":") {
            parser.grammar.push(GrammarIssue { start: token.start, code: 2717, first_name: original_token.start,
                                               previous_property: original, property: index });
        }
    }
}

fn index_parameters_follow(source: const u8[:], first: Token) -> bool {
    if spells(source, first, "]") || spells(source, first, "...") { return true; }
    if first.kind != TokenKind.Identifier { return false; }
    let next = scan(source, first.end);
    if spells(source, next, "?") {
        let after = scan(source, next.end);
        return spells(source, after, ":") || spells(source, after, "]") || spells(source, after, ",");
    }
    return spells(source, next, ":") || spells(source, next, ",") ||
           (parameter_modifier(source, first) && next.kind == TokenKind.Identifier);
}

// Keep the key and result spans separate even for malformed signatures.
// Parameter count takes precedence over errors on a single parameter.
recursive fn parse_index_parameters(parser: Parser&, source: const u8[:], index: i64, start: i64) -> bool {
    let before = parser.grammar.len;
    var count = 0;
    var issue = GrammarIssue { start: start, code: 0 };
    var first = start;
    while !spells(source, parser.current, "]") {
        let token = advance(parser, source);
        if count == 0 { first = token.start; }
        let rest = spells(source, token, "...");
        let name = if rest { advance(parser, source) } else { non_constructor_parameter(parser, source, token) };
        if name.kind != TokenKind.Identifier { return false; }
        if count == 0 { parser.type_members[index].token = name; }
        if rest { issue = GrammarIssue { start: token.start, code: 1017 }; }
        else if token.start != name.start { issue = GrammarIssue { start: name.start, code: 1018 }; }
        if spells(source, parser.current, "?") {
            let question = advance(parser, source);
            if issue.code == 0 { issue = GrammarIssue { start: question.start, code: 1019 }; }
        }
        if spells(source, parser.current, ":") {
            advance(parser, source);
            if !parse_type_members(parser, source) { return false; }
        } else if !spells(source, parser.current, "=") {
            parser.grammar.push(GrammarIssue { start: token.start, first_name: name.start, code: if rest { 7019 } else { 7006 } });
        }
        if spells(source, parser.current, "=") {
            advance(parser, source);
            // Illegal initializers have no runtime expression. Recover at
            // the next parameter or closing bracket, including nested calls.
            var depth = 0;
            while true {
                let part = parser.current;
                if part.kind == TokenKind.End || part.kind == TokenKind.Invalid { return false; }
                if depth == 0 && (spells(source, part, "]") || spells(source, part, ",")) { break; }
                if spells(source, part, "(") || spells(source, part, "[") || spells(source, part, "{") { depth += 1; }
                if spells(source, part, ")") || spells(source, part, "]") || spells(source, part, "}") {
                    if depth == 0 { return false; }
                    depth -= 1;
                }
                advance(parser, source);
            }
            if issue.code == 0 { issue = GrammarIssue { start: name.start, code: 1020 }; }
            parser.grammar.push(GrammarIssue { start: name.start, code: 2371 });
        }
        count += 1;
        if !spells(source, parser.current, ",") { break; }
        let comma = advance(parser, source);
        if spells(source, parser.current, "]") { issue = GrammarIssue { start: comma.start, code: 1025 }; }
    }
    if !spells(source, parser.current, "]") { return false; }
    if count != 1 { issue = GrammarIssue { start: first, code: 1096 }; }
    if issue.code != 0 {
        // Report the signature error before parameter diagnostics at the same offset.
        parser.grammar.push(issue);
        var at = parser.grammar.len - 1;
        while at > before {
            parser.grammar[at] = parser.grammar[at - 1];
            at -= 1;
        }
        parser.grammar[before] = issue;
        parser.type_members[index].invalid_index_parameter = true;
    }
    parser.type_members[index].base_end = parser.type_members.len;
    if count == 1 { parser.type_members[index].arguments = parser.type_members.len - index - 1; }
    parser.type_members[index].index_signature_start = start;
    return true;
}

// Keep invalid accessor implementations available for semantic checks. A
// diagnostic on the opening brace does not prevent errors inside the body.
fn parse_type_accessor_body(parser: Parser&, source: const u8[:], issue: i64) -> bool {
    let index = parser.grammar[issue].property;
    let field = parser.type_members[index];
    let setter = field.object_accessor == 's';
    scan_next(parser, source, parser.grammar[issue].start);
    var first = index + 1;
    var last = field.end;
    if parser.type_members[first].kind == TypeSyntaxKind.ImplicitAny {
        if field.argument_end > 0 && parser.type_members[field.argument_end].kind != TypeSyntaxKind.ImplicitAny {
            first = field.argument_end;
            last = parser.type_members[first - 1].end;
        } else if !setter { last = first; }
    }
    var param = -1;
    if setter {
        let parameter = scan(source, parser.grammar[issue].first_name);
        param = add_expression(parser, Expression { kind: ExpressionKind.ArrowParameter, token: parameter,
                                                   left: first, alternate: last, parameter_start: parameter.start });
    }
    let body = parse_function_body(parser, source);
    if body < 0 { return false; }
    if setter { check_setter_returns(parser, body); }
    else if parser.statements[body].child < 0 {
        parser.grammar.push(GrammarIssue { start: field.token.start, code: 2378 });
    }
    let method = add_expression(parser, Expression {
        kind: ExpressionKind.Arrow, token: field.token, right: param, body: body,
        type_start: first, type_end: if setter { first } else { last }, generator_method: true, type_accessor: true,
    });
    parser.grammar[issue].checked_expression = method;
    return true;
}

// Outside a mapped type, 'keyof' is an identifier in the computed key
// expression. The following name starts recovery outside the member list.
fn recover_keyof_property(parser: Parser&, source: const u8[:], ended_early: bool&) {
    let operand = scan(source, parser.current.end);
    if !spells(source, operand, "keyof") { return; }
    let name = scan(source, operand.end);
    if name.kind != TokenKind.Identifier { return; }
    let bracket = scan(source, name.end);
    if !spells(source, bracket, "]") { return; }
    if ended_early {
        parser.recovered.push(ParseIssue { start: name.start, message: "TS1005: ',' expected." });
        parser.recovered.push(ParseIssue { start: scan(source, bracket.end).start, message: "TS1005: ';' expected." });
        return;
    }
    parser.recovered.push(ParseIssue { start: name.start, message: "TS1005: ']' expected." });
    var separator = bracket;
    while spells(source, separator, "]") || spells(source, separator, "?") || spells(source, separator, ":") {
        parser.recovered.push(ParseIssue { start: separator.start, message: "TS1128: Declaration or statement expected." });
        separator = scan(source, separator.end);
    }
    ended_early = true;
}

recursive fn parse_property_types(parser: Parser&, source: const u8[:], interface_body: bool = false) -> bool {
    let first_property = parser.type_members.len;
    let first_issue = parser.recovered.len;
    var mapped_error = false;
    var first_name = parser.current.start;
    var ended_early = false;
    var has_setters = false;
    var seen_signatures: i64[3] = [-1, -1, -1];
    let broad_keys: u8[3] = [TYPE_STRING, TYPE_NUMBER, INDEX_SYMBOL_KEY];
    while !spells(source, parser.current, "}") {
        var property = advance(parser, source);
        let property_start = property.start;
        if spells(source, property, "?") {
            parser.recovered.push(ParseIssue { start: property.start, message: "TS1131: Property or signature expected." });
            continue;
        }
        // A variable declaration ends the member list. Continue parsing its
        // annotation for syntax errors, leaving legal members named var or let alone.
        if (spells(source, property, "var") || spells(source, property, "let")) &&
           !parser.current.line_break && parser.current.kind == TokenKind.Identifier {
            if !ended_early {
                parser.recovered.push(ParseIssue { start: property.start, message: "TS1131: Property or signature expected." });
                ended_early = true;
            }
            continue;
        }
        // A return statement inside a type literal ends the member list.
        // A property named return (including a method) is still legal.
        if spells(source, property, "return") && !parser.current.line_break &&
           (parser.current.kind == TokenKind.Identifier || parser.current.kind == TokenKind.Number ||
            parser.current.kind == TokenKind.String) {
            parser.recovered.push(ParseIssue { start: property.start, message: "TS1131: Property or signature expected." });
            while !spells(source, parser.current, "}") {
                let part = advance(parser, source);
                if part.kind == TokenKind.End || part.kind == TokenKind.Invalid { return false; }
                if spells(source, part, "{") && signature_binding_end(parser, source, '}') < 0 { return false; }
            }
            ended_early = true;
            break;
        }
        var invalid_start = -1;
        var readonly_modifier = false;
        while valid_method_name(source, parser.current) &&
              (!parser.current.line_break || spells(source, property, "readonly")) && (class_modifier(source, property) ||
              spells(source, property, "accessor") || spells(source, property, "declare") || spells(source, property, "export")) {
            if spells(source, property, "readonly") { readonly_modifier = true; }
            else if invalid_start < 0 { invalid_start = property.start; }
            property = advance(parser, source);
        }
        let invalid_modifier = invalid_start >= 0;
        if invalid_modifier {
            let indexed = spells(source, property, "[") && index_parameters_follow(source, parser.current);
            parser.grammar.push(GrammarIssue { start: invalid_start, code: if indexed { 1071 } else { 1070 } });
        }
        let generic_call = spells(source, property, "<");
        if generic_call && (spells(source, parser.current, "}") ||
           ((spells(source, parser.current, "-") || spells(source, parser.current, "+")) &&
             scan_spells(source, parser.current.end, "}"))) {
            recover_syntax(parser, "TS1139: Type parameter declaration expected.");
            if !spells(source, parser.current, "}") {
                advance(parser, source);
                recover_syntax(parser, "TS1109: Expression expected.");
            }
            break;
        }
        let call_signature = generic_call || spells(source, property, "(");
        let construct_signature = spells(source, property, "new") &&
                                  (spells(source, parser.current, "(") || spells(source, parser.current, "<"));
        let generic_signature = generic_call || (construct_signature && spells(source, parser.current, "<"));
        var accessor: u8 = 0;
        if parser.current.kind == TokenKind.Identifier || parser.current.kind == TokenKind.String ||
           parser.current.kind == TokenKind.Number || spells(source, parser.current, "[") {
            if spells(source, property, "get") { accessor = 'g'; }
            else if spells(source, property, "set") { accessor = 's'; }
        }
        if accessor != 0 { property = advance(parser, source); }
        if parser.type_members.len == first_property { first_name = property.start; }
        if property.kind == TokenKind.Identifier && source[property.start] == '#' {
            parser.grammar.push(GrammarIssue { start: property.start, code: 18016 });
        }
        let getter = accessor == 'g';
        let setter = accessor == 's';
        var diagnostic_name = property;
        var kind = TypeSyntaxKind.ObjectProperty;
        let index = parser.type_members.len;
        parser.type_members.push(TypeSyntax { kind: kind, token: property });
        if call_signature || construct_signature {
            kind = if generic_signature { TypeSyntaxKind.GenericFunction } else { TypeSyntaxKind.Function };
        } else if spells(source, property, "[") {
            let bracket = property.start;
            if index_parameters_follow(source, parser.current) {
                kind = TypeSyntaxKind.IndexSignature;
                if !parse_index_parameters(parser, source, index, property_start) { return false; }
                property = parser.type_members[index].token;
                if parser.type_members[index].arguments > 0 {
                    let keys = broad_index_keys(source, parser.type_members, index + 1, parser.type_members.len);
                    for slot in broad_keys.len {
                        let key = broad_keys[slot];
                        if (keys & key) == 0 { continue; }
                        let previous = seen_signatures[slot];
                        if previous >= 0 {
                            parser.type_members[previous].duplicate_index_keys |= key;
                            parser.type_members[index].duplicate_index_keys |= key;
                        }
                        seen_signatures[slot] = index;
                    }
                }
            } else {
                property = advance(parser, source);
                if property.kind == TokenKind.Identifier {
                    kind = TypeSyntaxKind.ComputedProperty;
                    while spells(source, parser.current, ".") {
                        advance(parser, source);
                        if advance(parser, source).kind != TokenKind.Identifier { return false; }
                    }
                } else if property.kind != TokenKind.String && property.kind != TokenKind.Number {
                    return false;
                }
                if !spells(source, parser.current, "]") {
                    kind = TypeSyntaxKind.ComputedProperty;
                    let membership = spells(source, parser.current, "in");
                    var mapped = membership;
                    if membership { recover_keyof_property(parser, source, ended_early); }
                    if interface_body && spells(source, parser.current, "<") {
                        parser.type_members[index].index_signature_start = parser.current.start;
                    }
                    while !spells(source, parser.current, "]") {
                        let part = advance(parser, source);
                        if part.kind == TokenKind.End || part.kind == TokenKind.Invalid || spells(source, part, "}") ||
                           spells(source, part, ";") { return false; }
                        // Only a top-level 'in' expression resembles a mapped
                        // property. Lower-precedence operators change its root.
                        let precedence = binary_precedence(source, part);
                        if (precedence > 0 && precedence < PRECEDENCE_RELATIONAL) ||
                           spells(source, part, "?") || spells(source, part, ",") { mapped = false; }
                        if part.kind != TokenKind.Punctuation || part.end != part.start + 1 { continue; }
                        let byte = source[part.start];
                        if byte == '(' || byte == '[' || byte == '{' {
                            let close: u8 = if byte == '(' { ')' } else if byte == '[' { ']' } else { '}' };
                            if signature_binding_end(parser, source, close) < 0 { return false; }
                        }
                    }
                    parser.type_members[index].membership_key = membership;
                    let following = scan(source, parser.current.end);
                    if !mapped || spells(source, following, "(") || spells(source, following, "<") {
                        parser.grammar.push(GrammarIssue { start: property_start, code: if interface_body { 1169 } else { 1170 },
                                                          property: if membership && (!mapped || accessor != 0) { index } else { -1 } });
                    } else if !mapped_error {
                        parser.grammar.push(GrammarIssue { start: first_name, code: 7061 });
                        mapped_error = true;
                    }
                }
            }
            if !spells(source, parser.current, "]") { return false; }
            if kind != TypeSyntaxKind.IndexSignature {
                // Keep the lookup key separate from the complete source
                // spelling used by implicit-any member diagnostics.
                diagnostic_name.end = parser.current.end;
                parser.type_members[index].arguments = property.start - bracket;
                parser.type_members[index].base_end = index + 1;
            }
            advance(parser, source);
        }
        if !call_signature && kind != TypeSyntaxKind.IndexSignature && property.kind != TokenKind.Identifier && property.kind != TokenKind.String &&
           property.kind != TokenKind.Number { return false; }
        let optional = !call_signature && !construct_signature && kind != TypeSyntaxKind.IndexSignature &&
                       spells(source, parser.current, "?");
        if optional { advance(parser, source); }
        parser.type_members[index].kind = kind;
        parser.type_members[index].token = property;
        parser.type_members[index].optional = optional;
        parser.type_members[index].readonly_property = readonly_modifier || getter;
        parser.type_members[index].object_accessor = accessor;
        if kind == TypeSyntaxKind.ObjectProperty {
            parser.type_members[index].index_signature_start = property.start - parser.type_members[index].arguments;
            parser.type_members[index].base_end = index + 1;
        }
        var method = -1;
        var parameter = property;
        if accessor != 0 {
            if !spells(source, parser.current, "(") { return false; }
            advance(parser, source);
            if setter {
                parameter = advance(parser, source);
                if spells(source, parameter, "{") || spells(source, parameter, "[") {
                    // Keep the setter value type in the same slot as a simple
                    // parameter, including when a getter is paired later.
                    parser.type_members[index].setter_binding_start = parameter.start as i32;
                    parameter.end = signature_binding_end(parser, source, if spells(source, parameter, "{") { '}' } else { ']' });
                    if parameter.end < 0 { return false; }
                } else if parameter.kind != TokenKind.Identifier { return false; }
                if spells(source, parser.current, ":") {
                    advance(parser, source);
                    if !parse_type_members(parser, source) { return false; }
                } else {
                    let end = parser.type_members.len + 1;
                    parser.type_members.push(TypeSyntax { kind: TypeSyntaxKind.ImplicitAny, token: parameter,
                                                         base_end: end, end: end, arguments: 7032 });
                }
                if spells(source, parser.current, ",") { advance(parser, source); }
            }
            if !spells(source, parser.current, ")") { return false; }
            advance(parser, source);
        } else if call_signature || construct_signature {
            if generic_signature {
                let count = parse_type_parameters(parser, source, generic_call);
                if count < 0 { return false; }
                if !spells(source, parser.current, "(") {
                    syntax_error(parser, parser.current.start, "TS1005: '(' expected.");
                    return false;
                }
                parser.type_members[index].arguments = count;
            }
            if generic_signature || construct_signature { advance(parser, source); }
            if !parse_signature_parameters(parser, source) { return false; }
        } else if spells(source, parser.current, "(") || spells(source, parser.current, "<") {
            let open = advance(parser, source);
            let generic = spells(source, open, "<");
            method = parser.type_members.len;
            let method_kind = if generic { TypeSyntaxKind.GenericFunction } else { TypeSyntaxKind.Function };
            parser.type_members.push(TypeSyntax { kind: method_kind, token: open });
            if generic {
                if spells(source, parser.current, ">") {
                    parser.grammar.push(GrammarIssue { start: open.start, code: 1098 });
                }
                let count = parse_type_parameters(parser, source, true);
                if count < 0 || !spells(source, parser.current, "(") { return false; }
                parser.type_members[method].arguments = count;
                advance(parser, source);
            }
            if !parse_signature_parameters(parser, source) { return false; }
        }
        if (method >= 0 || call_signature || construct_signature || kind == TypeSyntaxKind.IndexSignature) &&
           spells(source, parser.current, "?") {
            recover_syntax(parser, "TS1005: ';' expected.");
            advance(parser, source);
            recover_syntax(parser, "TS1131: Property or signature expected.");
        }
        let wrong_arrow = (method >= 0 || call_signature || construct_signature) && spells(source, parser.current, "=>");
        if wrong_arrow { recover_syntax(parser, "TS1005: ':' expected."); }
        let annotated = !setter && (wrong_arrow || spells(source, parser.current, ":"));
        if annotated {
            advance(parser, source);
            if method >= 0 || call_signature {
                if !parse_return_type(parser, source, if method >= 0 { method } else { index }, true) { return false; }
            } else if getter {
                if !parse_getter_type(parser, source, true) { return false; }
            } else if kind == TypeSyntaxKind.IndexSignature {
                if !parse_type_members(parser, source, true, TypeContext.Property) { return false; }
            } else if !parse_declared_type(parser, source, property, if readonly_modifier { 0 } else { 1330 },
                                           TypeContext.Property) { return false; }
        } else if !setter && kind != TypeSyntaxKind.IndexSignature {
            let diagnostic = if getter { if spells(source, parser.current, "{") { 0 } else { 7033 } }
                             else if method >= 0 { 7010 } else if construct_signature { 7013 }
                             else if call_signature { 7020 } else { 7008 };
            parser.type_members[index].implicit_return = !getter && diagnostic != 7008;
            let end = parser.type_members.len + 1;
            parser.type_members.push(TypeSyntax {
                kind: TypeSyntaxKind.ImplicitAny, token: if getter { property } else { diagnostic_name },
                base_end: end, end: end,
                arguments: diagnostic,
            });
        }
        let end = parser.type_members.len;
        if method >= 0 {
            parser.type_members[method].base_end = end;
            parser.type_members[method].end = end;
        }
        if call_signature || construct_signature { parser.type_members[index].base_end = end; }
        parser.type_members[index].end = end;
        has_setters = has_setters || (setter && kind == TypeSyntaxKind.ObjectProperty);
        if setter && spells(source, parser.current, ":") {
            advance(parser, source);
            if !parse_type_members(parser, source) { return false; }
            parser.type_members[index].end = parser.type_members.len;
            if !spells(source, parser.current, "{") {
                parser.grammar.push(GrammarIssue { start: property.start, code: 1095 });
            }
        }
        if (method >= 0 || call_signature || construct_signature) && spells(source, parser.current, "{") {
            recover_syntax(parser, "TS1005: ';' expected.");
            advance(parser, source);
            if signature_binding_end(parser, source, '}') < 0 { return false; }
            if spells(source, parser.current, ";") { advance(parser, source); }
            ended_early = true;
            continue;
        }
        if accessor != 0 && spells(source, parser.current, "{") {
            // Parse the body after the enclosing type is complete, so type
            // nodes in statements cannot become part of the member list.
            let brace = advance(parser, source);
            parser.grammar.push(GrammarIssue { start: brace.start, code: 1183, first_name: parameter.start, property: index });
            if signature_binding_end(parser, source, '}') < 0 { return false; }
            if spells(source, parser.current, ";") || spells(source, parser.current, ",") {
                recover_syntax(parser, "TS1131: Property or signature expected.");
                advance(parser, source);
            }
            continue;
        }
        if kind == TypeSyntaxKind.ObjectProperty && method < 0 && spells(source, parser.current, "=") {
            advance(parser, source);
            if !annotated && !ended_early {
                parser.recovered.push(ParseIssue { start: property_start, message: "TS1131: Property or signature expected." });
                ended_early = true;
            } else if !invalid_modifier && !ended_early {
                parser.grammar.push(GrammarIssue { start: parser.current.start, code: if interface_body { 1246 } else { 1247 } });
            }
            // Keep the invalid expression's nested types out of the member list.
            let first = parser.current.start;
            while !spells(source, parser.current, ";") && !spells(source, parser.current, ",") &&
                  !spells(source, parser.current, "}") {
                if parser.current.line_break && parser.current.start != first { break; }
                let part = advance(parser, source);
                if part.kind == TokenKind.End || part.kind == TokenKind.Invalid { return false; }
                if part.kind != TokenKind.Punctuation || part.end != part.start + 1 { continue; }
                let byte = source[part.start];
                if byte == '(' || byte == '[' || byte == '{' {
                    let close: u8 = if byte == '(' { ')' } else if byte == '[' { ']' } else { '}' };
                    if signature_binding_end(parser, source, close) < 0 { return false; }
                }
            }
        }
        if parser.recovered.len > first_issue &&
           parser.recovered[parser.recovered.len - 1].message == "TS1128: Declaration or statement expected." {
            if spells(source, parser.current, ";") { advance(parser, source); }
            if parser.current.kind == TokenKind.End { return true; }
            if spells(source, parser.current, "}") { ended_early = true; break; }
        }
        if spells(source, parser.current, ";") || spells(source, parser.current, ",") {
            advance(parser, source);
        } else if !parser.current.line_break && !spells(source, parser.current, "}") {
            if parser.current.kind != TokenKind.Identifier { return false; }
            recover_syntax(parser, "TS1005: ';' expected.");
        }
    }
    check_duplicate_properties(parser, source, first_property);
    if has_setters {
        var index = first_property;
        while index < parser.type_members.len {
            let setter .= parser.type_members[index];
            if setter.kind == TypeSyntaxKind.ObjectProperty && setter.object_accessor == 's' {
                let name = object_member_name(source, setter.token);
                var read = first_property;
                while read < parser.type_members.len {
                    let getter .= parser.type_members[read];
                    if getter.kind == TypeSyntaxKind.ObjectProperty && getter.object_accessor == 'g' &&
                       object_member_name(source, getter.token) == name {
                        parser.type_members[read].readonly_property = false;
                        parser.type_members[read].argument_end = index + 1;
                        parser.type_members[index].kind = TypeSyntaxKind.PairedSetter;
                        parser.type_members[index].argument_end = read + 1;
                        break;
                    }
                    read = getter.end;
                }
            }
            index = setter.end;
        }
    }
    if seen_signatures[0] >= 0 || seen_signatures[1] >= 0 || seen_signatures[2] >= 0 {
        var index = first_property;
        while index < parser.type_members.len {
            let property = parser.type_members[index];
            if property.kind == TypeSyntaxKind.ObjectProperty {
                parser.type_members[index].string_index = seen_signatures[0];
                if seen_signatures[1] >= 0 && numeric_index_property(source, property.token) {
                    parser.type_members[index].number_index = seen_signatures[1];
                }
            } else if property.kind == TypeSyntaxKind.ComputedProperty && seen_signatures[2] >= 0 {
                // Computed names can refer to a unique symbol. Resolve the name during checking.
                parser.type_members[index].argument_end = seen_signatures[2] + 1;
            } else if property.kind == TypeSyntaxKind.IndexSignature && index == seen_signatures[1] &&
                      index != seen_signatures[0] {
                parser.type_members[index].string_index = seen_signatures[0];
            }
            index = property.end;
        }
    }
    if ended_early { recover_syntax(parser, "TS1128: Declaration or statement expected."); }
    advance(parser, source);
    return true;
}

fn heritage_clause(source: const u8[:], token: Token) -> bool {
    return spells(source, token, "extends") || spells(source, token, "implements");
}

fn object_base_follows(source: const u8[:], token: Token) -> bool {
    if !spells(source, token, "{") { return false; }
    let close = scan(source, token.end);
    if !spells(source, close, "}") { return true; }
    let next = scan(source, close.end);
    return spells(source, next, "{") || spells(source, next, ",") || spells(source, next, "implements");
}

fn heritage_separator(parser: Parser&, source: const u8[:], token: Token) -> bool {
    if !spells(source, parser.current, "{") && !heritage_clause(source, parser.current) { return false; }
    if spells(source, token, ",") { parser.grammar.push(GrammarIssue { start: token.start, code: 1009 }); }
    else { parser.grammar.push(GrammarIssue { start: token.end, first_name: token.start, code: 1097 }); }
    return true;
}

// Only the first clause contributes semantic references. Parse subsequent
// clauses for their delimiters without adding extra base or contract types.
fn parse_heritage_types(parser: Parser&, source: const u8[:], separator: Token, discard: bool) -> bool {
    let first = parser.type_members.len;
    let grammar = parser.grammar.len;
    var before = separator;
    while !heritage_separator(parser, source, before) {
        let initial = parser.current;
        let start = initial.start;
        let member = parser.type_members.len;
        if spells(source, initial, "void") { recover_syntax(parser, "TS1109: Expression expected."); }
        if !parse_type_members(parser, source, false, TypeContext.Other, true) { return false; }
        let called = spells(source, parser.current, "(");
        var optional = false;
        var end = initial.end;
        for &part in parser.type_members[member + 1..parser.type_members.len] {
            if part.kind != TypeSyntaxKind.QueryProperty { break; }
            if scan_spells(source, end, "?.") { optional = true; break; }
            end = part.token.end;
        }
        if called {
            advance(parser, source);
            parser.current = token_after_parentheses(source, parser.current);
        }
        let grouped = spells(source, initial, "(");
        if grouped {
            // Only the expression's own suffixes are element accesses. Type
            // arguments inside an instantiation may still contain array types.
            var inner = member;
            while inner < parser.type_members.len {
                let part .= parser.type_members[inner];
                var suffix = part.base_end;
                while suffix > inner && suffix < part.end {
                    let node .= parser.type_members[suffix];
                    if node.kind == TypeSyntaxKind.ArraySuffix {
                        parser.recovered.push(ParseIssue { start: scan(source, node.token.end).start,
                            message: "TS1011: An element access expression should take an argument." });
                    }
                    if node.end <= suffix { break; }
                    suffix = node.end;
                }
                if part.kind != TypeSyntaxKind.Group { break; }
                inner += 1;
            }
        }
        let invalid = grouped || called || literal_type(source, initial) != TYPE_UNKNOWN || spells(source, initial, "this");
        if invalid || optional {
            // A qualified optional access still resolves its namespace.
            if invalid { parser.type_members.resize(member, TypeSyntax { kind: TypeSyntaxKind.Name, token: separator }); }
            parser.grammar.push(GrammarIssue { start: start, code: if spells(source, separator, "implements") { 2500 } else { 2499 } });
        }
        if !spells(source, parser.current, ",") { break; }
        before = advance(parser, source);
    }
    if discard {
        parser.type_members.resize(first, TypeSyntax { kind: TypeSyntaxKind.Name, token: separator });
        parser.grammar.resize(grammar, GrammarIssue { start: 0, code: 0 });
    }
    return true;
}

fn recover_qualified_declaration_name(parser: Parser&, source: const u8[:]) {
    if !spells(source, parser.current, ".") { return; }
    recover_syntax(parser, "TS1005: '{' expected.");
    advance(parser, source);
    if parser.current.kind != TokenKind.Identifier { return; }
    let tail = advance(parser, source);
    if !spells(source, parser.current, ".") {
        parser.recovered.push(ParseIssue { start: tail.start, message: "TS1434: Unexpected keyword or identifier." });
        return;
    }
    while spells(source, parser.current, ".") {
        advance(parser, source);
        if parser.current.kind != TokenKind.Identifier { break; }
        advance(parser, source);
    }
    recover_syntax(parser, "TS1005: ';' expected.");
}

fn parse_interface_body(parser: Parser&, source: const u8[:]) -> bool {
    recover_qualified_declaration_name(parser, source);
    var seen = false;
    while heritage_clause(source, parser.current) {
        let clause = advance(parser, source);
        let invalid = spells(source, clause, "implements");
        if invalid || seen {
            parser.grammar.push(GrammarIssue { start: clause.start, code: if invalid { 1176 } else { 1172 } });
        }
        if !parse_heritage_types(parser, source, clause, invalid || seen) { return false; }
        seen = true;
    }
    if !spells(source, parser.current, "{") { return false; }
    advance(parser, source);
    return parse_property_types(parser, source, true);
}

fn parse_ambient_type(parser: Parser&, source: const u8[:]) -> bool {
    let alias = spells(source, parser.current, "type");
    advance(parser, source);
    let name = advance(parser, source);
    if name.kind != TokenKind.Identifier { return false; }
    check_type_declaration_name(parser, source, name, if alias { 2457 } else { 2427 });
    let index = parser.type_members.len;
    parser.type_members.push(TypeSyntax {
        kind: if alias { TypeSyntaxKind.AmbientAlias } else { TypeSyntaxKind.AmbientInterface }, token: name,
    });
    let parameters = if spells(source, parser.current, "<") { parse_type_parameters(parser, source, false, false) } else { 0 };
    if parameters < 0 { return false; }
    parser.type_members[index].arguments = parameters;
    parser.type_members[index].base_end = parser.type_members.len;
    if alias {
        if !spells(source, parser.current, "=") { return false; }
        advance(parser, source);
        if !parse_type_members(parser, source) || !finish_statement(parser, source) { return false; }
    } else if !parse_interface_body(parser, source) { return false; }
    parser.type_members[index].end = parser.type_members.len;
    return true;
}

// A literal initializer is the type of an ambient constant.
fn parse_ambient_initializer(parser: Parser&, source: const u8[:], index: i64, binding: LocalDeclaration&, constant: bool) {
    let start = expression_start(parser.expressions, binding.initializer);
    let inferred = binding.type_start == binding.type_end;
    let value = parser.expressions[binding.initializer];
    let literal = ambient_literal(source, parser.expressions, binding.initializer) && value.kind != ExpressionKind.Template;
    if !inferred || !constant || (!literal && value.kind != ExpressionKind.Property && value.kind != ExpressionKind.Element &&
                                  value.kind != ExpressionKind.Template) {
        parser.grammar.push(GrammarIssue { start: start, code: if constant && inferred { 1254 } else { 1039 } });
    }
    if !inferred { return; }
    while parser.type_members.len > index + 1 { parser.type_members.pop(); }
    if literal {
        let next = parser.current;
        let previous_end = parser.previous_end;
        scan_next(parser, source, start);
        if !parse_type_members(parser, source) { while parser.type_members.len > index + 1 { parser.type_members.pop(); } }
        parser.current = next;
        parser.previous_end = previous_end;
    }
    if parser.type_members.len == index + 1 {
        parser.type_members.push(TypeSyntax {
            kind: TypeSyntaxKind.ImplicitAny, token: value.token, base_end: index + 2, end: index + 2,
        });
    }
    binding.type_start = index + 1;
    binding.type_end = parser.type_members.len;
    binding.bare_variable = false;
}

// Names bound by an ambient pattern keep no type of their own.
fn parse_ambient_pattern(parser: Parser&, source: const u8[:], opening: Token, mutable: bool, exported: bool) -> bool {
    let pattern = if spells(source, opening, "{") { parse_object_binding(parser, source, opening, true, false) }
                  else { parse_array_binding(parser, source, opening, true, false) };
    if pattern < 0 { return false; }
    let types = parser.type_members.len;
    if spells(source, parser.current, ":") {
        advance(parser, source);
        if !parse_type_members(parser, source) { return false; }
    }
    if spells(source, parser.current, "=") {
        advance(parser, source);
        parser.grammar.push(GrammarIssue { start: parser.current.start, code: 1039 });
        if parse_expression(parser, source, 1) < 0 { return false; }
    }
    while parser.type_members.len > types { parser.type_members.pop(); }
    let first = parser.binding_declarations.len;
    collect_binding_declarations(parser, Declaration {
        keyword: opening, name: opening, type_start: 0, type_end: 0, alias: false,
        exported: false, export_list: false, module_import: false,
        starts_statement: true, ends_statement: true, initializer: -1,
    }, pattern);
    for at in first..parser.binding_declarations.len {
        let name = parser.binding_declarations[at].name;
        let index = parser.type_members.len;
        parser.type_members.push(TypeSyntax {
            kind: TypeSyntaxKind.AmbientVariable, token: name, base_end: index + 1, end: index + 2,
            arguments: if mutable { 1 } else { 0 }, ambient_exported: exported,
        });
        parser.type_members.push(TypeSyntax { kind: TypeSyntaxKind.ImplicitAny, token: name, base_end: index + 2, end: index + 2 });
    }
    while parser.binding_declarations.len > first { parser.binding_declarations.pop(); }
    return true;
}

// Only a name or a dotted name can be exported in an ambient context.
fn ambient_entity_follows(source: const u8[:], first: Token) -> bool {
    var token = first;
    loop {
        if token.kind != TokenKind.Identifier || (token.start == first.start && (literal_type(source, token) != TYPE_UNKNOWN ||
            unary_operator(source, token) || spells(source, token, "function") || spells(source, token, "class") ||
            spells(source, token, "new") || spells(source, token, "async"))) { return false; }
        token = scan(source, token.end);
        if !spells(source, token, ".") {
            return token.kind == TokenKind.End || token.line_break || spells(source, token, ";") || spells(source, token, "}");
        }
        token = scan(source, token.end);
    }
}

fn parse_ambient_export_expression(parser: Parser&, source: const u8[:]) -> bool {
    let start = parser.current.start;
    if parse_expression(parser, source, 1) < 0 { return false; }
    parser.grammar.push(GrammarIssue { start: start, code: 2714 });
    return finish_statement(parser, source);
}

fn parse_ambient_variable(parser: Parser&, source: const u8[:], keep_binding: bool, export_start: i64) -> bool {
    let resource = resource_declaration_kind(source, parser.current);
    let start = parser.current.start;
    if resource != ResourceKind.None {
        let async = resource == ResourceKind.Async;
        if export_start >= 0 {
            parser.grammar.push(GrammarIssue { start: export_start, code: if async { 1495 } else { 1491 } });
        } else {
            parser.grammar.push(GrammarIssue { start: start, code: if async { 1546 } else { 1545 } });
        }
        if async { advance(parser, source); }
    }
    let keyword = advance(parser, source);
    loop {
        let name = advance(parser, source);
        if spells(source, name, "{") || spells(source, name, "[") {
            if !parse_ambient_pattern(parser, source, name, spells(source, keyword, "var"), export_start >= 0) { return false; }
            if !spells(source, parser.current, ",") { break; }
            advance(parser, source);
            continue;
        }
        let index = parser.type_members.len;
        parser.type_members.push(TypeSyntax {
            kind: TypeSyntaxKind.AmbientVariable, token: name, base_end: index + 1,
            arguments: if spells(source, keyword, "var") { 1 } else { 0 }, ambient_exported: export_start >= 0,
        });
        var binding, valid = parse_variable_binding(parser, source, keyword, name, true, false, resource, start);
        if !valid { return false; }
        if binding.initializer >= 0 && resource == ResourceKind.None {
            parse_ambient_initializer(parser, source, index, binding, spells(source, keyword, "const"));
        }
        if binding.bare_variable && resource != ResourceKind.None {
            parser.grammar.push(GrammarIssue { start: name.start, code: 7005 });
        }
        parser.type_members[index].end = binding.type_end;
        if keep_binding { parser.locals.push(binding); }
        if !spells(source, parser.current, ",") { break; }
        advance(parser, source);
    }
    return finish_statement(parser, source);
}

fn parse_ambient_function(parser: Parser&, source: const u8[:], default_name: i64 = -1) -> bool {
    advance(parser, source);
    if spells(source, parser.current, "*") {
        parser.grammar.push(GrammarIssue { start: advance(parser, source).start, code: 1221 });
    }
    let anonymous = default_name >= 0 && (spells(source, parser.current, "(") || spells(source, parser.current, "<"));
    let name = if anonymous { scan(source, default_name) } else { advance(parser, source) };
    if name.kind != TokenKind.Identifier { return false; }
    let index = parser.type_members.len;
    parser.type_members.push(TypeSyntax { kind: TypeSyntaxKind.AmbientFunction, token: name });
    let count = if spells(source, parser.current, "<") { parse_type_parameters(parser, source) } else { 0 };
    if count < 0 || !spells(source, parser.current, "(") { return false; }
    let parameters = parser.type_members.len;
    advance(parser, source);
    if !parse_signature_parameters(parser, source) { return false; }
    let result = parser.type_members.len;
    if spells(source, parser.current, ":") {
        advance(parser, source);
        if !parse_return_type(parser, source, index) { return false; }
    }
    if !finish_statement(parser, source) { return false; }
    parser.type_members[index].arguments = count;
    parser.type_members[index].argument_end = parameters;
    parser.type_members[index].base_end = result;
    parser.type_members[index].end = parser.type_members.len;
    return true;
}

fn parse_ambient_class(parser: Parser&, source: const u8[:], default_name: i64 = -1) -> bool {
    let abstract_start = if spells(source, parser.current, "abstract") { advance(parser, source).start } else { -1 };
    let keyword = advance(parser, source);
    let anonymous = default_name >= 0 && (spells(source, parser.current, "{") || spells(source, parser.current, "<") ||
                                          heritage_clause(source, parser.current));
    let name = if anonymous { scan(source, default_name) } else { advance(parser, source) };
    if !spells(source, keyword, "class") || name.kind != TokenKind.Identifier { return false; }
    let index = parser.type_members.len;
    parser.type_members.push(TypeSyntax { kind: TypeSyntaxKind.AmbientClass, token: name });
    var declaration = Declaration {
        keyword: keyword, name: name, type_start: index + 1, type_end: index + 1,
        alias: false, exported: false, export_list: false, module_import: false,
        starts_statement: true, ends_statement: true, initializer: -1, abstract_start: abstract_start, ambient: true,
    };
    let first = parser.class_members.len;
    if !parse_class(parser, source, declaration, true) { return false; }
    // Class markers store the constructor's range in the parameter arena.
    let empty = if declaration.initializer < 0 { parser.parameters.len } else { -1 };
    var parameters = Span { start: empty, end: empty };
    for member in parser.class_members[first..] {
        if member.function_declaration && !member.static_member && member.accessor == 0 &&
           spells(source, member.name, "constructor") {
            parameters = Span { start: member.parameter_start, end: member.parameter_end };
            break;
        }
    }
    while parser.class_members.len > first { parser.class_members.pop(); }
    parser.type_members[index].arguments = declaration.generic_count;
    parser.type_members[index].base_end = parameters.start;
    parser.type_members[index].argument_end = parameters.end;
    parser.type_members[index].end = parser.type_members.len;
    return true;
}

recursive fn parse_ambient_module_namespace(parser: Parser&, source: const u8[:], global: bool = false,
                                            quoted: bool = false) -> bool {
    let name = advance(parser, source);
    if name.kind != TokenKind.Identifier && !(quoted && name.kind == TokenKind.String) { return false; }
    let index = parser.type_members.len;
    parser.type_members.push(TypeSyntax {
        kind: if global { TypeSyntaxKind.AmbientGlobal } else { TypeSyntaxKind.AmbientNamespace },
        token: name, base_end: index + 1,
    });
    if !global && spells(source, parser.current, ".") {
        advance(parser, source);
        if !parse_ambient_module_namespace(parser, source) { return false; }
    } else {
        if !spells(source, parser.current, "{") { return false; }
        advance(parser, source);
        while !spells(source, parser.current, "}") {
            if spells(source, parser.current, ";") {
                advance(parser, source);
                continue;
            }
            let exported = spells(source, parser.current, "export");
            let statement = parser.current.start;
            if exported {
                let keyword = advance(parser, source);
                if ambient_export_list_follows(parser.current, source) {
                    if !parse_ambient_export_list(parser, source, keyword, true) { return false; }
                    continue;
                }
            }
            let member = parser.type_members.len;
            let declared = spells(source, parser.current, "declare");
            let head = if declared { scan(source, parser.current.end) } else { parser.current };
            let external = spells(source, head, "module") && scan(source, head.end).kind == TokenKind.String;
            if external && exported { parser.grammar.push(GrammarIssue { start: statement, code: 2668 }); }
            if declared {
                let modifier = advance(parser, source);
                parser.grammar.push(GrammarIssue { start: modifier.start, code: 1038 });
            }
            if spells(source, parser.current, "import") {
                if !parse_ambient_import(parser, source, exported, true, statement) { return false; }
                continue;
            } else if spells(source, parser.current, "namespace") || spells(source, parser.current, "module") {
                advance(parser, source);
                if external {
                    parser.grammar.push(GrammarIssue { start: parser.current.start, code: 2435 });
                }
                if !parse_ambient_module_namespace(parser, source, false, external) { return false; }
            } else if ambient_enum_follows(source, parser.current) {
                if !parse_ambient_enum(parser, source) { return false; }
            } else if spells(source, parser.current, "const") || spells(source, parser.current, "let") ||
                      spells(source, parser.current, "var") || resource_declaration_kind(source, parser.current) != ResourceKind.None {
                if !parse_ambient_variable(parser, source, false, if exported { statement } else { -1 }) { return false; }
            } else if spells(source, parser.current, "function") {
                if !parse_ambient_function(parser, source) { return false; }
            } else if spells(source, parser.current, "class") ||
                      (spells(source, parser.current, "abstract") && scan_spells(source, parser.current.end, "class")) {
                if !parse_ambient_class(parser, source) { return false; }
            } else if (!spells(source, parser.current, "interface") && !spells(source, parser.current, "type")) ||
                      !parse_ambient_type(parser, source) {
                return false;
            }
            parser.type_members[member].ambient_exported = exported;
        }
        advance(parser, source);
    }
    parser.type_members[index].end = parser.type_members.len;
    return true;
}

fn resource_declaration_kind(source: const u8[:], first: Token, for_initializer: bool = false) -> ResourceKind {
    let asynchronous = spells(source, first, "await");
    if !asynchronous && !spells(source, first, "using") { return ResourceKind.None; }
    let using = if asynchronous { scan(source, first.end) } else { first };
    if asynchronous && (using.line_break || !spells(source, using, "using")) { return ResourceKind.None; }
    let name = scan(source, using.end);
    // In "for (using of expr)" the left side is an identifier.
    if for_initializer && !asynchronous && spells(source, name, "of") {
        let next = scan(source, name.end);
        if !spells(source, next, "=") && !spells(source, next, ":") && !spells(source, next, ";") &&
           !spells(source, next, ",") && !spells(source, next, "in") { return ResourceKind.None; }
    }
    if name.line_break || (name.kind != TokenKind.Identifier && !spells(source, name, "{") &&
       !(for_initializer && spells(source, name, "["))) { return ResourceKind.None; }
    return if asynchronous { ResourceKind.Async } else { ResourceKind.Sync };
}

fn variable_list_continues(parser: Parser&, source: const u8[:], for_initializer: bool = false) -> bool {
    if !for_initializer && !parser.current.line_break && recover_invalid_character(parser, source) {
        while !parser.current.line_break && recover_invalid_character(parser, source) {}
        // After a bad separator the list expects a new binding, even if
        // the next token looks like the preceding binding's initializer.
        if spells(source, parser.current, "=") || spells(source, parser.current, ":") || spells(source, parser.current, ",") {
            let statement = parser.current.line_break && spells(source, parser.current, "=");
            recover_syntax(parser, if statement { "TS1128: Declaration or statement expected." }
                                   else { "TS1134: Variable declaration expected." });
            advance(parser, source);
            let start = parser.current;
            if start.kind != TokenKind.End && !spells(source, start, ";") && !spells(source, start, "}") {
                if !statement {
                    if start.kind == TokenKind.Identifier {
                        if !reserved_binding_name(source, start) { return true; }
                        parser.recovered.push(ParseIssue { start: start.start, message: "TS1389: '", reserved_end: start.end });
                        if statement_keyword(source, start) { return false; }
                        if spells(source, start, "function") {
                            let next = scan(source, start.end);
                            if spells(source, next, "(") {
                                parser.recovered.push(ParseIssue { start: next.start, message: "TS1003: Identifier expected." });
                            }
                        }
                    } else if spells(source, start, "{") || spells(source, start, "[") { return true; }
                    else { recover_syntax(parser, "TS1134: Variable declaration expected."); }
                }
                if parse_expression(parser, source, 1) < 0 { return false; }
            }
        } else if parser.current.kind == TokenKind.Identifier && !reserved_binding_name(source, parser.current) {
            return true;
        }
    }
    let next = parser.current;
    if !for_initializer && !next.line_break && spells(source, next, "(") {
        // A parameter list after a variable name starts a separate
        // expression. Let arrow recovery handle a following function body.
        recover_syntax(parser, "TS1005: ',' expected.");
        if parse_sequence(parser, source) >= 0 && spells(source, parser.current, "{") {
            recover_syntax(parser, "TS1005: ';' expected.");
            parse_statement(parser, source);
        }
        return false;
    }
    if !for_initializer && !next.line_break && spells(source, next, "`") {
        recover_syntax(parser, "TS1005: ',' expected.");
        if parse_template(parser, source, advance(parser, source)) < 0 && parser.error_start == source.len {
            // The rest of the file belongs to the literal, including any
            // braces that would otherwise appear to close the declaration.
            scan_next(parser, source, source.len);
            parser.recovered.push(ParseIssue { start: source.len, message: parser.error_message });
            parser.error_start = -1;
        }
        return false;
    }
    if !next.line_break && spells(source, next, "[") {
        recover_syntax(parser, "TS1005: ',' expected.");
        return true;
    }
    if !for_initializer && !next.line_break && (spells(source, next, "]") ||
       (spells(source, next, ")") && parser.recovered.len > 0 &&
        parser.recovered[parser.recovered.len - 1].message == "TS1005: ')' expected.")) {
        recover_syntax(parser, "TS1005: ',' expected.");
        advance(parser, source);
        if spells(source, next, ")") && spells(source, parser.current, "(") {
            recover_syntax(parser, "TS1134: Variable declaration expected.");
            parse_expression(parser, source, 1);
        } else if spells(source, parser.current, "/") || spells(source, parser.current, ".") {
            recover_syntax(parser, "TS1134: Variable declaration expected.");
            advance(parser, source);
            if parser.current.kind != TokenKind.End && !parser.current.line_break &&
               !spells(source, parser.current, ";") { parse_expression(parser, source, 1); }
        }
        return parser.current.kind == TokenKind.Identifier && !parser.current.line_break;
    }
    if !for_initializer && spells(source, next, ">") && parser.recovered.len > 0 &&
       parser.recovered[parser.recovered.len - 1].message == "TS1005: ',' expected." {
        recover_syntax(parser, "TS1005: ',' expected.");
        advance(parser, source);
        parse_expression(parser, source, 1);
        return false;
    }
    if !for_initializer && !next.line_break && unary_operator(source, next) {
        recover_syntax(parser, "TS1005: ',' expected.");
        parse_expression(parser, source, 1);
        return false;
    }
    if next.kind == TokenKind.Identifier && !next.line_break && !for_initializer &&
       !reserved_binding_name(source, next) {
        recover_syntax(parser, "TS1005: ',' expected.");
        return true;
    }
    if !spells(source, parser.current, ",") { return false; }
    let comma = advance(parser, source);
    if parser.current.kind == TokenKind.String || parser.current.kind == TokenKind.Number {
        recover_syntax(parser, "TS1134: Variable declaration expected.");
        advance(parser, source);
        return false;
    }
    let statement = !for_initializer && parser.current.line_break && parser.current.kind == TokenKind.Identifier &&
                    reserved_binding_name(source, parser.current);
    if statement || parser.current.kind == TokenKind.End || spells(source, parser.current, ";") || spells(source, parser.current, "}") {
        parser.grammar.push(GrammarIssue { start: comma.start, code: 1009 });
        return false;
    }
    return true;
}

fn ambient_literal(source: const u8[:], expressions: const Expression[:], index: i64) -> bool {
    let value .= expressions[index];
    let kind = literal_type(source, value.token);
    if (value.kind == ExpressionKind.Leaf && kind != TYPE_UNKNOWN && kind != TYPE_NULL) ||
       (value.kind == ExpressionKind.Template && value.right < 0) { return true; }
    if value.kind != ExpressionKind.Unary || !spells(source, value.token, "-") { return false; }
    let operand = expressions[value.left].token.kind;
    return operand == TokenKind.Number || operand == TokenKind.BigInt;
}

fn parse_variable_binding(parser: Parser&, source: const u8[:],
                          keyword: Token, name: Token, ambient: bool,
                          for_initializer: bool = false,
                          resource: ResourceKind = ResourceKind.None, ambient_start: i64 = -1) -> LocalDeclaration, bool {
    var binding = LocalDeclaration {
        name: name, type_start: parser.type_members.len, type_end: parser.type_members.len,
    };
    if name.kind != TokenKind.Identifier { return binding, false; }
    if !for_initializer && reserved_binding_name(source, name) {
        parser.recovered.push(ParseIssue { start: name.start, message: "TS1389: '", reserved_end: name.end });
        // The keyword starts another statement. Diagnose its missing name
        // or operand before resuming at the next declaration separator.
        if spells(source, name, "class") || spells(source, name, "try") {
            recover_syntax(parser, "TS1005: '{' expected.");
        } else if spells(source, name, "function") || spells(source, name, "enum") ||
                  ((spells(source, name, "break") || spells(source, name, "continue")) && spells(source, parser.current, "=")) {
            recover_syntax(parser, "TS1003: Identifier expected.");
        } else if spells(source, name, "super") {
            recover_syntax(parser, "TS1034: 'super' must be followed by an argument list or member access.");
        } else if spells(source, name, "new") || unary_operator(source, name) || spells(source, name, "throw") ||
                  (spells(source, name, "return") && spells(source, parser.current, "=")) {
            recover_syntax(parser, "TS1109: Expression expected.");
        } else if spells(source, parser.current, "=") && (spells(source, name, "var") ||
                  spells(source, name, "const") || spells(source, name, "extends")) {
            recover_syntax(parser, "TS1134: Variable declaration expected.");
            let next = scan(source, parser.current.end);
            if next.kind == TokenKind.Number || next.kind == TokenKind.String {
                parser.recovered.push(ParseIssue { start: next.start, message: "TS1134: Variable declaration expected." });
            }
        }
    }
    if source[name.start] == '#' {
        if spells(source, keyword, "let") {
            parser.recovered.push(ParseIssue { start: keyword.start, message: "TS1440: Variable declaration not allowed at this location." });
        } else {
            parser.recovered.push(ParseIssue { start: name.start,
                message: "TS18029: Private identifiers are not allowed in variable declarations." });
        }
    }
    if !parser.current.line_break && spells(source, parser.current, "!") {
        binding.assignment_assertion = advance(parser, source).start;
    }
    if spells(source, parser.current, ":") {
        advance(parser, source);
        typescript_only_annotation(parser);
        let unique_error = if spells(source, keyword, "const") { 0 } else { 1332 };
        if !parse_declared_type(parser, source, name, unique_error, TypeContext.Variable) { return binding, false; }
        binding.type_end = parser.type_members.len;
    }
    if spells(source, parser.current, "=") {
        advance(parser, source);
        let initializer_start = parser.current.start;
        if recover_invalid_character(parser, source, "TS1109: Expression expected.") {
            while recover_invalid_character(parser, source, "TS1134: Variable declaration expected.") {}
            if parser.current.kind == TokenKind.End { return binding, true; }
        }
        if spells(source, parser.current, ";") || spells(source, parser.current, ",") {
            recover_syntax(parser, "TS1109: Expression expected.");
            return binding, true;
        }
        if spells(source, parser.current, "var") {
            recover_syntax(parser, "TS1109: Expression expected.");
            binding.initializer = add_expression(parser, Expression { kind: ExpressionKind.Leaf, token: advance(parser, source) });
            if parser.current.kind == TokenKind.Identifier { advance(parser, source); }
            return binding, true;
        }
        binding.initializer = parse_expression(parser, source, 1, !for_initializer, ExpressionEnd.Variable);
        if binding.initializer < 0 { return binding, false; }
        if ambient_start >= 0 && resource != ResourceKind.None {
            parser.has_resource_syntax = true;
            parser.grammar.push(GrammarIssue { start: initializer_start, code: 1039, first_name: ambient_start,
                                               checked_expression: binding.initializer });
        }
        if spells(source, parser.current, ":") {
            recover_syntax(parser, "TS1005: ',' expected.");
            advance(parser, source);
            let next = parser.current;
            if spells(source, next, "=>") {
                recover_syntax(parser, "TS1005: ';' expected.");
                advance(parser, source);
                if parse_expression(parser, source, 1) < 0 { return binding, false; }
            } else if next.kind != TokenKind.Identifier {
                recover_syntax(parser, "TS1134: Variable declaration expected.");
            } else if reserved_binding_name(source, next) {
                parser.recovered.push(ParseIssue { start: next.start, message: "TS1389: '", reserved_end: next.end });
            }
            if next.kind == TokenKind.Identifier || next.kind == TokenKind.String || next.kind == TokenKind.Number {
                advance(parser, source);
            }
        }
        if spells(source, parser.current, "=>") {
            recover_syntax(parser, "TS1005: ';' expected.");
            advance(parser, source);
            if spells(source, parser.current, "{") {
                if parse_function_body(parser, source) < 0 { return binding, false; }
            } else if parse_expression(parser, source, 1) < 0 { return binding, false; }
        }
    } else if ambient && resource == ResourceKind.None && binding.assignment_assertion >= 0 {
        // Ambient bindings have no runtime assignment. Diagnose the marker
        // here, including inside quoted modules that only retain type nodes.
        let annotated = binding.type_start < binding.type_end;
        if !annotated { parser.grammar.push(GrammarIssue { start: name.start, code: 7005 }); }
        parser.grammar.push(GrammarIssue {
            start: binding.assignment_assertion, code: if annotated { 1255 } else { 1264 },
        });
        binding.assignment_assertion = -1;
    } else if binding.assignment_assertion < 0 {
        let iteration = for_initializer && (spells(source, parser.current, "in") || spells(source, parser.current, "of"));
        let constant = spells(source, keyword, "const");
        if !iteration && !ambient && constant && !(for_initializer && spells(source, parser.current, ",")) {
            parser.grammar.push(GrammarIssue { start: name.start, code: 1155 });
        }
        binding.bare_variable = (ambient || resource == ResourceKind.None) && !iteration &&
                                binding.type_start == binding.type_end && (!constant || ambient);
        if binding.bare_variable && !ambient {
            parser.has_flow = true;
            parser.has_bare_variable = true;
        }
    }
    binding.initialization_end = parser.current.start;
    binding.mutable = resource == ResourceKind.None && !spells(source, keyword, "const");
    return binding, true;
}

fn add_statement(parser: Parser&, statement: Statement) -> i64 {
    let index = parser.statements.len;
    parser.statements.push(statement);
    return index;
}

fn recover_unmatched_delimiter(parser: Parser&, source: const u8[:]) {
    // At statement level an unmatched closing delimiter cannot belong to
    // the missing operand's enclosing expression. Resume after it.
    if parser.recovered.len == 0 { return; }
    let paren = spells(source, parser.current, ")");
    if !paren && !spells(source, parser.current, "]") { return; }
    let last = parser.recovered[parser.recovered.len - 1];
    if last.start != parser.current.start {
        let expected = if paren { "TS1005: ')' expected." } else { "TS1005: ',' expected." };
        if last.message != expected { return; }
        recover_syntax(parser, "TS1005: ';' expected.");
        advance(parser, source);
        if spells(source, parser.current, ".") || spells(source, parser.current, ",") {
            recover_syntax(parser, "TS1128: Declaration or statement expected.");
            advance(parser, source);
        }
        if spells(source, parser.current, "(") || parser.current.kind == TokenKind.Identifier {
            parse_expression(parser, source, 1);
        }
        return;
    }
    advance(parser, source);
}

// Let the statement list resume at an already diagnosed keyword or block
// even without an intervening line break.
fn recovered_statement_start(parser: Parser&, source: const u8[:]) -> bool {
    return parser.recovered.len > 0 && parser.recovered[parser.recovered.len - 1].start == parser.current.start &&
           (statement_keyword(source, parser.current) || spells(source, parser.current, "import") ||
            (spells(source, parser.current, "{") && scan_spells(source, parser.current.end, "}")));
}

fn finish_statement(parser: Parser&, source: const u8[:]) -> bool {
    let before = parser.current.start;
    recover_unmatched_delimiter(parser, source);
    if parser.current.start > before && spells(source, parser.current, "`") { return true; }
    if spells(source, parser.current, ";") {
        advance(parser, source);
        return true;
    }
    return parser.current.kind == TokenKind.End || parser.current.line_break ||
           spells(source, parser.current, "}") || recovered_statement_start(parser, source);
}

// Only an unescaped string literal in this body's directive prologue
// triggers the non-simple parameter rule. Inherited strictness is irrelevant.
fn check_strict_parameters(parser: Parser&, source: const u8[:], body: i64, first: i64, end: i64) {
    if body < 0 || first == end || parser.statements[body].kind != StatementKind.Block { return; }
    var child = parser.statements[body].child;
    while child >= 0 {
        let statement .= parser.statements[child];
        if statement.kind != StatementKind.Expression || statement.expression < 0 { return; }
        let value .= parser.expressions[statement.expression];
        if value.kind != ExpressionKind.Leaf || value.token.kind != TokenKind.String { return; }
        let text = source[value.token.start..value.token.end];
        if text == "\"use strict\"" || text == "'use strict'" {
            let before = parser.grammar.len;
            if end < 0 {
                var next = first;
                while next >= 0 {
                    let parameter .= parser.expressions[next];
                    if parameter.rest || parameter.default_value >= 0 || parameter.binding >= 0 {
                        parser.grammar.push(GrammarIssue { start: parameter.parameter_start, code: 1346 });
                    }
                    next = parameter.right;
                }
            } else {
                for parameter in parser.parameters[first..end] {
                    if !parameter.rest && parameter.default_value < 0 && parameter.binding < 0 { continue; }
                    let start = if parameter.rest { parameter.rest_start }
                                else if parameter.property_start >= 0 { parameter.property_start } else { parameter.name.start };
                    parser.grammar.push(GrammarIssue { start: start, code: 1346 });
                }
            }
            if parser.grammar.len > before { parser.grammar.push(GrammarIssue { start: value.token.start, code: 1347 }); }
            return;
        }
        child = statement.next;
    }
}

recursive fn parse_function_body(parser: Parser&, source: const u8[:], class_body: bool = false,
                                 missing_brace: bool = false, statement_list: bool = false) -> i64 {
    let enclosing = parser.function_variable_scope;
    let enclosing_variables = parser.has_function_variables;
    let enclosing_file_statement = parser.file_statement;
    parser.file_statement = statement_list && !parser.namespace_body;
    parser.function_variable_scope = true;
    parser.has_function_variables = false;
    let body = if missing_brace { parse_block_contents(parser, source, parser.current, false, false) }
               else { parse_statement(parser, source, false, class_body, false, statement_list) };
    if body >= 0 { parser.statements[body].has_function_variables = parser.has_function_variables; }
    parser.function_variable_scope = enclosing;
    parser.has_function_variables = enclosing_variables;
    parser.file_statement = enclosing_file_statement;
    return body;
}

fn valid_embedded_statement(parser: Parser&, source: const u8[:], index: i64) -> bool {
    if index < 0 { return false; }
    var body = index;
    while parser.statements[body].kind == StatementKind.Labeled { body = parser.statements[body].child; }
    let statement .= parser.statements[body];
    let token = statement.token;
    // A modifier error takes precedence over the variable placement error.
    if statement.kind == StatementKind.Local && !statement.misplaced_modifier && !spells(source, token, "var") {
        parser.grammar.push(GrammarIssue { start: token.start, code: 1156, first_name: token.start });
    } else if statement.kind == StatementKind.TypeAlias {
        let name = parser.local_type_aliases[statement.child].name;
        parser.grammar.push(GrammarIssue { start: name.start, code: 1156, first_name: token.start });
    }
    return true;
}

fn starts_misplaced_member(source: const u8[:], token: Token) -> bool {
    if !spells(source, token, "static") && !spells(source, token, "private") &&
       !spells(source, token, "public") && !spells(source, token, "protected") { return false; }
    let name = scan(source, token.end);
    return name.kind == TokenKind.Identifier && !name.line_break && !spells(source, name, "in") &&
           !spells(source, name, "instanceof") && !spells(source, name, "as") && !spells(source, name, "satisfies");
}

fn misplaced_module_statement(parser: Parser&, token: Token, first: i64, code: i64, side_effect: bool = false) -> i64 {
    let last = parser.type_members.len - 1;
    // Only imports with a clause and re-exports in file-level statements
    // participate in dependency checks after the placement error.
    let module = if parser.file_statement && !side_effect && last >= first &&
                    parser.type_members[last].kind == TypeSyntaxKind.ImportSpecifier {
        parser.type_members[last].token.start
    } else { -1 };
    parser.grammar.push(GrammarIssue { start: token.start, code: code, first_name: module });
    return add_statement(parser, Statement { kind: StatementKind.Empty, token: token });
}

fn block_namespace(source: const u8[:], token: Token) -> bool {
    if !spells(source, token, "namespace") && !spells(source, token, "module") { return false; }
    let name = scan(source, token.end);
    return !name.line_break && (name.kind == TokenKind.String || (name.kind == TokenKind.Identifier &&
           !reserved_binding_name(source, name) &&
           (scan_spells(source, name.end, "{") || scan_spells(source, name.end, "."))));
}

// At the start of a statement list item, enclosing blocks and namespaces
// have already consumed their own closing braces.
fn recover_statement_closer(parser: Parser&, source: const u8[:]) -> bool {
    let token = parser.current;
    if token.kind != TokenKind.Punctuation ||
       (!spells(source, token, ")") && !spells(source, token, "]") && !spells(source, token, "}")) { return false; }
    recover_syntax(parser, "TS1128: Declaration or statement expected.");
    advance(parser, source);
    return true;
}

recursive fn parse_block_contents(parser: Parser&, source: const u8[:], token: Token,
                                  class_body: bool, namespace_block: bool) -> i64 {
    let opening_line = parser.consumed_line_breaks;
    let alias_start = parser.local_type_aliases.len;
    var head = -1;
    var tail = -1;
    while !spells(source, parser.current, "}") {
        if parser.current.kind == TokenKind.End {
            if parser.recovered.len > 0 {
                let last = parser.recovered[parser.recovered.len - 1];
                if last.start == source.len && last.message == "TS1160: Unterminated template literal." {
                    parser.recovered.pop();
                    recover_syntax(parser, "TS1005: '}' expected.");
                    return syntax_error(parser, last.start, last.message);
                }
            }
            return syntax_error(parser, parser.current.start, "TS1005: '}' expected.");
        }
        if recover_statement_closer(parser, source) { continue; }
        if starts_misplaced_member(source, parser.current) {
            // A function declaration can consume the modifier for a grammar
            // diagnostic. A method-like statement requires syntax recovery.
            if !class_body && spells(source, parser.current, "static") && scan_spells(source, parser.current.end, "function") {
                parser.grammar.push(GrammarIssue { start: parser.current.start, code: 1184 });
                advance(parser, source);
                continue;
            }
            recover_syntax(parser, "TS1128: Declaration or statement expected.");
            // In a method the class parser can resume at the next member.
            if class_body { break; }
            advance(parser, source);
            continue;
        }
        let exported = namespace_block && spells(source, parser.current, "export");
        if exported { advance(parser, source); }
        let child = parse_statement(parser, source, false, false, false, true, namespace_block);
        if child < 0 { return -1; }
        if exported { parser.statements[child].namespace_export = true; }
        if head < 0 { head = child; }
        else { parser.statements[tail].next = child; }
        tail = child;
    }
    let close = if spells(source, parser.current, "}") { advance(parser, source) } else { parser.current };
    for index in alias_start..parser.local_type_aliases.len {
        if parser.local_type_aliases[index].scope_start >= 0 { continue; }
        parser.local_type_aliases[index].scope_start = token.start;
        parser.local_type_aliases[index].scope_end = close.end;
    }
    let multiline = parser.consumed_line_breaks != opening_line;
    // At statement start the braces formed a block. Consume the stray
    // assignment token so the next statement can still be parsed.
    if !namespace_block && spells(source, close, "}") && spells(source, parser.current, "=") {
        recover_syntax(parser, "TS2809: Declaration or statement expected. This '=' follows a block of statements, so if you intended to write a destructuring assignment, you might need to wrap the whole assignment in parentheses.");
        advance(parser, source);
    }
    return add_statement(parser, Statement {
        kind: StatementKind.Block, token: token, child: head, multiline: multiline, scope_end: close.end,
    });
}

// A bare identifier immediately before another statement can be a misspelled
// keyword, or a keyword joined to its operand without a space.
fn recover_statement_keyword(parser: Parser&, source: const u8[:], token: Token) {
    let name = source[token.start..token.end];
    var best = (name.len * 2 / 5 + 1) * 10;
    var suggestion: const u8[:] = "";
    var prefix: const u8[:] = "";
    for word in ["abstract", "async", "await", "break", "case", "catch", "class", "const", "continue",
                 "debugger", "declare", "default", "do", "else", "enum", "export", "finally", "for",
                 "function", "if", "import", "interface", "let", "module", "namespace", "return",
                 "switch", "throw", "try", "type", "var", "while", "with", "yield"] {
        let score = property_spelling_distance(name, word, best);
        if score < best {
            best = score;
            suggestion = word;
        }
        if word.len > prefix.len && word.len < name.len && name[..word.len] == word { prefix = word; }
    }
    var suffix = name[..0];
    if suggestion.len == 0 && prefix.len > 0 {
        suggestion = prefix;
        suffix = name[prefix.len..];
    }
    if suggestion.len == 0 || suggestion == name {
        parser.recovered.push(ParseIssue { start: token.start, message: "TS1434: Unexpected keyword or identifier." });
    } else {
        parser.recovered.push(ParseIssue { start: token.start, message: "TS1435: Unknown keyword or identifier. Did you mean '",
                                           suggested_keyword: suggestion, keyword_suffix: suffix });
    }
}

recursive fn parse_statement(parser: Parser&, source: const u8[:], ambient: bool = false, class_body: bool = false,
                             namespace_block: bool = false, statement_list: bool = false, namespace_member: bool = false) -> i64 {
    if !statement_list {
        while recover_invalid_character(parser, source) {
            if parser.current.kind == TokenKind.End {
                return add_statement(parser, Statement { kind: StatementKind.Empty, token: parser.current });
            }
        }
        if spells(source, parser.current, "*") {
            recover_syntax(parser, "TS1109: Expression expected.");
            advance(parser, source);
        }
    }
    let token = parser.current;
    if spells(source, token, "var") && scan_spells(source, token.end, "(") {
        advance(parser, source);
        recover_syntax(parser, "TS1134: Variable declaration expected.");
        return parse_statement(parser, source);
    }
    if statement_list {
        let operator = expression_operator(source, token);
        let assignment = assignment_operator(source, operator);
        // A slash here can start a regexp, and a right shift is scanned
        // differently outside an expression. Leave both to expression recovery.
        if assignment != 0 && assignment != '/' &&
           assignment != ASSIGNMENT_SHIFT_RIGHT && assignment != ASSIGNMENT_SHIFT_UNSIGNED {
            recover_syntax(parser, "TS1128: Declaration or statement expected.");
            parser.current = operator;
            advance(parser, source);
            return add_statement(parser, Statement { kind: StatementKind.Empty, token: token });
        }
    }
    // A matching if consumes its else before control returns to the statement list.
    if statement_list && spells(source, token, "else") {
        recover_syntax(parser, "TS1128: Declaration or statement expected.");
        advance(parser, source);
        return add_statement(parser, Statement { kind: StatementKind.Empty, token: token });
    }
    // A switch consumes its own labels before entering parse_statement.
    // A stray case keyword leaves the expression for statement recovery.
    if spells(source, token, "case") {
        recover_syntax(parser, "TS1128: Declaration or statement expected.");
        advance(parser, source);
        if spells(source, parser.current, ":") || spells(source, parser.current, "=") {
            recover_syntax(parser, "TS1128: Declaration or statement expected.");
            advance(parser, source);
        }
        return add_statement(parser, Statement { kind: StatementKind.Empty, token: token });
    }
    if token.escaped && (spells(source, token, "if") || spells(source, token, "while") ||
       spells(source, token, "for") || spells(source, token, "do") || spells(source, token, "return") ||
       spells(source, token, "switch") || spells(source, token, "try") || spells(source, token, "throw") ||
       spells(source, token, "break") || spells(source, token, "continue") || spells(source, token, "const") ||
       spells(source, token, "var") || (spells(source, token, "let") && let_declaration_follows(source, token))) {
        recover_syntax(parser, "TS1260: Keywords cannot contain escape characters.");
    }
    let modifier = spells(source, token, "export") || spells(source, token, "declare");
    let keyword = if modifier { scan(source, token.end) } else { token };
    if block_namespace(source, keyword) {
        if modifier { advance(parser, source); }
        advance(parser, source);
        let name = advance(parser, source);
        let quoted = name.kind == TokenKind.String;
        // Placement depends on the immediate parent, even when the outer
        // namespace itself is misplaced. A with body has a dynamic scope.
        let declared = spells(source, token, "declare");
        if !parser.with_body {
            if namespace_member {
                if declared && parser.ambient_namespace {
                    parser.grammar.push(GrammarIssue { start: token.start, code: 1038 });
                }
                if quoted { parser.grammar.push(GrammarIssue { start: name.start, code: 2435 }); }
                else if spells(source, keyword, "module") {
                    parser.grammar.push(GrammarIssue { start: name.start, code: 1540 });
                }
            } else {
                parser.grammar.push(GrammarIssue {
                    start: token.start, code: if quoted { 1234 } else { 1235 },
                    first_name: if quoted && parser.file_statement { name.start } else { -1 },
                });
            }
        }
        let simple = !quoted && !spells(source, parser.current, ".");
        while spells(source, parser.current, ".") {
            advance(parser, source);
            if advance(parser, source).kind != TokenKind.Identifier { return -1; }
        }
        if quoted && finish_statement(parser, source) && !spells(source, parser.current, "{") {
            return add_statement(parser, Statement { kind: StatementKind.Empty, token: token });
        }
        if !spells(source, parser.current, "{") { return -1; }
        let previous_ambient = parser.ambient_namespace;
        parser.ambient_namespace = previous_ambient || declared || quoted;
        let body = parse_statement(parser, source, false, false, true);
        parser.ambient_namespace = previous_ambient;
        if body >= 0 { parser.statements[body].token = token; }
        // Despite TS1235 the name binds in the enclosing function, even
        // when the namespace occurs inside a nested block.
        if body >= 0 && simple {
            parser.has_function_variables = true;
            parser.statements[body].namespace_binding = parser.locals.len as i32;
            parser.locals.push(LocalDeclaration {
                name: name, type_start: 0, type_end: 0, mutable: false, namespace_block: body as i32,
            });
        }
        return body;
    }
    if spells(source, token, "import") {
        let next = scan(source, token.end);
        if !spells(source, next, "(") && !spells(source, next, ".") && !spells(source, next, "<") {
            let first = parser.type_members.len;
            if !parse_ambient_import(parser, source, false) { return -1; }
            return misplaced_module_statement(parser, token, first, 1232, next.kind == TokenKind.String);
        }
    }
    if spells(source, token, "private") || spells(source, token, "public") || spells(source, token, "protected") {
        let next = scan(source, token.end);
        if next.kind == TokenKind.Identifier && !next.line_break && !spells(source, next, "as") &&
           !spells(source, next, "satisfies") && !spells(source, next, "in") && !spells(source, next, "instanceof") {
            recover_syntax(parser, "TS1128: Declaration or statement expected.");
            advance(parser, source);
            return parse_statement(parser, source, ambient, class_body);
        }
    }
    if modifier {
        var next = keyword;
        if spells(source, token, "export") {
            if ambient_export_list_follows(next, source) || spells(source, next, "*") {
                let first = parser.type_members.len;
                advance(parser, source);
                let valid = if spells(source, next, "*") { parse_ambient_star_export(parser, source, token) }
                            else { parse_ambient_export_list(parser, source, token) };
                if !valid { return -1; }
                return misplaced_module_statement(parser, token, first, 1233);
            }
            if spells(source, next, "=") || spells(source, next, "default") {
                advance(parser, source);
                let assignment = spells(source, next, "=");
                next = scan(source, next.end);
                if assignment || (!spells(source, next, "class") && !spells(source, next, "function")) {
                    parser.grammar.push(GrammarIssue { start: token.start, code: if assignment { 1231 } else { 1258 } });
                    advance(parser, source);
                    if parse_expression(parser, source, 1) < 0 || !finish_statement(parser, source) { return -1; }
                    return add_statement(parser, Statement { kind: StatementKind.Empty, token: token });
                }
            }
        }
        var declared = spells(source, token, "declare");
        while spells(source, next, "declare") || spells(source, next, "export") {
            declared = declared || spells(source, next, "declare");
            next = scan(source, next.end);
        }
        let async_function = spells(source, next, "async") && scan_spells(source, next.end, "function");
        if spells(source, next, "var") || spells(source, next, "let") || spells(source, next, "const") ||
           spells(source, next, "function") || spells(source, next, "class") || async_function {
            parser.grammar.push(GrammarIssue { start: token.start, code: 1184 });
            while parser.current.start < next.start { advance(parser, source); }
            let declaration = parse_statement(parser, source, declared);
            if declaration >= 0 { parser.statements[declaration].misplaced_modifier = true; }
            return declaration;
        }
    }
    if token.kind == TokenKind.Identifier && scan_spells(source, token.end, ":") {
        parser.has_flow = true;
        advance(parser, source);
        if parser.class_static_block && spells(source, token, "await") {
            recover_syntax(parser, "TS1109: Expression expected.");
        }
        advance(parser, source);
        let namespace_declaration = block_namespace(source, parser.current);
        let child = parse_statement(parser, source);
        if child < 0 { return -1; }
        let kind = parser.statements[child].kind;
        if namespace_declaration || kind == StatementKind.Local || kind == StatementKind.Function || kind == StatementKind.Class ||
           kind == StatementKind.Enum || kind == StatementKind.TypeAlias {
            parser.grammar.push(GrammarIssue { start: token.start, code: 1344 });
        }
        return add_statement(parser, Statement { kind: StatementKind.Labeled, token: token, child: child });
    }
    if spells(source, token, "type") {
        let name = scan(source, token.end);
        let next = if name.kind == TokenKind.Identifier && !name.line_break { scan(source, name.end) } else { name };
        let generic = spells(source, next, "<");
        if name.kind == TokenKind.Identifier && !name.line_break &&
           (generic || spells(source, next, "=") || spells(source, next, ";")) {
            advance(parser, source);
            advance(parser, source);
            typescript_only_declaration(parser, name, "type");
            check_type_declaration_name(parser, source, name, 2457);
            let generic_start = parser.type_members.len;
            if generic && parse_type_parameters(parser, source, false, false) < 0 { return -1; }
            if spells(source, parser.current, ";") {
                recover_syntax(parser, "TS1005: '=' expected.");
                return parse_statement(parser, source);
            }
            if !spells(source, parser.current, "=") { return -1; }
            if parser.class_static_block && spells(source, name, "await") {
                recover_syntax(parser, "TS1109: Expression expected.");
            }
            advance(parser, source);
            let start = parser.type_members.len;
            if !parse_alias_rhs(parser, source) || !finish_statement(parser, source) { return -1; }
            let alias = parser.local_type_aliases.len;
            parser.local_type_aliases.push(LocalTypeAlias {
                name: name, type_start: start, type_end: parser.type_members.len, generic_start: generic_start,
            });
            return add_statement(parser, Statement { kind: StatementKind.TypeAlias, token: token, child: alias });
        }
    }
    if spells(source, token, "interface") {
        let name = scan(source, token.end);
        if name.kind == TokenKind.Identifier && !name.line_break {
            advance(parser, source);
            advance(parser, source);
            typescript_only_declaration(parser, name, "interface");
            check_type_declaration_name(parser, source, name, 2427);
            let generic_start = parser.type_members.len;
            if spells(source, parser.current, "<") && parse_type_parameters(parser, source, false, false) < 0 { return -1; }
            let start = parser.type_members.len;
            parser.type_members.push(TypeSyntax { kind: TypeSyntaxKind.Object, token: token });
            if !parse_interface_body(parser, source) { return -1; }
            parser.type_members[start].base_end = parser.type_members.len;
            parser.type_members[start].end = parser.type_members.len;
            let alias = parser.local_type_aliases.len;
            parser.local_type_aliases.push(LocalTypeAlias {
                name: name, type_start: start, type_end: parser.type_members.len, generic_start: generic_start,
            });
            return add_statement(parser, Statement { kind: StatementKind.TypeAlias, token: token, child: alias });
        }
    }
    if ambient_enum_follows(source, token) {
        let constant = spells(source, token, "const");
        let keyword = if constant { advance(parser, source); advance(parser, source) }
                      else { advance(parser, source) };
        typescript_only_declaration(parser, parser.current, "enum");
        if parser.class_static_block && spells(source, parser.current, "await") {
            recover_syntax(parser, "TS1003: Identifier expected.");
        }
        let name = advance(parser, source);
        var declaration = Declaration {
            keyword: keyword, name: name, type_start: 0, type_end: 0, alias: false,
            exported: false, export_list: false, module_import: false,
            starts_statement: true, ends_statement: true, initializer: -1, const_enum: constant,
        };
        if !parse_enum(parser, source, declaration) { return -1; }
        let index = parser.local_classes.len;
        parser.local_classes.push(declaration);
        let binding = parser.locals.len;
        parser.locals.push(LocalDeclaration {
            name: name, type_start: 0, type_end: 0, mutable: false, enum_binding: index as i32,
        });
        return add_statement(parser, Statement {
            kind: StatementKind.Enum, token: token, child: binding, alternate: binding + 1,
        });
    }
    var function_declaration = spells(source, token, "function");
    if spells(source, token, "async") {
        let next = scan(source, token.end);
        function_declaration = !next.line_break && spells(source, next, "function");
    }
    if function_declaration {
        var initializer = parse_expression(parser, source, PRECEDENCE_FUNCTION_DECLARATION);
        if initializer < 0 { return -1; }
        var function = parser.expressions[initializer];
        if function.kind != ExpressionKind.Arrow || function.alternate < 0 { return -1; }
        let name = parser.expressions[function.alternate].token;
        // The implementation is the only runtime binding. Keep its signatures
        // in source order through the binding links on these arrow expressions.
        var signatures = -1;
        var tail = -1;
        while function.body < 0 {
            if signatures < 0 { signatures = initializer; }
            else { parser.expressions[tail].binding = initializer; }
            tail = initializer;
            var next = parser.current;
            if spells(source, next, "async") { next = scan(source, next.end); }
            var candidate = scan(source, next.end);
            if spells(source, candidate, "*") { candidate = scan(source, candidate.end); }
            if !spells(source, next, "function") || !spells(source, candidate, source[name.start..name.end]) {
                // Keep the complete signature list on a bodyless binding.
                // Leave the following declaration for the enclosing block.
                initializer = add_expression(parser, function);
                break;
            }
            initializer = parse_expression(parser, source, PRECEDENCE_FUNCTION_DECLARATION);
            if initializer < 0 { return -1; }
            function = parser.expressions[initializer];
            if function.kind != ExpressionKind.Arrow || function.alternate < 0 ||
               !spells(source, parser.expressions[function.alternate].token, source[name.start..name.end]) { return -1; }
        }
        parser.expressions[initializer].binding = signatures;
        if ambient && function.body >= 0 {
            parser.grammar.push(GrammarIssue { start: parser.statements[function.body].token.start, code: 1183 });
        }
        let binding = parser.locals.len;
        parser.locals.push(LocalDeclaration {
            name: name, type_start: 0, type_end: 0, initializer: initializer, function_binding: true,
        });
        return add_statement(parser, Statement {
            kind: StatementKind.Function, ambient_function: ambient, token: function.token,
            expression: initializer, child: binding, alternate: binding + 1,
        });
    }
    let decorators = if spells(source, token, "@") { parse_decorators(parser, source) } else { -1 };
    if decorators == -2 { return -1; }
    let start_token = parser.current;
    let abstract_class = if spells(source, start_token, "abstract") {
        let next = scan(source, start_token.end);
        spells(source, next, "class") && (decorators >= 0 || !next.line_break)
    } else { false };
    if abstract_class || spells(source, start_token, "class") {
        if abstract_class { advance(parser, source); }
        let keyword = advance(parser, source);
        let name = advance(parser, source);
        if name.kind != TokenKind.Identifier { return -1; }
        let start = parser.class_members.len;
        let binding = parser.locals.len;
        parser.locals.push(LocalDeclaration { name: name, type_start: 0, type_end: 0, class_binding: true });
        var declaration = Declaration {
            keyword: keyword, name: name, type_start: 0, type_end: 0, alias: false,
            exported: false, export_list: false, module_import: false,
            statement_start: token.start, starts_statement: true, ends_statement: true, initializer: -1,
            local_class: true, decorators: decorators,
            abstract_start: if abstract_class { start_token.start } else { -1 },
        };
        if !parse_class(parser, source, declaration) { return -1; }
        let index = store_local_class(parser, declaration, start);
        parser.locals[binding].initialization_end = parser.current.start;
        return add_statement(parser, Statement {
            kind: StatementKind.Class, token: token, expression: index, child: binding, alternate: binding + 1,
        });
    }
    if decorators >= 0 { return -1; }
    if spells(source, token, "try") || spells(source, token, "catch") || spells(source, token, "finally") {
        parser.has_flow = true;
        var body = -1;
        if spells(source, token, "try") {
            advance(parser, source);
            if !spells(source, parser.current, "{") {
                if parser.current.kind == TokenKind.End {
                    return syntax_error(parser, parser.current.start, "TS1005: '{' expected.");
                }
                recover_syntax(parser, "TS1005: '{' expected.");
                return add_statement(parser, Statement { kind: StatementKind.Empty, token: token });
            }
            body = parse_statement(parser, source);
            if body < 0 { return -1; }
        } else {
            // Keep a following finally clause attached to its catch.
            recover_syntax(parser, "TS1005: 'try' expected.");
            body = add_statement(parser, Statement { kind: StatementKind.Empty, token: token });
        }
        var handler = -1;
        var binding = -1;
        if spells(source, parser.current, "catch") {
            let keyword = advance(parser, source);
            if spells(source, parser.current, "(") && scan_spells(source, parser.current.end, ")") {
                advance(parser, source);
                recover_syntax(parser, "TS1003: Identifier expected.");
                advance(parser, source);
            } else if spells(source, parser.current, "(") {
                advance(parser, source);
                let name = advance(parser, source);
                let local = parser.locals.len;
                var pattern = -1;
                if name.kind == TokenKind.Identifier {
                    parser.locals.push(LocalDeclaration { name: name, type_start: 0, type_end: 0, binding_owner: keyword.start });
                } else {
                    if spells(source, name, "{") { pattern = parse_object_binding(parser, source, name, true, true, keyword.start); }
                    if spells(source, name, "[") { pattern = parse_array_binding(parser, source, name, true, true, keyword.start); }
                    if pattern < 0 { return -1; }
                }
                let start = parser.type_members.len;
                if spells(source, parser.current, ":") {
                    advance(parser, source);
                    typescript_only_annotation(parser);
                    if !parse_type_members(parser, source) { return -1; }
                }
                let type_end = parser.type_members.len;
                let local_end = parser.locals.len;
                if spells(source, parser.current, "=") {
                    advance(parser, source);
                    if start == type_end || (start + 1 == type_end &&
                       (spells(source, parser.type_members[start].token, "any") ||
                        spells(source, parser.type_members[start].token, "unknown"))) {
                        parser.grammar.push(GrammarIssue { start: parser.current.start, code: 1197 });
                    }
                    if parse_expression(parser, source, 1) < 0 { return -1; }
                }
                if !spells(source, parser.current, ")") { return -1; }
                let close = advance(parser, source);
                for index in local..local_end {
                    if parser.locals[index].binding_owner != keyword.start { continue; }
                    parser.locals[index].catch_parameter = true;
                    parser.locals[index].binding_root = pattern;
                    parser.locals[index].initialization_end = close.end;
                }
                if pattern >= 0 {
                    parser.expressions[pattern].type_start = start;
                    parser.expressions[pattern].type_end = type_end;
                } else {
                    parser.locals[local].type_start = start;
                    parser.locals[local].type_end = type_end;
                }
                binding = add_statement(parser, Statement {
                    kind: StatementKind.Local, token: keyword, child: local, alternate: local_end, expression: pattern,
                });
            }
            if !spells(source, parser.current, "{") { return -1; }
            handler = parse_statement(parser, source);
            if handler < 0 { return -1; }
        }
        var cleanup = -1;
        if spells(source, parser.current, "finally") {
            advance(parser, source);
            if !spells(source, parser.current, "{") {
                recover_syntax(parser, "TS1005: '{' expected.");
                return body;
            }
            cleanup = parse_statement(parser, source);
            if cleanup < 0 { return -1; }
        }
        if handler < 0 && cleanup < 0 {
            recover_syntax(parser, "TS1472: 'catch' or 'finally' expected.");
            return body;
        }
        return add_statement(parser, Statement {
            kind: StatementKind.Try, token: token, child: body, alternate: handler,
            catch_binding: binding, finally_body: cleanup,
        });
    }
    if spells(source, token, "{") {
        advance(parser, source);
        return parse_block_contents(parser, source, token, class_body, namespace_block);
    }
    if spells(source, token, "if") {
        parser.has_flow = true;
        advance(parser, source);
        if !spells(source, parser.current, "(") {
            return syntax_error(parser, parser.current.start, "TS1005: '(' expected.");
        }
        advance(parser, source);
        let condition = parse_sequence(parser, source);
        if condition < 0 { return -1; }
        if parser.current.kind == TokenKind.Identifier && assignment_assertion(parser.expressions[condition].kind) {
            // After a broken assertion the condition has already ended.
            // Parse the remaining expression up to the stray closing paren.
            recover_syntax(parser, "TS1005: ')' expected.");
            let extra = parse_sequence(parser, source);
            if extra < 0 { return -1; }
            if parser.expressions[extra].kind == ExpressionKind.Leaf {
                if parser.current.kind == TokenKind.Identifier {
                    recover_syntax(parser, "TS1434: Unexpected keyword or identifier.");
                    advance(parser, source);
                }
                if spells(source, parser.current, ")") { recover_syntax(parser, "TS1128: Declaration or statement expected."); }
            } else if spells(source, parser.current, ")") { recover_syntax(parser, "TS1005: ';' expected."); }
        }
        if !spells(source, parser.current, ")") {
            if parser.current.kind == TokenKind.End {
                var previous = token;
                while previous.end < parser.current.start {
                    let next = scan(source, previous.end);
                    if next.kind == TokenKind.End || next.end <= previous.end { break; }
                    previous = next;
                }
                parser.recovered.push(ParseIssue { start: previous.end, message: "TS1109: Expression expected." });
            }
            return syntax_error(parser, parser.current.start, "TS1005: ')' expected.");
        }
        advance(parser, source);
        let child = parse_statement(parser, source);
        if !valid_embedded_statement(parser, source, child) { return -1; }
        var alternate = -1;
        if spells(source, parser.current, "else") {
            advance(parser, source);
            alternate = parse_statement(parser, source);
            if !valid_embedded_statement(parser, source, alternate) { return -1; }
        }
        return add_statement(parser, Statement {
            kind: StatementKind.If, token: token, expression: condition, child: child, alternate: alternate,
        });
    }
    if spells(source, token, "switch") {
        parser.has_flow = true;
        advance(parser, source);
        if !spells(source, parser.current, "(") { return -1; }
        advance(parser, source);
        let subject = parse_sequence(parser, source);
        if subject < 0 || !spells(source, parser.current, ")") { return -1; }
        advance(parser, source);
        if !spells(source, parser.current, "{") { return -1; }
        advance(parser, source);
        var first = -1;
        var last = -1;
        var defaults = 0;
        while !spells(source, parser.current, "}") {
            if parser.current.kind == TokenKind.End {
                recover_syntax(parser, "TS1005: '}' expected.");
                break;
            }
            if !spells(source, parser.current, "case") && !spells(source, parser.current, "default") {
                recover_syntax(parser, "TS1130: 'case' or 'default' expected.");
                // Discard stray separators, but let the enclosing block
                // resume at a statement outside the switch's clause list.
                if spells(source, parser.current, ";") { advance(parser, source); continue; }
                break;
            }
            let label = advance(parser, source);
            if label.escaped {
                parser.recovered.push(ParseIssue { start: label.start, message: "TS1260: Keywords cannot contain escape characters." });
            }
            var test = -1;
            if spells(source, label, "case") {
                if spells(source, parser.current, ":") { recover_syntax(parser, "TS1109: Expression expected."); }
                else {
                    test = parse_sequence(parser, source);
                    if test < 0 { return -1; }
                }
            } else {
                defaults += 1;
                if defaults == 2 { parser.grammar.push(GrammarIssue { start: label.start, code: 1113 }); }
            }
            if spells(source, parser.current, ":") { advance(parser, source); }
            else { recover_syntax(parser, "TS1005: ':' expected."); }
            var head = -1;
            var tail = -1;
            while parser.current.kind != TokenKind.End &&
                  !spells(source, parser.current, "}") && !spells(source, parser.current, "case") &&
                  !spells(source, parser.current, "default") {
                let child = parse_statement(parser, source, false, false, false, true);
                if child < 0 { return -1; }
                if head < 0 { head = child; }
                else { parser.statements[tail].next = child; }
                tail = child;
            }
            let clause = add_statement(parser, Statement {
                kind: StatementKind.Case, token: label, expression: test, child: head,
            });
            if first < 0 { first = clause; }
            else { parser.statements[last].next = clause; }
            last = clause;
        }
        let close = if spells(source, parser.current, "}") { advance(parser, source) } else { parser.current };
        return add_statement(parser, Statement {
            kind: StatementKind.Switch, token: token, expression: subject, child: first, scope_end: close.end,
        });
    }
    if spells(source, token, "for") { return parse_for(parser, source); }
    if spells(source, token, "with") {
        advance(parser, source);
        if !spells(source, parser.current, "(") { return -1; }
        advance(parser, source);
        let subject = parse_sequence(parser, source);
        if subject < 0 || !spells(source, parser.current, ")") { return -1; }
        advance(parser, source);
        let outer = parser.with_body;
        parser.with_body = true;
        let body = parse_statement(parser, source);
        parser.with_body = outer;
        if body < 0 { return -1; }
        parser.grammar.push(GrammarIssue { start: token.start, code: 1101 });
        return add_statement(parser, Statement { kind: StatementKind.With, token: token, expression: subject, child: body });
    }
    if spells(source, token, "while") || spells(source, token, "do") {
        return parse_loop(parser, source);
    }
    if spells(source, token, "break") || spells(source, token, "continue") {
        advance(parser, source);
        let invalid_label = parser.class_static_block && !parser.current.line_break && spells(source, parser.current, "await");
        if invalid_label { recover_syntax(parser, "TS1003: Identifier expected."); }
        let label = if !parser.current.line_break && parser.current.kind == TokenKind.Identifier {
            advance(parser, source).start
        } else { -1 };
        if invalid_label { recover_syntax(parser, "TS1109: Expression expected."); }
        if !finish_statement(parser, source) { return -1; }
        let kind = if spells(source, token, "break") { StatementKind.Break } else { StatementKind.Continue };
        return add_statement(parser, Statement { kind: kind, token: token, jump_label: label });
    }
    if spells(source, token, ";") {
        advance(parser, source);
        return add_statement(parser, Statement { kind: StatementKind.Empty, token: token });
    }
    if spells(source, token, "debugger") {
        advance(parser, source);
        if !finish_statement(parser, source) { return -1; }
        return add_statement(parser, Statement { kind: StatementKind.Debugger, token: token });
    }
    if spells(source, token, "throw") {
        advance(parser, source);
        if parser.current.line_break {
            parser.grammar.push(GrammarIssue { start: token.end, code: 1142 });
            return add_statement(parser, Statement { kind: StatementKind.Throw, token: token });
        }
        if spells(source, parser.current, ";") {
            recover_syntax(parser, "TS1109: Expression expected.");
            advance(parser, source);
            return add_statement(parser, Statement { kind: StatementKind.Throw, token: token });
        }
        let expression = parse_sequence(parser, source);
        if expression < 0 || !finish_statement(parser, source) { return -1; }
        return add_statement(parser, Statement {
            kind: StatementKind.Throw, token: token, expression: expression,
        });
    }
    if spells(source, token, "return") {
        advance(parser, source);
        var expression = -1;
        if parser.current.kind != TokenKind.End && !parser.current.line_break &&
           !spells(source, parser.current, ";") && !spells(source, parser.current, "}") {
            expression = parse_sequence(parser, source);
            if expression < 0 { return -1; }
        }
        if !finish_statement(parser, source) { return -1; }
        return add_statement(parser, Statement {
            kind: StatementKind.Return, token: token, expression: expression,
        });
    }
    let statement = parse_simple_statement(parser, source, true, false, true, ambient);
    if statement < 0 { return -1; }
    if !finish_statement(parser, source) {
        // Resume at the next block or expression after a misplaced colon.
        if spells(source, token, "await") && (spells(source, parser.current, "{") || spells(source, parser.current, "~")) {
            parser.recovered.push(ParseIssue { start: token.start, message: "TS1434: Unexpected keyword or identifier." });
        } else if spells(source, token, "await") && spells(source, parser.current, "=>") {
            recover_syntax(parser, "TS1005: ';' expected.");
            advance(parser, source);
        } else if token.kind == TokenKind.Identifier && token.end == parser.previous_end &&
                  spells(source, parser.current, "@") && scan(source, parser.current.end).kind == TokenKind.Invalid {
            parser.recovered.push(ParseIssue { start: token.start, message: "TS1434: Unexpected keyword or identifier." });
            advance(parser, source);
            recover_invalid_character(parser, source, "TS1109: Expression expected.");
        } else if recover_invalid_character(parser, source) {
            while recover_invalid_character(parser, source) {}
        } else if token.kind == TokenKind.Identifier && token.end == parser.previous_end &&
                  starts_misplaced_member(source, parser.current) {
            parser.recovered.push(ParseIssue { start: token.start, message: "TS1434: Unexpected keyword or identifier." });
            recover_syntax(parser, "TS1128: Declaration or statement expected.");
            advance(parser, source);
        } else if spells(source, token, "global") && token.end == parser.previous_end &&
                  parser.current.kind == TokenKind.Identifier {
            recover_syntax(parser, "TS1005: ';' expected.");
        } else if token.kind == TokenKind.Identifier && token.end == parser.previous_end && !spells(source, token, "#") &&
                  (parser.current.kind == TokenKind.Identifier || parser.current.kind == TokenKind.Number ||
                   parser.current.kind == TokenKind.String || spells(source, parser.current, "{")) {
            recover_statement_keyword(parser, source, token);
        } else if spells(source, parser.current, "{") || parser.current.kind == TokenKind.Number ||
           ((parser.recovered.len > 0 || spells(source, token, "await")) && parser.current.kind == TokenKind.Identifier) {
            recover_syntax(parser, "TS1005: ';' expected.");
        } else if spells(source, parser.current, ":") {
            recover_syntax(parser, "TS1005: ';' expected.");
            advance(parser, source);
        } else { return -1; }
    }
    return statement;
}

// A property access requires a parenthesized update. In a variable list
// each following identifier starts another binding after a missing comma.
fn recover_postfix_property(parser: Parser&, source: const u8[:], terminator: ExpressionEnd) -> bool {
    var binding = false;
    while spells(source, parser.current, ".") || spells(source, parser.current, "?.") {
        if terminator == ExpressionEnd.Argument {
            recover_syntax(parser, "TS1005: ',' expected.");
            break;
        }
        if terminator != ExpressionEnd.Statement && terminator != ExpressionEnd.Variable { break; }
        if parser.current.line_break {
            recover_syntax(parser, "TS1128: Declaration or statement expected.");
            break;
        }
        if terminator == ExpressionEnd.Statement {
            recover_syntax(parser, "TS1005: ';' expected.");
            break;
        }
        recover_syntax(parser, "TS1005: ',' expected.");
        if scan(source, parser.current.end).kind != TokenKind.Identifier { break; }
        advance(parser, source);
        advance(parser, source);
        binding = true;
    }
    return binding;
}

// A second update starts a new expression. A parenthesized inner
// expression is checked as an invalid write target instead.
fn recover_update_operator(parser: Parser&, source: const u8[:], operator: Token, terminator: ExpressionEnd) {
    let message = if list_expression(terminator) { "TS1005: ',' expected." }
                  else if terminator == ExpressionEnd.Statement { "TS1005: ';' expected." } else { "TS1005: ')' expected." };
    parser.recovered.push(ParseIssue { start: operator.start, message: message });
    let next = scan(source, operator.end);
    if next.kind == TokenKind.Identifier && parser.current.start == next.start && !next.line_break {
        advance(parser, source);
    }
    if next.kind == TokenKind.End || spells(source, next, ";") || spells(source, next, ")") ||
       spells(source, next, "}") || spells(source, next, "+") || spells(source, next, "-") {
        let start = if next.kind == TokenKind.End { operator.end } else { next.start };
        parser.recovered.push(ParseIssue { start: start,
            message: if terminator == ExpressionEnd.Group && spells(source, next, ")") { "TS1005: ';' expected." }
                     else { "TS1109: Expression expected." } });
    }
}

fn update_operator(source: const u8[:], token: const Token&) -> bool {
    if token.kind != TokenKind.Punctuation || token.end - token.start != 2 { return false; }
    let byte = source[token.start];
    return (byte == '+' || byte == '-') && source[token.start + 1] == byte;
}

fn assignment_operator(source: const u8[:], token: const Token&) -> u8 {
    if token.kind != TokenKind.Punctuation { return 0; }
    let size = token.end - token.start;
    let byte = source[token.start];
    if source[token.end - 1] != '=' { return 0; }
    if size == 1 { return '='; }
    if size == 2 {
        if byte == '&' { return ASSIGNMENT_BITWISE_AND; }
        if byte == '|' { return ASSIGNMENT_BITWISE_OR; }
        if byte == '+' || byte == '-' || byte == '*' || byte == '/' || byte == '%' || byte == '^' {
            return byte;
        }
        return 0;
    }
    if source[token.start + 1] != byte { return 0; }
    if size == 3 {
        if byte == '*' { return ASSIGNMENT_EXPONENT; }
        if byte == '<' { return ASSIGNMENT_SHIFT_LEFT; }
        if byte == '>' { return ASSIGNMENT_SHIFT_RIGHT; }
        if byte == '?' || byte == '&' || byte == '|' { return byte; }
    }
    if size == 4 && byte == '>' && source[token.start + 2] == '>' { return ASSIGNMENT_SHIFT_UNSIGNED; }
    return 0;
}

fn assignment_operand(expressions: const Expression[:], index: i64) -> i64 {
    var current = index;
    while expressions[current].kind == ExpressionKind.NonNullAssertion || expressions[current].kind == ExpressionKind.Group {
        current = expressions[current].left;
    }
    return current;
}

fn assignment_assertion(kind: ExpressionKind) -> bool {
    return kind == ExpressionKind.TypeAssertion || kind == ExpressionKind.Satisfies;
}

fn erased_assignment_operand(expressions: const Expression[:], index: i64) -> i64 {
    var current = assignment_operand(expressions, index);
    while assignment_assertion(expressions[current].kind) {
        current = assignment_operand(expressions, expressions[current].left);
    }
    return current;
}

fn valid_assignment_target(source: const u8[:], expressions: const Expression[:], index: i64) -> bool {
    let operand = assignment_operand(expressions, index);
    var target = operand;
    if assignment_assertion(expressions[operand].kind) {
        var outer = index;
        while expressions[outer].kind == ExpressionKind.NonNullAssertion { outer = expressions[outer].left; }
        if expressions[outer].kind != ExpressionKind.Group { return false; }
        target = erased_assignment_operand(expressions, operand);
    }
    let expression .= expressions[target];
    if expression.kind == ExpressionKind.Property || expression.kind == ExpressionKind.Element { return true; }
    return expression.kind == ExpressionKind.Leaf && expression.token.kind == TokenKind.Identifier &&
           literal_type(source, expression.token) == TYPE_UNKNOWN;
}

fn assignment_pattern(kind: ExpressionKind) -> bool {
    return kind == ExpressionKind.Object || kind == ExpressionKind.Array;
}

fn assignment_default(source: const u8[:], expression: const Expression&) -> bool {
    return expression.kind == ExpressionKind.BindingDefault ||
           (expression.kind == ExpressionKind.Assignment && spells(source, expression.token, "="));
}

recursive fn valid_assignment_pattern(source: const u8[:], expressions: const Expression[:], index: i64) -> bool {
    let pattern .= expressions[assignment_operand(expressions, index)];
    if !assignment_pattern(pattern.kind) { return false; }
    var next = pattern.left;
    while next >= 0 {
        let member .= expressions[next];
        if member.left >= 0 {
            let target .= expressions[member.left];
            let rest = spells(source, member.token, "...");
            let defaulted = assignment_default(source, target);
            let destination = if defaulted { target.left } else { member.left };
            // The checker diagnoses invalid object rest targets at the operand.
            if !(rest && pattern.kind == ExpressionKind.Object) &&
               !valid_assignment_target(source, expressions, destination) &&
               !valid_assignment_pattern(source, expressions, destination) { return false; }
        }
        next = member.right;
    }
    return true;
}

recursive fn parse_object_binding(parser: Parser&, source: const u8[:], open: Token,
                                 local: bool, mutable: bool, binding_owner: i64 = -1) -> i64 {
    var head = -1;
    var tail = -1;
    var trailing_comma = false;
    let multiline = parser.current.line_break;
    while !spells(source, parser.current, "}") {
        let key = advance(parser, source);
        let rest = spells(source, key, "...");
        var computed_key = -1;
        if spells(source, key, "[") {
            computed_key = parse_expression(parser, source, 1);
            if computed_key < 0 || !spells(source, parser.current, "]") { return -1; }
            advance(parser, source);
        } else if !rest && key.kind != TokenKind.Identifier && key.kind != TokenKind.String &&
                  key.kind != TokenKind.Number && key.kind != TokenKind.BigInt { return -1; }
        if !rest && key.kind == TokenKind.Identifier && spells(source, parser.current, "?") {
            recover_syntax(parser, "TS1005: ',' expected.");
            advance(parser, source);
            if !spells(source, parser.current, "}") {
                recover_syntax(parser, "TS1180: Property destructuring pattern expected.");
            }
        }
        var name = key;
        if rest {
            name = advance(parser, source);
            if spells(source, parser.current, ":") {
                advance(parser, source);
                name = advance(parser, source);
                parser.grammar.push(GrammarIssue { start: name.start, code: 2566 });
            }
        } else if spells(source, parser.current, ":") {
            advance(parser, source);
            if reserved_binding_name(source, parser.current) {
                // Recover the keyword as the start of the next property.
                parser.recovered.push(ParseIssue { start: parser.current.start, message: "", grammar_code: 1359 });
                continue;
            }
            if parser.current.kind == TokenKind.String || parser.current.kind == TokenKind.Number ||
               parser.current.kind == TokenKind.BigInt {
                // A literal can start the next property but cannot be a binding name.
                recover_syntax(parser, "TS1003: Identifier expected.");
                continue;
            }
            name = advance(parser, source);
        } else if computed_key >= 0 || key.kind == TokenKind.String || key.kind == TokenKind.Number ||
                  key.kind == TokenKind.BigInt || reserved_binding_name(source, key) {
            recover_syntax(parser, "TS1005: ':' expected.");
            if parser.current.kind == TokenKind.Identifier { name = advance(parser, source); }
            else {
                if spells(source, parser.current, "=") {
                    advance(parser, source);
                    if parse_expression(parser, source, 1) < 0 { return -1; }
                }
                if spells(source, parser.current, ",") || spells(source, parser.current, ";") { advance(parser, source); }
                else if !spells(source, parser.current, "}") && parser.current.kind != TokenKind.String &&
                        parser.current.kind != TokenKind.Number { return -1; }
                continue;
            }
        }
        var value = -1;
        if !rest && spells(source, name, "{") {
            value = parse_object_binding(parser, source, name, local, mutable, binding_owner);
            if value < 0 { return -1; }
        } else if !rest && spells(source, name, "[") {
            value = parse_array_binding(parser, source, name, local, mutable, binding_owner, true);
            if value < 0 { return -1; }
        } else {
            if name.kind != TokenKind.Identifier || literal_type(source, name) != TYPE_UNKNOWN { return -1; }
            if local {
                parser.locals.push(LocalDeclaration { name: name, type_start: 0, type_end: 0, mutable: mutable, binding_owner: binding_owner });
            }
            value = add_expression(parser, Expression { kind: ExpressionKind.Leaf, token: name });
        }
        value = parse_binding_default(parser, source, value, rest);
        if value < 0 { return -1; }
        let member = add_expression(parser, Expression {
            kind: ExpressionKind.ObjectMember, token: key, left: value, alternate: computed_key,
        });
        if head < 0 { head = member; }
        else { parser.expressions[tail].right = member; }
        tail = member;
        if spells(source, parser.current, ";") {
            recover_syntax(parser, "TS1005: ',' expected.");
            advance(parser, source);
            continue;
        }
        if !spells(source, parser.current, ",") { break; }
        let comma = advance(parser, source);
        trailing_comma = spells(source, parser.current, "}");
        if rest {
            parser.grammar.push(GrammarIssue { start: if trailing_comma { comma.start } else { name.start },
                                              code: if trailing_comma { 1013 } else { 2462 } });
        }
    }
    if !spells(source, parser.current, "}") { return -1; }
    let close = advance(parser, source);
    return add_expression(parser, Expression {
        kind: ExpressionKind.Object, token: open, left: head,
        multiline: multiline || close.line_break, trailing_comma: trailing_comma,
    });
}

fn let_declaration_follows(source: const u8[:], keyword: Token) -> bool {
    let next = scan(source, keyword.end);
    if next.kind == TokenKind.Identifier { return !reserved_binding_name(source, next); }
    return spells(source, next, "[") || spells(source, next, "{");
}

fn parse_simple_statement(parser: Parser&, source: const u8[:], allow_local: bool,
                           for_initializer: bool = false, allow_comma: bool = false, ambient: bool = false) -> i64 {
    let token = parser.current;
    if allow_comma && spells(source, token, "]") {
        return syntax_error(parser, token.start, "TS1128: Declaration or statement expected.");
    }
    let resource = if allow_local { resource_declaration_kind(source, token, for_initializer) } else { ResourceKind.None };
    let variable = spells(source, token, "var");
    let function_scoped = variable && parser.function_variable_scope;
    let lexical = spells(source, token, "let") && (for_initializer || let_declaration_follows(source, token));
    if allow_local && (resource != ResourceKind.None || lexical || spells(source, token, "const") ||
       ((for_initializer || function_scoped) && variable)) {
        if function_scoped {
            parser.has_function_variables = true;
            parser.has_flow = true;
        }
        advance(parser, source);
        let keyword = if resource == ResourceKind.Async { advance(parser, source) } else { token };
        let separator = parser.current;
        var empty = spells(source, separator, ";") || (for_initializer && spells(source, separator, "in"));
        if for_initializer && spells(source, separator, "of") {
            let next = scan(source, separator.end);
            // In "of of)" the last identifier is the iterable. With an operand
            // after the second "of", the first one is the binding instead.
            empty = next.kind == TokenKind.Identifier && !spells(source, next, "in") &&
                    (!spells(source, next, "of") || scan_spells(source, next.end, ")"));
        }
        if empty {
            parser.grammar.push(GrammarIssue { start: keyword.end, code: 1123 });
            return add_statement(parser, Statement {
                kind: StatementKind.Local, token: token, child: parser.locals.len, alternate: parser.locals.len,
            });
        }
        let start = parser.locals.len;
        var iteration_pattern = -1;
        loop {
            let name = advance(parser, source);
            let array_pattern = spells(source, name, "[");
            if array_pattern || spells(source, name, "{") {
                let first = parser.locals.len;
                let mutable = resource == ResourceKind.None && !spells(source, token, "const");
                let pattern = if array_pattern { parse_array_binding(parser, source, name, true, mutable, token.start) }
                              else { parse_object_binding(parser, source, name, true, mutable, token.start) };
                let last = parser.locals.len;
                if pattern < 0 { return -1; }
                for local in first..last {
                    if parser.locals[local].binding_owner == token.start {
                        parser.locals[local].function_scoped = function_scoped;
                    }
                }
                if spells(source, parser.current, ":") {
                    advance(parser, source);
                    let type_start = parser.type_members.len;
                    if !parse_declared_type(parser, source, name, 1333) { return -1; }
                    parser.expressions[pattern].type_start = type_start;
                    parser.expressions[pattern].type_end = parser.type_members.len;
                }
                if for_initializer && variable_iteration_kind(source, parser.current) != StatementKind.For {
                    iteration_pattern = pattern;
                    break;
                }
                // Empty patterns still evaluate their initializer and must be emitted.
                // The opening token marks a pattern without a name to bind.
                if last == first {
                    parser.locals.push(LocalDeclaration { name: name, type_start: 0, type_end: 0,
                        binding_root: pattern, binding_owner: token.start });
                }
                var initializer = -1;
                if spells(source, parser.current, "=") {
                    advance(parser, source);
                    initializer = parse_expression(parser, source, 1, !for_initializer);
                    if initializer < 0 { return -1; }
                } else if !ambient && resource == ResourceKind.None {
                    parser.grammar.push(GrammarIssue { start: name.start, code: 1182 });
                }
                parser.locals[first].initializer = initializer;
                parser.locals[first].binding_pattern = pattern;
                for local in first..last {
                    if parser.locals[local].binding_owner != token.start { continue; }
                    parser.locals[local].binding_source = initializer;
                    parser.locals[local].binding_root = pattern;
                    parser.locals[local].initialization_end = parser.current.start;
                }
            } else {
                if resource != ResourceKind.None { parser.has_resource_syntax = true; }
                var binding, valid = parse_variable_binding(parser, source, token, name, ambient, for_initializer, resource);
                if !valid { return -1; }
                // Block-local declare statements do not enter the module declaration list.
                if ambient && binding.initializer >= 0 {
                    let value .= parser.expressions[binding.initializer];
                    let constant = spells(source, token, "const") && binding.type_start == binding.type_end;
                    if !constant || (!ambient_literal(source, parser.expressions, binding.initializer) &&
                       value.kind != ExpressionKind.Property && value.kind != ExpressionKind.Element) {
                        parser.grammar.push(GrammarIssue { start: expression_start(parser.expressions, binding.initializer),
                                                          code: if constant { 1254 } else { 1039 } });
                    }
                }
                binding.binding_owner = token.start;
                binding.function_scoped = function_scoped;
                parser.locals.push(binding);
            }
            if !variable_list_continues(parser, source, for_initializer) { break; }
        }
        return add_statement(parser, Statement {
            kind: StatementKind.Local, resource: resource, token: token, child: start, alternate: parser.locals.len,
            iteration_pattern: iteration_pattern,
            iteration_await: if resource != ResourceKind.Async { IterationAwait.None }
                             else if parser.class_static_block { IterationAwait.StaticBlock }
                             else if parser.await_allowed { IterationAwait.Function }
                             else if parser.top_level_await { IterationAwait.TopLevel } else { IterationAwait.Invalid },
        });
    }

    let expression = if allow_comma { parse_sequence(parser, source) }
                     else { parse_expression(parser, source, 1, !for_initializer,
                                             if for_initializer { ExpressionEnd.Statement } else { ExpressionEnd.ForUpdate }) };
    if expression < 0 { return -1; }
    // Keep an invalid iteration target intact for checking. Splitting an
    // update or assignment into a statement would lose its expression type.
    if for_initializer && variable_iteration_kind(source, parser.current) != StatementKind.For {
        return add_statement(parser, Statement { kind: StatementKind.Expression, token: token, expression: expression });
    }
    let parsed = parser.expressions[expression];
    if parsed.kind == ExpressionKind.Update {
        let target = parser.expressions[parsed.left];
        parser.has_flow = true;
        return add_statement(parser, Statement {
            kind: StatementKind.Assignment, token: target.token, child: parsed.left,
            assignment_operator: source[parsed.token.start], prefix_update: parsed.prefix_update,
        });
    }
    if parsed.kind == ExpressionKind.Assignment {
        let target = parser.expressions[parsed.left];
        // A parenthesized expression can reach the assignment checker. An
        // ungrouped operator expression ends the statement before the '='.
        if target.kind == ExpressionKind.Unary || target.kind == ExpressionKind.Binary ||
           target.kind == ExpressionKind.Update || target.kind == ExpressionKind.ConstAssertion ||
           assignment_assertion(target.kind) {
            let message = if parsed.token.line_break { "TS1128: Declaration or statement expected." }
                          else if !allow_local && !for_initializer { "TS1005: ')' expected." }
                          else { "TS1005: ';' expected." };
            parser.recovered.push(ParseIssue { start: parsed.token.start, message: message });
        }
        return add_statement(parser, Statement {
            kind: StatementKind.Assignment, token: target.token,
            expression: parsed.right, child: parsed.left,
            assignment_operator: assignment_operator(source, parsed.token),
            assignment_operator_start: parsed.token.start,
        });
    }
    return add_statement(parser, Statement {
        kind: StatementKind.Expression, token: token, expression: expression,
    });
}

fn parse_for_clause(parser: Parser&, source: const u8[:], initializer: bool) -> i64 {
    let head = parse_simple_statement(parser, source, initializer, initializer);
    if head < 0 || parser.statements[head].kind == StatementKind.Local { return head; }
    var tail = head;
    while spells(source, parser.current, ",") {
        advance(parser, source);
        let next = parse_simple_statement(parser, source, false, initializer);
        if next < 0 { return -1; }
        parser.statements[tail].next = next;
        tail = next;
    }
    return head;
}

fn variable_iteration_kind(source: const u8[:], separator: Token) -> StatementKind {
    if spells(source, separator, "of") { return StatementKind.ForOf; }
    if spells(source, separator, "in") { return StatementKind.ForIn; }
    return StatementKind.For;
}

recursive fn parse_iteration_loop(parser: Parser&, source: const u8[:], token: Token, kind: StatementKind,
                                  iteration_await: IterationAwait, head: i64) -> i64 {
    let clause .= parser.statements[head];
    var initializer = -1;
    var target = -1;
    if clause.kind == StatementKind.Local {
        initializer = head;
    } else if clause.kind == StatementKind.Expression && clause.next < 0 {
        target = clause.expression;
        let operand .= parser.expressions[target];
        // Bare async is reserved here, but not in for-await, bindings, or grouped targets.
        if kind == StatementKind.ForOf && iteration_await == IterationAwait.None &&
           operand.kind == ExpressionKind.Leaf && spells(source, operand.token, "async") {
            parser.grammar.push(GrammarIssue { start: operand.token.start, code: 1106 });
        }
    } else { return -1; }
    advance(parser, source);
    let iterable = if kind == StatementKind.ForIn { parse_sequence(parser, source) }
                   else { parse_expression(parser, source, 1) };
    if iterable < 0 || !spells(source, parser.current, ")") { return -1; }
    let close = advance(parser, source);
    if initializer >= 0 {
        var pattern = clause.iteration_pattern;
        if pattern < 0 && clause.child < clause.alternate { pattern = parser.locals[clause.child].binding_pattern; }
        parser.statements[initializer].iteration_pattern = pattern;
        for local in clause.child..clause.alternate {
            if parser.locals[local].binding_owner != clause.token.start { continue; }
            parser.locals[local].iteration_source = iterable;
            parser.locals[local].await_iteration = iteration_await != IterationAwait.None;
            parser.locals[local].property_iteration = kind == StatementKind.ForIn;
            parser.locals[local].binding_root = pattern;
            parser.locals[local].initialization_end = close.end;
            parser.locals[local].bare_variable = false;
        }
    }
    let expression_start = if target >= 0 { assignment_operand(parser.expressions, target) } else { parser.expressions.len };
    let statement_start = parser.statements.len;
    let body = parse_statement(parser, source);
    if !valid_embedded_statement(parser, source, body) { return -1; }
    return add_statement(parser, Statement {
        kind: kind, token: token, expression: iterable, child: body,
        for_initializer: initializer, loop_statement_start: statement_start,
        loop_expression_start: expression_start, loop_expression_end: parser.expressions.len,
        iteration_target: target, iteration_await: iteration_await, scope_end: parser.current.start,
    });
}

// A premature ')' is not a variable list terminator. The following brace
// starts an object binding and the first semicolon ends the initializer.
fn recover_for_declaration(parser: Parser&, source: const u8[:], token: Token) -> i64 {
    recover_syntax(parser, "TS1005: ',' expected.");
    advance(parser, source);
    advance(parser, source);
    if spells(source, parser.current, "}") {
        let close = advance(parser, source);
        if parser.current.kind == TokenKind.End && close.end < parser.current.start {
            parser.recovered.push(ParseIssue { start: close.end, message: "TS1109: Expression expected." });
            recover_syntax(parser, "TS1005: ')' expected.");
            return syntax_error(parser, parser.current.start, "TS1005: ';' expected.");
        }
        recover_syntax(parser, "TS1005: ';' expected.");
        return add_statement(parser, Statement { kind: StatementKind.Empty, token: token });
    }
    while parser.current.kind == TokenKind.Identifier {
        let key = advance(parser, source);
        if reserved_binding_name(source, key) {
            recover_syntax(parser, "TS1005: ':' expected.");
            if parser.current.kind == TokenKind.Identifier { advance(parser, source); }
        }
        if spells(source, parser.current, "=") {
            advance(parser, source);
            if parse_expression(parser, source, 1) < 0 { return -1; }
        }
        if spells(source, parser.current, ",") { advance(parser, source); continue; }
        recover_syntax(parser, "TS1005: ',' expected.");
        if parser.current.kind != TokenKind.Identifier { break; }
    }
    if spells(source, parser.current, "(") && parse_sequence(parser, source) < 0 { return -1; }
    if spells(source, parser.current, ";") {
        advance(parser, source);
        if spells(source, parser.current, "}") {
            recover_syntax(parser, "TS1109: Expression expected.");
        } else {
            if parse_sequence(parser, source) < 0 { return -1; }
            recover_syntax(parser, "TS1005: ')' expected.");
            if spells(source, parser.current, ";") { advance(parser, source); }
            if spells(source, parser.current, "}") { recover_syntax(parser, "TS1128: Declaration or statement expected."); }
        }
    } else { recover_syntax(parser, "TS1005: ';' expected."); }
    if !spells(source, parser.current, "}") { return -1; }
    advance(parser, source);
    return add_statement(parser, Statement { kind: StatementKind.Empty, token: token });
}

recursive fn parse_for(parser: Parser&, source: const u8[:]) -> i64 {
    let token = advance(parser, source);
    parser.has_flow = true;
    var iteration_await = IterationAwait.None;
    if spells(source, parser.current, "await") {
        advance(parser, source);
        iteration_await = if parser.class_static_block { IterationAwait.StaticBlock }
                          else if parser.await_allowed { IterationAwait.Function }
                          else if parser.top_level_await { IterationAwait.TopLevel } else { IterationAwait.Invalid };
    }
    if !spells(source, parser.current, "(") { return -1; }
    advance(parser, source);
    var initializer = -1;
    if !spells(source, parser.current, ";") {
        let errors = parser.recovered.len;
        initializer = parse_for_clause(parser, source, true);
        if initializer < 0 { return -1; }
        if parser.recovered.len > errors && spells(source, parser.current, ")") {
            recover_syntax(parser, "TS1128: Declaration or statement expected.");
            advance(parser, source);
            return parse_statement(parser, source);
        }
        if parser.statements[initializer].kind == StatementKind.Local && spells(source, parser.current, ")") &&
           scan_spells(source, parser.current.end, "{") { return recover_for_declaration(parser, source, token); }
    }
    var kind = variable_iteration_kind(source, parser.current);
    if initializer >= 0 && kind != StatementKind.For {
        if kind == StatementKind.ForIn && iteration_await != IterationAwait.None {
            recover_syntax(parser, "TS1005: 'of' expected.");
            kind = StatementKind.ForOf;
        }
        return parse_iteration_loop(parser, source, token, kind, iteration_await, initializer);
    }
    if iteration_await != IterationAwait.None { return -1; }
    if !spells(source, parser.current, ";") { return -1; }
    advance(parser, source);

    let expression_start = parser.expressions.len;
    let statement_start = parser.statements.len;
    var condition = -1;
    if !spells(source, parser.current, ";") {
        condition = parse_sequence(parser, source);
        if condition < 0 { return -1; }
    }
    if !spells(source, parser.current, ";") { return -1; }
    advance(parser, source);

    var update = -1;
    if !spells(source, parser.current, ")") {
        update = parse_for_clause(parser, source, false);
        if update < 0 { return -1; }
    }
    if !spells(source, parser.current, ")") { return -1; }
    advance(parser, source);
    let body = parse_statement(parser, source);
    if !valid_embedded_statement(parser, source, body) { return -1; }
    return add_statement(parser, Statement {
        kind: StatementKind.For, token: token, expression: condition, child: body,
        for_initializer: initializer, for_update: update,
        loop_statement_start: statement_start,
        loop_expression_start: expression_start, loop_expression_end: parser.expressions.len,
        scope_end: parser.current.start,
    });
}

recursive fn parse_loop(parser: Parser&, source: const u8[:]) -> i64 {
    let token = advance(parser, source);
    let do_while = spells(source, token, "do");
    let expression_start = parser.expressions.len;
    let body_start = parser.statements.len;
    var body = -1;
    parser.has_flow = true;
    if do_while {
        body = parse_statement(parser, source);
        if body < 0 || !spells(source, parser.current, "while") { return -1; }
        advance(parser, source);
    }
    if !spells(source, parser.current, "(") { return -1; }
    advance(parser, source);
    let condition = parse_sequence(parser, source);
    if condition < 0 || !spells(source, parser.current, ")") { return -1; }
    advance(parser, source);
    if do_while {
        if spells(source, parser.current, ";") { advance(parser, source); }
    } else {
        body = parse_statement(parser, source);
        if body < 0 { return -1; }
    }
    if !valid_embedded_statement(parser, source, body) { return -1; }
    let kind = if do_while { StatementKind.DoWhile } else { StatementKind.While };
    return add_statement(parser, Statement {
        kind: kind, token: token, expression: condition, child: body,
        loop_statement_start: body_start,
        loop_expression_start: expression_start, loop_expression_end: parser.expressions.len,
    });
}

fn parameter_in_list(source: const u8[:], members: const TypeSyntax[:], first: i64, name: Token) -> i64 {
    var at = first;
    while at < members.len {
        if spells(source, members[at].token, source[name.start..name.end]) { return at; }
        at = members[at].end;
    }
    return -1;
}

// Only direct dependencies constrain the parameter itself. References in
// object members, arrays and generic arguments can describe recursive values.
fn circular_constraint(source: const u8[:], members: const TypeSyntax[:], first: i64, root: i64) -> bool {
    var pending: i64[>..] = [];
    var current = root;
    var next = 0;
    loop {
        let end = members[current].base_end;
        var at = current + 1;
        while at < end {
            let node .= members[at];
            if node.end <= at { break; }
            let child = at + 1;
            at = node.end;
            // An outer array defers resolution even when its element is
            // itself indexed, as in T extends T["item"][].
            if node.keyof || (node.base_end < node.end && members[node.end - 1].kind == TypeSyntaxKind.ArraySuffix) { continue; }
            if node.kind == TypeSyntaxKind.Group && node.end == node.base_end {
                at = child;
                continue;
            }
            if node.kind != TypeSyntaxKind.Name { continue; }
            let target = parameter_in_list(source, members, first, node.token);
            if target < 0 { continue; }
            if target == root { return true; }
            var seen = false;
            for prior in pending { if prior == target { seen = true; break; } }
            if !seen { pending.push(target); }
        }
        if next >= pending.len { return false; }
        current = pending[next];
        next += 1;
    }
}

// A direct key constraint [P in T] needs T's constraint to determine
// the keys. References in the value type, or in keyof T, are deferred.
fn circular_mapped_key(source: const u8[:], nodes: const TypeSyntax[:], parameter: i64) -> i64 {
    let end = nodes[parameter].base_end;
    if end <= parameter + 4 || nodes[parameter + 1].kind != TypeSyntaxKind.Mapped ||
       nodes[parameter + 1].base_end != end || nodes[parameter + 2].kind != TypeSyntaxKind.MappedKey { return -1; }
    let domain .= nodes[parameter + 3];
    let name = nodes[parameter].token;
    if domain.kind != TypeSyntaxKind.Name || domain.keyof || domain.end != parameter + 4 ||
       !spells(source, domain.token, source[name.start..name.end]) { return -1; }
    return parameter + 2;
}

fn check_parameter_list(parser: Parser&, source: const u8[:], first: i64) {
    var optional = false;
    var at = first;
    while at < parser.type_members.len {
        let parameter = parser.type_members[at];
        let key = circular_mapped_key(source, parser.type_members, at);
        if key >= 0 || (parameter.base_end > at + 1 && circular_constraint(source, parser.type_members, first, at)) {
            // In T["p"] | A the indexed property has a shorter diagnostic
            // span than the constraint, even though both start at T.
            let head .= parser.type_members[at + 1];
            let indexed = head.end < parameter.base_end && head.base_end < head.end &&
                          parser.type_members[head.base_end].kind == TypeSyntaxKind.IndexSuffix;
            parser.grammar.push(GrammarIssue { start: parser.type_members[at + 1].token.start,
                                               code: 2313, first_name: parameter.token.start,
                                               property: if indexed { head.base_end } else { -1 } });
            if key >= 0 {
                parser.grammar.push(GrammarIssue { start: parser.type_members[key + 1].token.start,
                                                   code: 2313, first_name: parser.type_members[key].token.start });
            }
        }
        if parameter.end > parameter.base_end {
            optional = true;
            for index in parameter.base_end..parameter.end {
                let node .= parser.type_members[index];
                if node.kind == TypeSyntaxKind.TypeParameter || node.kind == TypeSyntaxKind.Infer { break; }
                if (node.kind == TypeSyntaxKind.Name || node.kind == TypeSyntaxKind.Generic) &&
                   parameter_in_list(source, parser.type_members, at, node.token) >= 0 {
                    parser.grammar.push(GrammarIssue { start: node.token.start, code: 2744 });
                }
            }
        } else if optional {
            parser.grammar.push(GrammarIssue { start: parameter.token.start, code: 2706 });
        }
        at = parameter.end;
    }
}

recursive fn parse_type_parameters(parser: Parser&, source: const u8[:], opening_consumed: bool = false,
                                   allow_const: bool = true) -> i64 {
    if !opening_consumed { advance(parser, source); }
    if spells(source, parser.current, ">") {
        advance(parser, source);
        return 0;
    }
    let first = parser.type_members.len;
    var count = 0;
    loop {
        var name = advance(parser, source);
        var constant = false;
        var output = false;
        var input = false;
        while parser.current.kind == TokenKind.Identifier && !spells(source, parser.current, "extends") &&
              (spells(source, name, "const") || spells(source, name, "in") || spells(source, name, "out")) {
            if spells(source, name, "const") {
                if parser.current.line_break {
                    parser.recovered.push(ParseIssue { start: name.start, message: "", grammar_code: 1359 });
                } else if !allow_const && !constant {
                    parser.grammar.push(GrammarIssue { start: name.start, code: 1277 });
                }
                constant = true;
            }
            output = output || spells(source, name, "out");
            input = input || spells(source, name, "in");
            name = advance(parser, source);
        }
        if name.kind != TokenKind.Identifier { return -1; }
        // Unlike 'out', 'in' and 'const' cannot be parameter names.
        if spells(source, name, "in") || spells(source, name, "const") {
            let missing = spells(source, name, "const") && spells(source, parser.current, "extends") && !parser.current.line_break;
            let position = if missing { parser.current.start } else { name.start };
            parser.recovered.push(ParseIssue { start: position, message: "", grammar_code: 1359 });
        } else { check_type_declaration_name(parser, source, name, 2368); }
        let index = parser.type_members.len;
        var prior = first;
        while prior < index {
            let previous .= parser.type_members[prior];
            if spells(source, previous.token, source[name.start..name.end]) {
                parser.grammar.push(GrammarIssue { start: name.start, code: 2300, first_name: name.start });
                break;
            }
            prior = previous.end;
        }
        parser.type_members.push(TypeSyntax { kind: TypeSyntaxKind.TypeParameter, token: name, const_parameter: constant, covariant: output && !input });
        count += 1;
        if spells(source, parser.current, "extends") {
            advance(parser, source);
            if !parse_type_members(parser, source) { return -1; }
        }
        parser.type_members[index].base_end = parser.type_members.len;
        parser.type_members[index].arguments = parser.type_members.len - index - 1;
        if spells(source, parser.current, "=") {
            advance(parser, source);
            if !parse_type_members(parser, source) { return -1; }
        }
        parser.type_members[index].end = parser.type_members.len;
        if !spells(source, parser.current, ",") { break; }
        advance(parser, source);
        if type_list_close(parser, source) { break; }
    }
    if !type_list_close(parser, source) {
        return syntax_error(parser, parser.current.start, "TS1005: '>' expected.");
    }
    check_parameter_list(parser, source, first);
    advance(parser, source);
    return count;
}

fn parse_declaration_type_parameters(parser: Parser&, source: const u8[:], declaration: Declaration&) -> bool {
    if !spells(source, parser.current, "<") { return true; }
    let opening = parser.current;
    if !declaration.alias { typescript_only_parameters(parser, source); }
    declaration.generic_start = parser.type_members.len;
    declaration.generic_count = parse_type_parameters(parser, source, false, !declaration.alias);
    if declaration.generic_count < 0 { return false; }
    if declaration.generic_count == 0 && !spells(source, declaration.keyword, "type") &&
       !spells(source, declaration.keyword, "interface") {
        parser.grammar.push(GrammarIssue { start: opening.start, code: 1098 });
    }
    declaration.generic_end = parser.type_members.len;
    return true;
}

recursive fn parse_getter_type(parser: Parser&, source: const u8[:], type_member: bool) -> bool {
    let token = parser.current;
    let start = parser.type_members.len;
    if !parse_return_type(parser, source, -1, type_member) { return false; }
    // Getters have return syntax but no predicate parameter to resolve.
    if start < parser.type_members.len && parser.type_members[start].kind == TypeSyntaxKind.Predicate {
        parser.type_members[start].object_accessor = 'g';
        parser.grammar.push(GrammarIssue { start: token.start, code: 1228 });
    }
    return true;
}

recursive fn parse_return_type(parser: Parser&, source: const u8[:], signature: i64 = -1,
                               type_member: bool = false) -> bool {
    let start = parser.type_members.len;
    if parser.current.kind == TokenKind.Identifier {
        let next = scan(source, parser.current.end);
        let assertion = starts_assertion_predicate(source, parser.current, next);
        if assertion { advance(parser, source); }
        let marker = scan(source, parser.current.end);
        let has_type = !marker.line_break && spells(source, marker, "is");
        if assertion || has_type {
            let subject = advance(parser, source);
            if has_type { advance(parser, source); }
            var parameter = 0;
            var parameter_syntax = 0;
            if signature >= 0 && !spells(source, subject, "this") {
                parameter = -1;
                var index = signature + 1;
                while index < start && parser.type_members[index].kind == TypeSyntaxKind.TypeParameter {
                    index = parser.type_members[index].end;
                }
                var position = 1;
                while index < start && parser.type_members[index].kind == TypeSyntaxKind.SignatureParameter {
                    let candidate = parser.type_members[index];
                    if spells(source, candidate.token, source[subject.start..subject.end]) {
                        parameter = position;
                        parameter_syntax = index;
                        break;
                    }
                    if !spells(source, candidate.token, "this") { position += 1; }
                    index = candidate.end;
                }
            }
            parser.type_members.push(TypeSyntax {
                kind: TypeSyntaxKind.Predicate, token: subject, base_end: parameter_syntax, arguments: parameter,
                assertion_predicate: assertion,
            });
            if has_type && (spells(source, parser.current, "=") || spells(source, parser.current, "}")) {
                syntax_error(parser, parser.current.start, "TS1110: Type expected.");
                return false;
            }
            if has_type && !parse_type_members(parser, source) { return false; }
            parser.type_members[start].end = parser.type_members.len;
            return true;
        }
    }
    return parse_type_members(parser, source, true, if type_member { TypeContext.Property } else { TypeContext.Other });
}

fn record_parameter_name(parser: Parser&, source: const u8[:], seen: HashTable<const u8[:], PropertyBinding>&, token: Token) {
    let name = source[token.start..token.end];
    let binding: PropertyBinding& = get_or_insert(seen, name, PropertyBinding { first: token.start });
    let first = binding.first;
    if first == token.start { return; }
    if !binding.duplicate {
        parser.grammar.push(GrammarIssue { start: first, code: 2300, first_name: first });
        binding.duplicate = true;
    }
    parser.grammar.push(GrammarIssue { start: token.start, code: 2300, first_name: first });
}

recursive fn record_parameter_binding(parser: Parser&, source: const u8[:],
                                      seen: HashTable<const u8[:], PropertyBinding>&, pattern: i64) {
    let binding .= parser.expressions[pattern];
    if binding.kind == ExpressionKind.Leaf {
        record_parameter_name(parser, source, seen, binding.token);
    } else if binding.kind == ExpressionKind.BindingDefault {
        record_parameter_binding(parser, source, seen, binding.left);
    } else {
        var next = binding.left;
        while next >= 0 {
            let member .= parser.expressions[next];
            if member.left >= 0 { record_parameter_binding(parser, source, seen, member.left); }
            next = member.right;
        }
    }
}

fn check_expression_parameter_names(parser: Parser&, source: const u8[:], first: i64) {
    var seen = HashTable<const u8[:], PropertyBinding> {};
    var at = first;
    while at >= 0 {
        let parameter .= parser.expressions[at];
        if parameter.binding < 0 { record_parameter_name(parser, source, seen, parameter.token); }
        else { record_parameter_binding(parser, source, seen, parameter.binding); }
        at = parameter.right;
    }
}

fn parameter_diagnostic_start(parameter: const Parameter&, expressions: const Expression[:]) -> i64 {
    if parameter.decorators >= 0 { return expressions[parameter.decorators].token.start; }
    if parameter.property_start >= 0 { return parameter.property_start; }
    return if parameter.rest { parameter.rest_start } else { parameter.name.start };
}

fn check_parameter_names(parser: Parser&, source: const u8[:], start: i64, end: i64) {
    if start == end || (start + 1 == end && parser.parameters[start].binding < 0) { return; }
    var seen = HashTable<const u8[:], PropertyBinding> {};
    for &parameter in parser.parameters[start..end] {
        let count = if parameter.binding < 0 { 1 } else { parameter.binding_end - parameter.binding_start };
        for i in count {
            var token = parameter.name;
            if parameter.binding >= 0 {
                let local .= parser.locals[parameter.binding_start + i];
                if local.binding_owner != token.start { continue; }
                token = local.name;
            }
            record_parameter_name(parser, source, seen, token);
        }
        if parameter.name.start != parser.parameters[start].name.start && spells(source, parameter.name, "this") {
            parser.grammar.push(GrammarIssue { start: parameter.name.start, code: 2680 });
        }
    }
}

fn object_method_follows(source: const u8[:], name: Token) -> bool {
    var next = scan(source, name.end);
    if spells(source, next, "!") { next = scan(source, next.end); }
    return spells(source, next, "(") || spells(source, next, "<");
}

fn valid_method_name(source: const u8[:], token: Token) -> bool {
    return token.kind == TokenKind.Identifier || token.kind == TokenKind.String ||
           token.kind == TokenKind.Number || spells(source, token, "[");
}

fn check_accessor_parameters(parser: Parser&, source: const u8[:], member: const Declaration&,
                             returns: bool, invalid: bool) {
    let name = member.name.start;
    var first = member.parameter_start;
    if first < member.parameter_end && spells(source, parser.parameters[first].name, "this") {
        parser.grammar.push(GrammarIssue { start: parser.parameters[first].name.start, code: 2784 });
        if first + 1 < member.parameter_end || member.accessor == 'g' { first += 1; }
    }
    if invalid { return; }
    let count = member.parameter_end - first;
    if member.generic_count > 0 {
        parser.grammar.push(GrammarIssue { start: name, code: 1094 });
    } else if member.accessor == 'g' {
        if count > 0 { parser.grammar.push(GrammarIssue { start: name, code: 1054 }); }
    } else if count != 1 {
        parser.grammar.push(GrammarIssue { start: name, code: 1049 });
    } else if returns {
        parser.grammar.push(GrammarIssue { start: name, code: 1095 });
    } else {
        let parameter .= parser.parameters[first];
        if parameter.rest && !parameter.optional {
            parser.grammar.push(GrammarIssue { start: parameter.rest_start, code: 1053 });
        } else if parameter.optional && !parameter.rest {
            parser.grammar.push(GrammarIssue { start: scan(source, parameter.name.end).start, code: 1051 });
        } else if parameter.default_value >= 0 {
            parser.grammar.push(GrammarIssue { start: name, code: 1052 });
        }
    }
}

// Only returns belonging to this setter count. Local functions and classes
// own their bodies and expressions may contain nested arrows.
recursive fn check_setter_returns(parser: Parser&, first: i64) {
    var at = first;
    while at >= 0 {
        let statement .= parser.statements[at];
        let kind = statement.kind;
        if kind == StatementKind.Return && statement.expression >= 0 {
            parser.grammar.push(GrammarIssue { start: statement.token.start, code: 2408 });
        } else if kind == StatementKind.If || kind == StatementKind.Try {
            check_setter_returns(parser, statement.child);
            check_setter_returns(parser, statement.alternate);
            if kind == StatementKind.Try { check_setter_returns(parser, statement.finally_body); }
        } else if kind == StatementKind.Block || kind == StatementKind.Switch || kind == StatementKind.Case ||
                  kind == StatementKind.Labeled || kind == StatementKind.With || loop_statement(kind) {
            check_setter_returns(parser, statement.child);
        }
        at = statement.next;
    }
}

// A 'this' parameter ends after its type. Parse the initializer normally to
// stay synchronized, but recover its tokens as a new parameter and statement.
fn recover_this_initializer(parser: Parser&, source: const u8[:], first: Token, value: i64) {
    if first.kind == TokenKind.Number || first.kind == TokenKind.String {
        parser.recovered.push(ParseIssue { start: first.start, message: "TS1003: Identifier expected." });
    }
    let call .= parser.expressions[value];
    if call.kind != ExpressionKind.Call { return; }
    if call.construct { parser.recovered.push(ParseIssue { start: first.start, message: "", grammar_code: 1359 }); }
    if call.bare_constructor || !spells(source, parser.current, ")") { return; }
    let callee .= parser.expressions[call.left];
    if callee.kind != ExpressionKind.Leaf { return; }
    let open = scan(source, callee.token.end);
    if !spells(source, open, "(") { return; }
    parser.recovered.push(ParseIssue { start: open.start, message: "TS1005: ',' expected." });
    let argument = scan(source, open.end);
    if spells(source, argument, ")") {
        parser.recovered.push(ParseIssue { start: argument.start, message: "TS1109: Expression expected." });
    }
    recover_syntax(parser, "TS1005: ';' expected.");
    let colon = scan(source, parser.current.end);
    if spells(source, colon, ":") {
        parser.recovered.push(ParseIssue { start: colon.start, message: "TS1128: Declaration or statement expected." });
        let result = scan(source, colon.end);
        if result.kind == TokenKind.Identifier && scan_spells(source, result.end, "{") {
            parser.recovered.push(ParseIssue { start: result.start, message: "TS1434: Unexpected keyword or identifier." });
        }
    }
}

fn recover_reserved_parameter(parser: Parser&, source: const u8[:], name: Token, rest: bool) {
    let word = source[name.start..name.end];
    if (word == "this" && !rest) || !reserved_binding_name(source, name) { return; }
    if contains_sorted_name("const default export false import in new null this true typeof void", word) {
        parser.recovered.push(ParseIssue { start: name.start, message: "", grammar_code: 1359 });
        if (word == "true" || word == "false" || word == "null") &&
           (spells(source, parser.current, ":") || spells(source, parser.current, ",")) {
            recover_syntax(parser, "TS1138: Parameter declaration expected.");
        }
        return;
    }
    // At a closing parenthesis the parser can recover a statement keyword
    // without consuming the delimiter needed by the enclosing function.
    if !spells(source, parser.current, ")") { return; }
    // After '...' the parser has already committed to a binding identifier.
    parser.recovered.push(ParseIssue { start: name.start, message: "", grammar_code: if rest { 1359 } else { 1390 } });
    if contains_sorted_name("break continue enum function", word) {
        recover_syntax(parser, "TS1003: Identifier expected.");
    } else if contains_sorted_name("catch class finally try", word) {
        recover_syntax(parser, "TS1005: '{' expected.");
    } else if contains_sorted_name("for if switch while with", word) {
        recover_syntax(parser, "TS1005: '(' expected.");
    } else if contains_sorted_name("delete do instanceof return throw", word) {
        recover_syntax(parser, "TS1109: Expression expected.");
    } else if word == "var" {
        recover_syntax(parser, "TS1134: Variable declaration expected.");
    } else if word == "debugger" {
        recover_syntax(parser, "TS1005: ';' expected.");
    } else if word == "super" {
        recover_syntax(parser, "TS1034: 'super' must be followed by an argument list or member access.");
    }
}

// A comma cannot join function declarations or class methods. Recover at
// the next declaration while leaving object literal separators untouched.
fn recover_declaration_commas(parser: Parser&, source: const u8[:], member: bool) {
    while spells(source, parser.current, ",") {
        recover_syntax(parser, if member { "TS1068: Unexpected token. A constructor, method, accessor, or property was expected." }
                       else { "TS1128: Declaration or statement expected." });
        advance(parser, source);
    }
}

fn parse_function(parser: Parser&, source: const u8[:], declaration: Declaration&, optional_method: bool = false,
                  object_method: bool = false, invalid_modifier: bool = false,
                  overload_generator_start: i64 = -1) -> bool {
    let previous_top_level_await = parser.top_level_await;
    let previous_static_block = parser.class_static_block;
    let previous_new_target = parser.new_target_allowed;
    parser.top_level_await = false;
    parser.class_static_block = false;
    declaration.function_declaration = true;
    let constructor = declaration.class_member && !object_method && declaration.accessor == 0 &&
                      !declaration.generator && spells(source, declaration.name, "constructor");
    let generic_constructor = constructor && spells(source, parser.current, "<");
    if generic_constructor {
        let first = scan(source, parser.current.end);
        let position = if spells(source, first, ">") { parser.current.end } else { first.start };
        parser.grammar.push(GrammarIssue { start: position, code: 1092 });
    }
    if !parse_declaration_type_parameters(parser, source, declaration) { return false; }
    // Keep a following body available for statement recovery when the
    // entire parameter list was omitted.
    let missing_parameters = !declaration.class_member && !object_method && spells(source, parser.current, "{");
    if missing_parameters {
        recover_syntax(parser, "TS1005: '(' expected.");
    } else if !spells(source, parser.current, "(") {
        syntax_error(parser, parser.current.start, "TS1005: '(' expected.");
        return false;
    } else { advance(parser, source); }
    declaration.parameter_start = parser.parameters.len;
    declaration.local_start = parser.locals.len;
    parser.new_target_allowed = !declaration.class_member || constructor;
    var rest_comma = -1;
    var order = ParameterListGrammar {};
    while !missing_parameters && !spells(source, parser.current, ")") {
        if parser.current.kind == TokenKind.End { break; }
        if recover_empty_parameter(parser, source) || recover_parameter_start(parser, source) { continue; }
        let parameter_start = parser.previous_end;
        let declaration_start = parser.current.start;
        // Parameter decorators are evaluated in the enclosing class scope.
        parser.top_level_await = declaration.class_member && previous_top_level_await;
        let decorators = if spells(source, parser.current, "@") { parse_decorators(parser, source) } else { -1 };
        parser.top_level_await = false;
        if decorators == -2 { return false; }
        var rest = spells(source, parser.current, "...");
        var rest_start = if rest { advance(parser, source).start } else { -1 };
        var name = advance(parser, source);
        if rest && spells(source, name, ")") {
            missing_identifier(parser, name, rest_start + 3);
            return false;
        }
        var property = false;
        let modifier_start = name.start;
        var override_start = -1;
        let modifier_issues = parser.grammar.len;
        var property_modifier = false;
        while !rest && (parser.current.kind == TokenKind.Identifier ||
              spells(source, parser.current, "[") || spells(source, parser.current, "{") || spells(source, parser.current, "...")) {
            if !parameter_modifier(source, name) {
                if !invalid_parameter_modifier(parser, source, name) { break; }
                name = advance(parser, source);
                continue;
            }
            property_modifier = true;
            property = constructor;
            if constructor && name.start > modifier_start && parser.grammar.len == modifier_issues {
                let issue = modifier_order_issue(source, modifier_start, name);
                if issue.code != 0 { parser.grammar.push(issue); }
            }
            if spells(source, name, "override") { override_start = modifier_start; }
            name = advance(parser, source);
        }
        if property_modifier {
            typescript_only(parser, declaration_start, "TS8012: Parameter modifiers can only be used in TypeScript files.");
        }
        let this_parameter = !rest && spells(source, name, "this");
        if this_parameter && (decorators >= 0 || name.start != modifier_start) {
            parser.recovered.push(ParseIssue {
                start: parameter_start, message: "TS1433: Neither decorators nor modifiers may be applied to 'this' parameters.",
            });
        } else if property_modifier {
            if spells(source, name, "...") {
                parser.grammar.push(GrammarIssue { start: declaration_start, code: 1317 });
                rest = true;
                rest_start = name.start;
                name = advance(parser, source);
            } else if spells(source, name, "[") || spells(source, name, "{") {
                parser.grammar.push(GrammarIssue { start: modifier_start, code: 1187 });
            }
            if !constructor { parser.grammar.push(GrammarIssue { start: declaration_start, code: 2369 }); }
        }
        if name.kind == TokenKind.Identifier && source[name.start] == '#' {
            parser.recovered.push(ParseIssue { start: name.start, message: "TS18009: Private identifiers cannot be used as parameters." });
        }
        if name.kind == TokenKind.Identifier { recover_reserved_parameter(parser, source, name, rest); }
        let binding_start = parser.locals.len;
        var pattern = -1;
        if spells(source, name, "{") {
            pattern = parse_object_binding(parser, source, name, true, true, name.start);
            if pattern < 0 { return false; }
        } else if spells(source, name, "[") {
            pattern = parse_array_binding(parser, source, name, true, true, name.start);
            if pattern < 0 { return false; }
        } else if name.kind != TokenKind.Identifier {
            if declaration.class_member && parser.recovered.len > 0 &&
               (name.kind == TokenKind.Number || name.kind == TokenKind.String) &&
               (spells(source, parser.current, ",") || spells(source, parser.current, ")")) {
                parser.recovered.push(ParseIssue { start: name.start, message: "TS1003: Identifier expected." });
                continue;
            }
            if name.kind == TokenKind.Number || name.kind == TokenKind.String || spells(source, name, "`") {
                missing_identifier(parser, name, name.start);
            }
            return false;
        }
        if declaration.async_function { check_async_binding(parser, source, name, pattern); }
        let binding_end = parser.locals.len;
        let optional = spells(source, parser.current, "?");
        if this_parameter && optional { recover_syntax(parser, "TS1005: ',' expected."); }
        let question = if optional { parser.current.start } else { -1 };
        if optional {
            typescript_only_question(parser, question);
            advance(parser, source);
        }
        let start = parser.type_members.len;
        if spells(source, parser.current, ":") {
            advance(parser, source);
            typescript_only_annotation(parser);
            if !parse_type_members(parser, source, true, TypeContext.Parameter) { return false; }
        }
        let end = parser.type_members.len;
        for local in binding_start..binding_end {
            if parser.locals[local].binding_owner != name.start { continue; }
            parser.locals[local].parameter_binding = true;
            parser.locals[local].binding_root = pattern;
            parser.locals[local].type_start = start;
            parser.locals[local].type_end = end;
        }
        var default_value = -1;
        if spells(source, parser.current, "=") {
            if this_parameter { recover_syntax(parser, "TS1005: ',' expected."); }
            advance(parser, source);
            let first = parser.current;
            default_value = parse_parameter_initializer(parser, source, declaration.async_function, declaration.generator);
            if default_value < 0 { return false; }
            if this_parameter { recover_this_initializer(parser, source, first, default_value); }
        }
        if rest { check_rest_parameter(parser, source, declaration_start, question, start, end, default_value, object_method); }
        check_parameter_order(parser, order, name, rest, optional, default_value >= 0);
        parser.parameters.push(Parameter {
            name: name, type_start: start, type_end: end, optional: optional, default_value: default_value,
            binding: pattern, binding_start: binding_start, binding_end: binding_end, rest: rest, rest_start: rest_start,
            property: property, property_start: if name.start != modifier_start { modifier_start } else { -1 },
            override_start: override_start, decorators: decorators,
        });
        if !optional && !rest && default_value < 0 {
            declaration.minimum_arguments = parser.parameters.len - declaration.parameter_start;
        }
        declaration.rest_parameter = rest;
        if spells(source, parser.current, "=>") || spells(source, parser.current, ";") ||
           parser.current.kind == TokenKind.Number || parser.current.kind == TokenKind.BigInt ||
           parser.current.kind == TokenKind.String ||
           (start < end && spells(source, parser.current, ":")) {
            recover_syntax(parser, "TS1005: ',' expected.");
            advance(parser, source);
            continue;
        }
        if parser.current.kind == TokenKind.Identifier || spells(source, parser.current, "{") || spells(source, parser.current, "@") {
            recover_syntax(parser, "TS1005: ',' expected.");
            continue;
        }
        if !spells(source, parser.current, ",") { break; }
        if rest && !order.failed {
            if scan_spells(source, parser.current.end, ")") {
                rest_comma = parser.current.start;
            } else {
                parser.grammar.push(GrammarIssue { start: rest_start, code: 1014 });
                order.failed = true;
            }
        }
        advance(parser, source);
    }
    declaration.parameter_end = parser.parameters.len;
    if !missing_parameters && !spells(source, parser.current, ")") {
        syntax_error(parser, parser.current.start, "TS1005: ')' expected.");
        return false;
    }
    check_parameter_names(parser, source, declaration.parameter_start, declaration.parameter_end);
    let close = if missing_parameters { parser.current } else { advance(parser, source) };
    declaration.type_start = parser.type_members.len;
    let optional_after_parameters = declaration.class_member && spells(source, parser.current, "?") &&
                                    scan_spells(source, parser.current.end, ":");
    if optional_after_parameters {
        recover_syntax(parser, if object_method { "TS1005: '{' expected." } else { "TS1144: '{' or ';' expected." });
        advance(parser, source);
        recover_syntax(parser, if object_method { "TS1136: Property assignment expected." }
                       else { "TS1068: Unexpected token. A constructor, method, accessor, or property was expected." });
    }
    let arrow_body = object_method && spells(source, parser.current, "=>");
    if arrow_body {
        recover_syntax(parser, "TS1005: '{' expected.");
        advance(parser, source);
        if parser.current.kind == TokenKind.Identifier && scan_spells(source, parser.current.end, "{") {
            recover_syntax(parser, "TS1434: Unexpected keyword or identifier.");
            advance(parser, source);
        } else if !spells(source, parser.current, "{") {
            if parse_expression(parser, source, 1) < 0 { return false; }
            if spells(source, parser.current, "}") { recover_syntax(parser, "TS1128: Declaration or statement expected."); }
        }
    }
    if declaration.accessor != 0 {
        check_accessor_parameters(parser, source, declaration, spells(source, parser.current, ":"),
                                  order.failed || invalid_modifier);
    }
    var return_annotation = -1;
    if spells(source, parser.current, ":") {
        advance(parser, source);
        return_annotation = parser.current.start;
        if constructor && !generic_constructor { parser.grammar.push(GrammarIssue { start: parser.current.start, code: 1093 }); }
        let literal = literal_type(source, parser.current) != TYPE_UNKNOWN;
        if declaration.accessor == 'g' {
            if !parse_getter_type(parser, source, false) { return false; }
        } else if !parse_return_type(parser, source) { return false; }
        if optional_after_parameters && object_method && literal {
            recover_syntax(parser, "TS1005: ':' expected.");
        }
    }
    // An invalid token after a function signature already carries a scanner
    // diagnostic. Resume at the body or let the next statement recover.
    let invalid_separator = !declaration.class_member && !object_method &&
                            recover_invalid_character(parser, source, "TS1144: '{' or ';' expected.");
    if invalid_separator {
        while recover_invalid_character(parser, source) {}
        if spells(source, parser.current, ":") {
            recover_syntax(parser, "TS1128: Declaration or statement expected.");
            advance(parser, source);
        }
        if !spells(source, parser.current, "{") { declaration.ambient = true; }
    }
    if overload_generator_start >= 0 && !declaration.ambient && !spells(source, parser.current, "{") {
        parser.grammar.push(GrammarIssue { start: overload_generator_start, code: 1222 });
    }
    declaration.type_end = if constructor { declaration.type_start } else { parser.type_members.len };
    if declaration.accessor != 0 && invalid_modifier && !spells(source, parser.current, "{") {
        declaration.ambient = true;
    }
    if (object_method || declaration.accessor != 0) && !declaration.ambient && declaration.abstract_start < 0 &&
       !optional_method && (spells(source, parser.current, "}") || spells(source, parser.current, ";") ||
                            (object_method && spells(source, parser.current, ","))) {
        var end = close.end;
        while end < parser.current.start {
            let next = scan(source, end);
            if next.start >= parser.current.start || next.end <= end { break; }
            end = next.end;
        }
        if spells(source, parser.current, ";") { end = parser.current.end; }
        // A same-line comma cannot terminate a declaration. At a valid
        // terminator the signature is still checked for semantic errors.
        if !parser.current.line_break && spells(source, parser.current, ",") {
            recover_syntax(parser, "TS1005: '{' expected.");
        } else {
            parser.grammar.push(GrammarIssue { start: end - 1, code: 1005 });
        }
        declaration.ambient = true;
    }
    if !declaration.ambient && !declaration.anonymous && declaration.accessor == 0 &&
       declaration.abstract_start < 0 && !optional_method &&
       !spells(source, parser.current, "{") &&
       (spells(source, parser.current, ";") || parser.current.line_break || parser.current.kind == TokenKind.End ||
        (declaration.class_member && spells(source, parser.current, "}"))) {
        declaration.overload_signature = true;
        declaration.ambient = true;
    }
    if declaration.class_member && (declaration.abstract_start >= 0 || optional_method) &&
       !spells(source, parser.current, "{") { declaration.ambient = true; }
    if !object_method && spells(source, parser.current, ",") {
        // A line break can terminate the signature before the comma.
        if !parser.current.line_break && !invalid_separator {
            recover_syntax(parser, if declaration.accessor != 0 && !declaration.ambient { "TS1005: '{' expected." }
                           else { "TS1144: '{' or ';' expected." });
        }
        declaration.ambient = true;
    }
    if declaration.ambient && spells(source, parser.current, "{") {
        parser.grammar.push(GrammarIssue { start: parser.current.start, code: 1183 });
    } else if declaration.ambient {
        for parameter in parser.parameters[declaration.parameter_start..declaration.parameter_end] {
            let start = parameter_diagnostic_start(parameter, parser.expressions);
            if parameter.property { parser.grammar.push(GrammarIssue { start: start, code: 2369 }); }
            if parameter.default_value >= 0 {
                parser.grammar.push(GrammarIssue { start: start, code: 2371 });
            }
        }
        parser.top_level_await = previous_top_level_await;
        parser.class_static_block = previous_static_block;
        parser.new_target_allowed = previous_new_target;
        if !object_method && spells(source, parser.current, ",") {
            recover_declaration_commas(parser, source, declaration.class_member);
            return true;
        }
        if spells(source, parser.current, ";") {
            advance(parser, source);
            return true;
        }
        return invalid_separator || parser.current.kind == TokenKind.End || parser.current.line_break ||
               (object_method && spells(source, parser.current, ",")) ||
               ((declaration.class_member || parser.global_augmentation || parser.namespace_body) &&
                spells(source, parser.current, "}"));
    }
    if !spells(source, parser.current, "{") {
        syntax_error(parser, parser.current.start, "TS1144: '{' or ';' expected.");
        return false;
    }
    let previous_await = parser.await_allowed;
    let previous_parameter = parser.in_parameter_initializer;
    parser.in_parameter_initializer = false;
    let previous_yield = parser.yield_allowed;
    parser.await_allowed = declaration.async_function;
    parser.yield_allowed = declaration.generator;
    if !declaration.ambient {
        if rest_comma >= 0 { parser.grammar.push(GrammarIssue { start: rest_comma, code: 1013 }); }
        for parameter in parser.parameters[declaration.parameter_start..declaration.parameter_end] {
            if parameter.binding >= 0 && parameter.optional && parameter.default_value < 0 {
                let start = if parameter.rest { parameter.rest_start }
                            else if parameter.property_start >= 0 { parameter.property_start } else { parameter.name.start };
                parser.grammar.push(GrammarIssue { start: start, code: 2463 });
            }
        }
    }
    if return_annotation >= 0 {
        typescript_only(parser, return_annotation, "TS8010: Type annotations can only be used in TypeScript files.");
    }
    declaration.body = parse_function_body(parser, source, declaration.class_member && !object_method);
    check_strict_parameters(parser, source, declaration.body, declaration.parameter_start, declaration.parameter_end);
    if arrow_body && spells(source, parser.current, "}") { recover_syntax(parser, "TS1128: Declaration or statement expected."); }
    if declaration.accessor == 's' { check_setter_returns(parser, declaration.body); }
    if declaration.body >= 0 && declaration.accessor == 'g' && !declaration.ambient &&
       parser.statements[declaration.body].child < 0 {
        parser.grammar.push(GrammarIssue { start: declaration.name.start, code: 2378 });
    }
    parser.await_allowed = previous_await;
    parser.in_parameter_initializer = previous_parameter;
    parser.yield_allowed = previous_yield;
    parser.top_level_await = previous_top_level_await;
    parser.class_static_block = previous_static_block;
    parser.new_target_allowed = previous_new_target;
    declaration.local_end = parser.locals.len;
    if declaration.body >= 0 && !object_method { recover_declaration_commas(parser, source, declaration.class_member); }
    return declaration.body >= 0;
}

recursive fn parse_class_static_block(parser: Parser&, source: const u8[:], member: Declaration&) -> bool {
    let await_allowed = parser.await_allowed;
    let top_level_await = parser.top_level_await;
    let yield_allowed = parser.yield_allowed;
    let static_block = parser.class_static_block;
    let new_target_allowed = parser.new_target_allowed;
    parser.await_allowed = false;
    parser.top_level_await = false;
    parser.yield_allowed = false;
    parser.class_static_block = true;
    parser.new_target_allowed = false;
    member.local_start = parser.locals.len;
    member.body = parse_function_body(parser, source);
    member.local_end = parser.locals.len;
    parser.class_static_block = static_block;
    parser.new_target_allowed = new_target_allowed;
    parser.yield_allowed = yield_allowed;
    parser.top_level_await = top_level_await;
    parser.await_allowed = await_allowed;
    return member.body >= 0;
}

fn class_modifier(source: const u8[:], token: Token) -> bool {
    return spells(source, token, "public") || spells(source, token, "private") ||
           spells(source, token, "protected") || spells(source, token, "readonly") ||
           spells(source, token, "override") || spells(source, token, "static") ||
           spells(source, token, "async") || spells(source, token, "abstract");
}

fn method_function_expression(parser: Parser&, method: const Declaration&) -> i64 {
    var first = -1;
    var previous = -1;
    for &parameter in parser.parameters[method.parameter_start..method.parameter_end] {
        let index = add_expression(parser, Expression {
            kind: ExpressionKind.ArrowParameter, token: parameter.name, left: parameter.type_start,
            alternate: parameter.type_end, optional: parameter.optional, default_value: parameter.default_value,
            binding: parameter.binding, rest: parameter.rest,
            parameter_start: if parameter.rest { parameter.rest_start } else if parameter.property_start >= 0 {
                parameter.property_start
            } else { parameter.name.start },
        });
        if previous >= 0 { parser.expressions[previous].right = index; }
        else { first = index; }
        previous = index;
    }
    return add_expression(parser, Expression {
        kind: ExpressionKind.Arrow, token: method.name, right: first, body: method.body,
        type_start: method.type_start, type_end: method.type_end,
        generic_start: method.generic_start, generic_end: method.generic_end,
        async_function: method.async_function, generator: method.generator, generator_method: true,
    });
}

struct PropertyModifiers {
    start: i64 = -1,
    flags: u8 = 0,
    reported: bool = false,
}

// Compare each declaration with the original, reporting its location once.
fn conflicting_modifiers(first: PropertyModifiers&, start: i64, flags: u8) -> bool, bool {
    if first.start < 0 {
        first.start = start;
        first.flags = flags;
    }
    if first.flags == flags { return false, false; }
    let original = !first.reported;
    first.reported = true;
    return original, true;
}

struct ClassBinding {
    first: i64,
    field_origin: i32 = -1,
    modifiers: PropertyModifiers = PropertyModifiers {},
    fields: i64 = 0,
    getters: i64 = 0,
    setters: i64 = 0,
    methods: i64 = 0,
    implementations: i64 = 0,
}

fn class_field_modifiers(source: const u8[:], start: i64, name: Token) -> u8 {
    var flags: u8 = if scan_spells(source, name.end, "?") { 1 } else { 0 };
    var token = scan(source, start);
    while token.start < name.start && token.kind == TokenKind.Identifier {
        if spells(source, token, "readonly") { flags |= 2; }
        if spells(source, token, "private") { flags |= 4; }
        if spells(source, token, "protected") { flags |= 8; }
        token = scan(source, token.end);
    }
    return flags;
}

fn check_class_field_modifiers(parser: Parser&, source: const u8[:], first: PropertyModifiers&, start: i64, name: Token) {
    let original, conflict = conflicting_modifiers(first, name.start, class_field_modifiers(source, start, name));
    if original { parser.grammar.push(GrammarIssue { start: first.start, code: 2687, first_name: first.start }); }
    if conflict { parser.grammar.push(GrammarIssue { start: name.start, code: 2687, first_name: first.start }); }
}

fn check_class_names(parser: Parser&, source: const u8[:], declaration: const Declaration&, static_side: bool) {
    let first = parser.class_members.len - declaration.class_member_count;
    var seen = HashTable<const u8[:], ClassBinding> {};
    var symbols = HashTable<const u8[:], ClassBinding> {};
    var private_names = HashTable<const u8[:], ClassBinding> {};
    var bytes: u8[>..] = [];
    var names: Token[>..] = [];
    for &member, offset in parser.class_members[first..] {
        if member.static_member != static_side || member.static_block { continue; }
        if member.computed_key >= 0 && property_name_token(source, member.name.start).end != member.name.end { continue; }
        let name, symbol = member_binding_key(source, member.name, bytes);
        names.push(member.name);
        let group: ClassBinding& = if source[member.name.start] == '#' { get_or_insert(private_names, name, ClassBinding { first: member.name.start }) }
                                   else if symbol { get_or_insert(symbols, name, ClassBinding { first: member.name.start }) }
                                   else { get_or_insert(seen, name, ClassBinding { first: member.name.start }) };
        if member.accessor != 0 && group.field_origin >= 0 {
            let original .= parser.class_members[first + (group.field_origin as i64)];
            if !original.function_declaration && original.type_start == original.type_end && original.initializer < 0 {
                original.previous_field = offset as! i32;
            }
        }
        if !member.function_declaration || member.accessor == 'g' {
            if group.field_origin < 0 { group.field_origin = offset as! i32; }
            else if !member.function_declaration { member.previous_field = group.field_origin; }
        }
        if member.accessor == 'g' { group.getters += 1; }
        else if member.accessor == 's' { group.setters += 1; }
        else if member.function_declaration {
            group.methods += 1;
            if member.body >= 0 { group.implementations += 1; }
            if !static_side && name == "constructor" {
                for &parameter in parser.parameters[member.parameter_start..member.parameter_end] {
                    // A binding pattern has no single name to add to the class.
                    if !parameter.property || parameter.binding >= 0 { continue; }
                    let property, _ = member_binding_key(source, parameter.name, bytes);
                    let field: ClassBinding& = get_or_insert(seen, property,
                                                            ClassBinding { first: parameter.name.start });
                    if property == "constructor" {
                        parser.grammar.push(GrammarIssue { start: parameter.name.start, code: 2398 });
                    }
                    check_class_field_modifiers(parser, source, field.modifiers, parameter.property_start, parameter.name);
                    if property == "constructor" { continue; }
                    names.push(parameter.name);
                    field.fields += 1;
                }
            }
        } else {
            check_class_field_modifiers(parser, source, group.modifiers, member.statement_start, member.name);
            group.fields += 1;
        }
    }
    // Report every declaration in a conflicting group, including signatures
    // preceding a second implementation. A getter and setter may coexist.
    for token in names {
        let name, symbol = member_binding_key(source, token, bytes);
        let group = if source[token.start] == '#' { get(private_names, name) }
                    else if symbol { get(symbols, name) } else { get(seen, name) };
        if group == null { continue; }
        if source[token.start] == '#' {
            for &other in parser.class_members[first..] {
                if other.static_member != static_side && !other.static_block && other.computed_key < 0 &&
                   spells(source, other.name, name) {
                    parser.grammar.push(GrammarIssue { start: token.start, code: 2804 });
                    break;
                }
            }
        }
        let accessors = group.getters + group.setters;
        if group.fields > 1 || group.getters > 1 || group.setters > 1 ||
           (group.fields > 0 && (group.methods > 0 || accessors > 0)) ||
           (group.methods > 0 && (accessors > 0 || (static_side && name == "prototype"))) {
            parser.grammar.push(GrammarIssue { start: token.start, code: 2300, first_name: group.first });
        } else if group.implementations > 1 {
            let code = if !static_side && name == "constructor" { 2392 } else { 2393 };
            parser.grammar.push(GrammarIssue { start: token.start, code: code });
        }
    }
}

fn recover_field_call(parser: Parser&, source: const u8[:]) -> bool {
    let unexpected = "TS1068: Unexpected token. A constructor, method, accessor, or property was expected.";
    recover_syntax(parser, "TS1441: Cannot start a function call in a type annotation.");
    advance(parser, source);
    // Arguments are read as separate class members once the annotation ends.
    loop {
        var separator = unexpected;
        if valid_method_name(source, parser.current) {
            let name = advance(parser, source);
            if spells(source, parser.current, ":") {
                advance(parser, source);
                if !parse_type_members(parser, source, true, TypeContext.Field) { return false; }
                separator = "TS1442: Expected '=' for property initializer.";
            } else if name.kind == TokenKind.Identifier {
                parser.recovered.push(ParseIssue { start: name.start, message: "TS1434: Unexpected keyword or identifier." });
            } else { separator = "TS1005: ';' expected."; }
        }
        if !spells(source, parser.current, ",") && !spells(source, parser.current, ")") { return false; }
        recover_syntax(parser, separator);
        let delimiter = advance(parser, source);
        if spells(source, delimiter, ")") { break; }
    }
    if spells(source, parser.current, "=") || spells(source, parser.current, "=>") {
        recover_syntax(parser, unexpected);
    }
    return true;
}

// Neither class fields nor enum members inherit an enclosing function's
// await, yield or new.target permissions. An enum inside a static block
// still uses that block's more specific await diagnostic.
recursive fn parse_member_initializer(parser: Parser&, source: const u8[:], enum_member: bool) -> i64 {
    let outer_target = parser.new_target_allowed;
    let outer_top_level = parser.top_level_await;
    let outer_await = parser.await_allowed;
    let outer_yield = parser.yield_allowed;
    let outer_static = parser.class_static_block;
    parser.new_target_allowed = false;
    parser.top_level_await = false;
    parser.await_allowed = false;
    parser.yield_allowed = false;
    parser.class_static_block = enum_member && outer_static;
    let initializer = parse_expression(parser, source, 1, !enum_member);
    parser.class_static_block = outer_static;
    parser.yield_allowed = outer_yield;
    parser.await_allowed = outer_await;
    parser.top_level_await = outer_top_level;
    parser.new_target_allowed = outer_target;
    return initializer;
}

// JavaScript classes declare members by assigning to properties of 'this' in
// their methods. Nested functions and classes have their own 'this'.
fn collect_assigned_members(parser: Parser&, source: const u8[:], declaration: Declaration&, first_member: i64,
                            first_expression: i64, first_statement: i64, first_class: i64) {
    var nested: Span[>..] = [];
    let last_member = parser.class_members.len;
    for index in first_expression..parser.expressions.len {
        let function .= parser.expressions[index];
        if function.kind != ExpressionKind.Arrow || function.body < 0 { continue; }
        var keyword = function.token;
        if spells(source, keyword, "async") { keyword = scan(source, keyword.end); }
        if !function.generator_method && !spells(source, keyword, "function") { continue; }
        var own = false;
        for member in first_member..last_member { own = own || parser.class_members[member].body == function.body; }
        if own { continue; }
        let body .= parser.statements[function.body];
        nested.push(Span { start: body.token.start, end: body.scope_end });
    }
    for index in first_class..parser.local_classes.len {
        let class .= parser.local_classes[index];
        if class.class_declaration { nested.push(Span { start: class.class_body_start, end: class.class_body_end }); }
    }
    for index in first_statement..parser.statements.len {
        let statement .= parser.statements[index];
        if statement.kind == StatementKind.Assignment && statement.assignment_operator == '=' {
            add_assigned_member(parser, source, declaration, first_member, last_member, nested[..], statement.child);
        }
    }
    for index in first_expression..parser.expressions.len {
        let assignment .= parser.expressions[index];
        if assignment.kind == ExpressionKind.Assignment && spells(source, assignment.token, "=") {
            add_assigned_member(parser, source, declaration, first_member, last_member, nested[..], assignment.left);
        }
    }
}

fn add_assigned_member(parser: Parser&, source: const u8[:], declaration: Declaration&, first_member: i64, last_member: i64,
                       nested: const Span[:], target: i64) {
    if target < 0 { return; }
    let property .= parser.expressions[target];
    if property.kind != ExpressionKind.Property || property.left < 0 || source[property.token.start] == '#' { return; }
    let receiver .= parser.expressions[property.left];
    if receiver.kind != ExpressionKind.Leaf || !spells(source, receiver.token, "this") { return; }
    let at = receiver.token.start;
    for span in nested { if span.start <= at && at < span.end { return; } }
    var owner = -1;
    for index in first_member..last_member {
        let member .= parser.class_members[index];
        if member.body < 0 { continue; }
        let body .= parser.statements[member.body];
        if body.token.start <= at && at < body.scope_end { owner = index; break; }
    }
    if owner < 0 { return; }
    let static_member = parser.class_members[owner].static_member;
    for index in first_member..parser.class_members.len {
        let member .= parser.class_members[index];
        if member.static_member == static_member && !member.static_block && member.computed_key < 0 &&
           object_member_name(source, member.name) == source[property.token.start..property.token.end] { return; }
    }
    parser.class_members.push(Declaration {
        keyword: declaration.keyword, name: property.token, type_start: parser.type_members.len,
        type_end: parser.type_members.len, alias: false, exported: false, export_list: false, module_import: false,
        statement_start: at, starts_statement: true, ends_statement: true, initializer: -1,
        class_member: true, assigned_field: true, static_member: static_member,
        generic_start: declaration.generic_start, generic_end: declaration.generic_end,
    });
    declaration.class_member_count += 1;
}

recursive fn parse_class(parser: Parser&, source: const u8[:], declaration: Declaration&,
                         ambient_syntax: bool = false) -> bool {
    declaration.class_declaration = true;
    let first_expression = parser.expressions.len;
    let first_statement = parser.statements.len;
    let first_class = parser.local_classes.len;
    let first_member = parser.class_members.len;
    recover_qualified_declaration_name(parser, source);
    if declaration.decorators >= 0 {
        declaration.local_start = parser.locals.len;
        declaration.local_end = parser.locals.len;
    }
    if !declaration.anonymous { check_type_declaration_name(parser, source, declaration.name, 2414); }
    if !parse_declaration_type_parameters(parser, source, declaration) { return false; }
    declaration.type_start = parser.type_members.len;
    var extended = false;
    var invalid = false;
    while heritage_clause(source, parser.current) {
        let clause = advance(parser, source);
        let contract = spells(source, clause, "implements");
        if contract {
            typescript_only(parser, clause.start, "TS8005: 'implements' clauses can only be used in TypeScript files.");
        }
        let repeated = if contract { declaration.implements_start >= 0 } else { extended };
        if repeated {
            if !invalid { parser.grammar.push(GrammarIssue { start: clause.start, code: if contract { 1175 } else { 1172 } }); }
            if !parse_heritage_types(parser, source, clause, true) { return false; }
            invalid = true;
            continue;
        }
        if contract {
            declaration.implements_start = parser.type_members.len;
            if !parse_heritage_types(parser, source, clause, false) { return false; }
            continue;
        }
        if declaration.implements_start >= 0 && !invalid {
            parser.grammar.push(GrammarIssue { start: clause.start, code: 1173 });
            invalid = true;
        }
        extended = true;
        if !object_base_follows(source, parser.current) && heritage_separator(parser, source, clause) { continue; }
        if spells(source, parser.current, "void") {
            recover_syntax(parser, "TS1109: Expression expected.");
            advance(parser, source);
            continue;
        }
        parser.has_flow = true;
        declaration.local_start = parser.locals.len;
        let module_await = parser.top_level_await && !parser.namespace_body && !parser.await_allowed &&
                           spells(source, parser.current, "await");
        if module_await {
            parser.module_await_issues.push(ParseIssue { start: parser.current.start, message: "TS1109: Expression expected." });
            let after = scan(source, parser.current.end);
            if spells(source, after, "<") || spells(source, after, ".") {
                parser.module_await_issues.push(ParseIssue { start: after.start, message: "TS1109: Expression expected." });
            }
        }
        if module_await && scan_spells(source, parser.current.end, "{") {
            let name = advance(parser, source);
            declaration.initializer = add_expression(parser, Expression { kind: ExpressionKind.Leaf, token: name });
        } else {
            declaration.initializer = parse_expression(parser, source, PRECEDENCE_UNARY, true, ExpressionEnd.Statement, true);
        }
        declaration.local_end = parser.locals.len;
        if declaration.initializer < 0 { return false; }
        if spells(source, parser.current, "<") {
            let first = parser.type_members.len;
            let close = parse_generic_type_arguments(parser, source, -1);
            if close < 0 { return false; }
            if module_await {
                parser.module_await_issues.push(ParseIssue { start: close - 1, message: "TS1005: ',' expected." });
            }
            let base .= parser.expressions[declaration.initializer];
            if base.kind == ExpressionKind.Leaf || base.kind == ExpressionKind.Property {
                parser.expressions[declaration.initializer].type_start = first;
                parser.expressions[declaration.initializer].type_end = parser.type_members.len;
            } else if base.kind == ExpressionKind.Call && !base.construct {
                var argument = first;
                while argument < parser.type_members.len {
                    declaration.base_call_type_arguments += 1;
                    argument = parser.type_members[argument].argument_end;
                }
            }
        }
        if spells(source, parser.current, ",") {
            let comma = advance(parser, source);
            if heritage_separator(parser, source, comma) { continue; }
            parser.grammar.push(GrammarIssue { start: parser.current.start, code: 1174 });
            if !parse_heritage_types(parser, source, comma, true) { return false; }
            invalid = true;
        }
    }
    declaration.type_end = parser.type_members.len;
    if parser.current.kind == TokenKind.End || spells(source, parser.current, "(") {
        recover_syntax(parser, "TS1005: '{' expected.");
        // A typed parameter list or a trailing block starts a separate
        // arrow expression with a missing arrow.
        if parser.current.kind != TokenKind.End {
            let first = scan(source, parser.current.end);
            let body = token_after_parentheses(source, first);
            let typed = spells(source, first, "...") || (first.kind == TokenKind.Identifier && scan_spells(source, first.end, ":"));
            if spells(source, body, "{") || (typed && (spells(source, body, ";") || body.kind == TokenKind.End)) {
                while parser.current.start < body.start { advance(parser, source); }
                if body.kind == TokenKind.End && parser.previous_end < body.start {
                    parser.recovered.push(ParseIssue { start: parser.previous_end, message: "TS1003: Identifier expected." });
                }
                recover_syntax(parser, "TS1005: '=>' expected.");
            } else if spells(source, first, ")") && (spells(source, body, ";") || body.kind == TokenKind.End) {
                advance(parser, source);
                recover_syntax(parser, "TS1109: Expression expected.");
                advance(parser, source);
                finish_statement(parser, source);
            }
        }
        return true;
    }
    if !spells(source, parser.current, "{") { return false; }
    declaration.class_body_start = parser.current.start;
    var seen_index_signatures: i64[3] = [-1, -1, -1];
    let broad_keys: u8[3] = [TYPE_STRING, TYPE_NUMBER, INDEX_SYMBOL_KEY];
    advance(parser, source);
    while !spells(source, parser.current, "}") {
        if parser.current.kind == TokenKind.End {
            syntax_error(parser, parser.current.start, "TS1005: '}' expected.");
            return false;
        }
        if spells(source, parser.current, ";") {
            advance(parser, source);
            continue;
        }
        if spells(source, parser.current, "{") {
            recover_syntax(parser, "TS1068: Unexpected token. A constructor, method, accessor, or property was expected.");
            return true;
        }
        let declaration_keyword = spells(source, parser.current, "class") || spells(source, parser.current, "enum") ||
                                  spells(source, parser.current, "var") || spells(source, parser.current, "let") ||
                                  spells(source, parser.current, "function");
        let block_keyword = spells(source, parser.current, "try") || spells(source, parser.current, "do");
        let receiver = spells(source, parser.current, "this");
        let global = spells(source, parser.current, "global");
        let namespace_keyword = spells(source, parser.current, "namespace") || spells(source, parser.current, "module");
        if declaration_keyword || block_keyword || receiver || global || namespace_keyword {
            let next = scan(source, parser.current.end);
            if (declaration_keyword && !next.line_break && next.kind == TokenKind.Identifier) ||
               (global && !next.line_break && (next.kind == TokenKind.Identifier || spells(source, next, "{"))) ||
               (namespace_keyword && !next.line_break && next.kind == TokenKind.Identifier && scan_spells(source, next.end, "{")) ||
               (receiver && spells(source, next, ".")) ||
               (block_keyword && spells(source, next, "{")) {
                recover_syntax(parser, "TS1068: Unexpected token. A constructor, method, accessor, or property was expected.");
                // End the class here and let the enclosing scope consume the statement.
                return true;
            }
        }
        let decorator_locals = parser.locals.len;
        var decorators = if spells(source, parser.current, "@") { parse_decorators(parser, source) } else { -1 };
        if decorators == -2 { return false; }
        if decorators >= 0 && spells(source, parser.current, "}") {
            parser.recovered.push(ParseIssue { start: parser.previous_end, message: "TS1146: Declaration expected." });
            break;
        }
        if decorators >= 0 && spells(source, parser.current, "{") {
            parser.recovered.push(ParseIssue { start: parser.previous_end, message: "TS1146: Declaration expected." });
            recover_syntax(parser, "TS1005: ';' expected.");
            return true;
        }
        var name = advance(parser, source);
        let statement_start = name.start;
        var static_member = false;
        var misplaced_static = false;
        var override_member = false;
        var async_function = false;
        var readonly_member = false;
        var auto_accessor = false;
        var declare_member = false;
        var declare_start = -1;
        var abstract_start = -1;
        var const_member = false;
        var async_start = -1;
        var accessibility = -1;
        var invalid_index_modifier = -1;
        var export_start = -1;
        var method_modifier = -1;
        var constructor_modifier = -1;
        var order = GrammarIssue { start: -1, code: 0 };
        let modifier_issues = parser.grammar.len;
        while (class_modifier(source, name) || spells(source, name, "accessor") || spells(source, name, "const") ||
               spells(source, name, "declare") || spells(source, name, "export")) &&
              (parser.current.kind == TokenKind.Identifier || parser.current.kind == TokenKind.String ||
               parser.current.kind == TokenKind.Number || spells(source, parser.current, "[") ||
               spells(source, parser.current, "*") || spells(source, parser.current, "@")) {
            if parser.current.line_break &&
               (spells(source, name, "async") || spells(source, name, "accessor") ||
                spells(source, name, "declare") || spells(source, name, "const") ||
                spells(source, name, "abstract")) { break; }
            if static_member && spells(source, name, "static") {
                // The second static names the field. A line break can end
                // that field before the next class member starts.
                misplaced_static = !parser.current.line_break;
                break;
            }
            // Only static and readonly are legal on a class index signature.
            // Wait until we can distinguish it from a computed class member.
            if invalid_index_modifier < 0 && !spells(source, name, "static") && !spells(source, name, "readonly") {
                invalid_index_modifier = name.start;
            }
            if spells(source, name, "export") && export_start < 0 { export_start = name.start; }
            if order.code == 0 && name.start > statement_start { order = modifier_order_issue(source, statement_start, name); }
            if spells(source, name, "public") || spells(source, name, "protected") || spells(source, name, "private") {
                accessibility = name.start;
            }
            if spells(source, name, "readonly") || spells(source, name, "accessor") {
                method_modifier = name.start;
            }
            if constructor_modifier < 0 && (spells(source, name, "static") || spells(source, name, "override") ||
               spells(source, name, "async")) { constructor_modifier = name.start; }
            const_member = const_member || spells(source, name, "const");
            static_member = static_member || spells(source, name, "static");
            override_member = override_member || spells(source, name, "override");
            if spells(source, name, "async") {
                async_start = name.start;
                async_function = true;
            }
            readonly_member = readonly_member || spells(source, name, "readonly");
            auto_accessor = auto_accessor || spells(source, name, "accessor");
            if spells(source, name, "declare") {
                declare_start = name.start;
                declare_member = true;
            }
            if spells(source, name, "abstract") { abstract_start = name.start; }
            if spells(source, parser.current, "@") {
                recover_syntax(parser, "TS1436: Decorators must precede the name and all keywords of property declarations.");
                decorators = parse_decorators(parser, source, decorators);
                if decorators == -2 { return false; }
            }
            name = advance(parser, source);
        }
        if misplaced_static {
            parser.recovered.push(ParseIssue { start: name.start, message: "TS1434: Unexpected keyword or identifier." });
            continue;
        }
        if name.start != statement_start && (spells(source, name, "var") || spells(source, name, "let")) &&
           !parser.current.line_break && parser.current.kind == TokenKind.Identifier {
            parser.recovered.push(ParseIssue { start: name.start, message: "TS1440: Variable declaration not allowed at this location." });
            continue;
        }
        // A bare block after a modifier ends the class. Leave the block
        // for the enclosing statement parser, including any nested errors.
        if name.kind == TokenKind.Identifier && !spells(source, name, "static") && spells(source, parser.current, "{") {
            let unexpected = "TS1068: Unexpected token. A constructor, method, accessor, or property was expected.";
            let contextual = spells(source, name, "async") || spells(source, name, "abstract") ||
                             spells(source, name, "declare") || spells(source, name, "export");
            if parser.current.line_break {
                recover_syntax(parser, unexpected);
            } else if (contextual || reserved_binding_name(source, name) || spells(source, name, "constructor")) &&
                      name.start == statement_start && decorators < 0 {
                parser.recovered.push(ParseIssue { start: name.start, message: unexpected });
            } else if class_modifier(source, name) || spells(source, name, "accessor") || contextual {
                parser.recovered.push(ParseIssue { start: name.end, message: "TS1146: Declaration expected." });
                recover_syntax(parser, "TS1005: ';' expected.");
            } else {
                parser.recovered.push(ParseIssue { start: name.start, message: "TS1434: Unexpected keyword or identifier." });
                recover_syntax(parser, unexpected);
            }
            return true;
        }
        if !spells(source, name, "[") || !index_parameters_follow(source, parser.current) {
            if export_start >= 0 { parser.grammar.push(GrammarIssue { start: export_start, code: 1031 }); }
            if const_member { parser.grammar.push(GrammarIssue { start: name.start, code: 1248 }); }
        }
        if auto_accessor { parser.has_decorator_syntax = true; }
        let generator = spells(source, name, "*");
        let generator_start = name.start;
        if generator {
            if !valid_method_name(source, parser.current) {
                missing_identifier(parser, parser.current, name.end);
                return false;
            }
            name = advance(parser, source);
        }
        var accessor: u8 = 0;
        if (parser.current.kind == TokenKind.Identifier || parser.current.kind == TokenKind.String ||
             parser.current.kind == TokenKind.Number || spells(source, parser.current, "[")) &&
           (spells(source, name, "get") || spells(source, name, "set")) {
            accessor = if spells(source, name, "get") { 'g' } else { 's' };
            name = advance(parser, source);
            if async_start >= 0 { parser.grammar.push(GrammarIssue { start: async_start, code: 1042 }); }
        }
        if name.kind == TokenKind.Identifier && !parser.current.line_break &&
           (spells(source, parser.current, ".") || spells(source, parser.current, "[")) {
            // Resume at the property name, or at the computed member.
            parser.recovered.push(ParseIssue { start: name.start, message: "TS1434: Unexpected keyword or identifier." });
            if spells(source, parser.current, ".") {
                recover_syntax(parser, "TS1068: Unexpected token. A constructor, method, accessor, or property was expected.");
                advance(parser, source);
            }
            continue;
        }
        if name.kind == TokenKind.Identifier && source[name.start] == '#' {
            if accessibility >= 0 { parser.grammar.push(GrammarIssue { start: accessibility, code: 18010 }); }
            else if abstract_start >= 0 { parser.grammar.push(GrammarIssue { start: abstract_start, code: 18019 }); }
            if spells(source, name, "#constructor") { parser.grammar.push(GrammarIssue { start: name.start, code: 18012 }); }
        }
        var computed_key = -1;
        if spells(source, name, "[") {
            let parameter = parser.current;
            if index_parameters_follow(source, parameter) {
                if decorators >= 0 || auto_accessor { return false; }
                if invalid_index_modifier >= 0 {
                    parser.grammar.push(GrammarIssue { start: invalid_index_modifier, code: 1071 });
                }
                let index = parser.type_members.len;
                parser.type_members.push(TypeSyntax {
                    kind: TypeSyntaxKind.IndexSignature, token: parameter,
                    readonly_property: readonly_member, static_index: static_member, override_index: override_member,
                    index_signature_start: statement_start, argument_end: declaration.class_index_start,
                });
                typescript_only(parser, statement_start, "TS8017: Signature declarations can only be used in TypeScript files.");
                if !parse_index_parameters(parser, source, index, statement_start) { return false; }
                if !static_member && parser.type_members[index].arguments > 0 {
                    let keys = broad_index_keys(source, parser.type_members, index + 1, parser.type_members.len);
                    for slot in broad_keys.len {
                        let key = broad_keys[slot];
                        if (keys & key) == 0 { continue; }
                        let previous = seen_index_signatures[slot];
                        if previous >= 0 {
                            parser.type_members[previous].duplicate_index_keys |= key;
                            parser.type_members[index].duplicate_index_keys |= key;
                        }
                        seen_index_signatures[slot] = index;
                    }
                }
                advance(parser, source);
                if spells(source, parser.current, ":") {
                    advance(parser, source);
                    if !parse_type_members(parser, source) { return false; }
                }
                if !finish_statement(parser, source) {
                    if !valid_method_name(source, parser.current) { return false; }
                    recover_syntax(parser, "TS1005: ';' expected.");
                }
                parser.type_members[index].end = parser.type_members.len;
                declaration.class_index_start = index;
                continue;
            }
            computed_key = parse_sequence(parser, source);
            if computed_key < 0 || !spells(source, parser.current, "]") { return false; }
            name.end = advance(parser, source).end;
        } else if name.kind != TokenKind.Identifier && name.kind != TokenKind.String && name.kind != TokenKind.Number {
            return false;
        }
        let marker = parser.type_members.len;
        if ambient_syntax { parser.type_members.push(TypeSyntax { kind: TypeSyntaxKind.AmbientClassMember, token: name }); }
        let start = parser.type_members.len;
        let static_block = spells(source, name, "static") && spells(source, parser.current, "{");
        if !static_block && order.code != 0 && parser.grammar.len == modifier_issues { parser.grammar.push(order); }
        var member = Declaration {
            keyword: declaration.keyword, name: name, type_start: start, type_end: start,
            alias: false, exported: false, export_list: false, module_import: false,
            statement_start: statement_start,
            starts_statement: true, ends_statement: true, initializer: -1,
            generator: generator, class_member: true, decorators: decorators, auto_accessor: auto_accessor,
            computed_key: computed_key, static_member: static_member || static_block,
            static_block: static_block, override_member: override_member,
            abstract_start: abstract_start,
            async_function: async_function,
            accessor: accessor,
            ambient: declaration.ambient || declare_member,
        };
        if static_block {
            if !parse_class_static_block(parser, source, member) { return false; }
        } else {
            let constructor_name = spells(source, name, "constructor");
            if constructor_name && accessor == 0 && !generator && !spells(source, parser.current, "(") &&
               !spells(source, parser.current, "<") {
                recover_syntax(parser, "TS1005: '(' expected.");
            }
            let optional = !parser.current.line_break && spells(source, parser.current, "?");
            if ambient_syntax { parser.type_members[marker].optional = optional; }
            let optional_start = if optional { advance(parser, source).start } else { -1 };
            if optional { typescript_only_question(parser, optional_start); }
            typescript_only_modifiers(parser, source, statement_start, name.start);
            if spells(source, parser.current, "(") || spells(source, parser.current, "<") {
                let constructor = constructor_name || (name.kind == TokenKind.String &&
                                  object_member_name(source, name) == "constructor");
                if declare_member {
                    parser.grammar.push(GrammarIssue { start: declare_start, code: 1031 });
                    if constructor || accessor != 0 { member.ambient = declaration.ambient; }
                } else if parser.grammar.len == modifier_issues {
                    if method_modifier >= 0 {
                        parser.grammar.push(GrammarIssue { start: method_modifier, code: if readonly_member { 1024 } else { 1275 } });
                    } else if constructor && accessor == 0 && !generator {
                        if constructor_modifier >= 0 {
                            parser.grammar.push(GrammarIssue { start: constructor_modifier, code: 1089 });
                            member.override_member = false;
                        }
                    }
                }
                let invalid_modifier = parser.grammar.len > modifier_issues;
                if generator && declaration.ambient && !invalid_modifier &&
                   (abstract_start < 0 || declaration.abstract_start >= 0) {
                    parser.grammar.push(GrammarIssue { start: generator_start, code: 1221 });
                } else if constructor_name && (accessor != 0 || generator) {
                    parser.grammar.push(GrammarIssue { start: name.start, code: if generator { 1368 } else { 1341 } });
                }
                let overload_star = if generator && !constructor_name && !invalid_modifier &&
                    (abstract_start < 0 || declaration.abstract_start >= 0) { generator_start } else { -1 };
                // parse_function also marks bodyless overloads as ambient.
                // Keep the original declaration context for signature checks.
                member.ambient_signature = member.ambient;
                if !parse_function(parser, source, member, optional, false, invalid_modifier, overload_star) { return false; }
                if member.body < 0 {
                    typescript_only(parser, statement_start, "TS8017: Signature declarations can only be used in TypeScript files.");
                }
            } else {
                if auto_accessor && optional_start >= 0 && parser.grammar.len == modifier_issues {
                    parser.grammar.push(GrammarIssue { start: optional_start, code: 1276 });
                }
                if name.kind == TokenKind.String && object_member_name(source, name) == "constructor" {
                    parser.grammar.push(GrammarIssue { start: name.start, code: 18006 });
                }
                if name.kind == TokenKind.Identifier && source[name.start] == '#' && declare_member && accessibility < 0 {
                    parser.grammar.push(GrammarIssue { start: declare_start, code: 18019 });
                }
                if generator {
                    syntax_error(parser, parser.current.start, "TS1005: '(' expected.");
                    return false;
                }
                member.local_start = parser.locals.len;
                if !parser.current.line_break && spells(source, parser.current, "!") {
                    member.assignment_assertion = advance(parser, source).start;
                }
                if spells(source, parser.current, ":") {
                    advance(parser, source);
                    typescript_only_annotation(parser);
                    let unique_error = if static_member && readonly_member { 0 } else { 1331 };
                    if !parse_declared_type(parser, source, name, unique_error, TypeContext.Field) { return false; }
                    member.type_end = parser.type_members.len;
                    if spells(source, parser.current, "(") && !recover_field_call(parser, source) { return false; }
                }
                if spells(source, parser.current, "=") {
                    advance(parser, source);
                    member.initializer = parse_member_initializer(parser, source, false);
                    if member.initializer < 0 { return false; }
                    // Untyped readonly ambient fields have separate literal/enum rules.
                    // An invalid decorator takes precedence over the initializer diagnostic.
                    if member.ambient && decorators < 0 && abstract_start < 0 && !auto_accessor &&
                       (!readonly_member || member.type_start < member.type_end) {
                        parser.grammar.push(GrammarIssue {
                            start: expression_start(parser.expressions, member.initializer), code: 1039,
                        });
                    }
                }
                member.local_end = parser.locals.len;
                if !finish_statement(parser, source) {
                    if spells(source, parser.current, "@") {
                        recover_syntax(parser, "TS1436: Decorators must precede the name and all keywords of property declarations.");
                    } else if member.computed_key >= 0 && member.initializer < 0 && spells(source, parser.current, ".") &&
                              scan(source, parser.current.end).kind == TokenKind.Identifier {
                        // A computed name ends the field. Resume at the next
                        // member so its parameter list can recover independently.
                        recover_syntax(parser, "TS1005: ';' expected.");
                        advance(parser, source);
                    } else if member.initializer >= 0 && spells(source, parser.current, ":") {
                        recover_syntax(parser, "TS1005: ';' expected.");
                        advance(parser, source);
                    } else if valid_method_name(source, parser.current) || spells(source, parser.current, "{") {
                        recover_syntax(parser, if member.initializer < 0 && member.type_end > member.type_start {
                            "TS1442: Expected '=' for property initializer."
                        } else { "TS1005: ';' expected." });
                        if spells(source, parser.current, "{") { return true; }
                    } else { return false; }
                }
            }
        }
        if ambient_syntax {
            parser.type_members[marker].arguments = member.generic_count;
            parser.type_members[marker].end = parser.type_members.len;
            parser.type_members[marker].base_end = -1;
            if member.computed_key < 0 && !member.static_block && member.accessor != 's' {
                var modifier = scan(source, statement_start);
                var visible = true;
                while modifier.start < name.start {
                    if spells(source, modifier, "private") || spells(source, modifier, "protected") {
                        visible = false;
                        break;
                    }
                    modifier = scan(source, modifier.end);
                }
                if visible {
                    parser.type_members[marker].ambient_static = member.static_member;
                    // Callable class markers refer to the declaration parameter arena.
                    if member.function_declaration && member.accessor == 0 {
                        parser.type_members[marker].base_end = member.parameter_start;
                        parser.type_members[marker].argument_end = member.parameter_end;
                    } else {
                        parser.type_members[marker].argument_end = member.type_start;
                    }
                }
            }
        }
        if member.generic_count == 0 {
            member.generic_start = declaration.generic_start;
            member.generic_end = declaration.generic_end;
        }
        if declaration.local_class && member.function_declaration && member.body >= 0 {
            member.method_body = method_function_expression(parser, member);
        }
        if decorators >= 0 {
            member.local_start = decorator_locals;
            member.local_end = parser.locals.len;
        }
        parser.class_members.push(member);
        declaration.class_member_count += 1;
    }
    if parser.javascript && !ambient_syntax {
        collect_assigned_members(parser, source, declaration, first_member, first_expression, first_statement, first_class);
    }
    check_class_names(parser, source, declaration, false);
    check_class_names(parser, source, declaration, true);
    declaration.class_body_end = parser.current.start;
    advance(parser, source);
    return true;
}

fn parse_import_type_options(parser: Parser&, source: const u8[:]) -> i64 {
    advance(parser, source);
    if parser.current.kind == TokenKind.End {
        return syntax_error(parser, parser.current.start, "TS1005: '{' expected.");
    }
    expect_token(parser, source, "{", "TS1005: '{' expected.");
    if spells(source, parser.current, "assert") { report_import_assertion(parser); }
    if spells(source, parser.current, "assert") || spells(source, parser.current, "with") { advance(parser, source); }
    else { recover_syntax(parser, "TS1005: 'with' expected."); }
    expect_token(parser, source, ":", "TS1005: ':' expected.");
    let open = parser.current;
    if expect_token(parser, source, "{", "TS1005: '{' expected.") {
        loop {
            let key = parse_attribute_key(parser, source);
            if key == AttributeKey.End { break; }
            if key == AttributeKey.Skipped { continue; }
            // A type has no expression arena, so only literal values are kept.
            if advance(parser, source).kind != TokenKind.String { return -1; }
            if !attribute_list_continues(parser, source) { break; }
        }
        expect_token(parser, source, "}", "TS1005: '}' expected.");
    }
    if spells(source, parser.current, ",") { advance(parser, source); }
    expect_token(parser, source, "}", "TS1005: '}' expected.");
    let key = scan(source, open.end);
    if key.kind == TokenKind.String && object_member_name(source, key) == "resolution-mode" {
        let mode = scan(source, scan(source, key.end).end);
        if mode.kind == TokenKind.String && object_member_name(source, mode) == "require" { return 1; }
        if mode.kind == TokenKind.String && object_member_name(source, mode) == "import" { return 2; }
    }
    return 0;
}

// Whether a token can begin an expression, counting binary operators, whose
// missing left operand TypeScript diagnoses separately.
fn starts_expression(source: const u8[:], token: const Token&) -> bool {
    if token.kind == TokenKind.End { return false; }
    if spells(source, token, "import") {
        let next = scan(source, token.end);
        return spells(source, next, "(") || spells(source, next, ".") || spells(source, next, "<");
    }
    if token.kind == TokenKind.Identifier {
        return !reserved_binding_name(source, token) || spells(source, token, "class") || spells(source, token, "delete") ||
               spells(source, token, "false") || spells(source, token, "function") || spells(source, token, "in") || spells(source, token, "instanceof") || spells(source, token, "new") ||
               spells(source, token, "null") || spells(source, token, "super") || spells(source, token, "this") ||
               spells(source, token, "true") || spells(source, token, "typeof") || spells(source, token, "void");
    }
    if token.kind != TokenKind.Punctuation { return true; }
    return binary_precedence(source, token) > 0 || spells(source, token, "(") || spells(source, token, "[") ||
           spells(source, token, "{") || spells(source, token, "<") || spells(source, token, "`") ||
           spells(source, token, "!") || spells(source, token, "~") || spells(source, token, "++") ||
           spells(source, token, "--") || spells(source, token, "@") || spells(source, token, "/");
}

fn starts_statement_token(source: const u8[:], token: const Token&) -> bool {
    return starts_expression(source, token) || spells(source, token, ";") ||
           (token.kind == TokenKind.Identifier && !spells(source, token, "case") && !spells(source, token, "default") &&
            !spells(source, token, "else") && !spells(source, token, "extends"));
}

// Parse one value, leaving a token that cannot begin it for the enclosing
// production once the missing expression is diagnosed.
recursive fn parse_required_expression(parser: Parser&, source: const u8[:]) -> i64 {
    if parser.current.kind == TokenKind.Punctuation && binary_precedence(source, parser.current) > 0 &&
       !unary_operator(source, parser.current) && !spells(source, parser.current, "<") && !spells(source, parser.current, "/") {
        recover_syntax(parser, "TS1109: Expression expected.");
        advance(parser, source);
    }
    if !starts_expression(source, parser.current) {
        recover_syntax(parser, "TS1109: Expression expected.");
        return add_expression(parser, Expression { kind: ExpressionKind.Leaf, token: parser.current });
    }
    return parse_expression(parser, source, 1);
}

fn expect_token(parser: Parser&, source: const u8[:], spelling: const u8[:], message: const u8[:]) -> bool {
    if spells(source, parser.current, spelling) {
        advance(parser, source);
        return true;
    }
    recover_syntax(parser, message);
    return false;
}

enum AttributeKey { Value, Skipped, End }

// Read the name and colon before an import attribute's value.
fn parse_attribute_key(parser: Parser&, source: const u8[:]) -> AttributeKey {
    if spells(source, parser.current, "}") || parser.current.kind == TokenKind.End { return AttributeKey.End; }
    if parser.current.kind == TokenKind.Identifier || parser.current.kind == TokenKind.String {
        advance(parser, source);
        expect_token(parser, source, ":", "TS1005: ':' expected.");
        return AttributeKey.Value;
    }
    recover_syntax(parser, "TS1478: Identifier or string literal expected.");
    if starts_statement_token(source, parser.current) { return AttributeKey.End; }
    advance(parser, source);
    return AttributeKey.Skipped;
}

fn attribute_list_continues(parser: Parser&, source: const u8[:]) -> bool {
    if spells(source, parser.current, ",") {
        advance(parser, source);
        return true;
    }
    if spells(source, parser.current, "}") { return false; }
    recover_syntax(parser, "TS1005: ',' expected.");
    return parser.current.kind == TokenKind.Identifier || parser.current.kind == TokenKind.String;
}

fn parse_import_attributes(parser: Parser&, source: const u8[:]) -> bool {
    if spells(source, parser.current, "assert") { report_import_assertion(parser); }
    advance(parser, source);
    if !expect_token(parser, source, "{", "TS1005: '{' expected.") { return true; }
    loop {
        let key = parse_attribute_key(parser, source);
        if key == AttributeKey.End { break; }
        if key == AttributeKey.Skipped { continue; }
        let value = parser.current;
        let expression = parse_required_expression(parser, source);
        if expression < 0 { return false; }
        if parser.expressions[expression].kind != ExpressionKind.Leaf || value.kind != TokenKind.String {
            parser.grammar.push(GrammarIssue { start: value.start, code: 2858 });
        }
        if !attribute_list_continues(parser, source) { break; }
    }
    expect_token(parser, source, "}", "TS1005: '}' expected.");
    return true;
}

fn report_import_assertion(parser: Parser&) {
    recover_syntax(parser, "TS2880: Import assertions have been replaced by import attributes. Use 'with' instead of 'assert'.");
}

fn parse_require_specifier(parser: Parser&, source: const u8[:]) -> Token, bool {
    let require = advance(parser, source);
    if !spells(source, require, "require") || !spells(source, parser.current, "(") { return require, false; }
    advance(parser, source);
    let specifier, valid = parse_module_specifier(parser, source);
    if !valid { return specifier, false; }
    expect_token(parser, source, ")", "TS1005: ')' expected.");
    return specifier, true;
}

fn parse_qualified_reference(parser: Parser&, source: const u8[:]) -> bool {
    var previous_end = parser.current.start;
    loop {
        let part = advance(parser, source);
        if part.kind == TokenKind.Number || part.kind == TokenKind.String {
            parser.recovered.push(ParseIssue { start: part.start, message: "TS1003: Identifier expected." });
            return true;
        }
        if part.kind != TokenKind.Identifier {
            missing_identifier(parser, part, previous_end);
            return false;
        }
        if reserved_binding_name(source, part) {
            parser.recovered.push(ParseIssue { start: part.start, message: "", grammar_code: 1359 });
        }
        let end = parser.type_members.len + 1;
        parser.type_members.push(TypeSyntax { kind: TypeSyntaxKind.QueryProperty, token: part, base_end: end, end: end });
        if !spells(source, parser.current, ".") { break; }
        previous_end = advance(parser, source).end;
    }
    return true;
}

fn parse_ambient_qualified_reference(parser: Parser&, source: const u8[:], marker: TypeSyntax) -> bool {
    let index = parser.type_members.len;
    parser.type_members.push(marker);
    parser.type_members[index].base_end = index + 1;
    if !parse_qualified_reference(parser, source) { return false; }
    parser.type_members[index].end = parser.type_members.len;
    return finish_statement(parser, source);
}

fn parse_ambient_import_equals(parser: Parser&, source: const u8[:], binding: Token, type_only: bool,
                               exported: bool, statement: i64) -> bool {
    advance(parser, source);
    if !spells(source, parser.current, "require") || !scan_spells(source, parser.current.end, "(") {
        return parse_ambient_qualified_reference(parser, source, TypeSyntax {
            kind: TypeSyntaxKind.AmbientQualifiedImport, token: binding,
            arguments: if type_only { 1 } else { 0 }, ambient_exported: exported, argument_end: statement,
        });
    }
    let module, valid = parse_require_specifier(parser, source);
    if !valid || module.kind != TokenKind.String || !finish_statement(parser, source) { return false; }
    let index = parser.type_members.len;
    parser.type_members.push(TypeSyntax {
        kind: TypeSyntaxKind.AmbientImportEquals, token: binding, base_end: index + 2, end: index + 2,
        arguments: if type_only { 1 } else { 0 }, ambient_exported: exported, argument_end: statement,
    });
    parser.type_members.push(TypeSyntax { kind: TypeSyntaxKind.ImportSpecifier, token: module });
    return true;
}

fn statement_keyword(source: const u8[:], token: const Token&) -> bool {
    if token.kind != TokenKind.Identifier { return false; }
    return spells(source, token, "break") || spells(source, token, "case") || spells(source, token, "catch") ||
           spells(source, token, "const") || spells(source, token, "continue") || spells(source, token, "debugger") ||
           spells(source, token, "default") || spells(source, token, "do") || spells(source, token, "else") ||
           spells(source, token, "export") || spells(source, token, "finally") || spells(source, token, "for") ||
           spells(source, token, "if") || spells(source, token, "return") || spells(source, token, "switch") ||
           spells(source, token, "throw") || spells(source, token, "try") || spells(source, token, "var") ||
           spells(source, token, "while") || spells(source, token, "with");
}

fn reserved_binding_name(source: const u8[:], token: const Token&) -> bool {
    return spells(source, token, "break") || spells(source, token, "case") || spells(source, token, "catch") ||
           spells(source, token, "class") || spells(source, token, "const") || spells(source, token, "continue") ||
           spells(source, token, "debugger") || spells(source, token, "default") || spells(source, token, "delete") ||
           spells(source, token, "do") || spells(source, token, "else") || spells(source, token, "enum") ||
           spells(source, token, "export") || spells(source, token, "extends") || spells(source, token, "false") ||
           spells(source, token, "finally") || spells(source, token, "for") || spells(source, token, "function") ||
           spells(source, token, "if") || spells(source, token, "import") || spells(source, token, "in") ||
           spells(source, token, "instanceof") || spells(source, token, "new") || spells(source, token, "null") ||
           spells(source, token, "return") || spells(source, token, "super") || spells(source, token, "switch") ||
           spells(source, token, "this") || spells(source, token, "throw") || spells(source, token, "true") ||
           spells(source, token, "try") || spells(source, token, "typeof") || spells(source, token, "var") ||
           spells(source, token, "void") || spells(source, token, "while") || spells(source, token, "with");
}

// Read a specifier name. A keyword is one token, but only an export can use it.
fn parse_module_export_name(parser: Parser&, source: const u8[:], importing: bool) -> Token, bool {
    if parser.current.kind != TokenKind.Identifier && parser.current.kind != TokenKind.String {
        recover_syntax(parser, "TS1003: Identifier expected.");
        return Token { kind: TokenKind.Identifier, start: parser.current.start, end: parser.current.start, line_break: false }, true;
    }
    let valid = !importing || parser.current.kind == TokenKind.String || !reserved_binding_name(source, parser.current);
    return advance(parser, source), valid;
}

fn module_export_name_follows(token: const Token&) -> bool {
    return token.kind == TokenKind.Identifier || token.kind == TokenKind.String;
}

fn parse_specifiers(parser: Parser&, source: const u8[:], type_only: bool, importing: bool = false) -> bool {
    var trailing_comma = false;
    while !spells(source, parser.current, "}") && parser.current.kind != TokenKind.End {
        let from = spells(source, parser.current, "from") && scan(source, parser.current.end).kind == TokenKind.String;
        if from || !module_export_name_follows(parser.current) {
            recover_syntax(parser, if from { "TS1005: '}' expected." } else { "TS1003: Identifier expected." });
            if from || starts_statement_token(source, parser.current) { break; }
            advance(parser, source);
            continue;
        }
        trailing_comma = false;
        let start = parser.current.start;
        var specifier_type_only = type_only;
        var local, valid = parse_module_export_name(parser, source, importing);
        var public_name = local;
        var renamed = false;
        if spells(source, local, "type") && local.kind == TokenKind.Identifier {
            // The word can be a modifier, the imported name or its alias:
            // { type as }, { type as as } and { type as as x } all differ.
            if spells(source, parser.current, "as") {
                let first = advance(parser, source);
                if spells(source, parser.current, "as") {
                    let second = advance(parser, source);
                    renamed = true;
                    if module_export_name_follows(parser.current) {
                        specifier_type_only = true;
                        local = first;
                        let name, named = parse_module_export_name(parser, source, importing);
                        public_name = name;
                        valid = named;
                    } else { public_name = second; }
                } else if module_export_name_follows(parser.current) {
                    renamed = true;
                    let name, named = parse_module_export_name(parser, source, importing);
                    public_name = name;
                    valid = named;
                } else {
                    specifier_type_only = true;
                    local = first;
                    public_name = first;
                }
            } else if module_export_name_follows(parser.current) {
                specifier_type_only = true;
                let name, named = parse_module_export_name(parser, source, importing);
                local = name;
                public_name = name;
                valid = named;
            }
        }
        if !renamed && spells(source, parser.current, "as") {
            advance(parser, source);
            let name, named = parse_module_export_name(parser, source, importing);
            public_name = name;
            valid = named;
        }
        if !valid || (importing && public_name.kind == TokenKind.String) {
            parser.recovered.push(ParseIssue { start: public_name.start, message: "TS1003: Identifier expected." });
        }
        if specifier_type_only && scan(source, start).start != local.start {
            if !type_only {
                typescript_only(parser, start, "TS8006: '", if importing { "import...type" } else { "export...type" });
            } else { parser.grammar.push(GrammarIssue { start: start, code: if importing { 2206 } else { 2207 } }); }
        }
        parser.export_specifiers.push(ExportSpecifier {
            start: start, local: local, public_name: public_name, type_only: specifier_type_only,
        });
        if spells(source, parser.current, ",") {
            advance(parser, source);
            trailing_comma = true;
            continue;
        }
        if spells(source, parser.current, "}") || parser.current.kind == TokenKind.End { break; }
        recover_syntax(parser, "TS1005: ',' expected.");
        if parser.current.start == start { advance(parser, source); }
    }
    expect_token(parser, source, "}", "TS1005: '}' expected.");
    return trailing_comma;
}

fn ambient_export_list_follows(token: Token, source: const u8[:]) -> bool {
    return spells(source, token, "{") || (spells(source, token, "type") && scan_spells(source, token.end, "{"));
}

fn parse_ambient_export_list(parser: Parser&, source: const u8[:], keyword: Token, nested: bool = false) -> bool {
    let type_only = spells(source, parser.current, "type");
    if type_only { advance(parser, source); }
    advance(parser, source);
    let start = parser.export_specifiers.len;
    parse_specifiers(parser, source, type_only);
    if !nested && spells(source, parser.current, "from") {
        return parse_ambient_reexport_from(parser, source, keyword, start);
    }
    if !finish_statement(parser, source) { return false; }
    let end = parser.export_specifiers.len;
    parser.type_members.push(TypeSyntax {
        kind: TypeSyntaxKind.AmbientExportList, token: keyword, base_end: start,
        end: parser.type_members.len + 1, argument_end: end,
    });
    return true;
}

fn parse_ambient_reexport_from(parser: Parser&, source: const u8[:], keyword: Token, specs: i64) -> bool {
    advance(parser, source);
    let module = advance(parser, source);
    if module.kind != TokenKind.String || !finish_statement(parser, source) { return false; }
    parser.type_members.push(TypeSyntax {
        kind: TypeSyntaxKind.AmbientNamedReexport, token: keyword, base_end: specs,
        end: parser.type_members.len + 2, argument_end: parser.export_specifiers.len,
    });
    parser.type_members.push(TypeSyntax { kind: TypeSyntaxKind.ImportSpecifier, token: module });
    return true;
}

// Invalid aliases can start a statement. Retain the import structure for
// synchronization, but report the punctuation expected by that statement.
fn recover_import_keyword(parser: Parser&, source: const u8[:], name: Token, next: Token, namespace_alias: bool) {
    let condition = condition_keyword(source, name);
    if !condition && !spells(source, name, "throw") { return; }
    if namespace_alias {
        parser.recovered.push(ParseIssue { start: name.start, message: "", grammar_code: 1359 });
    } else {
        parser.recovered.push(ParseIssue { start: name.start, message: "TS1109: Expression expected." });
    }
    if !condition {
        parser.recovered.push(ParseIssue { start: next.start,
            message: if namespace_alias { "TS1434: Unexpected keyword or identifier." } else { "TS1109: Expression expected." } });
        return;
    }
    parser.recovered.push(ParseIssue { start: next.start, message: "TS1005: '(' expected." });
    let end = if namespace_alias { scan(source, next.end) } else { parser.current };
    if !spells(source, name, "for") {
        parser.recovered.push(ParseIssue { start: end.start, message: "TS1005: ')' expected." });
    } else {
        if namespace_alias { parser.recovered.push(ParseIssue { start: end.start, message: "TS1005: ';' expected." }); }
        let separator = if namespace_alias { scan(source, end.end) } else { end };
        let semicolon = spells(source, separator, ";");
        let tail = if semicolon { scan(source, separator.end) } else { separator };
        let previous = if semicolon { separator.end } else if namespace_alias { end.end } else { parser.previous_end };
        // At EOF the missing expression is anchored before trailing trivia.
        // Missing delimiters are diagnosed at the end of the file itself.
        if tail.kind == TokenKind.End && previous < tail.start {
            parser.recovered.push(ParseIssue { start: previous, message: "TS1109: Expression expected." });
            parser.recovered.push(ParseIssue { start: tail.start, message: "TS1005: ')' expected." });
            if !namespace_alias || !semicolon {
                parser.recovered.push(ParseIssue { start: tail.start, message: "TS1005: ';' expected." });
            }
        } else {
            parser.recovered.push(ParseIssue { start: tail.start,
                message: if semicolon { "TS1109: Expression expected." } else { "TS1005: ';' expected." } });
        }
    }
}

// True when the word after import is the defer modifier and not a binding.
fn defers_import(source: const u8[:], word: Token) -> bool {
    if !spells(source, word, "defer") { return false; }
    let next = scan(source, word.end);
    if spells(source, next, "from") { return scan(source, next.end).kind != TokenKind.String; }
    return !spells(source, next, ",") && !spells(source, next, "=");
}

// The first token of the clause has been consumed, or is empty when the
// clause lacks its default binding.
fn parse_import_clause(parser: Parser&, source: const u8[:], first: Token, type_only: bool,
                       clause_start: i64 = 0, deferred: bool = false) -> Token, bool, bool {
    var binding = first;
    var has_named = spells(source, binding, "{");
    var named = true;
    var default_import = false;
    if !has_named && !spells(source, binding, "*") {
        if binding.kind != TokenKind.Identifier { return binding, false, false; }
        default_import = true;
        parser.export_specifiers.push(ExportSpecifier {
            start: binding.start, local: binding, public_name: binding,
            type_only: type_only, default_import: true,
        });
        named = spells(source, parser.current, ",");
        if named {
            advance(parser, source);
            binding = parser.current;
            has_named = spells(source, binding, "{");
            if has_named || spells(source, binding, "*") { advance(parser, source); }
            else {
                recover_syntax(parser, "TS1005: '{' expected.");
                named = false;
            }
        }
    }
    if deferred && (default_import || has_named) {
        parser.grammar.push(GrammarIssue { start: clause_start, code: if default_import { 18058 } else { 18059 } });
    } else if deferred { parser.grammar.push(GrammarIssue { start: clause_start, code: 18060 }); }
    else if type_only && default_import && named && !parser.jsdoc_comment {
        parser.grammar.push(GrammarIssue { start: clause_start, code: 1363 });
    }
    if named && spells(source, binding, "*") {
        expect_token(parser, source, "as", "TS1005: 'as' expected.");
        if parser.current.kind == TokenKind.Identifier {
            let local = advance(parser, source);
            recover_import_keyword(parser, source, local, parser.current, true);
            parser.export_specifiers.push(ExportSpecifier {
                start: binding.start, local: binding, public_name: local,
                type_only: type_only, namespace_specifier: true,
            });
        } else { recover_syntax(parser, "TS1003: Identifier expected."); }
    }
    let comma = named && has_named && parse_specifiers(parser, source, type_only, true);
    expect_token(parser, source, "from", "TS1005: 'from' expected.");
    let module, valid = parse_module_specifier(parser, source);
    return module, valid, comma;
}

// TypeScript accepts any expression here and rejects it while checking.
fn parse_module_specifier(parser: Parser&, source: const u8[:]) -> Token, bool {
    if parser.current.kind == TokenKind.String { return advance(parser, source), true; }
    let start = parser.current;
    if parse_required_expression(parser, source) < 0 { return start, false; }
    parser.grammar.push(GrammarIssue { start: start.start, code: 1141 });
    return start, true;
}

fn parse_ambient_module_import(parser: Parser&, source: const u8[:], keyword: Token, type_only: bool) -> bool {
    let start = parser.export_specifiers.len;
    let first = advance(parser, source);
    var module = first;
    if first.kind != TokenKind.String {
        let specifier, valid, _ = parse_import_clause(parser, source, first, type_only, first.start);
        if !valid || specifier.kind != TokenKind.String { return false; }
        module = specifier;
    }
    if (spells(source, parser.current, "with") || spells(source, parser.current, "assert")) &&
       !parse_import_attributes(parser, source) { return false; }
    if !finish_statement(parser, source) { return false; }
    let at = parser.type_members.len;
    parser.type_members.push(TypeSyntax {
        kind: TypeSyntaxKind.AmbientModuleImport, token: keyword, base_end: start, end: at + 2,
        argument_end: parser.export_specifiers.len,
    });
    parser.type_members.push(TypeSyntax { kind: TypeSyntaxKind.ImportSpecifier, token: module });
    return true;
}

fn parse_ambient_import(parser: Parser&, source: const u8[:], exported: bool, nested: bool = false,
                       statement: i64 = -1) -> bool {
    let keyword = advance(parser, source);
    let first = parser.current;
    let next = scan(source, first.end);
    let type_only = spells(source, first, "type") && !spells(source, next, "=") &&
                    !spells(source, next, "from") && !spells(source, next, ",");
    if type_only { advance(parser, source); }
    let local = parser.current;
    if local.kind == TokenKind.Identifier && scan_spells(source, local.end, "=") {
        advance(parser, source);
        return parse_ambient_import_equals(parser, source, local, type_only, exported,
                                           if statement >= 0 { statement } else { keyword.start });
    }
    return !exported && !nested && parse_ambient_module_import(parser, source, keyword, type_only);
}

fn parse_ambient_export_assignment(parser: Parser&, source: const u8[:], keyword: Token) -> bool {
    let equals = advance(parser, source);
    if !ambient_entity_follows(source, parser.current) { return parse_ambient_export_expression(parser, source); }
    return parse_ambient_qualified_reference(parser, source, TypeSyntax {
        kind: TypeSyntaxKind.AmbientExportAssignment, token: equals, argument_end: keyword.start,
    });
}

fn parse_ambient_star_export(parser: Parser&, source: const u8[:], keyword: Token) -> bool {
    let type_only = spells(source, parser.current, "type");
    if type_only { advance(parser, source); }
    let star = advance(parser, source);
    if spells(source, parser.current, "as") {
        advance(parser, source);
        let name = advance(parser, source);
        if name.kind != TokenKind.Identifier && name.kind != TokenKind.String { return false; }
        let start = parser.export_specifiers.len;
        parser.export_specifiers.push(ExportSpecifier {
            start: star.start, local: star, public_name: name, type_only: type_only, namespace_specifier: true,
        });
        if !spells(source, parser.current, "from") { return false; }
        return parse_ambient_reexport_from(parser, source, keyword, start);
    }
    if !spells(source, parser.current, "from") { return false; }
    advance(parser, source);
    let module = advance(parser, source);
    if module.kind != TokenKind.String || !finish_statement(parser, source) { return false; }
    parser.type_members.push(TypeSyntax {
        kind: TypeSyntaxKind.AmbientStarExport, token: keyword,
        end: parser.type_members.len + 2, arguments: if type_only { 1 } else { 0 },
    });
    parser.type_members.push(TypeSyntax { kind: TypeSyntaxKind.ImportSpecifier, token: module });
    return true;
}

recursive fn collect_binding_declarations(parser: Parser&, root: Declaration, index: i64) {
    if index < 0 { return; }
    let expression = parser.expressions[index];
    if expression.kind == ExpressionKind.Leaf {
        var binding = root;
        binding.name = expression.token;
        binding.binding_leaf = true;
        binding.local_start = binding.local_end;
        parser.binding_declarations.push(binding);
    } else if expression.kind == ExpressionKind.BindingDefault {
        collect_binding_declarations(parser, root, expression.left);
    } else {
        var next = expression.left;
        while next >= 0 {
            let member = parser.expressions[next];
            collect_binding_declarations(parser, root, member.left);
            next = member.right;
        }
    }
}

// A non-identifier Unicode character can span multiple scanner bytes.
fn recover_invalid_character(parser: Parser&, source: const u8[:],
                             expected: const u8[:] = "TS1128: Declaration or statement expected.") -> bool {
    let token = parser.current;
    if token.kind != TokenKind.Invalid || token.end != token.start + 1 ||
       source[token.start] == 34 || source[token.start] == 39 || source[token.start] == '/' { return false; }
    // A replacement character encountered as a token ends scanning. It is
    // ordinary text inside a literal or comment. The file diagnostic belongs
    // at offset zero, before any earlier errors encountered by the scanner.
    if source[token.start] == 0xef && byte_at(source, token.end) == 0xbf && byte_at(source, token.end + 1) == 0xbd {
        if parser.recovered.len == 0 || parser.recovered[parser.recovered.len - 1].start != 0 {
            parser.recovered.push(ParseIssue { start: 0, message: "TS1490: File appears to be binary." });
            insert_last_parse_issue(parser, 0);
        }
        if token.start > 0 { recover_syntax(parser, expected); }
        parser.current = scan(source, source.len);
        return true;
    }
    recover_syntax(parser, "TS1127: Invalid character.");
    if source[token.start] >= 0xc2 {
        while parser.current.end < source.len && (source[parser.current.end] & 0xc0) == 0x80 &&
              parser.current.end - token.start < 4 { parser.current.end += 1; }
    }
    advance(parser, source);
    return true;
}

fn parse_enum(parser: Parser&, source: const u8[:], declaration: Declaration&) -> bool {
    if declaration.name.kind != TokenKind.Identifier || !spells(source, parser.current, "{") { return false; }
    check_type_declaration_name(parser, source, declaration.name, 2431);
    advance(parser, source);
    declaration.enum_declaration = true;
    var tail = -1;
    while !spells(source, parser.current, "}") {
        if recover_invalid_character(parser, source) { continue; }
        if parser.current.kind == TokenKind.End {
            syntax_error(parser, parser.current.start, "TS1005: '}' expected.");
            return false;
        }
        if spells(source, parser.current, "@") {
            recover_syntax(parser, "TS1132: Enum member expected.");
            return true;
        }
        if spells(source, parser.current, ",") {
            recover_syntax(parser, "TS1132: Enum member expected.");
            advance(parser, source);
            continue;
        }
        var name = advance(parser, source);
        var key = -1;
        if spells(source, name, "[") {
            key = parse_expression(parser, source, 1);
            if key < 0 || !spells(source, parser.current, "]") { return false; }
            let close = advance(parser, source);
            let kind = parser.expressions[key].kind;
            let literal = parser.expressions[key].token;
            if (kind == ExpressionKind.Leaf && (literal.kind == TokenKind.String || literal.kind == TokenKind.Number)) ||
               (kind == ExpressionKind.Template && parser.expressions[key].right < 0) {
                // Keep the bracketed span for diagnostics and the literal
                // token for member lookup and enum constant evaluation.
                name.end = close.end;
                key = add_expression(parser, Expression { kind: ExpressionKind.Group, token: name, left: key });
            } else {
                parser.grammar.push(GrammarIssue { start: name.start, code: 1164 });
            }
            name = literal;
        }
        if name.kind != TokenKind.Identifier && name.kind != TokenKind.String &&
           name.kind != TokenKind.Number && name.kind != TokenKind.BigInt {
            return false;
        }
        var initializer = -1;
        if spells(source, parser.current, "=") {
            advance(parser, source);
            initializer = parse_member_initializer(parser, source, true);
            if initializer < 0 { return false; }
        }
        let index = add_expression(parser, Expression { kind: ExpressionKind.EnumMember, token: name, left: initializer, alternate: key });
        if tail < 0 { declaration.member_start = index; }
        else { parser.expressions[tail].right = index; }
        tail = index;
        if !spells(source, parser.current, ",") {
            if spells(source, parser.current, "}") { break; }
            if parser.current.kind == TokenKind.End { return false; }
            recover_syntax(parser, "TS1357: An enum member name must be followed by a ',', '=', or '}'.");
            // A literal or computed name begins the next member. Consume
            // stray punctuation so that recovery makes forward progress.
            if parser.current.kind == TokenKind.Punctuation && !spells(source, parser.current, "[") {
                advance(parser, source);
            }
            continue;
        }
        advance(parser, source);
    }
    if !spells(source, parser.current, "}") { return false; }
    advance(parser, source);
    return true;
}

fn ambient_enum_follows(source: const u8[:], token: Token) -> bool {
    return spells(source, token, "enum") || (spells(source, token, "const") && scan_spells(source, token.end, "enum"));
}

fn parse_ambient_enum(parser: Parser&, source: const u8[:]) -> bool {
    if spells(source, parser.current, "const") { advance(parser, source); }
    let keyword = advance(parser, source);
    let name = advance(parser, source);
    var declaration = Declaration {
        keyword: keyword, name: name, type_start: 0, type_end: 0, alias: false,
        exported: false, export_list: false, module_import: false,
        starts_statement: true, ends_statement: true, initializer: -1,
        ambient: true,
    };
    if !parse_enum(parser, source, declaration) { return false; }
    let start = parser.type_members.len;
    parser.type_members.push(TypeSyntax { kind: TypeSyntaxKind.AmbientEnum, token: name, base_end: start + 1 });
    var member = declaration.member_start;
    while member >= 0 {
        let item .= parser.expressions[member];
        let types = if item.left < 0 { TYPE_NUMBER } else {
            let value .= parser.expressions[item.left];
            if value.kind == ExpressionKind.Leaf { literal_type(source, value.token) } else { TYPE_UNKNOWN }
        };
        parser.type_members.push(TypeSyntax { kind: TypeSyntaxKind.AmbientEnumMember, token: item.token,
                                              end: parser.type_members.len + 1,
                                              arguments: (types & (TYPE_STRING | TYPE_NUMBER)) as i64 });
        member = item.right;
    }
    parser.type_members[start].end = parser.type_members.len;
    return true;
}

fn async_declaration_keyword(source: const u8[:], token: Token) -> bool {
    return !token.line_break && (spells(source, token, "function") || spells(source, token, "interface") ||
           spells(source, token, "class") || (spells(source, token, "type") && scan(source, token.end).kind == TokenKind.Identifier));
}

fn invalid_accessor_declaration_follows(source: const u8[:], offset: i64) -> bool {
    let next = scan(source, offset);
    if next.line_break { return false; }
    if spells(source, next, "import") {
        let target = scan(source, next.end);
        return target.kind == TokenKind.String || target.kind == TokenKind.Identifier ||
               spells(source, target, "{") || spells(source, target, "*");
    }
    if spells(source, next, "type") {
        let name = scan(source, next.end);
        return !name.line_break && name.kind == TokenKind.Identifier;
    }
    return spells(source, next, "class") || spells(source, next, "interface") ||
           spells(source, next, "namespace") || spells(source, next, "enum") ||
           spells(source, next, "var") || spells(source, next, "function") ||
           spells(source, next, "export");
}

fn check_typescript_declaration(parser: Parser&, source: const u8[:], declaration: const Declaration&, name: Token) {
    let keyword = declaration.keyword;
    if spells(source, keyword, "interface") {
        typescript_only_declaration(parser, name, "interface");
    } else if spells(source, keyword, "enum") {
        typescript_only_declaration(parser, name, "enum");
    } else if declaration.export_list {
        if spells(source, keyword, "type") {
            typescript_only(parser, declaration.statement_start, "TS8006: '", "export type");
        }
    } else if declaration.alias {
        typescript_only_declaration(parser, name, "type");
    } else if declaration.exported && spells(source, keyword, "=") {
        typescript_only(parser, declaration.statement_start, "TS8003: 'export =' can only be used in TypeScript files.");
    } else if spells(source, keyword, "class") || spells(source, keyword, "function") || spells(source, keyword, "var") ||
              spells(source, keyword, "let") || spells(source, keyword, "const") || spells(source, keyword, "default") {
        typescript_only_modifiers(parser, source, declaration.statement_start, keyword.start);
        if spells(source, keyword, "default") && spells(source, name, "abstract") && spells(source, parser.current, "class") {
            typescript_only(parser, name.start, "TS8009: The '", "abstract");
        }
    }
}

fn parse_declaration(parser: Parser&, source: const u8[:], leading: i64) -> Declaration, bool {
    let statement_start = if leading >= 0 { parser.expressions[leading].token.start } else { parser.current.start };
    let starts_statement = !parser.continuing_list;
    var decorators = leading;
    var missing_alias = false;
    if starts_statement && leading == -1 && !parser.declaration_file && spells(source, parser.current, "export") {
        let next = scan(source, parser.current.end);
        var split_modifier = false;
        var generic_alias = false;
        if spells(source, next, "type") || spells(source, next, "declare") {
            let after = scan(source, next.end);
            // A type-only export list or star can start on the next line.
            split_modifier = after.line_break && (after.kind == TokenKind.Identifier || spells(source, after, "="));
            if split_modifier {
                let name = if spells(source, next, "declare") && spells(source, after, "type") { scan(source, after.end) } else { after };
                generic_alias = name.kind == TokenKind.Identifier && scan_spells(source, name.end, "<");
            }
        }
        if split_modifier || (statement_keyword(source, next) && !spells(source, next, "default") && !spells(source, next, "export") &&
           !spells(source, next, "const") && !spells(source, next, "var")) {
            // Keep a generic alias together during recovery so that its
            // angle brackets are not parsed as comparison operators.
            recover_syntax(parser, "TS1128: Declaration or statement expected.");
            if !generic_alias { advance(parser, source); }
        }
    }
    let first = parser.current;
    let abstract_declaration = if spells(source, first, "abstract") {
        let next = scan(source, first.end);
        spells(source, next, "interface") ||
        (spells(source, next, "class") && (decorators >= 0 || !next.line_break))
    } else { false };
    let quoted_module = if spells(source, first, "module") {
        let next = scan(source, first.end);
        (next.kind == TokenKind.String || spells(source, next, "`")) && !next.line_break
    } else { false };
    var type_alias = false;
    if spells(source, first, "type") {
        let name = scan(source, first.end);
        type_alias = name.kind == TokenKind.Identifier && !name.line_break;
    }
    let interface_declaration = if spells(source, first, "interface") {
        let next = scan(source, first.end);
        !next.line_break && (next.kind == TokenKind.Identifier || spells(source, next, "{"))
    } else { false };
    var starts_async = false;
    if spells(source, first, "async") {
        let next = scan(source, first.end);
        starts_async = async_declaration_keyword(source, next);
    }
    var import_declaration = false;
    if starts_statement && spells(source, first, "import") {
        let next = scan(source, first.end);
        import_declaration = !spells(source, next, "(") && !spells(source, next, ".") && !spells(source, next, "<");
    }
    var declare_modifier = false;
    if starts_statement && spells(source, first, "declare") {
        let next = scan(source, first.end);
        declare_modifier = !next.line_break && next.kind == TokenKind.Identifier &&
                           !spells(source, next, "instanceof") && !spells(source, next, "in") &&
                           !spells(source, next, "as") && !spells(source, next, "satisfies");
    }
    let decorated_using = decorators >= 0 && spells(source, first, "using");
    let decorated_pattern = decorated_using && scan_spells(source, first.end, "[");
    if starts_statement && decorators != -2 &&
       !spells(source, first, "export") && !spells(source, first, "default") && !import_declaration &&
       !declare_modifier && !spells(source, first, "function") && !starts_async &&
       !type_alias && !interface_declaration && !spells(source, first, "class") && !abstract_declaration && !quoted_module &&
       !spells(source, first, "const") && !spells(source, first, "enum") &&
       (!spells(source, first, "let") || !let_declaration_follows(source, first)) &&
       (!spells(source, first, "var") || scan_spells(source, first.end, "(")) &&
       !decorated_pattern && resource_declaration_kind(source, first) == ResourceKind.None {
        if decorated_using {
            advance(parser, source);
            if !parser.current.line_break && parser.current.kind != TokenKind.End && !spells(source, parser.current, ";") {
                recover_syntax(parser, "TS1134: Variable declaration expected.");
            }
        } else if decorators >= 0 {
            parser.recovered.push(ParseIssue { start: parser.previous_end, message: "TS1146: Declaration expected." });
        }
        let local_start = parser.locals.len;
        let body = if (parser.current.kind == TokenKind.End && decorators >= 0) || (decorated_using && parser.current.line_break) {
            add_statement(parser, Statement { kind: StatementKind.Empty, token: first })
        } else { parse_function_body(parser, source, false, false, true) };
        var statement = Declaration {
            keyword: first, name: first, type_start: 0, type_end: 0, alias: false,
            exported: false, export_list: false, module_import: false,
            statement_start: statement_start, starts_statement: true, ends_statement: true,
            initializer: -1, executable_statement: true, ambient: parser.ambient_namespace, body: body,
            local_start: local_start, local_end: parser.locals.len,
        };
        if decorated_using { statement.decorators = decorators; }
        return statement, body >= 0;
    }
    if starts_statement {
        parser.list_exported = spells(source, parser.current, "export");
        if parser.list_exported && parser.current.escaped {
            recover_syntax(parser, "TS1260: Keywords cannot contain escape characters.");
        }
        if parser.list_exported { advance(parser, source); }
        else if spells(source, first, "default") {
            if decorators >= 0 { parser.grammar.push(GrammarIssue { start: first.start, code: 1029 }); }
            else {
                recover_syntax(parser, "TS1005: 'export' expected.");
                let next = scan(source, first.end);
                if spells(source, next, "function") && scan_spells(source, next.end, "(") {
                    parser.recovered.push(ParseIssue { start: scan(source, next.end).start, message: "TS1003: Identifier expected." });
                }
            }
            parser.list_exported = true;
        }
        if decorators != -2 && spells(source, parser.current, "@") {
            decorators = parse_decorators(parser, source, decorators);
        }
        let modifier = parser.current;
        let explicit_declare = spells(source, modifier, "declare");
        if explicit_declare { advance(parser, source); }
        if (explicit_declare || parser.list_exported) && spells(source, parser.current, "export") {
            let misplaced = advance(parser, source);
            if spells(source, parser.current, "=") {
                parser.grammar.push(GrammarIssue { start: first.start, code: 1120 });
            } else if ambient_export_list_follows(parser.current, source) || spells(source, parser.current, "*") {
                parser.grammar.push(GrammarIssue { start: first.start, code: 1193 });
            } else if !parser.list_exported {
                parser.grammar.push(GrammarIssue { start: misplaced.start, first_name: modifier.start, code: 1029 });
            } else {
                parser.grammar.push(GrammarIssue { start: misplaced.start, code: 1030 });
            }
            parser.list_exported = true;
            if spells(source, parser.current, "export") { advance(parser, source); }
        } else if explicit_declare && (parser.ambient_namespace || parser.global_augmentation) {
            parser.grammar.push(GrammarIssue { start: modifier.start, code: 1038 });
        } else if explicit_declare && spells(source, parser.current, "import") {
            parser.grammar.push(GrammarIssue { start: modifier.start, code: 1079 });
        } else if explicit_declare && spells(source, parser.current, "default") {
            if parser.list_exported {
                parser.recovered.push(ParseIssue { start: first.start, message: "TS1128: Declaration or statement expected." });
            }
            recover_syntax(parser, "TS1005: 'export' expected.");
            parser.list_exported = true;
        } else if explicit_declare && spells(source, parser.current, "async") {
            parser.grammar.push(GrammarIssue { start: parser.current.start, first_name: parser.current.start, code: 1040 });
        }
        parser.list_ambient = explicit_declare || parser.declaration_file || parser.global_augmentation || parser.ambient_namespace;
        parser.list_resource = if decorated_pattern { ResourceKind.Sync } else { resource_declaration_kind(source, parser.current) };
        if parser.list_resource == ResourceKind.Async { advance(parser, source); }
        if parser.list_exported && !explicit_declare {
            let modifier = parser.current;
            if !modifier.line_break && (spells(source, modifier, "public") || spells(source, modifier, "private") ||
               spells(source, modifier, "protected") || spells(source, modifier, "static")) {
                let import_token = scan(source, modifier.end);
                if !import_token.line_break && spells(source, import_token, "import") {
                    let alias = scan(source, import_token.end);
                    if alias.kind == TokenKind.Identifier && !alias.line_break && scan_spells(source, alias.end, "=") {
                        // Keep checking the import-equals alias after reporting the invalid modifier.
                        parser.grammar.push(GrammarIssue { start: modifier.start, code: 1044 });
                        advance(parser, source);
                    }
                }
            }
        }
        if parser.current.escaped { recover_syntax(parser, "TS1260: Keywords cannot contain escape characters."); }
        parser.list_keyword = advance(parser, source);
        // An explicit declare modifier commits the parser to the type alias.
        // Recover at its name while keeping the rest of the declaration.
        if explicit_declare && !parser.list_keyword.line_break && spells(source, parser.list_keyword, "type") && parser.current.line_break {
            recover_syntax(parser, "TS1142: Line break not permitted here.");
            missing_alias = spells(source, parser.current, "=");
        }
    }
    if parser.list_resource != ResourceKind.None && parser.current.kind == TokenKind.Identifier {
        parser.has_resource_syntax = true;
    }
    var keyword = parser.list_keyword;
    if spells(source, keyword, "abstract") && spells(source, parser.current, "interface") {
        parser.grammar.push(GrammarIssue { start: keyword.start, code: 1242 });
        keyword = advance(parser, source);
    }
    let const_enum = spells(source, keyword, "const") && spells(source, parser.current, "enum");
    if const_enum { keyword = advance(parser, source); }
    let abstract_start = if spells(source, keyword, "abstract") && spells(source, parser.current, "class") {
        let offset = keyword.start;
        keyword = advance(parser, source);
        offset
    } else { -1 };
    var async_function = false;
    if spells(source, keyword, "async") && async_declaration_keyword(source, parser.current) {
        async_function = spells(source, parser.current, "function");
        if !async_function { parser.grammar.push(GrammarIssue { start: keyword.start, code: 1042 }); }
        keyword = advance(parser, source);
    }
    let generator = spells(source, keyword, "function") && spells(source, parser.current, "*");
    let generator_star = if generator { advance(parser, source).start } else { -1 };
    if generator && parser.list_ambient { parser.grammar.push(GrammarIssue { start: generator_star, code: 1221 }); }
    if parser.list_exported && spells(source, keyword, "default") && decorators != -2 &&
       spells(source, parser.current, "@") {
        decorators = parse_decorators(parser, source, decorators);
    }
    let unnamed_class = spells(source, keyword, "class") && (spells(source, parser.current, "{") ||
                        spells(source, parser.current, "<") || heritage_clause(source, parser.current));
    if spells(source, keyword, "function") && spells(source, parser.current, "function") {
        parser.recovered.push(ParseIssue { start: parser.current.start, message: "", grammar_code: 1359 });
        keyword = advance(parser, source);
    }
    let unnamed_function = spells(source, keyword, "function") && (spells(source, parser.current, "(") ||
                           spells(source, parser.current, "<") || parser.current.kind == TokenKind.End);
    if unnamed_function {
        let start = if parser.current.kind == TokenKind.End { parser.previous_end } else { parser.current.start };
        parser.recovered.push(ParseIssue { start: start, message: "TS1003: Identifier expected." });
    }
    var name = if unnamed_class || unnamed_function || missing_alias { keyword } else { advance(parser, source) };
    if spells(source, keyword, "module") && spells(source, name, "`") {
        parser.recovered.push(ParseIssue { start: name.start,
            message: "TS1443: Module declaration names may only use ' or \" quoted strings." });
        var chunk = parse_template(parser, source, name);
        if chunk >= 0 {
            while parser.expressions[chunk].right >= 0 { chunk = parser.expressions[chunk].right; }
            name.kind = TokenKind.String;
            name.end = parser.expressions[chunk].token.end;
        }
    }
    var declaration = Declaration {
        keyword: keyword, name: name, type_start: parser.type_members.len,
        type_end: parser.type_members.len, alias: spells(source, keyword, "type"),
        exported: parser.list_exported, resource: parser.list_resource,
        export_list: parser.list_exported && (spells(source, keyword, "{") ||
                     spells(source, keyword, "*") || (spells(source, keyword, "type") &&
                     (spells(source, name, "{") || spells(source, name, "*")))),
        module_import: spells(source, keyword, "import"),
        starts_statement: starts_statement, ends_statement: true, initializer: -1,
        decorators: decorators,
    };
    if decorators == -2 { return declaration, false; }
    if spells(source, keyword, "function") && spells(source, name, "=>") {
        syntax_error(parser, name.start, "TS1003: Identifier expected.");
        return declaration, false;
    }
    if declaration.module_import && name.kind == TokenKind.Number {
        syntax_error(parser, keyword.start, "TS1128: Declaration or statement expected.");
        return declaration, false;
    }
    if unnamed_class {
        declaration.anonymous = true;
        parser.grammar.push(GrammarIssue { start: first.start, code: 1211 });
    }
    if spells(source, keyword, "interface") && spells(source, name, "{") {
        if parser.list_exported {
            parser.recovered.push(ParseIssue { start: first.start, message: "TS1128: Declaration or statement expected." });
        }
        parser.recovered.push(ParseIssue { start: name.start, message: "TS1438: Interface must be given a name." });
        let valid = parse_property_types(parser, source, true);
        return declaration, valid;
    }
    if name.kind == TokenKind.Invalid && name.end == name.start + 1 && source[name.start] == 92 {
        syntax_error(parser, name.start, "TS1127: Invalid character.");
        return declaration, false;
    }
    if starts_statement && (name.kind == TokenKind.End || spells(source, name, ";")) &&
       (spells(source, keyword, "var") || spells(source, keyword, "const")) {
        syntax_error(parser, keyword.end, "TS1123: Variable declaration list cannot be empty.");
        return declaration, false;
    }
    declaration.statement_start = statement_start;
    if parser.javascript && starts_statement { check_typescript_declaration(parser, source, declaration, name); }
    declaration.const_enum = const_enum;
    declaration.abstract_start = abstract_start;
    declaration.ambient = parser.list_ambient;
    declaration.async_function = async_function;
    declaration.generator = generator;
    if declaration.export_list {
        declaration.star_export = spells(source, keyword, "*") ||
                                  (spells(source, keyword, "type") && spells(source, name, "*"));
        declaration.export_start = parser.export_specifiers.len;
        if declaration.star_export {
            let star = if spells(source, keyword, "*") { keyword } else { name };
            if spells(source, keyword, "*") { parser.current = name; }
            if spells(source, parser.current, "as") {
                advance(parser, source);
                let public_name = advance(parser, source);
                if public_name.kind != TokenKind.Identifier && public_name.kind != TokenKind.String {
                    missing_identifier(parser, public_name, public_name.start);
                    return declaration, false;
                }
                declaration.star_export = false;
                parser.export_specifiers.push(ExportSpecifier {
                    start: star.start, local: star, public_name: public_name,
                    type_only: spells(source, keyword, "type"), namespace_specifier: true,
                });
            }
            if !spells(source, parser.current, "from") {
                recover_syntax(parser, "TS1005: 'from' expected.");
                if parser.current.kind == TokenKind.String { advance(parser, source); }
            }
        } else {
            if spells(source, keyword, "{") {
                // The declaration header consumed the first token after the brace.
                parser.current = name;
            }
            declaration.export_trailing_comma = parse_specifiers(parser, source, spells(source, keyword, "type"));
            if parser.current.kind == TokenKind.String && !parser.current.line_break {
                recover_syntax(parser, "TS1005: 'from' expected.");
                advance(parser, source);
            }
        }
        declaration.export_end = parser.export_specifiers.len;
        if spells(source, parser.current, "from") {
            advance(parser, source);
            declaration.reexport = true;
            declaration.type_only_reference = spells(source, keyword, "type");
            let module, valid = parse_module_specifier(parser, source);
            if !valid { return declaration, false; }
            declaration.name = module;
            if module.kind != TokenKind.String {
                declaration.invalid_module_name = true;
                declaration.reexport = false;
                declaration.star_export = false;
                declaration.export_end = declaration.export_start;
            }
        }
    } else if spells(source, keyword, "module") && name.kind == TokenKind.String {
        if declaration.exported { parser.grammar.push(GrammarIssue { start: statement_start, code: 2668 }); }
        if !declaration.ambient {
            parser.grammar.push(GrammarIssue { start: name.start, code: 1035 });
        }
        if parser.namespace_body || parser.global_augmentation { parser.grammar.push(GrammarIssue { start: name.start, code: 2435 }); }
        declaration.ambient_module = true;
        if spells(source, parser.current, "{") {
            declaration.ambient_module_body = true;
            advance(parser, source);
            let binding_start = parser.locals.len;
            declaration.export_start = parser.export_specifiers.len;
            var default_name = name;
            while !spells(source, parser.current, "}") {
                if spells(source, parser.current, "declare") {
                    let modifier = advance(parser, source);
                    parser.grammar.push(GrammarIssue { start: modifier.start, code: 1038 });
                }
                if spells(source, parser.current, ";") {
                    advance(parser, source);
                    continue;
                }
                if spells(source, parser.current, "import") {
                    if !parse_ambient_import(parser, source, false) { return declaration, false; }
                    continue;
                }
                let exported = spells(source, parser.current, "export");
                let export_start = if exported { parser.current.start } else { -1 };
                if exported {
                    let keyword = advance(parser, source);
                    let declared = spells(source, parser.current, "declare");
                    let item = if declared { scan(source, parser.current.end) } else { parser.current };
                    if (spells(source, item, "global") && scan_spells(source, item.end, "{")) ||
                       (spells(source, item, "module") && scan(source, item.end).kind == TokenKind.String) {
                        parser.grammar.push(GrammarIssue { start: keyword.start, code: 2668 });
                    }
                    if declared {
                        let modifier = advance(parser, source);
                        parser.grammar.push(GrammarIssue { start: modifier.start, code: 1038 });
                    }
                    if spells(source, parser.current, "as") && scan_spells(source, parser.current.end, "namespace") {
                        parser.grammar.push(GrammarIssue { start: keyword.start, code: 1316 });
                        advance(parser, source);
                        advance(parser, source);
                        if advance(parser, source).kind != TokenKind.Identifier || !finish_statement(parser, source) {
                            return declaration, false;
                        }
                        continue;
                    }
                    if spells(source, parser.current, "import") {
                        if !parse_ambient_import(parser, source, true, false, keyword.start) { return declaration, false; }
                        continue;
                    }
                    if spells(source, parser.current, "*") ||
                       (spells(source, parser.current, "type") && scan_spells(source, parser.current.end, "*")) {
                        if !parse_ambient_star_export(parser, source, keyword) { return declaration, false; }
                        continue;
                    }
                    if ambient_export_list_follows(parser.current, source) {
                        if !parse_ambient_export_list(parser, source, keyword) { return declaration, false; }
                        continue;
                    }
                    if spells(source, parser.current, "=") {
                        if !parse_ambient_export_assignment(parser, source, keyword) { return declaration, false; }
                        continue;
                    }
                    if spells(source, parser.current, "default") {
                        if declaration.ambient_default { return declaration, false; }
                        let default_keyword = advance(parser, source);
                        if spells(source, parser.current, "function") || spells(source, parser.current, "interface") ||
                           spells(source, parser.current, "class") ||
                           (spells(source, parser.current, "abstract") && scan_spells(source, parser.current.end, "class")) {
                            let member = parser.type_members.len;
                            let parsed = if spells(source, parser.current, "function") {
                                parse_ambient_function(parser, source, default_keyword.start)
                            } else if spells(source, parser.current, "interface") { parse_ambient_type(parser, source) }
                            else { parse_ambient_class(parser, source, default_keyword.start) };
                            if !parsed { return declaration, false; }
                            let start = parser.export_specifiers.len;
                            parser.export_specifiers.push(ExportSpecifier {
                                start: default_keyword.start, local: parser.type_members[member].token,
                                public_name: default_keyword, type_only: false,
                            });
                            parser.type_members.push(TypeSyntax {
                                kind: TypeSyntaxKind.AmbientExportList, token: keyword, base_end: start,
                                end: parser.type_members.len + 1, argument_end: start + 1,
                            });
                            continue;
                        }
                        let entity = ambient_entity_follows(source, parser.current);
                        if !entity || scan_spells(source, parser.current.end, ".") {
                            if !entity {
                                if !parse_ambient_export_expression(parser, source) { return declaration, false; }
                                let index = parser.type_members.len;
                                parser.type_members.push(TypeSyntax {
                                    kind: TypeSyntaxKind.AmbientVariable, token: default_keyword, base_end: index + 1, end: index + 2,
                                });
                                parser.type_members.push(TypeSyntax {
                                    kind: TypeSyntaxKind.ImplicitAny, token: default_keyword, base_end: index + 2, end: index + 2,
                                });
                            } else if !parse_ambient_qualified_reference(parser, source, TypeSyntax {
                                kind: TypeSyntaxKind.AmbientQualifiedImport, token: default_keyword, argument_end: keyword.start,
                            }) { return declaration, false; }
                            let start = parser.export_specifiers.len;
                            parser.export_specifiers.push(ExportSpecifier {
                                start: default_keyword.start, local: default_keyword, public_name: default_keyword, type_only: false,
                            });
                            parser.type_members.push(TypeSyntax {
                                kind: TypeSyntaxKind.AmbientExportList, token: keyword, base_end: start,
                                end: parser.type_members.len + 1, argument_end: start + 1,
                            });
                            continue;
                        }
                        default_name = advance(parser, source);
                        if default_name.kind != TokenKind.Identifier ||
                           !finish_statement(parser, source) { return declaration, false; }
                        let start = parser.export_specifiers.len;
                        parser.export_specifiers.push(ExportSpecifier {
                            start: default_keyword.start, local: default_name,
                            public_name: default_keyword, type_only: false,
                        });
                        parser.type_members.push(TypeSyntax {
                            kind: TypeSyntaxKind.AmbientExportList, token: keyword, base_end: start,
                            end: parser.type_members.len + 1, argument_end: start + 1,
                        });
                        declaration.ambient_default = true;
                        continue;
                    }
                }
                let member = parser.type_members.len;
                if ambient_enum_follows(source, parser.current) {
                    if !parse_ambient_enum(parser, source) { return declaration, false; }
                    parser.type_members[member].ambient_exported = exported;
                    continue;
                }
                if spells(source, parser.current, "const") || spells(source, parser.current, "let") ||
                   spells(source, parser.current, "var") || resource_declaration_kind(source, parser.current) != ResourceKind.None {
                    if !parse_ambient_variable(parser, source, true, export_start) { return declaration, false; }
                    continue;
                }
                if spells(source, parser.current, "global") && scan_spells(source, parser.current.end, "{") {
                    if !parse_ambient_module_namespace(parser, source, true) { return declaration, false; }
                    continue;
                }
                if spells(source, parser.current, "namespace") || spells(source, parser.current, "module") {
                    let keyword = advance(parser, source);
                    if !parse_ambient_module_namespace(parser, source, false, spells(source, keyword, "module")) {
                        return declaration, false;
                    }
                } else if spells(source, parser.current, "function") {
                    if !parse_ambient_function(parser, source) { return declaration, false; }
                } else if spells(source, parser.current, "class") ||
                          (spells(source, parser.current, "abstract") && scan_spells(source, parser.current.end, "class")) {
                    if !parse_ambient_class(parser, source) { return declaration, false; }
                } else if (!spells(source, parser.current, "interface") && !spells(source, parser.current, "type")) ||
                          !parse_ambient_type(parser, source) {
                    return declaration, false;
                }
                parser.type_members[member].ambient_exported = exported;
            }
            if declaration.ambient_default {
                for binding in parser.locals[binding_start..] {
                    if !spells(source, binding.name, source[default_name.start..default_name.end]) { continue; }
                    var types = TYPE_UNKNOWN;
                    for index in binding.type_start..binding.type_end {
                        let syntax = parser.type_members[index];
                        let primitive = annotation_member_type(source, syntax.token);
                        if syntax.kind != TypeSyntaxKind.Name || syntax.end != index + 1 ||
                           syntax.intersection || syntax.keyof || primitive == TYPE_UNKNOWN {
                            types = TYPE_UNKNOWN;
                            break;
                        }
                        types |= primitive;
                    }
                    declaration.ambient_default_type = types;
                    break;
                }
            }
            while parser.locals.len > binding_start { parser.locals.pop(); }
            declaration.export_end = parser.export_specifiers.len;
            advance(parser, source);
            declaration.type_end = parser.type_members.len;
            return declaration, true;
        }
    } else if (spells(source, keyword, "interface") && name.kind == TokenKind.Identifier) ||
              (declaration.exported && spells(source, keyword, "default") && spells(source, name, "interface")) {
        if spells(source, keyword, "default") {
            declaration.default_export = true;
            declaration.keyword = name;
            if parser.current.kind == TokenKind.Identifier && !spells(source, parser.current, "extends") {
                declaration.name = advance(parser, source);
            } else {
                declaration.name = keyword;
                declaration.anonymous = true;
            }
        }
        declaration.interface_type = true;
        declaration.alias = true;
        check_type_declaration_name(parser, source, declaration.name, 2427);
        if !parse_declaration_type_parameters(parser, source, declaration) { return declaration, false; }
        declaration.type_start = parser.type_members.len;
        let valid = parse_interface_body(parser, source);
        declaration.type_end = parser.type_members.len;
        return declaration, valid;
    } else if declaration.exported && spells(source, keyword, "default") {
        declaration.default_export = true;
        let default_abstract_class = spells(source, name, "abstract") && spells(source, parser.current, "class");
        if default_abstract_class || spells(source, name, "class") {
            declaration.keyword = if default_abstract_class { advance(parser, source) } else { name };
            if default_abstract_class { declaration.abstract_start = name.start; }
            if parser.current.kind == TokenKind.Identifier && !spells(source, parser.current, "extends") &&
               !spells(source, parser.current, "implements") {
                declaration.name = advance(parser, source);
            } else {
                declaration.name = keyword;
                declaration.anonymous = true;
            }
            let valid = parse_class(parser, source, declaration);
            return declaration, valid;
        }
        if spells(source, name, "function") || (spells(source, name, "async") &&
           !parser.current.line_break && spells(source, parser.current, "function")) {
            declaration.async_function = spells(source, name, "async");
            declaration.keyword = if declaration.async_function { advance(parser, source) } else { name };
            declaration.generator = spells(source, parser.current, "*");
            let default_generator_star = if declaration.generator { advance(parser, source).start } else { -1 };
            if declaration.generator && declaration.ambient {
                parser.grammar.push(GrammarIssue { start: default_generator_star, code: 1221 });
            }
            if parser.current.kind == TokenKind.Identifier {
                declaration.name = advance(parser, source);
            } else {
                declaration.name = keyword;
                declaration.anonymous = true;
            }
            let valid = parse_function(parser, source, declaration, false, false, false, default_generator_star);
            if declaration.body < 0 {
                typescript_only(parser, statement_start, "TS8017: Signature declarations can only be used in TypeScript files.");
            }
            return declaration, valid;
        }
        parser.current = name;
        if name.line_break { parser.consumed_line_breaks -= 1; }
        declaration.local_start = parser.locals.len;
        declaration.initializer = parse_expression(parser, source, 1);
        declaration.local_end = parser.locals.len;
        if declaration.initializer < 0 { return declaration, false; }
    } else if declaration.exported && spells(source, keyword, "=") {
        declaration.export_assignment = true;
        parser.current = name;
        if name.line_break { parser.consumed_line_breaks -= 1; }
        declaration.local_start = parser.locals.len;
        declaration.initializer = parse_expression(parser, source, 1);
        declaration.local_end = parser.locals.len;
        if declaration.initializer < 0 { return declaration, false; }
    } else if declaration.exported && spells(source, keyword, "as") && spells(source, name, "namespace") {
        declaration.namespace_global_export = true;
        declaration.exported = false;
        declaration.name = advance(parser, source);
        if declaration.name.kind != TokenKind.Identifier { return declaration, false; }
    } else if declaration.module_import {
        let after_binding = parser.current;
        var type_modifier = spells(source, name, "type") && after_binding.kind == TokenKind.Identifier;
        if type_modifier && spells(source, after_binding, "from") {
            // The word from can name the import, as in 'import type from from'.
            let next = scan(source, after_binding.end);
            type_modifier = spells(source, next, "from") || spells(source, next, "=");
        }
        let deferred = defers_import(source, name);
        let binding = if type_modifier { after_binding } else { name };
        let equals = if type_modifier { scan(source, binding.end) } else { after_binding };
        let type_clause = spells(source, name, "type") && !type_modifier &&
                          (spells(source, after_binding, "{") || spells(source, after_binding, "*"));
        let binds = binding.kind == TokenKind.Identifier && !deferred && !type_clause;
        let missing_equals = binds && !spells(source, equals, "from") && !spells(source, equals, ",") &&
                             !spells(source, equals, "=") &&
                             (!reserved_binding_name(source, binding) || equals.kind != TokenKind.Punctuation);
        if binds && (spells(source, equals, "=") || missing_equals) {
            if type_modifier { advance(parser, source); }
            if missing_equals {
                recover_syntax(parser, "TS1005: '=' expected.");
                if equals.kind != TokenKind.Identifier {
                    // Without a qualified name, the remaining tokens start a new statement.
                    declaration.qualified_import = true;
                    declaration.name = binding;
                    if equals.kind == TokenKind.Punctuation && binary_precedence(source, equals) > 0 {
                        if parse_required_expression(parser, source) < 0 { return declaration, false; }
                    }
                    if !finish_statement(parser, source) { recover_syntax(parser, "TS1005: ';' expected."); }
                    return declaration, true;
                }
            } else { advance(parser, source); }
            typescript_only(parser, statement_start, "TS8002: 'import ... =' can only be used in TypeScript files.");
            declaration.import_equals = true;
            declaration.named_import = true;
            declaration.type_only_reference = type_modifier;
            declaration.export_start = parser.export_specifiers.len;
            parser.export_specifiers.push(ExportSpecifier {
                start: binding.start, local: binding, public_name: binding, type_only: type_modifier,
            });
            declaration.export_end = parser.export_specifiers.len;
            if spells(source, parser.current, "require") && scan_spells(source, parser.current.end, "(") {
                let specifier, valid = parse_require_specifier(parser, source);
                if !valid { return declaration, false; }
                if !missing_equals { recover_import_keyword(parser, source, binding, equals, false); }
                if specifier.kind != TokenKind.String {
                    declaration.module_import = false;
                    declaration.import_equals = false;
                    declaration.named_import = false;
                    declaration.invalid_module_name = true;
                    declaration.name = binding;
                } else { declaration.name = specifier; }
            } else {
                declaration.import_equals = false;
                declaration.qualified_import = true;
                declaration.name = binding;
                declaration.type_start = parser.type_members.len;
                // With a missing '=', a following declaration is not the
                // imported qualified name. Leave it for the statement parser.
                if missing_equals && (spells(source, equals, "class") ||
                   spells(source, equals, "function") || spells(source, equals, "const")) {
                    let identifier = scan(source, equals.end);
                    if identifier.kind == TokenKind.Identifier && !identifier.line_break {
                        declaration.type_end = declaration.type_start;
                        return declaration, true;
                    }
                }
                if !parse_qualified_reference(parser, source) { return declaration, false; }
                declaration.type_end = parser.type_members.len;
            }
        } else if name.kind != TokenKind.String && !spells(source, name, "*") && !spells(source, name, "{") &&
                  (name.kind != TokenKind.Identifier || reserved_binding_name(source, name)) {
            // No import clause follows, so only a module specifier can.
            parser.current = name;
            if name.line_break { parser.consumed_line_breaks -= 1; }
            let module, valid = parse_module_specifier(parser, source);
            if !valid { return declaration, false; }
            declaration.module_import = false;
            declaration.invalid_module_name = true;
        } else if name.kind != TokenKind.String {
            let type_only = type_modifier || type_clause;
            let binding = if type_only || deferred { advance(parser, source) } else { name };
            declaration.named_import = true;
            if type_only { typescript_only(parser, statement_start, "TS8006: '", "import type"); }
            declaration.type_only_reference = type_only;
            declaration.export_start = parser.export_specifiers.len;
            let module, valid, trailing_comma = parse_import_clause(parser, source, binding, type_only, name.start, deferred);
            if !valid { return declaration, false; }
            declaration.export_trailing_comma = trailing_comma;
            declaration.export_end = parser.export_specifiers.len;
            declaration.name = module;
            if module.kind != TokenKind.String {
                declaration.module_import = false;
                declaration.named_import = false;
                declaration.invalid_module_name = true;
            }
        }
        if declaration.exported && !declaration.qualified_import && !declaration.import_equals {
            // Only an import assignment can be exported. The names stay local.
            parser.grammar.push(GrammarIssue { start: statement_start, code: 1191 });
            declaration.exported = false;
            parser.list_exported = false;
        }
    } else if (declaration.resource != ResourceKind.None || spells(source, keyword, "const") ||
               spells(source, keyword, "let") || spells(source, keyword, "var")) &&
              (spells(source, name, "{") || spells(source, name, "[")) {
        declaration.local_start = parser.locals.len;
        let pattern = if spells(source, name, "{") { parse_object_binding(parser, source, name, false, false) }
                      else { parse_array_binding(parser, source, name, false, false) };
        if pattern < 0 { return declaration, false; }
        declaration.binding_pattern = pattern;
        if spells(source, parser.current, ":") {
            advance(parser, source);
            typescript_only_annotation(parser);
            if !parse_declared_type(parser, source, name, 1333) { return declaration, false; }
            declaration.type_end = parser.type_members.len;
        }
        if !spells(source, parser.current, "=") {
            if !declaration.ambient && declaration.resource == ResourceKind.None {
                parser.grammar.push(GrammarIssue { start: name.start, code: 1182 });
            }
        } else {
            advance(parser, source);
            declaration.initializer = parse_expression(parser, source, 1);
            if declaration.initializer < 0 { return declaration, false; }
        }
        declaration.local_end = parser.locals.len;
        collect_binding_declarations(parser, declaration, pattern);
        if variable_list_continues(parser, source) {
            parser.continuing_list = true;
            declaration.ends_statement = false;
            return declaration, true;
        }
    } else if name.kind != TokenKind.Identifier {
        return declaration, false;
    } else if spells(source, keyword, "enum") {
        declaration.local_start = parser.locals.len;
        let valid = parse_enum(parser, source, declaration);
        declaration.local_end = parser.locals.len;
        return declaration, valid;
    } else if spells(source, keyword, "class") {
        let valid = parse_class(parser, source, declaration);
        return declaration, valid;
    } else if spells(source, keyword, "function") {
        if !starts_statement { return declaration, false; }
        if (condition_keyword(source, name) || spells(source, name, "throw")) && spells(source, parser.current, "(") {
            parser.recovered.push(ParseIssue { start: name.start, message: "", grammar_code: 1359 });
            let close = scan(source, parser.current.end);
            if spells(source, close, ")") {
                if spells(source, name, "throw") {
                    let body = scan(source, close.end);
                    parser.recovered.push(ParseIssue { start: body.start, message: "TS1005: '=>' expected." });
                } else {
                    parser.recovered.push(ParseIssue { start: close.start, message: "TS1109: Expression expected." });
                }
            }
        }
        let valid = parse_function(parser, source, declaration, false, false, false, generator_star);
        if declaration.body < 0 {
            typescript_only(parser, statement_start, "TS8017: Signature declarations can only be used in TypeScript files.");
        }
        return declaration, valid;
    } else if declaration.alias {
        check_type_declaration_name(parser, source, name, 2457);
        if !parse_declaration_type_parameters(parser, source, declaration) { return declaration, false; }
        declaration.type_start = parser.type_members.len;
        let missing_equal = !spells(source, parser.current, "=");
        if !missing_equal { advance(parser, source); }
        if parser.current.kind == TokenKind.End {
            // When the two missing tokens share a position, the missing
            // equals sign is the first parse error. Trivia separates them.
            if !missing_equal || parser.previous_end != parser.current.start {
                parser.recovered.push(ParseIssue { start: parser.previous_end, message: "TS1110: Type expected." });
            }
            if missing_equal { recover_syntax(parser, "TS1005: '=' expected."); }
        } else {
            if missing_equal { recover_syntax(parser, "TS1005: '=' expected."); }
            if spells(source, parser.current, ";") { recover_syntax(parser, "TS1110: Type expected."); }
            else if !parse_alias_rhs(parser, source) { return declaration, false; }
        }
        declaration.type_end = parser.type_members.len;
        if parser.recovered.len > 0 && spells(source, parser.current, "[") { return declaration, true; }
    } else {
        if declaration.resource == ResourceKind.None && !spells(source, keyword, "const") && !spells(source, keyword, "let") &&
           !spells(source, keyword, "var") {
            if !spells(source, first, "declare") || keyword.kind != TokenKind.Identifier ||
               name.kind != TokenKind.Identifier || name.line_break { return declaration, false; }
            recover_statement_keyword(parser, source, keyword);
            scan_next(parser, source, keyword.end);
            return declaration, true;
        }
        declaration.local_start = parser.locals.len;
        let binding, valid = parse_variable_binding(parser, source, keyword, name, declaration.ambient, false, declaration.resource);
        declaration.local_end = parser.locals.len;
        if !valid { return declaration, false; }
        declaration.type_start = binding.type_start;
        declaration.type_end = binding.type_end;
        declaration.initializer = binding.initializer;
        declaration.bare_variable = binding.bare_variable;
        declaration.assignment_assertion = binding.assignment_assertion;
        if !parser.current.line_break && binding.initializer >= 0 &&
           (parser.current.kind == TokenKind.Number || parser.current.kind == TokenKind.String) {
            recover_syntax(parser, "TS1005: ',' expected.");
            if parse_sequence(parser, source) < 0 { return declaration, false; }
        }
        if variable_list_continues(parser, source) {
            parser.continuing_list = true;
            declaration.ends_statement = false;
            return declaration, true;
        }
    }
    if (declaration.module_import || declaration.reexport || declaration.invalid_module_name) &&
       !declaration.import_equals && !declaration.qualified_import &&
       (spells(source, parser.current, "with") ||
        (spells(source, parser.current, "assert") && !parser.current.line_break)) {
        declaration.import_attributes = parser.current.start;
        if !parse_import_attributes(parser, source) { return declaration, false; }
    }
    recover_unmatched_delimiter(parser, source);
    if spells(source, parser.current, ";") {
        advance(parser, source);
    } else if parser.current.kind != TokenKind.End && !parser.current.line_break &&
              !recovered_statement_start(parser, source) &&
              !((parser.global_augmentation || parser.namespace_body || parser.recovered.len > 0) && spells(source, parser.current, "}")) {
        if !declaration.module_import && !declaration.invalid_module_name && !declaration.export_list && !declaration.alias {
            return declaration, false;
        }
        recover_syntax(parser, "TS1005: ';' expected.");
    }
    if !declaration.alias && !declaration.module_import && !declaration.reexport {
        var at = parser.previous_end;
        while at < parser.current.start && (source[at] == 32 || source[at] == 9) { at += 1; }
        if at + 1 < parser.current.start && source[at] == '/' && source[at + 1] == '/' {
            declaration.trailing_comment = at as i32;
        }
    }
    parser.continuing_list = false;
    return declaration, true;
}
