import type { Api, AssistantMessageEventStream, Model, ProviderStreams } from "@earendil-works/pi-ai";
import { openAICompletionsApi } from "@earendil-works/pi-ai/api/openai-completions.lazy";
import { createAssistantMessageEventStream } from "@earendil-works/pi-ai/utils/event-stream";
import { createModels, createProvider, type MutableModels } from "@earendil-works/pi-ai/models";

/**
 * App-local OpenAI-compatible provider registry (`openai-completions`).
 * Real API keys stay in native Apple Keychain and are injected inside native `NetProxy`.
 */

export type ProviderProtocol = "openai-completions";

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

function failTruncatedTurn(source: AssistantMessageEventStream): AssistantMessageEventStream {
	const stream = createAssistantMessageEventStream();
	void (async () => {
		for await (const event of source) {
			if (event.type === "done" && event.reason === "length") {
				stream.push({ type: "error", reason: "error", error: {
					...event.message, stopReason: "error", errorMessage: "The model reached its output limit before finishing the learning turn",
				} });
			} else {
				stream.push(event);
			}
		}
		stream.end();
	})();
	return stream;
}

function wrapStreamsWithFetch(base: ProviderStreams, providerFetch: typeof fetch, isLearningTurn: () => boolean): ProviderStreams {
	return {
		stream(model, context, options) {
			return base.stream(model, context, { ...options, fetch: providerFetch, maxRetries: 0 });
		},
		streamSimple(model, context, options) {
			const effectiveModel: Model<Api> = options?.reasoning
				? { ...model, reasoning: true, thinkingLevelMap: { xhigh: "xhigh" } }
				: { ...model, reasoning: false };
			const stream = base.streamSimple(effectiveModel, context, { ...options, fetch: providerFetch, maxRetries: 0 });
			return isLearningTurn() ? failTruncatedTurn(stream) : stream;
		},
	};
}

export function syncProviders(
	models: MutableModels,
	registeredIds: Set<string>,
	providers: readonly CustomProvider[],
	nativeFetch: typeof fetch,
	isLearningTurn: () => boolean = () => false,
): void {
	const nextIds = new Set(providers.map((p) => p.id));
	for (const id of [...registeredIds]) {
		if (!nextIds.has(id)) {
			models.deleteProvider(id);
			registeredIds.delete(id);
		}
	}

	for (const provider of providers) {
		const trimmed = provider.baseUrl.trim();
		const exactUrl = provider.useExactRequestURL ? new URL(trimmed).toString() : trimmed;
		const normalizedBaseUrl = provider.useExactRequestURL ? exactUrl : trimmed.replace(/\/+$/, "");
		const providerFetch = provider.useExactRequestURL ? createExactUrlFetch(exactUrl, nativeFetch) : nativeFetch;
		const apiStreams = wrapStreamsWithFetch(openAICompletionsApi(), providerFetch, isLearningTurn);
		const modelList: Model<Api>[] = provider.models.map((item) => ({
			id: item.id,
			name: item.name ?? item.id,
			api: "openai-completions",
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
