import { BACKGROUND_CONTEXT, type Context } from "@earendil-works/chord/context";
import { apply, type Op } from "@earendil-works/chord/delta";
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
import { createCodemodeExtension } from "@earendil-works/pi-durable/codemode";
import { SqliteStorage, type SqliteDatabase } from "@earendil-works/pi-durable/storage/sqlite";
import type { MutableModels } from "@earendil-works/pi-ai/models";
import { emit } from "./bridge.ts";
import {
	BoundedInlineCodemodeSandbox,
	type CodemodeHostOptions,
	loadBundledQuickJSWasm,
} from "./codemode.ts";
import { createNativeFetch } from "./net.ts";
import { createEngineModels, type CustomProvider, syncProviders } from "./providers.ts";
import { type ActiveTurnContext, createStudyExtension } from "./tools.ts";

/**
 * Durable study session lifecycle, zero-write read-only inspection, durable purge,
 * and non-replay recovery barrier.
 */

export type ThinkingLevel = "off" | "minimal" | "low" | "medium" | "high" | "xhigh";

const VALID_THINKING_LEVELS: ReadonlySet<string> = new Set<ThinkingLevel>([
	"off",
	"minimal",
	"low",
	"medium",
	"high",
	"xhigh",
]);

function normalizeThinkingLevel(raw?: string): ThinkingLevel {
	return raw && VALID_THINKING_LEVELS.has(raw) ? (raw as ThinkingLevel) : "off";
}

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

export type PendingPurgeRecord = {
	sessionId: number;
	bookKey: string;
};

export const StudySessionsDoc = defineDoc<{ sessions: StudySessionMeta[]; pendingPurges?: PendingPurgeRecord[] }>({
	kind: "abook.study_sessions",
	version: 1,
	scope: "conversation",
	history: "latest",
	fork: "initial",
	initial: () => ({ sessions: [], pendingPurges: [] }),
	checkpointWhen: () => false,
});

export type RecoverySummary = {
	interruptedSessionIds: number[];
	abortedTasks: number;
	abortedSubmissions: number;
};

export type EngineRuntimeOptions = {
	generation: number;
	openDatabase: (generation: number, mode: "readOnly" | "readWrite") => Promise<SqliteDatabase | null>;
	providers?: CustomProvider[];
	recoveryDrainTimeoutMs?: number;
	customFetch?: typeof fetch;
	codemode?: CodemodeHostOptions;
	/** Optional test hook invoked right after persisting interrupted markers and before draining abort finalizers. */
	onAfterInterruptedMarkerPersisted?: () => Promise<void>;
	/** Optional test hook invoked after watch acquisition and immediately before submit admission. */
	onBeforeSubmitAdmission?: (turnId: string) => Promise<void>;
	/** Optional test hook invoked during durable deletion after reserving the scheduler. */
	onBeforeDeleteCommit?: (target: string) => Promise<void>;
	/** Optional test hook invoked during session creation after obtaining the harness root. */
	onBeforeCreateCommit?: (bookKey: string) => Promise<void>;
	/** Optional test hook invoked during writable recovery right before harness.inspect(). */
	onBeforeRecoveryInspect?: () => Promise<void>;
};

const BG_CONTEXT: Context = BACKGROUND_CONTEXT;

export class StudyEngineRuntime {
	private readonly generation: number;
	private readonly openDatabase: (generation: number, mode: "readOnly" | "readWrite") => Promise<SqliteDatabase | null>;
	private readonly recoveryDrainTimeoutMs: number;
	private readonly onAfterInterruptedMarkerPersisted?: () => Promise<void>;
	private readonly onBeforeSubmitAdmission?: (turnId: string) => Promise<void>;
	private readonly onBeforeDeleteCommit?: (target: string) => Promise<void>;
	private readonly onBeforeCreateCommit?: (bookKey: string) => Promise<void>;
	private readonly onBeforeRecoveryInspect?: () => Promise<void>;
	private readonly nativeFetch: typeof fetch;
	private readonly models: MutableModels;
	private readonly registeredProviderIds = new Set<string>();
	private readonly codemodeOptions?: CodemodeHostOptions;

	private db: SqliteDatabase | null = null;
	private harness: Harness | null = null;
	private codemodeSandbox: BoundedInlineCodemodeSandbox | null = null;
	private isReadOnly = true;
	private recoveryVerified = false;
	private writableRecoveryPromise: Promise<RecoverySummary> | null = null;
	private reservedTurnId: string | null = null;
	private activeHarnessOps = 0;
	private activeReadCount = 0;
	private readDrainResolvers: Array<() => void> = [];
	private isDeleting = false;
	private cancelledTurnIds = new Set<string>();
	private activeTurn: ActiveTurnContext | null = null;
	private interruptedSessionIds = new Set<number>();

	constructor(options: EngineRuntimeOptions) {
		this.generation = options.generation;
		this.openDatabase = options.openDatabase;
		this.recoveryDrainTimeoutMs = options.recoveryDrainTimeoutMs ?? 10_000;
		this.onAfterInterruptedMarkerPersisted = options.onAfterInterruptedMarkerPersisted;
		this.onBeforeSubmitAdmission = options.onBeforeSubmitAdmission;
		this.onBeforeDeleteCommit = options.onBeforeDeleteCommit;
		this.onBeforeCreateCommit = options.onBeforeCreateCommit;
		this.onBeforeRecoveryInspect = options.onBeforeRecoveryInspect;
		this.nativeFetch = options.customFetch ?? createNativeFetch(() => this.activeTurn?.capability ?? null);
		this.models = createEngineModels(this.nativeFetch);
		this.codemodeOptions = options.codemode;
		if (options.providers?.length) {
			syncProviders(this.models, this.registeredProviderIds, options.providers, this.nativeFetch);
		}
	}

	setProviders(providers: CustomProvider[]): void {
		syncProviders(this.models, this.registeredProviderIds, providers, this.nativeFetch);
	}

	/**
	 * Opens the durable store strictly read-only without running migrations or creating files.
	 * Projects any unfinished tasks or unsettled submissions as interrupted with zero DB writes.
	 */
	async openReadOnly(): Promise<{ sessions: StudySessionMeta[]; interruptedSessionIds: number[] }> {
		await this.closeHarness();
		this.activeTurn = null;
		this.reservedTurnId = null;
		this.recoveryVerified = false;
		this.isReadOnly = true;
		this.interruptedSessionIds = new Set();

		const db = await this.openDatabase(this.generation, "readOnly");
		if (!db) {
			return { sessions: [], interruptedSessionIds: [] };
		}
		this.db = db;

		const hasSchema = await this.hasDurableTables(db);
		if (!hasSchema) {
			return { sessions: [], interruptedSessionIds: [] };
		}

		this.interruptedSessionIds = await this.queryUnfinishedConversationsReadOnly(db);
		const sessions = await this.readSessionsReadOnly(db);
		return {
			sessions: this.projectInterruptedState(sessions),
			interruptedSessionIds: [...this.interruptedSessionIds],
		};
	}

	/**
	 * Non-replay recovery barrier before any writable operation:
	 * 1) Reopens writable (scheduler initially paused) with transport & tools DISARMED.
	 * 2) Persists `interruptedTurn` markers onto `StudySessionsDoc` FIRST so a second crash mid-drain
	 *    cannot lose the interrupted indicator.
	 * 3) Withdraws every queued submission (`abortSubmission`) and marks every live task (`abortTask`) while paused.
	 * 4) Runs abort finalizers with transport & tools STILL DISARMED until `inspect()` is completely empty (fail-closed).
	 */
	async ensureWritableAndRecovered(): Promise<RecoverySummary> {
		if (this.harness && !this.isReadOnly && this.recoveryVerified) {
			return { interruptedSessionIds: [...this.interruptedSessionIds], abortedTasks: 0, abortedSubmissions: 0 };
		}
		if (this.writableRecoveryPromise) {
			return this.writableRecoveryPromise;
		}
		const recovery = this.performWritableRecovery();
		this.writableRecoveryPromise = recovery;
		try {
			return await recovery;
		} finally {
			if (this.writableRecoveryPromise === recovery) {
				this.writableRecoveryPromise = null;
			}
		}
	}

	private async performWritableRecovery(): Promise<RecoverySummary> {
		// Drain any already-admitted read-only/harness reads BEFORE closing the old DB/harness.
		// New reads see `writableRecoveryPromise !== null` and wait for recovery instead of starving it.
		if (this.activeReadCount > 0) {
			await new Promise<void>((resolve) => {
				this.readDrainResolvers.push(resolve);
			});
		}

		this.activeTurn = null;
		await this.closeHarness();

		const { db, harness, sandbox } = await this.openWritableHarnessInstance();
		this.db = db;
		this.harness = harness;
		this.codemodeSandbox = sandbox;
		this.isReadOnly = false;
		this.recoveryVerified = false;

		if (this.onBeforeRecoveryInspect) {
			await this.onBeforeRecoveryInspect();
		}
		const initialInspection = await harness.inspect(BG_CONTEXT);
		const staleConversationIds = collectUnfinishedConversationIds(initialInspection);
		for (const id of staleConversationIds) {
			this.interruptedSessionIds.add(id);
		}

		// Step 1: Persist interruptedTurn markers BEFORE draining so a crash mid-drain preserves the marker.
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
			if (this.onAfterInterruptedMarkerPersisted) {
				await this.onAfterInterruptedMarkerPersisted();
			}
		}

		let abortedSubmissions = 0;
		let abortedTasks = 0;

		if (initialInspection.submissions.length > 0 || initialInspection.tasks.length > 0) {
			// Step 2: While scheduler is STILL paused, withdraw queued submissions and mark live tasks aborted.
			for (const sub of initialInspection.submissions) {
				const outcome = await harness.abortSubmission(sub.id as SubmissionId, BG_CONTEXT, sub.conversationId);
				if (outcome === "aborted") abortedSubmissions += 1;
			}
			for (const task of initialInspection.tasks) {
				const outcome = await harness.abortTask(task.record.id as TaskId, BG_CONTEXT);
				if (outcome === "marked") abortedTasks += 1;
			}

			// Step 3: Drain ONLY abort finalizers with transport & tools STILL DISARMED.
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

		this.recoveryVerified = true;
		return {
			interruptedSessionIds: [...staleConversationIds],
			abortedTasks,
			abortedSubmissions,
		};
	}

	private async withReadBarrier<T>(fn: () => Promise<T>): Promise<T> {
		if (this.isDeleting) {
			throw new Error("Study history deletion is in progress");
		}
		while (this.writableRecoveryPromise) {
			await this.writableRecoveryPromise;
			if (this.isDeleting) {
				throw new Error("Study history deletion is in progress");
			}
		}
		this.activeHarnessOps += 1;
		this.activeReadCount += 1;
		try {
			return await fn();
		} finally {
			this.activeReadCount -= 1;
			this.activeHarnessOps -= 1;
			if (this.activeReadCount === 0 && this.readDrainResolvers.length > 0) {
				const resolvers = this.readDrainResolvers.splice(0);
				for (const resolve of resolvers) {
					resolve();
				}
			}
		}
	}

	private async listSessionsInternal(bookKey?: string): Promise<StudySessionMeta[]> {
		const sessions = await this.readSessionsFromCurrentStore();
		const projected = this.projectInterruptedState(sessions);
		return bookKey ? projected.filter((s) => s.bookKey === bookKey) : projected;
	}

	async listSessions(bookKey?: string): Promise<StudySessionMeta[]> {
		return this.withReadBarrier(() => this.listSessionsInternal(bookKey));
	}

	async getTranscript(sessionId: number): Promise<{
		session: StudySessionMeta | null;
		items: TranscriptItem[];
		interrupted: boolean;
	}> {
		return this.withReadBarrier(async () => {
			const sessions = await this.listSessionsInternal();
			const session = sessions.find((s) => s.id === sessionId) ?? null;
			if (!session) {
				return { session: null, items: [], interrupted: false };
			}

			if (this.isReadOnly) {
				if (!this.db) {
					return { session, items: [], interrupted: false };
				}
				const rows = await this.db.all<{ record: string }>(
					"SELECT record FROM entries WHERE conversation_id = ? ORDER BY id ASC",
					sessionId,
				);
				const entries = rows.map((row) => JSON.parse(row.record) as EntryRecord);
				const interrupted = this.interruptedSessionIds.has(sessionId) || Boolean(session.interruptedTurn);
				return { session, items: transcriptOf(entries), interrupted };
			}

			const harness = this.requireHarness();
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
			const interrupted = this.interruptedSessionIds.has(sessionId) || Boolean(session.interruptedTurn);
			return { session, items: transcriptOf(entries), interrupted };
		});
	}

	async createSession(params: {
		bookKey: string;
		importId: string;
		title: string;
		spoilerGuardEnabled: boolean;
		presetId: string;
		model: { provider: string; modelId: string };
	}): Promise<StudySessionMeta> {
		if (this.isDeleting) {
			throw new Error("Cannot create a study session while study history deletion is in progress");
		}
		this.activeHarnessOps += 1;
		try {
			await this.ensureWritableAndRecovered();
			const harness = this.requireHarness();
			const root = await harness.root(BG_CONTEXT);
			if (this.onBeforeCreateCommit) {
				await this.onBeforeCreateCommit(params.bookKey);
			}
			return await root.commit(async (tx) => {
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
		} finally {
			this.activeHarnessOps -= 1;
		}
	}

	async deleteSession(sessionId: number): Promise<void> {
		if (this.isDeleting) {
			throw new Error("Another study history deletion is already in progress");
		}
		if (this.reservedTurnId !== null || this.activeTurn !== null || this.activeHarnessOps > 0) {
			throw new Error("Cannot delete study session while another study operation is active");
		}
		this.isDeleting = true;
		try {
			await this.ensureWritableAndRecovered();
			if (this.onBeforeDeleteCommit) {
				await this.onBeforeDeleteCommit(`session:${sessionId}`);
			}
			const harness = this.requireHarness();
			const root = await harness.root(BG_CONTEXT);
			let shouldPurge = false;
			await root.commit(async (tx) => {
				const doc = await tx.doc(StudySessionsDoc, root.id);
				const existing = doc.sessions.find((s) => s.id === sessionId);
				const pending = doc.pendingPurges ?? [];
				const alreadyPending = pending.some((p) => p.sessionId === sessionId);
				if (existing) {
					doc.sessions = doc.sessions.filter((s) => s.id !== sessionId);
					if (!alreadyPending) {
						pending.push({ sessionId: existing.id, bookKey: existing.bookKey });
					}
					doc.pendingPurges = pending;
					shouldPurge = true;
				} else if (alreadyPending) {
					shouldPurge = true;
				}
			}, BG_CONTEXT);
			this.interruptedSessionIds.delete(sessionId);
			if (!shouldPurge) {
				return;
			}
			await this.purgeDurableConversations([sessionId]);
			await this.clearPendingPurges([sessionId]);
		} finally {
			this.isDeleting = false;
		}
	}

	async deleteSessionsForBook(bookKey: string): Promise<{ deletedCount: number; deletedSessionIds: number[] }> {
		if (this.isDeleting) {
			throw new Error("Another study history deletion is already in progress");
		}
		if (this.reservedTurnId !== null || this.activeTurn !== null || this.activeHarnessOps > 0) {
			throw new Error("Cannot delete book study history while another study operation is active");
		}
		this.isDeleting = true;
		try {
			await this.ensureWritableAndRecovered();
			if (this.onBeforeDeleteCommit) {
				await this.onBeforeDeleteCommit(bookKey);
			}
			const harness = this.requireHarness();
			const root = await harness.root(BG_CONTEXT);
			const targetIds = new Set<number>();
			await root.commit(async (tx) => {
				const doc = await tx.doc(StudySessionsDoc, root.id);
				const pending = doc.pendingPurges ?? [];
				for (const entry of pending) {
					if (entry.bookKey === bookKey) {
						targetIds.add(entry.sessionId);
					}
				}
				const matching = doc.sessions.filter((s) => s.bookKey === bookKey);
				for (const session of matching) {
					targetIds.add(session.id);
					if (!pending.some((p) => p.sessionId === session.id)) {
						pending.push({ sessionId: session.id, bookKey: session.bookKey });
					}
				}
				doc.sessions = doc.sessions.filter((s) => s.bookKey !== bookKey);
				doc.pendingPurges = pending;
			}, BG_CONTEXT);
			const deletedIds = [...targetIds];
			for (const id of deletedIds) {
				this.interruptedSessionIds.delete(id);
			}
			if (deletedIds.length > 0) {
				await this.purgeDurableConversations(deletedIds);
				await this.clearPendingPurges(deletedIds);
			}
			return { deletedCount: deletedIds.length, deletedSessionIds: deletedIds };
		} finally {
			this.isDeleting = false;
		}
	}

	private async clearPendingPurges(purgedIds: number[]): Promise<void> {
		const purgedSet = new Set(purgedIds);
		const harness = this.requireHarness();
		const root = await harness.root(BG_CONTEXT);
		await root.commit(async (tx) => {
			const doc = await tx.doc(StudySessionsDoc, root.id);
			doc.pendingPurges = (doc.pendingPurges ?? []).filter((p) => !purgedSet.has(p.sessionId));
		}, BG_CONTEXT);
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
		thinkingLevel?: ThinkingLevel;
	}): Promise<{ status: string; text: string; error: string | null; reason: string | null }> {
		// Synchronously reserve turn ownership BEFORE any await so concurrent Send, Delete, or early Stop cannot race.
		if (this.isDeleting) {
			throw new Error("Cannot send a turn while study history deletion is in progress");
		}
		if (this.reservedTurnId !== null || this.activeTurn !== null) {
			throw new Error("Another turn is already active");
		}
		this.reservedTurnId = params.turnId;

		let watchHandle: Awaited<ReturnType<Conversation["watch"]>> | null = null;
		let stopWatchLoop: (() => void) | null = null;

		try {
			await this.ensureWritableAndRecovered();
			if (this.cancelledTurnIds.has(params.turnId)) {
				return this.emitAbortedResult(params.sessionId, params.turnId);
			}

			const harness = this.requireHarness();
			const root = await harness.root(BG_CONTEXT);
			const sessions = await this.readSessionsFromCurrentStore();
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

			await conversation.configure(
				{ model: { ...params.model }, thinkingLevel: normalizeThinkingLevel(params.thinkingLevel) },
				BG_CONTEXT,
			);
			if (this.cancelledTurnIds.has(params.turnId)) {
				return this.emitAbortedResult(params.sessionId, params.turnId);
			}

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

			watchHandle = await conversation.watch(BG_CONTEXT);
			if (this.onBeforeSubmitAdmission) {
				await this.onBeforeSubmitAdmission(params.turnId);
			}
			// Final synchronous cancellation check right at admission BEFORE submitting to durable storage.
			if (this.cancelledTurnIds.has(params.turnId)) {
				return this.emitAbortedResult(params.sessionId, params.turnId);
			}

			let lastStreamedText = "";
			let lastStreamedThinking = "";
			stopWatchLoop = this.pumpWatchDeltas(watchHandle, params.sessionId, params.turnId, () => ({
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
			if (this.cancelledTurnIds.has(params.turnId)) {
				await conversation.abort(BG_CONTEXT).catch(() => {});
			}

			// Clear prior interrupted marker ONLY after the replacement turn is durably admitted.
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

			if (this.cancelledTurnIds.has(params.turnId)) {
				await conversation.abort(BG_CONTEXT);
			}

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
			if (this.activeTurn?.capability.turnId === params.turnId) {
				this.activeTurn = null;
			}
			if (this.reservedTurnId === params.turnId) {
				this.reservedTurnId = null;
			}
			this.cancelledTurnIds.delete(params.turnId);
			stopWatchLoop?.();
			if (watchHandle) {
				await watchHandle.stop().catch(() => {});
			}
		}
	}

	async stopTurn(sessionId: number, turnId?: string): Promise<void> {
		if (turnId) {
			const currentTurnId = this.activeTurn?.capability.turnId ?? this.reservedTurnId;
			// Fence stale/obsolete Stop RPCs so a delayed Stop for an older turn cannot abort a newer turn.
			if (currentTurnId !== null && currentTurnId !== turnId) {
				return;
			}
			this.cancelledTurnIds.add(turnId);
			if (this.activeTurn?.capability.turnId === turnId) {
				this.activeTurn = null;
			}
			// If no active or reserved turn matches this turnId, nothing left to abort.
			if (currentTurnId !== turnId) {
				return;
			}
		} else {
			if (this.reservedTurnId) {
				this.cancelledTurnIds.add(this.reservedTurnId);
			}
			this.activeTurn = null;
		}
		// Never invoke conversation.abort on a read-only or unverified recovery store (it could resume the scheduler).
		if (!this.harness || this.isReadOnly || !this.recoveryVerified) return;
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
		const currentSandbox = this.codemodeSandbox;
		const currentDb = this.db;
		this.harness = null;
		this.codemodeSandbox = null;
		this.db = null;
		if (currentHarness) {
			await currentHarness.close(BG_CONTEXT).catch(() => {});
		}
		if (currentSandbox) {
			await currentSandbox.close().catch(() => {});
		}
		if (currentDb) {
			await currentDb.close().catch(() => {});
		}
	}

	private emitAbortedResult(sessionId: number, turnId: string) {
		emit({
			type: "turn_aborted",
			generation: this.generation,
			sessionId,
			turnId,
			text: "",
			error: "aborted",
			reason: "pre_admission_aborted",
		});
		return { status: "unanswered", text: "", error: "aborted", reason: "pre_admission_aborted" };
	}

	/**
	 * Physically purges all durable rows (entries, documents, revisions, submissions, tasks, conversations)
	 * for the deleted conversation IDs in one SQLite transaction, verifies zero residual entries, and reopens cleanly.
	 */
	private async purgeDurableConversations(conversationIds: number[]): Promise<void> {
		if (conversationIds.length === 0) return;
		await this.closeHarness();

		const purgeDb = await this.openDatabase(this.generation, "readWrite");
		if (!purgeDb) {
			throw new Error("SQLite database unavailable for durable purge");
		}
		try {
			await purgeDb.transaction(async (tx) => {
				for (const convId of conversationIds) {
					// Capture exact document IDs BEFORE deleting documents/tasks so post-delete verification
					// checks directly against the captured IDs (cannot be fooled by already-deleted parent rows).
					const docRows = await tx.all<{ id: number }>(
						`SELECT id FROM documents WHERE (scope_kind = 'conversation' AND owner_id = ?)
						OR (scope_kind = 'task' AND owner_id IN (SELECT id FROM tasks WHERE conversation_id = ?))`,
						convId,
						convId,
					);
					const capturedDocIds = docRows.map((r) => Number(r.id));

					if (capturedDocIds.length > 0) {
						const placeholders = capturedDocIds.map(() => "?").join(", ");
						await tx.run(`DELETE FROM document_revisions WHERE document_id IN (${placeholders})`, ...capturedDocIds);
						await tx.run(`DELETE FROM documents WHERE id IN (${placeholders})`, ...capturedDocIds);
					}
					await tx.run("DELETE FROM entries WHERE conversation_id = ?", convId);
					await tx.run("DELETE FROM submissions WHERE conversation_id = ?", convId);
					await tx.run("DELETE FROM tasks WHERE conversation_id = ?", convId);
					await tx.run("DELETE FROM conversations WHERE id = ?", convId);

					const tables: Array<{ table: string; sql: string; args: number[] }> = [
						{ table: "entries", sql: "SELECT COUNT(*) AS cnt FROM entries WHERE conversation_id = ?", args: [convId] },
						{
							table: "submissions",
							sql: "SELECT COUNT(*) AS cnt FROM submissions WHERE conversation_id = ?",
							args: [convId],
						},
						{ table: "tasks", sql: "SELECT COUNT(*) AS cnt FROM tasks WHERE conversation_id = ?", args: [convId] },
						{ table: "conversations", sql: "SELECT COUNT(*) AS cnt FROM conversations WHERE id = ?", args: [convId] },
					];
					if (capturedDocIds.length > 0) {
						const placeholders = capturedDocIds.map(() => "?").join(", ");
						tables.push(
							{
								table: "documents",
								sql: `SELECT COUNT(*) AS cnt FROM documents WHERE id IN (${placeholders})`,
								args: capturedDocIds,
							},
							{
								table: "document_revisions",
								sql: `SELECT COUNT(*) AS cnt FROM document_revisions WHERE document_id IN (${placeholders})`,
								args: capturedDocIds,
							},
						);
					}
					for (const { table, sql, args } of tables) {
						const check = await tx.get<{ cnt: number }>(sql, ...args);
						if ((check?.cnt ?? 0) !== 0) {
							throw new Error(`Durable purge verification failed (${table}) for session ${convId}`);
						}
					}
				}
			});
		} finally {
			await purgeDb.close().catch(() => {});
		}

		const reopened = await this.openWritableHarnessInstance();
		this.db = reopened.db;
		this.harness = reopened.harness;
		this.codemodeSandbox = reopened.sandbox;
		this.isReadOnly = false;
		this.recoveryVerified = true;
	}

	private async openWritableHarnessInstance(): Promise<{
		db: SqliteDatabase;
		harness: Harness;
		sandbox: BoundedInlineCodemodeSandbox;
	}> {
		const db = await this.openDatabase(this.generation, "readWrite");
		if (!db) {
			throw new Error("Failed to open writable SQLite database");
		}
		const storage = await SqliteStorage.open(db);
		const registry = createRegistry();
		const studyExtension = createStudyExtension(() => this.activeTurn);
		const maxNestedCalls = this.codemodeOptions?.maxNestedCalls ?? 24;
		const sandbox = new BoundedInlineCodemodeSandbox({
			isArmed: () => this.activeTurn !== null,
			loadWasm: this.codemodeOptions?.loadWasm ?? (() => loadBundledQuickJSWasm(this.codemodeOptions?.wasmUrl)),
			interruptBudget: this.codemodeOptions?.interruptBudget,
			memoryLimitBytes: this.codemodeOptions?.memoryLimitBytes,
			maxWallClockMs: this.codemodeOptions?.maxWallClockMs,
			maxNestedCalls,
			onRunStart: () => {
				if (this.activeTurn) {
					this.activeTurn.admittedNestedCalls = Math.max(
						this.activeTurn.admittedNestedCalls ?? 0,
						this.activeTurn.bookToolCalls ?? 0,
					);
				}
			},
			tryAdmitNestedCall: () => {
				const turn = this.activeTurn;
				if (!turn) return false;
				const used = turn.admittedNestedCalls ?? 0;
				if (used >= maxNestedCalls) return false;
				turn.admittedNestedCalls = used + 1;
				return true;
			},
		});
		const codemodeExtension = createCodemodeExtension({
			sandbox,
			models: false,
		});
		registry.install(studyExtension);
		registry.install(codemodeExtension);

		const harness = await Harness.open(
			storage,
			{
				models: this.models,
				registry,
				identity: { attribution: null },
				readOnly: false,
				settings: {
					extensions: [studyExtension, codemodeExtension],
					retry: { maxRetries: 0 },
					progress: { partialIntervalMs: 35, outputIntervalMs: 50, persistWithinMs: 1_000 },
					compaction: {
						...DEFAULT_COMPACTION_POLICY,
						backgroundTokens: 0,
					},
				},
			},
			BG_CONTEXT,
		);
		return { db, harness, sandbox };
	}

	private async hasDurableTables(db: SqliteDatabase): Promise<boolean> {
		const row = await db.get<{ name: string }>(
			"SELECT name FROM sqlite_master WHERE type = 'table' AND name = 'documents'",
		);
		return row !== undefined;
	}

	private async queryUnfinishedConversationsReadOnly(db: SqliteDatabase): Promise<Set<number>> {
		const ids = new Set<number>();
		const subs = await db.all<{ conversation_id: number }>(
			"SELECT DISTINCT conversation_id FROM submissions WHERE status IN ('queued', 'placed')",
		);
		for (const row of subs) ids.add(Number(row.conversation_id));
		const tasks = await db.all<{ conversation_id: number }>(
			"SELECT DISTINCT conversation_id FROM tasks WHERE status != 'terminal'",
		);
		for (const row of tasks) ids.add(Number(row.conversation_id));
		return ids;
	}

	private async readSessionsReadOnly(db: SqliteDatabase): Promise<StudySessionMeta[]> {
		const docRow = await db.get<{ id: number }>(
			`SELECT id FROM documents
			 WHERE kind IN ('"abook.study_sessions"', 'abook.study_sessions')
			   AND scope_kind = 'conversation' AND retired_at IS NULL
			 ORDER BY created_at DESC LIMIT 1`,
		);
		if (!docRow) return [];
		const base = await db.get<{ seq: number; version: number; content: string }>(
			`SELECT seq, version, content FROM document_revisions
			 WHERE document_id = ? AND kind = 'base' ORDER BY seq DESC LIMIT 1`,
			docRow.id,
		);
		if (!base) return [];
		let value = JSON.parse(base.content) as { sessions?: StudySessionMeta[] };
		const deltas = await db.all<{ content: string }>(
			`SELECT content FROM document_revisions
			 WHERE document_id = ? AND seq > ? ORDER BY seq ASC`,
			docRow.id,
			base.seq,
		);
		for (const delta of deltas) {
			value = apply(value, JSON.parse(delta.content) as readonly Op[]);
		}
		return (value.sessions ?? []).map((s) => ({ ...s, model: { ...s.model } }));
	}

	private async readSessionsFromCurrentStore(): Promise<StudySessionMeta[]> {
		if (this.isReadOnly) {
			if (!this.db) return [];
			const hasTables = await this.hasDurableTables(this.db);
			return hasTables ? this.readSessionsReadOnly(this.db) : [];
		}
		const harness = this.requireHarness();
		const root = await harness.root(BG_CONTEXT);
		const snap = await harness.snapshot(StudySessionsDoc, root.id, BG_CONTEXT);
		return snap ? snap.sessions.map((s) => ({ ...s, model: { ...s.model } })) : [];
	}

	private projectInterruptedState(sessions: StudySessionMeta[]): StudySessionMeta[] {
		return sessions.map((session) => {
			if (!session.interruptedTurn && this.interruptedSessionIds.has(session.id)) {
				return {
					...session,
					interruptedTurn: {
						requestId: "interrupted",
						timestamp: session.lastActiveAt ?? session.createdAt,
						reason: "interrupted",
					},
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
				emit({ type: "text_delta", generation: this.generation, sessionId, turnId, delta });
			}
			if (thinking.length > acc.thinking.length && thinking.startsWith(acc.thinking)) {
				const delta = thinking.slice(acc.thinking.length);
				acc.thinking = thinking;
				emit({ type: "thinking_delta", generation: this.generation, sessionId, turnId, delta });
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
	for (const sub of inspection.submissions) ids.add(sub.conversationId);
	for (const task of inspection.tasks) ids.add(task.record.conversationId);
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
