import * as Fx from "../lib/fx.ts";
import { columnsOf, create, persist, queryOptions, useMutation, useQuery, useQueryClient } from "../lib/data.ts";
import {
  cn,
  createContext,
  memo,
  useCallback,
  useContext,
  useEffect,
  useMemo,
  useReducer,
  useRef,
  useState,
  variants,
  type ComponentProps,
  type KeyboardEvent,
  type PropsWithChildren,
  type VariantProps,
} from "../lib/ui.ts";
import type { Order, OrderCommand, OrderId, OrderLine, OrderMoney, OrderStatus, OrderSummary } from "./order.contracts.ts";

// ---- State ----

interface OrderDraft {
  readonly lines: ReadonlyArray<Omit<OrderLine, "id">>;
  readonly note: string;
  readonly dirty: boolean;
}
interface OrderState {
  readonly drafts: Readonly<Record<string, OrderDraft>>;
  readonly selected: ReadonlySet<OrderId>;
  readonly filter: { readonly status: OrderStatus | "all"; readonly search: string };
  select(id: OrderId, options?: { readonly toggle?: boolean }): void;
  edit(key: string, change: Partial<OrderDraft> | ((draft: OrderDraft) => Partial<OrderDraft>)): void;
  setFilter<K extends keyof OrderState["filter"]>(name: K, value: OrderState["filter"][K]): void;
  reset(): void;
}
const emptyDraft: OrderDraft = { lines: [], note: "", dirty: false };
export const useOrderStore = create<OrderState>()(
  persist(
    (set, get) => ({
      drafts: {},
      selected: new Set<OrderId>(),
      filter: { status: "all", search: "" },
      select: (id, options) =>
        set((state) => {
          const selected = new Set(options?.toggle ? state.selected : []);
          if (options?.toggle && state.selected.has(id)) selected.delete(id);
          else selected.add(id);
          return { selected };
        }),
      edit: (key, change) => {
        const draft = get().drafts[key] ?? emptyDraft;
        const next = typeof change === "function" ? change(draft) : change;
        set((state) => ({ drafts: { ...state.drafts, [key]: { ...draft, ...next, dirty: true } } }));
      },
      setFilter: (name, value) => set((state) => ({ filter: { ...state.filter, [name]: value } })),
      reset: () => set({ drafts: {}, selected: new Set() }),
    }),
    { name: "orders", version: 2, keep: ({ drafts, filter }) => ({ drafts, filter }) },
  ),
);

// ---- Data ----

const orderKeys = {
  all: ["orders"] as const,
  list: (filter: OrderState["filter"]) => [...orderKeys.all, "list", filter] as const,
  detail: (id: OrderId) => [...orderKeys.all, "detail", id] as const,
};
async function request<T>(path: string, init?: RequestInit): Promise<T> {
  const response = await fetch(path, init);
  if (!response.ok) throw new Error(response.statusText);
  return (await response.json()) as T;
}
const orderQuery = (id: OrderId) =>
  queryOptions({
    queryKey: orderKeys.detail(id),
    queryFn: ({ signal }) => request<Order>(`/orders/${id}`, { signal }),
    staleTime: 30_000,
  });
const ordersQuery = (filter: OrderState["filter"]) =>
  queryOptions({
    queryKey: orderKeys.list(filter),
    queryFn: ({ queryKey: [, , { status, search }], signal }) =>
      request<ReadonlyArray<OrderSummary>>(`/orders?status=${status}&search=${encodeURIComponent(search)}`, { signal }),
    select: (orders) => orders.filter((order) => filter.status === "all" || order.status === filter.status),
  });
function useOrderCommand(id: OrderId) {
  const client = useQueryClient();
  return useMutation({
    mutationFn: (command: OrderCommand) => request<Order>(`/orders/${id}/commands`, { method: "POST", body: JSON.stringify(command) }),
    onMutate: async (command) => {
      const { queryKey } = orderQuery(id);
      await client.cancelQueries({ queryKey });
      const previous = client.getQueryData(queryKey);
      if (previous && command._tag === "SetOrderStatus") client.setQueryData(queryKey, { ...previous, status: command.status });
      return { previous };
    },
    onError: (_error, _command, context) => {
      if (context?.previous) client.setQueryData(orderQuery(id).queryKey, context.previous);
    },
    onSettled: () => client.invalidateQueries({ queryKey: orderKeys.all }),
  });
}

// ---- Components ----

const orderBadge = variants("inline-flex items-center rounded px-2 text-xs", {
  variants: {
    tone: { neutral: "bg-gray-100", good: "bg-green-100", bad: "bg-red-100", busy: ["bg-blue-100", "animate-pulse"] },
    size: { small: "h-4", large: "h-6 font-medium" },
    outlined: { true: "border", false: "border-0" },
  },
  defaults: { tone: "neutral", size: "small" },
  compound: [{ tone: "bad", outlined: true, className: "border-red-500" }],
});
type OrderBadgeProps = Omit<ComponentProps<"span">, "ref"> & VariantProps<typeof orderBadge>;
export function OrderBadge({ tone, size, outlined, className, ...rest }: OrderBadgeProps) {
  return <span className={orderBadge({ tone, size, outlined, className })} {...rest} />;
}
const toneOf: Record<OrderStatus, NonNullable<OrderBadgeProps["tone"]>> = {
  draft: "neutral",
  placed: "busy",
  paid: "busy",
  shipped: "good",
  done: "good",
  cancelled: "bad",
};
const formatMoney = ({ amount, currency }: OrderMoney, locale = "en") =>
  new Intl.NumberFormat(locale, { style: "currency", currency }).format(amount / 100);

const OrderContext = createContext<{ readonly id: OrderId; readonly send: (command: OrderCommand) => void } | null>(null);
function useOrder() {
  const context = useContext(OrderContext);
  if (!context) throw new Error("useOrder needs an OrderProvider");
  return context;
}
export function OrderProvider({ id, children }: PropsWithChildren<{ readonly id: OrderId }>) {
  const { mutate } = useOrderCommand(id);
  const value = useMemo(() => ({ id, send: mutate }), [id, mutate]);
  return <OrderContext value={value}>{children}</OrderContext>;
}

interface OrderLineRowProps {
  readonly line: OrderLine;
  readonly editable?: boolean;
  readonly onRemove?: (id: OrderLine["id"]) => void;
}
const OrderLineRow = memo(function OrderLineRow({ line, editable = false, onRemove }: OrderLineRowProps) {
  const [open, setOpen] = useState(false);
  const attributes = Object.entries(line.attributes ?? {}).filter((entry): entry is [string, string] => entry[1] !== null);
  return (
    <>
      <tr className={cn("border-b", open && "bg-gray-50")} onClick={() => setOpen((value) => !value)}>
        <td>{line.title}</td>
        <td>{line.quantity}</td>
        <td>{formatMoney(line.price)}</td>
        <td>
          {editable && onRemove ? (
            <button
              type="button"
              aria-label={`Remove ${line.title}`}
              onClick={(event) => {
                event.stopPropagation();
                onRemove(line.id);
              }}
            >
              ×
            </button>
          ) : null}
        </td>
      </tr>
      {open && attributes.length > 0 && (
        <tr>
          <td colSpan={4}>
            <ul>
              {attributes.map(([name, value]) => (
                <li key={name} style={{ paddingLeft: 8, "--accent": value.length }}>
                  {name}: {value}
                </li>
              ))}
            </ul>
          </td>
        </tr>
      )}
    </>
  );
});

export function OrderDetails({ id }: { readonly id: OrderId }) {
  const query = useQuery(orderQuery(id));
  const draft = useOrderStore((state) => state.drafts[id]);
  const edit = useOrderStore((state) => state.edit);
  const { send } = useOrder();
  const input = useRef<HTMLInputElement>(null);
  useEffect(() => {
    if (draft?.dirty) input.current?.focus();
    return () => input.current?.blur();
  }, [draft?.dirty]);
  const remove = useCallback((lineId: OrderLine["id"]) => send({ _tag: "RemoveOrderLine", orderId: id, lineId }), [id, send]);
  const onKeyDown = (event: KeyboardEvent<HTMLInputElement>) => {
    if (event.key !== "Enter" || event.shiftKey) return;
    event.preventDefault();
    edit(id, ({ note }) => ({ note: note.trim() }));
  };
  if (query.isPending) return <p aria-busy>Loading…</p>;
  if (query.isError) return <p role="alert">{query.error.message}</p>;
  const order = query.data;
  const actions = ({ draft: "placed", placed: "paid", paid: "shipped", shipped: "done" } as const satisfies Partial<Record<OrderStatus, OrderStatus>>)[
    order.status as "draft" | "placed" | "paid" | "shipped"
  ];
  return (
    <article className="flex flex-col gap-2">
      <header>
        <h2>Order {order.number}</h2>
        <OrderBadge tone={toneOf[order.status]} size="large" outlined={order.status === "cancelled"}>
          {order.status}
        </OrderBadge>
      </header>
      <table>
        <tbody>
          {order.lines.map((line) => (
            <OrderLineRow key={line.id} line={line} editable={order.status === "draft"} onRemove={remove} />
          ))}
        </tbody>
      </table>
      <label>
        Note
        <input
          ref={input}
          value={draft?.note ?? order.note ?? ""}
          onChange={(event) => edit(id, { note: event.target.value })}
          onKeyDown={onKeyDown}
        />
      </label>
      <footer>
        {formatMoney(order.total)}
        {actions ? <button onClick={() => send({ _tag: "SetOrderStatus", orderId: id, status: actions })}>{actions}</button> : null}
      </footer>
    </article>
  );
}

const column = columnsOf<OrderSummary>();
export const orderColumns = [
  column.accessor("number", { header: "#", sort: (a, b) => a - b }),
  column.accessor("customerName", { header: "Customer", cell: ({ value }) => value.toUpperCase() }),
  column.accessor("total.amount", { header: "Total", cell: ({ value, row }) => formatMoney({ amount: value, currency: row.total.currency }) }),
  column.accessor((row) => toneOf[row.status], { id: "tone", header: "Status", cell: ({ value, row }) => <OrderBadge tone={value}>{row.status}</OrderBadge> }),
] as const;

type SortAction = { readonly type: "toggle"; readonly by: string } | { readonly type: "clear" };
const sortOrders = (state: { readonly by: string | null; readonly down: boolean }, action: SortAction) => {
  switch (action.type) {
    case "toggle":
      return state.by === action.by ? { ...state, down: !state.down } : { by: action.by, down: false };
    case "clear":
      return { by: null, down: false };
  }
};
export function OrderList({ onOpen }: { readonly onOpen?: (order: OrderSummary) => void }) {
  const filter = useOrderStore((state) => state.filter);
  const selected = useOrderStore((state) => state.selected);
  const { select, setFilter } = useOrderStore.getState();
  const { data: orders = [], status } = useQuery(ordersQuery(filter));
  const [sort, dispatch] = useReducer(sortOrders, { by: null, down: false });
  const groups = useMemo(
    () =>
      Fx.pipe(
        orders,
        Fx.Arr.filter((order) => order.customerName.includes(filter.search)),
        Fx.Arr.map((order) => ({ ...order, chosen: selected.has(order.id) })),
        Fx.Arr.groupBy((order) => order.status),
      ),
    [orders, filter.search, selected],
  );
  return (
    <section aria-busy={status === "pending"}>
      <form onSubmit={(event) => event.preventDefault()}>
        <input type="search" placeholder="Search" value={filter.search} onChange={({ target }) => setFilter("search", target.value)} />
        <select value={filter.status} onChange={({ target }) => setFilter("status", target.value as OrderStatus | "all")}>
          {(["all", ...Object.keys(toneOf)] as const).map((name) => (
            <option key={name} value={name}>
              {name}
            </option>
          ))}
        </select>
        {orderColumns.map(({ header, id }) => (
          <button key={id} type="button" aria-selected={sort.by === id} onClick={() => dispatch({ type: "toggle", by: id })}>
            {header}
          </button>
        ))}
      </form>
      {Object.entries(groups).map(([name, members]) => (
        <ul key={name} aria-label={name}>
          {members.map((order) => (
            <li
              key={order.id}
              className={cn({ "font-bold": order.chosen }, "cursor-pointer")}
              onClick={(event) => select(order.id, { toggle: event.metaKey })}
              onDoubleClick={() => onOpen?.(order)}
            >
              {order.number} {order.customerName} {formatMoney(order.total)}
            </li>
          ))}
        </ul>
      ))}
    </section>
  );
}
