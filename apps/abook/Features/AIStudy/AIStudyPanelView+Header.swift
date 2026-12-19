import SwiftUI

extension AIStudyPanelView {
    var panelHeader: some View {
        HStack(spacing: DesignTokens.spacing8) {
            if viewModel.isStandaloneMode {
                standaloneHeaderControls
            } else {
                readerSessionMenu
            }

            Spacer(minLength: 0)

            HStack(spacing: 0) {
                if viewModel.sessionKind != .followUp {
                    sourcesButton
                }
                if let plan = viewModel.selectedSession?.learning?.plan {
                    Button {
                        showsLearningPlan = true
                    } label: {
                        panelActionIcon("list.bullet.rectangle")
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(String(
                        localized: "learn.plan.position",
                        defaultValue: "Kế hoạch học · \(plan.current + 1)/\(plan.topics.count)"
                    ))
                }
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
            .lineLimit(1)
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

    var sourcesButton: some View {
        let count = viewModel.attachmentStatuses.compactMap(\.attachment).count
        return Button {
            showsSources = true
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "books.vertical")
                Text(count.formatted())
                    .monospacedDigit()
            }
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, DesignTokens.spacing8)
            .frame(height: 34)
            .background(.primary.opacity(0.06), in: Capsule())
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(String(localized: "ai.attachment.sources", defaultValue: "Nguồn"))
        .accessibilityValue(count.formatted())
        .accessibilityIdentifier("aiSourcesButton")
    }

    var sourcesSheet: some View {
        AIStudySourcesSheet(viewModel: viewModel)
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
