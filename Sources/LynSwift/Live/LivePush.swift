import Foundation

/// The pages that have a connection open for events (`Live.push()`). One thread looks in the store for all of them, so
/// that events of other processes arrive too; what this process publishes wakes it at once.
final class LivePush: @unchecked Sendable {
    static let shared = LivePush()

    /// How often the store is asked while somebody listens
    static let lookEvery: TimeInterval = 0.5
    /// A line now and then shows whether the browser is still there
    static let beatEvery: TimeInterval = 15
    /// A connection ends after this time; the page opens the next one, which asks for the session and the rules again
    static let lasts: TimeInterval = 60

    /// How many events are read at a time
    static let atOnce = 100

    private let lock = NSCondition()
    private var max = 0
    private var open = 0
    /// How many of them follow each channel
    private var following: [String: Int] = [:]
    private var version = 0
    private var looking = false
    private var published = false

    /// How many pages may listen at once; 0 is off.
    func allow(_ count: Int) { lock.withLock { max = Swift.max(0, count) } }
    var hasRoom: Bool { lock.withLock { open < max } }
    var isOn: Bool { lock.withLock { max > 0 } }
    var count: Int { lock.withLock { open } }

    /// How many pages follow each channel now.
    var followers: [String: Int] { lock.withLock { following } }

    /// Something was published here.
    func wake() {
        lock.withLock {
            published = true
            if open > 0 { lock.broadcast() }
        }
    }

    /// One more listener, or false when there are too many.
    private func enter(_ channels: [String]) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard open < max else { return false }
        open += 1
        for c in channels { following[c, default: 0] += 1 }
        if !looking {
            looking = true
            Thread.detachNewThread { self.look() }
        }
        return true
    }

    private func leave(_ channels: [String]) {
        lock.withLock {
            open -= 1
            for c in channels { following[c] = following[c].flatMap { $0 > 1 ? $0 - 1 : nil } }
            lock.broadcast()
        }
    }

    /// Asks the store for its newest event until nobody listens.
    private func look() {
        var last: Int64 = -1 // (the first look counts: something may have come since a listener's own)
        while true {
            lock.lock()
            let until = Date().addingTimeInterval(Self.lookEvery)
            while !published, open > 0, lock.wait(until: until) {}
            published = false
            if open == 0 { looking = false; lock.unlock(); return }
            lock.unlock()
            let now = Live.currentCursor()
            guard now != last else { continue }
            last = now
            lock.withLock { version += 1; lock.broadcast() }
        }
    }

    private func waitForNews(after seen: Int, until: Date) -> Int {
        lock.lock()
        defer { lock.unlock() }
        while version == seen, lock.wait(until: until) {}
        return version
    }

    /// Sends `first`, and then the events of the channels as they come, until the browser goes, the time is up or
    /// `mayGoOn` says no. events: those after an id.
    func serve(_ channels: [String], after: Int64, _ first: String, write: (String) -> Bool, mayGoOn: () -> Bool, events: (Int64) -> [LiveEvent]) {
        guard enter(channels) else { return }
        defer { leave(channels) }
        guard write(first) else { return }
        let end = Date().addingTimeInterval(Self.lasts)
        var cursor = after, seen = -1 // (so that the first look is at once: something may have come since the answer began)
        var isMore = false
        while Date() < end {
            if !isMore { seen = waitForNews(after: seen, until: min(end, Date().addingTimeInterval(Self.beatEvery))) }
            guard mayGoOn() else { return }
            let news = events(cursor)
            cursor = news.last?.id ?? cursor
            isMore = news.count >= Self.atOnce
            guard write(news.isEmpty ? ": still here\n\n" : news.map(Self.line).joined()) else { return }
        }
    }

    static func line(_ ev: LiveEvent) -> String { "id: \(ev.id)\ndata: \(ev.toLynValue().toJSONString())\n\n" }
}
