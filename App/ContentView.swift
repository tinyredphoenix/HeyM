import SwiftUI
import HeyMCore

@MainActor
struct ContentView: View {
    @ObservedObject var store: EarbudStore
    @State private var busy = false

    private var state: EarbudState { store.state }
    private var connected: Bool { state.connection == .connected }
    private var settings: [EarbudSetting] {
        guard connected else { return [] }
        return EarbudSetting.allCases.filter { state.capabilities.contains($0.capability) }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    deviceHeader
                    if let message = state.lastError, !message.isEmpty {
                        Label {
                            Text(message).font(.callout).fixedSize(horizontal: false, vertical: true)
                        } icon: {
                            Image(systemName: "info.circle").accessibilityHidden(true)
                        }
                    }
                    deviceActions
                } header: {
                    Text("Device")
                }
                if connected && state.capabilities.contains(.battery) {
                    Section("Battery") { BatteryOverview(battery: state.battery) }
                }
                ForEach(SettingsGroup.allCases) { group in
                    let rows = settings.filter { $0.group == group }
                    if !rows.isEmpty {
                        Section {
                            ForEach(rows) { row in control(for: row) }
                        } header: {
                            Text(group.title)
                        }
                    }
                }
            }
            #if os(iOS)
            .listStyle(.insetGrouped)
            #elseif os(macOS)
            .listStyle(.inset)
            #endif
            .navigationTitle("HeyM")
        }
    }

    private var deviceHeader: some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: "earbuds")
                .font(.title2)
                .foregroundStyle(Color.accentColor)
                .padding(10)
                .background(Color.accentColor.opacity(0.1), in: RoundedRectangle(cornerRadius: 10))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 5) {
                Text(state.deviceName ?? "Your earbuds")
                    .font(.title3.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                Text(connectionLabel).font(.subheadline).foregroundStyle(.secondary)
                if state.connection == .disconnected && state.lastError == nil {
                    Text("Open the charging case and keep your earbuds nearby. Pair them in Bluetooth settings if this is your first connection.")
                        .font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 2)
                }
                if connected && settings.isEmpty && !state.capabilities.contains(.battery) {
                    Text("No controls have been reported for this connection.")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
        }
        .padding(.vertical, 5)
    }

    @ViewBuilder private var deviceActions: some View {
        if state.connection == .connecting {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small).accessibilityHidden(true)
                Text("Checking nearby earbuds…")
            }
        } else if connected {
            Button {
                perform { await store.refresh() }
            } label: {
                Label("Refresh readings", systemImage: "arrow.clockwise")
            }
            .disabled(busy)
            Button("Disconnect controls") { perform { await store.disconnect() } }
                .disabled(busy)
        } else {
            Button {
                perform { await store.connect() }
            } label: {
                Label("Find earbuds", systemImage: "magnifyingglass")
            }
            .disabled(busy)
            .accessibilityHint("Looks for compatible earbuds nearby.")
        }
    }

    @ViewBuilder private func control(for row: EarbudSetting) -> some View {
        switch row {
        case .noise:
            ChoiceRow(title: "Listening mode", current: state.noiseMode,
                      choices: NoiseMode.allCases.filter(state.supportedNoiseModes.contains),
                      label: noiseLabel, busy: busy) { mode in
                perform { await store.setNoiseMode(mode) }
            }
        case .equalizer:
            ChoiceRow(title: "Equalizer", current: state.eqPreset,
                      choices: EQPreset.allCases.filter(state.supportedEQPresets.contains),
                      label: eqLabel, busy: busy) { preset in
                perform { await store.setEQPreset(preset) }
            }
        }
    }

    private var connectionLabel: String {
        switch state.connection {
        case .disconnected: return "Controls not connected"
        case .connecting: return "Searching for a control connection"
        case .connected: return "Controls connected"
        }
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
        case .balanced: return "Default"
        case .bass: return "Bass"
        case .vocals: return "Vocals"
        }
    }

    private func perform(_ action: @escaping @MainActor () async -> Void) {
        guard !busy else { return }
        busy = true
        Task { @MainActor in
            defer { busy = false }
            await action()
        }
    }
}

// A section appears only when a concrete row has both an implemented action and
// a device-reported capability. Unimplemented features never render empty sections.
private enum SettingsGroup: String, Identifiable, CaseIterable {
    case noiseControl = "Noise Control"
    case sound = "Sound"
    case earbudControls = "Earbud Controls"
    case connections = "Connections"
    case deviceCare = "Device Care"
    var id: Self { self }
    var title: String { rawValue }
}

private enum EarbudSetting: CaseIterable, Identifiable {
    case noise, equalizer
    var id: Self { self }
    var group: SettingsGroup {
        switch self {
        case .noise: return .noiseControl
        case .equalizer: return .sound
        }
    }
    var capability: Capability {
        switch self {
        case .noise: return .noiseControl
        case .equalizer: return .equalizer
        }
    }
}

// One compact row shows confirmed state as well as the action. Never display
// the selection optimistically; confirmation comes back through EarbudStore.
private struct ChoiceRow<Value: Hashable>: View {
    let title: String
    let current: Value?
    let choices: [Value]
    let label: (Value) -> String
    let busy: Bool
    let choose: (Value) -> Void

    var body: some View {
        if let current, !choices.isEmpty {
            Menu {
                ForEach(choices, id: \.self) { choice in
                    Button {
                        choose(choice)
                    } label: {
                        if choice == current {
                            Label(label(choice), systemImage: "checkmark")
                        } else {
                            Text(label(choice))
                        }
                    }
                    .disabled(choice == current)
                }
            } label: {
                HStack {
                    Text(title)
                    Spacer(minLength: 8)
                    Text(label(current)).foregroundStyle(.secondary)
                }
                .contentShape(Rectangle())
            }
            .disabled(busy)
            .accessibilityLabel(title)
            .accessibilityValue(label(current))
            .accessibilityHint("Choose a setting supported by these earbuds.")
        } else {
            LabeledContent(title, value: current.map(label) ?? "Not reported")
                .accessibilityElement(children: .combine)
        }
    }
}

private struct BatteryOverview: View {
    let battery: BatteryState

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: 24) {
                column("Left earbud", level: battery.left)
                column("Right earbud", level: battery.right)
                column("Charging case", level: battery.chargingCase)
            }
            .fixedSize(horizontal: true, vertical: false)
            VStack(alignment: .leading, spacing: 8) {
                line("Left earbud", level: battery.left)
                line("Right earbud", level: battery.right)
                line("Charging case", level: battery.chargingCase)
            }
        }
        .padding(.vertical, 3)
    }

    private func percent(_ level: Int?) -> String {
        guard let level, (0...100).contains(level) else { return "Not reported" }
        return (Double(level) / 100).formatted(.percent.precision(.fractionLength(0)))
    }

    private func column(_ title: String, level: Int?) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(percent(level)).font(.body.weight(.medium)).monospacedDigit()
        }
        .accessibilityElement(children: .combine)
    }

    private func line(_ title: String, level: Int?) -> some View {
        LabeledContent(title, value: percent(level)).monospacedDigit()
            .accessibilityElement(children: .combine)
    }
}
