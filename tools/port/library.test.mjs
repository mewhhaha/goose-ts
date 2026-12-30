import assert from "node:assert/strict";
import { mkdtempSync, readFileSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import test from "node:test";

import { memoryLimit, prepare } from "./library.mjs";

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
