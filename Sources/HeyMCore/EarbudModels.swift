import Foundation

public enum ConnectionState: String, Sendable {
    case disconnected, connecting, connected
}

/// Semantic choices, not wire values. A transport must positively identify its
/// device's available choices before presenting them as writable.
public enum NoiseMode: String, CaseIterable, Sendable {
    case off, cancellation, transparency, adaptive
}

public enum EQPreset: String, CaseIterable, Sendable {
    case balanced, bass, vocals
}

public enum Capability: String, CaseIterable, Sendable {
    case battery, noiseControl, equalizer, gestures, dualConnection
    case findEarbuds, firmwareInformation, gameMode, inEarDetection, spatialAudio, fitTest
}

public struct BatteryState: Equatable, Sendable {
    public let left: Int?
    public let right: Int?
    public let chargingCase: Int?

    /// nil is unknown, not an assertion that the part is not charging.
    public let leftCharging: Bool?
    public let rightCharging: Bool?
    public let caseCharging: Bool?

    public init(left: Int? = nil, right: Int? = nil, chargingCase: Int? = nil,
                leftCharging: Bool? = nil, rightCharging: Bool? = nil, caseCharging: Bool? = nil) {
        func valid(_ value: Int?) -> Int? { value.flatMap { (0...100).contains($0) ? $0 : nil } }
        self.left = valid(left)
        self.right = valid(right)
        self.chargingCase = valid(chargingCase)
        self.leftCharging = self.left == nil ? nil : leftCharging
        self.rightCharging = self.right == nil ? nil : rightCharging
        self.caseCharging = self.chargingCase == nil ? nil : caseCharging
    }
}

/// A verified snapshot from an established control session. A discovery result
/// or an audio connection by itself is not a valid snapshot.
public struct EarbudSnapshot: Equatable, Sendable {
    public let deviceName: String?
    public let battery: BatteryState
    public let noiseMode: NoiseMode?
    public let eqPreset: EQPreset?
    public let capabilities: Set<Capability>
    public let supportedNoiseModes: Set<NoiseMode>
    public let supportedEQPresets: Set<EQPreset>
    public let noiseStrength: ANCStrength?
    public let supportedNoiseStrengths: Set<ANCStrength>
    public let gestureAssignments: [EarbudGestureAssignment]
    public let air5ProToggles: [Air5ProToggle: Bool]
    public let customEqualizers: [EarbudCustomEQ]
    public let fitTestAvailable: Bool
    public let fitTestResult: EarbudFitResult?
    public let locatorAvailable: Bool
    public let locatorReady: Bool

    public init(deviceName: String? = nil, battery: BatteryState = .init(),
                noiseMode: NoiseMode? = nil, eqPreset: EQPreset? = nil,
                capabilities: Set<Capability> = [], supportedNoiseModes: Set<NoiseMode> = [],
                supportedEQPresets: Set<EQPreset> = [],
                noiseStrength: ANCStrength? = nil, supportedNoiseStrengths: Set<ANCStrength> = [],
                gestureAssignments: [EarbudGestureAssignment] = [],
                air5ProToggles: [Air5ProToggle: Bool] = [:], customEqualizers: [EarbudCustomEQ] = [],
                fitTestAvailable: Bool = false, fitTestResult: EarbudFitResult? = nil,
                locatorAvailable: Bool = false, locatorReady: Bool = false) {
        self.deviceName = deviceName
        self.battery = capabilities.contains(.battery) ? battery : .init()
        self.capabilities = capabilities
        self.supportedNoiseModes = capabilities.contains(.noiseControl) ? supportedNoiseModes : []
        self.supportedEQPresets = capabilities.contains(.equalizer) ? supportedEQPresets : []
        self.noiseMode = capabilities.contains(.noiseControl) ? noiseMode : nil
        self.eqPreset = capabilities.contains(.equalizer) ? eqPreset : nil
        self.noiseStrength = self.noiseMode == .cancellation ? noiseStrength : nil
        self.supportedNoiseStrengths = capabilities.contains(.noiseControl) ? supportedNoiseStrengths : []
        self.gestureAssignments = gestureAssignments
        self.air5ProToggles = air5ProToggles
        self.customEqualizers = customEqualizers
        self.fitTestAvailable = fitTestAvailable
        self.fitTestResult = fitTestResult
        self.locatorAvailable = locatorAvailable
        self.locatorReady = locatorAvailable && locatorReady
    }
}

public struct EarbudState: Equatable, Sendable {
    public internal(set) var connection: ConnectionState = .disconnected
    public internal(set) var deviceName: String?
    public internal(set) var battery = BatteryState()
    public internal(set) var noiseMode: NoiseMode?
    public internal(set) var eqPreset: EQPreset?
    public internal(set) var capabilities: Set<Capability> = []
    public internal(set) var supportedNoiseModes: Set<NoiseMode> = []
    public internal(set) var supportedEQPresets: Set<EQPreset> = []
    public internal(set) var noiseStrength: ANCStrength?
    public internal(set) var supportedNoiseStrengths: Set<ANCStrength> = []
    public internal(set) var gestureAssignments: [EarbudGestureAssignment] = []
    public internal(set) var air5ProToggles: [Air5ProToggle: Bool] = [:]
    public internal(set) var customEqualizers: [EarbudCustomEQ] = []
    public internal(set) var fitTestAvailable = false
    public internal(set) var fitTestResult: EarbudFitResult?
    public internal(set) var locatorAvailable = false
    public internal(set) var locatorReady = false
    /// Timestamped, read-only result; never grants permissions or implies a live link.
    public internal(set) var inspection: EarbudInspection?
    public internal(set) var lastError: String?
    public init() {}

    init(verified snapshot: EarbudSnapshot) {
        self.init()
        connection = .connected
        deviceName = snapshot.deviceName
        battery = snapshot.battery
        noiseMode = snapshot.noiseMode
        eqPreset = snapshot.eqPreset
        capabilities = snapshot.capabilities
        supportedNoiseModes = snapshot.supportedNoiseModes
        supportedEQPresets = snapshot.supportedEQPresets
        noiseStrength = snapshot.noiseStrength
        supportedNoiseStrengths = snapshot.supportedNoiseStrengths
        gestureAssignments = snapshot.gestureAssignments
        air5ProToggles = snapshot.air5ProToggles
        customEqualizers = snapshot.customEqualizers
        fitTestAvailable = snapshot.fitTestAvailable
        fitTestResult = snapshot.fitTestResult
        locatorAvailable = snapshot.locatorAvailable
        locatorReady = snapshot.locatorReady
    }
}
