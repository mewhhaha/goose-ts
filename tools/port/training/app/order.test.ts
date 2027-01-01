import * as Fx from "../lib/fx.ts";
import * as Schema from "../lib/schema.ts";
import { beforeEach, describe, expect, it, mock } from "../lib/testing.ts";
import { Clock, CoreLive, Ids, SettingsLive, Timestamp, type Actor } from "./core.ts";
import { Order, OrderId, OrderLineId, OrderNotFound, type OrderEvent, type OrderLine } from "./order.contracts.ts";
import { applyOrderEvent, Orders, OrdersLive, placeOrderSafely, totalOfOrder } from "./order.service.ts";

const user: Actor = { _tag: "User", userId: "u1" as Extract<Actor, { _tag: "User" }>["userId"], name: "Ada" };
const at = Timestamp.makeUnsafe(1_700_000_000_000);
const line = (overrides: Partial<OrderLine> = {}): OrderLine => ({
  id: OrderLineId.makeUnsafe("line_1"),
  sku: "A-1",
  title: "Lamp",
  quantity: 2,
  price: { amount: 1_250, currency: "EUR" },
  ...overrides,
});
const makeOrder = (overrides: Partial<Order> = {}): Order => ({
  id: OrderId.makeUnsafe("order_1"),
  number: 1,
  status: "draft",
  customer: user,
  lines: [line()],
  shipping: { name: "Ada", street: ["Main 1"], postalCode: "12345", city: "Lund", country: "SE" },
  total: { amount: 2_500, currency: "EUR" },
  note: null,
  tags: [],
  createdAt: at,
  updatedAt: at,
  archivedAt: null,
  ...overrides,
});
const TestLive = OrdersLive.pipe(
  Fx.provideTo(
    Fx.merge(
      CoreLive,
      SettingsLive,
      Fx.layerSucceed(Clock, { now: Fx.succeed(at), zone: "UTC" }),
      Fx.layerSucceed(Ids, { next: (prefix) => Fx.succeed(`${prefix}_test` as const) }),
    ),
  ),
);

describe("orders", () => {
  const publish = mock<(event: OrderEvent) => Promise<number>>();
  beforeEach(() => void publish.mockClear().mockResolvedValue(1));

  it("adds up the lines", () => {
    expect(totalOfOrder([line(), line({ quantity: 1, discount: 0.5 })])).toEqual({ amount: 3_125, currency: "EUR" });
    expect(totalOfOrder([])).toMatchObject({ amount: 0 });
  });
  it.each([
    ["OrderNoteChanged", "hello"],
    ["OrderNoteChanged", null],
  ] as const)("applies %s", async (_tag, note) => {
    const event: OrderEvent = { _tag, note, orderId: makeOrder().id, at, actor: user, sequence: 2 };
    const order = applyOrderEvent(makeOrder(), event);
    await publish(event);
    expect(order?.note).toBe(note);
    expect(publish).toHaveBeenCalledWith(expect.objectContaining<OrderEvent>({ _tag: "OrderNoteChanged" }));
  });
  it("changes lines", () => {
    const meta = { orderId: makeOrder().id, at, actor: user, sequence: 3 };
    const events: ReadonlyArray<OrderEvent> = [
      { _tag: "OrderLineAdded", ...meta, line: line({ id: OrderLineId.makeUnsafe("line_2") }) },
      { _tag: "OrderLineChanged", ...meta, lineId: line().id, quantity: 5 },
      { _tag: "OrderLineRemoved", ...meta, lineId: line().id },
      { _tag: "OrderStatusChanged", ...meta, from: "draft", to: "placed" },
    ];
    const order = events.reduce<Order | undefined>(applyOrderEvent, makeOrder());
    expect(order?.lines.map(({ id }) => id)).toStrictEqual(["line_2"]);
    expect(order).toMatchObject({ status: "placed", lines: [{ quantity: 2 }], shipping: { country: "SE" } });
  });
  it("reads what it writes", async () => {
    const program = Fx.gen(function* () {
      const encoded = yield* Schema.encode(Order)(makeOrder());
      const decoded = yield* Schema.decodeUnknown(Order)(JSON.parse(JSON.stringify(encoded)));
      const orders = yield* Orders;
      const missing = yield* orders.get(decoded.id).pipe(
        Fx.map(() => false),
        Fx.catchTag("OrderNotFound", (error) => Fx.succeed(error instanceof OrderNotFound && error.orderId === decoded.id)),
      );
      return { decoded, missing, statistics: orders.statistics([decoded]) };
    });
    const { decoded, missing, statistics } = await Fx.runPromise(program.pipe(Fx.provide(TestLive)));
    expect(decoded).toEqual(makeOrder());
    expect(missing).toBe(true);
    expect(statistics[0]?.count).toBe(1);
  });
  it("explains why it cannot place an order", async () => {
    const result = await Fx.runResult(placeOrderSafely(makeOrder().id, user).pipe(Fx.provide(TestLive)));
    if (result._tag === "Ok" && !result.value.ok) expect(result.value.message).toContain("No order");
    else expect(result).toHaveProperty("error.message");
  });
});
