// hints.mjs MODULE OUT COUNT TRACE... : adds a section that makes V8 optimize the COUNT functions first that the traces had first
import { readFileSync, writeFileSync } from "node:fs";
import { block, leb, reader } from "../tools/port/library.mjs";
const [file, out, count, ...traces] = process.argv.slice(2), places = new Map();
for (const t of traces) {
  let place = 0;
  for (const m of readFileSync(t, "latin1").matchAll(/function \S*?#(\d+).*? using TurboFan, took (\d+) /g)) {
    const i = Number(m[1]);
    if (!places.has(i)) places.set(i, []);
    places.get(i).push([place++, Number(m[2])]);
  }
}
const mean = (v, k) => v.reduce((s, x) => s + x[k], 0) / v.length;
const order = [...places].filter(([, v]) => v.length * 2 >= traces.length).sort(([, a], [, b]) => mean(a, 0) - mean(b, 0)).slice(0, Number(count));
console.log(out, order.length, "of", places.size, "ms", Math.round(order.reduce((s, [, v]) => s + mean(v, 1), 0) / 1000));
const list = order.map(([i], place) => [i, place]).sort((a, b) => a[0] - b[0]);
const input = reader(readFileSync(file)), parts = [input.take(8)];
while (input.left()) {
  const id = input.take(1), data = input.block();
  if (id[0] === 10) parts.push(Buffer.from([0]), block(Buffer.concat([block(Buffer.from("metadata.code.compilation_priority")), leb(list.length),
    ...list.map(([i, place]) => { const p = Buffer.concat([leb(1), leb(place)]); return Buffer.concat([leb(i), Buffer.from([0]), leb(p.length), p]); })])));
  parts.push(id, block(data));
}
writeFileSync(out, Buffer.concat(parts));
