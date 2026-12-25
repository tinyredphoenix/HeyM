import Foundation

/// Local-only diagnostics. UUIDs are protocol service/characteristic types;
/// no CBPeripheral identifier, address, serial number, or payload is retained.
public struct EarbudGattCharacteristic: Equatable, Sendable, Identifiable {
    public let id: String
    public let uuid: String
    public let properties: [String]
}
public struct EarbudGattService: Equatable, Sendable, Identifiable {
    public let id: String
    public let uuid: String
    public let characteristics: [EarbudGattCharacteristic]
}

/// Candidate IDs are ephemeral to the caller. A separate named LE interface
/// may exist beside the system's audio/battery interface. Prioritize actual
/// vendor-service evidence over a generic connected Battery Service.
enum Air5ProDiscoveryChoice<ID: Hashable>: Equatable {
    case selected(ID), ambiguous, none
}
enum Air5ProDiscovery {
    static func matches(_ name: String?) -> Bool {
        guard let name, name.utf8.count <= 256 else { return false }
        let normalized = name.lowercased().filter { $0.isLetter || $0.isNumber }
        return ["oppoencoair5pro", "encoair5pro", "leoppoencoair5pro", "leencoair5pro"].contains(normalized)
    }
    static func choose<ID: Hashable>(connectedVendor: [ID], advertisedVendor: [ID],
                                      advertisedModel: [ID], connectedMetadata: [ID]) -> Air5ProDiscoveryChoice<ID> {
        for group in [connectedVendor, advertisedVendor, advertisedModel, connectedMetadata] {
            let distinct = Set(group)
            if distinct.count > 1 { return .ambiguous }
            if let only = distinct.first { return .selected(only) }
        }
        return .none
    }
}
