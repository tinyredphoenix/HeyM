import Foundation
import XCTest
@testable import HeyMCore

/// Independent fixtures; none of these are real user packets or recordings.
final class Air5ProFeaturesTests: XCTestCase {
    func testSeparateNamedLEEndpointRanksAboveSystemBatteryEndpoint() {
        typealias Choice = Air5ProDiscoveryChoice<String>
        XCTAssertEqual(Air5ProDiscovery.choose(connectedVendor: [], advertisedVendor: [],
            advertisedModel: ["le"], connectedMetadata: ["audio"]), Choice.selected("le"))
        XCTAssertEqual(Air5ProDiscovery.choose(connectedVendor: [], advertisedVendor: ["ctrl"],
            advertisedModel: ["other", "ctrl"], connectedMetadata: ["audio"]), Choice.selected("ctrl"))
        XCTAssertEqual(Air5ProDiscovery.choose(connectedVendor: [], advertisedVendor: [],
            advertisedModel: ["first", "second"], connectedMetadata: ["audio"]), Choice.ambiguous)
        XCTAssertEqual(Air5ProDiscovery.choose(connectedVendor: ["same","same"], advertisedVendor: [],
            advertisedModel: [], connectedMetadata: []), Choice.selected("same"))
        XCTAssertTrue(Air5ProDiscovery.matches("LE-OPPO Enco Air5 Pro"))
        XCTAssertFalse(Air5ProDiscovery.matches("OPPO Enco Air5"))
        XCTAssertFalse(Air5ProDiscovery.matches("OPPO Enco Air5 Pro Plus"))
    }

    func testFeatureReadsAreCorrelatedToRequestedIDsAndActualIntValues() throws {
        let features: [Air5ProToggle] = [.dualConnection, .gameMode, .smartVolume]
        XCTAssertEqual(Air5ProFeatureWire.switches([2, 17, 1, 6, 0], requested: features),
                       [.dualConnection: true, .gameMode: false])
        XCTAssertNil(Air5ProFeatureWire.switches([2,17,1,17,0], requested: features))
        XCTAssertNil(Air5ProFeatureWire.switches([1,17,2], requested: features))
        XCTAssertNil(Air5ProFeatureWire.switches([1,7,1], requested: features))
        XCTAssertNil(Air5ProFeatureWire.switches([2,17,1], requested: features))
        XCTAssertEqual(try EarbudRequest.readSwitches([.dualConnection]).encoded(sequence: 8),
                       [0xAA, 9, 0, 0, 0x0D, 1, 8, 2, 0, 1, 17])
        XCTAssertEqual(try EarbudRequest.setSwitch(.inEarDetection, true).encoded(sequence: 9),
                       [0xAA, 9, 0, 0, 3, 4, 9, 2, 0, 4, 1])
        XCTAssertEqual(Air5ProFeatureWire.spatial([1]), true)
        XCTAssertNil(Air5ProFeatureWire.spatial([2])) // Air5 Pro has no head tracking.
    }

    func testCustomEQPreservesExactReturnedNameFrequencyAndBounds() throws {
        let raw: [UInt8] = [1, 0, 0xFA, 6, 8, 1, 65, 2, 100, 0, 0xFE, 0xE8, 3, 2]
        let curve = try XCTUnwrap(Air5ProFeatureWire.customEQs(raw)?.first)
        XCTAssertEqual(curve.name, "A")
        XCTAssertEqual(curve.minGain, -6)
        XCTAssertEqual(curve.maxGain, 6)
        XCTAssertEqual(curve.bands.map(\.frequency), [100, 1000])
        XCTAssertEqual(curve.bands.map(\.gain), [-2, 2])
        XCTAssertEqual(Air5ProFeatureWire.customPayload(curve, gains: [-1, 3]),
                       [2, 0xFA, 6, 8, 1, 65, 2, 100, 0, 0xFF, 0xE8, 3, 3])
        XCTAssertNil(Air5ProFeatureWire.customPayload(curve, gains: [-7, 1]))
        XCTAssertNil(Air5ProFeatureWire.customPayload(curve, gains: [1]))
        XCTAssertNil(Air5ProFeatureWire.customEQs(Array(raw.dropLast())))
    }

    func testGestureOnlyAllowsModelCorroboratedContextAndCurrentRestorableAction() throws {
        let rows = try XCTUnwrap(IOSAir5ProGestures.decode([3,1,1,2,6,2,1,5,7,1,1,3,5]))
        let double = try XCTUnwrap(rows.first(where: { $0.id == "1-1-2" }))
        let slide = try XCTUnwrap(rows.first(where: { $0.id == "2-1-5" }))
        let triple = try XCTUnwrap(rows.first(where: { $0.id == "1-1-3" }))
        XCTAssertEqual(Set(double.availableActions), ["Next track","Previous track","Voice assistant"])
        XCTAssertEqual(IOSAir5ProGestures.writePayload(row: double, action: "Previous track"), [1,1,1,2,5])
        XCTAssertNil(IOSAir5ProGestures.writePayload(row: double, action: "Volume up"))
        XCTAssertEqual(Set(slide.availableActions), ["Volume","Switch track"])
        XCTAssertTrue(triple.availableActions.isEmpty)
        XCTAssertNil(IOSAir5ProGestures.writePayload(row: triple, action: "Next track"))
        let fake = EarbudGestureAssignment(id: double.id, side: double.side, gesture: double.gesture,
            action: double.action, availableActions: double.availableActions)
        XCTAssertNil(IOSAir5ProGestures.writePayload(row: fake, action: "Previous track"))
    }

    func testFitEventIsSeparateFromAcknowledgementAndNeedsTwoValidSides() throws {
        XCTAssertEqual(Air5ProFeatureWire.events([2,1,4]), [1,4])
        XCTAssertNil(Air5ProFeatureWire.events([2,4,4]))
        XCTAssertEqual(Air5ProFeatureWire.bothWorn([2,1,3,2,7]), true)
        XCTAssertEqual(Air5ProFeatureWire.bothWorn([2,1,1,2,3]), false)
        XCTAssertNil(Air5ProFeatureWire.bothWorn([1,1,3]))
        XCTAssertEqual(Air5ProFeatureWire.bothOutOfEarsAndCase([2,1,1,2,5]), true)
        XCTAssertEqual(Air5ProFeatureWire.bothOutOfEarsAndCase([2,1,1,2,3]), false)
        XCTAssertNil(Air5ProFeatureWire.bothOutOfEarsAndCase([1,1,1]))
        XCTAssertEqual(Air5ProFeatureWire.fit(0x0204,payload:[4,2,6,1,1]), .init(left:.good,right:.poor))
        XCTAssertEqual(Air5ProFeatureWire.fit(0x8202,payload:[0,4,1,0,2,1]), .init(left:.fair,right:.good))
        XCTAssertNil(Air5ProFeatureWire.fit(0x8405,payload:[0]))
        XCTAssertNil(Air5ProFeatureWire.fit(0x0204,payload:[4,1,1,1,6]))
        XCTAssertNil(Air5ProFeatureWire.fit(0x0204,payload:[4,1,9,2,6]))
        var parser = EarbudFrameDecoder(includeFitEvents:true)
        let fixture = Data([0xAA,12,0,0,4,2,0xFF,5,0,4,2,6,1,1])
        XCTAssertEqual(try parser.append(fixture).first?.command, 0x0204)
        var ordinary = EarbudFrameDecoder()
        XCTAssertTrue(try ordinary.append(fixture).isEmpty)
    }

    func testOrderedProtocolFragmentsReassembleOnlyInExplicitIOSMode() throws {
        // Inner packet 0x8122, seq 7, payload count 4, success and bytes.
        let first = Data([0xAA,7,1,0,0,0x22,0x81,7,4])
        let last = Data([0xAA,8,3,0,1,0,0,1,2,3])
        var parser = EarbudFrameDecoder(includeFitEvents:true, includeFragmentedReplies:true)
        XCTAssertTrue(try parser.append(first).isEmpty)
        XCTAssertEqual(try parser.append(last), [.init(command:0x8122,sequence:7,payload:[0,1,2,3])])
        var invalid = EarbudFrameDecoder(includeFitEvents:true, includeFragmentedReplies:true)
        XCTAssertTrue(try invalid.append(first).isEmpty)
        var stale = [UInt8](last); stale[4] = 2
        XCTAssertThrowsError(try invalid.append(Data(stale)))
        var legacy = EarbudFrameDecoder()
        XCTAssertTrue(try legacy.append(first).isEmpty)
        XCTAssertTrue(try legacy.append(last).isEmpty)
    }

    @MainActor func testAdvancedFeaturesRequireReportedStateAndReadBack() async throws {
        let pipe = ExtendedAir5Fixture()
        let profile = IOSAir5ProControl(transact: pipe.transact, waitForApply: {})
        let initial = try await profile.identify()
        XCTAssertEqual(initial.air5ProToggles, [.aliveAudio: false, .dualConnection: true, .gameMode: false])
        XCTAssertEqual(initial.customEqualizers.count, 1)
        XCTAssertTrue(initial.fitTestAvailable)
        let spatial = try await profile.setToggle(.aliveAudio, enabled: true)
        XCTAssertEqual(spatial.air5ProToggles[.aliveAudio], true)
        XCTAssertTrue(pipe.calls.contains(.setSpatial(true)))
        let dual = try await profile.setToggle(.dualConnection, enabled: false)
        XCTAssertEqual(dual.air5ProToggles[.dualConnection], false)
        do { _ = try await profile.setToggle(.adaptiveVolume, enabled: true); XCTFail("Unreported toggle") } catch {}
        XCTAssertFalse(pipe.calls.contains(.setSwitch(.adaptiveVolume, true)))
        let eq = try await profile.setCustomEQ(8, gains: [-3, 4])
        XCTAssertEqual(eq.customEqualizers.first?.bands.map(\.gain), [-3,4])
        XCTAssertEqual(eq.customEqualizers.first?.selected, true)
        let changed = try await profile.setGesture("1-1-2", action: "Previous track")
        XCTAssertEqual(changed.gestureAssignments.first?.action, "Previous track")
        pipe.ignoreWrites = true
        do { _ = try await profile.setToggle(.gameMode, enabled: true); XCTFail("Optimistic toggle") } catch {}
    }

    @MainActor func testFitRequiresWornAndAlwaysStopsAfterResultOrFailure() async throws {
        let pipe = ExtendedAir5Fixture()
        let profile = IOSAir5ProControl(transact: pipe.transact, waitForApply: {})
        _ = try await profile.identify()
        let skipped = try await profile.runFitTest(shouldCancel: { true }) { .init(left:.good,right:.good) }
        XCTAssertNil(skipped.fitTestResult)
        XCTAssertFalse(pipe.calls.contains(.fitTest(true)))
        pipe.worn = false
        do { _ = try await profile.runFitTest { .init(left:.good,right:.good) }; XCTFail("Unworn start") } catch {}
        XCTAssertFalse(pipe.calls.contains(.fitTest(true)))
        pipe.worn = true
        do { _ = try await profile.runFitTest { throw EarbudTransportError.timeout }; XCTFail("Fake fit success") } catch {}
        XCTAssertTrue(pipe.calls.contains(.fitTest(true)))
        XCTAssertEqual(pipe.calls.last, .fitTest(false))
        let report = try await profile.runFitTest { .init(left:.good,right:.fair) }
        XCTAssertEqual(report.fitTestResult, .init(left:.good,right:.fair))
        let stop = try XCTUnwrap(pipe.calls.lastIndex(of: .fitTest(false)))
        let start = try XCTUnwrap(pipe.calls.lastIndex(of: .fitTest(true)))
        XCTAssertGreaterThan(stop, start)
    }

    @MainActor func testLocatorRequiresExplicitConfirmationAndFreshOutOfEarWearThenStops() async throws {
        let pipe = ExtendedAir5Fixture()
        let profile = IOSAir5ProControl(transact: pipe.transact, waitForApply: {})
        let report = try await profile.identify()
        XCTAssertTrue(report.locatorAvailable)
        XCTAssertFalse(report.locatorReady)
        do { _ = try await profile.runLocator(confirmedOutOfEar: false) {}; XCTFail("Unconfirmed start") } catch {}
        do { _ = try await profile.runLocator(confirmedOutOfEar: true) {}; XCTFail("Worn start") } catch {}
        XCTAssertFalse(pipe.calls.contains(.locator(true)))
        pipe.outside = true
        _ = try await profile.runLocator(confirmedOutOfEar: true) {}
        let start = try XCTUnwrap(pipe.calls.lastIndex(of: .locator(true)))
        XCTAssertEqual(pipe.calls[start-1], .readWear)
        XCTAssertEqual(pipe.calls[start+1], .locator(false))
        do { _ = try await profile.runLocator(confirmedOutOfEar:true) { throw EarbudTransportError.timeout }; XCTFail("Unconfirmed wait") } catch {}
        XCTAssertEqual(pipe.calls.last, .locator(false))
        XCTAssertEqual(try EarbudRequest.locator(false).encoded(sequence: 5), [0xAA,8,0,0,0,4,5,1,0,0])
    }

    @MainActor func testRecoveryIssuesOnlyStopAfterModelAndCapabilityIdentification() async throws {
        let pipe = ExtendedAir5Fixture()
        let profile = IOSAir5ProControl(transact: pipe.transact, waitForApply: {})
        _ = try await profile.identify(recoverLocatorStop: true, blockLocator: true)
        XCTAssertEqual(Array(pipe.calls.prefix(3)), [.capabilities,.productID,.locator(false)])
        XCTAssertFalse(pipe.calls.contains(.locator(true)))
        let blocked = try await profile.identify(blockLocator: true)
        XCTAssertFalse(blocked.locatorAvailable)
    }
}

@MainActor private final class ExtendedAir5Fixture {
    var calls: [EarbudRequest] = []
    var spatial = false
    var switches: [Air5ProToggle:Bool] = [.dualConnection:true,.gameMode:false]
    var eqID: UInt8 = 0
    var gains = [-2,2]
    var gestureAction: UInt8 = 6
    var ignoreWrites = false
    var worn = true
    var outside = false
    let bits: [UInt8] = [0xBA,0x07,0x40,0,4,0x80] // reported capabilities

    func transact(_ command: EarbudRequest) async throws -> [UInt8] {
        calls.append(command)
        switch command {
        case .capabilities: return bits
        case .productID: return [0x10,0xC4,0x06]
        case .battery: return [2,1,50,2,80]
        case .readNoise: return [1,1,0x10]
        case .readEQ: return [eqID]
        case .readGestures: return [1,1,1,2,gestureAction]
        case .readSwitches(let features):
            let reported = features.filter { switches[$0] != nil }
            return [UInt8(reported.count)] + reported.flatMap { [$0.featureID, switches[$0] == true ? UInt8(1): 0] }
        case .setSwitch(let feature,let value):
            if !ignoreWrites { switches[feature] = value }; return []
        case .readSpatial: return [spatial ? 1:0]
        case .setSpatial(let value):
            if !ignoreWrites { spatial = value }; return []
        case .readCustomEQ:
            return [1,eqID == 8 ? 1:0,0xFA,6,8,1,65,2,100,0,UInt8(bitPattern:Int8(gains[0])),
                    0xE8,3,UInt8(bitPattern:Int8(gains[1]))]
        case .setCustomEQ(let curve,let new):
            if !ignoreWrites { eqID = curve.id; gains = new }; return []
        case .setGesture(let row,let action):
            if !ignoreWrites, let payload = IOSAir5ProGestures.writePayload(row: row,action:action) { gestureAction = payload[4] }; return []
        case .offeredEvents: return [1,4]
        case .readWear: return outside ? [2,1,1,2,1] : [2,1,worn ? 3:1,2,3]
        case .subscribeFit, .fitTest, .locator: return []
        default: throw IOSAir5ProIssue.rejected
        }
    }
}
