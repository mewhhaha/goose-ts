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

// A pipe between two workers: bytes read, bytes written, closed, and the exit code of the sender.
const SIZE = 1 << 20;
class Pipe {
  constructor(shared, bell) { this.state = new Int32Array(shared, 0, 4); this.data = new Uint8Array(shared, 16); this.bell = bell; }
  send(from) {
    const { state, data, bell } = this;
    for (let at = 0; at < from.length;) {
      const read = Atomics.load(state, 0), written = Atomics.load(state, 1), room = SIZE - ((written - read) | 0);
      if (!room) { Atomics.wait(state, 0, read); continue; }
      const start = written & (SIZE - 1), n = Math.min(room, from.length - at, SIZE - start);
      data.set(from.subarray(at, at + n), start);
      Atomics.store(state, 1, (written + n) | 0); Atomics.notify(state, 1);
      Atomics.add(bell, 0, 1); Atomics.notify(bell, 0);
      at += n;
    }
  }
  receive(size) {
    const { state, data } = this, out = Buffer.allocUnsafe(size);
    for (let at = 0; at < size;) {
      const read = Atomics.load(state, 0), closed = Atomics.load(state, 2), written = Atomics.load(state, 1), ready = (written - read) | 0;
      if (!ready) { if (closed) return undefined; Atomics.wait(state, 1, written); continue; }
      const start = read & (SIZE - 1), n = Math.min(ready, size - at, SIZE - start);
      out.set(data.subarray(start, start + n), at);
      Atomics.store(state, 0, (read + n) | 0); Atomics.notify(state, 0);
      at += n;
    }
    return out;
  }
  ready() { return Atomics.load(this.state, 1) !== Atomics.load(this.state, 0) || Atomics.load(this.state, 2); }
  close(code) { Atomics.store(this.state, 3, code); Atomics.store(this.state, 2, 1); Atomics.add(this.state, 1, 0); Atomics.notify(this.state, 1); Atomics.add(this.bell, 0, 1); Atomics.notify(this.bell, 0); }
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
    if (!workerData.rank) writeAll(1, Buffer.concat(output));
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
  const { rank, bells: shared, pipes } = workerData;
  const bells = shared.map((b) => new Int32Array(b));
  let forks = 0, forks0 = 0, cpu0;
  // Pipe 2k-1 goes to worker k, and 2k comes from it.
  const made = pipes.map((p, i) => new Pipe(p, bells[i % 2 ? 0 : (i + 2) / 2]));
  const pipe = (handle, out) => rank ? made[2 * rank - (out ? 1 : 2)] : made[2 * Number(handle) - (out ? 2 : 1)];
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
    wt_memory_share: () => 0,
    wt_processors: () => BigInt(workerData.count),
    wt_fork: () => {
      if (++forks >= workerData.count || (rank && forks > rank)) return -1n;
      if (!forks0) { forks0 = performance.now(); cpu0 = process.threadCpuUsage(); }
      return forks === rank ? 0n : BigInt(forks);
    },
    wt_fork_send: (handle, pointer, length) => { pipe(handle, true).send(bytes(pointer, length)); return 1; },
    wt_fork_receive: (handle, control, size) => { const data = pipe(handle, false).receive(Number(size)); return data ? (append(control, data), 1) : 0; },
    wt_fork_poll: (timeout) => {
      for (;;) {
        const seen = Atomics.load(bells[rank], 0);
        for (let k = 1; k <= Math.min(forks, workerData.count - 1); k++) if (!rank && pipe(k, false).ready()) return BigInt(k);
        if (timeout >= 0n || rank) return 0n;
        Atomics.wait(bells[rank], 0, seen);
      }
    },
    wt_fork_wait: (handle) => { const { state } = pipe(handle, false); while (!Atomics.load(state, 2)) Atomics.wait(state, 1, Atomics.load(state, 1), 5); return BigInt(Atomics.load(state, 3)); },
    wt_fork_detach: () => 1,
    gs_os_is_terminal: () => 0,
    gs_os_read_file: (pointer, length, control) => attempt(() => append(control, fs.readFileSync(text(pointer, length)))),
    gs_os_write_file: (pointer, length, data, size) => attempt(() => fs.writeFileSync(text(pointer, length), copy(data, size))),
    gs_os_file_exists: (pointer, length) => attempt(() => stat(pointer, length)?.isFile() ?? false),
    gs_os_make_dir: (pointer, length) => attempt(() => fs.mkdirSync(text(pointer, length))),
    gs_os_is_dir: (pointer, length) => attempt(() => stat(pointer, length)?.isDirectory() ?? false),
    gs_os_list_dir: (pointer, length, control) =>
      attempt(() => append(control, Buffer.from(fs.readdirSync(text(pointer, length)).sort().map((name) => name + "\n").join("")))),
    gs_os_write_stdout: (pointer, length) => output.push(copy(pointer, length)),
    gs_os_write_stderr: (pointer, length) => { if (!workerData.rank || process.env.LOUD) writeAll(2, copy(pointer, length)); },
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
    const fn = answers[name] ?? (() => 0);
    if (calls) calls[name] = 0;
    imports[from][name] = calls ? (...args) => { calls[name]++; return fn(...args); } : fn;
  }
  const { exports } = new WebAssembly.Instance(module, imports);
  const t1 = performance.now();
  memory = exports.memory;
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
    if (rank) made[2 * rank - 1].close(code ?? 70);
    const t2 = performance.now(), c2 = process.threadCpuUsage(cpu0);
    times.push(`rank ${rank}: to fork ${(forks0 - t1).toFixed(0)}, after ${(t2 - forks0).toFixed(0)} (cpu ${((c2.user + c2.system) / 1e3).toFixed(0)}), forks ${forks}`);
    // Keep the region sizes on a trap, including a data stack overflow.
    if (trace) trace({ exports, code, ready, cpu, worker, calls });
  }
  flush();
  return { code, exports };
}


if (isMainThread) {
  const [file, ...programArguments] = process.argv.slice(2), count = Number(process.env.WORKERS || 4);
  for (const f of (process.env.FLAGS ?? "").split(" ").filter(Boolean)) v8.setFlagsFromString(f);
  const module = new WebAssembly.Module(fs.readFileSync(file));
  const bells = Array.from({ length: count }, () => new SharedArrayBuffer(4)), pipes = Array.from({ length: 2 * (count - 1) }, () => new SharedArrayBuffer(16 + SIZE));
  for (let rank = 0; rank < count; rank++) {
    const worker = new Worker(new URL(import.meta.url), { workerData: { module, programArguments, rank, count, bells, pipes }, resourceLimits: { stackSizeMb: 900, maxOldGenerationSizeMb: 4096 } });
    worker.on("error", (error) => { if (!rank || process.env.LOUD) console.error(rank, error); if (!rank) process.exit(70); });
    if (!rank) worker.on("exit", (code) => process.exit(code));
  }
} else {
  const { code } = execute(workerData.module, workerData.programArguments, false);
  if (process.env.TIMES) fs.appendFileSync(process.env.TIMES, `${process.env.NAME ?? ""} ${times.join(" | ")} | since start ${(performance.timeOrigin + performance.now() - Number(process.env.T0 || 0)).toFixed(0)}\n`);
  process.exit(code);
}
