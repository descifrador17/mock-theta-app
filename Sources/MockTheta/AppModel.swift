import AppKit
import Foundation
import Observation
import ThetaCore

@Observable @MainActor
final class AppModel {
    var settings: MockSettings { didSet { settingsChanged(from: oldValue) } }
    private(set) var log: [LogEntry] = []
    private(set) var files: [StoredFile] = []
    private(set) var imports: [URL] = []
    private(set) var serverError: String?
    private(set) var setupMessage: String?
    private(set) var addressReady = false
    private(set) var isListening = false
    private(set) var bluetoothStatus = "Off"

    @ObservationIgnored let store: FileStore
    @ObservationIgnored let camera: Camera
    @ObservationIgnored private var server: HTTPServer!
    @ObservationIgnored private let bluetooth = BluetoothAdvertiser()
    @ObservationIgnored private var timer: Timer?

    static let port: UInt16 = 80
    static let root = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("MockTheta", isDirectory: true)
    private static let settingsKey = "settings.v1"

    init() {
        let saved = UserDefaults.standard.data(forKey: Self.settingsKey)
            .flatMap { try? JSONDecoder().decode(MockSettings.self, from: $0) }
        let initial = saved ?? MockSettings()
        settings = initial
        do { store = try FileStore(root: Self.root) } catch { fatalError("Cannot create \(Self.root.path): \(error)") }
        camera = Camera(store: store, settings: initial)
        server = HTTPServer(port: Self.port, handler: camera.handle) { [weak self] entry in
            Task { @MainActor in self?.append(entry) }
        }
        camera.onChange = { [weak self] in Task { @MainActor in self?.syncFromCamera() } }
        bluetooth.onStatus = { [weak self] status in Task { @MainActor in self?.bluetoothStatus = status } }
        syncFromCamera()
        reconcileServer()
        bluetooth.update(enabled: initial.bluetoothAdvertising, name: initial.serial)
        addressReady = NetworkSetup.hasAddress()
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.addressReady = NetworkSetup.hasAddress() }
        }
    }

    // MARK: - Settings

    private func settingsChanged(from old: MockSettings) {
        if let data = try? JSONEncoder().encode(settings) { UserDefaults.standard.set(data, forKey: Self.settingsKey) }
        // ponytail: whole-struct push; an edit racing a capture can undo that capture's storage drain.
        if camera.settings != settings { camera.settings = settings }
        if old.cameraOn != settings.cameraOn { reconcileServer() }
        if old.bluetoothAdvertising != settings.bluetoothAdvertising || old.serial != settings.serial {
            bluetooth.update(enabled: settings.bluetoothAdvertising, name: settings.serial)
        }
        files = store.files
    }

    /// The camera drains storage and writes files on its own; mirror that into the UI.
    private func syncFromCamera() {
        let cs = camera.settings
        if cs != settings { settings = cs }
        files = store.files
        imports = store.imports
    }

    func setModel(_ model: ThetaModel) {
        var s = settings
        s.model = model
        s.serial = model.defaultSerial
        s.firmware = model.defaultFirmware
        settings = s
    }

    func apply(_ preset: Preset) {
        var s = settings
        preset.apply(to: &s)
        settings = s
    }

    // MARK: - Server

    var cameraAddress: String { "http://\(NetworkSetup.address)" }

    private func reconcileServer() {
        if settings.cameraOn {
            do {
                try server.start()
                serverError = nil
            } catch {
                serverError = "Can't listen on port \(Self.port): \(error). Quit whatever else uses it (e.g. `sudo lsof -iTCP:80 -sTCP:LISTEN`)."
            }
        } else {
            server.stop()
        }
        isListening = server.isListening
    }

    func retryServer() { reconcileServer() }

    private func append(_ entry: LogEntry) {
        log.insert(entry, at: 0)
        if log.count > 500 { log.removeLast(log.count - 500) }
    }

    func clearLog() { log = [] }

    // MARK: - Files

    func deleteFile(_ f: StoredFile) { camera.deleteFiles([f.name]); syncFromCamera() }
    func deleteAllFiles() { camera.deleteFiles(files.map(\.name)); syncFromCamera() }
    func revealFilesInFinder() { NSWorkspace.shared.open(store.dcim) }

    func importImages(_ urls: [URL]) {
        for u in urls {
            let scoped = u.startAccessingSecurityScopedResource()
            defer { if scoped { u.stopAccessingSecurityScopedResource() } }
            try? store.importImage(from: u)
        }
        imports = store.imports
    }

    func removeImports() { store.removeImports(); imports = store.imports }

    // MARK: - Network setup

    func addAlias() { runSetup { try NetworkSetup.addAlias() } }
    func removeAlias() { runSetup { try NetworkSetup.removeAlias() } }

    private func runSetup(_ work: () throws -> Void) {
        do { try work(); setupMessage = nil } catch { setupMessage = error.localizedDescription }
        addressReady = NetworkSetup.hasAddress()
    }
}
