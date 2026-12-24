import Dispatch
import Foundation

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// A point on the monotonic clock.
struct Deadline: Sendable, Comparable {
    let nanoseconds: UInt64

    static var now: Deadline { Deadline(nanoseconds: DispatchTime.now().uptimeNanoseconds) }

    static func after(_ seconds: TimeInterval) -> Deadline {
        let clamped = seconds.isFinite ? min(max(seconds, 0), 86_400) : 0
        return Deadline(nanoseconds: now.nanoseconds + UInt64(clamped * 1e9))
    }

    var hasPassed: Bool { Deadline.now >= self }
    static func < (lhs: Deadline, rhs: Deadline) -> Bool { lhs.nanoseconds < rhs.nanoseconds }
    /// Seconds from `earlier` to this point.
    func seconds(since earlier: Deadline) -> TimeInterval {
        Double(Int64(bitPattern: nanoseconds &- earlier.nanoseconds)) / 1e9
    }
}

enum Readiness: Sendable { case readable, writable }
enum WaitResult: Sendable { case ready, timedOut, cancelled }

/// Waits for socket readiness on one dedicated thread running `poll()`, so that no thread of Swift's
/// cooperative pool ever blocks.
// @unchecked: all mutable state is guarded by `lock`; the pipe descriptors are immutable.
final class Reactor: @unchecked Sendable {
    static let shared = Reactor()

    private struct Waiter {
        let fd: Int32
        let events: Int16
        let deadline: Deadline
        let continuation: CheckedContinuation<WaitResult, Never>
    }

    private let lock = NSLock()
    private var waiters: [UInt64: Waiter] = [:]
    private var nextID: UInt64 = 0
    private var started = false
    private let wakeRead: Int32
    private let wakeWrite: Int32

    private init() {
        var ends: [Int32] = [-1, -1]
        _ = pipe(&ends)
        for end in ends {
            _ = fcntl(end, F_SETFL, fcntl(end, F_GETFL, 0) | O_NONBLOCK)
            _ = fcntl(end, F_SETFD, FD_CLOEXEC)
        }
        wakeRead = ends[0]
        wakeWrite = ends[1]
    }

    /// Suspends until `fd` is ready (also on error or hang-up), the deadline passes or the task is
    /// cancelled. The caller keeps `fd` open until this returns.
    func wait(_ fd: Int32, for readiness: Readiness, until deadline: Deadline) async -> WaitResult {
        let id = lock.withLock { () -> UInt64 in
            nextID += 1
            return nextID
        }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<WaitResult, Never>) in
                lock.lock()
                // Checked under the lock: a cancel handler that ran too early found nothing to remove.
                if Task.isCancelled {
                    lock.unlock()
                    continuation.resume(returning: .cancelled)
                    return
                }
                let events = readiness == .readable ? Int16(POLLIN) : Int16(POLLOUT)
                waiters[id] = Waiter(fd: fd, events: events, deadline: deadline, continuation: continuation)
                startThreadIfNeeded()
                lock.unlock()
                wake()
            }
        } onCancel: {
            finish(id, .cancelled)
            wake()
        }
    }

    /// Removing the waiter is what guarantees that a continuation is resumed only once.
    private func finish(_ id: UInt64, _ result: WaitResult) {
        let waiter = lock.withLock { waiters.removeValue(forKey: id) }
        waiter?.continuation.resume(returning: result)
    }

    private func startThreadIfNeeded() {
        guard !started else { return }
        started = true
        let thread = Thread { [self] in run() }
        thread.name = "AroundPing.sockets"
        thread.start()
    }

    private func wake() {
        var byte: UInt8 = 0
        _ = write(wakeWrite, &byte, 1) // A full pipe already guarantees a wake-up.
    }

    private func run() {
        var drain = [UInt8](repeating: 0, count: 256)
        while true {
            let snapshot = lock.withLock { waiters.map { ($0.key, $0.value.fd, $0.value.events, $0.value.deadline) } }
            var descriptors = [pollfd(fd: wakeRead, events: Int16(POLLIN), revents: 0)]
            descriptors += snapshot.map { pollfd(fd: $0.1, events: $0.2, revents: 0) }
            var timeout: Int32 = -1
            if let earliest = snapshot.map(\.3).min() {
                let now = Deadline.now
                let remaining = earliest > now ? earliest.nanoseconds - now.nanoseconds : 0
                timeout = Int32(clamping: (remaining + 999_999) / 1_000_000)
            }
            let count = descriptors.withUnsafeMutableBufferPointer { poll($0.baseAddress, nfds_t($0.count), timeout) }
            if count < 0 {
                if errno != EINTR { usleep(10_000) }
                continue
            }
            if descriptors[0].revents != 0 {
                while read(wakeRead, &drain, drain.count) > 0 {}
            }
            let now = Deadline.now
            for (index, entry) in snapshot.enumerated() {
                if descriptors[index + 1].revents != 0 {
                    finish(entry.0, .ready)
                } else if now >= entry.3 {
                    finish(entry.0, .timedOut)
                }
            }
        }
    }
}
