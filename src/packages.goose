import paths;
import json;
import hash_table;

// The compiler's native host uses the process directory for package ancestry.
// The lookup operates on absolute directories, while file diagnostics retain
// the same relative-path convention as the importing source.
extern fn package_getcwd(buffer: u8&, size: i64) -> u64 = "getcwd";
extern fn package_realpath(path: const u8[:], output: u8[:]) -> i64 = "gs_os_realpath";

enum ResolutionKind { Source, Require, Config, TypeReference, TypeRequire }

fn type_reference_resolution(kind: ResolutionKind) -> bool {
    return kind == ResolutionKind.TypeReference || kind == ResolutionKind.TypeRequire;
}

fn resolution_key(kind: ResolutionKind) -> u8 {
    if kind == ResolutionKind.Config { return 'c'; }
    if kind == ResolutionKind.TypeReference { return 't'; }
    if kind == ResolutionKind.TypeRequire { return 'T'; }
    if kind == ResolutionKind.Require { return 'r'; }
    return 's';
}

struct ResolutionName {
    directory: i64,
    kind: u8,
    specifier: const u8[:],
}

fn hash(key: ResolutionName) -> u64 {
    return hash_combine(hash_combine(hash(key.directory), key.kind), table_hash(key.specifier));
}

enum ResolvedExtension { TypeScript, Tsx, JavaScript, Jsx, Json, Arbitrary }

struct CachedResolution {
    path: Span = Span { start: 0, end: 0 },
    found: bool = false,
    external: bool = false,
    extension: ResolvedExtension = ResolvedExtension.TypeScript,
    ts_extension: bool = false,
    // Name of the package, when its manifest identifies one with a version.
    package: Span = Span { start: 0, end: 0 },
    // Declarations that the 'exports' map of an untyped package hides.
    alternate: Span = Span { start: 0, end: 0 },
}

struct PackageSearch {
    path: Span,
    result: Lookup,
    package_seen: bool,
    extension: ResolvedExtension,
    ts_extension: bool,
    package: i64,
}

// A blocked lookup ends the search without a file, as a null export target does.
enum Lookup { Missing, Blocked, Found }

// These groups select the files that one lookup accepts.
let TYPESCRIPT_FILES = 1;
let JAVASCRIPT_FILES = 2;
let DECLARATION_FILES = 4;
let JSON_FILES = 8;

struct ModuleRequest {
    name: const u8[:],
    directory: const u8[:],
    extensions: i64,
    // Node's ES module loader adds no extensions and reads no directories.
    esm: bool = false,
    require: bool = false,
    config: bool = false,
    exports: bool = true,
    // The file ending comes from configuration instead of the specifier.
    configured_ending: bool = false,
    package_seen: bool = false,
    extension: ResolvedExtension = ResolvedExtension.TypeScript,
    ts_extension: bool = false,
    package: i64 = -1,
}

struct PackageInfo { directory: Span, node: i64 }

struct PathMapping {
    pattern: Span,
    targets: Span,
    directory: Span,
}

struct ModuleRoot {
    path: Span,
    parent: i64,
}

struct PackageScope {
    directory: Span,
    name: Span,
    effect_major: u8,
    info: i64,
    // The "type" field is absent, "commonjs" or "module".
    typed: bool,
    commonjs: bool,
    esm: bool,
}

root struct PackageResolver {
    cwd: u8[>..] = [],
    cwd_checked: bool = false,
    manifests: HashTable<const u8[:], i64>&,
    manifest_text: u8[>..] = [],
    manifest_nodes: json::Node[>..] = [],
    manifest_decoded: u8[>..] = [],
    allow_js: bool = false,
    allow_arbitrary: bool = false,
    has_jsx: bool = false,
    no_implicit_any: bool = false,
    js_depth: i64 = 0,
    preserve_symlinks: bool = false,
    resolve_json_module: bool = false,
    node_resolution: bool = false,
    root_imports: bool = true,
    package_imports: bool = true,
    package_exports: bool = true,
    option_text: u8[>..] = [],
    scratch: u8[>..] = [],
    conditions: Span[>..] = [],
    module_suffixes: Span[>..] = [],
    root_directories: Span[>..] = [],
    // Output paths in an export map lead back to the project's inputs.
    project_directory: Span = Span { start: 0, end: 0 },
    source_root: Span = Span { start: 0, end: 0 },
    output_directories: Span[>..] = [],
    packages: PackageInfo[>..] = [],
    // Records whether a resolved package supplies its own declarations.
    package_types: HashTable<const u8[:], bool>&,
    text: u8[>..] = [],
    mapping_text: u8[>..] = [],
    mappings: PathMapping[>..] = [],
    mapping_targets: Span[>..] = [],
    has_type_roots: bool = false,
    type_root_paths: Span[>..] = [],
    type_root_text: u8[>..] = [],
    directory_keys: u8[>..] = [],
    module_roots: ModuleRoot[>..] = [],
    package_scopes: PackageScope[>..] = [],
    package_search_text: u8[>..] = [],
    package_searches: HashTable<ResolutionName, PackageSearch>&,
    module_ancestry: HashTable<const u8[:], i64>&,
    scope_ancestry: HashTable<const u8[:], i64>&,
    package_directories: HashTable<const u8[:], bool>&,
    import_directories: HashTable<const u8[:], i64>&,
    last_import_directory: Span = Span { start: -1, end: -1 },
    cache: HashTable<ResolutionName, CachedResolution>&,
}

fn read_working_directory(resolver: PackageResolver&) {
    if resolver.cwd_checked { return; }
    resolver.cwd_checked = true;
    append_working_directory(resolver.cwd);
}

fn canonicalize_package_path(resolver: PackageResolver&, output: u8[>..]&, start: i64) {
    if resolver.preserve_symlinks { return; }
    var canonical: u8[4096] = [0; 4096];
    let length = package_realpath(output[start..], canonical[..]);
    if length <= 0 || length >= canonical.len || output[start..] == canonical[..length] { return; }
    output.resize(start, 0);
    output.append(canonical[..length]);
}

fn package_info(resolver: PackageResolver&, directory: const u8[:]) -> i64 {
    let cached = get(resolver.manifests, directory);
    if cached != null { return cached; }
    var path: u8[>..] = [];
    append_relative_path(directory, "package.json", path);
    let start = resolver.manifest_text.len;
    let key = resolver.directory_keys.len;
    resolver.directory_keys.append(directory);
    let key_end = resolver.directory_keys.len;
    var index = -1;
    if read_file(path, resolver.manifest_text) {
        let node = resolver.manifest_nodes.len;
        let root, _ = json::parse(resolver.manifest_text[start..], resolver.manifest_nodes, resolver.manifest_decoded);
        index = resolver.packages.len;
        resolver.packages.push(PackageInfo {
            directory: Span { start: key, end: key_end }, node: if root == null { -1 } else { node },
        });
    }
    insert(resolver.manifests, resolver.directory_keys[key..key_end], index);
    return index;
}

fn package_field(resolver: PackageResolver&, info: i64, name: const u8[:]) -> json::Node? {
    if info < 0 || resolver.packages[info].node < 0 { return null; }
    return json::member(resolver.manifest_nodes[resolver.packages[info].node], name);
}

fn package_directory(resolver: PackageResolver&, info: i64) -> const u8[:] {
    let span = resolver.packages[info].directory;
    return resolver.directory_keys[span.start..span.end];
}

fn read_package_scope(resolver: PackageResolver&, directory: const u8[:]) -> i64 {
    let info = package_info(resolver, directory);
    if info < 0 { return -1; }
    let format, _ = json::as_string(package_field(resolver, info, "type"));
    let name, has_name = json::as_string(package_field(resolver, info, "name"));
    let name_start = resolver.directory_keys.len;
    if has_name { resolver.directory_keys.append(name); }
    var effect_major: u8 = 0;
    if name == "effect" {
        let version, _ = json::as_string(package_field(resolver, info, "version"));
        effect_major = if version.len > 0 { version[0] } else { '?' };
    }
    let scope = resolver.package_scopes.len;
    resolver.package_scopes.push(PackageScope {
        directory: resolver.packages[info].directory,
        name: Span { start: name_start, end: resolver.directory_keys.len },
        effect_major: effect_major, info: info,
        typed: format.len > 0, commonjs: format == "commonjs", esm: format == "module",
    });
    return scope;
}

recursive fn nearest_package_scope(resolver: PackageResolver&, directory: const u8[:]) -> i64 {
    if directory.len == 0 { return -1; }
    let cached = get(resolver.scope_ancestry, directory);
    if cached != null { return cached; }
    var scope = read_package_scope(resolver, directory);
    if scope < 0 && directory != "/" {
        let end = directory_end(directory);
        scope = nearest_package_scope(resolver, directory[..if end > 1 { end - 1 } else { end }]);
    }
    let start = resolver.directory_keys.len;
    resolver.directory_keys.append(directory);
    insert(resolver.scope_ancestry, resolver.directory_keys[start..], scope);
    return scope;
}

fn file_package_scope(resolver: PackageResolver&, path: const u8[:]) -> i64 {
    read_working_directory(resolver);
    var directory: u8[>..] = [];
    append_relative_path(resolver.cwd, path[..directory_end(path)], directory);
    return nearest_package_scope(resolver, directory);
}

fn node_esm_source(resolver: PackageResolver&, path: const u8[:]) -> bool {
    if has_suffix(path, ".mts") || has_suffix(path, ".mjs") { return true; }
    if has_suffix(path, ".cts") || has_suffix(path, ".cjs") { return false; }
    let scope = file_package_scope(resolver, path);
    return scope >= 0 && resolver.package_scopes[scope].esm;
}

fn append_working_directory(output: u8[>..]&) {
    var buffer: u8[4096] = [0; 4096];
    if package_getcwd(buffer[0], buffer.len) == 0 { return; }
    var end = 0;
    while end < buffer.len && buffer[end] != 0 { end += 1; }
    output.append(buffer[..end]);
}

fn absolute_path(path: const u8[:]) -> bool {
    return path.len > 0 && path[0] == '/';
}

fn path_specifier(path: const u8[:]) -> bool {
    return absolute_path(path) || path == "." || path == ".." ||
           (path.len >= 2 && path[..2] == "./") || (path.len >= 3 && path[..3] == "../");
}

fn relative_path(path: const u8[:]) -> bool {
    return path_specifier(path) && !absolute_path(path);
}

fn parent_relative_path(path: const u8[:]) -> bool {
    return path == ".." || (path.len >= 3 && path[..3] == "../");
}

fn append_from_directory(base: const u8[:], path: const u8[:], output: u8[>..]&) {
    var matched = 0;
    while matched < min(base.len, path.len) && base[matched] == path[matched] { matched += 1; }
    if matched == base.len && (matched == path.len || path[matched] == '/') {
        if matched < path.len { output.append(path[matched + 1..]); }
        return;
    }
    let shared = directory_end(base[..matched]);
    var cursor = shared;
    while cursor < base.len {
        output.append("../");
        while cursor < base.len && base[cursor] != '/' { cursor += 1; }
        cursor += 1;
    }
    output.append(path[shared..]);
}

fn probe_suffix(path: const u8[:], suffix: const u8[:], output: u8[>..]&) -> bool {
    var candidate: u8[..] = [..path.len + suffix.len];
    candidate.append(path);
    candidate.append(suffix);
    if !file_exists(candidate) { return false; }
    output.append(candidate);
    return true;
}

let TS_REFERENCE_EXTENSIONS: const u8[:][7] = [".ts", ".tsx", ".d.ts", ".cts", ".d.cts", ".mts", ".d.mts"];
let JS_REFERENCE_EXTENSIONS: const u8[:][11] =
    [".ts", ".tsx", ".d.ts", ".js", ".jsx", ".cts", ".d.cts", ".cjs", ".mts", ".d.mts", ".mjs"];

fn reference_extensions(allow_js: bool) -> const u8[:][:] {
    if allow_js { return JS_REFERENCE_EXTENSIONS[..]; }
    return TS_REFERENCE_EXTENSIONS[..];
}

fn resolve_reference_path(resolver: PackageResolver&, importer: const u8[:], name: const u8[:],
                          output: u8[>..]&) -> i64 {
    var path: u8[>..] = [];
    append_relative_path(importer[..directory_end(importer)], name, path);
    var probe: u8[>..] = [];
    if parent_relative_path(path) {
        read_working_directory(resolver);
        append_relative_path(resolver.cwd, path, probe);
    } else { probe.append(path); }
    let leaf = path[directory_end(path)..];
    var has_extension = false;
    for byte in leaf { if byte == '.' { has_extension = true; } }
    if has_extension {
        if javascript_source(path) && !resolver.allow_js { return 6504; }
        if !typescript_source(path) && !javascript_source(path) { return 6054; }
        if !file_exists(probe) { return 6053; }
        output.append(path);
    } else {
        var found: u8[>..] = [];
        for suffix in reference_extensions(resolver.allow_js) {
            if !probe_suffix(probe, suffix, found) { continue; }
            output.append(path);
            output.append(suffix);
            break;
        }
        if found.len == 0 { return 6231; }
    }
    return if output == importer { 1006 } else { 0 };
}

fn append_modules_directory(ancestor: const u8[:], modules: u8[>..]&) {
    modules.append(ancestor);
    if ancestor.len > 0 && ancestor[ancestor.len - 1] != '/' { modules.push('/'); }
    modules.append("node_modules");
}

fn package_directory_exists(resolver: PackageResolver&, path: const u8[:]) -> bool {
    let cached = get(resolver.package_directories, path);
    if cached != null { return cached; }
    let exists = is_dir(path);
    let start = resolver.directory_keys.len;
    resolver.directory_keys.append(path);
    insert(resolver.package_directories, resolver.directory_keys[start..], exists);
    return exists;
}

// Lookups recurse through manifests, so their candidate paths live in one arena.
fn scratch_path(resolver: PackageResolver&, base: const u8[:], path: const u8[:]) -> const u8[:] {
    let start = resolver.scratch.len;
    append_relative_path(base, path, resolver.scratch);
    return resolver.scratch[start..];
}

fn scratch_text(resolver: PackageResolver&, first: const u8[:], second: const u8[:]) -> const u8[:] {
    let start = resolver.scratch.len;
    resolver.scratch.append(first);
    resolver.scratch.append(second);
    return resolver.scratch[start..];
}

fn mangle_scoped_package(name: const u8[:], output: u8[>..]&) {
    var separator = -1;
    if name.len > 0 && name[0] == '@' {
        for index in name.len {
            if name[index] == '/' { separator = index; break; }
        }
    }
    if separator < 0 { output.append(name); return; }
    output.append(name[1..separator]);
    output.append("__");
    output.append(name[separator + 1..]);
}

fn scratch_types_name(resolver: PackageResolver&, name: const u8[:]) -> const u8[:] {
    let start = resolver.scratch.len;
    mangle_scoped_package(name, resolver.scratch);
    return resolver.scratch[start..];
}

fn package_name_end(specifier: const u8[:]) -> i64 {
    var end = 0;
    while end < specifier.len && specifier[end] != '/' { end += 1; }
    if specifier.len > 0 && specifier[0] == '@' && end < specifier.len {
        end += 1;
        while end < specifier.len && specifier[end] != '/' { end += 1; }
    }
    return end;
}

let SOURCE_ENDINGS: const u8[:][12] = [".d.ts", ".d.mts", ".d.cts", ".mjs", ".mts", ".cjs", ".cts",
                                      ".ts", ".js", ".tsx", ".jsx", ".json"];

fn file_ending(path: const u8[:]) -> const u8[:] {
    let leaf = path[directory_end(path)..];
    for ending in SOURCE_ENDINGS {
        if has_suffix(leaf, ending) { return leaf[leaf.len - ending.len..]; }
    }
    var at = leaf.len;
    while at > 0 {
        at -= 1;
        if leaf[at] == '.' { return leaf[at..]; }
    }
    return "";
}

fn typescript_ending(ending: const u8[:]) -> bool {
    return ending == ".ts" || ending == ".tsx" || ending == ".mts" || ending == ".cts" ||
           ending == ".d.ts" || ending == ".d.mts" || ending == ".d.cts";
}

fn contains_segment(path: const u8[:], name: const u8[:]) -> bool {
    var start = 0;
    while start <= path.len {
        var end = start;
        while end < path.len && path[end] != '/' { end += 1; }
        if path[start..end] == name { return true; }
        start = end + 1;
    }
    return false;
}

fn within_modules(path: const u8[:]) -> bool {
    let end = directory_end(path);
    return end > 1 && contains_segment(path[1..end - 1], "node_modules");
}

fn within_package(root: const u8[:], path: const u8[:]) -> bool {
    return path.len > root.len && path[..root.len] == root && path[root.len] == '/';
}

fn json_true(node: json::Node?) -> bool {
    if node == null { return false; }
    return match node.val { Null => false, Str text => text.s.len > 0, Bool flag => flag.v, _ => true };
}

struct SemanticVersion { parts: i64[3], valid: bool }

let COMPILER_VERSION: i64[3] = [7, 1, 2];

fn compiler_version_order(parts: i64[3]) -> i64 {
    for index in 3 {
        if COMPILER_VERSION[index] != parts[index] { return if COMPILER_VERSION[index] < parts[index] { -1 } else { 1 }; }
    }
    return 0;
}

// An omitted or wildcard component is -1.
fn read_partial_version(text: const u8[:]) -> SemanticVersion {
    var version = SemanticVersion { parts: [-1, -1, -1], valid: text.len > 0 };
    var at = 0;
    for index in 3 {
        if at >= text.len { break; }
        if text[at] == '*' || text[at] == 'x' || text[at] == 'X' { at += 1; }
        else {
            let start = at;
            var value = 0;
            while at < text.len && text[at] >= '0' && text[at] <= '9' { value = value * 10 + text[at] - '0'; at += 1; }
            if at == start { version.valid = false; return version; }
            version.parts[index] = value;
        }
        if at < text.len && text[at] == '.' && index < 2 { at += 1; } else { break; }
    }
    if at < text.len && text[at] != '-' && text[at] != '+' { version.valid = false; }
    return version;
}

fn next_version(parts: i64[3], level: i64) -> i64[3] {
    var next: i64[3] = [max(parts[0], 0), 0, 0];
    if level > 0 { next[1] = max(parts[1], 0); }
    if level > 1 { next[2] = max(parts[2], 0); }
    next[level] += 1;
    return next;
}

fn compiler_version_matches(operator: const u8[:], text: const u8[:]) -> bool, bool {
    let version = read_partial_version(text);
    if !version.valid { return false, false; }
    let parts = version.parts;
    if parts[0] < 0 { return operator != "<" && operator != ">", true; }
    let level = if parts[1] < 0 { 0 } else if parts[2] < 0 { 1 } else { 2 };
    let lower = compiler_version_order([parts[0], max(parts[1], 0), max(parts[2], 0)]);
    let following = compiler_version_order(next_version(parts, level));
    if operator == "<" { return lower < 0, true; }
    if operator == ">=" { return lower >= 0, true; }
    if operator == "<=" { return following < 0, true; }
    if operator == ">" { return following >= 0, true; }
    if operator == "~" { return lower >= 0 && compiler_version_order(next_version(parts, min(level, 1))) < 0, true; }
    if operator == "^" {
        let limit = if parts[0] > 0 || level == 0 { 0 } else if parts[1] > 0 || level == 1 { 1 } else { 2 };
        return lower >= 0 && compiler_version_order(next_version(parts, limit)) < 0, true;
    }
    return lower >= 0 && following < 0, true;
}

// Test the running compiler against a semantic version range from a manifest.
fn compiler_version_in_range(range: const u8[:]) -> bool {
    var matched = false;
    var start = 0;
    while start <= range.len {
        var end = start;
        while end < range.len && range[end] != '|' { end += 1; }
        let alternative = trim(range[start..end]);
        var accepted = true;
        var hyphen = -1;
        for index in 1..alternative.len - 1 {
            if alternative[index] == '-' && alternative[index - 1] == ' ' && alternative[index + 1] == ' ' { hyphen = index; }
        }
        if hyphen > 0 {
            let low, low_valid = compiler_version_matches(">=", trim(alternative[..hyphen]));
            let high, high_valid = compiler_version_matches("<=", trim(alternative[hyphen + 1..]));
            if !low_valid || !high_valid { return false; }
            accepted = low && high;
        } else {
            var at = 0;
            while at < alternative.len {
                while at < alternative.len && alternative[at] == ' ' { at += 1; }
                let operator_start = at;
                while at < alternative.len && (alternative[at] == '<' || alternative[at] == '>' || alternative[at] == '=' ||
                      alternative[at] == '~' || alternative[at] == '^') { at += 1; }
                let operator = alternative[operator_start..at];
                while at < alternative.len && alternative[at] == ' ' { at += 1; }
                let version_start = at;
                while at < alternative.len && alternative[at] != ' ' { at += 1; }
                let matches, valid = compiler_version_matches(operator, alternative[version_start..at]);
                if !valid { return false; }
                accepted = accepted && matches;
            }
        }
        matched = matched || accepted;
        start = end + 1;
        if start < range.len && range[start] == '|' { start += 1; }
    }
    return matched;
}

fn version_paths(resolver: PackageResolver&, info: i64) -> json::Node? {
    let versions = package_field(resolver, info, "typesVersions");
    if versions == null { return null; }
    match versions.val { Obj => {}, _ => { return null; }, }
    var entry = versions.first;
    while entry {
        if compiler_version_in_range(entry.key) {
            match entry.val { Obj => { return entry; }, _ => { return null; }, }
        }
        entry .= entry.next;
    }
    return null;
}

fn resolution_condition(resolver: PackageResolver&, request: const ModuleRequest&, name: const u8[:]) -> bool {
    if name == "default" || name == "types" || name == (if request.require { "require" } else { "import" }) ||
       (name == "node" && (resolver.node_resolution || request.config)) { return true; }
    for span in resolver.conditions {
        if resolver.option_text[span.start..span.end] == name { return true; }
    }
    return name.len > 6 && name[..6] == "types@" && compiler_version_in_range(name[6..]);
}

fn try_file(resolver: PackageResolver&, base: const u8[:], ending: const u8[:], output: u8[>..]&) -> bool {
    if resolver.module_suffixes.len == 0 { return probe_suffix(base, ending, output); }
    for span in resolver.module_suffixes {
        if probe_suffix(base, str(resolver.option_text[span.start..span.end], ending), output) { return true; }
    }
    return false;
}

fn try_ending(resolver: PackageResolver&, request: ModuleRequest&, base: const u8[:], ending: const u8[:],
              extension: ResolvedExtension, explicit: bool, output: u8[>..]&) -> bool {
    if !try_file(resolver, base, ending, output) { return false; }
    request.extension = extension;
    request.ts_extension = explicit && !request.configured_ending;
    return true;
}

// Map the ending in a specifier to the files that can supply its types.
fn try_endings(resolver: PackageResolver&, request: ModuleRequest&, base: const u8[:], extensions: i64,
               written: const u8[:], output: u8[>..]&) -> bool {
    let typescript = (extensions & TYPESCRIPT_FILES) != 0;
    let declarations = (extensions & DECLARATION_FILES) != 0;
    let javascript = (extensions & JAVASCRIPT_FILES) != 0;
    let explicit = typescript_ending(written);
    let plain = ResolvedExtension.TypeScript;
    let script = ResolvedExtension.JavaScript;
    if written == ".mjs" || written == ".mts" || written == ".d.mts" {
        return (typescript && try_ending(resolver, request, base, ".mts", plain, explicit, output)) ||
               (declarations && try_ending(resolver, request, base, ".d.mts", plain, explicit, output)) ||
               (javascript && try_ending(resolver, request, base, ".mjs", script, false, output));
    }
    if written == ".cjs" || written == ".cts" || written == ".d.cts" {
        return (typescript && try_ending(resolver, request, base, ".cts", plain, explicit, output)) ||
               (declarations && try_ending(resolver, request, base, ".d.cts", plain, explicit, output)) ||
               (javascript && try_ending(resolver, request, base, ".cjs", script, false, output));
    }
    if written == ".json" {
        return (declarations && try_ending(resolver, request, base, ".d.json.ts", ResolvedExtension.Arbitrary, false, output)) ||
               ((extensions & JSON_FILES) != 0 &&
                try_ending(resolver, request, base, ".json", ResolvedExtension.Json, false, output));
    }
    if written == ".tsx" || written == ".jsx" {
        return (typescript && (try_ending(resolver, request, base, ".tsx", ResolvedExtension.Tsx, explicit, output) ||
                               try_ending(resolver, request, base, ".ts", plain, explicit, output))) ||
               (declarations && try_ending(resolver, request, base, ".d.ts", plain, explicit, output)) ||
               (javascript && (try_ending(resolver, request, base, ".jsx", ResolvedExtension.Jsx, false, output) ||
                               try_ending(resolver, request, base, ".js", script, false, output)));
    }
    if written.len == 0 || written == ".ts" || written == ".d.ts" || written == ".js" {
        return (typescript && (try_ending(resolver, request, base, ".ts", plain, explicit, output) ||
                               try_ending(resolver, request, base, ".tsx", ResolvedExtension.Tsx, explicit, output))) ||
               (declarations && try_ending(resolver, request, base, ".d.ts", plain, explicit, output)) ||
               (javascript && (try_ending(resolver, request, base, ".js", script, false, output) ||
                               try_ending(resolver, request, base, ".jsx", ResolvedExtension.Jsx, false, output))) ||
               (request.config && try_ending(resolver, request, base, ".json", ResolvedExtension.Json, false, output));
    }
    return declarations &&
           try_ending(resolver, request, base, str(".d", written, ".ts"), ResolvedExtension.Arbitrary, false, output);
}

fn load_written_file(resolver: PackageResolver&, request: ModuleRequest&, candidate: const u8[:], extensions: i64,
                     output: u8[>..]&) -> bool {
    let ending = file_ending(candidate);
    return ending.len > 0 && try_endings(resolver, request, candidate[..candidate.len - ending.len], extensions, ending, output);
}

fn load_file(resolver: PackageResolver&, request: ModuleRequest&, candidate: const u8[:], extensions: i64,
             output: u8[>..]&) -> bool {
    return load_written_file(resolver, request, candidate, extensions, output) ||
           (!request.esm && try_endings(resolver, request, candidate, extensions, "", output));
}

// Paths in a manifest can name TypeScript files directly.
fn load_manifest_path(resolver: PackageResolver&, request: ModuleRequest&, candidate: const u8[:], target: const u8[:],
                      extensions: i64, output: u8[>..]&) -> bool {
    let ending = file_ending(candidate);
    let base = candidate[..candidate.len - ending.len];
    if (typescript_ending(ending) && (extensions & (if ending[..2] == ".d" { DECLARATION_FILES } else { TYPESCRIPT_FILES })) != 0) {
        if !try_file(resolver, base, ending, output) { return false; }
        request.extension = if ending == ".tsx" { ResolvedExtension.Tsx } else { ResolvedExtension.TypeScript };
        request.ts_extension = has_suffix(target, "*");
        return true;
    }
    if request.config && ending == ".json" && try_file(resolver, base, ending, output) {
        request.extension = ResolvedExtension.Json;
        return true;
    }
    return load_written_file(resolver, request, candidate, extensions, output);
}

fn manifest_file(resolver: PackageResolver&, request: const ModuleRequest&, info: i64, extensions: i64) -> const u8[:] {
    let fields: const u8[:][3] = ["typings", "types", "main"];
    let first = if (extensions & DECLARATION_FILES) != 0 { 0 } else { 2 };
    if !request.config && extensions == JSON_FILES { return ""; }
    for field in fields[first..] {
        let entry, _ = json::as_string(package_field(resolver, info, if request.config { "tsconfig" } else { field }));
        if entry.len > 0 {
            return scratch_path(resolver, package_directory(resolver, info), entry);
        }
        if request.config { return ""; }
    }
    return "";
}

struct PatternMatch { star: i64 = -1, suffix: i64 = 0, exact: bool = false }

// Exact names win. Otherwise the pattern with the longest prefix wins.
fn better_pattern(pattern: const u8[:], name: const u8[:], best: PatternMatch&) -> bool {
    if best.exact { return false; }
    let star = export_wildcard(pattern);
    if star < 0 {
        if pattern != name { return false; }
        best = PatternMatch { exact: true };
        return true;
    }
    let tail = pattern.len - star - 1;
    if star <= best.star || name.len < star + tail || name[..star] != pattern[..star] ||
       name[name.len - tail..] != pattern[star + 1..] { return false; }
    best = PatternMatch { star: star, suffix: tail };
    return true;
}

fn scratch_pattern(resolver: PackageResolver&, target: const u8[:], replacement: const u8[:], every: bool) -> const u8[:] {
    let start = resolver.scratch.len;
    var replaced = false;
    for byte in target {
        if byte == '*' && (every || !replaced) { resolver.scratch.append(replacement); replaced = true; }
        else { resolver.scratch.push(byte); }
    }
    return resolver.scratch[start..];
}

enum VersionLoader { File, Package }

recursive fn load_version_path(resolver: PackageResolver&, request: ModuleRequest&, paths: json::Node&, name: const u8[:],
                               directory: const u8[:], loader: VersionLoader, info: i64, target: const u8[:],
                               extensions: i64, output: u8[>..]&) -> Lookup {
    var best = PatternMatch {};
    var selected: json::Node? = null;
    var entry = paths.first;
    while entry {
        if better_pattern(entry.key, name, best) { selected .= entry; }
        entry .= entry.next;
    }
    if selected == null { return Lookup.Missing; }
    let replacement = if best.exact { "" } else { name[best.star..name.len - best.suffix] };
    var child = selected.first;
    while child {
        let text, valid = json::as_string(child);
        child .= child.next;
        if !valid { continue; }
        let path = scratch_pattern(resolver, text, replacement, false);
        let candidate = scratch_path(resolver, directory, path);
        let ending = file_ending(text);
        var written = false;
        for known in SOURCE_ENDINGS { written = written || ending == known; }
        if written && file_exists(candidate) {
            output.append(candidate);
            request.extension = source_extension(candidate);
            request.ts_extension = false;
            return Lookup.Found;
        }
        let saved = request.configured_ending;
        request.configured_ending = saved || written;
        let result = if loader == VersionLoader.File {
            load_manifest_entry(resolver, request, candidate, target, info, extensions, output)
        } else { load_package_entry(resolver, request, candidate, info, true, extensions, output) };
        request.configured_ending = saved;
        if result != Lookup.Missing { return result; }
    }
    return Lookup.Missing;
}

fn source_extension(path: const u8[:]) -> ResolvedExtension {
    if has_suffix(path, ".tsx") { return ResolvedExtension.Tsx; }
    if has_suffix(path, ".jsx") { return ResolvedExtension.Jsx; }
    if has_suffix(path, ".json") { return ResolvedExtension.Json; }
    return if javascript_source(path) { ResolvedExtension.JavaScript } else { ResolvedExtension.TypeScript };
}

recursive fn load_manifest_entry(resolver: PackageResolver&, request: ModuleRequest&, candidate: const u8[:], target: const u8[:],
                                 info: i64, extensions: i64, output: u8[>..]&) -> Lookup {
    if load_manifest_path(resolver, request, candidate, target, extensions, output) { return Lookup.Found; }
    // A declaration search can still find TypeScript source through "types".
    let expanded = if extensions == DECLARATION_FILES { TYPESCRIPT_FILES | DECLARATION_FILES } else { extensions };
    let saved_mode = request.esm;
    let saved_ending = request.configured_ending;
    request.configured_ending = true;
    let format, _ = json::as_string(package_field(resolver, info, "type"));
    if info >= 0 && format != "module" { request.esm = false; }
    let result = load_relative(resolver, request, candidate, false, false, expanded, output);
    request.esm = saved_mode;
    request.configured_ending = saved_ending;
    return result;
}

recursive fn load_directory(resolver: PackageResolver&, request: ModuleRequest&, candidate: const u8[:], info: i64,
                            extensions: i64, output: u8[>..]&) -> Lookup {
    let entry = if info >= 0 && package_directory(resolver, info) == candidate {
        manifest_file(resolver, request, info, extensions)
    } else { "" };
    let index = scratch_path(resolver, candidate, if request.config { "tsconfig" } else { "index" });
    let versions = version_paths(resolver, info);
    if versions != null && (entry.len == 0 || within_package(candidate, entry)) {
        let name = (if entry.len > 0 { entry } else { index })[candidate.len + 1..];
        let result = load_version_path(resolver, request, versions, name, candidate, VersionLoader.File, info, entry,
                                       extensions, output);
        if result != Lookup.Missing { return result; }
    }
    if entry.len > 0 {
        let result = load_manifest_entry(resolver, request, entry, entry, info, extensions, output);
        if result != Lookup.Missing { return result; }
    }
    return if !request.esm && load_file(resolver, request, index, extensions, output) { Lookup.Found } else { Lookup.Missing };
}

recursive fn load_relative(resolver: PackageResolver&, request: ModuleRequest&, candidate: const u8[:], directory_only: bool,
                           read_manifest: bool, extensions: i64, output: u8[>..]&) -> Lookup {
    if !directory_only && load_file(resolver, request, candidate, extensions, output) { return Lookup.Found; }
    if request.esm || !package_directory_exists(resolver, candidate) { return Lookup.Missing; }
    let info = if read_manifest { package_info(resolver, candidate) } else { -1 };
    return load_directory(resolver, request, candidate, info, extensions, output);
}

fn load_package_entry(resolver: PackageResolver&, request: ModuleRequest&, candidate: const u8[:], info: i64,
                      subpath: bool, extensions: i64, output: u8[>..]&) -> Lookup {
    if (subpath || !request.esm) && load_file(resolver, request, candidate, extensions, output) { return Lookup.Found; }
    let result = load_directory(resolver, request, candidate, info, extensions, output);
    if result != Lookup.Missing { return result; }
    if !subpath && info >= 0 && request.esm && !json_true(package_field(resolver, info, "exports")) {
        // A package without "main" or "exports" still has a default index.js entry in ES modules.
        let index = scratch_path(resolver, candidate, "index.js");
        if load_file(resolver, request, index, extensions, output) { return Lookup.Found; }
    }
    return Lookup.Missing;
}

let INPUT_ENDINGS: const u8[:][9] = [".ts", ".tsx", ".js", ".jsx", ".mts", ".mjs", ".cts", ".cjs", ".json"];

fn ending_format(ending: const u8[:]) -> u8 {
    if ending == ".mts" || ending == ".mjs" || ending == ".d.mts" { return 'm'; }
    if ending == ".cts" || ending == ".cjs" || ending == ".d.cts" { return 'c'; }
    return if ending == ".json" { 'j' } else { 's' };
}

// Replace a path in the output directories with the project file that produces it.
fn load_project_input(resolver: PackageResolver&, request: ModuleRequest&, target: const u8[:], package: const u8[:],
                      output: u8[>..]&) -> bool {
    let project = resolver.option_text[resolver.project_directory.start..resolver.project_directory.end];
    if request.config || resolver.output_directories.len == 0 || within_modules(target) ||
       (project != package && !within_package(package, project)) { return false; }
    let endings: const u8[:][7] = [".mjs", ".cjs", ".js", ".json", ".d.mts", ".d.cts", ".d.ts"];
    for span in resolver.output_directories {
        let directory = resolver.option_text[span.start..span.end];
        if !within_package(directory, target) { continue; }
        let base = scratch_path(resolver, resolver.option_text[resolver.source_root.start..resolver.source_root.end],
                             target[directory.len + 1..]);
        for ending in endings {
            if !has_suffix(base, ending) { continue; }
            let stem = base[..base.len - ending.len];
            for input in INPUT_ENDINGS {
                if ending_format(input) != ending_format(ending) { continue; }
                let group = if input == ".json" { JSON_FILES }
                            else if typescript_ending(input) { TYPESCRIPT_FILES } else { JAVASCRIPT_FILES };
                if (request.extensions & group) == 0 { continue; }
                let path = str(stem, input);
                if file_exists(path) && load_manifest_path(resolver, request, path, "", request.extensions, output) { return true; }
            }
        }
    }
    return false;
}

recursive fn load_export_target(resolver: PackageResolver&, request: ModuleRequest&, info: i64, target: json::Node&,
                                subpath: const u8[:], pattern: bool, imports: bool, extensions: i64,
                                output: u8[>..]&) -> Lookup {
    match target.val {
        Null => { return Lookup.Blocked; },
        Obj => {
            var child = target.first;
            while child {
                if resolution_condition(resolver, request, child.key) {
                    let result = load_export_target(resolver, request, info, child, subpath, pattern, imports, extensions, output);
                    if result != Lookup.Missing { return result; }
                }
                child .= child.next;
            }
        },
        Arr => {
            var child = target.first;
            while child {
                let result = load_export_target(resolver, request, info, child, subpath, pattern, imports, extensions, output);
                if result != Lookup.Missing { return result; }
                child .= child.next;
            }
        },
        Str value => {
            let text = value.s;
            if !pattern && subpath.len > 0 && !has_suffix(text, "/") { return Lookup.Missing; }
            let written = if pattern { scratch_pattern(resolver, text, subpath, true) }
                          else { scratch_text(resolver, text, subpath) };
            if text.len < 2 || text[..2] != "./" {
                if !imports || path_specifier(text) { return Lookup.Missing; }
                var inner = request;
                inner.name = written;
                inner.directory = package_directory(resolver, info);
                let result = load_module(resolver, inner, output);
                if result != Lookup.Found { return Lookup.Missing; }
                request.extension = inner.extension;
                request.ts_extension = inner.ts_extension;
                request.package = inner.package;
                return result;
            }
            if contains_segment(text[2..], "..") || contains_segment(text[2..], ".") || contains_segment(text[2..], "node_modules") ||
               contains_segment(subpath, "..") || contains_segment(subpath, ".") || contains_segment(subpath, "node_modules") {
                return Lookup.Missing;
            }
            let path = scratch_path(resolver, package_directory(resolver, info), written);
            if load_project_input(resolver, request, path, package_directory(resolver, info), output) ||
               load_manifest_path(resolver, request, path, text, extensions, output) {
                request.package = info;
                return Lookup.Found;
            }
        },
        _ => {},
    }
    return Lookup.Missing;
}

fn export_wildcard(path: const u8[:]) -> i64 {
    for index in path.len {
        if path[index] == '*' { return index; }
    }
    return -1;
}

recursive fn load_export_map(resolver: PackageResolver&, request: ModuleRequest&, info: i64, map: json::Node&,
                             name: const u8[:], imports: bool, extensions: i64, output: u8[>..]&) -> Lookup {
    if !has_suffix(name, "/") && export_wildcard(name) < 0 {
        let exact = json::member(map, name);
        if exact != null {
            return load_export_target(resolver, request, info, exact, "", false, imports, extensions, output);
        }
    }
    var best: json::Node? = null;
    var prefix = 0;
    var suffix = 0;
    var pattern = false;
    var child = map.first;
    while child {
        let key = child.key;
        let star = export_wildcard(key);
        let single = star >= 0 && export_wildcard(key[star + 1..]) < 0;
        if single || has_suffix(key, "/") {
            let head = if star >= 0 { star } else { key.len };
            let tail = if star >= 0 { key.len - star - 1 } else { 0 };
            let base = if star >= 0 { star + 1 } else { key.len };
            let previous = if pattern { prefix + 1 } else { prefix };
            if name.len >= head + tail && name[..head] == key[..head] && name[name.len - tail..] == key[key.len - tail..] &&
               (best == null || base > previous || (base == previous && star >= 0 && (!pattern || tail > suffix))) {
                best .= child;
                prefix = head;
                suffix = tail;
                pattern = star >= 0;
            }
        }
        child .= child.next;
    }
    if best == null { return Lookup.Missing; }
    return load_export_target(resolver, request, info, best, name[prefix..name.len - suffix], pattern, imports, extensions, output);
}

recursive fn load_exports(resolver: PackageResolver&, request: ModuleRequest&, info: i64, subpath: const u8[:],
                          extensions: i64, output: u8[>..]&) -> Lookup {
    let exports = package_field(resolver, info, "exports");
    if exports == null || !json_true(exports) { return Lookup.Missing; }
    var subpaths = false;
    var empty = false;
    match exports.val {
        Obj => {
            empty = true;
            let first = exports.first;
            if first != null { subpaths = first.key.len > 0 && first.key[0] == '.'; empty = false; }
        },
        _ => {},
    }
    if subpath != "." {
        return if subpaths { load_export_map(resolver, request, info, exports, subpath, false, extensions, output) }
               else { Lookup.Missing };
    }
    var entry: json::Node? = exports;
    if subpaths { entry .= json::member(exports, "."); }
    if entry == null || empty { return Lookup.Missing; }
    return load_export_target(resolver, request, info, entry, "", false, false, extensions, output);
}

recursive fn load_from_modules(resolver: PackageResolver&, request: ModuleRequest&, modules: const u8[:], name: const u8[:],
                               extensions: i64, output: u8[>..]&) -> Lookup {
    let end = package_name_end(name);
    let rest = name[min(end + 1, name.len)..];
    let candidate = scratch_path(resolver, modules, name);
    let directory = scratch_path(resolver, modules, name[..end]);
    // Skip manifests and exact files when a package is absent.
    if !package_directory_exists(resolver, directory) {
        return if rest.len == 0 && !request.esm && load_file(resolver, request, candidate, extensions, output) { Lookup.Found }
               else { Lookup.Missing };
    }
    let info = package_info(resolver, directory);
    if rest.len > 0 {
        let nested = package_info(resolver, candidate);
        if nested >= 0 && (!request.exports || package_field(resolver, info, "exports") == null) {
            if load_file(resolver, request, candidate, extensions, output) { return Lookup.Found; }
            let result = load_directory(resolver, request, candidate, nested, extensions, output);
            if result == Lookup.Found { request.package = nested; }
            if result != Lookup.Missing { return result; }
        }
    }
    if info >= 0 {
        request.package_seen = true;
        if request.exports && json_true(package_field(resolver, info, "exports")) {
            return load_exports(resolver, request, info, if rest.len == 0 { "." } else { scratch_text(resolver, "./", rest) }, extensions, output);
        }
        let versions = if rest.len > 0 { version_paths(resolver, info) } else { null };
        if versions != null {
            let result = load_version_path(resolver, request, versions, rest, directory, VersionLoader.Package, info, "",
                                           extensions, output);
            if result == Lookup.Found { request.package = info; }
            if result != Lookup.Missing { return result; }
        }
    }
    let result = load_package_entry(resolver, request, candidate, info, rest.len > 0, extensions, output);
    if result == Lookup.Found { request.package = info; }
    return result;
}

// Each directory shares the search chain of its parent, even when it has no node_modules.
recursive fn nearest_module_root(resolver: PackageResolver&, directory: const u8[:]) -> i64 {
    let cached = get(resolver.module_ancestry, directory);
    if cached != null { return cached; }
    var parent = -1;
    if directory.len > 0 && directory != "/" {
        let end = directory_end(directory);
        parent = nearest_module_root(resolver, directory[..if end > 1 { end - 1 } else { end }]);
    }
    var modules: u8[>..] = [];
    append_modules_directory(directory, modules);
    var nearest = parent;
    if directory[directory_end(directory)..] != "node_modules" && package_directory_exists(resolver, modules) {
        let start = resolver.directory_keys.len;
        resolver.directory_keys.append(modules);
        nearest = resolver.module_roots.len;
        resolver.module_roots.push(ModuleRoot {
            path: Span { start: start, end: resolver.directory_keys.len },
            parent: parent,
        });
    }
    let start = resolver.directory_keys.len;
    resolver.directory_keys.append(directory);
    insert(resolver.module_ancestry, resolver.directory_keys[start..], nearest);
    return nearest;
}

fn import_directory_id(resolver: PackageResolver&, directory: const u8[:]) -> i64 {
    if directory.len == 0 { return -1; }
    let last = resolver.last_import_directory;
    if last.start >= 0 && resolver.directory_keys[last.start..last.end] == directory { return last.start; }
    let previous = get(resolver.import_directories, directory);
    var id = resolver.directory_keys.len;
    if previous == null {
        resolver.directory_keys.append(directory);
        insert(resolver.import_directories, resolver.directory_keys[id..], id);
    } else { id = previous; }
    resolver.last_import_directory = Span { start: id, end: id + directory.len };
    return id;
}

fn search_key(request: const ModuleRequest&) -> u8 {
    return (if request.esm { 1 } else { 0 }) | (if request.require { 2 } else { 0 }) | (if request.exports { 4 } else { 0 }) |
           (if request.config { 8 } else { 0 }) | (if (request.extensions & TYPESCRIPT_FILES) != 0 { 16 } else { 0 }) |
           (if (request.extensions & JAVASCRIPT_FILES) != 0 { 32 } else { 0 });
}

// Find declarations in any ancestor before falling back to untyped JavaScript.
recursive fn search_packages(resolver: PackageResolver&, request: ModuleRequest&, output: u8[>..]&) -> Lookup {
    let first = nearest_module_root(resolver, request.directory);
    if first < 0 { return Lookup.Missing; }
    // Importers with the same nearest module root have the same package search order.
    let key = ResolutionName { directory: first, kind: search_key(request), specifier: request.name };
    let cached = get(resolver.package_searches, key);
    if cached != null {
        request.package_seen = request.package_seen || cached.package_seen;
        if cached.result != Lookup.Found { return cached.result; }
        output.append(resolver.package_search_text[cached.path.start..cached.path.end]);
        request.extension = cached.extension;
        request.ts_extension = cached.ts_extension;
        request.package = cached.package;
        return Lookup.Found;
    }
    let mangled = scratch_types_name(resolver, request.name);
    let preferred = request.extensions & (TYPESCRIPT_FILES | DECLARATION_FILES);
    let passes: i64[2] = [preferred, request.extensions & ~preferred];
    let start = output.len;
    var result = Lookup.Missing;
    for extensions in passes {
        if extensions == 0 { continue; }
        var root = first;
        while root >= 0 && result == Lookup.Missing {
            let module_root = resolver.module_roots[root];
            let modules = resolver.directory_keys[module_root.path.start..module_root.path.end];
            result = load_from_modules(resolver, request, modules, request.name, extensions, output);
            if result == Lookup.Missing && (extensions & DECLARATION_FILES) != 0 {
                let types = scratch_path(resolver, modules, "@types");
                if package_directory_exists(resolver, types) {
                    result = load_from_modules(resolver, request, types, mangled, DECLARATION_FILES, output);
                }
            }
            root = module_root.parent;
        }
        if result != Lookup.Missing { break; }
    }
    let path_start = resolver.package_search_text.len;
    if result == Lookup.Found { resolver.package_search_text.append(output[start..]); }
    let key_start = resolver.package_search_text.len;
    resolver.package_search_text.append(request.name);
    let stored = ResolutionName { directory: key.directory, kind: key.kind, specifier: resolver.package_search_text[key_start..] };
    insert(resolver.package_searches, stored, PackageSearch {
        path: Span { start: path_start, end: key_start }, result: result, package_seen: request.package_seen,
        extension: request.extension, ts_extension: request.ts_extension, package: request.package,
    });
    return result;
}

fn load_type_root(resolver: PackageResolver&, request: ModuleRequest&, root: const u8[:], files: bool, output: u8[>..]&) -> bool {
    if !package_directory_exists(resolver, root) { return false; }
    let name = if has_suffix(root, "/node_modules/@types") { scratch_types_name(resolver, request.name) } else { request.name };
    let candidate = scratch_path(resolver, root, name);
    if files && load_file(resolver, request, candidate, DECLARATION_FILES, output) { return true; }
    if !package_directory_exists(resolver, candidate) { return false; }
    let info = package_info(resolver, candidate);
    return load_directory(resolver, request, candidate, info, DECLARATION_FILES, output) == Lookup.Found;
}

fn load_configured_type_root(resolver: PackageResolver&, request: ModuleRequest&, output: u8[>..]&) -> bool {
    for span in resolver.type_root_paths {
        if load_type_root(resolver, request, resolver.type_root_text[span.start..span.end], true, output) { return true; }
    }
    return false;
}

fn load_mapped_path(resolver: PackageResolver&, request: ModuleRequest&, output: u8[>..]&) -> Lookup {
    var best = PatternMatch {};
    var selected = -1;
    for index in resolver.mappings.len {
        let pattern = resolver.mappings[index].pattern;
        if better_pattern(resolver.mapping_text[pattern.start..pattern.end], request.name, best) { selected = index; }
    }
    if selected < 0 { return Lookup.Missing; }
    let mapping = resolver.mappings[selected];
    let replacement = if best.exact { "" } else { request.name[best.star..request.name.len - best.suffix] };
    let directory = scratch_path(resolver, resolver.cwd, resolver.mapping_text[mapping.directory.start..mapping.directory.end]);
    for span in resolver.mapping_targets[mapping.targets.start..mapping.targets.end] {
        let target = resolver.mapping_text[span.start..span.end];
        let path = scratch_pattern(resolver, target, replacement, false);
        let candidate = scratch_path(resolver, directory, path);
        let ending = file_ending(target);
        var written = false;
        for known in SOURCE_ENDINGS { written = written || ending == known; }
        if written && file_exists(candidate) {
            output.append(candidate);
            request.extension = source_extension(candidate);
            request.ts_extension = false;
            return Lookup.Found;
        }
        request.configured_ending = written;
        let result = load_relative(resolver, request, candidate, has_suffix(path, "/"), true, request.extensions, output);
        request.configured_ending = false;
        if result != Lookup.Missing { return result; }
    }
    return Lookup.Missing;
}

// 'rootDirs' overlays several directories at the location of the longest one that holds the path.
fn load_overlaid_path(resolver: PackageResolver&, request: ModuleRequest&, candidate: const u8[:], directory_only: bool,
                      output: u8[>..]&) -> Lookup {
    var matched = -1;
    var longest = -1;
    for span, index in resolver.root_directories {
        let root = resolver.option_text[span.start..span.end];
        if root.len > longest && within_package(root, candidate) { matched = index; longest = root.len; }
    }
    if matched < 0 { return Lookup.Missing; }
    let direct = load_relative(resolver, request, candidate, directory_only, true, request.extensions, output);
    if direct != Lookup.Missing { return direct; }
    for span, index in resolver.root_directories {
        if index == matched { continue; }
        let other = scratch_path(resolver, resolver.option_text[span.start..span.end], candidate[longest + 1..]);
        let result = load_relative(resolver, request, other, directory_only, true, request.extensions, output);
        if result != Lookup.Missing { return result; }
    }
    return Lookup.Missing;
}

recursive fn load_own_package(resolver: PackageResolver&, request: ModuleRequest&, output: u8[>..]&) -> Lookup {
    let index = nearest_package_scope(resolver, request.directory);
    if index < 0 { return Lookup.Missing; }
    let scope = resolver.package_scopes[index];
    let name = resolver.directory_keys[scope.name.start..scope.name.end];
    if name.len == 0 || !json_true(package_field(resolver, scope.info, "exports")) ||
       (request.name != name && !within_package(name, request.name)) { return Lookup.Missing; }
    let subpath = if request.name.len == name.len { "." } else { scratch_text(resolver, "./", request.name[name.len + 1..]) };
    if resolver.allow_js && !within_modules(scratch_text(resolver, request.directory, "/")) {
        return load_exports(resolver, request, scope.info, subpath, request.extensions, output);
    }
    let preferred = request.extensions & (TYPESCRIPT_FILES | DECLARATION_FILES);
    let result = load_exports(resolver, request, scope.info, subpath, preferred, output);
    if result != Lookup.Missing { return result; }
    return load_exports(resolver, request, scope.info, subpath, request.extensions & ~preferred, output);
}

recursive fn load_module(resolver: PackageResolver&, request: ModuleRequest&, output: u8[>..]&) -> Lookup {
    let name = request.name;
    if resolver.mappings.len > 0 && !request.config && (!path_specifier(name) || absolute_path(name)) {
        let result = load_mapped_path(resolver, request, output);
        if result != Lookup.Missing { return result; }
    }
    if path_specifier(name) {
        let candidate = scratch_path(resolver, request.directory, name);
        let leaf = name[directory_end(name)..];
        let directory_only = leaf.len == 0 || leaf == "." || leaf == "..";
        if resolver.root_directories.len > 0 && !request.config {
            let result = load_overlaid_path(resolver, request, candidate, directory_only, output);
            if result != Lookup.Missing { return result; }
        }
        return load_relative(resolver, request, candidate, directory_only, true, request.extensions, output);
    }
    if resolver.package_imports && name.len > 1 && name[0] == '#' && (name[1] != '/' || resolver.root_imports) {
        let index = nearest_package_scope(resolver, request.directory);
        let imports = if index < 0 { null } else { package_field(resolver, resolver.package_scopes[index].info, "imports") };
        if imports != null {
            match imports.val {
                Obj => {
                    let result = load_export_map(resolver, request, resolver.package_scopes[index].info, imports, name, true,
                                                 request.extensions, output);
                    if result != Lookup.Missing { return result; }
                },
                _ => {},
            }
        }
    }
    let own = load_own_package(resolver, request, output);
    if own != Lookup.Missing { return own; }
    for byte in name { if byte == ':' { return Lookup.Missing; } }
    let result = search_packages(resolver, request, output);
    if result != Lookup.Missing || request.config { return result; }
    return if load_configured_type_root(resolver, request, output) { Lookup.Found } else { Lookup.Missing };
}

fn load_type_directive(resolver: PackageResolver&, request: ModuleRequest&, inferred: bool, output: u8[>..]&) -> bool {
    if resolver.has_type_roots {
        if load_configured_type_root(resolver, request, output) { return true; }
        if inferred { return false; }
    } else {
        let project = resolver.option_text[resolver.project_directory.start..resolver.project_directory.end];
        var root = nearest_module_root(resolver, if project.len > 0 { project } else { resolver.cwd[..] });
        while root >= 0 {
            let module_root = resolver.module_roots[root];
            let types = scratch_path(resolver, resolver.directory_keys[module_root.path.start..module_root.path.end], "@types");
            if load_type_root(resolver, request, types, false, output) { return true; }
            root = module_root.parent;
        }
    }
    if path_specifier(request.name) {
        let candidate = scratch_path(resolver, request.directory, request.name);
        return load_relative(resolver, request, candidate, false, true, DECLARATION_FILES, output) == Lookup.Found;
    }
    return search_packages(resolver, request, output) == Lookup.Found;
}

// Keep project files relative to the working directory, as the reference reports them.
fn store_resolved_path(resolver: PackageResolver&, path: const u8[:], absolute: bool) -> Span {
    let start = resolver.text.len;
    if absolute || resolver.cwd.len == 0 { resolver.text.append(path); }
    else { append_from_directory(resolver.cwd, path, resolver.text); }
    return Span { start: start, end: resolver.text.len };
}

fn remember_package(resolver: PackageResolver&, request: const ModuleRequest&, path: const u8[:]) -> Span {
    if request.package < 0 { return Span { start: 0, end: 0 }; }
    let name, named = json::as_string(package_field(resolver, request.package, "name"));
    let _, versioned = json::as_string(package_field(resolver, request.package, "version"));
    if !named || !versioned || name.len == 0 { return Span { start: 0, end: 0 }; }
    let start = resolver.text.len;
    resolver.text.append(name);
    let types: bool& = get_or_insert(resolver.package_types, resolver.text[start..], false);
    types = types || has_suffix(path, ".d.ts");
    return Span { start: start, end: resolver.text.len };
}

fn resolve_module(resolver: PackageResolver&, importer: const u8[:], specifier: const u8[:],
                  kind: ResolutionKind, inferred: bool = false) -> CachedResolution {
    let base = importer[..directory_end(importer)];
    let key = ResolutionName { directory: import_directory_id(resolver, base),
                               kind: if inferred { 'i' } else { resolution_key(kind) }, specifier: specifier };
    let previous = get(resolver.cache, key);
    if previous != null { return previous; }
    let absolute = absolute_path(importer);
    read_working_directory(resolver);
    var directory: u8[>..] = [];
    append_relative_path(if absolute { "" } else { resolver.cwd[..] }, base, directory);
    let config = kind == ResolutionKind.Config;
    let reference = type_reference_resolution(kind);
    var request = ModuleRequest {
        name: specifier, directory: directory, config: config, exports: resolver.package_exports || config,
        require: config || kind == ResolutionKind.Require || kind == ResolutionKind.TypeRequire,
        extensions: if config { JSON_FILES } else if reference { DECLARATION_FILES } else {
            TYPESCRIPT_FILES | JAVASCRIPT_FILES | DECLARATION_FILES | (if resolver.resolve_json_module { JSON_FILES } else { 0 })
        },
    };
    request.esm = resolver.node_resolution && !request.require;
    var path: u8[>..] = [];
    var found = specifier.len > 0 &&
        (if reference { load_type_directive(resolver, request, inferred, path) }
         else { load_module(resolver, request, path) == Lookup.Found });
    var resolution = CachedResolution { found: found, extension: request.extension, ts_extension: request.ts_extension };
    if found {
        resolution.external = within_modules(path);
        if resolution.external && !config && (reference || !path_specifier(specifier)) { canonicalize_package_path(resolver, path, 0); }
        resolution.path = store_resolved_path(resolver, path, absolute);
        resolution.package = remember_package(resolver, request, path);
        let untyped = request.extension == ResolvedExtension.JavaScript || request.extension == ResolvedExtension.Jsx;
        if untyped && resolution.external && !request.require && request.exports && request.package_seen && !path_specifier(specifier) {
            request.exports = false;
            request.extensions = TYPESCRIPT_FILES | DECLARATION_FILES;
            var alternate: u8[>..] = [];
            if load_module(resolver, request, alternate) == Lookup.Found && within_modules(alternate) {
                canonicalize_package_path(resolver, alternate, 0);
                resolution.alternate = store_resolved_path(resolver, alternate, true);
            }
        }
    }
    let key_start = resolver.text.len;
    resolver.text.append(specifier);
    let stored = ResolutionName { directory: key.directory, kind: key.kind, specifier: resolver.text[key_start..] };
    insert(resolver.cache, stored, resolution);
    return resolution;
}

fn javascript_resolution(resolution: const CachedResolution&) -> bool {
    return resolution.extension == ResolvedExtension.JavaScript || resolution.extension == ResolvedExtension.Jsx;
}

// Return the diagnostic that keeps a resolved file out of the program, or zero.
fn resolution_issue(resolver: PackageResolver&, resolution: const CachedResolution&, importer: const u8[:]) -> i64 {
    let jsx = resolution.extension == ResolvedExtension.Tsx || resolution.extension == ResolvedExtension.Jsx;
    if jsx && !resolver.has_jsx { return 6142; }
    if javascript_resolution(resolution) && !resolver.allow_js { return 7016; }
    if resolution.extension == ResolvedExtension.Arbitrary && !resolver.allow_arbitrary && !declaration_source(importer) {
        return 6263;
    }
    return 0;
}

fn resolve_package_path(resolver: PackageResolver&, importer: const u8[:], specifier: const u8[:],
                        kind: ResolutionKind, output: u8[>..]&) -> bool, bool {
    let resolution = resolve_module(resolver, importer, specifier, kind);
    if !resolution.found ||
       (kind != ResolutionKind.Config && resolution_issue(resolver, resolution, importer) != 0) { return false, false; }
    output.append(resolver.text[resolution.path.start..resolution.path.end]);
    return true, resolution.external;
}
