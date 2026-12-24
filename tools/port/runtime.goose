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
extern fn wt_stat(path: const u8[:], out: u8&) -> i32 = "wt_stat"; // out has 48 bytes
extern fn is_terminal(fd: i64) -> i32 = "gs_os_is_terminal";
extern fn wt_fork() -> i64 = "wt_fork";
extern fn wt_fork_send(handle: i64, data: const u8[:]) -> i32 = "wt_fork_send";
extern fn wt_fork_receive(handle: i64, output: u8[>..]&, size: i64) -> i32 = "wt_fork_receive";
extern fn wt_fork_wait(handle: i64) -> i64 = "wt_fork_wait";
extern fn wt_fork_detach() -> i32 = "wt_fork_detach";
extern fn wt_fork_poll(timeout: i64) -> i64 = "wt_fork_poll";
extern fn wt_lanes_open(count: i64) -> i32 = "wt_lanes_open";
extern fn wt_lanes_enter(lane: i64) -> i32 = "wt_lanes_enter";
extern fn wt_lanes_save(lane: i64) -> i32 = "wt_lanes_save";
extern fn wt_lanes_close() -> i32 = "wt_lanes_close";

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
struct MapHead { count: i64 = 0, used: u32 = 0, room: u32 = 0, p: u32 = 0, index: u32 = 0, mask: u32 = 0, packed: u32 = 0 }
var Map_heads: MapHead[>..] = [MapHead {}];
var Map_index: u32[>..] = [0];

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

fn index_put(index: u32[>..]&, id: u32, record: u32) {
    if index.len <= id { add_copies(index, id + 1 - index.len, 0 as u32); }
    index[id] = record;
}

// Slices. Element 0 of every array is the zero value.

inline fn elem_at(s: Slice, i: i64) -> u32 {
    if (i as! u64) >= s.n { out_of_range(); }
    return s.p + (i as! u32);
}

inline fn elem_at(s: Str, i: i64) -> u32 {
    if (i as! u64) >= s.n { out_of_range(); }
    return s.p + (i as! u32);
}

inline fn in_range(i: i64, n: i64) -> i64 {
    if (i as! u64) >= (n as! u64) { out_of_range(); }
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
    if (i as! u64) >= (n as! u64) { out_of_range(); }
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

inline fn slice_at(p: u32, n: i64) -> Slice { return Slice { p: p, n: n as! u32, c: n as! u32 }; }

fn slice_from(s: Slice, lo: i64) -> Slice {
    if (lo as! u64) > s.n { out_of_range(); }
    let k = lo as! u32;
    return Slice { p: s.p + k, n: s.n - k, c: s.c - k };
}

fn slice_part(s: Slice, lo: i64, hi: i64) -> Slice {
    if (hi as! u64) > room_of(s) || (lo as! u64) > (hi as! u64) { out_of_range(); }
    let k = lo as! u32;
    return Slice { p: s.p + k, n: (hi as! u32) - k, c: s.c - k };
}

fn slice_limit(s: Slice, lo: i64, hi: i64, limit: i64) -> Slice {
    if (limit as! u64) > room_of(s) || (hi as! u64) > (limit as! u64) || (lo as! u64) > (hi as! u64) { out_of_range(); }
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
    if (lo as! u64) > s.n { out_of_range(); }
    return Str { p: s.p + (lo as! u32), n: s.n - (lo as! u32) };
}

fn text_part(s: Str, lo: i64, hi: i64) -> Str {
    if (hi as! u64) > s.n || (lo as! u64) > (hi as! u64) { out_of_range(); }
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

fn text_of_runes(arena: i32[>..]&, s: Slice) -> Str {
    let p = HEAP.len;
    for i in 0..s.n { put_rune(arena[s.p + i]); }
    return text_since(p);
}

fn runes_of_text(arena: i32[>..]&, s: Str) -> Slice {
    let p = arena.len as! u32;
    var i: i64 = 0;
    while i < s.n {
        let r, w = decode_rune(s, i);
        arena.push(r);
        i += w;
    }
    let n = (arena.len as! u32) - p;
    return Slice { p: p, n: n, c: n };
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

fn compare_text(a: Str, b: Str) -> i64 { return compare(bytes_in(a), bytes_in(b)); }
fn compare_bytes(a: Slice, b: Slice) -> i64 { return compare(bytes_in(a), bytes_in(b)); }
fn equal_bytes(a: Slice, b: Slice) -> bool { return bytes_in(a) == bytes_in(b); }

fn byte_index(p: u32, n: u32, c: u8) -> i64 {
    for i in 0..n { if HEAP[p + i] == c { return i; } }
    return -1;
}

fn text_index_byte(s: Str, c: u8) -> i64 { return byte_index(s.p, s.n, c); }
fn bytes_index_byte(s: Slice, c: u8) -> i64 { return byte_index(s.p, s.n, c); }

fn text_last_index_byte(s: Str, c: u8) -> i64 {
    var i: i64 = s.n;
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
    for i in 0..(s.n - sub.n + 1) {
        if HEAP[s.p + i] == first && HEAP[s.p + i..s.p + i + sub.n] == bytes_in(sub) { return i; }
    }
    return -1;
}

fn text_has_prefix(s: Str, p: Str) -> bool { return s.n >= p.n && HEAP[s.p..s.p + p.n] == bytes_in(p); }
fn text_has_suffix(s: Str, p: Str) -> bool {
    return s.n >= p.n && HEAP[s.p + (s.n - p.n)..s.p + s.n] == bytes_in(p);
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
inline fn same_value(a: Str, b: Str) -> bool { return a.n == b.n && (a.p == b.p || same_bytes(a.p, b.p, a.n)); }

fn same_text(a: Str, b: Str) -> bool { return a.n == b.n && (a.p == b.p || same_bytes(a.p, b.p, a.n)); }

inline fn word_at(p: i64) -> u64 {
    let c = HEAP[p..p + 8];
    return (c[0] as u64) | (c[1] as u64) << 8 | (c[2] as u64) << 16 | (c[3] as u64) << 24 |
        (c[4] as u64) << 32 | (c[5] as u64) << 40 | (c[6] as u64) << 48 | (c[7] as u64) << 56;
}

inline fn half_at(p: i64) -> u64 {
    let c = HEAP[p..p + 4];
    return (c[0] as u64) | (c[1] as u64) << 8 | (c[2] as u64) << 16 | (c[3] as u64) << 24;
}

fn same_bytes(a: u32, b: u32, n: u32) -> bool {
    let x: i64 = a;
    let y: i64 = b;
    let size: i64 = n;
    if size >= 8 {
        var i: i64 = 0;
        while i < size - 8 {
            if word_at(x + i) != word_at(y + i) { return false; }
            i += 8;
        }
        return word_at(x + size - 8) == word_at(y + size - 8);
    }
    if size >= 4 { return half_at(x) == half_at(y) && half_at(x + size - 4) == half_at(y + size - 4); }
    for i in 0..size { if HEAP[x + i] != HEAP[y + i] { return false; } }
    return true;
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
inline fn hash_value(a: f64) -> u64 { return mix_hash(0, if a == 0.0 { 0 as u64 } else { bits_of_f64(a) }); }
inline fn hash_value(a: Unit) -> u64 { return 0; }
inline fn hash_value(a: Str) -> u64 { return hash_text(a.p, a.n); }

fn hash_text(at: u32, n: u32) -> u64 {
    let p: i64 = at;
    let size: i64 = n;
    var h = (n as u64) * 0x9e3779b97f4a7c15;
    var last: u64 = 0;
    if size >= 8 {
        var i: i64 = 0;
        while i < size - 8 {
            h = mix_hash(h, word_at(p + i));
            i += 8;
        }
        last = word_at(p + size - 8);
    } else if size >= 4 {
        last = half_at(p) | half_at(p + size - 4) << 32;
    } else if size > 0 {
        last = (HEAP[p] as u64) | (HEAP[p + (size >> 1)] as u64) << 8 | (HEAP[p + size - 1] as u64) << 16;
    }
    h = mix_hash(h, last) * 0xbf58476d1ce4e5b9;
    return h ^ (h >> 32);
}

// Maps keep their entries in insertion order. Larger ones add an open-addressed index.

fn map_new(room: i64) -> u32 {
    let id = Map_heads.len as! u32;
    Map_heads.push(MapHead {});
    return id;
}

inline fn map_size(m: u32) -> i64 { return Map_heads[m].count; }

// The low bits of a hash choose the slot and the others are kept in the slot, above the number of the entry.
inline fn map_hash<K>(k: K) -> u32 { return (hash_value(k) as! u32) | 0x80000000; }

fn map_find<K, V>(entries: Entry<K, V>[>..]&, m: u32, k: K) -> u32 {
    let head .= Map_heads[m];
    let p = head.p;
    let mask = head.mask;
    if mask == 0 {
        for at in p..p + head.used {
            if entries[at].hash != 0 && same_value(entries[at].k, k) { return at; }
        }
        return 0;
    }
    return map_find_hash(entries, p, head.index, mask, map_hash(k), k);
}

fn map_find_hash<K, V>(entries: Entry<K, V>[>..]&, p: u32, index: u32, mask: u32, h: u32, k: K) -> u32 {
    var slot = h & mask;
    loop {
        let i = Map_index[index + slot];
        if ((i ^ h) & ~mask) == 0 {
            let at = p + (i & mask) - 1;
            if entries[at].hash == h && same_value(entries[at].k, k) { return at; }
        } else if i == 0 { return 0; }
        slot = (slot + 1) & mask;
    }
    return 0;
}

fn map_index_entry(m: u32, h: u32, i: u32) {
    let head .= Map_heads[m];
    var slot = h & head.mask;
    while Map_index[head.index + slot] != 0 { slot = (slot + 1) & head.mask; }
    Map_index[head.index + slot] = (i + 1) | (h & ~head.mask);
}

fn map_grow<K, V>(entries: Entry<K, V>[>..]&, m: u32) {
    let old = Map_heads[m];
    let head .= Map_heads[m];
    head.room = if old.count * 2 < old.used { old.room } else if old.room == 0 { 4 } else { old.room * 2 };
    if old.p != 0 && old.p + old.room == entries.len && old.count == old.used {
        for i in old.room..head.room { entries.push(Entry<K, V> { k: entries[0].k, v: entries[0].v }); }
    } else {
        head.p = entries.len as! u32;
        head.used = 0;
        if old.count * 2 < old.used { head.packed += 1; }
        for i in 0..old.used {
            // Keep the positions of deleted entries unless most are gone. See map_next.
            if entries[old.p + i].hash != 0 || old.count * 2 >= old.used {
                entries.push(entries[old.p + i]);
                head.used += 1;
            }
        }
        for i in head.used..head.room { entries.push(Entry<K, V> { k: entries[0].k, v: entries[0].v }); }
    }
    if head.room > 8 {
        var size: u32 = 32;
        while size < head.room * 2 { size *= 2; }
        head.index = Map_index.len as! u32;
        head.mask = size - 1;
        for i in 0..size { Map_index.push(0); }
        for i in 0..head.used {
            var h = entries[head.p + i].hash;
            if h == 0 { continue; }
            if old.mask == 0 {
                h = map_hash(entries[head.p + i].k);
                entries[head.p + i].hash = h;
            }
            map_index_entry(m, h, i as! u32);
        }
    }
}

fn map_put<K, V>(entries: Entry<K, V>[>..]&, m: u32, k: K, v: V) {
    if m == 0 { abort("assignment to entry in nil map"); }
    var h: u32 = 1;
    let mask = Map_heads[m].mask;
    if mask != 0 { h = map_hash(k); }
    let at = if mask != 0 { map_find_hash(entries, Map_heads[m].p, Map_heads[m].index, mask, h, k) } else { map_find(entries, m, k) };
    if at != 0 { entries[at].v = v; return; }
    if Map_heads[m].used == Map_heads[m].room {
        map_grow(entries, m);
        if mask == 0 && Map_heads[m].mask != 0 { h = map_hash(k); }
    }
    let head .= Map_heads[m];
    entries[head.p + head.used] = Entry<K, V> { k: k, v: v, hash: h };
    if head.mask != 0 { map_index_entry(m, h, head.used); }
    head.used += 1;
    head.count += 1;
}

fn map_delete<K, V>(entries: Entry<K, V>[>..]&, m: u32, k: K) {
    let at = map_find(entries, m, k);
    if at == 0 { return; }
    entries[at].hash = 0;
    entries[at].v = entries[0].v;
    Map_heads[m].count -= 1;
}

// A range over a map. When the map moved its entries together, the range goes on through the entries from before that,
// which stay in memory, and looks up which of them the map still has.
struct MapRange { i: u32 = 0, p: u32 = 0, used: u32 = 0, packed: u32 = 0 }

fn map_range(m: u32) -> MapRange { return MapRange { p: Map_heads[m].p, used: Map_heads[m].used, packed: Map_heads[m].packed }; }

// Returns the position of the next entry, or 0 at the end.
fn map_next<K, V>(entries: Entry<K, V>[>..]&, m: u32, r: MapRange&) -> u32 {
    let head = Map_heads[m];
    if head.packed == r.packed { r.p = head.p; r.used = head.used; }
    while r.i < r.used {
        let at = r.p + r.i;
        r.i += 1;
        if entries[at].hash == 0 { continue; }
        if head.packed == r.packed { return at; }
        let now = map_find(entries, m, entries[at].k);
        if now != 0 { return now; }
    }
    return 0;
}

fn map_clear<K, V>(entries: Entry<K, V>[>..]&, m: u32) { Map_heads[m] = MapHead { packed: Map_heads[m].packed }; }

fn map_clone<K, V>(entries: Entry<K, V>[>..]&, m: u32) -> u32 {
    if m == 0 { return 0; }
    let r = map_new(0);
    for i in 0..Map_heads[m].used {
        let at = Map_heads[m].p + i;
        if entries[at].hash != 0 { map_put(entries, r, entries[at].k, entries[at].v); }
    }
    return r;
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

fn host_ListDir(names: Str[>..]&, path: Str) -> Slice, bool {
    var p = HEAP.len;
    if !list_dir(bytes_in(path), HEAP) { return Slice {}, false; }
    let first = names.len as! u32;
    for i in p..HEAP.len {
        if HEAP[i] == '\n' {
            names.push(Str { p: p as! u32, n: (i - p) as! u32 });
            p = i + 1;
        }
    }
    let n = (names.len as! u32) - first;
    return Slice { p: first, n: n, c: n }, true;
}

fn host_Args(names: Str[>..]&) -> Slice {
    let first = names.len as! u32;
    for i in 1..arg_count() {
        let p = HEAP.len;
        arg(i, HEAP);
        names.push(text_since(p));
    }
    let n = (names.len as! u32) - first;
    return Slice { p: first, n: n, c: n };
}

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

// Flush first: a child would write the parent's pending output again.
fn host_Fork() -> i64 { flush_stdout(); return wt_fork(); }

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

fn host_Wait(handle: i64) -> i64 { return wt_fork_wait(handle); }

fn host_Detach() -> bool { return wt_fork_detach() == 1; }

fn host_Poll(wait: bool) -> i64 { return wt_fork_poll(if wait { -1 } else { 0 }); }
fn host_OpenLanes(count: i64) -> bool { return wt_lanes_open(count) == 1; }
fn host_EnterLane(lane: i64) -> bool { return wt_lanes_enter(lane) == 1; }
fn host_SaveLane(lane: i64) -> bool { return wt_lanes_save(lane) == 1; }
fn host_CloseLanes() -> bool { return wt_lanes_close() == 1; }
fn host_Share(pointer: Iface) -> i64 { return ((pointer.tag as i64) << 32) | pointer.id; }
fn host_Shared(number: i64) -> Iface { return Iface { tag: (number >> 32) as! u32, id: (number & 0xffffffff) as! u32 }; }
