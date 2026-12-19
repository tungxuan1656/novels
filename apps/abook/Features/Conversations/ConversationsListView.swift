import SwiftUI

struct ConversationsListView: View {
    @Binding var navigationPath: [Int]
    let epubRepository: any EPUBBookRepository
    let pdfRepository: any PDFBookRepository
    let progressStore: EPUBProgressStore
    let settingsStore: SettingsStore
    let kind: StudySessionKind

    @State private var viewModel: ConversationsListViewModel
    @State private var renameTarget: StudySessionSummary?
    @State private var renameDraft = ""

    init(
        navigationPath: Binding<[Int]>,
        kind: StudySessionKind = .chat,
        epubRepository: any EPUBBookRepository,
        pdfRepository: any PDFBookRepository,
        progressStore: EPUBProgressStore,
        settingsStore: SettingsStore
    ) {
        _navigationPath = navigationPath
        self.kind = kind
        self.epubRepository = epubRepository
        self.pdfRepository = pdfRepository
        self.progressStore = progressStore
        self.settingsStore = settingsStore
        _viewModel = State(wrappedValue: ConversationsListViewModel(
            sessionKind: kind,
            settingsStore: settingsStore,
            epubRepository: epubRepository,
            pdfRepository: pdfRepository,
            progressStore: progressStore
        ))
    }

    var body: some View {
        contentArea
            .background(DesignTokens.backgroundWhite)
            .navigationTitle(listTitle)
        #if os(iOS)
            .toolbarTitleDisplayMode(.large)
        #endif
            .toolbar {
                ToolbarItem(placement: .automatic) {
                    Button {
                        viewModel.showSettingsSheet = true
                    } label: {
                        Label(
                            String(localized: "settings.title", defaultValue: "Cài đặt AI"),
                            systemImage: "gearshape"
                        )
                        .labelStyle(.iconOnly)
                    }
                    .accessibilityIdentifier("conversationsSettingsButton")
                }

                PrimaryToolbarItem {
                    Menu {
                        Button {
                            Task {
                                if let created = await viewModel.createStandaloneConversation() {
                                    navigationPath.append(created.id)
                                }
                            }
                        } label: {
                            Label(
                                standaloneTitle,
                                systemImage: "bubble.left"
                            )
                        }
                        Button {
                            viewModel.showAttachPickerForNewChat = true
                        } label: {
                            Label(
                                withBookTitle,
                                systemImage: "book"
                            )
                        }
                    } label: {
                        Label(
                            kind == .learn ? standaloneTitle : String(
                                localized: "conversations.newAction",
                                defaultValue: "Hội thoại mới"
                            ),
                            systemImage: "plus"
                        )
                        .labelStyle(.iconOnly)
                    }
                    .disabled(viewModel.isCreating)
                    .accessibilityIdentifier("newConversationButton")
                }
            }
            .sheet(isPresented: $viewModel.showSettingsSheet) {
                SettingsView(settingsStore: settingsStore)
            }
            .sheet(isPresented: $viewModel.showAttachPickerForNewChat) {
                BookAttachmentPickerSheet(
                    epubRepository: epubRepository,
                    pdfRepository: pdfRepository
                ) { item in
                    Task {
                        if let created = await viewModel.createConversation(attachedTo: item) {
                            navigationPath.append(created.id)
                        }
                    }
                }
            }
            .alert(
                kind == .learn
                    ? String(localized: "ai.session.deleteTitle", defaultValue: "Xóa phiên học này?")
                    : String(localized: "conversations.deleteTitle", defaultValue: "Xóa phiên hội thoại này?"),
                isPresented: Binding(
                    get: { viewModel.pendingDeleteSession != nil },
                    set: {
                        if !$0 {
                            viewModel.pendingDeleteSession = nil
                        }
                    }
                ),
                presenting: viewModel.pendingDeleteSession
            ) { session in
                Button(String(localized: "common.delete", defaultValue: "Xóa"), role: .destructive) {
                    Task { await viewModel.deleteSession(session) }
                }
                Button(String(localized: "common.cancel", defaultValue: "Hủy"), role: .cancel) {
                    viewModel.pendingDeleteSession = nil
                }
            } message: { _ in
                Text(
                    String(
                        localized: "ai.session.deleteMessage",
                        defaultValue: "Toàn bộ hội thoại và câu hỏi trắc nghiệm trong phiên này sẽ bị xóa vĩnh viễn."
                    )
                )
            }
            .alert(
                renameTitle,
                isPresented: Binding(
                    get: { renameTarget != nil },
                    set: {
                        if !$0 {
                            renameTarget = nil
                        }
                    }
                ),
                presenting: renameTarget
            ) { session in
                TextField(renameTitle, text: $renameDraft)
                Button(String(localized: "common.save", defaultValue: "Lưu")) {
                    let title = renameDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                    Task { await viewModel.renameSession(session, title: title) }
                }
                .disabled(renameDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || renameDraft.utf16
                    .count > 120)
                Button(String(localized: "common.cancel", defaultValue: "Hủy"), role: .cancel) {}
            }
            .task {
                await viewModel.load()
            }
    }
}

private extension ConversationsListView {
    var renameTitle: String {
        String(localized: "ai.session.rename", defaultValue: "Đổi tên phiên")
    }

    var listTitle: String {
        kind == .learn
            ? String(localized: "learn.title", defaultValue: "Học cùng sách")
            : String(localized: "conversations.title", defaultValue: "Hội thoại")
    }

    var standaloneTitle: String {
        kind == .learn
            ? String(localized: "learn.newTopic", defaultValue: "Học theo chủ đề")
            : String(localized: "conversations.newStandalone", defaultValue: "Hội thoại độc lập")
    }

    var withBookTitle: String {
        kind == .learn
            ? String(localized: "learn.newWithBook", defaultValue: "Học từ sách...")
            : String(localized: "conversations.newWithBook", defaultValue: "Hội thoại với sách...")
    }

    @ViewBuilder
    var contentArea: some View {
        if viewModel.isLoading && viewModel.rows.isEmpty {
            ProgressView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if viewModel.rows.isEmpty {
            ContentUnavailableView {
                Label(
                    kind == .learn
                        ? String(localized: "learn.empty.title", defaultValue: "Chưa có bài học")
                        : String(localized: "conversations.empty.title", defaultValue: "Chưa có hội thoại"),
                    systemImage: "bubble.left.and.bubble.right"
                )
            } description: {
                if let error = viewModel.errorMessage {
                    Text(error).foregroundStyle(.red)
                } else {
                    Text(
                        kind == .learn
                            ? String(
                                localized: "learn.empty.description",
                                defaultValue: "Chọn mục tiêu. AI sẽ hỏi từng câu và điều chỉnh theo câu trả lời."
                            )
                            : String(
                                localized: "chat.empty.description",
                                defaultValue: "Trao đổi, nghiên cứu hoặc hỏi về sách cùng AI."
                            )
                    )
                }
            } actions: {
                Button(standaloneTitle) {
                    Task {
                        if let created = await viewModel.createStandaloneConversation() {
                            navigationPath.append(created.id)
                        }
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(DesignTokens.accent)

                Button(withBookTitle) {
                    viewModel.showAttachPickerForNewChat = true
                }
                .buttonStyle(.bordered)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .accessibilityIdentifier("conversations.empty")
        } else {
            List {
                if let error = viewModel.errorMessage {
                    Section {
                        Text(error)
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                }
                Section {
                    ForEach(viewModel.rows) { row in
                        conversationRow(row)
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(DesignTokens.backgroundWhite)
            .refreshable {
                await viewModel.load()
            }
        }
    }

    func conversationRow(_ row: ConversationsListViewModel.Row) -> some View {
        BookRowButton(accessory: .open) {
            navigationPath.append(row.id)
        } label: {
            VStack(alignment: .leading, spacing: DesignTokens.spacing4) {
                HStack(spacing: DesignTokens.spacing8) {
                    Text(row.session.title)
                        .font(DesignTokens.Typography.subheadline.weight(.semibold))
                        .foregroundStyle(DesignTokens.text)
                        .lineLimit(2)
                    if row.session.interruptedTurn != nil, row.session.learning?.pendingQuestion == nil {
                        Image(systemName: "exclamationmark.circle.fill")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                }
                attachmentSubtitle(for: row)
            }
        }
        #if os(iOS)
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button {
                viewModel.pendingDeleteSession = row.session
            } label: {
                Label(String(localized: "common.delete", defaultValue: "Xóa"), systemImage: "trash")
            }
            .tint(DesignTokens.error)
        }
        #endif
        .contextMenu {
            Button(renameTitle, systemImage: "pencil") {
                renameDraft = row.session.title
                renameTarget = row.session
            }
            Button(String(localized: "common.delete", defaultValue: "Xóa"), systemImage: "trash", role: .destructive) {
                viewModel.pendingDeleteSession = row.session
            }
        }
        .accessibilityIdentifier("conversations.row.\(row.id)")
    }

    @ViewBuilder
    func attachmentSubtitle(for row: ConversationsListViewModel.Row) -> some View {
        if row.attachmentStatuses.count > 1 {
            let hasIssue = row.attachmentStatuses.contains(where: \.isReadOnly)
            let titles = row.attachmentStatuses
                .map(\.displayTitle)
                .filter { !$0.isEmpty }
                .joined(separator: ", ")
            HStack(spacing: 6) {
                badgePill(
                    String(
                        localized: "conversations.badge.multiBooks",
                        defaultValue: "\(row.attachmentStatuses.count) sách"
                    ),
                    color: hasIssue ? .orange : DesignTokens.accent
                )
                if !titles.isEmpty {
                    Text(titles)
                        .font(DesignTokens.Typography.footnote)
                        .foregroundStyle(DesignTokens.muted)
                        .lineLimit(1)
                }
            }
        } else {
            attachmentSubtitle(row.attachmentStatus)
        }
    }

    @ViewBuilder
    func attachmentSubtitle(_ status: StudyAttachmentStatus) -> some View {
        // swiftlint:disable switch_case_alignment
        switch status {
            case .none:
                Text(String(localized: "conversations.badge.standalone", defaultValue: "Hội thoại độc lập"))
                    .font(DesignTokens.Typography.footnote)
                    .foregroundStyle(DesignTokens.muted)
            case let .live(att, currentTitle):
                HStack(spacing: 6) {
                    badgePill(att.format == .pdf ? "PDF" : "EPUB", color: DesignTokens.accent)
                    Text(currentTitle.isEmpty ? att.title : currentTitle)
                        .font(DesignTokens.Typography.footnote)
                        .foregroundStyle(DesignTokens.muted)
                        .lineLimit(1)
                }
            case let .staleRevision(att, _, liveTitle):
                HStack(spacing: 6) {
                    badgePill(
                        String(localized: "conversations.badge.staleRevision", defaultValue: "Phiên bản cũ"),
                        color: .orange
                    )
                    Text(liveTitle.isEmpty ? att.title : liveTitle)
                        .font(DesignTokens.Typography.footnote)
                        .foregroundStyle(DesignTokens.muted)
                        .lineLimit(1)
                }
            case let .missingBook(att):
                HStack(spacing: 6) {
                    badgePill(
                        String(localized: "conversations.badge.missingBook", defaultValue: "Sách không còn trên máy"),
                        color: .secondary
                    )
                    if !att.title.isEmpty {
                        Text(att.title)
                            .font(DesignTokens.Typography.footnote)
                            .foregroundStyle(DesignTokens.muted)
                            .lineLimit(1)
                    }
                }
            case let .repositoryError(att):
                HStack(spacing: 6) {
                    badgePill(
                        String(localized: "conversations.badge.readError", defaultValue: "Lỗi đọc sách"),
                        color: .red
                    )
                    if !att.title.isEmpty {
                        Text(att.title)
                            .font(DesignTokens.Typography.footnote)
                            .foregroundStyle(DesignTokens.muted)
                            .lineLimit(1)
                    }
                }
        }
        // swiftlint:enable switch_case_alignment
    }

    func badgePill(_ title: String, color: Color) -> some View {
        Text(title)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(color.opacity(0.12), in: Capsule())
    }
}
