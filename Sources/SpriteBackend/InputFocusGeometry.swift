import ECSCore
import SpriteKit

/// One explicit input target's conservative focus frame in global, top-left
/// surface points. The activation point is a verified witness in the same space.
@_spi(Backend) public struct InputFocusRegion {
    public let entity: Entity
    public let viewportID: String
    public let frame: CGRect
    public let activationPoint: CGPoint

    public init(entity: Entity, viewportID: String, frame: CGRect, activationPoint: CGPoint) {
        self.entity = entity
        self.viewportID = viewportID
        self.frame = frame
        self.activationPoint = activationPoint
    }
}

extension SpriteRenderer {
    /// Reads the current presentation without flushing components or advancing
    /// simulation. Each explicit enabled, focus-enabled target owns its inherited
    /// subtree, stopping at every descendant's explicit input-target component.
    ///
    /// Frames union only eligible primitives' own bounds, projected and clipped
    /// to their viewport. They do not exactly clip arbitrary masks or occlusion.
    /// Each contribution requires a point accepted by masks and input hit testing
    /// in the front-most viewport. Sampling is fail-closed and bounded to a center
    /// and a 7-by-7 grid (49 distinct samples) per primitive/view: narrow visible
    /// fragments may be missed. Tile-only visuals also fail closed when the input
    /// hit tester cannot supply a witness; adding a collider makes them pickable.
    /// Revalidate the activation witness against current presentation before use.
    @_spi(Backend) public func inputFocusRegions() -> [InputFocusRegion] {
        projectedFocusRegions(includingScrollContent: false)
    }

    /// Navigation-only candidates include clipped scroll content. These are not
    /// activation regions: reveal and revalidate through inputFocusRegions first.
    @_spi(Backend) public func navigationFocusRegions() -> [InputFocusRegion] {
        projectedFocusRegions(includingScrollContent: true)
    }

    private func projectedFocusRegions(includingScrollContent: Bool) -> [InputFocusRegion] {
        var regions: [InputFocusRegion] = []
        for viewport in resolvedViewports where viewport.isInteractive {
            guard let clip = viewportRect(id: viewport.id) else { continue }
            var frames: [Entity.ID: (entity: Entity, frame: CGRect, witness: CGPoint)] = [:]

            func visit(_ entity: Entity, owner inherited: Entity?, colliderAncestor: Bool) {
                // A logical collection item can disable navigation for its entire
                // cell, including descendants with their own input target. Pointer
                // targeting remains independent. Foreign/reparented cells opt out
                // of collection policy through the source ownership check.
                if let source = entity.parent?.components[EntityCollectionStorage.self]?.source,
                   !source.allowsFocus(for: entity) { return }
                guard isVisible(entity, inViewport: viewport.id),
                      let native = node(for: entity), focusPresentationAllows(Self.contentRoot(native)) else { return }
                let owner: Entity?
                if let target = entity.components[InputTargetComponent.self] {
                    owner = target.isEnabled && target.isFocusEnabled ? entity : nil
                } else { owner = inherited }
                // HitTesting inspects children of the root, not root primitives.
                let collider = entity === world.root || hasDecorativeBackground(entity) ? nil : entity.queryCollider
                if let owner, entity !== world.root, !hasDecorativeBackground(entity) {
                    let primitives = focusPrimitives(entity, node: native, collider: collider,
                                                     colliderAncestor: colliderAncestor)
                    for primitive in primitives {
                        guard let projected = focusFrame(primitive, inViewport: viewport.id) else { continue }
                        let offscreenCandidate = includingScrollContent && hasScrollAncestor(entity)
                        let frame = offscreenCandidate ? projected
                            : clipToScrollViewports(projected.intersection(clip), entity: entity, viewportID: viewport.id)
                        guard focusValidFrame(frame) else { continue }
                        let witness = offscreenCandidate
                            ? navigationWitness(primitive, frame: frame, viewportID: viewport.id)
                            : focusWitness(primitive, owner: owner, frame: frame, viewportID: viewport.id)
                        guard let witness else { continue }
                        if let previous = frames[owner.id] {
                            frames[owner.id] = (owner, previous.frame.union(frame), previous.witness)
                        } else { frames[owner.id] = (owner, frame, witness) }
                    }
                }
                for child in entity.children {
                    visit(child, owner: owner, colliderAncestor: colliderAncestor || collider != nil)
                }
            }
            visit(world.root, owner: nil, colliderAncestor: false)
            regions += frames.values.map {
                InputFocusRegion(entity: $0.entity, viewportID: viewport.id, frame: $0.frame, activationPoint: $0.witness)
            }
        }
        return regions.sorted {
            $0.entity.id == $1.entity.id ? $0.viewportID < $1.viewportID : $0.entity.id < $1.entity.id
        }
    }

    private func focusPresentationAllows(_ node: SKNode) -> Bool {
        var current: SKNode? = node
        while let item = current {
            guard !isPresentationHidden(item), item.alpha.isFinite, item.alpha > 0 else { return false }
            if item === self { return true }
            current = item.parent
        }
        return false
    }

    private func focusOwner(of entity: Entity) -> Entity? {
        var current: Entity? = entity
        while let item = current {
            if let target = item.components[InputTargetComponent.self] {
                return target.isEnabled && target.isFocusEnabled ? item : nil
            }
            current = item.parent
        }
        return nil
    }

    private func focusFrame(_ primitive: FocusPrimitive, inViewport id: String) -> CGRect? {
        let bounds = primitive.bounds
        guard focusValidFrame(bounds) else { return nil }
        let corners = [CGPoint(x: bounds.minX, y: bounds.minY), CGPoint(x: bounds.maxX, y: bounds.minY),
                       CGPoint(x: bounds.minX, y: bounds.maxY), CGPoint(x: bounds.maxX, y: bounds.maxY)]
        let points = corners.compactMap { point -> CGPoint? in
            let scene = primitive.node.convert(point, to: self)
            return viewPoint(from: [Float(scene.x), Float(scene.y)], inViewport: id)
        }
        guard points.count == 4 else { return nil }
        let xs = points.map(\.x), ys = points.map(\.y)
        return CGRect(x: xs.min()!, y: ys.min()!, width: xs.max()! - xs.min()!, height: ys.max()! - ys.min()!)
    }

    private func navigationWitness(_ primitive: FocusPrimitive, frame: CGRect, viewportID: String) -> CGPoint? {
        func accepts(_ point: CGPoint) -> Bool {
            guard let scene = scenePoint(fromView: point, inViewport: viewportID),
                  isPointVisible(scene, throughMasksOf: primitive.entity, ignoringScrollClipping: true) else { return false }
            let native = CGPoint(x: CGFloat(scene.x), y: CGFloat(scene.y))
            return primitive.contains(primitive.node.convert(native, from: self))
        }
        let center = CGPoint(x: frame.midX, y: frame.midY)
        if accepts(center) { return center }
        for row in 0..<7 {
            for column in 0..<7 {
                let point = CGPoint(x: frame.minX + frame.width * CGFloat(2 * column + 1) / 14,
                                    y: frame.minY + frame.height * CGFloat(2 * row + 1) / 14)
                if accepts(point) { return point }
            }
        }
        return nil
    }

    private func focusWitness(_ primitive: FocusPrimitive, owner: Entity, frame: CGRect, viewportID: String) -> CGPoint? {
        func accepts(_ point: CGPoint) -> Bool {
            guard viewport(at: point)?.id == viewportID,
                  let scene = scenePoint(fromView: point, inViewport: viewportID) else { return false }
            let native = CGPoint(x: CGFloat(scene.x), y: CGFloat(scene.y))
            guard primitive.contains(primitive.node.convert(native, from: self)),
                  isPointVisible(scene, throughMasksOf: primitive.entity),
                  let hit = inputTarget(at: native, inViewport: viewportID), focusOwner(of: hit) === owner,
                  let hitNode = node(for: hit), focusPresentationAllows(hitNode) else { return false }
            return true
        }
        let center = CGPoint(x: frame.midX, y: frame.midY)
        if accepts(center) { return center }
        for row in 0..<7 {
            for column in 0..<7 where row != 3 || column != 3 {
                let point = CGPoint(x: frame.minX + frame.width * CGFloat(2 * column + 1) / 14,
                                    y: frame.minY + frame.height * CGFloat(2 * row + 1) / 14)
                if accepts(point) { return point }
            }
        }
        return nil
    }

    private func focusPrimitives(_ entity: Entity, node: SKNode, collider: CollisionComponent?,
                                 colliderAncestor: Bool) -> [FocusPrimitive] {
        if let collider {
            guard collider.isEnabled, collider.shape.isValid,
                  CollisionQueryFilter().includes(entity, filter: collider.filter),
                  let bounds = focusCollisionBounds(collider.shape) else { return [] }
            let offset = CGPoint(x: CGFloat(collider.offset.x), y: CGFloat(collider.offset.y))
            let geometry = CollisionGeometry.Shape(collider.shape)
            return [FocusPrimitive(entity: entity, node: node,
                bounds: bounds.offsetBy(dx: offset.x, dy: offset.y), contains: {
                    CollisionGeometry.contains([Float($0.x - offset.x), Float($0.y - offset.y)], in: geometry)
                })]
        }
        guard !colliderAncestor else { return [] }
        let content = Self.contentRoot(node)
        var primitives: [FocusPrimitive] = []
        if let sprite = content.children.first { $0.name == Self.spriteNodeName } as? SKSpriteNode,
           focusPresentationAllows(sprite) {
            let bounds = CGRect(x: -sprite.size.width * sprite.anchorPoint.x, y: -sprite.size.height * sprite.anchorPoint.y,
                                width: sprite.size.width, height: sprite.size.height)
            primitives.append(.init(entity: entity, node: sprite, bounds: bounds, contains: { bounds.contains($0) }))
        }
        if let label = content.children.first { $0.name == Self.textNodeName } as? SKLabelNode,
           focusPresentationAllows(label), label.fontSize > 0, label.fontColor?.cgColor.alpha ?? 0 > 0,
           !(label.attributedText?.string ?? label.text ?? "").isEmpty {
            let bounds = label.frame
            primitives.append(.init(entity: entity, node: content, bounds: bounds, contains: { bounds.contains($0) }))
        }
        if let shape = content.children.first { $0.name == Self.shapeNodeName } as? SKShapeNode,
           focusPresentationAllows(shape), let path = shape.path {
            let fill = shape.fillColor.cgColor.alpha > 0
            let stroke = shape.lineWidth > 0 && shape.strokeColor.cgColor.alpha > 0
                ? path.copy(strokingWithWidth: shape.lineWidth, lineCap: shape.lineCap,
                            lineJoin: shape.lineJoin, miterLimit: shape.miterLimit) : nil
            let bounds = (fill ? path.boundingBoxOfPath : CGRect.null).union(stroke?.boundingBoxOfPath ?? .null)
            primitives.append(.init(entity: entity, node: shape, bounds: bounds, contains: {
                (fill && path.contains($0)) || stroke?.contains($0) == true
            }))
        }
        if let tilemap = content.children.first { $0.name == Self.tileMapNodeName } as? SKTileMapNode,
           focusPresentationAllows(tilemap) {
            let size = tilemap.mapSize
            let bounds = CGRect(x: -size.width * tilemap.anchorPoint.x, y: -size.height * tilemap.anchorPoint.y,
                                width: size.width, height: size.height)
            primitives.append(.init(entity: entity, node: tilemap, bounds: bounds, contains: {
                guard bounds.contains($0) else { return false }
                let column = tilemap.tileColumnIndex(fromPosition: $0), row = tilemap.tileRowIndex(fromPosition: $0)
                return tilemap.tileDefinition(atColumn: column, row: row) != nil
            }))
        }
        return primitives
    }
}

@MainActor private struct FocusPrimitive {
    let entity: Entity
    let node: SKNode
    let bounds: CGRect
    let contains: (CGPoint) -> Bool
}

private func focusValidFrame(_ rect: CGRect) -> Bool {
    !rect.isNull && !rect.isEmpty && [rect.minX, rect.minY, rect.maxX, rect.maxY].allSatisfy(\.isFinite)
}

private func focusCollisionBounds(_ shape: CollisionShape) -> CGRect? {
    switch shape {
    case .circle(let radius):
        let r = CGFloat(radius)
        return CGRect(x: -r, y: -r, width: 2 * r, height: 2 * r)
    case .rectangle(let size):
        return CGRect(x: -CGFloat(size.x) / 2, y: -CGFloat(size.y) / 2, width: CGFloat(size.x), height: CGFloat(size.y))
    case .polygon(let points), .edgeLoop(let points), .edgeChain(let points):
        guard let first = points.first else { return nil }
        var min = first, max = first
        for point in points { min = [Swift.min(min.x, point.x), Swift.min(min.y, point.y)]; max = [Swift.max(max.x, point.x), Swift.max(max.y, point.y)] }
        return CGRect(x: CGFloat(min.x), y: CGFloat(min.y), width: CGFloat(max.x - min.x), height: CGFloat(max.y - min.y))
    }
}

/// A semantic item projected into the GameView's top-left surface coordinates.
/// No pointer target or collision shape is required. An explicit collider supplies
/// geometry when the entity has no artwork components of its own.
@_spi(Backend) public struct EntityAccessibilityRegion {
    public let entity: Entity
    public let viewportID: String
    public let component: AccessibilityComponent
    public let frame: CGRect
    public let activationPoint: CGPoint
}

extension SpriteRenderer {
    /// Accessibility uses visible sprite, text, shape and filled tile geometry.
    /// A parent's component combines its artwork, stopping at nested semantic
    /// items. Hidden semantic ancestors prune the subtree. Read-only panes are
    /// excluded to avoid duplicate interaction routes in presentation mirrors.
    /// Frames are conservative rectangles; masks require a visible witness from
    /// a bounded 7-by-7 sample grid. Tiny exposed fragments may be omitted.
    /// Arbitrary opaque artwork is not treated as a modal input barrier.
    @_spi(Backend) public func accessibilityRegions() -> [EntityAccessibilityRegion] {
        guard world.root.components.has(AccessibilityComponent.self)
            || world.allEntities.contains(where: { $0.components.has(AccessibilityComponent.self) }) else { return [] }
        var result: [EntityAccessibilityRegion] = []
        for viewport in resolvedViewports where viewport.isInteractive {
            guard let clip = viewportRect(id: viewport.id) else { continue }
            var frames: [Entity.ID: (Entity, CGRect, CGPoint)] = [:]
            func visit(_ entity: Entity, owner inherited: Entity?) {
                guard isVisible(entity, inViewport: viewport.id),
                      let native = node(for: entity), focusPresentationAllows(Self.contentRoot(native)),
                      entity.components[AccessibilityComponent.self]?.isHidden != true else { return }
                let owner = entity.components[AccessibilityComponent.self] != nil ? entity : inherited
                if let owner, entity !== world.root, !hasDecorativeBackground(entity) {
                    let visuals = focusPrimitives(entity, node: native, collider: nil, colliderAncestor: false)
                    let hasArtwork = entity.components.has(SpriteComponent.self) || entity.components.has(TextComponent.self)
                        || entity.components.has(ShapeComponent.self) || entity.components.has(TileMapComponent.self)
                    let primitives = !hasArtwork
                        ? focusPrimitives(entity, node: native, collider: entity.queryCollider, colliderAncestor: false) : visuals
                    for primitive in primitives {
                        guard let projected = focusFrame(primitive, inViewport: viewport.id) else { continue }
                        let frame = clipToScrollViewports(projected.intersection(clip), entity: entity, viewportID: viewport.id)
                        guard focusValidFrame(frame) else { continue }
                        func accepts(_ point: CGPoint) -> Bool {
                            guard self.viewport(at: point)?.id == viewport.id,
                                  let scene = scenePoint(fromView: point, inViewport: viewport.id),
                                  isPointVisible(scene, throughMasksOf: entity) else { return false }
                            let local = primitive.node.convert(CGPoint(x: CGFloat(scene.x), y: CGFloat(scene.y)), from: self)
                            return primitive.contains(local)
                        }
                        var witness: CGPoint?
                        let center = CGPoint(x: frame.midX, y: frame.midY)
                        if accepts(center) { witness = center }
                        if witness == nil {
                            for row in 0..<7 {
                                for col in 0..<7 {
                                    let point = CGPoint(x: frame.minX + frame.width * CGFloat(2 * col + 1) / 14,
                                                        y: frame.minY + frame.height * CGFloat(2 * row + 1) / 14)
                                    if accepts(point) { witness = point; break }
                                }
                                if witness != nil { break }
                            }
                        }
                        guard let witness else { continue }
                        if let previous = frames[owner.id] {
                            frames[owner.id] = (owner, previous.1.union(frame), previous.2)
                        } else { frames[owner.id] = (owner, frame, witness) }
                    }
                }
                for child in entity.children { visit(child, owner: owner) }
            }
            visit(world.root, owner: nil)
            result += frames.values.compactMap { entity, frame, witness in
                guard var semantics = entity.components[AccessibilityComponent.self] else { return nil }
                if semantics.label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { semantics.label = entity.name }
                guard !semantics.label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
                var actionIDs: Set<String> = []
                semantics.actions = semantics.actions.filter {
                    !$0.id.isEmpty && !$0.label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && actionIDs.insert($0.id).inserted
                }
                return .init(entity: entity, viewportID: viewport.id, component: semantics,
                             frame: frame, activationPoint: witness)
            }
        }
        return result.sorted {
            let a = $0.component.sortPriority.isFinite ? $0.component.sortPriority : 0
            let b = $1.component.sortPriority.isFinite ? $1.component.sortPriority : 0
            if a != b { return a > b }
            if $0.frame.minY != $1.frame.minY { return $0.frame.minY < $1.frame.minY }
            if $0.frame.minX != $1.frame.minX { return $0.frame.minX < $1.frame.minX }
            return $0.entity.id == $1.entity.id ? $0.viewportID < $1.viewportID : $0.entity.id < $1.entity.id
        }
    }
}
