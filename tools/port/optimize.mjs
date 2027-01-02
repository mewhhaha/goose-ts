// Optional build step for V8. Accept only the bounded memory64 modules
// from the port. Lower to wasm32 only when the entire layout already fits.
// A module that is lowered can also fork, see fork.mjs.
import { spawnSync } from "node:child_process";
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { FORKS } from "./fork.mjs";
import { block, leb, memoryLimit, reader } from "./library.mjs";

// Every function that can be on the stack when the program forks. wasm-opt inlines some of them into others. Asyncify changes
// only these. If another one is there, fork.mjs notices, and the program goes on without that fork.
const WAITING = [
  "wt_resume", "main_Resume", "main_load", "task_run", "compiler_NewProgram", "compiler_processAllProgramFiles",
  "parsers_start", "parsers_send", "filesParser_start", "filesParser_parse", "CompilerHost_GetSourceFile",
  "fileLoader_parseSourceFile", "checkerPool_createCheckers", "Program_GetGlobalDiagnostics",
  "Program_collectCheckerDiagnosticsFromFiles", "Program_collectCheckerDiagnostics",
  "compiler_GetDiagnosticsOfAnyProgram", "compiler_GetDiagnosticsOfAnyProgram_fn1", "Program_Emit",
  "compiler_startWorkers", "checkerPool_createCheckers_fn1", "Once_Do_checkerPool_createCheckers_fn1",
  "checkerPool_GetGlobalDiagnostics", "ProgramLike_GetGlobalDiagnostics",
];

// A function in place of the import wt_word_cas, because a call to JavaScript would cost far more than the instruction.
const SWAP = `(module
  (import "program" "memory" (memory i64 1 262144))
  (func (export "wt_word_cas") (param $at i64) (param i64) (param $old i64) (param $next i64) (result i64)
    (i64.extend_i32_u (i32.atomic.rmw.cmpxchg (local.get $at) (i32.wrap_i64 (local.get $old)) (i32.wrap_i64 (local.get $next))))))`;

const args = process.argv.slice(2);
const wasm32 = args[0] === "--wasm32";
if (wasm32) args.shift();
if (args.length !== 2) throw new Error("usage: optimize.mjs [--wasm32] INPUT OUTPUT");
const wasmOpt = process.env.WASM_OPT || "wasm-opt";
const tool = (name) => process.env.WASM_OPT ? join(dirname(wasmOpt), name) : name;
const input = readFileSync(args[0]);
const pages = memoryLimit(input, false);
if (wasm32 && pages > 65536) {
  throw new Error("more than 4 GiB reserved. Rebuild with STACK_RESERVE=256M WORD_RESERVE=2G or keep memory64");
}

const features = [
  "--enable-memory64", "--enable-multivalue", "--enable-simd", "--enable-bulk-memory", "--enable-threads",
  "--enable-reference-types", "--enable-sign-ext", "--enable-nontrapping-float-to-int",
];

function run(name, args, input) {
  const result = spawnSync(tool(name), args, { input, stdio: ["pipe", "pipe", "inherit"], maxBuffer: 512 * 1024 * 1024 });
  if (result.error) throw result.error;
  if (result.status !== 0) throw new Error(`${name} failed (${result.signal ?? result.status})`);
  return result.stdout;
}

if (process.env.RW) { await rewritten(); process.exit(0); }
const directory = mkdtempSync(`${args[1]}.`);
let result;
try {
  const [swap, text, merged] = ["swap.wasm", "swap.wat", "merged.wasm"].map((name) => join(directory, name));
  writeFileSync(text, SWAP);
  run("wasm-as", [...features, text, "-o", swap]);
  run("wasm-merge", [...features, "-g", args[0], "program", swap, "env", "-o", merged]);
  const flags = [...features, "-g"];
  if (wasm32) flags.push("--memory64-lowering");
  if (process.env.INLINE) flags.push(`--one-caller-inline-max-function-size=${process.env.INLINE}`, "--flexible-inline-max-function-size=60", "--ignore-implicit-traps");
  flags.push(process.env.LEVEL || "-O3");
  if (wasm32) {
    flags.push("--asyncify", "--pass-arg=asyncify-imports@env.wt_fork", `--pass-arg=asyncify-onlylist@${WAITING.join(",")}`,
      "--simplify-locals-nostructure", "--vacuum", "--reorder-locals");
  }
  result = run("wasm-opt", [...flags, merged, "-o", "-"]);
} finally {
  rmSync(directory, { recursive: true });
}
result = finish(result);
if (!WebAssembly.validate(result) || memoryLimit(result, wasm32) !== pages) {
  throw new Error("invalid optimized module or changed memory limit");
}
writeFileSync(args[1], result, { flag: "wx" });

// Exports the globals that a fork has to copy, and adds a section with the numbers of the functions that it can leave.
function finish(module) {
  const input = reader(module), sections = [], header = input.take(8);
  while (input.left()) sections.push([input.take(1)[0], input.block()]);
  const named = new Map();
  const names = sections.findIndex(([id, data]) => id === 0 && reader(data).block().toString() === "name");
  const list = reader(sections[names][1]);
  list.block();
  while (list.left()) {
    const id = list.take(1)[0], part = reader(list.block());
    if (id !== 1) continue;
    for (let n = part.number(); n > 0; n--) {
      const index = part.number();
      named.set(part.block().toString(), index);
    }
  }
  const waiting = WAITING.filter((name) => named.has(name));
  if (wasm32 && waiting.length < 2) throw new Error("the functions that can wait for a fork have other names now");
  joinData(sections);
  if (process.env.PROFILE !== "1") sections.splice(names, 1);
  if (wasm32) {
    const globals = mutableGlobals(sections);
    const exports = sections.find(([id]) => id === 7), section = reader(exports[1]), size = section.number();
    exports[1] = Buffer.concat([leb(size + globals.length), section.take(section.left()),
      ...globals.map((i) => Buffer.concat([block(Buffer.from(`goose.global.${i}`)), Buffer.from([3]), leb(i)]))]);
    sections.push([0, Buffer.concat([block(Buffer.from(FORKS)), Buffer.from(Uint32Array.from(waiting, (name) => named.get(name)).buffer)])]);
  }
  return Buffer.concat([header, ...sections.flatMap(([id, data]) => [Buffer.from([id]), block(data)])]);
}

// wasm-opt leaves out zeros and ends with a hundred thousand pieces of data, which take longer to place than the zeros.
function joinData(sections) {
  const data = sections.find(([id]) => id === 11), count = sections.find(([id]) => id === 12);
  const section = reader(data[1]), joined = [];
  let end = -Infinity;
  for (let n = section.number(); n > 0; n--) {
    const [kind, code] = section.take(2);
    if (kind !== 0 || (code !== 0x41 && code !== 0x42)) return; // other than active data at a constant address
    const value = signed(section), at = code === 0x41 ? value >>> 0 : value;
    if (section.take(1)[0] !== 11 || at < end) return;
    const piece = section.block();
    if (at - end <= 1024) joined.at(-1).pieces.push(Buffer.alloc(at - end), piece);
    else joined.push({ head: Buffer.concat([Buffer.from([0, code]), leb(value, true), Buffer.from([11])]), pieces: [piece] });
    end = at + piece.length;
  }
  data[1] = Buffer.concat([leb(joined.length), ...joined.flatMap(({ head, pieces }) => [head, block(Buffer.concat(pieces))])]);
  if (count) count[1] = leb(joined.length);
}

function signed(section) {
  let value = 0;
  for (let scale = 1; ; scale *= 128) {
    const byte = section.take(1)[0];
    value += (byte & 127) * scale;
    if (byte < 128) return byte & 64 ? value - scale * 128 : value;
  }
}

function mutableGlobals(sections) {
  const section = reader(sections.find(([id]) => id === 6)[1]), found = [];
  for (let i = 0, size = section.number(); i < size; i++) {
    section.take(1); // type
    if (section.take(1)[0]) found.push(i);
    // goosew and Asyncify start globals with a constant.
    const code = section.take(1)[0];
    if (code !== 0x41 && code !== 0x42) throw new Error("unexpected initial value of a global");
    while (section.take(1)[0] & 128);
    if (section.take(1)[0] !== 11) throw new Error("unexpected initial value of a global");
  }
  return found;
}

async function rewritten() {
  const { rewriteWasm32 } = await import("../../benchtmp/wasm32-rewrite.mjs");
  const e = process.env;
  const d = mkdtempSync(`${args[1]}.`), at = (n) => join(d, n), O = (e.LEVEL || "-O3").split(" ");
  const limits = [`--one-caller-inline-max-function-size=${e.OC || 250}`, `--flexible-inline-max-function-size=${e.FI || 60}`, ...(e.LIMITS ? e.LIMITS.split(" ") : [])];
  const extra = e.EXTRA === undefined ? ["--local-cse", "--licm"] : e.EXTRA.split(" ").filter(Boolean);
  const ssa = e.NOSSA ? [] : ["--ssa-nomerge"];
  const o1 = { wrap32: true, inlineMcopy: 128, ...JSON.parse(e.O1 || "{}") }, o2 = { wrap32: true, foldHeap: true, splitMemOffset: true, inlineMcopy: 128, ...JSON.parse(e.O2 || "{}") };
  const both = (a, b, o) => { const { binary, stats } = rewriteWasm32(readFileSync(at(a)), o); writeFileSync(at(b), binary); };
  run("wasm-opt", [...features, "-g", "--memory64-lowering", args[0], "-o", at("1")]);
  both("1", "2", o1);
  run("wasm-opt", [...features, "-g", ...limits, ...O, ...extra, ...ssa, at("2"), "-o", at("3")]);
  both("3", "4", o2);
  writeFileSync(at("swap.wat"), SWAP.replace("memory i64 1 262144", "memory 1 65536").replace("(local.get $at)", "(i32.wrap_i64 (local.get $at))"));
  run("wasm-as", [...features, at("swap.wat"), "-o", at("swap")]);
  run("wasm-merge", [...features, "-g", at("4"), "program", at("swap"), "env", "-o", at("5")]);
  const out = finish(run("wasm-opt", [...features, "-g", ...limits, ...O, ...extra, "--asyncify", "--pass-arg=asyncify-imports@env.wt_fork",
    `--pass-arg=asyncify-onlylist@${WAITING.join(",")}`, "--simplify-locals-nostructure", "--vacuum", "--reorder-locals", at("5"), "-o", "-"]));
  if (!WebAssembly.validate(out)) throw new Error("invalid");
  writeFileSync(args[1], out, { flag: "wx" });
  rmSync(d, { recursive: true });
}
