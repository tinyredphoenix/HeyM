import Foundation
import XCTest
@testable import HeyMCore

/// Synthetic transport fixtures. These verify the codec and profile in this
/// repository; they are not captures and do not demonstrate hardware support.
final class EarbudWireTests: XCTestCase {
    func testCapabilityRequestHasExactHeaderAndCallerSequence() throws {
        XCTAssertEqual(try EarbudRequest.capabilities.encoded(sequence: 0x23),
                       [0xAA, 0x07, 0, 0, 0x00, 0x01, 0x23, 0, 0])
        XCTAssertEqual(try EarbudRequest.productID.encoded(sequence: 0),
                       [0xAA, 0x07, 0, 0, 0x03, 0x01, 0, 0, 0])
        XCTAssertEqual(try EarbudRequest.readNoise.encoded(sequence: 1),
                       [0xAA, 0x09, 0, 0, 0x0C, 0x01, 1, 2, 0, 1, 1])
        XCTAssertEqual(try EarbudRequest.readEQ.encoded(sequence: 0xFE),
                       [0xAA, 0x07, 0, 0, 0x0F, 0x01, 0xFE, 0, 0])
        XCTAssertThrowsError(try EarbudRequest.capabilities.encoded(sequence: 0xFF))
    }

    func testProductIdentityIsLittleEndianAndNotAssumedForUnknownOrShortValues() {
        XCTAssertEqual(Air5ProProfile.product([0x10, 0xC4, 0x06]), Air5ProProfile.productID)
        XCTAssertNotEqual(Air5ProProfile.product([0x11, 0xC4, 0x06]), Air5ProProfile.productID)
        XCTAssertNotEqual(Air5ProProfile.product([0x06, 0xC4, 0x10]), Air5ProProfile.productID)
        for short: [UInt8] in [[], [0x10], [0x10, 0xC4]] {
            XCTAssertNil(Air5ProProfile.product(short))
        }
    }

    func testCapabilityBitsRespectBoundsAndLittleEndianBitPositions() {
        let bits: [UInt8] = [0x81, 0x02]
        for set in [0, 7, 9] { XCTAssertTrue(Air5ProProfile.hasBit(set, in: bits)) }
        for missing in [-1, 1, 6, 8, 15, 16, Int.max] {
            XCTAssertFalse(Air5ProProfile.hasBit(missing, in: bits))
        }
        XCTAssertFalse(Air5ProProfile.hasBit(0, in: []))
    }

    func testNoiseModeWritesUseOnlyProfileSpecificConfirmedMasks() throws {
        let cases: [(NoiseMode, [UInt8])] = [(.off, [8, 0]), (.cancellation, [0x10, 0]),
                                                (.transparency, [0, 1])]
        for (mode, mask) in cases {
            let expected: [UInt8] = [0xAA, 0x0B, 0, 0, 4, 4, 0x31, 4, 0, 1, 1] + mask
            XCTAssertEqual(try EarbudRequest.air5ProNoise(mode).encoded(sequence: 0x31), expected)
            XCTAssertEqual(Air5ProProfile.noise([1, 1] + mask), mode)
        }
        XCTAssertEqual(Air5ProProfile.noise([1, 1, 2]), .cancellation)
        XCTAssertThrowsError(try EarbudRequest.air5ProNoise(.adaptive).encoded(sequence: 0x31))
    }

    func testNoiseProfileRejectsMalformedReservedAndAmbiguousValues() {
        for invalid: [UInt8] in [[], [1], [1, 1], [2, 1, 8], [1, 0, 8], [1, 1, 0],
                                 [1, 1, 0x18], [1, 1, 0x80, 0], [1, 1, 8, 0, 0, 0, 0]] {
            XCTAssertNil(Air5ProProfile.noise(invalid))
        }
    }

    func testEQPresetWritesAndReadbackUseSameConfirmedVocabulary() throws {
        let presets: [(EQPreset, UInt8)] = [(.balanced, 0), (.bass, 1), (.vocals, 2)]
        for (preset, value) in presets {
            XCTAssertEqual(try EarbudRequest.air5ProEQ(preset).encoded(sequence: 5),
                           [0xAA, 8, 0, 0, 6, 4, 5, 1, 0, value])
            XCTAssertEqual(Air5ProProfile.eq([value]), preset)
        }
        for invalid: [UInt8] in [[], [0, 0], [3], [0xFF]] {
            XCTAssertNil(Air5ProProfile.eq(invalid))
        }
    }

    // Independent hand-written incoming frame, not a round trip through the encoder.
    private let productReply: [UInt8] = [0xAA, 11, 0, 0, 3, 0x81, 0x21, 4, 0, 0, 0x10, 0xC4, 6]
    private let eqReply: [UInt8] = [0xAA, 9, 0, 0, 0x0F, 0x81, 0x22, 2, 0, 0, 1]

    func testStreamAtEverySplitBoundaryPreservesIdentityAndSequence() throws {
        for cut in 1..<productReply.count {
            var decoder = EarbudFrameDecoder()
            XCTAssertEqual(try decoder.append(Data(productReply[..<cut])), [])
            XCTAssertEqual(try decoder.append(Data(productReply[cut...])),
                           [.init(command: 0x8103, sequence: 0x21, payload: [0, 0x10, 0xC4, 6])])
            XCTAssertEqual(try decoder.append(Data()), [])
        }
    }

    func testNoiseBytesMultipleFramesAndSplitTail() throws {
        var decoder = EarbudFrameDecoder()
        let first = [UInt8](arrayLiteral: 0x42, 0x12) + productReply + Array(eqReply.prefix(3))
        XCTAssertEqual(try decoder.append(Data(first)).map(\.command), [0x8103])
        XCTAssertEqual(try decoder.append(Data(eqReply.dropFirst(3))),
                       [.init(command: 0x810F, sequence: 0x22, payload: [0, 1])])
        XCTAssertEqual(try decoder.append(Data(productReply + eqReply)).map(\.sequence), [0x21, 0x22])
    }

    func testUnsolicitedPushRequestsAndFragmentsAreNotAcceptedAsReplies() throws {
        var decoder = EarbudFrameDecoder()
        var push = eqReply; push[6] = 0xFF
        var request = eqReply; request[5] = 0x01
        var fragmented = eqReply; fragmented[2] = 1
        var anotherFragment = productReply; anotherFragment[3] = 1
        let combined = push + request + fragmented + anotherFragment + eqReply
        XCTAssertEqual(try decoder.append(Data(combined)),
                       [.init(command: 0x810F, sequence: 0x22, payload: [0, 1])])
    }

    func testExtendedLengthMaximumWithPartialHeaderAndMediaLikePayload() throws {
        // 2,048 is the largest supported reply body (7 header + 2,041 payload).
        let payload = [UInt8](repeating: 0xAA, count: 2_041)
        let body: [UInt8] = [0, 0, 3, 0x81, 9, 0xF9, 7] + payload
        var decoder = EarbudFrameDecoder()
        XCTAssertEqual(try decoder.append(Data([0xAA, 0x80])), [])
        XCTAssertEqual(try decoder.append(Data([0x10] + body)),
                       [.init(command: 0x8103, sequence: 9, payload: payload)])
    }

    func testInvalidLengthVarintsAndInconsistentPayloadsAreRejected() {
        let cases: [[UInt8]] = [
            [0xAA, 1], [0xAA, 0x80, 0x80], [0xAA, 0x81, 0x10],
            [0xAA, 3, 0, 0, 0], // truncated logical header despite complete body
            [0xAA, 7, 0, 0, 3, 0x81, 9, 1, 0] // payload length says 1, none exists
        ]
        for bytes in cases {
            var decoder = EarbudFrameDecoder()
            XCTAssertThrowsError(try decoder.append(Data(bytes)))
        }
    }

    func testOversizeInputDropsBufferedPartialAndAllowsNextCleanFrame() throws {
        var decoder = EarbudFrameDecoder()
        XCTAssertEqual(try decoder.append(Data(productReply.prefix(4))), [])
        XCTAssertThrowsError(try decoder.append(Data(repeating: 0xAA, count: 4_097)))
        XCTAssertEqual(try decoder.append(Data(eqReply)),
                       [.init(command: 0x810F, sequence: 0x22, payload: [0, 1])])
    }
}
