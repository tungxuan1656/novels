import Foundation
import Synchronization

/// Per-request delegate: limit bytes before buffering and never follow redirects with book text or credentials.
final nonisolated class VieNeuResponse: NSObject, URLSessionDataDelegate {
    private struct State {
        var task: URLSessionDataTask?
        var continuation: CheckedContinuation<Data, any Error>?
        var data = Data()
        var failure: VieNeuError?
        var cancelled = false
    }

    private let state = Mutex(State())
    private let maxBytes: Int

    init(maxBytes: Int) {
        self.maxBytes = maxBytes
    }

    func receive(_ request: URLRequest, session: URLSession) async throws -> Data {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let task = state.withLock { state -> URLSessionDataTask? in
                    guard !state.cancelled else { return nil }
                    let task = session.dataTask(with: request)
                    task.delegate = self
                    state.continuation = continuation
                    state.task = task
                    return task
                }
                if let task {
                    task.resume()
                } else {
                    continuation.resume(throwing: CancellationError())
                }
            }
        } onCancel: {
            let task = state.withLock { state in
                state.cancelled = true
                return state.task
            }
            task?.cancel()
        }
    }

    func urlSession(
        _: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection _: HTTPURLResponse,
        newRequest _: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        state.withLock { $0.failure = .invalidResponse }
        completionHandler(nil)
        task.cancel()
    }

    func urlSession(
        _: URLSession,
        dataTask _: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void
    ) {
        let failure = Self.validate(response, maxBytes: maxBytes)
        if let failure {
            state.withLock { $0.failure = failure }
        }
        completionHandler(failure == nil ? .allow : .cancel)
    }

    func urlSession(_: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        let overflow = state.withLock { state in
            guard !state.cancelled, state.failure == nil else { return false }
            guard data.count <= maxBytes - state.data.count else {
                state.failure = .responseTooLarge
                return true
            }
            state.data.append(data)
            return false
        }
        if overflow {
            dataTask.cancel()
        }
    }

    func urlSession(_: URLSession, task _: URLSessionTask, didCompleteWithError error: (any Error)?) {
        let (continuation, result) = state.withLock { state -> (
            CheckedContinuation<Data, any Error>?,
            Result<Data, any Error>
        ) in
            let continuation = state.continuation
            let failure = state.cancelled ? CancellationError() : (state.failure as (any Error)? ?? error)
            let result = failure.map { Result<Data, any Error>.failure($0) } ?? .success(state.data)
            state = State()
            return (continuation, result)
        }
        continuation?.resume(with: result)
    }

    private static func validate(_ response: URLResponse, maxBytes: Int) -> VieNeuError? {
        guard let http = response as? HTTPURLResponse else { return .invalidResponse }
        // swiftlint:disable switch_case_alignment
        switch http.statusCode {
            case 200 ... 299: return http.expectedContentLength > maxBytes ? .responseTooLarge : nil
            case 400, 422: return .invalidRequest
            case 401, 403: return .unauthorized
            case 404: return .endpointNotFound
            case 408, 429, 500 ... 599: return .temporarilyUnavailable
            default: return .invalidResponse
        }
        // swiftlint:enable switch_case_alignment
    }
}
