import SwiftUI

extension AIStudyPanelView {
    var attachmentMutationAlertTitle: String {
        // swiftlint:disable switch_case_alignment
        switch viewModel.pendingAttachmentMutation {
            case .detach:
                return String(localized: "ai.attachment.detachTitle", defaultValue: "Gỡ sách đính kèm?")
            case .upgradeRevision:
                return String(localized: "ai.attachment.upgradeTitle", defaultValue: "Cập nhật sang bản sách mới?")
            case nil:
                return ""
        }
        // swiftlint:enable switch_case_alignment
    }

    var attachmentMutationConfirmLabel: String {
        // swiftlint:disable switch_case_alignment
        switch viewModel.pendingAttachmentMutation {
            case .detach:
                return String(localized: "ai.attachment.detachShort", defaultValue: "Gỡ đính kèm")
            case .upgradeRevision:
                return String(localized: "ai.attachment.upgrade", defaultValue: "Cập nhật bản mới")
            case nil:
                return ""
        }
        // swiftlint:enable switch_case_alignment
    }

    var attachmentMutationAlertMessage: String {
        // swiftlint:disable switch_case_alignment
        switch viewModel.pendingAttachmentMutation {
            case .detach:
                return String(
                    localized: "ai.attachment.detachDisclosure",
                    defaultValue: """
                    Gỡ đính kèm sẽ tắt công cụ đọc sách ở các lượt sau. Các đoạn trích và câu trả lời đã có trong \
                    lịch sử hội thoại vẫn giữ nguyên trong ngữ cảnh. Nếu muốn ngữ cảnh sạch hoàn toàn, hãy tạo hội \
                    thoại mới.
                    """
                )
            case .upgradeRevision:
                return String(
                    localized: "ai.attachment.upgradeDisclosure",
                    defaultValue: """
                    Các lượt sau sẽ đọc từ bản sách mới với giới hạn chống tiết lộ đặt lại từ đầu. Các đoạn trích \
                    cũ trong lịch sử không bị xóa tự động; tạo hội thoại mới nếu bạn muốn ngữ cảnh sạch hoàn toàn.
                    """
                )
            case nil:
                return ""
        }
        // swiftlint:enable switch_case_alignment
    }

    var panelHeader: some View {
        HStack(spacing: DesignTokens.spacing8) {
            if viewModel.isStandaloneMode {
                standaloneHeaderControls
            } else {
                readerSessionMenu
            }

            Spacer(minLength: 0)

            HStack(spacing: 0) {
                Button {
                    viewModel.showSettingsSheet = true
                } label: {
                    panelActionIcon("gearshape")
                }
                .buttonStyle(.plain)
                .accessibilityLabel(String(localized: "settings.title", defaultValue: "Cài đặt AI"))
                .accessibilityIdentifier("aiPanelSettingsButton")

                if showsCloseButton {
                    Button(action: onClose) {
                        panelActionIcon("xmark")
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(String(localized: "common.close", defaultValue: "Đóng"))
                    .accessibilityIdentifier("aiPanelCloseButton")
                }
            }
        }
    }

    func panelActionIcon(_ symbol: String) -> some View {
        panelActionIcon(symbol, background: .primary.opacity(0.06), foreground: .secondary)
    }

    func panelActionIcon(_ symbol: String, background: Color, foreground: Color) -> some View {
        Image(systemName: symbol)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(foreground)
            .frame(width: 34, height: 34)
            .background(background, in: Circle())
            .frame(width: 44, height: 44)
            .contentShape(.rect)
    }

    private var sessionMenuLabel: some View {
        HStack(spacing: DesignTokens.spacing8) {
            Image(systemName: "sparkles")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(DesignTokens.accent)
                .frame(width: 34, height: 34)
                .background(DesignTokens.accent.opacity(0.12), in: .rect(cornerRadius: DesignTokens.radiusMedium))
                .accessibilityHidden(true)
            Text(
                viewModel.selectedSession?.title
                    ?? String(localized: "ai.panel.title", defaultValue: "Trợ lý học tập AI")
            )
            .font(.headline)
            .foregroundStyle(.primary)
            .lineLimit(2)
            Image(systemName: "chevron.down")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
        }
        .frame(minHeight: 44)
        .contentShape(.rect)
    }

    var standaloneHeaderControls: some View {
        Menu {
            if viewModel.canAttachMoreBooks {
                Button {
                    viewModel.showAttachBookSheet = true
                } label: {
                    Label(
                        viewModel.attachmentStatuses.isEmpty
                            ? String(localized: "ai.attachment.attachBook", defaultValue: "Đính kèm sách...")
                            : String(
                                localized: "ai.attachment.attachAnotherBook",
                                defaultValue: "Đính kèm thêm sách..."
                            ),
                        systemImage: "book.badge.plus"
                    )
                }
                .disabled(viewModel.isStreaming || viewModel.isUpdatingAttachment || viewModel.selectedSession == nil)
            }
            if viewModel.canUpgradeStaleAttachmentInPlace {
                Button {
                    viewModel.requestUpgradeAttachment()
                } label: {
                    Label(
                        String(localized: "ai.attachment.upgrade", defaultValue: "Cập nhật bản mới"),
                        systemImage: "arrow.triangle.2.circlepath"
                    )
                }
                .disabled(viewModel.isStreaming || viewModel.isUpdatingAttachment)
            }
            Divider()
            if viewModel.selectedSessionId != nil {
                Button(role: .destructive) {
                    viewModel.showDeleteSessionConfirm = true
                } label: {
                    Label(
                        String(localized: "ai.session.delete", defaultValue: "Xóa phiên hiện tại"),
                        systemImage: "trash"
                    )
                }
            }
        } label: {
            sessionMenuLabel
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .tint(.primary)
        .disabled(viewModel.isStreaming || viewModel.isUpdatingAttachment)
        .accessibilityIdentifier("aiStandaloneSessionMenu")
    }

    var readerSessionMenu: some View {
        Menu {
            ForEach(viewModel.sessions) { session in
                Button {
                    Task { await viewModel.selectSession(session.id) }
                } label: {
                    HStack {
                        Text(session.title)
                        if session.id == viewModel.selectedSessionId {
                            Image(systemName: "checkmark")
                        }
                    }
                }
            }
            Divider()
            Button {
                Task { await viewModel.createNewSession() }
            } label: {
                Label(
                    String(localized: "ai.session.new", defaultValue: "Phiên mới"),
                    systemImage: "plus"
                )
            }
            .disabled(
                viewModel.isBookDeleted
                    || viewModel.isBookRevisionStale
                    || viewModel.isStreaming
                    || viewModel.isBooting
                    || viewModel.isCreatingSession
            )
            if viewModel.canAttachMoreBooks {
                Button {
                    viewModel.showAttachBookSheet = true
                } label: {
                    Label(
                        String(localized: "ai.attachment.attachAnotherBook", defaultValue: "Đính kèm thêm sách..."),
                        systemImage: "book.badge.plus"
                    )
                }
                .disabled(viewModel.isStreaming || viewModel.isUpdatingAttachment)
            }
            if viewModel.selectedSessionId != nil {
                Button(role: .destructive) {
                    viewModel.showDeleteSessionConfirm = true
                } label: {
                    Label(
                        String(localized: "ai.session.delete", defaultValue: "Xóa phiên hiện tại"),
                        systemImage: "trash"
                    )
                }
            }
        } label: {
            sessionMenuLabel
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .tint(.primary)
        .disabled(viewModel.isStreaming || viewModel.isCreatingSession || viewModel.isUpdatingAttachment)
        .accessibilityIdentifier("aiSessionMenu")
    }

    var attachedBooksStrip: some View {
        VStack(spacing: 4) {
            ForEach(viewModel.attachmentStatuses, id: \.attachment?.alias) { status in
                if let att = status.attachment {
                    attachedBookRow(status: status, attachment: att)
                }
            }
        }
    }

    private func attachedBookRow(status: StudyAttachmentStatus, attachment: BookAttachment) -> some View {
        HStack(spacing: 6) {
            Image(systemName: attachment.format == .pdf ? "doc.richtext" : "book.closed")
                .font(.caption2)
                .foregroundStyle(status.isReadOnly ? .orange : DesignTokens.accent)
            Text(status.displayTitle.isEmpty ? attachment.alias : status.displayTitle)
                .font(.caption)
                .foregroundStyle(status.isReadOnly ? .secondary : .primary)
                .lineLimit(1)
            Spacer(minLength: 4)
            attachmentRowTrailingControls(status: status, attachment: attachment)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
    }

    @ViewBuilder
    private func attachmentRowTrailingControls(status: StudyAttachmentStatus, attachment: BookAttachment) -> some View {
        if case .live = status {
            Button {
                Task {
                    await viewModel.toggleSpoilerGuard(
                        for: attachment,
                        enabled: !attachment.spoilerGuardEnabled
                    )
                }
            } label: {
                Label(
                    attachment.spoilerGuardEnabled
                        ? String(localized: "ai.spoiler.guardedShort", defaultValue: "Tới đã đọc")
                        : String(localized: "ai.spoiler.wholeBookShort", defaultValue: "Cả sách"),
                    systemImage: attachment.spoilerGuardEnabled ? "eye.slash" : "book"
                )
                .font(.caption2.weight(.medium))
                .foregroundStyle(attachment.spoilerGuardEnabled ? DesignTokens.accent : .secondary)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(
                    (attachment.spoilerGuardEnabled ? DesignTokens.accent : Color.secondary).opacity(0.12),
                    in: Capsule()
                )
            }
            .buttonStyle(.plain)
            .disabled(viewModel.isStreaming || viewModel.isUpdatingAttachment)
            .accessibilityIdentifier("aiSpoilerGuardToggle.\(attachment.alias)")
        } else if viewModel.canUpgradeAttachment(status) {
            Button(String(localized: "ai.attachment.upgradeShort", defaultValue: "Cập nhật")) {
                viewModel.requestUpgradeAttachment(status)
            }
            .font(.caption2.weight(.semibold))
            .disabled(viewModel.isStreaming || viewModel.isUpdatingAttachment)
        } else if case .missingBook = status {
            Text(String(localized: "ai.attachment.missingShort", defaultValue: "Đã xóa"))
                .font(.caption2)
                .foregroundStyle(.secondary)
        } else if case .staleRevision = status {
            Text(String(localized: "ai.attachment.staleShort", defaultValue: "Bản cũ"))
                .font(.caption2)
                .foregroundStyle(.orange)
        }

        Button {
            viewModel.requestDetachBook(attachment)
        } label: {
            Image(systemName: "xmark.circle.fill")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .buttonStyle(.plain)
        .disabled(viewModel.isStreaming || viewModel.isUpdatingAttachment)
        .accessibilityLabel(String(localized: "ai.attachment.detachShort", defaultValue: "Gỡ đính kèm"))
        .accessibilityIdentifier("aiDetachBook.\(attachment.alias)")
    }
}

struct StudyBannerStyle: ViewModifier {
    let color: Color

    func body(content: Content) -> some View {
        content
            .fixedSize(horizontal: false, vertical: true)
            .padding(DesignTokens.spacing12)
            .background(color.opacity(0.12), in: .rect(cornerRadius: DesignTokens.radiusMedium))
            .padding(.horizontal, DesignTokens.sidePadding)
            .padding(.top, DesignTokens.spacing8)
    }
}
