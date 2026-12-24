import XCTest
@testable import HeyMCore

/// Synthetic packet fixtures, not recordings or proof that a particular device
/// advertises (or speaks) this battery format. The status byte is stripped by
/// the transport before this decoder is invoked.
final class EarbudBatteryReportTests: XCTestCase {
    func testPartCodesAreNotPositionalAndChargingBitIsNotPercentage() throws {
        let result = try XCTUnwrap(EarbudBatteryReport.decode([3, 3, 0xE4, 1, 0x81, 2, 63]))
        XCTAssertEqual(result, BatteryState(left: 1, right: 63, chargingCase: 100,
                                            leftCharging: true, rightCharging: false, caseCharging: true))
        XCTAssertEqual(EarbudBatteryReport.decode([1, 2, 100]), BatteryState(right: 100, rightCharging: false))
        XCTAssertEqual(EarbudBatteryReport.decode([1, 3, 1]), BatteryState(chargingCase: 1, caseCharging: false))
    }

    func testUnavailableCaseIsUnknownWithoutDiscardingKnownBuds() throws {
        for zero: UInt8 in [0x00, 0x80] {
            let result = try XCTUnwrap(EarbudBatteryReport.decode([3, 1, 99, 2, 1, 3, zero]))
            XCTAssertEqual(result, .init(left: 99, right: 1, leftCharging: false, rightCharging: false))
        }
    }

    func testEmptyReportAndAllUnknownReadingsAreNotTelemetry() {
        for packet: [UInt8] in [[0], [1, 1, 0], [1, 2, 0x80], [1, 3, 0],
                                [3, 1, 0x80, 2, 0, 3, 0x80]] {
            XCTAssertNil(EarbudBatteryReport.decode(packet))
        }
    }

    func testIncompleteAndExtraneousDataNeverLooksValid() {
        let full: [UInt8] = [3, 1, 75, 2, 50, 3, 25]
        for cut in 0..<full.count {
            XCTAssertNil(EarbudBatteryReport.decode(Array(full.prefix(cut))))
        }
        XCTAssertNil(EarbudBatteryReport.decode(full + [7]))
        XCTAssertNil(EarbudBatteryReport.decode([1, 1, 25, 2, 25]))
        XCTAssertNil(EarbudBatteryReport.decode([4, 1, 75, 2, 50, 3, 25, 4, 10]))
        XCTAssertNil(EarbudBatteryReport.decode([255]))
    }

    func testInvalidPartsDuplicatePartsAndOutOfRangeValuesRejectWholeReport() {
        let invalid: [[UInt8]] = [
            [2, 1, 20, 1, 50], [2, 3, 0, 3, 20], [1, 0, 50], [1, 4, 50],
            [1, 1, 101], [1, 2, 127], [1, 3, 0xE5], [1, 2, 0xFF],
            [2, 1, 40, 2, 0xE5],
        ]
        for packet in invalid {
            XCTAssertNil(EarbudBatteryReport.decode(packet), "Unexpectedly accepted: \(packet)")
        }
    }

    @MainActor func testPartialRefreshReplacesPreviousBatteryAndEnablesNoWrites() async throws {
        let t = BatteryFixtureTransport()
        t.next = try XCTUnwrap(EarbudBatteryReport.decode([3, 1, 67, 2, 54, 3, 42]))
        let store = EarbudStore(transport: t)
        await store.connect()
        XCTAssertEqual(store.state.battery, .init(left: 67, right: 54, chargingCase: 42,
                                                  leftCharging: false, rightCharging: false, caseCharging: false))
        t.next = try XCTUnwrap(EarbudBatteryReport.decode([1, 2, 53]))
        await store.refresh()
        XCTAssertEqual(store.state.battery, .init(right: 53, rightCharging: false))
        XCTAssertEqual(store.state.capabilities, [.battery])
        XCTAssertTrue(store.state.supportedNoiseModes.isEmpty)
        XCTAssertTrue(store.state.supportedEQPresets.isEmpty)
        await store.setNoiseMode(.off)
        await store.setEQPreset(.bass)
        XCTAssertEqual(t.writeCount, 0)
        await store.disconnect()
        XCTAssertEqual(store.state.battery, .init())
        XCTAssertTrue(store.state.capabilities.isEmpty)
    }
}

@MainActor
private final class BatteryFixtureTransport: EarbudTransport {
    var next = BatteryState()
    var writeCount = 0
    func connect() async throws -> EarbudSnapshot { .init(battery: next, capabilities: [.battery]) }
    func refresh() async throws -> EarbudSnapshot { .init(battery: next, capabilities: [.battery]) }
    func setNoiseMode(_ mode: NoiseMode) async throws -> EarbudSnapshot {
        writeCount += 1
        throw EarbudTransportError.unsupported
    }
    func setEQPreset(_ preset: EQPreset) async throws -> EarbudSnapshot {
        writeCount += 1
        throw EarbudTransportError.unsupported
    }
    func disconnect() {}
}
