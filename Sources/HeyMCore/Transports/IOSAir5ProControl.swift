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
    public let availableActions: [String]
    let sideCode: UInt8
    let contextCode: UInt8
    let gestureCode: UInt8
    let actionCode: UInt8

    // Public value constructor supports display/simulator fixtures; no wire
    // row can be fabricated by callers of the public state model.
    public init(id: String, side: String, gesture: String, action: String, availableActions: [String] = []) {
        self.init(id: id, side: side, gesture: gesture, action: action, availableActions: availableActions,
                  sideCode: 0, contextCode: 0, gestureCode: 0, actionCode: 0)
    }
    init(id: String, side: String, gesture: String, action: String, availableActions: [String],
         sideCode: UInt8, contextCode: UInt8, gestureCode: UInt8, actionCode: UInt8) {
        self.id = id; self.side = side; self.gesture = gesture; self.action = action
        self.availableActions = availableActions; self.sideCode = sideCode; self.contextCode = contextCode
        self.gestureCode = gestureCode; self.actionCode = actionCode
    }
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
                // Exact Air5 Pro observations in the official UI and model
                // guide corroborate double-tap previous/next/assistant and
                // slide volume/track. Other editable menus depend on model
                // whitelist choices not present in the supplied APK plaintext.
                let choices = allowed(context: context, gesture: gesture)
                let writable = choices[assignment] == action ? choices.keys.sorted() : []
                result.append(.init(id: id, side: side == 1 ? "Left" : "Right", gesture: label,
                    action: assignment, availableActions: writable, sideCode: side,
                    contextCode: context, gestureCode: gesture, actionCode: action))
            }
        }
        return result.sorted { $0.id < $1.id }
    }

    private static func allowed(context: UInt8, gesture: UInt8) -> [String: UInt8] {
        guard context == 1 else { return [:] }
        if gesture == 2 { return ["Previous track": 5, "Next track": 6, "Voice assistant": 3] }
        if gesture == 5 { return ["Volume": 7, "Switch track": 0x0A] }
        return [:]
    }

    static func writePayload(row: EarbudGestureAssignment, action: String) -> [UInt8]? {
        let choices = allowed(context: row.contextCode, gesture: row.gestureCode)
        guard row.sideCode == 1 || row.sideCode == 2, row.availableActions.contains(action),
              choices[row.action] == row.actionCode, let value = choices[action] else { return nil }
        return [1, row.sideCode, row.contextCode, row.gestureCode, value]
    }
}

/// An ordinary rejected command is not permission to try another opcode.
enum IOSAir5ProIssue: LocalizedError {
    case rejected, missingReply, differentModel, wearRequired, removeEarbuds

    var errorDescription: String? {
        switch self {
        case .rejected: return "The earbuds did not accept the request. No change was confirmed."
        case .missingReply: return "The earbuds did not return a settings reply. No change was confirmed."
        case .differentModel: return "This is not the verified OPPO Enco Air5 Pro model."
        case .wearRequired: return "The earbuds must report that both are in your ears before the fit test can begin."
        case .removeEarbuds: return "Both earbuds must report being outside your ears and charging case before the locator can start."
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
    private let supportsRequest: @MainActor (EarbudRequest) -> Bool
    private var bitmap: [UInt8] = []
    private var identified = false
    private var latest: EarbudSnapshot?
    private var latestEQID: UInt8?
    private var fitEvents = Set<UInt8>()
    private var lastFit: EarbudFitResult?
    private var locatorRecoveryBlocked = false

    init(transact: @escaping Transaction, supportsRequest: @escaping @MainActor (EarbudRequest) -> Bool = { _ in true },
         waitForApply: @escaping @MainActor () async throws -> Void = {
        try await Task.sleep(nanoseconds: 500_000_000)
    }) {
        self.transact = transact
        self.supportsRequest = supportsRequest
        self.waitForApply = waitForApply
    }

    func identify(recoverLocatorStop: Bool = false, blockLocator: Bool = false) async throws -> EarbudSnapshot {
        identified = false
        latest = nil
        latestEQID = nil; fitEvents = []; lastFit = nil
        bitmap = []
        let bits = try await transact(.capabilities)
        guard !bits.isEmpty, bits.count <= 64 else { throw EarbudTransportError.notConfirmed }
        let product = try await transact(.productID)
        guard Air5ProProfile.product(product) == Air5ProProfile.productID else { throw IOSAir5ProIssue.differentModel }
        identified = true
        bitmap = bits
        locatorRecoveryBlocked = blockLocator
        if recoverLocatorStop {
            guard hasBit(5) else { throw EarbudTransportError.notConfirmed }
            // A prior explicit user-started locator lost its stop response.
            // The adapter authorizes recovery only on the same ephemeral
            // peripheral after this exact product/capability proof.
            _ = try await transact(.locator(false))
            locatorRecoveryBlocked = false
        }
        return try await refresh()
    }

    func refresh() async throws -> EarbudSnapshot {
        guard identified else { throw EarbudTransportError.notConnected }
        latest = nil
        var battery: BatteryState?, noise: IOSAir5ProNoise?, eq: EQPreset?
        var gestures: [EarbudGestureAssignment] = []
        var toggles: [Air5ProToggle: Bool] = [:]
        var custom: [EarbudCustomEQ] = []
        latestEQID = nil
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
            if let raw = try await optional(.readEQ), raw.count == 1 {
                latestEQID = raw[0]
                eq = Air5ProProfile.eq(raw)
            }
            if eq != nil { capabilities.insert(.equalizer) }
        }
        if hasBit(3) {
            gestures = IOSAir5ProGestures.decode(try await optional(.readGestures) ?? []) ?? []
        }

        if hasBit(34), let raw = try await optional(.readCustomEQ),
           let profiles = Air5ProFeatureWire.customEQs(raw) {
            custom = profiles
        }
        // A genuinely returned current custom curve can be restored, unlike
        // an unknown preset ID; only then permit switching to built-in EQ.
        if hasBit(10), let id = latestEQID,
           custom.contains(where: { $0.id == id && $0.selected && supportsRequest(.setCustomEQ($0, $0.bands.map(\.gain))) }) {
            capabilities.insert(.equalizer)
        }
        if hasBit(7) {
            let keys = Air5ProToggle.allCases.filter { $0 != .aliveAudio || !hasBit(47) }
            // PollCommandManager supports a count followed by requested IDs.
            // Small groups limit response size; missing IDs stay unknown.
            for start in stride(from: 0, to: keys.count, by: 4) {
                let group = Array(keys[start..<min(start+4, keys.count)])
                if let raw = try await optional(.readSwitches(group)),
                   let values = Air5ProFeatureWire.switches(raw, requested: group) {
                    toggles.merge(values) { _, fresh in fresh }
                }
            }
        }
        if hasBit(47), let raw = try await optional(.readSpatial),
           let enabled = Air5ProFeatureWire.spatial(raw) {
            toggles[.aliveAudio] = enabled
        }
        fitEvents = []
        if hasBit(9), hasBit(4), let raw = try await optional(.offeredEvents),
           let offered = Air5ProFeatureWire.events(raw) { fitEvents = offered }
        var locatorReady: Bool?
        if !locatorRecoveryBlocked, hasBit(5), hasBit(4), let raw = try await optional(.readWear) {
            locatorReady = Air5ProFeatureWire.bothOutOfEarsAndCase(raw)
        }
        let snapshot = EarbudSnapshot(deviceName: "OPPO Enco Air5 Pro",
            battery: battery ?? .init(), noiseMode: noise?.mode, eqPreset: eq,
            capabilities: capabilities,
            supportedNoiseModes: noise == nil ? [] : [.off, .cancellation, .transparency],
            supportedEQPresets: capabilities.contains(.equalizer) ? [.balanced, .bass, .vocals] : [],
            noiseStrength: noise?.strength,
            supportedNoiseStrengths: noise == nil ? [] : Set(ANCStrength.allCases),
            gestureAssignments: gestures, air5ProToggles: toggles,
            customEqualizers: custom, fitTestAvailable: fitEvents.contains(4), fitTestResult: lastFit,
            locatorAvailable: locatorReady != nil, locatorReady: locatorReady == true)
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
        let beforeBytes = try await transact(.readEQ)
        guard beforeBytes.count == 1 else { throw EarbudTransportError.notConfirmed }
        if Air5ProProfile.eq(beforeBytes) == preset { return try await refresh() }
        if Air5ProProfile.eq(beforeBytes) == nil {
            guard hasBit(34), let curves = Air5ProFeatureWire.customEQs(try await transact(.readCustomEQ)),
                  curves.contains(where: { $0.id == beforeBytes[0] && $0.selected && supportsRequest(.setCustomEQ($0, $0.bands.map(\.gain))) }) else {
                throw EarbudTransportError.notConfirmed
            }
        }
        _ = try await transact(.air5ProEQ(preset))
        try await waitForApply()
        let report = try await refresh()
        guard report.eqPreset == preset else { throw EarbudTransportError.notConfirmed }
        return report
    }

    func setToggle(_ feature: Air5ProToggle, enabled: Bool) async throws -> EarbudSnapshot {
        guard identified, latest?.air5ProToggles[feature] != nil else { throw EarbudTransportError.unsupported }
        let useSpatial = feature == .aliveAudio && hasBit(47)
        let before: Bool?
        if useSpatial {
            before = Air5ProFeatureWire.spatial(try await transact(.readSpatial))
        } else {
            guard hasBit(7) else { throw EarbudTransportError.unsupported }
            before = Air5ProFeatureWire.switches(try await transact(.readSwitches([feature])), requested: [feature])?[feature]
        }
        guard let before else { throw EarbudTransportError.notConfirmed }
        if before == enabled { return try await refresh() }
        _ = try await transact(useSpatial ? .setSpatial(enabled) : .setSwitch(feature, enabled))
        try await waitForApply()
        let report = try await refresh()
        guard report.air5ProToggles[feature] == enabled else { throw EarbudTransportError.notConfirmed }
        return report
    }

    func setCustomEQ(_ id: UInt8, gains: [Int]) async throws -> EarbudSnapshot {
        guard identified, hasBit(34), hasBit(10), let previous = latest?.customEqualizers.first(where: { $0.id == id }),
              let freshProfiles = Air5ProFeatureWire.customEQs(try await transact(.readCustomEQ)),
              let fresh = freshProfiles.first(where: { $0.id == id }), fresh == previous,
              Air5ProFeatureWire.customPayload(fresh, gains: gains) != nil,
              supportsRequest(.setCustomEQ(fresh, gains)) else {
            throw EarbudTransportError.notConfirmed
        }
        let current = try await transact(.readEQ)
        guard current.count == 1, Air5ProProfile.eq(current) != nil ||
              freshProfiles.contains(where: { $0.selected && $0.id == current[0] && supportsRequest(.setCustomEQ($0, $0.bands.map(\.gain))) })
        else { throw EarbudTransportError.notConfirmed }
        if current[0] == id, fresh.bands.map(\.gain) == gains { return try await refresh() }
        _ = try await transact(.setCustomEQ(fresh, gains))
        try await waitForApply()
        let report = try await refresh()
        guard latestEQID == id, let result = report.customEqualizers.first(where: { $0.id == id }), result.selected,
              result.name == fresh.name, result.minGain == fresh.minGain, result.maxGain == fresh.maxGain,
              result.bands.map(\.frequency) == fresh.bands.map(\.frequency),
              result.bands.map(\.gain) == gains else { throw EarbudTransportError.notConfirmed }
        return report
    }

    func setGesture(_ id: String, action: String) async throws -> EarbudSnapshot {
        guard identified, hasBit(3), let previous = latest?.gestureAssignments.first(where: { $0.id == id }),
              previous.availableActions.contains(action),
              let current = IOSAir5ProGestures.decode(try await transact(.readGestures))?.first(where: { $0.id == id }),
              current == previous, IOSAir5ProGestures.writePayload(row: current, action: action) != nil else {
            throw EarbudTransportError.notConfirmed
        }
        if current.action == action { return try await refresh() }
        _ = try await transact(.setGesture(current, action))
        try await waitForApply()
        let report = try await refresh()
        guard report.gestureAssignments.first(where: { $0.id == id })?.action == action else {
            throw EarbudTransportError.notConfirmed
        }
        return report
    }

    func runFitTest(shouldCancel: @MainActor () -> Bool = { false },
                    waitForResult: @MainActor () async throws -> EarbudFitResult) async throws -> EarbudSnapshot {
        guard identified, hasBit(9), hasBit(4), latest?.fitTestAvailable == true, fitEvents.contains(4) else {
            throw EarbudTransportError.unsupported
        }
        lastFit = nil
        if shouldCancel() { return try await refresh() }
        guard Air5ProFeatureWire.bothWorn(try await transact(.readWear)) == true else {
            throw IOSAir5ProIssue.wearRequired
        }
        // Read offered event IDs before this step; only subscribe to event 4.
        if shouldCancel() { return try await refresh() }
        _ = try await transact(.subscribeFit(hasBit(22)))
        if shouldCancel() { return try await refresh() }
        let result: EarbudFitResult
        do {
            _ = try await transact(.fitTest(true))
            result = try await waitForResult()
        } catch {
            let original = error
            // Always attempt the ordinary stop after start was attempted.
            // A physical disconnect can make cleanup impossible; never
            // claim it completed when we did not receive the response.
            _ = try await transact(.fitTest(false))
            if original is CancellationError && !Task.isCancelled { return try await refresh() }
            throw original
        }
        _ = try await transact(.fitTest(false))
        lastFit = result
        return try await refresh()
    }

    func runLocator(confirmedOutOfEar: Bool, shouldStop: @MainActor () -> Bool = { false },
                    waitForStop: @MainActor () async throws -> Void) async throws -> EarbudSnapshot {
        guard confirmedOutOfEar, identified, hasBit(5), hasBit(4),
              latest?.locatorAvailable == true else { throw EarbudTransportError.unsupported }
        if shouldStop() { return try await refresh() }
        // An explicit user confirmation is not a substitute for the device's
        // freshly reported wear state. Missing/unknown data is not safe.
        guard Air5ProFeatureWire.bothOutOfEarsAndCase(try await transact(.readWear)) == true else {
            throw IOSAir5ProIssue.removeEarbuds
        }
        if shouldStop() { return try await refresh() }
        do {
            _ = try await transact(.locator(true))
            try await waitForStop()
        } catch {
            let original = error
            _ = try await transact(.locator(false))
            throw original
        }
        // Only a real acknowledged stop completes the timed locator.
        // Neither ACK establishes that a person actually heard a sound.
        _ = try await transact(.locator(false))
        return try await refresh()
    }

    private func hasBit(_ bit: Int) -> Bool { Air5ProProfile.hasBit(bit, in: bitmap) }

    private func optional(_ request: EarbudRequest) async throws -> [UInt8]? {
        do { return try await transact(request) }
        catch IOSAir5ProIssue.rejected { return nil }
        catch IOSAir5ProIssue.missingReply { return nil }
    }
}
