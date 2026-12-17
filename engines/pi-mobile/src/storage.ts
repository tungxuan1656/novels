import type { SqliteDatabase, SqliteExecutor, SqliteValue } from "@earendil-works/pi-durable/storage/sqlite";
import { request } from "./bridge.ts";

/**
 * pi-durable `SqliteDatabase` backed by ABook's fixed-path native `SQLiteService`.
 *
 * Uses generation-bound transaction tokens (`txId`) so multi-RPC transactions are
 * owned exclusively by one transaction handle and automatically rolled back by native
 * if the hidden WebView terminates or is replaced.
 */

type WireValue = null | number | string | { $bigint: string } | { $blob: string };

function encode(value: SqliteValue): WireValue {
	if (typeof value === "bigint") return { $bigint: value.toString() };
	if (value instanceof Uint8Array) {
		let binary = "";
		for (let i = 0; i < value.length; i++) binary += String.fromCharCode(value[i]);
		return { $blob: btoa(binary) };
	}
	return value;
}

function decode(value: WireValue): SqliteValue {
	if (value === null || typeof value !== "object") return value;
	if ("$bigint" in value) return BigInt(value.$bigint);
	const raw = atob(value.$blob);
	const bytes = new Uint8Array(raw.length);
	for (let i = 0; i < raw.length; i++) bytes[i] = raw.charCodeAt(i);
	return bytes;
}

function decodeRow<T>(row: Record<string, WireValue>): T {
	const decoded: Record<string, SqliteValue> = {};
	for (const [column, value] of Object.entries(row)) decoded[column] = decode(value);
	return decoded as T;
}

class SerialOperationQueue {
	private tail: Promise<unknown> = Promise.resolve();

	run<T>(operation: () => Promise<T>): Promise<T> {
		const settled = this.tail.then(operation);
		this.tail = settled.then(
			() => {},
			() => {},
		);
		return settled;
	}
}

class NativeExecutor implements SqliteExecutor {
	constructor(
		protected readonly generation: number,
		private readonly txId: string | undefined,
		private readonly guard: <T>(operation: () => Promise<T>) => Promise<T>,
	) {}

	exec(sql: string): Promise<void> {
		return this.guard(() => request("sqlite", "exec", { generation: this.generation, txId: this.txId, sql }));
	}

	run(sql: string, ...params: SqliteValue[]): Promise<void> {
		return this.guard(() =>
			request("sqlite", "run", { generation: this.generation, txId: this.txId, sql, params: params.map(encode) }),
		);
	}

	runCounted(sql: string, ...params: SqliteValue[]): Promise<number> {
		return this.guard(() =>
			request<number>("sqlite", "runCounted", {
				generation: this.generation,
				txId: this.txId,
				sql,
				params: params.map(encode),
			}),
		);
	}

	get<T extends object>(sql: string, ...params: SqliteValue[]): Promise<T | undefined> {
		return this.guard(async () => {
			const row = await request<Record<string, WireValue> | null>("sqlite", "get", {
				generation: this.generation,
				txId: this.txId,
				sql,
				params: params.map(encode),
			});
			return row === null ? undefined : decodeRow<T>(row);
		});
	}

	all<T extends object>(sql: string, ...params: SqliteValue[]): Promise<T[]> {
		return this.guard(async () => {
			const rows = await request<Record<string, WireValue>[]>("sqlite", "all", {
				generation: this.generation,
				txId: this.txId,
				sql,
				params: params.map(encode),
			});
			return rows.map((row) => decodeRow<T>(row));
		});
	}
}

export class NativeSqliteDatabase extends NativeExecutor implements SqliteDatabase {
	private readonly access: SerialOperationQueue;
	private closed = false;

	private constructor(generation: number, access: SerialOperationQueue) {
		super(generation, undefined, (operation) => access.run(operation));
		this.access = access;
	}

	static async open(generation: number, mode: "readOnly" | "readWrite" = "readWrite"): Promise<NativeSqliteDatabase | null> {
		const res = await request<{ exists?: boolean }>("sqlite", "open", { generation, mode });
		if (mode === "readOnly" && res?.exists === false) {
			return null;
		}
		return new NativeSqliteDatabase(generation, new SerialOperationQueue());
	}

	transaction<T>(callback: (transaction: SqliteExecutor) => Promise<T>): Promise<T> {
		return this.access.run(async () => {
			const { txId } = await request<{ txId: string }>("sqlite", "beginTx", { generation: this.generation });
			const scope = { active: true };
			const handle = new NativeExecutor(this.generation, txId, (operation) => {
				if (!scope.active) return Promise.reject(new Error("SQLite transaction handle is no longer active"));
				return operation();
			});
			try {
				const result = await callback(handle);
				scope.active = false;
				await request("sqlite", "commitTx", { generation: this.generation, txId });
				return result;
			} catch (error) {
				scope.active = false;
				try {
					await request("sqlite", "rollbackTx", { generation: this.generation, txId });
				} catch (rollbackError) {
					throw new AggregateError([error, rollbackError], "SQLite transaction failed and rollback failed");
				}
				throw error;
			}
		});
	}

	close(): Promise<void> {
		return this.access.run(async () => {
			if (this.closed) return;
			this.closed = true;
			await request("sqlite", "close", { generation: this.generation });
		});
	}
}
