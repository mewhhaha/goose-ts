import paths;
import json;
import hash_table;

// The compiler's native host uses the process directory for package ancestry.
// The lookup operates on absolute directories, while file diagnostics retain
// the same relative-path convention as the importing source.
extern fn package_getcwd(buffer: u8&, size: i64) -> u64 = "getcwd";
extern fn package_realpath(path: const u8[:], output: u8[:]) -> i64 = "gs_os_realpath";

enum ResolutionKind { Source, Require, Config, TypeReference, TypeRequire, JavaScript }

fn type_reference_resolution(kind: ResolutionKind) -> bool {
    return kind == ResolutionKind.TypeReference || kind == ResolutionKind.TypeRequire;
}

fn resolution_key(kind: ResolutionKind) -> u8 {
    if kind == ResolutionKind.Config { return 'c'; }
    if kind == ResolutionKind.TypeReference { return 't'; }
    if kind == ResolutionKind.TypeRequire { return 'T'; }
    if kind == ResolutionKind.JavaScript { return 'j'; }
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

struct CachedResolution {
    path: Span = Span { start: 0, end: 0 },
    found: bool = false,
    external: bool = false,
}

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
    has_exports: bool,
    effect_major: u8,
    esm: bool,
    typed: bool,
}

root struct PackageResolver {
    cwd: u8[>..] = [],
    cwd_checked: bool = false,
    manifests: HashTable<const u8[:], i64>&,
    manifest_text: u8[>..] = [],
    manifest_nodes: json::Node[>..] = [],
    manifest_decoded: u8[>..] = [],
    allow_js: bool = false,
    preserve_symlinks: bool = false,
    resolve_json_module: bool = false,
    resolve_self_names: bool = false,
    package_exports: bool = true,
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
    package_searches: HashTable<ResolutionName, CachedResolution>&,
    module_ancestry: HashTable<const u8[:], i64>&,
    scope_ancestry: HashTable<const u8[:], i64>&,
    package_directories: HashTable<const u8[:], bool>&,
    package_realpaths: HashTable<const u8[:], Span>&,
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

fn package_manifest(resolver: PackageResolver&, directory: const u8[:]) -> json::Node? {
    let cached = get(resolver.manifests, directory);
    if cached != null {
        if cached < 0 { return null; }
        return resolver.manifest_nodes[cached];
    }
    var path: u8[>..] = [];
    append_relative_path(directory, "package.json", path);
    let start = resolver.manifest_text.len;
    var index = -1;
    if read_file(path, resolver.manifest_text) {
        index = resolver.manifest_nodes.len;
        let root, _ = json::parse(resolver.manifest_text[start..], resolver.manifest_nodes, resolver.manifest_decoded);
        if root == null { index = -1; }
    }
    let key = resolver.directory_keys.len;
    resolver.directory_keys.append(directory);
    insert(resolver.manifests, resolver.directory_keys[key..], index);
    if index < 0 { return null; }
    return resolver.manifest_nodes[index];
}

fn read_package_scope(resolver: PackageResolver&, directory: const u8[:]) -> i64 {
    var manifest_path: u8[>..] = [];
    append_relative_path(directory, "package.json", manifest_path);
    var text: u8[>..] = [];
    if !read_file(manifest_path, text) { return -1; }
    var nodes: json::Node[>..] = [];
    var decoded: u8[>..] = [];
    let manifest, _ = json::parse(text, nodes, decoded);
    let format, has_format = json::as_string(json::member(manifest, "type"));
    let name, has_name = json::as_string(json::member(manifest, "name"));
    let name_start = resolver.directory_keys.len;
    if has_name { resolver.directory_keys.append(name); }
    var effect_major: u8 = 0;
    if name == "effect" {
        let version, _ = json::as_string(json::member(manifest, "version"));
        effect_major = if version.len > 0 { version[0] } else { '?' };
    }
    let name_end = resolver.directory_keys.len;
    resolver.directory_keys.append(directory);
    let scope = resolver.package_scopes.len;
    resolver.package_scopes.push(PackageScope {
        directory: Span { start: name_end, end: resolver.directory_keys.len },
        name: Span { start: name_start, end: name_end },
        has_exports: json::member(manifest, "exports") != null, effect_major: effect_major,
        esm: has_format && format == "module", typed: has_format && (format == "module" || format == "commonjs"),
    });
    return scope;
}

recursive fn nearest_package_scope(resolver: PackageResolver&, directory: const u8[:]) -> i64 {
    if directory.len == 0 || directory == "node_modules" || has_suffix(directory, "/node_modules") { return -1; }
    let cached = get(resolver.scope_ancestry, directory);
    if cached != null { return cached; }
    var scope = read_package_scope(resolver, directory);
    if scope >= 0 {
        let path = resolver.package_scopes[scope].directory;
        insert(resolver.scope_ancestry, resolver.directory_keys[path.start..path.end], scope);
        return scope;
    }
    if directory != "/" {
        let end = directory_end(directory);
        scope = nearest_package_scope(resolver, directory[..if end > 1 { end - 1 } else { end }]);
    }
    let start = resolver.directory_keys.len;
    resolver.directory_keys.append(directory);
    insert(resolver.scope_ancestry, resolver.directory_keys[start..], scope);
    return scope;
}

fn node_esm_source(resolver: PackageResolver&, path: const u8[:]) -> bool {
    if has_suffix(path, ".mts") || has_suffix(path, ".mjs") { return true; }
    if has_suffix(path, ".cts") || has_suffix(path, ".cjs") { return false; }
    read_working_directory(resolver);
    var directory: u8[>..] = [];
    append_relative_path(resolver.cwd, path[..directory_end(path)], directory);
    let scope = nearest_package_scope(resolver, directory);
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

fn probe_file(path: const u8[:], output: u8[>..]&) -> bool {
    if !file_exists(path) { return false; }
    output.append(path);
    return true;
}

fn probe_suffix(path: const u8[:], suffix: const u8[:], output: u8[>..]&) -> bool {
    var candidate: u8[..] = [..path.len + suffix.len];
    candidate.append(path);
    candidate.append(suffix);
    return probe_file(candidate, output);
}

fn probe_source(path: const u8[:], output: u8[>..]&, declarations_only: bool = false,
                directory_index: bool = true) -> bool {
    if typescript_source(path) {
        if declaration_source(path) { return probe_file(path, output); }
        if !declarations_only && probe_file(path, output) { return true; }
        if has_suffix(path, ".mts") { return probe_suffix(path[..path.len - 4], ".d.mts", output); }
        if has_suffix(path, ".cts") { return probe_suffix(path[..path.len - 4], ".d.cts", output); }
        let tsx = has_suffix(path, ".tsx");
        let base = path[..path.len - (if tsx { 4 } else { 3 })];
        return (!declarations_only && probe_suffix(base, if tsx { ".ts" } else { ".tsx" }, output)) ||
               probe_suffix(base, ".d.ts", output);
    }
    if has_suffix(path, ".mjs") {
        let base = path[..path.len - 4];
        return (!declarations_only && probe_suffix(base, ".mts", output)) || probe_suffix(base, ".d.mts", output);
    }
    if has_suffix(path, ".cjs") {
        let base = path[..path.len - 4];
        return (!declarations_only && probe_suffix(base, ".cts", output)) || probe_suffix(base, ".d.cts", output);
    }
    let js = has_suffix(path, ".js");
    let jsx = has_suffix(path, ".jsx");
    let base = if js { path[..path.len - 3] } else if jsx { path[..path.len - 4] } else { path };
    if (!declarations_only && (probe_suffix(base, ".ts", output) || probe_suffix(base, ".tsx", output))) ||
       probe_suffix(base, ".d.ts", output) { return true; }
    if !directory_index || js || jsx || !is_dir(path) { return false; }
    var index: u8[>..] = [];
    append_relative_path(path, "index", index);
    return (!declarations_only && (probe_suffix(index, ".ts", output) || probe_suffix(index, ".tsx", output))) ||
           probe_suffix(index, ".d.ts", output);
}

fn probe_local_source(resolver: PackageResolver&, path: const u8[:], output: u8[>..]&) -> bool {
    if resolver.resolve_json_module && has_suffix(path, ".json") { return probe_file(path, output); }
    if probe_source(path, output) { return true; }
    if !resolver.allow_js { return false; }
    return probe_javascript(path, output);
}

fn probe_javascript(path: const u8[:], output: u8[>..]&, directory_index: bool = true) -> bool {
    if typescript_source(path) { return false; }
    if javascript_source(path) { return probe_file(path, output); }
    if probe_suffix(path, ".js", output) || probe_suffix(path, ".jsx", output) { return true; }
    if !directory_index || !is_dir(path) { return false; }
    var index: u8[>..] = [];
    append_relative_path(path, "index", index);
    return probe_suffix(index, ".js", output) || probe_suffix(index, ".jsx", output);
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

fn probe_config(path: const u8[:], output: u8[>..]&) -> bool {
    if probe_file(path, output) { return true; }
    return !has_suffix(path, ".json") && probe_suffix(path, ".json", output);
}

fn probe_resolution_path(path: const u8[:], kind: ResolutionKind, output: u8[>..]&,
                         directory_index: bool = true) -> bool {
    if kind == ResolutionKind.Config { return probe_config(path, output); }
    if kind == ResolutionKind.JavaScript { return probe_javascript(path, output, directory_index); }
    return probe_source(path, output, type_reference_resolution(kind), directory_index);
}

fn within_package(root: const u8[:], path: const u8[:]) -> bool {
    return path.len > root.len && path[..root.len] == root && path[root.len] == '/';
}

fn probe_target(root: const u8[:], target: const u8[:], star: const u8[:],
                kind: ResolutionKind, output: u8[>..]&) -> bool {
    if target.len == 0 { return false; }
    var substituted: u8[>..] = [];
    for byte in target {
        if byte == '*' { substituted.append(star); }
        else { substituted.push(byte); }
    }
    var path: u8[>..] = [];
    append_relative_path(root, substituted, path);
    return within_package(root, path) && probe_resolution_path(path, kind, output);
}

fn resolution_condition(name: const u8[:], kind: ResolutionKind) -> bool {
    let loading = if kind == ResolutionKind.Require || kind == ResolutionKind.TypeRequire { "require" } else { "import" };
    return name == "types" || name == loading || name == "node" || name == "default";
}

recursive fn resolve_export_target(node: json::Node?, root: const u8[:], star: const u8[:],
                                   kind: ResolutionKind, output: u8[>..]&) -> bool {
    if node == null { return false; }
    match node.val {
        Str value => {
            if value.s.len < 2 || value.s[..2] != "./" { return false; }
            return probe_target(root, value.s, star, kind, output);
        },
        Arr => {
            var child = node.first;
            while child {
                if resolve_export_target(child, root, star, kind, output) { return true; }
                child .= child.next;
            }
        },
        Obj => {
            var child = node.first;
            while child {
                if resolution_condition(child.key, kind) && resolve_export_target(child, root, star, kind, output) {
                    return true;
                }
                child .= child.next;
            }
        },
        _ => {},
    }
    return false;
}

fn export_wildcard(path: const u8[:]) -> i64 {
    for index in path.len {
        if path[index] == '*' { return index; }
    }
    return -1;
}

fn resolve_exports(exports: json::Node&, root: const u8[:], request: const u8[:],
                   kind: ResolutionKind, output: u8[>..]&) -> bool {
    let exact = json::member(exports, request);
    if exact != null { return resolve_export_target(exact, root, "", kind, output); }

    var subpath_map = false;
    var best: json::Node? = null;
    var prefix = -1;
    var suffix = 0;
    match exports.val {
        Obj => {
            var child = exports.first;
            while child {
                let key = child.key;
                if key.len > 0 && key[0] == '.' { subpath_map = true; }
                let star = export_wildcard(key);
                if star >= 0 {
                    let tail = key.len - star - 1;
                    if (star > prefix || (star == prefix && tail > suffix)) &&
                       request.len >= star + tail && request[..star] == key[..star] &&
                       request[request.len - tail..] == key[star + 1..] {
                        best .= child;
                        prefix = star;
                        suffix = tail;
                    }
                }
                child .= child.next;
            }
        },
        _ => {},
    }
    if best != null {
        return resolve_export_target(best, root, request[prefix..request.len - suffix], kind, output);
    }
    if !subpath_map && request == "." {
        return resolve_export_target(exports, root, "", kind, output);
    }
    return false;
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

fn probe_manifest_entries(manifest: json::Node?, directory: const u8[:],
                          kind: ResolutionKind, output: u8[>..]&) -> bool {
    let fields: const u8[:][3] = ["typings", "types", "main"];
    for field in fields {
        let entry, found = json::as_string(json::member(manifest, field));
        if !found || entry.len == 0 { continue; }
        var path: u8[>..] = [];
        append_relative_path(directory, entry, path);
        if probe_resolution_path(path, kind, output) { return true; }
    }
    return false;
}

fn try_package_subpath(resolver: PackageResolver&, root: const u8[:], subpath: const u8[:],
                       kind: ResolutionKind, output: u8[>..]&) -> bool {
    var path: u8[>..] = [];
    append_relative_path(root, subpath, path);
    return within_package(root, path) && probe_package_path(resolver, path, kind, output);
}

fn probe_package_path(resolver: PackageResolver&, path: const u8[:],
                      kind: ResolutionKind, output: u8[>..]&) -> bool {
    if probe_resolution_path(path, kind, output, false) { return true; }
    if kind == ResolutionKind.Config || !package_directory_exists(resolver, path) { return false; }
    var manifest_path: u8[>..] = [];
    append_relative_path(path, "package.json", manifest_path);
    var text: u8[>..] = [];
    if read_file(manifest_path, text) {
        var nodes: json::Node[>..] = [];
        var decoded: u8[>..] = [];
        let manifest, _ = json::parse(text, nodes, decoded);
        if probe_manifest_entries(manifest, path, kind, output) { return true; }
    }
    var index: u8[>..] = [];
    append_relative_path(path, "index", index);
    return probe_resolution_path(index, kind, output, false);
}

// Reuse the real directory across subpaths of one linked package. The final
// declaration can itself be a symlink and still needs its normal realpath.
fn installed_package_directory(resolver: PackageResolver&, path: const u8[:]) -> Span {
    let cached = get(resolver.package_realpaths, path);
    if cached != null { return cached; }
    var canonical: u8[4096] = [0; 4096];
    let length = package_realpath(path, canonical[..]);
    let start = resolver.directory_keys.len;
    resolver.directory_keys.append(path);
    let key_end = resolver.directory_keys.len;
    var value = Span { start: start, end: key_end };
    if length > 0 && length < canonical.len && path != canonical[..length] {
        resolver.directory_keys.append(canonical[..length]);
        value = Span { start: key_end, end: resolver.directory_keys.len };
    }
    insert(resolver.package_realpaths, resolver.directory_keys[start..key_end], value);
    return value;
}

fn try_installed_package(resolver: PackageResolver&, path: const u8[:], subpath: const u8[:],
                         kind: ResolutionKind, output: u8[>..]&) -> bool {
    if resolver.preserve_symlinks || kind == ResolutionKind.Config {
        return try_package(resolver, path, subpath, kind, output);
    }
    if !package_directory_exists(resolver, path) { return false; }
    let real = installed_package_directory(resolver, path);
    return probe_package_contents(resolver, resolver.directory_keys[real.start..real.end], subpath, kind, output, false);
}

fn try_package(resolver: PackageResolver&, root: const u8[:], subpath: const u8[:], kind: ResolutionKind,
               output: u8[>..]&, exports_only: bool = false) -> bool {
    return package_directory_exists(resolver, root) && probe_package_contents(resolver, root, subpath, kind, output, exports_only);
}

fn probe_package_contents(resolver: PackageResolver&, root: const u8[:], subpath: const u8[:],
                          kind: ResolutionKind, output: u8[>..]&, exports_only: bool) -> bool {
    let manifest = package_manifest(resolver, root);
    if manifest != null {
        if (resolver.package_exports || exports_only) && kind != ResolutionKind.Config {
            let exports = json::member(manifest, "exports");
            if exports != null {
                let request = if subpath.len == 0 { str(".") } else { str("./", subpath) };
                return resolve_exports(exports, root, request, kind, output);
            }
        }
        if exports_only { return false; }
        if subpath.len == 0 {
            if kind == ResolutionKind.Config {
                let entry, found = json::as_string(json::member(manifest, "tsconfig"));
                if found && probe_target(root, entry, "", kind, output) { return true; }
            } else if probe_manifest_entries(manifest, root, kind, output) { return true; }
        }
    }
    if exports_only { return false; }
    if subpath.len > 0 { return try_package_subpath(resolver, root, subpath, kind, output); }
    if kind == ResolutionKind.Config {
        return probe_target(root, "tsconfig.json", "", kind, output);
    }
    return probe_target(root, "index", "", kind, output);
}

fn package_name_end(specifier: const u8[:]) -> i64 {
    if specifier.len == 0 { return -1; }
    var end = 0;
    while end < specifier.len && specifier[end] != '/' { end += 1; }
    if specifier[0] == '@' {
        if end == specifier.len { return -1; }
        end += 1;
        let start = end;
        while end < specifier.len && specifier[end] != '/' { end += 1; }
        if end == start { return -1; }
    }
    return end;
}

fn resolve_self_name(resolver: PackageResolver&, directory: const u8[:], specifier: const u8[:],
                     kind: ResolutionKind, output: u8[>..]&) -> bool {
    let name_end = package_name_end(specifier);
    if name_end <= 0 { return false; }
    let index = nearest_package_scope(resolver, directory);
    if index < 0 { return false; }
    let scope = resolver.package_scopes[index];
    if !scope.has_exports { return false; }
    let name = scope.name;
    if resolver.directory_keys[name.start..name.end] != specifier[..name_end] { return false; }
    let path = scope.directory;
    return try_package(resolver, resolver.directory_keys[path.start..path.end],
                       specifier[min(name_end + 1, specifier.len)..], kind, output, true);
}

fn append_type_package_name(package: const u8[:], output: u8[>..]&) {
    let start = if package[0] == '@' { 1 } else { 0 };
    for byte in package[start..] {
        if byte == '/' { output.append("__"); }
        else { output.push(byte); }
    }
}

fn bundled_type_name(package: const u8[:], output: u8[>..]&) {
    output.append("@types/");
    append_type_package_name(package, output);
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
    if package_directory_exists(resolver, modules) {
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

fn search_packages(resolver: PackageResolver&, directory: const u8[:], specifier: const u8[:],
                   kind: ResolutionKind, output: u8[>..]&) -> bool {
    let end = package_name_end(specifier);
    if end < 0 { return false; }
    let name = specifier[..end];
    for byte in name {
        if byte == ':' || byte == '\\' { return false; }
    }
    var root = nearest_module_root(resolver, directory);
    if root < 0 { return false; }
    // Importers with the same nearest module root have the same package search order.
    let key = ResolutionName { directory: root, kind: resolution_key(kind), specifier: specifier };
    let cached = get(resolver.package_searches, key);
    if cached != null {
        if cached.found { output.append(resolver.package_search_text[cached.path.start..cached.path.end]); }
        return cached.found;
    }

    let subpath = specifier[min(end + 1, specifier.len)..];
    var definitely_typed: u8[>..] = [];
    if kind != ResolutionKind.Config && kind != ResolutionKind.JavaScript { bundled_type_name(name, definitely_typed); }
    let start = output.len;
    var found = false;
    while root >= 0 {
        let module_root = resolver.module_roots[root];
        let modules = resolver.directory_keys[module_root.path.start..module_root.path.end];
        var package: u8[>..] = [];
        append_relative_path(modules, name, package);
        found = try_installed_package(resolver, package, subpath, kind, output);
        if !found && definitely_typed.len > 0 {
            var fallback: u8[>..] = [];
            append_relative_path(modules, definitely_typed, fallback);
            found = try_installed_package(resolver, fallback, subpath, kind, output);
        }
        if found { break; }
        root = module_root.parent;
    }
    if found && kind != ResolutionKind.Config { canonicalize_package_path(resolver, output, start); }
    let path_start = resolver.package_search_text.len;
    if found { resolver.package_search_text.append(output[start..]); }
    let key_start = resolver.package_search_text.len;
    resolver.package_search_text.append(specifier);
    let stored = ResolutionName { directory: key.directory, kind: key.kind, specifier: resolver.package_search_text[key_start..] };
    insert(resolver.package_searches, stored, CachedResolution {
        found: found, path: Span { start: path_start, end: key_start },
    });
    return found;
}

fn probe_type_root(resolver: PackageResolver&, root: const u8[:], name: const u8[:], output: u8[>..]&,
                   kind: ResolutionKind = ResolutionKind.TypeReference) -> bool {
    var path: u8[>..] = [];
    append_relative_path(root, name, path);
    if path.len <= root.len || (root != "/" && (path[..root.len] != root || path[root.len] != '/')) {
        return false;
    }
    return try_package(resolver, path, "", kind, output) ||
           probe_source(path, output, true);
}

fn search_type_roots(resolver: PackageResolver&, name: const u8[:], output: u8[>..]&,
                     kind: ResolutionKind = ResolutionKind.TypeReference) -> bool {
    let start = output.len;
    for span in resolver.type_root_paths {
        if probe_type_root(resolver, resolver.type_root_text[span.start..span.end], name, output, kind) {
            canonicalize_package_path(resolver, output, start);
            return true;
        }
    }
    return false;
}

fn search_config_types(resolver: PackageResolver&, directory: const u8[:], name: const u8[:],
                       output: u8[>..]&) -> bool {
    let start = output.len;
    let end = package_name_end(name);
    var bundled: u8[>..] = [];
    if end == name.len { append_type_package_name(name, bundled); }
    else { bundled.append(name); }
    var root = nearest_module_root(resolver, directory);
    while root >= 0 {
        let module_root = resolver.module_roots[root];
        let modules = resolver.directory_keys[module_root.path.start..module_root.path.end];
        var type_root: u8[>..] = [];
        append_relative_path(modules, "@types", type_root);
        if probe_type_root(resolver, type_root, bundled, output) {
            canonicalize_package_path(resolver, output, start);
            return true;
        }
        root = module_root.parent;
    }
    return !path_specifier(name) && search_packages(resolver, directory, name, ResolutionKind.TypeReference, output);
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

fn probe_project_path(resolver: PackageResolver&, base: const u8[:], target: const u8[:], output: u8[>..]&) -> bool {
    var path: u8[>..] = [];
    append_relative_path(base, target, path);
    if !parent_relative_path(path) { return probe_local_source(resolver, path, output); }
    read_working_directory(resolver);
    var absolute: u8[>..] = [];
    append_relative_path(resolver.cwd, path, absolute);
    var found: u8[>..] = [];
    if !probe_local_source(resolver, absolute, found) { return false; }
    if resolver.cwd.len > 0 { append_from_directory(resolver.cwd, found, output); }
    else { output.append(found); }
    return true;
}

fn resolve_project_path(resolver: PackageResolver&, specifier: const u8[:], output: u8[>..]&) -> bool {
    var selected = -1;
    var prefix = -1;
    var suffix = 0;
    for index in resolver.mappings.len {
        let pattern = resolver.mappings[index].pattern;
        let name = resolver.mapping_text[pattern.start..pattern.end];
        if name == specifier {
            selected = index;
            prefix = -1;
            break;
        }
        let star = export_wildcard(name);
        if star < 0 || star <= prefix { continue; }
        let tail = name.len - star - 1;
        if specifier.len >= star + tail && specifier[..star] == name[..star] &&
           specifier[specifier.len - tail..] == name[star + 1..] {
            selected = index;
            prefix = star;
            suffix = tail;
        }
    }
    if selected >= 0 {
        let mapping = resolver.mappings[selected];
        let directory = mapping.directory;
        let replacement = if prefix < 0 { "" } else { specifier[prefix..specifier.len - suffix] };
        for span in resolver.mapping_targets[mapping.targets.start..mapping.targets.end] {
            var target: u8[>..] = [];
            for byte in resolver.mapping_text[span.start..span.end] {
                if byte == '*' && prefix >= 0 { target.append(replacement); }
                else { target.push(byte); }
            }
            if probe_project_path(resolver, resolver.mapping_text[directory.start..directory.end], target, output) {
                return true;
            }
        }
    }
    return false;
}

fn resolve_package_path(resolver: PackageResolver&, importer: const u8[:], specifier: const u8[:],
                        kind: ResolutionKind, output: u8[>..]&) -> bool, bool {
    let base = importer[..directory_end(importer)];
    let key = ResolutionName { directory: import_directory_id(resolver, base), kind: resolution_key(kind), specifier: specifier };
    let previous = get(resolver.cache, key);
    if previous != null {
        if previous.found { output.append(resolver.text[previous.path.start..previous.path.end]); }
        return previous.found, previous.external;
    }

    let start = resolver.text.len;
    var found = false;
    var external = false;
    if path_specifier(specifier) {
        var path: u8[>..] = [];
        append_relative_path(base, specifier, path);
        if parent_relative_path(path) {
            read_working_directory(resolver);
            var absolute: u8[>..] = [];
            append_relative_path(resolver.cwd, path, absolute);
            if kind == ResolutionKind.Config {
                found = probe_config(absolute, resolver.text);
            } else {
                var resolved: u8[>..] = [];
                found = if type_reference_resolution(kind) { probe_package_path(resolver, absolute, kind, resolved) }
                        else if kind == ResolutionKind.JavaScript { probe_javascript(absolute, resolved) }
                        else { probe_local_source(resolver, absolute, resolved) };
                if found {
                    if resolver.cwd.len > 0 { append_from_directory(resolver.cwd, resolved, resolver.text); }
                    else { resolver.text.append(resolved); }
                }
            }
        } else {
            found = if kind == ResolutionKind.Config { probe_config(path, resolver.text) }
                    else if type_reference_resolution(kind) { probe_package_path(resolver, path, kind, resolver.text) }
                    else if kind == ResolutionKind.JavaScript { probe_javascript(path, resolver.text) }
                    else { probe_local_source(resolver, path, resolver.text) };
        }
    } else {
        let absolute = absolute_path(importer);
        if !absolute { read_working_directory(resolver); }
        var resolved: u8[>..] = [];
        if type_reference_resolution(kind) && resolver.has_type_roots {
            found = search_type_roots(resolver, specifier, resolved, kind);
            external = found;
        }
        if (kind == ResolutionKind.Source || kind == ResolutionKind.Require) && resolver.mappings.len > 0 {
            found = resolve_project_path(resolver, specifier, resolved);
        }
        if !found {
            var directory: u8[>..] = [];
            append_relative_path(if absolute { "" } else { resolver.cwd[..] }, base, directory);
            if resolver.resolve_self_names && (kind == ResolutionKind.Source || kind == ResolutionKind.Require ||
                                               kind == ResolutionKind.JavaScript) {
                found = resolve_self_name(resolver, directory, specifier, kind, resolved);
            }
            if !found {
                found = search_packages(resolver, directory, specifier, kind, resolved);
                external = found;
            }
        }
        if found {
            if !absolute && resolver.cwd.len > 0 && absolute_path(resolved) {
                append_from_directory(resolver.cwd, resolved, resolver.text);
            }
            else { resolver.text.append(resolved); }
        }
    }
    let path = Span { start: start, end: resolver.text.len };
    let key_start = resolver.text.len;
    resolver.text.append(specifier);
    let stored = ResolutionName { directory: key.directory, kind: key.kind, specifier: resolver.text[key_start..] };
    insert(resolver.cache, stored, CachedResolution { path: path, found: found, external: external });
    if found { output.append(resolver.text[path.start..path.end]); }
    return found, external;
}
