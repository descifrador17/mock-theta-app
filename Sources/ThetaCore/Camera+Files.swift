import CoreGraphics
import Foundation
import ImageIO

// Capture, files, listing and live view.
extension Camera {
    private static let stampFormat: DateFormatter = formatter("yyyy-MM-dd HH:mm:ss")
    private static let clockFormat: DateFormatter = formatter("HH:mm:ss.S")
    private static let listFormat: DateFormatter = formatter("yyyy:MM:dd HH:mm:ssxxx")
    private static let exifFormat: DateFormatter = formatter("yyyy:MM:dd HH:mm:ss")

    private static func formatter(_ f: String) -> DateFormatter {
        let d = DateFormatter()
        d.locale = Locale(identifier: "en_US_POSIX")
        d.dateFormat = f
        return d
    }

    // MARK: - Capture

    func fillPreexisting() {
        guard current.preexistingFiles > store.files.count else { return }
        try? store.fill(to: current.preexistingFiles) { generatedImage(number: 0, hdr: false) }
        changed = true
    }

    func generatedImage(number: Int, hdr: Bool) -> Data {
        if let makeImage { return makeImage(number, hdr) }
        let (w, h) = current.model.stillSize
        var stamp = "MOCK THETA · #\(number) · \(Self.stampFormat.string(from: now()))"
        if hdr { stamp += " · HDR" }
        return EquirectImage.jpeg(EquirectImage.scene(width: w, height: h, stamp: stamp), model: current.model.modelName)
    }

    /// Finishes every capture whose shooting time has passed: writes the file and drains storage.
    func completeDueCaptures() {
        for (id, c) in captures where c.file == nil && now().timeIntervalSince(c.started) >= c.duration {
            let number = (Int(store.nextName().dropFirst().dropLast(4)) ?? 10001) - 10000
            let data = (current.useImportedImages ? store.nextImport() : nil) ?? generatedImage(number: number, hdr: c.hdr)
            guard let f = try? store.save(data) else { continue }
            captures[id]?.file = f.name
            current.remainingSpaceBytes = max(0, current.remainingSpaceBytes - Int64(f.size))
            if let o = current.remainingPicturesOverride { current.remainingPicturesOverride = max(0, o - 1) }
            latestFile = f.name
            fingerprint += 1
            changed = true
        }
    }

    private func takePicture(_ name: String) -> Outcome {
        if current.remainingPictures <= 0 { return error(name, .serviceUnavailable, "Storage full") }
        if current.batteryPercent < current.refuseCaptureBelowPercent { return error(name, .serviceUnavailable, "Battery too low") }
        if current.errorsBlockCapture, let e = current.cameraErrors.first {
            return error(name, .serviceUnavailable, "Camera error: \(e)")
        }
        commandCounter += 1
        let id = "\(commandCounter)"
        let hdr = (options["_filter"] as? String) == "hdr"
        captures[id] = Capture(id: id, started: now(), duration: hdr ? current.hdrCaptureSeconds : current.captureSeconds, hdr: hdr)
        fingerprint += 1
        changed = true
        return json(200, ["name": name, "state": "inProgress", "id": id, "progress": ["completion": 0]])
    }

    func status(_ id: String, host: String) -> Outcome {
        let name = "camera.takePicture"
        guard let c = captures[id] else { return error(name, .invalidParameterValue, "Unknown command id \(id)") }
        if let file = c.file {
            let results: [String: Any] = api21 ? ["fileUrl": fileURL(file, host: host)] : ["fileUri": fileURI(file)]
            return json(200, ["name": name, "state": "done", "id": id, "results": results])
        }
        let completion = c.duration > 0 ? min(0.99, now().timeIntervalSince(c.started) / c.duration) : 0
        return json(200, ["name": name, "state": "inProgress", "id": id, "progress": ["completion": completion]])
    }

    // MARK: - Files

    func fileDownload(_ path: String) -> Outcome {
        let name = (path as NSString).lastPathComponent
        guard let data = store.data(named: name) else {
            return Outcome(reply: .bytes(status: 404, contentType: "text/plain", Data("Not Found".utf8), cutAt: nil))
        }
        return image(data)
    }

    private func image(_ data: Data) -> Outcome {
        Outcome(reply: .bytes(status: 200, contentType: "image/jpeg", data, cutAt: current.cutDownloads ? data.count / 2 : nil))
    }

    /// "100RICOH/R0010001.JPG" or a full fileUrl → "R0010001.JPG".
    private func fileName(_ ref: Any?) -> String? {
        guard let s = ref as? String, !s.isEmpty else { return nil }
        return (s as NSString).lastPathComponent
    }

    func fileCommand(_ name: String, _ p: [String: Any], host: String) -> Outcome {
        switch name {
        case "camera.takePicture":
            return takePicture(name)
        case "camera.getLivePreview", "camera._getLivePreview":
            return livePreview()
        case "camera.getImage":
            guard let f = fileName(p["fileUri"]), let data = store.data(named: f) else {
                return error(name, .invalidParameterValue, "No such file")
            }
            if (p["_type"] as? String) == "thumb" { return image(EquirectImage.thumbnail(data, maxWidth: 640) ?? data) }
            return image(data)
        case "camera.getMetadata":
            guard let f = fileName(p["fileUri"]), let file = store.file(named: f), let data = store.data(named: f) else {
                return error(name, .invalidParameterValue, "No such file")
            }
            let (w, h) = dimensions(data)
            return done(name, [
                "exif": ["Make": "RICOH", "Model": current.model.modelName, "ImageWidth": w, "ImageLength": h,
                         "DateTimeOriginal": Self.exifFormat.string(from: file.date)],
                "xmp": ["ProjectionType": "equirectangular", "FullPanoWidthPixels": w, "FullPanoHeightPixels": h],
            ])
        case "camera.listImages", "camera._listAll", "camera.listFiles":
            if (p["fileType"] as? String) == "video" { return done(name, ["entries": [], "totalEntries": 0]) }
            let all = store.files.reversed()  // newest first, like the camera
            let start = p["startPosition"] as? Int ?? 0
            let count = p["entryCount"] as? Int ?? all.count
            let page = all.dropFirst(start).prefix(max(0, count))
            let entries = page.map { f -> [String: Any] in
                let (w, h) = dimensions(store.data(named: f.name) ?? Data())
                var e: [String: Any] = ["name": f.name, "size": f.size, "dateTimeZone": Self.listFormat.string(from: f.date),
                                        "width": w, "height": h]
                if name == "camera.listFiles" {
                    e["fileUrl"] = fileURL(f.name, host: host)
                    e["isProcessed"] = true
                    e["previewUrl"] = ""
                } else {
                    e["uri"] = fileURI(f.name)
                }
                return e
            }
            return done(name, ["entries": entries, "totalEntries": all.count])
        case "camera.delete":
            var names: [String]
            if let urls = p["fileUrls"] as? [String] {
                names = urls.contains("all") || urls.contains("image") ? store.files.map(\.name) : urls.compactMap(fileName)
            } else if let f = fileName(p["fileUri"]) {
                names = [f]
            } else {
                return error(name, .missingParameter, "fileUri or fileUrls is required")
            }
            guard names.allSatisfy({ store.file(named: $0) != nil }) else {
                return error(name, .invalidParameterValue, "No such file")
            }
            removeFiles(names)
            return done(name)
        default:
            return error(name, .disabledCommand, "\(name) is not supported by this mock")
        }
    }

    /// Deletes from the card and gives the space back (used by the app's Files list).
    public func deleteFiles(_ names: [String]) {
        lock.lock()
        removeFiles(names)
        lock.unlock()
        onChange?()
    }

    private func removeFiles(_ names: [String]) {
        for n in names {
            guard let f = store.delete(named: n) else { continue }
            current.remainingSpaceBytes = min(current.totalSpaceBytes, current.remainingSpaceBytes + Int64(f.size))
            if let o = current.remainingPicturesOverride { current.remainingPicturesOverride = o + 1 }
            if latestFile == n { latestFile = nil }
        }
        fingerprint += 1
        changed = true
    }

    private func dimensions(_ data: Data) -> (Int, Int) {
        if let src = CGImageSourceCreateWithData(data as CFData, nil),
           let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
           let w = props[kCGImagePropertyPixelWidth] as? Int, let h = props[kCGImagePropertyPixelHeight] as? Int {
            return (w, h)
        }
        return current.model.stillSize
    }

    // MARK: - Live view

    private func livePreview() -> Outcome {
        let size = current.model.previewSize
        if previewScene == nil { previewScene = EquirectImage.scene(width: size.width, height: size.height, stamp: nil) }
        let scene = previewScene!
        let started = now()
        return Outcome(reply: .stream(boundary: "---osclivepreview---", next: { [weak self] in
            guard let self else { return .end }
            let s = self.settings
            let elapsed = self.now().timeIntervalSince(started)
            if s.previewStopAfterSec > 0 && elapsed >= Double(s.previewStopAfterSec) { return .end }
            if s.previewFrozen { return .wait(0.2) }
            let frame = EquirectImage.previewFrame(scene: scene, width: size.width, height: size.height,
                                                   yaw: elapsed * 0.05, clock: Self.clockFormat.string(from: self.now()))
            return .frame(frame, next: 1.0 / Double(max(1, s.previewFPS)))
        }))
    }
}
