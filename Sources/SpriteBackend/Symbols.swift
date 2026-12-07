import Foundation
import SpriteKit
import SwiftUI
#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif

/// The appearance and raster resolution of an SF Symbol texture.
/// Colors are baked into the texture; sprite materials can tint it afterward.
public struct SymbolConfiguration: Hashable, Codable, Sendable {
    public enum Weight: String, CaseIterable, Codable, Sendable {
        case ultraLight, thin, light, regular, medium, semibold, bold, heavy, black

        var fontWeight: Font.Weight {
            switch self {
            case .ultraLight: .ultraLight
            case .thin: .thin
            case .light: .light
            case .regular: .regular
            case .medium: .medium
            case .semibold: .semibold
            case .bold: .bold
            case .heavy: .heavy
            case .black: .black
            }
        }
    }

    public enum RenderingMode: String, CaseIterable, Codable, Sendable {
        case monochrome, hierarchical, palette, multicolor

        var native: SymbolRenderingMode {
            switch self {
            case .monochrome: .monochrome
            case .hierarchical: .hierarchical
            case .palette: .palette
            case .multicolor: .multicolor
            }
        }
    }

    /// Font size in scene points. Symbols retain their natural aspect ratio.
    public var pointSize: Float
    public var weight: Weight
    public var renderingMode: RenderingMode
    /// One to three foreground colors. Missing secondary colors reuse the last.
    /// Multicolor symbols use the system's colors and the first color as a fallback.
    public var colors: [Color]
    /// Pixels per scene point, from 1 through 4. Higher values sharpen the texture without enlarging it.
    public var displayScale: Float

    public init(pointSize: Float = 32, weight: Weight = .regular,
                renderingMode: RenderingMode = .monochrome, colors: [Color] = [.white],
                displayScale: Float = 2) {
        self.pointSize = pointSize; self.weight = weight; self.renderingMode = renderingMode
        self.colors = colors; self.displayScale = displayScale
    }

    func validate() throws {
        guard pointSize.isFinite, pointSize > 0, pointSize <= 1024,
              displayScale.isFinite, displayScale >= 1, displayScale <= 4,
              (1...3).contains(colors.count), colorComponents.allSatisfy({ $0.allSatisfy(\.isFinite) })
        else { throw ResourceLoadingError.invalidSymbolConfiguration }
    }

    // A fixed environment makes semantic colors agree across cache keys, snapshots,
    // and rendering, even if the application's appearance changes during a load.
    private var colorComponents: [[Float]] {
        var environment = EnvironmentValues()
        environment.colorScheme = .light
        return colors.map {
            let color = $0.resolve(in: environment)
            return [color.linearRed, color.linearGreen, color.linearBlue, color.opacity]
        }
    }

    var resolvedColors: [Color] {
        get throws { try colorComponents.map(Self.color(from:)) }
    }

    private static func color(from components: [Float]) throws -> Color {
        guard components.count == 4 else {
            throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "A symbol color needs four components"))
        }
        // Color.Resolved stores linear sRGB, not the encoded sRGB used by pixels.
        return Color(.sRGBLinear, red: Double(components[0]), green: Double(components[1]),
                     blue: Double(components[2]), opacity: Double(components[3]))
    }

    private enum CodingKeys: String, CodingKey { case pointSize, weight, renderingMode, colors, displayScale }
    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(pointSize: try values.decode(Float.self, forKey: .pointSize),
                  weight: try values.decode(Weight.self, forKey: .weight),
                  renderingMode: try values.decode(RenderingMode.self, forKey: .renderingMode),
                  colors: try values.decode([[Float]].self, forKey: .colors).map(Self.color(from:)),
                  displayScale: try values.decode(Float.self, forKey: .displayScale))
    }
    public func encode(to encoder: any Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(pointSize, forKey: .pointSize)
        try values.encode(weight, forKey: .weight)
        try values.encode(renderingMode, forKey: .renderingMode)
        try values.encode(colorComponents, forKey: .colors)
        try values.encode(displayScale, forKey: .displayScale)
    }
}

extension TextureResource {
    /// Rasterizes an SF Symbol on the current OS. Unknown names throw `notFound`.
    /// Use `ResourceLibrary.texture(systemName:configuration:)` to share repeated requests.
    @MainActor
    public init(systemName: String, configuration: SymbolConfiguration = .init()) throws {
        try configuration.validate()
        #if canImport(UIKit)
        let available = UIImage(systemName: systemName) != nil
        #else
        let available = NSImage(systemSymbolName: systemName, accessibilityDescription: nil) != nil
        #endif
        guard available else { throw ResourceLoadingError.notFound(systemName) }

        // Use the same resolved sRGB values for rendering, cache keys, and Codable.
        // Named SwiftUI colors may otherwise render differently after a round trip.
        let colors = try configuration.resolvedColors
        let content = Image(systemName: systemName)
            .font(.system(size: CGFloat(configuration.pointSize), weight: configuration.weight.fontWeight))
            .symbolRenderingMode(configuration.renderingMode.native)
            .foregroundStyle(colors[0], colors[min(1, colors.count - 1)], colors[min(2, colors.count - 1)])
            .environment(\.colorScheme, .light)
            .fixedSize()
        let renderer = ImageRenderer(content: content)
        renderer.scale = CGFloat(configuration.displayScale)
        // Measure before allocating a bitmap, including unusually wide symbols.
        var measured = CGSize.zero
        renderer.render { size, _ in measured = size }
        let width = ceil(measured.width * renderer.scale), height = ceil(measured.height * renderer.scale)
        guard width.isFinite, height.isFinite, width > 0, height > 0,
              width <= 4096, height <= 4096 else { throw ResourceLoadingError.invalidSymbolConfiguration }
        guard let image = renderer.cgImage, let pixels = ResourceLibrary.pixels(image) else {
            throw ResourceLoadingError.symbolRenderingFailed(systemName)
        }
        self.init(image: pixels, name: systemName, scale: configuration.displayScale)
    }
}

extension SpriteComponent {
    /// Creates a sprite from a static SF Symbol. The configured colors are preserved
    /// unless a tint is explicitly blended in, just like other textured sprites.
    @MainActor
    public init(systemName: String, configuration: SymbolConfiguration = .init(),
                size: SIMD2<Float>? = nil, tint: Color = .white, tintAmount: Float = 0,
                anchorPoint: SIMD2<Float> = [0.5, 0.5], opacity: Float = 1) throws {
        self.init(texture: try TextureResource(systemName: systemName, configuration: configuration),
                  size: size, tint: tint, tintAmount: tintAmount, anchorPoint: anchorPoint, opacity: opacity)
    }
}

extension ResourceLibrary {
    /// Loads and caches a static SF Symbol. Configuration and name form the cache key.
    public func texture(systemName: String, configuration: SymbolConfiguration = .init()) async throws -> TextureResource {
        try requireOpenLevelScope()
        try configuration.validate()
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let key = "symbol:\(systemName):\(try encoder.encode(configuration).base64EncodedString())"
        return try await textures.value(for: key) {
            let resource = try TextureResource(systemName: systemName, configuration: configuration)
            guard let texture = resource.nativeTexture else { throw ResourceLoadingError.symbolRenderingFailed(systemName) }
            await texture.preload()
            return resource
        }
    }
}
