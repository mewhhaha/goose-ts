// Members of the boxed primitive interfaces, including the legacy HTML
// string methods. Object.prototype is common to all four interfaces.
let STRING_MEMBERS = "anchor at big blink bold charAt charCodeAt codePointAt concat endsWith fixed fontcolor fontsize includes indexOf isWellFormed italics lastIndexOf length link localeCompare match matchAll normalize padEnd padStart repeat replace replaceAll search slice small split startsWith strike sub substr substring sup toLocaleLowerCase toLocaleUpperCase toLowerCase toUpperCase toWellFormed trim trimEnd trimLeft trimRight trimStart";
let NUMBER_MEMBERS = "toExponential toFixed toPrecision";
let ARRAY_MEMBERS = "at concat copyWithin entries every fill filter find findIndex findLast findLastIndex flat flatMap forEach includes indexOf join keys lastIndexOf length map pop push reduce reduceRight reverse shift slice some sort splice toReversed toSorted toSpliced unshift values with";
let DATE_MEMBERS = "getDate getDay getFullYear getHours getMilliseconds getMinutes getMonth getSeconds getTime getTimezoneOffset getUTCDate getUTCDay getUTCFullYear getUTCHours getUTCMilliseconds getUTCMinutes getUTCMonth getUTCSeconds setDate setFullYear setHours setMilliseconds setMinutes setMonth setSeconds setTime setUTCDate setUTCFullYear setUTCHours setUTCMilliseconds setUTCMinutes setUTCMonth setUTCSeconds toDateString toISOString toJSON toLocaleDateString toLocaleTimeString toTimeString toUTCString";

fn report_library_member(message: Diagnostics&, path: const u8[:], position: DiagnosticPosition,
                         name: const u8[:], receiver: const u8[:], library: const u8[:]) {
    append_diagnostic_position(message, path, position);
    message.text.append("TS2550: Property '");
    message.text.append(name);
    message.text.append("' does not exist on type '");
    message.text.append(receiver);
    message.text.append("'. Do you need to change your target library? Try changing the 'lib' compiler option to '");
    message.text.append(library);
    message.text.append("' or later.\n");
}

fn array_member_library(name: const u8[:]) -> i64, const u8[:] {
    if name == "includes" { return LIB_ARRAY_INCLUDES, "es2016"; }
    if name == "flat" || name == "flatMap" { return LIB_ARRAY_FLAT, "es2019"; }
    if name == "at" { return LIB_ARRAY_AT, "es2022"; }
    if name == "findLast" || name == "findLastIndex" || name == "toSorted" ||
       name == "toReversed" || name == "with" || name == "toSpliced" { return LIB_ARRAY_COPY, "es2023"; }
    return 0, "";
}

fn string_member_library(name: const u8[:]) -> i64, const u8[:] {
    if contains_sorted_name("codePointAt endsWith includes normalize repeat startsWith", name) { return LIB_ES2015_CORE, "es2015"; }
    if name == "padStart" || name == "padEnd" { return LIB_STRING_PAD, "es2017"; }
    if name == "trimStart" || name == "trimEnd" || name == "trimLeft" || name == "trimRight" { return LIB_STRING_TRIM, "es2019"; }
    if name == "matchAll" { return LIB_STRING_MATCH_ALL, "es2020"; }
    if name == "replaceAll" { return LIB_STRING_REPLACE_ALL, "es2021"; }
    if name == "at" { return LIB_STRING_AT, "es2022"; }
    if name == "isWellFormed" || name == "toWellFormed" { return LIB_STRING_WELL_FORMED, "es2024"; }
    return 0, "";
}

fn check_object_instance_member(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                                receiver: i64, initial: i64, token: Token) {
    let expressions = checker.expressions;
    let root = ungroup(expressions, receiver);
    var target = initial;
    if target < 0 && expressions[root].kind == ExpressionKind.Leaf {
        target = prior_variable_initializer(checker, source, expressions, owner, root, token.start, false);
    }
    let value .= expressions[if target < 0 { root } else { ungroup(expressions, target) }];
    // Calling Object without new has an any return type.
    if !value.construct && !(value.kind == ExpressionKind.Property && spells(source, value.token, "prototype")) { return; }
    if !standard_static_receiver(checker, source, checker.declarations, expressions, owner,
                                 ungroup(expressions, value.left), "Object") ||
       contains(checker.interface_heads, "Object") || global_binding(checker, "Object").has_type ||
       !unrefined_object_receiver(checker, source, checker.declarations, expressions, owner, receiver) { return; }
    let name = source[token.start..token.end];
    if object_prototype_property(name) { return; }
    seek_diagnostic(checker, source, token.start);
    report_missing_property(checker.diagnostics, path, checker.position, name, "Object",
        primitive_suggestion(name, "constructor hasOwnProperty isPrototypeOf propertyIsEnumerable toLocaleString toString valueOf"));
    checker.failed = true;
}

fn check_buffer_member(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                       receiver: i64, token: Token) {
    let name = source[token.start..token.end];
    if object_prototype_property(name) || name == "byteLength" || name == "slice" { return; }
    let span = typed_array_buffer_argument(checker, source, checker.expressions, owner, receiver, true);
    let buffer = source[span.start..span.end];
    if (buffer != "ArrayBuffer" && buffer != "SharedArrayBuffer") ||
       contains(checker.interface_heads, buffer) || global_binding(checker, buffer).has_type ||
       !unrefined_object_receiver(checker, source, checker.declarations, checker.expressions, owner, receiver) { return; }
    let shared = buffer == "SharedArrayBuffer";
    let modern = (checker.libraries & (if shared { LIB_GROWABLE_BUFFER } else { LIB_RESIZABLE_BUFFER })) != 0;
    let members = if shared { "byteLength grow growable maxByteLength slice" }
                  else { "byteLength detached maxByteLength resizable resize slice transfer transferToFixedLength" };
    if contains_sorted_name(members, name) {
        if modern { return; }
        seek_diagnostic(checker, source, token.start);
        report_library_member(checker.diagnostics, path, checker.position, name, buffer, "es2024");
    } else {
        seek_diagnostic(checker, source, token.start);
        report_missing_property(checker.diagnostics, path, checker.position, name, buffer,
                                primitive_suggestion(name, if modern { members } else { "byteLength slice" }));
    }
    checker.failed = true;
}

fn regexp_library_receiver(checker: Checker&, source: const u8[:], owner: i64, receiver: i64) -> bool {
    let expressions = checker.expressions;
    if builtin_instance_receiver(checker, source, checker.declarations, expressions, owner, receiver, "RegExp") { return true; }
    // Both RegExp(pattern) and new RegExp(pattern) produce a RegExp, even for a mutable binding.
    let initial = inferred_regexp_source(checker, source, owner, receiver);
    let value .= expressions[if initial < 0 { receiver } else { ungroup(expressions, initial) }];
    if value.kind == ExpressionKind.Leaf { return value.token.kind == TokenKind.RegExp; }
    return value.kind == ExpressionKind.Call &&
           standard_static_receiver(checker, source, checker.declarations, expressions, owner, value.left, "RegExp");
}

fn check_library_member(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                        input: i64, token: Token) {
    let libraries = checker.libraries;
    if (libraries & LIB_ES5) == 0 { return; }
    let name = source[token.start..token.end];
    let expressions = checker.expressions;
    let receiver = ungroup(expressions, input);
    let text_flag, text_year = string_member_library(name);
    let array_flag, array_year = array_member_library(name);
    let string = text_flag != 0 && (libraries & text_flag) == 0 &&
                 string_receiver(checker, source, checker.declarations, expressions, owner, receiver);
    let regexp = (libraries & LIB_ES2015_CORE) == 0 && (name == "flags" || name == "unicode" || name == "sticky") &&
                 regexp_library_receiver(checker, source, owner, receiver);
    var typed = TypedArraySource {};
    var array = AssignmentArray {};
    if !string && array_flag != 0 && (libraries & array_flag) == 0 {
        if typed_array_receiver(checker, source, expressions, owner, receiver, typed) == TYPE_UNKNOWN {
            typed = TypedArraySource {};
            array = primitive_array_input(checker, source, owner, receiver);
        }
    }
    var display = Diagnostics {};
    var year = "";
    if (libraries & LIB_ES2015_CORE) == 0 && (name == "from" || name == "of") {
        // The iterable overload can supply Array.from independently of the array-like overload.
        if (name == "from" && (libraries & LIB_ITERABLE) != 0) ||
           !standard_static_receiver(checker, source, checker.declarations, expressions, owner, receiver, "Array") ||
           global_binding(checker, "ArrayConstructor").has_type || contains(checker.interface_heads, "ArrayConstructor") { return; }
        display.text.append("ArrayConstructor");
        year = "es2015";
    } else if (libraries & LIB_ES2015_CORE) == 0 &&
              contains_sorted_name("acosh asinh atanh cbrt clz32 cosh expm1 fround hypot imul log10 log1p log2 sign sinh tanh trunc", name) {
        if !standard_static_receiver(checker, source, checker.declarations, expressions, owner, receiver, "Math") ||
           global_binding(checker, "Math").has_type || contains(checker.interface_heads, "Math") { return; }
        display.text.append("Math");
        year = "es2015";
    } else if regexp {
        if global_binding(checker, "RegExp").has_type || contains(checker.interface_heads, "RegExp") { return; }
        display.text.append("RegExp");
        year = "es2015";
    } else if (libraries & LIB_ES2015_CORE) == 0 && name == "name" {
        // Without Function.name the diagnostic uses the callable's own signature.
        if global_binding(checker, "Function").has_type || contains(checker.interface_heads, "Function") { return; }
        let target = module_value_reference(checker, source, expressions, owner, receiver);
        if target < 0 { return; }
        let declaration .= checker.declarations[target];
        let binding = object_member_name(source, declaration.name);
        if contains(checker.namespace_declarations, binding) || declaration.namespace_owner >= 0 { return; }
        var value = receiver;
        if !declaration.function_declaration {
            if declaration.initializer < 0 || declaration.type_start < declaration.type_end { return; }
            value = ungroup(expressions, declaration.initializer);
            if expressions[value].kind != ExpressionKind.Arrow { return; }
        }
        var fields = Diagnostics {};
        if !function_write_fields(checker, source, -1, binding, name, fields) || fields.text.len > 0 ||
           !append_function_value(checker, source, owner, value, display) { return; }
    } else if name == "values" || name == "entries" || name == "getOwnPropertyDescriptors" || name == "groupBy" {
        let group = name == "groupBy";
        if (libraries & (if group { LIB_OBJECT_GROUP_BY } else { LIB_OBJECT_ENUMERATION })) != 0 ||
           !standard_static_receiver(checker, source, checker.declarations, expressions, owner, receiver, "Object") ||
           global_binding(checker, "ObjectConstructor").has_type || contains(checker.interface_heads, "ObjectConstructor") { return; }
        year = if group { "es2024" } else { "es2017" };
        display.text.append("ObjectConstructor");
    } else if string {
        if global_binding(checker, "String").has_type || contains(checker.interface_heads, "String") { return; }
        let literal, _, _ = const_literal_source(checker, source, expressions, owner, receiver);
        let value .= expressions[literal];
        if value.kind == ExpressionKind.Leaf && value.token.kind == TokenKind.String {
            if !append_assignment_literal(source, value.token, display) { return; }
        } else { display.text.append("string"); }
        year = text_year;
    } else if array_flag != 0 && (libraries & array_flag) == 0 {
        year = array_year;
        if typed.name.end > typed.name.start {
            if array_flag == LIB_ARRAY_FLAT || name == "toSpliced" { return; }
            let type_name = source[typed.name.start..typed.name.end];
            if global_binding(checker, type_name).has_type || contains(checker.interface_heads, type_name) { return; }
            append_typed_array_type(checker, source, display, typed);
        } else {
            let literal, _, frozen = const_literal_source(checker, source, expressions, owner, receiver);
            if frozen && expressions[literal].kind == ExpressionKind.Array {
                if !append_frozen_tuple(source, expressions, expressions[literal], display) { return; }
                year = "";
            } else {
                if !array.array || array.types == TYPE_UNKNOWN { return; }
                if array.frozen { year = ""; }
                let type_name = if array.frozen { "ReadonlyArray" } else { "Array" };
                if global_binding(checker, type_name).has_type || contains(checker.interface_heads, type_name) { return; }
                append_assignment_array(checker, source, display, array);
            }
        }
    } else { return; }
    seek_diagnostic(checker, source, token.start);
    if year.len == 0 { report_missing_property(checker.diagnostics, path, checker.position, name, display.text); }
    else { report_library_member(checker.diagnostics, path, checker.position, name, display.text, year); }
    checker.failed = true;
}

fn check_atomics_member(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                        receiver: i64, token: Token) {
    if !standard_static_receiver(checker, source, checker.declarations, checker.expressions, owner, receiver, "Atomics") ||
       lexical_namespace_member(checker, source, "Atomics", false) >= 0 { return; }
    let name = source[token.start..token.end];
    let head = get(checker.interface_heads, "Atomics");
    if head != null {
        var at: i64 = head;
        while at >= 0 {
            let shape = declaration_type_shape(checker.type_members, checker.declarations[at]);
            let first, last = own_property_annotation(checker, source, name, shape.start, shape.end);
            if first > 0 { return; }
            at = if checker.previous_interfaces.len > 0 { checker.previous_interfaces[at] } else { -1 };
        }
    } else if global_binding(checker, "Atomics").has_type { return; }
    seek_diagnostic(checker, source, token.start);
    if name == "pause" { report_missing_property(checker.diagnostics, path, checker.position, name, "Atomics"); }
    else { report_library_member(checker.diagnostics, path, checker.position, name, "Atomics", "es2024"); }
    checker.failed = true;
}

fn check_script_host_member(checker: Checker&, source: const u8[:], path: const u8[:], token: Token) {
    let name = source[token.start..token.end];
    let members = "Arguments BuildVersion ConnectObject CreateObject DisconnectObject Echo FullName GetObject Interactive Name Path Quit ScriptFullName ScriptName Sleep StdErr StdIn StdOut Version";
    if contains_sorted_name(members, name) || object_prototype_property(name) { return; }
    // WSH aliases the anonymous object type declared by WScript.
    let display = "{ Echo(s: any): void; StdErr: TextStreamWriter; StdOut: TextStreamWriter; Arguments: { length: number; Item(n: number): string; }; ScriptFullName: string; ... 13 more ...; Sleep(intTime: number): void; }";
    seek_diagnostic(checker, source, token.start);
    report_missing_property(checker.diagnostics, path, checker.position, name, display, primitive_suggestion(name, members));
    checker.failed = true;
}

fn check_object_constructor_member(checker: Checker&, source: const u8[:], path: const u8[:], receiver: i64, token: Token) {
    let name = source[token.start..token.end];
    let base = "create defineProperties defineProperty freeze getOwnPropertyDescriptor getOwnPropertyNames getPrototypeOf isExtensible isFrozen isSealed keys preventExtensions seal";
    let core = "assign getOwnPropertySymbols is setPrototypeOf";
    let enumeration = "entries getOwnPropertyDescriptors values";
    // check_library_member handles the ES2017 and ES2024 availability errors.
    if function_object_property(name) || object_prototype_property(name) || contains_sorted_name(base, name) ||
       contains_sorted_name(core, name) || contains_sorted_name(enumeration, name) ||
       name == "groupBy" || name == "hasOwn" { return; }
    let libraries = checker.libraries;
    if (libraries & LIB_ES5) == 0 || global_binding(checker, "ObjectConstructor").has_type ||
       contains(checker.interface_heads, "ObjectConstructor") || contains(checker.interface_heads, "Function") ||
       contains(checker.interface_heads, "Object") || global_binding(checker, "Function").has_type ||
       global_binding(checker, "Object").has_type { return; }
    var display = Diagnostics {};
    if checker.object_constructor_slot >= 0 && receiver < checker.saved_facts.len &&
       checker.saved_facts[receiver].slot == checker.object_constructor_slot {
        var index = checker.saved_facts[receiver].fact.discriminant;
        while index >= 0 {
            let test .= checker.flow_discriminants[index];
            index = test.previous_conjunction;
            if !test.property_presence || test.exclude || test.receiver >= 0 { continue; }
            let key = object_member_name(source, test.key);
            if key == name { return; }
            if function_object_property(key) || object_prototype_property(key) || contains_sorted_name(base, key) ||
               contains_sorted_name(core, key) || contains_sorted_name(enumeration, key) ||
               key == "groupBy" || key == "hasOwn" || key == "fromEntries" { continue; }
            if display.text.len == 0 { display.text.append("ObjectConstructor"); }
            display.text.append(" & Record<");
            if test.key.kind != TokenKind.String || !append_jsx_string_literal(source, test.key, display) {
                append_token(source, test.key, display.text);
            }
            display.text.append(", unknown>");
        }
    }
    if name == "fromEntries" {
        if (libraries & LIB_OBJECT_FROM_ENTRIES) != 0 { return; }
        seek_diagnostic(checker, source, token.start);
        report_library_member(checker.diagnostics, path, checker.position, name, "ObjectConstructor", "es2019");
    } else {
        var members: u8[>..] = [];
        members.append(base);
        members.append(" prototype");
        if (libraries & LIB_ES2015_CORE) != 0 { members.push(' '); members.append(core); }
        if (libraries & LIB_OBJECT_ENUMERATION) != 0 { members.push(' '); members.append(enumeration); }
        if (libraries & LIB_OBJECT_FROM_ENTRIES) != 0 { members.append(" fromEntries"); }
        if (libraries & LIB_OBJECT_GROUP_BY) != 0 { members.append(" groupBy"); }
        seek_diagnostic(checker, source, token.start);
        report_missing_property(checker.diagnostics, path, checker.position, name,
                                if display.text.len > 0 { display.text[..] } else { "ObjectConstructor" },
                                primitive_suggestion(name, members));
    }
    checker.failed = true;
}

fn check_symbol_member(checker: Checker&, source: const u8[:], path: const u8[:], token: Token) {
    let name = source[token.start..token.end];
    if name == "for" || name == "keyFor" || function_object_property(name) || object_prototype_property(name) { return; }
    var library = "";
    if contains_sorted_name(WELL_KNOWN_SYMBOLS, name) {
        if name == "matchAll" && (checker.libraries & LIB_SYMBOL_MATCH_ALL) == 0 { library = "es2020"; }
        else if (name == "dispose" || name == "asyncDispose") && !checker.disposable_library { library = "esnext"; }
        else if name == "metadata" && (checker.libraries & LIB_SYMBOL_METADATA) == 0 { library = "esnext"; }
        else if name != "asyncIterator" || (checker.libraries & (LIB_ASYNC_ITERABLE | LIB_DOM | LIB_WORKER)) != 0 { return; }
    }
    let head = get(checker.interface_heads, "SymbolConstructor");
    if head != null {
        var at: i64 = head;
        while at >= 0 {
            let shape = declaration_type_shape(checker.type_members, checker.declarations[at]);
            let first, last = own_property_annotation(checker, source, name, shape.start, shape.end);
            if first > 0 { return; }
            at = if checker.previous_interfaces.len > 0 { checker.previous_interfaces[at] } else { -1 };
        }
    } else if global_binding(checker, "SymbolConstructor").has_type { return; }
    seek_diagnostic(checker, source, token.start);
    if library.len > 0 {
        report_library_member(checker.diagnostics, path, checker.position, name, "SymbolConstructor", library);
    } else {
        var suggestion = primitive_suggestion(name, WELL_KNOWN_SYMBOLS);
        if suggestion == name || suggestion.len == 0 { suggestion = primitive_suggestion(name, "for keyFor prototype"); }
        report_missing_property(checker.diagnostics, path, checker.position, name, "SymbolConstructor", suggestion);
    }
    checker.failed = true;
}

fn standard_member_names(name: const u8[:]) -> const u8[:] {
    if name == "Array" || name == "ReadonlyArray" { return ARRAY_MEMBERS; }
    if name == "Promise" { return "catch finally then"; }
    if name == "PromiseLike" { return "then"; }
    if name == "Date" { return DATE_MEMBERS; }
    if name == "RegExp" { return "compile dotAll exec flags global hasIndices ignoreCase lastIndex multiline source sticky test unicode unicodeSets"; }
    if name == "Map" { return "clear delete entries forEach get getOrInsert getOrInsertComputed has keys set size values"; }
    if name == "Set" { return "add clear delete difference entries forEach has intersection isDisjointFrom isSubsetOf isSupersetOf keys size symmetricDifference union values"; }
    return "";
}

fn field_suggestion(checker: Checker&, source: const u8[:], fields: Span, name: const u8[:]) -> i64 {
    var closest = -1;
    var distance = (name.len * 2 / 5 + 1) * 10;
    var at = fields.start;
    while at < fields.end {
        let field .= checker.type_members[at];
        if field.end <= at || field.end > fields.end { break; }
        if field.kind == TypeSyntaxKind.ObjectProperty {
            let candidate = object_member_name(source, field.token);
            let score = property_spelling_distance(name, candidate, distance);
            if score < distance { distance = score; closest = at; }
        }
        at = field.end;
    }
    return closest;
}

fn augmented_array(checker: Checker&, kind: InferenceShapeKind = InferenceShapeKind.Unknown) -> bool {
    return (kind != InferenceShapeKind.ReadonlyArray && (contains(checker.aliases, "Array") || global_binding(checker, "Array").has_type)) ||
           (kind != InferenceShapeKind.Array && (contains(checker.aliases, "ReadonlyArray") || global_binding(checker, "ReadonlyArray").has_type));
}

fn array_method_type_arity(checker: Checker&, source: const u8[:], owner: i64, receiver: i64,
                           name: const u8[:]) -> CallableArity {
    let empty = CallableArity {};
    if (checker.libraries & LIB_ES5) == 0 || name == "length" || !contains_sorted_name(ARRAY_MEMBERS, name) { return empty; }
    let library, _ = array_member_library(name);
    if library != 0 && (checker.libraries & library) == 0 { return empty; }
    if contains_sorted_name("copyWithin fill find findIndex", name) && (checker.libraries & LIB_ES2015_CORE) == 0 { return empty; }
    if contains_sorted_name("entries keys values", name) && (checker.libraries & LIB_ITERABLE) == 0 { return empty; }
    let expressions = checker.expressions;
    let index = ungroup(expressions, receiver);
    var kind = InferenceShapeKind.Array;
    if expressions[index].kind != ExpressionKind.Array {
        let first, last, _ = expression_annotation(checker, source, checker.declarations, expressions, owner, index);
        if first < last {
            kind = array_annotation_shape(checker, source, checker.declarations, first, last).kind;
            if kind == InferenceShapeKind.Unknown { return empty; }
        } else if !primitive_array_input(checker, source, owner, index).array { return empty; }
    }
    if augmented_array(checker, kind) || (kind == InferenceShapeKind.ReadonlyArray && mutable_array_method(name)) { return empty; }
    if name == "flat" || name == "flatMap" { return CallableArity { minimum: 1, maximum: 2 }; }
    if contains_sorted_name("every filter find findLast map reduce reduceRight", name) {
        return CallableArity { minimum: 1, maximum: 1 };
    }
    return CallableArity { minimum: 0, maximum: 0 };
}

// A script can merge members into the library array interfaces. Bind the
// element of T[] just as we would the explicit argument in Array<T>.
fn augmented_array_member(checker: Checker&, source: const u8[:], owner: i64, receiver: i64,
                          name: const u8[:], arity: i64) -> u8 {
    if checker.is_module || (!contains(checker.aliases, "Array") && !contains(checker.aliases, "ReadonlyArray")) ||
       contains_sorted_name(ARRAY_MEMBERS, name) { return TYPE_UNKNOWN; }
    let first, last, _ = expression_annotation(checker, source, checker.declarations, checker.expressions, owner, receiver);
    if first >= last { return TYPE_UNKNOWN; }
    let nodes = checker.type_members;
    let head .= nodes[first];
    var element = inference_projection(checker, source, nodes, first, last);
    if head.kind == TypeSyntaxKind.Generic && head.arguments == 1 && head.base_end == last && head.end == last &&
       (spells(source, head.token, "Array") || spells(source, head.token, "ReadonlyArray")) {
        let kind = if spells(source, head.token, "Array") { InferenceShapeKind.Array } else { InferenceShapeKind.ReadonlyArray };
        element = InferenceProjection { kind: kind, start: first + 1, end: last };
    }
    if element.kind != InferenceShapeKind.Array && element.kind != InferenceShapeKind.ReadonlyArray { return TYPE_UNKNOWN; }
    let key = if element.kind == InferenceShapeKind.Array { "Array" } else { "ReadonlyArray" };
    let alias = get(checker.aliases, key);
    if alias == null { return TYPE_UNKNOWN; }
    let declaration .= checker.declarations[alias];
    if !declaration.interface_type || declaration.generic_count != 1 { return TYPE_UNKNOWN; }
    let origin = checker.declaration_base + alias;
    let argument = DeclaredType { file: checker.file_id, syntax: Span { start: element.start, end: element.end },
                                  owner: checker.declaration_base + owner };
    let binding = checker.declared_type_bindings.len;
    checker.declared_type_bindings.push(DeclaredTypeBinding { owner: origin, name: nodes[declaration.generic_start].token,
                                                              argument: argument, previous: -1 });
    let view = DeclaredType { file: checker.file_id, syntax: declaration_type_shape(nodes, declaration),
                              owner: origin, bindings: binding, nominal: true };
    let member = declared_member(checker, view, name, arity, 12);
    if !member.present || member.optional { return TYPE_UNKNOWN; }
    if arity < 0 { return declared_primitive_type(checker, member.annotation); }
    let callable, signature = declared_callable_type(checker, member.annotation, arity);
    if callable.file < 0 || signature.generic_count > 0 { return TYPE_UNKNOWN; }
    return declared_primitive_type(checker, declared_type_slice(callable, signature.returns.start, signature.returns.end));
}

recursive fn check_literal_member(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                        receiver: i64, token: Token, report: bool) -> u8 {
    let expressions = checker.expressions;
    let root = ungroup(expressions, receiver);
    let name = source[token.start..token.end];
    var input = if expressions[root].kind == ExpressionKind.Leaf {
        prior_const_initializer(checker, source, expressions, owner, root, token.start)
    } else { root };
    // A mutable binding still gets its object type from the initializer.
    // Keep array evolution, JavaScript expandos and explicit annotations separate.
    let mutable_object = input < 0;
    if mutable_object {
        if !report || checker.javascript || object_prototype_property(name) { return TYPE_UNKNOWN; }
        input = prior_variable_initializer(checker, source, expressions, owner, root, token.start, true, false, false, true);
        if input < 0 || expressions[input].kind != ExpressionKind.Object { return TYPE_UNKNOWN; }
    }
    let value .= expressions[input];
    if value.kind == ExpressionKind.Yield {
        return collected_record_member(checker, source, path, owner, root, input, token, report);
    }
    if !report || object_prototype_property(name) { return TYPE_UNKNOWN; }
    if value.kind != ExpressionKind.Array && value.kind != ExpressionKind.Object { return TYPE_UNKNOWN; }
    if input != root && !unrefined_object_receiver(checker, source, checker.declarations, expressions, owner, root) { return TYPE_UNKNOWN; }
    var closest = -1;
    if value.kind == ExpressionKind.Array {
        if (input != root && value.left < 0) || augmented_array(checker) || contains_sorted_name(ARRAY_MEMBERS, name) { return TYPE_UNKNOWN; }
    } else {
        var distance = (name.len * 2 / 5 + 1) * 10;
        var item = value.left;
        while item >= 0 {
            let field .= expressions[item];
            if field.left < 0 || field.alternate >= 0 || spells(source, field.token, "...") { return TYPE_UNKNOWN; }
            let candidate = object_member_name(source, field.token);
            if candidate == name || escaped_member_match(candidate, name) { return TYPE_UNKNOWN; }
            let score = property_spelling_distance(name, candidate, distance);
            if score < distance { distance = score; closest = item; }
            item = field.right;
        }
    }
    var display = Diagnostics {};
    if mutable_object {
        if !append_closed_index_object(checker, source, expressions, input, false, display, 8, owner, "", true) {
            return TYPE_UNKNOWN;
        }
        if checker.module_property_guard_count > 0 {
            let symbol = module_value_reference(checker, source, expressions, owner, root);
            for entry in checker.module_property_guards[..checker.module_property_guard_count] {
                if entry.symbol != symbol { continue; }
                let guarded = object_member_name(source, entry.key);
                if guarded == name || escaped_member_match(guarded, name) { return TYPE_UNKNOWN; }
                if object_literal_property(source, expressions, value.left, guarded) >= 0 { continue; }
                display.text.append(" & Record<");
                if entry.key.kind == TokenKind.String {
                    if !append_jsx_string_literal(source, entry.key, display) { return TYPE_UNKNOWN; }
                } else { append_token(source, entry.key, display.text); }
                display.text.append(", unknown>");
            }
        }
    } else if !append_collection_source(checker, source, input, display) { return TYPE_UNKNOWN; }
    seek_diagnostic(checker, source, token.start);
    report_missing_property(checker.diagnostics, path, checker.position, name, display.text,
                            if closest >= 0 { object_member_name(source, expressions[closest].token) }
                            else if value.kind == ExpressionKind.Array { primitive_suggestion(name, ARRAY_MEMBERS) }
                            else { "" });
    checker.failed = true;
    return TYPE_UNKNOWN;
}

fn generic_array_result_source(checker: Checker&, source: const u8[:], owner: i64, call: const Expression&) -> i64 {
    if call.construct || call.alternate != 1 || call.spread_arguments || call.type_arguments > 0 || call.optional { return -1; }
    let expressions = checker.expressions;
    let target = result_function_target(checker, source, expressions, owner, call.left);
    if target < 0 || checker.values[target].first_overload >= 0 { return -1; }
    let projection = declaration_projection(checker, source, checker.declarations[target]);
    if !projection.element || projection.nullish != TYPE_UNKNOWN { return -1; }
    return ungroup(expressions, expressions[call.right].left);
}

// A namespace factory can return a callable interface. Its call signatures
// and its declared fields both contribute members to the resulting value.
fn check_namespace_factory_member(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                                  receiver: i64, token: Token) {
    let expressions = checker.expressions;
    let nodes = checker.type_members;
    let name = object_member_name(source, token);
    if object_prototype_property(name) { return; }
    var index = ungroup(expressions, receiver);
    let access .= expressions[index];
    if access.kind == ExpressionKind.Property && !access.optional {
        let parent = ungroup(expressions, access.left);
        let initial = prior_variable_initializer(checker, source, expressions, owner, parent, access.token.start,
                                                 true, false, false, true);
        if initial < 0 || expressions[initial].kind != ExpressionKind.Object { return; }
        index = object_literal_property(source, expressions, expressions[initial].left, object_member_name(source, access.token));
    } else if access.kind == ExpressionKind.Leaf {
        index = prior_const_initializer(checker, source, expressions, owner, index, access.token.start);
    }
    if index < 0 { return; }
    let call .= expressions[ungroup(expressions, index)];
    if call.kind != ExpressionKind.Call || call.construct || call.optional || call.spread_arguments ||
       call.alternate != 1 || call.type_arguments > 1 { return; }
    let target = namespace_function_target(checker, source, owner, call);
    if target < 0 || checker.values[target].first_overload >= 0 { return; }
    let function .= checker.declarations[target];
    if function.generic_count != 1 || !plain_generic_parameters(checker, function) ||
       nodes[function.generic_start].const_parameter || function.parameter_start + 1 != function.parameter_end ||
       function.type_start + 2 != function.type_end { return; }
    let formal .= checker.parameters[function.parameter_start];
    let generics = Span { start: function.generic_start, end: function.generic_end };
    if formal.rest || type_parameter_index(source, nodes, generics, Span { start: formal.type_start, end: formal.type_end }) != 0 ||
       type_parameter_index(source, nodes, generics, Span { start: function.type_start + 1, end: function.type_end }) != 0 { return; }
    let result .= nodes[function.type_start];
    if result.kind != TypeSyntaxKind.Generic || result.arguments != 1 || result.keyof || result.base_end != function.type_end { return; }
    let label = object_member_name(source, result.token);
    let local = scoped_namespace_member(checker, source, function.namespace_owner, label, true);
    if local < 0 || contains(checker.augmentation_heads, checker.declaration_base + local) { return; }
    let shape .= checker.declarations[local];
    if !shape.interface_type || shape.generic_count != 1 { return; }
    let fields = declaration_type_shape(nodes, shape);
    if fields.start >= fields.end || inherited_property_may_exist(checker, source, checker.declarations, name, fields) { return; }
    var display = Diagnostics {};
    display.text.append(label);
    display.text.push('<');
    let argument = ungroup(expressions, expressions[call.right].left);
    let value .= expressions[argument];
    if call.type_arguments == 0 && value.kind == ExpressionKind.Object {
        if !append_literal_result(checker, source, argument, false, display) { return; }
    } else {
        var kind = TYPE_UNKNOWN;
        if call.type_arguments == 1 {
            kind = instance_primitive_argument(checker, source, Span { start: call.type_start, end: call.type_end });
        } else if value.kind == ExpressionKind.TypeAssertion {
            kind = instance_primitive_argument(checker, source, Span { start: value.type_start, end: value.type_end });
        } else if value.kind == ExpressionKind.Leaf {
            kind = literal_type(source, value.token);
            if !checker.strict_null_checks && (kind & TYPE_NULLISH) != 0 { return; }
        }
        if kind == TYPE_UNKNOWN || kind == TYPE_NEVER { return; }
        display.text.append(primitive_name(kind));
    }
    display.text.push('>');
    let close = field_suggestion(checker, source, fields, name);
    let suggestion = if close >= 0 { object_member_name(source, nodes[close].token) } else { source[..0] };
    seek_diagnostic(checker, source, token.start);
    report_missing_property(checker.diagnostics, path, checker.position, name, display.text, suggestion);
    checker.failed = true;
}

// A two-argument merge replaces overlapping fields of the left operand.
// Check the projection before treating an arbitrary generic function as a
// merge, including when a fluent method wraps the result for its next call.
fn merge_projection(checker: Checker&, source: const u8[:], scope: i64, result: Span,
                    left: const u8[:], right: const u8[:]) -> i64 {
    let nodes = checker.type_members;
    let at = result.start;
    if at + 3 != result.end || nodes[at].kind != TypeSyntaxKind.Generic || nodes[at].arguments != 2 ||
       nodes[at].base_end != result.end || nodes[at].keyof || nodes[at+1].keyof || nodes[at+2].keyof ||
       !spells(source, nodes[at+1].token, left) || !spells(source, nodes[at+2].token, right) { return -1; }
    let alias = local_record_declaration(checker, source, result, scope);
    if alias < 0 { return -1; }
    let decl .= checker.declarations[alias];
    var start = decl.type_start;
    let last = decl.type_end - 1;
    if !decl.alias || decl.generic_count != 2 || decl.generic_start + 2 != decl.generic_end { return -1; }
    let base = object_member_name(source, nodes[decl.generic_start].token);
    let added = object_member_name(source, nodes[decl.generic_start+1].token);
    // Disjoint keys can use an intersection directly, preserving both operands.
    if last >= start + 9 && nodes[start].keyof {
        let condition .= nodes[start+2];
        if !nodes[start+1].keyof || !nodes[start+1].intersection ||
           !spells(source, nodes[start].token, base) || !spells(source, nodes[start+1].token, added) ||
           condition.kind != TypeSyntaxKind.Conditional || condition.base_end != start + 4 ||
           condition.arguments != start + 6 || condition.end != decl.type_end ||
           nodes[start+3].keyof || !spells(source, nodes[start+3].token, "never") ||
           nodes[start+4].keyof || !spells(source, nodes[start+4].token, base) ||
           !nodes[start+5].intersection || nodes[start+5].keyof || !spells(source, nodes[start+5].token, added) {
            return -1;
        }
        start = condition.arguments;
    }
    if (last != start + 3 && last != start + 4) || nodes[start].kind != TypeSyntaxKind.Generic ||
       !spells(source, nodes[start].token, "Omit") || !unshadowed_standard_type(checker, source, nodes[start].token) ||
       nodes[start].arguments != 2 || nodes[start].keyof || nodes[start].end != last ||
       nodes[start+1].keyof || !nodes[start+2].keyof || !nodes[last].intersection || nodes[last].keyof { return -1; }
    if !spells(source, nodes[start+1].token, base) || !spells(source, nodes[start+2].token, added) ||
       !spells(source, nodes[last].token, added) || (last == start + 4 &&
       (!nodes[start+3].intersection || !nodes[start+3].keyof || !spells(source, nodes[start+3].token, base))) { return -1; }
    return alias;
}

fn merge_signature(checker: Checker&, source: const u8[:], scope: i64, span: Span, wrapped: bool) -> i64 {
    let nodes = checker.type_members;
    let signature = callable_annotation(checker, source, span.start, span.end);
    let arity = if wrapped { 1 } else { 2 };
    if signature.generic_count != arity || signature.generics.start + arity != signature.generics.end ||
       signature.parameters.start + 2 * arity != signature.parameters.end { return -1; }
    for i in arity {
        let at = signature.parameters.start + 2 * i;
        if nodes[at].end != at + 2 || nodes[at].rest || nodes[at].optional ||
           type_parameter_index(source, nodes, signature.generics, Span { start: at + 1, end: at + 2 }) != i { return -1; }
    }
    var result = signature.returns;
    var parameter = signature.generics.start;
    if wrapped {
        let head .= nodes[result.start];
        if result.start + 4 != result.end || head.kind != TypeSyntaxKind.Generic || head.arguments != 1 ||
           head.base_end != result.end || local_record_declaration(checker, source, result, scope) != scope { return -1; }
        parameter = checker.declarations[scope].generic_start;
        result.start += 1;
    }
    return merge_projection(checker, source, scope, result, object_member_name(source, nodes[parameter].token),
                            object_member_name(source, nodes[signature.generics.end-1].token));
}

// Collect the keys removed at each step, oldest first. An empty range means
// this operand belongs to the current flat intersection.
fn conditional_merge_display(source: const u8[:], expressions: const Expression[:], records: const i64[:],
                             name: const u8[:], all_keys: bool, display: Diagnostics&) -> bool {
    var seen = HashTable<const u8[:], i64> {};
    var removed: Token[>..<] = [];
    var offsets: i64[>..<] = [];
    offsets.push(0);
    for i in records.len {
        let object .= expressions[records[records.len - i - 1]];
        if object.kind != ExpressionKind.Object || object.left < 0 { return false; }
        let start = removed.len;
        var overlaps = false;
        var at = object.left;
        while at >= 0 {
            let field .= expressions[at];
            if field.left < 0 || field.alternate >= 0 || field.token.kind != TokenKind.Identifier { return false; }
            let key = object_member_name(source, field.token);
            let value .= expressions[ungroup(expressions, field.left)];
            let kind = literal_type(source, value.token);
            if key == name || value.kind != ExpressionKind.Leaf ||
               (kind != TYPE_STRING && kind != TYPE_BOOLEAN && kind != TYPE_NUMBER) { return false; }
            let previous = get(seen, key);
            if previous != null {
                let index: i64 = previous;
                if index == i { return false; }
                overlaps = true;
            }
            if all_keys || previous != null {
                var pos = removed.len;
                removed.push(field.token);
                while pos > start && compare(key, object_member_name(source, removed[pos-1])) < 0 {
                    removed[pos] = removed[pos-1];
                    pos -= 1;
                }
                removed[pos] = field.token;
            }
            insert(seen, key, i);
            at = field.right;
        }
        if !overlaps { while removed.len > start { removed.pop(); } }
        offsets.push(removed.len);
    }
    // Each enclosing intersection and Omit type argument consumes a
    // separator on descent. Elide an entire argument list past the limit.
    var width = 0;
    var first = 0;
    for j in records.len {
        let i = records.len - 1 - j;
        if offsets[i] == offsets[i+1] { continue; }
        display.text.append("Omit<");
        width += 2;
        if width > 160 {
            display.text.append("...> & ...");
            first = i + 1;
            break;
        }
        width += 2;
    }
    var i = first;
    while i < records.len {
        if offsets[i] != offsets[i+1] {
            display.text.append(", ");
            width += 2;
            for j in offsets[i]..offsets[i+1] {
                if j > offsets[i] { display.text.append(" | "); }
                let key = object_member_name(source, removed[j]);
                display.text.push('"');
                display.text.append(key);
                display.text.push('"');
                width += key.len + 2;
                if offsets[i+1] - offsets[i] > 1 { width += 2; }
            }
            display.text.push('>');
            width += 10;
        }
        if i > 0 { display.text.append(" & "); }
        if width > 160 {
            var end = i + 1;
            while end < records.len && offsets[end] == offsets[end+1] { end += 1; }
            if end - i > 4 {
                display.text.append("... ");
                format(display.text, end - i - 1);
                display.text.append(" more ... & ");
                i = end - 1;
            }
        }
        width += 2;
        if width > 160 { display.text.append("..."); }
        else {
            display.text.append("{ ");
            var at = expressions[records[records.len - i - 1]].left;
            while at >= 0 {
                let field .= expressions[at];
                let key = object_member_name(source, field.token);
                let kind = literal_type(source, expressions[ungroup(expressions, field.left)].token);
                display.text.append(key);
                display.text.append(": ");
                display.text.append(primitive_name(kind));
                display.text.append("; ");
                width += key.len + primitive_name(kind).len + 1;
                at = field.right;
            }
            display.text.push('}');
            width += 2;
        }
        i += 1;
    }
    return true;
}

let MERGE_DEPTH_LIMIT: i64 = 100 / 2;

fn report_merge_depth(checker: Checker&, source: const u8[:], path: const u8[:], receiver: i64) {
    report_instantiation_depth(checker, source, path, expression_start(checker.expressions, receiver));
}

fn report_instantiation_depth(checker: Checker&, source: const u8[:], path: const u8[:], offset: i64) {
    seek_diagnostic(checker, source, offset);
    append_diagnostic_position(checker.diagnostics, path, checker.position);
    checker.diagnostics.text.append("TS2589: Type instantiation is excessively deep and possibly infinite.\n");
    checker.failed = true;
}

fn check_record_merge(checker: Checker&, source: const u8[:], path: const u8[:],
                      owner: i64, receiver: i64, token: Token, checking_call: bool) -> bool {
    let expressions = checker.expressions;
    let nodes = checker.type_members;
    let access .= expressions[receiver];
    let wrapped = access.kind == ExpressionKind.Property && !access.optional;
    if owner < 0 || (!wrapped && access.kind != ExpressionKind.Leaf) ||
       object_prototype_property(object_member_name(source, token)) { return false; }
    for entry in checker.module_property_guards[..checker.module_property_guard_count] {
        if entry.symbol >= 0 { return false; }
    }
    var current = if wrapped { access.left } else { receiver };
    var scope = owner;
    var function = -1;
    var method = if checking_call { receiver } else { -1 };
    var alias = -1;
    var seed = -1;
    var records: i64[>..<] = [];
    // Follow earlier immutable bindings only. Each step consumes an actual
    // argument, so even long chains need no recursive type instantiation.
    while true {
        let binding = module_const_reference(checker, source, expressions, scope, current);
        if binding < 0 || binding >= scope { return false; }
        scope = binding;
        let decl .= checker.declarations[binding];
        if decl.binding_leaf { return false; }
        if decl.type_start < decl.type_end {
            if !wrapped || method < 0 { return false; }
            let start = decl.type_start;
            if start + 4 != decl.type_end || nodes[start].kind != TypeSyntaxKind.Generic ||
               nodes[start].arguments != 1 || nodes[start].base_end != decl.type_end ||
               nodes[start+1].kind != TypeSyntaxKind.Object || nodes[start+2].kind != TypeSyntaxKind.ObjectProperty ||
               nodes[start+2].optional || nodes[start+2].readonly_property ||
               !plain_discriminant_literal(source, nodes[start+3].token) { return false; }
            let origin = local_record_declaration(checker, source, Span { start: start, end: decl.type_end }, scope);
            if origin < 0 { return false; }
            let box .= checker.declarations[origin];
            let at = box.type_start;
            if !box.alias || box.generic_count != 1 || box.generic_start + 1 != box.generic_end ||
               at + 4 >= box.type_end || nodes[at].kind != TypeSyntaxKind.Object ||
               nodes[at+1].kind != TypeSyntaxKind.ObjectProperty || nodes[at+1].end != at + 3 ||
               (!checking_call && !spells(source, nodes[at+1].token, object_member_name(source, access.token))) ||
               !spells(source, nodes[at+2].token, object_member_name(source, nodes[box.generic_start].token)) ||
               nodes[at+3].kind != TypeSyntaxKind.ObjectProperty || nodes[at+3].end != box.type_end ||
               !spells(source, nodes[at+3].token, object_member_name(source, expressions[method].token)) { return false; }
            alias = merge_signature(checker, source, origin, Span { start: at + 4, end: box.type_end }, true);
            seed = start + 2;
            break;
        }
        if decl.initializer < 0 { return false; }
        let index = ungroup(expressions, decl.initializer);
        let call .= expressions[index];
        if !wrapped && alias >= 0 && call.kind == ExpressionKind.Object { records.push(index); break; }
        if call.kind != ExpressionKind.Call || call.construct || call.spread_arguments || call.optional ||
           call.type_arguments != 0 || call.right < 0 || call.alternate != (if wrapped { 1 } else { 2 }) { return false; }
        let first .= expressions[call.right];
        if first.left < 0 { return false; }
        if wrapped {
            let member .= expressions[call.left];
            if member.kind != ExpressionKind.Property || member.optional ||
               (method >= 0 && !spells(source, member.token, object_member_name(source, expressions[method].token))) { return false; }
            method = call.left;
            records.push(ungroup(expressions, first.left));
            current = member.left;
        } else {
            if first.right < 0 || expressions[first.right].left < 0 { return false; }
            let origin = module_const_reference(checker, source, expressions, scope, call.left);
            if origin < 0 || (function >= 0 && function != origin) { return false; }
            if function < 0 {
                function = origin;
                let signature .= checker.declarations[origin];
                if signature.type_start >= signature.type_end { return false; }
                alias = merge_signature(checker, source, origin, Span { start: signature.type_start, end: signature.type_end }, false);
                if alias < 0 { return false; }
            }
            records.push(ungroup(expressions, expressions[first.right].left));
            current = ungroup(expressions, first.left);
            if expressions[current].kind == ExpressionKind.Object { records.push(current); break; }
        }
    }
    if alias < 0 { return false; }
    let projection .= checker.declarations[alias];
    if nodes[projection.type_start].keyof {
        if wrapped { return false; }
        let name = object_member_name(source, token);
        var display = Diagnostics {};
        if !conditional_merge_display(source, expressions, records[..], name,
                                      projection.type_end == projection.type_start + 10, display) { return false; }
        var text = Diagnostics {};
        append_diagnostic_type(text, display.text);
        seek_diagnostic(checker, source, token.start);
        report_missing_property(checker.diagnostics, path, checker.position, name, text.text);
        checker.failed = true;
        return true;
    }
    // Each fluent step instantiates both the wrapper and its merge. At the
    // 100-level limit the call fails and the innermost result displays as any.
    let limit = MERGE_DEPTH_LIMIT;
    if checking_call {
        if records.len + 1 < limit { return false; }
        report_merge_depth(checker, source, path, receiver);
        return true;
    }
    let name = object_member_name(source, token);
    let label = object_member_name(source, checker.declarations[alias].name);
    let overflow = wrapped && records.len >= limit;
    let depth = if overflow { limit - 1 } else if wrapped { records.len } else { records.len - 1 };
    var found = -1;
    var display = Diagnostics {};
    for i in depth { display.text.append(label); display.text.push('<'); }
    // Type arguments are visited inside out. Count separators on descent,
    // then property names and types, then the enclosing alias on ascent.
    var width = depth * 2;
    for i in depth + 1 {
        if i > 0 { display.text.append(", "); width += 2; }
        if i == 0 && overflow {
            if spells(source, nodes[seed].token, name) { return false; }
            for j in records.len - depth {
                let object .= expressions[records[depth+j]];
                if object.kind != ExpressionKind.Object || object.left < 0 || expressions[object.left].right >= 0 ||
                   spells(source, expressions[object.left].token, name) { return false; }
            }
            display.text.append("any");
            width += 3;
        } else if i == 0 && wrapped {
            let key = object_member_name(source, nodes[seed].token);
            var value = Diagnostics {};
            if key == name || !assignment_literal_text(source, nodes[seed+1].token, value) { return false; }
            if width > 160 { display.text.append("..."); }
            else { append_literal_record(display, key, value.text); }
            width += key.len + value.text.len + 3;
        } else {
            let object .= expressions[records[depth-i]];
            if object.kind != ExpressionKind.Object || object.left < 0 { return false; }
            let field .= expressions[object.left];
            if field.left < 0 || field.right >= 0 || field.alternate >= 0 || field.token.kind != TokenKind.Identifier { return false; }
            let key = object_member_name(source, field.token);
            let value .= expressions[ungroup(expressions, field.left)];
            let kind = literal_type(source, value.token);
            if key == name { found = i; }
            if value.kind != ExpressionKind.Leaf ||
               (kind != TYPE_STRING && kind != TYPE_BOOLEAN && kind != TYPE_NUMBER) { return false; }
            if width > 160 { display.text.append("..."); }
            else { append_literal_record(display, key, primitive_name(kind)); }
            width += key.len + primitive_name(kind).len + 3;
        }
        if i > 0 { display.text.push('>'); width += 2 * (label.len + 1); }
    }
    if found >= 0 {
        // Direct calls defer the mapped type until a retained field is read.
        // Resolving that field also instantiates the preceding merges.
        if wrapped || found == depth || depth <= limit ||
           contains(checker.reported_inferences, InferenceDiagnostic { code: 2589, slot: records[0] }) {
            return false;
        }
        for i in depth - limit {
            insert(checker.reported_inferences, InferenceDiagnostic { code: 2589, slot: records[i] }, true);
        }
        report_merge_depth(checker, source, path, receiver);
        return true;
    }
    var text = Diagnostics {};
    append_diagnostic_type(text, display.text);
    seek_diagnostic(checker, source, token.start);
    report_missing_property(checker.diagnostics, path, checker.position, name, text.text);
    checker.failed = true;
    return true;
}

fn literal_result_member(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                         call: const Expression&, token: Token, report: bool) -> u8 {
    let name = object_member_name(source, token);
    if object_prototype_property(name) { return TYPE_UNKNOWN; }
    let expressions = checker.expressions;
    var returned, async = inferred_literal_return(checker, source, owner, call);
    if returned < 0 {
        let argument, factory = inferred_generic_argument(checker, source, checker.declarations, expressions, owner, call);
        if factory { return TYPE_UNKNOWN; }
        returned = argument;
        if returned < 0 {
            let array = generic_array_result_source(checker, source, owner, call);
            if array < 0 || expressions[array].kind != ExpressionKind.Array { return TYPE_UNKNOWN; }
            let element = expressions[array].left;
            if element < 0 || expressions[element].right >= 0 || spells(source, expressions[element].token, "...") { return TYPE_UNKNOWN; }
            returned = expressions[element].left;
        }
        if returned < 0 { return TYPE_UNKNOWN; }
    }
    let result .= expressions[ungroup(expressions, returned)];
    if !async && result.kind != ExpressionKind.Object { return TYPE_UNKNOWN; }
    var display = Diagnostics {};
    if !append_literal_result(checker, source, returned, async, display) { return TYPE_UNKNOWN; }
    var closest = -1;
    if async {
        if global_binding(checker, "Promise").has_type ||
           contains_sorted_name(standard_member_names("Promise"), name) { return TYPE_UNKNOWN; }
    } else {
        var member = result.left;
        var distance = (name.len * 2 / 5 + 1) * 10;
        while member >= 0 {
            let field .= expressions[member];
            let key = object_member_name(source, field.token);
            if name == key {
                let literal = literal_assignment_field(checker, source, field.left);
                return if literal.array { TYPE_UNKNOWN } else { literal.types };
            }
            let score = property_spelling_distance(name, key, distance);
            if score < distance { distance = score; closest = member; }
            member = field.right;
        }
    }
    if report {
        seek_diagnostic(checker, source, token.start);
        report_missing_property(checker.diagnostics, path, checker.position, name, display.text,
                                if async { primitive_suggestion(name, standard_member_names("Promise")) }
                                else if closest >= 0 { object_member_name(source, expressions[closest].token) } else { "" });
        checker.failed = true;
    }
    return TYPE_UNKNOWN;
}

fn direct_object_union(checker: Checker&, source: const u8[:], annotation: Span) -> bool {
    if annotation.start + 1 >= annotation.end { return false; }
    for index in annotation.start..annotation.end {
        let part .= checker.type_members[index];
        if part.end != index + 1 || part.kind != TypeSyntaxKind.Name || part.token.kind != TokenKind.Identifier ||
           part.keyof || part.intersection || primitive_type(source, part.token) != TYPE_UNKNOWN { return false; }
        let resolved = contextual_type_span(checker, source, index, index + 1);
        if resolved.start >= resolved.end || checker.type_members[resolved.start].end != resolved.end { return false; }
    }
    return true;
}

// A string index signature accepts any spelling and places no constraint
// on a suggestion supplied by another constituent.
fn instance_property_presence(checker: Checker&, source: const u8[:], origin: i64,
                              name: const u8[:]) -> PropertyPresence, const u8[:], bool {
    collect_class_members(checker, origin);
    var distance = (name.len * 2 / 5 + 1) * 10;
    var closest = -1;
    for index in checker.class_members_range.start..checker.class_members_range.end {
        let member .= checker.class_members[index];
        if member.static_member { continue; }
        if member.name == name { return PropertyPresence.Present, "", false; }
        let score = property_spelling_distance(name, member.name, distance);
        if score < distance && member.visibility == 0 { distance = score; closest = index; }
    }
    if !checker.class_members_complete { return PropertyPresence.Unknown, "", false; }
    if checker.has_class_indexes {
        let _, covered = class_index_type(checker, source, origin, false, TYPE_STRING, name);
        if covered { return PropertyPresence.Present, "", true; }
    }
    return PropertyPresence.Missing, if closest < 0 { "" } else { checker.class_members[closest].name }, false;
}

fn named_union_property(checker: Checker&, source: const u8[:], span: Span, name: const u8[:],
                        instantiated: bool = false) -> PropertyPresence, const u8[:], bool {
    let origin, _ = class_annotation_origin(checker, source, span.start, span.end);
    if origin >= 0 && checker.all_declarations[origin].class_declaration {
        if !instantiated && checker.all_declarations[origin].generic_count != 0 { return PropertyPresence.Unknown, "", false; }
        return instance_property_presence(checker, source, origin, name);
    }
    let presence, _ = object_property_presence(checker, source, checker.declarations, span, name, 12);
    if presence != PropertyPresence.Missing { return presence, "", false; }
    let first, last = object_member_span(checker, source, checker.declarations, span.start, span.end);
    let closest = field_suggestion(checker, source, Span { start: first, end: last }, name);
    return presence, if closest < 0 { "" } else { object_member_name(source, checker.type_members[closest].token) }, false;
}

fn named_variant_presence(checker: Checker&, source: const u8[:], owner: i64, span: Span,
                          filter: DiscriminantFilter) -> PropertyPresence {
    if filter.previous_guard >= 0 || filter.previous_conjunction >= 0 { return PropertyPresence.Unknown; }
    let key = object_member_name(source, filter.key);
    let receiver = DeclaredType { file: checker.file_id, syntax: span, owner: checker.declaration_base + owner };
    let member = declared_member(checker, receiver, key, -1, 12);
    if filter.property_presence {
        if member.optional { return PropertyPresence.Present; }
        if !member.present {
            let known, _, _ = named_union_property(checker, source, span, key);
            if known != PropertyPresence.Missing { return PropertyPresence.Unknown; }
        }
        return if member.present != filter.exclude { PropertyPresence.Present } else { PropertyPresence.Missing };
    }
    if !member.present || member.optional || filter.literal.kind == TokenKind.End { return PropertyPresence.Unknown; }
    var file, literal = declared_field_literal(checker, member.field);
    if member.annotation.file >= 0 {
        let view = resolve_declared_type(checker, member.annotation);
        if view.file < 0 || view.nominal || view.syntax.start + 1 != view.syntax.end { return PropertyPresence.Unknown; }
        let part = declared_type_members(checker, view.file)[view.syntax.start];
        if part.kind != TypeSyntaxKind.Name || !plain_discriminant_literal(declared_type_source(checker, view.file), part.token) {
            return PropertyPresence.Unknown;
        }
        file = view.file;
        literal = part.token;
    }
    if file < 0 { return PropertyPresence.Unknown; }
    let text = declared_type_source(checker, file);
    var selected = flow_discriminant_accepts_literal(checker, source, filter, text, literal);
    var previous = filter.previous_exclusion;
    while !selected && previous >= 0 {
        let excluded = checker.flow_discriminants[previous];
        selected = flow_discriminant_accepts_literal(checker, source, excluded, text, literal);
        previous = excluded.previous_exclusion;
    }
    return if selected != filter.exclude { PropertyPresence.Present } else { PropertyPresence.Missing };
}

fn error_instance_name(checker: Checker&, source: const u8[:], owner: i64, receiver: i64) -> const u8[:], bool {
    let expressions = checker.expressions;
    var index = receiver;
    if expressions[index].kind == ExpressionKind.Leaf {
        let first, last, _ = expression_annotation(checker, source, checker.declarations, expressions, owner, index);
        if first < last {
            let item .= checker.type_members[first];
            if first + 1 != last || item.kind != TypeSyntaxKind.Name || item.keyof ||
               !unshadowed_standard_type(checker, source, item.token) { return "", false; }
            let name = source[item.token.start..item.token.end];
            return if standard_error_name(name) { name } else { "" }, false;
        }
        index = prior_variable_initializer(checker, source, expressions, owner, index, expressions[index].token.start, false);
        if index < 0 { return "", false; }
        index = ungroup(expressions, index);
    }
    let call .= expressions[index];
    if call.kind != ExpressionKind.Call || call.type_arguments != 0 || call.spread_arguments { return "", false; }
    let name = standard_error_constructor(checker, source, owner, call.left);
    return name, call.alternate > 1 && name != "AggregateError";
}

fn check_error_cause(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                     receiver: i64, token: Token) {
    if contains(checker.interface_heads, "Error") || global_binding(checker, "Error").has_type { return; }
    let name, failed_overload = error_instance_name(checker, source, owner, receiver);
    if name.len == 0 { return; }
    if name == "Error" {
        check_standard_instance_member(checker, source, path, owner, receiver, token, name);
        return;
    }
    if contains(checker.interface_heads, name) || global_binding(checker, name).has_type ||
       object_flow_discriminant(checker, source, checker.declarations, checker.expressions, owner, receiver) >= 0 { return; }
    var display: u8[>..] = [];
    display.append(name);
    // On arity failure the inherited call signature contributes its Error result.
    if failed_overload { display.append(" & Error"); }
    seek_diagnostic(checker, source, token.start);
    report_missing_property(checker.diagnostics, path, checker.position, "cause", display);
    checker.failed = true;
}

// Object and Function leave an any input unchanged. An empty object type
// and the lowercase object keyword instead restrict access to Object members.
fn standard_predicate_target(checker: Checker&, source: const u8[:], start: i64, end: i64) -> const u8[:] {
    if start < 0 || start + 1 != end { return ""; }
    let node .= checker.type_members[start];
    if node.keyof || node.base_end != end || node.end != end { return ""; }
    if node.kind == TypeSyntaxKind.Object { return "{}"; }
    if node.kind != TypeSyntaxKind.Name { return ""; }
    let name = source[node.token.start..node.token.end];
    if name == "object" { return name; }
    if (name == "Date" || name == "Error" || name == "RegExp") &&
       unshadowed_standard_type(checker, source, node.token) && !global_binding(checker, name).has_type { return name; }
    return "";
}

fn guarded_standard_object(checker: Checker&, source: const u8[:], owner: i64, root: i64) -> const u8[:] {
    if owner < 0 || checker.flow_facts.len == 0 || checker.expressions[root].kind != ExpressionKind.Leaf { return ""; }
    let slot = saved_flow_slot(checker, source, checker.declarations[owner], checker.expressions, root);
    if slot < 0 { return ""; }
    let value = flow_at(checker, slot, root).value;
    if value < 0 { return ""; }
    let fact .= checker.flow_values[value];
    if fact.kind != FlowValueKind.Narrow || fact.right < 0 { return ""; }
    return standard_predicate_target(checker, source, fact.right + 1, checker.type_members[fact.right].end);
}

fn check_standard_instance_member(checker: Checker&, source: const u8[:], path: const u8[:],
                                  owner: i64, receiver: i64, token: Token, known: const u8[:] = "",
                                  label: const u8[:] = "") -> bool {
    let root = ungroup(checker.expressions, receiver);
    let instance = if known.len > 0 { known } else { narrowed_instance_name(checker, source, owner, root) };
    if instance != "Error" && instance != "Date" && instance != "RegExp" && instance != "{}" && instance != "object" { return false; }
    if contains(checker.aliases, instance) || global_binding(checker, instance).has_type { return false; }
    let name = source[token.start..token.end];
    let members = if instance != "Error" { standard_member_names(instance) }
                  else if (checker.libraries & LIB_ERROR_OPTIONS) != 0 { "cause message name stack" }
                  else { "message name stack" };
    if object_prototype_property(name) || contains_sorted_name(members, name) { return true; }
    let filter = object_flow_discriminant(checker, source, checker.declarations, checker.expressions, owner, root);
    if filter >= 0 {
        let fact .= checker.flow_discriminants[filter];
        if fact.property_presence && !fact.exclude && object_member_name(source, fact.key) == name { return true; }
    }
    seek_diagnostic(checker, source, token.start);
    let display = if label.len > 0 { label } else { instance };
    if instance == "Error" && name == "cause" {
        report_library_member(checker.diagnostics, path, checker.position, name, display, "es2022");
    } else {
        report_missing_property(checker.diagnostics, path, checker.position, name, display, primitive_suggestion(name, members));
    }
    checker.failed = true;
    return true;
}

// A call without inference candidates instantiates the result with its
// constraint. Explicit arguments and defaults take precedence.
fn member_constraint(checker: Checker&, source: const u8[:], owner: i64, root: i64, declared: Span) -> i64 {
    let nodes = checker.type_members;
    let expressions = checker.expressions;
    let input .= expressions[root];
    var syntax = declared;
    var generics = Span { start: 0, end: 0 };
    let call = input.kind == ExpressionKind.Call;
    if call {
        if input.construct || input.optional || input.type_arguments != 0 || input.alternate != 0 ||
           expressions[input.left].kind != ExpressionKind.Leaf { return -1; }
        let first, last, _ = expression_annotation(checker, source, checker.declarations, expressions, owner, input.left);
        if first >= last || nodes[first].kind != TypeSyntaxKind.Object || nodes[first].base_end != last { return -1; }
        let signature, creates, _ = assignment_signature(checker, source, Span { start: first, end: last });
        if creates || signature.generic_count == 0 || signature.parameters.start != signature.parameters.end { return -1; }
        generics = signature.generics;
        syntax = signature.returns;
    } else {
        if !signature_atom(checker, syntax) || input.kind != ExpressionKind.Leaf || input.token.kind != TokenKind.Identifier ||
           !explicit_operand_parameter(checker, source, owner, root) { return -1; }
        let slot = saved_flow_slot(checker, source, checker.declarations[owner], expressions, root);
        if !uses_declared_operand_type(checker, slot, root) { return -1; }
    }
    return named_constraint_target(checker, source, owner, syntax, generics);
}

fn named_constraint_target(checker: Checker&, source: const u8[:], owner: i64, declared: Span, generics: Span) -> i64 {
    let nodes = checker.type_members;
    let call = generics.start < generics.end;
    var syntax = declared;
    var parameter = -1;
    for depth in 12 {
        if !signature_atom(checker, syntax) { return -1; }
        let part = nodes[syntax.start].token;
        let name = source[part.start..part.end];
        parameter = if call { find_type_parameter(nodes, source, name, generics.start, generics.end) }
                    else { index_parameter_binding(checker, source, name) };
        if parameter < 0 && !call && checker.this_class >= 0 && owner >= 0 && checker.declarations[owner].class_member &&
           !checker.declarations[owner].static_member {
            let parent .= checker.declarations[checker.this_class];
            parameter = find_type_parameter(nodes, source, name, parent.generic_start, parent.generic_end);
        }
        if parameter < 0 { return if depth == 0 { -1 } else { syntax.start }; }
        if call && nodes[parameter].base_end != nodes[parameter].end { return -1; }
        syntax = parameter_constraint(checker, parameter);
    }
    return -1;
}

// Indexing T & { [P in keyof T]: Row } with keyof T retains the members
// of Row even when the other component, T[keyof T], is still unknown.
fn mapped_index_field(checker: Checker&, source: const u8[:], owner: i64, root: i64) -> DeclaredType {
    let expressions = checker.expressions;
    let field .= expressions[root];
    let empty = DeclaredType {};
    if owner < 0 || field.kind != ExpressionKind.Property || field.optional { return empty; }
    let element .= expressions[ungroup(expressions, field.left)];
    let function .= checker.declarations[owner];
    if element.kind != ExpressionKind.Element || element.right < 0 || element.optional ||
       function.generic_start + 1 != function.generic_end { return empty; }
    let nodes = checker.type_members;
    let first, last, _ = expression_annotation(checker, source, checker.declarations, expressions, owner, element.right);
    if first + 1 != last || nodes[first].kind != TypeSyntaxKind.Name || !nodes[first].keyof { return empty; }
    let key = nodes[first].token;
    let name = source[key.start..key.end];
    if !spells(source, nodes[function.generic_start].token, name) { return empty; }
    let view = resolve_declared_type(checker, declared_value_type(checker, source, owner, element.left, 5));
    if view.file != checker.file_id || view.nominal || view.array { return empty; }
    let start = view.syntax.start;
    let end = view.syntax.end;
    if end - start != 5 || nodes[start].kind != TypeSyntaxKind.Name || nodes[start].keyof ||
       nodes[start].end != start + 1 { return empty; }
    let base = nodes[start].token;
    let map .= nodes[start + 1];
    let parameter .= nodes[start + 2];
    let keys .= nodes[start + 3];
    let value .= nodes[start + 4];
    if map.kind != TypeSyntaxKind.Mapped || !map.intersection || map.end != end || map.base_end != end ||
       parameter.kind != TypeSyntaxKind.MappedKey || parameter.optional ||
       keys.kind != TypeSyntaxKind.Name || !keys.keyof || !spells(source, keys.token, source[base.start..base.end]) ||
       value.kind != TypeSyntaxKind.Name || value.keyof || value.intersection ||
       !scan_spells(source, keys.token.end, "]") { return empty; }
    // Follow the alias and any explicit factory arguments back to the
    // parameter that supplied the key. Its spelling alone is insufficient.
    var actual = declared_type_slice(view, start, start + 1);
    for _ in 5 {
        if actual.owner == checker.declaration_base + owner { break; }
        let token = nodes[actual.syntax.start].token;
        let next, _ = declared_generic_argument(checker, actual, source[token.start..token.end]);
        if next.file != checker.file_id || next.syntax.start + 1 != next.syntax.end ||
           nodes[next.syntax.start].kind != TypeSyntaxKind.Name || nodes[next.syntax.start].keyof { return empty; }
        actual = next;
    }
    if actual.owner != checker.declaration_base + owner || !spells(source, nodes[actual.syntax.start].token, name) {
        return empty;
    }
    let member = declared_member(checker, declared_type_slice(view, end - 1, end),
                                 object_member_name(source, field.token), -1, 6);
    if !member.present || member.optional { return empty; }
    return member.annotation;
}

fn same_indexed_field(checker: Checker&, source: const u8[:], root: i64, receiver: i64) -> bool {
    let expressions = checker.expressions;
    let field .= expressions[receiver];
    if object_member_name(source, field.token) != object_member_name(source, expressions[root].token) { return false; }
    let guarded .= expressions[ungroup(expressions, field.left)];
    let actual .= expressions[ungroup(expressions, expressions[root].left)];
    return guarded.right >= 0 && same_key_reference(source, expressions, guarded.left, actual.left) &&
           same_key_reference(source, expressions, guarded.right, actual.right);
}

fn check_bounded_standard_member(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                                 receiver: i64, declared: Span, token: Token) {
    let root = ungroup(checker.expressions, receiver);
    if declared.start == declared.end && checker.expressions[root].kind == ExpressionKind.Property {
        let view = mapped_index_field(checker, source, owner, root);
        if view.file != checker.file_id || view.syntax.start + 1 != view.syntax.end { return; }
        let field .= checker.type_members[view.syntax.start];
        let key = source[token.start..token.end];
        if field.kind != TypeSyntaxKind.Name || field.keyof || !spells(source, field.token, "Function") ||
           !unshadowed_standard_type(checker, source, field.token) || contains(checker.interface_heads, "Function") ||
           global_binding(checker, "Function").has_type || function_library_property(checker.libraries, key) ||
           object_prototype_property(key) ||
           !unrefined_object_receiver(checker, source, checker.declarations, checker.expressions, owner, root) { return; }
        var display = Diagnostics {};
        display.text.append("Function");
        for entry in checker.module_property_guards[..checker.module_property_guard_count] {
            if entry.symbol >= -1 || !same_indexed_field(checker, source, root, -2 - entry.symbol) { continue; }
            let present = object_member_name(source, entry.key);
            if present == key { return; }
            if function_library_property(checker.libraries, present) || object_prototype_property(present) { continue; }
            display.text.append(" & Record<");
            if !append_jsx_string_literal(source, entry.key, display) { return; }
            display.text.append(", unknown>");
        }
        let members = if (checker.libraries & LIB_ES2015_CORE) != 0 { "apply arguments bind call caller length name prototype" }
                      else { "apply arguments bind call caller length prototype" };
        seek_diagnostic(checker, source, token.start);
        report_missing_property(checker.diagnostics, path, checker.position, key, display.text, primitive_suggestion(key, members));
        checker.failed = true;
        return;
    }
    let bound = member_constraint(checker, source, owner, root, declared);
    if bound < 0 { return; }
    let part = checker.type_members[bound].token;
    let name = source[part.start..part.end];
    if (name != "Date" && name != "RegExp" && name != "Error") ||
       !unshadowed_standard_type(checker, source, part) || contains(checker.interface_heads, name) { return; }
    let call = checker.expressions[root].kind == ExpressionKind.Call;
    let label = if call { part } else { checker.type_members[declared.start].token };
    check_standard_instance_member(checker, source, path, owner, root, token, name, source[label.start..label.end]);
}

fn constrained_method_result(checker: Checker&, source: const u8[:], owner: i64, callee: const Expression&) -> u8 {
    let expressions = checker.expressions;
    let root = ungroup(expressions, callee.left);
    if expressions[root].kind != ExpressionKind.Leaf { return TYPE_UNKNOWN; }
    var key = callee.token;
    if callee.kind == ExpressionKind.Element {
        if callee.right < 0 || expressions[callee.right].kind != ExpressionKind.Leaf ||
           expressions[callee.right].token.kind != TokenKind.String { return TYPE_UNKNOWN; }
        key = expressions[callee.right].token;
    }
    let first, last, _ = expression_annotation(checker, source, checker.declarations, expressions, owner, root);
    let bound = member_constraint(checker, source, owner, root, Span { start: first, end: last });
    if bound < 0 { return TYPE_UNKNOWN; }
    let origin, _ = class_annotation_origin(checker, source, bound, bound + 1);
    if origin < 0 || !checker.all_declarations[origin].class_declaration { return TYPE_UNKNOWN; }
    let index = lookup_local_method(checker, source, origin, false, object_member_name(source, key), false, DeclaredType {}, true);
    if index < 0 { return TYPE_UNKNOWN; }
    let method .= checker.declarations[index];
    if method.async_function || method.generator || method.generic_count > 0 ||
       method.parameter_start != method.parameter_end || method.type_start + 1 != method.type_end { return TYPE_UNKNOWN; }
    return primitive_type(source, checker.type_members[method.type_start].token);
}

fn class_primitive_pair(checker: Checker&, source: const u8[:], annotation: Span) -> i64, u8 {
    if !checker.has_class_binding || annotation.start < 0 || annotation.start + 2 != annotation.end { return -1, TYPE_UNKNOWN; }
    var member = -1;
    var scalar = TYPE_UNKNOWN;
    for index in annotation.start..annotation.end {
        let part .= checker.type_members[index];
        if part.kind != TypeSyntaxKind.Name || part.token.kind != TokenKind.Identifier ||
           part.end != index + 1 || part.keyof || part.intersection { return -1, TYPE_UNKNOWN; }
        let types = primitive_type(source, part.token);
        if types == TYPE_STRING || types == TYPE_NUMBER || types == TYPE_BOOLEAN { scalar = types; }
        else { member = index; }
    }
    if member < 0 || scalar == TYPE_UNKNOWN { return -1, TYPE_UNKNOWN; }
    let origin, _ = class_annotation_origin(checker, source, member, member + 1);
    if origin < 0 || !checker.all_declarations[origin].class_declaration ||
       checker.all_declarations[origin].generic_count != 0 { return -1, TYPE_UNKNOWN; }
    return member, scalar;
}

fn check_class_primitive_member(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                               receiver: i64, annotation: Span, token: Token) -> bool {
    let member, scalar = class_primitive_pair(checker, source, annotation);
    if member < 0 { return false; }
    let root = ungroup(checker.expressions, receiver);
    if checker.expressions[root].kind != ExpressionKind.Leaf { return false; }
    let slot = saved_flow_slot(checker, source, checker.declarations[owner], checker.expressions, root);
    if slot < 0 { return false; }
    if is_module_flow_slot(checker, slot) {
        let binding = module_value_reference(checker, source, checker.expressions, owner, root);
        if binding < 0 || checker.declarations[binding].initializer >= 0 { return false; }
    }
    let fact = flow_at(checker, slot, root);
    let name = object_member_name(source, token);
    // Joining a narrowed branch with its input restores the original union.
    var current = fact.value;
    while current >= 0 {
        let join .= checker.flow_values[current];
        if join.kind != FlowValueKind.Join { break; }
        if join.left < 0 || join.right < 0 { current = -1; break; }
        let left .= checker.flow_values[join.left];
        let right .= checker.flow_values[join.right];
        if left.kind == FlowValueKind.Narrow && left.left == join.right { current = join.right; }
        else if right.kind == FlowValueKind.Narrow && right.left == join.left { current = join.left; }
        else { return false; }
    }
    if current >= 0 {
        let flow .= checker.flow_values[current];
        if flow.kind != FlowValueKind.Narrow || flow.mask != TYPE_NEVER || flow.instance_constructor < 0 { return false; }
        seek_diagnostic(checker, source, token.start);
        report_missing_property(checker.diagnostics, path, checker.position, name, "never");
        checker.failed = true;
        return true;
    }
    if fact.discriminant >= 0 || fact.array ||
       object_flow_discriminant(checker, source, checker.declarations, checker.expressions, owner, root) >= 0 ||
       contains_sorted_name(primitive_members(scalar), name) { return false; }
    let presence, _, indexed = named_union_property(checker, source, Span { start: member, end: member + 1 }, name);
    if presence != PropertyPresence.Present || indexed { return false; }
    var display = Diagnostics {};
    append_type(display, scalar);
    display.text.append(" | ");
    append_token(source, checker.type_members[member].token, display.text);
    report_missing_union_member(checker, source, path, token, display.text,
                                if scalar == TYPE_BOOLEAN { "false" } else { primitive_name(scalar) });
    return true;
}

fn report_missing_union_member(checker: Checker&, source: const u8[:], path: const u8[:], token: Token,
                               union_name: const u8[:], missing: const u8[:], suggestion: const u8[:] = "",
                               missing_dom: bool = false) {
    let name = object_member_name(source, token);
    seek_diagnostic(checker, source, token.start);
    let message = checker.diagnostics;
    report_missing_property(message, path, checker.position, name, union_name, suggestion, missing_dom);
    message.text.append("  Property '");
    message.text.append(name);
    message.text.append("' does not exist on type '");
    message.text.append(missing);
    message.text.append("'.\n");
    checker.failed = true;
}

// Flow preparation can identify the initializer before checking its key.
fn indexed_field_initializer(checker: Checker&, source: const u8[:], local: i64) -> i64 {
    if local < 0 || checker.no_unchecked_indexed_access || checker.arrow_scopes.len > 0 { return -1; }
    let variable .= checker.locals[local];
    if variable.type_start != variable.type_end || variable.initializer < 0 || variable.binding_root >= 0 { return -1; }
    let expressions = checker.expressions;
    let index = ungroup(expressions, variable.initializer);
    let access .= expressions[index];
    if access.kind != ExpressionKind.Element || access.optional || access.right < 0 { return -1; }
    let field .= expressions[ungroup(expressions, access.left)];
    return if field.kind == ExpressionKind.Property && !field.optional &&
              spells(source, expressions[field.left].token, "this") { index } else { -1 };
}

// For this.field[key] with a key constrained to keyof T, a sole string
// index signature on T supplies the upper bound of the inferred read.
fn indexed_field_constraint(checker: Checker&, source: const u8[:], owner: i64, local: i64) -> Span {
    let empty = Span { start: 0, end: 0 };
    if owner < 0 || !checker.declarations[owner].class_member || checker.declarations[owner].generic_count == 0 { return empty; }
    let index = indexed_field_initializer(checker, source, local);
    if index < 0 { return empty; }
    let expressions = checker.expressions;
    let access .= expressions[index];
    let field .= expressions[ungroup(expressions, access.left)];
    let parent, static = method_this_receiver(checker, source, expressions, owner);
    if parent < 0 || static || parent != checker.this_class { return empty; }
    let class .= checker.declarations[parent];
    let origin = checker.declaration_base + parent;
    let prop = lookup_class_member_key(checker, source, origin, false, object_member_name(source, field.token), SymbolSource.None);
    if prop <= origin || prop > origin + class.class_member_count { return empty; }
    let member .= checker.all_declarations[prop];
    if member.function_declaration || scan_spells(source, member.name.end, "?") { return empty; }
    var start = member.type_start;
    var end = member.type_end;
    if start == end && member.initializer >= 0 {
        let initial .= expressions[ungroup(expressions, member.initializer)];
        if initial.kind != ExpressionKind.TypeAssertion { return empty; }
        start = initial.type_start;
        end = initial.type_end;
    }
    let nodes = checker.type_members;
    if start + 1 != end || nodes[start].kind != TypeSyntaxKind.Name || nodes[start].keyof { return empty; }
    let name = object_member_name(source, nodes[start].token);
    let method .= checker.declarations[owner];
    let parameter = find_type_parameter(nodes, source, name, class.generic_start, class.generic_end);
    if parameter < 0 || type_parameter_in(nodes, source, name, method.generic_start, method.generic_end) { return empty; }
    let key = operand_type_parameter(checker, source, owner, access.right);
    if key < method.generic_start || key >= method.generic_end { return empty; }
    let keys = parameter_constraint(checker, key);
    if keys.start + 1 != keys.end || !nodes[keys.start].keyof || !spells(source, nodes[keys.start].token, name) { return empty; }
    let bound = parameter_constraint(checker, parameter);
    if bound.start + 1 >= bound.end { return empty; }
    let record .= nodes[bound.start];
    if record.kind != TypeSyntaxKind.Object || record.keyof || record.base_end != bound.end { return empty; }
    let signature .= nodes[bound.start + 1];
    if signature.kind != TypeSyntaxKind.IndexSignature || signature.arguments != 1 || signature.invalid_index_parameter ||
       signature.end != bound.end || signature.base_end >= bound.end ||
       broad_index_keys(source, nodes, bound.start + 2, signature.base_end) != TYPE_STRING { return empty; }
    return Span { start: signature.base_end, end: bound.end };
}

fn check_indexed_class_member(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                              receiver: i64, local: i64, token: Token) {
    let span = indexed_field_constraint(checker, source, owner, local);
    let nodes = checker.type_members;
    if span.start >= span.end || nodes[span.start].end >= span.end ||
       !unrefined_object_receiver(checker, source, checker.declarations, checker.expressions, owner, receiver) { return; }
    let name = object_member_name(source, token);
    if object_prototype_property(name) { return; }
    var first = IteratorClass {};
    var second = IteratorClass {};
    var missing = -1;
    var index = span.start;
    for position in 2 {
        if index >= span.end { return; }
        let end = nodes[index].end;
        let origin, args = class_annotation_origin(checker, source, index, end);
        if origin < checker.declaration_base || origin >= checker.declaration_base + checker.declarations.len ||
           !checker.all_declarations[origin].class_declaration || checker.all_declarations[origin].generic_count != 1 ||
           !signature_atom(checker, args) || primitive_type(source, nodes[args.start].token) == TYPE_UNKNOWN { return; }
        let presence, suggestion, _ = named_union_property(checker, source, Span { start: index, end: end }, name, true);
        if presence == PropertyPresence.Unknown || suggestion.len > 0 { return; }
        if presence == PropertyPresence.Missing {
            if missing >= 0 { return; }
            missing = origin;
        }
        let variant = IteratorClass { origin: origin, arguments: args };
        if position == 0 { first = variant; }
        else { second = variant; }
        index = end;
    }
    if index != span.end || missing < 0 || first.origin == second.origin { return; }
    if compare(object_member_name(source, checker.all_declarations[first.origin].name),
               object_member_name(source, checker.all_declarations[second.origin].name)) > 0 {
        let prior = first;
        first = second;
        second = prior;
    }
    var display = Diagnostics {};
    append_iterator_class(checker, source, first, display.text);
    let split = display.text.len;
    display.text.append(" | ");
    append_iterator_class(checker, source, second, display.text);
    if split == 0 || display.text.len == split + 3 { return; }
    let absent = if first.origin == missing { display.text[..split] } else { display.text[split + 3..] };
    report_missing_union_member(checker, source, path, token, display.text, absent);
}

// A constructor write selects a constituent until the next assignment.
// If an enclosing guard excludes that constituent, the receiver is never.
fn check_excluded_class_instance(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                                 receiver: i64, target: i64, token: Token, annotation: Span) {
    if !checker.values[target].tracked_union || receiver >= checker.saved_facts.len { return; }
    let saved = checker.saved_facts[receiver];
    if saved.slot < 0 || saved.slot != checker.values[target].module_flow_slot { return; }
    var index = saved.fact.value;
    while index >= 0 {
        let flow .= checker.flow_values[index];
        if flow.kind != FlowValueKind.Narrow || flow.instance_constructor >= -1 { break; }
        index = flow.left;
    }
    if index == saved.fact.value { return; }
    var input = checker.declarations[target].initializer;
    if index >= 0 {
        let write .= checker.flow_values[index];
        if write.kind != FlowValueKind.Assignment || write.operator != '=' || write.left < 0 { return; }
        input = write.left;
    }
    let expressions = checker.expressions;
    let value .= expressions[ungroup(expressions, input)];
    if !value.construct || value.kind != ExpressionKind.Call { return; }
    let instance = class_value_origin(checker, source, expressions, owner, value.left);
    if instance < 0 || !checker.all_declarations[instance].class_declaration { return; }
    var selected = -1;
    var member = -1;
    for at in annotation.start..annotation.end {
        let part .= checker.type_members[at];
        if part.kind != TypeSyntaxKind.Name || part.intersection || part.end != at + 1 || part.keyof { return; }
        let origin, _ = class_annotation_origin(checker, source, at, at + 1);
        if origin < checker.declaration_base || origin >= checker.declaration_base + checker.declarations.len ||
           !checker.all_declarations[origin].class_declaration || checker.all_declarations[origin].generic_count != 0 { return; }
        if origin == instance || derives_from_class(checker, instance, origin) {
            if selected >= 0 { return; }
            selected = origin;
            member = at;
        }
    }
    if selected < 0 { return; }
    let name = object_member_name(source, token);
    var current = saved.fact.value;
    while current != index {
        let flow .= checker.flow_values[current];
        let excluded = class_value_origin(checker, source, expressions, owner, -2 - flow.instance_constructor);
        if excluded < 0 { return; }
        if selected == excluded || derives_from_class(checker, selected, excluded) {
            seek_diagnostic(checker, source, token.start);
            report_missing_property(checker.diagnostics, path, checker.position, name, "never");
            checker.failed = true;
            return;
        }
        current = flow.left;
    }
    let presence, suggestion, _ = named_union_property(checker, source, Span { start: member, end: member + 1 }, name);
    if presence == PropertyPresence.Missing && !object_prototype_property(name) {
        seek_diagnostic(checker, source, token.start);
        report_missing_property(checker.diagnostics, path, checker.position, name,
                                object_member_name(source, checker.all_declarations[selected].name), suggestion);
        checker.failed = true;
    }
}

fn insert_union_class(checker: Checker&, source: const u8[:], origins: i64[>..<]&, origin: i64) -> bool {
    let name = object_member_name(source, checker.all_declarations[origin].name);
    var index = origins.len;
    origins.push(origin);
    while index > 0 {
        let prior = origins[index - 1];
        if prior == origin { return false; }
        if compare(object_member_name(source, checker.all_declarations[prior].name), name) <= 0 { break; }
        origins[index] = prior;
        index -= 1;
    }
    origins[index] = origin;
    return true;
}

fn append_union_classes(checker: Checker&, source: const u8[:], origins: const i64[:], display: Diagnostics&) {
    for origin in origins {
        if display.text.len > 0 { display.text.append(" | "); }
        append_token(source, checker.all_declarations[origin].name, display.text);
    }
}

fn check_union_visibility(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                          receiver: i64, token: Token, annotation: Span) {
    if !checker.has_class_binding || annotation.start < 0 || annotation.start >= annotation.end ||
       checker.arrow_scopes.len > 0 || source[token.start] == '#' { return; }
    let context .= checker.declarations[owner];
    if !context.function_declaration && (!context.executable_statement || context.body < 0 ||
       checker.statements[context.body].kind != StatementKind.Expression) { return; }
    let key = object_member_name(source, token);
    if object_prototype_property(key) ||
       !unrefined_object_receiver(checker, source, checker.declarations, checker.expressions, owner, receiver) { return; }
    let alias = annotation.start + 1 == annotation.end;
    let span = if alias { contextual_type_span(checker, source, annotation.start, annotation.end) } else { annotation };
    if span.start < 0 || span.start + 1 >= span.end { return; }
    let target = module_value_reference(checker, source, checker.expressions, owner, receiver);
    if target >= 0 && checker.declarations[target].initializer >= 0 { return; }
    check_restricted_union_member(checker, source, path, token, key, span, owner, if alias { annotation.start } else { -1 });
}

// Distinct restricted declarations cannot form a common property. A shared
// inherited declaration needs a visibility check only for value accesses.
fn check_restricted_union_member(checker: Checker&, source: const u8[:], path: const u8[:], token: Token,
                                 key: const u8[:], span: Span, owner: i64 = -1, alias: i64 = -1) {
    let nodes = checker.type_members;
    var origins: i64[>..<] = [];
    var first = -1;
    var shared = true;
    var restricted = ClassPropertyName { name: key };
    for at in span.start..span.end {
        let part .= nodes[at];
        if part.kind != TypeSyntaxKind.Name || part.intersection || part.end != at + 1 || part.keyof { return; }
        let origin, _ = class_annotation_origin(checker, source, at, at + 1);
        if origin < checker.declaration_base || origin >= checker.declaration_base + checker.declarations.len ||
           !checker.all_declarations[origin].class_declaration || checker.all_declarations[origin].generic_count != 0 ||
           !insert_union_class(checker, source, origins, origin) { return; }
        collect_class_members(checker, origin);
        var found = -1;
        for &member in checker.class_members[checker.class_members_range.start..checker.class_members_range.end] {
            if member.static_member || member.name != key { continue; }
            found = member.declaration;
            if member.visibility != 0 { restricted = member; }
            break;
        }
        if found < 0 { return; }
        if first < 0 { first = found; }
        else if found != first { shared = false; }
    }
    if restricted.visibility == 0 { return; }
    if shared {
        if owner >= 0 { check_member_visibility(checker, source, path, token, owner, origins[0], restricted, false); }
        return;
    }
    var display = Diagnostics {};
    if alias >= 0 { append_token(source, nodes[alias].token, display.text); }
    else { append_union_classes(checker, source, origins, display); }
    seek_diagnostic(checker, source, token.start);
    report_missing_property(checker.diagnostics, path, checker.position, key, display.text);
    checker.failed = true;
}

// A negative instanceof test still admits undefined for a variable
// without an initializer. On that path the missing-member diagnostic
// uses the declared union in display order.
fn check_unassigned_class_union(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                                receiver: i64, token: Token, annotation: Span) {
    if !checker.strict_null_checks || !checker.has_class_binding || annotation.start < 0 ||
       annotation.start + 1 >= annotation.end || checker.declarations[owner].function_declaration ||
       checker.arrow_scopes.len > 0 { return; }
    let target = module_value_reference(checker, source, checker.expressions, owner, receiver);
    if target < 0 || target >= owner { return; }
    let variable .= checker.declarations[target];
    if variable.type_start != annotation.start || variable.type_end != annotation.end { return; }
    if variable.initializer >= 0 {
        check_excluded_class_instance(checker, source, path, owner, receiver, target, token, annotation);
        return;
    }
    var left = -1;
    var right = -1;
    if !unassigned_module_read(checker, source, owner, target, receiver, false, false, false) {
        if receiver >= checker.saved_facts.len { return; }
        let value = checker.saved_facts[receiver].fact.value;
        if value < 0 { return; }
        let join .= checker.flow_values[value];
        if join.kind != FlowValueKind.Join || join.left < 0 || join.right < 0 { return; }
        let a .= checker.flow_values[join.left];
        let b .= checker.flow_values[join.right];
        if a.kind != FlowValueKind.Narrow || b.kind != FlowValueKind.Narrow || a.left != b.left ||
           a.instance_constructor < 0 || b.instance_constructor < 0 { return; }
        left = class_value_origin(checker, source, checker.expressions, owner, a.instance_constructor);
        right = class_value_origin(checker, source, checker.expressions, owner, b.instance_constructor);
        if left < 0 || right < 0 || left == right { return; }
    }
    let key = object_member_name(source, token);
    if object_prototype_property(key) { return; }
    let nodes = checker.type_members;
    var origins: i64[>..<] = [];
    var missing = -1;
    for at in annotation.start..annotation.end {
        let part .= nodes[at];
        if part.kind != TypeSyntaxKind.Name || part.intersection || part.end != at + 1 || part.keyof { return; }
        let origin, _ = class_annotation_origin(checker, source, at, at + 1);
        if origin < checker.declaration_base || origin >= checker.declaration_base + checker.declarations.len ||
           !checker.all_declarations[origin].class_declaration { return; }
        if left >= 0 && origin != left && origin != right {
            if derives_from_class(checker, origin, left) || derives_from_class(checker, origin, right) { return; }
            continue;
        }
        let presence, _, _ = named_union_property(checker, source, Span { start: at, end: at + 1 }, key);
        if presence == PropertyPresence.Unknown { return; }
        if presence == PropertyPresence.Missing && (missing < 0 ||
           compare(object_member_name(source, checker.all_declarations[origin].name),
                   object_member_name(source, checker.all_declarations[missing].name)) < 0) { missing = origin; }
        if !insert_union_class(checker, source, origins, origin) { return; }
    }
    if missing < 0 || (left >= 0 && origins.len != 2) { return; }
    var display = Diagnostics {};
    append_union_classes(checker, source, origins, display);
    report_missing_union_member(checker, source, path, token, display.text,
                                object_member_name(source, checker.all_declarations[missing].name));
}

// An unassigned read falls back to the declared union, even after a
// negative typeof guard. Resolve the array base without expanding its
// element type, which may be the union itself.
fn check_unassigned_array_union(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                                receiver: i64, token: Token, annotation: Span) {
    if !checker.strict_null_checks || annotation.start < 0 || annotation.start + 1 != annotation.end ||
       !signature_atom(checker, annotation) || checker.declarations[owner].function_declaration ||
       checker.arrow_scopes.len > 0 { return; }
    let nodes = checker.type_members;
    let alias = nodes[annotation.start].token;
    let type_name = source[alias.start..alias.end];
    let entry = get(checker.aliases, type_name);
    if entry == null || !checker.declarations[entry].alias { return; }
    let union = contextual_type_span(checker, source, annotation.start, annotation.end);
    if union.start + 2 != union.end || nodes[union.start + 1].intersection ||
       !signature_atom(checker, Span { start: union.start, end: union.start + 1 }) ||
       !signature_atom(checker, Span { start: union.start + 1, end: union.end }) { return; }
    let root = ungroup(checker.expressions, receiver);
    let target = module_value_reference(checker, source, checker.expressions, owner, root);
    if target < 0 || target >= owner || !unassigned_module_read(checker, source, owner, target, root, false, false, false) {
        return;
    }
    let first = primitive_type(source, nodes[union.start].token);
    let scalar = if first != TYPE_UNKNOWN { first } else { primitive_type(source, nodes[union.start + 1].token) };
    if scalar != TYPE_STRING && scalar != TYPE_NUMBER && scalar != TYPE_BOOLEAN { return; }
    let at = if first == TYPE_UNKNOWN { union.start } else { union.start + 1 };
    let origin, _ = class_annotation_origin(checker, source, at, at + 1);
    if origin < checker.declaration_base || origin >= checker.declaration_base + checker.declarations.len { return; }
    let declaration .= checker.all_declarations[origin];
    if !declaration.interface_type || declaration.generic_count != 0 || declaration.member_start >= 0 { return; }
    let shape = declaration_type_shape(nodes, declaration);
    if shape.start >= shape.end || interface_heritage_end(nodes, shape.start, shape.end) != shape.end { return; }
    let base .= nodes[shape.start];
    if base.kind != TypeSyntaxKind.Generic || base.arguments != 1 || base.base_end != shape.end ||
       (!spells(source, base.token, "Array") && !spells(source, base.token, "ReadonlyArray")) ||
       !unshadowed_standard_type(checker, source, base.token) || augmented_array(checker) { return; }
    let name = object_member_name(source, token);
    if object_prototype_property(name) { return; }
    if !contains_sorted_name(primitive_members(scalar), name) {
        report_missing_union_member(checker, source, path, token, type_name,
                                    if scalar == TYPE_BOOLEAN { "false" } else { primitive_name(scalar) });
    } else if !contains_sorted_name(ARRAY_MEMBERS, name) {
        report_missing_union_member(checker, source, path, token, type_name, object_member_name(source, declaration.name));
    }
}

// Module bindings can lack a flow slot even inside a predicate or the
// right side of &&. Only use the declared union for a direct, unconditional
// top-level access when no more precise flow type is available.
fn ambient_union_receiver(checker: Checker&, source: const u8[:], owner: i64, root: i64) -> bool {
    if owner < 0 || checker.arrow_scopes.len > 0 { return false; }
    let declaration .= checker.declarations[owner];
    let expressions = checker.expressions;
    var access = declaration.initializer;
    if declaration.executable_statement {
        let statement .= checker.statements[declaration.body];
        if statement.kind == StatementKind.Assignment { access = statement.child; }
        else if statement.kind == StatementKind.Expression { access = statement.expression; }
        else { return false; }
    }
    if access < 0 { return false; }
    access = ungroup(expressions, access);
    if expressions[access].kind == ExpressionKind.Call { access = ungroup(expressions, expressions[access].left); }
    let member .= expressions[access];
    if (member.kind != ExpressionKind.Property && member.kind != ExpressionKind.Element) ||
       ungroup(expressions, member.left) != root { return false; }
    let target = module_value_reference(checker, source, expressions, owner, root);
    if target < 0 { return false; }
    let binding .= checker.declarations[target];
    return binding.ambient && binding.initializer < 0 &&
           unrefined_object_receiver(checker, source, checker.declarations, checker.expressions, owner, root);
}

// A spelling suggestion must be available on every constituent, even if
// the closest spelling on the first interface is local to that interface.
fn common_union_suggestion(checker: Checker&, source: const u8[:], annotation: Span, first: i64,
                          key: const u8[:]) -> const u8[:] {
    let nodes = checker.type_members;
    let fields = declaration_type_shape(nodes, checker.all_declarations[first]);
    var closest = -1;
    var distance = (key.len * 2 / 5 + 1) * 10;
    var at = fields.start;
    while at < fields.end {
        let field .= nodes[at];
        if field.end <= at || field.end > fields.end { return ""; }
        if field.kind == TypeSyntaxKind.ObjectProperty {
            let candidate = object_member_name(source, field.token);
            let score = property_spelling_distance(key, candidate, distance);
            if score < distance {
                let presence, _ = object_property_presence(checker, source, checker.declarations, annotation, candidate, 16);
                if presence == PropertyPresence.Present { closest = at; distance = score; }
            }
        }
        at = field.end;
    }
    return if closest < 0 { "" } else { object_member_name(source, nodes[closest].token) };
}

fn check_ambient_union_property(checker: Checker&, source: const u8[:], path: const u8[:], annotation: Span,
                               token: Token, access: i64 = -1, alias: const u8[:] = "", primitive: bool = false) -> bool {
    let key = object_member_name(source, token);
    var origins: i64[>..<] = [];
    var literals: Token[>..<] = [];
    var pending: Span[>..<] = [];
    pending.push(annotation);
    var missing = -1;
    var present = false;
    var next = 0;
    while next < pending.len {
        let span = pending[next];
        next += 1;
        for at in span.start..span.end {
            let part .= checker.type_members[at];
            if part.kind != TypeSyntaxKind.Name || part.keyof || part.intersection || part.end != at+1 { return false; }
            let name = part.token;
            if name.kind == TokenKind.String {
                if access >= 0 || global_binding(checker, "String").has_type || contains(checker.aliases, "String") { return false; }
                literals.push(name);
                continue;
            }
            if name.kind != TokenKind.Identifier { return false; }
            let binding = type_view_target(checker, source, annotation_scope(checker, name), object_member_name(source, name));
            if binding < 0 || checker.declarations[binding].generic_count != 0 { return false; }
            if !checker.declarations[binding].interface_type {
                let nested = contextual_type_span(checker, source, at, at+1);
                if nested.start + 1 >= nested.end || pending.len >= 16 { return false; }
                for prior in pending { if prior.start == nested.start { return false; } }
                pending.push(nested);
                continue;
            }
            let origin = checker.declaration_base + binding;
            if !insert_union_class(checker, source, origins, origin) { return false; }
            let presence, _, _ = named_union_property(checker, source, Span { start: at, end: at+1 }, key);
            if presence == PropertyPresence.Unknown { return false; }
            if presence == PropertyPresence.Present { present = true; }
            else if missing < 0 || compare(object_member_name(source, name),
                                          object_member_name(source, checker.all_declarations[missing].name)) < 0 {
                missing = origin;
            }
        }
    }
    if primitive != (origins.len == 0) || origins.len + literals.len < 2 { return false; }
    if access >= 0 && !present { return false; }
    let string_missing = literals.len > 0 && !contains_sorted_name(STRING_MEMBERS, key);
    if !string_missing && missing < 0 { return false; }
    var display = Diagnostics {};
    if literals.len > 0 && !append_sorted_string_literals(source, literals, display) { return false; }
    append_union_classes(checker, source, origins, display);
    if access >= 0 {
        seek_diagnostic(checker, source, expression_start(checker.expressions, access));
        report_missing_object_index(checker.diagnostics, path, checker.position, display.text, key, key, true, "");
        checker.failed = true;
        return true;
    }
    var absent = Diagnostics {};
    if string_missing {
        if !append_jsx_string_literal(source, literals[0], absent) { return false; }
    } else { append_token(source, checker.all_declarations[missing].name, absent.text); }
    let suggestion = if primitive { primitive_suggestion(key, STRING_MEMBERS) }
                     else if literals.len == 0 { common_union_suggestion(checker, source, annotation, origins[0], key) }
                     else { "" };
    report_missing_union_member(checker, source, path, token, if alias.len > 0 { alias } else { display.text[..] },
                                absent.text, suggestion, missing_dom_library(checker, source, annotation));
    return true;
}

fn interface_constructor_target(checker: Checker&, source: const u8[:], target: i64) -> AssignmentRecord {
    let token = checker.expressions[target].token;
    if checker.expressions[target].kind != ExpressionKind.Leaf || token.kind != TokenKind.Identifier ||
       local_reference(checker, target) >= 0 { return AssignmentRecord {}; }
    let symbol = get(checker.symbols, object_member_name(source, token));
    if symbol == null { return AssignmentRecord {}; }
    let binding .= checker.declarations[symbol];
    if binding.type_start >= binding.type_end || binding.class_declaration || binding.function_declaration {
        return AssignmentRecord {};
    }
    let record = annotated_record(checker, source, symbol, binding.type_start, binding.type_end);
    if record.site < 0 || record.parameters.start < record.parameters.end ||
       merged_assignment_record(checker, source, record) { return AssignmentRecord {}; }
    return record;
}

// A predicate on Symbol.hasInstance takes precedence over a prototype,
// which in turn takes precedence over the union of construct results.
fn constructor_guard_results(checker: Checker&, source: const u8[:], record: AssignmentRecord, results: Span[>..<]&) -> bool {
    let nodes = checker.type_members;
    var at = record.fields.start;
    var prototype = Span { start: 0, end: 0 };
    var predicate = Span { start: 0, end: 0 };
    while at < record.fields.end {
        let field .= nodes[at];
        if field.end <= at { return false; }
        let signature = construct_signature_at(checker, source, at);
        if signature.marker >= 0 {
            results.push(signature.returned);
        } else if symbol_type_member(checker, source, field, "hasInstance") {
            if field.optional || predicate.end != 0 { return false; }
            let method = callable_annotation(checker, source, at + 1, field.end);
            let result = method.returns;
            if result.start + 1 < result.end && nodes[result.start].kind == TypeSyntaxKind.Predicate &&
               !nodes[result.start].assertion_predicate {
                predicate = Span { start: result.start + 1, end: result.end };
            }
        } else if spells(source, field.token, "prototype") && !field.optional && at + 1 < field.end &&
                  !spells(source, nodes[at + 1].token, "any") {
            prototype = Span { start: at + 1, end: field.end };
        }
        at = field.end;
    }
    if results.len == 0 { return false; }
    if prototype.end > 0 || predicate.end > 0 {
        results.resize(0);
        results.push(if predicate.end > 0 { predicate } else { prototype });
    }
    return true;
}

fn constructor_guard_variants(checker: Checker&, source: const u8[:], declared: Span,
                              results: const Span[:], selected: Span[>..<]&) -> bool {
    let nodes = checker.type_members;
    let dynamic = signature_atom(checker, declared) &&
                  (spells(source, nodes[declared.start].token, "any") || spells(source, nodes[declared.start].token, "unknown"));
    for result in results {
        var index = result.start;
        while index < result.end {
            let item .= nodes[index];
            if (item.kind != TypeSyntaxKind.Name && item.kind != TypeSyntaxKind.Generic) ||
               item.keyof || item.intersection || item.end != item.base_end ||
               item.end <= index || item.end > result.end { return false; }
            let any = spells(source, item.token, "any");
            if dynamic {
                if any { return false; }
                selected.push(Span { start: index, end: item.end });
            } else {
                // Preserve the type arguments of a matching input constituent.
                var at = declared.start;
                while at < declared.end {
                    let part .= nodes[at];
                    if (part.kind != TypeSyntaxKind.Name && part.kind != TypeSyntaxKind.Generic) ||
                       part.keyof || part.intersection || part.end != part.base_end ||
                       part.end <= at || part.end > declared.end { return false; }
                    if any || object_member_name(source, part.token) == object_member_name(source, item.token) {
                        selected.push(Span { start: at, end: part.end });
                    }
                    at = part.end;
                }
            }
            index = item.end;
        }
    }
    // Primitive constituents precede object types in diagnostic unions.
    for i in selected.len {
        if i > 0 && spells(source, nodes[selected[i].start].token, "string") {
            let primitive = selected[i];
            var j = i;
            while j > 0 { selected[j] = selected[j - 1]; j -= 1; }
            selected[0] = primitive;
        }
    }
    return selected.len > 0;
}

fn constructor_guard_member(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                            root: i64, token: Token, write_type: bool = false) -> u8, bool {
    if checker.flow_facts.len == 0 || owner < 0 || checker.expressions[root].kind != ExpressionKind.Leaf ||
       root >= checker.saved_facts.len || checker.saved_facts[root].slot < 0 { return TYPE_UNKNOWN, false; }
    var step = checker.saved_facts[root].fact.value;
    while step >= 0 && checker.flow_values[step].kind == FlowValueKind.MemberWrite { step = checker.flow_values[step].left; }
    if step < 0 { return TYPE_UNKNOWN, false; }
    let flow .= checker.flow_values[step];
    if flow.kind != FlowValueKind.Narrow || flow.instance_constructor < 0 { return TYPE_UNKNOWN, false; }
    let record = interface_constructor_target(checker, source, flow.instance_constructor);
    let name = object_member_name(source, token);
    if record.site < 0 || object_prototype_property(name) { return TYPE_UNKNOWN, false; }
    let slot = checker.saved_facts[root].slot;
    var declared = flow_slot_annotation(checker, slot);
    if is_module_flow_slot(checker, slot) {
        let binding = checker.module_flow_declarations[slot - checker.module_flow_slots.start];
        if binding < 0 { return TYPE_UNKNOWN, false; }
        let variable .= checker.declarations[binding];
        declared = Span { start: variable.type_start, end: variable.type_end };
    }
    if declared.start >= declared.end { return TYPE_UNKNOWN, false; }
    var results: Span[>..<] = [];
    if !constructor_guard_results(checker, source, record, results) { return TYPE_UNKNOWN, false; }
    var selected: Span[>..<] = [];
    if !constructor_guard_variants(checker, source, declared, results, selected) { return TYPE_UNKNOWN, false; }
    // Assignment checking asks for the contextual type before checking
    // the access itself. Only the access reports missing properties.
    if write_type {
        if selected.len != 1 { return TYPE_UNKNOWN, false; }
        let view = DeclaredType { file: checker.file_id, syntax: selected[0], owner: checker.declaration_base + owner };
        let member = declared_member(checker, view, name, -1, 12);
        if !member.present { return TYPE_UNKNOWN, false; }
        let expected = declared_primitive_type(checker, member.annotation);
        return expected, expected != TYPE_UNKNOWN;
    }
    let nodes = checker.type_members;
    var label = Diagnostics {};
    var missing = -1;
    var types = TYPE_UNKNOWN;
    for span, i in selected {
        let item .= nodes[span.start];
        let primitive = spells(source, item.token, "string");
        if i > 0 { label.text.append(" | "); }
        append_token(source, item.token, label.text);
        if item.kind == TypeSyntaxKind.Generic {
            // Multiple instantiations need a combined member type and
            // constituent labels with their respective type arguments.
            if selected.len > 1 || item.arguments != 1 || span.start + 2 != span.end { return TYPE_UNKNOWN, false; }
            label.text.append("<");
            if !append_generic_result_type(checker, source, Span { start: span.start + 1, end: span.end }, label) {
                label.text.append("any");
            }
            label.text.append(">");
        }
        if primitive {
            if !contains_sorted_name(STRING_MEMBERS, name) && missing < 0 { missing = i; }
            continue;
        }
        let view = DeclaredType { file: checker.file_id, syntax: span, owner: checker.declaration_base + owner };
        let member = declared_member(checker, view, name, -1, 12);
        if member.present {
            if selected.len == 1 { types = declared_primitive_type(checker, member.annotation); }
            continue;
        }
        if item.kind == TypeSyntaxKind.Generic {
            // Generic arguments affect the property type. A closed local
            // interface still gives us the set of possible keys.
            let shape = annotated_record(checker, source, owner, span.start, span.end);
            if shape.interface_index < 0 || merged_assignment_record(checker, source, shape) ||
               inherited_property_may_exist(checker, source, checker.declarations, name, shape.fields) {
                return TYPE_UNKNOWN, false;
            }
            let candidate = field_suggestion(checker, source, shape.fields, name);
            seek_diagnostic(checker, source, token.start);
            report_missing_property(checker.diagnostics, path, checker.position, name, label.text,
                                    if candidate < 0 { "" } else { object_member_name(source, nodes[candidate].token) });
            checker.failed = true;
            return TYPE_UNKNOWN, true;
        }
        let presence, closest, _ = named_union_property(checker, source, span, name, true);
        if presence != PropertyPresence.Missing { return TYPE_UNKNOWN, false; }
        if selected.len == 1 {
            seek_diagnostic(checker, source, token.start);
            report_missing_property(checker.diagnostics, path, checker.position, name, label.text, closest);
            checker.failed = true;
            return TYPE_UNKNOWN, true;
        }
        if missing < 0 { missing = i; }
    }
    if missing < 0 { return types, true; }
    let absent = nodes[selected[missing].start].token;
    report_missing_union_member(checker, source, path, token, label.text, object_member_name(source, absent));
    return TYPE_UNKNOWN, true;
}

fn check_guarded_unknown_member(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                                root: i64, token: Token) -> bool {
    if checker.flow_facts.len == 0 || owner < 0 { return false; }
    let slot = saved_flow_slot(checker, source, checker.declarations[owner], checker.expressions, root);
    if slot < checker.locals.len || slot >= checker.locals.len + checker.parameters.len ||
       !checker.parameter_unknown[slot - checker.locals.len] { return false; }
    let fact = flow_at(checker, slot, root);
    if fact.value < 0 || fact.discriminant >= 0 || fact.array { return false; }
    let flow .= checker.flow_values[fact.value];
    if flow.kind != FlowValueKind.Narrow || !flow.structural || flow.left >= 0 { return false; }
    let name = object_member_name(source, token);
    if object_prototype_property(name) { return false; }
    if flow.instance_constructor >= 0 {
        let origin = class_value_origin(checker, source, checker.expressions, owner, flow.instance_constructor);
        if origin < 0 || !plain_instanceof_class(checker, source, origin) ||
           checker.all_declarations[origin].generic_count != 0 { return false; }
        let presence, suggestion, _ = instance_property_presence(checker, source, origin, name);
        if presence != PropertyPresence.Missing { return false; }
        let label = object_member_name(source, checker.all_declarations[origin].name);
        seek_diagnostic(checker, source, token.start);
        report_missing_property(checker.diagnostics, path, checker.position, name, label, suggestion);
        checker.failed = true;
        return true;
    }
    if flow.right < 0 { return false; }
    let annotation = Span { start: flow.right + 1, end: checker.type_members[flow.right].end };
    if !predicate_object_union(checker, source, checker.declarations, annotation.start, annotation.end) { return false; }
    let resolved = contextual_type_span(checker, source, annotation.start, annotation.end);
    let label = if signature_atom(checker, annotation) { object_member_name(source, checker.type_members[annotation.start].token) }
                else { "" };
    if checker.type_members[resolved.start].kind == TypeSyntaxKind.Object {
        return check_structural_variants(checker, source, path, owner, root, resolved, token, label, -1);
    }
    return check_ambient_union_property(checker, source, path, resolved, token, -1, label);
}

// For a union, identify the first constituent without the member. Leave
// unresolved or augmented declarations to their own member lookup.
fn check_structural_member(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                           receiver: i64, declared: Span, token: Token, alias: const u8[:] = "") -> bool {
    let name = source[token.start..token.end];
    if object_prototype_property(name) { return false; }
    if declared.start < declared.end && check_class_primitive_member(checker, source, path, owner, receiver, declared, token) { return true; }
    if declared.start < declared.end && alias.len == 0 && checker.type_members[declared.start].kind == TypeSyntaxKind.Name {
        let resolved = contextual_type_span(checker, source, declared.start, declared.end);
        if resolved.start + 1 < resolved.end && checker.type_members[resolved.start].end < resolved.end &&
           ambient_union_receiver(checker, source, owner, ungroup(checker.expressions, receiver)) {
            let label = if declared.start + 1 == declared.end { object_member_name(source, checker.type_members[declared.start].token) }
                        else { "" };
            if check_ambient_union_property(checker, source, path, resolved, token, -1, label) { return true; }
        }
    }
    let untyped = declared.start == declared.end || (declared.start + 1 == declared.end &&
                  (spells(source, checker.type_members[declared.start].token, "any") ||
                   spells(source, checker.type_members[declared.start].token, "unknown")));
    var annotation = declared;
    var filter_index = -1;
    if untyped {
        let root = ungroup(checker.expressions, receiver);
        let guarded = guarded_standard_object(checker, source, owner, root);
        if check_standard_instance_member(checker, source, path, owner, receiver, token, guarded) { return true; }
        // A positive predicate supplies the entire object shape for any or
        // unknown. A later write or presence guard can change that shape.
        if checker.flow_facts.len == 0 || checker.expressions[root].kind != ExpressionKind.Leaf { return false; }
        let slot = saved_flow_slot(checker, source, checker.declarations[owner], checker.expressions, root);
        if slot < 0 { return false; }
        let fact = flow_at(checker, slot, root);
        if fact.value < 0 || fact.discriminant >= 0 || fact.array { return false; }
        let flow .= checker.flow_values[fact.value];
        if flow.kind != FlowValueKind.Narrow || flow.right < 0 { return false; }
        annotation = Span { start: flow.right + 1, end: checker.type_members[flow.right].end };
        if annotation.start >= annotation.end || checker.type_members[annotation.start].kind != TypeSyntaxKind.Object ||
           checker.type_members[annotation.start].end != annotation.end { return false; }
    } else if !unrefined_object_receiver(checker, source, checker.declarations, checker.expressions, owner, receiver) {
        if !direct_object_union(checker, source, annotation) { return false; }
        filter_index = object_flow_discriminant(checker, source, checker.declarations, checker.expressions, owner, receiver);
        if filter_index < 0 { return false; }
    } else if checker.flow_discriminants.len > 0 && checker.expressions[ungroup(checker.expressions, receiver)].kind != ExpressionKind.Leaf &&
              direct_object_union(checker, source, annotation) {
        let selected = object_flow_discriminant(checker, source, checker.declarations, checker.expressions, owner, receiver);
        if selected >= 0 && checker.flow_discriminants[selected].property_presence { filter_index = selected; }
    }
    return check_structural_variants(checker, source, path, owner, receiver, annotation, token, alias, filter_index);
}

fn check_structural_variants(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                             receiver: i64, annotation: Span, token: Token, alias: const u8[:], filter_index: i64) -> bool {
    let name = source[token.start..token.end];
    let nodes = checker.type_members;
    var display = Diagnostics {};
    var intersection = Diagnostics {};
    if filter_index >= 0 {
        let test = checker.flow_discriminants[filter_index];
        // A key absent from all variants narrows the union by intersection.
        if test.property_presence && !test.multiple_presence_tests && !test.exclude && test.previous_guard < 0 && test.previous_conjunction < 0 &&
           test.previous_alternative < 0 && test.key.kind == TokenKind.String && alias.len == 0 {
            let key = object_member_name(source, test.key);
            if name == key { return false; }
            var unlisted = true;
            for index in annotation.start..annotation.end {
                let presence, _, _ = named_union_property(checker, source, Span { start: index, end: index + 1 }, key);
                if presence != PropertyPresence.Missing { unlisted = false; break; }
            }
            if unlisted {
                intersection.text.append(" & Record<");
                if !append_jsx_string_literal(source, test.key, intersection) { return false; }
                intersection.text.append(", unknown>");
                display.text.push('(');
            }
        }
    }
    var missing = Span { start: 0, end: 0 };
    var suggestion = "";
    var closest = -1;
    var count = 0;
    var present = false;
    var composite = false;
    var named = false;
    var proposed = false;
    var common: u8[>..<] = [];
    var at = annotation.start;
    while at < annotation.end {
        var part = nodes[at];
        let projected = part.kind == TypeSyntaxKind.Object && part.end > annotation.end &&
                        part.base_end == annotation.end && nodes[part.base_end].kind == TypeSyntaxKind.ArraySuffix;
        if projected { part.end = annotation.end; }
        if part.intersection || part.keyof || part.end <= at || part.end > annotation.end { return false; }
        let span = Span { start: at, end: part.end };
        if filter_index >= 0 && intersection.text.len == 0 {
            let variant = named_variant_presence(checker, source, owner, span, checker.flow_discriminants[filter_index]);
            if variant == PropertyPresence.Unknown { return false; }
            if variant == PropertyPresence.Missing { at = part.end; continue; }
        }
        let type_name = source[part.token.start..part.token.end];
        if part.end == at + 1 && (type_name == "null" || type_name == "undefined") { at = part.end; continue; }
        var candidates = "";
        var absent = false;
        if part.base_end < part.end && nodes[part.base_end].kind == TypeSyntaxKind.ArraySuffix {
            if augmented_array(checker, if part.readonly_start >= 0 { InferenceShapeKind.ReadonlyArray } else { InferenceShapeKind.Array }) {
                return false;
            }
            candidates = ARRAY_MEMBERS;
            composite = true;
        } else if part.base_end != part.end { return false; }
        else if part.kind == TypeSyntaxKind.Object {
            let presence, _ = object_property_presence(checker, source, checker.declarations, span, name, 12);
            if presence == PropertyPresence.Unknown { return false; }
            absent = presence == PropertyPresence.Missing;
            composite = true;
        } else if part.kind == TypeSyntaxKind.Name && (type_name == "object" || type_name == "Object") {
            if type_name == "Object" && (!unshadowed_standard_type(checker, source, part.token) ||
                                         global_binding(checker, type_name).has_type) { return false; }
            absent = true;
            composite = true;
        } else if part.kind == TypeSyntaxKind.Name && primitive_type(source, part.token) != TYPE_UNKNOWN {
            candidates = primitive_members(primitive_type(source, part.token));
            absent = candidates.len == 0;
        } else if part.kind == TypeSyntaxKind.Generic || part.kind == TypeSyntaxKind.Name {
            candidates = standard_member_names(type_name);
            if candidates.len == 0 && part.kind == TypeSyntaxKind.Name && part.token.kind == TokenKind.Identifier &&
               (filter_index >= 0 || count > 0 || part.end < annotation.end) {
                if !named {
                    let target = ungroup(checker.expressions, receiver);
                    let guarded = filter_index >= 0 && checker.flow_discriminants[filter_index].property_presence;
                    let root = if guarded { member_path_root(source, checker.expressions, target, true) } else { target };
                    if root < 0 || !direct_object_union(checker, source, annotation) { return false; }
                    let slot = if guarded && checker.saved_facts.len > 0 { checker.saved_facts[root].slot }
                               else { saved_flow_slot(checker, source, checker.declarations[owner], checker.expressions, root) };
                    if slot < 0 || (is_module_flow_slot(checker, slot) && slot != checker.this_flow_slot) { return false; }
                    if guarded && (root != target || intersection.text.len > 0) {
                        let fact = flow_at(checker, slot, root);
                        // The positive in test itself contributes a structural
                        // narrow. Keep independent predicates and instanceof
                        // tests out of this declared-union check.
                        var prior = fact.value;
                        if root != target {
                            if checker.flow_discriminants[filter_index].multiple_presence_tests { return false; }
                            var value = prior;
                            while value >= 0 {
                                let step .= checker.flow_values[value];
                                if step.kind != FlowValueKind.MemberNarrow && step.kind != FlowValueKind.MemberWrite { break; }
                                if step.kind == FlowValueKind.MemberNarrow && step.structural &&
                                   same_member_path(source, checker.expressions, target, step.right) { return false; }
                                value = step.left;
                            }
                        }
                        if prior >= 0 && root == target && !checker.flow_discriminants[filter_index].exclude {
                            let step .= checker.flow_values[prior];
                            if step.kind == FlowValueKind.Narrow && step.structural && step.mask == TYPE_ALL &&
                               step.instance_constructor == -1 && step.interface_guard == -1 && step.right == -1 {
                                prior = step.left;
                            }
                        }
                        if fact.class_origin >= 0 || fact.array || !union_shape_preserved(checker, prior) { return false; }
                    }
                    named = true;
                }
                let presence, replacement, indexed = named_union_property(checker, source, span, name);
                if presence == PropertyPresence.Unknown { return false; }
                absent = presence == PropertyPresence.Missing;
                if !indexed {
                    if !proposed { common.append(replacement); proposed = true; }
                    else if common[..] != replacement { common.resize(0); }
                }
            } else if candidates.len == 0 || !unshadowed_standard_type(checker, source, part.token) ||
                      global_binding(checker, type_name).has_type { return false; }
            composite = true;
        } else { return false; }
        if candidates.len > 0 || part.kind != TypeSyntaxKind.Name { common.resize(0); }
        if candidates.len > 0 { absent = !contains_sorted_name(candidates, name); }
        if !absent {
            if part.end == annotation.end && count == 0 { return false; }
            present = true;
        }
        if count > 0 { display.text.append(" | "); }
        let begin = display.text.len;
        if alias.len > 0 && at == annotation.start && part.end == annotation.end { display.text.append(alias); }
        else if part.kind == TypeSyntaxKind.Name && part.end == at + 1 { display.text.append(type_name); }
        else if projected {
            if !append_jsx_object_annotation(checker, source, checker.declarations,
                                              Span { start: at + 1, end: part.end }, display, 24) { return false; }
        }
        else if !append_jsx_prop_annotation(checker, source, checker.declarations, span, false, display) { return false; }
        if absent && missing.end == 0 {
            missing = Span { start: begin, end: display.text.len };
            if candidates.len > 0 { suggestion = primitive_suggestion(name, candidates); }
            else if part.kind == TypeSyntaxKind.Object {
                closest = field_suggestion(checker, source, Span { start: at + 1, end: part.end }, name);
            }
        }
        count += 1;
        at = part.end;
    }
    if !composite || missing.end == 0 || (named && filter_index < 0 && count < 2) { return false; }
    // A presence test on an optional member can leave several variants.
    // A subsequent instanceof or predicate can still select among them.
    if filter_index >= 0 && count > 1 && present {
        let filter = checker.flow_discriminants[filter_index];
        if filter.property_presence {
            if filter.multiple_presence_tests { return false; }
            if filter.receiver < 0 && filter.exclude {
                let root = ungroup(checker.expressions, receiver);
                let slot = saved_flow_slot(checker, source, checker.declarations[owner], checker.expressions, root);
                if slot < 0 { return false; }
                let fact = flow_at(checker, slot, root);
                if fact.class_origin >= 0 || !union_shape_preserved(checker, fact.value) { return false; }
                if fact.value >= 0 {
                    let step .= checker.flow_values[fact.value];
                    if step.instance_constructor != -1 || step.interface_guard != -1 { return false; }
                }
            }
        } else {
            if filter.previous_alternative < 0 { return false; }
            let root = ungroup(checker.expressions, receiver);
            let slot = saved_flow_slot(checker, source, checker.declarations[owner], checker.expressions, root);
            if slot < 0 || !union_shape_preserved(checker, flow_at(checker, slot, root).value) { return false; }
        }
    }
    // A member path may have its own guard independently of the root binding.
    if present && checker.expressions[ungroup(checker.expressions, receiver)].kind != ExpressionKind.Leaf &&
       (filter_index < 0 || !checker.flow_discriminants[filter_index].property_presence) { return false; }
    if intersection.text.len > 0 {
        display.text.push(')');
        display.text.append(intersection.text);
    }
    seek_diagnostic(checker, source, token.start);
    report_missing_property(checker.diagnostics, path, checker.position, name,
                            if alias.len > 0 { alias } else { display.text[..] },
                            if named || count > 1 { common[..] } else if closest >= 0 { object_member_name(source, nodes[closest].token) }
                            else { suggestion }, missing_dom_library(checker, source, annotation));
    if count > 1 {
        checker.diagnostics.text.append("  Property '");
        checker.diagnostics.text.append(name);
        checker.diagnostics.text.append("' does not exist on type '");
        checker.diagnostics.text.append(display.text[missing.start..missing.end]);
        checker.diagnostics.text.append(intersection.text);
        checker.diagnostics.text.append("'.\n");
    }
    checker.failed = true;
    return true;
}

// Missing properties are displayed in declaration order. Exclude members
// inherited from Object, and count only augmentations in the selected libs.
fn missing_wrapper_members(checker: Checker&, path: const u8[:], supplied: const u8[:], expected: const u8[:],
                           source: const u8[:] = "", fields: Span = Span { start: 0, end: 0 },
                           implementation: i64 = -1) -> bool {
    let names = if expected == "Number" { "toFixed toExponential toPrecision" }
                else { "charAt charCodeAt concat indexOf lastIndexOf localeCompare match replace search slice split substring toLowerCase toLocaleLowerCase toUpperCase toLocaleUpperCase trim length substr codePointAt includes endsWith normalize repeat startsWith anchor big blink bold fixed fontcolor fontsize italics link small strike sub sup [Symbol.iterator] padStart padEnd trimEnd trimStart trimLeft trimRight matchAll replaceAll at isWellFormed toWellFormed" };
    var missing: Span[5] = default<Span[5]>();
    var count = 0;
    var index = 0;
    var ordinal = 0;
    while index < names.len {
        let start = index;
        while index < names.len && names[index] != ' ' { index += 1; }
        let name = names[start..index];
        index += 1;
        ordinal += 1;
        if ordinal > 19 {
            let library, _ = string_member_library(name);
            let required = if library != 0 { library } else if name == "[Symbol.iterator]" { LIB_ITERABLE }
                           else { LIB_ES2015_CORE };
            if (checker.libraries & required) == 0 { continue; }
        }
        if implementation >= 0 {
            var found = false;
            for &member in checker.class_members[checker.class_members_range.start..checker.class_members_range.end] {
                if member.static_member || member.name != name { continue; }
                if member.visibility != 0 || member.declaration < checker.declaration_base { return false; }
                let field .= checker.all_declarations[member.declaration];
                if name != "length" && !field.function_declaration { return false; }
                found = true;
                break;
            }
            if found { continue; }
        } else {
            let first, last = own_property_annotation(checker, source, name, fields.start, fields.end);
            if first < last { continue; }
        }
        if count < missing.len { missing[count] = Span { start: start, end: index - 1 }; }
        count += 1;
    }
    if count == 0 { return false; }
    let shown = if count > 5 { 4 } else { count };
    if implementation >= 0 {
        seek_diagnostic(checker, source, checker.declarations[implementation].name.start);
        let message = checker.diagnostics;
        append_diagnostic_position(message, path, checker.position);
        message.text.append("TS2420: Class '");
        message.text.append(supplied);
        message.text.append("' incorrectly implements interface '");
        message.text.append(expected);
        message.text.append("'.\n");
    }
    report_missing_required_properties(checker.diagnostics, path, checker.position, supplied, expected, names,
                                       missing[..shown], count - shown, implementation >= 0);
    checker.failed = true;
    return true;
}

fn primitive_members(types: u8) -> const u8[:] {
    if types == TYPE_STRING { return STRING_MEMBERS; }
    if types == TYPE_NUMBER { return NUMBER_MEMBERS; }
    return "";
}

fn primitive_suggestion(name: const u8[:], members: const u8[:], string_libraries: i64 = -1) -> const u8[:] {
    var closest = Span { start: 0, end: 0 };
    var distance = (name.len * 2 / 5 + 1) * 10;
    var index = 0;
    while index < members.len {
        let first = index;
        while index < members.len && members[index] != ' ' { index += 1; }
        let member = members[first..index];
        if string_libraries != -1 {
            let library, _ = string_member_library(member);
            let legacy = contains_sorted_name("anchor big blink bold fixed fontcolor fontsize italics link small strike sub sup", member);
            let required = if legacy { LIB_ES2015_CORE } else { library };
            if required != 0 && (string_libraries & required) == 0 { index += 1; continue; }
        }
        let score = property_spelling_distance(name, member, distance);
        if score < distance { distance = score; closest = Span { start: first, end: index }; }
        index += 1;
    }
    return members[closest.start..closest.end];
}

fn primitive_enum_display(checker: Checker&, source: const u8[:], owner: i64, receiver: i64,
                          annotation: Span, display: Diagnostics&, widen: bool = false) -> bool {
    let expressions = checker.expressions;
    let node .= expressions[receiver];
    if node.kind == ExpressionKind.Leaf && checker.enum_initializer_owner == owner && checker.enum_initializer_origin >= 0 {
        let origin = checker.enum_initializer_origin;
        let member = enum_initializer_member(checker, source, owner, origin, receiver);
        let definition = get(checker.enum_definitions, origin);
        if member >= 0 && definition != null {
            append_enum_display(checker, definition, false, display.text, origin);
            if !widen {
                display.text.push('.');
                append_token(source, node.token, display.text);
            }
            return true;
        }
    }
    let init = if node.kind == ExpressionKind.Leaf {
        prior_variable_initializer(checker, source, expressions, owner, receiver, node.token.start, false)
    } else { receiver };
    if init >= 0 && (expressions[init].kind == ExpressionKind.Property || expressions[init].kind == ExpressionKind.Element) {
        let member = enum_member_reference(checker, source, expressions, owner, init);
        if member.found && !member.reverse {
            let definition = get(checker.enum_definitions, member.origin);
            if definition == null { return false; }
            append_enum_display(checker, definition, false, display.text, member.origin);
            if widen { return true; }
            display.text.push('.');
            let key = member_key(expressions, init);
            display.text.append(object_member_name(source, key));
            return true;
        }
    }
    let reference = enum_annotation_reference(checker, source, annotation);
    let definition = get(checker.enum_definitions, reference.origin);
    if definition == null { return false; }
    append_enum_display(checker, definition, false, display.text, reference.origin);
    return true;
}

// A record in a union cannot supply members for an unconstrained T.
// In strict mode even Object's members require a non-nullish receiver.
fn check_parameter_record_union(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                                receiver: i64, token: Token, annotation: Span) {
    let nodes = checker.type_members;
    let next = nodes[annotation.start].end;
    if next <= annotation.start || next >= annotation.end || nodes[next].intersection ||
       nodes[next].end != annotation.end { return; }
    let reversed = nodes[annotation.start].kind == TypeSyntaxKind.Object;
    let object = if reversed { annotation.start } else { next };
    let at = if reversed { next } else { annotation.start };
    let record .= nodes[object];
    if record.kind != TypeSyntaxKind.Object || record.keyof || record.base_end != record.end ||
       nodes[at].end != at + 1 || !unrefined_object_receiver(checker, source, checker.declarations,
                                                             checker.expressions, owner, receiver) { return; }
    let parameter = assignment_type_parameter(checker, source, at, at + 1);
    if parameter < 0 { return; }
    let constraint = parameter_constraint(checker, parameter);
    let name = object_member_name(source, token);
    var unconstrained = constraint.start == constraint.end;
    if !unconstrained {
        if constraint.start + 1 != constraint.end { return; }
        let bound .= nodes[constraint.start];
        if bound.kind == TypeSyntaxKind.Name && !bound.keyof {
            unconstrained = spells(source, bound.token, "any") || spells(source, bound.token, "unknown");
            let scalar = primitive_type(source, bound.token);
            if !unconstrained && !spells(source, bound.token, "object") &&
               scalar != TYPE_STRING && scalar != TYPE_NUMBER && scalar != TYPE_BOOLEAN { return; }
            if contains_sorted_name(primitive_members(scalar), name) { return; }
        } else if bound.kind != TypeSyntaxKind.Object || bound.keyof { return; }
    }
    if object_prototype_property(name) && (!unconstrained || !checker.strict_null_checks) { return; }
    var display = Diagnostics {};
    let parameter_name = object_member_name(source, nodes[at].token);
    display.text.append(parameter_name);
    display.text.append(" | ");
    if !append_jsx_object_annotation(checker, source, checker.declarations,
                                     Span { start: object + 1, end: record.end }, display, 8) { return; }
    report_missing_union_member(checker, source, path, token, display.text, parameter_name);
}

fn check_parameter_member(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                          root: i64, token: Token, optional: bool) {
    let expressions = checker.expressions;
    let asserted = expressions[root].kind == ExpressionKind.NonNullAssertion;
    let receiver = if asserted { ungroup(expressions, expressions[root].left) } else { root };
    // A generic identity call forwards its input type, including type
    // parameters belonging to the caller. Follow aliases in source order.
    var origin = receiver;
    var first = 0;
    var last = 0;
    var initial = -1;
    for depth in 16 {
        let node .= expressions[origin];
        if node.kind == ExpressionKind.Call {
            if node.type_arguments > 0 {
                let target = result_function_target(checker, source, expressions, owner, node.left);
                if target < 0 || checker.values[target].first_overload >= 0 { return; }
                let result = declaration_generic_result(checker, source, checker.declarations[target]);
                let explicit = explicit_call_type_argument(checker.type_members, node, result.parameter);
                first = explicit.start;
                last = explicit.end;
                break;
            }
            let argument, factory = inferred_generic_argument(checker, source, checker.declarations, expressions, owner, node);
            if argument < 0 || factory { return; }
            origin = argument;
            continue;
        }
        if node.kind != ExpressionKind.Leaf || node.token.kind != TokenKind.Identifier { return; }
        first, last, initial = expression_annotation(checker, source, checker.declarations, expressions, owner, origin);
        if first < last { break; }
        if initial < 0 {
            initial = prior_variable_initializer(checker, source, expressions, owner, origin, node.token.start, false);
        }
        if initial < 0 || expression_start(expressions, initial) >= node.token.start { return; }
        origin = ungroup(expressions, initial);
    }
    if first >= last { return; }
    // Contextually typed callbacks may refer to a generic signature whose
    // parameter was instantiated by another argument at the call site.
    let subject = expressions[origin].token;
    let formal = arrow_parameter(checker, source, expressions, owner, source[subject.start..subject.end]);
    var inferred = -1;
    if formal >= 0 && expressions[formal].left == expressions[formal].alternate {
        if expressions[formal].binding >= 0 || expressions[formal].rest { return; }
        for frame in checker.arrow_scopes {
            if frame.first_parameter == formal && frame.expression == frame.contextual_types.callback_argument {
                inferred = frame.contextual_types.callback_element_parameter;
                break;
            }
        }
        if inferred < 0 { return; }
    }
    let annotation = Span { start: first, end: last };
    let nullable = checker.type_members[first].end < last;
    let selected = if nullable { nonnull_union_constituent(checker, source, annotation) } else { annotation };
    if selected.start + 1 != selected.end {
        if nullable && !optional && !asserted && origin == receiver && expressions[origin].kind == ExpressionKind.Leaf {
            check_parameter_record_union(checker, source, path, owner, receiver, token, annotation);
        }
        return;
    }
    let parameter = if inferred >= 0 { inferred } else { assignment_type_parameter(checker, source, selected.start, selected.end) };
    if parameter < 0 { return; }
    let constraint = Span { start: parameter + 1, end: checker.type_members[parameter].base_end };
    let name = source[token.start..token.end];
    let unconstrained = unbounded_parameter(checker, source, owner, parameter, constraint);
    if !unconstrained {
        let head .= checker.type_members[constraint.start];
        let primitive = resolve_annotation(checker, source, checker.declarations, checker.type_members, constraint.start, constraint.end);
        if primitive != TYPE_UNKNOWN {
            check_primitive_member(checker, source, path, owner, origin, primitive & ~TYPE_NULLISH, token, constraint);
            return;
        }
        if head.kind == TypeSyntaxKind.Object && head.end == constraint.end {
            let presence, _ = object_property_presence(checker, source, checker.declarations, constraint, name, 12);
            if presence != PropertyPresence.Missing { return; }
        } else {
            if head.kind != TypeSyntaxKind.Name || head.keyof || constraint.start + 1 != constraint.end { return; }
            if !spells(source, head.token, "object") { return; }
        }
    }
    // An instanceof guard, user predicate or property test can introduce
    // members beyond those guaranteed by the type parameter's constraint.
    var defined = optional || asserted || nullable;
    var possible = TYPE_NULLISH;
    var intersection = false;
    var object_guard = false;
    let sources: i64[2] = [receiver, origin];
    for i in sources.len {
        if i > 0 && origin == receiver { break; }
        let index = sources[i];
        let slot = saved_flow_slot(checker, source, checker.declarations[owner], expressions, index);
        if slot < 0 { continue; }
        let fact = flow_at(checker, slot, index);
        if fact.array || fact.class_origin >= 0 || fact.discriminant >= 0 { return; }
        var current = fact.value;
        while current >= 0 {
            let flow .= checker.flow_values[current];
            // A var initializer is recorded as a write at the declaration.
            // Only later assignments can invalidate the inferred origin.
            if flow.kind == FlowValueKind.Assignment && i == 0 && origin != receiver {
                let local = local_reference(checker, receiver);
                if local >= 0 && flow.left == checker.locals[local].initializer { break; }
            }
            // Narrowings before a branch join need not hold on both paths.
            if flow.kind == FlowValueKind.Join { break; }
            if flow.kind != FlowValueKind.Narrow || flow.right != -1 || flow.guarded_key >= 0 { return; }
            if flow.structural {
                if flow.mask != TYPE_NULL { return; }
                object_guard = true;
                possible &= TYPE_NULL;
            } else if (flow.mask & TYPE_NULLISH) == 0 {
                defined = true;
                intersection = false;
            } else if flow.mask == (TYPE_ALL & ~TYPE_NULL) || flow.mask == (TYPE_ALL & ~(TYPE_UNDEFINED | TYPE_VOID)) {
                possible &= flow.mask;
                intersection = true;
            } else if (flow.mask & ~(TYPE_NULLISH | TYPE_VOID)) != 0 { return; }
            current = flow.left;
        }
    }
    let partial = if checker.strict_null_checks && unconstrained && !defined && possible != TYPE_NULLISH { possible } else { 0 };
    if partial != 0 { report_nullish_access(checker, source, path, expressions, receiver, partial); }
    if object_prototype_property(name) && (!unconstrained || defined || possible != TYPE_NULLISH || !checker.strict_null_checks) { return; }
    let nonnullable = checker.strict_null_checks && defined && unconstrained && !object_guard && !intersection;
    var display = Diagnostics {};
    if nonnullable { display.text.append("NonNullable<"); }
    append_token(source, checker.type_members[parameter].token, display.text);
    if nonnullable { display.text.push('>'); }
    else if object_guard { display.text.append(" & object"); }
    else if intersection && checker.strict_null_checks && unconstrained { display.text.append(" & {}"); }
    seek_diagnostic(checker, source, token.start);
    report_missing_property(checker.diagnostics, path, checker.position, name, display.text);
    checker.failed = true;
}

// A write captured by a deferred function does not change the value in
// the containing flow. A direct assignment or branch join does.
fn unchanged_nullish_initializer(checker: Checker&, source: const u8[:], index: i64) -> bool {
    let local = local_reference(checker, index);
    if local < 0 { return false; }
    let immediate = checker.local_states[local].immediate_write;
    if immediate >= 0 && immediate < checker.expressions[index].token.start { return false; }
    let binding .= checker.locals[local];
    if binding.initializer < 0 || binding.type_start == binding.type_end || binding.binding_source >= 0 ||
       !runs_in_current_flow(checker, checker.local_states[local].function_expression) { return false; }
    let initial .= checker.expressions[ungroup(checker.expressions, binding.initializer)];
    if initial.kind != ExpressionKind.Leaf || (!spells(source, initial.token, "null") &&
       !spells(source, initial.token, "undefined")) { return false; }
    var value = flow_at(checker, local, index).value;
    while value >= 0 {
        let flow .= checker.flow_values[value];
        if flow.kind != FlowValueKind.Narrow && flow.kind != FlowValueKind.MemberNarrow { return false; }
        value = flow.left;
    }
    let span = Span { start: binding.type_start, end: binding.type_end };
    let head .= checker.type_members[span.start];
    return (head.kind == TypeSyntaxKind.Query || annotation_nullish_type(checker, source, span.start, span.end) != 0) &&
           !annotation_absorbs_nullish(checker, source, span);
}

// A primitive mask cannot represent the object side of a nullable union.
// Check the declaration and capture boundary before treating it as empty.
fn empty_receiver_type(checker: Checker&, source: const u8[:], owner: i64, receiver: i64) -> u8 {
    let expressions = checker.expressions;
    let root .= expressions[receiver];
    let asserted = root.kind == ExpressionKind.NonNullAssertion;
    let index = if asserted { ungroup(expressions, root.left) } else { receiver };
    let leaf .= expressions[index];
    if leaf.kind != ExpressionKind.Leaf && leaf.kind != ExpressionKind.TypeAssertion { return TYPE_UNKNOWN; }
    if leaf.kind == ExpressionKind.Leaf && (spells(source, leaf.token, "null") || spells(source, leaf.token, "undefined")) {
        return TYPE_NEVER;
    }
    if leaf.kind == ExpressionKind.Leaf && owner >= 0 && checker.flow_facts.len > 0 {
        let slot = saved_flow_slot(checker, source, checker.declarations[owner], expressions, index);
        if slot >= 0 {
            let value = flow_at(checker, slot, index).value;
            if value >= 0 {
                let flow .= checker.flow_values[value];
                if flow.kind == FlowValueKind.Narrow && flow.asserts_type && flow.mask == TYPE_NEVER { return TYPE_NEVER; }
            }
        }
    }
    if leaf.kind == ExpressionKind.Leaf && spells(source, leaf.token, "this") {
        let types = check_this_expression(checker, source, "", checker.declarations, expressions, owner, leaf.token, false);
        if types != TYPE_UNKNOWN && (types & ~TYPE_NULLISH) == 0 { return TYPE_NEVER; }
    }
    if leaf.kind == ExpressionKind.Leaf && checker.arrow_scopes.len > 0 {
        let parameter = arrow_parameter(checker, source, expressions, owner, source[leaf.token.start..leaf.token.end]);
        if parameter >= 0 && expressions[parameter].kind == ExpressionKind.ArrowParameter &&
           expressions[parameter].left == expressions[parameter].alternate &&
           contextual_primitive_parameter(checker, expressions, parameter) == TYPE_NEVER { return TYPE_NEVER; }
    }
    let local = local_reference(checker, index);
    if !asserted && local >= 0 && unchanged_nullish_initializer(checker, source, index) { return TYPE_NEVER; }
    if local >= 0 && checker.strict_null_checks && checker.locals[local].iteration_source >= 0 &&
       checker.local_states[local].inferred == TYPE_NEVER { return TYPE_NEVER; }
    if local >= 0 && evolving_local_read(checker, source, local, index) {
        return if asserted { TYPE_UNKNOWN } else { evolving_empty_receiver(checker, source, owner, local, index) };
    }
    if local >= 0 && checker.locals[local].mutable &&
       (!runs_in_current_flow(checker, checker.local_states[local].function_expression) ||
        contains(checker.guard_binding_writes, checker.locals[local].name.start)) { return TYPE_UNKNOWN; }
    let first, last, initial = expression_annotation(checker, source, checker.declarations, expressions, owner, index);
    if first < last {
        let declared = resolve_annotation(checker, source, checker.declarations, checker.type_members, first, last);
        if declared != TYPE_UNKNOWN {
            if asserted && (declared & ~TYPE_NULLISH) != 0 { return declared & ~TYPE_NULLISH; }
            return TYPE_NEVER;
        }
        if asserted || annotation_nullish_type(checker, source, first, last) == 0 { return TYPE_UNKNOWN; }
    }
    let initializer = if initial >= 0 { initial } else {
        prior_variable_initializer(checker, source, expressions, owner, index, leaf.token.start, false)
    };
    if initializer < 0 { return TYPE_UNKNOWN; }
    let initial_index = ungroup(expressions, initializer);
    let value .= expressions[initial_index];
    if value.kind == ExpressionKind.Call && checker.strict_null_checks {
        let input = generic_array_result_source(checker, source, owner, value);
        if input >= 0 && expressions[input].kind == ExpressionKind.Array && expressions[input].left < 0 { return TYPE_NEVER; }
    }
    if value.kind == ExpressionKind.Leaf && (spells(source, value.token, "null") || spells(source, value.token, "undefined")) {
        return TYPE_NEVER;
    }
    if value.kind == ExpressionKind.Leaf && !asserted {
        let original = local_reference(checker, initial_index);
        if original >= 0 && evolving_local_read(checker, source, original, initial_index) {
            return evolving_empty_receiver(checker, source, owner, original, initial_index);
        }
    }
    return TYPE_UNKNOWN;
}

fn evolving_empty_receiver(checker: Checker&, source: const u8[:], owner: i64, local: i64, index: i64) -> u8 {
    let fact = flow_at(checker, local, index);
    if fact.array { return TYPE_UNKNOWN; }
    let current = flow_type(checker, source, checker.declarations, checker.expressions, owner, local, fact.value);
    if current == TYPE_NEVER || (current != TYPE_UNKNOWN && (current & ~TYPE_NULLISH) == 0) { return TYPE_NEVER; }
    return TYPE_UNKNOWN;
}

fn generic_call_literal(checker: Checker&, source: const u8[:], owner: i64, receiver: i64) -> i64 {
    let expressions = checker.expressions;
    let input .= expressions[receiver];
    let index = if input.kind == ExpressionKind.Leaf {
        prior_const_initializer(checker, source, expressions, owner, receiver, input.token.start)
    } else { receiver };
    if index < 0 || expressions[index].kind != ExpressionKind.Call { return -1; }
    let argument, factory = inferred_generic_argument(checker, source, checker.declarations, expressions, owner, expressions[index]);
    return if factory { -1 } else { argument };
}

fn numeric_method_display(checker: Checker&, source: const u8[:], owner: i64, receiver: i64, display: Diagnostics&) -> i64 {
    let node .= checker.expressions[receiver];
    if node.kind != ExpressionKind.Leaf || node.token.kind != TokenKind.Identifier ||
       local_reference(checker, receiver) >= 0 { return 0; }
    let formal = arrow_parameter(checker, source, checker.expressions, owner, source[node.token.start..node.token.end]);
    if formal < 0 { return 0; }
    for &scope in checker.arrow_scopes {
        if scope.first_parameter != formal { continue; }
        let inputs = scope.contextual_types.numeric_method_inputs;
        if inputs.start >= inputs.end { return 0; }
        var values: i64[>..<] = [];
        var at = inputs.start + 1;
        while at < inputs.end {
            values.push(tuple_index_position(source, checker.type_members[at].token));
            at += 2;
        }
        sort(values) { a, b => a < b }
        display.text.clear();
        var first = 0;
        for i in values.len {
            if i > 0 && values[i] == values[i - 1] { continue; }
            if i > 0 { display.text.append(" | "); }
            format(display.text, values[i]);
            if i == 0 { first = display.text.len; }
        }
        return if first < display.text.len { first } else { 0 };
    }
    return 0;
}

// A string mask alone loses the fixed parts of a template literal type.
// Recover a direct annotation or a single asserted arrow return, without
// expanding aliases or interpolating unresolved type parameters.
fn template_receiver_display(checker: Checker&, source: const u8[:], owner: i64,
                             receiver: i64, annotation: Span, display: Diagnostics&) -> bool {
    let expressions = checker.expressions;
    let node .= expressions[receiver];
    var span = annotation;
    if span.start >= span.end && node.kind == ExpressionKind.Call && !node.construct {
        let callee = ungroup(expressions, node.left);
        let init = prior_const_initializer(checker, source, expressions, owner, callee, node.token.start);
        let arrow .= expressions[if init >= 0 { ungroup(expressions, init) } else { callee }];
        if arrow.kind != ExpressionKind.Arrow || arrow.generator || arrow.async_function ||
           arrow.type_start != arrow.type_end { return false; }
        let result = sole_return_expression(checker, arrow);
        if result < 0 { return false; }
        let value .= expressions[ungroup(expressions, result)];
        if value.kind != ExpressionKind.TypeAssertion { return false; }
        span = Span { start: value.type_start, end: value.type_end };
    }
    if span.start < 0 || span.start >= span.end { return false; }
    let head .= checker.type_members[span.start];
    if head.kind != TypeSyntaxKind.Template || head.base_end != span.end || head.end != span.end { return false; }
    var at = head.token.end;
    var next = span.start + 1;
    var plain_string = true;
    display.text.push('`');
    loop {
        let end = template_delimiter(source, at);
        if end < 0 { return false; }
        if next == span.start + 1 && source[end] == '`' {
            display.text.clear();
            display.text.push('"');
            if !append_comparison_text(source[at..end], display, true) { return false; }
            display.text.push('"');
            return true;
        }
        var chunk: u8[>..] = [];
        if !append_escaped_export_name(source[at..end], chunk, true) { return false; }
        if chunk.len > 0 { plain_string = false; }
        for byte, index in chunk {
            if byte == '\t' { display.text.append("\\t"); }
            else if byte == '\r' { display.text.append("\\r"); }
            else if byte == '\n' && index > 0 && chunk[index - 1] == '\r' { display.text.append("\\n"); }
            else {
                if byte == '`' || byte == '\\' || (byte == '$' && index + 1 < chunk.len && chunk[index + 1] == '{') {
                    display.text.push('\\');
                }
                display.text.push(byte);
            }
        }
        if source[end] == '`' {
            display.text.push('`');
            return !plain_string && next == span.end;
        }
        if next >= span.end { return false; }
        let part .= checker.type_members[next];
        if part.kind != TypeSyntaxKind.Name || part.end != next + 1 || part.keyof { return false; }
        let name = source[part.token.start..part.token.end];
        if name != "string" && name != "number" && name != "bigint" && name != "any" { return false; }
        if name != "string" { plain_string = false; }
        let close = scan(source, part.token.end);
        if !spells(source, close, "}") { return false; }
        display.text.append("${");
        display.text.append(name);
        display.text.push('}');
        at = close.end;
        next += 1;
    }
}

// An unassigned read falls back to the declared union. Even a negative
// typeof guard can leave the variable unassigned on this path.
fn unassigned_primitive_union(checker: Checker&, source: const u8[:], owner: i64, receiver: i64, types: u8) -> bool {
    let scope .= checker.declarations[owner];
    if !checker.strict_null_checks || scope.function_declaration || scope.class_member || scope.namespace_owner >= 0 ||
       checker.arrow_scopes.len > 0 || !runs_in_current_flow(checker, -1) { return false; }
    let target = module_value_reference(checker, source, checker.expressions, owner, receiver);
    if target < 0 || target >= owner || !unassigned_module_read(checker, source, owner, target, receiver, false, false, false) {
        return false;
    }
    let variable .= checker.declarations[target];
    var declared = TYPE_UNKNOWN;
    for index in variable.type_start..variable.type_end {
        let part .= checker.type_members[index];
        if part.intersection || !signature_atom(checker, Span { start: index, end: index + 1 }) { return false; }
        let kind = primitive_type(source, part.token);
        if kind == TYPE_UNKNOWN { return false; }
        declared |= kind;
    }
    return declared == types;
}

fn check_primitive_member(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                          receiver: i64, types: u8, token: Token, constraint: Span = Span { start: 0, end: 0 },
                          optional: bool = false) {
    let name = source[token.start..token.end];
    if types == TYPE_VOID || types == TYPE_NEVER {
        seek_diagnostic(checker, source, token.start);
        report_missing_property(checker.diagnostics, path, checker.position, name,
                                if types == TYPE_NEVER || (optional && checker.strict_null_checks) { "never" } else { "void" });
        checker.failed = true;
        return;
    }
    if object_prototype_property(name) { return; }
    let expressions = checker.expressions;
    let node .= expressions[receiver];
    if types == TYPE_UNKNOWN || (types & ~(TYPE_STRING | TYPE_BOOLEAN | TYPE_NUMBER | TYPE_BIGINT)) != 0 { return; }
    let kinds: u8[4] = [TYPE_STRING, TYPE_NUMBER, TYPE_BIGINT, TYPE_BOOLEAN];
    let wrappers: const u8[:][4] = ["String", "Number", "BigInt", "Boolean"];
    var missing = TYPE_UNKNOWN;
    for i in kinds.len {
        let kind = kinds[i];
        if (types & kind) == 0 || contains_sorted_name(primitive_members(kind), name) { continue; }
        if global_binding(checker, wrappers[i]).has_type || contains(checker.aliases, wrappers[i]) { return; }
        missing = kind;
        break;
    }
    if missing == TYPE_UNKNOWN { return; }
    if node.kind == ExpressionKind.Leaf && node.token.kind == TokenKind.Identifier {
        if types == TYPE_STRING && ambient_union_receiver(checker, source, owner, receiver) {
            let declared = literal_reference_annotation(checker, source, owner, receiver);
            let span = contextual_type_span(checker, source, declared.start, declared.end);
            if string_literal_union_annotation(source, checker.type_members, span.start, span.end) {
                let alias = if declared.start + 1 == declared.end { object_member_name(source, checker.type_members[declared.start].token) }
                            else { "" };
                if check_ambient_union_property(checker, source, path, span, token, -1, alias, true) { return; }
            }
        }
        let local = local_reference(checker, receiver);
        if local >= 0 && checker.locals[local].catch_parameter && !checker.unknown_catch { return; }
        if checker.has_enum_bindings {
            let init = prior_variable_initializer(checker, source, expressions, owner, receiver, node.token.start, false);
            if init >= 0 && contains(checker.enum_definitions, enum_value_origin(checker, source, expressions, owner, init)) { return; }
        }
    }
    // For composite receivers, the primitive mask can still include siblings
    // eliminated by an element or property guard.
    let unassigned = missing != types && node.kind == ExpressionKind.Leaf &&
                     unassigned_primitive_union(checker, source, owner, receiver, types);
    if missing != types && !unassigned &&
       !(node.kind == ExpressionKind.Call && generic_array_result_source(checker, source, owner, node) >= 0) {
        if node.kind != ExpressionKind.Leaf || node.token.kind != TokenKind.Identifier { return; }
        let binding = source[node.token.start..node.token.end];
        if (find_parameter(checker, source, checker.declarations[owner], binding) < 0 &&
            (local_reference(checker, receiver) >= 0 || arrow_parameter(checker, source, expressions, owner, binding) < 0)) ||
           !unrefined_object_receiver(checker, source, checker.declarations, expressions, owner, receiver) { return; }
    }
    let first, last, _ = expression_annotation(checker, source, checker.declarations, expressions, owner, receiver);
    let annotation = Span { start: first, end: last };
    let forwarded = generic_call_literal(checker, source, owner, receiver);
    var display = Diagnostics {};
    let asserted, intersection = guarded_primitive_intersection(checker, source, owner, receiver);
    if intersection.start < intersection.end {
        if append_guarded_intersection(checker, source, asserted, intersection, display) {
            seek_diagnostic(checker, source, token.start);
            report_missing_property(checker.diagnostics, path, checker.position, name, display.text,
                                    primitive_suggestion(name, primitive_members(missing),
                                                         if missing == TYPE_STRING { checker.libraries } else { -1 }));
            checker.failed = true;
            return;
        }
        display.text.clear();
    }
    // A concrete call result has already instantiated the callee's T.
    // Only a reference to a type parameter can narrow to T & primitive.
    let parameter = if first < last && node.kind != ExpressionKind.Call {
        assignment_type_parameter(checker, source, first, last)
    } else { -1 };
    let enum_type = checker.has_enum_bindings && primitive_enum_display(checker, source, owner, receiver,
                          if constraint.start < constraint.end { constraint } else { annotation }, display);
    let substitution = conditional_input(checker, source, owner, receiver, types);
    var mapped_key: i32 = -1;
    if !enum_type && types == TYPE_STRING && checker.declared_context_scopes > 0 {
        if node.kind == ExpressionKind.Property {
            mapped_key = declared_contextual_property(checker, source, owner, receiver, 12).annotation.mapped_key;
        } else if node.kind == ExpressionKind.Leaf && node.token.kind == TokenKind.Identifier &&
                  local_reference(checker, receiver) < 0 {
            let binding = object_member_name(source, node.token);
            let formal = arrow_parameter(checker, source, expressions, owner, binding);
            if formal >= 0 && expressions[formal].binding >= 0 {
                mapped_key = declared_callback_binding(checker, source, formal, binding).mapped_key;
            }
        }
    }
    if substitution.len > 0 {
        display.text.append(substitution);
        display.text.append(" & ");
        append_type(display, types);
    } else if mapped_key >= 0 {
        append_mapped_key(source, mapped_key, display);
    } else if !enum_type && parameter >= 0 && missing == types {
        append_token(source, checker.type_members[parameter].token, display.text);
        if checker.type_members[parameter].base_end == parameter + 1 {
            display.text.append(" & ");
            append_type(display, types);
        }
    } else if !enum_type && !comparison_literal(checker, source, owner, receiver, annotation, display) &&
              (forwarded < 0 || !comparison_literal(checker, source, owner, forwarded, Span { start: 0, end: 0 }, display)) {
        display.text.clear();
        if types != TYPE_STRING || !template_receiver_display(checker, source, owner, receiver, annotation, display) {
            display.text.clear();
            append_type(display, types);
        }
    }
    let literal = if types == TYPE_NUMBER && checker.arrow_scopes.len > 0 {
        numeric_method_display(checker, source, owner, receiver, display)
    } else { 0 };
    var suggestion = if missing == types && literal == 0 {
        primitive_suggestion(name, primitive_members(missing), if missing == TYPE_STRING { checker.libraries } else { -1 })
    } else { "" };
    if missing == types && literal == 0 && suggestion.len == 0 {
        // Only methods redeclared by the wrapper participate in suggestions.
        let methods = if missing == TYPE_BOOLEAN { "valueOf" }
                      else if missing == TYPE_STRING { "toString valueOf" }
                      else { "toLocaleString toString valueOf" };
        suggestion = primitive_suggestion(name, methods);
    }
    seek_diagnostic(checker, source, token.start);
    report_missing_property(checker.diagnostics, path, checker.position, name, display.text, suggestion);
    if substitution.len > 0 && types == TYPE_BOOLEAN {
        checker.diagnostics.text.append("  Property '");
        checker.diagnostics.text.append(name);
        checker.diagnostics.text.append("' does not exist on type '");
        checker.diagnostics.text.append(substitution);
        checker.diagnostics.text.append(" & false'.\n");
    } else if missing != types || literal > 0 {
        checker.diagnostics.text.append("  Property '");
        checker.diagnostics.text.append(name);
        checker.diagnostics.text.append("' does not exist on type '");
        if literal > 0 { checker.diagnostics.text.append(display.text[..literal]); }
        // A widened boolean contributes false, then true, to the union.
        else if missing == TYPE_BOOLEAN && (first == last || unassigned) { checker.diagnostics.text.append("false"); }
        else { append_type(checker.diagnostics, missing); }
        checker.diagnostics.text.append("'.\n");
    }
    checker.failed = true;
}
