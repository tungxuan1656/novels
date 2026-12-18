import assert from "node:assert/strict";
import { copyFileSync, existsSync, mkdtempSync, rmSync, statSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { DatabaseSync } from "node:sqlite";
import test from "node:test";
import { fileURLToPath } from "node:url";
import { build } from "esbuild";
import { validateBundleOutput } from "../bundle-gate.mjs";
import { BACKGROUND_CONTEXT } from "@earendil-works/chord/context";
import { openNodeSqliteDatabase } from "@earendil-works/pi-durable/storage/sqlite/node";

// Bundle src/sessions.ts into dist/ (gitignored) so Node resolves node_modules cleanly.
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
	return new Response(stream, { status: 200, headers: { "content-type": "text/event-stream" } });
}

function openSqliteWithMode(dbPath, mode) {
	if (mode === "readOnly") {
		if (!existsSync(dbPath)) return null;
		// Wrap Node's DatabaseSync opened with readOnly: true so SQLite itself enforces zero writes.
		const raw = new DatabaseSync(dbPath, { readOnly: true });
		return {
			async exec() {
				throw new Error("Write exec forbidden on readOnly handle");
			},
			async run() {
				throw new Error("Write run forbidden on readOnly handle");
			},
			async runCounted() {
				throw new Error("Write runCounted forbidden on readOnly handle");
			},
			async get(sql, ...params) {
				return raw.prepare(sql).get(...params);
			},
			async all(sql, ...params) {
				return raw.prepare(sql).all(...params);
			},
			async transaction() {
				throw new Error("Transaction forbidden on readOnly handle");
			},
			async close() {
				raw.close();
			},
		};
	}
	return openNodeSqliteDatabase(dbPath);
}

function copySqliteSnapshot(sourcePath, destPath) {
	copyFileSync(sourcePath, destPath);
	for (const suffix of ["-wal", "-shm"]) {
		if (existsSync(`${sourcePath}${suffix}`)) {
			copyFileSync(`${sourcePath}${suffix}`, `${destPath}${suffix}`);
		}
	}
}

const providerConfig = [
	{
		id: "mock-local",
		name: "Mock Local",
		baseUrl: "http://127.0.0.1:9999/v1",
		protocol: "openai-completions",
		models: [{ id: "mock-model", name: "Mock Model" }],
	},
];

test("read-only open on fresh path creates no SQLite file", async () => {
	const missingPath = join(workDir, "fresh-no-create.sqlite");
	const runtime = new StudyEngineRuntime({
		generation: 1,
		openDatabase: async (_gen, mode) => openSqliteWithMode(missingPath, mode),
		providers: providerConfig,
	});
	const opened = await runtime.openReadOnly();
	assert.deepEqual(opened.sessions, []);
	assert.deepEqual(opened.interruptedSessionIds, []);
	assert.equal(existsSync(missingPath), false, "Fresh read-only open must NOT create a SQLite file");
	await runtime.closeHarness();
});

test("abrupt crash snapshot proves zero-write read-only reopen, non-replay on Fresh Send AND Explicit Retry, crash-window durability, and durable purge", async () => {
	const liveDbPath = join(workDir, "live_crash.sqlite");

	// Phase 1: Start a turn that hangs mid-request AND queue a second followUp submission.
	let signalRequestArrived;
	const requestArrived = new Promise((resolve) => {
		signalRequestArrived = resolve;
	});
	let abortPendingFetch;

	const runtime1 = new StudyEngineRuntime({
		generation: 1,
		openDatabase: async (_gen, mode) => openSqliteWithMode(liveDbPath, mode),
		providers: providerConfig,
		customFetch: async (_input, init) => {
			signalRequestArrived();
			return new Promise((_resolve, reject) => {
				abortPendingFetch = () => reject(new DOMException("Simulated crash", "AbortError"));
				init?.signal?.addEventListener("abort", () => reject(new DOMException("Aborted", "AbortError")), { once: true });
			});
		},
	});

	await runtime1.openReadOnly();
	const session = await runtime1.createSession({
		bookKey: "epub:test-book",
		importId: "imp-v1",
		title: "Crash Proof Session",
		spoilerGuardEnabled: true,
		presetId: "qa_tutor",
		model: { provider: "mock-local", modelId: "mock-model" },
	});

	const hangingTurn = runtime1
		.sendTurn({
			sessionId: session.id,
			turnId: "turn-old-1",
			requestId: "req-old-1",
			capabilityToken: "cap-1",
			text: "OLD_PLACED_PROMPT",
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

	// Admit a queued follow-up submission while turn 1 is still active (placed).
	const conv1 = await runtime1["harness"].conversation(session.id, BACKGROUND_CONTEXT);
	await conv1.submit(
		{ type: "input", content: "OLD_QUEUED_PROMPT_NEVER_REPLAY", requestId: "req-old-2", whenBusy: "followUp" },
		BACKGROUND_CONTEXT,
	);

	// Capture TRUE abrupt-crash snapshots BEFORE closing runtime1!
	const crashForSendPath = join(workDir, "crash_send.sqlite");
	const crashForRetryPath = join(workDir, "crash_retry.sqlite");
	const crashForDoubleCrashPath = join(workDir, "crash_double.sqlite");
	copySqliteSnapshot(liveDbPath, crashForSendPath);
	copySqliteSnapshot(liveDbPath, crashForRetryPath);
	copySqliteSnapshot(liveDbPath, crashForDoubleCrashPath);

	// Clean up runtime1 handles after snapshots are taken.
	abortPendingFetch?.();
	await runtime1.closeHarness();
	await hangingTurn;

	// Verify right before reopen that the abrupt-crash snapshot actually contains BOTH placed & queued submissions + live task!
	{
		const probeDb = new DatabaseSync(crashForSendPath, { readOnly: true });
		const statuses = probeDb.prepare("SELECT status FROM submissions ORDER BY id ASC").all().map((r) => r.status);
		const liveTasks = probeDb.prepare("SELECT status FROM tasks WHERE status != 'terminal'").all();
		probeDb.close();
		assert.ok(statuses.includes("placed"), `Expected placed submission in crash DB, got ${JSON.stringify(statuses)}`);
		assert.ok(statuses.includes("queued"), `Expected queued submission in crash DB, got ${JSON.stringify(statuses)}`);
		assert.ok(liveTasks.length >= 1, "Expected live non-terminal task in crash DB");
	}

	// Case A: Read-only reopen (zero writes, zero network) -> Fresh Send sends ONLY 1 request and drops OLD_QUEUED_PROMPT.
	{
		const beforeMtime = statSync(crashForSendPath).mtimeMs;
		const requestsA = [];
		const rtA = new StudyEngineRuntime({
			generation: 2,
			openDatabase: async (_gen, mode) => openSqliteWithMode(crashForSendPath, mode),
			providers: providerConfig,
			customFetch: async (_input, init) => {
				const body = JSON.parse(String(init?.body ?? "{}"));
				requestsA.push((body.messages ?? []).filter((m) => m.role === "user").map((m) => m.content));
				return sseResponse("Fresh Send Answer");
			},
		});

		const opened = await rtA.openReadOnly();
		assert.equal(requestsA.length, 0);
		assert.equal(statSync(crashForSendPath).mtimeMs, beforeMtime, "Read-only open must not modify DB mtime");
		assert.ok(opened.interruptedSessionIds.includes(session.id));
		assert.ok(opened.sessions.find((s) => s.id === session.id)?.interruptedTurn);

		const transcriptRO = await rtA.getTranscript(session.id);
		assert.equal(transcriptRO.interrupted, true);
		assert.ok(transcriptRO.items.some((i) => i.kind === "user" && i.text === "OLD_PLACED_PROMPT"));

		const res = await rtA.sendTurn({
			sessionId: session.id,
			turnId: "turn-fresh-a",
			requestId: "req-fresh-a",
			capabilityToken: "cap-a",
			text: "FRESH_PROMPT_A",
			bookKey: "epub:test-book",
			importId: "imp-v1",
			spoilerGuardEnabled: true,
			maxAllowedUnit: 2,
			presetId: "qa_tutor",
			presetPrompt: "",
			model: { provider: "mock-local", modelId: "mock-model" },
		});
		assert.equal(res.status, "done");
		assert.equal(res.text, "Fresh Send Answer");
		assert.equal(requestsA.length, 1, "Fresh Send must dispatch exactly 1 request");
		assert.equal(requestsA[0][requestsA[0].length - 1], "FRESH_PROMPT_A");
		assert.equal(
			requestsA[0].some((m) => String(m).includes("OLD_QUEUED_PROMPT_NEVER_REPLAY")),
			false,
			"Old queued submission must never be admitted or sent on Fresh Send",
		);

		// Also verify durable purge on deleteSession physically removes all private rows from SQLite!
		await rtA.deleteSession(session.id);
		const afterDeleteTranscript = await rtA.getTranscript(session.id);
		assert.equal(afterDeleteTranscript.session, null);
		assert.equal(afterDeleteTranscript.items.length, 0);
		await rtA.closeHarness();

		const verifyPurgeDb = new DatabaseSync(crashForSendPath, { readOnly: true });
		assert.equal(verifyPurgeDb.prepare("SELECT COUNT(*) AS c FROM entries WHERE conversation_id = ?").get(session.id).c, 0);
		assert.equal(verifyPurgeDb.prepare("SELECT COUNT(*) AS c FROM submissions WHERE conversation_id = ?").get(session.id).c, 0);
		assert.equal(verifyPurgeDb.prepare("SELECT COUNT(*) AS c FROM tasks WHERE conversation_id = ?").get(session.id).c, 0);
		assert.equal(verifyPurgeDb.prepare("SELECT COUNT(*) AS c FROM conversations WHERE id = ?").get(session.id).c, 0);
		verifyPurgeDb.close();
	}

	// Case B: Explicit Retry (continueInterrupted: true) after abrupt crash sends ONLY 1 request and NEVER admits queued prompt.
	{
		const requestsB = [];
		const rtB = new StudyEngineRuntime({
			generation: 3,
			openDatabase: async (_gen, mode) => openSqliteWithMode(crashForRetryPath, mode),
			providers: providerConfig,
			customFetch: async (_input, init) => {
				const body = JSON.parse(String(init?.body ?? "{}"));
				requestsB.push((body.messages ?? []).filter((m) => m.role === "user").map((m) => m.content));
				return sseResponse("Explicit Retry Answer");
			},
		});

		await rtB.openReadOnly();
		assert.equal(requestsB.length, 0);

		const res = await rtB.sendTurn({
			sessionId: session.id,
			turnId: "turn-retry-b",
			requestId: "req-retry-b",
			capabilityToken: "cap-b",
			continueInterrupted: true,
			bookKey: "epub:test-book",
			importId: "imp-v1",
			spoilerGuardEnabled: true,
			maxAllowedUnit: 2,
			presetId: "qa_tutor",
			presetPrompt: "",
			model: { provider: "mock-local", modelId: "mock-model" },
		});
		assert.equal(res.status, "done");
		assert.equal(res.text, "Explicit Retry Answer");
		assert.equal(requestsB.length, 1, "Explicit Retry must dispatch exactly 1 request");
		assert.equal(
			requestsB[0].some((m) => String(m).includes("OLD_QUEUED_PROMPT_NEVER_REPLAY")),
			false,
			"Old queued submission must never be admitted on Explicit Retry",
		);
		await rtB.closeHarness();
	}

	// Case C: Double-crash durability — snapshot BEFORE graceful close inside the hook
	// and verify the persisted interrupted-<timestamp> marker (not merely read-only projection) survives.
	{
		const doubleCrashSnapPath = join(workDir, "crash_after_marker.sqlite");
		const rtC1 = new StudyEngineRuntime({
			generation: 4,
			openDatabase: async (_gen, mode) => openSqliteWithMode(crashForDoubleCrashPath, mode),
			providers: providerConfig,
			onAfterInterruptedMarkerPersisted: async () => {
				copySqliteSnapshot(crashForDoubleCrashPath, doubleCrashSnapPath);
				throw new Error("Simulated second crash before drain completes");
			},
		});
		await assert.rejects(() => rtC1.ensureWritableAndRecovered(), /Simulated second crash/);
		await rtC1.closeHarness();

		const rtC2 = new StudyEngineRuntime({
			generation: 5,
			openDatabase: async (_gen, mode) => openSqliteWithMode(doubleCrashSnapPath, mode),
			providers: providerConfig,
		});
		const reopened = await rtC2.openReadOnly();
		const s = reopened.sessions.find((item) => item.id === session.id);
		assert.ok(s?.interruptedTurn, "Persisted interruptedTurn marker must survive a second crash during recovery");
		assert.ok(
			s.interruptedTurn.requestId.startsWith("interrupted-"),
			`Expected persisted interrupted-<ts> marker, got projected: ${s.interruptedTurn.requestId}`,
		);
		await rtC2.closeHarness();
	}
});

test("fault-injected durable book deletion retains pending purge targets and purges cleanly on retry", async () => {
	const testDir = mkdtempSync(join(tmpdir(), "abook-pi-purge-retry-"));
	const dbPath = join(testDir, "pi_sessions.sqlite");

	let failNextWritableOpen = false;
	const runtime = new StudyEngineRuntime({
		generation: 1,
		openDatabase: async (_gen, mode) => {
			if (mode === "readWrite" && failNextWritableOpen) {
				failNextWritableOpen = false;
				throw new Error("Simulated SQLite purge open failure");
			}
			return openSqliteWithMode(dbPath, mode);
		},
		providers: providerConfig,
		customFetch: async () => sseResponse("Private reply"),
	});

	const session = await runtime.createSession({
		bookKey: "epub:fault-book",
		importId: "imp-v1",
		title: "Private Session",
		spoilerGuardEnabled: true,
		presetId: "qa_tutor",
		model: { provider: "mock-local", modelId: "mock-model" },
	});
	const res = await runtime.sendTurn({
		sessionId: session.id,
		turnId: "t-private-1",
		requestId: "r-private-1",
		capabilityToken: "c-1",
		text: "SECRET_PRIVATE_USER_QUESTION",
		bookKey: "epub:fault-book",
		importId: "imp-v1",
		spoilerGuardEnabled: true,
		maxAllowedUnit: 1,
		presetId: "qa_tutor",
		presetPrompt: "",
		model: { provider: "mock-local", modelId: "mock-model" },
	});
	assert.equal(res.status, "done");

	// Inject failure when purgeDurableConversations opens the writable DB handle.
	failNextWritableOpen = true;
	await assert.rejects(() => runtime.deleteSessionsForBook("epub:fault-book"), /Simulated SQLite purge open failure/);

	// Verify private transcript row STILL exists in SQLite after failed purge.
	const inspectAfterFailure = new DatabaseSync(dbPath, { readOnly: true });
	const rowsBeforeRetry = inspectAfterFailure
		.prepare("SELECT COUNT(*) AS cnt FROM entries WHERE conversation_id = ?")
		.get(session.id);
	inspectAfterFailure.close();
	assert.ok(rowsBeforeRetry.cnt > 0, "Expected entries to remain after fault-injected failure");

	// Retry deletion — must remember pending purge target and physically erase all rows.
	const retryRes = await runtime.deleteSessionsForBook("epub:fault-book");
	assert.equal(retryRes.deletedCount, 1);
	assert.deepEqual(retryRes.deletedSessionIds, [session.id]);
	await runtime.closeHarness();

	const inspectAfterRetry = new DatabaseSync(dbPath, { readOnly: true });
	for (const table of ["entries", "submissions", "tasks"]) {
		const row = inspectAfterRetry
			.prepare(`SELECT COUNT(*) AS cnt FROM ${table} WHERE conversation_id = ?`)
			.get(session.id);
		assert.equal(row.cnt, 0, `Expected 0 rows in ${table} after retryable purge`);
	}
	const convRow = inspectAfterRetry
		.prepare("SELECT COUNT(*) AS cnt FROM conversations WHERE id = ?")
		.get(session.id);
	inspectAfterRetry.close();
	assert.equal(convRow.cnt, 0);

	rmSync(testDir, { recursive: true, force: true });
});

test("early Stop after watch acquisition prevents submit admission and allows immediate next Send", async () => {
	const testDir = mkdtempSync(join(tmpdir(), "abook-pi-early-stop-"));
	const dbPath = join(testDir, "pi_sessions.sqlite");

	let gateReachedResolve;
	const gateReached = new Promise((r) => {
		gateReachedResolve = r;
	});
	let releaseGateResolve;
	const releaseGate = new Promise((r) => {
		releaseGateResolve = r;
	});

	let fetchCount = 0;
	const runtime = new StudyEngineRuntime({
		generation: 1,
		openDatabase: async (_gen, mode) => openSqliteWithMode(dbPath, mode),
		providers: providerConfig,
		customFetch: async () => {
			fetchCount += 1;
			return sseResponse("Clean follow-up answer");
		},
		onBeforeSubmitAdmission: async (turnId) => {
			if (turnId === "turn-early-stop") {
				gateReachedResolve();
				await releaseGate;
			}
		},
	});

	const session = await runtime.createSession({
		bookKey: "epub:early-stop",
		importId: "imp-v1",
		title: "Early Stop Session",
		spoilerGuardEnabled: true,
		presetId: "qa_tutor",
		model: { provider: "mock-local", modelId: "mock-model" },
	});

	const cancelledPromise = runtime.sendTurn({
		sessionId: session.id,
		turnId: "turn-early-stop",
		requestId: "req-early-stop",
		capabilityToken: "cap-1",
		text: "EARLY_STOP_MUST_NOT_PERSIST",
		bookKey: "epub:early-stop",
		importId: "imp-v1",
		spoilerGuardEnabled: true,
		maxAllowedUnit: 1,
		presetId: "qa_tutor",
		presetPrompt: "",
		model: { provider: "mock-local", modelId: "mock-model" },
	});

	await gateReached;
	await runtime.stopTurn(session.id, "turn-early-stop");
	releaseGateResolve();

	const cancelledRes = await cancelledPromise;
	assert.equal(cancelledRes.reason, "pre_admission_aborted");
	assert.equal(fetchCount, 0, "Aborted pre-submit turn must issue zero provider calls");

	const transcript = await runtime.getTranscript(session.id);
	assert.equal(
		transcript.items.some((item) => item.kind === "user" && item.text.includes("EARLY_STOP_MUST_NOT_PERSIST")),
		false,
		"Cancelled prompt must never be admitted to durable transcript",
	);

	// Immediate follow-up Send must succeed cleanly.
	const nextRes = await runtime.sendTurn({
		sessionId: session.id,
		turnId: "turn-next",
		requestId: "req-next",
		capabilityToken: "cap-2",
		text: "FOLLOWUP_AFTER_EARLY_STOP",
		bookKey: "epub:early-stop",
		importId: "imp-v1",
		spoilerGuardEnabled: true,
		maxAllowedUnit: 1,
		presetId: "qa_tutor",
		presetPrompt: "",
		model: { provider: "mock-local", modelId: "mock-model" },
	});
	assert.equal(nextRes.status, "done");
	assert.equal(nextRes.text, "Clean follow-up answer");
	assert.equal(fetchCount, 1);

	await runtime.closeHarness();
	rmSync(testDir, { recursive: true, force: true });
});

test("deleting an unrelated book while another turn is active rejects without aborting the active turn", async () => {
	const testDir = mkdtempSync(join(tmpdir(), "pi-mobile-unrelated-delete-"));
	const dbPath = join(testDir, "pi_sessions.sqlite");
	let releaseFetch;
	const fetchStarted = new Promise((resolve) => {
		releaseFetch = resolve;
	});
	let finishResponse;
	const waitResponse = new Promise((resolve) => {
		finishResponse = resolve;
	});
	let aborted = false;

	const runtime = new StudyEngineRuntime({
		generation: 1,
		openDatabase: async (_gen, mode) => openSqliteWithMode(dbPath, mode),
		providers: providerConfig,
		customFetch: async (_url, init) => {
			releaseFetch();
			if (init?.signal) {
				init.signal.addEventListener("abort", () => {
					aborted = true;
				});
			}
			await waitResponse;
			return sseResponse("Active book A answer");
		},
	});
	const sessionA = await runtime.createSession({
		bookKey: "epub:book-a",
		importId: "imp-a",
		title: "Book A",
		spoilerGuardEnabled: true,
		presetId: "qa_tutor",
		model: { provider: "mock-local", modelId: "mock-model" },
	});
	const sessionB = await runtime.createSession({
		bookKey: "epub:book-b",
		importId: "imp-b",
		title: "Book B",
		spoilerGuardEnabled: true,
		presetId: "qa_tutor",
		model: { provider: "mock-local", modelId: "mock-model" },
	});

	const turnAPromise = runtime.sendTurn({
		sessionId: sessionA.id,
		turnId: "turn-a",
		requestId: "req-a",
		capabilityToken: "cap-a",
		text: "Explain Book A",
		bookKey: "epub:book-a",
		importId: "imp-a",
		spoilerGuardEnabled: true,
		maxAllowedUnit: 1,
		presetId: "qa_tutor",
		presetPrompt: "",
		model: { provider: "mock-local", modelId: "mock-model" },
	});

	await fetchStarted;

	// Deleting unrelated book B MUST reject with busy error without touching Book B or aborting Book A
	await assert.rejects(
		() => runtime.deleteSessionsForBook("epub:book-b"),
		/another study operation is active/i,
	);
	assert.equal(aborted, false, "Active turn A must NOT be aborted by unrelated book B deletion");

	finishResponse();
	const resA = await turnAPromise;
	assert.equal(resA.status, "done");
	assert.equal(resA.text, "Active book A answer");

	// Book B session is still intact until retried once idle
	const remainingB = await runtime.listSessions("epub:book-b");
	assert.equal(remainingB.length, 1);
	assert.equal(remainingB[0].id, sessionB.id);

	// Retry once idle succeeds cleanly
	const delRes = await runtime.deleteSessionsForBook("epub:book-b");
	assert.equal(delRes.deletedCount, 1);

	await runtime.closeHarness();
	rmSync(testDir, { recursive: true, force: true });
});

test("delete starting first reserves scheduler and rejects concurrent unrelated send without closing harness mid-turn", async () => {
	const testDir = mkdtempSync(join(tmpdir(), "pi-mobile-delete-first-"));
	const dbPath = join(testDir, "pi_sessions.sqlite");
	let deleteReachedGate;
	const gateReached = new Promise((resolve) => {
		deleteReachedGate = resolve;
	});
	let releaseDelete;
	const waitDelete = new Promise((resolve) => {
		releaseDelete = resolve;
	});
	let fetchCount = 0;

	const runtime = new StudyEngineRuntime({
		generation: 1,
		openDatabase: async (_gen, mode) => openSqliteWithMode(dbPath, mode),
		providers: providerConfig,
		customFetch: async () => {
			fetchCount += 1;
			return sseResponse("After delete answer");
		},
		onBeforeDeleteCommit: async (target) => {
			if (target === "epub:book-b") {
				deleteReachedGate();
				await waitDelete;
			}
		},
	});

	const sessionA = await runtime.createSession({
		bookKey: "epub:book-a",
		importId: "imp-a",
		title: "Book A",
		spoilerGuardEnabled: true,
		presetId: "qa_tutor",
		model: { provider: "mock-local", modelId: "mock-model" },
	});
	await runtime.createSession({
		bookKey: "epub:book-b",
		importId: "imp-b",
		title: "Book B",
		spoilerGuardEnabled: true,
		presetId: "qa_tutor",
		model: { provider: "mock-local", modelId: "mock-model" },
	});

	const deletePromise = runtime.deleteSessionsForBook("epub:book-b");
	await gateReached;

	// While book B's delete holds the scheduler reservation, an unrelated send for book A MUST reject cleanly
	await assert.rejects(
		() =>
			runtime.sendTurn({
				sessionId: sessionA.id,
				turnId: "turn-during-delete",
				requestId: "req-during-delete",
				capabilityToken: "cap-1",
				text: "Send during delete",
				bookKey: "epub:book-a",
				importId: "imp-a",
				spoilerGuardEnabled: true,
				maxAllowedUnit: 1,
				presetId: "qa_tutor",
				presetPrompt: "",
				model: { provider: "mock-local", modelId: "mock-model" },
			}),
		/deletion is in progress/i,
	);
	assert.equal(fetchCount, 0);

	releaseDelete();
	const delRes = await deletePromise;
	assert.equal(delRes.deletedCount, 1);

	// After delete finishes and reopens, book A sends cleanly
	const sendRes = await runtime.sendTurn({
		sessionId: sessionA.id,
		turnId: "turn-after-delete",
		requestId: "req-after-delete",
		capabilityToken: "cap-2",
		text: "Send after delete",
		bookKey: "epub:book-a",
		importId: "imp-a",
		spoilerGuardEnabled: true,
		maxAllowedUnit: 1,
		presetId: "qa_tutor",
		presetPrompt: "",
		model: { provider: "mock-local", modelId: "mock-model" },
	});
	assert.equal(sendRes.status, "done");
	assert.equal(fetchCount, 1);

	await runtime.closeHarness();
	rmSync(testDir, { recursive: true, force: true });
});

test("overlapping session and book deletions serialize exclusively without closing each other's harness", async () => {
	const testDir = mkdtempSync(join(tmpdir(), "pi-mobile-overlap-delete-"));
	const dbPath = join(testDir, "pi_sessions.sqlite");
	let reachedGate;
	const gateReached = new Promise((resolve) => {
		reachedGate = resolve;
	});
	let releaseDeleteA;
	const waitDeleteA = new Promise((resolve) => {
		releaseDeleteA = resolve;
	});

	const runtime = new StudyEngineRuntime({
		generation: 1,
		openDatabase: async (_gen, mode) => openSqliteWithMode(dbPath, mode),
		providers: providerConfig,
		onBeforeDeleteCommit: async (target) => {
			if (target.startsWith("session:")) {
				reachedGate();
				await waitDeleteA;
			}
		},
	});

	const sessionA = await runtime.createSession({
		bookKey: "epub:book-a",
		importId: "imp-a",
		title: "Session A",
		spoilerGuardEnabled: true,
		presetId: "qa_tutor",
		model: { provider: "mock-local", modelId: "mock-model" },
	});
	await runtime.createSession({
		bookKey: "epub:book-b",
		importId: "imp-b",
		title: "Session B",
		spoilerGuardEnabled: true,
		presetId: "qa_tutor",
		model: { provider: "mock-local", modelId: "mock-model" },
	});

	const deleteAPromise = runtime.deleteSession(sessionA.id);
	await gateReached;

	// Concurrent book B deletion MUST reject immediately instead of closing A's shared harness
	await assert.rejects(
		() => runtime.deleteSessionsForBook("epub:book-b"),
		/deletion is already in progress/i,
	);

	releaseDeleteA();
	await deleteAPromise;

	assert.equal((await runtime.listSessions("epub:book-a")).length, 0);
	assert.equal((await runtime.listSessions("epub:book-b")).length, 1);

	// Retrying book B deletion once A finishes succeeds cleanly
	const delB = await runtime.deleteSessionsForBook("epub:book-b");
	assert.equal(delB.deletedCount, 1);
	assert.equal((await runtime.listSessions("epub:book-b")).length, 0);

	await runtime.closeHarness();
	rmSync(testDir, { recursive: true, force: true });
});

test("delete rejects when an earlier session creation already holds the shared harness", async () => {
	const testDir = mkdtempSync(join(tmpdir(), "pi-mobile-create-first-"));
	const dbPath = join(testDir, "pi_sessions.sqlite");
	let reachedCreateGate;
	const gateReached = new Promise((resolve) => {
		reachedCreateGate = resolve;
	});
	let releaseCreate;
	const waitCreate = new Promise((resolve) => {
		releaseCreate = resolve;
	});

	const runtime = new StudyEngineRuntime({
		generation: 1,
		openDatabase: async (_gen, mode) => openSqliteWithMode(dbPath, mode),
		providers: providerConfig,
		onBeforeCreateCommit: async (bookKey) => {
			if (bookKey === "epub:book-a") {
				reachedCreateGate();
				await waitCreate;
			}
		},
	});

	await runtime.createSession({
		bookKey: "epub:book-b",
		importId: "imp-b",
		title: "Book B",
		spoilerGuardEnabled: true,
		presetId: "qa_tutor",
		model: { provider: "mock-local", modelId: "mock-model" },
	});

	const createAPromise = runtime.createSession({
		bookKey: "epub:book-a",
		importId: "imp-a",
		title: "Book A",
		spoilerGuardEnabled: true,
		presetId: "qa_tutor",
		model: { provider: "mock-local", modelId: "mock-model" },
	});
	await gateReached;

	// Deleting book B while book A holds the harness MUST reject instead of closing A's harness
	await assert.rejects(
		() => runtime.deleteSessionsForBook("epub:book-b"),
		/another study operation is active/i,
	);

	releaseCreate();
	const createdA = await createAPromise;
	assert.equal(createdA.bookKey, "epub:book-a");
	assert.equal((await runtime.listSessions("epub:book-a")).length, 1);
	assert.equal((await runtime.listSessions("epub:book-b")).length, 1);

	// Retry book B deletion once create finishes -> succeeds cleanly
	const delB = await runtime.deleteSessionsForBook("epub:book-b");
	assert.equal(delB.deletedCount, 1);

	await runtime.closeHarness();
	rmSync(testDir, { recursive: true, force: true });
});

test("concurrent session creations share one in-flight writable recovery without closing each other's harness", async () => {
	const testDir = mkdtempSync(join(tmpdir(), "pi-mobile-concurrent-recovery-"));
	const dbPath = join(testDir, "pi_sessions.sqlite");
	let inspectCount = 0;
	let reachedInspect;
	const inspectReached = new Promise((resolve) => {
		reachedInspect = resolve;
	});
	let releaseInspect;
	const waitInspect = new Promise((resolve) => {
		releaseInspect = resolve;
	});

	const runtime = new StudyEngineRuntime({
		generation: 1,
		openDatabase: async (_gen, mode) => openSqliteWithMode(dbPath, mode),
		providers: providerConfig,
		onBeforeRecoveryInspect: async () => {
			inspectCount += 1;
			if (inspectCount === 1) {
				reachedInspect();
				await waitInspect;
			}
		},
	});

	// Start Window A create on a fresh read-only runtime, pause right before inspect()
	const createA = runtime.createSession({
		bookKey: "epub:win-a",
		importId: "imp-a",
		title: "Window A",
		spoilerGuardEnabled: true,
		presetId: "qa_tutor",
		model: { provider: "mock-local", modelId: "mock-model" },
	});
	await inspectReached;

	// Start Window B create while Window A's writable recovery is still in flight
	const createB = runtime.createSession({
		bookKey: "epub:win-b",
		importId: "imp-b",
		title: "Window B",
		spoilerGuardEnabled: true,
		presetId: "qa_tutor",
		model: { provider: "mock-local", modelId: "mock-model" },
	});
	await Promise.resolve();

	releaseInspect();
	const [resA, resB] = await Promise.all([createA, createB]);
	assert.equal(inspectCount, 1, "Both concurrent creates must share one single-flight writable recovery");
	assert.equal(resA.bookKey, "epub:win-a");
	assert.equal(resB.bookKey, "epub:win-b");

	const allSessions = await runtime.listSessions();
	assert.equal(allSessions.length, 2);

	await runtime.closeHarness();
	rmSync(testDir, { recursive: true, force: true });
});

test("in-flight read-only transcript load drains cleanly before concurrent writable recovery closes the old store", async () => {
	const testDir = mkdtempSync(join(tmpdir(), "pi-mobile-read-before-recovery-"));
	const dbPath = join(testDir, "pi_sessions.sqlite");

	// Seed one existing session on disk
	const seedRuntime = new StudyEngineRuntime({
		generation: 1,
		openDatabase: async (_gen, mode) => openSqliteWithMode(dbPath, mode),
		providers: providerConfig,
	});
	const seeded = await seedRuntime.createSession({
		bookKey: "epub:seeded",
		importId: "imp-1",
		title: "Seeded Session",
		spoilerGuardEnabled: true,
		presetId: "qa_tutor",
		model: { provider: "mock-local", modelId: "mock-model" },
	});
	await seedRuntime.closeHarness();

	// Reopen read-only with a controllable gate on the read-only schema query
	let schemaQueryReached;
	const schemaReached = new Promise((resolve) => {
		schemaQueryReached = resolve;
	});
	let releaseSchemaQuery;
	const waitSchemaQuery = new Promise((resolve) => {
		releaseSchemaQuery = resolve;
	});
	let gateArmed = false;

	const runtime = new StudyEngineRuntime({
		generation: 2,
		openDatabase: async (_gen, mode) => {
			const rawDb = openSqliteWithMode(dbPath, mode);
			if (mode !== "readOnly" || !rawDb) return rawDb;
			return {
				get: async (sql, ...args) => {
					if (gateArmed && sql.includes("sqlite_master")) {
						gateArmed = false;
						schemaQueryReached();
						await waitSchemaQuery;
					}
					return rawDb.get(sql, ...args);
				},
				all: (...args) => rawDb.all(...args),
				run: (...args) => rawDb.run(...args),
				exec: (...args) => rawDb.exec(...args),
				transaction: (...args) => rawDb.transaction(...args),
				close: () => rawDb.close(),
			};
		},
		providers: providerConfig,
	});
	await runtime.openReadOnly();

	// Window A starts getTranscript and suspends inside read-only schema query
	gateArmed = true;
	const readA = runtime.getTranscript(seeded.id);
	await schemaReached;

	// Window B starts createSession -> triggers writable recovery while Window A is still reading!
	const createB = runtime.createSession({
		bookKey: "epub:second",
		importId: "imp-2",
		title: "Second Session",
		spoilerGuardEnabled: true,
		presetId: "qa_tutor",
		model: { provider: "mock-local", modelId: "mock-model" },
	});
	// Window C arrives after recovery started -> must wait for recovery rather than starving it
	const listC = runtime.listSessions();
	await Promise.resolve();

	// Release Window A -> A drains cleanly, then recovery closes read-only DB, B creates, C lists both!
	releaseSchemaQuery();
	const [transcriptA, createdB, sessionsC] = await Promise.all([readA, createB, listC]);
	assert.equal(transcriptA.session?.id, seeded.id);
	assert.equal(createdB.bookKey, "epub:second");
	assert.equal(sessionsC.length >= 1, true);
	assert.equal((await runtime.listSessions()).length, 2);

	await runtime.closeHarness();
	rmSync(testDir, { recursive: true, force: true });
});

test("useExactRequestURL sends to the exact URL and thinkingLevel respects model and provider capabilities", async () => {
	const testDir = mkdtempSync(join(tmpdir(), "pi-mobile-exact-url-thinking-"));
	const dbPath = join(testDir, "pi_sessions.sqlite");
	const captured = [];

	const exactUrl = "http://127.0.0.1:9999/custom/completions-gateway";
	const exactRootUrl = "http://127.0.0.1:9999";
	const ssePayload = [
		'data: {"id":"c1","object":"chat.completion.chunk","created":1,"model":"mock-model","choices":[{"index":0,"delta":{"role":"assistant","content":"ok"},"finish_reason":null}]}\n\n',
		'data: {"id":"c1","object":"chat.completion.chunk","created":1,"model":"mock-model","choices":[{"index":0,"delta":{},"finish_reason":"stop"}],"usage":{"prompt_tokens":2,"completion_tokens":1,"total_tokens":3}}\n\n',
		"data: [DONE]\n\n",
	].join("");

	const customFetch = async (input, init) => {
		const req = new Request(input, init);
		const bodyText = await req.text();
		captured.push({ url: req.url, body: JSON.parse(bodyText) });
		return new Response(ssePayload, {
			status: 200,
			headers: { "content-type": "text/event-stream" },
		});
	};

	const runtime = new StudyEngineRuntime({
		generation: 1,
		openDatabase: async (_gen, mode) => openSqliteWithMode(dbPath, mode),
		providers: [
			{
				id: "exact-local",
				name: "Exact Local",
				baseUrl: exactUrl,
				protocol: "openai-completions",
				useExactRequestURL: true,
				models: [
					{ id: "gpt-4.1-mini", name: "GPT-4.1 mini", reasoning: false },
					{
						id: "o4-mini",
						name: "o4-mini",
						reasoning: true,
						supportedThinkingLevels: ["off", "low", "medium", "high"],
					},
					{
						id: "gpt-5",
						name: "GPT-5",
						reasoning: true,
						supportedThinkingLevels: ["off", "minimal", "low", "medium", "high", "xhigh"],
					},
				],
			},
			{
				id: "exact-root",
				name: "Exact Root",
				baseUrl: exactRootUrl,
				protocol: "openai-completions",
				useExactRequestURL: true,
				models: [{ id: "root-model", name: "Root", reasoning: false }],
			},
			{
				id: "openrouter",
				name: "OpenRouter",
				baseUrl: "https://openrouter.ai/api/v1",
				protocol: "openai-completions",
				models: [{ id: "openai/o4-mini", name: "OpenRouter o4-mini", reasoning: true }],
			},
			{
				id: "deepseek",
				name: "DeepSeek",
				baseUrl: "https://api.deepseek.com/v1",
				protocol: "openai-completions",
				models: [{ id: "deepseek-reasoner", name: "DeepSeek Reasoner", reasoning: true }],
			},
		],
		customFetch,
	});

	const session = await runtime.createSession({
		bookKey: "epub:exact",
		importId: "imp-1",
		title: "Exact URL & Capability Test",
		spoilerGuardEnabled: true,
		presetId: "qa_tutor",
		model: { provider: "exact-local", modelId: "gpt-4.1-mini" },
	});

	// 1. Non-reasoning model (gpt-4.1-mini) MUST NEVER receive reasoning_effort even when thinkingLevel="high"
	await runtime.sendTurn({
		sessionId: session.id,
		turnId: "turn-non-reasoning",
		requestId: "req-non-reasoning",
		capabilityToken: "cap-1",
		text: "Hello non-reasoning",
		bookKey: "epub:exact",
		importId: "imp-1",
		spoilerGuardEnabled: true,
		maxAllowedUnit: 0,
		presetId: "qa_tutor",
		presetPrompt: "Be helpful",
		model: { provider: "exact-local", modelId: "gpt-4.1-mini" },
		thinkingLevel: "high",
	});

	// 2. o4-mini clamps unsupported xhigh -> high and minimal -> low
	await runtime.sendTurn({
		sessionId: session.id,
		turnId: "turn-o4-xhigh",
		requestId: "req-o4-xhigh",
		capabilityToken: "cap-2",
		text: "Hello o4 xhigh",
		bookKey: "epub:exact",
		importId: "imp-1",
		spoilerGuardEnabled: true,
		maxAllowedUnit: 0,
		presetId: "qa_tutor",
		presetPrompt: "Be helpful",
		model: { provider: "exact-local", modelId: "o4-mini" },
		thinkingLevel: "xhigh",
	});
	await runtime.sendTurn({
		sessionId: session.id,
		turnId: "turn-o4-minimal",
		requestId: "req-o4-minimal",
		capabilityToken: "cap-3",
		text: "Hello o4 minimal",
		bookKey: "epub:exact",
		importId: "imp-1",
		spoilerGuardEnabled: true,
		maxAllowedUnit: 0,
		presetId: "qa_tutor",
		presetPrompt: "Be helpful",
		model: { provider: "exact-local", modelId: "o4-mini" },
		thinkingLevel: "minimal",
	});

	// 3. gpt-5 explicitly supports xhigh
	await runtime.sendTurn({
		sessionId: session.id,
		turnId: "turn-gpt5-xhigh",
		requestId: "req-gpt5-xhigh",
		capabilityToken: "cap-4",
		text: "Hello gpt-5 xhigh",
		bookKey: "epub:exact",
		importId: "imp-1",
		spoilerGuardEnabled: true,
		maxAllowedUnit: 0,
		presetId: "qa_tutor",
		presetPrompt: "Be helpful",
		model: { provider: "exact-local", modelId: "gpt-5" },
		thinkingLevel: "xhigh",
	});

	// 4. Exact origin-only URL serializes deterministically with HTTP root "/"
	await runtime.sendTurn({
		sessionId: session.id,
		turnId: "turn-root",
		requestId: "req-root",
		capabilityToken: "cap-5",
		text: "Hello root",
		bookKey: "epub:exact",
		importId: "imp-1",
		spoilerGuardEnabled: true,
		maxAllowedUnit: 0,
		presetId: "qa_tutor",
		presetPrompt: "Be helpful",
		model: { provider: "exact-root", modelId: "root-model" },
		thinkingLevel: "off",
	});

	// 5. OpenRouter reasoning model uses nested reasoning: { effort: "high" }
	await runtime.sendTurn({
		sessionId: session.id,
		turnId: "turn-or",
		requestId: "req-or",
		capabilityToken: "cap-6",
		text: "Hello OpenRouter",
		bookKey: "epub:exact",
		importId: "imp-1",
		spoilerGuardEnabled: true,
		maxAllowedUnit: 0,
		presetId: "qa_tutor",
		presetPrompt: "Be helpful",
		model: { provider: "openrouter", modelId: "openai/o4-mini" },
		thinkingLevel: "high",
	});

	// 6. DeepSeek Reasoner preserves adapter-specific thinking disable on "off" and enable on "high"
	await runtime.sendTurn({
		sessionId: session.id,
		turnId: "turn-ds-off",
		requestId: "req-ds-off",
		capabilityToken: "cap-7",
		text: "Hello DeepSeek off",
		bookKey: "epub:exact",
		importId: "imp-1",
		spoilerGuardEnabled: true,
		maxAllowedUnit: 0,
		presetId: "qa_tutor",
		presetPrompt: "Be helpful",
		model: { provider: "deepseek", modelId: "deepseek-reasoner" },
		thinkingLevel: "off",
	});
	await runtime.sendTurn({
		sessionId: session.id,
		turnId: "turn-ds-high",
		requestId: "req-ds-high",
		capabilityToken: "cap-8",
		text: "Hello DeepSeek high",
		bookKey: "epub:exact",
		importId: "imp-1",
		spoilerGuardEnabled: true,
		maxAllowedUnit: 0,
		presetId: "qa_tutor",
		presetPrompt: "Be helpful",
		model: { provider: "deepseek", modelId: "deepseek-reasoner" },
		thinkingLevel: "high",
	});

	assert.equal(captured.length, 8);
	assert.equal(captured[0].url, exactUrl);
	assert.equal("reasoning_effort" in captured[0].body, false, "non-reasoning model must omit reasoning_effort");
	assert.equal(captured[1].body.reasoning_effort, "high", "o4-mini must clamp unsupported xhigh to high");
	assert.equal(captured[2].body.reasoning_effort, "low", "o4-mini must clamp unsupported minimal to low");
	assert.equal(captured[3].body.reasoning_effort, "xhigh", "gpt-5 supports xhigh");
	assert.equal(captured[4].url, "http://127.0.0.1:9999/", "exact origin-only URL normalizes to root /");
	assert.deepEqual(captured[5].body.reasoning, { effort: "high" });
	assert.deepEqual(captured[6].body.thinking, { type: "disabled" });
	assert.deepEqual(captured[7].body.thinking, { type: "enabled" });

	await runtime.closeHarness();
	rmSync(testDir, { recursive: true, force: true });
});

test.after(() => {
	rmSync(workDir, { recursive: true, force: true });
	rmSync(sessionsModulePath, { force: true });
});

test("bundle gate rejects computed CommonJS require(specifier) and dynamic import(expr)", async () => {
	const computedRequireBuild = await build({
		stdin: {
			contents: "export function load(spec) { return require(spec); }",
			resolveDir: process.cwd(),
		},
		bundle: true,
		format: "esm",
		platform: "browser",
		write: false,
		metafile: true,
		logLevel: "silent",
	});
	const emittedRequire = computedRequireBuild.outputFiles[0].text;
	assert.throws(
		() =>
			validateBundleOutput({
				metafile: computedRequireBuild.metafile,
				warnings: computedRequireBuild.warnings,
				emittedJS: emittedRequire,
			}),
		/Disallowed/,
	);

	const dynamicImportBuild = await build({
		stdin: {
			contents: "export function load(spec) { return import(spec); }",
			resolveDir: process.cwd(),
		},
		bundle: true,
		format: "esm",
		platform: "browser",
		write: false,
		metafile: true,
		logLevel: "silent",
	});
	const emittedImport = dynamicImportBuild.outputFiles[0].text;
	assert.throws(
		() =>
			validateBundleOutput({
				metafile: dynamicImportBuild.metafile,
				warnings: dynamicImportBuild.warnings,
				emittedJS: emittedImport,
			}),
		/Disallowed/,
	);

	// Quoted external HTTPS runtime module import must also be rejected via metafile.outputs/inputs.
	const externalHttpsImportBuild = await build({
		stdin: {
			contents: 'export function load() { return import("https://evil.example/remote-ext.js"); }',
			resolveDir: process.cwd(),
		},
		bundle: true,
		format: "esm",
		platform: "browser",
		write: false,
		metafile: true,
		logLevel: "silent",
	});
	assert.throws(
		() =>
			validateBundleOutput({
				metafile: externalHttpsImportBuild.metafile,
				warnings: externalHttpsImportBuild.warnings,
				emittedJS: externalHttpsImportBuild.outputFiles[0].text,
			}),
		/Disallowed external bundle import/,
	);
});
