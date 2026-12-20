import dom_names;
import worker_names;

let LIB_ES5: i64 = 1;
let LIB_COLLECTIONS: i64 = 2;
let LIB_PROMISE: i64 = 4;
let LIB_ITERABLE: i64 = 8;
let LIB_BIGINT: i64 = 16;
let LIB_DOM: i64 = 32;
let LIB_PROMISE_SETTLED: i64 = 64;
let LIB_AGGREGATE_ERROR: i64 = 128;
let LIB_ERROR_OPTIONS: i64 = 256;
let LIB_OBJECT_ENUMERATION: i64 = 512;
let LIB_ARRAY_AT: i64 = 1024;
let LIB_ARRAY_FLAT: i64 = 2048;
let LIB_ARRAY_COPY: i64 = 4096;
let LIB_PROMISE_RESOLVERS: i64 = 8192;
let LIB_INTL_2016: i64 = 1 << 14;
let LIB_INTL_2017: i64 = 1 << 15;
let LIB_INTL_2018: i64 = 1 << 16;
let LIB_INTL_2019: i64 = 1 << 17;
let LIB_INTL_2020: i64 = 1 << 18;
let LIB_INTL_2021: i64 = 1 << 19;
let LIB_INTL_2022: i64 = 1 << 20;
let LIB_INTL_2023: i64 = 1 << 21;
let LIB_INTL_2025: i64 = 1 << 22;
let LIB_INTL_NEXT: i64 = 1 << 23;
let LIB_REFLECT: i64 = 1 << 24;
let LIB_PROXY: i64 = 1 << 25;
let LIB_WEAK_REFS: i64 = 1 << 26;
let LIB_REGEXP_GROUPS: i64 = 1 << 27;
let LIB_REGEXP_INDICES: i64 = 1 << 28;
let LIB_SYMBOL: i64 = 1 << 29;
let LIB_ES2015_CORE: i64 = 1 << 30;
let LIB_STRING_REPLACE_ALL: i64 = 1 << 31;
let LIB_SHARED_MEMORY: i64 = 1 << 32;
let LIB_FLOAT16: i64 = 1 << 33;
let LIB_WORKER: i64 = 1 << 34;
let LIB_IMPORT_SCRIPTS: i64 = 1 << 35;
let LIB_STRING_PAD: i64 = 1 << 36;
let LIB_STRING_TRIM: i64 = 1 << 37;
let LIB_STRING_MATCH_ALL: i64 = 1 << 38;
let LIB_STRING_AT: i64 = 1 << 39;
let LIB_STRING_WELL_FORMED: i64 = 1 << 40;
let LIB_OBJECT_GROUP_BY: i64 = 1 << 41;
let LIB_MAP_GROUP_BY: i64 = 1 << 42;
let LIB_JSON_CONTEXT: i64 = 1 << 43;
let LIB_ITERATOR_HELPERS: i64 = 1 << 44;
let LIB_ARRAY_INCLUDES: i64 = 1 << 45;
let LIB_RESIZABLE_BUFFER: i64 = 1 << 46;
let LIB_GROWABLE_BUFFER: i64 = 1 << 47;
let LIB_UINT8_ENCODING: i64 = 1 << 48;
let LIB_ES2026_BUNDLE: i64 = 1 << 49;
let LIB_ASYNC_ITERABLE: i64 = 1 << 50;
let LIB_SYMBOL_METADATA: i64 = 1 << 51;
let LIB_SYMBOL_MATCH_ALL: i64 = 1 << 52;
let LIB_TYPED_ARRAYS_2017: i64 = 1 << 53;
let LIB_MAP_UPSERT: i64 = 1 << 54;
let LIB_ARRAY_FROM_ASYNC: i64 = 1 << 55;
let LIB_WELL_KNOWN_SYMBOLS: i64 = 1 << 56;
let LIB_REGEXP_UNICODE_SETS: i64 = 1 << 57;
let LIB_TEMPORAL_DATE: i64 = 1 << 58;
let LIB_SCRIPT_HOST: i64 = 1 << 59;
let LIB_DATE_2017: i64 = 1 << 60;
let LIB_SYMBOL_DESCRIPTION: i64 = 1 << 61;
let LIB_OBJECT_FROM_ENTRIES: i64 = 1 << 62;
let LIB_PROMISE_TRY: i64 = 1 << 63;
let LIB_INTL_BASE: i64 = LIB_ES5 | LIB_DOM;
let LIB_INTL_VALUES: i64 = LIB_INTL_BASE | LIB_INTL_2016 | LIB_INTL_2018 | LIB_INTL_2020 |
                          LIB_INTL_2021 | LIB_INTL_2022 | LIB_INTL_2025;
let LIB_INTL_NAMESPACE: i64 = LIB_INTL_VALUES | LIB_INTL_2017 | LIB_INTL_2019 | LIB_INTL_2023 | LIB_INTL_NEXT;
let LIB_ES2015: i64 = LIB_ES5 | LIB_COLLECTIONS | LIB_PROMISE | LIB_ITERABLE |
                      LIB_REFLECT | LIB_PROXY | LIB_SYMBOL | LIB_WELL_KNOWN_SYMBOLS | LIB_ES2015_CORE;
let LIB_ES2016: i64 = LIB_ES2015 | LIB_INTL_2016 | LIB_ARRAY_INCLUDES;
let LIB_ES2017: i64 = LIB_ES2016 | LIB_OBJECT_ENUMERATION | LIB_INTL_2017 | LIB_SHARED_MEMORY |
                      LIB_STRING_PAD | LIB_TYPED_ARRAYS_2017 | LIB_DATE_2017;
let LIB_ES2018: i64 = LIB_ES2017 | LIB_INTL_2018 | LIB_REGEXP_GROUPS | LIB_ASYNC_ITERABLE;
let LIB_ES2019: i64 = LIB_ES2018 | LIB_ARRAY_FLAT | LIB_INTL_2019 | LIB_STRING_TRIM | LIB_SYMBOL_DESCRIPTION |
                      LIB_OBJECT_FROM_ENTRIES;
let LIB_ES2020: i64 = LIB_ES2019 | LIB_BIGINT | LIB_PROMISE_SETTLED | LIB_INTL_2020 | LIB_STRING_MATCH_ALL | LIB_SYMBOL_MATCH_ALL;
let LIB_ES2021: i64 = LIB_ES2020 | LIB_AGGREGATE_ERROR | LIB_INTL_2021 | LIB_WEAK_REFS | LIB_STRING_REPLACE_ALL;
let LIB_ES2022: i64 = LIB_ES2021 | LIB_ERROR_OPTIONS | LIB_ARRAY_AT | LIB_INTL_2022 | LIB_REGEXP_INDICES | LIB_STRING_AT;
let LIB_MODERN: i64 = LIB_ES2022 | LIB_ARRAY_COPY | LIB_INTL_2023;
let LIB_ES2024: i64 = LIB_MODERN | LIB_PROMISE_RESOLVERS | LIB_STRING_WELL_FORMED | LIB_OBJECT_GROUP_BY | LIB_MAP_GROUP_BY |
                      LIB_RESIZABLE_BUFFER | LIB_GROWABLE_BUFFER | LIB_REGEXP_UNICODE_SETS;
let LIB_ES2025: i64 = LIB_ES2024 | LIB_INTL_2025 | LIB_FLOAT16 | LIB_ITERATOR_HELPERS | LIB_PROMISE_TRY;
let LIB_ESNEXT: i64 = LIB_ES2025 | LIB_JSON_CONTEXT | LIB_INTL_NEXT | LIB_UINT8_ENCODING | LIB_SYMBOL_METADATA |
                      LIB_MAP_UPSERT | LIB_TEMPORAL_DATE | LIB_ARRAY_FROM_ASYNC;

fn library_for_target(year: i64) -> i64 {
    if year == 9999 { return LIB_ESNEXT; }
    if year >= 2026 { return LIB_ES2025 | LIB_JSON_CONTEXT | LIB_ES2026_BUNDLE; }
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

// A component library may declare a core interface without defining its
// constructor value. Track these types separately from the API feature mask.
let GLOBAL_ARRAY: i64 = 1;
let GLOBAL_FUNCTION: i64 = 2;
let GLOBAL_ARGUMENTS: i64 = 4;
let GLOBAL_NUMBER: i64 = 8;
let GLOBAL_REGEXP: i64 = 16;
let GLOBAL_STRING: i64 = 32;

fn component_global_types(name: const u8[:]) -> i64 {
    // Include transitive reference libraries, e.g. es2015.symbol.wellknown
    // from es2021.weakref and es2015.iterable from es2020.string.
    let iterable = GLOBAL_ARRAY | GLOBAL_ARGUMENTS | GLOBAL_STRING;
    if contains_sorted_name("es2015.core es2015.symbol.wellknown es2017.sharedmemory es2021.weakref esnext.date esnext.intl esnext.modulesource esnext.temporal", name) {
        return GLOBAL_ARRAY | GLOBAL_FUNCTION | GLOBAL_REGEXP | GLOBAL_STRING;
    }
    if contains_sorted_name("es2015.generator es2015.iterable es2018.asyncgenerator es2018.asynciterable es2019.object es2025.float16 es2025.iterator es2026.iterator es2026.math esnext.disposable esnext.iterator", name) {
        return iterable;
    }
    if name == "es2020.string" || name == "es2020.symbol.wellknown" { return iterable | GLOBAL_REGEXP; }
    if contains_sorted_name("es2016.array.include es2019.array es2022.array es2023.array", name) { return GLOBAL_ARRAY; }
    if contains_sorted_name("es2017.string es2019.string es2021.string es2022.string es2024.string", name) { return GLOBAL_STRING; }
    if contains_sorted_name("es2018.regexp es2022.regexp es2024.regexp", name) { return GLOBAL_REGEXP; }
    if name == "es2020.number" { return GLOBAL_NUMBER; }
    if name == "esnext.decorators" { return GLOBAL_FUNCTION; }
    return 0;
}

fn library_option(name: const u8[:]) -> i64 {
    if name == "dom" { return LIB_DOM | LIB_ES2015; }
    if name == "webworker" { return LIB_WORKER; }
    if name == "webworker.importscripts" { return LIB_IMPORT_SCRIPTS; }
    if name == "es2015.core" { return LIB_ES2015_CORE; }
    if name == "es2015.collection" { return LIB_COLLECTIONS; }
    if name == "es2015.promise" { return LIB_PROMISE; }
    if name == "es2015.iterable" || name == "es2015.generator" { return LIB_ITERABLE | LIB_SYMBOL; }
    if name == "es2018.asynciterable" || name == "es2018.asyncgenerator" {
        return LIB_ITERABLE | LIB_SYMBOL | LIB_ASYNC_ITERABLE;
    }
    if name == "es2020.symbol.wellknown" { return LIB_SYMBOL_MATCH_ALL | LIB_SYMBOL; }
    if name == "esnext.decorators" { return LIB_SYMBOL_METADATA | LIB_SYMBOL; }
    if name == "es2019.symbol" { return LIB_SYMBOL_DESCRIPTION; }
    if name == "es2015.symbol" { return LIB_SYMBOL; }
    if name == "es2015.symbol.wellknown" { return LIB_SYMBOL | LIB_WELL_KNOWN_SYMBOLS; }
    if name == "scripthost" { return LIB_SCRIPT_HOST; }
    if name == "esnext.date" { return LIB_TEMPORAL_DATE | LIB_SYMBOL | LIB_WELL_KNOWN_SYMBOLS; }
    if name == "es2024.regexp" { return LIB_REGEXP_UNICODE_SETS; }
    if name == "es2015.proxy" { return LIB_PROXY; }
    if name == "es2015.reflect" { return LIB_REFLECT; }
    if name == "es2016.intl" { return LIB_INTL_2016; }
    if name == "es2016.array.include" { return LIB_ARRAY_INCLUDES; }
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
    if name == "es2017.date" { return LIB_DATE_2017; }
    if name == "es2017.typedarrays" { return LIB_TYPED_ARRAYS_2017; }
    if name == "es2017.sharedmemory" || name == "es2020.sharedmemory" { return LIB_SHARED_MEMORY; }
    // ES2024 extends the shared memory interfaces. The global values come
    // from ES2017, and ESNext adds Atomics.pause independently.
    if name == "es2024.sharedmemory" { return LIB_GROWABLE_BUFFER | LIB_BIGINT | LIB_INTL_2020 | LIB_INTL_2018; }
    if name == "es2024.arraybuffer" { return LIB_RESIZABLE_BUFFER; }
    if name == "es2025.float16" { return LIB_FLOAT16; }
    if name == "es2025.iterator" { return LIB_ITERATOR_HELPERS | LIB_ITERABLE; }
    if name == "es2025.promise" { return LIB_PROMISE_TRY; }
    if name == "es2019.array" { return LIB_ARRAY_FLAT; }
    if name == "es2019.object" { return LIB_OBJECT_FROM_ENTRIES; }
    if name == "es2021.promise" { return LIB_AGGREGATE_ERROR; }
    if name == "es2017.string" { return LIB_STRING_PAD; }
    if name == "es2019.string" { return LIB_STRING_TRIM; }
    if name == "es2020.string" { return LIB_STRING_MATCH_ALL; }
    if name == "es2021.string" { return LIB_STRING_REPLACE_ALL; }
    if name == "es2022.string" { return LIB_STRING_AT; }
    if name == "es2024.string" { return LIB_STRING_WELL_FORMED; }
    if name == "es2021.weakref" { return LIB_WEAK_REFS; }
    if name == "es2022.error" { return LIB_AGGREGATE_ERROR | LIB_ERROR_OPTIONS; }
    if name == "es2022.regexp" { return LIB_REGEXP_INDICES; }
    if name == "es2022.array" { return LIB_ARRAY_AT; }
    if name == "es2023.array" { return LIB_ARRAY_COPY; }
    if name == "es2024.promise" { return LIB_PROMISE_RESOLVERS; }
    if name == "es2024.object" { return LIB_OBJECT_GROUP_BY; }
    if name == "es2024.collection" { return LIB_MAP_GROUP_BY; }
    if name == "esnext.collection" || name == "es2026.collection" { return LIB_MAP_UPSERT; }
    if name == "esnext.array" || name == "es2026.array" { return LIB_ARRAY_FROM_ASYNC; }
    if name == "es2026.json" { return LIB_JSON_CONTEXT; }
    if name == "esnext.uint8array" || name == "es2026.uint8array" { return LIB_UINT8_ENCODING; }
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
fn standard_name_libraries(name: const u8[:]) -> i64, i64 {
    if name.len == 0 { return 0, 0; }
    match name[0] {
        'A' => {
            if name == "ActiveXObject" { return LIB_SCRIPT_HOST, LIB_SCRIPT_HOST; }
            if name == "AggregateError" { return LIB_AGGREGATE_ERROR, LIB_AGGREGATE_ERROR; }
            if name == "Atomics" { return LIB_SHARED_MEMORY | LIB_GROWABLE_BUFFER, LIB_SHARED_MEMORY; }
            if name == "AggregateErrorConstructor" { return LIB_AGGREGATE_ERROR, 0; }
            if name == "Array" || name == "ArrayBuffer" { return LIB_ES5, LIB_ES5; }
            if name == "ArrayBufferLike" ||
                name == "ArrayBufferView" ||
                name == "ArrayLike" ||
                name == "Awaited" { return LIB_ES5, 0; }
            if name == "AsyncGenerator" || name == "AsyncGeneratorFunction" || name == "AsyncGeneratorFunctionConstructor" ||
               name == "AsyncIterable" || name == "AsyncIterator" ||
               name == "AsyncIterableIterator" || name == "AsyncIteratorObject" { return LIB_ITERABLE, 0; }
            if name == "ArrayIterator" { return LIB_ITERABLE, 0; }
        },
        'B' => {
            if name == "BigInt" || name == "BigInt64Array" || name == "BigUint64Array" { return LIB_BIGINT, LIB_BIGINT; }
            if name == "BigInt64ArrayConstructor" || name == "BigUint64ArrayConstructor" { return LIB_BIGINT, 0; }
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
            if name == "Enumerator" { return LIB_SCRIPT_HOST, LIB_SCRIPT_HOST; }
            if name == "EnumeratorConstructor" { return LIB_SCRIPT_HOST, 0; }
            if name == "Error" || name == "EvalError" { return LIB_ES5, LIB_ES5; }
            if name == "ErrorOptions" { return LIB_ERROR_OPTIONS, 0; }
            if name == "Exclude" || name == "Extract" { return LIB_ES5, 0; }
        },
        'F' => {
            if name == "Float32Array" || name == "Float64Array" || name == "Function" { return LIB_ES5, LIB_ES5; }
            if name == "Float16Array" { return LIB_FLOAT16, LIB_FLOAT16; }
            if name == "Float16ArrayConstructor" { return LIB_FLOAT16, 0; }
            if name == "FlatArray" { return LIB_ARRAY_FLAT, 0; }
            if name == "FinalizationRegistry" { return LIB_WEAK_REFS, LIB_WEAK_REFS; }
            if name == "FinalizationRegistryConstructor" { return LIB_WEAK_REFS, 0; }
        },
        'G' => {
            if name == "Generator" || name == "GeneratorFunction" || name == "GeneratorFunctionConstructor" {
                return LIB_ITERABLE, 0;
            }
        },
        'I' => {
            if name == "ITextWriter" { return LIB_SCRIPT_HOST, 0; }
            if name == "Infinity" { return 0, LIB_ES5; }
            if name == "Intl" { return 0, LIB_INTL_VALUES; }
            if name == "InstanceType" { return LIB_ES5, 0; }
            if name == "Int16Array" || name == "Int32Array" || name == "Int8Array" { return LIB_ES5, LIB_ES5; }
            if name == "Iterator" { return LIB_ITERABLE, LIB_ITERATOR_HELPERS; }
            if name == "Iterable" || name == "IterableIterator" || name == "IteratorObject" {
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
                return LIB_PROMISE | LIB_ITERABLE | LIB_PROMISE_SETTLED | LIB_AGGREGATE_ERROR | LIB_PROMISE_RESOLVERS | LIB_PROMISE_TRY, 0;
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
            if name == "SafeArray" { return LIB_SCRIPT_HOST, LIB_SCRIPT_HOST; }
            if name == "Set" { return LIB_COLLECTIONS | LIB_ITERABLE, LIB_COLLECTIONS; }
            if name == "SharedArrayBuffer" { return LIB_SHARED_MEMORY | LIB_GROWABLE_BUFFER, LIB_SHARED_MEMORY; }
            if name == "SharedArrayBufferConstructor" { return LIB_SHARED_MEMORY | LIB_GROWABLE_BUFFER, 0; }
            if name == "SetConstructor" { return LIB_COLLECTIONS | LIB_ITERABLE, 0; }
            if name == "SetIterator" || name == "StringIterator" { return LIB_ITERABLE, 0; }
            if name == "String" || name == "SyntaxError" { return LIB_ES5, LIB_ES5; }
            if name == "Symbol" { return LIB_ES5, LIB_SYMBOL; }
            if name == "SymbolConstructor" { return LIB_SYMBOL, 0; }
        },
        'T' => {
            if name == "TextStreamBase" || name == "TextStreamReader" || name == "TextStreamWriter" {
                return LIB_SCRIPT_HOST, 0;
            }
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
        'V' => {
            if name == "VBArray" || name == "VarDate" { return LIB_SCRIPT_HOST, LIB_SCRIPT_HOST; }
            if name == "VBArrayConstructor" { return LIB_SCRIPT_HOST, 0; }
        },
        'W' => {
            if name == "WScript" || name == "WSH" { return 0, LIB_SCRIPT_HOST; }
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

enum DomLibraryType {
    Unknown, Window, Document, DatasetElement, Canvas, Canvas2D, ImageData, StringMap, StringOrUndefined,
    Navigator, WorkerNavigator, StorageManager, Clipboard, Console, Performance,
}

struct DomLibraryProperty {
    kind: DomLibraryType = DomLibraryType.Unknown,
    readonly_property: bool = false,
    indexed: bool = false,
}

fn dom_library_type(name: const u8[:]) -> DomLibraryType {
    if name == "Console" { return DomLibraryType.Console; }
    if name == "Performance" { return DomLibraryType.Performance; }
    if name == "Window" { return DomLibraryType.Window; }
    if name == "Navigator" { return DomLibraryType.Navigator; }
    if name == "WorkerNavigator" { return DomLibraryType.WorkerNavigator; }
    if name == "StorageManager" { return DomLibraryType.StorageManager; }
    if name == "Clipboard" { return DomLibraryType.Clipboard; }
    if name == "Document" || name == "HTMLDocument" || name == "XMLDocument" { return DomLibraryType.Document; }
    if name == "DOMStringMap" { return DomLibraryType.StringMap; }
    if name == "HTMLCanvasElement" { return DomLibraryType.Canvas; }
    if name == "CanvasRenderingContext2D" || name == "OffscreenCanvasRenderingContext2D" { return DomLibraryType.Canvas2D; }
    if name == "ImageData" { return DomLibraryType.ImageData; }
    if name.len > 7 && name[name.len - 7..] == "Element" &&
       (starts_with(name, "HTML") || starts_with(name, "SVG") || starts_with(name, "MathML")) &&
       dom_contains_name(name, true) { return DomLibraryType.DatasetElement; }
    return DomLibraryType.Unknown;
}

// Sorted instance members of HTMLElement and its bases in lib.dom.d.ts
// (identical in TypeScript 7.1.2 and tsc-rs 0.8.0).
let HTML_ELEMENT_MEMBERS: const u8[:] = "ATTRIBUTE_NODE CDATA_SECTION_NODE COMMENT_NODE DOCUMENT_FRAGMENT_NODE DOCUMENT_NODE DOCUMENT_POSITION_CONTAINED_BY DOCUMENT_POSITION_CONTAINS DOCUMENT_POSITION_DISCONNECTED DOCUMENT_POSITION_FOLLOWING DOCUMENT_POSITION_IMPLEMENTATION_SPECIFIC DOCUMENT_POSITION_PRECEDING DOCUMENT_TYPE_NODE ELEMENT_NODE ENTITY_NODE ENTITY_REFERENCE_NODE NOTATION_NODE PROCESSING_INSTRUCTION_NODE TEXT_NODE accessKey accessKeyLabel addEventListener after animate append appendChild ariaActiveDescendantElement ariaAtomic ariaAutoComplete ariaBrailleLabel ariaBrailleRoleDescription ariaBusy ariaChecked ariaColCount ariaColIndex ariaColIndexText ariaColSpan ariaControlsElements ariaCurrent ariaDescribedByElements ariaDescription ariaDetailsElements ariaDisabled ariaErrorMessageElements ariaExpanded ariaFlowToElements ariaHasPopup ariaHidden ariaInvalid ariaKeyShortcuts ariaLabel ariaLabelledByElements ariaLevel ariaLive ariaModal ariaMultiLine ariaMultiSelectable ariaOrientation ariaOwnsElements ariaPlaceholder ariaPosInSet ariaPressed ariaReadOnly ariaRelevant ariaRequired ariaRoleDescription ariaRowCount ariaRowIndex ariaRowIndexText ariaRowSpan ariaSelected ariaSetSize ariaSort ariaValueMax ariaValueMin ariaValueNow ariaValueText assignedSlot attachInternals attachShadow attributeStyleMap attributes autocapitalize autocorrect autofocus baseURI before blur checkVisibility childElementCount childNodes children classList className click clientHeight clientLeft clientTop clientWidth cloneNode closest compareDocumentPosition computedStyleMap contains contentEditable currentCSSZoom customElementRegistry dataset dir dispatchEvent draggable enterKeyHint firstChild firstElementChild focus getAnimations getAttribute getAttributeNS getAttributeNames getAttributeNode getAttributeNodeNS getBoundingClientRect getClientRects getElementsByClassName getElementsByTagName getElementsByTagNameNS getHTML getRootNode hasAttribute hasAttributeNS hasAttributes hasChildNodes hasPointerCapture hidden hidePopover id inert innerHTML innerText inputMode insertAdjacentElement insertAdjacentHTML insertAdjacentText insertBefore isConnected isContentEditable isDefaultNamespace isEqualNode isSameNode lang lastChild lastElementChild localName lookupNamespaceURI lookupPrefix matches moveBefore namespaceURI nextElementSibling nextSibling nodeName nodeType nodeValue nonce normalize offsetHeight offsetLeft offsetParent offsetTop offsetWidth onabort onanimationcancel onanimationend onanimationiteration onanimationstart onauxclick onbeforeinput onbeforematch onbeforetoggle onblur oncancel oncanplay oncanplaythrough onchange onclick onclose oncommand oncontextlost oncontextmenu oncontextrestored oncopy oncuechange oncut ondblclick ondrag ondragend ondragenter ondragleave ondragover ondragstart ondrop ondurationchange onemptied onended onerror onfocus onformdata onfullscreenchange onfullscreenerror ongotpointercapture oninput oninvalid onkeydown onkeypress onkeyup onload onloadeddata onloadedmetadata onloadstart onlostpointercapture onmousedown onmouseenter onmouseleave onmousemove onmouseout onmouseover onmouseup onpaste onpause onplay onplaying onpointercancel onpointerdown onpointerenter onpointerleave onpointermove onpointerout onpointerover onpointerrawupdate onpointerup onprogress onratechange onreset onresize onscroll onscrollend onsecuritypolicyviolation onseeked onseeking onselect onselectionchange onselectstart onslotchange onstalled onsubmit onsuspend ontimeupdate ontoggle ontouchcancel ontouchend ontouchmove ontouchstart ontransitioncancel ontransitionend ontransitionrun ontransitionstart onvolumechange onwaiting onwebkitanimationend onwebkitanimationiteration onwebkitanimationstart onwebkittransitionend onwheel outerHTML outerText ownerDocument parentElement parentNode part popover prefix prepend previousElementSibling previousSibling querySelector querySelectorAll releasePointerCapture remove removeAttribute removeAttributeNS removeAttributeNode removeChild removeEventListener replaceChild replaceChildren replaceWith requestFullscreen requestPointerLock role scroll scrollBy scrollHeight scrollIntoView scrollLeft scrollTo scrollTop scrollWidth setAttribute setAttributeNS setAttributeNode setAttributeNodeNS setHTML setHTMLUnsafe setPointerCapture shadowRoot showPopover slot spellcheck style tabIndex tagName textContent title toggleAttribute togglePopover translate webkitMatchesSelector writingSuggestions";

// Element and its bases in the same two lib.dom.d.ts versions. Separate
// callable methods from data properties and accessors for prototype writes.
let DOM_ELEMENT_METHODS: const u8[:] = "addEventListener after animate append appendChild attachShadow before checkVisibility cloneNode closest compareDocumentPosition computedStyleMap contains dispatchEvent getAnimations getAttribute getAttributeNS getAttributeNames getAttributeNode getAttributeNodeNS getBoundingClientRect getClientRects getElementsByClassName getElementsByTagName getElementsByTagNameNS getHTML getRootNode hasAttribute hasAttributeNS hasAttributes hasChildNodes hasPointerCapture insertAdjacentElement insertAdjacentHTML insertAdjacentText insertBefore isDefaultNamespace isEqualNode isSameNode lookupNamespaceURI lookupPrefix matches moveBefore normalize prepend querySelector querySelectorAll releasePointerCapture remove removeAttribute removeAttributeNS removeAttributeNode removeChild removeEventListener replaceChild replaceChildren replaceWith requestFullscreen requestPointerLock scroll scrollBy scrollIntoView scrollTo setAttribute setAttributeNS setAttributeNode setAttributeNodeNS setHTML setHTMLUnsafe setPointerCapture toggleAttribute webkitMatchesSelector";
let DOM_ELEMENT_FIELDS: const u8[:] = "ATTRIBUTE_NODE CDATA_SECTION_NODE COMMENT_NODE DOCUMENT_FRAGMENT_NODE DOCUMENT_NODE DOCUMENT_POSITION_CONTAINED_BY DOCUMENT_POSITION_CONTAINS DOCUMENT_POSITION_DISCONNECTED DOCUMENT_POSITION_FOLLOWING DOCUMENT_POSITION_IMPLEMENTATION_SPECIFIC DOCUMENT_POSITION_PRECEDING DOCUMENT_TYPE_NODE ELEMENT_NODE ENTITY_NODE ENTITY_REFERENCE_NODE NOTATION_NODE PROCESSING_INSTRUCTION_NODE TEXT_NODE ariaActiveDescendantElement ariaAtomic ariaAutoComplete ariaBrailleLabel ariaBrailleRoleDescription ariaBusy ariaChecked ariaColCount ariaColIndex ariaColIndexText ariaColSpan ariaControlsElements ariaCurrent ariaDescribedByElements ariaDescription ariaDetailsElements ariaDisabled ariaErrorMessageElements ariaExpanded ariaFlowToElements ariaHasPopup ariaHidden ariaInvalid ariaKeyShortcuts ariaLabel ariaLabelledByElements ariaLevel ariaLive ariaModal ariaMultiLine ariaMultiSelectable ariaOrientation ariaOwnsElements ariaPlaceholder ariaPosInSet ariaPressed ariaReadOnly ariaRelevant ariaRequired ariaRoleDescription ariaRowCount ariaRowIndex ariaRowIndexText ariaRowSpan ariaSelected ariaSetSize ariaSort ariaValueMax ariaValueMin ariaValueNow ariaValueText assignedSlot attributes baseURI childElementCount childNodes children classList className clientHeight clientLeft clientTop clientWidth currentCSSZoom customElementRegistry firstChild firstElementChild id innerHTML isConnected lastChild lastElementChild localName namespaceURI nextElementSibling nextSibling nodeName nodeType nodeValue onfullscreenchange onfullscreenerror outerHTML ownerDocument parentElement parentNode part prefix previousElementSibling previousSibling role scrollHeight scrollLeft scrollTop scrollWidth shadowRoot slot tagName textContent";

fn dom_string_property(receiver: const u8[:], name: const u8[:]) -> bool {
    let kind = dom_library_type(receiver);
    if kind == DomLibraryType.Document { return name == "title"; }
    if receiver != "Element" && kind != DomLibraryType.DatasetElement && kind != DomLibraryType.Canvas { return false; }
    // SVGElement redeclares className as any in lib.dom.
    if name == "className" { return !starts_with(receiver, "SVG"); }
    if name == "title" { return starts_with(receiver, "HTML"); }
    if name == "value" { return receiver == "HTMLInputElement"; }
    return name == "id" || name == "tagName" || name == "innerHTML" || name == "outerHTML";
}

fn dom_library_property(receiver: DomLibraryType, name: const u8[:]) -> DomLibraryProperty {
    if receiver == DomLibraryType.Window && name == "console" {
        return DomLibraryProperty { kind: DomLibraryType.Console };
    }
    if receiver == DomLibraryType.Window && name == "performance" {
        return DomLibraryProperty { kind: DomLibraryType.Performance, readonly_property: true };
    }
    if receiver == DomLibraryType.Window && name == "navigator" {
        return DomLibraryProperty { kind: DomLibraryType.Navigator, readonly_property: true };
    }
    if (receiver == DomLibraryType.Navigator || receiver == DomLibraryType.WorkerNavigator) && name == "storage" {
        return DomLibraryProperty { kind: DomLibraryType.StorageManager, readonly_property: true };
    }
    if receiver == DomLibraryType.Navigator && name == "clipboard" {
        return DomLibraryProperty { kind: DomLibraryType.Clipboard, readonly_property: true };
    }
    if receiver == DomLibraryType.Window && name == "document" {
        return DomLibraryProperty { kind: DomLibraryType.Document, readonly_property: true };
    }
    if receiver == DomLibraryType.Document && (name == "documentElement" || name == "body" || name == "head") {
        return DomLibraryProperty { kind: DomLibraryType.DatasetElement, readonly_property: name != "body" };
    }
    if (receiver == DomLibraryType.DatasetElement || receiver == DomLibraryType.Canvas) && name == "dataset" {
        return DomLibraryProperty { kind: DomLibraryType.StringMap, readonly_property: true };
    }
    if receiver == DomLibraryType.StringMap {
        return DomLibraryProperty { kind: DomLibraryType.StringOrUndefined, indexed: true };
    }
    return DomLibraryProperty {};
}

fn dom_required_method(receiver: DomLibraryType, name: const u8[:]) -> bool {
    if receiver == DomLibraryType.Console {
        return contains_sorted_name("assert clear count countReset debug dir dirxml error group groupCollapsed groupEnd info log table time timeEnd timeLog timeStamp trace warn", name);
    }
    if receiver == DomLibraryType.Performance {
        return contains_sorted_name("addEventListener clearMarks clearMeasures clearResourceTimings dispatchEvent getEntries getEntriesByName getEntriesByType mark measure now removeEventListener setResourceTimingBufferSize toJSON", name);
    }
    return false;
}

fn dom_global_primitive(name: const u8[:]) -> u8 {
    if name == "name" { return TYPE_VOID; }
    if name == "origin" || name == "status" { return TYPE_STRING; }
    if name == "closed" || name == "crossOriginIsolated" || name == "isSecureContext" ||
       name == "originAgentCluster" { return TYPE_BOOLEAN; }
    if name == "devicePixelRatio" || name == "innerHeight" || name == "innerWidth" || name == "length" ||
       name == "orientation" || name == "outerHeight" || name == "outerWidth" || name == "pageXOffset" ||
       name == "pageYOffset" || name == "screenLeft" || name == "screenTop" || name == "screenX" ||
       name == "screenY" || name == "scrollX" || name == "scrollY" { return TYPE_NUMBER; }
    return TYPE_UNKNOWN;
}

fn dom_contains_name(name: const u8[:], type_name: bool, worker: bool = false) -> bool {
    if name.len == 0 { return false; }
    let initial = name[0] as i64;
    let bucket = if initial >= 'A' && initial <= 'Z' { initial - 'A' }
                 else if initial >= 'a' && initial <= 'z' { initial - 'a' + 26 }
                 else { -1 };
    if bucket < 0 { return false; }
    if worker {
        return contains_sorted_name(if type_name { WORKER_TYPE_NAMES[bucket] } else { WORKER_VALUE_NAMES[bucket] }, name);
    }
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

fn builtin_namespace(libraries: i64, name: const u8[:]) -> const StandardNamespace&? {
    if (libraries & LIB_REFLECT) != 0 && name == "Reflect" { return REFLECT_NAMESPACE; }
    if (libraries & LIB_DOM) != 0 || ((libraries & LIB_WORKER) != 0 && name == "WebAssembly") {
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

fn standard_type(libraries: i64, name: const u8[:]) -> bool {
    let types, _ = standard_name_libraries(name);
    return (libraries & types) != 0 ||
           ((libraries & LIB_ES5) != 0 && contains_sorted_name(ES5_TYPE_NAMES, name)) ||
           ((libraries & LIB_ES2015_CORE) != 0 && contains_sorted_name(ES2015_CORE_TYPE_NAMES, name)) ||
           ((libraries & LIB_WORKER) != 0 && dom_contains_name(name, true, true)) ||
           ((libraries & LIB_DOM) != 0 && dom_contains_name(name, true));
}

// Return the accepted argument range and the type parameters shown in
// diagnostics. Type aliases display just their name, interfaces include
// their formal parameters even when some have defaults.
fn standard_type_arity(name: const u8[:]) -> i64, i64, const u8[:] {
    if name == "Array" || name == "ReadonlyArray" || name == "Promise" || name == "Set" ||
       contains_sorted_name("ArrayIterator ArrayLike ConcatArray FinalizationRegistry MapIterator PromiseFulfilledResult PromiseLike ProxyHandler ReadonlySet SetIterator ThisType TypedPropertyDescriptor WeakRef WeakSet", name) {
        return 1, 1, "<T>";
    }
    if name == "Map" || name == "ReadonlyMap" || name == "WeakMap" { return 2, 2, "<K, V>"; }
    if contains_sorted_name("AsyncIterable AsyncIterableIterator AsyncIterator AsyncIteratorObject Iterable IterableIterator Iterator IteratorObject", name) {
        return 1, 3, "<T, TReturn, TNext>";
    }
    if name == "Generator" || name == "AsyncGenerator" { return 0, 3, "<T, TReturn, TNext>"; }
    if name == "Enumerator" || name == "SafeArray" || name == "VBArray" { return 0, 1, "<T>"; }
    if contains_sorted_name("ActiveXObject EnumeratorConstructor ITextWriter TextStreamBase TextStreamReader TextStreamWriter VBArrayConstructor VarDate", name) {
        return 0, 0, "";
    }
    if name == "IteratorResult" { return 1, 2, ""; }
    if name == "IteratorYieldResult" { return 1, 1, "<TYield>"; }
    if name == "IteratorReturnResult" { return 1, 1, "<TReturn>"; }
    if name == "ClassDecoratorContext" { return 0, 1, "<Class>"; }
    if name == "ArrayBufferView" || name == "DataView" || typed_array_element(name) != TYPE_UNKNOWN {
        return 0, 1, "<TArrayBuffer>";
    }
    if contains_sorted_name("Exclude Extract FlatArray Omit Pick Record", name) { return 2, 2, ""; }
    if contains_sorted_name("Awaited Capitalize ConstructorParameters InstanceType Lowercase NoInfer NonNullable OmitThisParameter Parameters Partial PromiseSettledResult Readonly Required ReturnType ThisParameterType Uncapitalize Uppercase", name) {
        return 1, 1, "";
    }
    if contains_sorted_name("ArrayBuffer ArrayBufferLike AsyncGeneratorFunction AsyncGeneratorFunctionConstructor Boolean Date Error Function GeneratorFunction GeneratorFunctionConstructor MethodDecorator Number Object PromiseConstructor PromiseConstructorLike PropertyDecorator PropertyDescriptor PropertyKey RegExp RegExpMatchArray String Symbol TemplateStringsArray WeakKey", name) {
        return 0, 0, "";
    }
    return -1, -1, "";
}

fn standard_value(libraries: i64, name: const u8[:]) -> bool {
    let _, values = standard_name_libraries(name);
    return (libraries & values) != 0 ||
           ((libraries & LIB_ES5) != 0 && contains_sorted_name(ES5_VALUE_NAMES, name)) ||
           ((libraries & LIB_WORKER) != 0 && dom_contains_name(name, false, true)) ||
           ((libraries & LIB_IMPORT_SCRIPTS) != 0 && name == "importScripts") ||
           ((libraries & LIB_DOM) != 0 && dom_contains_name(name, false));
}

struct IntlMember {
    name: const u8[:],
    libraries: i64,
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

fn intl_member(libraries: i64, name: const u8[:]) -> const IntlMember&? {
    for &member in INTL_MEMBERS {
        if (libraries & member.libraries) != 0 && member.name == name { return member; }
    }
    return null;
}

fn intl_member_suggestion(libraries: i64, name: const u8[:]) -> const u8[:] {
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
