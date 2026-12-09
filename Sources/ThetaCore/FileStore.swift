import Foundation

public struct StoredFile: Equatable, Hashable {
    public let name: String
    public let size: Int
    public let date: Date
    public let url: URL
}

/// The mock's "SD card": `<root>/DCIM/100RICOH/R00100NN.JPG`, plus imported 360 photos in `<root>/Imports`.
public final class FileStore {
    public let dcim: URL
    public let importsDir: URL
    private let lock = NSLock()
    private var importCursor = 0
    private let fm = FileManager.default

    public init(root: URL) throws {
        dcim = root.appendingPathComponent("DCIM/100RICOH", isDirectory: true)
        importsDir = root.appendingPathComponent("Imports", isDirectory: true)
        try fm.createDirectory(at: dcim, withIntermediateDirectories: true)
        try fm.createDirectory(at: importsDir, withIntermediateDirectories: true)
    }

    public var files: [StoredFile] { lock.withLock { listFiles() } }

    public func nextName() -> String { lock.withLock { nameAfter(listFiles()) } }

    @discardableResult
    public func save(_ data: Data) throws -> StoredFile {
        try lock.withLock { try saveLocked(data) }
    }

    public func file(named name: String) -> StoredFile? {
        lock.withLock { listFiles().first { $0.name == name } }
    }

    public func data(named name: String) -> Data? {
        lock.withLock {
            guard listFiles().contains(where: { $0.name == name }) else { return nil }
            return try? Data(contentsOf: dcim.appendingPathComponent(name))
        }
    }

    @discardableResult
    public func delete(named name: String) -> StoredFile? {
        lock.withLock {
            guard let f = listFiles().first(where: { $0.name == name }) else { return nil }
            try? fm.removeItem(at: f.url)
            return f
        }
    }

    @discardableResult
    public func deleteAll() -> [StoredFile] {
        lock.withLock {
            let all = listFiles()
            for f in all { try? fm.removeItem(at: f.url) }
            return all
        }
    }

    /// Adds copies of `data()` until there are at least `count` files.
    public func fill(to count: Int, with data: () -> Data) throws {
        try lock.withLock {
            guard listFiles().count < count else { return }
            let bytes = data()
            while listFiles().count < count { try saveLocked(bytes) }
        }
    }

    public var imports: [URL] {
        lock.withLock {
            ((try? fm.contentsOfDirectory(at: importsDir, includingPropertiesForKeys: nil)) ?? [])
                .filter { !$0.lastPathComponent.hasPrefix(".") }
                .sorted { $0.lastPathComponent < $1.lastPathComponent }
        }
    }

    public func importImage(from url: URL) throws {
        try lock.withLock {
            var dest = importsDir.appendingPathComponent(url.lastPathComponent)
            if fm.fileExists(atPath: dest.path) {
                dest = importsDir.appendingPathComponent("\(UUID().uuidString.prefix(6))-\(url.lastPathComponent)")
            }
            try fm.copyItem(at: url, to: dest)
        }
    }

    public func removeImports() {
        for u in imports { try? fm.removeItem(at: u) }
    }

    /// Imported photos in rotation; nil when there are none.
    public func nextImport() -> Data? {
        let list = imports
        guard !list.isEmpty else { return nil }
        let i = lock.withLock { () -> Int in defer { importCursor += 1 }; return importCursor % list.count }
        return try? Data(contentsOf: list[i])
    }

    // MARK: - Unlocked helpers

    private func listFiles() -> [StoredFile] {
        let keys: [URLResourceKey] = [.fileSizeKey, .creationDateKey]
        let urls = (try? fm.contentsOfDirectory(at: dcim, includingPropertiesForKeys: keys)) ?? []
        return urls.compactMap { u -> StoredFile? in
            let name = u.lastPathComponent
            guard name.hasPrefix("R"), name.hasSuffix(".JPG"), number(of: name) != nil else { return nil }
            let v = try? u.resourceValues(forKeys: Set(keys))
            return StoredFile(name: name, size: v?.fileSize ?? 0, date: v?.creationDate ?? Date(), url: u)
        }.sorted { $0.name < $1.name }
    }

    private func number(of name: String) -> Int? { Int(name.dropFirst().dropLast(4)) }

    private func nameAfter(_ files: [StoredFile]) -> String {
        let n = (files.compactMap { number(of: $0.name) }.max() ?? 10000) + 1
        return String(format: "R%07d.JPG", n)
    }

    @discardableResult
    private func saveLocked(_ data: Data) throws -> StoredFile {
        let name = nameAfter(listFiles())
        let url = dcim.appendingPathComponent(name)
        try data.write(to: url, options: .atomic)
        return StoredFile(name: name, size: data.count, date: Date(), url: url)
    }
}
