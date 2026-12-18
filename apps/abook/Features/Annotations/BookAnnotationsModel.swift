import Foundation
import Observation

@MainActor
@Observable
final class BookAnnotationsModel {
    private let store: AnnotationStore

    var annotations: [BookAnnotation] = []
    var loadError: String?
    var editingAnnotation: BookAnnotation?
    var pendingNewLocator: AnnotationLocator?
    var draftNote = ""
    var editorError: String?

    init(store: AnnotationStore = AnnotationStore()) {
        self.store = store
    }

    var isNoteEditorPresented: Bool {
        editingAnnotation != nil || pendingNewLocator != nil
    }

    var activeEditorQuote: String {
        editingAnnotation?.quote ?? pendingNewLocator?.quote ?? ""
    }

    func epubPaintItems(forSpineIndex spineIndex: Int) -> [EPUBHighlightPaintItem] {
        annotations
            .filter { $0.unitIndex == spineIndex }
            .map(EPUBHighlightPaintItem.init)
    }

    var pdfPaintItems: [PDFHighlightPaintItem] {
        annotations.map(PDFHighlightPaintItem.init)
    }

    func load(format: BookFormat, slug: String, importId: UUID) {
        loadError = nil
        do {
            annotations = try store.load(format: format, slug: slug, expectedImportId: importId)
        } catch {
            loadError = error.localizedDescription
        }
    }

    func highlightNow(
        format: BookFormat,
        slug: String,
        importId: UUID,
        locator: AnnotationLocator
    ) -> Result<HighlightUpsertResult, Error> {
        do {
            let result = try store.upsertHighlight(
                format: format,
                slug: slug,
                expectedImportId: importId,
                locator: locator
            )
            // swiftlint:disable switch_case_alignment
            switch result {
                case let .created(_, all), let .existing(_, all):
                    annotations = all
                    loadError = nil
            }
            // swiftlint:enable switch_case_alignment
            return .success(result)
        } catch {
            return .failure(error)
        }
    }

    func beginAddNote(for locator: AnnotationLocator) {
        editorError = nil
        if let existing = annotations.first(where: {
            $0.unitIndex == locator.unitIndex
                && $0.utf16Start == locator.utf16Start
                && $0.utf16Length == locator.utf16Length
        }) {
            editingAnnotation = existing
            pendingNewLocator = nil
            draftNote = existing.note ?? ""
        } else {
            editingAnnotation = nil
            pendingNewLocator = locator
            draftNote = ""
        }
    }

    func beginEdit(_ annotation: BookAnnotation) {
        editorError = nil
        pendingNewLocator = nil
        editingAnnotation = annotation
        draftNote = annotation.note ?? ""
    }

    func dismissNoteEditor() {
        editingAnnotation = nil
        pendingNewLocator = nil
        draftNote = ""
        editorError = nil
    }

    func saveNoteEditor(format: BookFormat, slug: String, importId: UUID) -> Bool {
        editorError = nil
        do {
            if let existing = editingAnnotation {
                let outcome = try store.updateNote(
                    format: format,
                    slug: slug,
                    expectedImportId: importId,
                    id: existing.id,
                    note: draftNote
                )
                annotations = outcome.all
            } else if let locator = pendingNewLocator {
                let result = try store.upsertHighlight(
                    format: format,
                    slug: slug,
                    expectedImportId: importId,
                    locator: locator,
                    note: draftNote
                )
                // swiftlint:disable switch_case_alignment
                switch result {
                    case let .created(_, all):
                        annotations = all
                    case let .existing(_, all):
                        annotations = all
                        loadError = nil
                        editorError = String(
                            localized: "annotations.error.conflictExisting",
                            defaultValue: """
                            Đoạn này đã được đánh dấu ở cửa sổ khác. Đã cập nhật danh sách — vui lòng sao chép ghi \
                            chú nếu cần và mở lại mục đã lưu để chỉnh sửa.
                            """
                        )
                        return false
                }
                // swiftlint:enable switch_case_alignment
            } else {
                return false
            }
            loadError = nil
            dismissNoteEditor()
            return true
        } catch {
            // Preserve typed note text and keep the sheet open so the user never loses edits.
            editorError = error.localizedDescription
            return false
        }
    }

    @discardableResult
    func delete(_ annotation: BookAnnotation, format: BookFormat, slug: String, importId: UUID) -> String? {
        do {
            annotations = try store.delete(
                format: format,
                slug: slug,
                expectedImportId: importId,
                id: annotation.id
            )
            if editingAnnotation?.id == annotation.id {
                dismissNoteEditor()
            }
            loadError = nil
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    func markdownExport(
        bookTitle: String,
        format: BookFormat,
        unitTitleProvider: (Int) -> String
    ) -> String {
        AnnotationMarkdownExporter.export(
            bookTitle: bookTitle,
            format: format,
            annotations: annotations,
            unitTitleProvider: unitTitleProvider
        )
    }
}
