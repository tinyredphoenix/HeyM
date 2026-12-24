import SwiftUI
import HeyMCore

@main
@MainActor
struct HeyMApp: App {
    // There is a single owner for the transport, its session and all device state.
    @StateObject private var store = EarbudStore(transport: PlatformEarbudTransport(), timeoutNanoseconds: 24_000_000_000)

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
