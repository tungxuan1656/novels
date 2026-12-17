import { BACKGROUND_CONTEXT, type Context } from "@earendil-works/chord/context";
import {
	AgentDoc,
	type Conversation,
	type ConversationId,
	createRegistry,
	DEFAULT_COMPACTION_POLICY,
	defineDoc,
	type EntryRecord,
	Harness,
	type HarnessInspection,
	type LiveState,
	type SubmissionId,
	type TaskId,
} from "@earendil-works/pi-durable";
import { SqliteStorage, type SqliteDatabase } from "@earendil-works/pi-durable/storage/sqlite";
import type { MutableModels } from "@earendil-works/pi-ai/models";
import { emit } from "./bridge.ts";
import { createNativeFetch, type TurnTransportCapability } from "./net.ts";
import { createEngineModels, type CustomProvider, syncProviders } from "./providers.ts";
import { type ActiveTurnContext, createStudyExtension } from "./tools.ts";

/**
 * Durable study session lifecycle and non-replay recovery barrier.
 *
 * Non-replay safety invariant (proven against @earendil-works/pi-durable@1.5.2):
 * 1. Opening for display uses `readOnly: true` with transport & tools DISARMED.
 * 2. Before accepting the first writable operation (Send/Retry/Create/Delete),
 *    `ensureWritableAndRecovered()` reopens writable (scheduler paused), inspects the entire
 *    Harness, aborts every stale queued submission (`abortSubmission`) and every stale live
 *    task (`abortTask`) while paused, then drains abort finalizers with transport & tools STILL
 *    DISARMED until `inspect()` confirms zero live tasks and zero unsettled submissions
 *    (bounded, fail-closed).
 * 3. Only after that barrier passes may a turn arm transport/tools with a fresh unique
 *    `requestId` and generation-bound `TurnTransportCapability`.
 */

export type StudySessionMeta = {
	id: number;
	bookKey: string;
	importId: string;
	title: string;
	createdAt: number;
	lastActiveAt?: number;
	spoilerGuardEnabled: boolean;
	presetId: string;
	model: { provider: string; modelId: string };
	interruptedTurn?: { requestId: string; timestamp: number; reason: string } | null;
};

export type TranscriptItem =
	| { kind: "user"; entryId: number; text: string }
	| {
			kind: "assistant";
			entryId: number;
			text: string;
			thinking: string;
			toolCalls: { id: string; name: string; arguments: string }[];
			error?: string;
	  }
	| { kind: "tool"; entryId: number; toolCallId: string; toolName: string; output: string; isError: boolean }
	| { kind: "compaction"; entryId: number; summary: string; reason: string };

export const StudySessionsDoc = defineDoc<{ sessions: StudySessionMeta[] }>({
	kind: "abook.study_sessions",
	version: 1,
	scope: "conversation",
	history: "latest",
	fork: "initial",
	initial: () => ({ sessions: [] }),
	checkpointWhen: () => false,
});

export type RecoverySummary = {
	interruptedSessionIds: number[];
	abortedTasks: number;
	abortedSubmissions: number;
};

export type EngineRuntimeOptions = {
	generation: number;
	openDatabase: (generation: number) => Promise<SqliteDatabase>;
	providers?: CustomProvider[];
	recoveryDrainTimeoutMs?: number;
	customFetch?: typeof fetch;
};

const BG_CONTEXT: Context = BACKGROUND_CONTEXT;

export class StudyEngineRuntime {
	private readonly generation: number;
	private readonly openDatabase: (generation: number) => Promise<SqliteDatabase>;
	private readonly recoveryDrainTimeoutMs: number;
	private readonly nativeFetch: typeof fetch;
	private readonly models: MutableModels;
	private readonly registeredProviderIds = new Set<string>();

	private db: SqliteDatabase | null = null;
	private harness: Harness | null = null;
	private isReadOnly = true;
	private recoveryVerified = false;
	private activeTurn: ActiveTurnContext | null = null;
	private interruptedSessionIds = new Set<number>();

	constructor(options: EngineRuntimeOptions) {
		this.generation = options.generation;
		this.openDatabase = options.openDatabase;
		this.recoveryDrainTimeoutMs = options.recoveryDrainTimeoutMs ?? 10_000;
		this.nativeFetch = options.customFetch ?? createNativeFetch(() => this.activeTurn?.capability ?? null);
		this.models = createEngineModels(this.nativeFetch);
		if (options.providers?.length) {
			syncProviders(this.models, this.registeredProviderIds, options.providers, this.nativeFetch);
		}
	}

	setProviders(providers: CustomProvider[]): void {
		syncProviders(this.models, this.registeredProviderIds, providers, this.nativeFetch);
	}

	/**
	 * Opens the durable store read-only for UI/transcript inspection without starting the scheduler
	 * or arming network/tool access. Projects any unfinished tasks or unsettled submissions as interrupted.
	 */
	async openReadOnly(): Promise<{ sessions: StudySessionMeta[]; interruptedSessionIds: number[] }> {
		await this.closeHarness();
		this.activeTurn = null;
		this.recoveryVerified = false;
		const { db, harness } = await this.openHarnessInstance(true);
		this.db = db;
		this.harness = harness;
		this.isReadOnly = true;

		const inspection = await harness.inspect(BG_CONTEXT);
		this.interruptedSessionIds = collectUnfinishedConversationIds(inspection);

		const sessions = await this.readSessionsFromCurrentHarness();
		return {
			sessions: this.projectInterruptedState(sessions),
			interruptedSessionIds: [...this.interruptedSessionIds],
		};
	}

	/**
	 * Runs the strict non-replay recovery barrier before any writable operation:
	 * reopens writable (paused), aborts all stale submissions & tasks while paused,
	 * drains abort finalizers with transport & tools DISARMED, and verifies empty `inspect()`.
	 */
	async ensureWritableAndRecovered(): Promise<RecoverySummary> {
		if (this.harness && !this.isReadOnly && this.recoveryVerified) {
			return { interruptedSessionIds: [...this.interruptedSessionIds], abortedTasks: 0, abortedSubmissions: 0 };
		}

		// Keep transport and native tools strictly disarmed throughout recovery.
		this.activeTurn = null;
		await this.closeHarness();

		const { db, harness } = await this.openHarnessInstance(false);
		this.db = db;
		this.harness = harness;
		this.isReadOnly = false;
		this.recoveryVerified = false;

		const initialInspection = await harness.inspect(BG_CONTEXT);
		const staleConversationIds = collectUnfinishedConversationIds(initialInspection);
		for (const id of staleConversationIds) {
			this.interruptedSessionIds.add(id);
		}

		let abortedSubmissions = 0;
		let abortedTasks = 0;

		if (initialInspection.submissions.length > 0 || initialInspection.tasks.length > 0) {
			// Step 1: While scheduler is STILL paused, withdraw queued submissions and mark live tasks aborted.
			for (const sub of initialInspection.submissions) {
				const outcome = await harness.abortSubmission(sub.id as SubmissionId, BG_CONTEXT, sub.conversationId);
				if (outcome === "aborted") abortedSubmissions += 1;
			}
			for (const task of initialInspection.tasks) {
				const outcome = await harness.abortTask(task.record.id as TaskId, BG_CONTEXT);
				if (outcome === "marked") abortedTasks += 1;
			}

			// Step 2: Run ONLY abort finalizers with transport & tools STILL DISARMED.
			harness.resume();
			const deadline = Date.now() + this.recoveryDrainTimeoutMs;
			let remaining = await harness.inspect(BG_CONTEXT);
			while (remaining.tasks.length > 0 || remaining.submissions.length > 0) {
				if (Date.now() >= deadline) {
					await this.closeHarness();
					throw new Error(
						`Recovery barrier fail-closed: ${remaining.tasks.length} task(s) and ${remaining.submissions.length} submission(s) remained unsettled`,
					);
				}
				// Re-mark any newly materialized child tasks/submissions that appeared during finalization.
				for (const sub of remaining.submissions) {
					await harness.abortSubmission(sub.id as SubmissionId, BG_CONTEXT, sub.conversationId).catch(() => {});
				}
				for (const task of remaining.tasks) {
					await harness.abortTask(task.record.id as TaskId, BG_CONTEXT).catch(() => {});
				}
				await delay(25);
				remaining = await harness.inspect(BG_CONTEXT);
			}
		}

		// Step 3: Persist interruptedTurn markers onto StudySessionsDoc for any interrupted conversations.
		if (staleConversationIds.size > 0) {
			const root = await harness.root(BG_CONTEXT);
			await root.commit(async (tx) => {
				const doc = await tx.doc(StudySessionsDoc, root.id);
				const now = Date.now();
				for (const session of doc.sessions) {
					if (staleConversationIds.has(session.id)) {
						session.interruptedTurn = {
							requestId: `interrupted-${now}`,
							timestamp: now,
							reason: "interrupted",
						};
					}
				}
			}, BG_CONTEXT);
		}

		this.recoveryVerified = true;
		return {
			interruptedSessionIds: [...staleConversationIds],
			abortedTasks,
			abortedSubmissions,
		};
	}

	async listSessions(bookKey?: string): Promise<StudySessionMeta[]> {
		const sessions = await this.readSessionsFromCurrentHarness();
		const projected = this.projectInterruptedState(sessions);
		return bookKey ? projected.filter((s) => s.bookKey === bookKey) : projected;
	}

	async getTranscript(sessionId: number): Promise<{
		session: StudySessionMeta | null;
		items: TranscriptItem[];
		interrupted: boolean;
	}> {
		const harness = this.requireHarness();
		const sessions = await this.listSessions();
		const session = sessions.find((s) => s.id === sessionId) ?? null;
		const conversation = await harness.conversation(sessionId as ConversationId, BG_CONTEXT);
		if (!conversation) {
			return { session, items: [], interrupted: this.interruptedSessionIds.has(sessionId) };
		}
		const entries: EntryRecord[] = [];
		let cursor: Parameters<Conversation["entries"]>[2] = undefined;
		for (;;) {
			const page = await conversation.entries({}, 200, cursor, BG_CONTEXT);
			entries.push(...page.items);
			if (!page.next) break;
			cursor = page.next;
		}
		const interrupted = this.interruptedSessionIds.has(sessionId) || Boolean(session?.interruptedTurn);
		return {
			session,
			items: transcriptOf(entries),
			interrupted,
		};
	}

	async createSession(params: {
		bookKey: string;
		importId: string;
		title: string;
		spoilerGuardEnabled: boolean;
		presetId: string;
		model: { provider: string; modelId: string };
	}): Promise<StudySessionMeta> {
		await this.ensureWritableAndRecovered();
		const harness = this.requireHarness();
		const root = await harness.root(BG_CONTEXT);
		return root.commit(async (tx) => {
			const doc = await tx.doc(StudySessionsDoc, root.id);
			const conversation = await tx.createConversation({ ownership: { kind: "ownerless" } });
			(await tx.doc(AgentDoc, conversation.id)).model = { ...params.model };
			const created: StudySessionMeta = {
				id: conversation.id,
				bookKey: params.bookKey,
				importId: params.importId,
				title: params.title,
				createdAt: Date.now(),
				spoilerGuardEnabled: params.spoilerGuardEnabled,
				presetId: params.presetId,
				model: { ...params.model },
				interruptedTurn: null,
			};
			doc.sessions.push(created);
			return created;
		}, BG_CONTEXT);
	}

	async deleteSession(sessionId: number): Promise<void> {
		await this.ensureWritableAndRecovered();
		const harness = this.requireHarness();
		const root = await harness.root(BG_CONTEXT);
		await root.commit(async (tx) => {
			const doc = await tx.doc(StudySessionsDoc, root.id);
			doc.sessions = doc.sessions.filter((s) => s.id !== sessionId);
		}, BG_CONTEXT);
		this.interruptedSessionIds.delete(sessionId);
	}

	async deleteSessionsForBook(bookKey: string): Promise<{ deletedCount: number }> {
		await this.ensureWritableAndRecovered();
		const harness = this.requireHarness();
		const root = await harness.root(BG_CONTEXT);
		let deletedIds: number[] = [];
		await root.commit(async (tx) => {
			const doc = await tx.doc(StudySessionsDoc, root.id);
			deletedIds = doc.sessions.filter((s) => s.bookKey === bookKey).map((s) => s.id);
			doc.sessions = doc.sessions.filter((s) => s.bookKey !== bookKey);
		}, BG_CONTEXT);
		for (const id of deletedIds) {
			this.interruptedSessionIds.delete(id);
		}
		return { deletedCount: deletedIds.length };
	}

	async sendTurn(params: {
		sessionId: number;
		turnId: string;
		requestId: string;
		capabilityToken: string;
		text?: string;
		continueInterrupted?: boolean;
		bookKey: string;
		importId: string;
		spoilerGuardEnabled: boolean;
		maxAllowedUnit: number;
		presetId: string;
		presetPrompt: string;
		model: { provider: string; modelId: string };
	}): Promise<{ status: string; text: string; error: string | null; reason: string | null }> {
		if (this.activeTurn) {
			throw new Error("Another turn is already active");
		}
		await this.ensureWritableAndRecovered();
		const harness = this.requireHarness();

		const root = await harness.root(BG_CONTEXT);
		const sessions = await this.readSessionsFromCurrentHarness();
		const session = sessions.find((s) => s.id === params.sessionId);
		if (!session) {
			throw new Error(`Study session not found: ${params.sessionId}`);
		}
		if (session.bookKey !== params.bookKey || session.importId !== params.importId) {
			throw new Error("Session is read-only because the book revision changed");
		}

		const conversation = await harness.conversation(params.sessionId as ConversationId, BG_CONTEXT);
		if (!conversation) {
			throw new Error(`Conversation missing for session: ${params.sessionId}`);
		}

		// Update session metadata & clear interrupted marker before submitting fresh turn.
		await root.commit(async (tx) => {
			const doc = await tx.doc(StudySessionsDoc, root.id);
			const target = doc.sessions.find((s) => s.id === params.sessionId);
			if (target) {
				target.lastActiveAt = Date.now();
				target.spoilerGuardEnabled = params.spoilerGuardEnabled;
				target.presetId = params.presetId;
				target.model = { ...params.model };
				target.interruptedTurn = null;
			}
		}, BG_CONTEXT);
		this.interruptedSessionIds.delete(params.sessionId);

		await conversation.configure({ model: { ...params.model } }, BG_CONTEXT);

		// Arm transport & native tools strictly for this turn's capability.
		this.activeTurn = {
			capability: {
				generation: this.generation,
				turnId: params.turnId,
				providerId: params.model.provider,
				capabilityToken: params.capabilityToken,
			},
			sessionId: params.sessionId,
			bookKey: params.bookKey,
			importId: params.importId,
			spoilerGuardEnabled: params.spoilerGuardEnabled,
			maxAllowedUnit: params.maxAllowedUnit,
			presetPrompt: params.presetPrompt,
		};

		const watchHandle = await conversation.watch(BG_CONTEXT);
		let lastStreamedText = "";
		let lastStreamedThinking = "";
		const stopWatchLoop = this.pumpWatchDeltas(watchHandle, params.sessionId, params.turnId, () => ({
			get text() {
				return lastStreamedText;
			},
			set text(v: string) {
				lastStreamedText = v;
			},
			get thinking() {
				return lastStreamedThinking;
			},
			set thinking(v: string) {
				lastStreamedThinking = v;
			},
		}));

		try {
			const submission = params.continueInterrupted
				? await conversation.submit({ type: "continue", requestId: params.requestId }, BG_CONTEXT)
				: await conversation.submit(
						{
							type: "input",
							content: params.text ?? "",
							requestId: params.requestId,
							whenBusy: "reject",
						},
						BG_CONTEXT,
					);

			const settled = await submission.wait(BG_CONTEXT);
			let replyText = "";
			let replyError: string | null = null;
			if (settled.status === "done" && settled.answer !== undefined) {
				const page = await conversation.entries(
					{ minEntryId: settled.answer, maxEntryId: settled.answer },
					1,
					undefined,
					BG_CONTEXT,
				);
				const answer = transcriptOf(page.items).find((item) => item.kind === "assistant");
				if (answer?.kind === "assistant") {
					replyText = answer.text;
					replyError = answer.error ?? null;
				}
			} else if (settled.status === "unanswered") {
				replyError = settled.detail !== undefined ? String(settled.detail) : (settled.reason ?? "unanswered");
			}

			emit({
				type: settled.status === "done" ? "turn_done" : settled.reason === "aborted" ? "turn_aborted" : "turn_error",
				generation: this.generation,
				sessionId: params.sessionId,
				turnId: params.turnId,
				text: replyText,
				error: replyError,
				reason: settled.reason ?? null,
			});

			return {
				status: settled.status,
				text: replyText,
				error: replyError,
				reason: settled.reason ?? null,
			};
		} finally {
			this.activeTurn = null;
			stopWatchLoop();
			await watchHandle.stop().catch(() => {});
		}
	}

	async stopTurn(sessionId: number): Promise<void> {
		this.activeTurn = null;
		if (!this.harness || this.isReadOnly) return;
		const conversation = await this.harness.conversation(sessionId as ConversationId, BG_CONTEXT);
		if (conversation) {
			await conversation.abort(BG_CONTEXT);
		}
	}

	async inspectHarness(): Promise<HarnessInspection> {
		const harness = this.requireHarness();
		return harness.inspect(BG_CONTEXT);
	}

	async closeHarness(): Promise<void> {
		this.activeTurn = null;
		const currentHarness = this.harness;
		const currentDb = this.db;
		this.harness = null;
		this.db = null;
		if (currentHarness) {
			await currentHarness.close(BG_CONTEXT).catch(() => {});
		}
		if (currentDb) {
			await currentDb.close().catch(() => {});
		}
	}

	private async openHarnessInstance(readOnly: boolean): Promise<{ db: SqliteDatabase; harness: Harness }> {
		const db = await this.openDatabase(this.generation);
		const storage = await SqliteStorage.open(db);
		const registry = createRegistry();
		const studyExtension = createStudyExtension(() => this.activeTurn);
		registry.install(studyExtension);

		const harness = await Harness.open(
			storage,
			{
				models: this.models,
				registry,
				identity: { attribution: null },
				readOnly,
				settings: {
					extensions: [studyExtension],
					retry: { maxRetries: 0 },
					progress: { partialIntervalMs: 35, outputIntervalMs: 50, persistWithinMs: 1_000 },
					compaction: DEFAULT_COMPACTION_POLICY,
				},
			},
			BG_CONTEXT,
		);
		return { db, harness };
	}

	private async readSessionsFromCurrentHarness(): Promise<StudySessionMeta[]> {
		const harness = this.requireHarness();
		if (this.isReadOnly) {
			// Read-only Harness cannot create root if DB is brand new; snapshot(rootId=1) returns undefined cleanly.
			const snap = await harness.snapshot(StudySessionsDoc, 1 as ConversationId, BG_CONTEXT).catch(() => undefined);
			return snap ? snap.sessions.map((s) => ({ ...s, model: { ...s.model } })) : [];
		}
		const root = await harness.root(BG_CONTEXT);
		const snap = await harness.snapshot(StudySessionsDoc, root.id, BG_CONTEXT);
		return snap ? snap.sessions.map((s) => ({ ...s, model: { ...s.model } })) : [];
	}

	private projectInterruptedState(sessions: StudySessionMeta[]): StudySessionMeta[] {
		return sessions.map((session) => {
			if (!session.interruptedTurn && this.interruptedSessionIds.has(session.id)) {
				return {
					...session,
					interruptedTurn: { requestId: "interrupted", timestamp: session.lastActiveAt ?? session.createdAt, reason: "interrupted" },
				};
			}
			return session;
		});
	}

	private pumpWatchDeltas(
		watch: Awaited<ReturnType<Conversation["watch"]>>,
		sessionId: number,
		turnId: string,
		state: () => { text: string; thinking: string },
	): () => void {
		let stopped = false;
		const acc = state();
		watch.start(async (call) => {
			if (stopped || call.kind !== "value") return;
			const live = call.value.docs["pi.live"] as LiveState | undefined;
			const partial = live?.generation?.message;
			if (!partial) return;
			const text = extractText(partial.content);
			const thinking = extractThinking(partial.content);
			if (text.length > acc.text.length && text.startsWith(acc.text)) {
				const delta = text.slice(acc.text.length);
				acc.text = text;
				emit({
					type: "text_delta",
					generation: this.generation,
					sessionId,
					turnId,
					delta,
				});
			}
			if (thinking.length > acc.thinking.length && thinking.startsWith(acc.thinking)) {
				const delta = thinking.slice(acc.thinking.length);
				acc.thinking = thinking;
				emit({
					type: "thinking_delta",
					generation: this.generation,
					sessionId,
					turnId,
					delta,
				});
			}
		});
		return () => {
			stopped = true;
		};
	}

	private requireHarness(): Harness {
		if (!this.harness) {
			throw new Error("Engine store is not open");
		}
		return this.harness;
	}
}

function collectUnfinishedConversationIds(inspection: HarnessInspection): Set<number> {
	const ids = new Set<number>();
	for (const sub of inspection.submissions) {
		ids.add(sub.conversationId);
	}
	for (const task of inspection.tasks) {
		ids.add(task.record.conversationId);
	}
	return ids;
}

type ContentBlock = { type: string; text?: string; thinking?: string; id?: string; name?: string; arguments?: unknown };

function extractText(content: unknown): string {
	if (typeof content === "string") return content;
	if (!Array.isArray(content)) return "";
	return (content as ContentBlock[])
		.filter((b) => b.type === "text")
		.map((b) => b.text ?? "")
		.join("");
}

function extractThinking(content: unknown): string {
	if (!Array.isArray(content)) return "";
	return (content as ContentBlock[])
		.filter((b) => b.type === "thinking")
		.map((b) => b.thinking ?? "")
		.join("");
}

export function transcriptOf(entries: readonly EntryRecord[]): TranscriptItem[] {
	const items: TranscriptItem[] = [];
	for (const entry of entries as unknown as {
		id: number;
		kind: string;
		model?: Record<string, unknown>[];
		data?: Record<string, unknown>;
	}[]) {
		const message = entry.model?.[0];
		const data = entry.data ?? {};
		if (!message) continue;
		switch (entry.kind) {
			case "pi.user":
				items.push({ kind: "user", entryId: entry.id, text: extractText(message.content) });
				break;
			case "pi.compaction":
				items.push({
					kind: "compaction",
					entryId: entry.id,
					summary: extractText(message.content).replace(/^<summary>\n?|\n?<\/summary>$/g, "").trim(),
					reason: String(data.reason ?? ""),
				});
				break;
			case "pi.assistant": {
				const blocks = (message.content as ContentBlock[] | undefined) ?? [];
				items.push({
					kind: "assistant",
					entryId: entry.id,
					text: extractText(blocks),
					thinking: extractThinking(blocks),
					toolCalls: blocks
						.filter((b) => b.type === "toolCall")
						.map((b) => ({
							id: b.id ?? "",
							name: b.name ?? "",
							arguments: typeof b.arguments === "string" ? b.arguments : JSON.stringify(b.arguments ?? {}),
						})),
					error:
						message.stopReason === "error" || message.stopReason === "aborted"
							? String(message.errorMessage ?? message.stopReason)
							: undefined,
				});
				break;
			}
			case "pi.tool-result":
				items.push({
					kind: "tool",
					entryId: entry.id,
					toolCallId: String(message.toolCallId ?? ""),
					toolName: String(message.toolName ?? ""),
					output: extractText(message.content),
					isError: Boolean(message.isError),
				});
				break;
		}
	}
	return items;
}

function delay(ms: number): Promise<void> {
	return new Promise((resolve) => setTimeout(resolve, ms));
}
