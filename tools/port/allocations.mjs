// Only loaded by v8.mjs for a module built with ALLOC_PROFILE=1.
// One sampled word represents 8192 consecutive words of allocation traffic.
const step = 8192;

export function allocations(offset = Math.floor(Math.random() * step)) {
  if (!Number.isInteger(offset) || offset < 0 || offset >= step) {
    throw new RangeError("TS_GOOSE_ALLOC_OFFSET must be an integer from 0 to 8191");
  }
  Error.stackTraceLimit = 20;
  const frames = new Map(), sites = new Map();
  function sample(hits, size) {
    // Keep distinct call sites inside a function. Intern the frames so a trace
    // of a large project fits in a few MiB. The innermost frame comes first.
    const stack = [];
    for (const line of new Error().stack.split("\n")) {
      if (!line.includes("wasm-function[")) continue;
      const frame = line.trim().slice(3);
      if (!frames.has(frame)) frames.set(frame, frames.size);
      stack.push(frames.get(frame));
    }
    if (!stack.length) throw new Error("allocation sample without Wasm frames");
    const key = stack.join();
    const site = sites.get(key) ?? { stack, marks: 0, events: 0, largeWords: 0 };
    site.marks += Number(hits);
    site.events++;
    // Every request at least as large as the step is observed.
    if (size >= step) site.largeWords += Number(size);
    sites.set(key, site);
    return 0;
  }
  function report(exports) {
    const requests = Number(exports.wt_word_requests());
    const words = Number(exports.wt_word_total());
    const marks = [...sites.values()].reduce((sum, s) => sum + s.marks, 0);
    if (marks !== Math.floor((words + offset) / step)) throw new Error("allocation sample count mismatch");
    return { offset, step, requests, words, marks, frames: [...frames.keys()], sites: [...sites.values()] };
  }
  return { imports: { wt_word_sample: sample, wt_word_phase: () => BigInt(offset) }, report };
}
