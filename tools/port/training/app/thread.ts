import * as Fx from "../lib/fx.ts";
import * as Schema from "../lib/schema.ts";
import { Emitter, type DeepKeys, type DeepValue } from "../lib/data.ts";
import { Clock, Database, DatabaseError, Http, Ids, Timestamp, assertNever } from "./core.ts";

// A conversation that a program writes to while others read it.

export const ThreadId = Schema.NonEmpty.brand("ThreadId");
export type ThreadId = typeof ThreadId.Type;
export const ThreadModel = Schema.Union([
  Schema.Struct({ provider: Schema.Literal("local"), path: Schema.String, threads: Schema.Int.withDefault(() => 4) }),
  Schema.Struct({ provider: Schema.Literal("hosted"), url: Schema.Url, key: Schema.String.optional(), region: Schema.Literals(["eu", "us"]) }),
]);
export type ThreadModel = typeof ThreadModel.Type;
export const ThreadPart = Schema.TaggedUnion([
  Schema.TaggedStruct("Text", { text: Schema.String, streaming: Schema.Boolean.withDefault(() => false) }),
  Schema.TaggedStruct("Image", { url: Schema.Url, width: Schema.Int, height: Schema.Int, alt: Schema.String.optional() }),
  Schema.TaggedStruct("ToolCall", {
    callId: Schema.String,
    name: Schema.Literals(["read", "write", "search", "run"]),
    input: Schema.Record(Schema.String, Schema.Unknown),
    output: Schema.NullOr(Schema.String),
    state: Schema.Literals(["pending", "running", "done", "failed"]),
  }),
]);
export type ThreadPart = typeof ThreadPart.Type;
export const ThreadMessage = Schema.Struct({
  id: Schema.NonEmpty.brand("ThreadMessageId"),
  role: Schema.Literals(["user", "assistant", "system"]),
  parts: Schema.Array(ThreadPart),
  parent: Schema.NullOr(Schema.NonEmpty.brand("ThreadMessageId")),
  createdAt: Timestamp,
  usage: Schema.Struct({ input: Schema.Int, output: Schema.Int, cached: Schema.Int.optional() }).optional(),
});
export type ThreadMessage = typeof ThreadMessage.Type;
export const Thread = Schema.Struct({
  id: ThreadId,
  title: Schema.Trimmed,
  model: ThreadModel,
  messages: Schema.Array(ThreadMessage),
  settings: Schema.Struct({
    temperature: Schema.Number.check(Schema.between(0, 2)).withDefault(() => 1),
    tools: Schema.Record(Schema.String, Schema.Boolean),
    limits: Schema.Struct({ turns: Schema.Int, seconds: Schema.Int, tokens: Schema.NullOr(Schema.Int) }),
  }),
});
export type Thread = typeof Thread.Type;
export class ThreadClosed extends Fx.TaggedError("ThreadClosed")<{ readonly threadId: ThreadId; readonly at: Timestamp }> {}
export class ThreadBusy extends Fx.TaggedError("ThreadBusy")<{ readonly threadId: ThreadId; readonly running: number }> {}

type ThreadState =
  | { readonly kind: "idle"; readonly thread: Thread }
  | { readonly kind: "running"; readonly thread: Thread; readonly since: Timestamp; readonly calls: ReadonlyMap<string, Extract<ThreadPart, { _tag: "ToolCall" }>> }
  | { readonly kind: "waiting"; readonly thread: Thread; readonly question: string; readonly choices: readonly [string, ...Array<string>] }
  | { readonly kind: "closed"; readonly thread: Thread; readonly at: Timestamp; readonly error?: Error };
type ThreadStateOf<K extends ThreadState["kind"]> = Extract<ThreadState, { readonly kind: K }>;
interface ThreadEvents {
  state: [next: ThreadState, previous: ThreadState];
  part: [messageId: ThreadMessage["id"], index: number, part: ThreadPart];
  usage: [total: { readonly input: number; readonly output: number }];
  closed: [];
}
type ThreadTransitions = {
  readonly [K in ThreadState["kind"]]: {
    readonly [Next in ThreadState["kind"]]?: (from: ThreadStateOf<K>, at: Timestamp) => Omit<ThreadStateOf<Next>, "thread" | "kind">;
  };
};
const threadTransitions = {
  idle: { running: (_from, since) => ({ since, calls: new Map() }), closed: (_from, at) => ({ at }) },
  running: {
    idle: () => ({}),
    waiting: ({ calls }) => ({ question: `Allow ${[...calls.values()].map((call) => call.name).join(", ")}?`, choices: ["yes", "no"] }),
    closed: (_from, at) => ({ at }),
  },
  waiting: { running: (_from, since) => ({ since, calls: new Map() }), closed: (_from, at) => ({ at }) },
  closed: {},
} as const satisfies ThreadTransitions;

export const textOfThreadPart = ThreadPart.match({
  Text: ({ text, streaming }) => (streaming ? `${text}…` : text),
  Image: ({ alt, width, height }) => alt ?? `${width}×${height}`,
  ToolCall: ({ name, input, output }) => `${name}(${Object.keys(input).join(", ")})${output === null ? "" : ` → ${output.slice(0, 80)}`}`,
});

export class ThreadSession extends Emitter<ThreadEvents> {
  #state: ThreadState;
  readonly #queue: Array<{ readonly part: ThreadPart; readonly resolve: (accepted: boolean) => void }> = [];
  constructor(thread: Thread) {
    super();
    this.#state = { kind: "idle", thread };
  }
  get thread(): Thread {
    return this.#state.thread;
  }
  is<K extends ThreadState["kind"]>(kind: K): this is this & { readonly current: ThreadStateOf<K> } {
    return this.#state.kind === kind;
  }
  get current(): ThreadState {
    return this.#state;
  }
  move(kind: ThreadState["kind"], at: Timestamp): Fx.Result<ThreadState, ThreadClosed | ThreadBusy> {
    const from = this.#state;
    if (from.kind === "closed") return { _tag: "Err", error: new ThreadClosed({ threadId: from.thread.id, at: from.at }) };
    const step = (threadTransitions as ThreadTransitions)[from.kind][kind] as ((from: ThreadState, at: Timestamp) => object) | undefined;
    if (!step) return { _tag: "Err", error: new ThreadBusy({ threadId: from.thread.id, running: from.kind === "running" ? from.calls.size : 0 }) };
    const next = { ...step(from, at), kind, thread: from.thread } as ThreadState;
    this.#state = next;
    this.emit("state", next, from);
    if (next.kind === "closed") this.emit("closed");
    return { _tag: "Ok", value: next };
  }
  append(messageId: ThreadMessage["id"], part: ThreadPart): void {
    const { thread } = this.#state;
    const messages = thread.messages.map((message) => {
      if (message.id !== messageId) return message;
      const last = message.parts.at(-1);
      if (last?._tag === "Text" && part._tag === "Text" && last.streaming) {
        return { ...message, parts: [...message.parts.slice(0, -1), { ...part, text: last.text + part.text }] };
      }
      return { ...message, parts: [...message.parts, part] };
    });
    this.#state = { ...this.#state, thread: { ...thread, messages } };
    this.emit("part", messageId, (messages.find(({ id }) => id === messageId)?.parts.length ?? 1) - 1, part);
  }
  async *parts(signal?: AbortSignal): AsyncGenerator<readonly [ThreadMessage["id"], ThreadPart], number, undefined> {
    let count = 0;
    while (!signal?.aborted && !this.is("closed")) {
      const [id, , part] = await this.once("part", signal);
      count += 1;
      yield [id, part] as const;
    }
    return count;
  }
  usage() {
    return this.thread.messages.reduce(
      (sum, { usage }) => ({ input: sum.input + (usage?.input ?? 0), output: sum.output + (usage?.output ?? 0), cached: sum.cached + (usage?.cached ?? 0) }),
      { input: 0, output: 0, cached: 0 },
    );
  }
}

// ---- Settings by path ----

export function readThreadSetting<const P extends DeepKeys<Thread["settings"]>>(thread: Thread, path: P): DeepValue<Thread["settings"], P> {
  return path.split(".").reduce<unknown>((value, key) => (value as Record<string, unknown> | undefined)?.[key], thread.settings) as DeepValue<Thread["settings"], P>;
}
const defaultsOfThread = {
  temperature: 1,
  tools: { read: true, write: false },
  limits: { turns: 20, seconds: 600, tokens: null },
} satisfies Thread["settings"];
export const threadLimits = (thread: Thread) =>
  [readThreadSetting(thread, "limits.turns"), readThreadSetting(thread, "limits.seconds"), readThreadSetting(thread, "limits.tokens") ?? Infinity] as const;

// ---- Service ----

const makeThreads = Fx.gen(function* () {
  const database = yield* Database;
  const ids = yield* Ids;
  const clock = yield* Clock;
  const http = yield* Http;
  const sessions = new Map<ThreadId, ThreadSession>();
  const save = database.prepare<{ readonly id: string }>("insert or replace into threads values (?, ?)");
  const load = database.prepare<{ readonly id: string; readonly json: string }>("select * from threads where id = ?");

  const open = Fx.fn("Threads.open")(function* (id: ThreadId) {
    const known = sessions.get(id);
    if (known) return known;
    const row = yield* load.first(id);
    if (!Fx.isSome(row)) return yield* new DatabaseError({ operation: "open", cause: id });
    const session = new ThreadSession(yield* Schema.decodeUnknown(Thread, { errors: "all" })(JSON.parse(row.value.json)));
    sessions.set(id, session);
    return session;
  });
  const reply = Fx.fn("Threads.reply")(function* (id: ThreadId, text: string, options: { readonly model?: ThreadModel; readonly retry?: number } = {}) {
    const session = yield* open(id);
    const at = Timestamp.makeUnsafe(yield* clock.now);
    const moved = session.move("running", at);
    if (moved._tag === "Err") return yield* moved.error;
    const model = options.model ?? session.thread.model;
    const target = model.provider === "hosted" ? model.url.href : `file://${model.path}?threads=${model.threads}`;
    const answer = yield* http
      .post(target, { text, history: session.thread.messages.length }, { request: Schema.Struct({ text: Schema.String, history: Schema.Int }), response: Schema.Array(ThreadPart) })
      .pipe(
        Fx.retry({ times: options.retry ?? 2, schedule: Fx.exponential(100) }),
        Fx.catchTag("HttpError", (error) =>
          error.status === 429 ? Fx.succeed([{ _tag: "Text", text: "Too many requests", streaming: false } satisfies ThreadPart]) : Fx.fail(error),
        ),
      );
    const messageId = ThreadMessage.fields.id.makeUnsafe(yield* ids.next("message"));
    for (const part of answer) {
      switch (part._tag) {
        case "Text":
        case "Image":
          session.append(messageId, part);
          break;
        case "ToolCall":
          if (part.state === "failed") yield* Fx.logWarning(part.callId, textOfThreadPart(part));
          session.append(messageId, { ...part, state: part.output === null ? "pending" : "done" });
          break;
        default:
          assertNever(part);
      }
    }
    session.move("idle", at);
    yield* save.run(id, JSON.stringify(yield* Schema.encode(Thread)(session.thread)));
    return { parts: answer.length, usage: session.usage() };
  });
  const remove = (selected: Iterable<ThreadId>) =>
    Fx.forEach(
      selected,
      (id) =>
        open(id).pipe(
          Fx.tap((session) => session.move("closed", Timestamp.makeUnsafe(0))),
          Fx.match({ onFailure: ({ _tag, message }) => ({ id, error: `${_tag}: ${message}` }), onSuccess: () => ({ id, error: null }) }),
        ),
      { concurrency: "unbounded" },
    ).pipe(Fx.map((results) => results.filter((result) => result.error !== null)));
  const create = (title: string, settings: Partial<Thread["settings"]> = {}) =>
    Fx.all({ id: ids.next("thread"), now: clock.now }).pipe(
      Fx.map(({ id }) => ({
        id: ThreadId.makeUnsafe(id),
        title,
        model: { provider: "local", path: "/models/small", threads: 4 } as const,
        messages: [],
        settings: { ...defaultsOfThread, ...settings },
      })),
      Fx.tap((thread) => save.run(thread.id, JSON.stringify(thread))),
    );
  return { open, reply, remove, create };
});
export class Threads extends Fx.Service<Threads, Fx.Success<typeof makeThreads>>()("app/Threads") {}
export const ThreadsLive = Fx.layer(Threads, makeThreads);
