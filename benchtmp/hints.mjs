// hints.mjs MODULE OUT TRACE... : adds a section that makes V8 optimize the functions from the traces at once
import { readFileSync, writeFileSync } from "node:fs";
import { block, leb, reader } from "../tools/port/library.mjs";
const [file, out, ...traces] = process.argv.slice(2), hot = new Map();
const total = { Liftoff: [0, 0], TurboFan: [0, 0] };
for (const t of traces) for (const m of readFileSync(t, "latin1").matchAll(/function \S*?#(\d+).*? using (\w+), took (\d+) /g)) {
  if (total[m[2]]) { total[m[2]][0]++; total[m[2]][1] += Number(m[3]) / 1000; }
  if (m[2] === "TurboFan") hot.set(Number(m[1]), (hot.get(Number(m[1])) ?? 0) + 1);
}
const list = [...hot].filter(([, n]) => n * 2 >= traces.length).map(([i]) => i).sort((a, b) => a - b);
console.log(file, "traces", traces.length, JSON.stringify(total), "hot functions", hot.size, "kept", list.length);
const input = reader(readFileSync(file)), parts = [input.take(8)];
while (input.left()) {
  const id = input.take(1), data = input.block();
  if (id[0] === 10) parts.push(Buffer.from([0]), block(Buffer.concat([block(Buffer.from("metadata.code.compilation_priority")), leb(list.length),
    ...list.map((i) => Buffer.concat([leb(i), Buffer.from([0, 2, 0, 0])]))])));
  parts.push(id, block(data));
}
writeFileSync(out, Buffer.concat(parts));
