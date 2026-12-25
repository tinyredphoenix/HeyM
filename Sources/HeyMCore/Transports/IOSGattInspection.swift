#if os(iOS)
import Foundation
@preconcurrency import CoreBluetooth

/// Foreground, user-requested Air5 Pro session. The ordinary command framing
/// and GATT endpoint are supported by the locally supplied HeyMelody 117.6.6
/// transport inspection, not a captured Air5 Pro iPhone session. Only retain
/// the link after a matching product identity and actual settings replies.
/// Never pair a nearby advertiser or guess an alternate UUID, auth token,
/// write method, or command. No firmware, serial numbers or raw diagnostics.
@MainActor
final class IOSGattInspection: NSObject, CBCentralManagerDelegate, CBPeripheralDelegate {
    private static let vendor = CBUUID(string: "0000079A-D102-11E1-9B23-00025B00A5A5")
    private static let outgoing = CBUUID(string: "0100079A-D102-11E1-9B23-00025B00A5A5")
    private static let incoming = CBUUID(string: "0200079A-D102-11E1-9B23-00025B00A5A5")
    private static let batteryService = CBUUID(string: "180F")
    private static let batteryLevel = CBUUID(string: "2A19")
    private static let deviceInformation = CBUUID(string: "180A")
    private static let firmware = CBUUID(string: "2A26")

    private struct Report: LocalizedError {
        let text: String
        var errorDescription: String? { text }
    }

    private struct PendingRequest {
        let command: UInt16
        let sequence: UInt8
        let continuation: CheckedContinuation<[UInt8], Error>
        var wrote = false
        var reply: [UInt8]?
    }

    private var manager: CBCentralManager?
    private var peripheral: CBPeripheral?
    private var opening: CheckedContinuation<EarbudInspectionConnection, Error>?
    private var scanTimer: Task<Void, Never>?
    private var deadline: Task<Void, Never>?
    private var commandTimer: Task<Void, Never>?
    private var probeTask: Task<Void, Never>?
    private var waiting: PendingRequest?
    private var decoder = EarbudFrameDecoder()
    // Do not reuse a sequence within this physical connection; a very late
    // command response must never be matched to a different query.
    private var seq = 1
    private var started = false
    private var closed = false
    private var active = false
    private var foundServices = false
    private var pendingServices: Set<CBUUID> = []
    private var batteryCharacteristic: CBCharacteristic?
    private var firmwareCharacteristic: CBCharacteristic?
    private var pendingReads: Set<CBUUID> = []
    private var writer: CBCharacteristic?
    private var notifier: CBCharacteristic?
    private var batteryPercent: Int?
    private var firmwareRevision: String?
    private var vendorReport: EarbudInspection.ControlService = .notChecked
    private var vendorProbe: EarbudInspection.VendorProbe = .notAttempted
    private var controller: IOSAir5ProControl?
    var onUnexpectedClose: (@MainActor (Error) -> Void)?

    func run() async throws -> EarbudInspectionConnection {
        try Task.checkCancellation()
        guard manager == nil, opening == nil, !closed else { throw Report(text: "A Bluetooth check is already running.") }
        return try await withCheckedThrowingContinuation { continuation in
            opening = continuation
            manager = CBCentralManager(delegate: self, queue: .main, options: [
                CBCentralManagerOptionShowPowerAlertKey: false
            ])
            deadline = Task { @MainActor [weak self] in
                do { try await Task.sleep(nanoseconds: 21_000_000_000) } catch { return }
                guard let self, self.opening != nil else { return }
                self.linkFailed(EarbudTransportError.timeout)
            }
        }
    }

    func refresh() async throws -> EarbudSnapshot {
        guard active, !closed, let controller else { throw EarbudTransportError.notConnected }
        let snapshot = try await controller.refresh()
        guard !snapshot.capabilities.isEmpty || !snapshot.gestureAssignments.isEmpty else {
            throw EarbudTransportError.notConfirmed
        }
        return snapshot
    }

    func setNoise(_ value: NoiseMode) async throws -> EarbudSnapshot {
        guard active, !closed, let controller else { throw EarbudTransportError.notConnected }
        return try await controller.setNoiseMode(value)
    }

    func setStrength(_ value: ANCStrength) async throws -> EarbudSnapshot {
        guard active, !closed, let controller else { throw EarbudTransportError.notConnected }
        return try await controller.setStrength(value)
    }

    func setEQ(_ value: EQPreset) async throws -> EarbudSnapshot {
        guard active, !closed, let controller else { throw EarbudTransportError.notConnected }
        return try await controller.setEQ(value)
    }

    func cancel() { close(CancellationError()) }

    private func close(_ error: Error) {
        guard !closed else { return }
        let notify = active && !(error is CancellationError)
        active = false
        closed = true
        scanTimer?.cancel(); scanTimer = nil
        deadline?.cancel(); deadline = nil
        commandTimer?.cancel(); commandTimer = nil
        probeTask?.cancel(); probeTask = nil
        controller = nil
        let operation = waiting, connection = opening
        waiting = nil; opening = nil
        if let manager {
            manager.delegate = nil
            if manager.isScanning { manager.stopScan() }
            if let peripheral {
                peripheral.delegate = nil
                // Release only this app's GATT connection.
                manager.cancelPeripheralConnection(peripheral)
            }
        }
        peripheral = nil; manager = nil
        writer = nil; notifier = nil
        operation?.continuation.resume(throwing: error)
        connection?.resume(throwing: error)
        let callback = onUnexpectedClose
        onUnexpectedClose = nil
        if notify { callback?(error) }
    }

    private func finishInspection(_ snapshot: EarbudSnapshot? = nil) {
        guard let continuation = opening else { return }
        let report = EarbudInspection(deviceName: peripheral?.name, controlService: vendorReport,
            batteryPercent: batteryPercent, firmwareRevision: firmwareRevision,
            vendorProbe: vendorProbe, vendorSnapshot: snapshot)
        opening = nil
        deadline?.cancel(); deadline = nil
        scanTimer?.cancel(); scanTimer = nil
        probeTask = nil
        let live = snapshot.map { !$0.capabilities.isEmpty || !$0.gestureAssignments.isEmpty } ?? false
        if live { active = true }
        else { close(CancellationError()) }
        continuation.resume(returning: .init(inspection: report, snapshot: live ? snapshot : nil))
    }

    private func linkFailed(_ error: Error) {
        if opening != nil, foundServices {
            // Preserve only any already verified standard GATT metadata.
            // A timed-out vendor operation never becomes a live session.
            if vendorReport == .channelsPresent { vendorProbe = .noResponse }
            finishInspection()
        } else {
            close(error)
        }
    }

    private static func matchesAir5Pro(_ value: String?) -> Bool {
        guard let value, value.utf8.count <= 256 else { return false }
        let name = value.lowercased().filter { $0.isLetter || $0.isNumber }
        return ["oppoencoair5pro", "encoair5pro", "leoppoencoair5pro", "leencoair5pro"].contains(name)
    }

    private func inspectSystemConnection(_ central: CBCentralManager) -> Bool {
        // A name by itself proves nothing, and a nearby advertisement is not
        // permission to connect. Only the single existing system-connected
        // Air5 Pro is eligible; identity is subsequently read from the device.
        let candidates = central.retrieveConnectedPeripherals(withServices: [Self.vendor, Self.batteryService])
            .filter { Self.matchesAir5Pro($0.name) }
        guard candidates.count <= 1 else {
            close(Report(text: "More than one Air5 Pro is connected. Disconnect the other pair in Bluetooth settings and try again."))
            return true
        }
        guard let target = candidates.first else { return false }
        scanTimer?.cancel(); scanTimer = nil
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
        scanTimer = Task { @MainActor [weak self] in
            do { try await Task.sleep(nanoseconds: 8_000_000_000) } catch { return }
            self?.close(Report(text: "Connect your OPPO Enco Air5 Pro in Bluetooth settings, then try again. Its settings service must be visible on the iPhone."))
        }
    }

    private func readMetadataOrProbe(_ target: CBPeripheral) {
        guard opening != nil, !closed, pendingServices.isEmpty else { return }
        let readable = [batteryCharacteristic, firmwareCharacteristic].compactMap { $0 }
        if readable.isEmpty { startSubscription(target); return }
        pendingReads = Set(readable.map { $0.uuid })
        for characteristic in readable { target.readValue(for: characteristic) }
    }

    private func startSubscription(_ target: CBPeripheral) {
        guard vendorReport == .channelsPresent, let writer, writer.properties.contains(.write),
              let notifier, Self.matchesAir5Pro(target.name) else {
            vendorProbe = .unavailable
            finishInspection()
            return
        }
        // The locally inspected GATT transport uses writing with response.
        // A successful ATT write does not prove a settings command succeeded.
        target.setNotifyValue(true, for: notifier)
    }

    private func startVendorProbe() {
        guard probeTask == nil, opening != nil, !closed else { return }
        let control = IOSAir5ProControl(transact: { [weak self] request in
            guard let self else { throw EarbudTransportError.notConnected }
            return try await self.transact(request)
        })
        controller = control
        probeTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let snapshot = try await control.identify()
                guard self.opening != nil, !self.closed, !Task.isCancelled else { return }
                self.vendorProbe = .verified
                self.finishInspection(snapshot)
            } catch {
                guard self.opening != nil, !self.closed else { return }
                self.vendorProbe = error is CancellationError ? .notAttempted : .noResponse
                if let issue = error as? IOSAir5ProIssue, case .differentModel = issue { self.vendorProbe = .differentModel }
                self.finishInspection()
            }
        }
    }

    private func transact(_ request: EarbudRequest) async throws -> [UInt8] {
        try Task.checkCancellation()
        guard !closed, waiting == nil, let peripheral, let writer, let notifier,
              peripheral.state == .connected, notifier.isNotifying else { throw EarbudTransportError.notConnected }
        guard seq < 255 else { throw EarbudTransportError.notConnected }
        let requestSequence = UInt8(seq)
        seq += 1
        decoder = EarbudFrameDecoder()
        let data = Data(try request.encoded(sequence: requestSequence))
        guard data.count <= peripheral.maximumWriteValueLength(for: .withResponse) else {
            throw EarbudTransportError.notConfirmed
        }
        return try await withCheckedThrowingContinuation { continuation in
            waiting = .init(command: request.command, sequence: requestSequence, continuation: continuation)
            commandTimer = Task { @MainActor [weak self] in
                do { try await Task.sleep(nanoseconds: 3_000_000_000) } catch { return }
                // A retired timer may resume just as a newer request starts.
                guard !Task.isCancelled, let self, let operation = self.waiting,
                      operation.sequence == requestSequence else { return }
                // An optional query may be ignored. If ATT already confirmed
                // the write, retire this unique sequence and let the profile
                // omit that one reading. Without the write callback we must
                // close the link to avoid attributing a late callback to a
                // subsequent request. Mandatory queries and writes still fail.
                if operation.wrote {
                    self.waiting = nil
                    self.commandTimer = nil
                    operation.continuation.resume(throwing: IOSAir5ProIssue.missingReply)
                } else {
                    self.linkFailed(EarbudTransportError.timeout)
                }
            }
            peripheral.writeValue(data, for: writer, type: .withResponse)
        }
    }

    private func completeRequestIfReady() {
        guard let operation = waiting, operation.wrote, let payload = operation.reply else { return }
        waiting = nil
        commandTimer?.cancel(); commandTimer = nil
        guard let status = payload.first else {
            operation.continuation.resume(throwing: EarbudTransportError.notConfirmed)
            linkFailed(EarbudTransportError.notConfirmed)
            return
        }
        if status == 0 { operation.continuation.resume(returning: Array(payload.dropFirst())) }
        else { operation.continuation.resume(throwing: IOSAir5ProIssue.rejected) }
    }

    private func received(_ bytes: Data) {
        do {
            let frames = try decoder.append(bytes)
            for frame in frames {
                guard var operation = waiting,
                      frame.command == (operation.command | 0x8000),
                      frame.sequence == operation.sequence else { continue }
                if let previous = operation.reply, previous != frame.payload {
                    linkFailed(EarbudTransportError.notConfirmed); return
                }
                operation.reply = frame.payload
                waiting = operation
            }
            completeRequestIfReady()
        } catch { linkFailed(error) }
    }

    nonisolated func centralManagerDidUpdateState(_ central: CBCentralManager) {
        MainActor.assumeIsolated {
            guard manager === central, !closed else { return }
            switch central.state {
            case .poweredOn: begin(central)
            case .unauthorized: close(Report(text: "Allow Bluetooth access in Settings to connect your earbuds."))
            case .poweredOff: close(Report(text: "Bluetooth is off. Turn it on and try again."))
            case .unsupported: close(Report(text: "Bluetooth inspection is unavailable on this device."))
            case .resetting, .unknown:
                if started { close(Report(text: "Bluetooth is restarting. Try again in a moment.")) }
            @unknown default: close(Report(text: "Bluetooth is not ready."))
            }
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didDiscover candidate: CBPeripheral,
                                    advertisementData: [String: Any], rssi RSSI: NSNumber) {
        let advertisedName = advertisementData[CBAdvertisementDataLocalNameKey] as? String
        MainActor.assumeIsolated {
            guard manager === central, opening != nil, !closed, peripheral == nil,
                  Self.matchesAir5Pro(advertisedName) || Self.matchesAir5Pro(candidate.name) else { return }
            _ = inspectSystemConnection(central)
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didConnect target: CBPeripheral) {
        MainActor.assumeIsolated {
            guard manager === central, peripheral === target, opening != nil, !closed else { return }
            target.discoverServices([Self.vendor, Self.batteryService, Self.deviceInformation])
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didFailToConnect target: CBPeripheral, error: Error?) {
        MainActor.assumeIsolated {
            guard manager === central, peripheral === target, !closed else { return }
            linkFailed(Report(text: "Could not open the earbuds’ Bluetooth settings channel."))
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didDisconnectPeripheral target: CBPeripheral, error: Error?) {
        MainActor.assumeIsolated {
            guard manager === central, peripheral === target, !closed else { return }
            linkFailed(Report(text: "The earbuds disconnected. Reconnect before changing settings."))
        }
    }

    nonisolated func peripheral(_ target: CBPeripheral, didDiscoverServices error: Error?) {
        MainActor.assumeIsolated {
            guard peripheral === target, opening != nil, !closed else { return }
            guard error == nil else { linkFailed(Report(text: "Could not inspect the earbuds’ Bluetooth services.")); return }
            foundServices = true
            let services = target.services ?? []
            let vendorServices = services.filter { $0.uuid == Self.vendor }
            let batteries = services.filter { $0.uuid == Self.batteryService }
            let information = services.filter { $0.uuid == Self.deviceInformation }
            if vendorServices.count == 1 { pendingServices.insert(Self.vendor) }
            else { vendorReport = vendorServices.isEmpty ? .notVisible : .ambiguous }
            if batteries.count == 1 { pendingServices.insert(Self.batteryService) }
            if information.count == 1 { pendingServices.insert(Self.deviceInformation) }
            guard !pendingServices.isEmpty else { vendorProbe = .unavailable; finishInspection(); return }
            if vendorServices.count == 1 { target.discoverCharacteristics([Self.outgoing, Self.incoming], for: vendorServices[0]) }
            if batteries.count == 1 { target.discoverCharacteristics([Self.batteryLevel], for: batteries[0]) }
            if information.count == 1 { target.discoverCharacteristics([Self.firmware], for: information[0]) }
        }
    }

    nonisolated func peripheral(_ target: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        MainActor.assumeIsolated {
            guard peripheral === target, opening != nil, !closed, pendingServices.remove(service.uuid) != nil else { return }
            let characteristics = error == nil ? (service.characteristics ?? []) : []
            if service.uuid == Self.vendor {
                let commands = characteristics.filter { $0.uuid == Self.outgoing }
                let updates = characteristics.filter { $0.uuid == Self.incoming }
                let outputOK = commands.count == 1 && !commands[0].properties.intersection([.write, .writeWithoutResponse]).isEmpty
                let inputOK = updates.count == 1 && !updates[0].properties.intersection([.notify, .indicate]).isEmpty
                vendorReport = outputOK && inputOK ? .channelsPresent : .incomplete
                if outputOK && inputOK { writer = commands[0]; notifier = updates[0] }
            } else if service.uuid == Self.batteryService {
                let levels = characteristics.filter { $0.uuid == Self.batteryLevel && $0.properties.contains(.read) }
                if levels.count == 1 { batteryCharacteristic = levels[0] }
            } else if service.uuid == Self.deviceInformation {
                let revisions = characteristics.filter { $0.uuid == Self.firmware && $0.properties.contains(.read) }
                if revisions.count == 1 { firmwareCharacteristic = revisions[0] }
            }
            readMetadataOrProbe(target)
        }
    }

    nonisolated func peripheral(_ target: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        MainActor.assumeIsolated {
            guard peripheral === target, notifier === characteristic, !closed else { return }
            if error != nil || !characteristic.isNotifying { linkFailed(EarbudTransportError.notConfirmed) }
            else if opening != nil { startVendorProbe() }
        }
    }

    nonisolated func peripheral(_ target: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
        MainActor.assumeIsolated {
            guard peripheral === target, writer === characteristic, var operation = waiting, !closed else { return }
            guard error == nil, !operation.wrote else { linkFailed(EarbudTransportError.notConfirmed); return }
            operation.wrote = true
            waiting = operation
            completeRequestIfReady()
        }
    }

    nonisolated func peripheral(_ target: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        MainActor.assumeIsolated {
            guard peripheral === target, !closed else { return }
            if notifier === characteristic {
                if let value = characteristic.value, error == nil { received(value) }
                else { linkFailed(EarbudTransportError.notConfirmed) }
                return
            }
            guard opening != nil,
                  batteryCharacteristic === characteristic || firmwareCharacteristic === characteristic,
                  pendingReads.remove(characteristic.uuid) != nil else { return }
            if error == nil {
                if batteryCharacteristic === characteristic { batteryPercent = InspectionReading.battery(characteristic.value) }
                else { firmwareRevision = InspectionReading.firmware(characteristic.value) }
            }
            if pendingReads.isEmpty { startSubscription(target) }
        }
    }

    nonisolated func peripheral(_ target: CBPeripheral, didModifyServices invalidatedServices: [CBService]) {
        MainActor.assumeIsolated {
            guard peripheral === target, !closed else { return }
            if invalidatedServices.contains(where: { $0.uuid == Self.vendor }) {
                linkFailed(EarbudTransportError.notConnected)
            }
        }
    }
}
#endif
