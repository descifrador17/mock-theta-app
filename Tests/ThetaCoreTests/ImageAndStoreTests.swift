import Foundation
import ImageIO
import Testing
@testable import ThetaCore

func tempDir() -> URL {
    let u = FileManager.default.temporaryDirectory.appendingPathComponent("mocktheta-\(UUID().uuidString)")
    try! FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
    return u
}

func imageSize(_ data: Data) -> (Int, Int)? {
    guard let src = CGImageSourceCreateWithData(data as CFData, nil),
          let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return nil }
    return (img.width, img.height)
}

@Suite struct ImageAndStoreTests {
    @Test func jpegHasPanoMetadata() throws {
        let data = EquirectImage.jpeg(EquirectImage.scene(width: 400, height: 200, stamp: "#1"), model: "RICOH THETA Z1")
        let src = try #require(CGImageSourceCreateWithData(data as CFData, nil))
        let meta = try #require(CGImageSourceCopyMetadataAtIndex(src, 0, nil))
        let proj = CGImageMetadataCopyStringValueWithPath(meta, nil, "GPano:ProjectionType" as CFString) as String?
        #expect(proj == "equirectangular")
        let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any]
        let tiff = props?[kCGImagePropertyTIFFDictionary] as? [CFString: Any]
        #expect(tiff?[kCGImagePropertyTIFFMake] as? String == "RICOH")
        #expect(tiff?[kCGImagePropertyTIFFModel] as? String == "RICOH THETA Z1")
        #expect(imageSize(data)! == (400, 200))
    }

    @Test func stampChangesPixels() {
        let a = EquirectImage.jpeg(EquirectImage.scene(width: 400, height: 200, stamp: "#1"), model: "M")
        let b = EquirectImage.jpeg(EquirectImage.scene(width: 400, height: 200, stamp: "#2"), model: "M")
        #expect(a != b)
    }

    @Test func previewFrameSizeAndShift() {
        let scene = EquirectImage.scene(width: 128, height: 64, stamp: nil)
        let f0 = EquirectImage.previewFrame(scene: scene, width: 128, height: 64, yaw: 0, clock: "00:00:00.0")
        let f1 = EquirectImage.previewFrame(scene: scene, width: 128, height: 64, yaw: 0.25, clock: "00:00:00.0")
        #expect(f0 != f1)
        #expect(imageSize(f0)! == (128, 64))
    }

    @Test func thumbnailIsSmaller() throws {
        let data = EquirectImage.jpeg(EquirectImage.scene(width: 1000, height: 500, stamp: nil), model: "M")
        let thumb = try #require(EquirectImage.thumbnail(data, maxWidth: 200))
        #expect(imageSize(thumb)! == (200, 100))
    }

    @Test func storeNaming() throws {
        let store = try FileStore(root: tempDir())
        #expect(store.nextName() == "R0010001.JPG")
        let f = try store.save(Data([1, 2, 3]))
        #expect(f.name == "R0010001.JPG")
        #expect(f.size == 3)
        #expect(store.nextName() == "R0010002.JPG")
        #expect(store.data(named: "R0010001.JPG") == Data([1, 2, 3]))
    }

    @Test func storeDeleteAndFill() throws {
        let store = try FileStore(root: tempDir())
        try store.fill(to: 3) { Data(count: 10) }
        #expect(store.files.count == 3)
        let gone = store.delete(named: "R0010002.JPG")
        #expect(gone?.size == 10)
        #expect(store.files.map(\.name) == ["R0010001.JPG", "R0010003.JPG"])
        #expect(store.delete(named: "nope.JPG") == nil)
        #expect(store.deleteAll().count == 2)
        #expect(store.files.isEmpty)
    }

    @Test func importsRoundRobin() throws {
        let dir = tempDir()
        let store = try FileStore(root: dir)
        let a = dir.appendingPathComponent("a.jpg"), b = dir.appendingPathComponent("b.jpg")
        try Data("A".utf8).write(to: a)
        try Data("B".utf8).write(to: b)
        try store.importImage(from: a)
        try store.importImage(from: b)
        #expect(store.imports.count == 2)
        #expect(store.nextImport() == Data("A".utf8))
        #expect(store.nextImport() == Data("B".utf8))
        #expect(store.nextImport() == Data("A".utf8))
        store.removeImports()
        #expect(store.nextImport() == nil)
    }
}
