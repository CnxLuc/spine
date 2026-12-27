import Foundation

enum FetchError: LocalizedError {
    case status(Int)
    case unsupported(String)
    case empty
    /// A PDF at an http address whose site has no https.
    case insecurePDF

    var errorDescription: String? {
        switch self {
        case .status(let code) where code == 404 || code == 410: "This page doesn’t exist any more."
        case .status(let code) where code == 401 || code == 403: "This page needs a sign-in. Share it to Spine from Safari instead, where you’re signed in."
        case .status(let code): "The site answered with an error (\(code)). Try again later."
        case .unsupported(let message): message
        case .empty: "This page came back empty."
        case .insecurePDF: "This PDF’s site has no secure connection. Open it in Safari, save it to Files, then import it into Spine."
        }
    }
}

/// Fetches a page, or a PDF, as Safari on an iPhone would get it.
enum Fetcher {
    struct Page {
        let html: String
        let url: URL
    }

    enum Resource {
        case html(Page)
        case pdf(data: Data, url: URL, suggestedFilename: String?)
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
            "Accept": "text/html,application/xhtml+xml,application/xml;q=0.9,application/pdf;q=0.8,*/*;q=0.7",
            "Accept-Language": languages.isEmpty ? "en" : languages,
        ]
        return URLSession(configuration: configuration)
    }()

    /// The page at url, for callers that can only read one.
    static func page(for url: URL) async throws -> Page {
        guard case .html(let page) = try await resource(for: url) else {
            throw FetchError.unsupported("This link is a PDF, not a web page.")
        }
        return page
    }

    /// The most a link may send, as LARGEST in share/lib/remote-page.js. A file
    /// already on the device may be larger: Inbox.maxBookBytes.
    static let maxBytes = 50 * 1024 * 1024

    /// What url answers with, up to limit. A PDF's data is read from disk as it
    /// is used, rather than held in memory.
    static func resource(for url: URL, limit: Int = maxBytes) async throws -> Resource {
        var target = url
        // Plain http pages are asked for over https; the renderer handles the
        // few that only answer on http.
        if target.scheme == "http", var parts = URLComponents(url: target, resolvingAgainstBaseURL: false) {
            parts.scheme = "https"
            target = parts.url ?? target
        }
        let data: Data, whole: Bool, response: URLResponse?
        do {
            (data, whole, response) = try await Download(limit: limit).run(target, in: session)
        } catch let error as URLError where url.pathExtension.lowercased() == "pdf" && lacksHTTPS(error, upgraded: target != url) {
            throw FetchError.insecurePDF
        }
        guard let http = response as? HTTPURLResponse else { throw FetchError.empty }
        guard (200..<400).contains(http.statusCode) else { throw FetchError.status(http.statusCode) }
        let type = http.mimeType?.lowercased() ?? "text/html"
        // Many servers send a PDF as application/octet-stream, or with no type
        // or the wrong one. No web page starts with these bytes.
        let isPDF = type == "application/pdf" || data.starts(with: Data("%PDF-".utf8))
        guard whole else {
            throw FetchError.unsupported(isPDF ? "This PDF is too large to fetch. Save it to Files from Safari, then import it into Spine." : "This link is too large for Spine.")
        }
        if isPDF {
            return .pdf(data: data, url: http.url ?? target, suggestedFilename: http.suggestedFilename)
        }
        if !(type.contains("html") || type.contains("xml") || type.hasPrefix("text/")) {
            throw FetchError.unsupported("This link isn’t a web page Spine can read.")
        }
        let html = decode(data, encoding: http.textEncodingName)
        guard !html.isEmpty else { throw FetchError.empty }
        return .html(Page(html: html, url: http.url ?? target))
    }

    /// Whether the site answers on http alone. Being offline, or a name nobody
    /// knows, says nothing about that.
    private static func lacksHTTPS(_ error: URLError, upgraded: Bool) -> Bool {
        switch error.code {
        case .appTransportSecurityRequiresSecureConnection: true
        case .cannotConnectToHost, .networkConnectionLost, .timedOut, .secureConnectionFailed, .badServerResponse,
             .serverCertificateUntrusted, .serverCertificateHasBadDate, .serverCertificateHasUnknownRoot,
             .serverCertificateNotYetValid: upgraded
        default: false
        }
    }

    /// Whether html is only the page Safari and WebKit put around a PDF they
    /// are showing, with none of the PDF's text in it.
    static func isPDFViewer(_ html: String) -> Bool {
        html.utf8.count < 8_192
            && html.range(of: #"(?i)<embed\b[^>]*application/pdf"#, options: .regularExpression) != nil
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

/// One download, written to a temporary file, that stops as soon as it passes
/// its limit, whatever length the server gave. URLSession's own data(from:)
/// keeps everything it is sent in memory.
private nonisolated final class Download: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    // The session calls its delegate on one serial queue, and run only reads
    // these once the last call has come.
    private let limit: Int
    private var file: FileHandle?
    private var size = 0
    private var head = Data()
    private var response: URLResponse?
    private var tooLarge = false
    private var failure: Error?
    private var finished: CheckedContinuation<Void, Error>?

    init(limit: Int) { self.limit = limit }

    /// The bytes, and whether they are all of them. Past the limit, only
    /// enough to tell a PDF by is given.
    func run(_ url: URL, in session: URLSession) async throws -> (Data, Bool, URLResponse?) {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("download-" + UUID().uuidString)
        try Data().write(to: path)
        let file = try FileHandle(forWritingTo: path)
        self.file = file
        // Bytes mapped below stay readable once the file has no name, and leave
        // the disk with the last use of them.
        defer {
            try? file.close()
            try? FileManager.default.removeItem(at: path)
        }
        let task = session.dataTask(with: url)
        task.delegate = self
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                finished = continuation
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
        return (tooLarge ? head : try Data(contentsOf: path, options: .alwaysMapped), !tooLarge, response)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void) {
        self.response = response
        tooLarge = response.expectedContentLength > Int64(limit)
        completionHandler(tooLarge ? .cancel : .allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive chunk: Data) {
        guard !tooLarge, failure == nil else { return }
        if head.count < 5 { head.append(chunk.prefix(5 - head.count)) }
        size += chunk.count
        tooLarge = size > limit
        do {
            if !tooLarge { try file?.write(contentsOf: chunk) }
        } catch {
            failure = error
        }
        if tooLarge || failure != nil { dataTask.cancel() }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error = failure ?? error, !tooLarge { finished?.resume(throwing: error) } else { finished?.resume() }
        finished = nil
    }
}
