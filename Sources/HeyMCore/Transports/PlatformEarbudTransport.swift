import Foundation

#if os(macOS)
import IOBluetooth
import CoreBluetooth
#elseif os(iOS)
@preconcurrency import CoreBluetooth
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
    private var macSession: MacEarbudSession?
    private var actionID: UUID?
    #elseif os(iOS)
    private var currentScan: IOSDiscovery?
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
        do { return try await onMac { try await $0.openAndIdentify() } }
        catch {
            session.close()
            if macSession === session { macSession = nil }
            throw error
        }
        #elseif os(iOS)
        guard currentScan == nil else { throw DiscoveryIssue.inProgress }
        let scan = IOSDiscovery()
        currentScan = scan
        defer { if currentScan === scan { currentScan = nil } }
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await scan.run()
        } onCancel: {
            Task { @MainActor in scan.cancel() }
        }
        #else
        throw DiscoveryIssue.unsupported
        #endif
    }

    public func refresh() async throws -> EarbudSnapshot {
        #if os(macOS)
        return try await onMac { try await $0.refresh() }
        #else
        throw DiscoveryIssue.noVerifiedControl
        #endif
    }

    public func setNoiseMode(_ mode: NoiseMode) async throws -> EarbudSnapshot {
        #if os(macOS)
        return try await onMac { try await $0.setNoise(mode) }
        #else
        throw DiscoveryIssue.noVerifiedControl
        #endif
    }

    public func setEQPreset(_ preset: EQPreset) async throws -> EarbudSnapshot {
        #if os(macOS)
        return try await onMac { try await $0.setEQ(preset) }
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
        currentScan?.cancel()
        currentScan = nil
        #endif
    }
}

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
    case advertised, noAdvertisement, permissionDenied,
         bluetoothOff, unsupported, notReady, inProgress, noVerifiedControl

    var errorDescription: String? {
        switch self {
        case .advertised:
            return "Found a nearby advertisement matching an OPPO Enco or OnePlus Buds name. This does not confirm a control connection. No settings were read or changed."
        case .noAdvertisement:
            return "No matching Bluetooth advertisement in 10 seconds. Open the case and check Bluetooth settings. Connected, renamed, or non-advertising earbuds may not appear."
        case .permissionDenied:
            return "Bluetooth access is not allowed. Check Privacy & Security > Bluetooth in Settings."
        case .bluetoothOff:
            return "Bluetooth is off. Turn it on and try again."
        case .unsupported:
            return "Bluetooth discovery is unavailable on this device."
        case .notReady:
            return "Bluetooth did not become ready. Check Bluetooth settings and try again."
        case .inProgress:
            return "Discovery is already running."
        case .noVerifiedControl:
            return "A control connection to these earbuds has not been verified. No settings were changed."
        }
    }
}

#if os(iOS)
/// Each request gets its own manager and continuation. Cancellation or a late
/// callback from a previous request cannot change the outcome of the next.
/// No GATT connection, device enumeration in the UI, background work, logging,
/// or persistence. Nearby non-matching names are discarded immediately.
@MainActor
private final class IOSDiscovery: NSObject, CBCentralManagerDelegate {
    private var manager: CBCentralManager?
    private var pending: CheckedContinuation<EarbudSnapshot, Error>?
    private var timer: Task<Void, Never>?
    private var started = false

    func run() async throws -> EarbudSnapshot {
        try Task.checkCancellation()
        return try await withCheckedThrowingContinuation { continuation in
            pending = continuation
            manager = CBCentralManager(delegate: self, queue: .main, options: [
                CBCentralManagerOptionShowPowerAlertKey: false
            ])
            scheduleTimeout(.notReady)
        }
    }

    func cancel() { finish(CancellationError()) }

    private func scheduleTimeout(_ issue: DiscoveryIssue) {
        timer?.cancel()
        timer = Task { @MainActor [weak self] in
            do { try await Task.sleep(nanoseconds: 10_000_000_000) }
            catch { return }
            self?.finish(issue)
        }
    }

    private func finish(_ issue: Error) {
        guard let continuation = pending else { return }
        pending = nil
        timer?.cancel()
        timer = nil
        if let manager {
            manager.delegate = nil
            if manager.isScanning { manager.stopScan() }
        }
        manager = nil
        continuation.resume(throwing: issue)
    }

    nonisolated func centralManagerDidUpdateState(_ central: CBCentralManager) {
        // Apple's delegate queue above is explicitly DispatchQueue.main.
        MainActor.assumeIsolated {
            guard central === manager, pending != nil else { return }
            switch central.state {
            case .poweredOn:
                guard !started else { return }
                started = true
                // No universal, independently verified control-service UUID. Brief
                // foreground name-only discovery rather than a guessed UUID.
                central.scanForPeripherals(withServices: nil, options: [
                    CBCentralManagerScanOptionAllowDuplicatesKey: false
                ])
                scheduleTimeout(.noAdvertisement)
            case .unauthorized: finish(DiscoveryIssue.permissionDenied)
            case .poweredOff: finish(DiscoveryIssue.bluetoothOff)
            case .unsupported: finish(DiscoveryIssue.unsupported)
            case .unknown, .resetting:
                if started { finish(DiscoveryIssue.notReady) }
            @unknown default: finish(DiscoveryIssue.notReady)
            }
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                                    advertisementData: [String: Any], rssi RSSI: NSNumber) {
        let advertised = advertisementData[CBAdvertisementDataLocalNameKey] as? String
        guard EarbudDiscoveryName.matches(advertised ?? peripheral.name) else { return }
        MainActor.assumeIsolated {
            guard central === manager, started, pending != nil else { return }
            finish(DiscoveryIssue.advertised)
        }
    }
}
#endif
