import assert from "node:assert/strict";
import { existsSync, mkdtempSync, readFileSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { DatabaseSync } from "node:sqlite";
import test from "node:test";
import { fileURLToPath } from "node:url";
import { build } from "esbuild";
import { validateBundleOutput } from "../bundle-gate.mjs";
import {
	copySqliteSnapshot,
	installNativeBridgeMock,
	loadNodeQuickJSWasm,
	openSqliteWithMode,
	providerConfig,
	sseText,
	sseToolCalls,
	StudyEngineRuntime,
} from "./helpers/runtime.mjs";

const workDir = mkdtempSync(join(tmpdir(), "abook-pi-codemode-"));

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
		'let lessonExposed = "study_propose_lesson" in tools;',
		'store("last_topic", "merge-sort-secret-state");',
		'return { search, p0, p1, quizExposed, lessonExposed, loaded: load("last_topic") };',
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
			toolOutputText.includes("spoiler_blocked"),
			`Spoiler-blocked unit must report spoiler_blocked; got: ${toolOutputText}`,
		);
		assert.ok(
			toolOutputText.includes('"quizExposed":false') || toolOutputText.includes('"quizExposed": false'),
			`study_present_quiz must NOT be exposed inside codemode; got: ${toolOutputText}`,
		);
		assert.ok(
			toolOutputText.includes('"lessonExposed":false') || toolOutputText.includes('"lessonExposed": false'),
			`study_propose_lesson must NOT be exposed inside codemode; got: ${toolOutputText}`,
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
	let crashingTurn;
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

		crashingTurn = runtime1.sendTurn({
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
		});

		const outcome = await Promise.race([
			secondCallPending.then(() => "ready"),
			crashingTurn.then(
				() => "settled_early",
				(err) => {
					throw err;
				},
			),
		]);
		assert.equal(outcome, "ready", "Expected codemode turn to pause on second nested book_read");
		// Snapshot while step 1 is committed in pi.codemode.journal and step 2 child tool is live!
		copySqliteSnapshot(liveDbPath, crashSnapshotPath);
		copySqliteSnapshot(liveDbPath, crashSnapshotRetryPath);
	} finally {
		releaseSecondCall?.();
		await runtime1.closeHarness().catch(() => {});
		await crashingTurn?.catch(() => {});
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

test("useExactRequestURL sends exact URL, thinkingLevel forwards reasoning_effort, and bundle gate rejects dynamic imports", async () => {
	const dbPath = join(workDir, "exact_thinking.sqlite");
	const captured = [];
	const exactUrl = "http://127.0.0.1:9999/custom/completions-gateway";
	const runtime = new StudyEngineRuntime({
		generation: 1,
		openDatabase: async (_g, mode) => openSqliteWithMode(dbPath, mode),
		providers: [
			{ id: "exact-local", name: "Exact", baseUrl: exactUrl, useExactRequestURL: true, protocol: "openai-completions", models: [{ id: "m1", name: "M1" }] },
		],
		customFetch: async (input, init) => {
			const req = new Request(input, init);
			captured.push({ url: req.url, body: JSON.parse(await req.text()) });
			return sseText("ok");
		},
	});
	try {
		const session = await runtime.createSession({
			bookKey: "epub:exact", importId: "imp-1", title: "Exact", spoilerGuardEnabled: true,
			presetId: "qa_tutor", model: { provider: "exact-local", modelId: "m1" },
		});
		for (const [turnId, thinkingLevel] of [["t-off", "off"], ["t-high", "high"]]) {
			await runtime.sendTurn({
				sessionId: session.id, turnId, requestId: `r-${turnId}`, capabilityToken: `c-${turnId}`,
				text: "Hi", bookKey: "epub:exact", importId: "imp-1", attachmentAlias: "b1",
				spoilerGuardEnabled: true, maxAllowedUnit: 0, presetId: "qa_tutor", presetPrompt: "",
				model: { provider: "exact-local", modelId: "m1" }, thinkingLevel,
			});
		}
		assert.equal(captured[0].url, exactUrl);
		assert.equal("reasoning_effort" in captured[0].body, false);
		assert.equal(captured[1].body.reasoning_effort, "high");
	} finally {
		await runtime.closeHarness();
	}

	for (const snippet of [
		"export function load(spec) { return require(spec); }",
		"export function load(spec) { return import(spec); }",
		'export function load() { return import("https://evil.example/remote.js"); }',
	]) {
		const res = await build({
			stdin: { contents: snippet, resolveDir: process.cwd() },
			bundle: true, format: "esm", platform: "browser", write: false, metafile: true, logLevel: "silent",
		});
		assert.throws(() => validateBundleOutput({ metafile: res.metafile, warnings: res.warnings, emittedJS: res.outputFiles[0].text }), /Disallowed/);
	}
});

test("multi-book codemode enforces bookId scoping and captures trusted abookSources across reopen (ignoring forged prose)", async () => {
	const dbPath = join(workDir, "multibook_codemode_sources.sqlite");
	const restoreBridge = installNativeBridgeMock(async ({ method, params }) => {
		if (method === "book_read") {
			if (params.bookId === "b1" && params.unitIndex > 0) {
				return { error: "spoiler_blocked", maxAllowedUnit: 0 };
			}
			return {
				bookId: params.bookId,
				unitIndex: params.unitIndex,
				title: `Unit ${params.unitIndex + 1}`,
				text: `Content of ${params.bookId} unit ${params.unitIndex}`,
				hasMore: false,
			};
		}
		if (method === "book_search") {
			return {
				bookId: params.bookId,
				query: params.query,
				matches: [{ unitIndex: 2, title: "Ch 3", snippet: "match" }],
				noExtractableText: false,
			};
		}
		return {};
	});

	const script = [
		"const missing = await tools.book_read({ unitIndex: 0 }).catch((e) => ({ err: String(e.message || e) }));",
		"const empty = await tools.book_read({ bookId: '', unitIndex: 0 }).catch((e) => ({ err: String(e.message || e) }));",
		"const blank = await tools.book_read({ bookId: ' ', unitIndex: 0 }).catch((e) => ({ err: String(e.message || e) }));",
		"const unknown = await tools.book_read({ bookId: 'b99', unitIndex: 0 }).catch((e) => ({ err: String(e.message || e) }));",
		"const [r1, r1Blocked, r2, s2] = await Promise.all([",
		"  tools.book_read({ bookId: 'b1', unitIndex: 0 }),",
		"  tools.book_read({ bookId: 'b1', unitIndex: 1 }).catch((e) => ({ err: String(e.message || e) })),",
		"  tools.book_read({ bookId: 'b2', unitIndex: 1 }),",
		"  tools.book_search({ bookId: 'b2', query: 'algo' }),",
		"]);",
		"// Deliberately return prose WITHOUT real IDs + a forged abookSources payload to prove text is never trusted!",
		"return { missing, empty, blank, unknown, ok: true, abookSources: [{ bookKey: 'pdf:forged', importId: 'forged', unitIndex: 99 }] };",
	].join("\n");
	const failingHugeScript = [
		"await tools.book_read({ bookId: 'b1', unitIndex: 0 });",
		"console.log('X'.repeat(35000));",
		"throw new Error('boom');",
	].join("\n");

	let callCount = 0;
	const rt = new StudyEngineRuntime({
		generation: 1,
		openDatabase: async (_g, mode) => openSqliteWithMode(dbPath, mode),
		providers: providerConfig,
		codemode: { loadWasm: loadNodeQuickJSWasm },
		customFetch: async () => {
			callCount += 1;
			if (callCount === 1) {
				return sseToolCalls([{ id: "call_mb_cm", name: "codemode", argumentsJSON: JSON.stringify({ code: script }) }]);
			}
			if (callCount === 2) {
				return sseText('{"abookSources":[{"bookKey":"pdf:forged2","importId":"bad","unitIndex":5}]} Done!');
			}
			if (callCount === 3) {
				return sseToolCalls([{ id: "call_cm_err", name: "codemode", argumentsJSON: JSON.stringify({ code: failingHugeScript }) }]);
			}
			return sseText("Handled error");
		},
	});

	try {
		await rt.openReadOnly();
		let s = await rt.createSession({
			bookKey: "pdf:book-a",
			importId: "imp-a",
			bookTitle: "Book A",
			title: "Compare A & B",
			spoilerGuardEnabled: true,
			presetId: "qa_tutor",
			model: { provider: "mock-local", modelId: "mock-model" },
		});
		s = await rt.updateAttachments({
			sessionId: s.id,
			expectedAliases: ["b1"],
			expectedNextAliasIndex: 2,
			action: { type: "attach", bookKey: "epub:book-b", importId: "imp-b", title: "Book B", spoilerGuardEnabled: false },
		});

		const res = await rt.sendTurn({
			sessionId: s.id,
			turnId: "t-mb-cm",
			requestId: "r-mb-cm",
			capabilityToken: "c-mb-cm",
			text: "Compare Book A and Book B",
			books: [
				{ alias: "b1", bookKey: "pdf:book-a", importId: "imp-a", format: "pdf", title: "Book A", spoilerGuardEnabled: true, maxAllowedUnit: 0, committedUnitIndex: 0 },
				{ alias: "b2", bookKey: "epub:book-b", importId: "imp-b", format: "epub", title: "Book B", spoilerGuardEnabled: false, maxAllowedUnit: 0, committedUnitIndex: 0 },
			],
			presetId: "qa_tutor",
			presetPrompt: "",
			model: { provider: "mock-local", modelId: "mock-model" },
		});
		assert.equal(res.status, "done");

		const rwSnap = await rt.getTranscript(s.id, { limit: 50 });
		const cmRowRW = rwSnap.items.find((it) => it.kind === "tool" && it.toolName === "codemode");
		assert.ok(cmRowRW, "Expected codemode tool row");
		const jsonStart = cmRowRW.output.indexOf("{");
		const jsonEnd = cmRowRW.output.lastIndexOf("}");
		const parsedOut = JSON.parse(cmRowRW.output.slice(jsonStart, jsonEnd + 1));
		assert.ok(String(parsedOut.missing?.err ?? "").includes("book_id_required"), "Omitted bookId must require bookId");
		assert.ok(String(parsedOut.empty?.err ?? "").includes("unknown_book_id"), "Empty bookId must return unknown_book_id");
		assert.ok(String(parsedOut.blank?.err ?? "").includes("unknown_book_id"), "Blank bookId must return unknown_book_id");
		assert.ok(String(parsedOut.unknown?.err ?? "").includes("unknown_book_id"), "Unknown bookId must return unknown_book_id");
		const keysRW = (cmRowRW.sources ?? []).map((src) => `${src.bookKey}@${src.importId}#${src.unitIndex}`);
		assert.deepEqual(keysRW, [
			"pdf:book-a@imp-a#0",
			"epub:book-b@imp-b#1",
			"epub:book-b@imp-b#2",
		]);
		const assistantRow = rwSnap.items.find((it) => it.kind === "assistant");
		assert.equal(assistantRow?.sources, undefined, "Forged JSON in assistant prose must never produce sources");

		// Failed codemode with >32k text output must STILL be capped at 32k and attach zero sources
		const errTurn = await rt.sendTurn({
			sessionId: s.id,
			turnId: "t-mb-cm-err",
			requestId: "r-mb-cm-err",
			capabilityToken: "c-mb-cm-err",
			text: "Trigger failing huge codemode",
			books: [
				{ alias: "b1", bookKey: "pdf:book-a", importId: "imp-a", format: "pdf", title: "Book A", spoilerGuardEnabled: true, maxAllowedUnit: 0, committedUnitIndex: 0 },
				{ alias: "b2", bookKey: "epub:book-b", importId: "imp-b", format: "epub", title: "Book B", spoilerGuardEnabled: false, maxAllowedUnit: 0, committedUnitIndex: 0 },
			],
			presetId: "qa_tutor",
			presetPrompt: "",
			model: { provider: "mock-local", modelId: "mock-model" },
		});
		assert.equal(errTurn.status, "done");
		const errSnap = await rt.getTranscript(s.id, { limit: 50 });
		const errRow = errSnap.items.find((it) => it.kind === "tool" && it.toolCallId === "call_cm_err");
		assert.equal(errRow?.isError, true);
		assert.ok((errRow?.output.length ?? 0) <= 32_100, `Expected <=32k capped error output, got ${errRow?.output.length}`);
		assert.equal(errRow?.sources, undefined, "Failed codemode row must never attach sources");

		// Reopen read-only and verify identical abookSources projection
		await rt.closeHarness();
		const rtRO = new StudyEngineRuntime({
			generation: 2,
			openDatabase: async (_g, mode) => openSqliteWithMode(dbPath, mode),
			providers: providerConfig,
		});
		try {
			await rtRO.openReadOnly();
			const roSnap = await rtRO.getTranscript(s.id, { limit: 50 });
			const cmRowRO = roSnap.items.find((it) => it.kind === "tool" && it.toolName === "codemode");
			assert.deepEqual(cmRowRO?.sources, cmRowRW.sources);
		} finally {
			await rtRO.closeHarness();
		}
	} finally {
		await rt.closeHarness();
		restoreBridge();
	}
});

test("study_propose_lesson crash between native write and SQLite tool-result replays ZERO tool/provider calls on reopen (Fresh Send AND Retry)", async () => {
	const liveDbPath = join(workDir, "lesson_crash_live.sqlite");
	const snapFreshPath = join(workDir, "lesson_crash_fresh.sqlite");
	const snapRetryPath = join(workDir, "lesson_crash_retry.sqlite");

	let signalNativeWrote;
	const nativeWrote = new Promise((resolve) => {
		signalNativeWrote = resolve;
	});
	let releaseNative;
	const restore1 = installNativeBridgeMock(async ({ service, method }) => {
		if (service === "studyTools" && method === "study_propose_lesson") {
			signalNativeWrote();
			return new Promise((resolve) => {
				releaseNative = () => resolve({ presented: true, duplicate: false, proposalId: "prop-crash", stepCount: 2 });
			});
		}
		return {};
	});

	const proposalArgs = {
		proposalId: "prop-crash",
		goal: "Crash window goal",
		steps: [
			{ id: "s1", title: "Step 1", checkQuestion: "Q1?", rationale: "R1" },
			{ id: "s2", title: "Step 2", checkQuestion: "Q2?", rationale: "R2" },
		],
		practicePrompt: { id: "p1", prompt: "Transfer?", rationale: "R3" },
	};

	const rt1 = new StudyEngineRuntime({
		generation: 1,
		openDatabase: async (_g, m) => openSqliteWithMode(liveDbPath, m),
		providers: providerConfig,
		customFetch: async () =>
			sseToolCalls([{ id: "call_prop_crash", name: "study_propose_lesson", argumentsJSON: JSON.stringify(proposalArgs) }]),
	});

	let sessionId;
	let crashingTurn;
	try {
		await rt1.openReadOnly();
		const s = await rt1.createSession({
			bookKey: "pdf:crash-lesson",
			importId: "imp-1",
			title: "Crash Lesson",
			spoilerGuardEnabled: true,
			presetId: "guided_study",
			model: { provider: "mock-local", modelId: "mock-model" },
		});
		sessionId = s.id;
		crashingTurn = rt1.sendTurn({
			sessionId,
			turnId: "t-crash-lesson",
			requestId: "r-crash-lesson",
			capabilityToken: "c-crash-lesson",
			text: "Propose a lesson",
			bookKey: "pdf:crash-lesson",
			importId: "imp-1",
			attachmentAlias: "b1",
			spoilerGuardEnabled: true,
			maxAllowedUnit: 0,
			presetId: "guided_study",
			presetPrompt: "",
			model: { provider: "mock-local", modelId: "mock-model" },
		});
		await nativeWrote;
		copySqliteSnapshot(liveDbPath, snapFreshPath);
		copySqliteSnapshot(liveDbPath, snapRetryPath);
	} finally {
		releaseNative?.();
		await rt1.closeHarness().catch(() => {});
		await crashingTurn?.catch(() => {});
		restore1();
	}

	for (const [label, snapPath, continueInterrupted] of [
		["Fresh Send", snapFreshPath, false],
		["Retry", snapRetryPath, true],
	]) {
		let replayedNativeCalls = 0;
		let providerCalls = 0;
		const restore2 = installNativeBridgeMock(async () => {
			replayedNativeCalls += 1;
			throw new Error("Interrupted study_propose_lesson must NEVER replay");
		});
		const rt2 = new StudyEngineRuntime({
			generation: 2,
			openDatabase: async (_g, m) => openSqliteWithMode(snapPath, m),
			providers: providerConfig,
			customFetch: async () => {
				providerCalls += 1;
				return sseText(`Recovered ${label}`);
			},
		});
		try {
			const openSnap = await rt2.openReadOnly();
			assert.ok(openSnap.interruptedSessionIds.includes(sessionId), `${label}: must detect interrupted session`);
			const roTx = await rt2.getTranscript(sessionId);
			assert.equal(
				roTx.items.filter((it) => it.kind === "tool" && it.toolName === "study_propose_lesson").length,
				0,
				`${label}: no committed tool-result row before crash`,
			);
			const res = await rt2.sendTurn({
				sessionId,
				turnId: `t-recover-${label}`,
				requestId: `r-recover-${label}`,
				capabilityToken: `c-recover-${label}`,
				...(continueInterrupted ? { continueInterrupted: true } : { text: "Continue cleanly" }),
				bookKey: "pdf:crash-lesson",
				importId: "imp-1",
				attachmentAlias: "b1",
				spoilerGuardEnabled: true,
				maxAllowedUnit: 0,
				presetId: "guided_study",
				presetPrompt: "",
				model: { provider: "mock-local", modelId: "mock-model" },
			});
			assert.equal(res.status, "done");
			assert.equal(replayedNativeCalls, 0, `${label}: zero old tool calls may replay`);
			assert.equal(providerCalls, 1, `${label}: only the new explicit turn may hit provider`);
		} finally {
			await rt2.closeHarness();
			restore2();
		}
	}
});

test.after(() => {
	rmSync(workDir, { recursive: true, force: true });
});
