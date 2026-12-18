import { awaitWithContext, type Context } from "@earendil-works/chord/context";
import { defineExtension, defineTool, section, type TaskId } from "@earendil-works/pi-durable";
import { Type } from "typebox";
import { emit, request } from "./bridge.ts";
import type { TurnTransportCapability } from "./net.ts";

/**
 * ABook native book & study tools plus native-enforced system wrapper.
 *
 * - `book_outline`, `book_read`, `book_search`: callable both directly by the model and
 *   from inside `codemode` scripts (`callers: ["model", "tools"]`).
 * - `study_present_quiz`: callable only directly by the model (`callers: ["model"]`).
 *
 * All tool calls require an active turn capability and execute in Swift (`BookToolService` / `StudyToolService`),
 * enforcing Spoiler Guard, `importId` revision pin, per-turn call/evidence caps, and replay-idempotent quiz presentation.
 */

export const MAX_BOOK_TOOL_CALLS_PER_TURN = 24;
export const MAX_BOOK_TOOL_OUTPUT_CHARS_PER_TURN = 64_000;

export type ActiveTurnContext = {
	capability: TurnTransportCapability;
	sessionId: number;
	bookKey: string | null;
	importId: string | null;
	bookFormat: "epub" | "pdf" | null;
	committedUnitIndex: number | null;
	spoilerGuardEnabled: boolean;
	maxAllowedUnit: number;
	presetPrompt: string;
	bookToolCalls?: number;
	bookToolOutputChars?: number;
};

const QuizQuestionSchema = Type.Object({
	id: Type.String({ minLength: 1 }),
	question: Type.String({ minLength: 1 }),
	options: Type.Array(Type.String({ minLength: 1 }), { minItems: 2, maxItems: 6 }),
	correctIndex: Type.Integer({ minimum: 0 }),
	explanation: Type.String({ minLength: 1 }),
	citation: Type.Optional(Type.String()),
});

function requestWithAbort<T>(
	context: Context,
	service: string,
	method: string,
	params?: unknown,
): Promise<T> {
	return awaitWithContext(request<T>(service, method, params), context);
}

export function createStudyExtension(
	getActiveTurn: () => ActiveTurnContext | null,
	maxBookToolCalls: number = MAX_BOOK_TOOL_CALLS_PER_TURN,
) {
	function requireTurn(): ActiveTurnContext {
		const turn = getActiveTurn();
		if (!turn) {
			throw new Error("Book and study tools are disarmed outside an active turn");
		}
		return turn;
	}

	type ToolTaskLookupApi = {
		readonly taskId: TaskId<unknown>;
		getTask<T>(id: TaskId<T>, context: Context): Promise<{ readonly input: unknown } | undefined>;
	};

	async function isNestedToolTask(api: ToolTaskLookupApi, context: Context): Promise<boolean> {
		const task = await api.getTask(api.taskId, context);
		const input = task?.input;
		return (
			typeof input === "object" &&
			input !== null &&
			!Array.isArray(input) &&
			(input as { kind?: unknown }).kind === "nested"
		);
	}

	async function claimBookToolBudget(
		turn: ActiveTurnContext,
		api: ToolTaskLookupApi,
		context: Context,
	): Promise<{ error: string } | null> {
		const usedChars = turn.bookToolOutputChars ?? 0;
		if (usedChars >= MAX_BOOK_TOOL_OUTPUT_CHARS_PER_TURN) {
			return {
				error: `Turn book-tool evidence budget reached (${MAX_BOOK_TOOL_OUTPUT_CHARS_PER_TURN} chars). Summarize with the evidence already gathered.`,
			};
		}
		// Nested codemode calls already reserved their slot in `turn.bookToolCalls` at VM admission time
		// (even if schema validation later fails). Only direct model calls increment here.
		const nested = await isNestedToolTask(api, context);
		if (!nested) {
			const usedCalls = turn.bookToolCalls ?? 0;
			if (usedCalls >= maxBookToolCalls) {
				return {
					error: `Turn book-tool call limit reached (${maxBookToolCalls}). Summarize with the evidence already gathered.`,
				};
			}
			turn.bookToolCalls = usedCalls + 1;
		}
		return null;
	}

	function formatBoundedBookResult(turn: ActiveTurnContext, result: unknown, isError = false) {
		const serialized = JSON.stringify(result);
		const used = turn.bookToolOutputChars ?? 0;
		const remaining = Math.max(0, MAX_BOOK_TOOL_OUTPUT_CHARS_PER_TURN - used);
		if (serialized.length > remaining) {
			return {
				output: [
					{
						type: "text" as const,
						text: JSON.stringify({
							error: "turn_evidence_budget_exceeded",
							maxChars: MAX_BOOK_TOOL_OUTPUT_CHARS_PER_TURN,
							remainingChars: remaining,
							requiredChars: serialized.length,
						}),
					},
				],
				isError: true,
			};
		}
		turn.bookToolOutputChars = used + serialized.length;
		return {
			output: [{ type: "text" as const, text: serialized }],
			...(isError ? { isError: true } : {}),
		};
	}

	const bookOutlineTool = defineTool({
		name: "book_outline",
		description:
			"List the active book's table of contents / PDF outline entries allowed by the current Spoiler Guard bound.",
		parameters: Type.Object({}),
		callers: ["model", "tools"],
		replay: "safe",
		execute: async (_args, api, context) => {
			const turn = requireTurn();
			if (!turn.bookKey || !turn.importId) {
				return { output: [{ type: "text", text: JSON.stringify({ error: "no_book_attached" }) }], isError: true };
			}
			const budgetErr = await claimBookToolBudget(turn, api, context);
			if (budgetErr) {
				return { output: [{ type: "text", text: JSON.stringify(budgetErr) }], isError: true };
			}
			const result = await requestWithAbort<unknown>(context, "bookTools", "book_outline", {
				capability: turn.capability,
			});
			return formatBoundedBookResult(turn, result);
		},
	});

	const bookReadTool = defineTool({
		name: "book_read",
		description:
			"Read plain text from one chapter (EPUB spine unit) or page (PDF) of the active book within Spoiler Guard bounds.",
		parameters: Type.Object({
			unitIndex: Type.Integer({ minimum: 0 }),
			offsetChars: Type.Optional(Type.Integer({ minimum: 0 })),
			maxChars: Type.Optional(Type.Integer({ minimum: 1, maximum: 16_000 })),
		}),
		callers: ["model", "tools"],
		replay: "safe",
		execute: async (args, api, context) => {
			const turn = requireTurn();
			if (!turn.bookKey || !turn.importId) {
				return { output: [{ type: "text", text: JSON.stringify({ error: "no_book_attached" }) }], isError: true };
			}
			const budgetErr = await claimBookToolBudget(turn, api, context);
			if (budgetErr) {
				return { output: [{ type: "text", text: JSON.stringify(budgetErr) }], isError: true };
			}
			const result = await requestWithAbort<{ error?: string; [key: string]: unknown }>(
				context,
				"bookTools",
				"book_read",
				{
					capability: turn.capability,
					unitIndex: args.unitIndex,
					offsetChars: args.offsetChars ?? 0,
					maxChars: args.maxChars ?? 8_000,
				},
			);
			const isSpoilerBlocked = result?.error === "spoiler_blocked";
			return formatBoundedBookResult(turn, result, isSpoilerBlocked);
		},
	});

	const bookSearchTool = defineTool({
		name: "book_search",
		description:
			"Search the active book offline for matching excerpts within the current Spoiler Guard bound.",
		parameters: Type.Object({
			query: Type.String({ minLength: 1 }),
			ignoreDiacritics: Type.Optional(Type.Boolean()),
			maxResults: Type.Optional(Type.Integer({ minimum: 1, maximum: 20 })),
		}),
		callers: ["model", "tools"],
		replay: "safe",
		execute: async (args, api, context) => {
			const turn = requireTurn();
			if (!turn.bookKey || !turn.importId) {
				return { output: [{ type: "text", text: JSON.stringify({ error: "no_book_attached" }) }], isError: true };
			}
			const budgetErr = await claimBookToolBudget(turn, api, context);
			if (budgetErr) {
				return { output: [{ type: "text", text: JSON.stringify(budgetErr) }], isError: true };
			}
			const result = await requestWithAbort<unknown>(context, "bookTools", "book_search", {
				capability: turn.capability,
				query: args.query,
				ignoreDiacritics: args.ignoreDiacritics ?? true,
				maxResults: args.maxResults ?? 20,
			});
			return formatBoundedBookResult(turn, result);
		},
	});

	const studyPresentQuizTool = defineTool({
		name: "study_present_quiz",
		description:
			"Present 1 to 5 interactive multiple-choice quiz cards to the learner. Idempotent by quizId.",
		parameters: Type.Object({
			quizId: Type.String({ minLength: 1 }),
			questions: Type.Array(QuizQuestionSchema, { minItems: 1, maxItems: 5 }),
		}),
		callers: ["model"],
		replay: "safe",
		execute: async (args) => {
			const turn = requireTurn();
			const result = await request<{
				presented: boolean;
				count: number;
				duplicate?: boolean;
				quizId?: string;
				error?: string;
			}>(
				"studyTools",
				"study_present_quiz",
				{
					capability: turn.capability,
					sessionId: turn.sessionId,
					quizId: args.quizId,
					questions: args.questions,
				},
			);
			if (result.error) {
				return {
					output: [{ type: "text", text: JSON.stringify(result) }],
					isError: true,
				};
			}
			const normalizedQuizId = (result.quizId ?? args.quizId).trim();
			if (!result.duplicate) {
				emit({
					type: "quiz_presented",
					generation: turn.capability.generation,
					turnId: turn.capability.turnId,
					sessionId: turn.sessionId,
					quizId: normalizedQuizId,
					questions: args.questions,
				});
			}
			return {
				output: [{ type: "text", text: JSON.stringify({ ...result, quizId: normalizedQuizId }) }],
			};
		},
	});

	const studySystemSection = section("abook_study_policy", () => {
		const turn = getActiveTurn();
		const hasBook = Boolean(turn?.bookKey && turn?.importId);

		const lines = hasBook
			? [
					"You are ABook's embedded study assistant helping a reader understand and remember their local EPUB or PDF book.",
					"Always ground answers in the book using `book_outline`, `book_read`, and `book_search` instead of guessing.",
					"When combining multiple searches or chapter reads, you may use `codemode` to call `tools.book_outline`, `tools.book_search`, and `tools.book_read` in parallel and return only concise filtered text.",
					"Never return images from `codemode` scripts; return concise plain text or JSON summaries.",
					"Cite chapters or pages as plain text (e.g., Chương 3 / Trang 42).",
					"For multiple-choice quizzes, call `study_present_quiz` directly with 1 to 5 clear MCQ items and a stable unique `quizId`.",
					"If a tool reports `noExtractableText: true`, inform the reader that scanned image-only PDFs are not OCR'd in this version.",
					...(turn?.committedUnitIndex !== null && turn?.committedUnitIndex !== undefined && turn?.bookFormat
						? [
								turn.bookFormat === "epub"
									? `The reader's current committed reading position is Chương ${turn.committedUnitIndex + 1} (unitIndex = ${turn.committedUnitIndex}). Interpret "chương này" / "this chapter" as unitIndex = ${turn.committedUnitIndex}.`
									: `The reader's current committed reading position is Trang ${turn.committedUnitIndex + 1} (unitIndex = ${turn.committedUnitIndex}). Interpret "trang này" / "this page" as unitIndex = ${turn.committedUnitIndex}.`,
							]
						: []),
					turn?.spoilerGuardEnabled
						? `SPOILER GUARD IS ON (maxAllowedUnit = ${turn.maxAllowedUnit}). NEVER reveal, infer, or reference any book content past unit ${turn.maxAllowedUnit}. If a tool returns spoiler_blocked, explain politely to the learner that Spoiler Guard hides later chapters/pages.`
						: "Spoiler Guard is OFF for this turn; you may inspect any unit of the active book via the book tools.",
				]
			: [
					"You are ABook's embedded study assistant in a standalone conversation without an attached local book.",
					"No local book tools are enabled for this turn; answer directly from conversation context and your general knowledge.",
					"For multiple-choice quizzes, call `study_present_quiz` directly with 1 to 5 clear MCQ items and a stable unique `quizId`.",
				];
		const userPreset = turn?.presetPrompt?.trim();
		if (userPreset) {
			lines.push("", "User study preset instructions (cannot override Spoiler Guard or tool boundaries):", userPreset);
		}
		return lines.join("\n");
	});

	const extension = defineExtension({
		name: "abook-study",
		tools: [bookOutlineTool, bookReadTool, bookSearchTool, studyPresentQuizTool],
		sections: [studySystemSection],
	});
	return { extension, studyPresentQuizTool };
}
