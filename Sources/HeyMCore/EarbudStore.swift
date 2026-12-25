import Combine
import Foundation

@MainActor
public final class EarbudStore: ObservableObject {
    @Published public private(set) var state = EarbudState()
    private let transport: any EarbudTransport
    private let timeoutNanoseconds: UInt64
    private var pending: Pending?

    private enum Outcome {
        case live(EarbudSnapshot)
        case inspection(EarbudInspection, EarbudSnapshot?)
    }

    private enum Request {
        case connect, refresh, noise(NoiseMode), strength(ANCStrength), eq(EQPreset)
        case toggle(Air5ProToggle, Bool), customEQ(UInt8, [Int]), gesture(String, String), fit, locator
    }

    private final class Pending {
        let id: UUID
        let continuation: CheckedContinuation<Void, Never>
        let request: Request
        var worker: Task<Void, Never>?
        var timeout: Task<Void, Never>?
        init(_ id: UUID, _ request: Request, _ continuation: CheckedContinuation<Void, Never>) {
            self.id = id
            self.request = request
            self.continuation = continuation
        }
    }

    public convenience init() { self.init(transport: UnavailableTransport()) }

    public init(transport: any EarbudTransport, timeoutNanoseconds: UInt64 = 8_000_000_000) {
        self.transport = transport
        self.timeoutNanoseconds = min(max(timeoutNanoseconds, 1_000_000), 60_000_000_000)
        (transport as? any EarbudSessionMonitoring)?.onInvalidation = { [weak self] error in
            guard let self else { return }
            if let current = self.pending {
                self.finish(current.id, .failure(error))
            } else if self.state.connection == .connected {
                var empty = EarbudState()
                empty.lastError = error.localizedDescription
                self.state = empty
            }
        }
    }

    public func connect() async {
        guard state.connection == .disconnected else { return }
        await run(.connect)
    }

    public func refresh() async {
        guard connected() else { return }
        await run(.refresh)
    }

    public func setNoiseMode(_ mode: NoiseMode) async {
        guard connected() else { return }
        guard state.capabilities.contains(.noiseControl), state.supportedNoiseModes.contains(mode) else {
            state.lastError = EarbudTransportError.unsupported.localizedDescription
            return
        }
        await run(.noise(mode))
    }

    public func setNoiseStrength(_ strength: ANCStrength) async {
        guard connected() else { return }
        guard state.noiseMode == .cancellation, state.supportedNoiseStrengths.contains(strength),
              transport is any EarbudStrengthTransport else {
            state.lastError = EarbudTransportError.unsupported.localizedDescription
            return
        }
        await run(.strength(strength))
    }

    public func setEQPreset(_ preset: EQPreset) async {
        guard connected() else { return }
        guard state.capabilities.contains(.equalizer), state.supportedEQPresets.contains(preset) else {
            state.lastError = EarbudTransportError.unsupported.localizedDescription
            return
        }
        await run(.eq(preset))
    }

    public func setAir5ProToggle(_ feature: Air5ProToggle, enabled: Bool) async {
        guard connected() else { return }
        guard state.air5ProToggles[feature] != nil, transport is any EarbudAir5ProFeatureTransport else {
            state.lastError = EarbudTransportError.unsupported.localizedDescription
            return
        }
        await run(.toggle(feature, enabled))
    }

    public func setCustomEqualizer(_ id: UInt8, gains: [Int]) async {
        guard connected() else { return }
        guard let profile = state.customEqualizers.first(where: { $0.id == id }),
              Air5ProFeatureWire.customPayload(profile, gains: gains) != nil,
              transport is any EarbudAir5ProFeatureTransport else {
            state.lastError = EarbudTransportError.unsupported.localizedDescription
            return
        }
        await run(.customEQ(id, gains))
    }

    public func setGestureAssignment(_ id: String, action: String) async {
        guard connected() else { return }
        guard state.gestureAssignments.first(where: { $0.id == id })?.availableActions.contains(action) == true,
              transport is any EarbudAir5ProFeatureTransport else {
            state.lastError = EarbudTransportError.unsupported.localizedDescription
            return
        }
        await run(.gesture(id, action))
    }

    public func runFitTest() async {
        guard connected() else { return }
        guard state.fitTestAvailable, transport is any EarbudAir5ProFeatureTransport else {
            state.lastError = EarbudTransportError.unsupported.localizedDescription
            return
        }
        await run(.fit)
    }

    public func cancelFitTest() async {
        guard let current = pending, case .fit = current.request else { return }
        (transport as? any EarbudAir5ProFeatureTransport)?.cancelFitTest()
    }

    public func runLocator(confirmedOutOfEar: Bool) async {
        guard connected() else { return }
        guard confirmedOutOfEar, state.locatorAvailable, state.locatorReady,
              transport is any EarbudAir5ProFeatureTransport else {
            state.lastError = IOSAir5ProIssue.removeEarbuds.localizedDescription
            return
        }
        await run(.locator)
    }

    public func stopLocator() async {
        guard let current = pending, case .locator = current.request else { return }
        (transport as? any EarbudAir5ProFeatureTransport)?.stopLocator()
    }

    private func cancelDeviceTest(_ request: Request) -> Bool {
        guard let adapter = transport as? any EarbudAir5ProFeatureTransport else { return false }
        switch request {
        case .fit: adapter.cancelFitTest(); return true
        case .locator: adapter.stopLocator(); return true
        default: return false
        }
    }

    public func disconnect() async {
        if let current = pending, cancelDeviceTest(current.request) {
            // Allow the explicit user-requested fit/locator stop to run
            // before releasing a still-available settings connection.
            for _ in 0..<260 {
                guard pending?.id == current.id else { break }
                do { try await Task.sleep(nanoseconds: 50_000_000) } catch { break }
            }
        }
        if let current = pending {
            finish(current.id, .failure(CancellationError()))
        } else {
            transport.disconnect()
            state = EarbudState()
        }
    }

    private func connected() -> Bool {
        guard state.connection == .connected else {
            if state.connection != .connecting { state.lastError = EarbudTransportError.notConnected.localizedDescription }
            return false
        }
        return true
    }

    // One in-flight transport operation, no runaway polling or write queues.
    // A timer can retire the logical operation even when an adapter is late.
    // Token matching keeps late callbacks from reviving a disconnected session.
    private func run(_ request: Request) async {
        guard !Task.isCancelled else { return }
        guard pending == nil else {
            if case .refresh = request { return } // coalesce redundant refreshes
            state.lastError = "Another earbud operation is in progress. Please try again."
            return
        }
        let id = UUID()
        await withTaskCancellationHandler(operation: {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                guard !Task.isCancelled else { continuation.resume(); return }
                let active = Pending(id, request, continuation)
                pending = active
                if case .connect = request {
                    state = EarbudState()
                    state.connection = .connecting
                }
                state.lastError = nil
                active.worker = Task { @MainActor [weak self, transport] in
                    guard !Task.isCancelled else { return }
                    do {
                        let outcome: Outcome
                        switch request {
                        case .connect:
                            if let prober = transport as? any EarbudProbingTransport {
                                let result = try await prober.probe()
                                outcome = .inspection(result.inspection, result.snapshot)
                            } else if let inspector = transport as? any EarbudInspectionTransport {
                                outcome = .inspection(try await inspector.inspect(), nil)
                            } else {
                                outcome = .live(try await transport.connect())
                            }
                        case .refresh: outcome = .live(try await transport.refresh())
                        case .noise(let value): outcome = .live(try await transport.setNoiseMode(value))
                        case .strength(let value):
                            guard let writer = transport as? any EarbudStrengthTransport else { throw EarbudTransportError.unsupported }
                            outcome = .live(try await writer.setNoiseStrength(value))
                        case .eq(let value): outcome = .live(try await transport.setEQPreset(value))
                        case .toggle(let feature, let value):
                            guard let adapter = transport as? any EarbudAir5ProFeatureTransport else { throw EarbudTransportError.unsupported }
                            outcome = .live(try await adapter.setAir5ProToggle(feature, enabled: value))
                        case .customEQ(let id, let gains):
                            guard let adapter = transport as? any EarbudAir5ProFeatureTransport else { throw EarbudTransportError.unsupported }
                            outcome = .live(try await adapter.setCustomEqualizer(id, gains: gains))
                        case .gesture(let id, let action):
                            guard let adapter = transport as? any EarbudAir5ProFeatureTransport else { throw EarbudTransportError.unsupported }
                            outcome = .live(try await adapter.setGestureAssignment(id, action: action))
                        case .fit:
                            guard let adapter = transport as? any EarbudAir5ProFeatureTransport else { throw EarbudTransportError.unsupported }
                            outcome = .live(try await adapter.runFitTest())
                        case .locator:
                            guard let adapter = transport as? any EarbudAir5ProFeatureTransport else { throw EarbudTransportError.unsupported }
                            outcome = .live(try await adapter.runLocator(confirmedOutOfEar: true))
                        }
                        self?.finish(id, .success(outcome))
                    } catch {
                        self?.finish(id, .failure(error))
                    }
                }
                // The iOS production probe may traverse several endpoint and
                // feature reads; the fit test itself may wait 15 seconds.
                // Other transports and deterministic timeout tests are unchanged.
                var limit = timeoutNanoseconds
                #if os(iOS)
                if transport is PlatformEarbudTransport { limit = max(limit, 60_000_000_000) }
                #endif
                active.timeout = Task { @MainActor [weak self, limit] in
                    do { try await Task.sleep(nanoseconds: limit) }
                    catch { return }
                    self?.finish(id, .failure(EarbudTransportError.timeout))
                }
            }
        }, onCancel: { [weak self] in
            Task { @MainActor in
                guard let self, let active = self.pending, active.id == id else { return }
                // Keep a device test worker alive long enough to send stop.
                if !self.cancelDeviceTest(active.request) { self.finish(id, .failure(CancellationError())) }
            }
        })
    }

    private func finish(_ id: UUID, _ result: Result<Outcome, Error>) {
        guard let active = pending, active.id == id else { return }
        pending = nil
        active.worker?.cancel()
        active.timeout?.cancel()
        switch result {
        case .success(.inspection(let report, let snapshot)):
            var observed = snapshot.map { EarbudState(verified: $0) } ?? EarbudState()
            observed.inspection = report
            state = observed
        case .success(.live(let snapshot)):
            var latest = EarbudState(verified: snapshot)
            latest.inspection = state.inspection
            switch active.request {
            case .noise(let expected) where snapshot.noiseMode != expected:
                latest.lastError = EarbudTransportError.notConfirmed.localizedDescription
            case .strength(let expected) where snapshot.noiseStrength != expected || snapshot.noiseMode != .cancellation:
                latest.lastError = EarbudTransportError.notConfirmed.localizedDescription
            case .eq(let expected) where snapshot.eqPreset != expected:
                latest.lastError = EarbudTransportError.notConfirmed.localizedDescription
            case .toggle(let feature, let expected) where snapshot.air5ProToggles[feature] != expected:
                latest.lastError = EarbudTransportError.notConfirmed.localizedDescription
            case .customEQ(let id, let gains) where !snapshot.customEqualizers.contains(where: { $0.id == id && $0.selected && $0.bands.map(\.gain) == gains }):
                latest.lastError = EarbudTransportError.notConfirmed.localizedDescription
            case .gesture(let id, let action) where snapshot.gestureAssignments.first(where: { $0.id == id })?.action != action:
                latest.lastError = EarbudTransportError.notConfirmed.localizedDescription
            default: break
            }
            state = latest
        case .failure(let error):
            transport.disconnect()
            var empty = EarbudState()
            empty.lastError = error is CancellationError ? nil : error.localizedDescription
            state = empty
        }
        active.continuation.resume()
    }
}
