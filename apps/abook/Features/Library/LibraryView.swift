import SwiftUI
import UniformTypeIdentifiers

struct LibraryView: View {
    @Bindable var router: Router
    @Environment(SettingsStore.self) private var settingsStore
    @State private var viewModel: LibraryViewModel
    @State private var showSettings = false

    init(router: Router, viewModel: LibraryViewModel? = nil) {
        self.router = router
        _viewModel = State(wrappedValue: viewModel ?? LibraryViewModel(
            epubRepository: router.epubRepository,
            pdfRepository: router.pdfRepository,
            epubProgressStore: router.epubProgressStore,
            toastCenter: router.toast
        ))
    }

    var body: some View {
        contentArea
            .background(DesignTokens.backgroundWhite)
            .navigationTitle(String(localized: "library.title", defaultValue: "Thư viện"))
            .searchable(
                text: $viewModel.searchText,
                prompt: String(localized: "library.search.placeholder", defaultValue: "Tìm theo tên sách hoặc tác giả")
            )
        #if os(iOS)
            .toolbarTitleDisplayMode(.large)
        #endif
            .toolbar {
                if router.path.isEmpty {
                    ToolbarItem(placement: .automatic) {
                        Button {
                            showSettings = true
                        } label: {
                            Label(
                                String(localized: "settings.title", defaultValue: "Cài đặt AI"),
                                systemImage: "gearshape"
                            )
                            .labelStyle(.iconOnly)
                        }
                        .accessibilityLabel(String(localized: "settings.title", defaultValue: "Cài đặt AI"))
                        .accessibilityIdentifier("librarySettingsButton")
                    }

                    PrimaryToolbarItem {
                        Button {
                            viewModel.presentEPUBImporter()
                        } label: {
                            Label(
                                String(localized: "library.import.bookAction", defaultValue: "Nhập sách"),
                                systemImage: "plus"
                            )
                            .labelStyle(.iconOnly)
                        }
                        .disabled(viewModel.isImportBusy)
                        .accessibilityLabel(String(localized: "library.import.bookAction", defaultValue: "Nhập sách"))
                        .accessibilityIdentifier("importBookButton")
                    }
                }
            }
            .loadingOverlay(isLoading: viewModel.isLoading)
            .overlay {
                if viewModel.isBlockingEPUBOverlay {
                    LoadingView(
                        message: String(localized: "library.import.bookProgress", defaultValue: "Đang nhập sách..."),
                        isBlocking: true
                    )
                }
            }
            .fileImporter(
                isPresented: $viewModel.isFileImporterPresented,
                allowedContentTypes: [.epub, .pdf],
                allowsMultipleSelection: false
            ) { result in
                if case let .success(urls) = result, let url = urls.first {
                    Task { await viewModel.importBook(from: url) }
                } else if case .failure = result {
                    router.toast.show(EPUBError.fileNotAccessible.userMessage, type: .error)
                }
            }
            .sheet(isPresented: $showSettings) {
                SettingsView(settingsStore: settingsStore)
            }
            .sheet(isPresented: $viewModel.showEPUBInfo) {
                if let epub = viewModel.selectedEPUB {
                    EPUBInfoSheet(book: epub, coverURL: viewModel.coverURL(for: epub))
                }
            }
            .sheet(isPresented: $viewModel.showPDFInfo) {
                if let pdf = viewModel.selectedPDF {
                    PDFInfoSheet(book: pdf, coverURL: viewModel.coverURL(for: pdf))
                }
            }
            .alert(
                String(localized: "library.delete.title", defaultValue: "Xóa sách?"),
                isPresented: Binding(
                    get: { viewModel.showDeleteEPUBConfirm != nil },
                    set: {
                        if !$0 {
                            viewModel.showDeleteEPUBConfirm = nil
                        }
                    }
                ),
                presenting: viewModel.showDeleteEPUBConfirm,
                actions: { epub in
                    Button(
                        String(localized: "common.delete", defaultValue: "Xóa"),
                        role: .destructive
                    ) { Task { await viewModel.deleteEPUBConfirmed(epub) } }
                    Button(
                        String(localized: "common.cancel", defaultValue: "Hủy"),
                        role: .cancel
                    ) { viewModel.showDeleteEPUBConfirm = nil }
                },
                message: { epub in
                    Text(
                        String(
                            localized: "library.delete.message",
                            defaultValue: """
                            Bạn có chắc muốn xóa “\(epub.title)” không? Đánh dấu, ghi chú và dữ liệu học tập của sách \
                            sẽ bị xóa vĩnh viễn; các cuộc hội thoại AI trước đó vẫn được giữ lại.
                            """
                        )
                    )
                }
            )
            .alert(
                String(localized: "library.delete.title", defaultValue: "Xóa sách?"),
                isPresented: Binding(
                    get: { viewModel.showDeletePDFConfirm != nil },
                    set: {
                        if !$0 {
                            viewModel.showDeletePDFConfirm = nil
                        }
                    }
                ),
                presenting: viewModel.showDeletePDFConfirm,
                actions: { pdf in
                    Button(
                        String(localized: "common.delete", defaultValue: "Xóa"),
                        role: .destructive
                    ) { Task { await viewModel.deletePDFConfirmed(pdf) } }
                    Button(
                        String(localized: "common.cancel", defaultValue: "Hủy"),
                        role: .cancel
                    ) { viewModel.showDeletePDFConfirm = nil }
                },
                message: { pdf in
                    Text(
                        String(
                            localized: "library.delete.message",
                            defaultValue: """
                            Bạn có chắc muốn xóa “\(pdf.title)” không? Đánh dấu, ghi chú và dữ liệu học tập của sách \
                            sẽ bị xóa vĩnh viễn; các cuộc hội thoại AI trước đó vẫn được giữ lại.
                            """
                        )
                    )
                }
            )
            .alert(
                String(localized: "library.overwrite.title", defaultValue: "Ghi đè sách?"),
                isPresented: $viewModel.isOverwriteAlertPresented,
                presenting: viewModel.pendingBookOverwrite,
                actions: { _ in
                    Button(
                        String(localized: "library.overwrite.confirm", defaultValue: "Ghi đè"),
                        role: .destructive
                    ) { viewModel.confirmOverwriteEPUB() }
                    Button(
                        String(localized: "common.cancel", defaultValue: "Hủy"),
                        role: .cancel
                    ) { viewModel.cancelOverwriteEPUB() }
                },
                message: { pending in
                    Text(overwriteMessage(for: pending))
                }
            )
            .onChange(of: viewModel.isOverwriteAlertPresented) { _, isPresented in
                if !isPresented {
                    Task { @MainActor in
                        viewModel.cancelOverwriteEPUB()
                    }
                }
            }
            .task {
                await viewModel.load()
            }
    }
}

private extension LibraryView {
    @ViewBuilder
    var contentArea: some View {
        if !viewModel.hasAnyBook && !viewModel.isLoading {
            if viewModel.isCurrentFilterLoadFailed {
                ContentUnavailableView {
                    Label(
                        String(localized: "library.loadError.title", defaultValue: "Không thể tải thư viện"),
                        systemImage: "exclamationmark.triangle"
                    )
                } description: {
                    Text(
                        String(
                            localized: "library.loadError.description",
                            defaultValue: "Đã xảy ra lỗi khi đọc danh sách sách"
                        )
                    )
                } actions: {
                    Button(String(localized: "common.retry", defaultValue: "Thử lại")) {
                        Task { await viewModel.load(force: true) }
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(DesignTokens.accent)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .accessibilityIdentifier("library.loadError")
            } else {
                ContentUnavailableView {
                    Label(
                        String(localized: "library.empty.title", defaultValue: "Chưa có sách"),
                        systemImage: "books.vertical"
                    )
                } description: {
                    Text(
                        String(
                            localized: "library.empty.booksDescription",
                            defaultValue: "Nhấn + để nhập tệp EPUB hoặc PDF từ thiết bị"
                        )
                    )
                } actions: {
                    Button(String(localized: "library.import.bookAction", defaultValue: "Nhập sách")) {
                        viewModel.presentEPUBImporter()
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(DesignTokens.accent)
                    Button(String(localized: "common.refresh", defaultValue: "Tải lại")) {
                        Task { await viewModel.load(force: true) }
                    }
                    .buttonStyle(.bordered)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .accessibilityIdentifier("library.empty")
            }
        } else {
            VStack(spacing: 0) {
                if viewModel.showFormatFilter {
                    Picker(
                        String(localized: "library.filter.label", defaultValue: "Định dạng"),
                        selection: $viewModel.filter
                    ) {
                        ForEach(LibraryFilter.allCases) { option in
                            Text(option.title).tag(option)
                        }
                    }
                    .pickerStyle(.segmented)
                    .padding(.horizontal, DesignTokens.spacing16)
                    .padding(.vertical, DesignTokens.spacing8)
                    .accessibilityIdentifier("libraryFormatFilter")
                }

                if viewModel.filteredItems.isEmpty, viewModel.isSearchActive {
                    ContentUnavailableView.search(text: viewModel.searchText)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    List {
                        Section {
                            ForEach(viewModel.filteredItems) { item in
                                // swiftlint:disable switch_case_alignment
                                switch item {
                                    case let .epub(epub):
                                        epubRow(epub)
                                    case let .pdf(pdf):
                                        pdfRow(pdf)
                                }
                                // swiftlint:enable switch_case_alignment
                            }
                        }
                    }
                    .scrollContentBackground(.hidden)
                    .background(DesignTokens.backgroundWhite)
                    .disabled(viewModel.isImportBusy)
                    .refreshable {
                        await viewModel.load(force: true)
                    }
                }
            }
        }
    }

    func epubRow(_ epub: EPUBBook) -> some View {
        BookRowButton(accessory: .open) {
            guard !viewModel.isImportBusy else { return }
            router.push(.epubReading(bookId: epub.id))
        } label: {
            VStack(alignment: .leading, spacing: DesignTokens.spacing4) {
                HStack(spacing: DesignTokens.spacing8) {
                    Text(epub.title)
                        .font(DesignTokens.Typography.subheadline.weight(.semibold))
                        .foregroundStyle(DesignTokens.text)
                        .lineLimit(2)
                    formatBadge("EPUB")
                }
                HStack(spacing: DesignTokens.spacing8) {
                    if let author = epub.author, !author.isEmpty {
                        Text(author)
                            .font(DesignTokens.Typography.footnote)
                            .foregroundStyle(DesignTokens.muted)
                            .lineLimit(1)
                    }
                    Text(
                        String(
                            localized: "library.row.chapterCount",
                            defaultValue: "\(epub.chapterCount) chương"
                        )
                    )
                    .font(DesignTokens.Typography.footnote)
                    .foregroundStyle(DesignTokens.muted)
                }
            }
        }
        #if os(iOS)
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button(role: .destructive) {
                viewModel.confirmDeleteEPUB(epub)
            } label: {
                Label(String(localized: "common.delete", defaultValue: "Xóa"), systemImage: "trash")
            }
            .tint(DesignTokens.error)
            Button {
                viewModel.openEPUBInfo(epub)
            } label: {
                Label(String(localized: "common.info", defaultValue: "Thông tin"), systemImage: "info.circle")
            }
            .tint(DesignTokens.accent)
        }
        #else
        .contextMenu { epubContextMenu(epub) }
        #endif
        .accessibilityIdentifier("library.row.epub.\(epub.id)")
    }

    func pdfRow(_ pdf: PDFBook) -> some View {
        BookRowButton(accessory: .open) {
            guard !viewModel.isImportBusy else { return }
            router.push(.pdfReading(bookId: pdf.id))
        } label: {
            VStack(alignment: .leading, spacing: DesignTokens.spacing4) {
                HStack(spacing: DesignTokens.spacing8) {
                    Text(pdf.title)
                        .font(DesignTokens.Typography.subheadline.weight(.semibold))
                        .foregroundStyle(DesignTokens.text)
                        .lineLimit(2)
                    formatBadge("PDF")
                }
                HStack(spacing: DesignTokens.spacing8) {
                    if let author = pdf.author, !author.isEmpty {
                        Text(author)
                            .font(DesignTokens.Typography.footnote)
                            .foregroundStyle(DesignTokens.muted)
                            .lineLimit(1)
                    }
                    Text(
                        String(
                            localized: "library.row.pageCount",
                            defaultValue: "\(pdf.pageCount) trang"
                        )
                    )
                    .font(DesignTokens.Typography.footnote)
                    .foregroundStyle(DesignTokens.muted)
                }
            }
        }
        #if os(iOS)
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button(role: .destructive) {
                viewModel.confirmDeletePDF(pdf)
            } label: {
                Label(String(localized: "common.delete", defaultValue: "Xóa"), systemImage: "trash")
            }
            .tint(DesignTokens.error)
            Button {
                viewModel.openPDFInfo(pdf)
            } label: {
                Label(String(localized: "common.info", defaultValue: "Thông tin"), systemImage: "info.circle")
            }
            .tint(DesignTokens.accent)
        }
        #else
        .contextMenu { pdfContextMenu(pdf) }
        #endif
        .accessibilityIdentifier("library.row.pdf.\(pdf.id)")
    }

    #if os(macOS)
    @ViewBuilder
    func epubContextMenu(_ epub: EPUBBook) -> some View {
        Button(String(localized: "common.info", defaultValue: "Thông tin"), systemImage: "info.circle") {
            viewModel.openEPUBInfo(epub)
        }
        Button(
            String(localized: "common.delete", defaultValue: "Xóa"),
            systemImage: "trash",
            role: .destructive
        ) {
            viewModel.confirmDeleteEPUB(epub)
        }
    }

    @ViewBuilder
    func pdfContextMenu(_ pdf: PDFBook) -> some View {
        Button(String(localized: "common.info", defaultValue: "Thông tin"), systemImage: "info.circle") {
            viewModel.openPDFInfo(pdf)
        }
        Button(
            String(localized: "common.delete", defaultValue: "Xóa"),
            systemImage: "trash",
            role: .destructive
        ) {
            viewModel.confirmDeletePDF(pdf)
        }
    }
    #endif

    func formatBadge(_ label: String) -> some View {
        Text(label)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(DesignTokens.accent)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(DesignTokens.accent.opacity(0.12), in: Capsule())
    }

    func overwriteMessage(for pending: PendingOverwriteImport) -> String {
        // swiftlint:disable switch_case_alignment
        switch pending {
            case let .epub(staged):
                switch staged.existingDestination {
                    case let .valid(existing):
                        return String(
                            localized: "library.overwrite.valid",
                            defaultValue: """
                            Thư viện đã có “\(existing.title)”. Ghi đè sẽ xóa vĩnh viễn tiến độ đọc, đánh dấu, ghi chú \
                            và dữ liệu học tập của bản cũ. Bạn có muốn tiếp tục không?
                            """
                        )
                    case .corrupt:
                        return String(
                            localized: "library.overwrite.corrupt",
                            defaultValue: """
                            Thư mục sách “\(staged.book.title)” đã tồn tại nhưng bị lỗi dữ liệu. Ghi đè sẽ xóa vĩnh \
                            viễn dữ liệu, đánh dấu, ghi chú và dữ liệu học tập cũ. Bạn có muốn tiếp tục không?
                            """
                        )
                    case .none:
                        return String(
                            localized: "library.overwrite.generic",
                            defaultValue: """
                            Bạn có muốn ghi đè sách này không? Đánh dấu, ghi chú và dữ liệu học tập bản cũ sẽ bị xóa \
                            vĩnh viễn.
                            """
                        )
                }
            case let .pdf(staged):
                switch staged.existingDestination {
                    case let .valid(existing):
                        return String(
                            localized: "library.overwrite.pdfValid",
                            defaultValue: """
                            Thư viện đã có “\(existing.title)”. Ghi đè sẽ xóa vĩnh viễn tiến độ đọc, đánh dấu, ghi chú \
                            và dữ liệu học tập của bản cũ. Bạn có muốn tiếp tục không?
                            """
                        )
                    case .corrupt:
                        return String(
                            localized: "library.overwrite.corrupt",
                            defaultValue: """
                            Thư mục sách “\(staged.book.title)” đã tồn tại nhưng bị lỗi dữ liệu. Ghi đè sẽ xóa vĩnh \
                            viễn dữ liệu, đánh dấu, ghi chú và dữ liệu học tập cũ. Bạn có muốn tiếp tục không?
                            """
                        )
                    case .none:
                        return String(
                            localized: "library.overwrite.generic",
                            defaultValue: """
                            Bạn có muốn ghi đè sách này không? Đánh dấu, ghi chú và dữ liệu học tập bản cũ sẽ bị xóa \
                            vĩnh viễn.
                            """
                        )
                }
        }
        // swiftlint:enable switch_case_alignment
    }
}
