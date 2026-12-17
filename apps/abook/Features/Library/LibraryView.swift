import SwiftUI
import UniformTypeIdentifiers

struct LibraryView: View {
    @Bindable var router: Router
    @State private var viewModel: LibraryViewModel

    init(router: Router, viewModel: LibraryViewModel? = nil) {
        self.router = router
        _viewModel = State(wrappedValue: viewModel ?? LibraryViewModel(toastCenter: router.toast))
    }

    var body: some View {
        contentArea
            .background(DesignTokens.backgroundWhite)
            .navigationTitle(String(localized: "library.title", defaultValue: "Thư viện"))
        #if os(iOS)
            .toolbarTitleDisplayMode(.large)
        #endif
            .toolbar {
                if router.path.isEmpty {
                    PrimaryToolbarItem {
                        Button {
                            viewModel.presentEPUBImporter()
                        } label: {
                            Label(
                                String(localized: "library.import.action", defaultValue: "Nhập tệp EPUB"),
                                systemImage: "plus"
                            )
                            .labelStyle(.iconOnly)
                        }
                        .disabled(viewModel.isImportBusy)
                        .accessibilityLabel(String(localized: "library.import.action", defaultValue: "Nhập tệp EPUB"))
                        .accessibilityIdentifier("importEPUBButton")
                    }
                }
            }
            .loadingOverlay(isLoading: viewModel.isLoading)
            .overlay {
                if viewModel.isBlockingEPUBOverlay {
                    LoadingView(
                        message: String(localized: "library.import.progress", defaultValue: "Đang nhập EPUB..."),
                        isBlocking: true
                    )
                }
            }
            .fileImporter(
                isPresented: $viewModel.isFileImporterPresented,
                allowedContentTypes: [.epub],
                allowsMultipleSelection: false
            ) { result in
                if case let .success(urls) = result, let url = urls.first {
                    Task { await viewModel.importEPUB(from: url) }
                } else if case .failure = result {
                    router.toast.show(EPUBError.fileNotAccessible.userMessage, type: .error)
                }
            }
            .sheet(isPresented: $viewModel.showEPUBInfo) {
                if let epub = viewModel.selectedEPUB {
                    EPUBInfoSheet(book: epub, coverURL: viewModel.coverURL(for: epub))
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
                actions: {
                    Button(
                        String(localized: "common.delete", defaultValue: "Xóa"),
                        role: .destructive
                    ) { viewModel.deleteEPUBConfirmed() }
                    Button(
                        String(localized: "common.cancel", defaultValue: "Hủy"),
                        role: .cancel
                    ) { viewModel.showDeleteEPUBConfirm = nil }
                },
                message: {
                    if let epub = viewModel.showDeleteEPUBConfirm {
                        Text(
                            String(
                                localized: "library.delete.message",
                                defaultValue: "Bạn có chắc muốn xóa “\(epub.title)” không?"
                            )
                        )
                    }
                }
            )
            .alert(
                String(localized: "library.overwrite.title", defaultValue: "Ghi đè sách?"),
                isPresented: $viewModel.isOverwriteAlertPresented,
                presenting: viewModel.pendingOverwrite,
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
                message: { staged in
                    Text(overwriteMessage(for: staged))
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

    @ViewBuilder
    private var contentArea: some View {
        if viewModel.epubBooks.isEmpty && !viewModel.isLoading {
            if viewModel.epubLoadFailed {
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
                            localized: "library.empty.description",
                            defaultValue: "Nhấn + để nhập tệp EPUB từ thiết bị"
                        )
                    )
                } actions: {
                    Button(String(localized: "library.import.action", defaultValue: "Nhập tệp EPUB")) {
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
            List {
                Section {
                    ForEach(viewModel.epubBooks) { epub in
                        epubRow(epub)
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

private extension LibraryView {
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
                    Text("EPUB")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(DesignTokens.accent)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(DesignTokens.accent.opacity(0.12), in: Capsule())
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
    #endif

    func overwriteMessage(for staged: StagedEPUBImport) -> String {
        // swiftlint:disable switch_case_alignment
        switch staged.existingDestination {
            case let .valid(existing):
                return String(
                    localized: "library.overwrite.valid",
                    defaultValue: "Thư viện đã có “\(existing.title)”. Bạn có muốn ghi đè bằng tệp EPUB mới không?"
                )
            case .corrupt:
                return String(
                    localized: "library.overwrite.corrupt",
                    defaultValue: "Thư mục sách “\(staged.book.title)” đã tồn tại nhưng bị lỗi dữ liệu. Bạn có muốn ghi đè không?"
                )
            case .none:
                return String(
                    localized: "library.overwrite.generic",
                    defaultValue: "Bạn có muốn ghi đè sách này không?"
                )
        }
        // swiftlint:enable switch_case_alignment
    }
}
