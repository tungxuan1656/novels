import assert from "node:assert/strict";
import { mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import test from "node:test";
import { build } from "esbuild";
import { openNodeSqliteDatabase } from "@earendil-works/pi-durable/storage/sqlite/node";

import { fileURLToPath } from "node:url";

// Bundle src/sessions.ts inside dist/ (gitignored) so Node resolves engines/pi-mobile/node_modules cleanly.
const workDir = mkdtempSync(join(tmpdir(), "abook-pi-recovery-"));
const sessionsModulePath = fileURLToPath(new URL("../dist/.test-sessions.mjs", import.meta.url));
await build({
	entryPoints: [fileURLToPath(new URL("../src/sessions.ts", import.meta.url))],
	outfile: sessionsModulePath,
	bundle: true,
	format: "esm",
	platform: "node",
	packages: "external",
	logLevel: "silent",
});
const { StudyEngineRuntime } = await import(sessionsModulePath);

function sseResponse(text) {
	const chunks = [
		`data: ${JSON.stringify({
			id: "chatcmpl-test",
			object: "chat.completion.chunk",
			created: 1700000000,
			model: "mock-model",
			choices: [{ index: 0, delta: { role: "assistant", content: text }, finish_reason: null }],
		})}\n\n`,
		`data: ${JSON.stringify({
			id: "chatcmpl-test",
			object: "chat.completion.chunk",
			created: 1700000000,
			model: "mock-model",
			choices: [{ index: 0, delta: {}, finish_reason: "stop" }],
		})}\n\n`,
		"data: [DONE]\n\n",
	];
	const encoder = new TextEncoder();
	const stream = new ReadableStream({
		start(controller) {
			for (const chunk of chunks) controller.enqueue(encoder.encode(chunk));
			controller.close();
		},
	});
	return new Response(stream, {
		status: 200,
		headers: { "content-type": "text/event-stream" },
	});
}

test("recovery barrier prevents orphaned placed and queued submissions from replaying on fresh Send", async () => {
	const dbPath = join(workDir, "pi_sessions.sqlite");
	const receivedPrompts = [];

	// Phase 1: Start a turn that hangs mid-request (simulating app kill / WebContent termination)
	// and also leave a second queued submission behind in SQLite.
	let releaseHangingRequest;
	const requestArrived = new Promise((resolve) => {
		releaseHangingRequest = resolve;
	});
	let abortPendingFetch;

	const providerConfig = [
		{
			id: "mock-local",
			name: "Mock Local",
			baseUrl: "http://127.0.0.1:9999/v1",
			protocol: "openai-completions",
			models: [{ id: "mock-model", name: "Mock Model" }],
		},
	];

	const runtime1 = new StudyEngineRuntime({
		generation: 1,
		openDatabase: async () => openNodeSqliteDatabase(dbPath),
		providers: providerConfig,
		customFetch: async (_input, init) => {
			const body = JSON.parse(String(init?.body ?? "{}"));
			const lastUser = [...(body.messages ?? [])].reverse().find((m) => m.role === "user");
			receivedPrompts.push({ phase: 1, content: lastUser?.content ?? "" });
			releaseHangingRequest();
			return new Promise((_resolve, reject) => {
				abortPendingFetch = () => reject(new DOMException("Simulated kill", "AbortError"));
				init?.signal?.addEventListener("abort", () => reject(new DOMException("Aborted", "AbortError")), { once: true });
			});
		},
	});

	await runtime1.openReadOnly();
	const session = await runtime1.createSession({
		bookKey: "epub:test-book",
		importId: "imp-v1",
		title: "Test Session",
		spoilerGuardEnabled: true,
		presetId: "qa_tutor",
		model: { provider: "mock-local", modelId: "mock-model" },
	});

	// Start turn 1 (will become placed + running task)
	const hangingTurn = runtime1
		.sendTurn({
			sessionId: session.id,
			turnId: "turn-old-1",
			requestId: "req-old-1",
			capabilityToken: "cap-1",
			text: "OLD_PLACED_PROMPT_NEVER_REPLAY",
			bookKey: "epub:test-book",
			importId: "imp-v1",
			spoilerGuardEnabled: true,
			maxAllowedUnit: 2,
			presetId: "qa_tutor",
			presetPrompt: "",
			model: { provider: "mock-local", modelId: "mock-model" },
		})
		.catch(() => {});

	await requestArrived;
	assert.equal(receivedPrompts.length, 1);

	// Directly admit a second queued submission on the same conversation while busy (simulating queued follow-up)
	const { Harness } = await import("@earendil-works/pi-durable");
	const conv1 = await runtime1["harness"].conversation(session.id, (await import("@earendil-works/chord/context")).BACKGROUND_CONTEXT);
	await conv1.submit(
		{ type: "input", content: "OLD_QUEUED_PROMPT_NEVER_REPLAY", requestId: "req-old-2", whenBusy: "followUp" },
		(await import("@earendil-works/chord/context")).BACKGROUND_CONTEXT,
	);
	assert.ok(Harness);

	// Simulate sudden process kill: close harness without finishing the turn.
	abortPendingFetch?.();
	await runtime1.closeHarness();
	await hangingTurn;

	// Phase 2: Fresh runtime reopens same SQLite DB after relaunch.
	const phase2Requests = [];
	const runtime2 = new StudyEngineRuntime({
		generation: 2,
		openDatabase: async () => openNodeSqliteDatabase(dbPath),
		providers: providerConfig,
		customFetch: async (_input, init) => {
			const body = JSON.parse(String(init?.body ?? "{}"));
			const userMessages = (body.messages ?? []).filter((m) => m.role === "user").map((m) => m.content);
			phase2Requests.push({ userMessages });
			return sseResponse("Fresh answer after clean recovery.");
		},
	});

	// 2a) Read-only reopen MUST NOT fire any provider request and MUST project interrupted status.
	const opened = await runtime2.openReadOnly();
	assert.equal(phase2Requests.length, 0, "Read-only reopen must not dispatch any provider request");
	assert.equal(opened.interruptedSessionIds.includes(session.id), true, "Must flag interrupted session on read-only open");
	assert.ok(opened.sessions.find((s) => s.id === session.id)?.interruptedTurn, "Session must project interruptedTurn");

	// 2b) Fresh Send runs recovery barrier first, drains stale placed + queued work with transport disarmed,
	// and sends ONLY the fresh prompt (never replaying OLD_QUEUED_PROMPT_NEVER_REPLAY as a separate request!).
	const reply = await runtime2.sendTurn({
		sessionId: session.id,
		turnId: "turn-fresh-2",
		requestId: "req-fresh-2",
		capabilityToken: "cap-2",
		text: "FRESH_USER_PROMPT",
		bookKey: "epub:test-book",
		importId: "imp-v1",
		spoilerGuardEnabled: true,
		maxAllowedUnit: 2,
		presetId: "qa_tutor",
		presetPrompt: "",
		model: { provider: "mock-local", modelId: "mock-model" },
	});

	assert.equal(reply.status, "done");
	assert.equal(reply.text, "Fresh answer after clean recovery.");
	assert.equal(phase2Requests.length, 1, "Exactly ONE fresh provider request may fire after recovery");
	const lastUserText = phase2Requests[0].userMessages[phase2Requests[0].userMessages.length - 1];
	assert.equal(lastUserText, "FRESH_USER_PROMPT");
	assert.equal(
		phase2Requests[0].userMessages.some((m) => String(m).includes("OLD_QUEUED_PROMPT_NEVER_REPLAY")),
		false,
		"Withdrawn queued prompt must never appear in fresh request",
	);

	await runtime2.closeHarness();
	rmSync(workDir, { recursive: true, force: true });
	rmSync(sessionsModulePath, { force: true });
});
