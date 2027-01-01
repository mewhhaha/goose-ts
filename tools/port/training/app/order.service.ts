import * as Fx from "../lib/fx.ts";
import * as Schema from "../lib/schema.ts";
import { assertNever, Clock, Database, describeActor, Http, Ids, NotAllowed, Settings, Timestamp, type Actor } from "./core.ts";
import {
  Order,
  OrderConflict,
  OrderEmpty,
  OrderEvent,
  OrderId,
  OrderLineId,
  OrderNotFound,
  OrderPage,
  type OrderCommand,
  type OrderEventOf,
  type OrderLine,
  type OrderMoney,
  type OrderQuery,
  type OrderStatus,
  type OrderSummary,
} from "./order.contracts.ts";

const transitions = {
  draft: ["placed", "cancelled"],
  placed: ["paid", "cancelled"],
  paid: ["shipped", "cancelled"],
  shipped: ["done"],
  done: [],
  cancelled: [],
} as const satisfies Record<OrderStatus, ReadonlyArray<OrderStatus>>;
const canMove = (from: OrderStatus, to: OrderStatus): boolean => (transitions[from] as ReadonlyArray<OrderStatus>).includes(to);

export const totalOfOrder = (lines: ReadonlyArray<Pick<OrderLine, "price" | "quantity" | "discount">>): OrderMoney =>
  Fx.pipe(
    lines,
    Fx.Arr.map((line) => ({ ...line.price, amount: Math.round(line.price.amount * line.quantity * (1 - (line.discount ?? 0))) })),
    Fx.Arr.reduce({ amount: 0, currency: lines[0]?.price.currency ?? "EUR" } as OrderMoney, (sum, next) =>
      next.currency === sum.currency ? { ...sum, amount: sum.amount + next.amount } : sum,
    ),
  );

export function applyOrderEvent(order: Order | undefined, event: OrderEvent): Order | undefined {
  if (event._tag === "OrderCreated") return event.order;
  if (!order || order.id !== event.orderId) return order;
  const base = { ...order, updatedAt: event.at };
  switch (event._tag) {
    case "OrderLineAdded": {
      const lines = [...order.lines];
      lines.splice(event.index ?? lines.length, 0, event.line);
      return { ...base, lines, total: totalOfOrder(lines) };
    }
    case "OrderLineRemoved": {
      const lines = order.lines.filter((line) => line.id !== event.lineId);
      return { ...base, lines, total: totalOfOrder(lines) };
    }
    case "OrderLineChanged": {
      const lines = order.lines.map((line) =>
        line.id === event.lineId ? { ...line, quantity: event.quantity, ...(event.price ? { price: event.price } : {}) } : line,
      );
      return { ...base, lines, total: totalOfOrder(lines) };
    }
    case "OrderStatusChanged":
      return { ...base, status: event.to };
    case "OrderNoteChanged":
      return { ...base, note: event.note };
    case "OrderArchived":
      return { ...base, archivedAt: event.at };
    default:
      return assertNever(event);
  }
}

interface OrderRow {
  readonly id: string;
  readonly sequence: number;
  readonly payload: string;
  readonly created_at: number;
}

const makeOrders = Fx.gen(function* () {
  const database = yield* Database;
  const clock = yield* Clock;
  const ids = yield* Ids;
  const http = yield* Http;
  const { limits } = yield* Settings;
  const decodeEvent = Schema.decodeUnknown(OrderEvent);
  const select = database.prepare<OrderRow>("select * from order_events where id = ? order by sequence");
  const insert = database.prepare<never>("insert into order_events values (?, ?, ?, ?)");

  const events = Fx.fn("Orders.events")(function* (orderId: OrderId) {
    const rows = yield* select.all(orderId);
    return yield* Fx.forEach(rows, (row) => decodeEvent(JSON.parse(row.payload)), { concurrency: limits.concurrency });
  });
  const get = Fx.fn("Orders.get")(function* (orderId: OrderId) {
    const order = (yield* events(orderId)).reduce<Order | undefined>(applyOrderEvent, undefined);
    if (order === undefined) return yield* new OrderNotFound({ orderId });
    return order;
  });
  const append = <K extends OrderEvent["_tag"]>(
    tag: K,
    orderId: OrderId,
    actor: Actor,
    payload: Omit<OrderEventOf<K>, "_tag" | "orderId" | "at" | "actor" | "sequence">,
  ) =>
    Fx.gen(function* () {
      const at = Timestamp.makeUnsafe(yield* clock.now);
      const sequence = (yield* events(orderId)).length + 1;
      const event = { _tag: tag, orderId, at, actor, sequence, ...payload } as unknown as OrderEventOf<K>;
      yield* insert.run(orderId, sequence, JSON.stringify(event), at);
      return event;
    }).pipe(Fx.withSpan("Orders.append", { attributes: { tag, orderId } }));

  const handle = (command: OrderCommand, actor: Actor) => {
    switch (command._tag) {
      case "CreateOrder":
        return Fx.gen(function* () {
          if (command.lines.length === 0) return yield* new OrderEmpty();
          const id = OrderId.makeUnsafe(yield* ids.next("order"));
          const at = Timestamp.makeUnsafe(yield* clock.now);
          const lines = yield* Fx.forEach(command.lines, (line) =>
            ids.next("line").pipe(Fx.map((lineId) => ({ ...line, id: OrderLineId.makeUnsafe(lineId) }))),
          );
          const order: Order = {
            id,
            number: at % 100_000,
            status: "draft",
            customer: actor,
            lines,
            shipping: command.shipping,
            total: totalOfOrder(lines),
            note: command.note ?? null,
            tags: [],
            createdAt: at,
            updatedAt: at,
            archivedAt: null,
          };
          return yield* append("OrderCreated", id, actor, { order });
        });
      case "AddOrderLine":
        return Fx.gen(function* () {
          const order = yield* get(command.orderId);
          if (order.status !== "draft") {
            return yield* new OrderConflict({ orderId: order.id, expected: ["draft"], actual: order.status });
          }
          const lineId = OrderLineId.makeUnsafe(yield* ids.next("line"));
          return yield* append("OrderLineAdded", order.id, actor, { line: { ...command.line, id: lineId } });
        });
      case "RemoveOrderLine":
        return get(command.orderId).pipe(
          Fx.filterOrFail(
            (order) => order.lines.some((line) => line.id === command.lineId),
            (order) => new OrderConflict({ orderId: order.id, expected: ["draft"], actual: order.status }),
          ),
          Fx.flatMap((order) => append("OrderLineRemoved", order.id, actor, { lineId: command.lineId })),
        );
      case "SetOrderStatus":
        return get(command.orderId).pipe(
          Fx.tap((order) => Fx.logInfo("status", order.status, "to", command.status, "by", describeActor(actor))),
          Fx.filterOrFail(
            (order) => canMove(order.status, command.status),
            (order) => new OrderConflict({ orderId: order.id, expected: transitions[order.status], actual: order.status }),
          ),
          Fx.flatMap((order) =>
            append("OrderStatusChanged", order.id, actor, {
              from: order.status,
              to: command.status,
              ...(command.reason !== undefined ? { reason: command.reason } : {}),
            }),
          ),
        );
      case "ArchiveOrder":
        return Fx.gen(function* () {
          if (actor._tag === "Agent") return yield* new NotAllowed({ actor: actor.agentId, action: command._tag });
          const order = yield* get(command.orderId);
          return yield* append("OrderArchived", order.id, actor, {});
        });
    }
  };

  const list = Fx.fn(
    function* (query: OrderQuery) {
      const where = Object.entries({ status: query.status?.join(","), search: query.search }).flatMap(([name, value]) =>
        value === undefined ? [] : [`${name}=${encodeURIComponent(value)}`],
      );
      const page = yield* http.get(`/orders?${where.join("&")}&limit=${Math.min(query.limit, limits.page)}`, OrderPage);
      const compare: Record<OrderQuery["sort"], (a: OrderSummary, b: OrderSummary) => number> = {
        number: (a, b) => a.number - b.number,
        updatedAt: (a, b) => a.updatedAt - b.updatedAt,
        total: (a, b) => a.total.amount - b.total.amount,
      };
      const items = page.items.toSorted((a, b) => (query.descending ? -1 : 1) * compare[query.sort](a, b));
      return { ...page, items };
    },
    (effect, query) =>
      effect.pipe(
        Fx.retry({ times: 3, while: (error) => error._tag === "HttpError" && error.status >= 500 }),
        Fx.annotateLogs({ cursor: query.cursor, sort: query.sort }),
      ),
  );
  const statistics = (orders: ReadonlyArray<Order>) =>
    Fx.pipe(
      orders,
      Fx.Arr.filter((order) => order.archivedAt === null),
      Fx.Arr.groupBy((order) => order.status),
      (groups) =>
        Object.entries(groups).map(([status, members]) => ({
          status,
          count: members.length,
          revenue: members.reduce((sum, { total }) => sum + total.amount, 0),
          newest: members.reduce((a, b) => (a.createdAt > b.createdAt ? a : b)).id,
        })),
    );
  return { events, get, handle, list, statistics };
});

export class Orders extends Fx.Service<Orders, Fx.Success<typeof makeOrders>>()("app/Orders") {}
export const OrdersLive = Fx.layer(Orders, makeOrders);

export const placeOrder = Fx.fn("placeOrder")(function* (orderId: OrderId, actor: Actor) {
  const orders = yield* Orders;
  const before = yield* orders.get(orderId);
  if (before.lines.length === 0) return yield* new OrderEmpty();
  yield* orders.handle({ _tag: "SetOrderStatus", orderId, status: "placed" }, actor);
  const [after, log] = yield* Fx.all([orders.get(orderId), orders.events(orderId)], { concurrency: 2 });
  return { before, after, changes: log.length } as const;
});
export const placeOrderSafely = (orderId: OrderId, actor: Actor) =>
  placeOrder(orderId, actor).pipe(
    Fx.map(({ after, changes }) => ({ ok: true as const, order: after, changes })),
    Fx.catchTags({
      OrderNotFound: (error) => Fx.succeed({ ok: false as const, message: `No order ${error.orderId}` }),
      OrderConflict: (error) => Fx.succeed({ ok: false as const, message: `Is ${error.actual}, not ${error.expected.join(" or ")}` }),
      OrderEmpty: () => Fx.succeed({ ok: false as const, message: "Nothing to order" }),
    }),
    Fx.mapError((error) => new Error(`Failed: ${error._tag}`, { cause: error })),
  );
