import SwiftUI
@preconcurrency import GameKit

/// Sign-in guidance for Settings. Install as an ordinary child or background;
/// this view never presents a GameKit login controller or starts authentication.
@MainActor
public struct GameCenterAuthenticationView: View {
    private let multiplayer: GameCenterMultiplayer
    @Environment(\.dismiss) private var dismiss
    @State private var showingGuidance = false

    public init(multiplayer: GameCenterMultiplayer) { self.multiplayer = multiplayer }

    public var body: some View {
        Color.clear
            .onAppear { showingGuidance = multiplayer.authenticationState != .authenticated }
            .alert("Sign in to Game Center", isPresented: $showingGuidance) {
                Button("OK", role: .cancel) { dismiss() }
            } message: {
                Text(GameCenterServiceError.notAuthenticated.localizedDescription)
            }
    }
}

/// Present in a SwiftUI sheet after signing in. Find Match and Accept Invitation
/// are explicit user actions; the view never starts matchmaking on appearance.
/// Observe the coordinator's `.ready` state to dismiss the sheet and create the
/// NetworkSession. Dismissing a ready sheet leaves the transport connected.
@MainActor
public struct GameCenterMatchmakingView: View {
    private let multiplayer: GameCenterMultiplayer
    private let request: GameCenterMatchRequest
    @State private var actionError: String?
    @Environment(\.dismiss) private var dismiss

    public init(multiplayer: GameCenterMultiplayer, request: GameCenterMatchRequest = .init()) {
        self.multiplayer = multiplayer
        self.request = request
    }

    public var body: some View {
        ZStack {
            #if !os(watchOS)
            if let controller = multiplayer.matchmakingController,
               multiplayer.matchmakingState == .matchmaking {
                #if os(macOS)
                GameCenterMacMatchmakerView(controller: controller) {
                    multiplayer.matchmakingPresentationFailed(controller)
                }
                .id(ObjectIdentifier(controller))
                #else
                GameCenterControllerView(controller: controller)
                    .id(ObjectIdentifier(controller))
                #endif
            } else {
                matchmakingContent
            }
            #else
            matchmakingContent
            #endif
        }
        .gameCenterErrorAlert($actionError)
        .onChange(of: multiplayer.matchmakingState, initial: true) { _, state in
            if case .failed(let message) = state { actionError = message }
        }
        .onDisappear { multiplayer.cancelMatchmaking() }
    }

    private var matchmakingContent: some View {
        VStack(spacing: 16) {
            Text("Game Center Multiplayer").font(.headline)
            switch multiplayer.matchmakingState {
            case .idle, .failed:
                if multiplayer.hasPendingInvite {
                    Text("Invitation from \(multiplayer.pendingInviterName ?? "a player")")
                    Button("Accept Invitation") { perform { try multiplayer.acceptPendingInvite() } }
                    Button("Decline Invitation") { multiplayer.declinePendingInvite() }
                }
                Button(GameCenterCapabilities.current.supportsRealTimeMatches ? "Find Match" : "Real-time unavailable on watchOS") {
                    perform { try multiplayer.findMatch(request) }
                }
                    .disabled(!GameCenterCapabilities.current.supportsRealTimeMatches || multiplayer.authenticationState != .authenticated)
                if multiplayer.authenticationState != .authenticated { Text("Sign in to Game Center first.") }
            case .matchmaking:
                ProgressView("Finding players…")
            case .waitingForPlayers:
                ProgressView("Waiting for all players to connect…")
            case .ready:
                Text("Match ready")
                Button("Done") { dismiss() }
            }
            if multiplayer.matchmakingState != .ready {
                Button("Cancel", role: .cancel) {
                    multiplayer.cancelMatchmaking()
                    dismiss()
                }
            }
        }
        .padding()
        .multilineTextAlignment(.center)
    }

    private func perform(_ action: () throws -> Void) {
        actionError = nil
        do { try action() } catch { actionError = error.localizedDescription }
    }
}

#if os(iOS) || os(tvOS) || os(visionOS)
import UIKit

private struct GameCenterControllerView: UIViewControllerRepresentable {
    let controller: UIViewController
    func makeUIViewController(context: Context) -> UIViewController { controller }
    func updateUIViewController(_ uiViewController: UIViewController, context: Context) {}
}
#elseif os(macOS)
import AppKit

private struct GameCenterControllerView: NSViewControllerRepresentable {
    let controller: NSViewController
    func makeNSViewController(context: Context) -> NSViewController { controller }
    func updateNSViewController(_ nsViewController: NSViewController, context: Context) {}
}

/// GameKit requires GKDialogController to present matchmaking on macOS. The
/// hosting view supplies its own window, never an unrelated application's key
/// window, and dismisses only the dialog instance that it created.
private struct GameCenterMacMatchmakerView: NSViewControllerRepresentable {
    let controller: GKMatchmakerViewController
    let onFailure: @MainActor () -> Void

    func makeNSViewController(context: Context) -> GameCenterMacMatchmakerHost {
        GameCenterMacMatchmakerHost(controller: controller, onFailure: onFailure)
    }

    func updateNSViewController(_ nsViewController: GameCenterMacMatchmakerHost, context: Context) {}

    static func dismantleNSViewController(_ nsViewController: GameCenterMacMatchmakerHost, coordinator: ()) {
        nsViewController.dismissDialog()
    }
}

private final class GameCenterMacMatchmakerHost: NSViewController {
    private let controller: GKMatchmakerViewController
    private let onFailure: @MainActor () -> Void
    private let dialog = GKDialogController()
    private var presented = false

    init(controller: GKMatchmakerViewController, onFailure: @escaping @MainActor () -> Void) {
        self.controller = controller
        self.onFailure = onFailure
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { nil }

    override func loadView() {
        view = NSView(frame: NSRect(x: 0, y: 0, width: 440, height: 320))
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        guard !presented else { return }
        dialog.parentWindow = view.window
        presented = dialog.present(controller)
        if !presented {
            // Avoid mutating observable view state during an AppKit callback.
            let onFailure = onFailure
            DispatchQueue.main.async { onFailure() }
        }
    }

    func dismissDialog() {
        guard presented else { return }
        presented = false
        dialog.dismiss(self)
    }

    override func viewWillDisappear() {
        dismissDialog()
        super.viewWillDisappear()
    }
}
#endif

/// Operation failures are alerts on the current screen, never error sheets.
extension View {
    func gameCenterErrorAlert(_ message: Binding<String?>) -> some View {
        alert("Game Center", isPresented: Binding(get: { message.wrappedValue != nil }, set: {
            if !$0 { message.wrappedValue = nil }
        })) {
            Button("OK", role: .cancel) { message.wrappedValue = nil }
        } message: { Text(message.wrappedValue ?? "") }
    }
}
