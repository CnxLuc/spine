import Foundation

/// The instructions and reply shapes Spine sends with each request, built from
/// the extension's src/shared/prompts.js into Web/prompts.json. They live with
/// the app, not the reader, so the reader only ever supplies the article.
enum Prompts {
    struct Set {
        let systems: [String: String]
        let schemas: [String: Any]
    }

    static let shared: Set = {
        guard let url = Bundle.main.url(forResource: "prompts", withExtension: "json", subdirectory: "Web"),
              let data = try? Data(contentsOf: url),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            log.fault("prompts.json is missing from the app")
            return Set(systems: [:], schemas: [:])
        }
        return Set(systems: json["systems"] as? [String: String] ?? [:], schemas: json["schemas"] as? [String: Any] ?? [:])
    }()
}

/// A failure the reader can act on, in OpenAI's words where they have them.
nonisolated struct ReadError: LocalizedError {
    let code: String
    let message: String
    var errorDescription: String? { message }

    /// ChatGPT signed Spine out, or turned its sign-in down even once renewed.
    static let signInAgain = ReadError(code: "chatgpt-signin", message: "Sign in to ChatGPT again to keep reading.")
    static let unreachable = ReadError(code: "network", message: "ChatGPT couldn’t be reached. Check your connection and try again.")
    /// The limit may be the plan's or one set for Spine, as OpenAI warns. The
    /// usage-limit card and the reading notes both say this.
    static let usageLimit = ReadError(code: "limit", message: "You’ve reached a ChatGPT usage limit, for your plan or for Spine. Read still works. Open this piece again later and Spine will read it.")
    /// The sign-in's words too, when OpenAI turns the plan down there.
    static let notEligible = ReadError(code: "chatgpt-plan", message: "Spine needs ChatGPT Plus or Pro. Your ChatGPT plan can’t be used in apps like Spine.")
    /// Under that title, on the reader's card and in the reading notes: what
    /// still works, and how to read with ChatGPT.
    static let planAdvice = "Your ChatGPT plan can’t be used in apps like Spine. Read still works. To read with ChatGPT, sign out in Settings, then sign in with Plus or Pro."

    static func explain(status: Int?, body: Any?) -> ReadError {
        let json = body as? [String: Any]
        let error = json?["error"] as? [String: Any] ?? [:]
        let code = (error["code"] as? String) ?? (error["type"] as? String) ?? (json?["detail"] as? String) ?? ""
        if code.contains("usage_limit_exceeded") || status == 429 {
            return usageLimit
        }
        // OpenAI's side, for a while: worth trying again, not signing in again.
        if code.contains("usage_unavailable") || code.contains("user_unavailable") {
            return ReadError(code: "network", message: "Your ChatGPT plan isn’t available to Spine right now. Try again in a few minutes.")
        }
        if code.contains("user_not_eligible") {
            return notEligible
        }
        if code.contains("invalid_user") || status == 401 {
            return signInAgain
        }
        if code.contains("unsupported_capability") {
            let param = (error["param"] as? String).map { " (\($0))" } ?? ""
            return ReadError(code: "request", message: "ChatGPT couldn’t take this request\(param).")
        }
        if status == 403 {
            return ReadError(code: "chatgpt", message: "ChatGPT turned this request down here. Try again later.")
        }
        if status == 503 {
            return ReadError(code: "network", message: "ChatGPT is busy right now. Try again in a minute.")
        }
        let suffix = status.map { " (\($0))" } ?? ""
        return ReadError(code: "chatgpt", message: "ChatGPT ran into a problem\(suffix). Try again in a moment.")
    }
}

/// One turn of a conversation. OpenAI takes only these two roles on a
/// reader's plan.
nonisolated struct ChatTurn: Codable, Sendable, Equatable {
    enum Role: String, Codable, Sendable { case user, assistant }
    let role: Role
    let content: String
}

/// One request on the reader's plan, through OpenAI's Responses API: the reply
/// streams back as text, then completes or fails.
enum ChatGPTClient {
    static let session: URLSession = {
        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = 180
        configuration.timeoutIntervalForResource = 900
        return URLSession(configuration: configuration)
    }()

    static func effort(for kind: String) -> String {
        switch kind {
        case "book-map": "high"
        case "notes", "book-digest": "medium"
        default: "low"
        }
    }

    struct Reply {
        let text: String
        let model: String
    }

    /// One request in the extension's words, answered in the shape it asks for.
    static func read(kind: String, user: String, account: ChatGPTAccount = .shared, session: URLSession = ChatGPTClient.session,
                     onDelta: @escaping (String) -> Void) async throws -> Reply {
        guard let system = Prompts.shared.systems[kind], let schema = Prompts.shared.schemas[kind] else {
            throw ReadError(code: "request", message: "Spine doesn’t know that kind of request.")
        }
        return try await stream([
            "instructions": system,
            "input": [["role": "user", "content": user]],
            "text": ["format": ["type": "json_schema", "name": kind, "schema": schema, "strict": true]],
            "reasoning": ["effort": effort(for: kind)],
        ], account: account, session: session, onDelta: onDelta)
    }

    /// A conversation, answered in plain text: with no format, OpenAI replies
    /// in prose. What ChatGPT should know and how it should answer go in the
    /// instructions, as OpenAI takes no system message on a reader's plan. It
    /// keeps nothing between requests, so each one carries the turns so far.
    static func converse(instructions: String, messages: [ChatTurn], effort: String = "low", account: ChatGPTAccount = .shared,
                         session: URLSession = ChatGPTClient.session, onDelta: @escaping (String) -> Void) async throws -> Reply {
        try await stream([
            "instructions": instructions,
            "input": messages.map { ["role": $0.role.rawValue, "content": $0.content] },
            "reasoning": ["effort": effort],
        ], account: account, session: session, onDelta: onDelta)
    }

    /// Once OpenAI says the plan can't be used in apps like Spine, it asks
    /// apps not to send the same request again: Spine sends none until the
    /// reader signs in again.
    private static func stream(_ request: [String: Any], account: ChatGPTAccount, session: URLSession,
                               onDelta: @escaping (String) -> Void) async throws -> Reply {
        if account.planRefused { throw ReadError.notEligible }
        do {
            return try await send(request, account: account, session: session, onDelta: onDelta)
        } catch let error as ReadError where error.code == ReadError.notEligible.code {
            account.refusePlan()
            throw error
        }
    }

    private static func send(_ request: [String: Any], account: ChatGPTAccount, session: URLSession,
                             onDelta: @escaping (String) -> Void) async throws -> Reply {
        guard var access = try await account.token() else {
            throw account.lapsed ? ReadError.signInAgain : ReadError(code: "chatgpt-signin", message: "Sign in to ChatGPT to keep reading.")
        }
        guard let model = try await account.model() else {
            throw ReadError(code: "chatgpt", message: "ChatGPT offered no model for your plan. Try again later.")
        }
        // Asking for the models may have renewed the access token.
        access = try await account.token() ?? access
        let body = request.merging(["model": model.slug, "store": false, "stream": true]) { _, new in new }
        let payload = try JSONSerialization.data(withJSONObject: body)

        var bytes: URLSession.AsyncBytes
        var response: URLResponse
        var attempt = 0
        while true {
            var request = URLRequest(url: URL(string: "\(ChatGPTAccount.api)/responses")!)
            request.httpMethod = "POST"
            request.setValue("Bearer \(access)", forHTTPHeaderField: "Authorization")
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
            request.httpBody = payload
            do {
                (bytes, response) = try await session.bytes(for: request)
            } catch is CancellationError {
                throw CancellationError()
            } catch let error as URLError where error.code == .cancelled {
                throw CancellationError()
            } catch {
                throw ReadError.unreachable
            }
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            // An access token can stop working before it expires; renew it once.
            if status == 401, attempt == 0, let renewed = try? await account.token(force: true) {
                access = renewed
                attempt += 1
                continue
            }
            if !(200..<300).contains(status) {
                var data = Data()
                for try await byte in bytes {
                    data.append(byte)
                    if data.count > 65536 { break }
                }
                throw ReadError.explain(status: status, body: try? JSONSerialization.jsonObject(with: data))
            }
            break
        }

        var text = ""
        var waiting = ""
        var flushedAt = Date()
        func flush() {
            if !waiting.isEmpty { onDelta(waiting) }
            waiting = ""
            flushedAt = Date()
        }
        for try await line in bytes.lines {
            try Task.checkCancellation()
            guard line.hasPrefix("data:") else { continue }
            let data = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
            guard data != "[DONE]", let event = try? JSONSerialization.jsonObject(with: Data(data.utf8)) as? [String: Any],
                  let type = event["type"] as? String else { continue }
            switch type {
            case "response.output_text.delta":
                let delta = event["delta"] as? String ?? ""
                text += delta
                waiting += delta
                if Date().timeIntervalSince(flushedAt) > 0.06 { flush() }
            case "response.refusal.done":
                throw ReadError(code: "refusal", message: "ChatGPT declined to read this article.")
            case "response.completed":
                flush()
                return Reply(text: text, model: model.name)
            case "response.incomplete":
                throw ReadError(code: "too-long", message: "This article is too long to read in one go.")
            case "response.failed", "error":
                let error = (event["response"] as? [String: Any])?["error"] ?? event["error"] ?? event
                throw ReadError.explain(status: nil, body: ["error": error])
            default:
                break
            }
        }
        try Task.checkCancellation()
        throw ReadError(code: "chatgpt", message: "ChatGPT stopped before it finished. Try again.")
    }
}
