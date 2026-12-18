import Foundation

/// Transactional per-revision `study_loop.json` store serialized under the same root lock
/// as `FileEPUBRepository`, `FilePDFRepository`, and `AnnotationStore`.
nonisolated struct StudyLoopStore: Sendable {
    static let filename = "study_loop.json"
    static let maxAttempts = 200
    static let maxAnswerChars = 2000

    private struct MetadataImportEnvelope: Decodable {
        let importId: UUID
    }

    let epubsRoot: URL
    let pdfsRoot: URL

    init(
        epubsRoot: URL = AppPaths.epubsRoot(),
        pdfsRoot: URL = AppPaths.pdfsRoot()
    ) {
        self.epubsRoot = epubsRoot
        self.pdfsRoot = pdfsRoot
    }

    func load(format: BookFormat, slug: String, expectedImportId: UUID) throws -> StudyLoopSnapshot {
        try withLockedSidecar(format: format, slug: slug, expectedImportId: expectedImportId) { snapshot, _ in
            snapshot
        }
    }

    func saveProposal(
        _ proposal: StudyLessonProposal,
        format: BookFormat,
        slug: String,
        expectedImportId: UUID,
        now: Date = Date()
    ) throws -> StudyLessonSaveResult {
        let expectedBookKey = "\(format.rawValue):\(slug)"
        guard proposal.bookKey == expectedBookKey,
              proposal.importId == expectedImportId.uuidString
        else {
            throw StudyLoopStoreError.revisionMismatch
        }
        guard Self.isValidProposalInput(proposal) else {
            throw StudyLoopStoreError.invalidData
        }

        return try withLockedSidecar(
            format: format,
            slug: slug,
            expectedImportId: expectedImportId
        ) { snapshot, sidecarURL in
            if let existing = snapshot.lessons.first(where: { $0.sourceProposalKey == proposal.id }) {
                return .existing(existing, snapshot: snapshot)
            }
            let lessonId = UUID()
            let steps = proposal.steps.map { step in
                StudyLessonStep(
                    id: UUID(),
                    title: step.title.trimmingCharacters(in: .whitespacesAndNewlines),
                    checkQuestion: step.checkQuestion.trimmingCharacters(in: .whitespacesAndNewlines),
                    rationale: step.rationale.trimmingCharacters(in: .whitespacesAndNewlines),
                    unitIndex: step.unitIndex,
                    status: .pending
                )
            }
            let lesson = StudyLesson(
                id: lessonId,
                sourceProposalKey: proposal.id,
                goal: proposal.goal.trimmingCharacters(in: .whitespacesAndNewlines),
                steps: steps,
                currentStepIndex: 0,
                createdAt: now,
                updatedAt: now
            )
            let card = StudyPracticeCard(
                id: UUID(),
                lessonId: lessonId,
                prompt: proposal.practicePrompt.prompt.trimmingCharacters(in: .whitespacesAndNewlines),
                rationale: proposal.practicePrompt.rationale.trimmingCharacters(in: .whitespacesAndNewlines),
                unitIndex: proposal.practicePrompt.unitIndex,
                status: .due,
                createdAt: now,
                updatedAt: now
            )
            var next = snapshot
            next.lessons.insert(lesson, at: 0)
            next.practiceCards.insert(card, at: 0)
            try Self.writeSidecar(next, importId: expectedImportId, to: sidecarURL)
            return .created(lesson, card: card, snapshot: next)
        }
    }

    // swiftlint:disable:next function_parameter_count
    func recordStepAttempt(
        format: BookFormat,
        slug: String,
        expectedImportId: UUID,
        lessonId: UUID,
        stepId: UUID,
        learnerAnswer: String?,
        revealedBeforeAttempt: Bool,
        outcome: StudyAttemptOutcome,
        now: Date = Date()
    ) throws -> StudyLoopSnapshot {
        let cleanedAnswer = Self.normalizeAnswer(learnerAnswer)
        return try withLockedSidecar(
            format: format,
            slug: slug,
            expectedImportId: expectedImportId
        ) { snapshot, sidecarURL in
            guard let lessonIdx = snapshot.lessons.firstIndex(where: { $0.id == lessonId }),
                  let stepIdx = snapshot.lessons[lessonIdx].steps.firstIndex(where: { $0.id == stepId })
            else {
                throw StudyLoopStoreError.itemNotFound
            }
            var next = snapshot
            next.lessons[lessonIdx].steps[stepIdx].status = Self.stepStatus(for: outcome)
            next.lessons[lessonIdx].updatedAt = now
            let attempt = StudyAttempt(
                id: UUID(),
                targetKind: .lessonStep,
                targetId: stepId,
                learnerAnswer: cleanedAnswer,
                revealedBeforeAttempt: revealedBeforeAttempt,
                outcome: outcome,
                createdAt: now
            )
            next.attempts = Self.appendCappedAttempt(attempt, to: next.attempts)
            try Self.writeSidecar(next, importId: expectedImportId, to: sidecarURL)
            return next
        }
    }

    func advanceStep(
        format: BookFormat,
        slug: String,
        expectedImportId: UUID,
        lessonId: UUID,
        toStepIndex: Int,
        now: Date = Date()
    ) throws -> StudyLoopSnapshot {
        try withLockedSidecar(
            format: format,
            slug: slug,
            expectedImportId: expectedImportId
        ) { snapshot, sidecarURL in
            guard let lessonIdx = snapshot.lessons.firstIndex(where: { $0.id == lessonId }) else {
                throw StudyLoopStoreError.itemNotFound
            }
            guard snapshot.lessons[lessonIdx].steps.indices.contains(toStepIndex) else {
                throw StudyLoopStoreError.invalidData
            }
            var next = snapshot
            next.lessons[lessonIdx].currentStepIndex = toStepIndex
            next.lessons[lessonIdx].updatedAt = now
            try Self.writeSidecar(next, importId: expectedImportId, to: sidecarURL)
            return next
        }
    }

    // swiftlint:disable:next function_parameter_count
    func recordPracticeAttempt(
        format: BookFormat,
        slug: String,
        expectedImportId: UUID,
        cardId: UUID,
        learnerAnswer: String?,
        revealedBeforeAttempt: Bool,
        outcome: StudyAttemptOutcome,
        now: Date = Date()
    ) throws -> StudyLoopSnapshot {
        let cleanedAnswer = Self.normalizeAnswer(learnerAnswer)
        return try withLockedSidecar(
            format: format,
            slug: slug,
            expectedImportId: expectedImportId
        ) { snapshot, sidecarURL in
            guard let cardIdx = snapshot.practiceCards.firstIndex(where: { $0.id == cardId }) else {
                throw StudyLoopStoreError.itemNotFound
            }
            var next = snapshot
            next.practiceCards[cardIdx].status = (outcome == .understood) ? .understood : .needsReview
            next.practiceCards[cardIdx].updatedAt = now
            let attempt = StudyAttempt(
                id: UUID(),
                targetKind: .practiceCard,
                targetId: cardId,
                learnerAnswer: cleanedAnswer,
                revealedBeforeAttempt: revealedBeforeAttempt,
                outcome: outcome,
                createdAt: now
            )
            next.attempts = Self.appendCappedAttempt(attempt, to: next.attempts)
            try Self.writeSidecar(next, importId: expectedImportId, to: sidecarURL)
            return next
        }
    }

    func deleteLesson(
        format: BookFormat,
        slug: String,
        expectedImportId: UUID,
        lessonId: UUID
    ) throws -> StudyLoopSnapshot {
        try withLockedSidecar(
            format: format,
            slug: slug,
            expectedImportId: expectedImportId
        ) { snapshot, sidecarURL in
            guard let lesson = snapshot.lessons.first(where: { $0.id == lessonId }) else {
                return snapshot
            }
            var removedTargetIds = Set(lesson.steps.map(\.id))
            for card in snapshot.practiceCards where card.lessonId == lessonId {
                removedTargetIds.insert(card.id)
            }
            var next = snapshot
            next.lessons.removeAll { $0.id == lessonId }
            next.practiceCards.removeAll { $0.lessonId == lessonId }
            next.attempts.removeAll { removedTargetIds.contains($0.targetId) }
            try Self.writeSidecar(next, importId: expectedImportId, to: sidecarURL)
            return next
        }
    }
}

private nonisolated extension StudyLoopStore {
    static func isValidProposalInput(_ proposal: StudyLessonProposal) -> Bool {
        (2 ... 4).contains(proposal.steps.count)
            && !proposal.goal.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !proposal.practicePrompt.prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !proposal.practicePrompt.rationale.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && proposal.steps.allSatisfy {
                !$0.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    && !$0.checkQuestion.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    && !$0.rationale.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    && ($0.unitIndex ?? 0) >= 0
            }
            && (proposal.practicePrompt.unitIndex ?? 0) >= 0
    }

    func withLockedSidecar<T>(
        format: BookFormat,
        slug: String,
        expectedImportId: UUID,
        body: (StudyLoopSnapshot, URL) throws -> T
    ) throws -> T {
        guard SlugValidator.isValid(slug) else {
            throw StudyLoopStoreError.invalidSlug
        }
        let root = format == .epub ? epubsRoot : pdfsRoot
        let lock = format == .epub ? EPUBRootLockTable.lock(for: root) : PDFRootLockTable.lock(for: root)
        lock.lock()
        defer { lock.unlock() }

        let bookDir = root.appendingPathComponent(slug, isDirectory: true)
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: bookDir.path, isDirectory: &isDir), isDir.boolValue else {
            throw StudyLoopStoreError.bookNotFound
        }
        let metadataURL = bookDir.appendingPathComponent("metadata.json")
        guard let metaData = try? Data(contentsOf: metadataURL),
              let meta = try? JSONDecoder().decode(MetadataImportEnvelope.self, from: metaData)
        else {
            throw StudyLoopStoreError.bookNotFound
        }
        guard meta.importId == expectedImportId else {
            throw StudyLoopStoreError.revisionMismatch
        }

        let sidecarURL = bookDir.appendingPathComponent(Self.filename)
        let snapshot = try Self.readSidecar(at: sidecarURL, expectedImportId: expectedImportId)
        return try body(snapshot, sidecarURL)
    }

    private static func readSidecar(at url: URL, expectedImportId: UUID) throws -> StudyLoopSnapshot {
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch let error as NSError where isNoSuchFile(error) {
            return .empty
        } catch {
            throw StudyLoopStoreError.corruptSidecar
        }

        let decoded: StudyLoopFile
        do {
            decoded = try JSONDecoder().decode(StudyLoopFile.self, from: data)
        } catch {
            throw StudyLoopStoreError.corruptSidecar
        }
        guard decoded.version == StudyLoopFile.currentVersion else {
            throw StudyLoopStoreError.unsupportedVersion
        }
        guard decoded.importId == expectedImportId else {
            throw StudyLoopStoreError.revisionMismatch
        }
        guard isValidSnapshot(
            lessons: decoded.lessons,
            cards: decoded.practiceCards,
            attempts: decoded.attempts
        ) else {
            throw StudyLoopStoreError.corruptSidecar
        }
        return StudyLoopSnapshot(
            lessons: decoded.lessons,
            practiceCards: decoded.practiceCards,
            attempts: decoded.attempts
        )
    }

    private static func isValidSnapshot(
        lessons: [StudyLesson],
        cards: [StudyPracticeCard],
        attempts: [StudyAttempt]
    ) -> Bool {
        var lessonIds = Set<UUID>()
        var stepIds = Set<UUID>()
        for lesson in lessons {
            guard lessonIds.insert(lesson.id).inserted,
                  !lesson.goal.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  !lesson.steps.isEmpty,
                  lesson.steps.indices.contains(lesson.currentStepIndex)
            else { return false }
            for step in lesson.steps {
                guard stepIds.insert(step.id).inserted,
                      !step.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                      !step.checkQuestion.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                      !step.rationale.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                      (step.unitIndex ?? 0) >= 0
                else { return false }
            }
        }
        var cardIds = Set<UUID>()
        for card in cards {
            guard cardIds.insert(card.id).inserted,
                  !card.prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  !card.rationale.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  (card.unitIndex ?? 0) >= 0
            else { return false }
        }
        var attemptIds = Set<UUID>()
        for attempt in attempts {
            guard attemptIds.insert(attempt.id).inserted else { return false }
        }
        return true
    }

    private static func writeSidecar(_ snapshot: StudyLoopSnapshot, importId: UUID, to url: URL) throws {
        let payload = StudyLoopFile(
            version: StudyLoopFile.currentVersion,
            importId: importId,
            lessons: snapshot.lessons,
            practiceCards: snapshot.practiceCards,
            attempts: snapshot.attempts
        )
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            let data = try encoder.encode(payload)
            try data.write(to: url, options: .atomic)
        } catch {
            throw StudyLoopStoreError.writeFailed
        }
    }

    private static func stepStatus(for outcome: StudyAttemptOutcome) -> StudyStepStatus {
        // swiftlint:disable switch_case_alignment
        switch outcome {
            case .needsReview: .needsReview
            case .understood: .understood
            case .skipped: .skipped
        }
        // swiftlint:enable switch_case_alignment
    }

    private static func appendCappedAttempt(_ attempt: StudyAttempt, to existing: [StudyAttempt]) -> [StudyAttempt] {
        var next = existing
        next.append(attempt)
        if next.count > maxAttempts {
            next = Array(next.suffix(maxAttempts))
        }
        return next
    }

    private static func normalizeAnswer(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return trimmed.count > maxAnswerChars ? String(trimmed.prefix(maxAnswerChars)) : trimmed
    }

    private static func isNoSuchFile(_ error: NSError) -> Bool {
        if error.domain == NSCocoaErrorDomain && error.code == NSFileReadNoSuchFileError {
            return true
        }
        if error.domain == NSPOSIXErrorDomain && error.code == Int(ENOENT) {
            return true
        }
        if let underlying = error.userInfo[NSUnderlyingErrorKey] as? NSError {
            return isNoSuchFile(underlying)
        }
        return false
    }
}
