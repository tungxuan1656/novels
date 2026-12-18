import Foundation

// MARK: - Book Import Transactions (EPUB & PDF)

extension LibraryViewModel {
    func importBook(from sourceURL: URL) async {
        let ext = sourceURL.pathExtension.lowercased()
        if ext == "pdf" {
            await importPDF(from: sourceURL)
        } else {
            await importEPUB(from: sourceURL)
        }
    }

    func importEPUB(from sourceURL: URL) async {
        guard !isImportBusy else {
            toast.show(externalOpenBusyMessage, type: .info)
            return
        }
        guard !hasActiveModal else {
            toast.show(externalOpenBusyMessage, type: .info)
            return
        }
        epubImportPhase = .staging

        let repo = epubRepository
        let stageTask = Task.detached(priority: .userInitiated) {
            try repo.stageImport(from: sourceURL)
        }
        do {
            let staged = try await withTaskCancellationHandler {
                try await stageTask.value
            } onCancel: {
                stageTask.cancel()
            }
            if staged.existingDestination != .none {
                pendingStagingInfo = (staged.stagingDirectory, .epub)
                epubImportPhase = .awaitingOverwrite(staged)
                isOverwriteAlertPresented = true
                return
            }
            let bookKey = BookFormat.epub.bookKey(slug: staged.book.id)
            guard sessionCleanup.reserveBookMutation(bookKey: bookKey) else {
                epubRepository.discardImport(staged)
                epubImportPhase = .idle
                toast.show(externalOpenBusyMessage, type: .info)
                return
            }
            defer { sessionCleanup.releaseBookMutation(bookKey: bookKey) }

            epubImportPhase = .committing
            try epubRepository.commitImport(staged)
            epubImportPhase = .idle
            toast.show(
                String(localized: "library.import.success", defaultValue: "Đã nhập sách EPUB"),
                type: .success
            )
            invalidate()
            notifyLibraryChanged()
            await load()
        } catch is CancellationError {
            epubImportPhase = .idle
        } catch let error as EPUBError {
            epubImportPhase = .idle
            toast.show(error.userMessage, type: .error)
            if error == .destinationChanged {
                invalidate()
                await load()
            }
        } catch {
            epubImportPhase = .idle
            toast.show(EPUBError.invalidArchive.userMessage, type: .error)
        }
    }

    func importPDF(from sourceURL: URL) async {
        guard !isImportBusy else {
            toast.show(externalOpenBusyMessage, type: .info)
            return
        }
        guard !hasActiveModal else {
            toast.show(externalOpenBusyMessage, type: .info)
            return
        }
        epubImportPhase = .staging

        let repo = pdfRepository
        let stageTask = Task.detached(priority: .userInitiated) {
            try repo.stageImport(from: sourceURL)
        }
        do {
            let staged = try await withTaskCancellationHandler {
                try await stageTask.value
            } onCancel: {
                stageTask.cancel()
            }
            if staged.existingDestination != .none {
                pendingStagingInfo = (staged.stagingDirectory, .pdf)
                epubImportPhase = .awaitingPDFOverwrite(staged)
                isOverwriteAlertPresented = true
                return
            }
            let bookKey = BookFormat.pdf.bookKey(slug: staged.book.id)
            guard sessionCleanup.reserveBookMutation(bookKey: bookKey) else {
                pdfRepository.discardImport(staged)
                epubImportPhase = .idle
                toast.show(externalOpenBusyMessage, type: .info)
                return
            }
            defer { sessionCleanup.releaseBookMutation(bookKey: bookKey) }

            epubImportPhase = .committing
            try pdfRepository.commitImport(staged)
            epubImportPhase = .idle
            toast.show(
                String(localized: "library.import.pdfSuccess", defaultValue: "Đã nhập sách PDF"),
                type: .success
            )
            invalidate()
            notifyLibraryChanged()
            await load()
        } catch is CancellationError {
            epubImportPhase = .idle
        } catch let error as PDFError {
            epubImportPhase = .idle
            toast.show(error.userMessage, type: .error)
            if error == .destinationChanged {
                invalidate()
                await load()
            }
        } catch {
            epubImportPhase = .idle
            toast.show(PDFError.invalidPDF.userMessage, type: .error)
        }
    }

    func confirmOverwriteEPUB() {
        isOverwriteAlertPresented = false
        // swiftlint:disable switch_case_alignment
        switch epubImportPhase {
            case let .awaitingOverwrite(staged):
                commitOverwrittenEPUB(staged)
            case let .awaitingPDFOverwrite(staged):
                commitOverwrittenPDF(staged)
            default:
                return
        }
        // swiftlint:enable switch_case_alignment
    }

    func cancelOverwriteEPUB() {
        isOverwriteAlertPresented = false
        // swiftlint:disable switch_case_alignment
        switch epubImportPhase {
            case let .awaitingOverwrite(staged):
                pendingStagingInfo = nil
                epubImportPhase = .idle
                epubRepository.discardImport(staged)
            case let .awaitingPDFOverwrite(staged):
                pendingStagingInfo = nil
                epubImportPhase = .idle
                pdfRepository.discardImport(staged)
            default:
                return
        }
        // swiftlint:enable switch_case_alignment
    }

    private func commitOverwrittenEPUB(_ staged: StagedEPUBImport) {
        let bookKey = BookFormat.epub.bookKey(slug: staged.book.id)
        guard sessionCleanup.reserveBookMutation(bookKey: bookKey) else {
            epubRepository.discardImport(staged)
            pendingStagingInfo = nil
            epubImportPhase = .idle
            toast.show(externalOpenBusyMessage, type: .info)
            return
        }
        defer { sessionCleanup.releaseBookMutation(bookKey: bookKey) }

        pendingStagingInfo = nil
        epubImportPhase = .committing
        do {
            try epubRepository.commitImport(staged)
            if case let .valid(existing) = staged.existingDestination {
                epubProgressStore.removePosition(bookId: staged.book.id, expectedImportId: existing.importId)
            } else {
                epubProgressStore.removePosition(bookId: staged.book.id)
            }
            epubImportPhase = .idle
            toast.show(
                String(localized: "library.import.updated", defaultValue: "Đã cập nhật sách EPUB"),
                type: .success
            )
            invalidate()
            notifyLibraryChanged(
                bookKey: bookKey,
                action: "overwritten",
                importId: staged.book.importId.uuidString
            )
            Task {
                await sessionCleanup.invalidateActiveTurn(forBookKey: bookKey)
                await load()
            }
        } catch let error as EPUBError {
            epubImportPhase = .idle
            toast.show(error.userMessage, type: .error)
            if error == .destinationChanged {
                invalidate()
                Task { await load() }
            }
        } catch {
            epubImportPhase = .idle
            toast.show(EPUBError.saveFailed.userMessage, type: .error)
        }
    }

    private func commitOverwrittenPDF(_ staged: StagedPDFImport) {
        let bookKey = BookFormat.pdf.bookKey(slug: staged.book.id)
        guard sessionCleanup.reserveBookMutation(bookKey: bookKey) else {
            pdfRepository.discardImport(staged)
            pendingStagingInfo = nil
            epubImportPhase = .idle
            toast.show(externalOpenBusyMessage, type: .info)
            return
        }
        defer { sessionCleanup.releaseBookMutation(bookKey: bookKey) }

        pendingStagingInfo = nil
        epubImportPhase = .committing
        do {
            try pdfRepository.commitImport(staged)
            if case let .valid(existing) = staged.existingDestination {
                epubProgressStore.removePDFPosition(bookId: staged.book.id, expectedImportId: existing.importId)
            } else {
                epubProgressStore.removePDFPosition(bookId: staged.book.id)
            }
            epubImportPhase = .idle
            toast.show(
                String(localized: "library.import.pdfUpdated", defaultValue: "Đã cập nhật sách PDF"),
                type: .success
            )
            invalidate()
            notifyLibraryChanged(
                bookKey: bookKey,
                action: "overwritten",
                importId: staged.book.importId.uuidString
            )
            Task {
                await sessionCleanup.invalidateActiveTurn(forBookKey: bookKey)
                await load()
            }
        } catch let error as PDFError {
            epubImportPhase = .idle
            toast.show(error.userMessage, type: .error)
            if error == .destinationChanged {
                invalidate()
                Task { await load() }
            }
        } catch {
            epubImportPhase = .idle
            toast.show(PDFError.saveFailed.userMessage, type: .error)
        }
    }

    static func safeErrorCode(_ error: Error) -> String {
        if let epubError = error as? EPUBError {
            return epubError.diagnosticCode
        }
        if let pdfError = error as? PDFError {
            return pdfError.diagnosticCode
        }
        let nsError = error as NSError
        return "\(nsError.domain):\(nsError.code)"
    }
}
