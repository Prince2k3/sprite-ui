@_spi(Backend) import ECSCore
import Foundation

/// A rejected collection operation. Duplicate IDs leave the dataset unchanged;
/// realization failures park cells while retaining the newly applied dataset.
public enum EntityCollectionError: Error, Equatable, Sendable {
    /// IDs must be unique within one collection.
    case duplicateItemID
    /// The layout, viewport, overscan, or capacity is invalid.
    case invalidConfiguration
    /// The visible window and its buffer exceed the configured pool capacity.
    case insufficientCapacity
    /// A callback attempted another operation on the same collection.
    case reentrantOperation
    /// The collection no longer belongs to its original scene.
    case notInScene
    /// A callback changed the collection's ownership or presentation policy.
    case changedDuringUpdate
}

/// An immutable item binding for validating work retained beyond an input callback.
///
/// Capture this value before starting asynchronous work. Call
/// ``EntityCollection/isCurrent(_:)`` before applying its result to a reused cell.
public struct EntityCollectionBinding<ItemID: Hashable & Sendable>: Hashable, Sendable {
    /// The application's stable item identifier.
    public let itemID: ItemID
    /// The physical cell instance used for this binding.
    public let entityID: Entity.ID
    /// A new generation is assigned whenever a cell is configured again.
    public let generation: UInt64
    /// The collection that issued the binding.
    public let collectionID: UUID
}

/// A data-driven collection that realizes only its visible cells and a small buffer.
///
/// Keep this controller alive while using its ``container``. The container is
/// attached to `scene` automatically, like an ``EntityPool``. Call ``removeAll()``
/// before discarding a controller whose cells should leave the scene. Set its
/// `EntityCollectionComponent` to change layout and its `ScrollContainerComponent`
/// to resize or scroll. Do not add `EntityLayoutComponent`: the collection owns
/// cell placement. Cells have uniform explicit sizes; no dynamic measurement is used.
///
/// Configuration runs while the cell is disabled. Replace all item-dependent
/// components there; pooled cells can contain a previous item's values. Root
/// input settings are reset from the prefab before configuration. Playback and
/// native input capture are cancelled before a cell receives another binding.
/// Store durable game data outside the cells and save that data with the item IDs.
/// Runtime collection controllers and physical leases are not snapshot data.
@MainActor
public final class EntityCollection<ItemID: Hashable & Sendable>: EntityCollectionSource {
    /// Configures a disabled cell for one stable item ID.
    public typealias Configure = @MainActor (Entity, ItemID) throws -> Void
    /// The scrolling parent, automatically attached to the scene.
    public var container: Entity { pool.container }
    /// Stable identifiers in the collection's reading order.
    public private(set) var itemIDs: [ItemID] = []
    /// The logical dataset size, independent of allocated entities.
    public var itemCount: Int { itemIDs.count }
    /// The maximum number of allocated cell roots, including idle leases.
    public var capacity: Int { pool.capacity }
    /// The number of live realized cells. Complexity: O(realized cells).
    public var realizedCount: Int { cells.values.filter { owns($0.entity) && $0.entity.isActive }.count }
    /// The pool's allocated cell count. Complexity: O(pool capacity).
    public var pooledCount: Int { pool.totalCount }
    /// Realized IDs in reading order. Complexity: O(realized cells × log(realized cells)).
    public var realizedItemIDs: [ItemID] {
        cells.filter { owns($0.value.entity) && $0.value.entity.isActive }
            .keys.sorted { (indices[$0] ?? 0) < (indices[$1] ?? 0) }
    }
    /// The latest automatic realization failure; a successful update clears it.
    /// Configuration failures park cells disabled until data/policy changes or
    /// the application explicitly calls ``update()`` or ``reload(_:)``.
    public private(set) var lastError: (any Error)?

    let collectionID = UUID()
    private let pool: EntityPool
    private weak var scene: World?
    private let configure: Configure
    private let isFocusable: @MainActor (ItemID) -> Bool
    private let prefabInput: InputTargetComponent?
    private var indices: [ItemID: Int] = [:]
    private var focusability: [Bool] = []
    private struct Cell {
        let entity: Entity
        let binding: EntityCollectionBinding<ItemID>
        let userFocusEnabled: Bool
    }
    private var cells: [ItemID: Cell] = [:]
    private var cellIDs: [Entity.ID: ItemID] = [:]
    private var generation: UInt64 = 0
    private var dataRevision: UInt64 = 0
    private var navigationRevision: UInt64?
    private var navigationArrangement: EntityLayoutComponent.Arrangement?
    private var focusOrder: [Int] = []
    private var focusRows: [Int: [Int]] = [:]
    private var focusColumns: [Int: [Int]] = [:]
    private var operating = false
    private var lastSignature: Signature?
    private var blockedSignature: Signature?
    private var lastLayout: EntityCollectionLayout?
    private var lastOffset = SIMD2<Float>.zero
    private var lastViewport = SIMD2<Float>.zero
    private var focusedItemID: ItemID?
    private weak var focusedInputEntity: Entity?
    private var focusSubscription: EventSubscription?
    private struct Signature: Equatable {
        let revision: UInt64
        let configuration: EntityCollectionComponent?
        let scroll: ScrollContainerComponent?
        let active: Bool
        let hasCompetingLayout: Bool
    }

    /// Creates a bounded pool for uniform cells. `isFocusable` describes logical
    /// navigation before a cell exists; also set input eligibility in `configure`.
    /// The release hook can cancel application-owned tasks or subscriptions.
    public init(prefab: PrefabResource, scene: World, viewportSize: SIMD2<Float>,
                configuration: EntityCollectionComponent = .init(), capacity: Int = 128,
                isFocusable: @escaping @MainActor (ItemID) -> Bool = { _ in true },
                onRelease: EntityPool.Reset? = nil, configure: @escaping Configure) throws {
        guard configuration.layout.contentSize(itemCount: 0) != nil, configuration.overscan >= 0,
              viewportSize.x.isFinite, viewportSize.y.isFinite, viewportSize.x >= 0, viewportSize.y >= 0,
              capacity > 0 else { throw EntityCollectionError.invalidConfiguration }
        self.scene = scene; self.configure = configure; self.isFocusable = isFocusable
        let template = prefab.instantiate()
        prefabInput = template.components[InputTargetComponent.self]
        pool = try EntityPool(prefab: prefab, scene: scene, capacity: capacity, onRelease: onRelease)
        container.name = "entity-collection"
        container.components.set(configuration)
        let axes: ScrollAxes = configuration.layout.arrangement == .row ? .horizontal : .vertical
        container.components.set(ScrollContainerComponent(size: viewportSize, contentSize: .zero, axes: axes))
        container.components.set(EntityCollectionStorage(source: self))
        focusSubscription = scene.subscribe(to: InputEvents.FocusChanged.self) { [weak self] event in
            guard let self else { return }
            if event.isFocused {
                focusedItemID = itemID(for: event.entity)
                focusedInputEntity = focusedItemID == nil ? nil : event.entity
            } else if focusedInputEntity === event.entity {
                focusedItemID = nil; focusedInputEntity = nil
            }
        }
    }

    /// Replaces the reading order, preserving surviving cell identities and the
    /// first visible item's local offset. A surviving focused item takes priority
    /// if moving it would otherwise place it outside the viewport.
    ///
    /// Duplicate IDs reject the update before mutation. Configuration errors
    /// leave the new logical dataset installed but park all cells disabled.
    /// - Complexity: O(item count + realized cells).
    public func apply(_ itemIDs: [ItemID], preservingScrollPosition: Bool = true) throws {
        try begin(); defer { operating = false }
        var next: [ItemID: Int] = [:]
        for (index, id) in itemIDs.enumerated() {
            guard next.updateValue(index, forKey: id) == nil else { throw EntityCollectionError.duplicateItemID }
        }
        guard let configuration = container.components[EntityCollectionComponent.self],
              configuration.layout.contentSize(itemCount: itemIDs.count) != nil else { throw EntityCollectionError.invalidConfiguration }
        let anchor = preservingScrollPosition ? currentAnchor() : nil
        let previousIDs = self.itemIDs
        self.itemIDs = itemIDs; indices = next
        focusability = itemIDs.map(isFocusable)
        if let focusedItemID, next[focusedItemID].map({ !focusability[$0] }) ?? true {
            self.focusedItemID = nil; focusedInputEntity = nil
        }
        dataRevision &+= 1; blockedSignature = nil
        if let anchor {
            let survivor = next[anchor.id] != nil ? anchor.id
                : previousIDs.dropFirst(anchor.index).first(where: { next[$0] != nil })
                    ?? previousIDs.prefix(anchor.index).reversed().first(where: { next[$0] != nil })
            if let survivor, let index = next[survivor],
               let origin = configuration.layout.itemOrigin(at: index, itemCount: itemIDs.count) {
                container.components[ScrollContainerComponent.self]?.offset = origin + anchor.delta
            }
        }
        try performUpdate(revealFocused: preservingScrollPosition, preserveLayoutAnchor: false)
        (scene?.observer as? SpriteRenderer)?.flush()
    }

    /// Reconfigures selected IDs, assigning new binding generations. Durable
    /// item data stays in the application. Unknown IDs are ignored.
    public func reload(_ itemIDs: [ItemID]) throws {
        try begin(); defer { operating = false }
        dataRevision &+= 1; blockedSignature = nil; lastSignature = nil
        do {
            let ids = Set(itemIDs)
            for id in ids {
                if let index = indices[id] { focusability[index] = isFocusable(id) }
                if let cell = cells.removeValue(forKey: id) {
                    cellIDs[cell.entity.id] = nil
                    if owns(cell.entity) { _ = try pool.release(cell.entity) }
                }
            }
            if let focusedItemID, indices[focusedItemID].map({ !focusability[$0] }) ?? true {
                self.focusedItemID = nil; focusedInputEntity = nil
            }
            try performUpdate(revealFocused: true)
        } catch {
            parkCells(); lastError = error; blockedSignature = signature
            throw error
        }
        (scene?.observer as? SpriteRenderer)?.flush()
    }

    /// Applies viewport or configuration changes immediately, retrying a failed
    /// configuration callback. Ordinary renderer flushes update automatically.
    public func update() throws {
        try begin(); defer { operating = false }
        blockedSignature = nil
        try performUpdate()
        (scene?.observer as? SpriteRenderer)?.flush()
    }

    /// Returns a currently realized cell without allocating or scrolling.
    public func entity(for itemID: ItemID) -> Entity? {
        guard let cell = cells[itemID], owns(cell.entity), cell.entity.isActive else { return nil }
        return cell.entity
    }

    /// Returns the current item ID for a cell or one of its descendants.
    /// - Complexity: O(entity hierarchy depth).
    public func itemID(for entity: Entity) -> ItemID? { binding(for: entity)?.itemID }

    /// Returns an immutable binding token for a realized cell or descendant.
    /// - Complexity: O(entity hierarchy depth).
    public func binding(for entity: Entity) -> EntityCollectionBinding<ItemID>? {
        var current: Entity? = entity
        while let item = current, item !== container {
            if let id = cellIDs[item.id], let cell = cells[id], cell.entity === item,
               owns(item), item.isActive { return cell.binding }
            current = item.parent
        }
        return nil
    }

    /// Whether a retained binding still identifies the same active cell use.
    public func isCurrent(_ binding: EntityCollectionBinding<ItemID>) -> Bool {
        guard binding.collectionID == collectionID, let cell = cells[binding.itemID], cell.binding == binding else { return false }
        return owns(cell.entity) && cell.entity.isActive
    }

    /// Minimally scrolls to an item and realizes its visible window. Returns nil
    /// for an unknown ID or a viewport whose enabled axes cannot reveal it.
    public func reveal(_ itemID: ItemID) throws -> Entity? {
        try begin(); defer { operating = false }
        guard let index = indices[itemID] else { return nil }
        try adjustOffset(to: index)
        blockedSignature = nil
        try performUpdate()
        (scene?.observer as? SpriteRenderer)?.flush()
        return entity(for: itemID)
    }

    /// Removes all logical items and allocated cells. The empty container stays
    /// attached and this controller can be used again.
    public func removeAll() throws {
        try begin(); defer { operating = false }
        do {
            for cell in pool.leasedEntities where owns(cell) { _ = try pool.release(cell) }
            try pool.removeAll()
        } catch {
            parkCells(); lastError = error; lastSignature = nil; blockedSignature = signature
            throw error
        }
        itemIDs = []; indices = [:]; focusability = []; cells = [:]; cellIDs = [:]
        dataRevision &+= 1; navigationRevision = nil; focusOrder = []; focusRows = [:]; focusColumns = [:]
        lastSignature = nil; blockedSignature = nil; lastError = nil
        focusedItemID = nil; focusedInputEntity = nil
        container.components[ScrollContainerComponent.self]?.contentSize = .zero
        container.components[ScrollContainerComponent.self]?.offset = .zero
        (scene?.observer as? SpriteRenderer)?.flush()
    }

    private func begin() throws {
        guard !operating else { throw EntityCollectionError.reentrantOperation }
        guard isAttached else { throw EntityCollectionError.notInScene }
        operating = true
    }
    private var isAttached: Bool {
        scene != nil && container.world === scene && container.components[EntityCollectionStorage.self]?.source === self
    }
    private func owns(_ entity: Entity) -> Bool { isAttached && entity.world === scene && entity.parent === container }
    private var signature: Signature {
        Signature(revision: dataRevision, configuration: container.components[EntityCollectionComponent.self],
                  scroll: container.components[ScrollContainerComponent.self], active: container.isActive,
                  hasCompetingLayout: container.components.has(EntityLayoutComponent.self))
    }

    private func currentAnchor() -> (id: ItemID, index: Int, delta: SIMD2<Float>)? {
        guard lastSignature != nil, let layout = lastLayout,
              let first = layout.visibleIndices(itemCount: itemIDs.count, viewportSize: lastViewport,
                                                offset: lastOffset, overscan: 0, maximumCount: capacity)?.first,
              let origin = layout.itemOrigin(at: first, itemCount: itemIDs.count) else { return nil }
        return (itemIDs[first], first, lastOffset - origin)
    }

    private func adjustOffset(to index: Int) throws {
        guard let configuration = container.components[EntityCollectionComponent.self], configuration.isEnabled,
              var scroll = container.components[ScrollContainerComponent.self], scroll.isEnabled,
              let content = configuration.layout.contentSize(itemCount: itemIDs.count),
              let origin = configuration.layout.itemOrigin(at: index, itemCount: itemIDs.count) else { throw EntityCollectionError.invalidConfiguration }
        var proposed = scroll.offset
        for axis in 0..<2 {
            let end = origin[axis] + configuration.layout.itemSize[axis]
            if origin[axis] < proposed[axis] { proposed[axis] = origin[axis] }
            else if end > proposed[axis] + scroll.size[axis] { proposed[axis] = end - scroll.size[axis] }
        }
        scroll.offset = proposed
        scroll.offset = scroll.clampedOffset(contentSize: content)
        container.components.set(scroll)
    }

    private func parkCells() {
        let old = cells; cells = [:]; cellIDs = [:]
        for cell in old.values where owns(cell.entity) { _ = try? pool.release(cell.entity) }
    }

    private func performUpdate(revealFocused: Bool = false, preserveLayoutAnchor: Bool = true) throws {
        do { try realize(revealFocused: revealFocused, preserveLayoutAnchor: preserveLayoutAnchor); lastError = nil; lastSignature = signature; blockedSignature = nil }
        catch {
            parkCells(); lastError = error; lastSignature = nil; blockedSignature = signature
            throw error
        }
    }

    private func realize(revealFocused: Bool, preserveLayoutAnchor: Bool) throws {
        guard isAttached else { throw EntityCollectionError.notInScene }
        guard let configuration = container.components[EntityCollectionComponent.self], configuration.overscan >= 0,
              !container.components.has(EntityLayoutComponent.self),
              var scroll = container.components[ScrollContainerComponent.self],
              scroll.size.x.isFinite, scroll.size.y.isFinite, scroll.size.x >= 0, scroll.size.y >= 0,
              let content = configuration.layout.contentSize(itemCount: itemIDs.count) else { throw EntityCollectionError.invalidConfiguration }
        if preserveLayoutAnchor, let oldLayout = lastLayout, oldLayout != configuration.layout, let anchor = currentAnchor(),
           let index = indices[anchor.id], let origin = configuration.layout.itemOrigin(at: index, itemCount: itemIDs.count) {
            scroll.offset = origin + anchor.delta
        }
        scroll.contentSize = content; scroll.offset = scroll.clampedOffset(contentSize: content)
        if container.components[ScrollContainerComponent.self] != scroll { container.components.set(scroll) }
        if revealFocused, let id = focusedItemID, let index = indices[id] { try adjustOffset(to: index) }
        scroll = container.components[ScrollContainerComponent.self] ?? scroll
        ensureNavigationIndex(configuration.layout)
        guard container.isActive else { lastLayout = configuration.layout; lastOffset = scroll.offset; lastViewport = scroll.size; return }
        guard configuration.isEnabled, scroll.isEnabled else { parkCells(); return }
        guard let wanted = configuration.layout.visibleIndices(itemCount: itemIDs.count, viewportSize: scroll.size,
                                                               offset: scroll.offset, overscan: configuration.overscan,
                                                               maximumCount: capacity) else { throw EntityCollectionError.insufficientCapacity }
        let expectedPolicy = presentationPolicy
        let expectedOffset = scroll.offset
        let keep = Set(wanted.map { itemIDs[$0] })
        for id in Array(cells.keys) where !keep.contains(id) || cells[id].map({ !owns($0.entity) || !$0.entity.isEnabled }) == true {
            if let cell = cells.removeValue(forKey: id) {
                cellIDs[cell.entity.id] = nil
                if owns(cell.entity) { _ = try pool.release(cell.entity) }
            }
        }
        let tracked = Set(cells.values.map { $0.entity.id })
        for orphan in pool.leasedEntities where !tracked.contains(orphan.id) { _ = try pool.release(orphan) }
        guard container.isActive, presentationPolicy == expectedPolicy,
              container.components[ScrollContainerComponent.self]?.offset == expectedOffset,
              container.components[ScrollContainerComponent.self]?.contentSize == content else {
            throw EntityCollectionError.changedDuringUpdate
        }
        for index in wanted {
            let id = itemIDs[index]
            guard let position = configuration.layout.position(at: index, itemCount: itemIDs.count) else { throw EntityCollectionError.invalidConfiguration }
            if let cell = cells[id] {
                if cell.entity.position != position { cell.entity.position = position }
                if var input = cell.entity.components[InputTargetComponent.self] {
                    let enabled = cell.userFocusEnabled && focusability[index]
                    if input.isFocusEnabled != enabled { input.isFocusEnabled = enabled; cell.entity.components.set(input) }
                }
                continue
            }
            let policy = expectedPolicy
            let cell = try pool.acquire { [self] entity in
                entity.components[InputTargetComponent.self] = prefabInput
                try configure(entity, id)
                guard owns(entity) else { throw EntityPoolError.changedHierarchy }
                guard !entity.isEnabled else { throw EntityPoolError.activatedDuringReset }
                guard isAttached, container.isActive, presentationPolicy == policy,
                      container.components[ScrollContainerComponent.self]?.offset == expectedOffset,
                      container.components[ScrollContainerComponent.self]?.contentSize == content else { throw EntityCollectionError.changedDuringUpdate }
                entity.position = position
                let userFocus = entity.components[InputTargetComponent.self]?.isFocusEnabled ?? false
                if var input = entity.components[InputTargetComponent.self] {
                    input.isFocusEnabled = userFocus && focusability[index]; entity.components.set(input)
                }
                generation &+= 1
                let binding = EntityCollectionBinding(itemID: id, entityID: entity.id, generation: generation, collectionID: collectionID)
                cells[id] = Cell(entity: entity, binding: binding, userFocusEnabled: userFocus)
                cellIDs[entity.id] = id
            }
            guard let cell else { throw EntityCollectionError.insufficientCapacity }
            guard owns(cell), cell.isEnabled, container.isActive, presentationPolicy == expectedPolicy,
                  container.components[ScrollContainerComponent.self]?.offset == expectedOffset,
                  container.components[ScrollContainerComponent.self]?.contentSize == content else {
                throw EntityCollectionError.changedDuringUpdate
            }
        }
        guard isAttached, container.isActive, presentationPolicy == expectedPolicy,
              container.components[ScrollContainerComponent.self]?.offset == expectedOffset,
              container.components[ScrollContainerComponent.self]?.contentSize == content else {
            throw EntityCollectionError.changedDuringUpdate
        }
        lastLayout = configuration.layout; lastOffset = scroll.offset; lastViewport = scroll.size
    }

    func allowsFocus(for cell: Entity) -> Bool {
        guard owns(cell), let id = cellIDs[cell.id], let index = indices[id] else { return true }
        return focusability[index]
    }

    func synchronizeAutomatically() {
        guard !operating else { return }
        let next = signature
        guard next != blockedSignature else { return }
        let intact = cells.allSatisfy { id, cell in
            guard owns(cell.entity), cell.entity.isEnabled, let index = indices[id],
                  let layout = next.configuration?.layout else { return false }
            return cell.entity.position == layout.position(at: index, itemCount: itemIDs.count)
        }
        guard next != lastSignature || !intact else { return }
        operating = true; defer { operating = false }
        try? performUpdate()
    }

    var presentationPolicy: EntityCollectionPresentationPolicy {
        .init(configuration: container.components[EntityCollectionComponent.self], scroll: container.components[ScrollContainerComponent.self])
    }

    @_spi(Backend) public func navigationTarget(for itemID: ItemID) -> EntityCollectionNavigationTarget? {
        guard let index = indices[itemID], focusability[index] else { return nil }
        return makeTarget(index)
    }
    func navigationTarget(from entity: Entity, direction: EntityFocusDirection, wraps: Bool) -> EntityCollectionNavigationTarget? {
        guard let id = itemID(for: entity), let index = indices[id], let layout = container.components[EntityCollectionComponent.self]?.layout else { return nil }
        guard layout.contentSize(itemCount: itemIDs.count) != nil else { return nil }
        ensureNavigationIndex(layout)
        let columns = columnCount(layout)
        let row = index / columns, column = index % columns
        let lane: [Int]
        let forward: Bool
        switch direction {
        case .next: lane = focusOrder; forward = true
        case .previous: lane = focusOrder; forward = false
        case .left: lane = focusRows[row] ?? []; forward = false
        case .right: lane = focusRows[row] ?? []; forward = true
        case .up: lane = focusColumns[column] ?? []; forward = false
        case .down: lane = focusColumns[column] ?? []; forward = true
        }
        let insertion = lowerBound(index, in: lane)
        let next = forward ? insertion + (insertion < lane.count && lane[insertion] == index ? 1 : 0) : insertion - 1
        if lane.indices.contains(next) { return makeTarget(lane[next]) }
        let lastRow = (itemIDs.count - 1) / columns
        let lastBase = lastRow * columns
        if lastBase + column >= itemIDs.count,
           (direction == .down && row < lastRow || direction == .up && row == 0 && wraps),
           let lastLane = focusRows[lastRow], !lastLane.isEmpty {
            let wanted = lastBase + column
            let at = lowerBound(wanted, in: lastLane)
            let candidates = [at - 1, at].filter { lastLane.indices.contains($0) }.map { lastLane[$0] }
            if let closest = candidates.min(by: { abs($0 - wanted) < abs($1 - wanted) }), closest != index { return makeTarget(closest) }
        }
        guard wraps, let wrapped = forward ? lane.first : lane.last, wrapped != index else { return nil }
        return makeTarget(wrapped)
    }

    private func columnCount(_ layout: EntityCollectionLayout) -> Int {
        switch layout.arrangement {
        case .row: max(1, itemIDs.count)
        case .column: 1
        case .grid(let count): max(1, min(count, itemIDs.count))
        }
    }
    private func ensureNavigationIndex(_ layout: EntityCollectionLayout) {
        guard navigationRevision != dataRevision || navigationArrangement != layout.arrangement else { return }
        focusOrder = []; focusRows = [:]; focusColumns = [:]
        let columns = columnCount(layout)
        for index in itemIDs.indices where focusability[index] {
            focusOrder.append(index)
            focusRows[index / columns, default: []].append(index)
            focusColumns[index % columns, default: []].append(index)
        }
        navigationRevision = dataRevision; navigationArrangement = layout.arrangement
    }
    private func lowerBound(_ value: Int, in sorted: [Int]) -> Int {
        var lower = 0, upper = sorted.count
        while lower < upper {
            let middle = lower + (upper - lower) / 2
            if sorted[middle] < value { lower = middle + 1 } else { upper = middle }
        }
        return lower
    }
    private func makeTarget(_ index: Int) -> EntityCollectionNavigationTarget? {
        let policy = presentationPolicy
        guard targetIsCurrent(index: index, revision: dataRevision, policy: policy) else { return nil }
        return .init(source: self, collectionID: collectionID, revision: dataRevision, index: index, policy: policy)
    }
    func targetIsCurrent(index: Int, revision: UInt64, policy: EntityCollectionPresentationPolicy) -> Bool {
        isAttached && container.isActive && revision == dataRevision && itemIDs.indices.contains(index)
            && focusability[index] && !container.components.has(EntityLayoutComponent.self)
            && policy == presentationPolicy && policy.configuration?.isEnabled == true
            && policy.scrollEnabled
    }
    func canReveal(index: Int, revision: UInt64, policy: EntityCollectionPresentationPolicy) -> Bool {
        guard targetIsCurrent(index: index, revision: revision, policy: policy), policy.revealsFocus,
              let scroll = container.components[ScrollContainerComponent.self], scroll.size.x > 0, scroll.size.y > 0,
              let layout = policy.configuration?.layout,
              let origin = layout.itemOrigin(at: index, itemCount: itemIDs.count) else { return false }
        for axis in 0..<2 {
            let outside = origin[axis] + layout.itemSize[axis] <= scroll.offset[axis]
                || origin[axis] >= scroll.offset[axis] + scroll.size[axis]
            if outside && !scroll.axes.contains(axis == 0 ? .horizontal : .vertical) { return false }
        }
        return true
    }
    func realizedEntity(at index: Int) -> Entity? { itemIDs.indices.contains(index) ? entity(for: itemIDs[index]) : nil }
    func reveal(index: Int, revision: UInt64, policy: EntityCollectionPresentationPolicy) throws -> Entity? {
        guard targetIsCurrent(index: index, revision: revision, policy: policy) else { return nil }
        if canReveal(index: index, revision: revision, policy: policy) { return try reveal(itemIDs[index]) }
        try update()
        return entity(for: itemIDs[index])
    }
}
