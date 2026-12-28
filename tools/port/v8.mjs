// Runs the WebAssembly module of ts-goose in V8, to compare it with wtime-aot.
//
// STACK_RESERVE=2728M sh tools/port/build.sh TYPESCRIPT_TSC_DIR build/v8
// node tools/port/v8.mjs build/v8/tsc.wasm TSC_ARGUMENTS
//
// Without STACK_RESERVE the module needs more memory than V8 allows. There is no fork here, so one process does all the
// work, as in build/v8/tsc-plain without --allow-fork. It needs Node.js 24 or newer.
import * as fs from "node:fs";
import { Worker, isMainThread, workerData } from "node:worker_threads";

class Exit extends Error {
  constructor(code) {
    super("exit");
    this.code = code;
  }
}

// V8 has at most 16 GiB for a module. Each growable array has a region of the size in --wasm-stack-reserve, and region k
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

// The module declares room for all regions where the compiler put them. V8 refuses more than 262144 pages.
function lowerMaximum(module) {
  let at = 8;
  const number = () => {
    let value = 0;
    for (let shift = 0; ; shift += 7) {
      const byte = module[at++];
      value += (byte & 127) * 2 ** shift;
      if (byte < 128) return value;
    }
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
      }
      return module;
    }
    at = end;
  }
  throw new Error("the module has no memory");
}

function run(file, programArguments) {
  let memory, reserve;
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
    for (let at = 0; at < data.length;) {
      at += fs.writeSync(descriptor, data, at);
    }
  };
  const flush = () => {
    writeAll(1, Buffer.concat(output));
    output = [];
  };
  const storeStat = (path, target) => {
    const stat = fs.statSync(path, { bigint: true });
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
    wt_word_cas: (pointer, length, old, next) => {
      const word = new Uint32Array(memory.buffer, Number(pointer), 1);
      const held = word[0];
      if (held === Number(old & 0xffffffffn)) word[0] = Number(next & 0xffffffffn);
      return BigInt(held);
    },
    wt_memory_share: () => 1,
    wt_processors: () => 1n,
    gs_os_is_terminal: () => 0,
    gs_os_read_file: (pointer, length, control) => attempt(() => append(control, fs.readFileSync(text(pointer, length)))),
    gs_os_write_file: (pointer, length, data, size) => attempt(() => fs.writeFileSync(text(pointer, length), copy(data, size))),
    gs_os_file_exists: (pointer, length) => attempt(() => fs.statSync(text(pointer, length)).isFile()),
    gs_os_make_dir: (pointer, length) => attempt(() => fs.mkdirSync(text(pointer, length))),
    gs_os_is_dir: (pointer, length) => attempt(() => fs.statSync(text(pointer, length)).isDirectory()),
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
  const module = new WebAssembly.Module(lowerMaximum(fs.readFileSync(file)));
  const imports = {};
  for (const { module: from, name } of WebAssembly.Module.imports(module)) {
    // A process that cannot fork does without the rest.
    imports[from] ??= {};
    imports[from][name] = answers[name] ?? (name === "wt_fork" ? () => -1n : /^wt_fork_(wait|poll)$/.test(name) ? () => 0n : () => 0);
  }
  const { exports } = new WebAssembly.Instance(module, imports);
  memory = exports.memory;
  reserve = exports["goose.reserve"];
  placeRegions(memory, exports);
  let code = 0;
  try {
    exports._start();
  } catch (error) {
    if (!(error instanceof Exit)) throw error;
    code = error.code;
  }
  flush();
  return code;
}

if (isMainThread) {
  const [file, ...programArguments] = process.argv.slice(2);
  // The checker recurses deeper than the stack of the main thread allows.
  const worker = new Worker(new URL(import.meta.url), { workerData: { file, programArguments }, resourceLimits: { stackSizeMb: 900, maxOldGenerationSizeMb: 4096 } });
  worker.on("error", (error) => {
    console.error(error);
    process.exitCode = 70;
  });
  worker.on("exit", (code) => (process.exitCode ||= code));
} else {
  process.exit(run(workerData.file, workerData.programArguments));
}
