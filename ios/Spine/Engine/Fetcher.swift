import Foundation

enum FetchError: LocalizedError {
    case status(Int)
    case unsupported(String)
    case empty

    var errorDescription: String? {
        switch self {
        case .status(let code) where code == 404 || code == 410: "This page doesn’t exist any more."
        case .status(let code) where code == 401 || code == 403: "This page needs a sign-in. Share it to Spine from Safari instead, where you’re signed in."
        case .status(let code): "The site answered with an error (\(code)). Try again later."
        case .unsupported(let message): message
        case .empty: "This page came back empty."
        }
    }
}

/// Fetches a page as Safari on an iPhone would get it.
enum Fetcher {
    struct Page {
        let html: String
        let url: URL
    }

    static let userAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 26_5 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.5 Mobile/15E148 Safari/604.1"

    /// Tests swap in a stand-in that answers with a set status.
    static var session: URLSession = {
        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = 25
        let languages = Locale.preferredLanguages.prefix(3).enumerated()
            .map { index, language in index == 0 ? language : "\(language);q=\(String(format: "%.1f", 1 - Double(index) * 0.2))" }
            .joined(separator: ",")
        configuration.httpAdditionalHeaders = [
            "User-Agent": userAgent,
            "Accept": "text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8",
            "Accept-Language": languages.isEmpty ? "en" : languages,
        ]
        return URLSession(configuration: configuration)
    }()

    static func page(for url: URL) async throws -> Page {
        var target = url
        // Plain http pages are asked for over https; the renderer handles the
        // few that only answer on http.
        if target.scheme == "http", var parts = URLComponents(url: target, resolvingAgainstBaseURL: false) {
            parts.scheme = "https"
            target = parts.url ?? target
        }
        let (data, response) = try await session.data(from: target)
        guard let http = response as? HTTPURLResponse else { throw FetchError.empty }
        guard (200..<400).contains(http.statusCode) else { throw FetchError.status(http.statusCode) }
        let type = http.mimeType?.lowercased() ?? "text/html"
        if type == "application/pdf" {
            throw FetchError.unsupported("Spine reads web pages. PDFs aren’t supported yet.")
        }
        if !(type.contains("html") || type.contains("xml") || type.hasPrefix("text/")) {
            throw FetchError.unsupported("This link isn’t a web page Spine can read.")
        }
        let html = decode(data, encoding: http.textEncodingName)
        guard !html.isEmpty else { throw FetchError.empty }
        return Page(html: html, url: http.url ?? target)
    }

    /// The page's text, in the encoding it says it uses.
    static func decode(_ data: Data, encoding name: String?) -> String {
        if let encoding = encoding(named: name), let text = String(data: data, encoding: encoding) { return text }
        // A <meta charset> near the top.
        let head = String(decoding: data.prefix(4096), as: UTF8.self)
        if let range = head.range(of: #"charset=["']?([A-Za-z0-9_\-]+)"#, options: .regularExpression) {
            let declared = head[range].replacingOccurrences(of: #"charset=["']?"#, with: "", options: .regularExpression)
            if let encoding = encoding(named: declared), let text = String(data: data, encoding: encoding) { return text }
        }
        return String(data: data, encoding: .utf8) ?? String(decoding: data, as: UTF8.self)
    }

    private static func encoding(named name: String?) -> String.Encoding? {
        guard let name, !name.isEmpty else { return nil }
        let cf = CFStringConvertIANACharSetNameToEncoding(name as CFString)
        guard cf != kCFStringEncodingInvalidId else { return nil }
        return String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(cf))
    }
}
