# Add scores, achievements, and turns to a game

A player finishes an arena with 120 points. You want to record progress toward an achievement, show a score table, and perhaps let a friend take the next turn. Start with local versions of these actions so the game flow is clear before adding sign-in and native screens.

## Share services across your SwiftUI screens

``SpriteUI/GameCenterServices`` groups the Game Center features behind one retained object. Store it on a stable parent and install `.gameCenter(services)` once there. Descendants can read it from the environment and ask that shared host to present a screen.

This menu uses `.preview()`, so it needs no Apple account. The button demonstrates how a child view opens achievements without owning another services object.

```swift
import SpriteUI
import SwiftUI

@MainActor
struct BasicServicesMenu: View {
    @State private var services = GameCenterServices.preview()

    var body: some View {
        VStack(spacing: 16) {
            GameCenterServicesView(services: services)
            ServiceShortcuts()
        }
        .padding()
        .gameCenter(services)
    }
}

@MainActor
private struct ServiceShortcuts: View {
    @Environment(\.gameCenterServices) private var services

    var body: some View {
        Button("Show achievements") { services?.present(.achievements) }
    }
}
```

For live use, construct `GameCenterServices(mode: .live)`. Showing a view or installing the modifier does not sign in or find a match. A player action opens `.signIn`, `.achievements`, `.leaderboards`, `.leaderboard(identifier)`, `.turnBased`, or `.matchmaking`; an account-dependent live destination first checks the Game Center account without presenting a sign-in sheet. If GameKit requires sign-in, an alert asks the player to sign in to Game Center in Settings, then return and try again. Already signed-in players continue to the native destination.

The modifier shuts down services when its parent disappears. Keep that parent above menu-to-game transitions. `dismiss()` closes presentation while retaining a ready real-time match; `disconnect()` ends that match and its replication session. `shutdown()` also retires pending work and listeners, without signing the person out of their system account.

## Record progress and show the score

Achievements measure progress from 0 through 100 percent. Load existing progress before reporting when you need to avoid repeating a completion. Known progress only increases. Since 0.5.2, `load()` also loads localized achievement titles and visible configured achievements with zero progress. Hidden achievements remain undisclosed until progress is recorded. `GameCenterAchievement.title` is optional; custom UI can fall back to `identifier`.

Leaderboard scores are separate reports. Submit the round result, then load entries to refresh the display. Here, the preview keeps 120 as the best score after a later 80-point result.

```swift
import SpriteUI

@MainActor
func recordPracticeResult(using services: GameCenterServices) async throws -> GameCenterLeaderboardResults {
    _ = try await services.achievements.load()
    try await services.achievements.report(progress: 25, for: "first-steps")
    try await services.leaderboards.submit(score: 120, to: "practice-score")
    try await services.leaderboards.submit(score: 80, to: "practice-score")
    return try await services.leaderboards.entries(for: "practice-score", range: 1...10)
}
```

Replace `first-steps` and `practice-score` with configured identifiers for live use. Call the helper from an app task and show any error. Preview data lasts only as long as the service instance; its rank 1 is a local result, not a comparison with other players. Live ordering and score formatting come from the leaderboard configuration. Entry ranges are one-based and allow at most 100 results per request.

## Choose supported screens on Apple Watch and Apple TV

New in 0.5.2, `GameCenterCapabilities.current` and `services.capabilities` describe API support for the current platform, OS, and runtime. They do not check authentication, signing, network connectivity, or server configuration. Preview services expose the same native capability values, while their local data remains usable without accounts.

| Capability | watchOS | tvOS | iOS, iPadOS, Mac Catalyst, macOS, visionOS |
| --- | --- | --- | --- |
| `supportsAuthentication` | Yes, controller-free handler | Yes | Yes |
| `supportsAchievementProgress` | Yes | Yes | Yes |
| `supportsLeaderboards` | Yes | Yes | Yes |
| `supportsTurnBasedData` | Yes | Yes | Yes |
| `supportsNativeTurnBasedMatchmaker` | No | Yes | Yes |
| `supportsRealTimeMatches` | No | Yes | Yes |
| `supportsNativeDashboard` | No | Yes | Yes |
| `supportsActivities` | No | 26+ | 26+ |
| `supportsChallenges` (metadata and reports) | 26+ | 26+ | 26+ |
| `supportsNativeSocialDashboard` (activity/challenge presentation) | No | No | 26+ except visionOS |

watchOS supports achievement and leaderboard data APIs, but Apple provides no
[native Game Center dashboard on the watch](https://developer.apple.com/design/human-interface-guidelines/game-center).
Live `.achievements`, `.leaderboards`,
and `.leaderboard(identifier)` presentation requests report
`lastError == .unavailable` without opening a replacement screen. Apps can use the
data APIs in their own UI. Apple also provides no native turn-based matchmaker
on watchOS: live `.turnBased` requests report `.unavailable`, while the
`turnBased` data service can still find, load, and submit turns from an app's own
interface. Explicit local previews retain their scrollable match list. The
real-time button is disabled because the SDK excludes `GKMatch`.

Live tvOS keeps its account check, native achievement/leaderboard dashboard, and real-time matchmaking path. Native activity/challenge dashboard actions are unavailable on tvOS, visionOS, and watchOS even where their metadata APIs are supported. The built-in social views disable those native presentation actions in live mode.

Simulators use the same native dashboard routes as their device platform.
SpriteUI does not substitute a custom dashboard based on Simulator detection.
Native dashboard requests trigger GameKit from the app's existing window, using
an invisible anchor with no intermediate SwiftUI sheet. Account checks also
avoid sheets: players who need to sign in receive Settings guidance in an alert. Setup,
preview, and other SpriteUI service screens keep their own sheets. Live
turn-based matchmaking also presents directly from the existing window.
Authentication, entitlements, configured Game Center resources, and the runtime's
GameKit services still need to work. If a native trigger completes without ever
presenting the dashboard, the request reports `lastError == .unavailable`.
A trigger callback while the dashboard is visible does not dismiss its host;
SpriteUI observes GameKit's presentation state and waits for dismissal.

The `SpriteUIGameCenterSimulatorTests` scheme in `Examples/PlatformSupport`
exercises runtime routing and injected service backends on an iOS Simulator
without signing in. Signed-account data and physical dashboard checks remain
separate from these regression tests.

Explicit preview mode uses SwiftUI data screens on **every platform**, including
Apple TV and watchOS. These are account-free preview tools, not replacements for
the live dashboard. Seed the retained instance before opening its menu:

```swift
import SpriteUIGameCenter

@MainActor
func makeProgressPreview() async throws -> GameCenterServices {
    let services = GameCenterServices.preview()
    try await services.achievements.report(progress: 50, for: "sample.starter")
    try await services.leaderboards.submit(score: 120, to: "sample.score")
    services.present(.leaderboards)
    return services
}
```

`leaderboards.loadCatalog()` discovers configured classic and recurring leaderboards through GameKit's native catalog, without requiring identifiers from the app. It returns `[GameCenterLeaderboardDefinition]`; each value contains `identifier`, optional localized `title`, optional `groupIdentifier`, and `isRecurring`. `leaderboards.catalog` holds the last successfully loaded catalog. Preview discovery lists only identifiers submitted to that service instance and never calls Apple. An empty preview therefore has an empty catalog.

Catalog loading shares the leaderboard service's existing single-operation, identity, and cancellation boundary. Account changes or shutdown retire pending results and clear cached catalog metadata; a late callback cannot replace a newer result. Serialize catalog, entry, and submission operations on a given instance. Native leaderboard configuration, ordering, and localization follow [Apple's leaderboard APIs](https://developer.apple.com/documentation/gamekit/encourage-progress-and-competition-with-leaderboards).

## Let players choose a turn-based match

With a live service, `services.present(.turnBased)` opens Apple's native
[turn-based matchmaker](https://developer.apple.com/documentation/gamekit/gkturnbasedmatchmakerviewcontroller).
Players can invite friends, find opponents, or reopen an existing game. SpriteUI
presents that controller from the window hosting `.gameCenter(services)`, without
an intermediate SwiftUI sheet or a custom live match list. On macOS, it uses
GameKit's dialog controller attached to that window.

To choose player counts or a matchmaking group, call the throwing helper from
your menu action and display any error:

```swift
import SpriteUIGameCenter

@MainActor
func openTurnBasedGames(using services: GameCenterServices) throws {
    try services.presentTurnBasedMatchmaking(
        GameCenterMatchRequest(minPlayers: 2, maxPlayers: 2, playerGroup: 1)
    )
}
```

Sign-in happens first when needed, keeping the requested player counts and group.
Native matchmaking works in Debug and Release builds, including Simulator and
Xcode-launched device builds. `.live` selects Apple's APIs; it does not mean a
Release build or production Game Center environment. Signing, configuration,
and the active GameKit environment still apply.

SpriteUI waits for an existing UIKit presentation or dismissal to finish before
opening the matchmaker. A presentation failure appears as a Game Center alert,
without opening a replacement error sheet. The error remains available through
`services.lastError` until acknowledged; `dismissError()` clears it without
ending a match or disconnecting a session. Authentication never opens a SpriteUI
sign-in sheet or presents GameKit's login controller. When sign-in is required,
the alert asks the player to use Game Center in Settings. Retrying checks the
account again; callbacks from a failed or cancelled attempt cannot complete
the retry. A stalled account check times out rather than leaving the menu waiting
indefinitely. The built-in activity, challenge, progress, party, and matchmaking
menus also show operation errors as alerts on their current screen.

Ordinary saves, turn updates, and match endings refresh the inbox without
selecting another game or closing an open browser. Native selections use the
matchmaker's explicit selection callback or GameKit activation and presentation
lifecycle signals. Cancelling a read keeps the current cached match and listener;
changing accounts or shutting down still clears the previous account's state.

When a player chooses Forfeit in the native browser, SpriteUI reloads the match
and submits the quit through its normal revision and account checks. It preserves
the saved bytes and orders eligible next participants by slot, wrapping after the
local participant. If nobody else can continue, it ends the match with the local
participant marked as quit and preserves the other outcomes. Applications that
need a different next-player rule can offer their own control and call
`turnBased.forfeit(_:nextParticipantSlots:)` with the desired order. No quit is
submitted merely by closing the browser.

When GameKit activates a match, SpriteUI loads its current data into
`services.turnBased.selectedMatch`, then dismisses the native matchmaker. Observe
that value to open your game's turn interface. Cancelling the browser leaves
your current game alone; presentation and loading failures reach `lastError`.
Installing the host by itself never opens the browser or starts matchmaking.

Simulators use the same native interface as their device platform. A signed-in
account and configured multiplayer compatibility are still required. Native
matchmaking UI is available on iOS, iPadOS, Mac Catalyst, macOS, tvOS, and visionOS;
watchOS retains the turn-based data APIs. `.preview()` deliberately uses the local
match list instead, without contacting Game Center.

## Pass a small game state to the next player

A turn-based game needs enough saved data for the next player to continue. Define a narrow `Codable` value and give its format a positive version number. A newly created match has empty data, so save its initial state before trying to decode it.

`save` keeps the current turn. `endTurn` saves and names the next participant slots in fallback order. `finish` records a terminal outcome for every slot. Participant slots are positions in the match, including legal pending slots; they are not player IDs.

This example gives two local identities the same ``SpriteUI/InMemoryTurnBasedStore``. The first saves and passes, the second reloads and reads the total, then finishes the cooperative round as a tie.

```swift
import SpriteUI

struct PracticeTurn: Codable {
    var total: Int
}

@MainActor
func exerciseLocalTurns() async throws -> PracticeTurn {
    let a = NetworkPeer(id: .init(rawValue: "preview-a"), displayName: "Player A")
    let b = NetworkPeer(id: .init(rawValue: "preview-b"), displayName: "Player B")
    let store = InMemoryTurnBasedStore()
    let first = GameCenterTurnBasedMatches(mode: .preview(player: a), previewStore: store)
    let second = GameCenterTurnBasedMatches(mode: .preview(player: b), previewStore: store)
    let id = try store.createMatch(participants: [a, b])
    let fresh = try await first.load(id: id)
    let saved = try await first.save(PracticeTurn(total: 1), in: fresh, version: 1)
    _ = try await first.endTurn(PracticeTurn(total: 1), in: saved,
        nextParticipantSlots: [1], version: 1)
    let received = try await second.load(id: id)
    let value = try second.state(of: received, as: PracticeTurn.self, version: 1)
    guard value.total >= 0 else { throw GameCenterServiceError.invalidData }
    _ = try await second.finish(value, in: received, outcomes: [0: .tied, 1: .tied], version: 1)
    return value
}
```

Reload before submitting, use `localCanAct` to enable controls, and validate decoded values against the game rules. Preserve outcomes that are already terminal. When forfeiting in turn, supply the next slots; forfeiting out of turn preserves the payload.

The shared store makes this exercise possible without accounts. Separate preview facades otherwise have separate stores, and preview matchmaking leaves opponent slots pending. Live [turn-based matches](https://developer.apple.com/documentation/gamekit/starting-turn-based-matches-and-passing-turns-between-players) persist application data between players; they do not run an ECS simulation or restore a `WorldSnapshot`.

## Connect a world when players act together

For a real-time game, supply the world and replication schema as well as a match request. `connect` checks the account and drives matchmaking, waits for the complete roster, and attaches a session. Retain the world while this is pending because the services hold it weakly.

If you already have a ready match, `startSession` attaches it directly. These helpers show the two entry points.

```swift
import SpriteUI

@MainActor
func requestNativeMatch(services: GameCenterServices, world: World,
                        schema: NetworkReplicationSchema) throws {
    try services.connect(in: world, schema: schema, request: GameCenterMatchRequest())
}

@MainActor
func attachReadyNativeMatch(services: GameCenterServices, world: World,
                            schema: NetworkReplicationSchema) throws -> NetworkSession {
    try services.startSession(in: world, schema: schema)
}
```

The built-in Real-time match button only finds a match: it has no world or schema to attach. Preview services reject the native `connect` path; use `InMemoryNetwork` for local replication. Read <doc:game-center-sessions-and-replication> before choosing the shared state and host rules.

## Handle a failed report or stale turn

Direct service calls throw ``SpriteUI/GameCenterServiceError``. Catch those errors in the task that made the call. The facade's `lastError` covers its presentation and connection flow, rather than collecting every direct operation's failure.

Serialize operations on each service and reload after account changes or a stale turn. Turn revisions detect changes seen during the native preflight reload, but GameKit provides no atomic compare-and-swap guarantee against another device writing afterward.

Cancellation retires local work; a server write may already have completed. Reload before deciding to retry. Achievement, score, and turn updates are separate operations, with no shared transaction or automatic retry queue.

## Native setup and remaining checks

Enable Game Center in the consuming target, link GameKit, and use matching bundle ID, signing, and provisioning. Sandboxed macOS apps need incoming and outgoing networking. Configure achievements, leaderboards, app-version enablement, and [multiplayer compatibility](https://developer.apple.com/help/app-store-connect/configure-game-center/add-multiplayer-compatibility) in App Store Connect. Apple's [configuration guide](https://developer.apple.com/documentation/gamekit/initializing-and-configuring-game-center) also describes Xcode's local testing on supported physical devices. Activities require OS 26+ and are unavailable on watchOS. Challenge metadata and reports require OS 26+, including watchOS; native social presentation is limited to iOS, iPadOS, Mac Catalyst, and macOS 26+.

The repository's setup checker can inspect a built app:

```sh
python3 Tools/check-game-center-setup.py /path/to/MyGame.app --bundle-id com.example.MyGame --json
```

It checks local metadata and entitlements, not remote configuration or live behavior. Signing templates and App Store Connect setup commands are documented in `Tools/game-center-connect.md`; creating draft challenge metadata does not grant Apple's required approval.

Signed two-account/two-device verification remains **pending**. Check sign-in cancellation and account changes, report/reload scores and achievements, pass and reopen a turn on the other account, confirm persistence after relaunch, then connect and disconnect a real-time world. Previews and compilation cannot establish those results.

Continue with <doc:quests-and-leagues> to turn gameplay into lasting goals, or <doc:game-center-activities-and-challenges> to let an invitation lead into a round.
