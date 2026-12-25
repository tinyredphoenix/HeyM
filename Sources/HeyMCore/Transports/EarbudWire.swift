import Foundation

/// Closed vocabulary for the ordinary controls implemented here; no raw-write
/// entry point (in particular, no firmware, factory or other diagnostic opcodes).
enum EarbudRequest: Equatable {
    case capabilities, productID, battery, readNoise, readEQ
    case air5ProNoise(NoiseMode), air5ProEQ(EQPreset)
    case readGestures, iOSNoise(IOSAir5ProNoise)

    var command: UInt16 {
        switch self {
        case .capabilities: return 0x0100
        case .productID: return 0x0103
        case .battery: return 0x0106
        case .readNoise: return 0x010C
        case .readEQ: return 0x010F
        case .readGestures: return 0x0108
        case .iOSNoise: return 0x0404
        case .air5ProNoise: return 0x0404
        case .air5ProEQ: return 0x0406
        }
    }

    func encoded(sequence: UInt8) throws -> [UInt8] {
        guard sequence != 0xFF else { throw EarbudTransportError.unsupported }
        let bytes: [UInt8]
        switch self {
        case .capabilities, .productID, .battery, .readEQ, .readGestures: bytes = []
        case .iOSNoise(let value): bytes = value.payload
        case .readNoise: bytes = [1, 1]
        case .air5ProNoise(let mode):
            let mask: UInt16
            switch mode {
            case .off: mask = 0x0008
            case .cancellation: mask = 0x0010
            case .transparency: mask = 0x0100
            case .adaptive: throw EarbudTransportError.unsupported
            }
            bytes = [1, 1, UInt8(truncatingIfNeeded: mask), UInt8(mask >> 8)]
        case .air5ProEQ(let preset):
            switch preset {
            case .balanced: bytes = [0] // manufacturer's neutral/Ultimate preset
            case .bass: bytes = [1]
            case .vocals: bytes = [2]
            }
        }
        return [0xAA, UInt8(7 + bytes.count), 0, 0, UInt8(truncatingIfNeeded: command),
                UInt8(command >> 8), sequence, UInt8(bytes.count), 0] + bytes
    }
}

struct EarbudReply: Equatable {
    let command: UInt16
    let sequence: UInt8
    let payload: [UInt8]
}

/// Bounded byte-stream decoder. Arbitrary RFCOMM chunks can contain partial
/// or multiple frames. Ignore protocol-level fragments and unsolicited pushes;
/// ordinary capability/identity/settings replies fit a single small frame.
struct EarbudFrameDecoder {
    private var buffer: [UInt8] = []

    mutating func append(_ data: Data) throws -> [EarbudReply] {
        guard data.count <= 4096, buffer.count + data.count <= 6144 else {
            buffer.removeAll(); throw EarbudTransportError.notConfirmed
        }
        buffer.append(contentsOf: data)
        var replies: [EarbudReply] = [], pos = 0
        while pos < buffer.count {
            guard buffer[pos] == 0xAA else { pos += 1; continue }
            guard pos + 1 < buffer.count else { break }
            var length = Int(buffer[pos + 1] & 0x7F), header = pos + 2
            if buffer[pos + 1] & 0x80 != 0 {
                guard header < buffer.count else { break }
                guard buffer[header] & 0x80 == 0 else { throw EarbudTransportError.notConfirmed }
                length |= Int(buffer[header]) << 7
                header += 1
            }
            guard (2...2048).contains(length) else { throw EarbudTransportError.notConfirmed }
            let end = header + length
            guard end <= buffer.count else { break }
            defer { pos = end }
            guard buffer[header] == 0, buffer[header + 1] == 0 else { continue }
            guard length >= 7 else { throw EarbudTransportError.notConfirmed }
            let payloadLength = Int(buffer[header + 5]) | (Int(buffer[header + 6]) << 8)
            guard payloadLength == length - 7 else { throw EarbudTransportError.notConfirmed }
            let cmd = UInt16(buffer[header + 2]) | (UInt16(buffer[header + 3]) << 8)
            let seq = buffer[header + 4]
            if cmd & 0x8000 != 0 && seq != 0xFF {
                replies.append(.init(command: cmd, sequence: seq, payload: Array(buffer[(header + 7)..<end])))
            }
        }
        if pos > 0 { buffer.removeFirst(pos) }
        return replies
    }
}

/// First supported control profile. Other models may reuse this envelope but
/// map buttons, EQ presets and noise masks differently; never reuse this profile
/// by family name. Source: locally checked HeyMelody 117.6.6 (ordinary settings
/// paths), Enco Console's Air5 Pro hardware report, and QuickBuds' public
/// protocol/model documentation. Hardware behavior is not verified by CI.
enum Air5ProProfile {
    static let productID: UInt32 = 0x06C410

    static func product(_ bytes: [UInt8]) -> UInt32? {
        guard bytes.count >= 3 else { return nil }
        return UInt32(bytes[0]) | UInt32(bytes[1]) << 8 | UInt32(bytes[2]) << 16
    }

    static func hasBit(_ bit: Int, in bytes: [UInt8]) -> Bool {
        guard bit >= 0, bit / 8 < bytes.count else { return false }
        return bytes[bit / 8] & (1 << UInt8(bit % 8)) != 0
    }

    static func noise(_ bytes: [UInt8]) -> NoiseMode? {
        guard (3...6).contains(bytes.count), bytes[0] == 1, bytes[1] == 1 else { return nil }
        let mask = bytes.dropFirst(2).enumerated().reduce(UInt32.zero) {
            $0 | UInt32($1.element) << ($1.offset * 8)
        }
        switch mask {
        case 0x0008: return .off
        case 0x0002, 0x0010: return .cancellation
        case 0x0100: return .transparency
        default: return nil
        }
    }

    static func eq(_ bytes: [UInt8]) -> EQPreset? {
        guard bytes.count == 1 else { return nil }
        switch bytes[0] {
        case 0: return .balanced
        case 1: return .bass
        case 2: return .vocals
        default: return nil
        }
    }
}

/// Decode a complete successful 0x0106 battery report (without its status
/// octet). The APK's BatteryInfo splits percent (low 7 bits) and charging
/// (high bit). Some closed cases report zero or omit a part; show unknown.
/// Reject malformed structures instead of inventing or retaining stale levels.
enum EarbudBatteryReport {
    static func decode(_ bytes: [UInt8]) -> BatteryState? {
        guard let rawCount = bytes.first else { return nil }
        let count = Int(rawCount)
        guard (1...3).contains(count), bytes.count == 1 + count * 2 else { return nil }
        var seen = Set<UInt8>(), levels: [UInt8: Int] = [:], charging: [UInt8: Bool] = [:]
        for index in 0..<count {
            let part = bytes[1 + index * 2]
            let level = Int(bytes[2 + index * 2] & 0x7F)
            guard (1...3).contains(part), seen.insert(part).inserted, level <= 100 else { return nil }
            if level > 0 {
                levels[part] = level
                charging[part] = (bytes[2 + index * 2] & 0x80) != 0
            }
        }
        guard !levels.isEmpty else { return nil }
        return BatteryState(left: levels[1], right: levels[2], chargingCase: levels[3],
                            leftCharging: charging[1], rightCharging: charging[2], caseCharging: charging[3])
    }
}
