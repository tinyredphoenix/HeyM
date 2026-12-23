import Foundation

#if os(macOS)
import IOBluetooth
import CoreBluetooth
#elseif os(iOS)
@preconcurrency import CoreBluetooth
#endif

/// Native, foreground, discovery-only adapter for OPPO Enco Air5 Pro.
/// The APK includes both Android RFCOMM and GATT APIs. Their presence does not
/// establish a usable GATT service, characteristic, or control command for
/// this model on Apple platforms. A name match is not proof of identity.
/// Never claim a control session or invent a snapshot from a discovery result.
@MainActor
public final class PlatformEarbudTransport: EarbudTransport {
    #if os(iOS)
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
        let paired = IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice] ?? []
        if paired.contains(where: { Air5ProName.matches($0.name) }) {
            // A saved pairing may be present while the earbuds are offline.
            throw DiscoveryIssue.savedPairing
        }
        throw DiscoveryIssue.noNamedPairing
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
        throw DiscoveryIssue.noVerifiedControl
    }

    public func setNoiseMode(_ mode: NoiseMode) async throws -> EarbudSnapshot {
        throw DiscoveryIssue.noVerifiedControl
    }

    public func setEQPreset(_ preset: EQPreset) async throws -> EarbudSnapshot {
        throw DiscoveryIssue.noVerifiedControl
    }

    public func disconnect() {
        #if os(iOS)
        currentScan?.cancel()
        currentScan = nil
        #endif
    }
}

/// Only advertised, unmodified model labels are accepted. Never use a partial
/// prefix: e.g. Enco Air5 and Air5 Pro are different models. An owner-renamed
/// or anonymous device may intentionally not match. Do not persist identifiers.
enum Air5ProName {
    static func matches(_ candidate: String?) -> Bool {
        guard let candidate else { return false }
        let key = candidate.lowercased().unicodeScalars.filter {
            !CharacterSet.whitespacesAndNewlines.contains($0) && $0 != "-" && $0 != "_"
        }.map(String.init).joined()
        return ["oppoencoair5pro", "encoair5pro",
                "oppoencoair5prole", "leoppoencoair5pro"].contains(key)
    }
}

private enum DiscoveryIssue: Error, LocalizedError {
    case savedPairing, advertised, noNamedPairing, noAdvertisement, permissionDenied,
         bluetoothOff, unsupported, notReady, inProgress, noVerifiedControl

    var errorDescription: String? {
        switch self {
        case .savedPairing:
            return "Enco Air5 Pro is listed in this Mac’s paired devices. This confirms a saved pairing, not a live controls connection. No settings were read or changed."
        case .advertised:
            return "Found a nearby Bluetooth advertisement named Enco Air5 Pro. This does not confirm a control connection. No settings were read or changed."
        case .noNamedPairing:
            return "No pairing named Enco Air5 Pro was found. Check the name in System Settings > Bluetooth. A renamed pair may not be recognized."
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
                // No verified vendor service UUID for this exact model. Brief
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
        guard Air5ProName.matches(advertised ?? peripheral.name) else { return }
        MainActor.assumeIsolated {
            guard central === manager, started, pending != nil else { return }
            finish(DiscoveryIssue.advertised)
        }
    }
}
#endif
