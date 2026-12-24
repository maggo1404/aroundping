import Foundation
import Synchronization

/// Counting semaphore for tasks. Bounds the number of sockets, because iOS allows only 256 descriptors per process.
actor DiscoveryLimiter {
    private var free: Int
    private var waiters: [CheckedContinuation<Void, Never>] = []

    init(_ limit: Int) { free = max(limit, 1) }

    private func acquire() async {
        if free > 0 {
            free -= 1
        } else {
            await withCheckedContinuation { waiters.append($0) }
        }
    }

    private func release() {
        if waiters.isEmpty {
            free += 1
        } else {
            waiters.removeFirst().resume()
        }
    }

    /// Returns nil without running `body` when the task was cancelled while waiting.
    nonisolated func run<T: Sendable>(_ body: @Sendable () async -> T?) async -> T? {
        await acquire()
        let value = Task.isCancelled ? nil : await body()
        await release()
        return value
    }
}

/// Result of `body`, or nil after `seconds`. The loser is cancelled, so `body` must react to cancellation.
func discoveryDeadline<T: Sendable>(_ seconds: TimeInterval, _ body: @escaping @Sendable () async -> T?) async -> T? {
    await withTaskGroup(of: T?.self) { group in
        group.addTask { await body() }
        group.addTask {
            try? await Task.sleep(for: .seconds(seconds))
            return nil
        }
        let first = await group.next() ?? nil
        group.cancelAll()
        return first
    }
}

/// Runs `body` for every item with at most `width` at a time, and stops starting new ones once cancelled.
func discoveryForEach<Item: Sendable>(_ items: [Item], width: Int, _ body: @escaping @Sendable (Item) async -> Void) async {
    await withTaskGroup(of: Void.self) { group in
        var iterator = items.makeIterator()
        for _ in 0..<max(width, 1) {
            guard let item = iterator.next() else { break }
            group.addTask { await body(item) }
        }
        while await group.next() != nil {
            guard !Task.isCancelled, let item = iterator.next() else { continue }
            group.addTask { await body(item) }
        }
    }
}
