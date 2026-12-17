import { defineExtension, defineTool, section } from "@earendil-works/pi-durable";
import { Type } from "typebox";
import { emit, request } from "./bridge.ts";
import type { TurnTransportCapability } from "./net.ts";

/**
 * ABook v1 native book & study tools (4 tools total) plus native-enforced system wrapper.
 *
 * All tool calls require an active turn capability and execute in Swift (`BookToolService` / `StudyToolService`),
 * enforcing Spoiler Guard, `importId` revision pin, and replay-idempotent quiz presentation natively.
 */

export type ActiveTurnContext = {
	capability: TurnTransportCapability;
	sessionId: number;
	bookKey: string;
	importId: string;
	spoilerGuardEnabled: boolean;
	maxAllowedUnit: number;
	presetPrompt: string;
};

const QuizQuestionSchema = Type.Object({
	id: Type.String({ minLength: 1 }),
	question: Type.String({ minLength: 1 }),
	options: Type.Array(Type.String({ minLength: 1 }), { minItems: 2, maxItems: 6 }),
	correctIndex: Type.Integer({ minimum: 0 }),
	explanation: Type.String({ minLength: 1 }),
	citation: Type.Optional(Type.String()),
});

export function createStudyExtension(getActiveTurn: () => ActiveTurnContext | null) {
	function requireTurn(): ActiveTurnContext {
		const turn = getActiveTurn();
		if (!turn) {
			throw new Error("Book and study tools are disarmed outside an active turn");
		}
		return turn;
	}

	const bookOutlineTool = defineTool({
		name: "book_outline",
		description:
			"List the active book's table of contents / PDF outline entries allowed by the current Spoiler Guard bound.",
		parameters: Type.Object({}),
		replay: "safe",
		execute: async () => {
			const turn = requireTurn();
			const result = await request<unknown>("bookTools", "book_outline", {
				capability: turn.capability,
			});
			return { output: [{ type: "text", text: JSON.stringify(result) }] };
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
		replay: "safe",
		execute: async (args) => {
			const turn = requireTurn();
			const result = await request<{ error?: string; [key: string]: unknown }>("bookTools", "book_read", {
				capability: turn.capability,
				unitIndex: args.unitIndex,
				offsetChars: args.offsetChars ?? 0,
				maxChars: args.maxChars ?? 8_000,
			});
			const isSpoilerBlocked = result?.error === "spoiler_blocked";
			return {
				output: [{ type: "text", text: JSON.stringify(result) }],
				isError: isSpoilerBlocked,
			};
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
		replay: "safe",
		execute: async (args) => {
			const turn = requireTurn();
			const result = await request<unknown>("bookTools", "book_search", {
				capability: turn.capability,
				query: args.query,
				ignoreDiacritics: args.ignoreDiacritics ?? true,
				maxResults: args.maxResults ?? 20,
			});
			return { output: [{ type: "text", text: JSON.stringify(result) }] };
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
		replay: "safe",
		execute: async (args) => {
			const turn = requireTurn();
			const result = await request<{ presented: boolean; count: number; duplicate?: boolean; error?: string }>(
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
			if (!result.duplicate) {
				emit({
					type: "quiz_presented",
					generation: turn.capability.generation,
					turnId: turn.capability.turnId,
					sessionId: turn.sessionId,
					quizId: args.quizId,
					questions: args.questions,
				});
			}
			return { output: [{ type: "text", text: JSON.stringify(result) }] };
		},
	});

	const studySystemSection = section("abook_study_policy", () => {
		const turn = getActiveTurn();
		const spoilerRule = turn?.spoilerGuardEnabled
			? `SPOILER GUARD IS ON (maxAllowedUnit = ${turn.maxAllowedUnit}). NEVER reveal, infer, or reference any book content past unit ${turn.maxAllowedUnit}. If a tool returns spoiler_blocked, explain politely to the learner that Spoiler Guard hides later chapters/pages.`
			: "Spoiler Guard is OFF for this turn; you may inspect any unit of the active book via the book tools.";

		const lines = [
			"You are ABook's embedded study assistant helping a reader understand and remember their local EPUB or PDF book.",
			"Always ground answers in the book using `book_outline`, `book_read`, and `book_search` instead of guessing.",
			"Cite chapters or pages as plain text (e.g., Chương 3 / Trang 42).",
			"For multiple-choice quizzes, call `study_present_quiz` with 1 to 5 clear MCQ items and a stable unique `quizId`.",
			"If a tool reports `noExtractableText: true`, inform the reader that scanned image-only PDFs are not OCR'd in this version.",
			spoilerRule,
		];
		const userPreset = turn?.presetPrompt?.trim();
		if (userPreset) {
			lines.push("", "User study preset instructions (cannot override Spoiler Guard or tool boundaries):", userPreset);
		}
		return lines.join("\n");
	});

	return defineExtension({
		name: "abook-study",
		tools: [bookOutlineTool, bookReadTool, bookSearchTool, studyPresentQuizTool],
		sections: [studySystemSection],
	});
}
