import SwiftUI
import HeyMCore

#if os(iOS)
import UIKit

/// The phone has one device-focused dashboard. Only a transport-confirmed live
/// session can enable a write; a Bluetooth inspection remains a dated snapshot.
@MainActor
struct ContentView: View {
    @ObservedObject var store: EarbudStore
    @State private var operation: String?

    private var state: EarbudState { store.state }
    private var connected: Bool { state.connection == .connected }
    private var checking: Bool { state.connection == .connecting }
    private var busy: Bool { operation != nil || checking }
    private var check: EarbudInspection? { state.inspection }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    deviceHeader

                    section("Battery") {
                        batteryPanel
                    }

                    section("Listening") {
                        listeningPanel
                    }
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 24)
                .frame(maxWidth: 560)
                .frame(maxWidth: .infinity)
            }
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle("HeyM")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    NavigationLink {
                        connectionDetails
                    } label: {
                        Label("Connection & support", systemImage: "info.circle")
                            .labelStyle(.iconOnly)
                            .frame(minWidth: 44, minHeight: 44)
                    }
                    .accessibilityIdentifier("device.details")
                }
            }
        }
    }

    // MARK: - Device and session

    private var deviceHeader: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .center, spacing: 16) {
                Image(systemName: "earbuds")
                    .font(.system(size: 30, weight: .medium))
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 64, height: 64)
                    .background(Color.accentColor.opacity(0.10), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 4) {
                    Text("OPPO")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.secondary)
                    Text("Enco Air5 Pro")
                        .font(.title2.weight(.bold))
                        .accessibilityAddTraits(.isHeader)
                        .fixedSize(horizontal: false, vertical: true)
                    Label(statusTitle, systemImage: statusSymbol)
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(connected ? Color.accentColor : Color.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("device.summary")

            if connected {
                if let operation {
                    progressRow(operation)
                }
                Button {
                    run("Refreshing readings…") { await store.refresh() }
                } label: {
                    Label("Refresh readings", systemImage: "arrow.clockwise")
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.bordered)
                .buttonBorderShape(.roundedRectangle(radius: 12))
                .disabled(busy)
                .accessibilityIdentifier("device.refresh")
            } else if checking {
                progressRow("Checking your earbuds…")
                Button("Cancel") { Task { await store.disconnect() } }
                    .frame(minHeight: 44)
                    .accessibilityHint("Stops this check without changing the Bluetooth pairing.")
                    .accessibilityIdentifier("device.cancel")
            } else {
                if let check {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Last checked \(check.checkedAt.formatted(date: .abbreviated, time: .shortened))")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                        Text(probeSummary(check))
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                } else {
                    Text("Connect your earbuds in Bluetooth settings, then check them here.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }

                Button {
                    run("Checking your earbuds…") { await store.connect() }
                } label: {
                    Label(check == nil ? "Check earbuds" : "Check again", systemImage: "antenna.radiowaves.left.and.right")
                        .font(.headline)
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.roundedRectangle(radius: 12))
                .disabled(busy)
                .accessibilityIdentifier("device.check")
            }

            if let error = state.lastError, !error.isEmpty {
                Label {
                    Text(error)
                        .font(.callout)
                        .fixedSize(horizontal: false, vertical: true)
                } icon: {
                    Image(systemName: "exclamationmark.circle")
                        .foregroundStyle(.secondary)
                }
                .accessibilityIdentifier("device.notice")
            }
        }
    }

    private var statusTitle: String {
        if connected { return "Controls connected" }
        if checking { return "Checking Bluetooth" }
        if check != nil { return "Read-only snapshot" }
        return state.lastError == nil ? "Ready to check" : "Check incomplete"
    }

    private var statusSymbol: String {
        if connected { return "checkmark.circle.fill" }
        if checking { return "antenna.radiowaves.left.and.right" }
        if check != nil { return "clock" }
        return "circle"
    }

    private func progressRow(_ title: String) -> some View {
        HStack(spacing: 10) {
            ProgressView()
                .controlSize(.small)
                .accessibilityHidden(true)
            Text(title)
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - Reported battery

    private var partBattery: BatteryState? {
        if connected {
            return state.capabilities.contains(.battery) ? state.battery : nil
        }
        return check?.vendorBattery
    }

    private var batteryPanel: some View {
        panel {
            VStack(alignment: .leading, spacing: 14) {
                if let battery = partBattery,
                   battery.left != nil || battery.right != nil || battery.chargingCase != nil {
                    PhoneBatteryOverview(battery: battery)
                } else if !connected, let battery = check?.batteryPercent {
                    PhoneBatteryTile(title: "Device", level: battery, charging: nil)
                    Text("A single Bluetooth reading, not separate levels for the left bud, right bud or case.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else {
                    PhoneInformationRow(symbol: "bolt.circle", title: checking ? "Checking readings…" : (check == nil && !connected ? "Not checked yet" : "No level reported"),
                                        detail: check == nil && !connected ? "Battery readings will appear here when available." : "The earbuds haven’t provided a usable battery reading.")
                }

                if !connected, check != nil, partBattery != nil {
                    Text("These were reported at the last check, not live battery levels.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    // MARK: - Listening settings

    private var noiseModes: [NoiseMode] {
        NoiseMode.allCases.filter(state.supportedNoiseModes.contains)
    }

    private var eqPresets: [EQPreset] {
        EQPreset.allCases.filter(state.supportedEQPresets.contains)
    }

    private var noiseStrengths: [ANCStrength] {
        ANCStrength.allCases.filter(state.supportedNoiseStrengths.contains)
    }

    private var reportedNoise: NoiseMode? {
        connected ? state.noiseMode : check?.observedNoiseMode
    }

    private var reportedEQ: EQPreset? {
        connected ? state.eqPreset : check?.observedEQPreset
    }

    private var listeningPanel: some View {
        panel {
            VStack(alignment: .leading, spacing: 16) {
                // A write is only offered if the current value is known and is
                // amongst the confirmed choices, so the starting value can be restored.
                if connected,
                   state.capabilities.contains(.noiseControl),
                   let mode = state.noiseMode, noiseModes.contains(mode) {
                    listeningHeading("Noise control", symbol: "waveform")
                    PhoneConfirmedChoices(current: mode, choices: noiseModes,
                                          label: shortNoiseLabel, spokenLabel: noiseLabel,
                                          busy: busy) { value in
                        run("Checking noise mode…") { await store.setNoiseMode(value) }
                    }
                    .accessibilityIdentifier("listening.mode")

                    if mode == .cancellation,
                       let strength = state.noiseStrength,
                       noiseStrengths.contains(strength) {
                        listeningHeading("ANC strength", symbol: "waveform.path")
                        PhoneConfirmedChoices(current: strength, choices: noiseStrengths,
                                              label: strengthLabel, spokenLabel: strengthLabel,
                                              busy: busy) { value in
                            run("Checking ANC strength…") { await store.setNoiseStrength(value) }
                        }
                        .accessibilityIdentifier("listening.anc-strength")
                    } else if mode == .cancellation, let strength = state.noiseStrength {
                        PhoneInformationRow(symbol: "waveform.path", title: "ANC strength",
                                            detail: strengthLabel(strength))
                    }
                } else {
                    PhoneInformationRow(symbol: "waveform", title: "Noise control",
                                        detail: reportedNoise.map(noiseLabel) ?? unavailableValue)
                }

                Divider()

                if connected,
                   state.capabilities.contains(.equalizer),
                   let preset = state.eqPreset, eqPresets.contains(preset) {
                    listeningHeading("Sound preset", symbol: "slider.horizontal.3")
                    PhoneConfirmedChoices(current: preset, choices: eqPresets,
                                          label: eqLabel, spokenLabel: eqLabel,
                                          busy: busy) { value in
                        run("Checking sound preset…") { await store.setEQPreset(value) }
                    }
                    .accessibilityIdentifier("listening.equalizer")
                } else {
                    PhoneInformationRow(symbol: "slider.horizontal.3", title: "Sound preset",
                                        detail: reportedEQ.map(eqLabel) ?? unavailableValue)
                }

                if !state.gestureAssignments.isEmpty {
                    Divider()
                    NavigationLink {
                        gesturesDetails
                    } label: {
                        HStack(spacing: 12) {
                            PhoneInformationRow(symbol: "hand.tap", title: "Earbud gestures",
                                                detail: "View reported assignments")
                            Image(systemName: "chevron.right")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(.tertiary)
                                .accessibilityHidden(true)
                        }
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("listening.gestures")
                }

                if connected {
                    Text("A setting is selected only after the earbuds confirm it. Only reported choices are shown.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else if check != nil {
                    Label("Changes are unavailable without a verified controls connection.", systemImage: "lock")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Text("Check your earbuds first. Settings controls appear only if the earbuds confirm they support them.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private var unavailableValue: String {
        if checking { return "Checking…" }
        return check == nil && !connected ? "Not checked yet" : "Not reported"
    }

    private func listeningHeading(_ title: String, symbol: String) -> some View {
        Label(title, systemImage: symbol)
            .font(.headline)
            .accessibilityAddTraits(.isHeader)
    }

    // MARK: - Details and support

    private var gesturesDetails: some View {
        List {
            Section {
                if state.gestureAssignments.isEmpty {
                    Text("No current gesture assignments are available. Return to the dashboard and check your earbuds again.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                ForEach(state.gestureAssignments) { assignment in
                    VStack(alignment: .leading, spacing: 4) {
                        Text("\(assignment.side) · \(assignment.gesture)")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.secondary)
                        Text(assignment.action)
                            .font(.body)
                    }
                    .accessibilityElement(children: .combine)
                }
            } header: {
                Text("Reported assignments")
            } footer: {
                Text("Read-only assignments reported by the earbuds. HeyM cannot remap gestures in this build.")
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Earbud gestures")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var connectionDetails: some View {
        List {
            Section("Device") {
                LabeledContent("Model", value: "OPPO Enco Air5 Pro")
                LabeledContent("Status", value: statusTitle)
                if let name = state.deviceName ?? check?.deviceName {
                    LabeledContent("Bluetooth name", value: name)
                        .textSelection(.enabled)
                }
                if let firmware = check?.firmwareRevision {
                    LabeledContent("Reported firmware", value: firmware)
                        .textSelection(.enabled)
                }
                if connected {
                    Button("Disconnect controls") {
                        run("Disconnecting…") { await store.disconnect() }
                    }
                    .disabled(busy)
                    .accessibilityHint("Disconnects HeyM, not Bluetooth audio.")
                }
            }

            if let check {
                Section {
                    Text(checkSummary(check))
                    Text(probeSummary(check))
                    LabeledContent("Last checked") {
                        Text(check.checkedAt, format: .dateTime.month(.abbreviated).day().hour().minute())
                    }
                } header: {
                    Text("Bluetooth check")
                } footer: {
                    Text("A snapshot is not a live controls connection. A single device battery reading is not a left, right or case level.")
                }
            }

            Section("About controls") {
                Text("HeyM enables a setting only when it establishes a verified connection and the earbuds report that setting. A visible Bluetooth service alone is not proof of controls support.")
                Text("Gesture remapping and firmware updates are not available in this build.")
            }

            Section("Troubleshooting") {
                Text("Keep your earbuds nearby. Connect them in Bluetooth settings and allow HeyM Bluetooth access, then check again.")
                Text("If more than one matching pair is nearby, disconnect the other pair and retry. You don’t need to forget or reset your earbuds.")
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Connection & support")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func checkSummary(_ check: EarbudInspection) -> String {
        switch check.controlService {
        case .notVisible: return "The earbud settings service wasn’t visible."
        case .ambiguous: return "Several settings services were found. None was selected."
        case .incomplete: return "The service was found, but its settings channels couldn’t be confirmed."
        case .channelsPresent: return "The expected settings channels were visible."
        case .notChecked: return "The settings service could not be checked."
        @unknown default: return "Settings service not confirmed."
        }
    }

    private func probeSummary(_ check: EarbudInspection) -> String {
        switch check.vendorProbe {
        case .notAttempted:
            return "Model-specific controls weren’t checked."
        case .unavailable:
            return "The model-specific controls channels weren’t available."
        case .noResponse:
            return "No usable model-specific settings reply was received."
        case .differentModel:
            return "The detected model doesn’t confirm Enco Air5 Pro controls."
        case .verified:
            return "Model-specific replies were verified at the last check."
        @unknown default:
            return "Model-specific controls weren’t confirmed."
        }
    }

    // MARK: - Native presentation helpers

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func panel<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        content()
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(uiColor: .secondarySystemGroupedBackground),
                        in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private func shortNoiseLabel(_ mode: NoiseMode) -> String {
        mode == .cancellation ? "ANC" : noiseLabel(mode)
    }

    private func noiseLabel(_ mode: NoiseMode) -> String {
        switch mode {
        case .off: return "Off"
        case .cancellation: return "Noise cancellation"
        case .transparency: return "Transparency"
        case .adaptive: return "Adaptive"
        }
    }

    private func strengthLabel(_ strength: ANCStrength) -> String {
        switch strength {
        case .mild: return "Mild"
        case .moderate: return "Moderate"
        case .maximum: return "Max"
        case .smart: return "Smart"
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

private struct PhoneInformationRow: View {
    let symbol: String
    let title: String
    let detail: String

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol)
                .font(.body.weight(.medium))
                .foregroundStyle(.secondary)
                .frame(width: 24)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.subheadline.weight(.semibold))
                Text(detail)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

private struct PhoneBatteryOverview: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let battery: BatteryState

    var body: some View {
        Group {
            if typeSize >= .xxLarge {
                VStack(alignment: .leading, spacing: 16) { readings }
            } else {
                HStack(alignment: .top, spacing: 16) { readings }
            }
        }
        .accessibilityIdentifier("battery.overview")
    }

    private var readings: some View {
        Group {
            PhoneBatteryTile(title: "Left", level: battery.left, charging: battery.leftCharging)
            PhoneBatteryTile(title: "Right", level: battery.right, charging: battery.rightCharging)
            PhoneBatteryTile(title: "Case", level: battery.chargingCase, charging: battery.caseCharging)
        }
    }
}

private struct PhoneBatteryTile: View {
    let title: String
    let level: Int?
    let charging: Bool?

    private var percentage: String {
        level.map { (Double($0) / 100).formatted(.percent.precision(.fractionLength(0))) } ?? "—"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.footnote.weight(.medium))
                .foregroundStyle(.secondary)
            HStack(spacing: 4) {
                Text(percentage)
                    .font(.title2.weight(.semibold))
                    .monospacedDigit()
                    .fixedSize()
                if charging == true {
                    Image(systemName: "bolt.fill")
                        .font(.caption)
                        .foregroundStyle(Color.accentColor)
                }
            }
            if let level {
                ProgressView(value: Double(level), total: 100)
                    .tint(Color.accentColor)
                    .accessibilityHidden(true)
            } else {
                Text("Not reported")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title + " battery")
        .accessibilityValue(level == nil ? "Not reported" : percentage + (charging == true ? ", charging" : ""))
    }
}

/// Tap a native button, never an optimistic Picker selection. The actual
/// selected style is derived solely from a confirmed value in the store.
private struct PhoneConfirmedChoices<Value: Hashable>: View {
    let current: Value
    let choices: [Value]
    let label: (Value) -> String
    let spokenLabel: (Value) -> String
    let busy: Bool
    let choose: (Value) -> Void

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                ForEach(choices, id: \.self) { value in
                    choiceButton(value)
                        .fixedSize(horizontal: true, vertical: false)
                }
            }
            VStack(alignment: .leading, spacing: 8) {
                ForEach(choices, id: \.self) { value in
                    choiceButton(value)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    private func choiceButton(_ value: Value) -> some View {
        Button {
            if value != current { choose(value) }
        } label: {
            HStack(spacing: 5) {
                if value == current {
                    Image(systemName: "checkmark")
                        .accessibilityHidden(true)
                }
                Text(label(value)).fixedSize(horizontal: false, vertical: true)
            }
            .font(.subheadline.weight(value == current ? .semibold : .medium))
            .frame(minHeight: 44)
        }
        .buttonStyle(.bordered)
        .buttonBorderShape(.roundedRectangle(radius: 12))
        .tint(value == current ? Color.accentColor : Color.secondary)
        .disabled(busy)
        .accessibilityLabel(spokenLabel(value))
        .accessibilityAddTraits(value == current ? .isSelected : [])
        .accessibilityValue(value == current ? "Confirmed" : "")
    }
}

#else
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

#endif
