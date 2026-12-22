import Foundation

/// Errors that nobody expected. Who is at the other end gets no details of them, so they are written down here.
public enum ErrorLog {
    private static let reporter = Locked<(@Sendable (any Error, String) -> Void)?>(nil)

    /// Where errors go: the function gets each with where it happened. Without one they are lines on standard error.
    public static func use(_ report: (@Sendable (_ error: any Error, _ place: String) -> Void)?) { reporter.current = report }

    static func report(_ error: any Error, at place: String) {
        if Profiler.failure.current == nil { Profiler.failure.current = error.localizedDescription }
        if let r = reporter.current { return r(error, place) }
        let text = (error as? any LocalizedError)?.errorDescription ?? "\(error)"
        Terminal.error("[error] \(place): \(text)\n")
    }

    /// Writes the error down, and gives what an answer may say about it: all of it only while developing.
    static func text(_ error: any Error, at place: String) -> String {
        report(error, at: place)
        return ServerRegistry.isDebug() ? error.localizedDescription : "Internal Server Error"
    }
}
