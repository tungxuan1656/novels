import SwiftUI

struct AddBookView: View {
    let id: UUID
    @State var viewModel: ImportViewModel
    @Environment(Router.self) private var router
    @Environment(ToastCenter.self) private var toast

    var body: some View {
        @Bindable var bindable = viewModel
        contentView
            .background(DesignTokens.backgroundWhite)
            .navigationTitle("Thêm sách")
            .toolbarTitleDisplayMode(.inline)
        #if os(macOS)
            .navigationBarBackButtonHidden(true)
        #else
            .navigationBarBackButtonHidden(viewModel.importState != .idle)
        #endif
            .toolbar {
                #if os(macOS)
                MacBackToolbarItem(isEnabled: viewModel.importState == .idle) {
                    guard viewModel.importState == .idle else { return }
                    router.pop(ifTop: .addBook(id))
                }
                PrimaryToolbarItem {
                    Button("Làm mới", systemImage: "arrow.clockwise") {
                        Task { await viewModel.loadCatalog() }
                    }
                    .labelStyle(.iconOnly)
                    .help("Làm mới")
                    .keyboardShortcut("r")
                    .disabled(viewModel.catalogState == .loading || viewModel.importState != .idle)
                }
                #endif
                PrimaryToolbarItem {
                    Menu {
                        Picker("Sắp xếp", selection: $bindable.sortOption) {
                            Text("A→Z").tag(ImportViewModel.SortOption.nameAZ)
                            Text("Mới nhất").tag(ImportViewModel.SortOption.updatedNewest)
                        }
                    } label: {
                        #if os(macOS)
                        Label("Sắp xếp", systemImage: "arrow.up.arrow.down")
                            .labelStyle(.iconOnly)
                        #else
                        Text(bindable.sortOption == .nameAZ ? "A→Z" : "Mới nhất")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(DesignTokens.text)
                            .padding(.horizontal, DesignTokens.spacing4)
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                        #endif
                    }
                    .accessibilityLabel("Sắp xếp")
                }
            }
            .overlay {
                if viewModel.importState != .idle {
                    LoadingView(
                        message: viewModel.importState == .downloading
                            ? "Đang tải..." : "Đang giải nén...",
                        isBlocking: true
                    )
                }
            }
            .disabled(viewModel.importState != .idle)
            .task {
                let activeRouter = router
                viewModel.onBlockingStateChange = { [weak activeRouter] isBlocking in
                    activeRouter?.isBlockingZIPImport = isBlocking
                }
                await viewModel.loadCatalog()
            }
            .refreshable {
                await viewModel.loadCatalog()
            }
    }

    @ViewBuilder
    private var contentView: some View {
        // swiftlint:disable switch_case_alignment
        switch viewModel.catalogState {
            case .idle, .loading:
                VStack {
                    Spacer()
                    LoadingView(message: "Đang tải...")
                    Spacer()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(DesignTokens.backgroundWhite)
            case .empty:
                VStack(spacing: DesignTokens.spacing16) {
                    ContentUnavailableView(
                        "Chưa có sách",
                        systemImage: "books.vertical",
                        description: Text("Danh mục trống")
                    )
                    Button("Thử lại") {
                        Task { await viewModel.loadCatalog() }
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(DesignTokens.accent)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                    .accessibilityLabel("Thử lại")
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(DesignTokens.backgroundWhite)
                .padding(DesignTokens.sidePadding)
            case let .error(message):
                VStack(spacing: DesignTokens.spacing16) {
                    Text(message)
                        .font(.footnote)
                        .foregroundStyle(DesignTokens.error)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, DesignTokens.sidePadding)
                    Button("Thử lại") {
                        Task { await viewModel.loadCatalog() }
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(DesignTokens.accent)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                    .accessibilityLabel("Thử lại")
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(DesignTokens.backgroundWhite)
                .padding(DesignTokens.sidePadding)
            case .loaded:
                List {
                    Section {
                        ForEach(viewModel.sortedBooks, id: \.id) { exp in
                            BookRowButton(accessory: .download) {
                                let activeRouter = router
                                guard viewModel.importState == .idle, !activeRouter.isBlockingZIPImport else { return }
                                activeRouter.isBlockingZIPImport = true
                                viewModel.onBlockingStateChange = { [weak activeRouter] isBlocking in
                                    activeRouter?.isBlockingZIPImport = isBlocking
                                }
                                Task {
                                    defer { activeRouter.isBlockingZIPImport = false }
                                    do {
                                        try await viewModel.importBook(exp)
                                        toast.show("Đã nhập sách", type: .success)
                                        activeRouter.pop(ifTop: .addBook(id))
                                    } catch let error as ImportError {
                                        switch error {
                                            case .downloadFailed:
                                                toast.show("Không tải được gói sách, thử lại", type: .error)
                                            case .invalidPackage:
                                                toast.show("Gói sách không hợp lệ, không thể nhập", type: .error)
                                        }
                                    } catch is CancellationError {
                                        // cancelled, no toast
                                    } catch {
                                        if let urlError = error as? URLError, urlError.code == .timedOut {
                                            toast.show("Không tải được gói sách, thử lại", type: .error)
                                        } else {
                                            toast.show("Gói sách không hợp lệ, không thể nhập", type: .error)
                                        }
                                    }
                                }
                            } label: {
                                VStack(alignment: .leading, spacing: DesignTokens.spacing4) {
                                    Text(exp.book.name)
                                        .font(DesignTokens.Typography.subheadline.weight(.semibold))
                                        .foregroundStyle(DesignTokens.text)
                                        .lineLimit(2)
                                        .truncationMode(.tail)
                                        .lineSpacing(2)
                                        .multilineTextAlignment(.leading)
                                    Text(exp.book.author ?? "Không rõ")
                                        .font(DesignTokens.Typography.footnote)
                                        .foregroundStyle(DesignTokens.muted)
                                        .lineLimit(1)
                                        .truncationMode(.tail)
                                    Text(
                                        "\(exp.book.chapterCount ?? 0) chương • \(ByteCountFormatter.string(fromByteCount: Int64(exp.fileSize), countStyle: .file))"
                                    )
                                    .font(DesignTokens.Typography.caption)
                                    .foregroundStyle(DesignTokens.muted)
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                                    if let syn = exp.book.synopsis, !syn.isEmpty {
                                        Text(syn)
                                            .font(DesignTokens.Typography.caption)
                                            .foregroundStyle(DesignTokens.muted)
                                            .lineLimit(2)
                                            .truncationMode(.tail)
                                            .lineSpacing(1)
                                            .multilineTextAlignment(.leading)
                                    }
                                }
                            }
                            .accessibilityHint("Tải sách về thư viện")
                            .accessibilityIdentifier("addbook.row.\(exp.book.slug)")
                        }
                    }
                }
                .scrollContentBackground(.hidden)
                .background(DesignTokens.backgroundWhite)
        }
        // swiftlint:enable switch_case_alignment
    }
}
