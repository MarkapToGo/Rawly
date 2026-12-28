import CoreImage
import Foundation
@testable import RawlyEngine
import Testing

@Suite struct LensTests {
    static let size = CGSize(width: 400, height: 300)

    @Test(arguments: [-100.0, -40, 30, 100]) func pointsGoThereAndBack(_ value: Double) {
        var g = Geometry()
        g.lensCurve = value; g.straighten = 4; g.perspectiveVertical = 20; g.quarterTurns = 1
        let plan = GeometryPlan(g, source: Self.size)
        for p in [CGPoint(x: 200, y: 150), CGPoint(x: 90, y: 60), CGPoint(x: 330, y: 270)] {
            let back = plan.sourcePoint(forResult: plan.resultPoint(forSource: p))
            #expect(abs(back.x - p.x) < 0.01 && abs(back.y - p.y) < 0.01, "\(p) \(back)")
        }
    }

    /// A white dot lands where `resultPoint` says, and no empty corner appears.
    @Test(arguments: [-100.0, 100]) func pixelsFollowThePoints(_ value: Double) {
        let dot = CGPoint(x: 80, y: 60)
        let base = Samples.base(width: 400, height: 300) { u, v in hypot(u * 400 - dot.x, (1 - v) * 300 - dot.y) < 6 ? SIMD3(1, 1, 1) : SIMD3(0.1, 0.1, 0.1) }
        var recipe = Recipe()
        recipe.geometry.lensCurve = value
        let image = Pipeline.render(base, recipe), pixels = Samples.pixels(image), width = Int(image.extent.width)
        #expect(pixels.allSatisfy { $0.w > 0.99 && $0.x > 0.05 })
        let hits = pixels.indices.filter { pixels[$0].x > 0.5 }
        let x = Double(hits.reduce(0) { $0 + $1 % width }) / Double(hits.count) + 0.5, y = 300 - Double(hits.reduce(0) { $0 + $1 / width }) / Double(hits.count) - 0.5
        let wanted = GeometryPlan(recipe.geometry, source: Self.size).resultPoint(forSource: dot)
        #expect(abs(x - wanted.x) < 1 && abs(y - wanted.y) < 1, "\(x) \(y) \(wanted)")
        #expect(hypot(wanted.x - dot.x, wanted.y - dot.y) > 5)
    }

    @Test func opensEditsWithoutIt() throws {
        var recipe = Recipe()
        recipe.geometry.straighten = 3
        var json = try #require(JSONSerialization.jsonObject(with: RecipeCoder.encode(recipe)) as? [String: Any])
        var geometry = try #require(json["geometry"] as? [String: Any])
        geometry["lensCurve"] = nil
        json["geometry"] = geometry; json["version"] = 5
        #expect(try RecipeCoder.decode(JSONSerialization.data(withJSONObject: json)) == recipe)
    }
}
