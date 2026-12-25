import Foundation

/// A one-shot, in-memory observation, not a verified control connection.
public struct EarbudInspection: Equatable, Sendable {
    public enum ControlService: Sendable {
        case notChecked, notVisible, ambiguous, incomplete, channelsPresent
    }
    public enum VendorProbe: Sendable {
        case notAttempted, unavailable, noResponse, differentModel, verified
    }
    public let vendorProbe: VendorProbe
    public let vendorBattery: BatteryState?
    public let observedNoiseMode: NoiseMode?
    public let observedEQPreset: EQPreset?
    public let serviceInventory: [EarbudGattService]
    public let controlDetail: String?
    public let deviceName: String?
    public let controlService: ControlService
    /// The standard GATT Battery Level is a single device reading, never a guessed part.
    public let batteryPercent: Int?
    public let firmwareRevision: String?
    public let checkedAt: Date

    init(deviceName: String?, controlService: ControlService, batteryPercent: Int?,
         firmwareRevision: String?, checkedAt: Date = Date(),
         vendorProbe: VendorProbe = .notAttempted, vendorSnapshot: EarbudSnapshot? = nil,
         serviceInventory: [EarbudGattService] = [], controlDetail: String? = nil) {
        self.deviceName = deviceName
        self.controlService = controlService
        self.batteryPercent = batteryPercent.flatMap { (0...100).contains($0) ? $0 : nil }
        self.firmwareRevision = firmwareRevision
        self.checkedAt = checkedAt
        self.vendorProbe = vendorProbe
        self.vendorBattery = vendorSnapshot.flatMap { $0.capabilities.contains(.battery) ? $0.battery : nil }
        self.observedNoiseMode = vendorSnapshot?.noiseMode
        self.observedEQPreset = vendorSnapshot?.eqPreset
        self.serviceInventory = serviceInventory
        self.controlDetail = controlDetail
    }
}

/// Only the two optional, read-only SIG characteristics used by the inspector.
/// Never request serial numbers, device IDs or all Device Information values.
enum InspectionReading {
    static func battery(_ data: Data?) -> Int? {
        guard let data, data.count == 1, let level = data.first, level <= 100 else { return nil }
        return Int(level)
    }

    static func firmware(_ data: Data?) -> String? {
        guard let data, (1...64).contains(data.count),
              let value = String(data: data, encoding: .utf8),
              value.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) &&
                  !CharacterSet.newlines.contains($0) }) else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty ? nil : trimmed
    }
}

@MainActor protocol EarbudInspectionTransport: EarbudTransport {
    func inspect() async throws -> EarbudInspection
}

struct EarbudInspectionConnection: Sendable {
    let inspection: EarbudInspection
    let snapshot: EarbudSnapshot?
}

@MainActor protocol EarbudProbingTransport: EarbudTransport {
    func probe() async throws -> EarbudInspectionConnection
}

@MainActor protocol EarbudStrengthTransport: EarbudTransport {
    func setNoiseStrength(_ strength: ANCStrength) async throws -> EarbudSnapshot
}

@MainActor protocol EarbudAir5ProFeatureTransport: EarbudTransport {
    func setAir5ProToggle(_ feature: Air5ProToggle, enabled: Bool) async throws -> EarbudSnapshot
    func setCustomEqualizer(_ id: UInt8, gains: [Int]) async throws -> EarbudSnapshot
    func setGestureAssignment(_ id: String, action: String) async throws -> EarbudSnapshot
    func runFitTest() async throws -> EarbudSnapshot
    func cancelFitTest()
    func runLocator(confirmedOutOfEar: Bool) async throws -> EarbudSnapshot
    func stopLocator()
}

@MainActor protocol EarbudSessionMonitoring: AnyObject {
    var onInvalidation: (@MainActor (Error) -> Void)? { get set }
}
