import CoreGraphics
import Testing
@testable import RawlyEngine

@Suite struct GeometryTests {
    let size = CGSize(width: 400, height: 300)

    @Test func fourTurnsAndTwoFlipsReturnToStart() {
        var g = Geometry()
        g.crop = CGRect(x: 0.125, y: 0.25, width: 0.5, height: 0.25)
        g.perspectiveVertical = 20
        let start = g
        for _ in 0..<4 { g.rotateClockwise() }
        #expect(g == start)
        g.rotateClockwise()
        let turned = g
        g.flipHorizontally(); g.flipHorizontally()
        #expect(g == turned)
    }

    @Test func turnMovesTopLeftToTopRight() {
        var g = Geometry()
        g.rotateClockwise()
        let plan = GeometryPlan(g, source: size)
        #expect(plan.frame == CGSize(width: 300, height: 400))
        let p = plan.map(CGPoint(x: 0, y: 300))
        #expect(abs(p.x - 300) < 1e-6 && abs(p.y - 400) < 1e-6)
    }

    @Test(arguments: [(0.0, 0.0), (1.0, 5.0), (3.0, -45.0)], [(0.0, 0.0), (100.0, 0.0), (-60.0, 100.0)])
    func frameIsAlwaysCovered(turn: (Double, Double), perspective: (Double, Double)) {
        var g = Geometry()
        g.quarterTurns = Int(turn.0)
        g.straighten = turn.1
        g.perspectiveVertical = perspective.0
        g.perspectiveHorizontal = perspective.1
        let image = Samples.base(width: 400, height: 300) { _, _ in [1, 1, 1] }.image
        let result = GeometryPlan(g, source: size).apply(to: image)
        let w = Int(result.extent.width), pixels = Samples.pixels(result)
        for index in [w + 1, 2 * w - 2, pixels.count - 2 * w + 1, pixels.count - w - 2, pixels.count / 2] {
            #expect(pixels[index].x > 0.97 && pixels[index].w > 0.97)
        }
    }

    @Test func resultPointsMapBackToTheSource() {
        var g = Geometry()
        g.straighten = 12
        g.perspectiveHorizontal = 40
        g.crop = CGRect(x: 0.2, y: 0.1, width: 0.5, height: 0.6)
        let plan = GeometryPlan(g, source: size)
        let source = plan.sourcePoint(forResult: CGPoint(x: 30, y: 40))
        let back = plan.map(source)
        #expect(abs(back.x - plan.crop.minX - 30) < 1e-6 && abs(back.y - plan.crop.minY - 40) < 1e-6)
    }

    @Test func cropUsesTopLeftOrigin() {
        var g = Geometry()
        g.crop = CGRect(x: 0, y: 0, width: 1, height: 0.25)
        let image = Samples.base(width: 400, height: 300) { _, v in v < 0.25 ? [1, 0, 0] : [0, 0, 1] }.image
        let result = GeometryPlan(g, source: size).apply(to: image)
        #expect(result.extent.size == CGSize(width: 400, height: 75))
        #expect(Samples.pixels(result).allSatisfy { $0.x > 0.99 })
    }
}

@Suite struct HorizonTests {
    /// Tilts a sea horizon and expects the detector to undo it.
    @Test(arguments: [-6.0, 5.0]) func levelsATiltedHorizon(_ tilt: Double) async throws {
        let base = Samples.base(width: 900, height: 600) { u, v in
            let slope = tan(tilt * .pi / 180) * (u - 0.5) * 1.5
            return v < 0.5 + slope ? [0.5, 0.65, 0.9] : [0.03, 0.08, 0.12]
        }
        // A positive tilt lowers the right side, so the photo has to turn counterclockwise.
        let angle = try #require(await HorizonDetector.straightenAngle(base, geometry: Geometry(), engine: Samples.engine))
        #expect(abs(angle + tilt) < 1.5, "got \(angle)")
        var recipe = Recipe()
        recipe.geometry.straighten = angle
        let level = Pipeline.render(base, recipe)
        let fixed = BaseImage(image: level, scale: 1, fullSize: level.extent.size, headroom: 1)
        let rest = await HorizonDetector.straightenAngle(fixed, geometry: Geometry(), engine: Samples.engine)
        #expect(abs(rest ?? 0) < 1, "still tilted by \(rest ?? 0)")
    }
}
