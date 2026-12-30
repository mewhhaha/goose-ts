// Decode WTCOUNT1 with the same wtime sources as wtime-aot. These are counts
// of visits to the original Wasm blocks, before inlining and optimization.
import std;
import os;
import types.error;
import types.features;
import types.types;
import decode.module;
import decode.decoder;
import validate.validator;
import aot.x64_counts;
import aot.x64_ssa;

fn main() {
    var inputs = args();
    if inputs.len != 3 { abort("usage: work MODULE.wasm COUNTS"); }
    var raw: u8[>..] = [];
    if !read_file(inputs[1], raw) { abort("cannot read module"); }
    let features = wtype::features_all_phase3_core();
    let limits = wtype::limits_large_aot();
    var m = wdec::Module { split_host_tail: true, .. };
    let decoded = wdec::decode_module(raw, features, limits, m);
    if !wtype::err_is_ok(decoded) { abort("module decoding failed"); }
    if !waot::read_counts(inputs[2], raw, m.insns.len) { abort("counts do not match this module"); }
    let validated = wval::validate_for_codegen(m, features, limits, false, true);
    if !wtype::err_is_ok(validated) { abort("module validation failed"); }
    print("functions ", m.imported_funcs, " ", m.bodies.len);
    var s = waot::Ssa {};
    var totals: u64[>..] = [];
    totals.resize(m.imported_funcs + m.bodies.len, 0);
    // Include prefixed instructions. The wtime decoder uses a u16 for the full opcode.
    var opcodes: u64[>..] = [];
    opcodes.resize(65536, 0);
    for body, bi in m.bodies {
        let start = body.insns_start;
        let end = start + body.insns_len;
        var blocks: u64 = 0;
        for ip in start..end { blocks += waot::x64_counts[ip]; }
        if blocks == 0 { continue; }
        s.blocks.clear(); s.ranges.clear(); s.frames.clear(); s.table_pool.clear();
        s.body = bi;
        s.results = m.subtypes[m.functions[bi]].len2;
        if !waot::ssa_graph(s, m) { abort("cannot reconstruct a counted graph"); }
        var visits: u64 = 0;
        var instructions: u64 = 0;
        var memory: u64 = 0;
        for b in 0..s.blocks.len {
            let r = s.blocks[b].first;
            if r < 0 { continue; }
            if r != s.blocks[b].last { abort("expected one range before block merges"); }
            let first = s.ranges[r].from;
            if first >= end { continue; }
            let n = waot::x64_counts[first] as u64;
            if n == 0 { continue; }
            visits += n;
            for ip in first..min(s.ranges[r].to + 1, end) {
                instructions += n;
                let ins = m.insns[ip];
                opcodes[ins.opcode] += n;
                if ins.opcode >= 0x28 && ins.opcode <= 0x3e { memory += n; }
                if ins.opcode == 0x10 || ins.opcode == 0x12 {
                    totals[ins.a] += n;
                    print("caller ", ins.a, " ", m.imported_funcs + bi, " ", n);
                }
            }
        }
        if visits != blocks { abort("counted blocks do not match the reconstructed graph"); }
        print("body ", m.imported_funcs + bi, " ", waot::x64_counts[start] as u64, " ", blocks, " ", instructions, " ", memory);
    }
    for count, i in totals { if count > 0 { print("calls ", i, " ", count); } }
    for count, i in opcodes { if count > 0 { print("opcode ", i, " ", count); } }
}
