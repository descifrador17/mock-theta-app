import AppKit
import SwiftUI
import ThetaCore

struct FilesView: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("\(model.files.count) files · \(ByteCountFormatter.string(fromByteCount: Int64(model.files.reduce(0) { $0 + $1.size }), countStyle: .file))")
                Spacer()
                Button("Reveal in Finder") { model.revealFilesInFinder() }
                Button("Delete all", role: .destructive) { model.deleteAllFiles() }.disabled(model.files.isEmpty)
            }
            .padding(12)
            List(model.files.reversed(), id: \.name) { f in
                HStack(spacing: 12) {
                    Thumbnail(url: f.url).frame(width: 160, height: 80)
                    VStack(alignment: .leading) {
                        Text(f.name).font(.headline)
                        Text("\(ByteCountFormatter.string(fromByteCount: Int64(f.size), countStyle: .file)) · \(f.date.formatted(date: .abbreviated, time: .standard))")
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(role: .destructive) { model.deleteFile(f) } label: { Image(systemName: "trash") }
                        .buttonStyle(.borderless)
                }
            }
        }
    }
}

struct Thumbnail: View {
    let url: URL
    @State private var image: NSImage?
    var body: some View {
        Group {
            if let image { Image(nsImage: image).resizable().aspectRatio(2, contentMode: .fit) }
            else { Rectangle().fill(.quaternary) }
        }
        .task(id: url) {
            let u = url
            image = await Task.detached {
                (try? Data(contentsOf: u)).flatMap { EquirectImage.thumbnail($0, maxWidth: 320) }.flatMap(NSImage.init(data:))
            }.value
        }
    }
}

struct LogView: View {
    @Environment(AppModel.self) private var model
    @State private var selection: LogEntry.ID?
    private static let time: DateFormatter = { let f = DateFormatter(); f.dateFormat = "HH:mm:ss.SSS"; return f }()

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("\(model.log.count) requests (newest first)").foregroundStyle(.secondary)
                Spacer()
                Button("Clear") { model.clearLog(); selection = nil }
            }
            .padding(12)
            Table(model.log, selection: $selection) {
                TableColumn("Time") { Text(Self.time.string(from: $0.date)).monospacedDigit() }.width(95)
                TableColumn("Request") { Text("\($0.method) \($0.path)").lineLimit(1) }
                TableColumn("Command") { Text($0.command ?? "") }.width(min: 120, ideal: 170)
                TableColumn("Status") { e in
                    Text(e.status.map(String.init) ?? "—").foregroundStyle((e.status ?? 0) >= 400 || e.status == nil ? .red : .primary)
                }.width(50)
                TableColumn("ms") { Text("\($0.durationMs)").monospacedDigit() }.width(50)
                TableColumn("Note") { e in
                    if let flag = e.flag { Label(flag, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange) }
                }
            }
            if let e = model.log.first(where: { $0.id == selection }) {
                Divider()
                HStack(alignment: .top) {
                    BodyBox(title: "Request body", text: e.requestBody)
                    BodyBox(title: "Response", text: e.responseBody)
                }
                .frame(height: 180)
                .padding(8)
            }
        }
    }
}

struct BodyBox: View {
    let title: String
    let text: String
    var body: some View {
        VStack(alignment: .leading) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            ScrollView { Text(text.isEmpty ? "(empty)" : text).font(.system(.caption, design: .monospaced)).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }
                .background(.background.secondary)
        }
    }
}

struct SetupView: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        let s = model.settings
        Form {
            Section("Status") {
                LabeledContent("Camera server on port 80") {
                    HStack {
                        StatusDot(ok: model.isListening, text: model.isListening ? "Listening" : (s.cameraOn ? "Not listening" : "Camera off"))
                        if !model.isListening && s.cameraOn { Button("Retry") { model.retryServer() } }
                    }
                }
                LabeledContent("This Mac has 192.168.1.1") {
                    HStack {
                        StatusDot(ok: model.addressReady, text: model.addressReady ? "Yes" : "No")
                        Button("Make this Mac 192.168.1.1") { model.addAlias() }.disabled(model.addressReady)
                        Button("Remove") { model.removeAlias() }.disabled(!model.addressReady)
                    }
                }
                if let msg = model.setupMessage { Text(msg).foregroundStyle(.red) }
            }
            Section("Connect your iPhone (same Wi-Fi as this Mac)") {
                Text("1. Click **Make this Mac 192.168.1.1** above (asks for your admin password). It lasts until you remove it, reboot or change networks.")
                Text("2. On the iPhone: Settings › Wi-Fi › ⓘ next to this network › Configure IP › **Manual**: IP `192.168.1.10`, Subnet `255.255.255.0`, Router `192.168.1.1`.")
                Text("3. Check in Safari on the iPhone: `http://192.168.1.1/osc/info` should show the camera's JSON. Then run your app.")
                Text("4. When done: set Configure IP back to **Automatic** on the iPhone and click **Remove** here.")
                Label("Some routers isolate Wi-Fi clients from each other. If step 3 fails, try another network or the hotspot below.", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
            }
            Section("Alternative: Mac hotspot (not verified on this macOS)") {
                Text("Use when your app checks the Wi-Fi name, or there's no shared Wi-Fi. Costs the Mac its Wi-Fi internet and needs another connection (e.g. Ethernet) to share from.")
                Text("1. Move Internet Sharing's range to 192.168.1.x in Terminal:")
                Text(verbatim: "sudo defaults write /Library/Preferences/SystemConfiguration/com.apple.nat NAT -dict-add SharingNetworkNumberStart 192.168.1.1 SharingNetworkNumberEnd 192.168.1.254 SharingNetworkMask 255.255.255.0")
                    .font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                Text("2. System Settings › General › Sharing › Internet Sharing: share to Wi-Fi with network name `\(s.model.ssidPrefix)\(s.serial).OSC` and password `\(s.serial)`.")
                Text("3. Join that network on the iPhone (automatic IP) and run your app.")
            }
            Section("Without the iPhone") {
                Text(verbatim: "scripts/smoke.sh http://127.0.0.1")
                    .font(.system(.body, design: .monospaced)).textSelection(.enabled)
                Text("Walks your SDK's flow (info, session, state, storage, HDR capture, download, live view, delete) against this app.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}
