import CoreImage
import Foundation
@testable import RawlyEngine
import Testing

@Suite struct BackgroundTests {
    /// Red circle in the middle of a blue photo.
    static let base = Samples.base(width: 400, height: 300) { u, v in hypot((u - 0.5) * 400, (v - 0.5) * 300) < 70 ? SIMD3(0.8, 0.1, 0.1) : SIMD3(0.1, 0.1, 0.8) }

    static func recipe(_ style: Background.Style) -> Recipe {
        var recipe = Recipe()
        recipe.background = Background(subject: .radial(center: CGPoint(x: 0.5, y: 0.5), width: 0.19, height: 0.19, angle: 0))
        recipe.background?.style = style
        return recipe
    }

    static func pixel(_ image: CIImage, _ x: Int, _ y: Int) -> SIMD4<Float> { Samples.pixels(image)[y * Int(image.extent.width) + x] }

    @Test func replacesOnlyTheBackground() {
        for style in Background.Style.allCases {
            let image = Pipeline.render(Self.base, Self.recipe(style)), middle = Self.pixel(image, 200, 150), corner = Self.pixel(image, 10, 10)
            #expect(middle.x > 0.7 && middle.w > 0.99, "\(style) \(middle)")
            switch style {
            case .transparent: #expect(corner.w < 0.01)
            case .color: #expect(corner.x > 0.95 && corner.y > 0.95 && corner.w > 0.99)
            case .blur, .depth: #expect(corner.z > 0.7 && corner.w > 0.99)
            }
        }
        // The blurred background keeps no color of the subject.
        let near = Self.pixel(Pipeline.render(Self.base, Self.recipe(.blur)), 290, 150)
        #expect(near.x < 0.16, "\(near)")
    }

    @Test func followsTheCrop() {
        var recipe = Self.recipe(.transparent)
        recipe.geometry.crop = CGRect(x: 0.5, y: 0, width: 0.5, height: 1)
        recipe[.vignette] = -50; recipe[.grain] = 50
        let image = Pipeline.render(Self.base, recipe)
        #expect(Self.pixel(image, 5, 150).w > 0.99)
        #expect(Self.pixel(image, 190, 150) == .zero)
    }

    @Test(arguments: ExportSettings.Format.allCases) func exportsTransparency(_ format: ExportSettings.Format) throws {
        var settings = ExportSettings()
        settings.format = format
        settings.hdr = true
        for keeps in [true, false] {
            let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).\(format.rawValue)")
            defer { try? FileManager.default.removeItem(at: url) }
            try Samples.engine.export(Self.base, properties: [:], recipe: Self.recipe(.transparent), settings: settings, keepsTransparency: keeps, to: url)
            let corner = Self.pixel(try #require(CIImage(contentsOf: url)), 10, 10)
            if keeps, format != .jpeg { #expect(corner.w < 0.02, "\(format)") } else { #expect(corner.x > 0.95 && corner.w > 0.99, "\(format) \(corner)") }
        }
    }

    @Test func isStored() throws {
        let recipe = Self.recipe(.blur)
        #expect(!recipe.isIdentity)
        #expect(try RecipeCoder.decode(RecipeCoder.encode(recipe)) == recipe)
    }

    /// Fine stripes: how much of them is left says how sharp a place is.
    static func sharpness(_ image: CIImage, _ x: Int, _ y: Int) -> Float {
        let values = (0..<16).map { pixel(image, x + $0, y).x }
        return values.max()! - values.min()!
    }

    @Test func blurGrowsWithTheDistance() {
        var base = Samples.base(width: 400, height: 300) { u, _ in SIMD3(repeating: Int(u * 100) % 2 == 0 ? 0.8 : 0.1) }
        // Left is far, right is as near as the subject.
        base.depth = CIFilter(name: "CILinearGradient", parameters: ["inputPoint0": CIVector(x: 0, y: 0), "inputPoint1": CIVector(x: 200, y: 0), "inputColor0": CIColor.black, "inputColor1": CIColor.white])!.outputImage!
            .cropped(to: CGRect(x: 0, y: 0, width: 400, height: 300))
        var recipe = Recipe()
        recipe.background = Background(subject: .radial(center: CGPoint(x: 0.5, y: 0.5), width: 0.1, height: 0.1, angle: 0), in: base, engine: Samples.engine)
        recipe.background?.style = .depth
        #expect((recipe.background?.focus ?? 0) > 0.9)
        let image = Pipeline.render(base, recipe), far = Self.sharpness(image, 10, 40), middle = Self.sharpness(image, 130, 40), near = Self.sharpness(image, 350, 40)
        #expect(far < 0.1 && near > 0.6 && middle > far && middle < near, "\(far) \(middle) \(near)")
        #expect(Self.sharpness(image, 192, 150) > 0.6)
    }

    @Test func estimatesTheDistance() {
        let base = Samples.base(width: 400, height: 300) { u, _ in SIMD3(repeating: Int(u * 100) % 2 == 0 ? 0.8 : 0.1) }
        var recipe = Recipe()
        recipe.background = Background(subject: .radial(center: CGPoint(x: 0.5, y: 0.5), width: 0.1, height: 0.15, angle: 0), in: base, engine: Samples.engine)
        recipe.background?.style = .depth
        #expect(abs((recipe.background?.ground ?? 0) - 0.3) < 0.08, "\(recipe.background?.ground ?? -1)")
        let image = Pipeline.render(base, recipe)
        #expect(Self.sharpness(image, 20, 10) < 0.15)
        #expect(Self.sharpness(image, 20, 210) > 0.4)
    }
}
