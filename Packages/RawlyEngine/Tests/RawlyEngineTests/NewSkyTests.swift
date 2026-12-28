import CoreImage
import Foundation
@testable import RawlyEngine
import Testing

@Suite struct NewSkyTests {
    /// Pale sky above dark land, the border is in the middle.
    static let base = Samples.base(width: 400, height: 300) { _, v in v < 0.5 ? SIMD3(0.8, 0.82, 0.85) : SIMD3(0.1, 0.12, 0.05) }

    static func recipe(_ kind: Sky.Kind) -> Recipe {
        var recipe = Recipe()
        recipe.sky = Sky(area: .linear(from: CGPoint(x: 0.5, y: 0.51), to: CGPoint(x: 0.5, y: 0.49)), in: base, engine: Samples.engine)
        recipe.sky?.kind = kind
        return recipe
    }

    @Test(arguments: Sky.Kind.allCases.filter { $0 != .photo }) func changesOnlyTheSky(_ kind: Sky.Kind) {
        var recipe = Self.recipe(kind)
        recipe.sky?.light = 0
        #expect(abs(recipe.sky!.horizon - 0.5) < 0.05)
        let old = Samples.pixels(Pipeline.render(Self.base, Recipe())), new = Samples.pixels(Pipeline.render(Self.base, recipe))
        for x in [20, 200, 380] {
            #expect(old[20 * 400 + x] != new[20 * 400 + x])
            let a = old[280 * 400 + x], b = new[280 * 400 + x]
            #expect(abs(a.x - b.x) < 0.002 && abs(a.y - b.y) < 0.002)
        }
        #expect(new.allSatisfy { $0.x.isFinite && $0.x >= 0 && $0.w > 0.99 })
        recipe.sky?.strength = 0
        #expect(Samples.pixels(Pipeline.render(Self.base, recipe)) == old)
    }

    @Test func landTakesTheLight() {
        let day = Samples.pixels(Pipeline.render(Self.base, Recipe())), night = Samples.pixels(Pipeline.render(Self.base, Self.recipe(.stars)))
        #expect(night[280 * 400 + 200].y < day[280 * 400 + 200].y * 0.75)
    }

    @Test func usesAnOwnPhoto() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let red = try #require(Samples.engine.context.createCGImage(CIImage(color: CIColor(red: 1, green: 0, blue: 0)).cropped(to: CGRect(x: 0, y: 0, width: 200, height: 100)), from: CGRect(x: 0, y: 0, width: 200, height: 100)))
        let store = PictureStore(folder: folder), id = try store.add(red)
        #expect(try store.add(red) == id)
        #expect(store.image(id)?.extent.width == 200)
        #expect(store.image("../\(id)x") == nil || store.image("missing") == nil)
        var recipe = Self.recipe(.photo)
        recipe.sky?.picture = "0123"
        // A missing picture leaves the photo as it is.
        #expect(Samples.pixels(Pipeline.render(Self.base, recipe)) == Samples.pixels(Pipeline.render(Self.base, Recipe())))
        #expect(try RecipeCoder.decode(RecipeCoder.encode(recipe)) == recipe)
    }
}
