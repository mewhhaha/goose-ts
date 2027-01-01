// Functions that the translator copies for each type whose values are in MEM. WORDS stands for the size of an element.

fn append_one<T>(arena: T[>..]&, s: Slice, value: T) -> Slice {
    if s.n == room_of(s) {
        let r = words_append_grown(WORDS, s);
        arena[r.p + s.n * WORDS] = value;
        return r;
    }
    arena[s.p + s.n * WORDS] = value;
    return Slice { p: s.p, n: s.n + 1, c: s.c };
}

fn slice_of<T>(arena: T[>..]&, values: const T[:]) -> Slice {
    let p = new_words(values.len * WORDS);
    for i in 0..values.len { arena[p + i * WORDS] = values[i]; }
    return Slice { p: p, n: values.len as! u32, c: values.len as! u32 };
}

fn slice_of_1<T>(arena: T[>..]&, a: T) -> Slice {
    let p = new_words(WORDS);
    arena[p] = a;
    return Slice { p: p, n: 1, c: 1 };
}

fn slice_of_2<T>(arena: T[>..]&, a: T, b: T) -> Slice {
    let p = new_words(WORDS * 2);
    arena[p] = a;
    arena[p + WORDS] = b;
    return Slice { p: p, n: 2, c: 2 };
}

fn slice_of_3<T>(arena: T[>..]&, a: T, b: T, c: T) -> Slice {
    let p = new_words(WORDS * 3);
    arena[p] = a;
    arena[p + WORDS] = b;
    arena[p + WORDS * 2] = c;
    return Slice { p: p, n: 3, c: 3 };
}

fn slice_of_4<T>(arena: T[>..]&, a: T, b: T, c: T, d: T) -> Slice {
    let p = new_words(WORDS * 4);
    arena[p] = a;
    arena[p + WORDS] = b;
    arena[p + WORDS * 2] = c;
    arena[p + WORDS * 3] = d;
    return Slice { p: p, n: 4, c: 4 };
}

fn text_of_runes(arena: i32[>..]&, s: Slice) -> Str {
    let p = HEAP.len;
    for i in 0..s.n { put_rune(arena[s.p + i]); }
    return text_since(p);
}

fn runes_of_text(arena: i32[>..]&, s: Str) -> Slice {
    var r = Slice {};
    var i: i64 = 0;
    while i < s.n {
        let c, w = decode_rune(s, i);
        r = append_one(arena, r, c);
        i += w;
    }
    return r;
}

// The index starts with its mask and the position of the entries, so that another process that finds it has all three.
fn map_find<K, V>(entries: Entry<K, V>[>..]&, m: u32, k: K) -> u32 {
    let head .= MapHead_in_MEM[m];
    let index = head.index;
    if index == 0 {
        let used = head.used;
        var at = head.p;
        let end = at + used * WORDS;
        while at < end {
            if entries[at].hash != 0 && same_value(entries[at].k, k) { return at; }
            at += WORDS;
        }
        return 0;
    }
    return map_find_hash(entries, index, map_hash(k), k);
}

fn map_find_hash<K, V>(entries: Entry<K, V>[>..]&, index: u32, h: u32, k: K) -> u32 {
    let mask = MEM[index];
    let p = MEM[index + 1];
    let inv = ~mask;
    var slot = h & mask;
    loop {
        let i = MEM[index + 2 + slot];
        if i == 0 { return 0; }
        if ((i ^ h) & inv) == 0 {
            let at = p + ((i & mask) - 1) * WORDS;
            if entries[at].hash == h && same_value(entries[at].k, k) { return at; }
        }
        slot = (slot + 1) & mask;
    }
    return 0;
}

fn map_find_str<K, V>(entries: Entry<K, V>[>..]&, m: u32, k: K) -> u32 {
    let head .= MapHead_in_MEM[m];
    let index = head.index;
    if index == 0 {
        let used = head.used;
        var at = head.p;
        let end = at + used * WORDS;
        let n: i64 = k.n;
        if n > 16 { return map_find_str_long(entries, at, end, k); }
        let y: i64 = k.p;
        while at < end {
            if entries[at].hash != 0 {
                let a = entries[at].k;
                if a.n == k.n {
                    let x: i64 = a.p;
                    if x == y { return at; }
                    if n >= 8 {
                        if word_at(x) == word_at(y) && word_at(x + n - 8) == word_at(y + n - 8) { return at; }
                    } else if n >= 4 {
                        if half_at(x) == half_at(y) && half_at(x + n - 4) == half_at(y + n - 4) { return at; }
                    } else if n == 0 || (HEAP[x] == HEAP[y] && (n == 1 || (HEAP[x + 1] == HEAP[y + 1] && (n == 2 || HEAP[x + 2] == HEAP[y + 2])))) {
                        return at;
                    }
                }
            }
            at += WORDS;
        }
        return 0;
    }
    return map_find_hash(entries, index, map_hash(k), k);
}

fn map_find_str_long<K, V>(entries: Entry<K, V>[>..]&, at0: u32, end: u32, k: K) -> u32 {
    var at = at0;
    while at < end {
        if entries[at].hash != 0 {
            let a = entries[at].k;
            if a.n == k.n && (a.p == k.p || same_bytes(a.p, k.p, a.n)) { return at; }
        }
        at += WORDS;
    }
    return 0;
}

fn map_find_hash_str<K, V>(entries: Entry<K, V>[>..]&, index: u32, h: u32, k: K) -> u32 {
    let mask = MEM[index];
    let i = MEM[index + 2 + (h & mask)];
    if i == 0 { return 0; }
    if ((i ^ h) & ~mask) == 0 {
        let at = MEM[index + 1] + ((i & mask) - 1) * WORDS;
        if entries[at].hash == h {
            let a = entries[at].k;
            if a.p == k.p && a.n == k.n { return at; }
            let n: i64 = a.n;
            if n == (k.n as i64) {
                if n <= 16 {
                    let x: i64 = a.p;
                    let y: i64 = k.p;
                    if n >= 8 {
                        if word_at(x) == word_at(y) && word_at(x + n - 8) == word_at(y + n - 8) { return at; }
                    } else if n >= 4 {
                        if half_at(x) == half_at(y) && half_at(x + n - 4) == half_at(y + n - 4) { return at; }
                    } else if n == 0 || (HEAP[x] == HEAP[y] && (n == 1 || (HEAP[x + 1] == HEAP[y + 1] && (n == 2 || HEAP[x + 2] == HEAP[y + 2])))) {
                        return at;
                    }
                } else {
                    return map_find_hash_long(entries, index, h, k, at);
                }
            }
        }
    }
    return map_find_hash_slow(entries, index, h, k);
}

fn map_find_hash_long<K, V>(entries: Entry<K, V>[>..]&, index: u32, h: u32, k: K, at: u32) -> u32 {
    if same_bytes(entries[at].k.p, k.p, k.n) { return at; }
    return map_find_hash_slow(entries, index, h, k);
}

fn map_find_hash_slow<K, V>(entries: Entry<K, V>[>..]&, index: u32, h: u32, k: K) -> u32 {
    let mask = MEM[index];
    let p = MEM[index + 1];
    let inv = ~mask;
    var slot = (h + 1) & mask;
    loop {
        let i = MEM[index + 2 + slot];
        if i == 0 { return 0; }
        if ((i ^ h) & inv) == 0 {
            let at = p + ((i & mask) - 1) * WORDS;
            if entries[at].hash == h && same_value(entries[at].k, k) { return at; }
        }
        slot = (slot + 1) & mask;
    }
    return 0;
}

fn map_grow<K, V>(entries: Entry<K, V>[>..]&, m: u32, least: u32) {
    let old = MapHead_in_MEM[m];
    let head .= MapHead_in_MEM[m];
    // The others wait while a common map grows, so that happens less often.
    let factor: u32 = if in_common && old.room >= 1024 { 4 } else { 2 };
    let room = max(least, if old.count * 2 < old.used { old.room } else if old.room == 0 { 4 } else { old.room * factor });
    var p = old.p;
    var used = old.used;
    if old.p != 0 && old.p + old.room * WORDS == free_word && old.count == old.used && extend_words(((room - old.room) as i64) * WORDS) {
    } else {
        p = new_words((room as i64) * WORDS);
        if old.count * 2 < old.used {
            used = 0;
            head.packed += 2;
            for i in 0..old.used {
                if entries[old.p + i * WORDS].hash != 0 {
                    entries[p + used * WORDS] = entries[old.p + i * WORDS];
                    used += 1;
                }
            }
        } else {
            // Keep the positions of deleted entries. See map_next.
            copy_words(p, old.p, old.used * WORDS);
        }
    }
    if room > 8 {
        var size: u32 = 32;
        while size < room * 2 { size *= 2; }
        let index = new_words(size + 2);
        let mask = size - 1;
        MEM[index] = mask;
        MEM[index + 1] = p;
        for i in 0..used {
            let at = p + i * WORDS;
            var h = entries[at].hash;
            if h == 0 { continue; }
            if old.mask == 0 {
                h = map_hash(entries[at].k);
                entries[at].hash = h;
            }
            map_index_entry(index, mask, h, i as! u32);
        }
        head.index = index;
        head.mask = mask;
        if old.mask != 0 {
            if old.lock == 2 { give_own_words(old.index, old.mask + 3); } else { give_words(old.index, old.mask + 3); }
        }
    }
    head.p = p;
    head.used = used;
    head.room = room;
    if p != old.p && old.packed & 1 == 0 {
        if old.lock == 2 { give_own_words(old.p, old.room * WORDS); } else { give_words(old.p, old.room * WORDS); }
    }
}

// Makes room for as many entries, a power of two, in a map that no other process uses yet.
fn map_reserve<K, V>(entries: Entry<K, V>[>..]&, m: u32, room: u32) {
    if MapHead_in_MEM[m].room < room { map_grow(entries, m, room); }
}

// Adds an entry unless there is one, and returns the position of that or 0. The caller unlocks the map.
fn map_add<K, V>(entries: Entry<K, V>[>..]&, m: u32, k: K, v: V) -> u32 {
    if m == 0 { abort("assignment to entry in nil map"); }
    let head .= MapHead_in_MEM[m];
    let shared = in_common && head.lock != 2;
    var h: u32 = if head.mask != 0 { map_hash(k) } else { 1 };
    if shared {
        if h != 1 { map_find_hash(entries, head.index, h, k); } // so that the memory is near while others wait
        lock_word(m + 1);
    }
    let mask = head.mask;
    if mask != 0 && h == 1 { h = map_hash(k); }
    let at = if mask != 0 { map_find_hash(entries, head.index, h, k) } else { map_find(entries, m, k) };
    if at != 0 { return at; }
    if head.used == head.room {
        return map_add_grow_slow(entries, m, k, v, h, mask);
    }
    entries[head.p + head.used * WORDS] = Entry<K, V> { k: k, v: v, hash: h };
    if head.mask != 0 { map_index_entry(head.index, head.mask, h, head.used); }
    head.used += 1;
    head.count += 1;
    return 0;
}

fn map_add_grow_slow<K, V>(entries: Entry<K, V>[>..]&, m: u32, k: K, v: V, h0: u32, old_mask: u32) -> u32 {
    let head .= MapHead_in_MEM[m];
    map_grow(entries, m, 0);
    var h = h0;
    if old_mask == 0 && head.mask != 0 { h = map_hash(k); }
    entries[head.p + head.used * WORDS] = Entry<K, V> { k: k, v: v, hash: h };
    if head.mask != 0 { map_index_entry(head.index, head.mask, h, head.used); }
    head.used += 1;
    head.count += 1;
    return 0;
}

fn map_put<K, V>(entries: Entry<K, V>[>..]&, m: u32, k: K, v: V) {
    let at = map_add(entries, m, k, v);
    if at != 0 { entries[at].v = v; }
    unlock_map(m);
}

// Returns the value that the map has then.
fn map_intern<K, V>(entries: Entry<K, V>[>..]&, m: u32, k: K, v: V) -> V {
    if in_common && m != 0 {
        let head .= MapHead_in_MEM[m];
        if head.lock != 2 && head.index != 0 {
            let at = map_find_hash(entries, head.index, map_hash(k), k);
            if at != 0 { return entries[at].v; }
        }
    }
    let at = map_add(entries, m, k, v);
    let kept = if at != 0 { entries[at].v } else { v };
    unlock_map(m);
    return kept;
}

fn map_delete<K, V>(entries: Entry<K, V>[>..]&, m: u32, k: K) {
    if MapHead_in_MEM[m].count == 0 { return; }
    lock_map(m);
    let at = map_find(entries, m, k);
    if at != 0 {
        entries[at].hash = 0;
        entries[at].v = entries[0].v;
        MapHead_in_MEM[m].count -= 1;
        if MapHead_in_MEM[m].count == 0 && MapHead_in_MEM[m].lock == 2 { map_clear(m); }
    }
    unlock_map(m);
}

// Returns the position of the next entry, or 0 at the end.
fn map_next<K, V>(entries: Entry<K, V>[>..]&, m: u32, r: MapRange&) -> u32 {
    let head .= MapHead_in_MEM[m];
    if head.packed == r.packed { r.p = head.p; r.used = head.used; }
    while r.i < r.used {
        let at = r.p + r.i * WORDS;
        r.i += 1;
        if entries[at].hash == 0 { continue; }
        if head.packed == r.packed { return at; }
        let now = map_find(entries, m, entries[at].k);
        if now != 0 { return now; }
    }
    return 0;
}

fn map_clone<K, V>(entries: Entry<K, V>[>..]&, m: u32) -> u32 {
    if m == 0 { return 0; }
    let r = map_new(0);
    for i in 0..MapHead_in_MEM[m].used {
        let at = MapHead_in_MEM[m].p + i * WORDS;
        if entries[at].hash != 0 { map_put(entries, r, entries[at].k, entries[at].v); }
    }
    return r;
}

fn map_clear_entries<K, V>(entries: Entry<K, V>[>..]&, m: u32) {
    if m == 0 || MapHead_in_MEM[m].used == 0 { return; }
    let head = MapHead_in_MEM[m];
    if head.lock == 2 && (head.packed & 1) == 0 && head.mask != 0 && head.count == head.used && head.used * 8 < head.mask {
        let index = head.index + 2;
        let mask = head.mask;
        var i = head.used;
        while i > 0 {
            i -= 1;
            let h = entries[head.p + i * WORDS].hash;
            let want = (i + 1) | (h & ~mask);
            var slot = h & mask;
            while MEM[index + slot] != want { slot = (slot + 1) & mask; }
            MEM[index + slot] = 0;
        }
        MapHead_in_MEM[m].count = 0;
        MapHead_in_MEM[m].used = 0;
        return;
    }
    map_clear(m);
}
