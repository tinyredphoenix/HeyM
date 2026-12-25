import SwiftUI
import HeyMCore

@main
@MainActor
struct HeyMApp: App {
    // There is a single owner for the transport, its session and all device state.
    @StateObject private var store: EarbudStore

    init() {
        #if os(iOS) && targetEnvironment(simulator)
        if ProcessInfo.processInfo.arguments.contains("--heym-ui-fixture") {
            _store = StateObject(wrappedValue: EarbudStore(transport: SimulatorScreenshotTransport(),
                                                         timeoutNanoseconds: 24_000_000_000))
            return
        }
        #endif
        _store = StateObject(wrappedValue: EarbudStore(transport: PlatformEarbudTransport(),
                                                     timeoutNanoseconds: 24_000_000_000))
    }

    var body: some Scene {
        #if os(macOS)
        // A single pair has one control session; avoid competing windows for it.
        Window("HeyM", id: "earbuds") {
            ContentView(store: store)
                .frame(minWidth: 360, minHeight: 440)
        }
        .defaultSize(width: 480, height: 600)
        .windowResizability(.contentMinSize)
        #else
        WindowGroup { ContentView(store: store) }
        #endif
    }
}

#if os(iOS) && targetEnvironment(simulator)
/// Explicitly selected, read-only screenshot fixture; this implementation and
/// all synthetic values are absent from the physical-device build.
@MainActor
private final class SimulatorScreenshotTransport: EarbudTransport {
    private let snapshot = EarbudSnapshot(
        deviceName: "Simulator preview",
        battery: .init(left: 86, right: 83, chargingCase: 72, leftCharging: false,
                       rightCharging: false, caseCharging: false),
        noiseMode: .cancellation, eqPreset: .balanced,
        capabilities: [.battery, .noiseControl, .equalizer, .gestures,
                       .dualConnection, .gameMode, .spatialAudio, .fitTest, .inEarDetection, .findEarbuds],
        supportedNoiseModes: [.off, .cancellation, .transparency],
        supportedEQPresets: [.balanced, .bass, .vocals],
        noiseStrength: .maximum, supportedNoiseStrengths: [.mild, .moderate, .maximum, .smart],
        gestureAssignments: [
            .init(id: "preview-left-double", side: "Left", gesture: "Double tap",
                  action: "Play / pause", availableActions: ["Play / pause", "Next track", "Voice assistant"]),
            .init(id: "preview-right-hold", side: "Right", gesture: "Touch and hold",
                  action: "Noise control", availableActions: ["Noise control", "Voice assistant"]),
            .init(id: "preview-right-slide", side: "Right", gesture: "Slide",
                  action: "Volume", availableActions: ["Volume", "Switch track"])
        ],
        air5ProToggles: [.aliveAudio: true, .dualConnection: true, .gameModeMaster: false,
                         .gameMode: false, .gamingSpatial: false, .inEarDetection: true,
                         .personalizedNoise: true, .bassEnhancement: false],
        customEqualizers: [
            .init(id: 3, name: "Preview curve", minGain: -6, maxGain: 6, selected: false,
                  bands: [
                    .init(frequency: 60, gain: 2), .init(frequency: 120, gain: 1),
                    .init(frequency: 250, gain: 0), .init(frequency: 500, gain: -1),
                    .init(frequency: 1000, gain: 0), .init(frequency: 2000, gain: 1),
                    .init(frequency: 4000, gain: 2), .init(frequency: 6000, gain: 1),
                    .init(frequency: 10000, gain: 0), .init(frequency: 16000, gain: 0)
                  ])
        ],
        fitTestAvailable: true, fitTestResult: .init(left: .good, right: .fair),
        locatorAvailable: true, locatorReady: true
    )

    func connect() async throws -> EarbudSnapshot { snapshot }
    func refresh() async throws -> EarbudSnapshot { snapshot }
    func setNoiseMode(_ mode: NoiseMode) async throws -> EarbudSnapshot { throw EarbudTransportError.unsupported }
    func setEQPreset(_ preset: EQPreset) async throws -> EarbudSnapshot { throw EarbudTransportError.unsupported }
    func disconnect() {}
}
#endif
