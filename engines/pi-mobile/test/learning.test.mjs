import assert from "node:assert/strict";
import { mkdtemp, rm } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import test from "node:test";
import { openSqliteWithMode, providerConfig, sseText, sseToolCalls, StudyEngineRuntime } from "./helpers/runtime.mjs";

const model = { provider: "mock-local", modelId: "mock-model" };
const answerLeak = "The correct choice is Two";
const defaults = { presetId: "qa_tutor", presetPrompt: "", model };
const question = (id, prompt, stage) => ({
	id, name: "learn_ask_question", argumentsJSON: JSON.stringify({
		prompt, stage, options: ["One", "Two", "Three"], correctOption: 1, explanation: "Private explanation",
	}),
});

test("learning pauses across reopen, accepts one answer, and uses it for the next check", async () => {
	const directory = await mkdtemp(join(tmpdir(), "abook-learn-"));
	const db = join(directory, "sessions.sqlite");
	const requests = [];
	const events = [];
	const streamedText = Promise.withResolvers();
	globalThis.window = { webkit: { messageHandlers: { pi: { postMessage: async ({ params }) => {
		events.push(params);
		if (params.type === "text_delta") streamedText.resolve();
	} } } } };
	const responses = [
		() => sseToolCalls([question("first", "Diagnostic")], "A teaching excerpt on counting.", answerLeak, Promise.race([
			streamedText.promise, new Promise(resolve => setTimeout(resolve, 500)),
		])),
		() => sseToolCalls([
			question("repair", "Try another example", "check"),
			{ id: "plan", name: "learn_set_plan", argumentsJSON: '{"topics":["Counting"],"current":0}' },
		]),
		() => sseText("Good work"),
		() => sseText("Here is another explanation"),
		() => new Response('{"error":{"message":"provider offline"}}', { status: 400 }),
		() => sseText("Incomplete teaching", "length"),
		() => sseText("Recovered after explicit retry"),
	];
	const open = async () => {
		const runtime = new StudyEngineRuntime({
			generation: 1,
			openDatabase: async (_, mode) => openSqliteWithMode(db, mode),
			providers: providerConfig,
			customFetch: async (_, init) => {
				requests.push(JSON.parse(init.body));
				return responses.shift()();
			},
		});
		await runtime.openReadOnly();
		return runtime;
	};
	let rt = await open();
	let counter = 0;
	const turn = (session, params) => {
		const id = String(++counter);
		return rt.sendTurn({ ...defaults, kind: session.kind, sessionId: session.id, turnId: id,
			requestId: id, capabilityToken: id, ...params });
	};
	try {
		const chat = await rt.createSession({ ...defaults, title: "Chat" });
		const learn = await rt.createSession({ ...defaults, title: "Learn", kind: "learn" });
		assert.deepEqual((await rt.listSessions(undefined, "chat")).map(s => s.id), [chat.id]);
		assert.deepEqual((await rt.listSessions(undefined, "learn")).map(s => s.id), [learn.id]);
		await assert.rejects(turn(learn, { kind: "chat", text: "wrong mode" }), /kind does not match/);
		const started = await turn(learn, { text: "Learn to count", requestId: "first-goal" });
		assert.equal(started.status, "done");
		assert.equal(requests.length, 1);
		const admitted = await rt.getTranscript(learn.id, { learnRequestId: "first-goal" });
		assert.equal(admitted.admittedLearnRequest, true);
		assert.equal(admitted.items.find(item => item.kind === "assistant" && item.text.includes("teaching excerpt")).thinking, "");
		assert.ok(events.some(event => event.sessionId === learn.id && event.type === "text_delta"));
		assert.ok(!events.some(event => event.sessionId === learn.id && event.type === "thinking_delta"));
		await rt.closeHarness();
		rt = await open();
		const snapshot = await rt.getTranscript(learn.id);
		const [pending] = snapshot.session.learning.questions;
		assert.equal(pending.prompt, "Diagnostic");
		assert.equal(pending.stage, "probe");
		assert.equal(pending.correctOption, undefined);
		assert.doesNotMatch(JSON.stringify(snapshot), /Private explanation|The correct choice is Two/);
		assert.equal((await rt.getTranscript(learn.id, { learnRequestId: "not-admitted" })).admittedLearnRequest, false);
		await assert.rejects(turn(learn, { continueInterrupted: true }), /cannot be continued/);
		const learnAnswer = { questionId: pending.id, option: 0, confidence: 95, reasoning: "I counted once" };
		await assert.rejects(turn(learn, { learnAnswer: { ...learnAnswer, option: 22 } }), /Invalid learning answer/);
		const answered = await turn(learn, { learnAnswer, requestId: "first-answer" });
		assert.equal(answered.status, "done");
		assert.match(JSON.stringify(requests[1].messages), /I counted once/);
		assert.match(JSON.stringify(requests[1].messages), /correct\\":false/);
		await assert.rejects(turn(learn, { learnAnswer }), /no longer accepts/);
		assert.equal(requests.length, 2);
		const resumed = await rt.getTranscript(learn.id);
		assert.deepEqual(resumed.session.learning.plan, { topics: ["Counting"], current: 0 });
		assert.equal(resumed.session.learning.questions[0].correctOption, 1);
		assert.equal(resumed.session.learning.questions[1].prompt, "Try another example");
		assert.equal(resumed.session.learning.questions[1].stage, "check");
		assert.equal(resumed.session.learning.questions[1].correctOption, undefined);
		await assert.rejects(turn(learn, {
			learnAnswer: { ...learnAnswer, questionId: resumed.session.learning.questions[1].id },
			requestId: "first-answer",
		}), /Learning request ID was already used/);
		assert.deepEqual((await rt.getTranscript(learn.id)).session.learning, resumed.session.learning);
		await turn(chat, { text: "Explain counting" });
		assert.ok(!(requests[2].tools ?? []).some((tool) => tool.function.name.includes("learn") || tool.function.name.includes("study")));

		const entryId = snapshot.items.find(item => item.kind === "assistant" && item.text.includes("teaching excerpt")).entryId;
		const reference = { sessionId: learn.id, entryId };
		const openFollowUp = (followUp) => rt.createSession({ ...defaults, title: "Follow up", kind: "followUp", followUp });
		await assert.rejects(openFollowUp({ sessionId: chat.id, entryId }), /Teaching step not found|Learning session not found/);
		const side = await openFollowUp(reference);
		assert.equal((await openFollowUp(reference)).id, side.id);
		await assert.rejects(rt.updateAttachments({ sessionId: side.id, expectedAliases: [], expectedNextAliasIndex: 1,
			action: { type: "attach", bookKey: "epub:counting", importId: "rev-1", title: "Counting" } }), /cannot attach books/);
		assert.deepEqual((await rt.listSessions(undefined, "learn")).map(s => s.id), [learn.id]);
		await turn(side, { text: "Can you explain the example?" });
		assert.match(JSON.stringify(requests[3].messages), /A teaching excerpt on counting/);
		assert.equal(requests[3].tools?.length ?? 0, 0);
		assert.doesNotMatch(JSON.stringify((await rt.getTranscript(learn.id)).items), /Can you explain the example/);
		assert.deepEqual((await rt.getTranscript(learn.id)).session.learning, resumed.session.learning);
		const retryAnswer = { questionId: resumed.session.learning.questions[1].id, option: null, confidence: 0, reasoning: "" };
		const failed = await turn(learn, { learnAnswer: retryAnswer });
		assert.equal(failed.status, "unanswered");
		await rt.closeHarness();
		rt = await open();
		const interrupted = await rt.getTranscript(learn.id);
		assert.equal(requests.length, 5);
		assert.equal(interrupted.interrupted, true);
		assert.deepEqual(interrupted.session.learning.questions[1].answer, { option: null, confidence: 0, reasoning: "" });
		const attached = await rt.updateAttachments({ sessionId: learn.id, expectedAliases: [], expectedNextAliasIndex: 1,
			action: { type: "attach", bookKey: "epub:counting", importId: "rev-1", title: "Counting" } });
		assert.deepEqual(attached.learning, interrupted.session.learning);
		assert.ok(attached.interruptedTurn);
		await rt.updateAttachments({ sessionId: learn.id, expectedAliases: ["b1"], expectedNextAliasIndex: 2,
			action: { type: "detach", alias: "b1" } });
		const truncated = await turn(learn, { continueInterrupted: true });
		assert.equal(truncated.status, "unanswered");
		assert.match(truncated.error, /output limit/);
		await rt.closeHarness();
		rt = await open();
		const afterTruncation = await rt.getTranscript(learn.id);
		assert.equal(afterTruncation.interrupted, true);
		assert.equal((await rt.getTranscript(learn.id, { learnRequestId: "first-goal" })).admittedLearnRequest, true);
		assert.match(afterTruncation.items.find(item => item.text === "Incomplete teaching").error, /output limit/);
		assert.equal((await turn(learn, { continueInterrupted: true })).status, "done");
		assert.equal(requests.length, 7);
		assert.equal((await rt.getTranscript(learn.id)).interrupted, false);
		await assert.rejects(turn(learn, { continueInterrupted: true }), /cannot be continued/);
		assert.equal((await openFollowUp(reference)).id, side.id);
		const titleBefore = await rt.getTranscript(learn.id);
		await assert.rejects(rt.renameSession(learn.id, " \n "), /Invalid conversation title/);
		await assert.rejects(rt.renameSession(learn.id, "x".repeat(121)), /Invalid conversation title/);
		await assert.rejects(rt.renameSession(side.id, "Not allowed"), /Study session not found/);
		await rt.renameSession(learn.id, "  Số\n đếm  ");
		await rt.renameSession(chat.id, "Hội thoại thử");
		await rt.closeHarness();
		rt = await open();
		const renamed = await rt.getTranscript(learn.id);
		assert.deepEqual(renamed, { ...titleBefore, session: { ...titleBefore.session, title: "Số đếm" } });
		assert.equal((await rt.listSessions()).find(session => session.id === chat.id).title, "Hội thoại thử");
		const { purgedSessionIds } = await rt.deleteSession(learn.id);
		assert.deepEqual(new Set(purgedSessionIds), new Set([learn.id, side.id]));
		assert.deepEqual((await rt.listSessions()).map(s => s.id), [chat.id]);
	} finally {
		await rt.closeHarness();
		delete globalThis.window;
		await rm(directory, { recursive: true, force: true });
	}
});
