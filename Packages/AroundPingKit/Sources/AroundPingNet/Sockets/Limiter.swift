import Foundation

/// An async counting semaphore that keeps the number of simultaneously open probe sockets below the
/// iOS default limit of 256 descriptors, however many probes a caller starts.
// @unchecked: all mutable state is guarded by `lock`.
final class Limiter: @unchecked Sendable {
    static let probes = Limiter(limit: 128)

    private let lock = NSLock()
    private var available: Int
    private var queue: [UInt64] = []
    private var waiting: [UInt64: CheckedContinuation<Bool, Never>] = [:]
    private var nextID: UInt64 = 0

    init(limit: Int) { available = limit }

    /// false when the task was cancelled; no slot is held then and `release` must not be called.
    func acquire() async -> Bool {
        let id = lock.withLock { () -> UInt64 in
            nextID += 1
            return nextID
        }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
                lock.lock()
                if Task.isCancelled {
                    lock.unlock()
                    continuation.resume(returning: false)
                } else if available > 0 {
                    available -= 1
                    lock.unlock()
                    continuation.resume(returning: true)
                } else {
                    waiting[id] = continuation
                    queue.append(id)
                    lock.unlock()
                }
            }
        } onCancel: {
            let continuation = lock.withLock { () -> CheckedContinuation<Bool, Never>? in
                queue.removeAll { $0 == id }
                return waiting.removeValue(forKey: id)
            }
            continuation?.resume(returning: false)
        }
    }

    func release() {
        let next = lock.withLock { () -> CheckedContinuation<Bool, Never>? in
            guard !queue.isEmpty else {
                available += 1
                return nil
            }
            return waiting.removeValue(forKey: queue.removeFirst())
        }
        next?.resume(returning: true)
    }
}
