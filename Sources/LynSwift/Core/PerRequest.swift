import Foundation

/// A value of the request a thread is handling. The server handles requests side by side, each on a thread of its own
/// from start to end, so what belongs to one visitor (who they are, their page's title and scripts) is never kept in one
/// place for all.
final class PerRequest<Value>: @unchecked Sendable {
    private final class Box { var value: Value; init(_ v: Value) { value = v } }
    private let key = "lyn.request.\(UUID().uuidString)"
    private let initial: Value

    init(_ initial: Value) { self.initial = initial }

    private var box: Box {
        let all = Thread.current.threadDictionary
        if let b = all[key] as? Box { return b }
        let b = Box(initial)
        all[key] = b
        return b
    }

    var current: Value {
        get { box.value }
        set { box.value = newValue }
    }

    func withLock<R>(_ body: (inout Value) throws -> R) rethrows -> R { try body(&box.value) }
    func clear() { box.value = initial }
}

/// Whether this thread is handling a request. What a request before it left on the thread is gone when it starts.
enum RequestScope {
    private static let depth = PerRequest(0)
    static var isActive: Bool { depth.current > 0 }
    private static let asked = PerRequest<Request?>(nil)
    /// The request, while the app answers it.
    static var request: Request? { isActive ? asked.current : nil }

    static func run<R>(_ request: Request? = nil, _ body: () throws -> R) rethrows -> R {
        if let request { asked.current = request }
        if depth.current == 0 {
            Auth.clearRequest()
            Context.clearRequest()
            Live.clearRequest()
            LynPlace.clear()
        }
        depth.current += 1
        defer { depth.current -= 1 }
        return try body()
    }
}
