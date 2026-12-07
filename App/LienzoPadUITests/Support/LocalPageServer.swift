import Foundation
import Network

/// A one-page HTTP server on 127.0.0.1, run by the UI test runner for the Safari share-sheet test
/// (CA14). The simulator shares the Mac's network stack, so Safari loads the page from the runner
/// and the test needs no internet access. Every request (the page, a favicon, the extension's
/// metadata fetch) gets the same small HTML page.
final class LocalPageServer: @unchecked Sendable {
    struct StartError: Error, CustomStringConvertible {
        let description: String
    }

    let title: String
    let path: String
    private let listener: NWListener
    private let queue = DispatchQueue(label: "dev.lienzo.uitests.page-server")
    private(set) var port: UInt16 = 0

    init(title: String, path: String = "/articulo") throws {
        self.title = title
        self.path = path
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
    }

    deinit { listener.cancel() }

    /// The page's address (valid after `start()`).
    var url: URL { URL(string: "http://127.0.0.1:\(port)\(path)")! }

    /// Starts listening on a free port and waits until the listener is ready.
    func start(timeout: TimeInterval = 10) throws {
        let ready = DispatchSemaphore(value: 0)
        let failure = Locked<String?>(nil)
        listener.stateUpdateHandler = { state in
            switch state {
            case .ready:
                ready.signal()
            case .failed(let error):
                failure.set("\(error)")
                ready.signal()
            default:
                break
            }
        }
        listener.newConnectionHandler = { [weak self] connection in self?.serve(connection) }
        listener.start(queue: queue)
        guard ready.wait(timeout: .now() + timeout) == .success else {
            throw StartError(description: "the local page server did not start within \(Int(timeout)) s")
        }
        if let message = failure.get() { throw StartError(description: "the local page server failed: \(message)") }
        guard let port = listener.port?.rawValue, port != 0 else {
            throw StartError(description: "the local page server has no port")
        }
        self.port = port
    }

    func stop() {
        listener.cancel()
    }

    // MARK: Connections

    private func serve(_ connection: NWConnection) {
        connection.start(queue: queue)
        receiveRequest(on: connection, buffer: Data())
    }

    /// Reads until the end of the request headers, then answers and closes the connection.
    private func receiveRequest(on connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, isComplete, error in
            guard let self else { return connection.cancel() }
            var buffer = buffer
            if let data { buffer.append(data) }
            if buffer.range(of: Data("\r\n\r\n".utf8)) != nil {
                let head = buffer.starts(with: Data("HEAD ".utf8))
                self.respond(on: connection, includeBody: !head)
            } else if isComplete || error != nil || buffer.count > 64 * 1024 {
                connection.cancel()
            } else {
                self.receiveRequest(on: connection, buffer: buffer)
            }
        }
    }

    private func respond(on connection: NWConnection, includeBody: Bool) {
        let body = Data("""
        <!doctype html>
        <html lang="es">
        <head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <title>\(title)</title>
        <meta property="og:title" content="\(title)">
        </head>
        <body><h1>\(title)</h1><p>Página local de las pruebas de Lienzo.</p></body>
        </html>
        """.utf8)
        let head = "HTTP/1.1 200 OK\r\n"
            + "Content-Type: text/html; charset=utf-8\r\n"
            + "Content-Length: \(body.count)\r\n"
            + "Cache-Control: no-store\r\n"
            + "Connection: close\r\n\r\n"
        let response = Data(head.utf8) + (includeBody ? body : Data())
        connection.send(content: response, completion: .contentProcessed { _ in connection.cancel() })
    }
}

/// A value shared between the listener's queue and the waiting test thread.
private final class Locked<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value

    init(_ value: Value) { self.value = value }

    func get() -> Value {
        lock.lock(); defer { lock.unlock() }
        return value
    }

    func set(_ newValue: Value) {
        lock.lock(); defer { lock.unlock() }
        value = newValue
    }
}
