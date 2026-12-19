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
    @discardableResult
    static func put(url: URL, title: String?, page: String?) throws -> InboxItem {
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
        return item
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

/// The original filename is also the fallback title for files without metadata.
/// A UUID directory lets two books have the same name and keeps article JSON separate.
nonisolated struct InboxBook: Identifiable, Sendable {
    let id: UUID
    let filename: String
    let sharedAt: Date
}

nonisolated enum BookFileError: LocalizedError {
    case unsupported, tooLarge, unreadable

    var errorDescription: String? {
        switch self {
        case .unsupported: "Choose an EPUB, PDF, Markdown or plain text file."
        case .tooLarge: "Choose a book no larger than 150 MB."
        case .unreadable: "Spine couldn’t read this file. Download it and try again."
        }
    }
}

nonisolated extension Inbox {
    static let bookExtensions = ["epub", "pdf", "md", "markdown", "txt"]
    static let maxBookBytes = 150 * 1024 * 1024

    private static func bookDirectory(_ id: UUID) -> URL {
        AppGroup.inbox.appendingPathComponent(id.uuidString + ".book", isDirectory: true)
    }

    static func bookFileURL(for book: InboxBook) -> URL {
        bookDirectory(book.id).appendingPathComponent((book.filename as NSString).lastPathComponent)
    }

    /// Finish the copy inside the item provider's callback, before iOS reclaims
    /// its temporary file. Only a complete directory is visible to the reader.
    @discardableResult
    static func putBook(fileURL: URL, title: String? = nil) throws -> InboxBook {
        try copyBook(fileURL: fileURL, title: title, providerExtension: nil)
    }

    /// A typed NSItemProvider can supply an extensionless temporary URL.
    static func copyBook(fileURL: URL, title: String?, providerExtension: String?) throws -> InboxBook {
        guard fileURL.isFileURL else { throw BookFileError.unsupported }
        let access = fileURL.startAccessingSecurityScopedResource()
        defer { if access { fileURL.stopAccessingSecurityScopedResource() } }
        let sourceExtension = fileURL.pathExtension.lowercased()
        let ext = bookExtensions.contains(sourceExtension) ? sourceExtension : providerExtension ?? ""
        guard bookExtensions.contains(ext) else { throw BookFileError.unsupported }
        let suggested = ((title ?? "") as NSString).lastPathComponent
        let filename: String
        if (suggested as NSString).pathExtension.lowercased() == ext {
            filename = suggested
        } else if !suggested.isEmpty, suggested != ".", suggested != "..", (suggested as NSString).pathExtension.isEmpty {
            filename = suggested + "." + ext
        } else {
            filename = sourceExtension == ext ? fileURL.lastPathComponent : fileURL.lastPathComponent + "." + ext
        }
        let item = InboxBook(id: UUID(), filename: filename, sharedAt: Date())
        let staging = AppGroup.inbox.appendingPathComponent(item.id.uuidString + ".partial", isDirectory: true)
        let manager = FileManager.default
        let fd = open(fileURL.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { throw BookFileError.unreadable }
        let input = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? input.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size > 0 else {
            throw BookFileError.unreadable
        }
        guard info.st_size <= maxBookBytes else { throw BookFileError.tooLarge }
        try manager.createDirectory(at: staging, withIntermediateDirectories: false)
        do {
            let target = staging.appendingPathComponent(filename)
            guard manager.createFile(atPath: target.path, contents: nil) else { throw BookFileError.unreadable }
            let output = try FileHandle(forWritingTo: target)
            var total = 0
            while let chunk = try input.read(upToCount: 512 * 1024), !chunk.isEmpty {
                total += chunk.count
                guard total <= maxBookBytes else { throw BookFileError.tooLarge }
                try output.write(contentsOf: chunk)
            }
            try output.close()
            guard total == info.st_size else { throw BookFileError.unreadable }
            try manager.moveItem(at: staging, to: bookDirectory(item.id))
            return item
        } catch {
            try? manager.removeItem(at: staging)
            throw error
        }
    }

    static func waitingBooks() -> [InboxBook] {
        let manager = FileManager.default
        let dirs = (try? manager.contentsOfDirectory(at: AppGroup.inbox, includingPropertiesForKeys: [.creationDateKey])) ?? []
        return dirs.compactMap { dir -> InboxBook? in
            guard dir.pathExtension == "book", let id = UUID(uuidString: dir.deletingPathExtension().lastPathComponent),
                  let date = try? dir.resourceValues(forKeys: [.creationDateKey]).creationDate,
                  let file = try? manager.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
                    .first(where: { bookExtensions.contains($0.pathExtension.lowercased()) }) else { return nil }
            return InboxBook(id: id, filename: file.lastPathComponent, sharedAt: date)
        }.sorted { $0.sharedAt < $1.sharedAt }
    }

    static func removeBook(_ item: InboxBook) {
        try? FileManager.default.removeItem(at: bookDirectory(item.id))
    }
}

/// Deep links into the app from the share sheet ("Read now"), Shortcuts, or external links.
nonisolated enum SpineDeepLink: Equatable, Sendable {
    case article(inboxID: String?, url: URL)
    case book(inboxID: UUID)
    case inbox

    var url: URL {
        var parts = URLComponents()
        parts.scheme = "spine"
        parts.host = "open"
        switch self {
        case .article(let inboxID, let target):
            var items: [URLQueryItem] = []
            if let inboxID, !inboxID.isEmpty {
                items.append(URLQueryItem(name: "inbox", value: inboxID))
            }
            items.append(URLQueryItem(name: "url", value: target.absoluteString))
            parts.queryItems = items
        case .book(let inboxID):
            parts.queryItems = [URLQueryItem(name: "book", value: inboxID.uuidString)]
        case .inbox:
            break
        }
        return parts.url!
    }

    static func parse(_ url: URL, resolveURL: (String) -> URL? = Self.webURL) -> SpineDeepLink? {
        guard url.scheme?.lowercased() == "spine" else { return nil }
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        if let rawBook = items.first(where: { $0.name == "book" })?.value,
           let bookID = UUID(uuidString: rawBook) {
            return .book(inboxID: bookID)
        }
        let rawInbox = items.first(where: { $0.name == "inbox" })?.value
        let inboxID = rawInbox?.isEmpty == false ? rawInbox : nil
        if let address = items.first(where: { $0.name == "url" })?.value,
           let target = resolveURL(address) {
            return .article(inboxID: inboxID, url: target)
        }
        return .inbox
    }

    private static func webURL(_ text: String) -> URL? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              ["http", "https"].contains(scheme),
              url.host() != nil else { return nil }
        return url
    }
}
