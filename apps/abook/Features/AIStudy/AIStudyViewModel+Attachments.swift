import Foundation

extension AIStudyViewModel {
    var canUpgradeStaleAttachmentInPlace: Bool {
        guard case let .staleRevision(_, liveImportId, _) = activeAttachmentStatus else { return false }
        if isStandaloneMode {
            return true
        }
        return !isBookRevisionStale && liveImportId == currentImportId
    }

    var currentAttachmentSignature: String {
        let sessionPart = selectedSessionId.map(String.init) ?? "none"
        let aliasPart = selectedSession?.primaryAttachment?.alias ?? "none"
        let nextPart = selectedSession?.nextAttachmentAliasIndex ?? 0
        return "\(sessionPart)|\(aliasPart)|\(nextPart)"
    }

    func selectQuizOption(quizId: String, questionId: String, optionIndex: Int) {
        quizSelections["\(quizId)::\(questionId)"] = optionIndex
    }

    func selectedOption(quizId: String, questionId: String) -> Int? {
        quizSelections["\(quizId)::\(questionId)"]
    }

    func resetQuiz(_ quiz: StudyQuizPresentation) {
        for question in quiz.questions {
            quizSelections.removeValue(forKey: "\(quiz.id)::\(question.id)")
        }
    }

    func loadOlderTranscriptPage() async {
        guard let sessionId = selectedSessionId,
              hasMoreOlderTranscript,
              let beforeEntryId = oldestTranscriptEntryId,
              !isLoadingTranscript,
              !isLoadingOlderTranscript,
              !isStreaming
        else { return }

        let gen = transcriptLoadGeneration
        isLoadingOlderTranscript = true
        defer { isLoadingOlderTranscript = false }

        do {
            let snap = try await coordinator.transcript(
                sessionId: sessionId,
                limit: Self.transcriptPageSize,
                beforeEntryId: beforeEntryId
            )
            guard transcriptLoadGeneration == gen, selectedSessionId == sessionId else { return }
            guard snap.session != nil else { return }
            let existingIds = Set(transcriptItems.map(\.id))
            let older = snap.items.filter { !existingIds.contains($0.id) }
            transcriptItems = older + transcriptItems
            quizzes = snap.quizzes
            hasMoreOlderTranscript = snap.hasMoreOlder
            if let oldest = snap.oldestEntryId {
                oldestTranscriptEntryId = oldest
            }
        } catch {
            guard transcriptLoadGeneration == gen else { return }
            errorMessage = error.localizedDescription
        }
    }

    func requestDetachBook() {
        guard !isStreaming, !isUpdatingAttachment, let att = selectedSession?.primaryAttachment else { return }
        pendingAttachmentMutation = .detach(att)
    }

    func requestUpgradeAttachment() {
        guard !isStreaming, !isUpdatingAttachment, canUpgradeStaleAttachmentInPlace else { return }
        if case let .staleRevision(att, liveImportId, liveTitle) = activeAttachmentStatus {
            pendingAttachmentMutation = .upgradeRevision(
                attachment: att,
                liveImportId: liveImportId,
                liveTitle: liveTitle
            )
        }
    }

    func cancelPendingAttachmentMutation() {
        pendingAttachmentMutation = nil
    }

    func confirmPendingAttachmentMutation(
        _ explicitMutation: PendingAttachmentMutation? = nil,
        expectedSession: StudySessionSummary? = nil
    ) async {
        guard let mutation = explicitMutation ?? pendingAttachmentMutation,
              let session = expectedSession ?? selectedSession,
              !isStreaming,
              !isUpdatingAttachment
        else { return }
        pendingAttachmentMutation = nil
        isUpdatingAttachment = true
        errorMessage = nil
        await performPendingAttachmentMutation(mutation, session: session)
        isUpdatingAttachment = false
        await drainPendingSessionRefreshIfIdle()
    }

    private func performPendingAttachmentMutation(
        _ mutation: PendingAttachmentMutation,
        session: StudySessionSummary
    ) async {
        do {
            let updated: StudySessionSummary
            // swiftlint:disable switch_case_alignment
            switch mutation {
                case let .detach(att):
                    updated = try await coordinator.updateAttachment(
                        sessionId: session.id,
                        expectedAlias: att.alias,
                        expectedNextAliasIndex: session.nextAttachmentAliasIndex,
                        oldBookKey: att.bookKey,
                        newContext: nil,
                        newBookTitle: ""
                    )
                case let .upgradeRevision(att, liveImportId, liveTitle):
                    guard isStandaloneMode || (!isBookRevisionStale && liveImportId == currentImportId) else {
                        errorMessage = BookToolError.revisionMismatch.localizedDescription
                        return
                    }
                    guard let format = att.format, let slug = att.slug else {
                        throw BookToolError.bookNotFound
                    }
                    let newContext = TurnBookContext(
                        format: format,
                        slug: slug,
                        importId: liveImportId,
                        spoilerGuardEnabled: true,
                        maxAllowedUnit: 0
                    )
                    updated = try await coordinator.updateAttachment(
                        sessionId: session.id,
                        expectedAlias: att.alias,
                        expectedNextAliasIndex: session.nextAttachmentAliasIndex,
                        oldBookKey: att.bookKey,
                        newContext: newContext,
                        newBookTitle: liveTitle
                    )
            }
            // swiftlint:enable switch_case_alignment
            applyUpdatedSessionAfterAttachmentEdit(updated)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func attachBook(_ item: LibraryItem) async {
        guard let session = selectedSession,
              session.primaryAttachment == nil,
              !isStreaming,
              !isUpdatingAttachment
        else { return }
        isUpdatingAttachment = true
        errorMessage = nil
        await performAttachBook(item, session: session)
        isUpdatingAttachment = false
        await drainPendingSessionRefreshIfIdle()
    }

    private func performAttachBook(_ item: LibraryItem, session: StudySessionSummary) async {
        let context: TurnBookContext
        let title: String
        // swiftlint:disable switch_case_alignment
        switch item {
            case let .epub(book):
                context = TurnBookContext(
                    format: .epub,
                    slug: book.id,
                    importId: book.importId.uuidString,
                    spoilerGuardEnabled: true,
                    maxAllowedUnit: max(0, progressStore.position(for: book)?.spineIndex ?? 0)
                )
                title = book.title
            case let .pdf(book):
                context = TurnBookContext(
                    format: .pdf,
                    slug: book.id,
                    importId: book.importId.uuidString,
                    spoilerGuardEnabled: true,
                    maxAllowedUnit: max(0, progressStore.pdfPosition(for: book)?.pageIndex ?? 0)
                )
                title = book.title
        }
        // swiftlint:enable switch_case_alignment

        do {
            let updated = try await coordinator.updateAttachment(
                sessionId: session.id,
                expectedAlias: nil,
                expectedNextAliasIndex: session.nextAttachmentAliasIndex,
                oldBookKey: nil,
                newContext: context,
                newBookTitle: title
            )
            applyUpdatedSessionAfterAttachmentEdit(updated)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func applyUpdatedSessionAfterAttachmentEdit(_ updated: StudySessionSummary) {
        attachedPassage = nil
        pendingSpoilerPassage = nil
        pendingConsentAction = nil
        pendingConsentAttachmentSignature = nil
        outboundConsentProvider = nil
        showOutboundConsentAlert = false
        isSessionInterrupted = false
        spoilerGuardEnabled = updated.spoilerGuardEnabled
        if let idx = sessions.firstIndex(where: { $0.id == updated.id }) {
            sessions[idx] = updated
        } else {
            sessions.insert(updated, at: 0)
        }
        refreshAttachmentStatus()
    }
}
