import { request } from "./bridge.ts";

/**
 * Provider-scoped native streaming fetch over `abook-pi://app/net`.
 *
 * - Never sends requests while transport is disarmed (e.g. during read-only view or recovery barrier).
 * - Strips any auth/cookie headers from JS so real Keychain credentials stay strictly in native `NetProxy`.
 * - Attaches generation + turn capability token so native rejects stale or unauthorized requests.
 * - Streams SSE chunks incrementally through ReadableStream and propagates AbortSignal to native cancellation.
 */

export const NET_ENDPOINT = "abook-pi://app/net";

export type TurnTransportCapability = {
	generation: number;
	turnId: string;
	providerId: string;
	capabilityToken: string;
};

const STRIPPED_JS_HEADERS = new Set(["authorization", "x-api-key", "cookie"]);

export function createNativeFetch(getCapability: () => TurnTransportCapability | null): typeof fetch {
	const webkitFetch = globalThis.fetch.bind(globalThis);
	let counter = 0;

	return (async (input: RequestInfo | URL, init?: RequestInit): Promise<Response> => {
		const capability = getCapability();
		if (!capability) {
			throw new TypeError("Network transport is disarmed");
		}
		const req = new Request(input, init);
		const url = new URL(req.url);
		if (url.protocol !== "http:" && url.protocol !== "https:") {
			throw new TypeError(`Unsupported protocol for provider fetch: ${url.protocol}`);
		}

		const headers: [string, string][] = [];
		req.headers.forEach((value, name) => {
			if (!STRIPPED_JS_HEADERS.has(name.toLowerCase())) {
				headers.push([name, value]);
			}
		});
		const hasBody = req.method !== "GET" && req.method !== "HEAD";
		const id = `${Date.now().toString(36)}-${(++counter).toString(36)}`;

		let response: Response;
		try {
			response = await webkitFetch(NET_ENDPOINT, {
				method: req.method,
				headers: {
					"x-abook-target": req.url,
					"x-abook-headers": encodeHeaders(headers),
					"x-abook-request": id,
					"x-abook-capability": encodeJson(capability),
				},
				body: hasBody ? await req.arrayBuffer() : undefined,
				signal: req.signal,
				cache: "no-store",
			});
		} catch (error) {
			throw await explainFailure(error, id, url.host);
		}

		if (!response.body || [101, 204, 205, 304].includes(response.status)) {
			return response;
		}

		const reader = response.body.getReader();
		const stream = new ReadableStream<Uint8Array>({
			async pull(controller) {
				try {
					const { done, value } = await reader.read();
					if (done) {
						controller.close();
					} else {
						controller.enqueue(value);
					}
				} catch (error) {
					controller.error(await explainFailure(error, id, url.host));
				}
			},
			cancel(reason) {
				return reader.cancel(reason);
			},
		});

		const wrapped = new Response(stream, {
			status: response.status,
			statusText: response.statusText,
			headers: response.headers,
		});
		Object.defineProperty(wrapped, "url", { value: req.url });
		return wrapped;
	}) as typeof fetch;
}

async function explainFailure(error: unknown, id: string, host: string): Promise<unknown> {
	if (error instanceof DOMException && error.name === "AbortError") {
		return error;
	}
	const reason = await request<string | null>("net", "failure", { id }).catch(() => null);
	if (reason) {
		return new TypeError(`${reason} (${host})`);
	}
	if (error instanceof TypeError) {
		return new TypeError(`network error: request interrupted (${host})`);
	}
	return error;
}

function encodeHeaders(headers: [string, string][]): string {
	return encodeJson(headers);
}

function encodeJson(value: unknown): string {
	const bytes = new TextEncoder().encode(JSON.stringify(value));
	let binary = "";
	for (let i = 0; i < bytes.length; i++) binary += String.fromCharCode(bytes[i]);
	return btoa(binary);
}
