import type { Api, Model, ProviderStreams } from "@earendil-works/pi-ai";
import { anthropicMessagesApi } from "@earendil-works/pi-ai/api/anthropic-messages.lazy";
import { openAICompletionsApi } from "@earendil-works/pi-ai/api/openai-completions.lazy";
import { openAIResponsesApi } from "@earendil-works/pi-ai/api/openai-responses.lazy";
import { createModels, createProvider, type MutableModels } from "@earendil-works/pi-ai/models";

/**
 * App-local provider configuration registered via `pi-ai`'s `createProvider(...)`.
 *
 * Security boundary:
 * - Browser-only AuthContext (`fileExists` always returns false, `env` always returns undefined)
 *   prevents any ambient Node fs/os/env lookup.
 * - JS only sees a non-empty placeholder credential (`"abook-placeholder"`); real API keys live
 *   in native Apple Keychain and are injected exclusively inside native `NetProxy`.
 * - Every stream call passes our explicit native `fetch` and `maxRetries: 0` so there are never
 *   hidden background retries outside explicit user Retry.
 */

export type ProviderProtocol = "openai-completions" | "openai-responses" | "anthropic-messages";

export type CustomProviderModel = {
	id: string;
	name?: string;
	contextWindow?: number;
	maxTokens?: number;
	reasoning?: boolean;
};

export type CustomProvider = {
	id: string;
	name: string;
	baseUrl: string;
	protocol: ProviderProtocol;
	models: CustomProviderModel[];
};

const PLACEHOLDER_API_KEY = "abook-placeholder";

export function createEngineModels(nativeFetch: typeof fetch): MutableModels {
	return createModels({
		authContext: {
			env: async () => undefined,
			fileExists: async () => false,
		},
		identity: { attribution: null },
	});
}

function wrapStreamsWithFetch(base: ProviderStreams, nativeFetch: typeof fetch): ProviderStreams {
	return {
		stream(model, context, options) {
			return base.stream(model, context, {
				...options,
				fetch: nativeFetch,
				maxRetries: 0,
			});
		},
		streamSimple(model, context, options) {
			return base.streamSimple(model, context, {
				...options,
				fetch: nativeFetch,
				maxRetries: 0,
			});
		},
	};
}

function streamsForProtocol(protocol: ProviderProtocol, nativeFetch: typeof fetch): ProviderStreams {
	switch (protocol) {
		case "openai-completions":
			return wrapStreamsWithFetch(openAICompletionsApi(), nativeFetch);
		case "openai-responses":
			return wrapStreamsWithFetch(openAIResponsesApi(), nativeFetch);
		case "anthropic-messages":
			return wrapStreamsWithFetch(anthropicMessagesApi(), nativeFetch);
	}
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
		const normalizedBaseUrl = provider.baseUrl.replace(/\/+$/, "");
		const apiStreams = streamsForProtocol(provider.protocol, nativeFetch);
		const modelList: Model<Api>[] = provider.models.map((item) => ({
			id: item.id,
			name: item.name ?? item.id,
			api: provider.protocol,
			provider: provider.id,
			baseUrl: normalizedBaseUrl,
			reasoning: item.reasoning ?? false,
			input: ["text"],
			cost: { input: 0, output: 0, cacheRead: 0, cacheWrite: 0 },
			contextWindow: item.contextWindow ?? 128_000,
			maxTokens: item.maxTokens ?? 4_096,
		}));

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
