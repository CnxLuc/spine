import Foundation

/// The container Spine and its share extension both use: the library, the
/// articles shared from other apps, and the reader's settings.
nonisolated enum AppGroup {
    /// From Info.plist, where the build writes it, so another build can use its own.
    static let id = Bundle.main.object(forInfoDictionaryKey: "SpineAppGroup") as? String ?? "group.com.cnxluc.spine"

    static var container: URL {
        if let url = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: id) {
            return url
        }
        // Without the group (an unsigned build), the app keeps its own copy.
        let fallback = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Spine", isDirectory: true)
        try? FileManager.default.createDirectory(at: fallback, withIntermediateDirectories: true)
        return fallback
    }

    // Not "Library": the group container already has one, for its settings.
    static var library: URL { folder("Articles") }
    static var inbox: URL { folder("Inbox") }

    // UserDefaults is safe to use from any thread.
    nonisolated(unsafe) static let defaults: UserDefaults = UserDefaults(suiteName: id) ?? .standard

    private static func folder(_ name: String) -> URL {
        let url = container.appendingPathComponent(name, isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}
