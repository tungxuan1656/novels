import assert from "node:assert/strict";
import { copyFileSync, existsSync, mkdtempSync, readFileSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { DatabaseSync } from "node:sqlite";
import test from "node:test";
import { fileURLToPath } from "node:url";
import { build } from "esbuild";
import { validateBundleOutput } from "../bundle-gate.mjs";
import { openNodeSqliteDatabase } from "@earendil-works/pi-durable/storage/sqlite/node";

const workDir = mkdtempSync(join(tmpdir(), "abook-pi-codemode-"));
const sessionsModulePath = fileURLToPath(new URL("../dist/.test-codemode-sessions.mjs", import.meta.url));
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

const quickjsWasmPath = fileURLToPath(new URL("../node_modules/quickjs-wasi/quickjs.wasm", import.meta.url));
let cachedNodeWasm;
async function loadNodeQuickJSWasm() {
	if (!cachedNodeWasm) {
		cachedNodeWasm = await WebAssembly.compile(readFileSync(quickjsWasmPath));
	}
	return cachedNodeWasm;
}

function sseText(text) {
	const chunks = [
		`data: ${JSON.stringify({
			id: "chatcmpl-cm",
			object: "chat.completion.chunk",
			created: 1700000000,
			model: "mock-model",
			choices: [{ index: 0, delta: { role: "assistant", content: text }, finish_reason: null }],
		})}\n\n`,
		`data: ${JSON.stringify({
			id: "chatcmpl-cm",
			object: "chat.completion.chunk",
			created: 1700000000,
			model: "mock-model",
			choices: [{ index: 0, delta: {}, finish_reason: "stop" }],
		})}\n\n`,
		"data: [DONE]\n\n",
	];
	return streamSSE(chunks);
}

function sseToolCalls(calls) {
	const chunks = calls.map((call, index) =>
		`data: ${JSON.stringify({
			id: "chatcmpl-cm-tool",
			object: "chat.completion.chunk",
			created: 1700000000,
			model: "mock-model",
			choices: [
				{
					index: 0,
					delta: {
						role: index === 0 ? "assistant" : undefined,
						tool_calls: [
							{
								index,
								id: call.id,
								type: "function",
								function: { name: call.name, arguments: call.argumentsJSON },
							},
						],
					},
					finish_reason: null,
				},
			],
		})}\n\n`,
	);
	chunks.push(
		`data: ${JSON.stringify({
			id: "chatcmpl-cm-tool",
			object: "chat.completion.chunk",
			created: 1700000000,
			model: "mock-model",
			choices: [{ index: 0, delta: {}, finish_reason: "tool_calls" }],
		})}\n\n`,
		"data: [DONE]\n\n",
	);
	return streamSSE(chunks);
}

function streamSSE(chunks) {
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

function installNativeBridgeMock(handler) {
	const prev = globalThis.window;
	globalThis.window = {
		webkit: {
			messageHandlers: {
				pi: {
					async postMessage(message) {
						if (message.service === "events" || message.service === "log") return { ok: true };
						return handler(message);
					},
				},
			},
		},
	};
	return () => {
		if (prev === undefined) {
			delete globalThis.window;
		} else {
			globalThis.window = prev;
		}
	};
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

test("bundle gate allows portable pi-codemode, rejects Node-only codemode subpaths, and dist artifacts include valid quickjs.wasm + wasm-unsafe-eval CSP", () => {
	assert.throws(
		() =>
			validateBundleOutput({
				metafile: {
					inputs: { "node_modules/@earendil-works/pi-codemode/dist/wasm.js": { imports: [] } },
					outputs: {},
				},
				warnings: [],
				emittedJS: "export const ok = true;",
			}),
		/Forbidden package violation/,
	);
	assert.throws(
		() =>
			validateBundleOutput({
				metafile: {
					inputs: { "node_modules/@earendil-works/pi-codemode/dist/index.js": { imports: [] } },
					outputs: {},
				},
				warnings: [],
				emittedJS: "export const ok = true;",
			}),
		/Forbidden package violation/,
	);
	assert.doesNotThrow(() =>
		validateBundleOutput({
			metafile: {
				inputs: {
					"node_modules/@earendil-works/pi-codemode/dist/portable.js": { imports: [] },
					"node_modules/@earendil-works/pi-codemode/dist/names.js": { imports: [] },
				},
				outputs: {},
			},
			warnings: [],
			emittedJS: "export const ok = true;",
		}),
	);

	const distWasm = fileURLToPath(new URL("../dist/quickjs.wasm", import.meta.url));
	const distHTML = fileURLToPath(new URL("../dist/index.html", import.meta.url));
	assert.equal(existsSync(distWasm), true, "dist/quickjs.wasm must exist after build");
	const bytes = readFileSync(distWasm);
	assert.deepEqual([...bytes.subarray(0, 4)], [0x00, 0x61, 0x73, 0x6d], "dist/quickjs.wasm must start with Wasm magic");
	const html = readFileSync(distHTML, "utf8");
	assert.ok(html.includes("'wasm-unsafe-eval'"), "engine index.html CSP must allow wasm-unsafe-eval");
	assert.equal(html.includes("'unsafe-eval'"), false, "engine index.html CSP must NOT allow unsafe-eval");
});

test("codemode executes parallel book_search/book_read, enforces Spoiler Guard, blocks study_present_quiz, and purges codemode store/docs on delete", async () => {
	const dbPath = join(workDir, "codemode_parallel_purge.sqlite");
	const nativeCalls = [];
	const restoreBridge = installNativeBridgeMock(async ({ service, method, params }) => {
		nativeCalls.push({ service, method, params });
		if (service === "bookTools" && method === "book_search") {
			return { matches: [{ unitIndex: 0, title: "Chương 1", snippet: "Merge Sort O(n log n)" }] };
		}
		if (service === "bookTools" && method === "book_read") {
			if (params.unitIndex > 0) {
				return { error: "spoiler_blocked", maxAllowedUnit: 0 };
			}
			return { unitIndex: 0, title: "Chương 1", text: "Độ phức tạp Merge Sort là O(n log n).", hasMore: false };
		}
		throw new Error(`Unexpected native tool call: ${service}.${method}`);
	});

	const seenBodies = [];
	let fetchCall = 0;
	const script = [
		"const [search, p0, p1] = await Promise.all([",
		'  tools.book_search({ query: "Merge Sort" }),',
		"  tools.book_read({ unitIndex: 0 }),",
		'  tools.book_read({ unitIndex: 1 }).catch((err) => ({ blocked: String(err.message || err) })),',
		"]);",
		'let quizExposed = "study_present_quiz" in tools;',
		'store("last_topic", "merge-sort-secret-state");',
		'return { search, p0, p1, quizExposed, loaded: load("last_topic") };',
	].join("\n");

	const runtime = new StudyEngineRuntime({
		generation: 1,
		openDatabase: async (_gen, mode) => openSqliteWithMode(dbPath, mode),
		providers: providerConfig,
		codemode: { loadWasm: loadNodeQuickJSWasm },
		customFetch: async (_input, init) => {
			fetchCall += 1;
			seenBodies.push(String(init?.body ?? ""));
			if (fetchCall === 1) {
				return sseToolCalls([{ id: "call_cm_1", name: "codemode", argumentsJSON: JSON.stringify({ code: script }) }]);
			}
			return sseText("Tổng hợp hoàn tất từ Codemode!");
		},
	});

	try {
		await runtime.openReadOnly();
		const session = await runtime.createSession({
			bookKey: "pdf:algo",
			importId: "imp-1",
			title: "Codemode Parallel",
			spoilerGuardEnabled: true,
			presetId: "qa_tutor",
			model: { provider: "mock-local", modelId: "mock-model" },
		});
		const result = await runtime.sendTurn({
			sessionId: session.id,
			turnId: "turn-cm-1",
			requestId: "req-cm-1",
			capabilityToken: "cap-cm-1",
			text: "Tìm và đọc chương 1",
			bookKey: "pdf:algo",
			importId: "imp-1",
			attachmentAlias: "b1",
			spoilerGuardEnabled: true,
			maxAllowedUnit: 0,
			presetId: "qa_tutor",
			presetPrompt: "",
			model: { provider: "mock-local", modelId: "mock-model" },
		});

		assert.equal(result.status, "done");
		assert.equal(result.text, "Tổng hợp hoàn tất từ Codemode!");
		assert.equal(seenBodies.length, 2);
		const secondReq = JSON.parse(seenBodies[1]);
		const toolOutputText = secondReq.messages
			.filter((m) => m.role === "tool")
			.map((m) => (typeof m.content === "string" ? m.content : JSON.stringify(m.content)))
			.join("\n");
		assert.ok(
			toolOutputText.includes("Merge Sort"),
			`Filtered book_search/book_read output must reach second LLM turn; got: ${toolOutputText}`,
		);
		assert.ok(
			toolOutputText.includes("spoiler_blocked") || toolOutputText.includes("blocked"),
			"Spoiler-blocked unit must fail",
		);
		assert.ok(
			toolOutputText.includes('"quizExposed":false') || toolOutputText.includes('"quizExposed": false'),
			`study_present_quiz must NOT be exposed inside codemode; got: ${toolOutputText}`,
		);
		assert.ok(toolOutputText.includes("merge-sort-secret-state"), "codemode store/load must work within script");

		// Confirm codemode store persisted in SQLite before deletion, capture exact doc IDs, then verify explicit delete purges all captured docs & revisions.
		let capturedDocIds = [];
		{
			const probe = new DatabaseSync(dbPath, { readOnly: true });
			const storeDocs = probe.prepare("SELECT COUNT(*) AS cnt FROM documents WHERE kind LIKE '%codemode%'").get();
			const rows = probe
				.prepare(
					`SELECT id FROM documents
					 WHERE (scope_kind = 'conversation' AND owner_id = ?)
						OR (scope_kind = 'task' AND owner_id IN (SELECT id FROM tasks WHERE conversation_id = ?))`,
				)
				.all(session.id, session.id);
			capturedDocIds = rows.map((row) => row.id);
			const placeholders = capturedDocIds.map(() => "?").join(", ");
			const revCountBefore =
				capturedDocIds.length > 0
					? probe
							.prepare(`SELECT COUNT(*) AS cnt FROM document_revisions WHERE document_id IN (${placeholders})`)
							.get(...capturedDocIds)
					: { cnt: 0 };
			probe.close();
			assert.ok((storeDocs?.cnt ?? 0) >= 1, "Expected persisted codemode document before delete");
			assert.ok(capturedDocIds.length >= 1, "Expected captured conversation/task document IDs before delete");
			assert.ok((revCountBefore?.cnt ?? 0) >= 1, "Expected document_revisions for captured IDs before delete");
		}

		await runtime.deleteSession(session.id);

		{
			const probe = new DatabaseSync(dbPath, { readOnly: true });
			const placeholders = capturedDocIds.map(() => "?").join(", ");
			const remainingCapturedDocs = probe
				.prepare(`SELECT COUNT(*) AS cnt FROM documents WHERE id IN (${placeholders})`)
				.get(...capturedDocIds);
			const remainingCapturedRevs = probe
				.prepare(`SELECT COUNT(*) AS cnt FROM document_revisions WHERE document_id IN (${placeholders})`)
				.get(...capturedDocIds);
			const remainingCodemode = probe
				.prepare("SELECT COUNT(*) AS cnt FROM documents WHERE kind LIKE '%codemode%'")
				.get();
			const remainingContent = probe
				.prepare("SELECT COUNT(*) AS cnt FROM document_revisions WHERE content LIKE '%merge-sort-secret-state%'")
				.get();
			probe.close();
			assert.equal(remainingCapturedDocs?.cnt ?? 0, 0, "All captured document IDs must be deleted");
			assert.equal(
				remainingCapturedRevs?.cnt ?? 0,
				0,
				"All document_revisions for captured document IDs must be deleted (no orphans)",
			);
			assert.equal(remainingCodemode?.cnt ?? 0, 0, "All codemode docs (store/run/journal) must be purged on delete");
			assert.equal(remainingContent?.cnt ?? 0, 0, "No codemode store revision data may remain after delete");
		}
	} finally {
		await runtime.closeHarness();
		restoreBridge();
	}
});

test("codemode enforces interruptBudget on tight loops, host wall-clock cap on slow nested calls, and allows immediate subsequent Send after Stop", async () => {
	const dbPath = join(workDir, "codemode_caps_stop.sqlite");
	let releaseHangingTool;
	let signalHangingToolStarted;
	const hangingToolStarted = new Promise((resolve) => {
		signalHangingToolStarted = resolve;
	});
	let lateCallsAfterStop = 0;
	let stopped = false;

	const restoreBridge = installNativeBridgeMock(async ({ method }) => {
		if (stopped) {
			lateCallsAfterStop += 1;
			throw new Error("Disarmed after Stop");
		}
		if (method === "book_read") {
			signalHangingToolStarted();
			return new Promise((resolve) => {
				releaseHangingTool = () => resolve({ unitIndex: 0, text: "late", hasMore: false });
			});
		}
		return { items: [] };
	});

	let turnStep = 0;
	const runtime = new StudyEngineRuntime({
		generation: 1,
		openDatabase: async (_gen, mode) => openSqliteWithMode(dbPath, mode),
		providers: providerConfig,
		codemode: {
			loadWasm: loadNodeQuickJSWasm,
			interruptBudget: 2_000,
			maxWallClockMs: 500,
		},
		customFetch: async (_input, init) => {
			turnStep += 1;
			const body = String(init?.body ?? "");
			if (turnStep === 1) {
				// Tight infinite loop -> must hit interruptBudget timeout cleanly!
				return sseToolCalls([
					{ id: "call_loop", name: "codemode", argumentsJSON: JSON.stringify({ code: "while (true) {}" }) },
				]);
			}
			if (turnStep === 2) {
				assert.ok(body.includes("interrupt budget") || body.includes("timeout"), `Expected timeout error in tool result, got: ${body}`);
				return sseText("Recovered after tight loop timeout.");
			}
			if (turnStep === 3) {
				// Slow nested book_read with large script timeout_ms (60s) -> host maxWallClockMs (300ms) MUST cap it!
				const code = '// @options: {"timeout_ms": 60000}\nreturn await tools.book_read({ unitIndex: 0 });';
				return sseToolCalls([{ id: "call_cap", name: "codemode", argumentsJSON: JSON.stringify({ code }) }]);
			}
			if (turnStep === 4) {
				const parsed = JSON.parse(body);
				const toolMsg = parsed.messages
					.filter((m) => m.role === "tool")
					.map((m) => String(m.content))
					.join("\n");
				assert.ok(
					toolMsg.toLowerCase().includes("timed out") || toolMsg.toLowerCase().includes("timeout"),
					`Expected host wall-clock timeout cap in tool result, got: ${toolMsg}`,
				);
				return sseText("Host wall-clock cap enforced!");
			}
			if (turnStep === 5) {
				const code = '// @options: {"timeout_ms": 60000}\nreturn await tools.book_read({ unitIndex: 0 });';
				return sseToolCalls([{ id: "call_hang", name: "codemode", argumentsJSON: JSON.stringify({ code }) }]);
			}
			return sseText("Fresh send succeeded cleanly after Stop!");
		},
	});

	try {
		await runtime.openReadOnly();
		const session = await runtime.createSession({
			bookKey: "pdf:caps",
			importId: "imp-1",
			title: "Caps & Stop",
			spoilerGuardEnabled: true,
			presetId: "qa_tutor",
			model: { provider: "mock-local", modelId: "mock-model" },
		});

		// 1) Tight loop terminates via interruptBudget and still completes turn
		const loopResult = await runtime.sendTurn({
			sessionId: session.id,
			turnId: "turn-loop",
			requestId: "req-loop",
			capabilityToken: "cap-loop",
			text: "Run loop",
			bookKey: "pdf:caps",
			importId: "imp-1",
			attachmentAlias: "b1",
			spoilerGuardEnabled: true,
			maxAllowedUnit: 0,
			presetId: "qa_tutor",
			presetPrompt: "",
			model: { provider: "mock-local", modelId: "mock-model" },
		});
		assert.equal(loopResult.status, "done");
		assert.equal(loopResult.text, "Recovered after tight loop timeout.");

		// 2) Script requesting 60s timeout while nested tool hangs -> host maxWallClockMs (500ms) caps it promptly!
		const capStart = Date.now();
		const capResult = await runtime.sendTurn({
			sessionId: session.id,
			turnId: "turn-cap",
			requestId: "req-cap",
			capabilityToken: "cap-cap",
			text: "Run capped slow codemode",
			bookKey: "pdf:caps",
			importId: "imp-1",
			attachmentAlias: "b1",
			spoilerGuardEnabled: true,
			maxAllowedUnit: 0,
			presetId: "qa_tutor",
			presetPrompt: "",
			model: { provider: "mock-local", modelId: "mock-model" },
		});
		assert.equal(capResult.status, "done");
		assert.equal(capResult.text, "Host wall-clock cap enforced!");
		assert.ok(Date.now() - capStart < 5_000, "Host wall-clock cap must trigger far below script's 60s timeout_ms");
		releaseHangingTool?.();

		// 3) In-flight nested tool inside codemode -> explicit Stop cancels immediately via context.signal!
		let signalSecondHang;
		const secondHangStarted = new Promise((resolve) => {
			signalSecondHang = resolve;
		});
		signalHangingToolStarted = signalSecondHang;
		const hangTurn = runtime.sendTurn({
			sessionId: session.id,
			turnId: "turn-hang",
			requestId: "req-hang",
			capabilityToken: "cap-hang",
			text: "Run slow codemode for Stop",
			bookKey: "pdf:caps",
			importId: "imp-1",
			attachmentAlias: "b1",
			spoilerGuardEnabled: true,
			maxAllowedUnit: 0,
			presetId: "qa_tutor",
			presetPrompt: "",
			model: { provider: "mock-local", modelId: "mock-model" },
		});
		await secondHangStarted;
		stopped = true;
		await runtime.stopTurn(session.id, "turn-hang");
		releaseHangingTool?.();
		const hangResult = await hangTurn;
		assert.notEqual(hangResult.status, "done");
		assert.equal(lateCallsAfterStop, 0);

		// 4) Subsequent fresh Send succeeds immediately
		stopped = false;
		const freshResult = await runtime.sendTurn({
			sessionId: session.id,
			turnId: "turn-after-stop",
			requestId: "req-after-stop",
			capabilityToken: "cap-after-stop",
			text: "Ask again",
			bookKey: "pdf:caps",
			importId: "imp-1",
			attachmentAlias: "b1",
			spoilerGuardEnabled: true,
			maxAllowedUnit: 0,
			presetId: "qa_tutor",
			presetPrompt: "",
			model: { provider: "mock-local", modelId: "mock-model" },
		});
		assert.equal(freshResult.status, "done");
		assert.equal(freshResult.text, "Fresh send succeeded cleanly after Stop!");
	} finally {
		await runtime.closeHarness();
		restoreBridge();
	}
});

test("codemode enforces nested-call cap before Durable task admission and returns valid JSON when evidence budget overflows", async () => {
	const capDbPath = join(workDir, "codemode_nested_cap_admission.sqlite");
	const budgetDbPath = join(workDir, "codemode_evidence_budget_json.sqlite");

	// Part A: 25 nested calls in one turn -> at most 24 native calls AND at most 24 Durable child tasks admitted in SQLite.
	let capNativeCalls = 0;
	const restoreCapBridge = installNativeBridgeMock(async ({ method, params }) => {
		if (method === "book_read") {
			capNativeCalls += 1;
			return { unitIndex: params.unitIndex, text: "ok", hasMore: false };
		}
		return {};
	});

	let capFetch = 0;
	let capToolMessage = "";
	const capScript = [
		"const results = [];",
		"for (let i = 0; i < 25; i += 1) {",
		"  results.push(await tools.book_read({ unitIndex: 0 }));",
		"}",
		"return { count: results.length };",
	].join("\n");

	const capRuntime = new StudyEngineRuntime({
		generation: 1,
		openDatabase: async (_gen, mode) => openSqliteWithMode(capDbPath, mode),
		providers: providerConfig,
		codemode: { loadWasm: loadNodeQuickJSWasm },
		customFetch: async (_input, init) => {
			capFetch += 1;
			if (capFetch === 1) {
				return sseToolCalls([{ id: "call_cap25", name: "codemode", argumentsJSON: JSON.stringify({ code: capScript }) }]);
			}
			const parsed = JSON.parse(String(init?.body ?? "{}"));
			capToolMessage = parsed.messages
				.filter((m) => m.role === "tool")
				.map((m) => (typeof m.content === "string" ? m.content : JSON.stringify(m.content)))
				.join("\n");
			return sseText("Summarized within nested call cap.");
		},
	});

	try {
		await capRuntime.openReadOnly();
		const session = await capRuntime.createSession({
			bookKey: "pdf:cap25",
			importId: "imp-1",
			title: "Cap 25",
			spoilerGuardEnabled: true,
			presetId: "qa_tutor",
			model: { provider: "mock-local", modelId: "mock-model" },
		});
		const turn = await capRuntime.sendTurn({
			sessionId: session.id,
			turnId: "turn-cap25",
			requestId: "req-cap25",
			capabilityToken: "cap-cap25",
			text: "Read 25 times",
			bookKey: "pdf:cap25",
			importId: "imp-1",
			attachmentAlias: "b1",
			spoilerGuardEnabled: true,
			maxAllowedUnit: 0,
			presetId: "qa_tutor",
			presetPrompt: "",
			model: { provider: "mock-local", modelId: "mock-model" },
		});
		assert.equal(turn.status, "done");
		assert.equal(capNativeCalls, 24, "Exactly 24 native book_read calls should run before the 25th is blocked");
		assert.ok(
			capToolMessage.includes("nested tool call limit reached (24)"),
			`Expected clear nested call cap error; got: ${capToolMessage}`,
		);

		const probe = new DatabaseSync(capDbPath, { readOnly: true });
		const allTasks = probe
			.prepare("SELECT id, kind, record FROM tasks WHERE conversation_id = ?")
			.all(session.id);
		probe.close();
		const bookReadTasks = allTasks.filter(
			(row) => row.kind !== "agent_turn" && String(row.record).includes('"book_read"'),
		);
		assert.equal(
			bookReadTasks.length,
			24,
			`25th nested call must NOT admit a 25th Durable child task into SQLite; got ${bookReadTasks.length} book_read tasks out of ${allTasks.length} total (${allTasks.map((t) => t.kind).join(", ")})`,
		);
	} finally {
		await capRuntime.closeHarness();
		restoreCapBridge();
	}

	// Part B: Sequential reads crossing 64,000-char evidence budget -> 3rd read returns valid JSON error (never sliced invalid JSON).
	const bigChunk = "A".repeat(25_000);
	const restoreBudgetBridge = installNativeBridgeMock(async ({ method, params }) => {
		if (method === "book_read") {
			return { unitIndex: params.unitIndex, text: bigChunk, hasMore: true };
		}
		return {};
	});

	let budgetFetch = 0;
	let budgetToolMessage = "";
	const budgetScript = [
		"const r1 = JSON.parse(await tools.book_read({ unitIndex: 0 }));",
		"const r2 = JSON.parse(await tools.book_read({ unitIndex: 0 }));",
		"let r3Error = null;",
		"try {",
		"  await tools.book_read({ unitIndex: 0 });",
		"} catch (err) {",
		"  r3Error = JSON.parse(String(err.message || err));",
		"}",
		"return { len1: r1.text.length, len2: r2.text.length, r3Error };",
	].join("\n");

	const budgetRuntime = new StudyEngineRuntime({
		generation: 1,
		openDatabase: async (_gen, mode) => openSqliteWithMode(budgetDbPath, mode),
		providers: providerConfig,
		codemode: { loadWasm: loadNodeQuickJSWasm },
		customFetch: async (_input, init) => {
			budgetFetch += 1;
			if (budgetFetch === 1) {
				return sseToolCalls([{ id: "call_budget", name: "codemode", argumentsJSON: JSON.stringify({ code: budgetScript }) }]);
			}
			const parsed = JSON.parse(String(init?.body ?? "{}"));
			budgetToolMessage = parsed.messages
				.filter((m) => m.role === "tool")
				.map((m) => (typeof m.content === "string" ? m.content : JSON.stringify(m.content)))
				.join("\n");
			return sseText("Handled evidence budget cleanly.");
		},
	});

	try {
		await budgetRuntime.openReadOnly();
		const session = await budgetRuntime.createSession({
			bookKey: "pdf:budget",
			importId: "imp-1",
			title: "Evidence Budget",
			spoilerGuardEnabled: true,
			presetId: "qa_tutor",
			model: { provider: "mock-local", modelId: "mock-model" },
		});
		const turn = await budgetRuntime.sendTurn({
			sessionId: session.id,
			turnId: "turn-budget",
			requestId: "req-budget",
			capabilityToken: "cap-budget",
			text: "Read large chunks",
			bookKey: "pdf:budget",
			importId: "imp-1",
			attachmentAlias: "b1",
			spoilerGuardEnabled: true,
			maxAllowedUnit: 0,
			presetId: "qa_tutor",
			presetPrompt: "",
			model: { provider: "mock-local", modelId: "mock-model" },
		});
		assert.equal(turn.status, "done");
		assert.ok(
			budgetToolMessage.includes('"len1": 25000') || budgetToolMessage.includes('"len1":25000'),
			`Expected first read to succeed with full 25000 chars; got: ${budgetToolMessage}`,
		);
		assert.ok(
			budgetToolMessage.includes('"len2": 25000') || budgetToolMessage.includes('"len2":25000'),
			`Expected second read to succeed with full 25000 chars; got: ${budgetToolMessage}`,
		);
		assert.ok(
			budgetToolMessage.includes("turn_evidence_budget_exceeded"),
			`Expected 3rd read to throw valid JSON turn_evidence_budget_exceeded error; got: ${budgetToolMessage}`,
		);
	} finally {
		await budgetRuntime.closeHarness();
		restoreBudgetBridge();
	}

	// Part C: Mixed turn (12 invalid nested admissions + 12 direct reads + 12 attempted nested reads)
	// must share one 24-call turn budget without undercounting disjoint sets.
	const mixedDbPath = join(workDir, "codemode_mixed_shared_budget.sqlite");
	let mixedNativeCalls = 0;
	const restoreMixedBridge = installNativeBridgeMock(async ({ method, params }) => {
		if (method === "book_read") {
			mixedNativeCalls += 1;
			return { unitIndex: params.unitIndex, text: "direct-ok", hasMore: false };
		}
		return {};
	});

	let mixedFetch = 0;
	let round3ToolMessage = "";
	const invalidNestedScript = [
		"let rejected = 0;",
		"for (let i = 0; i < 12; i += 1) {",
		"  try { await tools.book_read({ unitIndex: -1 }); } catch { rejected += 1; }",
		"}",
		"return { rejected };",
	].join("\n");
	const round3NestedScript = [
		"const rows = [];",
		"for (let i = 0; i < 12; i += 1) {",
		"  rows.push(await tools.book_read({ unitIndex: 0 }));",
		"}",
		"return { rows: rows.length };",
	].join("\n");

	const mixedRuntime = new StudyEngineRuntime({
		generation: 1,
		openDatabase: async (_gen, mode) => openSqliteWithMode(mixedDbPath, mode),
		providers: providerConfig,
		codemode: { loadWasm: loadNodeQuickJSWasm },
		customFetch: async (_input, init) => {
			mixedFetch += 1;
			if (mixedFetch === 1) {
				return sseToolCalls([
					{ id: "call_mixed_cm1", name: "codemode", argumentsJSON: JSON.stringify({ code: invalidNestedScript }) },
				]);
			}
			if (mixedFetch === 2) {
				const directCalls = Array.from({ length: 12 }, (_, idx) => ({
					id: `call_mixed_direct_${idx}`,
					name: "book_read",
					argumentsJSON: JSON.stringify({ unitIndex: 0 }),
				}));
				return sseToolCalls(directCalls);
			}
			if (mixedFetch === 3) {
				return sseToolCalls([
					{ id: "call_mixed_cm2", name: "codemode", argumentsJSON: JSON.stringify({ code: round3NestedScript }) },
				]);
			}
			const parsed = JSON.parse(String(init?.body ?? "{}"));
			round3ToolMessage = parsed.messages
				.filter((m) => m.role === "tool")
				.map((m) => (typeof m.content === "string" ? m.content : JSON.stringify(m.content)))
				.join("\n");
			return sseText("Shared turn budget enforced across invalid nested + direct + nested.");
		},
	});

	try {
		await mixedRuntime.openReadOnly();
		const session = await mixedRuntime.createSession({
			bookKey: "pdf:mixed",
			importId: "imp-1",
			title: "Mixed Shared Budget",
			spoilerGuardEnabled: true,
			presetId: "qa_tutor",
			model: { provider: "mock-local", modelId: "mock-model" },
		});
		const turn = await mixedRuntime.sendTurn({
			sessionId: session.id,
			turnId: "turn-mixed",
			requestId: "req-mixed",
			capabilityToken: "cap-mixed",
			text: "Run mixed direct and nested tool rounds",
			bookKey: "pdf:mixed",
			importId: "imp-1",
			attachmentAlias: "b1",
			spoilerGuardEnabled: true,
			maxAllowedUnit: 0,
			presetId: "qa_tutor",
			presetPrompt: "",
			model: { provider: "mock-local", modelId: "mock-model" },
		});
		assert.equal(turn.status, "done");
		assert.equal(mixedNativeCalls, 12, "Only the 12 direct reads should reach native bridge; round 3 must admit 0 calls");
		assert.ok(
			round3ToolMessage.includes("nested tool call limit reached (24)"),
			`Expected round 3 codemode to hit shared 24-call cap immediately; got: ${round3ToolMessage}`,
		);

		const probe = new DatabaseSync(mixedDbPath, { readOnly: true });
		const allTasks = probe.prepare("SELECT id, kind, record FROM tasks WHERE conversation_id = ?").all(session.id);
		probe.close();
		const nestedBookTasks = allTasks.filter((row) => {
			try {
				const rec = JSON.parse(String(row.record));
				return rec?.input?.kind === "nested" && rec?.input?.call?.name === "book_read";
			} catch {
				return false;
			}
		});
		assert.equal(
			nestedBookTasks.length,
			12,
			`Only the 12 round-1 nested admissions should exist in SQLite; round 3 must admit 0 extra child tasks (got ${nestedBookTasks.length})`,
		);
	} finally {
		await mixedRuntime.closeHarness();
		restoreMixedBridge();
	}
});

test("abrupt crash mid-codemode (committed journal + pending child tool) replays ZERO VM/tool/provider calls on reopen (Fresh Send AND Retry) and purges cleanly", async () => {
	const liveDbPath = join(workDir, "codemode_crash_live.sqlite");
	const crashSnapshotPath = join(workDir, "codemode_crash_snap.sqlite");
	const crashSnapshotRetryPath = join(workDir, "codemode_crash_snap_retry.sqlite");

	let signalSecondCallPending;
	const secondCallPending = new Promise((resolve) => {
		signalSecondCallPending = resolve;
	});
	let releaseSecondCall;
	let readCount = 0;

	const restoreBridge1 = installNativeBridgeMock(async ({ method, params }) => {
		if (method === "book_read") {
			readCount += 1;
			if (readCount === 1) {
				return { unitIndex: params.unitIndex, text: "Step 1 committed text", hasMore: false };
			}
			signalSecondCallPending();
			return new Promise((resolve) => {
				releaseSecondCall = () => resolve({ unitIndex: params.unitIndex, text: "never", hasMore: false });
			});
		}
		return {};
	});

	const script = [
		"const first = await tools.book_read({ unitIndex: 0 });",
		"const second = await tools.book_read({ unitIndex: 0, offsetChars: 10 });",
		"return { first, second };",
	].join("\n");

	const runtime1 = new StudyEngineRuntime({
		generation: 1,
		openDatabase: async (_gen, mode) => openSqliteWithMode(liveDbPath, mode),
		providers: providerConfig,
		codemode: { loadWasm: loadNodeQuickJSWasm },
		customFetch: async () =>
			sseToolCalls([{ id: "call_cm_crash", name: "codemode", argumentsJSON: JSON.stringify({ code: script }) }]),
	});

	let sessionId;
	try {
		await runtime1.openReadOnly();
		const session = await runtime1.createSession({
			bookKey: "pdf:crash-cm",
			importId: "imp-1",
			title: "Crash Mid Codemode",
			spoilerGuardEnabled: true,
			presetId: "qa_tutor",
			model: { provider: "mock-local", modelId: "mock-model" },
		});
		sessionId = session.id;

		const crashingTurn = runtime1
			.sendTurn({
				sessionId,
				turnId: "turn-crash-cm",
				requestId: "req-crash-cm",
				capabilityToken: "cap-crash-cm",
				text: "Run two-step codemode",
				bookKey: "pdf:crash-cm",
				importId: "imp-1",
				attachmentAlias: "b1",
				spoilerGuardEnabled: true,
				maxAllowedUnit: 0,
				presetId: "qa_tutor",
				presetPrompt: "",
				model: { provider: "mock-local", modelId: "mock-model" },
			})
			.catch(() => {});

		await secondCallPending;
		// Snapshot while step 1 is committed in pi.codemode.journal and step 2 child tool is live!
		copySqliteSnapshot(liveDbPath, crashSnapshotPath);
		copySqliteSnapshot(liveDbPath, crashSnapshotRetryPath);
		releaseSecondCall?.();
		await runtime1.closeHarness();
		await crashingTurn;
	} finally {
		restoreBridge1();
	}

	// Verify crash snapshot actually has a committed pi.codemode.journal doc + live tasks!
	{
		const probe = new DatabaseSync(crashSnapshotPath, { readOnly: true });
		const journalDocs = probe
			.prepare("SELECT COUNT(*) AS cnt FROM documents WHERE kind LIKE '%pi.codemode.journal%'")
			.get();
		const liveTasks = probe.prepare("SELECT COUNT(*) AS cnt FROM tasks WHERE status != 'terminal'").get();
		probe.close();
		assert.ok((journalDocs?.cnt ?? 0) >= 1, "Expected committed pi.codemode.journal in crash snapshot");
		assert.ok((liveTasks?.cnt ?? 0) >= 2, "Expected live codemode + nested child tasks in crash snapshot");
	}

	// Branch 1: Reopen in fresh runtime2 -> Fresh Send after recovery (zero Wasm/tool/old provider replay) + explicit purge
	let wasmLoads = 0;
	let toolCallsOnReopen = 0;
	const providerBodies = [];
	const restoreBridge2 = installNativeBridgeMock(async () => {
		toolCallsOnReopen += 1;
		throw new Error("Old codemode child tool must NEVER replay on reopen");
	});

	const runtime2 = new StudyEngineRuntime({
		generation: 2,
		openDatabase: async (_gen, mode) => openSqliteWithMode(crashSnapshotPath, mode),
		providers: providerConfig,
		codemode: {
			loadWasm: async () => {
				wasmLoads += 1;
				return loadNodeQuickJSWasm();
			},
		},
		customFetch: async (_input, init) => {
			providerBodies.push(String(init?.body ?? ""));
			return sseText("Recovered cleanly without replaying old codemode!");
		},
	});

	try {
		const opened = await runtime2.openReadOnly();
		assert.ok(opened.interruptedSessionIds.includes(sessionId));
		assert.equal(wasmLoads, 0, "Read-only open must NOT load QuickJS Wasm");
		assert.equal(toolCallsOnReopen, 0);
		assert.equal(providerBodies.length, 0);

		const recovery = await runtime2.ensureWritableAndRecovered();
		assert.ok(recovery.abortedTasks >= 2, "Recovery barrier must abort both codemode and nested child tasks");
		assert.equal(wasmLoads, 0, "Writable recovery drain must NOT start QuickJS Wasm");
		assert.equal(toolCallsOnReopen, 0, "Writable recovery drain must NOT replay nested child tools");
		assert.equal(providerBodies.length, 0, "Writable recovery drain must NOT call provider");

		const inspected = await runtime2.inspectHarness();
		assert.equal(inspected.submissions.length, 0);
		assert.equal(inspected.tasks.length, 0);

		// Fresh Send after recovery succeeds cleanly
		const fresh = await runtime2.sendTurn({
			sessionId,
			turnId: "turn-fresh-after-cm-crash",
			requestId: "req-fresh-after-cm-crash",
			capabilityToken: "cap-fresh-cm",
			text: "FRESH_AFTER_CODEMODE_CRASH",
			bookKey: "pdf:crash-cm",
			importId: "imp-1",
			attachmentAlias: "b1",
			spoilerGuardEnabled: true,
			maxAllowedUnit: 0,
			presetId: "qa_tutor",
			presetPrompt: "",
			model: { provider: "mock-local", modelId: "mock-model" },
		});
		assert.equal(fresh.status, "done");
		assert.equal(providerBodies.length, 1);
		assert.ok(providerBodies[0].includes("FRESH_AFTER_CODEMODE_CRASH"));
		assert.equal(wasmLoads, 0);
		assert.equal(toolCallsOnReopen, 0);

		// Explicit purge deletes all residual codemode docs & revisions
		await runtime2.deleteSession(sessionId);
		const probe = new DatabaseSync(crashSnapshotPath, { readOnly: true });
		const leftoverCodemodeDocs = probe
			.prepare("SELECT COUNT(*) AS cnt FROM documents WHERE kind LIKE '%codemode%'")
			.get();
		probe.close();
		assert.equal(leftoverCodemodeDocs?.cnt ?? 0, 0);
	} finally {
		await runtime2.closeHarness();
		restoreBridge2();
	}

	// Branch 2: Reopen second crash snapshot copy -> explicit Retry (`continueInterrupted: true`) without replaying old codemode VM or child tools!
	let retryWasmLoads = 0;
	let retryToolCalls = 0;
	const retryProviderBodies = [];
	const restoreBridgeRetry = installNativeBridgeMock(async () => {
		retryToolCalls += 1;
		throw new Error("Old codemode child tool must NEVER replay on Retry");
	});

	const runtimeRetry = new StudyEngineRuntime({
		generation: 3,
		openDatabase: async (_gen, mode) => openSqliteWithMode(crashSnapshotRetryPath, mode),
		providers: providerConfig,
		codemode: {
			loadWasm: async () => {
				retryWasmLoads += 1;
				return loadNodeQuickJSWasm();
			},
		},
		customFetch: async (_input, init) => {
			retryProviderBodies.push(String(init?.body ?? ""));
			return sseText("Retried cleanly after codemode crash!");
		},
	});

	try {
		const opened = await runtimeRetry.openReadOnly();
		assert.ok(opened.interruptedSessionIds.includes(sessionId));
		assert.equal(retryWasmLoads, 0);
		assert.equal(retryToolCalls, 0);
		assert.equal(retryProviderBodies.length, 0);

		const retried = await runtimeRetry.sendTurn({
			sessionId,
			turnId: "turn-retry-after-cm-crash",
			requestId: "req-retry-after-cm-crash",
			capabilityToken: "cap-retry-cm",
			text: "",
			continueInterrupted: true,
			bookKey: "pdf:crash-cm",
			importId: "imp-1",
			attachmentAlias: "b1",
			spoilerGuardEnabled: true,
			maxAllowedUnit: 0,
			presetId: "qa_tutor",
			presetPrompt: "",
			model: { provider: "mock-local", modelId: "mock-model" },
		});
		assert.equal(retried.status, "done");
		assert.equal(retried.text, "Retried cleanly after codemode crash!");
		assert.equal(retryProviderBodies.length, 1, "Explicit Retry must issue exactly one new provider call");
		assert.equal(retryWasmLoads, 0, "Explicit Retry must NOT replay crashed codemode Wasm");
		assert.equal(retryToolCalls, 0, "Explicit Retry must NOT replay crashed codemode child tools");
	} finally {
		await runtimeRetry.closeHarness();
		restoreBridgeRetry();
	}
});

test("schema v2 (v1.5.2 crash snapshot with live placed submission + live tasks) upgrades cleanly to v1.10.0 with zero read-only writes and zero replay", async () => {
	const liveSourcePath = join(workDir, "legacy_v152_crash_live.sqlite");
	const v2DbPath = join(workDir, "legacy_v152_schema_v2.sqlite");

	// Step 1: Produce a real crash snapshot containing a live `placed` submission (non-null request_id)
	// and a live non-terminal `tasks` row, then downgrade its SQLite metadata to exact v1.5.2 schema v2 shape.
	let signalProviderReached;
	const providerReached = new Promise((resolve) => {
		signalProviderReached = resolve;
	});
	let releaseProvider;

	const runtimeSeed = new StudyEngineRuntime({
		generation: 1,
		openDatabase: async (_gen, mode) => openSqliteWithMode(liveSourcePath, mode),
		providers: providerConfig,
		customFetch: async () => {
			signalProviderReached();
			await new Promise((resolve) => {
				releaseProvider = resolve;
			});
			return sseText("never delivered");
		},
	});

	let legacySessionId;
	try {
		await runtimeSeed.openReadOnly();
		const session = await runtimeSeed.createSession({
			bookKey: "epub:legacy-book",
			importId: "imp-legacy",
			title: "Legacy 1.5.2 Session",
			spoilerGuardEnabled: true,
			presetId: "qa_tutor",
			model: { provider: "mock-local", modelId: "mock-model" },
		});
		legacySessionId = session.id;

		const pendingTurn = runtimeSeed
			.sendTurn({
				sessionId: legacySessionId,
				turnId: "turn-legacy-crashed",
				requestId: "req-legacy-crashed",
				capabilityToken: "cap-legacy-crashed",
				text: "OLD_V152_CRASHED_PROMPT_MUST_NOT_REPLAY",
				bookKey: "epub:legacy-book",
				importId: "imp-legacy",
				attachmentAlias: "b1",
				spoilerGuardEnabled: true,
				maxAllowedUnit: 0,
				presetId: "qa_tutor",
				presetPrompt: "",
				model: { provider: "mock-local", modelId: "mock-model" },
			})
			.catch(() => {});

		await providerReached;
		copySqliteSnapshot(liveSourcePath, v2DbPath);
		releaseProvider?.();
		await runtimeSeed.closeHarness();
		await pendingTurn;
	} finally {
		releaseProvider?.();
	}

	// Downgrade the crash snapshot to v1.5.2 schema v2 shape (JSON-quoted indexed strings + durable_schema.version = 2)
	// and verify live tasks + non-null submissions.request_id are genuinely present to exercise full v2 -> v3 migration.
	{
		const raw = new DatabaseSync(v2DbPath);
		raw.exec(`
			UPDATE tasks SET kind = json_quote(kind);
			UPDATE submissions SET request_id = json_quote(request_id) WHERE request_id IS NOT NULL;
			UPDATE documents SET kind = json_quote(kind), key_value = json_quote(key_value);
			UPDATE durable_schema SET version = 2 WHERE singleton = 1;
		`);
		const liveTaskCount = raw.prepare("SELECT COUNT(*) AS cnt FROM tasks WHERE status != 'terminal'").get();
		const placedSubCount = raw
			.prepare("SELECT COUNT(*) AS cnt FROM submissions WHERE request_id IS NOT NULL AND status = 'placed'")
			.get();
		raw.close();
		assert.ok((liveTaskCount?.cnt ?? 0) >= 1, "Expected live tasks row in v2 crash fixture");
		assert.ok((placedSubCount?.cnt ?? 0) >= 1, "Expected placed submission with non-null request_id in v2 crash fixture");
	}

	const providerBodies = [];
	const runtimeUpgraded = new StudyEngineRuntime({
		generation: 2,
		openDatabase: async (_gen, mode) => openSqliteWithMode(v2DbPath, mode),
		providers: providerConfig,
		customFetch: async (_input, init) => {
			providerBodies.push(String(init?.body ?? ""));
			return sseText("Upgraded to 1.10.0!");
		},
	});

	try {
		const opened = await runtimeUpgraded.openReadOnly();
		assert.equal(opened.sessions.length, 1);
		assert.equal(opened.sessions[0].title, "Legacy 1.5.2 Session");
		assert.ok(
			opened.interruptedSessionIds.includes(legacySessionId),
			"Read-only open on schema v2 crash snapshot must detect interrupted session",
		);
		assert.equal(providerBodies.length, 0);

		// Confirm read-only open left durable_schema.version untouched at 2
		{
			const probe = new DatabaseSync(v2DbPath, { readOnly: true });
			const meta = probe.prepare("SELECT version FROM durable_schema WHERE singleton = 1").get();
			probe.close();
			assert.equal(meta?.version, 2, "Read-only open must NOT migrate schema v2 to v3");
		}

		const recovery = await runtimeUpgraded.ensureWritableAndRecovered();
		assert.ok(
			recovery.abortedSubmissions >= 1 || recovery.abortedTasks >= 1,
			"Writable recovery must abort live migrated v2 submission/tasks",
		);
		assert.equal(providerBodies.length, 0, "Writable migration & recovery must issue ZERO provider calls");

		// Confirm writable recovery migrated cleanly to schema v3 and drained all live rows
		{
			const probe = new DatabaseSync(v2DbPath, { readOnly: true });
			const meta = probe.prepare("SELECT version FROM durable_schema WHERE singleton = 1").get();
			probe.close();
			assert.equal(meta?.version, 3, "Writable open must migrate schema v2 to v3");
		}
		const inspected = await runtimeUpgraded.inspectHarness();
		assert.equal(inspected.submissions.length, 0);
		assert.equal(inspected.tasks.length, 0);

		const sent = await runtimeUpgraded.sendTurn({
			sessionId: legacySessionId,
			turnId: "turn-post-upgrade",
			requestId: "req-post-upgrade",
			capabilityToken: "cap-post-upgrade",
			text: "FRESH_POST_V2_UPGRADE_PROMPT",
			bookKey: "epub:legacy-book",
			importId: "imp-legacy",
			attachmentAlias: "b1",
			spoilerGuardEnabled: true,
			maxAllowedUnit: 0,
			presetId: "qa_tutor",
			presetPrompt: "",
			model: { provider: "mock-local", modelId: "mock-model" },
		});
		assert.equal(sent.status, "done");
		assert.equal(sent.text, "Upgraded to 1.10.0!");
		assert.equal(providerBodies.length, 1, "Fresh Send after v2->v3 recovery must issue exactly 1 provider call (no replay)");
		assert.ok(providerBodies[0].includes("FRESH_POST_V2_UPGRADE_PROMPT"));
	} finally {
		await runtimeUpgraded.closeHarness();
	}
});

test.after(() => {
	rmSync(workDir, { recursive: true, force: true });
	rmSync(sessionsModulePath, { force: true });
});
