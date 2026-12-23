import SwiftUI
import HeyMCore

@main
@MainActor
struct HeyMApp: App {
    // There is a single owner for the transport, its session and all device state.
    // Opening a second window must not start another Bluetooth scan.
    @StateObject private var store = EarbudStore(transport: PlatformEarbudTransport())

    var body: some Scene {
        WindowGroup {
            ContentView(store: store)
                #if os(macOS)
                .frame(minWidth: 360, idealWidth: 440, minHeight: 440)
                #endif
        }
    }
}
