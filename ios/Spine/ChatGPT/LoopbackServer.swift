import Foundation
import Network

/// The address OpenAI sends the sign-in back to. Sign in with ChatGPT for
/// apps that run on the reader's own device returns to http://127.0.0.1 on a
/// port the app picks, so Spine listens there, on this phone only, for the
/// few minutes a sign-in takes. The answer it receives sends the browser on to
/// spine-auth://, which closes the sign-in sheet.
final class LoopbackServer {
    struct Callback {
        let path: String
        let items: [String: String]
    }

    let port: UInt16
    var onCallback: ((Callback) -> Void)?

    private let listener: NWListener
    private var connections: [NWConnection] = []

    private init(port: UInt16) throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: port)!)
        parameters.allowLocalEndpointReuse = true
        listener = try NWListener(using: parameters)
        self.port = port
    }

    /// Starts listening on a free port, trying a few at random.
    static func start() async throws -> LoopbackServer {
        var lastError: Error = SignInError.failed("Spine couldn’t get ready to sign in.")
        for _ in 0..<12 {
            let port = UInt16.random(in: 20000...59999)
            do {
                let server = try LoopbackServer(port: port)
                try await server.listen()
                return server
            } catch {
                lastError = error
            }
        }
        throw lastError
    }

    /// The listener's callbacks arrive on the main queue, which this hands back
    /// to the main actor.
    private final class Once {
        var continuation: CheckedContinuation<Void, Error>?
        func finish(_ result: Result<Void, Error>) {
            continuation?.resume(with: result)
            continuation = nil
        }
    }

    private func listen() async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let once = Once()
            once.continuation = continuation
            listener.stateUpdateHandler = { state in
                MainActor.assumeIsolated {
                    switch state {
                    case .ready:
                        once.finish(.success(()))
                    case .failed(let error):
                        once.finish(.failure(error))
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
    }

    func stop() {
        listener.cancel()
        for connection in connections { connection.cancel() }
        connections.removeAll()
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
