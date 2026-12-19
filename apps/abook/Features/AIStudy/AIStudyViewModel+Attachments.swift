import Foundation

extension AIStudyViewModel {
    func resolveAttachmentStatus(for att: BookAttachment) -> StudyAttachmentStatus {
        if !isStandaloneMode, att.bookKey == bookKey {
            if isBookDeleted {
                return .missingBook(attachment: att)
            }
            if isBookRevisionStale || att.importId != currentImportId {
                let resolved = StudyAttachmentResolver.resolveStatus(
                    for: att,
                    epubRepository: epubRepository,
                    pdfRepository: pdfRepository
                )
                if case .live = resolved, att.importId != currentImportId {
                    return .staleRevision(
                        attachment: att,
                        liveImportId: currentImportId,
                        liveTitle: bookTitle
                    )
                }
                return resolved
            }
            return .live(attachment: att, currentTitle: bookTitle)
        }
        return StudyAttachmentResolver.resolveStatus(
            for: att,
            epubRepository: epubRepository,
            pdfRepository: pdfRepository
        )
    }

    var canAttachMoreBooks: Bool {
        guard sessionKind != .followUp else { return false }
        guard let session = selectedSession else { return false }
        return session.attachments.count < BookAttachment.maxPerConversation
    }

    var attachedBookKeys: Set<String> {
        Set(selectedSession?.attachments.map(\.bookKey) ?? [])
    }

    func canUpgradeAttachment(_ status: StudyAttachmentStatus) -> Bool {
        guard case let .staleRevision(att, liveImportId, _) = status else { return false }
        if !isStandaloneMode, att.bookKey == bookKey {
            return !isBookRevisionStale && liveImportId == currentImportId
        }
        return true
    }

    var canUpgradeStaleAttachmentInPlace: Bool {
        attachmentStatuses.contains { canUpgradeAttachment($0) }
    }

    var currentAttachmentSignature: String {
        let sessionPart = selectedSessionId.map(String.init) ?? "none"
        let nextPart = selectedSession?.nextAttachmentAliasIndex ?? 0
        let attachmentsPart = (selectedSession?.attachments ?? [])
            .map { "\($0.alias):\($0.bookKey):\($0.importId):\($0.spoilerGuardEnabled ? 1 : 0)" }
            .joined(separator: ",")
        return "\(sessionPart)|\(nextPart)|\(attachmentsPart)"
    }

    func resolveSourceJump(for source: StudySourceReference) -> StudySourcePeekRequest? {
        _ = libraryVersion
        if !isStandaloneMode, source.bookKey == bookKey, isBookDeleted {
            return nil
        }
        return StudyAttachmentResolver.resolveSourceJump(
            for: source,
            epubRepository: epubRepository,
            pdfRepository: pdfRepository
        )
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
            lessonProposals = snap.lessonProposals
            refreshSavedProposalKeys()
            hasMoreOlderTranscript = snap.hasMoreOlder
            if let oldest = snap.oldestEntryId {
                oldestTranscriptEntryId = oldest
            }
        } catch {
            guard transcriptLoadGeneration == gen else { return }
            errorMessage = error.localizedDescription
        }
    }

    func requestDetachBook(_ attachment: BookAttachment? = nil) {
        guard !isStreaming,
              !isUpdatingAttachment,
              let att = attachment ?? selectedSession?.primaryAttachment
        else { return }
        pendingAttachmentMutation = .detach(att)
    }

    func requestUpgradeAttachment(_ status: StudyAttachmentStatus? = nil) {
        guard !isStreaming, !isUpdatingAttachment else { return }
        let target = status ?? attachmentStatuses.first { canUpgradeAttachment($0) }
        guard let target,
              canUpgradeAttachment(target),
              case let .staleRevision(att, liveImportId, liveTitle) = target
        else { return }
        pendingAttachmentMutation = .upgradeRevision(
            attachment: att,
            liveImportId: liveImportId,
            liveTitle: liveTitle
        )
    }

    func cancelPendingAttachmentMutation() {
        pendingAttachmentMutation = nil
    }

    @discardableResult
    func toggleSpoilerGuard(for attachment: BookAttachment, enabled: Bool) async -> Bool {
        guard let session = selectedSession,
              !isStreaming,
              !isUpdatingAttachment,
              attachment.spoilerGuardEnabled != enabled
        else { return false }
        isUpdatingAttachment = true
        errorMessage = nil
        var succeeded = false
        do {
            let updated = try await coordinator.updateAttachments(
                sessionId: session.id,
                expectedAliases: session.attachments.map(\.alias),
                expectedNextAliasIndex: session.nextAttachmentAliasIndex,
                fencedBookKeys: [attachment.bookKey],
                action: .setSpoilerGuard(
                    alias: attachment.alias,
                    enabled: enabled
                )
            )
            applyUpdatedSessionAfterAttachmentEdit(updated, preservePassage: !enabled)
            succeeded = true
        } catch {
            errorMessage = error.localizedDescription
        }
        isUpdatingAttachment = false
        await drainPendingSessionRefreshIfIdle()
        return succeeded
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
            let expectedAliases = session.attachments.map(\.alias)
            // swiftlint:disable switch_case_alignment
            switch mutation {
                case let .detach(att):
                    updated = try await coordinator.updateAttachments(
                        sessionId: session.id,
                        expectedAliases: expectedAliases,
                        expectedNextAliasIndex: session.nextAttachmentAliasIndex,
                        fencedBookKeys: [att.bookKey],
                        action: .detach(alias: att.alias)
                    )
                case let .upgradeRevision(att, liveImportId, liveTitle):
                    if !isStandaloneMode, att.bookKey == bookKey,
                       isBookRevisionStale || liveImportId != currentImportId
                    { // swiftlint:disable:this opening_brace
                        errorMessage = BookToolError.revisionMismatch.localizedDescription
                        return
                    }
                    updated = try await coordinator.updateAttachments(
                        sessionId: session.id,
                        expectedAliases: expectedAliases,
                        expectedNextAliasIndex: session.nextAttachmentAliasIndex,
                        fencedBookKeys: [att.bookKey],
                        action: .upgradeRevision(
                            alias: att.alias,
                            newImportId: liveImportId,
                            newTitle: liveTitle,
                            spoilerGuardEnabled: true
                        )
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
              session.attachments.count < BookAttachment.maxPerConversation,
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
                    maxAllowedUnit: max(0, progressStore.position(for: book)?.spineIndex ?? 0),
                    bookTitle: book.title
                )
                title = book.title
            case let .pdf(book):
                context = TurnBookContext(
                    format: .pdf,
                    slug: book.id,
                    importId: book.importId.uuidString,
                    spoilerGuardEnabled: true,
                    maxAllowedUnit: max(0, progressStore.pdfPosition(for: book)?.pageIndex ?? 0),
                    bookTitle: book.title
                )
                title = book.title
        }
        // swiftlint:enable switch_case_alignment

        guard !session.attachments.contains(where: { $0.bookKey == context.bookKey }) else {
            return
        }

        do {
            let updated = try await coordinator.updateAttachments(
                sessionId: session.id,
                expectedAliases: session.attachments.map(\.alias),
                expectedNextAliasIndex: session.nextAttachmentAliasIndex,
                fencedBookKeys: [context.bookKey],
                action: .attach(context: context, title: title)
            )
            applyUpdatedSessionAfterAttachmentEdit(updated)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func applyUpdatedSessionAfterAttachmentEdit(
        _ updated: StudySessionSummary,
        preservePassage: Bool = false
    ) {
        if !preservePassage, sessionKind != .learn {
            attachedPassage = nil
        }
        pendingSpoilerPassage = nil
        pendingConsentAction = nil
        pendingConsentAttachmentSignature = nil
        outboundConsentProvider = nil
        showOutboundConsentAlert = false
        isSessionInterrupted = updated.learning?.pendingQuestion == nil && updated.interruptedTurn != nil
        spoilerGuardEnabled = updated.spoilerGuardEnabled
        if let idx = sessions.firstIndex(where: { $0.id == updated.id }) {
            sessions[idx] = updated
        } else {
            sessions.insert(updated, at: 0)
        }
        refreshAttachmentStatus()
        if sessionKind == .learn {
            _ = validateAttachedPassage(attachedPassage, contexts: makeTurnContexts())
        }
    }

    func validateAttachedPassage(_ passage: PassageSelection?, contexts: [TurnBookContext]) -> Bool {
        guard let passage else { return true }
        guard let context = contexts.first(where: {
            $0.bookKey == passage.bookKey && $0.importId == passage.importId
        }) else {
            if sessionKind != .learn {
                attachedPassage = nil
            }
            errorMessage = BookToolError.revisionMismatch.localizedDescription
            return false
        }
        let result = bookToolService.validatePassageSelection(
            context: context,
            unitIndex: passage.unitIndex,
            selectedText: passage.text
        )
        // swiftlint:disable switch_case_alignment
        switch result {
            case .allowed:
                return true
            case .spoilerBlocked:
                pendingSpoilerPassage = passage
                return false
            case .witnessMismatch:
                if sessionKind != .learn {
                    attachedPassage = nil
                }
                errorMessage = String(
                    localized: "ai.error.passageMismatch",
                    defaultValue: "Đoạn trích không khớp với nội dung chương/trang hiện tại."
                )
                return false
            case .revisionMismatch:
                if sessionKind != .learn {
                    attachedPassage = nil
                }
                errorMessage = BookToolError.revisionMismatch.localizedDescription
                return false
        }
        // swiftlint:enable switch_case_alignment
    }

    func makeTurnContexts(forSessionCreation: Bool = false) -> [TurnBookContext] {
        if let session = selectedSession, !forSessionCreation {
            return session.attachments.compactMap { att in
                if !isStandaloneMode, att.bookKey == bookKey, att.importId == currentImportId {
                    return TurnBookContext(
                        format: format,
                        slug: slug,
                        importId: currentImportId,
                        spoilerGuardEnabled: att.spoilerGuardEnabled,
                        maxAllowedUnit: committedSpoilerUnit,
                        attachmentAlias: att.alias,
                        bookTitle: bookTitle
                    )
                }
                let unit = StudyAttachmentResolver.resolveCommittedUnit(
                    for: att,
                    epubRepository: epubRepository,
                    pdfRepository: pdfRepository,
                    progressStore: progressStore
                )
                let liveTitle = attachmentStatuses
                    .first { $0.attachment?.alias == att.alias }?
                    .displayTitle
                return StudyAttachmentResolver.makeLiveTurnContext(
                    for: att,
                    spoilerGuardEnabled: att.spoilerGuardEnabled,
                    committedUnit: unit,
                    bookTitle: liveTitle
                )
            }
        }
        guard !isStandaloneMode else { return [] }
        let context = TurnBookContext(
            format: format,
            slug: slug,
            importId: currentImportId,
            spoilerGuardEnabled: spoilerGuardEnabled,
            maxAllowedUnit: committedSpoilerUnit,
            attachmentAlias: nil,
            bookTitle: bookTitle
        )
        return [context]
    }

    func makeTurnContext(forSessionCreation: Bool = false) -> TurnBookContext? {
        makeTurnContexts(forSessionCreation: forSessionCreation).first
    }

    var readOnlyStatusMessage: String {
        if attachmentStatuses.contains(where: {
            if case .missingBook = $0 {
                return true
            }
            return false
        }) {
            return String(
                localized: "ai.error.missingAttachedBook",
                defaultValue: "Sách đính kèm không còn trên máy. Hãy gỡ đính kèm để tiếp tục trò chuyện."
            )
        }
        if attachmentStatuses.contains(where: {
            if case .repositoryError = $0 {
                return true
            }
            return false
        }) {
            return String(
                localized: "ai.error.bookReadFailed",
                defaultValue: "Không thể đọc sách đính kèm. Vui lòng thử lại sau."
            )
        }
        return String(
            localized: "ai.error.readOnlyRevision",
            defaultValue: """
            Phiên này thuộc bản sách cũ và chỉ có thể xem. Hãy cập nhật bản mới hoặc tạo phiên mới.
            """
        )
    }

    func makeUserSources(
        action: PendingAISendAction,
        passage: PassageSelection?,
        contexts: [TurnBookContext]
    ) -> [StudySourceReference] {
        guard action == .draft,
              let passage,
              let matched = contexts.first(where: {
                  $0.bookKey == passage.bookKey && $0.importId == passage.importId
              })
        else { return [] }
        let ref = StudySourceReference(
            bookKey: passage.bookKey,
            importId: passage.importId,
            unitIndex: passage.unitIndex,
            title: nil,
            bookTitle: matched.bookTitle.isEmpty ? nil : matched.bookTitle,
            format: matched.format
        )
        return [ref]
    }

    func composeUserPrompt(draft: String, passage: PassageSelection?) -> String {
        guard let passage else { return draft }
        let unitLabel = passage.bookKey.hasPrefix("epub:")
            ? String(localized: "ai.passage.chapterUnit", defaultValue: "Chương \(passage.unitIndex + 1)")
            : String(localized: "ai.passage.pageUnit", defaultValue: "Trang \(passage.unitIndex + 1)")
        var headerBlock = "> [\(unitLabel)] \(passage.text)"
        if let note = passage.noteText?.trimmingCharacters(in: .whitespacesAndNewlines), !note.isEmpty {
            let notePrefix = String(localized: "ai.passage.notePrefix", defaultValue: "Ghi chú của tôi:")
            headerBlock += "\n\n\(notePrefix) \(note)"
        }
        if draft.isEmpty {
            let defaultQuestion = String(
                localized: "ai.passage.defaultPrompt",
                defaultValue: "Hãy giải thích đoạn trích này."
            )
            return "\(headerBlock)\n\n\(defaultQuestion)"
        }
        return "\(headerBlock)\n\n\(draft)"
    }
}
