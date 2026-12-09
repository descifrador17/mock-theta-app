import Foundation
import Network
import Testing
@testable import ThetaCore

final class Box<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var _value: T
    init(_ v: T) { _value = v }
    var value: T {
        get { lock.withLock { _value } }
        set { lock.withLock { _value = newValue } }
    }
}

private func startServer(_ handler: @escaping (HTTPRequest) -> Outcome,
                         onLog: @escaping (LogEntry) -> Void = { _ in }) throws -> (HTTPServer, URL) {
    let s = HTTPServer(port: 0, handler: handler, onLog: onLog)
    try s.start()
    return (s, URL(string: "http://127.0.0.1:\(s.boundPort!)")!)
}

private func count(_ needle: String, in data: Data) -> Int {
    let n = Data(needle.utf8)
    var n_found = 0
    var from = data.startIndex
    while let r = data.range(of: n, in: from..<data.endIndex) { n_found += 1; from = r.upperBound }
    return n_found
}

private func rawSend(_ c: NWConnection, _ d: Data) async throws {
    try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
        c.send(content: d, completion: .contentProcessed { e in
            if let e { cont.resume(throwing: e) } else { cont.resume() }
        })
    }
}

private func rawReceiveAll(_ c: NWConnection) async -> Data {
    var out = Data()
    while true {
        let (d, done): (Data?, Bool) = await withCheckedContinuation { cont in
            c.receive(minimumIncompleteLength: 1, maximumLength: 65536) { d, _, complete, err in
                cont.resume(returning: (d, complete || err != nil))
            }
        }
        if let d { out.append(d) }
        if done { return out }
    }
}

@Suite struct HTTPServerTests {
    @Test func jsonRoundTrip() async throws {
        let seen = Box<HTTPRequest?>(nil)
        let (server, base) = try startServer { req in
            seen.value = req
            return Outcome(reply: .json(status: 200, req.body))
        }
        defer { server.stop() }
        var r = URLRequest(url: base.appendingPathComponent("osc/state"))
        r.httpMethod = "POST"
        r.httpBody = Data(#"{"a":1}"#.utf8)
        let (data, resp) = try await URLSession(configuration: .ephemeral).data(for: r)
        #expect((resp as! HTTPURLResponse).statusCode == 200)
        #expect(data == Data(#"{"a":1}"#.utf8))
        #expect(seen.value?.method == "POST")
        #expect(seen.value?.path == "/osc/state")
    }

    @Test func bodySplitAcrossWrites() async throws {
        let seen = Box<Data?>(nil)
        let (server, _) = try startServer { req in
            seen.value = req.body
            return Outcome(reply: .json(status: 200, Data("{}".utf8)))
        }
        defer { server.stop() }
        let c = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: server.boundPort!)!, using: .tcp)
        c.start(queue: .global())
        try await rawSend(c, Data("POST /x HTTP/1.1\r\nHost: t\r\nContent-Length: 5\r\n\r\n".utf8))
        try await Task.sleep(nanoseconds: 200_000_000)
        try await rawSend(c, Data("hello".utf8))
        let response = await rawReceiveAll(c)
        c.cancel()
        #expect(String(decoding: response, as: UTF8.self).hasPrefix("HTTP/1.1 200"))
        #expect(seen.value == Data("hello".utf8))
    }

    @Test func twoSequentialRequests() async throws {
        let (server, base) = try startServer { _ in Outcome(reply: .json(status: 200, Data("{}".utf8))) }
        defer { server.stop() }
        let session = URLSession(configuration: .ephemeral)
        for _ in 0..<2 {
            let (_, resp) = try await session.data(from: base.appendingPathComponent("osc/info"))
            #expect((resp as! HTTPURLResponse).statusCode == 200)
        }
    }

    @Test func delayIsApplied() async throws {
        let (server, base) = try startServer { _ in Outcome(reply: .json(status: 200, Data("{}".utf8)), delay: 0.5) }
        defer { server.stop() }
        let t0 = Date()
        _ = try await URLSession(configuration: .ephemeral).data(from: base.appendingPathComponent("osc/info"))
        #expect(Date().timeIntervalSince(t0) >= 0.45)
    }

    @Test func cutDownload() async throws {
        let (server, base) = try startServer { _ in
            Outcome(reply: .bytes(status: 200, contentType: "image/jpeg", Data(count: 100_000), cutAt: 1000))
        }
        defer { server.stop() }
        do {
            let (data, _) = try await URLSession(configuration: .ephemeral).data(from: base.appendingPathComponent("f.jpg"))
            #expect(data.count < 100_000)
        } catch {
            // connection lost mid-body is the expected failure
        }
    }

    @Test func streamFramesAndStopOnDisconnect() async throws {
        let calls = Box(0)
        let jpeg = Data([0xFF, 0xD8, 1, 2, 0xFF, 0xD9])
        let (server, base) = try startServer { _ in
            Outcome(reply: .stream(boundary: "---osclivepreview---", next: {
                calls.value += 1
                return .frame(jpeg, next: 0.05)
            }))
        }
        defer { server.stop() }

        // Raw TCP: URLSession parses multipart/x-mixed-replace itself and strips the boundaries.
        func readTwoParts() async throws -> (Data, String?) {
            let c = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: server.boundPort!)!, using: .tcp)
            c.start(queue: .global())
            defer { c.cancel() }
            try await rawSend(c, Data("GET /live HTTP/1.1\r\nHost: t\r\n\r\n".utf8))
            var buf = Data()
            while count("-----osclivepreview---", in: buf) < 2 {
                let d: Data? = await withCheckedContinuation { cont in
                    c.receive(minimumIncompleteLength: 1, maximumLength: 65536) { d, _, _, _ in cont.resume(returning: d) }
                }
                guard let d, !d.isEmpty else { break }
                buf.append(d)
            }
            let head = String(decoding: buf, as: UTF8.self)
            let type = head.components(separatedBy: "\r\n").first { $0.lowercased().hasPrefix("content-type:") }
            return (buf, type)
        }

        let (buf, type) = try await readTwoParts()
        #expect(type?.contains("multipart/x-mixed-replace") == true)
        #expect(count("-----osclivepreview---", in: buf) >= 2)

        try await Task.sleep(nanoseconds: 500_000_000)
        let settled = calls.value
        try await Task.sleep(nanoseconds: 300_000_000)
        #expect(calls.value == settled, "server kept pulling frames after the client left")

        let (buf2, _) = try await readTwoParts()
        #expect(count("-----osclivepreview---", in: buf2) >= 2)
    }

    /// Another app (here: a plain IPv6 socket, like Tomcat on this Mac) already owns the port.
    @Test func portAlreadyInUseThrows() throws {
        let fd = socket(AF_INET6, SOCK_STREAM, 0)
        defer { close(fd) }
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &on, socklen_t(MemoryLayout<Int32>.size))  // Java does this
        var addr = sockaddr_in6()
        addr.sin6_family = sa_family_t(AF_INET6)
        addr.sin6_addr = in6addr_any
        var len = socklen_t(MemoryLayout<sockaddr_in6>.size)
        _ = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, len) } }
        listen(fd, 5)
        _ = withUnsafeMutablePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &len) } }
        let port = UInt16(bigEndian: addr.sin6_port)

        let server = HTTPServer(port: port, handler: { _ in Outcome(reply: .hang) })
        #expect(throws: (any Error).self) { try server.start() }
        server.stop()
    }

    /// "Dead camera" then "Normal": the camera must come back on the same (fixed) port immediately.
    @Test func restartOnSamePortRightAfterStop() async throws {
        let (probe, _) = try startServer { _ in .init(reply: .hang) }
        let port = probe.boundPort!
        probe.stop()
        let server = HTTPServer(port: port, handler: { _ in Outcome(reply: .json(status: 200, Data("{}".utf8))) })
        try server.start()
        let url = URL(string: "http://127.0.0.1:\(port)/osc/info")!
        _ = try await URLSession(configuration: .ephemeral).data(from: url)
        for _ in 0..<50 {
            server.stop()
            try server.start()
        }
        let (_, resp) = try await URLSession(configuration: .ephemeral).data(from: url)
        #expect((resp as! HTTPURLResponse).statusCode == 200)
        server.stop()
    }

    @Test func logEntryEmitted() async throws {
        let logged = Box<LogEntry?>(nil)
        let (server, base) = try startServer({ _ in
            Outcome(reply: .json(status: 200, Data("{}".utf8)), command: "camera.takePicture", flag: "not documented")
        }, onLog: { logged.value = $0 })
        defer { server.stop() }
        var r = URLRequest(url: base.appendingPathComponent("osc/commands/execute"))
        r.httpMethod = "POST"
        r.httpBody = Data(#"{"name":"camera.takePicture"}"#.utf8)
        _ = try await URLSession(configuration: .ephemeral).data(for: r)
        try await Task.sleep(nanoseconds: 100_000_000)
        #expect(logged.value?.method == "POST")
        #expect(logged.value?.path == "/osc/commands/execute")
        #expect(logged.value?.status == 200)
        #expect(logged.value?.command == "camera.takePicture")
        #expect(logged.value?.flag == "not documented")
    }
}
