import CoreGraphics
import Foundation

/// A RICOH THETA as seen over Wi-Fi: turns OSC requests into responses, driven by `MockSettings`.
/// THETA S/SC speak Web API 2.0 (sessions, fileUri); the rest speak 2.1 (fileUrl).
public final class Camera {
    static let storageID = "150100525831424d42079d18e0b6c300"
    static let defaultHost = "192.168.1.1"
    static let api20: Set<String> = [
        "camera.startSession", "camera.updateSession", "camera.closeSession", "camera.takePicture",
        "camera._getLivePreview", "camera.getImage", "camera.getMetadata", "camera.listImages",
        "camera._listAll", "camera.delete", "camera.getOptions", "camera.setOptions",
    ]
    static let api21: Set<String> = [
        "camera.takePicture", "camera.getLivePreview", "camera.listFiles", "camera.delete",
        "camera.getOptions", "camera.setOptions",
    ]
    /// API 2.0 commands that need a live sessionId.
    static let needsSession: Set<String> = [
        "camera.takePicture", "camera._getLivePreview", "camera.getOptions", "camera.setOptions",
        "camera.updateSession", "camera.closeSession",
    ]
    public static let allCommands = (api20.union(api21)).sorted()

    struct Capture {
        let id: String
        let started: Date
        let duration: TimeInterval
        let hdr: Bool
        var file: String?
    }

    let lock = NSRecursiveLock()
    let store: FileStore
    let now: () -> Date
    let random: () -> Double
    let makeImage: ((Int, Bool) -> Data)?
    let bootTime: Date
    var current: MockSettings
    var fingerprint = 1
    var sessions: [String: Date] = [:]
    var sessionCounter = 0
    var options: [String: Any] = [:]
    var captures: [String: Capture] = [:]
    var commandCounter = 0
    var latestFile: String?
    var previewScene: CGImage?
    var changed = false

    /// Called (on the request's thread) after files or state change.
    public var onChange: (() -> Void)?

    public init(store: FileStore, settings: MockSettings = MockSettings(),
                now: @escaping () -> Date = Date.init,
                random: @escaping () -> Double = { Double.random(in: 0..<1) },
                makeImage: ((_ number: Int, _ hdr: Bool) -> Data)? = nil) {
        self.store = store
        self.current = settings
        self.now = now
        self.random = random
        self.makeImage = makeImage
        self.bootTime = now()
        fillPreexisting()
    }

    public var settings: MockSettings {
        get { lock.withLock { current } }
        set {
            lock.withLock {
                if newValue.model != current.model {
                    sessions = [:]
                    captures = [:]
                    options = [:]
                    previewScene = nil
                }
                current = newValue
                fingerprint += 1
                fillPreexisting()
            }
        }
    }

    public func handle(_ request: HTTPRequest) -> Outcome {
        lock.lock()
        changed = false
        completeDueCaptures()
        var out = route(request)
        out.delay = Double(current.responseDelayMs) / 1000
        let notify = changed
        lock.unlock()
        if notify { onChange?() }
        return out
    }

    // MARK: - Routing

    var api21: Bool { current.model.usesAPI21 || (options["clientVersion"] as? Int) == 2 }

    private func route(_ r: HTTPRequest) -> Outcome {
        let host = r.headers["host"] ?? Self.defaultHost
        var body: [String: Any] = [:]
        if r.path == "/osc/commands/execute" || r.path == "/osc/commands/status" {
            guard let obj = (try? JSONSerialization.jsonObject(with: r.body)) as? [String: Any] else {
                return error("", .invalidParameterValue, "Request body is not a JSON object")
            }
            body = obj
        }
        let name = r.path == "/osc/commands/execute" ? body["name"] as? String : nil
        let key = name ?? (r.path.hasPrefix("/files/") ? "/files" : r.path)  // fault-target key

        if !current.hangCommand.isEmpty && current.hangCommand == key { return Outcome(reply: .hang, command: name) }
        if !current.failCommand.isEmpty && current.failCommand == key {
            return with(error(key, current.failCode, "Injected failure"), command: name)
        }
        if current.failureRatePercent > 0 && random() < Double(current.failureRatePercent) / 100 {
            return with(error(key, .serviceUnavailable, "Injected random failure"), command: name)
        }

        switch r.path {
        case "/osc/info": return json(200, info())
        case "/osc/state": return json(200, stateJSON(host: host))
        case "/osc/checkForUpdates":
            return json(200, ["stateFingerprint": fingerprintString, "throttleTimeout": 60])
        case "/osc/commands/execute":
            guard let name else { return error("", .unknownCommand, "Missing command name") }
            return execute(name, body["parameters"] as? [String: Any] ?? [:], host: host)
        case "/osc/commands/status":
            return status(body["id"] as? String ?? "\(body["id"] ?? "")", host: host)
        default:
            if r.path.hasPrefix("/files/") { return fileDownload(r.path) }
            return Outcome(reply: .bytes(status: 404, contentType: "text/plain", Data("Not Found".utf8), cutAt: nil))
        }
    }

    private func execute(_ name: String, _ p: [String: Any], host: String) -> Outcome {
        guard Self.api20.contains(name) || Self.api21.contains(name) else {
            return with(error(name, .unknownCommand, "Command \(name) is unknown"), command: name)
        }
        let active = api21 ? Self.api21 : Self.api20
        let flag = active.contains(name) ? nil : "not documented for \(current.model.modelName)"

        if !api21 && Self.needsSession.contains(name), let failure = checkSession(name, p) {
            return with(failure, command: name, flag: flag)
        }

        let out: Outcome
        switch name {
        case "camera.startSession": out = startSession(name)
        case "camera.updateSession":
            out = done(name, ["sessionId": p["sessionId"] ?? "", "timeout": current.sessionTimeoutSec])
        case "camera.closeSession":
            if let id = p["sessionId"] as? String { sessions[id] = nil }
            out = done(name)
        case "camera.getOptions": out = getOptions(name, p)
        case "camera.setOptions": out = setOptions(name, p)
        default: out = fileCommand(name, p, host: host)
        }
        return with(out, command: name, flag: flag)
    }

    // MARK: - Sessions

    private func checkSession(_ name: String, _ p: [String: Any]) -> Outcome? {
        guard let id = p["sessionId"] as? String, let last = sessions[id] else {
            return error(name, .invalidSessionID, "Missing or unknown sessionId")
        }
        if now().timeIntervalSince(last) > TimeInterval(current.sessionTimeoutSec) {
            sessions[id] = nil
            return error(name, .invalidSessionID, "Session \(id) has expired")
        }
        sessions[id] = now()
        return nil
    }

    private func startSession(_ name: String) -> Outcome {
        if current.cameraBusy { return error(name, .cameraInExclusiveUse, "Camera is in use by another client") }
        sessionCounter += 1
        let id = String(format: "SID_%04d", sessionCounter)
        sessions = [id: now()]  // one client at a time: a new session replaces the old one
        fingerprint += 1
        return done(name, ["sessionId": id, "timeout": current.sessionTimeoutSec])
    }

    // MARK: - Options

    private func getOptions(_ name: String, _ p: [String: Any]) -> Outcome {
        guard let names = p["optionNames"] as? [String] else {
            return error(name, .missingParameter, "optionNames is required")
        }
        var out: [String: Any] = [:]
        for n in names {
            switch n {
            case "remainingPictures": out[n] = current.remainingPictures
            case "remainingSpace": out[n] = current.remainingSpaceBytes
            case "totalSpace": out[n] = current.totalSpaceBytes
            case "captureMode": out[n] = options[n] ?? "image"
            case "clientVersion": out[n] = options[n] ?? (current.model.usesAPI21 ? 2 : 1)
            default: if let v = options[n] { out[n] = v }
            }
        }
        return done(name, ["options": out])
    }

    private func setOptions(_ name: String, _ p: [String: Any]) -> Outcome {
        guard let new = p["options"] as? [String: Any] else {
            return error(name, .missingParameter, "options is required")
        }
        options.merge(new) { _, b in b }
        fingerprint += 1
        changed = true
        return done(name)
    }

    // MARK: - Info and state

    private func info() -> [String: Any] {
        [
            "manufacturer": "RICOH",
            "model": current.model.modelName,
            "serialNumber": current.serial,
            "firmwareVersion": current.firmware,
            "supportUrl": "https://theta360.com/en/support/",
            "gps": false,
            "gyro": true,
            "uptime": Int(now().timeIntervalSince(bootTime)),
            "endpoints": ["httpPort": 80, "httpUpdatesPort": 80],
            "apiLevel": current.model.usesAPI21 ? [2] : [1, 2],
            "api": ["/osc/info", "/osc/state", "/osc/checkForUpdates", "/osc/commands/execute", "/osc/commands/status"],
        ]
    }

    var fingerprintString: String { String(format: "FIG_%04d", fingerprint) }

    var batteryLevel: Double {
        let level = Double(min(100, max(0, current.batteryPercent))) / 100
        if current.model == .s || current.model == .sc {
            return [0, 0.33, 0.67, 1.0].min { abs($0 - level) < abs($1 - level) }!
        }
        return (level * 100).rounded() / 100
    }

    private func stateJSON(host: String) -> [String: Any] {
        var st: [String: Any] = [
            // Decimal so JSON says 0.05, not 0.050000000000000003 (JSONSerialization prints Doubles with 17 digits).
            "batteryLevel": NSDecimalNumber(string: String(format: "%.2f", batteryLevel)),
            "_batteryState": current.batteryState.rawValue,
            "_captureStatus": captures.values.contains { $0.file == nil } ? "shooting" : "idle",
            "_recordedTime": 0,
            "_recordableTime": 0,
        ]
        if api21 {
            st["storageUri"] = "http://\(host)/files/\(Self.storageID)/"
            st["_latestFileUrl"] = latestFile.map { fileURL($0, host: host) } ?? ""
            st["_apiVersion"] = 2
            st["_cameraError"] = current.cameraErrors
            st["_capturedPictures"] = 0
            st["_function"] = "normal"
        } else {
            st["sessionId"] = sessions.keys.sorted().last ?? ""
            st["storageChanged"] = false
            st["_latestFileUri"] = latestFile.map(fileURI) ?? ""
            st["_apiVersion"] = 1
        }
        return ["fingerprint": fingerprintString, "state": st]
    }

    // MARK: - Envelopes

    func fileURI(_ name: String) -> String { "100RICOH/\(name)" }
    func fileURL(_ name: String, host: String) -> String { "http://\(host)/files/\(Self.storageID)/100RICOH/\(name)" }

    func json(_ status: Int, _ object: Any) -> Outcome {
        let data = (try? JSONSerialization.data(withJSONObject: object, options: [.withoutEscapingSlashes])) ?? Data("{}".utf8)
        return Outcome(reply: .json(status: status, data))
    }

    func done(_ name: String, _ results: [String: Any]? = nil) -> Outcome {
        var body: [String: Any] = ["name": name, "state": "done"]
        if let results { body["results"] = results }
        return json(200, body)
    }

    func error(_ name: String, _ code: OSCErrorCode, _ message: String) -> Outcome {
        json(code.httpStatus, ["name": name, "state": "error", "error": ["code": code.rawValue, "message": message]])
    }

    private func with(_ o: Outcome, command: String?, flag: String? = nil) -> Outcome {
        var o = o
        o.command = command
        o.flag = flag
        return o
    }
}
