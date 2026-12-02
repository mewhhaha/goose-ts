import std;
let HASH_OCCUPIED: u64 = 9223372036854775808;

struct HashEntry<K, V> {
    key: K,
    value: V,
    tag: u64,
}

// Keep the table in its own root so growing the slots cannot move the header.
root struct HashTable<K, V> {
    count: i64 = 0,
    slots: HashEntry<K, V>[>..<] = [],
}

inline fn table_hash<K>(key: K) -> u64 { return key.hash(); }

// FNV-1a hashes identifier and path bytes in one pass on the WASM backend.
fn table_hash(key: const u8[:]) -> u64 {
    var value: u64 = 14695981039346656037;
    for byte in key { value = (value ^ byte) * 1099511628211; }
    return value;
}

inline fn hash_home(tag: u64, mask: i64) -> i64 {
    return (tag & (mask as u64)) as i64;
}

inline fn hash_slot<K, V>(table: HashTable<K, V>&, key: K, tag: u64) -> i64 {
    let slots = table.slots[..];
    let mask = slots.len - 1;
    var index = hash_home(tag, mask);
    while slots[index].tag != 0 {
        if slots[index].tag == tag && slots[index].key == key { break; }
        index = (index + 1) & mask;
    }
    return index;
}

fn grow_hash_table<K, V>(table: HashTable<K, V>&) {
    let old = table.slots.len;
    table.slots.resize(max(old * 2, 8), HashEntry<K, V> { key: default<K>(), value: default<V>(), tag: 0 });
    if table.count == 0 { return; }
    let mask = table.slots.len - 1;
    // Walk the old probe chains in slot order, starting after an empty
    // slot. Doubling puts each home in the old half or the empty new half.
    var empty = 0;
    while table.slots[empty].tag != 0 { empty += 1; }
    for offset in 1..old {
        let index = (empty + offset) & (old - 1);
        let tag = table.slots[index].tag;
        if tag == 0 { continue; }
        var target = hash_home(tag, mask);
        while target != index && table.slots[target].tag != 0 { target = (target + 1) & mask; }
        if target != index {
            table.slots[target] = table.slots[index];
            table.slots[index].tag = 0;
        }
    }
}

fn get<K, V>(table: HashTable<K, V>&, key: K) -> V? {
    if table.count == 0 { return null; }
    let index = hash_slot(table, key, table_hash(key) | HASH_OCCUPIED);
    if table.slots[index].tag == 0 { return null; }
    return table.slots[index].value;
}

inline fn contains<K, V>(table: HashTable<K, V>&, key: K) -> bool {
    if table.count == 0 { return false; }
    let index = hash_slot(table, key, table_hash(key) | HASH_OCCUPIED);
    return table.slots[index].tag != 0;
}

fn insert<K, V>(table: HashTable<K, V>&, key: K, value: V) -> bool {
    if (table.count + 1) * 3 > table.slots.len * 2 { grow_hash_table(table); }
    let tag = table_hash(key) | HASH_OCCUPIED;
    let index = hash_slot(table, key, tag);
    if table.slots[index].tag != 0 {
        table.slots[index] = HashEntry<K, V> { key: table.slots[index].key, value: value, tag: tag };
        return false;
    }
    table.slots[index] = HashEntry<K, V> { key: key, value: value, tag: tag };
    table.count += 1;
    return true;
}

fn get_or_insert<K, V>(table: HashTable<K, V>&, key: K, initial: V) -> V& {
    if (table.count + 1) * 3 > table.slots.len * 2 { grow_hash_table(table); }
    let tag = table_hash(key) | HASH_OCCUPIED;
    let index = hash_slot(table, key, tag);
    if table.slots[index].tag == 0 {
        table.slots[index] = HashEntry<K, V> { key: key, value: initial, tag: tag };
        table.count += 1;
    }
    return table.slots[index].value;
}

fn remove<K, V>(table: HashTable<K, V>&, key: K) -> bool {
    if table.count == 0 { return false; }
    var gap = hash_slot(table, key, table_hash(key) | HASH_OCCUPIED);
    if table.slots[gap].tag == 0 { return false; }
    let mask = table.slots.len - 1;
    var index = (gap + 1) & mask;
    while table.slots[index].tag != 0 {
        let home = hash_home(table.slots[index].tag, mask);
        // Move the entry when its probe would encounter the gap first.
        if ((gap - home) & mask) < ((index - home) & mask) {
            table.slots[gap] = table.slots[index];
            gap = index;
        }
        index = (index + 1) & mask;
    }
    table.slots[gap] = HashEntry<K, V> { key: default<K>(), value: default<V>(), tag: 0 };
    table.count -= 1;
    return true;
}
