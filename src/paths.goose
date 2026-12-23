import os;

struct Span { start: i64, end: i64 }

let PATH_SEPARATOR = byte_set("/");
let SPECIAL_SEGMENT_START = byte_set("/.");

fn dot_segment_at(path: const u8[:], start: i64) -> bool {
    if path[start] != '.' { return false; }
    var end = start + 1;
    if end < path.len && path[end] == '.' { end += 1; }
    return end == path.len || path[end] == '/';
}

// Return the first empty, "." or ".." component, skipping ordinary directories
// and hidden names in the same scan.
fn special_path_segment(path: const u8[:], start: i64) -> i64 {
    var index = start;
    while index < path.len {
        if path[index] == '/' || dot_segment_at(path, index) { return index; }
        let offset = byte_set_pair(path[index..], PATH_SEPARATOR, 1, SPECIAL_SEGMENT_START);
        if offset < 0 { break; }
        index += offset + 1;
    }
    return path.len;
}

fn append_normal_path(path: const u8[:], output: u8[>..]&) {
    var end = path.len;
    while end > 1 && path[end - 1] == '/' { end -= 1; }
    let trimmed = path[..end];
    let root = if end > 0 && path[0] == '/' { 1 } else { 0 };
    var start = special_path_segment(trimmed, root);
    if start == end {
        output.append(trimmed);
        return;
    }
    var normalized: u8[>..<] = [];
    normalized.append(trimmed[..max(root, start - 1)]);
    // The root and leading relative ".." components survive later parent steps.
    var floor = root;
    while start < end {
        if path[start] == '/' { start += 1; continue; }
        if dot_segment_at(trimmed, start) {
            let parent = start + 1 < end && path[start + 1] == '.';
            start += if parent { 3 } else { 2 };
            if parent {
                if normalized.len > floor {
                    var last = normalized.len;
                    while last > floor && normalized[last - 1] != '/' { last -= 1; }
                    normalized.resize(max(floor, last - 1), 0);
                } else if root == 0 {
                    if floor > 0 { normalized.push('/'); }
                    normalized.append("..");
                    floor = normalized.len;
                }
            }
        } else {
            let next = special_path_segment(trimmed, start);
            if normalized.len > root { normalized.push('/'); }
            normalized.append(trimmed[start..if next == end { end } else { next - 1 }]);
            start = next;
        }
    }
    output.append(normalized);
}

fn has_suffix(path: const u8[:], suffix: const u8[:]) -> bool {
    return path.len >= suffix.len && path[path.len - suffix.len..] == suffix;
}

fn directory_end(path: const u8[:]) -> i64 {
    var end = path.len;
    while end > 0 && path[end - 1] != '/' { end -= 1; }
    return end;
}

fn append_relative_path(base: const u8[:], path: const u8[:], output: u8[>..]&) {
    if path.len > 0 && path[0] == '/' {
        append_normal_path(path, output);
        return;
    }
    var joined: u8[>..] = [];
    joined.append(base);
    if base.len > 0 && base[base.len - 1] != '/' { joined.push('/'); }
    joined.append(path);
    append_normal_path(joined, output);
}

fn typescript_source(path: const u8[:]) -> bool {
    return has_suffix(path, ".ts") || has_suffix(path, ".tsx") ||
           has_suffix(path, ".mts") || has_suffix(path, ".cts");
}

// Declarations for other file types put the described ending before ".ts", as in "page.d.html.ts".
fn declaration_source(path: const u8[:]) -> bool {
    if has_suffix(path, ".d.ts") || has_suffix(path, ".d.mts") || has_suffix(path, ".d.cts") { return true; }
    if !has_suffix(path, ".ts") { return false; }
    let leaf = path[directory_end(path)..path.len - 3];
    for index in 0..leaf.len - 2 {
        if leaf[index..index + 3] == ".d." { return true; }
    }
    return false;
}

fn javascript_source(path: const u8[:]) -> bool {
    return has_suffix(path, ".js") || has_suffix(path, ".jsx") ||
           has_suffix(path, ".mjs") || has_suffix(path, ".cjs");
}
