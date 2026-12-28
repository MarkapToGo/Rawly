import CoreImage
import Foundation
@testable import RawlyEngine
import Testing

@Suite struct SkyTests {
    static let base = Samples.base(width: 600, height: 400) { _, v in v < 0.45 ? SIMD3(0.25, 0.45, 0.8) : SIMD3(0.15, 0.12, 0.06) }

    /// A matte that is selected where `isInside` says so. The first row is the top.
    static func matte(_ isInside: (Double, Double) -> Bool) -> Matte {
        Matte(width: 300, height: 200, pixels: (0..<200).flatMap { y in (0..<300).map { x in isInside(Double(x) / 300, Double(y) / 200) ? 255 : 0 } })
    }

    /// A light shirt in the street is no sky, a gap between towers is.
    @Test func dropsSkyBelowTheHorizon() {
        let sky = Self.matte { x, y in y < 0.5 || y > 0.8 && y < 0.85 && x > 0.4 && x < 0.45 }
        #expect(SkyFinder.withoutIslands(sky) == Self.matte { _, y in y < 0.5 })
        let gap = Self.matte { x, y in y < 0.4 && x < 0.8 || y > 0.2 && y < 0.3 && x > 0.9 && x < 0.95 }
        #expect(SkyFinder.withoutIslands(gap) == gap)
    }

    @Test func lightFollowsTheSky() {
        var sky = Sky(area: .linear(from: CGPoint(x: 0.5, y: 0.6), to: CGPoint(x: 0.5, y: 0.5)), in: Self.base, engine: .shared)
        sky.choose(.stars)
        #expect(sky.light == 85)
        sky.choose(.clouds)
        #expect(sky.light == 50)
        sky.light = 20
        sky.choose(.stars)
        #expect(sky.light == 20)
    }

    @Test func judgesAreas() throws {
        let small = try #require(SkyFinder.Small(try AreaFinder.photo(Self.base, engine: .shared)))
        #expect(small.canBeSky(Self.matte { $1 < 0.45 }))
        #expect(!small.canBeSky(Self.matte { $1 > 0.45 }), "The ground is not sky")
        #expect(!small.canBeSky(Self.matte { _, _ in true }), "The whole photo is not sky")
        #expect(!small.canBeSky(Self.matte { y, x in x > 0.1 && x < 0.3 && y > 0.3 && y < 0.6 }), "Sky reaches the top")
        #expect(!small.seeds().isEmpty)
        #expect(small.drawing(in: Self.matte { $1 < 0.4 }) > 0.9)
        let white = Samples.base(width: 600, height: 400) { _, v in v < 0.45 ? SIMD3(0.9, 0.9, 0.92) : SIMD3(0.15, 0.12, 0.06) }
        #expect(try #require(SkyFinder.Small(try AreaFinder.photo(white, engine: .shared))).drawing(in: Self.matte { $1 < 0.4 }) < 0.1)
    }

    @Test func betterPhotoAddsOneSkyMask() async throws {
        let data = try #require(Self.matte { $1 < 0.45 }.data)
        var analysis = await BetterPhoto.Analysis(auto: AutoAdjust.analyze(Self.base, geometry: Geometry(), engine: .shared), finding: Composer.Finding(subjects: [], straighten: 0))
        analysis.sky = .area(kind: .sky, point: nil, image: data)
        var options = BetterPhoto.Options()
        let once = BetterPhoto.apply(options, analysis, corrected: Recipe(), to: Recipe(), source: CGSize(width: 600, height: 400))
        let twice = BetterPhoto.apply(options, analysis, corrected: Recipe(), to: once, source: CGSize(width: 600, height: 400))
        #expect(once.masks.count == 1 && twice.masks.count == 1)
        #expect(try RecipeCoder.decode(RecipeCoder.encode(once)) == once)
        options.enhancesSky = false
        #expect(BetterPhoto.apply(options, analysis, corrected: Recipe(), to: once, source: CGSize(width: 600, height: 400)).masks.isEmpty)
    }
}
