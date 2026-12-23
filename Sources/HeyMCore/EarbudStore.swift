import Combine
import Foundation

@MainActor
public final class EarbudStore: ObservableObject {
    @Published public private(set) var state = EarbudState()
    private let transport: any EarbudTransport
    private let timeoutNanoseconds: UInt64
    private var pending: Pending?

    private enum Request {
        case connect, refresh, noise(NoiseMode), eq(EQPreset)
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

    public func setEQPreset(_ preset: EQPreset) async {
        guard connected() else { return }
        guard state.capabilities.contains(.equalizer), state.supportedEQPresets.contains(preset) else {
            state.lastError = EarbudTransportError.unsupported.localizedDescription
            return
        }
        await run(.eq(preset))
    }

    public func disconnect() async {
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
                if case .connect = request { state.connection = .connecting }
                state.lastError = nil
                active.worker = Task { @MainActor [weak self, transport] in
                    guard !Task.isCancelled else { return }
                    do {
                        let snapshot: EarbudSnapshot
                        switch request {
                        case .connect: snapshot = try await transport.connect()
                        case .refresh: snapshot = try await transport.refresh()
                        case .noise(let value): snapshot = try await transport.setNoiseMode(value)
                        case .eq(let value): snapshot = try await transport.setEQPreset(value)
                        }
                        self?.finish(id, .success(snapshot))
                    } catch {
                        self?.finish(id, .failure(error))
                    }
                }
                active.timeout = Task { @MainActor [weak self, timeoutNanoseconds] in
                    do { try await Task.sleep(nanoseconds: timeoutNanoseconds) }
                    catch { return }
                    self?.finish(id, .failure(EarbudTransportError.timeout))
                }
            }
        }, onCancel: { [weak self] in
            Task { @MainActor in self?.finish(id, .failure(CancellationError())) }
        })
    }

    private func finish(_ id: UUID, _ result: Result<EarbudSnapshot, Error>) {
        guard let active = pending, active.id == id else { return }
        pending = nil
        active.worker?.cancel()
        active.timeout?.cancel()
        switch result {
        case .success(let snapshot):
            var latest = EarbudState(verified: snapshot)
            switch active.request {
            case .noise(let expected) where snapshot.noiseMode != expected:
                latest.lastError = EarbudTransportError.notConfirmed.localizedDescription
            case .eq(let expected) where snapshot.eqPreset != expected:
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
