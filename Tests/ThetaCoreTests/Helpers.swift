import Foundation
@testable import ThetaCore

final class FakeClock: @unchecked Sendable {
    var now = Date(timeIntervalSince1970: 1_800_000_000)
    func advance(_ s: TimeInterval) { now = now.addingTimeInterval(s) }
}

let tinyJPEG = EquirectImage.jpeg(EquirectImage.scene(width: 64, height: 32, stamp: "t"), model: "M")

func makeCamera(_ model: ThetaModel = .z1, random: @escaping () -> Double = { 0.99 },
                _ configure: (inout MockSettings) -> Void = { _ in }) throws -> (Camera, FakeClock, FileStore) {
    let clock = FakeClock()
    let store = try FileStore(root: tempDir())
    var s = MockSettings()
    s.model = model
    s.serial = model.defaultSerial
    configure(&s)
    let cam = Camera(store: store, settings: s, now: { clock.now }, random: random, makeImage: { _, _ in tinyJPEG })
    return (cam, clock, store)
}

func request(_ method: String, _ path: String, _ body: Any? = nil, host: String? = "localhost:8080") -> HTTPRequest {
    let data: Data
    if let s = body as? String { data = Data(s.utf8) }
    else if let body { data = try! JSONSerialization.data(withJSONObject: body) }
    else { data = Data() }
    return HTTPRequest(method: method, path: path, headers: host.map { ["host": $0] } ?? [:], body: data)
}

struct Result {
    let outcome: Outcome
    var status: Int {
        switch outcome.reply {
        case .json(let s, _), .bytes(let s, _, _, _): s
        case .stream: 200
        case .hang: -1
        }
    }
    var json: [String: Any] {
        if case .json(_, let d) = outcome.reply { return (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] ?? [:] }
        return [:]
    }
    var errorCode: String? { (json["error"] as? [String: Any])?["code"] as? String }
    var errorMessage: String? { (json["error"] as? [String: Any])?["message"] as? String }
    var results: [String: Any] { json["results"] as? [String: Any] ?? [:] }
    var bytes: Data? { if case .bytes(_, _, let d, _) = outcome.reply { return d }; return nil }
}

func exec(_ cam: Camera, _ name: String, _ params: [String: Any] = [:], host: String? = "localhost:8080") -> Result {
    Result(outcome: cam.handle(request("POST", "/osc/commands/execute", ["name": name, "parameters": params], host: host)))
}

func call(_ cam: Camera, _ method: String, _ path: String, _ body: Any? = nil, host: String? = "localhost:8080") -> Result {
    Result(outcome: cam.handle(request(method, path, body, host: host)))
}

func state(_ cam: Camera, host: String? = "localhost:8080") -> [String: Any] {
    call(cam, "POST", "/osc/state", host: host).json["state"] as? [String: Any] ?? [:]
}
