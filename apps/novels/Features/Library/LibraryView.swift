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
        VStack(spacing: 0) {
            if viewModel.hasAnyBook {
                filterBar
            }
            contentArea
        }
        .background(DesignTokens.backgroundWhite)
        .navigationTitle("Thư viện")
        #if os(iOS)
            .toolbarTitleDisplayMode(.large)
        #endif
            .toolbar {
                if router.path.isEmpty {
                    PrimaryToolbarItem {
                        Menu {
                            Button("Từ danh mục", systemImage: "books.vertical") {
                                router.push(.addBook(UUID()))
                            }
                            Button("Nhập tệp EPUB...", systemImage: "doc.badge.plus") {
                                viewModel.presentEPUBImporter()
                            }
                        } label: {
                            Label("Thêm sách", systemImage: "plus")
                                .labelStyle(.iconOnly)
                        }
                        .disabled(viewModel.isImportBusy)
                        .accessibilityLabel("Thêm sách")
                    }
                    PrimaryToolbarItem {
                        Button("Cài đặt", systemImage: "gearshape") {
                            router.push(.settings)
                        }
                        .labelStyle(.iconOnly)
                        .disabled(viewModel.isImportBusy)
                        .accessibilityIdentifier("settingsButton")
                    }
                }
            }
            .loadingOverlay(isLoading: viewModel.isLoading)
            .overlay {
                if viewModel.isBlockingEPUBOverlay {
                    LoadingView(message: "Đang nhập EPUB...", isBlocking: true)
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
            .sheet(isPresented: $viewModel.showInfo) {
                if let book = viewModel.selected {
                    BookInfoSheet(book: book)
                }
            }
            .sheet(isPresented: $viewModel.showEPUBInfo) {
                if let epub = viewModel.selectedEPUB {
                    EPUBInfoSheet(book: epub, coverURL: viewModel.coverURL(for: epub))
                }
            }
            .alert(
                "Xóa sách?",
                isPresented: Binding(
                    get: { viewModel.showDeleteConfirm != nil },
                    set: {
                        if !$0 {
                            viewModel.showDeleteConfirm = nil
                        }
                    }
                ),
                actions: {
                    Button("Xóa", role: .destructive) { viewModel.deleteConfirmed() }
                    Button("Hủy", role: .cancel) { viewModel.showDeleteConfirm = nil }
                },
                message: {
                    if let book = viewModel.showDeleteConfirm {
                        Text("Bạn có chắc muốn xóa “\(book.name)” không?")
                    }
                }
            )
            .alert(
                "Xóa sách?",
                isPresented: Binding(
                    get: { viewModel.showDeleteEPUBConfirm != nil },
                    set: {
                        if !$0 {
                            viewModel.showDeleteEPUBConfirm = nil
                        }
                    }
                ),
                actions: {
                    Button("Xóa", role: .destructive) { viewModel.deleteEPUBConfirmed() }
                    Button("Hủy", role: .cancel) { viewModel.showDeleteEPUBConfirm = nil }
                },
                message: {
                    if let epub = viewModel.showDeleteEPUBConfirm {
                        Text("Bạn có chắc muốn xóa “\(epub.title)” không?")
                    }
                }
            )
            .alert(
                "Ghi đè sách?",
                isPresented: $viewModel.isOverwriteAlertPresented,
                presenting: viewModel.pendingOverwrite,
                actions: { _ in
                    Button("Ghi đè", role: .destructive) { viewModel.confirmOverwriteEPUB() }
                    Button("Hủy", role: .cancel) { viewModel.cancelOverwriteEPUB() }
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

    private var filterBar: some View {
        Picker("Lọc thư viện", selection: $viewModel.filter) {
            ForEach(LibraryFilter.allCases) { option in
                Text(option.title).tag(option)
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .disabled(viewModel.isImportBusy)
        .padding(.horizontal, DesignTokens.sidePadding)
        .padding(.vertical, DesignTokens.spacing8)
        .accessibilityIdentifier("library.filter")
    }

    @ViewBuilder
    private var contentArea: some View {
        if !viewModel.hasAnyBook && !viewModel.isLoading {
            if viewModel.zipLoadFailed || viewModel.epubLoadFailed {
                ContentUnavailableView {
                    Label("Không thể tải thư viện", systemImage: "exclamationmark.triangle")
                } description: {
                    Text("Đã xảy ra lỗi khi đọc danh sách sách")
                } actions: {
                    Button("Thử lại") {
                        Task { await viewModel.load(force: true) }
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(DesignTokens.accent)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .accessibilityIdentifier("library.loadError")
            } else {
                ContentUnavailableView {
                    Label("Chưa có sách", systemImage: "books.vertical")
                } description: {
                    Text("Nhấn + để thêm truyện hoặc nhập tệp EPUB")
                } actions: {
                    HStack(spacing: DesignTokens.spacing12) {
                        Button("Từ danh mục") {
                            router.push(.addBook(UUID()))
                        }
                        Button("Nhập tệp EPUB") {
                            viewModel.presentEPUBImporter()
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .accessibilityIdentifier("library.empty")
            }
        } else if viewModel.filteredItems.isEmpty && !viewModel.isLoading {
            filteredEmptyView
        } else {
            List {
                Section {
                    ForEach(viewModel.filteredItems) { item in
                        // swiftlint:disable switch_case_alignment
                        switch item {
                            case let .novel(book):
                                novelRow(book)
                            case let .epub(epub):
                                epubRow(epub)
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

    @ViewBuilder
    private var filteredEmptyView: some View {
        if viewModel.isCurrentFilterLoadFailed {
            let title = viewModel.filter == .epubs ? "Không thể tải sách EPUB" : "Không thể tải thư viện"
            ContentUnavailableView {
                Label(title, systemImage: "exclamationmark.triangle")
            } actions: {
                Button("Thử lại") {
                    Task { await viewModel.load(force: true) }
                }
                .buttonStyle(.borderedProminent)
                .tint(DesignTokens.accent)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .accessibilityIdentifier("library.filterLoadError")
        } else {
            let title = viewModel.filter == .epubs ? "Chưa có sách EPUB" : "Chưa có truyện"
            let buttonTitle = viewModel.filter == .epubs ? "Nhập tệp EPUB" : "Từ danh mục"
            ContentUnavailableView {
                Label(title, systemImage: viewModel.filter == .epubs ? "doc.text" : "books.vertical")
            } actions: {
                Button(buttonTitle) {
                    if viewModel.filter == .epubs {
                        viewModel.presentEPUBImporter()
                    } else {
                        router.push(.addBook(UUID()))
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

private extension LibraryView {
    func novelRow(_ book: Book) -> some View {
        BookRowButton(accessory: .open) {
            guard !viewModel.isImportBusy else { return }
            router.push(.reading(bookId: book.id))
        } label: {
            VStack(alignment: .leading, spacing: DesignTokens.spacing4) {
                Text(book.name)
                    .font(DesignTokens.Typography.subheadline.weight(.semibold))
                    .foregroundStyle(DesignTokens.text)
                    .lineLimit(2)
                HStack(spacing: DesignTokens.spacing8) {
                    if let author = book.author {
                        Text(author)
                            .font(DesignTokens.Typography.footnote)
                            .foregroundStyle(DesignTokens.muted)
                    }
                    Text("\(book.count) chương")
                        .font(DesignTokens.Typography.footnote)
                        .foregroundStyle(DesignTokens.muted)
                }
            }
        }
        #if os(iOS)
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button(role: .destructive) {
                viewModel.confirmDelete(book)
            } label: {
                Label("Xóa", systemImage: "trash")
            }
            .tint(DesignTokens.error)
            Button {
                viewModel.openInfo(book)
            } label: {
                Label("Thông tin", systemImage: "info.circle")
            }
            .tint(DesignTokens.accent)
        }
        #else
        .contextMenu { novelContextMenu(book) }
        #endif
        .accessibilityIdentifier("library.row.\(book.id)")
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
                    Text("\(epub.chapterCount) chương")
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
                Label("Xóa", systemImage: "trash")
            }
            .tint(DesignTokens.error)
            Button {
                viewModel.openEPUBInfo(epub)
            } label: {
                Label("Thông tin", systemImage: "info.circle")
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
    func novelContextMenu(_ book: Book) -> some View {
        Button("Thông tin", systemImage: "info.circle") { viewModel.openInfo(book) }
        Button("Xóa", systemImage: "trash", role: .destructive) { viewModel.confirmDelete(book) }
    }

    @ViewBuilder
    func epubContextMenu(_ epub: EPUBBook) -> some View {
        Button("Thông tin", systemImage: "info.circle") { viewModel.openEPUBInfo(epub) }
        Button("Xóa", systemImage: "trash", role: .destructive) { viewModel.confirmDeleteEPUB(epub) }
    }
    #endif

    func overwriteMessage(for staged: StagedEPUBImport) -> String {
        // swiftlint:disable switch_case_alignment
        switch staged.existingDestination {
            case let .valid(existing):
                return "Thư viện đã có “\(existing.title)”. Bạn có muốn ghi đè bằng tệp EPUB mới không?"
            case .corrupt:
                return "Thư mục sách “\(staged.book.title)” đã tồn tại nhưng bị lỗi dữ liệu. Bạn có muốn ghi đè không?"
            case .none:
                return "Bạn có muốn ghi đè sách này không?"
        }
        // swiftlint:enable switch_case_alignment
    }
}
