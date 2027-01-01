// Tests in the manner of Jest.
type Procedure = (...args: Array<any>) => any;
export interface Mock<T extends Procedure = Procedure> {
  (...args: Parameters<T>): ReturnType<T>;
  readonly mock: { readonly calls: Array<Parameters<T>>; readonly results: Array<{ readonly type: "return" | "throw"; readonly value: ReturnType<T> }> };
  mockReturnValue(value: ReturnType<T>): this;
  mockResolvedValue(value: Awaited<ReturnType<T>>): this;
  mockImplementation(implementation: NoInfer<T>): this;
  mockClear(): this;
}
export declare function mock<T extends Procedure = Procedure>(implementation?: T): Mock<T>;
type DeepPartial<T> = T extends Procedure ? T : T extends object ? { [K in keyof T]?: DeepPartial<T[K]> } : T;
interface Matchers<R, T> {
  toBe<E>(expected: E): R;
  toEqual<E>(expected: E): R;
  toStrictEqual<E>(expected: E): R;
  toMatchObject(expected: DeepPartial<T> | ReadonlyArray<DeepPartial<T>>): R;
  toBeNull(): R;
  toBeDefined(): R;
  toBeUndefined(): R;
  toBeGreaterThan(expected: number | bigint): R;
  toHaveLength(expected: number): R;
  toContain<E>(item: E): R;
  toContainEqual<E>(item: E): R;
  toHaveProperty<E>(path: string | ReadonlyArray<string | number>, value?: E): R;
  toHaveBeenCalledTimes(times: number): R;
  toHaveBeenCalledWith<E extends Array<unknown>>(...args: E): R;
  toThrow(expected?: string | RegExp | (new (...args: Array<any>) => Error)): R;
}
export interface Assertion<T = unknown> extends Matchers<void, T> {
  readonly not: Assertion<T>;
  readonly resolves: Matchers<Promise<void>, Awaited<T>>;
  readonly rejects: Matchers<Promise<void>, unknown>;
}
export declare const expect: {
  <T>(actual: T, message?: string): Assertion<T>;
  any(type: unknown): any;
  objectContaining<T = unknown>(expected: DeepPartial<T>): any;
  arrayContaining<T = unknown>(expected: ReadonlyArray<T>): any;
};
interface TestContext {
  readonly signal: AbortSignal;
  onFinished(run: () => void | Promise<void>): void;
}
type TestBody = (context: TestContext) => void | Promise<void>;
export declare const it: {
  (name: string, body: TestBody, timeout?: number): void;
  each<const T extends ReadonlyArray<unknown>>(
    cases: ReadonlyArray<T>,
  ): (name: string, body: (...args: { -readonly [K in keyof T]: T[K] }) => void | Promise<void>) => void;
  each<const T>(cases: ReadonlyArray<T>): (name: string, body: (value: T) => void | Promise<void>) => void;
  skip: (name: string, body: TestBody) => void;
};
export declare const describe: { (name: string, body: () => void): void; skip: (name: string, body: () => void) => void };
export declare const beforeEach: (body: () => void | Promise<void>) => void;
export declare const afterEach: (body: () => void | Promise<void>) => void;
