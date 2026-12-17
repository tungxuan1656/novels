import SwiftUI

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
            .navigationTitle("Thư viện")
        #if os(iOS)
            .toolbarTitleDisplayMode(.large)
        #endif
            .toolbar {
                if router.path.isEmpty {
                    PrimaryToolbarItem {
                        Button("Thêm sách", systemImage: "plus") {
                            router.push(.addBook(UUID()))
                        }
                        .labelStyle(.iconOnly)
                        .accessibilityIdentifier("addBookButton")
                    }
                    PrimaryToolbarItem {
                        Button("Cài đặt", systemImage: "gearshape") {
                            router.push(.settings)
                        }
                        .labelStyle(.iconOnly)
                        .accessibilityIdentifier("settingsButton")
                    }
                }
            }
            .loadingOverlay(isLoading: viewModel.isLoading)
            .sheet(isPresented: $viewModel.showInfo) {
                if let book = viewModel.selected {
                    BookInfoSheet(book: book)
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
            .task {
                await viewModel.load()
            }
    }

    @ViewBuilder
    private var contentArea: some View {
        if viewModel.books.isEmpty && !viewModel.isLoading {
            if viewModel.loadFailed {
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
                    Text("Nhấn + để thêm truyện từ danh mục")
                } actions: {
                    Button("Thêm sách") {
                        router.push(.addBook(UUID()))
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .accessibilityIdentifier("library.empty")
            }
        } else {
            List {
                Section {
                    ForEach(viewModel.books, id: \.id) { book in
                        novelRow(book)
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(DesignTokens.backgroundWhite)
            .refreshable {
                await viewModel.load(force: true)
            }
        }
    }
}

private extension LibraryView {
    func novelRow(_ book: Book) -> some View {
        BookRowButton(accessory: .open) {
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

    #if os(macOS)
    @ViewBuilder
    func novelContextMenu(_ book: Book) -> some View {
        Button("Thông tin", systemImage: "info.circle") { viewModel.openInfo(book) }
        Button("Xóa", systemImage: "trash", role: .destructive) { viewModel.confirmDelete(book) }
    }
    #endif
}
