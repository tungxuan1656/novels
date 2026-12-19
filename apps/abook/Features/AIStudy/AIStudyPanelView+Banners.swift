import SwiftUI

extension AIStudyPanelView {
    var stopButton: some View {
        Button {
            Task { await viewModel.stopStreaming() }
        } label: {
            panelActionIcon("stop.fill", background: DesignTokens.error, foreground: .white)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(String(localized: "ai.composer.stop", defaultValue: "Dừng"))
        .accessibilityIdentifier("aiStopButton")
    }

    @ViewBuilder
    var bannersSection: some View {
        if !viewModel.isProviderConfigured {
            HStack(spacing: 8) {
                Image(systemName: "key.fill")
                    .foregroundStyle(.orange)
                Text(
                    String(
                        localized: "ai.unconfigured.banner",
                        defaultValue: "Chưa cấu hình API key hoặc máy chủ AI."
                    )
                )
                .font(.caption)
                Spacer()
                Button(String(localized: "ai.unconfigured.configure", defaultValue: "Cài đặt")) {
                    viewModel.showSettingsSheet = true
                }
                .font(.caption.weight(.semibold))
            }
            .modifier(StudyBannerStyle(color: .orange))
            .accessibilityIdentifier("aiUnconfiguredBanner")
        }

        if let missingAtt = viewModel.attachmentStatuses.compactMap({ status -> BookAttachment? in
            if case let .missingBook(att) = status {
                return att
            }
            return nil
        }).first {
            HStack(spacing: 8) {
                Image(systemName: "book.closed")
                    .foregroundStyle(.secondary)
                Text(
                    String(
                        localized: "ai.missingBook.banner",
                        defaultValue: "Sách không còn trên máy (chỉ xem)."
                    )
                )
                .font(.caption)
                Spacer()
                Button(String(localized: "ai.attachment.detachShort", defaultValue: "Gỡ đính kèm")) {
                    viewModel.requestDetachBook(missingAtt)
                }
                .font(.caption.weight(.semibold))
                .disabled(viewModel.isStreaming || viewModel.isUpdatingAttachment)
            }
            .modifier(StudyBannerStyle(color: .secondary))
            .accessibilityIdentifier("aiMissingBookBanner")
        } else if viewModel.isSelectedSessionReadOnly {
            HStack(spacing: 8) {
                Image(systemName: "lock.doc")
                    .foregroundStyle(.secondary)
                Text(
                    !viewModel.isStandaloneMode && viewModel.isBookRevisionStale
                        ? String(
                            localized: "ai.readOnly.staleReaderBanner",
                            defaultValue: """
                            Sách đã cập nhật bản mới — mở lại sách từ Thư viện hoặc tiếp tục ở tab Hội thoại.
                            """
                        )
                        : String(
                            localized: "ai.readOnly.banner",
                            defaultValue: "Phiên thuộc bản sách cũ (chỉ xem)."
                        )
                )
                .font(.caption)
                Spacer()
                if viewModel.canUpgradeStaleAttachmentInPlace {
                    Button(String(localized: "ai.attachment.upgrade", defaultValue: "Cập nhật bản mới")) {
                        viewModel.requestUpgradeAttachment()
                    }
                    .font(.caption.weight(.semibold))
                    .disabled(viewModel.isStreaming || viewModel.isUpdatingAttachment)
                }
                if !viewModel.isStandaloneMode, !viewModel.isBookDeleted {
                    Button(String(localized: "ai.session.new", defaultValue: "Phiên mới")) {
                        Task { await viewModel.createNewSession() }
                    }
                    .font(.caption.weight(.semibold))
                }
            }
            .modifier(StudyBannerStyle(color: .secondary))
            .accessibilityIdentifier("aiReadOnlyBanner")
        }

        if viewModel.isSessionInterrupted, !viewModel.isStreaming, !viewModel.isSelectedSessionReadOnly,
           viewModel.isSelectedSessionTranscriptReady
        { // swiftlint:disable:this opening_brace
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.arrow.trianglehead.counterclockwise")
                    .foregroundStyle(.orange)
                Text(
                    String(
                        localized: "ai.interrupted.banner",
                        defaultValue: "Lượt trước bị gián đoạn."
                    )
                )
                .font(.caption)
                Spacer()
                Button(String(localized: "common.retry", defaultValue: "Thử lại")) {
                    Task { await viewModel.retryInterruptedTurn() }
                }
                .font(.caption.weight(.semibold))
                Button(String(localized: "ai.interrupted.dismiss", defaultValue: "Bỏ qua")) {
                    viewModel.dismissInterruptedBanner()
                }
                .font(.caption)
            }
            .modifier(StudyBannerStyle(color: .orange))
            .accessibilityIdentifier("aiInterruptedBanner")
        }

        if let error = viewModel.errorMessage {
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
                Text(error)
                    .font(.caption)
                    .lineLimit(3)
                Spacer()
                if viewModel.sessionKind == .learn, !viewModel.isSelectedSessionTranscriptReady {
                    Button(String(localized: "common.retry", defaultValue: "Thử lại")) {
                        Task { await viewModel.reloadLearningTranscript() }
                    }
                    .font(.caption.weight(.semibold))
                    .disabled(viewModel.isBusyForTurn)
                } else {
                    Button(String(localized: "common.close", defaultValue: "Đóng")) {
                        viewModel.errorMessage = nil
                    }
                    .font(.caption)
                }
            }
            .modifier(StudyBannerStyle(color: .red))
        }
    }
}
