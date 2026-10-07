import Foundation

/// An article shared to Spine from another app, waiting for the app to add it
/// to the library. From Safari it carries the page as the reader saw it, so
/// articles behind a sign-in come through whole.
nonisolated struct InboxItem: Codable, Identifiable, Sendable {
    var id: String
    var url: URL
    var title: String?
    var sharedAt: Date
    var hasPage: Bool
}

nonisolated enum Inbox {
    /// Saves a shared article for the app to pick up.
    static func put(url: URL, title: String?, page: String?) throws {
        let item = InboxItem(
            id: UUID().uuidString,
            url: url,
            title: title?.trimmingCharacters(in: .whitespacesAndNewlines),
            sharedAt: Date(),
            hasPage: page != nil
        )
        let folder = AppGroup.inbox
        if let page {
            try Data(page.utf8).write(to: folder.appendingPathComponent("\(item.id).html"), options: .atomic)
        }
        let data = try JSONEncoder().encode(item)
        try data.write(to: folder.appendingPathComponent("\(item.id).json"), options: .atomic)
    }

    /// Everything waiting, oldest first.
    static func waiting() -> [InboxItem] {
        let folder = AppGroup.inbox
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return files
            .filter { $0.pathExtension == "json" }
            .compactMap { try? JSONDecoder().decode(InboxItem.self, from: Data(contentsOf: $0)) }
            .sorted { $0.sharedAt < $1.sharedAt }
    }

    static func page(for item: InboxItem) -> String? {
        guard item.hasPage else { return nil }
        let url = AppGroup.inbox.appendingPathComponent("\(item.id).html")
        guard let data = try? Data(contentsOf: url) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    static func remove(_ item: InboxItem) {
        let folder = AppGroup.inbox
        try? FileManager.default.removeItem(at: folder.appendingPathComponent("\(item.id).json"))
        try? FileManager.default.removeItem(at: folder.appendingPathComponent("\(item.id).html"))
    }
}
