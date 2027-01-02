import assert from "node:assert/strict";
import * as fs from "node:fs";
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import test from "node:test";

import { block, joinData, leb, memoryLimit, placeData, prepare, readInParts, reader } from "./library.mjs";

// A memory64 module with _start returning 0, wt_resume returning 1, and
// one existing active data segment. Include an explicit DataCount section.
const binary = Buffer.from([
  0, 97, 115, 109, 1, 0, 0, 0,
  1, 5, 1, 96, 0, 1, 127,
  3, 3, 2, 0, 0,
  5, 4, 1, 5, 1, 4,
  7, 31, 3,
  6, ...Buffer.from("memory"), 2, 0,
  6, ...Buffer.from("_start"), 0, 0,
  9, ...Buffer.from("wt_resume"), 0, 1,
  12, 1, 1,
  10, 11, 2, 4, 0, 65, 0, 11, 4, 0, 65, 1, 11,
  11, 7, 1, 0, 66, 8, 11, 1, 88,
]);

test("read the bounded private memory and distinguish memory64 from wasm32", () => {
  assert.equal(memoryLimit(binary, false), 4);
  assert.throws(() => memoryLimit(binary, true), /memory32/);
  const header = binary.subarray(0, 8);
  const memory = (flags, end) => Buffer.concat([header, Buffer.from([5, 6, 1, flags, 1, 128, 128, end])]);
  assert.equal(memoryLimit(memory(1, 4), true), 65536);
  assert.equal(memoryLimit(memory(5, 16), false), 262144);
  assert.throws(() => memoryLimit(memory(1, 4), false), /memory64/);
  assert.throws(() => memoryLimit(memory(7, 4), false), /memory64/);
  assert.throws(() => memoryLimit(binary.subarray(0, 23), false), /truncated/);
});

function output(t) {
  const dir = mkdtempSync(join(tmpdir(), "goose-library-"));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  return join(dir, "test.wasm");
}

test("replay child messages, save live memory and redirect the entry point", (t) => {
  const file = output(t);
  const base = 65536 + 64;
  const messages = [Buffer.alloc(0), Buffer.alloc(5000, 7)];
  const launch = (setup) => {
    const host = setup((part) => part, (received, part) => received.push(part));
    const { memory, _start } = new WebAssembly.Instance(new WebAssembly.Module(binary)).exports;
    assert.equal(_start(), 0);
    const children = [];
    for (const payload of messages) {
      const handle = host.wt_fork();
      if (handle === 0n) {
        const size = Buffer.alloc(8);
        size.writeBigUInt64LE(BigInt(payload.length));
        host.wt_fork_send(0n, size);
        if (payload.length) host.wt_fork_send(0n, payload);
        return { code: 0 };
      }
      if (handle > 0n) children.push(handle);
    }
    for (const [i, handle] of children.entries()) {
      const parts = [];
      host.wt_fork_receive(handle, parts, 8n);
      host.wt_fork_receive(handle, parts, parts[0].readBigUInt64LE());
      assert.deepEqual(parts[1], messages[i]);
    }
    memory.grow(1n);
    new Uint8Array(memory.buffer)[8] = 89;
    new BigUint64Array(memory.buffer, 64, 4).set([BigInt(base + 3), 131072n, BigInt(base), BigInt(base + 4)]);
    new Uint8Array(memory.buffer, base, 4).set([1, 2, 3, 4]);
    host.wt_snapshot();
    return { code: 0, exports: { memory, "goose.region_count": { value: 1 }, "goose.region_meta": { value: 64n } } };
  };
  prepare(file, binary, launch);
  const image = readFileSync(file);
  const { _start, memory } = new WebAssembly.Instance(new WebAssembly.Module(image)).exports;
  assert.equal(_start(), 1);
  assert.equal(new Uint8Array(memory.buffer)[8], 89);
  assert.deepEqual([...new Uint8Array(memory.buffer, base, 4)], [1, 2, 3, 0]);
  assert.throws(() => prepare(file, binary, launch), { code: "EEXIST" });
  assert.throws(() => prepare(file, image, launch), /unprepared/);
});

test("reject a truncated library check reply before writing an image", (t) => {
  const file = output(t);
  const launch = (setup) => {
    const host = setup((part) => part);
    if (host.wt_fork() === 0n) host.wt_fork_send(0n, Buffer.alloc(7));
    return { code: 0 };
  };
  assert.throws(() => prepare(file, binary, launch), /invalid library check result/);
  assert.throws(() => readFileSync(file), { code: "ENOENT" });
});

// A wasm32 module of 2 GiB and a page, with its data in many pieces. The last one is where an i32.const is negative.
function pieces(list) {
  const data = list.map(([at, ...bytes]) => Buffer.concat([Buffer.from([0, 65]), leb(at | 0, true), Buffer.from([11]), block(Buffer.from(bytes))]));
  const section = (id, ...parts) => Buffer.concat([Buffer.from([id]), block(Buffer.concat(parts))]);
  return Buffer.concat([
    binary.subarray(0, 8), section(5, Buffer.from([1, 1]), leb(32769), leb(32769)),
    section(7, Buffer.from([1, 6]), Buffer.from("memory"), Buffer.from([2, 0])),
    section(12, leb(list.length)), section(10, leb(0)), section(11, leb(list.length), ...data), section(0, block(Buffer.from("end")), Buffer.from([1, 2])),
  ]);
}

const many = Array.from({ length: 200 }, (_, i) => [100 + 10 * i, 1 + i, 2]);
const list = [[8, 1, 2, 3], ...many, [60000, 4], [2 ** 31 - 2, 5, 6], [2 ** 31 + 7, 7, 8, 9]];

function contents(memory) {
  const all = new Uint8Array(memory.buffer);
  return [all.slice(0, 65536), all.slice(2 ** 31 - 65536)];
}

test("read code and data apart", (t) => {
  const file = output(t), module = pieces(list);
  writeFileSync(file, module);
  const parts = readInParts(fs, file);
  t.after(() => fs.closeSync(parts.file));
  assert.equal(parts.data.length, list.length);
  const whole = new WebAssembly.Instance(new WebAssembly.Module(module)).exports;
  const code = new WebAssembly.Module(parts.code);
  assert.deepEqual([...new Uint8Array(WebAssembly.Module.customSections(code, "end")[0])], [1, 2]);
  const { memory } = new WebAssembly.Instance(code).exports;
  assert.equal(new Uint8Array(memory.buffer)[8], 0);
  placeData(fs, parts, memory);
  assert.deepEqual(contents(memory), contents(whole.memory));

  // Other kinds of modules stay whole.
  const other = output(t);
  writeFileSync(other, binary);
  const same = readInParts(fs, other);
  t.after(() => fs.closeSync(same.file));
  assert.equal(same.data, undefined);
  assert.deepEqual(same.code, binary);
});

test("join data that lies close together", () => {
  const input = reader(pieces(list)), header = input.take(8), sections = [];
  while (input.left()) sections.push([input.take(1)[0], input.block()]);
  joinData(sections);
  const joined = Buffer.concat([header, ...sections.flatMap(([id, data]) => [Buffer.from([id]), block(data)])]);
  assert.equal(reader(sections.find(([id]) => id === 11)[1]).number(), 3);
  const memories = [joined, pieces(list)].map((module) => new WebAssembly.Instance(new WebAssembly.Module(module)).exports.memory);
  assert.deepEqual(contents(memories[0]), contents(memories[1]));
});
