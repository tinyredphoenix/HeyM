import Foundation

#if os(macOS)
import IOBluetooth
import CoreBluetooth
#endif

/// Native foreground adapter for candidate earbud families in HeyMelody.
/// The APK includes both Android RFCOMM and GATT APIs. Their presence does not
/// establish a usable GATT service, characteristic, or control command for
/// any particular model on Apple platforms. A name match is not proof of identity.
/// Never invent a snapshot from discovery. Only a validated platform-specific
/// control transport can report a successful connection.
@MainActor
public final class PlatformEarbudTransport: EarbudTransport {
    #if os(macOS)
    var onInvalidation: (@MainActor (Error) -> Void)?
    private var macSession: MacEarbudSession?
    private var actionID: UUID?
    #elseif os(iOS)
    var onInvalidation: (@MainActor (Error) -> Void)?
    private var currentScan: IOSGattInspection?
    private var actionID: UUID?
    private var pendingLocatorRecovery: UUID?
    #endif

    public init() {}

    public func connect() async throws -> EarbudSnapshot {
        try Task.checkCancellation()
        #if os(macOS)
        switch CBManager.authorization {
        case .denied, .restricted: throw DiscoveryIssue.permissionDenied
        default: break
        }
        guard actionID == nil else { throw DiscoveryIssue.inProgress }
        macSession?.close()
        let session = MacEarbudSession()
        macSession = session
        session.onUnexpectedClose = { [weak self, weak session] error in
            guard let self, let session, self.macSession === session else { return }
            self.macSession = nil
            self.onInvalidation?(error)
        }
        do { return try await onMac { try await $0.openAndIdentify() } }
        catch {
            session.close()
            if macSession === session { macSession = nil }
            throw error
        }
        #elseif os(iOS)
        let result = try await probe()
        guard let snapshot = result.snapshot else { throw DiscoveryIssue.noVerifiedControl }
        return snapshot
        #else
        throw DiscoveryIssue.unsupported
        #endif
    }

    public func refresh() async throws -> EarbudSnapshot {
        #if os(macOS)
        return try await onMac { try await $0.refresh() }
        #elseif os(iOS)
        return try await onIOS { try await $0.refresh() }
        #else
        throw DiscoveryIssue.noVerifiedControl
        #endif
    }

    public func setNoiseMode(_ mode: NoiseMode) async throws -> EarbudSnapshot {
        #if os(macOS)
        return try await onMac { try await $0.setNoise(mode) }
        #elseif os(iOS)
        return try await onIOS { try await $0.setNoise(mode) }
        #else
        throw DiscoveryIssue.noVerifiedControl
        #endif
    }

    public func setEQPreset(_ preset: EQPreset) async throws -> EarbudSnapshot {
        #if os(macOS)
        return try await onMac { try await $0.setEQ(preset) }
        #elseif os(iOS)
        return try await onIOS { try await $0.setEQ(preset) }
        #else
        throw DiscoveryIssue.noVerifiedControl
        #endif
    }

    #if os(macOS)
    private func onMac(_ action: @MainActor (MacEarbudSession) async throws -> EarbudSnapshot) async throws -> EarbudSnapshot {
        guard let session = macSession else { throw EarbudTransportError.notConnected }
        guard actionID == nil else { throw DiscoveryIssue.inProgress }
        let id = UUID()
        actionID = id
        defer { if actionID == id { actionID = nil } }
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await action(session)
        } onCancel: {
            Task { @MainActor in session.close() }
        }
    }
    #endif

    public func disconnect() {
        #if os(macOS)
        macSession?.close()
        macSession = nil
        actionID = nil
        #elseif os(iOS)
        if let currentScan {
            currentScan.cancel()
            pendingLocatorRecovery = currentScan.unconfirmedLocatorEndpoint ?? currentScan.pendingRecoveryEndpoint
        }
        currentScan = nil
        actionID = nil
        #endif
    }
}

#if os(macOS)
extension PlatformEarbudTransport: EarbudSessionMonitoring {}
#elseif os(iOS)
extension PlatformEarbudTransport: EarbudSessionMonitoring, EarbudProbingTransport, EarbudStrengthTransport, EarbudAir5ProFeatureTransport {
    func probe() async throws -> EarbudInspectionConnection {
        try Task.checkCancellation()
        guard currentScan == nil, actionID == nil else { throw DiscoveryIssue.inProgress }
        let scan = IOSGattInspection()
        scan.pendingRecoveryEndpoint = pendingLocatorRecovery
        currentScan = scan
        scan.onUnexpectedClose = { [weak self, weak scan] error in
            guard let self, let scan, self.currentScan === scan else { return }
            self.pendingLocatorRecovery = scan.unconfirmedLocatorEndpoint ?? scan.pendingRecoveryEndpoint
            self.currentScan = nil
            self.onInvalidation?(error)
        }
        do {
            let result = try await onIOS { try await $0.run() }
            pendingLocatorRecovery = scan.unconfirmedLocatorEndpoint ?? scan.pendingRecoveryEndpoint
            if result.snapshot == nil, currentScan === scan { currentScan = nil }
            return result
        } catch {
            scan.cancel()
            pendingLocatorRecovery = scan.unconfirmedLocatorEndpoint ?? scan.pendingRecoveryEndpoint
            if currentScan === scan { currentScan = nil }
            throw error
        }
    }

    func setNoiseStrength(_ strength: ANCStrength) async throws -> EarbudSnapshot {
        try await onIOS { try await $0.setStrength(strength) }
    }

    func setAir5ProToggle(_ feature: Air5ProToggle, enabled: Bool) async throws -> EarbudSnapshot {
        try await onIOS { try await $0.setToggle(feature, enabled: enabled) }
    }

    func setCustomEqualizer(_ id: UInt8, gains: [Int]) async throws -> EarbudSnapshot {
        try await onIOS { try await $0.setCustomEQ(id, gains: gains) }
    }

    func setGestureAssignment(_ id: String, action: String) async throws -> EarbudSnapshot {
        try await onIOS { try await $0.setGesture(id, action: action) }
    }

    func runFitTest() async throws -> EarbudSnapshot {
        try await onIOS { try await $0.runFitTest() }
    }

    func cancelFitTest() { currentScan?.cancelFitTest() }

    func runLocator(confirmedOutOfEar: Bool) async throws -> EarbudSnapshot {
        try await onIOS { try await $0.runLocator(confirmedOutOfEar: confirmedOutOfEar) }
    }

    func stopLocator() { currentScan?.stopLocator() }

    private func onIOS<T>(_ action: @MainActor (IOSGattInspection) async throws -> T) async throws -> T {
        guard let session = currentScan else { throw EarbudTransportError.notConnected }
        guard actionID == nil else { throw DiscoveryIssue.inProgress }
        let id = UUID()
        actionID = id
        defer { if actionID == id { actionID = nil } }
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await action(session)
        } onCancel: {
            Task { @MainActor in session.cancel() }
        }
    }
}
#endif

/// A brand/family hint, not an identity or list of compatible products.
/// The Android build explicitly names OPPO Enco and OnePlus Buds devices.
/// A first-match model is never selected automatically for control, and model-
/// specific settings require separate identification and capability evidence.
/// Do not persist names or identifiers; renamed devices may not be recognized.
enum EarbudDiscoveryName {
    static func matches(_ candidate: String?) -> Bool {
        guard let candidate, candidate.utf8.count <= 256 else { return false }
        var label = candidate.lowercased().split(whereSeparator: {
            $0.isWhitespace || $0 == "-" || $0 == "_"
        }).joined()
        if label.hasPrefix("le") { label.removeFirst(2) }
        // Enco is sometimes advertised without the OPPO prefix.
        return ["oppoenco", "encoair", "encox", "encofree", "encobuds",
                "oneplusbuds", "oneplusnordbuds"].contains { stem in
            label.hasPrefix(stem)
        }
    }
}

private enum DiscoveryIssue: Error, LocalizedError {
    case permissionDenied, unsupported, inProgress, noVerifiedControl

    var errorDescription: String? {
        switch self {
        case .permissionDenied: return "Bluetooth access is not allowed. Check Privacy & Security > Bluetooth in Settings."
        case .unsupported: return "Bluetooth discovery is unavailable on this device."
        case .inProgress: return "A Bluetooth operation is already running."
        case .noVerifiedControl: return "A control connection to these earbuds has not been verified. No settings were changed."
        }
    }
}
