import { readFileSync, writeFileSync } from "node:fs";
import * as R from "./wasm32-rewrite.mjs";
const [a, b, o] = process.argv.slice(2); const r = R.rewriteWasm32(readFileSync(a), JSON.parse(o)); writeFileSync(b, r.buffer && !Buffer.isBuffer(r) && !(r instanceof Uint8Array) ? r.buffer : r);
