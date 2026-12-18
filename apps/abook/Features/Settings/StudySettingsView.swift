import SwiftUI

struct StudySettingsView: View {
    @Bindable var viewModel: AISettingsViewModel

    var body: some View {
        Form {
            Section {
                ForEach(StudyPromptPresetID.allCases) { preset in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(preset.displayName)
                                .font(.subheadline.weight(.medium))
                            Spacer()
                            Button(
                                String(localized: "settings.ai.resetPreset", defaultValue: "Khôi phục mặc định")
                            ) {
                                viewModel.resetPrompt(for: preset)
                            }
                            .font(.caption)
                        }

                        TextEditor(
                            text: Binding(
                                get: { viewModel.promptTexts[preset] ?? preset.defaultPrompt },
                                set: { viewModel.updatePrompt($0, for: preset) }
                            )
                        )
                        .frame(minHeight: 80)
                        .font(.caption)
                        .overlay(
                            RoundedRectangle(cornerRadius: 8)
                                .stroke(Color.secondary.opacity(0.25), lineWidth: 1)
                        )
                    }
                    .padding(.vertical, 4)
                }
            } header: {
                Text(String(localized: "settings.ai.presetsHeader", defaultValue: "Mẫu lệnh học tập"))
            } footer: {
                Text(
                    String(
                        localized: "settings.ai.presetsFooter",
                        defaultValue: """
                        Quy tắc chống tiết lộ nội dung (Spoiler Guard) và phạm vi công cụ luôn được thực thi \
                        tự động ở lớp hệ thống, nằm ngoài phần prompt chỉnh sửa này.
                        """
                    )
                )
            }
        }
        .navigationTitle(String(localized: "settings.general.studyConfig", defaultValue: "Cấu hình học tập"))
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
