import assert from "node:assert/strict";
import { mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { DatabaseSync } from "node:sqlite";
import test from "node:test";
import {
	installNativeBridgeMock,
	openSqliteWithMode,
	providerConfig,
	sseText,
	sseToolCalls,
	StudyEngineRuntime,
} from "./helpers/runtime.mjs";

const workDir = mkdtempSync(join(tmpdir(), "abook-pi-4a-"));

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
		const attached1 = await rt2.updateAttachments({
			sessionId: standalone.id,
			expectedAliases: [],
			expectedNextAliasIndex: 1,
			action: {
				type: "attach",
				bookKey: "pdf:algo",
				importId: "imp-1",
				title: "Algorithms",
				spoilerGuardEnabled: true,
			},
		});
		assert.equal(attached1.attachments[0].alias, "b1");
		assert.equal(attached1.nextAttachmentAliasIndex, 2);

		// Detach -> empty attachments, next stays 2 (never lowers!)
		const detached = await rt2.updateAttachments({
			sessionId: standalone.id,
			expectedAliases: ["b1"],
			expectedNextAliasIndex: 2,
			action: { type: "detach", alias: "b1" },
		});
		assert.deepEqual(detached.attachments, []);
		assert.equal(detached.nextAttachmentAliasIndex, 2);

		// Stale ABA attempt (thinking it is still initial empty next=1) MUST fail!
		await assert.rejects(
			() =>
				rt2.updateAttachments({
					sessionId: standalone.id,
					expectedAliases: [],
					expectedNextAliasIndex: 1,
					action: {
						type: "attach",
						bookKey: "pdf:other",
						importId: "imp-2",
						title: "Other",
						spoilerGuardEnabled: true,
					},
				}),
			/Attachment state changed concurrently/,
		);

		// Valid re-attach -> mints b2 (never reuses b1!), next=3
		const attached2 = await rt2.updateAttachments({
			sessionId: standalone.id,
			expectedAliases: [],
			expectedNextAliasIndex: 2,
			action: {
				type: "attach",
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
		const attached = await rt.updateAttachments({
			sessionId: zeroBook.id,
			expectedAliases: [],
			expectedNextAliasIndex: 1,
			action: {
				type: "attach",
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
		assert.deepEqual(oneToolNames, [
			"book_outline",
			"book_read",
			"book_search",
			"codemode",
			"study_present_quiz",
			"study_propose_lesson",
		]);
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

test("multi-book updateAttachments CAS (cap 5, duplicates, monotonic aliases, per-book guard) and abook.user sources parity", async () => {
	const dbPath = join(workDir, "multibook_cas.sqlite");
	const rt = new StudyEngineRuntime({
		generation: 1,
		openDatabase: async (_g, m) => openSqliteWithMode(dbPath, m),
		providers: providerConfig,
		customFetch: async () => sseText("Multi-book answer"),
	});
	try {
		await rt.openReadOnly();
		let s = await rt.createSession({
			title: "Multi-book",
			presetId: "qa_tutor",
			model: { provider: "mock-local", modelId: "mock-model" },
		});
		for (let i = 1; i <= 5; i += 1) {
			s = await rt.updateAttachments({
				sessionId: s.id,
				expectedAliases: s.attachments.map((a) => a.alias),
				expectedNextAliasIndex: s.nextAttachmentAliasIndex,
				action: { type: "attach", bookKey: `pdf:b${i}`, importId: `imp-${i}`, title: `Book ${i}`, spoilerGuardEnabled: true },
			});
		}
		assert.deepEqual(s.attachments.map((a) => a.alias), ["b1", "b2", "b3", "b4", "b5"]);

		// 6th attach rejected (cap = 5)
		await assert.rejects(
			() => rt.updateAttachments({
				sessionId: s.id,
				expectedAliases: s.attachments.map((a) => a.alias),
				expectedNextAliasIndex: s.nextAttachmentAliasIndex,
				action: { type: "attach", bookKey: "pdf:b6", importId: "imp-6", title: "Book 6", spoilerGuardEnabled: true },
			}),
			/max 5/,
		);

		// Detach b2 then reject duplicate b1 and verify re-attach of b2 gets never-reused alias b6
		s = await rt.updateAttachments({
			sessionId: s.id,
			expectedAliases: s.attachments.map((a) => a.alias),
			expectedNextAliasIndex: s.nextAttachmentAliasIndex,
			action: { type: "detach", alias: "b2" },
		});
		await assert.rejects(
			() => rt.updateAttachments({
				sessionId: s.id,
				expectedAliases: s.attachments.map((a) => a.alias),
				expectedNextAliasIndex: s.nextAttachmentAliasIndex,
				action: { type: "attach", bookKey: "pdf:b1", importId: "imp-1", title: "Dup", spoilerGuardEnabled: true },
			}),
			/already attached/,
		);
		s = await rt.updateAttachments({
			sessionId: s.id,
			expectedAliases: s.attachments.map((a) => a.alias),
			expectedNextAliasIndex: s.nextAttachmentAliasIndex,
			action: { type: "attach", bookKey: "pdf:b2", importId: "imp-2v2", title: "Book 2 v2", spoilerGuardEnabled: true },
		});
		assert.equal(s.attachments.find((a) => a.bookKey === "pdf:b2")?.alias, "b6");

		// Per-book setSpoilerGuard updates only the targeted attachment
		s = await rt.updateAttachments({
			sessionId: s.id,
			expectedAliases: s.attachments.map((a) => a.alias),
			expectedNextAliasIndex: s.nextAttachmentAliasIndex,
			action: { type: "setSpoilerGuard", alias: "b6", spoilerGuardEnabled: false },
		});
		assert.equal(s.attachments.find((a) => a.alias === "b1")?.spoilerGuardEnabled, true);
		assert.equal(s.attachments.find((a) => a.alias === "b6")?.spoilerGuardEnabled, false);

		// Send multi-book turn with vetted abook.user passage source; verify identical projection on RW and RO reads
		const books = s.attachments.map((a) => ({
			alias: a.alias,
			bookKey: a.bookKey,
			importId: a.importId,
			format: "pdf",
			title: a.title,
			spoilerGuardEnabled: a.spoilerGuardEnabled,
			maxAllowedUnit: 0,
			committedUnitIndex: 0,
		}));
		const sendRes = await rt.sendTurn({
			sessionId: s.id,
			turnId: "t-mb-1",
			requestId: "r-mb-1",
			capabilityToken: "c-mb-1",
			text: "> [Trang 1] Quote\n\nExplain",
			books,
			userSources: [{ bookKey: "pdf:b1", importId: "imp-1", unitIndex: 0, bookTitle: "Book 1", format: "pdf" }],
			presetId: "qa_tutor",
			presetPrompt: "",
			model: { provider: "mock-local", modelId: "mock-model" },
		});
		assert.equal(sendRes.status, "done");

		const rwSnap = await rt.getTranscript(s.id, { limit: 50 });
		const userRowRW = rwSnap.items.find((it) => it.kind === "user");
		assert.equal(userRowRW?.sources?.length, 1);
		assert.equal(userRowRW?.sources?.[0].bookKey, "pdf:b1");
		assert.equal(userRowRW?.sources?.[0].unitIndex, 0);

		await rt.closeHarness();
		const rtRO = new StudyEngineRuntime({
			generation: 2,
			openDatabase: async (_g, m) => openSqliteWithMode(dbPath, m),
			providers: providerConfig,
		});
		try {
			await rtRO.openReadOnly();
			const roSnap = await rtRO.getTranscript(s.id, { limit: 50 });
			const userRowRO = roSnap.items.find((it) => it.kind === "user");
			assert.deepEqual(userRowRO?.sources, userRowRW?.sources);
		} finally {
			await rtRO.closeHarness();
		}
	} finally {
		await rt.closeHarness();
	}
});

test("study_propose_lesson requires bookId on multi-book turns and anchors committed tool result across page boundary on both read paths", async () => {
	const dbPath = join(workDir, "lesson_proposal_page.sqlite");
	const nativeCalls = [];
	const restoreBridge = installNativeBridgeMock(async ({ service, method, params }) => {
		if (service === "studyTools" && method === "study_propose_lesson") {
			nativeCalls.push(params);
			return { presented: true, duplicate: false, proposalId: params.proposalId, stepCount: params.steps.length };
		}
		return {};
	});

	let llmCalls = 0;
	const validArgs = {
		proposalId: "prop-page-1",
		goal: "Hiểu vì sao giá trái phiếu giảm khi lãi suất tăng",
		steps: [
			{ id: "s1", title: "Dòng tiền cố định", checkQuestion: "Q1?", rationale: "R1", unitIndex: 0 },
			{ id: "s2", title: "Chiết khấu", checkQuestion: "Q2?", rationale: "R2", unitIndex: 0 },
		],
		practicePrompt: { id: "p1", prompt: "So sánh kỳ hạn 2 năm và 10 năm", rationale: "R3", unitIndex: 0 },
	};

	const rt1 = new StudyEngineRuntime({
		generation: 1,
		openDatabase: async (_g, m) => openSqliteWithMode(dbPath, m),
		providers: providerConfig,
		customFetch: async () => {
			llmCalls += 1;
			if (llmCalls === 1) {
				return sseToolCalls([{ id: "call_missing_id", name: "study_propose_lesson", argumentsJSON: JSON.stringify(validArgs) }]);
			}
			if (llmCalls === 2) {
				return sseToolCalls([
					{ id: "call_ok_b2", name: "study_propose_lesson", argumentsJSON: JSON.stringify({ ...validArgs, bookId: "b2" }) },
				]);
			}
			return sseText("Lộ trình học đã sẵn sàng.");
		},
	});

	try {
		await rt1.openReadOnly();
		let s = await rt1.createSession({
			bookKey: "pdf:b1",
			importId: "imp-1",
			bookTitle: "Book 1",
			title: "Lesson Page Test",
			spoilerGuardEnabled: true,
			presetId: "guided_study",
			model: { provider: "mock-local", modelId: "mock-model" },
		});
		s = await rt1.updateAttachments({
			sessionId: s.id,
			expectedAliases: ["b1"],
			expectedNextAliasIndex: 2,
			action: { type: "attach", bookKey: "epub:b2", importId: "imp-2", title: "Book 2", spoilerGuardEnabled: true },
		});
		const res = await rt1.sendTurn({
			sessionId: s.id,
			turnId: "t-prop-1",
			requestId: "r-prop-1",
			capabilityToken: "c-prop-1",
			text: "Dạy tôi về trái phiếu",
			books: [
				{ alias: "b1", bookKey: "pdf:b1", importId: "imp-1", title: "Book 1", format: "pdf", committedUnitIndex: 0, spoilerGuardEnabled: true, maxAllowedUnit: 0 },
				{ alias: "b2", bookKey: "epub:b2", importId: "imp-2", title: "Book 2", format: "epub", committedUnitIndex: 0, spoilerGuardEnabled: true, maxAllowedUnit: 0 },
			],
			presetId: "guided_study",
			presetPrompt: "",
			model: { provider: "mock-local", modelId: "mock-model" },
		});
		assert.equal(res.status, "done");
		assert.equal(nativeCalls.length, 1, "Missing bookId must be rejected before native bridge");
		assert.equal(nativeCalls[0].bookId, "b2");
		await rt1.closeHarness();

		const rt2 = new StudyEngineRuntime({
			generation: 2,
			openDatabase: async (_g, m) => openSqliteWithMode(dbPath, m),
			providers: providerConfig,
		});
		try {
			await rt2.openReadOnly();
			const roPage = await rt2.getTranscript(s.id, { limit: 2 });
			assert.equal(roPage.hasMoreOlder, true);
			const roTool = roPage.items.find((it) => it.kind === "tool" && it.toolName === "study_propose_lesson");
			assert.equal(roTool?.lessonProposalId, "prop-page-1");
			assert.equal(roTool?.lessonPresented, true);
			assert.equal(roTool?.lessonDuplicate, false);
			assert.equal(roTool?.sources, undefined, "study_propose_lesson must never fabricate abookSources");

			await rt2.ensureWritableAndRecovered();
			const rwPage = await rt2.getTranscript(s.id, { limit: 2 });
			const rwTool = rwPage.items.find((it) => it.kind === "tool" && it.toolName === "study_propose_lesson");
			assert.deepEqual(
				{ id: rwTool?.lessonProposalId, presented: rwTool?.lessonPresented, dup: rwTool?.lessonDuplicate, sources: rwTool?.sources },
				{ id: roTool?.lessonProposalId, presented: roTool?.lessonPresented, dup: roTool?.lessonDuplicate, sources: roTool?.sources },
			);
			const byBook = await rt2.deleteSessionsForBook("pdf:b1", { deferClearPending: true });
			assert.deepEqual(byBook.deletedSessionIds, [s.id]);
			const stillPending = await rt2.flushPendingPurges({ deferClearPending: true });
			assert.deepEqual(stillPending.purgedSessionIds, [s.id]);
			await rt2.confirmPurged([s.id]);
			const cleared = await rt2.flushPendingPurges({ deferClearPending: true });
			assert.deepEqual(cleared.purgedSessionIds, []);
		} finally {
			await rt2.closeHarness();
		}
	} finally {
		await rt1.closeHarness().catch(() => {});
		restoreBridge();
	}
});

test.after(() => {
	rmSync(workDir, { recursive: true, force: true });
});
