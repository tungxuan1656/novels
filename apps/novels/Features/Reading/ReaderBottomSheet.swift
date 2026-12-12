import SwiftUI

// swiftlint:disable:next type_body_length
struct ReaderBottomSheet: View {
    @Bindable var settingsStore: SettingsStore
    var viewModel: ReaderViewModel?
    var onClose: () -> Void
    @Environment(Router.self) private var router: Router?
    @State private var diagnosticsStore: DiagnosticsStore = .shared

    let fonts = ReaderFontMapper.fonts

    private var theme: ReadingTheme {
        settingsStore.readingTheme
    }

    var body: some View {
        ScrollView {
            BottomSheetView {
                VStack(spacing: 12) {
                    HStack {
                        Text("Cài đặt đọc")
                            .font(.headline)
                            .foregroundStyle(theme.textPrimary)
                        Spacer()
                        Button {
                            onClose()
                            router?.push(.settings)
                        } label: {
                            Image(systemName: "gearshape")
                                .font(.system(size: 18))
                                .foregroundStyle(theme.iconTint)
                        }
                        .accessibilityLabel("Cài đặt")
                        .a11yHitTarget()
                        #if os(macOS)
                        Button("Đóng", action: onClose)
                            .keyboardShortcut(.cancelAction)
                        #endif
                    }
                    .padding(.top, 4)

                    themeDivider

                    themeSection
                    themeDivider

                    if let viewModel {
                        aiModeSection(viewModel: viewModel)
                        themeDivider
                    }

                    HStack {
                        Text("Phông chữ")
                            .font(.subheadline)
                            .foregroundStyle(theme.textPrimary)
                        Spacer()
                        Picker("Phông chữ", selection: Binding(
                            get: { ReaderFontMapper.normalizedFontName(settingsStore.typography.font) },
                            set: {
                                settingsStore.typography.font = ReaderFontMapper.normalizedFontName($0)
                                settingsStore.save()
                            }
                        )) {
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
                        title: "Cỡ chữ",
                        value: Binding(
                            get: { settingsStore.typography.fontSize },
                            set: { clampAndSaveFontSize($0) }
                        ),
                        range: 12 ... 40,
                        step: 1,
                        format: "%.0f"
                    )

                    stepperRow(
                        title: "Giãn dòng",
                        value: Binding(
                            get: { settingsStore.typography.lineHeight },
                            set: { clampAndSaveLineHeight($0) }
                        ),
                        range: 1.0 ... 50,
                        step: 0.5,
                        format: "%.1f"
                    )

                    if viewModel == nil {
                        epubAlignmentSection
                    }
                }
                .padding(.horizontal, DesignTokens.spacing12)
                .padding(.bottom, DesignTokens.spacing16)
            }
        }
        #if os(iOS)
        // Brighten partial-detent Liquid Glass on light themes over the dimmed reader backdrop.
        .background(theme.isDark ? Color.clear : Color.white.opacity(0.75))
        #endif
        .preferredColorScheme(theme.preferredColorScheme)
        .task {
            guard viewModel != nil else { return }
            await diagnosticsStore.observe()
        }
    }

    private var themeDivider: some View {
        Rectangle()
            .fill(theme.borderColor)
            .frame(height: 1)
            .accessibilityHidden(true)
    }

    private var themeSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Màu nền")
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
        .accessibilityHint("Chọn màu nền \(option.title)")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func aiModeSection(viewModel: ReaderViewModel) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Chế độ đọc")
                    .font(.subheadline)
                    .foregroundStyle(theme.textPrimary)
                Spacer()
                Button("Xử lý lại") {
                    Task { await viewModel.reprocess() }
                }
                .buttonStyle(.borderless)
                .font(.caption)
                .disabled(viewModel.aiMode == .none || viewModel.isAIProcessing)
                .opacity(viewModel.aiMode == .none || viewModel.isAIProcessing ? 0.4 : 1)
                .accessibilityIdentifier("reprocessButton")
            }

            Picker(
                "Chế độ đọc",
                selection: Binding(
                    get: { viewModel.aiMode },
                    set: { newValue in
                        Task { await viewModel.setAIMode(newValue) }
                    }
                )
            ) {
                ForEach(AIMode.allCases) { mode in
                    Text(mode.title).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .accessibilityIdentifier("aiModePicker")
            .frame(minHeight: 36)

            if viewModel.aiMode == .bilingual {
                bilingualLanguageSection
            }
            #if os(iOS)
            if viewModel.aiMode != .none {
                Button {
                    Task { await viewModel.startBackgroundPrefetch() }
                } label: {
                    Label("Xử lý trước khi về Home", systemImage: "arrow.down.circle")
                        .font(.subheadline)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .disabled(settingsStore.effectivePrefetchCount() == 0)
                .accessibilityIdentifier("backgroundPrefetchButton")
                Text(
                    "Chủ động xử lý các chương tiếp theo ngay cả khi về Home. iOS có thể tạm dừng khi thiếu tài nguyên."
                )
                .font(.caption)
                .foregroundStyle(theme.textMuted)
            }
            #endif
            apiLogButton(viewModel: viewModel)
        }
    }

    private var bilingualLanguageSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Ngôn ngữ chính: \(settingsStore.bilingualEnglishPrimary ? "Tiếng Anh" : "Tiếng Việt")")
                    .font(.subheadline)
                    .foregroundStyle(theme.textPrimary)

                Spacer()

                Button {
                    settingsStore.bilingualEnglishPrimary.toggle()
                    settingsStore.save()
                } label: {
                    Image(systemName: "arrow.left.arrow.right")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(theme.accentColor)
                        .frame(width: 32, height: 32)
                        .background(theme.chipBackground)
                        .clipShape(Circle())
                }
                .buttonStyle(.plain)
                .a11yHitTarget()
                .disabled(settingsStore.bilingualHideOption != .none)
                .opacity(settingsStore.bilingualHideOption == .none ? 1 : 0.4)
                .accessibilityIdentifier("swapBilingualLanguageButton")
                .accessibilityLabel("Đổi ngôn ngữ chính")
                .accessibilityValue(settingsStore.bilingualEnglishPrimary ? "Tiếng Anh" : "Tiếng Việt")
                .accessibilityHint(
                    settingsStore.bilingualHideOption == .none
                        ? "Hoán đổi ngôn ngữ chính và phụ"
                        : "Không thể đổi khi đang ẩn một ngôn ngữ"
                )
            }
            .frame(minHeight: 36)
            .contentShape(Rectangle())

            VStack(alignment: .leading, spacing: 6) {
                Text("Ẩn một phần")
                    .font(.subheadline)
                    .foregroundStyle(theme.textPrimary)

                Picker(
                    "Ẩn một phần",
                    selection: Binding(
                        get: { settingsStore.bilingualHideOption },
                        set: { newValue in
                            settingsStore.setBilingualHideOption(newValue)
                        }
                    )
                ) {
                    ForEach(BilingualHideOption.allCases) { option in
                        Text(option.title).tag(option)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .accessibilityIdentifier("bilingualHidePicker")
                .frame(minHeight: 36)
            }
        }
    }

    private func apiLogButton(viewModel: ReaderViewModel) -> some View {
        let failedRuns = diagnosticsStore.failedRunCount(bookId: viewModel.bookId)
        let hasErrors = failedRuns > 0
        let title = hasErrors ? "Nhật ký · \(failedRuns) lần thất bại" : "Nhật ký"
        let voiceLabel = hasErrors
            ? "Nhật ký chẩn đoán, có \(failedRuns) lần xử lý thất bại trong sách này"
            : "Nhật ký chẩn đoán"
        let hint = hasErrors ? "Mở nhật ký, lọc các lần xử lý thất bại" : "Mở nhật ký chẩn đoán"
        let initialFilter: LogKindFilter = hasErrors ? .error : .all
        return Button {
            onClose()
            if router?.push(.apiLog(bookId: viewModel.bookId, initialFilter: initialFilter)) == true {
                viewModel.prepareForLog()
            }
        } label: {
            HStack(spacing: 8) {
                ZStack(alignment: .topTrailing) {
                    Image(systemName: "doc.text.magnifyingglass")
                        .foregroundStyle(theme.iconTint)
                    if hasErrors {
                        Circle()
                            .fill(DesignTokens.error)
                            .frame(width: 10, height: 10)
                            .offset(x: 5, y: -4)
                            .accessibilityHidden(true)
                    }
                }
                Text(title)
                    .font(.subheadline)
                    .foregroundStyle(theme.textPrimary)
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.caption)
                    .foregroundStyle(theme.iconTint)
                    .accessibilityHidden(true)
            }
            .frame(maxWidth: .infinity, minHeight: 44)
            .contentShape(Rectangle())
        }
        .accessibilityIdentifier("apiLogButton")
        .accessibilityLabel(voiceLabel)
        .accessibilityHint(hint)
        .task {
            await diagnosticsStore.refresh()
        }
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
            Text("Căn lề")
                .font(.subheadline)
                .foregroundStyle(theme.textPrimary)
            Spacer()
            Picker(
                "Căn lề",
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
