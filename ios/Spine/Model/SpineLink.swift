import CryptoKit
import Foundation

enum SpineLinkError: LocalizedError {
    /// Nothing is at the link: it was deleted, or copied wrongly.
    case gone
    /// Another device made it, or this one before Spine was installed again.
    case notMine(String)
    /// The server doesn't take this device's credential.
    case unknownDevice
    /// The share server didn't answer.
    case unreachable
    case refused(String)

    var errorDescription: String? {
        switch self {
        case .gone: "This link doesn’t work any more. Whoever shared it may have stopped sharing it."
        case .unknownDevice: "Spine’s server didn’t accept this copy of Spine. Try again later."
        case .unreachable: "Spine couldn’t reach its server. Check your connection and try again."
        case .notMine(let message), .refused(let message): message
        }
    }
}

/// A Spine link: one article with its notes, at a short address anyone can
/// open in a browser. The share server keeps it (share/lib/handler.js). Any
/// iPhone or iPad with Spine can make links (ShareDevice), and opens the ones
/// it's sent with the notes they carry, so nobody's plan reads the same article
/// twice.
enum SpineLink {
    /// A link made on this device.
    struct Made: Codable, Hashable {
        let id: String
        let url: URL
        /// Of what it shows, so sharing an unchanged article again is instant.
        let stamp: String
    }

    /// Debug builds can use a share server on this computer instead.
    static let server: URL = {
        #if DEBUG
        if let test = UserDefaults.standard.string(forKey: "SpineShareServer").flatMap(URL.init(string:)) { return test }
        #endif
        return URL(string: "https://read-with-spine.vercel.app")!
    }()

    static func url(_ id: String) -> URL { server.appending(path: id) }

    /// The id in a link's address, or nil for any other page.
    static func id(in url: URL) -> String? {
        guard url.host()?.lowercased() == server.host(), url.port == server.port,
              let id = url.pathComponents.last, url.pathComponents.count == 2,
              id.wholeMatch(of: /[A-Za-z0-9]{8}/) != nil else { return nil }
        return id
    }

    // MARK: The share server

    /// Tests swap in a stand-in that answers with set replies.
    static var session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 20
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: configuration, delegate: NoDetours(), delegateQueue: nil)
    }()

    /// The article at a link, from the page anyone with the link gets.
    static func open(_ id: String) async throws -> SharedPiece {
        let (data, response) = try await session.data(from: url(id))
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status != 404 else { throw SpineLinkError.gone }
        guard status == 200 else { throw FetchError.status(status) }
        guard let piece = SharedPiece(page: String(decoding: data, as: UTF8.self)) else {
            throw SpineLinkError.refused("This link needs a newer Spine. Update it in TestFlight, then try again.")
        }
        return piece
    }

    /// Throws unless the link is still there, and this device's.
    static func check(_ id: String, as device: ShareDevice) async throws { _ = try await ask("GET", id, as: device) }

    static func delete(_ id: String, as device: ShareDevice) async throws { _ = try await ask("DELETE", id, as: device) }

    /// Makes a link, or changes what the one with this id shows.
    static func send(_ share: Data, to id: String?, as device: ShareDevice) async throws -> (id: String, url: URL) {
        let reply = try await ask(id == nil ? "POST" : "PUT", id, share, as: device)
        guard let id = reply["id"] as? String, let url = (reply["url"] as? String).flatMap(URL.init(string:)) else {
            throw SpineLinkError.refused("Spine couldn’t make the link. Try again.")
        }
        return (id, url)
    }

    /// The server's signature for a device's id, for Apple's word on it.
    static func register(_ id: String, _ attestation: Data) async throws -> String {
        let body = try JSONSerialization.data(withJSONObject: ["id": id, "attestation": attestation.base64EncodedString()])
        guard let signature = try await answer("POST", server.appending(path: "api/device"), body)["signature"] as? String else {
            throw SpineLinkError.refused("Spine’s server couldn’t set up this device. Try again.")
        }
        return signature
    }

    /// The pairing code for a new, empty library. Its secret is made up here,
    /// and the server signs a digest of it, as for the browser (createCode in
    /// src/shared/sync-transport.js).
    static func startLibrary(as device: ShareDevice) async throws -> String {
        let secret = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
        let id = Data(SHA256.hash(data: secret)).base64URL
        let address = server.appending(path: "api/sync").appending(queryItems: [URLQueryItem(name: "create", value: id)])
        guard let signature = try await ask("POST", address, as: device)["signature"] as? String else {
            throw SpineLinkError.refused("Spine couldn’t turn on sync. Try again.")
        }
        return "spine1.\(secret.base64URL).\(signature)"
    }

    private static func ask(_ method: String, _ id: String?, _ body: Data? = nil, as device: ShareDevice) async throws -> [String: Any] {
        var address = server.appending(path: "api/share")
        if let id { address.append(queryItems: [URLQueryItem(name: "id", value: id)]) }
        return try await ask(method, address, body, as: device)
    }

    private static func ask(_ method: String, _ address: URL, _ body: Data? = nil, as device: ShareDevice) async throws -> [String: Any] {
        do {
            return try await answer(method, address, body, credential: device.credential())
        } catch SpineLinkError.unknownDevice {
            return try await answer(method, address, body, credential: device.credential(renewed: true))
        }
    }

    private static func answer(_ method: String, _ address: URL, _ body: Data?, credential: String? = nil) async throws -> [String: Any] {
        var request = URLRequest(url: address)
        request.httpMethod = method
        request.httpBody = body
        if let credential { request.setValue("Bearer \(credential)", forHTTPHeaderField: "Authorization") }
        if body != nil { request.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            try Task.checkCancellation()
            throw SpineLinkError.unreachable
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        let reply = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        let said = reply["error"] as? String ?? "The share server answered \(status). Try again."
        switch status {
        case 200..<300: return reply
        case 401: throw SpineLinkError.unknownDevice
        case 403 where credential != nil: throw SpineLinkError.notMine(said)
        case 404 where credential != nil: throw SpineLinkError.gone
        case 413: throw SpineLinkError.refused("This article is too big to share.")
        default: throw SpineLinkError.refused(said)
        }
    }
}

/// The share server never sends anyone elsewhere, so nothing follows a
/// redirect with the credential in hand. The completion handler, not the async
/// form, which crashes Swift 6.3.3's SILGen.
private final class NoDetours: NSObject, URLSessionTaskDelegate {
    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                                newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

/// What a link's page carries (share/lib/page.js): the article, the notes that
/// were written for it, and who sent it.
struct SharedPiece {
    let content: ArticleContent
    /// In the shape the reader saves notes, so it has nothing left to ask for.
    let notes: [String: Any]?
    let from: String?
    /// The article's own address, which the library keeps it under.
    let url: URL?

    init?(page: String) {
        guard let start = page.range(of: #"<script id="spine-share" type="application/json">"#),
              let end = page.range(of: "</script>", range: start.upperBound..<page.endIndex),
              let share = try? JSONSerialization.jsonObject(with: Data(page[start.upperBound..<end.lowerBound].utf8)) as? [String: Any],
              share["v"] as? Int == 1,
              let article = share["article"] as? [String: Any],
              let meta = article["meta"] as? [String: Any],
              let blocks = article["blocks"] as? [String], !blocks.isEmpty else { return nil }
        // Marked as synced, so the reader holds the text to its own elements,
        // whatever the link carries (cleanBlock in src/content/clean.js).
        content = ArticleContent(json: ["html": blocks.joined(), "meta": meta,
                                        "words": (article["words"] as? NSNumber)?.intValue ?? 0, "synced": true])
        from = (share["from"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        url = (meta["url"] as? String).flatMap(URL.init(string:)).flatMap { url in
            ["http", "https"].contains(url.scheme?.lowercased() ?? "") && url.host() != nil ? url : nil
        }
        guard let written = share["notes"] as? [String: Any], let fingerprint = share["fingerprint"] as? String else {
            notes = nil
            return
        }
        let by = share["by"] as? [String: Any] ?? [:]
        let bridges = share["bridges"] as? [String: Any] ?? [:]
        var saved: [String: Any] = ["v": 1, "fingerprint": fingerprint, "notes": written, "bridges": bridges,
                                    "asked": share["asked"] as? [String] ?? Array(bridges.keys), "billing": "plan", "cost": 0]
        saved["lists"] = share["lists"] as? [String: Any]
        saved["model"] = by["model"] as? String
        saved["engine"] = by["engine"] as? String
        saved["createdAt"] = by["at"] as? NSNumber
        notes = saved
    }
}
