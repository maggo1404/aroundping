import Foundation
import Synchronization
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// A URLSession that counts the bytes of a transfer while it runs instead of keeping them.
final class TransferSession: Sendable {
    struct Outcome: Sendable {
        var status: Int?
        /// Time until the response header arrived.
        var responseTime: TimeInterval?
        /// Only filled when a `keeping` limit was given.
        var body = Data()
        var error: URLError?
    }

    final class ByteCounter: Sendable {
        private let value = Mutex(0)
        var total: Int { value.withLock { $0 } }
        func add(_ count: Int) { value.withLock { $0 += count } }
    }

    private let delegate = Delegate()
    private let session: URLSession

    init() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 15
        configuration.httpMaximumConnectionsPerHost = 8
        session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
    }

    func invalidate() { session.invalidateAndCancel() }

    /// With `upload` the counter counts bytes sent, otherwise bytes received.
    func run(_ request: URLRequest, upload: Data? = nil, counter: ByteCounter? = nil, keeping limit: Int = 0) async -> Outcome {
        let task = upload.map { session.uploadTask(with: request, from: $0) } ?? session.dataTask(with: request)
        let delegate = delegate
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                delegate.register(task.taskIdentifier, Pending(
                    continuation: continuation, counter: counter, isUpload: upload != nil,
                    uploadSize: upload?.count ?? 0, limit: limit, start: .now))
                task.resume()
                // A cancellation that arrived before registration was ignored by `cancel`.
                if Task.isCancelled { task.cancel() }
            }
        } onCancel: {
            delegate.cancel(task)
        }
    }

    private struct Pending {
        var continuation: CheckedContinuation<Outcome, Never>
        var counter: ByteCounter?
        var isUpload: Bool
        var uploadSize: Int
        var limit: Int
        var start: ContinuousClock.Instant
        var counted = 0
        var outcome = Outcome()
    }

    private final class Delegate: NSObject, URLSessionDataDelegate, Sendable {
        private let pending = Mutex<[Int: Pending]>([:])

        func register(_ id: Int, _ entry: Pending) {
            pending.withLock { $0[id] = entry }
        }

        func cancel(_ task: URLSessionTask) {
            pending.withLock { if $0[task.taskIdentifier] != nil { task.cancel() } }
        }

        private static func noteResponse(_ entry: inout Pending, _ response: URLResponse?) {
            guard entry.outcome.status == nil, let http = response as? HTTPURLResponse else { return }
            entry.outcome.status = http.statusCode
            let elapsed = entry.start.duration(to: .now).components
            entry.outcome.responseTime = Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                        completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void) {
            let id = dataTask.taskIdentifier
            pending.withLock { all in
                if var entry = all[id] {
                    Self.noteResponse(&entry, response)
                    all[id] = entry
                }
            }
            completionHandler(.allow)
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
            let id = dataTask.taskIdentifier
            pending.withLock { all in
                guard var entry = all[id] else { return }
                Self.noteResponse(&entry, dataTask.response)
                // An error page is not throughput.
                if !entry.isUpload, entry.outcome.status == 200 { entry.counter?.add(data.count) }
                if entry.outcome.body.count < entry.limit {
                    entry.outcome.body.append(data.prefix(entry.limit - entry.outcome.body.count))
                }
                all[id] = entry
            }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64,
                        totalBytesSent: Int64, totalBytesExpectedToSend: Int64) {
            let id = task.taskIdentifier
            pending.withLock { all in
                guard var entry = all[id], entry.isUpload else { return }
                let fresh = max(0, Int(totalBytesSent) - entry.counted)
                entry.counted += fresh
                entry.counter?.add(fresh)
                all[id] = entry
            }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
            guard var entry = pending.withLock({ $0.removeValue(forKey: task.taskIdentifier) }) else { return }
            Self.noteResponse(&entry, task.response)
            entry.outcome.error = error as? URLError
            // Not every platform reports upload progress; an accepted request has sent everything.
            if entry.isUpload, error == nil, entry.outcome.status == 200 {
                entry.counter?.add(max(0, entry.uploadSize - entry.counted))
            }
            entry.continuation.resume(returning: entry.outcome)
        }
    }
}
