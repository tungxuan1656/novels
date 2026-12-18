// swiftlint:disable trailing_comma
import Foundation

nonisolated struct StudyArmedBookScope: Equatable, Sendable {
    let alias: String
    let bookKey: String
    let importId: String
    let totalUnits: Int
    let maxAllowedUnit: Int
    let spoilerGuardEnabled: Bool
}

extension StudyToolService {
    private enum LessonBounds {
        static let maxProposalIdChars = 80
        static let maxItemIdChars = 64
        static let maxGoalChars = 300
        static let maxTitleChars = 120
        static let maxPromptChars = 500
        static let maxRationaleChars = 1200
    }

    func lessons(forSessionId sessionId: Int) -> [StudyLessonProposal] {
        guard let current = try? loadLessonsFromDiskIfPresent() else {
            return []
        }
        lessonRecords = current
        return current.values
            .filter { $0.sessionId == sessionId }
            .sorted { $0.proposalId < $1.proposalId }
    }

    func validateLessonStoreForDeletion() throws {
        lessonRecords = try loadLessonsFromDiskIfPresent()
    }

    func deleteLessons(forSessionIds sessionIds: Set<Int>) throws {
        guard !sessionIds.isEmpty else { return }
        let current = try loadLessonsFromDiskIfPresent()
        lessonRecords = current
        let updated = current.filter { !sessionIds.contains($0.value.sessionId) }
        guard updated.count != current.count else { return }
        try persistLessonsToDisk(updated)
        lessonRecords = updated
    }

    func proposeLesson(params: [String: Any], armed: ArmedTurn) -> [String: Any] {
        if let requestedSessionId = Self.exactInt(params["sessionId"]), requestedSessionId != armed.sessionId {
            return ["presented": false, "error": "session_mismatch"]
        }
        guard let book = Self.resolveBookScope(rawBookId: params["bookId"], armedBooks: armed.armedBooks) else {
            let code = armed.armedBooks.isEmpty ? "no_book_attached"
                : (params["bookId"] == nil ? "book_id_required" : "unknown_book_id")
            return ["presented": false, "error": code]
        }
        guard let proposalId = Self.trimmedBounded(params["proposalId"], max: LessonBounds.maxProposalIdChars),
              let goal = Self.trimmedBounded(params["goal"], max: LessonBounds.maxGoalChars),
              let rawSteps = params["steps"] as? [[String: Any]],
              (2 ... 4).contains(rawSteps.count),
              let rawPractice = params["practicePrompt"] as? [String: Any]
        else {
            return ["presented": false, "error": "invalid_lesson_payload"]
        }

        guard let steps = Self.parseSteps(rawSteps),
              let practice = Self.parsePractice(rawPractice)
        else {
            return ["presented": false, "error": "invalid_lesson_payload"]
        }

        if let unitError = Self.validateProposalUnits(steps: steps, practice: practice, book: book) {
            return unitError
        }

        let current: [String: StudyLessonProposal]
        do {
            current = try loadLessonsFromDiskIfPresent()
            lessonRecords = current
        } catch {
            return ["presented": false, "error": "store_unreadable"]
        }

        let proposal = StudyLessonProposal(
            sessionId: armed.sessionId,
            proposalId: proposalId,
            bookKey: book.bookKey,
            importId: book.importId,
            goal: goal,
            steps: steps,
            practicePrompt: practice
        )
        return persistOrReplay(proposal, in: current)
    }

    private func persistOrReplay(
        _ proposal: StudyLessonProposal,
        in current: [String: StudyLessonProposal]
    ) -> [String: Any] {
        let key = proposal.id
        if let existing = current[key] {
            if existing.matchesReplay(proposal) {
                return [
                    "presented": true,
                    "duplicate": true,
                    "proposalId": proposal.proposalId,
                    "stepCount": proposal.steps.count,
                ]
            }
            return ["presented": false, "error": "conflicting_proposal_id"]
        }

        var updated = current
        updated[key] = proposal
        do {
            try persistLessonsToDisk(updated)
        } catch {
            return ["presented": false, "error": "persistence_failed"]
        }
        lessonRecords = updated
        return [
            "presented": true,
            "duplicate": false,
            "proposalId": proposal.proposalId,
            "stepCount": proposal.steps.count,
        ]
    }

    private static func validateProposalUnits(
        steps: [StudyLessonProposalStep],
        practice: StudyLessonProposalPractice,
        book: StudyArmedBookScope
    ) -> [String: Any]? {
        let unitIndices = steps.compactMap(\.unitIndex) + (practice.unitIndex.map { [$0] } ?? [])
        for unitIndex in unitIndices {
            guard unitIndex >= 0, unitIndex < book.totalUnits else {
                return ["presented": false, "error": "unit_out_of_range", "totalUnits": book.totalUnits]
            }
            if book.spoilerGuardEnabled, unitIndex > book.maxAllowedUnit {
                return ["presented": false, "error": "spoiler_blocked", "maxAllowedUnit": book.maxAllowedUnit]
            }
        }
        return nil
    }

    func loadLessonsFromDiskIfPresent() throws -> [String: StudyLessonProposal] {
        let data: Data
        do {
            data = try Data(contentsOf: lessonStoreURL)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return [:]
        } catch let error as NSError where error.domain == NSPOSIXErrorDomain && error.code == Int(ENOENT) {
            return [:]
        }
        return try JSONDecoder().decode([String: StudyLessonProposal].self, from: data)
    }

    private func persistLessonsToDisk(_ snapshot: [String: StudyLessonProposal]) throws {
        let dir = lessonStoreURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(snapshot)
        try data.write(to: lessonStoreURL, options: .atomic)
    }

    private static func resolveBookScope(
        rawBookId: Any?,
        armedBooks: [StudyArmedBookScope]
    ) -> StudyArmedBookScope? {
        guard !armedBooks.isEmpty else { return nil }
        if rawBookId == nil || rawBookId is NSNull {
            return armedBooks.count == 1 ? armedBooks[0] : nil
        }
        guard let alias = (rawBookId as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !alias.isEmpty
        else { return nil }
        return armedBooks.first { $0.alias == alias }
    }

    private static func parseSteps(_ rawSteps: [[String: Any]]) -> [StudyLessonProposalStep]? {
        var parsed: [StudyLessonProposalStep] = []
        var seenIds = Set<String>()
        for raw in rawSteps {
            guard let id = trimmedBounded(raw["id"], max: LessonBounds.maxItemIdChars),
                  seenIds.insert(id).inserted,
                  let title = trimmedBounded(raw["title"], max: LessonBounds.maxTitleChars),
                  let checkQuestion = trimmedBounded(raw["checkQuestion"], max: LessonBounds.maxPromptChars),
                  let rationale = trimmedBounded(raw["rationale"], max: LessonBounds.maxRationaleChars)
            else { return nil }
            let unitIndex: Int?
            if let rawUnit = raw["unitIndex"], !(rawUnit is NSNull) {
                guard let exact = exactInt(rawUnit) else { return nil }
                unitIndex = exact
            } else {
                unitIndex = nil
            }
            parsed.append(StudyLessonProposalStep(
                id: id,
                title: title,
                checkQuestion: checkQuestion,
                rationale: rationale,
                unitIndex: unitIndex
            ))
        }
        return parsed
    }

    private static func parsePractice(_ raw: [String: Any]) -> StudyLessonProposalPractice? {
        guard let id = trimmedBounded(raw["id"], max: LessonBounds.maxItemIdChars),
              let prompt = trimmedBounded(raw["prompt"], max: LessonBounds.maxPromptChars),
              let rationale = trimmedBounded(raw["rationale"], max: LessonBounds.maxRationaleChars)
        else { return nil }
        let unitIndex: Int?
        if let rawUnit = raw["unitIndex"], !(rawUnit is NSNull) {
            guard let exact = exactInt(rawUnit) else { return nil }
            unitIndex = exact
        } else {
            unitIndex = nil
        }
        return StudyLessonProposalPractice(
            id: id,
            prompt: prompt,
            rationale: rationale,
            unitIndex: unitIndex
        )
    }

    private static func trimmedBounded(_ raw: Any?, max: Int) -> String? {
        guard let str = raw as? String else { return nil }
        let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= max else { return nil }
        return trimmed
    }

    private static func exactInt(_ raw: Any?) -> Int? {
        guard let raw else { return nil }
        if type(of: raw) == Bool.self {
            return nil
        }
        if let number = raw as? NSNumber {
            guard CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
            let doubleVal = number.doubleValue
            guard doubleVal.isFinite, floor(doubleVal) == doubleVal,
                  doubleVal >= Double(Int.min), doubleVal <= Double(Int.max)
            else { return nil }
            return Int(doubleVal)
        }
        return raw as? Int
    }
}

// swiftlint:enable trailing_comma
