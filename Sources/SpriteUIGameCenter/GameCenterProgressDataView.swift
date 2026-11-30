import SwiftUI

/// Local progress screens for explicit, account-free preview mode.
/// Reads use the same identity/cancellation boundary as direct service calls.
@MainActor
struct GameCenterProgressDataView: View {
    @Environment(\.gameCenterPresentationRevision) private var presentationRevision
    let services: GameCenterServices
    let destination: GameCenterDestination
    @State private var error: String?
    @State private var loading = false
    @State private var refresh = 0
    @State private var pageStart = 1
    @State private var requestToken: UUID?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                Text(title).font(.headline)
                if services.isPreview { Text("Local preview").font(.caption).foregroundStyle(.secondary) }
                if loading { ProgressView("Loading…") }
                if let error { Text(error).font(.caption).foregroundStyle(.secondary) }
                switch destination {
                case .achievements:
                    if services.achievements.achievements.isEmpty && !loading && error == nil {
                        Text("No achievements yet.")
                    }
                    ForEach(services.achievements.achievements) { achievement in
                        VStack(alignment: .leading) {
                            Text(achievement.title ?? achievement.identifier)
                            ProgressView(value: achievement.percentComplete, total: 100)
                            Text(achievement.percentComplete / 100, format: .percent.precision(.fractionLength(0)))
                                .font(.caption)
                        }
                    }
                case .leaderboards:
                    if services.leaderboards.catalog.isEmpty && !loading && error == nil { Text("No leaderboards available.") }
                    ForEach(services.leaderboards.catalog) { board in
                        Button(board.title ?? board.identifier) {
                            services.performPresentationAction(revision: presentationRevision) { services.present(.leaderboard(board.identifier)) }
                        }
                    }
                case .leaderboard(let identifier):
                    if let page = services.leaderboards.lastResults, page.identifier == identifier {
                        if page.entries.isEmpty && !loading && error == nil { Text("No scores in this range.") }
                        if let local = page.localPlayerEntry {
                            Text("Your rank: \(local.rank) · \(local.formattedScore)").font(.caption)
                        }
                        ForEach(page.entries) { entry in
                            VStack(alignment: .leading) {
                                Text("\(entry.rank). \(entry.player.displayName)")
                                Text(entry.formattedScore).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        if pageStart > 1 { Button("Previous scores") { pageStart -= 25 }.disabled(loading) }
                        if pageStart <= Int.max - 49 && pageStart + 24 < page.totalPlayerCount {
                            Button("More scores") { pageStart += 25 }.disabled(loading)
                        }
                    }
                    Button("All leaderboards") {
                        services.performPresentationAction(revision: presentationRevision) { services.present(.leaderboards) }
                    }
                default: EmptyView()
                }
                Button(error == nil ? "Refresh" : "Try again") { refresh += 1 }.disabled(loading)
                Button("Done") { services.performPresentationAction(revision: presentationRevision) { services.dismiss() } }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 8)
        }
        .task(id: Request(destination: destination, pageStart: pageStart, refresh: refresh, playerID: services.localPlayer?.id.rawValue)) {
            let token = UUID()
            requestToken = token
            loading = true; error = nil
            defer { if requestToken == token { loading = false } }
            do {
                switch destination {
                case .achievements: _ = try await services.achievements.load()
                case .leaderboards: _ = try await services.leaderboards.loadCatalog()
                case .leaderboard(let id): _ = try await services.leaderboards.entries(for: id, range: pageStart...(pageStart + 24))
                default: break
                }
            } catch is CancellationError {
            } catch GameCenterServiceError.cancelled {
            } catch {
                if !Task.isCancelled, requestToken == token { self.error = error.localizedDescription }
            }
        }
    }

    private var title: String {
        switch destination {
        case .achievements: "Achievements"
        case .leaderboard(let id): services.leaderboards.lastResults.flatMap { $0.identifier == id ? $0.title : nil } ?? id
        default: "Leaderboards"
        }
    }

    private struct Request: Equatable {
        let destination: GameCenterDestination
        let pageStart: Int
        let refresh: Int
        let playerID: String?
    }
}
