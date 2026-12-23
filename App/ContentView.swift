import SwiftUI
import HeyMCore

@MainActor
struct ContentView: View {
    @ObservedObject var store: EarbudStore
    @State private var busy = false

    private var state: EarbudState { store.state }
    private var connected: Bool { state.connection == .connected }
    private var availableModes: [NoiseMode] {
        NoiseMode.allCases.filter { state.supportedNoiseModes.contains($0) }
    }
    private var availablePresets: [EQPreset] {
        EQPreset.allCases.filter { state.supportedEQPresets.contains($0) }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        Label(state.deviceName ?? "OPPO Enco Air 5 Pro", systemImage: "earbuds")
                            .font(.title3.weight(.semibold))
                        Text(connectionLabel)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 4)
                    if !connected {
                        Text("Open the charging case and keep the earbuds nearby. If this is your first connection, pair them in Bluetooth settings.")
                            .font(.callout)
                    }
                    if state.connection == .connecting {
                        HStack {
                            ProgressView().controlSize(.small)
                            Text("Looking for your earbuds…")
                        }
                        .accessibilityElement(children: .combine)
                    } else if connected {
                        Button {
                            perform { await store.refresh() }
                        } label: {
                            Label("Refresh readings", systemImage: "arrow.clockwise")
                        }
                        .disabled(busy)
                        Button("Disconnect controls") {
                            perform { await store.disconnect() }
                        }
                        .disabled(busy)
                    } else {
                        Button {
                            perform { await store.connect() }
                        } label: {
                            Label("Find earbuds", systemImage: "magnifyingglass")
                        }
                        .disabled(busy)
                    }
                } header: {
                    Text("Device")
                }

                if let message = state.lastError, !message.isEmpty {
                    Section("Connection details") {
                        Text(message)
                            .font(.callout)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                if connected && state.capabilities.contains(.battery) {
                    Section("Battery") {
                        batteryRow("Left earbud", level: state.battery.left)
                        batteryRow("Right earbud", level: state.battery.right)
                        batteryRow("Charging case", level: state.battery.chargingCase)
                    }
                }

                if connected && state.capabilities.contains(.noiseControl) {
                    Section("Noise control") {
                        settingRow("Current mode", value: state.noiseMode.map(noiseLabel))
                        Menu("Change listening mode") {
                            ForEach(availableModes, id: \.rawValue) { mode in
                                Button(noiseLabel(mode)) {
                                    perform { await store.setNoiseMode(mode) }
                                }
                            }
                        }
                        .disabled(busy || state.noiseMode == nil || availableModes.isEmpty)
                    }
                }

                if connected && state.capabilities.contains(.equalizer) {
                    Section("Sound") {
                        settingRow("Current EQ", value: state.eqPreset.map(eqLabel))
                        Menu("Change preset") {
                            ForEach(availablePresets, id: \.rawValue) { preset in
                                Button(eqLabel(preset)) {
                                    perform { await store.setEQPreset(preset) }
                                }
                            }
                        }
                        .disabled(busy || state.eqPreset == nil || availablePresets.isEmpty)
                    }
                }

                if connected && state.capabilities.isDisjoint(with: [.battery, .noiseControl, .equalizer]) {
                    Section("Controls") {
                        Text("No supported controls have been reported for this connection.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .navigationTitle("HeyM")
        }
    }

    private var connectionLabel: String {
        switch state.connection {
        case .disconnected: return "Controls not connected"
        case .connecting: return "Searching"
        case .connected: return "Controls connected"
        }
    }

    private func batteryRow(_ title: String, level: Int?) -> some View {
        let percent = level.flatMap { (0...100).contains($0) ? "\($0)%" : nil }
        return settingRow(title, value: percent)
    }

    private func settingRow(_ title: String, value: String?) -> some View {
        LabeledContent(title, value: value ?? "Not reported")
            .accessibilityElement(children: .combine)
    }

    private func noiseLabel(_ mode: NoiseMode) -> String {
        switch mode {
        case .off: return "Off"
        case .cancellation: return "Noise cancellation"
        case .transparency: return "Transparency"
        case .adaptive: return "Adaptive"
        }
    }

    private func eqLabel(_ preset: EQPreset) -> String {
        switch preset {
        case .balanced: return "Balanced"
        case .bass: return "Bass"
        case .vocals: return "Vocals"
        }
    }

    // A button requests a change; only the store's subsequent device read can
    // update the displayed selection. No optimistic UI or timer-based polling.
    private func perform(_ action: @escaping @MainActor () async -> Void) {
        guard !busy else { return }
        busy = true
        Task { @MainActor in
            defer { busy = false }
            await action()
        }
    }
}
