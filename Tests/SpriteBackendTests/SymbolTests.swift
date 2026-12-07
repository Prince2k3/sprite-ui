import ECSCore
import Foundation
@testable import SpriteBackend
import SpriteKit
import SwiftUI
import Testing

@MainActor @Suite struct SymbolTests {
    @Test(arguments: SymbolConfiguration.RenderingMode.allCases)
    func rendersTransparentSymbolTextures(mode: SymbolConfiguration.RenderingMode) throws {
        let texture = try TextureResource(systemName: "cloud.sun.fill", configuration:
            .init(pointSize: 40, renderingMode: mode, colors: [.red, .blue, .green]))
        #expect(texture.name == "cloud.sun.fill")
        #expect(texture.image.width > 0 && texture.image.height > 0)
        let alpha = stride(from: 3, to: texture.image.pixels.count, by: 4).map { texture.image.pixels[$0] }
        #expect(alpha.contains(0) && alpha.contains { $0 > 200 })
        #expect(texture.image.smoothsScaling)
    }

    @Test func preservesConfiguredColorsAndPaletteLayers() throws {
        let red = try TextureResource(systemName: "heart.fill", configuration: .init(colors: [.red]))
        #expect(hasColor(red.image, channel: 0))
        #expect(!hasColor(red.image, channel: 2))
        let palette = try TextureResource(systemName: "cloud.sun.fill", configuration:
            .init(renderingMode: .palette, colors: [.red, .blue]))
        #expect(hasColor(palette.image, channel: 0))
        #expect(hasColor(palette.image, channel: 2))
    }

    @Test func resolutionAndWeightDoNotForceSquareArtwork() throws {
        let low = try TextureResource(systemName: "heart.fill", configuration: .init(displayScale: 1))
        let high = try TextureResource(systemName: "heart.fill", configuration: .init(displayScale: 2))
        #expect(abs(low.size.x - high.size.x) <= 1 && abs(low.size.y - high.size.y) <= 1)
        #expect(abs(high.image.width - low.image.width * 2) <= 1)
        let bold = try TextureResource(systemName: "heart.fill", configuration: .init(weight: .black))
        #expect(bold.image != high.image)
        #expect(high.size.x != high.size.y)
    }

    @Test func spritesUsePointSizeAndExplicitOverridesWhileSharingTextures() throws {
        let texture = try TextureResource(systemName: "star.fill", configuration: .init(pointSize: 40, displayScale: 3))
        let world = World(), renderer = SpriteRenderer(world: world)
        let a = Entity(components: SpriteComponent(texture: texture))
        let b = Entity(components: SpriteComponent(texture: texture, size: [80, 60]))
        world.addEntity(a); world.addEntity(b)
        let first = try #require(renderer.node(for: a)?.childNode(withName: "__sprite") as? SKSpriteNode)
        let second = try #require(renderer.node(for: b)?.childNode(withName: "__sprite") as? SKSpriteNode)
        #expect(first.size == CGSize(width: CGFloat(texture.size.x), height: CGFloat(texture.size.y)))
        #expect(second.size == CGSize(width: 80, height: 60))
        #expect(first.texture === second.texture)
        a.components.set(try SpriteComponent(systemName: "heart.fill", tint: .green, tintAmount: 1))
        renderer.flush()
        #expect(first.texture !== second.texture)
        #expect(first.colorBlendFactor == 1)
        #expect(a.components[SpriteComponent.self]?.imageName == nil)
    }

    @Test func rejectsMissingSymbolsAndInvalidConfigurations() {
        #expect(throws: ResourceLoadingError.notFound("spriteui.missing.symbol")) {
            try TextureResource(systemName: "spriteui.missing.symbol")
        }
        for configuration in [SymbolConfiguration(pointSize: 0), .init(pointSize: -.infinity),
                              .init(pointSize: .nan), .init(pointSize: 1025), .init(displayScale: 0),
                              .init(displayScale: .nan), .init(displayScale: 0.5), .init(displayScale: 5), .init(colors: []),
                              .init(colors: [.red, .blue, .green, .yellow])] {
            #expect(throws: ResourceLoadingError.invalidSymbolConfiguration) {
                try TextureResource(systemName: "star.fill", configuration: configuration)
            }
        }
    }

    @Test func cachedSymbolsSeparateConfigurationsAndSurviveCacheEviction() async throws {
        let library = ResourceLibrary()
        async let first = library.texture(systemName: "heart.fill")
        async let second = library.texture(systemName: "heart.fill")
        let (a, b) = try await (first, second)
        #expect(a == b && a.nativeTexture === b.nativeTexture)
        let colored = try await library.texture(systemName: "heart.fill", configuration: .init(colors: [.red]))
        let larger = try await library.texture(systemName: "heart.fill", configuration: .init(pointSize: 48))
        #expect(colored != a && colored.image != a.image && larger != a)
        #expect(library.cachedResourceCount == 3)
        library.removeAllCachedResources()
        let replacement = try await library.texture(systemName: "heart.fill")
        #expect(replacement != a && a.nativeTexture != nil)
        #expect(library.cachedResourceCount == 1)
    }

    @Test func failedAndClosedScopeRequestsDoNotCreateCachedSymbols() async throws {
        let library = ResourceLibrary()
        await #expect(throws: ResourceLoadingError.notFound("spriteui.missing.symbol")) {
            try await library.texture(systemName: "spriteui.missing.symbol")
        }
        #expect(library.cachedResourceCount == 0)
        library.closeLevelScope()
        await #expect(throws: CancellationError.self) { try await library.texture(systemName: "star.fill") }
    }

    @Test func snapshotsKeepSymbolPixelsAndPointSizeWithoutLoadingTheSymbolAgain() throws {
        let original = try SpriteComponent(systemName: "cloud.sun.fill", configuration:
            .init(pointSize: 40, weight: .semibold, renderingMode: .multicolor, displayScale: 3))
        let data = try JSONEncoder().encode(original)
        let restored = try JSONDecoder().decode(SpriteComponent.self, from: data)
        #expect(restored.texture == original.texture)
        #expect(restored.texture?.image == original.texture?.image)
        #expect(restored.texture?.size == original.texture?.size)
        #expect(restored.texture?.scale == 3)
    }

    @Test func legacyTexturesDefaultToOnePixelPerPointAndInvalidScalesThrow() throws {
        let texture = TextureResource(image: .init(width: 2, height: 1, pixels: [UInt8](repeating: 255, count: 8)))
        var json = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(texture)) as? [String: Any])
        json.removeValue(forKey: "scale")
        let legacy = try JSONDecoder().decode(TextureResource.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(legacy.size == [2, 1] && legacy.scale == 1)
        json["scale"] = 0
        #expect(throws: DecodingError.self) {
            try JSONDecoder().decode(TextureResource.self, from: JSONSerialization.data(withJSONObject: json))
        }
    }

    @Test func configurationRoundTripsItsRenderingOptions() throws {
        let configuration = SymbolConfiguration(pointSize: 45, weight: .heavy, renderingMode: .palette,
                                                 colors: [.red, .blue], displayScale: 3)
        let restored = try JSONDecoder().decode(SymbolConfiguration.self, from: JSONEncoder().encode(configuration))
        #expect(restored.pointSize == 45 && restored.weight == .heavy && restored.renderingMode == .palette)
        #expect(restored.displayScale == 3 && restored.colors.count == 2)
        let a = try TextureResource(systemName: "cloud.sun.fill", configuration: configuration)
        let b = try TextureResource(systemName: "cloud.sun.fill", configuration: restored)
        let matchingPixels = a.image == b.image
        #expect(matchingPixels)
    }

    private func hasColor(_ image: SpriteImage, channel: Int) -> Bool {
        stride(from: 0, to: image.pixels.count, by: 4).contains { offset in
            image.pixels[offset + 3] > 128 && image.pixels[offset + channel] > 150 &&
            (0..<3).filter { $0 != channel }.allSatisfy { Int(image.pixels[offset + channel]) > Int(image.pixels[offset + $0]) + 50 }
        }
    }
}
