import Foundation
import XCTest
@testable import HeyMCore

/// Synthetic, deterministic commands/replies. No real Bluetooth operations.
@MainActor
private final class FixturePipe {
    var calls: [EarbudRequest] = []
    var pid: [UInt8] = [0x10, 0xC4, 0x06]
    var bits: [UInt8] = [0x0A, 0x05] // battery, gestures, ANC, EQ
    var battery: [UInt8] = [3, 1, 80, 2, 75, 3, 60]
    var noise: [UInt8] = [1, 1, 0x10]
    var eq: [UInt8] = [0]
    var gestures: [UInt8] = [2, 1, 1, 2, 6, 2, 1, 4, 8]
    var ignoreWrites = false

    func transact(_ command: EarbudRequest) async throws -> [UInt8] {
        calls.append(command)
        switch command {
        case .capabilities: return bits
        case .productID: return pid
        case .battery: return battery
        case .readNoise: return noise
        case .readEQ: return eq
        case .readGestures: return gestures
        case .iOSNoise(let desired):
            if !ignoreWrites { noise = desired.payload }
            return []
        case .air5ProEQ(let preset):
            if !ignoreWrites { eq = [preset == .balanced ? 0 : preset == .bass ? 1 : 2] }
            return []
        case .air5ProNoise: XCTFail("Never issue the Mac-only noise setter"); return []
        default: throw IOSAir5ProIssue.rejected
        }
    }
}

final class IOSAir5ProControlTests: XCTestCase {
    func testNoiseLevelMappingAndUnknownValues() throws {
        for strength in ANCStrength.allCases {
            let value = IOSAir5ProNoise.cancellation(strength)
            XCTAssertEqual(IOSAir5ProNoise.decode(value.payload), value)
        }
        XCTAssertEqual(try EarbudRequest.iOSNoise(.cancellation(.moderate)).encoded(sequence: 9),
                       [0xAA, 0x0A, 0, 0, 4, 4, 9, 3, 0, 1, 1, 0x20])
        XCTAssertEqual(try EarbudRequest.iOSNoise(.transparency).encoded(sequence: 9),
                       [0xAA, 0x0B, 0, 0, 4, 4, 9, 4, 0, 1, 1, 0, 1])
        XCTAssertEqual(IOSAir5ProNoise.decode([1, 1, 1]), .off)
        XCTAssertEqual(IOSAir5ProNoise.decode([1, 1, 4]), .transparency)
        for invalid: [UInt8] in [[1, 1, 2], [1, 1, 0x30], [1, 1, 0], [0, 1, 8], [1, 1, 8, 0, 0]] {
            XCTAssertNil(IOSAir5ProNoise.decode(invalid))
        }
    }

    func testGestureReadRequiresCompleteUniqueKnownEntries() throws {
        XCTAssertEqual(try EarbudRequest.readGestures.encoded(sequence: 7),
                       [0xAA, 7, 0, 0, 8, 1, 7, 0, 0])
        XCTAssertNil(IOSAir5ProGestures.decode([2, 1, 1, 2, 6]))
        XCTAssertNil(IOSAir5ProGestures.decode([2, 1, 1, 2, 6, 1, 1, 2, 5]))
        let parsed = try XCTUnwrap(IOSAir5ProGestures.decode([3, 1, 1, 2, 6, 2, 1, 4, 8, 2, 6, 2, 0x1D]))
        XCTAssertEqual(parsed.map(\.side), ["Left", "Right", "Right"])
        XCTAssertEqual(parsed.map(\.action), ["Next track", "Noise control", "Answer / end call"])
        XCTAssertEqual(IOSAir5ProGestures.decode([1, 1, 1, 2, 0xFF]), [])
    }

    @MainActor func testWritesRequireExactIdentityAndActualReads() async throws {
        let pipe = FixturePipe()
        let controller = IOSAir5ProControl(transact: pipe.transact, waitForApply: {})
        do { _ = try await controller.setEQ(.bass); XCTFail("Unauthenticated write") } catch {}
        XCTAssertTrue(pipe.calls.isEmpty)
        pipe.pid = [0x11, 0xC4, 0x06]
        do { _ = try await controller.identify(); XCTFail("Wrong product") } catch {}
        XCTAssertEqual(pipe.calls, [.capabilities, .productID])
        do { _ = try await controller.setNoiseMode(.off); XCTFail("Wrong model write") } catch {}
        XCTAssertEqual(pipe.calls, [.capabilities, .productID])
    }

    @MainActor func testOnlyConfirmedCapabilitiesAreUsedAndUnreportedSettingsStayOff() async throws {
        let pipe = FixturePipe()
        pipe.bits = [0x02, 0x04] // only battery and EQ
        pipe.eq = [0x7F] // an unknown or custom preset
        let controller = IOSAir5ProControl(transact: pipe.transact, waitForApply: {})
        let snapshot = try await controller.identify()
        XCTAssertEqual(snapshot.capabilities, [.battery])
        XCTAssertEqual(snapshot.battery.left, 80)
        XCTAssertNil(snapshot.noiseStrength)
        XCTAssertTrue(snapshot.supportedEQPresets.isEmpty)
        XCTAssertTrue(snapshot.gestureAssignments.isEmpty)
        do { _ = try await controller.setEQ(.bass); XCTFail("Overwrote custom EQ") } catch {}
        XCTAssertEqual(pipe.calls, [.capabilities, .productID, .battery, .readEQ])
    }

    @MainActor func testReversibleANCAndEQWriteThenFreshReadback() async throws {
        let pipe = FixturePipe()
        let controller = IOSAir5ProControl(transact: pipe.transact, waitForApply: {})
        let first = try await controller.identify()
        XCTAssertEqual(first.noiseStrength, .maximum)
        XCTAssertEqual(first.gestureAssignments.count, 2)
        let strength = try await controller.setStrength(.moderate)
        XCTAssertEqual(strength.noiseStrength, .moderate)
        XCTAssertTrue(pipe.calls.contains(.iOSNoise(.cancellation(.moderate))))
        let restored = try await controller.setStrength(.maximum)
        XCTAssertEqual(restored.noiseStrength, .maximum)
        let changed = try await controller.setEQ(.bass)
        XCTAssertEqual(changed.eqPreset, .bass)
        let restoredEQ = try await controller.setEQ(.balanced)
        XCTAssertEqual(restoredEQ.eqPreset, .balanced)
        let eqSet = try XCTUnwrap(pipe.calls.lastIndex(of: .air5ProEQ(.balanced)))
        XCTAssertEqual(pipe.calls[eqSet - 1], .readEQ)
        XCTAssertTrue(pipe.calls[(eqSet + 1)...].contains(.readEQ))
    }

    @MainActor func testAnAckDoesNotConfirmWrongStrengthOrEQ() async throws {
        let pipe = FixturePipe()
        let controller = IOSAir5ProControl(transact: pipe.transact, waitForApply: {})
        _ = try await controller.identify()
        pipe.ignoreWrites = true
        do { _ = try await controller.setStrength(.smart); XCTFail("Optimistic strength") } catch {}
        do { _ = try await controller.setEQ(.bass); XCTFail("Optimistic EQ") } catch {}
        XCTAssertEqual(IOSAir5ProNoise.decode(pipe.noise), .cancellation(.maximum))
        XCTAssertEqual(pipe.eq, [0])
    }

    @MainActor func testFreshReadProtectsCustomEQEvenAfterEarlierPresetObservation() async throws {
        let pipe = FixturePipe()
        let controller = IOSAir5ProControl(transact: pipe.transact, waitForApply: {})
        _ = try await controller.identify()
        pipe.eq = [9]
        do { _ = try await controller.setEQ(.bass); XCTFail("Overwrote later custom EQ") } catch {}
        XCTAssertFalse(pipe.calls.contains(.air5ProEQ(.bass)))
    }
}
