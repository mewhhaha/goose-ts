// At build time, after PrepareLibrary has returned, make another ordinary
// Wasm module. Its entry is Resume and its active data segments include the
// parsed and bound standard library. No project has been opened.
import { writeFileSync } from "node:fs";

// Section sizes and indices are unsigned. i64.const and i32.const are signed.
export function leb(n, signed = false) {
  const bytes = [];
  while (n >= (signed ? 64 : 128) || n < (signed ? -64 : 0)) {
    bytes.push((n & 127) | 128);
    n = Math.floor(n / 128);
  }
  bytes.push(n & 127);
  return Buffer.from(bytes);
}

export function block(data) {
  return Buffer.concat([leb(data.length), data]);
}

// The input has already been validated and instantiated by WebAssembly.
export function reader(data) {
  let pos = 0;
  function take(n) {
    if (pos + n > data.length) throw new Error("truncated section");
    pos += n;
    return data.subarray(pos - n, pos);
  }
  function number() {
    let n = 0;
    for (let scale = 1; ; scale *= 128) {
      const b = take(1)[0];
      n += (b & 127) * scale;
      if (b < 128) return n;
    }
  }
  return { take, number, block: () => take(number()), left: () => data.length - pos };
}

// Check the address space before lowering memory64 operations. Truncating
// the address of a sparse region above 4 GiB would alias another region.
export function memoryLimit(binary, wasm32) {
  const input = reader(binary);
  input.take(8);
  while (input.left()) {
    const id = input.take(1)[0];
    const data = input.block();
    if (id !== 5) continue;
    const section = reader(data);
    if (section.number() !== 1 || section.number() !== (wasm32 ? 1 : 5)) break;
    const min = section.number(), max = section.number();
    if (section.left() || min > max || !Number.isSafeInteger(max)) break;
    return max;
  }
  throw new Error(`expected one bounded private memory${wasm32 ? 32 : 64}`);
}

function redirect(section) {
  const size = section.number();
  const entries = Array.from({ length: size }, () =>
    ({ name: section.block(), kind: section.take(1), index: section.number() }));
  const main = entries.find((e) => e.name.toString() === "_start" && !e.kind[0]);
  const resume = entries.find((e) => e.name.toString() === "wt_resume" && !e.kind[0]);
  if (!main || !resume || main.index === resume.index) throw new Error("expected an unprepared ts-goose module");
  main.index = resume.index;
  return Buffer.concat([leb(size), ...entries.flatMap((e) => [block(e.name), e.kind, leb(e.index)])]);
}

// PrepareLibrary checks each combination of library files and options in a
// separate process. V8 cannot fork. Replay initialization in a fresh instance
// up to the nth request, and let just that request take the child branch.
// No children survive the build. At normal startup the host never forks.
export function prepare(file, binary, launch) {
  let index = 0n, requested = false;
  const replies = new Map();
  const { code, exports } = launch((_, append) => ({
    wt_snapshot: () => {
      requested = true;
      return 1;
    },
    wt_fork: () => {
      const handle = ++index;
      let at = 0n;
      const parts = [];
      const child = launch((copy) => ({
        wt_fork: () => ++at === handle ? 0n : -1n,
        wt_fork_send: (to, pointer, size) => {
          if (to !== 0n) throw new Error("unexpected library check message");
          parts.push(copy(pointer, size));
          return 1;
        },
      }));
      if (child.code !== 0 || !parts.length) throw new Error("library check failed");
      // host_Send may combine the header and payload. host_Receive always
      // reads them separately, including the payload of an empty string.
      const message = Buffer.concat(parts);
      if (message.length < 8 || message.readBigUInt64LE() !== BigInt(message.length - 8)) {
        throw new Error("invalid library check result");
      }
      replies.set(handle, [message.subarray(0, 8), message.subarray(8)]);
      return handle;
    },
    wt_fork_receive: (handle, control, size) => {
      const reply = replies.get(handle);
      const part = reply?.shift();
      if (!part || size !== BigInt(part.length)) throw new Error("missing library check result");
      append(control, part);
      if (!reply.length) replies.delete(handle);
      return 1;
    },
  }));
  if (!requested || !index || code !== 0 || replies.size) throw new Error("standard library preparation failed");
  const buffer = exports.memory.buffer;
  const count = exports["goose.region_count"].value;
  const meta = Number(exports["goose.region_meta"].value);
  const table = new BigUint64Array(buffer, meta, count * 4);
  // Static data and globals end with the 32-byte descriptors and one
  // 8-byte guard per region. Save only [base, cursor) of each sparse stack.
  const ranges = [[0, meta + 40 * count]];
  for (let i = 0; i < table.length; i += 4) {
    const [cursor, limit, base] = table.subarray(i, i + 3);
    if (cursor < base || cursor > limit) throw new Error("invalid region");
    if (cursor > base) ranges.push([Number(base), Number(cursor - base)]);
  }
  const input = reader(binary);
  const result = [input.take(8)];
  let flags, saved = false;
  while (input.left()) {
    const id = input.take(1);
    let data = input.block();
    const section = reader(data);
    switch (id[0]) {
      case 5: { // memory
        if (section.number() !== 1) throw new Error("expected one memory");
        flags = section.number();
        if (flags !== 5 && flags !== 1) throw new Error("expected a bounded private memory");
        const min = section.number(), max = section.number(), pages = buffer.byteLength / 65536;
        if (pages < min || pages > max) throw new Error("invalid memory size");
        data = Buffer.concat([Buffer.from([1, flags]), leb(pages), leb(max)]);
        break;
      }
      case 7: // exports
        data = redirect(section);
        break;
      case 12: // data count, when present
        data = leb(section.number() + ranges.length);
        break;
      case 11: { // append active segments after the module's own initializers
        const n = section.number();
        const parts = [leb(n + ranges.length), section.take(section.left())];
        for (const [at, size] of ranges) {
          const offset = flags === 5 ? at : at | 0;
          parts.push(Buffer.from([0, flags === 5 ? 0x42 : 0x41]), leb(offset, true), Buffer.from([11]),
                     block(Buffer.from(buffer, at, size)));
        }
        data = Buffer.concat(parts);
        saved = true;
        break;
      }
    }
    result.push(id, block(data));
  }
  const module = Buffer.concat(result);
  if (!saved || !WebAssembly.validate(module)) throw new Error("invalid library image");
  writeFileSync(file, module, { flag: "wx" });
}
