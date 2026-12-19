import SwiftUI

struct ReadAloudSettingsView: View {
    private let settings = ReadAloudSettings.shared
    @State private var endpoint = ""
    @State private var replaceKey = false
    @State private var key = ""
    @State private var showAPIKey = false
    @State private var voices: [VieNeuVoice] = []
    @State private var probe: Task<Void, Never>?
    @State private var status: String?
    @State private var succeeded = false
    @State private var keyPromptRevision: Int?
    @State private var showKeyPrompt = false
    @State private var baselineRevision = 0
    @State private var baselineEndpoint = ""

    var body: some View {
        Form {
            Section {
                TextField(
                    String(localized: "readAloud.settings.url", defaultValue: "URL VieNeu-TTS"),
                    text: $endpoint,
                    prompt: Text(verbatim: "http://localhost:18190/v1")
                )
                #if os(iOS)
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                #endif
                .autocorrectionDisabled()
                Toggle(
                    String(localized: "readAloud.settings.changeKey", defaultValue: "Đổi hoặc xóa API key"),
                    isOn: $replaceKey
                )
                if replaceKey {
                    apiKeyField
                }
                if let destination = try? VieNeuDestination(endpoint) {
                    Text(verbatim: destination.origin.absoluteString)
                        .foregroundStyle(.secondary)
                    if destination == settings.destination, settings.values.usesKey, !replaceKey {
                        Text(String(localized: "readAloud.settings.keySaved", defaultValue: "Đã lưu API key."))
                            .foregroundStyle(.secondary)
                    }
                }
            } footer: {
                Text(String(
                    localized: "readAloud.settings.tailnetHint",
                    defaultValue: "Dùng localhost để thử trên thiết bị này hoặc Tailscale cho máy chủ từ xa."
                ))
            }
            Section {
                if baselineRevision != settings.configurationRevision {
                    Text(String(
                        localized: "readAloud.settings.conflict",
                        defaultValue: "Cấu hình đã thay đổi ở cửa sổ khác."
                    ))
                    Button(String(localized: "readAloud.settings.reload", defaultValue: "Tải lại cấu hình")) {
                        resetDraft()
                    }
                }
                Button(String(localized: "readAloud.settings.check", defaultValue: "Kiểm tra kết nối")) {
                    checkConnection()
                }
                .disabled(baselineRevision != settings.configurationRevision)
                Button(String(localized: "readAloud.settings.refresh", defaultValue: "Tải lại giọng đọc")) {
                    discover(checkHealth: false)
                }
                .disabled(!canDiscover)
                if probe != nil {
                    ProgressView()
                }
                if settings.values.obsoleteKeyAccount != nil {
                    Text(verbatim: readAloudErrorMessage(VieNeuError.keyCleanupFailed)).foregroundStyle(Color.red)
                } else if let status {
                    Text(verbatim: status).foregroundStyle(succeeded ? Color.secondary : Color.red)
                }
                if !voices.isEmpty {
                    voicePicker
                } else if let name = settings.values.voiceName {
                    LabeledContent(
                        String(localized: "readAloud.settings.voice", defaultValue: "Giọng đọc"),
                        value: name
                    )
                }
            }
            .disabled(probe != nil)
        }
        .formStyle(.grouped)
        .navigationTitle(String(localized: "readAloud.title", defaultValue: "Đọc thành tiếng"))
        .onAppear { resetDraft() }
        .onDisappear { cancelProbe() }
        .onChange(of: endpoint) {
            if hasDraftEdits {
                cancelProbe()
            }
        }
        .onChange(of: replaceKey) {
            if !replaceKey {
                key = ""
                showAPIKey = false
            }
            if hasDraftEdits {
                cancelProbe()
            }
        }
        .onChange(of: key) {
            if hasDraftEdits {
                cancelProbe()
            }
        }
        .onChange(of: settings.configurationRevision) {
            guard baselineRevision != settings.configurationRevision else { return }
            cancelProbe()
            if !hasDraftEdits {
                resetDraft()
            }
        }
        .alert(
            String(localized: "readAloud.settings.keyConsentTitle", defaultValue: "Gửi API key qua HTTP?"),
            isPresented: $showKeyPrompt
        ) {
            Button(String(localized: "readAloud.cancel", defaultValue: "Hủy"), role: .cancel) {}
            Button(String(localized: "readAloud.confirm", defaultValue: "Đồng ý")) {
                guard keyPromptRevision == settings.configurationRevision, canDiscover else { return }
                settings.confirmHTTP(key: true, text: false)
                runDiscovery(checkHealth: checkHealthAfterConfirmation)
            }
        } message: {
            Text(keyDisclosure)
        }
    }

    @State private var checkHealthAfterConfirmation = false

    private var apiKeyField: some View {
        let title = String(localized: "readAloud.settings.key", defaultValue: "API key (để trống nếu không dùng)")
        return HStack(spacing: 8) {
            Group {
                if showAPIKey {
                    TextField(title, text: $key)
                } else {
                    SecureField(title, text: $key)
                }
            }
            #if os(iOS)
            .textInputAutocapitalization(.never)
            #endif
            .autocorrectionDisabled()

            Button {
                showAPIKey.toggle()
            } label: {
                Image(systemName: showAPIKey ? "eye.slash" : "eye")
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(
                showAPIKey
                    ? String(localized: "settings.ai.hideKey", defaultValue: "Ẩn API key")
                    : String(localized: "settings.ai.showKey", defaultValue: "Hiện API key")
            )
        }
    }

    private var hasDraftEdits: Bool {
        endpoint != baselineEndpoint || replaceKey
    }

    private var canDiscover: Bool {
        !hasDraftEdits && baselineRevision == settings.configurationRevision && settings.destination != nil
    }

    private var keyDisclosure: String {
        let destination = settings.destination?.origin.absoluteString ?? ""
        return String(
            localized: "readAloud.settings.keyConsent",
            defaultValue: "API key sẽ được gửi qua HTTP tới \(destination). Nếu dùng máy chủ từ xa, hãy kiểm tra mạng Tailscale."
        )
    }

    private var voicePicker: some View {
        Picker(String(localized: "readAloud.settings.voice", defaultValue: "Giọng đọc"), selection: Binding(
            get: { settings.values.voiceID },
            set: { id in
                guard settings.configurationRevision == baselineRevision else { return }
                settings.selectVoice(voices.first { $0.id == id })
                baselineRevision = settings.configurationRevision
            }
        )) {
            Text(String(localized: "readAloud.settings.chooseVoice", defaultValue: "Chọn giọng đọc"))
                .tag(nil as String?)
            ForEach(voices) { voice in
                Text(verbatim: voice.name).tag(Optional(voice.id))
            }
        }
    }

    private func resetDraft() {
        baselineEndpoint = settings.destination?.origin.absoluteString ?? ""
        endpoint = baselineEndpoint
        replaceKey = false
        key = ""
        showAPIKey = false
        baselineRevision = settings.configurationRevision
        cancelProbe()
    }

    private func cancelProbe() {
        probe?.cancel()
        probe = nil
        status = nil
        showKeyPrompt = false
        keyPromptRevision = nil
        voices = []
    }

    private func checkConnection() {
        guard settings.configurationRevision == baselineRevision else { return }
        do {
            let destination = try VieNeuDestination(endpoint)
            try settings.save(destination, key: replaceKey ? key : nil)
            resetDraft()
            discover(checkHealth: true)
        } catch {
            if baselineRevision != settings.configurationRevision {
                resetDraft()
            }
            succeeded = false
            status = readAloudErrorMessage(error)
        }
    }

    private func discover(checkHealth: Bool) {
        guard canDiscover else { return }
        if settings.values.usesKey, !settings.values.keyConfirmed {
            keyPromptRevision = baselineRevision
            checkHealthAfterConfirmation = checkHealth
            showKeyPrompt = true
        } else {
            runDiscovery(checkHealth: checkHealth)
        }
    }

    private func runDiscovery(checkHealth: Bool) {
        guard canDiscover, let destination = settings.destination else { return }
        let revision = settings.configurationRevision
        status = nil
        probe = Task {
            defer {
                if !Task.isCancelled {
                    probe = nil
                }
            }
            do {
                let key = try settings.credential()
                if checkHealth {
                    try await VieNeuClient.shared.checkHealth(at: destination)
                }
                try Task.checkCancellation()
                guard canDiscover, settings.configurationRevision == revision else { return }
                let discovered = try await VieNeuClient.shared.voices(at: destination, key: key)
                try Task.checkCancellation()
                guard canDiscover, settings.configurationRevision == revision else { return }
                voices = discovered
                let selectedID = settings.values.voiceID
                let selection = discovered.first { $0.id == selectedID }
                settings.selectVoice(selection)
                baselineRevision = settings.configurationRevision
                succeeded = !discovered.isEmpty
                if discovered.isEmpty {
                    status = readAloudErrorMessage(VieNeuError.noVoices)
                } else if selectedID != nil, selection == nil {
                    status = String(
                        localized: "readAloud.settings.voiceRemoved",
                        defaultValue: "Giọng đã chọn không còn. Hãy chọn giọng đọc mới."
                    )
                } else {
                    status = String(
                        localized: "readAloud.settings.voicesReady",
                        defaultValue: "Đã tải danh sách giọng đọc."
                    )
                }
            } catch {
                guard !Task.isCancelled, canDiscover, settings.configurationRevision == revision else { return }
                succeeded = false
                status = readAloudErrorMessage(error)
            }
        }
    }
}

func readAloudErrorMessage(_ error: any Error) -> String {
    // swiftlint:disable switch_case_alignment
    switch error as? VieNeuError {
        case .invalidEndpoint:
            String(
                localized: "readAloud.error.url",
                defaultValue: "Nhập URL HTTP dùng localhost hoặc địa chỉ IPv4 Tailscale của máy chủ VieNeu-TTS."
            )
        case .unauthorized:
            String(localized: "readAloud.error.auth", defaultValue: "Không thể xác thực. Hãy kiểm tra API key.")
        case .endpointNotFound:
            String(
                localized: "readAloud.error.endpoint",
                defaultValue: "Không tìm thấy API VieNeu-TTS tại địa chỉ này."
            )
        case .invalidRequest:
            String(
                localized: "readAloud.error.request",
                defaultValue: "Yêu cầu không hợp lệ. Hãy kiểm tra cấu hình VieNeu-TTS."
            )
        case .temporarilyUnavailable:
            String(
                localized: "readAloud.error.busy",
                defaultValue: "VieNeu-TTS đang bận hoặc phản hồi quá chậm. Hãy thử lại."
            )
        case .noVoices:
            String(
                localized: "readAloud.error.noVoices",
                defaultValue: "Máy chủ không có giọng đọc. Hãy kiểm tra cấu hình VieNeu-TTS."
            )
        case .invalidAudio:
            String(localized: "readAloud.error.audio", defaultValue: "Không phát được âm thanh từ VieNeu-TTS.")
        case .invalidResponse, .responseTooLarge:
            String(
                localized: "readAloud.error.response",
                defaultValue: "Phản hồi VieNeu-TTS không hợp lệ hoặc quá lớn."
            )
        case .proxyBlocked:
            String(
                localized: "readAloud.error.proxy",
                defaultValue: "VieNeu-TTS cần kết nối trực tiếp. Hãy kiểm tra cấu hình proxy và Tailscale."
            )
        case .keyCleanupFailed:
            String(
                localized: "readAloud.error.keyCleanup",
                defaultValue: "Chưa xóa được API key cũ khỏi Keychain. Hãy bấm Kiểm tra kết nối để thử xóa lại."
            )
        case .unreachable:
            String(
                localized: "readAloud.error.connection",
                defaultValue: "Không kết nối được. Kiểm tra địa chỉ, cổng và mạng Tailscale nếu dùng máy chủ từ xa."
            )
        case nil:
            String(
                localized: "readAloud.error.settings",
                defaultValue: "Không thể dùng cấu hình đọc thành tiếng. Hãy kiểm tra lại trong Cài đặt."
            )
    }
    // swiftlint:enable switch_case_alignment
}
