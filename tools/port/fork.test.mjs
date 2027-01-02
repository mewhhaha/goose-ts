import assert from "node:assert/strict";
import test from "node:test";

import { Forker, makeCommon } from "./fork.mjs";

const MIB = 1 << 20, WORDS = 1;

// Two checkers with nothing but the table of the regions, and the length of the array of words.
function checkers() {
  const common = makeCommon(2);
  return [0, 1].map((rank) => {
    const forker = new Forker(common, rank), base = Array.from({ length: 8 }, (_, i) => (i ? 2560 + 256 * (i - 2) : 128) * MIB);
    base[WORDS] = 512 * MIB;
    Object.assign(forker, { base, stride: 256 * MIB, pooled: true, headers: [0, 0], table: new BigUint64Array(32), small: new BigUint64Array(2) });
    const [at, size] = forker.lane(WORDS, 3 + rank);
    forker.small[1] = BigInt((at - base[WORDS]) / 4);
    forker.table.set([BigInt(at), BigInt(at + size)], 4 * WORDS);
    return forker;
  });
}

const length = (forker) => Number(forker.small[1]);

test("checkers take pieces of one pool", () => {
  const [a, b] = checkers();
  const first = length(a), second = length(b);
  assert.equal(second - first, 4 * MIB);
  assert.equal(a.growLane(first + 1000), 1);
  assert.equal(length(a), first + 1000);
  // The next piece belongs to the other one, so a goes on behind it.
  const before = length(a);
  assert.equal(a.growLane(first + 4 * MIB + 1000), 2);
  assert.equal(length(a), first + 8 * MIB);
  assert.ok(length(a) > before);
  assert.equal(a.growLane(length(a) + 1000), 1);
  // Nobody took the piece after that, so a can go on where it is.
  const start = length(a) - 1000;
  assert.equal(a.growLane(start + 5 * MIB), 1);
  assert.equal(length(a), start + 5 * MIB);
  // A large value fits into what it gets.
  const large = 40 * MIB, from = length(b);
  assert.equal(b.growLane(from + large), 2);
  assert.ok(length(b) > length(a));
  assert.equal(b.growLane(length(b) + large), 1);
});

test("the pool ends before the next region", () => {
  const [a] = checkers();
  let size = 0;
  for (let answer; (answer = a.growLane(length(a) + 4 * MIB)); ) if (answer === 1) size += 16;
  assert.ok(size > 1400 && size < 1552, `${size} MiB`);
  assert.ok(a.base[WORDS] + length(a) * 4 <= a.base[WORDS + 1]);
});
