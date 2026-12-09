import Foundation
import Network

public struct HTTPRequest {
    public let method: String
    public let path: String
    /// Header names are lowercased.
    public let headers: [String: String]
    public let body: Data

    public init(method: String, path: String, headers: [String: String] = [:], body: Data = Data()) {
        self.method = method
        self.path = path
        self.headers = headers
        self.body = body
    }
}

public enum StreamStep {
    case frame(Data, next: TimeInterval)
    case wait(TimeInterval)
    case end
}

public enum Reply {
    case json(status: Int, Data)
    /// `cutAt`: send only that many body bytes (Content-Length still says the full size), then close.
    case bytes(status: Int, contentType: String, Data, cutAt: Int?)
    case stream(boundary: String, next: () -> StreamStep)
    /// Never answer.
    case hang
}

public struct Outcome {
    public var reply: Reply
    public var delay: TimeInterval = 0
    public var command: String? = nil
    public var flag: String? = nil

    public init(reply: Reply, delay: TimeInterval = 0, command: String? = nil, flag: String? = nil) {
        self.reply = reply
        self.delay = delay
        self.command = command
        self.flag = flag
    }
}

public struct LogEntry: Identifiable {
    public let id = UUID()
    public let date: Date
    public let method: String
    public let path: String
    public let command: String?
    public let requestBody: String
    public let status: Int?
    public let responseBody: String
    public let durationMs: Int
    public let flag: String?
}

public enum HTTPServerError: Error, CustomStringConvertible {
    case startTimeout
    public var description: String { "Server did not start within 5 seconds" }
}

/// Minimal HTTP/1.1 server: one request per connection, `Connection: close`.
public final class HTTPServer {
    private final class Conn {
        let connection: NWConnection
        let queue = DispatchQueue(label: "mocktheta.http.conn")
        var buffer = Data()
        var closed = false
        init(_ c: NWConnection) { connection = c }
    }

    private let port: UInt16
    private let handler: (HTTPRequest) -> Outcome
    private let onLog: (LogEntry) -> Void
    private let queue = DispatchQueue(label: "mocktheta.http.listener")
    private let lock = NSLock()
    private var listener: NWListener?
    private var listenerGone: DispatchSemaphore?
    private var conns: [ObjectIdentifier: Conn] = [:]
    public private(set) var boundPort: UInt16?

    public init(port: UInt16, handler: @escaping (HTTPRequest) -> Outcome, onLog: @escaping (LogEntry) -> Void = { _ in }) {
        self.port = port
        self.handler = handler
        self.onLog = onLog
    }

    public var isListening: Bool { lock.withLock { listener != nil } }

    public func start() throws {
        if isListening { return }
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        let l = try NWListener(using: params, on: port == 0 ? .any : NWEndpoint.Port(rawValue: port)!)
        let sem = DispatchSemaphore(value: 0)
        let failure = LockedBox<Error?>(nil)
        let signalled = LockedBox(false)
        let gone = DispatchSemaphore(value: 0)
        l.stateUpdateHandler = { state in
            func once() { if !signalled.swap(true) { sem.signal() } }
            switch state {
            case .ready: once()
            case .failed(let e), .waiting(let e): failure.set(e); once()
            case .cancelled: gone.signal()
            default: break
            }
        }
        l.newConnectionHandler = { [weak self] c in self?.accept(c) }
        l.start(queue: queue)
        if sem.wait(timeout: .now() + 5) == .timedOut { l.cancel(); throw HTTPServerError.startTimeout }
        if let e = failure.get() { l.cancel(); throw e }
        lock.withLock {
            listener = l
            listenerGone = gone
            boundPort = l.port?.rawValue
        }
    }

    /// Stops listening and drops every open connection (like a camera switching off).
    /// Returns once the port is released, so `start()` can follow immediately.
    public func stop() {
        let (l, gone, open) = lock.withLock { () -> (NWListener?, DispatchSemaphore?, [Conn]) in
            defer { listener = nil; listenerGone = nil; conns = [:] }
            return (listener, listenerGone, Array(conns.values))
        }
        for c in open { c.queue.async { c.closed = true; c.connection.cancel() } }
        l?.cancel()
        _ = gone?.wait(timeout: .now() + 2)
    }

    // MARK: - Connections

    private func accept(_ c: NWConnection) {
        let conn = Conn(c)
        let key = ObjectIdentifier(c)
        lock.withLock { conns[key] = conn }
        c.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed, .cancelled:
                conn.closed = true
                if case .failed = state { c.cancel() }
                self?.lock.withLock { _ = self?.conns.removeValue(forKey: key) }
            default: break
            }
        }
        c.start(queue: conn.queue)
        readRequest(conn)
    }

    private func readRequest(_ conn: Conn) {
        conn.connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, complete, error in
            guard let self else { return }
            if let data { conn.buffer.append(data) }
            if let request = Self.parse(conn.buffer) {
                self.watchForClose(conn)
                self.serve(conn, request)
            } else if complete || error != nil {
                conn.connection.cancel()
            } else {
                self.readRequest(conn)
            }
        }
    }

    /// Notices the client going away (e.g. the app stopping live view) so streams stop.
    private func watchForClose(_ conn: Conn) {
        conn.connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] _, _, complete, error in
            if complete || error != nil {
                conn.closed = true
                conn.connection.cancel()
            } else {
                self?.watchForClose(conn)
            }
        }
    }

    static func parse(_ buffer: Data) -> HTTPRequest? {
        guard let headEnd = buffer.range(of: Data("\r\n\r\n".utf8)) else { return nil }
        let head = String(decoding: buffer[buffer.startIndex..<headEnd.lowerBound], as: UTF8.self)
        var lines = head.components(separatedBy: "\r\n")
        let requestLine = lines.removeFirst().split(separator: " ")
        guard requestLine.count >= 2 else { return nil }
        var headers: [String: String] = [:]
        for line in lines {
            guard let colon = line.firstIndex(of: ":") else { continue }
            headers[line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()] =
                line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        let length = Int(headers["content-length"] ?? "0") ?? 0
        let bodyStart = headEnd.upperBound
        guard buffer.distance(from: bodyStart, to: buffer.endIndex) >= length else { return nil }
        let body = buffer[bodyStart..<buffer.index(bodyStart, offsetBy: length)]
        let target = String(requestLine[1])
        let path = String(target.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false).first ?? "")
        return HTTPRequest(method: String(requestLine[0]), path: path, headers: headers, body: Data(body))
    }

    private func serve(_ conn: Conn, _ request: HTTPRequest) {
        let started = Date()
        let outcome = handler(request)
        let write: () -> Void = { [weak self] in self?.write(conn, request, outcome, started) }
        if outcome.delay > 0 {
            conn.queue.asyncAfter(deadline: .now() + outcome.delay, execute: write)
        } else {
            write()
        }
    }

    private func write(_ conn: Conn, _ request: HTTPRequest, _ outcome: Outcome, _ started: Date) {
        guard !conn.closed else { return }
        let status: Int?
        let summary: String
        switch outcome.reply {
        case .json(let s, let body):
            status = s
            summary = String(decoding: body.prefix(4000), as: UTF8.self)
            sendAndClose(conn, Self.head(s, "application/json; charset=utf-8", body.count) + body)
        case .bytes(let s, let type, let data, let cutAt):
            status = s
            let n = min(cutAt ?? data.count, data.count)
            summary = n < data.count ? "<\(type), cut after \(n) of \(data.count) bytes>" : "<\(type), \(data.count) bytes>"
            sendAndClose(conn, Self.head(s, type, data.count) + data.prefix(n))
        case .stream(let boundary, let next):
            status = 200
            summary = "<MJPEG stream>"
            let head = "HTTP/1.1 200 OK\r\nContent-Type: multipart/x-mixed-replace; boundary=\"\(boundary)\"\r\n"
                + "Cache-Control: no-cache\r\nConnection: close\r\n\r\n"
            conn.connection.send(content: Data(head.utf8), completion: .contentProcessed { [weak self] err in
                if err != nil { conn.closed = true; conn.connection.cancel(); return }
                self?.pump(conn, boundary, next)
            })
        case .hang:
            status = nil
            summary = "<no response>"
        }
        onLog(LogEntry(date: started, method: request.method, path: request.path, command: outcome.command,
                       requestBody: String(decoding: request.body.prefix(4000), as: UTF8.self),
                       status: status, responseBody: summary,
                       durationMs: Int(Date().timeIntervalSince(started) * 1000), flag: outcome.flag))
    }

    private func pump(_ conn: Conn, _ boundary: String, _ next: @escaping () -> StreamStep) {
        guard !conn.closed else { return }
        switch next() {
        case .end:
            conn.closed = true
            conn.connection.cancel()
        case .wait(let t):
            conn.queue.asyncAfter(deadline: .now() + t) { [weak self] in self?.pump(conn, boundary, next) }
        case .frame(let jpeg, let t):
            var part = Data("--\(boundary)\r\nContent-Type: image/jpeg\r\nContent-Length: \(jpeg.count)\r\n\r\n".utf8)
            part.append(jpeg)
            part.append(Data("\r\n".utf8))
            conn.connection.send(content: part, completion: .contentProcessed { [weak self] err in
                if err != nil { conn.closed = true; conn.connection.cancel(); return }
                conn.queue.asyncAfter(deadline: .now() + t) { [weak self] in self?.pump(conn, boundary, next) }
            })
        }
    }

    private func sendAndClose(_ conn: Conn, _ data: Data) {
        conn.connection.send(content: data, contentContext: .finalMessage, isComplete: true,
                             completion: .contentProcessed { _ in conn.connection.cancel() })
    }

    private static let reasons = [200: "OK", 400: "Bad Request", 403: "Forbidden", 404: "Not Found",
                                  500: "Internal Server Error", 503: "Service Unavailable"]

    static func head(_ status: Int, _ type: String, _ length: Int) -> Data {
        Data(("HTTP/1.1 \(status) \(reasons[status] ?? "Status")\r\nContent-Type: \(type)\r\n"
            + "Content-Length: \(length)\r\nConnection: close\r\n\r\n").utf8)
    }
}

/// Tiny thread-safe box for values shared with Network.framework callbacks.
final class LockedBox<T> {
    private let lock = NSLock()
    private var value: T
    init(_ v: T) { value = v }
    func get() -> T { lock.withLock { value } }
    func set(_ v: T) { lock.withLock { value = v } }
    /// Sets the new value and returns the old one.
    func swap(_ v: T) -> T { lock.withLock { let old = value; value = v; return old } }
}
