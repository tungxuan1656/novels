import { emit, forwardConsole, installCommandBridge, onCommand } from "./bridge.ts";
import type { CustomProvider } from "./providers.ts";
import { StudyEngineRuntime, type ThinkingLevel } from "./sessions.ts";
import { NativeSqliteDatabase } from "./storage.ts";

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

onCommand("session.transcript", (params: { sessionId: number }) => requireRuntime().getTranscript(params.sessionId));

onCommand(
	"session.create",
	(params: {
		bookKey: string;
		importId: string;
		title: string;
		spoilerGuardEnabled: boolean;
		presetId: string;
		model: { provider: string; modelId: string };
	}) => requireRuntime().createSession(params),
);

onCommand("session.delete", (params: { sessionId: number }) => requireRuntime().deleteSession(params.sessionId));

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
		bookKey: string;
		importId: string;
		spoilerGuardEnabled: boolean;
		maxAllowedUnit: number;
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
