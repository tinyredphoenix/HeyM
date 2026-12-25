import Foundation

/// Semantic model-specific noise strengths. Not arbitrary wire values.
public enum ANCStrength: String, CaseIterable, Sendable {
    case mild, moderate, maximum, smart
}

/// Read-only gesture observation, not a supported write list.
public struct EarbudGestureAssignment: Equatable, Sendable, Identifiable {
    public let id: String
    public let side: String
    public let gesture: String
    public let action: String
}

/// Model-specific map from Amplura's MIT-licensed Air5 Pro catalog at a0e4938.
/// See THIRD_PARTY_NOTICES.md. This is not a tested iPhone connection.
enum IOSAir5ProNoise: Equatable {
    case off, transparency, cancellation(ANCStrength)

    var mode: NoiseMode {
        switch self {
        case .off: return .off
        case .transparency: return .transparency
        case .cancellation: return .cancellation
        }
    }

    var strength: ANCStrength? {
        if case .cancellation(let level) = self { return level }
        return nil
    }

    var payload: [UInt8] {
        switch self {
        case .off: return [1, 1, 8]
        case .transparency: return [1, 1, 0, 1]
        case .cancellation(.maximum): return [1, 1, 0x10]
        case .cancellation(.moderate): return [1, 1, 0x20]
        case .cancellation(.mild): return [1, 1, 0x40]
        case .cancellation(.smart): return [1, 1, 0x80]
        }
    }

    static func decode(_ bytes: [UInt8]) -> Self? {
        guard (3...4).contains(bytes.count), bytes[0] == 1, bytes[1] == 1 else { return nil }
        let mask = UInt16(bytes[2]) | (bytes.count == 4 ? UInt16(bytes[3]) << 8 : 0)
        switch mask {
        case 1, 8: return .off
        case 4, 0x100: return .transparency
        case 0x10: return .cancellation(.maximum)
        case 0x20: return .cancellation(.moderate)
        case 0x40: return .cancellation(.mild)
        case 0x80: return .cancellation(.smart)
        // Generic ANC and combined masks lack a reversible, known strength.
        default: return nil
        }
    }
}

/// Require a complete unique sequence of current assignments. Omit unknown
/// gesture/action types instead of building an incomplete write matrix.
enum IOSAir5ProGestures {
    static func decode(_ bytes: [UInt8]) -> [EarbudGestureAssignment]? {
        guard let count = bytes.first, count <= 64, bytes.count == 1 + Int(count) * 4 else { return nil }
        let music: [UInt8: String] = [1: "Single tap", 2: "Double tap", 3: "Triple tap", 4: "Touch and hold", 5: "Slide"]
        let actions: [UInt8: String] = [0: "None", 1: "Play / pause", 3: "Voice assistant",
                                       5: "Previous track", 6: "Next track", 8: "Noise control",
                                       0x0B: "Volume up", 0x0C: "Volume down", 0x11: "Low latency"]
        let slides: [UInt8: String] = [0: "None", 7: "Volume", 0x0A: "Switch track"]
        let calls: [UInt8: String] = [0: "None", 0x1C: "Decline call", 0x1D: "Answer / end call"]
        var seen: Set<String> = []
        var result: [EarbudGestureAssignment] = []
        for index in 0..<Int(count) {
            let base = 1 + index * 4
            let side = bytes[base], context = bytes[base + 1], gesture = bytes[base + 2], action = bytes[base + 3]
            guard side == 1 || side == 2 else { continue }
            let id = "\(side)-\(context)-\(gesture)"
            guard seen.insert(id).inserted else { return nil }
            let label: String?
            let assignment: String?
            if context == 1 {
                label = music[gesture]
                assignment = gesture == 5 ? slides[action] : actions[action]
            } else if context == 6 {
                label = gesture == 2 ? "Double tap (call)" : (gesture == 6 ? "Long hold (call)" : nil)
                assignment = calls[action]
            } else { continue }
            if let label, let assignment {
                result.append(.init(id: id, side: side == 1 ? "Left" : "Right", gesture: label, action: assignment))
            }
        }
        return result.sorted { $0.id < $1.id }
    }
}

/// An ordinary rejected command is not permission to try another opcode.
enum IOSAir5ProIssue: LocalizedError {
    case rejected, missingReply, differentModel

    var errorDescription: String? {
        switch self {
        case .rejected: return "The earbuds did not accept the request. No change was confirmed."
        case .missingReply: return "The earbuds did not return a settings reply. No change was confirmed."
        case .differentModel: return "This is not the verified OPPO Enco Air5 Pro model."
        }
    }
}

/// Model gate and readback policy independent of CoreBluetooth, testable
/// with a mock transaction pipe rather than live hardware.
@MainActor
final class IOSAir5ProControl {
    typealias Transaction = @MainActor (EarbudRequest) async throws -> [UInt8]
    private let transact: Transaction
    private let waitForApply: @MainActor () async throws -> Void
    private var bitmap: [UInt8] = []
    private var identified = false
    private var latest: EarbudSnapshot?

    init(transact: @escaping Transaction, waitForApply: @escaping @MainActor () async throws -> Void = {
        try await Task.sleep(nanoseconds: 500_000_000)
    }) {
        self.transact = transact
        self.waitForApply = waitForApply
    }

    func identify() async throws -> EarbudSnapshot {
        identified = false
        latest = nil
        bitmap = []
        let bits = try await transact(.capabilities)
        guard !bits.isEmpty, bits.count <= 64 else { throw EarbudTransportError.notConfirmed }
        let product = try await transact(.productID)
        guard Air5ProProfile.product(product) == Air5ProProfile.productID else { throw IOSAir5ProIssue.differentModel }
        identified = true
        bitmap = bits
        return try await refresh()
    }

    func refresh() async throws -> EarbudSnapshot {
        guard identified else { throw EarbudTransportError.notConnected }
        latest = nil
        var battery: BatteryState?, noise: IOSAir5ProNoise?, eq: EQPreset?
        var gestures: [EarbudGestureAssignment] = []
        var capabilities: Set<Capability> = []
        if hasBit(1) {
            battery = EarbudBatteryReport.decode(try await optional(.battery) ?? [])
            if battery != nil { capabilities.insert(.battery) }
        }
        if hasBit(8) {
            noise = IOSAir5ProNoise.decode(try await optional(.readNoise) ?? [])
            if noise != nil { capabilities.insert(.noiseControl) }
        }
        if hasBit(10) {
            eq = Air5ProProfile.eq(try await optional(.readEQ) ?? [])
            if eq != nil { capabilities.insert(.equalizer) }
        }
        if hasBit(3) {
            gestures = IOSAir5ProGestures.decode(try await optional(.readGestures) ?? []) ?? []
        }
        let snapshot = EarbudSnapshot(deviceName: "OPPO Enco Air5 Pro",
            battery: battery ?? .init(), noiseMode: noise?.mode, eqPreset: eq,
            capabilities: capabilities,
            supportedNoiseModes: noise == nil ? [] : [.off, .cancellation, .transparency],
            supportedEQPresets: eq == nil ? [] : [.balanced, .bass, .vocals],
            noiseStrength: noise?.strength,
            supportedNoiseStrengths: noise == nil ? [] : Set(ANCStrength.allCases),
            gestureAssignments: gestures)
        latest = snapshot
        return snapshot
    }

    func setNoiseMode(_ mode: NoiseMode) async throws -> EarbudSnapshot {
        guard identified, hasBit(8), let latest, latest.supportedNoiseModes.contains(mode) else {
            throw EarbudTransportError.unsupported
        }
        // Freshly re-read the starting value. A vanished or unknown state
        // can't safely be overwritten.
        guard let before = IOSAir5ProNoise.decode(try await transact(.readNoise)) else {
            throw EarbudTransportError.notConfirmed
        }
        if before.mode == mode { return try await refresh() }
        let desired: IOSAir5ProNoise
        switch mode {
        case .off: desired = .off
        case .transparency: desired = .transparency
        case .cancellation: desired = .cancellation(.maximum)
        case .adaptive: throw EarbudTransportError.unsupported
        }
        return try await applyNoise(desired)
    }

    func setStrength(_ strength: ANCStrength) async throws -> EarbudSnapshot {
        guard identified, hasBit(8), let latest, latest.noiseMode == .cancellation,
              latest.supportedNoiseStrengths.contains(strength) else { throw EarbudTransportError.unsupported }
        guard let before = IOSAir5ProNoise.decode(try await transact(.readNoise)),
              before.mode == .cancellation else { throw EarbudTransportError.notConfirmed }
        let desired = IOSAir5ProNoise.cancellation(strength)
        if before == desired { return try await refresh() }
        return try await applyNoise(desired)
    }

    private func applyNoise(_ desired: IOSAir5ProNoise) async throws -> EarbudSnapshot {
        _ = try await transact(.iOSNoise(desired))
        try await waitForApply()
        let report = try await refresh()
        guard report.noiseMode == desired.mode, report.noiseStrength == desired.strength else {
            throw EarbudTransportError.notConfirmed
        }
        return report
    }

    func setEQ(_ preset: EQPreset) async throws -> EarbudSnapshot {
        guard identified, hasBit(10), let latest, latest.supportedEQPresets.contains(preset) else {
            throw EarbudTransportError.unsupported
        }
        guard let before = Air5ProProfile.eq(try await transact(.readEQ)) else {
            // Never overwrite a custom curve or unreported starting preset.
            throw EarbudTransportError.notConfirmed
        }
        if before == preset { return try await refresh() }
        _ = try await transact(.air5ProEQ(preset))
        try await waitForApply()
        let report = try await refresh()
        guard report.eqPreset == preset else { throw EarbudTransportError.notConfirmed }
        return report
    }

    private func hasBit(_ bit: Int) -> Bool { Air5ProProfile.hasBit(bit, in: bitmap) }

    private func optional(_ request: EarbudRequest) async throws -> [UInt8]? {
        do { return try await transact(request) }
        catch IOSAir5ProIssue.rejected { return nil }
        catch IOSAir5ProIssue.missingReply { return nil }
    }
}
