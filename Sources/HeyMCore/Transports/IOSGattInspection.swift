#if os(iOS)
import Foundation
@preconcurrency import CoreBluetooth
import AVFoundation
import CallKit
import UIKit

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
    private var metadataTimer: Task<Void, Never>?
    private var probeTask: Task<Void, Never>?
    private var waiting: PendingRequest?
    private var decoder = EarbudFrameDecoder(includeFitEvents: true, includeFragmentedReplies: true)
    private var fitContinuation: CheckedContinuation<EarbudFitResult, Error>?
    private var fitTimer: Task<Void, Never>?
    private var fitRunning = false
    private var fitCancelRequested = false
    private var fitStartSent = false
    private var earlyFitResult: EarbudFitResult?
    private var ambiguousFitResult = false
    private var locatorRunning = false
    private var locatorStopRequested = false
    private var locatorContinuation: CheckedContinuation<Void, Error>?
    private var locatorTimer: Task<Void, Never>?
    // Memory-only transport identity for stop recovery. Never exposed in
    // inspection, logs, files, or service diagnostics.
    var pendingRecoveryEndpoint: UUID?
    private(set) var unconfirmedLocatorEndpoint: UUID?
    // Do not reuse a sequence within this physical connection; a very late
    // command response must never be matched to a different query.
    private var seq = 1
    private var started = false
    private var closed = false
    private var active = false
    private var foundServices = false
    private var pendingServices: Set<ObjectIdentifier> = []
    private var discoveredServices: [CBService] = []
    private var nearby: [UUID: CBPeripheral] = [:]
    private var nearbyVendor = Set<UUID>()
    private var serviceInventory: [EarbudGattService] = []
    private var controlDetail: String?
    private var endpointDescription = ""
    private var selectedService: CBService?
    private var selectedNotifyService: CBService?
    private var writeType: CBCharacteristicWriteType?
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
                do { try await Task.sleep(nanoseconds: 45_000_000_000) } catch { return }
                guard let self, self.opening != nil else { return }
                self.linkFailed(EarbudTransportError.timeout)
            }
        }
    }

    func refresh() async throws -> EarbudSnapshot {
        guard active, !closed, let controller else { throw EarbudTransportError.notConnected }
        let snapshot = try await controller.refresh()
        guard !snapshot.capabilities.isEmpty || !snapshot.gestureAssignments.isEmpty || !snapshot.air5ProToggles.isEmpty || !snapshot.customEqualizers.isEmpty || snapshot.fitTestAvailable || snapshot.locatorAvailable else {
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

    func setToggle(_ feature: Air5ProToggle, enabled: Bool) async throws -> EarbudSnapshot {
        guard active, !closed, let controller else { throw EarbudTransportError.notConnected }
        return try await controller.setToggle(feature, enabled: enabled)
    }

    func setCustomEQ(_ id: UInt8, gains: [Int]) async throws -> EarbudSnapshot {
        guard active, !closed, let controller else { throw EarbudTransportError.notConnected }
        return try await controller.setCustomEQ(id, gains: gains)
    }

    func setGesture(_ id: String, action: String) async throws -> EarbudSnapshot {
        guard active, !closed, let controller else { throw EarbudTransportError.notConnected }
        return try await controller.setGesture(id, action: action)
    }

    func runFitTest() async throws -> EarbudSnapshot {
        guard active, !closed, let controller, !fitRunning else { throw EarbudTransportError.notConnected }
        guard UIApplication.shared.applicationState == .active else { throw EarbudTransportError.unavailable }
        fitRunning = true
        let center = NotificationCenter.default
        let tokens = [UIApplication.willResignActiveNotification, UIApplication.didEnterBackgroundNotification,
                      AVAudioSession.interruptionNotification].map { name in
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.cancelFitTest() }
            }
        }
        defer {
            for token in tokens { center.removeObserver(token) }
            fitRunning = false; fitCancelRequested = false; fitStartSent = false
            earlyFitResult = nil; ambiguousFitResult = false
        }
        return try await controller.runFitTest(shouldCancel: { [weak self] in self?.fitCancelRequested ?? true }) { [weak self] in
            guard let self else { throw EarbudTransportError.notConnected }
            return try await self.waitForFitResult()
        }
    }

    func cancelFitTest() {
        // Store issues this only for a pending user-started fit request;
        // a cancellation before its worker starts must suppress the start.
        fitCancelRequested = true
        finishFit(.failure(CancellationError()))
    }

    private func waitForFitResult() async throws -> EarbudFitResult {
        guard !closed, !fitCancelRequested else { throw CancellationError() }
        if ambiguousFitResult { throw EarbudTransportError.notConfirmed }
        if let earlyFitResult { self.earlyFitResult = nil; fitStartSent = false; return earlyFitResult }
        return try await withCheckedThrowingContinuation { continuation in
            fitContinuation = continuation
            fitTimer = Task { @MainActor [weak self] in
                do { try await Task.sleep(nanoseconds: 15_000_000_000) } catch { return }
                guard !Task.isCancelled, let self, self.fitContinuation != nil else { return }
                self.finishFit(.failure(EarbudTransportError.timeout))
            }
        }
    }

    private func finishFit(_ result: Result<EarbudFitResult, Error>) {
        fitTimer?.cancel(); fitTimer = nil
        let continuation = fitContinuation
        fitContinuation = nil
        continuation?.resume(with: result)
    }

    func runLocator(confirmedOutOfEar: Bool) async throws -> EarbudSnapshot {
        guard active, !closed, let controller, !locatorRunning else { throw EarbudTransportError.notConnected }
        guard UIApplication.shared.applicationState == .active,
              !CXCallObserver().calls.contains(where: { !$0.hasEnded }) else {
            throw Report(text: "Finish the current call and keep HeyM open before using Find earbuds.")
        }
        locatorRunning = true
        let center = NotificationCenter.default
        // No recording or audio-session setup. Stop the already requested
        // device tone on a route change, call interruption or backgrounding.
        let names: [Notification.Name] = [
            AVAudioSession.interruptionNotification, AVAudioSession.routeChangeNotification,
            UIApplication.didEnterBackgroundNotification, UIApplication.willResignActiveNotification
        ]
        let tokens = names.map { name in
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.stopLocator() }
            }
        }
        defer {
            for token in tokens { center.removeObserver(token) }
            locatorRunning = false; locatorStopRequested = false
            locatorTimer?.cancel(); locatorTimer = nil
        }
        return try await controller.runLocator(confirmedOutOfEar: confirmedOutOfEar,
            shouldStop: { [weak self] in self?.locatorStopRequested ?? true }) { [weak self] in
                guard let self else { throw EarbudTransportError.notConnected }
                try await self.waitForLocatorStop()
            }
    }

    func stopLocator() {
        // The store invokes this only for a pending explicit locator.
        locatorStopRequested = true
        finishLocator(.success(()))
    }

    private func waitForLocatorStop() async throws {
        guard !closed else { throw EarbudTransportError.notConnected }
        if locatorStopRequested { return }
        try await withCheckedThrowingContinuation { continuation in
            locatorContinuation = continuation
        }
    }

    private func armLocatorDeadline() {
        locatorTimer?.cancel()
        locatorTimer = Task { @MainActor [weak self] in
            do { try await Task.sleep(nanoseconds: 10_000_000_000) } catch { return }
            guard !Task.isCancelled, let self, self.locatorRunning else { return }
            self.stopLocator()
        }
    }

    private func finishLocator(_ result: Result<Void, Error>) {
        locatorTimer?.cancel(); locatorTimer = nil
        let continuation = locatorContinuation
        locatorContinuation = nil
        continuation?.resume(with: result)
    }

    func cancel() { close(CancellationError()) }

    private func close(_ error: Error) {
        guard !closed else { return }
        finishFit(.failure(error))
        finishLocator(.failure(error))
        let notify = active && !(error is CancellationError)
        active = false
        closed = true
        scanTimer?.cancel(); scanTimer = nil
        deadline?.cancel(); deadline = nil
        commandTimer?.cancel(); commandTimer = nil
        metadataTimer?.cancel(); metadataTimer = nil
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
        writer = nil; notifier = nil; selectedService = nil; selectedNotifyService = nil; writeType = nil
        nearby.removeAll(); nearbyVendor.removeAll(); discoveredServices.removeAll()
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
            vendorProbe: vendorProbe, vendorSnapshot: snapshot,
            serviceInventory: serviceInventory, controlDetail: controlDetail)
        opening = nil
        deadline?.cancel(); deadline = nil
        scanTimer?.cancel(); scanTimer = nil
        probeTask = nil
        let live = snapshot.map { !$0.capabilities.isEmpty || !$0.gestureAssignments.isEmpty || !$0.air5ProToggles.isEmpty || !$0.customEqualizers.isEmpty || $0.fitTestAvailable || $0.locatorAvailable } ?? false
        if live { active = true }
        else { close(CancellationError()) }
        continuation.resume(returning: .init(inspection: report, snapshot: live ? snapshot : nil))
    }

    private func linkFailed(_ error: Error) {
        if opening != nil, foundServices {
            updateInventory()
            // Preserve only any already verified standard GATT metadata.
            // A timed-out vendor operation never becomes a live session.
            if vendorReport == .channelsPresent { vendorProbe = .noResponse }
            controlDetail = endpointDescription + " The Bluetooth check did not complete: " + error.localizedDescription
            finishInspection()
        } else {
            close(error)
        }
    }

    private func connected(_ central: CBCentralManager, service: CBUUID) -> [CBPeripheral] {
        central.retrieveConnectedPeripherals(withServices: [service]).filter { Air5ProDiscovery.matches($0.name) }
    }

    private func chooseEndpoint(_ central: CBCentralManager, includeNearby: Bool) {
        guard opening != nil, peripheral == nil, !closed else { return }
        let vendor = connected(central, service: Self.vendor)
        let metadata = connected(central, service: Self.batteryService)
            + connected(central, service: Self.deviceInformation)
        if !includeNearby && vendor.isEmpty { return }
        let choice = Air5ProDiscovery.choose(connectedVendor: vendor.map(\.identifier),
            advertisedVendor: includeNearby ? Array(nearbyVendor) : [],
            advertisedModel: includeNearby ? Array(nearby.keys) : [],
            connectedMetadata: metadata.map(\.identifier))
        switch choice {
        case .ambiguous:
            close(Report(text: "More than one Air5 Pro control endpoint is visible. Keep only your pair nearby and try again."))
        case .none:
            close(Report(text: "No Air5 Pro settings endpoint was found. Connect your pair for audio, open the case and try again."))
        case .selected(let id):
            guard let target = vendor.first(where: { $0.identifier == id })
                ?? nearby[id] ?? metadata.first(where: { $0.identifier == id }) else { return }
            if vendor.contains(where: { $0.identifier == id }) {
                endpointDescription = "Existing settings-service connection."
            } else if nearby[id] != nil {
                endpointDescription = "Nearby Air5 Pro LE endpoint selected by your check."
            } else {
                endpointDescription = "Existing system metadata connection."
            }
            controlDetail = endpointDescription
            scanTimer?.cancel(); scanTimer = nil
            if central.isScanning { central.stopScan() }
            peripheral = target
            target.delegate = self
            central.connect(target, options: nil)
        }
    }

    private func begin(_ central: CBCentralManager) {
        guard !started else { return }
        started = true
        chooseEndpoint(central, includeNearby: false)
        guard peripheral == nil, opening != nil, !closed else { return }
        // The system's audio peripheral may expose only standard battery
        // metadata. Scan for one explicitly named, connectable Air5 Pro LE
        // control interface before choosing that generic fallback. Never
        // select an unrelated device or bypass the system's pairing UI.
        central.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])
        scanTimer = Task { @MainActor [weak self, weak central] in
            do { try await Task.sleep(nanoseconds: 5_000_000_000) } catch { return }
            guard !Task.isCancelled, let self, let central else { return }
            self.chooseEndpoint(central, includeNearby: true)
        }
    }

    private func updateInventory() {
        func labels(_ properties: CBCharacteristicProperties) -> [String] {
            var result: [String] = []
            if properties.contains(.read) { result.append("Read") }
            if properties.contains(.write) { result.append("Write") }
            if properties.contains(.writeWithoutResponse) { result.append("Write without response") }
            if properties.contains(.notify) { result.append("Notify") }
            if properties.contains(.indicate) { result.append("Indicate") }
            if properties.contains(.broadcast) { result.append("Broadcast") }
            return result
        }
        serviceInventory = discoveredServices.enumerated().map { index, service in
            let chars: [EarbudGattCharacteristic] = (service.characteristics ?? []).prefix(64).enumerated().map { item, char in
                .init(id: "\(index)-\(item)", uuid: char.uuid.uuidString, properties: labels(char.properties))
            }
            return .init(id: "\(index)", uuid: service.uuid.uuidString, characteristics: chars)
        }
    }

    private func identifyChannels() {
        // GattDevice.java in the supplied APK chooses its service UUID from
        // model configuration, but uses the exact fixed command and notify
        // characteristics. Match these as one unique pair on the same
        // discovered service, not any generic writable characteristics.
        let commands: [(CBService, CBCharacteristic)] = discoveredServices.flatMap { service in
            (service.characteristics ?? []).filter { $0.uuid == Self.outgoing }.map { (service, $0) }
        }
        let updates: [(CBService, CBCharacteristic)] = discoveredServices.flatMap { service in
            (service.characteristics ?? []).filter { $0.uuid == Self.incoming }.map { (service, $0) }
        }
        let unique = commands.count == 1 && updates.count == 1
        // Android GattConnection subscribes under default 079A even if the
        // model-configured outbound parent UUID differs. Accept only this
        // deterministic split or one unique same-service pair.
        let valid = unique && (commands[0].0 === updates[0].0 || updates[0].0.uuid == Self.vendor)
            && !commands[0].1.properties.intersection([.write, .writeWithoutResponse]).isEmpty
            && !updates[0].1.properties.intersection([.notify, .indicate]).isEmpty
        let containsKnown = discoveredServices.contains { service in
            service.uuid == Self.vendor || (service.characteristics ?? []).contains {
                $0.uuid == Self.outgoing || $0.uuid == Self.incoming
            }
        }
        if valid {
            selectedService = commands[0].0; writer = commands[0].1
            selectedNotifyService = updates[0].0; notifier = updates[0].1
            vendorReport = .channelsPresent
        } else if commands.count > 1 || updates.count > 1 {
            vendorReport = .ambiguous
            controlDetail = endpointDescription + " Multiple exact settings-channel pairs were discovered. No query was sent."
        } else {
            vendorReport = containsKnown ? .incomplete : .notVisible
            controlDetail = endpointDescription + (containsKnown
                ? " The expected command and notification characteristics are incomplete or lack required properties."
                : " No service contains the exact HeyMelody command and notification characteristics.")
        }
        let batteries = discoveredServices.filter { $0.uuid == Self.batteryService }
            .flatMap { $0.characteristics ?? [] }.filter { $0.uuid == Self.batteryLevel && $0.properties.contains(.read) }
        if batteries.count == 1 { batteryCharacteristic = batteries[0] }
        let revisions = discoveredServices.filter { $0.uuid == Self.deviceInformation }
            .flatMap { $0.characteristics ?? [] }.filter { $0.uuid == Self.firmware && $0.properties.contains(.read) }
        if revisions.count == 1 { firmwareCharacteristic = revisions[0] }
    }

    private func readMetadataOrProbe(_ target: CBPeripheral) {
        guard opening != nil, !closed, pendingServices.isEmpty else { return }
        let readable = [batteryCharacteristic, firmwareCharacteristic].compactMap { $0 }
        if readable.isEmpty { startSubscription(target); return }
        pendingReads = Set(readable.map { $0.uuid })
        // The optional standard battery/firmware metadata must not hold the
        // real settings probe hostage if a device doesn't answer it.
        metadataTimer = Task { @MainActor [weak self, weak target] in
            do { try await Task.sleep(nanoseconds: 2_000_000_000) } catch { return }
            guard !Task.isCancelled, let self, let target, self.opening != nil,
                  !self.closed, !self.pendingReads.isEmpty else { return }
            self.pendingReads.removeAll()
            self.startSubscription(target)
        }
        for characteristic in readable { target.readValue(for: characteristic) }
    }

    private func startSubscription(_ target: CBPeripheral) {
        metadataTimer?.cancel(); metadataTimer = nil
        guard vendorReport == .channelsPresent, let writer, let notifier else {
            vendorProbe = .unavailable
            finishInspection()
            return
        }
        // Follow the characteristic's actual advertised write properties.
        // Prefer the official APK's acknowledged ATT write; a no-response
        // endpoint still requires a device protocol response and readback.
        if writer.properties.contains(.write) { writeType = .withResponse }
        else if writer.properties.contains(.writeWithoutResponse) { writeType = .withoutResponse }
        else {
            vendorProbe = .unavailable
            controlDetail = endpointDescription + " The exact command characteristic does not support writing."
            finishInspection()
            return
        }
        let mode = writeType == .withResponse ? "Write with response" : "Write without ATT response"
        controlDetail = endpointDescription + " Exact command/notification pair found; " + mode + "."
        target.setNotifyValue(true, for: notifier)
    }

    private func startVendorProbe() {
        guard probeTask == nil, opening != nil, !closed else { return }
        let control = IOSAir5ProControl(transact: { [weak self] request in
            guard let self else { throw EarbudTransportError.notConnected }
            return try await self.transact(request)
        }, supportsRequest: { [weak self] request in
            guard let self, let target = self.peripheral, let type = self.writeType,
                  let bytes = try? request.encoded(sequence: 1) else { return false }
            return bytes.count <= target.maximumWriteValueLength(for: type)
        })
        controller = control
        probeTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let recovery = self.pendingRecoveryEndpoint
                let snapshot = try await control.identify(recoverLocatorStop: recovery != nil && recovery == self.peripheral?.identifier,
                    blockLocator: recovery != nil)
                guard self.opening != nil, !self.closed, !Task.isCancelled else { return }
                self.vendorProbe = .verified
                self.controlDetail = self.endpointDescription + " Air5 Pro identity and protocol replies verified." +
                    (self.pendingRecoveryEndpoint != nil ? " A prior locator stop is unconfirmed; locator is disabled until the original endpoint reconnects." : "")
                self.finishInspection(snapshot)
            } catch {
                guard self.opening != nil, !self.closed else { return }
                self.vendorProbe = error is CancellationError ? .notAttempted : .noResponse
                if let issue = error as? IOSAir5ProIssue, case .differentModel = issue { self.vendorProbe = .differentModel }
                self.controlDetail = self.endpointDescription + " Settings query failed: " + error.localizedDescription
                self.finishInspection()
            }
        }
    }

    private func transact(_ request: EarbudRequest) async throws -> [UInt8] {
        try Task.checkCancellation()
        guard !closed, waiting == nil, let peripheral, let writer, let notifier, let writeType,
              peripheral.state == .connected, notifier.isNotifying else { throw EarbudTransportError.notConnected }
        if case .locator(true) = request, locatorStopRequested { throw CancellationError() }
        guard seq < 255 else { throw EarbudTransportError.notConnected }
        // Reserve a unique valid sequence for the stop before any audible
        // test starts. Never send a start with no possible stop sequence.
        switch request {
        case .locator(true), .fitTest(true): guard seq <= 253 else { throw EarbudTransportError.notConnected }
        default: break
        }
        let requestSequence = UInt8(seq)
        seq += 1
        decoder = EarbudFrameDecoder(includeFitEvents: true, includeFragmentedReplies: true)
        let data = Data(try request.encoded(sequence: requestSequence))
        guard data.count <= peripheral.maximumWriteValueLength(for: writeType),
              writeType == .withResponse || peripheral.canSendWriteWithoutResponse else {
            throw EarbudTransportError.notConfirmed
        }
        let response: [UInt8] = try await withCheckedThrowingContinuation { continuation in
            waiting = .init(command: request.command, sequence: requestSequence, continuation: continuation,
                            wrote: writeType == .withoutResponse)
            commandTimer = Task { @MainActor [weak self] in
                do { try await Task.sleep(nanoseconds: 3_000_000_000) } catch { return }
                // A retired timer may resume just as a newer request starts.
                guard !Task.isCancelled, let self, let operation = self.waiting,
                      operation.sequence == requestSequence else { return }
                // An optional query may be ignored. If the acknowledged
                // write callback completed (or a no-response send queued),
                // retire this unique sequence and let the profile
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
            if case .fitTest(true) = request {
                fitStartSent = true; earlyFitResult = nil; ambiguousFitResult = false
            }
            if case .locator(true) = request {
                unconfirmedLocatorEndpoint = peripheral.identifier
                armLocatorDeadline() // from the command send, not the ACK
            }
            peripheral.writeValue(data, for: writer, type: writeType)
        }
        if case .locator(false) = request {
            unconfirmedLocatorEndpoint = nil
            if pendingRecoveryEndpoint == peripheral.identifier { pendingRecoveryEndpoint = nil }
            locatorTimer?.cancel(); locatorTimer = nil
        }
        return response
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
                if fitRunning, fitStartSent, let result = Air5ProFeatureWire.fit(frame.command, payload: frame.payload) {
                    if fitContinuation != nil {
                        fitStartSent = false
                        finishFit(.success(result))
                    } else if let earlyFitResult, earlyFitResult != result {
                        ambiguousFitResult = true
                    } else { earlyFitResult = result }
                    continue
                }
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
                  Air5ProDiscovery.matches(advertisedName) || Air5ProDiscovery.matches(candidate.name),
                  (advertisementData[CBAdvertisementDataIsConnectable] as? NSNumber)?.boolValue != false else { return }
            if nearby.count < 16 || nearby[candidate.identifier] != nil {
                nearby[candidate.identifier] = candidate
                let advertised = (advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID] ?? [])
                    + (advertisementData[CBAdvertisementDataOverflowServiceUUIDsKey] as? [CBUUID] ?? [])
                if advertised.contains(Self.vendor) { nearbyVendor.insert(candidate.identifier) }
            }
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didConnect target: CBPeripheral) {
        MainActor.assumeIsolated {
            guard manager === central, peripheral === target, opening != nil, !closed else { return }
            // The official APK chooses the parent service from per-model
            // configuration. The command/reply characteristic UUIDs stay fixed.
            target.discoverServices(nil)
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
            guard services.count <= 48 else {
                vendorProbe = .unavailable
                controlDetail = endpointDescription + " Too many services for an unambiguous safe check."
                finishInspection(); return
            }
            discoveredServices = services
            pendingServices = Set(services.map { ObjectIdentifier($0) })
            guard !pendingServices.isEmpty else {
                vendorReport = .notVisible; vendorProbe = .unavailable
                controlDetail = endpointDescription + " No GATT services were reported."
                finishInspection(); return
            }
            for service in services { target.discoverCharacteristics(nil, for: service) }
        }
    }

    nonisolated func peripheral(_ target: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        MainActor.assumeIsolated {
            guard peripheral === target, opening != nil, !closed,
                  pendingServices.remove(ObjectIdentifier(service)) != nil else { return }
            if error != nil {
                // Standard metadata is optional. Other incomplete service
                // discovery could hide a duplicate control route; fail closed.
                if service.uuid != Self.batteryService && service.uuid != Self.deviceInformation {
                    updateInventory()
                    vendorReport = .incomplete; vendorProbe = .unavailable
                    controlDetail = endpointDescription + " Characteristic discovery did not complete: " + service.uuid.uuidString
                    finishInspection(); return
                }
            }
            guard pendingServices.isEmpty else { return }
            updateInventory()
            identifyChannels()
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
            guard peripheral === target, writer === characteristic, writeType == .withResponse,
                  var operation = waiting, !closed else { return }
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
            if invalidatedServices.contains(where: { $0 === selectedService || $0 === selectedNotifyService }) {
                linkFailed(EarbudTransportError.notConnected)
            }
        }
    }
}
#endif
