import * as Schema from "../lib/schema.ts";
import { TaggedError } from "../lib/fx.ts";
import { Actor, Timestamp } from "./core.ts";

export const OrderId = Schema.NonEmpty.check(Schema.pattern(/^order_/)).brand("OrderId");
export type OrderId = typeof OrderId.Type;
export const OrderLineId = Schema.NonEmpty.brand("OrderLineId");
export type OrderLineId = typeof OrderLineId.Type;
export const OrderStatus = Schema.Literals(["draft", "placed", "paid", "shipped", "done", "cancelled"]);
export type OrderStatus = typeof OrderStatus.Type;
export const OrderMoney = Schema.Struct({
  amount: Schema.Int.check(Schema.between(0, 1_000_000_00)),
  currency: Schema.Literals(["EUR", "USD", "SEK"]).withDefault(() => "EUR"),
});
export type OrderMoney = typeof OrderMoney.Type;
export const OrderLine = Schema.Struct({
  id: OrderLineId,
  sku: Schema.Trimmed,
  title: Schema.Trimmed.check(Schema.minLength(1), Schema.maxLength(200)),
  quantity: Schema.Int.check(Schema.between(1, 999)).withDefault(() => 1),
  price: OrderMoney,
  discount: Schema.Number.optional(),
  attributes: Schema.Record(Schema.String, Schema.NullOr(Schema.String)).optional(),
});
export type OrderLine = typeof OrderLine.Type;
export const OrderAddress = Schema.Struct({
  name: Schema.Trimmed,
  street: Schema.Array(Schema.Trimmed),
  postalCode: Schema.String,
  city: Schema.Trimmed,
  country: Schema.String.check(Schema.pattern(/^[A-Z]{2}$/)),
  phone: Schema.String.optional(),
});
export const Order = Schema.Struct({
  id: OrderId,
  number: Schema.Int,
  status: OrderStatus,
  customer: Actor,
  lines: Schema.Array(OrderLine),
  shipping: OrderAddress,
  billing: OrderAddress.optional(),
  total: OrderMoney,
  note: Schema.NullOr(Schema.String),
  tags: Schema.Array(Schema.String).withDefault(() => []),
  createdAt: Timestamp,
  updatedAt: Timestamp,
  archivedAt: Schema.NullOr(Timestamp),
});
export type Order = typeof Order.Type;
export type OrderEncoded = typeof Order.Encoded;
export const OrderSummary = Order.pick(["id", "number", "status", "total", "updatedAt"]).extend({
  lineCount: Schema.Int,
  customerName: Schema.String,
});
export type OrderSummary = typeof OrderSummary.Type;

const meta = { orderId: OrderId, at: Timestamp, actor: Actor, sequence: Schema.Int };
export const OrderEvent = Schema.TaggedUnion([
  Schema.TaggedStruct("OrderCreated", { ...meta, order: Order }),
  Schema.TaggedStruct("OrderLineAdded", { ...meta, line: OrderLine, index: Schema.Int.optional() }),
  Schema.TaggedStruct("OrderLineRemoved", { ...meta, lineId: OrderLineId }),
  Schema.TaggedStruct("OrderLineChanged", { ...meta, lineId: OrderLineId, quantity: Schema.Int, price: OrderMoney.optional() }),
  Schema.TaggedStruct("OrderStatusChanged", { ...meta, from: OrderStatus, to: OrderStatus, reason: Schema.String.optional() }),
  Schema.TaggedStruct("OrderNoteChanged", { ...meta, note: Schema.NullOr(Schema.String) }),
  Schema.TaggedStruct("OrderArchived", meta),
]);
export type OrderEvent = typeof OrderEvent.Type;
export type OrderEventOf<K extends OrderEvent["_tag"]> = Extract<OrderEvent, { readonly _tag: K }>;
export const OrderCommand = Schema.TaggedUnion([
  Schema.TaggedStruct("CreateOrder", { lines: Schema.Array(OrderLine.omit(["id"])), shipping: OrderAddress, note: Schema.String.optional() }),
  Schema.TaggedStruct("AddOrderLine", { orderId: OrderId, line: OrderLine.omit(["id"]) }),
  Schema.TaggedStruct("RemoveOrderLine", { orderId: OrderId, lineId: OrderLineId }),
  Schema.TaggedStruct("SetOrderStatus", { orderId: OrderId, status: OrderStatus, reason: Schema.String.optional() }),
  Schema.TaggedStruct("ArchiveOrder", { orderId: OrderId }),
]);
export type OrderCommand = typeof OrderCommand.Type;
export const OrderQuery = Schema.Struct({
  status: Schema.Array(OrderStatus).optional(),
  search: Schema.Trimmed.optional(),
  sort: Schema.Literals(["number", "updatedAt", "total"]).withDefault(() => "updatedAt"),
  descending: Schema.Boolean.withDefault(() => true),
  cursor: Schema.NullOr(Schema.String).withDefault(() => null),
  limit: Schema.Int.check(Schema.between(1, 100)).withDefault(() => 25),
});
export type OrderQuery = typeof OrderQuery.Type;
export const OrderPage = Schema.Struct({ items: Schema.Array(OrderSummary), next: Schema.NullOr(Schema.String), total: Schema.Int });

export class OrderNotFound extends TaggedError("OrderNotFound")<{ readonly orderId: OrderId }> {}
export class OrderConflict extends TaggedError("OrderConflict")<{
  readonly orderId: OrderId;
  readonly expected: ReadonlyArray<OrderStatus>;
  readonly actual: OrderStatus;
}> {}
export class OrderEmpty extends TaggedError("OrderEmpty") {}
