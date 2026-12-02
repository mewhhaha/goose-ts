import dom_names;

let LIB_ES5: u32 = 1;
let LIB_COLLECTIONS: u32 = 2;
let LIB_PROMISE: u32 = 4;
let LIB_ITERABLE: u32 = 8;
let LIB_BIGINT: u32 = 16;
let LIB_DOM: u32 = 32;
let LIB_PROMISE_SETTLED: u32 = 64;
let LIB_AGGREGATE_ERROR: u32 = 128;
let LIB_ERROR_OPTIONS: u32 = 256;
let LIB_OBJECT_ENUMERATION: u32 = 512;
let LIB_ARRAY_AT: u32 = 1024;
let LIB_ARRAY_FLAT: u32 = 2048;
let LIB_ARRAY_COPY: u32 = 4096;
let LIB_PROMISE_RESOLVERS: u32 = 8192;
let LIB_INTL_2016: u32 = 1 << 14;
let LIB_INTL_2017: u32 = 1 << 15;
let LIB_INTL_2018: u32 = 1 << 16;
let LIB_INTL_2019: u32 = 1 << 17;
let LIB_INTL_2020: u32 = 1 << 18;
let LIB_INTL_2021: u32 = 1 << 19;
let LIB_INTL_2022: u32 = 1 << 20;
let LIB_INTL_2023: u32 = 1 << 21;
let LIB_INTL_2025: u32 = 1 << 22;
let LIB_INTL_NEXT: u32 = 1 << 23;
let LIB_REFLECT: u32 = 1 << 24;
let LIB_PROXY: u32 = 1 << 25;
let LIB_WEAK_REFS: u32 = 1 << 26;
let LIB_REGEXP_GROUPS: u32 = 1 << 27;
let LIB_REGEXP_INDICES: u32 = 1 << 28;
let LIB_SYMBOL: u32 = 1 << 29;
let LIB_ES2015_CORE: u32 = 1 << 30;
let LIB_STRING_REPLACE_ALL: u32 = 1 << 31;
let LIB_INTL_BASE: u32 = LIB_ES5 | LIB_DOM;
let LIB_INTL_VALUES: u32 = LIB_INTL_BASE | LIB_INTL_2016 | LIB_INTL_2018 | LIB_INTL_2020 |
                          LIB_INTL_2021 | LIB_INTL_2022 | LIB_INTL_2025;
let LIB_INTL_NAMESPACE: u32 = LIB_INTL_VALUES | LIB_INTL_2017 | LIB_INTL_2019 | LIB_INTL_2023 | LIB_INTL_NEXT;
let LIB_ES2015: u32 = LIB_ES5 | LIB_COLLECTIONS | LIB_PROMISE | LIB_ITERABLE |
                      LIB_REFLECT | LIB_PROXY | LIB_SYMBOL | LIB_ES2015_CORE;
let LIB_ES2016: u32 = LIB_ES2015 | LIB_INTL_2016;
let LIB_ES2017: u32 = LIB_ES2016 | LIB_OBJECT_ENUMERATION | LIB_INTL_2017;
let LIB_ES2018: u32 = LIB_ES2017 | LIB_INTL_2018 | LIB_REGEXP_GROUPS;
let LIB_ES2019: u32 = LIB_ES2018 | LIB_ARRAY_FLAT | LIB_INTL_2019;
let LIB_ES2020: u32 = LIB_ES2019 | LIB_BIGINT | LIB_PROMISE_SETTLED | LIB_INTL_2020;
let LIB_ES2021: u32 = LIB_ES2020 | LIB_AGGREGATE_ERROR | LIB_INTL_2021 | LIB_WEAK_REFS | LIB_STRING_REPLACE_ALL;
let LIB_ES2022: u32 = LIB_ES2021 | LIB_ERROR_OPTIONS | LIB_ARRAY_AT | LIB_INTL_2022 | LIB_REGEXP_INDICES;
let LIB_MODERN: u32 = LIB_ES2022 | LIB_ARRAY_COPY | LIB_INTL_2023;
let LIB_ES2024: u32 = LIB_MODERN | LIB_PROMISE_RESOLVERS;
let LIB_ES2025: u32 = LIB_ES2024 | LIB_INTL_2025;
let LIB_ESNEXT: u32 = LIB_ES2025 | LIB_INTL_NEXT;

fn library_for_target(year: i64) -> u32 {
    if year == 9999 { return LIB_ESNEXT; }
    if year >= 2025 { return LIB_ES2025; }
    if year == 2024 { return LIB_ES2024; }
    if year == 2023 { return LIB_MODERN; }
    if year == 2022 { return LIB_ES2022; }
    if year == 2021 { return LIB_ES2021; }
    if year == 2020 { return LIB_ES2020; }
    if year == 2019 { return LIB_ES2019; }
    if year == 2018 { return LIB_ES2018; }
    if year == 2017 { return LIB_ES2017; }
    if year == 2016 { return LIB_ES2016; }
    if year >= 2015 { return LIB_ES2015; }
    return LIB_ES5;
}

fn library_option(name: const u8[:]) -> u32 {
    if name == "dom" { return LIB_DOM | LIB_ES2015; }
    if name == "es2015.core" { return LIB_ES2015_CORE; }
    if name == "es2015.collection" { return LIB_COLLECTIONS; }
    if name == "es2015.promise" { return LIB_PROMISE; }
    if name == "es2015.iterable" || name == "es2015.generator" ||
       name == "es2018.asynciterable" || name == "es2018.asyncgenerator" {
        return LIB_ITERABLE | LIB_SYMBOL;
    }
    if name == "es2015.symbol" { return LIB_SYMBOL; }
    if name == "es2015.proxy" { return LIB_PROXY; }
    if name == "es2015.reflect" { return LIB_REFLECT; }
    if name == "es2016.intl" { return LIB_INTL_2016; }
    if name == "es2017.intl" { return LIB_INTL_2017; }
    if name == "es2018.intl" { return LIB_INTL_2018; }
    if name == "es2018.regexp" { return LIB_REGEXP_GROUPS; }
    if name == "es2019.intl" { return LIB_INTL_2019; }
    if name == "es2020.intl" { return LIB_INTL_2020 | LIB_INTL_2018; }
    if name == "es2021.intl" { return LIB_INTL_2021; }
    if name == "es2022.intl" { return LIB_INTL_2022; }
    if name == "es2023.intl" { return LIB_INTL_2023; }
    if name == "es2025.intl" { return LIB_INTL_2025 | LIB_INTL_2018; }
    if name == "esnext.temporal" { return LIB_INTL_2020 | LIB_INTL_2025 | LIB_INTL_2018; }
    if name == "esnext.intl" { return LIB_INTL_NEXT | LIB_INTL_2020 | LIB_INTL_2025 | LIB_INTL_2018; }
    if name == "es2020.bigint" { return LIB_BIGINT | LIB_INTL_2020 | LIB_INTL_2018; }
    if name == "es2020.promise" { return LIB_PROMISE_SETTLED; }
    if name == "es2017.object" { return LIB_OBJECT_ENUMERATION; }
    if name == "es2019.array" { return LIB_ARRAY_FLAT; }
    if name == "es2021.promise" { return LIB_AGGREGATE_ERROR; }
    if name == "es2021.string" { return LIB_STRING_REPLACE_ALL; }
    if name == "es2021.weakref" { return LIB_WEAK_REFS; }
    if name == "es2022.error" { return LIB_AGGREGATE_ERROR | LIB_ERROR_OPTIONS; }
    if name == "es2022.regexp" { return LIB_REGEXP_INDICES; }
    if name == "es2022.array" { return LIB_ARRAY_AT; }
    if name == "es2023.array" { return LIB_ARRAY_COPY; }
    if name == "es2024.promise" { return LIB_PROMISE_RESOLVERS; }
    if name == "esnext" { return LIB_ESNEXT; }
    if name == "es6" { return LIB_ES2015; }
    if name == "es5" { return LIB_ES5; }
    if name.len != 6 || name[..2] != "es" { return 0; }
    var year = 0;
    for byte in name[2..] {
        if byte < '0' || byte > '9' { return 0; }
        year = year * 10 + byte - '0';
    }
    return library_for_target(year);
}

// The two masks describe the type and value namespaces, respectively.
fn standard_name_libraries(name: const u8[:]) -> u32, u32 {
    if name.len == 0 { return 0, 0; }
    match name[0] {
        'A' => {
            if name == "AggregateError" { return LIB_AGGREGATE_ERROR, LIB_AGGREGATE_ERROR; }
            if name == "AggregateErrorConstructor" { return LIB_AGGREGATE_ERROR, 0; }
            if name == "Array" || name == "ArrayBuffer" { return LIB_ES5, LIB_ES5; }
            if name == "ArrayBufferLike" ||
                name == "ArrayBufferView" ||
                name == "ArrayLike" ||
                name == "Awaited" { return LIB_ES5, 0; }
            if name == "AsyncGenerator" || name == "AsyncIterable" || name == "AsyncIterator" ||
               name == "AsyncIterableIterator" || name == "AsyncIteratorObject" { return LIB_ITERABLE, 0; }
            if name == "ArrayIterator" { return LIB_ITERABLE, 0; }
        },
        'B' => {
            if name == "BigInt" || name == "BigInt64Array" || name == "BigUint64Array" { return LIB_BIGINT, LIB_BIGINT; }
            if name == "Boolean" { return LIB_ES5, LIB_ES5; }
            if name == "BuiltinIteratorReturn" { return LIB_ITERABLE, 0; }
        },
        'C' => {
            if name == "Capitalize" || name == "ConstructorParameters" { return LIB_ES5, 0; }
        },
        'D' => {
            if name == "DataView" || name == "Date" { return LIB_ES5, LIB_ES5; }
        },
        'E' => {
            if name == "Error" || name == "EvalError" { return LIB_ES5, LIB_ES5; }
            if name == "ErrorOptions" { return LIB_ERROR_OPTIONS, 0; }
            if name == "Exclude" || name == "Extract" { return LIB_ES5, 0; }
        },
        'F' => {
            if name == "Float32Array" || name == "Float64Array" || name == "Function" { return LIB_ES5, LIB_ES5; }
            if name == "FinalizationRegistry" { return LIB_WEAK_REFS, LIB_WEAK_REFS; }
            if name == "FinalizationRegistryConstructor" { return LIB_WEAK_REFS, 0; }
        },
        'G' => {
            if name == "Generator" { return LIB_ITERABLE, 0; }
        },
        'I' => {
            if name == "Infinity" { return 0, LIB_ES5; }
            if name == "Intl" { return 0, LIB_INTL_VALUES; }
            if name == "InstanceType" { return LIB_ES5, 0; }
            if name == "Int16Array" || name == "Int32Array" || name == "Int8Array" { return LIB_ES5, LIB_ES5; }
            if name == "Iterable" || name == "IterableIterator" || name == "Iterator" || name == "IteratorObject" {
                return LIB_ITERABLE, 0;
            }
            if name == "IteratorResult" || name == "IteratorYieldResult" || name == "IteratorReturnResult" {
                return LIB_ITERABLE, 0;
            }
        },
        'J' => {
            if name == "JSON" { return 0, LIB_ES5; }
        },
        'L' => {
            if name == "Lowercase" { return LIB_ES5, 0; }
        },
        'M' => {
            if name == "Map" { return LIB_COLLECTIONS | LIB_ITERABLE, LIB_COLLECTIONS; }
            if name == "MapConstructor" { return LIB_COLLECTIONS | LIB_ITERABLE, 0; }
            if name == "MapIterator" { return LIB_ITERABLE, 0; }
            if name == "Math" { return 0, LIB_ES5; }
        },
        'N' => {
            if name == "NaN" { return 0, LIB_ES5; }
            if name == "NonNullable" { return LIB_ES5, 0; }
            if name == "Number" { return LIB_ES5, LIB_ES5; }
        },
        'O' => {
            if name == "Object" { return LIB_ES5, LIB_ES5; }
            if name == "Omit" { return LIB_ES5, 0; }
        },
        'P' => {
            if name == "Parameters" ||
                name == "Partial" ||
                name == "Pick" ||
                name == "PromiseLike" ||
                name == "PropertyKey" { return LIB_ES5, 0; }
            if name == "Promise" { return LIB_ES5, LIB_PROMISE; }
            if name == "PromiseConstructor" {
                return LIB_PROMISE | LIB_ITERABLE | LIB_PROMISE_SETTLED | LIB_AGGREGATE_ERROR | LIB_PROMISE_RESOLVERS, 0;
            }
            if name == "PromiseWithResolvers" { return LIB_PROMISE_RESOLVERS, 0; }
            if name == "Proxy" { return 0, LIB_PROXY; }
            if name == "ProxyConstructor" || name == "ProxyHandler" { return LIB_PROXY, 0; }
            if name == "PromiseFulfilledResult" ||
                name == "PromiseRejectedResult" ||
                name == "PromiseSettledResult" { return LIB_PROMISE_SETTLED, 0; }
        },
        'R' => {
            if name == "RangeError" || name == "ReferenceError" { return LIB_ES5, LIB_ES5; }
            if name == "Reflect" { return 0, LIB_REFLECT; }
            if name == "RegExp" { return LIB_ES5 | LIB_REGEXP_GROUPS | LIB_REGEXP_INDICES, LIB_ES5; }
            if name == "RegExpExecArray" || name == "RegExpMatchArray" {
                return LIB_ES5 | LIB_REGEXP_GROUPS | LIB_REGEXP_INDICES, 0;
            }
            if name == "RegExpIndicesArray" { return LIB_REGEXP_INDICES, 0; }
            if name == "Readonly" ||
                name == "ReadonlyArray" ||
                name == "Record" ||
                name == "Required" ||
                name == "ReturnType" { return LIB_ES5, 0; }
            if name == "ReadonlyMap" || name == "ReadonlySet" { return LIB_COLLECTIONS | LIB_ITERABLE, 0; }
        },
        'S' => {
            if name == "Set" { return LIB_COLLECTIONS | LIB_ITERABLE, LIB_COLLECTIONS; }
            if name == "SetConstructor" { return LIB_COLLECTIONS | LIB_ITERABLE, 0; }
            if name == "SetIterator" || name == "StringIterator" { return LIB_ITERABLE, 0; }
            if name == "String" || name == "SyntaxError" { return LIB_ES5, LIB_ES5; }
            if name == "Symbol" { return LIB_ES5, LIB_SYMBOL; }
            if name == "SymbolConstructor" { return LIB_SYMBOL, 0; }
        },
        'T' => {
            if name == "TypeError" { return LIB_ES5, LIB_ES5; }
        },
        'U' => {
            if name == "URIError" ||
                name == "Uint16Array" ||
                name == "Uint32Array" ||
                name == "Uint8Array" ||
                name == "Uint8ClampedArray" { return LIB_ES5, LIB_ES5; }
            if name == "Uncapitalize" || name == "Uppercase" { return LIB_ES5, 0; }
        },
        'W' => {
            if name == "WeakMap" || name == "WeakSet" { return LIB_COLLECTIONS | LIB_ITERABLE, LIB_COLLECTIONS; }
            if name == "WeakMapConstructor" || name == "WeakSetConstructor" { return LIB_COLLECTIONS | LIB_ITERABLE, 0; }
            if name == "WeakRef" { return LIB_WEAK_REFS, LIB_WEAK_REFS; }
            if name == "WeakRefConstructor" { return LIB_WEAK_REFS, 0; }
        },
        'd' => {
            if name == "decodeURI" || name == "decodeURIComponent" { return 0, LIB_ES5; }
        },
        'e' => {
            if name == "encodeURI" || name == "encodeURIComponent" || name == "eval" { return 0, LIB_ES5; }
        },
        'g' => {
            if name == "globalThis" { return 0, LIB_ES5; }
        },
        'i' => {
            if name == "isFinite" || name == "isNaN" { return 0, LIB_ES5; }
        },
        'p' => {
            if name == "parseFloat" || name == "parseInt" { return 0, LIB_ES5; }
        },
        _ => {},
    }
    return 0, 0;
}

enum DomLibraryType { Unknown, Window, Document, DatasetElement, StringMap, StringOrUndefined }

struct DomLibraryProperty {
    kind: DomLibraryType = DomLibraryType.Unknown,
    readonly_property: bool = false,
    indexed: bool = false,
}

fn dom_library_type(name: const u8[:]) -> DomLibraryType {
    if name == "Window" { return DomLibraryType.Window; }
    if name == "Document" || name == "HTMLDocument" || name == "XMLDocument" { return DomLibraryType.Document; }
    if name == "DOMStringMap" { return DomLibraryType.StringMap; }
    if name.len > 7 && name[name.len - 7..] == "Element" &&
       (starts_with(name, "HTML") || starts_with(name, "SVG") || starts_with(name, "MathML")) &&
       dom_contains_name(name, true) { return DomLibraryType.DatasetElement; }
    return DomLibraryType.Unknown;
}

fn dom_library_property(receiver: DomLibraryType, name: const u8[:]) -> DomLibraryProperty {
    if receiver == DomLibraryType.Window && name == "document" {
        return DomLibraryProperty { kind: DomLibraryType.Document, readonly_property: true };
    }
    if receiver == DomLibraryType.Document && (name == "documentElement" || name == "body" || name == "head") {
        return DomLibraryProperty { kind: DomLibraryType.DatasetElement, readonly_property: name != "body" };
    }
    if receiver == DomLibraryType.DatasetElement && name == "dataset" {
        return DomLibraryProperty { kind: DomLibraryType.StringMap, readonly_property: true };
    }
    if receiver == DomLibraryType.StringMap {
        return DomLibraryProperty { kind: DomLibraryType.StringOrUndefined, indexed: true };
    }
    return DomLibraryProperty {};
}

fn dom_contains_name(name: const u8[:], type_name: bool) -> bool {
    if name.len == 0 { return false; }
    let initial = name[0] as i64;
    let bucket = if initial >= 'A' && initial <= 'Z' { initial - 'A' }
                 else if initial >= 'a' && initial <= 'z' { initial - 'a' + 26 }
                 else { -1 };
    if bucket < 0 { return false; }
    let names = if type_name { DOM_TYPE_NAMES[bucket] } else { DOM_VALUE_NAMES[bucket] };
    return contains_sorted_name(names, name);
}

fn contains_sorted_name(names: const u8[:], name: const u8[:]) -> bool {
    var low = 0;
    var high = names.len;
    while low < high {
        var start = low + (high - low) / 2;
        while start > low && names[start - 1] != ' ' { start -= 1; }
        var end = start;
        while end < high && names[end] != ' ' { end += 1; }
        let order = compare(names[start..end], name);
        if order == 0 { return true; }
        if order < 0 { low = end + 1; }
        else { high = start; }
    }
    return false;
}

// Names from the ECMAScript declarations shipped with tsc-rs 0.8.0.
let ES5_TYPE_NAMES: const u8[:] = "Array ArrayBuffer ArrayBufferConstructor ArrayBufferLike ArrayBufferTypes ArrayBufferView ArrayConstructor ArrayLike Awaited Boolean BooleanConstructor CallableFunction Capitalize ClassAccessorDecoratorContext ClassAccessorDecoratorResult ClassAccessorDecoratorTarget ClassDecorator ClassDecoratorContext ClassFieldDecoratorContext ClassGetterDecoratorContext ClassMemberDecoratorContext ClassMethodDecoratorContext ClassSetterDecoratorContext ConcatArray ConstructorParameters DataView DataViewConstructor Date DateConstructor DecoratorContext DecoratorMetadata DecoratorMetadataObject Error ErrorConstructor EvalError EvalErrorConstructor Exclude Extract Float32Array Float32ArrayConstructor Float64Array Float64ArrayConstructor Function FunctionConstructor IArguments ImportAssertions ImportAttributes ImportCallOptions ImportMeta InstanceType Int16Array Int16ArrayConstructor Int32Array Int32ArrayConstructor Int8Array Int8ArrayConstructor JSON Lowercase Math MethodDecorator NewableFunction NoInfer NonNullable Number NumberConstructor Object ObjectConstructor Omit OmitThisParameter ParameterDecorator Parameters Partial Pick Promise PromiseConstructorLike PromiseLike PropertyDecorator PropertyDescriptor PropertyDescriptorMap PropertyKey RangeError RangeErrorConstructor Readonly ReadonlyArray Record ReferenceError ReferenceErrorConstructor RegExp RegExpConstructor RegExpExecArray RegExpMatchArray Required ReturnType String StringConstructor Symbol SyntaxError SyntaxErrorConstructor TemplateStringsArray ThisParameterType ThisType TypeError TypeErrorConstructor TypedPropertyDescriptor URIError URIErrorConstructor Uint16Array Uint16ArrayConstructor Uint32Array Uint32ArrayConstructor Uint8Array Uint8ArrayConstructor Uint8ClampedArray Uint8ClampedArrayConstructor Uncapitalize Uppercase WeakKey WeakKeyTypes";
let ES5_VALUE_NAMES: const u8[:] = "Array ArrayBuffer Boolean DataView Date Error EvalError Float32Array Float64Array Function Infinity Int16Array Int32Array Int8Array Intl JSON Math NaN Number Object RangeError ReferenceError RegExp String SyntaxError TypeError URIError Uint16Array Uint32Array Uint8Array Uint8ClampedArray decodeURI decodeURIComponent encodeURI encodeURIComponent escape eval isFinite isNaN parseFloat parseInt unescape";
let ES2015_CORE_TYPE_NAMES: const u8[:] = "Array ArrayConstructor DateConstructor Float32Array Float64Array Function Int16Array Int32Array Int8Array Math NumberConstructor ObjectConstructor ReadonlyArray RegExp RegExpConstructor String StringConstructor Uint16Array Uint32Array Uint8Array Uint8ClampedArray";

let REFLECT_NAMESPACE = StandardNamespace {
    name: "Reflect", types: "",
    values: "apply construct defineProperty deleteProperty get getOwnPropertyDescriptor getPrototypeOf has isExtensible ownKeys preventExtensions set setPrototypeOf",
};

fn builtin_namespace(libraries: u32, name: const u8[:]) -> const StandardNamespace&? {
    if (libraries & LIB_REFLECT) != 0 && name == "Reflect" { return REFLECT_NAMESPACE; }
    if (libraries & LIB_DOM) != 0 {
        for &scope in DOM_NAMESPACES {
            if scope.name == name { return scope; }
        }
    }
    return null;
}

fn namespace_member_suggestion(scope: const StandardNamespace&, name: const u8[:]) -> const u8[:] {
    var distance = (name.len * 2 / 5 + 1) * 10;
    var suggestion: const u8[:] = "";
    let lists = [scope.types, scope.values];
    for names in lists {
        var start = 0;
        while start < names.len {
            var end = start;
            while end < names.len && names[end] != ' ' { end += 1; }
            let candidate = names[start..end];
            if candidate != name {
                let cost = property_spelling_distance(name, candidate, distance);
                if cost < distance {
                    suggestion = candidate;
                    distance = cost;
                }
            }
            start = end + 1;
        }
    }
    return suggestion;
}

fn standard_type(libraries: u32, name: const u8[:]) -> bool {
    let types, _ = standard_name_libraries(name);
    return (libraries & types) != 0 ||
           ((libraries & LIB_ES5) != 0 && contains_sorted_name(ES5_TYPE_NAMES, name)) ||
           ((libraries & LIB_ES2015_CORE) != 0 && contains_sorted_name(ES2015_CORE_TYPE_NAMES, name)) ||
           ((libraries & LIB_DOM) != 0 && dom_contains_name(name, true));
}

fn standard_value(libraries: u32, name: const u8[:]) -> bool {
    let _, values = standard_name_libraries(name);
    return (libraries & values) != 0 ||
           ((libraries & LIB_ES5) != 0 && contains_sorted_name(ES5_VALUE_NAMES, name)) ||
           ((libraries & LIB_DOM) != 0 && dom_contains_name(name, false));
}

struct IntlMember {
    name: const u8[:],
    libraries: u32,
    type_member: bool = true,
}

// Keep declaration order for equally close spelling suggestions.
let INTL_MEMBERS: IntlMember[85] = [
    IntlMember { name: "CollatorOptions", libraries: LIB_INTL_BASE },
    IntlMember { name: "ResolvedCollatorOptions", libraries: LIB_INTL_BASE },
    IntlMember { name: "Collator", libraries: LIB_INTL_BASE },
    IntlMember { name: "CollatorConstructor", libraries: LIB_INTL_BASE | LIB_INTL_2020 },
    IntlMember { name: "NumberFormatOptionsStyleRegistry", libraries: LIB_INTL_BASE | LIB_INTL_2020 },
    IntlMember { name: "NumberFormatOptionsStyle", libraries: LIB_INTL_BASE },
    IntlMember { name: "NumberFormatOptionsCurrencyDisplayRegistry", libraries: LIB_INTL_BASE | LIB_INTL_2020 },
    IntlMember { name: "NumberFormatOptionsCurrencyDisplay", libraries: LIB_INTL_BASE },
    IntlMember { name: "NumberFormatOptionsUseGroupingRegistry", libraries: LIB_INTL_BASE | LIB_INTL_2023 },
    IntlMember { name: "NumberFormatOptionsUseGrouping", libraries: LIB_INTL_BASE },
    IntlMember { name: "ResolvedNumberFormatOptionsUseGrouping", libraries: LIB_INTL_BASE },
    IntlMember { name: "NumberFormatOptions", libraries: LIB_INTL_BASE | LIB_INTL_2020 | LIB_INTL_2023 },
    IntlMember { name: "ResolvedNumberFormatOptions", libraries: LIB_INTL_BASE | LIB_INTL_2020 | LIB_INTL_2023 },
    IntlMember { name: "NumberFormat", libraries: LIB_INTL_BASE | LIB_INTL_2018 | LIB_INTL_2023 | LIB_BIGINT },
    IntlMember { name: "NumberFormatConstructor", libraries: LIB_INTL_BASE | LIB_INTL_2020 },
    IntlMember { name: "DateTimeFormatOptions", libraries: LIB_INTL_BASE | LIB_INTL_2020 | LIB_INTL_2021 },
    IntlMember { name: "ResolvedDateTimeFormatOptions", libraries: LIB_INTL_BASE | LIB_INTL_2021 },
    IntlMember { name: "DateTimeFormat", libraries: LIB_INTL_BASE | LIB_INTL_2017 | LIB_INTL_2021 | LIB_INTL_NEXT },
    IntlMember { name: "DateTimeFormatConstructor", libraries: LIB_INTL_BASE | LIB_INTL_2020 },
    IntlMember { name: "getCanonicalLocales", libraries: LIB_INTL_2016, type_member: false },
    IntlMember { name: "DateTimeFormatPartTypesRegistry", libraries: LIB_INTL_2017 | LIB_INTL_2019 | LIB_INTL_2021 },
    IntlMember { name: "DateTimeFormatPartTypes", libraries: LIB_INTL_2017 },
    IntlMember { name: "DateTimeFormatPart", libraries: LIB_INTL_2017 },
    IntlMember { name: "LDMLPluralRule", libraries: LIB_INTL_2018 },
    IntlMember { name: "PluralRuleType", libraries: LIB_INTL_2018 },
    IntlMember { name: "PluralRulesOptions", libraries: LIB_INTL_2018 },
    IntlMember { name: "ResolvedPluralRulesOptions", libraries: LIB_INTL_2018 },
    IntlMember { name: "PluralRules", libraries: LIB_INTL_2018 },
    IntlMember { name: "PluralRulesConstructor", libraries: LIB_INTL_2018 | LIB_INTL_2020 },
    IntlMember { name: "NumberFormatPartTypeRegistry", libraries: LIB_INTL_2018 | LIB_INTL_2020 },
    IntlMember { name: "NumberFormatPartTypes", libraries: LIB_INTL_2018 },
    IntlMember { name: "NumberFormatPart", libraries: LIB_INTL_2018 },
    IntlMember { name: "UnicodeBCP47LocaleIdentifier", libraries: LIB_INTL_2020 },
    IntlMember { name: "RelativeTimeFormatUnit", libraries: LIB_INTL_2020 },
    IntlMember { name: "RelativeTimeFormatUnitSingular", libraries: LIB_INTL_2020 },
    IntlMember { name: "RelativeTimeFormatLocaleMatcher", libraries: LIB_INTL_2020 },
    IntlMember { name: "RelativeTimeFormatNumeric", libraries: LIB_INTL_2020 },
    IntlMember { name: "RelativeTimeFormatStyle", libraries: LIB_INTL_2020 },
    IntlMember { name: "LocalesArgument", libraries: LIB_INTL_2020 },
    IntlMember { name: "RelativeTimeFormatOptions", libraries: LIB_INTL_2020 },
    IntlMember { name: "ResolvedRelativeTimeFormatOptions", libraries: LIB_INTL_2020 },
    IntlMember { name: "RelativeTimeFormatPart", libraries: LIB_INTL_2020 },
    IntlMember { name: "RelativeTimeFormat", libraries: LIB_INTL_2020 },
    IntlMember { name: "NumberFormatOptionsSignDisplayRegistry", libraries: LIB_INTL_2020 | LIB_INTL_2023 },
    IntlMember { name: "NumberFormatOptionsSignDisplay", libraries: LIB_INTL_2020 },
    IntlMember { name: "LocaleHourCycleKey", libraries: LIB_INTL_2020 },
    IntlMember { name: "LocaleCollationCaseFirst", libraries: LIB_INTL_2020 },
    IntlMember { name: "LocaleOptions", libraries: LIB_INTL_2020 },
    IntlMember { name: "Locale", libraries: LIB_INTL_2020 | LIB_INTL_NEXT },
    IntlMember { name: "DisplayNamesFallback", libraries: LIB_INTL_2020 },
    IntlMember { name: "DisplayNamesType", libraries: LIB_INTL_2020 },
    IntlMember { name: "DisplayNamesLanguageDisplay", libraries: LIB_INTL_2020 },
    IntlMember { name: "DisplayNamesOptions", libraries: LIB_INTL_2020 },
    IntlMember { name: "ResolvedDisplayNamesOptions", libraries: LIB_INTL_2020 },
    IntlMember { name: "DisplayNames", libraries: LIB_INTL_2020 },
    IntlMember { name: "DateTimeRangeFormatPart", libraries: LIB_INTL_2021 },
    IntlMember { name: "ListFormatLocaleMatcher", libraries: LIB_INTL_2021 },
    IntlMember { name: "ListFormatType", libraries: LIB_INTL_2021 },
    IntlMember { name: "ListFormatStyle", libraries: LIB_INTL_2021 },
    IntlMember { name: "ListFormatOptions", libraries: LIB_INTL_2021 },
    IntlMember { name: "ResolvedListFormatOptions", libraries: LIB_INTL_2021 },
    IntlMember { name: "ListFormat", libraries: LIB_INTL_2021 },
    IntlMember { name: "SegmenterOptions", libraries: LIB_INTL_2022 },
    IntlMember { name: "Segmenter", libraries: LIB_INTL_2022 },
    IntlMember { name: "ResolvedSegmenterOptions", libraries: LIB_INTL_2022 },
    IntlMember { name: "SegmentIterator", libraries: LIB_INTL_2022 },
    IntlMember { name: "Segments", libraries: LIB_INTL_2022 },
    IntlMember { name: "SegmentData", libraries: LIB_INTL_2022 },
    IntlMember { name: "supportedValuesOf", libraries: LIB_INTL_2022, type_member: false },
    IntlMember { name: "NumberFormatRangePartTypeRegistry", libraries: LIB_INTL_2023 },
    IntlMember { name: "NumberFormatRangePartTypes", libraries: LIB_INTL_2023 },
    IntlMember { name: "NumberRangeFormatPart", libraries: LIB_INTL_2023 },
    IntlMember { name: "StringNumericLiteral", libraries: LIB_INTL_2023 },
    IntlMember { name: "DurationFormatLocaleMatcher", libraries: LIB_INTL_2025 },
    IntlMember { name: "DurationFormatStyle", libraries: LIB_INTL_2025 },
    IntlMember { name: "DurationFormatDisplayOption", libraries: LIB_INTL_2025 },
    IntlMember { name: "DurationFormatUnit", libraries: LIB_INTL_2025 },
    IntlMember { name: "DurationFormatUnitSingular", libraries: LIB_INTL_2025 },
    IntlMember { name: "DurationFormatPart", libraries: LIB_INTL_2025 },
    IntlMember { name: "DurationFormatOptions", libraries: LIB_INTL_2025 },
    IntlMember { name: "DurationFormat", libraries: LIB_INTL_2025 },
    IntlMember { name: "ResolvedDurationFormatOptions", libraries: LIB_INTL_2025 },
    IntlMember { name: "FormattableTemporalObject", libraries: LIB_INTL_NEXT },
    IntlMember { name: "TextInfo", libraries: LIB_INTL_NEXT },
    IntlMember { name: "WeekInfo", libraries: LIB_INTL_NEXT },
];

fn intl_member(libraries: u32, name: const u8[:]) -> const IntlMember&? {
    for &member in INTL_MEMBERS {
        if (libraries & member.libraries) != 0 && member.name == name { return member; }
    }
    return null;
}

fn intl_member_suggestion(libraries: u32, name: const u8[:]) -> const u8[:] {
    var distance = (name.len * 2 / 5 + 1) * 10;
    var suggestion: const u8[:] = "";
    for &member in INTL_MEMBERS {
        if (libraries & member.libraries) == 0 || member.name == name { continue; }
        let cost = property_spelling_distance(name, member.name, distance);
        if cost >= distance { continue; }
        suggestion = member.name;
        distance = cost;
    }
    return suggestion;
}

fn node_builtin_module(name: const u8[:]) -> bool {
    let prefixed = name.len >= 5 && name[..5] == "node:";
    let module_name = if prefixed { name[5..] } else { name };
    if prefixed && (module_name == "quic" || module_name == "sea" || module_name == "sqlite" ||
                    module_name == "test" || module_name == "test/reporters") { return true; }
    return module_name == "assert" || module_name == "assert/strict" || module_name == "async_hooks" ||
           module_name == "buffer" || module_name == "child_process" || module_name == "cluster" ||
           module_name == "console" || module_name == "constants" || module_name == "crypto" ||
           module_name == "dgram" || module_name == "diagnostics_channel" || module_name == "dns" ||
           module_name == "dns/promises" || module_name == "domain" || module_name == "events" ||
           module_name == "fs" || module_name == "fs/promises" || module_name == "http" ||
           module_name == "http2" || module_name == "https" || module_name == "inspector" ||
           module_name == "inspector/promises" || module_name == "module" || module_name == "net" ||
           module_name == "os" || module_name == "path" || module_name == "path/posix" ||
           module_name == "path/win32" || module_name == "perf_hooks" || module_name == "process" ||
           module_name == "punycode" || module_name == "querystring" || module_name == "readline" ||
           module_name == "readline/promises" || module_name == "repl" || module_name == "stream" ||
           module_name == "stream/consumers" || module_name == "stream/promises" ||
           module_name == "stream/web" || module_name == "string_decoder" || module_name == "sys" ||
           module_name == "timers" || module_name == "timers/promises" || module_name == "tls" ||
           module_name == "trace_events" || module_name == "tty" || module_name == "url" ||
           module_name == "util" || module_name == "util/types" || module_name == "v8" ||
           module_name == "vm" || module_name == "wasi" || module_name == "worker_threads" ||
           module_name == "zlib";
}
