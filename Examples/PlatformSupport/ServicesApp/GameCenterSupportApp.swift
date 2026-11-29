import SpriteUIGameCenter
import SwiftUI

/// Account-free UI coverage. Live Apple services require a separately signed app.
@main @MainActor
struct GameCenterSupportApp: App {
    @State private var services = GameCenterServices.preview()
    @State private var seeded = false
    @State private var setupError: String?

    var body: some Scene {
        WindowGroup {
            NavigationStack {
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        GameCenterServicesView(services: services)
                        if let setupError { Text(setupError).font(.caption) }
                    }.padding(8)
                }
            }
            .gameCenter(services)
            .task {
                guard !seeded else { return }
                seeded = true
                do {
                    try await services.achievements.report(progress: 50, for: "sample.starter")
                    try await services.leaderboards.submit(score: 120, to: "sample.score")
                } catch { setupError = error.localizedDescription }
            }
        }
    }
}
