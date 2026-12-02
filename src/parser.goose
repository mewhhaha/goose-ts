import scanner;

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
    star_export: bool = false,
    statement_start: i64 = 0,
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
    decorators: i64 = -1,
    auto_accessor: bool = false,
    computed_key: i64 = -1,
    static_member: bool = false,
    static_block: bool = false,
    override_member: bool = false,
    abstract_start: i64 = -1,
    class_member_count: i64 = 0,
    class_index_start: i64 = -1,
    accessor: u8 = 0,
    async_function: bool = false,
    ambient: bool = false,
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
    optional: bool = false,
    ambient_exported: bool = false,
    ambient_static: bool = false,
    rest: bool = false,
    intersection: bool = false,
    readonly_start: i64 = -1,
    readonly_property: bool = false,
    const_parameter: bool = false,
    covariant: bool = false,
    implicit_return: bool = false,
    // A paired getter's argument_end points to the setter's value type.
    object_accessor: u8 = 0,
    static_index: bool = false,
    abstract_constructor: bool = false,
    assertion_predicate: bool = false,
    index_signature_start: i64 = -1,
    duplicate_index_keys: u8 = 0,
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
    delegated_yield: bool = false,
    rest: bool = false,
    rest_start: i64 = -1,
    spread_arguments: bool = false,
    object_spread: bool = false,
    prefix_update: bool = false,
    multiline: bool = false,
    trailing_comma: bool = false,
    leading_space: bool = false,
    trailing_space: bool = false,
    indirect_call: bool = false,
    invalid_new_target_scope: bool = false,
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

root struct Parser {
    current: Token,
    list_keyword: Token,
    continuing_list: bool = false,
    list_exported: bool = false,
    list_ambient: bool = false,
    list_resource: ResourceKind = ResourceKind.None,
    declaration_file: bool = false,
    global_augmentation: bool = false,
    namespace_body: bool = false,
    ambient_namespace: bool = false,
    consumed_line_breaks: i64 = 0,
    has_flow: bool = false,
    await_allowed: bool = false,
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

inline fn scan_next(parser: Parser&, source: const u8[:], start: i64) {
    parser.current = scan(source, start);
    if parser.track_directives && start < parser.current.start {
        collect_comment_directives(source, start, parser.current.start, parser.directives);
    }
}

inline fn advance(parser: Parser&, source: const u8[:]) -> Token {
    let previous = parser.current;
    if previous.line_break { parser.consumed_line_breaks += 1; }
    if parser.track_directives && spells(source, previous, "`") {
        parser.current = scan(source, previous.end);
    } else {
        scan_next(parser, source, previous.end);
    }
    return previous;
}

inline fn spells(source: const u8[:], token: const Token&, expected: const u8[:]) -> bool {
    let start = token.start;
    let end = token.end;
    if end - start != expected.len { return false; }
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

fn unary_operator(source: const u8[:], token: const Token&) -> bool {
    if spells(source, token, "typeof") || spells(source, token, "void") ||
       spells(source, token, "delete") { return true; }
    if token.kind != TokenKind.Punctuation || token.end - token.start != 1 { return false; }
    let byte = source[token.start];
    return byte == '+' || byte == '-' || byte == '!' || byte == '~';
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

fn arrow_parameters_follow(source: const u8[:], first: Token) -> bool {
    let arrow = token_after_parentheses(source, first);
    if spells(source, arrow, ":") {
        var probe = Parser { current: scan(source, arrow.end), list_keyword: arrow };
        return parse_return_type(probe, source) && !probe.current.line_break &&
               spells(source, probe.current, "=>");
    }
    return !arrow.line_break && spells(source, arrow, "=>");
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
    return token.kind == TokenKind.End || spells(source, token, ")") || spells(source, token, "]") ||
           spells(source, token, "}") || spells(source, token, ",") || spells(source, token, ";") ||
           spells(source, token, "?") || spells(source, token, ":");
}

fn parse_call_type_arguments(parser: Parser&, source: const u8[:], allow_instantiation: bool = false,
                             bare_constructor: bool = false) -> i64 {
    let opening = parser.current;
    let line_breaks = parser.consumed_line_breaks;
    let start = parser.type_members.len;
    advance(parser, source);
    var count = 0;
    loop {
        let argument = parser.type_members.len;
        if !parse_type_members(parser, source) { break; }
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
        advance(parser, source);
        if spells(source, parser.current, ">") {
            advance(parser, source);
            if spells(source, parser.current, "(") || spells(source, parser.current, "`") ||
               (allow_instantiation && type_arguments_followed_by_expression_end(source, parser.current)) ||
               (bare_constructor && parser.current.line_break) { return count; }
            break;
        }
    }
    parser.current = opening;
    parser.consumed_line_breaks = line_breaks;
    while parser.type_members.len > start { parser.type_members.pop(); }
    return 0;
}

fn jsx_name_end(source: const u8[:], start: i64) -> i64 {
    var at = start;
    while identifier_start(byte_at(source, at)) || decimal_digit(byte_at(source, at)) ||
          byte_at(source, at) == '.' || byte_at(source, at) == '-' || byte_at(source, at) == ':' {
        at += 1;
    }
    return at;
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
        if !identifier_start(byte) && !decimal_digit(byte) && byte != '-' && byte != ':' { break; }
        start -= 1;
    }
    return if start < end && identifier_start(source[start]) { start } else { -1 };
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

recursive fn parse_jsx(parser: Parser&, source: const u8[:], opening: Token, nested: bool) -> i64 {
    let name_start = opening.end;
    let name_end = jsx_name_end(source, name_start);
    let fragment = name_end == name_start;
    if fragment && byte_at(source, name_end) != '>' { return -1; }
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
        if in_tag && (byte == '"' || byte == 39) {
            if component {
                let attribute = jsx_attribute_start(source, start, at);
                if attribute >= 0 {
                    add_jsx_literal_attribute(parser, first, last, attribute, jsx_name_end(source, attribute), TokenKind.String);
                }
            }
            at += 1;
            while at < source.len && source[at] != byte { at += 1; }
            if at >= source.len { return -1; }
            at += 1;
        } else if in_tag && component && at > attribute_start && source[at - 1] <= ' ' && identifier_start(byte) {
            let end = jsx_name_end(source, at);
            let following = scan(source, end);
            if !spells(source, following, "=") {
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
            if spread {
                let ellipsis = advance(parser, source);
                if in_tag { prefix_end = ellipsis.end; }
            }
            if !spells(source, parser.current, "}") {
                var value = parse_expression(parser, source, 1);
                if value < 0 || !spells(source, parser.current, "}") { return -1; }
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
            } else if spread {
                return -1;
            }
            at = parser.current.end;
        } else if !in_tag && byte == '<' {
            if byte_at(source, at + 1) == '/' {
                let close_start = at + 2;
                let close_end = jsx_name_end(source, close_start);
                if source[close_start..close_end] != source[name_start..name_end] { return -1; }
                let close = scan(source, close_end);
                if !spells(source, close, ">") { return -1; }
                closing_tag = at;
                at = close.end;
                closed = true;
                break;
            }
            let child = parse_jsx(parser, source, Token {
                kind: TokenKind.Punctuation, start: at, end: at + 1, line_break: false,
            }, true);
            if child < 0 { return -1; }
            add_jsx_part(parser, first, last, start, at, child);
            at = parser.expressions[child].token.end;
            start = at;
        } else {
            at += 1;
        }
    }
    if !closed { return -1; }
    add_jsx_part(parser, first, last, start, at, -1);
    if !nested { scan_next(parser, source, at); }
    parser.has_jsx = true;
    return add_expression(parser, Expression {
        kind: ExpressionKind.Jsx,
        token: Token { kind: TokenKind.Punctuation, start: opening.start, end: at, line_break: opening.line_break },
        left: first, alternate: closing_tag,
        body: children_start,
        type_start: argument_start, type_end: argument_end,
    });
}

recursive fn parse_binding_default(parser: Parser&, source: const u8[:], binding: i64, rest: bool) -> i64 {
    if !spells(source, parser.current, "=") { return binding; }
    if rest { return -1; }
    advance(parser, source);
    let initializer = parse_expression(parser, source, 1);
    if initializer < 0 { return -1; }
    let token = parser.expressions[binding].token;
    return add_expression(parser, Expression {
        kind: ExpressionKind.BindingDefault, token: token, left: binding, right: initializer,
    });
}

recursive fn parse_array_binding(parser: Parser&, source: const u8[:], open: Token,
                                local: bool, mutable: bool, binding_owner: i64 = -1) -> i64 {
    var first = -1;
    var tail = -1;
    var trailing_comma = false;
    let multiline = parser.current.line_break;
    while !spells(source, parser.current, "]") {
        let token = parser.current;
        let rest = spells(source, token, "...");
        var value = -1;
        if !spells(source, token, ",") {
            if rest { advance(parser, source); }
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
        if rest { return -1; }
        advance(parser, source);
        trailing_comma = spells(source, parser.current, "]");
    }
    if !spells(source, parser.current, "]") { return -1; }
    let close = advance(parser, source);
    return add_expression(parser, Expression {
        kind: ExpressionKind.Array, token: open, left: first,
        multiline: multiline || close.line_break, trailing_comma: trailing_comma,
    });
}

recursive fn parse_sequence(parser: Parser&, source: const u8[:]) -> i64 {
    var left = parse_expression(parser, source, 1);
    while left >= 0 && spells(source, parser.current, ",") {
        let comma = advance(parser, source);
        let right = parse_expression(parser, source, 1);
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

recursive fn parse_template(parser: Parser&, source: const u8[:], first: Token) -> i64 {
    var head = -1;
    var start = first.start;
    var at = first.end;
    var tail = -1;
    loop {
        at = template_delimiter(source, at);
        if at < 0 { return -1; }
        let substitution = source[at] == '$';
        let end = if substitution { at + 2 } else { at + 1 };
        let chunk = add_expression(parser, Expression {
            kind: ExpressionKind.Template,
            token: Token { kind: TokenKind.String, start: start, end: end, line_break: false },
        });
        if head < 0 { head = chunk; }
        else { parser.expressions[tail].right = chunk; }
        tail = chunk;
        scan_next(parser, source, end);
        if !substitution { break; }
        let value = parse_sequence(parser, source);
        if value < 0 || !spells(source, parser.current, "}") { return -1; }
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
        let token = advance(parser, source);
        if parser.current.kind != TokenKind.Identifier && !spells(source, parser.current, "(") { return -2; }
        let value = parse_expression(parser, source, PRECEDENCE_DECORATOR);
        if value < 0 { return -2; }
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

recursive fn parse_expression(parser: Parser&, source: const u8[:], minimum: i64, allow_in: bool = true) -> i64 {
    let start_position = parser.current.start;
    let decorators = if spells(source, parser.current, "@") { parse_decorators(parser, source) } else { -1 };
    if decorators == -2 || (decorators >= 0 && !spells(source, parser.current, "class")) { return -1; }
    if parser.current.kind == TokenKind.Punctuation && source[parser.current.start] == '/' {
        let end = regexp_end(source, parser.current.start);
        if end < 0 { return -1; }
        parser.current.end = end;
        parser.current.kind = TokenKind.RegExp;
    }
    var first = advance(parser, source);
    if minimum == 1 && parser.yield_allowed && spells(source, first, "yield") {
        let next = parser.current;
        let delegated = !next.line_break && spells(source, next, "*");
        if delegated { advance(parser, source); }
        var operand = -1;
        if delegated || (!next.line_break && next.kind != TokenKind.End &&
            !spells(source, next, ";") && !spells(source, next, "}") && !spells(source, next, ")") &&
            !spells(source, next, "]") && !spells(source, next, ",") && !spells(source, next, ":")) {
            operand = parse_expression(parser, source, 1);
            if operand < 0 { return -1; }
        }
        return add_expression(parser, Expression {
            kind: ExpressionKind.Yield, token: first, left: operand, delegated_yield: delegated,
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
        if parse_type_parameters(parser, source) < 0 { return -1; }
        advance(parser, source);
    }
    var generic_end = parser.type_members.len;
    var constructing = spells(source, first, "new");
    let function_expression = spells(source, first, "function");
    let parenthesized_arrow = generic_arrow || (minimum == 1 && spells(source, first, "(") &&
                              arrow_parameters_follow(source, parser.current));
    let bare_arrow = minimum == 1 && first.kind == TokenKind.Identifier &&
                     !parser.current.line_break && spells(source, parser.current, "=>") &&
                     literal_type(source, first) == TYPE_UNKNOWN;
    if constructing && spells(source, parser.current, ".") && scan_spells(source, parser.current.end, "target") {
        advance(parser, source);
        advance(parser, source);
        constructing = false;
        left = add_expression(parser, Expression {
            kind: ExpressionKind.NewTarget, token: first, invalid_new_target_scope: !parser.new_target_allowed,
        });
    } else if constructing {
        left = parse_expression(parser, source, PRECEDENCE_CONSTRUCTOR_TARGET);
        if left < 0 { return -1; }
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
                self_name = add_expression(parser, Expression {
                    kind: ExpressionKind.Leaf, token: advance(parser, source),
                });
            }
            if spells(source, parser.current, "<") {
                if parse_type_parameters(parser, source) < 0 { return -1; }
                generic_end = parser.type_members.len;
            }
            if !spells(source, parser.current, "(") { return -1; }
            advance(parser, source);
        }
        var head = -1;
        var tail = -1;
        while bare_arrow || !spells(source, parser.current, ")") {
            let rest = !bare_arrow && spells(source, parser.current, "...");
            let rest_start = if rest { advance(parser, source).start } else { -1 };
            let name = if bare_arrow { first } else { advance(parser, source) };
            var binding = -1;
            if spells(source, name, "[") {
                binding = parse_array_binding(parser, source, name, false, false);
                if binding < 0 { return -1; }
            } else if spells(source, name, "{") {
                binding = parse_object_binding(parser, source, name, false, false);
                if binding < 0 { return -1; }
            } else if name.kind != TokenKind.Identifier { return -1; }
            let optional = !bare_arrow && spells(source, parser.current, "?");
            if rest && optional { return -1; }
            if optional { advance(parser, source); }
            let start = parser.type_members.len;
            if !bare_arrow && spells(source, parser.current, ":") {
                advance(parser, source);
                if !parse_type_members(parser, source) { return -1; }
            }
            let end = parser.type_members.len;
            var default_value = -1;
            if !bare_arrow && spells(source, parser.current, "=") {
                if optional || rest { return -1; }
                advance(parser, source);
                default_value = parse_expression(parser, source, 1);
                if default_value < 0 { return -1; }
            }
            let parameter = add_expression(parser, Expression {
                kind: ExpressionKind.ArrowParameter, token: name,
                left: start, alternate: end, optional: optional, default_value: default_value, binding: binding,
                rest: rest, rest_start: rest_start,
            });
            if head < 0 { head = parameter; }
            else { parser.expressions[tail].right = parameter; }
            tail = parameter;
            if bare_arrow || !spells(source, parser.current, ",") { break; }
            if rest { return -1; }
            advance(parser, source);
        }
        if parenthesized_arrow || function_expression {
            if !spells(source, parser.current, ")") { return -1; }
            advance(parser, source);
        }
        let start = parser.type_members.len;
        if (parenthesized_arrow || function_expression) && spells(source, parser.current, ":") {
            advance(parser, source);
            if !parse_return_type(parser, source) { return -1; }
        }
        let end = parser.type_members.len;
        if !function_expression {
            if !spells(source, parser.current, "=>") || parser.current.line_break { return -1; }
            advance(parser, source);
        }
        let previous_await = parser.await_allowed;
        let previous_yield = parser.yield_allowed;
        parser.await_allowed = async_function;
        parser.yield_allowed = generator;
        let block_body = spells(source, parser.current, "{");
        let signature = function_expression && !block_body;
        if signature && (minimum != PRECEDENCE_FUNCTION_DECLARATION || self_name < 0 ||
                         !finish_statement(parser, source)) { return -1; }
        let body = if signature { -1 } else if block_body { parse_function_body(parser, source) }
                   else { parse_expression(parser, source, 1, allow_in) };
        parser.await_allowed = previous_await;
        parser.yield_allowed = previous_yield;
        parser.top_level_await = previous_top_level_await;
        parser.class_static_block = previous_static_block;
        parser.new_target_allowed = previous_new_target;
        if body < 0 && !signature { return -1; }
        left = add_expression(parser, Expression {
            kind: ExpressionKind.Arrow, token: first, left: if block_body { -1 } else { body },
            right: head, alternate: self_name, body: if block_body { body } else { -1 },
            type_start: start, type_end: end, async_function: async_function,
            hoisted_function: minimum == PRECEDENCE_FUNCTION_DECLARATION, generator: generator,
            generic_start: generic_start, generic_end: generic_end,
        });
        if !function_expression || minimum == PRECEDENCE_FUNCTION_DECLARATION { return left; }
    } else if spells(source, first, "class") {
        let start = parser.class_members.len;
        var name = first;
        if parser.current.kind == TokenKind.Identifier && !spells(source, parser.current, "extends") &&
           !spells(source, parser.current, "implements") {
            name = advance(parser, source);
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
        if parser.jsx_allowed {
            left = parse_jsx(parser, source, first, false);
            if left < 0 { return -1; }
        } else {
            let start = parser.type_members.len;
            let is_const = spells(source, parser.current, "const");
            if is_const { advance(parser, source); }
            else if !parse_type_members(parser, source) { return -1; }
            if !type_list_close(parser, source) { return -1; }
            advance(parser, source);
            let end = parser.type_members.len;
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
        var trailing_comma = false;
        while !spells(source, parser.current, "]") {
            let token = parser.current;
            var value = -1;
            if !spells(source, token, ",") {
                if spells(source, token, "...") { advance(parser, source); }
                value = parse_expression(parser, source, 1);
                if value < 0 { return -1; }
            }
            let element = add_expression(parser, Expression {
                kind: ExpressionKind.ArrayElement, token: token, left: value,
            });
            if head < 0 { head = element; }
            else { parser.expressions[tail].right = element; }
            tail = element;
            if !spells(source, parser.current, ",") { break; }
            advance(parser, source);
            trailing_comma = spells(source, parser.current, "]");
        }
        if !spells(source, parser.current, "]") { return -1; }
        let multiline = starts_multiline || parser.current.line_break;
        advance(parser, source);
        left = add_expression(parser, Expression {
            kind: ExpressionKind.Array, token: first, left: head,
            multiline: multiline, trailing_comma: trailing_comma,
        });
    } else if spells(source, first, "{") {
        let starts_multiline = parser.current.line_break;
        var head = -1;
        var tail = -1;
        var trailing_comma = false;
        var object_spread = false;
        while !spells(source, parser.current, "}") {
            var name = advance(parser, source);
            let line_break = name.line_break;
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
                 (scan_spells(source, following.end, "(") || (async_prefix && scan_spells(source, following.end, "<"))))) {
                async_method = async_prefix;
                if async_method && parser.current.line_break { return -1; }
                if !async_method { accessor = if spells(source, name, "get") { 'g' } else { 's' }; }
                name = advance(parser, source);
            }
            let generator = spells(source, name, "*");
            if generator { name = advance(parser, source); }
            name.line_break = line_break;
            if spells(source, name, "...") {
                object_spread = true;
                value = parse_expression(parser, source, 1);
            } else {
                if spells(source, name, "[") {
                    key = parse_expression(parser, source, 1);
                    if key < 0 || !spells(source, parser.current, "]") { return -1; }
                    advance(parser, source);
                } else if name.kind != TokenKind.Identifier && name.kind != TokenKind.String &&
                          name.kind != TokenKind.Number {
                    return -1;
                }
                if spells(source, parser.current, "(") || spells(source, parser.current, "<") {
                    let start = parser.type_members.len;
                    var method = Declaration {
                        keyword: name, name: name, type_start: start, type_end: start,
                        alias: false, exported: false, export_list: false, module_import: false,
                        starts_statement: true, ends_statement: true, initializer: -1,
                        generator: generator, class_member: true, computed_key: key,
                        async_function: async_method, accessor: accessor,
                    };
                    if !parse_function(parser, source, method) { return -1; }
                    method.method_body = method_function_expression(parser, method);
                    let method_index = parser.local_classes.len;
                    parser.local_classes.push(method);
                    value = add_expression(parser, Expression {
                        kind: ExpressionKind.ObjectMethod, token: name, alternate: method_index,
                    });
                } else if generator || async_method || accessor != 0 { return -1; }
                else if spells(source, parser.current, ":") {
                    advance(parser, source);
                    value = parse_expression(parser, source, 1);
                } else if name.kind == TokenKind.Identifier && literal_type(source, name) == TYPE_UNKNOWN {
                    value = add_expression(parser, Expression { kind: ExpressionKind.Leaf, token: name });
                    value = parse_binding_default(parser, source, value, false);
                }
            }
            if value < 0 { return -1; }
            let member = add_expression(parser, Expression {
                kind: ExpressionKind.ObjectMember, token: name, left: value, alternate: key,
            });
            if head < 0 { head = member; }
            else { parser.expressions[tail].right = member; }
            tail = member;
            if !spells(source, parser.current, ",") { break; }
            advance(parser, source);
            trailing_comma = spells(source, parser.current, "}");
        }
        if !spells(source, parser.current, "}") { return -1; }
        let multiline = starts_multiline || parser.current.line_break;
        advance(parser, source);
        left = add_expression(parser, Expression {
            kind: ExpressionKind.Object, token: first, left: head, object_spread: object_spread,
            multiline: multiline, trailing_comma: trailing_comma,
        });
    } else if spells(source, first, "`") {
        left = parse_template(parser, source, first);
        if left < 0 { return -1; }
    } else if spells(source, first, "(") {
        let inner = parse_sequence(parser, source);
        if inner < 0 || !spells(source, parser.current, ")") { return -1; }
        advance(parser, source);
        left = add_expression(parser, Expression {
            kind: ExpressionKind.Group, token: first, left: inner,
        });
    } else if update_operator(source, first) {
        let operand = parse_expression(parser, source, PRECEDENCE_UNARY);
        if operand < 0 || !valid_assignment_target(source, parser.expressions, operand) { return -1; }
        left = add_expression(parser, Expression {
            kind: ExpressionKind.Update, token: first, left: operand, prefix_update: true,
        });
    } else if unary_operator(source, first) || (spells(source, first, "await") &&
              (parser.await_allowed || ((parser.top_level_await || parser.class_static_block) &&
                                       await_operand_follows(source, parser.current)))) {
        let operand = parse_expression(parser, source, PRECEDENCE_UNARY);
        if operand < 0 { return -1; }
        left = add_expression(parser, Expression {
            kind: ExpressionKind.Unary, token: first, left: operand,
            top_level_await: parser.top_level_await && spells(source, first, "await"),
        });
    } else if first.kind == TokenKind.Identifier || first.kind == TokenKind.String ||
              first.kind == TokenKind.Number || first.kind == TokenKind.BigInt || first.kind == TokenKind.RegExp {
        parser.has_import_expression = parser.has_import_expression || spells(source, first, "import");
        left = add_expression(parser, Expression { kind: ExpressionKind.Leaf, token: first });
    } else {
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
            type_arguments = parse_call_type_arguments(parser, source, true, constructing);
            if !constructing && type_arguments > 0 && type_arguments_followed_by_expression_end(source, parser.current) {
                left = add_expression(parser, Expression {
                    kind: ExpressionKind.Instantiation, token: opening, left: left,
                    type_start: argument_start, type_end: parser.type_members.len, type_arguments: type_arguments,
                });
                continue;
            }
        }
        if constructing && !spells(source, parser.current, "(") && !spells(source, parser.current, "`") {
            left = add_expression(parser, Expression {
                kind: ExpressionKind.Call, token: first, left: left, alternate: 0, construct: true, bare_constructor: true,
                type_start: argument_start, type_end: parser.type_members.len, type_arguments: type_arguments,
            });
            constructing = false;
            type_arguments = 0;
        }
        if !parser.current.line_break && spells(source, parser.current, "!") {
            let assertion = advance(parser, source);
            left = add_expression(parser, Expression {
                kind: ExpressionKind.NonNullAssertion, token: assertion, left: left,
            });
            continue;
        }
        let optional = spells(source, parser.current, "?.");
        if optional { advance(parser, source); }
        if optional && spells(source, parser.current, "<") {
            type_arguments = parse_call_type_arguments(parser, source);
        }
        let argument_end = parser.type_members.len;
        if spells(source, parser.current, "`") {
            let opening = advance(parser, source);
            let template = parse_template(parser, source, opening);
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
            let key = parse_sequence(parser, source);
            if key < 0 || !spells(source, parser.current, "]") { return -1; }
            advance(parser, source);
            left = add_expression(parser, Expression {
                kind: ExpressionKind.Element, token: open, left: left, right: key, optional: optional,
            });
            continue;
        }
        if spells(source, parser.current, ".") || (optional && !spells(source, parser.current, "(")) {
            if !optional { advance(parser, source); }
            let name = advance(parser, source);
            if name.kind != TokenKind.Identifier { return -1; }
            left = add_expression(parser, Expression {
                kind: ExpressionKind.Property, token: name, left: left, optional: optional,
            });
            continue;
        }
        if spells(source, parser.current, "(") {
            let open = advance(parser, source);
            var head = -1;
            var tail = -1;
            var count = 0;
            var spread_arguments = false;
            while !spells(source, parser.current, ")") {
                let start = parser.current;
                if spells(source, start, "...") {
                    advance(parser, source);
                    spread_arguments = true;
                }
                let argument = parse_expression(parser, source, 1);
                if argument < 0 { return -1; }
                let next = add_expression(parser, Expression {
                    kind: ExpressionKind.Argument, token: start, left: argument,
                });
                if head < 0 { head = next; }
                else { parser.expressions[tail].right = next; }
                tail = next;
                count += 1;
                if !spells(source, parser.current, ",") { break; }
                advance(parser, source);
            }
            if !spells(source, parser.current, ")") { return -1; }
            advance(parser, source);
            if !constructing { mark_indirect_call(parser, source, left); }
            left = add_expression(parser, Expression {
                kind: ExpressionKind.Call, token: if constructing { first } else { open }, left: left, right: head,
                alternate: count, optional: optional, type_start: argument_start, type_end: argument_end,
                type_arguments: type_arguments, construct: constructing, spread_arguments: spread_arguments,
            });
            constructing = false;
            continue;
        }
        if minimum <= PRECEDENCE_RELATIONAL && !parser.current.line_break &&
           (spells(source, parser.current, "as") || spells(source, parser.current, "satisfies")) {
            let assertion = advance(parser, source);
            let satisfies = spells(source, assertion, "satisfies");
            let is_const = !satisfies && spells(source, parser.current, "const");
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
            if !valid_assignment_target(source, parser.expressions, left) { return -1; }
            let operator = advance(parser, source);
            left = add_expression(parser, Expression { kind: ExpressionKind.Update, token: operator, left: left });
            continue;
        }
        let candidate = expression_operator(source, parser.current);
        if !allow_in && spells(source, candidate, "in") { return left; }
        let precedence = binary_precedence(source, candidate);
        if precedence < minimum {
            if minimum != 1 { return left; }
            if assignment_operator(source, candidate) != 0 {
                if !valid_assignment_target(source, parser.expressions, left) &&
                   (!spells(source, candidate, "=") || !valid_assignment_pattern(source, parser.expressions, left)) {
                    return -1;
                }
                parser.current = candidate;
                let operator = advance(parser, source);
                let right = parse_expression(parser, source, 1, allow_in);
                if right < 0 { return -1; }
                parser.has_flow = true;
                return add_expression(parser, Expression {
                    kind: ExpressionKind.Assignment, token: operator, left: left, right: right,
                });
            }
            if !spells(source, parser.current, "?") { return left; }
            let question = advance(parser, source);
            parser.has_flow = true;
            let consequent = parse_expression(parser, source, 1);
            if consequent < 0 || !spells(source, parser.current, ":") { return -1; }
            advance(parser, source);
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
        let right_minimum = if precedence == PRECEDENCE_EXPONENT { precedence } else { precedence + 1 };
        let right = parse_expression(parser, source, right_minimum, allow_in);
        if right < 0 { return -1; }
        left = add_expression(parser, Expression {
            kind: ExpressionKind.Binary, token: operator, left: left, right: right,
        });
    }
}

recursive fn parse_type_members(parser: Parser&, source: const u8[:], allow_conditional: bool = true) -> bool {
    if spells(source, parser.current, "|") || spells(source, parser.current, "&") {
        advance(parser, source);
    }
    var intersection = false;
    loop {
        var member = advance(parser, source);
        let keyof = spells(source, member, "keyof");
        if keyof { member = advance(parser, source); }
        if spells(source, member, "unique") && spells(source, parser.current, "symbol") {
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
            kind: TypeSyntaxKind.Name, token: member, keyof: keyof, intersection: intersection,
            readonly_start: if readonly_array { readonly_start } else { -1 },
            abstract_constructor: abstract_constructor,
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
                if delimiter < 0 { return false; }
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
            let specifier = advance(parser, source);
            if specifier.kind != TokenKind.String { return false; }
            let mode = if spells(source, parser.current, ",") { parse_import_type_options(parser, source) } else { 0 };
            if mode < 0 || !spells(source, parser.current, ")") { return false; }
            advance(parser, source);
            parser.type_members[index].kind = if query { TypeSyntaxKind.ImportTypeQuery } else { TypeSyntaxKind.ImportType };
            parser.type_members.push(TypeSyntax { kind: TypeSyntaxKind.ImportSpecifier, token: specifier, arguments: mode });
            while spells(source, parser.current, ".") {
                advance(parser, source);
                let property = advance(parser, source);
                if property.kind != TokenKind.Identifier { return false; }
                parser.type_members.push(TypeSyntax { kind: TypeSyntaxKind.QueryProperty, token: property });
            }
            if spells(source, parser.current, "<") &&
               parse_generic_type_arguments(parser, source, index) < 0 { return false; }
        } else if spells(source, member, "typeof") {
            let name = advance(parser, source);
            if name.kind != TokenKind.Identifier { return false; }
            parser.type_members[index].kind = TypeSyntaxKind.Query;
            parser.type_members[index].token = name;
            while spells(source, parser.current, ".") {
                advance(parser, source);
                let property = advance(parser, source);
                if property.kind != TokenKind.Identifier { return false; }
                parser.type_members.push(TypeSyntax { kind: TypeSyntaxKind.QueryProperty, token: property });
            }
            if spells(source, parser.current, "<") &&
               parse_generic_type_arguments(parser, source, index) < 0 { return false; }
        } else if spells(source, member, "[") ||
           (spells(source, member, "readonly") && spells(source, parser.current, "[")) {
            if spells(source, member, "readonly") { advance(parser, source); }
            parser.type_members[index].kind = TypeSyntaxKind.Tuple;
            while !spells(source, parser.current, "]") {
                let token = parser.current;
                let rest = spells(source, token, "...");
                if rest { advance(parser, source); }
                var optional = false;
                if parser.current.kind == TokenKind.Identifier {
                    let next = scan(source, parser.current.end);
                    let label_optional = spells(source, next, "?");
                    let colon = if label_optional { scan(source, next.end) } else { next };
                    if spells(source, colon, ":") {
                        advance(parser, source);
                        if label_optional { advance(parser, source); }
                        advance(parser, source);
                        optional = label_optional;
                    }
                }
                let element = parser.type_members.len;
                parser.type_members.push(TypeSyntax { kind: TypeSyntaxKind.TupleElement, token: token });
                if !parse_type_members(parser, source) { return false; }
                if spells(source, parser.current, "?") {
                    if optional { return false; }
                    advance(parser, source);
                    optional = true;
                }
                if optional && rest { return false; }
                parser.type_members[element].end = parser.type_members.len;
                parser.type_members[element].optional = optional;
                parser.type_members[element].rest = rest;
                if !spells(source, parser.current, ",") { break; }
                advance(parser, source);
            }
            if !spells(source, parser.current, "]") { return false; }
            advance(parser, source);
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
            if first.kind == TokenKind.Identifier {
                let next = scan(source, first.end);
                parameter = spells(source, next, ":") || spells(source, next, "?") || spells(source, next, ",") ||
                            (spells(source, next, ")") && scan_spells(source, next.end, "=>"));
            }
            let following = if parameter { token_after_parentheses(source, parser.current) } else { first };
            if parameter && spells(source, following, "=>") {
                parser.type_members[index].kind = TypeSyntaxKind.Function;
                if !parse_signature_parameters(parser, source) { return false; }
                if !spells(source, parser.current, "=>") { return false; }
                advance(parser, source);
                if !parse_return_type(parser, source, index) { return false; }
            } else {
                parser.type_members[index].kind = TypeSyntaxKind.Group;
                if !parse_type_members(parser, source) || !spells(source, parser.current, ")") { return false; }
                advance(parser, source);
            }
        } else {
            if member.kind != TokenKind.Identifier &&
               annotation_member_type(source, member) == TYPE_UNKNOWN { return false; }
            var qualified = false;
            while member.kind == TokenKind.Identifier && spells(source, parser.current, ".") {
                advance(parser, source);
                let property = advance(parser, source);
                if property.kind != TokenKind.Identifier { return false; }
                parser.type_members.push(TypeSyntax { kind: TypeSyntaxKind.QueryProperty, token: property });
                qualified = true;
            }
            if qualified { parser.type_members[index].kind = TypeSyntaxKind.Qualified; }
            if member.kind == TokenKind.Identifier && spells(source, parser.current, "<") {
                if !qualified { parser.type_members[index].kind = TypeSyntaxKind.Generic; }
                if parse_generic_type_arguments(parser, source, index) < 0 { return false; }
            }
        }
        parser.type_members[index].base_end = parser.type_members.len;
        while !parser.current.line_break && spells(source, parser.current, "[") {
            let bracket = advance(parser, source);
            let suffix = parser.type_members.len;
            let empty = spells(source, parser.current, "]");
            let kind = if empty { TypeSyntaxKind.ArraySuffix } else { TypeSyntaxKind.IndexSuffix };
            parser.type_members.push(TypeSyntax { kind: kind, token: bracket });
            if !empty && !parse_type_members(parser, source) { return false; }
            if !spells(source, parser.current, "]") { return false; }
            advance(parser, source);
            parser.type_members[suffix].end = parser.type_members.len;
        }
        parser.type_members[index].end = parser.type_members.len;
        intersection = spells(source, parser.current, "&");
        if !intersection && !spells(source, parser.current, "|") { break; }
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
    advance(parser, source);
    loop {
        let argument = parser.type_members.len;
        if !parse_type_members(parser, source) { return -1; }
        parser.type_members[argument].argument_end = parser.type_members.len;
        if index >= 0 { parser.type_members[index].arguments += 1; }
        if !spells(source, parser.current, ",") { break; }
        advance(parser, source);
        if type_list_close(parser, source) { break; }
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

recursive fn parse_signature_parameters(parser: Parser&, source: const u8[:]) -> bool {
    while !spells(source, parser.current, ")") {
        let first = parser.current;
        let rest = spells(source, parser.current, "...");
        if rest { advance(parser, source); }
        var name = advance(parser, source);
        if spells(source, name, "{") || spells(source, name, "[") {
            // A function type has no runtime bindings to add to the expression arena.
            name.end = signature_binding_end(parser, source, if spells(source, name, "{") { '}' } else { ']' });
            if name.end < 0 { return false; }
        } else if name.kind != TokenKind.Identifier { return false; }
        let optional = spells(source, parser.current, "?");
        if optional { advance(parser, source); }
        let index = parser.type_members.len;
        parser.type_members.push(TypeSyntax {
            kind: TypeSyntaxKind.SignatureParameter, token: name, optional: optional, rest: rest,
        });
        if spells(source, parser.current, ":") {
            advance(parser, source);
            if !parse_type_members(parser, source) { return false; }
        } else {
            if name.kind != TokenKind.Identifier { return false; }
            let end = parser.type_members.len + 1;
            parser.type_members.push(TypeSyntax {
                kind: TypeSyntaxKind.ImplicitAny, token: first, base_end: end, end: end,
                arguments: if rest { 7019 } else { 7006 },
            });
        }
        parser.type_members[index].end = parser.type_members.len;
        if !spells(source, parser.current, ",") { break; }
        advance(parser, source);
    }
    if !spells(source, parser.current, ")") { return false; }
    advance(parser, source);
    return true;
}

fn object_member_name(source: const u8[:], token: const Token&) -> const u8[:] {
    if token.kind == TokenKind.String { return source[token.start + 1..token.end - 1]; }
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
    if !spells(source, parser.current, ":") { return false; }
    advance(parser, source);
    if !parse_type_members(parser, source) { return false; }
    if spells(source, parser.current, ";") { advance(parser, source); }
    if !spells(source, parser.current, "}") { return false; }
    advance(parser, source);
    parser.type_members[index].optional = optional;
    parser.type_members[index].end = parser.type_members.len;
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

recursive fn parse_property_types(parser: Parser&, source: const u8[:]) -> bool {
    let first_property = parser.type_members.len;
    var has_setters = false;
    var seen_signatures: i64[3] = [-1, -1, -1];
    let broad_keys: u8[3] = [TYPE_STRING, TYPE_NUMBER, INDEX_SYMBOL_KEY];
    while !spells(source, parser.current, "}") {
        var property = advance(parser, source);
        let property_start = property.start;
        let generic_call = spells(source, property, "<");
        let call_signature = generic_call || spells(source, property, "(");
        let construct_signature = spells(source, property, "new") &&
                                  (spells(source, parser.current, "(") || spells(source, parser.current, "<"));
        let generic_signature = generic_call || (construct_signature && spells(source, parser.current, "<"));
        let readonly_modifier = spells(source, property, "readonly") &&
           (parser.current.kind == TokenKind.Identifier || parser.current.kind == TokenKind.String ||
            parser.current.kind == TokenKind.Number || spells(source, parser.current, "["));
        if readonly_modifier {
            property = advance(parser, source);
        }
        var accessor: u8 = 0;
        if parser.current.kind == TokenKind.Identifier || parser.current.kind == TokenKind.String ||
           parser.current.kind == TokenKind.Number || spells(source, parser.current, "[") {
            if spells(source, property, "get") { accessor = 'g'; }
            else if spells(source, property, "set") { accessor = 's'; }
        }
        if accessor != 0 { property = advance(parser, source); }
        let getter = accessor == 'g';
        let setter = accessor == 's';
        var kind = TypeSyntaxKind.ObjectProperty;
        let index = parser.type_members.len;
        parser.type_members.push(TypeSyntax { kind: kind, token: property });
        if call_signature || construct_signature {
            kind = if generic_signature { TypeSyntaxKind.GenericFunction } else { TypeSyntaxKind.Function };
        } else if spells(source, property, "[") {
            property = advance(parser, source);
            if property.kind == TokenKind.Identifier {
                if spells(source, parser.current, ":") {
                    kind = TypeSyntaxKind.IndexSignature;
                    advance(parser, source);
                    if !parse_type_members(parser, source) { return false; }
                    parser.type_members[index].base_end = parser.type_members.len;
                    parser.type_members[index].arguments = parser.type_members.len - index - 1;
                    parser.type_members[index].index_signature_start = property_start;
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
                } else {
                    kind = TypeSyntaxKind.ComputedProperty;
                    while spells(source, parser.current, ".") {
                        advance(parser, source);
                        if advance(parser, source).kind != TokenKind.Identifier { return false; }
                    }
                }
            } else if property.kind != TokenKind.String && property.kind != TokenKind.Number {
                return false;
            }
            if !spells(source, parser.current, "]") { return false; }
            advance(parser, source);
        }
        if !call_signature && property.kind != TokenKind.Identifier && property.kind != TokenKind.String &&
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
            parser.type_members[index].index_signature_start = property_start;
            parser.type_members[index].base_end = index + 1;
        }
        var method = -1;
        if accessor != 0 {
            if !spells(source, parser.current, "(") { return false; }
            advance(parser, source);
            if setter {
                if advance(parser, source).kind != TokenKind.Identifier || !spells(source, parser.current, ":") {
                    return false;
                }
                advance(parser, source);
                if !parse_type_members(parser, source) { return false; }
                if spells(source, parser.current, ",") { advance(parser, source); }
            }
            if !spells(source, parser.current, ")") { return false; }
            advance(parser, source);
        } else if call_signature || construct_signature {
            if generic_signature {
                let count = parse_type_parameters(parser, source, generic_call);
                if count < 0 || !spells(source, parser.current, "(") { return false; }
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
                let count = parse_type_parameters(parser, source, true);
                if count < 0 || !spells(source, parser.current, "(") { return false; }
                parser.type_members[method].arguments = count;
                advance(parser, source);
            }
            if !parse_signature_parameters(parser, source) { return false; }
        }
        if !setter && spells(source, parser.current, ":") {
            advance(parser, source);
            if method >= 0 || call_signature {
                if !parse_return_type(parser, source, if method >= 0 { method } else { index }) { return false; }
            } else if !parse_type_members(parser, source) { return false; }
        } else if !setter {
            if getter || kind == TypeSyntaxKind.IndexSignature { return false; }
            let diagnostic = if method >= 0 { 7010 } else if construct_signature { 7013 }
                             else if call_signature { 7020 } else { 7008 };
            parser.type_members[index].implicit_return = diagnostic != 7008;
            let end = parser.type_members.len + 1;
            parser.type_members.push(TypeSyntax {
                kind: TypeSyntaxKind.ImplicitAny, token: property, base_end: end, end: end,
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
        if spells(source, parser.current, ";") || spells(source, parser.current, ",") {
            advance(parser, source);
        } else if !parser.current.line_break && !spells(source, parser.current, "}") {
            return false;
        }
    }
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
                        break;
                    }
                    read = getter.end;
                }
            }
            index = setter.end;
        }
    }
    if seen_signatures[0] >= 0 || seen_signatures[1] >= 0 {
        var index = first_property;
        while index < parser.type_members.len {
            let property = parser.type_members[index];
            if property.kind == TypeSyntaxKind.ObjectProperty {
                parser.type_members[index].string_index = seen_signatures[0];
                if property.token.kind == TokenKind.Number {
                    parser.type_members[index].number_index = seen_signatures[1];
                }
            } else if property.kind == TypeSyntaxKind.IndexSignature && index == seen_signatures[1] &&
                      index != seen_signatures[0] {
                parser.type_members[index].string_index = seen_signatures[0];
            }
            index = property.end;
        }
    }
    advance(parser, source);
    return true;
}

fn parse_interface_body(parser: Parser&, source: const u8[:]) -> bool {
    if spells(source, parser.current, "extends") {
        advance(parser, source);
        loop {
            if !parse_type_members(parser, source) { return false; }
            if !spells(source, parser.current, ",") { break; }
            advance(parser, source);
        }
    }
    if !spells(source, parser.current, "{") { return false; }
    advance(parser, source);
    return parse_property_types(parser, source);
}

fn parse_ambient_type(parser: Parser&, source: const u8[:]) -> bool {
    let alias = spells(source, parser.current, "type");
    advance(parser, source);
    let name = advance(parser, source);
    if name.kind != TokenKind.Identifier { return false; }
    let index = parser.type_members.len;
    parser.type_members.push(TypeSyntax {
        kind: if alias { TypeSyntaxKind.AmbientAlias } else { TypeSyntaxKind.AmbientInterface }, token: name,
    });
    let parameters = if spells(source, parser.current, "<") { parse_type_parameters(parser, source) } else { 0 };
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

fn parse_ambient_variable(parser: Parser&, source: const u8[:], keep_binding: bool) -> bool {
    let keyword = advance(parser, source);
    let name = advance(parser, source);
    let index = parser.type_members.len;
    parser.type_members.push(TypeSyntax {
        kind: TypeSyntaxKind.AmbientVariable, token: name, base_end: index + 1,
        arguments: if spells(source, keyword, "var") { 1 } else { 0 },
    });
    let binding, valid = parse_variable_binding(parser, source, keyword, name, true);
    if !valid || binding.initializer >= 0 || !finish_statement(parser, source) { return false; }
    parser.type_members[index].end = binding.type_end;
    if keep_binding { parser.locals.push(binding); }
    return true;
}

fn parse_ambient_function(parser: Parser&, source: const u8[:], default_name: i64 = -1) -> bool {
    advance(parser, source);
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

fn parse_ambient_class(parser: Parser&, source: const u8[:]) -> bool {
    let abstract_start = if spells(source, parser.current, "abstract") { advance(parser, source).start } else { -1 };
    let keyword = advance(parser, source);
    let name = advance(parser, source);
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

recursive fn parse_ambient_module_namespace(parser: Parser&, source: const u8[:], global: bool = false) -> bool {
    let name = advance(parser, source);
    if name.kind != TokenKind.Identifier { return false; }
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
            if spells(source, parser.current, "import") {
                if !parse_ambient_import(parser, source, exported, true, statement) { return false; }
                continue;
            } else if spells(source, parser.current, "namespace") || spells(source, parser.current, "module") {
                advance(parser, source);
                if !parse_ambient_module_namespace(parser, source) { return false; }
            } else if ambient_enum_follows(source, parser.current) {
                if !parse_ambient_enum(parser, source) { return false; }
            } else if spells(source, parser.current, "const") || spells(source, parser.current, "let") ||
                      spells(source, parser.current, "var") {
                if !parse_ambient_variable(parser, source, false) { return false; }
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
    if name.line_break || (name.kind != TokenKind.Identifier &&
       !(for_initializer && (spells(source, name, "[") || spells(source, name, "{")))) { return ResourceKind.None; }
    return if asynchronous { ResourceKind.Async } else { ResourceKind.Sync };
}

fn parse_variable_binding(parser: Parser&, source: const u8[:],
                          keyword: Token, name: Token, ambient: bool,
                          for_initializer: bool = false,
                          resource: ResourceKind = ResourceKind.None) -> LocalDeclaration, bool {
    var binding = LocalDeclaration {
        name: name, type_start: parser.type_members.len, type_end: parser.type_members.len,
    };
    if name.kind != TokenKind.Identifier { return binding, false; }
    if !parser.current.line_break && spells(source, parser.current, "!") {
        binding.assignment_assertion = advance(parser, source).start;
    }
    if spells(source, parser.current, ":") {
        advance(parser, source);
        if !parse_type_members(parser, source) { return binding, false; }
        binding.type_end = parser.type_members.len;
    }
    if spells(source, parser.current, "=") {
        advance(parser, source);
        binding.initializer = parse_expression(parser, source, 1, !for_initializer);
        if binding.initializer < 0 { return binding, false; }
    } else if binding.assignment_assertion < 0 {
        let iteration = for_initializer && (spells(source, parser.current, "in") || spells(source, parser.current, "of"));
        let constant = spells(source, keyword, "const");
        if !iteration && !ambient && constant && !(for_initializer && spells(source, parser.current, ",")) {
            return binding, false;
        }
        binding.bare_variable = resource == ResourceKind.None && !iteration &&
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

fn finish_statement(parser: Parser&, source: const u8[:]) -> bool {
    if spells(source, parser.current, ";") {
        advance(parser, source);
        return true;
    }
    return parser.current.kind == TokenKind.End || parser.current.line_break ||
           spells(source, parser.current, "}");
}

recursive fn parse_function_body(parser: Parser&, source: const u8[:]) -> i64 {
    let enclosing = parser.function_variable_scope;
    let enclosing_variables = parser.has_function_variables;
    parser.function_variable_scope = true;
    parser.has_function_variables = false;
    let body = parse_statement(parser, source);
    if body >= 0 { parser.statements[body].has_function_variables = parser.has_function_variables; }
    parser.function_variable_scope = enclosing;
    parser.has_function_variables = enclosing_variables;
    return body;
}

recursive fn parse_statement(parser: Parser&, source: const u8[:]) -> i64 {
    let token = parser.current;
    if token.kind == TokenKind.Identifier && scan_spells(source, token.end, ":") {
        parser.has_flow = true;
        advance(parser, source);
        advance(parser, source);
        let child = parse_statement(parser, source);
        if child < 0 { return -1; }
        return add_statement(parser, Statement { kind: StatementKind.Labeled, token: token, child: child });
    }
    if spells(source, token, "type") {
        let name = scan(source, token.end);
        let next = if name.kind == TokenKind.Identifier && !name.line_break { scan(source, name.end) } else { name };
        let generic = spells(source, next, "<");
        if name.kind == TokenKind.Identifier && !name.line_break && (generic || spells(source, next, "=")) {
            advance(parser, source);
            advance(parser, source);
            let generic_start = parser.type_members.len;
            if generic && (parse_type_parameters(parser, source) < 0 || !spells(source, parser.current, "=")) { return -1; }
            advance(parser, source);
            let start = parser.type_members.len;
            if !parse_type_members(parser, source) || !finish_statement(parser, source) { return -1; }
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
            let start = parser.type_members.len;
            parser.type_members.push(TypeSyntax { kind: TypeSyntaxKind.Object, token: token });
            if !parse_interface_body(parser, source) { return -1; }
            parser.type_members[start].base_end = parser.type_members.len;
            parser.type_members[start].end = parser.type_members.len;
            let alias = parser.local_type_aliases.len;
            parser.local_type_aliases.push(LocalTypeAlias {
                name: name, type_start: start, type_end: parser.type_members.len, generic_start: start,
            });
            return add_statement(parser, Statement { kind: StatementKind.TypeAlias, token: token, child: alias });
        }
    }
    if ambient_enum_follows(source, token) {
        let constant = spells(source, token, "const");
        let keyword = if constant { advance(parser, source); advance(parser, source) }
                      else { advance(parser, source) };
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
            let next = parser.current;
            if !spells(source, next, "function") &&
               !(spells(source, next, "async") && scan_spells(source, next.end, "function")) { return -1; }
            initializer = parse_expression(parser, source, PRECEDENCE_FUNCTION_DECLARATION);
            if initializer < 0 { return -1; }
            function = parser.expressions[initializer];
            if function.kind != ExpressionKind.Arrow || function.alternate < 0 ||
               !spells(source, parser.expressions[function.alternate].token, source[name.start..name.end]) { return -1; }
        }
        parser.expressions[initializer].binding = signatures;
        let binding = parser.locals.len;
        parser.locals.push(LocalDeclaration {
            name: name, type_start: 0, type_end: 0, initializer: initializer, function_binding: true,
        });
        return add_statement(parser, Statement {
            kind: StatementKind.Function, token: function.token, expression: initializer, child: binding, alternate: binding + 1,
        });
    }
    let decorators = if spells(source, token, "@") { parse_decorators(parser, source) } else { -1 };
    if decorators == -2 { return -1; }
    let start_token = parser.current;
    let abstract_class = spells(source, start_token, "abstract") && scan_spells(source, start_token.end, "class");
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
    if spells(source, token, "try") {
        parser.has_flow = true;
        advance(parser, source);
        if !spells(source, parser.current, "{") { return -1; }
        let body = parse_statement(parser, source);
        if body < 0 { return -1; }
        var handler = -1;
        var binding = -1;
        if spells(source, parser.current, "catch") {
            let keyword = advance(parser, source);
            if spells(source, parser.current, "(") {
                advance(parser, source);
                let name = advance(parser, source);
                if name.kind != TokenKind.Identifier { return -1; }
                let start = parser.type_members.len;
                if spells(source, parser.current, ":") {
                    advance(parser, source);
                    if !parse_type_members(parser, source) { return -1; }
                }
                if !spells(source, parser.current, ")") { return -1; }
                let close = advance(parser, source);
                let local = parser.locals.len;
                parser.locals.push(LocalDeclaration {
                    name: name, type_start: start, type_end: parser.type_members.len,
                    initialization_end: close.end,
                    catch_parameter: true, binding_owner: keyword.start,
                });
                binding = add_statement(parser, Statement {
                    kind: StatementKind.Local, token: keyword, child: local, alternate: local + 1,
                });
            }
            if !spells(source, parser.current, "{") { return -1; }
            handler = parse_statement(parser, source);
            if handler < 0 { return -1; }
        }
        var cleanup = -1;
        if spells(source, parser.current, "finally") {
            advance(parser, source);
            if !spells(source, parser.current, "{") { return -1; }
            cleanup = parse_statement(parser, source);
            if cleanup < 0 { return -1; }
        }
        if handler < 0 && cleanup < 0 { return -1; }
        return add_statement(parser, Statement {
            kind: StatementKind.Try, token: token, child: body, alternate: handler,
            catch_binding: binding, finally_body: cleanup,
        });
    }
    if spells(source, token, "{") {
        advance(parser, source);
        let opening_line = parser.consumed_line_breaks;
        let alias_start = parser.local_type_aliases.len;
        var head = -1;
        var tail = -1;
        while !spells(source, parser.current, "}") {
            let child = parse_statement(parser, source);
            if child < 0 { return -1; }
            if head < 0 { head = child; }
            else { parser.statements[tail].next = child; }
            tail = child;
        }
        let close = advance(parser, source);
        for index in alias_start..parser.local_type_aliases.len {
            if parser.local_type_aliases[index].scope_start >= 0 { continue; }
            parser.local_type_aliases[index].scope_start = token.start;
            parser.local_type_aliases[index].scope_end = close.end;
        }
        let multiline = parser.consumed_line_breaks != opening_line;
        return add_statement(parser, Statement {
            kind: StatementKind.Block, token: token, child: head, multiline: multiline, scope_end: close.end,
        });
    }
    if spells(source, token, "if") {
        parser.has_flow = true;
        advance(parser, source);
        if !spells(source, parser.current, "(") { return -1; }
        advance(parser, source);
        let condition = parse_sequence(parser, source);
        if condition < 0 || !spells(source, parser.current, ")") { return -1; }
        advance(parser, source);
        let child = parse_statement(parser, source);
        if child < 0 || parser.statements[child].kind == StatementKind.Local { return -1; }
        var alternate = -1;
        if spells(source, parser.current, "else") {
            advance(parser, source);
            alternate = parse_statement(parser, source);
            if alternate < 0 || parser.statements[alternate].kind == StatementKind.Local { return -1; }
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
        while !spells(source, parser.current, "}") {
            let label = advance(parser, source);
            var test = -1;
            if spells(source, label, "case") {
                test = parse_sequence(parser, source);
                if test < 0 { return -1; }
            } else if !spells(source, label, "default") { return -1; }
            if !spells(source, parser.current, ":") { return -1; }
            advance(parser, source);
            var head = -1;
            var tail = -1;
            while !spells(source, parser.current, "}") && !spells(source, parser.current, "case") &&
                  !spells(source, parser.current, "default") {
                let child = parse_statement(parser, source);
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
        let close = advance(parser, source);
        return add_statement(parser, Statement {
            kind: StatementKind.Switch, token: token, expression: subject, child: first, scope_end: close.end,
        });
    }
    if spells(source, token, "for") { return parse_for(parser, source); }
    if spells(source, token, "while") || spells(source, token, "do") {
        return parse_loop(parser, source);
    }
    if spells(source, token, "break") || spells(source, token, "continue") {
        advance(parser, source);
        let label = if !parser.current.line_break && parser.current.kind == TokenKind.Identifier {
            advance(parser, source).start
        } else { -1 };
        if !finish_statement(parser, source) { return -1; }
        let kind = if spells(source, token, "break") { StatementKind.Break } else { StatementKind.Continue };
        return add_statement(parser, Statement { kind: kind, token: token, jump_label: label });
    }
    if spells(source, token, ";") {
        advance(parser, source);
        return add_statement(parser, Statement { kind: StatementKind.Empty, token: token });
    }
    if spells(source, token, "throw") {
        advance(parser, source);
        if parser.current.line_break { return -1; }
        let expression = parse_sequence(parser, source);
        if expression < 0 || !finish_statement(parser, source) { return -1; }
        return add_statement(parser, Statement {
            kind: StatementKind.Throw, token: token, expression: expression,
        });
    }
    if spells(source, token, "return") {
        advance(parser, source);
        var expression = -1;
        if !parser.current.line_break && !spells(source, parser.current, ";") &&
           !spells(source, parser.current, "}") {
            expression = parse_sequence(parser, source);
            if expression < 0 { return -1; }
        }
        if !finish_statement(parser, source) { return -1; }
        return add_statement(parser, Statement {
            kind: StatementKind.Return, token: token, expression: expression,
        });
    }
    let statement = parse_simple_statement(parser, source, true, false, true);
    if statement < 0 || !finish_statement(parser, source) { return -1; }
    return statement;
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
            if rest && (defaulted || member.right >= 0 || pattern.trailing_comma) { return false; }
            let destination = if defaulted { target.left } else { member.left };
            if !valid_assignment_target(source, expressions, destination) &&
               ((rest && pattern.kind == ExpressionKind.Object) ||
                !valid_assignment_pattern(source, expressions, destination)) { return false; }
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
            if !spells(source, parser.current, ":") { return -1; }
        } else if !rest && key.kind != TokenKind.Identifier && key.kind != TokenKind.String &&
                  key.kind != TokenKind.Number { return -1; }
        var name = key;
        if rest {
            name = advance(parser, source);
        } else if spells(source, parser.current, ":") {
            advance(parser, source);
            name = advance(parser, source);
        }
        var value = -1;
        if !rest && spells(source, name, "{") {
            value = parse_object_binding(parser, source, name, local, mutable, binding_owner);
            if value < 0 { return -1; }
        } else if !rest && spells(source, name, "[") {
            value = parse_array_binding(parser, source, name, local, mutable, binding_owner);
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
        if !spells(source, parser.current, ",") { break; }
        if rest { return -1; }
        advance(parser, source);
        trailing_comma = spells(source, parser.current, "}");
    }
    if !spells(source, parser.current, "}") { return -1; }
    let close = advance(parser, source);
    return add_expression(parser, Expression {
        kind: ExpressionKind.Object, token: open, left: head,
        multiline: multiline || close.line_break, trailing_comma: trailing_comma,
    });
}

fn parse_simple_statement(parser: Parser&, source: const u8[:], allow_local: bool,
                           for_initializer: bool = false, allow_comma: bool = false) -> i64 {
    let token = parser.current;
    let resource = if allow_local { resource_declaration_kind(source, token, for_initializer) } else { ResourceKind.None };
    let variable = spells(source, token, "var");
    let function_scoped = variable && parser.function_variable_scope;
    if allow_local && (resource != ResourceKind.None || spells(source, token, "let") || spells(source, token, "const") ||
       ((for_initializer || function_scoped) && variable)) {
        if function_scoped {
            parser.has_function_variables = true;
            parser.has_flow = true;
        }
        advance(parser, source);
        if resource == ResourceKind.Async { advance(parser, source); }
        if resource != ResourceKind.None { parser.has_resource_syntax = true; }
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
                    if !parse_type_members(parser, source) { return -1; }
                    parser.expressions[pattern].type_start = type_start;
                    parser.expressions[pattern].type_end = parser.type_members.len;
                }
                if for_initializer && variable_iteration_kind(source, parser.current) != StatementKind.For {
                    iteration_pattern = pattern;
                    break;
                }
                if last == first || !spells(source, parser.current, "=") { return -1; }
                advance(parser, source);
                let initializer = parse_expression(parser, source, 1, !for_initializer);
                if initializer < 0 { return -1; }
                parser.locals[first].initializer = initializer;
                parser.locals[first].binding_pattern = pattern;
                for local in first..last {
                    if parser.locals[local].binding_owner != token.start { continue; }
                    parser.locals[local].binding_source = initializer;
                    parser.locals[local].binding_root = pattern;
                    parser.locals[local].initialization_end = parser.current.start;
                }
            } else {
                var binding, valid = parse_variable_binding(parser, source, token, name, false, for_initializer, resource);
                if !valid { return -1; }
                binding.binding_owner = token.start;
                binding.function_scoped = function_scoped;
                parser.locals.push(binding);
            }
            if !spells(source, parser.current, ",") { break; }
            advance(parser, source);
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
                     else { parse_expression(parser, source, 1, !for_initializer) };
    if expression < 0 { return -1; }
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
        return add_statement(parser, Statement {
            kind: StatementKind.Assignment, token: parser.expressions[parsed.left].token,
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
    } else if clause.kind == StatementKind.Expression && clause.next < 0 &&
              (valid_assignment_target(source, parser.expressions, clause.expression) ||
               valid_assignment_pattern(source, parser.expressions, clause.expression)) {
        target = clause.expression;
    } else { return -1; }
    advance(parser, source);
    let iterable = if kind == StatementKind.ForIn { parse_sequence(parser, source) }
                   else { parse_expression(parser, source, 1) };
    if iterable < 0 || !spells(source, parser.current, ")") { return -1; }
    let close = advance(parser, source);
    if initializer >= 0 {
        var pattern = clause.iteration_pattern;
        if pattern < 0 { pattern = parser.locals[clause.child].binding_pattern; }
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
    if body < 0 || parser.statements[body].kind == StatementKind.Local { return -1; }
    return add_statement(parser, Statement {
        kind: kind, token: token, expression: iterable, child: body,
        for_initializer: initializer, loop_statement_start: statement_start,
        loop_expression_start: expression_start, loop_expression_end: parser.expressions.len,
        iteration_target: target, iteration_await: iteration_await, scope_end: parser.current.start,
    });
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
        initializer = parse_for_clause(parser, source, true);
        if initializer < 0 { return -1; }
    }
    let kind = variable_iteration_kind(source, parser.current);
    if initializer >= 0 && kind != StatementKind.For {
        if kind == StatementKind.ForIn && iteration_await != IterationAwait.None { return -1; }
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
    if body < 0 || parser.statements[body].kind == StatementKind.Local { return -1; }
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
    if parser.statements[body].kind == StatementKind.Local { return -1; }
    let kind = if do_while { StatementKind.DoWhile } else { StatementKind.While };
    return add_statement(parser, Statement {
        kind: kind, token: token, expression: condition, child: body,
        loop_statement_start: body_start,
        loop_expression_start: expression_start, loop_expression_end: parser.expressions.len,
    });
}

fn parse_type_parameters(parser: Parser&, source: const u8[:], opening_consumed: bool = false) -> i64 {
    if !opening_consumed { advance(parser, source); }
    var count = 0;
    loop {
        var name = advance(parser, source);
        var constant = false;
        var output = false;
        var input = false;
        while parser.current.kind == TokenKind.Identifier && !spells(source, parser.current, "extends") &&
              (spells(source, name, "const") || spells(source, name, "in") || spells(source, name, "out")) {
            constant = constant || spells(source, name, "const");
            output = output || spells(source, name, "out");
            input = input || spells(source, name, "in");
            name = advance(parser, source);
        }
        if name.kind != TokenKind.Identifier { return -1; }
        let index = parser.type_members.len;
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
    if !type_list_close(parser, source) { return -1; }
    advance(parser, source);
    return count;
}

fn parse_declaration_type_parameters(parser: Parser&, source: const u8[:], declaration: Declaration&) -> bool {
    if !spells(source, parser.current, "<") { return true; }
    declaration.generic_start = parser.type_members.len;
    declaration.generic_count = parse_type_parameters(parser, source);
    if declaration.generic_count < 0 { return false; }
    declaration.generic_end = parser.type_members.len;
    return true;
}

recursive fn parse_return_type(parser: Parser&, source: const u8[:], signature: i64 = -1) -> bool {
    let start = parser.type_members.len;
    if parser.current.kind == TokenKind.Identifier {
        let next = scan(source, parser.current.end);
        let assertion = spells(source, parser.current, "asserts") && next.kind == TokenKind.Identifier &&
                        !next.line_break && !spells(source, next, "is");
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
            if has_type && !parse_type_members(parser, source) { return false; }
            parser.type_members[start].end = parser.type_members.len;
            return true;
        }
    }
    return parse_type_members(parser, source);
}

fn parse_function(parser: Parser&, source: const u8[:], declaration: Declaration&, optional_method: bool = false) -> bool {
    let previous_top_level_await = parser.top_level_await;
    let previous_static_block = parser.class_static_block;
    let previous_new_target = parser.new_target_allowed;
    parser.top_level_await = false;
    parser.class_static_block = false;
    declaration.function_declaration = true;
    if !parse_declaration_type_parameters(parser, source, declaration) { return false; }
    if !spells(source, parser.current, "(") { return false; }
    advance(parser, source);
    declaration.parameter_start = parser.parameters.len;
    declaration.local_start = parser.locals.len;
    let constructor = declaration.class_member && !declaration.static_member &&
                      declaration.accessor == 0 && spells(source, declaration.name, "constructor");
    parser.new_target_allowed = !declaration.class_member || constructor;
    while !spells(source, parser.current, ")") {
        let decorators = if spells(source, parser.current, "@") { parse_decorators(parser, source) } else { -1 };
        if decorators == -2 { return false; }
        let rest = spells(source, parser.current, "...");
        let rest_start = if rest { advance(parser, source).start } else { -1 };
        var name = advance(parser, source);
        var property = false;
        let modifier_start = name.start;
        var override_start = -1;
        while constructor && parser.current.kind == TokenKind.Identifier &&
              (spells(source, name, "public") || spells(source, name, "private") ||
               spells(source, name, "protected") || spells(source, name, "readonly") ||
               spells(source, name, "override")) {
            property = true;
            if spells(source, name, "override") { override_start = modifier_start; }
            name = advance(parser, source);
        }
        if property && rest { return false; }
        let binding_start = parser.locals.len;
        var pattern = -1;
        if spells(source, name, "{") {
            pattern = parse_object_binding(parser, source, name, true, true, name.start);
            if pattern < 0 { return false; }
        } else if spells(source, name, "[") {
            pattern = parse_array_binding(parser, source, name, true, true, name.start);
            if pattern < 0 { return false; }
        } else if name.kind != TokenKind.Identifier { return false; }
        let binding_end = parser.locals.len;
        let optional = spells(source, parser.current, "?");
        if rest && optional { return false; }
        if optional { advance(parser, source); }
        let start = parser.type_members.len;
        if spells(source, parser.current, ":") {
            advance(parser, source);
            if !parse_type_members(parser, source) { return false; }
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
            if optional || rest || declaration.ambient { return false; }
            advance(parser, source);
            default_value = parse_expression(parser, source, 1);
            if default_value < 0 { return false; }
        }
        parser.parameters.push(Parameter {
            name: name, type_start: start, type_end: end, optional: optional, default_value: default_value,
            binding: pattern, binding_start: binding_start, binding_end: binding_end, rest: rest, rest_start: rest_start,
            property: property, property_start: if property { modifier_start } else { -1 },
            override_start: override_start, decorators: decorators,
        });
        if !optional && !rest && default_value < 0 {
            declaration.minimum_arguments = parser.parameters.len - declaration.parameter_start;
        }
        declaration.rest_parameter = rest;
        if !spells(source, parser.current, ",") { break; }
        if rest { return false; }
        advance(parser, source);
    }
    declaration.parameter_end = parser.parameters.len;
    if !spells(source, parser.current, ")") { return false; }
    advance(parser, source);
    declaration.type_start = parser.type_members.len;
    if spells(source, parser.current, ":") {
        advance(parser, source);
        if !parse_return_type(parser, source) { return false; }
    }
    declaration.type_end = parser.type_members.len;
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
    if declaration.ambient {
        parser.top_level_await = previous_top_level_await;
        parser.class_static_block = previous_static_block;
        parser.new_target_allowed = previous_new_target;
        if spells(source, parser.current, ";") {
            advance(parser, source);
            return true;
        }
        return parser.current.kind == TokenKind.End || parser.current.line_break ||
               ((declaration.class_member || parser.global_augmentation || parser.namespace_body) &&
                spells(source, parser.current, "}"));
    }
    if !spells(source, parser.current, "{") { return false; }
    let previous_await = parser.await_allowed;
    let previous_yield = parser.yield_allowed;
    parser.await_allowed = declaration.async_function;
    parser.yield_allowed = declaration.generator;
    declaration.body = parse_function_body(parser, source);
    parser.await_allowed = previous_await;
    parser.yield_allowed = previous_yield;
    parser.top_level_await = previous_top_level_await;
    parser.class_static_block = previous_static_block;
    parser.new_target_allowed = previous_new_target;
    declaration.local_end = parser.locals.len;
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
            binding: parameter.binding, rest: parameter.rest, rest_start: parameter.rest_start,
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

recursive fn parse_class(parser: Parser&, source: const u8[:], declaration: Declaration&,
                         ambient_syntax: bool = false) -> bool {
    declaration.class_declaration = true;
    if !parse_declaration_type_parameters(parser, source, declaration) { return false; }
    declaration.type_start = parser.type_members.len;
    if spells(source, parser.current, "extends") {
        advance(parser, source);
        declaration.local_start = parser.locals.len;
        declaration.initializer = parse_expression(parser, source, PRECEDENCE_UNARY);
        declaration.local_end = parser.locals.len;
        if declaration.initializer < 0 { return false; }
        if spells(source, parser.current, "<") {
            let first = parser.type_members.len;
            if parse_generic_type_arguments(parser, source, -1) < 0 { return false; }
            let base .= parser.expressions[declaration.initializer];
            if base.kind == ExpressionKind.Leaf || base.kind == ExpressionKind.Property {
                parser.expressions[declaration.initializer].type_start = first;
                parser.expressions[declaration.initializer].type_end = parser.type_members.len;
            }
        }
    }
    if spells(source, parser.current, "implements") {
        advance(parser, source);
        loop {
            if !parse_type_members(parser, source) { return false; }
            if !spells(source, parser.current, ",") { break; }
            advance(parser, source);
        }
    }
    declaration.type_end = parser.type_members.len;
    if !spells(source, parser.current, "{") { return false; }
    advance(parser, source);
    while !spells(source, parser.current, "}") {
        if spells(source, parser.current, ";") {
            advance(parser, source);
            continue;
        }
        let decorators = if spells(source, parser.current, "@") { parse_decorators(parser, source) } else { -1 };
        if decorators == -2 { return false; }
        var name = advance(parser, source);
        let statement_start = name.start;
        var static_member = false;
        var override_member = false;
        var async_function = false;
        var readonly_member = false;
        var auto_accessor = false;
        var declare_member = false;
        var abstract_start = -1;
        while (class_modifier(source, name) || spells(source, name, "accessor") || spells(source, name, "declare")) &&
              (parser.current.kind == TokenKind.Identifier || parser.current.kind == TokenKind.String ||
               parser.current.kind == TokenKind.Number || spells(source, parser.current, "[") ||
               spells(source, parser.current, "*")) {
            if parser.current.line_break &&
               (spells(source, name, "async") || spells(source, name, "accessor") || spells(source, name, "declare")) { break; }
            static_member = static_member || spells(source, name, "static");
            override_member = override_member || spells(source, name, "override");
            async_function = async_function || spells(source, name, "async");
            readonly_member = readonly_member || spells(source, name, "readonly");
            auto_accessor = auto_accessor || spells(source, name, "accessor");
            declare_member = declare_member || spells(source, name, "declare");
            if spells(source, name, "abstract") { abstract_start = name.start; }
            name = advance(parser, source);
        }
        if auto_accessor { parser.has_decorator_syntax = true; }
        let generator = spells(source, name, "*");
        if generator { name = advance(parser, source); }
        var accessor: u8 = 0;
        if (parser.current.kind == TokenKind.Identifier || parser.current.kind == TokenKind.String ||
             parser.current.kind == TokenKind.Number || spells(source, parser.current, "[")) &&
           (spells(source, name, "get") || spells(source, name, "set")) {
            accessor = if spells(source, name, "get") { 'g' } else { 's' };
            name = advance(parser, source);
        }
        var computed_key = -1;
        if spells(source, name, "[") {
            let parameter = parser.current;
            if parameter.kind == TokenKind.Identifier && scan_spells(source, parameter.end, ":") {
                if decorators >= 0 || auto_accessor { return false; }
                let index = parser.type_members.len;
                parser.type_members.push(TypeSyntax {
                    kind: TypeSyntaxKind.IndexSignature, token: parameter,
                    readonly_property: readonly_member, static_index: static_member,
                    index_signature_start: statement_start, argument_end: declaration.class_index_start,
                });
                advance(parser, source);
                advance(parser, source);
                if !parse_type_members(parser, source) || !spells(source, parser.current, "]") { return false; }
                parser.type_members[index].base_end = parser.type_members.len;
                parser.type_members[index].arguments = parser.type_members.len - index - 1;
                advance(parser, source);
                if !spells(source, parser.current, ":") { return false; }
                advance(parser, source);
                if !parse_type_members(parser, source) || !finish_statement(parser, source) { return false; }
                parser.type_members[index].end = parser.type_members.len;
                declaration.class_index_start = index;
                continue;
            }
            computed_key = parse_expression(parser, source, 1);
            if computed_key < 0 || !spells(source, parser.current, "]") { return false; }
            advance(parser, source);
        } else if name.kind != TokenKind.Identifier && name.kind != TokenKind.String && name.kind != TokenKind.Number {
            return false;
        }
        let marker = parser.type_members.len;
        if ambient_syntax { parser.type_members.push(TypeSyntax { kind: TypeSyntaxKind.AmbientClassMember, token: name }); }
        let start = parser.type_members.len;
        let static_block = spells(source, name, "static") && spells(source, parser.current, "{");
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
            let optional = !parser.current.line_break && spells(source, parser.current, "?");
            if optional { advance(parser, source); }
            if spells(source, parser.current, "(") || spells(source, parser.current, "<") {
                if !parse_function(parser, source, member, optional) { return false; }
            } else {
                if generator { return false; }
                member.local_start = parser.locals.len;
                if !parser.current.line_break && spells(source, parser.current, "!") {
                    member.assignment_assertion = advance(parser, source).start;
                }
                if spells(source, parser.current, ":") {
                    advance(parser, source);
                    if !parse_type_members(parser, source) { return false; }
                    member.type_end = parser.type_members.len;
                }
                if spells(source, parser.current, "=") {
                    advance(parser, source);
                    let new_target_allowed = parser.new_target_allowed;
                    parser.new_target_allowed = false;
                    member.initializer = parse_expression(parser, source, 1);
                    parser.new_target_allowed = new_target_allowed;
                    if member.initializer < 0 { return false; }
                }
                member.local_end = parser.locals.len;
                if !finish_statement(parser, source) { return false; }
            }
        }
        if ambient_syntax {
            parser.type_members[marker].arguments = member.generic_count;
            parser.type_members[marker].end = parser.type_members.len;
            if member.static_member && member.computed_key < 0 && !member.static_block && member.accessor != 's' {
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
                    parser.type_members[marker].ambient_static = true;
                    // Callable class markers refer to the declaration parameter arena.
                    if member.function_declaration && member.accessor == 0 {
                        parser.type_members[marker].base_end = member.parameter_start;
                        parser.type_members[marker].argument_end = member.parameter_end;
                    } else {
                        parser.type_members[marker].base_end = -1;
                        parser.type_members[marker].argument_end = member.type_start;
                    }
                }
            }
        }
        if member.generic_count == 0 {
            member.generic_start = declaration.generic_start;
            member.generic_end = declaration.generic_end;
        }
        if generator && declaration.local_class && member.body >= 0 {
            member.method_body = method_function_expression(parser, member);
        }
        parser.class_members.push(member);
        declaration.class_member_count += 1;
    }
    advance(parser, source);
    return true;
}

fn parse_import_type_options(parser: Parser&, source: const u8[:]) -> i64 {
    advance(parser, source);
    if spells(source, parser.current, ")") { return 0; }
    if !spells(source, parser.current, "{") { return -1; }
    advance(parser, source);
    let attributes = advance(parser, source);
    if object_member_name(source, attributes) != "with" || !spells(source, parser.current, ":") { return -1; }
    advance(parser, source);
    if !spells(source, parser.current, "{") { return -1; }
    advance(parser, source);
    let key = advance(parser, source);
    if object_member_name(source, key) != "resolution-mode" || !spells(source, parser.current, ":") { return -1; }
    advance(parser, source);
    let value = advance(parser, source);
    if value.kind != TokenKind.String { return -1; }
    let mode = object_member_name(source, value);
    if mode != "require" && mode != "import" { return -1; }
    if spells(source, parser.current, ",") { advance(parser, source); }
    if !spells(source, parser.current, "}") { return -1; }
    advance(parser, source);
    if spells(source, parser.current, ",") { advance(parser, source); }
    if !spells(source, parser.current, "}") { return -1; }
    advance(parser, source);
    if spells(source, parser.current, ",") { advance(parser, source); }
    return if mode == "require" { 1 } else { 0 };
}

fn parse_import_attributes(parser: Parser&, source: const u8[:]) -> bool {
    advance(parser, source);
    if !spells(source, parser.current, "{") { return false; }
    advance(parser, source);
    while !spells(source, parser.current, "}") {
        let key = advance(parser, source);
        if key.kind != TokenKind.Identifier && key.kind != TokenKind.String { return false; }
        if !spells(source, parser.current, ":") { return false; }
        advance(parser, source);
        if advance(parser, source).kind != TokenKind.String { return false; }
        if !spells(source, parser.current, ",") { break; }
        advance(parser, source);
    }
    if !spells(source, parser.current, "}") { return false; }
    advance(parser, source);
    return true;
}

fn parse_require_specifier(parser: Parser&, source: const u8[:]) -> Token, bool {
    let require = advance(parser, source);
    if !spells(source, require, "require") || !spells(source, parser.current, "(") { return require, false; }
    advance(parser, source);
    let specifier = advance(parser, source);
    if specifier.kind != TokenKind.String || !spells(source, parser.current, ")") { return specifier, false; }
    advance(parser, source);
    return specifier, true;
}

fn parse_qualified_reference(parser: Parser&, source: const u8[:]) -> bool {
    loop {
        let part = advance(parser, source);
        if part.kind != TokenKind.Identifier { return false; }
        let end = parser.type_members.len + 1;
        parser.type_members.push(TypeSyntax { kind: TypeSyntaxKind.QueryProperty, token: part, base_end: end, end: end });
        if !spells(source, parser.current, ".") { break; }
        advance(parser, source);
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
    if !valid || !finish_statement(parser, source) { return false; }
    let index = parser.type_members.len;
    parser.type_members.push(TypeSyntax {
        kind: TypeSyntaxKind.AmbientImportEquals, token: binding, base_end: index + 2, end: index + 2,
        arguments: if type_only { 1 } else { 0 }, ambient_exported: exported,
    });
    parser.type_members.push(TypeSyntax { kind: TypeSyntaxKind.ImportSpecifier, token: module });
    return true;
}

fn parse_specifiers(parser: Parser&, source: const u8[:], type_only: bool, importing: bool = false) -> bool, bool {
    var trailing_comma = false;
    while !spells(source, parser.current, "}") {
        var local = advance(parser, source);
        let start = local.start;
        var specifier_type_only = type_only;
        if !type_only && spells(source, local, "type") &&
           ((parser.current.kind == TokenKind.Identifier && !spells(source, parser.current, "as")) ||
            parser.current.kind == TokenKind.String) {
            specifier_type_only = true;
            local = advance(parser, source);
        }
        if local.kind != TokenKind.Identifier && local.kind != TokenKind.String { return false, false; }
        var public_name = local;
        if spells(source, parser.current, "as") {
            advance(parser, source);
            public_name = advance(parser, source);
            if public_name.kind != TokenKind.Identifier && (importing || public_name.kind != TokenKind.String) {
                return false, false;
            }
        } else if importing && local.kind == TokenKind.String {
            return false, false;
        }
        parser.export_specifiers.push(ExportSpecifier {
            start: start, local: local, public_name: public_name, type_only: specifier_type_only,
        });
        if !spells(source, parser.current, ",") { break; }
        advance(parser, source);
        trailing_comma = spells(source, parser.current, "}");
    }
    if !spells(source, parser.current, "}") { return false, false; }
    advance(parser, source);
    return true, trailing_comma;
}

fn ambient_export_list_follows(token: Token, source: const u8[:]) -> bool {
    return spells(source, token, "{") || (spells(source, token, "type") && scan_spells(source, token.end, "{"));
}

fn parse_ambient_export_list(parser: Parser&, source: const u8[:], keyword: Token, nested: bool = false) -> bool {
    let type_only = spells(source, parser.current, "type");
    if type_only { advance(parser, source); }
    advance(parser, source);
    let start = parser.export_specifiers.len;
    let valid, _ = parse_specifiers(parser, source, type_only);
    if !valid { return false; }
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

fn parse_import_clause(parser: Parser&, source: const u8[:], first: Token, type_only: bool) -> Token, bool, bool {
    var binding = first;
    var has_named = spells(source, binding, "{");
    if !has_named && !spells(source, binding, "*") {
        if binding.kind != TokenKind.Identifier { return binding, false, false; }
        parser.export_specifiers.push(ExportSpecifier {
            start: binding.start, local: binding, public_name: binding,
            type_only: type_only, default_import: true,
        });
        if spells(source, parser.current, ",") {
            if type_only { return binding, false, false; }
            advance(parser, source);
            binding = advance(parser, source);
            has_named = spells(source, binding, "{");
            if !has_named && !spells(source, binding, "*") { return binding, false, false; }
        }
    }
    if spells(source, binding, "*") {
        if !spells(source, parser.current, "as") { return binding, false, false; }
        advance(parser, source);
        let local = advance(parser, source);
        if local.kind != TokenKind.Identifier { return local, false, false; }
        parser.export_specifiers.push(ExportSpecifier {
            start: binding.start, local: binding, public_name: local,
            type_only: type_only, namespace_specifier: true,
        });
    }
    var comma = false;
    if has_named {
        let valid, trailing_comma = parse_specifiers(parser, source, type_only, true);
        if !valid { return binding, false, false; }
        comma = trailing_comma;
    }
    if !spells(source, parser.current, "from") { return binding, false, false; }
    advance(parser, source);
    let module = advance(parser, source);
    return module, module.kind == TokenKind.String, comma;
}

fn parse_ambient_module_import(parser: Parser&, source: const u8[:], keyword: Token, type_only: bool) -> bool {
    let start = parser.export_specifiers.len;
    let first = advance(parser, source);
    var module = first;
    if first.kind != TokenKind.String {
        let specifier, valid, _ = parse_import_clause(parser, source, first, type_only);
        if !valid { return false; }
        module = specifier;
    }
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

fn parse_ambient_export_assignment(parser: Parser&, source: const u8[:]) -> bool {
    let equals = advance(parser, source);
    return parse_ambient_qualified_reference(parser, source, TypeSyntax {
        kind: TypeSyntaxKind.AmbientExportAssignment, token: equals,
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

fn parse_enum(parser: Parser&, source: const u8[:], declaration: Declaration&) -> bool {
    if declaration.name.kind != TokenKind.Identifier || !spells(source, parser.current, "{") { return false; }
    advance(parser, source);
    declaration.enum_declaration = true;
    var tail = -1;
    while !spells(source, parser.current, "}") {
        let name = advance(parser, source);
        if name.kind != TokenKind.Identifier && name.kind != TokenKind.String && name.kind != TokenKind.Number {
            return false;
        }
        var initializer = -1;
        if spells(source, parser.current, "=") {
            advance(parser, source);
            initializer = parse_expression(parser, source, 1, false);
            if initializer < 0 { return false; }
        }
        let index = add_expression(parser, Expression { kind: ExpressionKind.EnumMember, token: name, left: initializer });
        if tail < 0 { declaration.member_start = index; }
        else { parser.expressions[tail].right = index; }
        tail = index;
        if !spells(source, parser.current, ",") { break; }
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

fn parse_declaration(parser: Parser&, source: const u8[:]) -> Declaration, bool {
    let statement_start = parser.current.start;
    let starts_statement = !parser.continuing_list;
    var decorators = if starts_statement && spells(source, parser.current, "@") {
        parse_decorators(parser, source)
    } else { -1 };
    let first = parser.current;
    let abstract_class = spells(source, first, "abstract") && scan_spells(source, first.end, "class");
    var type_alias = false;
    if spells(source, first, "type") {
        let name = scan(source, first.end);
        type_alias = name.kind == TokenKind.Identifier && !name.line_break;
    }
    var starts_async = false;
    if spells(source, first, "async") {
        let next = scan(source, first.end);
        starts_async = !next.line_break && spells(source, next, "function");
    }
    var import_declaration = false;
    if starts_statement && spells(source, first, "import") {
        let next = scan(source, first.end);
        import_declaration = !spells(source, next, "(") && !spells(source, next, ".");
    }
    // Some declaration bundles preserve a string directive from the original source.
    let ambient_string = parser.declaration_file && first.kind == TokenKind.String;
    if starts_statement && decorators == -1 && (ambient_string || (!parser.declaration_file && !parser.ambient_namespace)) &&
       !spells(source, first, "export") && !import_declaration &&
       !spells(source, first, "declare") && !spells(source, first, "function") && !starts_async &&
       !type_alias && !spells(source, first, "interface") && !spells(source, first, "class") && !abstract_class &&
       !spells(source, first, "const") && !spells(source, first, "enum") &&
       !spells(source, first, "let") && !spells(source, first, "var") &&
       resource_declaration_kind(source, first) == ResourceKind.None {
        let local_start = parser.locals.len;
        let body = parse_statement(parser, source);
        let statement = Declaration {
            keyword: first, name: first, type_start: 0, type_end: 0, alias: false,
            exported: false, export_list: false, module_import: false,
            statement_start: statement_start, starts_statement: true, ends_statement: true,
            initializer: -1, executable_statement: true, body: body,
            local_start: local_start, local_end: parser.locals.len,
        };
        return statement, body >= 0;
    }
    if starts_statement {
        parser.list_exported = spells(source, parser.current, "export");
        if parser.list_exported { advance(parser, source); }
        if decorators != -2 && spells(source, parser.current, "@") {
            decorators = parse_decorators(parser, source, decorators);
        }
        let explicit_declare = spells(source, parser.current, "declare");
        if explicit_declare { advance(parser, source); }
        parser.list_ambient = explicit_declare || parser.declaration_file || parser.global_augmentation || parser.ambient_namespace;
        parser.list_resource = resource_declaration_kind(source, parser.current);
        if parser.list_resource == ResourceKind.Async { advance(parser, source); }
        if parser.list_resource != ResourceKind.None { parser.has_resource_syntax = true; }
        parser.list_keyword = advance(parser, source);
    }
    var keyword = parser.list_keyword;
    let const_enum = spells(source, keyword, "const") && spells(source, parser.current, "enum");
    if const_enum { keyword = advance(parser, source); }
    let abstract_start = if spells(source, keyword, "abstract") && spells(source, parser.current, "class") {
        let offset = keyword.start;
        keyword = advance(parser, source);
        offset
    } else { -1 };
    var async_function = false;
    if spells(source, keyword, "async") && !parser.current.line_break &&
       spells(source, parser.current, "function") {
        async_function = true;
        keyword = advance(parser, source);
    }
    let generator = spells(source, keyword, "function") && spells(source, parser.current, "*");
    if generator { advance(parser, source); }
    if parser.list_exported && spells(source, keyword, "default") && decorators != -2 &&
       spells(source, parser.current, "@") {
        decorators = parse_decorators(parser, source, decorators);
    }
    let name = advance(parser, source);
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
    declaration.statement_start = statement_start;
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
                if public_name.kind != TokenKind.Identifier && public_name.kind != TokenKind.String { return declaration, false; }
                declaration.star_export = false;
                parser.export_specifiers.push(ExportSpecifier {
                    start: star.start, local: star, public_name: public_name,
                    type_only: spells(source, keyword, "type"), namespace_specifier: true,
                });
            }
            if !spells(source, parser.current, "from") { return declaration, false; }
        } else {
            if spells(source, keyword, "{") {
                // The declaration header consumed the first token after the brace.
                parser.current = name;
            }
            let valid, trailing_comma = parse_specifiers(parser, source, spells(source, keyword, "type"));
            if !valid { return declaration, false; }
            declaration.export_trailing_comma = trailing_comma;
        }
        declaration.export_end = parser.export_specifiers.len;
        if spells(source, parser.current, "from") {
            advance(parser, source);
            declaration.reexport = true;
            declaration.type_only_reference = spells(source, keyword, "type");
            declaration.name = advance(parser, source);
            if declaration.name.kind != TokenKind.String { return declaration, false; }
        }
    } else if declaration.ambient && !declaration.exported &&
              spells(source, keyword, "module") && name.kind == TokenKind.String {
        declaration.ambient_module = true;
        if spells(source, parser.current, "{") {
            declaration.ambient_module_body = true;
            advance(parser, source);
            let binding_start = parser.locals.len;
            declaration.export_start = parser.export_specifiers.len;
            var default_name = name;
            while !spells(source, parser.current, "}") {
                if spells(source, parser.current, ";") {
                    advance(parser, source);
                    continue;
                }
                if spells(source, parser.current, "import") {
                    if !parse_ambient_import(parser, source, false) { return declaration, false; }
                    continue;
                }
                let exported = spells(source, parser.current, "export");
                if exported {
                    let keyword = advance(parser, source);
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
                        if !parse_ambient_export_assignment(parser, source) { return declaration, false; }
                        continue;
                    }
                    if spells(source, parser.current, "default") {
                        if declaration.ambient_default { return declaration, false; }
                        let default_keyword = advance(parser, source);
                        if spells(source, parser.current, "function") {
                            let member = parser.type_members.len;
                            if !parse_ambient_function(parser, source, default_keyword.start) { return declaration, false; }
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
                   spells(source, parser.current, "var") {
                    if !parse_ambient_variable(parser, source, true) { return declaration, false; }
                    parser.type_members[member].ambient_exported = exported;
                    continue;
                }
                if spells(source, parser.current, "global") && scan_spells(source, parser.current.end, "{") {
                    if !parse_ambient_module_namespace(parser, source, true) { return declaration, false; }
                    continue;
                }
                if spells(source, parser.current, "namespace") || spells(source, parser.current, "module") {
                    advance(parser, source);
                    if !parse_ambient_module_namespace(parser, source) { return declaration, false; }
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
    } else if spells(source, keyword, "interface") && name.kind == TokenKind.Identifier {
        declaration.interface_type = true;
        declaration.alias = true;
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
            if declaration.generator { advance(parser, source); }
            if parser.current.kind == TokenKind.Identifier {
                declaration.name = advance(parser, source);
            } else {
                declaration.name = keyword;
                declaration.anonymous = true;
            }
            let valid = parse_function(parser, source, declaration);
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
        let type_modifier = spells(source, name, "type") && after_binding.kind == TokenKind.Identifier &&
                            !spells(source, after_binding, "from");
        let binding = if type_modifier { after_binding } else { name };
        let equals = if type_modifier { scan(source, binding.end) } else { after_binding };
        if binding.kind == TokenKind.Identifier && spells(source, equals, "=") {
            if type_modifier { advance(parser, source); }
            advance(parser, source);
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
                declaration.name = specifier;
            } else {
                declaration.import_equals = false;
                declaration.qualified_import = true;
                declaration.name = binding;
                declaration.type_start = parser.type_members.len;
                if !parse_qualified_reference(parser, source) { return declaration, false; }
                declaration.type_end = parser.type_members.len;
            }
        } else if declaration.exported {
            return declaration, false;
        } else if name.kind != TokenKind.String {
            let type_only = spells(source, name, "type") && !spells(source, parser.current, "from") &&
                            !spells(source, parser.current, ",");
            let binding = if type_only { advance(parser, source) } else { name };
            declaration.named_import = true;
            declaration.type_only_reference = type_only;
            declaration.export_start = parser.export_specifiers.len;
            let module, valid, trailing_comma = parse_import_clause(parser, source, binding, type_only);
            if !valid { return declaration, false; }
            declaration.export_trailing_comma = trailing_comma;
            declaration.export_end = parser.export_specifiers.len;
            declaration.name = module;
        }
    } else if !declaration.ambient &&
              (spells(source, keyword, "const") || spells(source, keyword, "let") || spells(source, keyword, "var")) &&
              (spells(source, name, "{") || spells(source, name, "[")) {
        declaration.local_start = parser.locals.len;
        let pattern = if spells(source, name, "{") { parse_object_binding(parser, source, name, false, false) }
                      else { parse_array_binding(parser, source, name, false, false) };
        if pattern < 0 { return declaration, false; }
        declaration.binding_pattern = pattern;
        if spells(source, parser.current, ":") {
            advance(parser, source);
            if !parse_type_members(parser, source) { return declaration, false; }
            declaration.type_end = parser.type_members.len;
        }
        if !spells(source, parser.current, "=") { return declaration, false; }
        advance(parser, source);
        declaration.initializer = parse_expression(parser, source, 1);
        if declaration.initializer < 0 { return declaration, false; }
        declaration.local_end = parser.locals.len;
        collect_binding_declarations(parser, declaration, pattern);
        if spells(source, parser.current, ",") {
            advance(parser, source);
            parser.continuing_list = true;
            declaration.ends_statement = false;
            return declaration, true;
        }
    } else if name.kind != TokenKind.Identifier {
        return declaration, false;
    } else if spells(source, keyword, "enum") {
        let valid = parse_enum(parser, source, declaration);
        return declaration, valid;
    } else if spells(source, keyword, "class") {
        let valid = parse_class(parser, source, declaration);
        return declaration, valid;
    } else if spells(source, keyword, "function") {
        if !starts_statement { return declaration, false; }
        let valid = parse_function(parser, source, declaration);
        return declaration, valid;
    } else if declaration.alias {
        if !parse_declaration_type_parameters(parser, source, declaration) { return declaration, false; }
        declaration.type_start = parser.type_members.len;
        if !spells(source, parser.current, "=") { return declaration, false; }
        advance(parser, source);
        if !parse_type_members(parser, source) { return declaration, false; }
        declaration.type_end = parser.type_members.len;
    } else {
        if declaration.resource == ResourceKind.None && !spells(source, keyword, "const") && !spells(source, keyword, "let") &&
           !spells(source, keyword, "var") { return declaration, false; }
        declaration.local_start = parser.locals.len;
        let binding, valid = parse_variable_binding(parser, source, keyword, name, declaration.ambient, false, declaration.resource);
        declaration.local_end = parser.locals.len;
        if !valid { return declaration, false; }
        declaration.type_start = binding.type_start;
        declaration.type_end = binding.type_end;
        declaration.initializer = binding.initializer;
        declaration.bare_variable = binding.bare_variable;
        declaration.assignment_assertion = binding.assignment_assertion;
        if spells(source, parser.current, ",") {
            advance(parser, source);
            parser.continuing_list = true;
            declaration.ends_statement = false;
            return declaration, true;
        }
    }
    if (declaration.module_import || declaration.reexport) &&
       (spells(source, parser.current, "with") || spells(source, parser.current, "assert")) {
        declaration.import_attributes = parser.current.start;
        if !parse_import_attributes(parser, source) { return declaration, false; }
    }
    if spells(source, parser.current, ";") {
        advance(parser, source);
    } else if parser.current.kind != TokenKind.End && !parser.current.line_break &&
              !((parser.global_augmentation || parser.namespace_body) && spells(source, parser.current, "}")) {
        return declaration, false;
    }
    parser.continuing_list = false;
    return declaration, true;
}
