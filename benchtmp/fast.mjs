// Runs the WebAssembly module of ts-goose in V8, to compare it with wtime-aot.
//
// V8=1 sh tools/port/build.sh TYPESCRIPT_TSC_DIR build/v8
// node tools/port/v8.mjs build/v8/tsc.wasm TSC_ARGUMENTS
// node tools/port/v8.mjs --prepare build/v8/tsc.wasm build/v8/library.wasm
//
// The native build needs more memory than V8 allows. There is no fork here, so one process does all the
// work, as in build/v8/tsc-plain without --allow-fork. It needs Node.js 24 or newer.
import * as fs from "node:fs";
import * as v8 from "node:v8";
import { parentPort } from "node:worker_threads";
import { Worker, isMainThread, workerData } from "node:worker_threads";

class Exit extends Error {
  constructor(code) {
    super("exit");
    this.code = code;
  }
}

// Fallback for goosew before --wasm-word-reserve. Each array has a region of the size in --wasm-stack-reserve, and region k
// starts at (k + 1) times that, except that region 0 starts below 2 GiB. The compiler keeps nearly everything in region 1,
// so all should be as large as fits. Regions 2 to 5 have a few bytes in arrays of small numbers, whose place is constant.
// The module looks up where the later ones start, so they can move to the room between regions 0 and 1.
const FIXED = 6;
function placeRegions(memory, exports) {
  const gap = 65536;
  const count = exports["goose.region_count"].value;
  const table = new BigUint64Array(memory.buffer, Number(exports["goose.region_meta"].value), count * 4);
  const reserve = Number(table[4 + 2]) / 2;
  if (FIXED * reserve > 2 ** 34 - 2 ** 23) throw new Error("build the module with a smaller --wasm-stack-reserve");
  const start = Number(table[1]) + gap;
  const size = Math.floor((reserve * 2 - start) / (count - FIXED) / gap) * gap;
  for (let region = FIXED; region < count; region++) {
    const base = start + (region - FIXED) * size;
    table[region * 4] = BigInt(base);
    table[region * 4 + 1] = BigInt(base + size - gap);
    table[region * 4 + 2] = BigInt(base);
  }
}

// Only older modules need to move the last regions to fit in 262144 pages.
function lowerMaximum(module) {
  let at = 8;
  const number = () => {
    let value = 0;
    for (let shift = 0; shift < 53 && at < module.length; shift += 7) {
      const byte = module[at++];
      value += (byte & 127) * 2 ** shift;
      if (byte < 128) return value;
    }
    throw new Error("malformed Wasm section or memory limits");
  };
  while (at < module.length) {
    const section = module[at++];
    const end = number() + at;
    if (section === 5) {
      at += 2; // one memory, and its flags
      number();
      const start = at;
      if (number() > 262144) {
        if (at - start !== 3) throw new Error("the maximum has another size than expected");
        module.set([0x80, 0x80, 0x10], start);
        return true;
      }
      return false;
    }
    at = end;
  }
  throw new Error("the module has no memory");
}

const times = [];
function execute(module, programArguments, relocate, trace, setup) {
  let memory, reserve, words;
  let output = [];
  const bytes = (pointer, length) => new Uint8Array(memory.buffer, Number(pointer), Number(length));
  // A copy, because the text decoder and the file system do not take all views of a memory this large.
  const copy = (pointer, length) => Buffer.from(bytes(pointer, length));
  const text = (pointer, length) => copy(pointer, length).toString();
  const append = (control, data) => bytes(reserve(control, BigInt(data.length)), data.length).set(data);
  const print = (value) => output.push(Buffer.from(String(value)));
  const attempt = (action) => {
    try {
      return action() === false ? 0 : 1;
    } catch {
      return 0;
    }
  };
  const writeAll = (descriptor, data) => {
    let pause;
    for (let at = 0; at < data.length;) {
      try {
        const n = fs.writeSync(descriptor, data, at);
        if (!n) throw new Error("write made no progress");
        at += n;
      } catch (error) {
        if (error.code === "EINTR") continue;
        if (error.code !== "EAGAIN" && error.code !== "EWOULDBLOCK") throw error;
        // A pipe can fill partway through a diagnostic. Give the reader
        // time to drain it, then resume at the first unwritten byte.
        pause ??= new Int32Array(new SharedArrayBuffer(4));
        Atomics.wait(pause, 0, 0, 1);
      }
    }
  };
  const flush = () => {
    writeAll(1, Buffer.concat(output));
    output = [];
  };
  // Module resolution probes many paths that don't exist.
  const stat = (pointer, length) => fs.statSync(text(pointer, length), { throwIfNoEntry: false });
  const storeStat = (path, target) => {
    const stat = fs.statSync(path, { bigint: true, throwIfNoEntry: false });
    if (!stat) return false;
    const view = new DataView(memory.buffer, target, 48);
    [stat.mode, stat.size, stat.mtimeNs, stat.ctimeNs, stat.ino, stat.dev].forEach((value, index) => view.setBigInt64(index * 8, BigInt.asIntN(64, value), true));
  };
  const answers = {
    write: (pointer, length) => output.push(copy(pointer, length)),
    print_i64: print,
    print_u64: (value) => print(BigInt.asUintN(64, value)),
    print_bool: (value) => print(value !== 0),
    newline: () => print("\n"),
    abort: (pointer, length, line) => {
      throw new Error(`${text(pointer, length)} (line ${line})`);
    },
    exit: (code) => {
      throw new Exit(code);
    },
    getcwd: (pointer, size) => {
      const path = Buffer.from(process.cwd() + "\0");
      if (path.length > Number(size)) return 0n;
      bytes(pointer, path.length).set(path);
      return pointer;
    },
    gs_os_realpath: (pointer, length, target, size) => {
      try {
        const path = Buffer.from(fs.realpathSync.native(text(pointer, length)));
        if (path.length >= Number(size)) return -1n;
        bytes(target, path.length).set(path);
        return BigInt(path.length);
      } catch {
        return -1n;
      }
    },
    wt_stat: (pointer, length, target) => attempt(() => storeStat(text(pointer, length), Number(target))),
    wt_path_kind: (pointer, length) => {
      const info = stat(pointer, length);
      return info?.isFile() ? 102 : info?.isDirectory() ? 100 : 0;
    },
    wt_list_kinds: (pointer, length, target, size) => {
      try {
        const kind = (entry) => (entry.isFile() ? "f" : entry.isDirectory() ? "d" : "?");
        const lines = fs.readdirSync(text(pointer, length), { withFileTypes: true }).filter((entry) => !entry.name.includes("\n"));
        const list = Buffer.from(lines.map((entry) => `${kind(entry)}${entry.name}\n`).join(""));
        if (list.length > Number(size)) return -1n;
        bytes(target, list.length).set(list);
        return BigInt(list.length);
      } catch {
        return -1n;
      }
    },
    ...setup?.(copy, append),
    wt_word_cas: (pointer, length, old, next) => {
      // This worker owns the memory. Growth detaches the old view.
      // host_CompareAndSwap widens two u32 operands to i64.
      if (!words?.byteLength) words = new Uint32Array(memory.buffer);
      const index = Number(pointer) / 4;
      const held = words[index];
      if (held === Number(old)) words[index] = Number(next);
      return BigInt(held);
    },
    wt_memory_share: () => 1,
    wt_processors: () => 1n,
    gs_os_is_terminal: () => 0,
    gs_os_read_file: (pointer, length, control) => attempt(() => append(control, fs.readFileSync(text(pointer, length)))),
    gs_os_write_file: (pointer, length, data, size) => attempt(() => fs.writeFileSync(text(pointer, length), copy(data, size))),
    gs_os_file_exists: (pointer, length) => attempt(() => stat(pointer, length)?.isFile() ?? false),
    gs_os_make_dir: (pointer, length) => attempt(() => fs.mkdirSync(text(pointer, length))),
    gs_os_is_dir: (pointer, length) => attempt(() => stat(pointer, length)?.isDirectory() ?? false),
    gs_os_list_dir: (pointer, length, control) =>
      attempt(() => append(control, Buffer.from(fs.readdirSync(text(pointer, length)).sort().map((name) => name + "\n").join("")))),
    gs_os_write_stdout: (pointer, length) => output.push(copy(pointer, length)),
    gs_os_write_stderr: (pointer, length) => writeAll(2, copy(pointer, length)),
    gs_os_flush_stdout: flush,
    gs_os_arg_count: () => BigInt(programArguments.length + 1),
    gs_os_arg: (index, control) => append(control, Buffer.from(["tsc", ...programArguments][Number(index)] ?? "")),
    gs_os_getenv: (pointer, length, control) => attempt(() => append(control, Buffer.from(process.env[text(pointer, length)]))),
    gs_os_time_ns: () => BigInt(Date.now()) * 1000000n,
  };
  const imports = {};
  const calls = trace && process.env.TS_GOOSE_COUNT_IMPORTS === "1" ? Object.create(null) : undefined;
  for (const { module: from, name } of WebAssembly.Module.imports(module)) {
    // A process that cannot fork does without the rest.
    imports[from] ??= {};
    const fn = answers[name] ?? (name === "wt_fork" ? () => -1n : /^wt_fork_(wait|poll)$/.test(name) ? () => 0n : () => 0);
    if (calls) calls[name] = 0;
    imports[from][name] = calls ? (...args) => { calls[name]++; return fn(...args); } : fn;
  }
  const t0 = performance.now();
  const { exports } = new WebAssembly.Instance(module, imports);
  memory = exports.memory;
  if (workerData.shared) parentPort.postMessage({ memory, table: Number(exports["goose.region_meta"].value), count: exports["goose.region_count"].value });
  const t1 = performance.now(), w = process.threadCpuUsage();
  reserve = exports["goose.reserve"];
  if (relocate) placeRegions(memory, exports);
  const cpu = trace && process.cpuUsage();
  const worker = trace && process.threadCpuUsage?.();
  const ready = trace && performance.now();
  let code = null;
  try {
    exports._start();
    code = 0;
  } catch (error) {
    if (!(error instanceof Exit)) throw error;
    code = error.code;
  } finally {
    const w2 = process.threadCpuUsage(w);
    times.push(`instance ${(t1 - t0).toFixed(0)}, run ${(performance.now() - t1).toFixed(0)} (cpu ${(w2.user / 1e3).toFixed(0)}+${(w2.system / 1e3).toFixed(0)} sys)`);
    // Keep the region sizes on a trap, including a data stack overflow.
    if (trace) trace({ exports, code, ready, cpu, worker, calls });
  }
  flush();
  return { code, exports };
}


async function run(file, programArguments) {
  const s = performance.now();
  const module = workerData.module ?? new WebAssembly.Module(fs.readFileSync(file));
  times.push(`module ${(performance.now() - s).toFixed(0)}`);
  let code;
  for (let i = 0; i < Number(process.env.REPEAT || 1); i++) code = execute(module, programArguments, false).code;
  if (process.env.TIMES) fs.appendFileSync(process.env.TIMES, `${process.env.NAME ?? ""} ${times.join(" | ")} | since start ${(performance.timeOrigin + performance.now() - Number(process.env.T0 || 0)).toFixed(0)}\n`);
  return code;
}

// Shared memory has one more bit in the flags of its limits.
function share(binary) {
  let at = 8;
  const number = () => { let v = 0; for (let k = 1; ; k *= 128) { const x = binary[at++]; v += (x & 127) * k; if (x < 128) return v; } };
  while (at < binary.length) {
    const section = binary[at++], end = number() + at;
    if (section === 5) { if (binary[at] !== 1 || binary[at + 1] !== 1) throw new Error("limits"); binary[at + 1] = 3; return; }
    at = end;
  }
}

function makePages({ memory, table, count }) {
  const ahead = Number(process.env.PREFAULT) * 2 ** 20, words = new Int32Array(memory.buffer), regions = new BigInt64Array(memory.buffer, table, count * 4);
  const done = Array.from({ length: count }, (_, i) => Number(Atomics.load(regions, 4 * i)));
  const tick = () => {
    for (let i = 0; i < count; i++) {
      const top = Number(Atomics.load(regions, 4 * i));
      if (top - Number(regions[4 * i + 2]) < 2 ** 16) continue;
      if (done[i] < top) done[i] = top;
      const end = Math.min(top + ahead, Number(regions[4 * i + 1]));
      for (let p = Math.ceil(done[i] / 4096) * 4096; p < end; p += 4096) Atomics.or(words, p / 4, 0);
      done[i] = Math.max(done[i], end);
    }
    timer = setTimeout(tick, 1);
  };
  tick();
}
let timer;

if (isMainThread) {
  const args = process.argv.slice(2);
  const prepare = args[0] === "--prepare";
  if (prepare && (args.length !== 3 || !args[2])) throw new Error("usage: v8.mjs --prepare MODULE OUTPUT");
  const [file, ...programArguments] = prepare ? [args[1], "--write-image", "stdlib"] : args;
  const image = prepare ? args[2] : undefined;
  // The checker recurses deeper than the stack of the main thread allows.
  for (const f of (process.env.FLAGS ?? "").split(" ").filter(Boolean)) v8.setFlagsFromString(f);
  let module;
  if (process.env.PGO || process.env.PREFAULT) {
    const binary = fs.readFileSync(file), at = process.cwd();
    if (process.env.PGO) { v8.setFlagsFromString("--experimental-wasm-pgo-from-file"); process.chdir(process.env.PGO); }
    if (process.env.PREFAULT) share(binary);
    module = new WebAssembly.Module(binary);
    process.chdir(at);
  }
  const worker = new Worker(new URL(import.meta.url), { workerData: { file, programArguments, image, module, shared: !!process.env.PREFAULT }, resourceLimits: { stackSizeMb: 900, maxOldGenerationSizeMb: 4096 } });
  worker.on("error", (error) => {
    console.error(error);
    process.exitCode = 70;
  });
  worker.on("message", makePages);
  worker.on("exit", () => clearTimeout(timer));
  worker.on("exit", (code) => (process.exitCode ||= code));
} else if (workerData.batch) {
  const { checkMany } = await import("./check-v8.mjs");
  checkMany(lowerMaximum, execute);
} else {
  process.exit(await run(workerData.file, workerData.programArguments, workerData.image));
}
