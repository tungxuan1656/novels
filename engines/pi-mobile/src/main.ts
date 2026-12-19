import { emit, forwardConsole, installCommandBridge, onCommand } from "./bridge.ts";
import type { LearnAnswer } from "./learning.ts";
import type { CustomProvider } from "./providers.ts";
import { type AttachmentMutationAction, type FollowUpReference, StudyEngineRuntime, type StudySessionKind, type ThinkingLevel } from "./sessions.ts";
import { NativeSqliteDatabase } from "./storage.ts";
import type { StudySourceReference, TurnBookScope } from "./tools.ts";

/**
 * Browser entrypoint for ABook's static `pi-mobile` bundle (`dist/engine.js`).
 */

forwardConsole();
installCommandBridge();

let runtime: StudyEngineRuntime | null = null;

function requireRuntime(): StudyEngineRuntime {
	if (!runtime) throw new Error("pi-mobile runtime has not been opened");
	return runtime;
}

onCommand("ping", () => "pong");

onCommand(
	"open",
	async (params: { generation: number; providers?: CustomProvider[]; recoveryDrainTimeoutMs?: number }) => {
		if (runtime) {
			await runtime.closeHarness();
		}
		runtime = new StudyEngineRuntime({
			generation: params.generation,
			openDatabase: (gen, mode) => NativeSqliteDatabase.open(gen, mode),
			providers: params.providers,
			recoveryDrainTimeoutMs: params.recoveryDrainTimeoutMs,
		});
		return runtime.openReadOnly();
	},
);

onCommand("providers.sync", (params: { providers: CustomProvider[] }) => {
	requireRuntime().setProviders(params.providers);
	return { ok: true };
});

onCommand("recovery.verify", () => requireRuntime().ensureWritableAndRecovered());

onCommand("session.list", (params?: { bookKey?: string; kind?: StudySessionKind }) =>
	requireRuntime().listSessions(params?.bookKey, params?.kind),
);

onCommand("session.transcript", (params: { sessionId: number; limit?: number; beforeEntryId?: number; learnRequestId?: string }) =>
	requireRuntime().getTranscript(params.sessionId, {
		limit: params.limit,
		beforeEntryId: params.beforeEntryId,
		learnRequestId: params.learnRequestId,
	}),
);

onCommand(
	"session.create",
	(params: {
		kind?: StudySessionKind;
		followUp?: FollowUpReference;
		bookKey?: string | null;
		importId?: string | null;
		bookTitle?: string;
		title: string;
		spoilerGuardEnabled?: boolean;
		presetId: string;
		model: { provider: string; modelId: string };
	}) => requireRuntime().createSession(params),
);

onCommand(
	"session.updateAttachments",
	(params: {
		sessionId: number;
		expectedAliases: string[];
		expectedNextAliasIndex: number;
		action: AttachmentMutationAction;
	}) => requireRuntime().updateAttachments(params),
);

onCommand("session.rename", async (params: { sessionId: number; title: string }) => {
	await requireRuntime().renameSession(params.sessionId, params.title);
	return { renamed: true };
});
onCommand("session.delete", (params: { sessionId: number; deferClearPending?: boolean }) =>
	requireRuntime().deleteSession(params.sessionId, { deferClearPending: params.deferClearPending }),
);

onCommand("session.confirmPurged", (params: { sessionIds: number[] }) =>
	requireRuntime().confirmPurged(params.sessionIds),
);

onCommand("session.flushPendingPurges", (params?: { deferClearPending?: boolean }) =>
	requireRuntime().flushPendingPurges({ deferClearPending: params?.deferClearPending }),
);

onCommand("session.deleteForBook", (params: { bookKey: string; deferClearPending?: boolean }) =>
	requireRuntime().deleteSessionsForBook(params.bookKey, { deferClearPending: params.deferClearPending }),
);

onCommand(
	"session.send",
	(params: {
		sessionId: number;
		turnId: string;
		requestId: string;
		capabilityToken: string;
		kind?: StudySessionKind;
		learnAnswer?: LearnAnswer;
		text?: string;
		continueInterrupted?: boolean;
		books?: TurnBookScope[];
		userSources?: StudySourceReference[];
		bookKey?: string | null;
		importId?: string | null;
		attachmentAlias?: string | null;
		bookFormat?: "epub" | "pdf" | null;
		committedUnitIndex?: number | null;
		spoilerGuardEnabled?: boolean;
		maxAllowedUnit?: number;
		presetId: string;
		presetPrompt: string;
		model: { provider: string; modelId: string };
		thinkingLevel?: ThinkingLevel;
	}) => requireRuntime().sendTurn(params),
);

onCommand("session.stop", (params: { sessionId: number; turnId?: string }) =>
	requireRuntime().stopTurn(params.sessionId, params.turnId),
);

onCommand("engine.inspect", () => requireRuntime().inspectHarness());

onCommand("engine.close", async () => {
	if (runtime) {
		await runtime.closeHarness();
		runtime = null;
	}
	return { ok: true };
});

emit({ type: "ready" });
