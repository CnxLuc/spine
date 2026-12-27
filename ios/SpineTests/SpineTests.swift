import Security
import SwiftUI
import Synchronization
import UIKit
import XCTest
@testable import Spine

@MainActor
final class SpineTests: XCTestCase {
    func testCanonicalAddressDropsTrackingAndFragment() {
        let url = URL(string: "https://example.com/essay?utm_source=x&b=2&a=1&fbclid=abc#part-2")!
        XCTAssertEqual(Canonical.url(url).absoluteString, "https://example.com/essay?a=1&b=2")
        XCTAssertEqual(ArticleRecord.id(for: url), ArticleRecord.id(for: URL(string: "https://example.com/essay?a=1&b=2")!))
    }

    func testLinksAreFoundInSharedText() {
        XCTAssertEqual(Links.first(in: "https://paulgraham.com/greatwork.html")?.host(), "paulgraham.com")
        XCTAssertEqual(Links.first(in: "paulgraham.com/greatwork.html")?.absoluteString, "https://paulgraham.com/greatwork.html")
        XCTAssertEqual(Links.first(in: "Read this: https://example.org/a-piece and tell me")?.host(), "example.org")
        XCTAssertNil(Links.first(in: "no link here"))
    }

    func testFormEncodingEscapesReservedCharacters() {
        let form = ChatGPTAccount.form([("scope", "openid profile"), ("redirect_uri", "http://127.0.0.1:4000/auth/callback"), ("x", "a+b&c")])
        XCTAssertEqual(form, "scope=openid%20profile&redirect_uri=http%3A%2F%2F127.0.0.1%3A4000%2Fauth%2Fcallback&x=a%2Bb%26c")
    }

    func testPKCEChallengeIsBase64URLWithoutPadding() {
        // RFC 7636, appendix B.
        XCTAssertEqual(ChatGPTAccount.challenge("dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk"), "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")
    }

    func testUsageLimitsAreExplained() {
        let limit = ReadError.explain(status: 429, body: ["error": ["code": "subscription_sharing_usage_limit_exceeded"]])
        XCTAssertEqual(limit.code, "limit")
        // The card and the reading notes show these words: which limit, and
        // when Spine reads the piece.
        XCTAssertEqual(limit.message, "You’ve reached a ChatGPT usage limit, for your plan or for Spine. Read still works. Open this piece again later and Spine will read it.")
        XCTAssertEqual(ReadError.explain(status: nil, body: ["error": ["code": "subscription_sharing_usage_limit_exceeded"]]).message, limit.message)
        let plan = ReadError.explain(status: 403, body: ["error": ["code": "subscription_sharing_user_not_eligible"]])
        XCTAssertEqual(plan.code, "chatgpt-plan")
        let signIn = ReadError.explain(status: 401, body: ["detail": "nope"])
        XCTAssertEqual(signIn.code, "chatgpt-signin")
    }

    /// OpenAI's side, for a while: try again later, not a usage limit and not
    /// a new sign-in, in the extension's words (src/chatgpt.js).
    func testAnUnavailablePlanIsATemporaryProblem() {
        for code in ["subscription_sharing_usage_unavailable", "subscription_sharing_user_unavailable"] {
            let error = ReadError.explain(status: 503, body: ["error": ["code": code]])
            XCTAssertEqual(error.code, "network", code)
            XCTAssertEqual(error.message, "Your ChatGPT plan isn’t available to Spine right now. Try again in a few minutes.", code)
        }
        XCTAssertEqual(ReadError.explain(status: 429, body: ["error": ["code": "subscription_sharing_usage_limit_exceeded"]]).code, "limit")
        XCTAssertEqual(ReadError.explain(status: 503, body: nil).code, "network")
        XCTAssertEqual(ReadError.explain(status: 401, body: nil).message, "Sign in to ChatGPT again to keep reading.")
    }

    /// The plan's own limit stays the plan's: no link to buy another. Reading
    /// and signing in say it the same way.
    func testAPlanThatCantBeUsedSaysWhichCan() {
        let plan = ReadError.explain(status: 403, body: ["error": ["code": "subscription_sharing_user_not_eligible"]])
        XCTAssertEqual(plan.message, "Spine needs ChatGPT Plus or Pro. Your ChatGPT plan can’t be used in apps like Spine.")
        XCTAssertEqual(SignInError.plan.localizedDescription, plan.message)
    }

    /// OpenAI asks apps not to repeat a request it turned down because the
    /// plan can't be used. The next read stops in Spine, and OpenAI hears
    /// nothing more until the reader signs in again.
    func testAPlanTurnedDownIsNotAskedAgain() async {
        let account = ChatGPTAccount(record: .init(clientId: "c", accessToken: "at", refreshToken: "rt", expiresAt: .distantFuture,
                                                   models: [.init(slug: "gpt-5", name: "GPT-5")], modelsAt: Date()))
        let session = Stub.session([.init(status: 403, json: ["error": ["code": "subscription_sharing_user_not_eligible"]])])
        XCTAssertFalse(account.planRefused)
        for _ in 1...2 {
            await XCTAssertReadError("chatgpt-plan") {
                _ = try await ChatGPTClient.read(kind: "notes", user: "An article", account: account, session: session) { _ in }
            }
        }
        XCTAssertTrue(account.planRefused)
        XCTAssertEqual(Stub.tokens(), ["Bearer at"], "Spine asked OpenAI the same thing again")
        // Signed out, the refusal goes with the sign-in.
        XCTAssertFalse(ChatGPTAccount(record: .init(clientId: "c", planRefused: true)).planRefused)
    }

    /// Once OpenAI has turned the plan down, the reading notes offer no
    /// reading. Before ChatGPT reads, while Spine waits and for a short piece,
    /// they show what they show for the refusal itself, with nothing to press.
    func testTheNotesOfferNoReadingOnAPlanOpenAITurnedDown() async throws {
        func account(refused: Bool) -> ChatGPTAccount {
            ChatGPTAccount(record: .init(clientId: "c", accessToken: "at", refreshToken: "rt", expiresAt: .distantFuture, planRefused: refused))
        }
        let refusal = try await notes(AIStatus(state: "error", code: "chatgpt-plan"), account(refused: true))
        for state in ["consent", "paused", "short"] {
            let refused = try await notes(AIStatus(state: state, words: 120), account(refused: true))
            XCTAssertEqual(differences(refused, refusal), 0, "The \(state) notes offer reading on a plan OpenAI turned down")
            // The pictures hold the notes: a plan that can read is offered it.
            let eligible = try await notes(AIStatus(state: state, words: 120), account(refused: false))
            XCTAssertGreaterThan(differences(eligible, refusal), 1000, "The \(state) notes weren’t drawn")
        }
    }

    /// Once OpenAI has turned the plan down, the line above the lenses offers
    /// no reading either, in any state. Where a plan that can read is offered
    /// reading or trying again, it shows what it shows for the refusal
    /// itself: the card until the reader puts it away, then a quiet line
    /// (TroubleJourney c, polish review). Just after OK on the card it shows
    /// nothing: it offered “A short piece · Read it anyway” and the “Read
    /// with ChatGPT” card, which OpenAI had already turned down (skeptic
    /// review of 3bcb500). Every other state looks as it does on any plan.
    func testTheReaderOffersNoReadingOnAPlanOpenAITurnedDown() async throws {
        func account(refused: Bool, seen: Bool = true) -> ChatGPTAccount {
            ChatGPTAccount(record: .init(clientId: "c", accessToken: "at", refreshToken: "rt", expiresAt: .distantFuture,
                                         planRefused: refused, refusalSeen: seen))
        }
        let refusal = AIStatus(state: "error", code: "chatgpt-plan")
        let card = try await status(refusal, account(refused: true, seen: false))
        let quiet = try await status(refusal, account(refused: true))
        let nothing = try await status(AIStatus(), account(refused: true))
        XCTAssertGreaterThan(differences(card, nothing), 1000, "The plan’s card wasn’t drawn")
        XCTAssertGreaterThan(differences(quiet, nothing), 300, "The quiet line wasn’t drawn")
        let offers = [AIStatus(state: "consent", words: 120), AIStatus(state: "short", words: 120),
                      AIStatus(state: "error", message: "ChatGPT couldn’t be reached. Check your connection and try again.", code: "network")]
        for ai in offers {
            // The pictures hold the line: a plan that can read is offered it.
            let offered = try await status(ai, account(refused: false))
            XCTAssertGreaterThan(differences(offered, nothing), 300, "The \(ai.state) line wasn’t drawn")
            let unseen = try await status(ai, account(refused: true, seen: false))
            XCTAssertEqual(differences(unseen, card), 0, "The \(ai.state) line offers reading on a plan OpenAI turned down")
            let seen = try await status(ai, account(refused: true))
            XCTAssertEqual(differences(seen, quiet), 0, "The \(ai.state) line offers reading on a plan OpenAI turned down (card put away before)")
            let afterOK = try await status(ai, account(refused: true), dismissed: "chatgpt-plan")
            XCTAssertEqual(differences(afterOK, nothing), 0, "The \(ai.state) line offers reading on a plan OpenAI turned down, just after OK")
        }
        // ChatGPT reading or bridging twinkles, so two pictures of it differ
        // a little; an offer to read would differ by far more.
        let others = [AIStatus(), AIStatus(state: "reading", progress: 0.3), AIStatus(state: "bridging", progress: 0.5),
                      AIStatus(state: "ready"), AIStatus(state: "paused"), AIStatus(state: "no-key"), AIStatus(state: "error", code: "limit")]
        for ai in others {
            for dismissed in [nil, "chatgpt-plan"] {
                let refused = try await status(ai, account(refused: true), dismissed: dismissed)
                let eligible = try await status(ai, account(refused: false), dismissed: dismissed)
                XCTAssertLessThan(differences(refused, eligible), ai.working ? 200 : 1, "The \(ai.state) line changes on a plan OpenAI turned down (put away: \(dismissed ?? "none"))")
            }
        }
    }

    /// Once OpenAI has turned the plan down, Settings' switches for sending
    /// articles to ChatGPT read off and can't be changed, whatever they were:
    /// Spine sends nothing on that plan (TroubleJourney c, 8B68E137).
    func testSettingsSendNothingOnAPlanOpenAITurnedDown() async throws {
        // Keep both switches and the disclosure in the picture regardless of
        // screen height, paste availability or the library's pairing state.
        func settings(consent: Bool, refused: Bool) async throws -> CGImage {
            let account = ChatGPTAccount(record: .init(clientId: "c", accessToken: "at", refreshToken: "rt", expiresAt: .distantFuture,
                                                       planRefused: refused))
            return try await picture(Form {
                ReadingSettingsSection(consent: .constant(consent))
            }.environment(account))
        }
        let on = try await settings(consent: true, refused: true)
        let off = try await settings(consent: false, refused: true)
        XCTAssertEqual(differences(on, off), 0, "Settings offers to send articles on a plan OpenAI turned down")
        // The pictures hold the switches: on a plan that can read, they change.
        let eligibleOn = try await settings(consent: true, refused: false)
        let eligibleOff = try await settings(consent: false, refused: false)
        XCTAssertGreaterThan(differences(eligibleOn, eligibleOff), 300, "The switches weren’t drawn")
    }

    /// A preview read as far as it goes looks read in the library, not like
    /// one never opened: it had no bar and no word of it (LibraryJourney run
    /// 1, 932F02ED, F1482D78).
    func testAPreviewReadAsFarAsItGoesLooksRead() async throws {
        var record = ArticleRecord.placeholder(for: URL(string: "https://www.lemonde.fr/economie/article/data-centers")!, title: "Data centers")
        record.state = .ready
        record.words = 238
        record.preview = true
        record.openedAt = Date()
        let unread = try await picture(ArticleRow(record: record).padding(22))
        record.read(to: 1)
        let read = try await picture(ArticleRow(record: record).padding(22))
        XCTAssertGreaterThan(differences(read, unread), 300, "A preview read as far as it goes looks as if it was never read")
    }

    /// VoiceOver reads no picture in the line above the lenses, only its
    /// words. It read the sign-in card's sparkles as “Sparkle”, the error
    /// card's mark as “Error” and the spark beside “ChatGPT is reading” as
    /// “sparkle” (skeptic review of 3bcb500).
    func testTheLineAboveTheLensesReadsNoPicture() async throws {
        let signedOut = ChatGPTAccount(record: .init())
        let signedIn = ChatGPTAccount(record: .init(clientId: "c", accessToken: "at", refreshToken: "rt", expiresAt: .distantFuture))
        let network = "ChatGPT couldn’t be reached. Check your connection and try again."
        let lines: [(AIStatus, ChatGPTAccount, String)] = [
            (AIStatus(state: "no-key"), signedOut, "Let ChatGPT read this with you"),
            (AIStatus(state: "error", message: network, code: "network"), signedIn, network),
            (AIStatus(state: "reading", progress: 0.3), signedIn, "ChatGPT is reading"),
        ]
        for (ai, account, words) in lines {
            let read = try await spoken(ReaderStatus(ai: ai, signingIn: false, onSignIn: {}, onRead: { _ in }, onConsent: {}, onLater: {})
                .environment(account))
            XCTAssertTrue(read.contains { $0.label == words }, "VoiceOver can’t reach the \(ai.state) line’s words: \(read)")
            XCTAssertEqual(read.filter(\.picture).map(\.label), [], "VoiceOver reads a picture in the \(ai.state) line")
        }
    }

    /// While the appearance sheet is up, VoiceOver reaches neither the lenses
    /// nor the line above them, which the sheet covers, and with the sheet
    /// down it reads them, still without the spark. A UI test can't check
    /// this: XCUITest lists hidden buttons too (run 48105469427).
    func testWhatTheAppearanceSheetCoversIsOutOfVoiceOversReach() async throws {
        let account = ChatGPTAccount(record: .init(clientId: "c", accessToken: "at", refreshToken: "rt", expiresAt: .distantFuture))
        let lenses = ["Read", "Skim", "Supercut", "Outline"]
        for covered in [false, true] {
            // The foot of the reader, as ReaderView hides it under the sheet.
            let read = try await spoken(VStack {
                Spacer()
                ReaderStatus(ai: AIStatus(state: "reading", progress: 0.3), signingIn: false, onSignIn: {}, onRead: { _ in }, onConsent: {}, onLater: {})
                LensBar(lens: .read, info: [:], onSelect: { _ in }, onUnavailable: { _ in }, onXray: { _ in })
            }
            .hiddenUnderSheet(covered)
            .environment(account))
            if covered {
                XCTAssertEqual(read.map(\.label), [], "VoiceOver reaches what the appearance sheet covers")
            } else {
                XCTAssertEqual(read.map(\.label).filter(lenses.contains), lenses, "VoiceOver can’t reach the lenses")
                XCTAssertTrue(read.contains { $0.label == "ChatGPT is reading" }, "VoiceOver can’t reach the line above the lenses: \(read)")
                XCTAssertEqual(read.filter(\.picture).map(\.label), [], "With the sheet down, VoiceOver reads a picture above the lenses")
            }
        }
    }

    /// What VoiceOver reaches in a view filling a window, in order: each
    /// element's label, and whether it's a picture.
    private func spoken(_ view: some View) async throws -> [(label: String, picture: Bool)] {
        XCTAssertTrue(Self.accessibility, "Accessibility couldn’t be turned on in the unit tests")
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
        window.rootViewController = UIHostingController(rootView: view.environment(ReaderSettings.shared).environment(ReadingSpeedStore.shared))
        window.isHidden = false
        defer { window.isHidden = true }
        try await Task.sleep(for: .milliseconds(300))
        var found: [(label: String, picture: Bool)] = []
        func walk(_ object: NSObject, top: Bool) {
            if !top, object.isAccessibilityElement {
                found.append((object.accessibilityLabel ?? "", object.accessibilityTraits.contains(.image)))
                return
            }
            var children = object.accessibilityElements as? [NSObject] ?? []
            let count = object.accessibilityElementCount()
            if children.isEmpty, count != NSNotFound, count > 0 {
                children = (0..<count).compactMap { object.accessibilityElement(at: $0) as? NSObject }
            }
            if children.isEmpty, let view = object as? UIView { children = view.subviews }
            for child in children { walk(child, top: false) }
        }
        walk(try XCTUnwrap(window.rootViewController?.view), top: true)
        return found
    }

    /// Turns accessibility on in this process, as VoiceOver or a UI test
    /// does: until something asks for it, SwiftUI builds no accessibility
    /// tree, and every view read as empty here (run 48097287828).
    private static let accessibility: Bool = {
        let path = "/usr/lib/libAccessibility.dylib"
        let root = ProcessInfo.processInfo.environment["IPHONE_SIMULATOR_ROOT"] ?? ""
        guard let library = dlopen(path, RTLD_NOW) ?? dlopen(root + path, RTLD_NOW) else { return false }
        var turnedOn = false
        for name in ["_AXSSetAutomationEnabled", "_AXSApplicationAccessibilitySetEnabled"] {
            guard let set = dlsym(library, name) else { continue }
            unsafeBitCast(set, to: (@convention(c) (Int32) -> Void).self)(1)
            turnedOn = true
        }
        return turnedOn
    }()

    /// The line above the lenses, at the foot of a window, with the card
    /// the reader put away, if any.
    private func status(_ ai: AIStatus, _ account: ChatGPTAccount, dismissed: String? = nil) async throws -> CGImage {
        try await picture(VStack {
            Spacer()
            ReaderStatus(ai: ai, signingIn: false, onSignIn: {}, onRead: { _ in }, onConsent: {}, onLater: {}, dismissedFor: dismissed)
                .padding(16)
        }
        .environment(account))
    }

    /// The reading notes as the phone draws them, filling a window.
    private func notes(_ ai: AIStatus, _ account: ChatGPTAccount) async throws -> CGImage {
        try await picture(NotesSheet(ai: ai, lens: .read, onSignIn: {}, onRead: { _ in }, onConsent: {}, onStop: {}, onToggleAll: {})
            .environment(account))
    }

    /// A view as the phone draws it, filling a window.
    private func picture(_ view: some View) async throws -> CGImage {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
        window.rootViewController = UIHostingController(rootView: view.environment(ReaderSettings.shared).environment(ReadingSpeedStore.shared))
        window.isHidden = false
        defer { window.isHidden = true }
        try await Task.sleep(for: .milliseconds(300))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let picture = UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
            _ = window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        return try XCTUnwrap(picture.cgImage)
    }

    /// How many pixels of two pictures differ clearly. Drawing the same view
    /// twice can change a few pixels by a level or so, which doesn't count.
    private func differences(_ a: CGImage, _ b: CGImage) -> Int {
        guard a.width == b.width, a.height == b.height else { return .max }
        func pixels(_ image: CGImage) -> [UInt8] {
            var data = [UInt8](repeating: 0, count: image.width * image.height * 4)
            data.withUnsafeMutableBytes { buffer in
                let context = CGContext(data: buffer.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8,
                                        bytesPerRow: image.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
                context?.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            }
            return data
        }
        let first = pixels(a), second = pixels(b)
        var count = 0
        for i in stride(from: 0, to: first.count, by: 4)
        where (0..<4).contains(where: { abs(Int(first[i + $0]) - Int(second[i + $0])) > 32 }) {
            count += 1
        }
        return count
    }

    /// A failed sign-in shows OpenAI's reason, not "The operation couldn't be
    /// completed (TokenError error 1)".
    func testTokenErrorsSayWhatWentWrong() {
        let oauth = ChatGPTAccount.TokenError.from(status: 400, json: ["error": "invalid_grant", "error_description": "The code has expired."])
        XCTAssertEqual(oauth.code, "invalid_grant")
        XCTAssertEqual((oauth as Error).localizedDescription, "ChatGPT sign-in failed: The code has expired.")
        let api = ChatGPTAccount.TokenError.from(status: 401, json: ["error": ["code": "refresh_token_reused", "message": "Already used."]])
        XCTAssertEqual(api.code, "refresh_token_reused")
        XCTAssertEqual(api.localizedDescription, "ChatGPT sign-in failed: Already used.")
        let bare = ChatGPTAccount.TokenError.from(status: 502, json: [:])
        XCTAssertEqual(bare.code, "failed")
        XCTAssertEqual(bare.localizedDescription, "ChatGPT sign-in failed: 502")
        XCTAssertEqual(SignInError.interrupted.localizedDescription, "Spine stopped listening while you were away. Try again.")
    }

    /// Only OpenAI's codes for a refresh token that can never work again sign
    /// the reader out; any other 400 or 401 keeps the sign-in.
    func testOnlyTerminalRefreshErrorsSignOut() {
        for code in ["invalid_grant", "invalid_refresh_token", "token_expired", "refresh_token_expired",
                     "refresh_token_invalidated", "refresh_token_reused"] {
            XCTAssertTrue(ChatGPTAccount.TokenError.from(status: 400, json: ["error": code]).isTerminal, code)
        }
        XCTAssertFalse(ChatGPTAccount.TokenError.from(status: 400, json: ["error": "invalid_request"]).isTerminal)
        XCTAssertFalse(ChatGPTAccount.TokenError.from(status: 401, json: ["error": "invalid_client"]).isTerminal)
        XCTAssertFalse(ChatGPTAccount.TokenError.from(status: 401, json: [:]).isTerminal)
        XCTAssertFalse(ChatGPTAccount.TokenError.from(status: 500, json: ["error": "server_error"]).isTerminal)
    }

    /// The device shows in ChatGPT's settings apart from the browser extension.
    func testThePhoneRegistersAsSpineForIPhone() {
        XCTAssertEqual(ChatGPTAccount.appName, UIDevice.current.userInterfaceIdiom == .pad ? "Spine for iPad" : "Spine for iPhone")
    }

    // MARK: ChatGPT's models, against a stand-in

    /// A 401 renews the access token once and asks again with the new one.
    func testModelsRenewOnceAfterA401() async throws {
        let session = Stub.session([
            .init(status: 401, json: ["detail": "expired"]),
            .init(status: 200, json: ["models": [
                ["slug": "gpt-5", "display_name": "GPT-5", "visibility": "list"],
                ["slug": "hidden", "visibility": "hide"],
            ]]),
        ])
        var renewals = 0
        let models = try await ChatGPTAccount.fetchModels("old", session: session) {
            renewals += 1
            return "new"
        }
        XCTAssertEqual(models.map(\.slug), ["gpt-5"])
        XCTAssertEqual(models.first?.name, "GPT-5")
        XCTAssertEqual(renewals, 1)
        XCTAssertEqual(Stub.tokens(), ["Bearer old", "Bearer new"])
    }

    /// Turned down even once renewed, the reader is asked to sign in again,
    /// not told ChatGPT offered no model.
    func testModelsAskToSignInAgainWhenTurnedDownTwice() async {
        let session = Stub.session([.init(status: 401, json: [:]), .init(status: 401, json: [:])])
        var renewals = 0
        await XCTAssertReadError("chatgpt-signin") {
            _ = try await ChatGPTAccount.fetchModels("old", session: session) {
                renewals += 1
                return "new"
            }
        }
        XCTAssertEqual(renewals, 1)
    }

    /// Renewing found the sign-in over: sign in again.
    func testModelsAskToSignInAgainWhenRenewalEndsTheSignIn() async {
        let session = Stub.session([.init(status: 401, json: [:])])
        await XCTAssertReadError("chatgpt-signin") {
            _ = try await ChatGPTAccount.fetchModels("old", session: session) { nil }
        }
        XCTAssertEqual(Stub.tokens().count, 1)
    }

    /// Other answers say what happened, in the same words as reading does.
    func testModelsExplainOtherFailures() async {
        let ineligible = Stub.session([.init(status: 403, json: ["error": ["code": "subscription_sharing_user_not_eligible"]])])
        await XCTAssertReadError("chatgpt-plan") {
            _ = try await ChatGPTAccount.fetchModels("old", session: ineligible) { "new" }
        }
        let unavailable = Stub.session([.init(status: 503, json: ["error": ["code": "subscription_sharing_usage_unavailable"]])])
        await XCTAssertReadError("network") {
            _ = try await ChatGPTAccount.fetchModels("old", session: unavailable) { "new" }
        }
    }

    // MARK: The sign-in's listener

    /// Back from another app, Spine listens again on the same port, so the
    /// address OpenAI was given still reaches it.
    func testTheSignInListenerComesBackOnTheSamePort() async throws {
        let server = try await LoopbackServer.start()
        defer { server.stop() }
        var codes: [String] = []
        server.onCallback = { codes.append($0.items["code"] ?? "") }
        let first = try await Self.callBack(server.port, code: "first")
        XCTAssertEqual(first, 302)

        NotificationCenter.default.post(name: UIApplication.willEnterForegroundNotification, object: nil)
        let relistening = try XCTUnwrap(server.relistening)
        await relistening.value
        XCTAssertFalse(server.interrupted)

        let second = try await Self.callBack(server.port, code: "second")
        XCTAssertEqual(second, 302)
        XCTAssertEqual(codes, ["first", "second"])

        server.stop()
        NotificationCenter.default.post(name: UIApplication.willEnterForegroundNotification, object: nil)
        XCTAssertNil(server.relistening)
    }

    /// What OpenAI's redirect does: a GET to the callback, not following
    /// Spine's answer on to spine-auth://.
    private static func callBack(_ port: UInt16, code: String) async throws -> Int {
        let url = URL(string: "http://127.0.0.1:\(port)/auth/callback?state=s&code=\(code)")!
        let (_, response) = try await URLSession.shared.data(from: url, delegate: NoRedirects())
        return (response as? HTTPURLResponse)?.statusCode ?? 0
    }

    private func XCTAssertReadError(_ code: String, file: StaticString = #filePath, line: UInt = #line,
                                    _ body: () async throws -> Void) async {
        do {
            try await body()
            XCTFail("No error; expected \(code)", file: file, line: line)
        } catch let error as ReadError {
            XCTAssertEqual(error.code, code, error.message, file: file, line: line)
        } catch {
            XCTFail("Expected a ReadError \(code), got \(error)", file: file, line: line)
        }
    }

    func testPagesDecodeInTheirDeclaredEncoding() {
        let latin = "<meta charset=\"iso-8859-1\"><p>Café</p>".data(using: .isoLatin1)!
        XCTAssertTrue(Fetcher.decode(latin, encoding: nil).contains("Café"))
        XCTAssertTrue(Fetcher.decode(Data("<p>Naïve</p>".utf8), encoding: "utf-8").contains("Naïve"))
    }

    /// At iOS's usual text size the reader keeps its sizes, 14 to 30, and
    /// starts at 19. At each accessibility size it starts larger, as the
    /// phone's body text does, and Larger text still has room.
    func testReadingSizesFollowThePhonesTextSize() {
        let usual = UITraitCollection(preferredContentSizeCategory: .large)
        XCTAssertEqual(ReaderSettings.sizes(for: usual), 14...30)
        XCTAssertEqual(ReaderSettings.defaultSize(for: usual), 19)

        let largest = UITraitCollection(preferredContentSizeCategory: .accessibilityExtraExtraExtraLarge)
        XCTAssertGreaterThanOrEqual(ReaderSettings.defaultSize(for: largest), 53)

        let accessibility: [UIContentSizeCategory] = [
            .accessibilityMedium, .accessibilityLarge, .accessibilityExtraLarge,
            .accessibilityExtraExtraLarge, .accessibilityExtraExtraExtraLarge,
        ]
        for category in accessibility {
            let traits = UITraitCollection(preferredContentSizeCategory: category)
            let start = ReaderSettings.defaultSize(for: traits)
            // iOS scales sizes by its own curve, not one factor, so at the
            // smallest accessibility size the text starts at 29.
            XCTAssertGreaterThan(start, 19, category.rawValue)
            XCTAssertLessThan(start, ReaderSettings.sizes(for: traits).upperBound, "Larger text has no room at \(category.rawValue)")
        }
    }

    /// VoiceOver says “1 minute”, not “1 minutes”.
    func testOneMinuteIsSpokenInTheSingular() {
        XCTAssertEqual(Minutes.spoken(1), "1 minute")
        XCTAssertEqual(Minutes.spoken(0), "0 minutes")
        XCTAssertEqual(Minutes.spoken(15), "15 minutes")
    }

    /// Once OpenAI has turned the plan down, VoiceOver says why Skim,
    /// Supercut and Outline have no time, not “Not available yet”, which
    /// waits for something that won't come (TroubleJourney c, log 1085).
    func testALensSaysItNeedsAnotherPlanOnceOpenAITurnedItDown() {
        let none = LensInfo(unavailable: true)
        XCTAssertEqual(LensBar.spoken(none, planRefused: true), "Needs ChatGPT Plus or Pro")
        XCTAssertEqual(LensBar.spoken(none, planRefused: false), "Not available yet")
        XCTAssertEqual(LensBar.spoken(LensInfo(waiting: true), planRefused: false), "Getting ready")
        // Notes saved before still give their times.
        XCTAssertEqual(LensBar.spoken(LensInfo(minutes: 4), planRefused: true), "4 minutes")
    }

    /// The DER Spine builds from a JWK must be the key Security itself writes.
    func testRSAKeysFromJWKMatchSecurity() throws {
        let attributes: [String: Any] = [kSecAttrKeyType as String: kSecAttrKeyTypeRSA, kSecAttrKeySizeInBits as String: 2048]
        var error: Unmanaged<CFError>?
        let privateKey = try XCTUnwrap(SecKeyCreateRandomKey(attributes as CFDictionary, &error))
        let publicKey = try XCTUnwrap(SecKeyCopyPublicKey(privateKey))
        let der = try XCTUnwrap(SecKeyCopyExternalRepresentation(publicKey, &error) as Data?)
        let (modulus, exponent) = try XCTUnwrap(Self.split(der))
        XCTAssertEqual(DER.sequence([DER.integer(modulus), DER.integer(exponent)]), der)
    }

    /// A signed ID token checks out against its key, and a changed one doesn't.
    func testIDTokenSignaturesAreChecked() throws {
        let attributes: [String: Any] = [kSecAttrKeyType as String: kSecAttrKeyTypeRSA, kSecAttrKeySizeInBits as String: 2048]
        var error: Unmanaged<CFError>?
        let privateKey = try XCTUnwrap(SecKeyCreateRandomKey(attributes as CFDictionary, &error))
        let der = try XCTUnwrap(SecKeyCopyExternalRepresentation(try XCTUnwrap(SecKeyCopyPublicKey(privateKey)), &error) as Data?)
        let (modulus, exponent) = try XCTUnwrap(Self.split(der))
        let jwk: [String: Any] = ["kty": "RSA", "alg": "RS256", "kid": "k1", "n": modulus.base64URL, "e": exponent.base64URL]
        let signed = "\(Data(#"{"alg":"RS256","kid":"k1"}"#.utf8).base64URL).\(Data(#"{"iss":"https://auth.openai.com"}"#.utf8).base64URL)"
        let signature = try XCTUnwrap(SecKeyCreateSignature(privateKey, .rsaSignatureMessagePKCS1v15SHA256, Data(signed.utf8) as CFData, &error) as Data?)
        XCTAssertNoThrow(try IDToken.check(signature: signature.base64URL, signed: signed, jwk: jwk))
        XCTAssertThrowsError(try IDToken.check(signature: signature.base64URL, signed: signed + "x", jwk: jwk))
    }

    /// The modulus and exponent of a PKCS #1 RSA public key.
    private static func split(_ der: Data) -> (Data, Data)? {
        var bytes = [UInt8](der)[...]
        func length() -> Int {
            let first = Int(bytes.removeFirst())
            if first < 0x80 { return first }
            var value = 0
            for _ in 0..<(first & 0x7f) { value = value << 8 | Int(bytes.removeFirst()) }
            return value
        }
        guard bytes.removeFirst() == 0x30 else { return nil }
        _ = length()
        guard bytes.removeFirst() == 0x02 else { return nil }
        let modulusLength = length()
        let modulus = Data(bytes.prefix(modulusLength))
        bytes = bytes.dropFirst(modulusLength)
        guard bytes.removeFirst() == 0x02 else { return nil }
        let exponentLength = length()
        let exponent = Data(bytes.prefix(exponentLength))
        return (modulus, exponent)
    }

    /// Every theme's button fills and labels must stay well above WCAG AA contrast
    /// so dark mode never falls back to white text on light-gray or pale-tint pills.
    func testButtonPalettesKeepStrongContrastInEveryTheme() {
        func luminance(_ hex: UInt32) -> Double {
            func channel(_ shift: UInt32) -> Double {
                let srgb = Double((hex >> shift) & 0xff) / 255.0
                return srgb <= 0.03928 ? srgb / 12.92 : pow((srgb + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * channel(16) + 0.7152 * channel(8) + 0.0722 * channel(0)
        }
        func contrast(_ a: UInt32, _ b: UInt32) -> Double {
            let l1 = luminance(a), l2 = luminance(b)
            return (max(l1, l2) + 0.05) / (min(l1, l2) + 0.05)
        }
        for theme in Theme.allCases {
            let p = theme.palette
            XCTAssertGreaterThanOrEqual(
                contrast(p.inkHex, p.bgHex), 10.0,
                "\(theme.label) primary button contrast is too low"
            )
            XCTAssertGreaterThanOrEqual(
                contrast(p.secondaryFillHex, p.inkHex), 9.0,
                "\(theme.label) secondary button contrast is too low"
            )
            XCTAssertGreaterThanOrEqual(
                contrast(p.solidAccentHex, 0xffffff), 6.0,
                "\(theme.label) solidAccent (PasteButton / swipe action) white-label contrast is too low"
            )
        }
    }

    func testReaderFontsAreLimitedToTwoTypefaces() {
        XCTAssertEqual(ReaderFont.allCases, [.newsreader, .sans])
        XCTAssertNil(ReaderFont(rawValue: "charter"))
    }
}

/// A stand-in for OpenAI's API: answers each request with the next reply, and
/// keeps the tokens it was sent. Nothing leaves the simulator.
final class Stub: URLProtocol {
    struct Reply: Sendable {
        let status: Int
        var type = "application/json"
        let body: Data

        init(status: Int, json: [String: Any]) {
            self.status = status
            body = (try? JSONSerialization.data(withJSONObject: json)) ?? Data()
        }

        init(status: Int, type: String, body: Data) {
            self.status = status
            self.type = type
            self.body = body
        }
    }

    private static let replies = Mutex<[Reply]>([])
    private static let seen = Mutex<[String]>([])
    private static let asked = Mutex<[String]>([])
    private static let sent = Mutex<[Data]>([])

    static func session(_ replies: [Reply]) -> URLSession {
        self.replies.withLock { $0 = replies }
        seen.withLock { $0 = [] }
        asked.withLock { $0 = [] }
        sent.withLock { $0 = [] }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [Stub.self]
        return URLSession(configuration: configuration)
    }

    /// The Authorization header of each request, in order.
    static func tokens() -> [String] {
        seen.withLock { $0 }
    }

    /// The method and address of each request, in order: "GET /api/share?id=x".
    static func requests() -> [String] {
        asked.withLock { $0 }
    }

    /// What each request sent, in order: nothing for a GET.
    static func bodies() -> [Data] {
        sent.withLock { $0 }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        // A URLProtocol gets a body as a stream, whatever it was set as.
        var body = Data()
        if let stream = request.httpBodyStream {
            stream.open()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while case let count = stream.read(&buffer, maxLength: buffer.count), count > 0 { body.append(contentsOf: buffer[..<count]) }
            stream.close()
        }
        Self.sent.withLock { [body] in $0.append(body) }
        Self.seen.withLock { $0.append(request.value(forHTTPHeaderField: "Authorization") ?? "") }
        let address = [request.url?.path(), request.url?.query()].compactMap { $0 }.joined(separator: "?")
        Self.asked.withLock { $0.append("\(request.httpMethod ?? "GET") \(address)") }
        let reply = Self.replies.withLock { $0.isEmpty ? Reply(status: 599, json: [:]) : $0.removeFirst() }
        let response = HTTPURLResponse(url: request.url!, statusCode: reply.status, httpVersion: "HTTP/1.1",
                                       headerFields: ["Content-Type": reply.type])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: reply.body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

/// Keeps a redirect's own answer instead of following it. The completion
/// handler, not the async form, which crashes Swift 6.3.3's SILGen.
final class NoRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
