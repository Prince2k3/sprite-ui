@_spi(Backend) import ECSCore
import Foundation

struct EntityCollectionPresentationPolicy: Equatable {
    let configuration: EntityCollectionComponent?
    let size: SIMD2<Float>?
    let axes: ScrollAxes?
    let scrollEnabled: Bool
    let revealsFocus: Bool
    init(configuration: EntityCollectionComponent?, scroll: ScrollContainerComponent?) {
        self.configuration = configuration; size = scroll?.size; axes = scroll?.axes
        scrollEnabled = scroll?.isEnabled == true; revealsFocus = scroll?.scrollsToFocusedEntity == true
    }
}

@MainActor protocol EntityCollectionSource: AnyObject {
    var container: Entity { get }
    func allowsFocus(for cell: Entity) -> Bool
    func synchronizeAutomatically()
    func navigationTarget(from entity: Entity, direction: EntityFocusDirection, wraps: Bool) -> EntityCollectionNavigationTarget?
    func targetIsCurrent(index: Int, revision: UInt64, policy: EntityCollectionPresentationPolicy) -> Bool
    func canReveal(index: Int, revision: UInt64, policy: EntityCollectionPresentationPolicy) -> Bool
    func realizedEntity(at index: Int) -> Entity?
    func reveal(index: Int, revision: UInt64, policy: EntityCollectionPresentationPolicy) throws -> Entity?
}

@MainActor struct EntityCollectionStorage: Component {
    weak var source: (any EntityCollectionSource)?
    func cloned() -> Self? { nil }
}

@MainActor final class WeakEntityCollectionSource {
    weak var source: (any EntityCollectionSource)?
    init(_ source: any EntityCollectionSource) { self.source = source }
}

/// A revision-checked logical destination used by native focus adapters.
@_spi(Backend) @MainActor public struct EntityCollectionNavigationTarget: Equatable {
    private weak var source: (any EntityCollectionSource)?
    private let collectionID: UUID
    private let revision: UInt64
    private let index: Int
    private let policy: EntityCollectionPresentationPolicy
    init(source: any EntityCollectionSource, collectionID: UUID, revision: UInt64, index: Int, policy: EntityCollectionPresentationPolicy) {
        self.source = source; self.collectionID = collectionID; self.revision = revision; self.index = index; self.policy = policy
    }
    /// The owning collection, if it is still retained by the application.
    public var container: Entity? { source?.container }
    /// The existing cell, without allocating or scrolling.
    public var realizedEntity: Entity? { isCurrent ? source?.realizedEntity(at: index) : nil }
    /// Whether dataset, ownership, and presentation policy still match.
    public var isCurrent: Bool { source?.targetIsCurrent(index: index, revision: revision, policy: policy) == true }
    /// Whether focus may scroll to this destination under the current axis policy.
    public var canReveal: Bool { source?.canReveal(index: index, revision: revision, policy: policy) == true }
    /// Reveals and realizes the logical destination, revalidating before use.
    public func reveal() throws -> Entity? { try source?.reveal(index: index, revision: revision, policy: policy) }
    public nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        MainActor.assumeIsolated {
            lhs.collectionID == rhs.collectionID && lhs.revision == rhs.revision && lhs.index == rhs.index && lhs.policy == rhs.policy
        }
    }
}

extension SpriteRenderer {
    func updateCollectionMembership(_ entity: Entity) {
        if let source = entity.components[EntityCollectionStorage.self]?.source {
            collectionSources[entity.id] = WeakEntityCollectionSource(source)
        } else { collectionSources[entity.id] = nil }
    }
    func updateEntityCollections() {
        guard !updatingCollections else { return }
        updatingCollections = true; defer { updatingCollections = false }
        for (id, box) in collectionSources.sorted(by: { $0.key < $1.key }) {
            guard let source = box.source, source.container.world === world else { collectionSources[id] = nil; continue }
            source.synchronizeAutomatically()
        }
    }
    /// Finds a logical collection neighbor without allocating or scrolling.
    @_spi(Backend) public func collectionNavigationTarget(from entity: Entity, direction: EntityFocusDirection,
                                                          wraps: Bool = false) -> EntityCollectionNavigationTarget? {
        guard entity.world === world else { return nil }
        var current: Entity? = entity
        while let item = current {
            if let source = item.components[EntityCollectionStorage.self]?.source {
                return source.navigationTarget(from: entity, direction: direction, wraps: wraps)
            }
            current = item.parent
        }
        return nil
    }
}
