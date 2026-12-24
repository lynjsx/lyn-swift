import Foundation

/// The files that come with the framework: the browser runtime, Studio's and the admin console's pages. `lyns build`
/// writes them into the app's binary; otherwise they are in the package's resource bundle.
public enum LynResources {
    private static let embedded = Locked<[String: String]>([:])

    static let names = ["lyn", "nav", "hmr", "blocks", "components", "context", "live", "call", "server"].map { "runtime/\($0).js" }
        + ["runtime/swift.json", "ui/studio.html", "ui/studio-graph.js", "ui/admin.html", "ui/admin-login.html", "ui/admin-forbidden.html", "ui/admin-docs.json"]

    public static func embed(_ files: [String: String]) { embedded.current = files }

    /// A file's text, by its path in Resources (`runtime/lyn.js`).
    public static func text(_ path: String) -> String? {
        let files = embedded.current
        if !files.isEmpty { return files[path] }
        let dir = (path as NSString).deletingLastPathComponent
        let file = (path as NSString).lastPathComponent as NSString
        guard let url = Bundle.module.url(forResource: file.deletingPathExtension, withExtension: file.pathExtension, subdirectory: dir) else { return nil }
        return try? String(contentsOf: url, encoding: .utf8)
    }
}
