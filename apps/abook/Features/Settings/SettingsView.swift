import SwiftUI

struct SettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var viewModel: AISettingsViewModel

    init(
        settingsStore: SettingsStore? = nil,
        keyStore: (any APIKeyStore)? = nil,
        coordinator: (any StudyEngineControlling)? = nil,
        probeService: (any AIProviderProbing)? = nil
    ) {
        _viewModel = State(initialValue: AISettingsViewModel(
            settingsStore: settingsStore,
            keyStore: keyStore,
            coordinator: coordinator,
            probeService: probeService
        ))
    }

    var body: some View {
        NavigationStack {
            Form {
                generalSection
                moreSection
                appVersionFooter
            }
            .navigationTitle(String(localized: "settings.general.title", defaultValue: "Cài đặt"))
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(String(localized: "common.done", defaultValue: "Xong")) {
                        viewModel.flushCurrentDrafts()
                        dismiss()
                    }
                }
            }
            .onDisappear {
                viewModel.flushCurrentDrafts()
            }
        }
        #if os(macOS)
        .frame(minWidth: 560, minHeight: 620)
        #endif
    }
}

private extension SettingsView {
    var generalSection: some View {
        Section {
            NavigationLink {
                AIConfigurationView(viewModel: viewModel)
            } label: {
                settingsRow(
                    title: String(localized: "settings.general.aiConfig", defaultValue: "Cấu hình AI"),
                    subtitle: viewModel.activeSummaryText,
                    systemImage: "cpu",
                    tint: DesignTokens.accent
                )
            }

            NavigationLink {
                ReadAloudSettingsView()
            } label: {
                settingsRow(
                    title: String(localized: "readAloud.title", defaultValue: "Đọc thành tiếng"),
                    subtitle: nil,
                    systemImage: "speaker.wave.2",
                    tint: .blue
                )
            }

            comingSoonRow(
                title: String(localized: "settings.general.translation", defaultValue: "Dịch thuật"),
                systemImage: "character.book.closed",
                tint: .teal
            )

            NavigationLink {
                StudySettingsView(viewModel: viewModel)
            } label: {
                settingsRow(
                    title: String(localized: "settings.general.studyConfig", defaultValue: "Cấu hình học tập"),
                    subtitle: String(
                        localized: "settings.general.studyConfigSubtitle",
                        defaultValue: "Mẫu lệnh hỏi đáp, phân tích & câu hỏi trắc nghiệm"
                    ),
                    systemImage: "graduationcap",
                    tint: .orange
                )
            }
        }
    }

    var moreSection: some View {
        Section(String(localized: "settings.more.section", defaultValue: "Khác")) {
            // Will link directly to the GitHub issues/feedback page in a future release.
            comingSoonRow(
                title: String(localized: "settings.more.feedback", defaultValue: "Góp ý & Phản hồi"),
                systemImage: "bubble.left.and.exclamationmark.bubble.right",
                tint: .purple
            )

            NavigationLink {
                AboutView()
            } label: {
                settingsRow(
                    title: String(localized: "settings.more.about", defaultValue: "Giới thiệu"),
                    subtitle: nil,
                    systemImage: "info.circle",
                    tint: .secondary
                )
            }
        }
    }

    var appVersionFooter: some View {
        Section {
            VStack(spacing: 4) {
                Text(Self.appDisplayName)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.secondary)
                Text(Self.appVersionSummary)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 4)
            .listRowBackground(Color.clear)
        }
    }

    func settingsRow(
        title: String,
        subtitle: String?,
        systemImage: String,
        tint: Color
    ) -> some View {
        HStack(spacing: 12) {
            Image(systemName: systemImage)
                .font(.body)
                .foregroundStyle(tint)
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.body)
                if let subtitle {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
        }
        .padding(.vertical, 2)
    }

    func comingSoonRow(title: String, systemImage: String, tint: Color) -> some View {
        HStack(spacing: 12) {
            Image(systemName: systemImage)
                .font(.body)
                .foregroundStyle(tint.opacity(0.65))
                .frame(width: 24)
            Text(title)
                .font(.body)
                .foregroundStyle(.secondary)
            Spacer()
            Text(String(localized: "settings.general.comingSoon", defaultValue: "Sắp ra mắt"))
                .font(.caption2.weight(.medium))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Color.secondary.opacity(0.12), in: Capsule())
        }
        .padding(.vertical, 2)
    }
}

extension SettingsView {
    static var appDisplayName: String {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
            ?? (Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String)
            ?? "Sách"
    }

    static var appVersionSummary: String {
        let shortVersion = (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "1.0"
        let buildNumber = (Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String) ?? "1"
        return String(
            localized: "settings.about.versionSummary",
            defaultValue: "Phiên bản \(shortVersion) (\(buildNumber))"
        )
    }
}
