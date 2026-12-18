import {
	type CodemodeRun,
	type CodemodeRunOptions,
	type CodemodeWasmModule,
	InlineCodemodeSandbox,
} from "@earendil-works/pi-codemode/portable";

/**
 * Mobile host defaults for ABook's embedded QuickJS codemode sandbox.
 *
 * - `interruptBudget`: bounds uninterrupted synchronous JS loops (~0.7s on Apple Silicon)
 *   so native Stop and event-loop yields stay responsive.
 * - `memoryLimitBytes`: caps QuickJS heap allocations inside hidden WKWebView.
 * - `maxWallClockMs`: enforces a host wall-clock deadline on Durable `.start()` runs
 *   (because CodemodeSandboxBase constructor `timeoutMs` applies only to `.execute()`).
 */
export const DEFAULT_MOBILE_INTERRUPT_BUDGET = 20_000;
export const DEFAULT_MOBILE_MEMORY_LIMIT_BYTES = 32 * 1024 * 1024;
export const DEFAULT_MOBILE_MAX_WALL_CLOCK_MS = 15_000;

export const BUNDLED_QUICKJS_WASM_URL = "abook-pi://app/quickjs.wasm";

export type CodemodeHostOptions = {
	wasmUrl?: string;
	loadWasm?: () => Promise<CodemodeWasmModule>;
	interruptBudget?: number;
	memoryLimitBytes?: number;
	maxWallClockMs?: number;
};

let cachedWasmPromise: Promise<CodemodeWasmModule> | null = null;
let cachedWasmUrl: string | null = null;

/**
 * Fetches and compiles the bundled `quickjs.wasm` asset once per WebView generation
 * using native browser `fetch` (never the provider `NetProxy`).
 */
export function loadBundledQuickJSWasm(url: string = BUNDLED_QUICKJS_WASM_URL): Promise<CodemodeWasmModule> {
	if (cachedWasmPromise && cachedWasmUrl === url) {
		return cachedWasmPromise;
	}
	cachedWasmUrl = url;
	const pending = (async () => {
		const response = await fetch(url);
		if (!response.ok) {
			throw new Error(`Failed to fetch ${url} (HTTP ${response.status})`);
		}
		const bytes = await response.arrayBuffer();
		return WebAssembly.compile(bytes);
	})().catch((error) => {
		if (cachedWasmPromise === pending) {
			cachedWasmPromise = null;
			cachedWasmUrl = null;
		}
		throw error;
	});
	cachedWasmPromise = pending;
	return pending;
}

export class BoundedInlineCodemodeSandbox extends InlineCodemodeSandbox {
	private readonly isArmed: () => boolean;
	private readonly maxWallClockMs: number;

	constructor(options: {
		isArmed: () => boolean;
		loadWasm: () => Promise<CodemodeWasmModule>;
		interruptBudget?: number;
		memoryLimitBytes?: number;
		maxWallClockMs?: number;
	}) {
		let compiled: Promise<CodemodeWasmModule> | null = null;
		const lazyWasm = {
			// biome-ignore lint/suspicious/noThenProperty: intentional lazy PromiseLike so Wasm never loads until an armed run starts.
			then<T1 = CodemodeWasmModule, T2 = never>(
				onFulfilled?: ((value: CodemodeWasmModule) => T1 | PromiseLike<T1>) | null,
				onRejected?: ((reason: unknown) => T2 | PromiseLike<T2>) | null,
			): Promise<T1 | T2> {
				if (!compiled) {
					compiled = options.loadWasm().catch((error) => {
						compiled = null;
						throw error;
					});
				}
				return compiled.then(onFulfilled, onRejected);
			},
		} as Promise<CodemodeWasmModule>;

		super({
			wasm: lazyWasm,
			interruptBudget: options.interruptBudget ?? DEFAULT_MOBILE_INTERRUPT_BUDGET,
			memoryLimitBytes: options.memoryLimitBytes ?? DEFAULT_MOBILE_MEMORY_LIMIT_BYTES,
		});
		this.isArmed = options.isArmed;
		this.maxWallClockMs = options.maxWallClockMs ?? DEFAULT_MOBILE_MAX_WALL_CLOCK_MS;
	}

	override start(code: string, options: CodemodeRunOptions): CodemodeRun {
		if (!this.isArmed()) {
			return {
				finished: true,
				result: Promise.resolve({
					ok: false,
					error: {
						kind: "aborted",
						message: "Codemode sandbox is disarmed outside an active turn",
					},
					output: [],
					calls: [],
				}),
				deliver() {
					throw new Error("Codemode run already finished (disarmed)");
				},
			};
		}

		const requestedTimeout = options.timeoutMs;
		const effectiveTimeoutMs =
			requestedTimeout !== undefined && Number.isFinite(requestedTimeout)
				? Math.min(Math.max(1, requestedTimeout), this.maxWallClockMs)
				: this.maxWallClockMs;

		return super.start(code, {
			...options,
			timeoutMs: effectiveTimeoutMs,
		});
	}
}
