import Foundation

/// Where Midgar keeps things. Everything is local to this user account.
public enum AppPaths {
    /// `$MIDGAR_DATA_DIR` if set, else `~/Library/Application Support/Midgar`.
    public static var dataDir: URL {
        if let custom = ProcessInfo.processInfo.environment["MIDGAR_DATA_DIR"], !custom.isEmpty {
            return URL(fileURLWithPath: (custom as NSString).expandingTildeInPath, isDirectory: true)
        }
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return base.appendingPathComponent("Midgar", isDirectory: true)
    }

    public static var library: URL { dataDir.appendingPathComponent("library.db") }
    public static var snapshots: URL { dataDir.appendingPathComponent("snapshots", isDirectory: true) }
    public static var safety: URL { dataDir.appendingPathComponent("safety", isDirectory: true) }
}
