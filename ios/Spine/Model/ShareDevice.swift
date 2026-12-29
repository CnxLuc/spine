import CryptoKit
import DeviceCheck
import Foundation

/// This copy of Spine, as the share server knows it: a random id and the
/// server's signature for it, which it shows with every link it makes, updates
/// or deletes. The server signs once Apple's App Attest has vouched that a
/// genuine copy of Spine asks (share/lib/device.js), so nobody needs an account
/// or a pairing code to share, and nothing says whose iPhone it is. The same
/// word lets it start a library to sync.
///
/// It's kept in a file beside the links it made, so that whatever brings those
/// to a new iPhone brings the means to stop them.
final class ShareDevice {
    private struct Pass: Codable {
        let id: String
        let signature: String
    }

    private let file: URL
    private var pass: Pass?
    /// Before the server has signed for it, so that trying again asks the same.
    private lazy var id = pass?.id ?? Data((0..<32).map { _ in UInt8.random(in: 0...255) }).base64URL

    init(file: URL) {
        self.file = file
        pass = (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(Pass.self, from: $0) }
    }

    /// What a request shows the server, asked for with the first link. When the
    /// server no longer takes it, as after its key changes, a renewed one has
    /// the same id, and with it the same links.
    func credential(renewed: Bool = false) async throws -> String {
        #if DEBUG
        if let test = UserDefaults.standard.string(forKey: "SpineShareDevice") { return test }
        #endif
        if let pass, !renewed { return "\(pass.id).\(pass.signature)" }
        let attestation = try await Self.attest(Data(SHA256.hash(data: Data("spine-share-v1/\(id)".utf8))))
        let made = Pass(id: id, signature: try await SpineLink.register(id, attestation))
        pass = made
        if let data = try? JSONEncoder().encode(made) {
            try? data.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        }
        return "\(made.id).\(made.signature)"
    }

    // MARK: Apple

    /// Apple's word that a genuine copy of Spine asks about this hash. Tests
    /// answer for Apple: App Attest isn't in the simulator.
    static var attest: (Data) async throws -> Data = askApple

    /// A key Apple couldn't be reached about, which it wants tried again.
    private static var untried: String?

    private static func askApple(_ hash: Data) async throws -> Data {
        let service = DCAppAttestService.shared
        guard service.isSupported else {
            throw SpineLinkError.refused("Apple can’t confirm this copy of Spine, so it can’t make links or turn on sync.")
        }
        do {
            let key = if let untried { untried } else { try await service.generateKey() }
            untried = key
            let attestation = try await service.attestKey(key, clientDataHash: hash)
            untried = nil
            return attestation
        } catch DCError.serverUnavailable {
            throw SpineLinkError.refused("Spine couldn’t reach Apple to confirm this copy. Check your connection and try again.")
        } catch {
            // Any other key is as good, so the next try makes one.
            untried = nil
            log.error("App Attest failed: \(error)")
            throw SpineLinkError.refused("Apple couldn’t confirm this copy of Spine (error \((error as NSError).code)). Try again.")
        }
    }
}
