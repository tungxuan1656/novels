import SwiftUI

struct StudySettingsView: View {
    let viewModel: AISettingsViewModel

    var body: some View {
        Form {
            methodologySection
            guidedPhasesSection
            standardPresetsSection
        }
        .navigationTitle(String(localized: "settings.general.studyConfig", defaultValue: "Cấu hình học tập"))
    }

    private var methodologySection: some View {
        Section {
            ForEach(GuidedStudyPhase.allCases) { phase in
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: phase.iconName)
                        .font(.subheadline)
                        .foregroundStyle(DesignTokens.accent)
                        .frame(width: 22, alignment: .center)
                        .padding(.top, 2)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(phase.displayName)
                            .font(.subheadline.weight(.semibold))
                        Text(phase.summary)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.vertical, 2)
            }
        } header: {
            Text(String(localized: "settings.study.methodologyHeader", defaultValue: "Phương pháp Học chủ động"))
        } footer: {
            Text(
                String(
                    localized: "settings.study.methodologyFooter",
                    defaultValue: """
                    Giới hạn hệ thống không thể bị ghi đè bởi prompt: Spoiler Guard theo tiến độ đã đọc, phạm vi \
                    công cụ đọc sách (2–4 bước + 1 thẻ vận dụng mỗi lộ trình), và cổng tự nhớ trước khi xem lời giải \
                    khi học ngoại tuyến.
                    """
                )
            )
        }
    }

    private var guidedPhasesSection: some View {
        Section {
            ForEach(GuidedStudyPhase.allCases) { phase in
                StudyPromptRow(
                    title: phase.displayName,
                    text: viewModel.guidedPhasePrompts[phase] ?? phase.defaultPrompt,
                    defaultText: phase.defaultPrompt,
                    maxChars: GuidedStudyPhase.maxCustomChars
                ) { draft, original in
                    viewModel.updateGuidedPhasePrompt(draft, for: phase, replacing: original)
                }
            }

            Button(String(localized: "settings.study.resetAllPhases", defaultValue: "Khôi phục tất cả")) {
                viewModel.resetAllGuidedPhasePrompts()
            }
        } header: {
            Text(String(localized: "settings.study.guidedPromptsHeader", defaultValue: "Bộ prompt Học chủ động"))
        } footer: {
            Text(
                String(
                    localized: "settings.study.guidedPromptsFooter",
                    defaultValue: """
                    Tối đa \(GuidedStudyPhase.maxCustomChars) ký tự mỗi giai đoạn. Để trống sẽ tự động dùng lại \
                    mặc định an toàn khi chạy chế độ Học sâu.
                    """
                )
            )
        }
    }

    private var standardPresetsSection: some View {
        Section {
            ForEach(StudyPromptPresetID.standardPresets) { preset in
                StudyPromptRow(
                    title: preset.displayName,
                    text: viewModel.promptTexts[preset] ?? preset.defaultPrompt,
                    defaultText: preset.defaultPrompt,
                    maxChars: StudyPromptPresetID.maxCustomChars
                ) { draft, original in
                    viewModel.updatePrompt(draft, for: preset, replacing: original)
                }
            }
        } header: {
            Text(String(localized: "settings.ai.presetsHeader", defaultValue: "Các mẫu lệnh khác"))
        } footer: {
            Text(
                String(
                    localized: "settings.ai.presetsFooter",
                    defaultValue: """
                    Tối đa \(StudyPromptPresetID.maxCustomChars) ký tự mỗi mẫu lệnh. Quy tắc chống tiết lộ nội dung \
                    (Spoiler Guard) và phạm vi công cụ luôn được thực thi tự động ở lớp hệ thống.
                    """
                )
            )
        }
    }
}

struct AboutView: View {
    var body: some View {
        Form {
            Section {
                VStack(spacing: 10) {
                    Image(systemName: "books.vertical.fill")
                        .font(.system(size: 40))
                        .foregroundStyle(DesignTokens.accent)
                    Text(SettingsView.appDisplayName)
                        .font(.title2.weight(.semibold))
                    Text(SettingsView.appVersionSummary)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
            }

            Section(String(localized: "settings.about.introHeader", defaultValue: "Giới thiệu")) {
                Text(
                    String(
                        localized: "settings.about.description",
                        defaultValue: """
                        Sách là ứng dụng đọc sách EPUB và PDF ưu tiên ngoại tuyến trên iPhone, iPad và Mac, \
                        tích hợp trợ lý học tập AI theo từng cuốn sách giúp bạn hỏi đáp, phân tích chương và \
                        ôn luyện kiến thức mà vẫn tôn trọng tiến độ đọc hiện tại.
                        """
                    )
                )
                .font(.subheadline)
                .foregroundStyle(.secondary)
            }

            Section(String(localized: "settings.about.privacyHeader", defaultValue: "Quyền riêng tư")) {
                Text(
                    String(
                        localized: "settings.about.privacyDetail",
                        defaultValue: """
                        Thư viện sách, tiến độ đọc và lịch sử phiên học tập được lưu cục bộ trên thiết bị. \
                        API key được bảo vệ bằng Apple Keychain và chỉ gửi tới nhà cung cấp AI bạn đã cấu hình \
                        khi bạn chủ động gửi câu hỏi.
                        """
                    )
                )
                .font(.subheadline)
                .foregroundStyle(.secondary)
            }
        }
        .navigationTitle(String(localized: "settings.more.about", defaultValue: "Giới thiệu"))
    }
}
