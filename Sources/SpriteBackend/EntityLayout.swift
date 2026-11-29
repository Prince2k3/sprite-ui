@_spi(Backend) import ECSCore
import SpriteKit

/// A crop around child entities. The owner's own artwork remains stationary.
@MainActor final class EntityScrollCrop: SKCropNode {
    let content = SKNode()
    let rectangle = SKSpriteNode(color: .white, size: .zero)
    var viewportSize = SIMD2<Float>.zero
    var contentSize = SIMD2<Float>.zero
    var appliedSize: CGSize?
    var appliedHidden: Bool?
    var appliedPosition: CGPoint?
}

extension SpriteRenderer {
    static let scrollNodeName = "__scrollViewport"
    static func scrollRoot(_ node: SKNode) -> EntityScrollCrop? {
        contentRoot(node).children.first { $0.name == scrollNodeName } as? EntityScrollCrop
    }
    static func childRoot(_ node: SKNode) -> SKNode { scrollRoot(node)?.content ?? contentRoot(node) }

    /// Runs on component flush, including when simulation is paused. Layout owns
    /// child translations; scroll offsets affect presentation, never the model pose.
    func updateEntityLayoutAndScroll() {
        var live: Set<Entity.ID> = []
        func update(_ owner: Entity) {
            guard let node = node(for: owner) else { return }
            let layout = owner.components[EntityLayoutComponent.self]
            let children = owner.children.filter {
                $0.isActive && $0.components[EntityLayoutItemComponent.self]?.isExcluded != true
            }
            let sizes = children.map { $0.components[EntityLayoutItemComponent.self]?.size ?? layout?.itemSize ?? .zero }
            if let layout, layout.isEnabled {
                let positions = layout.placements(for: sizes)
                if positions.count == children.count {
                    for (child, position) in zip(children, positions) where child.position != position {
                        var pose = child.transform; pose.translation = position
                        commitPresentedPose(pose, channels: [.position], entity: child)
                    }
                }
            }
            guard var scroll = owner.components[ScrollContainerComponent.self], scroll.isEnabled else {
                removeScrollCrop(on: node, entity: owner)
                return
            }
            live.insert(owner.id)
            let crop: EntityScrollCrop
            if let current = Self.scrollRoot(node) { crop = current }
            else {
                crop = EntityScrollCrop(); crop.name = Self.scrollNodeName
                crop.addChild(crop.content); crop.maskNode = crop.rectangle
                Self.contentRoot(node).addChild(crop)
                for child in owner.children {
                    if let native = self.node(for: child) { native.removeFromParent(); crop.content.addChild(native) }
                }
                needsLightingRefresh = true
                var ids: Set<Entity.ID> = []; owner.visit { ids.insert($0.id) }
                removePhysicsJoints(involving: ids)
            }
            scrollCrops[owner.id] = crop
            let validSize = validLayoutSize(scroll.size) && scroll.size.x > 0 && scroll.size.y > 0
            let measured = layout.flatMap { $0.isEnabled ? $0.contentSize(for: sizes) : nil } ?? scroll.size
            let contentSize = scroll.contentSize ?? measured
            let resolved = validLayoutSize(contentSize) ? contentSize : .zero
            let clamped = scroll.clampedOffset(contentSize: resolved)
            if scroll.offset != clamped { scroll.offset = clamped; commitScrollComponent(scroll, entity: owner) }
            crop.viewportSize = validSize ? scroll.size : .zero
            crop.contentSize = resolved
            let nativeSize = CGSize(width: CGFloat(crop.viewportSize.x), height: CGFloat(crop.viewportSize.y))
            if crop.appliedSize != nativeSize { crop.appliedSize = nativeSize; crop.rectangle.size = nativeSize }
            let hidden = !validSize || !validLayoutSize(contentSize)
            if crop.appliedHidden != hidden { crop.appliedHidden = hidden; crop.content.isHidden = hidden }
            let anchor = layout?.isEnabled == true ? layout!.anchorPoint : SIMD2<Float>(repeating: 0.5)
            let validAnchor = anchor.x.isFinite && anchor.y.isFinite && anchor.x >= 0 && anchor.x <= 1
                && anchor.y >= 0 && anchor.y <= 1 ? anchor : SIMD2<Float>(repeating: 0.5)
            let position = CGPoint(
                x: CGFloat(resolved.x * validAnchor.x - crop.viewportSize.x / 2 - clamped.x),
                y: CGFloat(crop.viewportSize.y / 2 - resolved.y * (1 - validAnchor.y) + clamped.y))
            if crop.appliedPosition != position { crop.appliedPosition = position; crop.content.position = position }
        }
        for id in layoutAndScrollOwners.union(scrollCrops.keys).sorted() {
            if let entity = world.entity(withID: id) { update(entity) }
        }
        scrollCrops = scrollCrops.filter { live.contains($0.key) }
    }

    func updateLayoutMembership(_ entity: Entity) {
        if entity.components.has(EntityLayoutComponent.self) || entity.components.has(ScrollContainerComponent.self) {
            layoutAndScrollOwners.insert(entity.id)
        } else { layoutAndScrollOwners.remove(entity.id) }
    }

    private func removeScrollCrop(on node: SKNode, entity: Entity) {
        guard let crop = Self.scrollRoot(node) else { scrollCrops[entity.id] = nil; return }
        for child in crop.content.children { child.removeFromParent(); Self.contentRoot(node).addChild(child) }
        crop.removeFromParent(); scrollCrops[entity.id] = nil; needsLightingRefresh = true
        var ids: Set<Entity.ID> = []; entity.visit { ids.insert($0.id) }
        removePhysicsJoints(involving: ids)
    }

    func scrollAllows(_ scenePoint: CGPoint, node: SKNode) -> Bool {
        guard let crop = Self.scrollRoot(node) else { return true }
        guard !crop.content.isHidden, validLayoutSize(crop.viewportSize) else { return false }
        let local = crop.convert(scenePoint, from: self)
        return scrollBounds(crop.viewportSize).contains(local)
    }

    /// Applies an offset in local content points: positive x moves right through
    /// content, positive y moves down. Returns whether the clamped offset changed.
    @discardableResult public func scroll(_ container: Entity, by delta: SIMD2<Float>) -> Bool {
        guard container.world === world, container.isActive, delta.x.isFinite, delta.y.isFinite,
              container.components[ScrollContainerComponent.self]?.isEnabled == true else { return false }
        flush()
        guard var model = container.components[ScrollContainerComponent.self],
              let crop = scrollCrops[container.id], !crop.content.isHidden else { return false }
        let old = model.offset
        let limit = Double(Float.greatestFiniteMagnitude)
        model.offset = SIMD2<Float>((0..<2).map { axis in
            Float(min(limit, max(-limit, Double(old[axis]) + Double(delta[axis]))))
        })
        model.offset = model.clampedOffset(contentSize: crop.contentSize)
        guard model.offset != old else { return false }
        container.components.set(model); flush()
        return true
    }

    /// Scrolls using surface-point deltas, accounting for the selected camera,
    /// viewport, and the container's displayed rotation and scale.
    @discardableResult public func scroll(_ container: Entity, byViewDelta delta: SIMD2<Float>, atView point: CGPoint) -> Bool {
        guard delta.x.isFinite, delta.y.isFinite, let viewport = viewport(at: point),
              let a = scenePoint(fromView: point, inViewport: viewport.id),
              let b = scenePoint(fromView: CGPoint(x: point.x + CGFloat(delta.x), y: point.y + CGFloat(delta.y)), inViewport: viewport.id),
              let node = node(for: container) else { return false }
        let first = node.convert(CGPoint(x: CGFloat(a.x), y: CGFloat(a.y)), from: self)
        let last = node.convert(CGPoint(x: CGFloat(b.x), y: CGFloat(b.y)), from: self)
        return scroll(container, by: [Float(last.x - first.x), Float(first.y - last.y)])
    }

    /// Finds the front-most, innermost visible scroll viewport under a surface
    /// point. Explicit targets over the viewport keep their normal hit priority.
    public func scrollContainer(atView point: CGPoint) -> Entity? {
        guard let viewport = viewport(at: point), viewport.isInteractive,
              let scene = scenePoint(fromView: point, inViewport: viewport.id) else { return nil }
        let native = CGPoint(x: CGFloat(scene.x), y: CGFloat(scene.y))
        let hits = entities(at: native, inViewport: viewport.id)
        func ancestor(of entity: Entity) -> Entity? {
            var current: Entity? = entity
            while let item = current {
                if isScrollable(item), let node = node(for: item), scrollAllows(native, node: node) { return item }
                current = item.parent
            }
            return nil
        }
        let hitOwner = hits.first.flatMap { ancestor(of: $0) }
        // Empty space between cells must still be draggable. Compare displayed z
        // and stable entity order only after ordinary artwork had no hit.
        let candidate = world.allEntities.filter { entity in
            guard isScrollable(entity), isVisible(entity, inViewport: viewport.id), let node = node(for: entity),
                  Self.scrollRoot(node) != nil, isPointVisible(scene, throughMasksOf: entity) else { return false }
            return scrollAllows(native, node: node)
        }.max(by: scrollIsBehind)
        guard let candidate else { return hitOwner }
        if let top = hits.first, top !== candidate, !top.isDescendant(of: candidate), !scrollIsBehind(top, candidate) {
            return hitOwner
        }
        return candidate
    }

    private func scrollIsBehind(_ a: Entity, _ b: Entity) -> Bool {
        let az = scrollZ(a), bz = scrollZ(b)
        if az != bz { return az < bz }
        if b.isDescendant(of: a) { return true }
        if a.isDescendant(of: b) { return false }
        func path(_ entity: Entity) -> [Int] {
            var result: [Int] = [], current = entity
            while let parent = current.parent {
                result.append(parent.children.firstIndex { $0 === current } ?? 0)
                current = parent
            }
            return result.reversed()
        }
        for (left, right) in zip(path(a), path(b)) where left != right { return left < right }
        return a.id < b.id
    }

    private func isScrollable(_ entity: Entity) -> Bool {
        guard let model = entity.components[ScrollContainerComponent.self], model.isEnabled,
              let crop = scrollCrops[entity.id], !crop.content.isHidden else { return false }
        return (model.axes.contains(.horizontal) && crop.contentSize.x > crop.viewportSize.x)
            || (model.axes.contains(.vertical) && crop.contentSize.y > crop.viewportSize.y)
    }

    private func scrollZ(_ entity: Entity) -> CGFloat {
        var current = node(for: entity), result: CGFloat = 0
        while let node = current, node !== self { result += node.zPosition; current = node.parent }
        return result
    }

    /// Reveals a descendant by minimally adjusting every enabled ancestor scroll
    /// viewport, from inner to outer. Returns true only after a visible focus
    /// witness exists; masks and normal input policy remain authoritative.
    @discardableResult public func revealForFocus(_ entity: Entity, inViewport id: String) -> Bool {
        guard entity.world === world, entity.isActive, isVisible(entity, inViewport: id) else { return false }
        flush()
        var current = entity.parent
        while let owner = current {
            defer { current = owner.parent }
            guard let model = owner.components[ScrollContainerComponent.self], model.isEnabled,
                  model.scrollsToFocusedEntity, let crop = scrollCrops[owner.id], !crop.content.isHidden,
                  let region = navigationFocusRegions().first(where: { $0.entity === entity && $0.viewportID == id }) else { continue }
            let corners = [CGPoint(x: region.frame.minX, y: region.frame.minY), CGPoint(x: region.frame.maxX, y: region.frame.minY),
                           CGPoint(x: region.frame.maxX, y: region.frame.maxY), CGPoint(x: region.frame.minX, y: region.frame.maxY)]
            let local = corners.compactMap { point -> CGPoint? in
                guard let scene = scenePoint(fromView: point, inViewport: id) else { return nil }
                return crop.convert(CGPoint(x: CGFloat(scene.x), y: CGFloat(scene.y)), from: self)
            }
            guard local.count == 4 else { continue }
            let minX = local.map(\.x).min()!, maxX = local.map(\.x).max()!
            let minY = local.map(\.y).min()!, maxY = local.map(\.y).max()!
            let bounds = scrollBounds(crop.viewportSize)
            var delta = SIMD2<Float>.zero
            if maxX - minX > bounds.width { delta.x = Float(minX - bounds.minX) }
            else if minX < bounds.minX { delta.x = Float(minX - bounds.minX) }
            else if maxX > bounds.maxX { delta.x = Float(maxX - bounds.maxX) }
            if maxY - minY > bounds.height { delta.y = Float(bounds.maxY - maxY) }
            else if maxY > bounds.maxY { delta.y = Float(bounds.maxY - maxY) }
            else if minY < bounds.minY { delta.y = Float(bounds.minY - minY) }
            _ = scroll(owner, by: delta)
        }
        return inputFocusRegions().contains { $0.entity === entity && $0.viewportID == id }
    }

    func hasScrollAncestor(_ entity: Entity) -> Bool {
        var parent = entity.parent
        while let item = parent {
            if item.components[ScrollContainerComponent.self]?.isEnabled == true { return true }
            parent = item.parent
        }
        return false
    }

    /// Clips semantic bounds as well as the hit witness, so a partly revealed item
    /// cannot advertise its full offscreen rectangle to platform accessibility.
    func clipToScrollViewports(_ frame: CGRect, entity: Entity, viewportID: String) -> CGRect {
        var result = frame
        var parent = entity.parent
        while let owner = parent {
            defer { parent = owner.parent }
            guard let crop = scrollCrops[owner.id] else { continue }
            let bounds = scrollBounds(crop.viewportSize)
            let points = [CGPoint(x: bounds.minX, y: bounds.minY), CGPoint(x: bounds.maxX, y: bounds.minY),
                          CGPoint(x: bounds.maxX, y: bounds.maxY), CGPoint(x: bounds.minX, y: bounds.maxY)].compactMap { point -> CGPoint? in
                let scene = crop.convert(point, to: self)
                return viewPoint(from: [Float(scene.x), Float(scene.y)], inViewport: viewportID)
            }
            guard points.count == 4 else { return .null }
            let xs = points.map(\.x), ys = points.map(\.y)
            result = result.intersection(CGRect(x: xs.min()!, y: ys.min()!, width: xs.max()! - xs.min()!, height: ys.max()! - ys.min()!))
        }
        return result
    }
}

extension Entity {
    /// Moves a rendered entity scroll container by local content points.
    @discardableResult public func scroll(by delta: SIMD2<Float>) -> Bool {
        (world?.observer as? SpriteRenderer)?.scroll(self, by: delta) ?? false
    }
}

private func validLayoutSize(_ size: SIMD2<Float>) -> Bool { size.x.isFinite && size.y.isFinite && size.x >= 0 && size.y >= 0 }
private func scrollBounds(_ size: SIMD2<Float>) -> CGRect {
    CGRect(x: -CGFloat(size.x) / 2, y: -CGFloat(size.y) / 2, width: CGFloat(size.x), height: CGFloat(size.y))
}
