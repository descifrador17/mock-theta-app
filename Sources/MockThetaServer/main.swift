import Foundation
import ThetaCore

// Headless Mock THETA for smoke tests: mocktheta-server [--port 8765] [--model z1] [--root <dir>]
setvbuf(stdout, nil, _IOLBF, 0)
var port: UInt16 = 8765
var model = ThetaModel.z1
var root: URL?
var args = CommandLine.arguments.dropFirst().makeIterator()
while let a = args.next() {
    switch (a, args.next()) {
    case ("--port", let v?): port = UInt16(v) ?? port
    case ("--model", let v?): model = ThetaModel(rawValue: v) ?? model
    case ("--root", let v?): root = URL(fileURLWithPath: v)
    default:
        print("usage: mocktheta-server [--port 8765] [--model \(ThetaModel.allCases.map(\.rawValue).joined(separator: "|"))] [--root <dir>]")
        exit(2)
    }
}

let dir = root ?? FileManager.default.temporaryDirectory.appendingPathComponent("mocktheta-\(UUID().uuidString)")
var settings = MockSettings()
settings.model = model
settings.serial = model.defaultSerial
settings.firmware = model.defaultFirmware
let camera = Camera(store: try FileStore(root: dir), settings: settings)
let server = HTTPServer(port: port, handler: camera.handle) { e in
    let status = e.status.map(String.init) ?? "-"
    print("\(e.method) \(e.path) \(e.command ?? "") → \(status) \(e.durationMs)ms\(e.flag.map { " ⚠ \($0)" } ?? "")")
}
do {
    try server.start()
} catch {
    print("cannot listen on port \(port): \(error)")
    exit(1)
}
print("listening on \(server.boundPort!) as \(model.modelName), files in \(dir.path)")
dispatchMain()
