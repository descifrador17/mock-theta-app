import Foundation

public enum ThetaModel: String, Codable, CaseIterable, Identifiable {
    case s, sc, v, z1, x, sc2

    public var id: String { rawValue }

    public var modelName: String {
        switch self {
        case .s: "RICOH THETA S"
        case .sc: "RICOH THETA SC"
        case .v: "RICOH THETA V"
        case .z1: "RICOH THETA Z1"
        case .x: "RICOH THETA X"
        case .sc2: "RICOH THETA SC2"
        }
    }

    /// THETA S and SC speak Web API 2.0 (sessions, fileUri) until a client sets clientVersion 2.
    public var usesAPI21: Bool { self != .s && self != .sc }

    public var stillSize: (width: Int, height: Int) {
        switch self {
        case .z1: (6720, 3360)
        case .x: (5504, 2752)
        default: (5376, 2688)
        }
    }

    public var previewSize: (width: Int, height: Int) { usesAPI21 ? (1024, 512) : (640, 320) }

    public var approxFileBytes: Int {
        switch self {
        case .s, .sc: 3_500_000
        case .v, .sc2: 4_000_000
        case .z1: 7_000_000
        case .x: 5_000_000
        }
    }

    // Mock values: plausible, not taken from real units.
    public var defaultSerial: String {
        switch self {
        case .s: "00012345"
        case .sc: "00112345"
        case .v: "00123456"
        case .z1: "10012345"
        case .x: "12345678"
        case .sc2: "40012345"
        }
    }

    public var defaultFirmware: String {
        switch self {
        case .s: "01.82"
        case .sc: "01.51"
        case .v: "3.82.1"
        case .z1: "3.01.1"
        case .x: "2.63.0"
        case .sc2: "06.21"
        }
    }

    public var ssidPrefix: String {
        switch self {
        case .s: "THETAXS"
        case .sc: "THETAXN"
        case .v: "THETAYL"
        case .z1: "THETAYN"
        case .x: "THETAYR"
        case .sc2: "THETAYP"
        }
    }
}

public enum BatteryState: String, Codable, CaseIterable {
    case charging, charged, disconnect
}

public enum OSCErrorCode: String, Codable, CaseIterable {
    case unknownCommand, disabledCommand, missingParameter, invalidParameterName, invalidSessionID,
         invalidParameterValue, corruptedFile, cameraInExclusiveUse, powerOffSequenceRunning,
         invalidFileFormat, serviceUnavailable, canceledShooting, unexpected

    public var httpStatus: Int {
        switch self {
        case .unknownCommand, .missingParameter, .invalidParameterName, .invalidParameterValue, .cameraInExclusiveUse: 400
        case .disabledCommand, .invalidSessionID, .corruptedFile, .powerOffSequenceRunning, .invalidFileFormat, .canceledShooting: 403
        case .serviceUnavailable, .unexpected: 503
        }
    }
}

/// `_cameraError` values THETA Z1/X report in /osc/state.
public let knownCameraErrors = [
    "NO_MEMORY", "FILE_NUMBER_OVER", "NO_DATE_SETTING", "READ_ERROR", "NOT_SUPPORTED_MEDIA_TYPE",
    "NOT_SUPPORTED_FILE_SYSTEM", "MEDIA_NOT_READY", "NOT_ENOUGH_BATTERY", "INVALID_FILE", "PLUGIN_BOOT_ERROR",
    "IN_PROGRESS_ERROR", "CANNOT_RECORDING", "CANNOT_RECORD_LOWBAT", "CAPTURE_HW_FAILED", "CAPTURE_SW_FAILED",
    "INTERNAL_MEM_ACCESS_FAIL", "UNEXPECTED_ERROR", "BATTERY_CHARGE_FAIL", "HIGH_TEMPERATURE_WARNING",
    "HIGH_TEMPERATURE", "BATTERY_HIGH_TEMPERATURE", "COMPASS_CALIBRATION",
]

/// Every test condition the tester can change. Persisted as JSON.
public struct MockSettings: Codable, Equatable {
    // Camera
    public var model: ThetaModel = .z1
    public var serial = ThetaModel.z1.defaultSerial
    public var firmware = ThetaModel.z1.defaultFirmware
    public var bluetoothAdvertising = true
    // Power
    public var cameraOn = true
    public var batteryPercent = 80
    public var batteryState: BatteryState = .disconnect
    public var refuseCaptureBelowPercent = 0
    // Storage
    public var totalSpaceBytes: Int64 = 19_000_000_000
    public var remainingSpaceBytes: Int64 = 15_000_000_000
    public var remainingPicturesOverride: Int? = nil
    public var preexistingFiles = 0
    // Errors
    public var cameraErrors: [String] = []
    public var errorsBlockCapture = true
    // Faults
    public var responseDelayMs = 0
    public var failureRatePercent = 0
    public var failCommand = ""
    public var failCode: OSCErrorCode = .serviceUnavailable
    public var hangCommand = ""
    public var cutDownloads = false
    public var sessionTimeoutSec = 180
    public var cameraBusy = false
    // Capture
    public var captureSeconds = 1.5
    public var hdrCaptureSeconds = 4.0
    public var useImportedImages = true
    // Live view
    public var previewFPS = 10
    public var previewStopAfterSec = 0
    public var previewFrozen = false

    public init() {}

    public var remainingPictures: Int {
        remainingPicturesOverride ?? max(0, Int(remainingSpaceBytes / Int64(model.approxFileBytes)))
    }
}

public enum Preset: String, CaseIterable, Identifiable {
    case normal, lowBattery, deadCamera, storageAlmostFull, storageFull, overheating, slowCamera, flaky, liveViewDrops

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .normal: "Normal"
        case .lowBattery: "Low battery"
        case .deadCamera: "Dead camera"
        case .storageAlmostFull: "Storage almost full"
        case .storageFull: "Storage full"
        case .overheating: "Overheating"
        case .slowCamera: "Slow camera"
        case .flaky: "Flaky"
        case .liveViewDrops: "Live view drops"
        }
    }

    /// Resets power, storage and fault controls to normal, then applies this preset.
    /// Model, serial, firmware, capture timing, live-view fps and Bluetooth are left alone.
    public func apply(to s: inout MockSettings) {
        s.cameraOn = true
        s.batteryPercent = 80
        s.batteryState = .disconnect
        s.refuseCaptureBelowPercent = 0
        s.remainingSpaceBytes = min(15_000_000_000, s.totalSpaceBytes)
        s.remainingPicturesOverride = nil
        s.cameraErrors = []
        s.responseDelayMs = 0
        s.failureRatePercent = 0
        s.failCommand = ""
        s.hangCommand = ""
        s.cutDownloads = false
        s.cameraBusy = false
        s.previewStopAfterSec = 0
        s.previewFrozen = false

        switch self {
        case .normal: break
        case .lowBattery: s.batteryPercent = 5
        case .deadCamera: s.cameraOn = false; s.batteryPercent = 0
        case .storageAlmostFull: s.remainingSpaceBytes = Int64(3 * s.model.approxFileBytes)
        case .storageFull: s.remainingSpaceBytes = 0; s.cameraErrors = ["NO_MEMORY"]
        case .overheating: s.cameraErrors = ["HIGH_TEMPERATURE"]
        case .slowCamera: s.responseDelayMs = 2000
        case .flaky: s.failureRatePercent = 30
        case .liveViewDrops: s.previewStopAfterSec = 5
        }
    }
}
