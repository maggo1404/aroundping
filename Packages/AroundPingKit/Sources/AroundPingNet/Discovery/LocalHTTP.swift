import AroundPingCore
import Foundation
import Synchronization
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if canImport(Security)
import Security
#endif

/// Small size-capped requests to devices on the local network.
struct LocalHTTPResponse: Sendable {
    var status: Int
    var server: String?
    var contentType: String?
    var location: String?
    var body: Data
}

/// One instance per scan or audit; call `invalidate()` when done, because a URLSession keeps its delegate alive.
final class LocalHTTPClient: Sendable {
    private let delegate: Delegate
    private let session: URLSession

    init() {
        delegate = Delegate()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.httpMaximumConnectionsPerHost = 2
        #if canImport(Security)
        // A system proxy cannot reach devices on this network.
        configuration.connectionProxyDictionary = [:]
        #endif
        session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
    }

    func invalidate() { session.invalidateAndCancel() }

    /// nil on any transport failure. A body larger than `maximumBytes` is cut off.
    /// Redirects are never followed by the session; callers decide with `location`.
    func send(_ request: URLRequest, maximumBytes: Int, timeout: TimeInterval) async -> LocalHTTPResponse? {
        var request = request
        request.timeoutInterval = timeout
        // Small embedded servers handle few connections; do not hold one open.
        request.setValue("close", forHTTPHeaderField: "Connection")
        let prepared = request
        let delegate = delegate
        let session = session
        return await discoveryDeadline(timeout) {
            let task = session.dataTask(with: prepared)
            return await withTaskCancellationHandler {
                await withCheckedContinuation { continuation in
                    delegate.register(task.taskIdentifier, limit: maximumBytes, continuation: continuation)
                    task.resume()
                    // A cancellation that arrived before registration was ignored by `cancel`.
                    if Task.isCancelled { task.cancel() }
                }
            } onCancel: {
                delegate.cancel(task)
            }
        }
    }

    /// GET that follows up to two redirects, but only to the same address.
    func get(_ url: URL, device: IPv4, maximumBytes: Int, timeout: TimeInterval) async -> LocalHTTPResponse? {
        var url = url
        for _ in 0..<3 {
            guard SSDP.isTrusted(url, device: device),
                  let response = await send(URLRequest(url: url), maximumBytes: maximumBytes, timeout: timeout)
            else { return nil }
            guard (300..<400).contains(response.status), let location = response.location,
                  let next = URL(string: location, relativeTo: url)?.absoluteURL,
                  SSDP.isTrusted(next, device: device)
            else { return response }
            url = next
        }
        return nil
    }

    private final class Delegate: NSObject, URLSessionDataDelegate, Sendable {
        private struct Pending {
            var limit: Int
            var body = Data()
            var response: HTTPURLResponse?
            var truncated = false
            var continuation: CheckedContinuation<LocalHTTPResponse?, Never>
        }

        private let pending = Mutex<[Int: Pending]>([:])

        func register(_ id: Int, limit: Int, continuation: CheckedContinuation<LocalHTTPResponse?, Never>) {
            pending.withLock { $0[id] = Pending(limit: limit, continuation: continuation) }
        }

        /// Cancelling a task before its continuation is stored would complete it with nobody to resume.
        func cancel(_ task: URLSessionTask) {
            pending.withLock { if $0[task.taskIdentifier] != nil { task.cancel() } }
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                        completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void) {
            let id = dataTask.taskIdentifier
            pending.withLock { $0[id]?.response = response as? HTTPURLResponse }
            completionHandler(.allow)
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
            let id = dataTask.taskIdentifier
            let full = pending.withLock { all -> Bool in
                guard var entry = all[id] else { return false }
                entry.body.append(data.prefix(max(0, entry.limit - entry.body.count)))
                entry.truncated = entry.body.count >= entry.limit
                if entry.response == nil { entry.response = dataTask.response as? HTTPURLResponse }
                all[id] = entry
                return entry.truncated
            }
            if full { dataTask.cancel() }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            let id = task.taskIdentifier
            pending.withLock { $0[id]?.response = response }
            completionHandler(nil)
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
            guard let entry = pending.withLock({ $0.removeValue(forKey: task.taskIdentifier) }) else { return }
            let response = entry.response ?? task.response as? HTTPURLResponse
            guard let response, error == nil || entry.truncated else {
                entry.continuation.resume(returning: nil)
                return
            }
            entry.continuation.resume(returning: LocalHTTPResponse(
                status: response.statusCode,
                server: response.value(forHTTPHeaderField: "Server"),
                contentType: response.value(forHTTPHeaderField: "Content-Type"),
                location: response.value(forHTTPHeaderField: "Location"),
                body: entry.body))
        }

        #if canImport(Security)
        // Routers and NAS boxes use self-signed certificates. Accepted for local addresses only; nothing secret is sent
        // and the answer is only used to name the device.
        func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
                        completionHandler: @escaping @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
            let space = challenge.protectionSpace
            guard space.authenticationMethod == NSURLAuthenticationMethodServerTrust, let trust = space.serverTrust,
                  let address = IPv4(space.host), address.isLocalNetworkAddress || address.isSharedAddress,
                  space.host == task.originalRequest?.url?.host
            else {
                completionHandler(.performDefaultHandling, nil)
                return
            }
            completionHandler(.useCredential, URLCredential(trust: trust))
        }
        #endif
    }
}
