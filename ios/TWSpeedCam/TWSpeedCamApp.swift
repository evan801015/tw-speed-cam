import SwiftUI

@main
struct TWSpeedCamApp: App {
    @StateObject private var engine = RadarEngine()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(engine)
                .preferredColorScheme(.dark)
                .onOpenURL { url in
                    engine.handleDeepLink(url)
                }
        }
    }
}
