import Foundation
import XCTest
@testable import HeyMCore

final class EarbudInspectionTests: XCTestCase {
    func testStandardReadingsRejectMalformedInputsAndPreserveRealZero() {
        XCTAssertEqual(InspectionReading.battery(Data([0])), 0)
        XCTAssertEqual(InspectionReading.battery(Data([100])), 100)
        for reading: Data? in [nil, Data(), Data([101]), Data([0, 50])] {
            XCTAssertNil(InspectionReading.battery(reading))
        }
        XCTAssertEqual(InspectionReading.firmware(Data(" 1.3.2 ".utf8)), "1.3.2")
        for reading: Data? in [nil, Data(), Data([0xFF]), Data([0]), Data(" ".utf8),
                               Data([118, 10, 49]), Data(repeating: 65, count: 65)] {
            XCTAssertNil(InspectionReading.firmware(reading))
        }
    }

    @MainActor func testInspectionIsNotAnErrorOrPermissionToWrite() async {
        let transport = InspectOnly()
        let store = EarbudStore(transport: transport)
        await store.connect()
        XCTAssertEqual(store.state.connection, .disconnected)
        XCTAssertEqual(store.state.inspection, transport.report)
        XCTAssertTrue(store.state.capabilities.isEmpty)
        XCTAssertNil(store.state.lastError)
        XCTAssertEqual(store.state.battery, .init()) // aggregate is not a per-part reading
        await store.setNoiseMode(.cancellation)
        XCTAssertEqual(transport.otherOperations, 0)
        transport.fail = true
        await store.connect()
        XCTAssertNotNil(store.state.lastError)
        XCTAssertNil(store.state.inspection)
    }

    @MainActor func testUnexpectedDisconnectImmediatelyClearsSettingsAndLevels() async {
        let transport = MonitoredTransport()
        let store = EarbudStore(transport: transport)
        await store.connect()
        XCTAssertEqual(store.state.connection, .connected)
        transport.onInvalidation?(EarbudTransportError.notConnected)
        XCTAssertEqual(store.state.connection, .disconnected)
        XCTAssertNil(store.state.battery.left)
        XCTAssertTrue(store.state.capabilities.isEmpty)
        XCTAssertNotNil(store.state.lastError)
    }
}

@MainActor private final class InspectOnly: EarbudInspectionTransport {
    var otherOperations = 0
    var fail = false
    let report = EarbudInspection(deviceName: "Example", controlService: .channelsPresent,
                                  batteryPercent: 64, firmwareRevision: "1.0", checkedAt: .distantPast)
    func inspect() async throws -> EarbudInspection {
        guard !fail else { throw EarbudTransportError.unavailable }
        return report
    }
    func connect() async throws -> EarbudSnapshot { otherOperations += 1; throw EarbudTransportError.unsupported }
    func refresh() async throws -> EarbudSnapshot { otherOperations += 1; throw EarbudTransportError.unsupported }
    func setEQPreset(_ preset: EQPreset) async throws -> EarbudSnapshot { otherOperations += 1; throw EarbudTransportError.unsupported }
    func setNoiseMode(_ mode: NoiseMode) async throws -> EarbudSnapshot { otherOperations += 1; throw EarbudTransportError.unsupported }
    func disconnect() {}
}

@MainActor private final class MonitoredTransport: EarbudTransport, EarbudSessionMonitoring {
    var onInvalidation: (@MainActor (Error) -> Void)?
    func connect() async throws -> EarbudSnapshot { .init(battery: .init(left: 90), capabilities: [.battery]) }
    func refresh() async throws -> EarbudSnapshot { throw EarbudTransportError.unavailable }
    func setEQPreset(_ preset: EQPreset) async throws -> EarbudSnapshot { throw EarbudTransportError.unsupported }
    func setNoiseMode(_ mode: NoiseMode) async throws -> EarbudSnapshot { throw EarbudTransportError.unsupported }
    func disconnect() {}
}
