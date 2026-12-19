import AVFoundation
import Combine
import SwiftUI

struct ReadAloudPlayerView: View {
    let theme: ReadingTheme
    let load: () async throws -> ReadAloudInput
    let isSourceCurrent: () -> Bool

    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var playback: ReadAloudPlayback?
    @State private var bookTitle = ""
    @State private var sectionTitle = ""
    @State private var preparationError: String?
    @State private var startError: String?
    @State private var showingConsent = false
    @State private var consentRevision = 0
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
            .navigationTitle(String(localized: "readAloud.title", defaultValue: "Đọc thành tiếng"))
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(String(localized: "readAloud.done", defaultValue: "Xong")) {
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
        .task { await prepare() }
        .onDisappear { playback?.stop() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background {
                playback?.pause()
            }
        }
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
                defaultValue: "Các câu sẽ tiếp tục được gửi tới \(destination) khi phát. HTTP không bảo vệ văn bản hoặc API key ngoài mạng Tailscale. Chỉ tiếp tục khi đã kết nối đúng mạng."
            )
        }
        return String(
            localized: "readAloud.consent.text",
            defaultValue: "Các câu sẽ tiếp tục được gửi qua HTTP tới \(destination) khi phát. Chỉ tiếp tục khi đã kết nối đúng mạng Tailscale."
        )
    }

    private func player(_ playback: ReadAloudPlayback) -> some View {
        VStack(spacing: 12) {
            VStack(spacing: 4) {
                Text(verbatim: bookTitle).font(.subheadline).foregroundStyle(theme.textMuted)
                Text(verbatim: sectionTitle).font(.headline)
            }
            .multilineTextAlignment(.center)
            .padding(.horizontal)
            transcript(playback)
            footer(playback)
        }
        .padding(.vertical)
    }

    private func transcript(_ playback: ReadAloudPlayback) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    ForEach(playback.rows.indices, id: \.self) { index in
                        sentence(playback, index: index)
                    }
                }
                .frame(maxWidth: 640)
                .padding()
                .frame(maxWidth: .infinity)
            }
            .defaultScrollAnchor(.top)
            .onChange(of: playback.index) {
                if !playback.isActive {
                    center(playback.index, using: proxy)
                }
            }
            .onChange(of: playback.phase) { previous, phase in
                guard previous == .loading else { return }
                if case .failed = phase {
                    center(playback.index, using: proxy)
                } else if phase == .paused {
                    center(playback.index, using: proxy)
                }
            }
            .onChange(of: playback.playStartCount) {
                center(playback.index, using: proxy)
            }
        }
    }

    private func sentence(_ playback: ReadAloudPlayback, index: Int) -> some View {
        let selected = index == playback.index
        let playing = selected && playback.phase == .playing
        return Button {
            playback.select(index)
            startError = nil
        } label: {
            Text(verbatim: playback.rows[index])
                .font(.title3.weight(playing ? .bold : .regular))
                .foregroundStyle(selected ? theme.textPrimary : theme.textMuted)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(8)
                .background(selected ? theme.chipBackground : .clear, in: RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func center(_ index: Int, using proxy: ScrollViewProxy) {
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.22)) { proxy.scrollTo(index, anchor: .center) }
    }

    private func footer(_ playback: ReadAloudPlayback) -> some View {
        VStack(spacing: 8) {
            Text(String(
                localized: "readAloud.progress",
                defaultValue: "\(playback.index + 1) / \(playback.rows.count) câu"
            )).monospacedDigit()
            if let startError {
                Text(verbatim: startError).foregroundStyle(.red)
            } else {
                // swiftlint:disable switch_case_alignment
                switch playback.phase {
                    case .loading: ProgressView(String(localized: "readAloud.loading", defaultValue: "Đang tải câu…"))
                    case .finished: Text(String(localized: "readAloud.complete", defaultValue: "Đã đọc hết chương."))
                    case let .failed(error): Text(verbatim: readAloudErrorMessage(error)).foregroundStyle(.red)
                    default: EmptyView()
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
    }

    private func transportControls(_ playback: ReadAloudPlayback) -> some View {
        HStack(spacing: 22) {
            Button {
                playback.select(playback.index - 1)
                startError = nil
            } label: {
                transportLabel(
                    String(localized: "readAloud.previous", defaultValue: "Câu trước"),
                    systemImage: "backward.end.fill"
                )
            }
            .disabled(playback.index == 0)
            Button {
                if playback.isActive {
                    playback.pause()
                } else {
                    requestPlay(playback)
                }
            } label: {
                transportLabel(
                    playLabel(playback.phase),
                    systemImage: playback.isActive ? "pause.fill" : "play.fill"
                )
            }
            Button {
                playback.select(playback.index + 1)
                startError = nil
            } label: {
                transportLabel(
                    String(localized: "readAloud.next", defaultValue: "Câu sau"),
                    systemImage: "forward.end.fill"
                )
            }
            .disabled(playback.index + 1 == playback.rows.count)
        }
        .labelStyle(.iconOnly)
        .controlSize(.large)
    }

    private func transportLabel(_ label: String, systemImage: String) -> some View {
        Label(label, systemImage: systemImage)
        #if os(iOS)
            .a11yHitTarget()
        #endif
    }

    private func playLabel(_ phase: ReadAloudPlayback.Phase) -> String {
        // swiftlint:disable switch_case_alignment
        switch phase {
            case .playing, .loading: String(localized: "readAloud.pause", defaultValue: "Tạm dừng")
            case .failed: String(localized: "readAloud.retry", defaultValue: "Thử lại")
            default: String(localized: "readAloud.play", defaultValue: "Phát")
        }
        // swiftlint:enable switch_case_alignment
    }
}

private extension ReadAloudPlayerView {
    #if os(iOS)
    func audioNotifications(_ name: Notification.Name) -> some Publisher<Notification, Never> {
        NotificationCenter.default.publisher(for: name).receive(on: DispatchQueue.main)
    }
    #endif

    func prepare() async {
        guard playback == nil, preparationError == nil else { return }
        do {
            guard isSourceCurrent() else { markSourceUnavailable(); return }
            let input = try await load()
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
            bookTitle = input.bookTitle
            sectionTitle = input.sectionTitle
            playback = ReadAloudPlayback(rows: rows)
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
