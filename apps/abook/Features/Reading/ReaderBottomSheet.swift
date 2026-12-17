import SwiftUI

struct ReaderBottomSheet: View {
    @Bindable var settingsStore: SettingsStore
    var onClose: () -> Void

    let fonts = ReaderFontMapper.fonts

    private var theme: ReadingTheme {
        settingsStore.readingTheme
    }

    var body: some View {
        ScrollView {
            BottomSheetView {
                VStack(spacing: 12) {
                    HStack {
                        Text(String(localized: "reader.sheet.title", defaultValue: "Cài đặt đọc"))
                            .font(.headline)
                            .foregroundStyle(theme.textPrimary)
                        Spacer()
                        #if os(macOS)
                        Button(String(localized: "common.close", defaultValue: "Đóng"), action: onClose)
                            .keyboardShortcut(.cancelAction)
                        #endif
                    }
                    .padding(.top, 4)

                    themeDivider

                    themeSection
                    themeDivider

                    HStack {
                        Text(String(localized: "reader.sheet.font", defaultValue: "Phông chữ"))
                            .font(.subheadline)
                            .foregroundStyle(theme.textPrimary)
                        Spacer()
                        Picker(
                            String(localized: "reader.sheet.font", defaultValue: "Phông chữ"),
                            selection: Binding(
                                get: { ReaderFontMapper.normalizedFontName(settingsStore.typography.font) },
                                set: {
                                    settingsStore.typography.font = ReaderFontMapper.normalizedFontName($0)
                                    settingsStore.save()
                                }
                            )
                        ) {
                            ForEach(fonts, id: \.self) { font in
                                Text(font).tag(font)
                            }
                        }
                        .pickerStyle(.menu)
                        .tint(theme.textPrimary)
                        .accessibilityIdentifier("fontPicker")
                    }
                    .frame(minHeight: 36)

                    stepperRow(
                        title: String(localized: "reader.sheet.fontSize", defaultValue: "Cỡ chữ"),
                        value: Binding(
                            get: { settingsStore.typography.fontSize },
                            set: { clampAndSaveFontSize($0) }
                        ),
                        range: 12 ... 40,
                        step: 1,
                        format: "%.0f"
                    )

                    stepperRow(
                        title: String(localized: "reader.sheet.lineHeight", defaultValue: "Giãn dòng"),
                        value: Binding(
                            get: { settingsStore.typography.lineHeight },
                            set: { clampAndSaveLineHeight($0) }
                        ),
                        range: 1.0 ... 50,
                        step: 0.5,
                        format: "%.1f"
                    )

                    epubAlignmentSection
                }
                .padding(.horizontal, DesignTokens.spacing12)
                .padding(.bottom, DesignTokens.spacing16)
            }
        }
        #if os(iOS)
        .background(theme.isDark ? Color.clear : Color.white.opacity(0.75))
        #endif
        .preferredColorScheme(theme.preferredColorScheme)
    }

    private var themeDivider: some View {
        Rectangle()
            .fill(theme.borderColor)
            .frame(height: 1)
            .accessibilityHidden(true)
    }

    private var themeSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(String(localized: "reader.sheet.theme", defaultValue: "Màu nền"))
                .font(.subheadline)
                .foregroundStyle(theme.textPrimary)
            HStack(spacing: 8) {
                ForEach(ReadingTheme.allCases) { option in
                    themeOption(option: option)
                }
            }
            .sensoryFeedback(.selection, trigger: settingsStore.readingTheme)
            .accessibilityIdentifier("themePicker")
        }
    }

    private func themeOption(option: ReadingTheme) -> some View {
        let isSelected = option == theme
        return Button {
            settingsStore.readingTheme = option
            settingsStore.save()
        } label: {
            VStack(spacing: 6) {
                ZStack {
                    Circle()
                        .fill(option.background)
                        .frame(width: 42, height: 42)
                        .overlay(
                            Circle()
                                .strokeBorder(
                                    isSelected ? theme.accentColor : theme.borderColor,
                                    lineWidth: isSelected ? 2.5 : 1
                                )
                        )
                    if isSelected {
                        Image(systemName: "checkmark")
                            .font(.system(size: 15, weight: .bold))
                            .foregroundStyle(option.textPrimary)
                            .accessibilityHidden(true)
                    }
                }
                .frame(width: 42, height: 42)
                Text(option.title)
                    .font(.system(size: 12, weight: isSelected ? .semibold : .regular))
                    .foregroundStyle(theme.textPrimary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("theme-\(option.rawValue)")
        .accessibilityLabel(option.title)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func stepperRow(
        title: String,
        value: Binding<Double>,
        range: ClosedRange<Double>,
        step: Double,
        format: String
    ) -> some View {
        HStack {
            Text(title)
                .font(.subheadline)
                .foregroundStyle(theme.textPrimary)
            Spacer()
            HStack(spacing: 8) {
                Stepper(value: value, in: range, step: step) {
                    Text(title)
                }
                .labelsHidden()
                .accessibilityLabel(title)
                .accessibilityValue(String(format: format, value.wrappedValue))

                Text(String(format: format, value.wrappedValue))
                    .font(.subheadline)
                    .monospacedDigit()
                    .foregroundStyle(theme.textPrimary)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .frame(minWidth: 48, alignment: .trailing)
            }
        }
        .frame(minHeight: 36)
        .contentShape(Rectangle())
    }

    private var epubAlignmentSection: some View {
        HStack {
            Text(String(localized: "reader.sheet.alignment", defaultValue: "Căn lề"))
                .font(.subheadline)
                .foregroundStyle(theme.textPrimary)
            Spacer()
            Picker(
                String(localized: "reader.sheet.alignment", defaultValue: "Căn lề"),
                selection: Binding(
                    get: { settingsStore.epubTextAlignment },
                    set: {
                        settingsStore.epubTextAlignment = $0
                        settingsStore.save()
                    }
                )
            ) {
                ForEach(EPUBTextAlignment.allCases) { option in
                    Text(option.title).tag(option)
                }
            }
            .pickerStyle(.menu)
            .labelsHidden()
            .tint(theme.textPrimary)
            .accessibilityIdentifier("epubTextAlignmentPicker")
        }
        .frame(minHeight: 36)
    }

    private func clampAndSaveFontSize(_ value: Double) {
        settingsStore.typography.fontSize = min(max(12, value), 40)
        settingsStore.save()
    }

    private func clampAndSaveLineHeight(_ value: Double) {
        settingsStore.typography.lineHeight = min(max(1.0, value), 50)
        settingsStore.save()
    }
}
