// Verification only. Reuse compiled code for a sequence of checks.
// Each call to execute gets a fresh instance, memory and imports.
// The parent can chdir. Only the worker has enough stack for the checker.
import * as fs from "node:fs";
import { once } from "node:events";
import { Worker, isMainThread, parentPort, workerData } from "node:worker_threads";

if (isMainThread) {
  const [file, index, ...args] = process.argv.slice(2);
  const directories = JSON.parse(fs.readFileSync(0, "utf8"));
  const worker = new Worker(new URL("./v8.mjs", import.meta.url), {
    workerData: { file, args, batch: true }, resourceLimits: { stackSizeMb: 900, maxOldGenerationSizeMb: 4096 },
  });
  const results = [];
  for (const cwd of directories) {
    process.chdir(cwd);
    const timer = setTimeout(() => { throw new Error(`V8 check timed out in ${cwd}`); }, 30000);
    worker.postMessage(cwd);
    const [exit] = await once(worker, "message");
    clearTimeout(timer);
    // stdout and stderr go to regular files. Keep the end of each reply
    // including the empty ones, so errors cannot shift to the next case.
    results.push([cwd, exit, fs.fstatSync(1).size, fs.fstatSync(2).size]);
  }
  worker.postMessage(null);
  const [status] = await once(worker, "exit");
  if (status) throw new Error(`V8 worker exited ${status}`);
  fs.writeFileSync(index, JSON.stringify(results), { flag: "wx" });
}

export function checkMany(lowerMaximum, execute) {
  const binary = fs.readFileSync(workerData.file);
  const relocate = lowerMaximum(binary);
  const module = new WebAssembly.Module(binary);
  parentPort.on("message", (cwd) => {
    if (cwd === null) return parentPort.close();
    if (process.cwd() !== cwd) throw new Error(`worker did not change directory to ${cwd}`);
    parentPort.postMessage(execute(module, workerData.args, relocate).code);
  });
}
