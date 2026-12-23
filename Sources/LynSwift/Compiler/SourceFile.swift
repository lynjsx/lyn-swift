import Foundation

/// The names of Lyn's source files. `Card.lyns` and `Card.lswift` are the same kind of file: a project may use either
/// extension, or both side by side. "extension" in lyn.json says which one the generators write.
enum SourceFile {
    /// The extensions a source file may have, the default first.
    static let extensions = ["lyns", "lswift"]

    /// The extension of a source file, or nil when it is none.
    static func fileExtension(_ path: String) -> String? {
        let name = (path as NSString).lastPathComponent
        return path.hasSuffix("/") ? nil : extensions.first { name.hasSuffix(".\($0)") && name.utf8.count > $0.utf8.count + 1 }
    }
    static func isSource(_ path: String) -> Bool { fileExtension(path) != nil }

    /// The path without the extension: `products/[slug]` for `products/[slug].lyns`. Another file's stays as it is.
    static func withoutExtension(_ path: String) -> String { fileExtension(path).map { String(path.dropLast($0.count + 1)) } ?? path }

    /// Where a generator writes `name` in a folder: the file that is there with either extension, so that nothing gets a second
    /// file beside its first, or a new one.
    static func target(_ dir: String, _ name: String, _ ext: String) -> String {
        func file(_ ext: String) -> String { (dir as NSString).appendingPathComponent("\(name).\(ext)") }
        return extensions.map(file).first { FileManager.default.fileExists(atPath: $0) } ?? file(ext)
    }

    static func unknown(_ ext: String) -> LynFrameworkError { LynFrameworkError("Unknown extension '\(ext)': Lyn's source files end in .lyns or .lswift") }
}
