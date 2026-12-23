import XCTest
@testable import HeyMCore

/// Test-only adapter; production code never fabricates device values.
@MainActor
private final class TestTransport: EarbudTransport {
    var snapshot: EarbudSnapshot
    var refreshError: Error?
    var delayConnect = false
    var ignoreWrites = false
    var eqWrites = 0
    var noiseWrites = 0
    var disconnects = 0
    var onConnectStarted: (() -> Void)?
    var onRefreshStarted: (() -> Void)?
    var delayedRefresh: CheckedContinuation<EarbudSnapshot, Never>?

    init(snapshot: EarbudSnapshot = .init()) { self.snapshot = snapshot }
    func connect() async throws -> EarbudSnapshot {
        onConnectStarted?()
        if delayConnect { try await Task.sleep(nanoseconds: 30_000_000_000) }
        return snapshot
    }
    func refresh() async throws -> EarbudSnapshot {
        if let refreshError { throw refreshError }
        if onRefreshStarted != nil {
            return await withCheckedContinuation { reply in
                delayedRefresh = reply
                onRefreshStarted?()
            }
        }
        return snapshot
    }
    func setNoiseMode(_ mode: NoiseMode) async throws -> EarbudSnapshot {
        noiseWrites += 1
        if !ignoreWrites {
            snapshot = .init(noiseMode: mode, capabilities: [.noiseControl],
                             supportedNoiseModes: snapshot.supportedNoiseModes)
        }
        return snapshot
    }
    func setEQPreset(_ preset: EQPreset) async throws -> EarbudSnapshot {
        eqWrites += 1
        if !ignoreWrites {
            snapshot = .init(eqPreset: preset, capabilities: [.equalizer],
                             supportedEQPresets: snapshot.supportedEQPresets)
        }
        return snapshot
    }
    func disconnect() { disconnects += 1 }
}

final class EarbudStoreTests: XCTestCase {
    @MainActor func testDefaultNeverPretendsToConnect() async {
        let store = EarbudStore()
        await store.connect()
        XCTAssertEqual(store.state.connection, .disconnected)
        XCTAssertTrue(store.state.capabilities.isEmpty)
        XCTAssertNotNil(store.state.lastError)
        XCTAssertNil(store.state.deviceName)
    }

    func testUnknownBatteryIsNotConvertedToZero() {
        let value = BatteryState(left: 0, right: 101, chargingCase: -1)
        XCTAssertEqual(value.left, 0)
        XCTAssertNil(value.right)
        XCTAssertNil(value.chargingCase)
    }

    func testCapabilityOmissionsRemoveControlsAndTelemetry() {
        let s = EarbudSnapshot(battery: .init(left: 50), noiseMode: .adaptive, eqPreset: .bass,
                               supportedNoiseModes: [.adaptive], supportedEQPresets: [.bass])
        XCTAssertNil(s.battery.left)
        XCTAssertNil(s.noiseMode)
        XCTAssertNil(s.eqPreset)
        XCTAssertTrue(s.supportedNoiseModes.isEmpty)
        XCTAssertTrue(s.supportedEQPresets.isEmpty)
    }

    @MainActor func testWritesRequireBothCapabilityAndSupportedChoice() async {
        let t = TestTransport(snapshot: .init(capabilities: [.noiseControl], supportedNoiseModes: [.off]))
        let store = EarbudStore(transport: t)
        await store.connect()
        await store.setEQPreset(.bass)
        await store.setNoiseMode(.adaptive)
        XCTAssertEqual(t.eqWrites, 0)
        XCTAssertEqual(t.noiseWrites, 0)
        XCTAssertNotNil(store.state.lastError)
        await store.setNoiseMode(.off)
        XCTAssertEqual(t.noiseWrites, 1)
        XCTAssertEqual(store.state.noiseMode, .off)
        XCTAssertNil(store.state.lastError)
    }

    @MainActor func testReadBackWinsOverRequestedSetting() async {
        let t = TestTransport(snapshot: .init(eqPreset: .balanced, capabilities: [.equalizer],
                                               supportedEQPresets: [.balanced, .bass]))
        t.ignoreWrites = true
        let store = EarbudStore(transport: t)
        await store.connect()
        await store.setEQPreset(.bass)
        XCTAssertEqual(t.eqWrites, 1)
        XCTAssertEqual(store.state.eqPreset, .balanced)
        XCTAssertNotNil(store.state.lastError)
    }

    @MainActor func testRefreshFailureClearsPriorTelemetry() async {
        let t = TestTransport(snapshot: .init(deviceName: "Fixture", battery: .init(left: 25),
                                               capabilities: [.battery]))
        let store = EarbudStore(transport: t)
        await store.connect()
        XCTAssertEqual(store.state.battery.left, 25)
        t.refreshError = EarbudTransportError.unavailable
        await store.refresh()
        XCTAssertEqual(store.state.connection, .disconnected)
        XCTAssertNil(store.state.deviceName)
        XCTAssertNil(store.state.battery.left)
        XCTAssertEqual(t.disconnects, 1)
    }

    @MainActor func testTimeoutEndsPendingOperation() async {
        let t = TestTransport()
        t.delayConnect = true
        let store = EarbudStore(transport: t, timeoutNanoseconds: 5_000_000)
        await store.connect()
        XCTAssertEqual(store.state.connection, .disconnected)
        XCTAssertEqual(store.state.lastError, EarbudTransportError.timeout.localizedDescription)
        XCTAssertEqual(t.disconnects, 1)
    }

    @MainActor func testCallerCancellationEndsConnectWithoutWaitingForTimeout() async {
        let t = TestTransport()
        t.delayConnect = true
        let store = EarbudStore(transport: t)
        let started = expectation(description: "connect started")
        t.onConnectStarted = { started.fulfill() }
        let job = Task { await store.connect() }
        await fulfillment(of: [started], timeout: 2)
        job.cancel()
        await job.value
        XCTAssertEqual(store.state.connection, .disconnected)
        XCTAssertNil(store.state.lastError)
        XCTAssertEqual(t.disconnects, 1)
    }

    @MainActor func testLateReplyCannotResurrectDisconnectedSession() async {
        let t = TestTransport()
        let store = EarbudStore(transport: t)
        await store.connect()
        let started = expectation(description: "refresh started")
        t.onRefreshStarted = { started.fulfill() }
        let job = Task { await store.refresh() }
        await fulfillment(of: [started], timeout: 2)
        await store.disconnect()
        await job.value
        // Simulate a tardy platform callback for a no-longer-current request.
        t.delayedRefresh?.resume(returning: .init(deviceName: "Stale"))
        t.delayedRefresh = nil
        await Task.yield()
        XCTAssertEqual(store.state.connection, .disconnected)
        XCTAssertNil(store.state.deviceName)
    }
}
