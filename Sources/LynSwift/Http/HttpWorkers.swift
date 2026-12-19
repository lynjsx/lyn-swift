import Foundation

/// The threads that handle requests, 64 at most: a request waits while all are busy.
///
/// On macOS that is what a concurrent queue does. On Linux a queue has only about as many threads as the computer has
/// processors, also when all of them wait for a slow visitor: a few of those would keep everyone else out. So there the
/// threads are the server's own.
final class HttpWorkers: Sendable {
    #if canImport(Darwin)
    private let queue = DispatchQueue(label: "lyn.http.workers", attributes: .concurrent)

    func run(_ work: @escaping @Sendable () -> Void) { queue.async(execute: work) }
    #else
    private struct State {
        var waiting: [@Sendable () -> Void] = []
        var threads = 0
        var idle = 0
    }

    private static let most = 64
    private let lock = NSCondition()
    nonisolated(unsafe) private var state = State() // (only with the lock)

    func run(_ work: @escaping @Sendable () -> Void) {
        lock.lock()
        defer { lock.unlock() }
        state.waiting.append(work)
        if state.idle >= state.waiting.count { lock.signal(); return }
        guard state.threads < Self.most else { return }
        state.threads += 1
        Thread.detachNewThread { self.work() }
    }

    /// A thread: it does what waits, and ends when nothing came for a while.
    private func work() {
        lock.lock()
        while true {
            while !state.waiting.isEmpty {
                let next = state.waiting.removeFirst()
                lock.unlock()
                next()
                lock.lock()
            }
            state.idle += 1
            let called = lock.wait(until: Date(timeIntervalSinceNow: 30))
            state.idle -= 1
            if !called && state.waiting.isEmpty { break }
        }
        state.threads -= 1
        lock.unlock()
    }
    #endif
}
