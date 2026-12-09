import Foundation
import Testing
@testable import ThetaCore

@Suite struct CameraTests {
    @Test func infoPerModel() throws {
        let (z1, _, _) = try makeCamera(.z1)
        let info = call(z1, "GET", "/osc/info").json
        #expect(info["model"] as? String == "RICOH THETA Z1")
        #expect(info["manufacturer"] as? String == "RICOH")
        #expect(info["serialNumber"] as? String == "10012345")
        #expect(info["apiLevel"] as? [Int] == [2])
        let (s, _, _) = try makeCamera(.s)
        #expect(call(s, "GET", "/osc/info").json["apiLevel"] as? [Int] == [1, 2])
    }

    @Test func stateBattery() throws {
        let (z1, _, _) = try makeCamera(.z1) { $0.batteryPercent = 42; $0.cameraErrors = ["HIGH_TEMPERATURE"]; $0.batteryState = .charging }
        let st = state(z1)
        #expect(st["batteryLevel"] as? Double == 0.42)
        #expect(st["_batteryState"] as? String == "charging")
        #expect(st["_cameraError"] as? [String] == ["HIGH_TEMPERATURE"])
        #expect(st["storageUri"] as? String == "http://localhost:8080/files/150100525831424d42079d18e0b6c300/")
        let (s, _, _) = try makeCamera(.s) { $0.batteryPercent = 42 }
        #expect(state(s)["batteryLevel"] as? Double == 0.33)
    }

    @Test func batteryLevelIsCleanJSON() throws {
        let (cam, _, _) = try makeCamera(.z1) { $0.batteryPercent = 5 }
        guard case .json(_, let body) = call(cam, "POST", "/osc/state").outcome.reply else { Issue.record("expected json"); return }
        let text = String(decoding: body, as: UTF8.self)
        #expect(text.range(of: #""batteryLevel":0\.05[,}]"#, options: .regularExpression) != nil, "got \(text)")
    }

    @Test func fingerprintChangesOnSettings() throws {
        let (cam, _, _) = try makeCamera()
        let fp1 = call(cam, "POST", "/osc/state").json["fingerprint"] as? String
        cam.settings.batteryPercent = 10
        let fp2 = call(cam, "POST", "/osc/state").json["fingerprint"] as? String
        #expect(fp1 != nil && fp1 != fp2)
        let upd = call(cam, "POST", "/osc/checkForUpdates", ["stateFingerprint": fp1!]).json
        #expect(upd["stateFingerprint"] as? String == fp2)
        #expect(upd["throttleTimeout"] as? Int == 60)
    }

    @Test func thetaSSessionRules() throws {
        let (cam, clock, _) = try makeCamera(.s)
        let noSession = exec(cam, "camera.takePicture")
        #expect(noSession.status == 403)
        #expect(noSession.errorCode == "invalidSessionID")

        let start = exec(cam, "camera.startSession")
        #expect(start.results["sessionId"] as? String == "SID_0001")
        #expect(start.results["timeout"] as? Int == 180)
        #expect(exec(cam, "camera.getOptions", ["sessionId": "SID_0001", "optionNames": ["remainingPictures"]]).status == 200)

        clock.advance(181)
        #expect(exec(cam, "camera.getOptions", ["sessionId": "SID_0001", "optionNames": ["remainingPictures"]]).errorCode == "invalidSessionID")

        let sid = exec(cam, "camera.startSession").results["sessionId"] as! String
        #expect(exec(cam, "camera.closeSession", ["sessionId": sid]).status == 200)
        #expect(exec(cam, "camera.getOptions", ["sessionId": sid, "optionNames": ["remainingPictures"]]).errorCode == "invalidSessionID")

        cam.settings.cameraBusy = true
        let busy = exec(cam, "camera.startSession")
        #expect(busy.status == 400)
        #expect(busy.errorCode == "cameraInExclusiveUse")
    }

    @Test func clientVersion2SwitchesS() throws {
        let (cam, _, _) = try makeCamera(.s)
        let sid = exec(cam, "camera.startSession").results["sessionId"] as! String
        #expect(exec(cam, "camera.setOptions", ["sessionId": sid, "options": ["clientVersion": 2]]).status == 200)
        let r = exec(cam, "camera.getOptions", ["optionNames": ["clientVersion"]])
        #expect(r.status == 200)
        #expect((r.results["options"] as? [String: Any])?["clientVersion"] as? Int == 2)
        #expect(state(cam)["_apiVersion"] as? Int == 2)
    }

    @Test func undocumentedIsFlagged() throws {
        let (cam, _, _) = try makeCamera(.z1)
        let r = exec(cam, "camera.startSession")
        #expect(r.status == 200)
        #expect(r.outcome.flag == "not documented for RICOH THETA Z1")
        #expect(r.outcome.command == "camera.startSession")
        #expect(exec(cam, "camera.getOptions", ["optionNames": ["captureMode"]]).outcome.flag == nil)
    }

    @Test func unknownAndMalformed() throws {
        let (cam, _, _) = try makeCamera()
        let fly = exec(cam, "camera.fly")
        #expect(fly.status == 400)
        #expect(fly.errorCode == "unknownCommand")
        let bad = call(cam, "POST", "/osc/commands/execute", "{")
        #expect(bad.status == 400)
        #expect(bad.errorCode == "invalidParameterValue")
        let noName = call(cam, "POST", "/osc/commands/execute", [String: Any]())
        #expect(noName.status == 400)
        #expect(noName.errorCode == "unknownCommand")
        #expect(call(cam, "GET", "/nope").status == 404)
    }

    @Test func optionsLive() throws {
        let (cam, _, _) = try makeCamera(.z1) { $0.remainingSpaceBytes = 70_000_000; $0.totalSpaceBytes = 19_000_000_000 }
        let r = exec(cam, "camera.getOptions", ["optionNames": ["remainingPictures", "remainingSpace", "totalSpace", "captureMode", "bogus"]])
        let o = r.results["options"] as? [String: Any] ?? [:]
        #expect(o["remainingPictures"] as? Int == 10)
        #expect(o["remainingSpace"] as? Int64 == 70_000_000)
        #expect(o["totalSpace"] as? Int64 == 19_000_000_000)
        #expect(o["captureMode"] as? String == "image")
        #expect(o["bogus"] == nil)
        #expect(exec(cam, "camera.setOptions", ["options": ["_filter": "hdr"]]).status == 200)
        let f = exec(cam, "camera.getOptions", ["optionNames": ["_filter"]]).results["options"] as? [String: Any]
        #expect(f?["_filter"] as? String == "hdr")
        #expect(exec(cam, "camera.getOptions").errorCode == "missingParameter")
    }

    @Test func faults() throws {
        let (cam, _, _) = try makeCamera(.z1, random: { 0.1 }) {
            $0.failCommand = "camera.getOptions"
            $0.failCode = .cameraInExclusiveUse
        }
        let forced = exec(cam, "camera.getOptions", ["optionNames": ["captureMode"]])
        #expect(forced.status == 400)
        #expect(forced.errorCode == "cameraInExclusiveUse")

        cam.settings.failCommand = ""
        cam.settings.failureRatePercent = 30
        let random = call(cam, "POST", "/osc/state")
        #expect(random.status == 503)
        #expect(random.errorCode == "serviceUnavailable")

        cam.settings.failureRatePercent = 0
        cam.settings.responseDelayMs = 2000
        #expect(call(cam, "GET", "/osc/info").outcome.delay == 2)

        cam.settings.hangCommand = "/osc/info"
        if case .hang = call(cam, "GET", "/osc/info").outcome.reply {} else { Issue.record("expected hang") }
    }

    @Test func modelSwitchClearsSessions() throws {
        let (cam, _, _) = try makeCamera(.s)
        let sid = exec(cam, "camera.startSession").results["sessionId"] as! String
        cam.settings.model = .sc
        #expect(exec(cam, "camera.getOptions", ["sessionId": sid, "optionNames": ["captureMode"]]).errorCode == "invalidSessionID")
    }
}
