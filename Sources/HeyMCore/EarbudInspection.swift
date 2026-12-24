import Foundation

/// A one-shot, in-memory observation, not a verified control connection.
public struct EarbudInspection: Equatable, Sendable {
    public enum ControlService: Sendable {
        case notChecked, notVisible, ambiguous, incomplete, channelsPresent
    }
    public let deviceName: String?
    public let controlService: ControlService
    /// The standard GATT Battery Level is a single device reading, never a guessed part.
    public let batteryPercent: Int?
    public let firmwareRevision: String?
    public let checkedAt: Date

    init(deviceName: String?, controlService: ControlService, batteryPercent: Int?,
         firmwareRevision: String?, checkedAt: Date = Date()) {
        self.deviceName = deviceName
        self.controlService = controlService
        self.batteryPercent = batteryPercent.flatMap { (0...100).contains($0) ? $0 : nil }
        self.firmwareRevision = firmwareRevision
        self.checkedAt = checkedAt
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

@MainActor protocol EarbudSessionMonitoring: AnyObject {
    var onInvalidation: (@MainActor (Error) -> Void)? { get set }
}
