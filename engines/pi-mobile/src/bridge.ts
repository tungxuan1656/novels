/**
 * Minimal bridge between the static pi-mobile JS bundle (inside hidden WKWebView)
 * and native Swift (`PiEngine` via WKScriptMessageHandlerWithReply "pi").
 */

type NativeMessage = { service: string; method: string; params?: unknown };
type WebKitHandler = { postMessage(message: NativeMessage): Promise<unknown> };

declare global {
	interface Window {
		webkit?: { messageHandlers?: { pi?: WebKitHandler } };
		__pi?: { command(method: string, params: unknown): Promise<unknown> };
	}
}

function handler(): WebKitHandler {
	const pi = window.webkit?.messageHandlers?.pi;
	if (!pi) throw new Error("Native bridge unavailable: missing 'pi' script message handler");
	return pi;
}

export async function request<T = unknown>(service: string, method: string, params?: unknown): Promise<T> {
	return (await handler().postMessage({ service, method, params: toTransferable(params) })) as T;
}

export function emit(event: { type: string; [key: string]: unknown }): void {
	try {
		handler()
			.postMessage({ service: "events", method: "emit", params: toTransferable(event) })
			.catch(() => {});
	} catch {
		// Ignore emit when running outside WebKit (e.g. Node unit tests).
	}
}

type CommandHandler = (params: any) => Promise<unknown> | unknown;
const commands = new Map<string, CommandHandler>();

export function onCommand(method: string, run: CommandHandler): void {
	commands.set(method, run);
}

export function installCommandBridge(): void {
	if (typeof window === "undefined") return;
	window.__pi = {
		async command(method: string, params: unknown) {
			const run = commands.get(method);
			if (!run) throw new Error(`Unknown engine command: ${method}`);
			return toTransferable(await run(params));
		},
	};
}

export function forwardConsole(): void {
	if (typeof window === "undefined") return;
	for (const level of ["warn", "error"] as const) {
		const original = console[level].bind(console);
		console[level] = (...args: unknown[]) => {
			original(...args);
			try {
				handler()
					.postMessage({ service: "log", method: level, params: args.map(formatLogArg).join(" ") })
					.catch(() => {});
			} catch {
				// Ignore outside WebKit.
			}
		};
	}
	window.addEventListener("error", (event) => console.error("Uncaught", event.error ?? event.message));
	window.addEventListener("unhandledrejection", (event) => console.error("Unhandled rejection", event.reason));
}

function formatLogArg(arg: unknown): string {
	if (typeof arg === "string") return arg;
	if (arg instanceof Error) return arg.message;
	try {
		return JSON.stringify(arg);
	} catch {
		return String(arg);
	}
}

function toTransferable(value: unknown): unknown {
	return value === undefined ? undefined : JSON.parse(JSON.stringify(value));
}
