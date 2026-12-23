#if os(iOS)
import Foundation
@preconcurrency import CoreBluetooth

/// Foreground, user-requested inspection only. The UUIDs are this Android
/// package's defaults; some individual models override the service. Finding
/// these declarations does not prove product identity or command support.
@MainActor
final class IOSGattInspection: NSObject, CBCentralManagerDelegate, CBPeripheralDelegate {
    private static let vendor = CBUUID(string: "0000079A-D102-11E1-9B23-00025B00A5A5")
    private static let outgoing = CBUUID(string: "0100079A-D102-11E1-9B23-00025B00A5A5")
    private static let incoming = CBUUID(string: "0200079A-D102-11E1-9B23-00025B00A5A5")
    private static let batteryService = CBUUID(string: "180F")
    private static let batteryLevel = CBUUID(string: "2A19")

    private struct Report: LocalizedError {
        let text: String
        var errorDescription: String? { text }
    }

    private var manager: CBCentralManager?
    private var peripheral: CBPeripheral?
    private var pending: CheckedContinuation<EarbudSnapshot, Error>?
    private var timer: Task<Void, Never>?
    private var deadline: Task<Void, Never>?
    private var started = false
    private var pendingServices: Set<CBUUID> = []
    private var batteryCharacteristic: CBCharacteristic?
    private var batteryPercent: UInt8?
    private var vendorReport: String?
    private var foundServices = false

    func run() async throws -> EarbudSnapshot {
        try Task.checkCancellation()
        guard manager == nil, pending == nil else { throw Report(text: "A Bluetooth check is already running.") }
        return try await withCheckedThrowingContinuation { continuation in
            pending = continuation
            manager = CBCentralManager(delegate: self, queue: .main, options: [
                CBCentralManagerOptionShowPowerAlertKey: false
            ])
            deadline = Task { @MainActor [weak self] in
                do { try await Task.sleep(nanoseconds: 18_000_000_000) } catch { return }
                guard let self else { return }
                if self.foundServices {
                    self.reportInspection()
                } else {
                    self.finish(Report(text: "The earbuds did not finish the Bluetooth check in time. No settings were changed."))
                }
            }
        }
    }

    func cancel() { finish(CancellationError()) }

    private func finish(_ error: Error) {
        guard let continuation = pending else { return }
        pending = nil
        timer?.cancel(); timer = nil
        deadline?.cancel(); deadline = nil
        if let manager {
            manager.delegate = nil
            if manager.isScanning { manager.stopScan() }
            if let peripheral {
                peripheral.delegate = nil
                // Releases this app's link; do not unpair or change audio routing.
                manager.cancelPeripheralConnection(peripheral)
            }
        }
        peripheral = nil
        manager = nil
        started = false
        foundServices = false
        pendingServices.removeAll()
        batteryCharacteristic = nil
        batteryPercent = nil
        vendorReport = nil
        continuation.resume(throwing: error)
    }

    private func inspectSystemConnection(_ central: CBCentralManager) -> Bool {
        // A proximity advertisement or vendor UUID alone is not permission to
        // connect to whoever is nearby. Require a system connection, a matching
        // device family name, and exactly one candidate. Never save identifiers.
        let candidates = central.retrieveConnectedPeripherals(withServices: [Self.vendor, Self.batteryService])
            .filter { EarbudDiscoveryName.matches($0.name) }
        guard candidates.count <= 1 else {
            finish(Report(text: "More than one matching pair is connected. Disconnect the other earbuds in Bluetooth settings and try again."))
            return true
        }
        guard let target = candidates.first else { return false }
        timer?.cancel(); timer = nil
        if central.isScanning { central.stopScan() }
        peripheral = target
        target.delegate = self
        central.connect(target, options: nil)
        return true
    }

    private func begin(_ central: CBCentralManager) {
        guard !started else { return }
        started = true
        guard !inspectSystemConnection(central) else { return }
        central.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])
        timer = Task { @MainActor [weak self] in
            do { try await Task.sleep(nanoseconds: 8_000_000_000) } catch { return }
            self?.finish(Report(text: "No matching earbuds were found. Open the case and connect them in Bluetooth settings, then try again."))
        }
    }

    private func reportInspection() {
        var lines = [vendorReport ?? "The earbud control service could not be fully checked."]
        if let batteryPercent {
            lines.append("Reported battery: \(batteryPercent)%. The device does not identify an individual earbud or case in this reading.")
        }
        lines.append("No earbud settings were changed.")
        finish(Report(text: lines.joined(separator: " ")))
    }

    private func readBatteryOrFinish(_ target: CBPeripheral) {
        guard pendingServices.isEmpty else { return }
        if let characteristic = batteryCharacteristic {
            target.readValue(for: characteristic)
        } else {
            reportInspection()
        }
    }

    nonisolated func centralManagerDidUpdateState(_ central: CBCentralManager) {
        MainActor.assumeIsolated {
            guard manager === central, pending != nil else { return }
            switch central.state {
            case .poweredOn: begin(central)
            case .unauthorized: finish(Report(text: "Allow Bluetooth access in Settings to find your earbuds."))
            case .poweredOff: finish(Report(text: "Bluetooth is off. Turn it on and try again."))
            case .unsupported: finish(Report(text: "Bluetooth inspection is unavailable on this device."))
            case .resetting, .unknown:
                if started { finish(Report(text: "Bluetooth is restarting. Try again in a moment.")) }
            @unknown default: finish(Report(text: "Bluetooth is not ready."))
            }
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didDiscover candidate: CBPeripheral,
                                    advertisementData: [String: Any], rssi RSSI: NSNumber) {
        let advertisedName = advertisementData[CBAdvertisementDataLocalNameKey] as? String
        MainActor.assumeIsolated {
            guard manager === central, pending != nil, peripheral == nil,
                  EarbudDiscoveryName.matches(advertisedName) || EarbudDiscoveryName.matches(candidate.name)
            else { return }
            if !inspectSystemConnection(central) {
                finish(Report(text: "Nearby earbuds found. Their control service is not visible on a current iPhone connection. Connect them in Bluetooth settings and try again."))
            }
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didConnect target: CBPeripheral) {
        MainActor.assumeIsolated {
            guard manager === central, peripheral === target, pending != nil else { return }
            target.discoverServices([Self.vendor, Self.batteryService])
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didFailToConnect target: CBPeripheral, error: Error?) {
        MainActor.assumeIsolated {
            guard manager === central, peripheral === target, pending != nil else { return }
            finish(Report(text: "Could not open the Bluetooth inspection connection. No settings were changed."))
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didDisconnectPeripheral target: CBPeripheral, error: Error?) {
        MainActor.assumeIsolated {
            guard manager === central, peripheral === target, pending != nil else { return }
            finish(Report(text: "The earbuds disconnected before the check finished. No settings were changed."))
        }
    }

    nonisolated func peripheral(_ target: CBPeripheral, didDiscoverServices error: Error?) {
        MainActor.assumeIsolated {
            guard peripheral === target, pending != nil else { return }
            guard error == nil else {
                finish(Report(text: "Could not inspect the earbuds’ Bluetooth services. No settings were changed."))
                return
            }
            foundServices = true
            let services = target.services ?? []
            let vendorServices = services.filter { $0.uuid == Self.vendor }
            let batteries = services.filter { $0.uuid == Self.batteryService }
            if vendorServices.count == 1 {
                pendingServices.insert(Self.vendor)
            } else {
                vendorReport = vendorServices.isEmpty
                    ? "The default earbud control service was not visible on this connection."
                    : "More than one earbud control service was found; none was selected."
            }
            if batteries.count == 1 { pendingServices.insert(Self.batteryService) }
            guard !pendingServices.isEmpty else { reportInspection(); return }
            if vendorServices.count == 1 {
                target.discoverCharacteristics([Self.outgoing, Self.incoming], for: vendorServices[0])
            }
            if batteries.count == 1 {
                target.discoverCharacteristics([Self.batteryLevel], for: batteries[0])
            }
        }
    }

    nonisolated func peripheral(_ target: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        MainActor.assumeIsolated {
            guard peripheral === target, pending != nil,
                  pendingServices.remove(service.uuid) != nil else { return }
            let characteristics = error == nil ? (service.characteristics ?? []) : []
            if service.uuid == Self.vendor {
                let commands = characteristics.filter { $0.uuid == Self.outgoing }
                let updates = characteristics.filter { $0.uuid == Self.incoming }
                let outputOK = commands.count == 1 && !commands[0].properties.intersection([.write, .writeWithoutResponse]).isEmpty
                let inputOK = updates.count == 1 && !updates[0].properties.intersection([.notify, .indicate]).isEmpty
                vendorReport = outputOK && inputOK
                    ? "The earbuds expose the expected Bluetooth command and update channels. Settings control has not been verified."
                    : "The earbud control service is present, but the expected channels were not confirmed."
            } else if service.uuid == Self.batteryService {
                let levels = characteristics.filter { $0.uuid == Self.batteryLevel && $0.properties.contains(.read) }
                if levels.count == 1 { batteryCharacteristic = levels[0] }
            }
            readBatteryOrFinish(target)
        }
    }

    nonisolated func peripheral(_ target: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        MainActor.assumeIsolated {
            guard peripheral === target, pending != nil, batteryCharacteristic === characteristic else { return }
            // Bluetooth SIG Battery Level: one unsigned percent, not a per-ear reading.
            if error == nil, let data = characteristic.value, data.count == 1,
               let value = data.first, value <= 100 { batteryPercent = value }
            reportInspection()
        }
    }
}
#endif
