// Binary Wasm32 rewrites for ts-goose modules lowered from memory64:
// - wrap32: push i32.wrap_i64 through i64 address arithmetic and demote wrap-only i64 locals
// - foldHeap: fold the HEAP region base add into load/store immediate offsets
// - splitMemOffset: split (X + (MEM_BASE + K)) into (X + MEM_BASE) with load/store offset += K
// - inlineMcopy: replace small constant memory.copy with overlap-safe v128/i64/i32 loads+stores
// - tailcall: convert tail-position call into return_call when result types match

function encodeUleb(n) {
  const out = [];
  let v = typeof n === "bigint" ? n : BigInt(n);
  do {
    let b = Number(v & 0x7fn);
    v >>= 7n;
    if (v !== 0n) b |= 0x80;
    out.push(b);
  } while (v !== 0n);
  return out;
}

function encodeSleb(n) {
  const out = [];
  let v = typeof n === "bigint" ? n : BigInt(n);
  while (true) {
    let b = Number(v & 0x7fn);
    v >>= 7n;
    const sign = (b & 0x40) !== 0;
    if ((v === 0n && !sign) || (v === -1n && sign)) {
      out.push(b);
      return out;
    }
    out.push(b | 0x80);
  }
}

class Reader {
  constructor(buf, start = 0, end = buf.length) {
    this.buf = buf;
    this.pos = start;
    this.end = end;
  }
  byte() { return this.buf[this.pos++]; }
  uleb() {
    let v = 0, s = 0;
    while (true) {
      const b = this.buf[this.pos++];
      v += (b & 0x7f) * (2 ** s);
      if (b < 0x80) return v;
      s += 7;
    }
  }
  sleb32() {
    let v = 0n, s = 0n;
    while (true) {
      const b = BigInt(this.buf[this.pos++]);
      v |= (b & 0x7fn) << s;
      s += 7n;
      if ((b & 0x80n) === 0n) {
        if (s < 32n && (b & 0x40n) !== 0n) v |= (~0n << s);
        return Number(BigInt.asIntN(32, v));
      }
    }
  }
  sleb64() {
    let v = 0n, s = 0n;
    while (true) {
      const b = BigInt(this.buf[this.pos++]);
      v |= (b & 0x7fn) << s;
      s += 7n;
      if ((b & 0x80n) === 0n) {
        if (s < 64n && (b & 0x40n) !== 0n) v |= (~0n << s);
        return BigInt.asIntN(64, v);
      }
    }
  }
}

function parseModuleMeta(buf) {
  const r = new Reader(buf, 8, buf.length);
  const types = [];
  const impFuncTypes = [];
  const defFuncTypes = [];
  const sections = [];
  const globals = [];
  const exports = new Map();
  const dataSegs = [];
  while (r.pos < r.end) {
    const id = r.byte();
    const sz = r.uleb();
    const start = r.pos;
    const end = start + sz;
    sections.push({ id, start, end });
    if (id === 1) {
      const sr = new Reader(buf, start, end);
      const cnt = sr.uleb();
      for (let i = 0; i < cnt; i++) {
        if (sr.byte() !== 0x60) throw new Error("unexpected type form");
        const np = sr.uleb();
        const params = [];
        for (let j = 0; j < np; j++) params.push(sr.byte());
        const nr = sr.uleb();
        const results = [];
        for (let j = 0; j < nr; j++) results.push(sr.byte());
        types.push({ params, results });
      }
    } else if (id === 2) {
      const sr = new Reader(buf, start, end);
      const cnt = sr.uleb();
      for (let i = 0; i < cnt; i++) {
        const mlen = sr.uleb(); sr.pos += mlen;
        const nlen = sr.uleb(); sr.pos += nlen;
        const kind = sr.byte();
        if (kind === 0) impFuncTypes.push(sr.uleb());
        else if (kind === 1) { sr.byte(); const f = sr.byte(); sr.uleb(); if (f & 1) sr.uleb(); }
        else if (kind === 2) { const f = sr.byte(); sr.uleb(); if (f & 1) sr.uleb(); }
        else if (kind === 3) { sr.byte(); sr.byte(); }
        else throw new Error("unknown import kind " + kind);
      }
    } else if (id === 3) {
      const sr = new Reader(buf, start, end);
      const cnt = sr.uleb();
      for (let i = 0; i < cnt; i++) defFuncTypes.push(sr.uleb());
    } else if (id === 6) {
      const sr = new Reader(buf, start, end);
      const cnt = sr.uleb();
      for (let i = 0; i < cnt; i++) {
        const t = sr.byte(); sr.byte();
        const op = sr.byte();
        let val = null;
        if (op === 0x41) val = sr.sleb32() >>> 0;
        else if (op === 0x42) val = Number(sr.sleb64());
        while (sr.pos < sr.end && sr.byte() !== 0x0b) {}
        globals.push({ t, val });
      }
    } else if (id === 7) {
      const sr = new Reader(buf, start, end);
      const cnt = sr.uleb();
      for (let i = 0; i < cnt; i++) {
        const l = sr.uleb();
        const nm = buf.subarray(sr.pos, sr.pos + l).toString("utf8");
        sr.pos += l;
        const kind = sr.byte();
        const idx = sr.uleb();
        exports.set(nm, { kind, idx });
      }
    } else if (id === 11) {
      const sr = new Reader(buf, start, end);
      const cnt = sr.uleb();
      for (let i = 0; i < cnt; i++) {
        const mode = sr.uleb();
        if (mode === 0) {
          const op = sr.byte();
          let off = 0;
          if (op === 0x41) off = sr.sleb32() >>> 0;
          else if (op === 0x42) off = Number(sr.sleb64());
          while (sr.pos < sr.end && sr.byte() !== 0x0b) {}
          const len = sr.uleb();
          dataSegs.push({ off, bytes: buf.subarray(sr.pos, sr.pos + len) });
          sr.pos += len;
        } else {
          break;
        }
      }
    }
    r.pos = end;
  }
  let heapBase = null, memBase = null;
  const eMeta = exports.get("goose.region_meta");
  const eCount = exports.get("goose.region_count");
  if (eMeta && eCount && eMeta.kind === 3 && eCount.kind === 3) {
    const metaOff = globals[eMeta.idx]?.val;
    const count = globals[eCount.idx]?.val;
    if (metaOff != null && count >= 2 && count <= 64) {
      const table = Buffer.alloc(count * 32);
      for (const seg of dataSegs) {
        const s = Math.max(seg.off, metaOff);
        const e = Math.min(seg.off + seg.bytes.length, metaOff + table.length);
        if (e > s) seg.bytes.copy(table, s - metaOff, s - seg.off, e - seg.off);
      }
      heapBase = Number(table.readBigUInt64LE(16));
      memBase = Number(table.readBigUInt64LE(32 + 16));
    }
  }
  return { types, impFuncTypes, defFuncTypes, sections, heapBase, memBase };
}

function decodeInstructions(buf, start, end, types) {
  const r = new Reader(buf, start, end);
  const insns = [];
  while (r.pos < r.end) {
    const p0 = r.pos;
    const op = r.byte();
    const ins = { op };
    if (op === 0x02 || op === 0x03 || op === 0x04) {
      const b = r.buf[r.pos];
      if (b === 0x40) {
        r.pos++;
        ins.arity = 0;
      } else if (b === 0x7f || b === 0x7e || b === 0x7d || b === 0x7c || b === 0x7b || b === 0x70 || b === 0x6f) {
        r.pos++;
        ins.arity = 1;
      } else {
        const ti = r.sleb32();
        ins.arity = types[ti].results.length;
      }
    } else if (op === 0x0c || op === 0x0d || op === 0x10 || op === 0x12 || (op >= 0x20 && op <= 0x26) || op === 0xd2) {
      ins.idx = r.uleb();
    } else if (op === 0x0e) {
      const n = r.uleb();
      for (let i = 0; i <= n; i++) r.uleb();
    } else if (op === 0x11 || op === 0x13) {
      r.uleb(); r.uleb();
    } else if (op === 0x1c) {
      const n = r.uleb();
      for (let i = 0; i < n; i++) r.byte();
    } else if (op >= 0x28 && op <= 0x3e) {
      ins.align = r.uleb();
      ins.offset = r.uleb();
    } else if (op === 0x3f || op === 0x40) {
      r.byte();
    } else if (op === 0x41) {
      ins.val = r.sleb32();
    } else if (op === 0x42) {
      ins.val = r.sleb64();
    } else if (op === 0x43) {
      r.pos += 4;
    } else if (op === 0x44) {
      r.pos += 8;
    } else if (op === 0xd0) {
      r.sleb32();
    } else if (op === 0xfc) {
      const sub = r.uleb();
      ins.sub = sub;
      if (sub === 8) { r.uleb(); r.byte(); }
      else if (sub === 9 || sub === 11 || sub === 13 || sub === 15 || sub === 16 || sub === 17) { r.uleb(); }
      else if (sub === 10) { ins.dstMem = r.byte(); ins.srcMem = r.byte(); }
      else if (sub === 12 || sub === 14) { r.uleb(); r.uleb(); }
    } else if (op === 0xfd) {
      const sub = r.uleb();
      ins.sub = sub;
      if ((sub >= 0 && sub <= 11) || sub === 92 || sub === 93) {
        ins.align = r.uleb();
        ins.offset = r.uleb();
      } else if (sub === 12 || sub === 13) {
        r.pos += 16;
      } else if (sub >= 21 && sub <= 34) {
        r.byte();
      } else if (sub >= 84 && sub <= 91) {
        ins.align = r.uleb();
        ins.offset = r.uleb();
        r.byte();
      }
    }
    ins.raw = buf.subarray(p0, r.pos);
    insns.push(ins);
  }
  return insns;
}

function makeInsn(op, bytes, extra = {}) {
  return { op, raw: Uint8Array.from(bytes), ...extra };
}
function mkI32Const(v) { return makeInsn(0x41, [0x41, ...encodeSleb(v | 0)], { val: v | 0 }); }
function mkOp(op) { return makeInsn(op, [op]); }
function mkLocalGet(idx) { return makeInsn(0x20, [0x20, ...encodeUleb(idx)], { idx }); }
function mkLocalSet(idx) { return makeInsn(0x21, [0x21, ...encodeUleb(idx)], { idx }); }
function mkLocalTee(idx) { return makeInsn(0x22, [0x22, ...encodeUleb(idx)], { idx }); }
function mkReturnCall(idx) { return makeInsn(0x12, [0x12, ...encodeUleb(idx)], { idx }); }
function mkMem(op, align, offset) { return makeInsn(op, [op, ...encodeUleb(align), ...encodeUleb(offset)], { align, offset }); }
function mkSimdMem(sub, align, offset) {
  return makeInsn(0xfd, [0xfd, ...encodeUleb(sub), ...encodeUleb(align), ...encodeUleb(offset)], { sub, align, offset });
}

// Demote non-parameter i64 locals whose every read (local.get / local.tee) is immediately wrapped by i32.wrap_i64.
function demoteWrapOnlyLocals(insns, paramCount, localTypes, stats) {
  const n = insns.length;
  const totalLocals = paramCount + localTypes.length;
  const cand = new Uint8Array(totalLocals);
  for (let i = paramCount; i < totalLocals; i++) {
    if (localTypes[i - paramCount] === 0x7e) cand[i] = 1;
  }
  const used = new Uint8Array(totalLocals);
  for (let i = 0; i < n; i++) {
    const ins = insns[i];
    if (ins.op === 0x20 || ins.op === 0x22) {
      used[ins.idx] = 1;
      if (cand[ins.idx] && !(i + 1 < n && insns[i + 1].op === 0xa7)) cand[ins.idx] = 0;
    } else if (ins.op === 0x21) {
      used[ins.idx] = 1;
    }
  }
  let any = false;
  for (let i = paramCount; i < totalLocals; i++) {
    if (cand[i] && used[i]) {
      localTypes[i - paramCount] = 0x7f;
      any = true;
      stats.localsDemoted++;
    } else {
      cand[i] = 0;
    }
  }
  if (!any) return insns;
  const out = [];
  for (let i = 0; i < n; i++) {
    const ins = insns[i];
    if (ins.op === 0x20 && cand[ins.idx]) {
      out.push(ins);
      i++;
    } else if (ins.op === 0x22 && cand[ins.idx]) {
      out.push(mkOp(0xa7), ins);
      i++;
    } else if (ins.op === 0x21 && cand[ins.idx]) {
      out.push(mkOp(0xa7), ins);
    } else {
      out.push(ins);
    }
  }
  return out;
}

// Split intra-block live ranges of i64 locals whose reads between a def and a redef (or func exit) are all wrapped.
function splitWrapOnlyRanges(insns, paramCount, localTypes, callerParams, stats) {
  const n = insns.length;
  const isI64 = (idx) => idx < paramCount ? callerParams[idx] === 0x7e : localTypes[idx - paramCount] === 0x7e;
  const CF = new Set([0x00, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07, 0x08, 0x09, 0x0b, 0x0c, 0x0d, 0x0e, 0x0f, 0x12, 0x13, 0x14, 0x15, 0x18, 0x19]);
  const actions = new Map();
  let i = 0;
  while (i < n) {
    if (CF.has(insns[i].op)) { i++; continue; }
    const bbStart = i;
    while (i < n && !CF.has(insns[i].op)) i++;
    const bbEnd = i;
    const termOp = bbEnd < n ? insns[bbEnd].op : 0x0b;
    const exitsFunc = (termOp === 0x0f || termOp === 0x00 || termOp === 0x12 || termOp === 0x13 || bbEnd === n - 1);

    const byLocal = new Map();
    for (let k = bbStart; k < bbEnd; k++) {
      const op = insns[k].op;
      if (op === 0x20 || op === 0x21 || op === 0x22) {
        const idx = insns[k].idx;
        if (!isI64(idx)) continue;
        let arr = byLocal.get(idx);
        if (!arr) { arr = []; byLocal.set(idx, arr); }
        arr.push(k);
      }
    }
    for (const [, occs] of byLocal.entries()) {
      let m = 0;
      while (m < occs.length) {
        const dPos = occs[m];
        const dOp = insns[dPos].op;
        if (dOp === 0x20) { m++; continue; }
        const dTeeWrapped = (dOp === 0x22 && dPos + 1 < bbEnd && insns[dPos + 1].op === 0xa7);
        if (dOp === 0x22 && !dTeeWrapped) { m++; continue; }
        let r = m + 1;
        let ok = true;
        let wrapCount = dTeeWrapped ? 1 : 0;
        while (r < occs.length && insns[occs[r]].op === 0x20) {
          const gPos = occs[r];
          if (gPos + 1 < bbEnd && insns[gPos + 1].op === 0xa7) wrapCount++;
          else { ok = false; break; }
          r++;
        }
        const closedByRedef = (r < occs.length);
        if (ok && wrapCount > 0 && (closedByRedef || exitsFunc)) {
          const newIdx = paramCount + localTypes.length;
          localTypes.push(0x7f);
          stats.rangesSplit++;
          actions.set(dPos, { kind: dOp === 0x21 ? "set" : "tee", newIdx });
          for (let u = m + 1; u < r; u++) actions.set(occs[u], { kind: "get", newIdx });
        }
        m = r;
      }
    }
  }
  if (actions.size === 0) return insns;
  const out = [];
  for (let k = 0; k < n; k++) {
    const act = actions.get(k);
    if (!act) { out.push(insns[k]); continue; }
    if (act.kind === "set") {
      out.push(mkOp(0xa7), mkLocalSet(act.newIdx));
    } else if (act.kind === "tee") {
      out.push(mkOp(0xa7), mkLocalTee(act.newIdx));
      k++;
    } else {
      out.push(mkLocalGet(act.newIdx));
      k++;
    }
  }
  return out;
}

const ALREADY = { kind: "already", hasAlready: true };

function emitNode(node, out) {
  if (node.kind === "already") return;
  if (node.kind === "raw") {
    for (const x of node.insns) out.push(x);
  } else if (node.kind === "i64.const" || node.kind === "i32.const") {
    out.push(node.ins);
  } else if (node.kind === "un") {
    emitNode(node.a, out);
    out.push(node.ins);
  } else if (node.kind === "bin") {
    emitNode(node.a, out);
    emitNode(node.b, out);
    out.push(node.ins);
  } else if (node.kind === "wrap") {
    emitNode(node.a, out);
    out.push(mkOp(0xa7));
  } else {
    throw new Error("unknown node kind " + node.kind);
  }
}

const I64_BIN_TO_I32 = new Map([
  [0x7c, 0x6a], [0x7d, 0x6b], [0x7e, 0x6c], [0x83, 0x71], [0x84, 0x72], [0x85, 0x73],
]);
const I64_NARROW_LOAD_TO_I32 = new Map([
  [0x30, 0x2c], [0x31, 0x2d], [0x32, 0x2e], [0x33, 0x2f], [0x34, 0x28], [0x35, 0x28],
]);

function planWrap(node) {
  if (node.kind === "i64.const") return { wraps: 0, saved: 1 };
  if (node.kind === "un") {
    if (node.op === 0xac || node.op === 0xad) return { wraps: 0, saved: 2 };
    if (I64_NARROW_LOAD_TO_I32.has(node.op)) return { wraps: 0, saved: 1 };
    return { wraps: 1, saved: 0 };
  }
  if (node.kind === "bin") {
    if (I64_BIN_TO_I32.has(node.op)) {
      const la = planWrap(node.a), lb = planWrap(node.b);
      return { wraps: la.wraps + lb.wraps, saved: la.saved + lb.saved + 1 };
    }
    if (node.op === 0x86 && node.b.kind === "i64.const") {
      const sh = Number(node.b.val & 63n);
      if (sh < 32) {
        const la = planWrap(node.a);
        return { wraps: la.wraps, saved: la.saved + 2 };
      }
    }
    return { wraps: 1, saved: 0 };
  }
  return { wraps: 1, saved: 0 };
}

function buildWrap(node) {
  if (node.kind === "i64.const") {
    const v = Number(BigInt.asIntN(32, node.val));
    return { kind: "i32.const", val: v, ins: mkI32Const(v), hasAlready: false };
  }
  if (node.kind === "un") {
    if (node.op === 0xac || node.op === 0xad) return node.a;
    const i32op = I64_NARROW_LOAD_TO_I32.get(node.op);
    if (i32op !== undefined) {
      const ins = mkMem(i32op, Math.min(node.ins.align, 2), node.ins.offset);
      return { kind: "un", op: i32op, a: node.a, ins, hasAlready: !!node.a.hasAlready };
    }
  }
  if (node.kind === "bin") {
    const i32op = I64_BIN_TO_I32.get(node.op);
    if (i32op !== undefined) {
      const a = buildWrap(node.a), b = buildWrap(node.b);
      if (i32op === 0x6a && a.kind === "i32.const" && b.kind === "i32.const") {
        const v = (a.val + b.val) | 0;
        return { kind: "i32.const", val: v, ins: mkI32Const(v), hasAlready: false };
      }
      return { kind: "bin", op: i32op, a, b, ins: mkOp(i32op), hasAlready: !!(a.hasAlready || b.hasAlready) };
    }
    if (node.op === 0x86 && node.b.kind === "i64.const") {
      const sh = Number(node.b.val & 63n);
      if (sh < 32) {
        const a = buildWrap(node.a);
        const c = { kind: "i32.const", val: sh, ins: mkI32Const(sh), hasAlready: false };
        return { kind: "bin", op: 0x74, a, b: c, ins: mkOp(0x74), hasAlready: !!a.hasAlready };
      }
    }
  }
  return { kind: "wrap", a: node, hasAlready: !!node.hasAlready };
}

function tryFoldBase(addrNode, offset, opts, meta, stats) {
  if (!opts.foldHeap && !opts.splitMemOffset) return { addr: addrNode, offset };
  if (addrNode.kind === "bin" && addrNode.op === 0x6a) {
    let base = null, other = null;
    if (addrNode.b.kind === "i32.const") { base = addrNode.b.val >>> 0; other = addrNode.a; }
    else if (addrNode.a.kind === "i32.const") { base = addrNode.a.val >>> 0; other = addrNode.b; }
    if (base !== null) {
      const hb = meta.heapBase, mb = meta.memBase;
      if (opts.foldHeap && hb != null && base >= hb - 256 && base <= hb + 4096 && offset + base < 0x7fffffff) {
        stats.basesFolded++;
        return { addr: other, offset: offset + base };
      }
      if (opts.splitMemOffset && mb != null && base > mb && base <= mb + 0x1000) {
        const delta = base - mb;
        if (offset + delta < 0x7fffffff) {
          stats.memOffsetsSplit++;
          const baseConst = { kind: "i32.const", val: mb | 0, ins: mkI32Const(mb | 0), hasAlready: false };
          const newAddr = { kind: "bin", op: 0x6a, a: other, b: baseConst, ins: mkOp(0x6a), hasAlready: !!other.hasAlready };
          return { addr: newAddr, offset: offset + delta };
        }
      }
    }
  }
  return { addr: addrNode, offset };
}

function convertTailCalls(insns, callerType, meta, stats) {
  const n = insns.length;
  const endOf = new Int32Array(n).fill(-1);
  const blockKind = new Uint8Array(n);
  const blockArity = new Int32Array(n);
  const cstk = [];
  for (let i = 0; i < n; i++) {
    const op = insns[i].op;
    if (op === 0x02 || op === 0x03 || op === 0x04) {
      blockKind[i] = op;
      blockArity[i] = insns[i].arity;
      cstk.push(i);
    } else if (op === 0x05) {
      blockKind[i] = 5;
      cstk.push(i);
    } else if (op === 0x0b && cstk.length > 0) {
      let top = cstk.pop();
      endOf[top] = i;
      if (blockKind[top] === 5 && cstk.length > 0) {
        top = cstk.pop();
        endOf[top] = i;
      }
    }
  }

  const numImp = meta.impFuncTypes.length;
  const resLen = callerType.results.length;
  function sameResults(fnIdx) {
    const tIdx = fnIdx < numImp ? meta.impFuncTypes[fnIdx] : meta.defFuncTypes[fnIdx - numImp];
    const ct = meta.types[tIdx];
    if (ct.results.length !== resLen) return false;
    for (let k = 0; k < resLen; k++) {
      if (ct.results[k] !== callerType.results[k]) return false;
    }
    return true;
  }

  const active = [-1];
  const out = [];
  for (let i = 0; i < n; i++) {
    const ins = insns[i];
    const op = ins.op;
    if (op === 0x02 || op === 0x03 || op === 0x04) {
      active.push(i);
      out.push(ins);
      continue;
    }
    if (op === 0x05) {
      out.push(ins);
      continue;
    }
    if (op === 0x0b) {
      active.pop();
      out.push(ins);
      continue;
    }
    if (op === 0x10 && sameResults(ins.idx)) {
      let pos = i + 1;
      const act = active.slice();
      let isTail = false;
      let steps = 0;
      while (pos < n && steps++ < 64) {
        const nxt = insns[pos];
        if (nxt.op === 0x0f) { isTail = true; break; }
        if (nxt.op === 0x0b) {
          act.pop();
          if (act.length === 0) { isTail = true; break; }
          pos++;
          continue;
        }
        if (nxt.op === 0x05) {
          const e = endOf[pos];
          if (e < 0) break;
          act.pop();
          if (act.length === 0) { isTail = true; break; }
          pos = e + 1;
          continue;
        }
        if (nxt.op === 0x0c) {
          const targetDepth = act.length - 1 - nxt.idx;
          if (targetDepth < 0) break;
          if (targetDepth === 0) { isTail = true; break; }
          const startIdx = act[targetDepth];
          if (blockKind[startIdx] === 3) break;
          if (blockArity[startIdx] !== resLen) break;
          const e = endOf[startIdx];
          if (e < 0) break;
          act.length = targetDepth;
          pos = e + 1;
          continue;
        }
        break;
      }
      if (isTail) {
        stats.tailCalls++;
        out.push(mkReturnCall(ins.idx));
        if (i + 1 < n && insns[i + 1].op === 0x0f) i++;
        continue;
      }
    }
    out.push(ins);
  }
  return out;
}

function rewritePass(insns, paramCount, localTypes, meta, opts, stats) {
  let mcopyDst = -1, mcopySrc = -1;
  const v128Temps = [], i64Temps = [], i32Temps = [];
  function allocLocal(type) {
    const idx = paramCount + localTypes.length;
    localTypes.push(type);
    return idx;
  }
  function getTemp(pool, type, k) {
    while (pool.length <= k) pool.push(allocLocal(type));
    return pool[k];
  }

  const out = [];
  const stack = [];
  function flushAll() {
    for (const node of stack) emitNode(node, out);
    stack.length = 0;
  }

  const TRACKED_BIN = new Set([
    0x6a, 0x6b, 0x6c, 0x71, 0x72, 0x73, 0x74,
    0x7c, 0x7d, 0x7e, 0x83, 0x84, 0x85, 0x86,
  ]);
  const TRACKED_UN = new Set([0xac, 0xad]);

  for (let i = 0; i < insns.length; i++) {
    const ins = insns[i];
    const op = ins.op;

    if (op === 0x41) { stack.push({ kind: "i32.const", val: ins.val, ins, hasAlready: false }); continue; }
    if (op === 0x42) { stack.push({ kind: "i64.const", val: ins.val, ins, hasAlready: false }); continue; }
    if (op === 0x20) { stack.push({ kind: "raw", insns: [ins], hasAlready: false }); continue; }

    if (TRACKED_UN.has(op)) {
      const a = stack.length >= 1 ? stack.pop() : ALREADY;
      stack.push({ kind: "un", op, a, ins, hasAlready: !!a.hasAlready });
      continue;
    }

    if (TRACKED_BIN.has(op)) {
      if (stack.length >= 2) {
        const b = stack.pop();
        const a = stack.pop();
        stack.push({ kind: "bin", op, a, b, ins, hasAlready: !!(a.hasAlready || b.hasAlready) });
        continue;
      }
      if (stack.length === 1 && !stack[0].hasAlready) {
        const b = stack.pop();
        stack.push({ kind: "bin", op, a: ALREADY, b, ins, hasAlready: true });
        continue;
      }
      flushAll();
      out.push(ins);
      continue;
    }

    if (op === 0xa7 && opts.wrap32 && stack.length >= 1) {
      const a = stack.pop();
      const plan = planWrap(a);
      if (plan.wraps <= 1 && plan.saved > 0) {
        stats.wrapsRewritten++;
        const w = buildWrap(a);
        w.hasAlready = !!a.hasAlready;
        stack.push(w);
      } else {
        stack.push({ kind: "wrap", a, hasAlready: !!a.hasAlready });
      }
      continue;
    }

    if (op >= 0x28 && op <= 0x35) {
      const addr = stack.length >= 1 ? stack.pop() : ALREADY;
      const folded = tryFoldBase(addr, ins.offset, opts, meta, stats);
      const loadIns = folded.offset !== ins.offset ? mkMem(op, ins.align, folded.offset) : ins;
      stack.push({ kind: "un", op, a: folded.addr, ins: loadIns, hasAlready: !!folded.addr.hasAlready });
      continue;
    }

    if (op >= 0x36 && op <= 0x3e) {
      if (stack.length >= 2) {
        const val = stack.pop();
        const addr = stack.pop();
        flushAll();
        const folded = tryFoldBase(addr, ins.offset, opts, meta, stats);
        const storeIns = folded.offset !== ins.offset ? mkMem(op, ins.align, folded.offset) : ins;
        emitNode(folded.addr, out);
        emitNode(val, out);
        out.push(storeIns);
        continue;
      }
      flushAll();
      out.push(ins);
      continue;
    }

    if (op === 0xfd && ((ins.sub >= 0 && ins.sub <= 10) || ins.sub === 92 || ins.sub === 93)) {
      const addr = stack.length >= 1 ? stack.pop() : ALREADY;
      const folded = tryFoldBase(addr, ins.offset, opts, meta, stats);
      const loadIns = folded.offset !== ins.offset ? mkSimdMem(ins.sub, ins.align, folded.offset) : ins;
      stack.push({ kind: "un", op: -1, a: folded.addr, ins: loadIns, hasAlready: !!folded.addr.hasAlready });
      continue;
    }
    if (op === 0xfd && ins.sub === 11) {
      if (stack.length >= 2) {
        const val = stack.pop();
        const addr = stack.pop();
        flushAll();
        const folded = tryFoldBase(addr, ins.offset, opts, meta, stats);
        const storeIns = folded.offset !== ins.offset ? mkSimdMem(ins.sub, ins.align, folded.offset) : ins;
        emitNode(folded.addr, out);
        emitNode(val, out);
        out.push(storeIns);
        continue;
      }
      flushAll();
      out.push(ins);
      continue;
    }

    if (op === 0xfc && ins.sub === 10 && ins.dstMem === 0 && ins.srcMem === 0 && opts.inlineMcopy > 0 && stack.length >= 1) {
      const lenNode = stack[stack.length - 1];
      if (lenNode.kind === "i32.const" && lenNode.val >= 1 && lenNode.val <= opts.inlineMcopy) {
        stack.pop();
        flushAll();
        const K = lenNode.val;
        stats.mcopyInlined++;
        if (mcopyDst < 0) { mcopyDst = allocLocal(0x7f); mcopySrc = allocLocal(0x7f); }
        out.push(mkLocalSet(mcopySrc), mkLocalSet(mcopyDst));
        const chunks = [];
        let off = 0, nv = 0, n8 = 0, n4 = 0;
        while (off + 16 <= K) { chunks.push({ w: 16, off, t: getTemp(v128Temps, 0x7b, nv++) }); off += 16; }
        while (off + 8 <= K) { chunks.push({ w: 8, off, t: getTemp(i64Temps, 0x7e, n8++) }); off += 8; }
        while (off + 4 <= K) { chunks.push({ w: 4, off, t: getTemp(i32Temps, 0x7f, n4++) }); off += 4; }
        while (off + 2 <= K) { chunks.push({ w: 2, off, t: getTemp(i32Temps, 0x7f, n4++) }); off += 2; }
        while (off + 1 <= K) { chunks.push({ w: 1, off, t: getTemp(i32Temps, 0x7f, n4++) }); off += 1; }
        for (const ch of chunks) {
          out.push(mkLocalGet(mcopySrc));
          if (ch.w === 16) out.push(mkSimdMem(0, 0, ch.off));
          else if (ch.w === 8) out.push(mkMem(0x29, 0, ch.off));
          else if (ch.w === 4) out.push(mkMem(0x28, 0, ch.off));
          else if (ch.w === 2) out.push(mkMem(0x2f, 0, ch.off));
          else out.push(mkMem(0x2d, 0, ch.off));
          out.push(mkLocalSet(ch.t));
        }
        for (const ch of chunks) {
          out.push(mkLocalGet(mcopyDst), mkLocalGet(ch.t));
          if (ch.w === 16) out.push(mkSimdMem(11, 0, ch.off));
          else if (ch.w === 8) out.push(mkMem(0x37, 0, ch.off));
          else if (ch.w === 4) out.push(mkMem(0x36, 0, ch.off));
          else if (ch.w === 2) out.push(mkMem(0x3b, 0, ch.off));
          else out.push(mkMem(0x3a, 0, ch.off));
        }
        continue;
      }
    }

    flushAll();
    out.push(ins);
  }
  flushAll();
  return out;
}

function rewriteFunction(insns, paramCount, localTypes, callerType, meta, opts, stats) {
  if (opts.wrap32) {
    for (let round = 0; round < 3; round++) {
      insns = demoteWrapOnlyLocals(insns, paramCount, localTypes, stats);
      insns = splitWrapOnlyRanges(insns, paramCount, localTypes, callerType.params, stats);
      insns = rewritePass(insns, paramCount, localTypes, meta, {
        ...opts,
        foldHeap: round === 2 ? opts.foldHeap : false,
        splitMemOffset: round === 2 ? opts.splitMemOffset : false,
        inlineMcopy: round === 2 ? opts.inlineMcopy : 0,
      }, stats);
    }
  } else {
    insns = rewritePass(insns, paramCount, localTypes, meta, opts, stats);
  }
  return opts.tailcall ? convertTailCalls(insns, callerType, meta, stats) : insns;
}

function encodeLocals(localTypes) {
  const runs = [];
  for (const t of localTypes) {
    if (runs.length && runs[runs.length - 1].t === t) runs[runs.length - 1].c++;
    else runs.push({ c: 1, t });
  }
  const bytes = [...encodeUleb(runs.length)];
  for (const { c, t } of runs) bytes.push(...encodeUleb(c), t);
  return Uint8Array.from(bytes);
}

export function rewriteWasm32(buf, opts = {}) {
  const o = {
    wrap32: false,
    foldHeap: false,
    splitMemOffset: false,
    inlineMcopy: 0,
    tailcall: false,
    ...opts,
  };
  const meta = parseModuleMeta(buf);
  const stats = {
    localsDemoted: 0, rangesSplit: 0, wrapsRewritten: 0,
    basesFolded: 0, memOffsetsSplit: 0, mcopyInlined: 0, tailCalls: 0, funcs: 0,
  };
  const outParts = [buf.subarray(0, 8)];
  for (const sec of meta.sections) {
    if (sec.id !== 10) {
      outParts.push(Uint8Array.from([sec.id, ...encodeUleb(sec.end - sec.start)]), buf.subarray(sec.start, sec.end));
      continue;
    }
    const r = new Reader(buf, sec.start, sec.end);
    const cnt = r.uleb();
    const bodies = [Uint8Array.from(encodeUleb(cnt))];
    for (let i = 0; i < cnt; i++) {
      stats.funcs++;
      const bsz = r.uleb();
      const bstart = r.pos;
      const bend = bstart + bsz;
      const br = new Reader(buf, bstart, bend);
      const nruns = br.uleb();
      const localTypes = [];
      for (let j = 0; j < nruns; j++) {
        const c = br.uleb();
        const t = br.byte();
        for (let k = 0; k < c; k++) localTypes.push(t);
      }
      const callerType = meta.types[meta.defFuncTypes[i]];
      const paramCount = callerType.params.length;
      const insns = decodeInstructions(buf, br.pos, bend, meta.types);
      const newInsns = rewriteFunction(insns, paramCount, localTypes, callerType, meta, o, stats);
      const locBytes = encodeLocals(localTypes);
      let codeLen = locBytes.length;
      for (const x of newInsns) codeLen += x.raw.length;
      const bodyBuf = Buffer.allocUnsafe(codeLen);
      bodyBuf.set(locBytes, 0);
      let off = locBytes.length;
      for (const x of newInsns) { bodyBuf.set(x.raw, off); off += x.raw.length; }
      bodies.push(Uint8Array.from(encodeUleb(bodyBuf.length)), bodyBuf);
      r.pos = bend;
    }
    const codeSec = Buffer.concat(bodies);
    outParts.push(Uint8Array.from([10, ...encodeUleb(codeSec.length)]), codeSec);
  }
  return { binary: Buffer.concat(outParts), stats };
}
