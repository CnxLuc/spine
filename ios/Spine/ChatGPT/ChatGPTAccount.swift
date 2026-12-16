import AuthenticationServices
import CryptoKit
import Foundation
import Observation
import Security
import UIKit

/// Reading on the reader's ChatGPT plan, through Sign in with ChatGPT for
/// open-source apps that run on the reader's own device:
/// https://developers.openai.com/siwc/token-sharing-open-source
///
/// Spine registers itself the first time, in the system's sign-in sheet, and
/// keeps the client OpenAI issues, this phone's host id and the tokens in the
/// Keychain. The same flow as the extension's (src/chatgpt.js).
@Observable
final class ChatGPTAccount {
    static let shared = ChatGPTAccount()

    struct Model: Codable, Hashable, Identifiable {
        let slug: String
        let name: String
        var id: String { slug }
    }

    struct Record: Codable {
        var hostId: String?
        var clientId: String?
        var subject: String?
        var email: String?
        var name: String?
        var idToken: String?
        var accessToken: String?
        var refreshToken: String?
        var expiresAt: Date?
        var scopes: String?
        var models: [Model]?
        var modelsAt: Date?
        /// OpenAI turned down renewing the sign-in, so it ended without the
        /// reader signing out.
        var lapsed: Bool?
        /// OpenAI said this account's plan can't be used in apps like Spine.
        /// OpenAI asks apps not to send the same request again, so Spine
        /// sends none until the next sign-in.
        var planRefused: Bool?
        /// The reader put away the card that said so.
        var refusalSeen: Bool?
    }

    static let scope = "openid profile email offline_access resource.invoke chatgpt.tokens.use.direct"
    static let planScope = "chatgpt.tokens.use.direct"
    static let resource = "https://api.openai.com/v1"
    static let dynamicClient = "dynamic_agent_client"
    /// How the device shows in the reader's ChatGPT settings, apart from the
    /// browser extension, which registers as Spine.
    static var appName: String { DeviceCopy.appName }
    static let manageUsage = URL(string: "https://chatgpt.com/settings/usage")!

    /// OpenAI's addresses. Debug builds can point them at a stand-in for tests.
    static var issuer: String { override("SpineOpenAIIssuer") ?? "https://auth.openai.com" }
    static var api: String { override("SpineOpenAIAPI") ?? "https://api.openai.com/v1" }
    static var isStandIn: Bool { issuer != "https://auth.openai.com" }

    private static func override(_ key: String) -> String? {
        #if DEBUG
        if let value = ProcessInfo.processInfo.environment[key] ?? UserDefaults.standard.string(forKey: key), !value.isEmpty {
            return value
        }
        #endif
        return nil
    }

    private(set) var record: Record
    private(set) var signingIn = false
    /// The model the reader picked; otherwise the first their plan lists.
    var chosenModel: String? {
        didSet { AppGroup.defaults.set(chosenModel, forKey: "chatgptModel") }
    }

    var signedIn: Bool { record.refreshToken != nil }
    /// ChatGPT signed Spine out: the reader is asked to sign in again.
    var lapsed: Bool { record.lapsed == true && !signedIn }
    /// This account's plan can't be used in apps like Spine, as OpenAI said.
    var planRefused: Bool { record.planRefused == true && signedIn }
    var refusalSeen: Bool { record.refusalSeen == true }
    var email: String { record.email ?? "" }
    var name: String { record.name ?? "" }
    var models: [Model] { record.models ?? [] }
    var modelName: String? {
        let list = models
        return (list.first { $0.slug == chosenModel } ?? list.first)?.name
    }

    private var renewing: Task<String?, Error>?
    /// False for an account made in a test, which never reaches the Keychain.
    private let keeps: Bool

    private init() {
        record = Keychain.read("record").flatMap { try? JSONDecoder().decode(Record.self, from: $0) } ?? Record()
        chosenModel = AppGroup.defaults.string(forKey: "chatgptModel")
        keeps = true
    }

    /// An account held in memory only, for tests.
    init(record: Record) {
        self.record = record
        keeps = false
    }

    private func persist() {
        guard keeps, let data = try? JSONEncoder().encode(record) else { return }
        Keychain.write(data, "record")
    }

    /// OpenAI said the plan can't be used: remember it until the next sign-in.
    func refusePlan() {
        guard signedIn, record.planRefused != true else { return }
        record.planRefused = true
        persist()
    }

    /// The reader has read why ChatGPT can't read here: say it quietly from now on.
    func sawRefusal() {
        record.refusalSeen = true
        persist()
    }

    // MARK: Signing in

    /// Opens OpenAI's sign-in in the system's sheet and waits for it to come
    /// back. Throws SignInError.cancelled if the reader closes the sheet.
    ///
    /// The reader may leave Spine partway, to find the code OpenAI emails, or
    /// the phone may lock. Spine asks iOS for time to finish in the background
    /// all along, and listens again when it comes back.
    func signIn(ephemeral: Bool = false) async throws {
        guard !signingIn else { return }
        signingIn = true
        let background = BackgroundTime("Signing in to ChatGPT", lasting: true)
        defer {
            signingIn = false
            background.end()
        }

        // One stable id for this phone, chosen before its first sign-in.
        if record.hostId == nil {
            record.hostId = "urn:uuid:\(UUID().uuidString.lowercased())"
            persist()
        }
        let hostId = record.hostId!
        let clientId = record.clientId ?? Self.dynamicClient

        let server = try await LoopbackServer.start()
        defer { server.stop() }
        let redirect = "http://127.0.0.1:\(server.port)/auth/callback"
        let state = Self.random()
        let nonce = Self.random()
        let verifier = Self.random()

        var items: [(String, String)] = [("client_id", clientId)]
        if clientId == Self.dynamicClient { items.append(("agent_name_hint", Self.appName)) }
        items.append(("ext_agent_host_id", hostId))
        if clientId != Self.dynamicClient, let hint = record.idToken { items.append(("id_token_hint", hint)) }
        if clientId != Self.dynamicClient, let email = record.email, !email.isEmpty { items.append(("login_hint", email)) }
        items += [
            ("response_type", "code"),
            ("redirect_uri", redirect),
            ("scope", Self.scope),
            ("resource", Self.resource),
            ("state", state),
            ("nonce", nonce),
            ("code_challenge_method", "S256"),
            ("code_challenge", Self.challenge(verifier)),
        ]
        let url = URL(string: "\(Self.issuer)/api/accounts/authorize?\(Self.form(items))")!

        guard let window = WebSignIn.window() else { throw SignInError.window }
        let sheet = WebSignIn(anchor: window)
        let callback = try await sheet.run(url: url, server: server, ephemeral: ephemeral)
        let params = callback.items
        guard params["state"] == state else { throw SignInError.failed("That sign-in didn’t match. Try again.") }
        if params["error"] == "access_denied" { throw SignInError.denied }
        if let error = params["error"] {
            throw SignInError.failed("ChatGPT sign-in failed: \(params["error_description"].flatMap { $0.isEmpty ? nil : $0 } ?? error)")
        }

        // A first sign-in registers Spine and returns the client OpenAI issued.
        var issued = clientId
        if clientId == Self.dynamicClient {
            guard let returned = params["client_id"], !returned.isEmpty, returned != Self.dynamicClient else {
                throw SignInError.failed("ChatGPT didn’t finish setting Spine up. Try again.")
            }
            issued = returned
        } else if let returned = params["client_id"], !returned.isEmpty, returned != clientId {
            throw SignInError.failed("ChatGPT returned another app’s sign-in. Try again.")
        }

        let tokens = try await Self.token([
            ("grant_type", "authorization_code"),
            ("client_id", issued),
            ("code", params["code"] ?? ""),
            ("code_verifier", verifier),
            ("redirect_uri", redirect),
        ])
        let claims = try await IDToken.validate(tokens.idToken ?? "", issuer: Self.issuer, clientId: issued, nonce: nonce)
        guard (tokens.scope ?? "").split(separator: " ").contains(Substring(Self.planScope)) else {
            // Signed in, but without permission to use the plan.
            record.clientId = issued
            record.lapsed = nil
            persist()
            throw SignInError.plan
        }
        record = Record(
            hostId: hostId,
            clientId: issued,
            subject: claims.subject,
            email: claims.email,
            name: claims.name,
            idToken: tokens.idToken,
            accessToken: tokens.accessToken,
            refreshToken: tokens.refreshToken,
            expiresAt: Date().addingTimeInterval(tokens.expiresIn),
            scopes: tokens.scope
        )
        persist()
        // Reading asks again if this doesn't answer.
        _ = try? await models(fresh: true)
    }

    /// Ends the session at OpenAI and forgets the tokens. The host id and the
    /// client stay, so signing in again doesn't register Spine a second time.
    /// Returns false when OpenAI didn't confirm the session ended.
    @discardableResult
    func signOut() async -> Bool {
        var confirmed = true
        if let refresh = record.refreshToken, let clientId = record.clientId {
            confirmed = await Self.revoke(refresh, clientId: clientId)
        }
        forget()
        return confirmed
    }

    /// iOS keeps an app's Keychain items when it's deleted, though not its
    /// settings, so a sign-in can outlive the app. On the first launch after
    /// installing, this ends any such sign-in at OpenAI and forgets it, so a
    /// reinstall starts signed out. Call it before anything uses `shared`.
    static func forgetEarlierInstall() {
        if let data = Keychain.read("record"), let earlier = try? JSONDecoder().decode(Record.self, from: data),
           let refresh = earlier.refreshToken, let clientId = earlier.clientId {
            Task { await revoke(refresh, clientId: clientId) }
        }
        Keychain.delete("record")
    }

    /// Ends a renewable session at OpenAI, which answers an empty 200, even for
    /// a token that had already stopped working.
    @discardableResult
    private static func revoke(_ refresh: String, clientId: String) async -> Bool {
        do {
            var request = URLRequest(url: try await configuration().revocation)
            request.httpMethod = "POST"
            request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            request.httpBody = Data(form([("token", refresh), ("token_type_hint", "refresh_token"), ("client_id", clientId)]).utf8)
            let (_, response) = try await URLSession.shared.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if (200..<300).contains(status) { return true }
            log.error("Signing out of ChatGPT wasn’t confirmed: HTTP \(status)")
        } catch {
            log.error("Signing out of ChatGPT wasn’t confirmed: \(error.localizedDescription, privacy: .public)")
        }
        return false
    }

    private func forget(lapsed: Bool = false) {
        record = Record(hostId: record.hostId, clientId: record.clientId, email: record.email, lapsed: lapsed ? true : nil)
        persist()
    }

    // MARK: Tokens

    /// An access token with at least five minutes left, renewed when it hasn't.
    /// One renewal at a time: each one replaces the refresh token.
    func token(force: Bool = false) async throws -> String? {
        guard let refresh = record.refreshToken, let clientId = record.clientId else { return nil }
        if !force, let access = record.accessToken, let expires = record.expiresAt, expires.timeIntervalSinceNow > 300 {
            return access
        }
        if let renewing { return try await renewing.value }
        let task = Task<String?, Error> {
            // OpenAI replaces the refresh token as it renews, so a renewal cut
            // off halfway would lose the new one. Finish it in the background.
            let background = BackgroundTime("Renewing the ChatGPT sign-in")
            defer {
                self.renewing = nil
                background.end()
            }
            do {
                let tokens = try await Self.token([
                    ("grant_type", "refresh_token"),
                    ("client_id", clientId),
                    ("refresh_token", refresh),
                ])
                // Signed out, or in again, meanwhile: this session is over,
                // and must not come back.
                guard self.record.refreshToken == refresh else { return self.record.accessToken }
                self.record.accessToken = tokens.accessToken
                self.record.refreshToken = tokens.refreshToken ?? refresh
                self.record.expiresAt = Date().addingTimeInterval(tokens.expiresIn)
                if let scope = tokens.scope { self.record.scopes = scope }
                self.persist()
                return tokens.accessToken
            } catch let error as TokenError where error.isTerminal {
                // The session ran out, or the reader disconnected Spine in
                // ChatGPT. Anything else may pass, so the sign-in stays.
                if self.record.refreshToken == refresh { self.forget(lapsed: true) }
                return nil
            }
        }
        renewing = task
        return try await task.value
    }

    // MARK: Models

    /// The models the reader's plan offers, in OpenAI's order, checked once a
    /// day. When OpenAI can't say just now, the list from before stands; with
    /// no list from before, the reader hears why.
    func models(fresh: Bool = false) async throws -> [Model] {
        let saved = record.models ?? []
        if !fresh, !saved.isEmpty, let at = record.modelsAt, Date().timeIntervalSince(at) < 86400 {
            return saved
        }
        guard let access = try await token() else { return saved }
        let list: [Model]
        do {
            list = try await Self.fetchModels(access) { try await self.token(force: true) }
        } catch let error as ReadError where error.code != "chatgpt-signin" && !saved.isEmpty {
            log.notice("ChatGPT’s models weren’t available: \(error.message, privacy: .public)")
            return saved
        }
        record.models = list
        record.modelsAt = Date()
        persist()
        return list
    }

    func model() async throws -> Model? {
        let list = try await models()
        return list.first { $0.slug == chosenModel } ?? list.first
    }

    /// Asks OpenAI which models the plan offers. An access token can stop
    /// working before it expires, so a 401 renews it once and asks again.
    /// Turned down even then, the reader has to sign in again: that's a
    /// ReadError, as is any other answer that isn't the list.
    static func fetchModels(_ access: String, session: URLSession = .shared,
                            renew: () async throws -> String?) async throws -> [Model] {
        var access = access
        for attempt in 1...2 {
            var request = URLRequest(url: URL(string: "\(api)/models")!)
            request.setValue("Bearer \(access)", forHTTPHeaderField: "Authorization")
            let data: Data
            let response: URLResponse
            do {
                (data, response) = try await session.data(for: request)
            } catch let error as URLError where error.code == .cancelled {
                throw CancellationError()
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                throw ReadError.unreachable
            }
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if status == 401, attempt == 1 {
                guard let renewed = try await renew() else { break }
                access = renewed
                continue
            }
            let json = try? JSONSerialization.jsonObject(with: data)
            guard status == 200, let entries = (json as? [String: Any])?["models"] as? [[String: Any]] else {
                throw ReadError.explain(status: status == 200 ? nil : status, body: json)
            }
            return entries.compactMap { entry -> Model? in
                guard entry["visibility"] as? String == "list", let slug = entry["slug"] as? String, !slug.isEmpty else { return nil }
                let name = (entry["display_name"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? slug
                return Model(slug: slug, name: name)
            }
        }
        throw ReadError.signInAgain
    }

    // MARK: OpenAI's endpoints

    struct Tokens {
        let accessToken: String
        let refreshToken: String?
        let idToken: String?
        let scope: String?
        let expiresIn: TimeInterval
    }

    /// OpenAI's token endpoint turned a request down.
    nonisolated struct TokenError: LocalizedError {
        let code: String
        let status: Int
        let message: String
        var errorDescription: String? { message }

        /// OpenAI's codes for a refresh token that can never work again: the
        /// session ran out, or the reader disconnected Spine in ChatGPT. Only
        /// these sign the reader out. Anything else, even a 400 or a 401, may
        /// pass, so the sign-in stays for the next try.
        static let terminal: Set<String> = [
            "invalid_grant", "invalid_refresh_token", "token_expired", "refresh_token_expired",
            "refresh_token_invalidated", "refresh_token_reused",
        ]
        var isTerminal: Bool { Self.terminal.contains(code) }

        /// OpenAI's answer, in OAuth's shape or the API's.
        static func from(status: Int, json: [String: Any]) -> TokenError {
            let error = json["error"]
            let nested = error as? [String: Any]
            let code = (error as? String) ?? (nested?["code"] as? String) ?? (nested?["type"] as? String)
            let detail = (json["error_description"] as? String) ?? (nested?["message"] as? String) ?? code ?? "\(status)"
            return TokenError(code: code ?? "failed", status: status, message: "ChatGPT sign-in failed: \(detail)")
        }
    }

    private static func token(_ fields: [(String, String)]) async throws -> Tokens {
        var request = URLRequest(url: URL(string: "\(issuer)/api/accounts/oauth/token")!)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(form(fields + [("resource", resource)]).utf8)
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        let json = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        guard status == 200, let access = json["access_token"] as? String else {
            throw TokenError.from(status: status, json: json)
        }
        let expires = (json["expires_in"] as? NSNumber)?.doubleValue ?? 3600
        return Tokens(
            accessToken: access,
            refreshToken: json["refresh_token"] as? String,
            idToken: json["id_token"] as? String,
            scope: json["scope"] as? String,
            expiresIn: expires
        )
    }

    struct Configuration {
        let revocation: URL
        let jwks: URL?
    }

    private static var cachedConfiguration: Configuration?

    static func configuration() async throws -> Configuration {
        if let cachedConfiguration { return cachedConfiguration }
        let url = URL(string: "\(issuer)/.well-known/openid-configuration")!
        let (data, _) = try await URLSession.shared.data(from: url)
        let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
        let revocation = (json["revocation_endpoint"] as? String).flatMap(URL.init(string:)) ?? URL(string: "\(issuer)/oauth/revoke")!
        let jwks = (json["jwks_uri"] as? String).flatMap(URL.init(string:))
        let configuration = Configuration(revocation: revocation, jwks: jwks)
        cachedConfiguration = configuration
        return configuration
    }

    // MARK: Helpers

    static func random() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return Data(bytes).base64URL
    }

    static func challenge(_ verifier: String) -> String {
        Data(SHA256.hash(data: Data(verifier.utf8))).base64URL
    }

    /// Form encoding, with every reserved character escaped.
    static func form(_ fields: [(String, String)]) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return fields
            .map { "\($0.0)=\($0.1.addingPercentEncoding(withAllowedCharacters: allowed) ?? $0.1)" }
            .joined(separator: "&")
    }
}

nonisolated enum SignInError: LocalizedError {
    case cancelled
    case denied
    case plan
    case window
    /// The sign-in ended without OpenAI's answer after iOS stopped Spine's
    /// listener, as it can while the reader is in another app.
    case interrupted
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .cancelled: "You closed the ChatGPT sign-in."
        case .denied: "You didn’t allow Spine to use your ChatGPT plan."
        case .plan: ReadError.notEligible.message
        case .window: "Spine couldn’t open the ChatGPT sign-in."
        case .interrupted: "Spine stopped listening while you were away. Try again."
        case .failed(let message): message
        }
    }
}

/// Time to finish in the background, which iOS gives an app that asks before
/// the reader leaves it or the phone locks. iOS takes it back after half a
/// minute or so; lasting time is asked for again each time Spine comes back,
/// until it ends.
final class BackgroundTime {
    private let name: String
    private var id = UIBackgroundTaskIdentifier.invalid
    private var returning: NSObjectProtocol?
    private var ended = false

    init(_ name: String, lasting: Bool = false) {
        self.name = name
        begin()
        guard lasting else { return }
        returning = NotificationCenter.default.addObserver(
            forName: UIApplication.willEnterForegroundNotification, object: nil, queue: nil
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.begin() }
        }
    }

    func end() {
        ended = true
        if let returning { NotificationCenter.default.removeObserver(returning) }
        returning = nil
        release()
    }

    private func begin() {
        guard !ended, id == .invalid else { return }
        id = UIApplication.shared.beginBackgroundTask(withName: name) { [weak self] in
            MainActor.assumeIsolated { self?.release() }
        }
    }

    private func release() {
        guard id != .invalid else { return }
        UIApplication.shared.endBackgroundTask(id)
        id = .invalid
    }
}

extension Data {
    var base64URL: String {
        base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    init?(base64URL value: String) {
        var text = value.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while text.count % 4 != 0 { text += "=" }
        self.init(base64Encoded: text)
    }
}

// MARK: - The system's sign-in sheet

/// OpenAI's sign-in, in the same sheet Safari uses, so a reader already signed
/// in to ChatGPT in Safari only has to approve. OpenAI sends the result to the
/// loopback server; its answer forwards to spine-auth://, which closes the
/// sheet. If the sheet doesn't close by itself, Spine closes it.
final class WebSignIn: NSObject, ASWebAuthenticationPresentationContextProviding {
    private let anchor: ASPresentationAnchor
    private var session: ASWebAuthenticationSession?

    init(anchor: ASPresentationAnchor) {
        self.anchor = anchor
        super.init()
    }

    /// The window the sheet opens over: the key window, or a new one in the
    /// app's scene.
    static func window() -> UIWindow? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let windows = scenes.flatMap(\.windows)
        return windows.first(where: \.isKeyWindow) ?? windows.first ?? scenes.first.map { UIWindow(windowScene: $0) }
    }

    func run(url: URL, server: LoopbackServer, ephemeral: Bool) async throws -> LoopbackServer.Callback {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<LoopbackServer.Callback, Error>) in
            var finished = false
            var received: LoopbackServer.Callback?
            let finish: (Result<LoopbackServer.Callback, Error>) -> Void = { result in
                guard !finished else { return }
                finished = true
                continuation.resume(with: result)
            }
            server.onCallback = { [weak self] callback in
                received = callback
                Task { @MainActor in
                    try? await Task.sleep(for: .seconds(1.5))
                    guard !finished else { return }
                    self?.session?.cancel()
                    finish(.success(callback))
                }
            }
            let session = ASWebAuthenticationSession(url: url, callback: .customScheme("spine-auth")) { _, error in
                if let received {
                    finish(.success(received))
                } else if server.interrupted {
                    // OpenAI may have sent the reader back while Spine wasn't
                    // listening, and the sheet showed a page that can't load.
                    finish(.failure(SignInError.interrupted))
                } else if let error = error as? ASWebAuthenticationSessionError, error.code == .canceledLogin {
                    finish(.failure(SignInError.cancelled))
                } else {
                    finish(.failure(error ?? SignInError.window))
                }
            }
            session.presentationContextProvider = self
            session.prefersEphemeralWebBrowserSession = ephemeral
            self.session = session
            if !session.start() { finish(.failure(SignInError.window)) }
        }
    }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        anchor
    }
}

// MARK: - The ID token

/// Checks the ID token OpenAI's token endpoint returned: its signature against
/// OpenAI's published keys, and that it was issued for this client and this
/// sign-in.
enum IDToken {
    struct Claims {
        let subject: String?
        let email: String?
        let name: String?
    }

    static func validate(_ token: String, issuer: String, clientId: String, nonce: String) async throws -> Claims {
        let parts = token.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 3,
              let headerData = Data(base64URL: parts[0]),
              let payloadData = Data(base64URL: parts[1]),
              let header = try? JSONSerialization.jsonObject(with: headerData) as? [String: Any],
              let claims = try? JSONSerialization.jsonObject(with: payloadData) as? [String: Any] else {
            throw SignInError.failed("ChatGPT sign-in returned something Spine couldn’t read. Try again.")
        }
        let audience: [String] = (claims["aud"] as? [String]) ?? [(claims["aud"] as? String) ?? ""]
        guard claims["iss"] as? String == issuer, audience.contains(clientId), claims["nonce"] as? String == nonce else {
            throw SignInError.failed("ChatGPT sign-in returned someone else’s answer. Try again.")
        }
        if let expiry = (claims["exp"] as? NSNumber)?.doubleValue, expiry < Date().timeIntervalSince1970 - 300 {
            throw SignInError.failed("That sign-in had already expired. Try again.")
        }
        if header["alg"] as? String == "RS256", let kid = header["kid"] as? String {
            try await verify(signature: parts[2], signed: "\(parts[0]).\(parts[1])", kid: kid)
        } else if !ChatGPTAccount.isStandIn {
            // The token came straight from OpenAI's token endpoint over TLS
            // (OpenID Connect Core 3.1.3.7), so it stands without a signature
            // Spine knows how to check.
            log.notice("ID token signed with \(header["alg"] as? String ?? "?", privacy: .public); accepted on TLS")
        }
        return Claims(subject: claims["sub"] as? String, email: claims["email"] as? String, name: claims["name"] as? String)
    }

    private static func verify(signature: String, signed: String, kid: String) async throws {
        guard let jwksURL = try await ChatGPTAccount.configuration().jwks ?? URL(string: "\(ChatGPTAccount.issuer)/.well-known/jwks.json") else { return }
        let (data, _) = try await URLSession.shared.data(from: jwksURL)
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let keys = json["keys"] as? [[String: Any]],
              let jwk = keys.first(where: { $0["kid"] as? String == kid }) else {
            throw SignInError.failed("Spine couldn’t check ChatGPT’s sign-in. Try again.")
        }
        try check(signature: signature, signed: signed, jwk: jwk)
    }

    /// An RS256 signature, checked against one of OpenAI's published keys.
    static func check(signature: String, signed: String, jwk: [String: Any]) throws {
        guard let n = (jwk["n"] as? String).flatMap(Data.init(base64URL:)),
              let e = (jwk["e"] as? String).flatMap(Data.init(base64URL:)),
              let signatureData = Data(base64URL: signature) else {
            throw SignInError.failed("Spine couldn’t check ChatGPT’s sign-in. Try again.")
        }
        let der = DER.sequence([DER.integer(n), DER.integer(e)])
        let attributes: [String: Any] = [
            kSecAttrKeyType as String: kSecAttrKeyTypeRSA,
            kSecAttrKeyClass as String: kSecAttrKeyClassPublic,
            kSecAttrKeySizeInBits as String: n.count * 8,
        ]
        var error: Unmanaged<CFError>?
        guard let key = SecKeyCreateWithData(der as CFData, attributes as CFDictionary, &error),
              SecKeyVerifySignature(key, .rsaSignatureMessagePKCS1v15SHA256, Data(signed.utf8) as CFData, signatureData as CFData, &error) else {
            throw SignInError.failed("ChatGPT’s sign-in didn’t check out. Try again.")
        }
    }
}

/// Just enough DER to hand Security an RSA public key.
enum DER {
    static func length(_ count: Int) -> Data {
        if count < 0x80 { return Data([UInt8(count)]) }
        var value = count
        var bytes: [UInt8] = []
        while value > 0 {
            bytes.insert(UInt8(value & 0xff), at: 0)
            value >>= 8
        }
        return Data([0x80 | UInt8(bytes.count)] + bytes)
    }

    static func integer(_ value: Data) -> Data {
        var bytes = Data(value.drop { $0 == 0 })
        if let first = bytes.first, first & 0x80 != 0 { bytes.insert(0, at: 0) }
        if bytes.isEmpty { bytes = Data([0]) }
        return Data([0x02]) + length(bytes.count) + bytes
    }

    static func sequence(_ items: [Data]) -> Data {
        let body = items.reduce(Data(), +)
        return Data([0x30]) + length(body.count) + body
    }
}
