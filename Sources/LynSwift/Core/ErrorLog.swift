import Foundation

/// Errors that nobody expected. Who is at the other end gets no details of them, so they are written down here.
public enum ErrorLog {
    private static let reporter = Locked<(@Sendable (any Error, String) -> Void)?>(nil)

    /// Where errors go: the function gets each with where it happened. Without one they are lines on standard error.
    public static func use(_ report: (@Sendable (_ error: any Error, _ place: String) -> Void)?) { reporter.current = report }

    /// - source: the `.lyns` file, for an error that doesn't say where it is from
    static func report(_ error: any Error, at given: String, source: String? = nil) {
        let place = error is CompileError ? given : (LynPlace.current.map { "\($0.file):\($0.line)" } ?? source).map { "\(given) (\($0))" } ?? given
        if Profiler.failure.current == nil { Profiler.failure.current = error.localizedDescription }
        if let r = reporter.current { return r(error, place) }
        let text = (error as? any LocalizedError)?.errorDescription ?? "\(error)"
        Terminal.error("[error] \(place): \(text)\n")
    }

    private static let said = Locked<[String: Date]>([:])

    /// The same, for an error that every request would report while something is down: once a minute.
    static func reportNowAndThen(_ error: any Error, at place: String) {
        if Profiler.failure.current == nil { Profiler.failure.current = error.localizedDescription }
        let now = Date()
        let isNew = said.withLock { said -> Bool in
            if let last = said[place], abs(now.timeIntervalSince(last)) < 60 { return false }
            said[place] = now
            return true
        }
        if isNew { report(error, at: place) }
    }
    static func forgetSaid() { said.current = [:] }

    /// Writes the error down, and gives what an answer may say about it: all of it only to the developer.
    static func text(_ error: any Error, at place: String, source: String? = nil) -> String {
        report(error, at: place, source: source)
        return ErrorDetails.message(error) ?? "Internal Server Error"
    }
}

/// The statement of a `.lyns` file that ran last on this thread: errors in Swift don't say where they are from. The compiler
/// writes a call of `at` in front of each statement that can fail.
public enum LynPlace {
    private static let place = PerRequest<(file: String, line: Int)?>(nil)

    public static func at(_ file: String = #filePath, _ line: Int = #line) { place.current = (file, line) }
    static var current: (file: String, line: Int)? { place.current }
    static func clear() { place.current = nil }
}
