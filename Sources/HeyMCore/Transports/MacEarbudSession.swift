#if os(macOS)
import Foundation
@preconcurrency import IOBluetooth

/// Only opens the paired, existing audio device's advertised settings service.
/// Never pairs devices, guesses channel numbers, takes over the audio profile,
/// or sends writes to discover which commands might exist.
@MainActor
final class MacEarbudSession: NSObject, IOBluetoothRFCOMMChannelDelegate {
    private static let serviceBytes = Data([0x00,0x00,0x07,0x9A,0xD1,0x02,0x11,0xE1,
                                            0x9B,0x23,0x00,0x02,0x5B,0x00,0xA5,0xA5])
    private var channel: IOBluetoothRFCOMMChannel?
    private var openResult: CheckedContinuation<Void, Error>?
    private var reply: Pending?
    private var outbound: [UInt8: NSMutableData] = [:]
    private var timer: Task<Void, Never>?
    private var decoder = EarbudFrameDecoder()
    private var nextSequence: UInt8 = 1
    var onUnexpectedClose: (@MainActor (Error) -> Void)?
    private var closed = false
    private var identityConfirmed = false
    private var writableModel = false
    private var bitmap: [UInt8] = []
    private var activeControls: Set<Capability> = []
    private var name: String?

    private struct Pending {
        let command: UInt16
        let sequence: UInt8
        let completion: CheckedContinuation<[UInt8], Error>
    }

    func openAndIdentify() async throws -> EarbudSnapshot {
        guard !closed, channel == nil else {
            throw EarbudTransportError.unavailable
        }
        let uuid = IOBluetoothSDPUUID(data: Self.serviceBytes)
        let paired = (IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice]) ?? []
        let devices = paired.filter {
            $0.isConnected() && (EarbudDiscoveryName.matches($0.name) || $0.getServiceRecord(for: uuid) != nil)
        }
        guard devices.count == 1 else {
            if devices.count > 1 { throw LinkIssue.multiple }
            throw LinkIssue.noConnectedPair
        }
        let device = devices[0]
        var channelID: BluetoothRFCOMMChannelID = 0
        guard let record = device.getServiceRecord(for: uuid),
              record.getRFCOMMChannelID(&channelID) == 0, (1...30).contains(channelID) else {
            throw LinkIssue.missingService
        }
        name = device.name
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            openResult = continuation
            armTimer(seconds: 8)
            var opened: IOBluetoothRFCOMMChannel?
            let rc = device.openRFCOMMChannelAsync(&opened, withChannelID: channelID, delegate: self)
            channel = opened
            if rc != 0 || opened == nil { close(LinkIssue.openFailed) }
        }
        // Standard read-only handshake and product identity. A friendly name
        // alone must never select a settings profile.
        let capabilities = try await transact(.capabilities)
        guard !capabilities.isEmpty, capabilities.count <= 64 else {
            throw EarbudTransportError.notConfirmed
        }
        bitmap = capabilities
        let identity = try await transact(.productID)
        guard let product = Air5ProProfile.product(identity), product != 0, product != 0xFFFFFF else {
            throw LinkIssue.unverifiedModel
        }
        identityConfirmed = true
        // Battery uses one query schema regardless of the writable profile.
        // Only confirmed product IDs may interpret or change model-specific settings.
        writableModel = product == Air5ProProfile.productID
        return try await refresh()
    }

    func refresh() async throws -> EarbudSnapshot {
        guard identityConfirmed, !closed else { throw EarbudTransportError.notConnected }
        activeControls = []
        var noise: NoiseMode?, eq: EQPreset?, battery: BatteryState?
        if Air5ProProfile.hasBit(1, in: bitmap) {
            do { battery = EarbudBatteryReport.decode(try await transact(.battery)) }
            catch LinkIssue.deviceRejected { /* optional source returned no usable reading */ }
        }
        if writableModel && Air5ProProfile.hasBit(8, in: bitmap) {
            do { noise = Air5ProProfile.noise(try await transact(.readNoise)) }
            catch LinkIssue.deviceRejected { /* leave just this feature disabled */ }
        }
        if writableModel && Air5ProProfile.hasBit(10, in: bitmap) {
            do { eq = Air5ProProfile.eq(try await transact(.readEQ)) }
            catch LinkIssue.deviceRejected { /* leave just this feature disabled */ }
        }
        if battery != nil { activeControls.insert(.battery) }
        if noise != nil { activeControls.insert(.noiseControl) }
        if eq != nil { activeControls.insert(.equalizer) }
        guard writableModel || !activeControls.isEmpty else { throw LinkIssue.unverifiedModel }
        return EarbudSnapshot(deviceName: name, battery: battery ?? .init(), noiseMode: noise, eqPreset: eq,
                              capabilities: activeControls,
                              supportedNoiseModes: noise == nil ? [] : [.off, .cancellation, .transparency],
                              supportedEQPresets: eq == nil ? [] : [.balanced, .bass, .vocals])
    }

    func setNoise(_ value: NoiseMode) async throws -> EarbudSnapshot {
        guard !closed, identityConfirmed, writableModel, activeControls.contains(.noiseControl),
              value != .adaptive else { throw EarbudTransportError.unsupported }
        _ = try await transact(.air5ProNoise(value))
        let readback = try await refresh()
        guard readback.noiseMode == value else { throw EarbudTransportError.notConfirmed }
        return readback
    }

    func setEQ(_ value: EQPreset) async throws -> EarbudSnapshot {
        guard !closed, identityConfirmed, writableModel, activeControls.contains(.equalizer) else {
            throw EarbudTransportError.unsupported
        }
        _ = try await transact(.air5ProEQ(value))
        let readback = try await refresh()
        guard readback.eqPreset == value else { throw EarbudTransportError.notConfirmed }
        return readback
    }

    private func transact(_ request: EarbudRequest) async throws -> [UInt8] {
        try Task.checkCancellation()
        guard let channel, !closed, reply == nil else { throw EarbudTransportError.notConnected }
        let seq = nextSequence
        nextSequence = seq >= 0xFE ? 1 : seq + 1
        let bytes = try request.encoded(sequence: seq)
        let buffer = NSMutableData(data: Data(bytes))
        // A reply can beat delivery of its local write-complete callback. Hold
        // each buffer independently until write completion or channel shutdown.
        guard outbound.count < 4, outbound[seq] == nil,
              bytes.count <= Int(channel.getMTU()) else {
            close(EarbudTransportError.notConfirmed); throw EarbudTransportError.notConfirmed
        }
        outbound[seq] = buffer
        return try await withCheckedThrowingContinuation { continuation in
            reply = .init(command: request.command, sequence: seq, completion: continuation)
            armTimer(seconds: 3)
            let rc = channel.writeAsync(buffer.mutableBytes, length: UInt16(bytes.count),
                                        refcon: UnsafeMutableRawPointer(bitPattern: Int(seq)))
            if rc != 0 { close(LinkIssue.writeFailed) }
        }
    }

    private func armTimer(seconds: UInt64) {
        timer?.cancel()
        timer = Task { @MainActor [weak self] in
            do { try await Task.sleep(nanoseconds: seconds * 1_000_000_000) }
            catch { return }
            self?.close(EarbudTransportError.timeout)
        }
    }

    func close(_ error: Error = CancellationError()) {
        guard !closed else { return }
        closed = true
        identityConfirmed = false
        writableModel = false
        activeControls = []
        timer?.cancel(); timer = nil
        let opening = openResult, waiting = reply
        openResult = nil; reply = nil
        if let channel {
            _ = channel.setDelegate(nil)
            _ = channel.close()
        }
        channel = nil
        outbound.removeAll()
        opening?.resume(throwing: error)
        waiting?.completion.resume(throwing: error)
        let notify = onUnexpectedClose
        onUnexpectedClose = nil
        if !(error is CancellationError) { notify?(error) }
    }

    private func received(_ chunk: Data) {
        guard !closed else { return }
        do {
            for frame in try decoder.append(chunk) {
                guard let waiting = reply, frame.command == (waiting.command | 0x8000),
                      frame.sequence == waiting.sequence else { continue }
                timer?.cancel(); timer = nil
                reply = nil
                guard let status = frame.payload.first else {
                    waiting.completion.resume(throwing: EarbudTransportError.notConfirmed)
                    close(EarbudTransportError.notConfirmed); return
                }
                if status == 0 { waiting.completion.resume(returning: Array(frame.payload.dropFirst())) }
                else { waiting.completion.resume(throwing: LinkIssue.deviceRejected) }
            }
        } catch { close(error) }
    }

    // Copy the short-lived incoming pointer before returning to IOBluetooth.
    // FIFO dispatch on the main queue preserves RFCOMM chunk order.
    nonisolated func rfcommChannelData(_ channel: IOBluetoothRFCOMMChannel!,
                                       data: UnsafeMutableRawPointer!, length: Int) {
        guard let data, length > 0, length <= 4096 else {
            DispatchQueue.main.async { [weak self] in self?.close(EarbudTransportError.notConfirmed) }
            return
        }
        let chunk = Data(bytes: data, count: length)
        DispatchQueue.main.async { [weak self] in self?.received(chunk) }
    }

    nonisolated func rfcommChannelOpenComplete(_ channel: IOBluetoothRFCOMMChannel!, status: IOReturn) {
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.closed, let waiting = self.openResult else { return }
            if status != 0 { self.close(LinkIssue.openFailed); return }
            self.timer?.cancel(); self.timer = nil; self.openResult = nil
            waiting.resume()
        }
    }

    nonisolated func rfcommChannelWriteComplete(_ channel: IOBluetoothRFCOMMChannel!,
                                                refcon: UnsafeMutableRawPointer!, status: IOReturn) {
        guard let seq = UInt8(exactly: Int(bitPattern: refcon)) else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.outbound.removeValue(forKey: seq) != nil else { return }
            if status != 0 { self.close(LinkIssue.writeFailed) }
        }
    }

    nonisolated func rfcommChannelClosed(_ channel: IOBluetoothRFCOMMChannel!) {
        DispatchQueue.main.async { [weak self] in self?.close(EarbudTransportError.notConnected) }
    }
}

private enum LinkIssue: Error, LocalizedError {
    case noConnectedPair, multiple, missingService, openFailed, writeFailed, deviceRejected, unverifiedModel
    var errorDescription: String? {
        switch self {
        case .noConnectedPair: return "Connect your earbuds in System Settings > Bluetooth, then try again."
        case .multiple: return "More than one matching pair is connected. Keep only the pair you want to control connected and try again."
        case .missingService: return "The earbuds are connected for audio, but macOS has no record of their supported control service."
        case .openFailed: return "The earbuds’ settings channel could not open. Check the connection and close other control apps."
        case .writeFailed: return "The Bluetooth settings request could not be sent."
        case .deviceRejected: return "The earbuds did not accept this setting. No change was confirmed."
        case .unverifiedModel: return "A settings service answered, but this model has no verified control profile in HeyM. No settings were changed."
        }
    }
}
#endif
