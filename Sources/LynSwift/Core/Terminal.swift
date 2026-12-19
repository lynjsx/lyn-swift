import Foundation
#if !canImport(Darwin)
import CLynStdio
#endif

/// What a program says to who started it.
enum Terminal {
    #if canImport(Darwin)
    static func error(_ text: String) { fputs(text, stderr) }
    /// Each line of stdout goes out when it ends, also into a file or a pipe.
    static func showLinesAtOnce() { setvbuf(stdout, nil, _IOLBF, 0) }
    #else
    static func error(_ text: String) { lyn_stderr(text) }
    static func showLinesAtOnce() { lyn_stdout_by_line() }
    #endif
}
