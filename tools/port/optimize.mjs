// Optional build step for V8. Accept only the bounded memory64 modules
// from the port. Lower to wasm32 only when the entire layout already fits.
import { spawnSync } from "node:child_process";
import { readFileSync, writeFileSync } from "node:fs";
import { memoryLimit } from "./library.mjs";

const args = process.argv.slice(2);
const wasm32 = args[0] === "--wasm32";
if (wasm32) args.shift();
if (args.length !== 2) throw new Error("usage: optimize.mjs [--wasm32] INPUT OUTPUT");
const input = readFileSync(args[0]);
const pages = memoryLimit(input, false);
if (wasm32 && pages > 65536) {
  throw new Error("more than 4 GiB reserved. Rebuild with STACK_RESERVE=256M WORD_RESERVE=2G or keep memory64");
}

const flags = [
  "--enable-memory64", "--enable-multivalue", "--enable-simd", "--enable-bulk-memory",
  "--enable-reference-types", "--enable-sign-ext", "--enable-nontrapping-float-to-int",
];
if (wasm32) flags.push("--memory64-lowering");
if (process.env.PROFILE === "1") flags.push("-g");
const result = spawnSync(process.env.WASM_OPT || "wasm-opt", [...flags, "-O3", "-o", "-", "-"], {
  input, stdio: ["pipe", "pipe", "inherit"], maxBuffer: 512 * 1024 * 1024,
});
if (result.error) throw result.error;
if (result.status !== 0) throw new Error(`wasm-opt failed (${result.signal ?? result.status})`);
if (!WebAssembly.validate(result.stdout) || memoryLimit(result.stdout, wasm32) !== pages) {
  throw new Error("invalid optimized module or changed memory limit");
}
writeFileSync(args[1], result.stdout, { flag: "wx" });
