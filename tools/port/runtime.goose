// The memory model of translated Go programs. See tools/port/README.md.
import std;
import os;
import math;

extern fn f32_of_bits(bits: u32) -> f32 = "gs_f32_from_bits";
extern fn f64_of_bits(bits: u64) -> f64 = "gs_f64_from_bits";
extern fn bits_of_f32(v: f32) -> u32 = "gs_f32_to_bits";
extern fn bits_of_f64(v: f64) -> u64 = "gs_f64_to_bits";
extern fn getcwd(buffer: u8&, size: i64) -> u64 = "getcwd";
extern fn realpath(path: const u8[:], output: u8[:]) -> i64 = "gs_os_realpath";
extern fn wt_snapshot(path: const u8[:]) -> i32 = "wt_snapshot";
extern fn wt_snapshot_light(path: const u8[:]) -> i32 = "wt_snapshot_light";
extern fn wt_stat_all(names: const u8[:], starts: const u32&, count: i64, out: u8&) -> i32 = "wt_stat_all";
extern fn wt_stat(path: const u8[:], out: u8&) -> i32 = "wt_stat"; // out has 48 bytes
extern fn wt_list_kinds(path: const u8[:], out: u8&, size: i64) -> i64 = "wt_list_kinds";
extern fn wt_path_kind(path: const u8[:]) -> i32 = "wt_path_kind";
extern fn is_terminal(fd: i64) -> i32 = "gs_os_is_terminal";
extern fn wt_fork() -> i64 = "wt_fork";
extern fn wt_fork_send(handle: i64, data: const u8[:]) -> i32 = "wt_fork_send";
extern fn wt_fork_receive(handle: i64, output: u8[>..]&, size: i64) -> i32 = "wt_fork_receive";
extern fn wt_fork_wait(handle: i64) -> i64 = "wt_fork_wait";
extern fn wt_processors() -> i64 = "wt_processors";
extern fn wt_fork_detach() -> i32 = "wt_fork_detach";
extern fn wt_fork_poll(timeout: i64) -> i64 = "wt_fork_poll";
extern fn wt_lanes_open(count: i64) -> i32 = "wt_lanes_open";
extern fn wt_lanes_enter(lane: i64) -> i32 = "wt_lanes_enter";
extern fn wt_lanes_save(lane: i64) -> i32 = "wt_lanes_save";
extern fn wt_lanes_settle(count: i64) -> i32 = "wt_lanes_settle";
extern fn wt_lanes_renew(first: i64) -> i32 = "wt_lanes_renew";
extern fn wt_lanes_warm(words: const u32[:], lane: i64, page: i64) -> i32 = "wt_lanes_warm";
extern fn wt_lanes_fill(words: const u32[:], size: i64) -> i32 = "wt_lanes_fill";
extern fn wt_lanes_grow(words: const u32[:], new_len: i64) -> i32 = "wt_lanes_grow";
extern fn wt_word_cas(word: u32&, count: i64, old: i64, next: i64) -> i64 = "wt_word_cas";
extern fn wt_memory_share(words: const u32[:], size: i64) -> i32 = "wt_memory_share";

struct Unit { }
// Bytes in HEAP. Strings never change, so slices of a string share its bytes.
struct Str { p: u32 = 0, n: u32 = 0 }
// Consecutive elements of the array that holds the element type. The top bit of the capacity is set when append chose the
// capacity. Such a slice may grow in place, but Go promises a copy when an exact capacity is full.
struct Slice { p: u32 = 0, n: u32 = 0, c: u32 = 0 }
// A dynamic type and either a small value or the position of a larger one.
struct Iface { tag: u32 = 0, id: u32 = 0 }
// A function and the position of its captured variables.
struct Func { tag: u32 = 0, env: u32 = 0 }

// The hash is 0 in a deleted entry and never in a live one.
struct Entry<K, V> { k: K, v: V, hash: u32 = 0 }
// lock is 1 while a process changes a map that others have too. See publish in heap.goose.
struct MapHead { count: u32 = 0, lock: u32 = 0, used: u32 = 0, room: u32 = 0, p: u32 = 0, index: u32 = 0, mask: u32 = 0, packed: u32 = 0 }

inline fn do_nothing() { }

fn go_panic(message: Str) {
    flush_stdout();
    write_stderr("panic: ");
    write_stderr(HEAP[message.p..message.p + message.n]);
    write_stderr("\n");
    abort("panic");
}

fn out_of_range() { abort("index out of range"); }

inline fn not_nil(id: u32) -> u32 {
    if id == 0 { abort("nil pointer"); }
    return id;
}

// Pointers

fn new_in<T>(arena: T[>..]&, value: T) -> u32 {
    let id = arena.len as! u32;
    arena.push(value);
    return id;
}

inline fn at_in<T>(arena: T[>..]&, id: u32) -> T& { return arena[id]; }

// Give an embedded or boxed field its own element the first time something writes to it.
inline fn box_in<T>(arena: T[>..]&, slot: u32&, zero: T) -> u32 {
    if slot == 0 { slot = new_in(arena, zero); }
    return slot;
}

// Slices. Element 0 of every array is the zero value.

inline fn elem_at(s: Slice, i: i64) -> u32 {
    if CHECKED && (i as! u64) >= s.n { out_of_range(); }
    return s.p + (i as! u32);
}

inline fn elem_at(s: Str, i: i64) -> u32 {
    if CHECKED && (i as! u64) >= s.n { out_of_range(); }
    return s.p + (i as! u32);
}

inline fn in_range(i: i64, n: i64) -> i64 {
    if CHECKED && (i as! u64) >= (n as! u64) { out_of_range(); }
    return i;
}

inline fn len_of(s: Slice) -> i64 { return s.n; }
inline fn len_of(s: Str) -> i64 { return s.n; }
const LOOSE: u32 = 0x80000000;

inline fn room_of(s: Slice) -> u32 { return s.c & 0x7fffffff; }
inline fn cap_of(s: Slice) -> i64 { return room_of(s); }

fn array_new<T>(arena: T[>..]&, n: i64) -> u32 {
    let p = arena.len as! u32;
    add_copies(arena, n, arena[0]);
    return p;
}

// Add n elements with the same value.
fn add_copies<T>(arena: T[>..]&, n: i64, value: T) {
    if n <= 8 {
        for i in 0..n { arena.push(value); }
        return;
    }
    let p = arena.len;
    for i in 0..8 { arena.push(value); }
    var have: i64 = 8;
    while have * 2 <= n {
        arena.append(arena[p..p + have]);
        have *= 2;
    }
    if have < n { arena.append(arena[p..p + n - have]); }
}

// The position of an element of an array that is stored as separate elements, where 0 means all zero.
inline fn array_at(p: u32, i: i64, n: i64) -> u32 {
    if CHECKED && (i as! u64) >= (n as! u64) { out_of_range(); }
    return if p == 0 { 0 } else { p + (i as! u32) };
}

fn array_in<T>(arena: T[>..]&, slot: u32&, n: i64) -> u32 {
    if slot == 0 { slot = array_new(arena, n); }
    return slot;
}

fn array_copy<T>(arena: T[>..]&, p: u32, n: i64) -> u32 {
    if p == 0 { return 0; }
    let r = arena.len as! u32;
    arena.append(arena[p..p + n]);
    return r;
}

fn slice_new<T>(arena: T[>..]&, n: i64, room: i64) -> Slice {
    if n < 0 || room < n { abort("makeslice: len out of range"); }
    return Slice { p: array_new(arena, room), n: n as! u32, c: room as! u32 };
}

fn slice_exact<T>(arena: T[>..]&, n: i64) -> Slice {
    if n == 0 { return Slice {}; }
    return slice_new(arena, n, n);
}

fn slice_of<T>(arena: T[>..]&, values: const T[:]) -> Slice {
    let p = arena.len as! u32;
    arena.append(values);
    return Slice { p: p, n: values.len as! u32, c: values.len as! u32 };
}

fn slice_of_1<T>(arena: T[>..]&, a: T) -> Slice {
    let p = arena.len as! u32;
    arena.push(a);
    return Slice { p: p, n: 1, c: 1 };
}

fn slice_of_2<T>(arena: T[>..]&, a: T, b: T) -> Slice {
    let p = arena.len as! u32;
    arena.push(a);
    arena.push(b);
    return Slice { p: p, n: 2, c: 2 };
}

fn slice_of_3<T>(arena: T[>..]&, a: T, b: T, c: T) -> Slice {
    let p = arena.len as! u32;
    arena.push(a);
    arena.push(b);
    arena.push(c);
    return Slice { p: p, n: 3, c: 3 };
}

fn slice_of_4<T>(arena: T[>..]&, a: T, b: T, c: T, d: T) -> Slice {
    let p = arena.len as! u32;
    arena.push(a);
    arena.push(b);
    arena.push(c);
    arena.push(d);
    return Slice { p: p, n: 4, c: 4 };
}

inline fn slice_at(p: u32, n: i64) -> Slice { return Slice { p: p, n: n as! u32, c: n as! u32 }; }

fn slice_from(s: Slice, lo: i64) -> Slice {
    if CHECKED && (lo as! u64) > s.n { out_of_range(); }
    let k = lo as! u32;
    return Slice { p: s.p + k, n: s.n - k, c: s.c - k };
}

fn slice_part(s: Slice, lo: i64, hi: i64) -> Slice {
    if CHECKED && ((hi as! u64) > room_of(s) || (lo as! u64) > (hi as! u64)) { out_of_range(); }
    let k = lo as! u32;
    return Slice { p: s.p + k, n: (hi as! u32) - k, c: s.c - k };
}

fn slice_limit(s: Slice, lo: i64, hi: i64, limit: i64) -> Slice {
    if CHECKED && ((limit as! u64) > room_of(s) || (hi as! u64) > (limit as! u64) || (lo as! u64) > (hi as! u64)) { out_of_range(); }
    let k = lo as! u32;
    return Slice { p: s.p + k, n: (hi as! u32) - k, c: (limit as! u32) - k };
}

fn append_one<T>(arena: T[>..]&, s: Slice, value: T) -> Slice {
    if s.n == room_of(s) { return append_grown(arena, s, value); }
    arena[s.p + s.n] = value;
    return Slice { p: s.p, n: s.n + 1, c: s.c };
}

// Append the zero value.
fn append_zero<T>(arena: T[>..]&, s: Slice) -> Slice {
    if s.n == room_of(s) { return append_grown(arena, s, arena[0]); }
    arena[s.p + s.n] = arena[0];
    return Slice { p: s.p, n: s.n + 1, c: s.c };
}

// Append to a full slice.
fn append_grown<T>(arena: T[>..]&, s: Slice, value: T) -> Slice {
    let n = s.n;
    if s.c >= LOOSE && s.p + n == arena.len {
        // Nothing follows the slice, so it can grow where it is.
        arena.push(value);
        return Slice { p: s.p, n: n + 1, c: (n + 1) | LOOSE };
    }
    let p = arena.len as! u32;
    if n == 0 {
        arena.push(value);
        return Slice { p: p, n: 1, c: 1 | LOOSE };
    }
    arena.append(arena[s.p..s.p + n]);
    arena.push(value);
    if n > 1 { add_copies(arena, n - 1, arena[0]); }
    return Slice { p: p, n: n + 1, c: (n * 2) | LOOSE };
}

fn append_all<T>(arena: T[>..]&, s: Slice, more: Slice) -> Slice {
    if more.n == 0 { return s; }
    let n = s.n + more.n;
    let room = room_of(s);
    if n > room {
        if s.n == room && s.c >= LOOSE && s.p + room == arena.len {
            arena.append(arena[more.p..more.p + more.n]);
            return Slice { p: s.p, n: n, c: n | LOOSE };
        }
        let p = arena.len as! u32;
        let new_room = max(room * 2, n);
        arena.append(arena[s.p..s.p + s.n]);
        arena.append(arena[more.p..more.p + more.n]);
        add_copies(arena, new_room - n, arena[0]);
        return Slice { p: p, n: n, c: new_room | LOOSE };
    }
    copy_into(arena, Slice { p: s.p + s.n, n: more.n, c: more.n }, more);
    return Slice { p: s.p, n: n, c: s.c };
}

fn copy_into<T>(arena: T[>..]&, to: Slice, from: Slice) -> i64 {
    let n = min(to.n, from.n);
    if to.p <= from.p || from.p + n <= to.p {
        for i in 0..n { arena[to.p + i] = arena[from.p + i]; }
    } else {
        for i in 0..n { arena[to.p + (n - 1 - i)] = arena[from.p + (n - 1 - i)]; }
    }
    return n;
}

fn clear_all<T>(arena: T[>..]&, s: Slice) { for i in 0..s.n { arena[s.p + i] = arena[0]; } }

// Text

inline fn bytes_in(s: Str) -> const u8[:] { return HEAP[s.p..s.p + s.n]; }
inline fn bytes_in(s: Slice) -> const u8[:] { return HEAP[s.p..s.p + s.n]; }

fn text_since(p: i64) -> Str { return Str { p: p as! u32, n: (HEAP.len - p) as! u32 }; }

fn join_text(a: Str, b: Str) -> Str {
    if a.n == 0 { return b; }
    if b.n == 0 { return a; }
    if a.p + a.n == HEAP.len {
        copy_bytes(b.p, b.n);
        return Str { p: a.p, n: a.n + b.n };
    }
    let p = HEAP.len;
    copy_bytes(a.p, a.n);
    copy_bytes(b.p, b.n);
    return text_since(p);
}

fn copy_bytes(p: u32, n: u32) { HEAP.append(HEAP[p..p + n]); }

fn text_from(s: Str, lo: i64) -> Str {
    if CHECKED && (lo as! u64) > s.n { out_of_range(); }
    return Str { p: s.p + (lo as! u32), n: s.n - (lo as! u32) };
}

fn text_part(s: Str, lo: i64, hi: i64) -> Str {
    if CHECKED && ((hi as! u64) > s.n || (lo as! u64) > (hi as! u64)) { out_of_range(); }
    return Str { p: s.p + (lo as! u32), n: (hi as! u32) - (lo as! u32) };
}

inline fn text_at(p: u32, n: i64) -> Str { return Str { p: p, n: n as! u32 }; }

inline fn slice_of_text(s: Str) -> Slice { return Slice { p: s.p, n: s.n, c: s.n }; }

fn bytes_of_text(s: Str) -> Slice {
    let p = HEAP.len as! u32;
    copy_bytes(s.p, s.n);
    return Slice { p: p, n: s.n, c: s.n };
}

fn text_of_bytes(s: Slice) -> Str {
    let p = HEAP.len;
    copy_bytes(s.p, s.n);
    return text_since(p);
}

fn put_rune(r: i64) {
    let c = if r < 0 || r > 0x10ffff || (r >= 0xd800 && r <= 0xdfff) { 0xfffd } else { r };
    if c < 0x80 { HEAP.push(c as! u8); return; }
    if c < 0x800 {
        HEAP.push((0xc0 | (c >> 6)) as! u8);
    } else {
        if c < 0x10000 {
            HEAP.push((0xe0 | (c >> 12)) as! u8);
        } else {
            HEAP.push((0xf0 | (c >> 18)) as! u8);
            HEAP.push((0x80 | ((c >> 12) & 0x3f)) as! u8);
        }
        HEAP.push((0x80 | ((c >> 6) & 0x3f)) as! u8);
    }
    HEAP.push((0x80 | (c & 0x3f)) as! u8);
}

fn text_of_rune(r: i64) -> Str {
    let p = HEAP.len;
    put_rune(r);
    return text_since(p);
}

fn decode_rune(s: Str, i: i64) -> i32, i64 {
    let p = s.p + i;
    let left = s.n - i;
    let a: i64 = HEAP[p];
    if a < 0x80 { return a as! i32, 1; }
    if a < 0xc2 || a > 0xf4 || left < 2 { return 0xfffd, 1; }
    let b: i64 = HEAP[p + 1];
    if a < 0xe0 {
        if (b & 0xc0) != 0x80 { return 0xfffd, 1; }
        return (((a & 0x1f) << 6) | (b & 0x3f)) as! i32, 2;
    }
    if left < 3 { return 0xfffd, 1; }
    let c: i64 = HEAP[p + 2];
    if (b & 0xc0) != 0x80 || (c & 0xc0) != 0x80 { return 0xfffd, 1; }
    if a < 0xf0 {
        if (a == 0xe0 && b < 0xa0) || (a == 0xed && b > 0x9f) { return 0xfffd, 1; }
        return (((a & 0xf) << 12) | ((b & 0x3f) << 6) | (c & 0x3f)) as! i32, 3;
    }
    if left < 4 { return 0xfffd, 1; }
    let d: i64 = HEAP[p + 3];
    if (d & 0xc0) != 0x80 || (a == 0xf0 && b < 0x90) || (a == 0xf4 && b > 0x8f) { return 0xfffd, 1; }
    return (((a & 7) << 18) | ((b & 0x3f) << 12) | ((c & 0x3f) << 6) | (d & 0x3f)) as! i32, 4;
}

fn compare_text(a: Str, b: Str) -> i64 {
    let x: i64 = a.p;
    let y: i64 = b.p;
    let size: i64 = if a.n < b.n { a.n } else { b.n };
    var i: i64 = 0;
    while i + 8 <= size {
        let differ = word_at(x + i) ^ word_at(y + i);
        if differ != 0 {
            i += trailing_zeros(differ) >> 3;
            return if HEAP[x + i] < HEAP[y + i] { -1 } else { 1 };
        }
        i += 8;
    }
    while i < size {
        if HEAP[x + i] != HEAP[y + i] { return if HEAP[x + i] < HEAP[y + i] { -1 } else { 1 }; }
        i += 1;
    }
    return if a.n == b.n { 0 } else if a.n < b.n { -1 } else { 1 };
}

fn compare_bytes(a: Slice, b: Slice) -> i64 { return compare(bytes_in(a), bytes_in(b)); }
fn equal_bytes(a: Slice, b: Slice) -> bool { return bytes_in(a) == bytes_in(b); }

// Marks the highest bit of the bytes in w that are zero. The lowest mark is always right; one above it can be wrong.
inline fn zero_bytes(w: u64) -> u64 { return (w - 0x0101010101010101) & ~w; }

const HIGH_BITS: u64 = 0x8080808080808080;
const EACH_BYTE: u64 = 0x0101010101010101;

fn byte_index(at: u32, n: u32, c: u8) -> i64 {
    let p: i64 = at;
    let size: i64 = n;
    let same = (c as u64) * EACH_BYTE;
    var i: i64 = 0;
    while i + 8 <= size {
        let marks = zero_bytes(word_at(p + i) ^ same) & HIGH_BITS;
        if marks != 0 { return i + (trailing_zeros(marks) >> 3); }
        i += 8;
        // Most answers are near. After 64 bytes, such as in a comment, look at 32 bytes at once.
        if i == 64 {
            while i + 32 <= size {
                let some = zero_bytes(word_at(p + i) ^ same) | zero_bytes(word_at(p + i + 8) ^ same) |
                    zero_bytes(word_at(p + i + 16) ^ same) | zero_bytes(word_at(p + i + 24) ^ same);
                if (some & HIGH_BITS) != 0 { break; }
                i += 32;
            }
        }
    }
    while i < size {
        if HEAP[p + i] == c { return i; }
        i += 1;
    }
    return -1;
}

// How many bytes come before the first that is a, b, c or not ASCII.
fn text_until_3(s: Str, a: u8, b: u8, c: u8) -> i64 {
    let p: i64 = s.p;
    let size: i64 = s.n;
    let a8 = (a as u64) * EACH_BYTE;
    let b8 = (b as u64) * EACH_BYTE;
    let c8 = (c as u64) * EACH_BYTE;
    var i: i64 = 0;
    while i + 8 <= size {
        let w = word_at(p + i);
        let marks = (w | zero_bytes(w ^ a8) | zero_bytes(w ^ b8) | zero_bytes(w ^ c8)) & HIGH_BITS;
        if marks != 0 { return i + (trailing_zeros(marks) >> 3); }
        i += 8;
    }
    while i < size {
        let x = HEAP[p + i];
        if x >= 0x80 || x == a || x == b || x == c { break; }
        i += 1;
    }
    return i;
}

// The index of the first asterisk with a slash after it, or -1.
fn text_comment_end(s: Str) -> i64 {
    let p: i64 = s.p;
    let size: i64 = s.n;
    var i: i64 = 1;
    while i + 8 <= size {
        // Only the lowest mark is sure to be a slash, so go on behind it.
        let marks = zero_bytes(word_at(p + i) ^ 0x2f2f2f2f2f2f2f2f) & HIGH_BITS;
        if marks == 0 { i += 8; continue; }
        i += trailing_zeros(marks) >> 3;
        if HEAP[p + i - 1] == '*' { return i - 1; }
        i += 1;
    }
    while i < size {
        if HEAP[p + i] == '/' && HEAP[p + i - 1] == '*' { return i - 1; }
        i += 1;
    }
    return -1;
}

// The index after the last line break, or 0 if there is none.
fn text_last_line_start(s: Str) -> i64 {
    let p: i64 = s.p;
    var i: i64 = s.n;
    while i >= 8 {
        let w = word_at(p + i - 8);
        let marks = (w | zero_bytes(w ^ 0x0a0a0a0a0a0a0a0a) | zero_bytes(w ^ 0x0d0d0d0d0d0d0d0d)) & HIGH_BITS;
        if marks == 0 { i -= 8; continue; }
        var j: i64 = i;
        while j > i - 8 {
            let b = HEAP[p + j - 1];
            if b == '\n' || b == '\r' { return j; }
            if (b == 0xa8 || b == 0xa9) && j > 2 && HEAP[p + j - 2] == 0x80 && HEAP[p + j - 3] == 0xe2 { return j; }
            j -= 1;
        }
        i -= 8;
    }
    while i > 0 {
        let b = HEAP[p + i - 1];
        if b == '\n' || b == '\r' { return i; }
        if (b == 0xa8 || b == 0xa9) && i > 2 && HEAP[p + i - 2] == 0x80 && HEAP[p + i - 3] == 0xe2 { return i; }
        i -= 1;
    }
    return 0;
}

// How many bytes come before the first that is quote, backslash, or a line break.
fn text_string_end(s: Str, quote: u8) -> i64 {
    let p: i64 = s.p;
    let size: i64 = s.n;
    let q8 = (quote as u64) * EACH_BYTE;
    var i: i64 = 0;
    while i + 8 <= size {
        let w = word_at(p + i);
        let marks = (zero_bytes(w ^ q8) | zero_bytes(w ^ 0x5c5c5c5c5c5c5c5c) |
            zero_bytes(w ^ 0x0a0a0a0a0a0a0a0a) | zero_bytes(w ^ 0x0d0d0d0d0d0d0d0d)) & HIGH_BITS;
        if marks != 0 { return i + (trailing_zeros(marks) >> 3); }
        i += 8;
    }
    while i < size {
        let x = HEAP[p + i];
        if x == quote || x == '\\' || x == '\n' || x == '\r' { break; }
        i += 1;
    }
    return i;
}

// How many ASCII bytes from pos..end come before quote, backslash, line break, or non-ASCII.
fn text_string_end_at(s: Str, pos: i64, end: i64, quote: u8) -> i64 {
    let p: i64 = (s.p as i64) + pos;
    let size: i64 = end - pos;
    let q8 = (quote as u64) * EACH_BYTE;
    var i: i64 = 0;
    while i + 8 <= size {
        let w = word_at(p + i);
        let marks = (w | zero_bytes(w ^ q8) | zero_bytes(w ^ 0x5c5c5c5c5c5c5c5c) |
            zero_bytes(w ^ 0x0a0a0a0a0a0a0a0a) | zero_bytes(w ^ 0x0d0d0d0d0d0d0d0d)) & HIGH_BITS;
        if marks != 0 { return i + (trailing_zeros(marks) >> 3); }
        i += 8;
    }
    while i < size {
        let x = HEAP[p + i];
        if x >= 0x80 || x == quote || x == '\\' || x == '\n' || x == '\r' { break; }
        i += 1;
    }
    return i;
}

// How many ASCII bytes from pos..end come before line break, '@', or non-ASCII.
fn text_line_comment_end_at(s: Str, pos: i64, end: i64) -> i64 {
    let p: i64 = (s.p as i64) + pos;
    let size: i64 = end - pos;
    var i: i64 = 0;
    while i + 8 <= size {
        let w = word_at(p + i);
        let marks = (w | zero_bytes(w ^ 0x0a0a0a0a0a0a0a0a) |
            zero_bytes(w ^ 0x0d0d0d0d0d0d0d0d) | zero_bytes(w ^ 0x4040404040404040)) & HIGH_BITS;
        if marks != 0 { return i + (trailing_zeros(marks) >> 3); }
        i += 8;
    }
    while i < size {
        let x = HEAP[p + i];
        if x >= 0x80 || x == '\n' || x == '\r' || x == '@' { break; }
        i += 1;
    }
    return i;
}

// The same for a line break, a backquote, an opening brace and an at sign.
fn text_until_jsdoc_mark(s: Str) -> i64 {
    let p: i64 = s.p;
    let size: i64 = s.n;
    var i: i64 = 0;
    while i + 8 <= size {
        let w = word_at(p + i);
        let marks = (w | zero_bytes(w ^ 0x0a0a0a0a0a0a0a0a) | zero_bytes(w ^ 0x0d0d0d0d0d0d0d0d) | zero_bytes(w ^ 0x6060606060606060) |
            zero_bytes(w ^ 0x7b7b7b7b7b7b7b7b) | zero_bytes(w ^ 0x4040404040404040)) & HIGH_BITS;
        if marks != 0 { return i + (trailing_zeros(marks) >> 3); }
        i += 8;
    }
    while i < size {
        let x = HEAP[p + i];
        if x >= 0x80 || x == '\n' || x == '\r' || x == '`' || x == '{' || x == '@' { break; }
        i += 1;
    }
    return i;
}

// How many leading space bytes (' ') start s.
inline fn text_skip_spaces(s: Str) -> i64 {
    let p: i64 = s.p;
    let size: i64 = s.n;
    var i: i64 = 0;
    while i + 8 <= size && word_at(p + i) == 0x2020202020202020 { i += 8; }
    while i < size && HEAP[p + i] == ' ' { i += 1; }
    return i;
}

inline fn text_skip_spaces_at(s: Str, pos: i64, end: i64) -> i64 {
    let p: i64 = (s.p as i64) + pos;
    let size: i64 = end - pos;
    var i: i64 = 0;
    while i + 8 <= size && word_at(p + i) == 0x2020202020202020 { i += 8; }
    while i < size && HEAP[p + i] == ' ' { i += 1; }
    return i;
}

// How many bytes come before the first that is not a letter, a digit, an underscore or a dollar sign.
inline fn text_identifier_end(s: Str) -> i64 {
    let p: i64 = s.p;
    let size: i64 = s.n;
    var i: i64 = 0;
    while i + 8 <= size {
        let w = word_at(p + i);
        // Without the highest bit no sum carries into the next byte, so each mark is right.
        let low = w & ~HIGH_BITS;
        let small = low | 0x2020202020202020;
        let letters = (small + 0x1f * EACH_BYTE) & ~(small + 0x05 * EACH_BYTE);
        let digits = (low + 0x50 * EACH_BYTE) & ~(low + 0x46 * EACH_BYTE);
        let others = ((low ^ 0x5f * EACH_BYTE) + 0x7f * EACH_BYTE) & ((low ^ 0x24 * EACH_BYTE) + 0x7f * EACH_BYTE);
        let marks = (w | others & ~(letters | digits)) & HIGH_BITS;
        if marks != 0 { return i + (trailing_zeros(marks) >> 3); }
        i += 8;
    }
    while i < size {
        let x = HEAP[p + i];
        let small = x | 0x20;
        if !(small >= 'a' && small <= 'z' || x >= '0' && x <= '9' || x == '_' || x == '$') { break; }
        i += 1;
    }
    return i;
}

// 0 = ASCII non-identifier (clean end), 1 = ASCII identifier part (A-Z, a-z, 0-9, _, $), 2 = '\\' or >= 0x80 (slow path).
const IDENT_PART: u8[256] = [
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 0, 0, 0, 0, 0, 0,
    0, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1,
    1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 0, 2, 0, 0, 1,
    0, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1,
    1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 0, 0, 0, 0, 0,
    2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2,
    2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2,
    2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2,
    2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2,
    2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2,
    2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2,
    2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2,
    2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2,
];

inline fn text_ident_fast_k(w: u64) -> i64 {
    let small = (w & ~HIGH_BITS) | 0x2020202020202020;
    let marks = (w | ~((small + 0x1f * EACH_BYTE) & ~(small + 0x05 * EACH_BYTE))) & HIGH_BITS;
    if marks != 0 {
        let k = trailing_zeros(marks) >> 3;
        let c = ((w >> ((k << 3) as! u64)) & 0xff) as! u8;
        if IDENT_PART[c] == 0 { return k; }
    }
    return -1;
}

inline fn text_identifier_end_at(s: Str, pos: i64, end: i64) -> i64 {
    let p: i64 = (s.p as i64) + pos;
    let size: i64 = end - pos;
    var i: i64 = 0;
    while i + 8 <= size {
        let w = word_at(p + i);
        let small = (w & ~HIGH_BITS) | 0x2020202020202020;
        let marks = (w | ~((small + 0x1f * EACH_BYTE) & ~(small + 0x05 * EACH_BYTE))) & HIGH_BITS;
        if marks != 0 {
            let k = trailing_zeros(marks) >> 3;
            let c = ((w >> ((k << 3) as! u64)) & 0xff) as! u8;
            let kind = IDENT_PART[c];
            if kind == 0 { return pos + i + k; }
            if kind == 2 { return -1; }
            i += k + 1;
            while i < size {
                let kind2 = IDENT_PART[HEAP[p + i]];
                if kind2 != 1 {
                    if kind2 == 0 { return pos + i; }
                    return -1;
                }
                i += 1;
            }
            return pos + i;
        }
        i += 8;
    }
    while i < size {
        let kind2 = IDENT_PART[HEAP[p + i]];
        if kind2 != 1 {
            if kind2 == 0 { return pos + i; }
            return -1;
        }
        i += 1;
    }
    return pos + i;
}

// The text with small letters if it is ASCII, and whether it is.
fn text_lower_ascii(s: Str) -> Str, bool {
    let size: i64 = s.n;
    var from: i64 = s.p;
    var copied = false;
    var i: i64 = 0;
    while i < size {
        // The capitals of these bytes, each marked in its highest bit.
        var capitals: u64 = 0;
        var width: i64 = 8;
        if i + 8 <= size {
            let w = word_at(from + i);
            if (w & HIGH_BITS) != 0 { return Str {}, false; }
            capitals = (w + 0x3f * EACH_BYTE) & ~(w + 0x25 * EACH_BYTE) & HIGH_BITS;
        } else {
            let x = HEAP[from + i];
            if x >= 0x80 { return Str {}, false; }
            if x >= 'A' && x <= 'Z' { capitals = 0x80; }
            width = 1;
        }
        if capitals != 0 {
            if !copied {
                copied = true;
                from = HEAP.len;
                copy_bytes(s.p, s.n);
            }
            for j in 0..width {
                if (capitals >> (j * 8 + 7) & 1) != 0 { HEAP[from + i + j] |= 0x20; }
            }
        }
        i += width;
    }
    return Str { p: from as! u32, n: s.n }, true;
}

// The index of the first slash that has a slash or a dot after it, or -1.
fn text_slash_before_slash_or_dot(s: Str) -> i64 {
    let p: i64 = s.p;
    let last: i64 = s.n as i64 - 1; // the last byte has nothing after it
    var i: i64 = 0;
    while i + 8 <= last {
        let after = word_at(p + i + 1);
        // A mark above another one can be wrong, so the loop below looks at the bytes themselves.
        let ends = zero_bytes(after ^ 0x2f2f2f2f2f2f2f2f) | zero_bytes(after ^ 0x2e2e2e2e2e2e2e2e);
        let marks = zero_bytes(word_at(p + i) ^ 0x2f2f2f2f2f2f2f2f) & ends & HIGH_BITS;
        if marks != 0 { break; }
        i += 8;
    }
    while i < last {
        if HEAP[p + i] == '/' && (HEAP[p + i + 1] == '/' || HEAP[p + i + 1] == '.') { return i; }
        i += 1;
    }
    return -1;
}

// Whether the text is names with one slash between them, none of which starts with a dot, in plain ASCII without \\ : ? # ^.
fn text_is_plain_relative_path(s: Str) -> bool {
    let p: i64 = s.p;
    let size: i64 = s.n;
    var i: i64 = 0;
    var before: u64 = 0x80; // marks a slash before the next byte
    while i + 8 <= size {
        // In ASCII these marks are exact, because no sum of a byte carries into the next one.
        let word = word_at(p + i);
        if (word & HIGH_BITS) != 0 { return false; }
        let slashes = ascii_marks(word, 0x2f2f2f2f2f2f2f2f);
        let ends = slashes | ascii_marks(word, 0x2e2e2e2e2e2e2e2e);
        let others = ascii_marks(word, 0x5c5c5c5c5c5c5c5c) | ascii_marks(word, 0x3a3a3a3a3a3a3a3a) | ascii_marks(word, 0x3f3f3f3f3f3f3f3f) |
            ascii_marks(word, 0x2323232323232323) | ascii_marks(word, 0x5e5e5e5e5e5e5e5e);
        if ((((slashes << 8) | before) & ends) | others) != 0 { return false; }
        before = slashes >> 56;
        i += 8;
    }
    while i < size {
        let c = HEAP[p + i];
        if c >= 0x80 || (before != 0 && (c == '/' || c == '.')) || c == '\\' || c == ':' || c == '?' || c == '#' || c == '^' { return false; }
        before = if c == '/' { 0x80 } else { 0 };
        i += 1;
    }
    return before == 0;
}

// How many bytes come before the first that is a quote, a backslash, a control character or not ASCII.
fn text_plain_json_string(s: Str) -> i64 {
    let p: i64 = s.p;
    let size: i64 = s.n;
    var i: i64 = 0;
    while i + 8 <= size {
        // The lowest mark is always right.
        let word = word_at(p + i);
        let marks = (zero_bytes(word ^ 0x2222222222222222) | zero_bytes(word ^ 0x5c5c5c5c5c5c5c5c) | (word - 0x2020202020202020) | word) & HIGH_BITS;
        if marks != 0 { return i + (trailing_zeros(marks) >> 3); }
        i += 8;
    }
    while i < size {
        let c = HEAP[p + i];
        if c < ' ' || c >= 0x80 || c == '"' || c == '\\' { break; }
        i += 1;
    }
    return i;
}

// The high bit of each byte of an ASCII word that equals the one in same.
inline fn ascii_marks(w: u64, same: u64) -> u64 { return ~((w ^ same) + 0x7f7f7f7f7f7f7f7f) & HIGH_BITS; }

fn text_index_byte(s: Str, c: u8) -> i64 { return byte_index(s.p, s.n, c); }
fn bytes_index_byte(s: Slice, c: u8) -> i64 { return byte_index(s.p, s.n, c); }

fn text_last_index_byte(s: Str, c: u8) -> i64 {
    var i: i64 = s.n;
    let same = (c as u64) * EACH_BYTE;
    while i >= 8 {
        // The highest mark counts, so none may be wrong, unlike in zero_bytes.
        let other = word_at(s.p as i64 + i - 8) ^ same;
        let marks = ~(((other & ~HIGH_BITS) + ~HIGH_BITS) | other) & HIGH_BITS;
        if marks != 0 { return i - 1 - (leading_zeros(marks) >> 3); }
        i -= 8;
    }
    while i > 0 {
        i -= 1;
        if HEAP[s.p + i] == c { return i; }
    }
    return -1;
}

fn text_count_byte(s: Str, c: u8) -> i64 {
    var n: i64 = 0;
    for i in 0..s.n { if HEAP[s.p + i] == c { n += 1; } }
    return n;
}

fn text_index(s: Str, sub: Str) -> i64 {
    if sub.n == 0 { return 0; }
    if sub.n > s.n { return -1; }
    let first = HEAP[sub.p];
    if sub.n == 1 { return byte_index(s.p, s.n, first); }
    let last_off = sub.n - 1;
    let last = HEAP[sub.p + last_off];
    let starts = s.n - sub.n + 1;
    var i: u32 = 0;
    while i < starts {
        let next = byte_index(s.p + i, starts - i, first);
        if next < 0 { return -1; }
        i += next as! u32;
        if HEAP[s.p + i + last_off] == last && same_bytes(s.p + i, sub.p, sub.n) { return i; }
        i += 1;
    }
    return -1;
}

fn text_has_rune(s: Str, c: i32) -> bool {
    var i: i64 = 0;
    while i < s.n {
        let r, w = decode_rune(s, i);
        if r == c { return true; }
        i += w;
    }
    return false;
}

fn text_index_any(s: Str, chars: Str) -> i64 {
    var i: i64 = 0;
    if chars.n == 2 && HEAP[chars.p] < 0x80 && HEAP[chars.p + 1] < 0x80 {
        while i < s.n {
            i += text_until_3(text_from(s, i), HEAP[chars.p], HEAP[chars.p + 1], HEAP[chars.p + 1]);
            if i == s.n { break; }
            if HEAP[s.p + i] < 0x80 { return i; }
            i += 1;
        }
        return -1;
    }
    while i < s.n {
        let c, w = decode_rune(s, i);
        if text_has_rune(chars, c) { return i; }
        i += w;
    }
    return -1;
}

fn text_trim_left(s: Str, cutset: Str) -> Str {
    var i: i64 = 0;
    while i < s.n {
        let c, w = decode_rune(s, i);
        if !text_has_rune(cutset, c) { break; }
        i += w;
    }
    return text_from(s, i);
}

fn text_has_prefix(s: Str, p: Str) -> bool {
    if s.n < p.n { return false; }
    if p.n == 0 { return true; }
    if HEAP[s.p] != HEAP[p.p] { return false; }
    return same_bytes(s.p, p.p, p.n);
}
fn text_has_suffix(s: Str, p: Str) -> bool {
    if s.n < p.n { return false; }
    if p.n == 0 { return true; }
    if HEAP[s.p + s.n - 1] != HEAP[p.p + p.n - 1] { return false; }
    return same_bytes(s.p + (s.n - p.n), p.p, p.n);
}

// Numbers

inline fn shift_left<T>(x: T, n: u64, width: u64) -> T {
    if n >= width { return x ^ x; }
    return x << (n as! i64);
}

inline fn shift_right<T>(x: T, n: u64, width: u64) -> T {
    if n >= width { return if x < 0 { ~(x ^ x) } else { x ^ x }; }
    return x >> (n as! i64);
}

inline fn rem_of<T>(a: T, b: T) -> T { return rem(a, b); }
inline fn min_of<T>(a: T, b: T) -> T { return if b < a { b } else { a }; }
inline fn max_of<T>(a: T, b: T) -> T { return if a < b { b } else { a }; }
inline fn min_of(a: Str, b: Str) -> Str { return if compare_text(b, a) < 0 { b } else { a }; }
inline fn max_of(a: Str, b: Str) -> Str { return if compare_text(a, b) < 0 { b } else { a }; }
inline fn leading_zeros(x: u64) -> i64 { return if x == 0 { 64 } else { clz(x) }; }
inline fn trailing_zeros(x: u64) -> i64 { return if x == 0 { 64 } else { ctz(x) }; }
inline fn ones_count(x: u64) -> i64 { return popcount(x); }

// Equality and hashing of map keys and interface values

inline fn same_value(a: bool, b: bool) -> bool { return a == b; }
inline fn same_value(a: i8, b: i8) -> bool { return a == b; }
inline fn same_value(a: i16, b: i16) -> bool { return a == b; }
inline fn same_value(a: i32, b: i32) -> bool { return a == b; }
inline fn same_value(a: i64, b: i64) -> bool { return a == b; }
inline fn same_value(a: u8, b: u8) -> bool { return a == b; }
inline fn same_value(a: u16, b: u16) -> bool { return a == b; }
inline fn same_value(a: u32, b: u32) -> bool { return a == b; }
inline fn same_value(a: u64, b: u64) -> bool { return a == b; }
inline fn same_value(a: f64, b: f64) -> bool { return a == b; }
inline fn same_value(a: Unit, b: Unit) -> bool { return true; }
inline fn same_value(a: Str, b: Str) -> bool {
    if a.p == b.p { return a.n == b.n; }
    if a.n != b.n { return false; }
    return same_bytes(a.p, b.p, a.n);
}

inline fn text_same_fast(a: Str, b: Str) -> bool {
    if a.p == b.p { return a.n == b.n; }
    let n: i64 = a.n;
    if n != (b.n as i64) { return false; }
    let x: i64 = a.p;
    let y: i64 = b.p;
    if n <= 16 {
        if n >= 8 { return word_at(x) == word_at(y) && word_at(x + n - 8) == word_at(y + n - 8); }
        if n >= 4 { return half_at(x) == half_at(y) && half_at(x + n - 4) == half_at(y + n - 4); }
        if n == 0 { return true; }
        if HEAP[x] != HEAP[y] { return false; }
        if n == 1 { return true; }
        if HEAP[x + 1] != HEAP[y + 1] { return false; }
        return n == 2 || HEAP[x + 2] == HEAP[y + 2];
    }
    return same_bytes(a.p, b.p, a.n);
}

// Call-free string comparison for <= 16 bytes: returns 1 if equal, 0 if unequal, -1 if len > 16.
inline fn text_same_16(a: Str, b: Str) -> i64 {
    if a.p == b.p { return if a.n == b.n { 1 } else { 0 }; }
    let n: i64 = a.n;
    if n != (b.n as i64) { return 0; }
    if n > 16 { return -1; }
    let x: i64 = a.p;
    let y: i64 = b.p;
    if n >= 8 { return if word_at(x) == word_at(y) && word_at(x + n - 8) == word_at(y + n - 8) { 1 } else { 0 }; }
    if n >= 4 { return if half_at(x) == half_at(y) && half_at(x + n - 4) == half_at(y + n - 4) { 1 } else { 0 }; }
    if n == 0 { return 1; }
    if HEAP[x] != HEAP[y] { return 0; }
    if n == 1 { return 1; }
    if HEAP[x + 1] != HEAP[y + 1] { return 0; }
    return if n == 2 || HEAP[x + 2] == HEAP[y + 2] { 1 } else { 0 };
}

fn same_text(a: Str, b: Str) -> bool {
    if a.p == b.p { return a.n == b.n; }
    if a.n != b.n { return false; }
    return same_bytes(a.p, b.p, a.n);
}

inline fn word_at(p: i64) -> u64 {
    return (HEAP[p] as u64) | (HEAP[p + 1] as u64) << 8 | (HEAP[p + 2] as u64) << 16 | (HEAP[p + 3] as u64) << 24 |
        (HEAP[p + 4] as u64) << 32 | (HEAP[p + 5] as u64) << 40 | (HEAP[p + 6] as u64) << 48 | (HEAP[p + 7] as u64) << 56;
}

inline fn half_at(p: i64) -> u64 {
    return (HEAP[p] as u64) | (HEAP[p + 1] as u64) << 8 | (HEAP[p + 2] as u64) << 16 | (HEAP[p + 3] as u64) << 24;
}

inline fn text_half_at(s: Str, pos: i64) -> u32 { return half_at((s.p as i64) + pos) as! u32; }
inline fn text_word_at(s: Str, pos: i64) -> u64 { return word_at((s.p as i64) + pos); }

fn same_bytes(a: u32, b: u32, n: u32) -> bool {
    let x: i64 = a;
    let y: i64 = b;
    let size: i64 = n;
    if size >= 8 {
        if word_at(x + size - 8) != word_at(y + size - 8) { return false; }
        if word_at(x) != word_at(y) { return false; }
        if size <= 16 { return true; }
        if size <= 32 {
            return word_at(x + 8) == word_at(y + 8) && word_at(x + size - 16) == word_at(y + size - 16);
        }
        var p = x + 8;
        var q = y + 8;
        let end = x + size - 8;
        while p + 16 <= end {
            if ((word_at(p) ^ word_at(q)) | (word_at(p + 8) ^ word_at(q + 8))) != 0 { return false; }
            p += 16;
            q += 16;
        }
        if p < end {
            if word_at(p) != word_at(q) { return false; }
            if p + 8 < end && word_at(p + 8) != word_at(q + 8) { return false; }
        }
        return true;
    }
    if size >= 4 { return half_at(x) == half_at(y) && half_at(x + size - 4) == half_at(y + size - 4); }
    if size == 0 { return true; }
    if HEAP[x] != HEAP[y] { return false; }
    if size == 1 { return true; }
    if HEAP[x + 1] != HEAP[y + 1] { return false; }
    return size == 2 || HEAP[x + 2] == HEAP[y + 2];
}

inline fn mix_hash(h: u64, x: u64) -> u64 {
    let m = (h ^ x) * 0x9e3779b97f4a7c15;
    return m ^ (m >> 32);
}

inline fn hash_value(a: bool) -> u64 { return if a { 1 } else { 2 }; }
inline fn hash_value(a: i8) -> u64 { return mix_hash(0, a as! u64); }
inline fn hash_value(a: i16) -> u64 { return mix_hash(0, a as! u64); }
inline fn hash_value(a: i32) -> u64 { return mix_hash(0, a as! u64); }
inline fn hash_value(a: i64) -> u64 { return mix_hash(0, a as! u64); }
inline fn hash_value(a: u8) -> u64 { return mix_hash(0, a); }
inline fn hash_value(a: u16) -> u64 { return mix_hash(0, a); }
inline fn hash_value(a: u32) -> u64 { return mix_hash(0, a); }
inline fn hash_value(a: u64) -> u64 { return mix_hash(0, a); }
// Most numbers have only zeros in the low bits.
inline fn hash_value(a: f64) -> u64 { return mix_hash(0, mix_hash(0, if a == 0.0 { 0 as u64 } else { bits_of_f64(a) })); }
inline fn hash_value(a: Unit) -> u64 { return 0; }
inline fn hash_value(a: Str) -> u64 { return hash_text(a.p, a.n); }

fn hash_text(at: u32, n: u32) -> u64 {
    let p: i64 = at;
    let size: i64 = n;
    let c0: u64 = 0x9e3779b97f4a7c15;
    let c1: u64 = 0xbf58476d1ce4e5b9;
    if size >= 16 {
        var h0 = (n as u64) * c0;
        var h1 = (n as u64) * c1;
        var cur = p;
        let end = p + size - 16;
        while cur < end {
            h0 = (h0 ^ word_at(cur)) * c0;
            h1 = (h1 ^ word_at(cur + 8)) * c1;
            cur += 16;
        }
        h0 = (h0 ^ word_at(end)) * c0;
        h1 = (h1 ^ word_at(end + 8)) * c1;
        let m = (h0 ^ (h0 >> 32) ^ h1 ^ (h1 >> 32)) * c0;
        return m ^ (m >> 32);
    }
    if size >= 8 {
        let h0 = ((n as u64) ^ word_at(p)) * c0;
        let h1 = (c1 ^ word_at(p + size - 8)) * c1;
        let m = (h0 ^ (h0 >> 32) ^ h1 ^ (h1 >> 32)) * c0;
        return m ^ (m >> 32);
    }
    var last: u64 = 0;
    if size >= 4 {
        last = half_at(p) | half_at(p + size - 4) << 32;
    } else if size > 0 {
        last = (HEAP[p] as u64) | (HEAP[p + (size >> 1)] as u64) << 8 | (HEAP[p + size - 1] as u64) << 16;
    }
    // The last characters are the high bits of the last word. Once more, or they do not change the low bits of the hash.
    let m1 = (((n as u64) * c1) ^ last) * c0;
    let m2 = (m1 ^ (m1 >> 32)) * c0;
    return m2 ^ (m2 >> 32);
}

// The host

fn host_ReadFile(path: Str) -> Str, bool {
    let name = bytes_in(path);
    let p = HEAP.len;
    if !read_file(name, HEAP) { return Str {}, false; }
    return text_since(p), true;
}

fn host_WriteFile(path: Str, data: Str) -> bool { return write_file(bytes_in(path), bytes_in(data)); }
fn host_IsDir(path: Str) -> bool { return is_dir(bytes_in(path)); }
fn host_FileExists(path: Str) -> bool { return file_exists(bytes_in(path)); }
fn host_PathKind(path: Str) -> u8 { return wt_path_kind(bytes_in(path)) as! u8; }
// Makes the missing parents too. A parent outside the granted directories fails, which does not matter if it exists.
fn host_MakeDir(path: Str) -> bool {
    let name = bytes_in(path);
    if make_dir(name) { return true; }
    for i in 1..name.len {
        if name[i] == '/' { make_dir(name[..i]); }
    }
    return make_dir(name);
}

fn host_Stat(path: Str) -> Str, i64, bool {
    var fields: u8[48] = [0; 48];
    if wt_stat(bytes_in(path), fields[0]) != 1 { return Str {}, 0, false; }
    var times: i64[2] = [0; 2];
    for i in 16 { times[i / 8] |= (fields[16 + i] as i64) << (((i % 8) * 8) as! u32); }
    let p = HEAP.len;
    HEAP.append(fields[..]);
    return text_since(p), if times[0] > times[1] { times[0] } else { times[1] }, true;
}

fn host_StatAll(names: Str, starts: Slice) -> Str, bool {
    let p = HEAP.len;
    if starts.n == 0 { return Str {}, true; }
    let z: u8[48] = [0; 48];
    for _ in 0..(starts.n as i64) { HEAP.append(z[..]); }
    if wt_stat_all(bytes_in(names), MEM[starts.p], starts.n as i64, HEAP[p]) != 1 { return Str {}, false; }
    return text_since(p), true;
}

fn host_DeleteFile(path: Str) -> bool { return delete_file(bytes_in(path)); }
fn host_WriteStdout(s: Str) { write_stdout(bytes_in(s)); }
// Writes an integer to stderr for Go's print builtins; signed says how to read the bits.
fn print_integer(bits: u64, signed: bool) {
    var digits: u8[20] = [48 as u8; 20];
    let negative = signed && (bits >> 63) != 0;
    var rest = if negative { ~bits + 1 } else { bits };
    var at: i64 = 20;
    loop {
        at -= 1;
        digits[at] = (48 + rest % 10) as! u8;
        rest = rest / 10;
        if rest == 0 { break; }
    }
    if negative { write_stderr("-"); }
    write_stderr(digits[at..20]);
}

fn host_WriteStderr(s: Str) { write_stderr(bytes_in(s)); }
fn host_Exit(code: i64) { flush_stdout(); exit(code); }
fn host_NowNanos() -> i64 { return time_ns(); }

fn host_Getenv(name: Str) -> Str, bool {
    let p = HEAP.len;
    if !env(bytes_in(name), HEAP) { return Str {}, false; }
    return text_since(p), true;
}

fn host_IsTerminal() -> bool { return is_terminal(1) != 0; }

fn host_Realpath(path: Str) -> Str, bool {
    var out: u8[4096] = [0; 4096];
    let n = realpath(bytes_in(path), out[..]);
    if n <= 0 || n >= out.len { return Str {}, false; }
    let p = HEAP.len;
    HEAP.append(out[..n]);
    return text_since(p), true;
}

fn host_Getwd() -> Str {
    var out: u8[4096] = [0; 4096];
    if getcwd(out[0], out.len) == 0 { return Str {}; }
    let p = HEAP.len;
    for c in out {
        if c == 0 { break; }
        HEAP.push(c);
    }
    return text_since(p);
}

fn host_Snapshot(path: Str) -> bool { flush_stdout(); return wt_snapshot(bytes_in(path)) == 1; }
fn host_SnapshotLight(path: Str) -> bool { flush_stdout(); return wt_snapshot_light(bytes_in(path)) == 1; }

// Flush first: a child would write the parent's pending output again.
fn host_Fork() -> i64 { flush_stdout(); return if NO_FORK { -1 } else { wt_fork() }; }
fn host_ForkForLibrary() -> i64 { flush_stdout(); return wt_fork(); }

fn host_Send(handle: i64, data: Str) -> bool {
    var size: u8[8] = [0; 8];
    for i in 8 { size[i] = ((data.n as i64) >> ((i * 8) as! u32)) as! u8; }
    if data.n > 4096 { return wt_fork_send(handle, size) == 1 && wt_fork_send(handle, bytes_in(data)) == 1; }
    let p = HEAP.len;
    HEAP.append(size);
    HEAP.append(HEAP[data.p..data.p + data.n]);
    return wt_fork_send(handle, HEAP[p..HEAP.len]) == 1;
}

fn host_Receive(handle: i64) -> Str, bool {
    var p = HEAP.len;
    if wt_fork_receive(handle, HEAP, 8) != 1 { return Str {}, false; }
    var size: i64 = 0;
    for i in 8 { size |= (HEAP[p + i] as i64) << ((i * 8) as! u32); }
    p = HEAP.len;
    if wt_fork_receive(handle, HEAP, size) != 1 { return Str {}, false; }
    return text_since(p), true;
}

fn host_ShareWords(count: i64) -> u32 {
    let p = MEM.len;
    MEM.resize(p + count + 0x1000, 0);
    if wt_memory_share(MEM[p..], 4) != 1 { return 0; }
    // The pages that it shares are whole ones.
    return (p + 0x400) as! u32;
}

fn host_StoreText(at: u32, s: Str) {
    let p: i64 = s.p;
    let n: i64 = s.n;
    var i: i64 = 0;
    while i + 4 <= n {
        MEM[at + ((i >> 2) as! u32)] = half_at(p + i) as! u32;
        i += 4;
    }
    if i < n {
        var word: u32 = 0;
        var shift: u32 = 0;
        while i < n {
            word |= (HEAP[p + i] as u32) << shift;
            shift += 8;
            i += 1;
        }
        MEM[at + (((n - 1) >> 2) as! u32)] = word;
    }
}

fn host_LoadText(at: u32, size: i64) -> Str {
    let p = HEAP.len;
    var i: i64 = 0;
    while i + 4 <= size {
        let w = MEM[at + ((i >> 2) as! u32)];
        HEAP.push((w & 0xff) as! u8);
        HEAP.push(((w >> 8) & 0xff) as! u8);
        HEAP.push(((w >> 16) & 0xff) as! u8);
        HEAP.push((w >> 24) as! u8);
        i += 4;
    }
    if i < size {
        var w = MEM[at + ((i >> 2) as! u32)];
        while i < size {
            HEAP.push((w & 0xff) as! u8);
            w >>= 8;
            i += 1;
        }
    }
    return text_since(p);
}

inline fn host_CompareAndSwap(at: u32, old: u32, next: u32) -> u32 {
    // On V8 a single worker owns MEM. Avoid a call to JavaScript for each new link.
    if NO_FORK {
        let held = MEM[at];
        if held == old { MEM[at] = next; }
        return held;
    }
    return wt_word_cas(MEM[at], 1, old as i64, next as i64) as! u32;
}

fn host_Wait(handle: i64) -> i64 { return wt_fork_wait(handle); }

fn host_Processors() -> i64 { return wt_processors(); }

fn host_Detach() -> bool { return wt_fork_detach() == 1; }

fn host_Poll(wait: bool) -> i64 { return wt_fork_poll(if wait { -1 } else { 0 }); }
fn host_OpenLanes(count: i64) -> bool { return !NO_FORK && wt_lanes_open(count) == 1; }
fn host_EnterLane(lane: i64) -> bool {
    if wt_lanes_enter(lane) != 1 { return false; }
    // MEM now ends somewhere else.
    free_word = 0;
    free_end = 0;
    spare_end = 0;
    spare_blocks = 0;
    lane_start = MEM.len;
    common_lane_start = MEM.len;
    my_lane = lane;
    return true;
}
fn host_BeginCommon() {
    in_common = true;
    slice_lock = new_words(64 * 16);
}
fn host_EndCommon() {
    in_common = false;
    let watermark = if spare_end != 0 { end_word } else { free_word };
    if watermark > lane_start { lane_start = watermark; }
}
fn host_PauseCommon() -> i64 {
    let saved = lane_start;
    let watermark = if spare_end != 0 { end_word } else { free_word };
    if watermark > lane_start { lane_start = watermark; }
    in_common = false;
    return saved;
}
fn host_ResumeCommon(saved: i64) {
    lane_start = saved;
    in_common = true;
}
inline fn host_IsCommon() -> bool { return in_common; }
inline fn host_LaneStart() -> u32 { return lane_start as! u32; }
fn host_FillLane(at: u32, count: i64) { wt_lanes_fill(MEM[at..at + count], 4); }
fn host_WarmLane(lane: i64, page: i64) -> bool { return wt_lanes_warm(MEM[1..2], lane, page) == 1; }
fn host_SaveLane(lane: i64) -> bool { return wt_lanes_save(lane) == 1; }
fn host_SettleLanes(count: i64) -> bool { return wt_lanes_settle(count) == 1; }
fn host_RenewLanes(first: i64) -> bool { return wt_lanes_renew(first) == 1; }
inline fn host_Share(pointer: Iface) -> i64 { return ((pointer.tag as i64) << 32) | pointer.id; }
fn host_Shared(number: i64) -> Iface { return Iface { tag: (number >> 32) as! u32, id: (number & 0xffffffff) as! u32 }; }
