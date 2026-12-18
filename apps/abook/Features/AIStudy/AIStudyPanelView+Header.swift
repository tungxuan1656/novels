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

            Spacer()

            Button {
                viewModel.showSettingsSheet = true
            } label: {
                Image(systemName: "gearshape")
                    .font(.subheadline)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(String(localized: "settings.title", defaultValue: "Cài đặt AI"))
            .accessibilityIdentifier("aiPanelSettingsButton")

            if showsCloseButton {
                Button(action: onClose) {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(String(localized: "common.close", defaultValue: "Đóng"))
                .accessibilityIdentifier("aiPanelCloseButton")
            }
        }
        .padding(.horizontal, DesignTokens.spacing12)
        .padding(.vertical, DesignTokens.spacing8)
    }

    var standaloneHeaderControls: some View {
        Menu {
            if viewModel.selectedSession?.primaryAttachment == nil {
                Button {
                    viewModel.showAttachBookSheet = true
                } label: {
                    Label(
                        String(localized: "ai.attachment.attachBook", defaultValue: "Đính kèm sách..."),
                        systemImage: "book.badge.plus"
                    )
                }
                .disabled(viewModel.isStreaming || viewModel.isUpdatingAttachment || viewModel.selectedSession == nil)
            } else {
                if case .staleRevision = viewModel.activeAttachmentStatus {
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
                Button {
                    viewModel.requestDetachBook()
                } label: {
                    Label(
                        String(localized: "ai.attachment.detach", defaultValue: "Gỡ đính kèm sách"),
                        systemImage: "link.badge.minus"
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
            HStack(spacing: 4) {
                Image(systemName: "sparkles")
                    .foregroundStyle(DesignTokens.accent)
                Text(
                    viewModel.selectedSession?.title
                        ?? String(localized: "ai.panel.title", defaultValue: "Trợ lý học tập AI")
                )
                .font(.subheadline.weight(.semibold))
                .lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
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
            HStack(spacing: 4) {
                Image(systemName: "sparkles")
                    .foregroundStyle(DesignTokens.accent)
                Text(
                    viewModel.selectedSession?.title
                        ?? String(localized: "ai.panel.title", defaultValue: "Trợ lý học tập AI")
                )
                .font(.subheadline.weight(.semibold))
                .lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .disabled(viewModel.isStreaming || viewModel.isCreatingSession || viewModel.isUpdatingAttachment)
        .accessibilityIdentifier("aiSessionMenu")
    }
}
