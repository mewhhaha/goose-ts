import assert from "node:assert/strict";
import test from "node:test";

import { allocations } from "./allocations.mjs";

// Forward two i64 parameters through a real Wasm frame to env.sample.
const forward = new WebAssembly.Module(Buffer.from([
  0, 97, 115, 109, 1, 0, 0, 0,
  1, 7, 1, 96, 2, 126, 126, 1, 127,
  2, 14, 1, 3, ...Buffer.from("env"), 6, ...Buffer.from("sample"), 0, 0,
  3, 2, 1, 0,
  7, 7, 1, 3, ...Buffer.from("run"), 0, 1,
  10, 10, 1, 8, 0, 32, 0, 32, 1, 16, 0, 11,
]));

test("weight a large allocation by its marks and verify the word total", () => {
  const { imports, report } = allocations(8191);
  assert.equal(imports.wt_word_phase(), 8191n);
  const { run } = new WebAssembly.Instance(forward, { env: { sample: imports.wt_word_sample } }).exports;
  run(1n, 1n);
  run(2n, 20000n);
  const profile = report({ wt_word_requests: () => 2n, wt_word_total: () => 20001n });
  assert.equal(profile.marks, 3);
  assert.match(profile.frames[0], /wasm-function\[1\]/);
  assert.deepEqual(profile.sites, [{ stack: [0], events: 2, marks: 3, largeWords: 20000 }]);
  assert.throws(() => report({ wt_word_requests: () => 2n, wt_word_total: () => 30000n }), /count mismatch/);
  for (const bad of [NaN, 0.1, -1, 8192]) assert.throws(() => allocations(bad), RangeError);
});
