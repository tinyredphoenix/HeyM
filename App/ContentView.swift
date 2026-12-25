import SwiftUI
import HeyMCore

#if os(iOS)
import UIKit

/// The phone has one device-focused dashboard. Only a transport-confirmed live
/// session can enable a write; a Bluetooth inspection remains a dated snapshot.
@MainActor
struct ContentView: View {
    @ObservedObject var store: EarbudStore
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var operation: String?
    @State private var confirmLocatorStart = false
    #if targetEnvironment(simulator)
    @State private var fixturePath = NavigationPath()
    @State private var startedFixture = false
    private var fixtureEnabled: Bool {
        ProcessInfo.processInfo.arguments.contains("--heym-ui-fixture")
    }
    #endif

    private var state: EarbudState { store.state }
    private var connected: Bool { state.connection == .connected }
    private var checking: Bool { state.connection == .connecting }
    private var busy: Bool { operation != nil || checking }
    private var check: EarbudInspection? { state.inspection }

    var body: some View {
        #if targetEnvironment(simulator)
        NavigationStack(path: $fixturePath) {
            dashboard
                .navigationDestination(for: PhoneFixtureRoute.self) { route in
                    switch route {
                    case .features:
                        PhoneLiveDestination(store: store, operation: $operation) { _, _ in
                            featureIndex()
                        }
                    case .feature(let feature):
                        PhoneLiveDestination(store: store, operation: $operation) { _, _ in
                            featureDetails(feature)
                        }
                    case .curve:
                        if let profile = state.customEqualizers.first {
                            PhoneEQEditor(store: store, operation: $operation, profile: profile)
                        } else {
                            Text("No simulator curve available")
                        }
                    }
                }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if fixtureEnabled {
                Text("SIMULATOR PREVIEW · Synthetic data")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(8)
                    .background(Color(uiColor: .secondarySystemGroupedBackground))
                    .accessibilityIdentifier("simulator.fixture-banner")
            }
        }
        .task {
            guard fixtureEnabled, !startedFixture else { return }
            startedFixture = true
            await store.connect()
            guard connected,
                  let argument = ProcessInfo.processInfo.arguments.first(where: { $0.hasPrefix("--heym-ui-page=") }) else { return }
            let page = String(argument.dropFirst("--heym-ui-page=".count))
            if page == "features" {
                fixturePath.append(PhoneFixtureRoute.features)
            } else if page == "curve" {
                fixturePath.append(PhoneFixtureRoute.feature(.customEqualizer))
                fixturePath.append(PhoneFixtureRoute.curve)
            } else if let feature = PhoneFeature(rawValue: String(page)) {
                fixturePath.append(PhoneFixtureRoute.feature(feature))
            }
        }
        #else
        NavigationStack { dashboard }
        #endif
    }

    private var dashboard: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                deviceHeader

                if hasDashboardReadings {
                    section("Battery") {
                        batteryPanel
                    }
                    section("Listening") {
                        listeningPanel
                    }
                }

                section("More features") {
                    featureGroupPanel
                }

                if !hasDashboardReadings {
                    PhoneInformationRow(symbol: "bolt.circle", title: "Battery & listening unavailable",
                                        detail: "Battery, noise cancellation and sound presets appear when the earbuds report them.")
                        .padding(.horizontal, 4)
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
            ToolbarItem(placement: .topBarLeading) {
                NavigationLink("Features") {
                    PhoneLiveDestination(store: store, operation: $operation) { _, _ in
                        featureIndex()
                    }
                }
                .accessibilityIdentifier("device.all-features")
            }
            ToolbarItem(placement: .topBarTrailing) {
                NavigationLink {
                    PhoneLiveDestination(store: store, operation: $operation) { _, _ in
                        connectionDetails
                    }
                } label: {
                    Label("Connection & support", systemImage: "info.circle")
                        .labelStyle(.iconOnly)
                        .frame(minWidth: 44, minHeight: 44)
                }
                .accessibilityIdentifier("device.details")
            }
        }
    }

    // MARK: - Device and session

    private var deviceHeader: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .center, spacing: 16) {
                if !typeSize.isAccessibilitySize {
                    Image(systemName: "earbuds")
                        .font(.system(size: 30, weight: .medium))
                        .foregroundStyle(Color.accentColor)
                        .frame(width: 64, height: 64)
                        .background(Color.accentColor.opacity(0.10), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                        .accessibilityHidden(true)
                }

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
                        Text(check.deviceName == nil
                             ? "HeyM couldn’t find a verified earbud settings connection."
                             : "HeyM found your earbuds, but couldn’t open their settings connection.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Text("Checked \(check.checkedAt.formatted(date: .abbreviated, time: .shortened))")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                        NavigationLink {
                            PhoneLiveDestination(store: store, operation: $operation) { _, _ in
                                connectionDetails
                            }
                        } label: {
                            Label("Connection details", systemImage: "info.circle")
                                .font(.subheadline.weight(.medium))
                                .frame(minHeight: 44)
                        }
                        .accessibilityIdentifier("device.check-details")
                    }
                } else {
                    Text("Connect your earbuds in iPhone Bluetooth settings, keep them awake nearby, then check them here.")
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
        if let check {
            if check.batteryPercent != nil || check.vendorBattery != nil ||
                check.firmwareRevision != nil || check.observedNoiseMode != nil || check.observedEQPreset != nil {
                return "Read-only readings"
            }
            return check.deviceName != nil ? "Earbuds found · Settings unavailable" : "Settings unavailable"
        }
        return state.lastError == nil ? "Ready to check" : "Check incomplete"
    }

    private var statusSymbol: String {
        if connected { return "checkmark.circle.fill" }
        if checking { return "antenna.radiowaves.left.and.right" }
        if check != nil { return "exclamationmark.circle" }
        return state.lastError == nil ? "circle" : "exclamationmark.circle"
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

    private var hasDashboardReadings: Bool {
        if connected { return true }
        if let battery = check?.vendorBattery,
           battery.left != nil || battery.right != nil || battery.chargingCase != nil { return true }
        return check?.batteryPercent != nil || check?.observedNoiseMode != nil || check?.observedEQPreset != nil
    }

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

                if connected, let spatial = state.air5ProToggles[.aliveAudio] {
                    Divider()
                    listeningHeading("3D audio", symbol: "circle.hexagongrid")
                    PhoneConfirmedChoices(current: spatial, choices: [false, true],
                                          label: { $0 ? "On" : "Off" }, spokenLabel: { $0 ? "On" : "Off" },
                                          busy: busy) { enabled in
                        run("Checking 3D audio…") {
                            await store.setAir5ProToggle(.aliveAudio, enabled: enabled)
                        }
                    }
                    .accessibilityIdentifier("listening.3d-audio")
                }

                if connected {
                    Text("Only confirmed settings and choices appear.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else {
                    Label("A verified controls link is needed to change settings.", systemImage: "lock")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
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

    // MARK: - Discoverable Air5 Pro functions

    private var soundFeatures: [PhoneFeature] {
        var features: [PhoneFeature] = [.customEqualizer, .spatialAudio, .dynamicAudio]
        if state.air5ProToggles[.bassEnhancement] != nil { features.append(.bassEnhancement) }
        if state.air5ProToggles[.smartVolume] != nil { features.append(.smartVolume) }
        if state.air5ProToggles[.adaptiveVolume] != nil { features.append(.adaptiveVolume) }
        return features
    }

    private var earbudFeatures: [PhoneFeature] {
        var features: [PhoneFeature] = [.gestures, .dualConnection, .gameMode]
        if state.air5ProToggles[.inEarDetection] != nil { features.append(.wearDetection) }
        return features
    }

    private var testFeatures: [PhoneFeature] {
        var features: [PhoneFeature] = [.fitTest, .microphoneDiagnostics]
        if state.locatorAvailable || state.capabilities.contains(.findEarbuds) || operation == "Running locator…" {
            features.append(.locator)
        }
        features.append(.deviceInformation)
        return features
    }

    private func features(in group: PhoneFeatureGroup) -> [PhoneFeature] {
        switch group {
        case .sound: return soundFeatures
        case .controls: return earbudFeatures
        case .tests: return testFeatures
        }
    }

    private func featureIndex(_ selectedGroup: PhoneFeatureGroup? = nil) -> some View {
        List {
            ForEach(selectedGroup.map { [$0] } ?? PhoneFeatureGroup.allCases) { group in
                Section(group.title) {
                    ForEach(features(in: group)) { feature in featureLink(feature, customChevron: false) }
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle(selectedGroup?.title ?? "Earbud features")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var featureGroupPanel: some View {
        panel {
            VStack(spacing: 0) {
                ForEach(PhoneFeatureGroup.allCases) { group in
                    NavigationLink {
                        PhoneLiveDestination(store: store, operation: $operation) { _, _ in
                            featureIndex(group)
                        }
                    } label: {
                        HStack(spacing: 12) {
                            PhoneInformationRow(symbol: group.symbol, title: group.title, detail: group.subtitle)
                            Image(systemName: "chevron.right")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(.tertiary)
                                .accessibilityHidden(true)
                        }
                        .padding(.vertical, 10)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("features.group.\(group.rawValue)")
                    if group.id != PhoneFeatureGroup.allCases.last?.id {
                        Divider().padding(.leading, 36)
                    }
                }
            }
        }
    }

    private func featureLink(_ feature: PhoneFeature, customChevron: Bool) -> some View {
        NavigationLink {
            PhoneLiveDestination(store: store, operation: $operation) { _, _ in
                featureDetails(feature)
            }
        } label: {
            HStack(spacing: 12) {
                PhoneInformationRow(symbol: feature.symbol, title: feature.title,
                                    detail: featureStatus(feature))
                if customChevron {
                    Image(systemName: "chevron.right")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.tertiary)
                        .accessibilityHidden(true)
                }
            }
            .padding(.vertical, customChevron ? 10 : 4)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .accessibilityIdentifier("feature.\(feature.rawValue)")
    }

    private var unreportedFeatureStatus: String {
        if checking { return "Checking…" }
        if connected { return "Not reported by earbuds" }
        return check == nil ? "Check earbuds first" : "No verified controls link"
    }

    private func featureStatus(_ feature: PhoneFeature) -> String {
        if let toggle = feature.toggle {
            if connected, let value = state.air5ProToggles[toggle] {
                return value ? "On" : "Off"
            }
            return unreportedFeatureStatus
        }
        switch feature {
        case .gestures:
            if !state.gestureAssignments.isEmpty {
                return state.gestureAssignments.contains(where: { !$0.availableActions.isEmpty && $0.availableActions.contains($0.action) }) ?
                    "Assignments reported" : "View reported assignments"
            }
            return unreportedFeatureStatus
        case .deviceInformation:
            if let firmware = check?.firmwareRevision { return "Firmware \(firmware)" }
            return "Firmware not reported"
        case .dynamicAudio:
            return "Separate audio mode not confirmed"
        case .fitTest:
            if connected, state.fitTestAvailable { return state.fitTestResult == nil ? "Ready to test" : "Result available" }
            return unreportedFeatureStatus
        case .customEqualizer:
            if connected, !state.customEqualizers.isEmpty {
                return state.customEqualizers.count == 1 ? "1 curve reported" : "\(state.customEqualizers.count) curves reported"
            }
            return unreportedFeatureStatus
        case .gameMode:
            let values = [Air5ProToggle.gameModeMaster, .gameMode, .gamingSpatial]
                .compactMap { state.air5ProToggles[$0] }
            if connected, values.count > 1 { return "\(values.count) controls reported" }
            if connected, let value = values.first { return value ? "On" : "Off" }
            return unreportedFeatureStatus
        case .microphoneDiagnostics:
            return "Official test unavailable"
        case .locator:
            if operation == "Running locator…" { return "Locator request active" }
            if connected, state.locatorAvailable {
                return state.locatorReady ? "Ready to locate" : "Remove both earbuds first"
            }
            return unreportedFeatureStatus
        case .spatialAudio, .dualConnection, .wearDetection, .bassEnhancement, .smartVolume, .adaptiveVolume:
            return unreportedFeatureStatus
        }
    }

    private func hasVerifiedContent(_ feature: PhoneFeature) -> Bool {
        guard connected else { return false }
        if let toggle = feature.toggle { return state.air5ProToggles[toggle] != nil }
        switch feature {
        case .customEqualizer: return !state.customEqualizers.isEmpty
        case .gestures: return !state.gestureAssignments.isEmpty
        case .fitTest: return state.fitTestAvailable
        case .locator: return state.locatorAvailable
        case .gameMode:
            return [Air5ProToggle.gameModeMaster, .gameMode, .gamingSpatial]
                .contains { state.air5ProToggles[$0] != nil }
        case .dynamicAudio: return state.air5ProToggles[.personalizedNoise] != nil
        default: return false
        }
    }

    private func featureDetails(_ feature: PhoneFeature) -> some View {
        List {
            if operation != nil || state.lastError?.isEmpty == false {
                Section {
                    if let operation { progressRow(operation) }
                    if let error = state.lastError, !error.isEmpty {
                        Label(error, systemImage: "exclamationmark.circle")
                            .font(.callout)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }

            if hasVerifiedContent(feature) {
                featureContents(feature)
                Section("About") {
                    Text(feature.description).font(.callout)
                    DisclosureGroup("Availability details") {
                        Text(feature.supportNote)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
            } else {
                Section("Availability") {
                    Label(featureStatus(feature), systemImage: feature.symbol)
                        .font(.headline)
                    Text(feature.description).font(.body)
                    Text(feature.supportNote)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                featureContents(feature)
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle(feature.navigationTitle)
        .navigationBarTitleDisplayMode(.inline)
    }

    @ViewBuilder
    private func featureContents(_ feature: PhoneFeature) -> some View {
        switch feature {
        case .customEqualizer: customEqualizerSections
        case .gestures: gestureSections
        case .dynamicAudio: dynamicAudioSections
        case .deviceInformation: deviceInformationSections
        case .fitTest: fitTestSections
        case .gameMode: gameModeSections
        case .spatialAudio, .dualConnection, .wearDetection, .bassEnhancement, .smartVolume, .adaptiveVolume:
            if let toggle = feature.toggle {
                toggleSection(toggle, title: feature.title)
            }
        case .locator:
            locatorSection
        case .microphoneDiagnostics:
            Section("Voice & microphone tests") {
                Text("The Air5 Pro microphone test and its results have not been verified. HeyM does not present an unverified test.")
                Text("A phone recording would be a different test, not proof of the earbud’s internal microphones.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private var customEqualizerSections: some View {
        Section("Sound preset") {
            if let preset = reportedEQ {
                LabeledContent("Reported preset", value: eqLabel(preset))
            } else {
                Text("No preset has been reported.")
                    .foregroundStyle(.secondary)
            }
            Text("Preset switching is separate from editing the custom EQ bands. Return to Listening for verified preset controls.")
                .font(.callout)
        }
        Section {
            if connected, !state.customEqualizers.isEmpty {
                ForEach(state.customEqualizers, id: \.id) { profile in
                    NavigationLink {
                        PhoneEQEditor(store: store, operation: $operation, profile: profile)
                    } label: {
                        HStack(spacing: 8) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(profile.name.isEmpty ? "Custom curve" : profile.name)
                                    .font(.body.weight(.medium))
                                Text("\(profile.bands.count) reported bands")
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 8)
                            if profile.selected {
                                Label("Active", systemImage: "checkmark.circle.fill")
                                    .font(.caption)
                                    .foregroundStyle(Color.accentColor)
                            }
                        }
                    }
                }
            } else {
                Text("No editable curve has been reported. HeyM won’t invent bands, frequencies or gain values.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text("Custom curves")
        } footer: {
            Text("HeyM edits only a real slot and its reported bands. A draft changes the earbuds only when you explicitly apply it.")
        }
    }

    @ViewBuilder
    private var gestureSections: some View {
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
                    if connected, assignment.availableActions.contains(assignment.action),
                       assignment.availableActions.count > 1 {
                        Menu {
                            ForEach(assignment.availableActions, id: \.self) { action in
                                Button {
                                    run("Checking gesture assignment…") {
                                        await store.setGestureAssignment(assignment.id, action: action)
                                    }
                                } label: {
                                    if action == assignment.action {
                                        Label(action, systemImage: "checkmark")
                                    } else {
                                        Text(action)
                                    }
                                }
                                .disabled(action == assignment.action)
                            }
                        } label: {
                            Label("Change assignment", systemImage: "chevron.up.chevron.down")
                                .font(.subheadline)
                                .frame(minHeight: 44)
                        }
                        .disabled(busy)
                        .accessibilityLabel("Change \(assignment.side) \(assignment.gesture)")
                    } else {
                        Text("Read-only: no verified remapping choices reported")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        } header: {
            Text("Reported assignments")
        } footer: {
            Text("Only reported, restorable choices can be selected. HeyM displays a changed assignment only after the earbuds confirm it.")
        }
    }

    @ViewBuilder
    private var dynamicAudioSections: some View {
        Section("Smart noise cancellation") {
            if let strength = state.noiseStrength, connected, state.noiseMode == .cancellation {
                LabeledContent("Reported ANC strength", value: strengthLabel(strength))
            } else {
                Text("No current noise cancellation strength is reported.")
                    .foregroundStyle(.secondary)
            }
            Text("The model’s dynamic noise cancellation adjusts to the surroundings. Verified ANC choices appear in Listening.")
                .font(.callout)
        }
        if state.air5ProToggles[.personalizedNoise] != nil {
            toggleSection(.personalizedNoise, title: "Personalized noise cancellation")
        }
    }

    @ViewBuilder
    private var deviceInformationSections: some View {
        Section("Firmware") {
            LabeledContent("Reported version", value: check?.firmwareRevision ?? "Not reported")
                .textSelection(.enabled)
            Text("Use the official HeyMelody app for firmware updates. HeyM does not install firmware.")
                .font(.callout)
        }
        Section("iPhone limitations") {
            Text("LHDC Hi-Res playback is not supported on iPhone for this model. Phone-specific Android audio and translation features are not represented as earbud controls.")
                .font(.callout)
        }
    }

    @ViewBuilder
    private var fitTestSections: some View {
        Section("Ear tip seal") {
            Text("Wear both earbuds with the tips seated comfortably. A fit test is a one-time test, not a permanent audio setting.")
                .font(.callout)
            if connected, state.fitTestAvailable {
                if operation == "Running ear fit test…" {
                    Button("Cancel test") {
                        Task { await store.cancelFitTest() }
                    }
                    .frame(minHeight: 44)
                } else {
                    Button {
                        run("Running ear fit test…") { await store.runFitTest() }
                    } label: {
                        Label("Start ear tip fit test", systemImage: "ear")
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(busy)
                    .accessibilityIdentifier("test.fit.start")
                }
            } else {
                Text("The earbuds haven’t reported a verified fit-test capability. No test can be started.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
        Section("Last reported result") {
            if let result = state.fitTestResult {
                LabeledContent("Left", value: fitSealLabel(result.left))
                LabeledContent("Right", value: fitSealLabel(result.right))
                Text("Results come from the earbuds. Adjust the tips and retry if needed.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                Text("No result reported.")
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private var gameModeSections: some View {
        if state.air5ProToggles[.gameModeMaster] != nil {
            toggleSection(.gameModeMaster, title: "Game mode")
        }
        toggleSection(.gameMode, title: "Low latency")
        if state.air5ProToggles[.gamingSpatial] != nil {
            toggleSection(.gamingSpatial, title: "Immersive gaming audio")
        }
    }

    private var locatorSection: some View {
        Section("Find earbuds") {
            Text("Remove both earbuds from your ears and case. HeyM requests an automatic stop after 10 seconds, but the stop may not be confirmed if Bluetooth disconnects. Keep both earbuds out of your ears until any sound actually stops.")
                .font(.callout)
            if operation == "Running locator…" {
                Button("Stop locator") {
                    Task { await store.stopLocator() }
                }
                .frame(minHeight: 44)
                .accessibilityIdentifier("test.locator.stop")
                Text("If the connection drops, the stop may be unconfirmed. Keep both earbuds out of your ears until any tone actually stops.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else if connected, state.locatorAvailable, state.locatorReady {
                Button {
                    confirmLocatorStart = true
                } label: {
                    Label("Request locator tone", systemImage: "speaker.wave.2")
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.borderedProminent)
                .disabled(busy)
                .accessibilityIdentifier("test.locator.start")
                .confirmationDialog("Both earbuds out of your ears?", isPresented: $confirmLocatorStart,
                                    titleVisibility: .visible) {
                    Button("Both earbuds are out of my ears") {
                        guard connected, state.locatorAvailable, state.locatorReady else { return }
                        run("Running locator…") { await store.runLocator(confirmedOutOfEar: true) }
                    }
                    Button("Cancel", role: .cancel) { }
                } message: {
                    Text("The locator may play a loud tone. The app requests a stop after 10 seconds; the sound may continue if stop is not confirmed. Keep both earbuds out until the sound actually stops.")
                }
            } else if connected, state.locatorAvailable {
                Text("The earbuds haven’t confirmed that both are out of the ears and case. Remove both and refresh readings before starting.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                Text("The locator capability is not reported. No tone can be requested.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func fitSealLabel(_ value: EarbudFitSeal) -> String {
        switch value {
        case .good: return "Good seal"
        case .fair: return "Needs adjustment"
        case .poor: return "Poor seal"
        case .unknown: return "Not reported"
        }
    }

    private func toggleSection(_ feature: Air5ProToggle, title: String) -> some View {
        Section {
            if connected, let value = state.air5ProToggles[feature] {
                if feature == .dualConnection {
                    Text("Changing dual connection may affect another connected device.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                PhoneConfirmedChoices(current: value, choices: [false, true],
                                      label: { $0 ? "On" : "Off" },
                                      spokenLabel: { $0 ? "On" : "Off" }, busy: busy) { enabled in
                    run("Checking \(title.lowercased())…") {
                        await store.setAir5ProToggle(feature, enabled: enabled)
                    }
                }
            } else {
                Text(unreportedFeatureStatus)
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text(title)
        } footer: {
            Text("Selection updates only after the earbuds confirm it.")
        }
    }

    // MARK: - Details and support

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
                    if let detail = check.controlDetail, !detail.isEmpty {
                        Text(detail)
                            .font(.callout)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    LabeledContent("Last checked") {
                        Text(check.checkedAt, format: .dateTime.month(.abbreviated).day().hour().minute())
                    }
                } header: {
                    Text("Bluetooth check")
                } footer: {
                    Text("A snapshot is not a live controls connection. A single device battery reading is not a left, right or case level.")
                }

                Section {
                    if check.serviceInventory.isEmpty {
                        Text("No service inventory was available for this check.")
                            .foregroundStyle(.secondary)
                    } else {
                        DisclosureGroup("Bluetooth services (\(check.serviceInventory.count))") {
                            ForEach(check.serviceInventory) { service in
                                VStack(alignment: .leading, spacing: 8) {
                                    Text(service.uuid)
                                        .font(.footnote.monospaced())
                                        .textSelection(.enabled)
                                    ForEach(service.characteristics) { characteristic in
                                        VStack(alignment: .leading, spacing: 3) {
                                            Text(characteristic.uuid)
                                                .font(.caption.monospaced())
                                                .textSelection(.enabled)
                                            Text(characteristic.properties.joined(separator: ", "))
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                        }
                                        .padding(.leading, 10)
                                    }
                                }
                                .padding(.vertical, 4)
                            }
                        }
                    }
                    ShareLink(item: diagnosticReport(check)) {
                        Label("Share Bluetooth report", systemImage: "square.and.arrow.up")
                    }
                    .accessibilityIdentifier("device.share-report")
                } header: {
                    Text("Diagnostics")
                } footer: {
                    Text("The report contains Bluetooth service and characteristic types and their properties, not device identifiers or private payloads. It is shared only when you choose to share it.")
                }
            }

            Section("About controls") {
                Text("HeyM enables a setting only when it establishes a verified connection and the earbuds report that setting. A visible Bluetooth service alone is not proof of controls support.")
                Text("A missing control link does not mean your earbuds lack features. The feature pages distinguish model information from confirmed controls.")
            }

            Section("Troubleshooting") {
                Text("1. In iPhone Bluetooth settings, verify that your Air5 Pro is connected for audio. Keep both earbuds awake and nearby.")
                Text("2. Check Settings → Privacy & Security → Bluetooth and allow HeyM access. If another app is actively controlling the earbuds, close its controls session before retrying.")
                Text("3. Return to HeyM and tap Check again. If two matching earbud pairs are connected, disconnect the extra pair. Don’t forget or reset your earbuds.")
                Text("If the check still finds the earbuds but no control channels, share the Bluetooth report above so the connection can be diagnosed.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Connection & support")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func diagnosticReport(_ check: EarbudInspection) -> String {
        var lines = ["HeyM · OPPO Enco Air5 Pro Bluetooth check",
                     checkSummary(check), probeSummary(check)]
        if let detail = check.controlDetail, !detail.isEmpty {
            lines.append(detail)
        }
        for service in check.serviceInventory {
            lines.append("Service: \(service.uuid)")
            for characteristic in service.characteristics {
                lines.append("  \(characteristic.uuid) [\(characteristic.properties.joined(separator: ", "))]")
            }
        }
        return lines.joined(separator: "\n")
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

/// Features evidenced for the target model, plus user-requested features that
/// need model/capability confirmation. A row is not a promise of transport support.
private enum PhoneFeatureGroup: String, CaseIterable, Identifiable {
    case sound, controls, tests

    var id: String { rawValue }
    var title: String {
        switch self {
        case .sound: return "Sound & effects"
        case .controls: return "Earbud controls"
        case .tests: return "Tests & device"
        }
    }
    var subtitle: String {
        switch self {
        case .sound: return "Custom EQ, 3D audio"
        case .controls: return "Gestures, dual connection, game mode"
        case .tests: return "Earbud fit, firmware & device info"
        }
    }
    var symbol: String {
        switch self {
        case .sound: return "waveform"
        case .controls: return "hand.tap"
        case .tests: return "checkmark.shield"
        }
    }
}

#if targetEnvironment(simulator)
private enum PhoneFixtureRoute: Hashable {
    case features, feature(PhoneFeature), curve
}
#endif

private enum PhoneFeature: String, Identifiable, Hashable {
    case customEqualizer, spatialAudio, dynamicAudio, gestures, fitTest, dualConnection, gameMode, deviceInformation
    case wearDetection, bassEnhancement, smartVolume, adaptiveVolume, microphoneDiagnostics, locator

    var id: String { rawValue }

    var toggle: Air5ProToggle? {
        switch self {
        case .spatialAudio: return .aliveAudio
        case .dualConnection: return .dualConnection
        case .wearDetection: return .inEarDetection
        case .bassEnhancement: return .bassEnhancement
        case .smartVolume: return .smartVolume
        case .adaptiveVolume: return .adaptiveVolume
        default: return nil
        }
    }

    var title: String {
        switch self {
        case .customEqualizer: return "Custom equalizer"
        case .spatialAudio: return "3D audio · OPPO Alive Audio"
        case .dynamicAudio: return "Dynamic audio"
        case .gestures: return "Earbud gestures"
        case .fitTest: return "Earbud fit test"
        case .dualConnection: return "Dual connection"
        case .gameMode: return "Game mode"
        case .deviceInformation: return "Firmware & device information"
        case .wearDetection: return "In-ear detection"
        case .bassEnhancement: return "Dynamic bass boost"
        case .smartVolume: return "Smart volume"
        case .adaptiveVolume: return "Adaptive volume"
        case .microphoneDiagnostics: return "Voice & microphone diagnostics"
        case .locator: return "Find earbuds"
        }
    }

    var navigationTitle: String {
        switch self {
        case .spatialAudio: return "3D audio"
        case .microphoneDiagnostics: return "Microphone test"
        case .deviceInformation: return "Device information"
        default: return title
        }
    }

    var symbol: String {
        switch self {
        case .customEqualizer: return "slider.horizontal.3"
        case .spatialAudio: return "circle.hexagongrid"
        case .dynamicAudio: return "waveform.path"
        case .gestures: return "hand.tap"
        case .fitTest: return "ear"
        case .dualConnection: return "laptopcomputer.and.iphone"
        case .gameMode: return "gamecontroller"
        case .deviceInformation: return "info.circle"
        case .wearDetection: return "ear"
        case .bassEnhancement: return "speaker.wave.2"
        case .smartVolume, .adaptiveVolume: return "speaker.wave.2.circle"
        case .microphoneDiagnostics: return "mic"
        case .locator: return "location.magnifyingglass"
        }
    }

    var description: String {
        switch self {
        case .customEqualizer: return "Fine-tune the sound on the earbuds themselves instead of applying an iPhone playback equalizer."
        case .spatialAudio: return "OPPO Alive Audio creates a wider, immersive sound stage on the Air5 Pro. This is earbud processing, not an iPhone-wide audio effect or head-tracking mode."
        case .dynamicAudio: return "The Air5 Pro has adaptive, real-time noise cancellation. A separate earbud setting named Dynamic Audio has not been established for this model."
        case .gestures: return "Configure taps, holds and slide actions when the earbuds report their assignments and allowable changes."
        case .fitTest: return "Check how well the silicone tips seal around each ear."
        case .dualConnection: return "Use the earbuds with two host devices. Changing this setting may affect an existing connection."
        case .gameMode: return "Reduce Bluetooth audio latency for games. This is separate from immersive spatial gaming audio."
        case .deviceInformation: return "Read the firmware version when the earbuds provide it."
        case .wearDetection: return "Use the earbuds’ own wear-detection setting."
        case .bassEnhancement: return "Adjust the earbud’s reported bass enhancement, separately from sound presets."
        case .smartVolume: return "Use the earbud’s reported smart-volume setting."
        case .adaptiveVolume: return "Use the earbud’s reported adaptive-volume setting."
        case .microphoneDiagnostics: return "Check microphone hardware only through a verified model-specific diagnostic procedure."
        case .locator: return "Locate the earbuds with a device-generated sound when the model and safe use are verified."
        }
    }

    var supportNote: String {
        switch self {
        case .customEqualizer: return "Sound Master EQ is documented for the Air5 Pro. HeyM can edit a custom slot only if the earbuds themselves report its existing frequencies, gains and valid range."
        case .spatialAudio: return "OPPO documents Alive Audio for the Air5 Pro and official iOS control. The HeyM control link and mode readback must be verified before changing this setting."
        case .dynamicAudio: return "Smart ANC is part of noise control. A separate dynamic bass boost also appears in the reference app for supported models; HeyM lists it only when this pair reports that setting."
        case .gestures: return "Touch and slide controls are documented for this model. HeyM only shows reported assignments and verified choices."
        case .fitTest: return "A fit test is offered only when the earbuds report its capability. Results must come from the earbuds themselves."
        case .dualConnection: return "OPPO documents dual connection across systems for this model. HeyM must verify the device’s actual setting before changing it."
        case .gameMode: return "Low-latency game mode is shown for the Air5 Pro in HeyMelody. Its current setting and valid controls must be reported by the earbuds."
        case .deviceInformation: return "A firmware version can be displayed if it is reported. Firmware updating is intentionally outside HeyM’s scope."
        case .wearDetection, .bassEnhancement, .smartVolume, .adaptiveVolume: return "This option appears only when the connected Air5 Pro reports the setting and its supported control."
        case .microphoneDiagnostics: return "This model’s microphone test is not available in HeyM yet."
        case .locator: return "The locator is offered only with a verified capability, fresh out-of-ear and out-of-case reports for both buds, and your explicit confirmation."
        }
    }
}

@MainActor
private struct PhoneLiveDestination<Content: View>: View {
    @ObservedObject var store: EarbudStore
    @Binding var operation: String?
    let content: (EarbudState, String?) -> Content

    var body: some View {
        content(store.state, operation)
    }
}

/// Each slider edits only a local draft. The Apply action validates that the
/// connected slot, range, frequencies and starting curve still match before
/// requesting an earbud write; the store must confirm the returned curve.
@MainActor
private struct PhoneEQEditor: View {
    @ObservedObject var store: EarbudStore
    @Binding var operation: String?
    private let profileID: UInt8
    private let profileName: String
    private let frequencies: [Int]
    private let minGain: Int
    private let maxGain: Int
    @State private var baseline: [Int]
    @State private var draft: [Int]

    init(store: EarbudStore, operation: Binding<String?>, profile: EarbudCustomEQ) {
        self.store = store
        _operation = operation
        profileID = profile.id
        profileName = profile.name
        frequencies = profile.bands.map(\.frequency)
        minGain = profile.minGain
        maxGain = profile.maxGain
        let gains = profile.bands.map(\.gain)
        _baseline = State(initialValue: gains)
        _draft = State(initialValue: gains)
    }

    private var current: EarbudCustomEQ? {
        store.state.customEqualizers.first { $0.id == profileID }
    }

    private var validRange: Bool {
        minGain < maxGain && !draft.isEmpty && draft.count == frequencies.count &&
            draft.allSatisfy { (minGain...maxGain).contains($0) }
    }

    private var sameSlot: Bool {
        guard store.state.connection == .connected, let current else { return false }
        return current.name == profileName &&
            current.minGain == minGain && current.maxGain == maxGain &&
            current.bands.map(\.frequency) == frequencies &&
            current.bands.map(\.gain) == baseline
    }

    private var canApply: Bool {
        sameSlot && validRange && operation == nil &&
            (draft != baseline || current?.selected == false)
    }

    var body: some View {
        List {
            Section {
                if let current {
                    LabeledContent("Active on earbuds", value: current.selected ? "Yes" : "No")
                }
                if !sameSlot {
                    Text("The profile is no longer available or its curve has changed. Go back and reopen it after checking the earbuds.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                } else if !validRange {
                    Text("No valid editable gain range was reported. This profile is read-only.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                } else {
                    Text("Adjust the reported frequency bands. These are draft changes; nothing changes on the earbuds until Apply.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                if let operation {
                    HStack(spacing: 10) {
                        ProgressView().controlSize(.small)
                        Text(operation)
                            .font(.callout)
                    }
                }
                if let error = store.state.lastError, !error.isEmpty {
                    Label(error, systemImage: "exclamationmark.circle")
                        .font(.callout)
                }
            } header: {
                Text("Profile")
            }

            Section {
                ForEach(frequencies.indices, id: \.self) { index in
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 8) {
                            Text("\(frequencies[index]) Hz")
                                .font(.subheadline.weight(.medium))
                            Spacer()
                            Text(gainLabel(draft[index]))
                                .font(.subheadline.monospacedDigit())
                        }
                        if sameSlot, validRange {
                            Slider(value: Binding(
                                get: { Double(draft[index]) },
                                set: { draft[index] = Int($0.rounded()) }
                            ), in: Double(minGain)...Double(maxGain), step: 1)
                            .disabled(operation != nil)
                            .accessibilityLabel("\(frequencies[index]) hertz gain")
                            .accessibilityValue(gainLabel(draft[index]))
                        }
                    }
                }
            } header: {
                Text("Frequency bands")
            } footer: {
                if validRange {
                    Text("Reported range: \(gainLabel(minGain)) to \(gainLabel(maxGain)).")
                }
            }

            Section {
                Button {
                    apply()
                } label: {
                    Text(current?.selected == false ? "Apply and select curve" : "Apply to earbuds")
                        .font(.headline)
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.borderedProminent)
                .disabled(!canApply)
                .accessibilityIdentifier("equalizer.curve.apply")

                Button("Discard draft edits") { draft = baseline }
                    .disabled(operation != nil || draft == baseline)
            } footer: {
                Text("Applying modifies this existing slot and selects it. HeyM does not create, delete or guess custom EQ slots.")
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle(profileName.isEmpty ? "Custom equalizer" : profileName)
        .navigationBarTitleDisplayMode(.inline)
    }

    private func gainLabel(_ gain: Int) -> String {
        gain > 0 ? "+\(gain) dB" : "\(gain) dB"
    }

    private func apply() {
        guard canApply else { return }
        let requested = draft
        operation = "Applying equalizer…"
        Task { @MainActor in
            defer { operation = nil }
            await store.setCustomEqualizer(profileID, gains: requested)
            if store.state.connection == .connected, store.state.lastError == nil,
               let current, current.selected, current.bands.map(\.gain) == requested {
                baseline = requested
                draft = requested
            }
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
            Menu {
                ForEach(choices, id: \.self) { value in
                    Button {
                        if value != current { choose(value) }
                    } label: {
                        if value == current {
                            Label(label(value), systemImage: "checkmark")
                        } else {
                            Text(label(value))
                        }
                    }
                    .disabled(value == current)
                }
            } label: {
                Label(label(current), systemImage: "chevron.up.chevron.down")
                    .font(.subheadline.weight(.semibold))
                    .frame(minHeight: 44)
            }
            .buttonStyle(.bordered)
            .disabled(busy)
            .accessibilityLabel("Choose setting")
            .accessibilityValue(spokenLabel(current))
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
