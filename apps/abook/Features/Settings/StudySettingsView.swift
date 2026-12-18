import SwiftUI

struct StudySettingsView: View {
    @Bindable var viewModel: AISettingsViewModel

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
                let text = viewModel.guidedPhasePrompts[phase] ?? phase.defaultPrompt
                promptEditorBlock(
                    title: phase.displayName,
                    text: Binding(
                        get: { viewModel.guidedPhasePrompts[phase] ?? phase.defaultPrompt },
                        set: { viewModel.updateGuidedPhasePrompt($0, for: phase) }
                    ),
                    charCount: text.count,
                    maxChars: GuidedStudyPhase.maxCustomChars,
                    minHeight: 72,
                    onReset: { viewModel.resetGuidedPhasePrompt(for: phase) }
                )
            }
        } header: {
            HStack {
                Text(String(localized: "settings.study.guidedPromptsHeader", defaultValue: "Bộ prompt Học chủ động"))
                Spacer()
                Button(String(localized: "settings.study.resetAllPhases", defaultValue: "Khôi phục tất cả")) {
                    viewModel.resetAllGuidedPhasePrompts()
                }
                .font(.caption)
                .textCase(nil)
            }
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
                let text = viewModel.promptTexts[preset] ?? preset.defaultPrompt
                promptEditorBlock(
                    title: preset.displayName,
                    text: Binding(
                        get: { viewModel.promptTexts[preset] ?? preset.defaultPrompt },
                        set: { viewModel.updatePrompt($0, for: preset) }
                    ),
                    charCount: text.count,
                    maxChars: StudyPromptPresetID.maxCustomChars,
                    minHeight: 80,
                    onReset: { viewModel.resetPrompt(for: preset) }
                )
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

    // swiftlint:disable:next function_parameter_count
    private func promptEditorBlock(
        title: String,
        text: Binding<String>,
        charCount: Int,
        maxChars: Int,
        minHeight: CGFloat,
        onReset: @escaping () -> Void
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(title)
                    .font(.subheadline.weight(.medium))
                Spacer()
                Text("\(charCount)/\(maxChars)")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(charCount >= maxChars ? .orange : .secondary)
                Button(
                    String(localized: "settings.ai.resetPreset", defaultValue: "Khôi phục mặc định"),
                    action: onReset
                )
                .font(.caption)
            }

            TextEditor(text: text)
                .frame(minHeight: minHeight)
                .font(.caption)
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .stroke(Color.secondary.opacity(0.25), lineWidth: 1)
                )
        }
        .padding(.vertical, 4)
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
