// Runs TypeScript's own WebAssembly package in Node.js: node docs/speed/wasi.mjs .../lib/tsc.wasm TSC_ARGUMENTS
import { readFileSync, readlinkSync } from "node:fs";
import { WASI } from "node:wasi";

const [file, ...args] = process.argv.slice(2);
const wasi = new WASI({ version: "preview1", args: ["tsc", ...args], env: { PWD: process.cwd() }, preopens: { "/": "/" }, returnOnExit: true });
const imports = wasi.getImportObject();
const { path_readlink } = imports.wasi_snapshot_preview1;
let memory;
// A link that is longer than the buffer should be cut off, and Go then asks again with a larger one. Node.js gives error 42
// instead, and then TypeScript would not find the packages that pnpm links.
imports.wasi_snapshot_preview1.path_readlink = (directory, path, length, buffer, size, used) => {
  const result = path_readlink(directory, path, length, buffer, size, used);
  if (result !== 42) return result;
  const name = Buffer.from(memory.buffer, path, length).toString();
  const target = readlinkSync("/" + name, "buffer").subarray(0, size);
  new Uint8Array(memory.buffer, buffer, target.length).set(target);
  new DataView(memory.buffer).setUint32(used, target.length, true);
  return 0;
};
const instance = new WebAssembly.Instance(new WebAssembly.Module(readFileSync(file)), imports);
memory = instance.exports.memory;
process.exitCode = wasi.start(instance);
