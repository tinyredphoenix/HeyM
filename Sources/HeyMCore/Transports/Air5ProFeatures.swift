import Foundation

/// Human-facing settings from ordinary HeyMelody feature queries. Values
/// are shown only after the identified Air5 Pro returns the requested ID.
public enum Air5ProToggle: String, CaseIterable, Sendable {
    case aliveAudio, gameMode, gameModeMaster, inEarDetection, dualConnection
    case smartVolume, adaptiveVolume, personalizedNoise, bassEnhancement, gamingSpatial

    var featureID: UInt8 {
        switch self {
        case .inEarDetection: return 4
        case .gameMode: return 6
        case .personalizedNoise: return 12
        case .dualConnection: return 17
        case .aliveAudio: return 27
        case .smartVolume: return 28
        case .bassEnhancement: return 29
        case .gamingSpatial: return 39
        case .gameModeMaster: return 40
        case .adaptiveVolume: return 48
        }
    }
}

public struct EarbudEQBand: Equatable, Sendable, Identifiable {
    public let frequency: Int
    public let gain: Int
    public var id: Int { frequency }
    public init(frequency: Int, gain: Int) { self.frequency = frequency; self.gain = gain }
}

public struct EarbudCustomEQ: Equatable, Sendable, Identifiable {
    public let id: UInt8
    public let name: String
    public let minGain: Int
    public let maxGain: Int
    public let selected: Bool
    public let bands: [EarbudEQBand]
    public init(id: UInt8, name: String, minGain: Int, maxGain: Int, selected: Bool, bands: [EarbudEQBand]) {
        self.id = id; self.name = name; self.minGain = minGain; self.maxGain = maxGain
        self.selected = selected; self.bands = bands
    }
}

public enum EarbudFitSeal: String, Sendable {
    case good, fair, poor, unknown
}
public struct EarbudFitResult: Equatable, Sendable {
    public let left: EarbudFitSeal
    public let right: EarbudFitSeal
    public init(left: EarbudFitSeal, right: EarbudFitSeal) { self.left = left; self.right = right }
}

/// Independently implemented interoperability schema based on the supplied
/// APK's PollCommandManager/SetCommandManager and feature DTOs.
/// No proprietary implementation, assets or model configuration copied.
enum Air5ProFeatureWire {
    static func switches(_ bytes: [UInt8], requested: [Air5ProToggle]) -> [Air5ProToggle: Bool]? {
        guard let count = bytes.first, Int(count) <= requested.count,
              bytes.count == 1 + Int(count) * 2 else { return nil }
        var values: [Air5ProToggle: Bool] = [:]
        for index in 0..<Int(count) {
            let id = bytes[1 + 2*index], value = bytes[2 + 2*index]
            guard let key = requested.first(where: { $0.featureID == id }),
                  value <= 1, values[key] == nil else { return nil }
            values[key] = value == 1
        }
        return values
    }

    static func spatial(_ bytes: [UInt8]) -> Bool? {
        // Air5 Pro Alive Audio is earbud-rendered without head tracking.
        guard bytes.count == 1, bytes[0] <= 1 else { return nil }
        return bytes[0] == 1
    }

    static func customEQs(_ bytes: [UInt8]) -> [EarbudCustomEQ]? {
        guard let count = bytes.first, count <= 8 else { return nil }
        var cursor = 1
        var slots: [EarbudCustomEQ] = []
        var ids = Set<UInt8>()
        for _ in 0..<Int(count) {
            guard cursor + 5 <= bytes.count else { return nil }
            let selected = bytes[cursor]
            let minimum = Int(Int8(bitPattern: bytes[cursor+1]))
            let maximum = Int(Int8(bitPattern: bytes[cursor+2]))
            let id = bytes[cursor+3]
            let nameLength = Int(bytes[cursor+4])
            cursor += 5
            guard selected <= 1, minimum < maximum, minimum >= -30, maximum <= 30,
                  id > 2, ids.insert(id).inserted, nameLength <= 64,
                  cursor + nameLength < bytes.count,
                  let name = String(bytes: bytes[cursor..<(cursor+nameLength)], encoding: .utf8),
                  !name.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })
            else { return nil }
            cursor += nameLength
            let bandCount = Int(bytes[cursor]); cursor += 1
            guard (1...16).contains(bandCount), cursor+bandCount*3 <= bytes.count else { return nil }
            var bands: [EarbudEQBand] = []
            for _ in 0..<bandCount {
                let frequency = Int(bytes[cursor]) | (Int(bytes[cursor+1]) << 8)
                let gain = Int(Int8(bitPattern: bytes[cursor+2]))
                cursor += 3
                guard (20...40_000).contains(frequency), (minimum...maximum).contains(gain),
                      !bands.contains(where: { $0.frequency == frequency }) else { return nil }
                bands.append(.init(frequency: frequency, gain: gain))
            }
            slots.append(.init(id: id, name: name, minGain: minimum, maxGain: maximum,
                               selected: selected == 1, bands: bands))
        }
        guard cursor == bytes.count, slots.filter(\.selected).count <= 1 else { return nil }
        return slots
    }

    static func customPayload(_ profile: EarbudCustomEQ, gains: [Int]) -> [UInt8]? {
        let name = Array(profile.name.utf8)
        guard name.count <= 64, profile.id > 2, profile.minGain >= -30, profile.maxGain <= 30,
              profile.minGain < profile.maxGain, gains.count == profile.bands.count,
              (1...16).contains(gains.count), gains.allSatisfy({ (profile.minGain...profile.maxGain).contains($0) }),
              profile.bands.allSatisfy({ (20...40_000).contains($0.frequency) }) else { return nil }
        // Action 2 updates/selects an existing slot, preserving all model data.
        var result: [UInt8] = [2, UInt8(bitPattern: Int8(profile.minGain)),
                               UInt8(bitPattern: Int8(profile.maxGain)), profile.id, UInt8(name.count)]
        result += name; result.append(UInt8(gains.count))
        for (band, gain) in zip(profile.bands, gains) {
            result += [UInt8(truncatingIfNeeded: band.frequency), UInt8(band.frequency >> 8),
                       UInt8(bitPattern: Int8(gain))]
        }
        return result
    }

    static func events(_ bytes: [UInt8]) -> Set<UInt8>? {
        guard let count = bytes.first, bytes.count == Int(count)+1,
              Set(bytes.dropFirst()).count == Int(count) else { return nil }
        return Set(bytes.dropFirst())
    }

    private static func wear(_ bytes: [UInt8]) -> [UInt8: UInt8]? {
        guard let count = bytes.first, (2...3).contains(count),
              bytes.count == 1 + Int(count) * 2 else { return nil }
        var flags: [UInt8: UInt8] = [:]
        for index in 0..<Int(count) {
            let side = bytes[1+index*2]
            guard (1...3).contains(side), flags[side] == nil else { return nil }
            flags[side] = bytes[2+index*2]
        }
        guard flags[1] != nil, flags[2] != nil else { return nil }
        return flags
    }

    static func bothWorn(_ bytes: [UInt8]) -> Bool? {
        guard let flags = wear(bytes), let left = flags[1], let right = flags[2] else { return nil }
        // APK StatusInfo: bit 1 = in-ear, bit 0 = out of case.
        return left & 3 == 3 && right & 3 == 3
    }

    static func bothOutOfEarsAndCase(_ bytes: [UInt8]) -> Bool? {
        guard let flags = wear(bytes), let left = flags[1], let right = flags[2] else { return nil }
        return left & 3 == 1 && right & 3 == 1
    }

    static func fit(_ command: UInt16, payload: [UInt8]) -> EarbudFitResult? {
        if command != 0x0204 && command != 0x8202 { return nil }
        let bytes: [UInt8]
        if command == 0x8202 {
            guard payload.first == 0 else { return nil }
            bytes = Array(payload.dropFirst())
        } else { bytes = payload }
        guard bytes.count == 5, bytes[0] == 4 else { return nil }
        var values: [UInt8: EarbudFitSeal] = [:]
        for base in [1, 3] {
            let side = bytes[base], status = bytes[base+1]
            guard side == 1 || side == 2, values[side] == nil else { return nil }
            switch status {
            case 1: values[side] = .good
            case 0: values[side] = .fair
            case 6: values[side] = .poor
            default: return nil // device error, do not fabricate a result
            }
        }
        guard let left = values[1], let right = values[2] else { return nil }
        return .init(left: left, right: right)
    }
}
