// Lets the compiler fork in V8, as it does in a native build. A fork is a worker thread that continues the program with its
// own copy of memory, while everything that the processes make for each other lies in pages that they all have: see
// wt_lanes_open and wt_fork in docs/wtime-aot/x64-abi.md of wtime.
//
// Two things make that possible. WebAssembly.MemoryMapDescriptor, an experiment of V8 for Linux, puts the pages of a file
// in memory into a Wasm memory, and so into that of each worker. And Binaryen's Asyncify, which optimize.mjs applies to the
// few functions that can wait for a fork, writes their local variables to memory and restores them in the other worker.
// Without either, wt_fork says that it cannot fork, and one thread does all the work with the same result.
import * as fs from "node:fs";
import { receiveMessageOnPort } from "node:worker_threads";

export { note };
export const FORKS = "goose.fork"; // the section with the numbers of the functions that Asyncify changed
// The program has up to three parsers, and then three checkers besides its own.
export const THREADS = 4;

const PAGE = 65536;
const note = process.env.LOUD ? (...what) => fs.writeSync(2, `${(performance.timeOrigin + performance.now() - Number(process.env.T0 || 0)).toFixed(0)} ${what.join(" ")}\n`) : () => {};
const FULL = 65536; // pages in a memory of 32 bits
const MIB = 1 << 20;
const HEAP = 0, WORDS = 1; // the regions of the arrays that hold bytes and words

// The parts of the address space while lanes are open. goosew puts a region every 256 MiB and gives the one for words 2 GiB.
// Words that only one process has end at OWN_WORDS. Shared memory follows up to the end, with a hole for the start of each
// small region. Words have lane 0 first, because the compiler compares positions with its start, and then the lanes of the
// checkers. The other lanes are behind the holes, in the regions with these numbers.
const REGIONS = 8;
const OWN_WORDS = 256 * MIB;
const HOLE = 16 * MIB;
const PARSER_LANES = 3, CHECKER_LANES = 4, LANES = PARSER_LANES + CHECKER_LANES;
const PARSER_SLOT = 2, PARSER_HEAP = 4, CHECKER_HEAP = 5, SMALL = 6, ARENA_SLOT = 7;
const ARENA = 32 * MIB; // for wt_share_words
const SAVED = MIB; // where Asyncify keeps local variables

const PIPE = MIB; // a power of two

// Bytes from one worker to another: how many were read, how many were written, whether the writer ended, and its exit code.
class Pipe {
  constructor(buffer, bell, failed) {
    this.state = new Int32Array(buffer, 0, 4);
    this.data = new Uint8Array(buffer, 16);
    this.bell = bell; // of the reader, which can wait for several pipes
    this.failed = failed; // whether any thread of the run did, and then nobody may read this
  }

  ring() {
    Atomics.add(this.bell, 0, 1);
    Atomics.notify(this.bell, 0);
  }

  send(from) {
    const { state, data } = this;
    for (let at = 0; at < from.length;) {
      const read = Atomics.load(state, 0), written = Atomics.load(state, 1);
      const room = PIPE - ((written - read) | 0);
      if (room === 0) {
        if (Atomics.wait(state, 0, read, 50) === "timed-out" && Atomics.load(this.failed, 0)) throw new Error("another thread failed");
        continue;
      }
      const start = written & (PIPE - 1), n = Math.min(room, from.length - at, PIPE - start);
      data.set(from.subarray(at, at + n), start);
      Atomics.store(state, 1, (written + n) | 0);
      Atomics.notify(state, 1);
      this.ring();
      at += n;
    }
  }

  receive(size) {
    const { state, data } = this, out = Buffer.allocUnsafe(size);
    for (let at = 0; at < size;) {
      const read = Atomics.load(state, 0), closed = Atomics.load(state, 2), written = Atomics.load(state, 1);
      const ready = (written - read) | 0;
      if (ready === 0) {
        if (closed) return undefined;
        Atomics.wait(state, 1, written, 50); // close does not change the number
        continue;
      }
      const start = read & (PIPE - 1), n = Math.min(ready, size - at, PIPE - start);
      out.set(data.subarray(start, start + n), at);
      Atomics.store(state, 0, (read + n) | 0);
      Atomics.notify(state, 0);
      at += n;
    }
    return out;
  }

  ready() {
    return Atomics.load(this.state, 1) !== Atomics.load(this.state, 0) || Atomics.load(this.state, 2) !== 0;
  }

  close(code) {
    Atomics.store(this.state, 3, code);
    Atomics.store(this.state, 2, 1);
    Atomics.notify(this.state, 1);
    this.ring();
  }

  wait() {
    while (!Atomics.load(this.state, 2)) Atomics.wait(this.state, 2, 0, 50);
    return Atomics.load(this.state, 3);
  }
}

// What the threads of a run have in common. The main thread makes it.
export function makeCommon(threads) {
  return {
    threads,
    failed: new SharedArrayBuffer(4),
    over: new SharedArrayBuffer(4),
    busy: new SharedArrayBuffer(4 * threads),
    lock: new SharedArrayBuffer(4),
    file: new SharedArrayBuffer(8), // the descriptor of the shared pages, and how much of the arena is taken
    ends: new SharedArrayBuffer(8 * REGIONS * LANES), // where each lane ends in each region
    bells: Array.from({ length: threads }, () => new SharedArrayBuffer(4)),
  };
}

function locked(lock, action) {
  while (Atomics.compareExchange(lock, 0, 0, 1) !== 0) Atomics.wait(lock, 0, 1, 1);
  try {
    return action();
  } finally {
    Atomics.store(lock, 0, 0);
    Atomics.notify(lock, 0, 1);
  }
}

// Makes a descriptor of V8 and finds the number of its file, which is the lowest free one. Another thread can open a file
// meanwhile, so check what it is.
function newDescriptor(size) {
  const before = new Set(files());
  const descriptor = new WebAssembly.MemoryMapDescriptor(size);
  const file = files().find((n) => !before.has(n));
  if (file === undefined) throw new Error("V8 made no file for shared memory");
  return { descriptor, file };
}

function files() {
  return fs.readdirSync("/proc/self/fd").filter((n) => {
    try {
      return fs.readlinkSync(`/proc/self/fd/${n}`).startsWith("/memfd:wasm_memory_map_descriptor");
    } catch {
      return false;
    }
  }).map(Number);
}

let pages; // the descriptor of this thread

// A descriptor belongs to one worker, and its file to the whole process. To map the pages of another worker, put its file
// in the place of the one of an own descriptor.
function descriptorFor(common, size) {
  const shared = new Int32Array(common.file);
  return locked(new Int32Array(common.lock), () => {
    const { descriptor, file } = newDescriptor(size);
    const first = Atomics.load(shared, 0);
    if (first === 0) {
      Atomics.store(shared, 0, file);
      return descriptor;
    }
    fs.closeSync(file);
    const extra = [];
    let opened;
    while ((opened = fs.openSync(`/proc/self/fd/${first}`, "r+")) !== file) {
      extra.push(opened);
      if (extra.length > 100) {
        extra.splice(0).forEach((n) => fs.closeSync(n));
        Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, 1);
      }
    }
    extra.forEach((n) => fs.closeSync(n));
    return descriptor;
  });
}

// The first buffer of a child goes to it, and the second one comes from it.
function connect({ bells, failed }, [down, up], thread) {
  const pipe = (buffer, reader) => new Pipe(buffer, new Int32Array(bells[reader]), new Int32Array(failed));
  return { down: pipe(down, thread), up: pipe(up, 0) };
}

// One thread of a run. rank is 0 for the one that starts the program. post sends a message to the thread with a number.
export class Forker {
  constructor(common, rank, post, unwinds) {
    Object.assign(this, { common, rank, post, unwinds });
    this.bell = new Int32Array(common.bells[rank]);
    this.shared = new Int32Array(common.file);
  }

  // Whether a child can use the memory that the last one left. That one appended only to its lanes.
  fits({ snapshot }) {
    return this.lanes > 0 && snapshot.state.lanes > 0;
  }

  // Everything that belongs to one run of the program, or to one child.
  start(exports, { bytes }, child) {
    if (this.exports !== exports) this.mapped = false;
    Object.assign(this, { exports, bytes, child });
    this.can = (exports.asyncify_start_unwind || process.env.FORK_STACKS) && !child && this.common.threads > 1;
    this.globals = Object.keys(exports).filter((name) => name.startsWith("goose.global."));
    this.initial = this.globals.map((name) => exports[name].value);
    const count = this.count = exports["goose.region_count"].value;
    const meta = this.meta = Number(exports["goose.region_meta"].value);
    const missing = FULL - exports.memory.buffer.byteLength / PAGE;
    if (missing) exports.memory.grow(missing);
    this.table = new BigUint64Array(exports.memory.buffer, meta, count * 4);
    this.small = new BigUint64Array(exports.memory.buffer, 0, (meta + 40 * count) / 8 + 1);
    this.base = Array.from({ length: count }, (_, i) => Number(this.table[4 * i + 2]));
    this.stride = this.base[count - 1] - this.base[count - 2];
    this.saved = this.base[HEAP] + this.stride; // between the two first regions
    this.lanes = 0;
    this.headers = undefined; // of the array in each region
    this.sizes = undefined; // of its elements
    this.own = []; // where the parts of the regions end that only this process has
    this.copied = []; // parts of the shared memory of which this process has its own copy
    this.forks = 0;
    this.errors = [];
    this.pipes = new Map(); // by handle
    this.batch = undefined; // the snapshot that children can still start from
    this.calls = 0;
    this.replay = 0;
    this.returning = false; // to a fork
    if (child) this.become(child);
  }

  region(i, field) {
    return Number(this.table[4 * i + field]);
  }

  // The address and size of the part of a region that belongs to a lane.
  lane(region, lane) {
    const { base, stride } = this, parser = lane < PARSER_LANES;
    const room = stride - HOLE - PAGE;
    const part = (slot, i, count) => {
      const size = Math.floor(room / count / PAGE) * PAGE;
      return [base[slot] + HOLE + i * size, size];
    };
    if (region === HEAP) return parser ? part(PARSER_HEAP, lane, PARSER_LANES) : part(CHECKER_HEAP, lane - PARSER_LANES, CHECKER_LANES);
    if (region !== WORDS) return part(SMALL, lane * (REGIONS - 2) + region - 2, LANES * (REGIONS - 2));
    if (parser && lane > 0) return part(PARSER_SLOT + lane - 1, 0, 1);
    const start = base[WORDS] + OWN_WORDS, first = start + room;
    if (parser) return [start, room];
    const size = Math.floor((base[WORDS + 1] - first) / CHECKER_LANES / PAGE) * PAGE;
    return [first + (lane - PARSER_LANES) * size, size];
  }

  // Puts the shared pages into this memory. What the program has there so far comes back in the holes.
  map() {
    if (this.mapped) return;
    this.mapped = true;
    const { base, count } = this, memory = this.exports.memory;
    const start = base[WORDS] + OWN_WORDS;
    const size = 2 ** 32 - PAGE - start;
    pages ??= descriptorFor(this.common, size);
    const kept = [];
    for (let i = WORDS + 1; i < count; i++) kept.push([base[i], this.bytes(base[i], this.region(i, 0) - base[i]).slice()]);
    if (pages.map(memory, start) !== size) throw new Error("V8 did not map the shared memory");
    for (const [at, data] of kept) {
      this.ownPages(at, HOLE);
      this.bytes(at, data.length).set(data);
    }
  }

  ownPages(at, size) {
    // descriptorFor tells its file from those of other threads by the time it appears.
    const mapped = locked(new Int32Array(this.common.lock), () => new WebAssembly.MemoryMapDescriptor(size).map(this.exports.memory, at));
    if (mapped !== size) throw new Error("V8 did not map memory");
  }

  openLanes(count) {
    note('open', count);
    const { table, small, meta } = this;
    if (!this.can || this.lanes || count > LANES || this.count !== REGIONS || this.region(WORDS, 0) > this.base[WORDS] + OWN_WORDS) return 0;
    // The header of an array has the region's start, the length and the address of the region's entry.
    const headers = Array(this.count).fill(0), sizes = Array(this.count).fill(0);
    for (let at = 2; at < small.length; at++) {
      const entry = Number(small[at]);
      if (entry < meta || entry >= meta + 32 * this.count || (entry - meta) % 32) continue;
      const i = (entry - meta) / 32, length = Number(small[at - 1]), used = this.region(i, 0) - this.base[i];
      if (small[at - 2] === table[4 * i + 2] && length > 0 && used >= length && used % length === 0 && !headers[i]) {
        headers[i] = (at - 2) * 8;
        sizes[i] = used / length;
      }
    }
    if (!headers[HEAP] || sizes[WORDS] !== 4) return 0;
    for (let i = WORDS + 1; i < this.count; i++) if (this.region(i, 0) > this.base[i] + HOLE) return 0;
    this.map();
    Object.assign(this, { headers, sizes, lanes: count });
    table[4 * WORDS + 1] = BigInt(this.base[WORDS] + OWN_WORDS);
    for (let i = WORDS + 1; i < this.count; i++) table[4 * i + 1] = BigInt(this.base[i] + HOLE);
    for (let i = 0; i < this.count; i++) this.own[i] = 0;
    return 1;
  }

  enterLane(lane) {
    note('enter', this.rank, lane);
    if (this.laneNow >= 0) note('left', this.laneNow, this.base.map((b, i) => ((this.region(i, 0) - this.lane(i, this.laneNow)[0]) / MIB).toFixed(1)).join(' '));
    this.laneNow = lane;
    const { table, small } = this;
    if (lane < 0 || lane >= this.lanes) return 0;
    for (let i = 0; i < this.count; i++) {
      if (!this.headers[i]) continue;
      this.own[i] ||= this.region(i, 0);
      const [start, size] = this.lane(i, lane), base = this.base[i];
      const length = Math.ceil((start - base) / this.sizes[i]);
      const end = BigInt(base + length * this.sizes[i]);
      small[this.headers[i] / 8 + 1] = BigInt(length);
      table[4 * i] = end;
      table[4 * i + 1] = table[4 * i + 3] = BigInt(start + size);
    }
    return 1;
  }

  // More words in this lane, which are zero already.
  growLane(length) {
    const end = this.base[WORDS] + length * 4;
    if (end > this.region(WORDS, 1)) return 0;
    this.small[this.headers[WORDS] / 8 + 1] = BigInt(length);
    this.table[4 * WORDS] = BigInt(end);
    return 1;
  }

  saveLane(lane) {
    const ends = new Float64Array(this.common.ends);
    for (let i = 0; i < this.count; i++) ends[i * LANES + lane] = this.region(i, 0);
    return 1;
  }

  // The first lanes become memory of this process alone.
  settleLanes(count) {
    const ends = new Float64Array(this.common.ends);
    for (let i = 0; i < this.count; i++) {
      for (let lane = 0; lane < count; lane++) {
        const [start, size] = this.lane(i, lane), end = ends[i * LANES + lane];
        if (!this.headers[i] || end <= start || end > start + size) continue;
        const data = this.bytes(start, end - start).slice();
        this.ownPages(start, Math.ceil(data.length / PAGE) * PAGE);
        this.bytes(start, data.length).set(data);
        this.copied.push([start, data.length]);
      }
    }
    return 1;
  }

  // Words that all processes have. Returns the number of the first.
  shareWords(count) {
    if (!this.lanes) return 0;
    const size = (count + 15) & ~15;
    const at = Atomics.add(this.shared, 1, size);
    if ((at + size) * 4 > ARENA) return 0;
    return (this.base[ARENA_SLOT] + HOLE - this.base[WORDS]) / 4 + at;
  }

  // Forks

  fork() {
    const { child } = this;
    if (this.returning) {
      this.returning = false;
      this.exports.asyncify_stop_rewind();
      if (!child) return this.answer;
    }
    // A child comes back to the first fork that its snapshot was made for, and repeats the ones before its own.
    if (child) return ++this.replay < child.number ? child.first + this.replay - 1 : this.replay === child.number ? 0 : -1;
    if (!this.can) return -1;
    if (this.batch?.calls === this.calls) return this.dispatch();
    if (!this.canUnwind()) return -1;
    const at = new Uint32Array(this.exports.memory.buffer, this.saved, 2);
    at[0] = this.saved + 8;
    at[1] = this.saved + SAVED;
    this.exports.asyncify_start_unwind(this.saved);
    return 0;
  }

  // Asyncify can only leave the functions that it has changed.
  canUnwind() {
    const limit = Error.stackTraceLimit;
    Error.stackTraceLimit = Infinity;
    const { stack } = new Error();
    Error.stackTraceLimit = limit;
    if (process.env.FORK_STACKS) fs.appendFileSync(process.env.FORK_STACKS, stack + "\n");
    return [...stack.matchAll(/wasm-function\[(\d+)\]/g)].every((m) => this.unwinds.has(Number(m[1])));
  }

  // Runs the program until it ends. Whenever it has left its functions for a fork, this makes a snapshot for the children
  // and lets it come back.
  run(start) {
    const { exports } = this;
    if (this.child) {
      this.returning = true;
      exports.asyncify_start_rewind(this.saved);
    }
    for (;;) {
      start();
      if (!this.can || exports.asyncify_get_state?.() !== 1) return;
      exports.asyncify_stop_unwind();
      this.batch = { first: this.forks + 1, calls: this.calls, children: 0, snapshot: this.snapshot() };
      this.answer = this.dispatch();
      this.returning = true;
      exports.asyncify_start_rewind(this.saved);
    }
  }

  // All that only this process has: static data, the stack, the arrays and the local variables.
  snapshot() {
    const { base, count, meta } = this;
    const ranges = [[0, meta + 40 * count], [this.saved, new Uint32Array(this.exports.memory.buffer, this.saved, 1)[0]]];
    const globals = this.globals.map((name) => this.exports[name].value);
    // The stack goes up from the end of static data.
    const stack = this.globals.findIndex((_, i) => Number(this.initial[i]) === meta + 40 * count);
    ranges.push([meta + 40 * count, Number(globals[stack])]);
    for (let i = 0; i < count; i++) ranges.push([base[i], this.own[i] || this.region(i, 0)]);
    for (const [start, size] of this.copied) ranges.push([start, start + size]);
    const size = ranges.reduce((sum, [start, end]) => sum + end - start, 0);
    // The system takes long to give new pages, so use those of the last snapshot again, when every child has read it.
    const last = this.batch?.snapshot;
    const again = last && last.data.byteLength >= size && Atomics.load(new Int32Array(last.reads), 0) === this.batch.children;
    const data = new Uint8Array(again ? last.data : new SharedArrayBuffer(size + 8 * MIB));
    let at = 0;
    for (const [start, end] of ranges) {
      data.set(this.bytes(start, end - start), at);
      at += end - start;
    }
    const { lanes, headers, sizes, own, copied } = this;
    return { ranges, globals, data: data.buffer, reads: new SharedArrayBuffer(4), state: { lanes, headers, sizes, own, copied } };
  }

  // Gives the next child of the batch to a thread. Returns its handle, or -1 if none gets free.
  dispatch() {
    const { first, snapshot } = this.batch;
    const thread = this.freeThread();
    if (!thread) return -1;
    const handle = ++this.forks;
    this.batch.children++;
    note('dispatch', handle, 'to', thread, 'bytes', snapshot.data.byteLength, JSON.stringify(snapshot.ranges));
    const buffers = [new SharedArrayBuffer(16 + PIPE), new SharedArrayBuffer(16 + PIPE)];
    this.pipes.set(handle, connect(this.common, buffers, thread));
    this.post(thread, { first, number: handle - first + 1, snapshot, buffers });
    return handle;
  }

  // A parser can need a moment to end after the program has the last file.
  freeThread() {
    const busy = new Int32Array(this.common.busy);
    for (let looks = 0; looks < 1000; looks++) {
      for (let thread = 1; thread < busy.length; thread++) {
        if (Atomics.compareExchange(busy, thread, 0, 1) === 0) return thread;
      }
      Atomics.wait(busy, 1, 1, 1);
    }
    return 0;
  }

  become({ snapshot, buffers, number }) {
    note('child', number, 'on', this.rank);
    this.pipes.set(0, connect(this.common, buffers, this.rank));
    const { ranges, globals, data, reads, state } = snapshot;
    Object.assign(this, state);
    if (this.lanes) this.map();
    for (const [start, size] of this.copied) this.ownPages(start, Math.ceil(size / PAGE) * PAGE);
    let at = 0;
    for (const [start, end] of ranges) {
      this.bytes(start, end - start).set(new Uint8Array(data, at, end - start));
      at += end - start;
    }
    Atomics.add(new Int32Array(reads), 0, 1);
    this.globals.forEach((name, i) => (this.exports[name].value = globals[i]));
  }

  output(handle) {
    const pipe = this.pipes.get(Number(handle));
    return this.child ? pipe.up : pipe.down;
  }

  input(handle) {
    const pipe = this.pipes.get(Number(handle));
    return this.child ? pipe.down : pipe.up;
  }

  poll(timeout) {
    if (this.child) return 0;
    for (;;) {
      const seen = Atomics.load(this.bell, 0);
      for (const [handle, pipe] of this.pipes) if (pipe.up.ready()) return handle;
      if (timeout >= 0n) return 0;
      Atomics.wait(this.bell, 0, seen);
    }
  }

  wait(handle) {
    const code = this.input(handle).wait();
    this.pipes.delete(Number(handle));
    return code;
  }

  failed() {
    return Atomics.load(new Int32Array(this.common.failed), 0) !== 0;
  }

  fail(error) {
    note('fail', this.rank, error?.stack);
    Atomics.store(new Int32Array(this.common.failed), 0, 1);
  }

  // A child that did not end well makes the whole run start again without forks.
  end(code) {
    note('end', this.rank, code, 'own MB', this.own.map((e, i) => e ? ((e - this.base[i]) / MIB).toFixed(1) : '-').join(' '), 'now MB', this.base.map((b, i) => this.lanes && this.laneNow >= 0 ? ((this.region(i, 0) - this.lane(i, this.laneNow)[0]) / MIB).toFixed(1) : '-').join(' '));
    if (this.child && code !== 0) this.fail(new Error(`a child ended with ${code}`));
  }

  // A fork needs a new snapshot if the program did anything else since the last one.
  counted(name, answer) {
    if (process.env.LOUD2 && /fork|share|settle/.test(name)) { const f = answer; answer = (...v) => { const r = f(...v); const n = Number(name === 'wt_fork_send' ? v[2] : 0), h = n ? Buffer.from(this.bytes(v[1], Math.min(n, 48))).toString('hex') : ''; note(this.rank, name, v.join(' '), '->', String(r), h, process.env.LOUD3 && name === 'wt_fork_send' ? new Error().stack.split('\n').slice(4, 12).map((l) => l.replace(/.*at /, '').replace('wasm://wasm/', '')).join(' < ') : ''); return r; }; }
    return name === "wt_fork" || name === "gs_os_flush_stdout" ? answer : (...values) => (this.calls++, answer(...values));
  }

  imports({ bytes, append }) {
    const answers = {
      wt_fork_send: (handle, pointer, length) => (this.output(handle).send(bytes(pointer, length)), 1),
      wt_fork_receive: (handle, control, size) => {
        const data = this.input(handle).receive(Number(size));
        return data ? (append(control, data), 1) : 0;
      },
      wt_fork_poll: (timeout) => BigInt(this.poll(timeout)),
      wt_fork_wait: (handle) => BigInt(this.wait(handle)),
      wt_processors: () => BigInt(this.common.threads),
      wt_lanes_open: (count) => this.openLanes(Number(count)),
      wt_lanes_enter: (lane) => this.enterLane(Number(lane)),
      wt_lanes_save: (lane) => this.saveLane(Number(lane)),
      wt_lanes_settle: (count) => this.settleLanes(Number(count)),
      wt_lanes_grow: (pointer, count, length) => this.growLane(Number(length)),
      wt_memory_share: () => 0,
      wt_share_words: (count) => BigInt(this.shareWords(Number(count))),
    };
    return { ...answers, wt_fork: () => BigInt(this.fork()) };
  }
}

// Messages that a thread can wait for without its event loop.
export function wake(common, thread, port, message) {
  port.postMessage(message);
  ring(common, thread);
}

function ring(common, thread) {
  const bell = new Int32Array(common.bells[thread]);
  Atomics.add(bell, 0, 1);
  Atomics.notify(bell, 0);
}

// The next message, or nothing when the program has ended.
export function nextMessage(common, rank, port) {
  const bell = new Int32Array(common.bells[rank]), over = new Int32Array(common.over);
  for (;;) {
    const seen = Atomics.load(bell, 0);
    if (Atomics.load(over, 0)) return undefined;
    const received = receiveMessageOnPort(port);
    if (received) return received.message;
    Atomics.wait(bell, 0, seen);
  }
}

// Lets the other threads end, which takes a while because of their memory, so they should all do it now.
export function finish(common) {
  Atomics.store(new Int32Array(common.over), 0, 1);
  for (let thread = 1; thread < common.threads; thread++) ring(common, thread);
}

// What the other threads do: run one child after the other.
export function serve(common, rank, port, run) {
  const busy = new Int32Array(common.busy);
  for (let child; (child = nextMessage(common, rank, port)); ) {
    let code = 70;
    try {
      ({ code } = run(child));
    } catch (error) {
      note('serve fail', rank, error?.stack);
      Atomics.store(new Int32Array(common.failed), 0, 1);
    }
    // Last, because the parent can wait for this, whatever happened.
    connect(common, child.buffers, rank).up.close(code);
    Atomics.store(busy, rank, 0);
    Atomics.notify(busy, 1);
  }
}
