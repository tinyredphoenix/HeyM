import SwiftUI
import HeyMCore

@MainActor
struct ContentView: View {
    @ObservedObject var store: EarbudStore
    @State private var operation: String?

    private var state: EarbudState { store.state }
    private var connected: Bool { state.connection == .connected }
    private var busy: Bool { operation != nil || state.connection == .connecting }
    private var name: String { state.deviceName ?? state.inspection?.deviceName ?? "Your earbuds" }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack(alignment: .top, spacing: 14) {
                        Image(systemName: "headphones")
                            .font(.title2.weight(.medium))
                            .foregroundStyle(Color.accentColor)
                            .padding(10)
                            .background(Color.accentColor.opacity(0.11), in: RoundedRectangle(cornerRadius: 12))
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(name).font(.title2.weight(.semibold))
                                .fixedSize(horizontal: false, vertical: true)
                                .accessibilityAddTraits(.isHeader)
                            Text(statusText).font(.subheadline).foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 6)
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("device.summary")

                    if state.connection == .connecting {
                        HStack {
                            ProgressView().controlSize(.small).accessibilityHidden(true)
                            Text("Checking Bluetooth…")
                            Spacer()
                            Button("Cancel") { Task { await store.disconnect() } }
                                .accessibilityHint("Stops this Bluetooth check.")
                                .accessibilityIdentifier("device.cancel")
                        }
                    } else if !connected {
                        if state.inspection == nil {
                            Text(setupHint).font(.callout)
                                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                        Button {
                            run("Checking Bluetooth…") { await store.connect() }
                        } label: {
                            Label(connectTitle, systemImage: "antenna.radiowaves.left.and.right")
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(busy)
                        .padding(.vertical, 3)
                        .accessibilityIdentifier("device.check")
                    } else if let operation {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small).accessibilityHidden(true)
                            Text(operation).font(.callout)
                        }
                    }
                    if let error = state.lastError, !error.isEmpty {
                        Label {
                            Text(error).font(.callout).fixedSize(horizontal: false, vertical: true)
                        } icon: {
                            Image(systemName: "info.circle").accessibilityHidden(true)
                        }
                        .accessibilityIdentifier("device.notice")
                    }
                }

                if connected, state.capabilities.contains(.battery) {
                    Section {
                        BatteryOverview(battery: state.battery)
                    } header: {
                        Text("Battery")
                    } footer: {
                        if state.battery.left == nil || state.battery.right == nil || state.battery.chargingCase == nil {
                            Text("A dash means the earbuds didn’t report a level.")
                        }
                    }
                }

                if connected && (state.capabilities.contains(.noiseControl) || state.capabilities.contains(.equalizer)) {
                    Section("Listening") {
                        if state.capabilities.contains(.noiseControl) {
                            ChoiceRow(title: "Listening mode", symbol: "waveform", current: state.noiseMode,
                                      choices: NoiseMode.allCases.filter(state.supportedNoiseModes.contains),
                                      label: noiseLabel, busy: busy) { mode in
                                run("Checking listening mode…") { await store.setNoiseMode(mode) }
                            }
                            .accessibilityIdentifier("listening.mode")
                        }
                        if state.capabilities.contains(.equalizer) {
                            ChoiceRow(title: "Equalizer", symbol: "slider.horizontal.3", current: state.eqPreset,
                                      choices: EQPreset.allCases.filter(state.supportedEQPresets.contains),
                                      label: eqLabel, busy: busy) { preset in
                                run("Checking equalizer…") { await store.setEQPreset(preset) }
                            }
                            .accessibilityIdentifier("listening.equalizer")
                        }
                    }
                }

                if connected && state.capabilities.isDisjoint(with: [.noiseControl, .equalizer, .battery]) {
                    Section {
                        Text("These earbuds haven’t reported a battery reading or a supported listening control.")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                }
                if let check = state.inspection {
                    Section {
                        if let level = check.batteryPercent {
                            LabeledContent("Device battery", value: formatPercent(level))
                                .monospacedDigit()
                                .accessibilityElement(children: .combine)
                        }
                        Text(checkSummary(check)).font(.callout)
                            .fixedSize(horizontal: false, vertical: true)
                        Text(check.checkedAt, format: .dateTime.month(.abbreviated).day().hour().minute())
                            .font(.footnote).foregroundStyle(.secondary)
                            .accessibilityLabel("Checked at \(check.checkedAt.formatted())")
                    } header: {
                        Text("Last Bluetooth check")
                    } footer: {
                        Text("A read-only snapshot, not a live connection. A single battery reading is not a left, right or case level.")
                    }
                }

                Section {
                    NavigationLink {
                        connectionDetails
                    } label: {
                        Label("Connection & support", systemImage: "gearshape")
                    }
                    .accessibilityIdentifier("device.details")
                }
            }
            .platformList()
            .navigationTitle("HeyM")
            .toolbar {
                if connected {
                    ToolbarItem(placement: .primaryAction) {
                        Button {
                            run("Refreshing readings…") { await store.refresh() }
                        } label: {
                            Label("Refresh readings", systemImage: "arrow.clockwise")
                        }
                        .help("Refresh readings")
                        .disabled(busy)
                        .accessibilityIdentifier("device.refresh")
                    }
                }
            }
        }
    }

    private var connectionDetails: some View {
        List {
            Section("Connection") {
                LabeledContent("Status", value: statusText)
                if connected {
                    LabeledContent("Device", value: name)
                    Button("Disconnect controls") {
                        run("Disconnecting…") { await store.disconnect() }
                    }
                    .disabled(busy)
                    .accessibilityHint("Disconnects HeyM, not Bluetooth audio.")
                }
                if let firmware = state.inspection?.firmwareRevision {
                    LabeledContent("Reported firmware", value: firmware)
                        .textSelection(.enabled)
                }
            }
            Section("About this connection") {
                #if os(iOS)
                Text("HeyM checks the Bluetooth services your earbuds make available to this device. It can read a reported battery level or firmware revision when available. It doesn’t change earbud settings on iOS.")
                #else
                Text("On the OPPO Enco Air5 Pro, HeyM checks the model and the settings it reports before offering a control. A selection appears only after the earbuds confirm it.")
                #endif
                Text("HeyM doesn’t provide gesture remapping or firmware updates. Use the manufacturer’s app for those features if your model supports them.")
            }
            Section("Troubleshooting") {
                Text("Connect the earbuds in system Bluetooth settings and keep them nearby. Make sure Bluetooth is on and HeyM is allowed Bluetooth access.")
                Text("If more than one matching pair is connected, disconnect the other pair and try again. You don’t need to forget or reset your earbuds.")
            }
        }
        .platformList()
        .navigationTitle("Connection & support")
    }

    private var connectTitle: String {
        #if os(iOS)
        return state.inspection == nil && state.lastError == nil ? "Check my earbuds" : "Check again"
        #else
        return state.lastError == nil ? "Connect controls" : "Try again"
        #endif
    }

    private var setupHint: String {
        #if os(iOS)
        return "Connect your earbuds in Bluetooth settings, then check what they report. This check won’t change your settings."
        #else
        return "Connect your OPPO Enco Air5 Pro in Bluetooth settings, then connect its controls here."
        #endif
    }

    private var statusText: String {
        switch state.connection {
        case .connecting: return "Checking connection"
        case .connected: return "Controls connected"
        case .disconnected:
            #if os(iOS)
            return "Read-only Bluetooth check"
            #else
            return "Controls disconnected"
            #endif
        }
    }

    private func checkSummary(_ check: EarbudInspection) -> String {
        switch check.controlService {
        case .notVisible: return "The earbud settings service wasn’t visible."
        case .ambiguous: return "Several settings services were found. None was selected."
        case .incomplete: return "The settings service was found, but its channels couldn’t be confirmed."
        case .channelsPresent: return "The expected settings channels are visible. This doesn’t confirm settings control."
        case .notChecked: return "The settings service could not be checked."
        @unknown default: return "Settings control has not been confirmed."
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

    private func run(_ description: String, _ action: @escaping @MainActor () async -> Void) {
        guard !busy else { return }
        operation = description
        Task { @MainActor in
            defer { operation = nil }
            await action()
        }
    }
}

private extension View {
    @ViewBuilder func platformList() -> some View {
        #if os(iOS)
        listStyle(.insetGrouped)
        #else
        listStyle(.inset)
        #endif
    }
}

private func formatPercent(_ level: Int) -> String {
    (Double(level) / 100).formatted(.percent.precision(.fractionLength(0)))
}

// Values are confirmed by the device. A pending write never becomes a selection.
private struct ChoiceRow<Value: Hashable>: View {
    let title: String
    let symbol: String
    let current: Value?
    let choices: [Value]
    let label: (Value) -> String
    let busy: Bool
    let choose: (Value) -> Void

    private var value: String { current.map(label) ?? "Not reported" }

    var body: some View {
        if current != nil && !choices.isEmpty {
            Menu {
                ForEach(choices, id: \.self) { choice in
                    Button {
                        choose(choice)
                    } label: {
                        if choice == current { Label(label(choice), systemImage: "checkmark") }
                        else { Text(label(choice)) }
                    }
                    .disabled(choice == current)
                }
            } label: {
                ViewThatFits(in: .horizontal) {
                    HStack {
                        Label(title, systemImage: symbol)
                        Spacer(minLength: 12)
                        selection
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        Label(title, systemImage: symbol)
                        selection
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .disabled(busy)
            .accessibilityLabel(title)
            .accessibilityValue(value)
            .accessibilityHint("Choose a setting supported by these earbuds.")
        } else {
            LabeledContent(title, value: value)
                .accessibilityElement(children: .combine)
        }
    }

    private var selection: some View {
        HStack(spacing: 5) {
            Text(value).foregroundStyle(.secondary)
            #if os(iOS)
            Image(systemName: "chevron.up.chevron.down")
                .imageScale(.small).foregroundStyle(.tertiary).accessibilityHidden(true)
            #endif
        }
    }
}

private struct BatteryOverview: View {
    let battery: BatteryState

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: 22) {
                cell("Left", level: battery.left, charging: battery.leftCharging)
                Divider().accessibilityHidden(true)
                cell("Right", level: battery.right, charging: battery.rightCharging)
                Divider().accessibilityHidden(true)
                cell("Case", level: battery.chargingCase, charging: battery.caseCharging)
            }
            .fixedSize(horizontal: true, vertical: false)
            VStack(alignment: .leading, spacing: 12) {
                line("Left", level: battery.left, charging: battery.leftCharging)
                line("Right", level: battery.right, charging: battery.rightCharging)
                line("Case", level: battery.chargingCase, charging: battery.caseCharging)
            }
        }
        .padding(.vertical, 4)
        .accessibilityIdentifier("battery.overview")
    }

    private func levelLabel(_ level: Int?, _ charging: Bool?) -> String {
        guard let level else { return "Not reported" }
        return charging == true ? "\(formatPercent(level)), charging" : formatPercent(level)
    }

    private func cell(_ title: String, level: Int?, charging: Bool?) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            HStack(spacing: 3) {
                Text(level.map(formatPercent) ?? "—").font(.title3.weight(.medium)).monospacedDigit()
                if charging == true { Image(systemName: "bolt.fill").imageScale(.small) }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(levelLabel(level, charging))
    }

    private func line(_ title: String, level: Int?, charging: Bool?) -> some View {
        LabeledContent(title, value: levelLabel(level, charging)).monospacedDigit()
            .accessibilityElement(children: .combine)
    }
}
