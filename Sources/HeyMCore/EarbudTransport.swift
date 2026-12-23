import Foundation

/// Implementations must respect cancellation and stop outstanding physical work
/// when disconnected. Writes must independently read back the device state;
/// echoing the request does not constitute confirmation.
@MainActor
public protocol EarbudTransport: AnyObject {
    func connect() async throws -> EarbudSnapshot
    func refresh() async throws -> EarbudSnapshot
    func setNoiseMode(_ mode: NoiseMode) async throws -> EarbudSnapshot
    func setEQPreset(_ preset: EQPreset) async throws -> EarbudSnapshot
    func disconnect()
}

public enum EarbudTransportError: LocalizedError, Sendable {
    case unavailable, notConnected, unsupported, timeout, notConfirmed

    public var errorDescription: String? {
        switch self {
        case .unavailable: return "This build does not yet have a verified earbud control connection."
        case .notConnected: return "Connect your earbuds before changing settings."
        case .unsupported: return "This setting has not been verified for these earbuds."
        case .timeout: return "The earbuds did not respond in time. Try connecting again."
        case .notConfirmed: return "The earbuds did not confirm that change."
        }
    }
}

@MainActor
public final class UnavailableTransport: EarbudTransport {
    public init() {}
    public func connect() async throws -> EarbudSnapshot { throw EarbudTransportError.unavailable }
    public func refresh() async throws -> EarbudSnapshot { throw EarbudTransportError.unavailable }
    public func setNoiseMode(_ mode: NoiseMode) async throws -> EarbudSnapshot { throw EarbudTransportError.unavailable }
    public func setEQPreset(_ preset: EQPreset) async throws -> EarbudSnapshot { throw EarbudTransportError.unavailable }
    public func disconnect() {}
}
