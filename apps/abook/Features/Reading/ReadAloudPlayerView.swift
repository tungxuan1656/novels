import AVFoundation
import Combine
import SwiftUI

struct ReadAloudPlayerView: View {
    let theme: ReadingTheme
    let typography: TypographySetting
    let source: EPUBReadAloudSource
    let isSourceCurrent: () -> Bool

    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var playback: ReadAloudPlayback?
    @State private var preparationError: String?
    @State private var startError: String?
    @State private var showingConsent = false
    @State private var consentRevision = 0
    @State private var scrollPosition = ScrollPosition(idType: Int.self)
    @State private var visibleLoadingPhase: ReadAloudPlayback.Phase?
    private let settings = ReadAloudSettings.shared

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if let playback {
                    player(playback)
                } else if let preparationError {
                    ContentUnavailableView {
                        Label(
                            String(localized: "readAloud.unavailable", defaultValue: "Không thể đọc thành tiếng"),
                            systemImage: "speaker.slash"
                        )
                    } description: {
                        Text(verbatim: preparationError)
                    }
                } else {
                    ProgressView(String(localized: "readAloud.preparing", defaultValue: "Đang chuẩn bị văn bản…"))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(theme.background)
            .foregroundStyle(theme.textPrimary)
            .navigationTitle(Text(verbatim: source.book.title))
            #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
            #endif
                .toolbar {
                    ToolbarItem(placement: .primaryAction) {
                        Button(role: .close) {
                            playback?.stop()
                            dismiss()
                        }
                    }
                }
        }
        #if os(macOS)
        .frame(minWidth: 420, minHeight: 460)
        #endif
        .preferredColorScheme(theme.preferredColorScheme)
        #if os(iOS)
            .presentationDetents([.large])
        #endif
            .task { await prepare() }
            .onDisappear { playback?.stop() }
            .onChange(of: settings.configurationRevision) {
                showingConsent = false
                playback?.stop()
                startError = nil
            }
            .onReceive(NotificationCenter.default.publisher(for: .abookLibraryDidChange)) { _ in
                if !isSourceCurrent() {
                    markSourceUnavailable()
                }
            }
        #if os(iOS)
            .onReceive(audioNotifications(AVAudioSession.interruptionNotification)) { note in
                let kind = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
                if kind == AVAudioSession.InterruptionType.began.rawValue {
                    playback?.pause(deactivateSession: false)
                }
            }
            .onReceive(audioNotifications(AVAudioSession.routeChangeNotification)) { note in
                let reason = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
                if reason == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue {
                    playback?.pause()
                }
            }
        #endif
            .alert(
                String(localized: "readAloud.consent.title", defaultValue: "Gửi câu đọc tới VieNeu-TTS?"),
                isPresented: $showingConsent
            ) {
                Button(String(localized: "readAloud.cancel", defaultValue: "Hủy"), role: .cancel) {}
                Button(String(localized: "readAloud.confirm", defaultValue: "Đồng ý")) {
                    guard settings.configurationRevision == consentRevision, let playback,
                          scenePhase != .background else { return }
                    settings.confirmHTTP(key: settings.values.usesKey, text: true)
                    play(playback)
                }
            } message: {
                Text(consentMessage)
            }
    }

    private var consentMessage: String {
        let destination = settings.destination?.origin.absoluteString ?? ""
        if settings.values.usesKey, !settings.values.keyConfirmed {
            return String(
                localized: "readAloud.consent.textAndKey",
                defaultValue: "Khi phát, văn bản và API key sẽ được gửi qua HTTP tới \(destination). Nếu dùng máy chủ từ xa, hãy kiểm tra mạng Tailscale."
            )
        }
        return String(
            localized: "readAloud.consent.text",
            defaultValue: "Khi phát, các câu sẽ được gửi qua HTTP tới \(destination). Nếu dùng máy chủ từ xa, hãy kiểm tra mạng Tailscale."
        )
    }

    private func player(_ playback: ReadAloudPlayback) -> some View {
        VStack(spacing: 12) {
            Text(verbatim: playback.chapter.title)
                .font(.headline)
                .multilineTextAlignment(.center)
                .padding(.horizontal)
            GeometryReader { viewport in
                transcript(playback, verticalMargin: viewport.size.height / 2)
            }
            footer(playback)
        }
        .padding(.vertical)
    }

    private func transcript(_ playback: ReadAloudPlayback, verticalMargin: CGFloat) -> some View {
        let rows = playback.rows
        let font = ReaderFontMapper.readAloudFont(typography)
        return ScrollView {
            LazyVStack(spacing: DesignTokens.spacing8) {
                ForEach(rows.indices, id: \.self) { index in
                    sentence(rows[index], at: index, in: playback)
                }
            }
            .scrollTargetLayout()
            .font(font)
            .frame(maxWidth: 640)
            .padding(.horizontal, DesignTokens.spacing16)
            .frame(maxWidth: .infinity)
        }
        .contentMargins(.vertical, verticalMargin, for: .scrollContent)
        .scrollPosition($scrollPosition)
        .onChange(of: [playback.chapter.index, playback.index], initial: true) { before, after in
            let animate = !reduceMotion && before != after
            withAnimation(animate ? .easeInOut(duration: 0.28) : nil) {
                scrollPosition.scrollTo(id: playback.index, anchor: .center)
            }
        }
    }

    private func sentence(_ text: String, at index: Int, in playback: ReadAloudPlayback) -> some View {
        let selected = index == playback.index
        return Button {
            playback.select(index)
            startError = nil
        } label: {
            Text(verbatim: text)
                .foregroundStyle(theme.textPrimary.opacity(selected ? 1 : 0.68))
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity, minHeight: 44)
                .padding(DesignTokens.spacing12)
                .background(selected ? theme.chipBackground : .clear, in: .rect(cornerRadius: 24))
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func footer(_ playback: ReadAloudPlayback) -> some View {
        let synthesizing = String(localized: "readAloud.synthesizing", defaultValue: "Đang tạo giọng đọc…")
        return VStack(spacing: 8) {
            chapterProgress(playback)
            if let startError {
                Text(verbatim: startError).foregroundStyle(.red)
            } else {
                // swiftlint:disable switch_case_alignment
                switch playback.phase {
                    case .chapterFailed:
                        Text(String(
                            localized: "readAloud.chapterFailed",
                            defaultValue: "Không thể mở chương tiếp theo."
                        ))
                        .foregroundStyle(.red)
                    case .finished:
                        Text(String(localized: "readAloud.bookComplete", defaultValue: "Đã đọc đến cuối sách."))
                    case let .failed(error): Text(verbatim: readAloudErrorMessage(error)).foregroundStyle(.red)
                    default:
                        loadingStatus(synthesizing).hidden().overlay {
                            if visibleLoadingPhase == playback.phase {
                                loadingStatus(playback.phase == .loading ? synthesizing : String(
                                    localized: "readAloud.nextChapter",
                                    defaultValue: "Đang mở chương tiếp theo…"
                                ))
                            }
                        }
                }
                // swiftlint:enable switch_case_alignment
            }
            if settings.destination == nil || settings.values.voiceID == nil {
                NavigationLink(String(localized: "readAloud.configure", defaultValue: "Cấu hình đọc thành tiếng")) {
                    ReadAloudSettingsView()
                }
            } else {
                transportControls(playback)
                if startError != nil || playback.phase.needsSettings {
                    NavigationLink(String(localized: "readAloud.configure", defaultValue: "Cấu hình đọc thành tiếng")) {
                        ReadAloudSettingsView()
                    }
                }
            }
        }
        .padding(.horizontal)
        .task(id: playback.phase) { [phase = playback.phase] in
            visibleLoadingPhase = nil
            guard phase == .loading || phase == .loadingChapter else { return }
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled, playback.phase == phase else { return }
            visibleLoadingPhase = phase
        }
    }

    private func loadingStatus(_ text: String) -> some View {
        HStack(spacing: DesignTokens.spacing8) {
            ProgressView().controlSize(.small)
            Text(text).font(.footnote)
        }
        .padding(.horizontal, DesignTokens.spacing12)
        .padding(.vertical, DesignTokens.spacing4)
        .background(theme.chipBackground, in: .capsule)
    }

    private func transportControls(_ playback: ReadAloudPlayback) -> some View {
        VStack(spacing: DesignTokens.spacing4) {
            HStack(spacing: DesignTokens.spacing12) {
                Button {
                    playback.select(playback.index - 1)
                    startError = nil
                } label: {
                    transportIcon(String(localized: "readAloud.previous", defaultValue: "Câu trước"),
                                  symbol: "backward.end.fill")
                }
                .disabled(playback.index == 0)
                Button {
                    if playback.isActive {
                        playback.pause()
                    } else {
                        requestPlay(playback)
                    }
                } label: {
                    transportIcon(
                        playLabel(playback.phase),
                        symbol: playback.isActive ? "pause.fill" : "play.fill",
                        primary: true
                    )
                }
                Button {
                    playback.stop()
                    startError = nil
                } label: {
                    transportIcon(String(localized: "readAloud.stop", defaultValue: "Dừng"), symbol: "stop.fill")
                }
                .disabled(playback.phase == .ready)
                Button {
                    playback.select(playback.index + 1)
                    startError = nil
                } label: {
                    transportIcon(
                        String(localized: "readAloud.next", defaultValue: "Câu sau"),
                        symbol: "forward.end.fill"
                    )
                }
                .disabled(playback.index + 1 == playback.rows.count)
            }
            .buttonStyle(.plain)
            rateMenu(playback)
        }
    }

    private func transportIcon(_ label: String, symbol: String, primary: Bool = false) -> some View {
        let size: CGFloat = primary ? 56 : 44
        return Label(label, systemImage: symbol)
            .labelStyle(.iconOnly)
            .font(.headline)
            .frame(width: size, height: size)
            .foregroundStyle(primary ? theme.background : theme.textPrimary)
            .background(primary ? theme.textPrimary : theme.chipBackground, in: .circle)
            .contentShape(.circle)
    }

    private func playLabel(_ phase: ReadAloudPlayback.Phase) -> String {
        // swiftlint:disable switch_case_alignment
        switch phase {
            case .playing, .loading, .loadingChapter: String(localized: "readAloud.pause", defaultValue: "Tạm dừng")
            case .failed, .chapterFailed: String(localized: "readAloud.retry", defaultValue: "Thử lại")
            default: String(localized: "readAloud.play", defaultValue: "Phát")
        }
        // swiftlint:enable switch_case_alignment
    }
}

private extension ReadAloudPlayerView {
    func chapterProgress(_ playback: ReadAloudPlayback) -> some View {
        let label = String(localized: "readAloud.chapterProgress", defaultValue: "Tiến độ chương")
        let count = "\(playback.index + 1) / \(playback.rows.count)"
        return VStack(spacing: DesignTokens.spacing4) {
            ProgressView(value: Double(playback.index + 1), total: Double(playback.rows.count))
                .tint(theme.textPrimary)
                .accessibilityHidden(true)
            HStack {
                Text(label)
                Spacer()
                Text(verbatim: count).monospacedDigit()
            }
            .font(.footnote)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(label)
            .accessibilityValue(count)
        }
    }

    func rateMenu(_ playback: ReadAloudPlayback) -> some View {
        Menu {
            Picker(String(localized: "readAloud.rate", defaultValue: "Tốc độ"), selection: Binding(
                get: { playback.rate }, set: { playback.rate = $0 }
            )) {
                ForEach([Float(0.75), 1, 1.25, 1.5, 1.75, 2], id: \.self) { rate in
                    Text(rateLabel(rate)).tag(rate)
                }
            }
        } label: {
            Label(rateLabel(playback.rate), systemImage: "speedometer")
                .font(.footnote.monospacedDigit())
                .padding(.horizontal, DesignTokens.spacing12)
                .frame(minHeight: 44)
        }
        .accessibilityLabel(String(localized: "readAloud.rate", defaultValue: "Tốc độ"))
        .accessibilityValue(rateLabel(playback.rate))
    }

    func rateLabel(_ rate: Float) -> String {
        rate.formatted() + "\u{00D7}"
    }

    #if os(iOS)
    func audioNotifications(_ name: Notification.Name) -> some Publisher<Notification, Never> {
        NotificationCenter.default.publisher(for: name).receive(on: DispatchQueue.main)
    }
    #endif

    func prepare() async {
        guard playback == nil, preparationError == nil else { return }
        do {
            guard isSourceCurrent() else { markSourceUnavailable(); return }
            let input = try await source.load()
            let rows = try await ReadAloudText.prepareRows(from: input)
            try Task.checkCancellation()
            guard isSourceCurrent() else { markSourceUnavailable(); return }
            guard !rows.isEmpty else {
                preparationError = String(
                    localized: "readAloud.emptyChapter",
                    defaultValue: "Chương này không có văn bản để đọc."
                )
                return
            }
            playback = ReadAloudPlayback(
                chapter: .init(index: source.spineIndex, title: input.sectionTitle, rows: rows),
                bookTitle: input.bookTitle,
                nextChapter: source.nextChapter
            )
        } catch {
            guard !Task.isCancelled else { return }
            preparationError = String(
                localized: "readAloud.prepareError",
                defaultValue: "Không thể chuẩn bị chương này để đọc thành tiếng."
            )
        }
    }

    func markSourceUnavailable() {
        playback?.stop()
        playback = nil
        showingConsent = false
        preparationError = String(
            localized: "readAloud.sourceGone",
            defaultValue: "Chương này đã thay đổi hoặc không còn trên máy."
        )
    }

    func requestPlay(_ playback: ReadAloudPlayback) {
        guard isSourceCurrent() else { markSourceUnavailable(); return }
        if !settings.values.textConfirmed || (settings.values.usesKey && !settings.values.keyConfirmed) {
            consentRevision = settings.configurationRevision
            showingConsent = true
        } else {
            play(playback)
        }
    }

    func play(_ playback: ReadAloudPlayback) {
        guard isSourceCurrent() else { markSourceUnavailable(); return }
        guard let destination = settings.destination, let voice = settings.values.voiceID,
              settings.values.textConfirmed else { return }
        do {
            let key = try settings.credential()
            startError = nil
            let revision = settings.configurationRevision
            let settings = settings
            let sourceIsCurrent = isSourceCurrent
            playback.play(whileValid: {
                settings.configurationRevision == revision && sourceIsCurrent()
            }, using: { text in
                try await VieNeuClient.shared.speech(text, at: destination, voice: voice, key: key)
            })
        } catch {
            startError = readAloudErrorMessage(error)
        }
    }
}
