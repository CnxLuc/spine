import Foundation
import Network
import UIKit

/// The address OpenAI sends the sign-in back to. Sign in with ChatGPT for
/// apps that run on the reader's own device returns to http://127.0.0.1 on a
/// port the app picks, so Spine listens there, on this phone only, for the
/// few minutes a sign-in takes. The answer it receives sends the browser on to
/// spine-auth://, which closes the sign-in sheet.
///
/// iOS can take the listening socket back while Spine waits in the background,
/// as the reader fetches the code OpenAI emails or the phone locks. So Spine
/// listens again, on the same port, when the listener fails and whenever Spine
/// comes back to the foreground. The address OpenAI holds keeps working.
final class LoopbackServer {
    struct Callback {
        let path: String
        let items: [String: String]
    }

    let port: UInt16
    var onCallback: ((Callback) -> Void)?
    /// The listener stopped working at some point, as it can while Spine is
    /// in the background.
    private(set) var interrupted = false
    /// Listening again, while that's under way.
    private(set) var relistening: Task<Void, Never>?

    private var listener: NWListener?
    private var connections: [NWConnection] = []
    private var returning: NSObjectProtocol?
    private var stopped = false

    private init(port: UInt16) {
        self.port = port
    }

    /// Starts listening on a free port, trying a few at random.
    static func start() async throws -> LoopbackServer {
        var lastError: Error = SignInError.failed("Spine couldn’t get ready to sign in.")
        for _ in 0..<12 {
            let server = LoopbackServer(port: UInt16.random(in: 20000...59999))
            do {
                try await server.listen()
                server.watchForeground()
                return server
            } catch {
                server.stop()
                lastError = error
            }
        }
        throw lastError
    }

    func stop() {
        stopped = true
        if let returning { NotificationCenter.default.removeObserver(returning) }
        returning = nil
        relistening?.cancel()
        listener?.cancel()
        listener = nil
        for connection in connections { connection.cancel() }
        connections.removeAll()
    }

    /// Listens again on the same port, once the listener before has let go of it.
    func listenAgain() {
        guard !stopped, relistening == nil else { return }
        let old = listener
        listener = nil
        old?.cancel()
        relistening = Task {
            defer { relistening = nil }
            for _ in 0..<10 {
                try? await Task.sleep(for: .milliseconds(150))
                guard !stopped else { return }
                do {
                    try await listen()
                    return
                } catch {
                    log.notice("Spine couldn’t listen for the sign-in again yet: \(error.localizedDescription, privacy: .public)")
                }
            }
            interrupted = true
        }
    }

    /// The listener's callbacks arrive on the main queue, which this hands back
    /// to the main actor.
    private final class Once {
        var continuation: CheckedContinuation<Void, Error>?
        var waiting: Bool { continuation != nil }
        func finish(_ result: Result<Void, Error>) {
            continuation?.resume(with: result)
            continuation = nil
        }
    }

    /// Listens on the port, and returns once the listener is ready. From then
    /// on, a listener that fails is replaced.
    private func listen() async throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: port)!)
        parameters.allowLocalEndpointReuse = true
        let listener = try NWListener(using: parameters)
        self.listener = listener
        do {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                let once = Once()
                once.continuation = continuation
                listener.stateUpdateHandler = { [weak self, weak listener] state in
                    MainActor.assumeIsolated {
                        switch state {
                        case .ready:
                            once.finish(.success(()))
                        case .failed(let error):
                            if once.waiting {
                                once.finish(.failure(error))
                            } else if let self, let listener {
                                self.lost(listener, error)
                            }
                        case .cancelled:
                            once.finish(.failure(SignInError.failed("Spine stopped getting ready to sign in.")))
                        default:
                            break
                        }
                    }
                }
                listener.newConnectionHandler = { [weak self] connection in
                    MainActor.assumeIsolated { self?.accept(connection) }
                }
                listener.start(queue: .main)
            }
        } catch {
            listener.cancel()
            if self.listener === listener { self.listener = nil }
            throw error
        }
    }

    private func lost(_ lost: NWListener, _ error: NWError) {
        guard lost === listener, !stopped else { return }
        log.notice("Spine stopped listening for the sign-in: \(error.localizedDescription, privacy: .public)")
        interrupted = true
        listenAgain()
    }

    /// Coming back from another app, or to an unlocked phone, the socket may
    /// be gone without the listener saying so.
    private func watchForeground() {
        returning = NotificationCenter.default.addObserver(
            forName: UIApplication.willEnterForegroundNotification, object: nil, queue: nil
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.listenAgain() }
        }
    }

    private func accept(_ connection: NWConnection) {
        connections.append(connection)
        connection.start(queue: .main)
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, _, _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let request = data.map { String(decoding: $0, as: UTF8.self) } ?? ""
                self.respond(to: request, on: connection)
            }
        }
    }

    private func respond(to request: String, on connection: NWConnection) {
        let line = request.split(separator: "\r\n", maxSplits: 1).first.map(String.init) ?? ""
        let parts = line.split(separator: " ")
        guard parts.count >= 2, parts[0] == "GET",
              let components = URLComponents(string: "http://127.0.0.1\(parts[1])") else {
            send("HTTP/1.1 400 Bad Request\r\nContent-Length: 0\r\nConnection: close\r\n\r\n", on: connection)
            return
        }
        guard components.path == "/auth/callback" else {
            send("HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n", on: connection)
            return
        }
        var items: [String: String] = [:]
        for item in components.queryItems ?? [] { items[item.name] = item.value ?? "" }
        onCallback?(Callback(path: components.path, items: items))
        let page = """
        <!doctype html><meta name="viewport" content="width=device-width"><title>Spine</title>
        <body style="font:17px -apple-system,system-ui;background:#f0eee6;color:#1f1e1d;display:grid;place-items:center;height:90vh;margin:0">
        <p>Back to Spine…</p><script>location.replace('spine-auth://signed-in')</script></body>
        """
        let body = Data(page.utf8)
        let head = "HTTP/1.1 302 Found\r\nLocation: spine-auth://signed-in\r\nContent-Type: text/html; charset=utf-8\r\nCache-Control: no-store\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n"
        send(head, body: body, on: connection)
    }

    private func send(_ head: String, body: Data = Data(), on connection: NWConnection) {
        connection.send(content: Data(head.utf8) + body, completion: .contentProcessed { _ in
            connection.cancel()
        })
    }
}
