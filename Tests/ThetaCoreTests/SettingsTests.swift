import Foundation
import Testing
@testable import ThetaCore

@Suite struct SettingsTests {
    @Test func remainingPicturesDerived() {
        var s = MockSettings()
        s.model = .z1
        s.remainingSpaceBytes = 70_000_000
        #expect(s.remainingPictures == 10)
        s.remainingPicturesOverride = 3
        #expect(s.remainingPictures == 3)
    }

    @Test func presetStorageAlmostFull() {
        var s = MockSettings()
        s.model = .z1
        Preset.storageAlmostFull.apply(to: &s)
        #expect(s.remainingPictures == 3)
    }

    @Test func presetResetsFaults() {
        var s = MockSettings()
        s.model = .s
        s.responseDelayMs = 2000
        s.cameraErrors = ["HIGH_TEMPERATURE"]
        Preset.lowBattery.apply(to: &s)
        #expect(s.responseDelayMs == 0)
        #expect(s.cameraErrors.isEmpty)
        #expect(s.batteryPercent == 5)
        #expect(s.model == .s)
    }

    @Test func presetStorageFullAndDeadCamera() {
        var s = MockSettings()
        Preset.storageFull.apply(to: &s)
        #expect(s.remainingPictures == 0)
        #expect(s.cameraErrors == ["NO_MEMORY"])
        Preset.deadCamera.apply(to: &s)
        #expect(s.cameraOn == false)
        #expect(s.batteryPercent == 0)
    }

    @Test func codableRoundTrip() throws {
        var s = MockSettings()
        s.model = .x
        s.cameraErrors = ["NO_MEMORY"]
        s.remainingPicturesOverride = 7
        let back = try JSONDecoder().decode(MockSettings.self, from: JSONEncoder().encode(s))
        #expect(back == s)
    }

    @Test func errorStatuses() {
        #expect(OSCErrorCode.invalidSessionID.httpStatus == 403)
        #expect(OSCErrorCode.serviceUnavailable.httpStatus == 503)
        #expect(OSCErrorCode.unknownCommand.httpStatus == 400)
        #expect(OSCErrorCode.cameraInExclusiveUse.httpStatus == 400)
    }

    @Test func modelTable() {
        #expect(ThetaModel.s.modelName == "RICOH THETA S")
        #expect(ThetaModel.sc2.modelName == "RICOH THETA SC2")
        #expect(ThetaModel.s.usesAPI21 == false)
        #expect(ThetaModel.z1.usesAPI21 == true)
        #expect(ThetaModel.z1.stillSize.width == 6720)
        #expect(ThetaModel.s.previewSize.width == 640)
    }
}
