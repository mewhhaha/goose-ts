// Components in the manner of React, with the types of elements, props and hooks.

export type Key = string | number | bigint;
export type Node = Element | string | number | bigint | Iterable<Node> | boolean | null | undefined;
export interface Element<P = unknown, T extends string | Component<any> = string | Component<any>> {
  readonly type: T;
  readonly props: P;
  readonly key: string | null;
}
export type Component<P = {}> = (props: P) => Node;
export type Ref<T> = ((instance: T | null) => void | (() => void)) | { current: T | null } | null;
export interface Attributes {
  key?: Key | null | undefined;
}
export type PropsWithChildren<P = unknown> = P & { children?: Node | undefined };

interface SyntheticEvent<T = globalThis.Element, E = Event> {
  readonly nativeEvent: E;
  readonly currentTarget: EventTarget & T;
  readonly target: EventTarget;
  preventDefault(): void;
  stopPropagation(): void;
  isDefaultPrevented(): boolean;
}
export interface MouseEvent<T = globalThis.Element> extends SyntheticEvent<T, globalThis.MouseEvent> {
  readonly button: number;
  readonly clientX: number;
  readonly clientY: number;
  readonly metaKey: boolean;
  readonly shiftKey: boolean;
}
export interface KeyboardEvent<T = globalThis.Element> extends SyntheticEvent<T, globalThis.KeyboardEvent> {
  readonly key: string;
  readonly code: string;
  readonly altKey: boolean;
  readonly ctrlKey: boolean;
  readonly metaKey: boolean;
  readonly shiftKey: boolean;
}
export interface ChangeEvent<T = globalThis.Element> extends SyntheticEvent<T> {
  readonly target: EventTarget & T;
}
export interface FormEvent<T = globalThis.Element> extends SyntheticEvent<T> {}
type Handler<E extends SyntheticEvent<any>> = { bivarianceHack(event: E): void }["bivarianceHack"];

export interface DOMAttributes<T> {
  children?: Node | undefined;
  onClick?: Handler<MouseEvent<T>> | undefined;
  onDoubleClick?: Handler<MouseEvent<T>> | undefined;
  onMouseEnter?: Handler<MouseEvent<T>> | undefined;
  onMouseLeave?: Handler<MouseEvent<T>> | undefined;
  onKeyDown?: Handler<KeyboardEvent<T>> | undefined;
  onKeyUp?: Handler<KeyboardEvent<T>> | undefined;
  onChange?: Handler<ChangeEvent<T>> | undefined;
  onInput?: Handler<FormEvent<T>> | undefined;
  onSubmit?: Handler<FormEvent<T>> | undefined;
  onFocus?: Handler<SyntheticEvent<T, FocusEvent>> | undefined;
  onBlur?: Handler<SyntheticEvent<T, FocusEvent>> | undefined;
  onScroll?: Handler<SyntheticEvent<T, UIEvent>> | undefined;
}
export interface AriaAttributes {
  "aria-label"?: string | undefined;
  "aria-labelledby"?: string | undefined;
  "aria-describedby"?: string | undefined;
  "aria-hidden"?: boolean | "true" | "false" | undefined;
  "aria-expanded"?: boolean | undefined;
  "aria-selected"?: boolean | undefined;
  "aria-disabled"?: boolean | undefined;
  "aria-busy"?: boolean | undefined;
  "aria-live"?: "off" | "assertive" | "polite" | undefined;
  "aria-current"?: boolean | "page" | "step" | "date" | undefined;
}
export type CSSProperties = {
  [K in keyof CSSStyleDeclaration as CSSStyleDeclaration[K] extends string ? K : never]?: string | number | undefined;
} & { [K in `--${string}`]?: string | number };
export interface HTMLAttributes<T> extends AriaAttributes, DOMAttributes<T> {
  className?: string | undefined;
  id?: string | undefined;
  role?: string | undefined;
  title?: string | undefined;
  tabIndex?: number | undefined;
  hidden?: boolean | undefined;
  draggable?: boolean | undefined;
  style?: CSSProperties | undefined;
  lang?: string | undefined;
  dir?: "ltr" | "rtl" | "auto" | undefined;
}
export interface ButtonAttributes<T> extends HTMLAttributes<T> {
  disabled?: boolean | undefined;
  type?: "submit" | "reset" | "button" | undefined;
  name?: string | undefined;
  value?: string | ReadonlyArray<string> | number | undefined;
}
export interface InputAttributes<T> extends HTMLAttributes<T> {
  accept?: string | undefined;
  autoComplete?: string | undefined;
  autoFocus?: boolean | undefined;
  checked?: boolean | undefined;
  disabled?: boolean | undefined;
  max?: number | string | undefined;
  min?: number | string | undefined;
  multiple?: boolean | undefined;
  name?: string | undefined;
  placeholder?: string | undefined;
  readOnly?: boolean | undefined;
  required?: boolean | undefined;
  type?: "text" | "number" | "checkbox" | "search" | "email" | "password" | "date" | (string & {}) | undefined;
  value?: string | ReadonlyArray<string> | number | undefined;
}
export interface AnchorAttributes<T> extends HTMLAttributes<T> {
  href?: string | undefined;
  rel?: string | undefined;
  target?: "_self" | "_blank" | "_parent" | "_top" | (string & {}) | undefined;
}
export interface SelectAttributes<T> extends HTMLAttributes<T> {
  disabled?: boolean | undefined;
  multiple?: boolean | undefined;
  name?: string | undefined;
  value?: string | ReadonlyArray<string> | number | undefined;
}
type Detailed<E extends HTMLAttributes<T>, T> = Attributes & { ref?: Ref<T> | undefined } & E;

export interface IntrinsicElements {
  a: Detailed<AnchorAttributes<HTMLAnchorElement>, HTMLAnchorElement>;
  article: Detailed<HTMLAttributes<HTMLElement>, HTMLElement>;
  button: Detailed<ButtonAttributes<HTMLButtonElement>, HTMLButtonElement>;
  div: Detailed<HTMLAttributes<HTMLDivElement>, HTMLDivElement>;
  footer: Detailed<HTMLAttributes<HTMLElement>, HTMLElement>;
  form: Detailed<HTMLAttributes<HTMLFormElement>, HTMLFormElement>;
  h1: Detailed<HTMLAttributes<HTMLHeadingElement>, HTMLHeadingElement>;
  h2: Detailed<HTMLAttributes<HTMLHeadingElement>, HTMLHeadingElement>;
  header: Detailed<HTMLAttributes<HTMLElement>, HTMLElement>;
  input: Detailed<InputAttributes<HTMLInputElement>, HTMLInputElement>;
  label: Detailed<HTMLAttributes<HTMLLabelElement> & { htmlFor?: string | undefined }, HTMLLabelElement>;
  li: Detailed<HTMLAttributes<HTMLLIElement>, HTMLLIElement>;
  option: Detailed<HTMLAttributes<HTMLOptionElement> & { value?: string | number | undefined }, HTMLOptionElement>;
  p: Detailed<HTMLAttributes<HTMLParagraphElement>, HTMLParagraphElement>;
  section: Detailed<HTMLAttributes<HTMLElement>, HTMLElement>;
  select: Detailed<SelectAttributes<HTMLSelectElement>, HTMLSelectElement>;
  span: Detailed<HTMLAttributes<HTMLSpanElement>, HTMLSpanElement>;
  table: Detailed<HTMLAttributes<HTMLTableElement>, HTMLTableElement>;
  tbody: Detailed<HTMLAttributes<HTMLTableSectionElement>, HTMLTableSectionElement>;
  td: Detailed<HTMLAttributes<HTMLTableCellElement> & { colSpan?: number | undefined }, HTMLTableCellElement>;
  tr: Detailed<HTMLAttributes<HTMLTableRowElement>, HTMLTableRowElement>;
  ul: Detailed<HTMLAttributes<HTMLUListElement>, HTMLUListElement>;
}
export type ComponentProps<T extends keyof IntrinsicElements | Component<any>> =
  T extends Component<infer P> ? P : T extends keyof IntrinsicElements ? IntrinsicElements[T] : {};
export type ComponentPropsWithoutRef<T extends keyof IntrinsicElements | Component<any>> = Omit<ComponentProps<T>, "ref">;

declare global {
  namespace JSX {
    type Element = import("./ui.ts").Element<any, any>;
    type ElementType = keyof IntrinsicElements | ((props: any) => Node);
    interface ElementChildrenAttribute {
      children: {};
    }
    interface IntrinsicAttributes extends Attributes {}
    interface IntrinsicElements extends UiElements {}
  }
}
interface UiElements extends IntrinsicElements {}

// ---- Hooks ----

export type Dispatch<A> = (value: A) => void;
export type SetStateAction<S> = S | ((previous: S) => S);
export type DependencyList = ReadonlyArray<unknown>;
export declare function useState<S>(initial: S | (() => S)): [S, Dispatch<SetStateAction<S>>];
export declare function useState<S = undefined>(): [S | undefined, Dispatch<SetStateAction<S | undefined>>];
export declare function useReducer<S, A extends ReadonlyArray<any>>(
  reducer: (state: S, ...args: A) => S,
  initial: S,
): [S, (...args: A) => void];
export declare function useMemo<T>(factory: () => T, deps: DependencyList): T;
export declare function useCallback<T extends Function>(callback: T, deps: DependencyList): T;
export declare function useEffect(effect: () => void | (() => void), deps?: DependencyList): void;
export declare function useRef<T>(initial: T): { current: T };
export declare function useRef<T>(initial: T | null): { current: T | null };
export declare function useRef<T>(initial: T | undefined): { current: T | undefined };
export interface Context<T> extends Component<{ value: T; children?: Node | undefined }> {
  readonly displayName?: string;
}
export declare function createContext<T>(value: T): Context<T>;
export declare function useContext<T>(context: Context<T>): T;
export declare function memo<P extends object>(
  component: Component<P>,
  equal?: (previous: Readonly<P>, next: Readonly<P>) => boolean,
): Component<P>;
export declare function lazy<T extends Component<any>>(load: () => Promise<{ default: T }>): T;

// ---- Variants of class names ----

export type ClassValue = string | number | null | boolean | undefined | ReadonlyArray<ClassValue> | { [name: string]: unknown };
export function cn(...values: ReadonlyArray<ClassValue>): string {
  const out: Array<string> = [];
  for (const value of values) {
    if (!value || value === true) continue;
    if (typeof value === "string" || typeof value === "number") out.push(String(value));
    else if (Array.isArray(value)) out.push(cn(...value));
    else for (const [name, on] of Object.entries(value)) if (on) out.push(name);
  }
  return out.join(" ");
}
type StringToBoolean<T> = T extends "true" | "false" ? boolean : T;
type VariantShape = Record<string, Record<string, ClassValue>>;
type VariantChoice<V extends VariantShape> = { [K in keyof V]?: StringToBoolean<keyof V[K]> | null | undefined };
export type VariantProps<F extends (...args: any) => any> = Omit<
  Exclude<Parameters<F>[0], undefined>,
  "className"
>;
export function variants<const V extends VariantShape>(
  base: ClassValue,
  config: {
    readonly variants: V;
    readonly defaults?: VariantChoice<V>;
    readonly compound?: ReadonlyArray<VariantChoice<V> & { readonly className: ClassValue }>;
  },
): (props?: VariantChoice<V> & { className?: string | undefined }) => string {
  return (props) => {
    const classes: Array<ClassValue> = [base];
    for (const name in config.variants) {
      const choice = props?.[name] ?? config.defaults?.[name];
      if (choice !== null && choice !== undefined) classes.push(config.variants[name]?.[String(choice)]);
    }
    for (const { className, ...when } of config.compound ?? []) {
      if (Object.entries(when).every(([name, value]) => (props as Record<string, unknown> | undefined)?.[name] === value)) classes.push(className);
    }
    return cn(...classes, props?.className);
  };
}
