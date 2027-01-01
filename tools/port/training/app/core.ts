import * as Fx from "../lib/fx.ts";
import * as Schema from "../lib/schema.ts";

export class DatabaseError extends Fx.TaggedError("DatabaseError")<{ readonly operation: string; readonly cause: unknown }> {}
export class HttpError extends Fx.TaggedError("HttpError")<{ readonly status: number; readonly url: string; readonly body?: string }> {}
export class NotAllowed extends Fx.TaggedError("NotAllowed")<{ readonly actor: string; readonly action: string }> {}

export interface Statement<Row> {
  all(...values: ReadonlyArray<unknown>): Fx.Fx<ReadonlyArray<Row>, DatabaseError>;
  first(...values: ReadonlyArray<unknown>): Fx.Fx<Fx.Option<Row>, DatabaseError>;
  run(...values: ReadonlyArray<unknown>): Fx.Fx<{ readonly changes: number }, DatabaseError>;
}
export class Database extends Fx.Service<
  Database,
  {
    readonly prepare: <Row extends object>(sql: string) => Statement<Row>;
    readonly transaction: <A, E, R>(body: Fx.Fx<A, E, R>) => Fx.Fx<A, E | DatabaseError, R>;
  }
>()("app/Database") {}
export class Clock extends Fx.Service<Clock, { readonly now: Fx.Fx<number>; readonly zone: string }>()("app/Clock") {}
export class Ids extends Fx.Service<Ids, { readonly next: <B extends string>(prefix: B) => Fx.Fx<`${B}_${string}`> }>()("app/Ids") {}
export class Settings extends Fx.Service<
  Settings,
  {
    readonly baseUrl: URL;
    readonly limits: { readonly page: number; readonly concurrency: number };
    readonly flags: ReadonlyMap<string, boolean>;
  }
>()("app/Settings") {}
export class Http extends Fx.Service<
  Http,
  {
    readonly get: <S extends Schema.Top>(
      path: string,
      schema: S,
    ) => Fx.Fx<S["Type"], HttpError | Schema.SchemaError | Fx.TimeoutError, S["Needs"]>;
    readonly post: <In extends Schema.Top, Out extends Schema.Top>(
      path: string,
      body: In["Type"],
      schemas: { readonly request: In; readonly response: Out },
    ) => Fx.Fx<Out["Type"], HttpError | Schema.SchemaError, In["Needs"] | Out["Needs"]>;
  }
>()("app/Http") {}

export const DatabaseLive = Fx.layer(
  Database,
  Fx.gen(function* () {
    const settings = yield* Settings;
    yield* Fx.logInfo("opening", settings.baseUrl.pathname);
    const statements = new Map<string, Statement<any>>();
    return {
      prepare: (sql) => {
        const known = statements.get(sql);
        if (known) return known;
        const run = (operation: string) =>
          Fx.tryPromise({ try: async () => [] as ReadonlyArray<never>, catch: (cause) => new DatabaseError({ operation, cause }) });
        const made: Statement<any> = {
          all: () => run("all"),
          first: () => run("first").pipe(Fx.map((rows) => Fx.Arr.head(rows))),
          run: () => run("run").pipe(Fx.as({ changes: 0 })),
        };
        statements.set(sql, made);
        return made;
      },
      transaction: (body) => body.pipe(Fx.withSpan("transaction")),
    };
  }),
);
export const HttpLive = Fx.layer(
  Http,
  Fx.gen(function* () {
    const { baseUrl } = yield* Settings;
    const send = (path: string, init: RequestInit) => {
      const url = new URL(path, baseUrl);
      return Fx.tryPromise({
        try: async (signal) => {
          const response = await fetch(url, { ...init, signal, headers: { "content-type": "application/json", ...init.headers } });
          if (!response.ok) throw new Error(`${response.status} ${await response.text()}`);
          return (await response.json()) as unknown;
        },
        catch: (error) => new HttpError({ status: 500, url: url.href, ...(error instanceof Error ? { body: error.message } : {}) }),
      });
    };
    return {
      get: (path, schema) => send(path, { method: "GET" }).pipe(Fx.timeout(5_000), Fx.flatMap(Schema.decodeUnknown(schema))),
      post: (path, body, { request, response }) =>
        Fx.succeed(body).pipe(
          Fx.flatMap((value) => send(path, { method: "POST", body: JSON.stringify({ value, tag: typeof request }) })),
          Fx.flatMap(Schema.decodeUnknown(response)),
        ),
    };
  }),
);
export const SettingsLive = Fx.layerSucceed(Settings, {
  baseUrl: new URL("http://localhost:4000"),
  limits: { page: 50, concurrency: 4 },
  flags: new Map([["archive", true]]),
});
export const CoreLive = Fx.merge(DatabaseLive, HttpLive).pipe(Fx.provideTo(SettingsLive));

export const Timestamp = Schema.Number.check(Schema.between(0, 8.64e15)).brand("Timestamp");
export type Timestamp = typeof Timestamp.Type;
export const Actor = Schema.TaggedUnion([
  Schema.TaggedStruct("User", { userId: Schema.NonEmpty.brand("UserId"), name: Schema.Trimmed, email: Schema.String.optional() }),
  Schema.TaggedStruct("Agent", { agentId: Schema.NonEmpty.brand("AgentId"), model: Schema.String, tools: Schema.Array(Schema.String) }),
  Schema.TaggedStruct("System", { reason: Schema.Literals(["schedule", "migration", "webhook"]) }),
]);
export type Actor = typeof Actor.Type;
export const describeActor = Actor.match({
  User: (user) => `${user.name} <${user.email ?? "unknown"}>`,
  Agent: (agent) => `${agent.model} with ${agent.tools.length} tools`,
  System: (system) => `system (${system.reason})` as const,
});

export type Brandless<T> = T extends string & Schema.Branded<any> ? string : T extends number & Schema.Branded<any> ? number : T extends object ? { [K in keyof T]: Brandless<T[K]> } : T;
export const assertNever = (value: never): never => {
  throw new Error(`Unexpected: ${JSON.stringify(value)}`);
};
