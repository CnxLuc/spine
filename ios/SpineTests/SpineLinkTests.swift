import CryptoKit
import DeviceCheck
import XCTest
@testable import Spine

/// Spine links: making one, keeping it up to date, stopping it, and opening
/// one somebody sent.
@MainActor
final class SpineLinkTests: XCTestCase {
    private let device = "a-device-in-tests.its-signature"
    private let address = URL(string: "https://example.com/essays/on-links")!
    private var folder: URL!
    private var library: Library!
    private var session: URLSession!
    private var attest: ((Data) async throws -> Data)!
    private var signature: String?

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        library = Library(folder: folder)
        session = SpineLink.session
        attest = ShareDevice.attest
        signature = ReaderSettings.shared.shareName
        ReaderSettings.shared.shareName = nil
        UserDefaults.standard.set(device, forKey: "SpineShareDevice")
    }

    override func tearDown() async throws {
        SpineLink.session = session
        ShareDevice.attest = attest
        ReaderSettings.shared.shareName = signature
        UserDefaults.standard.removeObject(forKey: "SpineShareDevice")
        try? FileManager.default.removeItem(at: folder)
    }

    // MARK: Addresses

    func testOnlyTheShareServersPagesAreSpineLinks() {
        XCTAssertEqual(SpineLink.id(in: SpineLink.url("FCGTHJCc")), "FCGTHJCc")
        XCTAssertEqual(SpineLink.id(in: URL(string: "https://READ-with-spine.vercel.app/FCGTHJCc?x=1#top")!), "FCGTHJCc")
        for other in ["https://example.com/FCGTHJCc", "https://read-with-spine.vercel.app/", "https://read-with-spine.vercel.app/app/",
                      "https://read-with-spine.vercel.app/FCGTHJC", "https://read-with-spine.vercel.app/reader/FCGTHJCc",
                      "https://read-with-spine.vercel.app:444/FCGTHJCc", "https://read-with-spine.vercel.app.example.com/FCGTHJCc"] {
            XCTAssertNil(SpineLink.id(in: URL(string: other)!), other)
        }
    }

    /// Tapped in Messages, a link comes as itself; from its own page, inside
    /// spine://open. Either one holds the welcome screens back.
    func testALinkIsKnownHoweverItOpensTheApp() {
        let link = SpineLink.url("FCGTHJCc")
        for opened in [link, SpineDeepLink.article(inboxID: nil, url: link).url] {
            XCTAssertTrue(Arrival.isSpineLink(opened), opened.absoluteString)
            XCTAssertEqual(Arrival.destination(opened), .article(inboxID: nil, url: link))
        }
        for other in [address, SpineDeepLink.article(inboxID: "a", url: address).url, SpineDeepLink.inbox.url, SpineDeepLink.book(inboxID: UUID()).url] {
            XCTAssertFalse(Arrival.isSpineLink(other), other.absoluteString)
        }
    }

    // MARK: This device

    /// No account and no pairing. With the first link, Apple vouches for this
    /// copy of Spine and the server signs for it, and that does for good.
    func testTheFirstLinkSetsThisDeviceUp() async throws {
        let id = try save()
        let vouched = vouch()
        SpineLink.session = Stub.session([.init(status: 200, json: ["signature": "signed"]), made("AAAAAAAA", 201), .init(status: 200, json: [:])])
        _ = try await library.spineLink(id, from: "Luc")
        _ = try await library.spineLink(id, from: "Luc")
        XCTAssertEqual(Stub.requests(), ["POST /api/device", "POST /api/share", "GET /api/share?id=AAAAAAAA"])
        // What the server reads (register in share/lib/device.js), and what
        // it holds Apple's word to.
        let asked = try XCTUnwrap(JSONSerialization.jsonObject(with: Stub.bodies()[0]) as? [String: String])
        let name = try XCTUnwrap(asked["id"])
        XCTAssertNotNil(name.wholeMatch(of: /[A-Za-z0-9_-]{43}/), name)
        XCTAssertEqual(asked, ["id": name, "attestation": Data("Apple’s word".utf8).base64EncodedString()])
        XCTAssertEqual(vouched.hashes, [Data(SHA256.hash(data: Data("spine-share-v1/\(name)".utf8)))])
        XCTAssertEqual(Stub.tokens(), ["", "Bearer \(name).signed", "Bearer \(name).signed"])
        // The next time Spine opens, it's the same device, and can stop the link.
        SpineLink.session = Stub.session([.init(status: 200, json: [:])])
        try await Library(folder: folder).stopSharing(id)
        XCTAssertEqual(Stub.tokens(), ["Bearer \(name).signed"])
        XCTAssertEqual(vouched.hashes.count, 1)
    }

    /// The server's key changed, so its old signature is worth nothing. A new
    /// one goes with the same id, or the device would lose its links.
    func testATurnedDownDeviceIsSignedForAgain() async throws {
        let id = try save()
        let vouched = vouch()
        let refusal = Stub.Reply(status: 401, json: [:])
        SpineLink.session = Stub.session([.init(status: 200, json: ["signature": "old"]), made("AAAAAAAA", 201),
                                          refusal, .init(status: 200, json: ["signature": "new"]), .init(status: 200, json: [:])])
        _ = try await library.spineLink(id, from: "Luc")
        try await library.stopSharing(id)
        XCTAssertEqual(Stub.requests().suffix(3), ["DELETE /api/share?id=AAAAAAAA", "POST /api/device", "DELETE /api/share?id=AAAAAAAA"])
        XCTAssertNil(library.links[id])
        XCTAssertEqual(Set(vouched.hashes).count, 1, "The device changed its id")
        XCTAssertTrue(Stub.tokens().last?.hasSuffix(".new") == true)
        // Turned down again, it says so instead of going round and round.
        SpineLink.session = Stub.session([refusal, .init(status: 200, json: ["signature": "newer"]), refusal])
        do {
            _ = try await library.spineLink(id, from: "Luc")
            XCTFail("Made a link the server refused")
        } catch SpineLinkError.unknownDevice {}
        XCTAssertEqual(Stub.requests().count, 3)
    }

    /// Without Apple's word nothing is sent, and trying again asks the same.
    func testNoLinkIsMadeWithoutApplesWord() async throws {
        let id = try save()
        let vouched = vouch(failing: 1)
        SpineLink.session = Stub.session([.init(status: 200, json: ["signature": "signed"]), made("AAAAAAAA", 201)])
        do {
            _ = try await library.spineLink(id, from: "Luc")
            XCTFail("Made a link without Apple’s word")
        } catch SpineLinkError.refused {}
        XCTAssertEqual(Stub.requests(), [])
        XCTAssertNil(library.links[id])
        _ = try await library.spineLink(id, from: "Luc")
        XCTAssertEqual(vouched.hashes.count, 2)
        XCTAssertEqual(Set(vouched.hashes).count, 1)

        // The server's own reason, when it takes Apple's word for something else.
        let other = Library(folder: folder.appendingPathComponent("other"))
        let another = try save(in: other)
        SpineLink.session = Stub.session([.init(status: 403, json: ["error": "Not Spine."])])
        do {
            _ = try await other.spineLink(another, from: "Luc")
            XCTFail("Made a link the server refused")
        } catch SpineLinkError.refused(let reason) {
            XCTAssertEqual(reason, "Not Spine.")
        }
        XCTAssertEqual(Stub.requests(), ["POST /api/device"])
    }

    /// The simulator has no App Attest, which is as far as a test can ask.
    func testADeviceAppleCantVouchForSaysSo() async throws {
        try XCTSkipIf(DCAppAttestService.shared.isSupported)
        UserDefaults.standard.removeObject(forKey: "SpineShareDevice")
        SpineLink.session = Stub.session([])
        do {
            _ = try await library.spineLink(try save(), from: "Luc")
            XCTFail("Made a link without Apple’s word")
        } catch SpineLinkError.refused(let reason) {
            XCTAssertEqual(reason, "Apple can’t confirm this copy of Spine, so it can’t make links or turn on sync.")
        }
    }

    // MARK: Turning on sync

    /// Nobody needs a computer or a code to start a library. The code is this
    /// device's to keep: the server only ever sees a digest of its secret.
    func testAnyDeviceCanStartALibrary() async throws {
        let vouched = vouch()
        SpineLink.session = Stub.session([.init(status: 200, json: ["signature": "signed"]), .init(status: 200, json: ["signature": "library"]),
                                          .init(status: 200, json: ["signature": "library"])])
        let code = try await library.newPairingCode()
        let parts = code.split(separator: ".").map(String.init)
        XCTAssertEqual(parts.count, 3)
        XCTAssertEqual(parts.first, "spine1")
        XCTAssertEqual(parts.last, "library")
        XCTAssertNotNil(parts[1].wholeMatch(of: /[A-Za-z0-9_-]{43}/))
        let base64 = parts[1].replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/") + "="
        let secret = try XCTUnwrap(Data(base64Encoded: base64))
        XCTAssertEqual(secret.count, 32)
        XCTAssertEqual(Stub.requests(), ["POST /api/device", "POST /api/sync?create=\(Data(SHA256.hash(data: secret)).base64URL)"])
        XCTAssertTrue(Stub.tokens().last?.hasSuffix(".signed") == true)
        XCTAssertFalse(Stub.requests().joined().contains(parts[1]), "The server was sent the secret")
        // Another is another library, and Apple isn't asked again.
        let another = try await library.newPairingCode()
        XCTAssertNotEqual(another, code)
        XCTAssertEqual(vouched.hashes.count, 1)
    }

    func testSyncStaysOffWhenTheServerSaysNo() async throws {
        var kept: Data?
        let sync = LibrarySync(vault: .init(read: { kept }, write: { kept = $0; return true }, delete: { kept = nil }))
        let library = self.library!
        SpineLink.session = Stub.session([.init(status: 429, json: ["error": "Try again tomorrow."])])
        await sync.turnOn { try await library.newPairingCode() }
        XCTAssertEqual(sync.status, "Try again tomorrow.")
        SpineLink.session = unreachable()
        await sync.turnOn { try await library.newPairingCode() }
        XCTAssertEqual(sync.status, SpineLinkError.unreachable.errorDescription)
        XCTAssertFalse(sync.connected)
        XCTAssertFalse(sync.busy)
        XCTAssertFalse(sync.turningOn)
        XCTAssertNil(kept)
    }

    // MARK: Making links

    func testALinkCarriesTheArticleAndItsNotesAndNothingPrivate() throws {
        let id = try save(gift: "?utm_source=x&accessToken=secret-token")
        try library.saveHighlights(id, [["text": "A private highlight", "note": "Only mine"]])
        library.savePosition(id, n: 3, ratio: 0.4)
        let share = try XCTUnwrap(library.share(id, from: "Luc"))
        let article = try XCTUnwrap(share["article"] as? [String: Any])
        let meta = try XCTUnwrap(article["meta"] as? [String: Any])
        XCTAssertEqual(share["v"] as? Int, 1)
        XCTAssertEqual(share["from"] as? String, "Luc")
        XCTAssertEqual(share["fingerprint"] as? String, "f1")
        XCTAssertEqual(article["blocks"] as? [String], ["<p>One. Two.</p>"])
        XCTAssertEqual(meta["title"] as? String, "On links")
        XCTAssertEqual((share["notes"] as? [String: Any])?["keySentences"] as? [String], ["s1"])
        XCTAssertEqual(share["asked"] as? [String], ["r1", "r2"])
        XCTAssertEqual((share["bridges"] as? [String: String]), ["r1": "And so."])
        XCTAssertEqual((share["by"] as? [String: Any])?["model"] as? String, "gpt-6.1")
        let text = String(decoding: try JSONSerialization.data(withJSONObject: share), as: UTF8.self)
        for hidden in ["private", "Only mine", "0.4", "utm_source"] { XCTAssertFalse(text.contains(hidden), hidden) }
    }

    func testAPieceWithoutNotesIsSharedAsItIs() throws {
        let id = try save(notes: false)
        let share = try XCTUnwrap(library.share(id, from: ""))
        XCTAssertNil(share["notes"])
        XCTAssertNil(share["asked"])
        XCTAssertEqual(share["fingerprint"] as? String, "")
    }

    /// One link per article: shared again it's the same one, changed notes
    /// change what it shows, and only a deleted link is replaced.
    func testAnArticleKeepsItsLink() async throws {
        let id = try save()
        SpineLink.session = Stub.session([made("AAAAAAAA", 201), .init(status: 200, json: ["id": "AAAAAAAA"]), made("AAAAAAAA"),
                                          .init(status: 404, json: ["error": "gone"]), made("BBBBBBBB", 201)])
        let first = try await library.spineLink(id, from: "Luc")
        XCTAssertEqual(first, SpineLink.url("AAAAAAAA"))
        let again = try await library.spineLink(id, from: "Luc")
        XCTAssertEqual(again, first)
        library.saveNotes(id, notes(keys: ["s1", "s2"]), supercut: nil, outline: nil)
        let changed = try await library.spineLink(id, from: "Luc")
        XCTAssertEqual(changed, first)
        let renamed = try await library.spineLink(id, from: "L.")
        XCTAssertEqual(renamed, SpineLink.url("BBBBBBBB"))
        XCTAssertEqual(Stub.requests(), ["POST /api/share", "GET /api/share?id=AAAAAAAA", "PUT /api/share?id=AAAAAAAA",
                                         "PUT /api/share?id=AAAAAAAA", "POST /api/share"])
        XCTAssertEqual(Set(Stub.tokens()), ["Bearer \(device)"])
        // Kept for the next launch, and apart from the article.
        library.remove(id)
        XCTAssertEqual(Library(folder: folder).links[id]?.id, "BBBBBBBB")
    }

    /// Offline, a link already made can still be sent; a changed one can't.
    func testALinkAlreadyMadeIsSharedWithoutAConnection() async throws {
        let id = try save()
        SpineLink.session = Stub.session([made("AAAAAAAA", 201)])
        let link = try await library.spineLink(id, from: "Luc")
        SpineLink.session = unreachable()
        let offline = try await library.spineLink(id, from: "Luc")
        XCTAssertEqual(offline, link)
        do {
            _ = try await library.spineLink(id, from: "Somebody else")
            XCTFail("Said an old link shows the new name")
        } catch SpineLinkError.unreachable {}
    }

    func testStoppingALinkForgetsItEvenIfItsGone() async throws {
        let id = try save()
        for status in [200, 404] {
            SpineLink.session = Stub.session([made("AAAAAAAA", 201), .init(status: status, json: [:])])
            _ = try await library.spineLink(id, from: "Luc")
            try await library.stopSharing(id)
            XCTAssertNil(library.links[id])
            XCTAssertEqual(Stub.requests().last, "DELETE /api/share?id=AAAAAAAA")
        }
        // Refused, the link stays, so stopping it can be tried again.
        SpineLink.session = Stub.session([made("AAAAAAAA", 201), .init(status: 500, json: [:])])
        _ = try await library.spineLink(id, from: "Luc")
        do {
            try await library.stopSharing(id)
            XCTFail("Said a link was deleted that wasn’t")
        } catch SpineLinkError.refused {}
        XCTAssertEqual(library.links[id]?.id, "AAAAAAAA")
    }

    /// One this device has no say over goes on working, so it's never said to
    /// be deleted. Sharing the article makes one of this device's own.
    func testALinkMadeElsewhereIsntSaidToBeDeleted() async throws {
        let id = try save()
        let refusal = Stub.Reply(status: 403, json: ["error": "Made somewhere else."])
        SpineLink.session = Stub.session([made("AAAAAAAA", 201), refusal, refusal, made("BBBBBBBB", 201)])
        _ = try await library.spineLink(id, from: "Luc")
        do {
            try await library.stopSharing(id)
            XCTFail("Said a link was deleted that wasn’t")
        } catch {
            XCTAssertEqual(error.localizedDescription, "Made somewhere else.")
        }
        XCTAssertEqual(library.links[id]?.id, "AAAAAAAA")
        let link = try await library.spineLink(id, from: "Luc")
        XCTAssertEqual(link, SpineLink.url("BBBBBBBB"))
    }

    // MARK: Opening links

    /// The whole way round: what one phone shares, another opens with the same
    /// notes, under the article's own address, with nothing left to ask.
    func testALinkBringsTheArticleWithItsNotes() async throws {
        let sent = try XCTUnwrap(library.share(try save(), from: "Luc"))
        let other = Library(folder: folder.appendingPathComponent("other"))
        SpineLink.session = Stub.session([try page(sent)])
        let waiting = other.add(url: SpineLink.url("AAAAAAAA"))
        XCTAssertEqual(waiting.title, "A shared article")
        XCTAssertEqual(waiting.site, "Spine")
        let record = try await settled(waiting.id, in: other)
        XCTAssertEqual(record.id, ArticleRecord.id(for: address))
        XCTAssertNil(other.record(waiting.id), "The link stayed in the library beside its article")
        XCTAssertEqual(record.state, .ready)
        XCTAssertEqual(record.title, "On links")
        XCTAssertEqual(record.sharedBy, "Luc")
        XCTAssertTrue(record.hasNotes)
        XCTAssertEqual(other.content(record.id)?.json["synced"] as? Bool, true, "The reader wouldn’t clean what a link carries")
        let notes = try XCTUnwrap(other.notes(record.id) as? [String: Any])
        XCTAssertEqual(notes["fingerprint"] as? String, "f1")
        XCTAssertEqual(notes["asked"] as? [String], ["r1", "r2"])
        XCTAssertEqual((notes["notes"] as? [String: Any])?["keySentences"] as? [String], ["s1"])
        // Tapped again in Messages, it opens what's here.
        XCTAssertEqual(other.add(url: SpineLink.url("AAAAAAAA")).id, record.id)
        XCTAssertEqual(Stub.requests(), ["GET /AAAAAAAA"])
        // And it's still there, name and all, the next time Spine opens.
        other.saveNow()
        XCTAssertEqual(Library(folder: folder.appendingPathComponent("other")).record(record.id)?.sharedBy, "Luc")
    }

    /// Her own notes, highlights and place outlast a link to the same article.
    func testAPieceSheHasKeepsWhatSheDidWithIt() async throws {
        let id = try save()
        try library.saveHighlights(id, [["text": "Mine"]])
        library.savePosition(id, n: 2, ratio: 0.5)
        var sent = try XCTUnwrap(library.share(id, from: "Luc"))
        sent["notes"] = ["keySentences": ["s2"]]
        SpineLink.session = Stub.session([try page(sent)])
        let record = try await settled(library.add(url: SpineLink.url("AAAAAAAA")).id, in: library)
        XCTAssertEqual(record.id, id)
        XCTAssertEqual(((library.notes(id) as? [String: Any])?["notes"] as? [String: Any])?["keySentences"] as? [String], ["s1"])
        XCTAssertEqual(library.highlights(id).first?["text"] as? String, "Mine")
        XCTAssertEqual(library.position(id)?["n"] as? Int, 2)
        XCTAssertEqual(record.progress, 0.5)
        XCTAssertEqual(record.sharedBy, "Luc")
    }

    /// One she hasn't had read gets the notes, and keeps her place.
    func testAPieceWithoutNotesGetsTheLinks() async throws {
        let sent = try XCTUnwrap(library.share(try save(), from: "Luc"))
        let other = Library(folder: folder.appendingPathComponent("other"))
        let id = try save(notes: false, in: other)
        other.savePosition(id, n: 2, ratio: 0.5)
        SpineLink.session = Stub.session([try page(sent)])
        let record = try await settled(other.add(url: SpineLink.url("AAAAAAAA")).id, in: other)
        XCTAssertEqual(record.id, id)
        XCTAssertTrue(record.hasNotes)
        XCTAssertEqual(record.progress, 0.5)
        XCTAssertEqual(other.position(id)?["n"] as? Int, 2)
    }

    func testAPreviewInALinkDoesntReplaceTheWholePiece() async throws {
        let id = try save(notes: false)
        var sent = try XCTUnwrap(library.share(id, from: "Luc"))
        sent["article"] = ["meta": ["title": "On links", "url": address.absoluteString, "preview": true], "blocks": ["<p>One.</p>"], "words": 1]
        SpineLink.session = Stub.session([try page(sent)])
        let record = try await settled(library.add(url: SpineLink.url("AAAAAAAA")).id, in: library)
        XCTAssertFalse(record.isPreview)
        XCTAssertEqual(library.content(id)?.json["html"] as? String, "<p>One. Two.</p>")
    }

    /// Opened where it was made, a link doesn't say who sent it.
    func testMyOwnLinkDoesntSayItsFromMe() async throws {
        let sent = try XCTUnwrap(library.share(try save(), from: "Luc"))
        let other = Library(folder: folder.appendingPathComponent("other"))
        ReaderSettings.shared.shareName = "Luc"
        SpineLink.session = Stub.session([try page(sent)])
        let record = try await settled(other.add(url: SpineLink.url("AAAAAAAA")).id, in: other)
        XCTAssertNil(record.sharedBy)
        XCTAssertEqual(record.link, "AAAAAAAA")
    }

    func testALinkThatStoppedWorkingSaysSo() async throws {
        SpineLink.session = Stub.session([.init(status: 404, type: "text/html", body: Data("<p>Gone</p>".utf8))])
        let gone = try await settled(library.add(url: SpineLink.url("AAAAAAAA")).id, in: library)
        XCTAssertEqual(gone.state, .failed)
        XCTAssertEqual(gone.failure, SpineLinkError.gone.errorDescription)
        XCTAssertEqual(gone.failureKind, .unreadable)
        // A share of a later kind: the app is what's out of date.
        SpineLink.session = Stub.session([try page(["v": 2])])
        let newer = try await settled(library.add(url: SpineLink.url("BBBBBBBB")).id, in: library)
        XCTAssertEqual(newer.failure, "This link needs a newer Spine. Update it in TestFlight, then try again.")
    }

    /// Deleted while it was on its way, it doesn't come back.
    func testALinkDeletedOnItsWayStaysDeleted() async throws {
        let sent = try XCTUnwrap(library.share(try save(), from: "Luc"))
        let other = Library(folder: folder.appendingPathComponent("other"))
        let before = other.articles.map(\.id)
        SpineLink.session = Stub.session([try page(sent)])
        let waiting = other.add(url: SpineLink.url("AAAAAAAA"))
        other.remove(waiting.id)
        for _ in 0..<100 where !other.working.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(other.articles.map(\.id), before)
    }

    // MARK: Helpers

    /// What Apple is asked, as a device that isn't set up yet.
    @MainActor
    private final class Vouched {
        var hashes: [Data] = []
    }

    /// Answers for Apple, after failing as many times as told.
    private func vouch(failing failures: Int = 0) -> Vouched {
        UserDefaults.standard.removeObject(forKey: "SpineShareDevice")
        let vouched = Vouched()
        ShareDevice.attest = { hash in
            vouched.hashes.append(hash)
            if vouched.hashes.count <= failures { throw SpineLinkError.refused("Apple is away.") }
            return Data("Apple’s word".utf8)
        }
        return vouched
    }

    /// Saves the test article, with notes unless told otherwise, and returns its id.
    private func save(gift: String = "", notes withNotes: Bool = true, in library: Library? = nil) throws -> String {
        let library = library ?? self.library!
        let url = URL(string: address.absoluteString + gift)!
        let content = ArticleContent(json: ["html": "<p>One. Two.</p>", "words": 2, "minutes": 1,
                                            "meta": ["title": "On links", "url": url.absoluteString, "siteName": "Example"]])
        let id = library.addCaptured(url: url, html: "", content: content).id
        if withNotes { library.saveNotes(id, notes(keys: ["s1"]), supercut: 1, outline: 1) }
        return id
    }

    private func notes(keys: [String]) -> [String: Any] {
        ["v": 1, "fingerprint": "f1", "notes": ["keySentences": keys], "bridges": ["r1": "And so."], "asked": ["r1", "r2"],
         "model": "gpt-6.1", "engine": "chatgpt", "createdAt": 1_766_000_000_000]
    }

    private func made(_ id: String, _ status: Int = 200) -> Stub.Reply {
        .init(status: status, json: ["id": id, "url": SpineLink.url(id).absoluteString])
    }

    /// A shared page as the server writes it (share/lib/page.js).
    private func page(_ share: [String: Any]) throws -> Stub.Reply {
        let json = String(decoding: try JSONSerialization.data(withJSONObject: share), as: UTF8.self)
            .replacingOccurrences(of: "<", with: "\\u003c")
        return .init(status: 200, type: "text/html", body: Data("""
            <!doctype html><title>On links</title><main></main>
            <script id="spine-share" type="application/json">\(json)</script><script type="module" src="/reader/main.js"></script>
            """.utf8))
    }

    /// A session whose every request fails, as with no connection.
    private func unreachable() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [NoConnection.self]
        return URLSession(configuration: configuration)
    }

    private func settled(_ id: String, in library: Library) async throws -> ArticleRecord {
        for _ in 0..<250 {
            if library.working.isEmpty, let record = library.record(library.home(id)), record.state != .finding { return record }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw NeverSettled()
    }

    private struct NeverSettled: Error {}
}

private final class NoConnection: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() { client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet)) }
    override func stopLoading() {}
}
