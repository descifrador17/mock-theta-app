import SwiftUI
import ThetaCore

enum Pane: String, CaseIterable, Identifiable {
    case camera, power, storage, errors, faults, capture, liveView, files, log, setup
    var id: String { rawValue }
    var title: String {
        switch self {
        case .liveView: "Live view"
        default: rawValue.capitalized
        }
    }
    var icon: String {
        switch self {
        case .camera: "camera"
        case .power: "battery.50"
        case .storage: "sdcard"
        case .errors: "exclamationmark.triangle"
        case .faults: "bolt.horizontal"
        case .capture: "camera.aperture"
        case .liveView: "video"
        case .files: "photo.stack"
        case .log: "list.bullet.rectangle"
        case .setup: "wifi"
        }
    }
}

struct ContentView: View {
    @Environment(AppModel.self) private var model
    @State private var pane: Pane? = .power

    var body: some View {
        NavigationSplitView {
            List(Pane.allCases, selection: $pane) { s in
                Label(s.title, systemImage: s.icon)
                    .badge(s == .files ? model.files.count : 0)
                    .tag(s)
            }
            .navigationSplitViewColumnWidth(170)
        } detail: {
            VStack(spacing: 0) {
                HeaderBar()
                Divider()
                switch pane ?? .power {
                case .camera: CameraSection()
                case .power: PowerSection()
                case .storage: StorageSection()
                case .errors: ErrorsSection()
                case .faults: FaultsSection()
                case .capture: CaptureSection()
                case .liveView: LiveViewSection()
                case .files: FilesView()
                case .log: LogView()
                case .setup: SetupView()
                }
            }
        }
    }
}

struct HeaderBar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 14) {
                Toggle("Camera on", isOn: $model.settings.cameraOn).toggleStyle(.switch)
                Text("\(model.settings.model.modelName) · \(model.settings.serial)").font(.headline)
                Spacer()
                StatusDot(ok: model.isListening, text: model.isListening ? "Serving \(model.cameraAddress)" : "Not serving")
                StatusDot(ok: model.addressReady, text: model.addressReady ? "192.168.1.1 ready" : "192.168.1.1 not set up")
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack {
                    Text("Presets:").foregroundStyle(.secondary)
                    ForEach(Preset.allCases) { p in Button(p.title) { model.apply(p) } }
                }
            }
            if let error = model.serverError {
                Label(error, systemImage: "xmark.octagon.fill").foregroundStyle(.red).font(.callout)
            }
        }
        .padding(12)
    }
}

struct StatusDot: View {
    let ok: Bool
    let text: String
    var body: some View {
        Label(text, systemImage: ok ? "checkmark.circle.fill" : "xmark.circle.fill")
            .foregroundStyle(ok ? .green : .orange)
            .font(.callout)
    }
}

/// Command names a fault can target: endpoints plus every camera command.
let commandChoices = ["", "/osc/info", "/osc/state", "/osc/checkForUpdates", "/osc/commands/status", "/files"] + Camera.allCommands

private func intBinding(_ b: Binding<Int>) -> Binding<Double> {
    Binding(get: { Double(b.wrappedValue) }, set: { b.wrappedValue = Int($0.rounded()) })
}

private func gbBinding(_ b: Binding<Int64>) -> Binding<Double> {
    Binding(get: { Double(b.wrappedValue) / 1e9 }, set: { b.wrappedValue = Int64(($0 * 1e9).rounded()) })
}

struct CameraSection: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        @Bindable var model = model
        Form {
            Picker("Model", selection: Binding(get: { model.settings.model }, set: { model.setModel($0) })) {
                ForEach(ThetaModel.allCases) { Text($0.modelName).tag($0) }
            }
            TextField("Serial number", text: $model.settings.serial)
            TextField("Firmware version", text: $model.settings.firmware)
            LabeledContent("Web API", value: model.settings.model.usesAPI21
                ? "2.1 (fileUrl, no sessions)" : "2.0 (sessions, fileUri) — 2.1 if the app sets clientVersion 2")
            LabeledContent("Still / live view size", value: "\(model.settings.model.stillSize.width)×\(model.settings.model.stillSize.height) / \(model.settings.model.previewSize.width)×\(model.settings.model.previewSize.height)")
            Section("Bluetooth") {
                Toggle("Advertise as a THETA (name = serial)", isOn: $model.settings.bluetoothAdvertising)
                LabeledContent("Status", value: model.bluetoothStatus)
                Text("Advertising only. Your SDK uses Wi-Fi; this just makes the Mac show up in Bluetooth scans.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

struct PowerSection: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        @Bindable var model = model
        Form {
            Toggle("Camera on", isOn: $model.settings.cameraOn)
            Text("Off stops answering entirely, like a camera that died or switched off.")
                .font(.caption).foregroundStyle(.secondary)
            LabeledContent("Battery \(model.settings.batteryPercent)%") {
                Slider(value: intBinding($model.settings.batteryPercent), in: 0...100, step: 1)
            }
            Picker("Battery state", selection: $model.settings.batteryState) {
                ForEach(BatteryState.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            Stepper("Refuse capture below \(model.settings.refuseCaptureBelowPercent)% battery",
                    value: $model.settings.refuseCaptureBelowPercent, in: 0...100, step: 5)
            if model.settings.model == .s || model.settings.model == .sc {
                Text("THETA S/SC report battery in steps: 0, 0.33, 0.67, 1.0.").font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

struct StorageSection: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        @Bindable var model = model
        let s = model.settings
        Form {
            TextField("Total space (GB)", value: gbBinding($model.settings.totalSpaceBytes), format: .number.precision(.fractionLength(0...3)))
            TextField("Remaining space (GB)", value: gbBinding($model.settings.remainingSpaceBytes), format: .number.precision(.fractionLength(0...3)))
            LabeledContent("Pictures left", value: "\(s.remainingPictures)  (≈ \(s.model.approxFileBytes / 1_000_000) MB per photo)")
            Toggle("Override pictures left", isOn: Binding(
                get: { s.remainingPicturesOverride != nil },
                set: { model.settings.remainingPicturesOverride = $0 ? s.remainingPictures : nil }))
            if let o = s.remainingPicturesOverride {
                Stepper("Pictures left: \(o)", value: Binding(get: { o }, set: { model.settings.remainingPicturesOverride = max(0, $0) }), in: 0...100_000)
            }
            Stepper("Files already on the card: \(s.preexistingFiles)", value: $model.settings.preexistingFiles, in: 0...500)
            Text("Each capture uses up space; at 0 pictures left, takePicture fails with “Storage full”. Deleting gives space back.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .formStyle(.grouped)
    }
}

struct ErrorsSection: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        @Bindable var model = model
        Form {
            Toggle("Errors block capture", isOn: $model.settings.errorsBlockCapture)
            Text("Selected errors appear in /osc/state as _cameraError (THETA V/Z1/X/SC2 style).")
                .font(.caption).foregroundStyle(.secondary)
            Section("Camera errors") {
                ForEach(knownCameraErrors, id: \.self) { e in
                    Toggle(e, isOn: Binding(
                        get: { model.settings.cameraErrors.contains(e) },
                        set: { on in
                            model.settings.cameraErrors.removeAll { $0 == e }
                            if on { model.settings.cameraErrors.append(e) }
                        }))
                }
            }
        }
        .formStyle(.grouped)
    }
}

struct FaultsSection: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        @Bindable var model = model
        Form {
            TextField("Response delay (ms)", value: $model.settings.responseDelayMs, format: .number)
            LabeledContent("Random failures \(model.settings.failureRatePercent)%") {
                Slider(value: intBinding($model.settings.failureRatePercent), in: 0...100, step: 5)
            }
            Section("Force a failure") {
                CommandPicker(title: "Fail this command", selection: $model.settings.failCommand)
                Picker("…with error", selection: $model.settings.failCode) {
                    ForEach(OSCErrorCode.allCases, id: \.self) { Text("\($0.rawValue) (HTTP \($0.httpStatus))").tag($0) }
                }
                CommandPicker(title: "Never answer this command", selection: $model.settings.hangCommand)
            }
            Toggle("Cut downloads halfway", isOn: $model.settings.cutDownloads)
            Stepper("Session timeout: \(model.settings.sessionTimeoutSec) s (THETA S/SC)", value: $model.settings.sessionTimeoutSec, in: 10...3600, step: 10)
            Toggle("Camera busy (startSession → cameraInExclusiveUse)", isOn: $model.settings.cameraBusy)
        }
        .formStyle(.grouped)
    }
}

struct CommandPicker: View {
    let title: String
    @Binding var selection: String
    var body: some View {
        Picker(title, selection: $selection) {
            ForEach(commandChoices, id: \.self) { Text($0.isEmpty ? "None" : $0).tag($0) }
        }
    }
}

struct CaptureSection: View {
    @Environment(AppModel.self) private var model
    @State private var importing = false
    var body: some View {
        @Bindable var model = model
        Form {
            LabeledContent(String(format: "Capture time %.1f s", model.settings.captureSeconds)) {
                Slider(value: $model.settings.captureSeconds, in: 0...15, step: 0.5)
            }
            LabeledContent(String(format: "HDR capture time %.1f s", model.settings.hdrCaptureSeconds)) {
                Slider(value: $model.settings.hdrCaptureSeconds, in: 0...30, step: 0.5)
            }
            Text("HDR = the app set the option _filter to \"hdr\" before shooting.").font(.caption).foregroundStyle(.secondary)
            Section("Images") {
                Toggle("Use imported 360 photos (in rotation)", isOn: $model.settings.useImportedImages)
                HStack {
                    Button("Import 360 photos…") { importing = true }
                    Button("Remove all", role: .destructive) { model.removeImports() }.disabled(model.imports.isEmpty)
                }
                if model.imports.isEmpty {
                    Text("None — captures use a generated test scene. Drop JPEGs here to import.").foregroundStyle(.secondary)
                }
                ForEach(model.imports, id: \.self) { Text($0.lastPathComponent) }
            }
        }
        .formStyle(.grouped)
        .fileImporter(isPresented: $importing, allowedContentTypes: [.jpeg], allowsMultipleSelection: true) { result in
            if case .success(let urls) = result { model.importImages(urls) }
        }
        .dropDestination(for: URL.self) { urls, _ in
            model.importImages(urls)
            return true
        }
    }
}

struct LiveViewSection: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        @Bindable var model = model
        Form {
            Stepper("Frame rate: \(model.settings.previewFPS) fps", value: $model.settings.previewFPS, in: 1...30)
            Stepper(model.settings.previewStopAfterSec == 0 ? "Stop the stream after: never"
                    : "Stop the stream after: \(model.settings.previewStopAfterSec) s",
                    value: $model.settings.previewStopAfterSec, in: 0...600)
            Toggle("Freeze (keep the connection, stop sending frames)", isOn: $model.settings.previewFrozen)
            Text("Frames show the test scene turning slowly with a clock, so a frozen stream is obvious.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .formStyle(.grouped)
    }
}
