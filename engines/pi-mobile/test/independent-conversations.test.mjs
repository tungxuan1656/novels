import assert from "node:assert/strict";
import { existsSync, mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { DatabaseSync } from "node:sqlite";
import test from "node:test";
import { fileURLToPath } from "node:url";
import { build } from "esbuild";
import { openNodeSqliteDatabase } from "@earendil-works/pi-durable/storage/sqlite/node";

const workDir = mkdtempSync(join(tmpdir(), "abook-pi-4a-"));
const sessionsModulePath = fileURLToPath(new URL("../dist/.test-4a-sessions.mjs", import.meta.url));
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

function sseText(text) {
	const chunks = [
		`data: ${JSON.stringify({
			id: "chatcmpl-4a",
			object: "chat.completion.chunk",
			created: 1700000000,
			model: "mock-model",
			choices: [{ index: 0, delta: { role: "assistant", content: text }, finish_reason: null }],
		})}\n\n`,
		`data: ${JSON.stringify({
			id: "chatcmpl-4a",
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
			id: "chatcmpl-4a-tool",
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
			id: "chatcmpl-4a-tool",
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

test("legacy session without attachments normalizes to b1/next=2 read-only without writes, and CAS updateAttachment prevents ABA/alias reuse", async () => {
	const dbPath = join(workDir, "legacy_and_cas.sqlite");

	// Seed a session, then strip `attachments` & `nextAttachmentAliasIndex` from SQLite to simulate a pre-4a session.
	let legacyId;
	{
		const rt1 = new StudyEngineRuntime({
			generation: 1,
			openDatabase: async (_g, m) => openSqliteWithMode(dbPath, m),
			providers: providerConfig,
		});
		await rt1.openReadOnly();
		const created = await rt1.createSession({
			bookKey: "epub:old-book",
			importId: "imp-old",
			bookTitle: "Old Title",
			title: "Legacy Chat",
			spoilerGuardEnabled: true,
			presetId: "qa_tutor",
			model: { provider: "mock-local", modelId: "mock-model" },
		});
		legacyId = created.id;
		await rt1.closeHarness();
	}

	// Rewrite document_revisions so the stored session literally lacks `attachments` and `nextAttachmentAliasIndex`.
	{
		const raw = new DatabaseSync(dbPath);
		const doc = raw
			.prepare("SELECT id FROM documents WHERE kind = 'abook.study_sessions' AND retired_at IS NULL LIMIT 1")
			.get();
		const legacyPayload = JSON.stringify({
			sessions: [
				{
					id: legacyId,
					bookKey: "epub:old-book",
					importId: "imp-old",
					title: "Legacy Chat",
					createdAt: 1700000000000,
					spoilerGuardEnabled: false,
					presetId: "qa_tutor",
					model: { provider: "mock-local", modelId: "mock-model" },
					interruptedTurn: null,
				},
			],
			pendingPurges: [],
		});
		raw.prepare("DELETE FROM document_revisions WHERE document_id = ?").run(doc.id);
		raw
			.prepare("INSERT INTO document_revisions (document_id, seq, version, kind, content) VALUES (?, 1, 1, 'base', ?)")
			.run(doc.id, legacyPayload);
		raw.close();
	}

	const rt2 = new StudyEngineRuntime({
		generation: 2,
		openDatabase: async (_g, m) => openSqliteWithMode(dbPath, m),
		providers: providerConfig,
	});
	try {
		const opened = await rt2.openReadOnly();
		assert.equal(opened.sessions.length, 1);
		assert.equal(opened.sessions[0].attachments.length, 1);
		assert.equal(opened.sessions[0].attachments[0].alias, "b1");
		assert.equal(opened.sessions[0].attachments[0].bookKey, "epub:old-book");
		assert.equal(opened.sessions[0].attachments[0].title, "");
		assert.equal(opened.sessions[0].attachments[0].spoilerGuardEnabled, false);
		assert.equal(opened.sessions[0].nextAttachmentAliasIndex, 2);

		// Create standalone 0-book session -> starts at attachments: [], nextAttachmentAliasIndex: 1
		const standalone = await rt2.createSession({
			title: "Standalone Chat",
			presetId: "qa_tutor",
			model: { provider: "mock-local", modelId: "mock-model" },
		});
		assert.deepEqual(standalone.attachments, []);
		assert.equal(standalone.nextAttachmentAliasIndex, 1);
		assert.equal(standalone.bookKey, "");

		// Attach book -> mints b1, next=2
		const attached1 = await rt2.updateAttachment({
			sessionId: standalone.id,
			expectedAlias: null,
			expectedNextAliasIndex: 1,
			attachment: {
				bookKey: "pdf:algo",
				importId: "imp-1",
				title: "Algorithms",
				spoilerGuardEnabled: true,
			},
		});
		assert.equal(attached1.attachments[0].alias, "b1");
		assert.equal(attached1.nextAttachmentAliasIndex, 2);

		// Detach -> empty attachments, next stays 2 (never lowers!)
		const detached = await rt2.updateAttachment({
			sessionId: standalone.id,
			expectedAlias: "b1",
			expectedNextAliasIndex: 2,
			attachment: null,
		});
		assert.deepEqual(detached.attachments, []);
		assert.equal(detached.nextAttachmentAliasIndex, 2);

		// Stale ABA attempt (thinking it is still initial empty next=1) MUST fail!
		await assert.rejects(
			() =>
				rt2.updateAttachment({
					sessionId: standalone.id,
					expectedAlias: null,
					expectedNextAliasIndex: 1,
					attachment: {
						bookKey: "pdf:other",
						importId: "imp-2",
						title: "Other",
						spoilerGuardEnabled: true,
					},
				}),
			/Attachment state changed concurrently/,
		);

		// Valid re-attach -> mints b2 (never reuses b1!), next=3
		const attached2 = await rt2.updateAttachment({
			sessionId: standalone.id,
			expectedAlias: null,
			expectedNextAliasIndex: 2,
			attachment: {
				bookKey: "pdf:algo",
				importId: "imp-2",
				title: "Algorithms 2nd Ed",
				spoilerGuardEnabled: true,
			},
		});
		assert.equal(attached2.attachments[0].alias, "b2");
		assert.equal(attached2.nextAttachmentAliasIndex, 3);
	} finally {
		await rt2.closeHarness();
	}
});

test("0-book turn excludes book tools & codemode, rejects mismatched book context, and 1-book turn injects committed reading position", async () => {
	const dbPath = join(workDir, "zero_and_one_book_turns.sqlite");
	const requests = [];

	const rt = new StudyEngineRuntime({
		generation: 1,
		openDatabase: async (_g, m) => openSqliteWithMode(dbPath, m),
		providers: providerConfig,
		customFetch: async (_url, init) => {
			requests.push(JSON.parse(String(init?.body ?? "{}")));
			return sseText("OK");
		},
	});

	try {
		await rt.openReadOnly();
		const zeroBook = await rt.createSession({
			title: "Free Chat",
			presetId: "qa_tutor",
			model: { provider: "mock-local", modelId: "mock-model" },
		});

		// Reject supplying book context to a 0-book conversation
		await assert.rejects(
			() =>
				rt.sendTurn({
					sessionId: zeroBook.id,
					turnId: "t-bad-1",
					requestId: "r-bad-1",
					capabilityToken: "c-bad-1",
					text: "Should fail",
					bookKey: "pdf:algo",
					importId: "imp-1",
					spoilerGuardEnabled: true,
					maxAllowedUnit: 0,
					presetId: "qa_tutor",
					presetPrompt: "",
					model: { provider: "mock-local", modelId: "mock-model" },
				}),
			/no attached book/,
		);

		// Valid 0-book turn -> ONLY study_present_quiz offered in provider tools!
		const zeroRes = await rt.sendTurn({
			sessionId: zeroBook.id,
			turnId: "t-zero-1",
			requestId: "r-zero-1",
			capabilityToken: "c-zero-1",
			text: "Explain recursion",
			bookKey: null,
			importId: null,
			spoilerGuardEnabled: true,
			maxAllowedUnit: 0,
			presetId: "qa_tutor",
			presetPrompt: "",
			model: { provider: "mock-local", modelId: "mock-model" },
		});
		assert.equal(zeroRes.status, "done");
		assert.equal(requests.length, 1);
		const zeroToolNames = (requests[0].tools ?? []).map((t) => t.function?.name).sort();
		assert.deepEqual(zeroToolNames, ["study_present_quiz"]);

		// Attach a book -> 1-book turn with Spoiler Guard OFF still injects committed reading position
		const attached = await rt.updateAttachment({
			sessionId: zeroBook.id,
			expectedAlias: null,
			expectedNextAliasIndex: 1,
			attachment: {
				bookKey: "epub:algo",
				importId: "imp-algo",
				title: "Algorithms",
				spoilerGuardEnabled: false,
			},
		});

		// Reject omitting book context on an attached conversation
		await assert.rejects(
			() =>
				rt.sendTurn({
					sessionId: zeroBook.id,
					turnId: "t-bad-2",
					requestId: "r-bad-2",
					capabilityToken: "c-bad-2",
					text: "Should fail",
					bookKey: null,
					importId: null,
					spoilerGuardEnabled: false,
					maxAllowedUnit: 3,
					presetId: "qa_tutor",
					presetPrompt: "",
					model: { provider: "mock-local", modelId: "mock-model" },
				}),
			/book revision changed/,
		);

		// Reject omitting attachmentAlias on an attached conversation (cannot bypass alias CAS)
		await assert.rejects(
			() =>
				rt.sendTurn({
					sessionId: zeroBook.id,
					turnId: "t-bad-alias-missing",
					requestId: "r-bad-alias-missing",
					capabilityToken: "c-bad-alias-missing",
					text: "Should fail without alias",
					bookKey: "epub:algo",
					importId: "imp-algo",
					spoilerGuardEnabled: false,
					maxAllowedUnit: 3,
					presetId: "qa_tutor",
					presetPrompt: "",
					model: { provider: "mock-local", modelId: "mock-model" },
				}),
			/alias mismatch/,
		);
		assert.equal(requests.length, 1, "Alias-less attached Send must never hit provider");

		const oneRes = await rt.sendTurn({
			sessionId: zeroBook.id,
			turnId: "t-one-1",
			requestId: "r-one-1",
			capabilityToken: "c-one-1",
			text: "Tóm tắt chương này",
			bookKey: "epub:algo",
			importId: "imp-algo",
			attachmentAlias: attached.attachments[0].alias,
			bookFormat: "epub",
			committedUnitIndex: 3,
			spoilerGuardEnabled: false,
			maxAllowedUnit: 3,
			presetId: "qa_tutor",
			presetPrompt: "",
			model: { provider: "mock-local", modelId: "mock-model" },
		});
		assert.equal(oneRes.status, "done");
		assert.equal(requests.length, 2);
		const oneToolNames = (requests[1].tools ?? []).map((t) => t.function?.name).sort();
		assert.deepEqual(oneToolNames, ["book_outline", "book_read", "book_search", "codemode", "study_present_quiz"]);
		const systemMsg = requests[1].messages.find((m) => m.role === "system" || m.role === "developer");
		const systemText = typeof systemMsg?.content === "string" ? systemMsg.content : JSON.stringify(systemMsg?.content ?? "");
		assert.ok(
			systemText.includes("Chương 4 (unitIndex = 3)"),
			`Expected committed EPUB position in system prompt; got: ${systemText}`,
		);
		assert.ok(systemText.includes("Spoiler Guard is OFF"));
	} finally {
		await rt.closeHarness();
	}
});

test("deferred pending purge survives restart and flushes by ID without affecting live sessions", async () => {
	const dbPath = join(workDir, "deferred_purge.sqlite");
	let liveId;
	let deletedId;

	const rt1 = new StudyEngineRuntime({
		generation: 1,
		openDatabase: async (_g, m) => openSqliteWithMode(dbPath, m),
		providers: providerConfig,
		customFetch: async () => sseText("Saved reply"),
	});
	try {
		await rt1.openReadOnly();
		const s1 = await rt1.createSession({
			title: "Keep Me",
			presetId: "qa_tutor",
			model: { provider: "mock-local", modelId: "mock-model" },
		});
		const s2 = await rt1.createSession({
			bookKey: "epub:secret-book",
			importId: "imp-secret",
			bookTitle: "Secret Book",
			title: "Delete Me",
			presetId: "qa_tutor",
			model: { provider: "mock-local", modelId: "mock-model" },
		});
		liveId = s1.id;
		deletedId = s2.id;

		// Defer clearing pendingPurges (simulating Swift sidecar/snapshot step failing before confirmPurged)
		const delRes = await rt1.deleteSession(deletedId, { deferClearPending: true });
		assert.deepEqual(delRes.purgedSessionIds, [deletedId]);
	} finally {
		await rt1.closeHarness();
	}

	// Verify the persisted tombstone is ID-only and does NOT retain bookKey
	const inspectDb = new DatabaseSync(dbPath, { readOnly: true });
	try {
		const rows = inspectDb
			.prepare("SELECT content FROM document_revisions")
			.all();
		const combined = rows.map((r) => String(r.content ?? "")).join("\n");
		assert.ok(combined.includes(`"sessionId":${deletedId}`), "Expected pendingPurges tombstone for deletedId");
		assert.ok(!combined.includes(`"sessionId":${deletedId},"bookKey"`), "New pendingPurges tombstone must be ID-only");
	} finally {
		inspectDb.close();
	}

	// Reopen in fresh runtime: pendingPurgeIds STILL reports deletedId so Swift can retry sidecar/snapshot cleanup!
	const rt2 = new StudyEngineRuntime({
		generation: 2,
		openDatabase: async (_g, m) => openSqliteWithMode(dbPath, m),
		providers: providerConfig,
	});
	try {
		const opened = await rt2.openReadOnly();
		assert.deepEqual(
			opened.sessions.map((s) => s.id),
			[liveId],
		);
		assert.deepEqual(opened.pendingPurgeIds, [deletedId]);

		const flushed = await rt2.flushPendingPurges({ deferClearPending: true });
		assert.deepEqual(flushed.purgedSessionIds, [deletedId]);
		await rt2.confirmPurged(flushed.purgedSessionIds);

		await rt2.closeHarness();
		const reopened = await rt2.openReadOnly();
		assert.deepEqual(reopened.pendingPurgeIds, []);
		assert.deepEqual(
			reopened.sessions.map((s) => s.id),
			[liveId],
		);
	} finally {
		await rt2.closeHarness();
	}
});

test("transcript pagination returns identical ascending order on read-only & writable paths and resolves legacy quizId across page boundary", async () => {
	const dbPath = join(workDir, "pagination_and_quiz.sqlite");
	const restoreBridge = installNativeBridgeMock(async ({ service, method }) => {
		if (service === "studyTools" && method === "study_present_quiz") {
			// Simulate a legacy tool result WITHOUT `quizId` in its JSON output
			return { presented: true, count: 1, duplicate: false };
		}
		return {};
	});

	let fetchStep = 0;
	let sessionId;
	const rt1 = new StudyEngineRuntime({
		generation: 1,
		openDatabase: async (_g, m) => openSqliteWithMode(dbPath, m),
		providers: providerConfig,
		customFetch: async () => {
			fetchStep += 1;
			if (fetchStep === 1) {
				return sseToolCalls([
					{
						id: "call_quiz_1",
						name: "study_present_quiz",
						argumentsJSON: JSON.stringify({
							quizId: "  quiz-cross-page  ",
							questions: [
								{
									id: "q1",
									question: "2+2?",
									options: ["3", "4"],
									correctIndex: 1,
									explanation: "Math",
								},
							],
						}),
					},
				]);
			}
			return sseText(`Reply #${fetchStep}`);
		},
	});

	try {
		await rt1.openReadOnly();
		const session = await rt1.createSession({
			title: "Paginated Quiz",
			presetId: "mcq_quiz",
			model: { provider: "mock-local", modelId: "mock-model" },
		});
		sessionId = session.id;

		// Turn 1 produces: user, assistant(toolCall), tool-result(quiz), assistant(Reply #2) = 4 entries
		await rt1.sendTurn({
			sessionId,
			turnId: "t-p1",
			requestId: "r-p1",
			capabilityToken: "c-p1",
			text: "Quiz me",
			bookKey: null,
			importId: null,
			spoilerGuardEnabled: true,
			maxAllowedUnit: 0,
			presetId: "mcq_quiz",
			presetPrompt: "",
			model: { provider: "mock-local", modelId: "mock-model" },
		});

		// Turn 2 produces: user, assistant(Reply #3) = 2 more entries (6 total)
		await rt1.sendTurn({
			sessionId,
			turnId: "t-p2",
			requestId: "r-p2",
			capabilityToken: "c-p2",
			text: "Follow up",
			bookKey: null,
			importId: null,
			spoilerGuardEnabled: true,
			maxAllowedUnit: 0,
			presetId: "qa_tutor",
			presetPrompt: "",
			model: { provider: "mock-local", modelId: "mock-model" },
		});

		// Strip `quizId` from the persisted tool-result entry in SQLite to simulate a genuine pre-4a transcript!
		await rt1.closeHarness();
		{
			const raw = new DatabaseSync(dbPath);
			const rows = raw.prepare("SELECT id, record FROM entries WHERE conversation_id = ?").all(sessionId);
			for (const row of rows) {
				const parsed = JSON.parse(row.record);
				if (parsed.kind === "pi.tool-result" && parsed.model?.[0]?.toolName === "study_present_quiz") {
					parsed.model[0].content = [{ type: "text", text: JSON.stringify({ presented: true, count: 1, duplicate: false }) }];
					raw.prepare("UPDATE entries SET record = ? WHERE id = ?").run(JSON.stringify(parsed), row.id);
				}
			}
			raw.close();
		}

		// Check pagination with limit = 4 (splits right BETWEEN assistant(toolCall) on page 2 and tool-result(quiz) on page 1!)
		const rtReadOnly = new StudyEngineRuntime({
			generation: 2,
			openDatabase: async (_g, m) => openSqliteWithMode(dbPath, m),
			providers: providerConfig,
		});
		try {
			await rtReadOnly.openReadOnly();
			const roPage1 = await rtReadOnly.getTranscript(sessionId, { limit: 4 });
			assert.equal(roPage1.hasMoreOlder, true);
			assert.equal(roPage1.items.length, 4);
			// Ascending order check
			for (let i = 1; i < roPage1.items.length; i += 1) {
				assert.ok(roPage1.items[i].entryId > roPage1.items[i - 1].entryId);
			}
			const quizToolRowRO = roPage1.items.find((it) => it.kind === "tool" && it.toolName === "study_present_quiz");
			assert.equal(quizToolRowRO?.quizId, "quiz-cross-page", "Read-only must resolve legacy quizId across page boundary");
			assert.equal(quizToolRowRO?.quizPresented, true);

			const roPage2 = await rtReadOnly.getTranscript(sessionId, {
				limit: 4,
				beforeEntryId: roPage1.oldestEntryId,
			});
			assert.equal(roPage2.hasMoreOlder, false);
			assert.ok(roPage2.items.length >= 2);

			// Now upgrade to writable and verify EXACT parity with read-only!
			await rtReadOnly.ensureWritableAndRecovered();
			const rwPage1 = await rtReadOnly.getTranscript(sessionId, { limit: 4 });
			assert.deepEqual(
				rwPage1.items.map((x) => ({ id: x.entryId, kind: x.kind, quizId: x.kind === "tool" ? x.quizId : undefined })),
				roPage1.items.map((x) => ({ id: x.entryId, kind: x.kind, quizId: x.kind === "tool" ? x.quizId : undefined })),
			);
			assert.equal(rwPage1.hasMoreOlder, roPage1.hasMoreOlder);
			assert.equal(rwPage1.oldestEntryId, roPage1.oldestEntryId);

			const rwPage2 = await rtReadOnly.getTranscript(sessionId, {
				limit: 4,
				beforeEntryId: rwPage1.oldestEntryId,
			});
			assert.deepEqual(
				rwPage2.items.map((x) => ({ id: x.entryId, kind: x.kind })),
				roPage2.items.map((x) => ({ id: x.entryId, kind: x.kind })),
			);
			assert.equal(rwPage2.hasMoreOlder, false);
		} finally {
			await rtReadOnly.closeHarness();
		}
	} finally {
		await rt1.closeHarness();
		restoreBridge();
	}
});

test.after(() => {
	rmSync(workDir, { recursive: true, force: true });
	rmSync(sessionsModulePath, { force: true });
});
