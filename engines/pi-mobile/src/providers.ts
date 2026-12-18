import type { Api, Model, ProviderStreams } from "@earendil-works/pi-ai";
import { openAICompletionsApi } from "@earendil-works/pi-ai/api/openai-completions.lazy";
import { createModels, createProvider, type MutableModels } from "@earendil-works/pi-ai/models";

/**
 * App-local OpenAI-compatible provider configuration registered via `pi-ai`'s `createProvider(...)`.
 *
 * Security boundary:
 * - Browser-only AuthContext (`fileExists` always returns false, `env` always returns undefined)
 *   prevents any ambient Node fs/os/env lookup.
 * - JS only sees a non-empty placeholder credential (`"abook-placeholder"`); real API keys live
 *   in native Apple Keychain and are injected exclusively inside native `NetProxy`.
 * - Every stream call passes our explicit native `fetch` and `maxRetries: 0` so there are never
 *   hidden background retries outside explicit user Retry.
 */

export type ProviderProtocol = "openai-completions";

export type CustomProviderModel = {
	id: string;
	name?: string;
	contextWindow?: number;
	maxTokens?: number;
	reasoning?: boolean;
	supportedThinkingLevels?: string[];
};

export type CustomProvider = {
	id: string;
	name: string;
	baseUrl: string;
	protocol: ProviderProtocol;
	useExactRequestURL?: boolean;
	models: CustomProviderModel[];
};

const PLACEHOLDER_API_KEY = "abook-placeholder";

export function createEngineModels(_nativeFetch: typeof fetch): MutableModels {
	return createModels({
		authContext: {
			env: async () => undefined,
			fileExists: async () => false,
		},
		identity: { attribution: null },
	});
}

function createExactUrlFetch(exactUrl: string, nativeFetch: typeof fetch): typeof fetch {
	return ((input: RequestInfo | URL, init?: RequestInit) => {
		if (input instanceof Request) {
			return nativeFetch(new Request(exactUrl, input), init);
		}
		return nativeFetch(exactUrl, init);
	}) as typeof fetch;
}

function wrapStreamsWithFetch(base: ProviderStreams, providerFetch: typeof fetch): ProviderStreams {
	return {
		stream(model, context, options) {
			return base.stream(model, context, {
				...options,
				fetch: providerFetch,
				maxRetries: 0,
			});
		},
		streamSimple(model, context, options) {
			return base.streamSimple(model, context, {
				...options,
				fetch: providerFetch,
				maxRetries: 0,
			});
		},
	};
}

function buildThinkingLevelMap(
	supported?: readonly string[],
): Record<string, string | null> | undefined {
	const allowed = new Set(supported && supported.length > 0 ? supported : ["off", "low", "medium", "high"]);
	const map: Record<string, string | null> = {};
	if (!allowed.has("minimal")) {
		map.minimal = null;
	}
	if (!allowed.has("low")) {
		map.low = null;
	}
	if (!allowed.has("medium")) {
		map.medium = null;
	}
	if (!allowed.has("high")) {
		map.high = null;
	}
	if (allowed.has("xhigh")) {
		map.xhigh = "xhigh";
	}
	return Object.keys(map).length > 0 ? map : undefined;
}

export function syncProviders(
	models: MutableModels,
	registeredIds: Set<string>,
	providers: readonly CustomProvider[],
	nativeFetch: typeof fetch,
): void {
	const nextIds = new Set(providers.map((p) => p.id));
	for (const id of [...registeredIds]) {
		if (!nextIds.has(id)) {
			models.deleteProvider(id);
			registeredIds.delete(id);
		}
	}

	for (const provider of providers) {
		const trimmedUrl = provider.baseUrl.trim();
		const exactUrl = provider.useExactRequestURL ? new URL(trimmedUrl).toString() : trimmedUrl;
		const normalizedBaseUrl = provider.useExactRequestURL ? exactUrl : trimmedUrl.replace(/\/+$/, "");
		const providerFetch = provider.useExactRequestURL
			? createExactUrlFetch(exactUrl, nativeFetch)
			: nativeFetch;
		const apiStreams = wrapStreamsWithFetch(openAICompletionsApi(), providerFetch);
		const modelList: Model<Api>[] = provider.models.map((item) => {
			const supportsReasoning = item.reasoning ?? false;
			const thinkingLevelMap = supportsReasoning ? buildThinkingLevelMap(item.supportedThinkingLevels) : undefined;
			return {
				id: item.id,
				name: item.name ?? item.id,
				api: "openai-completions",
				provider: provider.id,
				baseUrl: normalizedBaseUrl,
				reasoning: supportsReasoning,
				...(thinkingLevelMap ? { thinkingLevelMap } : {}),
				input: ["text"],
				cost: { input: 0, output: 0, cacheRead: 0, cacheWrite: 0 },
				contextWindow: item.contextWindow ?? 128_000,
				maxTokens: item.maxTokens ?? 4_096,
			};
		});

		models.setProvider(
			createProvider({
				id: provider.id,
				name: provider.name,
				baseUrl: normalizedBaseUrl,
				auth: {
					apiKey: {
						name: `${provider.name} API key`,
						check: async () => ({ type: "api_key", source: "native-keychain" }),
						resolve: async () => ({
							auth: { apiKey: PLACEHOLDER_API_KEY, baseUrl: normalizedBaseUrl },
							source: "native-keychain",
						}),
					},
				},
				models: modelList,
				api: apiStreams,
			}),
		);
		registeredIds.add(provider.id);
	}
}
