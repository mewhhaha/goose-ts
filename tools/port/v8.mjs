// Runs the WebAssembly module of ts-goose in V8, to compare it with wtime-aot.
//
// V8=1 sh tools/port/build.sh TYPESCRIPT_TSC_DIR build/v8
// node tools/port/v8.mjs build/v8/tsc.wasm TSC_ARGUMENTS
// node tools/port/v8.mjs --prepare build/v8/tsc.wasm build/v8/library.wasm
//
// The native build needs more memory than V8 allows. There is no fork here, so one process does all the
// work, as in build/v8/tsc-plain without --allow-fork. It needs Node.js 24 or newer.
import * as fs from "node:fs";
import { availableParallelism } from "node:os";
import { setFlagsFromString } from "node:v8";
import { MessageChannel, Worker, isMainThread, parentPort, workerData } from "node:worker_threads";
import { FORKS, Forker, THREADS, finish, makeCommon, nextMessage, serve, wake } from "./fork.mjs";
import { placeData, readInParts } from "./library.mjs";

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

function execute(module, programArguments, relocate, trace, setup, parts) {
  return instantiate(module, programArguments, relocate, trace, setup, undefined, parts).run();
}

// A forker lets the program run in several threads, see fork.mjs. Its children can use one instance for several runs.
// parts has the data if the module comes without, see readInParts.
function instantiate(module, programArguments, relocate, trace, setup, forker, parts) {
  let memory, reserve, words;
  let output = [];
  const bytes = (pointer, length) => new Uint8Array(memory.buffer, Number(pointer), Number(length));
  // A copy, because the text decoder and the file system do not take all views of a memory this large.
  const copy = (pointer, length) => Buffer.from(bytes(pointer, length));
  const text = (pointer, length) => copy(pointer, length).toString();
  const append = (control, data) => bytes(reserve(control, BigInt(data.length)), data.length).set(data);
  // Straight into memory, because a copy of every file costs more than reading it.
  const readFile = (path, control) => {
    const file = fs.openSync(path);
    try {
      const info = fs.fstatSync(file);
      if (!info.isFile() || !info.size) return append(control, fs.readFileSync(file));
      const target = bytes(reserve(control, BigInt(info.size)), info.size);
      for (let at = 0; at < target.length; ) {
        const n = fs.readSync(file, target, at, target.length - at, null);
        if (!n) return false; // it got shorter meanwhile
        at += n;
      }
    } finally {
      fs.closeSync(file);
    }
  };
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
  const flush = (end) => {
    // With several processes, the first one prints when all went well.
    if (forker && !end) return;
    if (forker?.failed()) return;
    if (forker) writeAll(2, Buffer.concat(forker.errors));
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
    wt_share_words: () => 0n,
    wt_processors: () => 1n,
    gs_os_is_terminal: () => 0,
    gs_os_read_file: (pointer, length, control) => attempt(() => readFile(text(pointer, length), control)),
    gs_os_write_file: (pointer, length, data, size) => attempt(() => fs.writeFileSync(text(pointer, length), copy(data, size))),
    gs_os_file_exists: (pointer, length) => attempt(() => stat(pointer, length)?.isFile() ?? false),
    gs_os_make_dir: (pointer, length) => attempt(() => fs.mkdirSync(text(pointer, length))),
    gs_os_is_dir: (pointer, length) => attempt(() => stat(pointer, length)?.isDirectory() ?? false),
    gs_os_list_dir: (pointer, length, control) =>
      attempt(() => append(control, Buffer.from(fs.readdirSync(text(pointer, length)).sort().map((name) => name + "\n").join("")))),
    gs_os_write_stdout: (pointer, length) => output.push(copy(pointer, length)),
    gs_os_write_stderr: (pointer, length) => forker ? forker.errors.push(copy(pointer, length)) : writeAll(2, copy(pointer, length)),
    gs_os_flush_stdout: () => flush(false),
    gs_os_arg_count: () => BigInt(programArguments.length + 1),
    gs_os_arg: (index, control) => append(control, Buffer.from(["tsc", ...programArguments][Number(index)] ?? "")),
    gs_os_getenv: (pointer, length, control) => attempt(() => append(control, Buffer.from(process.env[text(pointer, length)]))),
    gs_os_time_ns: () => BigInt(Date.now()) * 1000000n,
    ...forker?.imports({ bytes, append }),
  };
  const imports = {};
  const calls = trace && process.env.TS_GOOSE_COUNT_IMPORTS === "1" ? Object.create(null) : undefined;
  for (const { module: from, name } of WebAssembly.Module.imports(module)) {
    // A process that cannot fork does without the rest.
    imports[from] ??= {};
    const fn = answers[name] ?? (name === "wt_fork" ? () => -1n : /^wt_fork_(wait|poll)$/.test(name) ? () => 0n : () => 0);
    if (calls) calls[name] = 0;
    imports[from][name] = calls ? (...args) => { calls[name]++; return fn(...args); } : forker ? forker.counted(name, fn) : fn;
  }
  const { exports } = new WebAssembly.Instance(module, imports);
  memory = exports.memory;
  if (parts?.data) placeData(fs, parts, memory);
  reserve = exports["goose.reserve"];
  if (relocate) placeRegions(memory, exports);
  return { exports, run };

  function run(child) {
    const cpu = trace && process.cpuUsage();
    const worker = trace && process.threadCpuUsage?.();
    const ready = trace && performance.now();
    let code = null;
    try {
      if (forker) {
        forker.start(exports, { bytes }, child);
        forker.run(exports._start);
      } else exports._start();
      code = 0;
    } catch (error) {
      if (!(error instanceof Exit)) throw error;
      code = error.code;
    } finally {
      forker?.end(code);
      // Keep the region sizes on a trap, including a data stack overflow.
      if (trace) trace({ exports, code, ready, cpu, worker, calls });
    }
    flush(true);
    return { code, exports };
  }
}

async function run(file, programArguments, image) {
  const trace = !image && process.env.TS_GOOSE_TRACE;
  const started = trace && performance.now();
  const binary = fs.readFileSync(file);
  const relocate = lowerMaximum(binary);
  const loaded = trace && performance.now();
  const module = new WebAssembly.Module(binary);
  const compiled = trace && performance.now();
  let samples;
  if (WebAssembly.Module.exports(module).some(({ name }) => name === "wt_word_total")) {
    if (!trace) throw new Error("allocation profiling needs TS_GOOSE_TRACE and an unprepared module");
    const { allocations } = await import("./allocations.mjs");
    const offset = process.env.TS_GOOSE_ALLOC_OFFSET;
    samples = allocations(offset === undefined ? undefined : Number(offset));
  }
  const launch = (setup) => execute(module, programArguments, relocate, trace && record, setup);
  if (image) {
    const { prepare } = await import("./library.mjs");
    prepare(image, binary, launch);
    return 0;
  }
  return launch(samples && (() => samples.imports)).code;

  function record({ exports, code, ready, cpu, worker, calls }) {
    // Lazy compilation and tier-up during _start are part of runMs.
    const finished = performance.now();
    const runWorkerCpuUs = worker && process.threadCpuUsage(worker);
    const runProcessCpuUs = process.cpuUsage(cpu);
    const count = exports["goose.region_count"].value;
    const table = new BigUint64Array(exports.memory.buffer, Number(exports["goose.region_meta"].value), count * 4);
    const regions = (field) => Array.from({ length: count }, (_, i) => Number(table[4 * i + field] - table[4 * i + 2]));
    fs.writeFileSync(trace, JSON.stringify({
      node: process.version, v8: process.versions.v8, wasmBytes: binary.length, code, relocate,
      readMs: loaded - started, moduleMs: compiled - loaded, instanceMs: ready - compiled,
      runMs: finished - ready, runWorkerCpuUs, runProcessCpuUs, importCalls: calls,
      allocations: samples?.report(exports),
      regionBytesAtExit: regions(0), regionCapacityBytes: regions(1)
    }) + "\n", { flag: "wx" });
  }
}

const limits = { stackSizeMb: 900, maxOldGenerationSizeMb: 4096 };

// Runs a program that can fork: one thread starts it, and others wait for its forks.
function start(parts, programArguments) {
  // Threads that start from now on have WebAssembly.MemoryMapDescriptor.
  setFlagsFromString("--experimental-wasm-memory-control");
  const common = makeCommon(THREADS);
  const channels = Array.from({ length: THREADS - 1 }, () => new MessageChannel());
  const thread = (rank, ports) => {
    const worker = new Worker(new URL(import.meta.url), {
      workerData: { rank, programArguments, common, ports }, transferList: ports, resourceLimits: limits, trackUnmanagedFds: false,
    });
    worker.on("error", (error) => {
      console.error(error);
      process.exit(70);
    });
    return worker;
  };
  const first = thread(0, channels.map(({ port1 }) => port1));
  first.on("exit", (code) => process.exit(code));
  const others = channels.map(({ port2 }, i) => thread(i + 1, [port2]));
  const { code, data, file } = parts;
  const module = new WebAssembly.Module(code);
  wake(common, 0, first, { module, parts: { data, file }, unwinds: new Uint32Array(WebAssembly.Module.customSections(module, FORKS)[0]) });
  others.forEach((worker, i) => wake(common, i + 1, worker, { module }));
}

// The same in one of its threads.
function runThread({ rank, programArguments, common, ports }) {
  const message = nextMessage(common, rank, parentPort);
  if (!message) return 0;
  const { module, unwinds, parts } = message;
  if (rank > 0) {
    // The data comes with the copy of the first thread's memory.
    const forker = new Forker(common, rank);
    const { run } = instantiate(module, programArguments, false, undefined, undefined, forker); // before the program needs it
    serve(forker, ports[0], run);
    return 0;
  }
  const forker = new Forker(common, 0, (thread, child) => wake(common, thread, ports[thread - 1], child), new Set(unwinds));
  let code;
  try {
    ({ code } = instantiate(module, programArguments, false, undefined, undefined, forker, parts).run());
  } catch (error) {
    forker.fail(error);
  }
  finish(common);
  // The processes can need more memory than one. Nothing has been printed yet.
  return forker.failed() ? execute(module, programArguments, false, undefined, undefined, parts).code : code;
}

if (isMainThread) {
  const args = process.argv.slice(2);
  const prepare = args[0] === "--prepare";
  if (prepare && (args.length !== 3 || !args[2])) throw new Error("usage: v8.mjs --prepare MODULE OUTPUT");
  const [file, ...programArguments] = prepare ? [args[1], "--write-image", "stdlib"] : args;
  const image = prepare ? args[2] : undefined;
  const several = !prepare && !process.env.TS_GOOSE_TRACE && process.platform === "linux" && availableParallelism() > 1 && !programArguments.includes("--singleThreaded");
  const parts = several && readInParts(fs, file);
  // optimize.mjs puts this section at the end.
  if (several && parts.code.lastIndexOf(FORKS) >= 0) start(parts, programArguments);
  else {
    // The checker recurses deeper than the stack of the main thread allows.
    const worker = new Worker(new URL(import.meta.url), { workerData: { file, programArguments, image }, resourceLimits: limits });
    worker.on("error", (error) => {
      console.error(error);
      process.exitCode = 70;
    });
    worker.on("exit", (code) => (process.exitCode ||= code));
  }
} else if (workerData.common) {
  process.exit(runThread(workerData));
} else if (workerData.batch) {
  const { checkMany } = await import("./check-v8.mjs");
  checkMany(lowerMaximum, execute);
} else {
  process.exit(await run(workerData.file, workerData.programArguments, workerData.image));
}
