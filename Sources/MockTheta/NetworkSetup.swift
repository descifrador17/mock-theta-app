import Foundation

/// Puts 192.168.1.1 (the address a real THETA always has) on this Mac's Wi-Fi interface.
enum NetworkSetup {
    static let address = "192.168.1.1"

    static func hasAddress(_ ip: String = address) -> Bool {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0 else { return false }
        defer { freeifaddrs(list) }
        var p = list
        while let cur = p {
            if let sa = cur.pointee.ifa_addr, sa.pointee.sa_family == UInt8(AF_INET) {
                var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                if getnameinfo(sa, socklen_t(sa.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0,
                   String(cString: host) == ip { return true }
            }
            p = cur.pointee.ifa_next
        }
        return false
    }

    /// The device behind "Hardware Port: Wi-Fi", e.g. en0.
    static func wifiInterface() -> String? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/sbin/networksetup")
        p.arguments = ["-listallhardwareports"]
        let pipe = Pipe()
        p.standardOutput = pipe
        guard (try? p.run()) != nil else { return nil }
        p.waitUntilExit()
        let lines = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            .components(separatedBy: "\n")
        guard let i = lines.firstIndex(of: "Hardware Port: Wi-Fi"), i + 1 < lines.count else { return nil }
        return lines[i + 1].replacingOccurrences(of: "Device: ", with: "").trimmingCharacters(in: .whitespaces)
    }

    static func addAlias() throws {
        try admin("/sbin/ifconfig \(try interface()) alias \(address) netmask 255.255.255.0")
    }

    static func removeAlias() throws {
        try admin("/sbin/ifconfig \(try interface()) -alias \(address)")
    }

    private static func interface() throws -> String {
        guard let i = wifiInterface(), !i.isEmpty else { throw failure("No Wi-Fi interface found") }
        return i
    }

    /// Runs a command through the standard macOS administrator password prompt.
    private static func admin(_ command: String) throws {
        var err: NSDictionary?
        NSAppleScript(source: "do shell script \"\(command)\" with administrator privileges")?.executeAndReturnError(&err)
        if let err { throw failure(err[NSAppleScript.errorMessage] as? String ?? "Command failed") }
    }

    private static func failure(_ message: String) -> NSError {
        NSError(domain: "NetworkSetup", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }
}
