// Values in MEM. A pointer is the number of the word where a value starts, and k is the size of an element in words. The
// arrays named X_in_MEM hold nothing themselves: X_in_MEM[p] is the X that starts at word p of MEM. MEM never shrinks and
// new words are zero, which is the zero value of every type.

var MapHead_in_MEM: MapHead[>..] = [];

// The first free word and the end of the zero words after it. They lie at the end of MEM, or in a block that something
// gave back. In that case spare_end is the end of the block, and end_word and end_end are the values for the end of MEM.
var free_word: i64 = 0;
var free_end: i64 = 0;
var spare_end: i64 = 0;
var end_word: i64 = 0;
var end_end: i64 = 0;
// The other blocks that were given back. Each one starts with the position of the next and its own size.
var spare_blocks: u32 = 0;
// Blocks before this word cannot be filled: a process in a lane keeps only what it makes in the lane.
var lane_start: i64 = 0;
var common_lane_start: i64 = 0;
var my_lane: i64 = -1;
var in_common: bool = false; // other processes use what this one makes, see publish
var slice_lock: u32 = 0;

inline fn new_words(n: i64) -> u32 {
    // profile: word_request(n);
    let p = free_word;
    if p + n > free_end { return new_words_grown(n); }
    free_word = p + n;
    return p as! u32;
}

fn new_words_grown(n: i64) -> u32 {
    if spare_end == 0 { return new_words_at_end(n); }
    if n <= 64 {
        loop {
            if clear_spare(n) { let p = free_word; free_word += n; return p as! u32; }
            if spare_blocks == 0 { break; }
            let next = spare_blocks;
            spare_blocks = MEM[next];
            start_spare(next, MEM[next + 1]);
        }
        free_word = end_word;
        free_end = end_end;
        spare_end = 0;
        return new_words_at_end(n);
    }
    // Keep the rest of the block for small values.
    let word = free_word;
    let end = free_end;
    free_word = end_word;
    free_end = end_end;
    let p = new_words_at_end(n);
    end_word = free_word;
    end_end = free_end;
    free_word = word;
    free_end = end;
    return p;
}

fn new_words_at_end(n: i64) -> u32 {
    if free_word + n > free_end {
        if free_end != MEM.len { free_word = MEM.len; }
        loop {
            let want = free_word + n + 0x40000;
            let grown = if my_lane < 0 { 0 } else { wt_lanes_grow(MEM[1..2], want) };
            if V8 && grown == 2 { free_word = MEM.len; continue; } // in another piece of memory, see fork.mjs
            if grown != 1 { MEM.resize(want, 0); }
            break;
        }
        free_end = MEM.len;
        if my_lane >= 0 { wt_lanes_save(my_lane); }
    }
    let p = free_word;
    free_word = p + n;
    return p as! u32;
}

fn start_spare(p: u32, n: u32) {
    free_word = p;
    free_end = p;
    spare_end = p + n;
}

// Make n words free in the block in use, clearing a part of it at a time.
fn clear_spare(n: i64) -> bool {
    if free_word + n > spare_end { return false; }
    let end = min(max(free_word + n, free_end + 1024), spare_end);
    clear_words(free_end as! u32, (end - free_end) as! u32);
    free_end = end;
    return true;
}

// Take the n words after the last value, so that it can grow where it is.
fn extend_words(n: i64) -> bool {
    if free_word + n > free_end {
        if spare_end != 0 { if !clear_spare(n) { return false; } }
        else if free_end != MEM.len { return false; }
        else {
            let want = free_end + n + 0x40000;
            let grown = if my_lane < 0 { 0 } else { wt_lanes_grow(MEM[1..2], want) };
            if V8 && grown == 2 { return false; }
            if grown != 1 { MEM.resize(want, 0); }
            free_end = MEM.len;
            if my_lane >= 0 { wt_lanes_save(my_lane); }
        }
    }
    // profile: word_request(n);
    free_word += n;
    return true;
}

// Give back words that nothing refers to anymore. Small values fill them.
fn give_words(p: u32, n: u32) {
    if n < 64 || p < lane_start || in_common { return; }
    give_own_words(p, n);
}

// Give back words that only this process has ever reached, even during in_common.
fn give_own_words(p: u32, n: u32) {
    if n < 64 || p < lane_start { return; }
    if spare_end == 0 {
        end_word = free_word;
        end_end = free_end;
        start_spare(p, n);
        return;
    }
    MEM[p] = spare_blocks;
    MEM[p + 1] = n;
    spare_blocks = p;
}

fn copy_words(to: u32, from: u32, n: u32) {
    if to <= from || from + n <= to {
        var i: u32 = 0;
        while i + 8 <= n {
            u64_in_MEM[to + i] = u64_in_MEM[from + i];
            u64_in_MEM[to + i + 2] = u64_in_MEM[from + i + 2];
            u64_in_MEM[to + i + 4] = u64_in_MEM[from + i + 4];
            u64_in_MEM[to + i + 6] = u64_in_MEM[from + i + 6];
            i += 8;
        }
        while i + 2 <= n { u64_in_MEM[to + i] = u64_in_MEM[from + i]; i += 2; }
        if i < n { MEM[to + i] = MEM[from + i]; }
    } else {
        var i = n;
        while i > 0 { i -= 1; MEM[to + i] = MEM[from + i]; }
    }
}

fn clear_words(p: u32, n: u32) {
    var i: u32 = 0;
    while i + 8 <= n {
        u64_in_MEM[p + i] = 0;
        u64_in_MEM[p + i + 2] = 0;
        u64_in_MEM[p + i + 4] = 0;
        u64_in_MEM[p + i + 6] = 0;
        i += 8;
    }
    while i + 2 <= n { u64_in_MEM[p + i] = 0; i += 2; }
    if i < n { MEM[p + i] = 0; }
}

inline fn elem_at(s: Slice, i: i64, k: u32) -> u32 {
    if CHECKED && (i as! u64) >= s.n { out_of_range(); }
    return s.p + (i as! u32) * k;
}

inline fn array_at(p: u32, i: i64, n: i64, k: u32) -> u32 {
    if CHECKED && (i as! u64) >= (n as! u64) { out_of_range(); }
    return if p == 0 { 0 } else { p + (i as! u32) * k };
}

fn words_slice_from(s: Slice, lo: i64, k: u32) -> Slice {
    if CHECKED && (lo as! u64) > s.n { out_of_range(); }
    let at = lo as! u32;
    return Slice { p: s.p + at * k, n: s.n - at, c: s.c - at };
}

fn words_slice_part(s: Slice, lo: i64, hi: i64, k: u32) -> Slice {
    if CHECKED && ((hi as! u64) > room_of(s) || (lo as! u64) > (hi as! u64)) { out_of_range(); }
    let at = lo as! u32;
    return Slice { p: s.p + at * k, n: (hi as! u32) - at, c: s.c - at };
}

fn words_slice_limit(s: Slice, lo: i64, hi: i64, limit: i64, k: u32) -> Slice {
    if CHECKED && ((limit as! u64) > room_of(s) || (hi as! u64) > (limit as! u64) || (lo as! u64) > (hi as! u64)) { out_of_range(); }
    let at = lo as! u32;
    return Slice { p: s.p + at * k, n: (hi as! u32) - at, c: (limit as! u32) - at };
}

// Counterparts of the functions on arrays of small values, whose first argument is the array instead of k.

fn words_array_new(k: u32, n: i64) -> u32 { return new_words(n * k); }

fn words_slice_new(k: u32, n: i64, room: i64) -> Slice {
    if n < 0 || room < n { abort("makeslice: len out of range"); }
    return Slice { p: new_words(room * k), n: n as! u32, c: room as! u32 };
}

fn words_slice_exact(k: u32, n: i64) -> Slice {
    if n == 0 { return Slice {}; }
    return words_slice_new(k, n, n);
}

// Make room for one more element, whose words can hold an old value.
fn words_append_room(k: u32, s: Slice) -> Slice {
    if s.n == room_of(s) { return words_append_grown(k, s); }
    return Slice { p: s.p, n: s.n + 1, c: s.c };
}

fn words_append_grown(k: u32, s: Slice) -> Slice {
    let n = s.n;
    if n == 0 { return Slice { p: new_words(k), n: 1, c: 1 | LOOSE }; }
    if s.c >= LOOSE && s.p + n * k == free_word && extend_words(k) {
        return Slice { p: s.p, n: n + 1, c: (n + 1) | LOOSE };
    }
    let p = new_words((n as i64) * 2 * k);
    copy_words(p, s.p, n * k);
    return Slice { p: p, n: n + 1, c: (n * 2) | LOOSE };
}

fn words_append_zero(k: u32, s: Slice) -> Slice {
    let r = words_append_room(k, s);
    clear_words(r.p + s.n * k, k);
    return r;
}

fn words_append_all(k: u32, s: Slice, more: Slice) -> Slice {
    if more.n == 0 { return s; }
    let n = s.n + more.n;
    let room = room_of(s);
    if n <= room {
        copy_words(s.p + s.n * k, more.p, more.n * k);
        return Slice { p: s.p, n: n, c: s.c };
    }
    if s.n == room && s.c >= LOOSE && s.p + room * k == free_word && extend_words((more.n as i64) * k) {
        copy_words(s.p + room * k, more.p, more.n * k);
        return Slice { p: s.p, n: n, c: n | LOOSE };
    }
    let new_room = max(room * 2, n);
    let p = new_words((new_room as i64) * k);
    copy_words(p, s.p, s.n * k);
    copy_words(p + s.n * k, more.p, more.n * k);
    return Slice { p: p, n: n, c: new_room | LOOSE };
}

fn words_copy_into(k: u32, to: Slice, from: Slice) -> i64 {
    let n = min(to.n, from.n);
    copy_words(to.p, from.p, n * k);
    return n;
}

fn words_clear_all(k: u32, s: Slice) { clear_words(s.p, s.n * k); }

// Several processes can use the same memory after host.BeginCommon. What one of them makes is finished before its position
// is stored where the others look, and the first to store wins. Reading takes no lock. This relies on x86 showing the
// stores of a process to the others in their order.
fn lock_word(p: u32) {
    var tries: i64 = 0;
    loop {
        if MEM[p] == 0 && host_CompareAndSwap(p, 0, 1) == 0 { return; }
        tries = wait_again(tries);
    }
}

fn unlock_word(p: u32) { MEM[p] = 0; }

// A map with the lock 2 belongs to one process, see words.Own.
inline fn lock_map(m: u32) { if in_common && MEM[m + 1] != 2 { lock_word(m + 1); } }

inline fn unlock_map(m: u32) { if MEM[m + 1] == 1 { MEM[m + 1] = 0; } }

// Another process has only a few stores to go, unless it has ended.
fn wait_again(tries: i64) -> i64 {
    if tries > 3000000000 { abort("another process holds the memory"); }
    return tries + 1;
}

fn publish(at: u32, value: u32) -> u32 {
    let cur = MEM[at];
    if cur != 0 { return cur; }
    if !in_common {
        MEM[at] = value;
        return value;
    }
    let found = host_CompareAndSwap(at, 0, value);
    return if found != 0 { found } else { value };
}

fn publish_slice(at: u32, value: Slice) -> Slice {
    if value.p != 0 && MEM[at] == 0 {
        let locked = in_common || (slice_lock != 0 && (at as i64) < common_lane_start);
        let lock_at = slice_lock + (((at >> 4) & 63) << 4);
        if locked { lock_word(lock_at); }
        if MEM[at] == 0 {
            // The position is last, because the others look at that.
            MEM[at + 2] = value.c;
            MEM[at + 1] = value.n;
            MEM[at] = value.p;
        }
        if locked { unlock_word(lock_at); }
    }
    return Slice { p: MEM[at], n: MEM[at + 1], c: MEM[at + 2] };
}

fn take(at: u32, value: u32) -> u32 {
    let cur = MEM[at];
    if cur != 0 { return cur; }
    if in_common { return host_CompareAndSwap(at, 0, value); }
    MEM[at] = value;
    return 0;
}

fn or_word(at: u32, bits: u32) {
    let cur0 = MEM[at];
    if (cur0 & bits) == bits { return; }
    if !in_common {
        MEM[at] = cur0 | bits;
        return;
    }
    var cur = cur0;
    loop {
        let prev = host_CompareAndSwap(at, cur, cur | bits);
        if prev == cur || (prev & bits) == bits { return; }
        cur = prev;
    }
}

fn claim(at: u32) -> bool {
    if !in_common { MEM[at] = 1; return true; }
    if MEM[at] != 0 { return false; }
    return host_CompareAndSwap(at, 0, 1) == 0;
}

fn finish(at: u32) { MEM[at] = 2; }

fn await_word(at: u32) {
    if MEM[at] == 2 { return; }
    var tries: i64 = 0;
    while MEM[at] != 2 {
        tries = wait_again(tries);
        if (tries & 63) == 0 && host_CompareAndSwap(at, 2, 2) == 2 { return; }
    }
}

fn await_nonzero(at: u32) -> u32 {
    var cur = MEM[at];
    if cur != 0 { return cur; }
    var tries: i64 = 0;
    while cur == 0 {
        tries = wait_again(tries);
        if (tries & 63) == 0 {
            cur = host_CompareAndSwap(at, 0, 0);
        } else {
            cur = MEM[at];
        }
    }
    return cur;
}

// Maps keep their entries in insertion order. Larger ones add an open-addressed index.

fn map_new(room: i64) -> u32 { return new_words(8); }

inline fn map_size(m: u32) -> i64 { return MapHead_in_MEM[m].count as i64; }

// The low bits of a hash choose the slot and the others are kept in the slot, above the number of the entry.
inline fn map_hash<K>(k: K) -> u32 { return (hash_value(k) as! u32) | 0x80000000; }

fn map_index_entry(at: u32, mask: u32, h: u32, i: u32) {
    let index = at + 2;
    var slot = h & mask;
    while MEM[index + slot] != 0 { slot = (slot + 1) & mask; }
    MEM[index + slot] = (i + 1) | (h & ~mask);
}

// A range over a map. When the map moved its entries together, the range goes on through the entries from before that,
// which stay in memory, and looks up which of them the map still has.
// The lowest bit of packed tells that a range over the map has begun, and the others count the moves.
struct MapRange { i: u32 = 0, p: u32 = 0, used: u32 = 0, packed: u32 = 0 }

inline fn map_range(m: u32) -> MapRange {
    if m == 0 { return MapRange {}; }
    let head .= MapHead_in_MEM[m];
    let used = head.used;
    if used == 0 { return MapRange {}; }
    var packed = head.packed;
    if (packed & 1) == 0 {
        packed |= 1;
        head.packed = packed;
    }
    return MapRange { p: head.p, used: used, packed: packed };
}

fn map_own(m: u32) { MEM[m + 1] = 2; }

fn map_clear(m: u32) {
    if MapHead_in_MEM[m].used == 0 { return; }
    lock_map(m);
    let head = MapHead_in_MEM[m];
    if head.lock == 2 && head.packed & 1 == 0 && head.mask < 8192 {
        // Nobody looks at the entries anymore, so the next ones can have their place.
        if head.mask != 0 { clear_words(head.index + 2, head.mask + 1); }
        MapHead_in_MEM[m].count = 0;
        MapHead_in_MEM[m].used = 0;
        return;
    }
    MapHead_in_MEM[m] = MapHead { lock: head.lock, packed: head.packed };
    unlock_map(m);
}

fn host_ListDir(path: Str) -> Slice, bool {
    var p = HEAP.len;
    if !list_dir(bytes_in(path), HEAP) { return Slice {}, false; }
    var r = Slice {};
    for i in p..HEAP.len {
        if HEAP[i] == '\n' {
            r = append_one(Str_in_MEM, r, Str { p: p as! u32, n: (i - p) as! u32 });
            p = i + 1;
        }
    }
    return r, true;
}

var kinds: u8[262144] = [0; 262144];

fn host_ListKinds(path: Str) -> Slice, bool {
    let size = wt_list_kinds(bytes_in(path), kinds[0], kinds.len);
    if size < 0 { return Slice {}, false; }
    var p = HEAP.len;
    HEAP.append(kinds[..size]);
    var r = Slice {};
    for i in p..HEAP.len {
        if HEAP[i] == '\n' {
            r = append_one(Str_in_MEM, r, Str { p: p as! u32, n: (i - p) as! u32 });
            p = i + 1;
        }
    }
    return r, true;
}

fn host_ListKindsSmall(path: Str) -> Slice, bool {
    let size = wt_list_kinds(bytes_in(path), kinds[0], 16384);
    if size < 0 { return Slice {}, false; }
    var p = HEAP.len;
    HEAP.append(kinds[..size]);
    var r = Slice {};
    for i in p..HEAP.len {
        if HEAP[i] == '\n' {
            r = append_one(Str_in_MEM, r, Str { p: p as! u32, n: (i - p) as! u32 });
            p = i + 1;
        }
    }
    return r, true;
}

fn host_ListKindsProbe(path: Str) -> Slice, i64 {
    let size = wt_list_kinds(bytes_in(path), kinds[0], 16384);
    if size < 0 {
        if wt_path_kind(bytes_in(path)) != 100 { return Slice {}, 0; }
        return Slice {}, -1;
    }
    var p = HEAP.len;
    HEAP.append(kinds[..size]);
    var r = Slice {};
    for i in p..HEAP.len {
        if HEAP[i] == '\n' {
            r = append_one(Str_in_MEM, r, Str { p: p as! u32, n: (i - p) as! u32 });
            p = i + 1;
        }
    }
    return r, 1;
}

fn host_Args() -> Slice {
    var r = Slice {};
    for i in 1..arg_count() {
        let p = HEAP.len;
        arg(i, HEAP);
        r = append_one(Str_in_MEM, r, text_since(p));
    }
    return r;
}
