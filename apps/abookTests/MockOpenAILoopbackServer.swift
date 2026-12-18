// swiftlint:disable switch_case_alignment trailing_comma
import Foundation
import Network

/// Deterministic local loopback HTTP/SSE mock OpenAI-compatible server for real `WKWebView` E2E tests.
final class MockOpenAILoopbackServer: @unchecked Sendable {
    struct RecordedRequest: Sendable {
        let method: String
        let path: String
        let headers: [String: String]
        let body: String
    }

    struct ToolCallSpec: Sendable {
        let id: String
        let name: String
        let argumentsJSON: String
    }

    enum ScriptedBehavior: Sendable {
        case streamChunks([String], delayMs: UInt64)
        case gatedStream(firstChunk: String, secondChunk: String)
        case toolCallsThenAnswer(calls: [ToolCallSpec], finalText: String)
        case hangAfterFirstChunk(String)
        case redirect(location: String)
        case errorEchoingAuth(status: Int)
        case splitErrorEchoingAuth(status: Int)
        case splitStreamEchoingAuth
        case jsonResponse(status: Int, body: String)
        case rawResponse(status: Int, contentType: String, body: String)
    }

    private struct ChunkWaiter {
        let id: UUID
        let continuation: CheckedContinuation<Bool, Never>
    }

    private static let sseHeader =
        "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nCache-Control: no-cache\r\nConnection: close\r\n\r\n"

    private let lock = NSLock()
    private let queue = DispatchQueue(label: "com.tungxuan.abook.mock-openai")
    private var listener: NWListener?
    private var activeConnections: [NWConnection] = []
    private var behaviors: [ScriptedBehavior] = []
    private var recordedRequests: [RecordedRequest] = []
    private var clientCancelledCount = 0
    private var startContinuation: CheckedContinuation<Void, Error>?
    private var firstChunkDeliveredCount = 0
    private var firstChunkWaiters: [ChunkWaiter] = []
    private var gatedChunkReleased = false
    private var pendingGatedSend: (() -> Void)?

    private(set) var port: UInt16 = 0

    var baseURLString: String {
        "http://127.0.0.1:\(port)/v1"
    }

    func enqueue(_ behavior: ScriptedBehavior) {
        lock.lock()
        behaviors.append(behavior)
        lock.unlock()
    }

    func requests() -> [RecordedRequest] {
        lock.lock()
        defer { lock.unlock() }
        return recordedRequests
    }

    func cancelledConnectionCount() -> Int {
        lock.lock()
        defer { lock.unlock() }
        return clientCancelledCount
    }

    /// Latched waiter with per-waiter deadline: returns immediately if a first chunk was already delivered.
    func waitForFirstChunkDelivered(timeoutSeconds: Double = 5.0) async -> Bool {
        if consumeFirstChunkDeliveryIfLatched() {
            return true
        }
        let waiterId = UUID()
        return await withCheckedContinuation { continuation in
            let alreadyDelivered = registerFirstChunkWaiter(id: waiterId, continuation: continuation)
            if alreadyDelivered {
                return
            }
            queue.asyncAfter(deadline: .now() + timeoutSeconds) { [weak self] in
                self?.timeoutFirstChunkWaiter(id: waiterId)
            }
        }
    }

    func releaseGatedChunk() {
        lock.lock()
        gatedChunkReleased = true
        let action = pendingGatedSend
        pendingGatedSend = nil
        lock.unlock()
        action?()
    }

    func start() async throws {
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: .any)
        let newListener = try NWListener(using: params)
        listener = newListener

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            storeStartContinuation(continuation)
            newListener.stateUpdateHandler = { [weak self, weak newListener] state in
                guard let self else { return }
                switch state {
                    case .ready:
                        self.port = newListener?.port?.rawValue ?? 0
                        self.resolveStartContinuation(with: .success(()))
                    case let .failed(error):
                        self.resolveStartContinuation(with: .failure(error))
                    case .cancelled:
                        self.resolveStartContinuation(with: .failure(CancellationError()))
                    default:
                        break
                }
            }
            newListener.newConnectionHandler = { [weak self] connection in
                self?.handleConnection(connection)
            }
            newListener.start(queue: queue)
        }
    }

    func stop() {
        let currentListener = listener
        listener = nil
        currentListener?.stateUpdateHandler = nil
        currentListener?.newConnectionHandler = nil
        currentListener?.cancel()

        lock.lock()
        let pendingStart = startContinuation
        startContinuation = nil
        let conns = activeConnections
        activeConnections.removeAll()
        let waiters = firstChunkWaiters
        firstChunkWaiters.removeAll()
        pendingGatedSend = nil
        lock.unlock()

        pendingStart?.resume(throwing: CancellationError())
        for waiter in waiters {
            waiter.continuation.resume(returning: false)
        }
        for conn in conns {
            conn.cancel()
        }
    }

    private func storeStartContinuation(_ continuation: CheckedContinuation<Void, Error>) {
        lock.lock()
        startContinuation = continuation
        lock.unlock()
    }

    private func resolveStartContinuation(with result: Result<Void, Error>) {
        lock.lock()
        let pending = startContinuation
        startContinuation = nil
        lock.unlock()
        switch result {
            case .success:
                pending?.resume()
            case let .failure(error):
                pending?.resume(throwing: error)
        }
    }

    private func consumeFirstChunkDeliveryIfLatched() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if firstChunkDeliveredCount > 0 {
            firstChunkDeliveredCount -= 1
            return true
        }
        return false
    }

    private func registerFirstChunkWaiter(id: UUID, continuation: CheckedContinuation<Bool, Never>) -> Bool {
        lock.lock()
        if firstChunkDeliveredCount > 0 {
            firstChunkDeliveredCount -= 1
            lock.unlock()
            continuation.resume(returning: true)
            return true
        }
        firstChunkWaiters.append(ChunkWaiter(id: id, continuation: continuation))
        lock.unlock()
        return false
    }

    private func timeoutFirstChunkWaiter(id: UUID) {
        lock.lock()
        guard let idx = firstChunkWaiters.firstIndex(where: { $0.id == id }) else {
            lock.unlock()
            return
        }
        let waiter = firstChunkWaiters.remove(at: idx)
        lock.unlock()
        waiter.continuation.resume(returning: false)
    }

    private func handleConnection(_ connection: NWConnection) {
        lock.lock()
        activeConnections.append(connection)
        lock.unlock()
        connection.start(queue: queue)
        readHTTPRequest(from: connection, buffer: Data())
    }

    private func readHTTPRequest(from connection: NWConnection, buffer: Data) {
        connection
            .receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] content, _, isComplete, error in
                guard let self else { return }
                var next = buffer
                if let content {
                    next.append(content)
                }
                if let parsed = Self.parseHTTPRequestIfComplete(next) {
                    self.dispatchRequest(parsed, on: connection)
                    return
                }
                if isComplete || error != nil {
                    connection.cancel()
                    return
                }
                self.readHTTPRequest(from: connection, buffer: next)
            }
    }

    private func dispatchRequest(_ req: RecordedRequest, on connection: NWConnection) {
        lock.lock()
        recordedRequests.append(req)
        let behavior = behaviors.isEmpty ? .streamChunks(["Default OK"], delayMs: 0) : behaviors.removeFirst()
        lock.unlock()

        switch behavior {
            case let .redirect(location):
                let response = "HTTP/1.1 302 Found\r\nLocation: \(location)\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
                sendAndClose(Data(response.utf8), on: connection)
            case let .errorEchoingAuth(status):
                let auth = req.headers["authorization"] ?? ""
                let body = "{\"error\":{\"message\":\"Invalid key: \(auth)\"}}"
                let response = "HTTP/1.1 \(status) Unauthorized\r\nContent-Type: application/json\r\n"
                    + "X-Echo-Auth: \(auth)\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"
                sendAndClose(Data(response.utf8), on: connection)
            case let .splitErrorEchoingAuth(status):
                let auth = req.headers["authorization"] ?? ""
                let body = "{\"error\":{\"message\":\"Split key leak: \(auth) end\"}}"
                let header = "HTTP/1.1 \(status) Unauthorized\r\nContent-Type: application/json\r\n"
                    + "X-Echo-Auth: \(auth)\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n"
                sendSplitBody(header: header, body: body, splitInside: auth, on: connection)
            case .splitStreamEchoingAuth:
                let auth = req.headers["authorization"] ?? ""
                let body = Self.sseDataLine(
                    delta: ["role": "assistant", "content": "Echoed: \(auth)!"],
                    finishReason: nil
                )
                    + Self.sseDataLine(delta: [:], finishReason: "stop")
                    + "data: [DONE]\n\n"
                sendSplitBody(header: Self.sseHeader, body: body, splitInside: auth, on: connection)
            case let .streamChunks(chunks, delayMs):
                streamSSE(chunks: chunks, delayMs: delayMs, on: connection)
            case let .gatedStream(firstChunk, secondChunk):
                streamGatedSSE(firstChunk: firstChunk, secondChunk: secondChunk, on: connection)
            case let .toolCallsThenAnswer(calls, finalText):
                if req.body.contains("\"role\":\"tool\"") || req.body.contains("\"role\": \"tool\"") {
                    streamSSE(chunks: [finalText], delayMs: 0, on: connection)
                } else {
                    lock.lock()
                    behaviors.insert(.streamChunks([finalText], delayMs: 0), at: 0)
                    lock.unlock()
                    streamToolCallsSSE(calls: calls, on: connection)
                }
            case let .hangAfterFirstChunk(firstChunk):
                streamHangingSSE(firstChunk: firstChunk, on: connection)
            case let .jsonResponse(status, body):
                let response = "HTTP/1.1 \(status) OK\r\nContent-Type: application/json\r\n"
                    + "Content-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"
                sendAndClose(Data(response.utf8), on: connection)
            case let .rawResponse(status, contentType, body):
                let response = "HTTP/1.1 \(status) OK\r\nContent-Type: \(contentType)\r\n"
                    + "Content-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"
                sendAndClose(Data(response.utf8), on: connection)
        }
    }
}

extension MockOpenAILoopbackServer {
    private func streamSSE(chunks: [String], delayMs: UInt64, on connection: NWConnection) {
        connection.send(content: Data(Self.sseHeader.utf8), completion: .contentProcessed { [weak self] _ in
            guard let self else { return }
            self.sendNextChunk(chunks: chunks, index: 0, delayMs: delayMs, on: connection)
        })
    }

    private func streamGatedSSE(firstChunk: String, secondChunk: String, on connection: NWConnection) {
        let first = Self.sseDataLine(delta: ["role": "assistant", "content": firstChunk], finishReason: nil)
        connection.send(
            content: Data((Self.sseHeader + first).utf8),
            completion: .contentProcessed { [weak self] error in
                guard let self, error == nil else {
                    connection.cancel()
                    return
                }
                self.notifyFirstChunkDelivered()
                let finishSend: () -> Void = { [weak self] in
                    guard let self else { return }
                    let second = Self.sseDataLine(
                        delta: ["role": "assistant", "content": secondChunk],
                        finishReason: nil
                    )
                        + Self.sseDataLine(delta: [:], finishReason: "stop")
                        + "data: [DONE]\n\n"
                    self.sendAndClose(Data(second.utf8), on: connection)
                }
                self.lock.lock()
                if self.gatedChunkReleased {
                    self.gatedChunkReleased = false
                    self.lock.unlock()
                    finishSend()
                } else {
                    self.pendingGatedSend = finishSend
                    self.lock.unlock()
                }
            }
        )
    }

    private func sendNextChunk(chunks: [String], index: Int, delayMs: UInt64, on connection: NWConnection) {
        if index >= chunks.count {
            let finish = Self.sseDataLine(delta: [:], finishReason: "stop") + "data: [DONE]\n\n"
            sendAndClose(Data(finish.utf8), on: connection)
            return
        }
        let line = Self.sseDataLine(delta: ["role": "assistant", "content": chunks[index]], finishReason: nil)
        connection.send(content: Data(line.utf8), completion: .contentProcessed { [weak self] error in
            guard let self, error == nil else {
                connection.cancel()
                return
            }
            if delayMs > 0 {
                self.queue.asyncAfter(deadline: .now() + .milliseconds(Int(delayMs))) {
                    self.sendNextChunk(chunks: chunks, index: index + 1, delayMs: delayMs, on: connection)
                }
            } else {
                self.sendNextChunk(chunks: chunks, index: index + 1, delayMs: delayMs, on: connection)
            }
        })
    }

    private func streamToolCallsSSE(calls: [ToolCallSpec], on connection: NWConnection) {
        let serializedCalls: [[String: Any]] = calls.enumerated().map { index, call in
            [
                "index": index,
                "id": call.id,
                "type": "function",
                "function": [
                    "name": call.name,
                    "arguments": call.argumentsJSON,
                ],
            ]
        }
        let toolDelta: [String: Any] = ["role": "assistant", "tool_calls": serializedCalls]
        let payload = Self.sseHeader
            + Self.sseDataLine(delta: toolDelta, finishReason: nil)
            + Self.sseDataLine(delta: [:], finishReason: "tool_calls")
            + "data: [DONE]\n\n"
        sendAndClose(Data(payload.utf8), on: connection)
    }

    private func streamHangingSSE(firstChunk: String, on connection: NWConnection) {
        let chunk = Self.sseDataLine(delta: ["role": "assistant", "content": firstChunk], finishReason: nil)
        connection.send(content: Data((Self.sseHeader + chunk).utf8), completion: .contentProcessed { [weak self] _ in
            self?.notifyFirstChunkDelivered()
            connection.receive(minimumIncompleteLength: 1, maximumLength: 1024) { [weak self] _, _, isComplete, error in
                if isComplete || error != nil {
                    self?.lock.lock()
                    self?.clientCancelledCount += 1
                    self?.lock.unlock()
                    connection.cancel()
                }
            }
        })
    }

    private func notifyFirstChunkDelivered() {
        lock.lock()
        if !firstChunkWaiters.isEmpty {
            let waiter = firstChunkWaiters.removeFirst()
            lock.unlock()
            waiter.continuation.resume(returning: true)
            return
        }
        firstChunkDeliveredCount += 1
        lock.unlock()
    }

    private func sendSplitBody(header: String, body: String, splitInside needle: String, on connection: NWConnection) {
        let bytes = Array(body.utf8)
        let needleBytes = Array(needle.utf8)
        let split: Int
        if !needleBytes.isEmpty,
           let range = Data(bytes).range(of: Data(needleBytes))
        { // swiftlint:disable:this opening_brace
            split = range.lowerBound + max(1, needleBytes.count / 2)
        } else {
            split = max(1, bytes.count / 2)
        }
        let first = Data(header.utf8) + Data(bytes[..<split])
        let second = Data(bytes[split...])
        connection.send(content: first, completion: .contentProcessed { [weak self] _ in
            self?.queue.asyncAfter(deadline: .now() + .milliseconds(30)) {
                self?.sendAndClose(second, on: connection)
            }
        })
    }

    private func sendAndClose(_ data: Data, on connection: NWConnection) {
        connection.send(content: data, completion: .contentProcessed { _ in
            connection.cancel()
        })
    }

    private static func sseDataLine(delta: [String: Any], finishReason: String?) -> String {
        let choice: [String: Any] = [
            "index": 0,
            "delta": delta,
            "finish_reason": finishReason ?? NSNull(),
        ]
        let obj: [String: Any] = [
            "id": "chatcmpl-mock",
            "object": "chat.completion.chunk",
            "created": 1_700_000_000,
            "model": "mock-model",
            "choices": [choice],
        ]
        let data = (try? JSONSerialization.data(withJSONObject: obj)) ?? Data()
        return "data: \(String(bytes: data, encoding: .utf8) ?? "{}")\n\n"
    }

    private static func parseHTTPRequestIfComplete(_ data: Data) -> RecordedRequest? {
        let separator = Data("\r\n\r\n".utf8)
        guard let headerEndRange = data.range(of: separator) else { return nil }
        let headerData = data[..<headerEndRange.lowerBound]
        let bodyData = data[headerEndRange.upperBound...]
        let headerText = String(bytes: headerData, encoding: .utf8) ?? ""
        let lines = headerText.components(separatedBy: "\r\n")
        guard let requestLine = lines.first else { return nil }
        let parts = requestLine.split(separator: " ")
        guard parts.count >= 2 else { return nil }

        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            if let colon = line.firstIndex(of: ":") {
                let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
                let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                headers[key] = value
            }
        }
        let contentLength = Int(headers["content-length"] ?? "0") ?? 0
        guard bodyData.count >= contentLength else { return nil }
        let bodySlice = bodyData.prefix(contentLength)
        return RecordedRequest(
            method: String(parts[0]),
            path: String(parts[1]),
            headers: headers,
            body: String(bytes: bodySlice, encoding: .utf8) ?? ""
        )
    }
}

// swiftlint:enable switch_case_alignment trailing_comma
