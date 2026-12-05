import SwiftUI

/// Apple's turn-based match browser for a signed-in live service; an explicit
/// local match list for preview services. Prefer `services.present(.turnBased)`
/// with `.gameCenter(services)` to present directly from your app's window.
/// Observe `service.selectedMatch` to open your game's own turn interface.
/// Presenting this view opens matchmaking UI but never authenticates.
@MainActor
public struct GameCenterTurnBasedMatchmakingView: View {
    private let service: GameCenterTurnBasedMatches
    private let request: GameCenterMatchRequest
    @State private var operation: Task<Void, Never>?
    @State private var error: String?
    @Environment(\.dismiss) private var dismiss

    public init(service: GameCenterTurnBasedMatches, request: GameCenterMatchRequest = .init()) {
        self.service = service; self.request = request
    }

    public var body: some View {
        Group {
            if service.isPreview {
                ScrollView { matchmakingContent }
            } else {
                GameCenterTurnBasedPresentation(service: service, request: request, isCurrent: { true }) { failure in
                    if let failure { error = failure.localizedDescription }
                    else { dismiss() }
                }
            }
        }
        .alert("Game Center", isPresented: Binding(get: { error != nil }, set: { presented in
            if !presented { error = nil; if !service.isPreview { dismiss() } }
        })) {
            Button("OK", role: .cancel) {
                error = nil
                if !service.isPreview { dismiss() }
            }
        } message: { Text(error ?? "") }
        .onDisappear { operation?.cancel() }
    }

    private var matchmakingContent: some View {
        VStack(spacing: 16) {
            Text("Turn-Based Matches").font(.headline)
            if operation != nil {
                ProgressView("Finding a match…")
                Button("Cancel") { operation?.cancel() }
            } else {
                Text("Start a saved match and take turns when you're ready.")
                Button("Refresh saved games") {
                    run { _ = try await service.list() }
                }.disabled(service.isLoading)
                if !service.matches.isEmpty {
                    Group {
                        VStack(alignment: .leading, spacing: 8) {
                            ForEach(service.matches) { match in
                                Button {
                                    run { _ = try await service.load(id: match.id) }
                                } label: {
                                    VStack(alignment: .leading) {
                                        Text(match.status == .ended ? "Finished game" : match.localCanAct ? "Your turn" : "Waiting for a turn")
                                        Text(match.id).font(.caption.monospaced()).lineLimit(1)
                                    }
                                }.disabled(service.isLoading)
                            }
                        }
                    }
                }
                Button("Find Match") {
                    run { _ = try await service.findMatch(request) }
                }
                .disabled(service.isLoading)
            }
            if let match = service.selectedMatch {
                Text(match.status == .ended ? "Match finished" : match.localCanAct ? "Your turn" : "Waiting for the next turn")
                    .font(.subheadline)
            }
            Button("Done") { dismiss() }
        }
        .padding()
    }

    private func run(_ work: @escaping @MainActor () async throws -> Void) {
        guard operation == nil else { return }
        error = nil
        operation = Task { @MainActor in
            defer { operation = nil }
            do { try await work() }
            catch is CancellationError { }
            catch GameCenterServiceError.cancelled { }
            catch { self.error = error.localizedDescription }
        }
    }
}
