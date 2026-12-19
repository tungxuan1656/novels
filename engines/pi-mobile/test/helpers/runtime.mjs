import { copyFileSync, existsSync, readFileSync, rmSync } from "node:fs";
import { DatabaseSync } from "node:sqlite";
import { fileURLToPath } from "node:url";
import { build } from "esbuild";
import { openNodeSqliteDatabase } from "@earendil-works/pi-durable/storage/sqlite/node";

const sessionsModulePath = fileURLToPath(
	new URL(`../../dist/.test-sessions-${process.pid}.mjs`, import.meta.url),
);
process.on("exit", () => {
	rmSync(sessionsModulePath, { force: true });
});
await build({
	entryPoints: [fileURLToPath(new URL("../../src/sessions.ts", import.meta.url))],
	outfile: sessionsModulePath,
	bundle: true,
	format: "esm",
	platform: "node",
	packages: "external",
	logLevel: "silent",
});
export const { StudyEngineRuntime } = await import(sessionsModulePath);

const quickjsWasmPath = fileURLToPath(new URL("../../node_modules/quickjs-wasi/quickjs.wasm", import.meta.url));
let cachedNodeWasm;
export async function loadNodeQuickJSWasm() {
	if (!cachedNodeWasm) {
		cachedNodeWasm = await WebAssembly.compile(readFileSync(quickjsWasmPath));
	}
	return cachedNodeWasm;
}

export const providerConfig = [
	{
		id: "mock-local",
		name: "Mock Local",
		baseUrl: "http://127.0.0.1:9999/v1",
		protocol: "openai-completions",
		models: [{ id: "mock-model", name: "Mock Model" }],
	},
];

export function streamSSE(chunks) {
	const encoder = new TextEncoder();
	const stream = new ReadableStream({
		start(controller) {
			for (const chunk of chunks) controller.enqueue(encoder.encode(chunk));
			controller.close();
		},
	});
	return new Response(stream, { status: 200, headers: { "content-type": "text/event-stream" } });
}

export function sseText(text, finishReason = "stop") {
	return streamSSE([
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
			choices: [{ index: 0, delta: {}, finish_reason: finishReason }],
		})}\n\n`,
		"data: [DONE]\n\n",
	]);
}

export function sseToolCalls(calls, text, thinking, afterFirstChunk) {
	const chunks = calls.map((call, index) =>
		`data: ${JSON.stringify({
			id: "chatcmpl-tool",
			object: "chat.completion.chunk",
			created: 1700000000,
			model: "mock-model",
			choices: [
				{
					index: 0,
					delta: {
						role: index === 0 ? "assistant" : undefined,
						content: index === 0 ? text : undefined,
						reasoning_content: index === 0 ? thinking : undefined,
						tool_calls: [{ index, id: call.id, type: "function", function: { name: call.name, arguments: call.argumentsJSON } }],
					},
					finish_reason: null,
				},
			],
		})}\n\n`,
	);
	chunks.push(
		`data: ${JSON.stringify({
			id: "chatcmpl-tool",
			object: "chat.completion.chunk",
			created: 1700000000,
			model: "mock-model",
			choices: [{ index: 0, delta: {}, finish_reason: "tool_calls" }],
		})}\n\n`,
		"data: [DONE]\n\n",
	);
	if (!afterFirstChunk) return streamSSE(chunks);
	const encoder = new TextEncoder();
	const stream = new ReadableStream({
		async start(controller) {
			controller.enqueue(encoder.encode(chunks[0]));
			await afterFirstChunk;
			for (const chunk of chunks.slice(1)) controller.enqueue(encoder.encode(chunk));
			controller.close();
		},
	});
	return new Response(stream, { headers: { "content-type": "text/event-stream" } });
}

export function openSqliteWithMode(dbPath, mode) {
	if (mode === "readOnly") {
		if (!existsSync(dbPath)) return null;
		const raw = new DatabaseSync(dbPath, { readOnly: true });
		return {
			async exec() { throw new Error("Write exec forbidden on readOnly handle"); },
			async run() { throw new Error("Write run forbidden on readOnly handle"); },
			async runCounted() { throw new Error("Write runCounted forbidden on readOnly handle"); },
			async get(sql, ...params) { return raw.prepare(sql).get(...params); },
			async all(sql, ...params) { return raw.prepare(sql).all(...params); },
			async transaction() { throw new Error("Transaction forbidden on readOnly handle"); },
			async close() { raw.close(); },
		};
	}
	return openNodeSqliteDatabase(dbPath);
}

export function copySqliteSnapshot(sourcePath, destPath) {
	copyFileSync(sourcePath, destPath);
	for (const suffix of ["-wal", "-shm"]) {
		if (existsSync(`${sourcePath}${suffix}`)) {
			copyFileSync(`${sourcePath}${suffix}`, `${destPath}${suffix}`);
		}
	}
}

export function installNativeBridgeMock(handler) {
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
		if (prev === undefined) delete globalThis.window;
		else globalThis.window = prev;
	};
}
