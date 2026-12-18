import { emit, forwardConsole, installCommandBridge, onCommand } from "./bridge.ts";
import type { CustomProvider } from "./providers.ts";
import { type AttachmentMutationAction, StudyEngineRuntime, type ThinkingLevel } from "./sessions.ts";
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

onCommand("session.list", (params?: { bookKey?: string }) => requireRuntime().listSessions(params?.bookKey));

onCommand("session.transcript", (params: { sessionId: number; limit?: number; beforeEntryId?: number }) =>
	requireRuntime().getTranscript(params.sessionId, {
		limit: params.limit,
		beforeEntryId: params.beforeEntryId,
	}),
);

onCommand(
	"session.create",
	(params: {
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

onCommand(
	"session.updateAttachment",
	(params: {
		sessionId: number;
		expectedAlias: string | null;
		expectedNextAliasIndex: number;
		attachment: { bookKey: string; importId: string; title: string; spoilerGuardEnabled: boolean } | null;
	}) => requireRuntime().updateAttachment(params),
);

onCommand("session.delete", (params: { sessionId: number; deferClearPending?: boolean }) =>
	requireRuntime().deleteSession(params.sessionId, { deferClearPending: params.deferClearPending }),
);

onCommand("session.confirmPurged", (params: { sessionIds: number[] }) =>
	requireRuntime().confirmPurged(params.sessionIds),
);

onCommand("session.flushPendingPurges", (params?: { deferClearPending?: boolean }) =>
	requireRuntime().flushPendingPurges({ deferClearPending: params?.deferClearPending }),
);

onCommand("session.deleteForBook", (params: { bookKey: string }) =>
	requireRuntime().deleteSessionsForBook(params.bookKey),
);

onCommand(
	"session.send",
	(params: {
		sessionId: number;
		turnId: string;
		requestId: string;
		capabilityToken: string;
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
