import Foundation
import Testing
@testable import ThetaCore

private func takeAndFinish(_ cam: Camera, _ clock: FakeClock, _ params: [String: Any] = [:], wait: TimeInterval = 2) -> Result {
    let id = exec(cam, "camera.takePicture", params).json["id"] as! String
    clock.advance(wait)
    return call(cam, "POST", "/osc/commands/status", ["id": id])
}

@Suite struct CaptureTests {
    @Test func z1CaptureFlow() throws {
        let (cam, clock, store) = try makeCamera(.z1) { $0.remainingSpaceBytes = 1_000_000_000 }
        let start = exec(cam, "camera.takePicture")
        #expect(start.json["state"] as? String == "inProgress")
        let id = try #require(start.json["id"] as? String)
        #expect(state(cam)["_captureStatus"] as? String == "shooting")

        clock.advance(1)
        #expect(call(cam, "POST", "/osc/commands/status", ["id": id]).json["state"] as? String == "inProgress")
        clock.advance(1)
        let done = call(cam, "POST", "/osc/commands/status", ["id": id])
        #expect(done.json["state"] as? String == "done")
        let url = "http://localhost:8080/files/150100525831424d42079d18e0b6c300/100RICOH/R0010001.JPG"
        #expect(done.results["fileUrl"] as? String == url)

        let file = call(cam, "GET", "/files/150100525831424d42079d18e0b6c300/100RICOH/R0010001.JPG")
        #expect(file.status == 200)
        #expect(file.bytes == tinyJPEG)
        #expect(store.files.count == 1)
        #expect(cam.settings.remainingSpaceBytes == 1_000_000_000 - Int64(tinyJPEG.count))
        let st = state(cam)
        #expect(st["_latestFileUrl"] as? String == url)
        #expect(st["_captureStatus"] as? String == "idle")
    }

    @Test func noHostFallsBack() throws {
        let (cam, clock, _) = try makeCamera(.z1)
        let id = exec(cam, "camera.takePicture", host: nil).json["id"] as! String
        clock.advance(2)
        let done = call(cam, "POST", "/osc/commands/status", ["id": id], host: nil)
        #expect((done.results["fileUrl"] as? String)?.hasPrefix("http://192.168.1.1/files/") == true)
    }

    @Test func sCaptureAndGetImage() throws {
        let (cam, clock, _) = try makeCamera(.s)
        let sid = exec(cam, "camera.startSession").results["sessionId"] as! String
        let done = takeAndFinish(cam, clock, ["sessionId": sid])
        #expect(done.results["fileUri"] as? String == "100RICOH/R0010001.JPG")
        #expect(state(cam)["_latestFileUri"] as? String == "100RICOH/R0010001.JPG")
        let full = exec(cam, "camera.getImage", ["fileUri": "100RICOH/R0010001.JPG"])
        #expect(full.bytes == tinyJPEG)
        let thumb = exec(cam, "camera.getImage", ["fileUri": "100RICOH/R0010001.JPG", "_type": "thumb"])
        #expect(thumb.bytes?.prefix(2) == Data([0xFF, 0xD8]))
        #expect(exec(cam, "camera.getImage", ["fileUri": "100RICOH/R0099999.JPG"]).errorCode == "invalidParameterValue")
    }

    @Test func hdrUsesLongerDuration() throws {
        let (cam, clock, _) = try makeCamera(.z1)
        _ = exec(cam, "camera.setOptions", ["options": ["_filter": "hdr"]])
        let id = exec(cam, "camera.takePicture").json["id"] as! String
        clock.advance(2)
        #expect(call(cam, "POST", "/osc/commands/status", ["id": id]).json["state"] as? String == "inProgress")
        clock.advance(2.1)
        #expect(call(cam, "POST", "/osc/commands/status", ["id": id]).json["state"] as? String == "done")
    }

    @Test func refusals() throws {
        let (cam, _, _) = try makeCamera(.z1) { $0.remainingSpaceBytes = 0 }
        let full = exec(cam, "camera.takePicture")
        #expect(full.status == 503)
        #expect(full.errorCode == "serviceUnavailable")
        #expect(full.errorMessage == "Storage full")

        cam.settings.remainingSpaceBytes = 1_000_000_000
        cam.settings.batteryPercent = 5
        cam.settings.refuseCaptureBelowPercent = 10
        #expect(exec(cam, "camera.takePicture").errorMessage == "Battery too low")

        cam.settings.refuseCaptureBelowPercent = 0
        cam.settings.cameraErrors = ["HIGH_TEMPERATURE"]
        #expect(exec(cam, "camera.takePicture").errorMessage == "Camera error: HIGH_TEMPERATURE")
        cam.settings.errorsBlockCapture = false
        #expect(exec(cam, "camera.takePicture").status == 200)
    }

    @Test func spaceNeverNegative() throws {
        let (cam, clock, _) = try makeCamera(.z1) { $0.remainingSpaceBytes = 500; $0.remainingPicturesOverride = 5 }
        _ = takeAndFinish(cam, clock)
        #expect(cam.settings.remainingSpaceBytes == 0)
    }

    @Test func listAndDelete() throws {
        let (cam, clock, _) = try makeCamera(.z1) { $0.remainingSpaceBytes = 100_000_000 }
        _ = takeAndFinish(cam, clock)
        _ = takeAndFinish(cam, clock)
        let list = exec(cam, "camera.listFiles", ["fileType": "image", "entryCount": 10])
        #expect(list.results["totalEntries"] as? Int == 2)
        let entries = list.results["entries"] as? [[String: Any]] ?? []
        #expect(entries.map { $0["name"] as? String } == ["R0010002.JPG", "R0010001.JPG"])  // newest first
        #expect((entries.first?["fileUrl"] as? String)?.hasSuffix("/100RICOH/R0010002.JPG") == true)
        #expect(entries.first?["size"] as? Int == tinyJPEG.count)

        #expect(exec(cam, "camera.delete", ["fileUrls": ["all"]]).status == 200)
        #expect(exec(cam, "camera.listFiles", ["fileType": "image", "entryCount": 10]).results["totalEntries"] as? Int == 0)
        #expect(cam.settings.remainingSpaceBytes == 100_000_000)
        #expect(exec(cam, "camera.delete", ["fileUrls": ["http://x/files/a/100RICOH/R0010009.JPG"]]).errorCode == "invalidParameterValue")
    }

    @Test func sListAndDeleteByUri() throws {
        let (cam, clock, _) = try makeCamera(.s)
        let sid = exec(cam, "camera.startSession").results["sessionId"] as! String
        _ = takeAndFinish(cam, clock, ["sessionId": sid])
        let list = exec(cam, "camera.listImages", ["entryCount": 10, "includeThumb": false])
        #expect(list.results["totalEntries"] as? Int == 1)
        #expect((list.results["entries"] as? [[String: Any]])?.first?["uri"] as? String == "100RICOH/R0010001.JPG")
        let meta = exec(cam, "camera.getMetadata", ["fileUri": "100RICOH/R0010001.JPG"])
        #expect((meta.results["exif"] as? [String: Any])?["Model"] as? String == "RICOH THETA S")
        #expect(exec(cam, "camera.delete", ["fileUri": "100RICOH/R0010001.JPG"]).status == 200)
        #expect(exec(cam, "camera._listAll", ["entryCount": 10]).results["totalEntries"] as? Int == 0)
    }

    @Test func faultCanTargetFileDownloads() throws {
        let (cam, clock, _) = try makeCamera(.z1)
        _ = takeAndFinish(cam, clock)
        cam.settings.failCommand = "/files"
        let r = call(cam, "GET", "/files/150100525831424d42079d18e0b6c300/100RICOH/R0010001.JPG")
        #expect(r.status == 503)
        #expect(r.errorCode == "serviceUnavailable")
    }

    @Test func uiDeleteRestoresSpace() throws {
        let (cam, clock, store) = try makeCamera(.z1) { $0.remainingSpaceBytes = 100_000_000; $0.failCommand = "camera.delete" }
        _ = takeAndFinish(cam, clock)
        cam.deleteFiles(["R0010001.JPG"])
        #expect(store.files.isEmpty)
        #expect(cam.settings.remainingSpaceBytes == 100_000_000)
    }

    @Test func cutDownloads() throws {
        let (cam, clock, _) = try makeCamera(.z1) { $0.cutDownloads = true }
        _ = takeAndFinish(cam, clock)
        let r = call(cam, "GET", "/files/150100525831424d42079d18e0b6c300/100RICOH/R0010001.JPG")
        guard case .bytes(_, _, let d, let cut) = r.outcome.reply else { Issue.record("expected bytes"); return }
        #expect(cut == d.count / 2)
    }

    @Test func preexistingFiles() throws {
        let (cam, _, store) = try makeCamera(.z1) { $0.preexistingFiles = 3 }
        #expect(store.files.count == 3)
        cam.settings.preexistingFiles = 5
        #expect(store.files.count == 5)
    }

    @Test func importedImagesUsedForCaptures() throws {
        let (cam, clock, store) = try makeCamera(.z1)
        let src = tempDir().appendingPathComponent("mine.jpg")
        try Data([0xFF, 0xD8, 9, 9, 0xFF, 0xD9]).write(to: src)
        try store.importImage(from: src)
        _ = takeAndFinish(cam, clock)
        #expect(store.data(named: "R0010001.JPG") == Data([0xFF, 0xD8, 9, 9, 0xFF, 0xD9]))
    }

    @Test func livePreview() throws {
        let (cam, clock, _) = try makeCamera(.z1) { $0.previewStopAfterSec = 5 }
        let r = exec(cam, "camera.getLivePreview")
        guard case .stream(let boundary, let next) = r.outcome.reply else { Issue.record("expected stream"); return }
        #expect(boundary == "---osclivepreview---")
        guard case .frame(let jpeg, let wait) = next() else { Issue.record("expected frame"); return }
        #expect(imageSize(jpeg)! == (1024, 512))
        #expect(abs(wait - 0.1) < 0.0001)
        cam.settings.previewFrozen = true
        if case .wait = next() {} else { Issue.record("expected wait while frozen") }
        clock.advance(6)
        if case .end = next() {} else { Issue.record("expected end after stop time") }
    }

    @Test func sLivePreviewNeedsSession() throws {
        let (cam, _, _) = try makeCamera(.s)
        #expect(exec(cam, "camera._getLivePreview").errorCode == "invalidSessionID")
        let sid = exec(cam, "camera.startSession").results["sessionId"] as! String
        if case .stream = exec(cam, "camera._getLivePreview", ["sessionId": sid]).outcome.reply {} else { Issue.record("expected stream") }
    }
}
